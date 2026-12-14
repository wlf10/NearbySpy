"""Число участников канала обмена — ответ на «а в чате вообще кто-то есть?».

Пакеты (batchIn/sent) показывают обмен, но не состав. В клиенте Forever
`GetNumChannelMembers` ОТСУТСТВУЕТ (живой SV 14.12.2026: `chanMembers="?"`),
поэтому нужен второй путь — перебор состава через `GetChannelRosterInfo`.

Тест держит поведение:
  - быстрый путь через GetNumChannelMembers, когда он есть;
  - фолбэк перебором состава, когда его нет (иначе «?» навсегда);
  - «?» только когда нет ни одной API, и «no join» когда канал не присоединён;
  - в снимке ровно ОДИН ключ chanMembers: дубль ключа (был 14.12.2026) молча
    перезаписывал живое число заглушкой «?», и это выглядело как «данных нет».
"""
import re
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def members_block() -> str:
    src = SRC
    start = src.index("function PeerChannelMembers()")
    end = src.index("function PeerChannelList()", start)
    return src[start:end]


def run(api="num", channel_id=3, roster=268, num=250):
    """api: 'num' — обе API; 'roster' — только состав; 'none' — ничего."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    prelude = """
    PeerChannelName = function() return "nearbyspya" end
    function GetChannelName() return CHANNEL_ID end
    ROSTER_N = ROSTER
    """
    if api == "num":
        prelude += "function GetNumChannelMembers(id) return NUM end\n"
    if api in ("num", "roster"):
        # состав: первые ROSTER_N индексов дают имя, дальше nil
        prelude += """
        function GetChannelRosterInfo(id, i)
            if i <= ROSTER_N then return "player" .. i, (i == 1), false end
            return nil
        end
        """
    chunk = (
        ("CHANNEL_ID = %d\n" % channel_id)
        + ("ROSTER = %d\n" % roster)
        + ("NUM = %d\n" % num)
        + prelude
        + members_block()
        + "\nreturn tostring(PeerChannelMembers())\n"
    )
    return str(lua.execute(chunk))


class ChannelMembersTest(unittest.TestCase):
    def test_uses_fast_api_when_available(self):
        self.assertEqual(run(api="num", num=250), "250",
                         "не использован GetNumChannelMembers")

    def test_falls_back_to_roster_enumeration(self):
        # главный случай: в Forever быстрой API нет
        self.assertEqual(run(api="roster", roster=268), "268",
                         "без GetNumChannelMembers состав не посчитан перебором")

    def test_no_api_is_unknown(self):
        self.assertEqual(run(api="none"), "?",
                         "нет ни одной API — должно остаться «?» (неизвестно)")

    def test_not_joined(self):
        self.assertEqual(run(api="num", channel_id=0), "no join",
                         "признак «не вошли» потерян")

    def test_roster_loop_has_a_ceiling(self):
        body = members_block()
        m = re.search(r"for i = 1, (\d+) do", body)
        self.assertIsNotNone(m, "перебор состава без потолка — риск вечного цикла")
        self.assertLessEqual(int(m.group(1)), 1000, "потолок перебора слишком велик")

    def test_snapshot_has_single_chan_members_key(self):
        # дубль ключа в литерале таблицы: побеждает последний, живое число
        # перекрывалось заглушкой "?" — ровно это и случилось 14.12.2026
        # снимок собирается в PeerSync: db.debug.peer = { ... }; границы — по
        # балансу скобок, иначе «первое \n    }» попадает во вложенную таблицу
        snap_start = SRC.index("db.debug.peer = {")
        depth, i = 0, SRC.index("{", snap_start)
        while i < len(SRC):
            if SRC[i] == "{":
                depth += 1
            elif SRC[i] == "}":
                depth -= 1
                if depth == 0:
                    break
            i += 1
        block = SRC[snap_start:i + 1]
        # комментарии вырезаем: ключ, названный в пояснении, — не второй ключ
        code_only = re.sub(r"--[^\n]*", "", block)
        keys = re.findall(r"\b(chanMembers|chanId|chanAt)\s*=", code_only)
        self.assertEqual(keys.count("chanMembers"), 1,
                         "в снимке больше одного chanMembers: %s" % keys)


if __name__ == "__main__":
    unittest.main(verbosity=2)
