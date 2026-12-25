import Foundation
import Testing
@testable import Crossbelt

@Test @MainActor func savedConnectionsRepresentMountedSharesByAddressRatherThanName() throws {
    let sessions = ConnectionSessions()
    let profile = SavedConnection(name: "Pictures on the NAS", address: "smb://nas.local/photo/")
    let savedMount = ConnectionSessions.MountedShare(root: URL(fileURLWithPath: "/Volumes/photo"),
                                                    address: "smb://anton@NAS.local/photo")
    let unrelated = ConnectionSessions.MountedShare(root: URL(fileURLWithPath: "/Volumes/photo-1"),
                                                    address: "smb://other.local/photo")
    let local = ConnectionSessions.MountedShare(root: URL(fileURLWithPath: "/Volumes/backup"), address: nil)
    let mounts = [savedMount, unrelated, local]

    sessions.recognizeMountedShares(mounts, saved: [profile])

    let session = try #require(sessions.active[profile.id])
    #expect(session.connection.title == "Pictures on the NAS")
    #expect(session.root == savedMount.root)
    #expect(sessions.representedMountPaths(mounts, saved: [profile]) == [savedMount.root.standardizedFileURL.path])

    let remounted = ConnectionSessions.MountedShare(root: savedMount.root, address: unrelated.address)
    #expect(sessions.representedMountPaths([remounted], saved: [profile]).isEmpty)
    #expect(sessions.representedMountPaths(mounts, saved: []).isEmpty)
}

@Test @MainActor func multipleMountsOfTheSameShareStayInLocationsUntilIdentified() {
    let sessions = ConnectionSessions()
    let profile = SavedConnection(address: "smb://nas.local/photo")
    let mounts = [
        ConnectionSessions.MountedShare(root: URL(fileURLWithPath: "/Volumes/photo"), address: "smb://anton@nas.local/photo"),
        ConnectionSessions.MountedShare(root: URL(fileURLWithPath: "/Volumes/photo-1"), address: "smb://guest@nas.local/photo"),
    ]

    sessions.recognizeMountedShares(mounts, saved: [profile])

    #expect(sessions.active[profile.id] == nil)
    #expect(sessions.representedMountPaths(mounts, saved: [profile]).isEmpty)
}
