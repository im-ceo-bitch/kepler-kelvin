#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
url=https://github.com/P-H-C/phc-winner-argon2/archive/refs/tags/20190702.tar.gz
sha=daf972a89577f8772602bf2eb38b6a3dd3d922bf5724d45e7f9589b5e830442c
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
if [[ $# == 1 ]]; then cp "$1" "$work/source.tar.gz"; elif [[ $# == 0 ]]; then curl --fail --location --proto '=https' --tlsv1.2 --retry 2 "$url" -o "$work/source.tar.gz"; else exit 2; fi
printf '%s  %s\n' "$sha" "$work/source.tar.gz" | shasum -a 256 -c -
tar -xzf "$work/source.tar.gz" -C "$work"
root="$work/phc-winner-argon2-20190702"
mkdir -p "$work/vendor/include" "$work/vendor/blake2"
cp "$root/include/argon2.h" "$work/vendor/include/"
for f in argon2.c core.c core.h encoding.c encoding.h ref.c thread.c thread.h; do cp "$root/src/$f" "$work/vendor/"; done
for f in blake2b.c blake2.h blake2-impl.h blamka-round-ref.h; do cp "$root/src/blake2/$f" "$work/vendor/blake2/"; done
cp "$root/LICENSE" "$work/vendor/LICENSE.txt"
# No x86 opt.c / SSE headers in the portable target.
rm -rf Sources/CKelvinCrypto/vendor
mv "$work/vendor" Sources/CKelvinCrypto/vendor
printf 'Argon2 reference 20190702 installed; commit vendored sources before CI/Xcode use.\n'
