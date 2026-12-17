import Foundation
import CoreGraphics
import Darwin
import ImageIO
import UniformTypeIdentifiers
#if canImport(libwebp)
import libwebp
#endif

nonisolated struct FileObjectIdentity: Equatable, Sendable {
    private let volume: dev_t
    private let inode: ino_t
    private let birthSeconds: Int
    private let birthNanoseconds: Int

    init?(at url: URL) {
        var attributes = stat()
        guard url.isFileURL, url.path.withCString({ lstat($0, &attributes) }) == 0, attributes.st_ino != 0 else { return nil }
        volume = attributes.st_dev
        inode = attributes.st_ino
        birthSeconds = attributes.st_birthtimespec.tv_sec
        birthNanoseconds = attributes.st_birthtimespec.tv_nsec
    }

    static func require(_ expected: Self?, at url: URL) throws {
        guard let expected, Self(at: url) == expected else {
            throw NSError(domain: "Filetor.FileIdentity", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The original item at \(url.path) could not be verified."
            ])
        }
    }
}

nonisolated struct FileMutationItem: Sendable {
    let url: URL
    let identity: FileObjectIdentity?

    init(_ url: URL) {
        self.url = url
        identity = FileObjectIdentity(at: url)
    }

    func verify(at path: URL? = nil) throws { try FileObjectIdentity.require(identity, at: path ?? url) }
}

nonisolated struct BatchRenamePlan: Sendable {
    private struct Move: Sendable {
        let from: URL
        let to: URL
        let identity: FileObjectIdentity?

        var reversed: Move { Move(from: to, to: from, identity: identity) }
    }

    private struct InvalidPlan: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let steps: [Move]

    func undoWork() -> FileUndoWork {
        FileUndoWork(undo: { perform(undo: true) }, redo: { perform() })
    }

    static func nameProblem(in pairs: [(URL, String)]) -> String? {
        var destinations = Set<String>()
        for (url, name) in pairs {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "A name cannot be empty." }
            if name == "." || name == ".." || name.contains("/") || name.contains("\0") { return "\"\(name)\" is not a valid name." }
            let directory = url.deletingLastPathComponent().standardizedFileURL.path
            if !destinations.insert(directory + "/" + name).inserted {
                return "Two items in the same folder would get the name \"\(name)\"."
            }
        }
        return nil
    }

    init(_ pairs: [(URL, String)]) throws {
        if let message = Self.nameProblem(in: pairs) { throw InvalidPlan(message: message) }
        let changes = pairs.compactMap { url, name -> Move? in
            guard name != url.lastPathComponent else { return nil }
            let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
            let source = directory.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
            return Move(from: source, to: directory.appending(path: name, directoryHint: .notDirectory),
                        identity: FileObjectIdentity(at: source))
        }
        let groups = Dictionary(grouping: changes) { $0.from.deletingLastPathComponent() }
        var steps: [Move] = []

        // Finish descendants before moving their parent. Undo reverses these exact moves.
        for directory in groups.keys.sorted(by: {
            ($0.pathComponents.count, $0.path) > ($1.pathComponents.count, $1.path)
        }) {
            guard let siblings = groups[directory] else { continue }
            try Self.validate(siblings, in: directory)
            var finalMoves: [Move] = []
            for move in siblings {
                let temporary = directory.appending(path: ".filetor-\(UUID().uuidString)", directoryHint: .notDirectory)
                steps.append(Move(from: move.from, to: temporary, identity: move.identity))
                finalMoves.append(Move(from: temporary, to: move.to, identity: move.identity))
            }
            steps.append(contentsOf: finalMoves)
        }
        self.steps = steps
    }

    private static func validate(_ siblings: [Move], in directory: URL) throws {
        let sources = Set(siblings.map { $0.from.lastPathComponent })
        let destinations = Set(siblings.map { $0.to.lastPathComponent })
        guard sources.count == siblings.count, destinations.count == siblings.count else {
            throw InvalidPlan(message: "The rename contains duplicate paths in \(directory.path).")
        }
        for move in siblings {
            try FileObjectIdentity.require(move.identity, at: move.from)
            guard FileTools.exists(move.to), !sources.contains(move.to.lastPathComponent) else { continue }
            // A differently cased destination can refer to an existing source on a case-insensitive volume.
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            let matching = names.filter { $0.caseInsensitiveCompare(move.to.lastPathComponent) == .orderedSame }
            if matching.count != 1 || !matching.allSatisfy(sources.contains) {
                throw InvalidPlan(message: "\(move.to.path) already exists.")
            }
        }
    }

    func perform(undo: Bool = false) -> String? {
        let manager = FileManager.default
        let moves = undo ? steps.reversed().map(\.reversed) : steps
        var completed: [Move] = []
        for move in moves {
            do {
                try FileObjectIdentity.require(move.identity, at: move.from)
                try manager.moveItem(at: move.from, to: move.to)
                completed.append(move)
            } catch {
                var failures = ["\(move.from.path) → \(move.to.path): \(error.localizedDescription)"]
                for completedMove in completed.reversed() {
                    do {
                        try FileObjectIdentity.require(completedMove.identity, at: completedMove.to)
                        try manager.moveItem(at: completedMove.to, to: completedMove.from)
                    }
                    catch {
                        failures.append("Could not restore \(completedMove.from.path) from \(completedMove.to.path): \(error.localizedDescription)")
                    }
                }
                return failures.joined(separator: "\n")
            }
        }
        return nil
    }
}

/// Helpers that run outside the main actor (archives, folder sizes).
nonisolated enum FileTools {
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = cwd
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return error.localizedDescription }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus == 0 { return nil }
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.isEmpty ? "The command failed." : text
    }

    static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func unique(_ url: URL) -> URL {
        guard exists(url) else { return url }
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        var candidate = url
        repeat {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = dir.appending(path: name)
            n += 1
        } while exists(candidate)
        return candidate
    }

    static func compress(_ urls: [URL], in dir: URL) -> String? {
        guard let first = urls.first else { return nil }
        if urls.count == 1 {
            let dest = unique(dir.appending(path: first.lastPathComponent + ".zip"))
            return run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, dest.path])
        }
        let dest = unique(dir.appending(path: "Archive.zip"))
        return run("/usr/bin/zip", ["-r", "-y", dest.path] + urls.map(\.lastPathComponent), cwd: dir)
    }

    static let archiveExtensions: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz"]

    static func isArchive(_ url: URL) -> Bool {
        archiveExtensions.contains(url.pathExtension.lowercased())
    }

    static func decompress(_ urls: [URL], in dir: URL) -> String? {
        let urls = urls.filter(isArchive)
        if urls.isEmpty { return "Select one or more archives (zip, tar, gz, bz2, xz)." }
        var errors: [String] = []
        for url in urls {
            let dest = unique(dir.appending(path: url.deletingPathExtension().lastPathComponent))
            do { try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false) }
            catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)"); continue }
            let err: String?
            if url.pathExtension.lowercased() == "zip" {
                err = run("/usr/bin/ditto", ["-x", "-k", url.path, dest.path])
            } else {
                err = run("/usr/bin/tar", ["-xf", url.path, "-C", dest.path])
            }
            if let err { errors.append("\(url.lastPathComponent): \(err)") }
        }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    // MARK: Images (through the built-in sips tool)

    static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    /// Rotates images in place (90 = right, 270 = left), like Finder.
    static func rotate(_ urls: [URL], degrees: Int) -> String? {
        let images = urls.filter(isImage)
        if images.isEmpty { return "Select one or more image files." }
        var errors: [String] = []
        for url in images {
            if let err = run("/usr/bin/sips", ["-r", String(degrees), url.path]) {
                errors.append("\(url.lastPathComponent): \(err)")
            }
        }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    static let webPType = "org.webmproject.webp"

    /// True when the libwebp package is linked, or this macOS can write WebP through ImageIO.
    static var canWriteWebP: Bool {
        #if canImport(libwebp)
        return true
        #else
        return (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(webPType) == true
        #endif
    }

    private static func writeWebP(_ url: URL, to dest: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return "Could not read the image." }
        #if canImport(libwebp)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1 << 16,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let data = encodeWebP(image, quality: 85) else { return "Could not encode WebP." }
        do { try data.write(to: dest); return nil } catch { return error.localizedDescription }
        #else
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return "Could not read the image." }
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, webPType as CFString, 1, nil) else {
            return "This macOS cannot write WebP."
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        if let o = props?[kCGImagePropertyOrientation] { options[kCGImagePropertyOrientation] = o }
        CGImageDestinationAddImage(out, image, options as CFDictionary)
        return CGImageDestinationFinalize(out) ? nil : "Could not write the image."
        #endif
    }

    #if canImport(libwebp)
    private static func encodeWebP(_ image: CGImage, quality: Float) -> Data? {
        let w = image.width, h = image.height
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var i = 0
        while i < pixels.count {
            let a = Int(pixels[i + 3])
            if a > 0 && a < 255 {
                pixels[i] = UInt8(min(255, Int(pixels[i]) * 255 / a))
                pixels[i + 1] = UInt8(min(255, Int(pixels[i + 1]) * 255 / a))
                pixels[i + 2] = UInt8(min(255, Int(pixels[i + 2]) * 255 / a))
            }
            i += 4
        }
        var output: UnsafeMutablePointer<UInt8>? = nil
        let size = pixels.withUnsafeBufferPointer { p in
            WebPEncodeRGBA(p.baseAddress, Int32(w), Int32(h), Int32(bytesPerRow), quality, &output)
        }
        guard size > 0, let out = output else { return nil }
        let data = Data(bytes: out, count: size)
        WebPFree(out)
        return data
    }
    #endif

    /// Writes a converted copy next to each image and leaves the original untouched.
    static func convert(_ urls: [URL], format: String, ext: String) -> String? {
        let images = urls.filter(isImage)
        if images.isEmpty { return "Select one or more image files." }
        var errors: [String] = []
        for url in images {
            let dest = unique(url.deletingLastPathComponent()
                .appending(path: url.deletingPathExtension().lastPathComponent + "." + ext))
            if format == "webp" {
                if let err = writeWebP(url, to: dest) { errors.append("\(url.lastPathComponent): \(err)") }
            } else if let err = run("/usr/bin/sips", ["-s", "format", format, url.path, "--out", dest.path]) {
                errors.append("\(url.lastPathComponent): \(err)")
            }
        }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    /// Writes a copy without EXIF, GPS, IPTC and XMP next to each image ("name-clean"). The original stays untouched.
    /// The orientation is kept, otherwise a rotated photo would show sideways.
    static func stripMetadata(_ urls: [URL]) -> String? {
        let images = urls.filter(isImage)
        if images.isEmpty { return "Select one or more image files." }
        var errors: [String] = []
        for url in images {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src) else {
                errors.append("\(url.lastPathComponent): Could not read the image.")
                continue
            }
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let ext = url.pathExtension
            let name = url.deletingPathExtension().lastPathComponent + "-clean" + (ext.isEmpty ? "" : "." + ext)
            let dest = unique(url.deletingLastPathComponent().appending(path: name))

            let metadata = CGImageMetadataCreateMutable()
            if orientation != 1 {
                CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyTIFFDictionary,
                                                             kCGImagePropertyTIFFOrientation, NSNumber(value: orientation))
            }
            var ok = false
            if let out = CGImageDestinationCreateWithURL(dest as CFURL, type, 1, nil) {
                let options: [CFString: Any] = [
                    kCGImageDestinationMetadata: metadata,
                    kCGImageDestinationMergeMetadata: false,
                    kCGImageMetadataShouldExcludeGPS: true,
                ]
                // Copies the image data as it is, without recompressing.
                ok = CGImageDestinationCopyImageSource(out, src, options as CFDictionary, nil)
            }
            if !ok {
                // Formats that cannot be copied are written again from the pixels.
                try? FileManager.default.removeItem(at: dest)
                if let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
                   let out = CGImageDestinationCreateWithURL(dest as CFURL, type, 1, nil) {
                    CGImageDestinationAddImage(out, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
                    ok = CGImageDestinationFinalize(out)
                }
            }
            if !ok {
                try? FileManager.default.removeItem(at: dest)
                errors.append("\(url.lastPathComponent): Could not write the clean copy.")
            }
        }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    static func size(of url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        guard v?.isDirectory == true && v?.isSymbolicLink != true else { return Int64(v?.fileSize ?? 0) }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let u as URL in e {
                if Task.isCancelled { break }
                let r = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if r?.isRegularFile == true { total += Int64(r?.fileSize ?? 0) }
            }
        }
        return total
    }
}

// MARK: - Optimize for web

nonisolated struct OptimizeOptions: Sendable {
    var maxSide: Int?
    var quality: Double
    var srgb: Bool
    var strip: Bool
    var replace: Bool
    var pngPalette = false
}

nonisolated struct OptimizedItem: Sendable {
    let original: URL
    let result: URL
    var trashedOriginal: URL?
}

nonisolated extension FileTools {
    /// Resizes (never enlarges), converts to sRGB, drops or keeps metadata and writes "name-web" next to the original,
    /// or replaces the original, which then goes to the Trash. The format stays the same, except BMP becomes PNG.
    static func optimize(_ url: URL, options: OptimizeOptions) -> (item: OptimizedItem?, error: String?) {
        func fail(_ message: String) -> (item: OptimizedItem?, error: String?) {
            (nil, "\(url.lastPathComponent): \(message)")
        }
        let fm = FileManager.default
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), var type = CGImageSourceGetType(src) else {
            return fail("Could not read the image.")
        }
        if let t = UTType(type as String), t.conforms(to: .bmp) { type = UTType.png.identifier as CFString }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard w > 0, h > 0 else { return fail("Could not read the size.") }
        let longSide = max(w, h)
        let target = min(options.maxSide ?? longSide, longSide)
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // applies the orientation to the pixels
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions as CFDictionary) else {
            return fail("Could not read the image.")
        }

        let isJPEG = UTType(type as String)?.conforms(to: .jpeg) == true
        if options.srgb, let space = CGColorSpace(name: CGColorSpace.sRGB) {
            let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
            let alpha: CGImageAlphaInfo = (hasAlpha && !isJPEG) ? .premultipliedLast : .noneSkipLast
            if let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: alpha.rawValue) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                if let converted = ctx.makeImage() { image = converted }
            }
        }

        var dict: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: options.quality]
        if !options.strip {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let v = props[key] { dict[key] = v }
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = nil
                dict[kCGImagePropertyTIFFDictionary] = tiff
            }
        }

        let ext = (type as String) == (CGImageSourceGetType(src) as String?) ? url.pathExtension
            : (UTType(type as String)?.preferredFilenameExtension ?? url.pathExtension)
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let writeURL = options.replace
            ? dir.appending(path: ".filetor-\(UUID().uuidString)." + ext)
            : unique(dir.appending(path: base + "-web." + ext))
        var wroteWebP = false
        #if canImport(libwebp)
        if UTType(type as String)?.conforms(to: .webP) == true {
            guard let data = encodeWebP(image, quality: Float(options.quality * 100)), (try? data.write(to: writeURL)) != nil else {
                try? fm.removeItem(at: writeURL)
                return fail("Could not write the image.")
            }
            wroteWebP = true
        }
        #endif
        if !wroteWebP {
            guard let out = CGImageDestinationCreateWithURL(writeURL as CFURL, type, 1, nil) else {
                return fail("This format cannot be written.")
            }
            CGImageDestinationAddImage(out, image, dict as CFDictionary)
            guard CGImageDestinationFinalize(out) else {
                try? fm.removeItem(at: writeURL)
                return fail("Could not write the image.")
            }
        }
        if options.pngPalette, options.strip, UTType(type as String)?.conforms(to: .png) == true,
           let data = PNGQuantizer.encode(image),
           let written = (try? writeURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, data.count < written {
            try? data.write(to: writeURL)
        }
        if !options.replace { return (OptimizedItem(original: url, result: writeURL, trashedOriginal: nil), nil) }

        var trashed: NSURL?
        do { try fm.trashItem(at: url, resultingItemURL: &trashed) }
        catch {
            try? fm.removeItem(at: writeURL)
            return fail("The original could not be moved to the Trash. \(error.localizedDescription)")
        }
        let final = unique(dir.appending(path: base + "." + ext))
        do { try fm.moveItem(at: writeURL, to: final) }
        catch {
            try? fm.removeItem(at: writeURL)
            return fail(error.localizedDescription)
        }
        return (OptimizedItem(original: url, result: final, trashedOriginal: trashed as URL?), nil)
    }
}

// MARK: - PNG palette (256 colours)

import Compression

/// Median-cut quantizer that writes an indexed PNG (PLTE + tRNS) by hand, because ImageIO cannot write palette PNGs with alpha.
nonisolated enum PNGQuantizer {
    static func encode(_ image: CGImage, maxColors: Int = 256) -> Data? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        // Histogram over 5-bit colour and 3-bit alpha cells.
        let cells = 1 << 18
        let n = w * h
        var keys = [Int32](repeating: 0, count: n)
        var count = [Int](repeating: 0, count: cells)
        var sums = [Int](repeating: 0, count: cells * 4)
        for i in 0..<n {
            let a = Int(pixels[i * 4 + 3])
            var r = 0, g = 0, b = 0
            if a > 0 {
                r = Int(pixels[i * 4]); g = Int(pixels[i * 4 + 1]); b = Int(pixels[i * 4 + 2])
                if a < 255 { r = min(255, r * 255 / a); g = min(255, g * 255 / a); b = min(255, b * 255 / a) }
            }
            let key = ((r >> 3) << 13) | ((g >> 3) << 8) | ((b >> 3) << 3) | (a >> 5)
            keys[i] = Int32(key)
            count[key] += 1
            sums[key * 4] += r; sums[key * 4 + 1] += g; sums[key * 4 + 2] += b; sums[key * 4 + 3] += a
        }
        var entryKey: [Int] = [], cnt: [Int] = []
        var avg: [[Int]] = [[], [], [], []]
        for key in 0..<cells where count[key] > 0 {
            entryKey.append(key); cnt.append(count[key])
            for c in 0..<4 { avg[c].append(sums[key * 4 + c] / count[key]) }
        }
        let m = entryKey.count
        guard m > 0 else { return nil }

        // Median cut.
        struct Box { var items: [Int]; var channel: Int; var score: Int }
        func makeBox(_ items: [Int]) -> Box {
            var lo = [255, 255, 255, 255], hi = [0, 0, 0, 0], pop = 0
            for e in items {
                pop += cnt[e]
                for c in 0..<4 { lo[c] = min(lo[c], avg[c][e]); hi[c] = max(hi[c], avg[c][e]) }
            }
            var ch = 0, range = -1
            for c in 0..<4 where hi[c] - lo[c] > range { range = hi[c] - lo[c]; ch = c }
            return Box(items: items, channel: ch, score: items.count > 1 ? (range + 1) * Int(Double(pop).squareRoot()) : 0)
        }
        var boxes = [makeBox(Array(0..<m))]
        while boxes.count < maxColors {
            var bi = -1, best = 0
            for (i, b) in boxes.enumerated() where b.score > best { best = b.score; bi = i }
            guard bi >= 0 else { break }
            let box = boxes[bi]
            let sorted = box.items.sorted { avg[box.channel][$0] < avg[box.channel][$1] }
            let total = sorted.reduce(0) { $0 + cnt[$1] }
            var run = 0, cut = 1
            for (i, e) in sorted.enumerated() {
                run += cnt[e]
                if run * 2 >= total { cut = i + 1; break }
            }
            cut = min(max(cut, 1), sorted.count - 1)
            boxes[bi] = makeBox(Array(sorted[0..<cut]))
            boxes.append(makeBox(Array(sorted[cut...])))
        }

        // Palette: weighted averages, transparent entries first so tRNS stays short.
        var palette: [[Int]] = boxes.map { box in
            var s = [0, 0, 0, 0], pop = 0
            for e in box.items { pop += cnt[e]; for c in 0..<4 { s[c] += avg[c][e] * cnt[e] } }
            return s.map { $0 / max(pop, 1) }
        }
        palette.sort { $0[3] < $1[3] }

        // Nearest palette entry per histogram cell.
        var lut = [UInt8](repeating: 0, count: cells)
        for e in 0..<m {
            var bestIndex = 0, bestDist = Int.max
            for (i, p) in palette.enumerated() {
                let dr = p[0] - avg[0][e], dg = p[1] - avg[1][e], db = p[2] - avg[2][e], da = p[3] - avg[3][e]
                let d = dr * dr + dg * dg + db * db + da * da
                if d < bestDist { bestDist = d; bestIndex = i }
            }
            lut[entryKey[e]] = UInt8(bestIndex)
        }

        // Scanlines with filter type 0.
        var raw = [UInt8](repeating: 0, count: h * (w + 1))
        for y in 0..<h {
            let row = y * (w + 1)
            for x in 0..<w { raw[row + 1 + x] = lut[Int(keys[y * w + x])] }
        }

        var dst = [UInt8](repeating: 0, count: raw.count + raw.count / 8 + 1024)
        let size = raw.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                compression_encode_buffer(d.baseAddress!, d.count, s.baseAddress!, s.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard size > 0 else { return nil }
        let zlib: [UInt8] = [0x78, 0x9C] + dst[0..<size] + be32(adler32(raw))

        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        png += chunk("IHDR", be32(UInt32(w)) + be32(UInt32(h)) + [8, 3, 0, 0, 0])
        png += chunk("PLTE", palette.flatMap { [UInt8($0[0]), UInt8($0[1]), UInt8($0[2])] })
        if let last = palette.lastIndex(where: { $0[3] < 255 }) {
            png += chunk("tRNS", palette[0...last].map { UInt8($0[3]) })
        }
        png += chunk("IDAT", zlib)
        png += chunk("IEND", [])
        return Data(png)
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)]
    }

    private static func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        return be32(UInt32(body.count)) + t + body + be32(crc32(t + body))
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for v in bytes { a = (a + UInt32(v)) % 65521; b = (b + a) % 65521 }
        return (b << 16) | a
    }
}
