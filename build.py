#!/usr/bin/env python3
"""Сборка Lua-пакета. Перед релизом отдельно выполните lua5.4 test.lua."""
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
import hashlib
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
subprocess.run([sys.executable, str(ROOT / "test_manifest.py")], cwd=ROOT, check=True)
manifest = json.loads((ROOT / "plugin.json").read_text(encoding="utf-8"))
assert manifest["id"] == "tg-sender"
assert manifest["version"] == "1.4.1"
dist = ROOT / "dist"
dist.mkdir(exist_ok=True)
archive = dist / "jarvis-plugin.zip"
with ZipFile(archive, "w", compression=ZIP_DEFLATED, compresslevel=9) as z:
    for name in ("plugin.json", "main.lua"):
        data = (ROOT / name).read_bytes()
        entry = ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
        entry.compress_type = ZIP_DEFLATED
        entry.external_attr = 0o100644 << 16
        z.writestr(entry, data)
with ZipFile(archive) as z:
    assert set(z.namelist()) == {"plugin.json", "main.lua"}
    assert z.testzip() is None
    for name in z.namelist():
        assert z.read(name) == (ROOT / name).read_bytes()
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
(dist / "SHA256SUMS").write_text(f"{digest}  jarvis-plugin.zip\n", encoding="utf-8")
# копии в корне для репозитория/каталога: jarvis-plugin.zip и SHA256SUMS
(ROOT / "jarvis-plugin.zip").write_bytes(archive.read_bytes())
(ROOT / "SHA256SUMS").write_text(f"{digest}  jarvis-plugin.zip\n", encoding="utf-8")
print(f"BUILT: {archive.name}, bytes={archive.stat().st_size}")
print(f"SHA256: {digest}")
print("ZIP verified: root entries, CRC and content equality. Проверка на устройстве — отдельно.")
