import Foundation

// Presentation-only Markdown subset. It never evaluates HTML, fetches media or
// alters stored messages. Unsupported syntax remains readable as plain text.
struct KelvinMessageBlock: Equatable {
    enum Kind: Equatable { case paragraph, heading(Int), list(String), quote, code(String), table([[String]]) }
    let kind: Kind
    let text: String
}

enum KelvinMessageLayout {
    static func parse(_ source: String) -> [KelvinMessageBlock] {
        let lines = source.components(separatedBy: "\n")
        var result: [KelvinMessageBlock] = [], pending: [String] = []
        var index = 0
        func flush() {
            guard !pending.isEmpty else { return }
            result.append(.init(kind: .paragraph, text: pending.joined(separator: "\n")))
            pending.removeAll()
        }
        while index < lines.count {
            let raw = lines[index], line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flush()
                let fence = line.prefix(while: { $0 == "`" }).count
                let label = String(line.dropFirst(fence)).trimmingCharacters(in: .whitespaces)
                index += 1
                var body: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.count >= fence && candidate.allSatisfy({ $0 == "`" }) { index += 1; break }
                    body.append(lines[index]); index += 1
                }
                result.append(.init(kind: .code(String(label.prefix(40))), text: body.joined(separator: "\n")))
                continue
            }
            if index + 1 < lines.count, let header = cells(raw), let divider = cells(lines[index + 1]), header.count == divider.count, divider.allSatisfy(isDivider) {
                flush()
                var rows = [header], original = [raw, lines[index + 1]]
                index += 2
                while index < lines.count, let row = cells(lines[index]), row.count == header.count, rows.count < 100 {
                    rows.append(row); original.append(lines[index]); index += 1
                }
                result.append(.init(kind: .table(rows), text: original.joined(separator: "\n")))
                continue
            }
            let hashes = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), line.dropFirst(hashes).first == " " {
                flush(); result.append(.init(kind: .heading(hashes), text: String(line.dropFirst(hashes + 1))))
            } else if line.hasPrefix("> ") {
                flush(); result.append(.init(kind: .quote, text: String(line.dropFirst(2))))
            } else if ["- ", "* ", "+ "].contains(where: { line.hasPrefix($0) }) {
                flush(); result.append(.init(kind: .list("•"), text: String(line.dropFirst(2))))
            } else if let r = line.range(of: "^[0-9]{1,6}[.)] ", options: .regularExpression) {
                flush(); result.append(.init(kind: .list(String(line[r]).trimmingCharacters(in: .whitespaces)), text: String(line[r.upperBound...])))
            } else if line.isEmpty {
                flush()
            } else {
                pending.append(raw)
            }
            index += 1
        }
        flush(); return result
    }
    private static func cells(_ line: String) -> [String]? {
        var value = line.trimmingCharacters(in: .whitespaces)
        guard value.contains("|"), !value.contains("\\|"), !value.contains("`") else { return nil }
        if value.first == "|" { value.removeFirst() }
        if value.last == "|" { value.removeLast() }
        let parts = value.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        return (2...12).contains(parts.count) ? parts : nil
    }
    private static func isDivider(_ value: String) -> Bool {
        value.range(of: "^:?-{3,}:?$", options: .regularExpression) != nil
    }
}
