import AuthenticationServices
import CryptoKit
import Foundation

// macOS 26 SDK. Network transport, the system provider UI and Face ID are out of scope.
// All keys are ephemeral. No system keychain, AutoFill index or account is touched.
@main struct PasskeyChecks {
    private static func roundTrip(_ entry: DeviceLogin, owner: String) throws -> DeviceLogin {
        let key = SymmetricKey(size: .bits256)
        let envelope = try KelvinKeyEnvelope(entry)
        let sealed = try envelope.seal(using: key, scope: owner)
        let restored = try KelvinKeyEnvelope.open(sealed, using: key, scope: owner, id: entry.id)
        precondition(restored == entry && restored.backupOwner == owner)
        precondition(restored.user.utf8.elementsEqual(entry.user.utf8))

        // Neither a different Kelvin account nor a different iCloud account
        // may use the same ciphertext, even with the correct wrapping key.
        let differentKelvin = DeviceLogins.scope("c") + "." + DeviceLogins.scope("b")
        let differentCloud = DeviceLogins.scope("a") + "." + DeviceLogins.scope("c")
        for scope in [differentKelvin, differentCloud] {
            precondition((try? KelvinKeyEnvelope.open(sealed, using: key, scope: scope, id: entry.id)) == nil)
        }
        let wrongKey = SymmetricKey(size: .bits256)
        precondition((try? KelvinKeyEnvelope.open(sealed, using: wrongKey, scope: owner, id: entry.id)) == nil)
        precondition((try? KelvinKeyEnvelope.open(sealed, using: key, scope: owner, id: UUID())) == nil)

        // Combined AES-GCM layout. Alter nonce, ciphertext and tag independently.
        precondition(sealed.count > 28)
        for offset in [0, 12, sealed.count - 1] {
            var changed = sealed
            changed[changed.startIndex + offset] ^= 0x01
            precondition((try? KelvinKeyEnvelope.open(changed, using: key, scope: owner, id: entry.id)) == nil)
        }
        for invalid in [Data(), Data(sealed.dropLast()), Data(repeating: 0, count: 32_769)] {
            precondition((try? KelvinKeyEnvelope.open(invalid, using: key, scope: owner, id: entry.id)) == nil)
        }
        var invalid = entry
        invalid.password = "synthetic"
        precondition((try? KelvinKeyEnvelope(invalid)) == nil)
        invalid = entry
        invalid.key = Data([0x00])
        precondition((try? KelvinKeyEnvelope(invalid)) == nil)
        invalid = entry
        invalid.backupID = UUID()
        precondition((try? KelvinKeyEnvelope(invalid)) == nil)
        return restored
    }

    @MainActor static func main() throws {
        let rp = "site.example"
        let handle = Data([0x00, 0xff, 0x7f])
        let identity = ASPasskeyCredentialIdentity(relyingPartyIdentifier: rp, userName: "Sample",
                                                  credentialID: Data(), userHandle: handle, recordIdentifier: nil)
        let hash = Data(SHA256.hash(data: Data("Synthetic registration".utf8)))
        let request = ASPasskeyCredentialRequest(credentialIdentity: identity, clientDataHash: hash,
            userVerificationPreference: .required, supportedAlgorithms: [ASCOSEAlgorithmIdentifier.ES256])
        let registration = try KelvinPasskeyRegistration(request: request)
        var entry = try registration.make(in: LoginArchive())
        precondition((try? KelvinKeyEnvelope(entry)) == nil)
        let owner = DeviceLogins.scope("a") + "." + DeviceLogins.scope("b")
        precondition(owner.utf8.count == 129)
        entry.backupID = entry.id
        entry.backupOwner = owner
        precondition(entry.isValid && entry.deviceBound == false && entry.password == nil)
        precondition(entry.user == identity.userName && entry.handle == handle && entry.hosts == [rp])
        guard let id = entry.credentialID, let originalKey = entry.key else { throw LoginFailure.denied }
        precondition(id.count == 32)
        let other = try KelvinPasskeyRegistration(request: request)
        let second = try other.make(in: LoginArchive())
        precondition(entry.id != second.id && id != second.credentialID && originalKey != second.key)

        // A synthetic recovery round trip supplies the external verification boundary.
        var archive = LoginArchive()
        precondition(archive.insert(entry))
        do {
            _ = try other.make(in: archive)
            preconditionFailure("Duplicate discoverable credential accepted")
        } catch KelvinPasskeyError.existingAccount {}
        let bytes = try JSONEncoder().encode(archive)
        let restored = try JSONDecoder().decode(LoginArchive.self, from: bytes)
        guard let copy = restored.entries.first else { throw LoginFailure.denied }
        let recovered = try roundTrip(copy, owner: owner)
        let proof = try KelvinPasskeyProof(verified: recovered)
        precondition((try? other.finish(entry, proof: proof)) == nil)
        precondition((try? registration.finish(second, proof: proof)) == nil)
        precondition((try? second.assertion(hash: hash, proof: proof)) == nil)
        var altered = copy
        altered.key = second.key
        precondition((try? altered.assertion(hash: hash, proof: proof)) == nil)
        altered = copy
        altered.deviceBound = true
        precondition((try? KelvinPasskeyProof(verified: altered)) == nil)

        let registrationReply = try registration.finish(entry, proof: proof)
        precondition(registrationReply.credentialID == id && registrationReply.relyingParty == rp)
        precondition(registrationReply.clientDataHash == hash)
        let rpHash = Data(SHA256.hash(data: Data(rp.utf8)))
        // Independent CBOR decoding is exercised on every platform by the Python test.
        let object = registrationReply.attestationObject
        precondition(object.count == 194)
        let auth = Data(object.suffix(164))
        precondition(auth.prefix(32) == rpHash && auth[32] == 0x5d)
        precondition(auth[33..<53] == Data(repeating: 0, count: 20))
        precondition(auth[53..<55] == Data([0, 32]) && auth[55..<87] == id)
        let x963 = Data([4]) + auth[97..<129] + auth[132..<164]
        let publicKey = try P256.Signing.PublicKey(x963Representation: x963)
        let signer = try P256.Signing.PrivateKey(derRepresentation: originalKey)
        precondition(publicKey.x963Representation == signer.publicKey.x963Representation)

        let next = Data(SHA256.hash(data: Data("Synthetic sign-in".utf8)))
        let assertion = try recovered.assertion(hash: next, proof: proof)
        precondition(assertion.relyingParty == rp && assertion.clientDataHash == next)
        precondition(assertion.userHandle == handle && assertion.credentialID == id)
        precondition(assertion.authenticatorData == rpHash + Data([0x1d, 0, 0, 0, 0]))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: assertion.signature)
        precondition(publicKey.isValidSignature(signature, for: assertion.authenticatorData + next))
        precondition(!publicKey.isValidSignature(signature, for: assertion.authenticatorData + hash))
        precondition((try? copy.assertion(hash: Data(), proof: proof)) == nil)
        print("Synthetic WebAuthn registration, encrypted recovery and assertion checks passed")
    }
}
