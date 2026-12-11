#!/usr/bin/env python3
"""Адаптивный тормоз peer-канала: при большом входящем потоке клиент приглушает
СВОЮ отправку.

Зачем: канал широковещательный. Один клиент отдаёт до ~50 сообщений в минуту
(шаг слива 1.2 с, до 5 записей в сообщении), и каждое получают ВСЕ в канале.
Значит при N клиентах каждый получает N×50 сообщений в минуту: на 50 клиентах
это 2 500/мин, на 1000 — 50 000/мин. Канал этого не тянет, поэтому при росте
аудитории данные должны идти через сайт, а клиент обязан сам умерить отправку,
иначе утонет и он, и соседи.

Три режима (пороги — NSP_CONST.PEER_BRAKE_*):

  * normal — как раньше;
  * quiet  — входящих ≥ 40/мин: не чаще одного сообщения в PEER_BRAKE_GAP (60 с);
  * mute   — входящих ≥ 120/мин: обычные записи не отправляем вовсе (читаем).

Проверяется, что тормоз не «залипает»: он пересчитывается каждый тик, режим
пишется в SV вместе со входящим потоком и числом придержанных тиков — иначе
«канал молчит» не отличить от «мы сами себя затормозили».

Run: python tests/test_peer_brake.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def func(marker: str) -> str:
    start = SRC.index(marker)
    end = SRC.index("\nend\n", start) + len("\nend\n")
    return SRC[start:end]


PRELUDE = """
NOW = 1000
function time() return NOW end
DEFERRED = {}
C_Timer = { After = function(delay, fn) DEFERRED[#DEFERRED + 1] = fn end }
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
NSP_CONST = { PEER_TIMER_STEP = 1.2, PEER_BRAKE_QUIET = 40, PEER_BRAKE_MUTE = 120,
              PEER_BRAKE_GAP = 60 }
peerStats = { timerOn = false, inCount = 0 }
peerQueue = {}
DB = { peerEnabled = true }
function GetDB() return DB end
DRAINS = 0
function DrainPeerTimer() DRAINS = DRAINS + 1 end
function PeerAskSweep() end
function PeerAskAllStep() end
function DbgErr(src, err) end
function D(msg) end
"""


class PeerBrakeTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        # PeerHasWork — НАСТОЯЩИЙ помощник из аддона, в том же чанке, что и
        # таймер: с 10.12.2026 гейт «есть ли что отправлять» живёт в нём, и без
        # него тик падал на nil-глобале.
        self.lua.execute(PRELUDE + func("function PeerHasWork()")
                         + func("function PeerStartTimer()"))
        self.g = self.lua.globals()

    def start(self):
        self.assertTrue(self.g.PeerStartTimer())

    def tick(self, inbound=None, advance=1.2):
        """Один тик таймера: выставить входящий поток и прокрутить время."""
        if inbound is not None:
            self.lua.execute(f"peerStats.inCount = {inbound}")
        self.lua.execute(f"NOW = NOW + {advance}")
        self.g.Pump(1)

    def test_normal_mode_sends_every_tick(self):
        self.start()
        self.lua.execute("peerQueue[1] = 'x'")
        for _ in range(3):
            self.tick(inbound=10)
        self.assertEqual(self.g.DRAINS, 3)
        self.assertEqual(self.g.peerStats.brakeMode, "normal")

    def test_quiet_mode_sends_once_per_gap(self):
        self.start()
        self.lua.execute("peerQueue[1] = 'x'")
        self.tick(inbound=50)                 # режим quiet, первая отправка разрешена
        self.assertEqual(self.g.DRAINS, 1)
        self.assertEqual(self.g.peerStats.brakeMode, "quiet")
        for _ in range(10):                   # 12 секунд — внутри паузы
            self.tick(inbound=50)
        self.assertEqual(self.g.DRAINS, 1, "в quiet отправка чаще раза в минуту")
        self.tick(inbound=50, advance=50)     # прошло больше 60 с — можно снова
        self.assertEqual(self.g.DRAINS, 2)

    def test_mute_mode_stops_sending_and_counts_held_ticks(self):
        self.start()
        self.lua.execute("peerQueue[1] = 'x'")
        for _ in range(5):
            self.tick(inbound=500)
        self.assertEqual(self.g.DRAINS, 0)
        self.assertEqual(self.g.peerStats.brakeMode, "mute")
        self.assertEqual(self.g.peerStats.brakeHeld, 5)

    def test_mode_is_recomputed_when_the_flood_passes(self):
        self.start()
        self.lua.execute("peerQueue[1] = 'x'")
        self.tick(inbound=500)
        self.assertEqual(self.g.peerStats.brakeMode, "mute")
        self.tick(inbound=5)                  # поток стих
        self.assertEqual(self.g.peerStats.brakeMode, "normal")
        self.assertEqual(self.g.DRAINS, 1)

    def test_empty_queue_never_drains(self):
        self.start()
        for _ in range(3):
            self.tick(inbound=10)
        self.assertEqual(self.g.DRAINS, 0)

    def test_brake_fields_are_snapshotted(self):
        # «канал молчит» должно быть отличимо от «мы себя затормозили»
        self.assertIn("brakeMode = peerStats.brakeMode", SRC)
        self.assertIn("brakeRate = peerStats.inRate", SRC)
        self.assertIn("brakeHeld = peerStats.brakeHeld", SRC)

    # ── живучесть таймера (регрессия 11.12.2026) ─────────────────────────────
    def test_timer_never_calls_a_local_declared_below_it(self):
        """Класс ошибки 11.12.2026: локальная функция ниже таймера = nil-глобал.

        В Lua 5.1 `local function X` виден только ПОСЛЕ объявления, поэтому вызов
        из таймера разрешается в глобал. Именно так умер peer-таймер: помощник
        стоял ниже, тик падал, канал не переподключался, входящих не было.
        Проверяем все локальные функции файла, которые таймер вызывает.
        """
        import re
        timer_at = SRC.index("function PeerStartTimer()")
        body = SRC[timer_at:SRC.index("\nend\n", SRC.index("C_Timer.After(NSP_CONST.PEER_TIMER_STEP, Step)", timer_at))]
        late = []
        for m in re.finditer(r"^local function (\w+)", SRC, re.M):
            name = m.group(1)
            if m.start() > timer_at and re.search(r"\b%s\s*\(" % name, body):
                late.append(name)
        self.assertEqual(late, [], f"таймер зовёт локальные функции, объявленные ниже: {late}")

    def test_helper_is_declared_before_the_timer(self):
        """PeerHasWork обязан быть объявлен ВЫШЕ таймера.

        Живой случай 11.12.2026: помощник стоял ниже PeerStartTimer, имя в Lua 5.1
        разрешилось в nil-глобал, таймер упал на первом же тике — SV показывал
        timerTicks=1, timerSent=0, канал не переподключён, входящих ноль.
        """
        self.assertLess(SRC.index("function PeerHasWork()"),
                        SRC.index("function PeerStartTimer()"),
                        "помощник объявлен после таймера")

    def test_tick_survives_an_error_and_rearms(self):
        """Ошибка внутри тика не убивает таймер: считается и тик планируется снова."""
        self.start()
        self.game = self.lua.globals()["peerStats"]
        # ломаем функцию, которую тик зовёт ВНЕ собственных pcall — time():
        # тело тика должно пережить это и остаться живым
        self.lua.execute('time = function() error("boom") end')
        self.g["Pump"](1)
        errs = int(self.game["timerErr"] or 0)
        self.assertGreaterEqual(errs, 1, "ошибка тика не посчитана")
        self.assertIn("boom", str(self.game["timerErrLast"]), "текст ошибки не сохранён")
        # таймер перепланирован — следующий тик отработает
        n = int(self.g["Pump"](1))
        self.assertEqual(n, 1, "тик не перепланировал себя после ошибки")
        self.assertGreaterEqual(int(self.game["timerTicks"] or 0), 2,
                                "счётчик тиков не растёт после ошибки")



if __name__ == "__main__":
    unittest.main(verbosity=2)
