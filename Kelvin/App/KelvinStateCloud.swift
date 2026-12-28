import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState. Network waits own a sync
// flight, not the exclusive mutation boundary. Only installation of a remote
// graph (and the rare server-validated three-way merge) takes a commit lease.
extension AppState {
    var marker: KelvinSyncMarker? { UserDefaults.standard.data(forKey: markerKey).flatMap { try? JSONDecoder().decode(KelvinSyncMarker.self, from: $0) } }
    private func checkedMarker() throws -> KelvinSyncMarker? {
        guard UserDefaults.standard.object(forKey: markerKey) != nil else { return nil }
        guard let marker, marker.revision == "0" || UUID(uuidString: marker.revision) != nil, !marker.digest.isEmpty else { throw KelvinError.invalidResponse }
        return marker
    }
    private func saveMarker(_ revision: String, snapshot: KelvinCloudSnapshot, store: MemoryStore) async throws {
        guard UUID(uuidString: revision) != nil else { throw KelvinError.invalidResponse }
        let digest = try await KelvinCloudCodec.digest(snapshot)
        try checkMemorySync()
        let acknowledged = KelvinSyncMarker(revision: revision, digest: digest)
        if marker != acknowledged || cloudBaseline?.revision != revision {
            // Write encrypted base first; an interrupted update can only produce a
            // mismatched optional cache, never an acknowledged but unvalidated graph.
            do {
                let payload = try await KelvinCloudCodec.encodeCheckpoint(.init(marker: acknowledged, snapshot: snapshot))
                try checkMemorySync()
                try await store.saveCloudCheckpoint(payload)
            } catch is CancellationError { throw CancellationError() }
            catch { KelvinDiagnostics.operationFailed() }
        }
        try checkMemorySync()
        UserDefaults.standard.set(try kelvinCanonical(acknowledged), forKey: markerKey)
        cloudBaseline = (revision, snapshot)
    }
    private func savePreferences(_ preferences: KelvinPreferences) throws {
        let key = "kelvin.preferences." + session.account.id
        let data = try kelvinCanonical(preferences)
        if UserDefaults.standard.data(forKey: key) != data { UserDefaults.standard.set(data, forKey: key) }
    }
    private func currentSnapshot(_ store: MemoryStore) async -> KelvinCloudSnapshot { KelvinCloudSnapshot(state: await store.cloudState(), preferences: KelvinPreferences.read()) }
    private func checkMemorySync() throws {
        try requireInteractiveSession()
        guard !passOfflineMode else { throw CancellationError() }
    }
    private func restoreAcknowledgedBase(_ baseline: KelvinSyncMarker?, store: MemoryStore) async throws {
        guard let baseline, baseline.revision != "0", cloudBaseline?.revision != baseline.revision else { return }
        cloudBaseline = nil
        do {
            guard let data = try await store.loadCloudCheckpoint(),
                  let snapshot = try await KelvinCloudCodec.decodeCheckpoint(data, marker: baseline) else { return }
            try checkMemorySync()
            cloudBaseline = (baseline.revision, snapshot)
        } catch is CancellationError { throw CancellationError() }
        catch { /* Missing/corrupt optional base: do not use it and do not delete local memory. */ }
    }
    private func fetchMemory(_ baseline: KelvinSyncMarker?, local: KelvinCloudSnapshot, digest: String) async throws -> KelvinRemoteSnapshot {
        try checkMemorySync()
        let cached = cloudBaseline.flatMap { $0.revision == baseline?.revision ? $0.snapshot : nil }
        if let baseline, baseline.revision != "0", let base = cached ?? (baseline.digest == digest ? local : nil) {
            do {
                let result: KelvinDeltaResponse = try await KelvinCloudAPI.request("snapshot/delta", token: session.token, revision: baseline.revision)
                try checkMemorySync()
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
            } catch is DecodingError {
                // A malformed delta is not a valid base. Re-fetch the full graph.
                try checkMemorySync()
            } catch KelvinError.invalidResponse { try checkMemorySync() }
        }
        try checkMemorySync()
        return try await KelvinCloudAPI.request("snapshot", token: session.token)
    }
    private func validateRemote(_ remote: KelvinRemoteSnapshot) throws {
        if remote.revision == "0" {
            guard remote.snapshot == nil, remote.unchanged != true else { throw KelvinError.invalidResponse }
        } else {
            guard UUID(uuidString: remote.revision) != nil, let snapshot = remote.snapshot,
                  snapshot.version == 1, !snapshot.conversations.contains(where: { $0.localOnly == true }) else { throw KelvinError.invalidResponse }
        }
    }
    private func uploadMemory(_ snapshot: KelvinCloudSnapshot, remote: KelvinRemoteSnapshot) async throws -> KelvinRevision {
        try checkMemorySync()
        let encoded = try await KelvinCloudCodec.encodeUpload(snapshot, remote: remote)
        try checkMemorySync()
        let result: KelvinRevision
        if let patch = encoded.patch {
            do {
                let response: KelvinRevision = try await KelvinCloudAPI.request("snapshot/delta", method: "PUT", token: session.token, data: patch)
                guard UUID(uuidString: response.revision) != nil, response.revision != remote.revision else { throw KelvinError.invalidResponse }
                return response
            } catch let error as KelvinCloudError where error.status == 404 { try checkMemorySync() }
        }
        result = try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: encoded.full)
        guard UUID(uuidString: result.revision) != nil, result.revision != remote.revision else { throw KelvinError.invalidResponse }
        return result
    }
    private func withMemoryCommit<T>(_ flight: KelvinOperationLease, _ body: () async throws -> T) async throws -> T {
        let lease = try beginSyncCommit(flight)
        defer { endOperation(lease) }
        return try await body()
    }
    // Caller owns the exclusive mutation lease. Recheck scope and state before
    // and after every suspension; actor-side compare prevents stale replacement.
    private func acceptCloud(_ snapshot: KelvinCloudSnapshot, revision: String, expected: KelvinCloudSnapshot, store: MemoryStore) async throws {
        try checkMemorySync()
        let now = await currentSnapshot(store)
        try checkMemorySync()
        guard now == expected else { throw KelvinSyncDeferred.foreground }
        if snapshot.state != now.state {
            try await store.restoreCloud(snapshot.state, ifCurrent: now.state)
            cloudSelectionNeedsReload = true
            // The graph is already committed. Reconcile local UI even if the
            // network task was cancelled by an offline toggle during SQLite IO.
            await reconcileCommittedSelection(store)
            try checkMemorySync()
        }
        // Preferences may be independently edited while database IO was awaited.
        if KelvinPreferences.read() == now.preferences { snapshot.preferences.apply() }
        try savePreferences(KelvinPreferences.read())
        try await saveMarker(revision, snapshot: snapshot, store: store)
        try checkMemorySync()
        initialRestoreComplete = true
        if workspace == nil { _ = await reloadSelection(store) }
    }
    // A short independent local-only task is deliberately not tied to the
    // cancelled network task. The scope gate still rejects retired/locked sessions.
    private func reconcileCommittedSelection(_ store: MemoryStore) async {
        let reload = Task { @MainActor in
            guard (try? self.requireInteractiveSession()) != nil else { return }
            KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
            if await self.reloadSelection(store) { self.cloudSelectionNeedsReload = false }
        }
        await reload.value
    }
    func repairCloudSelection() async {
        guard cloudSelectionNeedsReload, let store, !busy, !retired,
              (try? requireInteractiveSession()) != nil, let lease = beginOperation(.startup) else { return }
        defer { endOperation(lease) }
        await reconcileCommittedSelection(store)
    }
    @discardableResult func reloadSelection(_ store: MemoryStore) async -> Bool {
        let spaces = await store.workspaces()
        guard (try? requireVaultSession()) != nil else { return false }
        if workspaces != spaces { workspaces = spaces; memoryRevision = UUID() }
        let previous = workspace
        let remembered = UserDefaults.standard.string(forKey: "kelvin.quick.workspace." + session.account.id).flatMap(UUID.init(uuidString:))
        let selected = workspace.flatMap { id in spaces.first { $0.id == id }?.id } ?? remembered.flatMap { id in spaces.first { $0.id == id }?.id } ?? spaces.first?.id
        guard let selected else { workspace = nil; conversations = []; current = nil; inheritedSegments = []; passIndex = KelvinTranscriptIndex(); vaultMessages = []; passConversations = []; passConversation = nil; passTopicJump = nil; passNavigationRevision = UUID(); passCatalogWorkspace = nil; passHistoryRevision = UUID(); memories = []; conversation = nil; historyRevision = UUID(); return true }
        do {
            let records = try await store.records(selected)
            let preferred: UUID?
            if previous != selected { preferred = try await store.catalog(selected).first(where: { !$0.archived })?.id }
            else { preferred = conversation }
            try requireVaultSession()
            try await setChats(store, workspace: selected, preferred: preferred)
            try requireVaultSession()
            if memories != records { memories = records; memoryRevision = UUID() }
            return true
        } catch { reportOperationError(error); return false }
    }
    func syncCloud() async {
        guard !session.isLocal, let store, !sessionExpired, !cloudConflict else { return }
        await runSync(.memorySync) { flight in
            await self.performMemorySync(store, flight: flight)
        }
    }
    private func performMemorySync(_ store: MemoryStore, flight: KelvinOperationLease) async -> KelvinSyncOutcome {
        if workspace == nil { bootstrapPhase = .restoring }
        defer { if bootstrapPhase == .restoring { bootstrapPhase = workspace == nil ? .retryRequired : .ready } }
        do {
            try requireSyncFlight(flight)
            let baseline = try checkedMarker()
            try await restoreAcknowledgedBase(baseline, store: store)
            let captured = await currentSnapshot(store)
            let capturedDigest = try await KelvinCloudCodec.digest(captured)
            try requireSyncFlight(flight)
            let remote = try await fetchMemory(baseline, local: captured, digest: capturedDigest)
            try requireSyncFlight(flight)
            try validateRemote(remote)
            // Re-read after the network wait: the user may have edited local data.
            // Never restore/upload from an obsolete assumption about the device.
            var local = await currentSnapshot(store)
            try requireSyncFlight(flight)
            try savePreferences(local.preferences)
            let importKey = "kelvin.import." + session.account.id
            if UserDefaults.standard.bool(forKey: importKey), baseline == nil {
                if remote.snapshot == nil, local.workspaces.isEmpty, FileManager.default.fileExists(atPath: KelvinAttachments.legacyMemory.path), UserDefaults.standard.string(forKey: "kelvin.legacy.importedBy") == nil {
                    try await withMemoryCommit(flight) {
                        let legacy = try MemoryStore(file: KelvinAttachments.legacyMemory, cipher: vault.memoryCipher(existingStore: true))
                        let incoming = await legacy.cloudState()
                        try requireSyncFlight(flight)
                        try await store.restoreCloud(incoming, ifCurrent: local.state)
                        cloudSelectionNeedsReload = true
                        await reconcileCommittedSelection(store)
                        try requireSyncFlight(flight)
                        UserDefaults.standard.set(session.account.id, forKey: "kelvin.legacy.importedBy")
                    }
                    local = await currentSnapshot(store)
                }
                try requireSyncFlight(flight)
                UserDefaults.standard.removeObject(forKey: importKey)
            }
            let digest = try await KelvinCloudCodec.digest(local)
            try requireSyncFlight(flight)
            if let remoteSnapshot = remote.snapshot {
                if remoteSnapshot == local {
                    try await saveMarker(remote.revision, snapshot: remoteSnapshot, store: store)
                } else if let baseline {
                    if baseline.revision == remote.revision {
                        let result = try await uploadMemory(local, remote: remote)
                        try requireSyncFlight(flight)
                        try await saveMarker(result.revision, snapshot: local, store: store)
                    } else if baseline.digest == digest {
                        try await withMemoryCommit(flight) {
                            try await acceptCloud(remoteSnapshot, revision: remote.revision, expected: local, store: store)
                        }
                    } else if let cached = cloudBaseline, cached.revision == baseline.revision {
                        let merged = try await KelvinCloudCodec.merge(base: cached.snapshot, local: local, remote: remoteSnapshot)
                        // Rare divergent graph: hold a commit lease through server validation.
                        // Never install a merged graph that the server rejected.
                        try await withMemoryCommit(flight) {
                            guard await currentSnapshot(store) == local else { throw KelvinSyncDeferred.foreground }
                            try requireSyncFlight(flight)
                            let revision: String
                            if merged == remoteSnapshot { revision = remote.revision }
                            else {
                                do { revision = try await uploadMemory(merged, remote: remote).revision }
                                catch let e as KelvinCloudError where e.status == 400 { throw KelvinSyncConflict.overlap }
                            }
                            try await acceptCloud(merged, revision: revision, expected: local, store: store)
                        }
                    } else { throw KelvinSyncConflict.overlap }
                } else {
                    guard local.workspaces.isEmpty, local.conversations.isEmpty, local.records.isEmpty else { throw KelvinSyncConflict.overlap }
                    try await withMemoryCommit(flight) {
                        try await acceptCloud(remoteSnapshot, revision: remote.revision, expected: local, store: store)
                    }
                }
            } else {
                guard baseline == nil || baseline?.revision == "0" else { cloudConflict = true; cloudStatus = "Cloud snapshot missing — local data preserved"; return .blocked }
                if await store.workspaces().isEmpty {
                    try await withMemoryCommit(flight) {
                        try requireSyncFlight(flight)
                        if await store.workspaces().isEmpty {
                            try requireSyncFlight(flight)
                            _ = try await store.createWorkspace("Personal")
                            cloudSelectionNeedsReload = true
                            await reconcileCommittedSelection(store)
                            try requireSyncFlight(flight)
                        }
                    }
                }
                // Revision zero has been authoritatively confirmed. A later failed
                // upload must not disable a usable local first workspace.
                try requireSyncFlight(flight)
                initialRestoreComplete = true
                let outgoing = await currentSnapshot(store)
                let result = try await uploadMemory(outgoing, remote: remote)
                try requireSyncFlight(flight)
                try await saveMarker(result.revision, snapshot: outgoing, store: store)
            }
            try requireSyncFlight(flight)
            initialRestoreComplete = true
            if workspace == nil {
                try await withMemoryCommit(flight) { _ = await reloadSelection(store) }
            }
            let latest = await currentSnapshot(store)
            try requireSyncFlight(flight)
            if let baseline = cloudBaseline, latest != baseline.snapshot {
                cloudStatus = "Not synced"; requestSync(.memorySync)
            } else { cloudStatus = "Synced with Kelvin Cloud" }
            return .success
        } catch let e as KelvinCloudError where e.status == 401 {
            if Task.isCancelled { return .deferred }
            sessionExpired = true; cloudStatus = "Session revoked"; return .blocked
        } catch is KelvinSyncConflict {
            if Task.isCancelled { return .deferred }
            cloudConflict = true; cloudStatus = "Sync conflict — local data preserved"; return .blocked
        } catch is KelvinSyncDeferred { cloudStatus = "Not synced"; return .deferred }
        catch is CancellationError { return .deferred }
        catch let e as KelvinCloudError where e.status == 409 {
            if Task.isCancelled { return .deferred }
            if e.code == "SYNC_CONFLICT" { cloudStatus = "Not synced"; return .retry }
            cloudConflict = true; cloudStatus = "Sync conflict — local data preserved"; return .blocked
        } catch {
            if Task.isCancelled { return .deferred }
            cloudStatus = "Not synced"
            if marker != nil { initialRestoreComplete = true }
            return .retry
        }
    }
    // Explicit choice only for overlapping edits. Preserve remote tombstones even when choosing local.
    func resolveCloud(useRemote: Bool) async {
        guard let store, !busy, !memorySyncBusy, cloudConflict, !passOfflineMode else { return }
        guard await pauseSyncForExclusiveOperation() else { return }
        defer { resumeAfterExclusiveOperation() }
        guard !busy, cloudConflict, !passOfflineMode, !Task.isCancelled else { return }
        guard let operation = beginOperation(.memorySync) else { return }; defer { endOperation(operation) }
        do {
            try checkMemorySync()
            let local = await currentSnapshot(store)
            let remote: KelvinRemoteSnapshot = try await KelvinCloudAPI.request("snapshot", token: session.token)
            try checkMemorySync()
            try validateRemote(remote)
            if useRemote {
                guard let snapshot = remote.snapshot else { throw KelvinError.invalidResponse }
                try await acceptCloud(snapshot, revision: remote.revision, expected: local, store: store)
            } else {
                if let remoteState = remote.snapshot?.state {
                    try await store.mergeRemoteDeletions(remoteState)
                    cloudSelectionNeedsReload = true
                    await reconcileCommittedSelection(store)
                    try checkMemorySync()
                }
                let snapshot = await currentSnapshot(store)
                let result = try await uploadMemory(snapshot, remote: remote)
                try checkMemorySync()
                try await saveMarker(result.revision, snapshot: snapshot, store: store)
            }
            try checkMemorySync()
            cloudConflict = false; initialRestoreComplete = true
            await reloadSelection(store)
            if let baseline = cloudBaseline, await currentSnapshot(store) != baseline.snapshot { cloudStatus = "Not synced"; requestSync(.memorySync) }
            else { cloudStatus = "Synced with Kelvin Cloud" }
        } catch let e as KelvinCloudError where e.status == 401 { sessionExpired = true; cloudStatus = "Session revoked" }
        catch { if !Task.isCancelled { cloudStatus = "Not synced" } }
    }
    // File selection and review are local. Only explicitly approved text is committed and synced.
    func scheduleCloudSync() {
        // Persist personalization even when cloud is unavailable or this is a
        // device-only profile. The account-scoped pending sync survives offline.
        if (try? requireVaultSession()) != nil { try? savePreferences(KelvinPreferences.read()) }
        if !session.isLocal, !passOfflineMode, !cloudConflict, cloudStatus != "Not synced" { cloudStatus = "Not synced" }
        requestSync(.memorySync)
    }
    private func vaultDeviceKey() throws -> KelvinVaultDeviceKey? {
        guard let data = try vault.cloudKeyData() else { return nil }
        return try JSONDecoder().decode(KelvinVaultDeviceKey.self, from: data)
    }
    private func saveVaultDeviceKey(_ record: KelvinVaultDeviceKey) throws { try vault.saveCloudKeyData(kelvinCanonical(record)) }
    func refreshVaultCloud() async { await syncVaultCloud() }
    func scheduleVaultSync() {
        vaultCloudGeneration += 1
        guard vaultCloudEnabled else { return }
        requestSync(.vaultSync)
    }
    // Setup requires a locally generated, confirmed recovery code. Recovery validates
    // existing ciphertext and preserves the confirmed key if later sync is interrupted.
    func configureVaultCloud(code: String, restoring: Bool) async throws {
        try requireInteractiveSession()
        guard !session.isLocal, !passOfflineMode, !vaultCloudBusy, !busy, !sessionExpired else { throw KelvinError.denied }
        guard await pauseSyncForExclusiveOperation() else { throw KelvinError.busy }
        defer { resumeAfterExclusiveOperation() }
        try requireInteractiveSession()
        guard !busy, !passOfflineMode else { throw KelvinError.busy }
        guard let operation = beginOperation(.vaultSync) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let root = try KelvinVaultCrypto.root(code)
        let epoch = try await authorizeTransfer()
        try checkVaultSync(epoch)
        let account = session.account.id
        let remote: KelvinVaultRemote = try await KelvinCloudAPI.request("vault", token: session.token)
        try checkVaultSync(epoch)
        guard restoring ? remote.revision > 0 : remote.revision == 0 else { throw KelvinError.denied }
        let decoded = try KelvinVaultCrypto.open(remote, root: root, account: account)
        let digest = remote.ciphertext.map { kelvinDigest(Data($0.utf8)) }
        if let old = try vaultDeviceKey() { guard restoring, remote.revision >= old.revision, remote.revision != old.revision || digest == old.digest else { throw KelvinError.denied } }
        _ = try vault.cloudSnapshot().merged(with: decoded)
        let record = try KelvinVaultCrypto.protect(root, account: account, revision: remote.revision, digest: digest)
        try checkVaultSync(epoch)
        try saveVaultDeviceKey(record)
        vaultCloudEnabled = true; vaultCloudKeyInspected = true
        do { try await performVaultSync(record: record, root: root, remote: remote, epoch: epoch, flight: nil) }
        catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved"; requestSync(.vaultSync); throw error }
    }
    private func checkVaultSync(_ epoch: UUID) throws {
        try checkMemorySync()
        try checkTransfer(epoch)
    }
    func syncVaultCloud() async {
        guard !session.isLocal, !sessionExpired else { return }
        await runSync(.vaultSync) { flight in
            await self.performVaultFlight(flight)
        }
    }
    private func performVaultFlight(_ flight: KelvinOperationLease) async -> KelvinSyncOutcome {
        let epoch = vaultAuthorizationEpoch
        do {
            try requireSyncFlight(flight)
            let saved = try vaultDeviceKey()
            vaultCloudKeyInspected = true
            guard let record = saved else {
                if vaultCloudEnabled { vaultCloudEnabled = false }
                if vaultCloudStatus != "Vault cloud is not enabled" { vaultCloudStatus = "Vault cloud is not enabled" }
                return .success
            }
            if !vaultCloudEnabled { vaultCloudEnabled = true }
            // No biometric prompt/decryption while the Vault is locked.
            guard vaultAuthorized else { vaultCloudStatus = "Paused"; return .blocked }
            try checkVaultSync(epoch)
            vaultCloudStatus = "Syncing encrypted Vault…"
            let account = session.account.id
            let root = try await KelvinBackground.run { try KelvinVaultCrypto.unprotect(record, account: account) }
            try checkVaultSync(epoch)
            // A revision conflict always retries from freshly authenticated ciphertext via the coordinator.
            let remote: KelvinVaultRemote = try await KelvinCloudAPI.request("vault", token: session.token)
            try requireSyncFlight(flight)
            try await performVaultSync(record: record, root: root, remote: remote, epoch: epoch, flight: flight)
            return .success
        } catch let e as KelvinCloudError where e.status == 401 {
            if Task.isCancelled { return .deferred }
            sessionExpired = true; vaultCloudStatus = "Session revoked"; return .blocked
        } catch let e as KelvinCloudError where e.status == 409 {
            if Task.isCancelled { return .deferred }
            vaultCloudStatus = "Vault changed on another device — retry sync"; return .retry
        } catch is KelvinSyncDeferred { vaultCloudStatus = "Not synced"; return .deferred }
        catch is CancellationError { return .deferred }
        catch {
            if Task.isCancelled { return .deferred }
            vaultCloudStatus = "Vault cloud unavailable — local data preserved"; return .retry
        }
    }
    private func performVaultSync(record: KelvinVaultDeviceKey, root: Data, remote: KelvinVaultRemote, epoch: UUID, flight: KelvinOperationLease?) async throws {
        try checkVaultSync(epoch)
        let account = session.account.id, localVault = vault, generation = vaultCloudGeneration
        let digest = remote.ciphertext.map { kelvinDigest(Data($0.utf8)) }
        guard remote.revision >= record.revision, remote.revision < Int.max,
              remote.revision != record.revision || digest == record.digest else { throw KelvinError.denied }
        let prepared = try await KelvinBackground.run {
            let cloud = try KelvinVaultCrypto.open(remote, root: root, account: account)
            let local = try localVault.cloudSnapshot()
            let merged = try local.merged(with: cloud)
            let encrypted: String? = remote.revision == 0 || merged != cloud ? try KelvinVaultCrypto.seal(merged, root: root, account: account, revision: remote.revision + 1) : nil
            return KelvinVaultSyncPreparation(local: local, merged: merged, encrypted: encrypted)
        }
        try checkVaultSync(epoch)
        guard generation == vaultCloudGeneration else { throw KelvinSyncDeferred.foreground }
        var marker = record
        // Send an immutable encrypted snapshot. A new local edit is never
        // overwritten by the acknowledgement of this older snapshot.
        if let encrypted = prepared.encrypted {
            let result: KelvinVaultRevision = try await KelvinCloudAPI.request("vault", method: "PUT", token: session.token, data: kelvinCanonical(KelvinVaultUpload(revision: remote.revision, ciphertext: encrypted)))
            try checkVaultSync(epoch)
            guard result.revision == remote.revision + 1 else { throw KelvinError.invalidResponse }
            marker.revision = result.revision; marker.digest = kelvinDigest(Data(encrypted.utf8))
        } else { marker.revision = remote.revision; marker.digest = digest }
        let lease = try flight.map { try beginSyncCommit($0) }
        defer { if let lease { endOperation(lease) } }
        try checkVaultSync(epoch)
        guard generation == vaultCloudGeneration else { throw KelvinSyncDeferred.foreground }
        if prepared.merged != prepared.local {
            // Generation also advances on partial local application, so summaries
            // never survive changed Keychain contents. The merge is replayable.
            defer { vaultCloudGeneration += 1 }
            try await KelvinBackground.run { try localVault.applyCloudSnapshot(prepared.merged) }
            try checkVaultSync(epoch)
        }
        try checkVaultSync(epoch)
        try saveVaultDeviceKey(marker)
        vaultCloudStatus = "Encrypted Vault synced"
    }
}

private struct KelvinVaultSyncPreparation: Sendable {
    let local: VaultCloudSnapshot
    let merged: VaultCloudSnapshot
    let encrypted: String?
}
