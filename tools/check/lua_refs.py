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

from known_exceptions import NON_ADDRESS_FIELDS, NON_ADDRESS_TABLES
from m68k_refs import AbsTarget, StructTarget, Target
from rom_image import P1_SIZE

# mem.lua の load_memory_tap は、$FF 以下の番地をプレイヤー構造体の先頭からのオフセットとして扱う。
STRUCT_OFFSET_MAX = 0xFF
ROM_WRITE_SIZES = {"wd08": 1, "wd16": 2, "wd32": 4}
WORK_RAM = range(0x100000, 0x110000)
RAM_TABLE_NAME = "ram"
# ram.player[i].x のように添字で引く要素を、名前の上では player[].x と表す。
LIST_MARK = "[]"
COMPARE_OPS = (A.EqToOp, A.NotEqToOp, A.LessThanOp, A.LessOrEqThanOp, A.GreaterThanOp, A.GreaterOrEqThanOp)
# Lua は 004114 を10進数の4114と読む。16進数の 0x の書き忘れを疑う。
LEADING_ZERO_DECIMAL = re.compile(r"0\d+")


@dataclass(frozen=True)
class FilterRef:
    file: str
    line: int
    addr_expr: str
    target: Target | None
    pc: int
    kind: str | None = None  # 仕掛ける tap の種類（wp08、rp16 など）。表から決まらなければ None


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


def _ram_key(node: A.Node) -> str | None:
    """ram.a.b を "a.b" に、ram.player[添字].x を "player[].x" にする。ram の参照でなければ None を返す。"""
    if isinstance(node, A.Index) and node.notation == A.IndexNotation.DOT and isinstance(node.idx, A.Name):
        inner = node.value
        if isinstance(inner, A.Index) and inner.notation == A.IndexNotation.SQUARE:
            head = _chain(inner.value)
            if head and head[0] == RAM_TABLE_NAME and len(head) > 1:
                return ".".join(head[1:]) + LIST_MARK + "." + node.idx.id
            return None
    chain = _chain(node)
    if chain and chain[0] == RAM_TABLE_NAME and len(chain) > 1:
        return ".".join(chain[1:])
    return None


def ram_lookup(key: str, ram_names: dict[str, int]) -> tuple[int, ...] | None:
    """名前を番地にする。player[].x は全要素の番地の組を返し、x を持たない要素が一つでもあれば None を返す。"""
    if LIST_MARK not in key:
        addr = ram_names.get(key)
        return None if addr is None else (addr,)
    table, field = key.split(LIST_MARK + ".", 1)
    indexes = sorted({int(name[len(table) + 1:].split(".", 1)[0]) for name in ram_names if name.startswith(table + ".")})
    addrs = tuple(ram_names.get(f"{table}.{n}.{field}") for n in indexes)
    return None if not addrs or None in addrs else addrs


def _target_of_value(value: A.Node, ram_names: dict[str, int]) -> Target | None:
    if (number := _int(value)) is not None:
        return StructTarget(number) if number <= STRUCT_OFFSET_MAX else AbsTarget((number,))
    # base + オフセット（数値か ram.obj.x）
    if isinstance(value, A.AddOp) and _chain(value.left) == ["base"]:
        offset = _int(value.right)
        if offset is None and (key := _ram_key(value.right)) is not None:
            offsets = ram_lookup(key, ram_names)
            offset = offsets[0] if offsets and len(offsets) == 1 else None
        return None if offset is None else StructTarget(offset)
    # p1 and 1P の番地 or 2P の番地
    if (pair := _ternary_ints(value)) is not None:
        return AbsTarget(pair)
    if (key := _ram_key(value)) is not None:
        addrs = ram_lookup(key, ram_names)
        return None if addrs is None else AbsTarget(addrs)
    return None


def _lookup(fields: dict[str, A.Node], path: list[str]) -> A.Node | None:
    value: A.Node | None = None
    for name in path:
        value = fields.get(name)
        if value is None:
            return None
        fields = _table_fields(value) if isinstance(value, A.Table) else {}
    return value


def load_ram_names(lua: LuaFile) -> dict[str, int]:
    """ram.lua の表を、ドット区切りの名前（game.vs_mode、player.1.char など）と番地の対応にする。"""
    names: dict[str, int] = {}

    def walk(table: A.Table, prefix: str) -> None:
        position = 0
        for field in table.fields:
            name = _field_name(field)
            if name is None:
                position += 1
                name = str(position)
            if isinstance(field.value, A.Table):
                walk(field.value, f"{prefix}{name}.")
            elif (number := _int(field.value)) is not None:
                names[f"{prefix}{name}"] = number

    for node in lua.nodes(A.LocalAssign):
        for target, value in zip(node.targets, node.values):
            if isinstance(target, A.Name) and target.id == RAM_TABLE_NAME and isinstance(value, A.Table):
                walk(value, "")
    return names


def _resolve_addr(node: A.Node, addr_tables: list[dict[str, A.Node]], ram_names: dict[str, int]) -> Target | None:
    """addr の値を番地にする。

    数値と ram.x.y の形はそのまま解決する。p.addr.x の形は、x を持つすべての addr 表で同じ番地に解決できる場合に限る。
    """
    chain = _chain(node)
    if _ram_key(node) is not None or not chain or "addr" not in chain:
        return _target_of_value(node, ram_names)
    path = chain[chain.index("addr") + 1:]
    values = [v for table in addr_tables if (v := _lookup(table, path)) is not None]
    targets = {_target_of_value(v, ram_names) for v in values}
    return targets.pop() if len(targets) == 1 else None


TAP_KINDS = frozenset(f"{d}p{w:02d}" for d in "wr" for w in (8, 16, 32))


def _tap_kinds(lua: LuaFile) -> dict[int, str]:
    """tap の定義表の各要素（Field の id）を、その表の種類（wp08 など）に対応づける。

    定義表は、wp08 = { ... }（表の要素か代入）と、ut.hash_add_all(p.wp08, { ... }) の形で書く。
    """
    tables: list[tuple[A.Table, str]] = []
    for field in lua.nodes(A.Field):
        if (name := _field_name(field)) in TAP_KINDS and isinstance(field.value, A.Table):
            tables.append((field.value, name))
    for node in (*lua.nodes(A.Assign), *lua.nodes(A.LocalAssign)):
        for target, value in zip(node.targets, node.values):
            chain = _chain(target)
            if chain and chain[-1] in TAP_KINDS and isinstance(value, A.Table):
                tables.append((value, chain[-1]))
    for call in lua.nodes(A.Call):
        chain = _chain(call.func)
        if chain and chain[-1] == "hash_add_all" and len(call.args) >= 2 and isinstance(call.args[1], A.Table):
            head = _chain(call.args[0])
            if head and head[-1] in TAP_KINDS:
                tables.append((call.args[1], head[-1]))
    return {id(field): kind for table, kind in tables for field in table.fields}


def extract_filters(lua: LuaFile, ram_names: dict[str, int]) -> tuple[list[FilterRef], list[Unresolved]]:
    """[{ addr = ..., filter = ... }] = コールバック の形のタップ定義から、番地と PC の組を取り出す。"""
    addr_tables = _addr_tables(lua)
    kinds = _tap_kinds(lua)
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
        target = _resolve_addr(spec["addr"], addr_tables, ram_names)
        refs.extend(FilterRef(lua.name, field.line, addr_expr, target, pc, kinds.get(id(field))) for pc in pcs)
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


def _rom_write_size(call: A.Call) -> int | None:
    """mem.wd08/wd16/wd32(番地, 値) の呼び出しなら、書き込むバイト数を返す。"""
    func = _chain(call.func)
    if func is None or len(func) != 2 or func[0] != "mem" or len(call.args) != 2:
        return None
    return ROM_WRITE_SIZES.get(func[1])


def extract_rom_writes(lua: LuaFile) -> list[RomWrite]:
    """mem.wd08/wd16/wd32 で ROM の範囲に書き込む呼び出しを取り出す。"""
    writes: list[RomWrite] = []
    for call in lua.nodes(A.Call):
        size = _rom_write_size(call)
        addr = _int(call.args[0]) if size else None
        if addr is None or addr >= P1_SIZE:
            continue
        form, candidates = _rom_write_value(call.args[1])
        writes.append(RomWrite(lua.name, call.line, addr, size, candidates, form))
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


def _numbers_in(node: A.Node) -> list[A.Number]:
    return [n for n in ast.walk(node) if isinstance(n, A.Number)]


def _non_address_numbers(lua: LuaFile) -> set[int]:
    """ワーク RAM の範囲の値でも番地ではない数値リテラル（の id）を集める。"""
    excluded: set[int] = set()
    for field in lua.nodes(A.Field):
        if _field_name(field) in NON_ADDRESS_FIELDS:
            excluded |= {id(n) for n in _numbers_in(field.value)}
    for node in lua.nodes(A.LocalAssign, A.Assign):
        for target, value in zip(node.targets, node.values):
            if isinstance(target, A.Name) and target.id in NON_ADDRESS_TABLES:
                excluded |= {id(n) for n in _numbers_in(value)}
    # pc との比較（0x100000 < pc など）は、ROM の範囲の判定である。
    for node in lua.nodes(*COMPARE_OPS):
        if _is_pc(node.left) or _is_pc(node.right):
            excluded |= {id(n) for n in _numbers_in(node)}
    # mem.wd08/wd16/wd32 の書き込む値は、ROM に書く機械語やデータである。
    for call in lua.nodes(A.Call):
        if _rom_write_size(call):
            excluded |= {id(n) for n in _numbers_in(call.args[1])}
    return excluded


def extract_ram_literals(lua: LuaFile) -> list[Unresolved]:
    """ram.lua の外にある、ワーク RAM の番地の16進数リテラルを取り出す。"""
    excluded = _non_address_numbers(lua)
    return [Unresolved(lua.name, n.line, f"ワーク RAM の番地 {n.first_token.text} を直書きしている（ram.lua の名前を使う）")
            for n in lua.nodes(A.Number)
            if id(n) not in excluded and n.first_token is not None
            and n.first_token.text.lower().startswith("0x") and _int(n) in WORK_RAM]


def extract_unknown_ram_names(lua: LuaFile, ram_names: dict[str, int]) -> list[Unresolved]:
    """ram.lua に存在しない名前（ram.game.freez など）の参照を取り出す。Lua では nil になり、実行時まで気づけない。"""
    tables = set()
    for name in ram_names:
        parts = name.split(".")
        tables |= {".".join(parts[:i]) for i in range(1, len(parts))}
    unknown = []
    for node in lua.nodes(A.Index):
        key = _ram_key(node)
        if key is not None and key not in tables and ram_lookup(key, ram_names) is None:
            unknown.append(Unresolved(lua.name, node.line, f"ram.{key} は ram.lua にない"))
    return unknown
