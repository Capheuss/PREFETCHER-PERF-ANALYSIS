#!/bin/bash
# setup_tools.sh
# Builds all tools required for the PIN -> SimPoint -> ChampSim trace pipeline:
#   1. bbtrace.so     — PIN BBV collector (for SimPoint phase analysis)
#   2. simpoint       — SimPoint 3.2 phase analysis tool
#   3. champsim_tracer.so — ChampSim PIN tracer
#
# Run from the repo root: bash scripts/setup_tools.sh
#
# Override default paths via environment variables:
#   PIN_ROOT=/path/to/pin bash scripts/setup_tools.sh
#   SIMPOINT_SRC=/path/to/SimPoint.3.2 bash scripts/setup_tools.sh

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/..")"

# Default paths (override via env)
PIN_ROOT="${PIN_ROOT:-/path/to/pin-3.30}"
SIMPOINT_SRC="${SIMPOINT_SRC:-/path/to/SimPoint.3.2}"

BBV_TOOL="${REPO_ROOT}/bbv_tracer/obj-intel64/bbtrace.so"
CHAMPSIM_TRACER="${REPO_ROOT}/ChampSim/tracer/pin/obj-intel64/champsim_tracer.so"
SIMPOINT_BIN="${SIMPOINT_SRC}/bin/simpoint"

echo "============================================"
echo "  Tool Setup"
echo "  PIN_ROOT:     ${PIN_ROOT}"
echo "  SimPoint src: ${SIMPOINT_SRC}"
echo "  Repo:         ${REPO_ROOT}"
echo "============================================"

# Verify PIN exists
if ! [ -f "${PIN_ROOT}/pin" ]; then
    echo "ERROR: PIN not found at ${PIN_ROOT}"
    echo "Set PIN_ROOT to your PIN installation directory."
    exit 1
fi

# Load GCC module
echo ""
echo "[1/3] Loading modules..."
module load gcc/13.2.0
echo "Loaded: gcc/13.2.0"

# ============================================================
# 1. Build bbtrace.so
# ============================================================
echo ""
echo "[1/3] Building bbtrace.so (BBV collector)..."
BBV_DIR="${REPO_ROOT}/bbv_tracer"

if ! [ -d "${BBV_DIR}" ]; then
    echo "ERROR: bbv_tracer directory not found at ${BBV_DIR}"
    echo "Ensure the repo was cloned with: git clone --recurse-submodules"
    exit 1
fi

# Skip if already built (pre-compiled x86_64 binary committed to repo)
if ! [ -f "${BBV_TOOL}" ]; then
    cd "${BBV_DIR}"

    # Apply GCC 13 compatibility patches
    sed -i 's/LOCALTYPE typedef/typedef/g' bbtrace.cpp 2>/dev/null || true
    sed -i 's/LOCALVAR /static /g' bbtrace.cpp 2>/dev/null || true
    sed -i 's/LOCALFUN /static /g' bbtrace.cpp 2>/dev/null || true
    grep -q "using namespace std" bbtrace.cpp || \
        sed -i 's/#include "instlib.H"/#include "instlib.H"\nusing namespace std;/' bbtrace.cpp
    grep -q "#include <unistd.h>" bbtrace.cpp || \
        sed -i 's/#include "instlib.H"/#include "instlib.H"\n#include <unistd.h>/' bbtrace.cpp
    sed -i 's/getpid_portable()/getpid()/' bbtrace.cpp 2>/dev/null || true

    make PIN_ROOT="${PIN_ROOT}" TARGET=intel64 obj-intel64/bbtrace.so
    echo "bbtrace.so built successfully."
else
    echo "[SKIPPED] bbtrace.so (already built)"
fi

# ============================================================
# 2. Build SimPoint
# ============================================================
echo ""
echo "[3/3] Building SimPoint..."

if ! [ -f "${SIMPOINT_BIN}" ]; then
    if ! [ -d "${SIMPOINT_SRC}" ]; then
        echo "SimPoint source not found at ${SIMPOINT_SRC}"
        echo "Downloading SimPoint 3.2..."
        mkdir -p "$(dirname "${SIMPOINT_SRC}")"
        cd "$(dirname "${SIMPOINT_SRC}")"
        wget https://cseweb.ucsd.edu/~calder/simpoint/releases/SimPoint.3.2.tar.gz
        tar -xzf SimPoint.3.2.tar.gz
    fi

    cd "${SIMPOINT_SRC}/analysiscode"

    # Apply GCC 13 compatibility patches
    # Datapoint.h: add iostream
    grep -q "#include <iostream>" Datapoint.h || \
        sed -i 's/#include <cstdio>/#include <cstdio>\n#include <iostream>/' Datapoint.h
    # Datapoint.h: add using namespace std if missing
    grep -q "using namespace std" Datapoint.h || \
        sed -i '/#include <iostream>/a using namespace std;' Datapoint.h
    # Utilities.h: add climits
    grep -q "#include <climits>" Utilities.h || \
        sed -i '/#include "Logger.h"/a #include <climits>' Utilities.h
    # Dataset.h: add iostream and using namespace std
    grep -q "#include <iostream>" Dataset.h || \
        sed -i 's/#include <vector>/#include <vector>\n#include <iostream>\nusing namespace std;/' Dataset.h
    # CmdLineParser.cpp: add cstring
    grep -q "#include <cstring>" CmdLineParser.cpp || \
        sed -i '/#include "CmdLineParser.h"/a #include <cstring>' CmdLineParser.cpp
    # FVParser.cpp: add cstring
    grep -q "#include <cstring>" FVParser.cpp || \
        sed -i '/#include <sstream>/a #include <cstring>' FVParser.cpp
    # Simpoint.cpp: fix ifstream/ofstream to bool conversion
    sed -i 's/Utilities::check(input,/Utilities::check(input.is_open(),/g' Simpoint.cpp
    sed -i 's/Utilities::check(output,/Utilities::check(output.is_open(),/g' Simpoint.cpp

    cd "${SIMPOINT_SRC}"
    make
    echo "SimPoint built successfully."
else
    echo "[SKIPPED] SimPoint (already built)"
fi

# ============================================================
# 3. Build ChampSim tracer
# ============================================================
echo ""
echo "[3/3] Building ChampSim PIN tracer..."

if ! [ -f "${CHAMPSIM_TRACER}" ]; then
    cd "${REPO_ROOT}/ChampSim/tracer/pin"
    make PIN_ROOT="${PIN_ROOT}"
    echo "ChampSim tracer built successfully."
else
    echo "[SKIPPED] ChampSim tracer (already built)"
fi

echo ""
echo "============================================"
echo "  All tools ready!"
echo ""
echo "  bbtrace.so:          ${BBV_TOOL}"
echo "  simpoint:            ${SIMPOINT_BIN}"
echo "  champsim_tracer.so:  ${CHAMPSIM_TRACER}"
echo ""
echo "  Update scripts/config.sh if your paths differ."
echo "============================================"