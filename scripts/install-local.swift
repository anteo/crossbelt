import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(EXIT_FAILURE)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    fail("Usage: install-local.swift SOURCE_APP DESTINATION_APP BUNDLE_ID")
}

let files = FileManager.default
let source = URL(fileURLWithPath: arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: arguments[2], isDirectory: true)
let bundleID = arguments[3]

guard Bundle(url: source)?.bundleIdentifier == bundleID else {
    fail("The built app at \(source.path) must have bundle identifier \(bundleID).")
}

do {
    let replacing = files.fileExists(atPath: destination.path)
    if replacing {
        let values = try destination.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values.isSymbolicLink == false, Bundle(url: destination)?.bundleIdentifier == bundleID else {
            fail("Cannot replace \(destination.path) because it is not an installed \(bundleID) app.")
        }
    }

    let stagingDirectory = try files.url(
        for: .itemReplacementDirectory, in: .userDomainMask,
        appropriateFor: destination.deletingLastPathComponent(), create: true
    )
    defer { try? files.removeItem(at: stagingDirectory) }

    let stagedApp = stagingDirectory.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
    try files.copyItem(at: source, to: stagedApp)

    if replacing {
        _ = try files.replaceItemAt(destination, withItemAt: stagedApp, backupItemName: nil, options: .usingNewMetadataOnly)
    } else {
        try files.moveItem(at: stagedApp, to: destination)
    }

    print("Installed \(destination.path)")
} catch {
    fail("Could not install \(destination.path). \(error.localizedDescription)")
}
