import AVFoundation
import CoreFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum LocalMediaMetadata {
    static func source(at url: URL) -> BuiltInMetadataSource? {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .image) { return .photo }
        if type.conforms(to: .audio) { return .audio }
        return nil
    }

    @concurrent
    static func read(at url: URL, source: BuiltInMetadataSource) async -> FileContentMetadata? {
        guard isReadable(url) else { return nil }
        switch source {
        case .photo:
            guard let image = CGImageSourceCreateWithURL(url as CFURL, imageOptions),
                  let properties = imageProperties(image, at: 0) else { return nil }
            return imageMetadata(properties)
        case .audio:
            let asset = AVURLAsset(url: url)
            return await audioMetadata(asset, items: (try? await asset.load(.metadata)) ?? [])
        }
    }

    @concurrent
    static func readFields(at url: URL, requested: Set<String>?) async -> [String: MetadataValue]? {
        guard isReadable(url), let source = source(at: url) else { return nil }
        var fields = RawFields(requested: requested)
        let needsDerivedValues = source.fields.contains { fields.includes($0.scriptKey) }
        switch source {
        case .photo:
            guard let image = CGImageSourceCreateWithURL(url as CFURL, imageOptions),
                  let properties = imageProperties(image, at: 0) else { return nil }
            fields.addProperties(properties)
            if needsDerivedValues { fields.addDerived(imageMetadata(properties)) }
            if fields.includes("Container"),
               let container = CGImageSourceCopyProperties(image, imageOptions) as? [CFString: Any] {
                fields.addProperties(container, prefix: "Container.")
            }
            addImageTags(image, at: 0, prefix: "XMP", to: &fields)
            let count = CGImageSourceGetCount(image)
            if fields.includes("Frames"), count > 1 {
                for index in 0..<count where fields.includes("Frames.\(index)") {
                    if let frame = imageProperties(image, at: index) {
                        fields.addProperties(frame, prefix: "Frames.\(index).")
                    }
                    addImageTags(image, at: index, prefix: "Frames.\(index).XMP", to: &fields)
                }
            }
        case .audio:
            let asset = AVURLAsset(url: url)
            guard let items = try? await asset.load(.metadata) else { return nil }
            if needsDerivedValues, let metadata = await audioMetadata(asset, items: items) {
                fields.addDerived(metadata)
            }
            if fields.includes("Audio") {
                fields.addEntries(await audioEntries(items, prefix: "Audio", requested: requested))
            }
            if fields.includes("Tracks"), let tracks = try? await asset.load(.tracks) {
                for (index, track) in tracks.enumerated() where fields.includes("Tracks.\(index)") {
                    let tags = (try? await track.load(.metadata)) ?? []
                    fields.addEntries(await audioEntries(tags, prefix: "Tracks.\(index)", requested: requested))
                }
            }
        }
        return fields.values
    }

    private static var imageOptions: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    private static func isReadable(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isRegularFile == true,
              values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current else { return false }
        return true
    }

    private static func imageProperties(_ image: CGImageSource, at index: Int) -> [CFString: Any]? {
        CGImageSourceCopyPropertiesAtIndex(image, index, imageOptions) as? [CFString: Any]
    }

    private static func addImageTags(_ image: CGImageSource, at index: Int, prefix: String, to fields: inout RawFields) {
        guard fields.includes(prefix), let metadata = CGImageSourceCopyMetadataAtIndex(image, index, imageOptions) else { return }
        let options = [kCGImageMetadataEnumerateRecursively: true] as CFDictionary
        let requested = fields.requested
        var entries: [String: MetadataValue] = [:]
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, options) { path, tag in
            let key = "\(prefix).\(path)"
            if RawFields.includes(key, in: requested), let value = CGImageMetadataTagCopyValue(tag) {
                entries[key] = .foundation(value)
            }
            return true
        }
        fields.addEntries(entries)
    }

    private static func imageMetadata(_ properties: [CFString: Any]) -> FileContentMetadata {
        var metadata: FileContentMetadata = [:]
        if let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 {
            metadata[.dimensions] = FileMetadataValue("\(width)×\(height)",
                                                      value: .dimensions(width: Int64(width), height: Int64(height)))
        }
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let value = cleanText(exif[kCGImagePropertyExifDateTimeOriginal] as? String) {
            metadata[.captureDate] = captureDate(value)
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let model = cleanText(tiff[kCGImagePropertyTIFFModel] as? String) {
            metadata[.cameraModel] = FileMetadataValue(model)
        }
        return metadata
    }

    private static func captureDate(_ value: String) -> FileMetadataValue? {
        // Preserve the clock time written by the camera, including when its timezone is unknown.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: value) else { return nil }
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let display = formatter.string(from: date)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return FileMetadataValue(display, filename: formatter.string(from: date),
                                 value: .localDateTime(display.replacingOccurrences(of: " ", with: "T")))
    }

    private static func audioMetadata(_ asset: AVURLAsset, items: [AVMetadataItem]) async -> FileContentMetadata? {
        var metadata: FileContentMetadata = [:]
        let common = (try? await asset.load(.commonMetadata)) ?? []
        let identifiers: [(FileMetadataField, AVMetadataIdentifier)] = [
            (.title, .commonIdentifierTitle), (.artist, .commonIdentifierArtist), (.album, .commonIdentifierAlbumName),
        ]
        for (field, identifier) in identifiers {
            for entry in AVMetadataItem.metadataItems(from: common, filteredByIdentifier: identifier) {
                if let text = cleanText(try? await entry.load(.stringValue)) {
                    metadata[field] = FileMetadataValue(text)
                    break
                }
            }
        }
        for item in items where item.identifier == .id3MetadataTrackNumber || item.identifier == .iTunesMetadataTrackNumber {
            if let number = await trackNumber(in: item), number > 0 {
                metadata[.trackNumber] = FileMetadataValue(String(number), value: .integer(Int64(number)))
                break
            }
        }
        if let duration = try? await asset.load(.duration),
           let milliseconds = Int64(exactly: (duration.seconds * 1_000).rounded(.down)), milliseconds >= 0 {
            let seconds = Int(milliseconds / 1_000)
            let display = String(format: "%d:%02d", seconds / 60, seconds % 60)
            metadata[.duration] = FileMetadataValue(display, filename: display.replacingOccurrences(of: ":", with: "-"),
                                                    value: .duration(milliseconds))
        }
        return metadata.isEmpty ? nil : metadata
    }

    private static func audioEntries(_ items: [AVMetadataItem], prefix: String, requested: Set<String>?)
        async -> [String: MetadataValue] {
        var groups: [String: [MetadataValue]] = [:]
        for (index, item) in items.enumerated() {
            let id = item.identifier?.rawValue ?? item.key.map { "\(item.keySpace?.rawValue ?? "tag")/\($0)" } ?? "tag/\(index)"
            let key = "\(prefix).\(id)"
            guard RawFields.includes(key, in: requested), let value = try? await item.load(.value) else { continue }
            groups[key, default: []].append(.foundation(value))
        }
        return groups.mapValues { $0.count == 1 ? $0[0] : .list($0) }
    }

    private static func trackNumber(in item: AVMetadataItem) async -> Int? {
        if let text = cleanText(try? await item.load(.stringValue)),
           let track = text.split(separator: "/").first, let number = Int(track) { return number }
        if let number = try? await item.load(.numberValue) { return number.intValue }
        guard item.identifier == .iTunesMetadataTrackNumber,
              let data = try? await item.load(.dataValue), data.count >= 4 else { return nil }
        // The iTunes trkn payload starts with two reserved bytes, then the 16-bit index.
        return data.dropFirst(2).prefix(2).reduce(0) { ($0 << 8) | Int($1) }
    }

    private static func cleanText(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private struct RawFields {
        let requested: Set<String>?
        private(set) var values: [String: MetadataValue] = [:]

        static func includes(_ key: String, in requested: Set<String>?) -> Bool {
            requested?.contains { $0 == key || $0.hasPrefix(key + ".") } ?? true
        }

        func includes(_ key: String) -> Bool { Self.includes(key, in: requested) }

        mutating func addDerived(_ fields: FileContentMetadata) {
            for (field, value) in fields { add(field.scriptKey, value.value) }
        }

        mutating func addProperties(_ properties: [CFString: Any], prefix: String = "") {
            for (key, value) in properties {
                let path = prefix + MetadataValue.propertyKey(key as String)
                if includes(path) { add(path, .foundation(value, normalizePropertyKeys: true)) }
            }
        }

        mutating func addEntries(_ entries: [String: MetadataValue]) {
            for (key, value) in entries { add(key, value) }
        }

        private mutating func add(_ path: String, _ value: MetadataValue) {
            guard includes(path) else { return }
            if requested?.contains(path) == true { values[path] = value }
            switch value {
            case .object(let children) where !children.isEmpty:
                for (name, child) in children { add(path + "." + name, child) }
            case .list(let elements) where requested != nil:
                for (index, element) in elements.enumerated() { add(path + ".\(index)", element) }
            case .dimensions(let width, let height) where requested != nil:
                add(path + ".width", .integer(width))
                add(path + ".height", .integer(height))
            default:
                if requested == nil { values[path] = value }
            }
        }
    }
}

extension MetadataValue {
    nonisolated static func propertyKey(_ key: String) -> String {
        key.hasPrefix("{") && key.hasSuffix("}") ? String(key.dropFirst().dropLast()) : key
    }

    nonisolated static func foundation(_ value: Any, normalizePropertyKeys: Bool = false) -> Self {
        switch value {
        case let text as String: return .text(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .boolean(number.boolValue) }
            if let integer = Int64(number.stringValue) { return .integer(integer) }
            if let unsigned = UInt64(number.stringValue) { return .unsignedInteger(unsigned) }
            return number.doubleValue.isFinite ? .decimal(number.doubleValue) : .text(number.stringValue)
        case let data as Data: return .text(data.base64EncodedString())
        case let date as Date: return .dateTime(date.formatted(.iso8601.time(includingFractionalSeconds: true)))
        case let array as [Any]: return .list(array.map { foundation($0, normalizePropertyKeys: normalizePropertyKeys) })
        case let dictionary as [String: Any]:
            let children = dictionary.map { key, child in
                let name = normalizePropertyKeys ? propertyKey(key) : key
                return (name, foundation(child, normalizePropertyKeys: normalizePropertyKeys))
            }
            return .object(Dictionary(children, uniquingKeysWith: { first, _ in first }))
        case is NSNull: return .null
        default:
            let reference = value as CFTypeRef
            if CFGetTypeID(reference) == CGImageMetadataTagGetTypeID(),
               let child = CGImageMetadataTagCopyValue(reference as! CGImageMetadataTag) {
                return foundation(child, normalizePropertyKeys: normalizePropertyKeys)
            }
            return .text(String(describing: value))
        }
    }
}
