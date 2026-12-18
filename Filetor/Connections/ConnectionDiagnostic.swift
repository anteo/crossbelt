import Foundation
import OSLog

/// Use only app-defined text, numeric status codes, and error type names. Raw
/// errors can contain credentials, request URLs, or text supplied by a server.
nonisolated struct ConnectionDiagnostic: LocalizedError {
    private static let logger = Logger(subsystem: "com.anteo.Filetor", category: "Connections")

    let kind: ConnectionKind
    let stage: String
    let summary: String
    let reason: String
    var port: Int? = nil

    var errorDescription: String? { summary }

    var report: String {
        var lines = ["Filetor+ connection diagnostics", "Protocol: \(kind.title)", "Stage: \(stage)"]
        if let port { lines.append("Port: \(port)") }
        lines += ["Cause: \(reason)", summary]
        return lines.joined(separator: "\n")
    }

    @discardableResult
    func recorded() -> Self {
        Self.logger.error("\(kind.title, privacy: .public) · \(stage, privacy: .public) · port \(port ?? 0, privacy: .public) · \(reason, privacy: .public)")
        return self
    }

    static func event(_ kind: ConnectionKind, _ event: String, port: Int? = nil) {
        logger.notice("\(kind.title, privacy: .public) · \(event, privacy: .public) · port \(port ?? 0, privacy: .public)")
    }

    static func errorCode(_ error: Error) -> String {
        if let urlError = error as? URLError { return "URLSession \(urlError.errorCode)" }
        if let cocoa = error as? CocoaError { return "Cocoa \(cocoa.errorCode)" }
        return String(reflecting: type(of: error))
    }
}
