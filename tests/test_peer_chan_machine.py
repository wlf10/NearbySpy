"""Машина состояния канала обмена (NSP_CHAN).

Одна точка, где решается «мы в канале? / пора ли войти ещё раз / что мешало».
До рефакторинга (15.12.2026) это решали пять мест по-разному (GetChannelName,
PeerListed, notice, sendCode, chanDay в памяти), и каждая поломка была про их
рассогласование.

Что держит файл:
  - успех pcall-входа — НЕ подтверждение: без notice сервера или кода 0
    попытка валится в NspChanDown, tries растёт, backoff 2/5/10/30/60;
  - подтверждение (notice / успешная отправка) поднимает joined и сбрасывает
    backoff; повторного входа нет;
  - смена суток UTC: выходим из вчерашнего канала и входим в сегодняшний;
  - фантомный id (GetChannelName > 0 при неподтверждённом входе): после
    неудачной попытки — Leave перед входом; после /reload (tries == 0) канал
    не трогаем, только принимаем как assume;
  - обратный отсчёт живёт в NSP_CHAN, а не в db.debug.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

MAIN = Path(__file__).resolve().parent.parent / "NearbySpy.lua"


def block_source():
    src = MAIN.read_text(encoding="utf-8")
    return src[src.index("function PeerJoinChannelNow(db, force"):
               src.index("function PeerLogChannel(what)")]


PRELUDE = """
PEER_NAME = "nspyg1ua"
PEER_CHANNEL_BASE = "nearbyspy"
PEER_CHANNEL_LEGACY = { "nearbyspydata" }
peerStats = { probeDone = true }
NSP_CHAN = { joined = false, tries = 0, nextTry = 0, log = {}, logN = 0, bootDone = true }
peerChatVisible = false
CHANNELS = {}
CALLS = {}
PENDING = {}
NOW = 5000
DB = { peerEnabled = true, debug = {}, debugMode = false }
function time() return NOW end
function GetServerTime() return 1797370000 end
function GetDB() return DB end
function PeerChannelName() return PEER_NAME end
function PeerChannelNames() return { PEER_NAME, "nspyexch2a", "nspyexch3a", "nspyexch4a" } end
function NspIsPermanentSlot(n) return n == (PEER_NAME == "nspyexcha") end
function NspJoinSlot(n)
    if NspIsPermanentSlot(n) and JoinPermanentChannel then return JoinPermanentChannel(n) end
    if JoinTemporaryChannel then return JoinTemporaryChannel(n) end
end
function PeerChannelBackupName() return "nspyexch2a" end
function PeerDayKey() return 20802 end
function GetChannelName(n) return CHANNELS[n] or 0 end
function JoinTemporaryChannel(n) CALLS[#CALLS + 1] = "temp-chan:" .. n; return 0 end
function JoinPermanentChannel(n) CALLS[#CALLS + 1] = "permanent:" .. n; return 0 end
function JoinChannelByName(n) CALLS[#CALLS + 1] = "by-name:" .. n; return 0 end
function GetChannelList() return end
function LeaveChannelByName(n) CHANNELS[n] = 0; CALLS[#CALLS + 1] = "leave:" .. n end
function InCombatLockdown() return false end
function PeerLeaveOldChannels() CALLS[#CALLS + 1] = "leave-old"; return {} end
function NspShowPeerChannel() return true end
function PeerSelfProbe() end
function DbgErr() end
function PeerListed() return false end
function PeerChanHeld() return nil end
C_Timer = { After = function(delay, fn) PENDING[#PENDING + 1] = { d = delay, f = fn } end }
"""


class Machine:
    def __init__(self, extra=""):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + extra + block_source())

    def run(self, code):
        return self.lua.execute(code)

    def ensure(self, force=False):
        ok, why = self.lua.execute("return NspChanEnsure(%s)" % ("true" if force else "false"))
        return bool(ok), str(why)

    def fire(self, delay):
        """Выполнить отложенный колбэк с заданной задержкой."""
        self.lua.execute("""
            local one
            for i, t in ipairs(PENDING) do
                if t.d == %d then one = t; table.remove(PENDING, i); break end
            end
            if one then one.f() end
        """ % delay)

    def calls(self):
        return [str(x) for x in self.lua.globals().CALLS.values()]

    def stats(self):
        g = self.lua.globals()
        return {k: str(g.peerStats[k]) for k in
                ("chanState", "chanWhy", "joinTries", "joinUnconfirmed", "chanName")}


class ChannelMachineTest(unittest.TestCase):
    def test_join_pcall_success_is_not_confirmation(self):
        """pcall-успех без подтверждения → down, попытка засчитана, backoff."""
        m = Machine()
        ok, why = m.ensure()
        self.assertTrue(ok, why)
        self.assertIn("temp-chan:nspyg1ua", m.calls())
        m.fire(3)                       # проверка подтверждения через 3 с
        st = m.stats()
        self.assertEqual(st["chanState"], "down",
                         "вход без подтверждения остался joined: %s" % st)
        self.assertEqual(st["joinTries"], "1", "попытка не засчитана: %s" % st)
        self.assertEqual(st["joinUnconfirmed"], "1", st)

    def test_confirmed_join_resets_backoff_and_does_not_rejoin(self):
        m = Machine()
        m.ensure()
        m.run("NspChanUp('notice')")
        m.fire(3)
        st = m.stats()
        self.assertEqual(st["chanState"], "joined", st)
        self.assertEqual(st["joinTries"], "0", "backoff не сброшен: %s" % st)
        calls = m.calls()
        ok, why = m.ensure()
        self.assertTrue(ok)
        self.assertEqual(why, "notice", "подтверждённый канал снова переподключают: %s" % st)
        self.assertEqual(m.calls(), calls, "лишний вход при живом подтверждённом канале")

    def test_up_by_send_also_cleans_old_channels(self):
        """Канал «поднялся» отправкой (up send) — старые всё равно убираются.

        Живой случай 16.12.2026: после /reload channel boot-wait -> up send,
        assume/join не было, NspChanAfterJoin не звался: nspy177a висел, а
        запасной nspy178a не создавался.
        """
        m = Machine()
        m.run("NspChanUp('send')")     # без ensure: канал «поднялся» отправкой
        self.assertIn("leave-old", m.calls(),
                      "при up send старые каналы не убраны: %s" % m.calls())

    def test_successful_send_counts_as_confirmation(self):
        """Код 0 при отправке поднимает joined и снимает backoff (как notice)."""
        m = Machine()
        m.ensure()
        m.run("NspChanUp('send')")
        m.fire(3)
        st = m.stats()
        self.assertEqual(st["chanState"], "joined", st)
        self.assertEqual(st["joinTries"], "0", "backoff не сброшен: %s" % st)

    def test_day_change_leaves_yesterday_channel_and_joins_today(self):
        m = Machine(extra='NSP_CHAN = { name = "nspyg1ta", joined = true, tries = 0, log = {}, bootDone = true }\n')
        m.ensure()
        calls = m.calls()
        self.assertIn("leave:nspyg1ta", calls,
                      "при смене суток не вышли из вчерашнего канала: %s" % calls)
        self.assertIn("temp-chan:nspyg1ua", calls,
                      "при смене суток не вошли в сегодняшний канал: %s" % calls)

    def test_phantom_id_after_failed_attempt_leaves_before_join(self):
        """После обрыва клиент отдаёт фантомный id: вход только после Leave."""
        m = Machine(extra='DB.peerSlotsTempReset = true\nCHANNELS["nspyg1ua"] = 1\n')
        m.run("NSP_CHAN = { joined = false, tries = 1, nextTry = 0, log = {}, bootDone = true }")
        m.ensure()
        calls = m.calls()
        self.assertIn("leave:nspyg1ua", calls,
                      "фантомный id не снят перед входом: %s" % calls)
        self.assertTrue(any(c.endswith(":nspyg1ua") and not c.startswith("leave:")
                            for c in calls), "входа после Leave не было: %s" % calls)

    def test_join_method_rotates_after_failed_attempts(self):
        """После неудачной попытки вход начинается со следующего способа.

        Живой SV 15.12.2026: joinVia=temp-chan, joinTried="temp-chan=0",
        chanNoticeN=0, sendCode=7 — temp-chan возвращает 0, а канала на сервере
        нет; перециклы долбили один и тот же temp и не помогали.
        """
        m = Machine(extra='DB.peerSlotsTempReset = true\nCHANNELS["nspyg1ua"] = 1\n')
        m.run("NSP_CHAN = { joined = false, tries = 1, nextTry = 0, log = {}, bootDone = true }")
        m.ensure()
        first = [c for c in m.calls() if c.endswith(":nspyg1ua") and not c.startswith("leave:")]
        self.assertTrue(first and first[0].startswith("by-name:"),
                        "со второй попытки вход должен начинаться с by-name: %s" % m.calls())
        m2 = Machine(extra='DB.peerSlotsTempReset = true\nCHANNELS["nspyg1ua"] = 1\n')
        m2.run("NSP_CHAN = { joined = false, tries = 2, nextTry = 0, log = {}, bootDone = true }")
        m2.ensure()
        first2 = [c for c in m2.calls() if c.endswith(":nspyg1ua") and not c.startswith("leave:")]
        self.assertTrue(first2 and first2[0].startswith("temp-chan:"),
                        "с третьей попытки вход должен начинаться с temp-chan: %s" % m2.calls())

    def test_phantom_id_after_reload_is_assumed_not_rejoined(self):
        """После /reload канал жив: не выходим и не входим заново."""
        m = Machine(extra='DB.peerSlotsTempReset = true\nCHANNELS["nspyg1ua"] = 1\n')
        ok, why = m.ensure()
        self.assertTrue(ok)
        self.assertEqual(why, "assume", "после /reload канал переподключают: %s" % why)
        enters = [c for c in m.calls() if c.endswith(":nspyg1ua")]
        self.assertEqual(enters, [], "после /reload с живым каналом входили заново: %s" % enters)
        # assume тоже должен убирать старые каналы (иначе старый висит в списке)
        self.assertIn("leave-old", m.calls(),
                      "после /reload старые каналы не покидаются: %s" % m.calls())

    def test_combat_holds_the_join(self):
        m = Machine(extra="function PeerChanHeld() return 'combat' end\n")
        ok, why = m.ensure()
        self.assertFalse(ok)
        self.assertEqual(why, "combat")
        self.assertEqual(m.calls(), [], "в бою канал трогали: %s" % m.calls())

    def test_backoff_grows_on_repeated_failures(self):
        m = Machine()
        m.ensure()
        m.fire(3)                        # no-confirm -> tries=1, backoff 2
        ok, why = m.ensure()
        self.assertFalse(ok, "backoff не удержал повторную попытку: %s" % why)
        self.assertEqual(why, "wait", why)
        m.run("NOW = NOW + 2")
        m.ensure()
        m.fire(3)                        # no-confirm -> tries=2, backoff 5
        m.run("NOW = NOW + 5")
        m.ensure()
        times = m.stats()["joinTries"]
        self.assertGreaterEqual(int(times), 2, "tries не растут: %s" % m.stats())

    def test_repeat_of_same_refusal_does_not_grow_backoff(self):
        """Повтор code7 при уже опущенном канале — не новая попытка.

        Очередь шлёт каждую секунду и получает 7; каждый отказ гнал tries до
        потолка, ставил nextTry=+60 с и вытеснял из кольца полезные переходы
        (SV 15.12.2026: chanLog = восемь строк "down code7" подряд).
        """
        m = Machine()
        m.run("NspChanDown('code7')")
        m.run("NspChanDown('code7')")
        m.run("NspChanDown('code7')")
        st = m.stats()
        self.assertEqual(st["joinTries"], "1",
                         "повтор того же отказа накрутил tries: %s" % st)
        log = str(m.lua.eval("table.concat(NSP_CHAN.log, ' | ')"))
        self.assertEqual(log.count("down code7"), 1,
                         "кольцо забито повторами отказа: %s" % log)
        # другой отказ — снова считается
        m.run("NspChanDown('no-confirm')")
        self.assertEqual(m.stats()["joinTries"], "2",
                         "новый отказ не засчитан: %s" % m.stats())

    def test_boot_pause_before_first_join(self):
        """После загрузки/перезагрузки UI первый вход отложен на паузу."""
        m = Machine(extra="NSP_CHAN = nil\n")
        ok, why = m.ensure()
        self.assertFalse(ok, "первый вход после загрузки не отложен: %s" % why)
        self.assertEqual(why, "boot")
        self.assertNotIn("temp-chan:nspyg1ua", m.calls(),
                         "вход сделан до паузы: %s" % m.calls())
        m.run("NOW = NOW + 5")       # пауза истекла
        m.fire(5)                    # таймер паузы — машина входит
        self.assertIn("temp-chan:nspyg1ua", m.calls(),
                      "после паузы входа не было: %s" % m.calls())

    def test_backup_channel_joins_after_a_pause(self):
        """Остальные два слота — не синхронно за активным, а через паузу."""
        m = Machine(extra='DB.peerSlotsTempReset = true\nCHANNELS["nspyg1ua"] = 1\n')
        m.ensure()                       # assume: активный уже есть
        self.assertNotIn("temp-chan:nspyexch2a", m.calls(),
                         "второй слот занят синхронно за активным: %s" % m.calls())
        m.run("NOW = NOW + 5")
        m.fire(5)                        # пауза истекла — входит в остальные слоты
        calls = m.calls()
        self.assertIn("temp-chan:nspyexch2a", calls, "второй слот не занят: %s" % calls)
        self.assertIn("temp-chan:nspyexch3a", calls, "третий слот не занят: %s" % calls)
        self.assertIn("temp-chan:nspyexch4a", calls, "четвёртый слот не занят: %s" % calls)

    def test_twelve_tries_marks_name_dead_and_switches_slot(self):
        """12 неудач по имени — оно «мёртвое» на 30 минут, машина уходит на другой слот."""
        m = Machine()
        for _ in range(12):
            m.ensure(force=True)
            m.fire(3)                  # no-confirm → NspChanDown
            m.run("NOW = NOW + 61")    # переждать backoff
        dead = m.lua.eval("(NSP_CHAN.dead and NSP_CHAN.dead[PEER_NAME]) or 0")
        self.assertTrue(int(dead) > 5000, "имя не помечено мёртвым: %s" % dead)
        log = str(m.lua.eval("table.concat(NSP_CHAN.log, ' | ')"))
        self.assertIn("switch", log, "переключение слота не записано: %s" % log)

    def test_active_slot_skips_dead_names(self):
        """NspChanActive() обходит мёртвые имена и возвращает живое."""
        m = Machine()
        self.assertEqual(str(m.lua.eval("NspChanActive()")), "nspyg1ua")
        m.run("NspChanMarkDead(PEER_NAME, 'code7', 1800)")
        self.assertEqual(str(m.lua.eval("NspChanActive()")), "nspyexch2a",
                         "после отказа первого имени активным стал не второй слот")
        m.run('NspChanMarkDead("nspyexch2a", "code7", 1800)')
        self.assertEqual(str(m.lua.eval("NspChanActive()")), "nspyexch3a")
        m.run("NOW = NOW + 3700")      # срок истёк — первый снова жив
        self.assertEqual(str(m.lua.eval("NspChanActive()")), "nspyg1ua")

    def test_data_slots_permanent_membership_reset_once(self):
        """Разовый сброс постоянного членства слотов данных (20.12.2026).

        Слоты nspyexch2/3 входили ПОСТОЯННЫМИ (JoinPermanentChannel) — клиент
        помнит это членство и держит их в меню «Чаты», хотя теперь входим temp.
        Один раз на установку выходим из слотов данных и входим заново.
        """
        m = Machine(extra='CHANNELS["nspyexch2a"] = 1\n')
        m.ensure(force=True)
        calls = m.calls()
        self.assertIn("leave:nspyexch2a", calls,
                      "слот данных не сброшен перед входом temp: %s" % calls)
        self.assertTrue(bool(m.lua.eval("DB.peerSlotsTempReset")),
                        "флаг разового сброса не выставлен в db")

    def test_log_keeps_last_transitions(self):
        m = Machine()
        m.ensure()
        m.fire(3)
        log = str(m.lua.eval("table.concat(NSP_CHAN.log, ' | ')"))
        self.assertIn("join", log, "кольцо переходов не пишет вход: %s" % log)
        self.assertIn("down", log, "кольцо переходов не пишет отказ: %s" % log)
        self.assertIn("no-confirm", log, log)

    def test_chan_state_lands_in_saved_variables(self):
        m = Machine()
        m.ensure()
        m.fire(3)
        sv = str(m.lua.eval("peerStats.chanState .. ' ' .. tostring(peerStats.chanWhy)"))
        self.assertIn("down", sv, "состояние машины не попало в peerStats: %s" % sv)
        self.assertIn("no-confirm", sv, sv)



class SelfProbeScheduledAfterJoinTest(unittest.TestCase):
    """Самопроверка Z0 планируется после входа (assume/join/up send).

    Раньше она стояла только в assume-ветке NspChanEnsure: после /reload
    подтверждение почти всегда приходит первым же send, assume не выполняется —
    и проба не запускалась вовсе (живой SV 21.12.2026: selfProbe со старым nonce).
    """

    EXTRA = """
peerStats.probeDone = nil
PROBES = 0
function PeerSelfProbe() PROBES = PROBES + 1; peerStats.probeDone = true end
"""

    def test_first_up_schedules_probe_once(self):
        m = Machine(self.EXTRA)
        m.run('NspChanUp("send")')
        m.fire(8)
        self.assertEqual(1, int(m.lua.globals().PROBES), "после входа проба не запустилась")
        m.run('NspChanUp("send")')
        m.fire(8)
        self.assertEqual(1, int(m.lua.globals().PROBES),
                         "проба должна идти один раз за сессию (probeDone)")

    def test_no_probe_timer_without_timer_api(self):
        m = Machine(self.EXTRA)
        m.run('C_Timer = nil')
        m.run('NspChanUp("send")')
        self.assertEqual(0, int(m.lua.globals().PROBES), "без C_Timer падать не должны")

class NoticeGuardTest(unittest.TestCase):
    """Сторож неподтверждённого входа (02.01.2027).

    «up send» (код возврата 0) поднимает joined, но отправка в разрушенный
    временный канал тоже отвечает 0 — сессия считает себя в канале, а сервер
    не прислал ни одного notice и чужие пакеты не приходят (живой SV
    02.01.2027: chanNoticeN=0, received=0, sent=81 за 15 минут)."""

    def test_guard_waits_grace_then_rejoins_without_notice(self):
        m = Machine()
        m.run("NspChanUp('send')")          # joined по коду отправки, notice не было
        ok, why = m.ensure()
        self.assertTrue(ok, why)
        self.assertNotIn("leave:nspyg1ua", m.calls(), "перецикл раньше срока")
        m.run("NOW = NOW + 130")
        ok, why = m.ensure()
        self.assertFalse(ok, why)
        self.assertEqual("notice-guard", why)
        self.assertIn("leave:nspyg1ua", m.calls(),
                      "сторож не сделал перецикл: %s" % m.calls())
        self.assertEqual(1, int(m.lua.globals().peerStats["noticeGuard"]))

    def test_guard_stays_quiet_when_notice_arrived(self):
        m = Machine()
        m.run("NspChanUp('notice')")
        m.run("NOW = NOW + 500")
        ok, why = m.ensure()
        self.assertTrue(ok, why)
        self.assertNotIn("leave:nspyg1ua", m.calls(),
                         "notice был — перецикл не нужен")

    def test_guard_counts_noticeN_even_without_noticeOk(self):
        """Счётчик noticeN (его пишет обработчик CHAT_MSG_CHANNEL_NOTICE) — оракул."""
        m = Machine()
        m.run("NspChanUp('send')")
        m.run("peerStats.noticeN = 2")
        m.run("NOW = NOW + 500")
        ok, why = m.ensure()
        self.assertTrue(ok, why)
        self.assertNotIn("leave:nspyg1ua", m.calls())

    def test_guard_stays_quiet_when_foreign_packet_arrived(self):
        m = Machine()
        m.run("NspChanUp('send')")
        m.run("peerStats.received = 3")
        m.run("NOW = NOW + 500")
        ok, why = m.ensure()
        self.assertTrue(ok, why)
        self.assertNotIn("leave:nspyg1ua", m.calls(),
                         "чужой пакет пришёл — канал точно живой")

    def test_guard_gives_up_after_max_rejoins(self):
        m = Machine()
        rejoins = 0
        for _ in range(4):
            m.run("NspChanUp('send')")
            m.ensure()                      # старт окна ожидания
            m.run("NOW = NOW + 130")
            _, why = m.ensure()
            if why == "notice-guard":
                rejoins += 1
        self.assertEqual(3, rejoins,
                         "сторож должен гнать перецикл не больше 3 раз за сессию")


if __name__ == "__main__":
    unittest.main(verbosity=2)
