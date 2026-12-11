# Kelvin Native UI 7.1 — cumulative corrective update

Base: main 20 + all files of Native UI 7.0. Supersedes 7.0's custom bottom bar integration; includes Forma 6.0, Composer 6.1 and the 7.0 account restoration changes.

- Restore original system TabView with three labeled tabs; remove custom bottom overlay. Preserve keyboard/focus behavior and nested page tab visibility. Composer owns only its own bottom inset.
- Drawer: chat button is intrinsic to text with a small inset; remaining row and scroll background dismiss; active checkmark is not a full-width hit target. Use a full-width bottom fade extending into the physical safe area, replacing clipped menu-local rectangle. Disable explicit opening/closing haptics and use neutral search symbol. Preserve gesture physics and existing chat deletion/context operations.
- Vault: original wordmark plus passwords subtitle, one system toolbar menu for four types, search before summary, smaller security summary, equal minimum category tile heights with two-line label space, simple empty state, no duplicate add button. Use existing guarded secure editor and document importer; no data migration. Local text search uses titles and metadata only. Explicit keyboard Search submits existing guarded semantic search; no automatic network requests per keystroke.
- Main avatar component 70 -> 84 pt (+20%); header 130 -> 144 pt. Preserve original renderer and animation.

## Device acceptance (requires iOS / Xcode)
1. Three native glass tabs with labels, composer above them, keyboard show/hide, nested page navigation.
2. Open/close drawer by button, edge and middle swipe in all root tabs. No explicit haptic. Tap title to open, blank beside it or below list to close. Long-press title for actions. No horizontal seam beneath floating buttons; verify light/dark mode, keyboard and iPhone safe area.
3. Vault: test locked and unlocked states, each Add menu item, search typing/clear/submit/cancel, document import, deletion, Face ID and cloud-enabled mode. Verify no secret leaves device through the local filter.
4. Verify avatar +20%, header does not cover first message, model menu, persona settings, speech and dictation. Verify connection restore after force quit.

Linux syntax and portable tests are not an iOS build or visual/haptic acceptance.
