"""Публикация пары «id мира + имя» в канал: поведение, а не текст.

Живой SV 30.11.2026 показал: `sidOut` отсутствовал вовсе, хотя мир и id были
известны. Причина — на входе в мир канал ещё не подключён, а повтор шёл раз в
300 с, тогда как заход длился минуту. Здесь проверяется новое правило:

  • неудачная попытка (канал не подключён) повторяется через NSP_SID_RETRY;
  • успешная — только через NSP_SID_GAP, то есть heartbeat раз в 5 минут;
  • force обходит оба интервала.

Тест вырезает настоящую функцию из NearbySpy.lua и исполняет её в Lua 5.1 —
подменён только клиентский API, логика своя.
"""

from pathlib import Path

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1] / "NearbySpy.lua"


def cut_function(src: str, name: str) -> str:
    """Вырезать функцию по имени до строки `end` на нулевом отступе."""
    start = src.index("function " + name)
    rest = src[start:]
    idx = rest.index("\nend\n")
    return rest[: idx + 5]


class SidPublish:
    """Песочница: настоящая NspPublishRealmSid + подменённый клиент."""

    def __init__(self, channel_id: int = 7, now: int = 1000):
        src = ADDON.read_text(encoding="utf-8")

        prelude = src[
            src.index("\nNSP_SID_GAP = 300\n") + 1 : src.index("function NspPublishRealmSid")
        ]
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(
            """
            NSP_CONST = { SID_PREFIX = "NearbySpySID" }
            sent = {}
            CHANNEL_ID = %d
            NOW = %d
            function time() return NOW end
            function GetChannelName(name) return CHANNEL_ID end
            function PeerChannelName() return "nearbyspyh" end
            function UnitGUID(unit) return "Player-6855-00AB48A0" end
            C_ChatInfo = {}
            function C_ChatInfo.SendAddonMessage(prefix, payload, kind, ch)
                sent[#sent + 1] = { prefix = prefix, payload = payload, ch = ch }
                return true
            end
            """
            % (channel_id, now)
        )
        # зависимости функции — те же имена, что в аддоне
        self.lua.execute(
            """
            function NspRealmId(guid)
                if type(guid) ~= "string" then return nil end
                return guid:match("^Player%-(%d+)%-")
            end
            function NspMyRealmId()
                if type(UnitGUID) ~= "function" then return nil end
                local ok, guid = pcall(UnitGUID, "player")
                if not ok then return nil end
                return NspRealmId(guid)
            end
            function NspRealmKnown(name)
                return name == "CAMWOW EU5 Realm 1 PvE"
            end
            """
        )
        self.lua.execute(prelude)
        self.lua.execute(cut_function(src, "NspPublishRealmSid"))
        self.db = self.lua.eval(
            '{ realm = "CAMWOW EU5 Realm 1 PvE", peerEnabled = true, debug = {} }'
        )

    def publish(self, force: bool = False, now: int | None = None) -> bool:
        if now is not None:
            self.lua.execute(f"NOW = {now}")
        return bool(self.lua.eval("NspPublishRealmSid")(self.db, force))

    @property
    def sent(self):
        return len(list(self.lua.globals().sent.values()))


class TestRetry:
    def test_publishes_when_channel_is_ready(self):
        box = SidPublish()
        assert box.publish(force=True) is True
        assert box.sent == 1
        msg = box.lua.globals().sent[1]
        assert msg["prefix"] == "NearbySpySID"
        assert msg["payload"] == "R1;6855;CAMWOW EU5 Realm 1 PvE"

    def test_failed_attempt_is_retried_quickly(self):
        """Главный сценарий: канал подключился позже — пара всё равно уйдёт.

        Раньше ожидание было 300 с, и в коротком заходе пара не уходила вовсе.
        """
        box = SidPublish(channel_id=0)
        assert box.publish(force=True) is False, "без канала публиковать нельзя"
        assert box.sent == 0
        assert box.db["sidTryAt"] == 1000

        # канал подключился через 15 с — пара должна уйти
        box.lua.execute("CHANNEL_ID = 7")
        assert box.publish(now=1015) is True
        assert box.sent == 1

    def test_failure_is_not_hammered(self):
        """Между попытками выдерживается NSP_SID_RETRY, а не каждый тик."""
        box = SidPublish(channel_id=0)
        assert box.publish(force=True) is False
        assert box.publish(now=1005) is False, "через 5 с повторять рано"
        assert box.publish(now=1015) is False, "канал всё ещё закрыт"
        # попытка была: sidTryAt сдвинулся
        assert box.db["sidTryAt"] == 1015

    def test_success_backs_off_to_heartbeat(self):
        box = SidPublish()
        assert box.publish(force=True) is True
        assert box.sent == 1
        assert box.publish(now=1010) is False, "после успеха частый повтор не нужен"
        assert box.sent == 1
        assert box.publish(now=1301) is True, "heartbeat раз в 5 минут"
        assert box.sent == 2

    def test_force_ignores_both_intervals(self):
        box = SidPublish()
        assert box.publish(force=True, now=1000) is True
        assert box.publish(force=True, now=1001) is True
        assert box.sent == 2


class TestSilence:
    def test_no_realm_no_publish(self):
        box = SidPublish()
        box.db["realm"] = ""
        assert box.publish(force=True) is False
        assert box.sent == 0

    def test_unknown_realm_name_no_publish(self):
        """Чужое имя мира не должно разъехаться по базе соседей."""
        box = SidPublish()
        box.db["realm"] = "Some Fake Realm"
        assert box.publish(force=True) is False
        assert box.sent == 0

    def test_question_mark_realm_no_publish(self):
        box = SidPublish()
        box.db["realm"] = "?"
        assert box.publish(force=True) is False
        assert box.sent == 0

    def test_sharing_off_no_publish(self):
        box = SidPublish()
        box.db["peerEnabled"] = False
        assert box.publish(force=True) is False
        assert box.sent == 0

    def test_no_sid_no_publish(self):
        box = SidPublish()
        box.lua.execute("function UnitGUID(unit) return nil end")
        assert box.publish(force=True) is False
        assert box.sent == 0
