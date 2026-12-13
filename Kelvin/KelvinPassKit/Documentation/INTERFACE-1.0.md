# Kelvin Document UI — KUI 1.0 (Block 03, pre-release)

This is a bounded binary declarative presentation language, not Swift source, HTML, CSS, JavaScript or an executable document. It is carried in the existing `KelvinDocument.interfaceSchema` field, encrypted and authenticated with the whole payload under Block 02 AEAD. Public header, KDFs and payload wire layout remain unchanged. The format version here is separate from envelope/payload versions. An empty field (Block 01/02 files) means the standard native interface; it is never rewritten during open. Older Block 01/02 decoders reject nonempty schemas, so writers must not expose new exports until readers are deployed. A nonempty invalid schema must never fall back to default.

## Wire format

All integers big-endian. UUID is 16 bytes in standard UUID byte order. Bool is exactly 0 or 1; strings are u32 byte length followed by strict UTF-8. No arbitrary keys or extensions, no padding, no trailing bytes.

| Bytes | Field |
|---:|---|
| 4 | ASCII `KUI` then NUL (`4b554900`) |
| 2 | KUI revision = 1 |
| 1 | Header style: 0 summary, 1 compact |
| 1 | Show counts: bool |
| 4 | Section count 1–128 |
| variable | Sections in presentation order (see below) |

Section encoding:

1. Selector u8 and exact operands: `0` remaining (none), `1` record kind (one u8, values defined in FORMAT-1.0), `2` category (UUID + bool include descendants), `3` favorites (none), `4` single record (UUID).
2. Layout u8: `0` list, `1` adaptive grid.
3. Sort u8: `0` original document order, `1` title ascending (Swift String ordering; ties original order), `2` updated timestamp descending (ties original order).
4. Custom label present bool; when true, label string of 1–256 UTF-8 bytes. Empty/whitespace-only labels, controls and explicit bidi-control codepoints are rejected. Labels are private literal text, never interpreted as Markdown or URLs.
5. Exactly one `remaining` selector must appear last. All exact selector tuples must be unique. Category/record references must resolve to the correct type within the same authenticated document.

A record appears in the earliest matching section; the mandatory catch-all prevents any record from being hidden by the schema. Overlap is permitted between different selectors, but never duplicates presentation records. Empty sections are omitted from the UI; every record remains searchable and browsable. Sections do not mutate the storage order or the record data. Category browser separately shows the existing hierarchy and unassigned records. The standard presentation groups by the six record kinds followed by remaining. The interface is intentionally not a general-purpose scripting engine or a layout editor.

## Exact synthetic wire vector

Compact header, no counts, note section with grid layout, newest first, label A, then remaining list in original order:

```
4b55490000010100000000020102010201000000014100000000
```

Unit test asserts bytes and successful round-trip. The vector is a plaintext schema only; never save actual private schemas as standalone unencrypted files. Author schema in memory, then call `KelvinPassSecurityEngine.seal`.

## Trust and UI contract

- File controls only permitted presentation properties: header compactness, count visibility, section titles, selectors, layout and order. It cannot replace Kelvin-controlled security chrome, change authorization, reveal/copy a field, initiate imports, launch a URL, send network requests or define arbitrary callbacks.
- Renderer is constructed from `KelvinDocumentPresentation` generated from `KelvinAuthenticatedDocument` issued by successful `openForRendering` or `recoverForRendering`. This is an authenticated snapshot, not a reusable proof of user authorization; app session still governs lifetime.
- All field values initially masked, even those marked non-secret by the data model. User must explicitly reveal. Values are rendered as literal text; long values are paged at 4096 Unicode scalars. System-level screenshot prevention is NOT guaranteed.
- Search uses record titles, direct category titles and field labels, never field values. It is local, cancellation-aware and limited to 256 graphemes / 1024 UTF-8 bytes. Results are in original document order. No persisted query/history/index, no AI access. The device keyboard remains an OS component; do not type secret values into search.
- Actual clipboard and import operations require explicit trusted host callbacks; when absent, the corresponding controls are not rendered. File schema cannot grant capabilities. The renderer itself does not write to disk, clipboard, vault, network, telemetry or AI.
- On lock/background/disappearance, renderer clears its presentation state, navigation, query and selection and requests host dismissal. A fresh view identity is mandatory for each unlock. Swift/OS memory is not guaranteed to be zeroized; host must discard all plaintext references and implement app-switcher protection, session expiry and clipboard cleanup in Block 05.

## Complexity and limits

128 sections, at most 50,000 records, 10,000 categories and depth 64 inherited from core. Index maps are built once; category ancestry is bounded per category; first-match allocation uses dictionaries rather than rescanning every section for every record. Record sorting is per section, stable tie-breaker. SwiftUI uses lazy stacks/grids and section navigation rather than laying out 50,000 cards on the root screen. A real device performance/VoiceOver/Dynamic Type test is required before release. The Linux test covers data model allocation at 50,000 records, not device rendering speed.
