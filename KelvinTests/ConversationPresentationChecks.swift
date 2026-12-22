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
