--[[
    NearbySpy 1.5.2 — UI localization table.

    Extracted from NearbySpy.lua (09.11.2026) to free the Lua 5.1 limit of 200
    top-level locals: the main chunk was one local away from failing to compile
    ("main function has more than 200 local variables"), and any new UI feature
    needs a local of its own.

    The table is loaded BEFORE NearbySpy.lua (see NearbySpy.toc) and is read
    through the global NSP_LOCALE. Only user-facing strings live here; debug
    messages stay in the main file in English.
--]]

-- Shared with the main chunk: NearbySpy.lua reads the table through this
-- global. A plain global (not a local) is deliberate — the two files are
-- separate chunks, so a local in one is invisible to the other.
-- Shared constants (09.11.2026): the main chunk sits at the Lua 5.1 limit
-- of 200 top-level locals, so plain constants live in a table here.
NSP_CONST = {
    -- версия раскладки плана скана: сменилась — сохранённый план не продолжаем
    SCAN_PLAN_VER = 3,
    -- уровневый скан начинается с 3-го уровня: 1-2 — это в основном брошенные
    -- и мёртвые персонажи, запросы по ним тратят канал впустую (07.12.2026)
    SCAN_MIN_LEVEL = 3,
    PREFIX = "|cff33ff99NearbySpy|r: ",
    REAP_SECONDS = 600,
    TICK_SECONDS = 2,
    WHO_CAP = 50,
    MAX_ROWS = 500,
    -- Потолок списка окна (04.12.2026): теперь это ТОЛЬКО предохранитель от
    -- абсурда, а не продуктовое ограничение. Список каждой вкладки задан
    -- ВРЕМЕНЕМ (сессия / пять минут / вся база), а рисуется пулом строк, поэтому
    -- длина списка больше не связана с числом фреймов в клиенте.
    LIST_MAX = 20000,
    -- Сколько строк СПИСКА вообще материализуем (08.12.2026): в видимой области
    -- ~26 строк, остальное — прокрутка; полная сортировка базы на каждую
    -- перерисовку стоила 85 мс и давала фризы окна. Поиск по имени — отдельно.
    LIST_TOP = 800,
    -- Сколько дней запись игрока живёт в SavedVariables по умолчанию.
    -- Память в клиенте держится ЧИСЛОМ записей, а не их полями (Lua не отдаёт
    -- hash-часть таблицы при удалении полей), поэтому единственный способ
    -- удержать базу в разумных размерах — срок хранения. 0 = не чистить.
    RETAIN_DAYS = 7,
    -- ── Потолок записей в SavedVariables (30.11.2026) ────────────────────────
    -- Зачем: 29.11.2026 база перестала загружаться. В логе клиента
    --   [E][Lua] Error loading .../NearbySpy.lua: constant table overflow
    -- а аддон, не увидев таблицу, поднял пустую и записал её поверх старой —
    -- 59 375 записей превратились в 0 без единого слова в чат.
    -- SavedVariables грузится как ОДИН Lua-чанк, а в Lua 5.1 пул констант на
    -- функцию ограничен 262 143. Замер пробником (scripts/sv_limit_probe.py),
    -- 16-слотовая раскладка: порог загрузки ~52 890 записей.
    -- 25 000 записей — это ~125 000 констант (48 % предела) и ~8.7 МБ файла:
    -- вчетверо ниже потолка по константам, вдвое — по количеству записей.
    -- ИСТОРИЯ: 29.11.2026 база 59 375 записей перестала грузиться
    -- (`constant table overflow`) и аддон записал поверх файла ПУСТУЮ базу —
    -- молча. Поэтому запас обязан быть кратным, а не «до потолка».
    -- Статистику базы держит не этот список, а снимок сайта (NearbySpy_Data),
    -- поэтому локально нужны только свежие записи, которые видны в таблице.
    REC_CAP = 25000,
    -- Вытеснение амортизированное: раз в столько НОВЫХ записей, а не на каждую.
    -- Сортировка 10 тыс. записей на каждое вписывание съела бы весь выигрыш.
    REC_EVICT_SLACK = 1000,
    GROUP_TROTTLE = 10,
    GUILD_REFRESH = 600,
    LEVEL_CHART_H = 56,
    CLASS_BARS = 3,
    PROBE_MAX_EVENTS = 4,
    PROBE_MAX_ITEMS = 8,
    PROBE_TIP_ITEMS = 3,
    PROBE_TIP_LINES = 12,
    -- Запрос базы у пиров (Q1, 24.11.2026). Канал держит ~50 сообщений в
    -- минуту (шаг слива 1.2 с), в сообщение влезает 5 записей — то есть канал
    -- отдаёт ~250 записей в минуту. Верхушка по свежести, окно запроса
    -- клампится, чтобы один пакет не просил «всё за год».
    --
    -- ⚠️ 15 было посчитано под СТАРЫЙ транспорт (24.11.2026): ответ уходил в
    -- канал чата, его видели живые люди, и 15 записей = 3 сообщения в общий чат.
    -- С 1.6.5 ответ идёт аддон-сообщением и в чат не попадает вовсе — причина
    -- ограничения исчезла, а число осталось. Пересчитано 27.11.2026 по живому
    -- SV: запись N7 — медиана 37, p90 46 байт, 5 записей в сообщении.
    -- 300 записей = 60 сообщений = ~72 с канала.
    -- 600 (29.11.2026, просьба владельца «давай до 600 подними»): 120 сообщений
    -- ≈ 2.5 минуты канала при шаге слива 1.2 с. Окно приёма 15 минут это
    -- покрывает с запасом даже при серверном троттлинге. Живой замер окна: за
    -- 3 часа у одного пира 506 годных записей, то есть 300 отдавали только часть
    -- топа, а 600 забирает их целиком.
    ASK_ROWS = 600,
    ASK_GEAR = 5,
    -- Ёмкость и время жизни очереди ОТВЕТОВ на запрос (27.11.2026). Отдельно от
    -- рядовых встреч (PEER_QUEUE_MAX = 150): ответ встаёт залпом на ASK_ROWS строк.
    -- Отсюда потолок = ASK_ROWS + запас: 600 строк ответа + до ASK_GEAR
    -- снапшотов, а не 320 при 600 строках — иначе хвост ответа молча терялся бы
    -- на собственной ёмкости очереди. Вытеснению не подлежит, TTL выше, потому
    -- что при серверном троттлинге слив 120 сообщений растягивается.
    PEER_ANSWER_MAX = 640,
    PEER_ANSWER_TTL = 1500,
    -- ── Приём: ДВА лимита вместо одного (29.11.2026) ─────────────────────────
    -- Ответ на /nspy ask встаёт залпом до 120 сообщений. Общий счётчик на 120
    -- в минуту делил этот залп с живым обменом в столице (30–50/мин), и живые
    -- пакеты отбивались «rate limit» — данные терялись молча, а виноватым
    -- выглядел канал. Теперь у ответов свой счётчик.
    PEER_IN_MAX = 120,
    -- Адаптивный тормоз канала (07.12.2026): канал широковещательный, поэтому
    -- при N клиентах каждый получает N×50 сообщений в минуту. Пороги включают
    -- приглушение СВОЕЙ отправки: quiet — не чаще одного сообщения в GAP секунд,
    -- mute — обычные записи не отправляем вовсе (читаем и отвечаем на ask).
    PEER_BRAKE_QUIET = 40,    -- входящих сообщений в минуту
    PEER_BRAKE_MUTE = 120,
    PEER_BRAKE_GAP = 60,      -- с между отправками в режиме quiet
    PEER_IN_ANSWER_MAX = 240,
    -- Предохранитель на всё вместе: без него флуд просто делится на два
    -- счётчика и проходит вдвое охотнее, чем раньше. Считается по СУММЕ двух
    -- корзин, поэтому 300 — это реальный потолок (~170/мин в жизни: два
    -- одновременных ответа по 60 плюс живой обмен 50). Сумма корзин (120+240)
    -- его выше, так что предохранитель не декоративный.
    PEER_IN_TOTAL_MAX = 300,
    -- ── Справедливый слот живому обмену (29.11.2026) ─────────────────────────
    -- Пока голова очереди — ответ, он занимает ЕДИНСТВЕННЫЙ слот слива: 600
    -- строк = 120 сообщений = ~2.4 минуты, и всё это время живые встречи
    -- стоят неотправленными. Каждый N-й слот отдаётся рядовой записи, если она
    -- есть в очереди; ответ от этого удлиняется на ~10% и перестаёт быть
    -- пробкой. Пропускную способность это НЕ поднимает (канал держит ~65
    -- сообщений в минуту) — только убирает задержку живого трафика.
    PEER_ANS_STREAK = 10,
    -- ── Обход пиров по очереди: /nspy askall (29.11.2026) ────────────────────
    -- Следующий запрос ставится, когда очередь разгрузилась (иначе ответы
    -- нескольких пиров идут одновременно и упираются в канал) и прошёл шаг.
    ASK_ALL_GAP = 45,
    ASK_ALL_QUEUE_LOW = 8,
    -- Свежесть пира для обхода (02.12.2026). Канал не отдаёт список участников,
    -- единственный признак «он в игре» — время последнего пакета от него. Себя
    -- каждый клиент публикует раз в NSP_SELF_GAP = 1800 с, поэтому живой пир
    -- моложе 30 минут всегда; 45 минут — запас на застрявшую очередь у него.
    -- Раньше обход брал накопительный счётчик отправителей БЕЗ времени и
    -- спрашивал тех, кто вышел из игры сутки назад (живой SV: 166 имён, 91 393
    -- пакета за всё время, из них в канале сидел один человек).
    ASK_ALL_FRESH = 2700,
    ASK_GAP = 180,
    ASK_SENDER_GAP = 600,
    ASK_JITTER = 45,
    ASK_MIN = 5,
    ASK_MAX = 1440,
    -- Адресный запрос (24.11.2026): спрашивать можно у конкретного игрока, чтобы
    -- обходить пиров по одному и не заливать канал залпом ответов.
    -- 8 → 32 (29.11.2026): обход /nspy askall держит открытым запрос КАЖДОГО
    -- спрошенного до истечения окна (15 мин). При потолке 8 девятый запрос
    -- вытеснял первый, и ответ от вытесненного пира прилетал «чужим» (askStray),
    -- то есть обход сам себя ломал на девятом же игроке.
    ASK_OPEN_MAX = 32,
    -- Префикс аддон-сообщений (26.11.2026). Замер транспорта зондом
    -- NSGateProbe на 1.60.1.70291:
    --   • hardware-гейта НЕТ — отправка из C_Timer проходит без клика по миру,
    --     тогда как контрольный SendChatMessage в те же секунды отбивается;
    --   • предел 255 байт, превышение обрезается МОЛЧА при res=0;
    --   • частота: пачка ~10, устойчиво ~1/с (~65/мин). Шаг слива не меньше 1 с.
    -- Имя ≤16 символов, только буквы и цифры — требование клиента.
    PEER_PREFIX = "NearbySpy",
    -- Обмен «id мира ; имя мира» (30.11.2026). Отдельный префикс, а не поле
    -- основного протокола: старые версии на него не подписаны и не ломаются, а
    -- новый приём разбирает формат целиком сам.
    SID_PREFIX = "NearbySpySID",
    -- Шаг слива очереди через таймер. 1 с = 60/мин при измеренном потолке ~65/мин
    -- — впритык, поэтому 1.2 с (50/мин) с запасом. Меньше секунды нельзя: всё
    -- сверх одного сообщения в секунду сервер выбрасывает молча.
    PEER_TIMER_STEP = 1.2,
    ASK_TARGET_GAP = 20,
    -- Сколько ждём ответ на запрос. Было 180 с, и этого мало: ответ встаёт в
    -- ХВОСТ очереди отправителя, а её слив идёт по одному сообщению на PEER_GAP
    -- (10 с, 7 при загруженной) → при полной очереди ответ физически не может
    -- прийти раньше 7–10 минут. Живой замер 26.11.2026: 30 ответов успели,
    -- 14 отбиты по закрытому окну. 900 с покрывает худший случай полной
    -- очереди (60 × 10 с = 600 с) и остаётся конечным.
    ASK_OPEN_TTL = 900,
    -- Через сколько сообщить игроку, что ответа всё ещё нет (29.11.2026).
    -- Окно запроса 15 минут, и всё это время раньше не было ни слова: живой SV
    -- показал askSent=1, askIn=0 и полную тишину в чате — игрок прочитал это как
    -- «команда не работает». 120 с: приёмочный джиттер пира ≤ ASK_JITTER (45 с),
    -- плюс запас на слив очереди, поэтому более ранний порог врал бы.
    ASK_QUIET = 120,
    -- Задержка отложенной перерисовки окна (29.11.2026). Вызовы из приёма
    -- склеиваются по ней: одна перерисовка на пачку записей, а не на запись.
    -- 2 с — заметно как «обновляется само», и при этом не мельтешит.
    -- 2 → 3 с (08.12.2026): владелец видел фризы через равный интервал — это
    -- была перерисовка на каждый приход данных; реже и дешевле
    REPAINT_DELAY = 3,
    ASK_TARGET_GAP = 20,
    -- Раскладка окна игроков. Одно место на всё окно: шапка таблицы и строки
    -- обязаны брать КОЛОНКИ из одних чисел, иначе при любой правке ширины
    -- заголовки уезжают относительно данных (проверяется тестом колонок).
    WIN_W = 880, WIN_H = 800,     -- окно целиком (было 700x668)
    LIST_W = 812,                 -- ширина строки/контента, WIN_W - 68
    TOOLBAR_W = 848,              -- ширина тулбара и шапки таблицы, WIN_W - 32
    -- Иконки строки: класс и герб фракции. Место занимает КАЖДАЯ строка (у
    -- записи без фракции текстура просто скрыта), иначе строки прыгали бы по
    -- отступу (см. window-row-layout). Размеры — константами: подгонка «поменьше»
    -- должна быть правкой одного числа, а не пересчётом анкоров.
    COL_CLASS_X = 5, COL_CLASS_ICON = 20,
    COL_FACTION_X = 28, COL_FACTION_W = 16,
    COL_NAME_X = 48, COL_NAME_W = 180,
    COL_PROF_X = 228, COL_PROF_W = 170,
    COL_ZONE_X = 402, COL_ZONE_W = 268,
    COL_SEEN_X = 674, COL_SEEN_W = 132,
    -- Второй ряд вкладки «Игроки» выровнен по верхним карточкам (08.12.2026):
    -- график = ширина ДВУХ карточек с зазором, панель классов = ширина третьей.
    -- Значения соответствуют странице 876 px (карточка 277): график 562,
    -- классы 277 от x=586. В коде ширины считаются от родителя, эти числа —
    -- точка отсчёта для проверок и документации.
    CHART_W = 562,                 -- гистограмма уровней = 2 карточки + зазор
    -- Шаг столбца растянут так, чтобы 60 уровней заполняли панель ЦЕЛИКОМ:
    -- 9 (отступ) + 60*9.2 ≈ 561 из 572. Целый шаг 9 оставлял бы 25px пустоты
    -- справа, а кнопка клика по уровню — это и есть ширина шага.
    CHART_STEP = 9.0,              -- (CHART_W - 22) / 60 — столбцы заполняют панель
    CLASSES_X = 586, CLASSES_W = 277,  -- панель классов = третья карточка
    ROW_COL_W = 259,              -- строка в панели классов = CLASSES_W - 18
    -- Табы фильтров в тулбаре. Ширина считается от САМОЙ ДЛИННОЙ подписи:
    -- подпись рисуется GameFontNormal (12pt, порог small — 7), и в frFR
    -- "Partage nouveaux 1451" занимает ~137px. В 106px она переносилась на
    -- вторую строку внутри кнопки высотой 25px (10.11.2026).
    -- 5 табов: X0 + 4*STEP + W должны кончаться ДО счётчика справа.
    FILTER_X0 = 4, FILTER_W = 152, FILTER_STEP = 155,
    COUNT_X = 8,                  -- отступ счётчика "показано / всего" от правого края
}

-- ===================== Позиционная схема записи игрока =====================
-- Зачем: база игроков — единственный раздел SavedVariables, который растёт с
-- числом встреч. Замер на живом файле (81 347 записей): hash-запись со всеми
-- именованными полями занимает ~1.3 КБ памяти, весь раздел 104.8 МБ из 113.
-- Позиционный массив из тех же 23 значений стоит 0.4 КБ — на той же базе
-- 32.2 МБ (−55%). Причина: в hash-таблице Lua держит ключ-строку и узел на
-- КАЖДОЕ поле, тогда как array-часть — просто вектор значений.
--
-- Важные свойства этой схемы (проверены замером, не на глаз):
--   • общая метатаблица на все записи стоит 0 МБ, поэтому старый код
--     `p.class`, `p.level` продолжает работать без единой правки;
--   • справочники реалмов/зон и коды вместо строк НЕ нужны — экономии не дают
--     (32.2 и 32.2 МБ): `pairs()` каждый раз интернирует строку, так что
--     дедупликация через индексы только усложняла бы чтение;
--   • `nil` внутри массива обрывает `#` и сериализацию, поэтому «нет данных»
--     хранится как `false`, а на чтении (__index) превращается обратно в nil;
--   • `0` остаётся `0` — он truthy в Lua, поэтому сентинел «профиль, а не
--     встреча» (count = 0) не путается с отсутствием поля;
--   • метатаблица НЕ сохраняется в SavedVariables (клиент пишет только данные),
--     поэтому при загрузке её навешивает NspMigrateRecords.
--
-- Порядок слотов менять нельзя: он записан в файлах игроков. Новые поля —
-- только В КОНЕЦ, и старые, уже сохранённые записи, обязаны продолжать читаться.
--
-- v3 (2026-11-24): убраны два слота, которые дублировали уже имеющиеся данные.
--   classLoc — локализованное имя класса выводится из `class` через
--     ClassLocFromFile (ClassDisplayName уже так и делает), а в файле оно
--     занимало 0.86 МБ (24 значения на 9 классов: русский + английский);
--   key — совпадал с ключом таблицы в 100% живых записей (55 768 из 55 768).
--     Inspect его НЕ читает из записи: он передаёт ключ сам (J.Request(unit, key)
--     → pending.key), поэтому слот был чистым балластом на 2.09 МБ.
-- Удаление слота — это ещё и память клиента: array-часть записи короче на два
-- TValue (16 байт каждый), а записей десятки тысяч.
--
-- Записи v2 (23 слота) читаются миграцией NspMigrateRecords: раскладка ниже
-- сохранена в NSP_REC.V2 именно для неё.
-- v4 (2026-11-24): 16 слотов. Память клиента падает не от каждого снятого
-- поля, а только при переходе через границу блока: array-часть таблицы в
-- Lua 5.1 выделяется под ближайшую степень двойки, поэтому 17–32 слота
-- занимают одинаково. Замер на 53 570 записях (tests/bench_record_memory.py):
--   23 слота → 30.43 МБ, 21 → 30.43 МБ, 16 → 17.35 МБ, 33 → 56.58 МБ.
-- Отсюда пакет ровно до 16:
--   class + faction + source + sex → одно число-маска cfs (4 + 2 + 3 + 2 бита);
--   peerNew + peerForeign   → одно число-маска peerFlags (2 бита + askNew);
--   x, y                    → УДАЛЕНЫ: это была позиция НАБЛЮДАТЕЛЯ, а не
--     цели (PlayerXY() = GetPlayerMapPosition(mapID, "player")), и приёмники
--     их не читали вовсе — в Player struct нет полей X/Y, в таблице players
--     нет таких колонок. Мёртвый вес на 0.42 МБ.
-- Наружу поля отдаются как раньше: распаковку делает метатаблица, поэтому
-- `p.class`, `p.faction`, `p.source`, `p.peerNew` в остальном коде не меняются.
NSP_REC = {
    -- индексы слотов: имя поля -> позиция
    name = 1,
    cfs = 2,          -- маска: class | faction<<4 | source<<6 | sex<<9
    level = 3,
    realm = 4,
    zone = 5,
    zoneId = 6,
    lastSeen = 7,
    firstSeen = 8,
    count = 9,
    race = 10,
    guid = 11,
    peerAt = 12,
    peerFlags = 13,   -- маска: peerNew(1) | peerForeign(2)
    peerRealm = 14,
    peerFrom = 15,
    gear = 16,
    SLOTS = 16,
    -- Версия раскладки в SavedVariables (db.recSchema).
    -- 2 = позиционная с classLoc/key, 3 = без них, 4 = 16 слотов с масками.
    SCHEMA = 4,
}

-- Коды перечислений. Порядок НЕ менять: коды записаны в файлах игроков.
-- Незнакомое значение кодируется как 0 («нет данных») — выдумывать код для
-- новой расы/класса нельзя, иначе приёмник прочтёт её как чужую.
NSP_REC.CLASS_CODE = {
    WARRIOR = 1, PALADIN = 2, HUNTER = 3, ROGUE = 4, PRIEST = 5,
    SHAMAN = 6, MAGE = 7, WARLOCK = 8, DRUID = 9,
}
NSP_REC.CLASS_NAME = {}
-- pairs отдаёт (ключ, значение): ключ здесь ИМЯ класса, значение — код.
-- Перепутать местами легко, и тогда CLASS_NAME[7] = nil, то есть поле читается
-- пустым при том, что в файл пишется правильный код.
for name, code in pairs(NSP_REC.CLASS_CODE) do NSP_REC.CLASS_NAME[code] = name end

-- Пол персонажа: UnitSex отдаёт 1=нейтральный, 2=мужской, 3=женский.
-- В маске cfs ему отведены биты 9–10, код 0 = «не знаем» (кодов ровно 3,
-- поэтому 2 бита). Хранение в маске не меняет число слотов: раскладка v4
-- остаётся 16-слотовой, миграция приёмникам не нужна.
NSP_REC.SEX_CODE = {Male = 1, Female = 2}
NSP_REC.SEX_NAME = {[1] = "Male", [2] = "Female"}

NSP_REC.FACTION_CODE = {Alliance = 1, Horde = 2}
NSP_REC.FACTION_NAME = {[1] = "Alliance", [2] = "Horde"}

NSP_REC.SOURCE_CODE = {unit = 1, who = 2, chat = 3, peer = 4, guild = 5}
NSP_REC.SOURCE_NAME = {}
for name, code in pairs(NSP_REC.SOURCE_CODE) do NSP_REC.SOURCE_NAME[code] = name end

-- Раскладка v3 (21 слот): только для миграции. Никогда не публиковалась — это
-- внутренний шаг внутри цикла 1.6.2 (публичная нумерация: 1.6.1 → 1.6.2).
NSP_REC.V3 = {
    name = 1, class = 2, level = 3, realm = 4, zone = 5, zoneId = 6,
    lastSeen = 7, firstSeen = 8, count = 9, x = 10, y = 11, source = 12,
    race = 13, faction = 14, guid = 15, peerAt = 16, peerNew = 17,
    peerRealm = 18, peerForeign = 19, peerFrom = 20, gear = 21,
    SLOTS = 21,
}

-- Раскладка v2: только для миграции уже сохранённых файлов (23 слота).
-- Индексы здесь — ИМЕНА ПОЛЕЙ старой схемы, поэтому classLoc и key в ней есть.
NSP_REC.V2 = {
    name = 1, class = 2, classLoc = 3, level = 4, realm = 5, zone = 6, zoneId = 7,
    lastSeen = 8, firstSeen = 9, count = 10, x = 11, y = 12, source = 13,
    race = 14, faction = 15, guid = 16, peerAt = 17, peerNew = 18,
    peerRealm = 19, peerForeign = 20, peerFrom = 21, key = 22, gear = 23,
    SLOTS = 23,
}

-- Полный список ЛОГИЧЕСКИХ полей записи (не слотов): по нему миграция
-- пересобирает запись из любой старой раскладки. У поля может быть свой слот
-- (тогда позиция берётся из NSP_REC), а может не быть — class/faction/source
-- живут в маске cfs, peerNew/peerForeign — в peerFlags. Миграция смотрит на
-- NSP_REC[f]: есть слот — пишет туда, нет — пишет по имени, и это раскладывает
-- метатаблица. Так список остаётся один и не разъезжается с раскладкой.
-- Лежит здесь, а не local в NearbySpy.lua: тот чанк у потолка 200 top-level
-- locals, и лишние local'ы валят загрузку аддона целиком.
NSP_REC.FIELDS = {
    "name", "class", "level", "realm", "zone", "zoneId", "lastSeen", "firstSeen",
    "count", "race", "faction", "guid", "peerAt", "peerNew", "peerForeign",
    "askNew", "peerSelf", "peerRealm", "peerFrom", "source", "gear",
}

-- Числовые слоты: nil превращается в 0, а не в false — иначе парсер сайта
-- получил бы false там, где ждёт число (lastSeen=0 — сентинел «не встречали»).
NSP_REC.NUMERIC = {lastSeen = true, firstSeen = true, count = true}

-- Метатаблица записи: отдаёт полям их прежние имена.
--
-- С v4 три поля живут в одной маске (cfs), ещё два — во второй (peerFlags), а
-- x/y не хранятся вовсе. Распаковка здесь, а не в вызывающем коде: `p.class` и
-- `p.source` читаются в десятках мест аддона, и правка каждого была бы источником
-- тихих опечаток. Поле, которого нет (x/y), отдаётся как nil — ровно как false.
NSP_REC.MT = {
    __index = function(t, i)
        if i == "class" or i == "faction" or i == "source" then
            local m = rawget(t, NSP_REC.cfs)
            if type(m) ~= "number" then return nil end
            if i == "class" then
                local code = m % 16
                return code ~= 0 and NSP_REC.CLASS_NAME[code] or nil
            elseif i == "faction" then
                local code = math.floor(m / 16) % 4
                return code ~= 0 and NSP_REC.FACTION_NAME[code] or nil
            end
            local code = math.floor(m / 64) % 8
            return code ~= 0 and NSP_REC.SOURCE_NAME[code] or nil
        elseif i == "sex" then
            local m = rawget(t, NSP_REC.cfs)
            if type(m) ~= "number" then return nil end
            local code = math.floor(m / 512) % 4
            return code ~= 0 and NSP_REC.SEX_NAME[code] or nil
        elseif i == "peerNew" or i == "peerForeign" or i == "askNew" or i == "peerSelf" then
            local m = rawget(t, NSP_REC.peerFlags)
            if type(m) ~= "number" then return nil end
            -- Бит: 1 = запись пришла из канала и была нам новой, 2 = пришла с
            -- другого мира кластера, 4 = пришла ОТВЕТОМ на наш собственный
            -- /nspy ask (29.11.2026). Третий бит нужен, чтобы вкладка «обмен»
            -- показывала и то, что запрос принёс по УЖЕ известным игрокам: у
            -- таких записей peerNew остаётся пустым, и они были невидимы.
            -- 8 (30.11.2026) = персонаж опубликовал САМ СЕБЯ, это не встреча.
            local bit = (i == "peerNew") and 1 or (i == "peerForeign") and 2
                or (i == "askNew") and 4 or 8
            return (math.floor(m / bit) % 2 == 1) or nil
        elseif i == "x" or i == "y" then
            return nil   -- с v4 координаты наблюдателя не хранятся
        end
        local n = NSP_REC[i]
        if not n then return nil end
        local v = rawget(t, n)
        if v == false then return nil end
        return v
    end,
    __newindex = function(t, i, v)
        -- Запись масок: три поля пишутся в один слот, не затирая соседей.
        if i == "class" or i == "faction" or i == "source" then
            local m = rawget(t, NSP_REC.cfs)
            if type(m) ~= "number" then m = 0 end
            local shift, bits
            if i == "class" then shift, bits = 0, 16
            elseif i == "faction" then shift, bits = 4, 4
            else shift, bits = 6, 8 end
            local code = 0
            if v ~= nil and v ~= false then
                if i == "class" then code = NSP_REC.CLASS_CODE[v] or 0
                elseif i == "faction" then code = NSP_REC.FACTION_CODE[v] or 0
                else code = NSP_REC.SOURCE_CODE[v] or 0 end
            end
            -- вычистить прежние биты и вписать новые
            local div = 2 ^ shift
            m = m - (math.floor(m / div) % bits) * div
            rawset(t, NSP_REC.cfs, m + code * div)
            return
        end
        if i == "sex" then
            local m = rawget(t, NSP_REC.cfs)
            if type(m) ~= "number" then m = 0 end
            local code = (v ~= nil and v ~= false) and (NSP_REC.SEX_CODE[v] or 0) or 0
            -- биты 9–10: снять прежние, вписать новые, не тронув младшие
            local div = 512
            m = m - (math.floor(m / div) % 4) * div
            rawset(t, NSP_REC.cfs, m + code * div)
            return
        end
        if i == "peerNew" or i == "peerForeign" or i == "askNew" or i == "peerSelf" then
            local m = rawget(t, NSP_REC.peerFlags)
            if type(m) ~= "number" then m = 0 end
            -- Биты маски: 1 peerNew, 2 peerForeign, 4 askNew, 8 peerSelf. Пишем
            -- маской, а не арифметикой «младший/старший»: прежняя ветка для
            -- peerForeign (`m % 2 + bit * 2`) затирала биты выше второго, и
            -- третий признак молча стирался бы при любом обновлении записи.
            -- peerSelf (30.11.2026): запись пришла от САМОГО персонажа — он
            -- опубликовал себя, а не наблюдатель его встретил. Такой записи мир
            -- можно верить: у остальных realm — мир того, кто записал.
            local bit = (i == "peerNew") and 1 or (i == "peerForeign") and 2
                or (i == "askNew") and 4 or 8
            local on = (v == true or v == 1)
            local had = (math.floor(m / bit) % 2 == 1)
            if on and not had then
                m = m + bit
            elseif had and not on then
                m = m - bit
            end
            rawset(t, NSP_REC.peerFlags, m)
            return
        end
        if i == "x" or i == "y" then
            return   -- координат больше нет; запись игнорируем, как неизвестное поле
        end
        local n = NSP_REC[i]
        if not n then
            -- Неизвестное ИМЯ писать нельзя: в таблице появился бы именованный
            -- ключ, и SavedVariables записался бы словарём вместо массива —
            -- формат файла сменился бы молча. Так случилось бы с classLoc/key
            -- при любой забытой строке вида `entry.classLoc = x` после перехода
            -- на v3. Считаем в NSP_REC.unknown: поле пропало, но файл цел.
            if type(i) == "string" then
                NSP_REC.unknown = (NSP_REC.unknown or 0) + 1
                return
            end
            rawset(t, i, v)
            return
        end
        -- false вместо nil: дырка в array-части сломала бы и `#`, и запись SV
        if v == nil then v = false end
        rawset(t, n, v)
    end,
}

-- Пустая запись со всеми слотами заполненными (иначе array-часть короче SLOTS
-- и позиции при сохранении/чтении съезжают).
function NSP_REC.Blank()
    local t = {}
    for i = 1, NSP_REC.SLOTS do t[i] = false end
    return setmetatable(t, NSP_REC.MT)
end

-- Позиционная ли это запись. Признак — заполненный первый слот: в старой
-- hash-схеме его нет (там ключи — имена полей).
function NSP_REC.IsPositional(rec)
    return rawget(rec, 1) ~= nil
end

NSP_LOCALE = {
    enUS = {
        ON = "on", OFF = "off",
        LVL_PREFIX = "lvl ",
        ALLIANCE = "Alliance", HORDE = "Horde",
        CARD_TITLE = "Player card",
        CARD_RACE = "Race",
        CARD_GEAR = "Equipment",
        CARD_ILVL = "avg item level %d",
        CARD_SLOTS = "%d items",
        CARD_SNAPSHOT = "snapshot %s",
        CARD_GEAR_NONE = "No equipment snapshot yet - the addon takes one at the next encounter",
        CARD_BUILD_YES = "talent build saved",
                CARD_BUILD_NO = "no talent build",
        TALENTS_TITLE = "Talents", TALENTS_BRANCH = "Branch",
        TALENTS_RANK = "Rank", TALENTS_POINTS = "points",
        TALENTS_BTN = "Talents", TALENTS_NONE = "no build recorded",
        GEAR_ASK_BTN = "Ask for gear",
        TALENTS_UNDECODED = "this build could not be decoded",
        CARD_ITEM = "item #%d",
        CARD_HINT = "Click a row to open the player card",
        -- 3D model mode (NearbySpy_Card.lua)
        CARD_MODEL_REAL = "his own model - he is nearby",
        CARD_MODEL_TRYON = "his gear, tried on your character",
        CARD_MODEL_NONE = "no model yet - the addon captures it at the next inspect",
        CARD_GEAR_NONE_PEER = "that player was never inspected - gear arrives only from players someone inspected",
        -- Favourites and item sources (NearbySpy_Card.lua)
        CARD_FAV_ADD = "add to favourites",
        CARD_FAV_DEL = "remove from favourites",
        FAV_TITLE = "Favourites",
        FAV_PLAYERS = "Players",
        FAV_ITEMS = "Items",
        FAV_EMPTY = "Nothing yet - the star in the player card adds here",
        FAV_EMPTY_ITEMS = "Nothing yet - the star on an item in the player card adds here",
        FAV_ADD_CHAT = "+ from chat",
        FAV_CATCH_ON = "click a name in chat",
        FAV_CATCH_HINT = "Click a player's name in chat to add them to favourites",
        FAV_ADDED = "added to favourites: %s",
        FAV_ALREADY = "already in favourites: %s",
        FAV_UNSEEN = "not met yet",
        FAV_MORE = "and %d more",
        SRC_SOLD = "Sold by",
        SRC_DROP = "Drops from",
        SRC_CRAFT = "Made by",
        SRC_UNKNOWN = "Source unknown so far - the addon records vendors, loot and recipes as you play",
        SRC_UNKNOWN_SHORT = "source unknown",
        FIRST_SEEN = "first seen nearby: %s (%s%s) - %s",
        WHO_THROTTLED = "server is throttling /who — pausing for 5 min",
        SUGGEST_INSCRIBED = "suggest: typed \"%s\" — CLICK the search button (%d more queued)",
        SUGGEST_WAITING = "suggest: still waiting for your search-button click (\"%s\")",
        ERR_SCAN_RUNNING = "scan already running (%s)",
        ERR_THROTTLE_PAUSE = "throttle pause: %ds — the server complained recently",
        ERR_QUEUE_EMPTY = "queue is empty (no names to filter)",
        WHO_FACTION_COVER = "/who sees only the %s faction — full coverage needs a scan on a character of each faction",
        ERR_LIST = "list ERROR: ",
        ERR_WINDOW = "window ERROR: ",
        TIME_NOW = "just now", TIME_MIN = "%d min ago", TIME_HOUR = "%d h ago",
        SRC_LINE = "sources: ",
        SRC_EMPTY = "nothing yet",
        SRC_UNIT = "seen", SRC_WHO = "/who", SRC_CHAT = "chat", SRC_GUILD = "guild", SRC_PEER = "peer",
        CHART_LABEL = "Levels 1-60: %s with a level; peak %s players at lvl %d; avg %.1f",
        CHART_EMPTY = "Levels 1-60: no data",
        WIN_HINT = "Esc - close; /nspy count - stats; /nspy who - zone scan",
        UI_SUBTITLE = "LIVE SERVER INTELLIGENCE",
        UI_EVICT = "oldest records dropped: %d (kept %d of %d)",
        UI_DETECTED = "DETECTED", UI_ACTIVE5 = "ACTIVE < 5 MIN", UI_FACTIONS = "FACTIONS",
        UI_CLASSES = "CLASSES", UI_ALL = "All", UI_FRESH = "Fresh", UI_NEW = "New", UI_NEW_SHORT = "new",
        UI_SEARCH = "Search by name...",
        SHELL_PLAYERS = "Players", SHELL_SERVER = "Server", SHELL_FAVS = "Favourites", SHELL_SETTINGS = "Settings",
        UI_PEER = "Peer",
        UI_PEER_NEW = "Peer new",
        PEER_LIST_HEAD = "Peer channel: %d records, %d of them new. Latest %d:",
        PEER_LIST_EMPTY = "Peer channel: no records yet - nothing has arrived over %s.",
        PEER_TAG_NEW = "new", PEER_TAG_UPD = "upd",
        PEER_LIST_FOREIGN = "%d of them came from other realms of the cluster (channel is shared).",
        UI_PLAYER = "PLAYER", UI_PROFILE = "PROFILE", UI_ZONE = "ZONE", UI_CONTACT = "CONTACT", UI_REALM = "REALM",
        UI_FIRST = "First seen", UI_SOURCE = "Source", UI_ENCOUNTERS = "Encounters", UI_LIVE = "collecting",
        SCAN_NOT_RUNNING = "no scan running",
        SUGGEST_STARTED = "suggest: typing queries into the who box — you only click the search button. Stop: /nspy suggest",
        SUGGEST_FAILED = "suggest did not start: ",
        COUNT = "total players: %d, new this session: %d, announcements: %s",
        ME_TITLE = "Journal: %s (%s, %s)",
        ME_TIME = "Tracked playtime: %s in %d sessions (first seen %s)",
        ME_NOW = "This session: %s | today: %s | 7 days: %s",
        ME_ENC = "Players met: %d this session, %d total | new to db: %d",
        ME_ZONES = "Top zones: %s",
        ME_PROG = "Level %d (%d%% xp), deaths %d, money %s",
        ME_MONEY_SESSION = "Money this session: %s",
        ME_NONE = "no journal data yet - it fills while you play",
        ANNOUNCE_TOGGLE = "new player announcements: ",
        DEBUG_ON = "debug mode: on — logs to chat (digests, scan, who, gate blocks)",
        DEBUG_OFF = "debug mode: off — stealth mode, logs go only to the SV ring",
        WORLD_STATUS = "world data: %d vendors, %d vendor items, %d fishing rows",
        MC_NEW_VENDOR = "new vendor not in MasterCraft: %s (%s) [MC %s]",
        MC_STATUS = "MasterCraft check: %d vendors new to it (snapshot %s); /nspy world rescan",
        PROBE_ON = "API probe: %d available, %d missing — saved to SV",
        PROBE_HINT = "open a vendor and fish, then /reload — the probe writes to SavedVariables",
        PROBE_OFF = "API probe: off",
        DB_CLEARED = "encounter database cleared",
        QUERIES_FMT = "%d queries",
        WHO_SPEED_ON = "speed: surface layer — level bands of 10 from the top; a band that hits the 50-row cap expands into classes, then into races; a capped slice is expected, not an error",
        STARTUP = "started, %d players in db. Commands: /nspy (suggest — assisted /who)",
        SVR_TITLE = "Server census", SVR_SNAPSHOT = "RealmPulse snapshot: %s", SVR_TOTAL = "PLAYERS",
        SVR_PRIME = "PRIME TIME (28 DAYS)", SVR_CLASSES = "CLASSES", SVR_ZONES = "TOP ZONES",
        SVR_LEVELS = "LEVELS", SVR_LVL_STATS = "avg %s  -  median %s  -  at 60: %s%%",
        SVR_LOCAL = "my base: %s records  -  %s gear snapshots",
        SVR_PEAK = "Peak: %s %02d:00 - %d players",
        SVR_NODATA = "No data module found. Install NearbySpy_Data (datapack-latest release) next to NearbySpy.",
        SVR_STALE = "snapshot %d days old - update NearbySpy_Data",
        SVR_SCOPE_ALL = "All realms",
        SVR_NO_REALM = "no per-realm slice for %s — the data module has only the all-realms aggregate, install a fresh NearbySpy_Data",
        SVR_D1 = "Mon", SVR_D2 = "Tue", SVR_D3 = "Wed", SVR_D4 = "Thu", SVR_D5 = "Fri", SVR_D6 = "Sat", SVR_D7 = "Sun",
        HUB_STATUS = "%d records - peer %s - v%s",
        HUB_PLAYERS = "Players", HUB_PLAYERS_D = "encounter list",
        HUB_SERVER = "Server", HUB_SERVER_D = "realm census",
        HUB_HELP = "Help", HUB_HELP_D = "all commands",
        HUB_SETTINGS = "Settings", HUB_SETTINGS_D = "options and sharing",
        SET_PEER = "Peer sharing", SET_PEER_D = "Send new encounters and gear snapshots to the hidden channel of your faction and receive from others",
        SET_PEER_ALL = "Accept other realms", SET_PEER_ALL_D = "Channel is cluster-wide. On: records from other realms are accepted and labelled. Off: they are dropped and hidden.",
        SCAN_RESUMED = "resuming the /who scan: %d queries left of %d. Start over: /nspy who new", SCAN_FORGOTTEN = "saved scan forgotten, the next run starts from the top level",
        SET_MINIMAP = "Show minimap button", SET_MINIMAP_D = "Turn the NearbySpy icon on the minimap on or off",
        SET_AUTO = "Auto (%s)",
        SET_LANG = "Language", SET_LANG_D = "Addon interface language. Other windows update after /reload.",
        SET_TZ = "Heatmap timezone", SET_TZ_D = "The prime-time map in the server window is shown in this timezone; Auto = system clock.",
        SET_RELOAD = "Language changed; type /reload to rebuild all windows.",
        PEER_ON = "Peer sharing enabled (channel: %s). Sends only new, detailed encounters.",
        PEER_OFF = "Peer sharing disabled.",
        PEER_STATUS = "Peer %s: channel=%s, queued=%d, sent=%d, received=%d, dropped=%d%s",
        MINIMAP_TIP_L = "Left-click: NearbySpy window", MINIMAP_TIP_R = "Right-click: settings",
        MM_ON = "minimap button shown", MM_OFF = "minimap button hidden",
    },
    zhCN = {
        ON = "开启", OFF = "关闭",
        LVL_PREFIX = "等级 ",
        ALLIANCE = "联盟", HORDE = "部落",
        CARD_TITLE = "玩家卡片",
        CARD_RACE = "种族",
        CARD_GEAR = "装备",
        CARD_ILVL = "平均物品等级 %d",
        CARD_SLOTS = "%d 件物品",
        CARD_SNAPSHOT = "快照 %s",
        CARD_GEAR_NONE = "还没有装备快照 - 下次遇见时插件会记录",
        CARD_BUILD_YES = "已保存天赋",
                CARD_BUILD_NO = "没有天赋",
        TALENTS_TITLE = "天赋", TALENTS_BRANCH = "分支",
        TALENTS_RANK = "等级", TALENTS_POINTS = "点",
        TALENTS_BTN = "天赋", TALENTS_NONE = "未记录天赋",
        GEAR_ASK_BTN = "请求装备",
        TALENTS_UNDECODED = "无法解析该天赋配置",
        CARD_ITEM = "物品 #%d",
        CARD_HINT = "点击一行打开玩家卡片",
        CARD_MODEL_REAL = "本人体型 - 他就在附近",
        CARD_MODEL_TRYON = "他的装备，试穿在你的角色上",
        CARD_MODEL_NONE = "还没有模型 - 插件会在下次查看装备时记录",
        CARD_GEAR_NONE_PEER = "这个玩家从未被查看过 - 装备只来自被查看过的玩家",
        CARD_FAV_ADD = "加入收藏",
        CARD_FAV_DEL = "从收藏中移除",
        FAV_TITLE = "收藏",
        FAV_PLAYERS = "玩家",
        FAV_ITEMS = "物品",
        FAV_EMPTY = "还没有内容 - 点击玩家卡片里的星标即可收藏",
        FAV_EMPTY_ITEMS = "还没有物品 - 点击玩家卡片里物品的星标即可收藏",
        FAV_ADD_CHAT = "+ 从聊天",
        FAV_CATCH_ON = "在聊天里点名字",
        FAV_CATCH_HINT = "在聊天里点击玩家名字，即可加入收藏",
        FAV_ADDED = "已加入收藏：%s",
        FAV_ALREADY = "已经在收藏里：%s",
        FAV_UNSEEN = "还没遇到过",
        FAV_MORE = "还有 %d 个",
        SRC_SOLD = "出售",
        SRC_DROP = "掉落",
        SRC_CRAFT = "制作",
        SRC_UNKNOWN = "来源未知 - 插件会在游戏时记录商人、掉落和配方",
        SRC_UNKNOWN_SHORT = "来源未知",
        FIRST_SEEN = "首次发现附近玩家: %s (%s%s) - %s",
        WHO_THROTTLED = "服务器正在限制 /who —— 暂停5分钟",
        SUGGEST_INSCRIBED = "suggest: 已填入「%s」——请点击搜索按钮（队列还有%d个）",
        SUGGEST_WAITING = "suggest: 仍在等待你点击搜索按钮（「%s」）",
        ERR_SCAN_RUNNING = "扫描已在进行中（%s）",
        ERR_THROTTLE_PAUSE = "限流暂停: %d秒 —— 服务器最近发出过限制警告",
        ERR_QUEUE_EMPTY = "队列为空（没有可过滤的名字）",
        WHO_FACTION_COVER = "/who 只能看到%s阵营 —— 完整覆盖需要在每个阵营的角色上扫描",
        ERR_LIST = "列表错误: ",
        ERR_WINDOW = "窗口错误: ",
        TIME_NOW = "刚刚", TIME_MIN = "%d分钟前", TIME_HOUR = "%d小时前",
        SRC_LINE = "来源: ",
        SRC_EMPTY = "暂无数据",
        SRC_UNIT = "已见", SRC_WHO = "/who", SRC_CHAT = "聊天", SRC_GUILD = "公会", SRC_PEER = "共享",
        CHART_LABEL = "等级 1-60: 有等级的%s名; %d级最多%s名玩家; 平均%.1f",
        CHART_EMPTY = "等级 1-60: 暂无数据",
        WIN_HINT = "Esc - 关闭; /nspy count - 统计; /nspy who - 区域扫描",
        UI_SUBTITLE = "实时服务器情报",
        UI_EVICT = "已丢弃最旧记录：%d 条（保留 %d / %d）",
        UI_DETECTED = "已发现", UI_ACTIVE5 = "5分钟内活跃", UI_FACTIONS = "阵营",
        UI_CLASSES = "职业", UI_ALL = "全部", UI_FRESH = "最近", UI_NEW = "新增", UI_NEW_SHORT = "新增",
        UI_SEARCH = "按名字搜索…",
        SHELL_PLAYERS = "玩家", SHELL_SERVER = "服务器", SHELL_FAVS = "收藏", SHELL_SETTINGS = "设置",
        UI_PEER = "共享",
        UI_PEER_NEW = "共享新增",
        PEER_LIST_HEAD = "共享频道：共 %d 条，其中新增 %d 条。最近 %d 条：",
        PEER_LIST_EMPTY = "共享频道：暂无记录 —— %s 上还没有收到数据。",
        PEER_TAG_NEW = "新增", PEER_TAG_UPD = "更新",
        PEER_LIST_FOREIGN = "其中 %d 条来自集群的其他服务器（频道是共享的）。",
        UI_PLAYER = "玩家", UI_PROFILE = "资料", UI_ZONE = "区域", UI_CONTACT = "最后发现", UI_REALM = "服务器",
        UI_FIRST = "首次发现", UI_SOURCE = "来源", UI_ENCOUNTERS = "相遇次数", UI_LIVE = "收集中",
        SCAN_NOT_RUNNING = "没有进行中的扫描",
        SUGGEST_STARTED = "suggest: 正在将查询填入搜索框 —— 你只需点击搜索按钮。停止: /nspy suggest",
        SUGGEST_FAILED = "suggest 未能启动: ",
        COUNT = "玩家总数: %d，本次会话新增: %d，公告: %s",
        ME_TITLE = "日志: %s（%s，%s）",
        ME_TIME = "记录的游戏时长: %s，共 %d 次会话（首次 %s）",
        ME_NOW = "本次会话: %s | 今天: %s | 近 7 天: %s",
        ME_ENC = "遇见玩家: 本次 %d，累计 %d | 新入库: %d",
        ME_ZONES = "主要区域: %s",
        ME_PROG = "等级 %d（%d%% 经验），死亡 %d，金钱 %s",
        ME_MONEY_SESSION = "本次会话金钱: %s",
        ME_NONE = "暂无日志数据 - 游戏过程中会自动累积",
        ANNOUNCE_TOGGLE = "新玩家公告: ",
        DEBUG_ON = "调试模式: 开启 —— 日志输出到聊天（摘要、扫描、who、门禁拦截）",
        DEBUG_OFF = "调试模式: 关闭 —— 静默模式，日志仅写入SV环形缓冲区",
        WORLD_STATUS = "世界数据: %d 个商人, %d 个商品, %d 条钓鱼记录",
        MC_NEW_VENDOR = "发现新商人，未收录于 MasterCraft：%s（%s）[MC %s]",
        MC_STATUS = "MasterCraft 对比：%d 个商人不在其数据库中（快照 %s）",
        PROBE_ON = "API 探测: 可用 %d, 缺失 %d — 已写入 SV",
        PROBE_HINT = "打开商人并钓鱼，然后 /reload —— 探测结果写入 SavedVariables",
        PROBE_OFF = "API 探测: 关闭",
        DB_CLEARED = "遭遇数据库已清空",
        QUERIES_FMT = "%d 个查询",
        WHO_SPEED_ON = "快速：表层扫描——等级按10级从上往下分段；填满50条的分段再按职业细分，然后按种族；被截断属正常",
        STARTUP = "已启动，数据库中有%d名玩家。命令: /nspy（suggest —— 辅助 /who）",
        SVR_TITLE = "服务器普查", SVR_SNAPSHOT = "RealmPulse 快照: %s", SVR_TOTAL = "玩家总数",
        SVR_PRIME = "高峰时段 (28天)", SVR_CLASSES = "职业", SVR_ZONES = "热门区域",
        SVR_LEVELS = "等级", SVR_LVL_STATS = "平均 %s - 中位 %s - 满级 %s%%",
        SVR_LOCAL = "本地库: %s 条记录 - %s 份装备快照",
        SVR_PEAK = "峰值: %s %02d:00 - %d 玩家",
        SVR_NODATA = "未找到数据模块。请在 NearbySpy 旁安装 NearbySpy_Data (datapack-latest)。",
        SVR_STALE = "快照已过期 %d 天 - 请更新 NearbySpy_Data",
        SVR_SCOPE_ALL = "所有服务器",
        SVR_NO_REALM = "没有 %s 的服务器切片 —— 数据模块只有全服汇总，请更新 NearbySpy_Data",
        SVR_D1 = "一", SVR_D2 = "二", SVR_D3 = "三", SVR_D4 = "四", SVR_D5 = "五", SVR_D6 = "六", SVR_D7 = "日",
        HUB_STATUS = "%d 条记录 - 共享 %s - v%s",
        HUB_PLAYERS = "玩家", HUB_PLAYERS_D = "遇到的玩家列表",
        HUB_SERVER = "服务器", HUB_SERVER_D = "服务器普查",
        HUB_HELP = "帮助", HUB_HELP_D = "所有命令",
        HUB_SETTINGS = "设置", HUB_SETTINGS_D = "选项与共享",
        SET_PEER = "共享数据 (peer)", SET_PEER_D = "把新遇到的玩家与装备快照发送到本阵营的隐藏频道，并接收其他人的数据",
        SET_PEER_ALL = "接受其他服务器", SET_PEER_ALL_D = "频道为集群共享。开启：接收其他服务器的记录并标注。关闭：丢弃并隐藏。",
        SCAN_RESUMED = "继续 /who 扫描：剩余 %d 个查询，共 %d 个。重新开始: /nspy who new", SCAN_FORGOTTEN = "已保存的扫描已清除，下次从最高等级开始",
        SET_MINIMAP = "显示小地图按钮", SET_MINIMAP_D = "打开或关闭小地图上的 NearbySpy 图标",
        SET_AUTO = "自动 (%s)",
        SET_LANG = "语言", SET_LANG_D = "插件界面语言。其他窗口将在 /reload 后更新。",
        SET_TZ = "热力图时区", SET_TZ_D = "服务器窗口的高峰时段图按此时区显示；自动 = 系统时钟。",
        SET_RELOAD = "语言已更改；输入 /reload 重建所有窗口。",
        PEER_ON = "已开启共享数据（频道：%s）。只发送新的详细遭遇。",
        PEER_OFF = "已关闭共享数据。",
        PEER_STATUS = "共享 %s：频道=%s，队列=%d，已发=%d，已收=%d，丢弃=%d%s",
        MINIMAP_TIP_L = "左键: NearbySpy 窗口", MINIMAP_TIP_R = "右键: 设置",
        MM_ON = "小地图按钮已显示", MM_OFF = "小地图按钮已隐藏",
    },
    ruRU = {
        ON = "вкл", OFF = "выкл",
        LVL_PREFIX = "ур. ",
        ALLIANCE = "Альянс", HORDE = "Орда",
        -- Player card (NearbySpy_Card.lua)
        CARD_TITLE = "Карточка игрока",
        CARD_RACE = "Раса",
        CARD_GEAR = "Экипировка",
        CARD_ILVL = "средний уровень предметов %d",
        CARD_SLOTS = "вещей %d",
        CARD_SNAPSHOT = "снимок %s",
        CARD_GEAR_NONE = "Снимка экипировки ещё нет - аддон снимет его при следующей встрече",
        CARD_BUILD_YES = "билд сохранён",
                CARD_BUILD_NO = "билда нет",
        TALENTS_TITLE = "Таланты", TALENTS_BRANCH = "Ветвь",
        TALENTS_RANK = "Ранг", TALENTS_POINTS = "очков",
        TALENTS_BTN = "Таланты", TALENTS_NONE = "билд не записан",
        GEAR_ASK_BTN = "Запросить вещи",
        TALENTS_UNDECODED = "этот билд не удалось разобрать",
        CARD_ITEM = "предмет #%d",
        CARD_HINT = "Клик по строке открывает карточку игрока",
        CARD_MODEL_REAL = "его модель - он рядом",
        CARD_MODEL_TRYON = "его вещи - примерка на вашем персонаже",
        CARD_MODEL_NONE = "модели пока нет - аддон снимает её при осмотре",
        CARD_GEAR_NONE_PEER = "этого игрока ещё никто не осматривал - вещи приходят только от тех, кого осмотрели",
        CARD_FAV_ADD = "в избранное",
        CARD_FAV_DEL = "убрать из избранного",
        FAV_TITLE = "Избранное",
        FAV_PLAYERS = "Игроки",
        FAV_ITEMS = "Предметы",
        FAV_EMPTY = "Пока пусто - звёздочка в карточке игрока добавляет сюда",
        FAV_EMPTY_ITEMS = "Пока пусто - звёздочка на вещи в карточке игрока добавляет сюда",
        FAV_ADD_CHAT = "+ из чата",
        FAV_CATCH_ON = "кликните ник в чате",
        FAV_CATCH_HINT = "Кликните ник игрока в чате — он попадёт в избранное",
        FAV_ADDED = "в избранном: %s",
        FAV_ALREADY = "уже в избранном: %s",
        FAV_UNSEEN = "не встречался",
        FAV_MORE = "и ещё %d",
        SRC_SOLD = "Продаётся у",
        SRC_DROP = "Падает с",
        SRC_CRAFT = "Создаётся",
        SRC_UNKNOWN = "Источник пока неизвестен - аддон записывает торговцев, добычу и рецепты по мере игры",
        SRC_UNKNOWN_SHORT = "источник неизвестен",
        FIRST_SEEN = "впервые рядом: %s (%s%s) - %s",
        WHO_THROTTLED = "сервер троттлит /who — пауза 5 минут",
        SUGGEST_INSCRIBED = "suggest: вписал «%s» — ЖМИ ЛУПУ (в очереди ещё %d)",
        SUGGEST_WAITING = "suggest: всё ещё жду твой клик по лупе («%s»)",
        ERR_SCAN_RUNNING = "скан уже идёт (%s)",
        ERR_THROTTLE_PAUSE = "пауза троттла: %dс — сервер недавно ругался",
        ERR_QUEUE_EMPTY = "очередь пуста (нет имён для фильтра)",
        WHO_FACTION_COVER = "who видит только фракцию %s — полное покрытие: скан под персонажем каждой фракции",
        ERR_LIST = "ОШИБКА списка: ",
        ERR_WINDOW = "ОШИБКА окна: ",
        TIME_NOW = "только что", TIME_MIN = "%d мин назад", TIME_HOUR = "%d ч назад",
        SRC_LINE = "источники: ",
        SRC_EMPTY = "пока ничего",
        SRC_UNIT = "увидено", SRC_WHO = "/who", SRC_CHAT = "чат", SRC_GUILD = "гильдия", SRC_PEER = "обмен",
        CHART_LABEL = "Уровни 1-60: всего с уровнем %s; макс %s игроков ур. %d; ср. %.1f",
        CHART_EMPTY = "Уровни 1-60: данных нет",
        WIN_HINT = "Esc - закрыть; /nspy count - статистика; /nspy who - скан зоны",
        UI_SUBTITLE = "РАЗВЕДКА СЕРВЕРА В РЕАЛЬНОМ ВРЕМЕНИ",
        UI_EVICT = "вытеснено старых записей: %d (оставлено %d из %d)",
        UI_DETECTED = "ОБНАРУЖЕНО", UI_ACTIVE5 = "АКТИВНЫ < 5 МИН", UI_FACTIONS = "ФРАКЦИИ",
        UI_CLASSES = "КЛАССЫ", UI_ALL = "Все", UI_FRESH = "Свежие", UI_NEW = "Новые", UI_NEW_SHORT = "новых",
        UI_SEARCH = "Поиск по имени…",
        SHELL_PLAYERS = "Игроки", SHELL_SERVER = "Сервер", SHELL_FAVS = "Избранное", SHELL_SETTINGS = "Настройки",
        UI_PEER = "Обмен",
        UI_PEER_NEW = "Обмен новые",
        PEER_LIST_HEAD = "Канал обмена: %d записей, из них новых %d. Последние %d:",
        PEER_LIST_EMPTY = "Канал обмена: записей пока нет — по %s ничего не приходило.",
        PEER_TAG_NEW = "новый", PEER_TAG_UPD = "обновл",
        PEER_LIST_FOREIGN = "из них %d с других реалмов кластера (канал общий).",
        UI_PLAYER = "ИГРОК", UI_PROFILE = "ПРОФИЛЬ", UI_ZONE = "ЗОНА", UI_CONTACT = "КОНТАКТ", UI_REALM = "РЕАЛМ",
        UI_FIRST = "Первая встреча", UI_SOURCE = "Источник", UI_ENCOUNTERS = "Встреч", UI_LIVE = "сбор идёт",
        SCAN_NOT_RUNNING = "скан не идёт",
        SUGGEST_STARTED = "suggest: вписываю запросы в поле who — твоё дело только жать лупу. Стоп: /nspy suggest",
        SUGGEST_FAILED = "suggest не стартовал: ",
        COUNT = "всего игроков: %d, новых за сессию: %d, анонсы: %s",
        ME_TITLE = "Журнал: %s (%s, %s)",
        ME_TIME = "Время в игре: %s за %d сессий (первая %s)",
        ME_NOW = "Эта сессия: %s | сегодня: %s | 7 дней: %s",
        ME_ENC = "Встречено игроков: %d за сессию, %d всего | новых в базе: %d",
        ME_ZONES = "Главные зоны: %s",
        ME_PROG = "Уровень %d (%d%% опыта), смертей %d, деньги %s",
        ME_MONEY_SESSION = "Деньги за сессию: %s",
        ME_NONE = "журнала пока нет - он наполняется по ходу игры",
        ANNOUNCE_TOGGLE = "анонсы новых игроков: ",
        DEBUG_ON = "режим дебага: вкл — логи в чат (дайджесты, скан, who, блокировки гейта)",
        DEBUG_OFF = "режим дебага: выкл — скрытный, логи только в SV-кольцо",
        WORLD_STATUS = "данные мира: %d вендоров, %d позиций, %d строк рыбалки",
        MC_NEW_VENDOR = "новый торговец, которого нет в MasterCraft: %s (%s) [MC %s]",
        MC_STATUS = "сверка с MasterCraft: %d торговцев нет в его базе (снимок %s)",
        PROBE_ON = "проба API: доступно %d, отсутствует %d — записано в SV",
        PROBE_HINT = "открой торговца и поймай рыбу, потом /reload — проба пишется в SavedVariables",
        PROBE_OFF = "проба API: выкл",
        DB_CLEARED = "база встреч очищена",
        QUERIES_FMT = "%d запросов",
        WHO_SPEED_ON = "быстрый слой: полосы уровней по 10 сверху вниз; полоса, упёршаяся в лимит 50 строк, раскрывается по классам, затем по расам — обрезка это норма",
        STARTUP = "запущен, в базе %d игроков. Команды: /nspy (suggest — расширенный /who)",
        SVR_TITLE = "Ценз сервера", SVR_SNAPSHOT = "Снимок RealmPulse: %s", SVR_TOTAL = "ИГРОКОВ",
        SVR_PRIME = "ПРАЙМ-ТАЙМ (28 ДНЕЙ)", SVR_CLASSES = "КЛАССЫ", SVR_ZONES = "ТОП ЗОН",
        SVR_LEVELS = "УРОВНИ", SVR_LVL_STATS = "средний %s  -  медиана %s  -  60-й: %s%%",
        SVR_LOCAL = "моя база: %s записей  -  %s снимков экипировки",
        SVR_PEAK = "Пик: %s %02d:00 - %d игроков",
        SVR_NODATA = "Нет data-модуля. Поставь NearbySpy_Data (релиз datapack-latest) рядом с NearbySpy.",
        SVR_STALE = "снимку %d дн. - обнови NearbySpy_Data",
        SVR_SCOPE_ALL = "Все миры",
        SVR_NO_REALM = "нет среза по миру %s — в модуле данных только общий агрегат, обновите NearbySpy_Data",
        SVR_D1 = "Пн", SVR_D2 = "Вт", SVR_D3 = "Ср", SVR_D4 = "Чт", SVR_D5 = "Пт", SVR_D6 = "Сб", SVR_D7 = "Вс",
        HUB_STATUS = "%d записей - обмен %s - v%s",
        HUB_PLAYERS = "Игроки", HUB_PLAYERS_D = "список встреченных",
        HUB_SERVER = "Сервер", HUB_SERVER_D = "ценз сервера",
        HUB_HELP = "Помощь", HUB_HELP_D = "все команды",
        HUB_SETTINGS = "Настройки", HUB_SETTINGS_D = "опции и обмен",
        SET_PEER = "Обмен данными (peer)", SET_PEER_D = "Отправлять новые встречи и снимки экипировки в скрытый канал своей фракции и принимать от других",
        SET_PEER_ALL = "Принимать другие реалмы", SET_PEER_ALL_D = "Канал общий на кластер. Вкл: записи с других реалмов принимаются и помечаются. Выкл: отбрасываются и скрываются.",
        SCAN_RESUMED = "продолжаю скан /who: осталось %d запросов из %d. Начать заново: /nspy who new", SCAN_FORGOTTEN = "сохранённый скан забыт, следующий начнётся с верхнего уровня",
        SET_MINIMAP = "Кнопка на миникарте", SET_MINIMAP_D = "Показать или скрыть иконку NearbySpy на миникарте",
        SET_AUTO = "Авто (%s)",
        SET_LANG = "Язык", SET_LANG_D = "Язык интерфейса аддона. Остальные окна обновятся после /reload.",
        SET_TZ = "Часовой пояс теплокарты", SET_TZ_D = "Карта прайм-тайма в окне сервера показывается в этом поясе; Авто = системные часы.",
        SET_RELOAD = "Язык изменён; набери /reload, чтобы пересоздать все окна.",
        PEER_ON = "Обмен включён (канал: %s). Отправляются только новые подробные встречи.",
        PEER_OFF = "Обмен выключен.",
        PEER_STATUS = "Обмен %s: канал=%s, в очереди=%d, отправлено=%d, получено=%d, потеряно=%d%s",
        MINIMAP_TIP_L = "ЛКМ: окно NearbySpy", MINIMAP_TIP_R = "ПКМ: настройки",
        MM_ON = "кнопка миникарты показана", MM_OFF = "кнопка миникарты скрыта",
    },
    deDE = {
        ON = "an", OFF = "aus",
        LVL_PREFIX = "Stufe ",
        ALLIANCE = "Allianz", HORDE = "Horde",
        CARD_TITLE = "Spielerkarte",
        CARD_RACE = "Rasse",
        CARD_GEAR = "Ausrüstung",
        CARD_ILVL = "Ø Gegenstandsstufe %d",
        CARD_SLOTS = "%d Gegenstände",
        CARD_SNAPSHOT = "Schnappschuss %s",
        CARD_GEAR_NONE = "Noch kein Ausrüstungs-Schnappschuss - das Addon erstellt ihn bei der nächsten Begegnung",
        CARD_BUILD_YES = "Talentbuild gespeichert",
                CARD_BUILD_NO = "kein Talentbuild",
        TALENTS_TITLE = "Talente", TALENTS_BRANCH = "Zweig",
        TALENTS_RANK = "Rang", TALENTS_POINTS = "Punkte",
        TALENTS_BTN = "Talente", TALENTS_NONE = "kein Build gespeichert",
        GEAR_ASK_BTN = "Ausrüstung erfragen",
        TALENTS_UNDECODED = "dieser Build ließ sich nicht lesen",
        CARD_ITEM = "Gegenstand #%d",
        CARD_HINT = "Klick auf eine Zeile öffnet die Spielerkarte",
        CARD_MODEL_REAL = "sein eigenes Modell - er ist in der Nähe",
        CARD_MODEL_TRYON = "seine Ausrüstung, an eurem Charakter anprobiert",
        CARD_MODEL_NONE = "noch kein Modell - das Addon erfasst es beim nächsten Prüfen",
        CARD_GEAR_NONE_PEER = "dieser Spieler wurde nie geprüft - Ausrüstung kommt nur von geprüften Spielern",
        CARD_FAV_ADD = "zu Favoriten",
        CARD_FAV_DEL = "aus Favoriten entfernen",
        FAV_TITLE = "Favoriten",
        FAV_PLAYERS = "Spieler",
        FAV_ITEMS = "Gegenstände",
        FAV_EMPTY = "Noch leer - der Stern in der Spielerkarte fügt hier hinzu",
        FAV_EMPTY_ITEMS = "Noch leer - der Stern an einem Gegenstand in der Spielerkarte fügt hier hinzu",
        FAV_ADD_CHAT = "+ aus dem Chat",
        FAV_CATCH_ON = "Namen im Chat anklicken",
        FAV_CATCH_HINT = "Klicke einen Spielernamen im Chat an, um ihn zu den Favoriten hinzuzufügen",
        FAV_ADDED = "zu Favoriten hinzugefügt: %s",
        FAV_ALREADY = "schon in Favoriten: %s",
        FAV_UNSEEN = "noch nicht getroffen",
        FAV_MORE = "und %d weitere",
        SRC_SOLD = "Verkauft von",
        SRC_DROP = "Beute von",
        SRC_CRAFT = "Hergestellt von",
        SRC_UNKNOWN = "Quelle noch unbekannt - das Addon notiert Händler, Beute und Rezepte beim Spielen",
        SRC_UNKNOWN_SHORT = "Quelle unbekannt",
        FIRST_SEEN = "zum ersten Mal in der Nähe: %s (%s%s) - %s",
        WHO_THROTTLED = "Der Server drosselt /who — 5 Minuten Pause",
        SUGGEST_INSCRIBED = "suggest: \"%s\" eingetragen — KLICKE die Lupe (noch %d in der Warteschlange)",
        SUGGEST_WAITING = "suggest: warte weiter auf deinen Klick auf die Lupe (\"%s\")",
        ERR_SCAN_RUNNING = "Scan läuft bereits (%s)",
        ERR_THROTTLE_PAUSE = "Drossel-Pause: %ds — der Server hat sich kürzlich beschwert",
        ERR_QUEUE_EMPTY = "Warteschlange ist leer (keine Namen zum Filtern)",
        WHO_FACTION_COVER = "/who sieht nur die Fraktion %s — volle Abdeckung: Scan mit einem Charakter jeder Fraktion",
        ERR_LIST = "Listen-FEHLER: ",
        ERR_WINDOW = "Fenster-FEHLER: ",
        TIME_NOW = "gerade eben", TIME_MIN = "vor %d Min", TIME_HOUR = "vor %d Std",
        SRC_LINE = "Quellen: ",
        SRC_EMPTY = "noch nichts",
        SRC_UNIT = "gesehen", SRC_WHO = "/who", SRC_CHAT = "Chat", SRC_GUILD = "Gilde", SRC_PEER = "Austausch",
        CHART_LABEL = "Stufen 1-60: %s mit Stufe; max %s Spieler auf Stufe %d; avg %.1f",
        CHART_EMPTY = "Stufen 1-60: keine Daten",
        WIN_HINT = "Esc - schließen; /nspy count - Statistik; /nspy who - Zonenscan",
        UI_SUBTITLE = "LIVE-SERVER-AUFKLÄRUNG",
        UI_EVICT = "älteste Einträge verdrängt: %d (behalten %d von %d)",
        UI_DETECTED = "ENTDECKT", UI_ACTIVE5 = "AKTIV < 5 MIN", UI_FACTIONS = "FRAKTIONEN",
        UI_CLASSES = "KLASSEN", UI_ALL = "Alle", UI_FRESH = "Aktuell", UI_NEW = "Neu", UI_NEW_SHORT = "neu",
        UI_SEARCH = "Nach Namen suchen…",
        SHELL_PLAYERS = "Spieler", SHELL_SERVER = "Server", SHELL_FAVS = "Favoriten", SHELL_SETTINGS = "Einstellungen",
        UI_PEER = "Austausch",
        UI_PEER_NEW = "Austausch neu",
        PEER_LIST_HEAD = "Austauschkanal: %d Einträge, davon %d neu. Letzte %d:",
        PEER_LIST_EMPTY = "Austauschkanal: noch keine Einträge — über %s kam nichts an.",
        PEER_TAG_NEW = "neu", PEER_TAG_UPD = "akt.",
        PEER_LIST_FOREIGN = "davon %d von anderen Realms des Clusters (Kanal ist gemeinsam).",
        UI_PLAYER = "SPIELER", UI_PROFILE = "PROFIL", UI_ZONE = "ZONE", UI_CONTACT = "KONTAKT", UI_REALM = "REALM",
        UI_FIRST = "Zuerst gesehen", UI_SOURCE = "Quelle", UI_ENCOUNTERS = "Begegnungen", UI_LIVE = "Sammeln läuft",
        SCAN_NOT_RUNNING = "kein Scan aktiv",
        SUGGEST_STARTED = "suggest: trage Anfragen ins Who-Feld ein — du klickst nur die Lupe. Stopp: /nspy suggest",
        SUGGEST_FAILED = "suggest nicht gestartet: ",
        COUNT = "Spieler gesamt: %d, neu diese Sitzung: %d, Ansagen: %s",
        ME_TITLE = "Journal: %s (%s, %s)",
        ME_TIME = "Erfasste Spielzeit: %s in %d Sitzungen (erste %s)",
        ME_NOW = "Diese Sitzung: %s | heute: %s | 7 Tage: %s",
        ME_ENC = "Getroffene Spieler: %d diese Sitzung, %d gesamt | neu in der DB: %d",
        ME_ZONES = "Top-Zonen: %s",
        ME_PROG = "Stufe %d (%d%% XP), Tode %d, Geld %s",
        ME_MONEY_SESSION = "Geld diese Sitzung: %s",
        ME_NONE = "noch keine Journal-Daten - sie füllen sich beim Spielen",
        ANNOUNCE_TOGGLE = "Ansagen neuer Spieler: ",
        DEBUG_ON = "Debug-Modus: an — Logs im Chat (Digests, Scan, Who, Gate-Blockierungen)",
        DEBUG_OFF = "Debug-Modus: aus — versteckt, Logs nur im SV-Ring",
        WORLD_STATUS = "Weltdaten: %d Händler, %d Artikel, %d Angel-Einträge",
        MC_NEW_VENDOR = "neuer Händler, nicht in MasterCraft: %s (%s) [MC %s]",
        MC_STATUS = "MasterCraft-Abgleich: %d Händler fehlen dort (Snapshot %s)",
        PROBE_ON = "API-Probe: %d vorhanden, %d fehlen — in SV gespeichert",
        PROBE_HINT = "Händler öffnen und angeln, dann /reload — die Probe landet in SavedVariables",
        PROBE_OFF = "API-Probe: aus",
        DB_CLEARED = "Begegnungs-Datenbank geleert",
        QUERIES_FMT = "%d Anfragen",
        WHO_SPEED_ON = "Schnellmodus: Stufenbänder zu 10 von oben; ein Band, das das Limit von 50 Zeilen erreicht, wird nach Klassen, dann nach Rassen aufgeteilt — Kürzung ist normal",
        STARTUP = "gestartet, %d Spieler in der DB. Befehle: /nspy (suggest — assistiertes /who)",
        SVR_TITLE = "Server-Zensus", SVR_SNAPSHOT = "RealmPulse-Snapshot: %s", SVR_TOTAL = "SPIELER",
        SVR_PRIME = "PRIME TIME (28 TAGE)", SVR_CLASSES = "KLASSEN", SVR_ZONES = "TOP-ZONEN",
        SVR_LEVELS = "STUFEN", SVR_LVL_STATS = "Ø %s  -  Median %s  -  auf 60: %s%%",
        SVR_LOCAL = "eigene Basis: %s Einträge  -  %s Ausrüstungs-Snapshots",
        SVR_PEAK = "Spitze: %s %02d:00 - %d Spieler",
        SVR_NODATA = "Kein Datenmodul gefunden. Installiere NearbySpy_Data (Release datapack-latest) neben NearbySpy.",
        SVR_STALE = "Snapshot ist %d Tage alt - NearbySpy_Data aktualisieren",
        SVR_SCOPE_ALL = "Alle Realms",
        SVR_NO_REALM = "kein Realm-Schnitt für %s — das Datenmodul hat nur den Gesamt-Aggregat, NearbySpy_Data aktualisieren",
        SVR_D1 = "Mo", SVR_D2 = "Di", SVR_D3 = "Mi", SVR_D4 = "Do", SVR_D5 = "Fr", SVR_D6 = "Sa", SVR_D7 = "So",
        HUB_STATUS = "%d Einträge - Austausch %s - v%s",
        HUB_PLAYERS = "Spieler", HUB_PLAYERS_D = "Begegnungsliste",
        HUB_SERVER = "Server", HUB_SERVER_D = "Server-Zensus",
        HUB_HELP = "Hilfe", HUB_HELP_D = "alle Befehle",
        HUB_SETTINGS = "Einstellungen", HUB_SETTINGS_D = "Optionen und Austausch",
        SET_PEER = "Peer-Austausch", SET_PEER_D = "Neue Begegnungen und Ausrüstungs-Snapshots an den versteckten Kanal der eigenen Fraktion senden und von anderen empfangen",
        SET_PEER_ALL = "Andere Realms annehmen", SET_PEER_ALL_D = "Kanal gilt clusterweit. An: Einträge anderer Realms werden angenommen und markiert. Aus: sie werden verworfen und ausgeblendet.",
        SCAN_RESUMED = "/who-Scan wird fortgesetzt: %d von %d Abfragen übrig. Neu starten: /nspy who new", SCAN_FORGOTTEN = "gespeicherter Scan verworfen, der nächste beginnt bei der höchsten Stufe",
        SET_MINIMAP = "Minimap-Button anzeigen", SET_MINIMAP_D = "Das NearbySpy-Symbol auf der Minimap ein- oder ausblenden",
        SET_AUTO = "Auto (%s)",
        SET_LANG = "Sprache", SET_LANG_D = "Sprache der Addon-Oberfläche. Andere Fenster aktualisieren sich nach /reload.",
        SET_TZ = "Heatmap-Zeitzone", SET_TZ_D = "Die Prime-Time-Karte im Serverfenster wird in dieser Zeitzone gezeigt; Auto = Systemuhr.",
        SET_RELOAD = "Sprache geändert; /reload baut alle Fenster neu.",
        PEER_ON = "Peer-Austausch aktiviert (Kanal: %s). Sendet nur neue, detaillierte Begegnungen.",
        PEER_OFF = "Peer-Austausch deaktiviert.",
        PEER_STATUS = "Peer %s: Kanal=%s, Warteschlange=%d, gesendet=%d, empfangen=%d, verworfen=%d%s",
        MINIMAP_TIP_L = "Linksklick: NearbySpy-Fenster", MINIMAP_TIP_R = "Rechtsklick: Einstellungen",
        MM_ON = "Minimap-Button eingeblendet", MM_OFF = "Minimap-Button ausgeblendet",
    },
    frFR = {
        ON = "activé", OFF = "désactivé",
        LVL_PREFIX = "niv. ",
        ALLIANCE = "Alliance", HORDE = "Horde",
        CARD_TITLE = "Fiche du joueur",
        CARD_RACE = "Race",
        CARD_GEAR = "Équipement",
        CARD_ILVL = "niveau d'objet moyen %d",
        CARD_SLOTS = "%d objets",
        CARD_SNAPSHOT = "instantané %s",
        CARD_GEAR_NONE = "Pas encore d'instantané d'équipement - l'addon le prendra à la prochaine rencontre",
        CARD_BUILD_YES = "template de talents enregistré",
        CARD_BUILD_NO = "pas de template",
        TALENTS_TITLE = "Talents", TALENTS_BRANCH = "Branche",
        TALENTS_RANK = "Rang", TALENTS_POINTS = "points",
        TALENTS_BTN = "Talents",
        GEAR_ASK_BTN = "Demander l'équipement", TALENTS_NONE = "aucun build enregistré",
        TALENTS_UNDECODED = "ce build n'a pas pu être décodé",
        CARD_ITEM = "objet n°%d",
        CARD_HINT = "Cliquez sur une ligne pour ouvrir la fiche du joueur",
        CARD_MODEL_REAL = "sa propre silhouette - il est à proximité",
        CARD_MODEL_TRYON = "son équipement, essayé sur votre personnage",
        CARD_MODEL_NONE = "pas encore de modèle - l'addon le capture au prochain examen",
        CARD_GEAR_NONE_PEER = "ce joueur n'a jamais été inspecté - l'équipement ne vient que des joueurs inspectés",
        CARD_FAV_ADD = "ajouter aux favoris",
        CARD_FAV_DEL = "retirer des favoris",
        FAV_TITLE = "Favoris",
        FAV_PLAYERS = "Joueurs",
        FAV_ITEMS = "Objets",
        FAV_EMPTY = "Rien pour l'instant - l'étoile dans la fiche ajoute ici",
        FAV_EMPTY_ITEMS = "Rien pour l'instant - l'étoile sur un objet de la fiche ajoute ici",
        FAV_ADD_CHAT = "+ depuis le chat",
        FAV_CATCH_ON = "cliquez un nom",
        FAV_CATCH_HINT = "Cliquez sur le nom d'un joueur dans le chat pour l'ajouter aux favoris",
        FAV_ADDED = "ajouté aux favoris : %s",
        FAV_ALREADY = "déjà en favoris : %s",
        FAV_UNSEEN = "pas encore rencontré",
        FAV_MORE = "et %d de plus",
        SRC_SOLD = "Vendu par",
        SRC_DROP = "Butin de",
        SRC_CRAFT = "Fabriqué par",
        SRC_UNKNOWN = "Source inconnue pour l'instant - l'addon note les vendeurs, le butin et les recettes",
        SRC_UNKNOWN_SHORT = "source inconnue",
        FIRST_SEEN = "vu pour la première fois : %s (%s%s) - %s",
        WHO_THROTTLED = "le serveur limite /who — pause de 5 min",
        SUGGEST_INSCRIBED = "suggest : « %s » saisi — CLIQUE sur la loupe (encore %d en file)",
        SUGGEST_WAITING = "suggest : j'attends toujours ton clic sur la loupe (« %s »)",
        ERR_SCAN_RUNNING = "scan déjà en cours (%s)",
        ERR_THROTTLE_PAUSE = "pause de limitation : %ds — le serveur a râlé récemment",
        ERR_QUEUE_EMPTY = "file vide (aucun nom à filtrer)",
        WHO_FACTION_COVER = "/who ne voit que la faction %s — couverture complète : scan avec un personnage de chaque faction",
        ERR_LIST = "ERREUR liste : ",
        ERR_WINDOW = "ERREUR fenêtre : ",
        TIME_NOW = "à l'instant", TIME_MIN = "il y a %d min", TIME_HOUR = "il y a %d h",
        SRC_LINE = "sources : ",
        SRC_EMPTY = "rien encore",
        SRC_UNIT = "vus", SRC_WHO = "/who", SRC_CHAT = "chat", SRC_GUILD = "guilde", SRC_PEER = "partage",
        CHART_LABEL = "Niveaux 1-60 : %s avec niveau; max %s joueurs niv. %d; moy. %.1f",
        CHART_EMPTY = "Niveaux 1-60 : aucune donnée",
        WIN_HINT = "Échap - fermer; /nspy count - stats; /nspy who - scan de zone",
        UI_SUBTITLE = "RENSEIGNEMENT SERVEUR EN DIRECT",
        UI_EVICT = "entrées les plus anciennes évincées : %d (gardé %d sur %d)",
        UI_DETECTED = "DÉTECTÉS", UI_ACTIVE5 = "ACTIFS < 5 MIN", UI_FACTIONS = "FACTIONS",
        UI_CLASSES = "CLASSES", UI_ALL = "Tous", UI_FRESH = "Récents", UI_NEW = "Nouveaux", UI_NEW_SHORT = "nouveaux",
        UI_SEARCH = "Rechercher un nom…",
        SHELL_PLAYERS = "Joueurs", SHELL_SERVER = "Serveur", SHELL_FAVS = "Favoris", SHELL_SETTINGS = "Paramètres",
        UI_PEER = "Partage",
        UI_PEER_NEW = "Partage neufs",
        PEER_LIST_HEAD = "Canal de partage : %d entrées, dont %d nouvelles. Les %d dernières :",
        PEER_LIST_EMPTY = "Canal de partage : aucune entrée — rien reçu via %s.",
        PEER_TAG_NEW = "nouveau", PEER_TAG_UPD = "maj",
        PEER_LIST_FOREIGN = "dont %d d'autres royaumes du cluster (canal partagé).",
        UI_PLAYER = "JOUEUR", UI_PROFILE = "PROFIL", UI_ZONE = "ZONE", UI_CONTACT = "CONTACT", UI_REALM = "ROYAUME",
        UI_FIRST = "Première vue", UI_SOURCE = "Source", UI_ENCOUNTERS = "Rencontres", UI_LIVE = "collecte en cours",
        SCAN_NOT_RUNNING = "aucun scan en cours",
        SUGGEST_STARTED = "suggest : je saisis les requêtes dans le champ who — tu n'as qu'à cliquer la loupe. Stop : /nspy suggest",
        SUGGEST_FAILED = "suggest non lancé : ",
        COUNT = "joueurs au total : %d, nouveaux cette session : %d, annonces : %s",
        ME_TITLE = "Journal : %s (%s, %s)",
        ME_TIME = "Temps de jeu enregistré : %s en %d sessions (première %s)",
        ME_NOW = "Cette session : %s | aujourd'hui : %s | 7 jours : %s",
        ME_ENC = "Joueurs rencontrés : %d cette session, %d au total | nouveaux en base : %d",
        ME_ZONES = "Zones principales : %s",
        ME_PROG = "Niveau %d (%d%% xp), morts %d, argent %s",
        ME_MONEY_SESSION = "Argent cette session : %s",
        ME_NONE = "pas encore de données de journal - elles se remplissent en jouant",
        ANNOUNCE_TOGGLE = "annonces des nouveaux joueurs : ",
        DEBUG_ON = "mode debug : activé — logs dans le chat (digests, scan, who, blocages du gate)",
        DEBUG_OFF = "mode debug : désactivé — furtif, logs uniquement dans le ring SV",
        WORLD_STATUS = "données du monde : %d marchands, %d articles, %d lignes de pêche",
        MC_NEW_VENDOR = "nouveau marchand absent de MasterCraft : %s (%s) [MC %s]",
        MC_STATUS = "comparaison MasterCraft : %d marchands absents (instantané %s)",
        PROBE_ON = "sonde API : %d disponibles, %d manquantes — enregistré dans SV",
        PROBE_HINT = "ouvre un marchand et pêche, puis /reload — la sonde écrit dans SavedVariables",
        PROBE_OFF = "sonde API : désactivée",
        DB_CLEARED = "base des rencontres vidée",
        QUERIES_FMT = "%d requêtes",
        WHO_SPEED_ON = "rapide : tranches de 10 niveaux de haut en bas ; une tranche qui atteint la limite de 50 lignes est découpée par classes, puis par races — la troncature est normale",
        STARTUP = "démarré, %d joueurs en base. Commandes : /nspy (suggest — /who assisté)",
        SVR_TITLE = "Recensement du royaume", SVR_SNAPSHOT = "Snapshot RealmPulse : %s", SVR_TOTAL = "JOUEURS",
        SVR_PRIME = "HEURES DE POINTE (28 JOURS)", SVR_CLASSES = "CLASSES", SVR_ZONES = "ZONES PRINCIPALES",
        SVR_LEVELS = "NIVEAUX", SVR_LVL_STATS = "moyenne %s  -  médiane %s  -  au 60 : %s%%",
        SVR_LOCAL = "ma base : %s entrées  -  %s instantanés d'équipement",
        SVR_PEAK = "Pic : %s %02d:00 - %d joueurs",
        SVR_NODATA = "Module de données absent. Installez NearbySpy_Data (release datapack-latest) à côté de NearbySpy.",
        SVR_STALE = "snapshot vieux de %d jours - mettez à jour NearbySpy_Data",
        SVR_SCOPE_ALL = "Tous les royaumes",
        SVR_NO_REALM = "pas de tranche pour %s — le module de données ne contient que l'agrégat global, mettez à jour NearbySpy_Data",
        SVR_D1 = "Lun", SVR_D2 = "Mar", SVR_D3 = "Mer", SVR_D4 = "Jeu", SVR_D5 = "Ven", SVR_D6 = "Sam", SVR_D7 = "Dim",
        HUB_STATUS = "%d entrées - partage %s - v%s",
        HUB_PLAYERS = "Joueurs", HUB_PLAYERS_D = "liste des rencontres",
        HUB_SERVER = "Serveur", HUB_SERVER_D = "recensement",
        HUB_HELP = "Aide", HUB_HELP_D = "toutes les commandes",
        HUB_SETTINGS = "Réglages", HUB_SETTINGS_D = "options et partage",
        SET_PEER = "Partage peer", SET_PEER_D = "Envoyer les nouvelles rencontres et les instantanés d'équipement au canal caché de votre faction et recevoir celles des autres",
        SET_PEER_ALL = "Accepter d'autres royaumes", SET_PEER_ALL_D = "Canal commun au cluster. Activé : les entrées d'autres royaumes sont acceptées et marquées. Désactivé : elles sont ignorées et masquées.",
        SCAN_RESUMED = "reprise du scan /who : %d requêtes restantes sur %d. Recommencer : /nspy who new", SCAN_FORGOTTEN = "scan enregistré oublié, le prochain repart du niveau le plus haut",
        SET_MINIMAP = "Afficher le bouton de minicarte", SET_MINIMAP_D = "Activer ou désactiver l'icône NearbySpy sur la minicarte",
        SET_AUTO = "Auto (%s)",
        SET_LANG = "Langue", SET_LANG_D = "Langue de l'interface de l'addon. Les autres fenêtres se mettent à jour après /reload.",
        SET_TZ = "Fuseau de la carte", SET_TZ_D = "La carte des heures de pointe (fenêtre serveur) s'affiche dans ce fuseau ; Auto = horloge système.",
        SET_RELOAD = "Langue modifiée ; tapez /reload pour reconstruire toutes les fenêtres.",
        PEER_ON = "Partage peer activé (canal : %s). Envoie uniquement les nouvelles rencontres détaillées.",
        PEER_OFF = "Partage peer désactivé.",
        PEER_STATUS = "Partage %s : canal=%s, file=%d, envoyés=%d, reçus=%d, perdus=%d%s",
        MINIMAP_TIP_L = "Clic gauche : fenêtre NearbySpy", MINIMAP_TIP_R = "Clic droit : paramètres",
        MM_ON = "bouton minicarte affiché", MM_OFF = "bouton minicarte masqué",
    },
    koKR = {
        ON = "켜짐", OFF = "꺼짐",
        LVL_PREFIX = "레벨 ",
        ALLIANCE = "얼라이언스", HORDE = "호드",
        CARD_TITLE = "플레이어 카드",
        CARD_RACE = "종족",
        CARD_GEAR = "장비",
        CARD_ILVL = "평균 아이템 레벨 %d",
        CARD_SLOTS = "아이템 %d개",
        CARD_SNAPSHOT = "스냅샷 %s",
        CARD_GEAR_NONE = "장비 스냅샷이 아직 없습니다 - 다음 만남에서 애드온이 기록합니다",
        CARD_BUILD_YES = "특성 저장됨",
        CARD_BUILD_NO = "특성 없음",
        TALENTS_TITLE = "특성", TALENTS_BRANCH = "계열",
        TALENTS_RANK = "등급", TALENTS_POINTS = "점",
        TALENTS_BTN = "특성",
        GEAR_ASK_BTN = "장비 요청", TALENTS_NONE = "저장된 특성 없음",
        TALENTS_UNDECODED = "이 특성은 해석할 수 없습니다",
        CARD_ITEM = "아이템 #%d",
        CARD_HINT = "행을 클릭하면 플레이어 카드가 열립니다",
        CARD_MODEL_REAL = "본인 모델 - 그가 근처에 있습니다",
        CARD_MODEL_TRYON = "그의 장비를 내 캐릭터에 착용",
        CARD_MODEL_NONE = "아직 모델이 없습니다 - 다음 장비 확인 때 기록합니다",
        CARD_GEAR_NONE_PEER = "이 플레이어는 아직 확인된 적이 없습니다 - 장비는 확인된 플레이어에게서만 옵니다",
        CARD_FAV_ADD = "즐겨찾기에 추가",
        CARD_FAV_DEL = "즐겨찾기에서 제거",
        FAV_TITLE = "즐겨찾기",
        FAV_PLAYERS = "플레이어",
        FAV_ITEMS = "아이템",
        FAV_EMPTY = "아직 비어 있습니다 - 플레이어 카드의 별표를 누르면 추가됩니다",
        FAV_EMPTY_ITEMS = "아직 아이템이 없습니다 - 플레이어 카드에서 아이템의 별표를 누르면 추가됩니다",
        FAV_ADD_CHAT = "+ 채팅에서",
        FAV_CATCH_ON = "채팅에서 이름 클릭",
        FAV_CATCH_HINT = "채팅에서 플레이어 이름을 클릭하면 즐겨찾기에 추가됩니다",
        FAV_ADDED = "즐겨찾기에 추가됨: %s",
        FAV_ALREADY = "이미 즐겨찾기: %s",
        FAV_UNSEEN = "아직 만나지 못함",
        FAV_MORE = "그리고 %d개 더",
        SRC_SOLD = "판매",
        SRC_DROP = "드랍",
        SRC_CRAFT = "제작",
        SRC_UNKNOWN = "출처를 아직 모릅니다 - 플레이 중 상인, 드랍, 제작법을 기록합니다",
        SRC_UNKNOWN_SHORT = "출처 미상",
        FIRST_SEEN = "처음 근처에서 발견: %s (%s%s) - %s",
        WHO_THROTTLED = "서버가 /who 를 제한 중 — 5분 일시 중지",
        SUGGEST_INSCRIBED = "suggest: 「%s」 입력됨 — 돋보기 버튼을 클릭하세요 (대기열 %d개 남음)",
        SUGGEST_WAITING = "suggest: 돋보기 클릭을 기다리는 중 (「%s」)",
        ERR_SCAN_RUNNING = "스캔이 이미 진행 중 (%s)",
        ERR_THROTTLE_PAUSE = "제한 일시 중지: %d초 — 서버가 최근에 경고함",
        ERR_QUEUE_EMPTY = "대기열이 비어 있음 (필터링할 이름 없음)",
        WHO_FACTION_COVER = "/who 는 %s 진영만 볼 수 있음 — 전체 커버리지: 각 진영 캐릭터로 스캔",
        ERR_LIST = "목록 오류: ",
        ERR_WINDOW = "창 오류: ",
        TIME_NOW = "방금", TIME_MIN = "%d분 전", TIME_HOUR = "%d시간 전",
        SRC_LINE = "출처: ",
        SRC_EMPTY = "아직 없음",
        SRC_UNIT = "목격", SRC_WHO = "/who", SRC_CHAT = "채팅", SRC_GUILD = "길드", SRC_PEER = "공유",
        CHART_LABEL = "레벨 1-60: 레벨 있는 %s명; 최다 %s명 %d레벨; 평균 %.1f",
        CHART_EMPTY = "레벨 1-60: 데이터 없음",
        WIN_HINT = "Esc - 닫기; /nspy count - 통계; /nspy who - 지역 스캔",
        UI_SUBTITLE = "실시간 서버 정보",
        UI_EVICT = "가장 오래된 기록 삭제: %d개 (유지 %d/%d)",
        UI_DETECTED = "발견", UI_ACTIVE5 = "5분 내 활동", UI_FACTIONS = "진영",
        UI_CLASSES = "직업", UI_ALL = "전체", UI_FRESH = "최근", UI_NEW = "신규", UI_NEW_SHORT = "신규",
        UI_SEARCH = "이름으로 검색…",
        SHELL_PLAYERS = "플레이어", SHELL_SERVER = "서버", SHELL_FAVS = "즐겨찾기", SHELL_SETTINGS = "설정",
        UI_PEER = "공유",
        UI_PEER_NEW = "공유 신규",
        PEER_LIST_HEAD = "공유 채널: 총 %d개, 그중 신규 %d개. 최근 %d개:",
        PEER_LIST_EMPTY = "공유 채널: 아직 기록이 없습니다 — %s 에서 받은 데이터가 없습니다.",
        PEER_TAG_NEW = "신규", PEER_TAG_UPD = "갱신",
        PEER_LIST_FOREIGN = "그중 %d개는 클러스터의 다른 서버에서 왔습니다 (채널 공유).",
        UI_PLAYER = "플레이어", UI_PROFILE = "프로필", UI_ZONE = "지역", UI_CONTACT = "마지막 접촉", UI_REALM = "서버",
        UI_FIRST = "최초 발견", UI_SOURCE = "출처", UI_ENCOUNTERS = "조우", UI_LIVE = "수집 중",
        SCAN_NOT_RUNNING = "진행 중인 스캔 없음",
        SUGGEST_STARTED = "suggest: 검색창에 쿼리를 입력합니다 — 돋보기 버튼만 클릭하세요. 중지: /nspy suggest",
        SUGGEST_FAILED = "suggest 시작 실패: ",
        COUNT = "전체 플레이어: %d, 이번 세션 신규: %d, 알림: %s",
        ME_TITLE = "일지: %s (%s, %s)",
        ME_TIME = "기록된 플레이 시간: %s, %d회 세션 (첫 기록 %s)",
        ME_NOW = "이번 세션: %s | 오늘: %s | 7일: %s",
        ME_ENC = "만난 플레이어: 이번 %d명, 총 %d명 | DB 신규: %d명",
        ME_ZONES = "주요 지역: %s",
        ME_PROG = "레벨 %d (%d%% 경험치), 사망 %d, 소지금 %s",
        ME_MONEY_SESSION = "이번 세션 소지금: %s",
        ME_NONE = "아직 일지 데이터가 없습니다 - 플레이하면서 쌓입니다",
        ANNOUNCE_TOGGLE = "신규 플레이어 알림: ",
        DEBUG_ON = "디버그 모드: 켜짐 — 채팅에 로그 출력 (다이제스트, 스캔, who, 게이트 차단)",
        DEBUG_OFF = "디버그 모드: 꺼짐 — 스텔스 모드, 로그는 SV 링에만 기록",
        WORLD_STATUS = "월드 데이터: 상인 %d, 상품 %d, 낚시 기록 %d",
        MC_NEW_VENDOR = "MasterCraft에 없는 새 상인: %s (%s) [MC %s]",
        MC_STATUS = "MasterCraft 대조: %d명의 상인이 없음 (스냅샷 %s)",
        PROBE_ON = "API 프로브: 사용 가능 %d, 없음 %d — SV에 저장됨",
        PROBE_HINT = "상인 창을 열고 낚시한 뒤 /reload — 프로브 결과가 SavedVariables에 기록됩니다",
        PROBE_OFF = "API 프로브: 꺼짐",
        DB_CLEARED = "조우 데이터베이스 삭제됨",
        QUERIES_FMT = "%d개 쿼리",
        WHO_SPEED_ON = "빠른 모드: 레벨을 10단위로 위에서 아래로; 50줄 한도에 걸린 구간은 직업으로, 다음은 종족으로 세분화 — 잘리는 것은 정상",
        STARTUP = "시작됨, DB에 플레이어 %d명. 명령어: /nspy (suggest — 보조 /who)",
        SVR_TITLE = "서버 센서스", SVR_SNAPSHOT = "RealmPulse 스냅샷: %s", SVR_TOTAL = "플레이어",
        SVR_PRIME = "프라임 타임 (28일)", SVR_CLASSES = "직업", SVR_ZONES = "인기 지역",
        SVR_LEVELS = "레벨", SVR_LVL_STATS = "평균 %s  -  중간값 %s  -  60레벨: %s%%",
        SVR_LOCAL = "내 기록: %s개  -  장비 스냅샷 %s개",
        SVR_PEAK = "피크: %s %02d:00 - %d 플레이어",
        SVR_NODATA = "데이터 모듈이 없습니다. NearbySpy 옆에 NearbySpy_Data(datapack-latest)를 설치하세요.",
        SVR_STALE = "스냅샷이 %d일 지남 - NearbySpy_Data 업데이트",
        SVR_SCOPE_ALL = "모든 서버",
        SVR_NO_REALM = "%s 의 서버별 데이터가 없습니다 — 데이터 모듈에 전체 집계만 있습니다, NearbySpy_Data를 업데이트하세요",
        SVR_D1 = "월", SVR_D2 = "화", SVR_D3 = "수", SVR_D4 = "목", SVR_D5 = "금", SVR_D6 = "토", SVR_D7 = "일",
        HUB_STATUS = "%d개 기록 - 공유 %s - v%s",
        HUB_PLAYERS = "플레이어", HUB_PLAYERS_D = "만난 플레이어 목록",
        HUB_SERVER = "서버", HUB_SERVER_D = "서버 센서스",
        HUB_HELP = "도움말", HUB_HELP_D = "모든 명령어",
        HUB_SETTINGS = "설정", HUB_SETTINGS_D = "옵션 및 공유",
        SET_PEER = "피어 공유", SET_PEER_D = "새로 만난 플레이어와 장비 스냅샷을 진영의 숨겨진 채널로 보내고 다른 플레이어의 정보를 받기",
        SET_PEER_ALL = "다른 서버 허용", SET_PEER_ALL_D = "채널은 클러스터 공용입니다. 켜짐: 다른 서버 기록을 받아 표시합니다. 꺼짐: 버리고 숨깁니다.",
        SCAN_RESUMED = "/who 스캔을 이어서 진행합니다: %d개 남음 (전체 %d개). 새로 시작: /nspy who new", SCAN_FORGOTTEN = "저장된 스캔을 삭제했습니다. 다음 스캔은 최고 레벨부터 시작합니다",
        SET_MINIMAP = "미니맵 버튼 표시", SET_MINIMAP_D = "미니맵의 NearbySpy 아이콘을 켜거나 끕니다",
        SET_AUTO = "자동 (%s)",
        SET_LANG = "언어", SET_LANG_D = "애드온 인터페이스 언어. 다른 창은 /reload 후에 적용됩니다.",
        SET_TZ = "히트맵 시간대", SET_TZ_D = "서버 창의 프라임타임 지도가 이 시간대로 표시됩니다; 자동 = 시스템 시계.",
        SET_RELOAD = "언어가 변경되었습니다. /reload 로 모든 창을 다시 만드세요.",
        PEER_ON = "피어 공유 켜짐 (채널: %s). 새로운 상세 만남만 전송합니다.",
        PEER_OFF = "피어 공유 꺼짐.",
        PEER_STATUS = "피어 %s: 채널=%s, 대기=%d, 전송=%d, 수신=%d, 손실=%d%s",
        MINIMAP_TIP_L = "왼쪽 클릭: NearbySpy 창", MINIMAP_TIP_R = "오른쪽 클릭: 설정",
        MM_ON = "미니맵 버튼 표시", MM_OFF = "미니맵 버튼 숨김",
    },
}
