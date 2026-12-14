# Kelvin Vault Experience 3.0 — Block 01

File Experience & Smart Navigation. Overlay update relative to the latest supplied repository (`kepler-kelvin-main 4.zip`, recovered local entries with CRC validation) plus earlier updates 06, 07, 08 and 10. The archive contains only the changed files for this block and localization resources based on Update 10. Apply after Update 10. No backend, database migration, AppIcon, signing, encryption format or workflow change.

## Implemented

- `KelvinFileIdentity` maps extension/MIME and Apple UTType where available to the six physical file groups, a colored SF Symbol and visible extension. Semantic categories are a separate filter; existing document categories are not migrated. `.kelvinpass` is identified by extension or canonical MIME.
- `KelvinFilePreview` reuses actual vault document bytes behind the existing authorization boundary, one decode at a time; ImageIO downsampling and an in-memory AVFoundation resource loader for video. No new plaintext disk thumbnail cache. Results require the same authorization epoch, workspace and active scene; clear view-local images on inactivity, protected-data loss, memory warning or disappearance. Unsupported files/codecs fall back to the format icon. The existing encrypted container still needs a full decrypted document buffer (up to 50 MB); no claim of streaming decryption or secure zeroization.
- Vault uses independent horizontal type/category capsules, combined filtering, name/date/size/type sorting and reverse order. Photo view defaults to grid; file view defaults to list; each preference is saved. File cards show filename once, extension and size; existing open, favorite, delete, protected sharing and Kelvin Pass rename remain reachable. The existing category mutation path is reused. Permanent delete controls are replaced by a menu with the existing confirmation dialog. The eight dashboard tiles and their existing actions remain.
- Search uses the system `.searchable` and `.searchToolbarBehavior(.minimize)` on the Vault navigation stack. No additional search tab. The system determines exact search placement, especially when a native tab bar is present. While search is presented the tab bar is hidden; the query is cleared on workspace/tab change, lock and background. Existing explicit search-by-meaning remains available; local filename/metadata search does not send files.
- Compact native workspace Menu lists only real spaces, with current selection. No new workspace creation or cross-workspace moves in this block.
- File identity reused in Kelvin Pass document cards, ordinary attachment row icons and document viewer fallback. Protected image/video transcript previews now use a fit-in-square 200pt shared component rather than the previous variable-size image card.
- Nine localized keys added in each of 15 language tables. Xcode project source membership updated.

## Verification

33 targeted unittest cases succeeded in the Linux environment; includes 18 executable Swift classification fixtures and 9 filter/identity assertions, existing localization, navigation, privacy and 100 MiB file-copy checks. All app Swift files passed frontend parsing. Xcode project plist lint passed. The existing unpack script is used to validate the overlay. These checks do not typecheck SwiftUI against Apple's SDK or exercise real ImageIO/AVFoundation on iOS.

## Required device acceptance before release

1. Build signed iOS 26 archive with Xcode. Launch all three tabs repeatedly; verify ID still opens and Mail Connect opens as before.
2. In Vault import PNG, JPEG, HEIC, GIF, MP4, MOV, PDF, ZIP, JSON, DOCX, XLSX and KelvinPass; verify actual previews for supported image/video formats, distinct icons and sizes, corrupt-file fallback, no duplicate filenames. Verify first frame and play marker for video. Test 50 MB document and rapid scrolling on older phone.
3. Assign a photo to Work and a PDF to Finance. Check type/category intersections, counts, reset, search, sorting and reverse order. Change list/grid settings and relaunch. Verify existing categories and files persist.
4. Tap native search, check keyboard focus, dismiss and recover tab bar. Verify placement/animation on physical iPhone and iPad, navigation header, rotation, accessibility sizes and dark mode.
5. Lock, background and switch workspaces during thumbnail decode; verify no old thumbnails, queries or results are visible. Test memory warning and protected-data loss; verify no plaintext thumbnail files.
6. Verify existing file open, export, rename for Kelvin Pass, favorites, category editing and confirmed deletion; test both list/grid and context menu. Check protected file preview and chat attachment appearance.

Block 02 remains: native swipe actions, multi-selection, bulk operations, full workspace management, expanded file actions and gesture/device acceptance. No claim of completed device validation or production readiness.
