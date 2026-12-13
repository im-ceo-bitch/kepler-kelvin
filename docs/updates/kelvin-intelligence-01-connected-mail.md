# Kelvin Intelligence 01 — Connected Mail

Overlay base: uploaded `kepler-kelvin-main 9.zip`. Compared against main 8; the two changed crypto bridge/test files are untouched.

## Implemented

- Kelvin ID → Connected Mail, within the existing three tabs. Native SwiftUI, existing settings navigation and surface tokens, Amethyst accent, adaptive appearance, Dynamic Type and localization resources for all 15 existing languages.
- Separate opt-in consent sheet, personal/work classification, configurable future analysis period (30/90/365 days). No analysis or message retrieval is implemented in this block. The period is saved for Block 02; the UI identifies it as a future-analysis setting.
- Native ASWebAuthenticationSession, OAuth authorization code and PKCE S256 with cryptographically random state/verifier, strict callback and scope validation, official fixed HTTPS endpoints, ephemeral URLSession, redirect refusal, no client secret. Gmail profile or Microsoft Graph profile + inbox identity check confirms actual access before a connection is saved.
- Google Gmail/Workspace and Microsoft Outlook/Microsoft 365, multi-mailbox handling, duplicate detection, profile verification, manual refresh/reconnection, local removal and provider permission-management link. Microsoft consumer and organization authorities are separate. Google personal/work labels are chosen by the user and are not proof of a Workspace tenant.
- Device-only, non-synchronizable Keychain storage, account-scoped, no mail data or credentials in the Vault, AI, logs, Kelvin Cloud, iCloud, or .kelvinpass. Local cleanup follows Kelvin logout, account deletion, expired session and installation-reset paths. Vault authorization, protected-data and session checks are required; operations invalidated on page exit/background. No mail content read, sent, modified or deleted.
- Local disconnect removes local credentials; it is NOT a claim of provider-side revocation. Users revoke access at the provider via the displayed management link. Provider-side access may remain after Kelvin sign-out/account deletion until separately revoked. No broad Microsoft session revocation is requested.

## Required provider setup (not supplied in source archive)

The dedicated Google iOS client ID and reversed URL scheme are preconfigured in this combined update. Microsoft client ID is intentionally blank; Microsoft connection remains unavailable until separately configured. There are no dummy client IDs or secret credentials. Do not substitute existing Kelvin login credentials (different purpose and permission boundary).

### Google Cloud

1. Enable Gmail API, configure the OAuth consent screen and register a dedicated iOS public OAuth client for `com.kelvin.ac` (team `HVT4U96286` where required). Enable the iOS custom URI scheme if the console requires it.
2. Set `KelvinMailGoogleClientID` to the actual iOS client ID, e.g. `<issued-id>.apps.googleusercontent.com` (example only). Add the exact reversed client ID as a new string in `CFBundleURLTypes` → `CFBundleURLSchemes`, preserving existing schemes. Redirect: `<reversed-client-id>:/oauthredirect`.
3. Request only `https://www.googleapis.com/auth/gmail.metadata` in this block. This is a restricted scope; Google must confirm eligibility of this use case and complete the applicable OAuth verification before public launch. Test with explicitly allowed accounts. Workspace administrators can block access. No `gmail.readonly` or Gmail full-mail permission is requested. Block 02 must separately assess whether metadata is sufficient and obtain new consent/verification if content access is genuinely needed.

### Microsoft Entra

1. Register a dedicated public native app supporting organizational and personal Microsoft accounts. Register the native iOS redirect `msauth.com.kelvin.ac://auth`, with bundle ID `com.kelvin.ac`. Enable public client capability as required. Do not register as SPA or embed a client secret.
2. Set `KelvinMailMicrosoftClientID` to the application (client) UUID. The redirect scheme is already in Info.plist.
3. Configure delegated Microsoft Graph `User.Read`, `Mail.ReadBasic` and `offline_access` (refresh consent). Do not request application permissions, send/write or full mailbox read. Organizational tenants may require administrator consent. This uses direct native authorization code + PKCE, not MSAL broker/conditional-access integration; tenants that require a broker are unsupported in this block.

Official setup references:
- https://developers.google.com/identity/protocols/oauth2/native-app
- https://developers.google.com/identity/sign-in/ios/start-integrating
- https://developers.google.com/workspace/gmail/api/auth/scopes
- https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow
- https://learn.microsoft.com/en-us/graph/permissions-reference

## Verification and remaining release gates

In Linux: compile/run pure Swift OAuth contract (`swiftc Kelvin/App/KelvinMailOAuth.swift KelvinTests/KelvinMailOAuthChecks.swift -o /tmp/mail-checks && /tmp/mail-checks`), parse changed Swift sources, parse Info.plist, validate 15-locale dictionaries, unified-navigation and system-integration tests. These are not Xcode type checking, device UI tests or live OAuth tests. No Apple SDK available here. Run the actual iOS build and test authorized test accounts before distributing. In particular verify Google custom redirect, Microsoft Graph permission consent/inbox access, token refresh and provider cancellation/denial, multiple accounts, Face ID and background/foreground lifecycle, revocation and provider restrictions. Perform VoiceOver/Dynamic Type and native-speaker localization QA. Review privacy-policy wording and publish a new version using existing legal-release process before enabling publicly; do not overwrite approved version history. No continuous background checks or mail discovery are claimed in this block.

## Update

Upload only `kelvin-update-intelligence-01-ui-recovery.zip` to repository root. This replaces the two earlier pending archives; do not upload them alongside it. Existing Unpack Kelvin update workflow accepts these overlay paths. Do not replace CI or upload nested source archive. No changes to build workflows, backend, bundle identifier, entitlements, existing tab definitions or signing settings.

## UI recovery and build provenance
- The Connected Mail entry is an independent visible settings section immediately below the wallet actions. It does not depend on OAuth configuration, login type or provider availability.
- Wallet actions use explicit image/text layout, single-line intrinsic sizing for the horizontal variant and a vertical fallback for narrow widths and large localized text. Native tab/composer controls are no longer covered by a host-level material overlay.
- After the ZIP upload, wait for the successful Unpack workflow and its `Apply Kelvin ZIP update` commit. Verify the archive is removed and `Kelvin/App/KelvinRoot.swift` contains `connectedMailSettings` and the Xcode project includes both mail Swift files. Only then dispatch TestFlight from main. A previously dispatched run builds its original revision. Match the run's checkout commit and installed TestFlight build number before testing.
- UI checks in the Linux environment are source-level only; actual rendering and OAuth behavior require a new iOS build.
