#!/usr/bin/env bash
# Build from the emitted Go in a deployment context. The caller owns the
# output directory. All three targets also ship in the tagged release.
set -euo pipefail
if [ "$#" != 3 ]; then
  echo "usage: bash scripts/build-ci-binary.sh OS ARCH OUTPUT_DIRECTORY" >&2
  exit 2
fi
platform="$1-$2"
case "$platform" in
  darwin-arm64 | linux-amd64 | linux-arm64) ;;
  *) echo "unsupported platform: $platform" >&2; exit 2 ;;
esac
mkdir -p "$3"
out=$(cd "$3" && pwd)
cd "$(dirname "$0")/../target"
binary="lll-$platform"
GOOS="$1" GOARCH="$2" CGO_ENABLED=0 go build -o "$out/$binary" .
if [ "$(go env GOOS)-$(go env GOARCH)" = "$platform" ]; then
  "$out/$binary" --version
fi
cd "$out"
shasum -a 256 "$binary" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
