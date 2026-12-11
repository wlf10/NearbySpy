#!/usr/bin/env python3
"""Собирает ОБА текста релиза и проверяет, что их можно отдавать владельцу.

Зачем скрипт, а не «напишу в чате по памяти»: в 1.7.1/1.7.2 ассистент трижды
отдал неверный changelog для CurseForge — оборачивал в тройные бэктики (правило
запрещает), забывал часть дельты и упоминал предыдущую версию, которой в списке
изменений быть не должно. Формат здесь зафиксирован кодом.

Что печатает:
  1) тело GitHub-релиза — блок из RELEASE_NOTES.md, готовый к копированию;
  2) поле File changelog на CurseForge — блок из CURSEFORGE.md без `##`-заголовка
     версии и без троек бэктиков внутри, тоже готовый к копированию.

Что проверяет (exit 1 при любом нарушении):
  * версия в TOC == запрошенной;
  * RELEASE_NOTES.md содержит ТОЛЬКО эту версию (иначе .pkgmeta затащит прошлый
    релиз в тело — уже случалось с 1.5.3);
  * оба блока непустые и содержат `###`;
  * в блоке CurseForge нет `##`-заголовка версии и нет троек бэктиков;
  * нет запрещённых слов: install / unzip / foragerstats;
  * в блоке CurseForge НЕТ упоминаний версий, кроме текущей (правило владельца:
    в дельте к опубликованной версии не должно быть «в 1.7.1 было сломано»);
  * блок CurseForge КОРОТКИЙ: до 1200 символов, пункт — до 260 (правило
    владельца 11.12.2026: в CF только «что пофиксили / что добавили», подробности
    остаются в теле GitHub-релиза).

Использование:
    python3 scripts/release_changelogs.py 1.7.2
    python3 scripts/release_changelogs.py 1.7.2 --check-only
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ADDON = Path(__file__).resolve().parents[1]
TOC = ADDON / "NearbySpy.toc"
NOTES = ADDON / "RELEASE_NOTES.md"
CF = ADDON / "CURSEFORGE.md"

FORBIDDEN = ("install", "unzip", "foragerstats")
CF_MAX_CHARS = 1200      # короткий формат поля File changelog
CF_MAX_BULLET = 260      # один пункт — одна мысль, без разбора причин
VERSION_RE = re.compile(r"\b\d+\.\d+\.\d+\b")


def fail(msg: str) -> None:
    print(f"FAIL: {msg}")
    sys.exit(1)


def toc_version() -> str:
    m = re.search(r"^## Version:\s*(\S+)", TOC.read_text(encoding="utf-8"), re.M)
    if not m:
        fail("в TOC нет строки ## Version")
    return m.group(1)


def github_body(version: str) -> str:
    text = NOTES.read_text(encoding="utf-8").strip()
    heads = re.findall(r"^## .*$", text, re.M)
    if len(heads) != 1:
        fail(f"в RELEASE_NOTES.md {len(heads)} заголовков '## ' — файл должен "
             f"содержать ТОЛЬКО текущий релиз (иначе .pkgmeta затащит прошлый в тело)")
    if version not in heads[0]:
        fail(f"первый заголовок RELEASE_NOTES.md не про {version}: {heads[0]!r}")
    return text


def curseforge_block(version: str) -> str:
    text = CF.read_text(encoding="utf-8")
    marker = f"```\n{version}\n"
    if marker not in text:
        fail(f"в CURSEFORGE.md нет блока {version} (ожидался маркер {marker!r})")
    start = text.index(marker) + len(marker)
    # конец блока — следующая версия или закрывающие бэктики
    tail = re.search(r"(?m)^(?:\d+\.\d+\.\d+|```)$", text[start:])
    end = start + (tail.start() if tail else len(text) - start)
    return text[start:end].strip("\n")


def check(version: str, gh: str, cf: str, verbose: bool = True) -> None:
    problems: list[str] = []

    if not gh.strip():
        problems.append("тело GitHub-релиза пустое")
    if not cf.strip():
        problems.append("блок CurseForge пустой")
    for name, block in (("RELEASE_NOTES", gh), ("CurseForge", cf)):
        if "###" not in block:
            problems.append(f"{name}: нет ни одного раздела '###'")
        bad = [w for w in FORBIDDEN if w in block.lower()]
        if bad:
            problems.append(f"{name}: запрещённые слова {bad}")

    if re.search(r"(?m)^## ", cf):
        problems.append("CurseForge: внутри блока есть '## '-заголовок версии")
    if "```" in cf:
        problems.append("CurseForge: внутри блока есть тройные бэктики")

    others = sorted({v for v in VERSION_RE.findall(cf) if v != version})
    if others:
        problems.append(
            f"CurseForge: упомянуты другие версии {others} — в дельте к "
            f"опубликованной версии их быть не должно")

    # Формат CF — короткий: «что пофиксили / что добавили», без разбора причин
    # (правило владельца 11.12.2026: подробности живут в теле GitHub-релиза).
    if len(cf) > CF_MAX_CHARS:
        problems.append(
            f"CurseForge: блок {len(cf)} символов, лимит {CF_MAX_CHARS} — "
            f"в CF только короткие пункты «что пофиксили/добавили»")
    for line in cf.splitlines():
        if line.startswith("- ") and len(line) > CF_MAX_BULLET:
            problems.append(
                f"CurseForge: пункт {len(line)} символов (лимит {CF_MAX_BULLET}) — "
                f"сократи: причина и детали идут в тело GitHub-релиза")
            break

    if problems:
        print("\n".join(f"FAIL: {p}" for p in problems))
        sys.exit(1)

    if verbose:
        print("OK: оба блока годны к публикации")
        print(f"     версия в TOC: {version}")
        print(f"     RELEASE_NOTES.md: {len(gh)} символов, разделов ### {gh.count('###')}")
        print(f"     CURSEFORGE.md:    {len(cf)} символов, разделов ### {cf.count('###')}")


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    version = sys.argv[1]
    check_only = "--check-only" in sys.argv

    have = toc_version()
    if have != version:
        fail(f"версия в TOC ({have}) не совпадает с запрошенной ({version})")

    gh = github_body(version)
    cf = curseforge_block(version)
    check(version, gh, cf, verbose=not check_only)
    if check_only:
        return 0

    # Два блока для чата. Первый — как есть (это тело GH-релиза), второй — тоже
    # как есть: владельцу нужен КОПИРУЕМЫЙ текст, а не пересказ.
    print("\n===== 1. Тело GitHub-релиза (RELEASE_NOTES.md, дословно) =====")
    print(gh)
    print("\n===== 2. Поле File changelog на CurseForge (без версии в заголовке) =====")
    print(cf)
    return 0


if __name__ == "__main__":
    sys.exit(main())
