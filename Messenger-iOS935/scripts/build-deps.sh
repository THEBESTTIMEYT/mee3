#!/usr/bin/env bash
set -euo pipefail

# Cross-compiles OpenSSL 3.x, libcurl, and libolm v3.2.15 statically
# for armv7-apple-ios9.0 using iPhoneOS13.5.sdk.

SDK_PATH="${1:?Usage: build-deps.sh <path-to-iPhoneOS13.5.sdk>}"
DEPS_ROOT="$(pwd)/deps"
PREFIX="${DEPS_ROOT}/prefix"
SRC_DIR="${DEPS_ROOT}/src"

OPENSSL_VERSION="3.0.15"
CURL_VERSION="8.9.1"
OLM_VERSION="3.2.15"

mkdir -p "${PREFIX}/include" "${PREFIX}/lib" "${SRC_DIR}"

CC_BIN="$(xcrun -f clang)"
CXX_BIN="$(xcrun -f clang++)"
AR_BIN="$(xcrun -f ar)"
RANLIB_BIN="$(xcrun -f ranlib)"
COMMON_CFLAGS="-arch armv7 -isysroot ${SDK_PATH} -miphoneos-version-min=9.0 -Os"

# Detect Xcode 15/16 legacy linker flag for 32-bit armv7 compatibility
LD_CLASSIC_FLAG=""
TMP_DIR="$(mktemp -d)"
printf 'int main(void){return 0;}\n' > "${TMP_DIR}/probe.c"
if "${CC_BIN}" -arch armv7 -isysroot "${SDK_PATH}" -miphoneos-version-min=9.0 -Wl,-ld_classic "${TMP_DIR}/probe.c" -o "${TMP_DIR}/probe" >/dev/null 2>&1; then
  LD_CLASSIC_FLAG="-Wl,-ld_classic"
  echo "==> Detected ld_classic support; enabling -Wl,-ld_classic for armv7 linking"
else
  echo "==> ld_classic not available/needed; using default linker"
fi
rm -rf "${TMP_DIR}"

COMMON_LDFLAGS="-arch armv7 -isysroot ${SDK_PATH} -miphoneos-version-min=9.0 ${LD_CLASSIC_FLAG}"

# 1. OpenSSL 3.x (static, ARMv7, no-asm for clean cross-compile)
if [ ! -f "${PREFIX}/lib/libcrypto.a" ]; then
  echo "==> Building OpenSSL ${OPENSSL_VERSION} for armv7-apple-ios9.0..."
  cd "${SRC_DIR}"
  if [ ! -d "openssl-${OPENSSL_VERSION}" ]; then
    curl --retry 5 --retry-delay 3 --retry-all-errors -fSL "https://www.openssl.org/source/openssl-${OPENSSL_VERSION}.tar.gz" -o openssl.tar.gz
    tar -xzf openssl.tar.gz
  fi
  cd "openssl-${OPENSSL_VERSION}"
  export CROSS_TOP="$(dirname "$(dirname "${SDK_PATH}")")"
  export CROSS_SDK="$(basename "${SDK_PATH}")"
  export CC="${CC_BIN} ${COMMON_CFLAGS}"
  export AR="${AR_BIN}"
  export RANLIB="${RANLIB_BIN}"
  unset CFLAGS CXXFLAGS LDFLAGS LIBS CPPFLAGS || true
  ./Configure iphoneos-cross \
    no-shared \
    no-asm \
    no-async \
    no-tests \
    no-dso \
    no-ui-console \
    no-engine \
    -DBROKEN_CLANG_ATOMICS \
    --libdir=lib \
    --prefix="${PREFIX}" \
    --openssldir="${PREFIX}/ssl"
  make -j"$(sysctl -n hw.ncpu)" build_libs
  make install_dev
fi

echo "==> Verifying OpenSSL static archives..."
ls -lh "${PREFIX}/lib/libcrypto.a" "${PREFIX}/lib/libssl.a"
lipo -info "${PREFIX}/lib/libcrypto.a" || file "${PREFIX}/lib/libcrypto.a"
lipo -info "${PREFIX}/lib/libssl.a" || file "${PREFIX}/lib/libssl.a"
TMP_SYMS="$(mktemp)"
nm -g "${PREFIX}/lib/libcrypto.a" > "${TMP_SYMS}" 2>&1 || true
if ! grep -q "HMAC_Update" "${TMP_SYMS}"; then
  echo "::error::HMAC_Update symbol not found in ${PREFIX}/lib/libcrypto.a"
  echo "==> First 30 lines of nm output:"
  head -n 30 "${TMP_SYMS}" || true
  rm -f "${TMP_SYMS}"
  exit 1
fi
echo "==> Found HMAC_Update symbol(s):"
grep "HMAC_Update" "${TMP_SYMS}" | head -n 5 || true
rm -f "${TMP_SYMS}"

# Verify a real armv7 link test against libcrypto.a before running curl configure
TMP_SSL="$(mktemp -d)"
cat > "${TMP_SSL}/ssl_probe.c" <<'EOF'
#include <openssl/hmac.h>
int main(void) { return HMAC_Update(0, 0, 0); }
EOF
if ! "${CC_BIN}" ${COMMON_CFLAGS} -I"${PREFIX}/include" "${TMP_SSL}/ssl_probe.c" \
  ${COMMON_LDFLAGS} -L"${PREFIX}/lib" -lssl -lcrypto -ldl -lpthread -o "${TMP_SSL}/ssl_probe"; then
  echo "::error::OpenSSL armv7 link probe failed! Showing compiler/linker error above."
  rm -rf "${TMP_SSL}"
  exit 1
fi
rm -rf "${TMP_SSL}"
echo "==> OpenSSL armv7 link probe passed!"

# 2. libcurl (static, linked against our OpenSSL 3.x)
if [ ! -f "${PREFIX}/lib/libcurl.a" ]; then
  echo "==> Building libcurl ${CURL_VERSION} for armv7-apple-ios9.0..."
  cd "${SRC_DIR}"
  if [ ! -d "curl-${CURL_VERSION}" ]; then
    curl --retry 5 --retry-delay 3 --retry-all-errors -fSL "https://curl.se/download/curl-${CURL_VERSION}.tar.gz" -o curl.tar.gz
    tar -xzf curl.tar.gz
  fi
  cd "curl-${CURL_VERSION}"
  export CC="${CC_BIN}"
  export AR="${AR_BIN}"
  export RANLIB="${RANLIB_BIN}"
  export CFLAGS="${COMMON_CFLAGS} -I${PREFIX}/include"
  export CPPFLAGS="${COMMON_CFLAGS} -I${PREFIX}/include"
  export LDFLAGS="${COMMON_LDFLAGS} -L${PREFIX}/lib"
  export LIBS="-ldl -lpthread -lz"
  export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig"
  export PKG_CONFIG_LIBDIR="${PREFIX}/lib/pkgconfig"
  if ! ./configure \
    --host=arm-apple-darwin \
    --prefix="${PREFIX}" \
    --enable-static \
    --disable-shared \
    --with-openssl="${PREFIX}" \
    --without-ca-bundle \
    --without-ca-path \
    --without-libpsl \
    --without-brotli \
    --without-zstd \
    --without-nghttp2 \
    --without-libidn2 \
    --without-librtmp \
    --disable-ldap \
    --disable-ftp \
    --disable-file \
    --disable-dict \
    --disable-telnet \
    --disable-tftp \
    --disable-rtsp \
    --disable-pop3 \
    --disable-imap \
    --disable-smb \
    --disable-smtp \
    --disable-gopher \
    --disable-mqtt \
    --disable-manual \
    --disable-docs \
    --disable-threaded-resolver; then
    echo "::error::libcurl configure failed. Last 120 lines of config.log:"
    tail -n 120 config.log || true
    exit 1
  fi
  make -j"$(sysctl -n hw.ncpu)"
  make install
fi

# 3. libolm v3.2.15 (static, ARMv7 — enables outbound & inbound Olm + Megolm)
if [ ! -f "${PREFIX}/lib/libolm.a" ]; then
  echo "==> Building libolm ${OLM_VERSION} for armv7-apple-ios9.0..."
  cd "${SRC_DIR}"
  if [ ! -d "olm-${OLM_VERSION}" ]; then
    git clone --depth 1 --branch "${OLM_VERSION}" https://gitlab.matrix.org/matrix-org/olm.git "olm-${OLM_VERSION}"
  fi
  # Fix upstream libolm bug rejected by Apple Clang 16/17 (Xcode 16.4):
  # 'other_pos' is incremented so it must be pointer-to-const, not const pointer.
  python3 -c "
from pathlib import Path
p = Path('olm-${OLM_VERSION}/include/olm/list.hh')
text = p.read_text()
fixed = text.replace('T * const other_pos = other._data;', 'T const * other_pos = other._data;')
if fixed != text:
    p.write_text(fixed)
    print('==> Patched libolm include/olm/list.hh (other_pos)')
"
  rm -rf "olm-${OLM_VERSION}/build-armv7"
  mkdir -p "olm-${OLM_VERSION}/build-armv7"
  cd "olm-${OLM_VERSION}/build-armv7"

  LIBCPP_INC=""
  TOOLCHAIN_CXX_INC="$(dirname "$(dirname "${CXX_BIN}")")/include/c++/v1"
  IPHONE_SDK_CXX_INC="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)/usr/include/c++/v1"
  MACOS_SDK_CXX_INC="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)/usr/include/c++/v1"
  for candidate in "${SDK_PATH}/usr/include/c++/v1" "${TOOLCHAIN_CXX_INC}" "${IPHONE_SDK_CXX_INC}" "${MACOS_SDK_CXX_INC}"; do
    if [ -f "${candidate}/cstddef" ]; then
      LIBCPP_INC="${candidate}"
      break
    fi
  done
  if [ -z "${LIBCPP_INC}" ]; then
    echo "::error::Could not locate libc++ headers (cstddef) in SDK or Xcode toolchain"
    exit 1
  fi
  echo "==> Using libc++ headers from: ${LIBCPP_INC}"

  OLM_CXX_FLAGS="${COMMON_CFLAGS} -stdlib=libc++ -isystem ${LIBCPP_INC}"
  cmake .. \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="${SDK_PATH}" \
    -DCMAKE_OSX_ARCHITECTURES=armv7 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=9.0 \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_C_COMPILER="${CC_BIN}" \
    -DCMAKE_CXX_COMPILER="${CXX_BIN}" \
    -DCMAKE_C_FLAGS="${COMMON_CFLAGS}" \
    -DCMAKE_CXX_FLAGS="${OLM_CXX_FLAGS}" \
    -DCMAKE_EXE_LINKER_FLAGS="${LD_CLASSIC_FLAG}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DOLM_TESTS=OFF
  cmake --build . -j"$(sysctl -n hw.ncpu)"
  cmake --install .
fi

echo "==> All static ARMv7 dependencies ready in ${PREFIX}"
ls -lh "${PREFIX}/lib/"libcrypto.a "${PREFIX}/lib/"libssl.a "${PREFIX}/lib/"libcurl.a "${PREFIX}/lib/"libolm.a
