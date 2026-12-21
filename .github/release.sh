#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$PLATFORM" in
  macos-arm64) target=macos-arm64-core; digest=08dde9e040447171f2d3bdc4cbd449c7f700de3eaab607868d45339b2facbe70 ;;
  linux-x64) target=linux-x64; digest=c6d5d76d29825e7ca891de51f9d54642af82e2db91834b616f6d365ef9b86b89 ;;
  linux-arm64) target=linux-arm64-cloud; digest=9c3e82ac8bd9d13e5c307d71e917065f9352668b4fa956312037172def90b275 ;;
  *) exit 1 ;;
esac
K3S_VERSION="${K3S_VERSION:-v1.37.7}"
compiler=klang-v0.8.5-$target
curl -fsSL --retry 3 "https://github.com/kense-labs/klang/releases/download/v0.8.5/$compiler.tar.gz" -o "$work/k.tar.gz"
echo "$digest  $work/k.tar.gz" | shasum -a 256 -c -
tar xzf "$work/k.tar.gz" -C "$work"
mkdir -p build dist
export K_STDLIB="$work/$compiler/stdlib" K="$work/$compiler/k"
"$K" build -O2 kact.k -o build/kact
# Avoid inheriting the runner's event and actor in CLI fixture workflows.
env -i HOME="$HOME" PATH="$PATH" K_STDLIB="$K_STDLIB" K="$K" make test
# Bundle standalone k3s binary underneath kact (SHA-256 verified)
PLATFORM="$PLATFORM" K3S_VERSION="$K3S_VERSION" OUT_DIR="$PWD/build" bash scripts/bundle_k3s.sh
./build/k3s version
version=$(build/kact --version)
version=${version##* }
bundle="kact-v${version#v}-$PLATFORM"
mkdir "$work/$bundle"
cp build/kact build/k3s README*.md LICENSE THIRD_PARTY_NOTICES "$work/$bundle/"
for notice in LICENSE LICENSE-APACHE NOTICE; do
  if [ -f "$work/$compiler/$notice" ]; then
    cp "$work/$compiler/$notice" "$work/$bundle/K-$notice"
  fi
done
tar czf "dist/$bundle.tar.gz" -C "$work" "$bundle"
