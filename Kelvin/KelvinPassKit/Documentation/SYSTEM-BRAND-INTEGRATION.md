# Block 09 — Kelvin System & Brand Integration

## Apple host integration

- Exported UTI: `com.kelvin.ac.kelvinpass`; extension `kelvinpass`; MIME `application/vnd.kelvin.pass`; conforms only to `public.data`.
- CFBundleDocumentTypes registers the app as Viewer with Owner rank. Opening in place is supported for **read-only** coordinated access. No original file is modified. The existing legacy `.pass` type remains importable via the wallet picker, not newly claimed as a system-wide document handler.
- Two bundled PNG document marks (320 and 640 px) and an asset catalog mark are registered. iOS may choose its own representation; physical-device confirmation is required. No icon includes data from the file.
- `KelvinIdentityGate.onOpenURL` filters file URLs; the existing OAuth callback is untouched. A single pending request is staged in memory, with security-scoped coordinated access and the existing 50 MiB maximum. Structural validation is not authentication. No auto-import, filesystem write or decrypt takes place on receipt. If authentication/login is required, the pending encrypted request waits until the app host is available. The user may use the existing local-account flow.
- The host presents a confirmation and uses the current workspace and existing authorization machinery before routing to the locked protected viewer. The viewer still requires a correct password or available recovery key, and the separate import review is required before writing records to the Vault. Closing, going to background, account changes, protected-data loss and workspace changes invalidate applicable pending work and the viewer. OAuth links do not enter the file handler.
- Files renamed to other extensions can be opened through Kelvin's file picker; OS-level association is deliberately limited to `.kelvinpass`.
- No Quick Look extension is embedded: the project currently has only a signed application target. The system may show a generic/brand file representation; Kelvin's in-app locked viewer is the safe preview. No app-provided system plaintext preview, thumbnail, or decrypted file. A custom Quick Look extension requires separate provisioning and verification, and is deferred rather than inserted into this unverified Xcode build.
- No separate macOS target exists in the supplied project. The Swift package supports macOS, but Finder registration and macOS UI are not delivered or verified by this block.

## Brand materials

`docs/kelvin-technologies/` contains a self-contained responsive bilingual (English/Russian) page, CSS and document mark; it uses no external libraries, uploads, network scripts or decryption. Integrate this directory into the actual website when its repository is available. It is not deployed by the ZIP workflow. The app's technology page and locked viewer use the new mark. The page correctly states the v1 scope, visible metadata, credential loss consequences, and possibility of compatible decoders.

## Verification on Apple before release

1. Archive unchanged app target with the existing distribution profile. Inspect built Info.plist for both UTI and document-handler declaration and ensure both PNG resources are copied. Confirm no additional target or entitlements are needed.
2. Open a synthetic `.kelvinpass` from Files, iCloud Drive, AirDrop and Mail on iPhone and iPad, in both warm and cold launch. Confirm OS association/icon, local/remote account gates, and cancellation. Test a provider file that is not yet downloaded; system may require connectivity to fetch it, even though cryptography is offline.
3. Verify correct and wrong passwords, recovery/no recovery, malformed file, over-limit file, closing mid-read, lock, background and account switch. Verify original file is unchanged and no record added unless import is explicitly confirmed. Open renamed files through the in-app picker. Inspect system preview and app-switcher snapshots for no secret values.
4. Verify legacy `.pass` picker import, sharing via the previous encrypted export path, all 15 UI locales, Dynamic Type and VoiceOver. Confirm existing OAuth callback and tabs still work.
5. Future separate work: signed static-only Quick Look extension if required, macOS target and website deployment. Do not claim OS behavior before physical testing.
