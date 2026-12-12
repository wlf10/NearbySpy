"""Декодер строк талантов: паритет с эталоном и целостность справочника.

Зачем свои тесты, если есть Go-декодер на сайте: аддон разбирает строку САМ
(`C_Traits.ParseImportString` в клиенте отсутствует), и расхождение с Go означало
бы, что в игре таланты показываются не те. Эталон — фикстуры из
`site/talents_test.go`: они сняты с клиента 19–22.11.2026 и проверены против окна
талантов в игре, то есть это не «мой код согласен сам с собой».
"""
import json
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

HERE = Path(__file__).resolve().parent
ADDON = HERE.parent
FIXTURE = HERE / "fixtures" / "talent_builds.json"

# Эталон из site/talents_test.go (TestDecodeTalentsKnownBuild):
# билд друида, который в окне талантов игры выглядит так:
#   Сотворение 1/5, Гнев 5/5, Плотная шкура 2/3, Звериная скорость 2/2,
#   Сердце дикой природы 3/5 — всего 13 очков.
DRUID_BUILD = "CwcBpUhv2/yOLN4UI7kXaviD2CAgHAAghLYAA4DA"
DRUID_RANKS = [(1, 5), (5, 5), (2, 3), (2, 2), (3, 5)]
DRUID_MAXES = [5, 5, 3, 2, 5]
DRUID_SPEC = 1484

# Пустой билд паладина 8 уровня: «разобрали, талантов нет» ≠ «не разобрали».
EMPTY_BUILD = "C4cBGcV93ZFuZit9ndAatAMOTDAAAAAAAA"


class DecoderTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute((ADDON / "NearbySpy_TalentsData.lua").read_text(encoding="utf-8"))
        self.lua.execute((ADDON / "NearbySpy_Talents.lua").read_text(encoding="utf-8"))
        self.talents = self.lua.globals().NSP_TALENTS

    def decode(self, s, data=None):
        args = [s] if data is None else [s, data]
        res = self.talents.Decode(*args)
        if res is None:
            return None
        nodes, spec, version = res
        out = []
        for i in range(1, len(nodes) + 1):
            node = nodes[i]
            out.append((int(node["id"]), int(node["rank"]), int(node["max"]),
                        bool(node["granted"])))
        return out, int(spec), int(version)

    def test_known_build_matches_the_game_window(self):
        """Тот же билд друида, что проверен в окне талантов игры."""
        got, spec, version = self.decode(DRUID_BUILD)
        self.assertEqual(DRUID_SPEC, spec, "спек разобран неверно")
        self.assertEqual(2, version, "версия сериализации")
        self.assertEqual(len(DRUID_RANKS), len(got), "число узлов не совпало")
        for i, ((rank, mx), node) in enumerate(zip(DRUID_RANKS, got)):
            self.assertEqual(rank, node[1], "ранг узла %d" % i)
            self.assertEqual(mx, node[2], "maxRanks узла %d" % i)
            self.assertFalse(node[3], "на Forever granted-узлов не бывает")
        self.assertEqual(13, sum(n[1] for n in got), "сумма очков")

    def test_empty_build_is_zero_nodes_not_nil(self):
        got = self.decode(EMPTY_BUILD)
        self.assertIsNotNone(got, "пустой билд дал nil — потеряется разница с «не разобрали»")
        nodes, _, _ = got
        self.assertEqual(0, len(nodes))

    def test_garbage_is_nil(self):
        for bad in ("", "   ", "not base64!!!", "AAAA", "!!!", "AAAAA"):
            self.assertIsNone(self.decode(bad), "мусор %r должен давать nil" % bad)

    def test_unknown_spec_is_nil_not_empty(self):
        """Без справочника — nil: иначе приёмник затрёт сохранённый билд пустотой."""
        empty = self.lua.table()
        res = self.talents.Decode(DRUID_BUILD, empty)
        self.assertIsNone(res)

    def test_header_reads_spec_without_a_dictionary(self):
        version, spec, nz = self.talents.Header(DRUID_BUILD)
        self.assertEqual(2, int(version))
        self.assertEqual(DRUID_SPEC, int(spec))
        self.assertGreaterEqual(int(nz), 0)

    def test_live_builds_keep_their_point_totals(self):
        """Живые строки из SavedVariables: очки = уровень − 9.

        Фикстура собрана из настоящих записей (12.12.2026). Тест сторожит
        декодер от регрессий: если порядок узлов в справочнике разъедется, сумма
        перестанет сходиться и тест упадёт.
        """
        samples = json.loads(FIXTURE.read_text(encoding="utf-8"))["builds"]
        self.assertGreaterEqual(len(samples), 20, "фикстура подозрительно мала")
        for item in samples:
            got = self.decode(item["imp"])
            self.assertIsNotNone(got, "не разобрали строку %s" % item["imp"][:24])
            nodes = got[0]
            spent = sum(n[1] for n in nodes if not n[3])
            self.assertEqual(item["level"] - 9, spent,
                             "очки не сошлись для %s (уровень %d)"
                             % (item["imp"][:24], item["level"]))


class DictionaryIntegrityTests(unittest.TestCase):
    """Справочник должен быть внутренне согласован: порядок и раскладка."""

    @classmethod
    def setUpClass(cls):
        cls.lua = LuaRuntime(unpack_returned_tuples=True)
        cls.lua.execute((ADDON / "NearbySpy_TalentsData.lua").read_text(encoding="utf-8"))
        cls.data = cls.lua.globals().NSP_TALENTS_DATA

    def test_every_ordered_node_has_geometry(self):
        """Узел из порядка обязан быть в раскладке: иначе его не нарисовать."""
        data = self.data
        missing = []
        for spec in data.order:
            spec = int(spec)
            order = data.order[spec]
            geom = data.geom[spec]
            if geom is None:
                missing.append("спек %d без раскладки" % spec)
                continue
            index = set()
            for i in range(1, len(geom["trees"]) + 1):
                tree = geom["trees"][i]
                for j in range(1, len(tree["nodes"]) + 1):
                    index.add(int(tree["nodes"][j][1]))
            # offGrid — Lua-таблица: индексация скобками, не .get()
            off_table = data.offGrid
            hidden_ids = []
            if off_table is not None:
                hidden = off_table[spec]
                if hidden is not None:
                    hidden_ids = [int(hidden[k]) for k in range(1, len(hidden) + 1)]
            for i in range(1, len(order) + 1):
                node_id = int(order[i])
                if node_id in index:
                    continue
                # узлы вне холста клиент прячет: в потоке они есть, координат нет
                if node_id in hidden_ids:
                    continue
                missing.append("спек %d: узел %d без координат" % (spec, node_id))
        self.assertEqual([], missing, "расхождение справочника: %s" % missing[:8])

    def test_every_node_has_rank_cap(self):
        data = self.data
        for spec in data.order:
            order, maxes = data.order[spec], data.max[spec]
            self.assertEqual(len(order), len(maxes),
                             "спек %s: узлов %d, капов %d" % (spec, len(order), len(maxes)))
            for i in range(1, len(maxes) + 1):
                self.assertGreaterEqual(int(maxes[i]), 1, "спек %s: кап меньше 1" % spec)

    def test_geometry_names_are_present(self):
        """У узла раскладки должно быть имя хотя бы на одном языке."""
        data = self.data
        for spec in data.geom:
            for i in range(1, len(data.geom[spec]["trees"]) + 1):
                tree = data.geom[spec]["trees"][i]
                self.assertTrue(str(tree["name"]).strip(), "ветвь без имени")
                for j in range(1, len(tree["nodes"]) + 1):
                    node = tree["nodes"][j]
                    self.assertTrue(str(node[7]).strip() or str(node[8]).strip(),
                                    "узел %s без имени" % int(node[1]))


if __name__ == "__main__":
    unittest.main()
