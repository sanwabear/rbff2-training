"""lupa（Lua 5.4）の上で mame_mock.lua を組み立て、プラグインを MAME と同じ手順で起動する。

MAME のホームディレクトリに見立てた一時ディレクトリを作り、plugins/rbff2training に Lua ソースのディレクトリを
シンボリックリンクで置く。プラグインはこのディレクトリをカレントディレクトリとして読み込む。
ROM のバイト列はメモリ上でだけ扱い、ファイルへ書き出さない。
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path

from lupa import lua54

MOCK_DIR = Path(__file__).resolve().parent
REPO_ROOT = MOCK_DIR.parents[1]
sys.path.insert(0, str(REPO_ROOT / "tools" / "check"))
from rom_image import load_p1, rom_zip_path  # noqa: E402

LUA_DIR_ENV = "RBFF2_LUA_DIR"
DEFAULT_LUA_DIR = REPO_ROOT / "rbff2training"
PLUGIN_NAME = "rbff2training"
API_VERSIONS = ("0260", "0289")
ROMNAME = "rbff2h"
FIXED_TIME = 0  # math.randomseed(os.time()) の結果を固定するための時刻
BOTH = "both"
# pairs の列挙順。None は Lua 本来の順（実行ごとに変わる）である。
SORTED, REVERSED = "sorted", "reversed"
PAIRS_ORDERS = (SORTED, REVERSED, None)


def load_api(versions: tuple[str, ...] = API_VERSIONS) -> dict[str, dict[str, str]]:
    """各版のカタログを読み、型ごとに メンバ → "both" または そのメンバを持つ版 の表を作る。"""
    catalogs = {v: json.loads((MOCK_DIR / f"api_{v}.json").read_text(encoding="utf-8"))["types"] for v in versions}

    def members(types: dict, name: str) -> set[str]:
        entry = types.get(name)
        if entry is None:
            return set()
        return set(entry["members"]).union(*(members(types, base) for base in entry["bases"]))

    api: dict[str, dict[str, str]] = {}
    for name in set().union(*catalogs.values()):
        per_version = {v: members(types, name) for v, types in catalogs.items()}
        api[name] = {member: BOTH if all(member in m for m in per_version.values())
                     else ",".join(v for v, m in per_version.items() if member in m)
                     for member in set().union(*per_version.values())}
    return api


class MockMame:
    """プラグインを読み込んだ Lua の実行環境。with 文で使い、終わったらカレントディレクトリを戻す。"""

    def __init__(self, lua_dir: Path | None = None, rom: bytes | None = None, homepath: str = ".",
                 pairs_order: str | None = SORTED, strict: bool = False,
                 trace_draw: bool = False):
        self.lua_dir = Path(lua_dir or os.environ.get(LUA_DIR_ENV, DEFAULT_LUA_DIR)).resolve()
        if rom is None:
            image = load_p1(rom_zip_path(REPO_ROOT))
            if image is None:
                raise FileNotFoundError(f"ROM がない: {rom_zip_path(REPO_ROOT)}")
            rom = image.program
        self._rom = rom
        self._homepath = homepath
        if pairs_order not in PAIRS_ORDERS:
            raise ValueError(f"pairs_order は {PAIRS_ORDERS} のどれか: {pairs_order}")
        self._pairs_order = pairs_order
        self._strict = strict
        self._trace_draw = trace_draw
        self._home = tempfile.TemporaryDirectory(prefix="mame_mock_")
        self.home = self._home.name
        self._cwd = os.getcwd()
        self.lua = lua54.LuaRuntime()
        self.ctl = None

    def __enter__(self) -> "MockMame":
        home = Path(self._home.name)
        (home / "plugins").mkdir()
        (home / "plugins" / PLUGIN_NAME).symlink_to(self.lua_dir, target_is_directory=True)
        os.chdir(home)
        self._setup(home)
        return self

    def __exit__(self, *exc) -> None:
        os.chdir(self._cwd)
        self._home.cleanup()

    def _setup(self, home: Path) -> None:
        lua = self.lua
        lua.execute(f"package.path = {json.dumps(str(MOCK_DIR) + '/?.lua')} .. ';' .. "
                    f"{json.dumps(str(home / 'plugins') + '/?.lua;' + str(home / 'plugins') + '/?/init.lua')}")
        api = lua.table_from(load_api(), recursive=True)
        opts = lua.table_from({"api": api, "rom": self._rom, "romname": ROMNAME, "homepath": self._homepath,
                               "strict": self._strict, "trace_draw": self._trace_draw})
        self.ctl = lua.eval("function(opts) return require('mame_mock').new(opts) end")(opts)
        lua.globals().emu = self.ctl.emu
        lua.globals().manager = self.ctl.manager
        self._install_libraries(home)
        if self._pairs_order is not None:
            lua.eval("(require('deterministic'))")(self._pairs_order == REVERSED)

    def _install_libraries(self, home: Path) -> None:
        """MAME が同梱する lfs と data/button_char、固定の os.time、メニューの状態を読む口を用意する。"""
        lua = self.lua

        def listdir(path):
            return lua.table_from([".", ".."] + sorted(os.listdir(path)))

        def mode(path):
            p = Path(path)
            return "directory" if p.is_dir() else "file" if p.is_file() else None

        def chdir(path):
            return Path(path).is_dir()

        lua.eval("""function(home, listdir, mode, chdir, fixed_time, ctl)
			package.preload["lfs"] = function()
				return {
					currentdir = function() return home end,
					dir = function(path)
						local names, i = listdir(path), 0
						return function() i = i + 1 return names[i] end
					end,
					attributes = function(path)
						local m = mode(path)
						return m and { mode = m } or nil
					end,
					chdir = function(path) return chdir(path) end,
					mkdir = function(path) table.insert(ctl.mkdirs, path) return true end,
				}
			end
			package.preload["data/button_char"] = function() return function(s) return s end end
			-- 場面の手順がメニューの状態を読めるように、menu.lua の new() が作ったメニューを ctl.menu に残す
			package.preload["rbff2training/menu"] = function(name)
				local loader, path = package.searchers[2](name)
				if type(loader) ~= "function" then error(loader) end
				local M = loader(name, path)
				local new = M.new
				M.new = function(...)
					ctl.menu = new(...)
					return ctl.menu
				end
				return M
			end
			-- 開いているサブメニューの選べる行の数。メインメニューのままなら 0 を返す
			ctl.submenu_rows = function()
				local menu = ctl.menu
				if menu == nil or menu.current == menu.main then return 0 end
				local rows = 0
				for _, row in ipairs(menu.current.list) do
					if not row.title then rows = rows + 1 end
				end
				return rows
			end
			local time = os.time
			os.time = function(t) if t == nil then return fixed_time end return time(t) end
			print = function(...)
				local parts = table.pack(...)
				for i = 1, parts.n do parts[i] = tostring(parts[i]) end
				table.insert(ctl.logs, { "print", ctl.console_text(table.concat(parts, "\\t")) })
			end
		end""")(str(home), listdir, mode, chdir, FIXED_TIME, self.ctl)

    def boot(self):
        """MAME と同じく、プラグインの startplugin を呼んでから、マシンのリセット通知を送る。"""
        plugin = self.lua.eval(f'(require("{PLUGIN_NAME}"))')
        plugin.startplugin()
        self.ctl.reset()
        return plugin

    def step(self, frames: int = 1, on_cpu=None) -> None:
        for _ in range(frames):
            self.ctl.step(on_cpu)
