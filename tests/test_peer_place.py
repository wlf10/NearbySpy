"""Peer protocol N3: place in the packet (Lua 5.1, real QueuePeerNew/Receive).

N2 carried identity only (8 fields). N3 adds zone id, zone name and map
coordinates. What this holds:
  - the packet has 12 fields and carries a real zone and position;
  - a Cyrillic zone name is measured in BYTES (the client caps chat at 255), and
    an oversized packet degrades in a fixed order instead of vanishing;
  - receiving accepts both N2 and N3, rejects bad zone id / out-of-range coords;
  - a peer's place fills a gap but never overwrites our own observation.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE, RACE_PRELUDE, REC_PRELUDE

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"

PRELUDE = r"""
local REAP_SECONDS, newThisSession = 600, 0
time = function() return 1000 end
local function Round4(v) if v == nil then return nil end return math.floor(v * 10000 + 0.5) / 10000 end
local function PlayerRealm() return "CAMWOW EU5 Realm 1 PvE" end
-- Словарь зон замена: /who отдаёт текст, id берём из словаря.
function ZoneIdByName(n) return ({ Elwynn = 12, Stormwind = 1519 })[n] end
function ZoneNameById(id) return ({ [12] = 'Elwynn', [1429] = 'Goldshire Inn' })[tonumber(id)] end
LOCALIZED_CLASS_NAMES_MALE = {MAGE="Маг", DRUID="Друид", WARRIOR="Воин", HUNTER="Охотник", PRIEST="Жрец", WARLOCK="Чернокнижник", PALADIN="Паладин", SHAMAN="Шаман", ROGUE="Разбойник"}
function ClassLocFromFile(f) return (LOCALIZED_CLASS_NAMES_MALE or {})[f] end
-- the receive path ignores packets we sent ourselves; make the local player
-- clearly someone else so real peer packets are not mistaken for self-echoes
UnitName = function() return "Localhero", nil end
local function P() end
LOG = {}
local function D(msg) LOG[#LOG + 1] = tostring(msg) end
local function DbgErr() end
DB = {players = {}, debug = {}, peerEnabled = true, peerAllRealms = true, game = "forever"}
function GetDB() return DB end
PEER_CHANNEL = "nearbyspydata"
GetChannelName = function() return 1, "1. nearbyspydata" end
JoinChannelByName = function() end
ChatFrame_RemoveChannel = function() end
DEFAULT_CHAT_FRAME = { AddMessage = function() end }
QUEUED = {}
SendChatMessage = function(payload) QUEUED[#QUEUED + 1] = payload end
-- невидимый транспорт: аддон-сообщение
C_ChatInfo = { SendAddonMessage = function(prefix, payload)
    QUEUED[#QUEUED + 1] = payload; return 0 end }
"""


def block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("-- shared record/upsert"):src.index("-- Race -> faction")]


class PeerPlaceTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + "\n" + CONST_PRELUDE + "\n" + RACE_PRELUDE + "\n" + REC_PRELUDE + "\n" + block() + "\n"
                         "TestQueue = QueuePeerNew\n"
                         # NB: `DrainPeerQueue = DrainPeerQueue` is a NO-OP: with a
                         # local of that name in scope the left side resolves to the
                         # local too (Lua 5.1), so the global stays nil. Export under
                         # a different name.
                         "TestDrain = DrainPeerQueue\n"
                         "TestReceive = ReceivePeerMessage\n"
                         "TestStats = peerStats\n"
                         "TestDB = DB\n")

    def queue(self, **fields):
        data = {"key": "Alice-Home", "name": "Alice", "realm": "CAMWOW EU5 Realm 1 PvE",
                "class": "MAGE", "level": 20, "race": "Human", "faction": "Alliance",
                "source": "unit"}
        data.update(fields)
        self.lua.globals()["TestQueue"](self.lua.globals()["TestDB"], self.lua.table_from(data))

    def test_packet_carries_zone_and_position(self):
        self.queue(zone="Таверна \"Гордость льва\"", zoneId=1429, x=0.52314, y=0.71129,
                   coordsFromUnit=True)
        self.lua.execute("time = function() return 1100 end")
        self.lua.globals()["TestDrain"]()
        # служебный hello (H;<версия>) уходит в свой канал (21.12.2026) —
        # здесь считаем только пакеты встреч
        sent = [str(p) for p in self.lua.globals()["QUEUED"].values()
                if not str(p).startswith("H;")]
        self.assertEqual(1, len(sent))
        parts = sent[0].split(";")
        # N7 = 13 полей: name;cls;lvl;race;fac;zoneId;x;y;time;хвост
        # zoneId — ОСНОВНОЙ ключ, имя зоны едет РАСШИРЕНИЕМ в хвосте
        # (последним, после 'z'-значений) — и теперь только ПЕРВОЙ записью зоны
        # за сессию: 19.5 байта кириллического имени в каждой записи не стоили
        # того (см. N7 в NearbySpy.lua).
        self.assertEqual(13, len(parts))
        self.assertEqual("N7", parts[0])
        # Мир — кодом из NSP_REALM_CODES (22 байта имени в каждом сообщении):
        # "CAMWOW EU5 Realm 1 PvE" — 11-я строка таблицы, base36(10) = "a".
        self.assertEqual("a", parts[2], "мир должен уйти кодом, а не именем")
        self.assertEqual(1, len(parts[4]), "класс не закодирован: %r" % parts[4])
        self.assertEqual("1429", parts[8], "zoneId — основной ключ")
        self.assertEqual("0.5231", parts[9], "x")
        self.assertEqual("0.7113", parts[10], "y")
        # Время — момент НАБЛЮДЕНИЯ (1000, когда запись попала в очередь), а не
        # отправки (1100): пакет может пролежать в очереди минуты, и получатель
        # должен видеть, когда игрока видели, а не когда канал его пропустил.
        # Формат — base36 (6 байт вместо 10), но точность до секунды сохранена,
        # иначе 1000 и 1100 склеились бы в одну минуту.
        decode = self.lua.globals()["PeerTimeValue"]
        self.assertEqual(1000, decode(parts[11]),
                         "время наблюдения — после координат, base36")
        self.assertLess(len(parts[11]), 10, "время должно ужаться")
        self.assertIn("Таверна", parts[12], "имя зоны — расширение в хвосте")

    def test_absent_race_does_not_steal_the_zone_text(self):
        # 15.11.2026: раса "?" кодировалась 'z' БЕЗ текста, и приёмник забирал
        # следующим текстом хвоста имя зоны — 384 записи в живом SV получили зону
        # в поле расы. Теперь отсутствие идёт кодом 'q' и хвост не сдвигает.
        parts = self.sent_parts(race=None, zone="Duskwood", zoneId=10)
        # N6;game;realm;name;class;level;race;faction;zoneId;x;y;time;tail
        self.assertEqual("q", parts[6], "отсутствие расы — свой код, не 'z'")
        self.assertIn("Duskwood", parts[12], "имя зоны остаётся первым в хвосте")

    def test_who_record_never_sends_the_observers_position(self):
        # A /who entry has the player's zone but no coordinates: its x/y is where
        # WE stood. Sharing that put a stranger on our own map spot, and /who rows
        # are the vast majority of the database.
        parts = self.sent_parts(source="who", zone="Elwynn", zoneId=12, x=0.42, y=0.61)
        self.assertEqual("12", parts[8])      # zoneId travels, text does not
        self.assertEqual("-", parts[9])       # no position
        self.assertEqual("-", parts[10])

    def test_chat_record_never_sends_a_position(self):
        parts = self.sent_parts(source="chat", zone="Stormwind", zoneId=1519,
                                x=0.5, y=0.5)
        self.assertEqual("-", parts[9])
        self.assertEqual("-", parts[10])

    def test_unit_record_without_unit_coordinates_sends_no_position(self):
        # the client refused UnitPosition, so x/y fell back to the observer —
        # that is not this player's position either
        parts = self.sent_parts(source="unit", zone="Elwynn", zoneId=12,
                                x=0.42, y=0.61)
        self.assertEqual("-", parts[9])
        self.assertEqual("-", parts[10])

    def test_missing_place_is_marked_not_invented(self):
        parts = self.sent_parts(**{})
        self.assertEqual("0", parts[8], "zoneId 0 = неизвестна")
        self.assertEqual("-", parts[9])
        self.assertEqual("-", parts[10])

    def sent_parts(self, **fields):
        self.queue(**fields)
        self.lua.execute("time = function() return 1100 end")
        self.lua.globals()["TestDrain"]()
        sent = [str(p) for p in self.lua.globals()["QUEUED"].values()]
        return sent[0].split(";")

    def test_packet_never_exceeds_the_chat_byte_limit(self):
        # long Cyrillic zone name: 60 chars = 120 bytes, plus a long name/realm
        zone = "З" * 60
        parts = self.sent_parts(zone=zone, zoneId=1429, x=0.5, y=0.5, coordsFromUnit=True)
        joined = ";".join(parts)
        self.assertLessEqual(len(joined.encode("utf-8")), 240)
        # the id survives: it is what the site needs to place the record
        self.assertEqual("1429", parts[8])

    def test_receive_accepts_n2_without_place(self):
        self.recv("N2;forever;CAMWOW EU5 Realm 1 PvE;Alice;MAGE;20;Human;Alliance")
        row = self.lua.globals()["TestDB"]["players"]["Alice-CAMWOW EU5 Realm 1 PvE"]
        self.assertTrue(row is not None)
        self.assertIsNone(row["zone"])
        self.assertIsNone(row["zoneId"])

    def test_receive_stores_place_from_n3(self):
        self.recv("N3;forever;CAMWOW EU5 Realm 1 PvE;Alice;MAGE;20;Human;Alliance;1429;Elwynn;0.5231;0.7113")
        row = self.lua.globals()["TestDB"]["players"]["Alice-CAMWOW EU5 Realm 1 PvE"]
        # Локализация: свой клиент по id главнее присланного текста. В харнессе
        # ZoneNameById(1429) = "Goldshire Inn", поэтому ждём его, а не "Elwynn".
        self.assertEqual("Goldshire Inn", row["zone"])
        self.assertEqual(1429, row["zoneId"])
        # Координаты из пакета (слоты 11/12) в v4 не сохраняются: это позиция
        # НАБЛЮДАТЕЛЯ, а не цели, и приёмники её не читали. Пакет по-прежнему
        # несёт x/y (валидация диапазона остаётся), но в запись они не идут.
        self.assertIsNone(row["x"])
        self.assertIsNone(row["y"])

    def recv(self, message):
        self.lua.globals()["TestReceive"](message, "Sender-Realm")

    def test_receive_rejects_out_of_range_coordinates(self):
        self.recv("N3;forever;CAMWOW EU5 Realm 1 PvE;Alice;MAGE;20;Human;Alliance;1429;Elwynn;1.5;0.2")
        stats = self.lua.globals()["TestStats"]
        self.assertEqual(1, stats["rejected"])
        self.assertIsNone(self.lua.globals()["TestDB"]["players"]["Alice-CAMWOW EU5 Realm 1 PvE"])

    def test_receive_rejects_bad_zone_id(self):
        self.recv("N3;forever;CAMWOW EU5 Realm 1 PvE;Alice;MAGE;20;Human;Alliance;abc;Elwynn;0.5;0.5")
        self.assertEqual(1, self.lua.globals()["TestStats"]["rejected"])

    def test_peer_place_does_not_overwrite_our_own_sighting(self):
        db = self.lua.globals()["TestDB"]
        db["players"]["Alice-CAMWOW EU5 Realm 1 PvE"] = self.lua.table_from({
            "name": "Alice", "realm": "CAMWOW EU5 Realm 1 PvE", "class": "MAGE", "level": 20,
            "zone": "Stormwind", "zoneId": 1519, "x": 0.4, "y": 0.6,
            "lastSeen": 900, "firstSeen": 800, "count": 2, "source": "unit",
        })
        self.recv("N3;forever;CAMWOW EU5 Realm 1 PvE;Alice;MAGE;20;Human;Alliance;1429;Elwynn;0.9;0.1")
        row = db["players"]["Alice-CAMWOW EU5 Realm 1 PvE"]
        self.assertEqual("Stormwind", row["zone"])
        self.assertEqual(1519, row["zoneId"])
        self.assertAlmostEqual(0.4, row["x"], places=4)

    def test_peer_place_fills_an_empty_field(self):
        db = self.lua.globals()["TestDB"]
        db["players"]["Alice-CAMWOW EU5 Realm 1 PvE"] = self.lua.table_from({
            "name": "Alice", "realm": "CAMWOW EU5 Realm 1 PvE", "class": "MAGE", "level": 20,
            "lastSeen": 900, "firstSeen": 800, "count": 1, "source": "chat",
        })
        self.recv("N3;forever;CAMWOW EU5 Realm 1 PvE;Alice;MAGE;20;Human;Alliance;1429;Elwynn;0.9;0.1")
        row = db["players"]["Alice-CAMWOW EU5 Realm 1 PvE"]
        # Локализация: у получателя id 1429 резолвится в своё имя ("Goldshire
        # Inn" в харнессе), и оно главнее присланного "Elwynn".
        self.assertEqual("Goldshire Inn", row["zone"])
        self.assertEqual(1429, row["zoneId"])


if __name__ == "__main__":
    unittest.main()
