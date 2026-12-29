"""Run the Swift request policy and encoding, then independently decode public CBOR."""
from io import BytesIO
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1] / 'Kelvin' / 'AutoFill'


def read_cbor(stream):
    """Only the canonical subset used by these WebAuthn fixtures."""
    major, argument = divmod(stream.read(1)[0], 32)
    if argument == 24:
        argument = stream.read(1)[0]
        if argument < 24:
            raise ValueError("non-minimal length")
    elif argument > 24:
        raise ValueError("unexpected size or indefinite length")
    if major == 0:
        return argument
    if major == 1:
        return -1 - argument
    if major in (2, 3):
        payload = stream.read(argument)
        if len(payload) != argument:
            raise ValueError("truncated payload")
        return payload if major == 2 else payload.decode('utf-8')
    if major == 5:
        output = {}
        for _ in range(argument):
            key = read_cbor(stream)
            if key in output:
                raise ValueError("duplicate key")
            output[key] = read_cbor(stream)
        return output
    raise ValueError("unexpected CBOR type")


class PasskeyRegistration(unittest.TestCase):
    def test_request_and_wire_format(self):
        source = (ROOT / "Passkey.swift").read_text()
        policy = source[source.index("enum KelvinPasskeyError"):source.index("// MARK: - AuthenticationServices")]
        logins = (ROOT / "DeviceLogins.swift").read_text()
        row = logins[logins.index("enum LoginFailure:"):logins.index("    static func service(")]
        archive = logins[logins.index("struct LoginArchive:"):logins.index("enum PasswordChange:")]
        fixtures = 'import Foundation\n' + row + '}\n' + archive
        # Compile the production request, encoder and storage models together.
        # Only public fixtures reach the CBOR reader. CryptoKit runs in PasskeyChecks.
        checks = r"""
extension KelvinPasskeyRegistration {
    static func runSynthetic() throws {
        func row(id: UUID = UUID(), user: String = "sample", hosts: [String] = ["site.example"],
                 password: String? = nil, key: Data? = Data([1]), credentialID: Data? = Data(repeating: 1, count: 32),
                 handle: Data? = Data([8]), deviceBound: Bool? = false) -> DeviceLogin {
            DeviceLogin(id: id, user: user, hosts: hosts, title: "site.example", password: password,
                        key: key, credentialID: credentialID, handle: handle, deviceBound: deviceBound)
        }
        func request(rp: String = "site.example", user: String = "sample",
                     handle: Data = Data([8]), hashCount: Int = 32, es256: Bool = true,
                     exclusions: [Data] = []) throws -> Self {
            try Self(rp: rp, user: user, handle: handle, hash: Data(repeating: 1, count: hashCount),
                     allowsES256: es256, excludedIDs: exclusions)
        }
        do { _ = try request(es256: false); fatalError() }
        catch KelvinPasskeyError.unsupportedAlgorithm {}
        for size in [0, 1, 31, 33] { precondition((try? request(hashCount: size)) == nil) }
        for size in [0, 65] { precondition((try? request(handle: Data(repeating: 0, count: size))) == nil) }
        _ = try request(handle: Data(repeating: 0, count: 64))
        _ = try request(rp: "xn--e1afmkfd.xn--p1ai", user: "Имя 🧑‍💻")
        for name in ["", " ", "A\nB", "A\u{202e}B", "A\u{0000}", String(repeating: "u", count: 1025)] {
            precondition((try? request(user: name)) == nil)
        }
        for bad in ["", ".", "site..example", "-a.example", "a-.example", "site.example.",
                    "site.example/path", "Site.example", "user@site.example", "198.51.100.10", "0xc633640a",
                    "site.example:443", "[::1]", "site.example?x", "site.example#s",
                    "trick%2esite.example", String(repeating: "a", count: 64) + ".example"] {
            precondition((try? request(rp: bad)) == nil)
        }
        let id = Data(repeating: 1, count: 32)
        let secondID = Data(repeating: 2, count: 32)
        let otherSite = row(hosts: ["other.site.example"])
        let anotherUser = row(credentialID: secondID, handle: Data([9]))
        let prior = row(user: "renamed")
        let registration = try request()
        let archive = LoginArchive(entries: [otherSite, anotherUser])
        try registration.check(in: archive)
        do { try registration.check(in: .init(entries: [prior])); fatalError() }
        catch KelvinPasskeyError.existingAccount {}
        let skipping = try request(exclusions: [id, secondID, secondID])
        try skipping.check(in: .init(entries: [otherSite]))
        do { try skipping.check(in: .init(entries: [row(credentialID: Data([3])), anotherUser])); fatalError() }
        catch KelvinPasskeyError.excluded {}
        precondition((try? registration.requireFresh(id, in: archive)) == nil)
        precondition((try? skipping.requireFresh(id, in: .init())) == nil)
        precondition((try? registration.requireFresh(id, in: .init(entries: [row(id: registration.pendingID)]))) == nil)
        try registration.requireFresh(id, in: .init())

        let entry = row(id: registration.pendingID)
        let proof = try KelvinPasskeyProof(verified: entry)
        try registration.requireCandidate(entry, proof: proof)
        precondition((try? request().requireCandidate(entry, proof: proof)) == nil)
        var changed = entry
        changed.key = Data([2])
        precondition(!proof.authorizes(changed))
        changed = entry
        changed.handle = Data([9])
        precondition((try? registration.requireCandidate(changed, proof: KelvinPasskeyProof(verified: changed))) == nil)
        for invalid in [row(password: "sample"), row(key: nil), row(handle: Data()),
                        row(credentialID: Data()), row(deviceBound: true), row(user: "a\nb"),
                        row(hosts: ["site.example", "other.example"])] {
            precondition((try? KelvinPasskeyProof(verified: invalid)) == nil)
        }

        let rpHash = Data(repeating: 7, count: 32)
        let publicKey = Data([4]) + Data(0..<64)
        for bad in [Data(), publicKey.dropLast(), Data(repeating: 0, count: 65)] {
            precondition((try? KelvinPasskeyEncoding.attestation(rpHash: rpHash, id: id, publicKey: bad)) == nil)
        }
        precondition((try? KelvinPasskeyEncoding.attestation(rpHash: rpHash, id: Data(), publicKey: publicKey)) == nil)
        precondition((try? KelvinPasskeyEncoding.authenticatorData(rpHash: Data(), attested: true)) == nil)
        let assertion = try KelvinPasskeyEncoding.authenticatorData(rpHash: rpHash, attested: false)
        let attestation = try KelvinPasskeyEncoding.attestation(rpHash: rpHash, id: id, publicKey: publicKey)
        FileHandle.standardOutput.write(assertion + attestation)
    }
}

@main struct SyntheticPasskeys {
    static func main() throws { try KelvinPasskeyRegistration.runSynthetic() }
}
"""
        with tempfile.TemporaryDirectory() as temp:
            swift = Path(temp) / 'Synthetic.swift'
            exe = Path(temp) / 'checks'
            swift.write_text(fixtures + policy + checks)
            subprocess.run(['swiftc', '-swift-version', '6', '-warnings-as-errors', '-parse-as-library',
                            str(swift), '-o', str(exe)], check=True, timeout=90)
            binary = subprocess.check_output([str(exe)], timeout=20)
        stream = BytesIO(binary)
        self.assertEqual(stream.read(37), bytes([7]) * 32 + bytes([0x1d]) + bytes(4))
        obj = read_cbor(stream)
        self.assertEqual(stream.read(), b'')
        self.assertEqual(list(obj), ['fmt', 'attStmt', 'authData'])
        self.assertEqual((obj['fmt'], obj['attStmt']), ('none', {}))
        auth = BytesIO(obj['authData'])
        self.assertEqual(auth.read(37), bytes([7]) * 32 + bytes([0x5d]) + bytes(4))
        self.assertEqual(auth.read(16), bytes(16))
        self.assertEqual(int.from_bytes(auth.read(2), 'big'), 32)
        self.assertEqual(auth.read(32), bytes([1]) * 32)
        key = read_cbor(auth)
        self.assertEqual(list(key), [1, 3, -1, -2, -3])
        self.assertEqual(key, {1: 2, 3: -7, -1: 1, -2: bytes(range(32)), -3: bytes(range(32, 64))})
        self.assertEqual(auth.read(), b'')


if __name__ == '__main__':
    unittest.main()
