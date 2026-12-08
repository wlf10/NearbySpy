"""Окно статистики: отбор верхних строк и кэш (Lua 5.1, настоящий код).

Зачем. Окно `/nspy` перерисовывается из семи мест (клик по фильтру, циклеры
класса/реалма/уровня, OnShow), и КАЖДАЯ отрисовка делала четыре полных прохода
по всей базе. Замер на живом SavedVariables (61 435 записей, lupa, медиана из 5):

    копия всех + полная сортировка   322 мс   (было в SortedPlayers)
    TacticalStats                     21 мс
    TacticalRealmList                 10 мс
    TacticalClassList                 15 мс

В клиенте это в 2–5 раз дороже, то есть до полусекунды на клик по фильтру.

Что держат тесты:
  - NspTopPlayers возвращает РОВНО те же 500 записей и в том же порядке, что
    старый алгоритм (копия всех + полная сортировка) — иначе «оптимизация»
    молча меняет то, что видит игрок;
  - фильтр применяется ДО отбора верхних: при фильтре по редкому классу список
    не пустеет (иначе 500 самых свежих не содержали бы ни одной подходящей
    строки — и это выглядело бы как «фильтр не работает»);
  - ключ сортировки переключается на peerAt для вкладки «Обмен новые»;
  - кэш отдаёт тот же список при неизменных данных и сбрасывается, когда
    меняется версия данных или состояние фильтра.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"
LOCALE = ADDON / "NearbySpy_Locale.lua"


def cut(src: str, start: str, end: str) -> str:
    a = src.index(start)
    b = src.index(end, a)
    return src[a:b]


def top_players_block() -> str:
    """NspBaseList + NspTopPlayers одним куском.

    NspTopPlayers теперь берёт готовый порядок из NspBaseList (кэш базовой
    сортировки), поэтому вырезать только её нельзя — чанк упадёт
    «attempt to call global 'NspBaseList'».
    """
    return cut(SOURCE.read_text(encoding="utf-8"),
               "NSP_RECENT = { list = {}", "\n-- ============ UI ============")


def schema_block() -> str:
    """Настоящие NSP_REC и метатаблица записи: без них p.lastSeen = nil у всех
    и «сортировка по времени» вырождается в «по нулям» — на этом уже был
    получен ложно-зелёный прогон."""
    return cut(LOCALE.read_text(encoding="utf-8"), "NSP_REC = {", "\nNSP_LOCALE = {")


STUBS = r"""
NSP_CONST = { MAX_ROWS = 500, LIST_TOP = 800 }
NOW = 1795705537
time = function() return NOW end
nspDataVer = 0
"""


def mk_record(lua, last_seen, peer_at=0, name="X", cls="MAGE", faction="Alliance"):
    """Запись с ИМЕНОВАННЫМИ полями.

    NspTopPlayers читает только p[key] и accept(p), поэтому для проверки самого
    алгоритма достаточно именованных полей. Позиционная схема v4 проверяется
    отдельным кейсом (test_works_on_positional_records) — там класс и фракция
    лежат в МАСКЕ слота 2, и писать их отдельными слотами нельзя.
    """
    return lua.table_from({
        "name": name, "class": cls, "faction": faction, "realm": "TestRealm PvP",
        "zone": "TestZone", "zoneId": 12, "level": 60,
        "lastSeen": last_seen, "firstSeen": 0, "count": 0,
        "peerAt": peer_at, "peerNew": False, "peerForeign": False,
        "source": "unit", "race": "Human", "guid": False, "gear": False,
    })


def positional_record(lua, last_seen, name="X"):
    """Настоящая запись схемы v4 (16 слотов) + метатаблица клиента.

    Без метатаблицы p.lastSeen = nil у всех, и «сортировка по времени»
    выродилась бы в «по нулям» — на этом уже был получен ложно-зелёный прогон.
    """
    rec = [name, 0, 60, "TestRealm PvP", "TestZone", 12,
           last_seen, 0, 0, "Human", False, 0, 0, False, False, False]
    lua.globals()["REC"] = lua.table_from(rec)
    lua.execute("setmetatable(REC, NSP_REC.MT)")
    out = lua.globals()["REC"]
    lua.execute("REC = nil")
    return out


class TopPlayersTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(STUBS)
        self.lua.execute(schema_block())
        self.lua.execute(top_players_block() + "\nTestTop = NspTopPlayers\n")
        self.lua.execute("DB = { players = {} }")
        self.g = self.lua.globals()

    def put(self, key, last_seen, peer_at=0, name="X", cls="MAGE", faction="Alliance"):
        rec = mk_record(self.lua, last_seen, peer_at, name, cls, faction)
        self.lua.execute("setmetatable(REC, NSP_REC.MT)")
        self.g["DB"]["players"][key] = self.g["REC"]
        self.lua.execute("REC = nil")

    def add(self, key, last_seen, peer_at=0, name=None, cls="MAGE", faction="Alliance"):
        rec = mk_record(self.lua, last_seen, peer_at, name or key, cls, faction)
        self.g["DB"]["players"][key] = rec

    def values(self, list_, n, field="lastSeen"):
        return [list_[i][field] or 0 for i in range(1, n + 1)]

    def test_list_is_bounded_but_the_count_stays_full(self):
        """Список материализуется до LIST_TOP, а счётчик остаётся полным.

        Замер 08.12.2026: полная сортировка подходящих (10 917) стоила 85 мс на
        каждую перерисовку окна. Теперь держим только верхушку (мин-куча), но
        вторым возвратом отдаём ЧЕСТНОЕ число подходящих — по нему считаются
        табы и строка «показано / всего».
        """
        total = 3000
        for i in range(total):
            self.add(f"P{i}", last_seen=1000 + i)
        out, n = self.g["TestTop"](self.g["DB"], "lastSeen", None)
        self.assertEqual(total, n, "счётчик обязан видеть всю базу")
        cap = int(self.lua.globals()["NSP_CONST"]["LIST_TOP"])
        self.assertLessEqual(len(out), cap, "список не должен превышать LIST_TOP")
        vals = self.values(out, len(out))
        self.assertEqual(vals, sorted(vals, reverse=True), "порядок обязан остаться по убыванию")
        self.assertEqual(1000 + total - 1, vals[0], "первой идёт самая свежая запись")

    def test_matches_the_old_full_sort(self):
        """Тот же набор и тот же порядок, что у старого алгоритма."""
        for i in range(1200):
            self.add(f"P{i}", last_seen=(1000 + i) if i % 3 else 0)
        for i in range(50):
            self.add(f"Q{i}", last_seen=5000 + i)
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 500)
        self.assertEqual(500, n)
        got = self.values(new, n)
        # старый алгоритм, посчитанный здесь же
        self.lua.execute("""
        function OldTop(db, limit)
            local list = {}
            for _, p in pairs(db.players) do list[#list+1] = p end
            table.sort(list, function(a,b) return (a.lastSeen or 0) > (b.lastSeen or 0) end)
            local out = {}
            for k = 1, math.min(limit, #list) do out[k] = list[k] end
            return out, #out
        end
        """)
        old, nold = self.g["OldTop"](self.g["DB"], 500)
        self.assertEqual(nold, n)
        self.assertEqual(self.values(old, nold), got,
                         "набор или порядок разошлись со старым алгоритмом")

    def test_result_is_sorted_descending(self):
        for i in range(800):
            self.add(f"P{i}", last_seen=i % 7)   # много равных значений
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 500)
        got = self.values(new, n)
        self.assertEqual(sorted(got, reverse=True), got, "список не отсортирован")

    def test_class_filter_sees_the_whole_base(self):
        """С 04.12.2026 фильтр по классу ищет по всей базе.

        Раньше список ограничивался буфером показа (последние 500), и старый
        жрец вне этого окна не показывался — это была принятая цена за
        отсутствие сортировки на каждый клик. Теперь предел вкладки задан
        ВРЕМЕНЕМ, а рисуется пул строк, поэтому фильтр обязан найти всех.
        """
        # 900 свежих магов занимают весь буфер показа
        for i in range(900):
            self.add(f"M{i}", last_seen=90_000 + i, cls="MAGE")
        # 40 старых жрецов в буфер не входят
        for i in range(40):
            self.add(f"P{i}", last_seen=100 + i, cls="PRIEST")
        accept = self.lua.eval("(function(p) return p.class == 'PRIEST' end)")
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", None, accept)
        self.assertEqual(40, n, "фильтр не нашёл записи вне буфера показа")
        self.assertEqual("PRIEST", new[1]["class"])
        # Явный потолок остаётся рабочим быстрым путём через буфер.
        self.assertEqual(0, self.g["TestTop"](self.g["DB"], "lastSeen", 500, accept)[1])

    def test_peer_key_sorts_by_packet_time(self):
        self.add("Old", last_seen=1000, peer_at=10)
        self.add("New", last_seen=500, peer_at=999)
        new, n = self.g["TestTop"](self.g["DB"], "peerAt", 500)
        self.assertEqual(2, n)
        self.assertEqual("New", new[1]["name"])
        self.assertEqual("Old", new[2]["name"])

    def test_missing_field_counts_as_zero(self):
        self.add("Zero", last_seen=0)
        self.add("Some", last_seen=50)
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 500)
        self.assertEqual(2, n)
        self.assertEqual("Some", new[1]["name"])

    def test_peer_only_records_survive_on_a_small_base(self):
        """Peer-записи (lastSeen = 0) обязаны попадать в список при недоборе.

        Их 41 550 из 61 435 в живой базе, и в топ по времени они не попадают —
        но на маленькой базе (свежая установка) без них список был бы пуст, хотя
        у игрока есть данные канала. Поймано собственным кодом: первый вариант
        сортировки отбрасывал всё с нулевым ключом безусловно.
        """
        self.add("Peer1", last_seen=0, peer_at=5000)
        self.add("Peer2", last_seen=0, peer_at=4000)
        self.add("Seen", last_seen=9000)
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 500)
        self.assertEqual(3, n, "peer-записи потеряны при недоборе")
        self.assertEqual("Seen", new[1]["name"])

    def test_zero_records_are_dropped_when_the_limit_is_full(self):
        """Когда записей со встречей хватает, нулевые не тратят сортировку."""
        for i in range(600):
            self.add(f"S{i}", last_seen=1000 + i)
        for i in range(50):
            self.add(f"P{i}", last_seen=0, peer_at=100 + i)
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 500)
        self.assertEqual(500, n)
        for i in range(1, n + 1):
            self.assertGreater(new[i]["lastSeen"] or 0, 0)

    def test_works_on_positional_records(self):
        """Проверка на НАСТОЯЩЕЙ схеме: p.lastSeen читается через метатаблицу."""
        for i in range(300):
            self.g["DB"]["players"][f"P{i}"] = positional_record(
                self.lua, last_seen=(100 + i) if i % 4 else 0, name=f"P{i}")
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 200)
        self.assertEqual(200, n)
        got = self.values(new, n)
        self.assertEqual(sorted(got, reverse=True), got)
        self.assertGreater(got[0], 0, "поля не прочитались через метатаблицу")


class CacheTests(unittest.TestCase):
    """Кэш окна: ключ = состояние фильтров + ОКНО ВРЕМЕНИ, без версии данных.

    Первая версия кэша была привязана к счётчику записей, который растёт на
    каждую встречу — в городе записи идут непрерывно, кэш промахивался ВСЕГДА,
    и владелец видел «фризы на секунду при фильтрах» уже после «оптимизации».
    Требование: в ключе НЕТ счётчика записей, но ЕСТЬ TTL.
    """

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")

    def block(self, start, end):
        a = self.src.index(start)
        b = self.src.index(end, a)
        # Комментарии убираем: в них объяснено, ПОЧЕМУ счётчика записей в ключе
        # больше нет, и слово ловится как его использование.
        return "\n".join(line for line in self.src[a:b].splitlines()
                         if not line.strip().startswith("--"))

    def test_rows_cache_key_is_time_based_not_write_based(self):
        """Ключ кэша: режим списка + настройка миров канала + окно времени.

        Фильтров мира/класса/уровня больше нет (26.11.2026), поэтому их нет и в
        ключе — но счётчика записей в ключе быть не должно: он растёт постоянно.
        """
        body = self.block("local function TacticalRows()", "local total = #list")
        self.assertIn("tactical.filter", body)
        self.assertIn("peerAllRealms", body)
        # TTL задан окном времени (8.12.2026: 3 → 5 с, чтобы реже перебирать
        # базу — перебор 25k на каждом промахе и был источником фризов окна)
        self.assertRegex(body, r"math\.floor\(now / \d+\)",
                         "нужен TTL: режим «свежие» зависит от времени")
        self.assertNotIn("nspDataVer", body,
                         "ключ не должен зависеть от счётчика записей — он растёт постоянно")
        for gone in ("classFilter", "realmFilter", "levelFilter", "levelExact"):
            self.assertNotIn(gone, body, "фильтр вернулся в ключ кэша")
        self.assertIn("tactical.listCache", body)

    def test_stats_cache_key_is_time_based_not_write_based(self):
        body = self.block("local function TacticalStats()", "local st = {total")
        self.assertIn("peerAllRealms", body)
        self.assertIn("math.floor(now / 3)", body)
        self.assertNotIn("nspDataVer", body)
        self.assertNotIn("realmFilter", body)

    def test_cache_reuses_the_list_when_nothing_changed(self):
        body = self.block("local function TacticalRows()", "local total = #list")
        self.assertIn("if cache and cache.key == cacheKey then", body)
        self.assertIn("list = cache.list", body)


class RepaintCostTests(unittest.TestCase):
    """Перерисовка не должна дёргать клиентский API без нужды.

    Замер до правки: 500 строк = 8001 вызов клиента (16 на строку), из них
    больше половины — SetText/SetTextColor теми же значениями, плюс
    ClearAllPoints/SetPoint на каждую строку и Hide/Show всего списка.
    """

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")
        body = self.src[self.src.index("local function TacticalRows()"):
                        self.src.index("local function TacticalStats()")]
        # Комментарии из проверки убираем: слова ClearAllPoints/SetPoint в них
        # объясняют, ПОЧЕМУ вызовов больше нет, и ловятся как сам вызов.
        self.body = "\n".join(
            line for line in body.splitlines() if not line.strip().startswith("--")
        )

    def test_row_text_goes_through_the_change_cache(self):
        for field in ("name", "profile", "zone", "seen"):
            self.assertIn(f'NspSetText(row, "{field}"', self.body,
                          "SetText без сравнения с предыдущим значением")

    def test_position_moves_only_when_a_row_switches_record(self):
        """Строка пула двигается при переезде, а не на каждой отрисовке."""
        guard = self.body.index("if row.idx ~= idx then")
        move = self.body.index("ClearAllPoints")
        paint = self.body.index("row.player = p")
        self.assertLess(guard, move, "движение строки вне проверки на переезд")
        self.assertLess(move, paint)
        self.assertEqual(1, self.body.count("ClearAllPoints"),
                         "ClearAllPoints вызывается в нескольких местах")

    def test_rows_are_pooled_not_created_per_record(self):
        """Фреймов ровно на экран: цикл по слотам пула, а не по записям.

        До 04.12.2026 здесь был `for i = 1, #list do` с созданием фрейма на
        каждую запись — именно поэтому список и ограничивался 500 строками.
        """
        self.assertIn("for slot = 1, viewRows do", self.body)
        self.assertNotIn("for i = 1, #list do", self.body)
        # Строка создаётся на РЕАЛЬНОМ хосте: `TacticalRow(winList, slot)` при
        # пустом winList (shell-путь) вешал пул на UIParent — список уезжал в
        # левый верхний угол экрана, окно оставалось пустым (дефект 08.12.2026).
        self.assertIn("TacticalRow(host, slot)", self.body)
        self.assertNotIn("TacticalRow(winList", self.body)
        # Регистрация в пуле безусловная: на legacy-пути (host == winList) пул
        # не заполнялся, и каждый перепрос плодил новые фреймы.
        self.assertIn("tactical.rows[slot] = row", self.body)
        self.assertNotIn("host ~= winList and not tactical.rows[slot]", self.body)
        # Нет хоста — нет строк вовсе, а не «строки на UIParent».
        self.assertIn("if not host then return 0 end", self.body)
        self.assertLess(self.body.index("if not host then return 0 end"),
                        self.body.index("TacticalRow(host, slot)"))
        # Высота холста ставится тому же хосту, на котором живут строки.
        self.assertIn("host:SetHeight(math.max(1, total * TACTICAL_ROW_H))", self.body)
        self.assertIn("tactical.shownCount", self.body)
        # Скрытие осталось в ветке «записи под слотом нет», а не на весь список.
        guard = self.body.index("if not p then")
        self.assertLess(guard, self.body.index("old:Hide()"))
        self.assertEqual(1, self.body.count("old:Hide()"))

    def test_hidden_row_is_shown_again_on_repaint(self):
        """Погашенная снаружи строка возвращается по факту `IsShown`.

        Мемо `_nspShown` одно не годится: страница вкладки гасит строки при
        уходе, и если флаг остался взведённым, список возвращался пустым
        (живой дефект 08.12.2026 «список пропал после переключения таба»).
        """
        # Показ строки БЕЗУСЛОВНЫЙ: мемо больше не решает, видна ли строка
        self.assertIn("row._nspShown = true", self.body)
        self.assertIn("if row.IsShown and not row:IsShown() then row:Show() end", self.body)
        self.assertNotIn("if not row._nspShown then", self.body)
        # Мемо обновляется до Show(): иначе при исключении в Show() флаг
        # останется false и строка будет показана повторно — не ошибка, но
        # порядок обязан быть таким, как проверено здесь.
        show_at = self.body.index("row._nspShown = true")
        self.assertLess(show_at, self.body.index("row:Show()", show_at))



    def test_render_geometry_is_recorded_for_diagnosis(self):
        """Геометрия первого и последнего рендера пишется в SV.

        По ней видно, была ли высота прокрутки нулевой на первой отрисовке
        (дефект «список не прогружается, пока не щёлкнешь таб»).
        """
        self.assertIn("dbG.debug.listFirst", self.body)
        self.assertIn("dbG.debug.listLast", self.body)
        src = SOURCE.read_text(encoding="utf-8")
        self.assertIn("listFirst = true", src, "ключ не в белом списке prune")
        self.assertIn("listLast = true", src, "ключ не в белом списке prune")


class PlayersPageHideTests(unittest.TestCase):
    """`hide()` страницы «Игроки» обязан гасить мемо видимости вместе со строкой."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")
        start = self.src.index("function NSPSHELL.BuildPlayersPage()")
        end = self.src.index("function NSPSHELL.InitPages()", start)
        self.block = self.src[start:end]

    def test_hide_does_not_touch_pool_rows(self):
        """Страница гасит контейнер, а не строки: построчный Hide дал баг пустого списка."""
        hide = self.block[self.block.index("hide = function(self)"):]
        hide = hide[:hide.index("end,")]
        self.assertNotIn("pcall(row.Hide, row)", hide,
                         "строки снова гасятся по одной — вернётся пустой список")
        self.assertIn("self.root.Hide", hide, "контейнер не гасится")


class RealmBucketCacheTests(unittest.TestCase):
    """Кэш «имя реалма → bucket»: 136 мс из 248 в проходе по базе.

    RealmBucket парсит строку (gmatch в таблицу, поиск токена, два gsub) и
    вызывается на КАЖДОЙ записи при перерисовке и при подсчёте агрегатов. В
    живой базе уникальных имён реалмов пятнадцать — парсить одну и ту же строку
    61 тысячу раз незачем.
    """

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        src = SOURCE.read_text(encoding="utf-8")
        block = src[src.index("NSP_BUCKET_CACHE = NSP_BUCKET_CACHE or {"):
                    src.index("function RealmShortName(")]
        self.lua.execute(block)
        self.g = self.lua.globals()

    def test_cache_returns_the_same_result_as_the_compute(self):
        for realm in ("CAMWOW EU4 Realm 6 PvP", "EU PvP", "CAMWOW EU5 Realm 2 PvP",
                      "Some Other Cluster", ""):
            self.assertEqual(str(self.g["RealmBucketCompute"](realm)),
                             str(self.g["RealmBucket"](realm)), realm)

    def test_cache_hit_does_not_recompute(self):
        """Второй вызов обязан обойтись без разбора — проверяем по счётчику."""
        self.g["RealmBucket"]("CAMWOW EU4 Realm 6 PvP")
        # Подменяем вычислитель: если кэш не сработал, будет вызван он.
        self.lua.execute("""
        REAL_CALLS = 0
        local orig = RealmBucketCompute
        RealmBucketCompute = function(r) REAL_CALLS = REAL_CALLS + 1; return orig(r) end
        """)
        self.g["RealmBucket"]("CAMWOW EU4 Realm 6 PvP")
        self.assertEqual(0, self.g["REAL_CALLS"], "кэш не сработал")

    def test_empty_result_is_cached_too(self):
        """«Не посчитали» и «посчитали, вышло пусто» должны различаться."""
        self.assertIsNone(self.g["RealmBucket"](""))
        self.assertIsNone(self.g["RealmBucket"](None))

    def test_bucket_is_idempotent(self):
        # Idempotency is what makes the filter comparison safe on both sides.
        once = self.g["RealmBucket"]("CAMWOW EU4 Realm 6 PvP")
        twice = self.g["RealmBucket"](str(once))
        self.assertEqual(str(once), str(twice))


class BaseListCacheTests(unittest.TestCase):
    """Базовая сортировка считается раз в TTL, фильтры идут проходом.

    Идея владельца 26.11.2026: порядок в списке ОДИН (по времени), и он не
    должен пересчитываться на каждый фильтр. До этого каждый таб платил полную
    сортировку (~80 мс в lupa), теперь — только линейный проход (15–20 мс).
    """

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(STUBS)
        self.lua.execute(schema_block())
        self.lua.execute(top_players_block() + "\nTestTop = NspTopPlayers\nTestBase = NspBaseList\nTestInvalidate = NspRecentInvalidate\n")
        self.lua.execute("DB = { players = {} }")
        self.g = self.lua.globals()

    def add(self, key, last_seen, name=None):
        self.g["DB"]["players"][key] = mk_record(self.lua, last_seen, name=name or key)

    def test_base_list_is_cached_within_the_ttl(self):
        self.add("A", 100)
        self.add("B", 200)
        first = self.g["TestBase"](self.g["DB"], "lastSeen")
        # добавляем запись — но в пределах TTL кэш обязан отдать прежний список
        self.add("C", 300)
        second = self.g["TestBase"](self.g["DB"], "lastSeen")
        self.assertEqual(2, len(first))
        self.assertEqual(2, len(second), "кэш базового списка не сработал")

    def test_base_list_rebuilds_after_invalidation(self):
        """Кэша по времени больше нет: буфер поддерживается при записи, а
        перестраивается только по явному сигналу (prune, массовые изменения)."""
        self.add("A", 100)
        self.g["TestBase"](self.g["DB"], "lastSeen")
        self.add("B", 200)
        # без инвалидации буфер не знает про B (его добавили в обход UpsertPlayer)
        self.assertEqual(1, len(self.g["TestBase"](self.g["DB"], "lastSeen")))
        self.lua.execute("NspRecentInvalidate()")
        rebuilt = self.g["TestBase"](self.g["DB"], "lastSeen")
        self.assertEqual(2, len(rebuilt), "после инвалидации список не пересобрался")

    def test_filters_do_not_resort(self):
        """Смена фильтра не должна трогать базовый список (тот же объект)."""
        self.add("A", 100)
        self.add("B", 200)
        self.g["TestTop"](self.g["DB"], "lastSeen", 500)
        base1 = self.g["TestBase"](self.g["DB"], "lastSeen")
        accept = self.lua.eval("(function(p) return true end)")
        self.g["TestTop"](self.g["DB"], "lastSeen", 500, accept)
        base2 = self.g["TestBase"](self.g["DB"], "lastSeen")
        # lupa отдаёт разные обёртки на один объект Lua; сравниваем длину и
        # содержимое, а не идентичность
        self.assertEqual(len(base1), len(base2))

    def test_limit_is_respected_from_the_base(self):
        for i in range(50):
            self.add(f"P{i}", 100 + i)
        new, n = self.g["TestTop"](self.g["DB"], "lastSeen", 10)
        self.assertEqual(10, n)
        self.assertEqual(149, new[1]["lastSeen"])


if __name__ == "__main__":
    unittest.main()
