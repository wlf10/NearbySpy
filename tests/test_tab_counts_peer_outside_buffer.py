#!/usr/bin/env python3
"""Вкладка «Обмен новые» не должна зависеть от общего буфера показа (Lua 5.1).

Живой случай 04.12.2026: пользователь заполнял базу через /who, вкладка «Новые»
ушла за тысячу — и соседняя «Обмен новые» показывала единицы вместо 56. Замер по
SavedVariables: из 56 подходящих peer-записей в буфер из 500 строк попало ТРИ,
потому что буфер покрывал 71 секунду и был забит нашими же /who-находками
(`lastSeen = now`), а у peer-записи время — `peerAt`, то есть на секунды старше.

Правило: `NspTopPlayers` обязан добирать подходящие записи из ВСЕЙ базы, а не
только из буфера. Иначе любая вкладка, у которой ключ сортировки отличается от
эффективного времени, тихо показывает около нуля — и число на табе «сбрасывается»
ровно тогда, когда игрок активнее всего.

Что держит этот файл:

  - peer-записи вне буфера всё равно попадают в отбор;
  - порядок — по ключу сортировки (peerAt), свежие первыми;
  - потолок `limit` соблюдается, даже если подходящих больше;
  - записи без времени (эффективное = 0) добираются, как и раньше;
  - ни одна запись не возвращается дважды.

Run: python tests/test_tab_counts_peer_outside_buffer.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"

NOW = 1_000_000
# Старт «сессии»: всё, что раньше, в отбор по сессии не идёт.
STARTED = NOW - 3600


def slice_part(start_marker: str, end_marker: str) -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index(start_marker):src.index(end_marker)]


def buffer_part() -> str:
    """Буфер показа, время записи и отбор топа — настоящие, из файла."""
    return "\n".join([
        slice_part("NSP_RECENT = {", "-- NspRecentInvalidate()"),
        slice_part("function NspEffectiveTime(p)", "-- NspRecentTouch(key, entry)"),
        slice_part("function NspBaseList(db, key)", "-- ============ UI ============"),
    ])


PRELUDE = """
NOW = %d
NSP_CONST = { MAX_ROWS = 500 }
time = function() return NOW end
""" % NOW


class PeerOutsideBufferTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE)
        self.lua.execute(buffer_part())
        self.g = self.lua.globals()
        self.top = self.g["NspTopPlayers"]

    def build(self, flood=600, peers=40, peers_with_time=True):
        """База как в живой сессии: флуд /who свежее буфера, peer-записи — старше."""
        self.lua.execute(
            """
db = { players = {} }
--- 600 наших /who-находок: lastSeen = сейчас, они и занимают весь буфер
for i = 1, %d do
    local key = "Flood" .. i .. "-Home"
    db.players[key] = { name = "Flood" .. i, realm = "Home", source = "who",
                        lastSeen = NOW - i, firstSeen = NOW - i, peerAt = false }
end
--- peer-записи: lastSeen = 0, время только в peerAt, и они СТАРШЕ флуда
for i = 1, %d do
    local key = "Peer" .. i .. "-Home"
    db.players[key] = { name = "Peer" .. i, realm = "Home", source = "peer",
                        lastSeen = 0, firstSeen = 0,
                        peerAt = %s, peerNew = true }
end
""" % (flood, peers, ("NOW - 2000 - i" if peers_with_time else "false")))
        return self.g["db"]

    @staticmethod
    def accept(rec):
        """Тот же отбор, что у вкладки «Обмен новые»."""
        return (rec["peerAt"] or 0) >= STARTED and rec["peerNew"] is True

    def test_peer_records_outside_the_buffer_are_found(self):
        db = self.build()
        out, shown = self.top(db, "peerAt", 500, self.accept)
        self.assertEqual(40, shown,
                         "peer-записи вне буфера потеряны — вкладка покажет ноль")
        self.assertEqual(40, len(out))

    def test_order_is_by_peer_time_newest_first(self):
        db = self.build()
        out, _ = self.top(db, "peerAt", 500, self.accept)
        times = [out[i]["peerAt"] for i in range(1, len(out) + 1)]
        self.assertEqual(sorted(times, reverse=True), times)

    def test_limit_is_respected(self):
        db = self.build(flood=600, peers=700)
        out, shown = self.top(db, "peerAt", 500, self.accept)
        self.assertEqual(500, shown)
        self.assertEqual(500, len(out))

    def test_no_record_is_returned_twice(self):
        db = self.build(flood=50, peers=20)
        out, _ = self.top(db, "peerAt", 500, self.accept)
        names = [out[i]["name"] for i in range(1, len(out) + 1)]
        self.assertEqual(len(names), len(set(names)))

    def test_records_without_any_time_still_come(self):
        """Запись без времени не в буфере по определению — но отбор её видит."""
        self.lua.execute(
            'db = { players = { ["Tiny-Home"] = { name = "Tiny", realm = "Home",'
            ' source = "guild", lastSeen = 0, peerAt = false } } }')
        out, shown = self.top(self.g["db"], "lastSeen", 500, None)
        self.assertEqual(1, shown)


if __name__ == "__main__":
    unittest.main(verbosity=2)
