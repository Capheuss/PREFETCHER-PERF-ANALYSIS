#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.
#
# PATCHED FOR STAMPEDE3 (Rocky Linux 9):
# - Skips dnf install - builds memcached + libmemcached from source
# - Downloads Java 8 JDK locally (no root needed) for Cassandra
# - Stores runtime data (Cassandra, Java, memcached) in benchmarks_data/django/
# - Stores build artifacts in benchmarks_data/shared/build/ (cleaned after install)
# - Builds siege from source locally
# - No root required
#
# Requires: module load gcc/13.2.0 cmake/4.1.1

set -Eeuo pipefail

DJANGO_PKG_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd -P)
BENCHPRESS_ROOT="$(readlink -f "${DJANGO_PKG_ROOT}/../..")"
TEMPLATES_DIR="${DJANGO_PKG_ROOT}/templates"
BENCHMARKS_ROOT="${BENCHPRESS_ROOT}/benchmarks"
DJANGO_WORKLOAD_ROOT="${BENCHMARKS_ROOT}/django_workload"
DJANGO_REPO_ROOT="${DJANGO_WORKLOAD_ROOT}/django-workload"
DJANGO_SERVER_ROOT="${DJANGO_REPO_ROOT}/django-workload"
DJANGO_WORKLOAD_DEPS="${DJANGO_SERVER_ROOT}/third_party"

# Runtime data dir (persists after install - gitignored)
REPO_ROOT="$(readlink -f "${BENCHPRESS_ROOT}/..")"
DJANGO_DATA_DIR="${REPO_ROOT}/benchmarks_data/django"

# Build artifacts dir (shared with other benchmarks - cleaned after install)
BUILD_DIR="${REPO_ROOT}/benchmarks_data/shared/build"

# Runtime subdirs
LOCAL_PREFIX="${DJANGO_DATA_DIR}/local"       # memcached + libmemcached bins/libs
JAVA8_DIR="${DJANGO_DATA_DIR}/jdk8"           # Java 8 JDK
CASSANDRA_DATA_DIR="${DJANGO_DATA_DIR}/cassandra_data"  # Cassandra live data

echo "[SKIPPED] dnf install - building deps from source"
echo "Using: $(gcc --version | head -1)"
echo "Using: $(python3.9 --version)"

mkdir -p "${LOCAL_PREFIX}/bin" "${LOCAL_PREFIX}/lib" "${LOCAL_PREFIX}/include"
mkdir -p "${BUILD_DIR}"
mkdir -p "${DJANGO_WORKLOAD_ROOT}"

export PATH="${LOCAL_PREFIX}/bin:${PATH}"
export LD_LIBRARY_PATH="${LOCAL_PREFIX}/lib:${LD_LIBRARY_PATH:-}"
export PKG_CONFIG_PATH="${LOCAL_PREFIX}/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

# ============================================================
# 1. Build libmemcached from source (needed by pylibmc)
# ============================================================
if ! [ -f "${LOCAL_PREFIX}/lib/libmemcached.so" ]; then
    echo "[BUILDING] libmemcached..."
    cd "${BUILD_DIR}"
    wget -nc "https://launchpad.net/libmemcached/1.0/1.0.18/+download/libmemcached-1.0.18.tar.gz"
    tar -xzf "libmemcached-1.0.18.tar.gz"
    cd "libmemcached-1.0.18"
    sed -i 's/opt_servers == false/opt_servers == nullptr/g' clients/memflush.cc 2>/dev/null || true
    CXXFLAGS="-fpermissive" ./configure --prefix="${LOCAL_PREFIX}" --disable-sasl
    make -j"$(nproc)" && make install
else
    echo "[SKIPPED] libmemcached (already compiled)"
fi

# ============================================================
# 2. Build memcached daemon from source
# ============================================================
if ! [ -f "${LOCAL_PREFIX}/bin/memcached" ]; then
    echo "[BUILDING] memcached..."
    cd "${BUILD_DIR}"
    wget -nc "http://www.memcached.org/files/memcached-1.6.12.tar.gz"
    tar -xzf "memcached-1.6.12.tar.gz"
    cd "memcached-1.6.12"
    CFLAGS="-Wno-error=array-bounds -Wno-array-bounds" \
    PKG_CONFIG_PATH="${LOCAL_PREFIX}/lib/pkgconfig" \
    ./configure --prefix="${LOCAL_PREFIX}"
    make -j"$(nproc)" && make install
else
    echo "[SKIPPED] memcached (already compiled)"
fi

# ============================================================
# 3. Download Java 8 JDK locally (Cassandra 3.11 requires Java 8)
# ============================================================
if ! [ -d "${JAVA8_DIR}" ]; then
    echo "[DOWNLOADING] Java 8 JDK..."
    cd "${BUILD_DIR}"
    wget -nc "https://github.com/adoptium/temurin8-binaries/releases/download/jdk8u392-b08/OpenJDK8U-jdk_x64_linux_hotspot_8u392b08.tar.gz"
    mkdir -p "${JAVA8_DIR}"
    tar -xzf "OpenJDK8U-jdk_x64_linux_hotspot_8u392b08.tar.gz" -C "${JAVA8_DIR}" --strip-components=1
else
    echo "[SKIPPED] Java 8 JDK (already downloaded)"
fi

export JAVA_HOME="${JAVA8_DIR}"
export PATH="${JAVA8_DIR}/bin:${PATH}"
echo "Using Java: $(java -version 2>&1 | head -1)"

# ============================================================
# 4. Clone django-workload
# ============================================================
pushd "${DJANGO_WORKLOAD_ROOT}"
if ! [ -d "django-workload" ]; then
    git clone https://github.com/facebookarchive/django-workload
else
    echo "[SKIPPED] cloning django-workload"
fi

# ============================================================
# 5. Download pip third-party dependencies
# ============================================================
mkdir -p "${DJANGO_WORKLOAD_DEPS}"
pushd "${DJANGO_WORKLOAD_DEPS}"
wget -nc "https://files.pythonhosted.org/packages/1c/fe/e4df42a3e864b6b7b2c7f6050b66cafc7fba8b46da0dfb9d51867e171a77/cassandra-driver-3.19.0.tar.gz" || true
wget -nc "https://files.pythonhosted.org/packages/6c/9f/f501ba9d178aeb1f5bf7da1ad5619b207c90ac235d9859961c11829d0160/Cython-0.29.21.tar.gz" || true
wget -nc "https://files.pythonhosted.org/packages/49/49/178daa8725d29c475216259eb19e90b2aa0b8c0431af8c7e9b490ae6481d/Django-1.11.29-py2.py3-none-any.whl" || true
wget -nc "https://files.pythonhosted.org/packages/8f/73/65eb1435e95eff569c6dc0f72fced0243e1bce94dc44dc7e3091d36143ca/django-cassandra-engine-1.5.5.tar.gz" || true
wget -nc "https://files.pythonhosted.org/packages/ac/54/5fa99753dab7ced46129a4c95c777596a2e4094a8b0f65c8764d60d5cff4/django_statsd_mozilla-0.4.0-py3-none-any.whl" || true
wget -nc "https://files.pythonhosted.org/packages/f7/50/02c0fb5d913901ad643934713a31567df9b5065c28efc9672b707f80dfb1/numpy-1.19.5-cp39-cp39-manylinux2010_x86_64.whl" || true
wget -nc "https://files.pythonhosted.org/packages/e1/b0/7276de53321c12981717490516b7e612364f2cb372ee8901bd4a66a000d7/psutil-5.8.0.tar.gz" || true
wget -nc "https://files.pythonhosted.org/packages/a7/0c/f7a3af34b05c167a69ed1fc330b06b658dac4ab25b8632c52d1022dd5337/pylibmc-1.6.1.tar.gz" || true
wget -nc "https://files.pythonhosted.org/packages/70/94/784178ca5dd892a98f113cdd923372024dc04b8d40abe77ca76b5fb90ca6/pytz-2021.1-py2.py3-none-any.whl" || true
wget -nc "https://files.pythonhosted.org/packages/ee/ff/48bde5c0f013094d729fe4b0316ba2a24774b3ff1c52d924a8a4cb04078a/six-1.15.0-py2.py3-none-any.whl" || true
wget -nc "https://files.pythonhosted.org/packages/47/33/c824f799128dfcfce2142f18d9bc6c55c46a939f6e4250639134222d99eb/statsd-3.3.0-py2.py3-none-any.whl" || true
wget -nc "https://files.pythonhosted.org/packages/c7/75/45234f7b441c59b1eefd31ba3d1041a7e3c89602af24488e2a22e11e7259/uWSGI-2.0.19.1.tar.gz" || true
popd

install -m755 -D "${TEMPLATES_DIR}/run.sh" "${DJANGO_WORKLOAD_ROOT}/bin/run.sh"

# ============================================================
# 6. Install Cassandra (using local Java 8, local data dir)
# ============================================================
cassandra_version=3.11.10
CASSANDRA_NAME="apache-cassandra-${cassandra_version}"
CASSANDRA_ROOT="${DJANGO_DATA_DIR}/apache-cassandra"

if ! [ -d "${CASSANDRA_ROOT}" ]; then
    echo "[INSTALLING] Cassandra ${cassandra_version}..."
    cd "${BUILD_DIR}"
    CASSANDRA_TAR="${CASSANDRA_NAME}-bin.tar.gz"
    wget -nc "https://archive.apache.org/dist/cassandra/${cassandra_version}/${CASSANDRA_TAR}"
    tar -xvf "${CASSANDRA_TAR}" -C "${DJANGO_DATA_DIR}"
    mv "${DJANGO_DATA_DIR}/${CASSANDRA_NAME}" "${CASSANDRA_ROOT}"
else
    echo "[SKIPPED] Cassandra (already installed)"
fi

pushd "${CASSANDRA_ROOT}"
if [ -f "conf/jvm.options" ] && ! [ -f "conf/jvm.options.bkp" ]; then
    mv conf/jvm.options conf/jvm.options.bkp
fi
cp "${TEMPLATES_DIR}/jvm.options" "${CASSANDRA_ROOT}/conf/jvm.options"

mkdir -p "${CASSANDRA_DATA_DIR}"/{commitlog,data,saved_caches,hints}
chmod -R 0700 "${CASSANDRA_DATA_DIR}"

cp "${TEMPLATES_DIR}/cassandra.yaml" "${CASSANDRA_ROOT}/conf/cassandra.yaml.template"
sed -i "s|/data/cassandra|${CASSANDRA_DATA_DIR}|g" "${CASSANDRA_ROOT}/conf/cassandra.yaml.template"
popd

# ============================================================
# 7. Install Django and its dependencies
# ============================================================
# Use system Python 3.9 (has shared lib for uWSGI linking)
# but load Intel module for dev headers (needed for Cython)
module load python/3.9.18
module load gcc/13.2.0
pip3 install click pyyaml tabulate pandas --quiet

PYTHON39_INCLUDE="$(python3.9 -c 'import sysconfig; print(sysconfig.get_path("include"))')"
export CPATH="${PYTHON39_INCLUDE}:${CPATH:-}"

pushd "${DJANGO_SERVER_ROOT}"

# Create venv using system python3.9 (has libpython3.9.so for uWSGI)
[ ! -d venv ] && /usr/bin/python3.9 -m venv venv

set +u
source venv/bin/activate
set -u

if ! [ -f setup.py.bak ]; then
    cp setup.py setup.py.bak
fi
cp setup.py.bak setup.py
sed -i 's/django-cassandra-engine/django-cassandra-engine >= 1.5, < 1.6/' setup.py

LIBMEMCACHED="${LOCAL_PREFIX}" \
pip3 install "Cython>=0.29.21,<=0.29.32" --no-index --find-links file://"${DJANGO_WORKLOAD_DEPS}"
pip3 install "django-statsd-mozilla" --no-index --find-links file://"${DJANGO_WORKLOAD_DEPS}"
pip3 install "numpy>=1.19" --no-index --find-links file://"${DJANGO_WORKLOAD_DEPS}"
LIBMEMCACHED="${LOCAL_PREFIX}" \
pip3 install -e . --no-index --find-links file://"${DJANGO_WORKLOAD_DEPS}"

cp "${TEMPLATES_DIR}/cluster_settings.py" "${DJANGO_SERVER_ROOT}/cluster_settings.py.template"
cp "${TEMPLATES_DIR}/uwsgi.ini" "${DJANGO_SERVER_ROOT}/uwsgi.ini"
cp "${TEMPLATES_DIR}/urls_template.txt" "${DJANGO_REPO_ROOT}/client/urls_template.txt"
cp "${TEMPLATES_DIR}/run-siege" "${DJANGO_REPO_ROOT}/client/run-siege"

pushd "${DJANGO_REPO_ROOT}"
git apply --check "${TEMPLATES_DIR}/django_genurl.patch" && \
    git apply "${TEMPLATES_DIR}/django_genurl.patch" || echo "[SKIPPED] django_genurl.patch"
git apply --check "${TEMPLATES_DIR}/django_libib.patch" && \
    git apply "${TEMPLATES_DIR}/django_libib.patch" || echo "[SKIPPED] django_libib.patch"
popd

# Build icache buster library
set +u
if [ ! -f "${DJANGO_SERVER_ROOT}/libicachebuster.so" ]; then
    IBCC="${IBCC:-/bin/c++}"
    cd "${TEMPLATES_DIR}"
    mkdir -p build && cd build
    python3 ../gen_icache_buster.py --num_methods=100000 --num_splits=24 --output_dir ./
    ${IBCC} ${IB_CFLAGS:-} -Wall -Wextra -fPIC -shared -c ./ICacheBuster*.cc
    ${IBCC} ${IB_CFLAGS:-} -Wall -Wextra -fPIC -shared \
        -Wl,-soname,libicachebuster.so -o libicachebuster.so ./*.o
    cp libicachebuster.so "${DJANGO_SERVER_ROOT}/libicachebuster.so"
    cd ../ && rm -rfv build/
fi
set -u

pushd "${DJANGO_SERVER_ROOT}/django_workload"
git apply --check "${TEMPLATES_DIR}/0002-Memcache-Tuning.patch" && \
    git apply "${TEMPLATES_DIR}/0002-Memcache-Tuning.patch" || echo "[SKIPPED] 0002"
git apply --check "${TEMPLATES_DIR}/0003-bundle_tray_caching.patch" && \
    git apply "${TEMPLATES_DIR}/0003-bundle_tray_caching.patch" || echo "[SKIPPED] 0003"
git apply --check "${TEMPLATES_DIR}/0004-del_dup_middleware_classes.patch" && \
    git apply "${TEMPLATES_DIR}/0004-del_dup_middleware_classes.patch" || echo "[SKIPPED] 0004"
popd

deactivate
popd # DJANGO_SERVER_ROOT
popd # DJANGO_WORKLOAD_ROOT

# ============================================================
# 8. Build siege from source
# ============================================================
SIEGE_BINARY="${BENCHMARKS_ROOT}/siege/bin/siege"
if ! [ -f "${SIEGE_BINARY}" ]; then
    echo "[BUILDING] siege..."
    cd "${BUILD_DIR}"
    [ -d "siege" ] || git clone https://github.com/JoeDog/siege.git
    cd siege
    git checkout v4.0.7
    ./utils/bootstrap
    ./configure --prefix="${BENCHMARKS_ROOT}/siege"
    make -j"$(nproc)" && make install
else
    echo "[SKIPPED] siege (already compiled)"
fi

mkdir -p "${HOME}/.siege"
[ -f "${HOME}/.siege/siege.conf" ] && \
    mv -f "${HOME}/.siege/siege.conf" "${HOME}/.siege/siege.conf.bak"
cp "${DJANGO_PKG_ROOT}/templates/siege.conf" "${HOME}/.siege/siege.conf"

# ============================================================
# 9. Clean build artifacts
# ============================================================
echo "Cleaning up build artifacts from ${BUILD_DIR}..."
rm -rf \
    "${BUILD_DIR}/libmemcached-1.0.18" \
    "${BUILD_DIR}/memcached-1.6.12" \
    "${BUILD_DIR}/siege" \
    "${BUILD_DIR}"/*.tar.gz \
    "${BUILD_DIR}"/*.tar.xz \
    "${BUILD_DIR}"/*.tar 2>/dev/null || true
echo "Build cleanup done."

echo ""
echo "Django workload install complete!"
echo "  uWSGI:            $(find ${DJANGO_SERVER_ROOT}/venv -name uwsgi -type f 2>/dev/null | head -1)"
echo "  libicachebuster:  ${DJANGO_SERVER_ROOT}/libicachebuster.so"
echo "  siege:            ${SIEGE_BINARY}"
echo "  memcached:        ${LOCAL_PREFIX}/bin/memcached"
echo "  Cassandra:        ${CASSANDRA_ROOT}"
echo "  Cassandra data:   ${CASSANDRA_DATA_DIR}"
echo "  Java 8:           ${JAVA8_DIR}/bin/java"
