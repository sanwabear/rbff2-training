"""Lua の変数のスコープを解析し、グローバル変数の参照と、関数ごとのローカル変数と上位値の数を求める。

Lua 5.4 の制限（1関数で同時に有効なローカル変数は200個、上位値は255個）を超える前に気づくために使う。
"""
from __future__ import annotations

from dataclasses import dataclass, field

from luaparser import astnodes as A

# Lua 5.4 の lparser.c は、数値の for に3個、汎用の for に4個の内部変数（"(for state)"）を確保する。
NUMERIC_FOR_HIDDEN_LOCALS = 3
GENERIC_FOR_HIDDEN_LOCALS = 4
# グローバル変数の参照は _ENV という上位値を経由する。_ENV の宣言の識別番号として 0 を使う。
ENV_DECL = 0


@dataclass(frozen=True)
class GlobalRef:
    name: str
    line: int
    is_write: bool


@dataclass(frozen=True)
class FunctionStats:
    name: str
    line: int
    max_active_locals: int
    upvalues: int


@dataclass
class _Function:
    name: str
    line: int
    parent: _Function | None
    active: int = 0
    max_active: int = 0
    upvalues: set[int] = field(default_factory=set)


@dataclass
class _Scope:
    function: _Function
    names: dict[str, int] = field(default_factory=dict)  # 名前 → 宣言の識別番号
    declared: int = 0  # 同じ名前の再宣言（for _, _ in ...）も1個として数える


class ScopeAnalyzer:
    def __init__(self) -> None:
        self.globals: list[GlobalRef] = []
        self.functions: list[FunctionStats] = []
        self._scopes: list[_Scope] = []
        self._owner: dict[int, _Function] = {}  # 宣言の識別番号 → 宣言した関数
        self._next_id = 0
        self._line = 0  # luaparser は Name に行番号を持たせないため、直前の文や式の行番号で代用する

    # ---- スコープの管理

    def _declare(self, name: str) -> None:
        scope = self._scopes[-1]
        self._next_id += 1
        scope.names[name] = self._next_id
        scope.declared += 1
        self._owner[self._next_id] = scope.function
        scope.function.active += 1
        scope.function.max_active = max(scope.function.max_active, scope.function.active)

    def _push_block(self) -> None:
        self._scopes.append(_Scope(self._scopes[-1].function))

    def _pop_block(self) -> None:
        scope = self._scopes.pop()
        scope.function.active -= scope.declared

    def _resolve(self, name: str, line: int, is_write: bool) -> None:
        for scope in reversed(self._scopes):
            if name in scope.names:
                decl = scope.names[name]
                owner = self._owner[decl]
                # 宣言した関数より内側の関数は、すべてこの変数を上位値として持つ。
                func = self._scopes[-1].function
                while func is not owner and func is not None:
                    func.upvalues.add(decl)
                    func = func.parent
                return
        self.globals.append(GlobalRef(name, line, is_write))
        func = self._scopes[-1].function
        while func is not None:
            func.upvalues.add(ENV_DECL)
            func = func.parent

    # ---- 走査

    def run(self, chunk: A.Chunk) -> None:
        # Lua 5.4 のメインチャンクは、グローバル変数を参照しなくても _ENV を上位値に持つ。
        main = _Function("<main>", 1, None, upvalues={ENV_DECL})
        self._scopes.append(_Scope(main))
        self._block(chunk.body.body)
        self._finish(self._scopes.pop())

    def _finish(self, scope: _Scope) -> None:
        f = scope.function
        self.functions.append(FunctionStats(f.name, f.line, f.max_active, len(f.upvalues)))

    def _block(self, statements: list[A.Node]) -> None:
        for stmt in statements:
            self._stmt(stmt)

    def _scoped_block(self, block: A.Block, names: list[str] = (), hidden: int = 0) -> None:
        self._push_block()
        for i in range(hidden):
            self._declare(f"(for state {i})")
        for name in names:
            self._declare(name)
        self._block(block.body)
        self._pop_block()

    def _function(self, name: str, line: int, args: list[A.Node], body: A.Block, is_method: bool = False) -> None:
        func = _Function(name, line, self._scopes[-1].function)
        self._scopes.append(_Scope(func))
        if is_method:
            self._declare("self")
        for arg in args:
            if isinstance(arg, A.Name):
                self._declare(arg.id)
        self._block(body.body)
        self._finish(self._scopes.pop())

    def _stmt(self, node: A.Node) -> None:
        self._line = getattr(node, "line", None) or self._line
        if isinstance(node, A.LocalAssign):
            for target, value in _pairs(node.targets, node.values):
                self._expr(value, _name_of(target))
            for target in node.targets:
                self._declare(target.id)
        elif isinstance(node, A.LocalFunction):
            self._declare(node.name.id)
            self._function(node.name.id, node.line, node.args, node.body)
        elif isinstance(node, A.Assign):
            for target, value in _pairs(node.targets, node.values):
                self._expr(value, _name_of(target))
            for target in node.targets:
                self._target(target)
        elif isinstance(node, A.Function):
            self._target(node.name)
            self._function(_name_of(node.name), node.line, node.args, node.body)
        elif isinstance(node, A.Method):
            self._expr(node.source)
            self._function(f"{_name_of(node.source)}:{node.name.id}", node.line, node.args, node.body, True)
        elif isinstance(node, A.Fornum):
            for expr in (node.start, node.stop, node.step):
                self._expr(expr)
            self._scoped_block(node.body, [node.target.id], NUMERIC_FOR_HIDDEN_LOCALS)
        elif isinstance(node, A.Forin):
            for expr in node.iter:
                self._expr(expr)
            self._scoped_block(node.body, [t.id for t in node.targets], GENERIC_FOR_HIDDEN_LOCALS)
        elif isinstance(node, A.While):
            self._expr(node.test)
            self._scoped_block(node.body)
        elif isinstance(node, A.Repeat):
            # until の条件式は、ループ本体のローカル変数を参照できる。
            self._push_block()
            self._block(node.body.body)
            self._expr(node.test)
            self._pop_block()
        elif isinstance(node, (A.If, A.ElseIf)):
            self._expr(node.test)
            self._scoped_block(node.body)
            if isinstance(node.orelse, (A.If, A.ElseIf)):
                self._stmt(node.orelse)
            elif isinstance(node.orelse, A.Block):
                self._scoped_block(node.orelse)
        elif isinstance(node, A.Do):
            self._scoped_block(node.body)
        elif isinstance(node, A.Return):
            for value in node.values or []:
                self._expr(value)
        elif isinstance(node, (A.Call, A.Invoke)):
            self._expr(node)
        # Goto、Label、Break、SemiColon は変数を参照しない。

    def _target(self, node: A.Node) -> None:
        if isinstance(node, A.Name):
            self._resolve(node.id, self._line, is_write=True)
        else:
            self._expr(node)

    def _expr(self, node: A.Node | None, name: str = "<anon>") -> None:
        """name は、node が無名関数のときに統計へ表示する名前である。"""
        if node is None:
            return
        self._line = getattr(node, "line", None) or self._line
        if isinstance(node, A.Name):
            self._resolve(node.id, self._line, is_write=False)
        elif isinstance(node, A.Index):
            self._expr(node.value)
            if node.notation != A.IndexNotation.DOT:
                self._expr(node.idx)
        elif isinstance(node, A.Call):
            self._expr(node.func)
            for arg in node.args:
                self._expr(arg)
        elif isinstance(node, A.Invoke):
            self._expr(node.source)
            for arg in node.args:
                self._expr(arg)
        elif isinstance(node, A.AnonymousFunction):
            self._function(name, node.line, node.args, node.body)
        elif isinstance(node, A.Table):
            for f in node.fields:
                if f.between_brackets or not isinstance(f.key, A.Name):
                    self._expr(f.key)
                    self._expr(f.value)
                else:
                    self._expr(f.value, f.key.id)
        elif isinstance(node, A.BinaryOp):
            self._expr(node.left)
            self._expr(node.right)
        elif isinstance(node, A.UnaryOp):
            self._expr(node.operand)
        # String、Number、Nil、TrueExpr、FalseExpr、Varargs は変数を参照しない。


def _pairs(targets: list[A.Node], values: list[A.Node]) -> list[tuple[A.Node | None, A.Node]]:
    """代入の右辺を左辺と対にする。右辺が多い場合、余りの右辺は名前を持たない。"""
    return [(targets[i] if i < len(targets) else None, value) for i, value in enumerate(values)]


def _name_of(node: A.Node | None) -> str:
    if isinstance(node, A.Name):
        return node.id
    if isinstance(node, A.Index) and isinstance(node.idx, A.Name):
        return f"{_name_of(node.value)}.{node.idx.id}"
    return "<anon>"
