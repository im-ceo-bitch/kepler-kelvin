"""Offline workload on extracted shipping Swift policies. No Keychain, account or OS calls."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def policies(root):
    storage = (root / "Kelvin/AutoFill/DeviceLogins.swift").read_text()
    logins = (root / "Kelvin/App/KelvinLogins.swift").read_text()
    # Strip framework-only entry points. Keep the archive, validation, sorting
    # and the actual summary index identical to the version under test.
    source = "import Foundation\n" + storage[storage.index("enum LoginFailure:"):storage.index("    static func service(")]
    source += "}\n" + storage[storage.index("struct LoginArchive:"):storage.index("// A save event")]
    source += logins[logins.index("// MARK: - Login management policies"):logins.index("    mutating func merge(")]
    source += "}\n" + logins[logins.index("/// An immutable projection"):logins.index("// MARK: - Session and navigation")]
    return source


WORK = r'''
@main struct Bench {
    static func main() throws {
        var archive = LoginArchive()
        for i in 0..<5000 {
            let suffix = String(format: "%012d", i)
            let id = UUID(uuidString: "00000000-0000-4000-8000-" + suffix)!
            let hosts = i % 7 == 0 ? [] : ["account\(i % 500).example.test"]
            let row = DeviceLogin(id: id, user: "user\(i)", hosts: hosts, title: "Account \(i)", password: "synthetic")
            archive.entries.append(row)
        }
        let offsets = (0..<1000).map { ($0 * 7919) % 5000 }
        let ids = offsets.map { archive.entries[$0].id }
        var samples = [[Int]]()
        for _ in 0..<8 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let index = try LoginSearchIndex(archive)
            let t1 = DispatchTime.now().uptimeNanoseconds
            var result = 0
            for id in ids {
                let position = __POSITION__
                result += position ?? -1
            }
            let t2 = DispatchTime.now().uptimeNanoseconds
            precondition(result == offsets.reduce(0, +) && index.rows.count == 5000)
            samples.append([Int(t1 - t0), Int(t2 - t1)])
        }
        func median(_ column: Int) -> Double {
            Double(samples.dropFirst().map { $0[column] }.sorted()[3]) / 1e6
        }
        print("{\"build_ms\":\(median(0)),\"lookup_ms\":\(median(1)),\"samples\":7,\"rows\":5000,\"accesses\":1000}")
    }
}
'''


def run(root):
    swift = policies(root)
    indexed = "func position(_ id: UUID, in archive: LoginArchive)" in swift
    if indexed:
        lookup = "index.position(id, in: archive)"
    else:
        if "archive.entries.first(where: { $0.id == id })" not in (root / "Kelvin/App/KelvinLogins.swift").read_text():
            raise ValueError("Unknown baseline lookup")
        lookup = "archive.entries.firstIndex(where: { $0.id == id })"
    swift += WORK.replace("__POSITION__", lookup)
    with tempfile.TemporaryDirectory() as folder:
        main = Path(folder) / "Bench.swift"
        exe = Path(folder) / "bench"
        main.write_text(swift)
        subprocess.run(["swiftc", "-O", "-swift-version", "5", "-parse-as-library", str(main), "-o", str(exe)], check=True)
        output = json.loads(subprocess.check_output([str(exe)], text=True))
        output["indexed"] = indexed
        return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=ROOT)
    print(json.dumps(run(parser.parse_args().root), sort_keys=True))
