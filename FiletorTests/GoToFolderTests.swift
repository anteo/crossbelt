import Foundation
import Testing
@testable import Filetor

@Test func typedPathsStayOnTheCurrentProviderUnlessAnAddressNamesAnotherOne() async throws {
    let remote = MemoryProvider("go-to-folder")
    let other = MemoryProvider("another-folder")
    let nested = await remote.seed("folder/nested")
    let expected = await remote.seed("folder/with space")
    let systems = FileSystems(additional: [remote, other])

    let relative = try #require(GoToInput("../with space", from: nested, using: systems).location)
    let result = await GoToInput.entry(at: relative, using: systems)
    #expect(result?.url == expected)
    #expect(GoToInput("/folder/with space/", from: nested, using: systems).location == expected)
    #expect(GoToInput("../../../", from: nested, using: systems).location == remote.root)
    #expect(GoToInput("memory://go-to-folder", from: nested, using: systems).location == remote.root)
    #expect(GoToInput(other.root.absoluteString, from: nested, using: systems).location == other.root)
    #expect(GoToInput("file:///tmp/", from: nested, using: systems).location?.isFileURL == true)
    if case .server(let address) = GoToInput("smb://nas/share", from: nested, using: systems) {
        #expect(address?.host == "nas")
    } else {
        Issue.record("An unregistered server address must go through connection routing.")
    }
}
