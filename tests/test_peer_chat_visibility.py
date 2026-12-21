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
CHANNEL = "nspyexcha"
SLOTS = { "nspyexcha", "nspyexch2a", "nspyexch3a" }
joined = 1
NUM_CHAT_WINDOWS = 3
added, removed = {}, {}
CHATFRAME_CALLS = 0
-- окна: 1 и 3 содержат наш канал, 2 — нет (GetChatWindowChannels отдаёт пары id, имя)
WINDOW_CHANNELS = { [1] = { CHANNEL }, [2] = { "Общий" }, [3] = { CHANNEL, "nspyexch3a" } }
function PeerChannelName() return CHANNEL end
function PeerChannelNames() return SLOTS end
function GetChannelName(n) return joined end
function GetChatWindowChannels(i)
    local t = WINDOW_CHANNELS[i] or {}
    local out = {}
    for k = 1, #t do out[#out + 1] = k; out[#out + 1] = t[k] end
    return unpack(out)
end
function RemoveChatWindowChannel(i, n)
    removed[#removed + 1] = i .. ":" .. n
    -- как клиент: канал реально снимается с окна
    local t = WINDOW_CHANNELS[i]
    if t then
        for k = #t, 1, -1 do
            if type(t[k]) == "string" and t[k]:lower() == tostring(n):lower() then table.remove(t, k) end
        end
    end
end
function AddChatWindowChannel(i, n) added[#added + 1] = i .. ":" .. n end
-- старые FrameXML-хелперы: их быть не должно (клиент их блокирует)
function ChatFrame_AddChannel(f, n) CHATFRAME_CALLS = CHATFRAME_CALLS + 1 end
function ChatFrame_RemoveChannel(f, n) CHATFRAME_CALLS = CHATFRAME_CALLS + 1 end
-- Фреймы чата с МЕТОДОМ RemoveChannel (путь LayerSwap: именно он реально
-- снимает канал с окна в этом клиенте)
FRAME_REMOVED = {}
for fi = 1, 3 do
    _G["ChatFrame" .. fi] = {
        id = fi,
        RemoveChannel = function(self, n)
            FRAME_REMOVED[#FRAME_REMOVED + 1] = self.id .. ":" .. n
        end,
    }
end
DEBUG = {}
peerStats = {}
function GetDB() return { debug = DEBUG } end
""" + self.src[start:end] + "\nSHOW = NspShowPeerChannel\n")

    def test_showing_adds_channel_to_every_window(self):
        g = self.lua.globals()
        self.assertTrue(bool(g.SHOW(True)))
        self.assertEqual(["1:nspyexcha", "1:nspyexch2a", "1:nspyexch3a",
                          "2:nspyexcha", "2:nspyexch2a", "2:nspyexch3a",
                          "3:nspyexcha", "3:nspyexch2a", "3:nspyexch3a"],
                         [str(x) for x in g.added.values()],
                         "показ должен пройти по всем трём слотам")
        self.assertEqual(0, len(list(g.removed.values())))

    def test_hiding_removes_channel_from_every_window_and_slot(self):
        """Снимаем по всем окнам и всем трём слотам БЕЗ фильтра GetChatWindowChannels.

        История: сначала стоял фильтр по GetChatWindowChannels — живой SV показал
        chanVis «show=false ok=true», а каналы остались в чате: список не совпал
        с именем, и фильтр молча пропустил все окна. Remove для неназначенного
        канала безвреден, поэтому зовём его на все окна.
        """
        g = self.lua.globals()
        g.SHOW(False)
        self.assertEqual(["1:nspyexcha", "1:nspyexch2a", "1:nspyexch3a",
                          "2:nspyexcha", "2:nspyexch2a", "2:nspyexch3a",
                          "3:nspyexcha", "3:nspyexch2a", "3:nspyexch3a"],
                         [str(x) for x in g.removed.values()],
                         "снимаем канал со всех окон и по всем трём слотам")
        # членство не тронуто: канал по-прежнему присоединён
        self.assertEqual(1, int(g.joined))

    def test_frame_remove_channel_method_is_used_for_all_windows(self):
        """Путь LayerSwap: frame.RemoveChannel(frame, name) по всем окнам и слотам."""
        g = self.lua.globals()
        g.SHOW(False)
        got = [str(x) for x in g.FRAME_REMOVED.values()]
        self.assertEqual(9, len(got), "метод фрейма не перебрал все окна×слоты: %s" % got)
        self.assertIn("1:nspyexcha", got)
        self.assertIn("3:nspyexch3a", got)

    def test_old_chatframe_helpers_are_never_called(self):
        """ChatFrame_AddChannel/RemoveChannel — FrameXML-хелперы: клиент их блокирует."""
        g = self.lua.globals()
        g.SHOW(True)
        g.SHOW(False)
        self.assertEqual(0, int(g.CHATFRAME_CALLS),
                         "вызваны старые ChatFrame_* — клиент отдаст ADDON_ACTION_BLOCKED")

    def test_missing_remove_api_is_reported_not_crashed(self):
        g = self.lua.globals()
        g.RemoveChatWindowChannel = None
        g.ChatFrame_RemoveChannel = None
        for i in (1, 2, 3):
            g["ChatFrame%d" % i]["RemoveChannel"] = None
        self.assertFalse(bool(g.SHOW(False)))
        got = str(g.DEBUG["chanVis"])
        self.assertIn("remove api missing", got)

    def test_not_joined_channel_is_not_shown(self):
        g = self.lua.globals()
        g.joined = 0
        self.assertFalse(bool(g.SHOW(True)))
        self.assertEqual(0, len(list(g.added.values())))

    def test_channels_hidden_by_default_only_explicit_chat_on_shows(self):
        """Правило владельца 20.12.2026: по умолчанию каналы скрыты.

        Показ — только явным `/nspy peer chat on`; debugMode больше НЕ включает
        показ канала (раньше `not peerChatVisible and not db.debugMode`).
        Плюс тик раз в ~5 с снимает канал снова: клиент возвращает его в окно
        чата сам (вход, notice, смена зоны).
        """
        self.assertIn("if not peerChatVisible then", self.src,
                      "вход в канал не скрывает его по умолчанию")
        self.assertNotIn("not peerChatVisible and not db.debugMode", self.src,
                         "debugMode снова включает показ канала")
        self.assertNotIn("local wantVisible = db.debugMode or peerChatVisible", self.src,
                         "тумблер /nspy debug снова показывает каналы")
        self.assertIn("peerStats.visTicks % 4 == 0", self.src,
                      "нет автоскрытия канала в тике — канал вернётся в окно чата сам")

    def test_peer_chat_command_hides_immediately(self):
        """`/nspy peer chat off` должен снимать каналы СРАЗУ, а не при входе.

        Жалоба 20.12.2026: после `nspy peer chat off` каналы продолжали
        отображаться в окне чата (флаг ставился, но показ не трогали).
        """
        src = self.src
        i = src.index('elseif msg == "peer chat on" or msg == "peer chat off" then')
        tail = src[i:i + 900]
        self.assertIn("pcall(NspShowPeerChannel, visible)", tail,
                      "команда не вызывает NspShowPeerChannel — канал останется виден")

    def test_visibility_result_lands_in_saved_variables(self):
        """Без записи в SV «канала не видно» неотличимо от «API нет/вызов упал»."""
        g = self.lua.globals()
        g.SHOW(True)
        got = str(g.DEBUG["chanVis"])
        self.assertIn("show=true", got)
        self.assertIn("ok=true", got)
        self.assertIn("rem=true", got)

    def test_showing_channel_never_rejoins_it(self):
        """Показ канала НЕ переподключает канал — ни разу.

        История: 1.7.4 добавила резерв «нет ChatFrame_AddChannel → зовём
        JoinPermanentChannel», а это выход и вход заново: у игрока сбрасывалась
        выбранная вкладка, канал на миг исчезал — «включил отображение чата, и
        меня выкинуло» (жалоба 14.12.2026). Любой Join*Channel здесь — регрессия.
        """
        g = self.lua.globals()
        g.AddChatWindowChannel = None          # как в клиенте: API показа нет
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
