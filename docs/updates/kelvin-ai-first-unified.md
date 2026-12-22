# Kelvin Pass — AI-first unified chronology (cumulative)
 
This update includes the preceding `kelvin-update-full-stability-audit.zip` and the new architecture. Apply it at repository root through the existing Kelvin unpack workflow. No workflow or credentials are included.

## Behavior
- One chronological Pass stream per workspace/account security scope. Sidebar topics are AI-generated anchors into that stream, not chats. Selecting an old topic jumps to its last exchange. Legacy private conversations are indexed without destructive migration; archived history remains visible. The encrypted store automatically rolls to bounded segments with no user-facing 1000-message limit.
- Chat and topic decisions use the connected, verified ChatGPT model; saved-record requests use bounded metadata candidates and validated local references. The local credential parser is a safety intercept only, never an offline assistant. Without a confirmed model, the user is prompted to connect or retry, not given a simulated answer.
- The first direct submission asks for consent to send ordinary approved context, non-secret remembered facts and safe record descriptions. Raw documents and credential fields stay local. Plain-text checks cannot detect every unknown secret; secrets belong in protected cards. Attachment descriptions are required for AI organization; metadata, not file contents, is sent.
- Explicit memory is committed with its response and retrieved across topics. Removing a remembered fact excludes its original exchange and fact from future context; the visible transcript is retained, and other approved messages that separately contain that information are unaffected.
- File and credential references resolve to existing authorized records, and filenames remain secondary to descriptive titles. New replies use a planning request followed by a streamed natural response, which increases model calls and may increase latency.
- Existing Vault, ID, encrypted transfer, CloudKit, account, settings and prior icon assets remain. Face ID transitions share one authorization flight and wait for foreground without extending authorizations across background/workspace/session changes.

## Verification
- 161 Python regression checks discovered: 143 passed; 1 failure due to missing clang, 12 errors due to missing Swift/Swift compiler, 5 skipped because toolchain/runtime unavailable. The last successful source-level test run is not an iOS build.
- Added a Swift runtime fixture for legacy decoding, interleaved topics, memory opt-in, valid/invalid AI indices, and bounded storage; it needs Swift to execute.
- Supplied baseline archive's ZIP central directory was incomplete; 829 local-file entries were recovered and CRC/length verified. The prior cumulative patch was separately extracted normally and overlaid.
- Native acceptance still required on macOS/Xcode: clean build, existing-data upgrade (without resetting data), repeated Pass/Vault/ID navigation, Face ID success/cancel/background, search/topic jumps, offline network error, real connected-provider planning/streaming, photo/document/card save and retrieval, remember Ali's birthday then ask after unrelated turns/relaunch, lock/reveal/copy, import/export, cloud sync and locale/accessibility. This environment has no Xcode, Swift or clang, so no claim of a successful native build, TestFlight upload or crash-free device run is made.
- Privacy text changes are drafts only; verify consent and provider integration before a production release.
