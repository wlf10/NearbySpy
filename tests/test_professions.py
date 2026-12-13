"""Профессии: чужие ауры читать НЕЛЬЗЯ, боевой лог — можно.

Живой случай 13.12.2026: после первых наведений на игроков аддон получил
ADDON_ACTION_BLOCKED. Причина — чтение бафов ЧУЖОГО юнита
(`C_UnitAuras.GetBuffDataByIndex` / `UnitBuff`) в этом клиенте защищённое.
Поэтому канал аур убран из кода совсем, а определение профессии остаётся на
боевом логе: сбор травы/руды/кожи приходит как `SPELL_CAST_SUCCESS` с spellID.

Тесты держат оба правила, чтобы «полезная проба» не вернулась обратно:
  - в исходнике нет вызовов чтения аур по юниту;
  - обработчик боевого лога пишет только spellID/имя и не трогает защищённые API.
"""
import re
import unittest
from pathlib import Path

ADDON = Path(__file__).resolve().parents[1]
SOURCE = (ADDON / "NearbySpy.lua").read_text(encoding="utf-8")
# Комментарии объясняют, ПОЧЕМУ аур больше нет, и упоминают имена API —
# проверяем только рабочий код.
CODE = re.sub(r"--[^\n]*", "", SOURCE)


class AuraCallsAreGone(unittest.TestCase):
    def test_no_unit_aura_reads(self):
        """Любое чтение бафов чужого юнита = блокировка аддона клиентом."""
        patterns = {
            "UnitBuff(": r"\bUnitBuff\s*\(",
            "C_UnitAuras.GetBuffDataByIndex": r"C_UnitAuras\s*\.\s*GetBuffDataByIndex",
            "C_UnitAuras.GetAuraDataByIndex": r"C_UnitAuras\s*\.\s*GetAuraDataByIndex",
        }
        for label, pattern in patterns.items():
            self.assertIsNone(re.search(pattern, CODE),
                              "%s снова в коде: клиент блокирует аддон" % label)

    def test_aura_probe_key_is_not_written(self):
        """Ключ пробы аур не должен оставаться в белом списке prune."""
        self.assertNotIn("auraProbe = true", SOURCE,
                         "белый список хранит ключ снятой пробы аур")
        # и сам ключ не пишется в SV
        self.assertNotIn('db.debug.auraProbe', SOURCE)


class CombatLogProbe(unittest.TestCase):
    def test_profession_probe_reads_only_the_combat_event(self):
        """Боевой лог — обычное событие: только разбор аргументов, без API юнитов."""
        start = SOURCE.index("function NspProfCombatProbe()")
        end = SOURCE.index("\nend", start) + len("\nend")
        body = SOURCE[start:end]
        self.assertIn("CombatLogGetCurrentEventInfo", body,
                      "проба не читает само событие")
        for forbidden in ("UnitBuff", "C_UnitAuras", "NotifyInspect", "SendWho"):
            self.assertNotIn(forbidden, body,
                             "в обработчике боевого лога защищённый вызов %s" % forbidden)
        self.assertIn("SPELL_CAST_SUCCESS", body,
                      "считаем только успешные касты (по ним видно сбор)")

    def test_combat_event_is_registered(self):
        self.assertIn('frame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")', SOURCE,
                      "без регистрации события профессию не увидеть")
        self.assertIn("pcall(NspProfCombatProbe)", SOURCE,
                      "обработчик не вызывается из OnEvent")

class NoProtectedTalentCalls(unittest.TestCase):
    """Снятие справочника талантов не должно запускаться само.

    Путь GetTraitTreeForSpec/InitializeViewLoadout — система талантов; в этом
    клиенте такие вызовы дают ADDON_ACTION_BLOCKED и предложение отключить
    аддон. Справочник снят однажды; автозапуск убран.
    """

    def test_talex_autostart_is_not_scheduled(self):
        self.assertNotIn("C_Timer.After(25, function()", CODE.replace(" ", " "),
                         "автозапуск снятия справочника вернулся")
        self.assertNotIn("pcall(NspTalexAuto)", CODE,
                         "NspTalexAuto снова вызывается автоматически")

    def test_manual_command_stays(self):
        self.assertIn('msg == "talex"', SOURCE,
                      "ручная команда /nspy talex должна остаться")


class BlockRecording(unittest.TestCase):
    def test_every_block_is_recorded_with_the_function_name(self):
        """Атрибуция по имени аддона не работает ("UNKNOWN()"), нужна функция."""
        self.assertIn("dbA.debug.blockedAll", SOURCE,
                      "блокировки без имени аддона снова будут невидимы")
        self.assertIn("blockedAll = true", SOURCE,
                      "ключ blockedAll не переживёт чистку debug")


if __name__ == "__main__":
    unittest.main()
