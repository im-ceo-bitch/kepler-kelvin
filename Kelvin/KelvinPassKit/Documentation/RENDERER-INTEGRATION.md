# Block 03 integration contract

Base: user-provided `kepler-kelvin-main 6.zip`, commit `8c6c91002cc5688316cc3874c3c5e68eec23cb33`; cumulative Block 02 overlay. The existing Xcode local package reference is unchanged. The only application file changed relative to Block 02 is `Kelvin/App/KelvinApp.swift`, adding `AppState.openKelvinPassPresentation`. The native renderer lives within the package, so there is no extra Xcode file-list edit. No fourth tab, no enabled test screen, no replacement of existing `.pass` wallet UI, no database, AI, CloudKit, entitlement, workflow, Info.plist or bundle ID changes.

## Author and seal

```swift
let authored = try document.withInterface(KelvinInterfaceSchema(
    header: .summary,
    sections: [
        .init(source: .favorites, layout: .grid, sort: .newest),
        .init(source: .kind(.account), sort: .title),
        .init(source: .remaining)
    ]))
let bytes = try await appState.sealKelvinPassDocument(authored, password: password)
```

`document` must be the approved lossless data mapping; real Vault export is not enabled yet. Existing `.pass` archives still use existing legacy import/export and separate authentication. Do not move old bytes into the new format by renaming.

## Open and display (trusted host, Block 05)

```swift
let presentation = try await appState.openKelvinPassPresentation(bytes, password: password)
```

Or supply `recoveryKey:` instead of `password:`. AppState uses existing device owner authentication, transfer epoch/session checks and detached crypto/index creation. AppState does not retain the returned plaintext snapshot. Host must validate the session again on its own privileged actions.

The host presents `KelvinNativeRenderer(presentation:onLock:onCopy:onReviewImport:)` inside a dedicated presentation surface, with `.id(unlockSessionID)` using a fresh UUID per successful unlock. `onLock` is required: dismiss viewer and release snapshot and credential state. If `onCopy` and `onReviewImport` are omitted, no corresponding buttons appear. Copy receives the whole field only after explicit reveal and tap; host rechecks authorization, uses local-only expiring clipboard and provides feedback. Review import receives IDs, not an automatic storage mutation; host verifies IDs and shows a confirmation before atomic merge. The host must additionally invalidate/dismiss on session expiry, identity changes, screen capture policies and app background; `.privacySensitive()` is not an absolute screenshot blocker. No raw preview of an encrypted document is exposed from the renderer. It displays the authenticated document after credentials are accepted; the locked/unlock/error screens and file picker belong to Block 05.

## Native UX and localization

SwiftUI NavigationStack, native cards/section navigation, list/adaptive grid, nested categories, local search, field masking, manual reveal/hide, bounded text pagination, optional selection/review and host copy, secure lock callback, Amethyst accent with light/dark system backgrounds. Uses inherited environment locale/direction; package resources supply 28 strings in the 15 locales present in the supplied repository: ar, de, en, es, fr, hi, id, it, ja, ko, pt-BR, ru, tr, uk, uz. Language resource completeness is tested; native-language review, layout and accessibility testing still required. Package declares iOS 16+/macOS 13+; actual app targets only iOS/iPadOS 26. No macOS application target created. Existing Liquid Glass tab bar is untouched; document-level navigation uses native platform bars.

## Remaining release gates

1. Run `swift test` on Apple hardware to compile SwiftUI and execute the conditional Apple construction smoke test. Linux excludes SwiftUI. On the actual repo run an Xcode simulator build and then on-device interaction tests.
2. Block 04: preserve actual VaultItem field UUIDs, optional metadata, date precision, workspace scope, migration and document management; do not silently flatten or discard fields. UI actions must not be exposed until transfer dependencies work.
3. Block 05: complete document picker, unlock UX, errors, lifetime/reauthorization and copy policy; test background/foreground, dismissal, lock, large values and accessibility on device.
4. Block 06: selection confirmation and lossless atomic import/export. Block 09: registered file type, icon, safe system previews. Block 10: independent security audit, on-device test, localization review and App Store quality.
5. Apple Argon2 vendor dependency is unchanged from Block 02 and not bundled. PBKDF2 portable profile remains explicit; no silent fallback. Do not ship production exports until cross-device profile and security gates approved.
