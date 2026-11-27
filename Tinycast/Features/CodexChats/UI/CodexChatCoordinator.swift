import AppKit

@MainActor
final class CodexChatCoordinator {
    private unowned let core: AppCore
    private var isCreating = false

    init(core: AppCore) {
        self.core = core
    }

    var isAvailable: Bool { CodexMobileChatClient.isConfigured && desktopApplication != nil }

    private var desktopApplication: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
    }

    func createChat(prompt: String) {
        guard !isCreating, let application = desktopApplication else { return }
        isCreating = true
        core.paletteCoordinator.hidePalette(restoreFocus: false)
        core.showMessage(String(localized: "Creating Codex chat…"), tone: .neutral)

        Task {
            defer { isCreating = false }
            let thread: UUID
            do {
                thread = try await CodexMobileChatClient.createChat(prompt: prompt)
            } catch {
                core.showMessage(error.localizedDescription, tone: .danger)
                return
            }

            let link = URL(string: "codex://threads/" + thread.uuidString.lowercased())!
            do {
                _ = try await NSWorkspace.shared.open(
                    [link], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                core.showMessage(String(localized: "Chat created. Open it from the Codex sidebar."), tone: .danger)
            }
        }
    }
}
