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


def known_peers_block() -> str:
    """Настоящий PeerAskKnownPeers — тот, что строит список для обхода."""
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("function PeerAskKnownPeers(db)"):
               src.index("\n-- PeerAskAllStep(db)")]


def askall_list_block() -> str:
    """Ветка команды /nspy askall: отбор пиров и запуск обхода.

    Режется от разбора хвоста до `elseif msg == "peer send"`. Хвостовой `end`
    закрывает не только `else`, но и функцию-обёртку в харнессе — поэтому
    собственный `end` к обёртке не добавляется.
    """
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("            -- Хвост разбираем по СЛОВАМ"):
               src.index('\n    elseif msg == "peer send" then')]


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


class AskAllFreshnessTests(unittest.TestCase):
    """Обход спрашивает только тех, кого слышно сейчас (02.12.2026).

    Живой случай: `/nspy askall` взял накопительный счётчик отправителей (166
    имён, 91 393 пакета за всю историю файла) и печатал ники игроков, которых в
    канале давно нет. Причина — у счётчика не было ВРЕМЕНИ, а сортировка шла по
    числу пакетов, то есть первыми шли самые болтливые за всё время.
    """

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE)
        self.lua.execute("""
Clock = 1000000
time = function() return Clock end
peerQueue = {}
peerStats = {}
SAID = {}
function P(m) SAID[#SAID + 1] = tostring(m) end
function PeerSync() end
function PeerIsMe(n) return n == "Me Myself" end
DB = {peerEnabled = true, debug = {peerSenders = {}, peerSeen = {}}}
        """)
        self.lua.execute(known_peers_block())
        self.lua.execute("function RunAskAll(db, restAll)\n" + askall_list_block())

    def feed(self, name, count, age):
        """Пир: `count` пакетов, последний — `age` секунд назад (None = неизвестно)."""
        if age is None:
            self.lua.execute('DB.debug.peerSenders["%s"] = %d' % (name, count))
        else:
            self.lua.execute('DB.debug.peerSenders["%s"] = %d '
                             'DB.debug.peerSeen["%s"] = Clock - %d'
                             % (name, count, name, age))

    def run_command(self, rest=None):
        db = self.lua.globals()["DB"]
        fn = self.lua.globals()["RunAskAll"]
        if rest is None:
            fn(db, None)
        else:
            fn(db, rest)
        said = []
        lines = self.lua.globals()["SAID"]
        i = 1
        while lines[i] is not None:
            said.append(str(lines[i]))
            i += 1
        return said

    def walk(self):
        """Список, который реально пойдёт в обход (nil = обход не начался)."""
        job = self.lua.globals()["DB"]["peerAskAll"]
        if job is None:
            return None
        lst = job["list"]
        out = []
        i = 1
        while lst[i] is not None:
            out.append(str(lst[i]))
            i += 1
        return out

    def test_only_peers_heard_recently_are_asked(self):
        self.feed("Fresh One", 5, 60)
        self.feed("Fresh Two", 5000, 600)
        self.feed("Fresh Three", 12, 2400)     # ещё внутри окна 45 мин
        self.feed("Gone Long", 900, 10000)     # вышел давно
        self.feed("No Time", 40, None)         # файл старой версии
        self.run_command("180")
        self.assertEqual(["Fresh One", "Fresh Two", "Fresh Three"], self.walk(),
                         "в обход попали те, кого в канале нет, или порядок не по свежести")

    def test_the_quiet_ones_are_reported_in_the_same_line(self):
        self.feed("Fresh One", 5, 60)
        self.feed("Gone Long", 900, 10000)
        said = self.run_command("180")
        self.assertEqual(["askall: 1 peers heard for 45 min, 1 quiet, window 180 min"], said,
                         "прогресс и отсев должны быть одной строкой, без подсказок")

    def test_all_overrides_the_freshness_filter(self):
        self.feed("Fresh One", 5, 60)
        self.feed("Gone Long", 900, 10000)
        self.feed("No Time", 40, None)
        said = self.run_command("180 all")
        walked = self.walk()
        self.assertIsNotNone(walked)
        self.assertEqual(3, len(walked or []), "слово all не отменило отбор по свежести")
        self.assertEqual(["askall: 3 peers, window 180 min"], said)

    def test_all_alone_keeps_the_default_window(self):
        self.feed("Gone Long", 900, 10000)
        self.run_command("all")
        job = self.lua.globals()["DB"]["peerAskAll"]
        self.assertEqual(60, int(job["minutes"]), "слово all съело окно по умолчанию")

    def test_everyone_quiet_starts_nothing_and_says_why(self):
        self.feed("Gone Long", 900, 10000)
        self.feed("Gone Too", 10, 90000)
        said = self.run_command("180")
        self.assertIsNone(self.walk(), "обход запустился по пустому списку")
        self.assertEqual(
            ["askall: nobody heard for 45 min (2 known are quiet), 180 all overrides"], said)

    def test_an_empty_channel_keeps_its_own_message(self):
        said = self.run_command("180")
        self.assertIsNone(self.walk())
        self.assertEqual(["askall: nobody has spoken in the channel yet"], said)

    def test_own_character_is_never_asked(self):
        self.feed("Me Myself", 5, 30)
        self.run_command("180 all")
        self.assertIsNone(self.walk(), "обход начал спрашивать сам себя")


class PeerSeenWiringTests(unittest.TestCase):
    """Время последнего пакета пишется в приёмнике, а не только читается."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")

    def test_the_receiver_stamps_the_sender_before_the_rate_limits(self):
        """Метка ставится там же, где счётчик: иначе /nspy askall снова ослепнет."""
        bump = self.src.index("db.debug.peerSenders[key] = (db.debug.peerSenders[key] or 0) + 1")
        stamp = self.src.index("db.debug.peerSeen[key] = time()")
        limits = self.src.index("if nowT - peerStats.inStart >= 60 then")
        self.assertLess(bump, stamp, "peerSeen не пишется рядом со счётчиком отправителей")
        self.assertLess(stamp, limits, "метка должна ставиться до лимитов частоты")

    def test_the_freshness_window_is_a_constant_and_is_used(self):
        """Окно отсева — константа NSP_CONST, а не число в двух местах."""
        self.assertIn("NSP_CONST.ASK_ALL_FRESH", self.src)
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(CONST_PRELUDE)
        fresh = int(lua.globals()["NSP_CONST"]["ASK_ALL_FRESH"])
        # Больше периода самопубликации (NSP_SELF_GAP = 1800 с), иначе живой пир
        # успевал бы «протухнуть» между своими же пакетами.
        self.assertGreater(fresh, 1800)
        self.assertLessEqual(fresh, 3600)


if __name__ == "__main__":
    unittest.main()
