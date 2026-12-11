"""Lua ソースの変数のスコープを検査する静的チェック。

ファイルの分割や関数の切り出しで生じる参照漏れ（未定義のグローバル変数）と、
Lua 5.4 の制限（ローカル変数と上位値の数）の超過を、MAME を起動する前に見つける。
使い方は同じディレクトリの README.md を参照。失敗が1件でもあれば終了コード1で終わる。
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

from luaparser import ast
from luaparser import astnodes as A

from lua_scope import FunctionStats, GlobalRef, ScopeAnalyzer

REPO_ROOT = Path(__file__).resolve().parents[2]
LUA_DIR_ENV = "RBFF2_LUA_DIR"
DEFAULT_LUA_DIR = REPO_ROOT / "rbff2training"

# Lua 5.4 の lparser.c の MAXVARS と MAXUPVAL。
MAX_ACTIVE_LOCALS = 200
MAX_UPVALUES = 255
REPORT_TOP = 3

LUA_STANDARD_GLOBALS = frozenset((
    "_G", "_VERSION", "assert", "collectgarbage", "dofile", "error", "getmetatable", "ipairs", "load",
    "loadfile", "next", "pairs", "pcall", "print", "rawequal", "rawget", "rawlen", "rawset", "require",
    "select", "setmetatable", "tonumber", "tostring", "type", "warn", "xpcall",
    "coroutine", "debug", "io", "math", "os", "package", "string", "table", "utf8",
))
# MAME が Lua プラグインに渡すグローバル変数。
MAME_GLOBALS = frozenset(("emu", "manager"))
# init.lua は、ignore_files に載っていない .lua ファイルを ROM 名ごとのスクリプトとして登録する。
PLUGIN_PREFIX = "rbff2training/"
INIT_FILE = "init.lua"
IGNORE_TABLE = "ignore_files"
ALLOWED_GLOBALS = LUA_STANDARD_GLOBALS | MAME_GLOBALS


def analyze(tree) -> ScopeAnalyzer:
    analyzer = ScopeAnalyzer()
    analyzer.run(tree)
    return analyzer


def global_failures(file: str, refs: list[GlobalRef]) -> list[str]:
    failures = []
    for ref in refs:
        if ref.is_write:
            failures.append(f"{file}:{ref.line} グローバル変数 {ref.name} へ代入している")
        elif ref.name not in ALLOWED_GLOBALS:
            failures.append(f"{file}:{ref.line} 未定義の変数 {ref.name} を参照している")
    return failures


def limit_failures(file: str, functions: list[FunctionStats]) -> list[str]:
    failures = []
    for f in functions:
        if f.max_active_locals > MAX_ACTIVE_LOCALS:
            failures.append(f"{file}:{f.line} {f.name} のローカル変数 {f.max_active_locals} 個が上限 {MAX_ACTIVE_LOCALS} を超える")
        if f.upvalues > MAX_UPVALUES:
            failures.append(f"{file}:{f.line} {f.name} の上位値 {f.upvalues} 個が上限 {MAX_UPVALUES} を超える")
    return failures


def _required_modules(tree) -> set[str]:
    """require("rbff2training/x") で読み込むモジュールのファイル名（x.lua）を集める。"""
    names = set()
    for node in ast.walk(tree):
        if (isinstance(node, A.Call) and isinstance(node.func, A.Name) and node.func.id == "require"
                and node.args and isinstance(node.args[0], A.String)):
            text = node.args[0].s if isinstance(node.args[0].s, str) else node.args[0].s.decode()
            if text.startswith(PLUGIN_PREFIX):
                names.add(text[len(PLUGIN_PREFIX):] + ".lua")
    return names


def _ignore_files(tree) -> set[str] | None:
    for node in ast.walk(tree):
        if isinstance(node, A.LocalAssign):
            for target, value in zip(node.targets, node.values):
                if isinstance(target, A.Name) and target.id == IGNORE_TABLE and isinstance(value, A.Table):
                    return {f.key.s if isinstance(f.key.s, str) else f.key.s.decode()
                            for f in value.fields if isinstance(f.key, A.String)}
    return None


def module_registration_failures(lua_dir: Path, trees: dict[str, object]) -> list[str]:
    """require で読み込むモジュールが init.lua の ignore_files に載っているかを検査する。"""
    if INIT_FILE not in trees:
        return []
    ignored = _ignore_files(trees[INIT_FILE])
    if ignored is None:
        return [f"{INIT_FILE}: {IGNORE_TABLE} が見つからない"]
    required = set().union(*(_required_modules(tree) for tree in trees.values()))
    return [f"{INIT_FILE}: {name} は require で読み込むモジュールだが {IGNORE_TABLE} にない（ROM 用スクリプトとして登録される）"
            for name in sorted(required - ignored) if (lua_dir / name).is_file()]


def compile_failures(paths: list[Path]) -> tuple[list[str], str | None]:
    """lupa があれば Lua 5.4 で全ファイルをコンパイルする。なければ省略の理由を返す。"""
    try:
        from lupa import lua54
    except ImportError:
        return [], "lupa がないため Lua 5.4 でのコンパイルを省略"
    compile_chunk = lua54.LuaRuntime().eval(
        "function(src, name) local f, err = load(src, '@' .. name) return f ~= nil, err end")
    failures = []
    for path in paths:
        ok, err = compile_chunk(path.read_text(encoding="utf-8"), path.name)
        if not ok:
            failures.append(str(err))
    return failures, None


def print_ranking(title: str, rows: list[tuple[str, FunctionStats]], key, limit: int) -> None:
    print(f"[{title}] 上限 {limit}")
    for file, f in sorted(rows, key=lambda row: -key(row[1]))[:REPORT_TOP]:
        print(f"  {key(f):4d}（残り {limit - key(f)}）{file}:{f.line} {f.name}")


def main() -> int:
    lua_dir = Path(os.environ.get(LUA_DIR_ENV, DEFAULT_LUA_DIR))
    paths = sorted(lua_dir.rglob("*.lua"))
    print(f"Lua: {lua_dir}（{len(paths)} ファイル）")
    failures: list[str] = []
    rows: list[tuple[str, FunctionStats]] = []
    trees = {path.relative_to(lua_dir).as_posix(): ast.parse(path.read_text(encoding="utf-8")) for path in paths}
    for path in paths:
        name = path.relative_to(lua_dir).as_posix()
        analyzer = analyze(trees[name])
        failures += global_failures(name, analyzer.globals)
        failures += limit_failures(name, analyzer.functions)
        rows += [(name, f) for f in analyzer.functions]
    failures += module_registration_failures(lua_dir, trees)
    compile_errors, compile_skipped = compile_failures(paths)
    failures += compile_errors

    print_ranking("同時に有効なローカル変数", rows, lambda f: f.max_active_locals, MAX_ACTIVE_LOCALS)
    print_ranking("上位値", rows, lambda f: f.upvalues, MAX_UPVALUES)
    print(f"[コンパイル] {'省略: ' + compile_skipped if compile_skipped else 'Lua 5.4 で照合済み'}")
    print(f"[失敗] {len(failures)} 件")
    for line in failures:
        print(f"  失敗: {line}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
