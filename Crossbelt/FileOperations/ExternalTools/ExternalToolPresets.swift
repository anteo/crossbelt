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
        return conversions + ExternalFileToolPreset.allCases.map(\.preset)
    }

    private static func imageConversionScript(format: String, suffix: String) -> String {
        #"""
        input="$1"
        temp_file=$(crossbelt_temp_path \#(suffix)) || exit 1
        /usr/bin/sips -s format \#(format) "$input" --out "$temp_file" >/dev/null || exit 1
        crossbelt_save_output "$temp_file" "${input:r}.\#(suffix)"
        """#
    }
}

enum ExternalFileToolPreset: String, CaseIterable {
    case rotateLeft = "0FA6788F-8350-4EC3-9C48-545930124E8A"
    case rotateRight = "6817F969-787C-41F4-A9C1-C8B8DD8FDC3D"
    case compress = "76EE832A-7B69-4C5F-813E-93931760EF2C"
    case decompress = "1385CA52-3FF6-4448-A4AF-A02DDF1EAC20"
    case stripMetadata = "79144A3E-350C-4BD6-9715-63F88E01B22C"

    var id: UUID { UUID(uuidString: rawValue)! }

    var requirement: PaneCommandRequirement {
        switch self {
        case .rotateLeft, .rotateRight, .stripMetadata: .selection(.write)
        case .compress: .archiveOutput(.createFile)
        case .decompress: .archiveOutput(.createDirectory)
        }
    }

    var preset: ExternalToolPreset {
        switch self {
        case .rotateLeft, .rotateRight:
            let name = self == .rotateLeft ? L10n.text("Rotate Left") : L10n.text("Rotate Right")
            let degrees = self == .rotateLeft ? 270 : 90
            let tool = ExternalTool(id: id, name: name, kind: .script,
                                    script: #"/usr/bin/sips -r \#(degrees) "$1" >/dev/null"#,
                                    mimeTypes: "image/*", runPerFile: true)
            return ExternalToolPreset(tool: tool, revision: 1)
        case .compress:
            let tool = ExternalTool(id: id, name: L10n.text("Compress"), kind: .script, script: Self.compressScript)
            return ExternalToolPreset(tool: tool, revision: 1)
        case .decompress:
            let tool = ExternalTool(id: id, name: L10n.text("Decompress"), kind: .script, script: Self.decompressScript,
                                    extensions: "zip tar gz tgz bz2 tbz tbz2 xz txz", runPerFile: true)
            return ExternalToolPreset(tool: tool, revision: 3)
        case .stripMetadata:
            let tool = ExternalTool(id: id, name: L10n.text("Strip Metadata"), kind: .script,
                                    script: Self.stripMetadataScript, mimeTypes: "image/*", runPerFile: true)
            return ExternalToolPreset(tool: tool, revision: 1)
        }
    }

    private static var stripMetadataScript: String {
        let missingTool = L10n.text("ExifTool is missing. To install, run brew install exiftool.")
            .replacingOccurrences(of: "'", with: "'\\''")
        return #"""
        PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin"
        if ! command -v exiftool >/dev/null; then
            print -ru2 -- '\#(missingTool)'
            exit 127
        fi

        input="$1"
        extension="${input:e}"
        temp_file=$(crossbelt_temp_path "$extension") || exit 1
        command exiftool -q -EXIF:all= -GPS:all= -IPTC:all= -XMP:all= \
            -tagsFromFile @ -IFD0:Orientation -ColorSpaceTags -o "$temp_file" "$input" || exit 1
        crossbelt_save_output "$temp_file" "${input:r}-clean${extension:+.$extension}"
        """#
    }

    private static let compressScript = #"""
    archive=$(crossbelt_temp_path zip) || exit 1
    if (( $# == 1 )); then
        name="${1:t}.zip"
        /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$1" "$archive" || exit 1
    else
        name=Archive.zip
        sources=()
        for input in "$@"; do
            if [[ ! "${input:h}" -ef . ]]; then
                print -ru2 -- "Not in the active folder: $input"
                exit 1
            fi
            sources+=("./${input:t}")
        done
        /usr/bin/zip -qry "$archive" -- "${sources[@]}" || exit 1
    fi
    crossbelt_save_output "$archive" "$PWD/$name"
    """#

    private static let decompressScript = #"""
        # Extract on the destination volume so publishing the contents doesn't copy the data again.
        staging=$(/usr/bin/mktemp -d "$PWD/.crossbelt-unpack.XXXXXXXX") || exit 1
        trap '/bin/rm -rf -- "$staging"' EXIT
        /usr/bin/tar -xf "$1" --mac-metadata -C "$staging" || exit 1

        name="${1:t:r}"
        if [[ -z "$name" || "$name" == . || "$name" == .. ]]; then name="${1:t}"; fi
        base="$name"
        suffix=''
        if [[ "$name" == ?*.* ]]; then
            base="${name:r}"
            suffix=".${name:e}"
        fi

        number=1
        destination="$PWD/$name"
        while ! /bin/mkdir -- "$destination" 2>/dev/null; do
            if [[ ! -e "$destination" && ! -L "$destination" ]]; then
                print -ru2 -- "Could not create folder: $destination"
                exit 1
            fi
            (( number += 1 ))
            destination="$PWD/$base $number$suffix"
        done

        contents=("$staging"/*(DN))
        if (( ${#contents} == 1 )); then
            root="${contents[1]}"
            if [[ "${root:t}" == "$name" && -d "$root" && ! -L "$root" ]]; then
                contents=("$root"/*(DN))
            fi
        fi
        if (( ${#contents} )); then
            /bin/mv -n -- "${contents[@]}" "$destination/" || exit 1
        fi
        print -r -- "$destination"
        """#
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
