# Kelvin single Worker — review candidate
kelvin-backend must retain the current API host, old workers.dev URL, existing
D1, RATE_LIMITER, ASSETS and all secrets. Keep existing deploy workflow and
existing identity handler untouched until the genuine source/build for kelvin.ac
and current backend asset tree are obtained. They are not in the supplied
kepler-kelvin-main archive. Do not substitute docs/kelvin-technologies/index.html.
The new host composition function wraps the current production entry handler
(including its health, deployment marker, rate limiting and API dispatch) and
serves only the reviewed public asset manifest for kelvin.ac. Its static asset
router never sends cookies/auth to asset hosting and blocks its internal prefix.
Run:
  node --test backend/tests/*.test.mjs
  node backend/tools/stage-unified-assets.mjs <public-build> <current-backend-assets> <new-output>
The staging tool refuses special routing/header files, ambiguous paths, symlinks,
sensitive file patterns and missing input. Review the actual public build
and current HTTP headers/redirects; explicitly translate controls rather
than blindly copy. Need a verified exact asset collection and rollback before
uploading a candidate version to kelvin-backend. Configure asset-first routing
as run_worker_first=true and verify exact asset/HTML handling against both hosts.
After API and website compatibility is verified, update the current manual
deploy workflow to build and upload the combined artifact; preserve all binding
identities, existing health probes and rollback guard. Attach kelvin.ac to
kelvin-backend only after staging validation. Retire the old website Worker
only after endpoint continuity and the old deployment pipeline are checked.
No live change in this candidate.
