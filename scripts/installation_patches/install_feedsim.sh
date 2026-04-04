#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.
#
# PATCHED FOR STAMPEDE3 (Rocky Linux 9):
# - Skips dnf install - uses loaded modules instead
# - Skips compiling cmake - uses system cmake/4.1.1
# - Skips compiling boost - uses system boost/1.86.0
# - Builds all required deps locally (no root needed)
# - Skips any dep that is already compiled
# - Patches all third-party cmake/source files inline
#
# Requires: module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0

set -Eeuo pipefail

FEEDSIM_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd -P)
BENCHPRESS_ROOT="$(readlink -f "$FEEDSIM_ROOT/../..")"
FEEDSIM_ROOT_SRC="${BENCHPRESS_ROOT}/benchmarks/feedsim"
FEEDSIM_THIRD_PARTY_SRC="${FEEDSIM_ROOT_SRC}/third_party"
LOCAL_PREFIX="${FEEDSIM_THIRD_PARTY_SRC}/local"
OPENSSL_PREFIX="${FEEDSIM_THIRD_PARTY_SRC}/build-deps"
echo "BENCHPRESS_ROOT is ${BENCHPRESS_ROOT}"

source "${BENCHPRESS_ROOT}/packages/common/os-distro.sh"

cleanup() {
  trap - SIGINT SIGTERM ERR EXIT
}

msg() {
  echo >&2 -e "${1-}"
}

die() {
  local msg=$1
  local code=${2-1}
  msg "$msg"
  exit "$code"
}

# SKIPPED: dnf install - using Stampede3 modules instead
msg "[SKIPPED] dnf install - using loaded modules"
msg "Using: $(gcc --version | head -1)"
msg "Using: $(cmake --version | head -1)"
msg "Using: $(ninja --version)"
msg "Using Boost from: ${TACC_BOOST_DIR}"

mkdir -p "${LOCAL_PREFIX}/bin"
mkdir -p "${LOCAL_PREFIX}/lib"
mkdir -p "${OPENSSL_PREFIX}"

mkdir -p "${BENCHPRESS_ROOT}/benchmarks/feedsim"
cd "${BENCHPRESS_ROOT}/benchmarks"

cp "${BENCHPRESS_ROOT}/packages/feedsim/run.sh" "${FEEDSIM_ROOT_SRC}/run.sh"
cp "${BENCHPRESS_ROOT}/packages/feedsim/run-feedsim-multi.sh" "${FEEDSIM_ROOT_SRC}/run-feedsim-multi.sh"
chmod u+x "${FEEDSIM_ROOT_SRC}/run.sh"
chmod u+x "${FEEDSIM_ROOT_SRC}/run-feedsim-multi.sh"

msg "Installing third-party dependencies..."
cp -r "${BENCHPRESS_ROOT}/packages/feedsim/third_party" "${FEEDSIM_ROOT_SRC}"
if ! [ -d "${FEEDSIM_ROOT_SRC}/src" ]; then
    mv "${FEEDSIM_THIRD_PARTY_SRC}/src" "${FEEDSIM_ROOT_SRC}/src"
else
    msg "[SKIPPED] ${FEEDSIM_ROOT_SRC}/src already exists"
    rm -rf "${FEEDSIM_THIRD_PARTY_SRC}/src"
fi
cd "${FEEDSIM_THIRD_PARTY_SRC}"

msg "[SKIPPED] cmake-3.14.5 - using system cmake"

# Installing gengetopt (skip docs to avoid makeinfo requirement)
if ! [ -f "${LOCAL_PREFIX}/bin/gengetopt" ]; then
    wget "https://ftp.gnu.org/gnu/gengetopt/gengetopt-2.23.tar.xz"
    tar -xf "gengetopt-2.23.tar.xz"
    cd "gengetopt-2.23"
    ./configure --prefix="${LOCAL_PREFIX}"
    make -j"$(nproc)" -C gl
    make -j"$(nproc)" -C src
    cp src/gengetopt "${LOCAL_PREFIX}/bin/"
    cd ../
else
    msg "[SKIPPED] gengetopt (already compiled)"
fi

export PATH="${LOCAL_PREFIX}/bin:${PATH}"

msg "[SKIPPED] boost - using system boost/1.86.0 module"

# Installing gflags
if ! [ -f "${LOCAL_PREFIX}/lib/libgflags.so" ]; then
    [ -d "gflags-2.2.2" ] || {
        wget "https://github.com/gflags/gflags/archive/refs/tags/v2.2.2.tar.gz" -O "gflags-2.2.2.tar.gz"
        tar -xzf "gflags-2.2.2.tar.gz"
    }
    cd "gflags-2.2.2"
    mkdir -p build && cd build
    cmake -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_INSTALL_PREFIX="${LOCAL_PREFIX}" \
          -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
    make -j"$(nproc)" && make install
    cd ../../
else
    msg "[SKIPPED] gflags (already compiled)"
fi

# Installing glog
if ! [ -f "${LOCAL_PREFIX}/lib64/libglog.so" ]; then
    [ -d "glog-0.4.0" ] || {
        wget "https://github.com/google/glog/archive/refs/tags/v0.4.0.tar.gz" -O "glog-0.4.0.tar.gz"
        tar -xzf "glog-0.4.0.tar.gz"
    }
    cd "glog-0.4.0"
    mkdir -p build && cd build
    cmake -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_INSTALL_PREFIX="${LOCAL_PREFIX}" \
          -DCMAKE_PREFIX_PATH="${LOCAL_PREFIX}" \
          -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
    make -j"$(nproc)" && make install
    cd ../../
else
    msg "[SKIPPED] glog (already compiled)"
fi

# Installing JEMalloc
if ! [ -f "${LOCAL_PREFIX}/lib/libjemalloc.so" ]; then
    [ -d "jemalloc-5.2.1" ] || {
        wget "https://github.com/jemalloc/jemalloc/releases/download/5.2.1/jemalloc-5.2.1.tar.bz2"
        bunzip2 "jemalloc-5.2.1.tar.bz2"
        tar -xvf "jemalloc-5.2.1.tar"
    }
    cd "jemalloc-5.2.1"
    ./configure --prefix="${LOCAL_PREFIX}" --enable-prof
    make -j"$(nproc)" && make install
    cd ../
else
    msg "[SKIPPED] jemalloc (already compiled)"
fi

# Installing libevent
if ! [ -f "${LOCAL_PREFIX}/lib/libevent-2.1.so.7" ]; then
    [ -d "libevent-2.1.11-stable" ] || {
        wget "https://github.com/libevent/libevent/releases/download/release-2.1.11-stable/libevent-2.1.11-stable.tar.gz"
        tar -xzf "libevent-2.1.11-stable.tar.gz"
    }
    cd "libevent-2.1.11-stable"
    ./configure --prefix="${LOCAL_PREFIX}"
    make -j"$(nproc)" && make install
    cd ../
else
    msg "[SKIPPED] libevent (already compiled)"
fi

# Installing lz4
if ! [ -f "${LOCAL_PREFIX}/lib/liblz4.so" ]; then
    [ -d "lz4-1.9.4" ] || {
        wget "https://github.com/lz4/lz4/releases/download/v1.9.4/lz4-1.9.4.tar.gz"
        tar -xzf "lz4-1.9.4.tar.gz"
    }
    cd "lz4-1.9.4"
    make -j"$(nproc)" PREFIX="${LOCAL_PREFIX}" && make install PREFIX="${LOCAL_PREFIX}"
    cd ../
else
    msg "[SKIPPED] lz4 (already compiled)"
fi

# Installing snappy
if ! [ -f "${LOCAL_PREFIX}/lib64/libsnappy.a" ]; then
    [ -d "snappy-1.1.9" ] || {
        wget "https://github.com/google/snappy/archive/refs/tags/1.1.9.tar.gz" -O "snappy-1.1.9.tar.gz"
        tar -xzf "snappy-1.1.9.tar.gz"
    }
    cd "snappy-1.1.9"
    mkdir -p build && cd build
    cmake -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_INSTALL_PREFIX="${LOCAL_PREFIX}" \
          -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
          -DSNAPPY_BUILD_TESTS=OFF \
          -DSNAPPY_BUILD_BENCHMARKS=OFF ../
    make -j"$(nproc)" && make install
    cd ../../
else
    msg "[SKIPPED] snappy (already compiled)"
fi

# Installing double-conversion
if ! [ -f "${LOCAL_PREFIX}/lib64/libdouble-conversion.a" ]; then
    [ -d "double-conversion-3.3.0" ] || {
        wget "https://github.com/google/double-conversion/archive/refs/tags/v3.3.0.tar.gz" -O "double-conversion-3.3.0.tar.gz"
        tar -xzf "double-conversion-3.3.0.tar.gz"
    }
    cd "double-conversion-3.3.0"
    mkdir -p build && cd build
    cmake -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_INSTALL_PREFIX="${LOCAL_PREFIX}" \
          -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
    make -j"$(nproc)" && make install
    cd ../../
else
    msg "[SKIPPED] double-conversion (already compiled)"
fi

# Installing libiberty (from binutils)
if ! [ -f "${LOCAL_PREFIX}/lib/libiberty.a" ]; then
    [ -d "binutils-2.40" ] || {
        wget "https://ftp.gnu.org/gnu/binutils/binutils-2.40.tar.gz"
        tar -xzf "binutils-2.40.tar.gz"
    }
    cd "binutils-2.40"
    ./configure --prefix="${LOCAL_PREFIX}" --enable-install-libiberty
    make -j"$(nproc)" all-libiberty && make install-libiberty
    cd ../
else
    msg "[SKIPPED] libiberty (already compiled)"
fi

# Installing libsodium
if ! [ -f "${LOCAL_PREFIX}/lib/libsodium.so" ]; then
    [ -d "libsodium-1.0.18" ] || {
        wget "https://github.com/jedisct1/libsodium/releases/download/1.0.18-RELEASE/libsodium-1.0.18.tar.gz"
        tar -xzf "libsodium-1.0.18.tar.gz"
    }
    cd "libsodium-1.0.18"
    ./configure --prefix="${LOCAL_PREFIX}"
    make -j"$(nproc)" && make install
    cd ../
else
    msg "[SKIPPED] libsodium (already compiled)"
fi

# Installing openssl 1.1.1b
if ! [ -f "${OPENSSL_PREFIX}/lib/libssl.so" ]; then
    [ -d "openssl" ] || \
        git clone --branch OpenSSL_1_1_1b --depth 1 https://github.com/openssl/openssl.git
    cd "openssl"
    ./config --prefix="${OPENSSL_PREFIX}"
    make -j"$(nproc)" && make install
    cd ../
else
    msg "[SKIPPED] openssl (already compiled)"
fi

# Symlink lib64 libs into lib for cmake discovery
for f in $(find "${LOCAL_PREFIX}/lib64" -maxdepth 1 -name "*.so*" -o -name "*.a" 2>/dev/null); do
    ln -sf "$f" "${LOCAL_PREFIX}/lib/$(basename $f)" 2>/dev/null || true
done
mkdir -p "${LOCAL_PREFIX}/lib/cmake"
for d in $(find "${LOCAL_PREFIX}/lib64/cmake" -maxdepth 1 -mindepth 1 -type d 2>/dev/null); do
    ln -sf "$d" "${LOCAL_PREFIX}/lib/cmake/$(basename $d)" 2>/dev/null || true
done

msg "Installing third-party dependencies ... DONE"

# Populate third party submodules
cd "${FEEDSIM_ROOT_SRC}/src"
msg "Checking out submodules..."
while read -r submod; do
    REPO="$(echo "$submod" | cut -d ' ' -f 1)"
    COMMIT="$(echo "$submod" | cut -d ' ' -f 2)"
    SUBMOD_DIR="$(echo "$submod" | cut -d ' ' -f 3)"
    if ! [ -d "${SUBMOD_DIR}" ]; then
        mkdir -p "${SUBMOD_DIR}"
        git clone "${REPO}" "${SUBMOD_DIR}"
        pushd "${SUBMOD_DIR}"
        git checkout "${COMMIT}"
        popd
    else
        msg "[SKIPPED] ${SUBMOD_DIR} already exists"
    fi
done < "${FEEDSIM_ROOT}/submodules.txt"

# Apply CentOS 9 compatibility patches
REPOS_TO_PATCH=(folly wangle rsocket-cpp)
for repo in "${REPOS_TO_PATCH[@]}"; do
    pushd "third_party/$repo" || exit 1
    git apply --check "${FEEDSIM_ROOT}/patches/centos-9-compatibility/${repo}.diff" 2>/dev/null && \
        git apply "${FEEDSIM_ROOT}/patches/centos-9-compatibility/${repo}.diff" && \
        msg "Applied centos-9 patch for ${repo}" || msg "[SKIPPED] centos-9 patch for ${repo}"
    popd || exit 1
done

# ============================================================
# Apply all Stampede3 compatibility patches
# ============================================================
msg "Applying Stampede3 compatibility patches..."

# Fix cmake_minimum_required across all third-party CMakeLists
find "${FEEDSIM_ROOT_SRC}/src/third_party" -name "CMakeLists.txt" \
    -exec sed -i 's/cmake_minimum_required *(VERSION *\([0-9]*\.[0-9]*\(\.[0-9]*\)*\))/cmake_minimum_required(VERSION \1...3.5)/g' {} \;

# folly-deps.cmake: glog, double-conversion, OpenSSL
sed -i "s|find_package(DoubleConversion MODULE REQUIRED)|set(DOUBLE_CONVERSION_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(DOUBLE_CONVERSION_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(DOUBLE_CONVERSION_LIBRARY \"${LOCAL_PREFIX}/lib64/libdouble-conversion.a\")\nset(DOUBLE_CONVERSION_LIBRARIES \"${LOCAL_PREFIX}/lib64/libdouble-conversion.a\")\nfind_package(DoubleConversion MODULE REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/folly/CMake/folly-deps.cmake"

sed -i "s|find_package(Glog MODULE)|set(GLOG_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(GLOG_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(GLOG_LIBRARY \"${LOCAL_PREFIX}/lib64/libglog.so\")\nset(GLOG_LIBRARIES \"${LOCAL_PREFIX}/lib64/libglog.so\")\nfind_package(Glog MODULE)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/folly/CMake/folly-deps.cmake"

sed -i "s|find_package(OpenSSL MODULE REQUIRED)|set(OPENSSL_ROOT_DIR \"${OPENSSL_PREFIX}\")\nset(OPENSSL_INCLUDE_DIR \"${OPENSSL_PREFIX}/include\")\nset(OPENSSL_SSL_LIBRARY \"${OPENSSL_PREFIX}/lib/libssl.so\")\nset(OPENSSL_CRYPTO_LIBRARY \"${OPENSSL_PREFIX}/lib/libcrypto.so\")\nfind_package(OpenSSL MODULE REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/folly/CMake/folly-deps.cmake"

# folly AtFork.cpp: missing system_error include
sed -i '1s/^/#include <system_error>\n/' \
    "${FEEDSIM_ROOT_SRC}/src/third_party/folly/folly/detail/AtFork.cpp"

# fizz: glog, double-conversion, OpenSSL, sodium
sed -i "s|find_package(Glog REQUIRED)|set(GLOG_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(GLOG_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(GLOG_LIBRARY \"${LOCAL_PREFIX}/lib64/libglog.so\")\nset(GLOG_LIBRARIES \"${LOCAL_PREFIX}/lib64/libglog.so\")\nfind_package(Glog REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/fizz/fizz/CMakeLists.txt"

sed -i "s|find_package(DoubleConversion REQUIRED)|set(DOUBLE_CONVERSION_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(DOUBLE_CONVERSION_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(DOUBLE_CONVERSION_LIBRARY \"${LOCAL_PREFIX}/lib64/libdouble-conversion.a\")\nset(DOUBLE_CONVERSION_LIBRARIES \"${LOCAL_PREFIX}/lib64/libdouble-conversion.a\")\nfind_package(DoubleConversion REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/fizz/fizz/CMakeLists.txt"

sed -i "s|find_package(OpenSSL REQUIRED)|set(OPENSSL_ROOT_DIR \"${OPENSSL_PREFIX}\")\nset(OPENSSL_INCLUDE_DIR \"${OPENSSL_PREFIX}/include\")\nset(OPENSSL_SSL_LIBRARY \"${OPENSSL_PREFIX}/lib/libssl.so\")\nset(OPENSSL_CRYPTO_LIBRARY \"${OPENSSL_PREFIX}/lib/libcrypto.so\")\nfind_package(OpenSSL REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/fizz/fizz/CMakeLists.txt"

sed -i "s|find_package(Sodium REQUIRED)|set(sodium_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(sodium_LIBRARY_RELEASE \"${LOCAL_PREFIX}/lib/libsodium.so\")\nset(sodium_LIBRARY_DEBUG \"${LOCAL_PREFIX}/lib/libsodium.so\")\nset(sodium_LIBRARIES \"${LOCAL_PREFIX}/lib/libsodium.so\")\nfind_package(Sodium REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/fizz/fizz/CMakeLists.txt"

# wangle: glog, double-conversion, OpenSSL
sed -i "s|find_package(Glog REQUIRED)|set(GLOG_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(GLOG_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(GLOG_LIBRARY \"${LOCAL_PREFIX}/lib64/libglog.so\")\nset(GLOG_LIBRARIES \"${LOCAL_PREFIX}/lib64/libglog.so\")\nfind_package(Glog REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/wangle/wangle/CMakeLists.txt"

sed -i "s|find_package(DoubleConversion REQUIRED)|set(DOUBLE_CONVERSION_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(DOUBLE_CONVERSION_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(DOUBLE_CONVERSION_LIBRARY \"${LOCAL_PREFIX}/lib64/libdouble-conversion.a\")\nset(DOUBLE_CONVERSION_LIBRARIES \"${LOCAL_PREFIX}/lib64/libdouble-conversion.a\")\nfind_package(DoubleConversion REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/wangle/wangle/CMakeLists.txt"

sed -i "s|find_package(OpenSSL REQUIRED)|set(OPENSSL_ROOT_DIR \"${OPENSSL_PREFIX}\")\nset(OPENSSL_INCLUDE_DIR \"${OPENSSL_PREFIX}/include\")\nset(OPENSSL_SSL_LIBRARY \"${OPENSSL_PREFIX}/lib/libssl.so\")\nset(OPENSSL_CRYPTO_LIBRARY \"${OPENSSL_PREFIX}/lib/libcrypto.so\")\nfind_package(OpenSSL REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/wangle/wangle/CMakeLists.txt"

# wangle SSLUtil.h: OpenSSL 3.x ptr type fix
python3 -c "
path = '${FEEDSIM_ROOT_SRC}/src/third_party/wangle/wangle/ssl/SSLUtil.h'
with open(path) as f:
    content = f.read()
content = content.replace('using ex_data_dup_ptr_arg_t = void**;', 'using ex_data_dup_ptr_arg_t = void*;')
with open(path, 'w') as f:
    f.write(content)
print('Patched SSLUtil.h')
"

# rsocket-cpp: glog
sed -i "s|find_package(Glog REQUIRED)|set(GLOG_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(GLOG_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(GLOG_LIBRARY \"${LOCAL_PREFIX}/lib64/libglog.so\")\nset(GLOG_LIBRARIES \"${LOCAL_PREFIX}/lib64/libglog.so\")\nfind_package(Glog REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/rsocket-cpp/CMakeLists.txt"

sed -i "s|find_package(Glog REQUIRED)|set(GLOG_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(GLOG_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(GLOG_LIBRARY \"${LOCAL_PREFIX}/lib64/libglog.so\")\nset(GLOG_LIBRARIES \"${LOCAL_PREFIX}/lib64/libglog.so\")\nfind_package(Glog REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/rsocket-cpp/yarpl/CMakeLists.txt"

# fbthrift: glog, OpenSSL
sed -i "s|find_package(Glog REQUIRED)|set(GLOG_INCLUDE_DIR \"${LOCAL_PREFIX}/include\")\nset(GLOG_INCLUDE_DIRS \"${LOCAL_PREFIX}/include\")\nset(GLOG_LIBRARY \"${LOCAL_PREFIX}/lib64/libglog.so\")\nset(GLOG_LIBRARIES \"${LOCAL_PREFIX}/lib64/libglog.so\")\nfind_package(Glog REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/fbthrift/CMakeLists.txt"

sed -i "s|find_package(OpenSSL REQUIRED)|set(OPENSSL_ROOT_DIR \"${OPENSSL_PREFIX}\")\nset(OPENSSL_INCLUDE_DIR \"${OPENSSL_PREFIX}/include\")\nset(OPENSSL_SSL_LIBRARY \"${OPENSSL_PREFIX}/lib/libssl.so\")\nset(OPENSSL_CRYPTO_LIBRARY \"${OPENSSL_PREFIX}/lib/libcrypto.so\")\nfind_package(OpenSSL REQUIRED)|" \
    "${FEEDSIM_ROOT_SRC}/src/third_party/fbthrift/CMakeLists.txt"

msg "All Stampede3 compatibility patches applied."

mkdir -p build && cd build/

FS_CFLAGS="${BP_CFLAGS:--O3 -DNDEBUG} -I${TACC_BOOST_INC}"
FS_CXXFLAGS="${BP_CXXFLAGS:--O3 -DNDEBUG} -I${TACC_BOOST_INC}"
FS_LDFLAGS="${BP_LDFLAGS:-} -latomic -Wl,--export-dynamic"

BP_CC=gcc
BP_CXX=g++

cmake -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_PREFIX_PATH="${OPENSSL_PREFIX};${LOCAL_PREFIX};${LOCAL_PREFIX}/lib64;${TACC_BOOST_DIR}" \
    -DCMAKE_C_COMPILER="$BP_CC" \
    -DCMAKE_CXX_COMPILER="$BP_CXX" \
    -DCMAKE_C_FLAGS_RELEASE="$FS_CFLAGS" \
    -DCMAKE_CXX_FLAGS_RELEASE="$FS_CXXFLAGS" \
    -DCMAKE_EXE_LINKER_FLAGS_RELEASE="$FS_LDFLAGS" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    ../
ninja -j"$(nproc)" -v
