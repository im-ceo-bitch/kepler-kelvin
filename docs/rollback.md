# kelvin.ac rollback (legacy Worker kepler-kelvin-web)

Recorded before the 2026-11-30 cut-over of `kelvin.ac` to `kelvin-backend`.

## Legacy state (kept, not deleted)
- Worker: `kepler-kelvin-web` (Cloudflare account of the Kelvin GitHub secrets), current version `fb1f1cfb-93f8-41ed-a28d-061f96eecedb`.
- Source: `im-ceo-bitch/kepler-kelvin-web` @ `13bcbc2a112415a41e3cbe5f52ca6a483f5502b9`.
- Config (`wrangler.jsonc` in that repo):
  ```json
  {"name":"kepler-kelvin-web","compatibility_date":"2026-11-30","assets":{"directory":"./public"},
   "routes":[{"pattern":"kelvin.ac","custom_domain":true}],"workers_dev":false}
  ```
- Served bytes of https://kelvin.ac before cut-over: 50 581 B, sha256 `0ebd44b273bef6e75380bf1351433581bd94968e56d80aa75135875496f387ee` (identical to the kelvin-backend build).
- Its workflow "Deploy Kelvin Web to Cloudflare" is **disabled** so ZIP uploads to that repo can no longer re-attach `kelvin.ac`.

## Roll back kelvin.ac to the legacy Worker
1. `gh workflow enable "Deploy Kelvin Web to Cloudflare" -R im-ceo-bitch/kepler-kelvin-web`
2. `gh workflow run "Deploy Kelvin Web to Cloudflare" -R im-ceo-bitch/kepler-kelvin-web --ref main`
   (Wrangler runs non-interactively and moves the `kelvin.ac` custom domain back to `kepler-kelvin-web`.)
3. Verify: `curl -s https://kelvin.ac/ | shasum -a 256` equals the hash above.
4. Before the next "Deploy Kelvin Backend", remove `kelvin.ac` from `backend/wrangler.jsonc` and the guard in `backend/scripts/prepare-config.mjs`, otherwise that deploy moves the domain again.

`api.kelvin.ac` is unaffected by a site rollback.
