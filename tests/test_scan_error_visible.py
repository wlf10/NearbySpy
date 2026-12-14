"""Сбой скана неймплейтов обязан оставлять в SV ТЕКСТ ошибки, а не только счётчик.

Живой SV 14.12.2026: `scanErr = 63` — шестьдесят три падения скана, и ни одного
следа причины: в коде стоял `pcall(ScanNameplates)`, а текст ошибки (второе
возвращаемое значение pcall) выбрасывался. В `Errors/` дампов тоже не было —
ошибка проглочена. Вопрос «что там за ошибки» без текста не решается.

Тест поведенческий: функция ScheduleTick вырезается из исходника, вокруг неё
подставляются заглушки, ScanNameplates принудительно бросает ошибку — и в
фейковой базе обязаны появиться и счётчик, и текст.
"""
import re
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = (Path(__file__).resolve().parents[1] / "NearbySpy.lua").read_text(encoding="utf-8")


def tick_block() -> str:
    start = SOURCE.index("local function ScheduleTick()")
    end = SOURCE.index("local function CountPlayers()", start)
    return SOURCE[start:end]


PRELUDE = """
-- заглушки окружения: тик должен дойти до pcall-ветки и остановиться
NSP_CONST = { TICK_SECONDS = 3, GUILD_REFRESH = 900 }
peerStats = {}
newThisSession = 0
DB = { players = {}, debug = { ticks = 0, src = {} } }
function GetDB() return DB end
function time() return 1000 end
function D(src, ...) end
function DbgErr(src, err) DB.debug.errSrc = tostring(src); DB.debug.errText = tostring(err) end
function EnsureNameplates() end
function RequestGuildRoster() end
function PlayerZone() return "?" end
function PlayerZoneId() return 0 end
NSP_JOURNAL = nil
-- таймер выполняет колбэк СРАЗУ и только один раз: второй ScheduleTick
-- внутри колбэка просто перезапишет заглушку
STEPS = 0
C_Timer = { After = function(_, fn)
    STEPS = STEPS + 1
    if STEPS <= 1 then fn() end
end }
"""


def run(scan_body):
    lua = LuaRuntime(unpack_returned_tuples=True)
    chunk = (
        PRELUDE
        + "function ScanNameplates() " + scan_body + " end\n"
        + tick_block()
        + "\nScheduleTick()\n"
        + "return { err = tostring(DB.debug.scanErr), last = tostring(DB.debug.scanErrLast),\n"
        + "  src = tostring(DB.debug.errSrc), text = tostring(DB.debug.errText) }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("err", "last", "src", "text")}


class ScanErrorIsRecorded(unittest.TestCase):
    def test_error_text_lands_in_sv(self):
        out = run('error("attempt to compare string with number")')
        self.assertEqual(out["err"], "1", "счётчик сбоя не вырос: %s" % out)
        self.assertIn("attempt to compare", out["last"],
                      "текст ошибки не попал в SV — причину снова не узнать: %s" % out)
        self.assertEqual(out["src"], "nameplate",
                         "ошибка не прошла через DbgErr: %s" % out)

    def test_text_is_trimmed(self):
        # длинный текст не должен раздувать SavedVariables
        out = run('error(string.rep("x", 5000))')
        self.assertLessEqual(len(out["last"]), 200,
                             "текст ошибки не обрезан: %d символов" % len(out["last"]))

    def test_good_tick_writes_no_error(self):
        out = run("return 3, 2")
        self.assertEqual(out["err"], "nil", "счётчик вырос на успешном тике: %s" % out)
        self.assertEqual(out["src"], "nil", "успешный тик записал ошибку: %s" % out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
