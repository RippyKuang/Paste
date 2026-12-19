#!/usr/bin/env bash
# Package an ARM64 APK from build_android_apk.sh. Use a fresh output directory.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
apk="$root/app/build/app/outputs/flutter-apk/app-release.apk"
out="${1:-$root/dist}"
signer="${ANDROID_HOME:-$HOME/Android/Sdk}/build-tools/36.0.0/apksigner"
mkdir -p "$out"

if [[ -z "${ANDROID_KEYSTORE_BASE64:-}${ANDROID_KEY_ALIAS:-}${ANDROID_STORE_PASSWORD:-}${ANDROID_KEY_PASSWORD:-}" ]]; then
  echo 'No release key configured. Keeping the test signature.'
  target="$out/Paste-android-arm64-test.apk"
  cp "$apk" "$target"
else
  : "${ANDROID_KEYSTORE_BASE64:?Missing Android keystore}"
  : "${ANDROID_KEY_ALIAS:?Missing Android key alias}"
  : "${ANDROID_STORE_PASSWORD:?Missing Android keystore password}"
  : "${ANDROID_KEY_PASSWORD:?Missing Android key password}"
  keystore="$(mktemp)"
  trap 'unlink "$keystore"' EXIT
  printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 --decode > "$keystore"
  target="$out/Paste-android-arm64.apk"
  "$signer" sign --ks "$keystore" --ks-key-alias "$ANDROID_KEY_ALIAS" \
    --ks-pass env:ANDROID_STORE_PASSWORD --key-pass env:ANDROID_KEY_PASSWORD \
    --v4-signing-enabled false --out "$target" "$apk"
fi
"$signer" verify --verbose "$target"
unzip -tq "$target" lib/arm64-v8a/libpaste_ffi.so
python3 - "$target" "$root/LICENSE" <<'PY'
import gzip
import sys
from pathlib import Path
from zipfile import ZipFile

with ZipFile(sys.argv[1]) as apk:
    notices = gzip.decompress(apk.read("assets/flutter_assets/NOTICES.Z"))
    if b"paste_app\n\n" + Path(sys.argv[2]).read_bytes() not in notices:
        sys.exit("APK does not contain the project license under paste_app")
PY
