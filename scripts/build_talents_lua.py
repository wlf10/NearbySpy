#!/usr/bin/env python3
"""Генератор модуля талантов для NearbySpy.

Источники (оба — данные КЛИЕНТА, не фантазии):

  state/talent_trees.json        — порядок узлов в битовом потоке строки билда
                                   (снят с клиента пробой /nspy talex) и maxRanks;
  site/talent_layout.json        — геометрия дерева: спеки → 3 ветви → узлы
                                   (row/col из TraitNode.PosX/PosY клиента),
                                   имена ru/en;
  state/talent_client_dataset.json — definition_id и spell_id узла (для
                                   C_Traits.GetDefinitionInfo и иконки заклинания).

Выход: addons/NearbySpy/NearbySpy_TalentsData.lua

Проба справочника (отдельный аддон, в релиз не входит) лежит в
addons/NearbySpy/scripts/probe/ и копируется в клиент как AddOns/NearbySpyProbe/.

Зачем отдельный модуль: аддон должен уметь разобрать строку билда (клиент этого
не умеет — C_Traits.ParseImportString в нём отсутствует) и знать, где узел стоит
в дереве. Держать 570 КБ JSON в аддоне нельзя, поэтому пишем компактные
позиционные массивы.
"""
from __future__ import annotations

import json
import pathlib
import sys

# Файл живёт в addons/NearbySpy/scripts/: до корня игры (games/wow) три уровня,
# потому что состояние и layout лежат там, а не внутри аддона.
ROOT = pathlib.Path(__file__).resolve().parents[3]
TREES = ROOT / "state" / "talent_trees.json"
LAYOUT = ROOT / "site" / "talent_layout.json"
DATASET = ROOT / "state" / "talent_client_dataset.json"
OUT = pathlib.Path(__file__).resolve().parents[1] / "NearbySpy_TalentsData.lua"


def lua_str(s: str) -> str:
    """Строка Lua без экранирования: длинные скобки, если их нет в тексте."""
    s = (s or "").replace("\r", " ").replace("\n", " ")
    if "]]" not in s and "[" not in s:
        return "[[" + s + "]]"
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main() -> int:
    trees = json.loads(TREES.read_text(encoding="utf-8"))
    layout = json.loads(LAYOUT.read_text(encoding="utf-8"))
    dataset = json.loads(DATASET.read_text(encoding="utf-8"))

    by_node: dict[int, dict] = {}
    for tree in dataset.get("trees") or []:
        for node in tree.get("talents") or []:
            by_node[int(node["node_id"])] = node

    build = layout.get("build") or dataset.get("build") or "?"
    out: list[str] = []
    add = out.append
    add("-- СГЕНЕРИРОВАНО scripts/build_talents_lua.py — руками не править.")
    add("-- Данные клиента WoW: Forever, build %s." % build)
    add("--")
    add("-- NSP_TALENTS_DATA.order[spec] — порядок узлов в битовом потоке строки")
    add("--   билда: именно в этом порядке строка несёт по одному флагу на узел.")
    add("-- NSP_TALENTS_DATA.geom[spec] — раскладка дерева: три ветви, у узла")
    add("--   {id, def, spell, row, col, max, nameRu, nameEn}.")
    add("")
    add("NSP_TALENTS_DATA = { build = %s, order = {}, max = {}, geom = {} }" % lua_str(build))
    add("")

    # ── порядок узлов (для декодера) ────────────────────────────────────────
    specs_order = trees.get("specs") or {}
    add("-- Порядок узлов и maxRanks (источник: пробa /nspy talex с клиента).")
    for sid in sorted(specs_order, key=int):
        nodes = specs_order[sid].get("nodes") or []
        ids = ", ".join(str(int(n["id"])) for n in nodes)
        maxes = ", ".join(str(int(n.get("max") or 1)) for n in nodes)
        add("NSP_TALENTS_DATA.order[%s] = { %s }" % (sid, ids))
        add("NSP_TALENTS_DATA.max[%s] = { %s }" % (sid, maxes))
    add("")

    # ── геометрия дерева ───────────────────────────────────────────────────
    add("-- Раскладка: спек → три ветви. Узел: id, def, spell, row, col, max, ru, en.")
    for sid in sorted(layout.get("specs") or {}, key=int):
        spec = layout["specs"][sid]
        add("NSP_TALENTS_DATA.geom[%s] = { class = %s, trees = {"
            % (sid, lua_str(spec.get("class") or "")))
        for tree in spec.get("trees") or []:
            name = tree.get("name_ru") or tree.get("name_en") or tree.get("key") or ""
            add("  { name = %s, nodes = {" % lua_str(name))
            for node in tree.get("nodes") or []:
                nid = int(node["id"])
                meta = by_node.get(nid) or {}
                add("    { %d, %d, %d, %d, %d, %d, %s, %s },"
                    % (nid, int(meta.get("definition_id") or 0),
                       int(meta.get("spell_id") or 0),
                       int(node.get("row") or 0), int(node.get("col") or 0),
                       int(node.get("max") or 1),
                       lua_str(node.get("name") or ""),
                       lua_str(node.get("name_en") or "")))
            add("  } },")
        add("} }")
        add("")

    # ── узлы, спрятанные клиентом за холстом ───────────────────────────────
    # Они есть в порядке битового потока (иначе поехали бы все следующие), но
    # координат у них нет: в клиенте это старые редакции талантов, игрок их
    # купить не может. Список нужен тесту — «нет геометрии» допустимо ТОЛЬКО
    # для этих узлов, и это должно быть видно, а не спрятано.
    off = layout.get("off_grid") or []
    if off:
        by_spec: dict[str, list[int]] = {}
        for item in off:
            by_spec.setdefault(str(item["spec"]), []).append(int(item["id"]))
        add("-- Узлы вне холста (клиент их прячет): позиции нет, место в потоке есть.")
        add("NSP_TALENTS_DATA.offGrid = {")
        for spec_id in sorted(by_spec, key=int):
            add("  [%s] = { %s }," % (spec_id, ", ".join(str(i) for i in by_spec[spec_id])))
        add("}")

    OUT.write_text("\n".join(out) + "\n", encoding="utf-8")
    size = OUT.stat().st_size
    print("записано %s (%d байт)" % (OUT.relative_to(ROOT), size))
    print("спеков: %d, узлов в порядке: %d, узлов в раскладке: %d"
          % (len(specs_order),
             sum(len(v.get("nodes") or []) for v in specs_order.values()),
             sum(len(t.get("nodes") or [])
                 for s in (layout.get("specs") or {}).values()
                 for t in s.get("trees") or [])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
