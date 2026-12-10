"""Lua ソースが持つ ROM の番地と PC を、P1 ROM と照合する静的チェック。

使い方は同じディレクトリの README.md を参照。失敗が1件でもあれば終了コード1で終わる。
"""
from __future__ import annotations

import os
import sys
from collections.abc import Callable, Iterable
from functools import partial
from dataclasses import dataclass
from pathlib import Path

from known_exceptions import KNOWN_EXCEPTIONS
from lua_refs import (FilterRef, LuaFile, PcRef, RomWrite, extract_filters, extract_ignore_a5_pcs,
                      extract_leading_zero_literals, extract_pc_compares, extract_ram_literals, extract_rom_writes,
                      extract_unknown_ram_names, load_ram_names)
from m68k_refs import Decoder, StructTarget, Target
from pat_file import parse_pat
from rom_image import RomImage, load_p1, rom_zip_path

REPO_ROOT = Path(__file__).resolve().parents[2]
LUA_DIR_ENV = "RBFF2_LUA_DIR"
DEFAULT_LUA_DIR = REPO_ROOT / "rbff2training"
PAT_GLOB = "patch/rom/rbff2h/*.pat"
# ワーク RAM の番地は ram.lua だけに書く。
RAM_FILE = "ram.lua"
# rbff2.lua の [0xA5] タップは、db.ignore_a5_pc の PC からの書き込みを無視する。
IGNORE_A5_TARGET = StructTarget(0xA5)

LITERAL, RAM_LITERAL, RAM_NAME, PAT, FILTER, IGNORE_A5, ROM_WRITE, PC_COMPARE = (
    "数値リテラル", "RAM 直書き", "RAM の名前", ".pat", "filter", "ignore_a5_pc", "ROM 直接書き換え", "pc 比較")
NO_ROM = "ROM がないため照合を省略"


@dataclass(frozen=True)
class CheckResult:
    name: str
    passed: int = 0
    failures: tuple[str, ...] = ()
    excepted: tuple[str, ...] = ()
    notes: tuple[str, ...] = ()
    skipped: str | None = None


def failures_only(name: str, problems: list) -> CheckResult:
    """ROM を使わない検査の結果を作る。problems の各要素は file、line、what を持つ。"""
    return CheckResult(name, failures=tuple(f"{p.file}:{p.line} {p.what}" for p in problems))


def check_pat(lua_dir: Path, rom: RomImage | None) -> CheckResult:
    entries, failures = [], []
    for path in sorted(lua_dir.glob(PAT_GLOB)):
        parsed, errors = parse_pat(path)
        entries.extend(parsed)
        failures.extend(f"{e.path.name}:{e.line} 書式が不正: {e.text!r}" for e in errors)
    if rom is None:
        return CheckResult(PAT, failures=tuple(failures), skipped=f"書式のみ検査（{len(entries)} 項目）")
    for e in entries:
        actual = rom.raw[e.addr] if e.addr < len(rom.raw) else None
        if actual != e.before:
            shown = "範囲外" if actual is None else f"{actual:02X}"
            failures.append(f"{e.path.name}:{e.line} ${e.addr:06X} 変更前 {e.before:02X}、ROM {shown}")
    return CheckResult(PAT, passed=len(entries) - len(failures), failures=tuple(failures))


def check_targets(name: str, refs: list[FilterRef], decoder: Decoder,
                  exceptions: dict[tuple[int, Target], str]) -> CheckResult:
    """各 PC の命令が対象の番地を参照するかを検査する。例外表に載る組は失敗に数えない。"""
    passed, failures, excepted, used = 0, [], [], set()
    for ref in refs:
        where = f"{ref.file}:{ref.line} addr={ref.addr_expr} pc=${ref.pc:06X}"
        if ref.target is None:
            failures.append(f"{where} addr を番地に解決できない")
            continue
        insn = decoder.decode(ref.pc)
        if insn is not None and insn.references(ref.target):
            passed += 1
            continue
        key = (ref.pc, ref.target)
        if key in exceptions:
            used.add(key)
            excepted.append(f"{where} {exceptions[key]}")
            continue
        insn_text = "命令として読めない" if insn is None else insn.text
        failures.append(f"{where} {insn_text} は {ref.target.describe()} を参照しない")
    notes = tuple(f"使われていない例外 pc=${pc:06X} {target.describe()}" for pc, target in set(exceptions) - used)
    return CheckResult(name, passed, tuple(failures), tuple(excepted), notes)


def check_rom_writes(writes: list[RomWrite], rom: RomImage) -> CheckResult:
    passed, failures = 0, []
    for w in (w for w in writes if w.form == "toggle"):
        actual = rom.read_be(w.addr, w.size)
        if actual in w.candidates:
            passed += 1
        else:
            width = w.size * 2
            shown = " / ".join(f"{c:0{width}X}" for c in w.candidates)
            failures.append(f"{w.file}:{w.line} ${w.addr:06X} 候補 {shown}、ROM {actual:0{width}X}")
    notes = (f"新しい値だけを書く {sum(w.form == 'new-only' for w in writes)} 行と、"
             f"値が式の {sum(w.form == 'expression' for w in writes)} 行は照合の対象外",)
    return CheckResult(ROM_WRITE, passed, tuple(failures), notes=notes)


def check_pc_compares(refs: list[PcRef], decoder: Decoder) -> CheckResult:
    failures = tuple(f"{r.file}:{r.line} pc=${r.pc:06X} は命令として読めない"
                     for r in refs if decoder.decode(r.pc) is None)
    return CheckResult(PC_COMPARE, len(refs) - len(failures), failures)


def _gather(files: Iterable[LuaFile], extract: Callable) -> list:
    return [item for lua in files for item in extract(lua)]


def run(lua_dir: Path, rom: RomImage | None) -> list[CheckResult]:
    files = [LuaFile(path) for path in sorted(lua_dir.glob("*.lua"))]
    ram_file = next((lua for lua in files if lua.name == RAM_FILE), None)
    ram_names = load_ram_names(ram_file) if ram_file else {}
    filter_refs, unresolved = [], []
    for lua in files:
        refs, problems = extract_filters(lua, ram_names)
        filter_refs.extend(refs)
        unresolved.extend(f"{u.file}:{u.line} {u.what}" for u in problems)
    results = [
        failures_only(LITERAL, _gather(files, extract_leading_zero_literals)),
        failures_only(RAM_LITERAL, _gather((lua for lua in files if lua is not ram_file), extract_ram_literals)),
        failures_only(RAM_NAME, _gather(files, partial(extract_unknown_ram_names, ram_names=ram_names))),
        check_pat(lua_dir, rom),
    ]
    if rom is None:
        results.append(CheckResult(FILTER, failures=tuple(unresolved), skipped=NO_ROM))
        results.extend(CheckResult(name, skipped=NO_ROM) for name in (IGNORE_A5, ROM_WRITE, PC_COMPARE))
        return results
    decoder = Decoder(rom.program)
    filter_result = check_targets(FILTER, filter_refs, decoder, KNOWN_EXCEPTIONS)
    ignore_refs = [FilterRef(r.file, r.line, "db.ignore_a5_pc", IGNORE_A5_TARGET, r.pc)
                   for r in _gather(files, extract_ignore_a5_pcs)]
    return [
        *results,
        CheckResult(FILTER, filter_result.passed, (*unresolved, *filter_result.failures),
                    filter_result.excepted, filter_result.notes),
        check_targets(IGNORE_A5, ignore_refs, decoder, {}),
        check_rom_writes(_gather(files, extract_rom_writes), rom),
        check_pc_compares(_gather(files, extract_pc_compares), decoder),
    ]


def print_report(results: list[CheckResult]) -> None:
    for r in results:
        status = f"省略: {r.skipped}" if r.skipped else "照合済み"
        print(f"[{r.name}] 一致 {r.passed}、例外 {len(r.excepted)}、失敗 {len(r.failures)}（{status}）")
        for label, lines in (("失敗", r.failures), ("例外", r.excepted), ("注記", r.notes)):
            for line in lines:
                print(f"  {label}: {line}")


def main() -> int:
    lua_dir = Path(os.environ.get(LUA_DIR_ENV, DEFAULT_LUA_DIR))
    zip_path = rom_zip_path(REPO_ROOT)
    rom = load_p1(zip_path)
    print(f"Lua: {lua_dir}")
    print(f"ROM: {zip_path}{'' if rom else '（見つからない）'}")
    results = run(lua_dir, rom)
    print_report(results)
    return 1 if any(r.failures for r in results) else 0


if __name__ == "__main__":
    sys.exit(main())
