import Foundation

@main struct PassSecureCardChecks {
    static func main() {
        let first = UUID(), second = UUID(), start = Date(timeIntervalSince1970: 1000)
        var gate = VaultRevealWindow()
        precondition(!gate.permits(first, now: start))
        let a = gate.begin(first)
        precondition(!gate.permits(first, now: start))
        precondition(gate.complete(a, now: start))
        precondition(gate.permits(first, now: start))
        precondition(!gate.permits(second, now: start))
        precondition(gate.permits(first, now: start.addingTimeInterval(29.99)))
        precondition(!gate.permits(first, now: start.addingTimeInterval(30)))
        precondition(!gate.complete(a, now: start.addingTimeInterval(30)))
        let b = gate.begin(second)
        precondition(!gate.complete(a, now: start))
        precondition(!gate.permits(first, now: start))
        precondition(gate.complete(b, now: start))
        precondition(gate.permits(second, now: start))
        gate.reset()
        precondition(!gate.complete(b, now: start))
        precondition(!gate.permits(second, now: start))
        let c = gate.begin(first)
        gate.reset()
        precondition(!gate.complete(c, now: start))
        precondition(gate.field == nil && gate.deadline == nil)
        print("16 secure card reveal-window checks passed")
    }
}
