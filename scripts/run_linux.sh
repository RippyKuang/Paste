#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.cargo/bin:$HOME/development/flutter/bin:$PATH"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> [1/2] Building Rust Core (paste_ffi release)..."
(cd "$ROOT_DIR/rust" && cargo build --locked --release -p paste_ffi)

cd "$ROOT_DIR/app"
if [[ "${1:-}" == "--install-launcher" ]]; then
  echo "==> [2/2] Building and registering the Linux desktop launcher..."
  flutter build linux --release
  case "$(uname -m)" in
    x86_64) arch=x64 ;;
    aarch64) arch=arm64 ;;
    *) arch="$(uname -m)" ;;
  esac
  bundle="$PWD/build/linux/$arch/release/bundle"
  id=dev.paste.paste_app
  data_dir="${XDG_DATA_HOME:-$HOME/.local/share}"
  install -Dm644 "$bundle/share/icons/hicolor/512x512/apps/$id.png" "$data_dir/icons/hicolor/512x512/apps/$id.png"
  mkdir -p "$data_dir/applications"
  desktop-file-install --dir="$data_dir/applications" --set-key=Exec \
    --set-value="\"$bundle/paste_app\"" "$bundle/share/applications/$id.desktop"
  touch "$data_dir/icons/hicolor"
  exit 0
fi
echo "==> [2/2] Launching Paste Flutter Linux Desktop..."
exec flutter run -d linux "$@"
