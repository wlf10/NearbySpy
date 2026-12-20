"""Переключение слотов обмена при отказе (code 7) — реально ли уходит отправка.

Вопрос владельца 20.12.2026: «что по ротации чата, если один не доступен?
переключение точно работает по отправке данных?»

Держит два правила:
  - при отказе активного слота (код 7) PeerWireSend пробует остальные слоты из
    PeerChannelNames() и при успехе пишет viaBackup/viaBackupName;
  - после того как имя помечено мёртвым (NspChanMarkDead), активное имя
    (NspChanActive → PeerChannelName) меняется, и выбор канала для отправки
    (GetChannelName(PeerChannelName())) даёт уже другой слот.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"
SRC = MAIN.read_text(encoding="utf-8")


def slice_between(start_mark: str, end_mark: str) -> str:
    i = SRC.index(start_mark)
    j = SRC.index(end_mark, i)
    return SRC[i:j]


def name_block() -> str:
    """NSP_CHAN_SLOTS, PeerChannelNames, PeerChannelName, PeerChannelBackupName."""
    return slice_between('NSP_CHAN_SLOTS = {', 'function PeerLeaveOldChannels()')


def machine_block() -> str:
    """NspChanState, NspChanActive, NspChanMarkDead."""
    return slice_between('function NspChanState()', 'function NspChanDown(why)')


def wire_block() -> str:
    """PeerWireSend — точка отправки."""
    return slice_between('function PeerWireSend(db, payload, channel)',
                         '-- PeerRegisterPrefix()')


PRELUDE = """
PEER_PREFIX = "NearbySpy"
NSP_CONST = { PEER_PREFIX = PEER_PREFIX }
peerStats = {}
NSP_CHAN = { joined = false, tries = 0, nextTry = 0, log = {}, logN = 0 }
CHANNEL_IDS = { nspyexcha = 2, nspyexch2a = 1, nspyexch3a = 3 }
SEND_CODE = { [2] = 7, [1] = 0, [3] = 0 }   -- активный слот отказывает, 2-й живой
SENT = {}
JOINED = false
DEAD = {}

function time() return 5000 end
function GetChannelName(name) return CHANNEL_IDS[name] or 0 end
function UnitFactionGroup() return "Alliance" end
function PeerFactionSuffix() return "a" end
function PeerRejoin() JOINED = true end
function PeerWhisperTargets() return {} end
function PeerChannelLegacy() return "nearbyspya" end
function PeerChanVersion() return "178" end
function NspChanDown(w) peerStats.chanDown = w end
function NspChanUp(w) peerStats.chanUp = w end
NSP_CHAN.dead = DEAD
C_ChatInfo = {
    SendAddonMessage = function(prefix, text, chatType, chan)
        SENT[#SENT + 1] = chan
        return SEND_CODE[chan] or 0
    end,
}
"""


class SlotFailoverTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        chunk = (PRELUDE + "\n" + name_block() + "\n" + machine_block() + "\n"
                 + wire_block()
                 + "\nDB = { peerEnabled = true, debug = {} }\n"
                 + "\nfunction SEND(p) return PeerWireSend(DB, p, GetChannelName(PeerChannelName())) end\n"
                 + "function ACTIVE() return PeerChannelName() end\n")
        self.lua.execute(chunk)

    def test_code7_on_active_slot_falls_back_to_next_slot(self):
        """Отказ активного слота (2) → отправка уходит во второй слот (id 1)."""
        g = self.lua.globals()
        ok = g.SEND("N7;x")
        self.assertTrue(bool(ok), "отправка не удалась даже на запасном слоте")
        self.assertEqual([2, 1], [int(x) for x in g.SENT.values()],
                         "фолбэк ушёл не в следующий слот: %s" % list(g.SENT.values()))
        self.assertEqual(1, int(g.peerStats["viaBackup"]))
        self.assertEqual("nspyexch2a", str(g.peerStats["viaBackupName"]))
        self.assertTrue(bool(g.JOINED), "при code 7 должен был сработать PeerRejoin")

    def test_dead_slot_is_skipped_by_active_channel(self):
        """Мёртвый слот не выбирается: PeerChannelName отдаёт следующий живой."""
        g = self.lua.globals()
        self.assertEqual("nspyexcha", str(g.ACTIVE()))
        g.NspChanMarkDead("nspyexcha", "code7", 1800)
        self.assertEqual("nspyexch2a", str(g.ACTIVE()),
                         "после отказа первого имя не переключилось")
        ok = g.SEND("N7;y")
        self.assertTrue(bool(ok))
        self.assertEqual([1], [int(x) for x in g.SENT.values()],
                         "отправка пошла не в живой слот: %s" % list(g.SENT.values()))

    def test_all_dead_still_picks_earliest_expiry(self):
        """Все три мёртвые — берём тот, у кого срок истекает раньше."""
        g = self.lua.globals()
        g.NspChanMarkDead("nspyexcha", "code7", 1800)
        g.NspChanMarkDead("nspyexch2a", "code7", 600)
        g.NspChanMarkDead("nspyexch3a", "code7", 1200)
        self.assertEqual("nspyexch2a", str(g.ACTIVE()))
        # exch2a тоже на 1800 → теперь раньше всех истекает exch3a (был 1200)
        g.NspChanMarkDead("nspyexch2a", "code7", 1800)
        self.assertEqual("nspyexch3a", str(g.ACTIVE()))

    def test_after_expiry_slot_comes_back(self):
        g = self.lua.globals()
        g.NspChanMarkDead("nspyexcha", "code7", 100)
        self.assertEqual("nspyexch2a", str(g.ACTIVE()))
        self.lua.execute("NOW = 5100")
        self.lua.execute("function time() return NOW end")
        self.assertEqual("nspyexcha", str(g.ACTIVE()),
                         "срок истёк, а слот так и не вернулся")


if __name__ == "__main__":
    unittest.main(verbosity=2)
