#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$PLATFORM" in
  macos-arm64) target=macos-arm64-core; digest=47abdbf65219fc5cdc23292f3de55f39d75601bce702fbfa889bf7d168e5b6e1 ;;
  linux-x64) target=linux-x64; digest=2240ab8656f4f47071ea20b92b47c6f55124d18a22d8dbaaafc5f7d1d8dc97ab ;;
  linux-arm64) target=linux-arm64-cloud; digest=91d36bef5b5ec45f979dfa13d8ec55d57d0d9c30b185dd346a6ee3216598e683 ;;
  *) exit 1 ;;
esac
K3S_VERSION="${K3S_VERSION:-v1.37.7}"
compiler=klang-v0.4.1-$target
curl -fsSL --retry 3 "https://github.com/kense-labs/klang/releases/download/v0.4.1/$compiler.tar.gz" -o "$work/k.tar.gz"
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
