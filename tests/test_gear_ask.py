"""Точечный запрос вещей (Q2): ответ на общий запрос вещей почти не несёт.

Живой факт: ответ на askall уходит записями (ASK_ROWS = 600), а снимков
экипировки в нём не больше ASK_GEAR = 5 — и только по тем игрокам, которых
отвечающий осмотрел сам. Отсюда «данные по askall приходят без вещей»: это
потолок формата, а не потеря. Для вещей конкретного игрока есть адресный
запрос Q2.

Тесты поведенческие: срез приёмника исполняется в Lua 5.1 с заглушками.
"""
import re
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = (ADDON / "NearbySpy.lua").read_text(encoding="utf-8")


def func(name: str) -> str:
    """Срез функции по имени (до строки `end` на нулевом отступе)."""
    m = re.search(r"\nfunction %s\(" % re.escape(name), SOURCE)
    if not m:
        raise AssertionError("нет функции %s" % name)
    start = m.start() + 1
    end = re.search(r"\nend\n", SOURCE[start:])
    return SOURCE[start:start + end.end()]


class AskCarriesAlmostNoGear(unittest.TestCase):
    def test_answer_gear_cap_is_small_and_documented(self):
        locale = (ADDON / "NearbySpy_Locale.lua").read_text(encoding="utf-8")
        rows = re.search(r"ASK_ROWS = (\d+)", locale)
        gear = re.search(r"ASK_GEAR = (\d+)", locale)
        self.assertIsNotNone(rows, "нет ASK_ROWS")
        self.assertIsNotNone(gear, "нет ASK_GEAR")
        self.assertGreater(int(rows.group(1)), int(gear.group(1)) * 10,
                           "снимков в ответе должно быть на порядок меньше записей")


class GearAskReceiver(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
QUEUED = {}
function PeerQueueGear(key, snap, opts)
    QUEUED[#QUEUED + 1] = { key = key, snap = snap, force = opts and opts.force or false }
end
PEER_PAYLOAD_MAX = 255
function PeerEsc(v) return tostring(v) end
function PeerDecode(kind, v) return v end
function PeerSync() end
function D() end
db = { peerEnabled = true, peerGearOff = false, game = "forever",
       players = {
         ["Волк-CAMWOW EU5 Realm 1 PvE"] = {
            name = "Волк", realm = "CAMWOW EU5 Realm 1 PvE", lastSeen = 100,
            gear = { ids = "1:100,2:200", at = 90 },
         },
         ["Чужой-CAMWOW EU5 Realm 1 PvE"] = {
            name = "Чужой", realm = "CAMWOW EU5 Realm 1 PvE", lastSeen = 100,
            gear = { ids = "1:100", at = 90, from = "Пир" },
         },
         ["Пустой-CAMWOW EU5 Realm 1 PvE"] = {
            name = "Пустой", realm = "CAMWOW EU5 Realm 1 PvE", lastSeen = 100,
         },
       } }
peerStats = {}
function GetDB() return db end
""")
        self.lua.execute(func("ReceivePeerGearAsk"))

    def ask(self, name, realm="CAMWOW EU5 Realm 1 PvE"):
        return self.lua.execute(
            'return ReceivePeerGearAsk({ "Q2", "abc", "f", "CAMWOW EU5 Realm 1 PvE", "%s" }, "Пир")' % name)

    def test_own_snapshot_is_sent_forcefully(self):
        ok = self.ask("Волк")
        self.assertTrue(ok, "свой снимок не отправлен")
        queued = self.lua.globals().QUEUED
        self.assertEqual(1, len(queued))
        self.assertEqual("Волк-CAMWOW EU5 Realm 1 PvE", str(queued[1]["key"]))
        self.assertTrue(bool(queued[1]["force"]), "ответ на просьбу обязан идти force")

    def test_peer_sourced_snapshot_is_not_relayed(self):
        ok = self.ask("Чужой")
        self.assertFalse(ok, "снимок, пришедший с канала, пересылать нельзя")
        self.assertEqual(0, len(self.lua.globals().QUEUED))

    def test_missing_snapshot_is_a_miss(self):
        ok = self.ask("Пустой")
        self.assertFalse(ok)
        self.assertEqual(0, len(self.lua.globals().QUEUED))
        self.assertGreaterEqual(int(self.lua.globals().peerStats["gearAskMiss"] or 0), 1)


class GearAskPacket(unittest.TestCase):
    def test_request_is_short_and_dispatch_is_wired(self):
        src = func("PeerRequestGear")
        self.assertIn('{ "Q2", nonce, game', src.replace("{ \"Q2\", nonce, game", "{ \"Q2\", nonce, game"),
                      "пакет Q2 не собирается")
        self.assertIn("PEER_PAYLOAD_MAX", src, "нет проверки длины пакета")
        self.assertIn("GEAR_ASK_GAP", src, "нет паузы между просьбами")
        # диспетчер обязан узнавать Q2 до ветки пачки: у пачки своя проверка
        # числа полей, и одиночный Q2 (5 полей) она отвергла бы как мусор
        i_q2 = SOURCE.index('fields[1] == "Q2"')
        i_batch = SOURCE.index("-- Признак пачки — разделитель PEER_BATCH_SEP")
        self.assertLess(i_q2, i_batch, "Q2 разбирается после ветки пачки")

    def test_card_does_not_promise_gear_that_may_not_exist(self):
        """Кнопки в карточке быть не должно (владелец, 13.12.2026).

        Снимок есть только у тех, кого кто-то осматривал. Кнопка «Запросить
        вещи» обещала бы данные, которых в канале может просто не быть.
        В карточке остаётся честная строка-объяснение, а запрос — только
        явной командой.
        """
        card = (ADDON / "NearbySpy_Card.lua").read_text(encoding="utf-8")
        self.assertNotIn("line.gearAsk", card, "кнопка запроса вещей вернулась в карточку")
        self.assertNotIn("PeerRequestGear", card, "карточка снова зовёт запрос вещей")
        self.assertIn("CARD_GEAR_NONE_PEER", card,
                      "объяснение «никто не осматривал» должно остаться")
        self.assertIn('msg == "gearask"', SOURCE,
                      "явная команда /nspy gearask должна остаться")


if __name__ == "__main__":
    unittest.main()
