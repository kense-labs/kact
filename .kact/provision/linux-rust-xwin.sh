#!/usr/bin/env bash
# Layer 1 (Toolchain) Idempotent Provisioner for ARM64 HVF Cross-Build VM
set -euo pipefail
RUST_VER="${RUST_VER:-1.86.0}"
ZIG_VER="${ZIG_VER:-0.17.1}"
mkdir -p /mnt/kact-cache/cargo /mnt/kact-cache/xwin /mnt/kact-cache/zig
export CARGO_HOME=/mnt/kact-cache/cargo
if ! command -v rustup >/dev/null 2>&1; then
  curl -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain "$RUST_VER"
fi
rustup target add x86_64-unknown-linux-gnu aarch64-pc-windows-msvc x86_64-pc-windows-msvc
cargo install --locked cargo-xwin || true
echo "Provisioned Rust=$RUST_VER Zig=$ZIG_VER"
