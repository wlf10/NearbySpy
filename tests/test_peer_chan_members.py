"""Число участников канала обмена — прямой ответ на «а в чате вообще кто-то есть?».

По одному SV вопрос не решается: `batchIn`/`sent` показывают ПАКЕТЫ, а не состав.
Пока в снимке не было числа участников, «в наш канал никто не пишет» и «мы вообще
не в канале» выглядели одинаково (оба нулями). `GetNumChannelMembers` — обычная
функция API, не защищённая, поэтому её можно звать из аддона.

Тест держит поведение, а не текст:
  - число участников попадает в SV вместе с id канала;
  - отсутствие API даёт -1 («не смогли посмотреть»), а НЕ 0 («в канале пусто»);
  - невыполненный вход (id = 0) тоже даёт -1;
  - функция не падает, даже если GetDB вернул не таблицу.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"


def chan_members_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("function PeerChanMembers()")
    end = src.index("local function JoinPeerChannel()", start)
    return src[start:end]


def run(members_api=True, channel_id=3, db_is_table=True, members=268):
    lua = LuaRuntime(unpack_returned_tuples=True)
    prelude = """
    PeerChannelName = function() return "nearbyspya" end
    function GetChannelName() return CHANNEL_ID end
    DB = { debug = {} }
    function GetDB() return DB end
    function time() return 1000 end
    """
    if members_api:
        prelude += "function GetNumChannelMembers(id) CHANNEL_SEEN = id return MEMBERS end\n"
    chunk = (
        prelude
        + ("CHANNEL_ID = %d\n" % channel_id)
        + ("MEMBERS = %d\n" % members)
        + chan_members_block()
        + "\nlocal n = PeerChanMembers()\n"
        + "return { n = n, members = tostring(DB.debug.chanMembers),\n"
        + "  id = tostring(DB.debug.chanId), seen = tostring(CHANNEL_SEEN),\n"
        + "  at = tostring(DB.debug.chanAt) }\n"
    )
    if not db_is_table:
        chunk = chunk.replace("function GetDB() return DB end",
                              'function GetDB() return "not a table" end')
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("n", "members", "id", "seen", "at")}


class ChanMembersTest(unittest.TestCase):
    def test_members_are_written_to_sv(self):
        out = run(members=268, channel_id=3)
        self.assertEqual(out["n"], "268",
                         "участники не посчитаны: %s" % out)
        self.assertEqual(out["members"], "268", "число не попало в SV: %s" % out)
        self.assertEqual(out["id"], "3", "id канала не записан: %s" % out)
        self.assertEqual(out["seen"], "3",
                         "GetNumChannelMembers вызван не с тем id: %s" % out)
        self.assertEqual(out["at"], "1000", "время замера не записано: %s" % out)

    def test_missing_api_is_unknown_not_zero(self):
        out = run(members_api=False)
        self.assertEqual(out["members"], "-1",
                         "без API записался 0 — это читается как «в канале пусто», "
                         "хотя мы просто не смогли посмотреть: %s" % out)

    def test_not_joined_is_unknown(self):
        out = run(channel_id=0)
        self.assertEqual(out["members"], "-1",
                         "при id=0 записался 0 вместо «неизвестно»: %s" % out)
        self.assertEqual(out["id"], "0", "id не записан: %s" % out)

    def test_survives_broken_db(self):
        # GetDB вернул строку — функция обязана отработать молча, а не уронить обработчик
        out = run(db_is_table=False)
        self.assertEqual(out["n"], "268", "сломанный GetDB сломал подсчёт: %s" % out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
