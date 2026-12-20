import Crypto
import Foundation

struct ExternalToolPreset {
    nonisolated struct ScriptVersion: Codable, Equatable {
        let revision: Int
        let text: String

        func matches(_ candidate: String) -> Bool { text.utf8.elementsEqual(candidate.utf8) }
    }

    let tool: ExternalTool
    let script: ScriptVersion

    init(tool: ExternalTool, revision: Int) {
        self.tool = tool
        script = ScriptVersion(revision: revision, text: tool.script)
    }

    static var bundled: [Self] {
        let formats = [
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E01", "PNG", "png", 2),
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E02", "JPEG", "jpg", 2),
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E03", "HEIC", "heic", 2),
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E04", "TIFF", "tiff", 2),
        ]
        let conversions = formats.map { id, format, suffix, revision in
            let script = imageConversionScript(format: format.lowercased(), suffix: suffix)
            let tool = ExternalTool(id: UUID(uuidString: id)!, name: L10n.format("Convert to %@", format),
                                    kind: .script, script: script, mimeTypes: "image/*", runPerFile: true)
            return Self(tool: tool, revision: revision)
        }
        return conversions
    }

    private static func imageConversionScript(format: String, suffix: String) -> String {
        #"""
        input="$1"
        temp_file=$(filetor_temp_path \#(suffix)) || exit 1
        /usr/bin/sips -s format \#(format) "$input" --out "$temp_file" >/dev/null || exit 1
        filetor_save_output "$temp_file" "${input:r}.\#(suffix)"
        """#
    }
}

enum LegacyExternalToolPresets {
    // Frozen fingerprints for installations made before script versions were stored.
    static let groups: [(installKey: String, revisions: [String: [String: Int]])] = [
        ("externalTools.imageConversionPresetsAdded", [
            "42F538C3-C00C-4AD4-81D0-3B490AE55E01": [
                "Mtkv10cW+3kA3VwbinzwLgToQwOw/+VZbV+za4q40Ak=": 1,
                "hchKwiat8XxIZChrQNH0a3bKKLrabFx0MhI5lC/XM6A=": 2,
            ],
            "42F538C3-C00C-4AD4-81D0-3B490AE55E02": [
                "E23ElxoqRWUMbXFJnmZPZZKw07IzB5bucPqMOy/Ol2A=": 1,
                "WCMrpO5w6xaLMlPezDYSPXAujAeSLHxIrphQAe5JXM4=": 2,
            ],
            "42F538C3-C00C-4AD4-81D0-3B490AE55E03": [
                "YbtH4BH3M7pEAgRhpwjFG2ZgBA10a9cZ7voZFunr8sY=": 1,
                "MvoAu3yYy1ik7nzk6FgtYSGgHDqWhyn530IP4jGFAjY=": 2,
            ],
            "42F538C3-C00C-4AD4-81D0-3B490AE55E04": [
                "8DLjVun4eZjMs6CNXLn9P6/HJjosleIt0bRHwW+B7f4=": 1,
                "FSk99MM/ke+j0JYxPe9CRw+QJYDlptDtTR1lq9aDjkc=": 2,
            ],
        ]),
        ("externalTools.fileToolPresetsAdded", [
            "0FA6788F-8350-4EC3-9C48-545930124E8A": ["7GfF8uok1mQQAM6FVoriZxEY+vjk0F3SRAHuRUGZuwo=": 1],
            "6817F969-787C-41F4-A9C1-C8B8DD8FDC3D": ["nnIxwh8V6b97AMuUJyOFWOSUbB/aOpRqICYiOpb/fMI=": 1],
            "76EE832A-7B69-4C5F-813E-93931760EF2C": ["Muo382KlJsus3fM+eS8H+4g1YtHp2tUlPymXcVkGXMQ=": 1],
            "1385CA52-3FF6-4448-A4AF-A02DDF1EAC20": [
                "f0Zlgrt7QvLnpQip1AL7OHA/r+1lbZxfTwgtqzZS5jI=": 1,
                "2GomXlDIEmUy+Iyb7ZhI7lmIniQZPVYEfWmNZQa9WQU=": 1,
                "rGdvFctp0OY9VjUa3KUN4JY6EhX8z+UJoEtXH7RujK8=": 2,
            ],
        ]),
    ]

    static func installedScript(for tool: ExternalTool, revisions: [String: Int]) -> ExternalToolPreset.ScriptVersion? {
        guard tool.kind == .script else { return nil }
        let fingerprint = Data(SHA256.hash(data: Data(tool.script.utf8))).base64EncodedString()
        guard let revision = revisions[fingerprint] else { return nil }
        return .init(revision: revision, text: tool.script)
    }
}
