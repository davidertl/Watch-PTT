#!/usr/bin/env bash
# Lädt libopus 1.6.1 (Xiph.Org), prüft die SHA-256-Prüfsumme und legt die Quellen ab für:
#   - Android (NDK/CMake):   third_party/opus/
#   - Apple (SwiftPM C-Target): apple/Packages/OpusKit/Sources/COpus/upstream/
# Idempotent. Die Quellen werden nicht eingecheckt (.gitignore).
set -euo pipefail

OPUS_VERSION="1.6.1"
# Quelle der Prüfsumme: https://downloads.xiph.org/releases/opus/SHA256SUMS.txt
OPUS_SHA256="6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1"
OPUS_URL="https://downloads.xiph.org/releases/opus/opus-${OPUS_VERSION}.tar.gz"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
THIRD_PARTY="$ROOT/third_party"
TARGET="$THIRD_PARTY/opus"
APPLE_TARGET="$ROOT/apple/Packages/OpusKit/Sources/COpus/upstream"
STAMP="$TARGET/.watchptt-version"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else shasum -a 256 "$1" | awk '{print $1}'; fi
}

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$OPUS_VERSION" ]; then
  echo "[fetch-libopus] libopus $OPUS_VERSION bereits vorhanden: $TARGET"
else
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  echo "[fetch-libopus] Lade $OPUS_URL"
  curl -fsSL -o "$TMP/opus.tar.gz" "$OPUS_URL"
  ACTUAL="$(sha256_of "$TMP/opus.tar.gz")"
  if [ "$ACTUAL" != "$OPUS_SHA256" ]; then
    echo "[fetch-libopus] FEHLER: SHA-256 stimmt nicht (erwartet $OPUS_SHA256, erhalten $ACTUAL)" >&2
    exit 1
  fi
  mkdir -p "$TMP/x"
  tar xzf "$TMP/opus.tar.gz" -C "$TMP/x"
  rm -rf "$TARGET"
  mkdir -p "$THIRD_PARTY"
  mv "$TMP/x/opus-${OPUS_VERSION}" "$TARGET"
  echo "$OPUS_VERSION" > "$STAMP"
  echo "[fetch-libopus] libopus $OPUS_VERSION entpackt nach $TARGET"
fi

# Apple: nur die Bibliotheksquellen in das SwiftPM-Paket kopieren
if [ -d "$ROOT/apple/Packages/OpusKit" ]; then
  rm -rf "$APPLE_TARGET"
  mkdir -p "$APPLE_TARGET"
  for d in celt silk src include; do
    [ -d "$TARGET/$d" ] && cp -R "$TARGET/$d" "$APPLE_TARGET/"
  done
  # dnn/: nur Header (Deep-PLC/DRED/OSCE sind nicht aktiviert, Header werden ggf. inkludiert)
  if [ -d "$TARGET/dnn" ]; then
    mkdir -p "$APPLE_TARGET/dnn"
    find "$TARGET/dnn" -maxdepth 1 -name '*.h' -exec cp {} "$APPLE_TARGET/dnn/" \;
  fi
  cp "$TARGET/COPYING" "$APPLE_TARGET/COPYING"
  echo "[fetch-libopus] Quellen für SwiftPM kopiert nach $APPLE_TARGET"
fi
