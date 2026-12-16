#!/bin/bash

# Display all commands before executing them.
set -o errexit
set -o errtrace
set -x

DEPOT_TOOLS_REPO="https://chromium.googlesource.com/chromium/tools/depot_tools.git"
DEPOT_TOOLS_DIR="/tmp/depot_tools"

V8_TAG=${V8_TAG:-"15.9.111"}

HOST_ARCH=$(uname -m)
HOST_OS=$(uname -s)

ARCH=${1:-$HOST_ARCH}
case $ARCH in
  x86_64) ARCH=x64 ;;
  aarch64) ARCH=arm64 ;;
esac

if [ -z "$2" ]; then 
  case $HOST_OS in
	"Darwin")
	  OS="mac"
	  ;;
	"Linux")
	  OS="linux"
	  ;;
	*)
	  OS=$HOST_OS
  esac
else 
  OS=$2
fi

ARM_TOOLCHAIN_ARGS=""
FETCH_ARGS=()
IS_CLANG=false
if [ "$OS" = "linux" ] || [ "$OS" = "mac" ]; then
  IS_CLANG=true
fi
if [ "$OS" = "linux" ] && [ "$ARCH" = "arm64" ]; then
  if [ "$HOST_OS" != "Linux" ] || { [ "$HOST_ARCH" != "aarch64" ] && [ "$HOST_ARCH" != "arm64" ]; }; then
    echo "The Linux ARM64 libstdc++ build requires an AArch64 Linux environment." >&2
    exit 1
  fi

  # Use the system libstdc++ ABI so Wasmer can link V8 alongside LLVM.
  # V8's bundled Linux Clang, metagen libclang, and Rust tools are x86-64 only.
  # Temporal uses the host Cargo separately below.
  if [ -z "${CLANG_BASE_PATH:-}" ]; then
    CLANG_BIN=$(command -v clang)
    CLANG_BIN=$(realpath "$CLANG_BIN")
    CLANG_BASE_PATH=${CLANG_BIN%/bin/*}
  fi
  CLANG_VERSION=$("$CLANG_BASE_PATH/bin/clang" -dumpversion)
  CLANG_VERSION=${CLANG_VERSION%%.*}
  ARM_TOOLCHAIN_ARGS="
    clang_base_path = \"$CLANG_BASE_PATH\"
    clang_version = \"$CLANG_VERSION\"
    clang_use_chrome_plugins = false
    enable_rust = false
    v8_use_metagen = false
  "
  FETCH_ARGS=(--nohooks)
fi

if [ ! -d "$DEPOT_TOOLS_DIR" ]
then 
  git clone "$DEPOT_TOOLS_REPO" "$DEPOT_TOOLS_DIR"
fi

export PATH="$PATH:$DEPOT_TOOLS_DIR"
"$DEPOT_TOOLS_DIR/ensure_bootstrap"

# Set up Google's client, including when reusing a standalone V8 checkout.
if [ ! -d v8 ] || [ ! -f .gclient ]
then
  if [ ! -d v8 ]; then
    fetch "${FETCH_ARGS[@]}" v8
  else
    gclient config --name v8 --unmanaged https://chromium.googlesource.com/v8/v8.git
  fi
  if [ "$OS" == "android" ] 
  then
	echo "target_os = [\"android\"];" >> .gclient
	gclient sync
  fi
  if [ "$OS" == "ios" ] 
  then
	echo "target_os = [\"ios\"];" >> .gclient
	gclient sync
  fi
fi

cd v8
git reset --hard
gclient recurse --scm=git -- git reset --hard
git checkout "$V8_TAG"
# Sync deps without hooks to avoid downloading unnecessary test data
# (wasm-spec-tests, wasm-js).
gclient sync --with_branch_heads --with_tags --nohooks
# Run only the hooks required for building
python3 build/util/lastchange.py -o build/util/LASTCHANGE

for patch in ../patches/*.patch; do 
  git apply "$patch"
done

# Build for mksnapshot on the host and, when cross-compiling, for the
# target archive. Use the host Cargo even on ARM64 Linux, where Chromium's
# own Rust toolchain cannot run.
build_temporal() {
  cargo rustc --manifest-path ../temporal/Cargo.toml --locked --release \
    --target-dir out/temporal --target "$1" -- --emit=obj="$PWD/out/temporal/$1.o"
}
build_temporal "$(rustc -vV | sed -n 's/^host: //p')"
case "$OS-$ARCH" in
  android-arm64) build_temporal aarch64-linux-android ;;
  ios-arm64) build_temporal aarch64-apple-ios ;;
esac

# Intl continues to use bundled ICU.
if [ "$OS" == "ios" ]
then
gn gen out/release --args="is_debug=false \
  v8_symbol_level=0 \
  symbol_level = 0 \
  is_component_build=false \
  is_official_build=false \
  use_custom_libcxx=false \
  use_custom_libcxx_for_host=false \
  use_sysroot=false \
  use_glib=false \
  is_clang=$IS_CLANG \
  v8_expose_symbols=true \
  v8_optimized_debug=false \
  v8_enable_sandbox=false \
  v8_enable_i18n_support=true \
  icu_use_data_file=false \
  v8_enable_gdbjit=false \
  v8_use_external_startup_data=false \
  treat_warnings_as_errors=false \
  v8_enable_fast_mksnapshot = true \
  v8_enable_handle_zapping = false \
  v8_enable_pointer_compression = true \
  v8_enable_short_builtin_calls = true \
  v8_monolithic = true \
  v8_deprecation_warnings = false \
  v8_enable_temporal_support = true \
  v8_enable_ecma402_icu4x = false \
  ios_enable_code_signing = false \
  target_cpu=\"$ARCH\" \
  v8_target_cpu=\"$ARCH\" \
  target_os=\"$OS\" \
  target_environment=\"device\" \
  "
else
# Do not link PartitionAlloc or its allocator shim. A standalone V8 build
# defaults to PartitionAlloc as the process's malloc and operator new
# (Linux/macOS) or operator new (Android), which a static libv8.a imposes on
# every embedder: without the thread cache that only Chromium/d8 configure,
# all allocations in the process serialize on one lock, and requests it
# cannot serve abort instead of returning null. Windows already builds
# without the shim (build.ps1).
gn gen out/release --args="is_debug=false \
  v8_symbol_level=0 \
  symbol_level = 0 \
  is_component_build=false \
  is_official_build=false \
  use_custom_libcxx=false \
  use_custom_libcxx_for_host=false \
  use_sysroot=false \
  use_glib=false \
  is_clang=$IS_CLANG \
  v8_expose_symbols=true \
  v8_optimized_debug=false \
  v8_enable_sandbox=false \
  v8_enable_i18n_support=true \
  icu_use_data_file=false \
  v8_enable_gdbjit=false \
  v8_use_external_startup_data=false \
  treat_warnings_as_errors=false \
  v8_enable_fast_mksnapshot = true \
  v8_enable_handle_zapping = false \
  v8_enable_pointer_compression = true \
  v8_deprecation_warnings = false \
  v8_enable_temporal_support = true \
  v8_enable_ecma402_icu4x = false \
  use_allocator_shim = false \
  use_partition_alloc_as_malloc = false \
  enable_backup_ref_ptr_support = false \
  v8_enable_partition_alloc = false \
  target_cpu=\"$ARCH\" \
  v8_target_cpu=\"$ARCH\" \
  target_os=\"$OS\" \
  $ARM_TOOLCHAIN_ARGS
  "
fi

# Chromium's Rust rules use multi-output depslog support that upstream Ninja
# lacks. Always use the DEPS-pinned Chromium Ninja downloaded by gclient sync.
NINJA=./third_party/ninja/ninja

# Showtime!
NINJA_ARGS=()
if [ -n "${NINJA_JOBS:-}" ]; then
  NINJA_ARGS=(-j "$NINJA_JOBS")
fi

if [ "$OS" == "ios" ]; then
  "$NINJA" "${NINJA_ARGS[@]}" -C out/release v8_monolith
else
  "$NINJA" "${NINJA_ARGS[@]}" -C out/release wee8
fi

ls -laR out/release/obj

# Package the output into a proper directory structure:
#   include/         - V8 public headers
#   include/wasm-c-api/wasm.h - Wasm C API header (patched)
#   lib/libv8.a      - The built library
DIST_DIR="out/dist"
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR/include"
mkdir -p "$DIST_DIR/include/wasm-c-api"
mkdir -p "$DIST_DIR/lib"

# Copy V8 public headers (preserving subdirectory structure)
cp -R include/* "$DIST_DIR/include/"
# Remove non-header files
find "$DIST_DIR/include" -type f ! -name "*.h" -delete

# Copy the patched wasm C API header
cp third_party/wasm-api/wasm.h "$DIST_DIR/include/wasm-c-api/wasm.h"

# Copy the library (renamed to libv8.a)
if [ "$OS" == "ios" ]; then
  cp out/release/obj/libv8_monolith.a "$DIST_DIR/lib/libv8.a"
else
  cp out/release/obj/libwee8.a "$DIST_DIR/lib/libv8.a"
fi

echo "=== Distribution layout ==="
find "$DIST_DIR" -type f | sort

if nm --defined-only "$DIST_DIR/lib/libv8.a" 2>/dev/null \
    | grep -Eq ' [TW] _?(malloc|_Znwm)$'; then
  echo "The V8 archive defines malloc or operator new (allocator shim)" >&2
  nm --defined-only "$DIST_DIR/lib/libv8.a" 2>/dev/null \
    | grep -E ' [TW] _?(malloc|free|calloc|_Znwm|_ZdlPv)$' >&2 || true
  exit 1
fi

if [ "$OS" = "linux" ] && command -v readelf >/dev/null 2>&1; then
  if readelf -rW "$DIST_DIR/lib/libv8.a" | grep -Eq 'R_X86_64_TPOFF32|R_AARCH64_TLSLE'; then
    echo "The V8 archive still contains local-exec TLS relocations" >&2
    exit 1
  fi

  if nm -u "$DIST_DIR/lib/libv8.a" | grep -q '__isoc23_'; then
    echo "The V8 archive requires glibc 2.38 C23 symbols" >&2
    nm -u "$DIST_DIR/lib/libv8.a" | grep '__isoc23_' | sort -u >&2
    exit 1
  fi
fi
