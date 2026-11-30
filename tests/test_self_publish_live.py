"""Функциональный прогон публикации себя в настоящем Lua 5.1.

Тесты в test_self_publish.py смотрят на текст исходника — они ловят забытые
проверки, но не поведение. Здесь функции вырезаются из аддона и исполняются:
проверяем, что запись реально собирается, реально встаёт в очередь и что
троттлинг не блокирует рост уровня.
"""

import unittest

from lupa.lua51 import LuaRuntime

from test_self_publish import block

STUBS = """
NSP_SELF_GAP = 1800
peerQueue = {}
time = function() return NOW or 1000 end

-- Стабы клиента: аддон зовёт их через pcall, значения подменяем на ходу.
REALM = "CAMWOW EU5 Realm 1 PvE"
PLAYER_NAME, PLAYER_SURNAME = "Wolfy", "Fang"
PLAYER_CLASS, PLAYER_LEVEL, PLAYER_RACE, PLAYER_FACTION = "ROGUE", 7, "Scourge", "Horde"
ZONE, ZONE_ID = "Оргриммар", 1637

function PlayerRealm() return REALM end
function PlayerZone() return ZONE end
function PlayerZoneId() return ZONE_ID end
function UnitName(u) return PLAYER_NAME, PLAYER_SURNAME end
function UnitClass(u) return "Разбойник", PLAYER_CLASS end
function UnitLevel(u) return PLAYER_LEVEL end
function UnitRace(u) return "Нежить", PLAYER_RACE end
function UnitFactionGroup(u) return PLAYER_FACTION end

-- Настоящая QueuePeerNew живёт ниже по файлу как local, поэтому в срезе она
-- недоступна и вызывается как глобал. Стаб повторяет её контракт: положить в
-- очередь (и, как настоящая, не класть второй раз тот же ключ).
SENT = {}
function QueuePeerNew(db, data)
    local key = (db.game or "") .. "|" .. tostring(data.key)
        .. (data.isUpdate and ("|u|" .. tostring(data.level) .. "|" .. tostring(data.zoneId)) or "")
    if SENT[key] then return false end
    SENT[key] = true
    peerQueue[#peerQueue + 1] = data
    return true
end

function GetDB() return DB end
"""


class LiveRun(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        src = STUBS + "\n" + block("NspSelfData") + "\n" + block("NspPublishSelf")
        self.lua.execute(src)
        self.lua.execute("DB = {game = 'Forever'}")
        self.g = self.lua.globals()
        self.db = self.g["DB"]

    def call(self, name, *args, setup=""):
        if setup:
            self.lua.execute(setup)
        fn = self.g[name]
        return fn(*args)

    def test_snapshot_has_real_values(self):
        data = self.call("NspSelfData", self.db)
        self.assertEqual("Wolfy Fang", data["name"])
        self.assertEqual("CAMWOW EU5 Realm 1 PvE", data["realm"])
        self.assertEqual("ROGUE", data["class"])
        self.assertEqual(7, data["level"])
        self.assertEqual("Scourge", data["race"])
        self.assertEqual("Horde", data["faction"], "фракция потерялась — проверь UnitFactionGroup")
        self.assertEqual("Оргриммар", data["zone"])
        self.assertEqual(1637, data["zoneId"])
        self.assertEqual("self|Wolfy Fang", data["key"])

    def test_snapshot_is_nil_without_realm(self):
        data = self.call("NspSelfData", self.db, setup="REALM = '?'")
        self.assertIsNone(data, "без мира запись собираться не должна")

    def test_snapshot_is_nil_without_name(self):
        data = self.call("NspSelfData", self.db, setup="PLAYER_NAME = ''")
        self.assertIsNone(data)

    def test_publish_queues_self(self):
        db = self.db
        ok = self.call("NspPublishSelf", db, True)
        self.assertTrue(ok, "публикация не поставила запись в очередь")
        queue = self.g["peerQueue"]
        self.assertEqual(1, len(queue))
        self.assertEqual("Wolfy Fang", queue[1]["name"])
        self.assertEqual("CAMWOW EU5 Realm 1 PvE", queue[1]["realm"])
        self.assertEqual(1, db["selfSentN"])

    def test_second_call_is_throttled(self):
        db = self.db
        self.assertTrue(self.call("NspPublishSelf", db, True))
        self.assertFalse(self.call("NspPublishSelf", db, False),
                         "второй вызов должен упереться в троттлинг")

    def test_force_bypasses_throttle(self):
        """force обходит троттлинг: заметное изменение уходит сразу.

        Проверяем именно троттлинг, а не дедуп очереди: меняем зону, чтобы
        запись отличалась, и вызываем через секунду после первой.
        """
        db = self.db
        self.call("NspPublishSelf", db, True)
        self.lua.execute("ZONE = 'Дуротар'; ZONE_ID = 1638; NOW = 1001")
        self.assertTrue(self.call("NspPublishSelf", db, True),
                        "force не пробил троттлинг")
        # а без force тот же момент обязан упереться в троттлинг
        self.lua.execute("ZONE = 'Мулгор'; ZONE_ID = 1639")
        self.assertFalse(self.call("NspPublishSelf", db, False),
                         "троттлинг не работает: без force ушло сразу же")

    def test_level_growth_travels(self):
        """Главный сценарий: уровень вырос — запись уходит заново.

        Ключ дедупа включает уровень, поэтому QueuePeerNew не считает её
        повтором. Без isUpdate вторая запись не ушла бы до конца сессии.
        """
        db = self.db
        self.call("NspPublishSelf", db, True)
        self.lua.execute("PLAYER_LEVEL = 8")
        self.assertTrue(self.call("NspPublishSelf", db, True))
        queue = self.g["peerQueue"]
        self.assertEqual(2, len(queue), "новая запись с другим уровнем не встала в очередь")
        self.assertEqual(8, queue[2]["level"])

    def test_peer_disabled_sends_nothing(self):
        db = self.db
        db["peerEnabled"] = False
        self.assertFalse(self.call("NspPublishSelf", db, True))
        self.assertEqual(0, len(self.g["peerQueue"]))

    def test_counter_only_counts_real_queueing(self):
        """Если очередь отбила запись (дубль), счётчик не должен врать."""
        db = self.db
        self.call("NspPublishSelf", db, True)
        # тот же уровень и зона, но force — QueuePeerNew отобьёт как повтор
        self.assertFalse(self.call("NspPublishSelf", db, True),
                         "счётчик вырос на записи, которую очередь не приняла")
        self.assertEqual(1, db["selfSentN"])


if __name__ == "__main__":
    unittest.main()
