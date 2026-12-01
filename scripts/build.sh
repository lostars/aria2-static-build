#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

[[ $# -eq 3 ]] || fail "Usage: $0 <version> <linux|macos|windows> <x64|arm64>"
version=$1
target_os=$2
target_arch=$3
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Expected an aria2 version such as 1.37.0."
case "$target_arch" in
  x64) cpu=x86_64 ;;
  arm64) cpu=aarch64 ;;
  *) fail "Unsupported architecture: $target_arch" ;;
esac

host_os=$(uname -s)
host_arch=$(uname -m)
case "$target_os" in
  linux)
    [[ $host_os == Linux && $host_arch == "$cpu" && -f /etc/alpine-release ]] ||
      fail "Linux builds require Alpine Linux on the target architecture."
    ;;
  macos)
    [[ $target_arch != arm64 ]] || cpu=arm64
    [[ $host_os == Darwin && $host_arch == "$cpu" ]] ||
      fail "macOS builds require a native $cpu runner."
    ;;
  windows)
    [[ $host_os == Linux && $host_arch == x86_64 ]] ||
      fail "Windows cross-builds require an x86_64 Linux host with glibc."
    ;;
  *) fail "Unsupported OS: $target_os" ;;
esac

if [[ $host_os == Darwin ]]; then
  jobs=${JOBS:-$(sysctl -n hw.ncpu)}
else
  jobs=${JOBS:-$(nproc)}
fi
[[ $jobs =~ ^[1-9][0-9]*$ ]] || fail "JOBS must be a positive integer."

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output="$root/build/dist"
mkdir -p "$output"
work=$(mktemp -d "$root/build/aria2.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
deps="$work/deps"
package="$work/package"
mkdir -p "$package/bin"

download_tar() {
  local url=$1 dest=$2 checksum=${3:-} archive
  archive="$work/${url##*/}"
  curl --proto '=https' --fail --silent --show-error --location --retry 3 \
    --connect-timeout 30 --output "$archive" "$url"
  if [[ -n $checksum ]]; then
    if [[ $host_os == Darwin ]]; then
      printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -
    else
      printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c -
    fi
  fi
  mkdir -p "$dest"
  tar -xf "$archive" --strip-components=1 -C "$dest"
}

build_openssl() {
  local target=$1
  local openssl_version=3.5.9
  download_tar "https://github.com/openssl/openssl/releases/download/openssl-$openssl_version/openssl-$openssl_version.tar.gz" \
    openssl 603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
  (
    cd openssl
    # Build the legacy provider into libcrypto for aria2's startup.
    perl ./Configure "$target" no-shared no-module no-tests \
      --prefix="$deps" --libdir=lib --openssldir=/etc/ssl
    make -j "$jobs" install_dev
  )
  mkdir -p "$package/licenses"
  cp openssl/LICENSE.txt "$package/licenses/openssl.txt"
}

build_cmake_dependency() {
  local source=$1
  shift
  cmake -S "$source" -B "$source/build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$deps" -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.10 "${cmake_platform[@]}" "$@"
  cmake --build "$source/build" --parallel "$jobs"
  cmake --install "$source/build"
}

build_dependencies() {
  download_tar https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz zlib \
    02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584
  build_cmake_dependency zlib -DZLIB_BUILD_STATIC=ON -DZLIB_BUILD_SHARED=OFF -DZLIB_BUILD_TESTING=OFF
  if [[ $target_os == windows ]]; then
    # zlib's MinGW archive is libzs.a, but its pkg-config file uses -lz.
    ln -s libzs.a "$deps/lib/libz.a"
  fi

  download_tar https://github.com/libexpat/libexpat/releases/download/R_2_11_0/expat-2.11.0.tar.gz expat \
    b3e3fcbb629e4d357a9cc0af5b146b85959bcf1cefe87e529d2c0a9234be737f
  build_cmake_dependency expat -DEXPAT_SHARED_LIBS=OFF -DEXPAT_BUILD_PKGCONFIG=ON \
    -DEXPAT_BUILD_DOCS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_BUILD_TOOLS=OFF

  download_tar https://github.com/c-ares/c-ares/releases/download/v1.34.9/c-ares-1.34.9.tar.gz cares \
    9364b70a12eb59a06830fb488d9357f90100dff0d98b23ea3593a183d43e6f2f
  build_cmake_dependency cares -DCARES_STATIC=ON -DCARES_SHARED=OFF -DCARES_BUILD_TOOLS=OFF

  download_tar https://www.sqlite.org/2026/sqlite-autoconf-3540100.tar.gz sqlite \
    926ef8d3eab93fbf6e06011901273eec076b25594a4e1cdadd50c987f4f6d64e
  "$CC" -O2 -DSQLITE_OMIT_LOAD_EXTENSION -c sqlite/sqlite3.c -o sqlite/sqlite3.o
  "$AR" rcs "$deps/lib/libsqlite3.a" sqlite/sqlite3.o
  cp sqlite/sqlite3.h "$deps/include/"

  download_tar https://libssh2.org/download/libssh2-1.11.1.tar.gz libssh2 \
    d9ec76cbe34db98eec3539fe2c899d26b0c837cb3eb466a56b0f109cabf658f7
  build_cmake_dependency libssh2 -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DBUILD_EXAMPLES=OFF -DBUILD_TESTING=OFF -DZLIB_ROOT="$deps" -DZLIB_USE_STATIC_LIBS=ON \
    "${ssh_crypto[@]}"
  mkdir -p "$package/licenses"
  cp expat/COPYING "$package/licenses/expat.txt"
  cp zlib/LICENSE "$package/licenses/zlib.txt"
  cp cares/LICENSE.md "$package/licenses/c-ares.txt"
  cp libssh2/COPYING "$package/licenses/libssh2.txt"
}

# Keep the third-party libraries in a private prefix for this target.
configure_args=(--enable-static --disable-shared --enable-bittorrent --enable-metalink
  --disable-nls --without-libuv --without-libxml2 --with-libexpat
  --with-libcares --with-libz --with-sqlite3 --with-libssh2 --without-gnutls
  --without-libgmp --without-libnettle --without-libgcrypt --without-appletls)
strip_tool='strip'
exe=aria2c
extension=tar.gz
unset PKG_CONFIG_PATH
export PKG_CONFIG_LIBDIR="$deps/lib/pkgconfig"
export PKG_CONFIG=pkg-config
export CXXFLAGS="-O2 -std=c++17"

case "$target_os" in
  linux)
    export CC=gcc CXX=g++ AR=ar
    build_openssl "linux-$cpu"
    cmake_platform=()
    ssh_crypto=(-DCRYPTO_BACKEND=OpenSSL -DOPENSSL_USE_STATIC_LIBS=ON -DOPENSSL_ROOT_DIR="$deps")
    configure_args+=(ARIA2_STATIC=yes --without-wintls --with-openssl)
    ;;
  macos)
    export CC=clang CXX=clang++ AR=ar
    export MACOSX_DEPLOYMENT_TARGET=15.0
    SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
    export SDKROOT
    build_openssl "darwin64-$cpu"
    cmake_platform=(-DCMAKE_OSX_ARCHITECTURES="$cpu"
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET")
    ssh_crypto=(-DCRYPTO_BACKEND=OpenSSL -DOPENSSL_USE_STATIC_LIBS=ON -DOPENSSL_ROOT_DIR="$deps")
    # Only request static libraries from pkg-config so clang can still link libSystem.
    export PKG_CONFIG="pkg-config --static"
    export LDFLAGS="-Wl,-dead_strip ${LDFLAGS:-}"
    # aria2 uses SecRandomCopyBytes on macOS regardless of its TLS backend.
    export LIBS="-framework Security ${LIBS:-}"
    configure_args+=(--without-wintls --with-openssl)
    ;;
  windows)
    toolchain=llvm-mingw-20261117-ucrt-ubuntu-22.04-x86_64.tar.xz
    download_tar "https://github.com/mstorsjo/llvm-mingw/releases/download/20261117/$toolchain" llvm-mingw \
      e7a15a49a2ea95e9f3d8a9d0cfabe5052a4b10fb4777cc54de5a8c27b64bb701
    export PATH="$work/llvm-mingw/bin:$PATH"
    triple="$cpu-w64-mingw32"
    export CC="$triple-gcc" CXX="$triple-g++" AR=llvm-ar RANLIB=llvm-ranlib
    export CPPFLAGS="-DCARES_STATICLIB -DXML_STATIC"
    export LDFLAGS="-static"
    cmake_platform=(-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR="$cpu"
      -DCMAKE_C_COMPILER="$CC" -DCMAKE_RC_COMPILER="$triple-windres")
    ssh_crypto=(-DCRYPTO_BACKEND=WinCNG -DENABLE_ECDSA_WINCNG=ON)
    configure_args+=(ARIA2_STATIC=yes --with-wintls --without-openssl --host="$triple")
    strip_tool=llvm-strip
    exe=aria2c.exe
    extension=zip
    ;;
esac

build_dependencies
export SQLITE3_CFLAGS="-I$deps/include" SQLITE3_LIBS="$deps/lib/libsqlite3.a"

source_sha256=
if [[ $version == 1.37.0 ]]; then
  source_sha256=60a420ad7085eb616cb6e2bdf0a7206d68ff3d37fb5a956dc44242eb2f79b66b
fi
download_tar "https://github.com/aria2/aria2/releases/download/release-$version/aria2-$version.tar.xz" \
  aria2 "$source_sha256"
cd aria2
if [[ $target_os == windows ]]; then
  if [[ $version == 1.37.0 ]]; then
    # Current libc++ no longer exposes these iterator declarations through other headers.
    iterator_uses='std::(advance|back_inserter|distance|front_inserter|inserter|istream_iterator|iterator_traits|make_move_iterator|move_iterator|next|ostream_iterator|prev|reverse_iterator)\b'
    for source in src/*.{cc,h}; do
      if grep -Eq "$iterator_uses" "$source" && ! grep -Eq '^#[[:space:]]*include <iterator>' "$source"; then
        sed -i '/^\/\* copyright --> \*\/$/a #include <iterator>' "$source"
      fi
    done
    # The MinGW compatibility headers must preserve SIZE_MAX for libc++.
    sed -i '/^#  undef SIZE_MAX$/d' src/{gai_strerror,getaddrinfo,gettimeofday}.h
    # Winsock 2 provides the socket APIs needed on both Windows architectures.
    sed -i 's/ -lwsock32 / /' configure
  fi
  configure_args+=(--build="$(./config.guess)")
fi
if ! ./configure "${configure_args[@]}"; then
  tail -n 150 config.log >&2
  exit 1
fi
make -j "$jobs"
install -m 755 "src/$exe" "$package/bin/$exe"
install -m 644 COPYING "$package/COPYING"
"$strip_tool" "$package/bin/$exe"
binary="$package/bin/$exe"

case "$target_os" in
  linux)
    headers=$(readelf -W -h -l -d "$binary")
    cpu_name="Advanced Micro Devices X86-64"
    [[ $target_arch == x64 ]] || cpu_name=AArch64
    [[ $headers == *"Machine:"*"$cpu_name"* ]] || fail "Unexpected ELF architecture."
    if grep -Eq '^[[:space:]]*INTERP[[:space:]]|\(NEEDED\)' <<< "$headers"; then
      fail "Linux executable has shared library dependencies."
    fi
    ;;
  macos)
    [[ $(lipo -archs "$binary") == "$cpu" ]] || fail "Unexpected Mach-O architecture."
    dylibs=$(otool -L "$binary")
    printf '%s\n' "$dylibs"
    awk 'NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {bad=1} END {exit bad}' <<< "$dylibs" ||
      fail "macOS executable links to a non-system dylib."
    if grep -Eq '/lib(z|sqlite3|expat|cares|ssh2|ssl|crypto)(\.|[[:space:]])' <<< "$dylibs"; then
      fail "macOS executable links to a shared copy of a bundled library."
    fi
    ;;
  windows)
    headers=$(llvm-readobj --file-headers --coff-imports "$binary")
    machine=AMD64
    [[ $target_arch == x64 ]] || machine=ARM64
    grep -q "Machine: IMAGE_FILE_MACHINE_$machine " <<< "$headers" || fail "Unexpected PE architecture."
    imports=$(awk '/^[[:space:]]*Name: .*\.[dD][lL][lL]$/ {print tolower($2)}' <<< "$headers")
    printf '%s\n' "$imports"
    [[ -n $imports ]] || fail "Could not read PE imports."
    if grep -Eiv '^(api-ms-win-.*|advapi32|bcrypt|crypt32|dnsapi|iphlpapi|kernel32|msvcrt|ntdll|ole32|secur32|shell32|ucrtbase|user32|winmm|ws2_32)\.dll$' <<< "$imports"; then
      fail "Windows executable imports a non-system DLL."
    fi
    ;;
esac

if [[ $target_os != windows ]]; then
  mkdir "$work/empty-openssl-modules"
  if ! version_info=$(OPENSSL_CONF=/dev/null OPENSSL_MODULES="$work/empty-openssl-modules" "$binary" --version); then
    fail "aria2c failed to start without external OpenSSL modules."
  fi
  printf '%s\n' "$version_info"
  [[ ${version_info%%$'\n'*} == "aria2 version $version" ]] || fail "Unexpected aria2 version."
fi

asset="aria2-$version-$target_os-$target_arch.$extension"
if [[ $extension == zip ]]; then
  (cd "$package" && zip -qr "$work/$asset" bin COPYING licenses)
else
  COPYFILE_DISABLE=1 tar -czf "$work/$asset" -C "$package" .
fi
mv -f "$work/$asset" "$output/$asset"
printf '%s\n' "$output/$asset"
