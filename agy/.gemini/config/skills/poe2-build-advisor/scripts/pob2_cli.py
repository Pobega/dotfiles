#!/usr/bin/env python3
"""
CLI wrapper for Headless Path of Building 2 analysis.

Accepts either a PoB2 XML file path OR a raw PoB2 base64+zlib import code
(or '-' to read a PoB2 import code from stdin), runs pob2_audit.lua via
LuaJIT inside PathOfBuilding-PoE2/src, and prints clean analysis output.

Examples:
  python3 pob2_cli.py /tmp/pob2.xml summary --preset=boss
  python3 pob2_cli.py /tmp/pob2.xml spent --preset=boss --statsets=5:1,5:3,9:2
  python3 pob2_cli.py /tmp/pob2.xml next 7 --preset=boss --statsets=5:1,5:3,9:2
  python3 pob2_cli.py /tmp/pob2.xml supports 5 --preset=boss --statsets=5:1,5:3
  python3 pob2_cli.py /tmp/pob2.xml swap "+Crimson Assault" "-Aggravation" --preset=boss --statsets=5:1,5:3,9:2
  python3 pob2_cli.py "<pob2_base64_code>" summary --preset=imported
"""

import base64
import os
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path


def resolve_xml_path(source: str) -> tuple[str, bool]:
    """Return (xml_path, is_temp). Accepts file path, '-' (stdin), or raw PoB2 string."""
    if source == "-":
        source = sys.stdin.read().strip()
    if os.path.isfile(source):
        with open(source, "r", encoding="utf-8", errors="ignore") as f:
            head = f.read(64).lstrip()
        if head.startswith("<"):
            return os.path.abspath(source), False
        # File containing raw PoB2 import code
        with open(source, "r", encoding="utf-8") as f:
            source = f.read().strip()

    # Decode PoB2 base64+zlib string
    padded = source.strip().replace("-", "+").replace("_", "/")
    padded += "=" * ((4 - len(padded) % 4) % 4)
    xml_bytes = zlib.decompress(base64.b64decode(padded))
    tmp = tempfile.NamedTemporaryFile(prefix="pob2_", suffix=".xml", delete=False)
    tmp.write(xml_bytes)
    tmp.close()
    return tmp.name, True


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__)
        return 1

    source = sys.argv[1]
    rest = sys.argv[2:]

    pob_dir = Path(os.environ.get("POB2_DIR", Path.home() / "PathOfBuilding-PoE2"))
    pob_src = pob_dir / "src"
    luajit = os.environ.get("POB2_LUAJIT", str(Path.home() / ".local" / "bin" / "luajit"))
    audit_lua = Path(__file__).resolve().parent / "pob2_audit.lua"

    if not pob_src.is_dir() or not os.path.isfile(luajit):
        sys.stderr.write(
            f"Headless PoB2 not initialized (pob_src={pob_src}, luajit={luajit}).\n"
            f"Run: bash {Path(__file__).resolve().parent / 'setup_pob2_headless.sh'}\n"
        )
        return 2

    xml_path, is_temp = resolve_xml_path(source)
    try:
        env = os.environ.copy()
        env["LUA_PATH"] = "../runtime/lua/?.lua;../runtime/lua/?/init.lua;./?.lua"
        env["LUA_CPATH"] = "/usr/local/lib/lua/5.1/?.so;/usr/lib64/lua/5.1/?.so;/usr/lib/lua/5.1/?.so;;"
        cmd = [luajit, str(audit_lua), xml_path, *rest]
        proc = subprocess.run(
            cmd,
            cwd=str(pob_src),
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
        )
        # Filter noisy tree-load lines from stdout while preserving all analysis output
        noise_prefixes = (
            "Loading main script",
            "Unicode support detected",
            "Loading passive tree",
            "Processing tree",
            "missing node ",
            "missing asset ",
            "Uniques loaded",
            "Rares loaded",
            "Startup time:",
        )
        for line in proc.stdout.splitlines():
            if not line.startswith(noise_prefixes):
                print(line)
        if proc.stderr:
            sys.stderr.write(proc.stderr)
        return proc.returncode
    finally:
        if is_temp and os.path.exists(xml_path):
            os.unlink(xml_path)


if __name__ == "__main__":
    raise SystemExit(main())
