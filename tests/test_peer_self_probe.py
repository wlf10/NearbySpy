"""Самопроверка Z0 уходит в АКТИВНЫЙ слот данных, а не в служебный nspyexch.

Решение владельца 21.12.2026: постоянный служебный канал на Альянсе залипал
(код 7), и проба приёма не должна зависеть от постоянного имени. Данные и так
идут через временные слоты nspyexch1..3; Z0 переехал туда же. Служебный канал
остаётся в членстве только для приёма прежних сборок.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"


class PeerSelfProbeTests(unittest.TestCase):
    def setUp(self):
        self.src = MAIN.read_text(encoding="utf-8")
        start = self.src.index("function PeerSelfProbe(db)")
        end = self.src.index("-- PeerListed(name)")
        block = self.src[start:end]
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
PEER = "nspyexch1h"
SERVICE = "nspyexchh"
IDS = { nspyexch1h = 1, nspyexchh = 5 }
SENT = {}
peerStats = {}
DEBUG = {}
function PeerChannelName() return PEER end
function NspServiceChannel() return SERVICE end
function GetChannelName(n) return IDS[n] or 0 end
function GetTime() return 100.0 end
function PeerWireSend(db, payload, ch)
    SENT[#SENT + 1] = tostring(ch) .. "|" .. payload:sub(1, 3)
    return true, 0, "addon"
end
function D(...) end
function GetDB() return { debug = DEBUG } end
function PeerSync() end
C_Timer = { After = function() end }
""" + block)

    def test_probe_goes_to_active_data_slot(self):
        g = self.lua.globals()
        self.assertTrue(bool(g.PeerSelfProbe(g.GetDB())))
        sent = [str(x) for x in g.SENT.values()]
        self.assertEqual(["1|Z0;"], sent,
                         "Z0 должен уйти в активный слот (id 1), а не в служебный (5): %s" % sent)
        self.assertEqual(1, int(g.peerStats["probeCh"]), "канал пробы не запомнен для SV")

    def test_probe_falls_back_to_service_channel_when_no_data_slot(self):
        g = self.lua.globals()
        g.PeerChannelName = None
        self.assertTrue(bool(g.PeerSelfProbe(g.GetDB())))
        sent = [str(x) for x in g.SENT.values()]
        self.assertEqual(["5|Z0;"], sent, "без активного слота проба должна уйти в служебный")

    def test_probe_runs_once_per_session(self):
        g = self.lua.globals()
        g.PeerSelfProbe(g.GetDB())
        g.PeerSelfProbe(g.GetDB())
        self.assertEqual(1, len(list(g.SENT.values())), "проба должна отправляться один раз за сессию")


if __name__ == "__main__":
    unittest.main()
