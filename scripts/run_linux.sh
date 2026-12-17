#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.cargo/bin:$HOME/development/flutter/bin:$PATH"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> [1/2] Building Rust Core (paste_ffi release)..."
(cd "$ROOT_DIR/rust" && cargo build --release -p paste_ffi)

echo "==> [2/2] Launching Paste Flutter Linux Desktop..."
cd "$ROOT_DIR/app"
exec flutter run -d linux "$@"
