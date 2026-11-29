"""Два лимита приёма, справедливый слот и обход пиров (/nspy askall).

Три изменения 29.11.2026, каждое закрывает свою тихую потерю данных:

1. **Два лимита приёма.** Ответ на /nspy ask встаёт залпом до 120 сообщений.
   Пока лимит был ОДИН на 120 в минуту, залп делил его с живым обменом в
   столице (30–50/мин), и живые пакеты отбивались «rate limit» — то есть
   данные терялись, а виноватым выглядел канал.

2. **Справедливый слот.** Пока голова очереди — строка ответа, она занимает
   единственный слот слива: 600 строк = 120 сообщений ≈ 2.4 минуты, и всё это
   время живые встречи стоят. Каждый N-й слот отдаётся рядовой записи.

3. **`/nspy askall`.** Обход пиров по очереди: список берётся из канала
   (db.debug.peerSenders), следующий запрос — только когда очередь разгружена
   и прошёл шаг.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"


def cut(start_marker: str, end_marker: str) -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index(start_marker):src.index(end_marker)]


def rate_block() -> str:
    """Кусок ReceivePeerMessage с проверкой частоты (до разбора полей)."""
    return cut("    local nowT = time()\n    -- ── Два лимита вместо одного",
               "    local fields = {}")


def fair_block() -> str:
    """Кусок слива со справедливым слотом, без отправки."""
    return cut("    do\n        local head0 = peerQueue[1]",
               "    local head = peerQueue[1]\n")


def askall_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return cut("function PeerAskAllStep(db)", "\n-- PeerAnswerDue(db)")


class ReceiveRateLimitTests(unittest.TestCase):
    """Лимиты приёма: ответы и живые пакеты не отбирают друг у друга место."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE)
        self.lua.execute("""
Clock = 5000
time = function() return Clock end
peerStats = {
    inStart = 0, inCount = 0, inAnsStart = 0, inAnsCount = 0,
    inOrdStart = 0, inOrdCount = 0,
}
REJECTS = {}
function Reject(reason) REJECTS[#REJECTS + 1] = reason; return reason end
        """)
        self.lua.execute("function NspRate(message)\n" + rate_block()
                         + "\nreturn nil\nend\n")

    def rate(self, message):
        return self.lua.globals()["NspRate"](message)


class AnswerBurstDoesNotEatTheOrdinaryLimitTests(ReceiveRateLimitTests):
    def test_an_answer_burst_keeps_live_packets_alive(self):
        """120 сообщений ответа — и живой пакет всё ещё принимается.

        До правки общий счётчик на 120 выбирался залпом ответа целиком, и
        следующий живой пакет отбивался «rate limit».
        """
        for _ in range(100):
            self.assertIsNone(self.rate("A1;nonce;N7;f;Home;rec"))
        # Живой обмен в столице: 40 пакетов в ту же минуту.
        for _ in range(40):
            self.assertIsNone(self.rate("N7;f;Home;rec"))

    def test_ordinary_packets_still_have_a_ceiling(self):
        cap = int(self.lua.globals()["NSP_CONST"]["PEER_IN_MAX"])
        for _ in range(cap):
            self.assertIsNone(self.rate("N7;f;Home;rec"))
        self.assertEqual("rate limit", self.rate("N7;f;Home;rec"))

    def test_answers_have_their_own_ceiling(self):
        cap = int(self.lua.globals()["NSP_CONST"]["PEER_IN_ANSWER_MAX"])
        for _ in range(cap):
            self.assertIsNone(self.rate("A1;n;N7;f;Home;rec"))
        self.assertEqual("rate limit", self.rate("A1;n;N7;f;Home;rec"))

    def test_the_total_guard_survives_a_flood_split_between_both(self):
        """Предохранитель на всё вместе — реальный потолок, а не декларация.

        Он считается по СУММЕ двух корзин и должен быть НИЖЕ суммы потолков:
        иначе флуд можно прокачать, просто чередуя типы пакетов, и общий
        счётчик не сработает никогда.
        """
        const = self.lua.globals()["NSP_CONST"]
        ordinary = int(const["PEER_IN_MAX"])
        answers = int(const["PEER_IN_ANSWER_MAX"])
        total = int(const["PEER_IN_TOTAL_MAX"])
        self.assertLess(total, ordinary + answers,
                        "предохранитель выше суммы корзин — он декоративный")
        self.assertGreater(total, answers,
                            "предохранитель ниже одной корзины ответов — срежет живой ответ")

    def test_a_mixed_flood_hits_the_total_guard(self):
        """Проверка самого механизма: корзины подняты, потолок остаётся общий."""
        self.lua.execute("NSP_CONST.PEER_IN_MAX = 1000\nNSP_CONST.PEER_IN_ANSWER_MAX = 1000")
        total = int(self.lua.globals()["NSP_CONST"]["PEER_IN_TOTAL_MAX"])
        blocked_at = None
        for i in range(total + 40):
            msg = "A1;n;N7;f;Home;rec" if i % 2 == 0 else "N7;f;Home;rec"
            if self.rate(msg) == "rate limit":
                blocked_at = i
                break
        self.assertEqual(total, blocked_at,
                         "смешанный флуд не упёрся в общий потолок")


class FairSlotTests(unittest.TestCase):
    """Слот слива уступается живой записи, ответ при этом не теряется."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE)
        self.lua.execute("""
peerQueue = {}
peerStats = {ansStreak = 0}
NOTES = {}
function D(msg) NOTES[#NOTES + 1] = tostring(msg) end
function PeerEsc(s, n) return tostring(s):sub(1, n or 40) end
function PeerItemLabel(it) return it.name or it.key or "?" end
local function NspFair() end
        """)
        self.lua.execute("""
NSP_CONST.PEER_ANS_STREAK = %d
        """ % int(self.lua.globals()["NSP_CONST"]["PEER_ANS_STREAK"]))
        body = fair_block().replace("NspRequestRepaint", "NspRequestRepaint")
        self.lua.execute("function NspFair()\n" + body + "\nend")

    def rebuild(self, items):
        self.lua.execute("peerQueue = {}")
        q = self.lua.globals()["peerQueue"]
        for i, (name, ans) in enumerate(items):
            q[i + 1] = self.lua.table_from({"name": name, "ans": ans, "key": name})

    def names(self):
        q = self.lua.globals()["peerQueue"]
        out, i = [], 1
        while q[i] is not None:
            out.append(str(q[i]["name"]))
            i += 1
        return out

    def test_a_live_row_jumps_ahead_after_the_streak(self):
        streak = int(self.lua.globals()["NSP_CONST"]["PEER_ANS_STREAK"])
        # Ответ в голове, рядовая запись — последняя в очереди.
        self.rebuild([("ans1", "n1")] + [("ans%d" % i, "n1") for i in range(2, streak + 2)]
                     + [("live", None)])
        self.lua.globals()["peerStats"]["ansStreak"] = streak
        self.lua.globals()["NspFair"]()
        self.assertEqual("live", self.names()[0],
                         "живая запись не получила слот, ответ продолжает блокировать")

    def test_nothing_moves_before_the_streak(self):
        streak = int(self.lua.globals()["NSP_CONST"]["PEER_ANS_STREAK"])
        self.rebuild([("ans1", "n1"), ("live", None)])
        self.lua.globals()["peerStats"]["ansStreak"] = streak - 1
        self.lua.globals()["NspFair"]()
        self.assertEqual(["ans1", "live"], self.names())

    def test_a_live_head_is_left_alone(self):
        self.rebuild([("live", None), ("ans1", "n1")])
        self.lua.globals()["peerStats"]["ansStreak"] = 99
        self.lua.globals()["NspFair"]()
        self.assertEqual(["live", "ans1"], self.names())

    def test_the_answer_rows_are_all_still_queued(self):
        """Ответ не теряет строк: перестановка, а не выбрасывание."""
        streak = int(self.lua.globals()["NSP_CONST"]["PEER_ANS_STREAK"])
        self.rebuild([("a%d" % i, "n1") for i in range(1, streak + 2)] + [("live", None)])
        before = self.names()
        self.lua.globals()["peerStats"]["ansStreak"] = streak
        self.lua.globals()["NspFair"]()
        self.assertEqual(sorted(before), sorted(self.names()))
        self.assertEqual(streak + 2, len(self.names()))


class AskAllTests(unittest.TestCase):
    """Обход пиров: список из канала, шаг по разгруженной очереди, SV."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE)
        self.lua.execute("""
Clock = 10000
time = function() return Clock end
peerQueue = {}
peerStats = {}
SAID = {}
function P(msg) SAID[#SAID + 1] = tostring(msg) end
function PeerSync() end
SENT = {}
function PeerAskSend(db, minutes, target)
    if FAIL_NEXT then FAIL_NEXT = false; return false, "already asked 30s ago" end
    SENT[#SENT + 1] = {minutes = minutes, target = target}
    return true, true, "Q1"
end
DB = {peerEnabled = true, peerAskAll = nil}
        """)
        self.lua.execute(askall_block() + "\nTestAskAll = PeerAskAllStep\n")

    def start(self, names, minutes=180, index=1, next_at=0):
        lua = self.lua
        lua.execute(("DB.peerAskAll = {list = {%s}, index = %d, minutes = %d, "
                     "nextAt = %d, sent = 0, skipped = 0}"
                     % (", ".join('"%s"' % n for n in names), index, minutes, next_at)))

    def step(self):
        return self.lua.globals()["TestAskAll"](self.lua.globals()["DB"])

    def sent(self):
        out = []
        s = self.lua.globals()["SENT"]
        i = 1
        while s[i] is not None:
            out.append((str(s[i]["target"]), int(s[i]["minutes"])))
            i += 1
        return out

    def said(self):
        out = []
        s = self.lua.globals()["SAID"]
        i = 1
        while s[i] is not None:
            out.append(str(s[i]))
            i += 1
        return out

    def test_it_asks_one_peer_and_moves_the_index(self):
        self.start(["Wolff Magy", "Budmin Txv"], minutes=180)
        self.assertTrue(self.step())
        self.assertEqual([("Wolff Magy", 180)], self.sent())
        job = self.lua.globals()["DB"]["peerAskAll"]
        self.assertEqual(2, int(job["index"]))
        self.assertEqual(1, int(job["sent"]))

    def test_it_waits_for_the_gap(self):
        self.start(["A B", "C D"], next_at=10500)
        self.assertFalse(self.step())
        self.assertEqual([], self.sent())

    def test_it_waits_for_the_queue_to_drain(self):
        """Второй запрос не ставится, пока идёт ответ: иначе канал захлёбывается."""
        low = int(self.lua.globals()["NSP_CONST"]["ASK_ALL_QUEUE_LOW"])
        self.start(["A B", "C D"])
        self.lua.execute("for i = 1, %d do peerQueue[i] = {name = 'x' .. i, game = 'forever'} end" % (low + 1))
        self.assertFalse(self.step())
        self.assertEqual([], self.sent())
        # очередь разгрузилась — шаг проходит
        self.lua.execute("peerQueue = {}")
        self.assertTrue(self.step())

    def test_a_refusal_is_reported_and_does_not_stall_the_walk(self):
        self.start(["A B", "C D"])
        self.lua.execute("FAIL_NEXT = true")
        self.assertTrue(self.step())
        self.assertEqual([], self.sent())
        job = self.lua.globals()["DB"]["peerAskAll"]
        self.assertEqual(2, int(job["index"]), "отказ застопорил обход на одном имени")
        self.assertEqual(1, int(job["skipped"]))
        self.assertTrue(any("skipped" in line for line in self.said()))

    def test_the_end_of_the_walk_is_announced_and_the_job_is_cleared(self):
        self.start(["A B"], index=2)
        self.assertFalse(self.step())
        self.assertIsNone(self.lua.globals()["DB"]["peerAskAll"])
        self.assertTrue(any("askall done" in line for line in self.said()))

    def test_sharing_off_stops_the_walk_with_a_reason(self):
        self.start(["A B"])
        self.lua.execute("DB.peerEnabled = false")
        self.assertFalse(self.step())
        self.assertIsNone(self.lua.globals()["DB"]["peerAskAll"])
        self.assertTrue(any("sharing is off" in line for line in self.said()))

    def test_an_empty_list_clears_the_job_instead_of_spinning(self):
        self.start([])
        self.assertFalse(self.step())
        self.assertIsNone(self.lua.globals()["DB"]["peerAskAll"])


class AskAllWiringTests(unittest.TestCase):
    """Проводка команды: тик таймера, диспетчер, справка, потолок запросов."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")

    def test_nothing_extra_is_printed(self):
        """Один шаг — одна строка. Подсказки живут в /nspy help, не в чате.

        Просьба владельца 29.11.2026: askall печатает только прогресс. Строки
        с отступом («  /nspy ...») — это ровно те подсказки, которые он убрал.
        """
        import re
        step = askall_block()
        hints = re.findall(r'P\(\s*"  ', step)
        self.assertEqual([], hints, "в askall вернулись строки-подсказки")

    def test_one_step_prints_exactly_one_line(self):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(CONST_PRELUDE)
        lua.execute("""
Clock = 20000
time = function() return Clock end
peerQueue = {}
peerStats = {}
SENT = {}
local SAID = {}
function P(msg) SAID[#SAID + 1] = tostring(msg) end
function PeerSync() end
function PeerAskSend(db, minutes, target)
    SENT[#SENT + 1] = target
    return true, true, "Q1"
end
DB = {peerEnabled = true}
LINES = SAID
        """)
        lua.execute(askall_block())
        lua.execute("DB.peerAskAll = {list = {'A B', 'C D'}, index = 1, minutes = 180, "
                    "nextAt = 0, sent = 0, skipped = 0}")
        step = lua.globals()["PeerAskAllStep"]
        step(lua.globals()["DB"])
        lua.execute("Clock = Clock + 60")   # пауза между запросами (ASK_ALL_GAP)
        step(lua.globals()["DB"])
        lines = [str(lua.globals()["LINES"][i])
                 for i in range(1, len(lua.globals()["LINES"]) + 1)]
        self.assertEqual(["askall 1/2: A B", "askall 2/2: C D"], lines)

    def test_the_walk_is_driven_by_the_timer(self):
        self.assertIn("pcall(PeerAskAllStep, db)", self.src,
                      "обход не подключён к тику — команда начнёт и замолчит")

    def test_the_command_and_its_stop_and_status_exist(self):
        for piece in ('msg == "askall"', 'restAll == "stop"', 'restAll == "status"'):
            self.assertIn(piece, self.src)

    def test_the_help_does_not_list_the_peer_ask_commands(self):
        # Просьба владельца 29.11.2026: /nspy ask и /nspy askall убрать из
        # справки. Это команды обмена базами между своими установками, а не то,
        # что ищут в общем списке команд окна. Убраны должны быть ОБЕ части —
        # и строка команды, и её описание, иначе справка разъезжается по
        # индексам (описания подбираются по позиции).
        self.assertNotIn('"/nspy ask"', self.src)
        self.assertNotIn('"/nspy ask status"', self.src)
        self.assertNotIn('"/nspy askall 180"', self.src)
        # Справка обязана остаться ровной: число команд = число описаний в каждой
        # локали (иначе текст уезжает на чужую строку).
        import re
        cmds = re.search(r"local HELP_COMMANDS = \{(.*?)\n\}", self.src, re.S).group(1)
        n_cmd = len(re.findall(r'"/nspy[^"]*"', cmds))
        # Каждая локаль — ОДНА строка вида `    enUS = { "a", "b", ... },`
        for loc in ("enUS", "zhCN", "ruRU", "deDE", "frFR", "koKR"):
            # Именно строка СПРАВКИ: тот же локал встречается и в других
            # таблицах (например `enUS = { zone = "z-", ... }`), поэтому ищем
            # по кавычке сразу после открывающей скобки.
            line = next(l for l in self.src.splitlines()
                        if re.match(r"\s+" + loc + r' = \{ "', l))
            body = line.strip()[len(loc) + 4:]
            n_desc = body.count('", "') + 1
            self.assertEqual(n_cmd, n_desc,
                             "%s: %d команд против %d описаний" % (loc, n_cmd, n_desc))

    def test_the_open_request_ceiling_fits_a_walk(self):
        """Потолок открытых запросов должен покрывать обход, иначе ответы
        вытесненных пиров приходят «чужими» (askStray)."""
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(CONST_PRELUDE)
        const = lua.globals()["NSP_CONST"]
        self.assertGreaterEqual(int(const["ASK_OPEN_MAX"]), 16)


if __name__ == "__main__":
    unittest.main()
