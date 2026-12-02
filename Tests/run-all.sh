#!/usr/bin/env bash
# Usage: Tests/run-all.sh /absolute/path/to/upstream-cmake-build [SwiftPM build options...]
set -eu
if [ "$#" -lt 1 ]; then
    echo "Usage: $0 UPSTREAM_BUILD [SwiftPM options...]" >&2
    exit 2
fi
upstream=$(cd "$1" && pwd)
shift
cd "$(dirname "$0")/.."
case "$(uname -s)" in
    Darwin) extension=dylib ;;
    Linux) extension=so ;;
    *) echo "This runner requires macOS or Linux." >&2; exit 2 ;;
esac
export PYTHONDONTWRITEBYTECODE=1
swift test -c release "$@"
swift test --package-path Native -c release "$@"
swift build --package-path Native -c release "$@"
bin=$(swift build --package-path Native -c release "$@" --show-bin-path)
reference_lib="$upstream/src/libchromaprint.$extension"
reference_cli="$upstream/src/cmd/fpcalc"
python3 Tests/Snapshots/verify.py --c-library "$reference_lib" --c-fpcalc "$reference_cli" \
    --swift-library "$bin/libChromaprintC.$extension" --swift-fpcalc "$bin/fpcalc"
python3 Tests/Integration/fpcalc.py "$bin/fpcalc" --reference "$reference_cli"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
for lib in "$reference_lib" "$bin/libChromaprintC.$extension"; do
    "${CC:-cc}" -std=c11 -Wall -Wextra -Werror -INative/Sources/ChromaprintC/include Tests/Integration/c_api.c \
        "$lib" "-Wl,-rpath,$(dirname "$lib")" -o "$temp/consumer"
    "$temp/consumer"
done
