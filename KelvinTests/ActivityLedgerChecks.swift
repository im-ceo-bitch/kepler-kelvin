import Foundation

@main struct ActivityLedgerChecks {
    static func main() {
        var ledger = KelvinOperationLedger()
        let sync = ledger.beginSync(.vaultSync)!
        let edit = ledger.begin(.taskDraft)!
        precondition(ledger.runningKinds == [.vaultSync, .taskDraft])
        ledger.request(.memorySync)
        ledger.request(.memorySync)
        precondition(ledger.pendingKinds == [.memorySync])
        precondition(ledger.end(edit))
        precondition(!ledger.end(edit) && ledger.history.count == 1)
        precondition(ledger.history[0].outcome == nil)
        let commit = ledger.beginCommit(sync)!
        precondition(ledger.runningKinds == [.vaultSync])
        precondition(ledger.end(commit) && ledger.history.count == 1)
        precondition(ledger.endSync(sync, outcome: .blocked))
        precondition(!ledger.endSync(sync, outcome: .success))
        precondition(ledger.history.count == 2 && ledger.history.first?.outcome == .blocked)
        let previous = ledger.beginSync(.memorySync)!
        ledger.resetActivityScope()
        precondition(ledger.history.isEmpty && ledger.runningKinds.isEmpty)
        precondition(ledger.ownsSync(previous))
        precondition(ledger.endSync(previous, outcome: .success))
        precondition(ledger.history.isEmpty)
        for outcome in [KelvinSyncOutcome.retry, .deferred, .blocked, .success] {
            let flight = ledger.beginSync(.privateFiles)!
            precondition(ledger.endSync(flight, outcome: outcome))
            precondition(ledger.history.first?.outcome == outcome)
        }
        for _ in 0..<60 {
            let ordinary = ledger.begin(.conversation)!
            precondition(ledger.end(ordinary))
        }
        precondition(ledger.history.count == 50 && Set(ledger.history.map(\.id)).count == 50)
        precondition(ledger.history.allSatisfy { $0.outcome == nil && $0.kind == .conversation })
        let active = ledger.begin(.documents)!
        ledger.clearHistory()
        precondition(ledger.history.isEmpty && ledger.runningKinds == [.documents])
        precondition(ledger.end(active) && ledger.history.count == 1)
        print("Activity: single-flight, stale outcomes, bounded metadata, scope reset and clear passed")
    }
}
