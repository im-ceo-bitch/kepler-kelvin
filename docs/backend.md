# Kelvin Backend (Cloudflare)

One Worker, **kelvin-backend**, serves both:

| Host | Purpose | Handler | Caching / security |
|---|---|---|---|
| `kelvin.ac` | Official website | Workers Static Assets (`backend/public`, built from `backend/website`) | Asset caching by Cloudflare; `nosniff`, HSTS, frame/referrer/permissions policy headers; GET/HEAD only |
| `api.kelvin.ac` | Native app API | `backend/src/api.mjs` | `Cache-Control: no-store`, bearer auth, per-IP and per-account rate limit |
| `kelvin-backend.<account>.workers.dev` | Pre-cut-over verification of the site | static assets | same as site |

Deployment: **only** `.github/workflows/deploy-kelvin-backend.yml` ("Deploy Kelvin Backend", manual).
Modes: `audit` (read-only), `create-database`, `deploy`. Every deploy attaches both `kelvin.ac` and `api.kelvin.ac` (Wrangler replaces the domain set, so both must stay in `wrangler.jsonc`).

Guards: sources present; built site > 30 KB, contains the official scenes and embeds `website/src` CSS/JS (placeholder rejected by tests and workflow); `KELVIN_D1_DATABASE_ID` must be a real UUID of the D1 database named `kelvin-control-plane` (zero placeholder rejected); worker name must be `kelvin-backend`; routes must be exactly `kelvin.ac` and `api.kelvin.ac`; site is verified byte-for-byte over HTTPS after deploy.

## Website source

`backend/website/` is imported unchanged from `im-ceo-bitch/kepler-kelvin-web` (Block 01, commit 13bcbc2). That repository keeps its history; after cut-over its own deploy workflow must stay disabled so it cannot re-attach `kelvin.ac` to `kepler-kelvin-web`. Future site changes land in `backend/website/` (or are copied from the web repo) and ship with "Deploy Kelvin Backend".

## D1 `kelvin-control-plane`

Infrastructure data only — never personal memory, conversation content or local Vault secrets.
Migrations: `0001_accounts`, `0002_audit` (used by the API today), `0003_control_plane` (devices, pairing codes, tasks, permissions, notifications, subscriptions, audit events — schema only, no API writes yet).

## API status

Implemented (from the reviewed `Kelvin/Backend/worker.mjs`):
- `GET /health`
- `POST /v1/admin/accounts` (operator provisioning, `PROVISION_TOKEN` secret)
- `GET /v1/account`, `DELETE /v1/account`, `DELETE /v1/session`

Called by the app but **not implemented** (details: docs/api-roadmap.md) — answer `501 {"error":"not_implemented"}`:
- `POST /v1/challenge`, `POST /v1/apple/session` (Sign in with Apple; needs Apple identity-token verification, audience `com.kelvin.ac`)
- `GET /v1/me`
- `/v1/runtime/*` (`nodes`, `jobs`, `pair`, task mutations — OpenClaw bridge, secure pairing, remote task queue)

Worker secrets expected: `PROVISION_TOKEN` (only for operator provisioning). Vars: `API_HOST`, `APPLE_AUDIENCE`.

## App configuration

The app reads `KelvinBackendURL` from Info.plist (`INFOPLIST_KEY_KelvinBackendURL = $(KELVIN_BACKEND_URL)`), requiring an `https` base URL without path. Production value: `https://api.kelvin.ac`.
