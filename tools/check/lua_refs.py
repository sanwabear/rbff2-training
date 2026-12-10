"""Lua ソースを構文解析し、ROM と照合すべき番地と PC を抽出する。

コメントは構文解析の時点で除かれるため、コメントアウトされた PC は抽出対象にならない。
"""
from __future__ import annotations

import re
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

from luaparser import ast
from luaparser import astnodes as A

from m68k_refs import AbsTarget, StructTarget, Target
from rom_image import P1_SIZE

# mem.lua の load_memory_tap は、$FF 以下の番地をプレイヤー構造体の先頭からのオフセットとして扱う。
STRUCT_OFFSET_MAX = 0xFF
ROM_WRITE_SIZES = {"wd08": 1, "wd16": 2, "wd32": 4}
# Lua は 004114 を10進数の4114と読む。16進数の 0x の書き忘れを疑う。
LEADING_ZERO_DECIMAL = re.compile(r"0\d+")


@dataclass(frozen=True)
class FilterRef:
    file: str
    line: int
    addr_expr: str
    target: Target | None
    pc: int


@dataclass(frozen=True)
class PcRef:
    file: str
    line: int
    pc: int


@dataclass(frozen=True)
class RomWrite:
    file: str
    line: int
    addr: int
    size: int
    candidates: tuple[int, ...]
    form: str  # "toggle"（条件 and 値 or 値）、"new-only"（新しい値だけ）、"expression"（その他）


@dataclass(frozen=True)
class Unresolved:
    file: str
    line: int
    what: str


def _int(node: A.Node) -> int | None:
    """整数の数値リテラルを int で返す。luaparser は 004114 のような先頭 0 の10進数を float で返す。"""
    if not isinstance(node, A.Number):
        return None
    value = node.n
    if isinstance(value, float):
        return int(value) if value.is_integer() else None
    return value


def _ternary_ints(node: A.Node) -> tuple[int, int] | None:
    """条件 and 値 or 値 の形なら、二つの値を返す。"""
    if isinstance(node, A.OrLoOp) and isinstance(node.left, A.AndLoOp):
        when_true, when_false = _int(node.left.right), _int(node.right)
        if when_true is not None and when_false is not None:
            return when_true, when_false
    return None


def _source(node: A.Node) -> str:
    return ast.to_lua_source(node).strip()


def _chain(node: A.Node) -> list[str] | None:
    """a.b.c の形の参照を ["a", "b", "c"] に変換する。それ以外は None を返す。"""
    if isinstance(node, A.Name):
        return [node.id]
    if isinstance(node, A.Index) and isinstance(node.idx, A.Name) and node.notation == A.IndexNotation.DOT:
        head = _chain(node.value)
        return None if head is None else [*head, node.idx.id]
    return None


def _field_name(field: A.Field) -> str | None:
    if isinstance(field.key, A.Name) and not field.between_brackets:
        return field.key.id
    return None


def _table_fields(table: A.Table) -> dict[str, A.Node]:
    return {name: f.value for f in table.fields if (name := _field_name(f)) is not None}


class LuaFile:
    def __init__(self, path: Path):
        self.name = path.name
        tree = ast.parse(path.read_text(encoding="utf-8"))
        self._by_type: dict[type, list[A.Node]] = defaultdict(list)
        for node in ast.walk(tree):
            self._by_type[type(node)].append(node)

    def nodes(self, *types: type) -> list[A.Node]:
        return [n for t in types for n in self._by_type.get(t, [])]


def _resolve_pcs(node: A.Node) -> list[int] | None:
    """filter の値（数値か数値の表）を PC の一覧にする。それ以外の式は None を返す。"""
    if (value := _int(node)) is not None:
        return [value]
    if isinstance(node, A.Table):
        pcs = [_int(f.value) for f in node.fields]
        return None if None in pcs else pcs
    return None


def _addr_tables(lua: LuaFile) -> list[dict[str, A.Node]]:
    """base を持つ addr = { ... } の定義（プレイヤーや飛び道具の p.addr）をすべて集める。"""
    tables = []
    for field in lua.nodes(A.Field):
        if _field_name(field) == "addr" and isinstance(field.value, A.Table):
            fields = _table_fields(field.value)
            if "base" in fields:
                tables.append(fields)
    return tables


def _target_of_value(value: A.Node) -> Target | None:
    if (number := _int(value)) is not None:
        return StructTarget(number) if number <= STRUCT_OFFSET_MAX else AbsTarget((number,))
    if isinstance(value, A.AddOp) and _chain(value.left) == ["base"] and (offset := _int(value.right)) is not None:
        return StructTarget(offset)
    # p1 and 1P の番地 or 2P の番地
    if (pair := _ternary_ints(value)) is not None:
        return AbsTarget(pair)
    return None


def _lookup(fields: dict[str, A.Node], path: list[str]) -> A.Node | None:
    value: A.Node | None = None
    for name in path:
        value = fields.get(name)
        if value is None:
            return None
        fields = _table_fields(value) if isinstance(value, A.Table) else {}
    return value


def _resolve_addr(node: A.Node, addr_tables: list[dict[str, A.Node]]) -> Target | None:
    """addr の値を番地にする。p.addr.x の形は、x を持つすべての addr 表で同じ番地に解決できる場合に限る。"""
    if isinstance(node, A.Number):
        return _target_of_value(node)
    chain = _chain(node)
    if not chain or "addr" not in chain:
        return None
    path = chain[chain.index("addr") + 1:]
    values = [v for table in addr_tables if (v := _lookup(table, path)) is not None]
    targets = {_target_of_value(v) for v in values}
    return targets.pop() if len(targets) == 1 else None


def extract_filters(lua: LuaFile) -> tuple[list[FilterRef], list[Unresolved]]:
    """[{ addr = ..., filter = ... }] = コールバック の形のタップ定義から、番地と PC の組を取り出す。"""
    addr_tables = _addr_tables(lua)
    refs: list[FilterRef] = []
    unresolved: list[Unresolved] = []
    for field in lua.nodes(A.Field):
        if not isinstance(field.key, A.Table):
            continue
        spec = _table_fields(field.key)
        if "addr" not in spec or "filter" not in spec:
            continue
        pcs = _resolve_pcs(spec["filter"])
        if pcs is None:
            unresolved.append(Unresolved(lua.name, field.line, f"filter を解決できない: {_source(spec['filter'])}"))
            continue
        addr_number = _int(spec["addr"])
        addr_expr = _source(spec["addr"]) if addr_number is None else f"0x{addr_number:X}"
        target = _resolve_addr(spec["addr"], addr_tables)
        refs.extend(FilterRef(lua.name, field.line, addr_expr, target, pc) for pc in pcs)
    return refs, unresolved


def extract_ignore_a5_pcs(lua: LuaFile) -> list[PcRef]:
    """db.ignore_a5_pc = ut.new_set(...) の引数を取り出す。"""
    refs: list[PcRef] = []
    for node in lua.nodes(A.Assign):
        for target, value in zip(node.targets, node.values):
            if _chain(target) == ["db", "ignore_a5_pc"] and isinstance(value, A.Call):
                refs.extend(PcRef(lua.name, arg.line, pc) for arg in value.args if (pc := _int(arg)) is not None)
    return refs


def _rom_write_value(value: A.Node) -> tuple[str, tuple[int, ...]]:
    """条件 and 値 or 値 の形なら、二つの値のどちらかが ROM の元の値である。

    どちらが元の値かは書き手によって逆になるため（例: camerawork）、両方を候補として返す。
    """
    if _int(value) is not None:
        return "new-only", ()
    if (pair := _ternary_ints(value)) is not None:
        return "toggle", pair
    return "expression", ()


def extract_rom_writes(lua: LuaFile) -> list[RomWrite]:
    """mem.wd08/wd16/wd32 で ROM の範囲に書き込む呼び出しを取り出す。"""
    writes: list[RomWrite] = []
    for call in lua.nodes(A.Call):
        func = _chain(call.func)
        if func is None or len(func) != 2 or func[0] != "mem" or func[1] not in ROM_WRITE_SIZES:
            continue
        addr = _int(call.args[0]) if len(call.args) == 2 else None
        if addr is None or addr >= P1_SIZE:
            continue
        form, candidates = _rom_write_value(call.args[1])
        writes.append(RomWrite(lua.name, call.line, addr, ROM_WRITE_SIZES[func[1]], candidates, form))
    return writes


def _is_pc(node: A.Node) -> bool:
    if isinstance(node, A.Name):
        return node.id == "pc"
    return isinstance(node, A.Call) and _chain(node.func) == ["mem", "pc"]


def extract_pc_compares(lua: LuaFile) -> list[PcRef]:
    """pc == 0x... や mem.pc() ~= 0x... の比較から PC を取り出す。"""
    refs: list[PcRef] = []
    for node in lua.nodes(A.EqToOp, A.NotEqToOp):
        for pc_side, value_side in ((node.left, node.right), (node.right, node.left)):
            if _is_pc(pc_side) and (pc := _int(value_side)) is not None:
                refs.append(PcRef(lua.name, node.line, pc))
    return refs


def extract_leading_zero_literals(lua: LuaFile) -> list[Unresolved]:
    """先頭が 0 の10進数リテラル（004114 など）を取り出す。"""
    return [Unresolved(lua.name, n.line, f"先頭が 0 の10進数 {n.first_token.text}（0x の書き忘れの疑い）")
            for n in lua.nodes(A.Number)
            if n.first_token is not None and LEADING_ZERO_DECIMAL.fullmatch(n.first_token.text)]
