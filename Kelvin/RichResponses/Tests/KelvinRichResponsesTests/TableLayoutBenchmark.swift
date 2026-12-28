import Foundation
import XCTest
@testable import KelvinRichResponses

/// Invoke with swift test -c release --filter TableLayoutBenchmark.
/// The test checks equivalence only. Timing depends on host load and is not an iOS frame rate.
final class TableLayoutBenchmark: XCTestCase {
    private typealias Row = [[MarkdownInline]]

    // Previous implementation retained here as the baseline for a repeatable comparison.
    private func legacy(_ header: Row, _ rows: [Row]) -> [CGFloat] {
        let weights = header.indices.map { index in
            CGFloat(max(5, ([header] + rows).map {
                index < $0.count ? $0[index].map(\.plainText).joined().count : 0
            }.max() ?? 5))
        }
        return weights.map { max(72, min(150 * 1.7, 24 + $0 * 7)) }
    }

    func testColumnEstimation() {
        let header: Row = (0..<6).map { [.strong([.text("Column \($0)")])] }
        let rows: [Row] = (0..<400).map { row in
            header.indices.map { column in
                [.text("row \(row)"), .strong([.text(" item \(column)")]), .code(" = \(row * column)")]
            }
        }
        func current() -> [CGFloat] { MarkdownTableLayout.widths(header: header, rows: rows, columnWidth: 150, scale: 1) }
        let expected = legacy(header, rows)
        XCTAssertEqual(current(), expected)
        func elapsed(_ block: () -> [CGFloat]) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = block()
            let end = DispatchTime.now().uptimeNanoseconds
            XCTAssertEqual(result, expected)
            return Double(end - start) / 1e6
        }
        var before: [Double] = [], after: [Double] = []
        for trial in 0..<31 {
            if trial.isMultiple(of: 2) {
                before.append(elapsed { self.legacy(header, rows) })
                after.append(elapsed(current))
            } else {
                after.append(elapsed(current))
                before.append(elapsed { self.legacy(header, rows) })
            }
        }
        print("Column estimation, 400 rows × 6 cells, 31 runs, median ms. Legacy \(before.sorted()[15]), current \(after.sorted()[15])")
    }
}
