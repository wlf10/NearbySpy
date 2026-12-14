"""Ни одного вызова функций Blizzard-интерфейса: клиент блокирует их из аддона.

Живые замеры 13.12.2026 в `db.debug.blocked` клиента `_forever_`:
`{"SendWho()" = 4, "UNKNOWN()" = 4}` — то есть аддон сам дёргал программный
`/who` и функции FrameXML. Хуже всего было со «гасителем» попапа: попап
«Interface action failed because of an AddOn» всплывает именно на такой вызов,
а мы пытались закрыть его через `StaticPopup_Hide` — тоже функцию FrameXML,
то есть добавляли новую блокировку к той, из-за которой попап появился.

Правило, которое держит этот тест: в рабочем коде (без комментариев и строковых
литералов) нет ВЫЗОВОВ этих функций, а диалог гасится по объекту фрейма.
"""
import re
import unittest
from pathlib import Path

ADDON = Path(__file__).resolve().parents[1]
SOURCE = (ADDON / "NearbySpy.lua").read_text(encoding="utf-8")
# Комментарии и строковые литералы вырезаем: имя функции в счётчике или в
# сообщении игроку — это данные, а не вызов.
_no_block = re.sub(r"--\[\[.*?\]\]", "", SOURCE, flags=re.S)   # блочные комментарии
CODE = re.sub(r'"[^"\n]*"', '""', re.sub(r"--[^\n]*", "", _no_block))

# Вызовы, которые клиент считает действием «только для интерфейса Blizzard».
BLIZZARD_ONLY = (
    "C_FriendList.SendWho",
    "FriendList.SendWho",
    "SetWhoToUi",
    "StaticPopup_Hide",
    "ChatEdit_SendText",
    "ChatEdit_ParseText",
    "ChatFrame_OpenChat",
)


class NoProtectedApiCalls(unittest.TestCase):
    def test_no_call_to_blizzard_only_functions(self):
        for api in BLIZZARD_ONLY:
            # имя в рабочем коде не встречается вообще: и вызов, и передача
            # функцией в pcall одинаково попадают под гейт клиента
            self.assertNotIn(api, CODE,
                             "%s снова упомянут в рабочем коде аддона — клиент "
                             "блокирует такое действие и показывает попап" % api)

    def test_no_who_sending_subsystem_left(self):
        # Программный /who снят целиком: ни проб (whotest/whochat/whoHW), ни
        # маршрутов api/parse, ни правки окон Blizzard. Скан остался assisted.
        for gone in ("WHOC.Send", "WHOC.Start", "WHOC.HWSend", "WHOC.HWStart",
                     "WHOC.ScanClick", "WHOC.GuardAll", "StartWhoTest",
                     "LFGParentFrameTab3_OnClick", "HideWhoFrame"):
            self.assertNotIn(gone, CODE,
                             "%s вернулся: это либо программаный /who, либо "
                             "правка окон Blizzard" % gone)
        # assisted-режим на месте: текст кладём в строку поиска
        self.assertIn("SUGGEST_INSCRIBED", SOURCE)

    def test_popup_is_hidden_by_frame_not_by_blizzard_function(self):
        start = SOURCE.index("function NspHideBlockPopup()")
        end = SOURCE.index("function NspNoteBlock", start)
        body = re.sub(r"--[^\n]*", "", SOURCE[start:end])
        self.assertIn("StaticPopup", body, "гаситель не ищет фрейм попапа")
        self.assertIn('"StaticPopup" .. i', body,
                      "фрейм попапа ищется по имени, а не по индексу кольца")
        self.assertIn("Hide", body, "попап не скрывается по объекту фрейма")
        for api in ("StaticPopup_Hide", "ChatEdit_", "SendWho"):
            self.assertNotIn(api, body,
                             "гаситель попапа снова зовёт %s" % api)
        # Вызов гасителя стоит на месте прежнего StaticPopup_Hide.
        self.assertIn("NspHideBlockPopup()", CODE,
                      "гаситель объявлен, но нигде не вызывается")
        self.assertGreaterEqual(CODE.count("NspHideBlockPopup"), 3,
                                "гаситель вызывается меньше трёх раз: пропала "
                                "повторная попытка после показа попапа")


if __name__ == "__main__":
    unittest.main(verbosity=2)
