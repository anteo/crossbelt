import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(EXIT_FAILURE)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    fail("Usage: install.swift SOURCE_APP DESTINATION_APP")
}

let files = FileManager.default
let source = URL(fileURLWithPath: arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: arguments[2], isDirectory: true)

do {
    let stagingDirectory = try files.url(
        for: .itemReplacementDirectory, in: .userDomainMask,
        appropriateFor: destination.deletingLastPathComponent(), create: true
    )
    defer { try? files.removeItem(at: stagingDirectory) }

    let stagedApp = stagingDirectory.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
    try files.copyItem(at: source, to: stagedApp)

    if files.fileExists(atPath: destination.path) {
        _ = try files.replaceItemAt(destination, withItemAt: stagedApp, backupItemName: nil, options: .usingNewMetadataOnly)
    } else {
        try files.moveItem(at: stagedApp, to: destination)
    }

    print("Installed \(destination.path)")
} catch {
    fail("Could not install \(destination.path). \(error.localizedDescription)")
}
