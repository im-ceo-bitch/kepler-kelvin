import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

@main struct PerformanceFileChecks {
    static func fails(_ f: () throws -> Void) { do { try f(); fatalError("unexpected success") } catch {} }
    static func main() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        // Generate a real 100 MiB input without allocating 100 MiB in the test itself.
        precondition(fm.createFile(atPath: source.path, contents: nil))
        let file = try FileHandle(forWritingTo: source), chunk = Data(repeating: 173, count: KelvinBoundedFile.chunkSize)
        let size = 100 * 1024 * 1024
        for _ in 0..<(size/chunk.count) { try file.write(contentsOf: chunk) }; try file.close()
        var seen = 0, largest = 0
        #if canImport(CryptoKit)
        var hash = SHA256()
        #endif
        try KelvinBoundedFile.copy(source, to: target, expected: size, limit: size, consumeChunk: { data in
            precondition(data == chunk); seen += data.count; largest = max(largest, data.count)
            #if canImport(CryptoKit)
            hash.update(data: data)
            #endif
        }, validate: { precondition(seen == size) })
        precondition(largest == KelvinBoundedFile.chunkSize)
        #if canImport(CryptoKit)
        let digest = hash.finalize(); let copied = try Data(contentsOf: target, options: .mappedIfSafe); precondition(digest == SHA256.hash(data: copied))
        #endif
        let stat = try target.resourceValues(forKeys: [.fileSizeKey]); precondition(stat.fileSize == size)
        let old = Data("old".utf8); try old.write(to: target)
        fails { try KelvinBoundedFile.copy(source, to: target, expected: size, limit: size, consumeChunk: { _ in }, validate: { throw KelvinError.invalidResponse }) }
        precondition(tryContents(target) == old)
        fails { try KelvinBoundedFile.copy(source, to: target, expected: size, limit: size - 1, consumeChunk: { _ in }, validate: {}) }
        fails { try KelvinBoundedFile.read(source, expected: size - 1, limit: size).discard() }
        precondition(tryContents(target) == old)
        let empty = root.appendingPathComponent("empty"); try Data().write(to: empty)
        let zero = try KelvinBoundedFile.read(empty, expected: 0, limit: 0); precondition(zero.isEmpty)
        // A file that grows during consumption must not be committed.
        let changing = root.appendingPathComponent("changing"); try chunk.write(to: changing)
        fails { try KelvinBoundedFile.copy(changing, to: target, expected: chunk.count, limit: chunk.count, consumeChunk: { _ in
            let writer = try FileHandle(forWritingTo: changing); try writer.seekToEnd(); try writer.write(contentsOf: Data([1])); try writer.close()
        }, validate: {}) }
        precondition(tryContents(target) == old)
        // Cancel the owning task while detached copying is active.
        let started = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let work = Task { try await KelvinBackground.run {
            try KelvinBoundedFile.copy(source, to: target, expected: size, limit: size, consumeChunk: { _ in
                started.signal(); _ = resume.wait(timeout: .now() + 5)
            }, validate: {})
        } }
        let signal = await Task.detached { started.wait(timeout: .now() + 5) == .success }.value
        precondition(signal); work.cancel(); resume.signal()
        do { try await work.value; fatalError("cancelled copy committed") } catch is CancellationError {}
        precondition(tryContents(target) == old)
        let entries = try fm.contentsOfDirectory(atPath: root.path)
        precondition(!entries.contains(where: { $0.hasPrefix(".kelvin-stage-") }))
        print("100 MiB copy; 256 KiB chunks; empty file; rejected size and digest; growth detection; propagated cancellation; atomic old-file preservation; staging cleanup: passed")
    }
    static func tryContents(_ url: URL) -> Data { try! Data(contentsOf: url) }
}
private extension Data { func discard() {} }
