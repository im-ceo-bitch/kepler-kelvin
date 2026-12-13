#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
package=Kelvin/KelvinPassKit
configuration=${1:-debug}
swift build --package-path "$package" -c "$configuration" --jobs 4
build=$(swift build --package-path "$package" -c "$configuration" --show-bin-path)
modulemap="$build/CKelvinCrypto.build/module.modulemap"
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
libs=()
if [[ $(uname) == Linux ]]; then libs=(-lcrypto -ldl); fi
swiftc -swift-version 5 -I "$build/Modules" -Xcc "-fmodule-map-file=$modulemap" -Xcc "-I$PWD/$package/Sources/CKelvinCrypto/include" \
  Kelvin/Core/Domain.swift Kelvin/Core/Provider.swift Kelvin/Core/MemoryPackage.swift Kelvin/Core/ExecutionDomain.swift \
  Kelvin/Sources/KelvinEngine/VaultItem.swift KelvinTests/KelvinNativeTransferChecks.swift \
  "$build"/KelvinPassKit.build/*.swift.o "$build"/CKelvinCrypto.build/*.o "${libs[@]}" -o "$output/checks"
"$output/checks"
