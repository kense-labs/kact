#!/usr/bin/env bash
# Regenerate the checked-in K bindings. Normal K builds do not need Cargo.
set -euo pipefail
cd "$(dirname "$0")/.."
registry=$(cd "${KUI_DIR:-../KUI}/registry" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/src"
cp scripts/kui_web.rs "$tmp/src/main.rs"
cat >"$tmp/Cargo.toml" <<MANIFEST
[package]
name = "kact-kui-web"
version = "0.1.0"
edition = "2024"
[dependencies]
kui = { package = "kense-kui", path = "$registry", default-features = false, features = ["web"] }
[profile.dev]
debug = 0
MANIFEST
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/build/kui-target}"
cargo run --quiet --manifest-path "$tmp/Cargo.toml" >"$tmp/kui_web.k"
mv "$tmp/kui_web.k" src/interfaces/kui_web.k
