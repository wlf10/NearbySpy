#!/usr/bin/env python3
"""Справочник порядка талантов — ИЗ КЛИЕНТА, снятый пробой `/nspy talex`.

Зачем отдельный шаг: порядок узлов в битовом потоке строки билда у каждого спека
свой и меняется вместе с клиентом. Набор «порядок + maxRanks» снимается с того
клиента, который сейчас запущен, и уезжает в `state/talent_trees.json`
(его читают сайт и генератор аддонного модуля).

Вход: снимок из SavedVariables → `db.debug.talentTrees` (см. NspTalexExport).
     Скрипт принимает либо готовый JSON, снятый из SV, либо сам SV-файл.

Выход: `state/talent_trees.json` в той же схеме, что была раньше:

    { "game": "forever", "build": "...", "serialization": 2,
      "specs": { "1484": { "nodes": [ {"id": 104909, "max": 2, "name": "..."} ] } } }

Запуск:
    python3 scripts/talent_trees_from_probe.py state/talent_trees_live.json
    python3 scripts/talent_trees_from_probe.py --from-sv /path/to/NearbySpy.lua
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT = ROOT / "state" / "talent_trees.json"
SITE = ROOT / "site" / "talent_trees.json"


def from_sv(path: pathlib.Path) -> dict:
    """Достать db.debug.talentTrees из SavedVariables построчным разбором.

    Полный разбор Lua не нужен: файл на 10 МБ, а блок один, и клиент пишет его
    по строке на поле. Идём по строкам и считаем фигурные скобки — так же
    надёжно, как позиционный разбор, но без риска зацепить чужой блок.
    """
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    try:
        first = next(i for i, ln in enumerate(lines) if ln.strip() == '["talentTrees"] = {')
    except StopIteration:
        raise SystemExit("в файле нет db.debug.talentTrees — проба не запускалась")

    depth = 0
    build, level = "?", 0
    trees: dict[str, dict] = {}
    spec: str | None = None
    spec_nodes: list[dict] = []
    node: dict | None = None
    for ln in lines[first:]:
        t = ln.strip()
        if depth == 1:
            m = re.match(r'\["build"\] = "(.*)"', t)
            if m:
                build = m.group(1)
            m = re.match(r'\["level"\] = (\d+)', t)
            if m:
                level = int(m.group(1))
            m = re.match(r'\["(\d{3,5})"\] = \{$', t)
            if m:
                spec = m.group(1)
                spec_nodes = []
        elif depth == 4 and node is not None:
            m = re.match(r'\["(id|max|name)"\] = (.*?),?$', t)
            if m:
                key, val = m.group(1), m.group(2)
                if key == "name":
                    node["name"] = val.strip('"')
                else:
                    node[key] = int(float(val))
        if t.endswith("{"):
            depth += 1
            if depth == 5:
                node = {}
        elif t.startswith("}"):
            depth -= 1
            if depth == 4 and node is not None:
                if node.get("id"):
                    spec_nodes.append(node)
                node = None
            elif depth == 1 and spec:
                if spec_nodes:
                    trees[spec] = {"nodes": spec_nodes}
                spec, spec_nodes = None, []
            elif depth == 0:
                break
    if not trees:
        raise SystemExit("в блоке talentTrees не нашлось ни одного спека")
    return {
        "game": "forever",
        "build": build,
        "level": level,
        "serialization": 2,
        "specs": trees,
    }


def from_json(path: pathlib.Path) -> dict:
    raw = json.loads(path.read_text(encoding="utf-8"))
    specs = {}
    for spec, tree in (raw.get("trees") or {}).items():
        nodes = [{"id": int(n["id"]), "max": int(n.get("max") or 1),
                  "name": n.get("name") or ""} for n in tree.get("nodes") or []]
        if nodes:
            specs[str(spec)] = {"nodes": nodes}
    if not specs:
        raise SystemExit("в снимке нет узлов")
    return {"game": "forever", "build": raw.get("build") or "?",
            "level": int(raw.get("level") or 0), "serialization": 2, "specs": specs}


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__)
        return 2
    if argv[0] == "--from-sv":
        doc = from_sv(pathlib.Path(argv[1]))
    else:
        doc = from_json(pathlib.Path(argv[0]))

    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(doc, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    SITE.write_text(json.dumps(doc, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")

    total = sum(len(v["nodes"]) for v in doc["specs"].values())
    print("записано %s и %s" % (OUT.relative_to(ROOT), SITE.relative_to(ROOT)))
    print("билд клиента: %s | спеков: %d | узлов: %d"
          % (doc["build"], len(doc["specs"]), total))
    for spec in sorted(doc["specs"], key=int):
        nodes = doc["specs"][spec]["nodes"]
        caps = sorted({n["max"] for n in nodes})
        print("  спек %s: %d узлов, капы %s" % (spec, len(nodes), caps))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
