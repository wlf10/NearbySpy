"""Обратная связь по запросу базы: пришёл ответ / никто не ответил.

Живой случай 29.11.2026: владелец ввёл `/nspy ask`, «кажется команда не
работает». По SV (`db.debug.printRing`, сессия 15:22–15:27) команда работала:
`Peer ask sent: Q1 60m`, `askSent=1`, `askIn=12`, `askLastFrom="Budmin Txv"`, и
19 записей легли в базу. А в чат после отправки не вышло НИ ОДНОЙ строки:
приход ответа печатался через `D()`, который при выключенном `debugMode` пишет
только в кольцо SavedVariables.

Требование: обе стороны видны в чате.

  1. Пришёл ответ → одна P-строка на пира, с числом строк и разбивкой
     new/updated. Не на пакет: ответ идёт пачками по 5 записей, 12 пакетов дали
     бы 12 одинаковых строк. Пакет-снапшот (G7) под тем же тегом A1 отчёт не
     «съедает».
  2. Ответа нет → предупреждение через NSP_CONST.ASK_QUIET (окно ещё открыто) и
     отдельная строка при закрытии окна. Раньше не было ни того, ни другого, а
     сама запись `askOpen` не чистилась по времени — висела до перезапуска.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE, RACE_PRELUDE

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"
REALM = "CAMWOW EU5 Realm 1 PvE"
NOW = 1794300000


def codec_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("NSP_PEER_CODES = {"):src.index("-- Peers now carry the place as well")]


def sweep_block() -> str:
    """Свип открытых запросов вместе с его комментарием-маркером."""
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("-- ── Свип открытых запросов")
    return src[start:src.index("-- PeerStartTimer() — слив очереди по таймеру")]


def receive_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("local function ReceivePeerMessage(")
    end = src.index("local function JoinPeerChannel()")
    block = src[start:end] + "\n" + src[src.index("function ReceivePeerGear(fields, sender)"):end]
    assert "peer ask: answer from" in block, "ветка приёма A1 без отчёта о приходе"
    return block


HARNESS = f"""
NOWV = {NOW}
time = function() return NOWV end
DEFERRED = {{}}
C_Timer = {{ After = function(delay, fn) DEFERRED[#DEFERRED + 1] = fn end }}
function Pump(n)
    n = n or 1
    local done = 0
    while done < n and #DEFERRED > 0 do
        local fn = table.remove(DEFERRED, 1)
        fn()
        done = done + 1
    end
    return done
end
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
function PeerEsc(s, n) return tostring(s) end
DB = {{peerEnabled = true, peerAllRealms = true, game = 'forever', players = {{}}, debug = {{}}}}
function GetDB() return DB end
QueuePeerNew = function() end
function UpsertPlayer(db, data) return true end
NSP_INSPECT = nil
-- Перехват всего, что видит игрок: именно этого не хватало в живом случае.
CHAT = {{}}
function P(msg) CHAT[#CHAT + 1] = tostring(msg) end
"""


def chat_lines(g):
    return [str(g["CHAT"][i]) for i in range(1, len(g["CHAT"]) + 1)]


class AnswerFeedbackTests(unittest.TestCase):
    """Пришёл ответ — игрок видит строку."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + RACE_PRELUDE + "\n" + codec_block() + "\n"
                         + HARNESS + "\n" + receive_block() + "\n"
                         "TestReceive = ReceivePeerMessage\n"
                         "TestDB = DB\n"
                         "TestStats = peerStats\n")
        self.g = self.lua.globals()
        self.open_request("mine")

    def open_request(self, nonce="mine", ttl=900):
        self.lua.execute(
            "TestStats.askOpen = TestStats.askOpen or {}\n"
            f"TestStats.askOpen['{nonce}'] = {{minutes = 60, at = {NOW}, expires = {NOW + ttl}}}")

    def record(self, name):
        # тело записи N7: имя;класс;уровень;раса;фракция;zoneId;x;y;время
        return ";".join([name, "a", "60", "a", "a", "12", "-", "-", "lfky"])

    def settle(self, seconds=4, pumps=3):
        """Дать пачкам стихнуть: сдвинуть время и прокрутить отложенный отчёт."""
        self.lua.execute(f"NOWV = NOWV + {seconds}")
        for _ in range(pumps):
            self.g.Pump(1)

    def answer(self, names, sender="Budmin Txv", nonce="mine"):
        inner = "N7;f;" + REALM + ";" + ",".join(self.record(n) for n in names)
        self.g["TestReceive"]("A1;" + nonce + ";" + inner, sender)

    def test_answer_is_reported_in_chat(self):
        self.answer(["First Hero", "Second Hero"])
        self.settle()
        lines = chat_lines(self.g)
        self.assertEqual(1, len(lines), "ожидалась ровно одна строка, пришло: %s" % lines)
        self.assertIn("peer ask: answer from Budmin Txv", lines[0])
        self.assertIn("2 rows", lines[0])
        self.assertIn("2 new", lines[0])

    def test_one_report_per_peer_not_per_packet(self):
        """Ответ идёт пачками: 12 пакетов не должны дать 12 строк."""
        for _ in range(3):
            self.answer(["Repeated Hero"])
        self.settle()
        lines = chat_lines(self.g)
        self.assertEqual(1, len(lines), "отчёт повторился: %s" % lines)
        # И в строке ИТОГ по пиру, а не размер первой пачки
        self.assertIn("3 rows", lines[0], "в отчёте не итог по пиру: %s" % lines)
        # Но строки в базу пришли все три: счётчик пира их копит.
        stats = self.g["TestStats"]["askOpen"]["mine"]["answers"]["Budmin Txv"]
        self.assertEqual(3, stats["rows"])

    def test_two_peers_are_reported_separately(self):
        self.answer(["First Hero"], sender="Budmin Txv")
        self.answer(["Second Hero"], sender="Baba Vooz")
        self.settle()
        lines = chat_lines(self.g)
        self.assertEqual(2, len(lines), "ожидались две строки по пира: %s" % lines)
        self.assertIn("Budmin Txv", lines[0])
        self.assertIn("Baba Vooz", lines[1])

    def test_gear_packet_does_not_use_up_the_report(self):
        """G7 под тем же тегом A1 несёт снапшот, а не строки: отчёт должен остаться."""
        self.g["TestDB"]["players"]["Gear Hero-" + REALM] = self.lua.table_from(
            {"name": "Gear Hero", "realm": REALM})
        self.g["TestReceive"](
            "A1;mine;G7;f;" + REALM + ";Gear Hero;1794300000;g;AAHngADIABkAAlgAMg", "Budmin Txv")
        self.assertEqual([], chat_lines(self.g), "снапшот выдал отчёт о строках")
        self.answer(["First Hero"])
        self.settle()
        lines = chat_lines(self.g)
        self.assertEqual(1, len(lines), "после снапшота отчёт не напечатался: %s" % lines)
        self.assertIn("1 rows", lines[0])
        stats = self.g["TestStats"]["askOpen"]["mine"]["answers"]["Budmin Txv"]
        self.assertEqual(1, stats["gear"])

    def test_answer_for_another_request_is_not_reported(self):
        """Чужой nonce по-прежнему выбрасывается молча — и без отчёта."""
        self.answer(["Stranger Hero"], nonce="someoneelse")
        self.assertEqual([], chat_lines(self.g))


class QuietWindowTests(unittest.TestCase):
    """Ответа нет — об этом надо сказать, а не молчать 15 минут."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + sweep_block() + "\n"
                         f"time = function() return {NOW} end\n"
                         "peerStats = {}\n"
                         "function PeerSync() end\n"
                         "function PeerEsc(s, n) return tostring(s) end\n"
                         "CHAT = {}\n"
                         "function P(msg) CHAT[#CHAT + 1] = tostring(msg) end\n"
                         "TestSweep = PeerAskSweep\n")
        self.g = self.lua.globals()
        self.quiet = self.g["ASK_QUIET"] if "ASK_QUIET" in self.g else None

    def quiet_seconds(self):
        """Порог берём из констант аддона, а не из числа в тесте."""
        src = (ADDON / "NearbySpy_Locale.lua").read_text(encoding="utf-8")
        line = [l for l in src.splitlines() if "ASK_QUIET" in l and "=" in l]
        self.assertTrue(line, "ASK_QUIET пропала из констант")
        return int(line[0].split("=")[1].strip().rstrip(","))

    def open_request(self, ttl=900, target=None):
        tgt = "nil" if target is None else "'" + target + "'"
        self.lua.execute(
            f"peerStats.askOpen = {{mine = {{minutes = 60, at = {NOW}, "
            f"expires = {NOW + ttl}, target = {tgt}}}}}")

    def advance(self, seconds):
        self.lua.execute(f"time = function() return {NOW + seconds} end")

    def sweep(self):
        self.g["TestSweep"]()

    def chat(self):
        return [str(self.g["CHAT"][i]) for i in range(1, len(self.g["CHAT"]) + 1)]

    def test_no_answer_is_announced_once(self):
        self.open_request()
        self.advance(self.quiet_seconds() + 1)
        self.sweep()
        lines = self.chat()
        # Одна строка и только она: по просьбе владельца (29.11.2026) вывод не
        # тащит за собой подсказок — справка живёт в /nspy help.
        self.assertEqual(1, len(lines), "лишние строки в чате: %s" % lines)
        self.assertIn("no answer yet", lines[0])
        self.assertIn("window is open", lines[0])

    def test_warning_is_not_repeated_every_tick(self):
        """Тик таймера идёт раз в 1.2 с: повтор дал бы поток одинаковых строк."""
        self.open_request()
        self.advance(self.quiet_seconds() + 1)
        for _ in range(5):
            self.sweep()
        self.assertEqual(1, len(self.chat()), "предупреждение повторилось: %s" % self.chat())

    def test_nothing_is_said_before_the_threshold(self):
        self.open_request()
        self.advance(self.quiet_seconds() - 1)
        self.sweep()
        self.assertEqual([], self.chat())

    def test_closed_window_without_answers_is_announced_and_dropped(self):
        self.open_request(ttl=60)
        self.advance(61)
        self.sweep()
        lines = self.chat()
        self.assertTrue(lines and "window closed, nobody answered" in lines[0], lines)
        self.assertEqual(1, len(lines), "лишние строки в чате: %s" % lines)
        # Главное: запись удалена, а не висит до перезапуска.
        self.assertIsNone(self.g["peerStats"]["askOpen"]["mine"])

    def test_addressed_request_names_the_target_in_the_closing_line(self):
        self.open_request(ttl=60, target="Wolff Magy")
        self.advance(61)
        self.sweep()
        self.assertIn("asked Wolff Magy", self.chat()[0])

    def test_answered_request_is_swept_without_extra_noise(self):
        """Ответ пришёл — отчёт уже был при приёме; при закрытии окна молчим."""
        self.open_request(ttl=60)
        self.lua.execute("peerStats.askOpen.mine.answers = {Budmin = {rows = 19}}")
        self.advance(61)
        self.sweep()
        self.assertEqual([], self.chat())
        self.assertIsNone(self.g["peerStats"]["askOpen"]["mine"])

    def test_quiet_notice_is_skipped_when_rows_arrived(self):
        self.open_request()
        self.lua.execute("peerStats.askOpen.mine.answers = {Budmin = {rows = 3}}")
        self.advance(self.quiet_seconds() + 1)
        self.sweep()
        self.assertEqual([], self.chat())


class ReloadSurvivalTests(unittest.TestCase):
    """`/reload` не должен терять ответ на уже отправленный запрос.

    Живой случай 29.11.2026: запрос ушёл, игрок перезагрузил клиент за свежей
    версией аддона, а пир продолжал сливать ответ (300 строк идут по 5 в пачке
    несколько минут). `peerStats` живёт только в памяти, поэтому каждый пакет
    отбивался: в SV остался `askStray=1` и строка
    «Peer answer ignored: no open requests (from Budmin Txv)». Вкладка «обмен
    новые» при этом не пополнялась — жалоба владельца «не попадает».
    """

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + RACE_PRELUDE + "\n" + codec_block() + "\n"
                         + HARNESS + "\n" + receive_block() + "\n"
                         "TestReceive = ReceivePeerMessage\n"
                         "TestDB = DB\n"
                         "TestStats = peerStats\n")
        self.g = self.lua.globals()
        # Свежий процесс/релог: таблицы в памяти нет вовсе.
        self.lua.execute("TestStats.askOpen = nil")

    def save_request(self, nonce="mine", ttl=900, rows=0):
        self.lua.execute(
            f"TestDB.peerAskOpen = TestDB.peerAskOpen or {{}}\n"
            f"TestDB.peerAskOpen['{nonce}'] = {{minutes = 60, at = {NOW}, "
            f"expires = {NOW + ttl}, rows = {rows}}}")

    def record(self, name):
        return ";".join([name, "a", "60", "a", "a", "12", "-", "-", "lfky"])

    def settle(self, seconds=4, pumps=3):
        """Дать пачкам стихнуть: сдвинуть время и прокрутить отложенный отчёт."""
        self.lua.execute(f"NOWV = NOWV + {seconds}")
        for _ in range(pumps):
            self.g.Pump(1)

    def answer(self, names, sender="Budmin Txv", nonce="mine"):
        inner = "N7;f;" + REALM + ";" + ",".join(self.record(n) for n in names)
        self.g["TestReceive"]("A1;" + nonce + ";" + inner, sender)

    def test_answer_after_reload_is_applied(self):
        self.save_request("mine")
        self.answer(["Late Hero"])
        self.settle()
        lines = chat_lines(self.g)
        self.assertEqual(1, len(lines), "ответ после релога не принят: %s" % lines)
        self.assertIn("peer ask: answer from Budmin Txv", lines[0])
        self.assertIn("1 rows", lines[0])
        # и не засчитан как «чужой»
        self.assertEqual(0, self.g["TestStats"]["askStray"] or 0)

    def test_rows_survive_in_saved_variables(self):
        """Итог строк тоже переживает релог: иначе окно закроется как «никто не ответил»."""
        self.save_request("mine")
        self.answer(["First Hero"])
        self.answer(["Second Hero"])
        saved = self.g["TestDB"]["peerAskOpen"]["mine"]
        self.assertEqual(2, saved["rows"])

    def test_expired_request_in_saved_variables_is_not_restored(self):
        self.save_request("mine", ttl=-10)   # окно уже закрыто
        self.answer(["Too Late Hero"])
        self.assertEqual([], chat_lines(self.g))
        self.assertEqual(1, self.g["TestStats"]["askStray"] or 0)

    def test_request_unknown_everywhere_is_still_stray(self):
        self.save_request("mine")
        self.answer(["Stranger Hero"], nonce="someoneelse")
        self.assertEqual([], chat_lines(self.g))
        self.assertEqual(1, self.g["TestStats"]["askStray"] or 0)

    def test_sweep_clears_expired_saved_request_with_empty_memory(self):
        """Память пуста, в SV просроченный nonce — тик обязан его вычистить."""
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(CONST_PRELUDE + "\n" + sweep_block() + "\n"
                    f"time = function() return {NOW} end\n"
                    "peerStats = {}\n"
                    "function PeerSync() end\n"
                    "function PeerEsc(s, n) return tostring(s) end\n"
                    "CHAT = {}\n"
                    "function P(msg) CHAT[#CHAT + 1] = tostring(msg) end\n"
                    "DB = {peerAskOpen = {mine = {at = 1, expires = 1}}}\n"
                    "function GetDB() return DB end\n")
        lua.globals()["PeerAskSweep"]()
        self.assertIsNone(lua.globals()["DB"]["peerAskOpen"]["mine"])
        self.assertEqual(0, len(lua.globals()["CHAT"]))

    def test_sweep_keeps_live_saved_request_with_empty_memory(self):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(CONST_PRELUDE + "\n" + sweep_block() + "\n"
                    f"time = function() return {NOW} end\n"
                    "peerStats = {}\n"
                    "function PeerSync() end\n"
                    "function PeerEsc(s, n) return tostring(s) end\n"
                    "CHAT = {}\n"
                    "function P(msg) CHAT[#CHAT + 1] = tostring(msg) end\n"
                    f"DB = {{peerAskOpen = {{mine = {{at = {NOW}, expires = {NOW + 600}}}}}}}\n"
                    "function GetDB() return DB end\n")
        lua.globals()["PeerAskSweep"]()
        self.assertIsNotNone(lua.globals()["DB"]["peerAskOpen"]["mine"])


if __name__ == "__main__":
    unittest.main()
