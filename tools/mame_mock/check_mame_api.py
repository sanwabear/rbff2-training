"""プラグインが使う MAME の Lua API が、0.260 と 0.289 の両方にあるかを検査する。

静的な検査は、emu.名前 と manager.名前 の参照と、':' で呼ぶメソッドの名前を API カタログと照合する。
動的な検査は、モックの上で各場面を動かし、実際に参照したメンバを型ごとに照合する。
使い方は同じディレクトリの README.md を参照。失敗が1件でもあれば終了コード1で終わる。
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

from luaparser import ast
from luaparser import astnodes as A

from mock_runtime import BOTH, DEFAULT_LUA_DIR, LUA_DIR_ENV, REPO_ROOT, MockMame, load_api, load_p1, rom_zip_path
from scenarios import all_scenarios, play

GLOBAL_TYPES = {"emu": "emu", "manager": "manager"}


def _name(node) -> str | None:
    return node.id if isinstance(node, A.Name) else None


def static_failures(file: str, tree, api: dict[str, dict[str, str]]) -> list[str]:
    """emu、manager の直下のメンバと、片方の版にしかないメソッド名の呼び出しを検出する。"""
    both = {m for members in api.values() for m, where in members.items() if where == BOTH}
    one_side = {m: where for members in api.values() for m, where in members.items() if where != BOTH and m not in both}
    failures = []
    for node in ast.walk(tree):
        if isinstance(node, A.Index) and _name(node.value) in GLOBAL_TYPES and isinstance(node.idx, A.Name):
            type_name, member = GLOBAL_TYPES[node.value.id], node.idx.id
            where = api[type_name].get(member)
            if where != BOTH:
                detail = "は MAME にない" if where is None else f"は {where} にしかない"
                failures.append(f"{file}: {type_name}.{member} {detail}")
        elif isinstance(node, A.Invoke) and isinstance(node.func, A.Name) and node.func.id in one_side:
            failures.append(f"{file}: メソッド {node.func.id} は {one_side[node.func.id]} の MAME にしかない")
    return failures


def dynamic_check(lua_dir: Path, rom: bytes) -> tuple[list[str], dict[str, int]]:
    """各場面をモックで動かし、API の違反と、参照したメンバの回数を集める。"""
    failures, usage = [], {}
    for scenario in all_scenarios():
        with MockMame(lua_dir=lua_dir, rom=rom) as mock:
            play(mock, scenario)
            failures += [f"[{scenario.name}] {v}" for v in sorted(set(mock.ctl.violations.values()))]
            for name, count in mock.ctl.usage.items():
                usage[name] = usage.get(name, 0) + count
    return failures, usage


def main() -> int:
    lua_dir = Path(os.environ.get(LUA_DIR_ENV, DEFAULT_LUA_DIR))
    api = load_api()
    failures: list[str] = []
    for path in sorted(lua_dir.rglob("*.lua")):
        failures += static_failures(path.relative_to(lua_dir).as_posix(), ast.parse(path.read_text(encoding="utf-8")), api)
    print(f"[静的] Lua: {lua_dir}")

    image = load_p1(rom_zip_path(REPO_ROOT))
    if image is None:
        print(f"[動的] 省略: ROM がない（{rom_zip_path(REPO_ROOT)}）")
    else:
        dynamic, usage = dynamic_check(lua_dir, image.program)
        failures += dynamic
        print(f"[動的] 場面 {len(all_scenarios())} 個で参照した MAME の API（{len(usage)} 種類）")
        for name in sorted(usage):
            print(f"  {name}")
    print(f"[失敗] {len(failures)} 件")
    for line in failures:
        print(f"  失敗: {line}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
