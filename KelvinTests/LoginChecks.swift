import Foundation
import AuthenticationServices
import CryptoKit

@main struct LoginChecks {
    static func main() throws {
        precondition(DeviceLogin.domain("EXAMPLE.COM") == "example.com")
        for bad in ["example.com:8443","example.com/path","example.com@other.test","example.com.",""] {
            precondition(DeviceLogin.domain(bad) == nil)
        }
        precondition(DeviceLogin.host(URL(string:"http://example.com")!) == nil)
        let entry = DeviceLogin(user:"demo",hosts:["example.com"],title:"Site",password:"fixture")
        var archive = LoginArchive()
        precondition(archive.insert(entry))
        precondition(!archive.insert(entry))
        var other = entry
        other.id = UUID()
        other.password = "another fixture"
        precondition(archive.insert(other))
        for (host,expected) in [("example.com",true),("otherexample.com",false),("example.com.evil.test",false)] {
            let id = ASPasswordCredentialIdentity(serviceIdentifier: .init(identifier:host,type:.domain),
                user:"demo",recordIdentifier:entry.id.uuidString)
            precondition(entry.matches(id) == expected)
        }
        let signer = P256.Signing.PrivateKey()
        let pass = DeviceLogin(user:"demo",hosts:["example.com"],title:"Passkey",key:signer.derRepresentation,
                               credentialID:Data([1,2]),handle:Data([3,4]))
        let identity = pass.identities.first as! ASPasskeyCredentialIdentity
        precondition(pass.matches(identity))
        let renamed = DeviceLogin(id: pass.id, user: "different", hosts: pass.hosts,
                                  title: pass.title, key: pass.key,
                                  credentialID: pass.credentialID, handle: pass.handle)
        precondition(!renamed.matches(identity))
        var unsupported = pass
        unsupported.deviceBound = true
        precondition(unsupported.identities.isEmpty && !unsupported.matches(identity))
        let hash = Data(repeating: 7,count:32)
        let proof = try KelvinPasskeyProof(verified: pass)
        let reply = try pass.assertion(hash:hash, proof:proof)
        let sig = try P256.Signing.ECDSASignature(derRepresentation:reply.signature)
        precondition(signer.publicKey.isValidSignature(sig,for:reply.authenticatorData + hash))
        precondition(reply.authenticatorData.prefix(32) == Data(SHA256.hash(data:Data("example.com".utf8))))
        precondition(reply.authenticatorData.count == 37)
        precondition((try? pass.assertion(hash:Data(),proof:proof)) == nil)
        let roundTrip = try JSONDecoder().decode(LoginArchive.self,from:JSONEncoder().encode(archive))
        precondition(roundTrip.entries == archive.entries)
        print("Synthetic credential checks passed")
    }
}
