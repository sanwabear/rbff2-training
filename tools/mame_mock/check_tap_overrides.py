"""tap の定義表をまとめるときに、同じキーの定義を上書きしている箇所を検出する。

プラグインを起動する前に ut.hash_add_all を override_probe.lua で置き換え、モックの上で各場面を動かす。
上書きが1件でもあれば、消えた定義と残った定義の行番号を表示し、終了コード1で終わる。
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

from mock_runtime import DEFAULT_LUA_DIR, LUA_DIR_ENV, REPO_ROOT, MockMame, load_p1, rom_zip_path
from scenarios import SCENARIOS, Driver


def find_overrides(lua_dir: Path, rom: bytes) -> list[str]:
    records: set[str] = set()
    for scenario in SCENARIOS:
        with MockMame(lua_dir=lua_dir, rom=rom) as mock:
            found = mock.lua.table()
            mock.lua.eval("function(records) require('override_probe')(require('rbff2training/util'), records) end")(found)
            mock.boot()
            scenario.run(Driver(mock))
            records |= set(found.values())
    return sorted(records)


def main() -> int:
    lua_dir = Path(os.environ.get(LUA_DIR_ENV, DEFAULT_LUA_DIR))
    image = load_p1(rom_zip_path(REPO_ROOT))
    if image is None:
        print(f"ROM がない: {rom_zip_path(REPO_ROOT)}")
        return 1
    overrides = find_overrides(lua_dir, image.program)
    print(f"Lua: {lua_dir}")
    print(f"[上書き] {len(overrides)} 件")
    for line in overrides:
        print(f"  失敗: {line}")
    return 1 if overrides else 0


if __name__ == "__main__":
    sys.exit(main())
