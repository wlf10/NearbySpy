"""Мир игрока: определение, установка и переиндексация записей (30.11.2026).

Почему это вообще проблема: в клиенте Forever `GetRealmName()` возвращает
ПУСТУЮ строку всегда. Проверено живым SavedVariables 30.11.2026:

    db.realm = nil (ключа нет вовсе — значит не появился ни за одну сессию)
    записей всего 10142, из них realm="?" — 5552:
        unit 1145 (все), guild 104 (все), chat 32 (все),
        peer 4271 (у отправителей та же болезнь)
    остальные 4590 записей канала — с настоящими мирами (CAMWOW EU4/5 ...)

Отсюда «вопросик» в каждой второй строке списка: `RealmBadge("?")` возвращал
"?" и он рисовался подписью мира.

Правила, которые эти тесты и стерегут:
  * мир НЕ выдумывается: автоопределение принимается только при совпадении с
    именем из снимка сайта (`NearbySpyData.games[game].realms`);
  * `?` у СВОИХ записей — «неизвестно, надо назвать» → переписывается;
  * `?` у записей канала — мир ДРУГОГО игрока → не трогается никогда;
  * смена мира переиндексирует ключи ("Имя-Мир") и сливает дубли;
  * `?` больше не рисуется значком мира в списке.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import LOCALE_FILE

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
LOCALE = LOCALE_FILE

REALM = "CAMWOW EU5 Realm 1 PvE"
OTHER = "CAMWOW EU4 Realm 6 PvP"


def cut(start: str, end: str) -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index(start):src.index(end)]


def realm_block() -> str:
    """Функции мира: список, зонд, автоопределение, установка."""
    return cut("NSP_KNOWN_REALMS = nil", "\n-- ── Чистка db.debug")


def player_realm_block() -> str:
    """PlayerRealm() вместе с её константами — как в файле, целиком."""
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("NSP_REALM_LAST = nil")
    end = src.index("-- zone by player name")
    return src[start:end]


def badge_block() -> str:
    return cut("function RealmBadge(realm)", "\nlocal function TacticalVisible")


SNAPSHOT = """
NearbySpyData = {
  generated = 1795987133,
  format = 2,
  games = {
    ["forever"] = {
      total = 162668,
      realms = {
        ["%s"] = { total = 52789 },
        ["%s"] = { total = 15096 },
      },
    },
  },
}
""" % (REALM, OTHER)


class RealmHarness(unittest.TestCase):
    """Общий стенд: NSP_REC с настоящей метатаблицей + блок функций мира."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        # Режем до NSP_LOCALE, а не до таблиц V3/V2: иначе в блок не попадут
        # NSP_REC.MT/New/IsPositional, setmetatable({}, nil) молча не сработает —
        # и тест будет проверять запись как СЛОВАРЬ, а не реальную позиционную
        # раскладку (на этом стенд уже попадался).
        loc = LOCALE.read_text(encoding="utf-8")
        self.lua.execute(loc[loc.index("NSP_REC = {"):loc.index("\nNSP_LOCALE = {")])
        self.lua.execute(SNAPSHOT)
        self.lua.execute("""
TestDB = { game = "forever", players = {}, gearRing = {}, debug = {} }
function GetDB() return TestDB end
EMPTY_REALM = ""
function GetRealmName() return EMPTY_REALM end
GETINFO_REALM = nil
function GetPlayerInfoByGUID(guid) return nil, nil, nil, nil, nil, "Wolfy", GETINFO_REALM end
function GetNormalizedRealmName() return nil end
function UnitGUID(unit) return "Player-1-00000001" end
INVALIDATED = 0
function NspRecentInvalidate() INVALIDATED = INVALIDATED + 1 end
        """)
        self.lua.execute(realm_block())
        self.lua.execute("""
local function NewRec(attrs)
    local rec = setmetatable({}, NSP_REC.MT)
    for k, v in pairs(attrs) do rec[k] = v end
    return rec
end
function AddPlayer(key, attrs)
    TestDB.players[key] = NewRec(attrs)
end
function T(d) return d end
        """)
        g = self.lua.globals()
        self.known = g["NspKnownRealms"]
        self.auto = g["NspAutoRealm"]
        self.setrealm = g["NspSetRealm"]
        self.add_raw = g["AddPlayer"]

    def player(self, key):
        return self.lua.globals()["TestDB"]["players"][key]

    def add(self, key, attrs):
        # Python-словарь приходит в Lua как userdata, и `pairs()` по нему не
        # работает: атрибуты обязаны быть настоящей Lua-таблицей.
        self.add_raw(key, self.lua.table_from(attrs))

    def keys(self):
        return sorted(str(k) for k in self.lua.globals()["TestDB"]["players"].keys())


class KnownRealmListTests(RealmHarness):
    """Список миров берётся из снимка сайта, а не из головы."""

    def test_realms_come_from_the_snapshot_and_are_sorted(self):
        got = [str(x) for x in self.known().values()]
        self.assertEqual(sorted([REALM, OTHER]), got)

    def test_missing_snapshot_gives_no_guesses(self):
        self.lua.execute("NearbySpyData = nil")
        self.assertEqual([], [str(x) for x in self.known().values()])


class AutoRealmTests(RealmHarness):
    """Автоопределение принимает только значение из списка миров."""

    def test_empty_client_api_is_not_a_realm(self):
        self.assertIsNone(self.auto(), "пустая строка не может стать миром")

    def test_value_outside_the_snapshot_is_rejected(self):
        # Клиент вернул что-то похожее на мир, но такого мира на сайте нет:
        # принять его значит создать записи с несуществующим ключом.
        self.lua.execute('GETINFO_REALM = "CAMWOW EU9 Realm 9 PvP"')
        self.assertIsNone(self.auto())

    def test_known_realm_from_client_api_is_accepted(self):
        self.lua.execute('GETINFO_REALM = "%s"' % REALM)
        self.assertEqual(REALM, str(self.auto()))

    def test_getrealmname_wins_when_it_returns_a_known_realm(self):
        self.lua.execute("""function GetRealmName() return "%s" end""" % OTHER)
        self.assertEqual(OTHER, str(self.auto()))


class PlayerRealmTests(RealmHarness):
    """PlayerRealm(): клиент → SV → автоопределение → "?"."""

    def setUp(self):
        super().setUp()
        # PlayerRealm — local: имя надо вынести наружу в ТОМ ЖЕ чанке, иначе
        # снаружи его нет вовсе.
        self.lua.execute(player_realm_block() + "\n_G.PlayerRealm = PlayerRealm\n")

    def test_unknown_realm_stays_a_question_mark(self):
        self.assertEqual("?", str(self.lua.execute("return PlayerRealm")()))

    def test_realm_saved_in_the_db_is_used(self):
        self.lua.execute('TestDB.realm = "%s"' % REALM)
        self.assertEqual(REALM, str(self.lua.execute("return PlayerRealm")()))

    def test_auto_detection_is_used_when_the_client_is_silent(self):
        # GetPlayerInfoByGUID отдаёт настоящий мир: именно этот путь и должен
        # спасти записи, когда GetRealmName() пуст.
        self.lua.execute('GETINFO_REALM = "%s"' % REALM)
        self.assertEqual(REALM, str(self.lua.execute("return PlayerRealm")()))


class SetRealmTests(RealmHarness):
    """Установка мира: свои записи переписываются, канал — нет."""

    def test_own_records_get_the_realm_and_are_rekeyed(self):
        self.add("Bob-?", {"name": "Bob", "realm": "?", "source": "unit", "level": 30})
        fixed, merged = self.setrealm(self.lua.globals()["TestDB"], REALM)
        self.assertEqual(1, int(fixed))
        self.assertEqual(0, int(merged))
        self.assertEqual(["Bob-" + REALM], self.keys())
        self.assertEqual(REALM, str(self.player("Bob-" + REALM)["realm"]))

    def test_peer_records_are_never_touched(self):
        # "?" у записи канала означает мир ДРУГОГО игрока: приписать ему наш —
        # соврать и в списке, и в выгрузке на сайт.
        self.add("Alice-?", {"name": "Alice", "realm": "?", "source": "peer", "level": 12})
        self.setrealm(self.lua.globals()["TestDB"], REALM)
        self.assertEqual(["Alice-?"], self.keys())

    def test_foreign_peer_realm_survives(self):
        self.add("Carl-" + OTHER, {"name": "Carl", "realm": OTHER, "source": "peer"})
        self.setrealm(self.lua.globals()["TestDB"], REALM)
        self.assertEqual(["Carl-" + OTHER], self.keys())

    def test_duplicates_are_merged_not_left_side_by_side(self):
        # Одна и та же встреча могла лежать дважды: под "Имя-?" и под
        # "Имя-Мир". После установки мира это обязан быть ОДИН игрок.
        self.add("Bob-?", {"name": "Bob", "realm": "?", "source": "unit",
                           "count": 2, "firstSeen": 100, "lastSeen": 300, "level": 30})
        self.add("Bob-" + REALM, {"name": "Bob", "realm": REALM, "source": "unit",
                                  "count": 5, "firstSeen": 50, "lastSeen": 200,
                                  "zone": "Elwynn"})
        fixed, merged = self.setrealm(self.lua.globals()["TestDB"], REALM)
        self.assertEqual(1, int(fixed))
        self.assertEqual(1, int(merged))
        self.assertEqual(["Bob-" + REALM], self.keys())
        rec = self.player("Bob-" + REALM)
        self.assertEqual(7, int(rec["count"]), "счётчики встреч должны сложиться")
        self.assertEqual(50, int(rec["firstSeen"]), "первая встреча — самая ранняя")
        self.assertEqual(300, int(rec["lastSeen"]), "последняя встреча — самая поздняя")
        self.assertEqual(30, int(rec["level"]), "пустое поле дозаполняется")
        self.assertEqual("Elwynn", str(rec["zone"]))

    def test_fresher_gear_wins_the_merge(self):
        self.add("Bob-?", {"name": "Bob", "realm": "?", "source": "unit",
                           "gear": self.lua.table_from({"at": 100, "ilvl": 40})})
        self.add("Bob-" + REALM, {"name": "Bob", "realm": REALM, "source": "unit",
                                  "gear": self.lua.table_from({"at": 500, "ilvl": 55})})
        self.setrealm(self.lua.globals()["TestDB"], REALM)
        rec = self.player("Bob-" + REALM)
        self.assertEqual(55, int(rec["gear"]["ilvl"]))

    def test_the_realm_is_saved_for_the_next_session(self):
        self.setrealm(self.lua.globals()["TestDB"], REALM)
        db = self.lua.globals()["TestDB"]
        self.assertEqual(REALM, str(db["realm"]))
        self.assertEqual(REALM, str(db["debug"]["realmSet"]))
        self.assertTrue(db["realmFixed"])

    def test_gear_ring_drops_dangling_keys(self):
        self.add("Bob-?", {"name": "Bob", "realm": "?", "source": "unit"})
        self.lua.execute('TestDB.gearRing = {"Bob-?", "Nobody-?"}')
        self.setrealm(self.lua.globals()["TestDB"], REALM)
        ring = [str(x) for x in self.lua.globals()["TestDB"]["gearRing"].values()]
        self.assertEqual([], ring, "после переиндексации старые ключи висят в пустоте")

    def test_whitespace_is_trimmed(self):
        self.setrealm(self.lua.globals()["TestDB"], "  %s  " % REALM)
        self.assertEqual(REALM, str(self.lua.globals()["TestDB"]["realm"]))

    def test_empty_name_is_refused(self):
        ok, why = self.setrealm(self.lua.globals()["TestDB"], "   ")
        self.assertIsNone(ok)
        self.assertEqual("bad", str(why))

    def test_absurdly_long_name_is_refused(self):
        ok, _ = self.setrealm(self.lua.globals()["TestDB"], "x" * 61)
        self.assertIsNone(ok)


class BadgeTests(RealmHarness):
    """Значок мира в списке: "?" больше не рисуется."""

    def setUp(self):
        super().setUp()
        self.lua.execute("INVALIDATED = 0")
        src = SOURCE.read_text(encoding="utf-8")
        bucket = src[src.index("function RealmBucket(realm)"):src.index("\n-- Compact realm name")]
        self.lua.execute("function PeerRealmTag(realm) return nil end")
        self.lua.execute("NSP_BUCKET_CACHE = nil")
        self.lua.execute(bucket)
        self.lua.execute(badge_block())
        self.badge = self.lua.globals()["RealmBadge"]

    def test_question_mark_draws_nothing(self):
        self.assertIsNone(self.badge("?"),
                          "значок вопроса в каждой второй строке читается как поломка")

    def test_empty_draws_nothing(self):
        self.assertIsNone(self.badge(""))

    def test_real_realm_still_gets_a_short_badge(self):
        got = str(self.badge(REALM))
        self.assertTrue(got, "настоящий мир обязан подписываться")
        self.assertNotIn("CAMWOW", got, "кластерный префикс в подписи не нужен")


class DispatcherTests(unittest.TestCase):
    """Строки, которые нельзя потерять в диспетчере команд."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")

    def test_realm_argument_keeps_its_case(self):
        # msg приводится к нижнему регистру, а имена миров регистрозависимы:
        # "camwow eu5 realm 1 pve" — не мир, и записать его значит сломать ключи.
        self.assertIn("local rawMsg = (msg or \"\")", self.src)
        self.assertIn('local arg = rawMsg:match("^[Rr][Ee][Aa][Ll][Mm]%s+(.+)$")', self.src)

    def test_index_selects_a_realm_from_the_list(self):
        self.assertIn("local idx = tonumber(arg)", self.src)
        self.assertIn("if idx and known[idx] then name = known[idx] end", self.src)

    def test_probe_reports_what_the_client_returns(self):
        self.assertIn('elseif string.lower(arg) == "probe" then', self.src)
        self.assertIn("NspRealmProbe()", self.src)

    def test_realm_is_not_in_the_help_list(self):
        # Справка — про команды игрока; настройка мира живёт в строке входа
        # ("realm: unknown (/nspy realm)") и не должна занимать её пункт.
        start = self.src.index("local HELP_COMMANDS = {")
        block = self.src[start:self.src.index("\n}", start)]
        self.assertNotIn('"realm"', block)


if __name__ == "__main__":
    unittest.main()
