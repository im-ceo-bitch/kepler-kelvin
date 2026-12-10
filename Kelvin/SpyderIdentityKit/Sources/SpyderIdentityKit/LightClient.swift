#if canImport(SpyderIdentityLightFFI) && canImport(Security)
import Foundation
import SpyderIdentityLightFFI

/// Supply this configuration from an independently authenticated, bundled source.
/// Never accept validator pins or checkpoint from an RPC response.
public struct IdentityLightConfiguration: Decodable, Sendable {
    struct Validator: Codable, Sendable { let public_key: String; let power: UInt64 }
    struct Validators: Codable, Sendable { let chain_id: String; let genesis_hash: String; let members: [Validator] }
    let anchor: SpyderCheckpointAnchor, validators: Validators
    let proof_origins: [URL], identity_submit_origin: URL?
    let max_age_ms: UInt64, max_future_ms: UInt64, minimum_height: UInt64
    let bootstrap_checkpoint: SpyderCheckpointRecord?
    public var network: IdentityNetwork { get throws { try IdentityNetwork(chainID: anchor.chain_id, genesis: anchor.genesis_hash, validatorSetHash: anchor.validator_set_hash) } }
    public static func loadTrusted(_ data: Data) throws -> Self {
        guard data.count <= 128 * 1024 else { throw IdentityError.invalid }
        let c = try JSONDecoder().decode(Self.self, from: data); try c.validate(); return c
    }
    func validate() throws {
        _ = try network
        guard anchor.chain_id == "spider-names-devnet-1", validators.chain_id == anchor.chain_id, validators.genesis_hash == anchor.genesis_hash,
              (1...256).contains(validators.members.count), Set(validators.members.map(\.public_key)).count == validators.members.count,
              validators.members.allSatisfy({ (try? IdentityWire.bytes($0.public_key)) != nil && $0.power > 0 }),
              (1...8).contains(proof_origins.count), Set(proof_origins).count == proof_origins.count,
              identity_submit_origin.map({ proof_origins.contains($0) }) ?? true,
              (1...120_000).contains(max_age_ms), max_future_ms <= 30_000 else { throw IdentityError.invalid }
        for origin in proof_origins { _ = try SpyderIdentityProofSource(origin: origin) }
        if let bootstrap_checkpoint {
            try SpyderCheckpointPolicy.validate(bootstrap_checkpoint, anchor: anchor, floor: minimum_height)
            guard bootstrap_checkpoint.identity_root != nil else { throw IdentityError.invalid }
        }
    }
}
public actor SpyderIdentityLightClient {
    private struct Query: Encodable, Sendable {
        let kind: String; var identity_id: String? = nil; var device_key: String? = nil; var role: IdentityRole? = nil; var controller_key: String? = nil; var name: String? = nil; var allow_rename: Bool? = nil
    }
    private struct Trusted: Encodable {
        let anchor: SpyderCheckpointAnchor; let validators: IdentityLightConfiguration.Validators
        let local_checkpoint: SpyderCheckpointRecord?; let now_ms: UInt64; let max_age_ms: UInt64; let max_future_ms: UInt64; let min_height: UInt64; let query: Query?
    }
    private struct Proof: Encodable { let evidence: [String]; let snapshot: String? }
    private struct ResultValue: Decodable, Sendable {
        struct Name: Decodable, Sendable { let identity_id: String; let retired_at: UInt64? }
        let kind: String, height: UInt64
        let identity_id: String?, device_key: String?, role: IdentityRole?, stage: String?, active_name: String?, name_available: Bool?, payload: IdentityOperation?, name: String?, record: Name?
    }
    private struct Reply: Decodable, Sendable { let ok: Bool; let checkpoint: SpyderCheckpointRecord?; let within_freshness_policy: Bool?; let result: ResultValue? }
    private let config: IdentityLightConfiguration, checkpoints: SpyderCheckpointKeychain, sources: [SpyderIdentityProofSource]
    private var busy = false
    public init(configuration: IdentityLightConfiguration) throws {
        try configuration.validate(); config = configuration; checkpoints = SpyderCheckpointKeychain(anchor: configuration.anchor); sources = try configuration.proof_origins.map { try SpyderIdentityProofSource(origin: $0) }
    }
    private static func verify(_ trusted: Data, _ proof: Data) throws -> Reply {
        guard trusted.count <= 128 * 1024, proof.count <= 48 * 1024 * 1024 else { throw IdentityError.invalid }
        var out = Data(count: 128 * 1024)
        let n = trusted.withUnsafeBytes { t in proof.withUnsafeBytes { p in out.withUnsafeMutableBytes { b in
            spyder_identitykit_verify_v1(t.bindMemory(to: UInt8.self).baseAddress, t.count, p.bindMemory(to: UInt8.self).baseAddress, p.count, b.bindMemory(to: UInt8.self).baseAddress, b.count)
        } } }
        guard n > 0, n <= out.count else { throw IdentityError.unverified }; out.count = n
        let r = try JSONDecoder().decode(Reply.self, from: out); guard r.ok, r.checkpoint != nil else { throw IdentityError.unverified }; return r
    }
    private func verify(checkpoint: SpyderCheckpointRecord?, evidence: [String], snapshot: String?, query: Query?) async throws -> Reply {
        try Task.checkCancellation()
        let now = Date().timeIntervalSince1970 * 1000
        guard now.isFinite, now >= 0, now < Double(UInt64.max - 60_000) else { throw IdentityError.invalid }
        let floor = max(config.minimum_height, checkpoint?.height ?? 0)
        let host = try JSONEncoder().encode(Trusted(anchor: config.anchor, validators: config.validators, local_checkpoint: checkpoint, now_ms: UInt64(now), max_age_ms: config.max_age_ms, max_future_ms: config.max_future_ms, min_height: floor, query: query))
        let proof = try JSONEncoder().encode(Proof(evidence: evidence, snapshot: snapshot))
        let r = try await Task.detached(priority: .userInitiated) { try Self.verify(host, proof) }.value
        try Task.checkCancellation(); guard let next = r.checkpoint else { throw IdentityError.unverified }
        if query != nil { guard r.within_freshness_policy == true, r.result?.height == next.height else { throw IdentityError.unverified }; try checkFresh(timestamp: next.timestamp_ms, maxAge: config.max_age_ms, maxFuture: config.max_future_ms, now: Date()) }
        return r // Commit only after the caller validates the exact expected height.
    }
    private func restoreOrBootstrap() async throws -> SpyderCheckpointRecord? {
        // An independently authenticated bundled checkpoint is a trust input, not a peer proof.
        // Never replace an existing checkpoint or recover from malformed/missing-after-use Keychain data.
        if let cp = try checkpoints.restore(floor: 0, requireExisting: false) {
            try SpyderCheckpointPolicy.validate(cp, anchor: config.anchor, floor: config.minimum_height)
            return cp
        }
        guard let bootstrap = config.bootstrap_checkpoint else {
            guard config.minimum_height == 0 else { throw SpyderCheckpointPolicy.Failure.missing }
            return nil
        }
        let reply = try await verify(checkpoint: bootstrap, evidence: [], snapshot: nil, query: nil)
        guard reply.checkpoint == bootstrap else { throw IdentityError.unverified }
        try checkpoints.persistVerified(bootstrap, floor: config.minimum_height, requireExisting: false)
        return bootstrap
    }
    /// Advance by a bounded amount, then return verified progress. Call again explicitly
    /// when more evidence is needed. No snapshot or checkpoint from a peer becomes trusted.
    public func synchronize(progress: @Sendable (IdentitySyncProgress) -> Void = { _ in }) async throws -> IdentitySyncProgress {
        let (_, state) = try await run(query: nil, progress: progress)
        return state
    }
    private func query(_ q: Query) async throws -> (ResultValue, SpyderCheckpointRecord) {
        let (result, state) = try await run(query: q, progress: { _ in })
        guard let result else { throw IdentitySyncFailure.needsSynchronization(state) }
        return result
    }
    private func run(query q: Query?, progress: @Sendable (IdentitySyncProgress) -> Void) async throws -> ((ResultValue, SpyderCheckpointRecord)?, IdentitySyncProgress) {
        guard !busy else { throw IdentitySyncFailure.busy }; busy = true; defer { busy = false }
        var engine = IdentitySyncEngine(limits: .standard)
        for source in sources {
            do {
                try Task.checkCancellation()
                let cp = try await restoreOrBootstrap()
                let snapshot = try await source.snapshot()
                let outcome = try await engine.advance(from: cp, to: snapshot.height, anchor: config.anchor,
                    fetch: { try await source.evidence($0) },
                    verify: { previous, batch in
                        let reply = try await self.verify(checkpoint: previous, evidence: batch, snapshot: nil, query: nil)
                        guard let checkpoint = reply.checkpoint else { throw IdentityError.unverified }
                        return checkpoint
                    },
                    commit: { previous, next in
                        try self.checkpoints.persistVerified(next, floor: max(self.config.minimum_height, next.height), requireExisting: previous != nil)
                    }, report: progress)
                guard outcome.progress.reachedAdvertisedHeight, let checkpoint = outcome.checkpoint else {
                    return (nil, outcome.progress)
                }
                // Explicit sync checks the certified headers only; it grants no device authorization.
                guard let q else { return (nil, outcome.progress) }
                let r = try await verify(checkpoint: checkpoint, evidence: [], snapshot: snapshot.snapshot, query: q)
                guard let v = r.result, let verified = r.checkpoint, verified == checkpoint, v.height == snapshot.height else { throw IdentityError.unverified }
                try checkpoints.persistVerified(verified, floor: verified.height, requireExisting: true)
                return ((v, verified), outcome.progress)
            } catch {
                try Task.checkCancellation()
                // Keychain failures and local rollback errors must not be masked as network errors.
                if error is SpyderCheckpointKeychain.Failure || error is SpyderCheckpointPolicy.Failure { throw error }
                if engine.requests >= engine.limits.requests || engine.bytes >= engine.limits.bytes { throw error }
            }
        }
        throw IdentitySyncFailure.noUsableSource
    }
    public func setup(identity: String, device: String, role: IdentityRole = .kelvin, controller: String? = nil, requestedName: String? = nil, allowRename: Bool = false) async throws -> VerifiedSetupState {
        _ = try IdentityWire.bytes(identity); _ = try IdentityWire.bytes(device); if let controller { _ = try IdentityWire.bytes(controller) }
        let name = try requestedName.map(IdentityWire.label)
        let (v, cp) = try await query(Query(kind: "account_setup", identity_id: identity, device_key: device, role: role, controller_key: controller, name: name, allow_rename: allowRename ? true : nil))
        guard v.kind == "account_setup", v.identity_id == identity, v.device_key == device, v.role == role, let stage = v.stage else { throw IdentityError.unverified }
        return VerifiedSetupState(identity_id: identity, device_key: device, role: role, height: v.height, stage: stage, active_name: v.active_name, name_available: v.name_available, payload: v.payload, network: try config.network, timestamp: cp.timestamp_ms, maxAge: config.max_age_ms, maxFuture: config.max_future_ms)
    }
    public func verifyDevice(identity: String, device: String, role: IdentityRole = .kelvin) async throws -> VerifiedDeviceState {
        _ = try IdentityWire.bytes(identity); _ = try IdentityWire.bytes(device)
        let (v, cp) = try await query(Query(kind: "device", identity_id: identity, device_key: device, role: role))
        guard v.kind == "device", v.identity_id == identity, v.device_key == device, v.role == role else { throw IdentityError.unverified }
        return VerifiedDeviceState(identity_id: identity, device_key: device, role: role, height: v.height, network: try config.network, timestamp: cp.timestamp_ms, maxAge: config.max_age_ms, maxFuture: config.max_future_ms)
    }
    public func resolveName(_ name: String) async throws -> VerifiedName? {
        let label = try IdentityWire.label(name); let (v, _) = try await query(Query(kind: "resolve_name", name: label))
        guard v.kind == "resolve_name", v.name == label + ".spyder" else { throw IdentityError.unverified }; guard let record = v.record else { return nil }; guard record.retired_at == nil else { throw IdentityError.unverified }; _ = try IdentityWire.bytes(record.identity_id)
        return VerifiedName(name: label + ".spyder", identityID: record.identity_id, height: v.height)
    }
    /// A successful submission is only a queued receipt. Synchronize again before authorizing login.
    public func submit(_ signed: SignedIdentityOperation) async throws -> String {
        struct Receipt: Decodable { let operation_id: String; let status: String; let fee_spd: UInt64 }
        guard let origin = config.identity_submit_origin, signed.payload.chain_id == config.anchor.chain_id, signed.payload.genesis_hash == config.anchor.genesis_hash else { throw IdentityError.wrongNetwork }
        let response = try await SpyderBoundedProofHTTP.submit(origin.appendingPathComponent("v1/identity/operations"), body: JSONEncoder().encode(signed))
        let receipt = try JSONDecoder().decode(Receipt.self, from: response); _ = try IdentityWire.bytes(receipt.operation_id)
        guard receipt.status == "queued_locally_not_finalized", receipt.fee_spd == 0 else { throw IdentityError.invalid }; return receipt.operation_id
    }
}
#endif
