"""Каналы обмена не показываются в меню «Чаты» и «Параметры → Каналы».

Живой факт 21.12.2026 (SV + UI-код клиента Forever из Blizzard_Channels и
Blizzard_ChatFrame):
  * окно «Чаты» (ChannelFrame) строится из GetChannelDisplayInfo(i) —
    то есть из ВСЕХ каналов, в которых персонаж состоит;
  * вкладка «Параметры → Каналы» строится из GetChannelList() — тоже членство;
  * RemoveChatWindowChannel / frame.RemoveChannel (то, что мы звали) снимают
    канал только с ОКНА чата и на эти два списка не влияют.
Поэтому имена nspyexch1h/2h/3h висели в списках, пока мы в них состоим.
Прячем их после перестроения списков клиентом: hooksecurefunc на
ChannelListMixin.Update и на CreateChatChannelList.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"
BEGIN = "-- ===== Канал обмена в меню «Чаты» и «Параметры → Каналы»"
END = "-- Разгрузка очереди обмена."


class PeerChatMenuHiddenTests(unittest.TestCase):
    def setUp(self):
        self.src = MAIN.read_text(encoding="utf-8")
        block = self.src[self.src.index(BEGIN):self.src.index(END)]
        i = self.src.index("function NspIsOurChannel(nm)")
        j = self.src.index("function NspOurChannelInLine(line)")
        is_ours = self.src[i:j]
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
PEER_CHANNEL_BASE = "nearbyspy"
PEER_CHANNEL_LEGACY = { "nearbyspydata", "nearbyspydata_a", "nearbyspydata_h" }
""" + is_ours + """

HOOKS = 0
function hooksecurefunc(a, b, f)
    if f == nil then f = b; b = nil end
    HOOKS = HOOKS + 1
    if type(a) == "table" then
        local orig = a[b]
        a[b] = function(...) local r = orig(...); f(...); return r end
    else
        local orig = _G[a]
        _G[a] = function(...) local r = orig(...); f(...); return r end
    end
end

function makeButton(name)
    return {
        name = name,
        hidden = false,
        GetChannelName = function(self) return self.name end,
        IsHeader = function() return false end,
        Hide = function(self) self.hidden = true end,
    }
end

-- «клиент»: список отображаемых каналов (как его отдаёт GetChannelDisplayInfo)
DISPLAY = { "Общий", "nspyexch1h", "Торговля", "nspyexch2h", "ОборонаЛокальный", "nspyexch3h" }
ANCHORED = {}
LIST = { buttons = {} }
function LIST:ResetChannelButtonAnchors() self.buttons = {} end
function LIST:AnchorChannelButton(b) ANCHORED[#ANCHORED + 1] = b.name; self.buttons[#self.buttons + 1] = b end
function LIST:UpdateScrollBar() self.scrolled = (self.scrolled or 0) + 1 end
SELECTED = {}
function LIST:SetSelectedChannel(b) self.selectedChannelButton = b; SELECTED[#SELECTED + 1] = b.name end
ChannelListMixin = {}
function ChannelListMixin:Update()
    self.buttons = {}
    for i = 1, #DISPLAY do self.buttons[i] = makeButton(DISPLAY[i]) end
    -- клиент сам выбирает первый активный канал — это наш слот
    for i = 1, #self.buttons do
        if self.buttons[i].name == "nspyexch1h" then self.selectedChannelButton = self.buttons[i] end
    end
end
-- XML mixin="ChannelListMixin" КОПИРУЕТ методы в объект: у фрейма своя копия Update
LIST.Update = ChannelListMixin.Update

-- «клиент»: список настроек каналов (GetChannelList)
CHAT_CONFIG_CHANNEL_LIST = {}
function CreateChatChannelList(self)
    CHAT_CONFIG_CHANNEL_LIST = {
        { channelName = "nspyexch1h", text = "1.nspyexch1h" },
        { channelName = "Общий", text = "2.Общий" },
        { channelName = "Торговля", text = "3.Торговля" },
        { channelName = "nspyexch2h", text = "4.nspyexch2h" },
        { channelName = "ОборонаЛокальный", text = "5.ОборонаЛокальный" },
        { channelName = "nspyexch3h", text = "6.nspyexch3h" },
    }
end

function GetNumDisplayChannels() return #DISPLAY end
function GetChannelDisplayInfo(i) return DISPLAY[i] end
ChannelFrame = { ChannelList = LIST }
""" + block)

    def test_chat_frame_menu_drops_our_channels_and_keeps_others(self):
        g = self.lua.globals()
        self.assertTrue(bool(g.NspInstallChatMenuHooks()))
        g.LIST.Update(g.LIST)   # клиент перестроил список «Чаты»
        names = [str(b.name) for b in g.LIST.buttons.values()]
        self.assertEqual(["Общий", "Торговля", "ОборонаЛокальный"], names,
                         "в списке «Чаты» должны остаться только обычные каналы: %s" % names)
        self.assertEqual(1, int(g.LIST.scrolled), "полоса прокрутки не пересчитана")

    def test_hidden_buttons_really_hidden_and_reanchored(self):
        g = self.lua.globals()
        g.NspInstallChatMenuHooks()
        g.LIST.Update(g.LIST)
        self.assertEqual(["Общий", "Торговля", "ОборонаЛокальный"],
                         [str(x) for x in g.ANCHORED.values()],
                         "оставшиеся строки не переякорены заново — будет дыра")
        # мутация: без хука наши строки на месте
        self.lua.execute("NSP_CHAT_MENU_HOOKS = nil; Hooked = false")
        g.LIST.Update(g.LIST)  # хук уже вставлен в Update — поведение то же
        names = [str(b.name) for b in g.LIST.buttons.values()]
        self.assertNotIn("nspyexch1h", names)

    def test_chat_config_menu_drops_our_channels(self):
        g = self.lua.globals()
        g.NspInstallChatMenuHooks()
        g.CreateChatChannelList(None)
        got = [str(e.channelName) for e in g.CHAT_CONFIG_CHANNEL_LIST.values()]
        self.assertEqual(["Общий", "Торговля", "ОборонаЛокальный"], got,
                         "в «Параметрах → Каналы» остались наши: %s" % got)
        self.assertEqual(3, len(list(g.CHAT_CONFIG_CHANNEL_LIST.values())),
                         "хвост таблицы не подрезан — ipairs в клиенте остановится на дыре")

    def test_diagnostics_reports_our_channels_in_both_lists(self):
        g = self.lua.globals()
        got = str(g.NspChatUiDiag())
        self.assertIn("disp=6 ours=nspyexch1h,nspyexch2h,nspyexch3h", got)
        g.ChannelFrame.ChannelList.buttons = self.lua.table_from(
            [g.makeButton("Общий"), g.makeButton("nspyexch1h")])
        got = str(g.NspChatUiDiag())
        self.assertIn("cf=2/nspyexch1h", got)

    def test_selected_our_channel_switches_to_a_regular_one(self):
        g = self.lua.globals()
        g.NspInstallChatMenuHooks()
        g.LIST.Update(g.LIST)
        self.assertEqual("Общий", str(g.LIST.selectedChannelButton.name),
                         "выбор остался на скрытом нашем канале — справа виден его состав")
        self.assertEqual(["Общий"], [str(x) for x in g.SELECTED.values()])

    def test_frame_not_loaded_yet_hooks_the_mixin(self):
        """Если Blizzard_Channels догрузится позже — хук на миксине, копия получит его."""
        g = self.lua.globals()
        g.ChannelFrame = None
        self.assertTrue(bool(g.NspInstallChatMenuHooks()))
        g.LIST.Update = g.ChannelListMixin.Update   # фрейм создан позже из миксина
        g.LIST.Update(g.LIST)
        names = [str(b.name) for b in g.LIST.buttons.values()]
        self.assertEqual(["Общий", "Торговля", "ОборонаЛокальный"], names)

    def test_install_is_idempotent(self):
        g = self.lua.globals()
        g.NspInstallChatMenuHooks()
        first = int(g.HOOKS)
        g.NspInstallChatMenuHooks()
        self.assertEqual(first, int(g.HOOKS), "хуки ставятся дважды")


if __name__ == "__main__":
    unittest.main()
