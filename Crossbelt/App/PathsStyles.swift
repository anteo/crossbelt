import SwiftUI
import Observation
import Combine

struct FilePathText: View {
    let url: URL
    var lines = 2

    var body: some View {
        let path = FileReference(url).displayPath
        Text(path)
            .foregroundStyle(.secondary)
            .lineLimit(lines)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(path)
    }
}

/// Flat controls in the Paths style: rounded rectangles instead of capsules.
struct PathsButtonStyle: ButtonStyle {
    var scale: CGFloat = 1
    var prominent = false
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        let filled = prominent || destructive
        let fill = if destructive { Color(nsColor: .systemRed) }
            else if prominent { Color.crossbelt }
            else { Color(nsColor: .controlBackgroundColor) }
        configuration.label
            .padding(.horizontal, 12 * scale)
            .padding(.vertical, 5 * scale)
            .foregroundStyle(filled ? Color.white : Color.primary)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Color.primary.opacity(filled ? 0 : 0.18)))
            .overlay(shape.fill(prominent ? Color.black.opacity(configuration.isPressed ? 0.22 : 0) : Color.primary.opacity(configuration.isPressed ? 0.12 : 0)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct PathsCheckboxStyle: ToggleStyle {
    var scale: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8 * scale) {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .controlBackgroundColor)))
                    .frame(width: 15 * scale, height: 15 * scale)
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(.system(size: 10 * scale, weight: .semibold))
                        }
                    }
                configuration.label
            }
        }
        .buttonStyle(.plain)
    }
}

/// Segmented control with a light track and a white selected segment.
struct SegmentedChoice: View {
    let options: [String]
    @Binding var selection: Int
    var scale: CGFloat = 1
    var width: CGFloat? = nil
    var accent = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                Text(options[i])
                    .foregroundStyle(accent && selection == i ? Color.crossbelt : Color.primary)
                    .padding(.horizontal, 12 * scale)
                    .padding(.vertical, 4 * scale)
                    .frame(minWidth: 34 * scale, maxWidth: width == nil ? nil : .infinity)
                    .background {
                        if selection == i {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .shadow(color: .black.opacity(0.12), radius: 0.8, y: 0.5)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { selection = i }
            }
        }
        .padding(3)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
        .fixedSize(horizontal: width == nil, vertical: true)
    }
}

struct PathsTextFieldStyle: TextFieldStyle {
    var scale: CGFloat = 1

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 10 * scale)
            .padding(.vertical, 6 * scale)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.18)))
    }
}

extension Picker {
    func neutralMenuStyle() -> some View {
        pickerStyle(.menu)
            .tint(nil)
    }
}

extension Menu {
    func neutralMenuStyle() -> some View {
        menuStyle(.button)
            .buttonStyle(.bordered)
            .tint(nil)
    }
}

// MARK: - Accent colour and click-outside panels

/// Keeps the accent choice in sync across views and persists it in preferences.
@Observable
final class AccentStore: NSObject {
    static let shared = AccentStore()
    static let system = -1
    static let custom = -2

    private(set) var index = UserDefaults.standard.object(forKey: "accent") as? Int ?? SettingsSheet.defaultAccentIndex {
        didSet { UserDefaults.standard.set(index, forKey: "accent") }
    }

    private var customComponents = UserDefaults.standard.array(forKey: "customAccent") as? [Double]
    private(set) var systemColorRevision = 0
    @ObservationIgnored private var systemColorsObserver: AnyCancellable?

    var savedCustomColor: Color? {
        guard let customComponents, customComponents.count == 3 else { return nil }
        return Color(red: customComponents[0], green: customComponents[1], blue: customComponents[2])
    }

    var customColor: Color? {
        if index == Self.custom {
            return savedCustomColor ?? SettingsSheet.accents[SettingsSheet.defaultAccentIndex].color
        }
        guard SettingsSheet.accents.indices.contains(index) else { return nil }
        return SettingsSheet.accents[index].color
    }

    func select(_ selection: Int) {
        guard selection == Self.custom else {
            if index == Self.custom {
                let panel = NSColorPanel.shared
                panel.setTarget(nil)
                panel.setAction(nil)
                panel.orderOut(nil)
            }
            index = selection
            return
        }

        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(savedCustomColor ?? .crossbelt)
        panel.setTarget(self)
        panel.setAction(#selector(updateCustomColor(_:)))
        updateCustomColor(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func updateCustomColor(_ panel: NSColorPanel) {
        guard let rgb = panel.color.usingColorSpace(.sRGB) else { return }
        let components = [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)]
        if customComponents != components {
            customComponents = components
            UserDefaults.standard.set(components, forKey: "customAccent")
        }
        if index != Self.custom { index = Self.custom }
    }

    private override init() {
        super.init()
        systemColorsObserver = NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.systemColorRevision += 1 }
    }
}

extension Color {
    /// The accent chosen in Settings.
    static var crossbelt: Color {
        let accent = AccentStore.shared
        if let color = accent.customColor { return color }
        _ = accent.systemColorRevision
        return Color(nsColor: .controlAccentColor)
    }
}

/// Wraps the close action so the environment value is not a bare closure (avoids @Entry warning).
struct PanelCloser {
    let action: () -> Void
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var closePanel = PanelCloser(action: {})
}

private struct FloatingPanel<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let inset: CGFloat
    @ViewBuilder var panel: () -> Panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                if isPresented {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture { isPresented = false }
                        .transition(.opacity)
                    panel()
                        .environment(\.closePanel, PanelCloser(action: { isPresented = false }))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .background {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color(nsColor: .windowBackgroundColor))
                                .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
                        .padding(inset)
                        // Opens softly, closes quickly. With Reduce Motion only the fade stays.
                        .transition(reduceMotion
                            ? .opacity
                            : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.97)), removal: .opacity))
                }
            }
            .animation(isPresented ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: isPresented)
        }
    }
}

extension View {
    /// Like .sheet, but a click on the dimmed area outside the panel closes it too.
    func floatingPanel<Panel: View>(
        isPresented: Binding<Bool>, inset: CGFloat = 0, @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        modifier(FloatingPanel(isPresented: isPresented, inset: inset, panel: content))
    }
}
