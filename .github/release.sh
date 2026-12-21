#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$PLATFORM" in
  macos-arm64) target=macos-arm64-core; digest=006050e44d5a1a729a3da52ae12bd4560f5e88c4573c25bb13040137d58b088e ;;
  linux-x64) target=linux-x64; digest=e14d868ac432f4f6ad74ab97cee197c2bb3ca20fbca2fe8409323cc31e270bec ;;
  linux-arm64) target=linux-arm64-cloud; digest=38e0f7b5dd0f8082669fb24554feb8126c6d2d0b2c710ee6ce81057417db9c0c ;;
  *) exit 1 ;;
esac
K3S_VERSION="${K3S_VERSION:-v1.37.7}"
compiler=klang-v0.8.3-$target
curl -fsSL --retry 3 "https://github.com/kense-labs/klang/releases/download/v0.8.3/$compiler.tar.gz" -o "$work/k.tar.gz"
echo "$digest  $work/k.tar.gz" | shasum -a 256 -c -
tar xzf "$work/k.tar.gz" -C "$work"
mkdir -p "$work/stdlib" build dist
cp -R "$work/$compiler/stdlib"/* "$work/stdlib/"
cp vendor/kboot-ddd/kboot_ddd.k "$work/stdlib/"
cp vendor/kboot-orm/kboot_orm.k vendor/kboot-orm/kboot_orm.build "$work/stdlib/"
cp vendor/cordis/cordis_cli.k "$work/stdlib/"
cp -R vendor/cordis/cli "$work/stdlib/"
export K_STDLIB="$work/stdlib" K="$work/$compiler/k"
"$K" build -O2 kact.k -o build/kact
# Avoid inheriting the runner's event and actor in CLI fixture workflows.
env -i HOME="$HOME" PATH="$PATH" K_STDLIB="$K_STDLIB" K="$K" make test
# Bundle standalone k3s binary underneath kact (SHA-256 verified)
PLATFORM="$PLATFORM" K3S_VERSION="$K3S_VERSION" OUT_DIR="$PWD/build" bash scripts/bundle_k3s.sh
./build/k3s version
version=$(build/kact --version)
bundle="kact-v${version#kact version }-$PLATFORM"
mkdir "$work/$bundle"
cp build/kact build/k3s README*.md LICENSE THIRD_PARTY_NOTICES "$work/$bundle/"
for notice in LICENSE LICENSE-APACHE NOTICE; do
  if [ -f "$work/$compiler/$notice" ]; then
    cp "$work/$compiler/$notice" "$work/$bundle/K-$notice"
  fi
done
tar czf "dist/$bundle.tar.gz" -C "$work" "$bundle"
