# Kelvin Agent Studio — Block 02: Engineering Workflow

> **Unified 0.4:** manual installation and preflight commands below are historical. Use [KELVIN-UNIFIED.md](KELVIN-UNIFIED.md) for the current one-bundle build and app-managed setup. Do not migrate or reauthenticate OpenClaw to connect the unified app.

This is a cumulative source update (Block 01 + Block 02). It does not install a second OpenClaw, change the working Telegram channel, copy credentials, enable general shell tools, update the Gateway, or build a native macOS GUI. The existing Agents WKWebView receives a small Engineering panel; upstream Grok Bots components stay intact. Block 03 is the native macOS app and animated floating windows. The worker is a foreground, locally started process that can continue while iOS is disconnected; it is not an installed daemon, and the Mac must stay awake and logged in.

## Acceptance gates

1. Read `OPENCLAW-STUDIO-01.md`. Run its preflight, create two Studio agents in the existing Agents UI, confirm both actually answer using the existing authorized GPT model and that Telegram is unchanged. Claude, Gemini and Codex models are not selected; no fallback is configured. The existing provider connector may internally use a native/Codex OAuth harness. This does not convert a consumer ChatGPT subscription into a general API, and access is subject to the provider and installed Gateway. Check real model/auth contract locally; do not bypass access restrictions.
2. This is a new source checkpoint. Linux tests mock the Gateway and Mac command execution. No real Mac, OAuth, model call, simulator, Apple SDK, pnpm dependency-backed build or device installation was available. Do not skip live acceptance.
3. Run as the ordinary logged-in Mac owner, never root. Use an existing supported Xcode/iOS Simulator, sufficient disk space, Python 3.9+ (3.11 recommended), and a **dedicated test-only iPhone simulator** with no personal accounts, credentials, payment data or real transactions. The project currently requires iOS 26.0 and includes llama packaging and Cupertino asset build phases. The Intel Mac/Xcode/runtime combination and dependency architecture must be verified; no automatic upgrade or lowering deployment targets. Do not use a physical iPhone or the production environment for this workflow. Ensure the test app has no production credentials; simulator snapshots and selected source code are sent to the existing remote ChatGPT provider. Raw PNGs, JPEGs, model replies, audit JSON, diffs, worktree and logs stay under the private Studio directory on Mac, but Gateway/provider retention of submitted images/context applies too.
4. For initial test, commit the exact repository version you intend to test, with a clean working tree and no sensitive source in selected files. Xcode builds run trusted project scripts, Swift package dependencies and generated app code as your user. A Git worktree is change isolation, **not** an OS security sandbox; do not run untrusted projects or approve generated code that has not been inspected. The worker cannot prove generated Swift is benign or that the running app is safe. No automatic merge, push, commit, release, deployment or rollback. Full local disk/network isolation requires a separate OS account/VM or other host controls, not merely this script.

## Setup from repository root

```sh
A="Kelvin/MacRuntime/MultiAgent/AgentsUI"
STUDIO="$HOME/Library/Application Support/Kelvin/OpenClawStudio"
python3 "$A/openclaw_adapter.py" --home "$STUDIO" preflight
sw_vers
uname -m
xcodebuild -version
xcrun simctl list devices available
```

Rebuild the existing Agents frontend in a fresh build directory using `prepare.py` as in Block 01. Restart **only the Kelvin Agents UI server** with `--backend openclaw` and the same dedicated private HTTPS origin/pairing home. Do not revoke existing pairing unless needed. Do not restart the existing OpenClaw Gateway or Telegram. The Engineering panel is supplied by the paired UI server, so an iOS binary rebuild is not needed solely for this UI change if its existing WKWebView host is present.

## First job: two agents, one simulator, one small UI surface

Create two agents in Kelvin: Design Engineer (prompt: visual UI reviewer; report only observed issues), Swift Engineer (prompt: minimal SwiftUI changes, preserve behavior). Both must use an available, already authorized OpenAI GPT model. Designer's exact model catalog entry must explicitly declare `input: [text, image]` (or equivalent list including `image`); otherwise execution stops rather than using a different vision model. The current CLI transport passes bounded JSON through `gateway call`; each JPEG is capped at 38 KB so a before/after pair fits within a conservative command-line argument budget. Original PNGs are retained; low-resolution images may miss detail. Unknown RPC contract, image size or provider errors fail closed. Model capability metadata is not proof of a successful real call.

Get the IDs of the two agents from the local Studio registry (no tokens are printed):

```sh
python3 - "$STUDIO" <<'PY'
import json, pathlib, sys
p=pathlib.Path(sys.argv[1])/'openclaw-studio.json'
for a in json.loads(p.read_text())['agents'].values():
    if a['state']=='ready' and not a.get('archived'):
        print(a['name'], a['id'], a['model'])
PY
```

Optional route JSON (coordinates are owner-recorded idb taps in the chosen Simulator's coordinate system, not model-generated). With no route file the workflow checks the launch screen only. Each checkpoint relaunches the same app and replays the listed taps from launch; choose deterministic test screens and wait for loading. For multiple taps, an existing verified `idb` installation is required. The worker never installs it. A coordinate route may become stale when the layout changes; verify actual screen in screenshots, do not assume route name proves navigation. Use only reversible test actions and no credentials. Example structure (illustrative coordinates, replace with actual ones):

```json
[{"name":"launch","taps":[]},{"name":"second-screen","taps":[[100,200]]}]
```

Create a job locally. Replace the three placeholders with actual IDs. Select only existing UI Swift files relevant to the goal; 1–6 files, max 65 KB total. Supported scopes: selected visual `Kelvin/App` files (`KelvinDesign`, `KelvinForma`, `KelvinMessageLayout`, `KelvinMessage`, `KelvinDrawerPhysics`, `KelvinDrawerShell`, `KelvinLaunchMark`) or Swift files under `Kelvin/Interface/Sources`. This block does not edit the web Agents TSX itself through the workflow, the core, CI, auth, build scripts, project settings, entitlements, or other repo paths. For the WKWebView Agents page, visual inspection is possible, but this version cannot edit its TSX/CSS or the integration bridge through the workflow. Do not approve unrelated Swift edits. The example below is a small native visual task, not a claim that the named file controls every screen.

```sh
python3 "$A/engineering.py" --home "$STUDIO" create \
  --repo "$PWD" --udid YOUR-SIMULATOR-UUID \
  --designer kelvin-studio-YOUR-DESIGNER-ID \
  --developer kelvin-studio-YOUR-DEVELOPER-ID \
  --goal 'Review launch screen spacing; preserve functionality' \
  --file Kelvin/App/KelvinDesign.swift \
  --iterations 2 --authorize-test-build-and-model-data
```

The explicit flag authorizes the trusted baseline build and transmission of selected test screenshots/source to the already connected provider. `--route /absolute/path/to/route.json` is optional. Creating the job prepares a detached worktree from the committed revision. No code is edited and no model call happens until start. Record the returned job ID.

From the same Mac, start the worker in its own Terminal:

```sh
python3 "$A/engineering.py" --home "$STUDIO" watch
```

On iPhone open Agents → Engineering, select the prepared job, tap Start. The worker performs baseline build/install, route playback and screenshots, Designer audit, and Developer patch proposal. The report is shown in Engineering; full artifacts are stored privately on Mac. Pause is cooperative at a stage boundary; Stop requests exact model run abort or terminates a tracked local process group, but may not instantly stop all external processes. For a single-job command instead of watch, use `run JOB_ID`; `advance JOB_ID` does one stage. Do not launch both workers concurrently. A global worker lock protects Simulator and build execution; only one active engineering job is allowed. The selected agents are reserved against chat send, model/profile change or archive until the job terminates; normal Kelvin and Telegram remain separate.

## Review and approved build

```sh
python3 "$A/engineering.py" --home "$STUDIO" inspect JOB_ID
```

`inspect` prints the private job directory and the exact plan SHA256. Inspect `proposed-N.diff` and corresponding `plan-N.json` in that directory, where N is the current round (starts at 0). Read all proposed source changes, not just the model's description. Only approve when safe. The plan is checked again against its hash and each source file's original hash before application. Developer proposes bounded, unique exact-string replacements; no shell command from a model is executed. If a model sends malformed JSON, unknown file, ambiguous anchor, or unsupported output, the job fails safely without automatic retry. A successful patch is retained as `changes-N.diff` (cumulative diff from original commit).

```sh
python3 "$A/engineering.py" --home "$STUDIO" approve JOB_ID --sha256 EXACT_HASH_FROM_INSPECT
python3 "$A/engineering.py" --home "$STUDIO" start JOB_ID
```

If watching, Start can also be tapped from iPhone after local approval. The worker applies approved changes only in the worktree, builds the simulator candidate with two Xcode jobs, relaunches each configured checkpoint and submits paired before/after screenshots plus the prior report to Designer. Repeats only up to the configured 1–3 rounds, with a fresh local approval per round. Completion means no further **visible issues reported** in the configured images, not full functional coverage, pixel-perfect equivalence or a validated release. No native XCUITest target is added in this block. Route replay is fixed, not autonomous full desktop exploration. Animation and transient keyboard behavior need dedicated test scenarios and manual or future UI automation.

## Recovery and operational boundaries

- `list`, `inspect JOB_ID` are read-only; `pause JOB_ID`, `stop JOB_ID` request controls. `resume JOB_ID` is local only; then `start JOB_ID` with watch or `run JOB_ID`. Stop with no watch is recorded as a request until `advance/run/watch` processes it. Paused jobs reserve their agents until resumed/stopped.
- `failed`, `stopped`, `needs-review`, `no-changes`, `completed` are terminal. A crashed running stage or lost RPC receipt is ambiguous and never automatically re-submitted. Inspect logs, original Gateway and job `activeRun` locally. `abort-run JOB_ID` is local-only and checks exact run termination; it does not guess or alter other runs. If an interrupted job has no activeRun, first verify that no old Xcode, simulator-control or worker processes remain, then use `abandon JOB_ID --confirmed-no-local-processes` to retain artifacts and mark it stopped. No automatic destructive reset. Do not delete unknown Gateway sessions or other agents.
- Original checkout is not edited or merged; Git worktree creation changes only Git administrative metadata. Generated candidate files and build products remain local; explicitly review and merge the diff yourself. To remove an inactive worktree, use `git worktree remove` yourself after preserving wanted changes; this worker never automatically deletes it. The test simulator app may remain installed. Never erase a device from this workflow.
- No continuous screen recording, global Accessibility, arbitrary terminal, agent-to-agent freeform tool execution, automatic publishing, daemon installation or macOS overlay in this block. It uses a deterministic local handoff between two separate chat-only specialists, not a third model orchestrator. Existing provider model quotas still apply; internet is required. The UI only exposes authorized job summaries, structured audit/plan descriptions and control markers; it does not accept remote repository paths, code, shell commands or approval hashes. Screenshots and source are not served to mobile.

## Tests and references

`python3 -m unittest test_engineering test_openclaw_adapter test_ui` from AgentsUI; `python3 -m unittest test_team test_manage` from MultiAgent. Tests exercise fake Gateway model receipts, vision gate, workflow end-to-end, patch hash/allowlist, stop, pause, failure, reservation, bounded iterations and original facade security. TypeScript transpile syntax check is not the full typecheck/build.

Official references: https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference ; https://developer.apple.com/library/archive/documentation/IDEs/Conceptual/iOS_Simulator_Guide/InteractingwiththeiOSSimulator/InteractingwiththeiOSSimulator.html ; https://docs.openclaw.ai/gateway/protocol/rpc-session-control ; https://docs.openclaw.ai/gateway/protocol/handshake ; https://fbidb.io/idb/guided-tour/ .
