import SwiftUI
import Observation

/// Checks the latest GitHub release and compares it with the installed version.
@Observable
final class UpdateChecker {
    enum State: Equatable {
        case idle, checking, upToDate
        case available(version: String, url: URL)
        case failed(String)
    }

    private struct Version {
        let major: Int
        let minor: Int
        let patch: Int

        init?(_ value: String) {
            let components = value.split(separator: ".", omittingEmptySubsequences: false)
            guard components.count == 3,
                  let major = Int(components[0]), major >= 0,
                  let minor = Int(components[1]), minor >= 0,
                  let patch = Int(components[2]), patch >= 0 else { return nil }
            self.major = major
            self.minor = minor
            self.patch = patch
            guard label == value else { return nil }
        }

        var label: String { "\(major).\(minor).\(patch)" }

        func isNewer(than other: Version) -> Bool {
            (major, minor, patch) > (other.major, other.minor, other.patch)
        }
    }

    static let repo = "anteo/filetor-plus"
    private static let installedVersion: Version? = {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return nil }
        return Version(version)
    }()
    static var installedVersionLabel: String { installedVersion?.label ?? "?" }

    var state: State = .idle
    /// Set once per new version by an automatic check. Drives the "update available" dialog.
    var promptVersion: String?
    /// True during any check, including a re-check while an update is already known.
    var checking = false

    /// True while a newer release exists. Drives the dot on the Settings button.
    var isAvailable: Bool {
        if case .available = state { return true }
        return false
    }

    var installed: String { Self.installedVersionLabel }

    @MainActor
    func check(automatic: Bool = false) async {
        checking = true
        // A manual check lasts at least a moment, so every click visibly does something.
        let started = Date.now
        await performCheck(automatic: automatic)
        if !automatic {
            let rest = 0.7 - Date.now.timeIntervalSince(started)
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        }
        checking = false
    }

    @MainActor
    private func performCheck(automatic: Bool) async {
        // A background re-check keeps showing a known update instead of flickering to "Checking…".
        let previous = state
        if !isAvailable { state = .checking }
        guard let installed = Self.installedVersion else {
            state = .failed(L10n.text("Could not read the installed version."))
            return
        }
        guard let api = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") else { return }
        do {
            var req = URLRequest(url: api)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: req)
            if (response as? HTTPURLResponse)?.statusCode == 404 {
                state = isAvailable ? previous : .failed(L10n.text("No release published yet."))
                return
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String, tag.hasPrefix("v"),
                  let latest = Version(String(tag.dropFirst())) else {
                state = isAvailable ? previous : .failed(L10n.text("Could not read the latest release."))
                return
            }
            let page = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? URL(string: "https://github.com/\(Self.repo)/releases")!
            if latest.isNewer(than: installed) {
                state = .available(version: latest.label, url: page)
                if automatic, UserDefaults.standard.string(forKey: "lastPromptedUpdate") != latest.label {
                    UserDefaults.standard.set(latest.label, forKey: "lastPromptedUpdate")
                    promptVersion = latest.label
                }
            } else {
                state = .upToDate
            }
        } catch {
            state = isAvailable ? previous : .failed(L10n.text("Could not reach GitHub."))
        }
    }

    var message: String {
        switch state {
        case .idle: return ""
        case .checking: return L10n.text("Checking…")
        case .upToDate: return L10n.text("Filetor+ is up to date.")
        case .available(let v, _): return L10n.format("Version %@ is available.", "\(v)")
        case .failed(let m): return m
        }
    }
}
