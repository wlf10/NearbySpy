#!/usr/bin/env python3
"""Мир "?" дозаполняется новыми данными об игроке (04.12.2026, Lua 5.1).

Живой SV 04.12.2026: 2245 записей (21% базы) лежали под ключом «Имя-?» —
это записи канала, у которых ОТПРАВИТЕЛЬ не назвал свой мир (его
`PlayerRealm()` вернул "?"). Прежние миграции их намеренно не трогают:
"?" в такой записи — мир другого игрока, подставлять свой нельзя.

Правило, которое вводится здесь: как только по ТОМУ ЖЕ игроку приходит любое
новое наблюдение с настоящим миром (наша встреча, /who, чат, пакет пира),
запись переезжает под ключ «Имя-Мир» вместе со счётчиком встреч и снимком
экипировки, а «Имя-?» удаляется. Иначе в базе два игрока вместо одного, и
выгрузка на сайт видит обе строки.

Что держит этот файл (и ни одно из этого не проверяется фактом «ключ есть»):

  - запись ПЕРЕЕЗЖАЕТ (счётчик, времена, поля) — а не создаётся заново;
  - если запись с настоящим миром уже есть, дубль СЛИВАЕТСЯ (счётчики
    складываются, пустые поля добиваются, снимок — более свежий);
  - ключ кольца вытеснения переносится: иначе снимок переехавшей записи не
    вытесняется никогда (файл растёт без границы);
  - мир "?", пустое имя и запись без «?»-двойника ничего не ломают и не
    считаются «дозаполнением»;
  - вызов стоит в UpsertPlayer ДО чтения `db.players[key]` — иначе новая
    запись создаётся рядом, а старая остаётся сиротой;
  - сброс старых записей об ошибках одноразовый и не стирает НОВЫЕ ошибки;
  - потолок очереди обмена больше одной пачки /who.

Run: python tests/test_unknown_realm_fill.py
"""
from pathlib import Path
import re
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import REC_PRELUDE

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"

FILL_START = "function NspFillUnknownRealm(db, name, realm)"
FILL_END = "-- ── Реалм игрока: определение"
ERR_START = "-- Версия сброса «протухших» записей об ошибках."
ERR_END = "function NspPruneDebug(db)"


def fill_part(src: str) -> str:
    return src[src.index(FILL_START):src.index(FILL_END)]


def err_part(src: str) -> str:
    return src[src.index(ERR_START):src.index(ERR_END)]


DB_STUB = """
NOW = 1000000
db = { players = {}, debug = {}, gearRing = {} }
function NewPeer(key, name, extra)
    local data = { name = name, realm = "?", source = "peer",
                   peerRealm = "?", peerFrom = "Peer" }
    for k, v in pairs(extra or {}) do data[k] = v end
    local rec = NspNewPlayerRec(key, data, false, NOW)
    db.players[key] = rec
    return rec
end
"""


class UnknownRealmFillTests(unittest.TestCase):
    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(REC_PRELUDE)
        self.lua.execute(DB_STUB)
        self.lua.execute(fill_part(self.src))
        self.g = self.lua.globals()
        self.db = self.g["db"]
        self.fill = self.g["NspFillUnknownRealm"]

    def players(self):
        return self.db["players"]

    def keys(self):
        return sorted(self.players().keys())

    def test_move_keeps_counter_and_fields(self):
        """Переезд, а не пересоздание: счётчик встреч и место остаются."""
        self.lua.execute(
            'local r = NewPeer("Ann-?", "Ann", {class = "MAGE", level = 12, '
            'zone = "Stormwind", zoneId = 1519}); r.count = 4; r.peerAt = 900')
        self.assertEqual(1, self.fill(self.db, "Ann", "CAMWOW EU5 Realm 1 PvE"))
        self.assertEqual(["Ann-CAMWOW EU5 Realm 1 PvE"], self.keys())
        rec = self.players()["Ann-CAMWOW EU5 Realm 1 PvE"]
        self.assertEqual(4, rec["count"])
        self.assertEqual(12, rec["level"])
        self.assertEqual("MAGE", rec["class"])
        self.assertEqual("Stormwind", rec["zone"])
        self.assertEqual(1519, rec["zoneId"])
        self.assertEqual("CAMWOW EU5 Realm 1 PvE", rec["realm"])
        self.assertEqual(900, rec["peerAt"])
        self.assertEqual(1, self.db["debug"]["realmFilled"])

    def test_duplicate_merges_instead_of_overwriting(self):
        """Обе записи уже есть: счётчики складываются, пустые поля добиваются."""
        self.lua.execute(
            'local a = NewPeer("Ann-?", "Ann", {class = "MAGE", level = 12}); a.count = 4')
        self.lua.execute(
            'db.players["Ann-Home"] = NspNewPlayerRec("Ann-Home", '
            '{name = "Ann", realm = "Home", source = "who"}, true, NOW - 50)')
        self.lua.execute('db.players["Ann-Home"].count = 2')
        self.assertEqual(1, self.fill(self.db, "Ann", "Home"))
        self.assertEqual(["Ann-Home"], self.keys())
        rec = self.players()["Ann-Home"]
        # 2 своих встречи + 4 из канала; уровень добрался из peer-записи.
        self.assertEqual(6, rec["count"])
        self.assertEqual(12, rec["level"])
        self.assertEqual("MAGE", rec["class"])
        self.assertEqual("Home", rec["realm"])

    def test_newer_gear_wins_and_moves(self):
        """Снимок экипировки не теряется при слиянии — берётся свежий."""
        self.lua.execute(
            'local a = NewPeer("Ann-?", "Ann"); a.gear = {at = 200, ilvl = 20, '
            'ids = "1:1", slots = 1}')
        self.lua.execute(
            'db.players["Ann-Home"] = NspNewPlayerRec("Ann-Home", '
            '{name = "Ann", realm = "Home", source = "who"}, true, NOW - 50)')
        self.lua.execute('db.players["Ann-Home"].gear = {at = 100, ilvl = 10, '
                         'ids = "1:2", slots = 1}')
        self.fill(self.db, "Ann", "Home")
        gear = self.players()["Ann-Home"]["gear"]
        self.assertEqual(200, gear["at"])
        self.assertEqual(20, gear["ilvl"])

    def test_gear_ring_key_is_replaced(self):
        """Кольцо вытеснения ссылается на ключи — ключ обязан переехать."""
        self.lua.execute('NewPeer("Ann-?", "Ann"); NewPeer("Bob-?", "Bob")')
        self.lua.execute('db.gearRing = { "Bob-?", "Ann-?" }')
        self.fill(self.db, "Ann", "Home")
        ring = [self.db["gearRing"][i] for i in range(1, len(self.db["gearRing"]) + 1)]
        self.assertIn("Ann-Home", ring)
        self.assertNotIn("Ann-?", ring)
        self.assertIn("Bob-?", ring)

    def test_no_question_record_is_a_noop(self):
        """Нет «?»-двойника — ничего не происходит и счётчик не растёт."""
        self.lua.execute(
            'db.players["Ann-Home"] = NspNewPlayerRec("Ann-Home", '
            '{name = "Ann", realm = "Home", source = "who"}, true, NOW)')
        self.assertEqual(0, self.fill(self.db, "Ann", "Home"))
        self.assertEqual(["Ann-Home"], self.keys())
        self.assertIsNone(self.db["debug"]["realmFilled"])

    def test_unknown_realm_is_never_written(self):
        """Мир "?" или пустой — это не новые данные, дозаполнять нечем."""
        self.lua.execute('NewPeer("Ann-?", "Ann")')
        self.assertEqual(0, self.fill(self.db, "Ann", "?"))
        self.assertEqual(0, self.fill(self.db, "Ann", ""))
        self.assertEqual(["Ann-?"], self.keys())

    def test_call_sits_before_entry_lookup(self):
        """Вызов ДО `db.players[key]`: иначе создаётся дубль, а «?» остаётся сиротой.

        Сама функция объявлена НИЖЕ по файлу (как NspMigrateRealms и остальные
        миграции: главный чанк у потолка в 200 локалов), поэтому вызов обязан
        стоять под nil-проверкой — иначе вызов во время загрузки файла упал бы
        на «attempt to call global 'NspFillUnknownRealm' (a nil value)».
        """
        call = self.src.index("NspFillUnknownRealm(db, data.name, data.realm)")
        self.assertLess(call, self.src.index("local entry = db.players[key]"))
        self.assertIn("if NspFillUnknownRealm and", self.src)


class StaleErrorResetTests(unittest.TestCase):
    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(err_part(self.src))
        self.g = self.lua.globals()

    def test_old_snapshot_is_wiped_once(self):
        self.lua.execute(
            'db = { debug = { err = { nameplate = "boom" }, '
            'errAt = { nameplate = 1 }, errCount = { nameplate = 7 } } }')
        db = self.g["db"]
        self.assertEqual(1, self.g["NspClearStaleErrors"](db))
        self.assertIsNone(db["debug"]["err"])
        self.assertIsNone(db["debug"]["errAt"])
        self.assertIsNone(db["debug"]["errCount"])
        # errLast жил дольше счётчиков: в живом SV 08.12.2026 он показывал три
        # старые ошибки при пустом кольце, и «есть ли ошибки сейчас» по нему
        # ответить было нельзя
        self.assertIsNone(db["debug"]["errLast"],
                          "errLast не сброшен — старые ошибки не отличить от свежих")
        self.assertEqual(1, db["debug"]["errCleared"])

    def test_new_errors_survive_the_second_call(self):
        """Сброс одноразовый: иначе первая же новая ошибка стиралась бы входом."""
        self.lua.execute('db = { debug = { errCount = { old = 3 } } }')
        db = self.g["db"]
        clear = self.g["NspClearStaleErrors"]
        clear(db)
        db["debug"]["errCount"] = {"fresh": 1}
        self.assertEqual(0, clear(db))
        self.assertEqual(1, db["debug"]["errCount"]["fresh"])

    def test_call_is_wired_into_getdb_after_prune(self):
        prune = self.src.index("if NspPruneDebug then NspPruneDebug(db) end")
        call = self.src.index("if NspClearStaleErrors then NspClearStaleErrors(db) end")
        self.assertGreater(call, prune, "сброс обязан идти после prune")


class PeerQueueCapTests(unittest.TestCase):
    def test_cap_holds_one_who_reply(self):
        """/who отдаёт 50 новых записей за раз — потолок обязан их вмещать."""
        src = SOURCE.read_text(encoding="utf-8")
        m = re.search(r"^local PEER_QUEUE_MAX, PEER_TTL = (\d+), (\d+)", src, re.M)
        if m is None:
            self.fail("объявление потолка очереди не найдено")
        cap, ttl = int(m.group(1)), int(m.group(2))
        self.assertGreaterEqual(cap, 100, "потолок меньше двух пачек /who")
        self.assertGreater(ttl, 0)

    def test_cap_is_not_duplicated_in_comments_only(self):
        """Комментарии, называющие старый потолок, вводят в заблуждение."""
        src = SOURCE.read_text(encoding="utf-8")
        self.assertNotIn("PEER_QUEUE_MAX = 60", src)


if __name__ == "__main__":
    unittest.main(verbosity=2)
