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
COMMON_CFLAGS="-arch armv7 -isysroot ${SDK_PATH} -miphoneos-version-min=9.0 -Os -fembed-bitcode-marker=0"

# 1. OpenSSL 3.x (static, ARMv7, no-asm for clean cross-compile)
if [ ! -f "${PREFIX}/lib/libcrypto.a" ]; then
  echo "==> Building OpenSSL ${OPENSSL_VERSION} for armv7-apple-ios9.0..."
  cd "${SRC_DIR}"
  if [ ! -d "openssl-${OPENSSL_VERSION}" ]; then
    curl -fSL "https://www.openssl.org/source/openssl-${OPENSSL_VERSION}.tar.gz" -o openssl.tar.gz
    tar -xzf openssl.tar.gz
  fi
  cd "openssl-${OPENSSL_VERSION}"
  export CROSS_TOP="$(dirname "$(dirname "$(dirname "${SDK_PATH}")")")"
  export CROSS_SDK="$(basename "${SDK_PATH}")"
  export CC="${CC_BIN} ${COMMON_CFLAGS}"
  ./Configure iphoneos-cross \
    no-shared \
    no-asm \
    no-tests \
    no-dso \
    no-ui-console \
    no-engine \
    --prefix="${PREFIX}" \
    --openssldir="${PREFIX}/ssl"
  make -j"$(sysctl -n hw.ncpu)" build_libs
  make install_dev
fi

# 2. libcurl (static, linked against our OpenSSL 3.x)
if [ ! -f "${PREFIX}/lib/libcurl.a" ]; then
  echo "==> Building libcurl ${CURL_VERSION} for armv7-apple-ios9.0..."
  cd "${SRC_DIR}"
  if [ ! -d "curl-${CURL_VERSION}" ]; then
    curl -fSL "https://curl.se/download/curl-${CURL_VERSION}.tar.gz" -o curl.tar.gz
    tar -xzf curl.tar.gz
  fi
  cd "curl-${CURL_VERSION}"
  export CC="${CC_BIN}"
  export AR="${AR_BIN}"
  export RANLIB="${RANLIB_BIN}"
  export CFLAGS="${COMMON_CFLAGS} -I${PREFIX}/include"
  export LDFLAGS="-arch armv7 -isysroot ${SDK_PATH} -miphoneos-version-min=9.0 -L${PREFIX}/lib"
  export LIBS="-lssl -lcrypto"
  ./configure \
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
    --disable-threaded-resolver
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
  mkdir -p "olm-${OLM_VERSION}/build-armv7"
  cd "olm-${OLM_VERSION}/build-armv7"
  cmake .. \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="${SDK_PATH}" \
    -DCMAKE_OSX_ARCHITECTURES=armv7 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=9.0 \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DCMAKE_C_COMPILER="${CC_BIN}" \
    -DCMAKE_CXX_COMPILER="${CXX_BIN}" \
    -DCMAKE_C_FLAGS="${COMMON_CFLAGS}" \
    -DCMAKE_CXX_FLAGS="${COMMON_CFLAGS} -stdlib=libc++" \
    -DBUILD_SHARED_LIBS=OFF \
    -DOLM_TESTS=OFF
  cmake --build . -j"$(sysctl -n hw.ncpu)"
  cmake --install .
fi

echo "==> All static ARMv7 dependencies ready in ${PREFIX}"
ls -lh "${PREFIX}/lib/"libcrypto.a "${PREFIX}/lib/"libssl.a "${PREFIX}/lib/"libcurl.a "${PREFIX}/lib/"libolm.a
