import AppKit
import SwiftUI

struct PaneMarqueeDrag {
    let start: CGPoint
    let end: CGPoint
    let modifiers: NSEvent.ModifierFlags
    let finished: Bool

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: max(1, abs(end.x - start.x)), height: max(1, abs(end.y - start.y)))
    }

    func selection(in frames: [URL: [CGRect]], startingWith initial: Set<URL>) -> Set<URL> {
        let selectionRect = rect
        let hits: Set<URL> = Set(frames.compactMap { url, regions in
            regions.contains { !$0.intersection(selectionRect).isEmpty } ? url : nil
        })
        if modifiers.contains(.command) { return initial.symmetricDifference(hits) }
        if modifiers.contains(.shift) { return initial.union(hits) }
        return hits
    }
}

struct PaneMarqueeSelection {
    let isCurrent: () -> Bool
    let selected: () -> Set<URL>
    let focus: () -> Void
    let apply: (Set<URL>) -> Void
}

extension EnvironmentValues {
    @Entry var paneMarqueePreview: Set<URL>? = nil
}

private nonisolated struct PaneMarqueeFrames: PreferenceKey {
    static let defaultValue: [URL: [CGRect]] = [:]

    static func reduce(value: inout [URL: [CGRect]], nextValue: () -> [URL: [CGRect]]) {
        value.merge(nextValue(), uniquingKeysWith: +)
    }
}

extension View {
    func paneMarqueeItem(_ url: URL?) -> some View {
        background {
            if let url {
                GeometryReader { geometry in
                    Color.clear.preference(key: PaneMarqueeFrames.self,
                                           value: [url: [geometry.frame(in: .named(PaneMarqueeBackground.coordinateSpace))]])
                }
                .allowsHitTesting(false)
            }
        }
    }
}

/// Shared by the icon grid and each file column, with frames in their own scrolling content.
struct PaneMarqueeBackground: ViewModifier {
    static let coordinateSpace = "filePaneMarquee"

    private struct Preview {
        let rect: CGRect
        let files: Set<URL>
    }

    let fileDrop: FilePaneDrop?
    let pane: PaneModel?
    let onClick: () -> Void
    let selection: PaneMarqueeSelection?

    @State private var frames: [URL: [CGRect]] = [:]
    @State private var initialSelection: Set<URL>?
    @State private var preview: Preview?

    func body(content: Content) -> some View {
        content
            .environment(\.paneMarqueePreview, preview?.files)
            .background { paneBackground }
            .overlay(alignment: .topLeading) { marqueeOutline }
            .coordinateSpace(name: Self.coordinateSpace)
            .onPreferenceChange(PaneMarqueeFrames.self) { [frames = $frames] in frames.wrappedValue = $0 }
    }

    private var paneBackground: PaneContentBackground {
        let handler: ((PaneMarqueeDrag?) -> Void)? = selection.map { _ in
            { drag in updateMarquee(drag) }
        }
        return PaneContentBackground(fileDrop: fileDrop, pane: pane, onClick: onClick,
                                     marquee: handler, isCurrent: selection?.isCurrent)
    }

    @ViewBuilder private var marqueeOutline: some View {
        if let outline = preview?.rect {
            Rectangle()
                .fill(Color.crossbelt.opacity(0.13))
                .overlay { Rectangle().strokeBorder(Color.crossbelt.opacity(0.85)) }
                .frame(width: outline.width, height: outline.height)
                .offset(x: outline.minX, y: outline.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func updateMarquee(_ drag: PaneMarqueeDrag?) {
        guard let drag, let selection, selection.isCurrent() else {
            initialSelection = nil
            preview = nil
            return
        }
        if initialSelection == nil {
            initialSelection = selection.selected()
            selection.focus()
        }
        let files = drag.selection(in: frames, startingWith: initialSelection ?? [])
        if drag.finished {
            initialSelection = nil
            preview = nil
            selection.apply(files)
        } else {
            preview = Preview(rect: drag.rect, files: files)
        }
    }
}
