"""Канал обмена не трогает окна чата: это функции интерфейса Blizzard.

Живой случай 13.12.2026: клиент ругался «используются функции, доступные только
клиенту WoW» и отключал аддон. Один из наших вызовов такого рода —
`ChatFrame_AddChannel` / `ChatFrame_RemoveChannel`: их делает родной интерфейс,
а не аддоны. Показ канала в окнах чата нам и не нужен: канал служебный, его
никто не должен видеть.

Тест держит правило: в РАБОЧЕМ коде (без комментариев) этих вызовов нет, и
вход в канал не пытается править окна чата.
"""
import re
import unittest
from pathlib import Path

ADDON = Path(__file__).resolve().parents[1]
SOURCE = (ADDON / "NearbySpy.lua").read_text(encoding="utf-8")
CODE = re.sub(r"--[^\n]*", "", SOURCE)
# и строковые литералы: "SendWho()" в таблице счётчиков — это данные, не вызов
CODE = re.sub(r'"[^"\n]*"', '""', CODE)


class NoChatFrameManipulation(unittest.TestCase):
    def test_no_chatframe_calls(self):
        for api in ("ChatFrame_AddChannel", "ChatFrame_RemoveChannel",
                    "ChatFrame_AddMessageGroup", "ChatFrame_RemoveMessageGroup",
                    "ChatFrame_OpenChat"):
            pass
        for api in ("ChatFrame_AddChannel", "ChatFrame_RemoveChannel",
                    "ChatFrame_AddMessageGroup", "ChatFrame_RemoveMessageGroup",
                    "ChatFrame_OpenChat"):
            self.assertIsNone(re.search(api, CODE),
                              "%s снова вызывается из аддона: это функция "
                              "Blizzard и повод для блокировки" % api)

    def test_join_does_not_touch_chat_windows(self):
        # Границы ищем в исходнике (там есть комментарии-маркеры), а проверяем
        # уже очищенный от комментариев кусок.
        start = SOURCE.index("local function JoinPeerChannel()")
        end = SOURCE.index("-- Channel state as the client sees it", start)
        body = re.sub(r"--[^\n]*", "", SOURCE[start:end])
        self.assertNotIn("ChatFrame", body,
                         "вход в канал снова правит окна чата")
        self.assertIn("peerChatShown", body,
                      "нет отметки, что канал в чат не выводится")

    def test_debug_toggle_does_not_touch_chat_windows(self):
        start = SOURCE.index('elseif msg == "debug" then')
        body = re.sub(r"--[^\n]*", "", SOURCE[start:start + 1200])
        self.assertNotIn("ChatFrame", body,
                         "тумблер отладки снова правит окна чата")

    def test_who_flag_is_not_set(self):
        """C_FriendList.SetWhoToUi — защищённая функция who-системы.

        Клиент блокирует аддон за такое действие («доступно только интерфейсу
        Blizzard»). Окно поиска гасится нашим перехватом, а не этим флагом.
        """
        self.assertIsNone(re.search(r"C_FriendList\s*\.\s*SetWhoToUi", CODE),
                          "SetWhoToUi снова вызывается из аддона")
        self.assertIsNone(re.search(r"\bSendWho\s*\(", CODE),
                          "программный SendWho снова в рабочем коде")


if __name__ == "__main__":
    unittest.main()
