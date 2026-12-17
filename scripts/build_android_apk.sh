#!/usr/bin/env bash
set -euo pipefail

# Build Paste Android ARM64 Release APK (Rust FFI + Jetpack Ink + Flutter).
# Automatically forwards HTTP_PROXY/HTTPS_PROXY into GRADLE_OPTS for fast Gradle/Maven downloads.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"

export PATH="$HOME/development/flutter/bin:$HOME/.cargo/bin:$HOME/.local/bin:$PATH"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"

if [[ "${1:-}" == "--rebuild-rust" ]]; then
  shift
  "$ROOT_DIR/scripts/build_android_rust.sh" arm64-v8a
elif [[ ! -f "$APP_DIR/android/app/src/main/jniLibs/arm64-v8a/libpaste_ffi.so" ]]; then
  "$ROOT_DIR/scripts/build_android_rust.sh" arm64-v8a
fi

# Forward shell proxy into JVM system properties so Gradle wrapper & daemon both use it.
PROXY_OPTS="$(python3 - <<'PY'
import os, urllib.parse
opts = []
for scheme, env_keys in [("http", ("HTTP_PROXY", "http_proxy")), ("https", ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"))]:
    val = next((os.environ.get(k) for k in env_keys if os.environ.get(k)), None)
    if val:
        u = urllib.parse.urlparse(val if "://" in val else f"http://{val}")
        if u.hostname and u.port:
            opts.append(f"-D{scheme}.proxyHost={u.hostname}")
            opts.append(f"-D{scheme}.proxyPort={u.port}")
if opts:
    opts.append("-Dhttp.nonProxyHosts=localhost|127.0.0.1")
print(" ".join(opts))
PY
)"

if [[ -n "$PROXY_OPTS" ]]; then
  (cd "$APP_DIR/android" && ./gradlew --stop >/dev/null 2>&1 || true)
  export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} $PROXY_OPTS"
fi

cd "$APP_DIR"
flutter build apk --release --target-platform android-arm64 "$@"
ls -lh "$APP_DIR/build/app/outputs/flutter-apk/app-release.apk"
