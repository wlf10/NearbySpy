"""Код 7 при живом локально канале = сервер вход не подтвердил → нужен ВЫХОД и вход.

Живой SV 14.12.2026 14:15: `chanIdNow=3`, `chanMembers=38` — клиент считает, что
мы в канале; `chanNoticeN=0` — уведомления о входе от сервера не было;
`sendCode="7"`, `e7=2`, `batchIn=0` — отправка отбивается, приёма нет.

Прежний ре-вход звал только JoinPeerChannel, а тот на первом шаге видит
GetChannelName > 0 и возвращает "already": то есть не делал НИЧЕГО, и
подтверждение не могло появиться никогда. Нужен полный перецикл: Leave + Join.

Тест держит три вещи:
  - перецикл действительно выходит из канала (Leave вызывается);
  - вход выполняется отложенно, после выхода, а не в том же кадре;
  - спам запрещён: второй вызов сразу после первого ничего не делает.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = (Path(__file__).resolve().parents[1] / "NearbySpy.lua").read_text(encoding="utf-8")


def rejoin_block() -> str:
    start = SOURCE.index("function PeerRejoin()")
    end = SOURCE.index("local function JoinPeerChannel()", start)
    return SOURCE[start:end]


PRELUDE = """
PEER_NAME = "nearbyspya"
function PeerChannelName() return PEER_NAME end
peerStats = {}
NOW = 2000
function time() return NOW end
CALLS = {}
function LeaveChannelByName(n) CALLS[#CALLS + 1] = "leave:" .. n end
function JoinPeerChannel() CALLS[#CALLS + 1] = "join" end
function NspChanState()
    if type(NSP_CHAN) ~= "table" then NSP_CHAN = { log = {} } end
    return NSP_CHAN
end
function NspChanLog() end
function NspChanEnsure(force)
    CALLS[#CALLS + 1] = "ensure:" .. tostring(force)
    return true, "temp-chan"
end
function GetDB() return { peerEnabled = true, debug = {} } end
function DbgErr() end
function PeerDayKey() return 20802 end
-- таймер выполняет колбэк сразу: в тесте порядок вызовов и есть проверка
C_Timer = { After = function(delay, fn) CALLS[#CALLS + 1] = "after:" .. tostring(delay); fn() end }
"""


def run(second_call_after=None, sitting=None):
    """sitting — имя канала, в котором сидим (peerStats.chanName) ДО первого вызова;
    second_call_after — время (time()) для проверки троттлинга второго вызова."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    before = ""
    if sitting is not None:
        before += 'peerStats.chanName = "%s"\n' % sitting
    after = ""
    if second_call_after is not None:
        after = "NOW = %d\nlocal again = PeerRejoin()\nAGAIN = tostring(again)\n" % second_call_after
    chunk = (
        PRELUDE
        + rejoin_block()
        + before
        + "\nlocal first = PeerRejoin()\nFIRST = tostring(first)\n"
        + after
        + "\nreturn { calls = table.concat(CALLS, ','), first = FIRST,\n"
        + "  again = tostring(AGAIN), relogN = tostring(peerStats.relogN) }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("calls", "first", "again", "relogN")}


class PeerRejoinTest(unittest.TestCase):
    def test_leaves_then_joins(self):
        out = run()
        self.assertEqual(out["first"], "true", "перецикл не сработал: %s" % out)
        self.assertEqual(out["calls"],
                         "leave:nearbyspya,after:2,ensure:true",
                         "порядок должен быть leave → пауза → join: %s" % out)

    def test_new_day_leaves_the_old_channel_name(self):
        """Смена суток: выходим из канала, в котором сидели, а не из нового.

        Сценарий владельца 14.12.2026: зашёл в понедельник, играл два часа,
        начался вторник по UTC. PeerChannelName() в этот момент уже отдаёт
        вторничное имя, поэтому прежний код звал Leave(вторничное) — старый
        канал не отпускался и висел в списке каналов навсегда.
        """
        out = run(sitting="nspy111a")
        self.assertEqual(out["calls"], "leave:nspy111a,after:2,ensure:true",
                         "выход должен быть из канала, в котором сидели: %s" % out)

    def test_second_call_is_throttled(self):
        # сразу после первого (в пределах 30 с) — ничего не делаем
        out = run(second_call_after=2010)
        self.assertEqual(out["again"], "false", "троттлинг не работает: %s" % out)
        self.assertEqual(out["relogN"], "1", "счётчик перециклов не должен расти: %s" % out)

    def test_allowed_again_after_timeout(self):
        out = run(second_call_after=2040)
        self.assertEqual(out["again"], "true",
                         "через 40 с перецикл должен быть разрешён: %s" % out)
        self.assertEqual(out["relogN"], "2", "счётчик не вырос: %s" % out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
