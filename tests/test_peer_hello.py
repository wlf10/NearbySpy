"""Служебное hello: при входе в nspyexch уходит своя версия аддона + раскладка.

Решение владельца 21.12.2026: постоянный служебный канал nspyexch — единственный,
где состоят ВСЕ версии клиентов, поэтому туда при входе шлётся версия аддона,
слот отправки и список занятых слотов: H;<ver>;<sendIdx>;<joined>;<svc>.
Если служебный отбил (код 4/7) или ещё не занят — шлём в свой активный слот
данных (новые клиенты слушают все три); в SV helloVia = svc|slot.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"
SRC = MAIN.read_text(encoding="utf-8")


def hello_block() -> str:
    i = SRC.index("function PeerAddonVersion()")
    j = SRC.index("-- Слоты ПЕРЕДАЧИ ДАННЫХ")
    return SRC[i:j]


def receive_block() -> str:
    i = SRC.index("function ReceivePeerHello(fields, sender)")
    j = SRC.index("local function ReceivePeerMessage(")
    return SRC[i:j]


class HelloTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
VERSION = "1.7.9"
NSP_CONST = { PEER_PREFIX = "NearbySpy" }
peerStats = {}
SENT = {}
SEND_CODE = {}
PENDING = {}
CH = { nspyexch1h = 1, nspyexch2h = 7, nspyexch3h = 8, nspyexchh = 5 }
debugStore = {}
DB = { peerEnabled = true, debug = debugStore }
function GetDB() return DB end
function time() return 100 end
function GetAddOnMetadata(_, field) if field == "Version" then return VERSION end end
function GetChannelName(n) return CH[n] or 0 end
function NspServiceChannel() return "nspyexchh" end
function PeerChannelNames() return { "nspyexch1h", "nspyexch2h", "nspyexch3h" } end
function PeerChannelName() return "nspyexch3h" end
function PeerSync() end
function PeerEsc(s, max) s = tostring(s or ""); if #s > max then s = s:sub(1, max) end; return s end
-- Как в продакшене: PeerField — ПРОВЕРКА и возвращает true/false, а не
-- строку. Мок, возвращавший строку, прятал баг обработчика hello
-- (PeerField(...) присваивался как значение) и оставался зелёным.
function PeerField(v, max)
    return type(v) == "string" and #v > 0 and #v <= max and not v:find("[%c|;,~]")
end
C_ChatInfo = { SendAddonMessage = function(prefix, text, chatType, chan)
    SENT[#SENT + 1] = prefix .. "|" .. text .. "|" .. chatType .. "|" .. tostring(chan)
    return SEND_CODE[chan] or 0
end }
C_Timer = { After = function(delay, fn) PENDING[#PENDING + 1] = { d = delay, f = fn } end }
""" + hello_block() + receive_block())

    def test_hello_goes_to_service_channel_with_version_and_layout(self):
        g = self.lua.globals()
        self.assertTrue(bool(g.PeerSendHello(g.DB)))
        sent = [str(x) for x in g.SENT.values()]
        self.assertEqual(["NearbySpy|H;1.7.9;3;1,2,3;1|CHANNEL|5"], sent,
                         "hello: версия; слот отправки; занятые; служебный занят: %s" % sent)
        self.assertEqual("H;1.7.9;3;1,2,3;1", str(g.debugStore["helloOut"]))
        self.assertEqual("0", str(g.debugStore["helloCode"]))
        self.assertEqual("svc", str(g.debugStore["helloVia"]))

    def test_hello_falls_back_to_active_slot_when_service_refused(self):
        g = self.lua.globals()
        g.SEND_CODE[5] = 7              # служебный nspyexchh отбивает (залип)
        self.assertTrue(bool(g.PeerSendHello(g.DB)))
        sent = [str(x) for x in g.SENT.values()]
        self.assertEqual(2, len(sent), "сначала служебный, потом слот: %s" % sent)
        self.assertTrue(sent[0].endswith("|CHANNEL|5"))
        self.assertEqual("NearbySpy|H;1.7.9;3;1,2,3;1|CHANNEL|8", sent[1],
                         "фолбэк — в свой активный слот (id 8): %s" % sent)
        self.assertEqual("slot", str(g.debugStore["helloVia"]))
        self.assertEqual("0", str(g.debugStore["helloCode"]))
        self.assertTrue(bool(g.peerStats["helloSvcRefused"]), "отказ служебного запомнен")

    def test_hello_goes_to_slot_when_service_not_joined(self):
        g = self.lua.globals()
        g.CH["nspyexchh"] = 0
        self.assertTrue(bool(g.PeerSendHello(g.DB)))
        sent = [str(x) for x in g.SENT.values()]
        self.assertEqual(["NearbySpy|H;1.7.9;3;1,2,3;0|CHANNEL|8"], sent,
                         "служебный не занят: svc=0 и сразу слот: %s" % sent)
        self.assertEqual("slot", str(g.debugStore["helloVia"]))

    def test_hello_sent_once_per_session(self):
        g = self.lua.globals()
        g.PeerSendHello(g.DB)
        g.PeerSendHello(g.DB)
        self.assertEqual(1, len(list(g.SENT.values())), "hello должен уходить один раз за сессию")

    def test_hello_waits_until_something_joined(self):
        g = self.lua.globals()
        g.CH["nspyexchh"] = 0
        g.CH["nspyexch3h"] = 0
        g.PeerHelloStart()
        self.lua.execute("local t = PENDING[1]; PENDING = {}; t.f()")
        self.assertEqual(0, len(list(g.SENT.values())), "ни служебного, ни слота — ждём")
        self.assertEqual(5, int(g.PENDING[1]["d"]), "нет повтора через 5 с")
        g.CH["nspyexch3h"] = 8
        self.lua.execute("local t = PENDING[1]; PENDING = {}; t.f()")
        self.assertEqual(1, len(list(g.SENT.values())), "слот появился — hello не ушёл")

    def test_receive_hello_counts_versions(self):
        g = self.lua.globals()
        fields = self.lua.table_from(["H", "1.7.8"])
        g.ReceivePeerHello(fields, "Budmin Txv")
        vers = g.debugStore["peerVersions"]
        self.assertEqual(1, int(vers["1.7.8"]))
        self.assertEqual("Budmin Txv=1.7.8 send=0 joined=- svc=0",
                         str(g.debugStore["helloLast"]))
        self.assertEqual(1, int(g.peerStats["helloIn"]))

    def test_receive_hello_stores_sender_layout(self):
        g = self.lua.globals()
        g.ReceivePeerHello(self.lua.table_from(["H", "1.7.9", "2", "1,2,3", "1"]), "Ez Pwp")
        self.assertEqual("Ez Pwp=1.7.9 send=2 joined=1,2,3 svc=1",
                         str(g.debugStore["helloLast"]))

    def test_receive_hello_ignores_empty_version(self):
        g = self.lua.globals()
        g.ReceivePeerHello(self.lua.table_from(["H", ""]), "X")
        self.assertEqual(0, int(g.peerStats["helloIn"] or 0))

    def test_hello_dispatch_precedes_gear_and_field_validation(self):
        i = SRC.index('if fields[1] == "H" then')
        self.assertLess(i, SRC.index('if fields[1] == "G7" then'),
                        "H должен разбираться до G7/валидации встреч")


if __name__ == "__main__":
    unittest.main()
