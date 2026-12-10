"""lua_scope の数え方の回帰テスト。

期待値は、lupa（Lua 5.4）で同じコードを load し、上限に達するまで詰め物のローカル変数を足す方法と、
debug.getinfo(f, "u").nups で求めた。実行は python3 -m unittest tools/check/test_lua_scope.py で行う。
"""
from __future__ import annotations

import unittest

from luaparser import ast

from lua_scope import ScopeAnalyzer


def _stats(source: str, name: str):
    analyzer = ScopeAnalyzer()
    analyzer.run(ast.parse(source))
    return next(f for f in analyzer.functions if f.name == name), analyzer


def _max_locals(body: str) -> int:
    stats, _ = _stats(f"local f = function()\n{body}\nend", "f")
    return stats.max_active_locals


class MaxActiveLocalsTest(unittest.TestCase):
    CASES = {
        "local a\nlocal b": 2,
        "local a, b, c = 1": 3,
        "for i = 1, 2 do local x end": 5,  # 内部変数3 + i + x
        "for k, v in pairs({}) do local x end": 7,  # 内部変数4 + k + v + x
        "local function g() end": 1,
        "repeat local x until x": 1,
        "if a then local x, y elseif b then local z else local w end": 2,
        "do local x end local y": 1,
        "do local a do local b for i = 1, 2 do local c end end end": 7,
        "local a local a local a": 3,
        "for _, _ in pairs({}) do end local a": 6,  # 同じ名前の再宣言もスコープを閉じるまで数える
        "local a, a = 1, 2 local b": 3,
    }

    def test_matches_lua54(self):
        for body, expected in self.CASES.items():
            with self.subTest(body=body):
                self.assertEqual(_max_locals(body), expected)


class UpvaluesTest(unittest.TestCase):
    def test_counts_outer_locals(self):
        stats, _ = _stats("local a, b = 1, 2 local f = function() return a + b end", "f")
        self.assertEqual(stats.upvalues, 2)

    def test_global_reference_adds_env(self):
        stats, analyzer = _stats("local a = 1 local f = function() print(a) end", "f")
        self.assertEqual(stats.upvalues, 2)  # a と _ENV
        self.assertEqual([g.name for g in analyzer.globals], ["print"])

    def test_intermediate_function_carries_upvalue(self):
        source = "local a = 1 local f = function() local g = function() return a end end"
        self.assertEqual(_stats(source, "f")[0].upvalues, 1)
        self.assertEqual(_stats(source, "g")[0].upvalues, 1)

    def test_main_chunk_always_has_env(self):
        self.assertEqual(_stats("local f = function() return 1 end", "<main>")[0].upvalues, 1)


class GlobalRefTest(unittest.TestCase):
    def test_detects_undefined_and_writes(self):
        _, analyzer = _stats("local t = {} t.x = y z = 1 local w = t.k", "<main>")
        self.assertEqual({(g.name, g.is_write) for g in analyzer.globals}, {("y", False), ("z", True)})

    def test_local_declared_after_use_is_global(self):
        _, analyzer = _stats("local f = function() return later end local later = 1", "<main>")
        self.assertEqual([g.name for g in analyzer.globals], ["later"])


if __name__ == "__main__":
    unittest.main()
