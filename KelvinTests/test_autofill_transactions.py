"""Swift 6, real Foundation and file locks, synthetic bytes only.

This does not substitute for the Keychain, CloudKit or protected-data tests on iOS.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / "Kelvin/AutoFill/DeviceLogins.swift").read_text()


def portable_source():
    imports = """
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
"""
    row = SOURCE[SOURCE.index("enum LoginFailure:"):SOURCE.index("    static func service(")] + "}\n"
    archive = SOURCE[SOURCE.index("struct LoginArchive:"):SOURCE.index("enum DeviceLogins {")]
    lease = SOURCE[SOURCE.index("    static func owner("):SOURCE.index("    private static var grantQuery:")]
    return imports + row + archive + "\nenum Lease {\n" + lease + "\n}\n" + CHECKS


CHECKS = r'''
@main
struct AutoFillTransactionChecks {
    static func expect(_ expected: LoginFailure, _ action: () throws -> Void) throws {
        do { try action(); fatalError("A rejected operation unexpectedly succeeded") }
        catch let error as LoginFailure { precondition(expected == error) }
    }
    static func matches(_ expected: Data?, at path: URL) throws {
        let actual = try LoginDisk.read(path)
        precondition(actual == expected)
        let contents = try FileManager.default.contentsOfDirectory(atPath: path.deletingLastPathComponent().path)
        precondition(!contents.contains { $0.hasPrefix(".saving-") })
    }
    static func checkDisk(in directory: URL) async throws {
        let file = directory.appendingPathComponent("snapshot")
        let first = Data([1,2,3]), second = Data([4,5,6])
        try matches(nil, at: file)
        try LoginDisk.install(first, at: file, expected: nil, authorize: {}, prepare: { staged in
            let data = try Data(contentsOf: staged)
            precondition(data == first && staged != file)
        })
        try matches(first, at: file)
        try expect(.changed) {
            try LoginDisk.install(second, at: file, expected: nil, authorize: { fatalError() }, prepare: { _ in })
        }
        try expect(.changed) {
            try LoginDisk.install(second, at: file, expected: second, authorize: { fatalError() }, prepare: { _ in })
        }
        try expect(.denied) {
            try LoginDisk.install(second, at: file, expected: first, authorize: { throw LoginFailure.denied }, prepare: { _ in })
        }
        try expect(.unavailable) {
            try LoginDisk.install(second, at: file, expected: first, authorize: { fatalError() },
                                  prepare: { _ in throw LoginFailure.unavailable })
        }
        try expect(.unavailable) {
            try LoginDisk.install(second, at: file, expected: first, authorize: {}, prepare: { staged in
                try FileManager.default.removeItem(at: staged)
            })
        }
        try matches(first, at: file)
        let cancelled = Task.detached {
            try LoginDisk.install(second, at: file, expected: first, authorize: {
                withUnsafeCurrentTask { $0?.cancel() }
            }, prepare: { _ in })
        }
        do { try await cancelled.value; fatalError("Cancellation allowed a commit") }
        catch is CancellationError {}
        try matches(first, at: file)

        // Two independent files opened on the same lock URL must exclude each other.
        let lockFile = directory.appendingPathComponent("test.lock")
        let lock = try LoginFileLock(at: lockFile)
        try withExtendedLifetime(lock) {
            try expect(.changed) { _ = try LoginFileLock(at: lockFile, nonblocking: true) }
        }
        let symlink = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)
        try expect(.unavailable) { _ = try LoginFileLock(at: symlink, nonblocking: true) }

        // Race independent tasks. Exactly one may install a successor to 'first'.
        let winners = try await withThrowingTaskGroup(of: Data?.self, returning: [Data].self) { group in
            for marker in UInt8(10)..<UInt8(34) {
                group.addTask {
                    let value = Data(repeating: marker, count: 8192)
                    do {
                        try LoginDisk.install(value, at: file, expected: first, authorize: {}, prepare: { _ in })
                        return value
                    } catch LoginFailure.changed { return nil }
                }
            }
            var successes: [Data] = []
            for try await winner in group { if let winner { successes.append(winner) } }
            return successes
        }
        precondition(winners.count == 1)
        try matches(winners.first, at: file)
        try FileManager.default.removeItem(at: file)
        try expect(.changed) {
            try LoginDisk.install(first, at: file, expected: winners.first, authorize: {}, prepare: { _ in })
        }
        try matches(nil, at: file)
    }

    static func checkArchive() throws {
        // No new optional flags or sourceToken existed in the previous schema.
        let fixture = #"""
        {"revision":"00000000-0000-0000-0000-000000000101","entries":[
            {"id":"00000000-0000-0000-0000-000000000102","user":"demo",
             "hosts":["a.test","b.test"],"title":"Example","password":"synthetic"},
            {"id":"00000000-0000-0000-0000-000000000103","user":"demo","hosts":["a.test"],
             "title":"Example","key":"AQI=","credentialID":"AwQ=","handle":"BQY="}
        ]}
        """#
        var old = try JSONDecoder().decode(LoginArchive.self, from: Data(fixture.utf8))
        precondition(old.sourceToken == nil && old.entries.count == 2)
        precondition(old.entries.allSatisfy { $0.isValid && $0.deviceBound == nil && $0.backupID == nil })
        old.sourceToken = Data([9,8,7])
        let data = try JSONEncoder().encode(old)
        let restored = try JSONDecoder().decode(LoginArchive.self, from: data)
        precondition(restored.entries == old.entries && restored.revision == old.revision && restored.sourceToken == nil)
        try old.validate()
        var duplicate = old
        duplicate.entries.append(old.entries[0])
        try expect(.changed) { try duplicate.validate(previous: old) }
        var legacy = old
        legacy.entries.append(DeviceLogin(user: "old", hosts: ["invalid_legacy.test"], title: "Legacy", password: "old"))
        try legacy.validate(previous: legacy)
        try expect(.denied) { try legacy.validate(previous: old) }
        var altered = legacy
        altered.entries[2].password = "new"
        try expect(.denied) { try altered.validate(previous: legacy) }

        var cloud = old.entries[1]
        cloud.backupID = cloud.id
        precondition(!cloud.isValid)
        cloud.deviceBound = false
        precondition(!cloud.isValid)
        cloud.backupOwner = String(repeating: "a", count: 64) + "." + String(repeating: "b", count: 64)
        precondition(cloud.isValid)
        cloud.backupID = UUID()
        precondition(!cloud.isValid)
        let valid = String(repeating: "a", count: 64)
        let lease = Data((valid + UUID().uuidString).utf8)
        for flag in [UInt8(0), UInt8(1)] {
            let scope = try Lease.owner(lease + Data([flag]))
            precondition(scope == valid)
        }
        for invalid in [lease, lease + Data([2]), Data(repeating: 0, count: 101), Data()] {
            try expect(.denied) { _ = try Lease.owner(invalid) }
        }

        func password(_ sites: [String], _ value: String, name: String = "demo") -> DeviceLogin {
            DeviceLogin(user: name, hosts: sites, title: "Example", password: value)
        }
        func plan(_ row: DeviceLogin, _ archive: LoginArchive, _ expected: PasswordChange) throws {
            let actual = try PasswordChange.plan(row, in: archive)
            precondition(actual == expected)
        }
        let incoming = password(["a.test"], "new")
        let original = old.entries[0]
        try plan(password(["a.test"], "synthetic"), old, .unchanged(original.id))
        try plan(incoming, old, .update(original.id))
        try plan(password(["sub.a.test"], "new"), old, .insert)
        try plan(password(["a.test"], "new", name: "Demo"), old, .insert)
        try plan(password(["a.test"], "new", name: ""), old, .insert)
        for bad in [password(["a.test", "b.test"], "new"), password([], "new"), password(["bad/"], "new"),
                    password(["a.test"], ""), password(["a.test"], String(repeating: "x", count: 8193)),
                    password(["a.test"], "ok", name: "a\nb"), old.entries[1]] {
            try expect(.denied) { _ = try PasswordChange.plan(bad, in: old) }
        }
        var split = old
        try PasswordChange.update(original.id).apply(incoming, to: &split)
        precondition(split.entries.count == 3 && split.entries[0].id == original.id)
        precondition(split.entries[0].hosts == ["b.test"] && split.entries[0].password == original.password)
        precondition(split.entries[1] == old.entries[1] && split.entries[2] == incoming)
        try plan(incoming, split, .unchanged(incoming.id))
        let edited = password(["a.test"], "newer")
        try PasswordChange.update(incoming.id).apply(edited, to: &split)
        precondition(split.entries.count == 3 && split.entries[2].id == incoming.id && split.entries[2].password == edited.password)
        try expect(.changed) { try PasswordChange.update(original.id).apply(incoming, to: &split) }
        var collision = incoming
        collision.id = original.id
        var destination = old
        try expect(.changed) { try PasswordChange.update(original.id).apply(collision, to: &destination) }
        precondition(destination.entries == old.entries)
        var ambiguous = old
        ambiguous.entries.append(edited)
        let before = ambiguous.entries
        try plan(incoming, ambiguous, .ambiguous)
        try expect(.changed) { try PasswordChange.ambiguous.apply(incoming, to: &ambiguous) }
        try expect(.changed) { try PasswordChange.insert.apply(incoming, to: &ambiguous) }
        precondition(ambiguous.entries == before)
        let empty = password(["a.test"], "old", name: "")
        try plan(password(["a.test"], "other", name: ""), LoginArchive(entries: [empty]), .ambiguous)
        let composed = password(["a.test"], "é", name: "é")
        let unicode = LoginArchive(entries: [composed])
        try plan(password(["a.test"], "é", name: "é"), unicode, .unchanged(composed.id))
        try plan(password(["a.test"], "é", name: "e\u{301}"), unicode, .insert)
        try plan(password(["a.test"], "e\u{301}", name: "é"), unicode, .update(composed.id))

        precondition(DeviceLogin.domain("LOgin.TesT") == "login.test")
        for bad in ["", ".test", "a.test.", "-x.test", "a-.test", "a..test", "a.test:443", "a_test", "*.test",
                    "a.test/", "a.test%00", String(repeating: "x", count: 64) + ".test"] {
            precondition(DeviceLogin.domain(bad) == nil)
        }
        for url in ["https://a.test:77/a", "http://a.test", "https://x:a@a.test", "https://bad.test@a.test"] {
            precondition(URL(string: url).flatMap(DeviceLogin.host) == nil)
        }
        precondition(URL(string: "https://A.test:443/path?next=b.test").flatMap(DeviceLogin.host) == "a.test")
    }

    static func checkDrafts() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let generated = DeviceLogin(user: "", hosts: ["origin.test"], title: "Demo", password: "é")
        let submitted = DeviceLogin(user: "demo", hosts: ["origin.test"], title: "Demo", password: "é")
        let elsewhere = DeviceLogin(user: "", hosts: ["sub.origin.test"], title: "Demo", password: "é")
        let multiple = DeviceLogin(user: "", hosts: ["origin.test", "other.test"], title: "Demo", password: "é")
        let passkey = DeviceLogin(user: "demo", hosts: ["origin.test"], title: "Demo", key: Data([1]),
                                  credentialID: Data([2]), handle: Data([3]))
        let ticket = Data(repeating: 1, count: 32)
        let wrong = Data(repeating: 2, count: 32)
        var archive = LoginArchive()
        for invalid in [Data(), Data(repeating: 1, count: 31), Data(repeating: 1, count: 33)] {
            try expect(.denied) { try archive.stage(generated, ticket: invalid, now: now) }
        }
        for invalid in [multiple, passkey] {
            try expect(.denied) { try archive.stage(invalid, ticket: ticket, now: now) }
        }
        try archive.stage(generated, ticket: ticket, now: now)
        precondition(archive.entries.isEmpty)
        let bytes = try JSONEncoder().encode(archive)
        var decoded = try JSONDecoder().decode(LoginArchive.self, from: bytes)
        precondition(decoded.entries.isEmpty && !decoded.needsDraftCleanup)
        var elapsed = decoded
        elapsed.expireDrafts(now: now.addingTimeInterval(900))
        precondition(elapsed.needsDraftCleanup)
        let refreshed = try JSONDecoder().decode(LoginArchive.self, from: JSONEncoder().encode(elapsed))
        precondition(!refreshed.needsDraftCleanup)
        precondition(!decoded.finishDraft(elsewhere, ticket: ticket, now: now))
        precondition(!decoded.finishDraft(submitted, ticket: wrong, now: now))
        precondition(!decoded.finishDraft(passkey, ticket: ticket, now: now))
        precondition(!decoded.finishDraft(multiple, ticket: ticket, now: now))
        precondition(!decoded.needsDraftCleanup)
        precondition(decoded.finishDraft(submitted, ticket: ticket, now: now.addingTimeInterval(899)))
        precondition(decoded.needsDraftCleanup)
        precondition(!decoded.finishDraft(submitted, ticket: ticket, now: now.addingTimeInterval(899)))
        for interval in [-1.0, 900, 901] {
            var expired = archive
            precondition(!expired.finishDraft(submitted, ticket: ticket, now: now.addingTimeInterval(interval)))
            precondition(!expired.finishDraft(submitted, ticket: ticket, now: now))
        }
        var changed = submitted
        changed.password = "e\u{301}"
        var changedDraft = archive
        precondition(!changedDraft.finishDraft(changed, ticket: ticket, now: now))
        precondition(!changedDraft.finishDraft(submitted, ticket: ticket, now: now))
        var updated = archive
        try updated.stage(changed, ticket: ticket, now: now)
        try updated.stage(elsewhere, ticket: ticket, now: now)
        precondition(updated.finishDraft(changed, ticket: ticket, now: now))
        precondition(!updated.finishDraft(submitted, ticket: ticket, now: now))
        precondition(updated.finishDraft(elsewhere, ticket: ticket, now: now))
        var bounded = LoginArchive()
        let tickets = (0..<10).map { Data(repeating: UInt8($0), count: 32) }
        for id in tickets { try bounded.stage(generated, ticket: id, now: now) }
        for (position, id) in tickets.enumerated() {
            precondition(bounded.finishDraft(submitted, ticket: id, now: now) == (position >= 2))
        }
        precondition(bounded.entries.isEmpty)
    }

    static func main() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let args = CommandLine.arguments
        if args.count > 1 {
            let marker = UInt8(args[1])!
            do {
                try LoginDisk.install(Data(repeating: marker, count: 8192),
                                      at: directory.appendingPathComponent("cross-process"),
                                      expected: Data([1]), authorize: {}, prepare: { _ in })
            } catch LoginFailure.changed { exit(22) }
            return
        }
        try await checkDisk(in: directory)
        try checkArchive()
        try checkDrafts()
    }
}
'''


class AutoFillTransactionTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_production_lock_install_and_password_plan(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            source = directory / "Transactions.swift"
            program = directory / "transactions"
            source.write_text(portable_source())
            subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-warnings-as-errors",
                            str(source), "-o", str(program)], check=True, timeout=120)
            subprocess.run([str(program)], cwd=tmp, timeout=45, check=True)
            # Separate address spaces exercise the app/extension lock path.
            target = directory / "cross-process"
            target.write_bytes(bytes([1]))
            processes = [(marker, subprocess.Popen([str(program), str(marker)], cwd=tmp))
                         for marker in range(50, 58)]
            try:
                results = [(marker, p.wait(timeout=20)) for marker, p in processes]
            finally:
                for _, p in processes:
                    if p.poll() is None:
                        p.kill()
                    p.wait(timeout=10)
            self.assertTrue(all(status in (0, 22) for _, status in results))
            winners = [marker for marker, status in results if status == 0]
            self.assertEqual(len(winners), 1)
            self.assertEqual(target.read_bytes(), bytes(winners) * 8192)
            self.assertFalse(list(directory.glob(".saving-*")))


if __name__ == "__main__":
    unittest.main()
