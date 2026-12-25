import SwiftUI

struct CrossbeltDialogLayout<Content: View, Actions: View>: View {
    let title: String
    var width: CGFloat = 360
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: (CGFloat) -> Actions
    @AppStorage("textSize") private var textSize = 1

    var body: some View {
        let scale = UIScale.value(textSize)
        VStack(alignment: .leading, spacing: 12 * scale) {
            Text(title).font(.system(size: 22 * scale))
            content()
            HStack(spacing: 8 * scale) { actions(scale) }
        }
        .font(.system(size: 13 * scale))
        .padding(24 * scale)
        .frame(width: width * scale)
    }
}

struct CrossbeltDialog<Content: View>: View {
    enum Kind: Equatable { case form, destructive, message }

    let title: String
    let confirmTitle: String
    var kind: Kind = .form
    var width: CGFloat = 360
    var canConfirm = true
    let confirm: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.closePanel) private var close

    var body: some View {
        CrossbeltDialogLayout(title: title, width: width) {
            content()
        } actions: { scale in
            Spacer()
            if kind != .message {
                Button(L10n.text("Cancel"), role: .cancel) { close() }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .keyboardShortcut(.cancelAction)
            }
            if kind == .destructive {
                primaryButton(scale: scale)
            } else {
                primaryButton(scale: scale).keyboardShortcut(.defaultAction)
            }
        }
        .onSubmit { if kind != .destructive && canConfirm { confirm() } }
        .onExitCommand {
            if kind == .message { confirm() }
            else { close() }
        }
    }

    private func primaryButton(scale: CGFloat) -> some View {
        Button(confirmTitle, role: kind == .destructive ? .destructive : nil, action: confirm)
            .buttonStyle(PathsButtonStyle(scale: scale, prominent: true, destructive: kind == .destructive))
            .opacity(canConfirm ? 1 : 0.45)
            .disabled(!canConfirm)
    }
}

struct CrossbeltDialogTextField: View {
    let title: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear {
                // Wait for the shortcut which opened the dialog to finish dispatching.
                DispatchQueue.main.async { focused = true }
            }
    }
}
