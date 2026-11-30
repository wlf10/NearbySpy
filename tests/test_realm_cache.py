"""Мир переживает гибель базы: отдельный SavedVariables.

29.11.2026 база перевалила лимит констант Lua 5.1 и файл перестал грузиться
ЦЕЛИКОМ — вместе с записями пропал и мир. Восстановить было нечем: клиентские
API с 21-22.11 отдают пусто. Поэтому мир живёт в своём файле.

Эти тесты держат три вещи:
  1) кэш читается только с настоящим именем мира;
  2) при пустой базе мир возвращается в неё (наш случай — восстановление);
  3) при живой базе мир попадает в кэш (чтобы будущая гибель его не унесла).
"""

from __future__ import annotations

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "NearbySpy.lua"
TOC = ROOT / "NearbySpy.toc"

REALM = "CAMWOW EU5 Realm 1 PvE"
MY_SID = "6855"


def block() -> str:
    """Кэш мира + настоящие NspRealmId/NspMyRealmId (они объявлены ниже по файлу).

    Без них кэш не запишет id мира, а он нужен сайту для пары «id + мир».
    """
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("-- ── Мир в ОТДЕЛЬНОМ файле")
    end = src.index("-- ── Карта «id мира -> имя мира»", start)
    cache = src[start:end]
    id_start = src.index("function NspRealmId(guid)")
    id_end = src.index("-- Имя мира из списка снимка", id_start)
    return src[id_start:id_end] + cache


class RealmCacheTests(unittest.TestCase):
    def build(self, cache=None, guid="Player-6855-00AB48A0"):
        lua = LuaRuntime(unpack_returned_tuples=True)
        g = lua.globals()
        lua.execute("""
            function time() return 1000000 end
            function UnitGUID() return %r end
            NSP_REALM_LAST = nil
        """ % guid)
        if cache is not None:
            g["NearbySpyRealmCache"] = lua.table_from(cache)
        lua.execute(block())
        return lua, g

    def test_toc_declares_the_second_file(self):
        # Без этой строки клиент не сохранит второй файл, и вся затея мертва.
        toc = TOC.read_text(encoding="utf-8")
        self.assertIn("## SavedVariables: NearbySpy, NearbySpyRealmCache", toc)

    def test_read_returns_realm(self):
        lua, g = self.build({"realm": REALM})
        self.assertEqual(REALM, str(g["NspRealmCacheRead"]()))

    def test_read_ignores_placeholders(self):
        for bad in ("", "?", None, 42):
            lua, g = self.build({"realm": bad} if bad is not None else {})
            self.assertIsNone(g["NspRealmCacheRead"](), f"кэш принял {bad!r}")

    def test_write_creates_table_and_sid(self):
        lua, g = self.build()
        self.assertTrue(g["NspRealmCacheWrite"](REALM))
        cache = g["NearbySpyRealmCache"]
        self.assertEqual(REALM, str(cache["realm"]))
        self.assertEqual(MY_SID, str(cache["sid"]))

    def test_write_rejects_placeholders(self):
        lua, g = self.build()
        for bad in ("", "?", None):
            self.assertFalse(g["NspRealmCacheWrite"](bad), f"в кэш ушло {bad!r}")

    def test_write_is_idempotent(self):
        lua, g = self.build({"realm": REALM, "sid": MY_SID})
        self.assertFalse(g["NspRealmCacheWrite"](REALM, MY_SID),
                         "то же значение не должно перезаписываться")

    # ── восстановление после гибели базы ───────────────────────────────────
    def test_cache_restores_realm_into_empty_db(self):
        # Ровно наш случай: база погибла, кэш цел.
        lua, g = self.build({"realm": REALM, "sid": MY_SID})
        db = lua.table_from({})
        self.assertEqual(REALM, str(g["NspRealmCacheSync"](db)))
        self.assertEqual(REALM, str(db["realm"]), "мир должен вернуться в базу")

    def test_db_realm_fills_the_cache(self):
        # Первый запуск новой версии: кэша нет, мир в базе есть.
        lua, g = self.build()
        db = lua.table_from({"realm": REALM})
        g["NspRealmCacheSync"](db)
        self.assertEqual(REALM, str(g["NearbySpyRealmCache"]["realm"]))

    def test_placeholder_db_realm_does_not_win(self):
        # База с "?" не должна затирать настоящий мир из кэша.
        lua, g = self.build({"realm": REALM})
        db = lua.table_from({"realm": "?"})
        self.assertEqual(REALM, str(g["NspRealmCacheSync"](db)))
        self.assertEqual(REALM, str(db["realm"]))

    def test_nothing_anywhere_gives_nil(self):
        lua, g = self.build()
        self.assertIsNone(g["NspRealmCacheSync"](lua.table_from({})))
        self.assertIsNone(g["NearbySpyRealmCache"],
                          "пустой кэш не должен создавать таблицу")


if __name__ == "__main__":
    unittest.main()
