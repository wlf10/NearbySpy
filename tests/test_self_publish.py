"""Публикация записи о СЕБЕ в peer-канал (30.11.2026).

Раньше в канал уходили только встреченные игроки, поэтому аддон-юзер попадал в
базу лишь когда его кто-то видел. Теперь он публикует и себя.

Вторая польза важнее первой: мир в такой записи АВТОРИТЕТЕН. Для чужих записей
realm — мир НАБЛЮДАТЕЛЯ (Record пишет PlayerRealm() того, кто записал), поэтому
один персонаж лежит в базе под несколькими мирами. Здесь персонаж говорит сам
за себя.
"""

import unittest
from pathlib import Path

ADDON_DIR = Path(__file__).resolve().parent.parent
ADDON_FILE = ADDON_DIR / "NearbySpy.lua"
LOCALE_FILE = ADDON_DIR / "NearbySpy_Locale.lua"


def block(name: str) -> str:
    """Вырезать функцию из аддона по имени (до следующей top-level функции)."""
    text = ADDON_FILE.read_text(encoding="utf-8")
    start = text.find(f"function {name}(")
    if start < 0:
        start = text.find(f"local function {name}(")
    if start < 0:
        raise AssertionError(f"{name} не найдена в NearbySpy.lua")
    rest = text[start + 10:]
    end = rest.find("\nfunction ")
    end2 = rest.find("\nlocal function ")
    if end2 >= 0 and (end < 0 or end2 < end):
        end = end2
    return text[start:start + 10 + end] if end > 0 else text[start:]


class SelfSnapshot(unittest.TestCase):
    def setUp(self):
        self.src = block("NspSelfData")

    def test_collects_identity_fields(self):
        """Запись о себе несёт те же поля, что запись о встреченном."""
        for field in ("name", "realm", "class", "level", "race", "faction", "zone"):
            self.assertIn(field, self.src, f"нет поля {field}")

    def test_refuses_without_realm(self):
        """Без мира публиковать нечего: получатель отбил бы такую запись."""
        self.assertIn('realm == "?"', self.src,
                      "нет проверки на неизвестный мир — уйдёт мусор")

    def test_refuses_without_name(self):
        self.assertIn('type(name) ~= "string" or name == ""', self.src)

    def test_uses_faction_group_not_getfaction(self):
        """GetFaction объявлена НИЖЕ как локальная — из этой функции не видна.

        Проверка регрессии: `type(GetFaction)` в этой точке даёт nil, и фракция
        молча становилась бы "?" у всех записей. Смотрим только код: в
        комментарии имя как раз должно упоминаться, чтобы объяснить причину.
        """
        self.assertIn("UnitFactionGroup", self.src)
        code = "\n".join(line for line in self.src.splitlines()
                         if not line.lstrip().startswith("--"))
        self.assertNotIn("GetFaction", code,
                         "в коде остался вызов GetFaction — он не виден из этой "
                         "функции (объявлен ниже как local), фракция станет '?'")

    def test_key_differs_from_encounter_key(self):
        """Ключ дедупа отдельный, иначе запись о себе блокировала бы встречу."""
        self.assertIn('"self|" .. name', self.src)

    def test_survives_bad_api(self):
        """Любой клиентский вызов может быть заблокирован — только pcall."""
        self.assertIn("pcall(UnitName", self.src)
        self.assertIn("pcall(UnitLevel", self.src)


class SelfPublish(unittest.TestCase):
    def setUp(self):
        self.src = block("NspPublishSelf")

    def test_respects_off_switch(self):
        self.assertIn("db.peerEnabled == false", self.src)

    def test_throttled_but_force_wins(self):
        self.assertIn("NSP_SELF_GAP", self.src)
        self.assertIn("if not force and db.selfSentAt", self.src)

    def test_sends_as_update_so_level_growth_travels(self):
        """isUpdate включает уровень и зону в ключ дедупа.

        Без него первая отправка заблокировала бы все последующие до конца
        сессии, и рост уровня никогда бы не уехал.
        """
        self.assertIn("data.isUpdate = true", self.src)

    def test_counts_only_real_queueing(self):
        """Счётчик растёт только если запись реально встала в очередь."""
        self.assertIn("local before = #peerQueue", self.src)
        self.assertIn("#peerQueue <= before", self.src)

    def test_skips_level_zero(self):
        self.assertIn("data.level < 1", self.src)


class Triggers(unittest.TestCase):
    def setUp(self):
        self.text = ADDON_FILE.read_text(encoding="utf-8")

    def test_login_publishes_with_force(self):
        self.assertIn("pcall(NspPublishSelf, db, true)", self.text)

    def test_level_up_publishes_with_force(self):
        """Новый уровень — заметное изменение, ждать полчаса нельзя."""
        idx = self.text.find('elseif event == "PLAYER_LEVEL_UP" then')
        self.assertGreater(idx, 0)
        chunk = self.text[idx:idx + 1200]
        self.assertIn("NspPublishSelf", chunk)
        self.assertIn("true)", chunk)

    def test_zone_change_publishes_throttled(self):
        idx = self.text.find('elseif event == "ZONE_CHANGED_NEW_AREA" then')
        self.assertGreater(idx, 0)
        chunk = self.text[idx:idx + 1200]
        self.assertIn("NspPublishSelf", chunk)

    def test_periodic_ticker(self):
        """Периодический повтор: зона и мир могут выясниться позже входа."""
        self.assertIn("NSP_SELF_TICKER", self.text)
        self.assertIn("C_Timer.NewTicker", self.text)

    def test_publishes_after_realm(self):
        """Порядок: сперва мир, потом запись о себе — без мира данных нет."""
        idx_realm = self.text.find("pcall(NspPublishRealmSid, db, true)")
        idx_self = self.text.find("pcall(NspPublishSelf, db, true)")
        self.assertGreater(idx_realm, 0)
        self.assertGreater(idx_self, idx_realm,
                           "публикация себя стоит ДО восстановления мира — "
                           "NspSelfData вернёт nil и ничего не уйдёт")


class IntakeFlag(unittest.TestCase):
    """Признак «автор говорит о себе» на приёме."""

    def setUp(self):
        self.text = ADDON_FILE.read_text(encoding="utf-8")

    def test_sets_flag_when_sender_is_the_character(self):
        self.assertIn('peerSelf = (sender == name) and true or nil', self.text)

    def test_flag_propagates_to_known_rows(self):
        """Иначе признак был бы только у новых, а известные остались бы встречей."""
        self.assertIn("if data.peerSelf then entry.peerSelf = true end", self.text)

    def test_self_echo_still_rejected(self):
        """Свой же пакет не должен записываться в свою базу."""
        self.assertIn("peerStats.selfEcho", self.text)


class MaskBit(unittest.TestCase):
    """peerSelf живёт битом 8 в маске peerFlags — схема остаётся 16-слотовой."""

    def setUp(self):
        self.src = LOCALE_FILE.read_text(encoding="utf-8")

    def test_bit_eight(self):
        self.assertIn("or (i == \"askNew\") and 4 or 8", self.src)

    def test_in_fields_list(self):
        self.assertIn('"peerSelf"', self.src)

    def test_no_extra_slot(self):
        """Новый слот сломал бы раскладку — сверяем, что его не появилось."""
        text = self.src
        start = text.find("NSP_REC = {")
        chunk = text[start:start + 4000]
        slots = chunk.count("= 1,") + chunk.count("= 2,") + chunk.count("= 3,")
        self.assertLess(slots, 30, "похоже, в SLOTS добавили поле — раскладка поедет")


if __name__ == "__main__":
    unittest.main()
