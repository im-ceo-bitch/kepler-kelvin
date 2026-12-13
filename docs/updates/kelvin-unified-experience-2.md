# Kelvin Unified Experience 2.0

Cumulative overlay against `kepler-kelvin-main 9.zip`. Includes Connected Mail 01 and configured Google iOS client, so apply this archive alone, even if earlier Connected Mail patches were not applied. Does not replace CI, backend, cryptography or entitlements. Microsoft credentials are not configured.

## Changes
- Kelvin Pass: clean welcome, hide native scroll-edge fade on transcript; keep system navigation and composer. Document actions now use the existing + menu and authenticated document sheet. No new model access.
- Vault: search, existing workspace switcher, real credential and document categories (photos/all files), local favorites and recent accessed credentials/recently created files. Favorites store only record UUIDs scoped to account and workspace, on device. No new payment card/passkey types or discovered account placeholders; these require dedicated data models and Discovery Engine.
- Kelvin ID: profile first, black wallet, two equal capsule actions (vertical at accessibility text sizes), visible Kelvin Intelligence card and actual route, grouped storage/privacy/preferences/project/legal cards, project info last.
- App icon: existing black Kelvin Passwords wordmark image becomes primary light/dark/tinted asset. Splash: same black background and animated brand wordmark, without lock.
- App switcher: removed explicit background/inactive privacy covers. iOS may now show application content in recent apps. Authentication, expired-session protections, secret concealment, background cancellation and protected data cleanup remain active. iOS controls actual snapshot timing.
- Navigation: restrict drawer opening to leading 24 pt and preserve existing bottom gesture exclusion.

## Verification
32 repository Kelvin regression tests, 6 localization resource tests and the portable OAuth contract passed on Linux. Swift syntax parsed; Apple SDK type-check, signing, real Google authentication and on-device layout are not available here. 15 locale dictionaries include new favorites labels. Test existing data, dark mode, long translations, and iPhone/iPad sizes before public release.

## TestFlight check
1. Commit a single `kelvin-update-unified-experience-2.zip` to root. Check the Unpack workflow's applied commit, then start TestFlight from that commit; confirm the actual version/build on device.
2. Kelvin Pass: no page-wide edge blur; plus menu contains document actions and opens existing authenticated flows; test keyboard, scrolling, tab navigation, side-menu gestures.
3. Vault: search, switch workspaces, filter each category, mark/unmark favorites and restart; verify existing records and documents still open.
4. Kelvin ID: profile first, two readable wallet buttons, Intelligence card immediately after them, grouped settings and project last. Tap Connect mail and select the configured Google test account. No broader scopes are requested.
5. Verify app icon and splash wordmark; switch apps on each tab. If optional Face ID is enabled, existing reauthentication still applies. Verify no artificial privacy cover during ordinary switching.
