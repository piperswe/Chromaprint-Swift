#!/usr/bin/env bash
# Usage: bash Tests/Integration/resamplers.sh CoreAudioResampler|NoResampler|none [SwiftPM options...]
set -euo pipefail

case "${1:-}" in
    CoreAudioResampler) dependency_traits='["CoreAudioResampler"]'; supports_resampling=1 ;;
    NoResampler) dependency_traits='["NoResampler"]'; supports_resampling=0 ;;
    none) dependency_traits='[]'; supports_resampling=0 ;;
    *) echo "Choose CoreAudioResampler, NoResampler, or none." >&2; exit 2 ;;
esac
if [ "$1" = none ]; then
    trait_options=(--disable-default-traits)
else
    trait_options=(--traits "$1")
fi
shift

root=$(cd "$(dirname "$0")/../.." && pwd)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
ln -s "$root" "$temp/Chromaprint"
mkdir -p "$temp/Sources/ResamplerProbe"
cat > "$temp/Package.swift" <<EOF
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
  name: "ResamplerProbe",
  dependencies: [.package(path: "Chromaprint", traits: $dependency_traits)],
  targets: [.executableTarget(name: "ResamplerProbe", dependencies: [
    .product(name: "Chromaprint", package: "Chromaprint")
  ])]
)
EOF
cat > "$temp/Sources/ResamplerProbe/main.swift" <<'EOF'
import Chromaprint

let fingerprint = try Fingerprint(
  samples: repeatElement(Int16(1000), count: 40_000), sampleRate: 11_025)
precondition(!fingerprint.rawValues.isEmpty)
if CommandLine.arguments[1] == "1" {
  let converted = try Fingerprint(
    samples: repeatElement(Int16(1000), count: 160_000), sampleRate: 44_100)
  precondition(!converted.rawValues.isEmpty)
} else {
  do {
    _ = try Fingerprinter(sampleRate: 44_100)
    fatalError("Accepted a sample rate that requires conversion")
  } catch ChromaprintError.invalidAudioFormat {}
}
EOF
swift run --package-path "$temp" --scratch-path "$temp/swift-build" -c release "$@" \
    ResamplerProbe "$supports_resampling"
bin=$(swift build --package-path "$temp" --scratch-path "$temp/swift-build" -c release "$@" --show-bin-path)

case "$(uname -s)" in
    Darwin) extension=dylib ;;
    Linux) extension=so ;;
    *) echo "This runner requires macOS or Linux." >&2; exit 2 ;;
esac
native=(--package-path "$root/Native" --scratch-path "$temp/native-build" -c release "${trait_options[@]}" "$@")
swift build "${native[@]}" --product ChromaprintC
native_bin=$(swift build "${native[@]}" --show-bin-path)
library="$native_bin/libChromaprintC.$extension"
nm "$bin/ResamplerProbe" "$library" > "$temp/symbols"
# SwiftPM 6.1 can schedule the disabled target and pass its empty object to the linker.
find "$temp/swift-build" "$temp/native-build" -type f -name '*FixedPointResampler*.o' \
    -exec nm {} + >> "$temp/symbols"
if grep -Eq '\$s[[:digit:]]+ChromaprintFixedPointResampler' "$temp/symbols"; then
    echo "The MIT build compiled or linked fixed-point resampler code." >&2
    exit 1
fi
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -DEXPECTS_RESAMPLING="$supports_resampling" \
    -I"$root/Native/Sources/ChromaprintC/include" "$root/Tests/Integration/c_api.c" \
    "$library" "-Wl,-rpath,$native_bin" -o "$temp/c-consumer"
"$temp/c-consumer"
