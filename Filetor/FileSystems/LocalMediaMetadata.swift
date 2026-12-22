import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum LocalMediaMetadata {
    private static let imageFields: Set<FileMetadataField> = [.captureDate, .dimensions, .cameraModel]
    private static let audioFields: Set<FileMetadataField> = [.title, .artist, .album, .trackNumber, .duration]

    static func fields(at url: URL) -> Set<FileMetadataField> {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) else { return [] }
        if type.conforms(to: .image) { return imageFields }
        if type.conforms(to: .audio) { return audioFields }
        return []
    }

    @concurrent
    static func read(at url: URL) async -> FileContentMetadata {
        let fields = fields(at: url)
        guard !fields.isEmpty,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isRegularFile == true,
              values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current else { return [:] }
        return fields == imageFields ? imageMetadata(at: url) : await audioMetadata(at: url)
    }

    private static func imageMetadata(at url: URL) -> FileContentMetadata {
        let options: CFDictionary = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any] else { return [:] }
        var metadata: FileContentMetadata = [:]
        if let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 {
            metadata[.dimensions] = FileMetadataValue("\(width)×\(height)")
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
        return FileMetadataValue(display, filename: formatter.string(from: date))
    }

    private static func audioMetadata(at url: URL) async -> FileContentMetadata {
        let asset = AVURLAsset(url: url)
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
        let all = (try? await asset.load(.metadata)) ?? []
        for item in all where item.identifier == .id3MetadataTrackNumber || item.identifier == .iTunesMetadataTrackNumber {
            if let number = await trackNumber(in: item), number > 0 {
                metadata[.trackNumber] = FileMetadataValue(String(number))
                break
            }
        }
        if let duration = try? await asset.load(.duration), let seconds = Int(exactly: duration.seconds.rounded(.down)), seconds >= 0 {
            let display = String(format: "%d:%02d", seconds / 60, seconds % 60)
            metadata[.duration] = FileMetadataValue(display, filename: display.replacingOccurrences(of: ":", with: "-"))
        }
        return metadata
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
