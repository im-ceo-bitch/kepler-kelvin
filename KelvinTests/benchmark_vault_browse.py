#!/usr/bin/env python3
"""Synthetic Swift comparison of repeated vs indexed type sorting.

Builds the actual Foundation-only snapshot and query helpers without SwiftUI.
The comparator fixture models the unpinned type sort, including the UUID tie
break. It does not benchmark iOS frames, scrolling, Keychain, or rendering.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Kelvin" / "App"


def extract(file, start, stop):
    source = (APP / file).read_text()
    return source[source.index(start):source.index(stop, source.index(start))]


HARNESS = r"""
@main struct VaultBrowseChecks {
    static func elapsed<T>(_ operation: () throws -> T) rethrows -> (T, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try operation()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    static func main() throws {
        let workspace = UUID()
        let key = KelvinVaultBrowseKey(workspace: workspace, epoch: UUID(), itemsRevision: 1,
                                      documentsRevision: 1, recencyRevision: 1)
        let cards = [VaultItemSummary(id: UUID(), workspaceID: workspace, kind: .secureNote,
                                      title: "Green railway", username: "", lastRevealedAt: nil,
                                      serviceName: nil, projectName: nil, purpose: nil, fields: [])]
        let extensions = ["jpg", "pdf", "zip", "md", "mp4", "png", "json", "mp3"]
        let files = (0..<1600).map { i -> VaultDocumentSummary in
            let number = (i * 787) % 1600
            let ext = extensions[number % extensions.count]
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
            return .init(id: id, title: "Railway-\(number).\(ext)", mediaType: "",
                         byteCount: number, createdAt: Date(timeIntervalSince1970: Double(number)))
        }
        let accounts = (0..<800).map { i -> VaultItemSummary in
            let number = (i * 31) % 800
            let id = UUID(uuidString: String(format: "10000000-0000-0000-0000-%012d", number))!
            return .init(id: id, workspaceID: workspace, kind: .password,
                         title: "Railway \(number)", username: "r\(number)@example.invalid", lastRevealedAt: nil,
                         serviceName: "Railway", projectName: "Travel", purpose: nil, fields: [])
        }
        let trail = ["r", "ra", "rai", "railw", "railway", "railway 42", "пароль", "r42@example.invalid"]
        var searchBuild = [Double](), searchTime = [Double](), searchTotal = [Double]()
        for iteration in 0...5 {
            let (view, buildTime) = try elapsed {
                try KelvinVaultBrowseSnapshot(key: key, items: accounts, documents: files)
            }
            let (counts, time) = try elapsed {
                try trail.map { term -> [Int] in
                    let request = KelvinVaultMatches.Request(revision: view.revision, query: term)
                    let result = try KelvinVaultMatches(request: request, snapshot: view)
                    return [result.rankedItems.count, result.documents.count]
                }
            }
            precondition(counts == [[800,0],[800,0],[800,0],[800,0],[800,1600],[11,1],[800,0],[1,0]])
            if iteration != 0 {
                searchBuild.append(buildTime)
                searchTime.append(time)
                searchTotal.append(buildTime + time)
            }
        }
        print("Search on 800 accounts and 1600 files, 8 queries, median of 5 runs in ms after one warm-up, Swift -O")
        for (name, values) in [("build", searchBuild), ("8 queries", searchTime), ("build + 8 queries", searchTotal)] {
            print(name, String(format: "%.3f", values.sorted()[values.count / 2]))
        }
        if CommandLine.arguments.contains("--search-only") { return }
        var baseline = [Double](), builds = [Double](), indexed = [Double](), combined = [Double]()
        var calls = 0
        for iteration in 0...7 {
            calls = 0
            let (original, oldMS) = elapsed {
                files.sorted { a, b in
                    let left = KelvinFileIdentity(name: a.title, mediaType: a.mediaType).format
                    let right = KelvinFileIdentity(name: b.title, mediaType: b.mediaType).format
                    calls += 2
                    let order = left.localizedStandardCompare(right)
                    return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
                }
            }
            let (snapshot, buildMS) = try elapsed {
                try KelvinVaultBrowseSnapshot(key: key, items: cards, documents: files)
            }
            let request = KelvinVaultOrder.Request(revision: snapshot.revision, sort: "type", reverse: false,
                                                   pins: [], locale: Locale.current.identifier)
            let (sorted, sortMS) = try elapsed {
                let order = try KelvinVaultOrder(request: request, snapshot: snapshot)
                return order.indices.map { snapshot.documents[$0] }
            }
            precondition(original.map(\.id) == sorted.map(\.id))
            precondition(snapshot.fileIdentities.count == files.count && snapshot.documentsByID.count == files.count)
            precondition(snapshot.itemCounts[.secureNote] == 1)
            precondition(snapshot.fileCounts[.photos] == 400 && snapshot.fileCounts[.documents] == 600)
            precondition(snapshot.ids.count == files.count + 1)
            precondition(files.allSatisfy { snapshot.documentsByID[$0.id] == $0 })
            if iteration == 0 {
                let request = KelvinVaultMatches.Request(revision: snapshot.revision, query: "railway")
                let result = try KelvinVaultMatches(request: request, snapshot: snapshot)
                precondition(result.items == Set(cards.map(\.id)) && result.documents == Set(files.map(\.id)))
                let refresh = try KelvinVaultBrowseSnapshot(key: key, items: [], documents: [])
                precondition(result.request.revision != refresh.revision)
                for kind in ["date", "name", "type", "size"] {
                    for reverse in [false, true] {
                        let pins: Set<UUID> = [files[0].id, files[7].id]
                        let spec = KelvinVaultOrder.Request(revision: snapshot.revision, sort: kind, reverse: reverse,
                                                            pins: pins, locale: Locale.current.identifier)
                        let order = try KelvinVaultOrder(request: spec, snapshot: snapshot)
                        precondition(Set(order.indices) == Set(files.indices))
                        precondition(Set(order.indices.prefix(2).map { files[$0].id }) == pins)
                        let ordered = order.indices.map { files[$0] }
                        for (a, b) in zip(ordered, ordered.dropFirst()) where pins.contains(a.id) == pins.contains(b.id) {
                            let result: ComparisonResult
                            switch kind {
                            case "type": result = snapshot.fileIdentities[a.id]!.format.localizedStandardCompare(snapshot.fileIdentities[b.id]!.format)
                            case "name": result = a.title.localizedStandardCompare(b.title)
                            case "size": result = a.byteCount < b.byteCount ? .orderedAscending : .orderedDescending
                            default: result = a.createdAt > b.createdAt ? .orderedAscending : .orderedDescending
                            }
                            if result == .orderedSame { precondition(a.id.uuidString < b.id.uuidString) }
                            else { precondition(result == (reverse ? .orderedDescending : .orderedAscending)) }
                        }
                    }
                }
            } else {
                baseline.append(oldMS)
                builds.append(buildMS)
                indexed.append(sortMS)
                combined.append(buildMS + sortMS)
            }
        }
        print("PASS sort parity, counts, lookups, query results and refresh identity")
        print("files=\(files.count), baseline identity constructions=\(calls), snapshot constructions=\(files.count)")
        print("Median of 7 runs in ms, one warm-up, Swift -O")
        for (name, values) in [("baseline sort", baseline), ("snapshot build", builds),
                               ("indexed sort", indexed), ("build + indexed sort", combined)] {
            print(name, String(format: "%.3f", values.sorted()[values.count / 2]))
        }
    }
}
"""


def main():
    global APP
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="Checkout to compile, including a previous revision")
    parser.add_argument("--search-only", action="store_true", help="Measure repeated local search only")
    args = parser.parse_args()
    APP = args.root.resolve() / "Kelvin" / "App"
    helpers = [
        "import Foundation\nimport Dispatch\n",
        extract("KelvinStateVault.swift", "struct KelvinVaultBrowseSnapshot:", "struct KelvinVaultBrowseFlight"),
        extract("KelvinVaultItems.swift", "struct KelvinVaultMatches:", "@MainActor struct VaultItemSections:"),
        HARNESS,
    ]
    with tempfile.TemporaryDirectory() as path:
        driver = Path(path) / "Browse.swift"
        output = Path(path) / "bench"
        driver.write_text("\n".join(helpers))
        sources = [f"Kelvin/Core/{name}.swift" for name in ("Domain", "Provider", "MemoryPackage", "ExecutionDomain")]
        subprocess.run(["swiftc", "-O", "-swift-version", "5", *sources,
                        "Kelvin/Sources/KelvinEngine/VaultItem.swift", "Kelvin/App/KelvinFileIdentity.swift",
                        str(driver), "-o", str(output)], cwd=APP.parents[1], check=True, timeout=240)
        subprocess.run([str(output)] + (["--search-only"] if args.search_only else []), check=True, timeout=90)


if __name__ == "__main__":
    main()
