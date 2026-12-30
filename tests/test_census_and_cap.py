"""Счётчик из снимка сайта и потолок записей в SavedVariables (30.11.2026).

Два связанных изменения, у каждого своя причина:

1. **«ОБНАРУЖЕНО» = снимок сайта.** 29.11.2026 база перестала загружаться
   (`constant table overflow` — предел пула констант чанка Lua 5.1), и аддон
   записал поверх неё пустую: 59 375 записей в ноль, молча. Полное число игроков
   теперь берётся из вложенного аддона `NearbySpy_Data` — это датапак сайта
   (`/api/datapack.lua`) с готовыми таблицами total/levels/classes/factions.
   Своей арифметики поверх снимка нет: иначе цифры разойдутся с сайтом.

2. **`REC_CAP`.** Локально держим только свежие встречи (10 000) — этого хватает
   всем окнам (замер: 535 записей за 3 часа), а до предела констант остаётся
   запас вчетверо. Вытеснение амортизированное и НЕмолчаливое.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
LOCALE = Path(__file__).resolve().parents[1] / "NearbySpy_Locale.lua"


def cut(start: str, end: str) -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index(start):src.index(end)]


def census_block() -> str:
    return cut("function NspCensus(game)", "\nlocal function TacticalStats()")


def evict_block() -> str:
    return cut("function NspEvict(db, cap)", "\n-- shared record/upsert")


SNAPSHOT = """
NearbySpyData = {
  generated = 1795987133,
  source = "foragerstats.com",
  format = 2,
  games = {
    ["forever"] = {
      total = 162668,
      classes = { HUNTER = 22862, PALADIN = 21877, DRUID = 20587, WARRIOR = 19116,
                  MAGE = 16150, PRIEST = 16167, SHAMAN = 15586, ROGUE = 15304,
                  WARLOCK = 13376 },
      factions = { Alliance = 100532, Horde = 59480 },
      levels = { %s },
    },
  },
}
""" % ", ".join(str(1000 + i) for i in range(60))


class CensusTests(unittest.TestCase):
    """Снимок читается как есть и не подменяется локальным счётом."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE)
        self.lua.execute("function ClassDisplayName(file) return tostring(file) end")
        self.lua.execute(census_block())

    def census(self, game):
        return self.lua.globals()["NspCensus"](game)

    def test_total_comes_from_the_snapshot(self):
        self.lua.execute(SNAPSHOT)
        c = self.census("forever")
        self.assertIsNotNone(c)
        self.assertEqual(162668, int(c["total"]))
        self.assertEqual(1795987133, int(c["generated"]))

    def test_the_other_game_has_its_own_slice(self):
        """Снимок держит срезы по играм: retail не должен показывать forever."""
        self.lua.execute(SNAPSHOT)
        self.assertIsNone(self.census("retail"))

    def test_no_data_module_means_no_snapshot(self):
        """Без NearbySpy_Data окно падает на локальные агрегаты, а не на ноль."""
        self.assertIsNone(self.census("forever"))

    def test_a_zero_or_empty_slice_is_not_a_snapshot(self):
        """Ноль в total — это «данных нет», а не «игроков нет»."""
        self.lua.execute('NearbySpyData = { games = { forever = { total = 0 } } }')
        self.assertIsNone(self.census("forever"))
        self.lua.execute('NearbySpyData = { games = {} }')
        self.assertIsNone(self.census("forever"))

    def test_classes_are_sorted_by_count(self):
        self.lua.execute(SNAPSHOT)
        top = self.lua.globals()["NspCensusClasses"](self.census("forever"))
        names = [str(top[i]["file"]) for i in range(1, len(top) + 1)]
        self.assertEqual("HUNTER", names[0])
        self.assertEqual("WARLOCK", names[-1])
        self.assertEqual(9, len(names))
        # метка класса подставляется той же функцией, что и в локальном списке
        self.assertEqual("HUNTER", str(top[1]["label"]))

    def test_classes_reader_survives_a_snapshot_without_classes(self):
        self.lua.execute('NearbySpyData = { games = { forever = { total = 5 } } }')
        top = self.lua.globals()["NspCensusClasses"](self.census("forever"))
        self.assertEqual(0, len(top))

    def test_max_level_by_class_is_passed_through(self):
        """Разрез 60-го уровня по классам идёт из снимка без своей арифметики."""
        self.lua.execute("""
NearbySpyData = { games = { forever = { total = 100,
    maxLevelByClass = { PALADIN = 30, MAGE = 20, HUNTER = 50 } } } }
""")
        c = self.census("forever")
        raw = c["maxLevelByClass"]
        self.assertIsNotNone(raw, "NspCensus потерял maxLevelByClass")
        self.assertEqual(50, int(raw["HUNTER"]))

    def test_cap_classes_sorted_descending_and_zero_dropped(self):
        self.lua.execute("""
NearbySpyData = { games = { forever = { total = 100,
    maxLevelByClass = { PALADIN = 30, MAGE = 0, HUNTER = 50, ROGUE = 30 } } } }
""")
        list_ = self.lua.globals()["NspCapClasses"](self.census("forever"))
        names = [str(list_[i]["file"]) for i in range(1, len(list_) + 1)]
        counts = [int(list_[i]["count"]) for i in range(1, len(list_) + 1)]
        self.assertEqual(["HUNTER", "PALADIN", "ROGUE"], names)
        self.assertEqual([50, 30, 30], counts)
        self.assertNotIn("MAGE", names, "нулевой класс попал в столбики")

    def test_cap_classes_reader_survives_a_snapshot_without_the_slice(self):
        self.lua.execute('NearbySpyData = { games = { forever = { total = 5 } } }')
        list_ = self.lua.globals()["NspCapClasses"](self.census("forever"))
        self.assertEqual(0, len(list_))
        self.assertEqual(0, len(self.lua.globals()["NspCapClasses"](None)))

    def test_the_display_path_uses_the_snapshot(self):
        """Проводка: карточка и график обязаны брать снимок, а не st.total."""
        src = SOURCE.read_text(encoding="utf-8")
        block = src[src.index("TacticalUpdate = function()"):]
        block = block[:block.index("-- NspRequestRepaint()")]
        self.assertIn("local cen = st.census", block)
        self.assertIn("local totalKnown = cen and cen.total or st.total", block,
                      "карточка ОБНАРУЖЕНО не берёт total из снимка")
        self.assertIn("cen and cen.levels", block, "график уровней не берёт снимок")
        self.assertIn("st.censusTop or st.top", block, "классы не берут снимок")
        # карточка «на капе» справа от графика (29.12.2026): 60-й уровень
        # вынесен из гистограммы (столбцы 1..59) в отдельный блок
        self.assertIn("NspCapClasses(cen)", block,
                      "карточка капа не берёт разрез по классам из снимка")
        self.assertIn('L("CHART_CAP_LABEL")', block, "нет подписи карточки капа")
        self.assertIn('L("CHART_CAP_SHARE")', block, "нет доли в карточке капа")
        self.assertIn('L("CHART_CAP_SHARE_D")', block,
                      "нет полной формулировки доли для подсказки")
        self.assertIn("for levelNum = 1, 59 do", block,
                      "гистограмма всё ещё рисует 60-й уровень")
        self.assertNotIn("for levelNum = 1, 60 do\n            local bar = tactical.bars", block)

    def test_the_card_label_shows_the_snapshot_date(self):
        """Число от сайта — данные НА ДАТУ; дата должна быть видна."""
        src = SOURCE.read_text(encoding="utf-8")
        block = src[src.index("TacticalUpdate = function()"):]
        block = block[:block.index("-- NspRequestRepaint()")]
        self.assertIn('date("%d.%m", cen.generated)', block)


class ShippedDataTests(unittest.TestCase):
    """Тот файл данных, который уедет в релиз, обязан быть живым снимком.

    Он приходит по сети (`scripts/refresh_datapack.sh`), поэтому сломанная
    загрузка или обрезанный ответ не должны доезжать до игрока незамеченными:
    для игрока это выглядит как «счётчик показывает ноль».
    """

    @classmethod
    def setUpClass(cls):
        cls.lua = LuaRuntime(unpack_returned_tuples=True)
        cls.lua.execute(CONST_PRELUDE)
        cls.lua.execute("function ClassDisplayName(f) return tostring(f) end")
        cls.lua.execute(census_block())
        cls.path = Path(__file__).resolve().parents[1] / "NearbySpy_Data" / "NearbySpyData.lua"
        cls.src = cls.path.read_text(encoding="utf-8", errors="replace")

    def test_the_shipped_file_compiles_in_lua51(self):
        fn = self.lua.eval("function(s) local f,e = loadstring(s); return f ~= nil, tostring(e or '') end")
        ok, err = fn(self.src)
        self.assertTrue(ok, "файл данных не компилируется: %s" % err)

    def test_the_shipped_snapshot_reads_through_nspcensus(self):
        self.lua.execute(self.src)
        c = self.lua.globals()["NspCensus"]("forever")
        self.assertIsNotNone(c, "в файле данных нет среза forever")
        self.assertGreater(int(c["total"]), 1000)
        self.assertGreater(int(c["generated"]), 0)

    def test_levels_cover_all_sixty(self):
        self.lua.execute(self.src)
        c = self.lua.globals()["NspCensus"]("forever")
        levels = c["levels"]
        self.assertIsNotNone(levels, "в снимке нет таблицы уровней")
        self.assertEqual(60, len([1 for k in levels.keys()]))
        total = sum(int(levels[i]) for i in range(1, 61))
        self.assertLessEqual(total, int(c["total"]),
                             "сумма по уровням больше общего числа игроков")

    def test_factions_and_classes_do_not_exceed_the_total(self):
        self.lua.execute(self.src)
        c = self.lua.globals()["NspCensus"]("forever")
        f = c["factions"]
        self.assertLessEqual(int(f["Alliance"]) + int(f["Horde"]), int(c["total"]))
        top = self.lua.globals()["NspCensusClasses"](c)
        self.assertGreater(len(top), 0, "в снимке нет классов")
        self.assertLessEqual(sum(int(top[i]["count"]) for i in range(1, len(top) + 1)),
                             int(c["total"]))

    def test_max_level_classes_are_in_the_shipped_snapshot(self):
        """В снимке есть разрез 60-го по классам — без него карточка капа пустая."""
        self.lua.execute(self.src)
        c = self.lua.globals()["NspCensus"]("forever")
        cap = self.lua.globals()["NspCapClasses"](c)
        self.assertEqual(9, len(cap), "в снимке не все 9 классов на капе")
        total = sum(int(cap[i]["count"]) for i in range(1, len(cap) + 1))
        at60 = int(c["levels"][60])
        self.assertGreater(total, 0)
        self.assertLessEqual(total, at60,
                             "60-х по классам больше, чем 60-х всего")

    def test_the_toc_version_matches_the_snapshot_date(self):
        """Версия аддона данных — дата снимка: по ней видно, насколько он стар."""
        import time
        toc = (self.path.parent / "NearbySpy_Data.toc").read_text(encoding="utf-8")
        version = [l.split(":", 1)[1].strip() for l in toc.splitlines()
                   if l.startswith("## Version:")][0]
        self.lua.execute(self.src)
        generated = int(self.lua.globals()["NearbySpyData"]["generated"])
        self.assertEqual(time.strftime("%Y-%m-%d", time.localtime(generated)), version)


class RecCapTests(unittest.TestCase):
    """Потолок записей: старые вытесняются, свежие остаются, счётчик сходится."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE)
        self.lua.execute("""
Clock = 1000000
time = function() return Clock end
function NspEffectiveTime(p)
    local ls = tonumber(p.lastSeen) or 0
    local pa = tonumber(p.peerAt) or 0
    if pa > ls then return pa end
    return ls
end
INVALIDATED = 0
function NspRecentInvalidate() INVALIDATED = INVALIDATED + 1 end
        """)
        self.lua.execute(evict_block())
        self.evict = self.lua.globals()["NspEvict"]

    def make_db(self, n, base=1000):
        self.lua.execute("TestDB = {players = {}, gearRing = {}, debug = {}}")
        db = self.lua.globals()["TestDB"]
        for i in range(n):
            key = "P%d-Realm" % i
            db["players"][key] = self.lua.table_from(
                {"lastSeen": base + i, "peerAt": 0, "level": 10})

    def player_keys(self):
        pl = self.lua.globals()["TestDB"]["players"]
        return [str(k) for k in pl.keys()]

    def test_the_oldest_records_go_first(self):
        self.make_db(1200)
        dropped, left = self.evict(self.lua.globals()["TestDB"], 1000)
        self.assertEqual(200, int(dropped))
        self.assertEqual(1000, int(left))
        keys = self.player_keys()
        self.assertEqual(1000, len(keys))
        self.assertNotIn("P0-Realm", keys, "вытеснена не самая старая запись")
        self.assertIn("P1100-Realm", keys, "вытеснена свежая запись")

    def test_under_the_cap_nothing_moves(self):
        self.make_db(900)
        dropped, left = self.evict(self.lua.globals()["TestDB"], 1000)
        self.assertEqual(0, int(dropped))
        self.assertEqual(900, int(left))
        self.assertEqual(900, len(self.player_keys()))

    def test_age_is_taken_from_the_packet_time_too(self):
        """Запись из обмена без своей встречи не должна выглядеть древней.

        Ровно этот баг был бы у вытеснения по lastSeen: у peer-записи он нулевой,
        и она вылетала бы первой, хотя пришла только что.
        """
        self.make_db(3, base=5000)
        db = self.lua.globals()["TestDB"]
        # старая своя встреча, но свежий пакет — должна остаться
        db["players"]["Peer-Realm"] = self.lua.table_from(
            {"lastSeen": 0, "peerAt": 9000, "level": 60})
        # своя встреча в прошлом, пакета нет — самая старая
        db["players"]["Old-Realm"] = self.lua.table_from(
            {"lastSeen": 10, "peerAt": 0, "level": 5})
        self.evict(db, 3)
        keys = self.player_keys()
        self.assertIn("Peer-Realm", keys, "запись канала вытеснена как «древняя»")
        self.assertNotIn("Old-Realm", keys)

    def test_a_favourite_is_never_evicted(self):
        """Избранный игрок не вылетает по потолку, даже если он самый старый.

        08.12.2026: в «Избранном» описание было только у одной строки — записи
        остальных вытеснились вместе с прочими (в живом SV evicted = 145 175),
        и строка показывала одно имя без класса, уровня и встречи.
        """
        self.make_db(1200)
        db = self.lua.globals()["TestDB"]
        db["fav"] = self.lua.table_from({"p": self.lua.table_from({"P0-Realm": 5000})})
        dropped, left = self.evict(db, 1000)
        keys = self.player_keys()
        self.assertIn("P0-Realm", keys, "избранного вытеснило вместе со старыми")
        # избранный занял место в потолке, поэтому вытеснено столько же, но
        # следующим по возрасту — P1-Realm
        self.assertEqual(200, int(dropped))
        self.assertEqual(1000, int(left), "потолок не соблюдён с избранным в базе")
        self.assertNotIn("P1-Realm", keys, "защита избранного остановила вытеснение")

    def test_a_favourite_survives_a_realm_change(self):
        """Избранный, чей ключ устарел (реалм сменился), тоже не вытесняется."""
        self.make_db(1200)
        db = self.lua.globals()["TestDB"]
        # запись живёт под новым ключом, а в избранном остался старый
        db["players"]["P0-New Realm"] = self.lua.table_from(
            {"name": "P0", "lastSeen": 1, "peerAt": 0, "level": 60})
        db["fav"] = self.lua.table_from({"p": self.lua.table_from({"P0-Old Realm": 5000})})
        self.evict(db, 1000)
        keys = self.player_keys()
        self.assertIn("P0-New Realm", keys,
                      "избранный вылетел под новым ключом: сверка по имени не сработала")

    def test_common_records_are_still_evicted_with_favourites_present(self):
        """Защита избранных не должна останавливать вытеснение остальных."""
        self.make_db(1200)
        db = self.lua.globals()["TestDB"]
        db["fav"] = self.lua.table_from({"p": self.lua.table_from({"P1-Realm": 5000})})
        dropped, left = self.evict(db, 1000)
        keys = self.player_keys()
        self.assertIn("P1-Realm", keys)
        self.assertNotIn("P2-Realm", keys, "обычная старая запись осталась при переполнении")
        self.assertEqual(200, int(dropped))

    def test_the_window_buffer_is_rebuilt_after_eviction(self):
        """Буфер окна держит ссылки: без пересборки в списке остались бы удалённые."""
        self.make_db(1100)
        self.evict(self.lua.globals()["TestDB"], 1000)
        self.assertEqual(1, int(self.lua.globals()["INVALIDATED"]))

    def test_the_gear_ring_drops_dangling_keys(self):
        self.make_db(1100)
        db = self.lua.globals()["TestDB"]
        db["gearRing"] = self.lua.table_from(["P0-Realm", "P1050-Realm"])
        self.evict(db, 1000)
        ring = [str(k) for k in db["gearRing"].values()]
        self.assertEqual(["P1050-Realm"], ring)

    def test_the_counter_and_the_debug_tally_are_kept(self):
        self.make_db(1200)
        db = self.lua.globals()["TestDB"]
        self.evict(db, 1000)
        self.assertEqual(1000, int(db["nPlayers"]))
        self.assertEqual(200, int(db["debug"]["evicted"]))
        self.assertIsNotNone(db["debug"]["evictedAt"])

    def test_the_cap_comes_from_the_constants(self):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(CONST_PRELUDE)
        cap = int(lua.globals()["NSP_CONST"]["REC_CAP"])
        # Замер пробником sv_limit_probe.py: порог загрузки ~52 890 записей
        # (262 143 константы, 16-слотовая раскладка). 25 000 = 48 % предела.
        self.assertEqual(25000, cap)
        self.assertLess(cap, 40000, "кап обязан быть кратно ниже порога загрузки")
        self.assertGreaterEqual(cap, 20000, "ниже 20k терять смысл: история есть на сайте")


class WiringTests(unittest.TestCase):
    """Проводка потолка: запись, вход, отчёт команды, локаль."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")

    def test_a_new_record_is_inserted_only_when_there_is_room(self):
        # Границу тела берём по СЛЕДУЮЩЕЙ функции, а не по имени UpsertPlayer:
        # оно встречается в самом объявлении, и срез выходил пустым.
        block = self.src[self.src.index("local function UpsertPlayer"):]
        block = block[:block.index("function PeerChannelName()")]
        self.assertIn("NSP_CONST.REC_CAP + NSP_CONST.REC_EVICT_SLACK", block)
        self.assertLess(block.index("NspEvict"),
                        block.index("db.players[key] = NspNewPlayerRec"),
                        "вытеснение стоит ПОСЛЕ вставки — потолок не держится")

    def test_eviction_at_login_covers_an_oversized_saved_file(self):
        block = self.src[self.src.index("-- Retention on load"):]
        block = block[:block.index("elseif event == \"PLAYER_LOGIN\"")]
        self.assertIn("NspEvict", block)
        self.assertIn("db.nPlayers = n", block)

    def test_prune_keeps_the_counter_honest(self):
        block = self.src[self.src.index("function NspPrune"):]
        block = block[:block.index("local frame = CreateFrame")]
        self.assertIn("db.nPlayers = kept", block)

    def test_the_chat_says_when_records_are_dropped(self):
        """Тихая потеря записей недопустима: 29.11 база исчезла именно молча."""
        self.assertIn('L("UI_EVICT")', self.src)

    def test_every_locale_has_the_eviction_line(self):
        loc = LOCALE.read_text(encoding="utf-8")
        self.assertEqual(6, loc.count("UI_EVICT ="))

    def test_mem_command_shows_the_cap(self):
        self.assertIn("записей %d из %d", self.src)


if __name__ == "__main__":
    unittest.main()
