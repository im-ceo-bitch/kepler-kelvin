#!/bin/bash
# Non-destructive pre-install checks. Does not grant permissions or start a service.
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'Run on a real Mac.' >&2; exit 1; }
cd "$(dirname "$0")"
export PYTHONDONTWRITEBYTECODE=1
python3 -m unittest discover -s tests -v
/bin/bash Native/build.sh
/bin/bash Native/build-console.sh
Native/build/kelvin-computer permissions
HOME_DIR="$(mktemp -d)"
trap 'rm -rf "$HOME_DIR"' EXIT
python3 kelvin_runtime.py --home "$HOME_DIR/runtime" chat 'Кельвин, проверь MacBook!'
python3 kelvin_runtime.py --home "$HOME_DIR/runtime" worker --once
python3 kelvin_runtime.py --home "$HOME_DIR/runtime" chat '/job 1'
python3 kelvin_runtime.py --home "$HOME_DIR/runtime" learn-list
echo 'Build and isolated local execution checked. Permissions, real GUI actions, service credentials, and LaunchAgent installation require separate live acceptance.'
