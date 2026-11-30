# Block 01 — acceptance status, revision 2

| Gate | Evidence | Status |
|---|---|---|
| 12 categories | Tests of direct assertions in every category | Pass (portable core) |
| 200 personalization cases | Existing synthetic end-to-end matrix | Pass (limited fixture distribution) |
| ≥95% accuracy on representative independent dialogs | No independent realistic benchmark | Not verified |
| Conversation learning | Grounded multi-fact extraction, review and corrections | Pass (bounded grammar, not free-form general extraction) |
| Workspace and account isolation | Bridge allowlist and cross-account tests | Pass (tested paths only) |
| Provider independence | Consent-filtered provider-neutral payload, no grants by default | Pass (core; live providers pending) |
| Export/restore | Account-wide confirmed memory restore into new directory; per-scope backup | Pass (core; app format unintegrated) |
| Concurrent writes | Lock + stale-writer rejection test | Pass (Linux, cooperating writers) |
| Coverage | 96.05% executable Linux source lines; 83.46% regions | Line target passed; critical branch/Apple coverage pending |
| Legacy migration | Explicit migration, duplicate and scope tests | Pass (core; live Archive migration pending) |
| Vault isolation | No Vault dependency, known secret patterns blocked | Partial; full app paths unverified |
| iCloud | Compare-and-swap fake transport; Apple adapter source | Partial; Xcode/cloud untested |
| Native app on current main | Git unavailable, older archive only | Blocked |
| Real device acceptance and independent security audit | Not performed | Blocked |

**Overall: portable core and conversation bridge tested; Block 01 NOT accepted.** No deployment, commits, production file changes or TestFlight upload. No claim that this replaces an LLM or learns unrestricted skills. See actual logs under evidence/.
