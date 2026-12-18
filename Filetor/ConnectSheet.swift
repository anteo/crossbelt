import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ConnectSheet: View {
    private let app: AppModel
    private let request: ConnectionSheetRequest
    @Environment(\.dismiss) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @State private var draft: SavedConnection
    @State private var server: String
    @State private var transport: String
    @State private var secrets: ConnectionSecrets
    @State private var username: String
    @State private var remember: Bool
    @State private var save: Bool
    @State private var showAdvanced = false
    @State private var pickKey = false
    @State private var error: String?
    @State private var diagnostic: ConnectionDiagnostic?
    @State private var verification: SSHHostVerification?
    @State private var attempt: Task<Void, Never>?

    init(app: AppModel, request: ConnectionSheetRequest) {
        self.app = app
        self.request = request
        let stored = app.connections.secrets(request.connection.id)
        let active = request.purpose == .save ? app.connectionSessions.active[request.connection.id]?.secrets : nil
        let initial = request.connection
        var parts = URLComponents(string: initial.address)
        let user = initial.kind == .sftp ? parts?.user ?? "" : ""
        let scheme = parts?.scheme?.lowercased()
        if initial.kind == .sftp { parts?.user = nil }
        _draft = State(initialValue: initial)
        _server = State(initialValue: parts.map(Self.withoutScheme) ?? "")
        _transport = State(initialValue: scheme == "http" ? "http" : "https")
        _username = State(initialValue: user)
        _secrets = State(initialValue: stored ?? active ?? ConnectionSecrets())
        _remember = State(initialValue: stored != nil)
        _save = State(initialValue: app.connections.item(request.connection.id) != nil)
        _error = State(initialValue: request.error)
        _diagnostic = State(initialValue: request.diagnostic)
        _verification = State(initialValue: request.verification)
        _showAdvanced = State(initialValue: request.connection.pathStyle || stored?.sessionToken.isEmpty == false)
    }

    private var scale: CGFloat { UIScale.value(textSize) }
    private var connecting: Bool { attempt != nil }
    private var isSaved: Bool { app.connections.item(draft.id) != nil }
    private var savingOnly: Bool { request.purpose != .connect }
    private var savesConnection: Bool { savingOnly || save || isSaved }
    private var editable: Bool { request.purpose == .edit || (request.purpose == .connect && !isSaved) }
    private var usesSecrets: Bool { !draft.kind.usesSystemMount }
    private var usesHTTPTransport: Bool { draft.kind == .webdav || draft.kind == .s3 }
    private var scheme: String { usesHTTPTransport ? transport : draft.kind.rawValue }

    private var configured: SavedConnection {
        var item = draft
        var parts = addressComponents(server)
        if item.kind == .sftp, !username.isEmpty { parts?.user = username }
        item.address = parts?.string ?? ""
        return item
    }

    private static func hasScheme(_ address: String) -> Bool {
        address.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
    }

    nonisolated private static func withoutScheme(_ address: URLComponents) -> String {
        var parts = address
        parts.scheme = nil
        let text = parts.string ?? ""
        return text.hasPrefix("//") ? String(text.dropFirst(2)) : text
    }

    private func acceptsScheme(_ value: String) -> Bool {
        if usesHTTPTransport { return value == "https" || value == "http" }
        return value == scheme
    }

    private var addressError: String? {
        let text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.hasScheme(text), let inputScheme = URLComponents(string: text)?.scheme?.lowercased(),
              !acceptsScheme(inputScheme) else { return nil }
        return "Choose the protocol that matches the pasted address."
    }

    private func addressComponents(_ input: String) -> URLComponents? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = Self.hasScheme(text) ? text : "\(scheme)://\(text)"
        guard var parts = URLComponents(string: full), let inputScheme = parts.scheme?.lowercased(),
              parts.host?.isEmpty == false else { return nil }
        guard acceptsScheme(inputScheme) else { return nil }
        parts.scheme = inputScheme
        return parts
    }

    private func setServer(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.hasScheme(text), var parts = addressComponents(text),
              parts.password == nil, parts.query == nil, parts.fragment == nil else {
            server = input
            return
        }
        if usesHTTPTransport, let selected = parts.scheme { transport = selected }
        if draft.kind == .sftp, let user = parts.user {
            username = user
            parts.user = nil
        }
        server = Self.withoutScheme(parts)
    }

    private var canRemember: Bool {
        draft.kind == .sftp ? !secrets.password.isEmpty : secrets.isUsable(for: configured)
    }

    private var canSubmit: Bool {
        let item = configured
        guard item.url != nil, item.startPath.allSatisfy(SavedConnection.validSegment) else { return false }
        return item.kind == .sftp || (savingOnly && !remember) || secrets.isUsable(for: item)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * scale) {
            Label(request.purpose == .edit ? "Edit Connection" : (savingOnly ? "Save Connection" : "Connect to Server"),
                  systemImage: draft.kind.icon)
                .font(.system(size: 21 * scale, weight: .semibold))

            Form {
                if editable {
                    Picker("Protocol", selection: $draft.kind) {
                        ForEach(ConnectionKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    .onChange(of: draft.kind) { _, kind in
                        server = kind == .s3 ? "s3.amazonaws.com" : ""
                        transport = "https"
                        draft.startPath = []
                        draft.keyFile = nil
                        username = ""
                        secrets = ConnectionSecrets()
                        remember = false
                        verification = nil
                        error = nil
                        diagnostic = nil
                    }
                }
                TextField("Name", text: $draft.name, prompt: Text(configured.title))
                    .disabled(!savesConnection || (isSaved && request.purpose == .connect))
                if editable {
                    TextField(draft.kind == .s3 ? "Endpoint" : "Address",
                              text: Binding(get: { server }, set: setServer), prompt: Text(addressExample))
                    if usesHTTPTransport {
                        Picker("Transport", selection: $transport) {
                            Text("HTTPS").tag("https")
                            Text("HTTP").tag("http")
                        }
                        .pickerStyle(.segmented)
                    }
                    if draft.kind == .sftp { TextField("Username", text: $username) }
                    if draft.kind == .s3 {
                        TextField("Bucket", text: $draft.bucket)
                        TextField("Region", text: $draft.region)
                        TextField("Prefix", text: $draft.prefix)
                    }
                } else {
                    LabeledContent("Server", value: server)
                    if usesHTTPTransport { LabeledContent("Transport", value: transport.uppercased()) }
                    if draft.kind == .sftp { LabeledContent("Username", value: username) }
                }

                if request.purpose == .edit {
                    TextField("Starting Folder", text: Binding(
                        get: { draft.startPath.joined(separator: "/") },
                        set: { draft.startPath = $0.split(separator: "/").map(String.init) }
                    ), prompt: Text("/"))
                }
                if request.purpose != .save {
                    if draft.kind == .sftp {
                        if editable {
                            LabeledContent("SSH Key") {
                                HStack {
                                    if let name = draft.keyFile?.lastPathComponent {
                                        Text(name).lineLimit(1)
                                        Button("Remove") { draft.keyFile = nil }
                                    }
                                    Button(draft.keyFile == nil ? "Choose Key…" : "Change…") { pickKey = true }
                                }
                            }
                        }
                        SecureField(draft.keyFile == nil ? "Password" : "Key Passphrase", text: $secrets.password)
                    } else if draft.kind == .s3 {
                        TextField("Access Key ID", text: $secrets.accessKey)
                        SecureField("Secret Access Key", text: $secrets.password)
                        DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                            SecureField("Session Token", text: $secrets.sessionToken)
                            if editable { Toggle("Use path-style addressing", isOn: $draft.pathStyle) }
                        }
                    }
                }
                if usesSecrets {
                    Toggle("Remember credentials in Keychain", isOn: Binding(
                        get: { savesConnection && remember && canRemember },
                        set: { remember = $0 }
                    ))
                    .disabled(!savesConnection || !canRemember)
                }
                if !savingOnly && !isSaved {
                    Toggle("Save to Connections", isOn: $save)
                }
            }
            .formStyle(.columns)
            .disabled(connecting)
            .onChange(of: configured.address) { old, new in
                verification = nil
                error = nil
                diagnostic = nil
                let before = URLComponents(string: old)
                let after = URLComponents(string: new)
                if draft.kind == .s3, !isSaved, let host = after?.host, host != before?.host {
                    draft.pathStyle = !host.hasSuffix(".amazonaws.com")
                }
                if request.purpose == .edit,
                   before?.host != after?.host || before?.port != after?.port
                    || before?.scheme != after?.scheme || before?.user != after?.user {
                    secrets = ConnectionSecrets()
                    remember = false
                }
            }

            VStack(spacing: 8 * scale) {
                connectionFeedback
                HStack(spacing: 10 * scale) {
                    if connecting { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") {
                        attempt?.cancel()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button(savingOnly ? "Save" : (verification?.changed == false ? "Trust and Connect" : "Connect"), action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSubmit || connecting || verification?.changed == true)
                }
            }
        }
        .padding(22 * scale)
        .frame(width: 530 * scale)
        .interactiveDismissDisabled(connecting)
        .fileImporter(isPresented: $pickKey, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            if case .success(let files) = result { draft.keyFile = files.first }
            else if case .failure(let failure) = result { error = failure.localizedDescription }
        }
    }

    private var connectionFeedback: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 8 * scale) {
                if let verification {
                    let summary = verification.changed ? "The SSH host key has changed." : "Verify the SSH host key."
                    Text(verbatim: "\(summary) \(verification.fingerprint)")
                        .foregroundStyle(verification.changed ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                } else if let message = connectionErrorMessage {
                    Text(verbatim: message)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let diagnostic {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(diagnostic.report, forType: .string)
                        } label: {
                            Label("Copy Details", systemImage: "doc.on.doc")
                                .labelStyle(.iconOnly)
                                .frame(width: 22 * scale, height: 22 * scale)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help("Copy Details")
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 52 * scale)
    }

    private var connectionErrorMessage: String? {
        if let diagnostic {
            return "\(diagnostic.summary) (\(diagnostic.stage) · \(diagnostic.reason))"
        }
        return error ?? addressError
    }

    private var addressExample: String {
        switch draft.kind {
        case .smb: "nas.local/share"
        case .webdav: "server.example/dav/"
        case .nfs: "server.example/export"
        case .afp: "mac.local/share"
        case .sftp: "server.example:2222"
        case .s3: "s3.amazonaws.com"
        }
    }

    private func submit() {
        guard canSubmit, !connecting, let address = configured.url else { return }
        error = nil
        diagnostic = nil
        let rememberCredentials = remember && canRemember
        var item = configured
        item.address = address.absoluteString
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if savingOnly {
            do {
                let previous = app.connections.item(item.id)
                let previousSecrets = app.connections.secrets(item.id)
                try app.persistConnection(item, credentials: secrets, remember: rememberCredentials)
                if let previous, !previous.matchesEndpoint(item) || (usesSecrets && previousSecrets != (rememberCredentials ? secrets : nil)) {
                    app.disconnectConnection(previous)
                }
                for path in request.favoritePaths {
                    app.favorites.insert([item.favorite(at: path)], before: nil)
                }
                dismiss()
            } catch { self.error = error.localizedDescription }
            return
        }

        attempt = Task {
            defer { attempt = nil }
            do {
                if let verification, !verification.changed { try app.connections.trust(verification.key, for: address) }
                let opened = try await app.activateConnection(item, credentials: secrets, in: request.pane, path: request.targetPath)
                try Task.checkCancellation()
                if save || isSaved {
                    do { try app.persistConnection(opened, credentials: secrets, remember: rememberCredentials) }
                    catch {
                        app.alert = error.localizedDescription
                        app.connectionSheet = nil
                        return
                    }
                }
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch let failure as SSHHostVerification {
                if !Task.isCancelled { verification = failure }
            } catch let failure as ConnectionDiagnostic {
                if !Task.isCancelled {
                    verification = nil
                    diagnostic = failure
                }
            } catch {
                if !Task.isCancelled {
                    verification = nil
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
