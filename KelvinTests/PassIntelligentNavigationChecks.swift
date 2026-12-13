import Foundation
private struct FixtureCipher: DataCipher {
    // Fixture only: production uses the existing AppleVault encryption key.
    func seal(_ data: Data) throws -> Data { Data(data.map { $0 ^ 0xA5 }) }
    func open(_ data: Data) throws -> Data { try seal(data) }
}
@main struct PassIntelligentNavigationChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("memory"), store = try MemoryStore(file: file, cipher: FixtureCipher())
        let w = try await store.createWorkspace("Personal"), other = try await store.createWorkspace("Other")
        let legacy = try await store.appendVaultExchange(user: .init(role: .user, text: "Legacy"), assistant: .init(role: .assistant, text: "Old receipt"), conversation: nil, workspace: w.id, privateChat: true)
        let github = UUID(), supabase = UUID()
        var card = Message(role: .assistant, text: "Saved", vaultCardIDs: [github]); card.passOperation = .savedCard
        let first = try await store.appendVaultExchange(user: .init(role: .user, text: "GitHub password"), assistant: card, conversation: nil, workspace: w.id, privateChat: true, separatePrivateThread: true, preferredTitle: "GitHub — Personal")
        var secondCard = Message(role: .assistant, text: "Saved", vaultCardIDs: [supabase]); secondCard.passOperation = .savedCard
        let second = try await store.appendVaultExchange(user: .init(role: .user, text: "Supabase API key"), assistant: secondCard, conversation: nil, workspace: w.id, privateChat: true, separatePrivateThread: true)
        precondition(Set([first, second, legacy]).count == 3)
        let continuation = try await store.appendVaultExchange(user: .init(role: .user, text: "Did you save it?"), assistant: .init(role: .assistant, text: "Yes"), conversation: first, workspace: w.id, privateChat: true, separatePrivateThread: true)
        precondition(continuation == first)
        let one = try await store.passTranscript(first, workspace: w.id), two = try await store.passTranscript(second, workspace: w.id)
        precondition(one.messages.count == 4 && two.messages.count == 2 && one.messages[1].vaultCardIDs == [github] && two.messages[1].vaultCardIDs == [supabase])
        precondition(two.title == "Supabase — Access key")
        precondition(KelvinDiscussionTitle.service("Пароль от гитхаба") == "GitHub")
        precondition(KelvinDiscussionTitle.accountDescriptor("Сохрани пароль GitHub для Spyder", service: "GitHub") == "Spyder")
        let found = try await store.passCatalog(w.id, query: "GitHub"); precondition(found.map(\.id) == [first])
        let semantic = try await store.passCatalog(w.id, query: "найди пароль от GitHub"); precondition(semantic.map(\.id) == [first])
        let none = try await store.passCatalog(other.id); precondition(none.isEmpty)
        do { _ = try await store.passTranscript(first, workspace: other.id); fatalError("cross-workspace read") } catch KelvinError.missingRecord {}
        do { _ = try await store.appendVaultExchange(user: .init(role: .user, text: "Wrong workspace"), assistant: .init(role: .assistant, text: "No"), conversation: first, workspace: other.id, privateChat: true, separatePrivateThread: true); fatalError("cross-workspace write") } catch KelvinError.wrongWorkspace {}
        let ordinary = try await store.catalog(w.id); precondition(ordinary.isEmpty)
        do { _ = try await store.transcript(first, workspace: w.id); fatalError("ordinary transcript leaked") } catch KelvinError.missingRecord {}
        try await store.updatePassConversation(first, workspace: w.id, title: "GitHub — Spyder", pinned: true)
        try await store.updatePassConversation(second, workspace: w.id, archived: true)
        do { _ = try await store.appendVaultExchange(user: .init(role: .user, text: "Archived"), assistant: .init(role: .assistant, text: "No"), conversation: second, workspace: w.id, privateChat: true, separatePrivateThread: true); fatalError("archived write") } catch KelvinError.wrongWorkspace {}
        let reopened = try MemoryStore(file: file, cipher: FixtureCipher())
        let catalog = try await reopened.passCatalog(w.id)
        precondition(catalog.count == 3 && catalog.first?.id == first && catalog.first?.pinned == true && catalog.first?.title == "GitHub — Spyder" && catalog.first(where: { $0.id == second })?.archived == true)
        let cloud = await reopened.cloudState(); precondition(cloud.conversations.isEmpty)
        try await reopened.restoreCloud(cloud)
        let restored = try await reopened.passCatalog(w.id); precondition(restored.count == 3)
        try await reopened.updatePassConversation(second, workspace: w.id, archived: false)
        try await reopened.deletePassConversation(first, workspace: w.id)
        let final = try await reopened.passCatalog(w.id); precondition(Set(final.map(\.id)) == Set([legacy, second]))
        let finalCloud = await reopened.cloudState(); precondition(finalCloud.conversations.isEmpty)
        let afterDeletion = try MemoryStore(file: file, cipher: FixtureCipher())
        let preserved = try await afterDeletion.passTranscript(second, workspace: w.id); precondition(preserved.messages.last?.vaultCardIDs == [supabase])
        let config = OverlayConfiguration.kelvinReference
        precondition(config.stableSidebar && config.menuBlur == 0 && config.backgroundTravel == 0)
        precondition(OverlayMotion.dragProgress(origin: 0, translation: 130, distance: 260) == 0.5)
        precondition(OverlayLayout.menuWidth(availableWidth: 414, configuration: config) <= 370)
        var gestureConfig = config
        gestureConfig.edgeWidth = .greatestFiniteMagnitude // same as KelvinInterfaceHost
        func canDrag(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double = 0,
                     width: Double = 390, height: Double = 810, safe: Double = 34,
                     rtl: Bool = false, active: Bool = false, progress: Double = 0,
                     policy: OverlayConfiguration? = nil) -> Bool {
            OverlayGesturePolicy.permitsStart(x: x, y: y, width: width, height: height,
                bottomSafeArea: safe, isRightToLeft: rtl, translationX: dx, translationY: dy,
                active: active, progress: progress, configuration: policy ?? gestureConfig)
        }
        // All three tab slots, both swipe directions, and footer interactions.
        for x in [18.0, 65, 195, 325, 382] {
            for y in [664.0, 700, 765, 809] {
                precondition(!canDrag(x, y, 180))
                precondition(!canDrag(x, y, -180, active: true, progress: 1))
                precondition(!canDrag(x, y, -180, rtl: true))
            }
        }
        precondition(canDrag(195, 320, 180))
        precondition(canDrag(195, 320, -180, rtl: true))
        precondition(!canDrag(195, 320, -180))
        precondition(!canDrag(195, 320, 18, 100))
        precondition(canDrag(195, 320, -180, active: true, progress: 1))
        precondition(!canDrag(195, 320, 180, active: true, progress: 1))
        precondition(canDrag(195, 663, 180))
        precondition(!canDrag(195, 698, 180, safe: 0))
        precondition(!canDrag(350, 330, 120, width: 852, height: 390, safe: 21))
        precondition(!canDrag(195, 320, 180, policy: .reference)) // default edge width remains limited
        precondition(canDrag(15, 320, 180, policy: .reference))
        var disabled = gestureConfig; disabled.edgeSwipeEnabled = false
        precondition(!canDrag(15, 320, 180, policy: disabled))
        disabled.closingSwipeEnabled = false
        precondition(!canDrag(195, 320, -180, active: true, progress: 1, policy: disabled))
        precondition(!canDrag(195, .nan, 180))
        print("PASS: tab-bar gesture exclusion, footer exclusion, LTR/RTL, scroll rejection, disabled gestures and overlay direction")
        print("PASS: separate threads, local naming, pin/rename/archive/delete, search, workspace boundaries, reopen, legacy preservation, cloud exclusion and drawer math")
    }
}
