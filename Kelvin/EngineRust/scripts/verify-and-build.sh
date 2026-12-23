#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
command -v cargo >/dev/null || { echo "Rust/Cargo required"; exit 1; }
echo "=== Kelvin Engine staging verification ==="
cargo --version
rustc --version
cargo test --all-targets
cargo build --release
DEMO="$(mktemp -d "${TMPDIR:-/tmp}/kelvin-rust-demo.XXXXXX")"
chmod 700 "$DEMO"
BIN="$PWD/target/release/kelvin-engine"
cat > "$DEMO/task.json" <<'JSON'
{
  "idempotency_key": "kelvin-stage1-smoke",
  "agent": "kelvin",
  "kind": "noop",
  "resource": "desktop/synthetic",
  "payload": {"message":"Kelvin Rust staging"},
  "retry_safe": true,
  "max_attempts": 2
}
JSON
"$BIN" --db "$DEMO/queue.sqlite3" init
"$BIN" --db "$DEMO/queue.sqlite3" submit --spec "$DEMO/task.json"
"$BIN" --db "$DEMO/queue.sqlite3" submit --spec "$DEMO/task.json"
"$BIN" --db "$DEMO/queue.sqlite3" worker-once
"$BIN" --db "$DEMO/queue.sqlite3" worker-once
"$BIN" --db "$DEMO/queue.sqlite3" status
"$BIN" --db "$DEMO/queue.sqlite3" pending-receipts
echo "PASS: build/test/synthetic smoke completed. No OpenClaw service or production data changed."
echo "Staging binary: $BIN"
echo "Private synthetic database kept at: $DEMO"
