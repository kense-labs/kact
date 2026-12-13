#!/usr/bin/env bash
# Download and SHA-256 verify the standalone `k3s` binary bundled underneath `kact`.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K3S_VERSION="${K3S_VERSION:-v1.37.7}"
OUT_DIR="${OUT_DIR:-$ROOT/build}"

mkdir -p "$OUT_DIR"

if [ -n "${K3S_LOCAL_BIN:-}" ]; then
    [ -x "$K3S_LOCAL_BIN" ] || { echo "FAIL: K3S_LOCAL_BIN=$K3S_LOCAL_BIN is not executable" >&2; exit 1; }
    install -m 755 "$K3S_LOCAL_BIN" "$OUT_DIR/k3s"
    "$OUT_DIR/k3s" version
    exit 0
fi

if [ -z "${PLATFORM:-}" ]; then
    os="$(uname -s)"
    arch="$(uname -m)"
    case "$os/$arch" in
        Darwin/arm64) PLATFORM="macos-arm64" ;;
        Linux/x86_64|Linux/amd64) PLATFORM="linux-x64" ;;
        Linux/aarch64|Linux/arm64) PLATFORM="linux-arm64" ;;
        *) echo "Unsupported platform: $os/$arch (set PLATFORM or K3S_LOCAL_BIN)" >&2; exit 1 ;;
    esac
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

bundle="k3s-${K3S_VERSION}-${PLATFORM}"
base_url="https://github.com/kense-labs/k3s/releases/download/${K3S_VERSION}"

echo "Fetching ${bundle}.tar.gz + SHA256SUMS from ${base_url} ..."
curl -fsSL --retry 3 "${base_url}/SHA256SUMS" -o "$work/SHA256SUMS"
curl -fsSL --retry 3 "${base_url}/${bundle}.tar.gz" -o "$work/${bundle}.tar.gz"

(
    cd "$work"
    if command -v shasum >/dev/null 2>&1; then
        grep -E "  ${bundle}\.tar\.gz$" SHA256SUMS | shasum -a 256 -c -
    else
        grep -E "  ${bundle}\.tar\.gz$" SHA256SUMS | sha256sum -c -
    fi
)

tar -xzf "$work/${bundle}.tar.gz" -C "$work"
install -m 755 "$work/${bundle}/k3s" "$OUT_DIR/k3s"
echo "Bundled k3s into $OUT_DIR/k3s ($("$OUT_DIR/k3s" version))"
