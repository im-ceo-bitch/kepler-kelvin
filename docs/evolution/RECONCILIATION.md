# Reconciled Major Intelligence candidate — 2026-11-30

Base: user-provided `kepler-kelvin-main 2.zip`, Git archive commit `bf2e36c3bba3fde34d8a5799fec0d404095be4de` (archive comment). Remote HEAD not verified.

Compared against cumulative candidate v2 and reconstructed predecessor. 207 current files, 116 candidate files: 76 identical, 28 candidate-only new, 8 changed only by candidate, 1 changed only in current (KelvinDesign.swift), 3 changed by both. Two textual merge conflicts manually resolved; FoundationIntelligence merged cleanly.

- KelvinApp: retain current vault-document/access methods and voice-language/humor/history in basic reply; preserve taught-intent routing and semantic learning.
- KelvinRoot: keep current Activity layout and Task tools sheet; add outcome review to completed remote-run cards; preserve semantic settings and cancellation when learning disabled.
- FoundationIntelligence: preserve improved local dialogue and extend command recognition for learning.
- KelvinDesign, Voice, Vault, Xcode project, all workflows and backend stay byte-identical. No deletion of existing files. 196/207 original files unchanged, 11 changed.

Fresh checks: Swift frontend parse of all app Swift files: exit 0; portable engine Debug: 102 tests, 0 failures. Release build did not finish within execution limit; no pass claimed. No Apple SDK build, on-device or iCloud checks. Existing evidence directories and acceptance-v2 are historical, not new acceptance results. Original Major Update blockers remain open.

This ZIP is a delta against the supplied current snapshot, not an installation-independent full repo. Before applying, extract outside checkout and run `python3 docs/evolution/check-merge.py /path/to/checkout` against the actual current HEAD. The automatic unpacker itself does not enforce this manifest; do not bypass preflight. Apply only on a review branch after checking HEAD; native Xcode and device acceptance remain mandatory. No workflow, backend or signing changes.
