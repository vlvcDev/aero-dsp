#!/usr/bin/env bash
# Builds the downloadable Linux app:
#   dist/aero-dsp-<version>-x86_64.AppImage   one file: make executable, run
#   dist/aero-dsp-<version>-x86_64.tar.gz     unpack, run ./install.sh
#
# Runs on Ubuntu 22.04, Debian 12, Fedora 36 and newer (glibc 2.34): the
# engine is linked against an older glibc with zig (cargo-zigbuild) so the
# machine that builds it doesn't decide which distributions can run it.
# Build tools are downloaded once into target/packaging-tools, each checked
# against a pinned SHA-256.
#
# Options (environment):
#   AERO_PACKAGE_JOBS=6      build threads (default 6; the build runs at nice 19)
#   AERO_SKIP_APPIMAGE=1     only the tarball
#   AERO_NATIVE_ENGINE=1     skip zig: plain cargo build (runs only on
#                            distributions at least as new as this one)
set -Eeuo pipefail

REPO=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TOOLS="$REPO/target/packaging-tools"
DIST="$REPO/dist"
JOBS=${AERO_PACKAGE_JOBS:-6}
GLIBC=2.34
VERSION=$(git -C "$REPO" describe --tags --always --dirty 2>/dev/null || echo dev)
NAME="aero-dsp-$VERSION-x86_64"

say() { printf '\033[1;36m%s\033[0m\n' "$*"; }
fail() {
  printf '\033[1;31mError:\033[0m %s\n' "$*" >&2
  exit 1
}

# fetch URL FILE SHA256
fetch() {
  local url=$1 file="$TOOLS/$2" sum=$3
  mkdir -p "$TOOLS"
  if [[ ! -f "$file" ]] || ! echo "$sum  $file" | sha256sum -c --quiet - 2>/dev/null; then
    say "Downloading $2…"
    curl -fsSL -o "$file.part" "$url"
    echo "$sum  $file.part" | sha256sum -c --quiet - || fail "$2 failed its checksum"
    mv "$file.part" "$file"
  fi
}

zig_tools() {
  fetch https://ziglang.org/download/0.14.1/zig-x86_64-linux-0.14.1.tar.xz \
    zig-x86_64-linux-0.14.1.tar.xz \
    24aeeec8af16c381934a6cd7d95c807a8cb2cf7df9fa40d359aa884195c4716c
  fetch https://github.com/rust-cross/cargo-zigbuild/releases/download/v0.24.1/cargo-zigbuild-x86_64-unknown-linux-musl.tar.xz \
    cargo-zigbuild-0.24.1.tar.xz \
    f09b180a517af0e4dd4bffc921bb88e5ab705452a9dd948c61e489b3020c68c2
  [[ -x "$TOOLS/zig-x86_64-linux-0.14.1/zig" ]] ||
    tar -xJf "$TOOLS/zig-x86_64-linux-0.14.1.tar.xz" -C "$TOOLS"
  if [[ ! -x "$TOOLS/bin/cargo-zigbuild" ]]; then
    mkdir -p "$TOOLS/bin"
    tar -xJf "$TOOLS/cargo-zigbuild-0.24.1.tar.xz" -C "$TOOLS/bin" --strip-components=0
    find "$TOOLS/bin" -name cargo-zigbuild -type f -exec mv -f {} "$TOOLS/bin/cargo-zigbuild" \; 2>/dev/null || true
  fi
  export PATH="$TOOLS/bin:$TOOLS/zig-x86_64-linux-0.14.1:$PATH"
}

# A self-contained Python for the capture library (standard library only),
# so players never need one installed. Built for glibc 2.17; trimmed of
# what the library never uses (Tk, IDLE, pip, tests, headers, libpython).
PYTHON_BUILD=cpython-3.12.16+20261026-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz
python_runtime() {
  fetch "https://github.com/astral-sh/python-build-standalone/releases/download/20261026/${PYTHON_BUILD//+/%2B}" \
    "$PYTHON_BUILD" ce4f6d0a6cfdb3bed6e44c2f9affd85943c76a42e25ad3a259002f31d6fb8a20
  PYTHON_DIR="$REPO/target/package/python"
  if [[ ! -x "$PYTHON_DIR/bin/python3" ]]; then
    rm -rf "$PYTHON_DIR"
    mkdir -p "$REPO/target/package"
    tar -xzf "$TOOLS/$PYTHON_BUILD" -C "$REPO/target/package"
    (
      cd "$PYTHON_DIR"
      rm -rf lib/libpython* lib/libtcl* lib/libtk* lib/tcl* lib/tk* lib/itcl* lib/thread* \
        lib/pkgconfig include share \
        lib/python3.12/{test,idlelib,tkinter,ensurepip,lib2to3,pydoc_data,turtledemo,turtle.py,site-packages} \
        lib/python3.12/config-3.12-* lib/python3.12/lib-dynload/_tkinter* \
        bin/pip* bin/idle* bin/pydoc* bin/2to3* bin/python3*-config
      find . -name __pycache__ -prune -exec rm -rf {} +
    )
  fi
}

build_engine() {
  local -a bins=(--bin pedal-engine --bin pedal-capture-info)
  if [[ ${AERO_NATIVE_ENGINE:-0} == 1 ]]; then
    say "Building the engine (native; runs only on this distribution or newer)…"
    (cd "$REPO" && nice -n 19 cargo build --release -j "$JOBS" -p pedal-engine "${bins[@]}")
    ENGINE_DIR="$REPO/target/release"
  else
    zig_tools
    say "Building the engine for glibc $GLIBC (zig)…"
    # bindgen (signalsmith-stretch) needs clang's own headers (stddef.h);
    # zig ships them. cargo-zigbuild sets the underscore form of this
    # variable itself, so use the forms it leaves alone.
    local headers="$TOOLS/zig-x86_64-linux-0.14.1/lib/include"
    (cd "$REPO" && env "BINDGEN_EXTRA_CLANG_ARGS_x86_64-unknown-linux-gnu=-I$headers" \
      BINDGEN_EXTRA_CLANG_ARGS="-I$headers" nice -n 19 cargo zigbuild --release -j "$JOBS" -p pedal-engine \
      --target "x86_64-unknown-linux-gnu.$GLIBC" "${bins[@]}")
    ENGINE_DIR="$REPO/target/x86_64-unknown-linux-gnu/release"
  fi
}

build_ui() {
  say "Building the UI…"
  (cd "$REPO/apps/pedal_ui" && nice -n 19 flutter build linux --release)
  UI_DIR="$REPO/apps/pedal_ui/build/linux/x64/release/bundle"
}

# The newest glibc symbol a binary needs, e.g. 2.34.
needs_glibc() {
  objdump -T "$1" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -V | tail -1
}

assemble() {
  local root=$1
  rm -rf "$root"
  mkdir -p "$root/bin" "$root/lib/aero-dsp/catalog" "$root/share/aero-dsp/test-audio" \
    "$root/share/applications" "$root/share/icons/hicolor/scalable/apps"
  install -m 755 "$REPO/packaging/linux/aero-dsp" "$root/bin/aero-dsp"
  install -m 755 "$ENGINE_DIR/pedal-engine" "$ENGINE_DIR/pedal-capture-info" "$root/lib/aero-dsp/"
  strip "$root/lib/aero-dsp/pedal-engine" "$root/lib/aero-dsp/pedal-capture-info"
  cp -a "$UI_DIR" "$root/lib/aero-dsp/ui"
  cp -a "$PYTHON_DIR" "$root/lib/aero-dsp/python"
  (cd "$REPO/services/catalog" &&
    find pedal_catalog -name '*.py' -exec install -D -m 644 {} "$root/lib/aero-dsp/catalog/{}" \;)
  [[ -f "$REPO/data/sense/model.onnx" ]] || "$REPO/tools/fetch_sense_model.sh"
  mkdir -p "$root/share/aero-dsp/sense"
  install -m 644 "$REPO/data/sense/model.onnx" "$REPO/data/sense/tokenizer.json" \
    "$REPO/deploy/sense/NOTICE" "$root/share/aero-dsp/sense/"
  install -m 644 "$REPO/data/test-audio/guitarjam-184.wav" "$REPO/data/test-audio/README.md" \
    "$root/share/aero-dsp/test-audio/"
  install -m 644 "$REPO/packaging/linux/aero-dsp.desktop" "$root/share/applications/"
  install -m 644 "$REPO/packaging/linux/aero-dsp.svg" "$root/share/icons/hicolor/scalable/apps/"
}

python_runtime
build_engine
build_ui

for binary in "$ENGINE_DIR/pedal-engine" "$UI_DIR/pedal_ui"; do
  printf '  %s needs glibc %s\n' "$(basename "$binary")" "$(needs_glibc "$binary")"
done

mkdir -p "$DIST"
STAGE="$REPO/target/package/$NAME"

say "Making the tarball…"
assemble "$STAGE"
install -m 755 "$REPO/packaging/linux/install.sh" "$STAGE/install.sh"
cat >"$STAGE/README.txt" <<'EOF'
AERO>>DSP for Linux

  ./install.sh     adds AERO>>DSP to your app menu (no admin password)
  bin/aero-dsp     or just run it from here

Your captures, IRs, presets and riffs are kept in ~/.local/share/aero-dsp,
so updating or removing the app never touches them. Logs are in
~/.local/state/aero-dsp.

Window off screen or the wrong size? Run:  bin/aero-dsp --reset-window
EOF
tar -C "$(dirname "$STAGE")" -czf "$DIST/$NAME.tar.gz" "$NAME"

if [[ ${AERO_SKIP_APPIMAGE:-0} != 1 ]]; then
  say "Making the AppImage…"
  fetch https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
    appimagetool-1.9.1-x86_64.AppImage \
    ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0
  chmod +x "$TOOLS/appimagetool-1.9.1-x86_64.AppImage"
  APPDIR="$REPO/target/package/AppDir"
  assemble "$APPDIR/usr"
  ln -sfn usr/bin/aero-dsp "$APPDIR/AppRun"
  cp "$REPO/packaging/linux/aero-dsp.desktop" "$REPO/packaging/linux/aero-dsp.svg" "$APPDIR/"
  ln -sfn aero-dsp.svg "$APPDIR/.DirIcon"
  ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 nice -n 19 \
    "$TOOLS/appimagetool-1.9.1-x86_64.AppImage" --no-appstream "$APPDIR" "$DIST/$NAME.AppImage"
fi

say "Done:"
ls -lh "$DIST"/"$NAME"*
