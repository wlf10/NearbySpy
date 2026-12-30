"""Служебное hello: при входе в nspyexch уходит своя версия аддона (H;<ver>).

Решение владельца 21.12.2026: постоянный служебный канал nspyexch — единственный,
где состоят ВСЕ версии клиентов, поэтому туда при входе шлётся версия аддона:
видно, кто онлайн и на какой версии. Данные (N7/G7) туда не идут.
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
PENDING = {}
CH = { nspyexchh = 5 }
debugStore = {}
DB = { peerEnabled = true, debug = debugStore }
function GetDB() return DB end
function time() return 100 end
function GetAddOnMetadata(_, field) if field == "Version" then return VERSION end end
function GetChannelName(n) return CH[n] or 0 end
function NspServiceChannel() return "nspyexchh" end
function PeerSync() end
function PeerEsc(s, max) s = tostring(s or ""); if #s > max then s = s:sub(1, max) end; return s end
function PeerField(v, max)
    if type(v) ~= "string" or v == "" or #v > max then return nil end
    return v
end
C_ChatInfo = { SendAddonMessage = function(prefix, text, chatType, chan)
    SENT[#SENT + 1] = prefix .. "|" .. text .. "|" .. chatType .. "|" .. tostring(chan)
    return 0
end }
C_Timer = { After = function(delay, fn) PENDING[#PENDING + 1] = { d = delay, f = fn } end }
""" + hello_block() + receive_block())

    def test_hello_goes_to_service_channel_with_version(self):
        g = self.lua.globals()
        self.assertTrue(bool(g.PeerSendHello(g.DB)))
        sent = [str(x) for x in g.SENT.values()]
        self.assertEqual(["NearbySpy|H;1.7.9|CHANNEL|5"], sent,
                         "hello должен уйти в служебный канал (id 5) как H;<версия>: %s" % sent)
        self.assertEqual("H;1.7.9", str(g.debugStore["helloOut"]))
        self.assertEqual("0", str(g.debugStore["helloCode"]))

    def test_hello_sent_once_per_session(self):
        g = self.lua.globals()
        g.PeerSendHello(g.DB)
        g.PeerSendHello(g.DB)
        self.assertEqual(1, len(list(g.SENT.values())), "hello должен уходить один раз за сессию")

    def test_hello_waits_for_service_channel(self):
        g = self.lua.globals()
        g.CH["nspyexchh"] = 0   # канал ещё не вошёл
        g.PeerHelloStart()
        self.assertEqual(0, len(list(g.SENT.values())), "без канала отправлять некуда")
        # таймер 8 с → попытка 0: канала нет → ставит следующий на 5 с
        self.lua.execute("local t = PENDING[1]; PENDING = {}; t.f()")
        self.assertEqual(0, len(list(g.SENT.values())))
        self.assertEqual(5, int(g.PENDING[1]["d"]), "нет повтора через 5 с")
        g.CH["nspyexchh"] = 5
        self.lua.execute("local t = PENDING[1]; PENDING = {}; t.f()")
        self.assertEqual(1, len(list(g.SENT.values())), "канал появился — hello не ушёл")

    def test_receive_hello_counts_versions(self):
        g = self.lua.globals()
        fields = self.lua.table_from(["H", "1.7.8"])
        g.ReceivePeerHello(fields, "Budmin Txv")
        vers = g.debugStore["peerVersions"]
        self.assertEqual(1, int(vers["1.7.8"]))
        self.assertEqual("Budmin Txv=1.7.8", str(g.debugStore["helloLast"]))
        self.assertEqual(1, int(g.peerStats["helloIn"]))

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
