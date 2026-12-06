# NearbySpy: internal version history

Cut from the NearbySpy.lua header when the version was publicly reset to 1.0.0 (2026-10-11): the first public version starts from a clean slate, the history of internal development lives here.

## 1.6.13 (2026-12-04, после выпущенной 1.6.7)

    Дельта к выпущенной 1.6.7.

    1.6.13 (2026-12-05) — карточка игрока. До этого аддон только собирал: игрок
    видел список имён и больше ничего. Теперь клик по строке (или
    `/nspy card <имя>`) открывает карточку: класс цветом, уровень, фракция,
    раса, мир, зона, первая/последняя встреча, число встреч, источник и —
    главное — СНИМОК ЭКИПИРОВКИ: средний уровень предметов, время снимка и все
    вещи иконками с названиями. Наличие import-строки билда показано отдельной
    строкой.
    Данные берутся ТОЛЬКО из записи (позиционная схема NSP_REC), клиентских
    запросов по чужому игроку нет — поэтому карточка работает и для записей,
    пришедших по каналу обмена от другого клиента. Гир снимается пассивно и не
    у всех (≈29% unit-встреч), поэтому «снимка нет» — штатное состояние, и
    карточка пишет это прямым текстом, а не пустыми строками.
    Код вынесен в отдельный файл `NearbySpy_Card.lua` за глобалом `NSP_CARD`:
    главный чанк стоит у потолка Lua 5.1 в 200 локалов. Из главного файла идут
    только инъекции (L, GetDB, ClassColorRGB, ClassDisplayName, ZoneDisplay) —
    тот же приём, что у `NSP_INSPECT`, — и вызовы через pcall, поэтому при
    отсутствии файла аддон работает как раньше.
    ⚠️ Поиск по имени делает СВОЙ нижний регистр: `string.lower` в Lua 5.1
    работает в C-локали и кириллицу не опускает («Пол»:lower() = «Пол»), из-за
    чего `/nspy card консервы` не находил бы никого. Поймано тестом
    (`tests/test_player_card.py`, 20 кейсов): диапазоны UTF-8 А..П/Р..Я и Ё.
    Обрезка названий предметов — по реальной ширине `GetStringWidth` с
    правилами из window-row-layout: при неизвестной ширине текст не трогается,
    пустой строки не бывает (вместо имени — «предмет #id»).

    1.6.13 (2026-12-05) — герб фракции в списке игроков. Альянс и Орда видны
    сразу: между иконкой класса и именем добавлена узкая колонка с гербом
    (14 px; иконка класса ужата 20 → 16 — на 30-пиксельной строке крупные
    иконки читались как «две плитки»). Арт не поставляется с аддоном — берутся атласы, которыми клиент
    сам рисует фракцию на рамках юнитов (`UI-HUD-UnitFrame-Player-PVP-AllianceIcon`
    / `-HordeIcon`, вызовы `SetAtlas` в клиентских TargetFrame.lua и
    PartyMemberFrame.lua). ⚠️ `SetAtlas` зовётся с вторым аргументом FALSE: с true
    клиент подгоняет текстуру под НАТИВНЫЙ размер атласа, и заданные в строке
    12 px молча теряются — герб выходил крупнее иконки класса при любой правке
    константы (жалоба владельца «всё ещё большая»). Размер ставится заново
    ПОСЛЕ текстуры, а не до неё. Фолбэк на старый путь `Interface\TargetingFrame\UI-PVP-<Faction>`
    включается, если `SetAtlas` недоступен, вернул false или бросил; tex coords
    сбрасываются ТОЛЬКО на фолбэке — после успешного `SetAtlas` они уже
    выставлены атласом.
    Место занимает КАЖДАЯ строка (у записи без фракции текстура просто скрыта),
    иначе при прокрутке строки прыгали бы по отступу. Фракция сравнивается по
    ФАЙЛ-ключу записи (`Alliance`/`Horde`), а не по локализованной строке, —
    та же ловушка, что была с цветом строк. В тултипе фракция написана словами:
    герб 14 px, и две его формы на таком размере легко перепутать.
    1.6.13 (2026-12-05) — строка списка крупнее: текст и иконки. Просьба
    владельца «шрифт надо увеличить как текста так и сами иконки побольше».
    Размер шрифта в строках задаётся не пикселями, а шрифтовым ОБЪЕКТОМ клиента
    (число — только вход в `FontObjectFor`), поэтому «увеличить» = перейти на
    следующую ступень: 12 → 15 даёт `GameFontNormalLarge`, а это 16pt по
    GameFonts.xml (`SystemFont_Large`, height=16; `Huge1` = 20). Переведены имя,
    профиль, зона и контакт — иерархию в строке держит цвет, а не кегль, иначе
    зона/профиль остались бы заметно мельче имени. Герб 16 px, иконка класса
    20 px, шаг строки 30 → 36: на 30 px крупный текст упирался в края.
    Следствие, которое пришлось закрыть сразу: у `FontString` перенос включён по
    умолчанию, и длинное имя/зона на 16pt выдавали вторую строку поверх соседней
    — для пяти ячеек строки выставлен `SetWordWrap(false)` (обрезка по краю
    колонки, как у зоны). Шапка таблицы осталась на 12pt: её подписи — служебные,
    а на 16pt «СОПРИКОСНОВЕНИЕ» в 132 px переносилось.
    Заголовки/строки по-прежнему читают одни `NSP_CONST.COL_*`.
    Цена места: колонка имени сузилась 190 → 180 px (48 px вместо 34 px от
    левого края), профиль/зона/контакты не сдвинулись. Оба размера иконок —
    константы NSP_CONST (COL_CLASS_ICON / COL_FACTION_W), поэтому подгонка
    «поменьше/побольше» — правка одного числа. Шапка таблицы читает
    те же `NSP_CONST.COL_*`, поэтому заголовок «Игрок» едет вместе с данными.
    Тесты: `tests/test_faction_icon.py` (17 кейсов) — атласы, оба фолбэка,
    скрытие при неизвестной фракции, резерв колонки на каждой строке,
    отсутствие кэша от предыдущей записи в переиспользованной строке, геометрия.

    1.6.13 (2026-12-04) — списки окна ограничены ВРЕМЕНЕМ, а не 500 строками.
    Просьба владельца: «уберём лимит 500, пусть будет по времени». Потолок 500
    был не косметикой: строки рисовались по фрейму НА ЗАПИСЬ, поэтому тысяча
    записей означала тысячу фреймов и мёртвое окно. Теперь строки живут в пуле
    по размеру видимой области (высота ScrollFrame / 30 px + 2) и переезжают по
    мере прокрутки: высота холста = весь список, полоса прокрутки честная,
    добавлено колесо (шаблон в этом клиенте его не вешает — то же было у окна
    справки). Пределы вкладок остались прежние и все временные: «Новые» и «Обмен
    новые» — за сессию, «Свежие» — пять минут плюс обе сессионные части, «Все» —
    вся база. MAX_ROWS остался только у явного быстрого пути через буфер,
    продуктовым предохранителем стал NSP_CONST.LIST_MAX = 20000 (защита от
    абсурда, а не от игрока).
    Замер на базе 10 тыс. в lupa: «Все» 17 мс, «Новые» 6 мс, «Обмен» 1,4 мс;
    сортировка идёт по парам {время, запись} — с вызовом функции на каждое
    сравнение те же 10 тыс. стоили 50 мс.
    Следствие, о котором надо знать: фильтр по классу теперь тоже ищет по всей
    базе (раньше — только в последних 500 записях). Это не отдельная правка, а
    прямое следствие снятия потолка.

    1.6.13 (2026-12-04) — вкладка «Обмен новые» больше не зависит от буфера показа.
    Жалоба владельца: при заполнении базы через /who вкладка «Новые» уходит за
    тысячу, и соседняя «Обмен новые» показывает единицы. Замер по живому SV: из
    56 подходящих записей в буфер из 500 строк попало ТРИ — буфер покрывал 71
    секунду и был занят нашими же /who-находками (`lastSeen = сейчас`), а у
    записи канала время лежит в `peerAt`, то есть на секунды старше. `NspTopPlayers`
    добирал из базы только записи БЕЗ времени, поэтому всё остальное молча
    исчезало. Теперь для ключа `peerAt` добор идёт по ВСЕЙ базе: подходящие
    записи складываются с найденными в буфере, объединение сортируется по ключу
    вкладки и режется `MAX_ROWS`. Контракт «число на табе = длина списка»
    сохранён (700 записей канала дают 500 строк и число 500, а не 700).
    Для ключа `lastSeen` (фильтры по классу и реалму) поведение НЕ менялось:
    там добор из базы — это цена фризов на каждый клик, и владелец её уже
    платил. Замер стоимости нового добора на базе 10 тыс.: 27 мс в lupa на
    худшем случае (пересборка буфера + добор), в клиенте ожидаемо в 2–5 раз
    дороже, но не чаще раза в 3 с (кэш табов).

    1.6.13 (2026-12-04) — очередь обмена вмещает залп /who (60 → 150).
    Живой SV: `dropped=275` при `sent=557` за сессию, в кольце печати 62 строки
    «Peer queue full» за 34 секунды. Причина — потолок МЕНЬШЕ одной пачки
    скана: `/who` приносит 50 новых записей за раз («list 50, new 45»), два
    подряд за семь секунд — сотню, и очередь вставала на 60. Терялись не данные
    (записи остаются в базе и уезжают на сайт кроном), а расшаривание. Потолок
    поднят до 150 — три пачки скана; слив и TTL 600 с не менялись. Тесты берут
    число ИЗ ИСХОДНИКА (`PEER_QUEUE_MAX`), поэтому смена потолка больше не
    ломает их и не требует правки константы в двух местах.

    1.6.13 (2026-12-04) — мир "?" у записи канала дозаполняется новыми данными.
    2245 записей (21% базы; 1433 из них — за один день) лежали под ключом
    «Имя-?»: отправитель пакета не назвал свой мир, и приём честно записал "?".
    Прежние миграции их не трогают намеренно — это мир ДРУГОГО игрока, и
    подставлять свой нельзя. Теперь в `UpsertPlayer` перед созданием/обновлением
    записи стоит `NspFillUnknownRealm`: если у того же игрока есть «?»-двойник и
    пришли данные с настоящим миром (наша встреча, /who, чат, пакет пира),
    запись ПЕРЕЕЗЖАЕТ под ключ «Имя-Мир» вместе со счётчиком встреч, временами и
    снимком экипировки; если запись с настоящим миром уже есть — они сливаются
    (счётчики складываются, границы времени крайние, пустые поля добиваются,
    снимок берётся свежий). Ключ кольца вытеснения переносится: иначе снимок
    переехавшей записи не вытеснялся бы никогда. Счётчик — `db.debug.realmFilled`,
    добавлен в белый список `NspPruneDebug`. Пакеты с "?" не отбиваются: они
    несут реальные встречи, и терять их хуже, чем подержать строку до первого
    настоящего мира.

    1.6.13 (2026-12-04) — снимок старых ошибок чистится один раз.
    `db.debug.err/errAt/errCount` SavedVariables не чистит, поэтому исправленный
    баг висит в файле месяцами: 04.12 там жили `peerStats (a nil value)` от
    01.12, хотя фикс уже стоял в клиенте, — проверка SV показывала мёртвое
    сообщение вместо текущего состояния. `NspClearStaleErrors` (зовётся из
    `GetDB` сразу после `NspPruneDebug`) сбрасывает три ключа один раз на версию
    (`db.errResetV`); новые ошибки пишутся снова, след сброса — `db.debug.errCleared`.

## 1.6.12 (2026-12-02, после выпущенной 1.6.7)

    Дельта к выпущенной 1.6.7.

    1.6.12 (2026-12-02) — /nspy askall спрашивает только тех, кто в канале сейчас.
    Жалоба владельца: обход вытащил игроков, которых в канале уже нет, а
    единственный присутствующий в список не попал. Причина: список брался из
    `db.debug.peerSenders` — накопительного счётчика за ВСЮ историю файла (живой
    SV: 166 имён, 91 393 пакета) — и сортировался по числу пакетов, то есть
    первыми шли самые болтливые за всё время, чаще всего давно вышедшие. Времени
    у счётчика не было вообще, поэтому «он в канале» и «он был здесь неделю
    назад» не различались, а шаг обхода (45 с) тратился на мёртвые адреса.
    Теперь приёмник пишет `db.debug.peerSeen[<имя>] = time()` рядом со счётчиком,
    `PeerAskKnownPeers` сортирует по свежести и отдаёт `at`, а команда берёт
    только тех, от кого был пакет за `NSP_CONST.ASK_ALL_FRESH` = 45 мин (себя
    каждый клиент публикует раз в 1800 с, так что живой пир гарантированно свежий).
    В заголовке видно отсев: `askall: 4 peers heard for 45 min, 28 quiet,
    window 180 min`; если свежих нет — `askall: nobody heard for 45 min
    (28 known are quiet), 180 all overrides` и обход не начинается.
    Хвост `all` (`/nspy askall 180 all`) отменяет отбор. `peerSeen` добавлен в
    белый список `NspPruneDebug` — иначе чистка `db.debug` стёрла бы метки при
    первом же входе.

    1.6.12 (2026-12-02) — ответ на запрос больше не теряет признак «это ответ».
    Найдено живой проверкой обхода: 5 адресных запросов, 480 строк ответа легли
    в базу, а бита `askNew` (маска `peerFlags` = 4) нет НИ У ОДНОЙ записи — все
    с маской 3. Причина: ответ всегда едет ПАЧКОЙ (`A1;nonce;N7;g;r;rec1,rec2`),
    а разбор пачки рекурсивно зовёт `ReceivePeerMessage` на каждую запись и
    передавал только три аргумента — `fromAnswer` терялся. Одиночный ответ в эту
    ветку не попадает, поэтому прежний тест (одна запись) баг не ловил: он и
    `UpsertPlayer` подменяет заглушкой, то есть до маски записи не доходил.
    Исправление — четвёртый аргумент в рекурсии. Следствие бага: вкладка «обмен
    новые» не показывала то, что принёс запрос (ровно та жалоба, ради которой
    признак вводили 29.11).

## 1.6.11 (2026-12-01, вошла в релиз 1.6.7)

    Дельта к выпущенной 1.6.5 (1.6.7–1.6.10 в релиз не уходили).

    1.6.11 (2026-12-01) — повтор инспекта больше не портит успешный осмотр.
    В игре: «окно открылось, но вещи не прогрузились». Это был мой же повтор из
    1.6.10: он уходил сразу по любому `INSPECT_READY`, в том числе когда событие
    было ответом на УСПЕШНЫЙ клик пользователя, и новый запрос подменял данные,
    из которых окно рисует слоты. Теперь признак успеха — ЧИТАЕМОСТЬ данных
    (`GetInventoryItemID` по слотам возвращает ID) или открытое окно, а не факт
    события; проверка идёт через `RETRY_GRACE = 0.3` с после события, потому что
    клиент выкладывает данные не в том же кадре. Если данные есть — повторов нет
    вообще. Это же условие заменяет прежнюю проверку в таймерах.
    Для сверки в игре: `user inspect:` — при успешном клике `recovered` растёт,
    `retries` не растёт.

    1.6.11 (2026-12-01) — `peerStats` объявлен до использования (потеря встреч).
    Живой лог: `attempt to index global 'peerStats' (a nil value)` в
    `NearbySpy.lua:1479`, `errCount.peerAddon = 33`, последнее — сегодня. Имя
    объявлялось как `local` НИЖЕ по файлу (строка ~1844), поэтому в Lua 5.1 здесь
    разрешалось в nil-глобал. Вызов падал на строке с вытеснением записи, ДО
    записи нового игрока, — то есть каждая встреча сверх потолка базы терялась
    молча. Теперь `local peerStats` объявлен перед `UpsertPlayer`, а таблица
    присваивается на прежнем месте.

    1.6.11 (2026-12-01) — вендор больше не падает на secret GUID.
    Живой лог: `attempt to compare local 'guid' (a secret string value ...)` в
    `WR.VendorKey`, `errCount.vendor = 2`. Сравнение с `""` заменено на `pcall`:
    обычный guid работает как раньше, secret уходит в запасной ключ
    `имя@зона`. Проверка через `canaccessvalue` не годится — она относится ко
    всем значениям сразу и отвергла бы обычный guid (поймал тест
    `test_world_names`).

## 1.6.10 (2026-12-01, вошла в релиз 1.6.7)

    Дельта к выпущенной 1.6.5 (1.6.7–1.6.9 в релиз не уходили).

    1.6.10 (2026-12-01) — окно осмотра открывается без задержки.
    Проверка 1.6.9 в игре: отказов не осталось, но одно открытие шло с
    запаздыванием. Причина — мой же повтор шёл по таймеру (фикс. 1.0 с), хотя
    клиент освобождает инспект-слот в момент прихода `INSPECT_READY`. Теперь
    повтор отправляется МГНОВЕННО из обработчика события (`FastUserRetry`):
    реакция — доли секунды вместо секунды. Таймеры (1.0 / 2.2 / 3.5 / 5.5 с)
    остались страховкой на случай молчания сервера, генерация (`gen`) гасит
    устаревшие таймеры после мгновенного повтора.
    Заодно исправлены две логические ошибки того же узла:
    — успех определяется ТОЛЬКО по открытому окну. Раньше совпадение guid
      ответа с игроком пользователя считалось успехом, но клиент открывает окно
      по ответу на СВОЙ запрос, а он был отбит, — повтор в этом случае нужен;
    — пока ждём открытия окна (`userRetry`) фон не занимает слот вовсе, иначе
      он отбивал наш же повтор.
    Счётчик `userRetryDropped` больше не используется (повтор не бросается по
    «окно закрыто»): успех — `userInspectOk`, исчерпание попыток — `userRetryGaveUp`.

## 1.6.9 (2026-12-01, вошла в релиз 1.6.7)

    Дельта к выпущенной 1.6.5 (1.6.7–1.6.8 в релиз не уходили).

    1.6.9 (2026-12-01) — второй клик «Осмотреть» тоже уступает слот.
    Проверка 1.6.8 в игре: из трёх осмотров один не открылся, а счётчики дали
    `userInspect=3` при `yieldToUser=1` — то есть в провалившемся случае наш
    флаг `pending` был уже пуст, и уступки не произошло. Причина: `pending`
    снимается при уступке, а клиент/сервер ещё секунду-две доделывает наш
    запрос; повторный клик попадал ровно в это окно. Занятость теперь считается
    по времени последнего НАШЕГО `NotifyInspect` (`CLIENT_BUSY = 2` с), а не
    только по флагу. Повторы запроса игрока — 1.0 / 2.2 / 3.5 / 5.5 с (было
    0.6 / 1.4 / 2.6: первый повтор уходил раньше, чем клиент отпускал слот).
    Дополнительно фон не занимает слот персонажем, на которого игрок СМОТРИТ
    (`target`/`mouseover`): такая запись откладывается один раз на
    `TARGET_DEFER = 2` с и возвращается в голову очереди — только если в очереди
    есть кто-то ещё, пустую очередь не тормозим. Новые счётчики: `userInspectClean`
    (клик при свободном слоте), `deferTarget`; в SV-ринг (не в чат) пишется
    строка `inspect: user click on <unit>, our request N s ago, in flight <да/нет>`
    — по ней видно фактическую причину, если окно снова не откроется.
    `/nspy gear` печатает всё это строкой
    `user inspect: yours=… clean=… yielded=… recovered=… retries=… gaveup=… cannot=… gone=… dropped=… deferTarget=… slow=…`.

## 1.6.8 (2026-12-01, вошла в релиз 1.6.7)

    Дельта к выпущенной 1.6.5 (1.6.7 в релиз не уходила).

    1.6.8 (2026-12-01) — фоновый инспект уступает окну осмотра.
    В оживлённом месте нельзя было прочитать подсказки к предметам в окне
    осмотра: окно открывалось с иконками, а наведение на слот давало пустой
    тултип. Причина — собственный пассивный инспект: клиент держит данные
    ОДНОГО инспектируемого игрока, а `NSP_INSPECT` шлёт `NotifyInspect` каждые
    0.9–1.8 с, пока очередь не пуста (в городе она не пустеет), и подменяет
    тот набор, из которого окно строит подсказки. Теперь: (1) пока
    `InspectFrame` показан, запросы не отправляются — чтение `IsShown`, окно
    аддон по-прежнему не открывает и не закрывает; (2)
    `hooksecurefunc("NotifyInspect")` ловит ЛЮБОЙ инспект не от нашего имени
    (клик «Осмотреть», другой аддон) и ставит паузу `USER_HOLD = 6 с`, чтобы
    наш следующий запрос не ушёл в момент, когда игрок водит мышью по слотам;
    собственный вызов различается флагом `ourNotify`, иначе аддон усыплял бы
    себя сам. Новые счётчики `/nspy gear`: `userInspect` (пользовательских
    инспектов) и `userPause` (сколько раз фон уступал; считается один раз на
    паузу, а не на каждый тик поллинга 0.5 с). Записи, простоявшие в очереди
    дольше `MAX_AGE`, в паузе не отправляются, а истекают — как и раньше.

    1.6.8 (2026-12-01) — окно осмотра перестало «не открываться».
    Продолжение той же причины с другой стороны: у клиента ОДИН инспект за раз,
    поэтому если клик «Осмотреть» приходится на наш запрос в полёте, клиент
    отказывает и окно остаётся пустым либо не открывается. Замер по темпу:
    ответ идёт ~1 с при шаге 0.9–1.8 с, то есть единственный слот занят нами
    35–50% времени — отсюда «не всегда». Теперь на любой чужой `NotifyInspect`:
    (1) если в полёте наш запрос, `pending` снимается (ответ на него больше не
    приписывается нам и не уезжает в базу снимком), (2) запрос пользователя
    ПОВТОРЯЕТСЯ аддоном — через 0.6 / 1.4 / 2.6 с, пока не придёт
    `INSPECT_READY` с его guid, пока не закроется окно (`userRetryDropped`) или
    пока игрок не уйдёт из мира (`userRetryGone`); окно аддон по-прежнему не
    открывает, (3) фон замедляется на минуту до 2.5–4.0 с (`SLOW_GAP_*`,
    `SLOW_HOLD = 60`), чтобы следующий клик снова не попал в нас. Счётчики
    `/nspy gear`: строка `user inspect: yours=… recovered=… retries=… yielded=…
    pauses=… dropped=… slow=…`. Снятый `pending` не останавливает очередь:
    `NextStep` перезапускается таймером.
    ⚠️ Первая версия этой правки имела обратный эффект: проверка «окно закрыто —
    не повторять» гасила повтор ровно в том случае, когда клик окно как раз НЕ
    открыл (живой замер 01.12.2026: `yieldToUser=3`, `userRetryDropped=1`). Теперь
    бросаем повтор только если окно ВИДЕЛИ открытым, а потом оно закрылось;
    «не видели ни разу» = окно не открылось → повторы идут.

## 1.6.7 (2026-11-30, вошла в релиз 1.6.7)

    Дельта к выпущенной 1.6.5.

    1.6.7 (2026-11-30) — публикация записи о СЕБЕ в канал обмена.
    До сих пор в канал уходили только встреченные игроки, поэтому аддон-юзер
    попадал в базу лишь когда его кто-то видел. Теперь аддон публикует и себя:
    `NspSelfData` собирает имя, мир, класс, уровень, расу, фракцию и зону, а
    `NspPublishSelf` ставит запись в ту же очередь, что и встречи. Поводы:
    вход в мир, новый уровень (сразу), смена зоны и повтор раз в 30 минут.
    Ключ дедупа — `self|<имя>`, отдельно от встреч; отправка идёт как
    обновление (ключ включает уровень и зону), иначе первый успех заблокировал
    бы все следующие до конца сессии и рост уровня никогда бы не уехал.
    Получатель помечает такую запись битом 8 маски `peerFlags` (`peerSelf`),
    когда отправитель пакета и записанный персонаж — одно лицо; схема остаётся
    16-слотовой. Смысл признака: у обычной peer-записи `realm` — мир
    НАБЛЮДАТЕЛЯ (один персонаж лежит в базе под несколькими мирами), а здесь
    мир назвал сам игрок. Сайт хранит `players.peer_self` и строит из этих
    записей карту `id мира -> имя`, поэтому карта наполняется сама, без
    отдельной выгрузки пар. Без известного мира запись не отправляется.

    1.6.7 (2026-11-30) — `/nspy me`: снимок СВОЕЙ экипировки.
    Аддон умеет снимать чужую экипировку пассивным инспектом, но своего
    персонажа проинспектировать нельзя — а данные нужны офлайн-сборке
    3D-модели (`scripts/wow3d`), где раса, пол и 19 слотов берутся из файла.
    `/nspy me` пишет `db.meGear`: имя, мир, расу (`raceName` и `raceFile`),
    класс, уровень, пол по `UnitSex` (1 неизвестно, 2 мужской, 3 женский) и
    ID предметов по слотам вместе с названиями из ссылки. Время снимка — `at`.
    Файл SavedVariables пишется только на выходе из игры или `/reload`,
    поэтому после команды нужен `/reload` — иначе снимка на диске не будет.
    ID берётся из `GetInventoryItemLink` (`item:(%d+)`), а если ссылки нет
    (пустой слот или API без ссылок) — из `GetInventoryItemID` под `pcall`.
    В снимке есть `guid` (`UnitGUID`): приёмник ищет игрока по СТРОГОЙ тройке
    `name+realm`, а клиент отдаёт своё имя коротко («Wolfy» / мир «Moon»),
    тогда как запись того же персонажа в SV названа развёрнуто
    («Wolfy Moon» / «CAMWOW EU5 Realm 1 PvE»). По guid выгрузка находит запись
    и берёт её имя — без догадок.
    Тест: `tests/test_dump_self_gear.py` (6 случаев, в том числе пустые слоты
    и отсутствие ссылок).

    1.6.7 (2026-11-30) — мир игрока снова определяется, «?» ушёл из списка.
    В клиенте Forever `GetRealmName()` возвращает ПУСТУЮ строку всегда — за все
    сессии ключ `db.realm` в SavedVariables не появился ни разу, поэтому
    `PlayerRealm()` честно отдавал "?" и записи копились с ключом "Имя-?".
    Замер живого SV 30.11: 5552 записи из 10142 с realm="?" — ВСЕ свои встречи
    (unit 1145, guild 104, chat 32) и 4271 запись канала (у отправителей та же
    болезнь). `RealmBadge("?")` возвращал "?", и знак вопроса рисовался подписью
    мира в каждой второй строке списка — читалось как поломка окна.
    Что сделано:
      - `NspAutoRealm()` перебирает ВСЕ пути к имени мира и принимает ответ ТОЛЬКО
        если он совпал с именем мира из снимка сайта
        (`NearbySpy_Data.games[game].realms`) — проверка, а не догадка, потому что
        подставленный наугад мир ломает и ключи, и выгрузку;
      - `/nspy realm` печатает текущий мир и нумерованный список миров из снимка,
        `/nspy realm 3` выбирает, `/nspy realm <имя>` задаёт точное имя (регистр
        сохраняется — `msg` в диспетчере приводится к нижнему, поэтому аргумент
        берётся из исходной строки), `/nspy realm probe` печатает, что реально
        отдают клиентские API;
      - `NspSetRealm()` переписывает "?" у СВОИХ записей, ПЕРЕИНДЕКСИРУЕТ их
        (ключ "Имя-Мир"), сливает дубли (счётчики складываются, границы времени
        крайние, пустые поля дозаполняются, гир — свежее), чистит висячие
        ссылки в gearRing. Записи канала НЕ трогаются: их "?" — про другого
        игрока. Прогон на живой копии базы: переписано 1281, дублей 0,
        осталось "?" 4271 — все из канала;
      - при слиянии дозаполняется `level` (тест поймал: дубль без уровня «съедал»
        известный уровень второй записи);
      - `RealmBadge("?")` теперь nil: строка без мира просто не подписывается,
        «неизвестен» остаётся в карточке игрока;
      - `/nspy mem` считал «свой реалм» через GetRealmName() → показывал 0 своих
        при любой базе; теперь через PlayerRealm();
      - на входе одна строка `realm: unknown (/nspy realm)`, если мир так и не
        определился; `debug.realmSet*` внесены в белый список чистки debug.
    Проверки: 928 тестов, Lua 5.1 8/8, новый `test_realm_identity.py` (26).

    тот же выпуск — PvE/PvP мира выводится, хотя клиент его не отдаёт.
    Дамп API клиента (272 пространства, 4950 функций) не содержит ни одной
    функции, отдающей тип реалма: есть только признаки. Что вернул зонд в игре
    (билд 1.60.1.71139):
        GetRealmName = ""            GetNormalizedRealmName = ""
        GetPlayerInfoByGUID = ""     GetAutoCompleteRealms = {}
        GetCVar portal = "EU"        UnitName/UnitFullName = "Wolfy"
    Сделано:
      - `NspRealmProbe()` переписан: 18 вызовов вместо 7, каждый под pcall и с
        проверкой существования (`rawget(_G, name)`, иначе в билде без функции
        probe печатал бы "attempt to call a nil value" вместо ответа). Покрыты
        четыре пути к имени мира, `C_PvP.GetZonePVPInfo`, `C_PvP.IsPVPMap`,
        три `IsWarMode*`, флаг PvP (`UnitIsPVP`, `GetPVPDesired`, таймер),
        `GetInstanceInfo`, `C_Map.GetMapInfo` (mapType) и `GetCVar portal`;
      - `NspPvpModeGuess()` — PvE/PvP по флагу PvP игрока, с явными МОЛЧАНИЯМИ:
        в инстансе, в санктуарии и в своей столице флаг гасится на любом мире,
        поэтому там ответ nil, а не догадка;
      - `NspRealmRules()` — тип правил из имени мира ("... PvE" / "... PvP" /
        "... RP PvP"); проверено на всех 11 мирах снимка, ни один не спутан;
      - `/nspy realm` печатает тип правил выбранного мира и что говорит флаг;
        `/nspy realm <N>` предупреждает одной строкой, если тип мира и флаг
        расходятся (решает игрок — эвристика может врать на ручном /pvp).
    Проверки: 957 тестов, Lua 5.1 8/8, новые `test_pvp_mode.py` (17) и
    `test_realm_autodetect.py` (12).

    тот же выпуск — автоопределение мира перебирает ВСЕ пути к имени мира, а не
    три штатных. Клиент их не отдаёт, поэтому путей несколько и принимается
    первое совпадение с именем мира из снимка сайта: GetRealmName,
    GetNormalizedRealmName, GetPlayerInfoByGUID (по всем возвратам, а не по
    номеру — в разных сборках мир то 7-й, то 8-й), запись аккаунта Battle.net по
    своему GUID (normalizedRealmName / realmName, включая вложенную
    gameAccountInfo), GetGuildInfo и ростер гильдии. Ростер принимается только
    при единогласии всех записей: у кросс-реалмовой гильдии он ничего не говорит
    о СВОЁМ мире. Мусор (пустая строка, «?», другой регистр, чужой кластер)
    отсеивается проверкой по списку. Найденный мир сразу пишется в базу
    (db.realm, db.debug.realmAuto) — иначе каждая сессия начиналась бы с
    перебора заново, а записи успевали бы получить ключ «Имя-?».

    Зонд расширен: запись аккаунта Battle.net, GetGuildInfo и ростер гильдии,
    C_Club для гильдии, CVar realmName/lastRealm/clusterName/agentUID/realmList/
    battleNetRealm, GetChannelList, UnitFullName по чужому юниту, GetCurrentRegion.
    Каждый вызов под pcall и с проверкой существования — в билде без функции
    зонд печатает «no api», а не «attempt to call a nil value».

    Установлено замером (не догадкой): имя мира в Forever не отдаёт НИ ОДИН
    штатный путь, а UnitName для юнита возвращает (имя, ФАМИЛИЯ) — второй возврат
    это фамилия двучастного имени, а не мир, поэтому путь «взять мир из юнита»
    закрыт. Записи пиров свой мир не подскажут: аддон ставит всем встреченным мир
    ОТПРАВИТЕЛЯ (`local realm = PlayerRealm()`), так что чужой пакет несёт не наш
    мир.

## 1.6.6 (2026-11-30, отдельно не выпускалась — вышла в составе 1.6.7)

    Дельта к выпущенной 1.6.5. Собирает всю работу 29–30 ноября;
    нумерация 1.7.0/1.8.0 была внутренней и публикации не получила.

    1.6.6 (2026-11-30) — база перестала теряться целиком: потолок записей.
    29.11.2026 клиент не смог прочитать SavedVariables, и база исчезла молча:
        [E][Lua] Error loading .../NearbySpy.lua: constant table overflow
    Аддон, не увидев таблицу, поднял пустую и на выходе записал её поверх старой:
    59 375 записей превратились в 0, в чате ни слова. Локализация причины:
    SavedVariables грузится как ОДИН Lua-чанк, а в Lua 5.1 пул констант на
    функцию ограничен 262 143. Замер loadstring на файлах этого формата:
    40 000 / 60 000 / 64 000 / 66 000 записей — OK, 68 000 и выше — та самая
    ошибка. То есть предел ~65 тыс. записей, и база 23.11 (81 347) стояла в 96 %
    предела.
    Теперь `NSP_CONST.REC_CAP = 10 000` (~2.4 МБ, ~15 % предела): база держит
    свежие встречи, старые вытесняются. Вытеснение амортизированное (раз в
    REC_EVICT_SLACK = 500 новых записей, `NspEvict`), возраст берётся по
    ЭФФЕКТИВНОМУ времени — запись из обмена без своей встречи не выглядит
    древней и не вылетает первой. Первое вытеснение за сессию печатается в чат
    одной строкой, `/nspy mem` показывает «записей N из 10000» и сколько
    вытеснено всего; `debug.evicted/evictedAt` внесены в белый список prune.
    Проверка на живом SV (12 758 записей): осталось 10 000, вытеснены самые
    старые, у оставшихся возраст 3.8–10.5 ч.

    1.6.6 (2026-11-30) — счётчик «ОБНАРУЖЕНО» показывает полное число, как на сайте.
    Пока база была одна и большая, размер локальной таблицы и был ответом на
    «сколько игроков я знаю». С потолком записей это перестало быть правдой: в
    SV лежат только свежие встречи. Полное число знает сайт — и оно уже лежит в
    клиенте: вложенный аддон `NearbySpy_Data` (датапак `/api/datapack.lua`) несёт
    готовые `total`, `levels`, `classes`, `factions`. Новая `NspCensus()` читает
    его, и карточка, фракции, график уровней и классы берутся оттуда, без прохода
    по базе. В подписи карточки — дата снимка (`ОБНАРУЖЕНО · 30.11`): число от
    сайта это данные на дату, а не живой счётчик. Если аддона данных нет (или в
    нём нет среза игры) — окно падает на локальные агрегаты, как раньше.
    Локальными остались только окна: «активны < 5 мин», 15m/1h, «новые за
    сессию» — они про список, а не про мир.

    1.6.6 (2026-11-30) — датапак обновляется кроном, а не руками.
    В шапке `NearbySpyData.lua` было написано «Auto-updated weekly», но обновлять
    было нечем: файл стоял от 26.11 с 110 780 игроками, тогда как сайт уже знал
    162 668. Новый `scripts/refresh_datapack.sh` качает снимок, проверяет его в
    настоящем Lua 5.1 (компиляция, total > 0, 60 уровней), ставит версию аддона
    данных по дате снимка, заливает оба аддона в `_forever_` со сверкой md5 и
    собирает `dist/NearbySpy_Data-<дата>.zip`. Крон: понедельник 09:15, лог
    `state/datapack.log`.
    Тесты: `test_census_and_cap.py` — снимок читается как есть (total/levels/
    classes/factions), отсутствие модуля и нулевой срез дают nil, классы
    отсортированы; поставляемый файл данных обязан компилироваться, иметь 60
    уровней, суммы по уровням/классам/фракциям не больше total, а версия в .toc
    совпадать с датой снимка; потолок — самый старый вытесняется, свежий остаётся,
    peer-запись с lastSeen=0 не вылетает, буфер окна пересобирается, gearRing
    чистится, счётчик и debug-итог сходятся; проводка — вытеснение стоит ДО
    вставки, при входе oversized файл тоже режется, prune держит nPlayers.



    1.7.0 (2026-11-27) — gender is recorded for every player you meet.
    `UnitSex` is read on each observation and stored as a "Male"/"Female" code
    inside the existing `cfs` bit mask (bits 9-10), so the record layout stays at
    16 slots: no memory growth, no migration for receivers, and older files keep
    parsing unchanged. Unknown gender is code 0 and reads back as nil. It is
    filled on first sighting and never overwritten, the same rule as race.
    Reason: the site's 3D viewer has to pick the right character model, and a
    female character rendered with the male model looks plainly wrong.

    1.7.0 (2026-11-27) — the "Fresh" tab is now the sum of "New" and "Exchange".
    It used to be a bare five-minute window, so on a long session it read LOWER
    than the two tabs it is made of: an hour in a capital gave New 900,
    Exchange 400 and Fresh 60, and the three numbers could not be compared. Fresh
    now counts its window (records of earlier sessions included, as before) plus
    own finds of this session plus channel records of this session, so it is a
    superset of both and the list is ordered by effective time, where channel
    records compete on equal terms. The 500-row ceiling is unchanged, as is the
    meaning of "New" (own finds only) and "Exchange" (channel, this session).
    The "ACTIVE < 5 MIN" metric card keeps the pure five-minute count — its label
    promises exactly that, and it now has its own counter (`freshWin`).
    Tests: `test_fresh_tab_is_new_plus_the_channel` in `test_tab_counts.py`, red
    before the change (the tab read 1 where the sum is 6).

    1.6.6 (2026-11-29) — `/nspy ask` now answers you in chat, both ways.
    The request itself worked: a live save showed `askSent=1`, `askIn=12`,
    nineteen rows from one peer landed in the database — and not a single line
    appeared in chat after the send, so the command looked broken. Everything
    about ARRIVAL went through `D()`, which writes only to the SavedVariables
    ring unless debug mode is on.
    Now the arrival is printed like the send is: one line per peer with the row
    count and the new/updated split (`peer ask: answer from <name> - 19 rows
    (5 new, 14 updated)`). One line per peer, not per packet: answers travel in
    batches of five records, and twelve packets would have printed twelve
    identical lines. An equipment snapshot rides under the same A1 tag but
    carries no rows, so it no longer uses up that one report.
    Silence is reported too. If nothing arrives within two minutes the window
    is still open and the player is told so, with a pointer to `/nspy ask list`
    and `/nspy ask status`; when the window closes with no answers at all there
    is a closing line naming the target. Until now the open request sat in
    memory until the client restarted: the sweep runs on the drain timer, so
    expired requests are dropped and no longer leak.
    Tests: `test_ask_feedback.py` — 12 checks (one report per peer, gear packet
    does not consume it, foreign nonce stays silent, quiet warning fires once
    and not on every 1.2 s tick, closing line names the addressee, expired
    entry is removed).

    1.6.6 (2026-11-29) — a reload no longer throws away an answer in flight.
    A request is remembered only in memory, so `/reload` (or a client restart)
    right after `/nspy ask` orphaned every answer still being drained: a peer
    spreads 300 rows over several minutes in packets of five, and each packet
    was rejected as "no open requests" — a live save recorded exactly that,
    ten minutes after the request went out, with `askStray=1`. Nothing landed
    in the database and the exchange tab stayed empty.
    The request nonce, its addressee, deadline and row count now live in
    SavedVariables, bounded by the same eight-entry ceiling and expiring on the
    same 15-minute window; an incoming answer restores the request on the spot,
    and the sweep clears expired entries so the file does not grow.
    Tests: `test_ask_feedback.py`, class `ReloadSurvivalTests` — answer after a
    reload is applied and not counted as foreign, row totals survive, an expired
    saved request is not restored, live ones are kept.

    1.6.6 (2026-11-29) — what `/nspy ask` brings now shows up in the exchange tab.
    The tab listed only records the channel taught us for the FIRST time: the
    "new" mark is set when the player is unknown to us, so an answer about
    someone we had already met (our own sighting, `/who`, chat) updated the row
    silently and the request looked like it returned nothing.
    An answer to our own request now sets a separate mark (third bit of the
    existing `peerFlags` mask, so the record layout stays at 16 slots and
    receivers need no migration) and the exchange tab counts it alongside the
    first-time rows. `/nspy peer new` follows the same rule, so the command and
    the tab cannot disagree.
    Tests: `test_ask_tab.py` — mask bits are independent (the old arithmetic
    dropped everything above the second bit), the answer flag reaches the record,
    a known player answered by a request appears in the tab while a row from a
    previous session does not.

    1.6.6 (2026-11-29) — the exchange tab counts new arrivals while the window is open.
    Chat kept reporting "5 new" from the channel while the tab number stood
    still. Two silent reasons:
    · A new channel record never entered the window's recent buffer. The write
      path guarded the buffer call with `observed`, and exchange packets arrive
      with observe=false, so for exactly those rows the call never ran: they
      appeared only after a full rebuild (another tab click, reopening the window).
    · Nothing repainted on arrival at all. The window was updated from OnShow,
      a tab click and the "all realms" checkbox only.
    The buffer now takes a record by its effective time (own sighting, else the
    packet time), and every write asks for a repaint — coalesced to one per two
    seconds, so a burst of five records does not repaint the window five times.
    Measured on a live save with an already-built buffer: five incoming channel
    records moved the tab from 323 to 327 (one is evicted by the 500-row ceiling),
    where the old code moved it by zero.
    Tests: `test_window_live_refresh.py` — the buffer call is not guarded by
    `observed`, both write paths request a repaint, five calls schedule one paint,
    a hidden window schedules nothing, a window closed during the wait is not
    repainted.

    1.6.6 (2026-11-29) — one answer carries 600 records instead of 300.
    A three-hour request against a live save found 506 usable records at one
    peer, but the ceiling cut the answer at 300 — and asking again brought the
    same top, not the remainder, because answers are always ordered newest
    first. 600 makes a whole three-hour window fit.
    Cost: 120 messages of five records, about two minutes of channel at the
    1.2 s drain step (measured on the live save: 506 records → 102 messages →
    ~2 min). The 15-minute answer window still covers it with room for server
    throttling. The answer queue capacity moved with it (320 → 640): it is a
    separate ceiling from ordinary encounters, and leaving it at 320 would have
    dropped the tail of every full answer without any error.
    Tests: `test_peer_ask_answer.py` — the ceiling is asserted by behaviour
    (605 own encounters produce exactly 600 rows, newest first), and a new check
    keeps the queue capacity at or above the answer ceiling.

    1.6.6 (2026-11-29) — receive limits split, fair drain slot, and /nspy askall.

    Receive had ONE counter for everything (120 messages a minute). A full ask
    answer goes out as up to 120 messages, so it shared that budget with live
    traffic in a capital (30-50 a minute), and live packets were dropped as
    "rate limit" — silent data loss that looked like a channel problem. Answers
    and ordinary packets now have separate counters (240 and 120) plus a total
    guard of 300, which is counted over the SUM of the two, so it is a real
    ceiling rather than decoration: a flood cannot get through by alternating
    packet types.

    Drain had one slot and a FIFO queue, so an answer in the head occupied it
    for its whole length: 600 rows = 120 messages ≈ 2.4 minutes during which
    live encounters were not sent at all. Every tenth message of an answer now
    yields the slot to an ordinary record if one is waiting. This does not add
    throughput (the channel still carries ~65 messages a minute) — it removes
    the blockage. Answer rows keep their order; pulling a record out of the
    middle only joins the neighbouring answer rows into one batch.

    `/nspy askall [minutes]` walks the peers of the channel one at a time:
    the list comes from the senders the channel already tracks, the next request
    goes out only when the drain queue is nearly empty (≤ 8 messages) and 45 s
    have passed, so two answers never compete for the channel. `/nspy askall
    stop` and `/nspy askall status` control and inspect the walk. Its state
    lives in SavedVariables: a /reload used to be able to kill an unattended
    round silently, the same trap that `peerAskOpen` was saved from. The
    open-request ceiling grew 8 → 32, because the walk keeps a request open for
    every peer it has asked until the window expires; at 8 the ninth request
    evicted the first and that peer's answer arrived as a stray.

    Both `/nspy ask` and `/nspy askall` are removed from the help window (owner's
    request): they exchange databases between own installations rather than
    being part of the everyday command list. The commands still work. Their chat
    output carries progress only — one line per step, no trailing hint lines:
    `/nspy askall 180` prints `askall: 20 peers, window 180 min`, then one
    `askall 3/20: <name>`, then `askall done: 20 asked, 0 skipped`. The same
    trimming removed the "where to look next" hints from `ask`, `ask status`
    and the quiet-window notices.

    Tests: `test_peer_limits.py` — an answer burst keeps live packets alive,
    each bucket still has its ceiling, the total guard is below the sum of the
    buckets and a mixed flood stops exactly on it, a live row jumps ahead after
    the streak without losing a single answer row, and the walk asks one peer at
    a time, honours the gap and the drained queue, reports refusals without
    stalling, announces its end and stops when sharing is off.

## 1.6.5 (2026-11-26, ВЫПУЩЕНА)

    ⚠️ Обе внутренние записи ниже (метки «номер не назначен» от 26.11.2026) ушли
    в ЭТОТ публичный релиз — в следующий changelog они больше не попадают.
    Ниже — то, что видит игрок, то есть дельта к выпущенной 1.6.4. Баги,
    введённые и починенные ВНУТРИ этого цикла (транспорт снапшотов экипировки,
    восстановление TacticalFilter, невидимость peer-записей в списке), до
    игрока не доходили и в публичную часть не попадают.

    1.6.5 (2026-11-26) — обмен игроками больше не ждёт клика.
    Раньше отправка шла только `SendChatMessage` в канал, а клиент пускает его
    ИСКЛЮЧИТЕЛЬНО из hardware-события. Замер по живому SV: 66 893 клика по
    3D-миру = ВСЕ отправки, а движение, каст, смена цели и ролл = 7 000+ попыток
    и НОЛЬ отправок, плюс попапы «операция недоступна». Следствие: очередь стояла
    на потолке постоянно (`queued=60` при `sent=0`), снапшоты экипировки
    вытеснялись пачками (`gearDropped` до 56).
      - весь трафик уходит аддон-сообщением по префиксу `NearbySpy`, слив по
        таймеру с шагом 1.2 с (измеренный потолок ~65 сообщений/мин);
      - `SendChatMessage` остаётся фолбэком, `db.peerViaAddon = false`
        возвращает старый транспорт одной настройкой;
      - ⚠️ совместимость: клиенты старее 1.6.5 нас больше НЕ слышат. Обратное
        направление сохранено — они продолжают кормить нас. Решение владельца от
        26.11.2026; после обновления всех сторон обмен идёт по новому транспорту.

    1.6.5 (2026-11-26) — запрос базы больше не уничтожается собственной очередью.
    Запрос `Q1` ставится в ГОЛОВУ очереди, чтобы уйти первым, а освобождение
    места снимало голову. В столице очередь стоит на потолке постоянно, поэтому
    каждая новая встреча удаляла именно запрос: живой SV дал `askOut=2` при
    `askSent=0` и две строки «Peer queue full: dropped ?».
      - вытеснение пропускает управляющие пакеты и снимает самую старую РЯДОВУЮ
        запись; если очередь состоит только из запросов, новая запись не ставится
        и это сказано в логе;
      - окно ожидания ответа 180 → 900 с: ответ встаёт в ХВОСТ очереди
        отправителя, а слив идёт по одному сообщению на шаг, поэтому при полной
        очереди ответ физически не приходит раньше 7–10 минут.

    1.6.5 (2026-11-26) — окно игроков больше не подтормаживает.
    Каждая перерисовка делала четыре полных прохода по базе (61 435 записей):
    сортировка 74 мс в lupa → 242–606 мс в клиенте, плюс 8 001 вызов клиентского
    API на 500 строк (16 на строку). Перерисовок — семь мест вызова, поэтому
    переключение табов ощущалось как фриз.
      - список последних держится буфером на 500 записей: вставка бинарным
        поиском, хвост вытесняется, пересборка только при первом показе за сессию;
      - кэш списка и агрегатов на 3 с по состоянию выборки, а НЕ по версии данных
        (версия росла на каждую запись, и в городе кэш не срабатывал ни разу);
      - текст пишется только при изменении, позиция строки задаётся один раз:
        8 001 вызов API → 1 на перерисовку.

    1.6.5 (2026-11-26) — фильтры мира, класса и уровня убраны из окна.
    Решение владельца: «фильтр убираем полностью, будет такое только на сайте».
    Разрезы по мирам, классам и уровням делает сайт, где для этого есть вся база;
    окно показывает список последних встреч. Освободившиеся 32 px отданы списку,
    шесть осиротевших ключей локалей убраны.

    1.6.5 (2026-11-26) — числа на табах совпадают с тем, что показывает список.
    Считались они по всей базе (63 401 запись), а список строится из последних
    500: на «Обмен новые» стояло 953 при 462 строках. Теперь два разных смысла:
      - «Все» — без числа: размер базы это не список;
      - «Свежие» и «Обмен новые» — длина списка, посчитанная ТЕМ ЖЕ отбором, что
        и сам список (расхождение невозможно по построению);
      - «Новые» — сколько новых ВСЕГО за сессию, даже если в список помещается 500.

    1.6.5 (2026-11-26) — большие счётчики сокращены: 20 257 → «20.3k».
    Шестизначные числа распирали табы и карточки. До тысячи — как есть, дальше
    k/M/B с одним знаком после точки, точка (не запятая), хвостовой «.0»
    срезается; значения, которые при округлении дали бы «1000k», перескакивают
    единицу (999 500 → «1M»). Ширины полос и внутренние значения не тронуты —
    сокращается только текст.

    1.6.5 (2026-11-26) — /nspy ask работает и есть в справке.
    Команда существовала как `peer ask`, но ветки для `ask` в диспетчере не было:
    ввод уходил в `else` и молча открывал окно помощи — ни ошибки, ни намёка. В
    справке команда не значилась ни под каким именем, узнать о ней можно было
    только из чужого сообщения в чате. Теперь обе формы ведут в одну ветку,
    разбор аргументов вынесен в `NspParseAsk` (внутри ветки его нельзя проверить
    тестом), команда добавлена в `HELP_COMMANDS` с описаниями во всех шести
    локалях: 15 → 17 команд.

    1.6.5 (2026-11-26) — записи из канала видны в «Свежих».
    Возраст считался как `now - lastSeen`, а у записи, пришедшей по обмену,
    `lastSeen = 0` (мы этого игрока сами не встречали) — она выглядела «старой на
    56 лет» и в «Свежие» не попадала никогда. Теперь возраст и порядок считаются
    по эффективному времени: своя встреча, иначе время пакета.

    Проверки релиза: 71 файл тестов зелёные, Lua 5.1 компилирует все 8 файлов,
    локали паритетны (126 ключей в каждой из шести), локалов в главном чанке
    195 из 200.

## Номер не назначен (2026-11-26, внутренняя запись: транспорт обмена)

    Отправка переведена на аддон-сообщения: очередь больше не ждёт клика.

    До этой правки обмен уходил только `SendChatMessage` в канал, а клиент
    пускает его ИСКЛЮЧИТЕЛЬНО из hardware-события. Замер по живому SV:
    66 893 клика по 3D-миру = все отправки, а движение/каст/смена цели/ролл =
    7 000+ попыток и НОЛЬ отправок плюс попапы «операция недоступна».
    Следствие: `queued=60` при `sent=0`, снапшоты вытеснялись пачками
    (`gearDropped=49…56`), очередь жила в потолке постоянно.

    Замер транспорта отдельным аддоном-зондом `NSGateProbe` (1.60.1.70291):
      • `C_ChatInfo.SendAddonMessage` hardware-гейта НЕ имеет — уходит из
        C_Timer, тогда как контрольный `SendChatMessage` в те же секунды
        отбивался;
      • предел 255 байт, превышение обрезается МОЛЧА при `res=0`
        (400 и 1000 байт пришли как 255);
      • частота: пачка ~10, устойчиво ~1 сообщение в секунду (~65/мин).
        Минутная серия 600 за 60 с дала 74 эха (12%) и 526 потерь без единой
        ошибки — поэтому шаг слива не меньше секунды.

    Что сделано:
      - `PeerWireSend` — одна точка отправки: аддон-сообщение по префиксу
        `NearbySpy` (тип CHANNEL + номер канала), фолбэк на `SendChatMessage`,
        если API нет; `db.peerViaAddon = false` возвращает старый транспорт
        одной настройкой, без переустановки;
      - `PeerStartTimer` — слив по `C_Timer` каждые `PEER_TIMER_STEP` = 1.2 с
        (50 сообщений/мин при потолке ~65). Проверено зондом на живом клиенте:
        50 за минуту → эхо 50, потерь 0, блокировок 0;
      - приём слушает ОБА пути: `CHAT_MSG_ADDON` по нашему префиксу плюс
        прежний `CHAT_MSG_CHANNEL`. Клиенты до этой версии префикс не знают,
        поэтому НАС больше не слышат — решение владельца (26.11.2026), а
        обратное направление сохранено: они продолжают кормить нас;
      - в ветке префикса фильтр только по префиксу: `CHAT_MSG_ADDON` несёт тип
        рассылки, а не имя канала, поэтому `IsPeerChannel` там неприменим;
        рассылки не-CHANNEL тем же префиксом игнорируются, чтобы не смешать
        провенанс;
      - счётчики `viaAddon`/`viaChannel`/`addonIn`/`timerSent`/`timerFail`/
        `timerTicks`/`timerOn` + ключи `peerTransport`/`prefix` в белом списке
        чистки диагностики.

    Отдельно пойман и исправлен собственный промах: снапшоты экипировки
    (`PeerDrainGear`) остались на старом транспорте и после переноса слива на
    таймер давали БЛОКИРОВКУ на каждом пакете — в живом SV строка `BLOCKED`
    стояла вплотную к каждой `Peer gear sent`, `peerGate` вырос 172 → 257, игрок
    видел попапы. Теперь через `PeerWireSend` идут ВСЕ три пути отправки, и это
    держит тест: прямых вызовов в файле ровно два, оба внутри `PeerWireSend`.

    Живая проверка после правки (SV, 3 минуты игры):
      prefix `NearbySpy/0 reg=true`, peerTransport `addon`
      viaAddon 140, viaChannel 0     — ни одной отправки старым путём
      addonIn 140, selfEcho 140      — столько отправили, столько вернулось
      timerOn 1, timerTicks 486, timerSent 169, timerFail 0
      queued 0, dropped 0, gearDropped 0, gearQueued 0
      строк блокировок в кольце НОЛЬ (было 13 за такой же интервал)

    Тесты: `tests/test_peer_transport_addon.py` — 17 кейсов (пакет уходит
    аддон-сообщением и старый SendChatMessage не трогается; фолбэк без API;
    принудительный старый транспорт; исключение внутри API сообщается, а не
    выбрасывается; счётчики доезжают до debug; регистрация префикса и «api
    missing»; таймер опустошает очередь БЕЗ единого клика; таймер молчит на
    пустой очереди; ветка префикса зовёт общий `ReceivePeerMessage` и ставит
    гейт секретных строк до сравнений; ровно два прямых вызова отправки;
    счётчик таймера считает дельту). RED на HEAD: 13 из 14 первых падают.
    67 файлов зелёные, компиляция Lua 5.1 всех 8 файлов OK, локалов в главном
    чанке 197 из 200, паритет локалей чист.

## Номер не назначен (2026-11-26, внутренняя запись)

    Запрос базы у пиров не уходил в канал вообще: `askOut=2`, `askSent=0`,
    в составе канала (`kinds`) ни одного `A1`. Найдено по живому SavedVariables
    (9 минут игры):

      [09:11:38] Peer ask queued: Q1;50;qyo51
      [09:14:50] Peer queue full: dropped ?     <- это был запрос
      [09:18:42] Peer ask queued: Q1;1o;qyzx2
      [09:18:43] Peer queue full: dropped ?     <- через СЕКУНДУ

    Причина: `PeerAskSend` ставит запрос в ГОЛОВУ очереди, чтобы он ушёл
    первым, а `QueuePeerNew` освобождал место снятием головы. В столице
    очередь стоит на потолке постоянно, поэтому каждая новая встреча удаляла
    именно запрос.

      - вытеснение пропускает управляющие пакеты и снимает самую старую
        РЯДОВУЮ запись (`PeerEvictIndex`): запрос приводит десятки записей
        от пира, одна встреча — не стоит ничего;
      - если очередь состоит только из запросов, новая запись не ставится, и
        это сказано в логе;
      - `PeerAskSend` соблюдает потолок: голый `table.insert` давал 61 элемент
        при лимите 60, и очередь за потолком читалась «полной» вечно;
      - истечение по TTL смотрит ВСЮ очередь, а не только голову: свежий
        запрос в голове не давал истечь записям за собой;
      - в логе у элемента очереди есть имя (`PeerItemLabel`): запрос читается
        как «Q1 60m», а не «?». Именно «dropped ?» дало ложный отчёт «отказов
        ноль» при askSent=0. Истёкший запрос считается отдельно (`askExpired`);
      - `ASK_OPEN_TTL` 180 → 900 с: ответ встаёт в ХВОСТ очереди отправителя,
        а слив идёт по одному сообщению на `PEER_GAP` (10 с, 7 при загруженной),
        поэтому при полной очереди ответ физически не приходит раньше 7–10
        минут. Замер той же сессии: 30 ответов приняты, 14 отбиты по закрытому
        окну.

    Тесты: три RED-кейса в `test_peer_ask_transport.py` (запрос выживает при
    встречах позади него; очередь не превышает потолок; в кольце нет
    безымянного «dropped ?»), все три падают на прошлом коде с реальным
    выводом. Два харнесса научены новым хелперам: `test_peer_batch.py` тянет
    настоящие `PeerItemLabel`/`PeerEvictIndex`, `test_zone_map.py` берёт срез
    по смыслу, а не по исчезнувшему тексту цикла.

## 1.6.4 (2026-11-26, ВЫПУЩЕНА)

    ⚠️ Все внутренние записи 1.6.4 ниже (и метка «номер не назначен» от
    25.11.2026) ушли в ЭТОТ публичный релиз — в новый changelog они больше
    не попадают. Внутренние номера опережают публичные, это история разработки.

    1.6.4 (2026-11-25) — zoneId обязан описывать ту же зону, что текст записи.
    Найдено по живому SavedVariables 25.11.2026 (файл 18.9 МБ, 59 375 записей):
      362 записи с текстом одной зоны и zoneId ДРУГОЙ
        (Xana Thar: «Штормград» + id 1436; Wynn Fury: «Шен'дралас» + id 1453)
      7 015 записей с текстом и вообще без id
    Причина в UpsertPlayer: ростер гильдии отдаёт зону ТЕКСТОМ и без id
    (HandleGuildRoster), /who до появления вшитой таблицы резолвил не всякое
    имя — текст обновлялся, а id оставался от прежнего наблюдения. До 1.6.3
    это было невидимо (окно показывало текст), после перехода на ZoneDisplay(id)
    стало видимым: игрок в Штормграде показывался под чужим id, и на сайт уходил
    неверный zoneId.
      - UpsertPlayer: текст зоны обновился, а data.zoneId не пришёл —
        пересчитываем id по тексту (ZoneIdByName);
      - NspFixZoneIds (db.zoneIdFixed = 1): разовый проход по базе, решение
        всегда в пользу ТЕКСТА (он пишется каждым наблюдением, id — только
        когда источник прислал), заодно досстанавливает отсутствующие id;
      - счётчики db.debug.zoneIdFixed / zoneIdAdded (+ в белом списке prune).
    Прогон настоящей миграции на живом SV (lupa, метатаблица схемы как в
    клиенте): 362 исправлено, 7 015 досстановлено, конфликтов 0, 128 мс,
    покрытие zoneId 85.6% → 97.4%, повторный прогон инертен.
    tests/test_zone_id_fix.py: 13 кейсов (миграция + апдейт без id); на коде
    v1.6.3 падает.

    1.6.4 (2026-11-25) — мусор верхнего уровня SavedVariables: probe / probeOn.
    Вывод API-пробы от 08.11 (неймспейсы, образцы торговцев) — около 130 КБ.
    В коде ключи не упоминаются с 23.11 (NearbySpy_Probe.lua удалён), но
    NspPruneDebug чистит только db.debug, а верхний уровень оставался.
      - чистка включена в тот же разовый проход (db.debug.probePruned);
      - ⚠️ правило на будущее: снял фичу — проверь ВЕРХНИЙ уровень SV, не
        только db.debug; SavedVariables мержатся и ничего не забывают.

    1.6.4 (2026-11-25) — битый UTF-8 в SavedVariables: обрезка строк по байтам.
    В живом файле 6 некорректных UTF-8 последовательностей (0xD1 без пары):
    `string.sub` считает БАЙТЫ и рвёт кириллицу/CJK пополам. Источники —
    кольцо печати, имена в PeerEsc, msgLog, ProbeText, тег мира.
    Файл перестаёт быть валидным UTF-8: Python-парсер выгрузки читает
    errors="replace" и терпит, Go на сайте подставил бы U+FFFD (тихая порча
    текста).
      - NspCut(s, n) — обрезка по байтам без разрыва символа: идём назад по
        continuation-байтам (0x80..0xBF) до lead (0xC0..0xF4), и если от lead
        до конца куска не ровно need байт — отбрасываем начатую
        последовательность целиком;
      - применено в 10 местах обрезки (printRing, samples, R-кольцо, ProbeText,
        PeerEsc, lastErrorMsg ×2, msgLog, тег мира);
      - ⚠️ первая версия функции была неверной (не проверяла, ЗАВЕРШЕНА ли
        последняя последовательность) — тест на все длины префиксов это поймал;
      - NspCut вынесена в nsp_helpers.CUT_PRELUDE: харнессы, вырезающие
        диагностику, обязаны её приносить.
    tests/test_utf8_cut.py: 11 кейсов (ASCII, кириллица, CJK, 4-байтные,
    ВСЕ префиксы смешанной строки, аргументы-не-строки, PeerEsc после правки).

    1.6.4 (2026-11-25) — потолок сессии инспекта выбирался за 5 минут и молчал.
    MAX_PER_SESSION=200 при шаге 0.9–1.8 с — это ~5 минут игры; дальше новые
    встречи не инспектировались вовсе. Замер по живому SV (59 375 записей,
    сессия 24.11): из 3 877 unit-встреч за сутки снимок получили 2 029 (52%),
    droppedFull за все сессии 1 500. Оба выхода по потолку были молчаливыми:
    «новые встречи не инспектируются» нельзя было отличить от «инспект выключен».
      - MAX_PER_SESSION 200 → 600 (9–18 минут игры), MAX_QUEUE 80 → 160;
      - отказ по потолку считается: sessionFull (Request) и sessionDrain
        (запись уже стояла в очереди) — в /nspy gear и в inspectTotal;
      - шаг (0.9–1.8 с) НЕ трогали: замер 19.11 показал timeout 3.9% от sent,
        теряются запросы на ушедшем игроке, а не на флуде.
    tests/test_peer_gear_orphan.py (InspectLimitsTests): потолок берётся ИЗ КОДА,
    сессия доводится до него настоящим прогоном «запрос → ответ → пауза».

    1.6.4 (2026-11-25) — orphan-буфер peer-снапшотов: G7 ждёт своей встречи.
    Пакеты G7 (снапшот) и N7 (встреча) идут по каналу независимо, и снапшот
    часто приходит первым. Приём выбрасывал его без строки игрока — «создавать
    запись из одного снапшота нельзя». Живой SV 25.11.2026: gearIn=25 против
    gearOrphan=19, то есть 43% принятых снапшотов терялись ровно так; по всей
    базе 1 561 снимок из peer при конверсии 3.8% у 41 250 peer-записей
    (у unit — 29%).
      - NSP_INSPECT.BufferPeerGear / AdoptPeerGear / OrphanStats;
      - границы: ORPHAN_MAX=200 имён, ORPHAN_TTL=900 с, при переполнении
        вытесняется самый старый; ключ — имя без регистра (мир в пакете может
        быть подставлен получателем, баг 1.6.0);
      - усыновление вызывается из UpsertPlayer в ветке СОЗДАНИЯ строки —
        только там строка новая, а снапшот уже ждёт; пишется через Store, то
        есть попадает в gearRing и вытесняется вместе с остальными;
      - свежайший выигрывает: отложенный старый снапшот не затирает новый;
      - счётчики в SV: gearBuffered / gearAdopted / gearOrphanHeld /
        gearOrphanExpired + строка в /nspy peer gear;
      - буфер НЕ создаёт строку игрока (иначе на сайт уйдёт игрок без класса и
        уровня) и не отправляет снапшот обратно в канал (from).
    tests/test_peer_gear_orphan.py: 13 кейсов (усыновление, регистр имени,
    кольцо, свежесть, TTL, граница, «строка не создаётся», связка файлов,
    сквозной G7→буфер→строка); на коде 1.6.3 падают все.

    1.6.4 (2026-11-25) — кольцо вытеснения теряло снимки, которых в нём не было.
    Снимок, у которого ключа в `gearRing` нет, не вытесняется НИКОГДА: кольцо
    удаляет только записанное в нём. Живой SV 25.11.2026: 642 снимка (все от
    20–22.11, до появления регистрации) вне кольца при 4926 учтённых — файл держал
    на 642 снимка больше задуманного лимита, и снять их было нечем.
      - BackfillRing(db) в J.Start(): сироты встают В ГОЛОВУ кольца в порядке
        возрастания времени снимка (вытеснение идёт с головы — уйдут первыми,
        как если бы кольцо вело их с самого начала);
      - порядок детерминирован (сортировка по at + ключу): pairs() обходит
        таблицу по-разному, без второго критерия файл отличался бы от входа к входу;
      - проход идемпотентный и стоит раз за сессию: замер на живой базе
        (59 626 игроков) — 56 мс в первый раз, 27 мс на повторном;
      - счётчик db.debug.ringBackfilled (+ в белом списке prune);
      - MAX_GEAR 6000 → 12000: кольцо чистит ТОЛЬКО SV (в БД снимок лежит вечно),
        поэтому его смысл — буфер на простой выгрузки; 6000 при живых ~6200
        снимках давало меньше суток запаса, 12000 — шесть (≈2.4 МБ).
    Прогон на живом SV: 642 зарегистрировано, вне кольца осталось 0.

    1.6.4 (2026-11-25) — очередь инспекта была свалкой: 160 слотов, полезны 9.
    LIFO-разбор берёт свежие записи, а запись старше MAX_AGE (12 с) выбрасывается.
    При шаге 0.9–1.8 с обслуживаемая глубина — 7–13 записей, значит из 160 слотов
    ~150 были мёртвым весом, который объявлял очередь полной. Живой SV, сессия
    25.11: expired=100 из queued=293 — треть очереди.
      - MAX_QUEUE 160 → 32 (двойной запас над замеренной глубиной);
      - SweepExpired чистит истёкшее ДО проверки на полноту (порог #queue >= 8),
        снимает ключ из queuedGuid — иначе игрок навсегда остаётся «уже в очереди»;
      - полная очередь вытесняет ГОЛОВУ, а не отказывает новичку: LIFO обслужит
        новичка следующим, а голова не будет обслужена никогда. Раньше отказ
        выбрасывал ровно самую перспективную запись — того, кто стоит перед нами;
      - шаг (0.9–1.8 с) НЕ трогали: timeout=8% от sent уже у порога отката 10%;
      - PER_PLAYER_COOLDOWN (6 ч) НЕ трогали: замер показал, что он не узкое
        место, а защита — снижение лишь перекачало бы записи из skipCooldown в
        expired, потому что очередь ограничена не притоком, а темпом разбора.
    tests/test_peer_gear_orphan.py: 24 кейса (+8 новых: миграция кольца ×5,
    очистка очереди ×3); на коде до правки падают 8.

## 1.6.3 (2026-11-25, ВЫПУЩЕНА)

    ⚠️ Публичная нумерация (решение пользователя 25.11.2026): прошлый ПУБЛИЧНЫЙ
    релиз — 1.6.2 (тег 24.11.2026 13:11), этот — 1.6.3. В разделе ниже только
    то, что накопилось ПОСЛЕ тега 1.6.2: зоны на языке интерфейса, вшитая
    таблица зон, расы de/fr и немецкий троттл. Записи с внутренними метками
    1.6.2/1.6.3/1.6.4, лежащие ниже раздела «## 1.6.2 (2026-11-24,
    ВЫПУЩЕНА)», уже ушли в тот релиз и в публичный changelog не попадают.
    Публичное описание — RELEASE_NOTES.md (дельта против 1.6.2, только
    английский, без регрессий, починенных внутри цикла).

    1.6.3 (2026-11-24) — зона в окне всегда на языке интерфейса.
    В колонке ZONE и в подсказке выводился СЫРОЙ текст из записи, а записи
    копились сессиями на разных клиентах. На немецком клиенте это был смешанный
    набор языков (живой SV: в одном zoneId=1417 лежат «Нагорье Арати» ×447,
    «Arathihochland» ×5, «Arathi Highlands» ×1).
    uiMapID одинаков в любой локали, поэтому имя берётся по нему:
    C_Map.GetMapInfo(id).name клиент отдаёт уже на своём языке (проверено на
    deDE: 1417 → Arathihochland, 1429 → Wald von Elwynn, 1430 → Sumpfland).
      - добавлена ZoneDisplay(zoneId, zoneText) — имя по id, фолбэк на
        сохранённый текст, «?» если нет ничего;
      - применена в двух местах вывода: TacticalRows (колонка) и подсказка;
      - функция ГЛОБАЛЬНАЯ: главный чанк на 197 локалах из 200 в Lua 5.1;
      - фолбэк обязателен: zoneId есть у 82% записей (41 886 из 51 088 по
        живому SV), а запись из канала зоны не несёт вовсе.
    Замер эффекта на живом SV (карта id→имя снята самим клиентом): отображение
    меняется у 26 189 записей из 51 088 (51.3%) — это те, где сохранённый текст
    на другом языке, чем интерфейс.
    tests/test_zone_display.py: 6 тестов (немецкий клиент + русский текст, id
    приоритетнее текста, неизвестный id, отсутствие id, запись из канала,
    id строкой). В test_row_limit.py добавлена заглушка ZoneDisplay — тест
    вырезает блок строк и без неё падал. Набор: 61 файл, все зелёные.
    Попутный факт для следующего шага: PlayerZone() берёт GetZoneText(), то есть
    ПОДзону («Тихий Омут»), а PlayerZoneId() — зону (1420 = Tirisfal); отсюда
    расхождение текста и id в 2.3% записей. GetRealZoneText в клиенте есть
    (db.api = 1) — его и надо писать, чтобы текст и id описывали одно и то же.

    1.6.3 (2026-11-24) — расовый срез /who на немецком и французском клиенте.
    Аддон знал расы только по-русски и по-английски: RACE_BY_LOCALE имел две
    локали, поэтому на deDE расовый tier подставлял в запрос русское или
    английское имя. Сервер отвечает на такое пустым списком — покрытие падало
    ровно в плотных срезах, ради которых tier и делался, а игрок кликал лупу
    впустую (кликает по-прежнему он: с 70291 программный /who мёртв).
    К тому же db.learn — таблица НАКОПИТЕЛЬНАЯ, в ней лежат имена от всех
    прошлых сессий, и у локалей без гейта NameFitsLocale проходило ВСЁ:
    немецкий клиент ставил в очередь «Таурен» из русского SavedVariables.
    Что сделано:
      - RACE_BY_LOCALE.deDE / .frFR — канон рас из DB2 ChrRaces, поле Name_lang
        (выгрузка wago.tools). Контроль источника: русские значения той же
        выгрузки совпали с прежней таблицей символ в символ.
        de: Mensch, Zwerg, Nachtelf, Gnom, Orc, Untoter, Tauren, Troll
        fr: Humain, Nain, Elfe de la nuit, Gnome, Orc, Mort-vivant, Tauren, Troll
        ⚠️ Немецкий Orc — именно «Orc», не «Ork»: это строка клиента.
      - NameFitsLocale: ветка для deDE/frFR — пускает ASCII и умляуты/акуты
        (ä ö ü ß é è), отсекает кириллицу (D0/D1) и CJK (E3..ED) из чужого
        накопленного learn. Список ограничен ДОСТИЖИМЫМИ EU-локалями; прочие
        локали остаются в ветке «не судим», как было.
      - RACE_LOCALE: немецкие и французские написания → файл-ключ, включая
        ЖЕНСКИЕ формы (Zwergin, Nachtelfe, Untote; Humaine, Naine, Orque,
        Morte-vivante, Taurène, Trollesse) — UnitRace отдаёт расу с учётом пола
        юнита, и без них такие записи оседали бы в базе сырым текстом, ломая
        статистику рас на сайте. В расовые запросы женские формы не идут, там
        канон.
      - tests/test_race_locale.py: +4 теста (гейт de/fr, состав очереди deDE и
        frFR на реальном learn от 09.11.2026). Набор: 58 файлов, все зелёные.
    Уточнение ПО ЖИВОМУ SV (24.11.2026, первый замер на немецком клиенте).
    Первая версия фикса не работала: RACE_BY_LOCALE перебивался learn.whoName,
    а whoName — таблица НАКОПИТЕЛЬНАЯ. В живом SV на deDE она выглядела так:
        NightElf=Nachtelf, Dwarf=Zwerg, Human=Mensch, Gnome=Gnom  — немецкие
        Scourge=Нежить, Orc=Орк, Tauren=Таурен, Troll=Тролль       — русские
    и очередь рас уходила в ['Нежить','Орк','Таурен','Тролль'] — четыре
    заведомо пустых запроса (проверено прогоном настоящего RaceFilterNames на
    learn, вытащенном из SV). При этом алфавитного гейта НЕДОСТАТОЧНО:
    латинские локали неразличимы, и на enUS в очередь попадало немецкое
    «Mensch» (ASCII проходит гейт).
    Поэтому введена метка локали: при обучении из /who пишется
    `learn.whoNameLoc[raceFile] = GetLocale()`, и написание из whoName
    принимается только если оно выучено на ЭТОМ клиенте. У старых записей без
    метки приоритет отдаётся таблице локали (для кастомных рас — алфавиту).
    Логика применена в двух местах: RaceFilterNames и SCAN.RaceName (иначе они
    расходились бы в выборе написания).
    Заодно из того же SV добавлено немецкое написание кастомной расы:
    «Himmelsgeborener des Hohen Ordens» → Skyborne (сервер прислал его сам,
    raceStr; без него запись теряла расу, debug.raceUnresolved=5).
    Итог по живому learn: deDE → Orc/Tauren/Troll/Untoter, frFR →
    Mort-vivant/Orc/Tauren/Troll, ruRU и enUS — как раньше.
    tests/test_race_locale.py: +7 тестов (смешанный whoName, метка локали,
    английский клиент). Набор: 60 файлов, все зелёные.
    Троттл: НЕМЕЦКИЙ текст кулдауна добавлен по живому замеру (24.11.2026,
    второй SV с deDE клиента). В db.debug.msgLog дважды пришло
        «Wartet noch einen Moment, bis Ihr /wer erneut verwenden könnt.»
    а `whoSoft` остался 140 — гейт искал только «[Пп]одожд» и сообщение прошло
    мимо. В прошлом отчёте я предположил обратное («сервер отвечает по-русски,
    немецкие шаблоны не нужны») — это было НЕВЕРНО: русские строки в кольце
    остались от сессий на ruRU, кольцо хранит последние 10 и не чистится при
    смене локали. Сервер локализует сообщения по локали клиента.
    Добавлено условие `or msg:find("noch einen Moment")` (устойчивая часть;
    имя команды на deDE — «/wer», в других билдах может отличаться).
    Локалов не добавлял: главный чанк на 197 из 200.
    ⚠️ Текст другой локали НЕ выдумывать: добавлять только то, что реально
    пришло в msgLog, иначе гейт выглядит рабочим и молча не срабатывает.
    Жёсткий троттл («Интересная операция…») на немецком пока НЕ наблюдался —
    его шаблон неизвестен, ждём живого сообщения.
    tests/test_sysmsg_gate.py: +3 (русский и немецкий кулдаун, постороннее
    немецкое сообщение не считается паузой).

## 1.6.2 (2026-11-24, ВЫПУЩЕНА)

    Всё, что ниже до следующего заголовка, вошло в публичный релиз 1.6.2
    (тег v1.6.2, коммит d2f1494). Внутренние метки версий оставлены как есть —
    это история разработки; публичный changelog 1.6.2 — в CURSEFORGE.md и в
    теле GitHub-релиза.

    1.6.4 (2026-11-24) — схема записи v4: 16 слотов, память клиента −13 МБ.
    Ключевой замер (tests/bench_record_memory.py, 53 570 записей, медиана
    collectgarbage): array-часть таблицы в Lua 5.1 выделяется под степень
    двойки, поэтому 17–32 слота занимают ОДИНАКОВО:
      23 слота → 30.43 МБ, 21 слот → 30.43 МБ, 16 слотов → 17.35 МБ,
      33 слота → 56.58 МБ.
    То есть v3 (23→21) не дала НИ ОДНОГО мегабайта памяти — только файл −2.72 МБ.
    Отсюда пакет ровно до 16 слотов:
      - class + faction + source → одно число cfs (4 + 2 + 3 бита);
      - peerNew + peerForeign → одно число peerFlags (2 бита);
      - x, y УДАЛЕНЫ: это была позиция НАБЛЮДАТЕЛЯ, а не цели
        (PlayerXY() = GetPlayerMapPosition(mapID, "player")), и приёмники её
        не читали ни разу — в Player struct нет X/Y, в таблице players нет
        таких колонок. Мёртвый вес на 0.42 МБ.
    Итог: память клиента −13.08 МБ, файл ещё −2.44 МБ (вместе с 1.6.3 −5.2 МБ).
    Наружу поля отдаёт метатаблица: `p.class`, `p.faction`, `p.source`,
    `p.peerNew` читаются и пишутся как раньше, правок в остальном коде нет.
    Миграция v2/v3 → v4: 53 570 записей за 318 мс, разово при входе в игру.
    ⚠️ Код 0 в маске = «нет данных»: незнакомый класс сервера читается пустым,
    а не чужим. Коды совпадают с приёмниками (site/sv.go,
    scripts/parse_nearbyspy.py) — порядок менять нельзя, это записано в файлах.

    1.6.4 (2026-11-24) — вкладка NearbySpy в меню модификаций клиента.
    Раньше настройки жили только в собственном окне аддона (/nspy settings,
    плитка в hub) — игрок искал их там же, где у остальных аддонов, и не
    находил. Теперь есть вкладка Settings → AddOns → NearbySpy.
    Регистрация идёт по образцу живого клиента (исходник
    ForeverDungeonJournal/Systems/OptionsPanel.lua): сначала современная
    Settings-API (RegisterCanvasLayoutCategory + RegisterAddOnCategory), при её
    отсутствии — старая InterfaceOptions_AddCategory. Обе есть в этом клиенте
    (замер по Interface/AddOns: Settings.Register* — Auctionator, Mastercraft,
    TalkingHeadRu, CatQuest; InterfaceOptions_AddCategory — ForeverDungeonJournal,
    Details, BetterBlizzFrames), поэтому проверены все три пути: современный,
    старый и «нет ни одной». В последнем случае /nspy settings открывает
    собственное окно аддона — молчаливое «ничего не произошло» запрещено.
    Список опций вынесен в ОДНУ функцию NspSetRows: из неё строятся и окно, и
    панель, иначе «добавил галочку в окно, забыл в панель» расходится молча.
    Раскладка (NspLayRows) считает шаг по измеренной высоте текста, поэтому
    длинные ru/de/fr описания не накладываются. Панель получает СВОИ имена
    дропдаунов (суффикс Opt): два фрейма с одинаковым именем в WoW — ошибка
    «duplicate name», и панель не построилась бы, если окно уже открывали.
    Значения перечитываются из базы при каждом показе (OnShow): настройку можно
    поменять мимо панели (`/nspy peer off`), и галочка не должна врать.
    ⚠️ Старая API открывается ДВУМЯ вызовами InterfaceOptionsFrame_OpenToCategory:
    первый открывает окно, второй выбирает вкладку — с одним вызовом игрок
    попадает на список категорий.

    1.6.4 (2026-11-24) — запрос базы у пиров: `/nspy peer ask [имя] [минуты]`.
    Обмен был односторонним (N7 — встречи, G7 — экипировка и билд), спросить
    «что у тебя есть за последний час» было нечем. Добавлены ДВА тега:
      - запрос `Q1;минуты;nonce[;имя]` — 11 байт всем, 17 байт адресно;
      - ответ `A1;<nonce>;<обычный пакет>` → `A1;k3f;N7;f;realm;rec1,rec2` или
        `A1;k3f;G7;f;realm;name;time;flags;gear`.
    В запросе НЕТ ни игры, ни мира (замечание владельца 24.11.2026): канал сам
    определяет, кто слышит запрос, а мир каждой записи едет в самих ответах N7 —
    дублировать его в запросе значит тратить байты и заставлять приём сверять
    поле, которое ничего не решает. Заодно снят отказ «realm unknown»: он
    запрещал спросить в клиенте, который не отдал имя мира.
    ИМЯ АДРЕСАТА (тоже требование владельца): `/nspy peer ask Wolff Magy 180` —
    отвечает ТОЛЬКО названный игрок, остальные считают `askNotMe` и молчат.
    Так пиров можно обходить по очереди, не устраивая залп из всех клиентов
    канала, который держит ~10 сообщений в минуту. `/nspy peer ask list`
    печатает, кто вообще подавал голос в канале (имена из tally отправителей,
    она лежит в SavedVariables и переживает логаут).
    ⚠️ ДВОЙНЫЕ ИМЕНА (замер живого SV: 240 отправителей в канале, все имена из
    двух слов через ОДИН пробел — «Youtchi Zerling», «Grishnákh Soulrend»; ни
    дефисов, ни цифр). Сравнение идёт по склеенной форме `UnitName`+фамилия,
    дефис приравнен к пробелу (внутри клиента двойное имя хранится так), лишние
    пробелы схлопываются. Голое имя при наличии фамилии совпадением НЕ считается:
    иначе запрос «Wolff» приняли бы и «Wolff», и «Wolff Magy», и адресность
    теряла бы смысл ровно там, ради чего делалась.
    У ответа СВОЙ тег намеренно: он адресован одному запросившему, а обычные
    N7/G7 записывают ВСЕ клиенты канала — чужие базы наполнялись бы данными,
    которых никто не просил. Посторонний получатель пакет выбрасывает: клиент
    без поддержки A1 отбивает его на незнакомом протоколе, клиент с поддержкой
    применяет только при совпадении nonce с ОДНИМ ИЗ СВОИХ открытых запросов
    (иначе счётчик askStray). Внутри обёртки — готовый обычный пакет, поэтому
    весь разбор (валидация, нормализация расы, orphan-логика G7)
    переиспользуется, а не дублируется.
    Открытых запросов может быть несколько одновременно (NSP_CONST.ASK_OPEN_MAX
    = 8, TTL 180 с) — иначе обход по очереди ломался бы: второй запрос закрывал
    окно первого и его ответ отбрасывался как чужой.
    Ответ ограничен каналом, а не базой: ~10 сообщений в минуту, поэтому
    верхушка по свежести — 15 записей встречами (NSP_CONST.ASK_ROWS) плюс до 5
    снапшотов экипировки/билда (ASK_GEAR). Замер настоящей сборкой: 15 записей
    + 5 снапшотов = 8 сообщений по 77…180 байт, меньше минуты канала.
    Правила отбора: только СВОИ встречи в окне (`lastSeen` в пределах окна,
    `source ~= "peer"` — иначе канал становится релеем), сортировка от свежих,
    координаты НЕ отправляются (у /who-строк это точка наблюдателя), чужой
    снапшот не пересылается, а свой ждёт, пока уйдёт его запись о встрече
    (`afterKey`) — иначе получатель отбрасывает его в orphan.
    Защита канала: ответ отложен на случайные 0…45 с, не чаще одного ответа за
    180 с и одного ответа отправителю за 600 с, окно клампится 5…1440 минут.
    Ключ дедупа ответа привязан к nonce запроса — иначе правило «одна запись на
    игрока за сессию» не выпустило бы именно те записи, которые просили.
    ⚠️ Приём ответов применяет их как обычный peer-обмен, поэтому чужие записи
    по-прежнему не двигают наши lastSeen/count: время живёт в peerAt, источник
    остаётся "peer".
    Счётчики ask* выведены в `db.debug.peer` и в `/nspy peer ask status`.

    1.6.3 (2026-11-24) — схема записи v3: убраны два выводимых слота.
    Замер живого SV (55 768 записей, файл 20.9 МБ): `key` занимал 2.09 МБ
    (13.9%), `classLoc` — 0.86 МБ (5.7%). Оба были чистым дублированием:
      - classLoc: локализованное имя класса уже выводится из `class` через
        ClassLocFromFile — ClassDisplayName делает это при показе, а в файле
        лежало 24 значения на 9 классов (русский + английский);
      - key: совпадал с ключом таблицы в 100% живых записей (55 768 из 55 768),
        а пассивный инспект получает ключ аргументом (J.Request(unit, key) →
        pending.key) и поле записи не читает вовсе.
    Итог: файл −2.72 МБ, память клиента — НОЛЬ: array-часть таблицы выделяется
    под степень двойки, и 21 слот лежит в том же блоке на 32 ячейки, что и 23
    (замер на 53 570 записях: 23 → 30.43 МБ, 21 → 30.43 МБ, 16 → 17.35 МБ).
    Записи v2 (23 слота) и hash-схема читаются
    миграцией; признак старой схемы — заполненный слот 22 или 23, а не метка
    recSchema: без этого короткая v2-запись (без снимка экипировки) разложилась
    бы по v3 и поля поехали бы молча.
    ⚠️ Неизвестное имя поля при записи (`entry.classLoc = x`) теперь НЕ создаёт
    ключ в таблице: иначе SavedVariables записался бы словарём вместо массива.
    Счётчик NSP_REC.unknown показывает, что поле потеряли.

    1.6.2 (2026-11-24) — кольцо снимков расширено: MAX_GEAR 2000 → 6000.
    Причина: на сайте у 96% записей нет снимка экипировки, хотя встреч в файле
    ~55 тысяч. Снимок снимался и вытеснялся кольцом — снаружи это выглядело как
    «Снимка пока нет: аддон соберёт при следующей встрече» у игроков, которых
    встречали десятки раз. Цена: снимок ≈200 байт в файле, +0.8 МБ на 6000 при
    живом SV 23.4 МБ. Рост файла по-прежнему ограничен кольцом.

    1.6.0 (2026-11-20, ВЫПУЩЕНА) — peer: пакет G7 — экипировка и билды в канале
    (цель пользователя 20.11.2026 «передавать для игроков таланты и вещи»):
      - ЗАМЕР (849 живых снапшотов из SV): 13.9 слота в среднем (max 19),
        itemID до 287073, ilvl до 60, import-строка талантов 40 символов в
        среднем (max 53). gear текстом «1:20521,2:276740,…» — 115 символов.
      - FEATURE: отдельный тип пакета G7 (запись о встрече N7 не тронута):
        G7;game;realm;name;time;flags;gear[;talents]. gear — base64 над битовым
        потоком: 19 бит карты занятых слотов + 8 бит ilvl + 20 бит на itemID в
        порядке возрастания слота (номер слота не передаётся — он в карте).
        115 → 51 символ (×2.2), худший живой снапшот даёт пакет 151 байт при
        лимите 240, то есть всегда одно сообщение.
      - Таланты НЕ перекодируются: import-строка уже собрана из base64-алфавита
        (6 бит на символ), упаковка вернула бы те же биты.
      - ПОЛИТИКА: своя очередь (24 записи) и низкий приоритет — снапшот уходит
        только когда очередь встреч пуста, иначе вещи вытесняли бы встречи при
        серверном лимите ~10 сообщений в минуту. Дедуп по (ключ, at).
      - ПРИЁМ: пакет применяется только если он СВЕЖЕЕ сохранённого снапшота
        (чужой старый не затирает наш инспект); полученный снапшот помечается
        from=отправитель и обратно не уходит (релей); битый пакованный gear
        отвергается целиком (ресинхронизации нет); снапшот для неизвестного
        игрока не создаёт строку без класса/уровня — считается в gearOrphan.
      - Запись peer-снапшота идёт ТЕМ ЖЕ путём, что и собственный инспект
        (NSP_INSPECT.Store), иначе кольцо вытеснения его не видит и SV растёт.
      - Команды: /nspy peer gear (статус), /nspy peer gear on|off,
        /nspy peer seed N (догрузить N уже собранных). Флаг инвертированный
        (peerGearOff): старая SV без ключа = включено.
      - Сайт правок не требует: svEntryToGear → ingestGearSection →
        DecodeTalents уже читают этот формат из строки игрока.
      - Тесты: tests/test_peer_gear.py (29 кейсов: обратимость на худшем живом
        снапшоте и на каждом слоте, мусор, свежесть, релей, orphan, лимит 240).

    1.6.0 (2026-11-20, ВЫПУЩЕНА) — peer: протокол N7, плотность канала ×2.5
    (идея пользователя 20.11.2026 «таланты в base64 — ужать сообщение»):
      - ЗАМЕР ДО (живой SV, 34 581 peer-запись): мир текстом 22.4 Б в КАЖДОМ
        сообщении (уникальных миров в кластере 14), имя зоны кириллицей 19.5 Б
        в каждой записи, время unix 10 Б. Сообщение с одной записью — 90 Б,
        в 240-байтовый лимит влезало 2 записи.
      - FEATURE: мир — base36-код таблицы NSP_REALM_CODES (22 → 1 байт), время —
        base36-секунды (10 → 6), имя зоны — один раз на зону за сессию (и всегда,
        когда zoneId неизвестен). Таблица миров ТОЛЬКО дополняется в конец:
        индекс уезжает по сети.
      - ЗАМЕР ПОСЛЕ (тот же харнес, файл из git HEAD vs новый): 88 → 47 байт на
        запись, 2 → 5 записей в сообщении, то есть ×2.5 к пропускной способности
        канала при том же интервале отправки.
      - СОВМЕСТИМОСТЬ: приём держит N2…N7 (старый отправитель с полным именем
        мира и 10-значным временем понимается тем же кодом). Отправки N6 больше
        НЕТ намеренно: раскладка записи у N6 и N7 одна, и старый клиент прочитал
        бы код мира «a» как имя мира — испортил бы данные вместо того, чтобы
        пропустить пакет. Фолбэк для старых клиентов — N5 (/nspy peer proto).
      - Тесты: tests/test_peer_n7.py (22 кейса: обратимость кодов мира, base36,
        время из будущего, пачка, приём N6 с epoch, режим N5 с текстовым миром),
        test_peer_place.py обновлён под N7.
      - base64 в самом протоколе НЕ используется: он добавляет +33% к байтам и
        даёт выигрыш только вместе с битовой упаковкой (следующий шаг, N8).

    1.5.10 (2026-11-20) — fix: /nspy who больше не спрашивает несуществующие
    пары «класс × раса» (замечание пользователя 20.11.2026):
      - BUG (с 1.5.1): переполненный срез «класс × уровень» в level-first плане
        дробился по ВСЕМ расам фракции, а не по тем, что реально бывают у
        класса — в очередь уходили запросы вроде к-«Друид» р-«Орк», которых на
        сервере нет; каждый такой запрос жёг клик и троттлинг /who.
      - BUG (с 1.5.1): при делении среза по уровням и при сборке классов из
        широкого ответа терялся файл-ключ класса (`cls`), поэтому к моменту
        расового дробления фильтровать было нечем.
      - FIX: SCAN.RaceNames(db, cls) — один список рас для обеих воронок
        (speed-ступень 3 и level-first); cls = nil (план из старого SV) даёт
        прежнее поведение «все расы фракции».
      - Тесты: tests/test_speed_scan.py, класс LevelFirstRaceSplitTest (5 кейсов,
        на старом коде падают 4 из 5).

## Unreleased

    1.5.7 (2026-11-16) — личный журнал персонажа (запрос пользователя «добавим
    лог самого себя, чтобы собирать статистику»), 1.5.7 ещё НЕ выпущена:
      - FEATURE: db.journal — по персонажу время в игре, сессии, зоны с
        временем, уровень/опыт/апы, смерти, деньги, встреченные игроки и новые
        для базы. Отдельный файл NearbySpy_Journal.lua (главный чанк на 194 из
        200 локалов Lua 5.1 — новая логика туда не влезает), грузится третьим
        по TOC, снаружи виден как NSP_JOURNAL; P и L инжектятся из основного
        файла, поэтому чужих локалов журнал не видит и тестируется в чистом
        Lua 5.1.
      - Точки съёма: PLAYER_LOGIN (открыть/восстановить сессию), PLAYER_LOGOUT
        (закрыть + записать в SV), ZONE_CHANGED_NEW_AREA (зоны), PLAYER_LEVEL_UP,
        PLAYER_DEAD, тик раз в 60 с (накопление времени), UpsertPlayer (встреча —
        ТОЛЬКО своё наблюдение, peer-пакеты не считаются встречей).
      - ЧЕСТНОСТЬ ВРЕМЕНИ: игра считается по тикам, а не «логин → логаут».
        Сессия, оставшаяся открытой (клиент убили), закрывается при следующем
        входе по ПОСЛЕДНЕМУ ТИКУ и помечается tr=1 — иначе часы офлайна
        попадали бы в игровое время. /reload (логаут + логин через 5 с) не
        раздувает счётчики.
      - Зоны: вход считается визитом, тики — только время (сначала тик
        инкрементировал и визиты: час в зоне выглядел как 60 визитов).
      - Ограничители (файл SV не растёт без предела): кольцо 40 сессий, 30
        дней, 25 зон на персонажа, 8 зон в дне, 12 персонажей, 400 ключей
        встреч за сессию. Замер: предельное заполнение журнала = ~47 КБ данных
        (~100 КБ текста SV) при реальном файле 13.8 МБ.
      - Команда `/nspy me` (+ `/nspy journal`): 6 строк в чат/кольцо SV — время
        за сессию/сегодня/7 дней, встречи, топ-зон, уровень/опыт/смерти/деньги.
        Строки текущей сессии добавляются к накопленным, иначе чистая установка
        показывала бы 0 до первого выхода из игры.
      - Локализация: 8 ключей ME_* во все 6 локалей, паритет 129/129, HELP_TEXT
        дополнен позиционно (21 команда в каждой локали).
      - Скрипт вне аддона: scripts/parse_journal.py — отчёт по журналу из
        SavedVariables (текст или --json), парсер переиспользован из
        parse_nearbyspy.py. Проверено сквозным прогоном: настоящий код журнала
        в lupa → WoW-style SV → отчёт.
      - INTERNAL: tests/test_journal.py — 19 кейсов (сессии, /reload, зоны,
        аварийное закрытие, визиты vs тики, встречи и их кап, уровни/смерти/
        опыт/деньги, кольца и усечение, формат длительности/денег, локализация
        строк, двухсловные имена Camelot).

    1.5.6 (2026-11-16) — дельта против 1.5.5, залитого на CurseForge:
      - BUGFIX: попап «Интерфейсная операция недоступна из-за модификации»
        (= ADDON_ACTION_BLOCKED) появлялся на НАШЕЙ отправке в канал. Причина,
        подтверждённая игроком в игре: движение (PLAYER_STARTED/STOPPED_MOVING)
        не является hardware-событием, а клиент пускает SendChatMessage только из
        него. За сессию эти два события дали 2869+2869 попыток и НОЛЬ отправок —
        только отказы. Регистрация снята; клик по миру (WorldFrame OnMouseDown)
        остаётся. Попап гасится StaticPopup_Hide с повтором на следующем кадре,
        только для своих блокировок. Добавлен db.debug.gateWhy (в каком контексте
        блокировали) — по нему решается судьба каста/цели/loot-roll.
      - BUGFIX: PEER_TTL 120 -> 600 с. Пять записей «expired before send» в одну
        секунду: очередь после /who-скана не успевала разгрузиться за две минуты.
      - DIAG: DbgErr писал ошибку только если для источника ещё нет записи —
        старая err.chat (от сборки до 09.11) навсегда глушила последующие ошибки
        того же источника. Теперь errCount/errLast/errAt обновляются всегда,
        err[src] хранит первую, кольцо получает строку не чаще раза в минуту;
        `/nspy count` печатает error[src] xN.
      - INTERNAL: тесты на всё перечисленное (test_action_blocked.py,
        test_debug_err.py, два кейса TTL в test_peer_batch.py); харнес берёт
        PEER_TTL из прода, а не из своей копии.

    1.5.5 (2026-11-14) — канал сам говорит, когда он перегружен:
      - CHANGE (просьба пользователя): окно, открытое из главного меню, ЗАКРЫВАЕТ
        меню — hub больше не висит под ним (правка в HubCell: pcall(onClick) →
        hubWin:Hide(); падение обработчика не оставляет меню на экране).
      - INTERNAL: харнесы hub/minimap и settings-realm собирали окна в Lua 5.1, но
        не видели ГЛОБАЛЬНЫЙ хелпер NspKeyboardPropagate (он объявлен выше
        вырезаемого блока) — после введения защиты клавиатуры оба падали на
        «attempt to call global ... (a nil value)». Добавлены стабы.
      - INTERNAL: прогон тестов в моей сессии врал: в цикле `n=$((n+1))` стоял
        МЕЖДУ тестом и `$?`, поэтому код возврата затирался и любые падения
        читались как зелёные. Правильно — `out=$(...); code=$?` сразу. Реальное
        состояние на 9308e7d было 3 красных файла из 38.
      - BUGFIX (уточнение по живому наблюдению 16.11.2026: «ошибка появляется
        при нажатии движения»): PLAYER_STARTED_MOVING/PLAYER_STOPPED_MOVING
        сняты с отправки совсем. Клиент пускает SendChatMessage в канал только из
        hardware-события, а движение таковым не является — эти два события давали
        2869+2869 попыток и НОЛЬ отправок, только отказы гейта и попап. Клик по
        миру (WorldFrame OnMouseDown) — настоящее hardware-событие и остаётся;
        каст/цель/loot-roll тоже оставлены под замер db.debug.gateWhy.
      - BUGFIX (жалоба «ошибка интерфейса, вызванная модификацией» 16.11.2026):
        диалог «Interface action failed because of an AddOn» — это попап
        ADDON_ACTION_BLOCKED/FORBIDDEN, и всплывал он на НАШЕЙ отправке в канал
        (гейт клиента требует hardware-событие). Отказ мы и так считаем в
        blocked/peerGate, спрашивать игрока не о чем: теперь попап гасится
        (StaticPopup_Hide + повтор на следующем кадре, т.к. Blizzard может
        показать его после нашего обработчика). Чужие блокировки не трогаем — их
        диалог не наше дело.
      - DIAG: db.debug.gateWhy — в каком контексте нас заблокировали (world /
        PLAYER_STARTED_MOVING / UNIT_SPELLCAST_START / ...). Движение, каст и
        смена цели НЕ являются hardware-событиями; по gateWhy видно, какие
        триггеры отправки стоит убрать, а клик по миру — оставить.
      - DIAG (разбор «в логе была ошибка» 15.11.2026): DbgErr писал ошибку ТОЛЬКО
        если для источника ещё нет строки — одна старая запись навсегда прятала
        все последующие. err.chat держал «line 1471: bad argument #2 to
        'tonumber'» от сборки ДО 09.11 (в задеплоенном файле такой строки нет
        вовсе, а errAt у записи отсутствует), и любая новая ошибка того же
        источника не попадала никуда: ни счётчика, ни строки в кольце, ни метки.
        Теперь errCount/errLast/errAt обновляются ВСЕГДА, err[src] хранит первую
        за всё время, кольцо получает строку не чаще раза в минуту на источник.
        Плюс `/nspy count` печатает «error[src] xN: последняя строка» — проверка
        из чата, без чтения SV.
      - BUGFIX (по логам 15.11.2026, только TTL по просьбе пользователя): TTL
        записи в очереди канала 120 -> 600 с. Живой SV показал пять «expired
        before send» в одну секунду: записи встали в очередь в 23:08, а уехать
        смогли только в 23:10 — два батча по три записи при интервале 7 с за две
        минуты не проходят. Харнес тестов теперь берёт PEER_QUEUE_MAX/PEER_TTL
        ИЗ ПРОДА по regex, а не держит свою копию (иначе смена константы в проде
        не видна тестам); добавлены два теста на границу: 300 с — уезжает,
        700 с — сгорает и считается в dropped.
      - BUGFIX (просьба пользователя «bad race исправляй»): встреча больше НЕ
        теряется из-за расы или фракции. Раньше одна проверка `^[A-Za-z]+$`
        отбрасывала пакет целиком, причём под неё попадали настоящие значения:
        локализованное «Night Elf» (пробел) и кастомные расы кириллицей; на
        отправке стоял тот же гейт, поэтому такие записи вообще не уходили.
        Теперь раса/фракция нормализуются (известные имена → файл-ключ), а
        нераспознанное становится «?» вместо отказа; счётчики raceFixed и
        factionFixed видны в SV.
      - BUGFIX: 388 записей в живом SV держали ИМЯ ЗОНЫ в поле расы («Duskwood»,
        «Wetlands», «Ironforge»). Корень: отсутствие значения кодировалось 'z' —
        тем же кодом, что «значение текстом в хвосте», — но текста не клали, и
        приёмник забирал следующим текстом хвоста имя зоны. Введён отдельный код
        'q' для «значения нет» (старые приёмники безопасны: неизвестный код → «?»,
        хвост не сдвигается). Одноразовая миграция чистит уже накопленное:
        результат в db.debug.raceJunkCleared/raceCanonicalised, прогон на живом
        файле дал 388 очищенных и 9 настоящих рас без изменений.
      - CHANGE (просьба пользователя): мир показывается и фильтруется БАКЕТОМ
        «регион + правила» — «EU PvE», «EU PvP», «EU RP PvP» — вместо полного
        имени. В базе 12 реалмов, различавшихся только шардом и номером
        (EU4 Realm 6 PvP, EU5 Realm 2 PvP, …), и селектор размножал это
        различие. Новая RealmBucket() (глобальная, идемпотентная): метка под
        именем = бакет для ВСЕХ строк (раньше своя давала «PvE», чужая —
        «EU4 Realm 6 PvP»), список селектора = уникальные бакеты, сравнение в
        TacticalVisible/TacticalStats — по бакетам с ОБЕИХ сторон, поэтому
        старое значение в памяти после правки не обнуляет список. Данные НЕ
        тронуты: p.realm по-прежнему полное имя (экспорт на сайт, ключи дедупа).
      - DIAG (разбор живого SV 15.11.2026): три блокировки гейта стояли вплотную
        к строкам «Peer sent», то есть заблокированная отправка выглядела как
        успешная. Прибор NspNoteSendRet пишет в db.debug.sendRet тип и значение
        возврата канала (часть клиентов на успехе не возвращает ничего) и считает
        db.debug.peerGate — отправки, совпавшие с отказом гейта в ту же секунду.
        Видно в `/nspy peer` («Peer send probe»). Поведение НЕ менялось: сначала
        замер, чтобы не гадать, теряются ли пакеты.
      - DIAG: db.debug.blocked рос на блокировке ЛЮБОГО аддона и без метки
        времени — «UNKNOWN()=147» не отвечал ни на «сколько раз блокировали нас»,
        ни на «когда». Теперь NspNoteBlock: свои блокировки в blocked/blockedAt/
        blockedEvent, чужие — в blockedOther с именем аддона. Сводка в
        `/nspy count`.
      - DIAG: SetPropagateKeyboardInput в бою клиент запрещает (в SV была
        блокировка NearbySpyHubWindow) — вызов всё равно ничего не делал, но сеял
        ложную тревогу. Теперь NspKeyboardPropagate пропускает его под
        InCombatLockdown и считает в db.debug.kbLockdown (Esc закрывает окно
        по-прежнему: Hide не блокируется).
      - CHANGE (просьба пользователя): в окне игроков осталась ОДНА вкладка
        обмена — «Обмен новые» (peerNew, текущая сессия). Вкладка «Обмен» (всё,
        что канал принёс когда-либо, peerAt) убрана вместе с веткой фильтра,
        счётчиком st.peerN и подписью кнопки; «Обмен новые» сдвинута на 3-ю
        позицию (ряд из четырёх). Сортировка по времени прихода пакета и
        колонка CONTACT переведены на peern. Команда `/nspy peer list` осталась
        — просили убрать вкладку, не вывод команды.
      - BUGFIX: 1.5.4 включила «быстрый» интервал 4 сек при длинной очереди, и
        сервер на него отвечал THROTTLED, а сообщения дропал: в живом прогоне
        отказ на 5 из 18 отправок и 39 потерянных записей. Теперь интервал
        задаёт сигнал сервера: THROTTLED в CHAT_MSG_CHANNEL_NOTICE → 15 сек,
        через 90 сек без отказов возврат к обычному; «быстрый» интервал 4 → 7
        сек (сколько канал реально держит).
      - BUGFIX: счётчик отказов не попадал в SavedVariables — PeerSync его не
        выгружал, хотя коммит обещал диагностику в SV. Живой SV подтвердил:
        ни `throttled`, ни строк «Peer throttled» в файле не было, отличить
        «сервер отказывал» от «нечего было отправлять» было нельзя. Теперь
        throttled/throttleUntil пишутся в db.debug.peer и печатаются в
        /nspy peer (transport + last session).
      - INTERNAL: тест-харнес hub/minimap искал таблицу локалей в NearbySpy.lua
        (с 09.11 она в NearbySpy_Locale.lua) и подставлял ключи вместо строк,
        плюс версия была захардкожена «1.3.0» — тест был красным с 1.4.0.
        Локаль берётся из LOCALE в файле локалей (скоуп по таблице), версия —
        из TOC.
      - INTERNAL: check-locale-parity.py в скилле научен новой раскладке:
        аргумент 1 = файл с NSP_LOCALE, остальные = файлы с L("KEY").

    1.5.4 (2026-11-10) — bigger window; batches and updates in the peer channel; zone id with the name:

      - FEATURE: окно игроков 700x668 -> 880x800 (+4 строки, колонка зоны
        перестала обрезаться). Пять табов фильтров влезли в одну строку во всех
        шести языках: подписи переносились внутри кнопок, место забирал счётчик.
        Гистограмма уровней шире (шаг 8 -> столбцы крупнее), панель топ-3 классов
        уже.
      - FEATURE: пачками по несколько записей в одно сообщение канала. Раньше
        уходила одна запись за 10 секунд, и /who-скан переполнял очередь, а
        остальное истекало неотправленным.
      - FEATURE: изменения УЖЕ ЗНАКОМЫХ игроков (уровень, зона) тоже уходят в
        канал. Раньше уходило только создание записи, и у всех остальных уровень
        оставался старым навсегда.
      - FEATURE: очередь разгружается на обычной игре (движение, каст, смена
        цели), а не только по клику в 3D-мир.
      - FEATURE: сверка пойманных торговцев с базой MasterCraft: торговец, о
        котором модуль не знает, даёт нотис с зоной (в живой базе 7 из 10
        торговцев отсутствуют в базе MasterCraft — сервер кастомный).
      - FEATURE: зона едет id'ом (основной ключ) вместе с именем (расширение в
        хвосте). Получатель резолвит id своим клиентом — имя выходит на его
        языке; если id не резолвится, остаётся присланный текст.
      - FEATURE: команда /nspy zones — что клиент знает о зонах, без /who.
      - BUGFIX: /who-записи уходили в Peer только для новых игроков.
      - BUGFIX: peer-запись больше не считается нашей встречей (lastSeen = время
        получения, count +1); сайт получал встречу, которой не было — 522 строки
        в живом файле.
      - BUGFIX: канал обмена разделён по фракции: сервер не пускает в канал
        чужой фракции, и аддон молча считал себя присоединённым.
      - BUGFIX: вкладка Peer new показывала записи за всё время, а не за сессию.
      - BUGFIX: статус-строка читалась как калька ("Кто кормит", КАПС).
      - BUGFIX: разделитель пачки — не '|': сервер отклоняет такое сообщение
        целиком ("Invalid escape code in chat message"), пакеты не уходили.
      - BUGFIX: разделитель записей и разделитель полей хвоста разведены (',' и
        '~') — иначе запись с хвостом склеивалась со следующей.
      - INTERNAL: аддон разделён на NearbySpy_Locale.lua (строки UI на шести
        языках + общие константы) и NearbySpy.lua (логика): главный чанк стоял в
        ОДНОМ top-level local до предела Lua 5.1 в 200 — следующая правка
        сломала бы загрузку аддона целиком.

    1.5.3 (2026-11-10) — class/level sampling; a peer packet stops posing as our meeting:
      - FEATURE: the player window has two selectors next to the realm one — class
        and level. The class selector walks the classes present in the database
        (most frequent first); records with no class are reachable as their own
        entry (238 in a live save). The level selector walks bands of ten; a
        click on a histogram column selects that exact level, a second click
        clears it; a click on a row in the CLASSES panel filters by that class and
        highlights it. All filters combine (AND).
      - FEATURE: peer records keep the sender character (peerFrom), and
        /nspy peer new (only what the channel taught us) is split from
        /nspy peer list (everything delivered, updates included). The "New"
        filter now shows only our own finds.
      - FEATURE: /nspy peer send drains the pending queue on demand — the queue
        normally drains only on a click in the 3D world, and packets can sit
        there indefinitely when that gate does not fire.
      - BUGFIX: a peer record was treated as our own meeting (lastSeen = receive
        time, count +1), so a player somebody else met read as "seen just now"
        and inflated the encounter counter. Now the packet is passed with
        observe = false: count 0, lastSeen empty, the packet time kept in peerAt.
        A local sighting also replaces source="peer" now instead of the source
        staying "peer" forever.
      - BUGFIX: the peer channel is per faction — the server refuses to let a
        character join a channel created by the other faction, and the addon
        reported the channel as joined while it was dead (the return value of
        JoinChannelByName was discarded). Channels are now nearbyspy (base),
        nearbyspya (Alliance), nearbyspyh (Horde); the join result is stored in
        db.debug.peerJoin and shown by /nspy peer; inbound messages are accepted
        from any single-character suffix, and stale legacy channel memberships
        are left on sight.
      - INTERNAL: the addon is split into NearbySpy_Locale.lua (UI strings in six
        languages plus the shared constants table NSP_CONST) and NearbySpy.lua
        (logic), because the main chunk was ONE top-level local short of the Lua
        5.1 limit of 200 — the next such edit would have broken the whole addon
        at compile time. Free locals went from 1 to 14.

    1.5.2 (dev, 2026-11-09) — peer stops sharing the observer's position; settings rows fit their text:
      - BUGFIX: coordinates went into the peer packet for ANY record, including
        /who entries. A /who reply carries the player's zone but no position, so
        its x/y is where WE stood: the packet told the receiver "this stranger is
        at these coordinates", placing them on the observer's own map spot. On the
        live database 10 428 of 12 173 records are /who, so this was the default
        behaviour, not an edge case. Chat entries and any record whose position
        fell back to the observer were equally wrong.
      - Record() now remembers whether the position came from the UNIT itself
        (coordsFromUnit), and only such a position is shared. Everything else
        sends "-" for x/y in the 11th and 12th fields, while the zone (id + name)
        still travels — the zone is the player's own, taken from /who or from the
        map, and it is correct.
      - The zone id for /who rows was already only set when the zone matched ours,
        so a foreign-zone entry sends zoneId 0 and the name; unchanged.
      - Local data is untouched: the player's database still stores the observer
        point for /who rows (the site uses it as the observer's position).
      - BUGFIX: settings rows were placed at hard-coded offsets with a 52px step,
        but a description wraps by its own length: the new "Accept other realms"
        text is 136 chars in French and 112 in Russian, which needs ~65px and ran
        into the row below. Rows are now stacked by the MEASURED height of the
        label and description (FontString:GetStringHeight, with a conservative
        fallback when the widget cannot measure itself), and the window grows to
        fit its content instead of clipping the last selector.
      - the descriptions were shortened in all six locales: 178-200 chars was
        more text than a 290px column should carry in a settings list.
      - BUGFIX (the real reason "smaller font" was impossible): ApplyFont ignored
        its size argument and applied GameFontNormal to every label, so the whole
        window rendered at one size and the "8pt realm tag against a 12pt name" was
        a fiction. Sizes are now honoured through Blizzard FONT OBJECTS — <=7 gets
        GameFontNormalSmall, >=14 GameFontNormalLarge, everything else
        GameFontNormal — never through SetFont(path, size), which renders nothing
        for the first 10-20s after a cold login on this client. A missing variant
        degrades to the normal object, and the chosen object per size is recorded
        once in db.debug.fonts so it can be verified from SavedVariables.
      - the realm tag under the player name is now 7pt (was 8) and the name moved
        5px up to keep the pair centred in the 30px row.
      - BUGFIX: peer rows showed the class FILE KEY ("DRUID") in the PROFILE
        column while locally recorded rows showed the localized name ("Друид") —
        same column, two spellings. A peer packet carries only the key, and the
        display fell back to it. The key is now translated at display time
        (ClassLocFromFile, male table first, then female), so records already in
        SavedVariables are fixed too, and at intake so new peer records store
        classLoc like a local observation does.
      - provenance for channel data: every record received from the peer channel
        now stores the character whose addon sent it (peerFrom in SavedVariables,
        peer_from on the site), plus a per-sender tally in db.debug.peerSenders.
        Received records are never re-sent, so the sender IS the discoverer — this
        is the only way to answer "whose data is this row" later, and to remove a
        whole contributor's data without guessing by timestamp. The admin players
        page can filter by sender and purge every record of one sender.
      - 5th filter tab "Peer new": the channel rows that were NEW to us. The Peer
        tab keeps everything the channel delivered (updates included), New stays
        our own finds, and the new tab is the intersection people ask about: players
        I learned from others and had never seen myself. The counter on the button
        uses the existing peerNewN figure. `/nspy peer new` now prints the same
        subset, `/nspy peer list` keeps the full list — the two commands were
        identical before, which read as a bug next to the two tabs.
      - the New filter shows only OUR OWN finds. A peer record gets firstSeen at
        the moment the packet arrives, so it satisfied the time check and filled
        "New" with players somebody else met — 215 of them in the live save. The
        counter next to the button follows the same rule. Channel rows keep their
        own Peer filter.
      - DECISION (user, 09.11.2026): names taken from the game — class and zone —
        stay in the CLIENT's language. Switching the interface language changes the
        addon's own labels, not game data: with a Russian client the class reads
        "Маг" even when the interface is English. A translation table for classes
        was written and then removed for this reason; an earlier build briefly
        translated them.
      - peer packets carry only the class FILE KEY ("DRUID"), so the key is turned
        into the CLIENT's localized string — otherwise a channel row showed
        "DRUID" next to "Друид" for a locally recorded one. This is not an addon
        translation, it is the client's own name for the key.
      - the realm badge under the player name now appears on EVERY row, not only
        on rows from another realm: one list must not mix labelled and unlabelled
        entries. Our own realm shrinks to its ruleset ("PvE" / "PvP") — repeating
        "CAMWOW EU5 Realm 1 PvE" under thousands of rows is noise — while a foreign
        realm keeps the part that identifies it ("EU4 Realm 6 PvP").
      - realm filter in the player window: a cycler button under the toolbar walks
        "all realms -> our realm -> each other realm -> all". The list is rebuilt
        from the database on every click, so a newly arrived realm appears without
        /reload, and our own realm is always first. Both the list and the counters
        obey the selection — a "Peer 12" badge over three visible rows would be a
        lie. A second row was used instead of another toolbar tile: the four
        filters plus the counter already fill the 668px strip.
      - the realm of a foreign peer row is now a separate line UNDER the player
        name, rendered in a smaller font (8pt against the name's 12pt), instead of
        a colour code appended to the name. One FontString cannot carry two sizes,
        and appending the tag took width from the 142px name column and pushed the
        name itself out. The tag keeps its own 142px width and is hidden for rows
        from our own realm, so a recycled list row never shows a stale realm.
      - the SavedVariables root now carries `db.realm` (the realm of the last
        character played). Player records already carry their own realm, but the
        world directory (vendor prices, fishing) had only the players fallback —
        and on an account-level file the world tag has to be explicit.
      - BUGFIX: unchecking that checkbox printed "ОШИБКА списка: ...
        attempt to index field 'total' (a nil value)" and left the list stale.
        The handler tested `win` — the SETTINGS window, which is by definition
        shown — and then repainted a player window that may never have been
        built: its widgets (tactical.total and friends) exist only after
        BuildWindow(). The repaint now asks _G.NearbySpyWindow, and
        TacticalUpdate itself returns early while its widgets are missing, so any
        caller running before the window was opened is harmless. A real failure
        inside the update still reaches chat.

    1.5.1 (dev, 2026-11-09) — peer channel observability:
      - the peer path had no logging at all: /nspy debug turned on chat output for
        /who scanning and errors only, while queueing, sending and receiving were
        silent, and peerStats lived in memory, so a logout erased every trace of
        channel activity. The channel could carry traffic for hours and leave no
        evidence in SavedVariables.
      - every peer event is now logged through D(), i.e. into chat only in debug
        mode and always into the SV ring: queued (name, class, level, game,
        queue depth), sent, expired before send, queue-full drop, send error,
        "channel not joined" (once a minute, not on every mouse click).
      - inbound: accepted records are logged as `new` or `merged`. A valid packet
        that only refreshed a known player is the real proof the channel is
        alive — such rows keep their original source, so source="peer" never
        appears for them and the previous build could not tell the two apart.
      - rejections are logged once per session with the reason: protocol, game
        mismatch, realm mismatch (both spellings printed), field count, bad
        name/class/level/race/faction, rate limit. A realm-name mismatch was the
        one failure mode that silently discarded every packet from other users.
      - peer counters are snapshotted into db.debug.peer on every event and
        survive logout; `/nspy peer` prints the current session plus the previous
        one (sent/received/merged/seen/valid/rejected/channel/lastSender).
      - CHAT_MSG_CHANNEL_NOTICE is logged (raw args, one line per notice): join
        and leave notices name the addon users actually sitting in
        nearbyspydata, which is the only reliable answer to "is anyone there".
      - no protocol change, no change to the send cadence or payload; all
        inbound chat text is escaped (control chars and pipes) before it reaches
        chat or the ring.
      - peer state that was three separate locals (peerIncoming, lastPeerSend,
        per-session reject set) is folded into peerStats: the main chunk had
        reached the Lua 5.1 ceiling of 200 locals and the new helpers pushed the
        file into a compile error ("main function has more than 200 local
        variables") that only a real 5.1 load reveals.
      - NEW: the player window gets a Peer filter (4th tile next to All/Fresh/
        New) and /nspy peer new prints the list. Both read peerAt/peerNew, which
        UpsertPlayer stores on the row itself, so the list survives a relog and
        answers "what did the channel actually deliver" instead of "what is in
        memory right now". peerNew marks rows first learned from a peer; a peer
        refresh of an already-known player sets peerAt only and keeps the
        original provenance. In the Peer list the CONTACT column shows the
        packet arrival time (peerAt), because lastSeen belongs to our own
        sighting and would be misleading there.
      - NEW setting "Accept other realms" (db.peerAllRealms, on by default), next
        to Peer sharing in the settings window. On: foreign-realm packets are
        accepted and the row carries the realm (short dim tag by the name, full
        realm in the tooltip). Off: such packets are rejected before they touch
        the database, ordinary rows keep flowing, and foreign rows accepted
        earlier are hidden from every filter and from the Peer counter. Nothing
        is deleted — turning the flag back on brings them back. The export obeys
        the same flag: parse_nearbyspy.py drops peer_foreign rows while
        db.peerAllRealms is false, so the site never receives data the owner
        decided not to collect.
      - BUGFIX: our own packet comes back through the channel as a normal chat
        message, and it was counted as a received peer record — the live save
        showed merged=1 right after the first send, with the "peer" being the
        player we had just reported ourselves. Self-echoes are now recognised by
        the speaker's name and never touch the database or the counters; they get
        their own `selfEcho` counter so the echo is visible instead of confusing.
      - prime time is a per-realm number and is now labelled as such: two realms
        of one cluster peak at different hours, so the heat title carries its
        scope ("PRIME TIME — CAMWOW EU5 Realm 1 PvE" or "— All realms"). When the
        data module has no slice for the player's realm (an older NearbySpy_Data,
        format 1, or a realm added after the weekly datapack) the aggregate is
        still drawn — better than an empty panel — but the line under the
        snapshot names the realm that has no slice, instead of quietly mixing
        realms behind a title that reads like this realm.
      - NEW protocol N3: the packet now carries the place — zone id (a number,
        language-independent), localized zone name, and map coordinates x/y
        (12 fields instead of 8). N2 stays accepted in both directions, so an
        un-updated client keeps working. A place is stored only when it does not
        contradict our own sighting: a peer fills an empty zone/position of a
        known row but never overwrites one we observed ourselves.
      - packet size: the client caps a chat message at 255 bytes, and #s in Lua
        counts bytes (a Cyrillic zone name costs two per character). The payload
        is built against a 240-byte budget and degrades in a fixed order — zone
        name first, then coordinates — instead of being dropped whole.
      - BUGFIX found by the new test: `observed` is true for peer packets as well
        (it means "not a profile-only row"), so a peer packet overwrote the zone
        and coordinates we had seen ourselves. Place writes in the observation
        branch are now restricted to non-peer sources.
      - BUGFIX: the gate read `not db.peerAllRealms`, so a SavedVariables file
        without that key (every file written by an older build — the live one
        showed no key at all) meant "off" and would silently drop every foreign
        packet after an upgrade. Only an explicit false disables the setting now.
      - the realm of a foreign peer row is shown as a short dim tag next to the
        NAME (PeerRealmTag drops only the shared cluster prefix, so
        "CAMWOW EU4 Realm 6 PvP" becomes "EU4 Realm 6 PvP"), full realm in the
        tooltip. The ZONE column keeps showing zone and nothing else: peer
        packets carry no position or zone at all, so such a row honestly shows
        "?" there.
      - the channel turned out to be cluster-wide, not realm-local: on 09.11.2026
        a packet arrived from CAMWOW EU4 Realm 6 PvP while we sit on CAMWOW EU5
        Realm 1 PvE. Foreign-realm packets are now ACCEPTED instead of rejected
        and the row is marked (peerRealm = the reporting realm, peerForeign when
        it is not ours, counter peerStats.foreign). Records keep their own realm
        in the key, so two realms never overwrite each other, and a received
        record is still never re-queued, so nothing is relayed further.
      - BUGFIX: PeerSync fed GetChannelName() straight into tonumber(), and that
        API returns TWO values (id, display name) — the name landed in the BASE
        argument, so every peer event died with "bad argument #2 to 'tonumber'"
        inside the chat handler's pcall and no counters were ever saved. The
        first packet the channel delivered (09.11.2026 12:45) hit exactly this.
        The id now goes through a local, which keeps one value.
      - debug.err entries are stamped in debug.errAt: the map persists in
        SavedVariables, so an old failure used to read exactly like a fresh one.

    1.5.0 (dev, 2026-11-08) — world data collection (vendors + fishing):
      - vendors: on MERCHANT_SHOW the merchant window is snapshotted into
        db.world.vendors — npc GUID and name, zone, and EVERY item with its
        name, numeric item class/subclass, quality, max stack and price in
        copper. Recipes are not filtered here: the site shows them by
        classID 9, and filtering in the addon would lose the rest of the
        vendor's stock. Key is the creature GUID, so the same vendor found in
        two zones stays one record; a repeat visit updates counters instead of
        duplicating rows.
      - coordinates: a vendor row keeps its own point on the zone map — the
        position of the NPC itself (C_Map.GetPlayerMapPosition accepts any
        unit), falling back to the player's position, which stands at the
        counter. A fishing row keeps the point of the LAST catch in that zone
        (rows are aggregated per zone+item, so one fresh point instead of a
        growing list of every catch). Values are 0..1 like the player
        coordinates. A 0/0 reply is treated as "no data": the field stays
        empty rather than placing the marker in the map corner.
      - item names for items the client has not cached are NOT taken from the
        tooltip placeholder ("Retrieving item information"): a known item always
        renders a multi-line tooltip, so an empty second line means the name is
        genuinely unknown — it stays empty and is filled on a later visit
        instead of writing the placeholder into the database.
      - race slices in /nspy who use exactly ONE name per race, and only in the
        client's own language. Two sources of duplicates were killing half the
        race queries: UnitRace returns the race name with the unit's GENDER, so
        db.learn held "Орчиха"/"Гномка"/"Дворфийка" next to "Орк"/"Гном", and
        the cumulative table also kept the other client locale ("Orc",
        "Tauren"). The saved scan queue in SavedVariables showed it plainly:
        race="Orc" + race="Орк", race="Tauren" + race="Таурен" for one level —
        five queries where three were needed. Standard races now take the
        canonical name only; custom races take the spelling the server itself
        returned in raceStr (learn.whoName), because that is the form it accepts.
      - races can be cross-faction: the faction is now learned as a SET, not as
        one value per race. Skyborne was remembered as Alliance after the first
        sighting, so a Horde scan never asked р-"Небеснорожденный" and lost a
        whole race of coverage; and because /who entries derived the faction
        FROM the race, a Horde Skyborne was stored on the site as Alliance.
        Known classic races keep the deterministic reference table, custom races
        use the learned set, and a race seen in both factions is scanned by both.
      - units whose name the client does not expose are skipped: UnitName
        returns the localized placeholder ("Неизвестно"/"Unknown"), which used
        to land in the database as a player named "Unknown".
      - new scan mode `/nspy who speed`: a three-tier funnel instead of a full
        census, descending from the top. Tier 1 is level bands of 10 (51-60,
        41-50, … 1-10). When a band hits the server's 50-row cap it expands into
        its 9 classes, and each class slice keeps ITS OWN band (class × 51-60,
        not class × 1-60). A capped class slice then expands into races of that
        same class and band. That is the depth limit — the slice is accepted as
        is. Class and race lists are sorted so a resumed queue after /reload is
        identical between runs, and tier/kind are persisted with the queue.
        Tier 3 also respects real class×race combinations: a race gets a slice
        only if that class has actually been seen with it (druid exists for far
        fewer races than warrior). The table is learned from observed players
        rather than hardcoded, because this server is not classic — Dwarf shaman
        and paladin, Undead paladin, Skyborne druid all exist here. A race with
        too few observations is never filtered out, otherwise the scan would
        never ask for a pair it has not seen and could never learn it.
        The canonical spelling of a custom race now prefers the male form
        ("Небеснорожденный", not "Небеснорожденная"), matching raceStr in /who
        replies; the check looks for the feminine ending at a word boundary, so
        a leading adjective like "Небеснорожденная из Высшего ордена" is caught.
      - /who entries whose race cannot be resolved no longer lose their faction:
        /who only ever returns the player's own faction, so faction falls back to
        PlayerFaction(). Such entries are now counted in debug.raceUnresolved /
        debug.raceEmpty, and the first one without a race is dumped in full to
        debug.whoSampleNoRace — without that dump the missing race names are
        invisible and every one of those players also lost its faction.
        SCAN.SPEED_MAX caps the number of expansion slices: without it a dense
        server could turn the "surface layer" into more queries than the full
        ~110-query census.
      - hub window fits Cyrillic labels: cells grew from 96x78 to 110x96 (window
        228x252 -> 260x274) and every label, description and the status line now
        carry an explicit SetWidth. Without a width a FontString does not wrap —
        it has no clipping either — so longer Russian text (and German) simply
        ran outside the cell and over its neighbour.
      - minimap button ring sits exactly on the icon: MiniMap-TrackingBorder is
        NOT a symmetric texture — the visible ring is drawn offset toward the
        texture's top-left corner, so anchoring it CENTER put the TEXTURE's
        centre on the button centre and the ring drifted right-down. Now it
        follows the LibDBIcon geometry (ring 53x53 at TOPLEFT, background 20x20
        at (7,-5), icon 17x17 at (7,-6)), which is what Blizzard's own offset of
        11,-12 for a CENTER anchor implies.
      - minimap button icon grew from 17x17 to 24x24 (background 20x20 -> 26x26);
        all three elements are centred by formula on the ring's visible centre
        (15.5, -14.5), so the size can change without the ring drifting again.
        24 is the practical ceiling — the ring's inner opening is about 25px.
      - minimap icon is semi-transparent (alpha 0.85) so it reads as if it sits
        under the ring's glass. Button layout now matches Mastercraft and
        LibDBIcon exactly: 31x31 frame at level 8, background and icon on CENTER
        anchors, ring 53x53 on TOPLEFT with no offset. That works because the
        drawn ring is NOT centred in its texture — Blizzard's own CENTER offset
        of 11,-12 puts it at (15.5, 14.5) from the texture corner, which equals
        the centre of a 31px button. An earlier attempt computed that offset as
        10px, which put the ring 6px off the icon ("ring is offset").
      - the icon sits 1px right of centre inside the ring: the drawn rim is not
        uniform in thickness, so the mathematical centre reads as "icon is too
        far left". The value is inlined at the SetPoint call — no separate
        constant or setting, one pixel does not need a knob. The dark background
        stays exactly centred.
      - the minimap icon is now 27x27 and CIRCULAR: the source art is a fully
        opaque 64x64 square (no alpha, no padding), so enlarging it showed the
        picture's own light edges as a frame on the sides and pushed its corners
        past the ring. A round mask (Interface\CharacterFrame\
        TempPortraitAlphaMask via Texture:SetMask, used ~80 times in FrameXML)
        cuts the corners; the dark background gets the same mask and size so no
        square corners peek out from underneath. 30 filled the ring's opening
        completely, so the icon now leaves a small gap to the rim. Where SetMask
        is unavailable the icon falls back to 24x24 and the background to 23x23,
        which stay inside the ring.
      - fishing: on LOOT_OPENED the catch is recorded only when IsFishingLoot()
        is true (corpse loot never reaches the database) as zone+item rows with
        a per-zone catch counter, so "what fish bites where" is measurable.
      - /nspy world prints vendor/item/fishing counts.
      - SavedVariables caps: 300 vendors, 200 items per vendor, 4000 items
        total, 3000 fishing rows; dropped entries are counted in debug.
      - API facts measured on the live 1.60.1 client (not assumed): GetItemInfo,
        GetMerchantItemInfo and GetLootSlot DO NOT EXIST; item data comes from
        C_Item.GetItemInfoInstant / GetItemNameByID / GetItemInfo, itemID from
        GetMerchantItemID. GetMerchantItemLink returns nil until the row is
        drawn by a tooltip, so links are not used. Price: the merchant
        MoneyFrame first, then C_MerchantFrame.GetItemInfo; when neither
        answers the price is left empty instead of guessed.
      - the whole world-data block is guarded: every client call goes through
        pcall, a missing C_* namespace degrades to an id-only record.

    1.5.0 — step 0 (API probe):
      - new /nspy probe: writes into SavedVariables which client functions
        actually exist (GetMerchantNumItems, GetMerchantItemLink,
        GetMerchantItemID, GetItemInfo, GetLootSlotInfo/Link, IsFishingLoot,
        UnitGUID/UnitName("npc"), ...) together with the client build, locale,
        realm and zone. FrameXML is not shipped with the client (only
        Interface/AddOns), so the API had to be measured in game instead of
        assumed from another era's documentation.
      - with the probe on, MERCHANT_SHOW and LOOT_OPENED are sampled: the first
        vendor/loot windows (4 each, 8 items each) are recorded with every
        return value IN ORDER (v1..vn). Signature order differs between builds,
        so the probe stores raw returns and the field meaning is decided from
        the data, not from a guess.
      - itemID is taken from the item link (|Hitem:NNNN:...), because
        GetMerchantItemID may be missing in this client; a client error inside
        a probed call is stored as numItemsErr/err instead of raising.
      - /nspy probe off stops sampling but keeps what was recorded.
      - no player-data code touched; probe handlers return immediately while
        the probe is off.

    1.4.1 (dev, 2026-11-05):
      - an unfinished /who scan now survives /reload and a relog: the remaining
        queue is mirrored into SavedVariables on every step, so the next
        /nspy who continues where the previous one stopped instead of starting
        from the top level again. A plan older than 12 hours, or of a different
        kind (who vs whoclass), is discarded; /nspy who new forgets the saved
        plan and starts fresh. Progress counters carry over too.
      - the settings window has a checkbox for the minimap icon, so hiding it
        no longer needs a slash command. The flag is stored inverted
        (minimapHide) so saved variables from earlier versions keep working,
        and turning it back on builds the icon if it never existed.
      - /nspy who now walks the levels FIRST, TOP-DOWN: the plan starts at the
        level cap (60) and goes down, and classes are the inner loop of an
        overfull level. An interrupted run therefore keeps the endgame part of
        the server. Counts come from the local database, so each class keeps its
        range open while the running total stays under the 50-row cap — on the
        live population that is ~110 queries for full coverage instead of 195.
        Sparse levels are taken whole, without a class filter.
      - a class + single level that is still overfull (10 such pairs: PALADIN
        levels 1-9, HUNTER level 10; max 78 players) is now split by RACE, so the
        last gap in coverage closes instead of silently losing rows.
      - the scan summary reports both split counters (by level, by race).
      - /nspy who, /nspy suggest and /nspy whoclass now narrow a crowded class
        slice by LEVEL RANGE instead of taking the first 50 rows and moving on.
        A class slice that hits the 50-row reply cap is halved recursively until
        every part fits (level + class always fits: the densest class-level pair
        on the surveyed realm holds 41 players), so a level-dense class no longer
        silently loses half its population. The lower half of each range is
        scanned first, so stopping the scan early still covers the levels most
        players occupy, and repeating the command stops it at any point.
      - the scan stops a branch instead of burning clicks if a narrower level
        range returns exactly the same players as its parent (that means the
        server did not apply the range); the scan summary reports how many splits
        were made and whether the level filter was ignored.
      - the /who scan ceiling is now the game's level cap (60 on Forever and
        classic, 80 on retail) instead of the highest level in the local
        database rounded up to 10. That rule deadlocked: the ceiling was
        derived from data the scan itself collects, so it could never reach a
        level the scan had not already found (it sat at 30 while the cap was
        60). Level ranges are still worthless on Forever — the server ignores
        them — but the ceiling no longer hides higher-level players if it
        starts doing so.

## Public releases

    1.5.1 (2026-11-09) — released to CurseForge:
      - delta against 1.4.0 (the previous released build); the detailed
        internal history of 1.4.1 / 1.5.0 / 1.5.1 stays in the dev section
        above. Bugs introduced and fixed inside this cycle (they never reached
        users) are deliberately absent from the public changelog: the GetChannelName
        multi-return in PeerSync, the self-echo counted as a received record, the
        peerAllRealms nil-as-off gate, and the peer packet overwriting our own
        zone/coordinates.
        1.4.1: an unfinished /who sweep survives /reload; minimap checkbox in
          settings; the sweep walks levels top-down; a crowded class slice is
          split by level range, then by race; the ceiling is the game's level cap.
        1.5.0: world data — vendor stock with prices and fishing catches per zone
          (/nspy world); /nspy who speed (level bands, then classes, then races);
          one spelling per race in the client's language, cross-faction races,
          unresolved-race entries keep their faction; hub window fits Cyrillic;
          minimap button rebuilt to the LibDBIcon geometry with a round masked icon.
        1.5.1: peer counters and per-reason rejections persisted in SV, the Peer
          filter and /nspy peer new, protocol N3 with zone and coordinates, the
          "Accept other realms" setting (the channel is cluster-wide), prime time
          labelled with its realm scope, and the bundled NearbySpy_Data snapshot
          refreshed to the current realm.
      - the release zip carries a fresh NearbySpy_Data snapshot; the data addon
        is also published as a separate CF project, versioned by snapshot date.

    1.4.0 (2026-11-05):
      - the release zip carries runtime files only: .pkgmeta uses shell-style
        globs and "tests/" never matched anything, so every zip since 1.3.x
        shipped the whole test suite. The pattern is now "tests" (no trailing
        slash), verified with a local packager run.
      - an offline guildmate is no longer counted as a meeting: the roster's
        online flag (9th return of GetGuildRosterInfo) was discarded, so every
        roster refresh refreshed lastSeen/encounters of every guildmate,
        including players who were offline. Roster data now enriches the
        profile (class/level/zone) of an offline player without claiming a
        sighting, and such records are not uploaded until the player is
        actually met.
      - the player list stops at exactly 500 rows: the counter was incremented
        before the limit check, so 501 matching records reported 501 and sized
        the scroll list for one row that was never drawn.
      - a locally observed race/faction now corrects a value that came from
        another installation: previously race and faction were only filled when
        empty, so a wrong peer value stayed forever while class and level were
        already being corrected.
      - /nspy server reads datapack format 2: when the snapshot carries a
        per-realm slice (games[game].realms[realm]), the window shows the
        CURRENT mega-realm (e.g. "Classic Beta PvE 2") instead of the
        whole-game aggregate; the title names the scope ("Server census —
        Classic Beta PvE 2", or "All realms" on the aggregate fallback).
        Older format-1 datapacks keep working unchanged.

    1.3.2 (2026-10-20):
      - the help window follows the interface language override and relabels
        on every show, so switching the language no longer needs /reload;
        /nspy peer replies are localized in all six locales.
      - system messages the client hands over as secret values are no longer
        run through string operations: the throttle handlers bail out on
        inaccessible strings before touching them. The peer channel join treats
        "channels not ready" right after login as a retry instead of a failure.
      - the one-time name migration keeps genuine cross-realm records intact
        (only unit-sourced names are merged) and drops nameless records with a
        debug counter instead of crashing.
      - peer data can no longer overwrite a class/level observed from
        unit/who/guild; peer updates only fill missing fields.
      - the bottom status and hint lines no longer clip, and the removed
        whoclass/whorace commands are gone from the help window.

    1.3.1 (2026-10-18):
      - settings window (hub tile 4 or /nspy settings): peer sharing checkbox
        (same switch as /nspy peer on|off), interface language selector
        (Auto = follow the client, then en/zh/ru/de/fr/ko; the settings window
        relabels live, other windows rebuild after /reload) and heatmap
        timezone selector (Auto = system clock, or fixed UTC-12..UTC+14 for
        the prime-time map in /nspy server). Selectors are default-style
        dropdowns with left/right arrow steppers (classic list / ASCII
        stepper fallbacks when a template is cut on the client).
      - overlapping windows no longer blend into each other: every window has
        its own solid underlay (the template background renders transparent
        on some clients), plus click-to-raise and distinct frame levels.

    1.3.0 (2026-10-17):
      - new /nspy server window: server census from the companion data module
        NearbySpy_Data (weekly aggregated snapshot, rolling release
        datapack-latest) — prime-time heatmap (7 days x 24 hours), class
        distribution, faction split and top zones, with the snapshot date and
        a staleness hint. Works in all 6 locales; without the data module the
        window shows an install hint instead.
      - companion addon NearbySpy_Data added to the repository: its lua is
        rendered by the RealmPulse site from the shared database and refreshed
        weekly by CI (the addon itself has no HTTP access).
      - peer sharing is now ON by default for new/untouched installs (opt-out:
        /nspy peer off); an explicit off setting is respected.
      - hub menu window (/nspy menu or the new minimap button): a grid of
        section tiles — player list, server census, help, peer toggle — with a
        status line (records, peer state, version).
      - minimap button (standalone, no LibDBIcon): drag along the minimap ring
        (angle saved in SV), left-click opens the hub, right-click the player
        list; /nspy minimap shows/hides the button.

    1.2.3 (2026-10-16):
      - main-window texts now use the client's own font object (GameFontNormal)
        instead of an explicit SetFont on a file path: measured on the ruRU
        beta, file-path fonts render nothing during the first 10-20 s after a
        cold login (FRIZQT__.TTF never renders at all), while the client font
        draws Cyrillic from second zero — no more invisible text on the first
        open. The bundled NearbySpySans.ttf is removed (it had no zh/ko glyphs
        anyway; zhCN/koKR clients get their native fonts automatically).
      - window strings no longer use glyphs missing from the client font
        (≤, ·, ●, ×, en/em dashes, Ø) — replaced with ASCII equivalents in all
        6 locales; chat output is untouched (the chat font has full coverage).
      - top-class bars moved to the native StatusBar widget; the row value now
        shows count + share of all players ("3026 (15%)") inside the bar (XP-bar
        style, light text with shadow). The top classes are nearly equal
        (3026/2992/2894), so a plain max-relative bar looked flat.

    1.2.2 (2026-10-15):
      - /nspy who|whoclass|whorace routed to assisted (suggest) mode: programmatic
        who sending is dead as of build 70291 (hardware gate), so every scan
        command now types the query and waits for a click on the magnifier;
        repeating the command stops the scan. Removed dead code:
        WhoSendRaw/WhoPress/WhoSearchButton/WHO_PATHS/WHO_GAP (−190 lines) and
        the SCAN_*/MODE_*/SUGGEST_PROG_BLOCK keys. Help texts updated in all 6
        locales.
      (intermediately tagged as 1.2.3, renumbered back on request)
      - In-game export REMOVED (/nspy export, copy window, Copy button,
        BuildExportText, EXPORT_*/BTN_COPY keys in all locales, help-window
        entry): an EditBox with ~9k lines crashed the client; data now reaches
        RealmPulse only via a SavedVariables file upload (the site accepts a raw
        NearbySpy.lua, up to 10 MB, with validation). README/CURSEFORGE.md
        updated.

    1.2.1 (2026-10-15):
      - the window was repainted from teal to the "lamp-lit" Blizzard Classic
        style: the frame uses the BasicFrameTemplateWithInset template (present
        in the Forever build, verified against FrameXML sources), with a
        hand-rolled gold frame as fallback; gold/brown palette, NORMAL_FONT gold
        title, gold histogram peak.

    1.2.0 (2026-10-15):
      - full redesign of the main window (Scout/Tactical variant per the mockup):
        metric cards (total / active ≤5 min / factions), level histogram with
        tinting, top-3 classes in class colors with icons (CLASS_ICON_TCOORDS +
        UI-Classes-Circles), All/Fresh/New filters, rows with a class icon,
        zebra striping, hover and GameTooltip (first encounter, source,
        encounters), a "contact" column colored by freshness.
      - the review subagent found a blocker before deploy: TimeAgo left together
        with the old block; also fixes: Copy button fallback branch (via okBtn,
        not SetText), restored the source-line subtitle/other keys, restored
        WIN_HINT, aligned table headers with the columns, filter label and
        subtitle widths, removed dead keys WIN_TOTAL/WIN_FRESH/WIN_DEMO.
      - "New" = firstSeen >= addon load time (reset on /reload).

## Internal versions before the 1.0.0 public reset (2026-10-11)

    1.6.1:
      - debug mode /nspy debug (db.debugMode): on → logs (digests, scan progress,
        who replies, gate blocks) print to chat; off → stealth mode: chat shows
        only command replies, announcements and errors, logs go to the SV ring
        buffer (read after logout). Printing moved to the D() function.
      - window charts: level histogram 1–60 (bars built from textures, brightest
        bar = peak) + top-3 classes as horizontal bars — all from db.players, no
        new storage; window grew to 680×540 (list starts at -220).
      - font: own NearbySpySans.ttf (Liberation Sans, full Cyrillic) — beta
        client fonts lack Russian (window showed "boxes").
      - window: freshness rows (5m/15m/1h), demo slice (lvl min–max, avg + top-3
        classes), "Who feeds it" (unit/guild/chat/who from db.debug.src), right
        column shows relative time ("3 min ago", previously a date); list moved
        below the summary (-102). Filling moved to UpdateWindowUI, called from
        ShowWindow: OnShow does not fire on win:Show() in the custom 1.60 beta —
        the window was empty while the title was visible.
      - chat handler: varargs passed explicitly into the pcall lambda (vanilla
        compile error "outside of vararg" — the client rejected the whole file).
      - who probe (one-shot SendWho without a window) REMOVED: client 70291
        blocks C_FriendList.SendWho() with the ADDON_ACTION_BLOCKED gate
        (verified by SV: blocked[SendWho()]=6) — programmatic who is dead at the
        client level, only a manual click on the magnifier works.
      - digest cleanup (duplicate argument after cl-counter removal).

    1.6.0:
      - chat as a name source: CHAT_MSG_SAY/YELL/CHANNEL → UpsertPlayer(source='chat')
        without class/level/zone (nil, not "" — so already-known fields of
        previously seen players are not wiped). The speaker is the 2nd event
        argument (signature per wowpedia/warcraft.wiki); the first 15 events are
        written verbatim to db.debug.chatSample — to verify argument positions —
        readable from SV after logout.
      - removed worked-out diagnostics and dead cargo (−632 lines): commands
        /nspy whotest|whox|lfgtree|whoprime, auto-/who (SendWhoZone + tick),
        one-off API probes (apiProbeV1-V3, layerApi, unitSample, whoAreas), the
        dead combat-log path (CombatLogGetCurrentEventInfo = nil in the beta)
        and speculative auction/cast sensors. Chat speaker parsing wrapped in
        pcall (secret strings don't kill the handler, failures visible in DbgErr).

    1.5.9:
      - probe V3: auction functions (QueryAuctionItems/GetAuctionItemInfo/
        C_AuctionHouse...) and minimap + event sensors AUCTION_HOUSE_SHOW /
        AUCTION_ITEM_LIST_UPDATE / UNIT_SPELLCAST_SUCCEEDED (debug.probeEv
        counters, last spellID) — for future Auctionator/GatherMate/Spy
        features. Registration via pcall, probe flag not stored in SV.

    1.5.8:
      - IMPORTANT: the server ignores level ranges in /who (proven 2026-10-10:
        k-"Druid" 51-60 → 50 results with a cap of 30 and zero players above
        30). Level splitting removed entirely: suggest = 9 class slices, an
        overflowing class is taken as is (limit 50).
      - fix MaxLevel(): referenced the global db (nil) instead of GetDB() →
        silently returned the engine's 60 ("starting from 60 again").

    1.5.7:
      - an overflowing class slice is split NOT by bands but by single levels,
        top-down from the maximum (user decision 2026-10-09: "no 1-10 bands,
        start at 30 and decrement by one"); an overflowing single level is taken
        as is.

    1.5.6:
      - MaxLevel() no longer trusts GetMaxPlayerLevel (engine 60 with a server
        cap of 30): the ceiling = the highest level in the database, rounded up
        to a band of 10. Currently gives 30 → suggest: k-"X" 1-30, bands
        1-10/11-20/21-30. Grows by itself as the server levels up.

    1.5.5:
      - an overflowing class slice (limit 50) is split by level bands of 10:
        1-10 / 11-20 / 21-30 (user decision 2026-10-09); an overflowing band is
        taken as is (no deeper splitting).

    1.5.4:
      - /nspy suggest starts straight with class slices (k-"class" 1-60): the
        broad 1-60 on this server always overflows (even 1-1 > 50), the first
        click was wasted.

    1.5.3:
      - combat log cut from the client entirely (CombatLogGetCurrentEventInfo=nil,
        which is why Spy3 doesn't use it) — the event is registered only if the
        function exists (no dead path kept);
      - channel re-probe 30s after login (the list is empty at login) + counting
        members of custom channels via C_ChatInfo.GetChannelRosterInfo.

    1.5.2:
      - intercept the client protection gate: ADDON_ACTION_BLOCKED/FORBIDDEN,
        MACRO_ACTION_*, LUA_WARNING → function and culprit written to the ring
        buffer and debug.blocked (catching "only Blizzard extensions may use
        this").

    1.5.1:
      - full debug: per-source counters (db.debug.src), capturing first errors
        (db.debug.err — pcall no longer swallows silently), secret combat-log
        value detector (canaccessvalue, modeled on Spy3), digest to the SV ring
        buffer every 5 minutes, one-off client API probe (channels/scoreboard/
        CL API).

    1.5.0:
      - main mode = passive world collection: mouseover, party/raid, guild
        roster, combat log (previously only target/focus/nameplate);
      - auto-/who disabled by a one-shot migration, auto-start of a full scan on
        an overflowing answer replaced with a hint about /nspy suggest;
      - /nspy suggest: a queue of scan requests (overflow split by classes) typed
        into the who box one at a time — all that's left is clicking the
        magnifier.

    1.4.0:
      - bypass of the 50-row /who limit: full zone scan by level ranges (1-10,
        11-20, ...), an overflowing range is halved down to a single level;
        /nspy who now starts a full scan;
      - a single /who that hits the 50 limit starts a full scan itself (no more
        often than once per 10 min);
      - the scan summary is always printed (previously the addon stayed silent
        at 0 new).

    1.3.1:
      - UI without GameFont* objects: font set explicitly (Fonts\FRIZQT__.TTF
        with fallbacks) — in the custom beta GameFont* objects are missing/empty,
        text didn't render (empty window);
      - window creation wrapped in pcall, the error is printed to chat;
      - CVars missing from the client (GetCVar=nil) are no longer "fixed" every
        15 ticks.

    1.3.0:
      - /who zone scan (CensusPlus approach): server-side list of all players in
        the zone, independent of nameplates;
      - zone taken from GetZoneText() (UnitPosition on foreign units in the beta
        returns mapID=0 with no name);
      - coordinates = player position at record time (approximation);
      - nameplate channel kept: with nameplates enabled (V) it adds class/faction.

    1.2.0:
      - window on the standard BasicFrameTemplateWithInset (Blizzard style);
      - player list as colored strings (class color), summary on top;
      - "Copy" button → separate window with raw text for Ctrl+A/Ctrl+C;
      - EditBox without autofocus (1.1.0: autofocus grabbed focus and crashed the
        client — assert CSimpleEditBox code 11);
      - Esc/× close the window regardless of focus;
      - debug counters for ticks and nameplates in /nspy count.
