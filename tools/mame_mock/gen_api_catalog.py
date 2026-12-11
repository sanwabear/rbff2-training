"""MAME の Lua エンジンのソースから、Lua に公開する型とメンバの一覧を作る。

src/frontend/mame/luaengine*.cpp の sol2 の登録処理（new_usertype、set_function、型["名前"] = ...）を読み、
型の名前ごとにメンバの名前と基底型を JSON に書き出す。
使い方: python3 tools/mame_mock/gen_api_catalog.py <MAME ソースのルート> <バージョン>
出力先は同じディレクトリの api_<バージョン>.json である。
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

SOURCE_GLOB = "src/frontend/mame/luaengine*.cpp"
OUT_DIR = Path(__file__).resolve().parent
EMU_TABLE = "emu"

# auto 変数 = ...new_usertype<C++ のクラス>( "Lua の型名", ... の形。型名は次の行にあることがある。
USERTYPE_RE = re.compile(r"auto\s+(\w+)\s*=\s*[\w().]*?new_usertype<\s*([\w:]+)\s*>\(\s*\"(\w+)\"")
# 変数を経由しない new_usertype（text_buffer など）。メンバを引数に並べる。
INLINE_USERTYPE_RE = re.compile(r"(?<!=\s)sol\(\)\.registry\(\)\.new_usertype<\s*([\w:]+)\s*>\(\s*\"(\w+)\"(.*?)\);", re.S)
INLINE_MEMBER_RE = re.compile(r",\s*\"(\w+)\"\s*,")
MEMBER_RE = re.compile(r"\b(\w+)(?:\[\s*\"(\w+)\"\s*\]\s*=|\.set(?:_function)?\(\s*\"(\w+)\")")
BASES_RE = re.compile(r"sol::bases<\s*([\w:, ]+?)\s*>")
STATEMENT_END = ";"


def _bases_of(text: str, start: int) -> list[str]:
    """new_usertype の呼び出し文の中から基底クラス（C++ 名）を取り出す。"""
    statement = text[start:text.find(STATEMENT_END, start)]
    match = BASES_RE.search(statement)
    return [name.strip() for name in match.group(1).split(",")] if match else []


def parse(sources: list[str]) -> dict:
    types: dict[str, dict] = {EMU_TABLE: {"bases": [], "members": set()}}
    var_to_type = {EMU_TABLE: EMU_TABLE}
    cpp_to_type: dict[str, str] = {}
    pending_bases: dict[str, list[str]] = {}
    for text in sources:
        for m in USERTYPE_RE.finditer(text):
            var, cpp, name = m.groups()
            var_to_type[var] = name
            cpp_to_type[cpp] = name
            types.setdefault(name, {"bases": [], "members": set()})
            pending_bases[name] = _bases_of(text, m.start())
        for m in INLINE_USERTYPE_RE.finditer(text):
            cpp, name, args = m.groups()
            cpp_to_type[cpp] = name
            entry = types.setdefault(name, {"bases": [], "members": set()})
            entry["members"] |= {member for member in INLINE_MEMBER_RE.findall(args) if member != "new"}
        for m in MEMBER_RE.finditer(text):
            var, indexed, function = m.groups()
            if var in var_to_type:
                types[var_to_type[var]]["members"].add(indexed or function)
    for name, bases in pending_bases.items():
        types[name]["bases"] = [cpp_to_type.get(base, base) for base in bases]
    return {name: {"bases": entry["bases"], "members": sorted(entry["members"])}
            for name, entry in sorted(types.items())}


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    root, version = Path(sys.argv[1]), sys.argv[2]
    paths = sorted(root.glob(SOURCE_GLOB))
    if not paths:
        print(f"{root / SOURCE_GLOB} が見つからない")
        return 1
    catalog = {"version": version, "types": parse([p.read_text(encoding="utf-8") for p in paths])}
    out = OUT_DIR / f"api_{version}.json"
    out.write_text(json.dumps(catalog, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"{out}: {len(catalog['types'])} 型")
    return 0


if __name__ == "__main__":
    sys.exit(main())
