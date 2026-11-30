import Foundation

public enum GroundedLearningOutcome: Equatable, Sendable {
    case disabled, duplicate, noSignal, pending([UUID]), queueFull
}

/// Conservative local extraction, not an unrestricted language model. Every emitted value is a literal
/// substring of a direct user assertion; no assistant/tool output or inferred facts are accepted here.
public enum GroundedLearning {
    private struct Rule {
        let pattern: String
        let category: MemoryCategory
        let predicate: String
    }
    private static let rules: [Rule] = [
        .init(pattern:#"(?i)^(?:меня зовут|my name is|ismim|исмим)\s+(.+)$"#,category:.identity,predicate:"name"),
        .init(pattern:#"(?i)^(?:моя профессия:|я по профессии|my profession is|касбим:|kasbim:)\s*(.+)$"#,category:.identity,predicate:"profession"),
        .init(pattern:#"(?i)^(?:я обычно|каждый день я|i usually|every day i|men odatda|мен одатда)\s+(.+)$"#,category:.behavior,predicate:"routine"),
        .init(pattern:#"(?i)^(?:мой основной язык|my primary language is|asosiy tilim|асосий тилим)\s*[:—-]?\s+(.+)$"#,category:.preference,predicate:"language"),
        .init(pattern:#"(?i)^(?:я всегда предпочитаю формат|my preferred format is|afzal formatim|афзал форматим)\s*[:—-]?\s+(.+)$"#,category:.preference,predicate:"format"),
        .init(pattern:#"(?i)^(?:важный факт:|known fact:|muhim fakt:|муҳим факт:)\s*(.+)$"#,category:.semantic,predicate:"known-fact"),
        .init(pattern:#"(?i)^(?:сегодня произошло:|вчера произошло:|today this happened:|yesterday this happened:|bugun sodir bo‘ldi:|бугун содир бўлди:)\s*(.+)$"#,category:.episodic,predicate:"event"),
        .init(pattern:#"(?i)^(?:я пользуюсь|я использую для работы|i use|men foydalanaman:|мен фойдаланаман:)\s+(.+)$"#,category:.procedural,predicate:"tools"),
        .init(pattern:#"(?i)^(?:я принял решение:|мы приняли решение:|i decided:|we decided:|qarorim:|қарорим:)\s*(.+)$"#,category:.decision,predicate:"decision"),
        .init(pattern:#"(?i)^(?:мой проект:|я работаю над проектом|my project is|loyiham:|лойиҳам:)\s*(.+)$"#,category:.project,predicate:"project"),
        .init(pattern:#"(?i)^(?:моя главная цель:|моя цель —|my main goal is|maqsadim:|мақсадим:)\s*(.+)$"#,category:.goal,predicate:"goals"),
        .init(pattern:#"(?i)^(?:моя обратная связь:|в следующий раз учти:|my feedback:|next time remember:|fikrim:|фикрим:)\s*(.+)$"#,category:.feedback,predicate:"feedback"),
        .init(pattern:#"(?i)^(?:мой коллега:|мой партнёр:|my colleague:|my partner:|hamkorim:|ҳамкорим:)\s*(.+)$"#,category:.relationship,predicate:"relationship"),
        .init(pattern:#"(?i)^(?:итог разговора:|conversation takeaway:|suhbat xulosasi:|суҳбат хулосаси:)\s*(.+)$"#,category:.conversation,predicate:"takeaway"),
        .init(pattern:#"(?i)^(?:мен|men)\s+(.+?)\s+(?:бўлиб ишлайман|bo[‘’ʻ']lib ishlayman)[.!]?$"#,category:.identity,predicate:"profession"),
        .init(pattern:#"(?i)^(?:мен|men)\s+(.+?)\s+(?:жавобларни афзал кўраман|javoblarni afzal ko[‘’ʻ']raman)[.!]?$"#,category:.preference,predicate:"communication")
    ]
    private static func valid(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains("?"), !value.contains(";"), !value.contains("```"), !value.contains("\n"), value.utf8.count <= 1024 else {return false}
        return (try? MemoryText.validate(value,maxBytes:1024)) != nil
    }
    public static func extract(_ text: String, event: UUID, date: Date = Date()) -> [MemoryInput] {
        guard text.utf8.count <= 4096, !MemoryText.containsLikelySecret(text), !text.contains("```"), !text.contains("\u{0000}") else {return []}
        let lines = text.split(whereSeparator:\.isNewline).map {String($0).trimmingCharacters(in:.whitespaces)}
        guard !lines.isEmpty, lines.count <= 12 else {return []}
        // A quoted message, transcript, or list with mixed prose is not a source of user assertions.
        var result:[MemoryInput] = []
        for original in lines {
            guard !original.hasPrefix(">"), !original.hasPrefix("\""), !original.hasPrefix("«"), !original.hasPrefix("-"), !original.contains("?") else {return []}
            // One-off/conditional instructions do not form permanent user preferences.
            let lower=MemoryText.canonical(original)
            guard !["для этого ответа", "в этом ответе", "только сегодня", "на этот раз", "for this answer", "just this once", "for now", "if i", "если я", "faqat bugun"].contains(where:{lower.contains($0)}) else {return []}
            var matched:MemoryInput?
            for rule in rules {
                guard let re=try? NSRegularExpression(pattern:rule.pattern), let m=re.firstMatch(in:original,range:NSRange(original.startIndex...,in:original)), let r=Range(m.range(at:1),in:original) else {continue}
                let value=String(original[r]).trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:".!")))
                guard valid(value) else {return []}
                // Preserve distinct events/decisions/relationships without overwriting unrelated items.
                // Use full literal value as a key only when small enough for validated predicates.
                let singleton = [.identity,.behavior,.preference,.goal,.procedural].contains(rule.category)
                let predicate = singleton ? rule.predicate : rule.predicate + ":" + MemoryText.canonical(value)
                guard predicate.utf8.count <= 256 else {return []}
                matched = .init(category:rule.category,subject:"user",predicate:predicate,value:value,source:.init(kind:.user,event:event,date:date))
                break
            }
            // Do not extract assertions from mixed pasted prose or a partial multi-line command.
            if let matched {result.append(matched); continue}
            if let p = ExplicitLearning.propose(userMessage:original,event:event,date:date), valid(p.input.value) {result.append(p.input); continue}
            return []
        }
        return result
    }
}
