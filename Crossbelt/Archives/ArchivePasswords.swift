import SwiftUI

nonisolated enum ArchivePasswords {
    @TaskLocal static var prompts: ArchivePasswordPrompts?
}

@MainActor
@Observable
final class ArchivePasswordPrompts {
    struct Prompt: Identifiable {
        let id = UUID()
        let root: URL
        let name: String
        let retry: Bool
    }

    private struct Pending {
        let prompt: Prompt
        var waiters: [UUID: CheckedContinuation<String?, Never>]
    }

    private var queue: [Pending] = []
    var pending: Prompt? { queue.first?.prompt }

    func ask(root: URL, name: String, retry: Bool) async throws -> String {
        let waiter = UUID()
        let password: String? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if let index = queue.firstIndex(where: { $0.prompt.root == root && $0.prompt.retry == retry }) {
                    queue[index].waiters[waiter] = continuation
                } else {
                    queue.append(Pending(prompt: Prompt(root: root, name: name, retry: retry), waiters: [waiter: continuation]))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(waiter: waiter) }
        }
        try Task.checkCancellation()
        guard let password else { throw CancellationError() }
        return password
    }

    func answer(_ prompt: Prompt, password: String?) {
        guard queue.first?.prompt.id == prompt.id else { return }
        for waiter in queue.removeFirst().waiters.values { waiter.resume(returning: password) }
    }

    func cancel(at root: URL? = nil) {
        let cancelled = queue.filter { root == nil || $0.prompt.root == root }
        queue.removeAll { root == nil || $0.prompt.root == root }
        for request in cancelled {
            for waiter in request.waiters.values { waiter.resume(returning: nil) }
        }
    }

    private func cancel(waiter: UUID) {
        guard let index = queue.firstIndex(where: { $0.waiters[waiter] != nil }),
              let continuation = queue[index].waiters.removeValue(forKey: waiter) else { return }
        if queue[index].waiters.isEmpty { queue.remove(at: index) }
        continuation.resume(returning: nil)
    }
}

struct ArchivePasswordSheet: View {
    let prompt: ArchivePasswordPrompts.Prompt
    let prompts: ArchivePasswordPrompts
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Archive Password"))
                .font(.headline)
            Text(L10n.format("Enter the password for “%@”.", "\(prompt.name)"))
            if prompt.retry {
                Text(L10n.text("Incorrect password. Try again."))
                    .foregroundStyle(.red)
            }
            SecureField(L10n.text("Password"), text: $password)
                .focused($focused)
            HStack {
                Spacer()
                Button(L10n.text("Cancel")) { prompts.answer(prompt, password: nil) }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Unlock")) { prompts.answer(prompt, password: password) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || password.contains("\0"))
            }
        }
        .padding(24)
        .frame(width: 380)
        .interactiveDismissDisabled()
        .onAppear { focused = true }
    }
}
