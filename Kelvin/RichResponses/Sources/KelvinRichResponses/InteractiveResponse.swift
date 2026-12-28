import Foundation

/// Display-only data supplied in a `kelvin-card` Markdown fence. No commands, URLs,
/// executable content, credentials or implicit host actions are accepted.
public struct KelvinResponseCard: Equatable, Sendable, Decodable {
    public enum Kind: String, Decodable, Sendable { case metrics, checklist, bar, line }
    public struct Item: Equatable, Sendable, Decodable {
        public let label: String
        public let value: Double?
        public let unit: String?
        public let checked: Bool?

        // A temporarily unavailable write callback must not reset a saved tick.
        func displayedCheck(saved: Bool?, local: Bool?) -> Bool {
            saved ?? local ?? checked ?? false
        }
    }
    public let version: Int
    public let kind: Kind
    public let title: String
    public let items: [Item]
    public static func parse(_ source: String) -> Self? {
        guard source.utf8.count <= 16_384, let data = source.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(obj.keys) == Set(["version", "kind", "title", "items"]),
              let raw = obj["items"] as? [[String: Any]],
              raw.allSatisfy({ Set($0.keys).isSubset(of: Set(["label", "value", "unit", "checked"])) }),
              let card = try? JSONDecoder().decode(Self.self, from: data), card.version == 1,
              !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, card.title.count <= 140,
              !card.items.isEmpty, card.items.count <= 24,
              Set(card.items.map(\.label)).count == card.items.count,
              card.items.allSatisfy({ !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.label.count <= 120 && ($0.unit?.count ?? 0) <= 16 && ($0.value.map { $0.isFinite && abs($0) <= 1e12 } ?? true) }) else { return nil }
        switch card.kind {
        case .checklist: guard card.items.allSatisfy({ $0.value == nil && $0.unit == nil }) else { return nil }
        case .metrics, .bar, .line: guard card.items.allSatisfy({ $0.value != nil && $0.checked == nil }) else { return nil }
        }
        if card.kind == .metrics && card.items.count > 6 { return nil }
        if card.kind == .line && card.items.count < 2 { return nil }
        if card.kind == .bar || card.kind == .line { guard Set(card.items.map { $0.unit ?? "" }).count == 1 else { return nil } }
        return card
    }
}

#if os(iOS)
import SwiftUI
import Charts

struct KelvinInteractiveResponseCard: View {
    let card: KelvinResponseCard
    var path: String = ""
    var persisted: [String: Bool] = [:]
    var onChecklist: ((String, Bool) -> Void)? = nil
    var localize: (String) -> String = { $0 }
    @ScaledMetric(relativeTo: .body) private var metricWidth: CGFloat = 115
    @State private var selections: [String: Bool] = [:]
    @State private var selectedLabel: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(card.title).font(.headline).accessibilityAddTraits(.isHeader)
            switch card.kind {
            case .checklist:
                ForEach(card.items.indices, id: \.self) { index in
                    let item = card.items[index]
                    let key = path + String(index)
                    let checked = item.displayedCheck(saved: persisted[key], local: selections[item.label])
                    Button { if let onChecklist { onChecklist(key, !checked) } else { selections[item.label] = !checked } } label: {
                        HStack(spacing: 10) { Image(systemName: checked ? "checkmark.circle.fill" : "circle").foregroundStyle(.primary); Text(item.label).strikethrough(checked); Spacer(minLength: 0) }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityValue(localize(checked ? "Checked" : "Not checked"))
                }
            case .metrics:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metricWidth))], alignment: .leading, spacing: 14) {
                    ForEach(card.items, id: \.label) { item in VStack(alignment: .leading, spacing: 5) { Text(item.label).font(.caption).foregroundStyle(.secondary); Text(display(item)).font(.title2.weight(.semibold)).monospacedDigit().fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading) }
                }
            case .bar, .line:
                Chart(card.items, id: \.label) { item in
                    if card.kind == .bar { BarMark(x: .value("Label", item.label), y: .value("Value", item.value ?? 0)).foregroundStyle(Color.accentColor.opacity(selectedLabel == nil || selectedLabel == item.label ? 0.85 : 0.25)) }
                    else { LineMark(x: .value("Label", item.label), y: .value("Value", item.value ?? 0)).foregroundStyle(Color.accentColor); PointMark(x: .value("Label", item.label), y: .value("Value", item.value ?? 0)).foregroundStyle(Color.accentColor) }
                }.chartXSelection(value: $selectedLabel).frame(height: 170)
                    .overlay(alignment: .topTrailing) {
                        if let item = card.items.first(where: { $0.label == selectedLabel }) {
                            Text(item.label + ": " + display(item)).font(.caption.monospacedDigit()).lineLimit(1)
                                .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                                .allowsHitTesting(false)
                        }
                    }
                DisclosureGroup(localize("Values")) { ForEach(card.items, id: \.label) { item in HStack { Text(item.label); Spacer(); Text(display(item)).monospacedDigit() }.font(.caption) } }
            }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false) }
    }
    private func display(_ item: KelvinResponseCard.Item) -> String { (item.value ?? 0).formatted(.number.precision(.fractionLength(0...3))) + (item.unit.map { " " + $0 } ?? "") }
}
#endif
