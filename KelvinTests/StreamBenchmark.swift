import Foundation
import Dispatch

// Time just the presentation gate, independent of networking, parsing and UI.
@main struct StreamBenchmark {
    static func main() {
        let intro = "An example:\n\n```swift\n"
        let code = String(repeating: "let value = 42 // пример\n", count: 1024)
        let body = intro + code + "```\n"
        for (label, source, expected) in [
            ("code", body, body),
            ("pending", body + "\n```kelvin-card\n{\"title\":", body),
            ("plain", code, code)
        ] {
            var trials = [Double]()
            for i in 0...50 {
                let start = DispatchTime.now().uptimeNanoseconds
                let visible = KelvinMarkdownStream.visibleSource(source)
                let end = DispatchTime.now().uptimeNanoseconds
                precondition(visible == expected)
                if i > 0 { trials.append(Double(end - start) / 1e6) }
            }
            trials.sort()
            print("\(label) bytes=\(source.utf8.count) n=50 ms median=\((trials[24]+trials[25])/2) p95=\(trials[47])")
        }
    }
}
