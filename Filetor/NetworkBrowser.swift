import Foundation
import Observation
import NetFS
import Network
import Darwin

struct NetworkServer: Identifiable, Hashable {
    let name: String
    let type: String     // "_smb._tcp." or "_afp._tcp."
    /// IPv4 address for servers found by the address scan.
    var host: String? = nil
    var id: String { host.map { "address:\($0)" } ?? "bonjour:\(name)" }
    var protocolName: String { type == "_afp._tcp." ? "AFP" : "SMB" }
}

/// Finds file servers on the local network (Bonjour) so they can be listed under Shared and mounted with a click.
@Observable
final class NetworkBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    enum Destination {
        case server(NetworkServer)
        case address(URL)
    }

    enum ConnectionResult {
        case mounted(URL, address: URL)
        case failed(ConnectionDiagnostic)
        case noMountPoint
    }

    private(set) var servers: [NetworkServer] = []
    /// Name of the server being resolved or mounted.
    private(set) var connecting: String?
    /// The first search of the network has finished.
    private(set) var searched = false
    @ObservationIgnored private let ownName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    @ObservationIgnored private var browsers: [NetServiceBrowser] = []
    @ObservationIgnored private var announced: Set<NetworkServer> = []
    @ObservationIgnored private var scanned: [String: NetworkServer] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var resolving: NetService?
    @ObservationIgnored private var connectionFinished: ((ConnectionResult) -> Void)?

    var isEnabled: Bool { UserDefaults.standard.object(forKey: "networkSearch") as? Bool ?? true }

    /// Turns the search on or off (Settings > General > Network).
    func setEnabled(_ on: Bool) {
        if on {
            start()
        } else {
            scanTask?.cancel()
            scanTask = nil
            browsers.forEach { $0.stop() }
            browsers.removeAll()
            announced.removeAll()
            scanned.removeAll()
            servers.removeAll()
            searched = false
        }
    }

    func start() {
        guard isEnabled, browsers.isEmpty else { return }
        for type in ["_smb._tcp.", "_afp._tcp."] {
            let b = NetServiceBrowser()
            b.delegate = self
            browsers.append(b)
            b.searchForServices(ofType: type, inDomain: "local.")
        }
        startScanning()
    }

    @discardableResult
    func connect(_ destination: Destination, completion: @escaping (ConnectionResult) -> Void) -> Bool {
        guard connecting == nil else { return false }
        connectionFinished = completion
        switch destination {
        case .server(let server):
            connecting = server.name
            resolveAndMount(server)
        case .address(let address):
            let name = address.host ?? address.absoluteString
            connecting = name
            mount(address)
        }
        return true
    }

    /// Resolves the host name of the server, then macOS mounts it (and asks for the login).
    private func resolveAndMount(_ server: NetworkServer) {
        if let host = server.host, let url = URL(string: "smb://\(host)") {
            mount(url)
            return
        }
        let svc = NetService(domain: "local.", type: server.type, name: server.name)
        svc.delegate = self
        resolving = svc
        svc.resolve(withTimeout: 6)
    }

    /// Mounts the share without opening a Finder window; macOS asks for the login itself.
    private func mount(_ url: URL) {
        Task.detached {
            let kind = ConnectionKind(scheme: url.scheme) ?? .smb
            ConnectionDiagnostic.event(kind, "Mounting with macOS", port: url.port)
            let opts = NSMutableDictionary()
            opts["UIOption"] = "AllowUI"
            var points: Unmanaged<CFArray>?
            let rc = NetFSMountURLSync(url as CFURL, nil, nil, nil, opts, nil, &points)
            let paths = (points?.takeRetainedValue() as? [String]) ?? []
            var point = paths.first.map { URL(filePath: $0, directoryHint: .isDirectory) }
            if point == nil, rc == 0 || rc == EEXIST { point = Self.existingMount(for: url) }
            let mounted = point
            let failure: ConnectionDiagnostic?
            if mounted != nil {
                ConnectionDiagnostic.event(kind, "Mounted", port: url.port)
                failure = nil
            } else if rc == -128 {
                failure = nil
            } else {
                let summary = rc == 0 || rc == EEXIST
                    ? "macOS did not return a mount point."
                    : "macOS couldn’t mount the network share."
                failure = ConnectionDiagnostic(kind: kind, stage: "Mount with macOS", summary: summary,
                                               reason: "NetFS \(rc)", port: url.port).recorded()
            }
            await MainActor.run {
                self.finishConnection(at: mounted, address: url, error: failure)
            }
        }
    }

    nonisolated private static func existingMount(for address: URL) -> URL? {
        let path = address.pathComponents.filter { $0 != "/" }
        guard !path.isEmpty else { return nil }
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeURLForRemountingKey],
                                                            options: [.skipHiddenVolumes]) ?? []
        let matches = volumes.compactMap { volume -> URL? in
            guard let remote = try? volume.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting,
                  remote.scheme?.lowercased() == address.scheme?.lowercased(),
                  remote.host?.lowercased() == address.host?.lowercased(), remote.port == address.port else { return nil }
            if let user = address.user, user != remote.user { return nil }
            let prefix = remote.pathComponents.filter { $0 != "/" }
            guard !prefix.isEmpty, path.starts(with: prefix) else { return nil }
            let remainder = Array(path.dropFirst(prefix.count))
            guard remainder.allSatisfy(SavedConnection.validSegment) else { return nil }
            return remainder.reduce(volume) { $0.appending(path: $1, directoryHint: .isDirectory) }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func finishConnection(at url: URL? = nil, address: URL? = nil, error: ConnectionDiagnostic? = nil) {
        let complete = connectionFinished
        connectionFinished = nil
        connecting = nil
        if let url, let address { complete?(.mounted(url, address: address)) }
        else if let error { complete?(.failed(error)) }
        else { complete?(.noMountPoint) }
    }

    // MARK: Address scan (servers that do not announce themselves)

    func refresh() {
        guard isEnabled else { return }
        if browsers.isEmpty { start(); return }
        scanTask?.cancel()
        searched = false
        startScanning()
    }

    /// Looks for file servers (TCP port 445) in the local subnet, now and every two minutes.
    private func startScanning() {
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                for await update in Self.scanUpdates() {
                    guard !Task.isCancelled, let self else { return }
                    self.applyScan(update)
                }
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    private func applyScan(_ update: ScanUpdate) {
        switch update {
        case .found(let address):
            guard scanned[address] == nil else { return }
            scanned[address] = NetworkServer(name: address, type: "_smb._tcp.", host: address)
        case .named(let address, let name):
            scanned[address] = NetworkServer(name: name, type: "_smb._tcp.", host: address)
        case .completed(let addresses):
            scanned = scanned.filter { addresses.contains($0.key) }
            searched = true
        }
        publishServers()
    }

    private func publishServers() {
        var byName: [String: NetworkServer] = [:]
        for server in announced {
            let key = server.name.lowercased()
            if byName[key] == nil || server.type == "_smb._tcp." { byName[key] = server }
        }
        let result = (Array(byName.values) + scanned.values.filter { byName[$0.name.lowercased()] == nil })
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        if result != servers { servers = result }
    }

    nonisolated private final class OneShot: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if fired { return false }
            fired = true
            return true
        }
    }

    nonisolated private static func ipString(_ ip: UInt32) -> String {
        "\(ip >> 24).\((ip >> 16) & 255).\((ip >> 8) & 255).\(ip & 255)"
    }

    /// The local IPv4 addresses and the host addresses to check (the subnet of each active interface, at most a /24).
    nonisolated private static func localHosts() -> (own: Set<UInt32>, hosts: [UInt32]) {
        var own = Set<UInt32>()
        var hosts: [UInt32] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return (own, hosts) }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  let maskPtr = ifa.pointee.ifa_netmask else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let a = ip >> 24, b = (ip >> 16) & 255
            let isPrivate = a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            own.insert(ip)
            guard isPrivate else { continue }
            let useMask = mask < 0xFFFFFF00 ? 0xFFFFFF00 : mask
            let network = ip & useMask
            let count = ~useMask &+ 1
            guard count >= 4 else { continue }
            for offset in 1..<(count - 1) {
                let host = network + offset
                if host != ip, !hosts.contains(host) { hosts.append(host) }
            }
        }
        return (own, hosts)
    }

    nonisolated private static func probe(_ ip: UInt32) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let conn = NWConnection(host: NWEndpoint.Host(ipString(ip)), port: 445, using: .tcp)
            let once = OneShot()
            let finish: @Sendable (Bool) -> Void = { ok in
                if once.fire() {
                    conn.cancel()
                    cont.resume(returning: ok)
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2) { finish(false) }
        }
    }

    /// The computer's name from reverse DNS (what the router knows it as), first part only.
    nonisolated private static func hostName(_ ip: UInt32) -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = in_addr_t(ip.bigEndian)
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let name = String(cString: buffer).split(separator: ".").first.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }

    nonisolated private enum ScanUpdate: Sendable {
        case found(String)
        case completed(Set<String>)
        case named(String, String)
    }

    private static func scanUpdates() -> AsyncStream<ScanUpdate> {
        AsyncStream { continuation in
            let worker = Task.detached(priority: .utility) {
                defer { continuation.finish() }
                await scanSubnets(into: continuation)
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    nonisolated private static func scanSubnets(into updates: AsyncStream<ScanUpdate>.Continuation) async {
        let local = localHosts()
        var hits: [UInt32] = []
        await withTaskGroup(of: (UInt32, Bool).self) { group in
            var iterator = local.hosts.lazy.filter { !local.own.contains($0) }.makeIterator()
            for _ in 0..<64 {
                guard let ip = iterator.next(), !Task.isCancelled else { break }
                group.addTask { (ip, await probe(ip)) }
            }
            for await (ip, ok) in group {
                guard !Task.isCancelled else { break }
                if ok {
                    hits.append(ip)
                    updates.yield(.found(ipString(ip)))
                }
                if let next = iterator.next() { group.addTask { (next, await probe(next)) } }
            }
        }
        guard !Task.isCancelled else { return }
        updates.yield(.completed(Set(hits.map(ipString))))
        for ip in hits {
            guard !Task.isCancelled else { return }
            if let name = hostName(ip) { updates.yield(.named(ipString(ip), name)) }
        }
    }

    // MARK: Browser delegate

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let item = NetworkServer(name: service.name, type: service.type)
        let browserID = ObjectIdentifier(browser)
        Task { @MainActor in
            guard item.name != self.ownName,
                  self.browsers.contains(where: { ObjectIdentifier($0) == browserID }) else { return }
            self.announced.insert(item)
            self.publishServers()
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let item = NetworkServer(name: service.name, type: service.type)
        let browserID = ObjectIdentifier(browser)
        Task { @MainActor in
            guard self.browsers.contains(where: { ObjectIdentifier($0) == browserID }) else { return }
            self.announced.remove(item)
            self.publishServers()
        }
    }

    // MARK: Resolve delegate

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let host = (sender.hostName ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let kind: ConnectionKind = sender.type.hasPrefix("_afp") ? .afp : .smb
        let key = ObjectIdentifier(sender)
        Task { @MainActor in
            guard let resolving = self.resolving, ObjectIdentifier(resolving) == key else { return }
            self.resolving = nil
            if !host.isEmpty, let url = URL(string: "\(kind.rawValue)://\(host)") {
                self.mount(url)
            } else {
                self.finishConnection(error: Self.bonjourFailure(kind))
            }
        }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let kind: ConnectionKind = sender.type.hasPrefix("_afp") ? .afp : .smb
        let key = ObjectIdentifier(sender)
        Task { @MainActor in
            guard let resolving = self.resolving, ObjectIdentifier(resolving) == key else { return }
            self.resolving = nil
            self.finishConnection(error: Self.bonjourFailure(kind))
        }
    }

    nonisolated private static func bonjourFailure(_ kind: ConnectionKind) -> ConnectionDiagnostic {
        ConnectionDiagnostic(kind: kind, stage: "Resolve Bonjour service", summary: "Filetor+ couldn’t find the shared server’s address.",
                             reason: "Bonjour resolution failed").recorded()
    }
}
