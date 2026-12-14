"""Кнопка миникарты обязана появляться и после /reload, а не только при входе.

PLAYER_LOGIN приходит ОДИН раз за сессию клиента: при `/reload` его не будет,
приходит только PLAYER_ENTERING_WORLD. Пока кнопка строилась лишь на логине,
после каждого reload иконка исчезала до перезапуска игры (жалоба 13.12.2026:
«ошибки нету, но почему нет кнопки на миникарте?»).

Тест держит wiring, а не текст: событие зарегистрировано, в его ветке есть
построение кнопки, порядок — построение ДО обновления позиции, повторный вызов
безопасен, а сбой виден в SavedVariables. Мутация (убрать регистрацию или
вызов) роняет тест.
"""
import re
import unittest
from pathlib import Path

SOURCE = (Path(__file__).resolve().parents[1] / "NearbySpy.lua").read_text(encoding="utf-8")
CODE = re.sub(r"--\[\[.*?\]\]", "", SOURCE, flags=re.S)
CODE = re.sub(r'"[^"\n]*"', '""', re.sub(r"--[^\n]*", "", CODE))


def branch(event):
    """Тело ветки обработчика: от `elseif event == "<event>"` до следующей ветки."""
    start = SOURCE.index('elseif event == "%s"' % event)
    nxt = SOURCE.find("elseif event ==", start + 10)
    if nxt < 0:
        nxt = SOURCE.find('elseif event == "', start + 10)
    return SOURCE[start:nxt]


class MinimapButtonSurvivesReload(unittest.TestCase):
    def test_event_is_registered(self):
        # проверяем по исходнику: CODE вырезает строковые литералы, а имя события
        # в RegisterEvent — именно литерал
        self.assertIn('RegisterEvent("PLAYER_ENTERING_WORLD")', SOURCE,
                      "PLAYER_ENTERING_WORLD не зарегистрирован — после /reload "
                      "кнопка миникарты не появится")

    def test_branch_builds_the_button(self):
        body = branch("PLAYER_ENTERING_WORLD")
        self.assertIn("BuildMinimapButton", body,
                      "в ветке PLAYER_ENTERING_WORLD нет построения кнопки")
        self.assertIn("MinimapButton_Update", body,
                      "позиция кнопки не обновляется после построения")

    def test_build_happens_before_position_update(self):
        body = branch("PLAYER_ENTERING_WORLD")
        self.assertLess(body.index("BuildMinimapButton"), body.index("MinimapButton_Update"),
                        "позиция обновляется раньше, чем фрейм создан")

    def test_build_is_idempotent(self):
        # иначе второй вызов создал бы ВТОРУЮ кнопку поверх первой
        start = SOURCE.index("function BuildMinimapButton()")
        head = SOURCE[start:start + 200]
        self.assertIn("if miniBtn or not Minimap then return end", head,
                      "BuildMinimapButton не защищён от повторного вызова")

    def test_failure_is_visible_in_sv(self):
        body = branch("PLAYER_ENTERING_WORLD")
        self.assertIn('DbgErr("minimap"', body,
                      "ошибка построения кнопки не попадёт в SV — придётся гадать")
        self.assertIn("minimapBuilt", body,
                      "нет счётчика: не отличить «не строилась» от «построена, но не видна»")

    def test_counter_is_in_prune_whitelist(self):
        # иначе белый список prune сотрёт счётчик при следующем входе
        self.assertIn("minimapBuilt = true,", SOURCE,
                      "ключ minimapBuilt не в белом списке debug-счётчиков")


if __name__ == "__main__":
    unittest.main(verbosity=2)
