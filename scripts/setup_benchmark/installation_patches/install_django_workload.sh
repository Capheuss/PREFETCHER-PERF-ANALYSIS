#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.
#
# PATCHED FOR STAMPEDE3: Routes Rocky Linux 9 to the CentOS 9 installer

set -Eeuo pipefail

DJANGO_PKG_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd -P)
BENCHPRESS_ROOT="$(readlink -f "${DJANGO_PKG_ROOT}/../..")"
TEMPLATES_DIR="${DJANGO_PKG_ROOT}/templates"
BENCHMARKS_ROOT="${BENCHPRESS_ROOT}/benchmarks"
DJANGO_WORKLOAD_ROOT="${BENCHMARKS_ROOT}/django_workload"
DJANGO_REPO_ROOT="${DJANGO_WORKLOAD_ROOT}/django-workload"

source "${BENCHPRESS_ROOT}/packages/common/os-distro.sh"

if distro_is_like ubuntu && [ "$(uname -p)" = "aarch64" ]; then
    "${DJANGO_PKG_ROOT}"/install_django_workload_aarch64_ubuntu22.sh
    exit $?
fi
if distro_is_like ubuntu && [ "$(uname -p)" = "x86_64" ]; then
    "${DJANGO_PKG_ROOT}"/install_django_workload_x86_64_ubuntu22.sh
    exit $?
fi

if [ "$(uname -p)" = "aarch64" ]; then
    "${DJANGO_PKG_ROOT}"/install_django_workload_aarch64.sh
    exit $?
fi

LINUX_DIST_ID="$(awk -F "=" '/^ID=/ {print $2}' /etc/os-release | tr -d '"')"
VERSION_ID="$(awk -F "=" '/^VERSION_ID=/ {print $2}' /etc/os-release | tr -d '"')"

# Route Rocky Linux 9 to CentOS 9 installer (compatible)
if [ "$LINUX_DIST_ID" = "rocky" ] && [[ "$VERSION_ID" == 9* ]]; then
    "${DJANGO_PKG_ROOT}"/install_django_workload_x86_64_centos9.sh
    exit $?
fi

if [ "$LINUX_DIST_ID" = "centos" ] && [ "$VERSION_ID" -eq "9" ]; then
    "${DJANGO_PKG_ROOT}"/install_django_workload_x86_64_centos9.sh
    exit $?
fi

echo "ERROR: Unsupported platform ${LINUX_DIST_ID}-${VERSION_ID}"
exit 1
