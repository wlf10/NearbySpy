"""Карта «id мира -> имя мира»: свой мир по GUID, приём пар от соседей.

Клиент отдаёт имя мира только для ЧУЖИХ игроков, поэтому имя своего мира
приходится получать косвенно: GUID персонажа всегда содержит id мира
("Player-6855-00AB48A0" -> 6855), и клиент, который имя знает, публикует пару.
Эти тесты держат три вещи, которые легко сломать незаметно:
  1) id берётся именно из GUID, а не из чего попало;
  2) пару принимаем только с настоящим именем мира (сверка со снимком);
  3) чужой id не подменяет наш мир.
"""

from __future__ import annotations

import re
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "NearbySpy.lua"
SNAPSHOT = ROOT / "NearbySpy_Data" / "NearbySpyData.lua"

MY_SID = "6855"
MY_REALM = "CAMWOW EU5 Realm 1 PvE"
OTHER_SID = "6937"
OTHER_REALM = "CAMWOW EU4 Realm 6 PvP"


def block() -> str:
    """Код карты целиком — от заголовка до публикации включительно."""
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("-- ── Карта «id мира -> имя мира»")
    end = src.index("-- ── Чистка db.debug", start)
    return src[start:end]


class RealmMapTests(unittest.TestCase):
    def build(self, guid: str = "Player-6855-00AB48A0", realms: list[str] | None = None):
        lua = LuaRuntime(unpack_returned_tuples=True)
        g = lua.globals()
        lua.execute("""
            NSP_CONST = { PEER_PREFIX = "NearbySpy", SID_PREFIX = "NearbySpySID" }
            SENT = {}
            C_ChatInfo = { SendAddonMessage = function(prefix, text, kind, ch)
                SENT[#SENT+1] = prefix .. "|" .. text
                return true
            end }
            function GetChannelName() return 5 end
            function PeerChannelName() return "nearbyspyh" end
            function UnitGUID() return %r end
            function time() return 1000000 end
        """ % guid)
        # Настоящий список миров из снимка сайта — та же сверка, что в игре.
        names = sorted(set(re.findall(r'"(CAMWOW[^"]*)"', SNAPSHOT.read_text(encoding="utf-8"))))
        if realms is not None:
            names = realms
        g["KEEP"] = lua.table_from(names)
        lua.execute("function NspKnownRealms() return KEEP end")
        lua.execute(block())
        return lua, g

    # ── id мира из GUID ────────────────────────────────────────────────────
    def test_realm_id_comes_from_guid(self):
        lua, g = self.build()
        self.assertEqual(MY_SID, str(g["NspMyRealmId"]()))

    def test_realm_id_rejects_other_formats(self):
        lua, g = self.build()
        rid = g["NspRealmId"]
        for bad in ("", "Wolfy", "Pet-6855-00AB48A0", "Player-abc-def", None):
            self.assertIsNone(rid(bad), f"{bad!r} не должен давать id мира")

    def test_realm_id_prefers_leading_number(self):
        lua, g = self.build()
        self.assertEqual("123", str(g["NspRealmId"]("Player-123-456-789")))

    # ── приём пары ─────────────────────────────────────────────────────────
    def test_accepts_pair_for_own_realm_id(self):
        lua, g = self.build()
        db = lua.table_from({})
        ok = g["NspAcceptRealmSid"](db, f"R1;{MY_SID};{MY_REALM}")
        self.assertTrue(ok)
        self.assertEqual(MY_REALM, str(db["realmBySid"][MY_SID]))

    def test_pair_of_another_realm_does_not_set_our_realm(self):
        lua, g = self.build()
        db = lua.table_from({})
        g["NspAcceptRealmSid"](db, f"R1;{OTHER_SID};{OTHER_REALM}")
        self.assertEqual(OTHER_REALM, str(db["realmBySid"][OTHER_SID]))
        self.assertIsNone(db["realm"], "чужой id не должен ставить нам мир")

    def test_pair_with_invented_realm_is_rejected(self):
        lua, g = self.build()
        db = lua.table_from({})
        self.assertFalse(g["NspAcceptRealmSid"](db, f"R1;{MY_SID};CAMWOW EU9 Realm 99 PvE"),
                         "имя вне снимка обязано отбрасываться")
        self.assertIsNone(db["realmBySid"])

    def test_garbage_lines_are_ignored(self):
        lua, g = self.build()
        db = lua.table_from({})
        for bad in ("", "R1", "R1;", "R1;abc;CAMWOW EU5 Realm 1 PvE", "X9;6855;" + MY_REALM,
                    "R1;6855;", "R1;123456789012;CAMWOW EU5 Realm 1 PvE"):
            self.assertFalse(g["NspAcceptRealmSid"](db, bad), f"приняли мусор {bad!r}")

    # ── свой мир из карты ──────────────────────────────────────────────────
    def test_realm_from_map_finds_own(self):
        lua, g = self.build()
        db = lua.table_from({})
        lua.execute(f"MAPDB = {{ realmBySid = {{ ['{MY_SID}'] = '{MY_REALM}', "
                    f"['{OTHER_SID}'] = '{OTHER_REALM}' }} }}")
        self.assertEqual(MY_REALM, str(g["NspRealmFromMap"](lua.globals()["MAPDB"])))

    def test_realm_from_map_empty_until_known(self):
        lua, g = self.build()
        self.assertIsNone(g["NspRealmFromMap"](lua.table_from({})))
        lua.execute("EMPTYMAP = { realmBySid = {} }")
        self.assertIsNone(g["NspRealmFromMap"](lua.globals()["EMPTYMAP"]))

    def test_realm_from_map_rejects_name_outside_snapshot(self):
        lua, g = self.build()
        lua.execute(f"BADMAP = {{ realmBySid = {{ ['{MY_SID}'] = 'Совсем Не Тот Мир' }} }}")
        self.assertIsNone(g["NspRealmFromMap"](lua.globals()["BADMAP"]))

    def test_map_accumulates_several_realms(self):
        lua, g = self.build()
        db = lua.table_from({})
        g["NspAcceptRealmSid"](db, f"R1;{MY_SID};{MY_REALM}")
        g["NspAcceptRealmSid"](db, f"R1;{OTHER_SID};{OTHER_REALM}")
        # len() у Lua-таблицы считает только последовательность 1..n, а ключи здесь
        # строковые — считаем pairs.
        self.assertEqual(2, len([k for k in db["realmBySid"].keys()]),
                         "карта должна копить все миры, а не только свой")

    # ── карта из снимка сайта ──────────────────────────────────────────────
    def test_realm_from_snapshot_uses_own_id(self):
        # Снимок сайта — источник для миров, где имя не знает НИКТО: сайт выводит
        # его из записей, присланных игроками других миров.
        lua, g = self.build()
        lua.execute(f"NearbySpyData = {{ realmsBySid = {{ ['{MY_SID}'] = '{MY_REALM}' }} }}")
        self.assertEqual(MY_REALM, str(g["NspRealmFromSnapshot"]()))

    def test_realm_from_snapshot_ignores_other_ids(self):
        lua, g = self.build()
        lua.execute(f"NearbySpyData = {{ realmsBySid = {{ ['{OTHER_SID}'] = '{OTHER_REALM}' }} }}")
        self.assertIsNone(g["NspRealmFromSnapshot"](),
                         "чужой id в снимке не должен давать нам мир")

    def test_realm_from_snapshot_needs_the_table(self):
        lua, g = self.build()
        lua.execute("NearbySpyData = { total = 1 }")
        self.assertIsNone(g["NspRealmFromSnapshot"]())
        lua.execute("NearbySpyData = nil")
        self.assertIsNone(g["NspRealmFromSnapshot"]())

    def test_realm_from_map_prefers_local_map_then_snapshot(self):
        # Карта из SV свежее: её пополняют соседи прямо в игре.
        lua, g = self.build()
        lua.execute(f"NearbySpyData = {{ realmsBySid = {{ ['{MY_SID}'] = '{MY_REALM}' }} }}")
        lua.execute(f"LOCAL = {{ realmBySid = {{ ['{MY_SID}'] = 'CAMWOW EU5 Realm 5 PvE' }} }}")
        self.assertEqual("CAMWOW EU5 Realm 5 PvE",
                         str(g["NspRealmFromMap"](lua.globals()["LOCAL"])))

    def test_realm_from_map_falls_back_to_snapshot(self):
        lua, g = self.build()
        lua.execute(f"NearbySpyData = {{ realmsBySid = {{ ['{MY_SID}'] = '{MY_REALM}' }} }}")
        lua.execute("LOCAL = { realmBySid = {} }")
        self.assertEqual(MY_REALM, str(g["NspRealmFromMap"](lua.globals()["LOCAL"])))

    # ── публикация ─────────────────────────────────────────────────────────
    def test_publishes_own_id_and_realm(self):
        lua, g = self.build()
        db = lua.table_from({"realm": MY_REALM})
        self.assertTrue(g["NspPublishRealmSid"](db, True))
        sent = g["SENT"]
        self.assertEqual(1, len(sent))
        self.assertEqual(f"NearbySpySID|R1;{MY_SID};{MY_REALM}", str(sent[1]))

    def test_silent_when_realm_unknown(self):
        lua, g = self.build()
        for unknown in (None, "", "?"):
            db = lua.table_from({"realm": unknown} if unknown is not None else {})
            self.assertFalse(g["NspPublishRealmSid"](db, True),
                             f"с миром {unknown!r} публиковать нечего")
        self.assertEqual(0, len(g["SENT"]))

    def test_publish_is_throttled(self):
        lua, g = self.build()
        db = lua.table_from({"realm": MY_REALM})
        self.assertTrue(g["NspPublishRealmSid"](db, True))
        self.assertFalse(g["NspPublishRealmSid"](db, False), "второй раз сразу — молчим")
        self.assertEqual(1, len(g["SENT"]))

    def test_publish_respects_peer_switch(self):
        lua, g = self.build()
        db = lua.table_from({"realm": MY_REALM, "peerEnabled": False})
        self.assertFalse(g["NspPublishRealmSid"](db, True),
                         "аддон-канал выключен игроком — не публикуем")


if __name__ == "__main__":
    unittest.main()
