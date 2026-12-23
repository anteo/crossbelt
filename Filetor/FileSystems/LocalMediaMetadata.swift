import AVFoundation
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
}
