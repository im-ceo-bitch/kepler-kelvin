import Foundation
func require(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fatalError("FAIL: \(name)") }
    print("PASS: \(name)")
}
let plain = KelvinMessageLayout.parse("Hello\nworld\n\nAnother paragraph")
require(plain == [.init(kind: .paragraph, text: "Hello\nworld"), .init(kind: .paragraph, text: "Another paragraph")], "paragraphs preserve line breaks")
let semantic = KelvinMessageLayout.parse("# Title\n- First\n2. Second\n> Quote")
require(semantic.map(\.kind) == [.heading(1), .list("•"), .list("2."), .quote], "heading, bullet, ordered list and quote")
let code = KelvinMessageLayout.parse("```swift\n# no heading\n| x | y |\n```\nend")
require(code == [.init(kind: .code("swift"), text: "# no heading\n| x | y |"), .init(kind: .paragraph, text: "end")], "fenced code is literal")
require(KelvinMessageLayout.parse("```\nunfinished").first?.text == "unfinished", "unclosed fence retains content")
let table = KelvinMessageLayout.parse("| A | B |\n| --- | :---: |\n| 1 | 2 |\nDone")
require(table.first?.kind == .table([["A", "B"], ["1", "2"]]) && table.last?.text == "Done", "valid table and following paragraph")
require(KelvinMessageLayout.parse("a | b\nnot a divider").first?.kind == .paragraph, "ordinary pipe stays text")
require(KelvinMessageLayout.parse("<script>alert(1)</script>").first?.text == "<script>alert(1)</script>", "HTML is literal")
require(KelvinMessageLayout.parse("````\n```\n````").first?.text == "```", "long fence retains nested backticks")
let many = "| A | B |\n| --- | --- |\n" + Array(repeating: "| a | b |", count: 105).joined(separator: "\n")
let capped = KelvinMessageLayout.parse(many)
require(capped.count == 2 && capped.last?.text.components(separatedBy: "\n").count == 6, "table cap preserves overflow as text")
