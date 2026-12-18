#!/usr/bin/env bash
set -euo pipefail

# Cross-compile Rust `paste_ffi` into Android jniLibs (.so) for arm64-v8a (and optional x86_64).
# Usage:
#   ./scripts/build_android_rust.sh                 # default: arm64-v8a
#   ./scripts/build_android_rust.sh arm64-v8a x86_64
#   ./scripts/build_android_rust.sh all             # arm64-v8a + x86_64

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUST_DIR="$ROOT_DIR/rust"
JNILIBS_DIR="$ROOT_DIR/app/android/app/src/main/jniLibs"
API_LEVEL="${ANDROID_API_LEVEL:-26}"

export PATH="$HOME/.cargo/bin:$PATH"

find_ndk() {
  if [[ -n "${ANDROID_NDK_HOME:-}" && -d "${ANDROID_NDK_HOME}" ]]; then
    echo "$ANDROID_NDK_HOME"
    return
  fi
  local sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
  if [[ -d "$sdk/ndk" ]]; then
    local latest
    latest="$(ls -1 "$sdk/ndk" | sort -V | tail -n 1)"
    if [[ -n "$latest" && -d "$sdk/ndk/$latest" ]]; then
      echo "$sdk/ndk/$latest"
      return
    fi
  fi
  return 1
}

NDK_DIR="$(find_ndk)" || {
  echo "ERROR: Android NDK not found. Install via 'android sdk install ndk' or set ANDROID_NDK_HOME." >&2
  exit 1
}

HOST_TAG="linux-x86_64"
TOOLCHAIN="$NDK_DIR/toolchains/llvm/prebuilt/$HOST_TAG"
if [[ ! -d "$TOOLCHAIN" ]]; then
  echo "ERROR: NDK LLVM toolchain not found at $TOOLCHAIN" >&2
  exit 1
fi

echo "==> Using Android NDK: $NDK_DIR (API $API_LEVEL)"

ABIS=("$@")
if [[ ${#ABIS[@]} -eq 0 ]]; then
  ABIS=("arm64-v8a")
elif [[ "${ABIS[0]}" == "all" ]]; then
  ABIS=("arm64-v8a" "x86_64")
fi

build_abi() {
  local abi="$1"
  local triple=""
  local clang_prefix=""
  local env_triple=""

  case "$abi" in
    arm64-v8a)
      triple="aarch64-linux-android"
      clang_prefix="aarch64-linux-android${API_LEVEL}"
      env_triple="AARCH64_LINUX_ANDROID"
      ;;
    x86_64)
      triple="x86_64-linux-android"
      clang_prefix="x86_64-linux-android${API_LEVEL}"
      env_triple="X86_64_LINUX_ANDROID"
      ;;
    *)
      echo "Unsupported ABI: $abi (supported: arm64-v8a, x86_64)" >&2
      exit 1
      ;;
  esac

  local cc="$TOOLCHAIN/bin/${clang_prefix}-clang"
  local cxx="$TOOLCHAIN/bin/${clang_prefix}-clang++"
  local ar="$TOOLCHAIN/bin/llvm-ar"
  local ranlib="$TOOLCHAIN/bin/llvm-ranlib"
  local strip_bin="$TOOLCHAIN/bin/llvm-strip"

  if [[ ! -x "$cc" ]]; then
    echo "ERROR: NDK clang not found at $cc" >&2
    exit 1
  fi

  echo "==> Building paste_ffi ($abi / $triple)..."
  (
    cd "$RUST_DIR"
    export "CC_${triple//-/_}=$cc"
    export "CXX_${triple//-/_}=$cxx"
    export "AR_${triple//-/_}=$ar"
    export "RANLIB_${triple//-/_}=$ranlib"
    export "CARGO_TARGET_${env_triple}_LINKER=$cc"
    export "CARGO_TARGET_${env_triple}_AR=$ar"
    cargo build --locked --release --target "$triple" -p paste_ffi
  )

  local src_so="$RUST_DIR/target/$triple/release/libpaste_ffi.so"
  local dst_dir="$JNILIBS_DIR/$abi"
  mkdir -p "$dst_dir"
  cp "$src_so" "$dst_dir/libpaste_ffi.so"
  "$strip_bin" --strip-unneeded "$dst_dir/libpaste_ffi.so" || true
  ls -lh "$dst_dir/libpaste_ffi.so"
}

for abi in "${ABIS[@]}"; do
  build_abi "$abi"
done

echo "==> Android Rust FFI build complete."
