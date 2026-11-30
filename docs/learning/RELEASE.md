# Kelvin Intelligence — Block 02 / Learning

Integration candidate for the native application. Base: `kepler-kelvin-main 6.zip` plus the previously issued Block 01, CloudKit, native motion, DYLD, build-phase and lipo overlays in their order. Only files changed for Learning are delivered. No changes to project.pbxproj, provisioning, app ID, entitlements, CI workflows, backend, native llama packaging or drawer/splash assets. The base must already include those prior updates. Do not apply this on an older checkout without reviewing the differences.

## What is implemented

- Local experience journal: recent execution metadata for native local tasks (including CSV reconciliation, read-only GitHub observations and contacts searches), without copying user inputs, output or credentials into the skill ledger. Remote reply text is not evidence of execution.
- Kelvin Skill Protocol v1: bounded declarative text/data pipelines composed of a compiled allowlist of 30 operations. Maximum 8 steps, 100 KB per input/intermediate/output, no arbitrary code, shell, filesystem, Vault, network or provider calls from the pipeline executor.
- Thirty tested workflow presets. These are available workflows, not skills that a user has already acquired.
- Example-based local program synthesis: search all supported one-step and distinct two-step combinations against two training examples and a separate validation example. Ambiguous candidates require selection. No identity-only hypothesis and no arbitrary-code generation. The examples stay transient in this screen.
- Automatic candidate acquisition after an actual successful local execution, independently re-run against fixed operation fixtures. Two distinct successful inputs, explicit approval and activation are required. The journal must retain the first example until the second is recorded. Reuse accepts new input and never calls an LLM. Acquired revisions are isolated by workspace; activation, retirement, restoration, revocation and stale-task invalidation are transactional. Failed or fabricated results cannot become learned skills.
- Persistent SQLite encrypted ledger integrated with the existing DataCipher and existing local task state machine, without a second store. Production encryption is inherited from the existing AppleVault; tests use explicitly test-only reversible ciphers. The ledger stores only skill plans, evidence identifiers and execution metadata; the local task journal retains the actual task input/output as it did before.
- Native Activity integration: workflow builder, presets, learning from examples, skill revisions, actual counters and recent execution history. Existing task review/approve/cancel/retry controls remain the executor. Chat commands `/skill-catalog`, `/skills`, `/learn name op|op` followed by newline+input, `/skill name` followed by newline+input. Commands are routed locally, never sent to a provider; the existing local-only conversation policy applies. Learning commands do not produce Understanding memory candidates. No fabricated dashboard metrics.
- Portable plan codec (sorted JSON, versioned format), no imported approvals. The codec is not a full skill-library backup or cryptographic signature system. Spyder integration is out of scope.

## Manual acceptance on iOS

1. Update over existing app without deleting it. Verify memory, Vault, splash, drawer and existing conversation still work. Test 20 cold launches, clean install on another device and offline startup.
2. In Activity → Learning, choose `unique-build-errors`. Enter a sample `WARNING ignored\nERROR z\nERROR a\nERROR z` (actual newline characters). Prepare, approve and verify output. A candidate v1 should appear with 1/2 examples.
3. Run the same plan with different log lines. Verify 2/2 examples; activate explicitly. Prepare reuse with new input and approve. Verify result and reuse count. Repeat while external models and network are unavailable.
4. Teach another pipeline under the same name using two distinct inputs, activate version 2, restore version 1, revoke a version with a queued run. Confirm the stale task cannot commit. Switch workspace: no acquired skills or history should leak.
5. In Learn from examples, use three distinct inputs with expected trimmed lowercase results (e.g. `  A B  ` → `a b`, `  X Y  ` → `x y`, `  Z Q  ` → `z q`). Select a matching candidate, run two fresh approved examples and activate. A validation result is not proof for all unseen inputs.
6. Test a failed CSV input, interrupted task, app restart, and deletion of a local task. A failed attempt must not create a candidate; execution metadata remains after deletion. Only the existing local task journal stores example inputs. Chat commands store their message in the local-only conversation; deleting the task does not delete that chat message.

## Known limits / release gates

- Linux Swift builds and fixture tests do not verify Apple SwiftUI type checking, Apple SDK, AES-GCM keychain integration on a device, real code signing, TestFlight installation or actual iCloud synchronization. This candidate must pass native Xcode and device acceptance before declaring Block 02 complete.
- Acquisition is implemented for the bounded local workflow executor. Existing remote OpenClaw runs expose final replies, not authenticated tool traces; this release intentionally does not infer arbitrary GitHub/Cloudflare/App Store actions or skills from their text. Full general-purpose acquisition from verified remote tool traces and independent semantic evaluation are not implemented. No autonomous execution of external side effects and no model-weight training.
- Counts are finite: 500 learning tasks per workspace, 200 revisions, 256 recent attempt records, 30 operations. Retention caps and explicit task deletion are deliberate. Full export/import of a skill library and cross-device synchronization are not implemented. Older app versions cannot decode the new encrypted row type once Learning data exists; do not downgrade by reinstalling an old build over a learned database. Use a compatible build or a separately preserved pre-update backup.
- The published 95% success rate for all supported real-world tasks is not demonstrated by the synthetic test set. The fixtures are deterministic regression checks (300 operation cases and 300 preset cases, plus state, failure, cancellation and inference tests). No claim of general learning effectiveness is made.

## Reproduce

```
cd Kelvin && swift test --jobs 4
swift test -c release --jobs 4
cd Understanding && swift test --jobs 4
```

The existing TestFlight workflow only runs legacy portable checks and archives the native app; it does not automatically execute the new SPM suite. The workflow was deliberately not overwritten. Run the suite on the Mac or in an approved CI preflight before publication. Evidence logs included in this ZIP describe the checks actually executed in the Linux build environment.
