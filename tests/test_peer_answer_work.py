#!/usr/bin/env python3
"""Ответ на запрос базы (Q1) должен уходить и без «попутного» трафика.

Живой случай 10.12.2026: `/nspy askall 720` обошёл 11 пиров, `askSent=11`,
`askIn=0` — ни одного ответа за сессию. Причина на ОТВЕЧАЮЩЕЙ стороне: ответ
ставится в очередь внутри `DrainPeerQueue` (`PeerAnswerDue`), а таймер запускал
разгрузку только когда есть что отправлять (`#peerQueue > 0` или gear). Пассивный
клиент — стоит в городе, новых встреч нет (в этом клиенте неймплейты молчат) —
имел пустую очередь, разгрузка не запускалась, `askPending` висел до конца окна.

Проверяется `PeerHasWork()` — единственное условие пуска разгрузки:
  * пустая очередь без запроса → работы нет (тик канал не тратит);
  * в очереди есть запись → работа есть;
  * есть gear в очереди → работа есть;
  * висит ответ на Q1 при пустой очереди → РАБОТА ЕСТЬ (это и был баг).

Run: python tests/test_peer_answer_work.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def work_block() -> str:
    """PeerHasWork целиком — настоящий код."""
    start = SRC.index("local function PeerHasWork()")
    end = SRC.index("\nend\n", start) + len("\nend\n")
    return SRC[start:end]


PRELUDE = """
peerQueue = {}
peerStats = { gearQueue = {} }
"""


class PeerHasWorkTests(unittest.TestCase):
    def run_work(self, queue=0, gear=0, pending=False):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE + work_block() + "\nHASWORK = PeerHasWork\n")
        lua.execute(f"""
for i = 1, {queue} do peerQueue[#peerQueue + 1] = {{ key = "k" .. i }} end
for i = 1, {gear} do peerStats.gearQueue[#peerStats.gearQueue + 1] = {{ key = "g" .. i }} end
""")
        if pending:
            lua.execute('peerStats.askPending = { nonce = "abc", minutes = 720, due = 0 }')
        return bool(lua.eval("HASWORK()"))

    def test_nothing_to_do_on_an_idle_tick(self):
        self.assertFalse(self.run_work(), "пустой тик не должен тратить канал")

    def test_records_make_work(self):
        self.assertTrue(self.run_work(queue=1))

    def test_gear_makes_work(self):
        self.assertTrue(self.run_work(gear=1))

    def test_pending_answer_is_work_even_with_an_empty_queue(self):
        """Главный случай: пассивный клиент обязан ответить на Q1."""
        self.assertTrue(self.run_work(queue=0, gear=0, pending=True),
                        "ответ на запрос считается работой только при пустой очереди — "
                        "иначе он не уходит никогда")

    def test_timer_gate_uses_the_helper(self):
        """Проводка: таймер не должен считать pending сам, мимо помощника."""
        start = SRC.index("local pending = PeerHasWork()")
        self.assertIn("if pending and allowed then", SRC[start:start + 120])
        # старый ручной подсчёт в таймере не должен вернуться
        self.assertNotIn("local pending = (#peerQueue > 0) or hasGear", SRC,
                         "таймер снова считает работу вручную и теряет askPending")


if __name__ == "__main__":
    unittest.main()
