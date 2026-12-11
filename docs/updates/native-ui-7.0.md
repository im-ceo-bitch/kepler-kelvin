# Kelvin Native UI 7.0 — cumulative update

Base: kepler-kelvin-main 20 + kelvin-update-forma-composer-6.1.

- 44 pt circular navigation actions using public iOS 26 Liquid Glass; 22 pt SF Symbols; soft haptics. Search inputs use a UIKit UITextField's native whileEditing clear control inside a SwiftUI glass capsule; settings keep system searchable.
- Sidebar uses original KelvinWordmark, three primary rows (24 pt semibold), pinned and ordinary chats, selection outline checkmark, bottom search/new-chat controls. Search opens a focused field. No archive action or archive browser. Historic regular archived chats are listed and restored to active on open; local-only private histories remain read-only. Archive storage fields remain for compatibility with historical snapshots. Delete and delete-with-context continue to use the existing guarded/tombstone-aware engine.
- Root NavigationOverlay accepts horizontal leading-to-trailing drags anywhere on the three root screens, preserving existing display-link physics; root/keyboard visibility guards protect nested back and typing. Actual gesture arbitration requires device testing.
- Existing library KelvinGlassTabBar is wired into app root; three routes, invisible track, no captions. Native tab bar is hidden; actual Liquid Glass morph and safe-area layout need iOS testing.
- Existing OAuth tokens remain in the per-Kelvin-ID Keychain. Catalog + selected model + context limits + consent state are stored in a separate Keychain item, validated against subject and client ID. Cold start restores cache, auto-renews expiring access tokens, refreshes catalog without a synthetic chat message. First restore of old credentials may require a network request. A revoked grant requires consent again. No token refresh/connection is guaranteed indefinitely by the upstream service. Cached selection is not proof of current remote availability; requests still require a valid access token. Transient network failures do not erase the cache.
- Header uses the actual account catalog in a native SwiftUI Menu; selection saved locally; management sheet separate. Former model unavailable -> choose first eligible catalog model. No new backend, endpoint, or signing settings.
- Forma 6.0 and NativeComposerKit 0.4.0 from 6.1 retained.

## Validation

Portable snapshot/navigation assertions, existing mobile SIWC contract and local HTTP fixtures, NativeComposerKit tests, Forma and settings-memory tests, Swift parser and repository unpack script. Linux cannot compile SwiftUI/UIKit or access a real iOS Keychain or verify the user's OpenAI consent. TestFlight is required for visual and live-auth acceptance.

## Device acceptance

1. On iPhone, open all three tabs; compare circular navigation buttons with 44 pt Vault reference. Confirm three icon-only tabs and no visible track. Tap each tab, verify animation and no composer overlap.
2. Swipe from center/left/right on each root. Reverse mid-gesture; vertical scroll remains functional. Nested settings back and keyboard selection must not open drawer.
3. Sidebar: wordmark, bold Kelvin / Kelvin.passwords / Kelvin ID, bottom New chat and search, no archive entry, active chat without fill. Long-press chat, rename/pin/delete; test both deletion modes and verify retained independent memory/Vault records.
4. Vault search: type text, native clear button, tap clear. Semantic search can be submitted and cancelled, no secret values in search transport.
5. After initial ChatGPT consent and model retrieval, choose a nondefault model, force quit, relaunch, send a message without manual connection checks. Repeat offline/online and after token expiry; use a separate test account to check account isolation and revocation.
6. Recheck Forma animation, user-created persona persistence, ordinary dictation, protected input and attachments.
