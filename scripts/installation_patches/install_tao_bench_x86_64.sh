#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.
#
# PATCHED FOR STAMPEDE3 (Rocky Linux 9):
# - Skips dnf install - uses loaded modules instead
# - Builds all required deps locally (no root needed)
# - Reuses FeedSim's compiled libs if available, otherwise builds them
# - Skips any dep already compiled
# - Removes --with-mpi, --with-python, --with-graph_parallel from boost
# - Fixes zlib download URL
# - Uses export for env vars so configure picks them up correctly
#
# Requires: module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0

set -Eeuo pipefail

BPKGS_TAO_BENCH_ROOT="$(dirname "$(readlink -f "$0")")"
BENCHPRESS_ROOT="$(readlink -f "$BPKGS_TAO_BENCH_ROOT/../..")"
COMMON_DIR="${BENCHPRESS_ROOT}/packages/common"
TAO_BENCH_ROOT="${BENCHPRESS_ROOT}/benchmarks/tao_bench"
TAO_BENCH_DEPS="${TAO_BENCH_ROOT}/build-deps"
FOLLY_BUILD_ROOT="${TAO_BENCH_ROOT}/build-folly"

# Use FeedSim's local deps if available, otherwise build our own
FEEDSIM_LOCAL="${BENCHPRESS_ROOT}/benchmarks/feedsim/third_party/local"
LOCAL_PREFIX="${TAO_BENCH_ROOT}/local"

if [ -d "${FEEDSIM_LOCAL}" ] && [ -f "${FEEDSIM_LOCAL}/lib/libgflags.so" ]; then
    echo "[REUSING] FeedSim pre-built deps from ${FEEDSIM_LOCAL}"
    DEP_PREFIX="${FEEDSIM_LOCAL}"
else
    echo "[BUILDING] FeedSim deps not found, building independently at ${LOCAL_PREFIX}"
    DEP_PREFIX="${LOCAL_PREFIX}"
    mkdir -p "${LOCAL_PREFIX}/bin" "${LOCAL_PREFIX}/lib"
fi

if [ -z "${OPENSSL_BRANCH+x}" ]; then
    OPENSSL_BRANCH="openssl-3.3.2"
fi

echo "[SKIPPED] dnf install - using loaded modules"
echo "Using: $(gcc --version | head -1)"
echo "Using: $(cmake --version | head -1)"

mkdir -p "${TAO_BENCH_DEPS}/lib" "${TAO_BENCH_DEPS}/include"
pushd "${TAO_BENCH_ROOT}"

# Build independent deps only if not reusing FeedSim's
if [ "${DEP_PREFIX}" = "${LOCAL_PREFIX}" ]; then
    cd "${LOCAL_PREFIX}"

    # gflags
    if ! [ -f "${LOCAL_PREFIX}/lib/libgflags.so" ]; then
        wget "https://github.com/gflags/gflags/archive/refs/tags/v2.2.2.tar.gz" -O "gflags-2.2.2.tar.gz"
        tar -xzf "gflags-2.2.2.tar.gz"
        cd "gflags-2.2.2" && mkdir -p build && cd build
        cmake -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
              -DCMAKE_INSTALL_PREFIX="${LOCAL_PREFIX}" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
        make -j"$(nproc)" && make install
        cd "${LOCAL_PREFIX}"
    else
        echo "[SKIPPED] gflags (already compiled)"
    fi

    # glog
    if ! [ -f "${LOCAL_PREFIX}/lib64/libglog.so" ]; then
        wget "https://github.com/google/glog/archive/refs/tags/v0.4.0.tar.gz" -O "glog-0.4.0.tar.gz"
        tar -xzf "glog-0.4.0.tar.gz"
        cd "glog-0.4.0" && mkdir -p build && cd build
        cmake -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
              -DCMAKE_INSTALL_PREFIX="${LOCAL_PREFIX}" \
              -DCMAKE_PREFIX_PATH="${LOCAL_PREFIX}" \
              -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ../
        make -j"$(nproc)" && make install
        cd "${LOCAL_PREFIX}"
    else
        echo "[SKIPPED] glog (already compiled)"
    fi

    # libevent
    if ! [ -f "${LOCAL_PREFIX}/lib/libevent-2.1.so.7" ]; then
        wget "https://github.com/libevent/libevent/releases/download/release-2.1.8-stable/libevent-2.1.8-stable.tar.gz"
        tar -xzf "libevent-2.1.8-stable.tar.gz"
        cd "libevent-2.1.8-stable"
        ./autogen.sh
        ./configure --prefix="${LOCAL_PREFIX}"
        make -j"$(nproc)" && make install
        cd "${LOCAL_PREFIX}"
    else
        echo "[SKIPPED] libevent (already compiled)"
    fi

    # Symlink lib64 -> lib
    for f in $(find "${LOCAL_PREFIX}/lib64" -maxdepth 1 \( -name "*.so*" -o -name "*.a" \) 2>/dev/null); do
        ln -sf "$f" "${LOCAL_PREFIX}/lib/$(basename $f)" 2>/dev/null || true
    done
    mkdir -p "${LOCAL_PREFIX}/lib/cmake"
    for d in $(find "${LOCAL_PREFIX}/lib64/cmake" -maxdepth 1 -mindepth 1 -type d 2>/dev/null); do
        ln -sf "$d" "${LOCAL_PREFIX}/lib/cmake/$(basename $d)" 2>/dev/null || true
    done

    cd "${TAO_BENCH_ROOT}"
fi

# Symlink libevent into TAO_BENCH_DEPS for the build
ln -sf "${DEP_PREFIX}/lib/libevent"* "${TAO_BENCH_DEPS}/lib/" 2>/dev/null || true
ln -sf "${DEP_PREFIX}/include/event"* "${TAO_BENCH_DEPS}/include/" 2>/dev/null || true
for h in evdns.h evhttp.h evrpc.h evutil.h; do
    ln -sf "${DEP_PREFIX}/include/${h}" "${TAO_BENCH_DEPS}/include/" 2>/dev/null || true
done
mkdir -p "${TAO_BENCH_DEPS}/lib/pkgconfig"
find "${DEP_PREFIX}/lib/pkgconfig" -name "libevent*" -exec ln -sf {} "${TAO_BENCH_DEPS}/lib/pkgconfig/" \; 2>/dev/null || true

# Install OpenSSL 3.3.2 (TaoBench requires this specific version)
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

# Installing folly via getdeps.py
if ! [ -d "folly" ]; then
    git clone https://github.com/facebook/folly
else
    echo "[DOWNLOADED] folly"
fi
pushd folly
git checkout v2024.06.24.00
sed -i 's/FOLLY_ALWAYS_INLINE//g' "${TAO_BENCH_ROOT}/folly/folly/experimental/symbolizer/StackTrace.cpp"

# Patch boost manifest: remove libs that fail on Stampede3 (unused by TaoBench)
sed -i '/--with-graph_parallel/d' build/fbcode_builder/manifests/boost
sed -i '/--with-mpi/d' build/fbcode_builder/manifests/boost
sed -i '/--with-python/d' build/fbcode_builder/manifests/boost

# Fix zlib download URL (old URL returns 404)
sed -i 's|url = https://zlib.net/zlib-1.3.1.tar.gz|url = https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz|' \
    build/fbcode_builder/manifests/zlib

OPENSSL_ROOT_DIR="${TAO_BENCH_DEPS}" ./build/fbcode_builder/getdeps.py --allow-system-packages build \
    --scratch-path "${FOLLY_BUILD_ROOT}"
popd

# === Build and install memcached (tao_bench_server) ===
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

# Fix pkgconfig name mismatch for glog
ln -sf "${GLOG_INSTALLED}/lib64/pkgconfig/libglog.pc" "${GLOG_INSTALLED}/lib64/pkgconfig/glog.pc" 2>/dev/null || true

# Create aclocal/automake symlinks in local prefix
LOCAL_BIN="${TAO_BENCH_DEPS}/bin"
mkdir -p "${LOCAL_BIN}"
[ -f "${LOCAL_BIN}/aclocal-1.16" ] || ln -s "$(which aclocal)" "${LOCAL_BIN}/aclocal-1.16"
[ -f "${LOCAL_BIN}/automake-1.16" ] || ln -s "$(which automake)" "${LOCAL_BIN}/automake-1.16"
export PATH="${LOCAL_BIN}:${PATH}"

# Export env vars so configure picks them up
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

# === Build and install memtier_client (tao_bench_client) ===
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
popd # memtier_client
popd # $TAO_BENCH_ROOT

# Extract certificates
tar -zxf "${COMMON_DIR}/certs.tar.gz" -C "${TAO_BENCH_ROOT}/"
popd
