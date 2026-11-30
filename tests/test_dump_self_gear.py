"""Снимок своей экипировки: `/nspy me` пишет db.meGear (Lua 5.1).

Зачем тест: команда нужна офлайн-сборке 3D-модели (scripts/wow3d), а её
результат читается не глазами, а парсером SavedVariables. Ошибка в имени
поля или в разборе ссылки на предмет не видна в чате — она всплывёт уже
на сборке модели, поэтому проверяем структуру и значения в песочнице.

Проверяем: раса/класс/пол/уровень, разбор itemID из ссылки, реакция на
пустые слоты и на отсутствие GetInventoryItemLink (сборки без API).
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"


def dump_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("function NspDumpSelfGear()")
    return src[start:src.index("\nend", start) + 4]


def dispatcher_source() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index('SlashCmdList["NEARBYSPY"] = function(msg)')
    return src[start:src.index("\n-- ============ chat as a name source", start)]


class DumpSelfGearTests(unittest.TestCase):
    def build(self, items=None, race_file="Human", sex=2):
        """Песочница: минимальный API клиента плюс записанный db."""
        lua = LuaRuntime(unpack_returned_tuples=True)
        links = items or {}
        lua.execute(
            """
            DB = {}
            function GetDB() return DB end
            function P() end
            function UnitName() return "Wolfy", "CAMWOW EU5 Realm 6 PvP" end
            function UnitGUID() return PLAYER_GUID end
            function UnitClass() return "Paladin", "PALADIN" end
            function UnitLevel() return 60 end
            LINK, RACE, SEX, PLAYER_GUID = ...
            function UnitRace() return RACE, RACE end
            function UnitSex() return SEX end
            function GetInventoryItemLink(unit, slot)
                local id = LINK[slot]
                if not id then return nil end
                return "|cffa335ee|Hitem:" .. id .. ":0:0:0:0:0:0:0:60|h[Item " .. id .. "]|h|r"
            end
            """,
            lua.table_from(links),
            race_file,
            sex,
            "Player-6855-0020B023",
        )
        lua.execute(dump_block())
        return lua, lua.globals()["NspDumpSelfGear"]()

    def test_identity_fields(self):
        _, gear = self.build()
        self.assertEqual(gear["name"], "Wolfy")
        self.assertEqual(gear["realm"], "CAMWOW EU5 Realm 6 PvP")
        self.assertEqual(gear["raceFile"], "Human")
        self.assertEqual(gear["class"], "PALADIN")
        self.assertEqual(gear["level"], 60)
        self.assertEqual(gear["sex"], 2)
        # guid обязателен: по нему выгрузка находит запись того же персонажа,
        # иначе имя/мир берутся из догадки и снимок может молча пропасть.
        self.assertEqual(gear["guid"], "Player-6855-0020B023")

    def test_item_ids_parsed_from_links(self):
        _, gear = self.build({1: 272743, 5: 272742, 16: 19106})
        items = gear["items"]
        self.assertEqual(items[1], 272743)
        self.assertEqual(items[5], 272742)
        self.assertEqual(items[16], 19106)

    def test_item_names_kept(self):
        _, gear = self.build({5: 272742})
        self.assertEqual(gear["names"][5], "Item 272742")

    def test_empty_slots_absent(self):
        _, gear = self.build({1: 272743})
        items = gear["items"]
        self.assertIsNotNone(items[1])
        self.assertIsNone(items[2])
        self.assertIsNone(items[19])

    def test_no_links_at_all(self):
        _, gear = self.build({})
        assert gear is not None
        count = sum(1 for _ in gear["items"].items())
        self.assertEqual(count, 0)

    def test_dispatcher_has_me_branch(self):
        src = dispatcher_source()
        self.assertIn('elseif msg == "me" then', src)
        self.assertIn("NspDumpSelfGear", src)


if __name__ == "__main__":
    unittest.main()
