"""Block 06. Pass search on synthetic metadata, plus separate UI wiring guards."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin' / 'App'
PASS = (APP / 'KelvinDirectSIWC.swift').read_text()


def extract(source, start, end):
    start_at = source.index(start)
    return source[start_at:source.index(end, start_at)]


class PassInteractions06(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Requires Swift')
    def test_search_revision_ranking_metadata_and_cancellation(self):
        driver = '\n'.join([
            'import Foundation',
            extract((ROOT / 'Kelvin/Core/KelvinBoundedFile.swift').read_text(),
                    'enum KelvinBackground {', '#if os(iOS)'),
            extract((APP / 'KelvinStateVault.swift').read_text(),
                    'struct KelvinVaultBrowseSnapshot:', 'struct KelvinVaultBrowseFlight'),
            extract((APP / 'KelvinVaultItems.swift').read_text(),
                    'struct KelvinVaultMatches:', 'private struct KelvinVaultOrder:'),
            extract(PASS, 'private struct KelvinPassSearchKey:', '@MainActor private struct KelvinPassLocalSearch:'),
            extract(PASS, 'private struct KelvinPassDocumentLookup:', '@MainActor struct KelvinPrivateDocumentActionSheet:'),
            SETUP.replace('// PREPARE', extract(PASS, '    private func prepare() async {', '    private func openStored('))
                 .replace('// CURRENT', extract(PASS, '    private var hasCurrentDocuments:', '    private func reloadDocuments()'))
                 .replace('// PUBLISH', extract(PASS, '    private func applyCurrentDocuments()', '    private func open(_ document:')),
            HARNESS
        ])
        sources = [f'Kelvin/Core/{name}.swift' for name in ('Domain', 'ExecutionDomain', 'MemoryPackage', 'Provider')]
        with tempfile.TemporaryDirectory() as path:
            swift, binary = Path(path) / 'Search.swift', Path(path) / 'search'
            swift.write_text(driver)
            subprocess.run(['swiftc', '-swift-version', '5', *sources,
                            'Kelvin/Sources/KelvinEngine/VaultItem.swift', 'Kelvin/App/KelvinFileIdentity.swift',
                            'Kelvin/KelvinPassKit/Sources/KelvinPassKit/PrivateDocumentIntent.swift',
                            str(swift), '-o', str(binary)], cwd=ROOT, check=True, timeout=150)
            subprocess.run([str(binary)], check=True, timeout=20)

    def test_photo_respects_actual_aspect_and_zoom_bounds(self):
        policy = extract(PASS, "private enum KelvinPassPhotoLayout {", "@MainActor struct KelvinPassDocumentViewer:")
        driver = "import Foundation\n" + policy + """
        @main struct Photo {
            static func main() {
                let portrait = CGSize(width: 320, height: 600)
                let panorama = CGSize(width: 4096, height: 512)
                let tall = CGSize(width: 500, height: 4000)
                let landscape = CGSize(width: 600, height: 320)
                func size(_ i: CGSize, _ v: CGSize, _ z: CGFloat) -> CGSize {
                    KelvinPassPhotoLayout.size(image: i, viewport: v, zoom: z)
                }
                precondition(size(panorama, portrait, 2) == CGSize(width: 640, height: 80))
                precondition(size(tall, landscape, 2) == CGSize(width: 80, height: 640))
                precondition(size(portrait, portrait, 8) == CGSize(width: 1280, height: 2400))
                precondition(size(tall, .zero, 1) == .zero)
                precondition(size(.zero, landscape, 2) == .zero)
                for invalid in [CGFloat.nan, .infinity, -.infinity, -1, 0] {
                    precondition(size(portrait, portrait, invalid) == portrait)
                }
            }
        }
        """
        with tempfile.TemporaryDirectory() as path:
            swift, binary = Path(path) / "Photo.swift", Path(path) / "photo"
            swift.write_text(driver)
            subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                            str(swift), "-o", str(binary)], check=True, timeout=90)
            subprocess.run([str(binary)], check=True, timeout=10)

    def test_pass_polish_and_confirmation_paths(self):
        native = ROOT / "Kelvin/NativeComposerKit/Sources/NativeComposerKit"
        editor = (native / "NativeText.swift").read_text()
        self.assertIn("v.textDragInteraction?.isEnabled = !restricted", editor)
        self.assertIn("v.writingToolsBehavior = restricted ? .none : .default", editor)
        self.assertIn("if #available(iOS 18.0, *)", editor)
        self.assertIn("documentsByID: hasCurrentDocuments ? documentsByID : [:]", PASS)
        self.assertIn("kelvin.chat.retryDocumentList", PASS)
        self.assertIn("@GestureState private var pinch", PASS)
        table = (ROOT / "Kelvin/RichResponses/Sources/KelvinRichResponses/ChatGPTMarkdownView.swift").read_text()
        self.assertIn(".accessibilityLabel(Text(verbatim: spoken))", table)
        self.assertIn("copyCell(value, using: copyCode)", table)
        self.assertNotIn("copyCell(spoken", table)

    def test_scope_and_ui_guards(self):
        search = extract(PASS, '@MainActor private struct KelvinPassLocalSearch:', '// Local-only attachment cards.')
        for marker in ('state.vaultBrowseKey(workspace: w)', 'phase == .active', 'request.accepts(snapshot)',
                       'request.accepts(matches)', 'try state.checkTransfer(request.scope.epoch)',
                       'guard key == request else { return }', '.task(id: request)'):
            self.assertIn(marker, search)
        for forbidden in ('URLSession', 'UserDefaults', 'directReply', 'protectedValues()', '.bytes', '.filter {'):
            self.assertNotIn(forbidden, search)
        chat = extract(PASS, 'struct KelvinVaultChat: View', 'private struct KelvinPassSearchKey:')
        self.assertNotIn('LocalVaultIntelligence.score', chat)
        self.assertIn('.onChange(of: state.vaultBrowseSnapshot?.revision) { _, _ in applyCurrentDocuments() }', chat)
        self.assertIn('.task(id: retry) { await prepare() }', PASS)
        self.assertIn('kelvin.chat.documents.retry', PASS)
        self.assertIn('.defaultScrollAnchor(!voiceOver && scrollPolicy.shouldFollowLayout', chat)
        self.assertIn('!voiceOver', extract(chat, 'private func scheduleFollow', 'private func requestLatest'))
        viewer = extract(PASS, 'struct KelvinPassDocumentViewer:', 'struct KelvinPassQuickLook:')
        self.assertIn('.accessibilityAdjustableAction', viewer)
        self.assertEqual(viewer.count('guard canExport'), 2)
        self.assertIn('exportJob?.cancel()', viewer)
        self.assertIn('guard !Task.isCancelled, token == generation, phase != .background', viewer)


SETUP = r"""
@MainActor private final class SyntheticStore {
    var vaultCloudGeneration = 1
    var items = [VaultItemSummary]()
    var snapshot: KelvinVaultBrowseSnapshot?
    func listVaultItems(workspace: UUID) async throws -> [VaultItemSummary] {
        if items.isEmpty { throw CancellationError() }
        return items
    }
    func visibleVaultBrowseSnapshot(workspace: UUID) -> KelvinVaultBrowseSnapshot? {
        snapshot?.key.workspace == workspace ? snapshot : nil
    }
}

@MainActor private final class Host {
    struct Request { let workspace: UUID }
    let request: Request
    let state = SyntheticStore()
    var chatBrowseKey: KelvinVaultBrowseKey?
    var loadedDocumentRevision: UUID?
    var loadedDocumentKey: KelvinVaultBrowseKey?
    var documentReadFailed = false
    // CURRENT
    var documents = [VaultDocumentSummary]()
    var documentsByID = [UUID: VaultDocumentSummary]()
    var didLoadDocuments = false
    let permitted = true
    let intent = KelvinPrivateDocumentIntent.create(.all)
    var failure = false, loaded = false
    var records = [VaultItemSummary](), initialIDs = Set<UUID>()
    init(_ key: KelvinVaultBrowseKey) { request = .init(workspace: key.workspace); chatBrowseKey = key }
    func start() async { failure = false; await prepare() }
    var canShowFiles: Bool { hasCurrentDocuments }
    func publish(_ value: KelvinVaultBrowseSnapshot) { state.snapshot = value; applyCurrentDocuments() }
    // PREPARE
    // PUBLISH
}
"""


HARNESS = r"""
@main struct Checks {
    static func main() async throws {
        let w = UUID(), epoch = UUID()
        let scope = KelvinVaultBrowseKey(workspace: w, epoch: epoch, itemsRevision: 1, documentsRevision: 2, recencyRevision: 3)
        let items = ["Green railway", "railway", "Cinema"].map { title in
            VaultItemSummary(id: UUID(), workspaceID: w, kind: .password, title: title,
                             username: "", lastRevealedAt: nil, serviceName: nil,
                             projectName: nil, purpose: nil, fields: [])
        }
        let files = ["Railway Z.pdf", "Railway A.pdf", "Maps.pdf"].map { title in
            VaultDocumentSummary(id: UUID(), title: title, mediaType: "", byteCount: 1, createdAt: Date())
        }
        let snapshot = try KelvinVaultBrowseSnapshot(key: scope, items: items, documents: files)
        let refreshed = try KelvinVaultBrowseSnapshot(key: scope, items: items, documents: [files[2]])
        let host = Host(scope)
        await host.start()
        precondition(host.failure && !host.loaded && host.records.isEmpty)
        host.state.items = items
        await host.start()
        precondition(host.loaded && !host.failure && host.initialIDs == Set(items.map(\.id)))
        host.publish(snapshot)
        precondition(host.didLoadDocuments && host.documents == files && host.canShowFiles)
        host.chatBrowseKey = KelvinVaultBrowseKey(workspace: scope.workspace, epoch: scope.epoch,
            itemsRevision: scope.itemsRevision, documentsRevision: scope.documentsRevision + 1,
            recencyRevision: scope.recencyRevision)
        precondition(!host.canShowFiles)
        host.chatBrowseKey = KelvinVaultBrowseKey(workspace: scope.workspace, epoch: scope.epoch,
            itemsRevision: scope.itemsRevision + 1, documentsRevision: scope.documentsRevision,
            recencyRevision: scope.recencyRevision + 1)
        precondition(host.canShowFiles)
        host.chatBrowseKey = scope
        host.documentReadFailed = true
        host.publish(refreshed)
        precondition(host.documents == [files[2]] && host.documentsByID[files[0].id] == nil)
        host.chatBrowseKey = nil
        host.publish(snapshot)
        precondition(host.loadedDocumentRevision == refreshed.revision && !host.documentReadFailed)
        let retry = UUID()
        let request = KelvinPassSearchKey(scope: scope, revision: snapshot.revision, query: "railway", retry: retry)
        let other = KelvinPassSearchKey(scope: scope, revision: snapshot.revision, query: "maps", retry: retry)
        let empty = KelvinPassSearchKey(scope: scope, revision: snapshot.revision, query: "", retry: retry)
        let blank = try await empty.search(snapshot)
        precondition(blank == nil)
        guard let result = try await request.search(snapshot) else { fatalError("Expected local matches") }
        precondition(result.rankedItems == [items[1].id, items[0].id])
        precondition(result.orderedDocuments == [files[0].id, files[1].id])
        precondition(request.accepts(result) && !other.accepts(result))
        precondition(request.accepts(snapshot) && !request.accepts(refreshed))
        let relocked = KelvinVaultBrowseKey(workspace: w, epoch: UUID(), itemsRevision: 1, documentsRevision: 2, recencyRevision: 3)
        let protected = KelvinPassSearchKey(scope: relocked, revision: snapshot.revision, query: "railway", retry: retry)
        precondition(!protected.accepts(snapshot))
        do { _ = try await request.search(refreshed); fatalError("Wrong snapshot accepted") }
        catch is CancellationError {}
        let exact = KelvinPassDocumentLookup(revision: 1, query: "railway z", retry: retry)
        let stale = KelvinPassDocumentLookup(revision: 2, query: "railway z", retry: retry)
        let partial = KelvinPassDocumentLookup(revision: 1, query: "rail", retry: retry)
        var privateFiles = files
        privateFiles[2].caption = "Railway Z"
        let found = try await exact.match(privateFiles)
        let noFuzzy = try await partial.match(privateFiles)
        precondition(exact != stale && found.map(\.id) == [files[0].id] && noFuzzy.isEmpty)
        let cancelled = Task { try await exact.match(files) }
        cancelled.cancel()
        do { _ = try await cancelled.value; fatalError("Cancelled document scan completed") }
        catch is CancellationError {}
        let task = Task { try await request.search(snapshot) }
        task.cancel()
        do { _ = try await task.value; fatalError("Cancelled search completed") }
        catch is CancellationError {}
    }
}
"""

if __name__ == "__main__":
    unittest.main()
