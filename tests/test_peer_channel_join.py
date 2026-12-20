"""Вход в канал обмена: порядок вызовов и повторы — по образцу Mastercraft.

Что выяснилось 12.12.2026 на живом SV и на коде рабочего аддона:

  - `Self probe sent via addon (ch=6): true/7` — SendAddonMessage вернул код 7.
    Mastercraft (Network.lua) считает успехом только `ok and res == 0`, а 7 —
    отказом, после двух таких просит повторный вход. Мы считали успехом любой
    не-исключительный возврат, писали `sent` и не получали эха;
  - `channel` прыгал 6 → 5 → 1, в логе «Peer join retry» — вход не держался;
  - в этом клиенте Mastercraft входит через **JoinTemporaryChannel** и ждёт
    готовности чат-каналов до 12 попыток по 5 секунд, уважая бой и
    `C_ChatInfo.InChatMessagingLockdown`;
  - членство он проверяет ещё и по `GetChannelList()`, которая здесь отдаёт
    ПОТОК значений (id, имя, …), а не таблицу — мы звали её как функцию с
    таблицей и получали «no list».

Тесты поведенческие: срез настоящего блока входа исполняется в Lua 5.1.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"

PRELUDE = """
own = "nearbyspya"
function PeerFactionSuffix() return "a" end
calls = {}
db = {}
function time() return 1797029000 end
function PeerChannelName() return own end
CHANNELS = {}
function GetChannelName(n) return CHANNELS[n] or 0 end
function JoinTemporaryChannel(n) calls[#calls + 1] = "temp-chan:" .. n; return n, 101 end
function JoinPermanentChannel(n) calls[#calls + 1] = "permanent:" .. n; return n, 101 end
function JoinChannelByName(n) calls[#calls + 1] = "by-name:" .. n; return n, 101 end
"""


class ChannelJoinOrderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        src = MAIN.read_text(encoding="utf-8")
        # слот-хелперы (NspServiceChannel / NspIsPermanentSlot / NspJoinSlot):
        # от них зависит, какой способ входа идёт первым — служебный канал
        # nspyexch постоянный, слоты данных nspyexch1..3 временные
        slot_start = src.index("-- NspServiceChannel() — имя служебного")
        slot_end = src.index("-- PeerChannelName() — АКТИВНОЕ имя", slot_start)
        cls.block = ('NSP_CHAN_SLOTS = { "nspyexch1", "nspyexch2", "nspyexch3" }\n'
                     + 'NSP_SERVICE_CHANNEL = "nspyexch"\n'
                     + src[slot_start:slot_end]
                     + src[src.index("-- PeerListed(name)"):src.index("local function JoinPeerChannel()")])

    def run_join(self, extra=""):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE + extra)
        lua.execute(self.block)
        joined, why = lua.execute("return PeerJoinChannelNow(db)")
        calls = [str(x) for x in lua.globals().calls.values()]
        return bool(joined), str(why), calls, lua

    def test_temporary_channel_is_tried_first(self):
        """Временный канал первым (решение владельца 20.12.2026).

        Постоянный канал виден в меню клиента «Чаты» (Общий, Торговля, …),
        временного там нет — вернулись к temp ради чистого списка. Плата
        известна: temp исчезает, когда в нём никого; против этого три слота с
        ротацией и лимитом попыток.
        """
        joined, why, calls, _ = self.run_join()
        self.assertTrue(joined)
        self.assertEqual("temp-chan", why)
        self.assertEqual(["temp-chan:nearbyspya"], calls,
                         "первым должен идти JoinTemporaryChannel")

    def test_by_name_is_the_fallback_when_temp_is_missing(self):
        joined, why, calls, _ = self.run_join(extra="JoinTemporaryChannel = nil\n")
        self.assertTrue(joined)
        self.assertEqual("by-name", why)
        self.assertEqual(["by-name:nearbyspya"], calls)

    def test_permanent_channel_is_never_used(self):
        """JoinPermanentChannel не зовётся вовсе: он показывает канал в «Чатах»."""
        joined, why, calls, _ = self.run_join(
            extra="JoinTemporaryChannel = nil\nJoinChannelByName = nil\n")
        self.assertFalse(joined, "без temp и by-name входа быть не должно")
        self.assertEqual([], calls, "permanent вызывать нельзя: %s" % calls)

    def test_service_channel_is_joined_permanently(self):
        """Служебный nspyexch — постоянный (NspJoinSlot → JoinPermanentChannel),
        а данные идут через временные слоты nspyexch1..3."""
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE + "function PeerFactionSuffix() return 'a' end\n")
        lua.execute(self.block)
        svc = str(lua.eval("NspServiceChannel()"))
        self.assertEqual("nspyexcha", svc)
        lua.execute("calls = {}")
        lua.eval("NspJoinSlot('nspyexcha')")
        self.assertIn("permanent:nspyexcha",
                      [str(x) for x in lua.globals().calls.values()],
                      "служебный канал должен входить через JoinPermanentChannel")
        lua.execute("calls = {}")
        lua.eval("NspJoinSlot('nspyexch2a')")
        self.assertEqual(["temp-chan:nspyexch2a"],
                         [str(x) for x in lua.globals().calls.values()],
                         "слот данных должен входить временным")

    def test_data_slots_are_temporary(self):
        """Слоты данных 1..3 — временные (не видны в меню «Чаты»)."""
        joined, why, calls, _ = self.run_join(extra='own = "nspyexch2a"\n')
        self.assertTrue(joined)
        self.assertEqual("temp-chan", why)
        self.assertEqual(["temp-chan:nspyexch2a"], calls)

    def test_existing_membership_does_not_rejoin(self):
        joined, why, calls, _ = self.run_join(extra="CHANNELS['nearbyspya'] = 4\n")
        self.assertTrue(joined)
        self.assertEqual("already", why)
        self.assertEqual([], calls, "повторный вход при живом членстве")

    def test_listed_channel_counts_as_membership(self):
        """GetChannelList в этом клиенте отдаёт поток значений: id, имя, …"""
        joined, why, calls, _ = self.run_join(
            extra="function GetChannelList() return 7, 'nearbyspya', 1 end\n")
        self.assertTrue(joined)
        self.assertEqual("already", why)
        self.assertEqual([], calls)

    def test_combat_lockdown_blocks_the_join(self):
        joined, why, calls, _ = self.run_join(
            extra="function InCombatLockdown() return true end\n")
        self.assertFalse(joined)
        self.assertEqual("combat", why)
        self.assertEqual([], calls, "вход в бою клиент блокирует")

    def test_chat_lockdown_blocks_the_join(self):
        joined, why, calls, _ = self.run_join(extra="""
C_ChatInfo = { InChatMessagingLockdown = function() return true end }
""")
        self.assertFalse(joined)
        self.assertEqual("lockdown", why)
        self.assertEqual([], calls)

    def test_join_result_is_written_to_saved_variables(self):
        joined, why, calls, lua = self.run_join()
        peer_join = lua.globals().db["debug"]["peerJoin"]
        self.assertEqual("temp-chan", str(peer_join["via"]))
        self.assertTrue(bool(peer_join["ok"]))


class SendResultCodeTests(unittest.TestCase):
    """SendAddonMessage возвращает код: 0 — успех, 7 — отказ."""

    @classmethod
    def setUpClass(cls):
        cls.src = MAIN.read_text(encoding="utf-8")

    def test_non_zero_code_is_not_a_success(self):
        self.assertIn("code == 0", self.src,
                      "код возврата SendAddonMessage снова игнорируется")

    def test_codes_four_and_seven_are_refusals(self):
        """LayerSwap Send.note: 4 — refused, 7 — refused; 0 — единственный успех."""
        self.assertRegex(self.src, r"num == 4 or num == 7",
                         "коды 4/7 снова считаются успехом")

    def test_code_seven_asks_for_a_full_rejoin_cycle(self):
        """После кода 7 нужен ПОЛНЫЙ перецикл, а не просто Join.

        Живой SV 14.12.2026: chanIdNow=3, chanMembers=38 (локально «в канале»),
        chanNoticeN=0 (сервер вход не подтвердил), sendCode="7". Простой Join
        видит GetChannelName > 0 и возвращает "already" — то есть не делает
        ничего, и подтверждение не появляется никогда. Поэтому в блоке отказа
        обязан стоять PeerRejoin (leave + join).
        """
        i = self.src.index("num == 4 or num == 7")
        block = self.src[i:i + 900]
        self.assertIn("PeerRejoin", block,
                      "после отказов нет полного перецикла канала")
        self.assertIn("LeaveChannelByName", self.src[self.src.index("function PeerRejoin()"):],
                      "перецикл не выходит из канала — Join будет отброшен как already")

    def test_refusal_falls_back_to_whisper(self):
        """Mastercraft и LayerSwap уходят на шёпот аддон-сообщением — и мы тоже."""
        i = self.src.index("num == 4 or num == 7")
        block = self.src[i:i + 2600]
        self.assertIn('"WHISPER"', block,
                      "при отказе канала нет запасного транспорта шёпотом")
        self.assertIn("viaWhisper", block,
                      "отправка шёпотом не учитывается в счётчиках")

    def test_incoming_whisper_is_accepted(self):
        self.assertIn('chatType ~= "WHISPER"', self.src,
                      "входящие аддон-сообщения шёпотом отбрасываются")


if __name__ == "__main__":
    unittest.main()
