#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$PLATFORM" in
  macos-arm64) target=macos-arm64-core; digest=579eb2c8ac3d0a633ad35a98fbcbe609e9d3b7a084c429e123a91bd7f8fdd0eb ;;
  linux-x64) target=linux-x64; digest=6874295230169da47a1fbc89c8732473632229b35b23630b8aecf7e2817461a4 ;;
  linux-arm64) target=linux-arm64-cloud; digest=320a00bc9538391ffd5c172a93d6a0b31e44a53dc9fc7e62c165b9579205fd52 ;;
  *) exit 1 ;;
esac
compiler=klang-v0.2.2-$target
curl -fsSL --retry 3 "https://github.com/kense-labs/klang/releases/download/v0.2.2/$compiler.tar.gz" -o "$work/k.tar.gz"
echo "$digest  $work/k.tar.gz" | shasum -a 256 -c -
tar xzf "$work/k.tar.gz" -C "$work"
export K_STDLIB="$work/$compiler/stdlib" K="$work/$compiler/k"
mkdir -p build dist
"$K" build -O1 kact.k -o build/kact
# Avoid inheriting the runner's event and actor in CLI fixture workflows.
env -i HOME="$HOME" PATH="$PATH" K_STDLIB="$K_STDLIB" K="$K" make test
version=$(build/kact --version)
bundle="kact-v${version#kact version }-$PLATFORM"
mkdir "$work/$bundle"
cp build/kact README*.md LICENSE THIRD_PARTY_NOTICES "$work/$bundle/"
for notice in LICENSE LICENSE-APACHE NOTICE; do
  cp "$work/$compiler/$notice" "$work/$bundle/K-$notice"
done
tar czf "dist/$bundle.tar.gz" -C "$work" "$bundle"
