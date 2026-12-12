"""Вход в канал обмена: постоянный канал, а не временный.

Причина «канал есть, а людей нет» (12.12.2026): аддон звал JoinChannelByName —
это ВРЕМЕННЫЙ канал, он умирает между сессиями. Отсюда id 6 → 5 → 1 при каждом
входе, «join retry», ноль уведомлений о входе и ноль входящих: каждый раз
создавался пустой канал заново.

Аддоны со своим каналом зовут JoinPermanentChannel: клиент хранит членство в
chat-cache.txt и переподключается сам. Тесты поведенческие: срез реального
блока входа исполняется в Lua 5.1, поэтому мутация «вернуть временный первым»
или «считать 0 успехом» их роняет.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"


class PermanentChannelJoinTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        src = MAIN.read_text(encoding="utf-8")
        start = src.index("        local joinFn = nil")
        end = src.index("            at = time(),", start)
        end = src.index("        }", end) + len("        }")
        cls.block = src[start:end]

    def lua_with(self, permanent=True):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("""
own = "nearbyspya"
db = {}
calls = {}
function time() return 1797029000 end
DEFAULT_CHAT_FRAME = { GetID = function() return 3 end }
if %s then
    function JoinPermanentChannel(n, p, f, v)
        calls[#calls + 1] = "permanent:" .. n .. "/" .. tostring(f)
        return n, 101
    end
end
function JoinChannelByName(n, p, f, v)
    calls[#calls + 1] = "temp:" .. n .. "/" .. tostring(f)
    return n, 101
end
""" % ("true" if permanent else "false"))
        lua.execute(self.block)
        return lua

    def test_permanent_channel_is_used_when_available(self):
        lua = self.lua_with(permanent=True)
        calls = [str(x) for x in lua.globals().calls.values()]
        self.assertEqual(["permanent:nearbyspya/3"], calls,
                         "вход должен идти постоянным каналом и в окно из GetID")
        self.assertEqual("permanent", str(lua.globals().db["debug"]["peerJoin"]["via"]))

    def test_temporary_channel_is_only_a_fallback(self):
        lua = self.lua_with(permanent=False)
        calls = [str(x) for x in lua.globals().calls.values()]
        self.assertEqual(["temp:nearbyspya/3"], calls,
                         "без JoinPermanentChannel должен остаться старый путь")
        self.assertEqual("temp", str(lua.globals().db["debug"]["peerJoin"]["via"]))

    def test_zero_return_is_not_a_success(self):
        """`0` в Lua истинно: прежняя проверка давала ok=true на отказе сервера."""
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("""
own = "nearbyspya"
db = {}
function time() return 1 end
DEFAULT_CHAT_FRAME = { GetID = function() return 1 end }
function JoinPermanentChannel() return 0 end
function JoinChannelByName() return 0 end
""" + self.block)
        self.assertFalse(bool(lua.globals().db["debug"]["peerJoin"]["ok"]),
                         "вход, вернувший 0, снова считается успешным")
        self.assertEqual("0", str(lua.globals().db["debug"]["peerJoin"]["result"]))

    def test_join_records_the_way_it_entered(self):
        lua = self.lua_with(permanent=True)
        self.assertIn("via", lua.globals().db["debug"]["peerJoin"],
                      "способ входа не пишется в SV — снова будет неотличимо")


if __name__ == "__main__":
    unittest.main()
