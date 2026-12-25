import Testing
@testable import Crossbelt

struct WhatsNewTests {
    @Test func releaseNotesSelectOnlyTheRequestedVersion() {
        let changelog = """
            # Changelog

            ## Unreleased
            Pending changes.

            ## 2.0.0
            Newer release.

            ## 1.3.0
            ### Features

            - Includes **archives**.

            ## 1.2.0
            Older release.
            """
        #expect(ReleaseNotes.forVersion("1.3.0", in: changelog) == "### Features\n\n- Includes **archives**.")
        #expect(ReleaseNotes.forVersion("1.3", in: changelog) == nil)
    }

    @Test @MainActor func whatsNewActionOpensTheInstalledVersionNotes() throws {
        let app = AppModel()
        let version = UpdateChecker.installedVersionLabel
        try #require(ReleaseNotes.bundled(for: version) != nil)
        let command = CommandCatalog["whatsNew"]
        #expect(command.inPalette)
        try #require(command.perform(in: CommandContext(app: app)))
        #expect(app.showWhatsNew)

        app.showWhatsNew = false
        try #require(command.perform(in: CommandContext(app: app)))
        #expect(app.showWhatsNew)
    }
}
