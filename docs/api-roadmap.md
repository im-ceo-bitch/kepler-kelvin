# Kelvin API — unfinished endpoints (engineering report, 2026-11-30)

Production: Worker `kelvin-backend`, `https://api.kelvin.ac`, D1 `kelvin-control-plane` (`dd581435-6932-4e5e-be9a-1fb014d4e55b`).
Every endpoint below currently answers **501 `{"error":"not_implemented"}`** (or does not exist) — no fake data.
`KelvinBackendURL` stays unset in the app until the auth path (items 1–4) is implemented and verified end-to-end.

Contract source: `Kelvin/Core/CloudAccount.swift`, `Kelvin/Features/AccountView.swift` (base URL must be `https`, no path; JSON; bearer token; responses < 64 KB; 2xx only).

| # | Area | App call | Server status | Data (D1) |
|---|---|---|---|---|
| 1 | Authentication challenge | `POST /v1/challenge` → `{nonce, expiresIn}` | not implemented | new table `auth_challenges` (nonce hash, expires_at, consumed_at) |
| 2 | Sign in with Apple | `POST /v1/apple/session` `{identityToken, nonce, deviceName}` → `AccountSession {accountID, deviceID, token, expiresAt}` | not implemented | `accounts` + new column/table for Apple `sub`; `devices`; `sessions` (device-scoped) |
| 3 | Account sessions | `DELETE /v1/session`, `DELETE /v1/account` | **implemented** (operator-provisioned sessions); needs device binding from #2 | `sessions`, `account_audit` |
| 4 | User profile | `GET /v1/me` → `{accountID, deviceID, name}` | not implemented (`GET /v1/account` exists but has a different shape) | `accounts`, `devices` |
| 5 | Device registration | created during #2; listing via #8 | schema only | `devices` |
| 6 | Secure pairing | `POST /v1/runtime/pair` `{kind}` → `{code, expiresAt}` | not implemented | `pairing_codes` (hashed, single-use, short TTL) |
| 7 | OpenClaw bridge | node-side claim of a pairing code + authenticated polling/WebSocket from Mac/Windows/VPS nodes | not designed server-side yet; app gateway contract in `GatewayContract.swift`/`RemoteRun.swift` talks WSS directly to a node | `devices` (kind macos/windows/vps), `permissions` |
| 8 | Runtime management | `GET /v1/runtime/nodes` → `{nodes}`, `POST /v1/runtime/revoke` `{nodeID}` → `{accepted}` | not implemented | `devices`, `audit_events` |
| 9 | Remote task queue | `GET /v1/runtime/jobs` → `{jobs}`, `POST /v1/runtime/jobs` `{jobID,…}`, `POST /v1/runtime/cancel` `{jobID}` → `{accepted}` | not implemented | `tasks` (status machine queued→accepted→running→succeeded/failed/cancelled/expired) |
| 10 | Permissions | per-node scopes granted by the account owner | not implemented | `permissions` |
| 11 | Notifications | push on task state changes (APNs, `aps-environment` not yet in entitlements) | not implemented | `notifications` |

## Implementation notes (required for correctness)

1. **Challenge**: 32-byte random nonce, store SHA-256 only, TTL ≤ 5 min, single use; rate-limited per IP.
2. **Sign in with Apple**: verify the identity token JWT (RS256/ES256) against Apple JWKS `https://appleid.apple.com/auth/keys` (cache with `kid` rotation); check `iss=https://appleid.apple.com`, `aud=com.kelvin.ac` (`APPLE_AUDIENCE`), `exp`, and `nonce` equal to an unconsumed challenge (the app sets `request.nonce` to the raw nonce). Key the account by Apple `sub`; never store the identity token. Account deletion must also call Apple's token revocation once a client secret (Sign in with Apple key) is configured — App Store requirement for apps offering account creation.
3. **Sessions**: opaque 256-bit tokens, SHA-256 at rest (existing pattern), bound to `device_id`, rolling expiry, revocation on sign-out/device removal.
4. **Pairing / bridge**: pairing codes hashed, ≤ 10 min, single use, bound to account and node kind; nodes receive their own scoped credential; every grant/revoke written to `audit_events`. The bridge must not relay model credentials or personal memory through Cloudflare.
5. **Task queue**: server stores only task metadata and status, not prompt content or results containing personal data; idempotent `jobID`; cancel is a state transition; expired tasks swept by a Cron Trigger.
6. **Notifications**: APNs token-based auth key as a Worker secret; payloads carry IDs only.
7. **Tests**: extend `backend/tests/*.test.mjs` (node:sqlite D1 shim) for each endpoint; app integration verified on a TestFlight build before setting `KelvinBackendURL`.

## Suggested order
1→2→4 (sign-in works end to end) → 3 device binding → 6→8→9 (pairing and runtime) → 7 bridge → 10 → 11.
