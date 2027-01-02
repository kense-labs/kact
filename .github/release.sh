#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$PLATFORM" in
  macos-arm64) target=macos-arm64-core; digest=a5f6520a0a7b632710cbf24269aa861618ad2ee3dd96ff7da4af0e20e16a1ded ;;
  linux-x64) target=linux-x64; digest=24896a7236b79b36f4057c403b727989a39152d675a0a26289f5a1866cb8e264 ;;
  linux-arm64) target=linux-arm64-cloud; digest=b22d88987ba652363268f08ac37eca05b755223fa61106c260dd3b473ee80fd1 ;;
  *) exit 1 ;;
esac
K3S_VERSION="${K3S_VERSION:-v1.37.7}"
compiler=klang-v0.9.3-$target
curl -fsSL --retry 3 "https://github.com/kense-labs/klang/releases/download/v0.9.3/$compiler.tar.gz" -o "$work/k.tar.gz"
echo "$digest  $work/k.tar.gz" | shasum -a 256 -c -
tar xzf "$work/k.tar.gz" -C "$work"
mkdir -p build dist
export K_STDLIB="$work/$compiler/stdlib" K="$work/$compiler/k"
make hv-shim
"$K" build -O2 kact.k -o build/kact
if [ "$(uname -s)" = "Darwin" ] && [ -f entitlements/hypervisor.entitlements ]; then
  codesign --sign - --entitlements entitlements/hypervisor.entitlements --force build/kact
fi
# Avoid inheriting the runner's event and actor in CLI fixture workflows.
env -i HOME="$HOME" PATH="$PATH" K_STDLIB="$K_STDLIB" K="$K" \
  ${MACOSX_DEPLOYMENT_TARGET:+MACOSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET"} \
  make verify-zero-qemu verify-native test
# Bundle standalone k3s binary underneath kact (SHA-256 verified)
PLATFORM="$PLATFORM" K3S_VERSION="$K3S_VERSION" OUT_DIR="$PWD/build" bash scripts/bundle_k3s.sh
./build/k3s version
version=$(build/kact --version)
version=${version##* }
bundle="kact-v${version#v}-$PLATFORM"
mkdir "$work/$bundle"
cp build/kact build/k3s README*.md LICENSE THIRD_PARTY_NOTICES "$work/$bundle/"
for shim in build/libkact_hv.dylib build/libkact_hv.so build/kact_hv.dll; do
  if [ -f "$shim" ]; then cp "$shim" "$work/$bundle/"; fi
done
if [ -f entitlements/hypervisor.entitlements ]; then
  cp entitlements/hypervisor.entitlements "$work/$bundle/"
fi
for notice in LICENSE LICENSE-APACHE NOTICE; do
  if [ -f "$work/$compiler/$notice" ]; then
    cp "$work/$compiler/$notice" "$work/$bundle/K-$notice"
  fi
done
tar czf "dist/$bundle.tar.gz" -C "$work" "$bundle"
