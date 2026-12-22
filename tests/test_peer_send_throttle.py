"""Троттл отправки: коды 3 (AddonMessageThrottle) и 8 (ChannelThrottle).

Живой SV Альянса 22.12.2026: `Peer send error (addon): 8` и `: 3`, при этом
таймер (раз в 1.2 с) продолжал бить, `DrainPeerTimer` обнулял `lastSend` и
`throttleUntil` вообще не работал как пауза — очередь стояла (queued=23,
dropped=286, записано 1012 тиков). Теперь коды 3/8 ставят паузу с нарастанием
(15→30→60→90 с), а `DrainPeerTimer` в паузе не сливает вовсе.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"
SRC = MAIN.read_text(encoding="utf-8")

WIRE = SRC[SRC.index("function NspIsActiveSend(channel)"):
           SRC.index("-- PeerRegisterPrefix()")]
TIMER = SRC[SRC.index("function DrainPeerTimer()"):
            SRC.index("-- ── Запрос базы у пиров")]

PRELUDE = """
NSP_CONST = { PEER_PREFIX = "NearbySpy" }
peerStats = {}
peerQueue = {}
NSP_CHAN = {}
PEER_THROTTLE_TTL = 90
RET = 8
CHANNEL_IDS = { nspyexch1a = 2, nspyexch2a = 1, nspyexch3a = 3 }
function time() return 1000 end
function GetChannelName(n) return CHANNEL_IDS[n] or 0 end
function PeerChannelName() return "nspyexch1a" end
function PeerChannelNames() return { "nspyexch1a", "nspyexch2a", "nspyexch3a" } end
function PeerWhisperTargets() return {} end
function PeerRejoin() end
function NspChanDown() end
function NspChanUp() end
function D() end
function DbgErr() end
C_ChatInfo = { SendAddonMessage = function() return RET end }
DB = { peerEnabled = true, debug = {} }
function DrainPeerQueue() DRAINS = (DRAINS or 0) + 1 end
DRAINS = 0
"""


class SendThrottleCodesTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + WIRE)

    def wire(self):
        return self.lua.execute("return PeerWireSend(DB, 'x', 2)")

    def test_code8_channel_throttle_sets_pause(self):
        g = self.lua.globals()
        ok = self.wire()[0]
        self.assertFalse(bool(ok))
        self.assertEqual(1015, int(g.peerStats["throttleUntil"]), "пауза 15 с не поставлена")
        self.assertEqual(8, int(g.peerStats["throttleCode"]))
        self.assertEqual(1, int(g.peerStats["throttleHits"]))
        self.assertEqual("code=8 pause=15s n=1", str(g.DB["debug"]["peerThrottle"]))
        self.assertEqual(0, int(g.peerStats["e7"] or 0), "троттл не должен считаться кодом 7")

    def test_code3_addon_throttle_sets_pause(self):
        g = self.lua.globals()
        g.RET = 3
        ok = self.wire()[0]
        self.assertFalse(bool(ok))
        self.assertEqual(1015, int(g.peerStats["throttleUntil"]))
        self.assertEqual(3, int(g.peerStats["throttleCode"]))

    def test_pause_grows_and_caps(self):
        g = self.lua.globals()
        pauses = []
        for _ in range(5):
            self.wire()
            pauses.append(int(g.peerStats["throttleUntil"]) - 1000)
        self.assertEqual([15, 30, 60, 90, 90], pauses,
                         "пауза должна расти 15→30→60→90 и упираться в потолок")

    def test_success_resets_growth(self):
        g = self.lua.globals()
        self.wire()
        g.RET = 0
        self.wire()
        self.assertEqual(0, int(g.peerStats["throttleN"] or 0),
                         "успешная отправка должна сбрасывать нарастание")
        g.RET = 8
        self.wire()
        self.assertEqual(1015, int(g.peerStats["throttleUntil"]),
                         "после сброса пауза снова 15 с")


class TimerRespectsThrottleTests(unittest.TestCase):
    def test_timer_holds_while_throttled(self):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE + TIMER)
        g = lua.globals()
        g.peerStats["throttleUntil"] = 1100      # пауза идёт (сейчас 1000)
        g.peerStats["lastSend"] = 0
        res = lua.execute("return DrainPeerTimer()")
        self.assertFalse(bool(res), "в паузе троттла таймер не должен сливать")
        self.assertEqual(0, int(g.DRAINS), "слив состоялся, хотя пауза троттла идёт")
        self.assertEqual(1, int(g.peerStats["throttleHeld"]))
        lua.execute("time = function() return 1200 end")   # пауза прошла
        lua.execute("return DrainPeerTimer()")
        self.assertEqual(1, int(g.DRAINS), "после паузы таймер не слил очередь")


if __name__ == "__main__":
    unittest.main()
