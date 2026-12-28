import Foundation

@main struct ConversationPresentationChecks {
    static func main() throws {
        let user = Message(role: .user, text: "Photo")
        var answer = Message(role: .assistant, text: "Saved")
        answer.replyToID = user.id
        precondition(KelvinChatRowIdentity.message(answer) == KelvinChatRowIdentity.reply(user.id))
        precondition(KelvinChatRowIdentity.message(user) != KelvinChatRowIdentity.message(answer))
        answer.alternativeOfID = UUID()
        precondition(KelvinChatRowIdentity.message(answer) != KelvinChatRowIdentity.reply(user.id))
        let portrait = KelvinChatMediaLayout.size(aspect: 0.5, compact: false)
        let landscape = KelvinChatMediaLayout.size(aspect: 2, compact: false)
        precondition(portrait.height > portrait.width && portrait.height <= 300)
        precondition(landscape.width > landscape.height && landscape.width <= 224)
        precondition(KelvinChatMediaLayout.size(aspect: .nan, compact: false).height.isFinite)
        precondition(KelvinChatMediaLayout.size(aspect: 2, compact: true).width == 138)
        let opening = "Here is a list:\n\n```kelvin-card\n"
        precondition(KelvinMarkdownStream.visibleSource(opening + "{\"version\":1") == "Here is a list:\n")
        let complete = opening + "{\"version\":1}\n```\n"
        precondition(KelvinMarkdownStream.visibleSource(complete) == complete)
        let code = "```swift\nlet x = 1"
        precondition(KelvinMarkdownStream.visibleSource(code) == code)
        let nested = "````swift\n```kelvin-card\nfoo\n````"
        precondition(KelvinMarkdownStream.visibleSource(nested) == nested)
        precondition(KelvinMarkdownStream.visibleSource("A\n```kelvin-car") == "A")
        precondition(KelvinMarkdownStream.visibleSource("A\n~~~kelvin-card\n{}") == "A")
        let crlf = "Intro\r\n```kelvin-card\r\n{"
        precondition(KelvinMarkdownStream.visibleSource(crlf) == "Intro")
        let crlfClosed = crlf + "}\r\n```"
        precondition(KelvinMarkdownStream.visibleSource(crlfClosed) == crlfClosed)
        let prefix = "Первый\r\n第二\r\n"
        for separator in ["\n", "\r", "\r\n", "\u{2028}", "\u{85}"] {
            let staged = prefix + separator + "  ~~~~kelvin-card" + separator + "{}"
            precondition(KelvinMarkdownStream.visibleSource(staged) == prefix)
            precondition(KelvinMarkdownStream.visibleSource(staged + separator + "~~~") == prefix)
            let final = staged + separator + "~~~~"
            precondition(KelvinMarkdownStream.visibleSource(final) == final)
        }
        precondition(KelvinMarkdownStream.visibleSource("```kelvin-card\n{") == "")
        let topic = PassTopic(id: UUID(), title: "Files", firstAnchor: user.id,
                              latestAnchor: user.id, lastActivity: Date(), count: 1)
        var receipt = Message(role: .assistant, text: "Documents")
        receipt.vaultDocumentIDs = [UUID()]
        receipt.replyToID = user.id; receipt.passOperation = .savedDocuments
        var other = Message(role: .assistant, text: "Additional")
        other.replyToID = user.id
        let history = [user, receipt, other, answer]
        let index = KelvinTranscriptIndex(history, topics: [user.id: topic.id])
        precondition(index.documentsByParent[user.id] == receipt.vaultDocumentIDs)
        precondition(index.rowIDs[1] == KelvinChatRowIdentity.reply(user.id))
        precondition(Set(index.rowIDs).count == history.count)
        for i in history.indices {
            precondition(index.position[index.rowIDs[i]] == i)
            precondition(index.messagesByID[history[i].id] == i)
        }
        precondition(index.start(count: 4, visible: 2, keeping: nil) == 2)
        precondition(index.start(count: 6, visible: 2, keeping: index.rowIDs[1]) == 1)
        precondition(index.start(count: 6, visible: 2, keeping: "deleted") == 4)
        let found = try index.search("PHOTO", messages: history, catalog: [topic])
        precondition(found == [topic])
        let missing = try index.search("irrelevant", messages: history, catalog: [topic])
        precondition(missing.isEmpty)
        var follow = KelvinChatFollowPolicy()
        follow.beginUserScroll(); follow.observeNearBottom(false); follow.endUserScroll()
        follow.observeNearBottom(true)
        precondition(!follow.shouldFollowLayout)
        follow.requestLatest(); precondition(follow.shouldFollowLayout)
        let summary = VaultDocumentSummary(id: UUID(), title: "photo.jpg", mediaType: "image/jpeg", byteCount: 500, createdAt: Date())
        let oldJSON = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(VaultDocumentSummary.self, from: oldJSON)
        precondition(decoded.imageGeometry == nil)
        precondition(VaultImageGeometry(width: 1000, height: 2000).aspectRatio == 0.5)
        precondition(VaultImageGeometry(width: 0, height: 20).aspectRatio == nil)
        precondition(VaultImageGeometry(width: 32768, height: 32768).aspectRatio == nil)
        print("Stable transcript IDs, scroll policy, bounded geometry, legacy summary, streaming card fence: OK")
    }
}
