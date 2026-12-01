# Kelvin Instant Learning Core — Block 01 (historical checkpoint)

**Superseded by [Blocks 01 + 02](BLOCK-02.md).** The details below document the first candidate, not the current cumulative release. Use the new manifests and acceptance instructions.

Base: `kepler-kelvin-main 6.zip`. This is a source overlay for the existing local MacRuntime, not an automatic TestFlight update, signed binary, or final accepted release. Block 02 (adaptive repair, continuous learning, composition, automatic suggestions) is deliberately excluded. No UI, OpenClaw, backend, entitlements, iOS target, model policy, or existing data migration was changed.

## Implemented source

- Timed, opt-in macOS event tap for demonstrated clicks and ordinary text entry in supported AX controls. Safari must be on one specified HTTPS host; native scope: Finder, TextEdit, Xcode. Captures only semantic roles and fingerprints, not coordinates, raw key strings, screenshots, or clipboard. Input Monitoring and Accessibility are required. The helper does not grant these permissions itself. The recording is local and runs for 5–120 seconds after a five-second preparation interval. App change, unsupported actions, tap interruption, or unidentifiable controls discard the capture.
- Local compiler for one demonstration, and comparison of two demonstrations with the same action/role structure. Differing target fingerprints become explicitly selectable recorded variants; correlations between steps are retained. No invented target, extrapolation to unseen UI, or LLM required. Initially empty text fields become runtime parameters; entered values from demonstrations are not stored. A second demonstration invalidates approval of the prior revision. This is procedural learning, not neural weight training.
- SQLite skill registry, explicit revision approval, local confirmation for each replay, a separate execution journal, no automatic retry/resume after uncertain effects. Semantic matching by role, hashed identifier or label and context, with unique match enforced at execution. Browser path (not query or fragment) participates in the fingerprint. No screen-coordinate fallback. UI controls can change their semantics; execution stops on no match or ambiguity.
- Replay verifies that a distinct final marker was absent before the run and uniquely present afterwards. Ordinary text input is acknowledged only after local AX readback. A marker is evidence of the specified UI state, **not** proof of an external transaction, correct financial amount, deployment, or successful payment. User review is mandatory; do not teach irreversible or production-changing processes with this candidate. UI changes and user interaction during replay may have side effects. No rollback is implied.
- Existing local chat supports `/learned` and `/learned NAME` for discovery and a confirmation plan; actual capture/replay is a local interactive terminal operation. No new remote control route and no external-model fallback for these commands.

## Important limits

This is deliberately not arbitrary computer-use autonomy. AX must expose stable identifiers or labels and enabled actionable controls. Drag/drop, scrolling, hotkeys, clipboard/paste, Return/submit via keyboard, secure inputs, browser chrome, cross-origin frames, native menus outside focused windows, arbitrary websites without usable AX, and cross-app or cross-host workflows are not supported. During capture, a click's target is selected from AX at the moment of the event; uniqueness is checked independently at replay, not guaranteed during the tap. Fast transitions can interrupt capture. Large/incomplete AX trees abort rather than use partial matches. Ordinary fields must initially be empty; type manually, no paste or shortcut. The user supplies replacement text privately at replay. Unknown or custom credential controls may not be recognized as sensitive; never teach login, secrets, authentication, payment, or personal sensitive data. AX metadata is processed transiently locally; field emptiness and readback are checked in memory. Stored SHA-256 fingerprints are pseudonyms, not encryption or guaranteed anonymity. The existing local DB permissions protect them from other users; an attacker with your local account may obtain them. A native helper crash or OS permission change can interrupt recording or replay. A capture timer is not a guarantee of capture performance. No accuracy or latency guarantee before real testing.

## Apply and verify source

Use `base-manifest.json` in this directory to compare preimage hashes before copying files from this archive. `check-base.py` accepts the target checkout and manifest. The existing automatic unpack workflow does not enforce preimage hashes; do not rename the archive to `kelvin-update-*` or upload it to the auto-unpack pipeline as an accepted release. Merge only into the matching snapshot; do not overwrite a newer MacRuntime. For other concurrent interface changes, the overlay does not touch any app interface files.

```sh
python3 docs/instant-learning/check-base.py /path/to/target-checkout --manifest docs/instant-learning/base-manifest.json
```

Run from a checkout after applying the overlay:

```sh
python3 -m unittest discover -s Kelvin/MacRuntime/tests -v
bash Kelvin/MacRuntime/verify-mac.sh
```

Fresh Mac install: follow `Kelvin/MacRuntime/README.md`, `python3 Kelvin/MacRuntime/install.py` now installs `learning.py` as well. Existing install: follow the documented manual backup/pause/bootout procedure; rebuild the helper, replace only reviewed changed modules `kelvin_runtime.py`, `autonomy.py`, add `learning.py` and install rebuilt `kelvin-computer` with existing private file permissions. Do not rerun the fresh installer, reset DB, change LaunchAgent identity, or modify OpenClaw. Recheck permission grants after rebuilding/signing. A stable signed identity is needed for distribution. Do not disable macOS security controls.

## Reproducible non-production macOS acceptance

`fixture.html` is a self-contained fake workflow, with no network requests or external dependencies. Host it only on an authorized test HTTPS origin and open that URL in Safari. Replace `test.example.org` below with the actual exact host. No hosting or live Mac execution was performed for this source delivery.

```sh
R="$HOME/Library/Application Support/Kelvin/MacRuntime/kelvin_runtime.py"
python3 "$R" native permissions
python3 "$R" learn-record fixture first --app safari --host test.example.org --seconds 25 --confirm
# Switch to Safari in five seconds. Click Alpha, click empty field, type sample text,
# click Preview, leave pointer on the new Alpha complete button until timeout.
python3 "$R" learn-show fixture
# Reset fixture manually. Record Beta with the same sequence; point at Beta complete.
python3 "$R" learn-record fixture second --app safari --host test.example.org --seconds 25 --confirm
python3 "$R" learn-show fixture
python3 "$R" learn-approve fixture --revision 2 --confirm
# Reset fixture manually before replay. Enter NEW non-secret text at prompt, switch to Safari.
python3 "$R" learn-run fixture first --revision 2 --confirm
python3 "$R" learn-history
python3 "$R" chat '/learned fixture'
```

Acceptance requires each real native capture, two-variant compilation, replay with a new parameter, correct variant and visible fixture state, and refusal on a duplicate target, missing marker, wrong origin, or interruption. For one-shot replay use revision 1 after one capture, approve it explicitly. For removal, `learn-delete fixture --revision 2 --confirm` deletes the skill but retains minimal run history. Linux cannot run the macOS native test; approval of this release is outstanding.

## Verification performed in Linux

- Existing 49 Python tests + 30 new Python tests (simulated native adapter): 79 passed.
- Swift frontend syntax parse for `ComputerControl.swift` and `InstantLearning.swift` passed; no Apple SDK type-check, signing, or actual event tap execution.
- Build shell script syntax and overlay preimage checks performed. No production services contacted, no user data or credentials included.
