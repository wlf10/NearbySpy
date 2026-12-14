"""Канал обмена в чат-окнах: видимость ≠ членство.

Живой вопрос владельца 12.12.2026: «если мы подключаемся к чату, почему я его не
вижу в дебаг режиме?». Ответ — код ПРЯТАЛ канал из всех окон после входа, а
debugMode на это не влиял. Тесты держат два правила: в отладке канал видим, а
скрытие/показ не путается с членством (GetChannelName остаётся единственным
источником правды о входе).
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"


class PeerChannelVisibilityTests(unittest.TestCase):
    def setUp(self):
        self.src = MAIN.read_text(encoding="utf-8")
        start = self.src.index("-- NspShowPeerChannel(visible)")
        end = self.src.index("local function SetPeerChatVisible(visible)")
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
CHANNEL = "nearbyspya"
joined = 1
added, removed = {}, {}
function PeerChannelName() return CHANNEL end
function GetChannelName(n) return joined end
function ChatFrame_AddChannel(f, n) added[#added + 1] = n end
function ChatFrame_RemoveChannel(f, n) removed[#removed + 1] = n end
DEFAULT_CHAT_FRAME = { name = "default" }
ChatFrame1 = DEFAULT_CHAT_FRAME
ChatFrame2 = { name = "second" }
DEBUG = {}
peerStats = {}
function GetDB() return { debug = DEBUG } end
DEFAULT_CHAT_FRAME.GetID = function() return 1 end
""" + self.src[start:end] + "\nSHOW = NspShowPeerChannel\n")

    def test_showing_adds_channel_to_every_frame(self):
        g = self.lua.globals()
        self.assertTrue(bool(g.SHOW(True)))
        self.assertEqual(["nearbyspya", "nearbyspya"], [str(x) for x in g.added.values()])
        self.assertEqual(0, len(list(g.removed.values())))

    def test_hiding_removes_channel_but_keeps_membership(self):
        g = self.lua.globals()
        g.SHOW(False)
        self.assertEqual(2, len(list(g.removed.values())))
        # членство не тронуто: канал по-прежнему присоединён
        self.assertEqual(1, int(g.joined))

    def test_not_joined_channel_is_not_shown(self):
        g = self.lua.globals()
        g.joined = 0
        self.assertFalse(bool(g.SHOW(True)))
        self.assertEqual(0, len(list(g.added.values())))

    def test_debug_mode_keeps_the_channel_visible_in_join(self):
        """Проводка: вход в канал не прячет его, когда включена отладка."""
        marker = "if not peerChatVisible and not db.debugMode then"
        self.assertIn(marker, self.src,
                      "вход снова прячет канал при включённом debugMode")
        toggle = "local wantVisible = db.debugMode or peerChatVisible"
        self.assertIn(toggle, self.src,
                      "тумблер /nspy debug не приводит видимость канала в соответствие")

    def test_visibility_result_lands_in_saved_variables(self):
        """Без записи в SV «канала не видно» неотличимо от «API нет/вызов упал»."""
        g = self.lua.globals()
        g.SHOW(True)
        got = str(g.DEBUG["chanVis"])
        self.assertIn("show=true", got)
        self.assertIn("ok=true", got)

    def test_showing_channel_never_rejoins_it(self):
        """Показ канала НЕ переподключает канал — ни разу.

        История: 1.7.4 добавила резерв «нет ChatFrame_AddChannel → зовём
        JoinPermanentChannel», а это выход и вход заново: у игрока сбрасывалась
        выбранная вкладка, канал на миг исчезал — «включил отображение чата, и
        меня выкинуло» (жалоба 14.12.2026). Любой Join*Channel здесь — регрессия.
        """
        g = self.lua.globals()
        g.ChatFrame_AddChannel = None          # как в клиенте: API нет
        self.lua.execute("REJOINS = 0")
        self.lua.execute("function JoinChannelByName(n, p, f, v) REJOINS = REJOINS + 1 end")
        self.lua.execute("function JoinPermanentChannel(n, p, f, v) REJOINS = REJOINS + 1 end")
        self.lua.execute("function JoinTemporaryChannel(n) REJOINS = REJOINS + 1 end")
        g.SHOW(True)
        g.SHOW(True)
        g.SHOW(True)
        self.assertEqual(0, int(g.REJOINS), "показ канала переподключил его: игрока выкинет")


if __name__ == "__main__":
    unittest.main()
