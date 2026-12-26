import AppKit
import SwiftUI
import Testing
@testable import Crossbelt

@Test @MainActor func floatingPanelClipsItsContentAtTheCorners() throws {
    let view = Color.white.frame(width: 100, height: 100)
        .floatingPanel(isPresented: .constant(true)) {
            Color.red.frame(width: 64, height: 64)
        }
    let renderer = ImageRenderer(content: view)
    let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    let center = try #require(image.colorAt(x: 50, y: 50)?.usingColorSpace(.deviceRGB))
    // Sample one point inside the content's rectangular bounds but outside its rounded corner.
    let corner = try #require(image.colorAt(x: 19, y: 19)?.usingColorSpace(.deviceRGB))

    #expect(center.redComponent - center.greenComponent > 0.6)
    #expect(abs(corner.redComponent - corner.greenComponent) < 0.25)
}
