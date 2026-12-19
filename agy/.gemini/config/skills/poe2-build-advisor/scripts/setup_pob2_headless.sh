#!/usr/bin/env bash
set -euo pipefail

# Sets up headless Path of Building 2 (PoE 2) using the exact LuaJIT 2.1 revision
# that supports PoB2's compound assignment (+=, -=, ..=) and optional chaining (?.).
# Safe to re-run (idempotent).

POB_DIR="${POB2_DIR:-$HOME/PathOfBuilding-PoE2}"
LUAJIT_PREFIX="${LUAJIT_PREFIX:-$HOME/.local}"
LUAJIT_BIN="$LUAJIT_PREFIX/bin/luajit"
LUAJIT_REV="2460b3ff93a1c955de3d62cfc825de7d68dc272e"

echo "[1/3] Checking system dependencies (gcc, make, luarocks, luautf8)..."
if ! command -v luarocks >/dev/null 2>&1 || ! luarocks --lua-version=5.1 show luautf8 >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
        sudo apt-get update -qq
        sudo apt-get install -y -qq build-essential luarocks liblua5.1-0-dev zlib1g-dev git
    elif command -v dnf >/dev/null 2>&1; then
        sudo dnf install -y -q gcc make luarocks compat-lua-devel zlib-devel git
    else
        echo "Please install gcc, make, luarocks, lua 5.1 headers, zlib headers, and git manually." >&2
        exit 1
    fi
    if ! luarocks --lua-version=5.1 show luautf8 >/dev/null 2>&1; then
        sudo luarocks --lua-version=5.1 install luautf8
    fi
fi

echo "[2/3] Checking LuaJIT (need 2026+ revision $LUAJIT_REV for += and ?.)..."
if ! [ -x "$LUAJIT_BIN" ] || ! "$LUAJIT_BIN" -e 'local x = 1; x += 1; local t = nil; local y = t?.a' 2>/dev/null; then
    rm -rf /tmp/luajit-pob2-src
    git clone --filter=blob:none https://github.com/LuaJIT/LuaJIT.git /tmp/luajit-pob2-src
    (cd /tmp/luajit-pob2-src && git checkout "$LUAJIT_REV" && make -j"$(nproc)" PREFIX="$LUAJIT_PREFIX" && make install PREFIX="$LUAJIT_PREFIX")
    rm -rf /tmp/luajit-pob2-src
fi
"$LUAJIT_BIN" -v

echo "[3/3] Checking PathOfBuilding-PoE2 checkout at $POB_DIR..."
if [ ! -d "$POB_DIR/src" ]; then
    git clone --depth 1 https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2.git "$POB_DIR"
else
    echo "PathOfBuilding-PoE2 already present at $POB_DIR"
fi

echo "Headless PoB2 setup complete."
