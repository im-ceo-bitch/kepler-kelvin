#!/bin/bash
# Read-only Mac acceptance readiness; no install, no network, no user data.
set -u
printf 'Kelvin Live · Mac preflight\n'
if [[ "$(uname -s)" != Darwin ]]; then
  printf 'BLOCKED: macOS required\n'; exit 1
fi
printf 'Architecture: %s\n' "$(uname -m)"
printf 'macOS: %s\n' "$(sw_vers -productVersion)"
printf 'Memory bytes: %s\n' "$(sysctl -n hw.memsize)"
printf 'Available disk KiB: %s\n' "$(df -Pk "$HOME" | awk 'NR==2 {print $4}')"
if xcodebuild -version 2>/dev/null; then :; else printf 'Xcode: unavailable\n'; fi
for sdk in macosx iphoneos; do
  value="$(xcrun --sdk "$sdk" --show-sdk-version 2>/dev/null)" || value=unavailable
  printf 'SDK %s: %s\n' "$sdk" "$value"
done
if command -v python3.11 >/dev/null 2>&1; then
  python3.11 --version
  python3.11 -c 'import platform; print("Python 3.11 architecture:", platform.machine())'
else printf 'Python 3.11: not in PATH\n'; fi
if command -v uv >/dev/null 2>&1; then uv --version; else printf 'uv: not in PATH\n'; fi
for port in 48911 48912 48913 48914 48915 48916 49021; do
  if /usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN -t >/dev/null 2>&1; then
    printf 'TCP %s: occupied\n' "$port"
  else printf 'TCP %s: no visible listener\n' "$port"; fi
done
printf 'No changes made. Provider credentials and isolation are not checked.\n'
