#!/usr/bin/env python3
"""Full-census name search (NearbySpy_Census.lua, NSP_CENSUS) — lua5.1 harness.

The module searches the whole-server player list that ships as the separate
NearbySpyCensus data addon: fixed 38-byte records inside string blocks, sorted
by folded name, binary search. The test builds a tiny synthetic list with the
SAME encoder the generator uses (scripts/gen_players_datapack.py), loads the
module in a real Lua 5.1 runtime and drives Find().

Checks:
  - prefix search, case-insensitive (Latin and Cyrillic, upper-case query)
  - hits crossing a block boundary (perBlock=2 forces it)
  - limit, empty query, unknown name, missing data addon
  - decoded fields (realm/class/faction/level/lastSeen, source="census")
  - the list hook in NearbySpy.lua is inside TacticalRows after the cache block
  - the TOC loads NearbySpy_Census.lua before NearbySpy.lua

Run: lupavenv/bin/python3 tests/test_census_search.py
"""
import sys
from pathlib import Path

ADDON_DIR = Path(__file__).resolve().parent.parent
CENSUS_FILE = ADDON_DIR / "NearbySpy_Census.lua"
ADDON_FILE = ADDON_DIR / "NearbySpy.lua"
TOC_FILE = ADDON_DIR / "NearbySpy.toc"

from lupa.lua51 import LuaRuntime  # noqa: E402

B36 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
NAME_W = 26
WIDTH = 38
PER_BLOCK = 2


def b36(n, width):
    s = ""
    while n:
        n, r = divmod(n, 36)
        s = B36[r] + s
    return s.rjust(width, "0")


def rec(name, realm_idx, level, cls_idx, faction, seen_min):
    nm = name.encode("utf-8")
    assert len(nm) <= NAME_W, name
    nm = nm + b" " * (NAME_W - len(nm))
    fs = {"Alliance": b"A", "Horde": b"H"}.get(faction, b"N")
    return (nm + b36(realm_idx, 2).encode() + b36(level, 2).encode()
            + b36(cls_idx, 1).encode() + fs + b36(seen_min, 6).encode())


# sorted by folded name: latin first (m, w...), then Cyrillic
PLAYERS = [
    ("Meisterjäger Brak", 1, 51, 1, "Alliance", 29000000),
    ("Wolf Abi", 2, 60, 2, "Horde", 29000001),
    ("Wolf Agon", 0, 43, 3, "Alliance", 29000002),
    ("Аль Капучино", 1, 33, 4, "Horde", 29000003),
    ("Чеге Вар", 2, 26, 5, "Horde", 29000004),
    ("Чегевара Силь", 1, 12, 6, "Alliance", 29000005),
]
REALMS = ["CAMWOW EU5 Realm 1 PvE", "CAMWOW EU4 Realm 2 PvP", "CAMWOW EU5 Realm 8 PvP"]
CLASSES = ["HUNTER", "PALADIN", "WARRIOR", "DRUID", "PRIEST", "MAGE", "ROGUE"]


def build_blocks():
    recs = [rec(n, r, lv, c, f, m) for (n, r, lv, c, f, m) in PLAYERS]
    blocks = [b"".join(recs[i:i + PER_BLOCK]) for i in range(0, len(recs), PER_BLOCK)]
    return blocks


def lua_literal(b):
    return '"' + b.replace(b"\\", b"\\\\").replace(b'"', b'\\"').decode("latin-1") + '"'


def module_source(blocks):
    parts = [
        "NearbySpyDataPlayers = {",
        "  generated = 1798000000,",
        "  format = 1,",
        "  width = %d," % WIDTH,
        "  perBlock = %d," % PER_BLOCK,
        "  total = %d," % len(PLAYERS),
        "  realms = { %s }," % ", ".join('"%s"' % r for r in REALMS),
        "  classes = { %s }," % ", ".join('"%s"' % c for c in CLASSES),
        "  blocks = {",
    ]
    parts += ["    %s," % lua_literal(b) for b in blocks]
    parts += ["  },", "}"]
    return "\n".join(parts)


def main():
    fails = []

    def check(cond, msg):
        if not cond:
            fails.append(msg)

    lua = LuaRuntime(unpack_returned_tuples=True)
    src = CENSUS_FILE.read_text(encoding="utf-8")
    lua.globals()["CENSUS"] = src.encode("utf-8")
    lua.execute('local f, e = loadstring(CENSUS); assert(f, e); f() CENSUS = nil')

    # ── без данных модуль молчит ────────────────────────────────────────────
    check(lua.eval("NSP_CENSUS.Ready()") is False, "Ready() must be false without data")
    check(len(lua.eval("NSP_CENSUS.Find('wolf')")) == 0, "Find without data must be empty")

    data_src = module_source(build_blocks())
    # module_source собран из байтов через latin-1: обратно в байты — latin-1,
    # иначе кириллица уходит в Lua удвоенной (lupa: str -> UTF-8)
    lua.globals()["DATA"] = data_src.encode("latin-1")
    lua.execute('local f, e = loadstring(DATA); assert(f, e); f() DATA = nil')

    check(lua.eval("NSP_CENSUS.Ready()") is True, "Ready() must be true with data")
    check(lua.eval("NSP_CENSUS.Total()") == len(PLAYERS), "Total() must equal total")

    def find(q, limit=100):
        # lupa: перебор Lua-таблицы даёт КЛЮЧИ, значения — через .values()
        return list(lua.eval("function(q, l) return NSP_CENSUS.Find(q, l) end")(q, limit).values())

    # ── поиск: латиница, регистр, кириллица, через границу блока ─────────────
    hits = find("wolf")
    check(len(hits) == 2, "prefix 'wolf' must find 2 (got %d)" % len(hits))
    check(len(find("WOLF")) == 2, "upper-case query must fold")
    check(len(find("ЧЕГЕ")) == 2, "Cyrillic upper-case query must fold")
    check(len(find("чеге")) == 2, "Cyrillic lower-case query must find 2")
    check(len(find("Meisterj")) == 1, "umlaut name must be found by ascii prefix")
    check(len(find("wolf abi")) == 1, "full prefix picks one")
    check(len(find("zzzznope")) == 0, "unknown prefix must be empty")
    check(len(find("")) == 0, "empty query must be empty")
    check(len(find("   ")) == 0, "blank query must be empty")
    check(len(find("wolf", 1)) == 1, "limit must cap the hits")

    # lupa отдаёт Lua-строку то как UTF-8 (если она валидная), то как latin-1:
    # для сравнения с восьмёркой перекодируем, если это возможно
    def txt(s):
        if not isinstance(s, str):
            return s
        try:
            return s.encode("latin-1").decode("utf-8")
        except (UnicodeEncodeError, UnicodeDecodeError):
            return s

    # запись, найденная по имени, обязана быть с расшифрованными полями
    hit = [h for h in hits if "Abi" in txt(h["name"])][0]
    check(hit["realm"] == REALMS[1], "realm decoded: %r" % (hit["realm"],))
    check(int(hit["level"]) == 60, "level decoded: %r" % (hit["level"],))
    check(hit["class"] == CLASSES[1], "class decoded: %r" % (hit["class"],))
    check(hit["faction"] == "Horde", "faction decoded: %r" % (hit["faction"],))
    check(int(hit["lastSeen"]) == 29000001 * 60, "lastSeen decoded: %r" % (hit["lastSeen"],))
    check(hit["source"] == "census", "source must be 'census'")

    # лимит и точное имя
    byname = lua.eval("NSP_CENSUS.ByName('чегевара силь')")
    check(byname is not None and "Силь" in txt(byname["name"]), "ByName must find the exact player")
    check(lua.eval("NSP_CENSUS.ByName('no such player')") is None, "ByName must return nil")

    # ── поведение слияния (NspCensusMerge): реальный код из аддона ──────────
    addon = ADDON_FILE.read_text(encoding="utf-8")
    fold_src = addon[addon.index("function NspFoldCase(s)"):]
    fold_src = fold_src[:fold_src.index("\nfunction ")]
    merge_src = addon[addon.index("function NspCensusMerge(list, searchTxt)"):]
    merge_src = merge_src[:merge_src.index("\nend\n") + 5]
    L2 = LuaRuntime(unpack_returned_tuples=True)
    L2.globals()["SRC"] = (fold_src + "\n" + merge_src).encode("utf-8")
    L2.execute('local f, e = loadstring(SRC); assert(f, e); f()')

    res = L2.eval('''function()
        local extra = { { name = "Extra One" }, { name = "Local One" } }
        local list = { { name = "Local One" } }
        NSP_CENSUS = { Find = function(q, limit) return extra end }
        local out = NspCensusMerge(list, "loc")
        local mutated = (#list ~= 1)
        local added = #out
        local outEmpty = NspCensusMerge(list, "")
        NSP_CENSUS = nil
        local outNoData = NspCensusMerge(list, "loc")
        return mutated, added, rawequal(outEmpty, list), rawequal(outNoData, list)
    end''')()
    check(res[0] is False, "NspCensusMerge must not mutate the cached list")
    check(int(res[1]) == 2, "NspCensusMerge must append only unknown names (got %s)" % (res[1],))
    check(res[2] is True, "empty search must return the list unchanged")
    check(res[3] is True, "no census module must return the list unchanged")

    # ── статика: хук в списке окна и порядок в TOC ──────────────────────────
    addon = ADDON_FILE.read_text(encoding="utf-8")
    start = addon.index("local function TacticalRows()")
    end = addon.index("function NspCensus(game)")
    body = addon[start:end]
    check("NSP_CENSUS.Find" in addon, "NspCensusMerge must call NSP_CENSUS.Find")
    merge_body = addon[addon.index("function NspCensusMerge"):]
    merge_body = merge_body[:merge_body.index("\nend\n")]
    check("NSP_CENSUS.Find" in merge_body, "NspCensusMerge must call NSP_CENSUS.Find")
    # вызов слияния — ПОСЛЕ блока кэша и ДО расчёта #list (иначе пул строк и
    # счётчики увидят список без совпадений из полного списка)
    call = "NspCensusMerge(list, tactical.search)"
    check(call in body, "TacticalRows must call NspCensusMerge")
    check(body.index(call) > body.index("tactical.cacheMiss"),
          "census merge must come after the list cache block")
    check(body.index(call) < body.index("local total = #list"),
          "census merge must come before the row pool uses #list")
    # строки пула по-прежнему циклятся по СЛОТАМ, а не по записям: циклов
    # `for i = 1, #list do` в TacticalRows быть не должно (test_window_perf)

    toc = TOC_FILE.read_text(encoding="utf-8")
    check("NearbySpy_Census.lua" in toc, "TOC must list NearbySpy_Census.lua")
    check(toc.index("NearbySpy_Census.lua") < toc.index("NearbySpy.lua"),
          "NearbySpy_Census.lua must load before NearbySpy.lua")

    if fails:
        for f in fails:
            print("FAIL:", f)
        sys.exit(1)
    print("CENSUS SEARCH TEST OK")


if __name__ == "__main__":
    main()
