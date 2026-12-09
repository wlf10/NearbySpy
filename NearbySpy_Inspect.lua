-- NearbySpy_Inspect.lua
-- Passive inspection: gear and talent build of players we MEET, collected
-- without the player doing anything and without opening any window.
--
-- The API path (measured on the live client, 19.11.2026):
--   CanInspect(unit, true) → NotifyInspect(unit) → event INSPECT_READY
--   → GetInventoryItemID(unit, slot) for slots 1..19
--   → C_PaperDollInfo.GetInspectItemLevel(unit)
--   → C_Traits.GenerateInspectImportString(unit)   -- the whole talent build
-- None of these need a UI frame: the client's own inspect window calls the
-- same functions, it just draws the result. Verified in game: NotifyInspect
-- called from code gets answered (no hardware gate, unlike /who).
--
-- THREE RULES THIS FILE EXISTS TO ENFORCE:
--
--   1) THROTTLE. The client's inspect code warns that the server DROPS inspect
--      data when requests are flooded. So requests go one at a time with a
--      randomised 2.5–4.5 s gap, each player is inspected at most once per
--      PER_PLAYER_COOLDOWN, and a session stops after MAX_PER_SESSION.
--   2) SILENCE IS A FINDING. A request that never gets INSPECT_READY is
--      recorded as a timeout — never as "inspected, empty". The two mean
--      opposite things (server ignoring us vs. server saying "no gear").
--   3) IDS, NOT LINKS. GetInventoryItemLink only resolves items already in the
--      client's cache: a measured case returned 0 links for 10 valid IDs.
--      So the slot map is stored as numeric IDs; a link is resolved lazily
--      when something wants to show it.
--
-- SavedVariables shape (inside the existing player record, so the site gets it
-- with the file it already accepts):
--   db.players[key].gear = { at = <unix>, ilvl = 57, ids = "5:3283,7:5941", imp = "C0cB..." }
-- Growth is bounded by MAX_GEAR: the oldest snapshots are dropped from the
-- record (the player row itself stays), tracked by db.gearRing.
--
-- WHY A SEPARATE FILE: NearbySpy.lua sits at the Lua 5.1 ceiling of 200
-- top-level locals, so this lives behind the global NSP_INSPECT and
-- NearbySpy.lua injects what it needs:
--
--   NSP_INSPECT.P       -- the addon's P() (chat + SavedVariables ring)
--   NSP_INSPECT.GetDB   -- the addon's GetDB()
--   NSP_INSPECT.DbgErr  -- the addon's per-source error recorder

NSP_INSPECT = NSP_INSPECT or {}
local J = NSP_INSPECT

-- Pacing between requests. Полевые замеры 19.11.2026 (счётчики за все сессии):
--   sent=614, ok=266 → КПД 43%, из потерь timeout всего 24 (3.9%).
-- То есть сервер НЕ флудится даже на 1.5–3.0 с, а теряются запросы на том,
-- что игрок уходит между отправкой и ответом (lostAfterEvent=300).
-- Запас по таймаутам есть, поэтому шаг уменьшен: больше запросов в минуту.
-- ⚠️ Если `timeout` вырастет выше ~10% от sent — вернуть 1.5/3.0.
local GAP_MIN, GAP_MAX = 0.9, 1.8
-- Замедленный темп: включается на SLOW_HOLD секунд после КАЖДОГО инспекта,
-- который открыл игрок. Причина — тот же единственный слот клиента: чем реже
-- мы в полёте, тем ниже шанс, что клик «Осмотреть» попадёт в наш запрос и
-- клиент откажет (жалоба владельца 01.12.2026: «окно осмотреть не всегда
-- открывается»). Замер: ответ идёт ~1 с, шаг 0.9–1.8 с, значит мы занимаем
-- слот 35–50% времени — при замедлении доля падает до ~20%.
local SLOW_GAP_MIN, SLOW_GAP_MAX = 2.5, 4.0
local SLOW_HOLD = 60
-- Повторы запроса, который клиент отверг из-за нашего же запроса в полёте.
-- Это СТРАХОВКА: основной путь — мгновенный повтор по событию INSPECT_READY
-- (как только клиент отпустил наш запрос). Таймеры нужны на случай, если
-- ответа не будет вовсе (сервер молчит — это тоже бывает).
local USER_RETRY_DELAYS = { 1.0, 2.2, 3.5, 5.5 }
local PER_PLAYER_COOLDOWN = 6 * 3600   -- same player: at most once per 6 hours
-- Очередь: сколько запросов копится. Было 40, потом 80, потом 160.
--
-- ⚠️ 25.11.2026: 160 — ОШИБКА, и замер это показал. LIFO-разбор берёт СВЕЖИЕ
-- записи с конца, а запись, простоявшая больше MAX_AGE (12 с), выбрасывается
-- как «момент уже прошёл». При шаге 0.9–1.8 с очередь физически способна
-- обслужить 7–13 записей: всё, что лежит глубже, истечёт, не дойдя до сервера.
-- То есть из 160 слотов полезны ~9, а остальные 150 — мёртвый вес, который
-- не пускает новые встречи под видом «очередь полна» (живой SV, сессия
-- 25.11: expired=100 из queued=293 — треть очереди была именно этим).
-- 32 = двойной запас над замеренной глубиной: всплеск переживём, свалку нет.
-- Плюс SweepExpired чистит истёкшее до проверки на полноту.
local MAX_QUEUE = 32
local MAX_PER_SESSION = 600            -- hard stop: never flood the server
-- Сколько снимков экипировки держать в SavedVariables.
--
-- Было 2000, и это оказалось узким местом: встреч в файле ~55 тысяч, снимков
-- в SV — 2643, то есть у 96% записей снимка нет вообще. На сайте это выглядит
-- как «Снимка пока нет: аддон соберёт при следующей встрече» у игроков,
-- которых встречали десятки раз, — снимок снят и вытеснен кольцом.
--
-- Замер цены (24.11.2026): снимок в файле ≈ 200 байт (at, ilvl, ids, slots,
-- imp), 2000 → 2643 снимка это ~0.5 МБ при файле 23.4 МБ. 6000 добавит
-- ~0.8 МБ — на фоне лимита SV 128 МБ и 26 МБ живого файла это ничто, а
-- покрытие вырастает втрое.
--
-- Верхнюю границу всё равно держим: без кольца файл растёт с каждой новой
-- встречей, а это единственная часть SV, которая растёт с цензом.
-- 25.11.2026: 6000 → 12000. Смысл кольца — не «сколько влезет», а буфер на
-- простой выгрузки: крон забирает снимки раз в 30 минут, и кольцо чистит
-- ТОЛЬКО SV (в БД снимок остаётся навсегда). 6000 при живых ~6200 снимках —
-- это меньше суток запаса, и первый же день без игры начал бы вытеснять то,
-- что ещё не уехало бы, случись простой крона. 12000 ≈ 2.4 МБ при файле
-- 18.8 МБ и лимите SV 128 МБ: цена нулевая, запас шесть суток.
local MAX_GEAR = 12000                 -- snapshots kept in SavedVariables
local SLOT_FIRST, SLOT_LAST = 1, 19
local TIMEOUT = 8                      -- seconds to wait for INSPECT_READY
-- Пауза после пользовательского инспекта (см. HookUserInspect). 6 с — это
-- «игрок открыл окно осмотра и водит мышью по слотам»: за это время он либо
-- успевает прочитать подсказки, либо окно уже закрыто и работает более
-- надёжная проверка InspectWindowOpen().
local USER_HOLD = 6
-- A queued request older than this describes a player who has already walked
-- away. Field data 19.11.2026: with 60 s the queue processed ghosts — 35 of 52
-- queued requests ended as "player gone" and 12 more lost the answer because
-- the unit vanished between request and INSPECT_READY.
-- Запись в очереди живёт 12 с (было 20). Это ключевая правка: замер показал
-- lostAfterEvent=300 из 348 потерь — сервер отвечает, но игрока уже нет.
-- Долгая очередь при коротком шаге бессмысленна: к моменту запроса человека
-- рядом уже нет, и вызов тратится впустую. 12 с = несколько шагов очереди.
local MAX_AGE = 12

-- Unit tokens worth searching when the token we queued has been reassigned.
-- Measured 19.11.2026: 78 of 102 queued requests died on "unit changed" because
-- target/mouseover are recycled long before the paced queue reaches them. The
-- player is usually still in the world — just under a different token — so the
-- GUID is searched again instead of dropping the request.
local SEARCH_UNITS = { "target", "mouseover", "focus", "player" }

local queue, queuedGuid = {}, {}
local pending = nil      -- { guid, key, unit, at, token }
local token = 0          -- identifies the request in flight (see NextStep)
local sentThisSession = 0
-- Фоновый инспект уступает пользователю. Клиент держит данные ОДНОГО
-- инспектируемого игрока, поэтому наш запрос, ушедший пока открыто окно
-- осмотра, подменяет их: иконки в окне остаются, а подсказки к предметам
-- строятся из пустых данных (жалоба владельца 01.12.2026, оживлённое место).
-- holdUntil — пауза после ЧУЖОГО NotifyInspect, ourNotify — «этот вызов наш».
local holdUntil, ourNotify, paused = nil, nil, false
-- Замедление фона после пользовательского инспекта и очередь его повторов.
local slowUntil, userRetry = nil, nil
-- Занятость инспект-слота клиента НАШИМ запросом.
--
-- Флага `pending` для этого мало: он снимается, когда мы уступаем игроку, а
-- клиент/сервер ещё секунду-две доделывает наш запрос. Второй клик приходил
-- уже в это окно, `pending` пуст — уступки не было, и окно снова не
-- открывалось (живой замер 01.12.2026: userInspect=3 при yieldToUser=1).
-- Поэтому занятость считается по времени последнего НАШЕГО NotifyInspect.
local CLIENT_BUSY = 2
local lastOurNotify = nil
-- Сколько держим свободным слот для персонажа, на которого игрок смотрит: окно
-- «Осмотреть» он может открыть именно сейчас.
local TARGET_DEFER = 2.0
local NextStep           -- forward: the timers below call it

-- Свободен ли инспект-слот клиента для запроса игрока.
local function ClientBusy()
    if pending then return true end
    return lastOurNotify ~= nil and (time() - lastOurNotify) < CLIENT_BUSY
end

-- Шаг между фоновыми запросами. После инспекта игрока фон идёт медленнее:
-- единственный инспект-слот клиента должен быть свободен, когда игрок жмёт
-- «Осмотреть».
local function NextGap()
    local lo, hi = GAP_MIN, GAP_MAX
    if slowUntil and time() < slowUntil then lo, hi = SLOW_GAP_MIN, SLOW_GAP_MAX end
    return lo + math.random() * (hi - lo)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- plumbing
-- ─────────────────────────────────────────────────────────────────────────────

function J.Say(msg)
    if type(J.P) == "function" then
        local ok = pcall(J.P, msg)
        if ok then return end
    end
    local chat = rawget(_G, "DEFAULT_CHAT_FRAME")
    if chat and chat.AddMessage then
        pcall(chat.AddMessage, chat, "NearbySpy " .. tostring(msg))
    end
end

function J.DB()
    if type(J.GetDB) == "function" then
        local ok, d = pcall(J.GetDB)
        if ok and type(d) == "table" then return d end
    end
    local g = rawget(_G, "NearbySpy")
    if type(g) == "table" then return g end
    return nil
end

local function Err(src, err)
    if type(J.DbgErr) == "function" then
        pcall(J.DbgErr, src, err)
    end
end

local function After(seconds, fn)
    local timer = rawget(_G, "C_Timer")
    if timer and timer.After then
        timer.After(seconds, fn)
    else
        fn()
    end
end

-- Диагностика в SV-ринг (db.debug.printRing): чат не трогаем, читаем после
-- выхода из игры. Нужна, чтобы отличать причины «окно не открылось» по фактам,
-- а не догадками.
local function Diag(msg)
    if type(J.Dbg) == "function" then pcall(J.Dbg, "inspect: " .. tostring(msg)) end
end

local function Counter(name)
    local db = J.DB()
    if not db then return end
    db.debug = db.debug or {}
    db.debug.inspectQueue = db.debug.inspectQueue or {}
    local c = db.debug.inspectQueue
    c[name] = (c[name] or 0) + 1
end

-- Which live unit token currently carries this GUID? The queued token may have
-- been recycled (target/mouseover are), but the player is usually still on
-- screen under another one. Returns nil when the player is truly gone.
local function FindUnit(guid)
    if type(guid) ~= "string" or guid == "" then return nil end
    if type(UnitGUID) ~= "function" then return nil end
    for _, base in ipairs(SEARCH_UNITS) do
        local ok, g = pcall(UnitGUID, base)
        if ok and g == guid and UnitExists(base) then return base end
    end
    for i = 1, 4 do
        local t = "party" .. i
        local ok, g = pcall(UnitGUID, t)
        if ok and g == guid and UnitExists(t) then return t end
    end
    for i = 1, 40 do
        local t = "raid" .. i
        local ok, g = pcall(UnitGUID, t)
        if ok and g == guid and UnitExists(t) then return t end
    end
    for i = 1, 40 do
        local t = "nameplate" .. i
        local ok, g = pcall(UnitGUID, t)
        if ok and g == guid and UnitExists(t) then return t end
    end
    return nil
end

J.FindUnit = FindUnit

-- Смотрит ли игрок прямо сейчас на этого персонажа (прицел/мышь). Такой
-- персонаж — самый вероятный кандидат на ручной «Осмотреть», и занимать под
-- него инспект-слот нельзя.
local function IsPointedAt(guid)
    if type(guid) ~= "string" or guid == "" then return false end
    for _, tok in ipairs({ "target", "mouseover" }) do
        local ok, g = pcall(UnitGUID, tok)
        if ok and g == guid then return true end
    end
    return false
end

-- ─────────────────────────────────────────────────────────────────────────────
-- storage
-- ─────────────────────────────────────────────────────────────────────────────

-- Slots as "slot:id,slot:id,..." — compact enough for ~2000 players in SV and
-- still trivial to parse on the site side.
-- Ссылка предмета не нужна, пока она описывает то же, что и номер: «item:ID»
-- и есть весь предмет. Нужна она ровно тогда, когда несёт СУФФИКС случайного
-- зачарования, зачарование или камни — то есть когда у экземпляра свои статы
-- (живой случай 09.12.2026: «Базальтовое ожерелье» id 12028 на Wowhead — предмет
-- со случайным зачарованием, у базового вида статов нет вообще, а у надетого
-- экземпляра есть).
local function LinkIsSpecial(link)
    local id, ench, g1, g2, g3, g4, sfx = link:match("^item:(%d+):(%d*):(%d*):(%d*):(%d*):(%d*):(%d*)")
    if not id then return false end
    local function nz(v)
        local n = tonumber(v)
        return n ~= nil and n ~= 0
    end
    return nz(ench) or nz(g1) or nz(g2) or nz(g3) or nz(g4) or nz(sfx)
end

local function SlotMap(unit)
    local parts, links, count = {}, {}, 0
    for slot = SLOT_FIRST, SLOT_LAST do
        local ok, id = pcall(GetInventoryItemID, unit, slot)
        if ok and type(id) == "number" and id > 0 then
            parts[#parts + 1] = slot .. ":" .. id
            count = count + 1
            -- Ссылка может быть секретной строкой: любая операция над ней
            -- бросит, поэтому и вызов, и разбор идут под pcall.
            local okL, link = pcall(GetInventoryItemLink, unit, slot)
            if okL and type(link) == "string" and link ~= ""
                and not (canaccessvalue and not canaccessvalue(link)) then
                local okS, special = pcall(LinkIsSpecial, link)
                if okS and special then
                    links[#links + 1] = slot .. "=" .. link
                end
            end
        end
    end
    local linkStr = table.concat(links, ";")
    if #linkStr > 600 then linkStr = linkStr:sub(1, 600) end
    return table.concat(parts, ","), count, linkStr
end

-- Bounded ring of keys that carry a gear snapshot: the player row stays, only
-- the snapshot is dropped. Without this the SV file grows with every new
-- player ever inspected.
local function Evict(db)
    db.gearRing = db.gearRing or {}
    while #db.gearRing > MAX_GEAR do
        local oldKey = table.remove(db.gearRing, 1)
        local entry = oldKey and db.players and db.players[oldKey]
        if entry then entry.gear = nil end
    end
end

-- Обратная миграция кольца (25.11.2026).
--
-- Снимок, у которого ключа в `gearRing` нет, не вытесняется НИКОГДА: кольцо
-- удаляет только то, что в нём записано. Такие сироты появились до того, как
-- регистрация стала обязательной, — живой SV 25.11.2026 показал 642 снимка
-- (все от 20–22.11) вне кольца при 4926 записанных. То есть файл держал на
-- 642 снимка больше задуманного лимита, и снять их было нечем.
--
-- Ставим их В ГОЛОВУ кольца, в порядке возрастания времени снимка: вытеснение
-- идёт с головы, значит первыми уйдут самые старые — то же, что сделало бы
-- кольцо, если бы вело их с самого начала. Повторный запуск инертен (ключ уже
-- в кольце), поэтому вызывать можно каждую сессию.
--
-- Объявлено ПОСЛЕ Evict: Lua 5.1 видит только уже объявленные локалы, и вызов
-- Evict выше его определения разрешился бы в nil-глобал.
--
-- На сайт это не влияет: кольцо чистит только SV, а в БД снимок лежит вечно.
local function BackfillRing(db)
    if type(db) ~= "table" or type(db.players) ~= "table" then return 0 end
    local ring = db.gearRing
    if type(ring) ~= "table" then
        ring = {}
        db.gearRing = ring
    end
    local inRing = {}
    for i = 1, #ring do
        local k = ring[i]
        if type(k) == "string" then inRing[k] = true end
    end
    local missing = {}
    for key, entry in pairs(db.players) do
        if type(key) == "string" and type(entry) == "table"
            and type(entry.gear) == "table" and not inRing[key] then
            missing[#missing + 1] = key
        end
    end
    if #missing == 0 then return 0 end
    -- Детерминированный порядок: pairs() обходит таблицу в разном порядке, и
    -- без второго критерия одинаковое время снимка давало бы разный файл.
    table.sort(missing, function(a, b)
        local aa = tonumber(db.players[a].gear.at) or 0
        local ba = tonumber(db.players[b].gear.at) or 0
        if aa ~= ba then return aa < ba end
        return a < b
    end)
    for i = 1, #missing do
        table.insert(ring, i, missing[i])
    end
    Evict(db)
    return #missing
end

-- BuildSpec: спек из заголовка import-строки талантов.
-- Формат (сверено с декодером сайта на 79 снимках): 6 бит на символ base64,
-- биты читаются МЛАДШИЕ ПЕРВЫМИ; 8 бит версия сериализации, 16 бит specID,
-- дальше 16 байт хэша.
-- Внимание: PeerBitsGet для этого не годится — в нашем peer-протоколе биты
-- идут старшими вперёд, и на строке талантов он выдаёт мусор (проверено:
-- вместо 1486 получалось 34561).
local function ImpValues(imp)
    local idxOf = rawget(_G, "NSP_B64_INDEX")
    if type(idxOf) ~= "table" then return nil end
    local vals = {}
    for i = 1, #imp do
        local v = idxOf[imp:sub(i, i)]
        if v == nil then return nil end
        vals[i] = v
    end
    return vals
end

local function ImpExtract(vals, pos, width)
    local out, got, left = 0, 0, width
    while left > 0 do
        local idx = math.floor(pos / 6) + 1
        local v = vals[idx]
        if v == nil then return nil end
        local off = pos % 6
        local take = 6 - off
        if take > left then take = left end
        local chunk = math.floor(v / (2 ^ off)) % (2 ^ take)
        out = out + chunk * (2 ^ got)
        got = got + take
        pos = pos + take
        left = left - take
    end
    return out, pos
end

local function BuildSpec(imp)
    if type(imp) ~= "string" or imp == "" then return nil end
    local vals = ImpValues(imp)
    if vals == nil or #vals < 4 then return nil end
    local ver, pos = ImpExtract(vals, 0, 8)
    if ver == nil then return nil end
    local spec = ImpExtract(vals, pos, 16)
    if spec == nil or spec <= 0 then return nil end
    return spec, ver
end

-- BuildChanged: сравнить свежий снимок с предыдущим и запомнить факт смены.
-- Храним только последнюю смену и счётчик: история целиком живёт на сайте
-- (player_builds), а в файле игрока она стоила бы памяти ни за что.
local function BuildChanged(entry, snapshot)
    local prev = entry.gear
    if type(prev) ~= "table" then return end
    local oldImp, newImp = prev.imp, snapshot.imp
    if type(oldImp) ~= "string" or type(newImp) ~= "string" then return end
    if oldImp == "" or newImp == "" or oldImp == newImp then return end

    local specNew = BuildSpec(newImp)
    local specOld = BuildSpec(oldImp)
    local chg = entry.buildChg
    if type(chg) ~= "table" then chg = {} end
    chg.n = (tonumber(chg.n) or 0) + 1
    chg.at = tonumber(snapshot.at) or 0
    chg.prevAt = tonumber(prev.at) or 0
    chg.spec = specNew
    chg.specPrev = specOld
    -- kind: "spec" — другая специализация, "talents" — та же ветка, другой набор
    if specNew and specOld then
        chg.kind = (specNew ~= specOld) and "spec" or "talents"
    else
        chg.kind = "unknown"
    end
    entry.buildChg = chg
end

-- ── id модели для 3D-карточки ───────────────────────────────────────────────
-- Пробой на живом клиенте (NspModelProbe v3, Кира/гномка) доказано:
--   PlayerModel:  GetModelFileID() = 940356 (номер файла модели юнита);
--   SetModel(<этот id>) на другой рамке восстанавливает ЕГО модель;
--   TryOn есть ТОЛЬКО у DressUpModel — PlayerModel отвечает
--   «attempt to call a nil value»; на DressUpModel 3 из 3 вещей приняты.
-- Поэтому снимок получает mid, а карточка строит модель по нему.
-- Модель обязана быть ВИДИМОЙ (скрытая не грузится даже 1x1 — проверено).
local modelProbe

local function ModelProbe()
    if modelProbe then return modelProbe end
    local ok, m = pcall(CreateFrame, "DressUpModel", "NearbySpyModelProbe", UIParent)
    if not ok or not m then return nil end
    m:SetSize(1, 1)
    m:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
    if m.SetFrameStrata then pcall(m.SetFrameStrata, m, "BACKGROUND") end
    m:Show()
    modelProbe = m
    return m
end

-- Чтение асинхронное: SetUnit запускает загрузку, номер файла появляется не в
-- том же кадре. Несколько коротких попыток, снимок — тот же объект, что уже
-- лежит в записи (Store кладёт его по ссылке), поэтому дописываем поле прямо в
-- него.
local function CaptureModelID(unit, snapshot, attempt)
    if type(snapshot) ~= "table" or snapshot.mid then return end
    local m = ModelProbe()
    if not m then return end
    attempt = attempt or 0
    if attempt == 0 then
        if not (m.GetModelFileID and m.SetUnit) then return end
        local okSet = pcall(m.SetUnit, m, unit, false, true)
        if not okSet then Counter("modelSetFail") return end
    end
    local ok, fid = pcall(m.GetModelFileID, m)
    if issecretvalue and ok and issecretvalue(fid) then ok, fid = false, nil end
    fid = tonumber(fid)
    if ok and fid and fid > 0 then
        snapshot.mid = fid
        Counter("modelCaptured")
        return
    end
    if attempt >= 4 then
        Counter("modelMissing")
        return
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0.25, function() CaptureModelID(unit, snapshot, attempt + 1) end)
    end
end

local function Store(key, snapshot)
    local db = J.DB()
    if not db or type(key) ~= "string" or key == "" then return false end
    local entry = db.players and db.players[key]
    if type(entry) ~= "table" then return false end
    BuildChanged(entry, snapshot)
    entry.gear = snapshot
    db.gearRing = db.gearRing or {}
    local seen = false
    for _, k in ipairs(db.gearRing) do
        if k == key then seen = true break end
    end
    if not seen then db.gearRing[#db.gearRing + 1] = key end
    Evict(db)
    return true
end

-- Тот же путь записи нужен приёму peer-снапшотов (NearbySpy.lua): снапшот от
-- пира обязан попадать в gearRing, иначе вытеснение его не видит и файл растёт.
-- Объявление стоит ПОСЛЕ local function Store: ссылка выше него разрешилась бы
-- в nil-глобал (Lua 5.1 видит только уже объявленные локалы).
J.Store = function(key, snapshot) return Store(key, snapshot) end
J.BuildSpec = function(imp) return BuildSpec(imp) end
-- Карточке нужен живой юнит по GUID: по нему 3D-модель берётся как SetUnit
-- (с текстурами персонажа), а не SetModel по номеру файла (без скина).
J.FindUnit = function(guid) return FindUnit(guid) end

-- ─────────────────────────────────────────────────────────────────────────────
-- orphan-буфер peer-снапшотов (25.11.2026)
-- ─────────────────────────────────────────────────────────────────────────────
-- Проблема: пакет G7 и запись о встрече N7 идут по каналу НЕЗАВИСИМО, и
-- снапшот часто приходит первым. Приём (ReceivePeerGear) прикрепляет снапшот
-- к уже существующей строке игрока и без строки выбрасывает его — «создавать
-- запись из одного снапшота нельзя, она придёт на сайт без класса и уровня».
-- Замер по живому SV 25.11.2026: gearIn=25 против gearOrphan=19, то есть 43%
-- принятых снапшотов терялись ровно так. По всей базе это 1 561 снимок из
-- peer при нуле собственных инспектов у 41 250 peer-записей (конверсия 3.8%
-- против 29% у unit) — самый дешёвый источник данных в аддоне.
--
-- Решение: подержать снапшот 15 минут и прикрепить, когда строка появится.
-- Границы жёсткие: 200 имён, TTL 900 с, при переполнении вытесняется самый
-- старый. Имя — ключ буфера, потому что мир в пакете может быть подставлен
-- получателем (баг 1.6.0 с пустым GetRealmName), и ключ name-realm тогда не
-- сходится; сравнение по имени без регистра (ник в пакете мог прийти из /who
-- другого клиента с другим регистром).
--
-- Что НЕ делаем: снапшот из буфера не создаёт строку сам и не уходит обратно в
-- канал (у него стоит from, а PeerQueueGear такие не отправляет).
local ORPHAN_MAX = 200
local ORPHAN_TTL = 900
local orphanBuf, orphanStats = {}, {buffered = 0, adopted = 0, expired = 0, evicted = 0, stale = 0}

local function OrphanHeld()
    local n = 0
    for _ in pairs(orphanBuf) do n = n + 1 end
    return n
end

-- Drop entries whose player never showed up. Called on every insert: 200
-- entries make this a rounding error, and it keeps a long session from
-- accumulating names that will never be adopted.
local function OrphanSweep(nowT)
    for lk, it in pairs(orphanBuf) do
        if nowT - (it.at or 0) > ORPHAN_TTL then
            orphanBuf[lk] = nil
            orphanStats.expired = orphanStats.expired + 1
        end
    end
end

function J.BufferPeerGear(name, snapshot, realm)
    if type(name) ~= "string" or name == "" or type(snapshot) ~= "table" then return false end
    if type(snapshot.ids) ~= "string" and type(snapshot.imp) ~= "string" then return false end
    local nowT = time()
    OrphanSweep(nowT)
    local lk = name:lower()
    local prev = orphanBuf[lk]
    -- Уже держим более свежий снапшот этого игрока — старый не нужен.
    if prev and (tonumber(prev.snap and prev.snap.at) or 0) >= (tonumber(snapshot.at) or 0) then
        orphanStats.stale = orphanStats.stale + 1
        return false
    end
    if not prev and OrphanHeld() >= ORPHAN_MAX then
        local oldKey, oldAt
        for k, it in pairs(orphanBuf) do
            local a = tonumber(it.at) or 0
            if not oldAt or a < oldAt then oldKey, oldAt = k, a end
        end
        if oldKey then
            orphanBuf[oldKey] = nil
            orphanStats.evicted = orphanStats.evicted + 1
        end
    end
    orphanBuf[lk] = {
        name = name,
        snap = snapshot,
        at = nowT,
        realm = type(realm) == "string" and realm or "",
    }
    orphanStats.buffered = orphanStats.buffered + 1
    return true
end

-- Adopt a buffered snapshot for a player row that has just appeared. Called from
-- UpsertPlayer on the CREATE branch (NearbySpy.lua): only there can a row be new
-- to us while its snapshot is already waiting.
function J.AdoptPeerGear(key, name)
    if type(name) ~= "string" or name == "" then return false end
    local db = J.DB()
    if not db or type(db.players) ~= "table" then return false end
    local entry = db.players[key]
    if type(entry) ~= "table" then return false end
    local lk = name:lower()
    local it = orphanBuf[lk]
    if not it then return false end
    local snap = it.snap
    orphanBuf[lk] = nil
    if type(snap) ~= "table" then return false end
    -- Строка могла успеть получить снапшот другим путём (свой инспект, другой
    -- peer): свежайший выигрывает, старый буферный выбрасываем.
    local have = type(entry.gear) == "table" and entry.gear or nil
    if have and (tonumber(have.at) or 0) >= (tonumber(snap.at) or 0) then
        orphanStats.stale = orphanStats.stale + 1
        return false
    end
    -- Пишем через Store: он ведёт кольцо вытеснения, иначе усыновлённый
    -- снапшот жил бы в файле вечно.
    if not Store(key, snap) then return false end
    orphanStats.adopted = orphanStats.adopted + 1
    return true
end

-- Counters for the /nspy report and for db.debug.peer (Visibility rule: a
-- buffered snapshot that is never adopted must be countable, not silent).
function J.OrphanStats()
    return {
        buffered = orphanStats.buffered,
        adopted = orphanStats.adopted,
        expired = orphanStats.expired,
        evicted = orphanStats.evicted,
        stale = orphanStats.stale,
        held = OrphanHeld(),
    }
end

local function RecentGear(key)
    local db = J.DB()
    if not db or type(db.players) ~= "table" then return nil end
    local entry = db.players[key]
    return type(entry) == "table" and entry.gear or nil
end

-- ─────────────────────────────────────────────────────────────────────────────
-- queue
-- ─────────────────────────────────────────────────────────────────────────────

-- Counters are per SESSION: /nspy gear must answer "how did it go today", not
-- "since the addon was installed". The running totals are kept apart so nothing
-- is lost.
function J.Start()
    local db = J.DB()
    if not db then return end
    db.debug = db.debug or {}
    local done = db.debug.inspectQueue
    if type(done) == "table" then
        db.debug.inspectTotal = db.debug.inspectTotal or {}
        for k, v in pairs(done) do
            db.debug.inspectTotal[k] = (db.debug.inspectTotal[k] or 0) + (v or 0)
        end
    end
    db.debug.inspectQueue = {}
    sentThisSession = 0
    -- Обратная миграция кольца: снимки, записанные до того, как регистрация в
    -- gearRing стала обязательной, не вытеснялись никогда (живой SV 25.11.2026:
    -- 642 штуки). Проход идемпотентный, поэтому стоит здесь — раз за сессию.
    local backfilled = BackfillRing(db)
    if backfilled > 0 then
        db.debug.ringBackfilled = (db.debug.ringBackfilled or 0) + backfilled
        J.Say(("gear: %d snapshots were outside the eviction ring, registered"):format(backfilled))
    end
end

function J.Enabled()
    local db = J.DB()
    if db and db.gearOff then return false end
    return rawget(_G, "NotifyInspect") ~= nil
end

-- Выбросить записи, которые уже не описывают текущий момент.
--
-- Зачем отдельный проход, если NextStep и так выбрасывает просроченное: тот
-- разбор идёт LIFO, то есть до старых записей доходит ПОСЛЕДНИМИ, а места в
-- очереди они занимают наравне со свежими. Замер 25.11.2026: expired=100 из
-- queued=293 — треть очереди была мёртвым весом, и новые встречи получали
-- «droppedFull», хотя инспектировать было нечего. Считаем их тем же счётчиком
-- expired: для владельца это одна потеря — запрос не дошёл до сервера.
local function SweepExpired(nowT)
    nowT = nowT or time()
    local i = #queue
    while i >= 1 do
        local item = queue[i]
        if type(item) == "table" and item.at and nowT - item.at > MAX_AGE then
            if item.key then queuedGuid[item.key] = nil end
            table.remove(queue, i)
            Counter("expired")
        end
        i = i - 1
    end
end

-- Called from the addon's Record() for every player it meets. Everything cheap
-- happens here; the actual request is paced by NextStep.
function J.Request(unit, key)
    if not J.Enabled() then return end
    if type(unit) ~= "string" or type(key) ~= "string" or key == "" then return end
    -- Потолок сессии обязан быть ВИДЕН: раньше здесь был молчаливый return, и
    -- «новые встречи не инспектируются» никак не отличалось от «инспект выключен».
    if sentThisSession >= MAX_PER_SESSION then
        Counter("sessionFull")
        return
    end
    if pending then
        if pending.guid and pending.guid == (UnitGUID(unit) or "") then return end
    end
    if queuedGuid[key] then return end
    -- Истёкшее чистим ДО проверки на полноту, иначе мёртвые записи объявят
    -- очередь полной. Порог: при короткой очереди мёртвого веса нет, и
    -- перебирать её на каждой встрече незачем.
    if #queue >= 8 then SweepExpired() end
    if #queue >= MAX_QUEUE then
        -- Очередь полна — но LIFO обслуживает СВЕЖИЕ записи: новая встреча
        -- ценнее той, что лежит в голове и до которой уже не дойдёт разбор.
        -- Раньше здесь был отказ новичку, то есть выбрасывалась ровно самая
        -- перспективная запись (игрок стоит перед нами), а мёртвая голова
        -- оставалась занимать слот.
        local old = table.remove(queue, 1)
        if type(old) == "table" and old.key then queuedGuid[old.key] = nil end
        Counter("droppedFull")
    end
    -- freshness: a snapshot younger than the cooldown is not worth a request
    local gear = RecentGear(key)
    if type(gear) == "table" and gear.at then
        if time() - gear.at < PER_PLAYER_COOLDOWN then
            Counter("skipCooldown")
            return
        end
    end
    if type(UnitGUID) == "function" then
        local guid = UnitGUID(unit)
        if type(guid) ~= "string" or guid == "" then return end
        if type(UnitIsUnit) == "function" and UnitIsUnit(unit, "player") then return end
        if type(UnitIsPlayer) == "function" and not UnitIsPlayer(unit) then return end
        queue[#queue + 1] = { unit = unit, key = key, guid = guid, at = time() }
        queuedGuid[key] = true
        Counter("queued")
        J.Pump()
    end
end

-- Start the next request unless one is already in flight.
function J.Pump()
    if pending or #queue == 0 then return end
    NextStep()
end

-- Открыто ли окно осмотра, которое открыл САМ игрок.
--
-- Только чтение: аддон окно не открывает и не закрывает (это правило файла,
-- проверяется тестом). InspectFrame в современном клиенте подгружается лениво,
-- поэтому до первого открытия его может не быть в _G — это не ошибка.
local function InspectWindowOpen()
    local f = rawget(_G, "InspectFrame")
    if not f then return false end
    local ok, shown = pcall(function() return f:IsShown() end)
    return ok and shown and true or false
end

function NextStep()
    if pending then return end
    if #queue == 0 then return end
    -- Пока игрок смотрит чужую экипировку, фоновый инспект молчит: у клиента
    -- один набор инспект-данных, и наш запрос стирает тот, из которого окно
    -- строит подсказки к предметам. Тот же запрет, пока ждём открытия окна после
    -- клика пользователя (userRetry): иначе фон займёт слот и отобьёт повтор.
    -- Запись из очереди не выбрасываем сразу — ждём окна (её всё равно съест
    -- MAX_AGE), считаем паузу ОДИН раз, иначе поллинг 0.5 с раздувает счётчик.
    if InspectWindowOpen() or (holdUntil and time() < holdUntil) or userRetry then
        if not paused then
            paused = true
            Counter("skipUserInspect")
        end
        After(0.5, NextStep)
        return
    end
    paused = false
    -- LIFO, not FIFO: the queue is filled by encounters (nameplate, target,
    -- mouseover) and drained at one request per 2.5-4.5 s, so a FIFO queue
    -- spends its requests on players who left the screen first — measured
    -- 19.11.2026: 17 requests, 2 snapshots, 35 "player gone". The newest entry
    -- is the one most likely still standing in front of us.
    local item = table.remove(queue)
    if not item then return end
    queuedGuid[item.key] = nil
    -- Не занимаем инспект-слот персонажем, на которого игрок СМОТРИТ: именно его
    -- чаще всего открывают вручную, и наш запрос отбил бы клик. Откладываем
    -- ОДИН раз на TARGET_DEFER секунд (флаг deferred) и возвращаем в голову
    -- очереди — LIFO доберётся до него последним. Только если есть кого
    -- обслужить ДРУГОГО: пустую очередь ради этого не тормозим, иначе запись
    -- того, кто стоит перед нами, стареет без пользы.
    if not item.deferred and not pending and #queue > 0 and IsPointedAt(item.guid) then
        item.deferred = true
        queuedGuid[item.key] = true
        table.insert(queue, 1, item)
        Counter("deferTarget")
        After(TARGET_DEFER, NextStep)
        return
    end
    -- Второй выход по потолку: запись уже стояла в очереди, когда лимит
    -- кончился. Она выбрасывается — считаем отдельно от sessionDrain, иначе
    -- нельзя понять, теряем мы новые встречи или уже поставленные в очередь.
    if sentThisSession >= MAX_PER_SESSION then
        Counter("sessionDrain")
        return
    end

    -- a request that waited in the queue too long describes a moment that has
    -- passed; asking the server about it wastes one of the few allowed calls
    if item.at and time() - item.at > MAX_AGE then
        Counter("expired")
        After(0.1, NextStep)
        return
    end

    -- Resolve the player AGAIN: the token we queued may now point at someone
    -- else. The GUID is what identifies the player, the token is just a handle.
    local unit = item.unit
    local okG, curGuid = pcall(UnitGUID, unit)
    if not okG or curGuid ~= item.guid or not UnitExists(unit) then
        unit = FindUnit(item.guid)
        if not unit then
            Counter("skipGone")
            After(0.1, NextStep)
            return
        end
        Counter("relocated")
    end
    if type(UnitIsUnit) == "function" and UnitIsUnit(unit, "player") then
        Counter("skipSelf")
        After(0.1, NextStep)
        return
    end
    local okCan, can = pcall(CanInspect, unit, true)
    if not okCan or not can then
        Counter("skipCannot")
        After(0.1, NextStep)
        return
    end
    ourNotify = true
    local okNotify, errNotify = pcall(NotifyInspect, unit)
    ourNotify = nil
    lastOurNotify = time()
    if not okNotify then
        Counter("notifyError")
        Err("inspectNotify", errNotify)
        After(0.1, NextStep)
        return
    end
    sentThisSession = sentThisSession + 1
    Counter("sent")
    -- a token, not a field of `pending`: the timeout closure must recognise ITS
    -- OWN request. Comparing fields instead would let a newer request (same
    -- player re-queued) satisfy the old timer and eat its answer.
    token = token + 1
    pending = { guid = item.guid, key = item.key, unit = unit, at = time(), token = token }

    -- silence is a finding: a missing INSPECT_READY is a timeout, not "empty"
    local myToken = token
    After(TIMEOUT, function()
        if not pending or pending.token ~= myToken then return end
        pending = nil
        Counter("timeout")
        After(NextGap(), NextStep)
    end)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- reading the answer
-- ─────────────────────────────────────────────────────────────────────────────

function J.OnInspectReady(guid)
    if not pending then return end
    local p = pending
    pending = nil
    -- the GUID separates OUR answer from any other inspect that happens to
    -- finish meanwhile (another addon, or the player opening the window)
    if type(guid) == "string" and p.guid and guid ~= p.guid then
        Counter("staleEvent")
        After(NextGap(), NextStep)
        return
    end
    local ok, err = pcall(function()
        -- Resolve the player by GUID: the token we asked about is often
        -- reassigned during the ~1 s the server takes. Reading the token blindly
        -- attached one player's gear to another (that is what skipChanged=78 in
        -- the 19.11.2026 field run was), so the GUID decides, not the token.
        local unit = p.unit
        local okG, curGuid = pcall(UnitGUID, unit)
        if not okG or curGuid ~= p.guid then
            unit = FindUnit(p.guid)
            if not unit then
                Counter("lostAfterEvent")
                return
            end
            Counter("relocatedOnRead")
        end
        local slotMap, count, linkMap = SlotMap(unit)
        if count == 0 then
            Counter("emptySlots")
            return
        end
        local snapshot = {
            at = time(),
            ids = slotMap,
            slots = count,
        }
        -- Ссылки с суффиксом/зачарованием: из них подсказка берёт статы
        -- ИМЕННО надетого экземпляра, а не базового предмета.
        if linkMap and linkMap ~= "" then snapshot.links = linkMap end
        local pd = rawget(_G, "C_PaperDollInfo")
        if pd and type(pd.GetInspectItemLevel) == "function" then
            local okI, ilvl = pcall(pd.GetInspectItemLevel, unit)
            if okI and type(ilvl) == "number" and ilvl > 0 then snapshot.ilvl = ilvl end
        end
        local ct = rawget(_G, "C_Traits")
        if ct and type(ct.GenerateInspectImportString) == "function" then
            local okS, imp = pcall(ct.GenerateInspectImportString, unit)
            if okS and type(imp) == "string" and imp ~= "" then
                -- a secret string must not reach SV or a string operation
                if not (canaccessvalue and not canaccessvalue(imp)) then
                    snapshot.imp = imp:sub(1, 120)
                end
            end
        end
        if Store(p.key, snapshot) then
            Counter("ok")
            -- Модель снимаем ПОСЛЕ записи: snapshot — тот же объект, что уже в
            -- записи, поэтому поздний ответ попадает в сохранённые данные.
            pcall(CaptureModelID, unit, snapshot)
            -- Отдать снапшот в peer-канал (экипировка + билд). Функция приходит
            -- из NearbySpy.lua инъекцией: этот файл не знает ни очередей, ни
            -- протокола, и при выключенном обмене её просто нет.
            if J.QueuePeerGear then pcall(J.QueuePeerGear, p.key, snapshot) end
        else
            Counter("noRecord")
        end
    end)
    if not ok then Err("inspectRead", err) end
    After(NextGap(), NextStep)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- reporting (/nspy gear)
-- ─────────────────────────────────────────────────────────────────────────────

function J.Report()
    local db = J.DB()
    local c = (db and db.debug and db.debug.inspectQueue) or {}
    local stored = 0
    if db and type(db.gearRing) == "table" then stored = #db.gearRing end
    local withImp = 0
    if db and type(db.players) == "table" then
        for _, e in pairs(db.players) do
            if type(e) == "table" and type(e.gear) == "table" and e.gear.imp then
                withImp = withImp + 1
            end
        end
    end
    J.Say(("gear: %s, queued=%d, in flight=%s, sent this session=%d/%d, snapshots=%d (with build: %d)")
        :format(J.Enabled() and "on" or "off", #queue,
            pending and ("yes (" .. tostring(pending.key) .. ")") or "no",
            sentThisSession, MAX_PER_SESSION, stored, withImp))
    J.Say(("gear counters: queued=%d sent=%d ok=%d empty=%d timeout=%d cannot=%d gone=%d relocated=%d lostAfterEvent=%d expired=%d cooldown=%d full=%d stale=%d cap=%d/%d userInspect=%d userPause=%d")
        :format(c.queued or 0, c.sent or 0, c.ok or 0, c.emptySlots or 0, c.timeout or 0,
            c.skipCannot or 0, c.skipGone or 0,
            (c.relocated or 0) + (c.relocatedOnRead or 0), c.lostAfterEvent or 0,
            c.expired or 0, c.skipCooldown or 0, c.droppedFull or 0, c.staleEvent or 0,
            (c.sessionFull or 0) + (c.sessionDrain or 0), MAX_PER_SESSION,
            c.userInspect or 0, c.skipUserInspect or 0))
    -- The number that matters: how many answers turned into a stored snapshot.
    -- A low ratio means the queue is chasing players who are already gone.
    if (c.sent or 0) > 0 then
        J.Say(("gear efficiency (this session): %d of %d requests stored (%.0f%%)")
            :format(c.ok or 0, c.sent or 0, 100 * (c.ok or 0) / (c.sent or 1)))
    end
    local t = (db and db.debug and db.debug.inspectTotal) or {}
    if (t.sent or 0) > 0 then
        J.Say(("gear totals (all sessions): stored=%d sent=%d")
            :format(t.ok or 0, t.sent or 0))
    end
    -- Диагностика приоритета пользователя: видно, ЧИТАЕТСЯ ли окно осмотра в
    -- этом клиенте (в современном оно подгружается лениво и до первого
    -- открытия отсутствует — тогда работает только пауза после чужого вызова).
    local frame = rawget(_G, "InspectFrame")
    J.Say(("inspect window: %s"):format(
        not frame and "frame not loaded yet"
        or (InspectWindowOpen() and "open (background paused)" or "closed")))
    -- Отдельная строка: сколько раз игрок открывал осмотр и сколько его
    -- запросов пришлось повторять, потому что наш занимал единственный слот.
    J.Say(("user inspect: yours=%d clean=%d yielded=%d recovered=%d retries=%d gaveup=%d cannot=%d gone=%d dropped=%d deferTarget=%d slow=%s")
        :format(c.userInspect or 0, c.userInspectClean or 0, c.yieldToUser or 0,
            c.userInspectOk or 0, c.userRetried or 0, c.userRetryGaveUp or 0,
            c.userRetryCannot or 0, c.userRetryGone or 0, c.userRetryDropped or 0,
            c.deferTarget or 0,
            (slowUntil and time() < slowUntil) and "yes" or "no"))
end

function J.Toggle(on)
    local db = J.DB()
    if not db then return end
    if on == nil then on = db.gearOff and true or false end
    db.gearOff = (not on) or nil
    J.Say("gear: " .. (J.Enabled() and "on" or "off"))
end

function J.Counters()
    local db = J.DB()
    return (db and db.debug and db.debug.inspectQueue) or {}, sentThisSession
end

-- ─────────────────────────────────────────────────────────────────────────────
-- events
-- ─────────────────────────────────────────────────────────────────────────────

-- Приоритет пользователя над фоном.
--
-- У клиента ОДИН инспект за раз. Поэтому клик «Осмотреть» отвергается, если в
-- этот момент в полёте наш фоновый запрос: окно остаётся пустым или не
-- открывается вовсе (жалоба владельца 01.12.2026). Наш запрос дешёвый и
-- повторяемый, пользовательский — нет, значит уступаем: снимаем свой pending,
-- замедляем фон на минуту и ПОВТОРЯЕМ запрос пользователя сами.
local SendUserRetryNow  -- forward: его зовут и таймер, и событие INSPECT_READY
local ScheduleUserRetry -- forward: StartUserInspect зовёт его до определения

local function StartUserInspect(unit)
    -- guid берём только если значение читаемо: в этом клиенте API отдаёт
    -- «secret values», и сравнение с таким значением бросает ошибку.
    local guid
    local okG, g = pcall(UnitGUID, unit)
    if okG and type(g) == "string" and (not canaccessvalue or canaccessvalue(g)) then
        guid = g
    end
    -- waitRelease: ждём, пока клиент отпустит НАШ снятый запрос, и повторяем
    -- сразу по событию. Это и есть устранение задержки: таймер ждал фикс. 1 с
    -- независимо от того, когда освободился слот (в игре окно открывалось
    -- «с запаздыванием», 01.12.2026).
    userRetry = { unit = unit, guid = guid, idx = 1, gen = 1, waitRelease = true }
    ScheduleUserRetry()
end

-- Один повтор запроса пользователя. Возвращает true, если запрос ушёл.
function SendUserRetryNow()
    if not userRetry then return false end
    local unit = userRetry.unit
    local okExists, exists = pcall(UnitExists, unit)
    if not okExists or not exists then
        Counter("userRetryGone")
        userRetry = nil
        return false
    end
    local okCan, can = pcall(CanInspect, unit, true)
    if not okCan or not can then
        Counter("userRetryCannot")
        userRetry = nil
        return false
    end
    ourNotify = true
    local okN = pcall(NotifyInspect, unit)
    ourNotify = nil
    if not okN then return false end
    lastOurNotify = time()
    Counter("userRetried")
    holdUntil = time() + USER_HOLD
    return true
end

-- Задержка перед проверкой «повтор нужен?». Клиент выкладывает данные инспекта
-- не в том же кадре, в котором пришло событие: проверять сразу — значит послать
-- повтор поверх УСПЕШНОГО клика, и окно откроется с пустыми слотами (жалоба
-- владельца 01.12.2026: «окно открылось, но вещи не прогрузились»).
local RETRY_GRACE = 0.3

-- Удался ли инспект пользователя. Решает НЕ видимость окна, а читаемость
-- данных: если по слотам юнита приходят ID, окно заполнится само, и повтор
-- только испортит. Окно проверяем тоже — оно бывает открыто раньше данных.
local function UserInspectReady()
    if not userRetry then return false end
    if InspectWindowOpen() then return true end
    local unit = userRetry.unit
    local okE, exists = pcall(UnitExists, unit)
    if not okE or not exists then return false end
    for slot = SLOT_FIRST, SLOT_LAST do
        local ok, id = pcall(GetInventoryItemID, unit, slot)
        if ok and type(id) == "number" and id > 0 then return true end
    end
    return false
end

-- Повтор после того, как клиент отпустил НАШ снятый запрос (пришёл
-- INSPECT_READY). Ждём RETRY_GRACE, чтобы не спутать с успешным кликом.
function FastUserRetry()
    if not userRetry or not userRetry.waitRelease then return end
    userRetry.waitRelease = false
    local gen = userRetry.gen or 1
    After(RETRY_GRACE, function()
        if not userRetry or (userRetry.gen or 1) ~= gen then return end
        if UserInspectReady() then
            userRetry = nil
            Counter("userInspectOk")
            return
        end
        if not SendUserRetryNow() then return end
        -- Слот занят нашим повтором: старые таймеры гасим генерацией, иначе они
        -- отправят ещё запрос поверх открытого окна.
        userRetry.gen = gen + 1
        ScheduleUserRetry()
    end)
end

function ScheduleUserRetry()
    if not userRetry then return end
    local idx = userRetry.idx or 1
    if idx > #USER_RETRY_DELAYS then
        Counter("userRetryGaveUp")
        userRetry = nil
        return
    end
    userRetry.idx = idx + 1
    local gen = userRetry.gen or 1
    After(USER_RETRY_DELAYS[idx], function()
        if not userRetry or (userRetry.gen or 1) ~= gen then return end
        -- Данные пришли (или окно открыто) — всё, повторов больше не нужно.
        if UserInspectReady() then
            userRetry = nil
            Counter("userInspectOk")
            return
        end
        userRetry.waitRelease = false
        if not SendUserRetryNow() then return end
        ScheduleUserRetry()
    end)
end

local function HookUserInspect()
    if type(hooksecurefunc) ~= "function" then return end
    if type(rawget(_G, "NotifyInspect")) ~= "function" then return end
    local ok = pcall(hooksecurefunc, "NotifyInspect", function(unit)
        -- наш собственный вызов приходит сюда же: hooksecurefunc стреляет
        -- синхронно внутри pcall, пока флаг поднят
        if ourNotify then return end
        holdUntil = time() + USER_HOLD
        slowUntil = time() + SLOW_HOLD
        Counter("userInspect")
        if ClientBusy() then
            -- Инспект-слот занят нашим запросом (в полёте ИЛИ ещё не отпущен
            -- клиентом) — вероятная причина отказа. pending снимаем, чтобы
            -- ответ не приписался к нам и не поехал в базу как «снимок
            -- игрока», и повторяем запрос игрока сами.
            if pending then
                pending = nil
                After(0.1, NextStep)
            end
            Counter("yieldToUser")
            Diag(("user click on %s, our request %s s ago, in flight %s")
                :format(tostring(unit),
                    lastOurNotify and tostring(time() - lastOurNotify) or "none",
                    pending and "yes" or "no"))
            StartUserInspect(unit)
        else
            Counter("userInspectClean")
        end
    end)
    if not ok then Counter("hookFailed") end
end
HookUserInspect()

if CreateFrame then
    local f = CreateFrame("Frame")
    f:RegisterEvent("INSPECT_READY")
    f:SetScript("OnEvent", function(_, event, arg1)
        if event ~= "INSPECT_READY" then return end
        local ok, err = pcall(J.OnInspectReady, arg1)
        if not ok then Err("inspectEvent", err) end
        -- Клиент только что отпустил слот. Повторяем НЕМЕДЛЕННО, а не по
        -- таймеру: именно таймер давал ту самую задержку открытия окна
        -- (проверка в игре 01.12.2026). Успех проверяется по открытому окну.
        local okFast, errFast = pcall(FastUserRetry)
        if not okFast then Err("inspectFastRetry", errFast) end
    end)
end

return J
