import Testing
@testable import ChatGPTUI

@Suite struct InteractiveResponseTests {
    @Test func metricsAndChecklist() {
        #expect(KelvinResponseCard.parse(#"{"version":1,"kind":"metrics","title":"CPU","items":[{"label":"Usage","value":28,"unit":"%"}]}"#)?.items.first?.value == 28)
        #expect(KelvinResponseCard.parse(#"{"version":1,"kind":"checklist","title":"Plan","items":[{"label":"Review","checked":false}]}"#)?.items.first?.checked == false)
    }
    @Test func rejectsUnknownCommandsAndInvalidValues() {
        #expect(KelvinResponseCard.parse(#"{"version":1,"kind":"metrics","title":"CPU","items":[{"label":"Usage","value":28,"action":"exec"}]}"#) == nil)
        #expect(KelvinResponseCard.parse(#"{"version":2,"kind":"metrics","title":"CPU","items":[{"label":"Usage","value":28}]}"#) == nil)
        #expect(KelvinResponseCard.parse(#"{"version":1,"kind":"line","title":"Chart","items":[{"label":"A","value":1,"unit":"GB"},{"label":"B","value":2,"unit":"%"}]}"#) == nil)
        #expect(KelvinResponseCard.parse(#"{"version":1,"kind":"checklist","title":"Plan","items":[{"label":"A","checked":false},{"label":"A","checked":true}]}"#) == nil)
        #expect(KelvinResponseCard.parse(#"{"version":1,"kind":"metrics","title":"CPU","items":[{"label":"Usage","value":1e13}]}"#) == nil)
    }
}
