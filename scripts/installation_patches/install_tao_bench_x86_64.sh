#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.
#
# PATCHED FOR STAMPEDE3 (Rocky Linux 9):
# - Skips dnf install - uses loaded modules and feedsim local deps if available
# - Builds all required deps locally if feedsim deps not present
# - Puts build artifacts in benchmarks_data/shared/build/ (cleaned after install)
# - Removes --with-mpi, --with-python, --with-graph_parallel from boost
# - Fixes zlib download URL
# - Uses export for env vars
#
# Requires: module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0

set -Eeuo pipefail

BPKGS_TAO_BENCH_ROOT="$(dirname "$(readlink -f "$0")")"
BENCHPRESS_ROOT="$(readlink -f "$BPKGS_TAO_BENCH_ROOT/../..")"
COMMON_DIR="${BENCHPRESS_ROOT}/packages/common"
TAO_BENCH_ROOT="${BENCHPRESS_ROOT}/benchmarks/tao_bench"
TAO_BENCH_DEPS="${TAO_BENCH_ROOT}/build-deps"
FOLLY_BUILD_ROOT="${TAO_BENCH_ROOT}/build-folly"

# Shared build dir - cleaned after install (shared with feedsim)
REPO_ROOT="$(readlink -f "${BENCHPRESS_ROOT}/..")"
BUILD_DIR="${REPO_ROOT}/benchmarks_data/shared/build"

# Use FeedSim's local deps if available, otherwise build our own
FEEDSIM_LOCAL="${BENCHPRESS_ROOT}/benchmarks/feedsim/third_party/local"
if [ -d "${FEEDSIM_LOCAL}" ] && [ -f "${FEEDSIM_LOCAL}/lib/libgflags.so" ]; then
    echo "[REUSING] FeedSim pre-built deps from ${FEEDSIM_LOCAL}"
    DEP_PREFIX="${FEEDSIM_LOCAL}"
else
    echo "[BUILDING] FeedSim deps not found, building independently"
    DEP_PREFIX="${TAO_BENCH_ROOT}/local"
    mkdir -p "${DEP_PREFIX}/bin" "${DEP_PREFIX}/lib"
fi

if [ -z "${OPENSSL_BRANCH+x}" ]; then
    OPENSSL_BRANCH="openssl-3.3.2"
fi

echo "[SKIPPED] dnf install - using loaded modules"
echo "Using: $(gcc --version | head -1)"
echo "Using: $(cmake --version | head -1)"

mkdir -p "${TAO_BENCH_DEPS}/lib" "${TAO_BENCH_DEPS}/include"
mkdir -p "${BUILD_DIR}"
pushd "${TAO_BENCH_ROOT}"

# Build independent deps only if not reusing FeedSim's
if [ "${DEP_PREFIX}" != "${FEEDSIM_LOCAL}" ]; then
    cd "${BUILD_DIR}"

    if ! [ -f "${DEP_PREFIX}/lib/libgflags.so" ]; then
        wget -nc "https://github.com/gflags/gflags/archive/refs/tags/v2.2.2.tar.gz" -O "gflags-2.2.2.tar.gz"
        tar -xzf "gflags-2.2.2.tar.gz"
        cd "gflags-2.2.2" && mkdir -p build && cd build
        cmake -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
              -DCMAKE_INSTALL_PREFIX="${DEP_PREFIX}" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
        make -j"$(nproc)" && make install
        cd "${BUILD_DIR}"
    else
        echo "[SKIPPED] gflags (already compiled)"
    fi

    if ! [ -f "${DEP_PREFIX}/lib64/libglog.so" ]; then
        wget -nc "https://github.com/google/glog/archive/refs/tags/v0.4.0.tar.gz" -O "glog-0.4.0.tar.gz"
        tar -xzf "glog-0.4.0.tar.gz"
        cd "glog-0.4.0" && mkdir -p build && cd build
        cmake -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
              -DCMAKE_INSTALL_PREFIX="${DEP_PREFIX}" \
              -DCMAKE_PREFIX_PATH="${DEP_PREFIX}" \
              -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
        make -j"$(nproc)" && make install
        cd "${BUILD_DIR}"
    else
        echo "[SKIPPED] glog (already compiled)"
    fi

    if ! [ -f "${DEP_PREFIX}/lib/libevent-2.1.so.7" ]; then
        wget -nc "https://github.com/libevent/libevent/releases/download/release-2.1.8-stable/libevent-2.1.8-stable.tar.gz" || \
        wget -nc "https://github.com/libevent/libevent/releases/download/release-2.1.11-stable/libevent-2.1.11-stable.tar.gz"
        tar -xzf "libevent-*.tar.gz" 2>/dev/null || true
        cd libevent-*/
        ./autogen.sh && ./configure --prefix="${DEP_PREFIX}"
        make -j"$(nproc)" && make install
        cd "${BUILD_DIR}"
    else
        echo "[SKIPPED] libevent (already compiled)"
    fi

    # Symlink lib64 -> lib
    mkdir -p "${DEP_PREFIX}/lib/cmake"
    for f in $(find "${DEP_PREFIX}/lib64" -maxdepth 1 \( -name "*.so*" -o -name "*.a" \) 2>/dev/null); do
        ln -sf "$f" "${DEP_PREFIX}/lib/$(basename $f)" 2>/dev/null || true
    done
    for d in $(find "${DEP_PREFIX}/lib64/cmake" -maxdepth 1 -mindepth 1 -type d 2>/dev/null); do
        ln -sf "$d" "${DEP_PREFIX}/lib/cmake/$(basename $d)" 2>/dev/null || true
    done

    cd "${TAO_BENCH_ROOT}"
fi

# Symlink libevent into TAO_BENCH_DEPS
ln -sf "${DEP_PREFIX}/lib/libevent"* "${TAO_BENCH_DEPS}/lib/" 2>/dev/null || true
ln -sf "${DEP_PREFIX}/include/event"* "${TAO_BENCH_DEPS}/include/" 2>/dev/null || true
for h in evdns.h evhttp.h evrpc.h evutil.h; do
    ln -sf "${DEP_PREFIX}/include/${h}" "${TAO_BENCH_DEPS}/include/" 2>/dev/null || true
done
mkdir -p "${TAO_BENCH_DEPS}/lib/pkgconfig"
find "${DEP_PREFIX}/lib/pkgconfig" -name "libevent*" \
    -exec ln -sf {} "${TAO_BENCH_DEPS}/lib/pkgconfig/" \; 2>/dev/null || true

# OpenSSL 3.3.2
if ! [ -f "${TAO_BENCH_DEPS}/lib/libssl.so" ]; then
    [ -d "openssl" ] || \
        git clone --branch "${OPENSSL_BRANCH}" --depth 1 https://github.com/openssl/openssl.git
    pushd openssl/
    ./config --prefix="${TAO_BENCH_DEPS}" --libdir=lib
    make -j"$(nproc)" && make install
    popd
else
    echo "[SKIPPED] OpenSSL ${OPENSSL_BRANCH} (already compiled)"
fi

# Folly via getdeps.py
if ! [ -d "folly" ]; then
    git clone https://github.com/facebook/folly
else
    echo "[DOWNLOADED] folly"
fi
pushd folly
git checkout v2024.06.24.00
sed -i 's/FOLLY_ALWAYS_INLINE//g' "${TAO_BENCH_ROOT}/folly/folly/experimental/symbolizer/StackTrace.cpp"
sed -i '/--with-graph_parallel/d' build/fbcode_builder/manifests/boost
sed -i '/--with-mpi/d' build/fbcode_builder/manifests/boost
sed -i '/--with-python/d' build/fbcode_builder/manifests/boost
sed -i 's|url = https://zlib.net/zlib-1.3.1.tar.gz|url = https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz|' \
    build/fbcode_builder/manifests/zlib
OPENSSL_ROOT_DIR="${TAO_BENCH_DEPS}" ./build/fbcode_builder/getdeps.py --allow-system-packages build \
    --scratch-path "${FOLLY_BUILD_ROOT}"
popd

# Build memcached (tao_bench_server)
rm -rf memcached-1.6.5
curl http://www.memcached.org/files/memcached-1.6.5.tar.gz > memcached-1.6.5.tar.gz
tar -zxf memcached-1.6.5.tar.gz
pushd memcached-1.6.5
if ! [ -f "config.h.in" ]; then ./autogen.sh; fi

patch -p1 -i "${BPKGS_TAO_BENCH_ROOT}/0001-tao_bench_memcached.diff"
patch -p1 -i "${BPKGS_TAO_BENCH_ROOT}/0002-tao_bench_memcached_oom_handling.diff"
patch -p1 -i "${BPKGS_TAO_BENCH_ROOT}/0003-tao_bench_thread_pool_naming.diff"
patch -p1 -i "${BPKGS_TAO_BENCH_ROOT}/0006-tao_bench_slow_thread_use_semaphore.diff"
patch -p1 -i "${BPKGS_TAO_BENCH_ROOT}/0007-tao_bench_smart_nanosleep.diff"
patch -p1 -i "${BPKGS_TAO_BENCH_ROOT}/0008-tao_bench_count_nanosleeps.diff"

FOLLY_INSTALLED_PATH="${FOLLY_BUILD_ROOT}/installed/folly"
FMT_INSTALLED_PATH="$(find "${FOLLY_BUILD_ROOT}/installed" -maxdepth 1 -name "fmt-*" | head -n1)"
GLOG_INSTALLED="$(find "${FOLLY_BUILD_ROOT}/installed" -maxdepth 1 -name "glog-*" | head -n1)"
GFLAGS_INSTALLED="$(find "${FOLLY_BUILD_ROOT}/installed" -maxdepth 1 -name "gflags-*" | head -n1)"

if ! [ -d "${FOLLY_INSTALLED_PATH}/lib64" ]; then
    ln -s -f "${FOLLY_INSTALLED_PATH}/lib" "${FOLLY_INSTALLED_PATH}/lib64"
fi
if ! [ -d "${FMT_INSTALLED_PATH}" ]; then
    echo "Cannot find path to fmt" && exit 1
fi

ln -sf "${GLOG_INSTALLED}/lib64/pkgconfig/libglog.pc" "${GLOG_INSTALLED}/lib64/pkgconfig/glog.pc" 2>/dev/null || true

LOCAL_BIN="${TAO_BENCH_DEPS}/bin"
mkdir -p "${LOCAL_BIN}"
[ -f "${LOCAL_BIN}/aclocal-1.16" ] || ln -s "$(which aclocal)" "${LOCAL_BIN}/aclocal-1.16"
[ -f "${LOCAL_BIN}/automake-1.16" ] || ln -s "$(which automake)" "${LOCAL_BIN}/automake-1.16"
export PATH="${LOCAL_BIN}:${PATH}"

export PKG_CONFIG_PATH="${GLOG_INSTALLED}/lib64/pkgconfig:${GFLAGS_INSTALLED}/lib/pkgconfig"
export LDFLAGS="-L${GLOG_INSTALLED}/lib64 -L${DEP_PREFIX}/lib -L${DEP_PREFIX}/lib64"
export CPPFLAGS="-I${GLOG_INSTALLED}/include -I${DEP_PREFIX}/include"

./configure --with-folly="${FOLLY_INSTALLED_PATH}" --with-fmt="${FMT_INSTALLED_PATH}" \
            --with-libssl="${TAO_BENCH_DEPS}" \
            --disable-coverage --enable-tls
make -j"$(nproc)"

cp memcached "${TAO_BENCH_ROOT}/tao_bench_server"
cp "${BPKGS_TAO_BENCH_ROOT}/db_items.json" "${TAO_BENCH_ROOT}/"
cp "${BPKGS_TAO_BENCH_ROOT}/leader_sizes.json" "${TAO_BENCH_ROOT}/"
cp -r "${COMMON_DIR}/affinitize" "${TAO_BENCH_ROOT}/"
popd # memcached-1.6.5

# Build memtier (tao_bench_client)
pushd "${TAO_BENCH_ROOT}"
rm -rf memtier_client
git clone https://github.com/RedisLabs/memtier_benchmark memtier_client
pushd memtier_client
git checkout 7bea7c63c5e95fea061366b95494bf730c5ca0d4
git apply --check "${BPKGS_TAO_BENCH_ROOT}/0005-tao_bench_client_memtier_20230615.diff" && \
    git apply "${BPKGS_TAO_BENCH_ROOT}/0005-tao_bench_client_memtier_20230615.diff"
autoreconf --force --install
PKG_CONFIG_PATH="${TAO_BENCH_DEPS}/lib/pkgconfig" ./configure --enable-tls
make -j"$(nproc)" || ( automake --add-missing && make -j"$(nproc)" )
cp memtier_benchmark "${TAO_BENCH_ROOT}/tao_bench_client"
popd
popd # TAO_BENCH_ROOT

tar -zxf "${COMMON_DIR}/certs.tar.gz" -C "${TAO_BENCH_ROOT}/"
popd # pushed at start

# Clean build artifacts (keep only compiled outputs)
echo "Cleaning up build artifacts..."
rm -rf "${TAO_BENCH_ROOT}/memcached-1.6.5" \
       "${TAO_BENCH_ROOT}/memcached-1.6.5.tar.gz" \
       "${TAO_BENCH_ROOT}/memtier_client" \
       "${TAO_BENCH_ROOT}/openssl" \
       "${BUILD_DIR}/gflags-2.2.2" "${BUILD_DIR}/glog-0.4.0" \
       "${BUILD_DIR}/libevent-"* \
       "${BUILD_DIR}"/*.tar.gz 2>/dev/null || true
echo "Build cleanup done."
