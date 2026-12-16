import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    var marker: KelvinSyncMarker? { UserDefaults.standard.data(forKey: markerKey).flatMap { try? JSONDecoder().decode(KelvinSyncMarker.self, from: $0) } }
    private func saveMarker(_ revision: String, snapshot: KelvinCloudSnapshot) throws {
        guard UUID(uuidString: revision) != nil else { throw KelvinError.invalidResponse }
        let digest = try kelvinDigest(kelvinCanonical(snapshot))
        UserDefaults.standard.set(try kelvinCanonical(KelvinSyncMarker(revision: revision, digest: digest)), forKey: markerKey)
        cloudBaseline = (revision, snapshot)
    }
    private func savePreferences(_ preferences: KelvinPreferences) throws { UserDefaults.standard.set(try kelvinCanonical(preferences), forKey: "kelvin.preferences." + session.account.id) }
    private func currentSnapshot(_ store: MemoryStore) async -> KelvinCloudSnapshot { KelvinCloudSnapshot(state: await store.cloudState(), preferences: KelvinPreferences.read()) }
    private func checkMemorySync() throws {
        try requireInteractiveSession()
        guard !passOfflineMode else { throw KelvinError.denied }
    }
    private func fetchMemory(_ baseline: KelvinSyncMarker?, local: KelvinCloudSnapshot, digest: String) async throws -> KelvinRemoteSnapshot {
        // A matching marker proves the current local snapshot is a usable delta base, even after restart.
        let cached = cloudBaseline.flatMap { $0.revision == baseline?.revision ? $0.snapshot : nil }
        if let baseline, let base = cached ?? (baseline.digest == digest ? local : nil) {
            do {
                let result: KelvinDeltaResponse = try await KelvinCloudAPI.request("snapshot/delta", token: session.token, revision: baseline.revision)
                if let delta = result.delta {
                    guard result.baseRevision == baseline.revision, result.revision != baseline.revision, UUID(uuidString: result.revision) != nil, result.snapshot == nil, result.unchanged != true else { throw KelvinError.invalidResponse }
                    return KelvinRemoteSnapshot(revision: result.revision, snapshot: try delta.apply(to: base), unchanged: nil)
                }
                if result.unchanged == true {
                    guard result.revision == baseline.revision, result.snapshot == nil else { throw KelvinError.invalidResponse }
                    return KelvinRemoteSnapshot(revision: result.revision, snapshot: base, unchanged: true)
                }
                return KelvinRemoteSnapshot(revision: result.revision, snapshot: result.snapshot, unchanged: nil)
            } catch let error as KelvinCloudError where error.status == 404 {
                try checkMemorySync()
                let legacy: KelvinRemoteSnapshot = try await KelvinCloudAPI.request("snapshot", token: session.token, revision: baseline.revision)
                if legacy.unchanged == true {
                    guard legacy.revision == baseline.revision, legacy.snapshot == nil else { throw KelvinError.invalidResponse }
                    return KelvinRemoteSnapshot(revision: legacy.revision, snapshot: base, unchanged: true)
                }
                return legacy
            }
        }
        return try await KelvinCloudAPI.request("snapshot", token: session.token)
    }
    private func uploadMemory(_ snapshot: KelvinCloudSnapshot, remote: KelvinRemoteSnapshot) async throws -> KelvinRevision {
        try checkMemorySync()
        if let previous = remote.snapshot, remote.revision != "0" {
            let delta = try KelvinCloudDelta(from: previous, to: snapshot)
            let patch = try kelvinCanonical(KelvinDeltaUpload(revision: remote.revision, delta: delta))
            let full = try kelvinCanonical(KelvinCloudAPI.Upload(revision: remote.revision, snapshot: snapshot))
            if patch.count < full.count {
                do { return try await KelvinCloudAPI.request("snapshot/delta", method: "PUT", token: session.token, data: patch) }
                catch let error as KelvinCloudError where error.status == 404 { try checkMemorySync() }
            }
            return try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: full)
        }
        return try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: kelvinCanonical(KelvinCloudAPI.Upload(revision: remote.revision, snapshot: snapshot)))
    }
    private func acceptCloud(_ snapshot: KelvinCloudSnapshot, revision: String, expected: KelvinCloudSnapshot, store: MemoryStore) async throws {
        try checkMemorySync()
        let now = await currentSnapshot(store)
        try checkMemorySync()
        guard now == expected else { requestSync(.memorySync); throw CancellationError() }
        if snapshot.state != now.state { try await store.restoreCloud(snapshot.state); KelvinMarkdownCache.shared.clear() }
        // Preferences can be changed by the UI while the actor persists the database.
        if KelvinPreferences.read() == now.preferences { snapshot.preferences.apply() }
        try savePreferences(KelvinPreferences.read())
        try saveMarker(revision, snapshot: snapshot)
        initialRestoreComplete = true; await reloadSelection(store)
        if await currentSnapshot(store) != snapshot { requestSync(.memorySync) }
    }
    func reloadSelection(_ store: MemoryStore) async {
        workspaces = await store.workspaces(); memoryRevision = UUID(); let previous = workspace; let remembered = UserDefaults.standard.string(forKey: "kelvin.quick.workspace." + session.account.id).flatMap(UUID.init(uuidString:)); let selected = workspace.flatMap { id in workspaces.first { $0.id == id }?.id } ?? remembered.flatMap { id in workspaces.first { $0.id == id }?.id } ?? workspaces.first?.id
        guard let selected else { workspace = nil; conversations = []; current = nil; inheritedSegments = []; vaultMessages = []; passConversations = []; passConversation = nil; passCatalogWorkspace = nil; passHistoryRevision = UUID(); memories = []; conversation = nil; historyRevision = UUID(); return }
        do { let records = try await store.records(selected); let preferred: UUID?; if previous != selected { preferred = try await store.catalog(selected).first(where: { !$0.archived })?.id } else { preferred = conversation }; try await setChats(store, workspace: selected, preferred: preferred); memories = records } catch { reportOperationError(error) }
    }
    func syncCloud() async {
        guard !session.isLocal, !passOfflineMode, let store, !busy, !sessionExpired, !cloudConflict else { return }
        guard let operation = beginOperation(.memorySync) else { return }; defer { endOperation(operation) }
        do {
            try checkMemorySync()
            var local = await currentSnapshot(store); try savePreferences(local.preferences)
            var digest = try kelvinDigest(kelvinCanonical(local)); let baseline = marker
            let remote = try await fetchMemory(baseline, local: local, digest: digest)
            try checkMemorySync()
            guard remote.revision == "0" ? remote.snapshot == nil : UUID(uuidString: remote.revision) != nil && remote.snapshot != nil else { throw KelvinError.invalidResponse }
            // A failed first import is retried; it never creates an empty remote account silently.
            let importKey = "kelvin.import." + session.account.id
            if UserDefaults.standard.bool(forKey: importKey), baseline == nil {
                if remote.snapshot == nil, local.workspaces.isEmpty, FileManager.default.fileExists(atPath: KelvinAttachments.legacyMemory.path), UserDefaults.standard.string(forKey: "kelvin.legacy.importedBy") == nil {
                    let legacy = try MemoryStore(file: KelvinAttachments.legacyMemory, cipher: AppleVault().memoryCipher(existingStore: true))
                    try await store.restoreCloud(legacy.cloudState()); UserDefaults.standard.set(session.account.id, forKey: "kelvin.legacy.importedBy")
                    local = await currentSnapshot(store); digest = try kelvinDigest(kelvinCanonical(local))
                }
                UserDefaults.standard.removeObject(forKey: importKey)
            }
            if let remoteSnapshot = remote.snapshot {
                if remoteSnapshot == local {
                    // Includes acknowledgement of a successful upload whose HTTP response was lost.
                    try saveMarker(remote.revision, snapshot: remoteSnapshot)
                } else if let baseline {
                    if baseline.revision == remote.revision {
                        let result = try await uploadMemory(local, remote: remote)
                        try checkMemorySync(); try saveMarker(result.revision, snapshot: local)
                    } else if baseline.digest == digest {
                        try await acceptCloud(remoteSnapshot, revision: remote.revision, expected: local, store: store)
                    } else if let cached = cloudBaseline, cached.revision == baseline.revision {
                        let merged = try KelvinCloudDelta.merge(base: cached.snapshot, local: local, remote: remoteSnapshot)
                        // Validate and commit on the server BEFORE applying the merged graph locally.
                        let revision: String
                        if merged == remoteSnapshot { revision = remote.revision }
                        else {
                            do { revision = try await uploadMemory(merged, remote: remote).revision }
                            catch let e as KelvinCloudError where e.status == 400 { throw KelvinSyncConflict.overlap }
                        }
                        try await acceptCloud(merged, revision: revision, expected: local, store: store)
                    } else { throw KelvinSyncConflict.overlap }
                } else {
                    guard local.workspaces.isEmpty, local.conversations.isEmpty, local.records.isEmpty else { throw KelvinSyncConflict.overlap }
                    try await acceptCloud(remoteSnapshot, revision: remote.revision, expected: local, store: store)
                }
            } else {
                guard baseline == nil || baseline?.revision == "0" else { cloudConflict = true; cloudStatus = "Cloud snapshot missing — local data preserved"; return }
                if await store.workspaces().isEmpty { _ = try await store.createWorkspace("Personal") }
                let outgoing = await currentSnapshot(store)
                let result = try await uploadMemory(outgoing, remote: remote)
                try checkMemorySync(); try saveMarker(result.revision, snapshot: outgoing); try savePreferences(outgoing.preferences)
            }
            initialRestoreComplete = true; cloudStatus = "Synced with Kelvin Cloud"; if workspace == nil { await reloadSelection(store) }
            // A preference edit during upload is not acknowledged as part of the uploaded revision.
            if let baseline = cloudBaseline, await currentSnapshot(store) != baseline.snapshot { requestSync(.memorySync) }
        } catch let e as KelvinCloudError where e.status == 401 { sessionExpired = true; cloudStatus = "Session revoked" }
        catch is KelvinSyncConflict { cloudConflict = true; cloudStatus = "Sync conflict — local data preserved" }
        catch let e as KelvinCloudError where e.status == 409 {
            if e.code == "SYNC_CONFLICT" { cloudStatus = "Not synced: " + e.localizedDescription } // Next periodic sync fetches the new revision; never blindly repeat a write.
            else { cloudConflict = true; cloudStatus = "Sync conflict — local data preserved" }
        }
        catch is CancellationError {} catch { cloudStatus = "Not synced: " + error.localizedDescription; if marker != nil { initialRestoreComplete = true; await reloadSelection(store) } }
    }
    // Explicit choice only for overlapping edits. Preserve remote tombstones even when choosing local.
    func resolveCloud(useRemote: Bool) async {
        guard let store, !busy, cloudConflict else { return }; guard let operation = beginOperation(.memorySync) else { return }; defer { endOperation(operation) }
        do {
            try checkMemorySync()
            let local = await currentSnapshot(store)
            let remote: KelvinRemoteSnapshot = try await KelvinCloudAPI.request("snapshot", token: session.token)
            try checkMemorySync()
            if useRemote { guard let snapshot = remote.snapshot else { throw KelvinError.invalidResponse }; try await acceptCloud(snapshot, revision: remote.revision, expected: local, store: store) }
            else {
                if let remoteState = remote.snapshot?.state { try await store.mergeRemoteDeletions(remoteState); KelvinMarkdownCache.shared.clear() }
                let snapshot = await currentSnapshot(store); let result = try await uploadMemory(snapshot, remote: remote)
                try checkMemorySync(); try saveMarker(result.revision, snapshot: snapshot)
            }
            cloudConflict = false; initialRestoreComplete = true; cloudStatus = "Synced with Kelvin Cloud"; await reloadSelection(store)
        } catch { cloudStatus = "Not synced: " + error.localizedDescription }
    }
    // File selection and review are local. Only explicitly approved text is committed and synced.
    func scheduleCloudSync() {
        requestSync(.memorySync)
    }
    private func vaultDeviceKey() throws -> KelvinVaultDeviceKey? {
        guard let data = try vault.cloudKeyData() else { return nil }
        return try JSONDecoder().decode(KelvinVaultDeviceKey.self, from: data)
    }
    private func saveVaultDeviceKey(_ record: KelvinVaultDeviceKey) throws { try vault.saveCloudKeyData(kelvinCanonical(record)) }
    func refreshVaultCloud() async {
        guard !session.isLocal, !passOfflineMode, !vaultCloudBusy, !sessionExpired else { return }
        do {
            vaultCloudEnabled = try vaultDeviceKey() != nil
            if vaultCloudEnabled { await syncVaultCloud() }
            else { vaultCloudStatus = "Vault cloud is not enabled" }
        } catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved" }
    }
    func scheduleVaultSync() {
        vaultCloudGeneration += 1
        guard vaultCloudEnabled else { return }
        requestSync(.vaultSync)
    }
    // Setup requires a locally generated, confirmed recovery code. Recovery validates the existing
    // ciphertext before installing a new hardware-bound key; an incorrect code cannot overwrite cloud data.
    func configureVaultCloud(code: String, restoring: Bool) async throws {
        try requireInteractiveSession()
        guard !session.isLocal, !passOfflineMode, !vaultCloudBusy, !busy, !sessionExpired else { throw KelvinError.denied }
        guard let operation = beginOperation(.vaultSync) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let root = try KelvinVaultCrypto.root(code)
        let epoch = try await authorizeTransfer()
        guard !passOfflineMode else { throw KelvinError.denied }
        let account = session.account.id
        let remote: KelvinVaultRemote = try await KelvinCloudAPI.request("vault", token: session.token)
        try checkTransfer(epoch); guard !passOfflineMode else { throw KelvinError.denied }
        guard restoring ? remote.revision > 0 : remote.revision == 0 else { throw KelvinError.denied }
        let decoded = try KelvinVaultCrypto.open(remote, root: root, account: account)
        let digest = remote.ciphertext.map { kelvinDigest(Data($0.utf8)) }
        if let old = try vaultDeviceKey() { guard restoring, remote.revision >= old.revision, remote.revision != old.revision || digest == old.digest else { throw KelvinError.denied } }
        _ = try vault.cloudSnapshot().merged(with: decoded)
        let record = try KelvinVaultCrypto.protect(root, account: account, revision: remote.revision, digest: digest)
        try saveVaultDeviceKey(record)
        vaultCloudEnabled = true
        do { try await performVaultSync(record: record, root: root, remote: remote) }
        catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved"; throw error }
    }
    func syncVaultCloud() async {
        guard !passOfflineMode, vaultCloudEnabled, !vaultCloudBusy, !busy, !sessionExpired, UIApplication.shared.applicationState == .active else { return }
        guard let operation = beginOperation(.vaultSync) else { return }; defer { endOperation(operation) }
        vaultCloudStatus = "Syncing encrypted Vault…"
        do {
            try requireVaultSession()
            // Retrying a CAS conflict always starts from freshly authenticated ciphertext.
            for attempt in 0..<3 {
                try checkMemorySync()
                guard let record = try vaultDeviceKey() else { throw KelvinError.denied }
                let root = try KelvinVaultCrypto.unprotect(record, account: session.account.id)
                let remote: KelvinVaultRemote = try await KelvinCloudAPI.request("vault", token: session.token)
                do { try await performVaultSync(record: record, root: root, remote: remote); break }
                catch let error as KelvinCloudError where error.status == 409 && attempt < 2 {
                    try await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
                }
            }
        } catch let error as KelvinCloudError where error.status == 401 { sessionExpired = true; vaultCloudStatus = "Session revoked" }
        catch let error as KelvinCloudError where error.status == 409 { vaultCloudStatus = "Vault changed on another device — retry sync" }
        catch is CancellationError { vaultCloudStatus = "Vault sync interrupted — retry sync" }
        catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved" }
    }
    private func performVaultSync(record: KelvinVaultDeviceKey, root: Data, remote: KelvinVaultRemote) async throws {
        try checkMemorySync()
        let account = session.account.id
        let digest = remote.ciphertext.map { kelvinDigest(Data($0.utf8)) }
        guard remote.revision >= record.revision, remote.revision != record.revision || digest == record.digest else { throw KelvinError.denied }
        let cloud = try KelvinVaultCrypto.open(remote, root: root, account: account)
        let local = try vault.cloudSnapshot()
        let merged = try local.merged(with: cloud)
        var marker = record
        if remote.revision == 0 || merged != cloud {
            let encrypted = try KelvinVaultCrypto.seal(merged, root: root, account: account, revision: remote.revision + 1)
            let result: KelvinVaultRevision = try await KelvinCloudAPI.request("vault", method: "PUT", token: session.token, data: kelvinCanonical(KelvinVaultUpload(revision: remote.revision, ciphertext: encrypted)))
            try checkMemorySync()
            guard result.revision == remote.revision + 1 else { throw KelvinError.invalidResponse }
            marker.revision = result.revision; marker.digest = kelvinDigest(Data(encrypted.utf8))
        } else { marker.revision = remote.revision; marker.digest = digest }
        // No destructive local replacement; an interrupted write is replayable with the same tombstones.
        if merged != local { try vault.applyCloudSnapshot(merged); vaultCloudGeneration += 1 }
        try saveVaultDeviceKey(marker)
        vaultCloudStatus = "Encrypted Vault synced"
    }
}
