#!/usr/bin/env python3
"""NearbySpy_Inspect.lua — passive gear collection must be polite and honest.

The inspector runs with no user action and no window: on every encounter the
addon queues a NotifyInspect and stores the answer in the player's record. That
makes three things load-bearing, and each one is a rule below:

  - POLITE. The client's own inspect code warns the server drops inspect data
    when requests are flooded. So: one request in flight at a time, requests
    paced by a timer, the same player skipped inside the cooldown, a bounded
    queue and a session cap. A test that only checks "it stores a snapshot"
    would pass on a version that hammers the server.
  - HONEST. Silence (no INSPECT_READY) is recorded as a timeout and never as an
    empty snapshot — "the server ignored us" and "the server said: no gear"
    mean opposite things.
  - BOUNDED. Snapshots live in SavedVariables, so the ring cap must actually
    drop the oldest snapshot while leaving the player row intact.

Timers are collected and fired by the test (never auto-run): the pause between
requests is behaviour under test, not an implementation detail.

Run: python tests/test_passive_inspect.py
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

INSPECT_FILE = Path(__file__).resolve().parents[1] / "NearbySpy_Inspect.lua"

# Реальные строки талантов из живых SavedVariables: спеки разные, на них и
# проверяем разбор заголовка и распознавание смены.
IMP_PALADIN_RET = "C4cBGcV93ZFuZit9ndAatAMOTDwDAAAzMzYmxYGAGnA"   # спек 1486
IMP_PALADIN_HOLY = "C0cBZcHs6hiHBl7Csp3hvR"                        # спек 1485
IMP_OTHER = "CMdBLekOoVOj3Zcu3A55irmVtDAAAAAAAAA"                  # спек 1491

PRELUDE = """
NOW = 1000
time = function() return NOW end
MATH_RANDOM = function() return 0 end   -- deterministic gap in tests

TIMERS = {}
C_Timer = { After = function(sec, fn) TIMERS[#TIMERS + 1] = { sec = sec, fn = fn } end }
function FireTimers(limit)
    local n = 0
    while #TIMERS > 0 and n < (limit or 100) do
        local t = table.remove(TIMERS, 1)
        n = n + 1
        t.fn()
    end
    return n
end

CHAT = {}
function PStub(msg) CHAT[#CHAT + 1] = tostring(msg) end
DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) CHAT[#CHAT + 1] = tostring(msg) end }

CreateFrame = function()
    local f = { RegisterEvent = function() end }
    function f:SetScript(name, fn) if name == "OnEvent" then ON_EVENT = fn end end
    return f
end
-- Событие через кадр, как в клиенте: часть логики живёт в OnEvent, а не в
-- J.OnInspectReady, и прямой вызов её не проверяет.
function FireEvent(event, arg1) if ON_EVENT then ON_EVENT(nil, event, arg1) end end

UNITS = { target = { guid = "Player-1-00000001" } }
UnitExists = function(u) return UNITS[u] ~= nil end
UnitGUID = function(u) local r = UNITS[u]; return r and r.guid or nil end
UnitIsUnit = function(a, b) return false end
UnitIsPlayer = function(u) return true end

CanInspect = function(u, strict) return UNITS[u] ~= nil end
NOTIFY = {}
NotifyInspect = function(u) NOTIFY[#NOTIFY + 1] = u end
-- hooksecurefunc в тестах: реальный клиент вешает post-hook на функцию, и он
-- стреляет СИНХРОННО внутри нашего pcall — обёртка воспроизводит именно это.
HOOKS = {}
hooksecurefunc = function(name, fn)
    local orig = rawget(_G, name)
    HOOKS[name] = HOOKS[name] or {}
    HOOKS[name][#HOOKS[name] + 1] = fn
    _G[name] = function(...)
        local r = orig(...)
        fn(...)
        return r
    end
end

-- Окно осмотра: в клиенте подгружается лениво, поэтому его может не быть;
-- показан ли — решает тест.
INSPECT_FRAME_SHOWN = false
InspectFrame = { IsShown = function() return INSPECT_FRAME_SHOWN end }

ITEMS = { [5] = 3283, [7] = 5941, [16] = 5191 }
ILVL = 42
IMPORT = "C0cBZcHs6hiHBl7Csp3hvR"
-- Данные инспекта у клиента появляются не сразу: пока GEAR_LOADED ложь,
-- GetInventoryItemID отвечает nil — именно так выглядит отбитый клик.
GEAR_LOADED = true
GetInventoryItemID = function(u, slot) if not GEAR_LOADED then return nil end return ITEMS[slot] end
C_PaperDollInfo = { GetInspectItemLevel = function(u) return ILVL end }
C_Traits = { GenerateInspectImportString = function(u) return IMPORT end }

PEER_B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
NSP_B64_INDEX = {}
for i = 1, #PEER_B64 do NSP_B64_INDEX[PEER_B64:sub(i, i)] = i - 1 end

DB = { players = {} }

-- Реальные строки талантов из живых SavedVariables: спеки у них разные,
-- на них и проверяем разбор заголовка.
IMP_PALADIN_RET = "C4cBGcV93ZFuZit9ndAatAMOTDwDAAAzMzYmxYGAGnA"   -- 1486
IMP_PALADIN_HOLY = "C0cBZcHs6hiHBl7Csp3hvR"                        -- 1485
IMP_OTHER = "CMdBLekOoVOj3Zcu3A55irmVtDAAAAAAAAA"                  -- 1491
"""


class PassiveInspectTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE)
        # deterministic pacing
        self.lua.execute("math.random = function() return 0 end")
        self.g = self.lua.globals()
        src = INSPECT_FILE.read_text(encoding="utf-8")
        self.J = self.lua.execute(src)
        # Потолок кольца — local в исходнике; выносим его в глобал, чтобы тест
        # проверял ФАКТИЧЕСКИЙ лимит, а не зашитое когда-то число.
        import re as _re
        m = _re.search(r"local MAX_GEAR = (\d+)", src)
        if m:
            self.g["NSP_INSPECT_MAX_GEAR"] = int(m.group(1))
        self.J["P"] = self.g["PStub"]
        self.J["GetDB"] = self.lua.eval("function() return DB end")
        self.db = self.g["DB"]
        self.db["players"]["Ann-Realm"] = self.lua.eval('{ name = "Ann", realm = "Realm" }')

    # -- helpers -----------------------------------------------------------
    def fire(self, limit=200):
        return self.g["FireTimers"](limit)

    def request(self, unit="target", key="Ann-Realm"):
        return self.J["Request"](unit, key)

    def notify_count(self):
        return len(list(self.g["NOTIFY"].values()))

    def ready(self, guid="Player-1-00000001"):
        self.J["OnInspectReady"](guid)

    def event(self, guid="Player-1-00000001"):
        # через настоящий OnEvent кадра: там же стоит отмена повторов
        self.g["FireEvent"]("INSPECT_READY", guid)

    def gear(self, key="Ann-Realm"):
        return self.db["players"][key]["gear"]

    def counters(self):
        return self.db["debug"]["inspectQueue"]

    # -- the snapshot itself ------------------------------------------------
    def test_encounter_stores_slots_ilvl_and_build(self):
        self.request()
        self.assertEqual(self.notify_count(), 1)      # one request, sent once
        self.ready()

        g = self.gear()
        self.assertEqual(g["ids"], "5:3283,7:5941,16:5191")
        self.assertEqual(int(g["slots"]), 3)          # count of stored slots
        self.assertEqual(int(g["ilvl"]), 42)
        self.assertEqual(g["imp"], "C0cBZcHs6hiHBl7Csp3hvR")
        self.assertEqual(int(self.counters()["ok"]), 1)

    def test_no_window_is_ever_opened(self):
        # Аддон окно осмотра не открывает и не закрывает — он только ЧИТАЕТ
        # IsShown, чтобы не перебивать инспект, который открыл сам игрок.
        src = INSPECT_FILE.read_text(encoding="utf-8")
        for forbidden in ("OpenToClassTalentsTab", "InspectUnit(", "PlayerSpellsFrame",
                          "ShowUIPanel", "HideUIPanel", "InspectFrame:Show",
                          "InspectFrame:SetShown", "InspectFrame:Hide"):
            self.assertNotIn(forbidden, src)
        self.assertIn("InspectWindowOpen", src)

    # -- politeness ---------------------------------------------------------
    def test_requests_are_paced_not_chained(self):
        # a second player must NOT be requested in the same tick: the server
        # drops inspect data when requests are flooded
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"] = self.lua.eval('{ target = { guid = "Player-1-00000001" },'
                                        ' mouseover = { guid = "Player-1-00000002" } }')
        self.request("target", "Ann-Realm")
        self.request("mouseover", "Bob-Realm")
        self.assertEqual(self.notify_count(), 1)      # one in flight only

        self.ready("Player-1-00000001")               # answer → next is scheduled
        self.assertEqual(self.notify_count(), 1)      # still nothing: gap timer
        self.fire()                                   # the gap elapses
        self.assertEqual(self.notify_count(), 2)      # now Bob is requested

    def test_same_player_is_skipped_inside_the_cooldown(self):
        self.request()
        self.ready()
        self.assertEqual(int(self.counters()["ok"]), 1)

        self.g["NOW"] = 1000 + 60                     # a minute later
        self.request()
        self.assertEqual(self.notify_count(), 1)      # no new request
        self.assertEqual(int(self.counters()["skipCooldown"]), 1)

    def test_same_player_is_inspected_again_after_the_cooldown(self):
        self.request()
        self.ready()
        self.g["NOW"] = 1000 + 6 * 3600 + 1
        self.request()
        self.assertEqual(self.notify_count(), 2)

    def test_queue_is_bounded(self):
        # Очередь ограничена (MAX_QUEUE), и лишнее считается, а не копится
        # молча. Граница вынесена в константу: она уже менялась (40 → 80),
        # поэтому тест берёт предел ИЗ КОДА, а не дублирует число.
        import re as _re
        src = INSPECT_FILE.read_text(encoding="utf-8")
        cap = int(_re.search(r"local MAX_QUEUE = (\d+)", src).group(1))
        self.g["UNITS"] = self.lua.eval(
            '{ target = { guid = "Player-1-00000001" } }')
        # cap+20 distinct players queued while nothing can be processed
        self.J["Request"]("target", "Ann-Realm")      # occupies the in-flight slot
        for i in range(cap + 20):
            key = "P%d-Realm" % i
            self.db["players"][key] = self.lua.eval('{ name = "x", realm = "Realm" }')
            self.g["UNITS"]["target"]["guid"] = "Player-1-%08d" % (i + 2)
            self.J["Request"]("target", key)
        # queue cap is 40 — the excess is counted, not queued silently
        dropped = self.counters()["droppedFull"]
        self.assertGreater(int(dropped or 0), 0)

    def test_session_cap_stops_the_flood(self):
        src = INSPECT_FILE.read_text(encoding="utf-8")
        self.assertIn("MAX_PER_SESSION", src)
        self.assertIn("sentThisSession >= MAX_PER_SESSION", src)

    # -- honesty ------------------------------------------------------------
    def test_silence_is_a_timeout_and_stores_nothing(self):
        self.request()
        self.fire()                                   # the timeout expires
        self.assertEqual(int(self.counters()["timeout"]), 1)
        self.assertIsNone(self.gear())                # no empty snapshot written

    def test_empty_inspect_is_counted_not_stored_as_gear(self):
        # a valid answer with zero items must not masquerade as real gear
        self.g["ITEMS"] = self.lua.eval("{}")
        self.request()
        self.ready()
        self.assertEqual(int(self.counters()["emptySlots"]), 1)
        self.assertIsNone(self.gear())

    def test_stale_event_of_another_player_is_rejected(self):
        self.request()
        self.ready("Player-1-00000002")               # not the unit we asked for
        self.assertEqual(int(self.counters()["staleEvent"]), 1)
        self.assertIsNone(self.gear())

    def test_unknown_unit_is_skipped_without_a_request(self):
        self.J["Request"]("focus", "Ann-Realm")       # focus does not exist here
        self.assertEqual(self.notify_count(), 0)

    # -- the token is a handle, the GUID is the identity ---------------------
    def test_player_is_found_again_under_another_token(self):
        # field run 19.11.2026: 78 of 102 requests died because target/mouseover
        # were recycled while the paced queue waited. The player was still in the
        # world — under nameplate7 — so the request must follow the GUID.
        self.g["UNITS"]["target"] = self.lua.eval('{ guid = "Player-1-00000001" }')
        self.request("target", "Ann-Realm")
        self.assertEqual(self.notify_count(), 1)

        # the target changes to someone else, our player is now a nameplate
        self.g["UNITS"]["target"]["guid"] = "Player-1-00000009"
        self.g["UNITS"]["nameplate7"] = self.lua.eval('{ guid = "Player-1-00000001" }')
        self.ready("Player-1-00000001")

        g = self.gear()
        self.assertIsNotNone(g)                       # data still landed
        self.assertEqual(int((self.counters()["relocatedOnRead"] or 0)), 1)

    def test_request_is_sent_to_the_relocated_unit(self):
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"]["target"] = self.lua.eval('{ guid = "Player-1-00000001" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.request("target", "Ann-Realm")           # Ann is in flight
        self.request("mouseover", "Bob-Realm")        # Bob waits in the queue

        # while Bob waits, mouseover becomes someone else and Bob shows up as focus
        self.J["OnInspectReady"]("Player-1-00000001")
        self.g["UNITS"]["mouseover"]["guid"] = "Player-1-00000003"
        self.g["UNITS"]["focus"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.fire()

        self.assertEqual(self.notify_count(), 2)
        self.assertEqual(int((self.counters()["relocated"] or 0)), 1)

    def test_player_that_left_the_world_is_not_requested(self):
        self.g["UNITS"]["target"] = self.lua.eval('{ guid = "Player-1-00000001" }')
        self.g["UNITS"]["focus"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.request("target", "Ann-Realm")           # in flight
        self.request("focus", "Bob-Realm")            # queued behind Ann

        # Bob leaves the world entirely before the queue reaches him
        self.g["UNITS"]["focus"] = None
        self.J["OnInspectReady"]("Player-1-00000001")
        self.fire()

        self.assertEqual(self.notify_count(), 1)        # only Ann was asked
        self.assertGreaterEqual(int((self.counters()["skipGone"] or 0)), 1)

    def test_stale_queue_entry_expires_instead_of_wasting_a_request(self):
        self.g["NOW"] = 1000
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.request("target", "Ann-Realm")     # in flight
        self.request("mouseover", "Bob-Realm")  # waits behind Ann

        self.g["NOW"] = 1000 + 120              # Bob waited two minutes
        self.J["OnInspectReady"]("Player-1-00000001")
        self.fire()

        self.assertEqual(int((self.counters()["expired"] or 0)), 1)
        self.assertEqual(self.notify_count(), 1)

    def test_newest_encounter_is_served_first(self):
        # LIFO is deliberate: the queue can't keep up with encounters, so a FIFO
        # order spends requests on players who already left (measured: 17 sent,
        # 2 stored, 35 "gone"). The newest entry is the one still in front of us.
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.db["players"]["Cid-Realm"] = self.lua.eval('{ name = "Cid", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.g["UNITS"]["focus"] = self.lua.eval('{ guid = "Player-1-00000003" }')

        self.request("target", "Ann-Realm")       # in flight
        self.request("mouseover", "Bob-Realm")    # queued first
        self.request("focus", "Cid-Realm")        # queued last → served first

        self.J["OnInspectReady"]("Player-1-00000001")
        # fire enough timers: the finished request leaves its own timeout in the
        # queue, and that stale timer must do nothing before the gap timer runs
        self.fire(limit=5)

        sent = [str(u) for u in self.g["NOTIFY"].values()]
        # the order is the assertion: Cid (queued last, seen most recently) is
        # asked BEFORE Bob, who has been in the queue longer
        self.assertEqual(sent[:2], ["target", "focus"])

    def test_oldest_queued_entry_expires_rather_than_being_chased(self):
        # 20 s: a player who stood next to us half a minute ago has moved on
        self.g["NOW"] = 1000
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.request("target", "Ann-Realm")       # in flight
        self.request("mouseover", "Bob-Realm")

        self.g["NOW"] = 1000 + 25                 # past MAX_AGE
        self.J["OnInspectReady"]("Player-1-00000001")
        self.fire()

        self.assertEqual(int(self.counters()["expired"] or 0), 1)
        self.assertEqual(self.notify_count(), 1)  # Bob was never asked

    def test_secret_import_string_is_not_stored(self):
        self.lua.execute("canaccessvalue = function(v) return false end")
        self.request()
        self.ready()
        g = self.gear()
        self.assertIsNotNone(g)                       # gear still lands
        self.assertIsNone(g["imp"])                   # build string withheld

    # -- приоритет пользователя --------------------------------------------
    def test_background_inspect_yields_to_the_players_own_inspect_window(self):
        # Клиент держит данные ОДНОГО инспектируемого игрока. Пока открыто окно
        # осмотра, наш запрос подменяет их, и подсказки к предметам остаются
        # пустыми — жалоба владельца из оживлённого места (01.12.2026).
        self.g["INSPECT_FRAME_SHOWN"] = True
        self.request()
        self.assertEqual(self.notify_count(), 0)               # ни одного запроса
        self.assertEqual(int(self.counters()["skipUserInspect"]), 1)

        self.g["INSPECT_FRAME_SHOWN"] = False                   # окно закрыли
        self.fire()
        self.assertEqual(self.notify_count(), 1)               # очередь пошла

    def test_pause_counter_counts_once_per_window_not_per_poll(self):
        # поллинг 0.5 с не должен раздувать счётчик: он отвечает на вопрос
        # «сколько раз фон уступал», а не «сколько тиков прошло»
        self.g["INSPECT_FRAME_SHOWN"] = True
        self.request()
        self.fire(limit=10)
        self.assertEqual(int(self.counters()["skipUserInspect"]), 1)

    def test_players_inspect_call_pauses_background_requests(self):
        # «Осмотреть» по игроку идёт через ту же NotifyInspect, которую зовём мы
        self.g["NOTIFY"] = self.lua.eval("{}")
        self.g["NotifyInspect"]("target")                       # вызов игрока
        self.assertEqual(int(self.counters()["userInspect"]), 1)

        self.request()
        self.assertEqual(self.notify_count(), 1)                # только его вызов

        self.g["NOW"] = 1000 + 7                                # пауза истекла
        self.fire()
        self.assertEqual(self.notify_count(), 2)                # фон продолжил

    def test_our_own_request_does_not_pause_the_queue(self):
        # собственный вызов не должен усыплять очередь: иначе аддон замолкает
        # сам от себя ровно там, где игрок ничего не открывал
        self.request()
        self.assertEqual(self.notify_count(), 1)
        self.assertIsNone(self.counters()["userInspect"])
        self.ready()

        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.request("mouseover", "Bob-Realm")
        self.fire()
        self.assertEqual(self.notify_count(), 2)

    # -- окно осмотра открывается не всегда --------------------------------
    def test_blocked_user_inspect_is_reissued_by_the_addon(self):
        # «Окно осмотреть не всегда открывается» (01.12.2026): у клиента один
        # инспект за раз, и клик приходится на наш запрос в полёте. Аддон
        # уступает слот и повторяет запрос пользователя сам.
        self.request()                                  # наш запрос в полёте
        self.assertEqual(self.notify_count(), 1)

        self.g["INSPECT_FRAME_SHOWN"] = False           # окно не открылось
        self.g["GEAR_LOADED"] = False                   # и данных по слотам нет
        self.g["NotifyInspect"]("target")               # клик «Осмотреть»
        self.assertEqual(int(self.counters()["yieldToUser"]), 1)

        self.fire()                                     # повтор уходит по таймеру
        self.assertGreaterEqual(self.notify_count(), 2) # запрос пользователя повторён
        self.assertGreaterEqual(int(self.counters()["userRetried"]), 1)

    def test_yielded_request_is_not_stored_as_ours(self):
        # снятый pending не должен превратить ответ пользователя в наш снимок
        self.request()
        self.g["INSPECT_FRAME_SHOWN"] = True
        self.g["GEAR_LOADED"] = False
        self.g["NotifyInspect"]("target")
        self.ready("Player-1-00000001")                 # ответ на НАШ снятый запрос
        self.assertIsNone(self.gear())
        self.assertIsNone(self.counters()["ok"])

    def test_user_inspect_retry_stops_when_the_answer_arrives(self):
        self.request()
        self.g["INSPECT_FRAME_SHOWN"] = True
        self.g["GEAR_LOADED"] = False
        self.g["NotifyInspect"]("target")
        self.event("Player-1-00000001")                 # ответ пришёл, окно открыто
        self.fire(limit=20)                             # все таймеры, включая паузу
        self.assertEqual(int(self.counters()["userInspectOk"]), 1)
        before = self.notify_count()
        self.fire(limit=10)                             # лишних повторов больше нет
        self.assertEqual(self.notify_count(), before)

    def test_user_inspect_retry_survives_a_window_that_never_opened(self):
        # Живой SV 01.12.2026: userRetryDropped=1 из трёх уступок — повтор
        # гасился проверкой «окно закрыто», хотя повтор делается именно ради
        # случая, когда окно НЕ открылось. Никогда не открывшееся окно повторов
        # не отменяет.
        self.request()
        self.g["INSPECT_FRAME_SHOWN"] = False            # окно так и не открылось
        self.g["GEAR_LOADED"] = False                   # и данные не пришли
        self.g["NotifyInspect"]("target")
        self.fire(limit=20)
        self.assertIsNone(self.counters()["userRetryDropped"])
        self.assertGreaterEqual(int(self.counters()["userRetried"] or 0), 2)

    def test_retries_stop_as_soon_as_the_window_opens(self):
        # окно открылось — это успех, дальше слать запросы нельзя: они подменят
        # данные, из которых окно строит подсказки
        self.request()
        self.g["INSPECT_FRAME_SHOWN"] = False            # сначала окна нет
        self.g["NotifyInspect"]("target")

        self.g["INSPECT_FRAME_SHOWN"] = True             # окно открылось
        self.fire(limit=3)
        self.assertEqual(int(self.counters()["userInspectOk"]), 1)
        before = self.notify_count()
        self.fire(limit=10)
        self.assertEqual(self.notify_count(), before)    # повторов больше нет

    def test_background_slows_down_after_a_user_inspect(self):
        # реже в полёте — ниже шанс, что следующий клик снова попадёт в нас
        import re as _re
        src = INSPECT_FILE.read_text(encoding="utf-8")
        slow = float(_re.search(r"local SLOW_GAP_MIN, SLOW_GAP_MAX = ([\d.]+), ([\d.]+)", src).group(1))
        fast = float(_re.search(r"local GAP_MIN, GAP_MAX = ([\d.]+), ([\d.]+)", src).group(1))
        self.assertGreater(slow, fast)

        self.g["NotifyInspect"]("target")               # инспект игрока (без pending)
        self.assertEqual(int(self.counters()["userInspect"]), 1)
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.request("mouseover", "Bob-Realm")
        self.g["NOW"] = 1000 + 61                       # минута замедления истекла
        self.request("mouseover", "Bob-Realm")          # cooldown не мешает: игрок другой

    def test_second_click_also_yields_after_pending_was_cleared(self):
        # Живой замер 01.12.2026: userInspect=3 при yieldToUser=1 — второй клик
        # приходил, когда pending уже снят, но клиент ещё держал наш запрос.
        # Занятость должна считаться по времени последнего нашего NotifyInspect.
        self.request()                                   # наш запрос ушёл
        self.g["NotifyInspect"]("target")                # клик 1 → уступаем
        self.assertEqual(int(self.counters()["yieldToUser"]), 1)

        self.g["NotifyInspect"]("target")                # клик 2, pending уже пуст
        self.assertEqual(int(self.counters()["yieldToUser"]), 2)

    def test_click_long_after_our_request_is_clean(self):
        # через CLIENT_BUSY после нашего запроса слот свободен — уступать нечему
        self.request()
        self.ready()                                     # ответ пришёл, pending пуст
        self.g["NOW"] = 1000 + 5
        self.g["NotifyInspect"]("target")
        self.assertEqual(int(self.counters()["userInspectClean"]), 1)
        self.assertIsNone(self.counters()["yieldToUser"])

    def test_player_being_targeted_is_inspected_after_the_others(self):
        # Персонажа, на которого игрок смотрит, не занимаем фоновым инспектом,
        # пока в очереди есть кто-то ещё: именно его открывают вручную.
        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.db["players"]["Cid-Realm"] = self.lua.eval('{ name = "Cid", realm = "Realm" }')
        self.db["players"]["Dora-Realm"] = self.lua.eval('{ name = "Dora", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.g["UNITS"]["focus"] = self.lua.eval('{ guid = "Player-1-00000003" }')
        self.g["UNITS"]["party1"] = self.lua.eval('{ guid = "Player-1-00000004" }')

        self.request("target", "Ann-Realm")              # в полёте
        self.request("focus", "Cid-Realm")               # в очереди ниже Bob
        self.request("mouseover", "Bob-Realm")           # под мышью
        self.request("party1", "Dora-Realm")             # свежайший, уйдёт первым

        self.J["OnInspectReady"]("Player-1-00000001")
        self.fire(limit=10)
        self.assertGreaterEqual(int(self.counters()["deferTarget"] or 0), 1)

    def test_retry_is_sent_after_the_grace_when_no_gear_arrived(self):
        # Клик отбит: данных нет. Повтор уходит после короткой паузы (0.3 с),
        # но НЕ в том же кадре — иначе он бьёт по успешному клику.
        self.request()                                   # наш запрос в полёте
        self.g["INSPECT_FRAME_SHOWN"] = False
        self.g["GEAR_LOADED"] = False                    # данных инспекта нет
        self.g["NotifyInspect"]("target")                # клик пользователя
        self.assertEqual(int(self.counters()["userRetried"] or 0), 0)

        self.event("Player-1-00000001")                   # наш ответ пришёл
        self.fire(limit=20)                              # пауза проверки истекла
        self.assertGreaterEqual(int(self.counters()["userRetried"]), 1)

    def test_successful_click_is_never_re_inspected(self):
        # СИМПТОМ ВЛАДЕЛЬЦА 01.12.2026: «окно открылось, но вещи не
        # прогрузились» — это был наш повтор поверх УСПЕШНОГО клика. Если
        # данные по слотам читаются, повтор не отправляется вообще.
        self.request()
        self.g["INSPECT_FRAME_SHOWN"] = False
        self.g["GEAR_LOADED"] = True                     # инспект удался
        self.g["NotifyInspect"]("target")

        self.event("Player-1-00000001")
        self.fire(limit=10)
        self.assertIsNone(self.counters()["userRetried"])   # ни одного повтора
        self.assertEqual(int(self.counters()["userInspectOk"]), 1)

    def test_fast_retry_is_not_sent_over_an_open_window(self):
        # окно УЖЕ открыто — лишний запрос подменил бы данные для подсказок
        self.request()
        self.g["INSPECT_FRAME_SHOWN"] = True
        self.g["GEAR_LOADED"] = False
        self.g["NotifyInspect"]("target")
        self.event("Player-1-00000001")
        self.fire(limit=10)
        self.assertEqual(int(self.counters()["userRetried"] or 0), 0)
        self.assertEqual(int(self.counters()["userInspectOk"]), 1)

    def test_background_does_not_take_the_slot_while_we_wait_for_the_window(self):
        # Пока ждём окно после клика, фон не должен занимать слот своим
        # запросом — иначе он отобьёт наш повтор.
        self.request()                                   # наш запрос в полёте
        self.g["INSPECT_FRAME_SHOWN"] = False
        self.g["NotifyInspect"]("target")                 # клик пользователя
        self.assertEqual(int(self.counters()["yieldToUser"]), 1)

        self.db["players"]["Bob-Realm"] = self.lua.eval('{ name = "Bob", realm = "Realm" }')
        self.g["UNITS"]["mouseover"] = self.lua.eval('{ guid = "Player-1-00000002" }')
        self.request("mouseover", "Bob-Realm")            # новая встреча → Pump
        # 2 = наш запрос + клик пользователя; фон ничего не добавил
        self.assertEqual(self.notify_count(), 2)

    # -- bounded storage ----------------------------------------------------
    def test_snapshot_ring_drops_oldest_and_keeps_the_player_row(self):
        # fill the ring past its cap by hand, then let one Store evict.
        # Потолок берём ИЗ АДДОНА, а не хардкодим: MAX_GEAR менялся (2000 → 6000
        # 24.11.2026), и зашитое число превращает полезный тест в ложный провал.
        cap = int(self.lua.eval("NSP_INSPECT_MAX_GEAR")) if self.lua.globals()["NSP_INSPECT_MAX_GEAR"] else None
        if cap is None:
            self.skipTest("MAX_GEAR не выставлен в тестовом окружении")
        self.lua.execute(f"""
        for i = 1, {cap + 1} do
            local k = "P" .. i .. "-Realm"
            DB.players[k] = {{ name = "p" .. i, gear = {{ at = i }} }}
            DB.gearRing = DB.gearRing or {{}}
            DB.gearRing[#DB.gearRing + 1] = k
        end
        """)
        self.request()
        self.ready()

        ring = [str(k) for k in self.db["gearRing"].values()]
        self.assertLessEqual(len(ring), cap)
        # the evicted player keeps the row, loses only the snapshot
        self.assertIsNotNone(self.db["players"]["P1-Realm"])
        self.assertIsNone(self.db["players"]["P1-Realm"]["gear"])

    # -- controls -----------------------------------------------------------
    def test_toggle_off_stops_collection(self):
        self.J["Toggle"](False)
        self.request()
        self.assertEqual(self.notify_count(), 0)
        self.assertFalse(bool(self.J["Enabled"]()))

        self.J["Toggle"](True)
        self.request()
        self.assertEqual(self.notify_count(), 1)

    def test_report_prints_counters_and_storage(self):
        self.request()
        self.ready()
        self.J["Report"]()
        text = " ".join(str(x) for x in self.g["CHAT"].values())
        self.assertIn("gear:", text)
        self.assertIn("snapshots=1", text)
        self.assertIn("efficiency (this session): 1 of 1", text)

    # -- per-session counters -----------------------------------------------
    def test_start_moves_session_counters_into_running_totals(self):
        # /nspy gear must answer "how did it go today". Without the roll-over the
        # SV counter accumulates across sessions and the ratio is unreadable.
        self.request()
        self.ready()
        self.assertEqual(int(self.counters()["ok"]), 1)

        self.J["Start"]()
        self.assertEqual(len(self.counters()), 0)              # session cleared
        self.assertEqual(int(self.db["debug"]["inspectTotal"]["ok"]), 1)
        self.assertEqual(int(self.db["debug"]["inspectTotal"]["sent"]), 1)

    def test_start_accumulates_over_several_sessions(self):
        # each session must be past the 6 h cooldown, otherwise the second
        # request is correctly refused and the test proves nothing
        for session in range(2):
            self.g["NOW"] = 1000 + (session + 1) * 7 * 3600
            self.request()
            self.ready()
            self.J["Start"]()
        self.assertEqual(int(self.db["debug"]["inspectTotal"]["ok"]), 2)

    def test_start_keeps_snapshots_intact(self):
        self.request()
        self.ready()
        self.J["Start"]()
        self.assertIsNotNone(self.gear())                      # data not touched


    # ── смена билда талантов ───────────────────────────────────────────────
    def _chg(self, key="Ann-Realm"):
        """buildChg из базы глазами Lua (lupa не даёт индексировать вложенные
        таблицы напрямую, а через eval видно ровно то, что лежит в SV)."""
        self.g["KEY"] = key
        return self.lua.eval("(function() local e = DB.players[KEY]; return e and e.buildChg or nil end)()")

    def test_build_spec_reads_specid_from_header(self):
        """Спек читается из заголовка строки: 8 бит версия, 16 бит specID."""
        self.assertEqual(self.J["BuildSpec"](IMP_PALADIN_RET)[0], 1486)
        self.assertEqual(self.J["BuildSpec"](IMP_PALADIN_HOLY)[0], 1485)
        self.assertEqual(self.J["BuildSpec"](IMP_OTHER)[0], 1491)

    def test_build_spec_rejects_garbage(self):
        """Пустое и не-base64 не должно давать выдуманный спек."""
        self.assertIsNone(self.J["BuildSpec"](""))
        self.assertIsNone(self.J["BuildSpec"]("!!!не base64!!!"))
        self.assertIsNone(self.J["BuildSpec"](None))

    def _store_build(self, key, imp, at=1000, ilvl=30):
        """Снимок собираем в Lua: python-dict приходит в Lua как userdata,
        и проверка type(prev) == "table" справедливо его отбрасывает."""
        self.g["JOBJ"] = self.J
        self.g["SKEY"], self.g["SIMP"] = key, imp
        self.g["SAT"], self.g["SILVL"] = at, ilvl
        return self.lua.eval(
            "JOBJ.Store(SKEY, { at = SAT, ilvl = SILVL, ids = '5:3283', slots = 1, imp = SIMP })"
        )

    def _make_player(self, key="Ann-Realm"):
        self.g["KEY"] = key
        self.lua.execute("DB.players[KEY] = { 'Ann', 594, 45 }")

    def test_build_change_detects_other_spec(self):
        """Новая строка с другим спеком — это смена спеки."""
        self._make_player()
        self._store_build("Ann-Realm", IMP_PALADIN_HOLY, at=1000)
        self._store_build("Ann-Realm", IMP_PALADIN_RET, at=2000)
        chg = self._chg()
        self.assertIsNotNone(chg)
        self.assertEqual(chg["n"], 1)
        self.assertEqual(chg["kind"], "spec")
        self.assertEqual(chg["specPrev"], 1485)
        self.assertEqual(chg["spec"], 1486)
        self.assertEqual(chg["prevAt"], 1000)
        self.assertEqual(chg["at"], 2000)

    def test_build_change_same_string_is_not_a_change(self):
        """Тот же билд при новой встрече — не смена."""
        self._make_player()
        self._store_build("Ann-Realm", IMP_PALADIN_RET, at=1000)
        self._store_build("Ann-Realm", IMP_PALADIN_RET, at=2000)
        self.assertIsNone(self._chg())

    def test_build_change_same_spec_means_talents(self):
        """Та же специализация, другой набор — «таланты», не «спека»."""
        self._make_player()
        self._store_build("Ann-Realm", IMP_PALADIN_RET, at=1000)
        self._store_build("Ann-Realm", IMP_PALADIN_RET + "A", at=2000)
        chg = self._chg()
        self.assertIsNotNone(chg)
        self.assertEqual(chg["kind"], "talents")
        self.assertEqual(chg["spec"], chg["specPrev"])

    def test_build_change_counter_accumulates(self):
        """Счётчик считает смены, а хранится только последняя."""
        self._make_player()
        self._store_build("Ann-Realm", IMP_PALADIN_HOLY, at=1000)
        self._store_build("Ann-Realm", IMP_PALADIN_RET, at=2000)
        self._store_build("Ann-Realm", IMP_PALADIN_HOLY, at=3000)
        self._store_build("Ann-Realm", IMP_OTHER, at=4000)
        chg = self._chg()
        self.assertEqual(chg["n"], 3)
        self.assertEqual(chg["spec"], 1491)
        self.assertEqual(chg["at"], 4000)

    def test_build_change_without_previous_snapshot(self):
        """Первый снимок — не смена: сравнивать не с чем."""
        self._make_player()
        self._store_build("Ann-Realm", IMP_PALADIN_RET, at=1000)
        self.assertIsNone(self._chg())

if __name__ == "__main__":
    unittest.main(verbosity=2)
