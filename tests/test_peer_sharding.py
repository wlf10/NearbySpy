"""Шардирование отправки по трём слотам обмена (21.12.2026).

Идея владельца: каждый пользователь шлёт данные в СВОЙ из трёх каналов
(по хешу персонажа), а слушает все три. Раньше все шли в первый живой слот
(и при отказе — «стадом» во второй). Теперь личный слот = hash(UnitGUID) % 3,
при отказе (dead) — следующий по кругу; слушаем все три (без изменений).
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"
SRC = MAIN.read_text(encoding="utf-8")


class ShardingTests(unittest.TestCase):
    def setUp(self):
        start = SRC.index("function NspChanState()")
        end = SRC.index("function NspChanMarkDead(")
        block = SRC[start:end]
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
NAMES = { "nspyexch1h", "nspyexch2h", "nspyexch3h" }
function PeerChannelNames() return NAMES end
function time() return 5000 end
NSP_CHAN = nil
SLOT_IDS = {}
function GetChannelName(nm)
    for i = 1, #NAMES do
        if NAMES[i] == nm then return SLOT_IDS[i] or 0 end
    end
    return 0
end
""" + block)

    def test_distribution_is_roughly_balanced(self):
        g = self.lua.globals()
        counts = {1: 0, 2: 0, 3: 0}
        self.lua.execute("""
function UnitGUID() return GUID_VALUE end
""")
        for i in range(300):
            g.GUID_VALUE = "Player-1-0000000%03d" % i
            idx = int(self.lua.eval("NspSlotIndex(3)"))
            counts[idx] += 1
        self.assertEqual(300, sum(counts.values()))
        for idx, c in counts.items():
            self.assertGreaterEqual(c, 60, "слот %d получил слишком мало: %s" % (idx, counts))
            self.assertLessEqual(c, 140, "слот %d получил слишком много: %s" % (idx, counts))

    def test_same_character_always_gets_same_slot(self):
        g = self.lua.globals()
        self.lua.execute('function UnitGUID() return "Player-1-ABCDEF0123456789" end')
        a = int(self.lua.eval("NspSlotIndex(3)"))
        b = int(self.lua.eval("NspSlotIndex(3)"))
        self.assertEqual(a, b, "слот должен быть стабильным для персонажа")

    def test_active_starts_from_own_slot(self):
        g = self.lua.globals()
        self.lua.execute('function UnitGUID() return "Player-1-0000000000000002" end')
        own = int(self.lua.eval("NspSlotIndex(3)"))
        got = str(self.lua.eval("NspChanActive()"))
        self.assertEqual(str(g.NAMES[own]), got,
                         "отправка должна идти в личный слот, а не в первый")

    def test_dead_own_slot_walks_around(self):
        g = self.lua.globals()
        self.lua.execute('function UnitGUID() return "Player-1-0000000000000002" end')
        own = int(self.lua.eval("NspSlotIndex(3)"))
        nxt = (own % 3) + 1
        self.lua.execute('NSP_CHAN = { dead = {} }; NSP_CHAN.dead["%s"] = 9999'
                         % g.NAMES[own])
        self.assertEqual(str(g.NAMES[nxt]), str(self.lua.eval("NspChanActive()")),
                         "отказавший свой слот — идём на следующий по кругу")

    def test_without_guid_uses_first_slot(self):
        self.lua.execute("UnitGUID = nil; UnitName = nil")
        self.assertEqual("nspyexch1h", str(self.lua.eval("NspChanActive()")),
                         "без GUID (тесты/ранний вход) — прежнее поведение, слот 1")

    def test_all_dead_picks_earliest_expiry(self):
        g = self.lua.globals()
        self.lua.execute('UnitGUID = nil; UnitName = nil')
        self.lua.execute("""
NSP_CHAN = { dead = {} }
NSP_CHAN.dead["nspyexch1h"] = 9000
NSP_CHAN.dead["nspyexch2h"] = 7000
NSP_CHAN.dead["nspyexch3h"] = 8000
""")
        self.assertEqual("nspyexch2h", str(self.lua.eval("NspChanActive()")),
                         "все мертвы — берём тот, у кого срок истекает раньше")


    def test_unjoined_own_slot_takes_next_joined(self):
        g = self.lua.globals()
        self.lua.execute('function UnitGUID() return "Player-1-0000000000000002" end')
        own = int(self.lua.eval("NspSlotIndex(3)"))
        ids = {1: 7, 2: 8, 3: 5}
        ids[own] = 0                      # свой слот не вошёл
        g.SLOT_IDS = self.lua.table_from(ids)
        got = str(self.lua.eval("NspChanActive()"))
        self.assertNotEqual(str(g.NAMES[own]), got,
                            "свой слот не занят — должны взять следующий живой/занятый")
        self.assertIn(got, [str(x) for x in g.NAMES.values()])

    def test_unjoined_own_slot_picks_the_joined_one_in_ring_order(self):
        g = self.lua.globals()
        self.lua.execute('function UnitGUID() return "Player-1-0000000000000002" end')
        own = int(self.lua.eval("NspSlotIndex(3)"))
        nxt = (own % 3) + 1
        ids = {1: 7, 2: 8, 3: 5}
        ids[own] = 0
        g.SLOT_IDS = self.lua.table_from(ids)
        self.assertEqual(str(g.NAMES[nxt]), str(self.lua.eval("NspChanActive()")))

if __name__ == "__main__":
    unittest.main()
