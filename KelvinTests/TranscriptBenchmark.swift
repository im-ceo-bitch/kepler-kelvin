import Foundation
import Dispatch

/// Synthetic, in-memory preparation only. No UI, I/O, SwiftUI or frame measurements.
/// Build using the same sources as ConversationPresentationChecks, with swiftc -O.
@main struct TranscriptBenchmark {
    struct Projection: Equatable {
        let visible: [String]
        let documents: [[UUID]]
    }

    @inline(never) static func baseline(_ messages: [Message], count: Int) -> Projection {
        var used = Set<String>()
        let ids = messages.map { message in
            let candidate = KelvinChatRowIdentity.message(message)
            let id = used.insert(candidate).inserted ? candidate : "message-" + message.id.uuidString
            used.insert(id)
            return id
        }
        let links = Dictionary(messages.compactMap { message -> (UUID, [UUID])? in
            guard message.passOperation == .savedDocuments, let parent = message.replyToID,
                  let ids = message.vaultDocumentIDs else { return nil }
            return (parent, ids)
        }, uniquingKeysWith: { first, _ in first })
        return Projection(visible: Array(ids.suffix(count)),
                          documents: messages.suffix(count).map { links[$0.id] ?? [] })
    }

    @inline(never) static func indexed(_ messages: [Message], index: KelvinTranscriptIndex, count: Int) -> Projection {
        let start = index.start(count: messages.count, visible: count, keeping: nil)
        return Projection(visible: Array(index.rowIDs[start...]),
                          documents: messages[start...].map { index.documentsByParent[$0.id] ?? [] })
    }

    static func measure<T>(_ block: () -> T) -> (T, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = block()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    static func main() {
        for size in [400, 4_000, 10_000] {
            var messages: [Message] = []
            for i in 0..<(size / 2) {
                let user = Message(role: .user, text: "Fixture \(i)")
                var reply = Message(role: .assistant, text: "Answer \(i)")
                reply.replyToID = user.id
                if i.isMultiple(of: 7) {
                    reply.passOperation = .savedDocuments
                    reply.vaultDocumentIDs = [UUID(), UUID()]
                }
                messages += [user, reply]
            }
            var before: [Double] = [], after: [Double] = [], build: [Double] = []
            for trial in 0...31 {
                let (index, make) = measure { KelvinTranscriptIndex(messages) }
                let old, new: (Projection, Double)
                if trial.isMultiple(of: 2) {
                    old = measure { baseline(messages, count: 40) }
                    new = measure { indexed(messages, index: index, count: 40) }
                } else {
                    new = measure { indexed(messages, index: index, count: 40) }
                    old = measure { baseline(messages, count: 40) }
                }
                precondition(old.0 == new.0 && new.0.visible.count == 40)
                if trial > 0 { before.append(old.1); after.append(new.1); build.append(make) }
            }
            print("rows=\(size) trials=31 median_ms baseline=\(before.sorted()[15]) index_build=\(build.sorted()[15]) indexed=\(after.sorted()[15])")
        }
    }
}
