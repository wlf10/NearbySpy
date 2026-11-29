"""`/nspy ask` → полученное видно во вкладке «обмен новые».

Жалоба владельца (29.11.2026): «надо чтобы /nspy ask который я вызываю показывал
полученные новые данные в обмен вкладке». Причина: вкладка требовала `peerNew`,
а он ставится ТОЛЬКО новой для нас записи. Ответ по игроку, которого мы уже
видели сами (или знали из /who и чата), обновлял запись молча — строки в базе
прибавлялись, а вкладка оставалась пустой.

Решение: третий бит маски `peerFlags` (`askNew`) — «пришла ответом на наш
запрос». Он не требует нового слота, поэтому схема остаётся 16-слотовой и
приёмникам миграция не нужна.

Проверки:
  1. маска peerFlags держит три бита независимо (регрессия: прежняя запись
     peerForeign арифметикой `m % 2 + bit*2` затирала всё выше второго бита);
  2. `fromAnswer` доходит до данных записи как `askNew`;
  3. фильтр вкладки пускает записи с `askNew`, а записи вне сессии — нет.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE, RACE_PRELUDE

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"
LOCALE = ADDON / "NearbySpy_Locale.lua"
REALM = "CAMWOW EU5 Realm 1 PvE"
NOW = 1794300000


def codec_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("NSP_PEER_CODES = {"):src.index("-- Peers now carry the place as well")]


def receive_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("local function ReceivePeerMessage(")
    end = src.index("local function JoinPeerChannel()")
    return src[start:end] + "\n" + src[src.index("function ReceivePeerGear(fields, sender)"):end]


def visible_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("local function TacticalVisible(p, now, filt)")
    return src[start:src.index("\nend", src.index("return true", start)) + 4]


class MaskBitsTests(unittest.TestCase):
    """Три бита peerFlags живут независимо."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(LOCALE.read_text(encoding="utf-8") + "\n"
                         "function GetDB() return {peerAllRealms = true} end\n")
        self.g = self.lua.globals()

    def blank(self):
        return self.g["NSP_REC"]["Blank"]()

    def test_ask_new_is_stored_and_read_back(self):
        rec = self.blank()
        rec["askNew"] = True
        self.assertTrue(rec["askNew"])
        self.assertIsNone(rec["peerNew"])
        self.assertIsNone(rec["peerForeign"])

    def test_bits_do_not_overwrite_each_other(self):
        rec = self.blank()
        rec["peerNew"] = True
        rec["peerForeign"] = True
        rec["askNew"] = True
        self.assertTrue(rec["peerNew"])
        self.assertTrue(rec["peerForeign"])
        self.assertTrue(rec["askNew"])
        # и снятие одного не трогает соседей
        rec["peerForeign"] = None
        self.assertTrue(rec["peerNew"])
        self.assertIsNone(rec["peerForeign"])
        self.assertTrue(rec["askNew"])

    def test_repeated_writes_are_idempotent(self):
        rec = self.blank()
        for _ in range(3):
            rec["askNew"] = True
        self.assertEqual(4, self.g["NSP_REC"]["peerFlags"] and rec[self.g["NSP_REC"]["peerFlags"]])

    def test_unknown_slot_count_unchanged(self):
        """Новый признак не добавляет слот: схема остаётся 16-слотовой."""
        self.assertEqual(16, self.g["NSP_REC"]["SLOTS"])


class FlagReachesTheRecordTests(unittest.TestCase):
    """Ответ на наш запрос помечает данные как askNew."""

    HARNESS = f"""
time = function() return {NOW} end
UnitName = function() return 'Me', nil end
function PlayerRealm() return '{REALM}' end
function PeerChannelName() return 'nearbyspyh' end
PEER_BATCH_SEP = ','
PEER_TAIL_SEP = '~'
function ZoneNameById(id) return nil end
function PeerCoord(v) return string.format('%.4f', v) end
function ClassLocFromFile() return nil end
PEER_BATCH_MAX, PEER_CLOCK_SKEW = 5, 3600
peerStats = {{seen = 0, valid = 0, received = 0, merged = 0, rejected = 0,
             foreign = 0, selfEcho = 0, inStart = 0, inCount = 0, rejectLogged = {{}}}}
function PeerSync() end
local function D() end
function P(msg) end
function PeerEsc(s, n) return tostring(s) end
DB = {{peerEnabled = true, peerAllRealms = true, game = 'forever', players = {{}}, debug = {{}}}}
function GetDB() return DB end
QueuePeerNew = function() end
NSP_INSPECT = nil
NSP_JOURNAL = nil
SEEN_DATA = {{}}
function UpsertPlayer(db, data)
    SEEN_DATA[#SEEN_DATA + 1] = data
    return true
end
"""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + RACE_PRELUDE + "\n" + codec_block() + "\n"
                         + self.HARNESS + "\n" + receive_block() + "\n"
                         "TestReceive = ReceivePeerMessage\n"
                         # Ответ принимается только по открытому запросу: без него
                         # пакет отбивается как чужой и до данных не доходит.
                         "peerStats.askOpen = {mine = {minutes = 60, at = " + str(NOW)
                         + ", expires = " + str(NOW + 900) + "}}\n")
        self.g = self.lua.globals()

    def record(self, name="Known Hero"):
        return ";".join([name, "a", "60", "a", "a", "12", "-", "-", "lfky"])

    def answer(self, name="Known Hero"):
        inner = "N7;f;" + REALM + ";" + self.record(name)
        self.g["TestReceive"]("A1;mine;" + inner, "Budmin Txv")

    def test_answer_marks_the_data(self):
        self.answer()
        data = self.g["SEEN_DATA"][1]
        self.assertTrue(data["askNew"], "ответ на запрос не помечен askNew")
        self.assertEqual("peer", data["source"])

    def test_plain_packet_is_not_marked(self):
        """Обычная встреча из канала — не ответ, вкладку она не наполняет."""
        self.g["TestReceive"]("N7;f;" + REALM + ";" + self.record(), "Budmin Txv")
        data = self.g["SEEN_DATA"][1]
        self.assertIsNone(data["askNew"])


class TabFilterTests(unittest.TestCase):
    """Фильтр «обмен новые» учитывает askNew."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        # TacticalVisible — локальная функция чанка, поэтому прелюд, заглушки и
        # срез выполняются ОДНИМ чанком, а наружу отдаётся ссылка.
        self.lua.execute(LOCALE.read_text(encoding="utf-8") + "\n"
                         f"PEER_ALL = true\n"
                         "function GetDB() return {peerAllRealms = PEER_ALL} end\n"
                         f"tactical = {{filter = 'peern', started = {NOW - 100}}}\n"
                         "TACTICAL_FRESH = 300\n"
                         + visible_block() + "\n"
                         "TestVisible = TacticalVisible\n")
        self.g = self.lua.globals()

    def row(self, ask_new=False, peer_new=False, peer_at=None):
        rec = self.g["NSP_REC"]["Blank"]()
        rec["name"] = "Hero"
        rec["peerAt"] = NOW if peer_at is None else peer_at
        if ask_new:
            rec["askNew"] = True
        if peer_new:
            rec["peerNew"] = True
        return rec

    def visible(self, rec, filt="peern"):
        return self.g["TestVisible"](rec, NOW, filt)

    def test_answered_row_is_shown(self):
        """Ответ по УЖЕ известному игроку (peerNew нет) всё равно виден."""
        self.assertTrue(self.visible(self.row(ask_new=True)))

    def test_first_time_channel_row_is_shown(self):
        self.assertTrue(self.visible(self.row(peer_new=True)))

    def test_row_without_flags_is_not_shown(self):
        self.assertFalse(self.visible(self.row()))

    def test_old_answered_row_is_not_shown(self):
        """Пометка из прошлой сессии вкладку не засоряет."""
        self.assertFalse(self.visible(self.row(ask_new=True, peer_at=NOW - 500)))

    def test_foreign_rows_still_hidden_when_setting_is_off(self):
        rec = self.row(ask_new=True)
        rec["peerForeign"] = True
        self.lua.execute("PEER_ALL = false")
        self.assertFalse(self.visible(rec))


if __name__ == "__main__":
    unittest.main()
