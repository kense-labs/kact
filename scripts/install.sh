#!/usr/bin/env sh
# One-line checksum-verified installer for kact (macOS arm64, Linux x64/arm64).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/kense-labs/kact/main/scripts/install.sh | sh
#   KACT_VERSION=v0.7.1 KACT_INSTALL_DIR=$HOME/.local/bin sh install.sh

set -eu

REPO="${KACT_REPO:-kense-labs/kact}"
INSTALL_DIR="${KACT_INSTALL_DIR:-$HOME/.local/bin}"
VERSION="${KACT_VERSION:-latest}"

uname_s="$(uname -s)"
uname_m="$(uname -m)"

case "$uname_s/$uname_m" in
  Darwin/arm64|Darwin/aarch64) PLATFORM="macos-arm64" ;;
  Linux/x86_64|Linux/amd64)    PLATFORM="linux-x64" ;;
  Linux/aarch64|Linux/arm64)   PLATFORM="linux-arm64" ;;
  *)
    echo "kact install: unsupported platform $uname_s/$uname_m (supported: macos-arm64, linux-x64, linux-arm64)" >&2
    exit 1
    ;;
esac

if [ "$VERSION" = "latest" ]; then
  # Resolve via redirect first to avoid unauthenticated GitHub API 60 req/hr rate limits
  REDIRECT_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest" 2>/dev/null || true)"
  case "$REDIRECT_URL" in
    */releases/tag/*) VERSION="${REDIRECT_URL##*/releases/tag/}" ;;
    *) VERSION="" ;;
  esac
  if [ -z "$VERSION" ]; then
    VERSION="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
  fi
  if [ -z "$VERSION" ]; then
    echo "kact install: failed to resolve latest release tag from github.com/$REPO" >&2
    exit 1
  fi
fi

TAG_VER="${VERSION#v}"
TAG="v${TAG_VER}"
BUNDLE="kact-${TAG}-${PLATFORM}"
ARCHIVE="${BUNDLE}.tar.gz"
BASE_URL="https://github.com/$REPO/releases/download/${TAG}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading kact ${TAG} (${PLATFORM})..."
curl -fsSL --retry 3 "${BASE_URL}/${ARCHIVE}" -o "$WORK/$ARCHIVE"
curl -fsSL --retry 3 "${BASE_URL}/SHA256SUMS" -o "$WORK/SHA256SUMS"

EXPECTED_SHA="$(awk -v f="$ARCHIVE" '$2 == f || $2 == ("./" f) || $2 == ("*" f) { print $1; exit }' "$WORK/SHA256SUMS")"
if [ -z "$EXPECTED_SHA" ]; then
  echo "kact install: checksum entry for $ARCHIVE not found in SHA256SUMS" >&2
  exit 1
fi

if command -v shasum >/dev/null 2>&1; then
  ACTUAL_SHA="$(shasum -a 256 "$WORK/$ARCHIVE" | awk '{print $1}')"
elif command -v sha256sum >/dev/null 2>&1; then
  ACTUAL_SHA="$(sha256sum "$WORK/$ARCHIVE" | awk '{print $1}')"
else
  echo "kact install: neither shasum nor sha256sum found; refusing unverified install" >&2
  exit 1
fi

if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  echo "kact install: SHA-256 mismatch! expected=$EXPECTED_SHA actual=$ACTUAL_SHA" >&2
  exit 1
fi
echo "SHA-256 verified: $ACTUAL_SHA"

tar -xzf "$WORK/$ARCHIVE" -C "$WORK"
mkdir -p "$INSTALL_DIR"
cp "$WORK/$BUNDLE/kact" "$INSTALL_DIR/.kact.tmp.$$"
chmod 755 "$INSTALL_DIR/.kact.tmp.$$"
mv -f "$INSTALL_DIR/.kact.tmp.$$" "$INSTALL_DIR/kact"
if [ -f "$WORK/$BUNDLE/k3s" ]; then
  cp "$WORK/$BUNDLE/k3s" "$INSTALL_DIR/.k3s.tmp.$$"
  chmod 755 "$INSTALL_DIR/.k3s.tmp.$$"
  mv -f "$INSTALL_DIR/.k3s.tmp.$$" "$INSTALL_DIR/k3s"
fi

echo "Installed kact to $INSTALL_DIR/kact"
"$INSTALL_DIR/kact" --version || true
case ":${PATH}:" in
  *":${INSTALL_DIR}:"*) ;;
  *) echo "Add to PATH: export PATH=\"${INSTALL_DIR}:\$PATH\"" ;;
esac
