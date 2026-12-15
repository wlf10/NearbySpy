"""Вход в канал не считается состоявшимся без подтверждения сервера.

Живой SV 15.12.2026: `via=temp-chan` (pcall прошёл, JoinTemporaryChannel
вернул 0), а `chanIdNow=0`, `sendCode=7`, `chanList` без nspyg1ua — канала на
сервере нет больше часа. GetChannelName при этом отдаёт фантомный id=1, поэтому
«pcall не упал» и «id > 0» ничего не доказывают.

Что держит файл:
  - после успешного pcall-входа ставится отложенная проверка (3 с);
  - подтверждения нет (notice сервера / успешная отправка кодом 0) → попытка
    считается неудачной и вызывается перецикл PeerRejoin;
  - подтверждение есть → перецикла нет, счётчик неудач сброшен.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"

PRELUDE = """
PEER_NAME = "nspyg1ua"
PEER_CHANNEL_BASE = "nearbyspy"
PEER_CHANNEL_LEGACY = {}
peerStats = {}
peerChatVisible = false
CHANNELS = {}
CALLS = {}
PENDING = {}
REJOINS = 0
NOW = 5000
DB = { peerEnabled = true, debug = {}, debugMode = false }
function time() return NOW end
function GetDB() return DB end
function PeerChannelName() return PEER_NAME end
function PeerDayKey() return 20802 end
function GetChannelName(n) return CHANNELS[n] or 0 end
function JoinTemporaryChannel(n) CALLS[#CALLS + 1] = "temp-chan:" .. n; return 0 end
function JoinPermanentChannel(n) CALLS[#CALLS + 1] = "permanent:" .. n; return 0 end
function JoinChannelByName(n) CALLS[#CALLS + 1] = "by-name:" .. n; return 0 end
function GetChannelList() return end
function InCombatLockdown() return false end
function PeerLeaveOldChannels() return {} end
function NspShowPeerChannel() return true end
function PeerSelfProbe() end
function PeerLogChannel() end
function PeerSync() end
function DbgErr() end
function LeaveChannelByName(n) CALLS[#CALLS + 1] = "leave:" .. n end
C_Timer = { After = function(delay, fn) PENDING[#PENDING + 1] = { d = delay, f = fn } end }
function PeerListed() return false end
function PeerChanHeld() return nil end
"""


def run_with(join_block, confirmed):
    """Выполнить JoinPeerChannel и отложенные проверки.

    confirmed=True — до проверки выставляем peerStats.joinedAt (как после
    notice сервера или успешной отправки кодом 0).
    """
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE + join_block + "\nJoinPeerChannel()\n")
    if confirmed:
        lua.execute("peerStats.joinedAt = NOW\n")
    res = lua.execute("""
        for _, t in ipairs(PENDING) do
            if t.d == 3 then t.f() end
        end
        return {
            calls = table.concat(CALLS, ","),
            rejoins = tostring(peerStats.relogN or 0),
            left = tostring(peerStats.chanName or ""),
            tries = tostring(peerStats.joinTries or 0),
            unconfirmed = tostring(peerStats.joinUnconfirmed or 0),
        }
    """)
    return {k: str(res[k]) for k in ("calls", "rejoins", "tries", "unconfirmed", "left")}


class JoinConfirmTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        src = MAIN.read_text(encoding="utf-8")
        # PeerJoinChannelNow + PeerRejoin + JoinPeerChannel одним куском
        cls.block = src[src.index("function PeerJoinChannelNow(db, force)"):
                        src.index("function PeerLogChannel(what)")]

    def test_unconfirmed_join_schedules_rejoin(self):
        out = run_with(self.block, confirmed=False)
        self.assertIn("temp-chan:nspyg1ua", out["calls"])
        self.assertEqual(out["rejoins"], "1",
                         "вход без подтверждения не привёл к перециклу: %s" % out)
        self.assertEqual(out["tries"], "1", "счётчик неудач: %s" % out)
        self.assertEqual(out["unconfirmed"], "1", "счётчик неподтверждённых: %s" % out)

    def test_confirmed_join_is_left_alone(self):
        out = run_with(self.block, confirmed=True)
        self.assertEqual(out["rejoins"], "0",
                         "канал подтверждён — перецикл не нужен: %s" % out)
        self.assertEqual(out["tries"], "0", "счётчик неудач: %s" % out)

    def test_join_marks_the_moment_for_the_check(self):
        """Проверка сравнивает joinedAt с joinAt: момент входа обязан быть."""
        self.assertIn("peerStats.joinAt = time()", self.block,
                      "нет отметки времени входа — проверка не отличит подтверждение")


if __name__ == "__main__":
    unittest.main(verbosity=2)
