--[[
    NearbySpy 1.7.10
    Records players near you into SavedVariables (NearbySpy.lua).

    Data sources — passive, main mode (no user action required):
      - target, focus, mouseover (UPDATE_MOUSEOVER_UNIT);
      - nameplate1..nameplate40 (NAME_PLATE_UNIT_ADDED + 2 sec tick) — in the
        beta nameplates are silent (lastPlates=0), kept in case they get enabled;
      - party/raid (GROUP_ROSTER_UPDATE);
      - guild roster (GUILD_ROSTER_UPDATE) — level/class/zone of all guildmates;
      - combat log (COMBAT_LOG_EVENT_UNFILTERED) — name+class+race by GUID, 2 min dedup;
      - chat (CHAT_MSG_SAY/YELL/CHANNEL) — only the speaker's name (class/level
        unknown → empty fields are not passed), source='chat': city channels
        show players that nameplate scans and rosters never reach;
      - /who — ASSISTED manual mode /nspy suggest: since build 1.60.1.70291 the
        server answers only a hardware click (hardware gate in C++, programmatic
        who is dead), so the addon types the query into the box and the user
        clicks the search button;
      - /who via chat is blocked by the client (ADDON_ACTION_BLOCKED on SendWho);
        the key stays "the user clicks the magnifier" — assisted mode only.
    Commands: /nearbyspy (or /nspy) — window with the list; suggest/who/
              whoclass/whorace — assisted /who (you click the search button),
              who speed — surface layer: level bands of 10 from the top, a band
              that hits the 50-row cap expands into classes, then into races
              (~20-30 queries instead of ~110; capping is by design),
              count | announce | debug | peer | reset | world (world data
              counters)

]]

local ADDON_NAME = ...











-- ============ UI localization (enUS fallback, ruRU, zhCN) ============
-- Only user-facing strings (P/windows). Debug D() messages and
-- FinishZoneScan reasons are technical — kept in English outside the table.
-- UI localization table lives in NearbySpy_Locale.lua (loaded first via the
-- TOC): the main chunk was one top-level local away from the Lua 5.1 limit
-- of 200, and every new UI feature needs a local of its own.
local LOCALE = NSP_LOCALE or {}
local function L(key)
    -- settings override (db.locale) beats the client locale; NearbySpy is the
    -- SV global, nil until ADDON_LOADED — early L() calls just use the client
    local ov = (type(NearbySpy) == "table") and NearbySpy.locale or nil
    local t = (ov and LOCALE[ov]) or LOCALE[GetLocale()] or LOCALE.enUS
    return t[key] or LOCALE.enUS[key] or key
end

local newThisSession = 0
local whoScan = nil           -- active layered scan {zone, sent, results, added, current, suggest}
local whoQueue = {}           -- queue of ranges {lo, hi}
local SaveScanState           -- forward: the scan queue is mirrored into SV (defined below)

local GetDB   -- forward: P's body writes the ring into db through this reference

local function P(msg)
    -- timestamp on every line (08.10): without time in the ring you can't
    -- tell an instant reply from a server cooldown
    local stamped = ("[%s] %s"):format(date("%H:%M:%S"), tostring(msg))
    print(NSP_CONST.PREFIX .. stamped)
    -- duplicate prints into a SavedVariables ring (last 200 lines): the chat
    -- cache is empty, command output is read after logout straight from SV
    local ok, db2 = pcall(GetDB)
    if ok and type(db2) == "table" and type(db2.debug) == "table" then
        local ring = db2.debug.printRing
        if type(ring) ~= "table" then ring = {}; db2.debug.printRing = ring end
        ring[#ring + 1] = NspCut(stamped, 500)
        if #ring > 200 then table.remove(ring, 1) end
    end
end

GetDB = function()
    if type(NearbySpy) ~= "table" then
        NearbySpy = { players = {}, announce = false, created = time() }
    end
    if type(NearbySpy.players) ~= "table" then
        NearbySpy.players = {}
    end
    if type(NearbySpy.debug) ~= "table" then
        NearbySpy.debug = {}
    end
    -- peer sharing is ON by default for new/untouched installs (18.10.2026);
    -- an explicit "/nspy peer off" (false) is respected, nil means "never set"
    if NearbySpy.peerEnabled == nil then
        NearbySpy.peerEnabled = true
    end
    -- Accept records from other realms of the cluster (the channel is shared).
    -- On by default: the whole point of the channel is coverage. Turning it off
    -- drops foreign packets AND hides already-stored foreign rows.
    if NearbySpy.peerAllRealms == nil then
        NearbySpy.peerAllRealms = true
    end
    -- Retention: записи игроков старше срока удаляются при входе в игру и при
    -- выходе. Настройка живёт в SavedVariables, поэтому работает и после
    -- /reload. nil = «не настраивали» → берём умолчание из NSP_CONST;
    -- 0 = чистка явно выключена (/nspy retain off) и умолчание НЕ возвращается.
    if NearbySpy.retainDays == nil then
        NearbySpy.retainDays = (type(NSP_CONST) == "table" and NSP_CONST.RETAIN_DAYS) or 7
    end
    -- Позиционная схема: метатаблица НЕ сохраняется в SavedVariables, поэтому
    -- после загрузки записи приходят голыми массивами и p.name вернёт nil.
    -- Проход обязан идти ЗДЕСЬ, до любого кода ниже: миграция имён читает
    -- p.name/p.realm и, не найдя их, выбросила бы все записи как «unusable».
    -- Защёлка в памяти (не в SV) — GetDB зовут на каждое событие, а проход по
    -- десяткам тысяч записей нужен один раз за сессию.
    if not NSP_REC.ready then
        NSP_REC.ready = true
        if type(NspMigrateRecords) == "function" then
            local okM, conv, att = pcall(NspMigrateRecords, NearbySpy)
            if not okM then
                NSP_REC.ready = false      -- повторим на следующем вызове
                NearbySpy.debug = NearbySpy.debug or {}
                NearbySpy.debug.recMigrateErr = tostring(conv)
            elseif (tonumber(conv) or 0) + (tonumber(att) or 0) > 0 then
                NearbySpy.debug = NearbySpy.debug or {}
                NearbySpy.debug.recMigrated = (NearbySpy.debug.recMigrated or 0) + (tonumber(conv) or 0)
            end
        end
    end
    local db = NearbySpy
    -- game tag for the site (14.10.2026): retail / classic_era / forever.
    -- GetBuildInfo: 1.60.x — Forever beta; other 1.x — classic live;
    -- >=11 — retail. Written once; no API → skip (the site fills in
    -- the default forever itself).
    -- realm: the world tag for the site's world directory (vendors, fishing).
    -- The file is account-level, so this is the realm of the LAST character
    -- played — that is exactly the realm the world data of this session came
    -- from. Player records carry their own realm, so they never rely on this.
    if not db.realm then
        local r = GetRealmName and GetRealmName() or nil
        if type(r) ~= "string" or r == "" then
            -- GetRealmName() в Forever отдаёт пустую строку ВСЕГДА — пробуем
            -- остальные клиентские API (см. NspAutoRealm). Значение проходит
            -- сверку по списку миров из снимка сайта, поэтому это не догадка.
            if type(NspAutoRealm) == "function" then
                local okA, a = pcall(NspAutoRealm)
                if okA and type(a) == "string" and a ~= "" then r = a end
            end
        end
        if type(r) == "string" and r ~= "" then db.realm = r end
    end
    if not db.game then
        local v = GetBuildInfo and GetBuildInfo() or ""
        local major = tonumber(tostring(v):match("^(%d+)")) or 0
        local minor = tonumber(tostring(v):match("^%d+%.(%d+)")) or 0
        if major >= 11 then
            db.game = "retail"
        elseif major == 1 and minor >= 60 then
            db.game = "forever"
        elseif major >= 1 then
            db.game = "classic_era"
        end
    end
    -- one-time migration: merge two-word Camelot names split by the old
    -- parsing (the surname landed in realm), + replace realm with the real one
    if not db.migratedNames then
        local realRealm = GetRealmName()
        if realRealm and realRealm ~= "" then
            db.migratedNames = true
            local merged = {}
            for _, p in pairs(db.players) do
                if type(p) == "table" and p.name and p.name ~= "" then
                    -- A surname landed in realm only via unit-ish sources
                    -- (UnitName's second return). Chat records may carry a
                    -- genuine foreign realm ("Name-Realm") — never merge or
                    -- rewrite those.
                    local foreignSource = (p.source == "chat" or p.source == "peer")
                    if p.realm and p.realm ~= "" and p.realm ~= "?"
                        and p.realm ~= realRealm and not foreignSource
                        and not p.name:find(" ") then
                        -- surname got stuck in realm — move it back into the name
                        p.name = p.name .. " " .. p.realm
                        p.realm = realRealm
                    elseif not p.realm or p.realm == "" or p.realm == "?" then
                        p.realm = realRealm
                    end
                    local nk = p.name .. "-" .. p.realm
                    local ex = merged[nk]
                    if ex then
                        ex.count = (ex.count or 1) + (p.count or 1)
                        if (p.firstSeen or math.huge) < (ex.firstSeen or math.huge) then
                            ex.firstSeen = p.firstSeen
                        end
                        ex.lastSeen = math.max(ex.lastSeen or 0, p.lastSeen or 0)
                        for _, f in ipairs({"class", "race", "faction", "zone", "zoneId"}) do
                            if (ex[f] == nil or ex[f] == "") and p[f] ~= nil and p[f] ~= "" then
                                ex[f] = p[f]
                            end
                        end
                    else
                        merged[nk] = p
                    end
                else
                    -- unusable record (no name): drop it, keep a counter
                    db.debug.migrationDropped = (db.debug.migrationDropped or 0) + 1
                end
            end
            db.players = merged
        end
    end
    -- Чистка мусора в поле расы (15.11.2026): 384 записи с именем зоны вместо
    -- расы. Глобал может быть ещё не объявлен, если GetDB позвали во время
    -- загрузки файла — проверка на nil это покрывает.
    if NspMigrateRaces then NspMigrateRaces(db) end
    -- Мир у записей без него (22.11.2026). Глобал объявлен ниже по файлу —
    -- проверка на nil покрывает вызов во время загрузки.
    if NspMigrateRealms then NspMigrateRealms(db) end
    -- Проба-диагностика из SV (23.11.2026). Глобал объявлен ниже по файлу —
    -- проверка на nil покрывает вызов во время загрузки.
    if NspPruneDebug then NspPruneDebug(db) end
    -- Снимок ошибок от исправленных багов (04.12.2026). Стоит ПОСЛЕ prune: тот
    -- мог обнулить db.debug целиком, и чистить было бы нечего.
    if NspClearStaleErrors then NspClearStaleErrors(db) end
    -- След снятой пробы (верхний уровень SV) и приведение zoneId к тексту зоны
    -- (25.11.2026). Глобал объявлен ниже по файлу — проверка на nil покрывает
    -- вызов во время загрузки.
    if NspFixZoneIds then NspFixZoneIds(db) end
    return db
end

-- Keep a bounded sample of Blizzard HC broadcasts for future parsing.
-- This is not a death database: older messages are dropped after 200 entries.
local function RecordHardcoreDeath(message)
    if type(message) ~= "string" or (canaccessvalue and not canaccessvalue(message)) then return end
    if message == "" then return end
    local db = GetDB()
    db.debug.hardcoreDeathCount = (db.debug.hardcoreDeathCount or 0) + 1
    local samples = db.debug.hardcoreDeathSamples
    if type(samples) ~= "table" then samples = {}; db.debug.hardcoreDeathSamples = samples end
    samples[#samples + 1] = { at = time(), realm = GetRealmName(), message = NspCut(message, 500) }
    if #samples > 200 then table.remove(samples, 1) end
end

-- ring without chat (digests every 5 min — don't spam the player)
local function R(msg)
    local ok, db2 = pcall(GetDB)
    if ok and type(db2) == "table" and type(db2.debug) == "table" then
        local ring = db2.debug.printRing
        if type(ring) ~= "table" then ring = {}; db2.debug.printRing = ring end
        ring[#ring + 1] = NspCut(("[%s] %s"):format(date("%H:%M:%S"), tostring(msg)), 500)
        if #ring > 200 then table.remove(ring, 1) end
    end
end

-- LOG (debug mode): always to the SV ring, to chat ONLY when
-- db.debugMode is on (/nspy debug). With debug off the addon is "stealthy":
-- chat shows only command replies, announcements and errors; technical lines
-- (scan progress, digests, gate blocks) are read from the ring after logout.
local function D(msg)
    local ok, db2 = pcall(GetDB)
    if ok and type(db2) == "table" and db2.debugMode then
        P(msg)   -- P prints to chat and duplicates into the ring
    else
        R(msg)   -- quiet: ring only
    end
end

-- first error per source goes to debug (pcall used to swallow it silently, 1.5.1)
-- ⚠️ 15.11.2026: запись в err делалась ТОЛЬКО если для источника ещё нет строки —
-- одна старая ошибка навсегда прятала все последующие («в логе была ошибка»
-- превращалось в недоказуемое: err.chat держал запись от 09.11, а новая ошибка
-- того же источника не попадала никуда). Теперь СЧЁТЧИК и ПОСЛЕДНЯЯ строка
-- обновляются всегда, err[src] остаётся первой за всё время для истории, а в
-- кольцо пишется не чаще раза в минуту на источник, чтобы поток ошибок не
-- вытеснял из кольца остальное.
local function DbgErr(src, err)
    local ok, db = pcall(GetDB)
    if not ok or type(db) ~= "table" or type(db.debug) ~= "table" then return end
    local now = time()
    local text = tostring(err):sub(1, 200)
    db.debug.err = db.debug.err or {}
    db.debug.errAt = db.debug.errAt or {}
    db.debug.errCount = db.debug.errCount or {}
    db.debug.errLast = db.debug.errLast or {}
    db.debug.errCount[src] = (db.debug.errCount[src] or 0) + 1
    db.debug.errLast[src] = text
    local prev = db.debug.errAt[src]
    db.debug.errAt[src] = now
    if not db.debug.err[src] then db.debug.err[src] = text end
    if not prev or now - prev > 60 then
        D(("DEBUG error [%s] #%d: %s"):format(src, db.debug.errCount[src], text:sub(1, 120)))
    end
end

-- Последнее НЕПУСТОЕ имя мира, увиденное в этой сессии (или взятое из SV).
-- GetRealmName() в клиенте Forever иногда возвращает "" — и `GetRealmName() or "?"`
-- этого не ловит, потому что пустая строка в Lua истинна. Живой SV 22.11.2026:
-- 729 записей с ключом "Имя-" и realm="" (628 из них снимались инспектом), и
-- 54 имени задвоены — одна строка с пустым миром, другая с настоящим. Отсюда же
-- шли битые peer-пакеты "G7;f;;Имя;…", которые отбивал каждый получатель.
NSP_REALM_LAST = nil
NSP_REALM_AUTO = nil   -- автоопределение за сессию (false = пробовали, не вышло)
local function PlayerRealm()
    -- Camelot: two-word names — UnitName returns the SURNAME as the
    -- "realm", so the real realm is taken only from GetRealmName().
    local r = GetRealmName()
    if type(r) == "string" and r ~= "" then
        NSP_REALM_LAST = r
        return r
    end
    -- Клиент ответил пусто: держимся за последнее известное значение, затем за
    -- мир из SV (account-level, пишется при первом успешном чтении).
    if NSP_REALM_LAST then return NSP_REALM_LAST end
    local ok, db = pcall(GetDB)
    if ok and type(db) == "table" then
        if type(db.realm) == "string" and db.realm ~= "" then
            NSP_REALM_LAST = db.realm
            return db.realm
        end
        -- Мир в ОТДЕЛЬНОМ файле (30.11.2026). База могла погибнуть целиком (так
        -- вышло 29.11: переполнение констант унесло и записи, и мир), а кэш в
        -- своём файле это переживает. Читаем ДО автоопределения: если мир уже
        -- известен, перебирать API незачем.
        if type(NspRealmCacheSync) == "function" then
            local okC, cached = pcall(NspRealmCacheSync, db)
            if okC and type(cached) == "string" and cached ~= "" then
                NSP_REALM_LAST = cached
                return cached
            end
        end
        -- ⚠️ GetRealmName() в клиенте Forever возвращает "" ВСЕГДА (30.11.2026):
        -- живые данные — db.realm не появился ни за одну сессию, 5552 записи из
        -- 10142 лежали с realm="?", в т.ч. ВСЕ свои встречи (unit/guild/chat).
        -- Поэтому пробуем остальные клиентские API — один раз за сессию — и
        -- принимаем ответ, только если он совпал с именем мира из снимка сайта.
        -- Без этой сверки автоопределение было бы догадкой: подставленный наугад
        -- мир ломает и ключи записей, и выгрузку на сайт.
        if NSP_REALM_AUTO == nil then
            local okA, a = pcall(function()
                return (type(NspAutoRealm) == "function") and NspAutoRealm() or nil
            end)
            NSP_REALM_AUTO = (okA and type(a) == "string" and a ~= "") and a or false
            -- Найденный мир сразу пишем в базу: иначе каждая сессия начиналась бы
            -- с перебора заново, а записи успевали бы получить ключ "Имя-?".
            if NSP_REALM_AUTO then
                local prev = db.realm
                db.realm = NSP_REALM_AUTO
                db.debug = db.debug or {}
                db.debug.realmAuto = NSP_REALM_AUTO
                -- Мир в отдельный файл (30.11.2026): найденное значение должно
                -- пережить гибель базы, иначе история повторится.
                if type(NspRealmCacheWrite) == "function" then
                    pcall(NspRealmCacheWrite, NSP_REALM_AUTO)
                end
                -- Записи, накопленные с ключом "Имя-?", надо переложить на новый
                -- ключ ОДИН раз, иначе автоопределение починит только новые
                -- встречи, а старые навсегда останутся без мира. Порог защищает
                -- от повторной работы на каждой сессии.
                if (prev == nil or prev == "" or prev == "?")
                    and db.realmFixed ~= true
                    and type(NspSetRealm) == "function" then
                    pcall(NspSetRealm, db, NSP_REALM_AUTO)
                end
            end
        end
        -- Не нашли сразу — данные Battle.net приходят асинхронно, поэтому
        -- повторяем несколько раз после входа (30.11.2026).
        if not NSP_REALM_AUTO and type(NspRealmAutoRetry) == "function" then
            pcall(NspRealmAutoRetry, db)
        end
        if NSP_REALM_AUTO then
            NSP_REALM_LAST = NSP_REALM_AUTO
            return NSP_REALM_AUTO
        end
    end
    -- "?" — честное «не знаю»: запись с таким миром не станет ключом "Имя-".
    return "?"
end

-- zone by player name (another unit in the beta returns mapID=0, zone name unavailable)
--
-- GetRealZoneText, а не GetZoneText: GetZoneText отдаёт ПОДзону («Тихий Омут»,
-- «Ферма Гаррена»), а PlayerZoneId() — зону (GetBestMapForUnit). Из-за этого
-- текст и id в одной записи описывали разное, и обратный поиск по имени не
-- находил id. В живом SV до правки: zoneId=1420 соседствовал с текстами
-- «Тирисфальские леса» ×1732, «Тихий Омут» ×4, «Ферма Гаррена» ×3.
-- GetRealZoneText в клиенте есть (проверено пробой API: db.api.GetRealZoneText=1).
local function PlayerZone()
    local zone
    if GetRealZoneText then zone = GetRealZoneText() end
    if not zone or zone == "" then
        -- фолбэк: в другой сборке API может не быть, а зону терять нельзя
        zone = GetZoneText()
    end
    if zone == "" then zone = nil end
    return zone
end

-- approximate coordinates: player position (whoever is nearby is in the same zone)
local function PlayerXY()
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
    if not ok or not mapID then return nil, nil end
    local ok2, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
    if not ok2 or not pos then return nil, nil end
    local x, y = pos:GetXY()
    return x, y
end

-- uiMapID of the current zone — a number, identical in any client language
local function PlayerZoneId()
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
    if ok and mapID and mapID > 0 then return mapID end
    return nil
end

-- ── Словарь зон: имя (на языке клиента) <-> UiMap id ───────────────────────
-- Зачем: /who отдаёт зону ТЕКСТОМ на языке клиента и не даёт её id, поэтому id
-- был известен только для нашей собственной зоны (23.5% записей). В пакете зона
-- занимает ~26 байт текста против 4 у числа, и на приёме русский текст не
-- читается enUS-клиентом.
--
-- Клиент умеет C_Map.GetMapInfo(id) -> { name, mapType, mapID, parentMapID }.
-- Перебираем id один раз (лениво, при первом обращении) и строим обе карты.
-- Несуществующий id даёт nil — этот контракт использует сам клиент
-- (Blizzard_SharedMapDataProviders/VehicleDataProvider.lua: "if not mapInfo").
NSP_ZONE_BY_NAME = nil      -- имя -> id
NSP_ZONE_NAME_BY_ID = nil   -- id -> имя

-- Диапазон для поиска КОРНЕВЫХ карт. Обход дерева начинается с них, поэтому
-- скан здесь маленький и грубый — точность не нужна, лишние id просто не
-- ответят. Живой прогон 10.11.2026: ниже 1412 C_Map не отвечает вообще,
-- поэтому начинаем с 1000.
local ZONE_ROOT_FROM, ZONE_ROOT_TO = 1000, 6000
-- Порог «словарь полон». В базе 821 уникальная зона; при обходе дерева
-- ожидаем заметно больше. Ниже — пересканируем.
local ZONE_MAP_MIN = 400
local zoneMapLastScan = 0

-- ZonePreload — запросить загрузку карты. В C_Map карты грузятся по требованию
-- (Blizzard: RequestPreloadMap в Blizzard_WorldMap/MapTexturePreloader.lua), и
-- до запроса GetMapChildrenInfo может честно вернуть пусто — именно это мы и
-- наблюдали: roots=59, добавлено 58, поддеревья пустые.
local function ZonePreload(id)
    if C_Map and C_Map.RequestPreloadMap then
        pcall(C_Map.RequestPreloadMap, id)
    end
end

-- ZoneChildren — дети карты. Тип карты передаётся ЯВНО, как это делает сам
-- Blizzard (ZoneLabelDataProvider.lua: C_Map.GetMapChildrenInfo(mapID,
-- Enum.UIMapType.Zone)). С nil вместо типа клиент отдавал почти пустой список.
-- Пробуем несколько типов: поддерево может содержать зоны, пещеры и мир.
local ZONE_MAP_TYPES = nil   -- заполняется лениво из Enum
local function ZoneTypes()
    if ZONE_MAP_TYPES then return ZONE_MAP_TYPES end
    local t = {}
    local e = Enum and Enum.UIMapType
    if e then
        for _, key in ipairs({ "Cosmic", "World", "Continent", "Zone", "Dungeon",
                               "Micro", "Orphan" }) do
            if e[key] then t[#t + 1] = e[key] end
        end
    end
    -- без Enum — хотя бы nil (как было), чтобы поведение не пропало совсем
    if #t == 0 then t[1] = nil end
    ZONE_MAP_TYPES = t
    return t
end

local function ZoneChildren(id)
    if not (C_Map and C_Map.GetMapChildrenInfo) then return nil end
    local merged, seen = {}, {}
    local got = false
    for _, mapType in ipairs(ZoneTypes()) do
        local ok, children = pcall(C_Map.GetMapChildrenInfo, id, mapType, true)
        if ok and type(children) == "table" then
            for i = 1, #children do
                local c = children[i]
                local cid = type(c) == "table" and tonumber(c.mapID)
                if cid and not seen[cid] then
                    seen[cid] = true
                    merged[#merged + 1] = c
                    got = true
                end
            end
        end
    end
    return got and merged or nil
end

-- ZoneCollect — добавить карту и рекурсивно её детей в словари.
-- Дети берутся через ZoneChildren (явный тип карты + preload), потому что
-- запрос с nil вместо типа на этом клиенте отдавал пустое поддерево.
local function ZoneCollect(byName, byId, info, depth)
    if type(info) ~= "table" then return 0 end
    local id = tonumber(info.mapID)
    local name = info.name
    if not id or id <= 0 then return 0 end
    -- секретные строки (combat) не индексируем: они не читаются
    if canaccessvalue and type(name) == "string" and not canaccessvalue(name) then
        return 0
    end
    local added = 0
    if type(name) == "string" and name ~= "" then
        byId[id] = name
        local prev = byName[name]
        -- при дубле имени оставляем ЗОНУ (mapType == 3), а не континент
        if not prev or (info.mapType == 3) then
            byName[name] = id
        end
        added = added + 1
    end
    if depth < 12 then
        ZonePreload(id)
        local children = ZoneChildren(id)
        if children then
            for i = 1, #children do
                local child = children[i]
                if type(child) == "table" then
                    local cid = tonumber(child.mapID)
                    if cid and byId[cid] then
                        -- уже проиндексирован этим же обходом: имя обновляем,
                        -- дальше не спускаемся
                        if type(child.name) == "string" and child.name ~= "" then
                            local prev = byName[child.name]
                            if not prev or (child.mapType == 3) then
                                byName[child.name] = cid
                            end
                            byId[cid] = child.name
                            added = added + 1
                        end
                    else
                        added = added + ZoneCollect(byName, byId, child, depth + 1)
                    end
                end
            end
        end
    end
    return added
end

-- ZoneMapInit — построить словари обходом дерева карт.
-- Возвращает карты (пустые, если API нет).
function ZoneMapInit()
    if NSP_ZONE_BY_NAME then return NSP_ZONE_BY_NAME, NSP_ZONE_NAME_BY_ID end
    local byName, byId = {}, {}
    NSP_ZONE_BY_NAME, NSP_ZONE_NAME_BY_ID = byName, byId
    if not (C_Map and C_Map.GetMapInfo) then return byName, byId end
    local roots, found = 0, 0
    for id = ZONE_ROOT_FROM, ZONE_ROOT_TO do
        local ok, info = pcall(C_Map.GetMapInfo, id)
        if ok and type(info) == "table" and tonumber(info.mapID) then
            found = found + ZoneCollect(byName, byId, info, 1)
            roots = roots + 1
        end
    end
    local okDb, db = pcall(GetDB)
    if okDb and type(db) == "table" then
        db.debug = db.debug or {}
        -- Диагностика: сколько записей, сколько корней, какие типы карт
        -- запрашивались и есть ли они в клиенте — без этого не отличить
        -- «дерево пустое» от «Enum.UIMapType отсутствует».
        local ids, shown = {}, 0
        for id, name in pairs(byId) do
            shown = shown + 1
            if shown <= 40 then ids[#ids + 1] = tostring(id) .. "=" .. name end
        end
        table.sort(ids)
        local types = {}
        for _, v in ipairs(ZoneTypes()) do types[#types + 1] = tostring(v) end
        db.debug.zoneMap = {
            from = ZONE_ROOT_FROM, to = ZONE_ROOT_TO,
            found = found, roots = roots,
            hasPreload = (C_Map and C_Map.RequestPreloadMap) and true or false,
            hasEnum = (Enum and Enum.UIMapType) and true or false,
            types = types,
            sample = ids,
        }
    end
    return byName, byId
end

-- ZoneMapReady — словарь достаточно полон? На кастомном клиенте C_Map может
-- отдать данные не сразу после входа, поэтому первый обход способен собрать
-- огрызок. Если он подозрительно мал, разрешаем ПОВТОРНЫЙ обход.
function ZoneMapReady()
    ZoneMapInit()
    local n = 0
    for _ in pairs(NSP_ZONE_NAME_BY_ID or {}) do n = n + 1 end
    return n >= ZONE_MAP_MIN
end

function ZoneMapRefresh()
    -- Пересканируем ТОЛЬКО если словарь заведомо неполон.
    if ZoneMapReady() then return end
    local nowT = time()
    if nowT - zoneMapLastScan < 60 then return end
    zoneMapLastScan = nowT
    NSP_ZONE_BY_NAME, NSP_ZONE_NAME_BY_ID = nil, nil
    ZoneMapInit()
end

-- ZoneIdByName — id по тексту зоны из /who. nil, если зоны нет ни в словаре
-- клиента, ни во вшитой таблице (тогда вызывающий шлёт текст, как раньше, —
-- молча терять зону нельзя).
--
-- Порядок источников важен:
--   1) словарь клиента (C_Map) — «своё» написание в текущем языке, точнее
--      всего; но он КУЦЫЙ: 117 карт против 821 зоны в базе, потому что отдаёт
--      только уже загруженные карты, а обход дерева на этом клиенте не работает;
--   2) NSP_ZONE_BY_NAME — вшитая таблица из DB2 ТОЧНОГО билда (7749 имён в 10
--      локалях, генерируется scripts/gen_zones.py). Она разрешает 1131 название
--      из 1189 в живом SV, поднимая покрытие zoneId с 82% до 97%.
-- Таблица необязательна: без файла аддон работает как раньше (pcall-гейт).
function ZoneIdByName(name)
    if type(name) ~= "string" or name == "" then return nil end
    ZoneMapRefresh()          -- если прошлый обход собрал огрызок — попробуем ещё
    local byName = ZoneMapInit()
    local hit = byName[name]
    if hit then return hit end
    local t = NSP_ZONE_TABLE
    if type(t) == "table" then
        -- ключи в таблице в нижнем регистре; string.lower в Lua 5.1 работает
        -- по байтам и для UTF-8 безопасен (меняет только ASCII-регистр),
        -- поэтому русские/немецкие имена остаются нетронутыми.
        local key = name:lower()
        local exact = t[key]
        if exact then return exact end
        -- лишние пробелы по краям в /who случаются редко, но стоят дешевле
        -- одного потерянного zoneId
        local trimmed = key:match("^%s*(.-)%s*$")
        if trimmed and trimmed ~= key then
            local v = t[trimmed]
            if v then return v end
        end
    end
    return nil
end

-- ZoneNameById — имя зоны на языке ТЕКУЩЕГО клиента по id из пакета.
-- Словарь тут не обязателен: достаточно одного C_Map.GetMapInfo, поэтому
-- при отсутствии словаря всё равно отвечаем.
function ZoneNameById(id)
    local n = tonumber(id)
    if not n or n <= 0 then return nil end
    -- Сначала прямой запрос: он не требует обхода и работает всегда.
    if C_Map and C_Map.GetMapInfo then
        local ok, info = pcall(C_Map.GetMapInfo, n)
        -- Гейт секретной строки идёт ПЕРЕД `info.name ~= ""`: сравнение с
        -- пустой строкой — строковая операция и на секретном значении бросает
        -- (тот же класс дефекта, что был в обработчике чата).
        if ok and type(info) == "table" and type(info.name) == "string" then
            local secret = canaccessvalue and not canaccessvalue(info.name)
            if not secret and info.name ~= "" then return info.name end
        end
    end
    local _, byId = ZoneMapInit()
    return byId[n]
end

local function Round4(v)
    if type(v) ~= "number" then return nil end
    return math.floor(v * 10000 + 0.5) / 10000
end

-- ZoneDisplay — имя зоны В ЯЗЫКЕ ТЕКУЩЕГО КЛИЕНТА.
--
-- Записи накапливаются годами: у встречи, снятой на русском клиенте, в слоте
-- zone лежит «Нагорье Арати», у немецкой — «Arathihochland», у англоязычной
-- приёма из канала — что-то третье. В окне это выглядело смешанным набором
-- языков. uiMapID одинаков в любой локали, поэтому имя берём по нему:
-- C_Map.GetMapInfo(id).name клиент отдаёт уже на своём языке (проверено на
-- deDE: 1417→Arathihochland, 1429→Wald von Elwynn).
--
-- Фолбэк на сохранённый текст обязателен:
--   • zoneId есть у 82% записей базы (замер по живому SV 24.11.2026);
--   • у записи из канала зоны нет вовсе — честно покажем «?».
-- Глобальная функция, а не local: главный чанк на 197 локалах из 200 у Lua 5.1.
function ZoneDisplay(zoneId, zoneText)
    local n = tonumber(zoneId)
    if n and n > 0 then
        local name = ZoneNameById(n)
        if name and name ~= "" then return name end
    end
    if type(zoneText) == "string" and zoneText ~= "" and zoneText ~= "?" then
        return zoneText
    end
    return "?"
end

-- NspResolveZoneId — досстановить zoneId по тексту зоны в записи.
--
-- ⚠️ ПЕРЕХОДНЫЙ МЕХАНИЗМ (решение пользователя 24.11.2026): «пока оставим на
-- переходный период, потом будем убирать». Убирать, когда в базе не останется
-- записей без zoneId от старых клиентов — то есть после того, как парк
-- обновится на версию, которая id шлёт всегда.
--
-- Зачем нужен сейчас: зона приходит текстом из трёх путей, где id взять негде —
--   • peer-пакет с zoneId=0 (пир не знал id и прислал имя в хвосте);
--   • chat (спикер в чате: ни зоны, ни id — зона появляется позже из другого
--     источника, а id при этом никто не проставлял);
--   • записи, сделанные ДО появления таблицы: у них в SV только название
--     («Тирисфальские леса») и zoneId = false.
-- Досстановленный id — второсортный по сравнению с наблюдённым: он выведен из
-- текста, а не пришёл от клиента. Поэтому здесь существующий id не трогается,
-- а в peer-сравнении (UpsertPlayer) такой id уже не даёт отправить пустое
-- обновление — см. блок «смена зоны решается по ID». Исключение — случай,
-- когда ТЕКСТ зоны обновился, а id от источника не пришёл: там id
-- пересчитывается и перезаписывается (см. UpsertPlayer и NspFixZoneIds).
--
-- Счётчик, по которому видно, что механизм отработал своё: db.debug.zoneResolved.
-- Когда он перестанет расти между сессиями — переходный период закончен.
function NspResolveZoneId(entry)
    if type(entry) ~= "table" then return end
    local zid = entry.zoneId
    if zid and zid ~= 0 then return end          -- id уже есть — не трогаем
    local zone = entry.zone
    if type(zone) ~= "string" or zone == "" or zone == "?" then return end
    local resolved = ZoneIdByName(zone)
    if resolved and resolved > 0 then
        entry.zoneId = resolved
        local db = GetDB and GetDB()
        if type(db) == "table" then
            db.debug = db.debug or {}
            db.debug.zoneResolved = (db.debug.zoneResolved or 0) + 1
        end
    end
end

-- Версия разового прохода «zoneId по тексту зоны» (25.11.2026).
NSP_ZONE_FIX_VERSION = 1

-- NspFixZoneIds — привести zoneId записи в соответствие с её текстом зоны.
--
-- БАГ, ради которого написан (живой SavedVariables 25.11.2026): у 361 записи
-- из 59 375 текст описывал одну зону, а zoneId — другую. Причина в
-- UpsertPlayer: ростер гильдии отдаёт зону ТЕКСТОМ и вообще без id
-- (HandleGuildRoster), /who до появления вшитой таблицы резолвил не всякое
-- имя — текст обновлялся, а id оставался от прежнего наблюдения. До 1.6.3
-- этого не было видно (окно показывало текст), после перехода на
-- ZoneDisplay(id) стало видно: игрок в Штормграде показывался под чужим id,
-- и на сайт уходил неверный zoneId.
--
-- Решение всегда в пользу ТЕКСТА: он пишется при каждом наблюдении, а id —
-- только когда источник его прислал. Тем же проходом досстанавливается id у
-- записей, которые его так и не получили (это разовый NspResolveZoneId по
-- всей базе, а не по одной встрече).
--
-- Разовость — по флагу db.zoneIdFixed: гонять 59 тыс. записей на каждом входе
-- не нужно, а новые расхождения закрывает сам UpsertPlayer.
function NspFixZoneIds(db)
    if type(db) ~= "table" then return end
    -- След снятой API-пробы (NearbySpy_Probe.lua удалён 23.11.2026): в коде
    -- этих ключей нет, а в SV они лежали с 08.11 — ~130 КБ неймспейсов и
    -- образцов торговцев. NspPruneDebug чистит только db.debug, верхний
    -- уровень оставался нетронутым.
    if db.probe ~= nil or db.probeOn ~= nil then
        db.probe, db.probeOn = nil, nil
        db.debug = db.debug or {}
        db.debug.probePruned = true
    end
    if db.zoneIdFixed == NSP_ZONE_FIX_VERSION then return end
    local players = db.players
    if type(players) ~= "table" then
        db.zoneIdFixed = NSP_ZONE_FIX_VERSION
        return
    end
    local fixed, added = 0, 0
    for _, rec in pairs(players) do
        if type(rec) == "table" then
            local zone = rec.zone
            if type(zone) == "string" and zone ~= "" and zone ~= "?" then
                local resolved = ZoneIdByName(zone)
                if resolved and resolved > 0 then
                    local zid = rec.zoneId
                    if not zid or zid == 0 then
                        rec.zoneId = resolved
                        added = added + 1
                    elseif resolved ~= zid then
                        rec.zoneId = resolved
                        fixed = fixed + 1
                    end
                end
            end
        end
    end
    db.zoneIdFixed = NSP_ZONE_FIX_VERSION
    db.debug = db.debug or {}
    db.debug.zoneIdFixed = (db.debug.zoneIdFixed or 0) + fixed
    db.debug.zoneIdAdded = (db.debug.zoneIdAdded or 0) + added
    if fixed > 0 or added > 0 then
        R(("zoneId fix: %d corrected by zone text, %d restored"):format(fixed, added))
    end
end

-- ============ helpers shared with world collection ============
-- ProbeText и ProbeTip остались после вырезания probe-блоков: ими
-- пользуется сбор мира (имя предмета из тултипа, чтение торговой позиции).
local function ProbeText(fs)
    if not fs or type(fs.GetText) ~= "function" then return nil end
    local ok, txt = pcall(fs.GetText, fs)
    if not ok or txt == nil then return nil end
    if type(txt) ~= "string" then return "[secret]" end
    if canaccessvalue and not canaccessvalue(txt) then return "[secret]" end
    return NspCut(txt, 120)
end

local probeTip
-- ProbeTip — тултип для чтения торговой позиции. Свой, чтобы не трогать
-- подсказку пользователя; шаблон может отсутствовать — тогда пробуем
-- GameTooltip, и только если нет и его, проба сдаётся.
function ProbeTip()
    if probeTip then return probeTip end
    local ok, tip = pcall(CreateFrame, "GameTooltip", "NearbySpyProbeTip", UIParent, "GameTooltipTemplate")
    if ok and tip then
        pcall(tip.SetOwner, tip, UIParent, "ANCHOR_NONE")
        probeTip = tip
        return probeTip
    end
    if GameTooltip then
        probeTip = GameTooltip
        return probeTip
    end
    return nil
end

-- ============ world data: vendors and fishing (сбор, 08.11.2026) ============


-- Хелперы мира — поля одной таблицы: в Lua 5.1 на главный чанк приходится
-- не больше 200 локалов, а каждая отдельная local function съедает один.
local WR = {}

-- CanRead(v) — можно ли СРАВНИВАТЬ клиентскую строку. В Midnight-клиенте часть
-- значений приходит «secret string»: `type(v) == "string"` для них истинно, а
-- любое сравнение бросает «attempt to compare ... (a secret string value)».
-- Живой SV 12.12.2026: errCount={target=1, mouseover=9, loot=239} — луты и
-- записи терялись на этих сравнениях (ни один сбор не доходил до записи).
local function CanRead(v)
    if type(v) ~= "string" then return false end
    if canaccessvalue and not canaccessvalue(v) then return false end
    return true
end

-- WR.TipName — имя предмета из тултипа торговой позиции, но ТОЛЬКО когда
-- клиент действительно знает предмет.
--
-- Проблема (живые данные 09.11.2026): для предметов, которых нет в кэше
-- клиента, тултип показывает ОДНУ служебную строку «Получение сведений о
-- предмете» / «Retrieving item information». Она уезжала в базу как имя
-- (13 позиций у четырёх торговцев). Признак заглушки структурный, а не
-- текстовый: у известного предмета тултип всегда многострочный (имя +
-- тип/применение/цена), у заглушки вторая строка пуста. Список локализованных
-- строк не нужен и был бы хрупким.
function WR.TipName(tip)
    if not tip then return nil end
    local base = (tip.GetName and tip:GetName()) or "GameTooltip"
    local first = ProbeText(_G[base .. "TextLeft1"])
    if not first or first == "" or first == "[secret]" then return nil end
    local second = ProbeText(_G[base .. "TextLeft2"])
    if not second or second == "" or second == "[secret]" then return nil end
    return first
end

-- UnitMapXY — координаты юнита в системе карты (0..1), как у игроков:
-- C_Map.GetPlayerMapPosition принимает любой юнит, поэтому у торговца берётся
-- его собственная точка, а не позиция игрока. Если клиент отказал — nil, и
-- вызывающий код откатывается на PlayerXY.
function WR.UnitMapXY(unit)
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, unit)
    if not ok or not mapID or mapID == 0 then return nil, nil end
    local ok2, pos = pcall(C_Map.GetPlayerMapPosition, mapID, unit)
    if not ok2 or not pos then return nil, nil end
    local x, y = pos:GetXY()
    if not x or not y or (x == 0 and y == 0) then return nil, nil end
    return Round4(x), Round4(y)
end

-- API снят с живого клиента 1.60.1 (пробы 08.11.2026), не из документации:
--   GetItemInfo / GetMerchantItemInfo / GetLootSlot — ОТСУТСТВУЮТ;
--   C_Item.GetItemInfoInstant(id) -> id, class, subclass, invType, icon,
--                                   classID, subclassID (числа, не зависят от языка);
--   C_Item.GetItemNameByID(id)    -> локализованное имя;
--   C_Item.GetItemInfo(id)        -> name, link, quality, iLvl, reqLevel, ...
--   GetMerchantNumItems / GetMerchantItemID / GetMerchantItemMaxStack — работают;
--   GetMerchantItemLink отдаёт nil, пока позиция не отрисована тултипом —
--   поэтому линки не нужны: itemID берём из GetMerchantItemID.
-- Цена: C_MerchantFrame (проба v3) либо MoneyFrame окна торговца; если нет ни
-- того ни другого — цена не пишется (не выдумываем).
--
-- Классы предметов числовые и одинаковы во всех локалях: 9 = Recipe
-- (рецепты), 7 = Tradeskill (материалы), 0 = Consumable. Фильтр «показать
-- рецепты» делает сайт по classID, поэтому в SV едут все позиции вендора.
-- Лимиты SV: растущий SavedVariables замедляет выход из игры, поэтому потолки
-- жёсткие, а отброшенное считается в debug. Одна таблица — экономия локалов
-- (в Lua 5.1 их не больше 200 на функцию, а основной чанк уже близок к лимиту).
local WORLD_LIM = {
    vendors = 300,   -- вендоров
    perVendor = 200, -- позиций на вендора
    items = 4000,    -- позиций всего
    fish = 3000,     -- строк рыбалки
    drops = 2500,    -- предметов с записанным источником добычи
    perDrop = 6,     -- источников на предмет
    crafts = 3000,   -- предметов с рецептом (из открытых окон профессий)
    -- сколько позиций вендора догадывать именем через тултип (каждая
    -- отрисовка небесплатна; на практике безымянных единицы)
    nameLookup = 40,
}

-- WorldItem — имя и классы предмета по itemID. Все вызовы под pcall:
-- в этом клиенте есть secret-значения и защищённые функции.
function WR.Item(itemID)
    if not itemID then return nil end
    local out = { id = itemID }
    local ci = _G.C_Item
    if type(ci) == "table" then
        if type(ci.GetItemInfoInstant) == "function" then
            -- pcall добавляет флаг успеха первым, поэтому индексы сдвинуты на 1:
            -- r[2]=itemID, r[3]=class(loc), r[4]=subclass(loc), r[5]=invType,
            -- r[6]=icon, r[7]=classID, r[8]=subclassID (проверено пробой 08.11.2026)
            local r = { pcall(ci.GetItemInfoInstant, itemID) }
            if r[1] then
                local cid, sid = tonumber(r[7]), tonumber(r[8])
                if cid then out.c = cid end
                if sid then out.s = sid end
            end
        end
        if type(ci.GetItemNameByID) == "function" then
            local ok, name = pcall(ci.GetItemNameByID, itemID)
            if ok and type(name) == "string" and name ~= "" then out.n = name end
        end
        if type(ci.GetItemInfo) == "function" then
            local r = { pcall(ci.GetItemInfo, itemID) }
            if r[1] then
                -- r[2] — имя; у части предметов GetItemNameByID молчит,
                -- а GetItemInfo имя отдаёт (проверено на 159 и 2678)
                if not out.n and type(r[2]) == "string" and r[2] ~= "" then out.n = r[2] end
                local q, stack = tonumber(r[4]), tonumber(r[9])
                if q then out.q = q end
                if stack then out.st = stack end
            end
        end
    end
    return out
end

-- WorldVendorPrice — цена позиции в меди. Порядок источников:
-- MoneyFrame окна торговца (то, что видит игрок) → C_MerchantFrame.GetItemInfo.
function WR.Price(idx)
    -- Основной путь: C_MerchantFrame.GetItemInfo(idx) возвращает ОДНУ таблицу
    -- { name, texture, price, stackCount, numAvailable, ... } — цена в меди.
    -- Проверено пробой 08.11.2026: price=25 у «Освежающей ключевой воды».
    local cmf = _G.C_MerchantFrame
    if type(cmf) == "table" and type(cmf.GetItemInfo) == "function" then
        local ok, info = pcall(cmf.GetItemInfo, idx)
        if ok and type(info) == "table" then
            local price = tonumber(info.price)
            if price and price > 0 then return price, tonumber(info.stackCount) end
        end
    end
    -- Резерв: деньги на кнопке позиции (в части клиентов price не отдаётся)
    local mf = _G["MerchantItem" .. idx .. "MoneyFrame"]
    if mf then
        if type(mf.GetMoney) == "function" then
            local ok, money = pcall(mf.GetMoney, mf)
            if ok and tonumber(money) then return tonumber(money) end
        end
        if type(mf.GetAmount) == "function" then
            local ok, money = pcall(mf.GetAmount, mf)
            if ok and tonumber(money) then return tonumber(money) end
        end
    end
end

-- WorldVendorKey — идентичность вендора: GUID существа, иначе имя+зона
--
-- ⚠️ 01.12.2026: в этом клиенте GUID может прийти «secret value», и сравнение
-- с пустой строкой бросает «attempt to compare local 'guid' (a secret string
-- value, while execution tainted by 'NearbySpy')» — падала регистрация вендора
-- целиком (живой лог: errCount.vendor = 2). Читаемость проверяем ДО сравнения.
function WR.VendorKey(guid, name, zoneId)
    if type(guid) == "string" then
        -- Сравнение с "" может бросить на secret value — пробуем под pcall,
        -- а не по canaccessvalue: признак «значение недоступно» относится ко
        -- всем значениям сразу и отверг бы обычный guid.
        local ok, nonEmpty = pcall(function() return guid ~= "" end)
        if ok and nonEmpty then return guid end
    end
    return tostring(name) .. "@" .. tostring(zoneId or 0)
end

-- WR.NpcIDFromGUID — id NPC из GUID вида
-- "Creature-0-7090-2991-2-257008-A222425F2A" -> 257008.
-- Пятое поле после дефиса и есть npcID; в базе MasterCraft ключи — ровно эти
-- числа, поэтому сравнивать надо по ним, а не по имени: имена локализованы
-- (ruRU-клиент отдаёт «Баэланн Быстрый Поток», в базе — английское написание).
function WR.NpcIDFromGUID(guid)
    if type(guid) ~= "string" then return nil end
    local id = guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    return id and tonumber(id) or nil
end

-- WR.NoteMastercraftGap — торговец, которого нет в базе MasterCraft.
--
-- Зачем: NearbySpy продолжает пассивно записывать торговцев, а MasterCraft
-- держит статическую базу из Wowhead Forever. Наш интерес — именно разница:
-- сервер кастомный, и его торговцы в дампе Wowhead отсутствуют. Нотис
-- превращает это из «данных, которые никто не смотрит» в сигнал.
--
-- Один нотис на торговца за сессию (world.mcNotified), счётчик — в /nspy world.
function WR.NoteMastercraftGap(db, guid, name, zoneId)
    if type(NSP_MC) ~= "table" then return end          -- снимка нет: молчим
    local npcID = WR.NpcIDFromGUID(guid)
    if not npcID then return end                        -- без id сравнить нечем
    local known = false
    local list = NSP_MC.vendors
    if type(list) == "table" then
        for i = 1, #list do
            if list[i] == npcID then known = true break end
        end
    end
    if known then return end

    local world = db.world
    world.mcNotified = world.mcNotified or {}
    if world.mcNotified[npcID] then return end          -- уже сообщали
    world.mcNotified[npcID] = true
    world.mcNewTotal = (world.mcNewTotal or 0) + 1

    P(L("MC_NEW_VENDOR"):format(
        name ~= "" and name or ("#" .. npcID),
        PlayerZone() or "?",
        tostring(NSP_MC.version or "?")))
end

-- CollectVendor — снимок окна торговца в db.world.vendors.
-- Вызывается на MERCHANT_SHOW (сбор пассивный, кликов не требует).
function WR.CollectVendor()
    local okNum, num = pcall(GetMerchantNumItems)
    num = okNum and tonumber(num) or 0
    if num <= 0 then return end
    local db = GetDB()
    local world = db.world
    if type(world) ~= "table" then world = { vendors = {}, fish = {} }; db.world = world end
    world.vendors = world.vendors or {}
    local guid = pcall(UnitGUID, "npc") and select(1, UnitGUID("npc")) or nil
    local name = pcall(UnitName, "npc") and select(1, UnitName("npc")) or ""
    local zoneId = PlayerZoneId()
    local key = WR.VendorKey(type(guid) == "string" and guid or nil, name, zoneId)
    local v = world.vendors[key]
    if not v then
        local count = 0
        for _ in pairs(world.vendors) do count = count + 1 end
        if count >= WORLD_LIM.vendors then
            db.debug = db.debug or {}
            db.debug.vendorsDropped = (db.debug.vendorsDropped or 0) + 1
            return
        end
        v = { items = {}, first = time() }
        world.vendors[key] = v
        -- НОВЫЙ торговец: сверяем с базой MasterCraft. У него статическая база
        -- из Wowhead (331 вендор), но кастомный сервер её не покрывает — на
        -- живых данных 10.11.2026 из десяти пойманных торговцев семь в его базе
        -- отсутствовали. Нотис показывает именно такие находки.
        WR.NoteMastercraftGap(db, guid, name, zoneId)
    end
    v.guid = type(guid) == "string" and guid or nil
    v.n = (name ~= "" and name) or v.n
    v.z = zoneId
    v.zn = PlayerZone()
    -- точка вендора: сначала собственная позиция NPC, затем позиция игрока
    -- (он стоит у прилавка — это ближайшее приближение, если клиент не отдал
    -- координаты не-игрового юнита)
    local nx, ny = WR.UnitMapXY("npc")
    if not nx then nx, ny = PlayerXY() end
    if nx then v.x, v.y = nx, ny end
    v.last = time()
    v.seen = (v.seen or 0) + 1
    local total = 0
    for _, vv in pairs(world.vendors) do
        for _ in pairs(vv.items or {}) do total = total + 1 end
    end
    for i = 1, num do
        local okID, itemID = pcall(GetMerchantItemID, i)
        itemID = okID and tonumber(itemID) or nil
        if itemID then
            local it = v.items[itemID]
            if not it then
                local n = 0
                for _ in pairs(v.items) do n = n + 1 end
                if n < WORLD_LIM.perVendor and total < WORLD_LIM.items then
                    it = WR.Item(itemID) or { id = itemID }
                    it.first = time()
                    v.items[itemID] = it
                    total = total + 1
                end
            end
            if it then
                it.last = time()
                it.seen = (it.seen or 0) + 1
                local price, buyStack = WR.Price(i)
                if price then it.p = price end
                -- price относится к лоту покупки (stackCount), а не к единице:
                -- без этого цена за штуку считается неверно при stackCount > 1
                if buyStack and buyStack > 0 then it.bs = buyStack end
                if not it.st then
                    local okS, stack = pcall(GetMerchantItemMaxStack, i)
                    if okS and tonumber(stack) then it.st = tonumber(stack) end
                end
            end
        end
    end
    -- безымянные позиции: имя не пришло из C_Item — добираем тултипом.
    -- Окно торговца открыто (мы в MERCHANT_SHOW), поэтому SetMerchantItem
    -- работает; ограничено лимитом, чтобы открытие торговца не превращалось
    -- в сотню отрисовок.
    local tip, looked = nil, 0
    for i = 1, num do
        if looked >= WORLD_LIM.nameLookup then break end
        local okID, itemID = pcall(GetMerchantItemID, i)
        itemID = okID and tonumber(itemID) or nil
        local row = itemID and v.items[itemID]
        if row and not row.n then
            if not tip then tip = ProbeTip() end
            if tip then
                looked = looked + 1
                if pcall(tip.SetMerchantItem, tip, i) then
                    -- WR.TipName отсекает служебную заглушку «Получение
                    -- сведений о предмете»: имя остаётся пустым и запишется
                    -- при следующем визите, когда кэш клиента прогрет
                    local line = WR.TipName(tip)
                    if line then row.n = line end
                end
            end
        end
    end
end

-- CollectFishing — улов в db.world.fish, ключ «зона:предмет».
-- Пишется только когда IsFishingLoot() истинно: обычный лут с трупов
-- в базу не попадает.
function WR.CollectFishing()
    local okFlag, isFish = pcall(IsFishingLoot)
    if not okFlag or not isFish then return end
    local okNum, num = pcall(GetNumLootItems)
    num = okNum and tonumber(num) or 0
    if num <= 0 then return end
    local db = GetDB()
    local world = db.world
    if type(world) ~= "table" then world = { vendors = {}, fish = {} }; db.world = world end
    world.fish = world.fish or {}
    local zoneId = PlayerZoneId() or 0
    local ok, err = pcall(function()
        for i = 1, num do
            local okLink, link = pcall(GetLootSlotLink, i)
            local itemID
            if okLink and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            if itemID then
                local key = zoneId .. ":" .. itemID
                local row = world.fish[key]
                if not row then
                    local count = 0
                    for _ in pairs(world.fish) do count = count + 1 end
                    if count >= WORLD_LIM.fish then
                        db.debug = db.debug or {}
                        db.debug.fishDropped = (db.debug.fishDropped or 0) + 1
                        return
                    end
                    row = WR.Item(itemID) or { id = itemID }
                    row.z = zoneId
                    row.zn = PlayerZone()
                    row.first = time()
                    row.cnt = 0
                    world.fish[key] = row
                end
                row.cnt = (row.cnt or 0) + 1
                row.last = time()
                -- последняя точка, где поймано: строки агрегированы по зоне,
                -- поэтому храним свежую координату, а не список всех уловов
                local px, py = PlayerXY()
                if px then row.x, row.y = px, py end
            end
        end
    end)
    if not ok then DbgErr("fishing", err) end
end

-- CollectLoot — «с кого падает»: пишем предмет -> источник при обычном луте
-- (рыбалку не трогаем, у неё своя таблица). Серверных таблиц лута в клиенте
-- НЕТ, поэтому единственный честный источник — собственные наблюдения игрока:
-- пока он не убил моба, про этот моб в аддоне ничего не будет.
function WR.CollectLoot()
    local okFlag, isFish = pcall(IsFishingLoot)
    if okFlag and isFish then return end
    local okNum, num = pcall(GetNumLootItems)
    num = okNum and tonumber(num) or 0
    if num <= 0 then return end
    -- Источник = тот, с кого лутаем: текущая цель (обычно труп) или то, на что
    -- смотрим. Названия нет — не пишем ничего: «неизвестно с кого» хуже пустоты.
    local src
    for _, unit in ipairs({ "target", "mouseover" }) do
        local okE, exists = pcall(UnitExists, unit)
        if okE and exists then
            local okN, n = pcall(UnitName, unit)
            -- ⚠️ без CanRead сравнение `n ~= ""` бросает на секретной строке
            if okN and CanRead(n) and n ~= "" then src = n; break end
        end
    end
    if not src then return end
    local db = GetDB()
    local world = db.world
    if type(world) ~= "table" then world = { vendors = {}, fish = {} }; db.world = world end
    world.drops = world.drops or {}
    local zoneName = PlayerZone()
    local added = 0
    for i = 1, num do
        local okLink, link = pcall(GetLootSlotLink, i)
        local itemID
        if okLink and type(link) == "string" then
            itemID = tonumber(link:match("item:(%d+)"))
        end
        if itemID then
            local row = world.drops[itemID]
            if not row then
                local count = 0
                for _ in pairs(world.drops) do count = count + 1 end
                if count >= WORLD_LIM.drops then
                    db.debug = db.debug or {}
                    db.debug.dropsDropped = (db.debug.dropsDropped or 0) + 1
                    return
                end
                row = { n = {} }
                world.drops[itemID] = row
            end
            row.n = row.n or {}
            local perNpc = 0
            for _ in pairs(row.n) do perNpc = perNpc + 1 end
            if row.n[src] or perNpc < WORLD_LIM.perDrop then
                row.n[src] = (row.n[src] or 0) + 1
                added = added + 1
            end
            row.last = time()
            row.zn = zoneName
        end
    end
end

-- ScanRecipes — «из чего делается»: пары «предмет -> рецепт» из ОТКРЫТОГО окна
-- профессии. GetAllRecipeIDs отдаёт рецепты только текущей профессии, поэтому
-- таблица наполняется по мере того, как игрок открывает окна крафта.
function WR.ScanRecipes()
    local T = rawget(_G, "C_TradeSkillUI")
    if type(T) ~= "table" or type(T.GetAllRecipeIDs) ~= "function" then return 0 end
    local okIds, ids = pcall(T.GetAllRecipeIDs)
    if not okIds or type(ids) ~= "table" then return 0 end
    local prof
    if type(T.GetBaseProfessionInfo) == "function" then
        local okB, b = pcall(T.GetBaseProfessionInfo)
        if okB and type(b) == "table" and type(b.professionName) == "string" then prof = b.professionName end
    end
    if type(T.GetRecipeOutputItemData) ~= "function" then return 0 end
    local db = GetDB()
    local world = db.world
    if type(world) ~= "table" then world = { vendors = {}, fish = {} }; db.world = world end
    world.crafts = world.crafts or {}
    local n = 0
    for _, recipeID in ipairs(ids) do
        local okOut, out = pcall(T.GetRecipeOutputItemData, recipeID, {})
        local itemID
        if okOut and type(out) == "table" then
            itemID = tonumber(out.itemID)
            if not itemID and type(out.hyperlink) == "string" then
                itemID = tonumber(out.hyperlink:match("item:(%d+)"))
            end
        end
        if itemID then
            local rname
            if type(T.GetRecipeInfo) == "function" then
                local okR, info = pcall(T.GetRecipeInfo, recipeID)
                if okR and type(info) == "table" and type(info.name) == "string" then rname = info.name end
            end
            local row = world.crafts[itemID]
            if not row then
                local count = 0
                for _ in pairs(world.crafts) do count = count + 1 end
                if count < WORLD_LIM.crafts then
                    row = {}
                    world.crafts[itemID] = row
                end
            end
            if row then
                row.r = rname
                row.prof = prof
                row.at = time()
                n = n + 1
            end
        end
    end
    db.debug = db.debug or {}
    db.debug.craftsScanned = n
    return n
end

-- WorldCounts — сколько собрано (для /nspy world)
function WR.Counts()
    local db = GetDB()
    local world = db.world or {}
    local vendors, items, fish = 0, 0, 0
    for _ in pairs(world.vendors or {}) do vendors = vendors + 1 end
    for _, v in pairs(world.vendors or {}) do
        for _ in pairs(v.items or {}) do items = items + 1 end
    end
    for _ in pairs(world.fish or {}) do fish = fish + 1 end
    return vendors, items, fish, world.mcNewTotal or 0
end

-- file key -> localized class name, for the window: peer packets carry only the
-- file key ("DRUID"), so a row received from another player printed "DRUID" while
-- a locally recorded row printed "Друид". Fixed at DISPLAY time, so records
-- already stored in SavedVariables get localized too — no rewrite needed.
-- Global on purpose: the main chunk is at the Lua 5.1 ceiling of 200 locals.
-- Отображаемое имя класса — ВСЕГДА на языке КЛИЕНТА, как и названия зон.
-- Решение пользователя 09.11.2026: названия из игры (класс, зона) не переводим
-- своей таблицей — аддон показывает то же, что игрок видит в игре. Поэтому
-- переключение языка интерфейса меняет надписи аддона, но не имена из игры.
--
-- Зачем обёртка вообще нужна: peer-пакеты несут ТОЛЬКО файл-ключ класса
-- ("DRUID"), поэтому без перевода ключа в клиентскую строку чужая запись
-- показывала "DRUID" рядом с "Друид" у своей. ClassLocFromFile — это перевод
-- ключа в строку ЯЗЫКА КЛИЕНТА, а не наш перевод.
function ClassDisplayName(file, fallback)
    -- Никогда не nil: результат идёт прямо в format("%s")
    return fallback or ClassLocFromFile(file) or file or "?"
end

function ClassLocFromFile(file)
    if type(file) ~= "string" or file == "" then return nil end
    local male = LOCALIZED_CLASS_NAMES_MALE
    if male and male[file] then return male[file] end
    local female = LOCALIZED_CLASS_NAMES_FEMALE
    if female and female[file] then return female[file] end
    return nil
end

-- localized class name -> file key (for UI color)
local function ClassFileFromLocalized(classStr)
    if not classStr or classStr == "" then return nil end
    for _, tbl in ipairs({ LOCALIZED_CLASS_NAMES_MALE, LOCALIZED_CLASS_NAMES_FEMALE }) do
        if tbl then
            for file, loc in pairs(tbl) do
                if loc == classStr then return file end
            end
        end
    end
    return nil
end

-- ===================== записи игроков: позиционная схема =====================
-- Раскладка слотов и метатаблица живут в NearbySpy_Locale.lua (NSP_REC): главный
-- чанк стоит у потолка Lua 5.1 в 200 top-level locals, поэтому здесь только
-- глобальные функции. Обе объявлены глобальными намеренно.

-- Новая запись в позиционной схеме v4 (16 слотов). Все слоты заполняются сразу
-- (`false` вместо nil): дырка в array-части ломает и `#`, и запись SavedVariables.
--
-- v4 держит 16 слотов не случайно: array-часть таблицы в Lua 5.1 выделяется под
-- степень двойки, поэтому 17–32 слота занимают одинаково (замер на 53 570
-- записях: 21 слот = 30.43 МБ, 16 = 17.35 МБ). Отсюда упаковка:
--   class + faction + source → слот cfs (маска), peerNew + peerForeign → peerFlags;
--   x, y удалены — это была позиция наблюдателя, приёмники её не читали.
-- Наружу поля отдаёт метатаблица, поэтому `p.class` и `p.source` не изменились.
function NspNewPlayerRec(key, data, observed, nowT)
    local peer = (data.source == "peer")
    local place = observed or peer
    local rec = {
        data.name or false,                                     -- 1  name
        0,                                                      -- 2  cfs (маска)
        data.level or false,                                    -- 3  level
        data.realm or false,                                    -- 4  realm
        (place and data.zone) or false,                         -- 5  zone
        (place and data.zoneId) or false,                       -- 6  zoneId
        observed and nowT or 0,                                 -- 7  lastSeen
        observed and nowT or 0,                                 -- 8  firstSeen
        observed and 1 or 0,                                    -- 9  count
        data.race or false,                                     -- 10 race
        data.guid or false,                                     -- 11 guid
        peer and nowT or false,                                 -- 12 peerAt
        0,                                                      -- 13 peerFlags
        data.peerRealm or false,                                -- 14 peerRealm
        data.peerFrom or false,                                 -- 15 peerFrom
        false,                                                  -- 16 gear
    }
    setmetatable(rec, NSP_REC.MT)
    -- маски заполняем через метатаблицу: она знает коды и не затирает соседей
    rec.class = data.class
    rec.faction = data.faction
    rec.source = data.source
    rec.sex = data.sex
    rec.peerNew = peer or nil
    rec.askNew = data.askNew
    rec.peerSelf = data.peerSelf
    rec.peerForeign = data.peerForeign
    return rec
end

-- Приведение базы к позиционной схеме.
--
-- Метатаблица НЕ сохраняется в SavedVariables: клиент пишет только данные, и
-- после перезапуска игры записи приходят голыми массивами. Поэтому проход нужен
-- при КАЖДОЙ загрузке, даже когда db.recSchema уже равен текущей версии — он
-- навешивает метатаблицу и добивает недостающие слоты.
--
-- Схем четыре, и все обязаны читаться:
--   hash (совсем старые файлы) — поля по именам, позиций нет;
--   v2 (recSchema=2)           — 23 слота, с classLoc и key;
--   v3 (recSchema=3)           — 21 слот, без них;
--   v4 (recSchema=4, текущая)  — 16 слотов, class/faction/source в маске cfs,
--                                peerNew/peerForeign в peerFlags, x/y удалены.
-- Таблицу нельзя подменить прямо в pairs(), поэтому ключи собираются заранее.
--
-- Список полей и числовые слоты живут в NSP_REC (NSP_REC.FIELDS/NUMERIC): этот
-- чанк стоит у потолка Lua 5.1 в 200 top-level locals, и лишние local'ы могли бы
-- выбить именно его — с падением «too many local variables» при загрузке, то есть
-- аддон просто не появился бы.
function NspMigrateRecords(db)
    if type(db) ~= "table" or type(db.players) ~= "table" then return 0, 0 end
    local SLOTS = NSP_REC.SLOTS
    local FIELDS = NSP_REC.FIELDS
    local NUMERIC = NSP_REC.NUMERIC
    local attached, converted = 0, 0
    -- Файл без метки recSchema — это hash либо v2; различает IsPositional.
    local fromSchema = tonumber(db.recSchema) or 2
    local todoHash, todoOld = nil, nil
    for k, p in pairs(db.players) do
        if type(p) == "table" then
            if not NSP_REC.IsPositional(p) then
                todoHash = todoHash or {}
                todoHash[#todoHash + 1] = k
            elseif fromSchema < NSP_REC.SCHEMA then
                -- метка версии младше текущей: записи ещё в прежней раскладке.
                -- Длину записи здесь не проверяем — её определяет SourceLayout,
                -- потому что короткая v2 (без снимка экипировки) короче v3.
                todoOld = todoOld or {}
                todoOld[#todoOld + 1] = k
            else
                -- добить недостающие слоты (база, сохранённая версией с меньшим
                -- числом полей) и навесить метатаблицу
                for i = 1, SLOTS do
                    if rawget(p, i) == nil then rawset(p, i, false) end
                end
                if getmetatable(p) ~= NSP_REC.MT then
                    setmetatable(p, NSP_REC.MT)
                    attached = attached + 1
                end
            end
        end
    end

    -- Раскладка источника: v2 (23), v3 (21). Определяем по длине записи, а не
    -- только по метке: файл без recSchema — это v2, а короткая v2-запись (без
    -- снимка экипировки) не должна разложиться по v3 — иначе поля после level
    -- поедут молча.
    local function SourceLayout(p)
        local n = #p
        if n >= 23 or rawget(p, NSP_REC.V2.key) ~= nil then return NSP_REC.V2 end
        return NSP_REC.V3
    end

    -- Пересборка одной записи по именам полей.
    -- srcIndex — таблица «имя поля -> позиция» в источнике (nil для hash-схемы).
    -- Поле, у которого в v4 нет своего слота (class/faction/source/peerNew/
    -- peerForeign), пишется по имени — метатаблица кладёт его в маску.
    local function Rebuild(src, srcIndex)
        local rec = {}
        for i = 1, SLOTS do rec[i] = false end
        -- маски начинаются с нуля: иначе первое же присваивание в пустую
        -- array-ячейку дало бы nil и метатаблица упала бы на арифметике
        rec[NSP_REC.cfs] = 0
        rec[NSP_REC.peerFlags] = 0
        setmetatable(rec, NSP_REC.MT)
        for _, f in ipairs(FIELDS) do
            local v
            if srcIndex then
                local srcPos = srcIndex[f]
                v = srcPos and rawget(src, srcPos) or nil
            else
                v = src[f]
            end
            if v == nil or v == false then
                v = NUMERIC[f] and 0 or nil
            end
            local slot = NSP_REC[f]
            if slot then
                -- ⚠️ НЕ `(v == nil) and false or v`: в Lua `false or nil` = nil,
                -- поэтому такая идиома записывает в слот nil вместо false и рвёт
                -- array-часть (проверено: 10 слотов из 16 оказывались nil).
                if v == nil then
                    rec[slot] = false
                else
                    rec[slot] = v
                end
            else
                -- поле из маски: nil очищает биты, значение — ставит код
                rec[f] = v
            end
        end
        return rec
    end

    if todoHash then
        for _, k in ipairs(todoHash) do
            db.players[k] = Rebuild(db.players[k], nil)
            converted = converted + 1
        end
    end
    if todoOld then
        for _, k in ipairs(todoOld) do
            -- classLoc и key из v2, x/y из v3 НЕ переносятся: первые два
            -- выводимы, координаты были позицией наблюдателя и не читались.
            db.players[k] = Rebuild(db.players[k], SourceLayout(db.players[k]))
            converted = converted + 1
        end
    end
    db.recSchema = NSP_REC.SCHEMA
    return converted, attached
end

-- NspEvict(db, cap) — вытеснить САМЫЕ СТАРЫЕ записи, чтобы база не упёрлась в
-- потолок констант Lua при загрузке SavedVariables (30.11.2026).
--
-- Зачем: 29.11.2026 файл перестал читаться (`constant table overflow`), и аддон
-- записал поверх него пустую базу — 59 375 записей в ноль, молча. Замер
-- пробником: порог загрузки ~52 890 записей; держим 25 000 (NSP_CONST.REC_CAP)
-- = 48 % предела констант и вдвое ниже порога (07.12.2026, было 10 000).
--
-- Амортизация: зовётся из UpsertPlayer только когда записей стало больше
-- cap + REC_EVICT_SLACK, и режет сразу до cap. Сортировать 25 тыс. записей на
-- каждое вписывание бессмысленно — встреча одна, а работа на пол-базы.
--
-- Возраст — по ЭФФЕКТИВНОМУ времени (своя встреча ИЛИ время пакета канала):
-- запись, известная только из обмена, не имеет lastSeen и при сортировке по нему
-- выглядела бы древнее всех и вылетала бы первой, хотя она свежая.
function NspEvict(db, cap)
    cap = tonumber(cap) or (type(NSP_CONST) == "table" and NSP_CONST.REC_CAP) or 0
    if cap <= 0 or type(db) ~= "table" or type(db.players) ~= "table" then return 0, 0 end
    local keys, n = {}, 0
    for k, p in pairs(db.players) do
        n = n + 1
        local t = 0
        if type(p) == "table" then t = tonumber(NspEffectiveTime(p)) or 0 end
        keys[#keys + 1] = { k = k, t = t }
    end
    local extra = n - cap
    if extra <= 0 then
        db.nPlayers = n
        return 0, n
    end
    table.sort(keys, function(a, b)
        if a.t == b.t then return tostring(a.k) < tostring(b.k) end
        return a.t < b.t
    end)
    -- Избранные не вытесняются (08.12.2026). Симптом: в «Избранном» описание
    -- было только у одной строки — у остальных записи вылетели по потолку
    -- вместе с прочими (в живом SV evicted = 145 175), и строка показывала
    -- одно имя. Избранных единицы, защита стоит один просмотр таблицы.
    local favSet, favKeys = {}, {}
    local favT = type(db.fav) == "table" and db.fav.p or nil
    if type(favT) == "table" then
        for k in pairs(favT) do
            if type(k) == "string" then
                favSet[k] = true
                favKeys[#favKeys + 1] = k
            end
        end
    end
    local removed = 0
    for i = 1, #keys do
        if removed >= extra then break end
        local ent = keys[i]
        local keep = favSet[ent.k] == true
        if not keep and #favKeys > 0 then
            -- Запись могла переехать под другой ключ (реалм дописали или сменили):
            -- тогда сверяем по имени — ключ избранного начинается с «Имя-».
            local rec = db.players[ent.k]
            local nm = type(rec) == "table" and (rec.name or rawget(rec, 1)) or nil
            if type(nm) == "string" and nm ~= "" then
                local pref = nm .. "-"
                for j = 1, #favKeys do
                    local fk = favKeys[j]
                    if fk == nm or fk:sub(1, #pref) == pref then keep = true break end
                end
            end
        end
        if not keep then
            db.players[ent.k] = nil
            removed = removed + 1
        end
    end
    -- Буфер окна держит ссылки на записи: после массового удаления его надо
    -- перестроить, иначе в списке останутся вытесненные игроки.
    if NspRecentInvalidate then pcall(NspRecentInvalidate) end
    -- Кольцо экипировки ссылается на ключи игроков: подчищаем висячие ссылки.
    if type(db.gearRing) == "table" then
        local alive = {}
        for _, key in ipairs(db.gearRing) do
            if db.players[key] then alive[#alive + 1] = key end
        end
        db.gearRing = alive
    end
    db.nPlayers = n - removed
    db.debug = db.debug or {}
    db.debug.evicted = (tonumber(db.debug.evicted) or 0) + removed
    db.debug.evictedAt = time()
    return removed, db.nPlayers
end

-- shared record/upsert
-- data.observe == false marks a profile-only update: the source knows who the
-- player is, but nobody actually saw them in the world. Such updates enrich
-- class/level/guid and never touch lastSeen/count/zone — a guild roster row is
-- not proof of presence (the roster lists offline guildmates too).
-- peerStats объявлен НИЖЕ (одна таблица на все счётчики peer), но нужен здесь:
-- при вытеснении записи ставится флаг evictNoted. Раньше объявления не было, и
-- в Lua 5.1 имя разрешалось в nil-глобал → «attempt to index global 'peerStats'
-- (a nil value)» на строке с вытеснением, то есть вызов падал ДО записи нового
-- игрока и встреча терялась (живой лог 01.12.2026: errCount.peerAddon = 33).
local peerStats
local QueuePeerNew -- assigned below; only local discoveries may call it
local function UpsertPlayer(db, data)
    local key = data.key
    if not key then return false end
    local nowT = time()
    local observed = data.observe ~= false
    -- Мир "?" у записи канала снимается ПЕРВЫМ же новым данным о том же игроке
    -- (04.12.2026). Без этого «Имя-?» и «Имя-Мир» — две записи одного игрока:
    -- выгрузка видит обе, а та, что с миром, может так и не появиться.
    -- Вызов идёт ДО `db.players[key]`: иначе мы создали бы новую запись, а
    -- старая осталась бы сиротой под своим ключом.
    if NspFillUnknownRealm and type(data.name) == "string" and type(data.realm) == "string"
        and data.realm ~= "" and data.realm ~= "?" then
        local qk = data.name .. "-?"
        if qk ~= key and db.players[qk] then
            NspFillUnknownRealm(db, data.name, data.realm)
        end
    end
    local entry = db.players[key]
    if not entry then
        -- Позиционная схема (NSP_REC): запись — массив из 23 слотов, а имена
        -- полей отдаёт общая метатаблица. Правила заполнения:
        --   • место (zone/zoneId/x/y) пишется только для НАШЕЙ встречи или
        --     peer-пакета (протокол N3): для записи, которую мы никогда не
        --     видели сами, это единственный источник места;
        --   • lastSeen/count остаются 0 у профиля без встречи (сентинел
        --     «профиль, а не встреча», см. NspPrune и парсеры);
        --   • peerAt/peerNew живут в SV, чтобы фильтр Peer и /nspy peer new
        --     отвечали после перелогина (счётчики в памяти умирают на логауте);
        --   • peerRealm/peerForeign — канал общий на кластер (CAMWOW EU4/EU5),
        --     поэтому выгрузка обязана отличать своё наблюдение от чужого;
        --   • peerFrom — провенанс: peer-записи никогда не пересылаются
        --     повторно, значит отправитель и есть первооткрыватель.
        -- ── Потолок записей (30.11.2026) ──────────────────────────────────
        -- Вставляем новую запись только после того, как в базе освободилось
        -- место: иначе она станет (cap + 1)-й и файл однажды перестанет
        -- читаться (см. NSP_CONST.REC_CAP — там разбор падения 29.11).
        -- Счётчик nPlayers ведётся инкрементально: считать 10 тыс. записей на
        -- каждую встречу незачем. Если он потерян (старый SV), считаем ОДИН раз.
        local have = tonumber(db.nPlayers)
        if not have then
            have = 0
            for _ in pairs(db.players) do have = have + 1 end
        end
        if have >= NSP_CONST.REC_CAP + NSP_CONST.REC_EVICT_SLACK then
            local dropped, left = NspEvict(db, NSP_CONST.REC_CAP)
            have = left or have
            -- Первое вытеснение за сессию — в чат одной строкой. Тихая потеря
            -- записей недопустима: 29.11 база исчезла именно молча.
            if (dropped or 0) > 0 and not peerStats.evictNoted then
                peerStats.evictNoted = true
                D((L("UI_EVICT")):format(dropped, have, NSP_CONST.REC_CAP))
            end
        end
        db.players[key] = NspNewPlayerRec(key, data, observed, nowT)
        db.nPlayers = (tonumber(db.nPlayers) or have) + 1
        newThisSession = newThisSession + 1
        -- Буфер окна (26.11.2026): НОВАЯ запись тоже встаёт в список последних.
        -- Без этого строка появлялась бы в окне только со второго раза
        -- (catch: тест test_touch_is_called_from_the_single_write_point).
        -- ⚠️ Условия `observed` здесь НЕТ (29.11.2026): запись канала обмена
        -- приходит с observe=false, и прежняя проверка отсекала ровно её — в
        -- окно такие строки попадали только после пересборки буфера. Живой
        -- случай: в чат идут «Peer in: … new» пачками, а вкладка «обмен» стоит
        -- на месте. NspEffectiveTime сам берёт peerAt, когда lastSeen = 0,
        -- поэтому запись без нашей встречи встаёт на своё место по времени
        -- пакета; записи без обоих времён функция просто пропускает.
        if NspRecentTouch then NspRecentTouch(key, db.players[key]) end
        -- Зона пришла ТЕКСТОМ без id (peer с zoneId=0, чат, чужой клиент) —
        -- восстанавливаем id вшитой таблицей билда. Без этого такие записи
        -- нельзя ни показать на языке интерфейса, ни фильтровать по зоне:
        -- замер по живому SV 24.11.2026 — 72 из 209 записей /who остались без
        -- zoneId, хотя все их названия есть в таблице.
        NspResolveZoneId(db.players[key])
        -- Усыновление отложенного peer-снапшота (25.11.2026): пакет G7 мог
        -- прийти РАНЬШЕ этой записи и лежать в orphan-буфере (NSP_INSPECT).
        -- Прикрепляем здесь: строка только что появилась и она уже полная —
        -- класс, уровень и мир есть, значит на сайт снапшот уйдёт осмысленным.
        if NSP_INSPECT and type(NSP_INSPECT.AdoptPeerGear) == "function" then
            pcall(NSP_INSPECT.AdoptPeerGear, key, data.name or db.players[key].name)
        end
        -- Journal (1.5.7): a player that entered the database is a real
        -- encounter. Peer packets are excluded — someone else reporting a
        -- sighting is not our meeting (same contract as the alert feature).
        if observed and data.source ~= "peer" and NSP_JOURNAL then
            pcall(NSP_JOURNAL.Encounter, db, key, true)
        end
        -- per-source counter (1.5.1, full debug): who actually feeds the database
        local src = data.source or "?"
        db.debug.src = db.debug.src or {}
        db.debug.src[src] = (db.debug.src[src] or 0) + 1
        if db.announce and not data.silent then
            P(L("FIRST_SEEN"):format(
                data.name,
                data.class and (data.class .. ", ") or "",
                data.level and (L("LVL_PREFIX") .. data.level) or "?",
                data.zone or "?"))
        end
        if data.source ~= "peer" and observed and QueuePeerNew then QueuePeerNew(db, data) end
        -- Окно перерисовывается на лету и для НОВОЙ записи (29.11.2026): без
        -- этого числа на вкладках обновлялись только по OnShow/клику, и при
        -- открытом окне «Peer in: … new» шли в чат, не меняя вкладку.
        if NspRequestRepaint then NspRequestRepaint() end
        return true
    end
    -- Значения ДО обновления: по ним видно, изменилось ли что-то, что стоит
    -- сообщить в канал (/who увидел знакомого с новым уровнем/в новой зоне).
    local prevLevel, prevZoneId, prevZone = entry.level, entry.zoneId, entry.zone
    if observed then
        if nowT - (entry.lastSeen or 0) > NSP_CONST.REAP_SECONDS then
            entry.count = (entry.count or 1) + 1
        end
        entry.lastSeen = nowT
        -- Буфер окна (26.11.2026): запись встаёт в список последних по времени.
        -- Единственная точка записи игрока — здесь и поддерживаем порядок, тогда
        -- окно показывает список без единой сортировки.
        if NspRecentTouch then NspRecentTouch(key, entry) end
        -- Источник: НАША наблюденная встреча вытесняет "peer". Раньше source
        -- не обновлялся вовсе, и игрок, которого мы встретили лично, оставался
        -- с source="peer" навсегда — а по нему приёмник считал запись чужой.
        -- Теперь source честно отражает последнее, ЧТО мы знаем: видели мы его
        -- сами (who/unit/chat/guild) или только слышали о нём от другого.
        if data.source and data.source ~= "peer" then entry.source = data.source end
        -- Place from OUR OWN sighting only. `observed` is true for peer packets
        -- too (it means "not a profile-only row"), so without this guard a peer
        -- packet overwrote the zone we had seen ourselves — caught by
        -- test_peer_place_does_not_overwrite_our_own_sighting.
        if data.zone and data.source ~= "peer" then
            entry.zone = data.zone
            -- Текст зоны обновился, а id источник не прислал (ростер гильдии
            -- отдаёт только текст; /who — когда имя не резолвится). Оставлять
            -- старый id нельзя: он описывает ДРУГУЮ зону, и ZoneDisplay по нему
            -- покажет чужую зону, а на сайт уйдёт неверный zoneId. Текст всегда
            -- свежее id — он пишется каждым наблюдением.
            if not data.zoneId then
                local resolved = ZoneIdByName(data.zone)
                if resolved and resolved > 0 then entry.zoneId = resolved end
            end
        end
        if data.zoneId and data.source ~= "peer" then entry.zoneId = data.zoneId end
        -- x/y больше не храним (v4): это была позиция НАБЛЮДАТЕЛЯ, а не цели,
        -- и приёмники её не читали. Слоты убраны ради перехода в блок на 16
        -- ячеек — именно он даёт −13 МБ памяти клиента.
    end
    -- Journal (1.5.7): a known player seen again is an encounter too, but only
    -- our own sighting counts (peer rows also carry observe=true).
    if observed and data.source ~= "peer" and NSP_JOURNAL then
        pcall(NSP_JOURNAL.Encounter, db, key, false)
    end
    -- Identity fields: peer data can only fill gaps, a real observation may
    -- correct it (a peer record is not proof of race/faction).
    --
    -- Исключение — пакет N4 со временем: если он СВЕЖЕЕ всего, что мы знаем об
    -- игроке, то его level/zone достоверны на момент наблюдения и должны
    -- обновлять запись. Иначе обмен обновлениями бессмысленен: /who увидел
    -- знакомого с новым уровнем, пакет ушёл, а получатель проигнорировал бы
    -- его как «peer не доказывает». Раса и фракция остаются как были — их
    -- пакет по-прежнему не доказывает, они меняются только с нашей встречи.
    local peerFresh = false
    if data.source == "peer" and data.peerObservedAt then
        local known = math.max(entry.lastSeen or 0, entry.peerAt or 0)
        peerFresh = (data.peerObservedAt > known)
    end
    if data.level and (data.source ~= "peer" or not entry.level or peerFresh) then
        entry.level = data.level
    end
    if data.class and (data.source ~= "peer" or not entry.class) then entry.class = data.class end
    if data.faction and data.faction ~= "Unknown"
        and (data.source ~= "peer" or not entry.faction or entry.faction == "Unknown") then
        entry.faction = data.faction
    end
    if data.race and data.race ~= "Unknown"
        and (data.source ~= "peer" or not entry.race or entry.race == "Unknown") then
        entry.race = data.race
    end
    -- Пол: UnitSex доступен только у живого юнита, поэтому заполняем по факту
    -- наблюдения и никогда не затираем уже известное значение.
    if data.sex and (data.source ~= "peer" or not entry.sex) then
        entry.sex = data.sex
    end
    entry.guid = entry.guid or data.guid
    if data.source == "peer" then
        -- The row already existed: remember when a peer last reported it. This
        -- keeps peerNew untouched (the player was first known from a real
        -- sighting) while the Peer filter still shows the record.
        entry.peerAt = nowT
        -- Буфер окна: время пакета — единственное время такой записи, поэтому
        -- без этого вызова вкладка «Обмен новые» оставалась пустой до пересборки
        -- (26.11.2026).
        if NspRecentTouch then NspRecentTouch(key, entry) end
        if data.peerRealm then entry.peerRealm = data.peerRealm end
        if data.peerForeign then entry.peerForeign = true end
        -- Ответ на наш /nspy ask: помечаем и УЖЕ ИЗВЕСТНУЮ запись, иначе вкладка
        -- «обмен» не показывала ничего из того, что принёс запрос (29.11.2026).
        -- Флаг снимается только вместе с записью: вкладка отбирает ещё и по
        -- времени сессии, поэтому старые пометки её не засоряют.
        if data.askNew then entry.askNew = true end
        -- Персонаж опубликовал сам себя (30.11.2026). Помечаем и уже известную
        -- запись — иначе признак «это аддон-юзер, говорит о себе» появлялся бы
        -- только у новых, а известные молча оставались бы «наблюдением».
        if data.peerSelf then entry.peerSelf = true end
        -- the latest sender wins: the row is "last corroborated by" this character
        if data.peerFrom then entry.peerFrom = data.peerFrom end
        -- Place from a peer only fills a gap — unless the packet is FRESHER than
        -- everything we know (N4 with a time): then it is the newest snapshot
        -- available and should replace a stale zone. Our own fresh sighting
        -- still wins, because peerFresh compares against lastSeen too.
        if peerFresh then
            if data.zone then entry.zone = data.zone end
            if data.zoneId and data.zoneId > 0 then entry.zoneId = data.zoneId end
        else
            if not entry.zone and data.zone then entry.zone = data.zone end
            if not entry.zoneId and data.zoneId then entry.zoneId = data.zoneId end
        end
    end
    -- Обновление для канала: /who (или другая наша встреча) показала знакомого
    -- с ДРУГИМ уровнем или в другой зоне. Раньше такие изменения оседали только
    -- в локальной базе — в канал уходило лишь создание записи, поэтому чужие
    -- уровни у нас устаревали навсегда.
    --
    -- Условия: это наша встреча (не peer — иначе бесконечная ретрансляция),
    -- и в записи действительно что-то поменялось. Дедуп в QueuePeerNew держит
    -- ключ с самими значениями, так что одно и то же изменение уйдёт один раз.
    -- Зона обновлена текстом без id (новая встреча в другой зоне, peer-пакет
    -- с zoneId=0) — досстанавливаем id по имени. Здесь, а не только в ветке
    -- создания: запись могла существовать, а зона прийти впервые.
    NspResolveZoneId(entry)
    if observed and data.source ~= "peer" and QueuePeerNew then
        local changedLevel = data.level and prevLevel and data.level ~= prevLevel
        -- Смена зоны решается ПО ID, а не по тексту (24.11.2026).
        --
        -- Название зоны локализовано и приходит на языке той сессии, которой
        -- сделана запись: в базе рядом лежат «Тирисфальские леса» (старый
        -- ruRU-клиент) и «Tirisfal» (deDE) — это ОДНА зона с одним id. Текстовое
        -- сравнение объявляло такие записи сменой зоны и слало в канал пустое
        -- обновление при каждой повторной встрече.
        --
        -- Старый id досстанавливаем из текста той же вшитой таблицей: иначе
        -- «id появился впервые» выглядело бы как смена зоны. Текст остаётся
        -- сравнением только когда id нет ни с одной стороны (старые записи).
        local newZoneId = tonumber(data.zoneId) or 0
        local oldZoneId = tonumber(prevZoneId) or 0
        if oldZoneId == 0 and type(prevZone) == "string" and prevZone ~= ""
            and prevZone ~= "?" then
            oldZoneId = ZoneIdByName(prevZone) or 0
        end
        local changedZone
        if newZoneId > 0 and oldZoneId > 0 then
            changedZone = (newZoneId ~= oldZoneId)
        else
            changedZone = data.zone and data.zone ~= "" and data.zone ~= prevZone
        end
        if changedLevel or changedZone then
            local upd = {}
            for k, v in pairs(data) do upd[k] = v end
            upd.isUpdate = true
            upd.observedAt = nowT
            upd.level = data.level or prevLevel
            upd.zone = data.zone or prevZone
            upd.zoneId = data.zoneId or prevZoneId
            QueuePeerNew(db, upd)
        end
    end
    -- Окно перерисовывается на лету (29.11.2026). Раньше TacticalUpdate звался
    -- только на OnShow и на клик по табу, поэтому при ОТКРЫТОМ окне числа на
    -- вкладках стояли на месте, пока в чат шли «Peer in: … new»: выглядело как
    -- «вкладка обмен не растёт». Зовём здесь, в единственной точке записи, —
    -- сама функция решает, показано ли окно, и склеивает вызовы в один.
    if NspRequestRepaint then NspRequestRepaint() end
    return false
end

-- Opt-in, realm-local peer exchange. Received records never re-enter the queue.
-- Канал обмена привязан к ФРАКЦИИ. Сервер не пускает персонажа одной фракции
-- в канал, созданный другой (проверено 10.11.2026: под Ордой вход в общий
-- "nearbyspydata", созданный Альянсом, отклонён сервером).
--
-- Суффикс приклеивается БЕЗ разделителя: подчёркивание в имени канала клиент
-- не принимает (проверено в игре 10.11.2026). Отсюда имена nearbyspya /
-- nearbyspyh, а не nearbyspy_a / nearbyspy_h.
--
-- Обмен между фракциями не теряется: он идёт через сайт, куда обе фракции
-- грузят свои SavedVariables. Канал — это только «здесь и сейчас».
local PEER_CHANNEL_BASE = "nearbyspy"

-- Имена, под которыми аддон сидел раньше. Персонаж мог остаться их членом с
-- прошлых сессий, а пока membership есть, сервер отвечает
-- NOT_ALLOWED_IN_CHANNEL и печатает это в чат. Поэтому: выходим из них при
-- входе, а их сообщения по-прежнему прячем из чата (это тот же протокол).
local PEER_CHANNEL_LEGACY = { "nearbyspydata", "nearbyspydata_a", "nearbyspydata_h" }

-- Суффикс фракции: каналы Альянса и Орды не должны пересекаться.
function PeerFactionSuffix()
    local ok, faction = pcall(UnitFactionGroup, "player")
    if not ok or type(faction) ~= "string" then return "" end
    if faction == "Alliance" then return "a" end
    if faction == "Horde" then return "h" end
    return ""
end

-- Base36 — чтобы имя канала было коротким и детерминированным.

-- Ключ СУТОК по UTC (YYYYMMDD числом). Ротация канала раз в сутки: имя зависит
-- только от даты, поэтому все клиенты, у которых включён этот режим, считают
-- одно и то же имя без обмена версиями.
function PeerDayKey()
    -- ⚠️ os.date("!%Y%m%d") в этом клиенте НЕ отдаёт дату: в живом SV
    -- 14.12.2026 имя канала получилось "nspy0a" — в base36 ушёл ноль, то есть
    -- все клиенты мира сидели бы в одном безымянном канале. Поэтому основной
    -- источник — номер суток UTC из времени сервера: он не зависит ни от
    -- локали, ни от поддержки форматов, ни от часов машины.
    local okT, ts = pcall(function() return GetServerTime() end)
    if okT and tonumber(ts) and tonumber(ts) > 0 then
        return math.floor(tonumber(ts) / 86400)
    end
    -- фолбэки: os.date с UTC-флагом, затем обычный date()
    local ok, d = pcall(function() return os.date("!%Y%m%d") end)
    if ok and type(d) == "string" and tonumber(d) then return tonumber(d) end
    local ok2, d2 = pcall(function() return date("!%Y%m%d") end)
    if ok2 and type(d2) == "string" and tonumber(d2) then return tonumber(d2) end
    -- совсем без времени: сутки считаем по локальным часам клиента
    local ok3, t3 = pcall(function() return time() end)
    if ok3 and tonumber(t3) then return math.floor(tonumber(t3) / 86400) end
    return 0
end

-- Имя канала на СЕГОДНЯ: nspy + base36(номер суток UTC) + суффикс фракции.
-- Номер суток = floor(GetServerTime()/86400): 14.12.2026 → 20801 → base36 "g1t"
-- → "nspyg1ta" для Альянса. Имя меняется ровно в 00:00 UTC.
-- Global on purpose — главный чанк стоит у потолка Lua 5.1 в 200 top-level locals.
-- Версия модуля для имени канала обмена: "1.7.6" -> "176".
-- Берём из метаданных аддона (TOC), фолбэк — "0".
function PeerChanVersion()
    local v
    if type(GetAddOnMetadata) == "function" then
        local ok, r = pcall(GetAddOnMetadata, "NearbySpy", "Version")
        if ok then v = r end
    end
    if not v and C_AddOns and type(C_AddOns.GetAddOnMetadata) == "function" then
        local ok, r = pcall(C_AddOns.GetAddOnMetadata, "NearbySpy", "Version")
        if ok then v = r end
    end
    if type(v) ~= "string" or v == "" then v = "0" end
    local digits = v:gsub("[^%d]", "")
    if digits == "" then digits = "0" end
    return digits
end

-- PeerAddonVersion() — своя версия АДДОНА строкой из TOC («1.7.9»). Для
-- служебного hello (H;<версия>): PeerChanVersion() отдаёт только цифры, и по
-- ним версии не сравнить («1710» vs «179»).
function PeerAddonVersion()
    local v
    if type(GetAddOnMetadata) == "function" then
        local ok, r = pcall(GetAddOnMetadata, "NearbySpy", "Version")
        if ok then v = r end
    end
    if not v and C_AddOns and type(C_AddOns.GetAddOnMetadata) == "function" then
        local ok, r = pcall(C_AddOns.GetAddOnMetadata, "NearbySpy", "Version")
        if ok then v = r end
    end
    if type(v) ~= "string" or v == "" then v = "0" end
    return (v:gsub("[^%w%.]", ""))
end

-- PeerSendHello(db) — служебный пакет H;<версия> в постоянный канал nspyexch,
-- один раз за сессию: по нему видно, кто онлайн и на какой версии аддона.
-- Пакет: H;<версия>;<слот отправки>;<занятые слоты>;<служебный занят 0/1>.
-- Если служебный отбил (код 4/7 — на Альянсе его «залипает») или в него ещё
-- не вошли — шлём в СВОЙ активный слот данных: новые клиенты состоят во всех
-- трёх и слышат его; старые сборки пакет всё равно не понимают.
-- Мимо PeerWireSend: у него фолбэк по слотам и счётчики обмена (e7/relogN),
-- а hello — не данные и машину канала опускать не должно.
function PeerSendHello(db)
    if type(db) ~= "table" or db.peerEnabled == false then return false end
    if peerStats.helloDone then return true end
    local svc = (type(NspServiceChannel) == "function") and NspServiceChannel() or nil
    local svcCh = 0
    if svc and type(GetChannelName) == "function" then
        local okS, idS = pcall(GetChannelName, svc)
        if okS then svcCh = tonumber(idS) or 0 end
    end
    -- Что шлём: версия; номер слота, в который шлём; какие слоты заняты
    -- (индексы 1..N через запятую); занят ли служебный канал.
    local sendIdx, joinedStr = 0, ""
    if type(PeerChannelNames) == "function" then
        local names = PeerChannelNames()
        local active = (type(PeerChannelName) == "function") and PeerChannelName() or nil
        local list = {}
        for i = 1, #names do
            if names[i] == active then sendIdx = i end
            local id = 0
            if type(NspChanId) == "function" then
                id = NspChanId(names[i]) or 0
            elseif type(GetChannelName) == "function" then
                local okI, cid = pcall(GetChannelName, names[i])
                if okI then id = tonumber(cid) or 0 end
            end
            if id > 0 then list[#list + 1] = tostring(i) end
        end
        joinedStr = table.concat(list, ",")
    end
    local payload = "H;" .. tostring((type(PeerAddonVersion) == "function") and PeerAddonVersion() or "0")
        .. ";" .. tostring(sendIdx) .. ";" .. joinedStr .. ";" .. ((svcCh > 0) and "1" or "0")
    local function sendTo(ch)
        local ok, res = false, nil
        local api = C_ChatInfo
        if api and type(api.SendAddonMessage) == "function" then
            ok, res = pcall(api.SendAddonMessage, NSP_CONST.PEER_PREFIX, payload, "CHANNEL", ch)
        elseif type(SendAddonMessage) == "function" then
            ok, res = pcall(SendAddonMessage, NSP_CONST.PEER_PREFIX, payload, "CHANNEL", ch)
        end
        local code = tonumber(res)
        return ok and (res == nil or res == true or code == 0), res
    end
    local good, res, via = false, nil, nil
    if svcCh > 0 and not peerStats.helloSvcRefused then
        good, res = sendTo(svcCh)
        via = "svc"
        if not good then
            local num = tonumber(res)
            if num == 7 or num == 4 then peerStats.helloSvcRefused = true end
        end
    end
    if not good then
        local aname = (type(PeerChannelName) == "function") and PeerChannelName() or nil
        local aid = 0
        if aname and type(GetChannelName) == "function" then
            local okA, ca = pcall(GetChannelName, aname)
            if okA then aid = tonumber(ca) or 0 end
        end
        if aid > 0 then
            good, res = sendTo(aid)
            via = "slot"
        end
    end
    db.debug = db.debug or {}
    db.debug.helloOut = payload
    db.debug.helloAt = time()
    db.debug.helloCode = tostring(res)
    db.debug.helloVia = via
    if good then
        peerStats.helloDone = true
        peerStats.helloQueued = false
    end
    return good
end

-- PeerHelloStart() — один раз за сессию: дождаться служебного канала (он
-- входит с паузой 5 с) и отправить hello; до 7 попыток по 5 с.
function PeerHelloStart()
    if peerStats.helloDone or peerStats.helloQueued then return end
    peerStats.helloQueued = true
    local function attempt(n)
        n = tonumber(n) or 0
        local db = (type(GetDB) == "function") and GetDB() or nil
        if not db or db.peerEnabled == false then
            peerStats.helloQueued = false
            return
        end
        if PeerSendHello(db) then return end
        if n < 6 and type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            C_Timer.After(5, function() attempt(n + 1) end)
        else
            peerStats.helloQueued = false
        end
    end
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(8, function() attempt(0) end)
    else
        attempt(0)
    end
end

-- Слоты ПЕРЕДАЧИ ДАННЫХ — три ВРЕМЕННЫХ канала: nspyexch1, nspyexch2,
-- nspyexch3 + суффикс фракции. Временного канала нет в меню клиента «Чаты»
-- (там видны только постоянные), поэтому данные идут через них. Пробуем по
-- кругу: отказавшее имя помечается мёртвым на 30 минут (NSP_CHAN.dead), вход
-- и отправка идут в первое живое, приём — из всех, в которых состоим.
-- Решение владельца 20.12.2026.
NSP_CHAN_SLOTS = { "nspyexch1", "nspyexch2", "nspyexch3" }

-- Служебный канал (ПОСТОЯННЫЙ): nspyexch + фракция. Только для служебных
-- сообщений (самопроверка Z0), данные через него не идут. Держим членство
-- (JoinPermanentChannel) — в нём сидят прежние сборки.
NSP_SERVICE_CHANNEL = "nspyexch"

function PeerChannelNames()
    local f = PeerFactionSuffix()
    local out = {}
    for i = 1, #NSP_CHAN_SLOTS do out[i] = NSP_CHAN_SLOTS[i] .. f end
    return out
end

-- NspServiceChannel() — имя служебного (постоянного) канала.
function NspServiceChannel()
    return NSP_SERVICE_CHANNEL .. (PeerFactionSuffix and PeerFactionSuffix() or "")
end

-- NspIsPermanentSlot(name) — служебный канал держим постоянным (permanent).
function NspIsPermanentSlot(name)
    return name == NspServiceChannel()
end

-- NspJoinSlot(name) — вход в канал: служебный постоянный (JoinPermanentChannel),
-- слоты данных — временные (JoinTemporaryChannel; JoinChannelByName резерв).
function NspJoinSlot(name)
    if NspIsPermanentSlot(name) and type(JoinPermanentChannel) == "function" then
        return JoinPermanentChannel(name)
    end
    if type(JoinTemporaryChannel) == "function" then
        return JoinTemporaryChannel(name)
    end
    if type(JoinChannelByName) == "function" then
        return JoinChannelByName(name)
    end
end

-- PeerChannelName() — АКТИВНОЕ имя ДАННЫХ (первое живое из слотов nspyexch1..3).
function PeerChannelName()
    if type(NspChanActive) == "function" then
        return NspChanActive()
    end
    return (NSP_CHAN_SLOTS[1] or "nspyexch1") .. PeerFactionSuffix()
end

-- Совместимость: прежняя «запасная» = второй слот.
function PeerChannelBackupName()
    return (NSP_CHAN_SLOTS[2] or "nspyexch2") .. PeerFactionSuffix()
end

-- PeerLeaveOldChannels() — выйти из ПРЕЖНИХ каналов обмена: старого nearbyspya и
-- всех суточных nspy<base36-дата><фракция>, кроме сегодняшнего.
-- Зачем: канал на сутки пересоздаётся, а покинуть вчерашний некому — аддон
-- остаётся его членом до перезахода в игру, и список каналов пухнет (владелец,
-- 14.12.2026: «выходить явно из nearbyspya и всех возможных каналов с датами
-- nspy----»). Перебираем каналы персонажа через GetChannelName(index).
-- Возвращает список покинутых имён.
function PeerLeaveOldChannels()
    local left = {}
    local dbg = {}
    if type(GetChannelName) ~= "function" or type(LeaveChannelByName) ~= "function" then
        peerStats.leaveDbg = "no api gn=" .. tostring(type(GetChannelName))
            .. " lc=" .. tostring(type(LeaveChannelByName)) .. " byid="
            .. tostring(type(LeaveChannelByID))
        return left
    end
    local today = PeerChannelName()
    -- ⚠️ Ядро имени БЕЗ суффикса фракции: если UnitFactionGroup в этот момент
    -- не отдал фракцию, PeerChannelName() вернёт "nspyg1t", а сегодняшний канал
    -- называется "nspyg1th" — и сравнение «nm ~= today» пропустило бы свой же
    -- канал в выход (сообщение владельца 14.12.2026: «новый код выходит из
    -- текущего чата»). Поэтому сверяем и ядро, и номер канала.
    local todayCore = "nspy" .. (PeerB36 and PeerB36(PeerDayKey()) or "")
    local okId, todayId = pcall(GetChannelName, today)
    if not okId then todayId = nil end
    local legacy = PeerChannelLegacy()
    -- «Наш суточный» = nspy + base36(номер суток UTC) + необязательный суффикс
    -- фракции. Просто «начинается с nspy» нельзя: владелец создал себе канал
    -- "nspya" вручную (15.12.2026) — такой аддон трогать не должен.
    local function IsDayChannel(nm)
        if type(NspIsOurChannel) == "function" then return NspIsOurChannel(nm) end
        local tail = nm:sub(5)
        if tail == "" then return false end
        local cands = { tail }
        local last = tail:sub(-1)
        if last == "a" or last == "h" then cands[2] = tail:sub(1, -2) end
        for _, c in ipairs(cands) do
            if c ~= "" and c:match("^[0-9a-z]+$") then
                local n = tonumber(c, 36)
                -- 20000 — середина 2024, 30000 — примерно 2052 год
                if n and n >= 20000 and n <= 30000 then return true end
            end
        end
        return false
    end
    for i = 1, 20 do
        -- GetChannelName(i) по индексу отдаёт ДВА значения (id, имя) — берём
        -- имя, а не первое (раньше nm = id-число, type(nm) ~= "string", и цикл
        -- не выходил НИ ИЗ ОДНОГО канала: живой SV 15.12.2026 — после релиза
        -- 1.7.7 в списке остались nspy176a и nspy177a, chanLeft пуст).
        local ok, a1, a2 = pcall(GetChannelName, i)
        local nm = (type(a2) == "string" and a2) or (type(a1) == "string" and a1) or nil
        dbg[#dbg + 1] = i .. "=" .. tostring(a1) .. "/" .. tostring(a2)
        if ok and nm and nm ~= "" then
            local isOurs = (nm == legacy) or IsDayChannel(nm)
            -- Сравнения ТОЧНЫЕ: префиксное «nm:sub(1, #todayCore) == todayCore»
            -- ловит вчерашние каналы с той же начальной частью (todayCore
            -- "nspy1" — префикс канала "nspy111a") и не даёт из них выйти.
            local keepSlot = false
            if type(PeerChannelNames) == "function" then
                local kn = PeerChannelNames()
                for k = 1, #kn do if nm == kn[k] then keepSlot = true break end end
            end
            if not keepSlot and type(NspServiceChannel) == "function" then
                if nm == NspServiceChannel() then keepSlot = true end
            end
            local isToday = (nm == today) or keepSlot or (nm == todayCore)
                or (nm == todayCore .. "a") or (nm == todayCore .. "h")
                or (todayId ~= nil and i == todayId)
            if isOurs and not isToday then
                pcall(LeaveChannelByName, nm)
                left[#left + 1] = nm
            else
                dbg[#dbg + 1] = "skip " .. tostring(nm)
                    .. (isOurs and " today" or " notours")
            end
        end
    end
    peerStats.leaveDbg = (table.concat(dbg, " "):sub(1, 220)) .. " | left=" .. table.concat(left, ",")
    return left
end

-- Прежнее постоянное имя (до ротации). В него больше НЕ входим и не слушаем
-- (канал мёртвый), но имя нужно, чтобы выйти из него, если персонаж там остался.
function PeerChannelLegacy()
    return PEER_CHANNEL_BASE .. PeerFactionSuffix()
end
-- Протокол отправки — N7: компактные поля (20.11.2026).
-- N6 кодировал одним символом класс/расу/фракцию и игру; N7 делает то же с
-- миром (код вместо 22 байт имени в КАЖДОМ сообщении) и временем (base36
-- вместо 10 цифр unix-тайма), а имя зоны отправляет один раз на зону за сессию.
-- Замер по живому SV (34 581 peer-запись): сообщение с одной записью 90 → 45
-- байт, записей в 240-байтовое сообщение 2.7 → 5.3 при том же интервале.
-- N5 — переходный режим для старых клиентов: поля текстом, мир текстом.
-- ⚠️ Отправки в формате N6 больше НЕТ: раскладка записи у N6 и N7 одна, и
-- «N6 с новыми полями» старый клиент прочитал бы как мир "a" вместо имени —
-- то есть испортил бы данные, а не просто не понял их. Выбор для старых
-- клиентов — N7 (поймут те, кто обновился) или N5 (поймут все): /nspy peer proto.
-- Приём у нас держит ВСЁ от N2 до N7, поэтому чужие записи слышны в любой
-- раскладке, включая N6 от клиентов прошлой версии.
local PEER_PROTO = "N7"

-- PEER_TTL: сколько секунд запись ждёт своей отправки, прежде чем сгореть.
-- Было 120, и этого не хватало (живой SV 15.11.2026: пять записей «expired
-- before send» в одну секунду — они встали в очередь в 23:08, а отправиться
-- смогли только в 23:10, потому что два батча по три записи при интервале 7 с
-- физически не успевают за две минуты). 600 с покрывают всплеск после /who-скана
-- и остаются конечными: зависшая запись всё равно не копится в очереди вечно.
--
-- PEER_QUEUE_MAX 60 → 150 (04.12.2026). Потолок был МЕНЬШЕ одной пачки /who:
-- ответ на скан приносит 50 новых записей за раз («/who ?: list 50, new 45»),
-- два подряд за семь секунд — сотня, и очередь вставала на 60 и дропала
-- (живой SV 04.12: dropped=275 при sent=557 за сессию, 62 строки «Peer queue
-- full» за 34 секунды). Ёмкость в три пачки плюс прежний слив дают запас:
-- 150 записей уходят за считанные минуты, а TTL 600 с по-прежнему срезает
-- зависшее. Память очереди — 150 маленьких таблиц, на фоне базы это ничто.
local PEER_QUEUE_MAX, PEER_TTL = 150, 600
-- Очередь ОТВЕТОВ на запрос (Q1) считается отдельно от рядовых встреч
-- (27.11.2026). Раньше действовал общий потолок 60: ответ на сотни записей
-- вытеснил бы из очереди все живые встречи, а сам упёрся бы в тот же потолок
-- на 60-й записи. Теперь у ответов своя ёмкость и своя жизнь:
--   • ёмкость 640 — ответ на ASK_ROWS (600) строк влезает целиком с запасом;
--   • TTL 1500 с — ответы встают в очередь ЗАЛПОМ, и при серверном троттлинге
--     (интервал 15 с вместо 1.2) 60 сообщений растягиваются на 15 минут;
--     обычные 600 с убили бы последнюю треть неотправленной;
--   • вытеснению ответы не подлежат: сотни записей от пира несоизмеримо дороже
--     одной встречи, которую можно увидеть снова.
-- Сами числа — в NSP_CONST (PEER_ANSWER_MAX / PEER_ANSWER_TTL): главный чанк
-- стоит у потолка Lua 5.1 в 200 локалов, свободных оставалось два.
-- Очередь снапшотов экипировки: короче, чем у встреч, потому что пакет весит
-- втрое больше (133 против 47 байт) и разгружается только в простое канала.
local PEER_GEAR_QUEUE_MAX = 24
-- Интервал между сообщениями. Обычно 10 сек (не спамим канал зря), но при
-- большой очереди — 4 сек: /who-скан выдаёт десятки записей залпом, а при
-- 10 сек уходит лишь 24/мин, и очередь переполнялась (живой лог 10.11.2026:
-- 43 записи, «queue full»). 15 сообщений в минуту для канала — не флуд.
local PEER_GAP, PEER_GAP_BUSY, PEER_BUSY_LEN = 10, 7, 20
-- Интервал после троттлинга и время, через которое он «протухает».
-- Сервер на этом канале держит примерно 10 сообщений в минуту (живые метки:
-- медиана между отправками 6 секунд, троттлинг на 5 из 18 отправок). Поэтому
-- обычный интервал 7 секунд, а после отказа — 15: лучше отправить пачку позже,
-- чем получить отказ и потерять записи (в живом прогоне ушло 39 dropped).
local PEER_GAP_THROTTLED = 15
local PEER_THROTTLE_TTL = 90
-- Интервал между сообщениями. Обычно 10 сек (не спамим канал зря), при большой
-- очереди — 7 сек: 60 записей/мин сервер не держит, он троттлит.
-- Допустимое расхождение часов у отправителя пакета N4. Больше — отказ:
-- «пакет из будущего» иначе навсегда перебивал бы все обновления.
local PEER_CLOCK_SKEW = 3600
-- Сколько записей максимум в одной пачке N5. Ограничение по БАЙТАМ считает
-- сборщик пачки (PEER_PAYLOAD_MAX), это — защита от абсурда на приёме.
local PEER_BATCH_MAX = 5
-- Разделитель записей в пачке. НЕ '|': сервер отклоняет сообщение с ним как
-- «Invalid escape code in chat message» (проверено в игре 10.11.2026 — пачка с
-- '|' не уходила вовсе: sent=0, queue росла). Запятая не escape-символ и не
-- встречается ни в одном имени/зоне живого файла (16 138 записей).
local PEER_BATCH_SEP = ","
-- Разделитель ПОЛЕЙ внутри хвоста записи. Обязан отличаться от
-- PEER_BATCH_SEP: иначе имя зоны в хвосте склеивается с разделителем записей —
-- живой прогон дал «…;1000;Степи,Кэрол;e;25…», где «Степи» читалась как
-- отдельная запись. '~' не встречается в данных (проверено) и не escape-символ.
local PEER_TAIL_SEP = "~"
local peerQueue, peerQueued, peerSent = {}, {}, {}

-- PeerItemLabel(it) — как называть элемент очереди в логе.
-- В очереди лежат ДВА разных вида: записи о встречах (`rec`, есть `name`) и
-- управляющие пакеты вроде запроса Q1 (`raw`, имя «?»). Пока имя было одно,
-- потеря запроса писалась как «Peer queue full: dropped ?» — по такой строке
-- нельзя отличить управляющий пакет от рядовой записи, и в отчёте 26.11.2026
-- это дало ложное «отказов ноль» при askSent=0 и askOut=2.
function PeerItemLabel(it)
    if type(it) ~= "table" then return "?" end
    if type(it.raw) == "string" then return it.label or ("request " .. it.raw) end
    return it.name or "?"
end

-- PeerEvictIndex() — индекс самой старой РЯДОВОЙ записи в очереди; 0 = таких нет.
-- Управляющие пакеты (Q1) вытеснению НЕ подлежат: запрос стоит несравнимо
-- дороже одной встречи — он приводит десятки записей от пира, а встреча одна.
-- Записи добавляются в хвост, поэтому первая найденная рядовая — самая старая.
-- Ответы на чужой запрос (есть `ans`) тоже не вытесняются: они пришли залпом
-- на сотни строк, и потеря одной из них означает дыру в ответе, который пир уже
-- собрал и отправил (27.11.2026).
function PeerEvictIndex()
    for i = 1, #peerQueue do
        local it = peerQueue[i]
        if type(it.raw) ~= "string" and not it.ans then return i end
    end
    return 0
end

-- PeerQueueCounts() — сколько в очереди рядовых записей и сколько ответов.
-- Два потолка вместо одного: живые встречи (PEER_QUEUE_MAX) и ответы на запрос
-- (PEER_ANSWER_MAX). Общий потолок 60 не давал ответу на сотни строк встать в
-- очередь вовсе, а поднятие общего пустило бы /who-скан на 50 человек в ту же
-- очередь, что и сотни чужих записей.
function PeerQueueCounts()
    local ordinary, answers = 0, 0
    for i = 1, #peerQueue do
        if peerQueue[i].ans then answers = answers + 1 else ordinary = ordinary + 1 end
    end
    return ordinary, answers
end

-- Per-session peer counters/state. Kept in ONE table on purpose: the main chunk
-- of this file sits at the Lua 5.1 ceiling of 200 locals, so every new
-- top-level local breaks the whole addon at compile time.
peerStats = {sent = 0, received = 0, merged = 0, dropped = 0, seen = 0, valid = 0, rejected = 0,
    foreign = 0, selfEcho = 0, inStart = 0, inCount = 0, lastSend = 0, rejectLogged = {}, lastNoChannel = 0,
    leftStale = nil, zoneSent = {}, gearQueue = {}, gearSent = {}}

-- PeerThrottled — сервер отказал принимать сообщения так часто
-- ("THROTTLED" в CHANNEL_MSG_CHANNEL_NOTICE). Реагируем на СИГНАЛ сервера, а не
-- на свой расчёт лимита: на живых метках интервал 4-6 секунд давал троттлинг на
-- 5 из 18 отправок и 39 потерянных записей. Теперь после отказа ждём дольше, а
-- через PEER_THROTTLE_TTL возвращаемся к обычному интервалу — поток мог
-- утихнуть.
function PeerThrottled()
    peerStats.throttled = (peerStats.throttled or 0) + 1
    peerStats.throttleUntil = time() + PEER_THROTTLE_TTL
    D(("Peer throttled by server, backing off to %ds (total %d)"):format(
        PEER_GAP_THROTTLED, peerStats.throttled))
end

local peerChatVisible = false -- session-only diagnostic; never persist raw traffic

-- PeerChannelMembers() — сколько участников в НАШЕМ канале по данным клиента.
-- "?" — API нет; 0 — канал присоединён, но в нём никого (тогда нули приёма —
-- не поломка, а отсутствие собеседников).
function PeerChannelMembers()
    local id = GetChannelName(PeerChannelName())
    if not id or id == 0 then return "no join" end
    if type(GetNumChannelMembers) ~= "function" then return "?" end
    local ok, n = pcall(GetNumChannelMembers, tonumber(id) or 0)
    if not ok then return "?" end
    return tonumber(n) or "?"
end

-- PeerChannelList() — присоединённые каналы, в имени которых есть наша база.
-- Строкой, потому что в SV это читается глазами: "1:Оборона,6:nearbyspya".
function PeerChannelList()
    -- GetChannelList в этом клиенте нет (живой SV 12.12.2026: "no list"),
    -- зато GetChannelName(index) отвечает по номеру — перебираем индексы и
    -- собираем фактические каналы персонажа, а не догадки.
    local out = {}
    if type(GetChannelList) == "function" then
        -- поток значений (id, имя, …) → таблица, шаг 3 — см. PeerListed
        local ok, l = pcall(function() return { GetChannelList() } end)
        if ok and type(l) == "table" then
            for i = 1, #l, 3 do
                local cid, cname = l[i], l[i + 1]
                if type(cname) == "string" and cname ~= "" then
                    out[#out + 1] = tostring(cid) .. ":" .. cname
                end
            end
        end
    end
    if #out == 0 and type(GetChannelName) == "function" then
        for i = 1, 12 do
            local ok, nm, cid = pcall(GetChannelName, i)
            if ok and type(nm) == "string" and nm ~= "" then
                out[#out + 1] = tostring(cid or i) .. ":" .. nm
            end
        end
    end
    return (#out > 0) and table.concat(out, ",") or "none"
end

-- Snapshot of peer counters into SavedVariables.
-- peerStats lives in memory only, so a plain logout used to wipe every trace
-- of channel activity: the SV showed source="peer" only for players that were
-- genuinely new, and nothing at all when a peer record merely refreshed an
-- existing row. db.debug.peer keeps the counters (no raw traffic, no names
-- beyond lastSender) and is written together with the rest of the SV.
PeerSync = function()
    local ok, db = pcall(GetDB)
    if not ok or type(db) ~= "table" then return end
    if type(db.debug) ~= "table" then return end
    -- GetChannelName returns TWO values (id, display name). Inside tonumber()
    -- that second return lands in tonumber's BASE argument and raises
    -- "bad argument #2 to 'tonumber' (number expected, got string)" — the
    -- whole call then aborts inside somebody else's pcall. Assign to a local
    -- first: an assignment keeps only the first value.
    local channelId = GetChannelName(PeerChannelName())
    -- Orphan-буфер живёт в NSP_INSPECT (свой файл), а кладём его числа в
    -- db.debug.peer: там вся peer-диагностика, и по SV видно эффект правки без
    -- входа в игру.
    local orphanStats = nil
    if NSP_INSPECT and type(NSP_INSPECT.OrphanStats) == "function" then
        local okO, s = pcall(NSP_INSPECT.OrphanStats)
        if okO and type(s) == "table" then orphanStats = s end
    end
    db.debug.peer = {
        enabled = db.peerEnabled and true or false,
        channel = tonumber(channelId) or 0,
        -- Имя своего канала (фракционное, с 10.11.2026): по SV видно, в каком
        -- именно канале сидел персонаж, не заходя в игру.
        channelName = PeerChannelName(),
        queued = #peerQueue,
        sent = peerStats.sent, received = peerStats.received,
        merged = peerStats.merged, dropped = peerStats.dropped,
        seen = peerStats.seen, valid = peerStats.valid,
        rejected = peerStats.rejected, foreign = peerStats.foreign,
        -- Диагностика канала (12.12.2026): сколько канальных строк дошло вообще
        -- и сколько совпало с НАШИМ именем. Раньше ни то, ни другое в SV не
        -- попадало, поэтому «в канал не пишут» и «имя канала не совпало»
        -- выглядели одинаково — оба нулями.
        chanAny = peerStats.chanAny or 0, chanSeen = peerStats.chanSeen or 0,
        -- самопроверка приёма (12.12.2026): своя метка вернулась эхом или нет
        selfProbe = type(db.debug) == "table" and db.debug.selfProbe or nil,
        -- служебное hello (21.12.2026): сколько чужих версий услышали за сессию
        helloIn = peerStats.helloIn or 0,
        -- Состав канала (12.12.2026): без числа участников вопрос «мы правда в
        -- канале?» не решается — `channel=6` и `peerJoin ok=true` одинаковы и
        -- для живого канала, и для пустого. chanMembers=0 (или "?") при живом
        -- id означает, что слушать некого.
        -- через `and` — срез функции работает и без помощников (тесты режут
        -- только снимок, а не весь файл)
        chanVis = type(db.debug) == "table" and db.debug.chanVis or nil,
        -- id нашего канала в момент снимка: 0 = не в канале. Отличает
        -- «вход не выполнился» от «GetChannelName не находит по имени».
        chanBackupId = (type(GetChannelName) == "function"
            and type(PeerChannelBackupName) == "function"
            and tonumber((GetChannelName(PeerChannelBackupName()))) or 0) or 0,
        chanIdNow = (type(GetChannelName) == "function"
            and tonumber((GetChannelName(PeerChannelName()))) or 0) or 0,
        -- три постоянных слота (17.12.2026): id каждого и какие помечены мёртвыми
        chanSlots = (function()
            if type(PeerChannelNames) ~= "function" or type(GetChannelName) ~= "function" then return nil end
            local nm = PeerChannelNames()
            local out = {}
            for si = 1, #nm do
                out[#out + 1] = nm[si] .. "=" .. tostring((tonumber((GetChannelName(nm[si]))) or 0))
            end
            return table.concat(out, ",")
        end)(),
        chanDead = (function()
            local st = (type(NspChanState) == "function") and NspChanState() or nil
            if not st or type(st.dead) ~= "table" then return nil end
            local nowT = time()
            local out = {}
            for nm2, untilT in pairs(st.dead) do
                if type(untilT) == "number" and untilT > nowT then
                    out[#out + 1] = nm2 .. "@" .. tostring(math.floor(untilT - nowT)) .. "s"
                end
            end
            if #out == 0 then return nil end
            return table.concat(out, ",")
        end)(),
        viaBackup = peerStats.viaBackup or 0,
        slotsReset = peerStats.slotsReset or nil,
        viaBackupName = peerStats.viaBackupName or nil,
        -- чем закончилась каждая попытка входа (temp/permanent/by-name)
        joinTried = (type(db.debug) == "table" and type(db.debug.peerJoin) == "table")
            and db.debug.peerJoin.tried or nil,
        ownFaction = (UnitFactionGroup and select(1, UnitFactionGroup("player"))) or "?",
        joinVia = type(db.debug) == "table" and type(db.debug.peerJoin) == "table"
            and db.debug.peerJoin.via or nil,
        joinTries = peerStats.joinTries or 0,
        joinWhy = type(db.debug) == "table" and db.debug.joinWhy or nil,
        sendCode = type(db.debug) == "table" and db.debug.peerSendCode or nil,
        e7 = peerStats.e7 or 0,
        viaWhisper = peerStats.viaWhisper or 0,
        chanRefused = peerStats.chanRefused and true or false,
        outRestricted = (PeerOutRestricted and PeerOutRestricted()) or nil,
        -- имя канала на сегодня (меняется в 00:00 UTC) и признак входа в
        -- legacy-канал для приёма от старых сборок
        chanName = (type(PeerChannelName) == "function") and PeerChannelName() or nil,
        -- какие прежние каналы обмена покинули при этом входе (через запятую)
        chanLeft = peerStats.chanLeft,
        -- машина канала: состояние, причина и последние 8 переходов
        chanState = peerStats.chanState,
        chanWhy = peerStats.chanWhy,
        chanLog = peerStats.chanLog,
        leaveDbg = peerStats.leaveDbg,
        chanLegacy = (type(PeerChannelLegacy) == "function") and PeerChannelLegacy() or nil,
        chanNoticeN = peerStats.noticeN or 0,
        -- сколько раз сторож неподтверждённого входа гнал перецикл
        noticeGuard = peerStats.noticeGuard or 0,
        -- сколько раз делали полный перецикл канала и когда последний раз
        relogN = peerStats.relogN or 0,
        chanNoticeLast = peerStats.noticeLast,
        chanMembers = (PeerChannelMembers and PeerChannelMembers()) or "?",
        chanList = (PeerChannelList and PeerChannelList()) or "?",
        selfEcho = peerStats.selfEcho,
        -- Отказы сервера на частоте («THROTTLED»). Без этого поля счётчик жил
        -- только в памяти, и обещанная по нему диагностика в SV не появлялась:
        -- отличить «сервер отказывал» от «нечего было отправлять» было нельзя.
        throttled = peerStats.throttled or 0,
        throttleUntil = peerStats.throttleUntil,
        lastSender = peerStats.lastSender,
        chanNames = type(db.debug) == "table" and db.debug.chanNames or nil,
        chat = peerChatVisible and true or false,
        -- Снапшоты экипировки/билда (20.11.2026). Без этих полей вся
        -- диагностика gear жила только в памяти: в SV не было видно ни
        -- отправленных, ни принятых, ни причин отказа — ровно та же ошибка,
        -- что была с throttled. Длину очереди берём из peerStats, а не из
        -- локального peerQueue: очередь gear лежит там же.
        gearQueued = (type(peerStats.gearQueue) == "table") and #peerStats.gearQueue or 0,
        gearSent = peerStats.gearSentCount or 0,
        gearIn = peerStats.gearIn or 0,
        gearOrphan = peerStats.gearOrphan or 0,
        gearStale = peerStats.gearStale or 0,
        gearBad = peerStats.gearBad or 0,
        gearEmpty = peerStats.gearEmpty or 0,
        gearExpired = peerStats.gearExpired or 0,
        gearDropped = peerStats.gearDropped or 0,
        gearReplaced = peerStats.gearReplaced or 0,
        timerErr = peerStats.timerErr or 0,
        timerErrLast = peerStats.timerErrLast,
        gearOff = db.peerGearOff and true or false,
        -- Записи, приехавшие ВНУТРИ пачек. Без этого поля «seen» (сообщения)
        -- и «valid» (записи) расходились без объяснения, а счётчик жил только
        -- в памяти — тот же дефект, что был у gear-полей и throttled.
        batchIn = peerStats.batchIn or 0,
        -- Диагностика приёма снапшотов (22.11.2026): причины тихих отказов и
        -- состав канала по протоколам. Без них «gearIn=0» не отличить от
        -- «G7 не приходит» — а это разные диагнозы с разными действиями.
        gearDrop = peerStats.gearDrop,
        gearSample = db.debug.gearSample,
        kinds = peerStats.kinds,
        gearNoRealm = peerStats.gearNoRealm or 0,
        gearRealmGuessed = peerStats.gearRealmGuessed or 0,
        gearOrphanFixed = peerStats.gearOrphanFixed or 0,
        gearAmbiguous = peerStats.gearAmbiguous or 0,
        -- Orphan-буфер (25.11.2026): снапшот, пришедший раньше записи о встрече,
        -- больше не теряется. Видно три числа: сколько отложено (buffered),
        -- сколько усыновлено (adopted), сколько ждёт прямо сейчас (held) и
        -- сколько протухло, не дождавшись строки (expired). Без них «gearIn
        -- растёт» не отличить от «снапшоты лежат в буфере и протухают».
        gearBuffered = peerStats.gearBuffered or 0,
        gearAdopted = (orphanStats and orphanStats.adopted) or 0,
        gearOrphanHeld = (orphanStats and orphanStats.held) or 0,
        gearOrphanExpired = (orphanStats and orphanStats.expired) or 0,
        -- Запрос базы у пиров (Q1, 24.11.2026). Без этих полей вся диагностика
        -- запроса жила бы только в памяти до логаута — ровно та же ошибка, что
        -- была с throttled и gear-счётчиками: в кольце строка есть, в файле
        -- ничего.
        askSent = peerStats.askSent or 0,
        askReqIn = peerStats.askReqIn or 0,
        askIgnored = peerStats.askIgnored or 0,
        askQueued = peerStats.askQueued or 0,
        askGearQueued = peerStats.askGearQueued or 0,
        askSkipped = peerStats.askSkipped or 0,
        askEmpty = peerStats.askEmpty or 0,
        askIn = peerStats.askIn or 0,
        -- Строки ответа, не вставшие в очередь из-за её ёмкости (27.11.2026).
        -- Отдельно от askSkipped: skipped — это «не стали собирать» (окно,
        -- фильтры), а здесь ответ пира уже собран и потерян на нашей стороне.
        askDroppedRows = peerStats.askDroppedRows or 0,
        -- Ответы ЧУЖИМ nonce (и пакеты A1 без своего запроса). Отдельный
        -- счётчик, потому что это и есть работа нового тега: посторонний
        -- клиент такие пакеты выбрасывает, и в SV должно быть видно, что они
        -- приходили, а не «в канале тишина».
        askStray = peerStats.askStray or 0,
        -- Запрос, истёкший в очереди неотправленным (26.11.2026). Отдельно от
        -- dropped: потеря управляющего пакета лишает десятков записей, и её
        -- нельзя смешивать с потерей одной встречи.
        askExpired = peerStats.askExpired or 0,
        -- Транспорт (26.11.2026): сколько отправлено аддон-сообщением и сколько
        -- старым каналом, сколько принято по префиксу, сколько отправлено
        -- таймером. Без них «sent растёт» не отличает новый путь от старого, а
        -- «тишина в приёме» — «префикс не сработал» от «никто не слал».
        viaAddon = peerStats.viaAddon or 0,
        viaChannel = peerStats.viaChannel or 0,
        addonIn = peerStats.addonIn or 0,
        timerSent = peerStats.timerSent or 0,
        timerFail = peerStats.timerFail or 0,
        -- Работает ли таймер ВООБЩЕ (26.11.2026): в живом SV timerSent был 0 при
        -- живых отправках, и вопрос «таймер молчит или просто ничего не смог
        -- отправить» не имел ответа. timerTicks отвечает прямо: тики идут —
        -- таймер жив; тиков 0 — не запустился.
        timerTicks = peerStats.timerTicks or 0,
        -- адаптивный тормоз: режим, входящий поток и сколько тиков отправка
        -- была придержана — по этим числам видно, сработала ли защита (07.12.2026)
        brakeMode = peerStats.brakeMode or "normal",
        brakeRate = peerStats.inRate or 0,
        brakeHeld = peerStats.brakeHeld or 0,
        timerOn = peerStats.timerOn and 1 or 0,
        -- Адресные запросы (24.11.2026): сколько запросов отправлено и сколько
        -- сейчас открыто. При обходе пиров по очереди это главные числа —
        -- по ним видно, чей ответ ещё не пришёл.
        askOut = peerStats.askOut or 0,
        askNotMe = peerStats.askNotMe or 0,
        askWrongSender = peerStats.askWrongSender or 0,
        askLastFrom = peerStats.askLastFrom,
        askPending = (type(peerStats.askPending) == "table") and true or false,
    }
end

-- NspCut — обрезать строку до n БАЙТ, не разрывая символ UTF-8.
--
-- `string.sub` считает БАЙТЫ, поэтому кириллица, CJK и умляуты режутся
-- пополам, и в SavedVariables остаётся байт-огрызок. Живой файл 25.11.2026
-- содержал 6 таких мест (кольцо печати, тултипы предметов) — файл перестаёт
-- быть валидным UTF-8: Python-парсер выгрузки читает errors="replace" и терпит,
-- а Go на сайте подставил бы U+FFFD, то есть испортил бы текст молча.
--
-- Идём от конца отрезанной части: на ASCII-байте граница целая; на
-- continuation-байте (0x80..0xBF) отступаем назад; на lead-байте (0xC0..0xF4)
-- последовательность началась и не закончилась — отбрасываем её целиком.
-- Глобальная функция: главный чанк на 197 локалах из 200 в Lua 5.1.
function NspCut(s, n)
    if type(s) ~= "string" or type(n) ~= "number" or n < 1 then return s end
    if #s <= n then return s end
    local cut = s:sub(1, n)
    local i = #cut
    -- Шаг назад по continuation-байтам: 0x80..0xBF продолжают символ, начатый
    -- левее. Останавливаемся на lead-байте (>= 0xC0) или на ASCII.
    local lead = i
    while lead > 0 and cut:byte(lead) >= 0x80 and cut:byte(lead) < 0xC0 do
        lead = lead - 1
    end
    if lead == 0 then return "" end                   -- в куске нет целого символа
    local b = cut:byte(lead)
    if b < 0x80 then return cut end                   -- граница пришлась на ASCII
    local need
    if b >= 0xF0 then need = 4
    elseif b >= 0xE0 then need = 3
    elseif b >= 0xC0 then need = 2
    else return cut:sub(1, lead - 1) end              -- 0x80..0xBF началом быть не может
    -- Символ целый только если от lead до конца куска ровно need байт.
    -- Иначе (обрезали на середине) — отбрасываем начатую последовательность.
    if i - lead + 1 == need then return cut end
    return cut:sub(1, lead - 1)
end

-- Untrusted chat text: strip control chars and pipe escapes before it reaches
-- chat or the SV ring (a peer name must not be able to inject markup).
-- Global on purpose — a local function would cost a slot in the main chunk.
function PeerEsc(s, maxLen)
    if type(s) ~= "string" then return tostring(s) end
    -- A secret string passes the type check but throws on the first string
    -- operation (gsub/#/sub), so the gate has to sit right here (16.11.2026).
    if canaccessvalue and not canaccessvalue(s) then return "[secret]" end
    s = s:gsub("[%c|]", "?")
    maxLen = maxLen or 60
    if #s > maxLen then s = NspCut(s, maxLen) .. "..." end
    return s
end
local function PeerField(s, maxLen)
    -- Запрещены оба разделителя: запятая разделяет ЗАПИСИ в пачке, тильда —
    -- ПОЛЯ внутри хвоста записи. Пропустив любой из них, получим неразбираемое
    -- сообщение. '|' запрещён по той же причине и вдобавок отклоняется сервером
    -- как escape-код («Invalid escape code in chat message»).
    return type(s) == "string" and #s > 0 and #s <= maxLen
        and not s:find("[%c|;,~]")
end

-- ── Коды для класса, расы и фракции (протокол N6) ──────────────────────────
-- Эти три поля — конечные множества, и в текстовом виде они самые дорогие после
-- имени: "PALADIN;Human;Alliance" = 23 байта, кодами — 5. Экономия 19 байт на
-- запись поднимает ёмкость сообщения с 2 записей до 3 при длинной зоне.
--
-- Код — ОДИН символ латиницы. 'z' = «значение не из таблицы»: тогда настоящее
-- значение едет текстом в дополнительном поле записи (см. N6). Это нужно,
-- потому что сервер кастомный: раса Skyborne уже есть (и встречается у ОБЕИХ
-- фракций — 1506 у Альянса, 26 у Орды, поэтому фракцию нельзя выводить из расы),
-- а следующая кастомная раса не должна потеряться.
--
-- Таблицы глобальные: главный чанк стоит у потолка Lua 5.1 в 200 локалах.
NSP_PEER_CODES = {
    class = {
        a = "WARRIOR", b = "PALADIN", c = "HUNTER", d = "ROGUE", e = "PRIEST",
        f = "SHAMAN", g = "MAGE", h = "WARLOCK", i = "DRUID",
    },
    race = {
        a = "Human", b = "Dwarf", c = "NightElf", d = "Gnome",
        e = "Orc", f = "Scourge", g = "Tauren", h = "Troll", i = "Skyborne",
    },
    faction = { a = "Alliance", h = "Horde" },
    -- Игра тоже конечное множество (сейчас три значения в коде: forever,
    -- retail, classic_era). В заголовке она стоит один раз на сообщение, но
    -- для одиночного пакета это 6 байт из ~89 — заметно.
    game = { f = "forever", r = "retail", c = "classic_era" },
}
local PEER_CODE_UNKNOWN = "z"
-- Отдельный код «значения нет» (15.11.2026). Раньше отсутствие значения кодировалось
-- тем же 'z', что и «значение есть, но не из таблицы, текст в хвосте» — и приёмник
-- для любого 'z' лез в хвост за текстом. Наш отправитель при расе "?" клал 'z' и
-- текст НЕ клал, поэтому слот расы съедал следующий текст хвоста (имя зоны), и в
-- базе оказалось 384 записи с зоной в поле расы ("Duskwood", "Wetlands", …).
-- 'q' свободен: коды рас — a..i, классы — a..i, фракции — a/h, игра — f/r/c.
-- Новый код безопасен и для старых приёмников: PeerDecode вернёт nil (неизвестный
-- код) → "?", а takeText для 'q' не сдвигает индекс (он сдвигается только для 'z').
local PEER_CODE_NONE = "q"

-- Обратные карты строятся один раз при загрузке.
-- Строятся ПО ТАБЛИЦЕ КОДОВ, а не перечислением: новая категория (как game)
-- иначе роняла бы загрузку аддона на индексации nil.
NSP_PEER_DECODE = {}
for kind in pairs(NSP_PEER_CODES) do
    NSP_PEER_DECODE[kind] = {}
end
for kind, map in pairs(NSP_PEER_CODES) do
    for code, name in pairs(map) do
        NSP_PEER_DECODE[kind][name] = code
    end
end

-- PeerEncode(kind, value) -> code, needsText
-- needsText=true означает: значение не в таблице, его надо отправить текстом.
-- Отсутствие значения — отдельный код 'q' БЕЗ текста: иначе приёмник сдвигает
-- разбор хвоста и забирает чужой текст (см. PEER_CODE_NONE).
function PeerEncode(kind, value)
    if type(value) ~= "string" or value == "" then return PEER_CODE_NONE, false end
    local code = NSP_PEER_DECODE[kind][value]
    if code then return code, false end
    return PEER_CODE_UNKNOWN, true
end

-- PeerDecode(kind, code, text) -> значение. text используется, когда код 'z'.
function PeerDecode(kind, code, text)
    if code == PEER_CODE_UNKNOWN then
        return (type(text) == "string" and text ~= "") and text or nil
    end
    return NSP_PEER_CODES[kind][code or ""]
end

-- ── Компактные поля N7: мир и время (20.11.2026) ───────────────────────────
-- Мир стоит 22 байта в КАЖДОМ сообщении ("CAMWOW EU4 Realm 6 PvP"), а миров в
-- кластере полтора десятка (живой SV 20.11.2026: 14 разных на 34 581 запись).
-- Код — base36-индекс в таблице: 1 байт вместо 22.
-- ⚠️ Таблица ТОЛЬКО ДОПОЛНЯЕТСЯ В КОНЕЦ: индекс уезжает по сети, и перестановка
-- строк переименовала бы мир у всех получателей. Новый мир = новая строка
-- последней; менять порядок = менять протокол.
-- Мир вне таблицы уходит ТЕКСТОМ — приём отличает код от имени по длине и
-- алфавиту (код: 1-2 символа из [0-9a-z]).
NSP_REALM_CODES = {
    "CAMWOW EU4 Realm 6 PvP", "CAMWOW EU5 Realm 2 PvP", "CAMWOW EU4 Realm 8 PvP",
    "CAMWOW EU5 Realm 6 PvP", "CAMWOW EU5 Realm 4 PvP", "CAMWOW EU5 Realm 8 PvP",
    "CAMWOW EU4 Realm 2 PvP", "CAMWOW EU4 Realm 4 PvP", "CAMWOW EU5 Realm 5 PvE",
    "CAMWOW EU5 Realm 7 PvE", "CAMWOW EU5 Realm 1 PvE", "CAMWOW EU4 Realm 5 PvE",
    "CAMWOW EU5 Realm 9 RP PvP", "CAMWOW EU4 Realm 9 RP PvP",
}

-- Base36. tonumber(s, 36) в Lua 5.1 есть, обратной функции нет.

-- PeerRealmCode(realm) -> код или nil, если мира нет в таблице.
function PeerRealmCode(realm)
    if type(realm) ~= "string" or realm == "" then return nil end
    for i = 1, #NSP_REALM_CODES do
        if NSP_REALM_CODES[i] == realm then return PeerB36(i - 1) end
    end
    return nil
end

-- PeerRealmName(token) -> имя мира. Код распознаётся по длине и алфавиту, всё
-- остальное возвращается как есть: так понимаются и старые отправители
-- (полное имя), и новые миры, которых нет в таблице.
function PeerRealmName(token)
    if type(token) ~= "string" or token == "" then return nil end
    if #token > 2 or not token:match("^[0-9a-z]+$") then return token end
    local idx = tonumber(token, 36)
    if not idx then return token end
    return NSP_REALM_CODES[idx + 1] or token
end

-- Время наблюдения: 10 байт unix-тайма — второе по стоимости поле записи.
-- В base36 это 6 байт (в 2085 году — 7, признак формата всё равно по длине).
-- Секунды СОХРАНЕНЫ намеренно: минутная точность склеила бы «наблюдение» и
-- «отправку» внутри одной минуты (запись ждёт в очереди до PEER_TTL = 600 с),
-- и смысл поля — когда игрока ВИДЕЛИ — пропал бы ради одного байта.
-- Приём различает форматы по длине: 8+ цифр = старый unix-тайм, иначе base36.
function PeerTimeCode(ts)
    local n = tonumber(ts)
    if not n or n <= 0 then return "0" end
    return PeerB36(math.floor(n))
end

function PeerTimeValue(s)
    if type(s) ~= "string" or s == "" then return nil end
    if #s >= 8 and s:match("^%d+$") then return tonumber(s) end
    return tonumber(s, 36)
end

-- ── Экипировка в пакете: base64 над битовым потоком (20.11.2026) ───────────
-- Здесь base64 наконец оправдан, и только здесь. Строка «1:20521,2:276740,…»
-- тратит байты на десятичные цифры и на НОМЕР СЛОТА у каждого предмета: замер
-- по 849 живым снапшотам — 115 символов в среднем. В битовом потоке слот не
-- нужен вовсе (его задаёт карта занятости), а номер предмета — 20 бит:
-- 19 бит карты слотов + 8 бит ilvl + 20 бит на предмет = 51 символ (×2.2).
--
-- Таланты, наоборот, перекодировать НЕЛЬЗЯ: import-строка уже собрана из
-- base64-алфавита (6 бит на символ), то есть плотнее её сделать нечем —
-- любая упаковка вернёт те же биты. Она едет текстом как есть.
--
-- Пределы (проверены на живых данных): слотов 1..19, itemID до 287073 (20 бит
-- покрывают 1 048 575 — запас на будущие предметы), ilvl до 60 (8 бит = 255).
local PEER_B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
NSP_B64_INDEX = {}
for i = 1, #PEER_B64 do NSP_B64_INDEX[PEER_B64:sub(i, i)] = i - 1 end

-- Битовый писатель. В Lua 5.1 нет побитовых операций, поэтому сдвиг — это
-- умножение и деление на степень двойки; double точен до 2^53, а аккумулятор
-- здесь не превышает 26 бит (6 + максимум 20).
function PeerBitsNew() return {acc = 0, n = 0, out = {}} end

function PeerBitsPut(w, v, width)
    w.acc = w.acc * (2 ^ width) + (tonumber(v) or 0)
    w.n = w.n + width
    while w.n >= 6 do
        w.n = w.n - 6
        local shift = 2 ^ w.n
        local d = math.floor(w.acc / shift)
        w.out[#w.out + 1] = PEER_B64:sub(d + 1, d + 1)
        w.acc = w.acc - d * shift
    end
end

function PeerBitsFlush(w)
    if w.n > 0 then PeerBitsPut(w, 0, 6 - w.n) end
    return table.concat(w.out)
end

function PeerBitsReader(s)
    return {s = s, pos = 0, acc = 0, n = 0}
end

function PeerBitsGet(r, width)
    while r.n < width do
        r.pos = r.pos + 1
        local ch = r.s:sub(r.pos, r.pos)
        local idx = NSP_B64_INDEX[ch]
        -- Символ вне алфавита = испорченный пакет: вернуть nil, а не мусор.
        -- У пакованного формата нет ресинхронизации по разделителю, поэтому
        -- единственная защита — отбросить запись целиком.
        if not idx then return nil end
        r.acc = r.acc * 64 + idx
        r.n = r.n + 6
    end
    local shift = 2 ^ (r.n - width)
    local v = math.floor(r.acc / shift)
    r.acc = r.acc - v * shift
    r.n = r.n - width
    return v
end

-- ── Упаковка экипировки ────────────────────────────────────────────────────
-- Вход — строка снапшота из NearbySpy_Inspect.lua: "slot:id,slot:id,…".
-- Слоты упорядочены по возрастанию, иначе карта занятости не совпадёт с
-- порядком id в потоке (получатель читает id именно в порядке слотов).
function PeerGearPack(ids, ilvl)
    if type(ids) ~= "string" or ids == "" then return nil end
    local slots = {}
    for part in (ids .. ","):gmatch("(.-),") do
        if part ~= "" then
            local s, id = part:match("^(%d+):(%d+)$")
            s, id = tonumber(s), tonumber(id)
            -- Мусор в снапшоте не должен ломать пакет: пропускаем элемент,
            -- а не отправляем битый поток (у него нет ресинхронизации).
            if s and id and s >= 1 and s <= 19 and id > 0 and id < 1048576 then
                slots[#slots + 1] = {s = s, id = id}
            end
        end
    end
    if #slots == 0 then return nil end
    table.sort(slots, function(a, b) return a.s < b.s end)
    local map = 0
    for _, p in ipairs(slots) do map = map + 2 ^ (p.s - 1) end
    local w = PeerBitsNew()
    PeerBitsPut(w, map, 19)
    local lvl = tonumber(ilvl) or 0
    if lvl < 0 then lvl = 0 end
    if lvl > 255 then lvl = 255 end
    PeerBitsPut(w, lvl, 8)
    for _, p in ipairs(slots) do PeerBitsPut(w, p.id, 20) end
    return PeerBitsFlush(w)
end

-- Обратное: строка "slot:id,…", ilvl, число слотов. nil при любом мусоре —
-- вызывающий обязан отбросить запись целиком, половинчатый разбор запрещён.
function PeerGearUnpack(b64)
    if type(b64) ~= "string" or b64 == "" or #b64 > 200 then return nil end
    local r = PeerBitsReader(b64)
    local map = PeerBitsGet(r, 19)
    local ilvl = PeerBitsGet(r, 8)
    if not map or not ilvl or map == 0 then return nil end
    local parts = {}
    for slot = 1, 19 do
        if math.floor(map / 2 ^ (slot - 1)) % 2 == 1 then
            local id = PeerBitsGet(r, 20)
            if not id or id <= 0 then return nil end
            parts[#parts + 1] = slot .. ":" .. id
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, ","), ilvl, #parts
end




function PeerB36(n)
    n = tonumber(n) or 0
    if n <= 0 then return "0" end
    local digits, s = "0123456789abcdefghijklmnopqrstuvwxyz", ""
    while n > 0 do
        local d = n % 36
        s = digits:sub(d + 1, d + 1) .. s
        n = math.floor(n / 36)
    end
    return s
end

-- Peers now carry the place as well (protocol N3, fields 9-12). A chat message
-- is capped by the client at 255 bytes, so the payload is built with a budget and
-- loses its optional parts in a fixed order instead of being dropped whole:
-- zone name first (zoneId and coordinates survive), then the coordinates.
-- #s in Lua counts BYTES, which is exactly what the client limit measures —
-- a Cyrillic zone name costs two bytes per character.
local PEER_PAYLOAD_MAX = 240
function PeerCoord(v)
    local n = v and tonumber(v)
    if not n then return "-" end
    return ("%.4f"):format(n)
end

QueuePeerNew = function(db, data)
    if not db.peerEnabled or not PeerField(data.name, 60)
        or not PeerField(data.realm, 100) or not PeerField(db.game, 16)
        or not PeerField(data.class, 32) then return end
    local level = tonumber(data.level)
    if not level or level < 1 or level > 80 or level % 1 ~= 0 then return end
    if not data.class:match("^[A-Z]+$") then return end
    -- Раса: ASCII-гейта больше нет (15.11.2026). Он отбрасывал не только мусор,
    -- но и настоящие значения — локализованное «Night Elf» (пробел) и кастомные
    -- расы кириллицей, а такие записи в канал просто не уходили. Достаточно
    -- PeerField (длина и отсутствие разделителей): не из таблицы — уйдёт текстом
    -- в хвосте, приём нормализует известные значения обратно в файл-ключ.
    local race = PeerField(data.race, 32) and data.race or "?"
    local faction = (data.faction == "Alliance" or data.faction == "Horde") and data.faction or "?"
    local base = db.game .. "|" .. data.key
    local zoneName = PeerField(data.zone, 60) and data.zone or "?"
    local zoneId = (data.zoneId and tonumber(data.zoneId)) or 0
    if zoneId < 0 or zoneId % 1 ~= 0 then zoneId = 0 end

    -- Ключ дедупа. Для НОВОЙ записи — один на игрока за сессию: повторные
    -- встречи того же человека в канал не идут.
    --
    -- Для ОБНОВЛЕНИЯ (isUpdate: /who увидел знакомого с другим уровнем или в
    -- другой зоне) ключ включает сами значения: без этого запись блокировалась
    -- бы первой же отправкой создания и новые уровни не уходили никогда.
    -- Одинаковое обновление дважды не уйдёт, а следующее изменение — уйдёт.
    local key = base
    if data.isUpdate then
        -- Обновления — низкий приоритет: если очередь уже наполовину полна,
        -- создание новых записей важнее. Иначе /who-скан на 50 человек вытеснит
        -- из очереди всё остальное (PEER_QUEUE_MAX = 150).
        if #peerQueue >= PEER_QUEUE_MAX / 2 then
            peerStats.updateSkipped = (peerStats.updateSkipped or 0) + 1
            return
        end
        key = base .. "|u" .. tostring(level) .. "|" .. tostring(zoneId)
    end
    -- Ответ на запрос пира (Q1, 24.11.2026). Ключ дедупа привязан к nonce
    -- запроса: без этого правило «одна запись на игрока за сессию» не выпустило
    -- бы запись, которую у нас как раз и просили, и повторный запрос не получил
    -- бы ничего. Одинаковый nonce дважды не уйдёт (это тот же ключ).
    if data.answerNonce then
        key = base .. "|a" .. tostring(data.answerNonce)
    end
    if peerSent[key] or peerQueued[key] then return end
    -- Coordinates are shared ONLY when they belong to the reported player.
    -- A /who entry knows the player's ZONE but has no position, so its x/y is
    -- where WE stood — sending that put a stranger on our own map spot (10 428
    -- such rows in the live database, the vast majority of it). Same for any
    -- record whose position fell back to the observer.
    local px, py = "-", "-"
    if data.coordsFromUnit then
        px, py = PeerCoord(data.x), PeerCoord(data.y)
    end

    -- Запись N6: имя;класс;уровень;раса;фракция;зонаId;x;y;время[;текст]
    -- Класс/раса/фракция — ОДИН символ. Текста зоны НЕТ: в N6 обратная
    -- совместимость не нужна, а id (4 байта) против имени (~26 байт) плюс
    -- резолв на языке получателя — это и экономия, и корректная локализация.
    -- Если id неизвестен, шлём 0 и имя в хвостовом поле «z»-механизма: терять
    -- зону молча нельзя.
    local clsCode, clsText = PeerEncode("class", data.class)
    local raceCode, raceText = PeerEncode("race", race ~= "?" and race or nil)
    local facCode, facText = PeerEncode("faction", faction ~= "?" and faction or nil)
    -- Коды отправляются через один символ, значения в тексте (когда 'z') — через
    -- запятую: именно сюда попадают кастомные значения, и запятая в них была бы
    -- неотличима от разделителя. Поэтому такие значения отправляются по одному:
    -- если в тексте есть запятая, вместо неё ставится '?', а в debug пишется
    -- след — молча потерять кастомную расу хуже, чем испортить один символ.
    local function cleanText(v)
        local s = tostring(v or "")
        if s:find(PEER_TAIL_SEP, 1, true) or s:find(PEER_BATCH_SEP, 1, true) then
            local dbg = (type(GetDB()) == "table") and GetDB() or nil
            if dbg then
                dbg.debug = dbg.debug or {}
                dbg.debug.peerCommaStripped = (dbg.debug.peerCommaStripped or 0) + 1
            end
            s = s:gsub(PEER_TAIL_SEP, "?"):gsub(PEER_BATCH_SEP, "?")
        end
        return s
    end
    local extra = {}
    if clsText then extra[#extra + 1] = cleanText(data.class) end
    if raceText then extra[#extra + 1] = cleanText(race ~= "?" and race or "") end
    if facText then extra[#extra + 1] = cleanText(faction ~= "?" and faction or "") end
    -- ── Имя зоны: РАСШИРЕНИЕ в хвосте, не поле записи ─────────────────────
    -- Основной ключ зоны — zoneId. Имя едет ДОПОЛНИТЕЛЬНО, последним в хвосте,
    -- и только если оно известно. Причины:
    --  1) нумерация uiMapID в клиенте Forever не совпадает с внешними дампами
    --     (проверено 10.11.2026: клиентский 1420 = Тирисфаль, в wago он
    --     18/997/1247/2070, сдвиг плавает 1369..1405) — id может не
    --     резолвиться у получателя;
    --  2) поэтому имя — запасной вариант, а не второй равноправный ключ.
    -- Приём отличает зону от 'z'-значений по количеству: он знает, сколько
    -- слотов помечено 'z', всё сверх этого — имя зоны.
    -- Имя зоны — один раз на зону за сессию, а не в каждой записи (20.11.2026).
    -- Кириллическая зона — 19.5 байта в UTF-8 (замер по 34 581 живой записи):
    -- четверть сообщения, при том что zoneId уже едет и резолвится у получателя
    -- ЕГО клиентом. Имя остаётся страховкой для тех, чей клиент id не знает:
    -- объявляем его первой записью зоны в сессии, и всегда — когда id нет вовсе.
    -- Счётчик живёт в peerStats, а не отдельным local: главный чанк стоит у
    -- потолка Lua 5.1 в 200 локалов. Инициализация ленивая: peerStats — общая
    -- сессионная таблица, её может пересоздать любой сброс состояния.
    local zoneSent = peerStats.zoneSent
    if type(zoneSent) ~= "table" then zoneSent = {}; peerStats.zoneSent = zoneSent end
    local zoneInTail = (zoneName ~= "" and zoneName ~= "?" and PeerField(zoneName, 60))
        and (zoneId == 0 or not zoneSent[zoneId])
    if zoneInTail then
        extra[#extra + 1] = cleanText(zoneName)
        if zoneId > 0 then zoneSent[zoneId] = true end
    end

    -- Запись N6: имя;класс;уровень;раса;фракция;zoneId;x;y;время[;хвост]
    -- Хвост = текстовые значения для 'z'-слотов + имя зоны последним.
    local function BuildRec(cx, cy, withZone)
        local rec = table.concat({data.name,
            clsCode, tostring(level), raceCode, facCode,
            tostring(zoneId), cx, cy, PeerTimeCode(data.observedAt or time())}, ";")
        local tail = extra
        if not withZone and zoneInTail and #extra > 0 then
            -- отбрасываем именно зону (последний элемент), прочие 'z' остаются
            tail = {}
            for i = 1, #extra - 1 do tail[i] = extra[i] end
        end
        if #tail > 0 then rec = rec .. ";" .. table.concat(tail, PEER_TAIL_SEP) end
        return rec
    end
    -- Размер проверяется по ОДИНОЧНОМУ пакету: запись, которая не влезает одна,
    -- не влезет и в пачке. Деградация в фиксированном порядке: сначала зона из
    -- хвоста (это расширение), затем координаты.
    local function PayloadOf(r)
        return table.concat({"N6", db.game, data.realm, r}, ";")
    end
    local rec = BuildRec(px, py, true)
    if #PayloadOf(rec) > PEER_PAYLOAD_MAX then rec = BuildRec(px, py, false) end
    if #PayloadOf(rec) > PEER_PAYLOAD_MAX then rec = BuildRec("-", "-", false) end
    if #PayloadOf(rec) > PEER_PAYLOAD_MAX then return end
    -- Два потолка (27.11.2026): рядовые встречи и ответы на запрос считаются
    -- РАЗДЕЛЬНО. Общий потолок 60 не давал ответу на сотни строк встать в
    -- очередь вовсе (первая же вставка упиралась в лимит), а поднятие общего
    -- пустило бы /who-скан на 50 человек в ту же очередь, что и сотни чужих
    -- записей, — и живой трафик вытеснял бы ответ пира.
    local ordinaryN, answerN = PeerQueueCounts()
    local cap, have = PEER_QUEUE_MAX, ordinaryN
    if data.answerNonce then cap, have = NSP_CONST.PEER_ANSWER_MAX, answerN end
    if have >= cap then
        if data.answerNonce then
            -- Ответ не вытесняем и не вытесняемся им: если ёмкость достигнута,
            -- новая строка просто не встаёт, и это видно в счётчике. Ответ
            -- пира — это адресованный нам набор, а не поток, который можно
            -- сдвинуть по времени.
            peerStats.askDroppedRows = (peerStats.askDroppedRows or 0) + 1
            D(("Peer answer row not queued: answer queue is full, q=%d"):format(#peerQueue))
            return
        end
        -- Снимаем САМУЮ СТАРУЮ запись, а не голову очереди: в голове стоит
        -- управляющий пакет Q1 (у него есть raw), и прежнее «удалить первый»
        -- убивало запрос. Живой случай 26.11.2026: два запроса из двух
        -- выброшены так — за 3 минуты и за 1 секунду, askSent=0 при askOut=2.
        local victim = PeerEvictIndex()
        if victim == 0 then
            -- Вся очередь из управляющих пакетов и ответов: место новому не
            -- даём, но и запрос не трогаем — он приводит десятки записей, а
            -- эта одна.
            peerStats.dropped = peerStats.dropped + 1
            D(("Peer record not queued: the queue holds only requests, q=%d")
                :format(#peerQueue))
            return
        end
        local old = table.remove(peerQueue, victim)
        peerQueued[old.key] = nil
        peerStats.dropped = peerStats.dropped + 1
        D(("Peer queue full: dropped %s"):format(PeerEsc(PeerItemLabel(old), 40)))
    end
    peerQueue[#peerQueue + 1] = {
        key = key, rec = rec, name = data.name, at = time(),
        game = db.game, realm = data.realm,
        -- Ответ на запрос (Q1) уходит под своим тегом A1: «nonce» здесь —
        -- единственное, что отличает адресный ответ от обычного вещания.
        ans = data.answerNonce,
        -- Текстовая запись N4 для переходного режима PEER_PROTO == "N5":
        -- собирается здесь, а не при отправке, чтобы не тащить в очередь
        -- исходные поля ради редкого случая.
        legacyRec = table.concat({data.name, data.class, tostring(level), race, faction,
            tostring(zoneId), zoneName, px, py,
            tostring(tonumber(data.observedAt) or time())}, ";"),
    }
    peerQueued[key] = true
    -- Only the first detailed encounter is queued: this line is the proof that
    -- the record passed every gate and is waiting for a mouse click to go out.
    D(("Peer queued: %s (%s %d, %s) q=%d"):format(
        PeerEsc(data.name), PeerEsc(data.class, 20), level,
        PeerEsc(db.game, 16), #peerQueue))
    PeerSync()
end

-- ── Экипировка и билд в канал (20.11.2026) ─────────────────────────────────
-- Отдельная очередь и отдельный тип пакета G7: у записи о встрече и у снапшота
-- разная цена (133 байта против 47) и разная частота, поэтому общая очередь
-- означала бы либо голод встреч, либо переполнение канала вещами.
--
-- Что НЕ отправляется никогда:
--   • чужой снапшот, полученный по каналу (иначе релей, как и у встреч);
--   • снапшот, который мы уже отправили в этой сессии (дедуп по ключу + at).
function PeerQueueGear(key, snapshot, opts)
    local db = GetDB()
    if not db.peerEnabled or db.peerGearOff then return end
    if type(key) ~= "string" or key == "" or type(snapshot) ~= "table" then return end
    if type(snapshot.ids) ~= "string" or snapshot.ids == "" then return end
    local entry = db.players and db.players[key]
    if type(entry) ~= "table" then return end
    -- Снапшот, полученный от пира, помечен gearFrom и обратно не уходит.
    if snapshot.from then return end
    local at = tonumber(snapshot.at) or 0
    local q = peerStats.gearQueue
    if type(q) ~= "table" then q = {}; peerStats.gearQueue = q end
    local sent = peerStats.gearSent
    if type(sent) ~= "table" then sent = {}; peerStats.gearSent = sent end
    -- Ответ на запрос пира (Q1) переотправляет снапшот, который в этой сессии
    -- уже уходил пассивно: для него флаг «уже отправлено» не действует, иначе
    -- на запрос пришли бы встречи без вещей. Дедуп В ОЧЕРЕДИ остаётся — два
    -- одинаковых снапшота одновременно не стоят.
    local force = (type(opts) == "table" and opts.force) or nil
    if not force and sent[key] == at then return end
    -- ОДИН пакет на игрока в очереди: прежнюю запись того же игрока ВЫТЕСНЯЕМ —
    -- свежий снимок важнее старого. Иначе повторные осмотры копили дубли в
    -- короткой очереди (24 записи) и почти весь gear вытеснялся по переполнению:
    -- живой SV 11.12.2026 — gearQueued=24, gearDropped=21, ушло 3 пакета из 24,
    -- а в базе вещи есть лишь у 21 % записей с канала (4049 из 19 116).
    for i = #q, 1, -1 do
        if q[i].key == key then
            table.remove(q, i)
            peerStats.gearReplaced = (peerStats.gearReplaced or 0) + 1
        end
    end
    -- Очередь вещей короткая: она разгружается медленнее встреч, и копить
    -- сотни снапшотов бессмысленно — они устареют раньше, чем дойдут.
    while #q >= PEER_GEAR_QUEUE_MAX do
        local old = table.remove(q, 1)
        peerStats.gearDropped = (peerStats.gearDropped or 0) + 1
        if old then D(("Peer gear queue full: dropped %s"):format(PeerEsc(old.name or "?", 40))) end
    end
    q[#q + 1] = {
        key = key, name = entry.name or "?",
        -- ⚠️ Пустая строка в Lua ИСТИННА, поэтому `entry.realm or PlayerRealm()`
        -- оставлял пустой мир: пакет уходил как "G7;f;;Имя;…", и каждый
        -- получатель отбивал его на проверке имени/мира (живой SV 22.11.2026:
        -- gearDrop={"bad name/realm"=9} при kinds={"G7"=9} — все пакеты в
        -- канале битые, gearIn=0 у всех). Записи без мира существуют: unit-детект
        -- и часть chat-записей пишут realm="" (640 снапшотов в живом SV), и
        -- именно они порождали нечитаемые пакеты.
        realm = (type(entry.realm) == "string" and entry.realm ~= "") and entry.realm
            or PlayerRealm(),
        game = db.game, at = time(), snapAt = at,
        ids = snapshot.ids, ilvl = tonumber(snapshot.ilvl) or 0,
        imp = type(snapshot.imp) == "string" and snapshot.imp or nil,
        -- Номер файла модели (одно число): без него получатель может показать
        -- только «примерку на себе», а не тело этого игрока.
        mid = tonumber(snapshot.mid) or nil,
        gearFromPeer = snapshot.from and true or nil,
        -- Снапшот-ответ не имеет права обогнать свою запись о встрече: у
        -- получателя без строки он уйдёт в orphan (живой SV 22.11.2026: 68
        -- пакетов, 68 orphan). Пока ключ встречи стоит в очереди, снапшот ждёт.
        afterKey = (type(opts) == "table" and opts.afterKey) or nil,
        -- Ответ на запрос: снапшот тоже уходит под A1, иначе его запишут все
        -- клиенты канала, а не только тот, кто просил.
        ans = (type(opts) == "table" and opts.answerNonce) or nil,
    }
    D(("Peer gear queued: %s (%s, %d slots) q=%d"):format(
        PeerEsc(entry.name, 40), PeerEsc(db.game, 12), (snapshot.slots or tonumber(
            (snapshot.ids:gsub("[^,]", "")):len()) or 0) + 1, #q))
    PeerSync()
end

function PeerGearPayload(db, it)
    local gearB64 = PeerGearPack(it.ids, it.ilvl)
    local imp = it.imp
    -- Модель: разумный диапазон fileID, чужой мусор не отправляем.
    local mid = tonumber(it.mid)
    if mid and (mid < 1 or mid > 16777215) then mid = nil end
    if type(imp) ~= "string" or imp == "" then imp = nil end
    -- Таланты: только символы алфавита import-строки. Чужой текст в этом поле
    -- не должен ни удлинять пакет, ни ломать разбор у получателя.
    if imp and not imp:match("^[%w+/]+$") then imp = nil end
    if imp and #imp > 64 then imp = nil end
    if not gearB64 and not imp and not mid then return nil end

    local game = PeerEncode("game", it.game)
    if game == PEER_CODE_UNKNOWN or game == PEER_CODE_NONE then game = it.game end
    local realm = PeerRealmCode(it.realm) or it.realm
    -- Страховка: пустой мир получатель отбивает (PeerField требует длины > 0),
    -- поэтому битый пакет не отправляем вовсе — иначе канал молча спамится
    -- нечитаемыми сообщениями, а отправитель видит «gearSent растёт».
    if type(realm) ~= "string" or realm == "" then realm = PlayerRealm() end
    if type(realm) ~= "string" or realm == "" then
        peerStats.gearNoRealm = (peerStats.gearNoRealm or 0) + 1
        D(("Peer gear skipped: no realm for %s"):format(PeerEsc(it.name or "?", 40)))
        PeerSync()
        return nil
    end
    local stamp = PeerTimeCode(it.snapAt > 0 and it.snapAt or it.at)

    -- Флаги в ПОРЯДКЕ ПОЛЕЙ: g — упакованная экипировка, t — import-строка,
    -- m — номер модели. Старые получатели знают только g/t и лишний флаг
    -- игнорируют, поэтому пакет остаётся совместимым: они прочитают те же поля
    -- по своим позициям, а поле модели просто не тронут.
    local function Build(withGear, withTalents, withMid)
        local flags = (withGear and "g" or "") .. (withTalents and "t" or "")
            .. (withMid and "m" or "")
        local parts = {"G7", game, realm, it.name, stamp, flags}
        if withGear then parts[#parts + 1] = gearB64 end
        if withTalents then parts[#parts + 1] = imp end
        if withMid then parts[#parts + 1] = tostring(mid) end
        return table.concat(parts, ";")
    end
    local payload = Build(gearB64 ~= nil, imp ~= nil, mid ~= nil)
    -- Деградация в фиксированном порядке: сначала таланты (их можно прислать
    -- отдельным пакетом позже), потом номер модели (он приятный бонус, а вещи —
    -- суть), и только затем запись не годится целиком.
    if #payload > PEER_PAYLOAD_MAX and imp then
        payload = Build(gearB64 ~= nil, false, mid ~= nil)
    end
    if #payload > PEER_PAYLOAD_MAX and mid then
        payload = Build(gearB64 ~= nil, imp ~= nil, false)
    end
    if #payload > PEER_PAYLOAD_MAX and gearB64 then payload = Build(false, imp ~= nil, false) end
    if #payload > PEER_PAYLOAD_MAX then return nil end
    return payload
end

function PeerDrainGear(db)
    local q = peerStats.gearQueue
    if type(q) ~= "table" or #q == 0 then return end
    local nowT = time()
    local gap = PEER_GAP
    if peerStats.throttleUntil and nowT < peerStats.throttleUntil then
        gap = PEER_GAP_THROTTLED
    end
    if nowT - peerStats.lastSend < gap then return end
    while #q > 0 and nowT - q[1].at > PEER_TTL do
        local old = table.remove(q, 1)
        peerStats.gearExpired = (peerStats.gearExpired or 0) + 1
        D(("Peer gear expired before send: %s"):format(PeerEsc(old and old.name or "?", 40)))
    end
    if #q == 0 then return end
    -- Снапшот-ответ (Q1) ждёт, пока его запись о встрече не уйдёт из очереди:
    -- получатель без строки отбрасывает снапшот в orphan. Ждём, но не
    -- застреваем: проходим очередь по кругу один раз, и если все ждут — отдаём
    -- слот встречам (return false), они и разблокируют ожидание.
    local probe = 0
    while #q > 0 and q[1].afterKey and peerQueued[q[1].afterKey] and probe < #q do
        q[#q + 1] = table.remove(q, 1)
        probe = probe + 1
    end
    if #q == 0 or (q[1].afterKey and peerQueued[q[1].afterKey]) then return false end
    local channel = GetChannelName(PeerChannelName())
    if not channel or channel == 0 then
        if nowT - peerStats.lastNoChannel >= 60 then
            peerStats.lastNoChannel = nowT
            D(("Peer gear send blocked: channel %s not joined, q=%d")
                :format(PeerChannelName(), #q))
            PeerSync()
        end
        return false
    end
    local payload = PeerGearPayload(db, q[1])
    if not payload then
        -- Нечего отправлять (мусор в снапшоте) — запись не должна стоять вечно.
        local bad = table.remove(q, 1)
        peerStats.gearEmpty = (peerStats.gearEmpty or 0) + 1
        D(("Peer gear skipped: %s (nothing to pack)"):format(PeerEsc(bad and bad.name or "?", 40)))
        return false
    end
    if payload:find("|", 1, true) then
        db.debug.peerSendError = "gear payload contains '|' (server rejects it)"
        table.remove(q, 1)
        peerStats.gearEmpty = (peerStats.gearEmpty or 0) + 1
        return false
    end
    -- Снапшот-ответ на запрос уходит под тегом A1: иначе его запишут ВСЕ
    -- клиенты канала, хотя он адресован одному. Внутри — обычный G7, поэтому
    -- приём переиспользует тот же разбор.
    if q[1].ans then
        payload = "A1;" .. tostring(q[1].ans) .. ";" .. payload
        if #payload > PEER_PAYLOAD_MAX then
            local big = table.remove(q, 1)
            peerStats.gearEmpty = (peerStats.gearEmpty or 0) + 1
            D(("Peer gear skipped: %s (answer wrapper over budget)")
                :format(PeerEsc(big and big.name or "?", 40)))
            return false
        end
    end
    -- Транспорт — тот же PeerWireSend, что и у встреч: снапшоты шли старым
    -- SendChatMessage и после перевода слива на таймер давали БЛОКИРОВКУ на
    -- каждом пакете (живой SV 26.11.2026: `BLOCKED ... UNKNOWN()` вплотную к
    -- каждой строке `Peer gear sent`, счётчик peerGate 172 → 257, игрок видел
    -- попапы). Забыть третье место отправки — типичная цена «одной точки»:
    -- она одна только тогда, когда через неё прошли ВСЕ вызовы.
    local ok, result, transport = PeerWireSend(db, payload, channel)
    if NspNoteSendRet(db, ok, result, nowT) then
        D(("Peer gate: a block fired with this gear send (total %d)")
            :format(db.debug.peerGate or 0))
    end
    if not ok or result == false then
        db.debug.peerSendError = tostring(result):sub(1, 150)
        D(("Peer gear send error (%s): %s"):format(tostring(transport), PeerEsc(db.debug.peerSendError, 120)))
        PeerSync()
        return false
    end
    local it = table.remove(q, 1)
    local sent = peerStats.gearSent
    if type(sent) ~= "table" then sent = {}; peerStats.gearSent = sent end
    sent[it.key] = it.snapAt
    peerStats.lastSend = nowT
    peerStats.gearSentCount = (peerStats.gearSentCount or 0) + 1
    D(("Peer gear sent: %s (%d bytes) q=%d"):format(
        PeerEsc(it.name, 40), #payload, #q))
    PeerSync()
    return true
end

-- PeerOutRestricted() — сервер запрещает исходящие аддон-сообщения в каналы.
-- Функцию зовёт LayerSwap (LayerSwap.lua: C_ChatInfo.AreOutgoingAddonChatMessagesRestricted)
-- и на Forever она бывает true — тогда `SendAddonMessage(..., "CHANNEL", id)`
-- возвращает 4/7, сообщение никуда не уходит, а мы писали `sent`.
function PeerOutRestricted()
    local api = C_ChatInfo
    if not api or type(api.AreOutgoingAddonChatMessagesRestricted) ~= "function" then return nil end
    local ok, v = pcall(api.AreOutgoingAddonChatMessagesRestricted)
    if not ok then return nil end
    return v == true
end

-- PeerWhisperTargets(db, limit) — кому можно шепнуть аддон-сообщением.
-- Mastercraft (Network.lua) шлёт WHISPER только тем, кого слышал недавно
-- (net.heard, лимит 120 с): шёпот незваному незнакомцу клиент не отправит.
-- Берём своих встреч за последние 10 минут, самые свежие первыми.
function PeerWhisperTargets(db, limit)
    local out = {}
    if type(db) ~= "table" or type(db.players) ~= "table" then return out end
    local nowT, cand = time(), {}
    for _, rec in pairs(db.players) do
        local ok = pcall(function()
            local ls = tonumber(rec.lastSeen) or 0
            local nm = rec.name
            if type(nm) == "string" and nm ~= "" and nowT - ls <= 600 then
                cand[#cand + 1] = { n = nm, at = ls }
            end
        end)
        if not ok then cand = cand end
    end
    table.sort(cand, function(a, b) return a.at > b.at end)
    local want = math.min(limit or 2, #cand)
    for i = 1, want do out[#out + 1] = cand[i].n end
    return out
end

-- PeerWireSend(db, payload, channel) — ОДНА точка отправки пакета в канал.
-- С 26.11.2026 основной транспорт — аддон-сообщение по префиксу: замер зондом
-- NSGateProbe показал, что оно НЕ требует hardware-события (уходит из C_Timer),
-- в отличие от SendChatMessage, который клиент пускает только с клика по миру.
-- Отправка идёт в тот же канал (тип "CHANNEL" + номер), но отдельной полосой:
-- в чате её не видно, а слышат её только аддоны, зарегистрировавшие префикс.
-- Совместимость: старые клиенты префикс не регистрируют, поэтому НАШИ пакеты
-- они больше не слышат — принятое решение владельца (26.11.2026). Обратное
-- направление сохранено: приём идёт и с CHAT_MSG_CHANNEL, и с CHAT_MSG_ADDON,
-- поэтому старые клиенты продолжают кормить нас как раньше.
-- Возврат: ok, result, transport. global — в главном чанке 197 локалов из 200.
-- NspIsActiveSend(channel) — отправка идёт в АКТИВНЫЙ слот данных? Служебный
-- канал nspyexch (Z0, самопроверка) в машине канала данных не участвует:
-- отказ по нему не должен опускать машину.
function NspIsActiveSend(channel)
    if type(GetChannelName) ~= "function" or type(PeerChannelName) ~= "function" then return true end
    local id = tonumber((GetChannelName(PeerChannelName())))
    return id == nil or id == channel
end

function PeerWireSend(db, payload, channel)
    local api = C_ChatInfo
    local addon = api and api.SendAddonMessage
    local useAddon = type(addon) == "function" and not (type(db) == "table" and db.peerViaAddon == false)
    if useAddon then
        local ok, r1 = pcall(addon, NSP_CONST.PEER_PREFIX, payload, "CHANNEL", channel)
        -- ⚠️ SendAddonMessage возвращает КОД результата, и 0 — единственный
        -- успех: Mastercraft (Network.lua) считает `ok and res == 0` успехом, а
        -- res == 7 — отказом и после двух таких просит повторный вход. Мы раньше
        -- считали успехом любой не-исключительный возврат и писали `sent`,
        -- хотя клиент отказывал: живой SV 12.12  «Self probe … true/7».
        local code = r1
        local good = ok and (code == nil or code == 0 or code == true)
        if type(db) == "table" and type(db.debug) == "table" then
            db.debug.peerSendCode = tostring(code)
        end
        if not good then
            -- 4 и 7 — отказы сервера (LayerSwap Send.note трактует их именно так).
            -- После отказа канал перестаём считать рабочим и уходим на шёпот.
            local num = tonumber(code)
            if num == 4 or num == 7 then
                peerStats.chanRefused = true
                if num == 7 then
                    peerStats.e7 = (peerStats.e7 or 0) + 1
                    if type(NspChanDown) == "function" and NspIsActiveSend(channel) then
                        NspChanDown("code7")
                    end
                end
                -- Один повторный вход — вдруг канал просто отвалился
                -- (Mastercraft: «send 7 twice» → rejoin).
                -- Полный перецикл канала (leave+join): код 7 при живом локально
                -- канале означает, что сервер вход не подтвердил — простой Join
                -- тут бесполезен, он видит GetChannelName > 0 и выходит сразу.
                if type(PeerRejoin) == "function" then pcall(PeerRejoin) end
                -- Фолбэк: отправить в остальные слоты из трёх постоянных каналов,
                -- если активный нас не слышит (перебираем по порядку).
                if type(PeerChannelNames) == "function" then
                    local names = PeerChannelNames()
                    for si = 1, #names do
                        local bkId = GetChannelName(names[si])
                        if bkId and bkId > 0 and bkId ~= channel then
                            local ok2, r2 = pcall(addon, NSP_CONST.PEER_PREFIX, payload, "CHANNEL", bkId)
                            local n2 = tonumber(r2)
                            if ok2 and (r2 == nil or r2 == true or n2 == 0) then
                                peerStats.viaBackup = (peerStats.viaBackup or 0) + 1
                                peerStats.viaBackupName = names[si]
                                return true, r2, "backup"
                            end
                        end
                    end
                end
                -- Запасной транспорт, как у Mastercraft и LayerSwap: аддон-сообщение
                -- шёпотом тем, кого видели недавно. В чате его не видно.
                local targets = PeerWhisperTargets(db, 2)
                for _, who in ipairs(targets) do
                    local okW, wcode = pcall(addon, NSP_CONST.PEER_PREFIX, payload, "WHISPER", who)
                    if okW and (wcode == nil or wcode == 0 or wcode == true) then
                        peerStats.viaWhisper = (peerStats.viaWhisper or 0) + 1
                        if type(db) == "table" and type(db.debug) == "table" then
                            db.debug.peerTransport = "whisper"
                        end
                        return true, wcode, "whisper"
                    end
                end
            elseif num == 3 or num == 8 then
                -- 3 = AddonMessageThrottle, 8 = ChannelThrottle (Enum
                -- SendAddonMessageResult). Сервер просит не частить. Раньше эти
                -- коды просто возвращались, а таймер (раз в 1.2 с) бил снова и
                -- не давал троттлу отпустить: Альянс 22.12.2026 — sendCode=8,
                -- 1012 тиков, dropped=286, gearDropped=142. Теперь пауза с
                -- нарастанием: 15 -> 30 -> 60 -> 90 с (потолок PEER_THROTTLE_TTL).
                local n = (peerStats.throttleN or 0) + 1
                peerStats.throttleN = n
                local pause = math.min(PEER_THROTTLE_TTL or 90, 15 * (2 ^ math.min(3, n - 1)))
                peerStats.throttleUntil = time() + pause
                peerStats.throttleHits = (peerStats.throttleHits or 0) + 1
                peerStats.throttleCode = num
                if type(db) == "table" and type(db.debug) == "table" then
                    db.debug.peerThrottle = ("code=%d pause=%ds n=%d"):format(num, pause, n)
                end
                D((("Peer send throttled by code %d, pause %ds (n=%d)"):format(num, pause, n)))
            end
            return false, tostring(code), "addon"
        end
        if type(db) == "table" and type(db.debug) == "table" then
            db.debug.peerTransport = "addon"
            peerStats.viaAddon = (peerStats.viaAddon or 0) + 1
        end
        -- Успешная отправка — троттл отпустил: счётчик нарастания сбрасываем.
        peerStats.throttleN = 0
        -- Успешная отправка (код 0) — подтверждение: сервер знает наш канал.
        if type(NspChanUp) == "function" then
            NspChanUp("send")
        else
            if peerStats.chanRefused then peerStats.chanRefused = false end
            peerStats.joinedAt = time()
            peerStats.joinedSrc = "send"
        end
        return true, r1, "addon"
    end
    -- ⚠️ Видимый путь (обычный текст в канал) видят ВСЕ участники канала.
    -- Правило владельца 12.12.2026: обмен не должен быть заметным, поэтому
    -- фолбэк включается только явной настройкой, а не «если аддон-API нет».
    local explicitChannel = type(db) == "table"
        and (db.peerViaAddon == false or db.peerViaChannel == true)
    if not explicitChannel then
        return false, "addon only", "none"
    end
    local send = (api and api.SendChatMessage) or SendChatMessage
    if type(send) ~= "function" then return false, "no send api", "none" end
    local ok, r = pcall(send, payload, "CHANNEL", nil, channel)
    if type(db) == "table" and type(db.debug) == "table" then
        db.debug.peerTransport = "channel"
        peerStats.viaChannel = (peerStats.viaChannel or 0) + 1
    end
    return ok, r, "channel"
end

-- PeerRegisterPrefix() — объявить префикс клиенту. Без регистрации приёмник
-- НЕ получает CHAT_MSG_ADDON по этому префиксу вовсе, поэтому вызывается на
-- каждом входе и результат пишется в SV (иначе «тишина в канале» не отличить
-- от «префикс не зарегистрировался»).
function PeerRegisterPrefix(db)
    local api = C_ChatInfo
    if not api or type(api.RegisterAddonMessagePrefix) ~= "function" then
        if type(db) == "table" and type(db.debug) == "table" then
            db.debug.prefix = "api missing"
        end
        return false
    end
    local ok, r = pcall(api.RegisterAddonMessagePrefix, NSP_CONST.PEER_PREFIX)
    -- Второй префикс — обмен «id мира ; имя мира» (30.11.2026). Регистрируется
    -- отдельно: без регистрации приёмник не получает по нему ничего.
    pcall(api.RegisterAddonMessagePrefix, NSP_CONST.SID_PREFIX)
    local registered
    if api.IsAddonMessagePrefixRegistered then
        local ok2, r2 = pcall(api.IsAddonMessagePrefixRegistered, NSP_CONST.PEER_PREFIX)
        registered = ok2 and tostring(r2) or ("error:" .. tostring(r2))
    end
    if type(db) == "table" and type(db.debug) == "table" then
        db.debug.prefix = ("%s/%s reg=%s"):format(
            NSP_CONST.PEER_PREFIX, tostring(type(ok) == "boolean" and r or ok), tostring(registered))
    end
    return ok == true or registered == "true"
end

-- ── Свип открытых запросов (29.11.2026) ───────────────────────────────────
--
-- Записи peerStats.askOpen раньше чистились ТОЛЬКО при следующей отправке
-- запроса и при приёме ответа. Значит: если ответа не пришло, запись висела до
-- перезапуска клиента, а игрок не узнавал главного — «никто не ответил». Живой
-- случай 29.11.2026: `/nspy ask` ушёл (askSent=1), ответы не пришли, в чате
-- после отправки ни одной строки. Тишина и была жалобой «команда не работает».
--
-- Функция вызывается из тика таймера слива, то есть раз в PEER_TIMER_STEP,
-- и не зависит от того, есть ли что отправлять.
function PeerAskSweep()
    local okDb, db = pcall(GetDB)
    if not okDb or type(db) ~= "table" then db = nil end
    -- Записи в SavedVariables чистятся ЗДЕСЬ же: после /reload памяти нет, и без
    -- этого прохода просроченные nonce жили бы в файле до следующего запроса.
    local saved = db and db.peerAskOpen
    if type(saved) ~= "table" then saved = nil end
    local open = peerStats.askOpen
    if type(open) ~= "table" then
        -- Память пуста (только что перезагрузились). Живые запросы из SV
        -- восстанавливаются лениво — при первом ответе, там же, где известен
        -- nonce пакета; здесь только чистим просроченные, чтобы файл не рос.
        if not saved then return end
        local nowT = time()
        for nonce, r in pairs(saved) do
            if type(r) ~= "table" or nowT > (tonumber(r.expires) or 0) then
                saved[nonce] = nil
            end
        end
        return
    end
    local nowT = time()
    for nonce, req in pairs(open) do
        if type(req) == "table" then
            -- Строки берём из req.rows: он переживает /reload (см. приём ответа),
            -- поэтому после перезагрузки окно не закроется с ложным «никто не
            -- ответил» при уже принятых строках.
            local rows = tonumber(req.rows) or 0
            if rows == 0 and type(req.answers) == "table" then
                for _, st in pairs(req.answers) do
                    if type(st) == "table" then rows = rows + (tonumber(st.rows) or 0) end
                end
            end
            local expires = tonumber(req.expires) or 0
            if nowT > expires then
                open[nonce] = nil
                if saved then saved[nonce] = nil end
                if rows == 0 then
                    P(("peer ask: window closed, nobody answered (%s)")
                        :format(req.target and ("asked " .. PeerEsc(tostring(req.target), 40))
                            or "asked everyone"))
                    PeerSync()
                end
            elseif rows == 0 and not req.quietNoted
                and nowT >= (tonumber(req.at) or 0) + NSP_CONST.ASK_QUIET then
                -- Раннее предупреждение: окно ещё открыто, поэтому это не
                -- «не работает», а «пока молчат». Печатается ОДИН раз.
                req.quietNoted = true
                local left = math.floor((expires - nowT) / 60)
                if left < 1 then left = 1 end
                P(("peer ask: no answer yet, the window is open (%d min left)"):format(left))
                PeerSync()
            end
        end
    end
end

-- PeerStartTimer() — слив очереди по таймеру (26.11.2026).
--
-- До этой правки очередь уходила ТОЛЬКО с клика по 3D-миру: клиент пускал
-- SendChatMessage в канал лишь из hardware-события (замер: 66 893 клика = все
-- отправки, а движение/каст/цель/ролл = 7 000+ попыток и НОЛЬ отправок плюс
-- попапы ADDON_ACTION_BLOCKED). Живой SV показывал queued=60 при sent=0.
-- Аддон-сообщение такого гейта не имеет (проверено зондом NSGateProbe), поэтому
-- слив переносится на таймер.
--
-- Шаг NSP_CONST.PEER_TIMER_STEP (1.2 с): замер показал пачку ~10 и устойчивые
-- ~1 сообщение в секунду; всё сверх одного в секунду сервер выбрасывает МОЛЧА
-- (526 из 600 при 10/с). 1.2 с = 50 сообщений в минуту при потолке ~65.
--
-- Своя проверка интервала НЕ дублирует DrainPeerQueue: там PEER_GAP считается
-- для старого транспорта, а здесь свой шаг. Поэтому PEER_GAP при работе таймера
-- не мешает: таймер вызывает слив, когда сам решит.
-- PeerHasWork() — есть ли что отправлять прямо сейчас. ГЛОБАЛЬНАЯ, как и
-- остальные функции, которые зовёт таймер (DrainPeerTimer, PeerAskSweep):
-- локальная функция, объявленная НИЖЕ таймера, разрешается в nil-глобал и роняет
-- тик — именно так 11.12.2026 умер таймер peer (timerTicks=1, канал не
-- переподключён, приём нулевой).
-- ОТВЕТ НА ЗАПРОС (Q1)
-- тоже считается работой, и это не мелочь: ответ ставится в очередь внутри
-- DrainPeerQueue (PeerAnswerDue), а разгрузка запускается только при «есть что
-- отправлять». Пассивный клиент — стоит в городе, новых встреч нет (в этом
-- клиенте неймплейты молчат), очередь пуста — не разгружался никогда, и ответ
-- на чужой /nspy ask не уходил вообще. Живой случай 10.12.2026: askall 720 по
-- 11 пирам, askSent=11, askIn=0, ни одного A1 за сессию.
function PeerHasWork()
    if type(peerQueue) == "table" and #peerQueue > 0 then return true end
    local gearQ = peerStats.gearQueue
    if type(gearQ) == "table" and #gearQ > 0 then return true end
    return type(peerStats.askPending) == "table"
end

function PeerStartTimer()
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return false end
    if peerStats.timerOn then return true end
    peerStats.timerOn = true
    local function Step()
        -- ⚠️ Тик ОБЯЗАН перепланировать себя даже при ошибке. Живой случай
        -- 11.12.2026: помощник PeerHasWork был объявлен НИЖЕ этой функции, имя
        -- разрешилось в nil-глобал, тело упало — и таймер умер после первого тика
        -- (SV: timerTicks=1, timerSent=0, канал не переподключён, входящих ноль).
        -- Теперь ошибка ловится, считается в timerErr и видна в SV.
        local okTick, tickErr = pcall(function()
        peerStats.timerTicks = (peerStats.timerTicks or 0) + 1
        local okDb, db = pcall(GetDB)
        -- ── адаптивный тормоз канала (07.12.2026) ──────────────────────────
        -- peerStats.inCount — входящих сообщений за текущую минуту (окно уже
        -- ведётся в приёме). При потоке выше порога клиент приглушает СВОЮ
        -- отправку: на масштабе канал физически не тянет (при 1000 клиентах
        -- каждый получал бы ~50 тыс. сообщений в минуту), данные должны идти
        -- через сайт, а канал остаётся для малых групп и адресных ask.
        local nowT = time()
        local inRate = tonumber(peerStats.inCount) or 0
        local mode = "normal"
        if inRate >= (NSP_CONST.PEER_BRAKE_MUTE or 120) then
            mode = "mute"
        elseif inRate >= (NSP_CONST.PEER_BRAKE_QUIET or 40) then
            mode = "quiet"
        end
        if peerStats.brakeMode ~= mode then
            peerStats.brakeMode = mode
            D(("Peer brake: %s (in %d msg/min)"):format(mode, inRate))
        end
        peerStats.inRate = inRate
        local allowed = true
        if mode == "mute" then
            allowed = false
        elseif mode == "quiet" then
            allowed = nowT >= (tonumber(peerStats.brakeNext) or 0)
        end
        if okDb and type(db) == "table" and db.peerEnabled then
            -- Автоскрытие каналов в окнах чата (20.12.2026): по умолчанию каналы
            -- скрыты, показ — только `/nspy peer chat on`. Клиент сам возвращает
            -- канал в окно чата (вход, notice, смена зоны), поэтому раз в ~5 с
            -- снимаем снова, пока показ не включён пользователем.
            if okDb and type(db) == "table" and db.peerEnabled and not peerChatVisible then
                peerStats.visTicks = (peerStats.visTicks or 0) + 1
                if peerStats.visTicks % 4 == 0 and type(NspShowPeerChannel) == "function" then
                    pcall(NspShowPeerChannel, false)
                end
            end
            -- Только когда есть что отправлять: пустой тик не тратит канал.
            local pending = PeerHasWork()
            if pending and allowed then
                if mode == "quiet" then
                    peerStats.brakeNext = nowT + (NSP_CONST.PEER_BRAKE_GAP or 60)
                end
                local ok, err = pcall(DrainPeerTimer)
                if not ok then DbgErr("peerTimerDrain", err) end
            elseif pending and not allowed then
                peerStats.brakeHeld = (peerStats.brakeHeld or 0) + 1
            end
        end
        -- Свип открытых запросов идёт СВОИМ тиком, независимо от отправки:
        -- отсутствие ответа — это как раз то, о чём игрок должен узнать, а не
        -- то, что само пройдёт (29.11.2026). Условие пускает тик и тогда, когда
        -- в памяти пусто, а в SV остался запрос прошлой сессии: иначе его
        -- просроченная запись не вычистилась бы никогда, а ответы на живой
        -- запрос восстанавливаются лениво в приёме A1.
        if peerStats.askOpen ~= nil
            or (okDb and type(db) == "table" and type(db.peerAskOpen) == "table") then
            local okSweep, errSweep = pcall(PeerAskSweep)
            if not okSweep then DbgErr("peerAskSweep", errSweep) end
        end
        -- Обход пиров (/nspy askall): своим тиком, потому что он ставит СЛЕДУЮЩИЙ
        -- запрос, а не отправляет уже готовый. Внутри проверяются оба условия —
        -- шаг по времени и разгруженная очередь (29.11.2026).
        if okDb and type(db) == "table" and type(db.peerAskAll) == "table" then
            local okAll, errAll = pcall(PeerAskAllStep, db)
            if not okAll then DbgErr("peerAskAll", errAll) end
        end
        end)
        if not okTick then
            peerStats.timerErr = (peerStats.timerErr or 0) + 1
            peerStats.timerErrLast = tostring(tickErr):sub(1, 200)
            if type(DbgErr) == "function" then DbgErr("peerTimerTick", tickErr) end
        end
        C_Timer.After(NSP_CONST.PEER_TIMER_STEP, Step)
    end
    C_Timer.After(NSP_CONST.PEER_TIMER_STEP, Step)
    return true
end

-- PeerWireTimerSend(db, payload, channel) — отправка из таймера.
-- Отдельная от PeerWireSend только затем, чтобы считать счётчик timerSent и
-- чтобы ошибка таймера не смешивалась с ошибкой отправки по клику.
function PeerWireTimerSend(db, payload, channel)
    local ok, result, transport = PeerWireSend(db, payload, channel)
    if ok and result ~= false then
        peerStats.timerSent = (peerStats.timerSent or 0) + 1
    else
        peerStats.timerFail = (peerStats.timerFail or 0) + 1
        if type(db) == "table" and type(db.debug) == "table" then
            db.debug.peerSendError = tostring(result):sub(1, 150)
        end
    end
    return ok, result, transport
end

-- Замер возврата канала (15.11.2026). Гейт клиента сообщает о себе СОБЫТИЕМ
-- ADDON_ACTION_BLOCKED, а не результатом вызова, поэтому заблокированная
-- отправка выглядела ровно как успешная: в живом SV три строки BLOCKED стояли
-- вплотную к строкам «Peer sent», и понять, ушёл пакет или нет, было нельзя.
-- Пишем, что вызов реально вернул (с типом: часть клиентов на успехе не
-- возвращает ничего), и поднимаем счётчик, если отказ гейта случился в ту же
-- секунду. global, не local: в главном чанке 193 локала из 200.
function NspNoteSendRet(db, okSent, result, nowT)
    if type(db) ~= "table" or type(db.debug) ~= "table" then return false end
    db.debug.sendRet = ("ok=%s ret=%s:%s"):format(tostring(okSent), type(result),
        PeerEsc(tostring(result), 30))
    db.debug.sendRetAt = nowT
    local at = type(db.debug.blockedAt) == "table" and db.debug.blockedAt["UNKNOWN()"]
    if okSent and result == nil and at and (nowT - at) <= 1 then
        db.debug.peerGate = (db.debug.peerGate or 0) + 1
        -- Счётчик ЗА СЕССИЮ (26.11.2026). `peerGate` накопительный и в SavedVariables
        -- не сбрасывается, поэтому по нему нельзя ответить «проблема сейчас или
        -- это остаток прошлых сессий». Живой случай: в файле стояло 694, из них
        -- 437 приросли на старом коде, а сессия после починки дала РОВНО 0 — но
        -- по одному числу это было не видно.
        db.debug.gateSession = (db.debug.gateSession or 0) + 1
        -- В КАКОМ контексте нас заблокировали: движение/каст/цель — это НЕ
        -- hardware-события, а клик по миру — да. Без этого нельзя решить, какие
        -- триггеры отправки стоит убрать (16.11.2026).
        db.debug.gateWhy = db.debug.gateWhy or {}
        local why = tostring(db.debug.lastDrainWhy or "?")
        db.debug.gateWhy[why] = (db.debug.gateWhy[why] or 0) + 1
        return true
    end
    return false
end

-- Чья блокировка (15.11.2026). Счётчик рос на блокировке ЛЮБОГО аддона, поэтому
-- «UNKNOWN() = 147» не отвечал на вопрос «сколько раз блокировали нас» и не имел
-- метки времени — цифра неизвестно чья и неизвестно за какой период. Свои
-- вызовы идут в blocked (+ blockedAt со временем), чужие — в blockedOther с
-- именем аддона, чтобы их не путали с нашими. global: в чанке 193 локала из 200.
function NspNoteBlock(db, addon, func, nowT, event)
    if type(db) ~= "table" or type(db.debug) ~= "table" then return false end
    local ours = type(addon) == "string" and addon:find("NearbySpy", 1, true) ~= nil
    if ours then
        db.debug.blocked = db.debug.blocked or {}
        db.debug.blocked[func] = (db.debug.blocked[func] or 0) + 1
        -- За сессию, рядом с накопительным: см. комментарий в NspNoteSendRet.
        db.debug.blockedSession = (db.debug.blockedSession or 0) + 1
        db.debug.blockedAt = db.debug.blockedAt or {}
        db.debug.blockedAt[func] = nowT
        db.debug.blockedEvent = db.debug.blockedEvent or {}
        db.debug.blockedEvent[func] = event
        return true
    end
    db.debug.blockedOther = db.debug.blockedOther or {}
    local key = tostring(addon) .. " -> " .. tostring(func)
    key = key:sub(1, 90)
    db.debug.blockedOther[key] = (db.debug.blockedOther[key] or 0) + 1
    return false
end

local function DrainPeerQueue()
    local db = GetDB()
    if not db.peerEnabled then return end
    -- Ответ на запрос пира (Q1, 24.11.2026): если запрос пришёл и его задержка
    -- истекла, записи встают в очередь ЗДЕСЬ — до выбора слота — чтобы уйти
    -- тем же кликом, который иначе ушёл бы на чужую пачку.
    if PeerAnswerDue then pcall(PeerAnswerDue, db) end
    -- ── Очерёдность «встречи или экипировка» (20.11.2026, второй заход) ────
    -- Сначала gear отправлялся ТОЛЬКО при пустой очереди встреч. На живом
    -- прогоне это оказалось голоданием: очередь встреч стояла на 55 из 60 и не
    -- пустела, поэтому gear не уходил НИКОГДА (gearSent=0, gearQueued=24/24,
    -- gearDropped=48 — вытеснено из переполненной очереди).
    --
    -- Причина не в канале: отправок было 1.6/мин при серверном лимите ~10/мин.
    -- Узкое место — hardware-гейт: отправка идёт только на клик по миру, и
    -- пока кликов мало, очередь встреч не разгружается до нуля.
    --
    -- Правило теперь: gear получает КАЖДЫЙ ТРЕТИЙ слот (при переполнении своей
    -- очереди — каждый второй), а при пустой очереди встреч — сразу. Вытеснение
    -- из полной очереди gear означает гарантированную потерю, тогда как встреча
    -- ещё подождёт в очереди (PEER_TTL = 600 с). Один слот, отданный gear,
    -- встречи не убивает — они разгружаются на следующем клике.
    peerStats.sendTurns = (peerStats.sendTurns or 0) + 1
    local gearQ = peerStats.gearQueue
    local gearLen = (type(gearQ) == "table") and #gearQ or 0
    if gearLen > 0 then
        local full = gearLen >= PEER_GEAR_QUEUE_MAX
        local every = full and 2 or 3
        if #peerQueue == 0 or full or (peerStats.sendTurns % every == 0) then
            -- PeerDrainGear возвращает true, только если реально отправил
            -- (например, gap ещё не прошёл) — иначе слот не тратим и отдаём
            -- его встречам.
            if PeerDrainGear(db) then return end
        end
    end
    if #peerQueue == 0 then return end
    local nowT = time()
    -- Адаптивный интервал: при большой очереди отправляем чаще, иначе канал
    -- захлёбывается после /who-скана. Но если сервер только что отказал
    -- (THROTTLED) — наоборот, ждём дольше.
    local gap = (#peerQueue >= PEER_BUSY_LEN) and PEER_GAP_BUSY or PEER_GAP
    if peerStats.throttleUntil and nowT < peerStats.throttleUntil then
        gap = PEER_GAP_THROTTLED
    end
    if nowT - peerStats.lastSend < gap then return end
    -- Подрезка смотрит ВСЮ очередь, а не только голову: раньше `while` крутился
    -- на head, и голова-запрос (свежая) не давала истечь записям за собой —
    -- они стояли, пока не вытеснялись переполнением. Запрос при истечении
    -- называется своим именем и считается отдельно: «Peer ask expired» —
    -- это потеря управляющего пакета, а не рядовой встречи.
    do
        local i = 1
        while i <= #peerQueue do
            local it = peerQueue[i]
            -- У ответов своё время жизни: они встают в очередь ЗАЛПОМ на 300
            -- строк, и при серверном троттлинге (интервал 15 с вместо 1.2)
            -- слив 60 сообщений растягивается на 15 минут — обычные 600 с
            -- убили бы последнюю треть ответа неотправленной.
            local ttl = it.ans and NSP_CONST.PEER_ANSWER_TTL or PEER_TTL
            if nowT - (tonumber(it.at) or nowT) > ttl then
                table.remove(peerQueue, i)
                peerQueued[it.key] = nil
                peerStats.dropped = peerStats.dropped + 1
                if type(it.raw) == "string" then
                    peerStats.askExpired = (peerStats.askExpired or 0) + 1
                    D(("Peer ask expired before send: %s")
                        :format(PeerEsc(PeerItemLabel(it), 40)))
                else
                    D(("Peer expired before send: %s")
                        :format(PeerEsc(PeerItemLabel(it), 40)))
                end
            else
                i = i + 1
            end
        end
    end
    if #peerQueue == 0 then return end
    local channel = GetChannelName(PeerChannelName())
    if not channel or channel == 0 then
        -- The usual reason for a silent outbound queue: we never joined the
        -- channel (or the client dropped it on a zone change). One line a
        -- minute, otherwise every mouse click would repeat it.
        if nowT - peerStats.lastNoChannel >= 60 then
            peerStats.lastNoChannel = nowT
            D(("Peer send blocked: channel %s not joined (%s), q=%d")
                :format(PeerChannelName(), tostring(channel), #peerQueue))
            PeerSync()
        end
        return
    end
    -- Транспорт выбирает PeerWireSend: аддон-сообщение (основной) с фолбэком на
    -- SendChatMessage. Здесь достаточно убедиться, что есть ХОТЯ БЫ один —
    -- раньше проверялся только канальный, и клиент без него не отправил бы
    -- ничего, даже если аддон-сообщения работают.
    local hasAddon = C_ChatInfo and type(C_ChatInfo.SendAddonMessage) == "function"
    local send = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
    if not hasAddon and type(send) ~= "function" then return end

    -- ── Управляющий пакет (запрос Q1, 24.11.2026) ───────────────────────────
    -- Он уже собран целиком и в пачку не пакуется: это одно короткое
    -- сообщение, а не запись о встрече. Стоит в голове очереди, поэтому уходит
    -- первым же свободным слотом.
    local ctl = peerQueue[1]
    if ctl and type(ctl.raw) == "string" then
        if ctl.raw:find("|", 1, true) then
            db.debug.peerSendError = "ask payload contains '|' (server rejects it)"
            table.remove(peerQueue, 1)
            peerQueued[ctl.key] = nil
            PeerSync()
            return
        end
        local okC, resultC, trC = PeerWireSend(db, ctl.raw, channel)
        if NspNoteSendRet(db, okC, resultC, nowT) then
            D(("Peer gate: a block fired with this ask send (total %d)")
                :format(db.debug.peerGate or 0))
        end
        if not okC or resultC == false then
            db.debug.peerSendError = tostring(resultC):sub(1, 150)
            D(("Peer ask send error (%s): %s"):format(tostring(trC), PeerEsc(db.debug.peerSendError, 120)))
            PeerSync()
            return
        end
        table.remove(peerQueue, 1)
        peerQueued[ctl.key] = nil
        peerStats.lastSend = nowT
        peerStats.askSent = (peerStats.askSent or 0) + 1
        db.debug.peerSendError = nil
        D(("Peer ask sent: %s (%d bytes) q=%d"):format(
            PeerEsc(ctl.label or "?", 30), #ctl.raw, #peerQueue))
        PeerSync()
        return
    end

    -- ── Сборка пачки ────────────────────────────────────────────────────────
    -- Одна отправка = одно сообщение канала, а PEER_GAP даёт лишь 6 отправок в
    -- минуту. /who-скан на 20 человек при этом не успевал разгрузиться: очередь
    -- переполнялась, и через PEER_TTL записи сгорали неотправленными (живой лог
    -- 10.11.2026: пять строк "expired before send" подряд).
    --
    -- В одно сообщение влезает 3 записи (проверено по байтам: заголовок общий,
    -- записи через "|", разделитель безопасен — PeerField не пропускает "|" в
    -- имени/зоне). Пачка собирается только из записей ОДНОГО game+realm:
    -- мир — часть заголовка, иначе его пришлось бы повторять в каждой записи,
    -- съев весь выигрыш.
    -- ── Справедливый слот живому обмену (29.11.2026) ─────────────────────────
    -- Пока голова очереди — строка ответа, она занимает ЕДИНСТВЕННЫЙ слот слива:
    -- 600 строк = 120 сообщений = ~2.4 минуты, и всё это время живые встречи
    -- стоят неотправленными. Замер не нужен: шаг слива один (1.2 с), очередь
    -- FIFO, а строки ответа встают в голову залпом.
    -- Решение — не второй канал (выигрыш висел бы на неизвестном: серверный
    -- лимит считается на канал или на клиента — не измерено), а честное
    -- деление имеющегося слота: каждый N-й слот отдаётся рядовой записи, если
    -- она есть в очереди. Ответ удлиняется на ~10%, зато перестаёт быть пробкой.
    -- Порядок строк ответа при этом не меняется: вынутая из середины рядовая
    -- запись только СКЛЕИВАЕТ соседние строки ответа в пачку.
    do
        local head0 = peerQueue[1]
        if head0 and head0.ans and (peerStats.ansStreak or 0) >= NSP_CONST.PEER_ANS_STREAK then
            local pick = 0
            for i = 2, #peerQueue do
                local it = peerQueue[i]
                if not it.ans and type(it.raw) ~= "string" then pick = i; break end
            end
            if pick > 0 then
                local urgent = table.remove(peerQueue, pick)
                table.insert(peerQueue, 1, urgent)
                peerStats.ansStreak = 0
                D(("Peer fair slot: %s goes ahead of an answer (q=%d)")
                    :format(PeerEsc(PeerItemLabel(urgent), 40), #peerQueue))
            end
        end
    end

    local head = peerQueue[1]
    -- Игра в заголовке — один символ: "forever" (7 байт) -> "f". Если
    -- значение не в таблице (новая игра), уходит как есть, чтобы не потерять
    -- запись; приём понимает оба вида.
    local headGame = PeerEncode("game", head.game)
    -- 'q' (нет значения) и 'z' (неизвестное значение) здесь одинаково означают
    -- «кодом игру не передать»: тогда уходит имя игры как есть, приём понимает
    -- значение длиной больше одного символа.
    if headGame == PEER_CODE_UNKNOWN or headGame == PEER_CODE_NONE then headGame = head.game end
    -- Заголовок "N6;game;realm;" входит в лимит сообщения, поэтому считается
    -- сразу: без него пачка вылезала за PEER_PAYLOAD_MAX (живой прогон теста:
    -- 252 байта при лимите 240).
    -- Мир в заголовке — КОДОМ (20.11.2026): 1 байт вместо 22 у "CAMWOW EU4
    -- Realm 6 PvP". В режиме N5 мир уходит ТЕКСТОМ: старый клиент код не
    -- поймёт, а он для этого режима и нужен. Мир вне таблицы уходит текстом в
    -- любом режиме — приём различает код и имя по длине.
    local headRealm = head.realm
    if PEER_PROTO ~= "N5" then headRealm = PeerRealmCode(head.realm) or head.realm end
    -- ── Ответ на запрос — своим тегом A1 (24.11.2026) ───────────────────────
    -- Владелец потребовал отдельный код протокола для ответов, и это
    -- правильнее «рядового трафика»: ответ адресован ОДНОМУ запросившему, а
    -- если он уходит как N7, его записывают ВСЕ клиенты канала — чужие базы
    -- наполняются данными, которых никто не просил.
    --   A1;nonce;<внутренний пакет, как есть>   →  A1;nonce;N7;f;realm;rec1,rec2
    -- Клиент без поддержки A1 отбивает пакет на незнакомом протоколе; клиент с
    -- поддержкой применяет его только при совпадении nonce со СВОИМ запросом.
    -- Обёртка стоит ~10 байт, поэтому бюджет внутреннего пакета уменьшается —
    -- иначе пачка вылезла бы за предел сообщения.
    local headAns = head.ans
    local wrapper = headAns and ("A1;" .. tostring(headAns) .. ";") or ""
    local payloadMax = PEER_PAYLOAD_MAX - #wrapper
    -- Заголовок "N6;game;realm;" входит в лимит сообщения, поэтому считается
    -- сразу: без него пачка вылезала за PEER_PAYLOAD_MAX (живой прогон теста:
    -- 252 байта при лимите 240).
    -- Мир в заголовке — КОДОМ (20.11.2026): 1 байт вместо 22 у "CAMWOW EU4
    -- Realm 6 PvP". В режиме N5 мир уходит ТЕКСТОМ: старый клиент код не
    -- поймёт, а он для этого режима и нужен. Мир вне таблицы уходит текстом в
    -- любом режиме — приём различает код и имя по длине.
    local headerLen = #PEER_PROTO + 1 + #headGame + 1 + #headRealm + 1
    local batch, batchLen = { head }, headerLen + #head.rec
    local i = 2
    while i <= #peerQueue and #batch < PEER_BATCH_MAX do
        local it = peerQueue[i]
        if it.game ~= head.game or it.realm ~= head.realm then break end
        -- Ответы разных запросов в одну пачку не склеиваются: nonce — часть
        -- обёртки, и второй nonce сделал бы пакет нечитаемым для получателя.
        if it.ans ~= headAns then break end
        local add = 1 + #it.rec           -- разделитель + сама запись
        if batchLen + add > payloadMax then break end
        batch[#batch + 1] = it
        batchLen = batchLen + add
        i = i + 1
    end

    local payload
    -- Запись под текущий протокол: в режиме N5 (переходный) поля идут текстом.
    local function recFor(it)
        return (PEER_PROTO == "N5") and (it.legacyRec or it.rec) or it.rec
    end
    -- В переходном режиме N5 игра тоже текстом: старый клиент кода не поймёт.
    local gameForWire = (PEER_PROTO == "N5") and head.game or headGame
    if #batch == 1 then
        payload = PEER_PROTO .. ";" .. gameForWire .. ";" .. headRealm .. ";" .. recFor(head)
    else
        local parts = {}
        for k = 1, #batch do parts[k] = recFor(batch[k]) end
        payload = PEER_PROTO .. ";" .. gameForWire .. ";" .. headRealm .. ";" .. table.concat(parts, PEER_BATCH_SEP)
    end
    -- Обёртка ответа (A1): снаружи чужой nonce, внутри — готовый обычный пакет.
    if headAns then payload = wrapper .. payload end

    -- Последняя защита перед отправкой: сервер отклоняет сообщение с '|' как
    -- «Invalid escape code», и пакет с ним не уходит НИКОГДА (проверено в игре
    -- 10.11.2026). Лучше не отправить и сказать об этом, чем молча копить
    -- очередь: ошибка видна в db.debug.peerSendError.
    if payload:find("|", 1, true) then
        db.debug.peerSendError = "payload contains '|' (server rejects it)"
        D(("Peer send blocked: '|' in payload (%s)"):format(PeerEsc(payload, 60)))
        PeerSync()
        return
    end

    local ok, result, transport = PeerWireSend(db, payload, channel)
    if NspNoteSendRet(db, ok, result, nowT) then
        D(("Peer gate: a block fired with this send, packet may be lost (total %d)")
            :format(db.debug.peerGate or 0))
    end
    if not ok or result == false then
        db.debug.peerSendError = tostring(result):sub(1, 150)
        D(("Peer send error (%s): %s"):format(tostring(transport), PeerEsc(db.debug.peerSendError, 120)))
        PeerSync()
        return
    end
    local names = {}
    for k = 1, #batch do
        local it = batch[k]
        table.remove(peerQueue, 1)
        peerQueued[it.key] = nil
        peerSent[it.key] = true
        names[#names + 1] = PeerEsc(it.name or "?", 20)
    end
    peerStats.lastSend = nowT
    peerStats.sent = peerStats.sent + #batch
    peerStats.batched = (peerStats.batched or 0) + ((#batch > 1) and 1 or 0)
    -- Счётчик подряд идущих сообщений ОТВЕТА (29.11.2026). По нему слив решает,
    -- когда уступить слот живой записи; см. блок «справедливый слот».
    if headAns then
        peerStats.ansStreak = (peerStats.ansStreak or 0) + 1
    else
        peerStats.ansStreak = 0
    end
    db.debug.peerSendError = nil
    D(("Peer sent: %s%s q=%d sent=%d"):format(
        table.concat(names, ", "), (#batch > 1) and (" [batch " .. #batch .. "]") or "",
        #peerQueue, peerStats.sent))
    PeerSync()
end

-- DrainPeerTimer() — слив по таймеру (26.11.2026). Отдельная запись нужна
-- ровно затем, чтобы обойти СВОЙ интервал старого транспорта: внутри
-- DrainPeerQueue стоит `nowT - peerStats.lastSend < PEER_GAP → return`, и без
-- сброса таймер попадал бы под чужой шаг (10 с) вместо своего (1.2 с).
-- Сам шаг таймера уже проверен вызывающим, поэтому сбрасывать lastSend здесь
-- безопасно: две отправки в одну секунду всё равно не сложатся, таймер идёт
-- раз в PEER_TIMER_STEP.
function DrainPeerTimer()
    -- Пауза троттла (коды 3/8 или THROTTLED-нотис): тик НЕ должен сбрасывать
    -- lastSend и бить снова каждые 1.2 с — иначе пауза не наступает никогда
    -- (Альянс 22.12.2026: sendCode=8, 1012 тиков, очередь не уходит).
    if peerStats.throttleUntil and time() < peerStats.throttleUntil then
        peerStats.throttleHeld = (peerStats.throttleHeld or 0) + 1
        return false
    end
    peerStats.lastSend = 0
    -- Счётчик timerSent раньше жил в PeerWireTimerSend, но слив идёт через
    -- DrainPeerQueue → PeerWireSend, то есть мимо этой обёртки: в живом SV
    -- 26.11.2026 таймер отработал десятки раз (queued=0), а timerSent остался 0.
    -- Считаем ДЕЛЬТУ отправленного вокруг вызова — так счётчик не зависит от
    -- того, через какую функцию прошла отправка.
    local before = peerStats.sent or 0
    local gearBefore = peerStats.gearSentCount or 0
    local ok, err = pcall(DrainPeerQueue)
    local added = ((peerStats.sent or 0) - before) + ((peerStats.gearSentCount or 0) - gearBefore)
    if added > 0 then
        peerStats.timerSent = (peerStats.timerSent or 0) + added
    elseif not ok then
        peerStats.timerFail = (peerStats.timerFail or 0) + 1
    end
    if not ok then error(err, 0) end
    return added > 0
end

-- ── Запрос базы у пиров: пакеты Q1 (запрос) и A1 (ответ) — 24.11.2026 ──────
-- Обмен был односторонним: N7 — встречи, G7 — экипировка и билд. Запроса
-- «пришли, что у тебя есть» в протоколе не было, поэтому добавлены ДВА тега:
--
--   запрос: Q1;game;realm;minutes;nonce          (~26 байт)
--   ответ:  A1;nonce;<обычный пакет>             → A1;k3f;N7;f;realm;rec1,rec2
--                                                 → A1;k3f;G7;f;realm;name;…
--
-- Почему у ответа СВОЙ тег (требование владельца 24.11.2026): ответ адресован
-- одному запросившему, а обычные N7/G7 записывают ВСЕ клиенты канала — чужие
-- базы наполнялись бы данными, которых никто не просил. С тегом A1 посторонний
-- клиент выбрасывает пакет (старый — на незнакомом протоколе, новый — на
-- несовпадении nonce), а наш разбор переиспользует обычный код внутри обёртки.
--
-- Ответ ограничен не размером базы, а каналом: в сообщение влезает 5 записей,
-- шаг слива 1.2 с, то есть ~250 записей в минуту. Отсюда верхушка по свежести
-- (NSP_CONST.ASK_ROWS = 600 записей ≈ 2.5 мин канала) плюс несколько снапшотов
-- (NSP_CONST.ASK_GEAR). Замер 27.11.2026: 15 стояло под старый транспорт, где
-- ответ уходил в чат и его видели люди; 300 — под аддон-сообщения.

-- PeerNormName(s) — имя в сравнимом виде: без регистра, без лишних пробелов.
-- Замер по живому SV (240 отправителей в канале): двойные имена приходят ВСЕГДА
-- через ОДИН пробел («Youtchi Zerling», «Grishnákh Soulrend»), дефисов и цифр
-- в именах нет. Но ввод игрока бывает с лишним пробелом после копипаста, и
-- тогда точное сравнение молча не срабатывало бы.
function PeerNormName(s)
    if type(s) ~= "string" then return "" end
    s = s:lower():gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    return s
end

-- PeerIsMe(name) — это имя нашего персонажа? Нужно адресному запросу (Q1 с
-- именем): отвечать должен ТОЛЬКО названный игрок, иначе «спросим по очереди»
-- снова превращается в залп от всех участников канала.
--
-- ⚠️ Двойные имена. UnitName отдаёт имя и фамилию ДВУМЯ значениями, а в канале
-- и в базе они склеены пробелом, поэтому сравнение идёт по склеенной форме.
-- Голое имя при наличии фамилии НЕ считается совпадением: иначе запрос «Wolff»
-- получил бы ответ и от «Wolff», и от «Wolff Magy» — то есть адресность теряла
-- бы смысл ровно там, ради чего делалась. Дефис приравнивается к пробелу:
-- внутри клиента двойное имя хранится через дефис, и игрок может набрать так.
function PeerIsMe(name)
    local want = PeerNormName(name)
    if want == "" then return false end
    local wantDash = (want:gsub("%-", " "))
    local me, surname = UnitName("player")
    if type(me) ~= "string" or me == "" then return false end
    local forms
    if type(surname) == "string" and surname ~= "" then
        forms = {me .. " " .. surname, me .. "-" .. surname}
    else
        forms = {me, me .. "-" .. PlayerRealm()}
    end
    for i = 1, #forms do
        local have = PeerNormName(forms[i])
        if have == want or (have:gsub("%-", " ")) == wantDash then return true end
    end
    return false
end

-- PeerAskSend(db, minutes, target) — поставить запрос в очередь канала.
-- target = nil → запрос всем (вещание); иначе спрашиваем ТОЛЬКО названного.
-- true + payload при успехе, false + причина при отказе.
function PeerAskSend(db, minutes, target)
    if type(db) ~= "table" then return false, "no database" end
    if not db.peerEnabled then return false, "sharing is off (/nspy peer on)" end
    minutes = math.floor(tonumber(minutes) or 60)
    if minutes < NSP_CONST.ASK_MIN then minutes = NSP_CONST.ASK_MIN end
    if minutes > NSP_CONST.ASK_MAX then minutes = NSP_CONST.ASK_MAX end
    -- GetChannelName возвращает ДВА значения (id, имя): в сравнении берём
    -- только первое, иначе во второй аргумент форматирования уехало бы имя.
    local chan = GetChannelName(PeerChannelName())
    if not chan or chan == 0 then
        return false, ("channel %s is not joined (/nspy peer on)"):format(PeerChannelName())
    end
    -- Мир для запроса не нужен: он не едет в пакете (требование владельца
    -- 24.11.2026), а ответ собирается по миру КАЖДОЙ записи. Раньше здесь стоял
    -- отказ «realm unknown» — он запрещал спросить в клиенте, который не отдал
    -- имя мира, хотя для запроса это уже не нужно.
    -- Локальная переменная остаётся только для метаданных элемента очереди
    -- (по ней видно, из какого мира запрос), поэтому пустое значение допустимо.
    local realm = PlayerRealm()
    if target then
        target = tostring(target)
        -- Имя едет ТЕКСТОМ (в отличие от прочих полей): оно не из конечного
        -- множества. PeerField запрещает разделители и управляющие символы —
        -- без него имя с ';' развалило бы пакет на лишние поля.
        if not PeerField(target, 60) then return false, "bad player name" end
        -- Просить у самого себя бессмысленно: ответ придёт от нас же и будет
        -- отброшен как собственное эхо.
        if PeerIsMe(target) then return false, "that is your own character" end
    end
    -- Пакет запроса — МИНИМАЛЬНЫЙ: `Q1;минуты;nonce[;имя]`. Игры и мира в нём
    -- НЕТ (замечание владельца 24.11.2026): канал уже определяет, кто слышит
    -- запрос, а мир каждой записи едет в самих N7-ответах — дублировать его в
    -- запросе значит тратить байты и заставлять приём сверять поле, которое
    -- ничего не решает.
    -- nonce уникален на КАЖДЫЙ запрос: по нему привязан и ключ дедупа ответа, и
    -- запись в таблице открытых запросов. Счётчик нужен потому, что при обходе
    -- пиров по очереди два запроса попадают в одну секунду — одного лишь
    -- time() не хватило бы, nonce совпал бы и второй ответ считался чужим.
    peerStats.askSeq = (peerStats.askSeq or 0) + 1
    local nonce = PeerB36(math.floor(time() % 1678591) + 1870) .. PeerB36(peerStats.askSeq)
    if #nonce > 8 then nonce = nonce:sub(-8) end
    local parts = {"Q1", PeerB36(minutes), nonce}
    if target then parts[#parts + 1] = target end
    local payload = table.concat(parts, ";")
    if #payload > PEER_PAYLOAD_MAX then return false, "request too long" end
    if payload:find("|", 1, true) then return false, "request contains '|'" end
    local key = "ask|" .. nonce
    for i = 1, #peerQueue do
        if peerQueue[i].key == key then return false, "the same request is already queued" end
    end
    local nowT = time()
    peerStats.askTargetAt = peerStats.askTargetAt or {}
    -- Один и тот же адресат не чаще ASK_TARGET_GAP: при обходе легко дважды
    -- кликнуть по тому же имени, а канал этого не любит. Для запроса «всем»
    -- ключ — "all": он стоит дороже всех (отвечают сразу все), поэтому
    -- ограничен тем же интервалом.
    local gateKey = target or "all"
    local prev = tonumber(peerStats.askTargetAt[gateKey]) or 0
    if prev > 0 and nowT - prev < NSP_CONST.ASK_TARGET_GAP then
        return false, ("already asked %s %ds ago")
            :format(target or "everyone", nowT - prev)
    end
    peerStats.askTargetAt[gateKey] = nowT
    -- Место под запрос освобождаем САМИ и только за счёт рядовой записи:
    -- без этой проверки вставка давала 61 элемент при лимите 60 (живой SV
    -- 26.11.2026), а очередь за потолком потом считалась «полной» вечно.
    if #peerQueue >= PEER_QUEUE_MAX then
        local victim = PeerEvictIndex()
        if victim > 0 then
            local gone = table.remove(peerQueue, victim)
            peerQueued[gone.key] = nil
            peerStats.dropped = peerStats.dropped + 1
            D(("Peer queue full: dropped %s (making room for a request)")
                :format(PeerEsc(PeerItemLabel(gone), 40)))
        end
    end
    -- В голову очереди: запрос — это одна короткая строка, и ждать за пачкой
    -- встреч ему незачем.
    table.insert(peerQueue, 1, {
        key = key, raw = payload, name = "?", at = nowT,
        game = db.game, realm = realm,
        label = target and ("Q1 %dm -> %s"):format(minutes, target) or ("Q1 %dm"):format(minutes),
    })
    peerQueued[key] = true
    -- Открытые запросы: их МОЖЕТ быть несколько одновременно, иначе обход по
    -- очереди ломался бы — второй запрос закрывал окно первого, и его ответ
    -- отбрасывался как «чужой». Храним по nonce, самый старый вытесняется.
    local open = peerStats.askOpen
    if type(open) ~= "table" then open = {}; peerStats.askOpen = open end
    local live, oldest, oldestAt = 0, nil, nil
    for n, req in pairs(open) do
        if nowT > (tonumber(req.expires) or 0) then
            open[n] = nil
        else
            live = live + 1
            local at = tonumber(req.at) or 0
            if not oldestAt or at < oldestAt then oldest, oldestAt = n, at end
        end
    end
    if live >= NSP_CONST.ASK_OPEN_MAX and oldest then open[oldest] = nil end
    open[nonce] = {target = target, minutes = minutes, at = nowT,
        -- Поле НЕ называем until: это зарезервированное слово Lua, и
        -- `req.until` не компилируется вовсе (ловится первым же прогоном).
        expires = nowT + NSP_CONST.ASK_OPEN_TTL}
    -- Копия в SavedVariables (29.11.2026): /reload стирает таблицу в памяти, а
    -- пир продолжает сливать ответ ещё несколько минут — без сохранённого nonce
    -- эти пакеты отбивались как чужие (живой SV: «Peer answer ignored: no open
    -- requests» через 10 минут после отправки). Хранится только nonce, адресат,
    -- срок и число строк: ничего секретного, и оно само истекает по TTL.
    if type(db) == "table" then
        if type(db.peerAskOpen) ~= "table" then db.peerAskOpen = {} end
        local kept, n = {}, 0
        for n2, r in pairs(db.peerAskOpen) do
            if type(r) == "table" and nowT <= (tonumber(r.expires) or 0) then
                kept[n2] = r
                n = n + 1
            end
        end
        -- Потолок как у таблицы в памяти: иначе SV копил бы nonce годами.
        if n > NSP_CONST.ASK_OPEN_MAX then
            local oldest, oldestAt
            for n2, r in pairs(kept) do
                local at = tonumber(r.at) or 0
                if not oldestAt or at < oldestAt then oldest, oldestAt = n2, at end
            end
            if oldest then kept[oldest] = nil end
        end
        kept[nonce] = {target = target, minutes = minutes, at = nowT,
            expires = nowT + NSP_CONST.ASK_OPEN_TTL, rows = 0}
        db.peerAskOpen = kept
    end
    peerStats.askOut = (peerStats.askOut or 0) + 1
    D(("Peer ask queued: %s"):format(payload))
    PeerSync()
    return true, payload
end

-- PeerAskKnownPeers() — кого мы слышали в канале и КОГДА в последний раз.
-- Нужен для обхода по очереди: имена берём из tally отправителей, время — из
-- peerSeen (оба поля живут в SavedVariables; peerStats в памяти на логауте
-- обнуляется).
--
-- Порядок — по СВЕЖЕСТИ, а не по числу пакетов (02.12.2026). Прежняя сортировка
-- по счётчику ставила первыми самых болтливых за всю историю файла, то есть
-- чаще всего давно вышедших: обход тратил шаг 45 с на игрока, которого в
-- канале нет, и отвечать ему было нечем.
-- Возвращает массив {name=..., count=..., at=...}, где at = 0 значит «время
-- неизвестно» (файл от версии до 02.12.2026) — такие идут последними.
function PeerAskKnownPeers(db)
    local out = {}
    if type(db) ~= "table" or type(db.debug) ~= "table" then return out end
    local senders = db.debug.peerSenders
    if type(senders) ~= "table" then return out end
    local seen = db.debug.peerSeen
    if type(seen) ~= "table" then seen = {} end
    for name, count in pairs(senders) do
        if type(name) == "string" and name ~= "" then
            out[#out + 1] = {name = name, count = tonumber(count) or 0,
                             at = tonumber(seen[name]) or 0}
        end
    end
    table.sort(out, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        if a.count == b.count then return a.name < b.name end
        return a.count > b.count
    end)
    return out
end

-- PeerAskAllStep(db) — обход пиров по очереди (/nspy askall, 29.11.2026).
--
-- Зачем: адресный запрос — единственный способ забрать у пира много записей,
-- не заставляя отвечать ВСЕХ сразу (вещательный /nspy ask при ASK_ROWS 600
-- занимает канал на десятки минут). Но вбивать ники руками по одному из
-- /nspy ask list — ручная работа, а список уже есть в счётчике отправителей
-- канала (db.debug.peerSenders), то есть это ровно те, кто в канале говорят.
--
-- Условия шага — ОБА, и второе важнее первого:
--   • прошёл ASK_ALL_GAP от предыдущего запроса (не забивать канал подряд);
--   • очередь слива разгружена (<= ASK_ALL_QUEUE_LOW сообщений). Без него
--     следующий запрос встаёт, пока предыдущий ответ ещё идёт: два-три ответа
--     по 120 сообщений упираются в канал (у него ~65 сообщений в минуту), и
--     часть выбрасывается молча.
--
-- Состояние живёт в SavedVariables (db.peerAskAll): /reload иначе убивал бы
-- обход МОЛЧА — ровно та же ловушка, из-за которой пришлось сохранять
-- peerAskOpen.
function PeerAskAllStep(db)
    if type(db) ~= "table" then return false end
    local job = db.peerAskAll
    if type(job) ~= "table" then return false end
    local list = job.list
    if type(list) ~= "table" or #list == 0 then
        db.peerAskAll = nil
        return false
    end
    if not db.peerEnabled then
        db.peerAskAll = nil
        P("askall: stopped - sharing is off (/nspy peer on)")
        PeerSync()
        return false
    end
    local nowT = time()
    if nowT < (tonumber(job.nextAt) or 0) then return false end
    if #peerQueue > NSP_CONST.ASK_ALL_QUEUE_LOW then return false end
    local i = tonumber(job.index) or 1
    if i > #list then
        -- Конец обхода: снимаем задание и говорим только итог. Никаких
        -- подсказок — по просьбе владельца (29.11.2026) askall печатает лишь
        -- прогресс, а справка живёт в /nspy help.
        db.peerAskAll = nil
        P(("askall done: %d asked, %d skipped"):format(
            tonumber(job.sent) or 0, tonumber(job.skipped) or 0))
        PeerSync()
        return false
    end
    local name = tostring(list[i] or "")
    -- Индекс двигаем ДО отправки: если PeerAskSend падает по pcall, обход не
    -- должен вечно стоять на одном имени.
    job.index = i + 1
    job.nextAt = nowT + NSP_CONST.ASK_ALL_GAP
    local okS, done, payload = pcall(PeerAskSend, db, job.minutes, name)
    if okS and done then
        job.sent = (tonumber(job.sent) or 0) + 1
        P(("askall %d/%d: %s"):format(i, #list, name))
        -- Чтобы streak ответов не блокировал живые записи между запросами.
        peerStats.ansStreak = 0
    else
        job.skipped = (tonumber(job.skipped) or 0) + 1
        P(("askall %d/%d: %s skipped (%s)")
            :format(i, #list, name, tostring(okS and payload or done)))
    end
    PeerSync()
    return true
end

-- PeerAnswerDue(db) — собрать ответ на пришедший Q1, когда прошла случайная
-- задержка. Вызывается из разгрузки очереди, поэтому ответ уходит тем же
-- кликом по миру, что и обычные пакеты.
function PeerAnswerDue(db)
    local req = peerStats.askPending
    if type(req) ~= "table" then return false end
    local nowT = time()
    if nowT < (tonumber(req.due) or 0) then return false end
    peerStats.askPending = nil
    if type(db) ~= "table" or not db.peerEnabled then return false end
    -- Канал отвечает не чаще NSP_CONST.ASK_GAP: два запроса подряд не должны
    -- давать два ответа, иначе один игрок займёт канал чужими записями.
    if peerStats.askLastAnswer
        and nowT - peerStats.askLastAnswer < NSP_CONST.ASK_GAP then
        peerStats.askSkipped = (peerStats.askSkipped or 0) + 1
        D("Peer ask answer skipped: channel answered recently")
        PeerSync()
        return false
    end
    local cutoff = nowT - (tonumber(req.minutes) or 60) * 60
    local rows = {}
    for key, p in pairs(db.players or {}) do
        local ls = tonumber(p.lastSeen) or 0
        -- Только СВОИ встречи: чужое (source == "peer") не пересылаем — иначе
        -- канал становится релеем, а получатель принимает это за наблюдение.
        if ls > 0 and ls >= cutoff and (p.source or "") ~= "peer"
            and p.class and p.level and p.name then
            rows[#rows + 1] = {key = key, p = p, ls = ls}
        end
    end
    if #rows == 0 then
        peerStats.askEmpty = (peerStats.askEmpty or 0) + 1
        D("Peer ask answer: nothing in the window")
        PeerSync()
        return false
    end
    table.sort(rows, function(a, b) return a.ls > b.ls end)
    local want = #rows
    if want > NSP_CONST.ASK_ROWS then want = NSP_CONST.ASK_ROWS end
    local queued, gearN, gearQ = 0, 0, 0
    for i = 1, want do
        local row = rows[i]
        local p = row.p
        local before = #peerQueue
        QueuePeerNew(db, {
            key = row.key, name = p.name, realm = p.realm,
            class = p.class, level = p.level, race = p.race, faction = p.faction,
            zone = p.zone, zoneId = p.zoneId,
            -- Координаты НЕ отправляем: в базе у /who-строк это точка
            -- НАБЛЮДАТЕЛЯ (провенанс точки в SV не сохраняется), а выдать её за
            -- позицию игрока — значит поставить чужого человека на свою точку.
            observedAt = row.ls,
            answerNonce = req.nonce,
        })
        if #peerQueue > before then
            queued = queued + 1
            local snap = p.gear
            if gearN < NSP_CONST.ASK_GEAR and type(snap) == "table"
                and type(snap.ids) == "string" and snap.ids ~= "" and not snap.from
                and not db.peerGearOff then
                local gBefore = type(peerStats.gearQueue) == "table"
                    and #peerStats.gearQueue or 0
                -- Ключ дедупа записи о встрече считаем так же, как QueuePeerNew:
                -- снапшот ждёт его отправки, иначе у получателя нет строки и
                -- снапшот уйдёт в orphan.
                PeerQueueGear(row.key, snap, {
                    force = true,
                    afterKey = db.game .. "|" .. row.key .. "|a" .. tostring(req.nonce),
                    answerNonce = req.nonce,
                })
                local gAfter = type(peerStats.gearQueue) == "table"
                    and #peerStats.gearQueue or 0
                if gAfter > gBefore then
                    gearN = gearN + 1
                    gearQ = gearQ + (gAfter - gBefore)
                end
            end
        end
    end
    local skipped = want - queued
    peerStats.askQueued = (peerStats.askQueued or 0) + queued
    peerStats.askGearQueued = (peerStats.askGearQueued or 0) + gearN
    peerStats.askSkipped = (peerStats.askSkipped or 0) + skipped
    if queued > 0 then peerStats.askLastAnswer = nowT end
    D(("Peer ask answer: %d of %d rows queued (%d left out of the window), gear %d/%d, from %s")
        :format(queued, want, #rows - want, gearN, gearQ, PeerEsc(req.from or "?", 30)))
    PeerSync()
    return queued > 0
end

-- ReceivePeerAsk(fields, sender) — пришёл запрос Q1. Отвечаем НЕ сразу:
-- случайная задержка разносит ответы нескольких пиров по времени, иначе все
-- ответят одним залпом в канал с лимитом ~10 сообщений в минуту.
function ReceivePeerAsk(fields, sender)
    local db = GetDB()
    local function Ignore(reason)
        peerStats.askIgnored = (peerStats.askIgnored or 0) + 1
        local tag = "ask:" .. reason
        if peerStats.rejectLogged and not peerStats.rejectLogged[tag] then
            peerStats.rejectLogged[tag] = true
            D(("Peer ask ignored: %s (from %s)"):format(reason, PeerEsc(sender or "?", 40)))
        end
        PeerSync()
    end
    peerStats.askReqIn = (peerStats.askReqIn or 0) + 1
    if not db.peerEnabled then return Ignore("sharing disabled") end
    -- Раскладка: Q1;минуты;nonce[;имя]. Ни игры, ни мира здесь нет — канал сам
    -- определяет слышимость, а мир едет в записях ответа. Поле адресата
    -- необязательное: 3 поля = запрос всем, 4 = адресный «ответь мне».
    if #fields ~= 3 and #fields ~= 4 then return Ignore("field count") end
    local minutes = tonumber(tostring(fields[2] or ""), 36)
    if not minutes or minutes <= 0 then return Ignore("bad window") end
    if minutes < NSP_CONST.ASK_MIN then minutes = NSP_CONST.ASK_MIN end
    if minutes > NSP_CONST.ASK_MAX then minutes = NSP_CONST.ASK_MAX end
    if type(fields[3]) ~= "string" or fields[3] == "" or not PeerField(fields[3], 8) then
        return Ignore("bad nonce")
    end
    -- Адресат: если запрос назвал конкретного игрока, отвечает ТОЛЬКО он.
    -- Это и есть смысл имени в команде — обходить пиров по одному, не устраивая
    -- залп из всех клиентов канала в минуту, которая держит ~10 сообщений.
    local target = fields[4]
    if target == "" or target == "-" then target = nil end
    if target then
        if not PeerField(target, 60) then return Ignore("bad target") end
        if not PeerIsMe(target) then
            peerStats.askNotMe = (peerStats.askNotMe or 0) + 1
            return
        end
    end
    local nowT = time()
    -- Один ответ на отправителя за NSP_CONST.ASK_SENDER_GAP: иначе один игрок
    -- может запрашивать базу в цикле, и канал будет занят только им.
    peerStats.askFrom = peerStats.askFrom or {}
    local last = tonumber(peerStats.askFrom[sender]) or 0
    if last > 0 and nowT - last < NSP_CONST.ASK_SENDER_GAP then
        return Ignore("request from this sender too soon")
    end
    if type(peerStats.askPending) == "table" then
        -- Отвечаем только на последний запрос: два ответа подряд канал всё
        -- равно не примет, а склеить их — значит нарушить nonce.
        peerStats.askSkipped = (peerStats.askSkipped or 0) + 1
        return
    end
    peerStats.askFrom[sender] = nowT
    local jitter = 0
    if NSP_CONST.ASK_JITTER > 0 then jitter = math.random(0, NSP_CONST.ASK_JITTER) end
    peerStats.askPending = {nonce = fields[3], minutes = minutes, due = nowT + jitter,
        sender = sender, from = PeerEsc(sender or "?", 40), target = target}
    D(("Peer ask received: %dm%s, answering in %ds (from %s)")
        :format(minutes, target and (" for " .. PeerEsc(target, 30)) or "", jitter,
            PeerEsc(sender or "?", 40)))
    PeerSync()
end

-- ReceivePeerHello(fields, sender) — служебный пакет H;<версия> (21.12.2026).
-- Клиенты 1.7.9+ шлют свою версию аддона в постоянный канал nspyexch при
-- входе: видно, кто онлайн и на какой версии. Храним только счётчики по
-- версиям (без имён) + последнюю пару «кто=версия».
function ReceivePeerHello(fields, sender)
    -- PeerField — ПРОВЕРКА (true/false), а не нормализованное значение.
    -- Раньше результат присваивался как строка, и первый же чужой hello
    -- ронял обработчик на конкатенации: «attempt to concatenate local
    -- 'svcOn' (a boolean value)» (живой SV 02.01.2027: errCount.peerAddon=12,
    -- в peerVersions один ключ [true]=12). Значение берём из поля, а
    -- PeerField спрашиваем только «годится ли».
    local ver = fields[2] or ""
    if not PeerField(ver, 20) then return end
    peerStats.helloIn = (peerStats.helloIn or 0) + 1
    local okDb, db = pcall(GetDB)
    if not okDb or type(db) ~= "table" then return end
    db.debug = db.debug or {}
    if type(db.debug.peerVersions) ~= "table" then db.debug.peerVersions = {} end
    db.debug.peerVersions[ver] = (db.debug.peerVersions[ver] or 0) + 1
    -- H;<версия>;<слот отправки>;<занятые слоты> — раскладка отправителя
    local sendIdx = tonumber(fields[3]) or 0
    -- «Занятые слоты» — список через запятую (1,2,3), а PeerField запятую
    -- запрещает (он для полей, которые сами едут через разделители), поэтому
    -- проверка здесь своя — по алфавиту и длине.
    local joined = tostring(fields[4] or "-")
    if #joined > 16 or joined:find("[^%d,%-]") then joined = "-" end
    local svcOn = tostring(fields[5] or "0")
    if not svcOn:find("^[01]$") then svcOn = "0" end
    db.debug.helloLast = PeerEsc(sender or "?", 40) .. "=" .. ver
        .. " send=" .. tostring(sendIdx) .. " joined=" .. joined .. " svc=" .. svcOn
    PeerSync()
end

local function ReceivePeerMessage(message, sender, fromBatch, fromAnswer)
    -- fromBatch: строку вызвал разбор пачки N5. Счётчики сообщений и лимит
    -- частоты считаются ОДИН раз на сообщение, а не на каждую запись внутри
    -- него — иначе пачка из 5 человек съедала бы 5/120 минутного лимита.
    if not fromBatch then
        peerStats.seen = peerStats.seen + 1
    end
    -- Reject(reason) — the reason is logged once per session (first occurrence)
    -- so a misconfigured realm or a foreign client version is visible in chat
    -- instead of the traffic silently vanishing.
    local function Reject(reason)
        peerStats.rejected = peerStats.rejected + 1
        if not peerStats.rejectLogged[reason] then
            peerStats.rejectLogged[reason] = true
            D(("Peer rejected: %s (from %s)"):format(reason, PeerEsc(sender or "?", 40)))
        end
        PeerSync()
    end
    local db = GetDB()
    if not db.peerEnabled then return Reject("sharing disabled") end
    if type(message) ~= "string" or (canaccessvalue and not canaccessvalue(message)) then
        return Reject("unreadable message")
    end
    if #message > 255 or type(sender) ~= "string"
        or (canaccessvalue and not canaccessvalue(sender))
        or not PeerField(sender, 120) then return Reject("bad sender/length") end
    -- Our OWN packet comes back through the channel as a normal chat message, and
    -- counting it as a received record made `received`/`merged` lie: the live save
    -- showed merged=1 right after our first send, with the "peer" being the player
    -- we had just reported ourselves. Self-echoes are recognised by the speaker's
    -- name (that is us) and never touch the stats or the database.
    do
        local me, surname = UnitName("player")
        if me and me ~= "" and (sender == me
            or (surname and surname ~= "" and sender == me .. " " .. surname)
            or sender == me .. "-" .. PlayerRealm()) then
            peerStats.selfEcho = peerStats.selfEcho + 1
            if not peerStats.rejectLogged.selfEcho then
                peerStats.rejectLogged.selfEcho = true
                D(("Peer: own packet echoed back, ignored (sender=%s)"):format(PeerEsc(sender, 40)))
            end
            return
        end
    end
    peerStats.lastSender = sender
    -- Per-sender tally: tells the owner which addon users actually feed the
    -- channel, and is the first thing to look at when a bad batch arrives.
    -- `peerSeen` — время последнего пакета от отправителя (02.12.2026).
    -- Счётчик `peerSenders` копится за ВСЮ историю файла и не различает «он в
    -- канале» и «он был в канале три дня назад»; /nspy askall спрашивал по нему
    -- и тратил 45-секундный шаг на давно вышедших. Timestamp ставится здесь же,
    -- до лимитов частоты: нас интересует сам факт «его слышно», а не то, что
    -- пакет прошёл разбор.
    do
        local okDb, db = pcall(GetDB)
        if okDb and type(db) == "table" and type(db.debug) == "table" then
            db.debug.peerSenders = db.debug.peerSenders or {}
            local key = PeerEsc(sender, 40)
            db.debug.peerSenders[key] = (db.debug.peerSenders[key] or 0) + 1
            db.debug.peerSeen = db.debug.peerSeen or {}
            db.debug.peerSeen[key] = time()
        end
    end
    if peerChatVisible and DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        -- The beta has no ChatFrame_AddChannel: mirror only received peer events.
        -- Escape pipes so untrusted chat text cannot inject texture/link markup.
        pcall(DEFAULT_CHAT_FRAME.AddMessage, DEFAULT_CHAT_FRAME,
            "[" .. PeerChannelName() .. "] " .. sender:gsub("|", "?") .. ": " .. message:gsub("|", "?"))
    end
    local nowT = time()
    -- ── Два лимита вместо одного (29.11.2026) ────────────────────────────────
    -- Ответ на /nspy ask (пакет A1) встаёт залпом до 120 сообщений. Пока лимит
    -- был ОДИН на 120 в минуту, этот залп делил его с живым обменом в столице
    -- (30–50/мин), и живые пакеты отбивались «rate limit» — приём терял данные
    -- молча, а виноватым выглядел канал. Разделяем: у ответов свой счётчик.
    -- Тип определяем по ПРЕФИКСУ, до разбора полей: разбор ниже стоит денег, а
    -- лимит должен отбивать раньше него.
    local isAnswer = (message:sub(1, 3) == "A1;")
    if nowT - peerStats.inStart >= 60 then
        peerStats.inStart, peerStats.inCount = nowT, 0
    end
    if nowT - (tonumber(peerStats.inAnsStart) or 0) >= 60 then
        peerStats.inAnsStart, peerStats.inAnsCount = nowT, 0
    end
    if nowT - (tonumber(peerStats.inOrdStart) or 0) >= 60 then
        peerStats.inOrdStart, peerStats.inOrdCount = nowT, 0
    end
    peerStats.inCount = peerStats.inCount + 1
    if isAnswer then
        peerStats.inAnsCount = (tonumber(peerStats.inAnsCount) or 0) + 1
        if peerStats.inAnsCount > NSP_CONST.PEER_IN_ANSWER_MAX then
            return Reject("rate limit")
        end
    else
        peerStats.inOrdCount = (tonumber(peerStats.inOrdCount) or 0) + 1
        if peerStats.inOrdCount > NSP_CONST.PEER_IN_MAX then
            return Reject("rate limit")
        end
    end
    -- Общий предохранитель: без него флуд просто делится на два счётчика.
    -- Складываем РАЗНЫЕ корзины (рядовые + ответы), а не «всё» и «ответы»:
    -- иначе ответ считался бы дважды и занижал бы настоящий потолок.
    -- Наше собственное эхо сюда НЕ доходит — оно отфильтровано выше.
    if (tonumber(peerStats.inOrdCount) or 0) + (tonumber(peerStats.inAnsCount) or 0)
        > NSP_CONST.PEER_IN_TOTAL_MAX then
        return Reject("rate limit")
    end
    local fields = {}
    for part in (message .. ";"):gmatch("(.-);") do fields[#fields + 1] = part end
    -- Состав канала по протоколам (22.11.2026). Без него не видно, шлют ли пиры
    -- G7 вообще: seen считает все сообщения подряд, а «пришло 69, из них G7 ноль»
    -- и «пришло 69, все G7 и все отбиты» требуют разных действий.
    do
        local kind = tostring(fields[1] or "?"):sub(1, 6)
        local kinds = peerStats.kinds
        if type(kinds) ~= "table" then kinds = {}; peerStats.kinds = kinds end
        kinds[kind] = (kinds[kind] or 0) + 1
    end

    -- Hello службы (21.12.2026): H;<версия> — кто онлайн и на какой версии
    -- аддона (шлётся в служебный канал при входе). Проверяем ДО валидации
    -- числа полей встреч: у H их 2.
    if fields[1] == "H" then
        return ReceivePeerHello(fields, sender)
    end

    -- Снапшот экипировки/билда — отдельный тип пакета G7 (20.11.2026). Разбор
    -- вынесен в свою функцию, но живёт в этом же чанке, поэтому видит все
    -- локальные константы. Проверяется ДО валидации протокола: у G7 не 13
    -- полей, и старый чек «field count» отверг бы его как мусор.
    if fields[1] == "G7" then
        return ReceivePeerGear(fields, sender)
    end

    -- Запрос базы (Q1, 24.11.2026): управляющий пакет со своим форматом
    -- (5 полей), поэтому проверяется ДО валидации числа полей у встреч.
    if fields[1] == "Q1" then
        return ReceivePeerAsk(fields, sender)
    end

    -- Ответ на запрос (A1, 24.11.2026) — тоже до проверки числа полей: снаружи
    -- у него 3 поля, а записи внутри. Чужой ответ отбрасывается по nonce.
    if fields[1] == "A1" then
        return ReceivePeerAnswer(message, sender)
    end

    -- Признак пачки — разделитель PEER_BATCH_SEP (запятая). Он ЗАПРЕЩЁН в
    -- имени, зоне, мире и хвостовом тексте (PeerField), поэтому в одиночном
    -- пакете его быть не может. Без этой проверки одиночный N5 неотличим от
    -- пачки (у обоих 13 полей), и строка уходила в batch-ветку заново —
    -- рекурсия до лимита частоты.
    --
    -- Раньше признаком был '|', но с ним сервер отклонял сообщение целиком
    -- («Invalid escape code in chat message»), поэтому разделитель заменён.
    if (fields[1] == "N7" or fields[1] == "N6" or fields[1] == "N5")
        and type(message) == "string" and message:find(PEER_BATCH_SEP, 1, true) then
        local proto = fields[1]
        if not fields[2] or not fields[3] then return Reject("batch header") end
        local prefix = proto .. ";" .. fields[2] .. ";" .. fields[3] .. ";"
        if message:sub(1, #prefix) ~= prefix then return Reject("batch header") end
        local rest = message:sub(#prefix + 1)
        local n = 0
        for part in (rest .. PEER_BATCH_SEP):gmatch("(.-)" .. PEER_BATCH_SEP) do
            if part ~= "" then
                n = n + 1
                if n > PEER_BATCH_MAX then break end
                -- Запись внутри пачки НЕ содержит протокола и мира: они в
                -- заголовке. Всегда собираем полный пакет заново.
                -- ⚠️ fromAnswer ОБЯЗАТЕЛЕН в рекурсии (02.12.2026): ответ на
                -- /nspy ask приезжает именно пачкой (`A1;nonce;N7;g;r;rec1,rec2`),
                -- и без четвёртого аргумента признак «это ответ» терялся на первой
                -- же записи. Живой SV: 480 строк ответа, бит askNew (4) — ни у
                -- одной, вкладка «обмен новые» пуста. Одиночный ответ
                -- (одна запись без запятой) в эту ветку не попадает, поэтому
                -- тест на одну запись баг не ловил.
                ReceivePeerMessage(
                    proto .. ";" .. fields[2] .. ";" .. fields[3] .. ";" .. part,
                    sender, true, fromAnswer)
            end
        end
        if n == 0 then return Reject("empty batch") end
        peerStats.batchIn = (peerStats.batchIn or 0) + n
        if PeerSync then PeerSync() end
        return
    end

    -- N2 = 8 fields (no place), N3 = 12 (zone id, zone name, x, y),
    -- N4 = 13 (N3 + unix observation time),
    -- N5 = 13 (N4 с текстовыми классом/расой/фракцией),
    -- N6 = 13 или 14 (класс/раса/фракция и игра — кодами; имя зоны рядом с id;
    --      14-е поле — хвост с текстовыми значениями для слотов 'z').
    -- N7 = 13 или 14 — как N6, но мир кодом, время base36-минутами и имя зоны
    --      только при неизвестном zoneId (20.11.2026).
    -- Приём держит ВСЕ версии: старый клиент в канале не должен замолчать.
    if #fields ~= 8 and #fields ~= 12 and #fields ~= 13 and #fields ~= 14 then
        return Reject("field count")
    end
    local proto = fields[1]
    if proto ~= "N2" and proto ~= "N3" and proto ~= "N4"
        and proto ~= "N5" and proto ~= "N6" and proto ~= "N7" then
        return Reject("unknown protocol " .. PeerEsc(proto, 8))
    end
    -- «Компактная» раскладка: код класса/расы/фракции и хвост 'z'-значений.
    -- Одна переменная вместо сверки с каждой версией в трёх местах ниже — N7
    -- отличается от N6 только содержимым полей, а не структурой.
    local compact = (proto == "N6" or proto == "N7")
    -- Игру принимаем В ОБОИХ видах: кодом (N6) и именем (N2…N5). Признак кода —
    -- длина 1. Если такой код неизвестен, значение остаётся как есть, чтобы
    -- новая игра не потерялась до добавления в таблицу.
    local wireGame = fields[2]
    if #tostring(wireGame) == 1 then
        wireGame = PeerDecode("game", wireGame) or wireGame
    end
    if wireGame ~= db.game then
        return Reject(("game mismatch got=%s want=%s")
            :format(PeerEsc(tostring(wireGame), 12), PeerEsc(db.game, 12)))
    end
    -- Мир тоже может прийти кодом (N7): 1 байт вместо 22. PeerRealmName
    -- распознаёт код по длине и алфавиту и возвращает имя как есть, если это не
    -- код, — поэтому старый отправитель с полным именем понимается тем же
    -- вызовом. Сравнение с PlayerRealm() идёт уже по имени, иначе свой же
    -- пакет выглядел бы «чужим миром».
    local wireRealm = PeerRealmName(fields[3]) or fields[3]
    if wireRealm ~= PlayerRealm() then
        -- The channel is shared across the whole cluster (observed
        -- 09.11.2026: our CAMWOW EU5 Realm 1 PvE next to CAMWOW EU4 Realm 6
        -- PvP), so a foreign realm is expected data, not noise. It is accepted
        -- only while db.peerAllRealms is on (settings). The key already carries
        -- the realm, so two realms never overwrite each other; peerForeign lets
        -- the export separate "our realm via peer" from "another realm via peer".
        -- Only an explicit false disables it: a SavedVariables file from an
        -- older build has no key at all, and that must mean "on" (default).
        if db.peerAllRealms == false then return Reject("foreign realm disabled") end
        peerStats.foreign = peerStats.foreign + 1
    end
    local realm, name, class = wireRealm, fields[4], fields[5]
    local race, faction
    local tail = {}          -- хвост записи N6: 'z'-значения + имя зоны последним
    local tailZone           -- имя зоны из хвоста (расширение к zoneId)
    if compact then
        -- класс/раса/фракция — односимвольные коды; 'z' означает «не из
        -- таблицы», тогда значения идут текстом в хвосте (13-е поле).
        if not PeerField(name, 60) or not PeerField(realm, 100)
            or type(class) ~= "string" or #class ~= 1 then return Reject("bad name/class") end
        -- Хвост: zoneId;x;y;time;хвост — 13-е поле.
        if fields[13] and fields[13] ~= "" then
            for part in (fields[13] .. PEER_TAIL_SEP):gmatch("(.-)" .. PEER_TAIL_SEP) do
                tail[#tail + 1] = part
            end
        end
        local idx = 0
        local function takeText(code)
            if code ~= PEER_CODE_UNKNOWN then return nil end
            idx = idx + 1
            return tail[idx]
        end
        local clsText = takeText(class)
        local raceCode, facCode = fields[7], fields[8]
        if type(raceCode) ~= "string" or #raceCode ~= 1
            or type(facCode) ~= "string" or #facCode ~= 1 then return Reject("bad race/faction code") end
        local raceText = takeText(raceCode)
        local facText = takeText(facCode)
        class = PeerDecode("class", class, clsText) or ""
        race = PeerDecode("race", raceCode, raceText) or "?"
        faction = PeerDecode("faction", facCode, facText) or "?"
        if class == "" then return Reject("unknown class code") end
        -- Имя зоны — РАСШИРЕНИЕ: лежит последним в хвосте, ПОСЛЕ всех
        -- 'z'-значений. Сколько их — знаем по кодам, остальное зона.
        if #tail > idx then
            local z = tail[idx + 1]
            if z ~= "" and PeerField(z, 60) then tailZone = z end
        end
    end
    if not compact then
        if not PeerField(name, 60) or not PeerField(realm, 100)
            or not class:match("^[A-Z]+$") or #class > 32 then return Reject("bad name/class") end
        race = fields[7]
        faction = fields[8]
    end
    local level = tonumber(fields[6])
    if not level or level < 1 or level > 80 or level % 1 ~= 0 then return Reject("bad level") end
    -- Раса и фракция БОЛЬШЕ НЕ РОНЯЮТ ПАКЕТ (15.11.2026). Раньше строка
    -- "bad race" отбрасывала всю встречу целиком: живой лог терял игроков из-за
    -- одного второстепенного поля, причём под отказ попадали НАСТОЯЩИЕ значения
    -- (локализованное «Night Elf» не проходит ASCII-гейт из-за пробела, кастомные
    -- расы кириллицей — тоже). Имя, реалм, класс и уровень остаются критичными,
    -- раса с фракцией — украшение: ставим "?" и принимаем запись.
    if type(race) ~= "string" then race = "?" end
    local raceIsZone
    do
        local rawRace = race
        race, raceIsZone = NspNormalizeRace(db, race)
        if race == "?" and rawRace ~= "?" then
            peerStats.raceFixed = (peerStats.raceFixed or 0) + 1
            if not peerStats.rejectLogged.raceFixed then
                peerStats.rejectLogged.raceFixed = true
                D(("Peer race not recognised, kept as unknown: %s (from %s)")
                    :format(PeerEsc(rawRace, 30), PeerEsc(sender or "?", 40)))
            end
        end
        -- Текст, оказавшийся именем зоны, — это сдвиг разбора у старого
        -- отправителя. Не теряем его: если другого источника зоны нет, он и есть
        -- зона (так 384 записи в живом SV получили зону в поле расы).
        if raceIsZone and (not zoneName) and (not zoneId or zoneId == 0) then
            zoneName = rawRace
        end
    end
    if faction ~= "?" and faction ~= "Alliance" and faction ~= "Horde" then
        peerStats.factionFixed = (peerStats.factionFixed or 0) + 1
        faction = "?"
    end

    -- Place. zoneId — ОСНОВНОЙ ключ зоны во всех версиях, имя — расширение.
    --   N2: нет места вообще
    --   N3/N4/N5: zoneId;зона;x;y[;время] — имя полем
    --   N6:       zoneId;x;y;время[;хвост] — имя только в хвосте (расширение)
    --   N7:       как N6, но время — base36-минуты (PeerTimeValue понимает и
    --             старый unix-тайм, поэтому строка одна на оба протокола)
    local zoneId, zoneName, px, py, observedAt
    if compact then
        zoneId = tonumber(fields[9])
        if not zoneId or zoneId < 0 or zoneId % 1 ~= 0 or zoneId > 100000 then
            return Reject("bad zone id")
        end
        if fields[10] ~= "-" and fields[11] ~= "-" then
            px, py = tonumber(fields[10]), tonumber(fields[11])
            if not px or not py or px < 0 or px > 1 or py < 0 or py > 1 then
                return Reject("bad coords")
            end
        else
            px, py = nil, nil
        end
        observedAt = PeerTimeValue(fields[12])
        if not observedAt or observedAt <= 0 then return Reject("bad time") end
        if observedAt > time() + PEER_CLOCK_SKEW then return Reject("time in future") end
        -- Имя: сначала свой клиент по id (тогда оно на языке получателя), и
        -- только если id не резолвится — присланное расширение.
        zoneName = (zoneId > 0) and ZoneNameById(zoneId) or nil
        if not zoneName then zoneName = tailZone end
        if zoneName and not PeerField(zoneName, 60) then zoneName = nil end
    elseif proto ~= "N2" then
        zoneId = tonumber(fields[9])
        if not zoneId or zoneId < 0 or zoneId % 1 ~= 0 or zoneId > 100000 then
            return Reject("bad zone id")
        end
        zoneName = fields[10]
        if zoneName ~= "?" and not PeerField(zoneName, 60) then return Reject("bad zone") end
        if fields[11] ~= "-" and fields[12] ~= "-" then
            px, py = tonumber(fields[11]), tonumber(fields[12])
            if not px or not py or px < 0 or px > 1 or py < 0 or py > 1 then
                return Reject("bad coords")
            end
        else
            px, py = nil, nil
        end
        if proto == "N4" then
            observedAt = PeerTimeValue(fields[13])
            -- Время наблюдения: отрицательное или абсурдно далёкое будущее —
            -- отказ. Часы у отправителя могут врать, но не на годы; иначе
            -- один пакет «из 2030 года» навсегда перебивал бы все обновления.
            if not observedAt or observedAt <= 0 then return Reject("bad time") end
            if observedAt > time() + PEER_CLOCK_SKEW then return Reject("time in future") end
        end
        -- Локализация: если id известен получателю, его имя главнее текста.
        if zoneId > 0 then
            local localName = ZoneNameById(zoneId)
            if localName then zoneName = localName end
        end
    end
    peerStats.valid = peerStats.valid + 1
    local foreign = realm ~= PlayerRealm()
    -- observe = false: a packet is somebody else's report, not our own meeting.
    -- Without it the row claimed "seen right now" (lastSeen = receive time,
    -- count +1) and the site received a sighting we never had — the row is
    -- honest only as a peer observation, and peerAt below is what carries its
    -- time. A NEW row therefore keeps lastSeen = 0 / count = 0 (the site accepts
    -- such rows by peerAt, never as a local sighting), and a known row keeps its
    -- own lastSeen/count untouched; the place/profile gaps are still filled by
    -- the source == "peer" branch of UpsertPlayer.
    local isNew = UpsertPlayer(db, {key = name .. "-" .. realm, name = name, realm = realm,
        class = class, level = level, race = race ~= "?" and race or nil,
        observe = false,
        -- Время наблюдения из пакета N4: без него нельзя решить, обновлять ли
        -- уже известные поля. У N2/N3 времени нет — тогда nil и работает
        -- старое правило «peer только заполняет пустое».
        peerObservedAt = observedAt,
        -- Ответ на НАШ /nspy ask (29.11.2026). Отдельный признак нужен потому,
        -- что peerNew ставится только новой для нас записи: если игрок уже был в
        -- базе (видели сами, /who, чат), ответ её обновлял, но во вкладку
        -- «обмен» она не попадала — ровно жалоба владельца «ask не показывает
        -- полученное в обмене». Признак живёт третьим битом маски peerFlags,
        -- поэтому схема остаётся 16-слотовой.
        askNew = fromAnswer and true or nil,
        -- Запись от САМОГО персонажа (30.11.2026). Аддон теперь публикует и себя,
        -- поэтому в канал приходит запись, где автор говорит про себя. Признак
        -- ставим, когда отправитель пакета и записанный персонаж — одно лицо.
        -- Практический смысл: мир в такой записи АВТОРИТЕТЕН. У остальных
        -- realm — мир наблюдения, и один персонаж лежит в базе под несколькими
        -- мирами (у нашего — 7); здесь мир назвал сам игрок.
        peerSelf = (sender == name) and true or nil,
        -- the packet has only the file key; translate it once at intake so the
        -- stored record matches what a local observation would have written
        classLoc = ClassLocFromFile(class),
        faction = faction ~= "?" and faction or nil, source = "peer", silent = true,
        peerRealm = realm, peerForeign = foreign,
        -- provenance: the character whose addon sent the packet
        peerFrom = sender,
        zone = (zoneName and zoneName ~= "?") and zoneName or nil,
        zoneId = (zoneId and zoneId > 0) and zoneId or nil,
        x = px, y = py})
    if isNew then
        peerStats.received = peerStats.received + 1
    else
        -- A valid record that only refreshed a known player is the real proof
        -- the channel is alive: source="peer" never appears for those rows.
        peerStats.merged = peerStats.merged + 1
    end
    -- Ответ на НАШ запрос приходит под тегом A1 и обрабатывается в
    -- ReceivePeerAnswer — здесь счётчика по времени больше нет: с обёрткой
    -- принадлежность ответа определяется точно, по nonce.
    D(("Peer in: %s %s %d (%s) %s%s"):format(
        PeerEsc(name), PeerEsc(class, 20), level, PeerEsc(faction, 10),
        isNew and "new" or "merged",
        foreign and (" [realm=" .. PeerEsc(realm, 40) .. "]") or ""))
    PeerSync()
end

-- ── Ответ на запрос: пакет A1 (24.11.2026) ─────────────────────────────────
--   A1;<nonce>;<внутренний пакет как есть>   →  A1;k3f;N7;f;realm;rec1,rec2
--
-- Зачем отдельный тег, а не обычный N7/G7 (требование владельца): ответ
-- адресован ОДНОМУ запросившему, а N7 записывают ВСЕ клиенты канала — чужие
-- базы наполнялись бы данными, которых никто не просил. С тегом A1:
--   • клиент без поддержки отвечает «unknown protocol A1» и выбрасывает пакет;
--   • клиент с поддержкой применяет его ТОЛЬКО при совпадении nonce со своим
--     открытым запросом, иначе считает в askStray и выбрасывает.
-- Внутри — готовый обычный пакет, поэтому разбор переиспользуется целиком:
-- валидация, нормализация расы, правила провенанса и orphan-логика G7 уже
-- написаны и не дублируются.
function ReceivePeerAnswer(message, sender)
    local db = GetDB()
    local function Ignore(reason)
        peerStats.askStray = (peerStats.askStray or 0) + 1
        local tag = "answer:" .. reason
        if peerStats.rejectLogged and not peerStats.rejectLogged[tag] then
            peerStats.rejectLogged[tag] = true
            D(("Peer answer ignored: %s (from %s)"):format(reason, PeerEsc(sender or "?", 40)))
        end
        PeerSync()
    end
    if type(db) ~= "table" or not db.peerEnabled then return Ignore("sharing disabled") end
    -- Обёртка разбирается до общей проверки полей: у A1 снаружи три поля.
    local nonce, inner = message:match("^A1;([^;]*);(.+)$")
    if not nonce or not inner then return Ignore("bad wrapper") end
    if not PeerField(nonce, 8) then return Ignore("bad nonce") end
    -- ЧУЖОЙ ответ (или ответ на давно закрытый запрос) — выбрасываем. Это и
    -- есть смысл отдельного тега: третий клиент канала не должен записывать
    -- адресный ответ в свою базу.
    -- Открытых запросов может быть несколько (обход пиров по очереди), поэтому
    -- ищем nonce в таблице, а не сверяем с единственным «текущим».
    local nowT = time()
    local open = peerStats.askOpen
    if type(open) ~= "table" then open = {}; peerStats.askOpen = open end
    local req = open[nonce]
    if type(req) ~= "table" then
        -- /reload (и перезапуск клиента) стирает peerStats: таблица открытых
        -- запросов живёт только в памяти. Живой случай 29.11.2026 — запрос
        -- ушёл, игрок перезагрузил клиент за свежей версией аддона, и дальше
        -- КАЖДЫЙ ответ отбивался как «no open requests»: пир сливает ответ
        -- минутами (300 строк по 5 в пачке), поэтому после перезагрузки
        -- терялся почти целиком. nonce не секрет (он наш собственный), срок
        -- жизни тот же ASK_OPEN_TTL, поэтому держим его в SavedVariables.
        local saved = type(db.peerAskOpen) == "table" and db.peerAskOpen[nonce] or nil
        if type(saved) == "table" and nowT <= (tonumber(saved.expires) or 0) then
            req = {target = saved.target, minutes = saved.minutes,
                at = saved.at, expires = saved.expires, rows = saved.rows,
                restored = true}
            open[nonce] = req
        end
    end
    if type(req) ~= "table" then return Ignore("answer for another request") end
    if nowT > (tonumber(req.expires) or 0) then
        open[nonce] = nil
        if type(db.peerAskOpen) == "table" then db.peerAskOpen[nonce] = nil end
        return Ignore("answer window closed")
    end
    -- Отвечал тот, кого просили? Для вещания адресата нет. Несовпадение НЕ
    -- повод выбросить данные (ответ всё равно адресован нам по nonce), но
    -- считается: по этому счётчику видно, что кто-то ответил на чужой запрос.
    if req.target and sender and sender:lower() ~= req.target:lower() then
        peerStats.askWrongSender = (peerStats.askWrongSender or 0) + 1
    end
    req.answered = nowT
    peerStats.askLastFrom = PeerEsc(sender or "?", 40)
    -- Вложенность запрещена: A1 внутри A1 — это либо порча, либо попытка
    -- обойти проверку nonce. Внутри допустимы только «обычные» пакеты.
    if inner:sub(1, 2) == "A1" then return Ignore("nested answer") end
    if not (inner:match("^N%d;") or inner:match("^G%d;")) then
        return Ignore("bad inner packet")
    end
    peerStats.askIn = (peerStats.askIn or 0) + 1
    PeerSync()
    -- Обратная связь игроку (29.11.2026). Живой случай: запрос ушёл, 12 ответов
    -- пришли, 19 записей легли в базу — а в чат не вышло ни строки, потому что
    -- всё про приход печатается через D(), а D при выключенном debugMode писал
    -- только в кольцо SV. Игрок читает «команда не работает» там, где ответ уже
    -- получен, поэтому приход печатается через P(), как и отправка.
    --
    -- Считаем ДЕЛЬТУ счётчиков приёма: ReceivePeerMessage синхронный, поэтому
    -- разница до/после — это ровно строки из этого пакета. Отчёт один на пира,
    -- а не на пакет: ответ приходит пачками по 5 записей, и 12 пакетов дали бы
    -- 12 одинаковых строк.
    local beforeNew, beforeMerged = peerStats.received or 0, peerStats.merged or 0
    -- fromBatch = true: сообщение уже посчитано снаружи, второй раз seen не
    -- увеличиваем (как и у записей внутри пачки). fromAnswer = true: это ответ
    -- на НАШ запрос — по нему записи помечаются признаком askNew и попадают во
    -- вкладку «обмен», даже если игрок нам уже был известен.
    local resRecv = ReceivePeerMessage(inner, sender, true, true)
    local dNew = (peerStats.received or 0) - beforeNew
    local dMerged = (peerStats.merged or 0) - beforeMerged
    local rows = dNew + dMerged
    local answers = req.answers
    if type(answers) ~= "table" then answers = {}; req.answers = answers end
    local who = tostring(sender or "?")
    local st = answers[who]
    if type(st) ~= "table" then
        st = {rows = 0, new = 0, merged = 0, packets = 0, gear = 0}
        answers[who] = st
    end
    st.packets = st.packets + 1
    if rows > 0 then
        st.rows = st.rows + rows
        st.new = st.new + dNew
        st.merged = st.merged + dMerged
        st.at = time()
        -- Отчёт — один на пира И НА ИТОГ, а не на первую пачку (07.12.2026).
        -- Ответ идёт пачками по PEER_BATCH_MAX (5) записей, поэтому прежний
        -- «отчёт с первой пачки» показывал в чате «5 строк (5 новых)» для
        -- КАЖДОГО пира, хотя от него приходили десятки. Ждём, пока пачки этого
        -- пира стихнут (3 с без новых), и печатаем сумму. Потолок ожидания —
        -- 20 проверок (~минута): при очень длинном ответе лучше промежуточный
        -- итог, чем тишина до конца.
        if not st.flushOn then
            st.flushOn = true
            local tries = 0
            local function Flush()
                if not st.at then return end
                tries = tries + 1
                if tries < 20 and (time() - st.at) < 3 then
                    C_Timer.After(3, Flush)
                    return
                end
                st.at = nil
                st.flushOn = false
                P(("peer ask: answer from %s - %d rows (%d new, %d updated)")
                    :format(PeerEsc(who, 40), tonumber(st.rows) or 0,
                        tonumber(st.new) or 0, tonumber(st.merged) or 0))
            end
            if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
                C_Timer.After(3, Flush)
            else
                st.at = nil
                st.flushOn = false
                P(("peer ask: answer from %s - %d rows (%d new, %d updated)")
                    :format(PeerEsc(who, 40), st.rows, st.new, st.merged))
            end
        end
    else
        -- Снапшот экипировки (G7) идёт под тем же тегом A1, но строк не несёт.
        -- Отдельный счётчик, чтобы такой пакет не «съел» единственный отчёт.
        st.gear = st.gear + 1
    end
    -- Итог строк по запросу: он же переживает /reload (см. восстановление nonce
    -- выше). Без этого после перезагрузки окно закрывалось бы с ложным «никто
    -- не ответил», хотя ответы уже лежат в базе.
    req.rows = (tonumber(req.rows) or 0) + rows
    if type(db.peerAskOpen) == "table" and type(db.peerAskOpen[nonce]) == "table" then
        db.peerAskOpen[nonce].rows = req.rows
    end
    return resRecv
end

-- ── Приём снапшота экипировки/билда (пакет G7, 20.11.2026) ─────────────────
-- Формат: G7;game;realm;name;time;flags;gear[;talents]
--   flags: 'g' — есть упакованный gear, 't' — есть import-строка талантов
--   gear  — base64 битового потока (см. PeerGearPack), таланты — текстом
--
-- Три правила, без которых этот приём портит данные:
--   1) СВЕЖЕСТЬ: пакет применяется только если он новее уже сохранённого
--      снапшота. Иначе чужой старый пакет затрёт наш собственный инспект,
--      сделанный минуту назад.
--   2) РЕЛЕЙ ЗАПРЕЩЁН: записанный снапшот помечается from = отправитель, и
--      PeerQueueGear такой снапшот обратно не отправляет.
--   3) ПОЛОВИНЧАТЫЙ РАЗБОР ЗАПРЕЩЁН: битый gear → отказ целиком. У пакованного
--      потока нет ресинхронизации, «сколько успели» — это мусор в базе.
function ReceivePeerGear(fields, sender)
    local db = GetDB()
    -- Диагностика ТИХИХ отказов (22.11.2026). Раньше каждое условие ниже просто
    -- возвращало управление, поэтому живой SV показывал seen=79 при gearIn=0:
    -- «канал мёртв» без единой причины, и по такому набору нельзя было отличить
    -- чужой формат от нашей ошибки. Теперь причина считается, а первые три
    -- пакета кладутся в семпл — из него видно, ЧТО именно присылают пиры.
    local function Drop(reason)
        local gd = peerStats.gearDrop
        if type(gd) ~= "table" then gd = {}; peerStats.gearDrop = gd end
        gd[reason] = (gd[reason] or 0) + 1
        PeerSync()
    end
    do
        local smp = db.debug.gearSample
        if type(smp) ~= "table" then smp = {}; db.debug.gearSample = smp end
        if #smp < 3 then
            smp[#smp + 1] = ("fields=%d [1]=%s [2]=%s [3]=%s [4]=%s [5]=%s [6]=%s len7=%d len8=%d")
                :format(#fields, PeerEsc(fields[1], 6), PeerEsc(fields[2], 14),
                    PeerEsc(fields[3], 24), PeerEsc(fields[4], 40), PeerEsc(fields[5], 12),
                    PeerEsc(fields[6], 4),
                    fields[7] and #tostring(fields[7]) or -1,
                    fields[8] and #tostring(fields[8]) or -1)
        end
    end
    if not db.peerEnabled or db.peerGearOff then return end
    local game = fields[2]
    if type(game) ~= "string" or game == "" then return Drop("bad game field") end
    if #game == 1 then game = PeerDecode("game", game) or game end
    if game ~= db.game then return Drop("game " .. PeerEsc(tostring(game), 14)) end
    local realm = PeerRealmName(fields[3]) or fields[3]
    local name = fields[4]
    -- ПУСТОЙ МИР — известный баг опубликованной 1.6.0 (22.11.2026): у всех, кто на
    -- ней, GetRealmName() иногда возвращает "", и пакет уходит как "G7;f;;Имя;…".
    -- Отбивать такой пакет целиком значит терять ВСЕ снапшоты от старых клиентов:
    -- живой SV показывал kinds={G7=28} при gearDrop={"bad name/realm"=28} и
    -- gearIn=0. Принимаем, подставляя СВОЙ мир и помечая запись
    -- (peerRealmGuessed), чтобы подстановку было видно: канал общий на кластер,
    -- и чужой мир так определить нельзя — но потерять данные хуже, чем
    -- приписать запись нашему миру с явной пометкой.
    local guessedRealm = false
    if type(realm) ~= "string" or realm == "" then
        realm = PlayerRealm()
        guessedRealm = true
        peerStats.gearRealmGuessed = (peerStats.gearRealmGuessed or 0) + 1
    end
    if not PeerField(name, 60) or not PeerField(realm, 100) then return Drop("bad name/realm") end
    local ts = PeerTimeValue(fields[5])
    if not ts or ts <= 0 then return Drop("bad time") end
    if ts > time() + PEER_CLOCK_SKEW then return Drop("time future") end
    local flags = fields[6] or ""
    local wantGear = flags:find("g", 1, true) ~= nil
    local wantTalents = flags:find("t", 1, true) ~= nil
    local wantModel = flags:find("m", 1, true) ~= nil
    if not wantGear and not wantTalents and not wantModel then return Drop("no flags") end
    local idx = 7
    local ids, ilvl, slots
    if wantGear then
        local packed = fields[idx]
        idx = idx + 1
        ids, ilvl, slots = PeerGearUnpack(packed)
        if not ids then
            peerStats.gearBad = (peerStats.gearBad or 0) + 1
            D(("Peer gear rejected: corrupted payload from %s"):format(PeerEsc(sender or "?", 40)))
            PeerSync()
            return
        end
    end
    local imp
    if wantTalents then
        local t = fields[idx]
        -- Только алфавит import-строки и разумная длина: чужой текст в этом
        -- поле не должен ни попасть в SV, ни сломать сайт.
        if type(t) == "string" and #t > 0 and #t <= 64 and t:match("^[%w+/]+$") then imp = t end
        -- Сдвиг ОБЯЗАТЕЛЕН: раньше таланты были последним полем и индекс не
        -- двигался; с полем модели номер читался из строки билда (tonumber →
        -- nil) и модель молча терялась — поймано тестом.
        idx = idx + 1
    end
    -- Номер модели читается ПОСЛЕ талантов — в том же порядке, в каком отправитель
    -- кладёт поля. Старые пакеты флага 'm' не несут, и это поле просто не
    -- читается: совместимость в обе стороны.
    local mid
    if wantModel then
        local m = tonumber(fields[idx])
        if m and m >= 1 and m <= 16777215 then mid = m end
    end
    if not ids and not imp and not mid then return end
    local key = name .. "-" .. realm
    local entry = db.players and db.players[key]
    if type(entry) ~= "table" and guessedRealm then
        -- Мир подставлен нами, поэтому ключ мог не сойтись: игрок известен под
        -- ДРУГИМ миром кластера. Ищем по имени — ровно одна запись значит тот
        -- же игрок (имена в базе практически уникальны: неоднозначных 2.1%).
        -- Живой SV 22.11.2026: 68 из 68 пакетов уходили в orphan именно так.
        local found, cnt = nil, 0
        for k, p in pairs(db.players or {}) do
            if type(p) == "table" and p.name == name then
                cnt = cnt + 1
                found = k
                if cnt > 1 then break end
            end
        end
        if cnt == 1 then
            key, entry = found, db.players[found]
            peerStats.gearOrphanFixed = (peerStats.gearOrphanFixed or 0) + 1
        elseif cnt > 1 then
            -- Одно имя на нескольких мирах: приписать наугад нельзя.
            peerStats.gearAmbiguous = (peerStats.gearAmbiguous or 0) + 1
        end
    end
    -- Снапшот собирается ДО проверки строки: с 25.11.2026 он не выбрасывается,
    -- если игрока ещё нет в базе, а ждёт в orphan-буфере (см. ниже и
    -- NSP_INSPECT.BufferPeerGear). Поля «из уже известного» берутся из строки,
    -- только если она есть.
    local have = (type(entry) == "table" and type(entry.gear) == "table") and entry.gear or nil
    local haveAt = have and tonumber(have.at) or 0
    local snap = {
        at = ts,
        from = sender,                  -- релей-защита: такой снапшот не уходит
        ids = ids or (have and have.ids) or nil,
        slots = slots or (have and have.slots) or nil,
        ilvl = ilvl or (have and have.ilvl) or nil,
        imp = imp or (have and have.imp) or nil,
        mid = mid or (have and have.mid) or nil,
        -- Мир в пакете был пуст (баг 1.6.0) и подставлен наш: пометка остаётся в
        -- записи, чтобы на сайте и в разборе было видно, что мир не из пакета.
        realmGuessed = guessedRealm or nil,
    }
    if type(snap.ids) ~= "string" and type(snap.imp) ~= "string" then return end
    if type(entry) ~= "table" then
        -- Игрока ещё нет в базе. Создавать строку из одного снапшота НЕЛЬЗЯ: она
        -- придёт на сайт без класса и уровня. Но и терять снапшот незачем —
        -- G7 и запись о встрече N7 идут по каналу независимо, и снапшот часто
        -- приходит первым. Держим его 15 минут в orphan-буфере и прикрепляем,
        -- когда строка появится (замер 25.11.2026: 19 из 44 G7 уходили в orphan,
        -- — то есть 43% принятых снапшотов терялись именно так).
        peerStats.gearOrphan = (peerStats.gearOrphan or 0) + 1
        if NSP_INSPECT and type(NSP_INSPECT.BufferPeerGear) == "function" then
            local okB, buffered = pcall(NSP_INSPECT.BufferPeerGear, name, snap, realm)
            if okB and buffered then
                peerStats.gearBuffered = (peerStats.gearBuffered or 0) + 1
            end
        end
        return
    end
    if haveAt >= ts then
        peerStats.gearStale = (peerStats.gearStale or 0) + 1
        return
    end
    -- Пишем ТЕМ ЖЕ путём, что и собственный инспект: он ведёт кольцо вытеснения
    -- (db.gearRing). Обойти его — значит растить файл без границы.
    local okStore = false
    if NSP_INSPECT and type(NSP_INSPECT.Store) == "function" then
        local okc, res = pcall(NSP_INSPECT.Store, key, snap)
        okStore = okc and res and true or false
    end
    if not okStore then entry.gear = snap end
    peerStats.gearIn = (peerStats.gearIn or 0) + 1
    D(("Peer gear in: %s %s %s from %s"):format(
        PeerEsc(name, 40), PeerEsc(game, 12),
        (snap.ids and ((snap.slots or "?") .. " slots") or "talents only"),
        PeerEsc(sender or "?", 40)))
    PeerSync()
end

-- PeerSelfProbe(db) — самопроверка приёма БЕЗ второго игрока (12.12.2026).
-- Отправляем в канал короткую метку по префиксу аддона и ждём её обратно:
-- в живых сессиях 26–30.11 своё сообщение приходило эхом (selfEcho == addonIn),
-- а 12.12 при viaAddon=3 selfEcho=0 — то есть канал может быть полон, а полоса
-- приёма мертва. Эхо есть → приём жив, и нули addonIn значат «никто не пишет»;
-- эха нет → ломать надо транспорт, а не искать людей в канале.
function PeerSelfProbe(db)
    if type(db) ~= "table" then return false end
    if peerStats.probeDone then return false end
    peerStats.probeDone = true
    -- Самопроверка (Z0) идёт в АКТИВНЫЙ слот данных (решение владельца
    -- 21.12.2026): постоянный служебный nspyexch на Альянсе залипал (код 7),
    -- а проба не должна зависеть от постоянного имени. Служебный канал
    -- остаётся в членстве только ради приёма прежних сборок.
    local probeName = (type(PeerChannelName) == "function") and PeerChannelName() or nil
    if not probeName and type(NspServiceChannel) == "function" then probeName = NspServiceChannel() end
    local channel = GetChannelName(probeName)
    peerStats.probeCh = channel
    local nonce = tostring(math.random(100000, 999999))
    peerStats.probeNonce = nonce
    peerStats.probeAt = GetTime()
    local ok, result, transport = PeerWireSend(db, "Z0;" .. nonce, channel)
    db.debug = db.debug or {}
    db.debug.selfProbe = ("sent %s/%s ch=%s"):format(tostring(ok), tostring(result), tostring(channel))
    D(("Self probe sent via %s (ch=%s): %s/%s"):format(tostring(transport), tostring(channel),
        tostring(ok), tostring(result)))
    if C_Timer and C_Timer.After then
        C_Timer.After(15, function()
            if peerStats.selfEchoAt then return end
            local db2 = GetDB()
            if type(db2) == "table" and type(db2.debug) == "table" then
                db2.debug.selfProbe = "NO ECHO ch=" .. tostring(channel)
            end
            PeerSync()
        end)
    end
    return true
end

-- PeerListed(name) — канал есть в фактическом списке каналов клиента.
-- ⚠️ В этом клиенте GetChannelList() возвращает НЕ таблицу, а поток значений
-- (id, имя, …). Мы звали его как функцию с таблицей на выходе и получали
-- "no list" в SV. Mastercraft (Network.lua, CH.Listed) собирает значения через
-- {...} и шагает по 3 — повторяем ровно это.
function PeerListed(name)
    if type(GetChannelList) ~= "function" then return false end
    local ok, list = pcall(function() return { GetChannelList() } end)
    if not ok or type(list) ~= "table" then return false end
    local low = tostring(name):lower()
    for i = 1, #list, 3 do
        local nm = list[i + 1]
        if type(nm) == "string" and nm:lower() == low then return true end
    end
    return false
end

-- PeerChanHeld() — клиент сейчас не даёт трогать каналы (бой или lockdown).
function PeerChanHeld()
    if type(InCombatLockdown) == "function" and InCombatLockdown() then return "combat" end
    if C_ChatInfo and type(C_ChatInfo.InChatMessagingLockdown) == "function" then
        local ok, l = pcall(C_ChatInfo.InChatMessagingLockdown)
        if not ok or l == true then return "lockdown" end
    end
    return nil
end

-- PeerJoinChannelNow(db) — один заход в канал. Порядок вызовов взят не из головы,
-- а из Mastercraft, который в ЭТОМ клиенте реально держит свой канал:
-- JoinTemporaryChannel первым (CH.JoinOurs), дальше постоянный, дальше по имени.
-- Возврат: joined(boolean), способ/причина(string).
function PeerJoinChannelNow(db, force, shift)
    local own = PeerChannelName()
    -- force: после Leave этот клиент может ещё отдавать фантомный номер
    -- умершего канала (GetChannelName > 0) — тогда обычная проверка отвечает
    -- "already" и вход не делается вовсе (живой SV 15.12.2026 после обрыва:
    -- relogN=1, chanIdNow=0, sendCode=7 — перецикл был, а вход не случился).
    if not force and ((GetChannelName(own) or 0) > 0 or PeerListed(own)) then return true, "already" end
    local held = PeerChanHeld()
    if held then return false, held end
    -- Порядок проверен живьём (14.12.2026), а не выведен из головы:
    --   JoinTemporaryChannel первым → канал ЕСТЬ в списке, sendCode=0, обмен идёт
    --     (10:52: joinVia=temp-chan, chanList содержит nearbyspya, sent=483,
    --      batchIn=178);
    --   JoinChannelByName первым     → канал НЕ создаётся (13:58: joinVia=by-name,
    --      chanMembers="no join", chanList без nearbyspya, sendCode=7, e7=2).
    -- Поэтому временный канал остаётся первым: в этом клиенте только он реально
    -- создаёт канал. Потерю канала 13:02 дал не он, а резервный ре-вход при
    -- показе канала (уже убран выше).
    -- ВРЕМЕННЫЙ канал первым (решение владельца 20.12.2026: «вернем старый
    -- вариант на временных чатах»). Постоянный канал виден в меню клиента
    -- «Чаты» (Общий, Торговля, …), а временного там нет — ради чистого списка
    -- и вернулись к temp. Плата известна: temp исчезает, когда в нём никого
    -- не остаётся, и имя может коротко «залипать» — против этого три слота
    -- (nspyexch/2/3) с ротацией и лимитом попыток.
    -- JoinPermanentChannel не используем вообще.
    -- Слоты данных (nspyexch1..3) — ВРЕМЕННЫЕ (решение владельца 20.12.2026):
    -- постоянный JoinPermanentChannel используется только для служебного канала
    -- nspyexch (см. NspJoinSlot / NspChanAfterJoin), здесь его нет.
    local tries = {
        { type(JoinTemporaryChannel) == "function" and JoinTemporaryChannel, "temp-chan" },
        { type(JoinChannelByName) == "function" and JoinChannelByName, "by-name" },
    }
    -- Ротация порядка после серии безуспешных попыток: pcall-успех первого
    -- способа ничего не доказывает (temp-канал после перезапуска клиента
    -- возвращает 0, канала на сервере нет — SV 15.12.2026: joinVia=temp-chan,
    -- chanNoticeN=0, sendCode=7, relogN=2). Поэтому со 2-й попытки начинаем
    -- со следующего способа, а не долбим один и тот же.
    local sh = tonumber(shift) or 0
    if sh > 0 then
        local rotated = {}
        for i = 1, #tries do
            rotated[i] = tries[((i - 1 + sh) % #tries) + 1]
        end
        tries = rotated
    end
    local lastErr = "no api"
    -- Трассировка ВСЕХ попыток входа. Раньше в SV попадал только последний
    -- успешный via, поэтому «joinWhy=by-name» не говорил, падают ли temp и
    -- permanent и с какой ошибкой (живой SV 14.12.2026 14:08: by-name, при том
    -- что первым стоит temp-chan).
    local tried = {}
    for _, t in ipairs(tries) do
        local fn, via = t[1], t[2]
        if fn then
            local ok, res = pcall(fn, own)
            tried[#tried + 1] = via .. "=" .. (ok and tostring(res) or ("ERR " .. tostring(res)))
            if type(db) == "table" then
                db.debug = db.debug or {}
                db.debug.peerJoin = { channel = own, ok = ok and true or false,
                    result = tostring(res), via = via, at = time(),
                    tried = table.concat(tried, "; ") }
            end
            if ok then return true, via end
            lastErr = via .. ":" .. tostring(res)
        end
    end
    return false, lastErr
end


-- ═══════════════════════════════════════════════════════════════════════
-- Машина состояния канала обмена (15.12.2026)
--
-- До неё «мы в канале?» решали ПЯТЬ мест по-разному: GetChannelName > 0,
-- PeerListed, notice сервера, sendCode, chanDay в памяти. Они расходились —
-- и каждая поломка была про рассогласование между ними: аддон считал себя в
-- канале, когда сервер его не знал (GetChannelName отдаёт фантомный id,
-- sendCode=7), или наоборот выходил из живого канала после /reload (память
-- chanDay пуста). Теперь источник правды один — NSP_CHAN.
--
-- Правила:
--   * joined = сервер подтвердил членство: notice по НАШЕМУ каналу (не
--     YOU_LEFT) или успешная отправка кодом 0. GetChannelName — подсказка,
--     не доказательство (фантом после Leave/обрыва);
--   * неудача/неподтверждение -> NspChanDown: tries+1, backoff 2/5/10/30/60;
--   * смена суток UTC (имя канала другое) -> Leave старого + вход нового;
--   * после обрыва/фантома вход идёт через Leave (иначе Join вернёт already);
--   * всё, что происходит, пишется в кольцо NSP_CHAN.log (последние 8
--     переходов) и в SV: chanState/chanWhy/chanLog.
-- Все имена глобальные: главный чанк стоит у потолка Lua 5.1 в 200 локалов.
-- ═══════════════════════════════════════════════════════════════════════

-- Задержки повторов входа, сек.
NSP_CHAN_BACKOFF = { 2, 5, 10, 30, 60 }
-- Пауза перед ПЕРВЫМ входом после загрузки/перезагрузки UI, сек: чат-подсистема
-- клиента ещё дособирается, и мгновенный вход после /reload попадает в отказ.
NSP_CHAN_BOOT_DELAY = 5
-- Сторож неподтверждённого входа (02.01.2027), сек: «up send» поднимает
-- членство по коду возврата 0, но SendAddonMessage в разрушенный временный
-- канал тоже отвечает 0 — сессия считает себя в канале, а сервер не прислал
-- ни одного notice (chanNoticeN=0) и чужие пакеты не приходят. Столько секунд
-- после первого входа ждём notice по нашему имени (или чужой пакет), иначе
-- полный перецикл канала (PeerRejoin). Живой замер 02.01.2027: 15 минут
-- joinedSrc=send / chanNoticeN=0 / received=0, после переключения обмена —
-- chanNoticeN=4 и канал ожил.
NSP_CHAN_NOTICE_GRACE = 120
-- Сколько перециклов по сторожу делаем за сессию: дальше канал не дёргаем
-- (иначе сервер получает Leave/Join каждые две минуты).
NSP_CHAN_NOTICE_GUARD_MAX = 3
-- Пауза перед входом в ЗАПАСНОЙ канал (после основного), сек: два Join* подряд
-- без паузы клиент может счесть частой сменой каналов и отбить.
NSP_CHAN_BACKUP_DELAY = 5

function NspChanState()
    if type(NSP_CHAN) ~= "table" then
        NSP_CHAN = { joined = false, tries = 0, nextTry = 0, log = {}, logN = 0, pending = false }
    end
    if type(NSP_CHAN.log) ~= "table" then NSP_CHAN.log = {} end
    return NSP_CHAN
end

-- NspSlotIndex(n) — личный слот отправителя (шардирование по трём каналам):
-- hash(UnitGUID игрока) по модулю числа слотов. Один и тот же персонаж всегда
-- шлёт в свой слот, остальные слоты держит в членстве и слушает; при отказе
-- своего слота NspChanActive обходит слоты по кругу. Ключ — GUID (стабилен при
-- переименовании); без GUID/имени (тесты, ранний вход) — первый слот.
function NspSlotIndex(n)
    if type(n) ~= "number" or n < 1 then n = 1 end
    local key = nil
    if type(UnitGUID) == "function" then
        local ok, g = pcall(UnitGUID, "player")
        if ok and type(g) == "string" and g ~= "" then key = g end
    end
    if not key and type(UnitName) == "function" then
        local ok, nm, srv = pcall(UnitName, "player")
        if ok and type(nm) == "string" and nm ~= "" then
            key = nm .. ((type(srv) == "string") and ("-" .. srv) or "")
        end
    end
    if not key then return 1 end
    local h = 5381
    for i = 1, #key do
        h = (h * 33 + string.byte(key, i)) % 4294967296
    end
    return (h % n) + 1
end

-- NspChanActive() — имя канала для отправки: СВОЙ слот (шардирование,
-- NspSlotIndex); если свой недоступен — помечен dead (отказ на 30 минут) или
-- в него не вошли (GetChannelName = 0) — берём СЛЕДУЮЩИЙ по кругу: сначала
-- среди живых и реально занятых, потом среди просто живых (ранний вход,
-- членство ещё не подтверждено), в конце — с самым ранним сроком dead.
function NspChanActive()
    local st = NspChanState()
    local names = PeerChannelNames()
    local now = time()
    local n = #names
    if n == 0 then return nil end
    local start = NspSlotIndex(n)
    local function alive(nm)
        local untilT = st.dead and st.dead[nm]
        return not untilT or untilT <= now
    end
    local function joined(nm)
        if type(NspChanId) == "function" then return (NspChanId(nm) or 0) > 0 end
        if type(GetChannelName) == "function" then
            local ok, id = pcall(GetChannelName, nm)
            return ok and (tonumber(id) or 0) > 0
        end
        return false
    end
    -- 1) свой/следующий: живой и членство есть
    for k = 0, n - 1 do
        local nm = names[((start - 1 + k) % n) + 1]
        if alive(nm) and joined(nm) then return nm end
    end
    -- 2) ни один живой не подтверждён членством (ранний вход) — первый живой
    for k = 0, n - 1 do
        local nm = names[((start - 1 + k) % n) + 1]
        if alive(nm) then return nm end
    end
    -- 3) все мертвы — тот, у кого срок истекает раньше
    local best, bestT = names[1], nil
    for i = 1, #names do
        local t = (st.dead and st.dead[names[i]]) or 0
        if not bestT or t < bestT then best, bestT = names[i], t end
    end
    return best
end

-- NspChanMarkDead(name, why, secs) — пометить имя отказавшим на время (30 мин).
function NspChanMarkDead(name, why, secs)
    local st = NspChanState()
    st.dead = st.dead or {}
    if name then st.dead[name] = time() + (tonumber(secs) or 1800) end
    NspChanLog("dead", tostring(name) .. " " .. tostring(why or ""))
end

-- Часы для кольца: os.date в этом клиенте не отдаёт дату (см. PeerDayKey),
-- поэтому считаем от времени сервера.
function NspChanClock()
    local ok, ts = pcall(function() return GetServerTime() end)
    if not ok or not tonumber(ts) then ok, ts = pcall(function() return time() end) end
    if not ok or not tonumber(ts) then return "00:00:00" end
    local m = math.floor(tonumber(ts) % 86400)
    return ("%02d:%02d:%02d"):format(math.floor(m / 3600), math.floor((m % 3600) / 60), m % 60)
end

function NspChanLog(ev, why)
    local st = NspChanState()
    st.logN = (st.logN or 0) + 1
    local line = NspChanClock() .. " " .. tostring(ev)
    if why ~= nil and tostring(why) ~= "" then line = line .. " " .. tostring(why) end
    st.log[#st.log + 1] = line:sub(1, 120)
    while #st.log > 8 do table.remove(st.log, 1) end
    peerStats.chanLog = table.concat(st.log, " ; ")
    peerStats.chanState = st.joined and "joined" or "down"
    peerStats.chanWhy = st.why
end

-- NspChanId(name) — id канала по имени (0 = нет). Возврат GetChannelName
-- обрезаем pcall-присваиванием: функция отдаёт ДВА значения (id, имя), и
-- прямое tonumber(GetChannelName(x)) падало «bad argument #2 to tonumber».
function NspChanId(name)
    if type(GetChannelName) ~= "function" then return 0 end
    local ok, id = pcall(GetChannelName, name or PeerChannelName())
    if not ok then return 0 end
    return tonumber(id) or 0
end

function NspChanBackoff(tries)
    local i = tonumber(tries) or 1
    if i < 1 then i = 1 end
    if i > #NSP_CHAN_BACKOFF then i = #NSP_CHAN_BACKOFF end
    return NSP_CHAN_BACKOFF[i]
end

-- NspChanSchedule(delay) — одна отложенная попытка «дожать» канал.
function NspChanSchedule(delay)
    local st = NspChanState()
    if st.pending then return end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
    st.pending = true
    C_Timer.After(tonumber(delay) or 5, function()
        st.pending = false
        local db = (type(GetDB) == "function") and GetDB() or nil
        if db and db.peerEnabled == false then return end
        local ok, err = pcall(NspChanEnsure)
        if not ok then DbgErr("chanEnsure", err) end
    end)
end

-- NspChanUp(src) — сервер подтвердил членство (notice или успешная отправка).
function NspChanUp(src)
    local st = NspChanState()
    local was = st.joined
    local now = time()
    st.name = PeerChannelName()
    st.joined = true
    st.joinedAt = now
    st.joinedSrc = tostring(src or "?")
    -- notice по нашему имени — подтверждение членства от СЕРВЕРА; «send»
    -- им не считается (см. NSP_CHAN_NOTICE_GRACE и NspChanNoticeGuard).
    if st.joinedSrc == "notice" then st.noticeOk = true end
    st.tries = 0
    st.nextTry = 0
    st.why = nil
    st.downWhy = nil
    peerStats.joinedAt = now
    peerStats.joinedSrc = st.joinedSrc
    peerStats.joinTries = 0
    peerStats.chanRefused = false
    peerStats.chanName = st.name
    peerStats.chanDay = (type(PeerDayKey) == "function") and PeerDayKey() or peerStats.chanDay
    NspChanLog("up", st.joinedSrc)
    -- Переход «не в канале -> joined» обязан зайти и в побочные действия: уход
    -- из прежних каналов и вход в запасной. Раньше их звали только assume/join,
    -- а канал может «подняться» и через успешную отправку (up send) — тогда
    -- старый nspy177a оставался, запасной nspy178a не создавался.
    if not was and type(NspChanAfterJoin) == "function" then
        local okA, errA = pcall(NspChanAfterJoin, (type(GetDB) == "function") and GetDB() or nil)
        if not okA then DbgErr("chanAfterJoin", errA) end
    end
end

-- NspChanDown(why) — членство не подтверждено/потеряно: вниз, считаем попытку.
function NspChanDown(why)
    local st = NspChanState()
    local w = tostring(why or "?")
    -- Повтор ТОГО ЖЕ отказа при уже опущенном канале не новая попытка: после
    -- code7 очередь шлёт снова каждую секунду, и каждый отказ гнал tries до
    -- потолка, ставил nextTry=+60 с и вытеснял из кольца полезные переходы
    -- (SV 15.12.2026: chanLog = восемь строк "down code7" подряд).
    if not st.joined and st.downWhy == w then
        st.why = w
        peerStats.chanWhy = w
        return
    end
    st.downWhy = w
    st.joined = false
    st.why = w
    st.tries = (st.tries or 0) + 1
    st.nextTry = time() + NspChanBackoff(st.tries)
    peerStats.joinTries = st.tries
    peerStats.joinedAt = 0
    NspChanLog("down", st.why .. " tries=" .. st.tries)
    -- Лимит попыток: 12 неудач по одному имени — помечаем имя мёртвым на 30 мин
    -- и уходим на следующий слот (как Mastercraft: «этот слот отказал»), а не
    -- крутим перецикл на залипшем имени (было relogN=70, e7=896).
    if st.tries >= 12 and type(NspChanActive) == "function" then
        local cur = st.name or PeerChannelName()
        NspChanMarkDead(cur, why, 1800)
        st.tries = 0
        st.nextTry = 0
        st.joined = false
        st.name = NspChanActive()
        NspChanLog("switch", tostring(st.name))
    end
end

-- NspChanVerify() — через 3 с после попытки: подтвердил ли сервер вход?
-- Успех pcall (ok из PeerJoinChannelNow) — не подтверждение: Join*Channel
-- возвращает 0 и без канала на сервере (живой SV 15.12.2026: via=temp-chan,
-- chanIdNow=0, sendCode=7 больше часа).
function NspChanVerify()
    local st = NspChanState()
    if st.joined and (st.joinedAt or 0) >= (st.joinAt or 0) then return true end
    peerStats.joinUnconfirmed = (peerStats.joinUnconfirmed or 0) + 1
    NspChanDown("no-confirm")
    NspChanSchedule(NspChanBackoff(st.tries))
    return false
end

-- NspChanAfterJoin(db) — побочные действия «мы в канале»: выйти из устаревших
-- каналов (один раз за сессию) и применить показ канала в чате.
function NspChanAfterJoin(db)
    if not peerStats.leftStale then
        peerStats.leftStale = {}
        for _, legacy in ipairs(PEER_CHANNEL_LEGACY) do
            local stale = NspChanId(legacy)
            if stale and stale ~= 0 and type(LeaveChannelByName) == "function" then
                peerStats.leftStale[#peerStats.leftStale + 1] = legacy
                pcall(LeaveChannelByName, legacy)
            end
        end
    end
    -- Остальные слоты из трёх постоянных каналов: тоже держим членство, чтобы
    -- слышать все. Отправка идёт в активный (первый живой); остальные — фолбэк
    -- при отказе. Входим с паузой, чтобы не долбить сервер пачкой.
    if type(PeerChannelNames) == "function" and type(NspJoinSlot) == "function" then
        local st = NspChanState()
        local cur = PeerChannelName()
        local missing = nil
        local names = PeerChannelNames()
        for si = 1, #names do
            if names[si] ~= cur and NspChanId(names[si]) == 0 then missing = names[si] break end
        end
        if missing and not st.backupQueued then
            st.backupQueued = true
            if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
                C_Timer.After(NSP_CHAN_BACKUP_DELAY or 5, function()
                    st.backupQueued = false
                    local dbB = (type(GetDB) == "function") and GetDB() or nil
                    if dbB and dbB.peerEnabled == false then return end
                    local nowCur = PeerChannelName()
                    local n2 = PeerChannelNames()
                    for si = 1, #n2 do
                        if n2[si] ~= nowCur and NspChanId(n2[si]) == 0 then
                            pcall(NspJoinSlot, n2[si])
                        end
                    end
                end)
            else
                pcall(NspJoinSlot, missing)
            end
        end
    end
    -- СЛУЖЕБНЫЙ канал (постоянный, nspyexch + фракция): держим членство — в нём
    -- сидят прежние сборки, и через него идут служебные сообщения (Z0). Данные
    -- через него НЕ идут (они через временные слоты nspyexch1..3).
    if type(NspServiceChannel) == "function" and type(NspJoinSlot) == "function" then
        local svc = NspServiceChannel()
        if NspChanId(svc) == 0 then
            local stS = NspChanState()
            if not stS.serviceQueued then
                stS.serviceQueued = true
                if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
                    C_Timer.After(NSP_CHAN_BACKUP_DELAY or 5, function()
                        stS.serviceQueued = false
                        local dbS = (type(GetDB) == "function") and GetDB() or nil
                        if dbS and dbS.peerEnabled == false then return end
                        local svc2 = NspServiceChannel()
                        if NspChanId(svc2) == 0 then pcall(NspJoinSlot, svc2) end
                    end)
                else
                    pcall(NspJoinSlot, svc)
                end
            end
        end
    end
    -- Выход из прежних каналов обмена (суточные прошлых дней, каналы прошлых
    -- версий, legacy). Раньше стояло только в join-ветке NspChanEnsure, а после
    -- /reload мы попадаем в assume (канал уже есть) — и старый nspy176a висел
    -- в списке каналов (живой SV 15.12.2026: chanLeft пуст, leaveDbg не писался).
    if type(PeerLeaveOldChannels) == "function" then
        local okL, left = pcall(PeerLeaveOldChannels)
        if okL and type(left) == "table" and #left > 0 then
            peerStats.chanLeft = table.concat(left, ",")
        end
    end
    -- Показ канала в чате: только Add/Remove строк, без переподключения
    -- (решение 14.12.2026: переподключение сбрасывало выбранное окно чата).
    if type(NspShowPeerChannel) == "function" then
        -- Правило владельца 20.12.2026: каналы обмена по умолчанию СКРЫТЫ;
        -- показ — только явным `/nspy peer chat on` (debugMode НЕ показывает).
        if not peerChatVisible then
            pcall(NspShowPeerChannel, false)
        else
            pcall(NspShowPeerChannel, true)
        end
    end
    -- Самопроверка приёма (Z0) — один раз за сессию, через 8 с после входа.
    -- Раньше планировалась только в assume-ветке NspChanEnsure, но после
    -- /reload подтверждение почти всегда приходит первым же send
    -- (NspChanUp -> NspChanAfterJoin), assume не выполняется — и проба не
    -- запускалась вовсе (живой SV 21.12.2026: selfProbe со старым nonce).
    -- Here it is the common point: assume, join и up send.
    if not peerStats.probeDone and type(PeerSelfProbe) == "function"
        and type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(8, function()
            local okP, errP = pcall(PeerSelfProbe, GetDB())
            if not okP then DbgErr("selfProbe", errP) end
        end)
    end
    -- Служебное hello (21.12.2026): своя версия аддона в постоянный канал
    -- nspyexch, один раз за сессию (ждёт появления канала в членстве).
    if type(PeerHelloStart) == "function" then pcall(PeerHelloStart) end
end

-- NspChanNoticeGuard(now) — сторож неподтверждённого входа (02.01.2027).
-- Оракулы членства — notice сервера по НАШЕМУ имени (peerStats.noticeN) и
-- пришедший чужой пакет (peerStats.received). «up send» (код возврата 0)
-- оракулом НЕ является: SendAddonMessage в разрушенный временный канал тоже
-- отвечает 0, и сессия молчит часами (живой SV 02.01.2027: joinedSrc=send,
-- chanNoticeN=0, received=0 — 15 минут тишины при sent=81). Если за
-- NSP_CHAN_NOTICE_GRACE секунд после первого входа нет ни notice, ни чужого
-- пакета — полный перецикл (PeerRejoin), но не больше NSP_CHAN_NOTICE_GUARD_MAX
-- раз за сессию. Возврат true, если сторож сработал.
function NspChanNoticeGuard(now)
    local st = NspChanState()
    if not st.joined then st.noNoticeSince = 0; return false end
    if st.noticeOk or (peerStats.noticeN or 0) > 0 or (peerStats.received or 0) > 0 then
        st.noticeOk = true
        return false
    end
    if (st.noNoticeSince or 0) <= 0 then
        st.noNoticeSince = now
        return false
    end
    if now - st.noNoticeSince < (NSP_CHAN_NOTICE_GRACE or 120) then return false end
    if (st.noticeGuardN or 0) >= (NSP_CHAN_NOTICE_GUARD_MAX or 3) then return false end
    local waited = now - st.noNoticeSince
    st.noNoticeSince = 0
    st.noticeGuardN = (st.noticeGuardN or 0) + 1
    peerStats.noticeGuard = (peerStats.noticeGuard or 0) + 1
    NspChanLog("notice-guard", tostring(waited) .. "s")
    if type(PeerRejoin) == "function" then PeerRejoin() end
    return true
end

-- NspChanEnsure(force) — единственная точка «поддерживаем канал».
-- Возврат: ok(boolean), причина(string).
function NspChanEnsure(force)
    local db = (type(GetDB) == "function") and GetDB() or nil
    if type(db) == "table" and db.peerEnabled == false then return false, "off" end
    local st = NspChanState()
    local own = PeerChannelName()
    local now = time()
    -- 0. Пауза перед первым входом после загрузки/перезагрузки UI: ждём
    -- NSP_CHAN_BOOT_DELAY секунд, потом машина входит как обычно.
    if not st.bootDone then
        st.bootDone = true
        st.nextTry = now + (NSP_CHAN_BOOT_DELAY or 5)
        NspChanLog("boot-wait", NSP_CHAN_BOOT_DELAY or 5)
        NspChanSchedule(NSP_CHAN_BOOT_DELAY or 5)
        return false, "boot"
    end
    -- 1. Смена суток UTC: имя другое — выйти из того канала, где сидели.
    if st.name and st.name ~= own then
        if type(LeaveChannelByName) == "function" then pcall(LeaveChannelByName, st.name) end
        NspChanLog("day", st.name .. "->" .. own)
        st.joined = false
        st.tries = 0
        st.nextTry = 0
        st.name = own
        force = true
    end
    -- 1c. РАЗОВЫЙ сброс permanent-членства слотов ДАННЫХ (20.12.2026). Слоты
    -- nspyexch2/nspyexch3 раньше входили ПОСТОЯННЫМИ (JoinPermanentChannel), и
    -- клиент помнит это членство — в меню «Чаты» они видны, хотя теперь входим
    -- temp. Один раз на установку (флаг в db) выходим из слотов данных и
    -- входим заново — уже временными. Служебный канал (nspyexch) не трогаем:
    -- он и должен быть постоянным.
    if type(db) == "table" and not db.peerSlotsTempReset then
        db.peerSlotsTempReset = true
        local reset = {}
        if type(LeaveChannelByName) == "function" and type(PeerChannelNames) == "function"
            and type(NspChanId) == "function" then
            local nms = PeerChannelNames()
            for i = 1, #nms do
                if NspChanId(nms[i]) > 0 then
                    reset[#reset + 1] = nms[i]
                    pcall(LeaveChannelByName, nms[i])
                end
            end
        end
        if #reset > 0 then
            peerStats.slotsReset = table.concat(reset, ",")
            NspChanLog("reset", table.concat(reset, ","))
            force = true
            st.tries = 0
            st.nextTry = 0
            st.joined = false
        end
    end
    -- 2. Подтверждено и это сегодняшний канал — работы нет.
    if st.joined and st.name == own then
        -- Но «joined» по коду отправки ещё не значит, что сервер нас слышит:
        -- сторож ждёт notice (или чужой пакет) и при тишине гонит перецикл.
        if NspChanNoticeGuard(now) then return false, "notice-guard" end
        return true, st.joinedSrc
    end
    -- 3. Backoff между попытками.
    if not force and now < (st.nextTry or 0) then return false, "wait" end
    -- 4. Бой: клиент не даёт трогать каналы.
    local held = (type(PeerChanHeld) == "function") and PeerChanHeld() or nil
    if held then
        st.nextTry = now + 5
        NspChanLog("held", held)
        NspChanSchedule(5)
        return false, held
    end
    -- 5. Членство есть локально, попыток ещё не было (обычный случай после
    -- /reload или входа в игру): не дёргаем канал. Подтверждение придёт с
    -- первым же пакетом (код 0 -> up, код 7 -> down) или самопроверкой.
    local idNow = NspChanId(own)
    if idNow > 0 and (st.tries or 0) == 0 and not force then
        st.name = own
        peerStats.chanName = own
        peerStats.chanDay = (type(PeerDayKey) == "function") and PeerDayKey() or peerStats.chanDay
        NspChanLog("assume", "id=" .. tostring(idNow))
        NspChanAfterJoin(db)
        return true, "assume"
    end
    -- 6. Фантомный id: клиент отдаёт номер канала, которого сервер не знает
    -- (после Leave/обрыва). Сначала выходим — иначе Join сочтёт «already».
    if idNow > 0 then
        if type(LeaveChannelByName) == "function" then pcall(LeaveChannelByName, own) end
        NspChanLog("leave-stale", tostring(idNow))
    end
    -- 7. Попытка входа: temp -> permanent -> by-name (PeerJoinChannelNow).
    local okJoin, why = PeerJoinChannelNow(db, true, (st.tries or 0))
    st.joinAt = now
    if not okJoin then
        NspChanDown(why)
        NspChanSchedule(NspChanBackoff(st.tries))
        return false, why
    end
    st.name = own
    peerStats.chanName = own
    peerStats.chanDay = (type(PeerDayKey) == "function") and PeerDayKey() or peerStats.chanDay
    if type(db) == "table" then
        db.debug = db.debug or {}
        db.debug.joinAt = now
    end
    NspChanLog("join", why)
    -- новая попытка входа — новый цикл: повтор того же отказа снова считается
    st.downWhy = nil
    NspChanAfterJoin(db)
    -- 8. Подтверждение проверим через 3 с (notice может прийти раньше и
    -- поднимет joined сам).
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(3, function()
            local dbC = (type(GetDB) == "function") and GetDB() or nil
            if dbC and dbC.peerEnabled == false then return end
            local okV, errV = pcall(NspChanVerify)
            if not okV then DbgErr("chanVerify", errV) end
        end)
    end
    return true, why
end

-- PeerRejoin() — ПОЛНЫЙ перецикл: выйти из канала, в котором сидим, и войти
-- заново. Троттлинг 30 с (не спамить сервер каналами). Теперь это тонкая
-- обёртка над машиной: Leave -> пауза 2 с -> NspChanEnsure(true) (вход с
-- проверкой подтверждения и backoff).
function PeerRejoin()
    local now = time()
    if (peerStats.relogAt or 0) + 30 > now then return false end
    peerStats.relogAt = now
    peerStats.relogN = (peerStats.relogN or 0) + 1
    local st = NspChanState()
    local leaving = st.name or peerStats.chanName or PeerChannelName()
    if type(LeaveChannelByName) == "function" then pcall(LeaveChannelByName, leaving) end
    NspChanLog("rejoin", leaving)
    st.joined = false
    st.tries = 0
    st.nextTry = 0
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(2, function()
            local db = (type(GetDB) == "function") and GetDB() or nil
            if db and db.peerEnabled == false then return end
            local okF, errF = pcall(NspChanEnsure, true)
            if not okF then DbgErr("peerRejoin", errF) end
        end)
    end
    return true
end

local function JoinPeerChannel()
    -- Тонкая обёртка: вся логика входа/переподключения — в машине канала.
    local ok, err = pcall(NspChanEnsure)
    if not ok then DbgErr("peerJoin", err) end
end

-- Channel state as the client sees it: id, joined or not, and the display
-- name ("N. nearbyspydata"). Logged after every join attempt — a nil/0 here
-- is the first thing to check when inbound traffic looks absent.
-- Global on purpose — a local function would cost a slot in the main chunk.
function PeerLogChannel(what)
    local ch = GetChannelName(PeerChannelName())
    D(("Peer %s: channel=%s"):format(what, tostring(ch)))
    PeerSync()
end

-- NspShowPeerChannel(visible) — показать канал обмена в чат-окнах или убрать его.
-- Видимость канала и его членство — РАЗНЫЕ вещи: ChatFrame_RemoveChannel убирает
-- строки из окон, но серверное членство и приём остаются. Отсюда путаница
-- «подключаемся, а канала не видно»: после входа аддон прячет канал из всех окон
-- (stealth), и debugMode на это не влиял до 12.12.2026.
function NspShowPeerChannel(visible)
    -- Имён может быть до трёх (nspyexch1..3): в окне чата видны ВСЕ, в которых
    -- состоим, поэтому и показываем/скрываем все разом.
    local names = {}
    if type(PeerChannelNames) == "function" then
        names = PeerChannelNames()
    else
        names = { PeerChannelName() }
    end
    local joinedAny = false
    for k = 1, #names do
        local id = GetChannelName(names[k])
        if id and id ~= 0 then joinedAny = true end
    end
    -- не в канале: показывать нечего
    if not joinedAny then return false end
    local okAll = true
    local why = {}
    local dbgWin = ""
    local wins = tonumber(NUM_CHAT_WINDOWS) or 10
    local haveGet = type(GetChatWindowChannels) == "function"
    local haveRem = type(RemoveChatWindowChannel) == "function"
    local haveAdd = type(AddChatWindowChannel) == "function"
    local haveCFAdd = type(ChatFrame_AddChannel) == "function"
    local haveCFRem = type(ChatFrame_RemoveChannel) == "function"
    -- Путь LayerSwap (20.12.2026): у фрейма чата есть МЕТОД RemoveChannel —
    -- именно он в этом клиенте реально снимает канал с окна (их канал "layer"
    -- в списке не виден, а работает). Зовём его ПЕРВЫМ, а RemoveChatWindowChannel
    -- добавляем сверху; ChatFrame_RemoveChannel — только как последний резерв.
    local frames = {}
    local haveFrameRem = false
    for i = 1, wins do
        local f = _G["ChatFrame" .. i]
        frames[i] = f
        if f and type(f.RemoveChannel) == "function" then haveFrameRem = true end
    end
    local canRemove = haveFrameRem or haveRem or haveCFRem
    local canAdd = haveAdd or haveCFAdd
    local cfCalled = 0
    local frameCalled = 0
    if visible and not canAdd then
        okAll = false
        why[#why + 1] = "add api missing"
    elseif (not visible) and not canRemove then
        okAll = false
        why[#why + 1] = "remove api missing"
    else
        for i = 1, wins do
            local f = frames[i]
            if haveGet then
                local res = { pcall(GetChatWindowChannels, i) }
                local parts = {}
                for j = 2, #res do parts[#parts + 1] = tostring(res[j]) end
                dbgWin = dbgWin .. ("[%d]%s "):format(i, table.concat(parts, "/"))
            end
            for k = 1, #names do
                local name = names[k]
                if visible then
                    if haveAdd then
                        local ok, err = pcall(AddChatWindowChannel, i, name)
                        okAll = okAll and ok
                        if not ok then why[#why + 1] = tostring(err):sub(1, 40) end
                    elseif haveCFAdd and f then
                        local ok, err = pcall(ChatFrame_AddChannel, f, name)
                        okAll = okAll and ok
                        if not ok then why[#why + 1] = tostring(err):sub(1, 40) end
                    end
                else
                    -- 1) метод фрейма (LayerSwap)
                    if f and type(f.RemoveChannel) == "function" then
                        local ok, err = pcall(f.RemoveChannel, f, name)
                        okAll = okAll and ok
                        frameCalled = frameCalled + 1
                        if not ok then why[#why + 1] = tostring(err):sub(1, 40) end
                    end
                    -- 2) прямое API окна (Mastercraft)
                    if haveRem then
                        local ok = pcall(RemoveChatWindowChannel, i, name)
                        okAll = okAll and ok
                        if not ok then why[#why + 1] = "remove failed #" .. i end
                    end
                    -- 3) старый хелпер — только если ничего выше не было
                    if (not (f and type(f.RemoveChannel) == "function")) and not haveRem
                        and haveCFRem and f then
                        local ok = pcall(ChatFrame_RemoveChannel, f, name)
                        okAll = okAll and ok
                        cfCalled = cfCalled + 1
                    end
                end
            end
        end
    end
    -- Диагностика: ОСТАЛСЯ ли канал в окнах после снятия.
    local leftIn = ""
    if (not visible) and haveGet then
        local lf = {}
        for i = 1, wins do
            local res = { pcall(GetChatWindowChannels, i) }
            for j = 2, #res do
                local v = res[j]
                if type(v) == "string" then
                    local lv = v:lower()
                    for k = 1, #names do
                        if lv == names[k]:lower() then lf[#lf + 1] = i .. ":" .. v end
                    end
                end
            end
        end
        leftIn = table.concat(lf, ",")
    end
    local db = GetDB()
    if type(db) == "table" and type(db.debug) == "table" then
        db.debug.chanVis = ("show=%s ok=%s get=%s rem=%s add=%s frameRem=%s wins=%d names=%s %s left=[%s] fc=%d cf=%d %s"):format(
            tostring(visible), tostring(okAll), tostring(haveGet), tostring(haveRem),
            tostring(haveAdd), tostring(haveFrameRem), wins, table.concat(names, ","),
            table.concat(why, ";"), leftIn, frameCalled, cfCalled,
            ("%s"):format(dbgWin):sub(1, 500))
            .. " | " .. ((type(NspChatUiDiag) == "function") and NspChatUiDiag() or "")
    end
    return okAll
end


local function SetPeerChatVisible(visible)
    if visible and (not DEFAULT_CHAT_FRAME or not DEFAULT_CHAT_FRAME.AddMessage) then return false end
    peerChatVisible = visible
    return true
end

-- Race -> faction (file keys from UnitRace: Human, Orc, ...)
local RACE_FACTION = {
    Human = "Alliance", Dwarf = "Alliance", NightElf = "Alliance", Gnome = "Alliance",
    Orc = "Horde", Scourge = "Horde", Tauren = "Horde", Troll = "Horde",
}

-- localized race name (from /who) -> file key: ruRU + enUS
local RACE_LOCALE = {
    ["Человек"] = "Human", ["Human"] = "Human",
    ["Дворф"] = "Dwarf", ["Dwarf"] = "Dwarf",
    ["Ночной эльф"] = "NightElf", ["Night Elf"] = "NightElf",
    ["Гном"] = "Gnome", ["Gnome"] = "Gnome",
    ["Орк"] = "Orc", ["Orc"] = "Orc",
    ["Нежить"] = "Scourge", ["Undead"] = "Scourge", ["Forsaken"] = "Scourge",
    ["Таурен"] = "Tauren", ["Tauren"] = "Tauren",
    ["Тролль"] = "Troll", ["Troll"] = "Troll",
    -- German and French clients (24.11.2026). Strings come from DB2 ChrRaces,
    -- field Name_lang (wago.tools export) — the very strings the client shows
    -- in the /who race column and the server expects in the filter. Source
    -- check: the Russian values of the same export match the table above
    -- character for character.
    -- Female forms (Zwergin, Nachtelfe, Untote; Humaine, Naine, Orque,
    -- Morte-vivante, Taurène, Trollesse) are listed HERE FOR NORMALISATION
    -- ONLY: UnitRace returns the race name with the unit's gender, so without
    -- them those records would be stored as raw text instead of a file key.
    -- They never go into a race query — that uses the canon from
    -- RACE_BY_LOCALE, exactly like the Russian «Орчиха»/«Гномка».
    ["Mensch"] = "Human", ["Zwerg"] = "Dwarf", ["Zwergin"] = "Dwarf",
    ["Nachtelf"] = "NightElf", ["Nachtelfe"] = "NightElf", ["Gnom"] = "Gnome",
    ["Untoter"] = "Scourge", ["Untote"] = "Scourge",
    ["Humain"] = "Human", ["Humaine"] = "Human",
    ["Nain"] = "Dwarf", ["Naine"] = "Dwarf",
    ["Elfe de la nuit"] = "NightElf",
    ["Mort-vivant"] = "Scourge", ["Morte-vivante"] = "Scourge",
    ["Taurène"] = "Tauren", ["Trollesse"] = "Troll",
    -- Кастомная раса сервера (Skyborne) на немецком клиенте. Написание взято
    -- из живого SavedVariables 24.11.2026 (debug.whoSampleNoRace:
    -- "raceStr=Himmelsgeborener des Hohen Ordens; ... classStr=Druide;
    -- area=Der Friedhof \"Stille Gärten\"") — сервер прислал его сам, это не
    -- перевод. Без этой строки такие записи теряли расу (debug.raceUnresolved).
    ["Himmelsgeborener des Hohen Ordens"] = "Skyborne",
}

-- LearnedFactions — НАБОР фракций, в которых наблюдалась раса.

-- ── Раса: нормализация и защита от сдвига разбора (15.11.2026) ─────────────
-- Симптом: 384 записи в живом SV с именем зоны в поле расы ("Duskwood",
-- "Wetlands", "Ironforge", …). Корень — кодирование: отсутствие значения шло
-- кодом 'z' (тем же, что «значение текстом в хвосте») без самого текста, и
-- приёмник забирал следующим текстом хвоста имя зоны. Подробно — PEER_CODE_NONE.
--
-- Правила нормализации:
--  1) известное значение приводим к ФАЙЛ-КЛЮЧУ («Night Elf» / «Ночной эльф» ->
--     NightElf): база и выгрузка на сайт ждут файл-ключи, иначе одна раса
--     распадается на несколько строк статистики;
--  2) нераспознанный текст, совпавший с известным именем ЗОНЫ, — не раса (это
--     и есть сдвиг от старого отправителя): ставим «?»;
--  3) прочий текст принимаем как есть: кастомная раса, которой ещё нет в
--     таблицах, не должна теряться.
-- strict=true (только для записей из канала при миграции): любой нераспознанный
-- текст считается мусором — у локальных источников раса всегда файл-ключ от
-- UnitRace, поэтому текст вне таблиц приходит только сдвигом разбора.
-- Глобальные функции: главный чанк стоит на 193-м из 200 локалов.
function NspZoneNameSet(db)
    if type(db) ~= "table" then return {} end
    db.learn = db.learn or {}
    local set = db.learn.zoneNames
    if type(set) ~= "table" then set = {}; db.learn.zoneNames = set end
    return set
end

function NspNormalizeRace(db, race, strict)
    if type(race) ~= "string" or race == "" or race == "?" then return "?" end
    if NSP_PEER_DECODE.race[race] then return race end   -- уже файл-ключ
    local canon = RACE_LOCALE[race]
    if canon then return canon end
    local learn = type(db) == "table" and db.learn or nil
    local byLoc = learn and learn.raceLoc2File
    if type(byLoc) == "table" and byLoc[race] then return byLoc[race] end
    if NspZoneNameSet(db)[race] then return "?", true end  -- имя зоны, а не раса
    if strict then return "?" end
    if PeerField(race, 32) then return race end            -- новая кастомная раса
    return "?"
end

-- Одноразовая чистка базы от мусора в поле расы. Идёт вместе с миграцией имён
-- (GetDB), считает результат в db.debug, чтобы это было видно, а не «само
-- прошло». Словарь зон собирается из самой базы: имена зон, которые уже есть
-- в записях, — единственный локальный справочник, доступный без /who.
function NspMigrateRaces(db)
    if type(db) ~= "table" or db.migRaces == 2 then return end
    local zones = NspZoneNameSet(db)
    for _, p in pairs(db.players) do
        if type(p) == "table" and type(p.zone) == "string"
            and p.zone ~= "" and p.zone ~= "?" then
            zones[p.zone] = true
        end
    end
    local junk, canonical = 0, 0
    for _, p in pairs(db.players) do
        if type(p) == "table" and p.race ~= nil then
            local fixed = NspNormalizeRace(db, p.race, p.source == "peer")
            if fixed ~= p.race then
                if fixed == "?" then junk = junk + 1 else canonical = canonical + 1 end
                p.race = (fixed ~= "?") and fixed or nil
            end
        end
    end
    db.migRaces = 2
    if junk > 0 or canonical > 0 then
        db.debug.raceJunkCleared = junk
        db.debug.raceCanonicalised = canonical
        R(("race migration: %d junk cleared, %d canonicalised"):format(junk, canonical))
    end
end

-- ── Миграция записей без мира (22.11.2026) ─────────────────────────────────
-- GetRealmName() в клиенте Forever иногда возвращает "" — и `x or fallback`,
-- потому что пустая строка в Lua истинна, оставлял realm="". Такие записи
-- получили ключ "Имя-" (живой SV: 729 штук, у 54 имён был дубль с настоящим
-- миром) и, что хуже, снапшоты экипировки уходили в канал пакетами
-- "G7;f;;Имя;…", которые отбивал каждый получатель.
--
-- Миграция одноразовая (флаг db.realmFixed) и НЕ выдумывает мир: если клиент и
-- SavedVariables не дают непустого имени мира, записи остаются как есть.
-- Глобальная функция, а не local: главный чанк стоит у потолка Lua 5.1 в 200
-- локалах (замер: 195).
function NspMigrateRealms(db)
    if type(db) ~= "table" or db.realmFixed then return end
    local r = GetRealmName and GetRealmName() or nil
    if type(r) ~= "string" or r == "" then r = db.realm end
    if type(r) ~= "string" or r == "" or r == "?" then return end
    if type(db.players) ~= "table" then return end
    db.realmFixed = true

    local out, fixed, merged = {}, 0, 0
    for k, p in pairs(db.players) do
        if type(p) == "table" and type(p.name) == "string" and p.name ~= "" then
            local pr = p.realm
            if type(pr) ~= "string" or pr == "" or pr == "?" then
                p.realm = r
                fixed = fixed + 1
            end
            local nk = p.name .. "-" .. p.realm
            local ex = out[nk]
            if ex then
                -- Тот же игрок уже есть под правильным ключом: сливаем, не теряя
                -- ни встреч, ни снимков. Счётчик встреч складываем, границы
                -- времени берём крайние, пустые поля заполняем.
                ex.count = (ex.count or 0) + (p.count or 0)
                local f1, f2 = tonumber(ex.firstSeen), tonumber(p.firstSeen)
                if f2 and f2 > 0 and (not f1 or f1 <= 0 or f2 < f1) then ex.firstSeen = f2 end
                local l1, l2 = tonumber(ex.lastSeen), tonumber(p.lastSeen)
                if l2 and l2 > 0 and (not l1 or l2 > l1) then ex.lastSeen = l2 end
                for _, f in ipairs({"class", "race", "faction", "zone",
                        "zoneId", "guid", "x", "y", "peerAt", "peerFrom", "peerRealm"}) do
                    if (ex[f] == nil or ex[f] == "") and p[f] ~= nil and p[f] ~= "" then
                        ex[f] = p[f]
                    end
                end
                -- Снимок экипировки: берём более свежий из двух.
                local g1, g2 = ex.gear, p.gear
                if type(g2) == "table" and (type(g1) ~= "table"
                    or (tonumber(g2.at) or 0) > (tonumber(g1.at) or 0)) then
                    ex.gear = g2
                end
                merged = merged + 1
            else
                out[nk] = p
            end
        elseif type(p) == "table" then
            db.debug.realmMigDropped = (db.debug.realmMigDropped or 0) + 1
        end
    end
    db.players = out
    if fixed > 0 or merged > 0 then
        db.debug.realmMigFixed = fixed
        db.debug.realmMigMerged = merged
        R(("realm migration: %d records got %s, %d merged"):format(fixed, r, merged))
    end
end

-- ── Мир "?" дозаполняется первым же новым данным об игроке (04.12.2026) ──────
-- Записи канала, у которых отправитель не назвал свой мир, лежат под ключом
-- «Имя-?» (живой SV 04.12: 2245 записей, 21% базы, 1433 из них — за один день).
-- Прежние миграции их НЕ трогают намеренно: "?" у такой записи — мир ДРУГОГО
-- игрока, и подставлять туда свой значит приписать чужому чужой реалм.
-- Но когда по ТОМУ ЖЕ игроку приходит любое новое наблюдение с настоящим миром
-- (наша встреча, /who, чат, пакет пира), вопрос снимается: запись переезжает
-- под ключ «Имя-Мир» вместе со счётчиком встреч и снимком экипировки, а
-- «Имя-?» удаляется. Иначе они жили бы как два разных игрока, и выгрузка
-- показывала бы ту из них, у которой мира нет.
-- Возврат: 1 — запись была и переехала, 0 — переезжать нечего.
function NspFillUnknownRealm(db, name, realm)
    if type(db) ~= "table" or type(db.players) ~= "table" then return 0 end
    if type(name) ~= "string" or name == "" then return 0 end
    if type(realm) ~= "string" or realm == "" or realm == "?" then return 0 end
    local qk = name .. "-?"
    local old = db.players[qk]
    if type(old) ~= "table" then return 0 end
    local nk = name .. "-" .. realm
    if nk == qk then return 0 end
    local keep = db.players[nk]
    if type(keep) == "table" then
        -- Обе записи об одном игроке: счётчик встреч складываем, границы времени
        -- берём крайние, пустые поля добиваем (та же логика, что в миграции
        -- миров), снимок экипировки — более свежий.
        keep.count = (tonumber(keep.count or 0) or 0) + (tonumber(old.count or 0) or 0)
        local f1, f2 = tonumber(keep.firstSeen or 0) or 0, tonumber(old.firstSeen or 0) or 0
        if f2 > 0 and (f1 <= 0 or f2 < f1) then keep.firstSeen = f2 end
        local l1, l2 = tonumber(keep.lastSeen or 0) or 0, tonumber(old.lastSeen or 0) or 0
        if l2 > l1 then keep.lastSeen = l2 end
        for _, f in ipairs({ "class", "level", "race", "faction", "sex", "zone",
                "zoneId", "guid", "peerAt", "peerRealm", "peerFrom", "peerFlags" }) do
            local v = old[f]
            if (keep[f] == nil or keep[f] == "" or keep[f] == false)
                and v ~= nil and v ~= "" and v ~= false then
                keep[f] = v
            end
        end
        local g1, g2 = keep.gear, old.gear
        if type(g2) == "table" and (type(g1) ~= "table"
            or (tonumber(g2.at or 0) or 0) > (tonumber(g1.at or 0) or 0)) then
            keep.gear = g2
        end
        db.players[qk] = nil
    else
        -- Новой записи ещё нет: не сливаем, а ПЕРЕНОСИМ старую под верный ключ.
        keep = old
        keep.realm = realm
        db.players[qk] = nil
        db.players[nk] = keep
    end
    -- Кольцо вытеснения ссылается на КЛЮЧИ: без переноса снимок «переехавшей»
    -- записи не вытеснялся бы никогда (файл растёт), а старый ключ висел бы.
    if type(db.gearRing) == "table" then
        for i = 1, #db.gearRing do
            if db.gearRing[i] == qk then db.gearRing[i] = nk end
        end
    end
    db.debug = db.debug or {}
    db.debug.realmFilled = (tonumber(db.debug.realmFilled) or 0) + 1
    -- Буфер окна держит ключи и ссылки на записи: после переезда перестроим его
    -- на следующем показе, иначе в списке останутся два ключа одного игрока.
    if NspRecentInvalidate then pcall(NspRecentInvalidate) end
    return 1
end

-- ── Реалм игрока: определение, установка, переиндексация (30.11.2026) ────────
-- Живой SV показал: 5552 записи из 10142 лежали с realm="?" — ВСЕ свои встречи
-- (unit/guild/chat) и 4271 запись из канала. Причина одна: GetRealmName() в
-- клиенте Forever возвращает "" всегда, поэтому db.realm не появлялся ни за одну
-- сессию, а PlayerRealm() честно отдавал "?".
--
-- Правила, которые здесь закреплены:
--   * мир НЕЛЬЗЯ выдумывать: ключ записи — "Имя-Реалм", и подставленный наугад
--     мир создаёт дубли и портит выгрузку на сайт;
--   * автоопределение принимается, ТОЛЬКО если ответ клиента совпал с именем
--     мира из снимка сайта (NearbySpy_Data.games[game].realms) — это проверка,
--     а не догадка;
--   * если клиент молчит (наш случай), игрок называет мир один раз:
--     `/nspy realm` печатает список, `/nspy realm 3` выбирает;
--   * переписываются только записи СВОИХ источников. У записей канала "?"
--     означает мир ДРУГОГО игрока — трогать их значит приписать чужому миру.
NSP_KNOWN_REALMS = nil

function NspKnownRealms()
    -- Миры из снимка сайта: тот же список, что видит игрок на foragerstats.
    if NSP_KNOWN_REALMS then return NSP_KNOWN_REALMS end
    local out = {}
    local data = rawget(_G, "NearbySpyData")
    if type(data) == "table" and type(data.games) == "table" then
        local okDb, db = pcall(GetDB)
        local game = (okDb and type(db) == "table" and db.game) or "forever"
        local g = data.games[game]
        if type(g) == "table" and type(g.realms) == "table" then
            for name in pairs(g.realms) do
                if type(name) == "string" and name ~= "" then out[#out + 1] = name end
            end
        end
    end
    table.sort(out)
    -- ⚠️ Пустой список НЕ кэшируем (30.11.2026 — из-за этого автодетект молчал).
    -- Аддон данных грузится ПОЗЖЕ: имена «NearbySpy» и «NearbySpy_Data» сортируются
    -- так, что короткое имя идёт первым, поэтому на ADDON_LOADED снимка в _G ещё
    -- нет. Закэшировав пустоту, мы навсегда лишали автодетект списка миров —
    -- NspAutoRealm сравнивает найденное имя с этим списком и без него возвращает
    -- nil, даже когда клиент честно отдаёт мир.
    if #out > 0 then NSP_KNOWN_REALMS = out end
    return out
end

function NspIsKnownRealm(name)
    if type(name) ~= "string" or name == "" then return false end
    for _, r in ipairs(NspKnownRealms()) do
        if r == name then return true end
    end
    return false
end

-- Что ФАКТИЧЕСКИ отдают клиентские API про мир, регион и тип PvP.
-- Возвращает список пар {api, значение}; значение уже строкой — так его печатают
-- и так пишут в SV.
--
-- Зачем так широко (30.11.2026): дамп API клиента (272 пространства, 4950
-- функций) показал, что прямого «тип реалма» в нём НЕТ — есть только
-- C_PvP.GetZonePVPInfo, C_PvP.IsPVPMap, C_PvP.IsWarMode* и
-- C_AutoComplete.GetAutoCompleteRealms. Значит PvE/PvP выводится из признаков
-- зоны и флага игрока, а не читается готовым. Каждый кандидат вызывается ПОД
-- pcall: в этом билде часть имён существует как заглушка, а часть отсутствует.
function NspRealmProbe()
    local out = {}
    local function add(label, fn)
        local ok, a, b, c = pcall(fn)
        local value
        if not ok then
            value = "error: " .. tostring(a)
        elseif type(a) == "table" then
            local parts = {}
            local n = 0
            for i, x in ipairs(a) do parts[i] = tostring(x); n = i end
            value = (n > 0) and ("{" .. table.concat(parts, ", ") .. "}") or "{}"
        elseif a == nil and b ~= nil then
            value = "nil, " .. tostring(b) .. (c ~= nil and (", " .. tostring(c)) or "")
        elseif b ~= nil then
            value = tostring(a) .. ", " .. tostring(b) .. (c ~= nil and (", " .. tostring(c)) or "")
        else
            value = string.format("%q", tostring(a))
        end
        out[#out + 1] = { label, value }
    end

    -- 1. Имя мира: четыре дороги, все пустые в этом билде (проверено 30.11).
    add("GetRealmName", function() return GetRealmName() end)
    add("GetNormalizedRealmName", function() return GetNormalizedRealmName() end)
    add("GetPlayerInfoByGUID", function()
        local _, _, _, _, _, _, realm = GetPlayerInfoByGUID(UnitGUID("player"))
        return realm
    end)
    add("C_AutoComplete.GetAutoCompleteRealms", function()
        return C_AutoComplete and C_AutoComplete.GetAutoCompleteRealms
            and C_AutoComplete.GetAutoCompleteRealms() or "no api"
    end)

    -- 2. Тип PvP: свойство ЗОНЫ, а не реалма. На PvP-реалме в спорной зоне флаг
    --    PvP держится включённым постоянно, на PvE — только по /pvp.
    add("C_PvP.GetZonePVPInfo", function()
        return C_PvP and C_PvP.GetZonePVPInfo and C_PvP.GetZonePVPInfo() or "no api"
    end)
    add("C_PvP.IsPVPMap", function()
        return C_PvP and C_PvP.IsPVPMap and C_PvP.IsPVPMap() or "no api"
    end)
    add("C_PvP.IsWarModeFeatureEnabled", function()
        return C_PvP and C_PvP.IsWarModeFeatureEnabled and C_PvP.IsWarModeFeatureEnabled() or "no api"
    end)
    add("C_PvP.IsWarModeActive", function()
        return C_PvP and C_PvP.IsWarModeActive and C_PvP.IsWarModeActive() or "no api"
    end)
    add("C_PvP.IsWarModeDesired", function()
        return C_PvP and C_PvP.IsWarModeDesired and C_PvP.IsWarModeDesired() or "no api"
    end)

    -- 3. Флаг PvP самого игрока: главный признак при отсутствии готового типа.
    --    В этом билде часть имён может отсутствовать — проверяем существование,
    --    иначе probe печатает "attempt to call a nil value" вместо ответа.
    local function callv(name, ...)
        local fn = rawget(_G, name)
        if type(fn) ~= "function" then return "no api" end
        local ok, a = pcall(fn, ...)
        if not ok then return "error: " .. tostring(a) end
        return a
    end
    add("UnitIsPVP", function() return callv("UnitIsPVP", "player") end)
    add("UnitIsPVPFreeForAll", function() return callv("UnitIsPVPFreeForAll", "player") end)
    add("GetPVPDesired", function() return callv("GetPVPDesired") end)
    add("IsPVPTimerRunning", function() return callv("IsPVPTimerRunning") end)
    add("GetPVPTimer", function() return callv("GetPVPTimer") end)

    -- 4. Где мы вообще: тип инстанса и тип карты. Вне инстанса и вне столицы
    --    признак флага PvP осмыслен; в санктуарии — нет.
    add("GetInstanceInfo", function() return GetInstanceInfo() end)
    add("C_Map.GetMapInfo", function()
        local id = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
        if not id then return "no map" end
        local info = C_Map.GetMapInfo(id)
        if type(info) ~= "table" then return tostring(id) end
        return table.concat({ tostring(id), tostring(info.mapType), tostring(info.name) }, ", ")
    end)
    add("UnitFactionGroup", function() return UnitFactionGroup("player") end)
    add("GetCVar portal", function() return GetCVar("portal") end)

    -- 5. Остальные кандидаты (30.11.2026, второй заход). Порядок — по убыванию
    --    надежды: сначала то, что знает про СВОЙ аккаунт, потом гильдия, потом
    --    переменные клиента. Значение принимается только если совпало с именем
    --    мира из снимка сайта, поэтому мусор здесь безопасен.
    local function dumpTable(t, limit)
        if type(t) ~= "table" then return tostring(t) end
        local keys = {}
        for k in pairs(t) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local parts = {}
        -- limit = 0 печатает ВСЕ ключи. Обрезка уже стоила раунда: у записи
        -- аккаунта Battle.net `hasRealmInfo = true` стоял последним из 12
        -- показанных ключей, а поля мира оказались за обрезом.
        local n = (limit and limit > 0) and math.min(#keys, limit) or #keys
        for i = 1, n do
            local k = keys[i]
            local v = t[k]
            if type(v) ~= "table" then
                parts[#parts + 1] = tostring(k) .. "=" .. tostring(v)
            else
                parts[#parts + 1] = tostring(k) .. "=<table>"
            end
        end
        if #keys > n then parts[#parts + 1] = "…+" .. (#keys - n) end
        return "{" .. table.concat(parts, ", ") .. "}"
    end

    -- Battle.net: у своего персонажа есть запись аккаунта, и в ней бывает
    -- normalizedRealmName / realmName. Это самый прямой путь, если он живой.
    add("C_BattleNet.GetAccountInfoByGUID(self)", function()
        if not (C_BattleNet and C_BattleNet.GetAccountInfoByGUID) then return "no api" end
        return dumpTable(C_BattleNet.GetAccountInfoByGUID(UnitGUID("player")))
    end)
    add("C_BattleNet.GetGameAccountInfoByGUID(self)", function()
        if not (C_BattleNet and C_BattleNet.GetGameAccountInfoByGUID) then return "no api" end
        return dumpTable(C_BattleNet.GetGameAccountInfoByGUID(UnitGUID("player")))
    end)
    add("BNGetInfo", function()
        if type(BNGetInfo) ~= "function" then return "no api" end
        return BNGetInfo()
    end)

    -- Гильдия: у ростера и GetGuildInfo бывает поле мира (кросс-реалмовые гильдии).
    add("GetGuildInfo(player)", function()
        if type(GetGuildInfo) ~= "function" then return "no api" end
        return GetGuildInfo("player")
    end)
    add("GetGuildRosterInfo(1)", function()
        if type(GetGuildRosterInfo) ~= "function" or not IsInGuild or not IsInGuild() then
            return "no api / not in guild"
        end
        return GetGuildRosterInfo(1)
    end)

    -- Клуб (гильдия как community): в GetClubInfo бывает memberCount и имя, но
    -- проверяем и вложенные таблицы — вдруг там есть мир.
    add("C_Club.GetClubInfo(guild)", function()
        if not (C_Club and C_Club.GetGuildClubId and C_Club.GetClubInfo) then return "no api" end
        local id = C_Club.GetGuildClubId()
        if not id then return "no guild" end
        return dumpTable(C_Club.GetClubInfo(id))
    end)

    -- Переменные клиента: имя мира иногда лежит в CVar (portal уже дал "EU").
    add("C_CVar realmName/lastRealm/cluster", function()
        if not (C_CVar and C_CVar.GetCVarInfo) then
            if not (C_CVar and C_CVar.GetCVar) then return "no api" end
        end
        local out = {}
        for _, name in ipairs({ "realmName", "lastRealm", "clusterName",
                "agentUID", "realmList", "battleNetRealm" }) do
            local v
            if C_CVar.GetCVarInfo then
                local info = C_CVar.GetCVarInfo(name)
                v = type(info) == "table" and info.value or nil
            end
            if v == nil and C_CVar.GetCVar then v = C_CVar.GetCVar(name) end
            out[#out + 1] = name .. "=" .. tostring(v)
        end
        return table.concat(out, ", ")
    end)

    -- Каналы: у кросс-реалмовых каналов имя иногда содержит мир.
    add("GetChannelList", function()
        if type(GetChannelList) ~= "function" then return "no api" end
        local ok, list = pcall(GetChannelList)
        if not ok or type(list) ~= "table" then return "no list" end
        local out = {}
        for i = 1, math.min(#list, 8) do out[#out + 1] = tostring(list[i]) end
        return "{" .. table.concat(out, " | ") .. "}"
    end)

    -- Юниты вокруг: у ДРУГОГО игрока мир бывает вторым возвратом UnitName /
    -- UnitFullName. Если хоть один чужой мир придёт — этот путь сработает и для
    -- нас, когда нас увидят чужие.
    add("UnitFullName(target/focus/mouseover)", function()
        local out = {}
        for _, u in ipairs({ "target", "focus", "mouseover" }) do
            local ok, n, r = pcall(UnitFullName, u)
            if ok and n and not UnitIsUnit(u, "player") then
                out[#out + 1] = u .. "=" .. tostring(n) .. "/" .. tostring(r)
            end
        end
        return (#out > 0) and table.concat(out, "; ") or "no unit"
    end)

    -- Регион: не мир, но полезен для списка миров нужного кластера.
    add("GetCurrentRegion", function()
        if type(GetCurrentRegion) ~= "function" then return "no api" end
        return GetCurrentRegion()
    end)
    return out
end

-- PvE/PvP мира по признакам, которые есть (готового типа реалма в API нет).
-- Возвращает "pvp", "pve" или nil («не определить»).
--
-- Логика: на PvP-мире в открытом мире PvP-флаг держится включённым сам, на
-- PvE — только если игрок включил его вручную. Поэтому:
--   * в инстансе и в санктуарии/столице признак НЕ считается (там флаг гасится
--     на любом мире) → nil, а не догадка;
--   * флаг включён и мы в открытом мире → "pvp";
--   * флаг выключен → "pve" (ручной /pvp на PvE-мире даёт ложный "pvp", но
--     обратной ошибки не бывает: выключенный флаг на PvP-мире невозможен).
function NspPvpModeGuess()
    local inInstance = (GetInstanceInfo and GetInstanceInfo()) and true or false
    if inInstance then
        local _, itype = GetInstanceInfo()
        if itype and itype ~= "none" and itype ~= "" then return nil end
    end
    local zoneType
    if C_PvP and C_PvP.GetZonePVPInfo then
        local ok, a = pcall(C_PvP.GetZonePVPInfo)
        if ok then zoneType = a end
    end
    -- Санктуарий и своя столица гасят флаг на любом мире: там признак пустой.
    if zoneType == "sanctuary" or zoneType == "friendly" then return nil end
    local flag
    if type(UnitIsPVP) == "function" then
        local ok, v = pcall(UnitIsPVP, "player")
        if ok then flag = v end
    end
    if flag == nil and type(GetPVPDesired) == "function" then
        local ok, v = pcall(GetPVPDesired)
        if ok then flag = v end
    end
    if flag == nil then return nil end
    if flag then return "pvp" end
    return "pve"
end

-- Автоопределение: перебираем ВСЕ известные пути к имени мира и принимаем
-- первое значение, которое есть в списке миров снимка сайта.
--
-- Порядок (30.11.2026, по убыванию надёжности):
--   1. GetRealmName / GetNormalizedRealmName — штатные, но в Forever пусты;
--   2. GetPlayerInfoByGUID по своему GUID — в Forever отдаёт "";
--   3. запись аккаунта Battle.net по своему GUID (normalizedRealmName/realmName):
--      самый вероятный живой путь, потому что это данные АККАУНТА, а не мира;
--   4. GetGuildInfo("player") — у кросс-реалмовых гильдий бывает поле мира;
--   5. ростер гильдии: принимаем, только если ВСЕ записи согласны об одном мире
--      (гильдия одного мира) — иначе это догадка и она отбрасывается.
--
-- Проверка по списку — то, что отличает определение от догадки: пустая строка,
-- огрызок имени, мир другого кластера и мусор из таблицы отсеиваются здесь, а
-- не превращаются в ключ записи.
function NspAutoRealm()
    local known = NspKnownRealms()
    if #known == 0 then return nil end

    local function pick(v)
        if type(v) ~= "string" or v == "" then return nil end
        for _, r in ipairs(known) do
            if r == v then return v end
        end
        return nil
    end

    -- Ищем известный мир в произвольном наборе возвратов: строка, таблица с
    -- вложенной таблицей, просто несколько значений. Формат не важен, важно
    -- совпадение с именем мира.
    --
    -- ⚠️ Ключи НЕ угадываются: запись аккаунта Battle.net отдаёт
    -- `hasRealmInfo = true`, но имя поля в этой сборке неизвестно (дамп обрезался
    -- на 12 ключах, и realm-поля оказались за ним). Поэтому перебираются ВСЕ
    -- строковые значения таблицы и всех её вложенных таблиц — совпадение с
    -- именем мира из снимка и есть проверка, имя ключа не нужно.
    local function scanTable(t, depth)
        if type(t) ~= "table" or depth > 2 then return nil end
        for _, v in pairs(t) do
            local hit = pick(v)
            if hit then return hit end
        end
        for _, sub in pairs(t) do
            if type(sub) == "table" then
                local hit = scanTable(sub, depth + 1)
                if hit then return hit end
            end
        end
        return nil
    end

    local function pickAny(...)
        for i = 1, select("#", ...) do
            local v = select(i, ...)
            local hit = pick(v)
            if hit then return hit end
            if type(v) == "table" then
                hit = scanTable(v, 1)
                if hit then return hit end
            end
        end
        return nil
    end

    -- Пробуем вызов и ищем мир во ВСЕХ его возвратах. Пять значений — мало:
    -- у GetPlayerInfoByGUID мир бывает седьмым, у ростера — пятнадцатым.
    local function try(fn)
        local packed = { pcall(fn) }
        if not packed[1] then return nil end
        return pickAny(unpack(packed, 2, 16))
    end

    -- hit объявляется здесь: подсказка из файла проверяется ПОСЛЕ живых API.
    local hit

    -- 1. Карта «id мира -> имя» (30.11.2026) — самое надёжное. Имя пришло от
    -- клиента, который свой мир знает, и сверено со списком миров снимка. Работает
    -- и там, где клиент имя не отдаёт вообще: свой мир ищется по id из своего
    -- GUID, а GUID есть всегда.
    hit = try(function()
        local okD, db = pcall(GetDB)
        if not okD or type(db) ~= "table" then return nil end
        return NspRealmFromMap(db)
    end)
    if hit then return hit end

    -- SelectedRealmName и GetNameAndServerNameFromGUID (30.11.2026) — найдены
    -- полным инвентарём клиентского API (11 167 имён в 274 пространствах, снят
    -- зондом NspApiList). Оба чистые геттеры: первый читает выбранный мир,
    -- второй разбирает GUID на имя и мир. Проверены в игре отдельным зондом.
    hit = try(function() return SelectedRealmName() end)
    if hit then return hit end
    hit = try(function()
        if type(GetNameAndServerNameFromGUID) ~= "function" then return nil end
        return unpack({ GetNameAndServerNameFromGUID(UnitGUID("player")) }, 2, 4)
    end)
    if hit then return hit end
    hit = try(function() return GetRealmName() end)
    if hit then return hit end
    hit = try(function() return GetNormalizedRealmName() end)
    if hit then return hit end
    hit = try(function()
        -- Порядок возвратов GetPlayerInfoByGUID в разных сборках разный (мир то
        -- 7-й, то 8-й), поэтому ищем совпадение по всем возвратам, а не по номеру.
        local packed = { GetPlayerInfoByGUID(UnitGUID("player")) }
        return unpack(packed, 2, 12)
    end)
    if hit then return hit end
    hit = try(function()
        if not (C_BattleNet and C_BattleNet.GetAccountInfoByGUID) then return nil end
        return C_BattleNet.GetAccountInfoByGUID(UnitGUID("player"))
    end)
    if hit then return hit end
    hit = try(function()
        if not (C_BattleNet and C_BattleNet.GetGameAccountInfoByGUID) then return nil end
        return C_BattleNet.GetGameAccountInfoByGUID(UnitGUID("player"))
    end)
    if hit then return hit end
    -- Данные персонажа: на retail несут name/race/class, а в некоторых сборках и
    -- поле мира. Дешёвый локальный геттер, поэтому пробуем.
    hit = try(function()
        if not (C_PlayerInfo and C_PlayerInfo.GetPlayerCharacterData) then return nil end
        return C_PlayerInfo.GetPlayerCharacterData(UnitGUID("player"))
    end)
    if hit then return hit end
    hit = try(function()
        if type(GetGuildInfo) ~= "function" then return nil end
        return GetGuildInfo("player")
    end)
    if hit then return hit end

    -- Ростер гильдии: принимаем только единогласное мнение. Кросс-реалмовая
    -- гильдия даст несколько миров, и тогда ответа нет — это не ошибка.
    local okR, rosterRealm = pcall(function()
        if type(GetGuildRosterInfo) ~= "function" then return nil end
        if type(IsInGuild) == "function" and not IsInGuild() then return nil end
        local num = (type(GetNumGuildMembers) == "function" and GetNumGuildMembers()) or 0
        local seen, agreed
        for i = 1, math.min(num, 100) do
            -- Собираем ВСЕ возвраты ростера в таблицу: имени мира у него быть
            -- 15-м, и брать только первые пять — значит не увидеть его вовсе.
            local packed = { pcall(GetGuildRosterInfo, i) }
            if packed[1] then
                local r = pickAny(unpack(packed, 2, 20))
                if r then
                    if seen and r ~= seen then agreed = false end
                    seen = seen or r
                    if agreed == false then return nil end
                end
            end
        end
        return agreed == false and nil or seen
    end)
    if okR and rosterRealm then return rosterRealm end
    return nil
end

-- Тип правил из ИМЕНИ мира: "CAMWOW EU5 Realm 1 PvE" -> "PvE", "... PvP" -> "PvP",
-- "... RP PvP" -> "RP PvP". Отдельного поля в снимке нет — сайт отдаёт только
-- total, так что имя единственный источник. Возвращает nil, если суффикса нет.
function NspRealmRules(name)
    if type(name) ~= "string" or name == "" then return nil end
    if name:match("RP%s+[Pp][Vv][Pp]") then return "RP PvP" end
    local rules = name:match("([Pp][Vv][Ee])%s*$")
    if rules then return "PvE" end
    rules = name:match("([Pp][Vv][Pp])%s*$")
    if rules then return "PvP" end
    return nil
end

-- Повторные попытки автоопределения (30.11.2026).
--
-- Замер: на входе мир не нашёлся, хотя зонд через 6 минут видел
-- C_BattleNet.GetGameAccountInfoByGUID со `hasRealmInfo = true` — то есть данные
-- Battle.net приходят АСИНХРОННО, уже после PLAYER_LOGIN. Один вызов на входе
-- почти всегда видит пустую запись.
--
-- Поэтому после входа делается несколько попыток с нарастающей паузой; каждая
-- останавливается, как только мир найден. Найденный мир сразу применяется через
-- NspSetRealm — тем же путём, что и команда, поэтому записи "Имя-?" чинятся без
-- участия игрока.
NSP_REALM_RETRY = { 5, 15, 45, 120, 300 }

function NspRealmAutoRetry(db)
    if NSP_REALM_AUTO then return end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
    if type(db) ~= "table" or type(db.players) ~= "table" then return end
    for _, delay in ipairs(NSP_REALM_RETRY) do
        C_Timer.After(delay, function()
            if NSP_REALM_AUTO then return end
            local ok, found = pcall(NspAutoRealm)
            if not ok or type(found) ~= "string" or found == "" then return end
            NSP_REALM_AUTO = found
            local okS, fixed, merged = pcall(NspSetRealm, db, found)
            db.debug = db.debug or {}
            db.debug.realmAuto = found
            db.debug.realmAutoAt = time and time() or 0
            if okS and type(P) == "function" then
                P(("realm: %s; records %d, merged %d"):format(
                    found, tonumber(fixed) or 0, tonumber(merged) or 0))
            end
            if type(NspRequestRepaint) == "function" then pcall(NspRequestRepaint) end
        end)
    end
end

-- NspSetRealm(db, name) — записать мир и переиндексировать СВОИ записи.
-- Ключ записи — "Имя-Реалм", поэтому смена мира обязана переложить записи в
-- новую таблицу: иначе под старым ключом "Имя-?" останется дубль, и одна и та же
-- встреча будет лежать двумя строками. Дубли сливаются (счётчики складываются,
-- границы времени берут крайние, пустые поля заполняются, гир — свежее).
function NspSetRealm(db, name)
    if type(db) ~= "table" or type(db.players) ~= "table" then return nil, "nodb" end
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" or #name > 60 then return nil, "bad" end
    db.realm = name
    NSP_REALM_LAST = name
    NSP_REALM_AUTO = name
    db.debug = db.debug or {}
    -- Мир в отдельный файл (30.11.2026): если база погибнет, мир останется.
    if type(NspRealmCacheWrite) == "function" then
        pcall(NspRealmCacheWrite, name,
            (type(NspMyRealmId) == "function") and NspMyRealmId() or nil)
    end
    -- Пара «id мира + имя» соседям, СРАЗУ как мир стал известен (30.11.2026).
    -- На входе в мир публикация не проходит: db.realm ещё пуст, а мир
    -- восстанавливается из кэша уже после неё. Без этого вызова пара уходила бы
    -- только по тикеру через NSP_SID_GAP = 300 с, то есть в коротком заходе не
    -- уходила ВООБЩЕ (живой SV: sidOut отсутствовал, timerTicks = 55 ≈ минута).
    if type(NspPublishRealmSid) == "function" then
        pcall(NspPublishRealmSid, db, true)
    end

    local out, fixed, merged, dropped = {}, 0, 0, 0
    for _, p in pairs(db.players) do
        if type(p) == "table" and type(p.name) == "string" and p.name ~= "" then
            -- Чужие записи (канал) не трогаем: их "?" — про другого игрока.
            if p.source ~= "peer" then
                local realm = p.realm
                if realm == "?" or realm == "" or realm == nil or realm == false then
                    p.realm = name
                    fixed = fixed + 1
                end
            end
            local nk = p.name .. "-" .. tostring(p.realm or "")
            local ex = out[nk]
            if ex then
                ex.count = (tonumber(ex.count) or 0) + (tonumber(p.count) or 0)
                local f1, f2 = tonumber(ex.firstSeen) or 0, tonumber(p.firstSeen) or 0
                if f2 > 0 and (f1 <= 0 or f2 < f1) then ex.firstSeen = f2 end
                local l1, l2 = tonumber(ex.lastSeen) or 0, tonumber(p.lastSeen) or 0
                if l2 > l1 then ex.lastSeen = l2 end
                -- Дозаполняем пустые поля. level здесь обязателен: дубль без
                -- уровня иначе «съедал» известный уровень второй записи, и
                -- игрок в списке оставался без уровня навсегда.
                for _, f in ipairs({ "class", "level", "race", "faction", "sex",
                        "zone", "zoneId", "guid", "x", "y",
                        "peerAt", "peerFrom", "peerRealm", "peerFlags" }) do
                    if (ex[f] == nil or ex[f] == "" or ex[f] == false)
                        and p[f] ~= nil and p[f] ~= "" and p[f] ~= false then
                        ex[f] = p[f]
                    end
                end
                local g1, g2 = ex.gear, p.gear
                if type(g2) == "table" and (type(g1) ~= "table"
                    or (tonumber(g2.at) or 0) > (tonumber(g1.at) or 0)) then
                    ex.gear = g2
                end
                merged = merged + 1
            else
                out[nk] = p
            end
        else
            dropped = dropped + 1
        end
    end
    db.players = out
    -- Экипировка и буфер окна держат ключи записей: после переиндексации они
    -- указывают в пустоту и превращаются в висячие ссылки.
    if type(db.gearRing) == "table" then
        local alive = {}
        for _, key in ipairs(db.gearRing) do
            if out[key] then alive[#alive + 1] = key end
        end
        db.gearRing = alive
    end
    if type(NspRecentInvalidate) == "function" then pcall(NspRecentInvalidate) end
    db.migratedNames = true      -- старая миграция имён уже не нужна и не должна сработать
    db.realmFixed = true
    db.debug.realmSet = name
    db.debug.realmSetFixed = fixed
    db.debug.realmSetMerged = merged
    if dropped > 0 then db.debug.realmSetDropped = dropped end
    return fixed, merged
end

-- ── Публикация записи о СЕБЕ (30.11.2026) ───────────────────────────────────
-- ЗАЧЕМ. Раньше в канал уходили только ВСТРЕЧЕННЫЕ игроки, поэтому аддон-юзер
-- попадал в базу лишь когда его кто-то видел. Теперь он публикует и себя —
-- данные о тех, у кого аддон установлен, собираются без личной встречи.
--
-- ВТОРАЯ ПОЛЬЗА, важнее первой: мир в такой записи АВТОРИТЕТЕН. Для чужих
-- записей realm — мир НАБЛЮДАТЕЛЯ (Record пишет PlayerRealm() того, кто записал),
-- из-за чего один персонаж лежит в базе под несколькими мирами. Здесь персонаж
-- говорит сам за себя, и его мир попадает к получателю правильным.
--
-- Ограничение: без известного мира публиковать нечего (пустой мир получатель
-- отбивает). Поэтому сначала работает кэш мира, потом публикация.
NSP_SELF_GAP = 1800   -- раз в 30 минут: чаще незачем, зона и уровень меняются реже

-- Собрать запись о себе. nil, если данных не хватает (нет имени/мира/класса) —
-- лучше промолчать, чем отправить мусор, который получатель отобьёт.
function NspSelfData(db)
    if type(db) ~= "table" then return nil end
    local okN, name, surname = pcall(UnitName, "player")
    if not okN or type(name) ~= "string" or name == "" then return nil end
    if surname and surname ~= "" then name = name .. " " .. surname end
    local realm = (type(PlayerRealm) == "function") and PlayerRealm() or nil
    if type(realm) ~= "string" or realm == "" or realm == "?" then return nil end
    local okC, _, classFile = pcall(UnitClass, "player")
    if not okC or type(classFile) ~= "string" or classFile == "" then return nil end
    local okL, level = pcall(UnitLevel, "player")
    level = (okL and tonumber(level)) or nil
    local okR, _, raceFile = pcall(UnitRace, "player")
    if not okR then raceFile = nil end
    -- Фракция: UnitFactionGroup, а НЕ GetFaction. GetFaction объявлена ниже по
    -- файлу как локальная, значит из этой функции не видна (лексическая область
    -- видимости), и type(GetFaction) вернул бы nil — фракция молча стала бы "?".
    local okF, fac = pcall(UnitFactionGroup, "player")
    if not okF or (fac ~= "Alliance" and fac ~= "Horde") then fac = "?" end
    return {
        -- Отдельный ключ дедупа: "self|" не совпадёт с ключом встречи, иначе
        -- запись о себе блокировала бы отправку настоящей встречи с собой.
        key = "self|" .. name,
        name = name,
        realm = realm,
        class = classFile,
        level = level,
        race = raceFile,
        faction = fac,
        zone = (type(PlayerZone) == "function") and PlayerZone() or nil,
        zoneId = (type(PlayerZoneId) == "function") and PlayerZoneId() or nil,
        selfRec = true,
    }
end

-- Поставить себя в очередь на отправку. Троттлинг: не чаще NSP_SELF_GAP, но
-- force обходит его (вход в мир, смена уровня).
function NspPublishSelf(db, force)
    if type(db) ~= "table" or db.peerEnabled == false then return false end
    local now = time()
    if not force and db.selfSentAt
        and (now - (tonumber(db.selfSentAt) or 0)) < NSP_SELF_GAP then
        return false
    end
    local data = NspSelfData(db)
    if not data or not data.level or data.level < 1 then return false end
    -- isUpdate: ключ дедупа включает уровень и зону, поэтому новое значение
    -- уйдёт, а повтор того же — нет. Иначе первая же отправка заблокировала бы
    -- все последующие до конца сессии, и рост уровня никогда бы не уехал.
    data.isUpdate = true
    local before = #peerQueue
    local okQ = pcall(QueuePeerNew, db, data)
    if not okQ or #peerQueue <= before then return false end
    db.selfSentAt = now
    db.selfSentN = (tonumber(db.selfSentN) or 0) + 1
    db.debug = db.debug or {}
    db.debug.selfOut = (tonumber(db.debug.selfOut) or 0) + 1
    return true
end

-- ── Мир в ОТДЕЛЬНОМ файле (30.11.2026) ──────────────────────────────────────
-- ЗАЧЕМ. Мир игрока хранится в db.realm, а db — это один Lua-чанк на весь файл
-- SavedVariables. 29.11.2026 база перевалила лимит Lua 5.1 (262 143 константы) и
-- файл перестал грузиться ЦЕЛИКОМ: вместе с 59 тыс. записей пропал и мир. После
-- этого восстановить его стало нечем: GetRealmName() (и все прочие API) с
-- 21-22.11.2026 возвращают пусто — это видно по базе сайта, доля записей с
-- известным миром падает 100% → 66% → 52% → 22% по мере перезапуска клиентов,
-- то есть мир у людей живёт КЭШЕМ, а не чтением.
--
-- Поэтому мир получает СВОЙ файл (## SavedVariables: NearbySpyRealmCache).
-- Он крошечный, в лимит не упрётся никогда и гибель базы его не уносит.
function NspRealmCacheRead()
    local c = rawget(_G, "NearbySpyRealmCache")
    if type(c) ~= "table" then return nil end
    local r = c.realm
    if type(r) ~= "string" or r == "" or r == "?" then return nil end
    return r
end

function NspRealmCacheWrite(realm, sid)
    if type(realm) ~= "string" or realm == "" or realm == "?" then return false end
    -- id мира нужен сайту для авторитетной пары «id + мир»; берём свой, если не
    -- передан. Функция объявлена ниже по файлу, но вызов идёт уже после загрузки.
    if not sid and type(NspMyRealmId) == "function" then sid = NspMyRealmId() end
    local c = rawget(_G, "NearbySpyRealmCache")
    if type(c) ~= "table" then
        c = {}
        rawset(_G, "NearbySpyRealmCache", c)
    end
    if c.realm == realm and (sid == nil or c.sid == sid) then return false end
    c.realm = realm
    if sid then c.sid = sid end
    c.at = time()
    return true
end

-- Перенос мира из базы в отдельный кэш и обратно: на первом запуске кэша ещё
-- нет, а мир в db уже лежит (у тех, кто базу не терял).
function NspRealmCacheSync(db)
    if type(db) ~= "table" then return nil end
    local cached = NspRealmCacheRead()
    local inDb = db.realm
    inDb = (type(inDb) == "string" and inDb ~= "" and inDb ~= "?") and inDb or nil
    if cached and not inDb then
        -- Кэш есть, база пустая (как раз наш случай 30.11.2026): возвращаем мир
        -- в базу и СРАЗУ переиндексируем записи с "?", иначе автоопределение
        -- починит только новые встречи, а старые останутся без мира навсегда.
        db.realm = cached
        NSP_REALM_LAST = cached
        if db.realmFixed ~= true and type(NspSetRealm) == "function" then
            pcall(NspSetRealm, db, cached)
        end
        -- Пара «id мира + имя» сразу после восстановления (30.11.2026). Публикация
        -- на входе идёт ДО этого места, когда db.realm ещё пуст, и без этого
        -- вызова пара уходила бы только по тикеру через 300 с — в коротком
        -- заходе не уходила вовсе (живой SV: sidOut отсутствовал).
        if type(NspPublishRealmSid) == "function" then
            pcall(NspPublishRealmSid, db, true)
        end
        return cached
    end
    if inDb and not cached then
        NspRealmCacheWrite(inDb, (type(NspMyRealmId) == "function") and NspMyRealmId() or nil)
    end
    return cached or inDb
end

-- ── Карта «id мира -> имя мира» (30.11.2026) ────────────────────────────────
-- ЗАЧЕМ. Клиент отдаёт имя мира ТОЛЬКО для чужих игроков: второй возврат
-- UnitName заполнен, когда игрок из другого мира, а для своего мира пусто — как
-- и GetRealmName, SelectedRealmName, GetNameAndServerNameFromGUID и GetRealmID
-- (проверено полным инвентарём API: 11 167 имён в 274 пространствах, плюс
-- адресные вызовы в живом клиенте).
--
-- НО GUID персонажа ВСЕГДА содержит id своего мира: "Player-6855-00AB48A0" ->
-- 6855. Значит мир узнаётся косвенно, и это работает у каждого:
--   • клиент, который свой мир знает, публикует пару «id ; имя» в канал аддона;
--   • остальные складывают пары в db.realmBySid и находят свой мир по своему id.
-- Канал общий на кластер, поэтому карта наполняется всеми мирами сразу, и мирам,
-- где имя недоступно, оно приходит от соседей. Без команд игроку и без файлов.
function NspRealmId(guid)
    if type(guid) ~= "string" then return nil end
    return guid:match("^Player%-(%d+)%-")
end

function NspMyRealmId()
    if type(UnitGUID) ~= "function" then return nil end
    local ok, guid = pcall(UnitGUID, "player")
    if not ok then return nil end
    return NspRealmId(guid)
end

-- Имя мира из списка снимка. Карту наполняют чужие клиенты, и опечатка соседа
-- не должна разъехаться по нашей базе: принимаем только настоящее имя мира.
-- Пустой список (снимок ещё не загружен) проверку не отменяет — он означает
-- «сверить не с чем», а не «любое имя годится».
function NspRealmKnown(name)
    if type(name) ~= "string" or name == "" or #name > 100 then return false end
    local known = (type(NspKnownRealms) == "function") and NspKnownRealms() or nil
    if type(known) ~= "table" or #known == 0 then return true end
    for i = 1, #known do
        if known[i] == name then return true end
    end
    return false
end

-- Свой мир из карты. nil, пока никто не поделился.
-- Источников два, в порядке свежести: карта из SavedVariables (её пополняют
-- соседи по каналу) и карта из снимка сайта (её считает foragerstats по своим
-- данным). Снимок важнее для миров, где имя не знает НИКТО: сайт выводит его из
-- записей, присланных игроками других миров.
function NspRealmFromSnapshot()
    local data = rawget(_G, "NearbySpyData")
    if type(data) ~= "table" then return nil end
    local map = data.realmsBySid
    if type(map) ~= "table" then return nil end
    local id = NspMyRealmId()
    if not id then return nil end
    local name = map[id]
    if not NspRealmKnown(name) then return nil end
    return name
end

function NspRealmFromMap(db)
    local id = NspMyRealmId()
    if not id then return nil end
    if type(db) == "table" and type(db.realmBySid) == "table" then
        local name = db.realmBySid[id]
        if NspRealmKnown(name) then return name end
    end
    return NspRealmFromSnapshot()
end

-- Принять пару от соседа. Формат: "R1;<id мира>;<имя мира>".
function NspAcceptRealmSid(db, text)
    if type(db) ~= "table" or type(text) ~= "string" then return false end
    local sid, realm = text:match("^R1;(%d%d?%d?%d?%d?%d?%d?%d?);(.+)$")
    if not sid or not realm then return false end
    if not NspRealmKnown(realm) then return false end
    db.realmBySid = db.realmBySid or {}
    if db.realmBySid[sid] ~= realm then
        db.realmBySid[sid] = realm
        db.debug = db.debug or {}
        db.debug.sidIn = (db.debug.sidIn or 0) + 1
    end
    -- Свой id — это и есть ответ на «какой у меня мир». Применяем сразу, если
    -- мир ещё не установлен: дальше NspSetRealm сам переносит старые записи "?".
    if sid == NspMyRealmId() and (db.realm == nil or db.realm == "" or db.realm == "?") then
        if type(NspSetRealm) == "function" then
            local ok, _, _, merged = pcall(NspSetRealm, db, realm)
            if ok then
                db.debug.realmFromSid = realm
                db.debug.realmFromSidMerged = merged
            end
        end
    end
    return true
end

-- Опубликовать свой id и мир. Молчим, когда мир неизвестен: пустое имя соседям
-- бесполезно, а трафик канала ограничен сервером.
--
-- Два интервала, а не один (30.11.2026). Успешную пару повторяем редко
-- (`NSP_SID_GAP`), а НЕУДАЧНУЮ попытку — быстро (`NSP_SID_RETRY`): на входе в
-- мир канал ещё не подключён, и одиночная попытка молча пропадала. Живой SV
-- показал цену: `sidOut` отсутствовал вовсе, потому что тикер ждал 300 с, а
-- заход длился минуту. Теперь тикер частый, а решает сама функция.
NSP_SID_GAP = 300
NSP_SID_RETRY = 15
function NspPublishRealmSid(db, force)
    if type(db) ~= "table" or db.peerEnabled == false then return false end
    local sid = NspMyRealmId()
    if not sid then return false end
    local realm = db.realm
    if not NspRealmKnown(realm) then return false end
    local now = time()
    db.debug = db.debug or {}
    if not force then
        -- Успех: редкий heartbeat. Неудача: частый повтор, иначе поздний вход в
        -- канал («not allowed yet») оставлял бы пару неотправленной до 5 минут.
        local sentAt = tonumber(db.sidSentAt) or 0
        if sentAt > 0 and (now - sentAt) < NSP_SID_GAP then return false end
        local tryAt = tonumber(db.sidTryAt) or 0
        if sentAt == 0 and tryAt > 0 and (now - tryAt) < NSP_SID_RETRY then
            return false
        end
    end
    db.sidTryAt = now
    local ch
    if type(GetChannelName) == "function" and type(PeerChannelName) == "function" then
        ch = tonumber((GetChannelName(PeerChannelName())))   -- скобки: см. idNow
    end
    if not ch or ch == 0 then return false end
    local payload = "R1;" .. sid .. ";" .. realm
    if #payload > 200 then return false end
    local ok
    local api = C_ChatInfo
    if api and type(api.SendAddonMessage) == "function" then
        ok = pcall(api.SendAddonMessage, NSP_CONST.SID_PREFIX, payload, "CHANNEL", ch)
    elseif type(SendAddonMessage) == "function" then
        ok = pcall(SendAddonMessage, NSP_CONST.SID_PREFIX, payload, "CHANNEL", ch)
    end
    if ok then
        db.sidSentAt = now
        db.debug = db.debug or {}
        db.debug.sidOut = (db.debug.sidOut or 0) + 1
    end
    return ok
end


-- ── Чистка db.debug от ключей, которых код больше не пишет (23.11.2026) ─────
-- SavedVariables МЕРЖАТСЯ: ключ, записанный прошлой версией аддона, остаётся в
-- файле навсегда — удаление кода его не убирает. Живой SV держал 98 КБ debug,
-- из которых ~70 КБ — дампы снятой пробы (/nspy talex, /nspy inspecttest:
-- talentTrees, talentTruth, talentSolve, inspect, players, playerOrder), плюс
-- мусор от давно снятых фич (cv_nameplateShow*).
--
-- Миграция одноразовая по номеру версии списка (db.debugPruned): список живых
-- счётчиков со временем меняется, и поднять номер дешевле, чем заводить новую
-- функцию. Удаляется только то, что код текущей версии не пишет: любой ключ
-- вне белого списка. db.debug не содержит ничего, кроме диагностики — рабочие
-- данные (players, world, itemNames, learn) лежат в корне db и не трогаются.
--
-- Список обязан совпадать с тем, что код реально пишет: за этим следит
-- tests/test_debug_prune.py (грепает все *.lua и падает при расхождении в обе
-- стороны — новый счётчик без записи в списке и мёртвый ключ в списке).
-- Глобальная функция, а не local: главный чанк стоит у потолка Lua 5.1 в 200
-- локалах.
NSP_DEBUG_PRUNE_VERSION = 2
-- ── Разовая чистка старых записей об ошибках (04.12.2026) ────────────────────
-- `db.debug.err/errAt/errCount` — снимок ПОСЛЕДНЕЙ ошибки по каждому источнику.
-- SavedVariables его не чистит, поэтому исправленный баг висит в файле месяцами,
-- и следующая проверка SV показывает мёртвое сообщение: так 04.12 в файле жили
-- `peerStats (a nil value)` с 01.12, хотя фикс лежал в клиенте. Сброс разовый на
-- версию: новые ошибки запишутся сами, а старые не будут выдавать себя за живые.
-- Версия сброса «протухших» записей об ошибках. 2 (08.12.2026): сбрасываем и
-- errLast — он жил дольше счётчиков, и после починки бага в SV оставалась старая
-- строка (живой файл: три записи при пустом кольце и нулевых счётчиках), то есть
-- по errLast нельзя было ответить, есть ли ошибки СЕЙЧАС.
-- 3 (12.12.2026): счётчики сбрасываются после гейта CanRead — старые луты
-- (239) и записи (10) чинились кодом, но их числа продолжали висеть в SV и
-- мешали понять, есть ли ошибки в новой сборке.
NSP_ERR_RESET_VERSION = 3

function NspClearStaleErrors(db)
    if type(db) ~= "table" then return 0 end
    if (tonumber(db.errResetV) or 0) >= NSP_ERR_RESET_VERSION then return 0 end
    db.errResetV = NSP_ERR_RESET_VERSION
    if type(db.debug) == "table" then
        db.debug.err = nil
        db.debug.errAt = nil
        db.debug.errCount = nil
        db.debug.errLast = nil
        db.debug.errCleared = (tonumber(db.debug.errCleared) or 0) + 1
    end
    return 1
end

function NspPruneDebug(db)
    if type(db) ~= "table" then return end
    if db.debugPruned == NSP_DEBUG_PRUNE_VERSION then return end
    if type(db.debug) ~= "table" then
        db.debug = {}
        db.debugPruned = NSP_DEBUG_PRUNE_VERSION
        return
    end
    local keep = {
        -- transport: peer channel + chat send
        peer = true, peerJoin = true, peerDrain = true, peerGate = true,
        -- транспорт обмена (26.11.2026): каким путём ушёл пакет и
        -- зарегистрировался ли префикс аддон-сообщений. Без них «отправок нет»
        -- не отличить от «префикс не встал».
        peerTransport = true, prefix = true,
        -- блокировки за СЕССИЮ (26.11.2026), рядом с накопительными peerGate и
        -- blocked: без них вопрос «проблема сейчас или остаток прошлых сессий»
        -- не имеет ответа
        gateSession = true, blockedSession = true,
        peerSenders = true, peerSendError = true, peerCommaStripped = true,
        -- время последнего пакета от каждого отправителя (02.12.2026): по нему
        -- /nspy askall отличает «он в канале» от «был неделю назад»
        peerSeen = true,
        lastDrainWhy = true, sendRet = true, sendRetAt = true,
        -- client gate (ADDON_ACTION_BLOCKED) and throttling
        blocked = true, blockedOther = true, blockedAt = true, blockedEvent = true,
        gateWhy = true, kbLockdown = true, kbLockdownLogged = true,
        -- errors: the support entry point
        err = true, errAt = true, errCount = true, errLast = true,
        errCleared = true,
        lastErrorMsg = true, printRing = true, msgLog = true,
        -- /who: scan, throttle, gate probe
        whoResults = true, whoAdded = true, whoSoft = true, whoSample = true,
        whoSampleNoRace = true, whoThrottled = true,         -- /who текстом в чате: серия пробы, её вердикт и кольцо строк
        -- /who по клику в мире (hardware-событие): серия и вердикт
        -- показывать ли окно поиска при маршруте hw ("off"/"on"/"failed")
        -- сколько раз перехвачен показ окна поиска и когда последний раз
        -- какие hardware-события доходят до аддона (left/right/wheel_up/…)

        -- замеры перерисовки окна: сколько стоит одно обновление и его части
        winMs = true, winMsMax = true, winN = true, winSum = true, winSlow = true,
        winSkip = true,
        -- геометрия оболочки (страница/сайдбар/контент) — для разбора «контент
        -- вне рамки» без скриншота и без копирования вывода из чата
        shellGeom = true, shellGeomAt = true,
        winListMs = true, winListN = true,
        winTabMs = true, winFilter = true, winShown = true,
        -- геометрия первого/последнего рендера списка (08.12.2026)
        listFirst = true, listLast = true,
        -- диагностика приёма из канала (12.12.2026): имена каналов, пришедшие в
        -- событии, чтобы отличить «в наш канал не пишут» от «имя не совпало»
        chanNames = true, chanRingN = true,
        -- самопроверка приёма: "ok <ms>", "sent …" или "NO ECHO"
        selfProbe = true, chanVis = true,
        -- auction probe (21.12.2026, branch wip/ah-auction): inventory dump,
        -- GetNumReplicateItems growth, first rows; ahBrowse — passive count of
        -- auction house search pages the player opened; ahGetAllAt — last
        -- ReplicateItems call (15 min cooldown)
        ahProbe = true, ahBrowse = true, ahGetAllAt = true,
        -- проба игрового календаря (25.12.2026): C_Calendar → даты событий /ah
        calProbe = true,
        -- foreign-aura probe (22.12.2026): /nspy aura <1..5> ring
        aura2 = true,
        -- служебное hello (21.12.2026): своя версия в nspyexch при входе и
        -- услышанные версии других (H;<версия>)
        helloOut = true, helloAt = true, helloCode = true, helloLast = true,
        helloVia = true, peerVersions = true,
        peerThrottle = true,
        joinWhy = true, joinAt = true, peerSendCode = true,
        -- passive inspects and gear snapshots
        inspectQueue = true, inspectTotal = true, gearSample = true,
        -- обратная миграция кольца вытеснения (25.11.2026): сколько снимков
        -- было ВНЕ gearRing и потому не вытеснялось никогда
        ringBackfilled = true,
        -- дозаполнение мира "?" новыми данными об игроке (04.12.2026): сколько
        -- записей «Имя-?» переехало под настоящий мир
        realmFilled = true,
        -- session/digest counters
        ticks = true, lastTickAt = true, lastPlayers = true, lastPlates = true,
        addedEvents = true, src = true,
        -- world data (vendors, fish, guild roster) and zone dictionary
        vendorsDropped = true, fishDropped = true, guildAdded = true,
        dropsDropped = true, craftsScanned = true,
        cardOpens = true, cardCloses = true, cardDress = true,
        guildOnline = true, guildSeen = true, zoneMap = true,
        itemNamesRun = true, itemStatsKeys = true, scanErr = true, scanErrLast = true,
        -- one-time migrations and their counters
        migrationDropped = true, realmMigFixed = true, realmMigMerged = true,
        realmMigDropped = true, raceCanonicalised = true, raceJunkCleared = true,
        raceSamples = true, raceEmpty = true, raceUnresolved = true,
        -- переходный механизм досстановления zoneId по имени зоны (24.11.2026):
        -- счётчик показывает, что механизм ещё нужен; когда рост прекратится —
        -- его пора убирать (см. NspResolveZoneId)
        zoneResolved = true,
        -- разовый проход «zoneId по тексту зоны» и след снятой API-пробы
        -- (25.11.2026): счётчики исправленных/досстановленных id, отметка о
        -- вычистке probe
        zoneIdFixed = true, zoneIdAdded = true, probePruned = true,
        cvarErr = true, hardcoreDeathCount = true, hardcoreDeathSamples = true,
        pruned = true, prunedAt = true,
        -- потолок записей (30.11.2026): сколько вытеснено за всё время и когда
        -- последний раз — без этих двух ключей счётчик исчезал бы на входе
        evicted = true, evictedAt = true,
        -- мир игрока (30.11.2026): какой мир записан и сколько записей он
        -- переиндексировал. Без этих ключей единственный след настройки
        -- (/nspy realm) исчезал бы при следующем входе.
        realmAuto = true, realmAutoAt = true,
        realmFromSid = true, realmFromSidMerged = true, sidIn = true, sidOut = true,
        realmFromSnapshot = true, selfOut = true,
        realmSet = true, realmSetFixed = true, realmSetMerged = true, realmSetDropped = true,
        -- this migration's own bookkeeping
        debugPrunedCount = true, debugPrunedAt = true,
        -- позиционная схема записей: сколько перенесено и была ли ошибка
        recMigrated = true, recMigrateErr = true,
    }
    local dropped, names = 0, {}
    for k in pairs(db.debug) do
        if not keep[k] then
            db.debug[k] = nil
            dropped = dropped + 1
            if #names < 12 then names[#names + 1] = tostring(k) end
        end
    end
    db.debugPruned = NSP_DEBUG_PRUNE_VERSION
    if dropped > 0 then
        db.debug.debugPrunedCount = (db.debug.debugPrunedCount or 0) + dropped
        db.debug.debugPrunedAt = time()
        R(("debug prune v%d: %d key(s) removed [%s]")
            :format(NSP_DEBUG_PRUNE_VERSION, dropped, table.concat(names, ", ")))
    end
end

-- Раньше хранилась ОДНА фракция на расу (db.learn.raceFaction), и это ломало
-- кастомные расы: Skyborne есть и у Альянса, и у Орды (в базе сайта
-- Skyborne/Alliance 698 + Skyborne/Horde 1, то есть раса не одноместная).
-- Одна фракция в мапе означала, что фильтр выкидывает половину запросов:
-- скан Орды вообще не спрашивал р-"Небеснорожденный", потому что последним
-- наблюдением там оказался Альянс. Хуже: в ответе /who фракция ВЫВОДИЛАСЬ из
-- расы, поэтому ордынский Skyborne записывался как альянсовый — данные на
-- сайте тоже кривились.
--
-- Возвращает set {Alliance=true, Horde=true} или nil (раса не наблюдалась).
-- Старую мапу raceFaction читаем как набор из одного элемента — миграция без
-- правки SavedVariables.
local function LearnedFactions(db, raceFile)
    if not raceFile or raceFile == "" then return nil end
    local learn = db and db.learn
    if not learn then return nil end
    local set = learn.raceFactions and learn.raceFactions[raceFile]
    if set then return set end
    local one = learn.raceFaction and learn.raceFaction[raceFile]
    if one and one ~= "" and one ~= "Unknown" then return { [one] = true } end
    return nil
end

-- CountSet — сколько элементов в set-таблице.
local function CountSet(set)
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    return n
end

-- Self-learning of races/factions (server custom races):
-- from unit detections we learn "localized race → file key" and the SET of
-- factions the race was seen in, then apply them to /who entries.
-- Stored in SavedVariables (db.learn).
local function LearnRace(db, raceLoc, raceFile, faction)
    db.learn = db.learn or {}
    if CanRead(raceLoc) and raceLoc ~= "" and CanRead(raceFile) and raceFile ~= "" then
        db.learn.raceLoc2File = db.learn.raceLoc2File or {}
        db.learn.raceLoc2File[raceLoc] = raceFile
    end
    if CanRead(raceFile) and raceFile ~= "" and CanRead(faction)
        and faction ~= "Unknown" and faction ~= "" then
        db.learn.raceFactions = db.learn.raceFactions or {}
        local set = db.learn.raceFactions[raceFile]
        if not set then set = {} db.learn.raceFactions[raceFile] = set end
        set[faction] = true
        -- старую мапу держим согласованной: другие места и прошлые SV её читают
        db.learn.raceFaction = db.learn.raceFaction or {}
        if CountSet(set) == 1 then
            db.learn.raceFaction[raceFile] = faction
        else
            db.learn.raceFaction[raceFile] = nil  -- кросс-фракционная: одной фракции нет
        end
    end
end

-- Faction: for enemy players UnitFactionGroup may be empty,
-- then infer "opposite of ours" via UnitCanAttack.
local function GetFaction(unit)
    local ok, fg = pcall(UnitFactionGroup, unit)
    if ok and fg and fg ~= "Neutral" then
        return fg
    end
    local okA, canAttack = pcall(UnitCanAttack, "player", unit)
    if okA and canAttack then
        local own = UnitFactionGroup("player")
        if own == "Alliance" then return "Horde" end
        if own == "Horde" then return "Alliance" end
    end
    return "Unknown"
end

local function Record(unit)
    if not unit or not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if UnitIsUnit(unit, "player") then return end

    local name, surname = UnitName(unit)
    -- ⚠️ Секретная строка: `name == ""` ниже бросает исключение, и запись
    -- терялась целиком (errCount.target=1, errCount.mouseover=9 в живом SV
    -- 12.12.2026). Читаемость проверяем ДО любого сравнения.
    if not CanRead(name) then return end
    if not name or name == "" then return end
    -- Клиент отдаёт ЛОКАЛИЗОВАННУЮ заглушку («Неизвестно» / «Unknown») для
    -- юнита, чьё имя недоступно. Такая запись — мусор: на сайте появлялся
    -- «игрок» по имени Неизвестно (нашёлся в БД 09.11.2026 как Skyborne/Horde,
    -- и именно из-за него казалось, что Skyborne есть у Орды). UNKNOWNOBJECT —
    -- стандартный глобал клиента, поэтому проверка работает на любом языке.
    local unknown = _G.UNKNOWNOBJECT
    if unknown and name == unknown then return end
    -- Camelot: the "realm" from UnitName is the surname of a two-word name — join them
    if surname and surname ~= "" then
        name = name .. " " .. surname
    end
    local realm = PlayerRealm()

    local db = GetDB()
    local okC, classLoc, classFile = pcall(UnitClass, unit)
    if not okC then classLoc, classFile = nil, nil end
    local okL, level = pcall(UnitLevel, unit)
    if okL and level and level < 0 then level = nil elseif not okL then level = nil end
    -- race: UnitRace returns (localized name, file key)
    local raceFile = nil
    local okR, raceLoc, raceFileRet = pcall(UnitRace, unit)
    if okR then raceFile = raceFileRet end

    -- Пол: UnitSex отдаёт 1=нейтральный, 2=мужской, 3=женский. У незнакомых
    -- юнитов данных может не быть — тогда поле остаётся nil и в маску идёт 0.
    local sex = nil
    local okS, sexCode = pcall(UnitSex, unit)
    if okS then
        if sexCode == 2 then sex = "Male"
        elseif sexCode == 3 then sex = "Female" end
    end
    local faction = GetFaction(unit)
    if (not faction or faction == "Unknown") and raceFile then
        local set = LearnedFactions(db, raceFile)
        local learned = (set and CountSet(set) == 1) and next(set) or nil
        faction = learned or RACE_FACTION[raceFile] or faction
    end
    LearnRace(db, raceLoc, raceFile, faction)

    -- coordinates: the unit's real ones first, else the player approximation.
    -- Remember WHICH of the two it was: only the unit's own point may be shared
    -- with peers. The fallback is where WE stand, and passing it off as the
    -- player's position put strangers on our own map spot.
    local okP, x, y = pcall(UnitPosition, unit)
    local coordsFromUnit = okP and x ~= nil and y ~= nil
    if not coordsFromUnit then
        x, y = PlayerXY()
    end

    UpsertPlayer(db, {
        key = name .. "-" .. realm,
        name = name,
        realm = realm,
        class = classFile,
        classLoc = classLoc,
        level = level,
        faction = faction,
        race = raceFile,
        sex = sex,
        guid = UnitGUID(unit),
        zone = PlayerZone(),
        zoneId = PlayerZoneId(),
        coordsFromUnit = coordsFromUnit and true or nil,
        x = x,
        y = y,
        source = "unit",
    })

    -- Passive inspection (1.6.0): ask for this player's gear and talent build
    -- in the background. Request() is cheap and idempotent — the real
    -- NotifyInspect is queued and paced by NSP_INSPECT, because the server
    -- drops inspect data when requests are flooded.
    if NSP_INSPECT and type(NSP_INSPECT.Request) == "function" then
        local okI, errI = pcall(NSP_INSPECT.Request, unit, name .. "-" .. realm)
        if not okI then DbgErr("inspectRequest", errI) end
    end
end

-- ============ passive world collection (1.5.0 — main mode) ============
-- Programmatic /who is dead since build 70291 (hardware gate in C++, whoprime 0/17) —
-- the world feeds the database: mouseover, party, guild, chat. All with no
-- user action. /who remains as the assisted manual mode (/nspy suggest).

-- party/raid: GROUP_ROSTER_UPDATE is spammy while a raid forms — throttle the pass
local lastGroupScan = 0
local function RecordGroup()
    local nowT = time()
    if nowT - lastGroupScan < NSP_CONST.GROUP_TROTTLE then return end
    lastGroupScan = nowT
    for i = 1, 4 do pcall(Record, "party" .. i) end
    for i = 1, 40 do pcall(Record, "raid" .. i) end
end

-- guild: the roster gives level/class/zone of all guildmates — a rich slice
local function RecordGuild()
    if not IsInGuild or not IsInGuild() then return end
    if not GetNumGuildMembers or not GetGuildRosterInfo then return end
    local n = GetNumGuildMembers() or 0
    if n <= 0 then return end
    local db = GetDB()
    local realm = PlayerRealm()
    local faction = GetFaction("player")  -- own guild = own faction
    local added, onlineN = 0, 0
    for i = 1, n do
        -- signature: name, rank, rankIdx, level, classLoc, zone, note, onote,
        -- online, status, classFile, achPts, achRank, mobile, soR, rep, guid
        local ok, name, _, _, level, classLoc, zone, _, _, online, _, classFile, _, _, _, _, _, guid =
            pcall(GetGuildRosterInfo, i)
        if ok and name and name ~= "" then
            name = name:match("^([^%-]+)%-") or name  -- strip "Name-Realm"
            -- online (9th return) separates a real sighting from a roster row:
            -- offline guildmates must not refresh lastSeen/count. A client that
            -- doesn't return the flag (nil) keeps the old behaviour.
            local present = online ~= false
            if present then onlineN = onlineN + 1 end
            if UpsertPlayer(db, {
                key = name .. "-" .. realm,
                name = name,
                realm = realm,
                class = classFile or ClassFileFromLocalized(classLoc),
                classLoc = classLoc,
                level = level,
                faction = faction,
                guid = guid,
                -- roster zone is the player's current zone only while online
                zone = (present and zone ~= "") and zone or nil,
                source = "guild",
                silent = true,  -- the roster comes in hundreds — don't spam chat
                observe = present,  -- offline: enrich the profile, don't claim a meeting
            }) then added = added + 1 end
        end
    end
    db.debug.guildSeen = n
    db.debug.guildOnline = onlineN
    db.debug.guildAdded = (db.debug.guildAdded or 0) + added
end

local function RequestGuildRoster()
    pcall(function()
        if C_GuildInfo and C_GuildInfo.GuildRoster then
            C_GuildInfo.GuildRoster()
        elseif GuildRoster then
            GuildRoster()
        end
    end)
end

-- ============ /who zone scan ============
-- The server returns at most 50 rows per query, so a wide reply must be split.
-- Two tiers: (1) by CLASS — the filter that works on every client;
-- (2) by LEVEL RANGE — a class slice that still overflows is halved
-- recursively until each part fits under the cap (down to a single level).
-- Levels do filter (measured: at most 41 players per class per level, so
-- level+class always fits), but the guard below keeps the scan honest if a
-- future build stops honouring ranges.

-- Level ceiling for /who scans, per game.
-- Do NOT derive this from the database: a ceiling computed as "max level seen,
-- rounded up to 10" can never grow past what the scan itself collected — to
-- find the first level-31 player you must already scan to 31. That deadlock is
-- exactly why the ceiling sat at 30 (05.11.2026). It is also why
-- GetMaxPlayerLevel is not the source of truth: on the Forever client it
-- reports the engine ceiling, which does not track the realm cap.
-- Fixed cap per game instead (user decision 05.11.2026: "no restriction now,
-- the ceiling is level 60").
local LEVEL_CAP = { forever = 60, classic_era = 60, retail = 80 }

local function MaxLevel()
    local game = "forever"
    local okDb, d = pcall(GetDB)
    if okDb and type(d) == "table" and type(d.game) == "string" and d.game ~= "" then
        game = d.game
    end
    return LEVEL_CAP[game] or 60
end

local whoShownByMe = {}    -- frames we showed to send /who
local whoHiddenPanels = {} -- foreign LFG panels hidden by us (HideWhoFrame will restore them)

local function EnsureWhoVisible()
    -- whoever is open — remember; HideWhoFrame removes only what we showed.
    -- WhoFrame does not exist in this client (08.10 test: empty tree) —
    -- take the real parent of the WhoFrameEditBox input
    pcall(function()
        local f = WhoFrame or (WhoFrameEditBox and WhoFrameEditBox:GetParent())
        while f and f.Show do
            if not f:IsShown() then
                f:Show()
                whoShownByMe[f] = true
            end
            f = f:GetParent()
        end
    end)
    -- 08.10: user complaint — opening shows the "dungeon finder" tab instead of
    -- players. Switch the tab: click LFGParentFrame tabs until the named foreign
    -- panels (Listing/Browse) go dark — that's the who tab; then mute leftovers
    -- and bring the who panel back if the tab removed it.
    pcall(function()
        -- Switching to the who tab via the client's GLOBAL function (08.10, exact
        -- build 1.60.1.70205 analyzed from sources):
        --   tabs: 1=Listing, 2=Browse, 3=Who;
        --   window OnShow itself restores the previous/first tab (hence "first of three");
        --   clicking the tabs themselves fails — the Templates.lua mixin calls local
        --   LFGParentFrame_SetActiveTab, unreachable from another file → nil;
        --   LFGParentFrameTab3_OnClick() — the official path: SetTab(3) + show
        --   LFGWhoListFrame + hide Listing/Browse + tab highlight.
        if type(LFGParentFrameTab3_OnClick) == "function" then
            LFGParentFrameTab3_OnClick()
        end
    end)
    pcall(function()
        -- fallback in case the global function is missing: mute foreign panels
        -- and guarantee the who panel is shown
        for _, pn in ipairs({ "LFGListingFrame", "LFGBrowseFrame" }) do
            local p = _G[pn]
            if p and p.Hide and p:IsShown() then
                p:Hide()
                whoHiddenPanels[p] = true
            end
        end
        local who = LFGWhoListFrame or (WhoFrameEditBox and WhoFrameEditBox:GetParent())
        if who and who.Show and not who:IsShown() then
            who:Show()
            whoShownByMe[who] = true
        end
    end)
end

local function HideWhoFrame()
    D("who window: HideWhoFrame called")
    pcall(function()
        for f in pairs(whoShownByMe) do
            if f.Hide then f:Hide() end
        end
    end)
    whoShownByMe = {}
    pcall(function()
        for f in pairs(whoHiddenPanels) do
            if f.Show then f:Show() end
        end
    end)
    whoHiddenPanels = {}
    if WhoFrame and WhoFrame:IsShown() then WhoFrame:Hide() end
    -- ⚠️ SetWhoToUi(false) этот клиент ИГНОРИРУЕТ (замер 07.12.2026: whoToUi="off",
    -- а окно всё равно открывается), и показывает он не WhoFrame, а окно поиска
    -- внутри LFG-родителя. Поэтому гасим всю известную цепочку по именам.
    for _, name in ipairs({ "WhoFrame", "LFGWhoListFrame", "LFGParentFrame" }) do
        local f = _G[name]
        if f and f.Hide and f.IsShown then
            local ok, shown = pcall(f.IsShown, f)
            if ok and shown then pcall(f.Hide, f) end
        end
    end
end

-- EN — z-/c-/r-, zhCN — its own characters. The client keeps them in the
-- WHO_TAG_ZONE / WHO_TAG_CLASS / WHO_TAG_RACE globals (GlobalStrings) — read
-- from there, covers any language. Fallback — per-locale table.
local WHO_TOKEN_FALLBACK = {
    ruRU = { zone = "з-", class = "к-", race = "р-" },
    enUS = { zone = "z-", class = "c-", race = "r-" },
    enGB = { zone = "z-", class = "c-", race = "r-" },
}
local function WhoToken(globalName, key)
    local v = _G[globalName]
    if type(v) == "string" and v ~= "" then
        return v, "client"
    end
    local fb = (WHO_TOKEN_FALLBACK[GetLocale()] or {})[key]
        or ({ zone = "z-", class = "c-", race = "r-" })[key]
    return fb, "fallback"
end
local WHO_TOKEN_ZONE, WHO_TOKEN_SRC = WhoToken("WHO_TAG_ZONE", "zone")
local WHO_TOKEN_CLASS = WhoToken("WHO_TAG_CLASS", "class")
local WHO_TOKEN_RACE = WhoToken("WHO_TAG_RACE", "race")

-- localized race names for the r-"race" filter (in the client language)
local RACE_BY_LOCALE = {
    ruRU = {
        Human = "Человек", Dwarf = "Дворф", NightElf = "Ночной эльф",
        Gnome = "Гном",
        Orc = "Орк", Scourge = "Нежить", Tauren = "Таурен",
        Troll = "Тролль",
    },
    enUS = {
        Human = "Human", Dwarf = "Dwarf", NightElf = "Night Elf",
        Gnome = "Gnome",
        Orc = "Orc", Scourge = "Undead", Tauren = "Tauren",
        Troll = "Troll",
    },
    -- German and French clients (24.11.2026). Source: DB2 ChrRaces, field
    -- Name_lang (wago.tools export) — exactly the strings the client shows in
    -- the "Volk"/"race" column of the /who window and the ones the server
    -- expects in the filter. Source check: the Russian values of the same
    -- export matched the table above character for character.
    -- NOTE: German Orc is spelled «Orc», not «Ork» — that is the client string,
    -- not a typo. Female forms (Zwergin/Nachtelfe/Untote, Naine/Morte-vivante/
    -- Taurène/Trollesse) do NOT belong here: the server understands the canon,
    -- same as with the Russian «Орчиха»/«Гномка» (see RaceFilterNames).
    deDE = {
        Human = "Mensch", Dwarf = "Zwerg", NightElf = "Nachtelf",
        Gnome = "Gnom",
        Orc = "Orc", Scourge = "Untoter", Tauren = "Tauren",
        Troll = "Troll",
    },
    frFR = {
        Human = "Humain", Dwarf = "Nain", NightElf = "Elfe de la nuit",
        Gnome = "Gnome",
        Orc = "Orc", Scourge = "Mort-vivant", Tauren = "Tauren",
        Troll = "Troll",
    },
}

local function PlayerFaction()
    local ok, f = pcall(UnitFactionGroup, "player")
    if ok and (f == "Alliance" or f == "Horde") then return f end
    return nil
end

-- NameFitsLocale — написано ли имя в алфавите текущего клиента.
--
-- Зачем: db.learn.raceLoc2File — НАКОПИТЕЛЬНАЯ таблица, она собиралась и
-- русским, и английским клиентом, поэтому рядом с «Таурен» лежит «Tauren».
-- Запрос /who на русском клиенте принимает только локализованное имя, на
-- английское сервер отвечает пустым списком. Без фильтра половина расовых
-- запросов (а в плотных срезах — весь tier) уходила впустую и жгла троттлинг.
--
-- Проверка по ведущим байтам UTF-8, а не по списку слов: локализованных
-- названий рас десятки, и захардкоженный список сломался бы на первой
-- кастомной расе сервера.
-- IsFeminine — женская форма названия расы («Орчиха», «Гномка», «Ночная
-- эльфийка», «Небеснорожденная»). Нужна только как подсказка при выборе одной
-- формы кастомной расы из db.learn: канон сервера — мужская форма, как у
-- стандартных рас (raceStr=Human в ответе /who). Ошибиться здесь безопасно:
-- худший случай — одна лишняя попытка запроса, а не потеря данных.
local function IsFeminine(name)
    if type(name) ~= "string" then return false end
    local low = name:lower()
    -- окончание может быть не в конце строки: «НебеснорожденнАЯ из Высшего
    -- ордена» — прилагательное стоит первым словом. Поэтому проверяем и
    -- конец слова (перед пробелом), а не только конец строки.
    local function ends(tail)
        return low:match(tail .. "$") ~= nil or low:match(tail .. "%s") ~= nil
    end
    return ends("ая") or ends("яя") or ends("иха") or ends("ка")
        or ends("ица") or ends("ница")
end

local function NameFitsLocale(name, loc)
    if type(name) ~= "string" or name == "" then return false end
    loc = loc or (GetLocale and GetLocale()) or ""
    if loc == "enUS" or loc == "enGB" or loc == "enTW" then
        return name:find("[\128-\255]") == nil  -- только ASCII
    elseif loc == "deDE" or loc == "frFR" then
        -- Latin locales: umlauts and accents (ä ö ü ß é è) belong here, while
        -- Cyrillic (leading bytes D0/D1) and CJK (E3..ED) arrive only from a
        -- db.learn table accumulated in someone else's locale. The gate is
        -- needed exactly here: without it the German client queued
        -- р-"Таурен"/р-"Нежить" left over from the Russian session, the server
        -- answered with an empty list and the magnifier clicks were wasted.
        return name:find("[\208\209]") == nil and name:find("[\227-\237]") == nil
    elseif loc == "ruRU" then
        return name:find("[\208\209]") ~= nil   -- кириллица: D0/D1 + 80..BF
    elseif loc == "zhCN" or loc == "zhTW" or loc == "koKR" then
        return name:find("[\227-\237]") ~= nil  -- CJK/хангыль: 3-байтные E3..ED
    end
    return true  -- неизвестная локаль: не судим, лучше лишний запрос чем пропуск
end

-- Localized race names for the r-"race" filter.
--
-- Два источника, и они НЕ равноправны:
--   1) RACE_BY_LOCALE[локаль] — каноническое (мужское) название расы. Именно
--      его сервер понимает в /who, и именно в этой форме приходит raceStr в
--      ответе (проверено по SV: raceStr=Human для любой записи).
--   2) db.learn.raceLoc2File — самообучение из UnitRace. Ценно ТОЛЬКО для
--      рас, которых нет в эталонной таблице (кастомные, напр. Skyborne).
--
-- Ловушка, стоившая половины расовых запросов: UnitRace отдаёт название расы
-- С УЧЁТОМ ПОЛА юнита, поэтому в learn рядом с «Орк» лежат «Орчиха», «Гномка»,
-- «Дворфийка», «Ночная эльфийка». Это не отдельные расы: /who на них отвечает
-- пустым списком, а каждый такой запрос жжёт троттлинг /who (в SV видны
-- сообщения «Для повторного использования команды /кто необходимо немного
-- подождать»). Поэтому для известных рас берём ТОЛЬКО канон, а из learn — не
-- больше одной формы на расу.
--
-- faction ~= nil → cut races of the other faction: /who on Camelot returns
-- only the querying character's faction, queries for enemy races are always empty
local function RaceFilterNames(db, faction)
    local names = {}
    local loc = (GetLocale and GetLocale()) or ""
    local function want(raceFile)
        if not faction then return true end
        -- стандартные расы: фракция детерминирована, справочник не устаревает
        local known = RACE_FACTION[raceFile]
        if known then return known == faction end
        -- кастомные: смотрим НАБОР наблюдённых фракций
        local set = LearnedFactions(db, raceFile)
        if not set then return true end       -- не знаем — не судим, лучше лишний запрос
        if CountSet(set) > 1 then return true end  -- кросс-фракционная раса: нужна обеим сторонам
        return set[faction] == true
    end

    -- 1) канон: сначала написание, которое сервер сам вернул в ответе /who
    --    (learn.whoName), затем эталонная таблица локали. Для известных рас
    --    learn.raceLoc2File не нужен вовсе — там лежат ещё и женские формы.
    local canonical = {}
    local whoName = (db and db.learn and db.learn.whoName) or nil
    -- В какой локали выучено написание. whoName копится годами и хранит имена
    -- ВСЕХ клиентов, а латинские локали (en/de/fr) по алфавиту неразличимы:
    -- без метки английский клиент брал немецкое «Mensch» (ASCII проходит
    -- алфавитный гейт), а немецкий — русское «Нежить». Метка ставится при
    -- записи (см. HandleWhoList); у старых записей её нет, и для рас с
    -- известным каноном это значит «доверять таблице, а не whoName».
    local whoLoc = (db and db.learn and db.learn.whoNameLoc) or nil
    local locTable = RACE_BY_LOCALE[loc]
    if locTable then
        for raceFile, locName in pairs(locTable) do
            if want(raceFile) then
                local canon = whoName and whoName[raceFile]
                if canon and (not whoLoc or whoLoc[raceFile] ~= loc) then canon = nil end
                names[canon or locName] = true
                canonical[raceFile] = true
            end
        end
    end
    -- расы вне эталона (кастомные), для которых сервер уже вернул написание
    if whoName then
        for raceFile, locName in pairs(whoName) do
            if not canonical[raceFile] and want(raceFile) then
                -- та же метка локали: написание годится, если выучено на этом
                -- клиенте, либо (у старых записей без метки) если алфавит свой
                local tag = whoLoc and whoLoc[raceFile]
                local okLoc = (tag ~= nil and tag == loc)
                    or (tag == nil and NameFitsLocale(locName, loc))
                if okLoc then
                    names[locName] = true
                    canonical[raceFile] = true
                end
            end
        end
    end

    -- 2) learn: только расы вне эталона. Женские формы («Орчиха») и чужая
    -- локаль отсекаются, на одну расу — одна форма, иначе запросы дублируются.
    if db and db.learn and db.learn.raceLoc2File then
        local chosen = {}
        for locName, raceFile in pairs(db.learn.raceLoc2File) do
            if not canonical[raceFile] and want(raceFile) and NameFitsLocale(locName, loc) then
                local cur = chosen[raceFile]
                if not cur then
                    chosen[raceFile] = locName
                else
                    -- несколько написаний одной кастомной расы: берём ту, что
                    -- больше похожа на канон — без женского окончания
                    if IsFeminine(locName) and not IsFeminine(cur) then
                        -- оставляем cur
                    elseif IsFeminine(cur) and not IsFeminine(locName) then
                        chosen[raceFile] = locName
                    elseif locName < cur then
                        chosen[raceFile] = locName
                    end
                end
            end
        end
        for _, locName in pairs(chosen) do names[locName] = true end
    end
    return names
end

-- Full layered zone scan: a queue of level ranges advanced by the user's clicks.
local whoPumpScheduled = false

local function FinishZoneScan(reason)
    if not whoScan then return end
    local s = whoScan
    whoScan = nil
    whoQueue = {}
    GetDB().scan = nil   -- finished: nothing left to resume
    -- clean up after ourselves: the Who window remembers the last query in the
    -- input box — clear it so the user doesn't see the scan's "alien" values
    pcall(function()
        if WhoFrameEditBox then WhoFrameEditBox:SetText("") end
    end)
    HideWhoFrame()
    D(("/who %s: scan done%s — queries %d, found %d, new %d, splits %d, race splits %d%s"):format(
        s.zone, reason and (" (" .. reason .. ")") or "", s.sent, s.results, s.added,
        s.splits or 0, s.raceSplits or 0,
        (s.deadFilter and s.deadFilter > 0)
            and ("; level filter ignored on " .. s.deadFilter .. " slice(s)") or ""))
end

-- ============ /who через ЧАТ: команду набирает сам аддон ============
-- Программная отправка /who (кнопка лупы, её OnClick, C_FriendList.SendWho)
-- заперта клиентским гейтом с билда 70291. Четвёртый маршрут: положить текст
-- "/who <фильтр>" в строку чата и отправить его как обычную команду —
-- ChatFrame_OpenChat + ChatEdit_SendText. SetFocus не трогаем: он ронял этот
-- клиент (CSimpleEditBox code=11).
--
-- Два потребителя: проба /nspy whochat (серия разных запросов, вердикт по
-- серии) и сам скан с маршрутом route="chat" (/nspy who chat). Всё измеренное
-- Файл SV — единственный след: чат-лог в этом клиенте не пишется.
-- нет, поэтому читать результат надо после /reload, а не перепечатывать из чата.
local WHOC = {}

WHOC.GAP = 22          -- интервал между запросами, с
WHOC.JITTER = 8        -- разброс, с: ровный метроном — бот-паттерн
WHOC.TIMEOUT = 20      -- сколько ждём ответа, прежде чем считать шаг пустым
WHOC.RETRY = 2         -- повторов на один запрос в скане
-- без аргумента: по одному уровню, разброс по всей шкале (разные запросы
-- обязательны — повтор одного и того же может вернуть перерисованный кэш)
WHOC.DEFAULT = { "1-1", "5-5", "10-10", "20-20", "30-30", "40-40", "50-50", "60-60" }





-- Отправка одного запроса. onDone(ok, info) зовётся, когда шаг завершён.
--
-- Две фазы, потому что клиент применяет текст в строке чата НЕ мгновенно: живой
-- SV (07.12.2026) показал, что шаг читал текст ПРЕДЫДУЩЕЙ команды ("/nspy whochat"
-- вместо "/who 1-1"), а на следующем шаге — предыдущий запрос. Поэтому текст
-- ставится, читается обратно через кадр и при расхождении ставится снова.
-- Отправка — ChatEdit_SendText: это ТОТ ЖЕ вызов, что делает Enter в строке чата,
-- физическая клавиша не нужна. Если текст так и не лёг — шаг считается неудачей,
-- иначе уйдёт чужая строка, а «ответ» окажется перерисованным старым списком.
WHOC.PUT_DELAY = 0.25    -- с: сколько ждать применения текста в строке
WHOC.PUT_TRIES = 3       -- попыток положить текст (SetText → ChatFrame_OpenChat)


-- Аргументы пробы: /nspy whochat [диапазон] [запросов] [пауза]
--   /nspy whochat            5 разных уровней, 22 с
--   /nspy whochat 10-15 5 25 диапазон 10-15, 5 запросов, 25 с



-- один шаг серии: закрыть предыдущий шаг, отправить следующий

-- ============ /who по клику в мире (настоящее hardware-событие) ============
-- Гейт требует НАСТОЯЩЕГО ввода, но не обязательно по лупе: клик по миру — уже
-- проверенное hardware-событие (по нему уходит peer-канал: db.debug.peerDrain.world
-- ~40 тыс. кликов при 0 отказов гейта). Если SendWho звать прямо из этого
-- обработчика, шанс, что гейт его пропустит, есть — и тогда скан идёт без окна и
-- без прицеливания в маленькую кнопку: игрок просто играет, каждый клик
-- отправляет один запрос.
--
-- Три маршрута, каждый проверяется СВОЕЙ серией (не в одном шаге):
--   api    — C_FriendList.SendWho(q)
--   parse  — "/who q" в строку чата + ChatEdit_ParseText(box, 1) (второй вход в
--            ту же команду, отличный от ChatEdit_SendText)
--   button — Click() по лупе (окно открывает EnsureWhoVisible)
WHOC.HW_TIMEOUT = 6     -- с: ждём ответ, прежде чем считать клик неудачным
WHOC.HW_BURST_DELAY = 2 -- с: шаг внутри пачки (первый запрос уходит сразу в клике)
WHOC.HW_RETRY = 2       -- повторов (кликов) на один запрос


-- ============ перехват показа окна поиска ============
-- Клиент открывает окно /who сам и SetWhoToUi(false) игнорирует (замер
-- 07.12.2026: whoToUi="off", окно всё равно появляется). Поэтому вешаем OnShow
-- на окно и гасим его ТОЛЬКО внутри короткого окна после нашей отправки
-- (suppressUntil). Вне этого интервала хук ничего не делает — обычный поиск
-- игрока и окно LFG не трогаются.
WHOC.suppressUntil = 0
WHOC.WINDOWS = { "WhoFrame", "LFGWhoListFrame", "LFGParentFrame" }



-- ============ скан /who по клику в мире (маршрут "hw") ============
-- Замер 07.12.2026: C_FriendList.SendWho, вызванный из обработчика клика по миру
-- (WorldFrame OnMouseDown — настоящее hardware-событие), НЕ блокируется: серия
-- api дала 4 ответа из 4 с первой попытки, blocked = 0. Поэтому скан больше не
-- требует ни окна /who, ни прицеливания в лупу: каждый клик игрока отправляет
-- один запрос. Интервал выдерживается от кликов (не чаще HW_GAP+джиттер), чтобы
-- не ловить серверный троттл.
WHOC.HW_REPLY_WAIT = 20  -- с: сколько ждём ответ, прежде чем просить клик заново
WHOC.HW_STALL = 45       -- с: столько молчания кликов — и напоминаем в чат


-- вызывается из обработчика клика по миру



-- вызывается из обработчика клика по миру (WorldFrame OnMouseDown).
-- Пачка: первый запрос уходит СИНХРОННО в обработчике клика (hardware-контекст),
-- остальные — таймером через HW_BURST_DELAY. Это ответ на вопрос «работает ли тик
-- после клика»: если отвечают и 2-й/3-й запрос пачки, кликать надо раз в N
-- запросов, а не на каждый.

-- catch the server's anti-bot message ("Интересная операция, связанная с модификацией"):
-- the delivery channel is unpredictable — UI_ERROR_MESSAGE or system chat.
-- The pause is stored in db (survives /reload).
local function CheckWhoThrottle(msg)
    if type(msg) ~= "string" then return false end
    -- the client may deliver the message as a secret string — bail out before
    -- any string operation (same gate as the chat path)
    if canaccessvalue and not canaccessvalue(msg) then return false end
    local db = GetDB()
    if msg:find("[Пп]ерац") or msg:find("[Мм]одификац") then
        -- hard anti-bot ("Интересная операция…"): 5-minute pause, stop the scan
        db.debug.whoThrottled = (db.debug.whoThrottled or 0) + 1
        db.debug.lastErrorMsg = NspCut(msg, 120)
        db.whoPauseUntil = time() + 300
        if whoScan then FinishZoneScan("stopped: server throttles /who") end
        P(L("WHO_THROTTLED"))
        return true
    end
    if msg:find("[Пп]одожд")
        -- German cooldown text, captured live on a deDE client (24.11.2026,
        -- db.debug.msgLog): "Wartet noch einen Moment, bis Ihr /wer erneut
        -- verwenden könnt." Two of those arrived and whoSoft did NOT move —
        -- the gate only knew the Russian wording, so the pause was never
        -- noted. Stable part is "noch einen Moment"; the command name
        -- ("/wer" = /who on deDE) may differ in other builds.
        -- ⚠️ Never invent another locale's text: add it only when it actually
        -- shows up in db.debug.msgLog, otherwise the gate looks fine and
        -- silently does nothing.
        or msg:find("noch einen Moment") then
        -- soft command cooldown (a couple of seconds) — note it, don't stop the scan
        db.debug.whoSoft = (db.debug.whoSoft or 0) + 1
        db.debug.lastErrorMsg = NspCut(msg, 120)
        return true
    end
    return false
end

local function WhoPauseLeft()
    local left = (GetDB().whoPauseUntil or 0) - time()
    return left > 0 and left or 0
end

-- diagnostics: log recent system messages/errors into debug
-- to catch the exact text and channel of the server anti-bot message
local function LogSysMsg(chan, msg)
    if type(msg) ~= "string" then return end
    -- The client may deliver the message as a secret string: `msg == ""` is
    -- already a string operation and throws on it, so the gate goes BEFORE the
    -- emptiness check (the order CheckWhoThrottle already uses).
    if canaccessvalue and not canaccessvalue(msg) then return end
    if msg == "" then return end
    local db = GetDB()
    db.debug.msgLog = db.debug.msgLog or {}
    local log = db.debug.msgLog
    log[#log + 1] = chan .. "|" .. NspCut(msg, 220)
    if #log > 10 then table.remove(log, 1) end
end

local function PumpWhoQueue()
    if whoPumpScheduled then return end
    whoPumpScheduled = true
    -- next query right after the user's click (1.5s)
    local delay = 1.5
    C_Timer.After(delay, function()
        whoPumpScheduled = false
        if not whoScan then return end
        local q = table.remove(whoQueue, 1)
        if not q then
            FinishZoneScan()
            return
        end
        whoScan.current = q
        whoScan.sent = (whoScan.sent or 0) + 1
        -- mirror the remaining queue into SV right away: a /reload or relog
        -- writes SavedVariables at that moment, which is exactly the resume point
        if SaveScanState then SaveScanState() end
        -- query WITHOUT the zone filter (the server drops z-…), but with an
        -- optional slice filter (class/race token, localized) + level range
        -- filters: class slice and/or race slice, then the level range. Both
        -- tokens are localized (к-/р- on RU, c-/r- on EN).
        local filter = ""
        if q.base then filter = q.base end
        if q.race then
            filter = (filter ~= "" and (filter .. " ") or "")
                .. WHO_TOKEN_RACE .. '"' .. q.race .. '"'
        end
        if filter ~= "" then filter = filter .. " " end
        local query = filter .. ("%d-%d"):format(q.lo, q.hi)
        if whoScan.route == "hw" then
            -- маршрут «клик в мире»: запрос уйдёт со следующим кликом игрока
            return
        end
        if whoScan.suggest then
            -- assisted mode (70291: programmatic who is dead): the addon types
            -- the query into the box, the user clicks the magnifier — a hardware
            -- click is the only thing the server answers. Retries are pointless:
            -- the reply comes from the click.
            --
            -- ⚠️ Программное переоткрытие окна ПЕРЕД кликом пробовали 07.12.2026
            -- (hide→show из кода, чтобы клик всегда был «первым после показа») —
            -- стало ХУЖЕ: клик заблокировали (blocked["SendWho()"] +1, ответов 0).
            -- Значит код-показ не засчитывается гейтом как «показ», и окно должен
            -- открывать сам игрок. Не повторять без новой серии замеров.
            EnsureWhoVisible()
            pcall(function()
                if WhoFrameEditBox then WhoFrameEditBox:SetText(query) end
            end)
            pcall(function() PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON) end)
            P(L("SUGGEST_INSCRIBED"):format(query, #whoQueue))
            C_Timer.After(45, function()
                if whoScan and whoScan.suggest and whoScan.current == q and not q.answered then
                    P(L("SUGGEST_WAITING"):format(query))
                end
            end)
            return
        end
    end)
end

-- Level-first scan plan: the OUTER loop is the level, classes are the inner
-- one. Counts come from our own database, so the plan is an estimate — a reply
-- that comes back full is split further at reply time (classes, then races).
--
-- Packing rules (measured against the server population, 06.11.2026):
--   * the walk is TOP-DOWN (level 60 first): if the run is interrupted, the
--     endgame part is already covered;
--   * a whole level is queried WITHOUT a class filter when it fits the 50 cap,
--     and consecutive such levels are merged into one range;
--   * an overfull level is queried class by class, and each class keeps its
--     range open while the running total stays under the cap — this is what
--     turns 204 single-level queries into ~93 for the same coverage;
--   * a class+level pair that alone overflows is left as is: it gets split by
--     race when the reply comes back full.
-- SCAN — построители плана скана. Таблица, а не отдельные local function:
-- в Lua 5.1 на главный чанк приходится не больше 200 локалов, и каждый
-- отдельный построитель съедает слот (ловили дважды).
local SCAN = {}

function SCAN.Level(db, ml)
    -- Нижняя граница: уровни 1-2 не сканируем — там в основном брошенные и
    -- мёртвые персонажи, запросы по ним тратят канал впустую (07.12.2026).
    local minLvl = tonumber(NSP_CONST.SCAN_MIN_LEVEL) or 1
    if minLvl < 1 then minLvl = 1 end
    if minLvl > ml then minLvl = ml end
    local counts, loc = {}, {}
    for _, pl in pairs((db and db.players) or {}) do
        local cls, lvl = pl.class, pl.level
        if cls and lvl and lvl >= minLvl and lvl <= ml then
            local byLevel = counts[cls]
            if not byLevel then byLevel = {} counts[cls] = byLevel end
            byLevel[lvl] = (byLevel[lvl] or 0) + 1
            if not loc[cls] then loc[cls] = (LOCALIZED_CLASS_NAMES_MALE or {})[cls] end
        end
    end

    local classes = {}
    for cls in pairs(counts) do classes[#classes + 1] = cls end
    table.sort(classes)   -- stable plan between runs

    local queue, openRange, wholeIdx = {}, {}, nil
    local function levelTotal(lvl)
        local t = 0
        for _, cls in ipairs(classes) do t = t + (counts[cls][lvl] or 0) end
        return t
    end

    -- Упаковка диапазонов считается СВЕРХУ ВНИЗ (уровень приклеивается к
    -- диапазону, который кончается прямо над ним), а ПОРЯДОК ОБХОДА задаётся
    -- сортировкой в конце: владелец попросил начинать с 1-го уровня
    -- (07.12.2026); раньше скан шёл с потолка вниз.
    for lvl = ml, minLvl, -1 do
        local total = levelTotal(lvl)
        if total <= NSP_CONST.WHO_CAP then
            local idx = wholeIdx
            if idx and queue[idx].lo == lvl + 1 and ((queue[idx].n or 0) + total) <= NSP_CONST.WHO_CAP then
                queue[idx].lo = lvl
                queue[idx].n = (queue[idx].n or 0) + total
            else
                queue[#queue + 1] = { lo = lvl, hi = lvl, n = total }
                wholeIdx = #queue
            end
        else
            wholeIdx = nil
            for _, cls in ipairs(classes) do
                local n = counts[cls][lvl] or 0
                if n > 0 then
                    local idx = openRange[cls]
                    if idx and queue[idx].lo == lvl + 1 and ((queue[idx].n or 0) + n) <= NSP_CONST.WHO_CAP then
                        queue[idx].lo = lvl
                        queue[idx].n = (queue[idx].n or 0) + n
                    else
                        queue[#queue + 1] = {
                            base = WHO_TOKEN_CLASS .. '"' .. (loc[cls] or cls) .. '"',
                            lo = lvl, hi = lvl, n = n, cls = cls,
                        }
                        openRange[cls] = #queue
                    end
                else
                    local idx = openRange[cls]
                    if idx and queue[idx].lo > lvl + 1 then openRange[cls] = nil end
                end
            end
        end
    end
    -- Обход СНИЗУ ВВЕРХ (просьба владельца 07.12.2026): сначала 1-й уровень.
    -- Сортировка по (lo, base, hi) детерминирована — план совпадает между
    -- запусками, иначе продолжение после /reload шло бы другим порядком.
    table.sort(queue, function(a, b)
        if a.lo ~= b.lo then return a.lo < b.lo end
        local ab, bb = a.base or "", b.base or ""
        if ab ~= bb then return ab < bb end
        return a.hi < b.hi
    end)
    return queue
end

-- SCAN.Speed — поверхностный слой трёхступенчатой воронкой сверху вниз.
--
-- Ступени (решение пользователя 09.11.2026):
--   tier 1 — полоса уровней шириной 10, от капа вниз: 51-60, 41-50, 31-40 …
--   tier 2 — если полоса упёрлась в лимит 50 строк, она раскрывается ПО КЛАССАМ,
--            и снова полосами по 10 от верха (к-"Воин" 51-60, 41-50 …)
--   tier 3 — если и срез класса упёрся в лимит, к нему добавляется РАСА,
--            тоже полосой по 10 от верха
--
-- Раскрытие адаптивное: в разреженной полосе оно не происходит вовсе, поэтому
-- на живом сервере это десятки запросов, а не сотни. Сверху вниз — потому что
-- интерес к эндгейму выше, и прерванный прогон всё равно покрывает верх.
--
-- SCAN.SPEED_MAX — жёсткий потолок раскрытия. Без него «поверхностный
-- слой» на плотном сервере мог бы развернуться в большее число запросов, чем
-- полная перепись (~110). Потолок считается по числу ДОБАВЛЕННЫХ срезов, а не
-- по позиции в очереди: после /reload счётчик восстанавливается из SV.
SCAN.SPEED_BAND = 10    -- ширина полосы уровней на каждой ступени
SCAN.RACE_MIN_OBS = 30  -- минимум наблюдений расы, чтобы судить о её классах
SCAN.SPEED_MAX = 60     -- потолок раскрытия: surface layer не должен стать переписью

function SCAN.Speed(db, ml, band)
    band = band or SCAN.SPEED_BAND
    local queue = {}
    -- от капа вниз: hi = ml, ml-band, …; lo не меньше 1
    for hi = ml, 1, -band do
        local lo = math.max(1, hi - band + 1)
        queue[#queue + 1] = { lo = lo, hi = hi, tier = 1, kind = "level" }
    end
    return queue
end

-- SCAN.SpeedClasses — ступень 2: классы для одной полосы уровней.
-- Порядок фиксирован сортировкой: сохранённая очередь после /reload должна
-- совпадать с исходной, иначе прогон каждый раз идёт по-новому.
function SCAN.SpeedClasses(q)
    local names = {}
    -- cls (файловый ключ, напр. DRUID) нужен ступени 3: расы фильтруются по
    -- реально наблюдаемым комбинациям «класс × раса»
    for cls, locName in pairs(LOCALIZED_CLASS_NAMES_MALE or {}) do
        names[#names + 1] = { loc = locName, cls = cls }
    end
    table.sort(names, function(a, b) return a.loc < b.loc end)
    local out = {}
    for _, e in ipairs(names) do
        out[#out + 1] = { base = WHO_TOKEN_CLASS .. '"' .. e.loc .. '"',
            cls = e.cls,
            lo = q.lo, hi = q.hi, tier = 2, kind = "class", parentSet = q.parentSet }
    end
    return out
end

-- SCAN.RaceName — локализованное имя расы по файловому ключу.
-- Приоритет: написание, которое вернул сам сервер (learn.whoName), затем
-- эталонная таблица локали, затем выученные написания (только те, что в
-- алфавите клиента).
function SCAN.RaceName(db, raceFile)
    if not raceFile or raceFile == "" then return nil end
    local loc = (GetLocale and GetLocale()) or ""
    local learn = db and db.learn
    -- whoName накопительный, поэтому написание берётся только если оно
    -- выучено на ЭТОМ клиенте (whoNameLoc); у старых записей без метки —
    -- если алфавит совпадает с локалью. Иначе падаем на канон таблицы.
    if learn and learn.whoName and learn.whoName[raceFile] then
        local tag = learn.whoNameLoc and learn.whoNameLoc[raceFile]
        local okLoc = (tag ~= nil and tag == loc)
            or (tag == nil and NameFitsLocale(learn.whoName[raceFile], loc))
        if okLoc then return learn.whoName[raceFile] end
    end
    local locTable = RACE_BY_LOCALE[loc]
    if locTable then
        local name = locTable[raceFile]
        if name then return name end
    end
    if learn and learn.raceLoc2File then
        -- несколько написаний одной расы: предпочитаем НЕ женскую форму
        -- («Небеснорожденный», а не «Небеснорожденная»), затем — по алфавиту.
        -- Иначе выбор зависел бы от случайного порядка и не совпадал с тем
        -- именем, которое RaceFilterNames кладёт в очередь запросов.
        local best, bestFem
        for locName, rf in pairs(learn.raceLoc2File) do
            if rf == raceFile and NameFitsLocale(locName, loc) then
                local fem = IsFeminine(locName)
                if not best then
                    best, bestFem = locName, fem
                elseif bestFem and not fem then
                    best, bestFem = locName, fem
                elseif bestFem == fem and locName < best then
                    best = locName
                end
            end
        end
        return best
    end
    return nil
end

-- SCAN.ClassRaces — какие расы реально бывают у класса, по данным игроков.
-- Возвращает set локализованных имён. Пустой set = комбинации ещё не
-- наблюдались (тогда вызывающий берёт все расы фракции).
--
-- Зачем: на этом сервере комбинации НЕ классические (у Дворфа шаман и паладин,
-- у Нежити паладин, у Skyborne друид), поэтому статическая таблица «класс ×
-- раса» была бы неверной в обе стороны — и теряла бы существующие пары, и
-- генерировала заведомо пустые запросы.
function SCAN.ClassRaces(db, cls)
    local out = {}
    if not cls then return out end
    for _, pl in pairs((db and db.players) or {}) do
        if pl.class == cls and pl.race and pl.race ~= "" then
            local locName = SCAN.RaceName(db, pl.race)
            if locName then out[locName] = true end
        end
    end
    return out
end

-- SCAN.RaceObs — сколько раз раса вообще наблюдалась (любым классом).
-- Нужно, чтобы сужать список рас только по ДОСТАТОЧНОЙ выборке: иначе
-- получается замкнутый круг — пару не спросили, потому что не видели, а не
-- увидели, потому что не спросили. Для редкой/новой расы фильтр не применяем.
function SCAN.RaceObs(db)
    local out = {}
    for _, pl in pairs((db and db.players) or {}) do
        if pl.race and pl.race ~= "" then
            local locName = SCAN.RaceName(db, pl.race)
            if locName then out[locName] = (out[locName] or 0) + 1 end
        end
    end
    return out
end

-- SCAN.RaceNames — локализованные имена рас для расового среза КЛАССА.
--
-- Общий список для ОБЕИХ воронок: speed-ступень 3 (SCAN.SpeedRaces) и расовое
-- дробление переполненного среза в level-first плане (режим /nspy who).
-- Держать их на одном источнике обязательно: level-first раньше брал ВСЕ расы
-- фракции, и в очередь попадали пары вида «Друид × Орк», которых на сервере
-- нет (замечание пользователя 20.11.2026).
--
--   cls ~= nil → только расы, реально наблюдавшиеся ИМЕННО с этим классом,
--                плюс вылет для редких рас (см. SCAN.RACE_MIN_OBS);
--   cls == nil → все расы фракции (план из старого SV, класс не сохранён).
function SCAN.RaceNames(db, cls)
    local allowed = RaceFilterNames(db, PlayerFaction())
    local observed = cls and SCAN.ClassRaces(db, cls) or nil
    local hasObs = observed ~= nil and next(observed) ~= nil
    local obsCount = hasObs and SCAN.RaceObs(db) or nil
    local names = {}
    for locName in pairs(allowed) do
        -- Раса попадает в срез, если пара «класс × раса» уже наблюдалась ИЛИ
        -- выборка по расе слишком мала, чтобы судить (тогда лишний запрос
        -- дешевле пропущенной расы).
        if not hasObs or observed[locName]
            or (obsCount[locName] or 0) < SCAN.RACE_MIN_OBS then
            names[#names + 1] = locName
        end
    end
    table.sort(names)
    return names
end

-- SCAN.SpeedRaces — ступень 3: расы для одного среза класса и полосы уровней.
function SCAN.SpeedRaces(db, q)
    local names = SCAN.RaceNames(db, q.cls)
    local out = {}
    for _, locName in ipairs(names) do
        out[#out + 1] = { base = q.base, race = locName,
            lo = q.lo, hi = q.hi, tier = 3, kind = "race", parentSet = q.parentSet }
    end
    return out
end

-- SCAN.SpeedExpand — какие срезы добавить, когда срез упёрся в лимит.
-- Возвращает массив (возможно урезанный по бюджету) или nil, если раскрывать
-- нечего. Вынесено из обработчика ответа: воронку надо проверять тестом, а не
-- глазами по логу в игре.
function SCAN.SpeedExpand(db, q, left)
    if not q or not q.tier then return nil end
    if q.tier == 1 then return SCAN.SpeedClasses(q) end
    if q.tier == 2 then return SCAN.SpeedRaces(db, q) end
    return nil  -- tier 3 — предел детализации
end

-- SCAN.SpeedTrim — урезать список срезов по остатку бюджета (left).
-- nil, если бюджета нет вовсе.
function SCAN.SpeedTrim(slices, left)
    if not slices or #slices == 0 or not left or left <= 0 then return nil end
    if #slices <= left then return slices end
    for i = #slices, left + 1, -1 do table.remove(slices, i) end
    return slices
end

-- ============ scan persistence ============
-- A full level-first plan is ~110 queries, so one scan inevitably spans a
-- /reload or a relog. The queue therefore lives in SavedVariables: the next
-- /nspy who continues where the previous one stopped instead of starting from
-- the top level again. Only the remaining queue is stored; parentSet (the
-- name list used by the dead-filter guard) is dropped — it is per-branch
-- bookkeeping, up to 50 names per entry, and would bloat the SV file.
local SCAN_RESUME_MAX_AGE = 12 * 3600   -- s: older plans are stale, start fresh

local function CompactQueue(queue)
    local out = {}
    for i = 1, #queue do
        local q = queue[i]
        out[i] = { lo = q.lo, hi = q.hi, base = q.base, race = q.race,
            noSplit = q.noSplit, tier = q.tier, kind = q.kind, cls = q.cls }
    end
    return out
end

-- called on every queue change: SavedVariables are written on /reload and
-- logout, so whatever is here at that moment is what the next session resumes
function SaveScanState()
    local db = GetDB()
    if not whoScan then
        db.scan = nil
        return
    end
    db.scan = {
        zone = whoScan.zone,
        mode = whoScan.mode,
        suggest = whoScan.suggest or nil,
        route = whoScan.route or nil,
        sent = whoScan.sent or 0,
        results = whoScan.results or 0,
        added = whoScan.added or 0,
        splits = whoScan.splits or 0,
        raceSplits = whoScan.raceSplits or 0,
        speedSlices = whoScan.speedSlices or 0,
        started = whoScan.started,
        planVer = NSP_CONST.SCAN_PLAN_VER,
        total = whoScan.total or #whoQueue,
        queue = CompactQueue(whoQueue),
        updated = time(),
    }
end

-- returns the stored plan if it is still worth resuming
local function LoadScanState()
    local db = GetDB()
    local s = db.scan
    if type(s) ~= "table" or type(s.queue) ~= "table" or #s.queue == 0 then
        return nil
    end
    if tonumber(s.planVer) ~= (NSP_CONST.SCAN_PLAN_VER or 1) then
        -- план другой версии (например, до смены порядка обхода) не продолжаем:
        -- собранное остаётся в базе, но очередь строится заново
        db.scan = nil
        return nil
    end
    local age = time() - (tonumber(s.updated) or 0)
    if age > SCAN_RESUME_MAX_AGE or age < 0 then
        db.scan = nil
        return nil
    end
    return s
end

local function StartZoneScan(zone, manual, mode, suggest, forceNew, route)
    local db = GetDB()
    mode = mode or "level"
    if whoScan then
        return false, L("ERR_SCAN_RUNNING"):format(whoScan.zone)
    end
    if WhoPauseLeft() > 0 then
        return false, L("ERR_THROTTLE_PAUSE"):format(WhoPauseLeft())
    end

    -- resume the unfinished plan before building a new one: a full level-first
    -- scan is ~110 queries, so it almost never fits into one game session
    if not forceNew then
        local saved = LoadScanState()
        -- only resume a plan of the SAME kind: a saved "who" plan must not
        -- hijack "/nspy whoclass" (different mode, different slices)
        if saved and (saved.mode or "level") ~= (mode or "level") then
            saved = nil
        end
        if saved then
            whoQueue = saved.queue
            whoScan = {
                zone = saved.zone or zone,
                mode = saved.mode or mode,
                sent = saved.sent or 0,
                results = saved.results or 0,
                added = saved.added or 0,
                splits = saved.splits or 0,
                raceSplits = saved.raceSplits or 0,
                speedSlices = saved.speedSlices or 0,
                started = saved.started,
                total = saved.total or #whoQueue,
                suggest = (route ~= "hw") and (suggest or saved.suggest or nil) or nil,
                route = route or saved.route,
                resumed = true,
            }
            P(L("SCAN_RESUMED"):format(#whoQueue, whoScan.total))
            PumpWhoQueue()
            return true, L("QUERIES_FMT"):format(#whoQueue)
        end
    end

    whoQueue = {}
    local ml = MaxLevel()
    if mode == "class" then
        -- class slice: c-"mage" 1-80 (at the 50 cap — take as is)
        for _, locName in pairs(LOCALIZED_CLASS_NAMES_MALE or {}) do
            table.insert(whoQueue, { base = WHO_TOKEN_CLASS .. "\"" .. locName .. "\"", lo = 1, hi = ml })
        end
    elseif mode == "race" then
        -- race slice: r-"orc" 1-80; custom races — from the learned table
        local races = {}
        for locName in pairs(RaceFilterNames(db, PlayerFaction())) do races[#races + 1] = locName end
        table.sort(races)  -- стабильный план: очередь переживает /reload
        for _, locName in ipairs(races) do
            table.insert(whoQueue, { base = WHO_TOKEN_RACE .. "\"" .. locName .. "\"", lo = 1, hi = ml })
        end
    elseif mode == "speed" then
        whoQueue = SCAN.Speed(db, ml)
    else
        -- level-first plan (see SCAN.Level): levels from 1 up, classes
        -- inside each overfull level, races inside an overfull class+level
        whoQueue = SCAN.Level(db, ml)
        if #whoQueue == 0 then
            whoQueue = { { lo = 1, hi = ml } }
        end
    end
    if #whoQueue == 0 then
        return false, L("ERR_QUEUE_EMPTY")
    end
    whoScan = { zone = zone, mode = mode, sent = 0, results = 0, added = 0, started = time(),
        suggest = (route ~= "hw") and (suggest or nil) or nil, route = route or nil,
        total = #whoQueue }
    -- SetWhoToUi не вызываем: клиент блокирует её из аддона (попап «операция
    -- недоступна»). В assisted-режиме окно и так открыто — игрок жмёт лупу.
    SaveScanState()
    local fac = PlayerFaction()
    if fac then
        P(L("WHO_FACTION_COVER"):format(fac == "Alliance" and L("ALLIANCE") or L("HORDE")))
    end
    PumpWhoQueue()
    return true, L("QUERIES_FMT"):format(#whoQueue)
end

-- sameNameSet: do two replies contain exactly the same players?
-- Used to detect a server that ignores level ranges: a narrower query that
-- returns the parent's players verbatim proves the filter was not applied.
local function sameNameSet(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b or #a == 0 then return false end
    local left = {}
    for i = 1, #a do left[a[i]] = (left[a[i]] or 0) + 1 end
    for i = 1, #b do
        local n = left[b[i]]
        if not n or n < 1 then return false end
        left[b[i]] = n - 1
    end
    return true
end

local function HandleWhoList()
    local db = GetDB()
    if not C_FriendList or not C_FriendList.GetNumWhoResults then return end
    local okN, num = pcall(C_FriendList.GetNumWhoResults)
    if not okN or not num then return end
    db.debug.whoResults = num
    -- ⚠️ SetWhoToUi(false) может отдавать аддону пустые ответы: тогда скан «идёт»,
    -- но не собирает ничего. Ловим это по двум пустым ответам подряд в начале
    -- прогона и возвращаем окно — лучше мигающее окно, чем тихий ноль данных.
    local added = 0
    local names = {}   -- reply contents, for the dead-level-filter guard
    local x, y = PlayerXY()
    local ownZone = PlayerZone()
    local ownZoneId = PlayerZoneId()
    for i = 1, num do
        local okRow, errRow = pcall(function()
        local okI, info = pcall(C_FriendList.GetWhoInfo, i)
        if okI and info and info.fullName then
            -- one-time dump of raw /who entry fields into debug (beta field diagnostics)
            if not db.debug.whoSample then
                local parts = {}
                for k, v in pairs(info) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
                db.debug.whoSample = table.concat(parts, "; ")
            end
            local name = info.fullName:match("^([^%-]+)%-") or info.fullName
            names[#names + 1] = name
            local realm = PlayerRealm()  -- the suffix after the dash is unreliable; realm = current
            -- class: the beta has a ready filename field (MAGE); fallback — locale mapping
            local classFile = info.filename or ClassFileFromLocalized(info.classStr)
            -- race: from the learned table, then the classic mapping
            local raceLoc = info.raceStr
            local raceFile = (db.learn and db.learn.raceLoc2File and db.learn.raceLoc2File[raceLoc or ""])
                or RACE_LOCALE[raceLoc or ""]
            -- каноническое написание расы: сервер только что вернул его сам в
            -- ответе на /who, значит именно эту форму он понимает в фильтре
            -- р-"…". Для стандартных рас это мужская форма (Human), для
            -- кастомных — единственный способ узнать канон, не угадывая между
            -- «Небеснорожденный» и «Небеснорожденная». Используется в
            -- RaceFilterNames с высшим приоритетом.
            if raceFile and raceLoc and raceLoc ~= "" then
                db.learn = db.learn or {}
                db.learn.whoName = db.learn.whoName or {}
                db.learn.whoName[raceFile] = raceLoc
                -- в какой локали выучено (24.11.2026): whoName накопительный,
                -- а латинские локали по алфавиту неразличимы — без метки
                -- английский клиент брал немецкое «Mensch» из общего SV
                db.learn.whoNameLoc = db.learn.whoNameLoc or {}
                db.learn.whoNameLoc[raceFile] = (GetLocale and GetLocale()) or ""
            elseif raceLoc and raceLoc ~= "" then
                -- Раса пришла, но в наших таблицах её нет: без диагностики такие
                -- записи молча теряют расу И фракцию (/who отдаёт до 10% таких),
                -- а вместе с ними теряются комбинации «класс × раса» для
                -- фильтра /nspy who speed. Складываем написания в debug.
                db.debug.raceUnresolved = (db.debug.raceUnresolved or 0) + 1
                db.debug.raceSamples = db.debug.raceSamples or {}
                local samples = db.debug.raceSamples
                if not samples[raceLoc] then samples[raceLoc] = true end
            else
                -- сервер не прислал расу вовсе (raceStr пуст) — это другое:
                -- имя не выучить, пока клиент его не отдаст
                db.debug.raceEmpty = (db.debug.raceEmpty or 0) + 1
            end
            -- Один раз снимаем ВСЕ поля такой записи: нужно понять, приходит ли
            -- раса под другим ключом, чем raceStr, или её правда нет.
            if not raceFile and not db.debug.whoSampleNoRace then
                local parts = {}
                for k, v in pairs(info) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
                db.debug.whoSampleNoRace = table.concat(parts, "; ")
            end
            -- фракция: у стандартных рас она детерминирована справочником, у
            -- кастомных — только если раса наблюдалась ровно в одной фракции.
            -- Кросс-фракционной расе (Skyborne: есть и у Альянса, и у Орды)
            -- фракцию НЕ приписываем: раньше здесь выводилось «что запомнили
            -- последним», и ордынский Skyborne уезжал в базу как альянсовый.
            local faction = RACE_FACTION[raceFile or ""]
            if raceFile and not faction then
                local set = LearnedFactions(db, raceFile)
                if set and CountSet(set) == 1 then
                    faction = next(set)
                end
            end
            -- /who ВСЕГДА отдаёт только свою фракцию (проверено по данным: все
            -- who-записи однозначны по фракции). Если раса не распозналась,
            -- фракция всё равно известна — иначе игрок уезжает в базу без неё.
            faction = faction or PlayerFaction()
            -- player zone — from the /who reply (info.area), not our current one!
            -- zoneId из словаря клиента: /who отдаёт зону текстом и id не даёт.
            -- Раньше id ставился только когда зона совпадала с нашей (23.5%
            -- записей); словарь поднимает это почти до полного покрытия и
            -- позволяет отправлять в канал число вместо текста.
            local zone = info.area or ownZone
            local zoneId = (zone == ownZone) and ownZoneId or ZoneIdByName(zone)
            if UpsertPlayer(db, {
                key = name .. "-" .. realm,
                name = name,
                realm = realm,
                class = classFile,
                classLoc = info.classStr,
                level = info.level,
                faction = faction,
                race = raceFile,
                zone = zone,
                zoneId = zoneId,
                x = x,
                y = y,
                source = "who",
                silent = true,   -- a /who zone can yield dozens of players — don't spam chat
            }) then
                added = added + 1
            end
        end
        end)
        if not okRow then DbgErr("whoRow", errRow) end
    end
    db.debug.whoAdded = (db.debug.whoAdded or 0) + added
    -- hide the Who window only after our own scan, with a human-like delay
    -- (instant hiding after every reply is a bot pattern for the anti-cheat);
    -- in suggest mode we don't touch the window — the user clicks the magnifier on it
    if whoScan and whoScan.suggest then
        -- keep the window open
    elseif whoScan then
        C_Timer.After(1.5 + math.random() * 3, HideWhoFrame)
    end

    if whoScan then
        -- reply to the layered scan query
        local q = whoScan.current
        if q then q.answered = true end
        whoScan.results = whoScan.results + num
        whoScan.added = whoScan.added + added
        if num >= NSP_CONST.WHO_CAP and q then
            if q.tier then
                -- трехступенчатая воронка speed: полоса уровней → классы →
                -- расы. Раскрывается ТОЛЬКО переполненный срез и только пока
                -- не выбран потолок SCAN.SPEED_MAX.
                local left = SCAN.SPEED_MAX - (whoScan.speedSlices or 0)
                local slices = SCAN.SpeedTrim(SCAN.SpeedExpand(db, q, left), left)
                if slices then
                    for i = #slices, 1, -1 do table.insert(whoQueue, 1, slices[i]) end
                    whoScan.speedSlices = (whoScan.speedSlices or 0) + #slices
                    D(("/who: %d (cap) — speed tier %d → %d slices (%s %d-%d)"):format(
                        num, q.tier, #slices, q.kind or "?", q.lo, q.hi))
                elseif q.tier == 3 then
                    D(("/who: %d (cap) — speed race slice %s %d-%d taken as is"):format(
                        num, q.race or "?", q.lo, q.hi))
                else
                    D(("/who: %d (cap) — speed budget spent, %s %d-%d taken as is"):format(
                        num, q.base or "level", q.lo, q.hi))
                end
            elseif q.noSplit then
                -- старый план из прошлого SV: обрезанный срез не дробим
                D(("/who: %d (cap) — surface slice %s %d-%d taken as is"):format(
                    num, q.base or "level", q.lo, q.hi))
            elseif not (q.base and q.base:find(WHO_TOKEN_CLASS, 1, true)) then
                -- wide reply: split by CLASS first (a class is the smallest
                -- filter that is known to work everywhere). The file key rides
                -- along: a class slice that later overflows a single level is
                -- split by race, and that split filters races by this key.
                local sub = 0
                for cls, locName in pairs(LOCALIZED_CLASS_NAMES_MALE or {}) do
                    table.insert(whoQueue, 1, { base = WHO_TOKEN_CLASS .. '"' .. locName .. '"',
                        cls = cls, lo = q.lo, hi = q.hi, parentSet = names })
                    sub = sub + 1
                end
                D(("/who: %d (cap) — splitting %d-%d into %d class slices"):format(num, q.lo, q.hi, sub))
            elseif q.lo < q.hi then
                -- class slice overflowed: split its level range in half. The
                -- split is recursive, so a dense class narrows down to single
                -- levels (level+class always fits the 50 cap: measured max is
                -- 41 players per class per level) while a sparse one stays wide
                -- and costs no extra clicks.
                --
                -- Guard: a child that returns the very same players as its
                -- parent means the server did not apply the range at all
                -- (10.10.2026 a beta build behaved like that). Then there is
                -- nothing to narrow — stop the branch instead of burning
                -- clicks on identical replies.
                if q.parentSet and sameNameSet(names, q.parentSet) then
                    whoScan.deadFilter = (whoScan.deadFilter or 0) + 1
                    D(("/who: %d (cap) — %s %d-%d returned the parent's players; level filter is not applied, branch stopped")
                        :format(num, q.base or "?", q.lo, q.hi))
                else
                    local mid = math.floor((q.lo + q.hi) / 2)
                    -- depth-first: the lower half goes first, so a partial run
                    -- still covers the levels most players actually occupy.
                    -- cls MUST travel with the halves: the race split below
                    -- filters races by the class, and without it the branch
                    -- degrades to "every race of the faction" — pairs such as
                    -- Друид × Орк that the server does not have.
                    table.insert(whoQueue, 1, { base = q.base, cls = q.cls, lo = mid + 1, hi = q.hi, parentSet = names })
                    table.insert(whoQueue, 1, { base = q.base, cls = q.cls, lo = q.lo, hi = mid, parentSet = names })
                    whoScan.splits = (whoScan.splits or 0) + 1
                    D(("/who: %d (cap) — %s %d-%d → %d-%d + %d-%d")
                        :format(num, q.base or "?", q.lo, q.hi, q.lo, mid, mid + 1, q.hi))
                end
            elseif not q.race and q.base then
                -- class + single level still overflows: split by RACE. Only a
                -- handful of pairs are that dense (measured max 78 players for
                -- one class on one level), so this tier costs ~10 extra queries
                -- and closes the last gap in coverage.
                --
                -- Races come from SCAN.RaceNames(db, q.cls): only the ones that
                -- actually occur with THIS class. Taking every faction race here
                -- produced queries for pairs the server does not have (Друид ×
                -- Орк) — each of them burns a click and a throttling slot.
                local races = SCAN.RaceNames(db, q.cls)
                local sub = 0
                for _, locName in ipairs(races) do
                    table.insert(whoQueue, 1, { base = q.base, cls = q.cls, race = locName,
                        lo = q.lo, hi = q.hi, parentSet = names })
                    sub = sub + 1
                end
                whoScan.raceSplits = (whoScan.raceSplits or 0) + 1
                D(("/who: %d (cap) — %s level %d → %d race slices (%s)")
                    :format(num, q.base, q.lo, sub, table.concat(races, ", ")))
            else
                -- race slice overflowed too: nothing narrower exists
                D(("/who: %d (cap) — %s level %d alone is overfull, taking what we get")
                    :format(num, q.race or q.base or "?", q.lo))
            end
        end
        PumpWhoQueue()
    else
        -- reply to a standalone general query
        if added > 0 then
            D(("/who %s: list %d, new %d"):format(
                (whoScan and whoScan.zone) or "?", num, added))
        end
        -- auto-start of the programmatic scan was REMOVED (1.5.0): since build
        -- 70291 programmatic /who is dead (hardware gate) — offer the assisted
        -- mode instead
        if num >= NSP_CONST.WHO_CAP then
            D(("/who: full reply (%d) — more data exists. /nspy suggest types queries, you click search"):format(num))
        end
    end
end

-- Observe nameplate CVars for diagnostics; never change a player's settings.
local NAMEPLATE_CVARS = { "nameplateShowFriends", "nameplateShowEnemies", "nameplateShowAll" }

local function EnsureNameplates(db)
    for _, cvar in ipairs(NAMEPLATE_CVARS) do
        local ok, value = pcall(GetCVar, cvar)
        if not ok then
            db.debug.cvarErr = (db.debug.cvarErr or 0) + 1
        else
            db.debug["cv_" .. cvar] = tostring(value)
        end
    end
end

local function ScanNameplates()
    local plates, players = 0, 0
    for i = 1, 40 do
        local unit = "nameplate" .. i
        if UnitExists(unit) then
            plates = plates + 1
            if UnitIsPlayer(unit) then
                players = players + 1
                Record(unit)
            end
        end
    end
    return plates, players
end

local function ScheduleTick()
    C_Timer.After(NSP_CONST.TICK_SECONDS, function()
        local db = GetDB()
        -- Счётчик тиков ДЛЯ РАСПИСАНИЙ живёт в памяти (peerStats.tick): db.debug
        -- — наблюдаемое поле, его чистит prune по белому списку, и завязывать на
        -- него логику нельзя (сброс/удаление ключа меняет расписание молча).
        -- Счётчик тиков остаётся ТОЛЬКО для наблюдаемости: это номер срабатывания,
        -- а не секунды (C_Timer.After даёт дрейф). Расписания считаются по time()
        -- — unix-секундам: «прошло ли >= N секунд» (владелец, 14.12.2026).
        local nowT = time()
        peerStats.tick = (peerStats.tick or 0) + 1
        db.debug.ticks = (db.debug.ticks or 0) + 1   -- для SV: видно, что тик идёт
        db.debug.lastTickAt = nowT
        -- Раз в N секунд: true, если отметка устарела (или её ещё нет); отметка
        -- сдвигается на nowT, чтобы не срабатывать дважды подряд.
        local function PeerDue(key, period)
            local last = peerStats[key]
            if last and (nowT - last) < period then return false end
            peerStats[key] = nowT
            return true
        end
        local ok, plates, players = pcall(ScanNameplates)
        if ok then
            db.debug.lastPlates = plates
            db.debug.lastPlayers = players
        else
            -- ⚠️ pcall отдаёт ТЕКСТ ошибки вторым значением, а он раньше
            -- терялся: в SV оставался только счётчик scanErr (живой 14.12.2026:
            -- scanErr=63), и причину нельзя было узнать ни по файлу, ни по
            -- логам клиента — в Errors/ дампов нет, ошибка проглочена pcall.
            -- Поэтому пишем и счётчик, и текст (короткий, чтобы не раздувать SV).
            db.debug.scanErr = (db.debug.scanErr or 0) + 1
            db.debug.scanErrLast = tostring(plates):sub(1, 180)
            DbgErr("nameplate", plates)
        end
        if PeerDue("nextNameplates", 30) then
            EnsureNameplates(db)
        end
        -- Смена суток UTC: имя канала меняется, старый надо оставить, новый
        -- создать. Проверяем раз в 30 с (каждый 15-й тик по 2 с): переключение
        -- не обязано быть посекундным, а вызов GetServerTime каждый тик — лишний
        -- шум (решение владельца, 14.12.2026).
        if PeerDue("nextDayCheck", 30) and type(NspChanEnsure) == "function" then
            -- Всё «канал жив? / сутки сменились? / пора повторить?» — в машине
            -- состояния (NspChanEnsure): она смотрит на подтверждение сервера,
            -- а не на память chanDay (после /reload она пуста), и сама держит
            -- backoff повторов входа.
            local okC, errC = pcall(NspChanEnsure)
            if not okC then DbgErr("chanTick", errC) end
        end
        if PeerDue("nextGuild", NSP_CONST.GUILD_REFRESH or 3600) then
            RequestGuildRoster()
        end
        -- digest into the ring every 5 min (1.5.1): SV shows who feeds the database
        if PeerDue("nextDigest", 300) then
            local n, parts = 0, {}
            for _ in pairs(db.players) do n = n + 1 end
            for k, v in pairs(db.debug.src or {}) do parts[#parts + 1] = k .. "=" .. v end
            table.sort(parts)
            D(("digest: db %d, session +%d, src[%s]"):format(
                n, newThisSession,
                #parts > 0 and table.concat(parts, ",") or "-"))
        end
        -- Journal heartbeat, once a minute: playtime and zone time are
        -- accumulated live so a killed client does not lose the session
        -- (the next login closes it at the last beat).
        if NSP_JOURNAL and PeerDue("nextJournal", 60) then
            local okJ, errJ = pcall(NSP_JOURNAL.Beat, db, PlayerZone(), PlayerZoneId())
            if not okJ then DbgErr("journalBeat", errJ) end
        end
        ScheduleTick()
    end)
end

local function CountPlayers()
    local n = 0
    for _ in pairs(GetDB().players) do
        n = n + 1
    end
    return n
end

-- Сколько РАЗНЫХ ключей в таблице счётчиков. Префикс Nsp: глобалы общие для всех
-- аддонов, и голое CountKeys рано или поздно столкнётся с чужим.
function NspCountKeys(t)
    if type(t) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

local function DebugSummary(db)
    local d = db.debug or {}
    local age = d.lastTickAt and (time() - d.lastTickAt) or -1
    return ("ticks: %d (last %ds ago), plates/players in tick: %s/%s, " ..
           "PLATE_ADDED events: %d, CVar: friends=%s enemies=%s all=%s, " ..
           "/who: last list %d, new %d, scan/CVar errors %d/%d, " ..
           "tokens: %s%s%s (%s, locale %s)"):format(
        d.ticks or 0, age < 0 and 9999 or age,
        tostring(d.lastPlates or "?"), tostring(d.lastPlayers or "?"),
        d.addedEvents or 0,
        tostring(d.cv_nameplateShowFriends or "?"),
        tostring(d.cv_nameplateShowEnemies or "?"),
        tostring(d.cv_nameplateShowAll or "?"),
        d.whoResults or 0, d.whoAdded or 0,
        d.scanErr or 0, d.cvarErr or 0,
        WHO_TOKEN_ZONE, WHO_TOKEN_CLASS, WHO_TOKEN_RACE, WHO_TOKEN_SRC, GetLocale())
end

-- NSP_RECENT — список ПОСЛЕДНИХ записей для окна статистики (26.11.2026).
--
-- Решение владельца: держать не всю базу, а список последних N (500 — ровно
-- столько, сколько показывается); новая запись встаёт на своё место по
-- времени, хвост вытесняется. Сортировки в окне нет вообще.
--
-- Замер на живом SV (61 435 записей): пересборка полного порядка 70 мс, и это
-- платилось на каждое открытие/смену фильтра. Вставка в буфер из 500 — единицы
-- микросекунд, потому что сдвиг делает table.insert в C.
--
-- Что это меняет для пользователя (согласовано): фильтр по классу/реалму ищет
-- ВНУТРИ последних 500, поэтому при редком фильтре строк меньше, чем могло бы
-- быть по всей базе. Обычный список (без фильтра) полон — 500 из 500.
--
-- База игроков при этом НЕ уменьшается: выгрузка на сайт, парсеры и статистика
-- работают по db.players как раньше. Буфер — только для показа.
-- global: в главном чанке 197 локалов из 200.
NSP_RECENT = { list = {}, max = 500, dirty = true }

-- NspRecentBuild() — построить буфер из базы (первый показ, загрузка SV,
-- массовые изменения). Единственное место, где происходит сортировка.
function NspRecentBuild(db)
    local st = NSP_RECENT
    st.max = NSP_CONST.MAX_ROWS
    local players = (db or GetDB()).players or {}
    local all, n = {}, 0
    for key, p in pairs(players) do
        local v = NspEffectiveTime(p)
        if v > 0 then
            n = n + 1
            all[n] = { v = v, p = p, key = key }
        end
    end
    table.sort(all, function(a, b)
        if a.v == b.v then return (a.p.name or "") < (b.p.name or "") end
        return a.v > b.v
    end)
    local list = {}
    for i = 1, math.min(n, st.max) do list[i] = all[i] end
    st.list = list
    st.dirty = false
    return list
end

-- NspEffectiveTime(p) — по какому времени запись стоит в списке.
--
-- Своя встреча даёт lastSeen; у записи, которую мы никогда не видели сами
-- (пришла по каналу обмена), lastSeen = 0, и её единственное время — peerAt.
-- Раньше буфер брал ТОЛЬКО lastSeen, поэтому peer-записи в него не попадали
-- вовсе: вкладка «Обмен новые» была пустой, а в «Свежих» их не было никогда
-- (возраст считался от нуля). global: в главном чанке 195 локалов из 200.
function NspEffectiveTime(p)
    if type(p) ~= "table" then return 0 end
    local ls = tonumber(p.lastSeen) or 0
    if ls > 0 then return ls end
    return tonumber(p.peerAt) or 0
end

-- NspRecentTouch(key, entry) — запись обновилась: вставить/переставить её.
-- Вызывается из UpsertPlayer при СОЗДАНИИ записи, при обновлении встречи и при
-- обновлении peerAt, поэтому буфер всегда актуален без пересортировки.
function NspRecentTouch(key, entry)
    local st = NSP_RECENT
    if st.dirty or not key or type(entry) ~= "table" then return end
    local v = NspEffectiveTime(entry)
    if v <= 0 then return end
    local list = st.list
    -- Уже в буфере? Тогда сначала убрать со старого места (обновилось время).
    local at = nil
    for i = 1, #list do
        if list[i].key == key then at = i break end
    end
    if at and at == 1 and (tonumber(list[1].v) or 0) >= v then return end
    if at then table.remove(list, at) end
    -- Позиция вставки: бинарный поиск по убыванию времени.
    local lo, hi = 1, #list + 1
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if (tonumber(list[mid].v) or 0) >= v then lo = mid + 1 else hi = mid end
    end
    -- Хвост вытесняется: в списке не больше st.max записей.
    if lo > st.max then return end
    table.insert(list, lo, { v = v, p = entry, key = key })
    if #list > st.max then table.remove(list, #list) end
end

-- NspRecentInvalidate() — после массовых изменений (prune, миграции) буфер
-- мог разойтись с базой; проще перестроить на следующем показе, чем ловить
-- расхождение в пяти местах.
function NspRecentInvalidate()
    NSP_RECENT.dirty = true
end

-- NspBaseList(db, key) — порядок для окна.
--
-- lastSeen: готовый буфер, без сортировки.
-- peerAt: вкладка «Обмен новые» сортирует ТОЛЬКО буфер (500 элементов) — на
-- всей базе это было бы 70 мс, здесь доли миллисекунды.
function NspBaseList(db, key)
    key = key or "lastSeen"
    local st = NSP_RECENT
    if st.dirty or #st.list == 0 then NspRecentBuild(db) end
    if key == "lastSeen" then
        local out = {}
        for i = 1, #st.list do out[i] = st.list[i].p end
        return out
    end
    -- Другой ключ (peerAt): пересортировать копию буфера. Он маленький.
    local tmp = {}
    for i = 1, #st.list do
        local p = st.list[i].p
        tmp[i] = { v = tonumber(p[key]) or 0, p = p, nm = p.name }
    end
    table.sort(tmp, function(a, b)
        if a.v == b.v then return (a.nm or "") < (b.nm or "") end
        return a.v > b.v
    end)
    local out = {}
    for i = 1, #tmp do out[i] = tmp[i].p end
    return out
end

-- NspTopPlayers(db, key, limit, accept) — верхние `limit` из готового порядка.
--
-- accept (фильтр видимости) применяется ПРОХОДОМ по уже отсортированному
-- списку: никакой повторной сортировки. Это даёт «N самых свежих ИЗ
-- ПОДХОДЯЩИХ» за один линейный проход.
--
-- Записи без встречи (ключ = 0) в базовый список не входят: их 41 550 из
-- 61 435, до топа они не достают. Но если подходящих меньше `limit` (свежая
-- установка, редкий фильтр), добираем их вторым проходом — иначе на маленькой
-- базе исчезли бы все peer-записи, у которых нет нашей встречи.
function NspTopPlayers(db, key, limit, accept)
    key = key or "lastSeen"
    limit = tonumber(limit)
    -- С 04.12.2026 предел списка задаётся ВРЕМЕНЕМ вкладки (сессия / пять минут /
    -- вся база), а не числом строк: `limit == nil` означает «все подходящие».
    -- Буфер показа тут не нужен — он кэш «топ-N» и к другому ключу сортировки
    -- не приспособлен (флуд /who вытеснял из него записи канала целиком), —
    -- поэтому база обходится один раз, а список сортируется по ключу вкладки.
    -- Предохранитель LIST_MAX остаётся ТОЛЬКО от абсурда (сотни тысяч строк),
    -- это не продуктовое ограничение.
    if not limit then
        local t0 = (type(NspNow) == "function" and NspNow()) or 0
        local players = (db and db.players) or {}
        local byPeer = (key == "peerAt")
        -- ── Ограниченный отбор вместо полной сортировки (08.12.2026) ───────────
        -- Замер: перебор+сортировка всех подходящих (10 917) стоил 85 мс на
        -- КАЖДУЮ перерисовку окна. А показывать больше LIST_TOP строк бессмысленно:
        -- в видимой области ~26 строк, остальное — прокрутка, а для поиска по
        -- имени теперь есть поле и /nspy find. Поэтому держим мин-кучу на K
        -- лучших: один проход, K записей в памяти, сортируется только верхушка.
        local K = tonumber(NSP_CONST.LIST_TOP) or 800
        if K < 30 then K = 30 end
        local hv, hp, hn = {}, {}, 0   -- мин-куча по времени: hv[1] — самая старая из отобранных
        local function heapLess(i, j) return hv[i] < hv[j] end
        local function heapSwap(i, j)
            hv[i], hv[j] = hv[j], hv[i]
            hp[i], hp[j] = hp[j], hp[i]
        end
        local function heapUp(i)
            while i > 1 do
                local par = math.floor(i / 2)
                if heapLess(i, par) then heapSwap(i, par); i = par else break end
            end
        end
        local function heapDown(i)
            while true do
                local l, r, m = i * 2, i * 2 + 1, i
                if l <= hn and heapLess(l, m) then m = l end
                if r <= hn and heapLess(r, m) then m = r end
                if m == i then break end
                heapSwap(i, m)
                i = m
            end
        end
        local n = 0
        for _, p in pairs(players) do
            if not accept or accept(p) then
                n = n + 1
                local v = byPeer and (tonumber(p.peerAt) or 0) or NspEffectiveTime(p)
                if hn < K then
                    hn = hn + 1
                    hv[hn] = v
                    hp[hn] = p
                    heapUp(hn)
                elseif v > hv[1] then
                    hv[1] = v
                    hp[1] = p
                    heapDown(1)
                end
            end
        end
        local rows = {}
        for i = 1, hn do rows[i] = { v = hv[i], p = hp[i] } end
        table.sort(rows, function(a, b)
            if a.v == b.v then return (a.p.name or "") < (b.p.name or "") end
            return a.v > b.v
        end)
        local out = {}
        for i = 1, hn do out[i] = rows[i].p end
        -- Замер (08.12.2026): окно фризило «через одинаковый интервал» — надо
        -- видеть, сколько стоят перебор базы и отбор верхушки, а не догадываться.
        if t0 > 0 and type(db) == "table" and type(db.debug) == "table" then
            local ms = math.floor(((type(NspNow) == "function" and NspNow() or 0) - t0) + 0.5)
            if ms > (tonumber(db.debug.winListMs) or 0) then db.debug.winListMs = ms end
            db.debug.winListN = n
            db.debug.winFilter = tostring(key)
            db.debug.winShown = hn
        end
        return out, n
    end
    local base = NspBaseList(db, key)
    local out, m, seen = {}, 0, {}
    for i = 1, #base do
        local p = base[i]
        if not accept or accept(p) then
            m = m + 1
            out[m] = p
            seen[p] = true
            if m >= limit then return out, m end
        end
    end
    if m < limit then
        -- Добор из ВСЕЙ базы (04.12.2026) — но ТОЛЬКО для вкладки обмена.
        --
        -- Почему не для всех ключей: фильтры по классу и реалму сознательно
        -- платят «старые записи вне последних 500 не показываем» — это цена
        -- отсутствия полного прохода по базе на каждый клик, и владелец уже
        -- жаловался на фризы при фильтрах (tests/test_window_perf.py держит
        -- это правило). У вкладки обмена цена другая: буфер упорядочен по
        -- ЭФФЕКТИВНОМУ времени, а её ключ — peerAt, поэтому флуд /who
        -- (`lastSeen = сейчас`) вытесняет записи канала целиком. Живой замер
        -- 04.12: из 56 подходящих в буфере осталось 3, и таб показывал ноль
        -- ровно тогда, когда игрок активнее всего заполнял базу.
        -- Проверка `seen` остаётся обязательной: одна и та же запись приходит и
        -- из буфера, и из базы, а ключ сортировки у вкладок разный.
        local players = (db and db.players) or {}
        local extra, n = {}, 0
        local byPeerAt = (key == "peerAt")
        for _, p in pairs(players) do
            if not seen[p] then
                local okMatch = (not accept or accept(p))
                -- Для вкладки обмена годится любая подходящая запись; для
                -- остальных — прежний добор записей без времени (эффективное
                -- = 0), они в буфер не попадают по определению.
                if okMatch and (byPeerAt or NspEffectiveTime(p) <= 0) then
                    n = n + 1
                    extra[n] = p
                    seen[p] = true
                end
            end
        end
        if n > 0 then
            -- Ключ вкладки: peerAt у «Обмена», иначе эффективное время (своя
            -- встреча, при её отсутствии — время пакета).
            local function orderValue(p)
                if key == "peerAt" then return tonumber(p.peerAt) or 0 end
                return NspEffectiveTime(p)
            end
            for i = 1, n do out[m + i] = extra[i] end
            m = m + n
            -- Сортируется ОБЪЕДИНЕНИЕ, а не только добор: запись вне буфера
            -- может быть свежее по ключу вкладки, и приклеивание её в хвост
            -- дало бы список не по порядку.
            table.sort(out, function(a, b)
                local va, vb = orderValue(a), orderValue(b)
                if va == vb then return (a.name or "") < (b.name or "") end
                return va > vb
            end)
            if m > limit then
                for i = m, limit + 1, -1 do out[i] = nil end
                m = limit
            end
        end
        return out, m
    end
    return out, m
end

-- ============ UI ============
-- Fonts (16.10.2026): use the client's own font object, period. Measured on
-- the ruRU beta: explicit SetFont() on ANY file path renders nothing during
-- the first ~10-20s after a cold login (and FRIZQT__.TTF never renders at
-- all), while GameFontNormal renders Cyrillic from second zero. No bundled
-- TTF, no polling, no repaint hacks. GameFontNormal also matches the client's
-- locale (native CJK/Korean fonts on zhCN/koKR clients).
-- ApplyFont honours the requested size — through Blizzard FONT OBJECTS, never
-- through SetFont(path, size): an explicit file path renders nothing for the
-- first 10-20s after a cold login on this client (FRIZQT__.TTF never renders at
-- all), while a font object renders Cyrillic from second zero.
--
-- Until 09.11.2026 the size argument was ignored outright: every label rendered at
-- GameFontNormal, so "the realm tag is 8pt against a 12pt name" was a fiction and
-- no text in the window could be made smaller. Sizes <= 9 now map to the client's
-- own small font object, >= 14 to the large one, with a fallback to normal.
-- Global on purpose: the main chunk is at the Lua 5.1 ceiling of 200 locals.
-- NspFoldCase(s) — привести к нижнему регистру ASCII И кириллицу.
--
-- Зачем не string.lower: в Lua 5.1 он знает только латиницу, поэтому «Джага»
-- остаётся с заглавной Д, и поиск по «джага» ничего не находит. На Forever имена
-- русские (в базе: «Сваргод Громорек», «Джага Джага»), так что без своей таблицы
-- поиск молча не работал бы именно там, где нужен.
-- Глобал, а не local: в главном чанке 197 локалов из 200.
NSP_FOLD = nil
-- NspNow() — миллисекунды для замеров.
-- ⚠️ GetTime() в этом клиенте отдаёт ЦЕЛЫЕ секунды (замер 08.12.2026: все
-- длительности вышли 0), поэтому сначала debugprofilestop() — он в мс.
function NspNow()
    if type(debugprofilestop) == "function" then
        local ok, v = pcall(debugprofilestop)
        if ok and type(v) == "number" then return v end
    end
    if type(GetTime) == "function" then
        local ok, v = pcall(GetTime)
        if ok and type(v) == "number" then return v * 1000 end
    end
    return 0
end

function NspFoldCase(s)
    s = tostring(s or "")
    if NSP_FOLD == nil then
        NSP_FOLD = {}
        local up = "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
        local lo = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
        for i = 1, #up, 2 do
            NSP_FOLD[up:sub(i, i + 1)] = lo:sub(i, i + 1)
        end
    end
    local out, i, n = {}, 1, #s
    while i <= n do
        local b = s:byte(i)
        if b and b < 128 then
            if b >= 65 and b <= 90 then
                out[#out + 1] = string.char(b + 32)
            else
                out[#out + 1] = string.char(b)
            end
            i = i + 1
        else
            local pair = s:sub(i, i + 1)
            out[#out + 1] = NSP_FOLD[pair] or pair
            i = i + 2
        end
    end
    return table.concat(out)
end

function FontObjectFor(size)
    local n = tonumber(size) or 12
    -- Threshold 7, not 9: sizes 8 and 9 are used by the column headers, metric
    -- cards, class bars and counters, and mapping them to the small object shrank
    -- the whole window. Only genuinely secondary text (7) is small.
    if n <= 7 then
        return _G.GameFontNormalSmall or _G.GameFontHighlightSmall or GameFontNormal
    elseif n >= 14 then
        return _G.GameFontNormalLarge or _G.GameFontHighlightLarge or GameFontNormal
    end
    return GameFontNormal
end

local function ApplyFont(fs, size, flags)
    local obj = FontObjectFor(size)
    if obj and fs.SetFontObject then
        pcall(fs.SetFontObject, fs, obj)
    end
end

local function NewText(parent, size, r, g, b)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    ApplyFont(fs, size)
    fs:SetTextColor(r or 1, g or 1, b or 1, 1)
    return fs
end

local function ClassColorRGB(classFile)
    if classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] then
        local c = RAID_CLASS_COLORS[classFile]
        return c.r or 1, c.g or 1, c.b or 1
    end
    return 1, 1, 1
end

-- Клавиатурный захват в бою (15.11.2026). Во время combat lockdown клиент
-- запрещает SetPropagateKeyboardInput и отвечает ADDON_ACTION_BLOCKED — в живом
-- SV такая блокировка уже была (NearbySpyHubWindow). Вызов всё равно ничего не
-- делал, но поднимал ложную тревогу в диагностике и разносил taint, поэтому в
-- бою его пропускаем и считаем в db.debug.kbLockdown. global: чанк у предела
-- в 200 локалов.
function NspKeyboardPropagate(frame, value)
    if type(frame) ~= "table" or not frame.SetPropagateKeyboardInput then return end
    if InCombatLockdown and InCombatLockdown() then
        local ok, db = pcall(GetDB)
        if ok and type(db) == "table" and type(db.debug) == "table" then
            db.debug.kbLockdown = (db.debug.kbLockdown or 0) + 1
            if not db.debug.kbLockdownLogged then
                db.debug.kbLockdownLogged = true
                D("keyboard capture skipped: combat lockdown (client blocks it anyway)")
            end
        end
        return
    end
    pcall(frame.SetPropagateKeyboardInput, frame, value)
end

-- Opaque underlay for every addon window (18.10.2026): on the beta the
-- template's Bg can render transparent, so an overlapping window shows
-- whatever window is behind it ("окна смешиваются"). Sublayer -7 keeps the
-- template's own bg (where it renders) on top; where it doesn't, this solid
-- color shows instead. pcall: cosmetic only, must never abort a window build.
local function SolidUnderlay(frame)
    local ok = pcall(function()
        local t = frame:CreateTexture(nil, "BACKGROUND", -7)
        t:SetAllPoints()
        t:SetColorTexture(0.03, 0.025, 0.02, 1)
    end)
    if not ok then
        pcall(function()
            local t = frame:CreateTexture(nil, "BACKGROUND")
            t:SetAllPoints()
            t:SetColorTexture(0.03, 0.025, 0.02, 1)
        end)
    end
end

-- Stacking helpers, method-existence guarded: this client cuts APIs before
-- (debug lib, combat log), and a cosmetic call aborting BuildWindow leaves a
-- window with chrome but no content.
local function StackWindow(frame, level)
    if frame.SetToplevel then
        local ok, err = pcall(frame.SetToplevel, frame, true)
        if not ok then DbgErr("toplevel", err) end
    end
    if frame.SetFrameLevel then
        local ok, err = pcall(frame.SetFrameLevel, frame, level)
        if not ok then DbgErr("framelevel", err) end
    end
end

-- Command help is a separate, read-only window; never put help into an EditBox.
local HELP_COMMANDS = {
    "/nspy [show]", "/nspy help", "/nspy suggest",
    "/nspy who", "/nspy announce",
    "/nspy peer on", "/nspy peer off", "/nspy peer new",
    -- ask и askall из справки УБРАНЫ по просьбе владельца (29.11.2026): это
    -- команды для обмена базами между своими установками, а не то, что ищут в
    -- общем списке команд окна.
    "/nspy reset", "/nspy server", "/nspy menu",
    "/nspy minimap", "/nspy settings", "/nspy me",
    "/nspy builds",
}

local HELP_TEXT = {
    enUS = { "Player window", "This command list", "Assisted /who: you click search; repeat to stop", "Assisted wide /who: you click search", "Toggle new-encounter chat messages", "Join the optional player-sharing channel", "Leave the channel and clear pending sends", "What the channel delivered - new to us only", "Clear the player database", "Server census window (needs NearbySpy_Data)", "Menu window (hub)", "Show/hide the minimap button", "Settings window (peer sharing)", "This character's journal: playtime, zones, encounters, level", "Who changed talent builds (detected on new encounters)" },
    zhCN = { "玩家窗口", "命令列表", "辅助 /who：点击搜索；再次输入可停止", "辅助广域 /who：点击搜索", "切换新遇见玩家的聊天提示", "加入可选的玩家共享频道", "退出频道并清空待发队列", "频道带来的新记录（仅新增）", "清空玩家数据库", "服务器普查窗口(需要 NearbySpy_Data)", "菜单窗口 (hub)", "显示/隐藏小地图按钮", "设置窗口 (共享开关)", "本角色的日志：游戏时长、区域、遇见、等级", "谁更换了天赋（在新的相遇时检测）" },
    ruRU = { "Окно игроков", "Список команд", "Помощник /who: нажимай лупу; повтор — стоп", "Широкий /who: жми лупу", "Вкл/выкл сообщения о новых встречах", "Вступить в канал обмена игроками", "Покинуть канал и очистить очередь", "Что пришло из канала — только новые для нас", "Очистить базу игроков", "Окно ценза сервера (нужен NearbySpy_Data)", "Окно меню (hub)", "Показать/скрыть кнопку миникарты", "Окно настроек (обмен)", "Журнал персонажа: время в игре, зоны, встречи, уровень", "Кто менял билд талантов (видно при новой встрече)" },
    deDE = { "Spielerfenster", "Befehlsübersicht", "Assistiertes /who: Suche anklicken; erneut = Stopp", "Breites /who: Suche anklicken", "Meldungen über neue Begegnungen umschalten", "Optionalem Austauschkanal beitreten", "Kanal verlassen und Warteschlange leeren", "Was der Kanal geliefert hat - nur neue für uns", "Spielerdatenbank leeren", "Server-Zensusfenster (benötigt NearbySpy_Data)", "Menüfenster (Hub)", "Minimap-Button ein-/ausblenden", "Einstellungsfenster (Peer-Austausch)", "Journal dieses Charakters: Spielzeit, Zonen, Begegnungen, Stufe", "Wer den Talentbuild geändert hat (bei neuer Begegnung erkannt)" },
    frFR = { "Fenêtre des joueurs", "Liste des commandes", "/who assisté : cliquer sur recherche ; répéter pour arrêter", "/who large assisté : cliquer recherche", "Activer/désactiver les annonces de rencontres", "Rejoindre le canal de partage facultatif", "Quitter le canal et vider la file", "Ce que le canal a livré - nouveaux uniquement", "Effacer la base des joueurs", "Fenêtre de recensement (nécessite NearbySpy_Data)", "Fenêtre de menu (hub)", "Afficher/masquer le bouton de la minicarte", "Fenêtre des réglages (partage peer)", "Journal du personnage : temps de jeu, zones, rencontres, niveau", "Qui a changé de build de talents (détecté à la nouvelle rencontre)" },
    koKR = { "플레이어 창", "명령어 목록", "보조 /who: 검색 클릭, 다시 입력하면 중지", "보조 전체 /who: 검색 클릭", "새 만남 채팅 알림 전환", "선택적 플레이어 공유 채널 참가", "채널 나가기 및 전송 대기열 비우기", "채널에서 받은 신규 기록만", "플레이어 데이터베이스 삭제", "서버 센서스 창 (NearbySpy_Data 필요)", "메뉴 창 (허브)", "미니맵 버튼 표시/숨기기", "설정 창 (피어 공유)", "이 캐릭터의 일지: 플레이 시간, 지역, 만남, 레벨", "누가 특성을 바꿨는지 (새 만남에서 감지)" },
}
local EffectiveLocale -- forward: defined with the settings selectors below
local helpWin
-- Скролл, холст, подписи команд и ширины колонок — ОДНОЙ глобальной таблицей.
-- Не локалами: главный чанк уже стоит на потолке Lua 5.1 в 200 локалов, и пять
-- «удобных» локалов не дают файлу скомпилироваться вовсе («main function has
-- more than 200 local variables»).
NspHelp = {CMD_W = 155, DESC_W = 440}

-- Раскладка пересчитывается на КАЖДОМ показе, а не строится один раз.
-- Причины, обе — воспроизведённые дефекты:
--   • описания берутся из таблицы локали, поэтому их ВЫСОТА зависит от языка:
--     русская и немецкая строка переносится на две строки там, где английская
--     помещается в одну. Шаг 25 px при этом накладывал строки друг на друга;
--   • 22 команды при том же шаге давали последнюю строку на y = -574 при окне
--     высотой 480 — пять нижних строк рисовались ВНЕ рамки.
-- Теперь шаг = высота самой высокой части строки + отступ, высота холста = сумма
-- строк, а окно растёт под содержимое и упирается в потолок экрана; всё, что не
-- влезло, доступно скроллом.
function HelpLayout()
    local H = NspHelp
    if not helpWin or not H.content then return end
    local descriptions = HELP_TEXT[EffectiveLocale()] or HELP_TEXT.enUS
    local y = 0
    for i = 1, #HELP_COMMANDS do
        local cmd, desc = H.cmd[i], helpWin.__descRows[i]
        desc:SetText(descriptions[i] or "")
        local descH = OptTextHeight(desc, 26)
        local labH = OptTextHeight(cmd, 14)
        local rowH = (descH > labH) and descH or labH
        if cmd.ClearAllPoints then cmd:ClearAllPoints() end
        cmd:SetPoint("TOPLEFT", H.content, "TOPLEFT", 0, y)
        if desc.ClearAllPoints then desc:ClearAllPoints() end
        desc:SetPoint("TOPLEFT", H.content, "TOPLEFT", H.CMD_W + 7, y)
        y = y - rowH - 7
    end
    H.content:SetSize(H.CMD_W + H.DESC_W + 7, -y + 2)
    -- Открываем всегда с первой строки: иначе после листания окно
    -- открывается «в середине», и первая же команда выглядит пропавшей.
    if H.scroll then pcall(function() H.scroll:SetVerticalScroll(0) end) end
    -- Потолок высоты — экран, а не константа: на 1366x768 окно в 600 px уже
    -- перекрывает пол-экрана, и кнопка закрытия уезжает под курсор.
    local cap = 600
    local okH, screenH = pcall(function() return UIParent:GetHeight() end)
    if okH and type(screenH) == "number" and screenH > 0 then
        local s = math.floor(screenH * 0.8)
        if s < cap then cap = s end
    end
    local needH = -y + 44 + 20
    local h = (needH < cap) and needH or cap
    if h < 240 then h = 240 end
    helpWin:SetSize(670, h)
end

-- Прокрутка колесом. Шаблон UIPanelScrollFrameTemplate в этом клиенте НЕ вешает
-- обработчик колеса: в аддоне не было ни одного OnMouseWheel, и окно справки
-- крутиться не хотело (в Mastercraft рядом то же делают вручную, через
-- GetVerticalScrollRange). Поэтому обработчик ставим сами и на сам ScrollFrame,
-- и на холст: иначе колесо работает только когда курсор попал в узкую полосу,
-- не занятую текстом.
-- Все вызовы под pcall: в другой сборке API может не быть, а падение здесь
-- означало бы нерабочее окно целиком.
function NspHelpScrollBy(delta)
    local sf = NspHelp.scroll
    if not sf then return end
    local ok, cur = pcall(function() return sf:GetVerticalScroll() end)
    if not ok or type(cur) ~= "number" then cur = 0 end
    local range = 0
    local okR, r = pcall(function() return sf:GetVerticalScrollRange() end)
    if okR and type(r) == "number" then range = r end
    -- delta > 0 — колесо от себя: содержимое едет ВВЕРХ, то есть значение
    -- вертикальной прокрутки РАСТЁТ. Знак был перепутан, и колесо упиралось в
    -- ноль на первом же щелчке (тест это и поймал).
    local step = 32 * (delta or 0)
    local next_ = cur + step
    if next_ < 0 then next_ = 0 end
    if next_ > range then next_ = range end
    pcall(function() sf:SetVerticalScroll(next_) end)
end

function NspHelpHookWheel(frame)
    if not frame then return end
    if frame.EnableMouseWheel then pcall(frame.EnableMouseWheel, frame, true) end
    if frame.SetScript then
        pcall(frame.SetScript, frame, "OnMouseWheel", function(_, delta)
            NspHelpScrollBy(delta)
        end)
    end
end

local function ShowHelpWindow()
    if not helpWin then
        helpWin = CreateFrame("Frame", "NearbySpyHelpWindow", UIParent)
        helpWin:SetSize(670, 480)
        helpWin:SetPoint("CENTER")
        helpWin:SetFrameStrata("DIALOG")
        -- window stacking (18.10.2026): guarded — cosmetic, must not abort build
        StackWindow(helpWin, 200)
        helpWin:SetMovable(true)
        helpWin:EnableMouse(true)
        helpWin:RegisterForDrag("LeftButton")
        helpWin:SetScript("OnDragStart", helpWin.StartMoving)
        helpWin:SetScript("OnDragStop", helpWin.StopMovingOrSizing)
        helpWin:EnableKeyboard(true)
        helpWin:SetScript("OnKeyDown", function(_, key)
            if key == "ESCAPE" then
                NspKeyboardPropagate(helpWin, false)
                helpWin:Hide()
            else
                NspKeyboardPropagate(helpWin, true)
            end
        end)
        local bg = helpWin:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.05, 0.05, 0.08, 0.96)
        SolidUnderlay(helpWin)
        local title = NewText(helpWin, 16, 0.4, 1, 0.6)
        title:SetPoint("TOPLEFT", 16, -14)
        title:SetText("NearbySpy — /nspy help  (/nearbyspy)")
        local okClose, close = pcall(CreateFrame, "Button", nil, helpWin, "UIPanelCloseButton")
        if okClose and close then
            close:SetPoint("TOPRIGHT", -6, -6)
            close:SetScript("OnClick", function() helpWin:Hide() end)
        else
            local btn = CreateFrame("Button", nil, helpWin)
            btn:SetSize(26, 26)
            btn:SetPoint("TOPRIGHT", -8, -8)
            local label = NewText(btn, 16, 1, 0.4, 0.4)
            label:SetPoint("CENTER")
            label:SetText("X")
            btn:SetScript("OnClick", function() helpWin:Hide() end)
        end
        -- Скролл, как в окне игроков: тот же шаблон, та же защита pcall (в этом
        -- клиенте шаблон может быть вырезан — тогда обычный ScrollFrame).
        local okSf, sf = pcall(CreateFrame, "ScrollFrame", nil, helpWin, "UIPanelScrollFrameTemplate")
        if not okSf or not sf then sf = CreateFrame("ScrollFrame", nil, helpWin) end
        sf:SetPoint("TOPLEFT", 16, -44)
        sf:SetPoint("BOTTOMRIGHT", -34, 16)
        NspHelp.scroll = sf
        local content = CreateFrame("Frame", nil, sf)
        content:SetSize(NspHelp.CMD_W + NspHelp.DESC_W + 7, 1)
        sf:SetScrollChild(content)
        -- Колесо вешаем на ОБА фрейма: на сам ScrollFrame (курсор между
        -- колонками и у края) и на холст (курсор на тексте). Шаблон в этом
        -- клиенте этого не делает — иначе окно не крутится вовсе.
        NspHelpHookWheel(sf)
        NspHelpHookWheel(content)
        -- Холст не должен перекрывать полосу прокрутки шаблона: справа 18 px
        -- уходят под неё, иначе за неё не взяться мышью.
        if sf.SetScrollChild and content.SetWidth then
            pcall(function() content:SetWidth(NspHelp.CMD_W + NspHelp.DESC_W + 7) end)
        end
        NspHelp.content = content
        local descRows, cmds = {}, {}
        helpWin.__descRows = descRows
        NspHelp.cmd = cmds
        for i, command in ipairs(HELP_COMMANDS) do
            local cmd = NewText(content, 12, 0.5, 1, 0.6)
            cmd:SetWidth(NspHelp.CMD_W)
            cmd:SetJustifyH("LEFT")
            cmd:SetText(command)
            cmds[i] = cmd
            local desc = NewText(content, 12, 0.9, 0.9, 0.9)
            desc:SetWidth(NspHelp.DESC_W)
            desc:SetJustifyH("LEFT")
            descRows[i] = desc
        end
    end
    -- Тексты и раскладка — на каждый показ: язык мог смениться в настройках.
    HelpLayout()
    helpWin:Show()
end

-- Main window state.
local function NspPlayersShown()
    -- Список живёт только на вкладке оболочки: своего окна у него больше нет.
    if type(NSPSHELL) ~= "table" or not NSPSHELL.win or NSPSHELL.current ~= "players" then
        return false
    end
    local page = NSPSHELL.pages and NSPSHELL.pages.players
    if page and page.frame and page.frame.IsShown and page.frame:IsShown() then return true end
    return (NSPSHELL.page and NSPSHELL.page.IsShown and NSPSHELL.page:IsShown()) and true or false
end

local function NspPlayersRefresh()
    return pcall(TacticalUpdate)
end

-- Scout / Tactical window. It intentionally uses only basic textures and
-- frames: this keeps the UI compatible with the custom Forever client while
-- still looking distinct from the old flat list.
local tactical = {rows = {}, bars = {}, classes = {}, filters = {}, filter = "all", started = time(),
    search = ""}
-- Row height grew with the row text (16pt via GameFontNormalLarge) and the
-- icons (20 class / 16 crest): at 30px the bigger text touched the row edges.
local TACTICAL_ROW_H = 36
local TACTICAL_FRESH = 300
local TacticalUpdate

-- Панель-карточка: ровный фон и тонкий контур по всем четырём сторонам.
-- Раньше слева висела акцентная полоса 2 px — владелец просил либо убрать её,
-- либо сделать окантовку получше (08.12.2026: «слева полоса у блока»). Полоса
-- спорила с содержимым и читалась как обрезанный край, поэтому вместо неё —
-- контур 1 px: блок выглядит карточкой, а не «куском с полоской».
local function TacticalPanel(parent)
    local panel = CreateFrame("Frame", nil, parent)
    local bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.085, 0.07, 0.05, 0.97)
    local edges = {
        { "TOPLEFT", "TOPRIGHT", "SetHeight" },
        { "BOTTOMLEFT", "BOTTOMRIGHT", "SetHeight" },
        { "TOPLEFT", "BOTTOMLEFT", "SetWidth" },
        { "TOPRIGHT", "BOTTOMRIGHT", "SetWidth" },
    }
    for i = 1, #edges do
        local e = edges[i]
        local line = panel:CreateTexture(nil, "BORDER")
        line:SetPoint(e[1])
        line:SetPoint(e[2])
        line[e[3]](line, 1)
        line:SetColorTexture(0.30, 0.24, 0.11, 0.95)
    end
    return panel
end

local function TacticalClassIcon(texture, classFile)
    local key = classFile and string.upper(classFile) or nil
    local coords = key and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[key]
    if coords then
        texture:SetTexture("Interface\\TargetingFrame\\UI-Classes-Circles")
        texture:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
        texture:SetVertexColor(1, 1, 1, 1)
    else
        texture:SetTexture(nil)
        texture:SetColorTexture(0.2, 0.16, 0.1, 1)
        texture:SetTexCoord(0, 1, 0, 1)
    end
end

-- Faction crest for a list row. The atlas is the one the CLIENT ITSELF puts on
-- unit frames (TargetFrame.lua and PartyMemberFrame.lua both call SetAtlas with
-- these names), so the addon ships no artwork. The file path is the older-build
-- fallback; SetAtlas owns the texture coordinates, so they are only reset on
-- that fallback. The stored value is the FILE key ("Alliance"/"Horde"), never a
-- localised label — an unknown faction simply draws nothing and the reserved
-- column keeps its width.
function TacticalFactionIcon(texture, faction)
    -- Size comes from NSP_CONST so a "make it smaller" pass is one number, not
    -- a hunt through anchors.
    local size = (type(NSP_CONST) == "table" and NSP_CONST.COL_FACTION_W) or 12
    local atlas
    if faction == "Alliance" then
        atlas = "UI-HUD-UnitFrame-Player-PVP-AllianceIcon"
    elseif faction == "Horde" then
        atlas = "UI-HUD-UnitFrame-Player-PVP-HordeIcon"
    end
    if not atlas then
        texture:SetTexture(nil)
        texture:Hide()
        return false
    end
    local drawn = false
    if texture.SetAtlas then
        -- Второй аргумент FALSE = «не подгонять размер под атлас». С true клиент
        -- растягивает текстуру до НАТИВНОГО размера атласа, и заданные в строке
        -- 12 px молча игнорируются — герб выходил крупнее иконки класса, сколько
        -- бы мы ни правили константу. Возврат/ошибка по-прежнему уводит на
        -- текстовый путь ниже.
        local ok, res = pcall(texture.SetAtlas, texture, atlas, false)
        drawn = ok and res ~= false
    end
    if not drawn then
        pcall(texture.SetTexture, texture, "Interface\\TargetingFrame\\UI-PVP-" .. faction)
        pcall(texture.SetTexCoord, texture, 0, 1, 0, 1)
    end
    -- Размер ставится ПОСЛЕ: и SetAtlas, и SetTexture в состоянии переписать его
    -- сами, а порядок «размер до текстуры» держит иконку крупной.
    pcall(texture.SetSize, texture, size, size)
    texture:SetVertexColor(1, 1, 1, 1)
    texture:Show()
    return true
end

-- Compact realm tag for the list: the channel is cluster-wide, so a row can come
-- from another realm. Its full name ("CAMWOW EU4 Realm 6 PvP") does not fit into
-- a 142px name column, so the part shared with OUR realm is dropped and the rest
-- is shown ("EU4 Realm 6 PvP"). Derived from the two names — nothing invented.
-- Global on purpose: the main chunk is at the Lua 5.1 ceiling of 200 locals.
function PeerRealmTag(realm, mine)
    if type(realm) ~= "string" or realm == "" then return nil end
    mine = mine or PlayerRealm()
    if realm == mine then return nil end
    local function Tokens(s)
        local t = {}
        for w in tostring(s):gmatch("%S+") do t[#t + 1] = w end
        return t
    end
    local mineT, theirs = Tokens(mine), Tokens(realm)
    -- Drop only the CLUSTER prefix ("CAMWOW"), i.e. shared tokens that carry no
    -- digits: a shared "Realm" or "EU5" is exactly what tells the realms apart
    -- ("CAMWOW EU5 Realm 2 PvE" must shrink to "EU5 Realm 2 PvE", not to
    -- "2 PvE").
    local i = 1
    while mineT[i] and theirs[i] and mineT[i] == theirs[i] and i < #theirs
        and not theirs[i]:find("%d") do
        i = i + 1
    end
    local tag = table.concat(theirs, " ", i)
    if tag == "" then tag = realm end
    -- 24 chars + ellipsis: past that it collides with the profile column
    if #tag > 24 then tag = NspCut(tag, 24) .. "..." end
    return tag
end

-- Badge under the player name for EVERY row, not only for foreign ones. Since
-- 15.11.2026 every realm shrinks to its bucket, ours included: "EU PvE" / "EU PvP".
-- Before, our own realm showed only the ruleset ("PvE") while a foreign one kept
-- shard and number ("EU4 Realm 6 PvP") — the same distinction displayed in two
-- different shapes, and a dozen near-identical labels in the selector.
-- Global: the main chunk is at the 200-local ceiling.
function RealmBadge(realm)
    if type(realm) ~= "string" or realm == "" then return nil end
    -- "?" — служебный «мир неизвестен» (в Forever GetRealmName() пуст, и так
    -- лежали 5552 записи). Значок вопроса в КАЖДОЙ второй строке читается как
    -- поломка списка, а не как «нет данных»: строку просто оставляем без
    -- подписи мира. В карточке игрока и в тултипе «неизвестен» остаётся.
    if realm == "?" then return nil end
    return RealmBucket(realm) or PeerRealmTag(realm) or realm
end

local function TacticalVisible(p, now, filt)
    -- filt — режим списка. Необязателен: обычные вызовы берут текущий режим,
    -- а счётчики табов передают его явно, чтобы посчитать все четыре режима за
    -- один проход, не дёргая глобальное состояние окна.
    filt = filt or tactical.filter
    -- Foreign peer rows are hidden as soon as the "all realms" flag is off:
    -- they were accepted while it was on, and a list that keeps showing them
    -- would contradict the setting the user just changed. Nothing is deleted —
    -- turning the flag back on brings them back.
    if p.peerForeign and GetDB().peerAllRealms == false then return false end
    -- Поиск по имени (08.12.2026): задача владельца — «знаешь имя, найди его в
    -- списке встреч». Подстрока, без учёта регистра, без шаблонов (find с plain).
    local srch = (type(tactical) == "table" and tactical.search) or ""
    if srch ~= "" then
        -- NspFoldCase, а не :lower() — иначе кириллица в именах не ищется
        local nm = NspFoldCase(p.name)
        if not nm:find(srch, 1, true) then return false end
    end
    -- ⚠️ Фильтров по миру, классу и уровню здесь БОЛЬШЕ НЕТ (26.11.2026,
    -- решение владельца): «фильтр убираем полностью, будет такое только на
    -- сайте». Окно показывает список последних встреч, а разрезы по мирам,
    -- классам и уровням делает сайт, где для этого есть вся база.
    -- Остались только режимы списка (все / свежие / новые / из канала) — это не
    -- фильтры, а разные выборки одного и того же порядка.
    if filt == "fresh" then
        -- Возраст — по ЭФФЕКТИВНОМУ времени (своя встреча ИЛИ время пакета):
        -- у записи канала lastSeen = 0, и `now - 0` делало её «старой на 56 лет»,
        -- поэтому в «Свежих» peer-записей не было никогда (замечание владельца
        -- 26.11.2026: «эти новые по обмену надо показывать в списке свежие»).
        local t = NspEffectiveTime(p)
        if t > 0 and (now - t) <= TACTICAL_FRESH then return true end
        -- ⚠️ Окно времени — не единственное условие (27.11.2026, решение
        -- владельца: «Свежие это сумма новые + обмен и ещё что было до сессии»).
        -- Раньше «Свежие» были ТОЛЬКО окном 5 минут и потому могли оказаться
        -- меньше каждой из вкладок, из которых состоят: за час в столице
        -- «Новые 900», «Обмен 400», «Свежие 60» — сравнивать бессмысленно.
        -- Теперь к окну добавлены «Новые» (свои находки за сессию) и «Обмен»
        -- (записи канала за сессию), то есть «Свежие» — надмножество обеих.
        -- Записи прошлых сессий попадают сюда по времени, как и раньше.
        if (p.firstSeen or 0) >= tactical.started then return true end
        return (p.peerAt or 0) >= tactical.started
    elseif filt == "new" then
        -- Only OUR OWN finds. A peer record gets firstSeen at the moment the
        -- packet arrives, so it satisfied the time check and filled "New" with
        -- players somebody else met (215 of them in the live save). "New" answers
        -- "whom did I discover this session", so peer rows are excluded; they have
        -- their own filter.
        return (p.firstSeen or 0) >= tactical.started and p.source ~= "peer"
    elseif filt == "peern" then
        -- Только то, чему канал научил ЗА ЭТУ СЕССИЮ. peerAt/peerNew лежат в
        -- SavedVariables и живут после релога, поэтому без проверки на
        -- tactical.started вкладка показывала все записи канала за всё время
        -- (на живом файле — 1451 строка за 19 часов). Это ровно та же ошибка,
        -- что была у фильтра "new", и лечится так же.
        -- askNew (29.11.2026): запись пришла ОТВЕТОМ на наш /nspy ask. Раньше
        -- вкладка требовала peerNew, а он ставится только если игрок был нам
        -- НЕИЗВЕСТЕН: ответ по уже известному игроку обновлял его молча, и
        -- «спросил — ничего не появилось» (жалоба владельца). Теперь запрос
        -- виден во вкладке и по знакомым игрокам.
        return (p.peerAt or 0) >= tactical.started
            and (p.peerNew == true or p.askNew == true)
    end
    return true
end

-- NspShortNum(v) — компактная запись больших счётчиков: 20257 → «20.3k».
--
-- В окне числа бывают шестизначными (всего в базе 63 401, «новых» за сессию
-- 20 257), и они распирали табы и карточки. До тысячи печатаем как есть —
-- точность там ещё что-то значит; дальше k/M с одним знаком после точки,
-- хвостовой «.0» убираем (1000 → «1k», 12400 → «12.4k»).
-- Точка, а не запятая: так в примере владельца (26.11.2026: «20.2k»).
-- global: в главном чанке 195 локалов из 200, новые сущности — только глобалы.
function NspShortNum(v)
    v = tonumber(v) or 0
    if v < 1000 then return tostring(math.floor(v + 0.5)) end
    local div, unit = 1000, "k"
    -- 999 500 при округлении превращается в «1000k»; это уже мега, поэтому
    -- перескакиваем единицу заранее (проверено на границах 999499/999500).
    if v >= 999500 then div, unit = 1000000, "M" end
    if v >= 999500000 then div, unit = 1000000000, "B" end
    local x = v / div
    -- три знака перед точкой уже не сокращаются, дробь только мешает
    local s = (x >= 100) and string.format("%.0f", x) or string.format("%.1f", x)
    s = string.gsub(s, "%.0$", "")
    return s .. unit
end

-- NspTabCounts(now) — числа на табах.
--
-- Два разных смысла, так решил владелец 26.11.2026:
--   • «Свежие» и «Обмен новые» — сколько строк ОТКРОЕТСЯ по клику. Раньше здесь
--     считалась вся база (63 391 запись), а список берётся из буфера последних
--     500 — на вкладке «Обмен новые» стояло 953 при 462 строках (жалоба:
--     «в табе число отличается от списка в обмене»). Поэтому считается ровно тем
--     же NspTopPlayers с тем же фильтром и пределом, что и список.
--   • «Новые» — сколько новых ВСЕГО за сессию, даже если в списке помещается
--     только MAX_ROWS (просьба: «для новых надо показывать счётчик больше 500,
--     показывать всего сколько новых, но отображаем только 500»).
--   • «Все» — числа нет вовсе: это размер базы, а не список.
--
-- out.newAll — общее число новых, out[filt] — длина списка режима.
-- Кэш на 3 с, как у списка и агрегатов: полный проход по базе стоит десятки мс.
-- global: новых локалов в главном чанке нет (195 из 200).
function NspTabCounts(now)
    local tTab = (type(NspNow) == "function" and NspNow()) or 0
    local db = GetDB()
    -- Новые зависят ещё и от начала сессии, а не только от данных и флага.
    local key = table.concat({
        tostring(db.peerAllRealms), tostring(tactical.started),
        tostring(math.floor(now / 5)),
    }, "|")
    local cached = tactical.tabCache
    if cached and cached.key == key then return cached.n end
    -- ⚠️ Считать, а НЕ строить список (08.12.2026). Раньше здесь было ПЯТЬ
    -- вызовов NspTopPlayers — то есть пять полных проходов по базе с полной
    -- сортировкой каждого, только чтобы узнать «сколько». Замер на живом клиенте:
    -- одна перерисовка окна = 232 мс, из них 158 мс — вот эти «числа на табах».
    -- Теперь один проход и четыре предиката: числа те же (предикат тот же, что у
    -- вкладки), а сортировать нечего.
    local players = (db and db.players) or {}
    local srch = (type(tactical) == "table" and tactical.search) or ""
    local started = tactical.started or 0
    local allRealms = db.peerAllRealms
    local n, cFresh, cNew, cPeern, cWin = 0, 0, 0, 0, 0
    for _, p in pairs(players) do
        -- ⚠️ Поля читаются ОДИН раз на запись, предикаты — инлайном (08.12.2026).
        -- Четыре вызова TacticalVisible на запись (каждый со своей проверкой
        -- поиска и NspFoldCase) стоили 73 мс; здесь та же логика, но один
        -- разбор полей и одно сворачивание регистра.
        local okRow = true
        if p.peerForeign and allRealms == false then okRow = false end
        if okRow and srch ~= "" then
            if not NspFoldCase(p.name):find(srch, 1, true) then okRow = false end
        end
        if okRow then
            n = n + 1
            local firstSeen = p.firstSeen or 0
            local peerAt = p.peerAt or 0
            local t = NspEffectiveTime(p)
            local inWindow = (t > 0 and (now - t) <= TACTICAL_FRESH)
            if inWindow then cWin = cWin + 1 end
            -- «Свежие» = окно 5 минут ИЛИ своя находка за сессию ИЛИ обмен за сессию
            if inWindow or firstSeen >= started or peerAt >= started then
                cFresh = cFresh + 1
            end
            -- «Новые» = только свои находки за сессию
            if firstSeen >= started and p.source ~= "peer" then cNew = cNew + 1 end
            -- «Обмен» = пришло каналом за сессию (или ответом на ask)
            if peerAt >= started and (p.peerNew == true or p.askNew == true) then
                cPeern = cPeern + 1
            end
        end
    end
    local out = { all = n, fresh = cFresh, new = cNew, peern = cPeern,
        newAll = cNew, freshWin = cWin }
    tactical.tabCache = { key = key, n = out }
    if tTab > 0 then
        local dbT = GetDB()
        if type(dbT) == "table" and type(dbT.debug) == "table" then
            local ms = math.floor(((type(NspNow) == "function" and NspNow() or 0) - tTab) + 0.5)
            if ms > (tonumber(dbT.debug.winTabMs) or 0) then dbT.debug.winTabMs = ms end
        end
    end
    return out
end

-- Relative time for the contact column: freshness reads at a glance
-- ("3 min ago"), old entries get a short date. Lua 5.1: math.floor only.
local function TimeAgo(ts)
    if not ts or ts == 0 then return "?" end
    local d = time() - ts
    if d < 60 then return L("TIME_NOW") end
    if d < 3600 then return L("TIME_MIN"):format(math.floor(d / 60)) end
    if d < 86400 then return L("TIME_HOUR"):format(math.floor(d / 3600)) end
    return date("%d.%m", ts)
end

local function TacticalRow(parent, index)
    local row = CreateFrame("Frame", nil, parent)
    -- Ширина от страницы (tactical.listW), а не константа окна: иначе на широкой
    -- странице строка не доходила до правого края, и список выглядел уже карточек.
    row:SetSize((type(tactical) == "table" and tactical.listW) or NSP_CONST.LIST_W,
        TACTICAL_ROW_H)
    -- Позиция задаётся ЗДЕСЬ и только здесь: индекс строки неизменен, поэтому
    -- ставить точку при каждой перерисовке (было ClearAllPoints + SetPoint на
    -- 500 строк = 1000 вызовов клиента впустую) незачем.
    row:SetPoint("TOPLEFT", 0, -(index - 1) * TACTICAL_ROW_H)
    row._nspShown = false
    row:EnableMouse(true)
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetColorTexture(index % 2 == 0 and 0.09 or 0.06, index % 2 == 0 and 0.075 or 0.05, index % 2 == 0 and 0.05 or 0.035, 0.9)
    row.hover = row:CreateTexture(nil, "ARTWORK")
    row.hover:SetAllPoints()
    row.hover:SetColorTexture(0.24, 0.17, 0.06, 0.75)
    row.hover:Hide()
    row.icon = row:CreateTexture(nil, "OVERLAY")
    row.icon:SetSize(NSP_CONST.COL_CLASS_ICON, NSP_CONST.COL_CLASS_ICON)
    row.icon:SetPoint("LEFT", NSP_CONST.COL_CLASS_X, 0)
    -- Faction crest: its own narrow column between the class icon and the name.
    -- Reserved on EVERY row — without a faction the texture hides, it does not
    -- shift the name, otherwise rows would jump by 12px from record to record.
    row.faction = row:CreateTexture(nil, "OVERLAY")
    row.faction:SetSize(NSP_CONST.COL_FACTION_W, NSP_CONST.COL_FACTION_W)
    row.faction:SetPoint("LEFT", NSP_CONST.COL_FACTION_X, 0)
    row.faction:Hide()
    -- The name sits a bit higher than the row centre so the realm tag fits
    -- underneath it: 12pt + 8pt + gap is ~26px in a 30px row. The tag is a
    -- SEPARATE FontString, not a colour code appended to the name — one string
    -- cannot carry two sizes, and appending it to the name pushed the name
    -- itself off its column.
    -- Column offsets come from NSP_CONST: the table header reads the SAME
    -- numbers, so a width change can never leave the headings misaligned.
    row.name = NewText(row, 15)
    row.name:SetPoint("LEFT", NSP_CONST.COL_NAME_X, 5)
    row.name:SetWidth(NSP_CONST.COL_NAME_W)
    row.name:SetJustifyH("LEFT")
    -- 7pt: the realm is a dim annotation, not data the eye should land on first.
    -- 12pt name + 7pt tag + gap is ~24px in a 30px row, so nothing clips; the
    -- name moved 5px up (was 4) to keep the pair centred.
    row.realm = NewText(row, 7, 0.55, 0.5, 0.4)
    row.realm:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, 0)
    row.realm:SetWidth(NSP_CONST.COL_NAME_W)
    row.realm:SetJustifyH("LEFT")
    row.realm:Hide()
    row.profile = NewText(row, 15, 0.82, 0.79, 0.72)
    row.profile:SetPoint("LEFT", NSP_CONST.COL_PROF_X, 0)
    row.profile:SetWidth(NSP_CONST.COL_PROF_W)
    row.profile:SetJustifyH("LEFT")
    -- «Контакт» прижат к правому краю строки, зона тянется до него: иначе при
    -- ширине от страницы последняя колонка уезжала от края и таблица выглядела
    -- обрезанной справа. X берётся из tactical.seenX (его же читает шапка).
    local seenX = (type(tactical) == "table" and tactical.seenX) or NSP_CONST.COL_SEEN_X
    row.zone = NewText(row, 15, 0.6, 0.55, 0.45)
    row.zone:SetPoint("LEFT", NSP_CONST.COL_ZONE_X, 0)
    row.zone:SetWidth(math.max(60, seenX - NSP_CONST.COL_ZONE_X - 8))
    row.zone:SetJustifyH("LEFT")
    row.seen = NewText(row, 15, 0.45, 0.5, 0.5)
    row.seen:SetPoint("LEFT", seenX, 0)
    row.seen:SetWidth(NSP_CONST.COL_SEEN_W)
    row.seen:SetJustifyH("LEFT")
    -- Звезда «игрок в избранном»: прижата к правому краю строки. Показывается
    -- только у избранных, поэтому в обычном списке колонка пустая.
    row.fav = NewText(row, 15, 1, 0.82, 0.2)
    row.fav:SetPoint("RIGHT", -6, 0)
    row.fav:SetText("\226\152\133")
    row.fav:Hide()
    -- 16pt text in a fixed-width column: wordwrap defaults to TRUE, so a long
    -- name/zone would spill a second line over the 36px row. Clipping at the
    -- column edge is the honest behaviour here (same as the zone column).
    for _, fs in ipairs({ row.name, row.realm, row.profile, row.zone, row.seen }) do
        pcall(fs.SetWordWrap, fs, false)
    end
    row:SetScript("OnEnter", function(self)
        self.hover:Show()
        local p = self.player
        if not p or not GameTooltip then return end
        local r, g, b = ClassColorRGB(p.class)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(p.name or "?", r, g, b)
        GameTooltip:AddLine(ClassDisplayName(p.class, p.classLoc)
            .. "; " .. L("LVL_PREFIX") .. tostring(p.level or "?"), 0.82, 0.88, 0.88)
        -- Faction is shown in words here: the crest is 16px and its two shapes
        -- are easy to mix up at that size.
        if p.faction == "Alliance" or p.faction == "Horde" then
            GameTooltip:AddLine(L(p.faction == "Alliance" and "ALLIANCE" or "HORDE"), 0.75, 0.72, 0.6)
        end
        GameTooltip:AddLine(L("UI_ZONE") .. ": " .. ZoneDisplay(p.zoneId, p.zone), 0.65, 0.72, 0.72)
        if p.peerForeign and p.realm and p.realm ~= "" then
            -- A peer record from another realm: someone else in the channel met
            -- this player, we did not. The full realm has no room in the list,
            -- so the row carries a short tag next to the name and the truth is
            -- here.
            GameTooltip:AddLine(L("UI_REALM") .. ": " .. tostring(p.realm), 0.7, 0.62, 0.45)
        end
        -- firstSeen/lastSeen = 0 means "never observed by us" (a peer row): date(0)
        -- would print 01.01.1970, so the absence is printed as "?" and the peer
        -- packet time takes the contact line instead.
        local fs, ls = p.firstSeen or 0, p.lastSeen or 0
        local contact = (ls > 0 and date("%d.%m.%Y %H:%M", ls)) or
            ((p.peerAt or 0) > 0 and (date("%d.%m.%Y %H:%M", p.peerAt) .. " (" .. L("UI_PEER") .. ")") or "?")
        GameTooltip:AddLine(L("UI_FIRST") .. ": " .. ((fs > 0 and date("%d.%m.%Y %H:%M", fs)) or "?"), 0.58, 0.65, 0.65)
        GameTooltip:AddLine(L("UI_CONTACT") .. ": " .. contact, 0.58, 0.65, 0.65)
        GameTooltip:AddLine(L("UI_SOURCE") .. ": " .. tostring(p.source or "?"), 0.45, 0.72, 0.62)
        GameTooltip:AddLine(L("UI_ENCOUNTERS") .. ": " .. tostring(p.count or 1), 0.45, 0.72, 0.62)
        GameTooltip:AddLine(L("CARD_HINT"), 0.45, 0.55, 0.5)

        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function(self)
        self.hover:Hide()
        if GameTooltip then GameTooltip:Hide() end
    end)
    -- Клик открывает карточку игрока: весь смысл списка — «а кто это был и что
    -- он носит». Модуль отдельный (NearbySpy_Card.lua) и может отсутствовать.
    row:SetScript("OnMouseUp", function(self, button)
        -- Клик открывает карточку игрока; звезда в карточке — единственное место
        -- для избранного (решение владельца 08.12.2026: в списке не добавляем,
        -- добавление путало бы со «встречен/избранный»).
        if button ~= "LeftButton" then return end
        if type(NSP_CARD) ~= "table" or type(NSP_CARD.Open) ~= "function" then return end
        if not self.player then return end
        pcall(NSP_CARD.Open, self.player)
    end)
    tactical.rows[index] = row
    return row
end

-- NspSetText(row, field, fs, text) — SetText только при изменении.
--
-- Замер перерисовки списка на живом SV: 500 строк = 8001 вызов клиентского API
-- (16 на строку), то есть 40–160 мс в клиенте НА КАЖДУЮ отрисовку. Больше
-- половины этих вызовов — SetText/SetTextColor одними и теми же значениями:
-- список перерисовывается при OnShow, при повторном клике по тому же фильтру,
-- при смене реалма (содержимое строк при этом не меняется).
-- Сравнение строк в Lua бесплатно против C-вызова в клиент.
-- global: в главном чанке 197 локалов из 200.
function NspSetText(row, field, fs, text)
    local cache = row._nspText
    if not cache then cache = {}; row._nspText = cache end
    if cache[field] == text then return end
    cache[field] = text
    fs:SetText(text)
end

-- NspSetColor(row, field, fs, r, g, b) — SetTextColor только при изменении.
function NspSetColor(row, field, fs, r, g, b)
    local cache = row._nspColor
    if not cache then cache = {}; row._nspColor = cache end
    local key = r .. "," .. g .. "," .. b
    if cache[field] == key then return end
    cache[field] = key
    fs:SetTextColor(r, g, b)
end

-- NspTacticalScrollBy(delta) — колесо над списком игроков (04.12.2026).
-- Шаблон ScrollFrameTemplate в этом клиенте не вешает обработчик колеса (то же
-- было у окна справки), поэтому ставим свой. Шаг — три строки: по одной слишком
-- мелко, когда в списке сотни записей.
function NspTacticalScrollBy(delta)
    local sf = tactical and tactical.sf
    if not sf or type(delta) ~= "number" or delta == 0 then return end
    local ok, cur = pcall(sf.GetVerticalScroll, sf)
    if not ok or type(cur) ~= "number" then cur = 0 end
    local range = 0
    local okR, r = pcall(sf.GetVerticalScrollRange, sf)
    if okR and type(r) == "number" then range = r end
    local next_ = cur + delta * TACTICAL_ROW_H * 3
    if next_ < 0 then next_ = 0 end
    if range > 0 and next_ > range then next_ = range end
    pcall(sf.SetVerticalScroll, sf, next_)
    TacticalUpdate()
end

local function TacticalRows()
    local now = time()
    -- Свежесть — по времени пакета для вкладки «Обмен новые», иначе по нашей
    -- встрече. Фильтр (TacticalVisible) применяется ВНУТРИ отбора: так список
    -- остаётся «N самых свежих ИЗ ПОДХОДЯЩИХ», а не «N самых свежих, из которых
    -- подходящих может не оказаться».
    local key = (tactical.filter == "peern") and "peerAt" or "lastSeen"
    -- ── Кэш списка (26.11.2026) ─────────────────────────────────────────────
    -- ⚠️ Ключ НЕ содержит версию данных. Первая версия кэша была привязана к
    -- счётчику записей, а он растёт на КАЖДУЮ запись игрока (UpsertPlayer) — в городе
    -- записи идут непрерывно, поэтому кэш промахивался ВСЕГДА и фризы остались
    -- (живая жалоба владельца: «чувствуется фризы на секунду при фильтрах»).
    -- Окну статистики точность до последней записи не нужна: TTL в 3 с даёт
    -- ответ «свежий на глаз» и делает повторные клики бесплатными.
    -- Кэш списка 3 → 5 с (08.12.2026): перебор базы на 25k записей на каждом
    -- промахе — это и был источник фризов окна; пять секунд игрок не замечает
    local bucket = math.floor(now / 5)
    local cacheKey = table.concat({
        tostring(tactical.filter), tostring(GetDB().peerAllRealms), tostring(bucket),
        -- поиск входит в ключ: без него список оставался бы отфильтрованным
        -- по ПРЕДЫДУЩЕМУ запросу до истечения TTL (жалоба «поиск не работает»)
        tostring(tactical.search or ""),
    }, "|")
    local cache = tactical.listCache
    local list
    if cache and cache.key == cacheKey then
        list = cache.list
        tactical.cacheHits = (tactical.cacheHits or 0) + 1
    else
        -- limit = nil: предел списка задан ВРЕМЕНЕМ вкладки, а не числом строк
        -- (04.12.2026). Кэш на 3 с остаётся: он и делает прокрутку бесплатной.
        list = NspTopPlayers(GetDB(), key, nil, function(p)
            return TacticalVisible(p, now)
        end)
        tactical.listCache = { key = cacheKey, list = list }
        tactical.cacheMiss = (tactical.cacheMiss or 0) + 1
    end
    -- ── Пул строк вместо фрейма на запись (04.12.2026) ──────────────────────
    -- Раньше на КАЖДУЮ запись создавался свой фрейм, и именно поэтому список был
    -- ограничен 500 строками: тысяча записей = тысяча фреймов и мёртвое окно.
    -- Теперь строк в пуле ровно столько, сколько влезает в видимую область, и
    -- они переезжают по мере прокрутки: длина списка задаётся временем вкладки.
    local total = #list
    -- Одна ссылка на базу на весь проход: проверка избранного идёт для каждой
    -- строки, а GetDB() внутри цикла — это 24 вызова на каждую перерисовку.
    local rowFavDb = (type(NSP_CARD) == "table") and GetDB() or nil
    local viewRows = 24                      -- запас, если высоту окна не узнать
    local first = 1
    if tactical.sf then
        local okH, h = pcall(tactical.sf.GetHeight, tactical.sf)
        if okH and type(h) == "number" and h > 0 then
            viewRows = math.floor(h / TACTICAL_ROW_H) + 2
        end
        local okS, s = pcall(tactical.sf.GetVerticalScroll, tactical.sf)
        if okS and type(s) == "number" and s > 0 then
            first = math.floor(s / TACTICAL_ROW_H) + 1
        end
    end
    if total > viewRows and first > total - viewRows + 1 then
        first = total - viewRows + 1
    end
    if first < 1 then first = 1 end
    -- ⚠️ Без хоста строки создавать НЕЛЬЗЯ: CreateFrame(..., nil) вешает фрейм на
    -- UIParent, и весь пул строк оказывается в ЛЕВОМ ВЕРХНЕМ УГЛУ экрана без
    -- рамки (живой дефект 08.12.2026: «список вне окна, а окно пустое»).
    -- Строки живут в канвасе страницы, поэтому нет канваса — нет и списка.
    local host = tactical.listHost
    if not host then return 0 end
    for slot = 1, viewRows do
        local idx = first + slot - 1
        local p = list[idx]
        if not p then
            -- Список короче окна: строки пула от прошлого показа гасим, новых не
            -- создаём — иначе короткий список плодил бы фреймы на весь экран.
            local old = tactical.rows[slot]
            if old and old._nspShown then old._nspShown = false; old:Hide() end
        else
        -- Строку создаём СРАЗУ на хосте: родителем не может быть nil (иначе
        -- UIParent и угол экрана). Регистрация в пуле безусловная — иначе на
        -- поэтому регистрация в пуле безусловная: иначе каждый перепрос плодил
        -- новые фреймы.
        local row = tactical.rows[slot]
        if not row then
            row = TacticalRow(host, slot)
            tactical.rows[slot] = row
        end
        -- Строка могла быть создана ДО появления канваса (тогда её родитель —
        -- UIParent, и она висит в углу экрана). Перевешиваем на текущий хост.
        if row.GetParent and row:GetParent() ~= host then
            pcall(row.SetParent, row, host)
            row.idx = nil
        end
        if row.idx ~= idx then
            -- Строка пула переехала на другую запись: кэши текста, цвета и класса
            -- принадлежат ПРЕЖНЕЙ записи — без сброса на новой строке останется
            -- чужой текст (и подсветка чётности).
            row.idx = idx
            row._nspText = nil
            row._nspColor = nil
            row._nspClass = nil
            row._nspFaction = nil
            row._nspFav = nil
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -(idx - 1) * TACTICAL_ROW_H)
            row.bg:SetColorTexture(idx % 2 == 0 and 0.09 or 0.06,
                idx % 2 == 0 and 0.075 or 0.05, idx % 2 == 0 and 0.05 or 0.035, 0.9)
        end
        row.player = p
        if rowFavDb ~= nil and type(NSP_CARD) == "table" and type(NSP_CARD.IsFavPlayer) == "function" then
            local okF, isFav = pcall(NSP_CARD.IsFavPlayer, rowFavDb, p)
            isFav = (okF and isFav) and true or false
            if row._nspFav ~= isFav then
                row._nspFav = isFav
                if isFav then row.fav:Show() else row.fav:Hide() end
            end
        end
        if row._nspClass ~= p.class then
            row._nspClass = p.class
            TacticalClassIcon(row.icon, p.class)
        end
        -- Faction crest. Keyed on the RAW record value, so a recycled row never
        -- keeps the previous player's crest. Logic reads p.faction (file key),
        -- the tooltip is the only place that needs a localised label.
        if row._nspFaction ~= p.faction then
            row._nspFaction = p.faction
            TacticalFactionIcon(row.faction, p.faction)
        end
        -- The realm goes UNDER the name in a smaller font — for our own
        -- records too, so one list never mixes labelled and unlabelled rows.
        -- Never into the ZONE column: that column is for locations.
        local realmTag = RealmBadge(p.realm)
        NspSetText(row, "name", row.name, p.name or "?")
        local cr, cg, cb = ClassColorRGB(p.class)
        NspSetColor(row, "name", row.name, cr, cg, cb)
        -- Избранные — золотым именем: метка-символ не годится (в шрифте клиента
        -- нет ★, рисуется квадратиком). Проверка мемоизирована по игроку, иначе
        -- на 500 строк это 500 вызовов в отрисовку.
        local favKey = tostring(p.name or "") .. "-" .. tostring(p.realm or "")
        if row._nspFavFor ~= favKey then
            row._nspFavFor = favKey
            row._nspFav = false
            if type(NSP_CARD) == "table" and type(NSP_CARD.IsFavPlayer) == "function" then
                local okFav, isFav = pcall(NSP_CARD.IsFavPlayer, GetDB(), p)
                row._nspFav = (okFav and isFav) and true or false
            end
        end
        if row._nspFav then
            NspSetColor(row, "name", row.name, 1, 0.82, 0.2)
        end
        if realmTag then
            NspSetText(row, "realm", row.realm, realmTag)
            if not row._nspRealmShown then
                row._nspRealmShown = true
                row.realm:Show()
            end
        else
            NspSetText(row, "realm", row.realm, "")
            if row._nspRealmShown ~= false then
                row._nspRealmShown = false
                row.realm:Hide()
            end
        end
        NspSetText(row, "profile", row.profile, ("%s; %s%s"):format(
            ClassDisplayName(p.class, p.classLoc),
            L("LVL_PREFIX"), tostring(p.level or "?")))
        -- Peer records carry no position or zone at all (the packet has
        -- neither), so a peer row honestly has no zone.
        NspSetText(row, "zone", row.zone, ZoneDisplay(p.zoneId, p.zone))
        -- In the peer list the CONTACT column answers "when did this arrive
        -- over the channel", which is the only timestamp a peer row has.
        -- Everywhere else our own sighting wins; a peer row has none
        -- (lastSeen = 0 since 1.5.3), so it falls back to the packet time
        -- instead of showing "?" for a contact we do know.
        local stamp = (p.lastSeen or 0) > 0 and p.lastSeen or p.peerAt
        if tactical.filter == "peern" and (p.peerAt or 0) > 0 then stamp = p.peerAt end
        local age = now - (stamp or 0)
        NspSetText(row, "seen", row.seen, TimeAgo(stamp))
        if age <= 300 then NspSetColor(row, "seen", row.seen, 0.3, 0.9, 0.62)
        elseif age <= 3600 then NspSetColor(row, "seen", row.seen, 0.88, 0.72, 0.32)
        else NspSetColor(row, "seen", row.seen, 0.45, 0.5, 0.5) end
            -- Показываем строку ВСЕГДА, а не «по мемо» (08.12.2026). Мемо
            -- `_nspShown` экономил вызовы, но стоил дорого: любую внешнюю
            -- причину скрыть строку (уход с вкладки, пересборка контейнера,
            -- закрытие окна) он не видел, и список оставался пустым до щелчка
            -- по табу. Строк в пуле всего ~16 — показ стоит ноль.
            row._nspShown = true
            if row.IsShown and not row:IsShown() then row:Show() end
        end
    end
    -- Высота холста — по ВСЕМУ списку: полоса прокрутки обязана отражать реальную
    -- длину, иначе до хвоста не добраться (строк в пуле всего на экран).
    host:SetHeight(math.max(1, total * TACTICAL_ROW_H))
    tactical.shownCount = total
    -- Геометрия рендера в SV (08.12.2026): «список не прогрузился» надо отличать
    -- от «геометрия была нулевой» числами, а не догадками. listFirst — состояние
    -- ПЕРВОЙ отрисовки (до показа окна), listLast — последней. Если в первом
    -- sfH=0 — это ровно тот дефект, который лечится перерисовкой после Show().
    do
        local okD, dbG = pcall(GetDB)
        if okD and type(dbG) == "table" and type(dbG.debug) == "table" then
            tactical.renderN = (tactical.renderN or 0) + 1
            local sfH = 0
            if tactical.sf and tactical.sf.GetHeight then
                local okH, h = pcall(tactical.sf.GetHeight, tactical.sf)
                if okH and type(h) == "number" then sfH = math.floor(h + 0.5) end
            end
            local info = ("sfH=%d view=%d total=%d first=%d")
                :format(sfH, viewRows, total, first)
            dbG.debug.listLast = info
            if tactical.renderN == 1 then dbG.debug.listFirst = info end
        end
    end
    return total
end

-- NspCensus() — снимок переписи из вложенного аддона NearbySpy_Data.
--
-- Зачем (30.11.2026): счётчик «ОБНАРУЖЕНО» показывал размер ЛОКАЛЬНОЙ базы, а
-- она после потолка записей (NSP_CONST.REC_CAP) держит только свежие встречи —
-- то есть навсегда перестала бы быть числом «сколько игроков я знаю». Полное
-- число знает сайт: NearbySpy_Data — это его датапак (/api/datapack.lua),
-- который рядом кладёт таблицы total/levels/classes/factions готовыми.
-- Своих вычислений здесь нет и быть не должно: любая арифметика поверх снимка
-- разойдётся с сайтом, а вопрос игрока ровно «как на сайте».
--
-- Возвращает nil, если модуля данных нет, он старого формата или в нём нет
-- среза текущей игры — тогда окно падает на локальные агрегаты (см. TacticalStats).
function NspCensus(game)
    local d = _G and _G.NearbySpyData
    if type(d) ~= "table" or type(d.games) ~= "table" then return nil end
    local g = d.games[tostring(game or "forever")]
    if type(g) ~= "table" then return nil end
    local total = tonumber(g.total) or 0
    if total <= 0 then return nil end
    return {
        total = total,
        levels = (type(g.levels) == "table") and g.levels or nil,
        maxLevelByClass = (type(g.maxLevelByClass) == "table") and g.maxLevelByClass or nil,
        classes = (type(g.classes) == "table") and g.classes or nil,
        factions = (type(g.factions) == "table") and g.factions or nil,
        generated = tonumber(d.generated) or 0,
        source = tostring(d.source or "foragerstats.com"),
    }
end

-- NspCapClasses(c) — игроки максимального уровня по классам из снимка
-- (поле maxLevelByClass датапака, 29.12.2026), отсортированные по числу:
-- {file, count}. Пустой/отсутствующий разрез — пустой список, не ошибка.
function NspCapClasses(c)
    local out = {}
    if type(c) ~= "table" or type(c.maxLevelByClass) ~= "table" then return out end
    for file, n in pairs(c.maxLevelByClass) do
        local count = tonumber(n) or 0
        if count > 0 then out[#out + 1] = { file = tostring(file), count = count } end
    end
    table.sort(out, function(a, b)
        if a.count == b.count then return a.file < b.file end
        return a.count > b.count
    end)
    return out
end

-- NspCensusClasses(c) — отсортированный список классов из снимка в том же виде,
-- в каком его ждёт отрисовка: {file, label, count}. Доли считает вызывающий —
-- знаменатель у него общий total, а не сумма классов (они могут не сойтись,
-- если сайт не знает класс части игроков).
function NspCensusClasses(c)
    local out = {}
    if type(c) ~= "table" or type(c.classes) ~= "table" then return out end
    for file, count in pairs(c.classes) do
        local n = tonumber(count) or 0
        if n > 0 then
            out[#out + 1] = { file = tostring(file), label = ClassDisplayName(tostring(file)), count = n }
        end
    end
    table.sort(out, function(a, b)
        if a.count == b.count then return a.file < b.file end
        return a.count > b.count
    end)
    return out
end

local function TacticalStats()
    -- Кэш агрегатов (26.11.2026). Проход по 61 435 записям стоит ~21 мс в lupa
    -- (~50–100 мс в клиенте) и повторяется на каждую отрисовку, хотя зависит
    -- только от данных, выбранного реалма и текущего времени (счётчики «5 мин /
    -- 15 мин / 1 час»). Ключ: реалм + окно 3 с.
    local now = time()
    -- Ключ кэша: только настройка «все миры канала» и окно времени. Фильтров
    -- мира/класса/уровня больше нет (26.11.2026), поэтому и в ключе их нет.
    local statsBucket = math.floor(now / 3)
    -- Снимок сайта читаем ДО ключа кэша: его дата входит в ключ, иначе после
    -- обновления NearbySpy_Data окно показывало бы старые числа до перезапуска.
    local census = NspCensus(GetDB().game)
    local cacheKey = table.concat({
        tostring(GetDB().peerAllRealms), tostring(statsBucket),
        tostring(census and census.generated or "local"),
    }, "|")
    local cached = tactical.statsCache
    if cached and cached.key == cacheKey then
        tactical.statsHits = (tactical.statsHits or 0) + 1
        return cached.st
    end
    -- f5/newN/peerNewN убраны 26.11.2026: числа на табах и их карточках
    -- считает NspTabCounts тем же отбором, что строит список.
    local st = {total = 0, f15 = 0, f60 = 0, alliance = 0, horde = 0, unknown = 0, levelN = 0, levelSum = 0, level = {}, classes = {}}
    for _, p in pairs(GetDB().players) do
        st.total = st.total + 1
        -- Возраст — по эффективному времени (своя встреча ИЛИ время пакета),
        -- иначе «15m/1h» не считали бы записи канала, хотя «Свежие» их показывают.
        local age = now - NspEffectiveTime(p)
        if age <= 900 then st.f15 = st.f15 + 1 end
        if age <= 3600 then st.f60 = st.f60 + 1 end
        if p.faction == "Alliance" then st.alliance = st.alliance + 1
        elseif p.faction == "Horde" then st.horde = st.horde + 1
        else st.unknown = st.unknown + 1 end
        local level = tonumber(p.level)
        if level and level >= 1 and level <= 60 then
            st.levelN = st.levelN + 1
            st.levelSum = st.levelSum + level
            st.level[level] = (st.level[level] or 0) + 1
        end
        local file = p.class or "UNKNOWN"
        if not st.classes[file] then
            st.classes[file] = {file = file,
                label = ClassDisplayName(p.class, p.classLoc), count = 0}
        end
        st.classes[file].count = st.classes[file].count + 1
    end
    st.top = {}
    for _, item in pairs(st.classes) do st.top[#st.top + 1] = item end
    table.sort(st.top, function(a, b) return a.count > b.count end)
    -- Локальное число записей (что реально лежит в SV) + снимок сайта.
    -- st.total остаётся ЛОКАЛЬНЫМ: им пользуются оконные карточки и «строк /
    -- всего». Наружу «сколько всего известно» отдаёт census.
    st.localN = st.total
    st.census = census
    st.censusTop = census and NspCensusClasses(census) or nil
    tactical.statsCache = { key = cacheKey, st = st }
    tactical.statsMiss = (tactical.statsMiss or 0) + 1
    return st
end

local function TacticalSources()
    local s = (GetDB().debug and GetDB().debug.src) or {}
    local parts, shown = {}, {}
    -- Название источника берём из локалей: ключи в SV остаются техническими
    -- (unit/who/chat/guild/peer), но игроку в статус-строке нужен человеческий
    -- текст. Незнакомый источник печатается сырым ключом — он не должен
    -- молча исчезать из строки статуса.
    local function label(key)
        local k = "SRC_" .. string.upper(key)
        local t = L(k)
        return (t ~= k) and t or key
    end
    for _, key in ipairs({ "unit", "guild", "chat", "who" }) do
        local n = tonumber(s[key]) or 0
        -- Нулевой источник в строку не пишем: она отвечает на вопрос «что
        -- реально кормит базу сейчас», а "гильдия 0; чат 0" — шум. Новые
        -- источники ниже выводятся только при > 0 по той же причине.
        if n > 0 then parts[#parts + 1] = label(key) .. " " .. n end
        shown[key] = true
    end
    for key, value in pairs(s) do
        if not shown[key] and type(value) == "number" and value > 0 then
            parts[#parts + 1] = label(tostring(key)) .. " " .. value
        end
    end
    if #parts == 0 then return L("SRC_LINE") .. L("SRC_EMPTY") end
    return L("SRC_LINE") .. table.concat(parts, "; ")
end

local function TacticalFilterState(button, active)
    button.bg:SetColorTexture(active and 0.3 or 0.1, active and 0.22 or 0.08, active and 0.08 or 0.05, 1)
    if active then button.label:SetTextColor(1, 0.85, 0.45)
    else button.label:SetTextColor(0.62, 0.55, 0.42) end
end

-- Bucket of a realm: region + ruleset ("EU PvP", "EU PvE", "EU RP PvP").
-- The cluster's realms are "CAMWOW EU4 Realm 6 PvP" / "CAMWOW EU5 Realm 1 PvE";
-- showing the shard and the realm number multiplied the same distinction across a
-- dozen near-identical labels (user decision 15.11.2026: no multiplying layers).
-- What actually matters when picking someone out of the list is the region and
-- the ruleset, so both the badge and the selector use this. Stored data is NOT
-- touched: p.realm keeps the full name for the site export and dedup keys.
-- Global: the main chunk is at the 193rd of its 200 locals.
-- Кэш «имя реалма → bucket» (26.11.2026).
--
-- RealmBucket парсит строку: gmatch в таблицу, поиск токена Realm, два gsub,
-- concat. Замер на живом SV (61 435 записей): один проход по базе с вызовом
-- RealmBucket на КАЖДОЙ записи — 136 мс из 248, то есть больше половины
-- стоимости перерисовки списка И агрегатов. При этом уникальных имён реалмов
-- в базе ПЯТНАДЦАТЬ: парсить одну и ту же строку 61 тысячу раз незачем.
-- Ключ — сама строка (в Lua 5.1 строки интернируются, lookup дешёвый).
-- global: в главном чанке 197 локалов из 200.
-- ⚠️ Кэш инициализируется здесь, но RealmBucket к нему ТЕРПИМ: харнессы
-- вырезают функцию без этого файла, и жёсткая зависимость роняла бы девять
-- чужих тестов «attempt to index global 'NSP_BUCKET_CACHE'».
NSP_BUCKET_CACHE = NSP_BUCKET_CACHE or {}

function RealmBucket(realm)
    if type(realm) ~= "string" or realm == "" then return nil end
    local cache = NSP_BUCKET_CACHE
    if type(cache) ~= "table" then return RealmBucketCompute(realm) end
    local hit = cache[realm]
    if hit ~= nil then
        -- false = «уже считали, bucket пустой» (отличимо от «не считали»)
        if hit == false then return nil end
        return hit
    end
    local result = RealmBucketCompute(realm)
    cache[realm] = result or false
    return result
end

-- RealmBucketCompute(realm) — сам разбор, без кэша. Отдельной функцией, чтобы
-- кэш не смешивался с логикой и её можно было проверить тестом напрямую.
function RealmBucketCompute(realm)
    if type(realm) ~= "string" or realm == "" then return nil end
    local t = {}
    for w in realm:gmatch("%S+") do t[#t + 1] = w end
    -- Find "Realm" and the number after it: everything past the number is the
    -- ruleset ("PvE", "PvP", "RP PvP"), the token before "Realm" is the region.
    local at
    for i = 2, #t do
        if t[i] == "Realm" and tonumber(t[i + 1] or "") then at = i break end
    end
    if not at then
        -- Unknown layout (another cluster, a renamed realm): keep it readable and
        -- drop only the project prefix, as the badge always did.
        local from = (#t >= 3) and 2 or 1
        return table.concat(t, " ", from)
    end
    -- gsub returns (string, count): the parentheses keep the count from leaking
    -- into a caller like ("%s"):format(RealmBucket(x)).
    local region = ((t[at - 1] or ""):gsub("%d+$", ""))
    local rules = table.concat(t, " ", at + 2)
    if region == "" then region = t[1] or "" end
    if rules == "" then return region end
    return ((region .. " " .. rules):gsub("^%s+", ""))
end

-- Compact realm name for the cycler button when the bucket cannot be derived:
-- "CAMWOW EU4 Realm 6 PvP" -> "EU4 Realm 6 PvP". Only the leading cluster prefix
-- is dropped — the rest is what tells the realms apart, so nothing is invented.
-- Global on purpose: the main chunk is at the Lua 5.1 ceiling of 200 locals.
function RealmShortName(realm)
    if type(realm) ~= "string" or realm == "" then return "?" end
    local t = {}
    for w in realm:gmatch("%S+") do t[#t + 1] = w end
    -- the first token is the project prefix when there are at least three
    local from = (#t >= 3) and 2 or 1
    return table.concat(t, " ", from)
end

local function TacticalFilter(parent, key, x)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(NSP_CONST.FILTER_W, 25)
    button:SetPoint("LEFT", x, 0)
    button.bg = button:CreateTexture(nil, "BACKGROUND")
    button.bg:SetAllPoints()
    button.label = NewText(button, 10)
    button.label:SetPoint("CENTER")
    -- Ширина подписи = ширина кнопки минус поля. Подпись рисуется
    -- GameFontNormal (12pt): в 106px "Partage nouveaux 1451" переносилась на
    -- вторую строку и вылезала за кнопку высотой 25px.
    button.label:SetWidth(NSP_CONST.FILTER_W - 6)
    button.key = key
    button:SetScript("OnClick", function(self) tactical.filter = self.key; TacticalUpdate() end)
    button:SetScript("OnEnter", function(self) if tactical.filter ~= self.key then self.bg:SetColorTexture(0.18, 0.13, 0.06, 1) end end)
    button:SetScript("OnLeave", function(self) TacticalFilterState(self, tactical.filter == self.key) end)
    tactical.filters[key] = button
end

-- ⚠️ Фильтры мира, класса и уровня УДАЛЕНЫ 26.11.2026 по решению владельца:
-- «фильтр убираем полностью, будет такое только на сайте». Вместе с ними ушли
-- селекторы (TacticalRealmCycler/TacticalClassCycler/TacticalLevelCycler и их
-- State-функции), списки значений для них и клик-фильтр по столбцу гистограммы.
-- Разрезы по мирам, классам и уровням делает сайт, где есть вся база; окно
-- показывает только список последних встреч.

-- Карточка метрики. Геометрия и шрифты — ПАРАМЕТРЫ (08.12.2026: «растяни по
-- длине окна, сделай крупнее и чтобы сверху был»): раньше внутри были вписаны
-- -52 и 55, из-за чего три карточки занимали 684 px из 876 и висели в середине
-- с пустым отступом сверху.
local function TacticalMetric(parent, x, y, width, height, label)
    local card = TacticalPanel(parent)
    card:SetPoint("TOPLEFT", x, y)
    card:SetSize(width, height)
    card.label = NewText(card, 10, 0.62, 0.55, 0.4)
    card.label:SetPoint("TOPLEFT", 12, -9)
    card.label:SetText(label)
    -- Тонкая линия под подписью: отделяет «шапку» карточки от числа.
    card.rule = card:CreateTexture(nil, "ARTWORK")
    card.rule:SetPoint("TOPLEFT", 10, -28)
    card.rule:SetPoint("TOPRIGHT", -10, -28)
    card.rule:SetHeight(1)
    card.rule:SetColorTexture(0.24, 0.19, 0.10, 1)
    card.value = NewText(card, 22, 0.95, 0.92, 0.85)
    card.value:SetPoint("BOTTOMLEFT", 12, 9)
    card.detail = NewText(card, 10, 0.75, 0.6, 0.3)
    card.detail:SetPoint("BOTTOMRIGHT", -11, 11)
    return card
end

TacticalUpdate = function()
    -- The widgets are built lazily by BuildWindow(): a caller that runs before
    -- the player window was ever opened has nothing to update. Without this the
    -- update died on `tactical.total.value` (nil) — seen in game 09.11.2026 when
    -- the realm checkbox repainted the list from the settings window.
    if not tactical.total then return end
    local tWin = (type(NspNow) == "function" and NspNow()) or 0
    local ok, err = pcall(function()
        local st = TacticalStats()
        -- Числа, у которых есть одноимённый таб, берём из отбора списка
        -- (NspTabCounts), иначе «на табе 462» спорит с «в списке 462».
        -- Карточка «ОБНАРУЖЕНО», фракции, график уровней и классы с 30.11.2026
        -- берутся из СНИМКА САЙТА (NearbySpy_Data): локальная база держит только
        -- свежие встречи (NSP_CONST.REC_CAP), поэтому на вопрос «сколько всего
        -- игроков» честно отвечает только она. Локальные числа остались для
        -- окон (15m/1h/5m/новые за сессию) — они про список, а не про мир.
        local tabN = NspTabCounts(time())
        local cen = st.census
        local totalKnown = cen and cen.total or st.total
        tactical.total.value:SetText(NspShortNum(totalKnown))
        -- Дата снимка прямо в подписи карточки: число от сайта — это данные на
        -- дату, а не живой счётчик, и игрок должен видеть, на какую.
        tactical.total.label:SetText(cen and cen.generated > 0
            and (L("UI_DETECTED") .. " - " .. date("%d.%m", cen.generated))
            or L("UI_DETECTED"))
        tactical.total.detail:SetText("+" .. NspShortNum(tabN.newAll) .. " " .. L("UI_NEW_SHORT"))
        tactical.fresh.value:SetText(NspShortNum(tabN.freshWin or tabN.fresh))
        tactical.fresh.detail:SetText((("15m %s; 1h %s"):format(NspShortNum(st.f15), NspShortNum(st.f60))))
        -- Фракции: из снимка, если он есть. «Неизвестно» — остаток от total, а не
        -- отдельный счётчик: локальный проход видит только свежие записи и
        -- показал бы «? 0» при сотнях тысяч на сайте.
        local nHorde, nAlliance, nUnknown = st.horde, st.alliance, st.unknown
        if cen then
            local f = cen.factions or {}
            nHorde = tonumber(f.Horde) or 0
            nAlliance = tonumber(f.Alliance) or 0
            nUnknown = cen.total - nHorde - nAlliance
            if nUnknown < 0 then nUnknown = 0 end
        end
        tactical.factions.value:SetText(("|cffff6666%s %s|r ; |cff6699ff%s %s|r"):format(L("HORDE"), NspShortNum(nHorde), L("ALLIANCE"), NspShortNum(nAlliance)))
        tactical.factions.detail:SetText(nUnknown > 0 and ("? " .. NspShortNum(nUnknown)) or "")

        -- График уровней: массив снимка (60 значений, индекс = уровень).
        local level, levelN = st.level, st.levelN
        if cen and cen.levels then
            level, levelN = {}, 0
            for i = 1, 60 do
                local n = tonumber(cen.levels[i]) or 0
                level[i] = n
                levelN = levelN + n
            end
        end

        -- Максимальный уровень (обычно 60) уходит с гистограммы в карточку
        -- «на капе» справа — как на сайте (29.12.2026).
        local capLevel, capCount = 0, 0
        for levelNum = 1, 60 do
            local count = level[levelNum] or 0
            if count > 0 and levelNum > capLevel then
                capLevel, capCount = levelNum, count
            end
        end

        local maxCount, peakLevel = 0, 0
        for levelNum = 1, 59 do
            if levelNum ~= capLevel then
                local count = level[levelNum] or 0
                if count > maxCount then maxCount, peakLevel = count, levelNum end
            end
        end
        for levelNum = 1, 59 do
            local bar = tactical.bars[levelNum]
            local count = levelNum == capLevel and 0 or (level[levelNum] or 0)
            if bar then
                bar:SetHeight(maxCount > 0 and math.max(1, math.floor(NSP_CONST.LEVEL_CHART_H * count / maxCount + 0.5)) or 1)
                if levelNum == peakLevel then bar:SetColorTexture(0.98, 0.8, 0.35, 1)
                else bar:SetColorTexture(0.12, 0.55 + levelNum / 400, 0.42 + levelNum / 500, 0.92) end
            end
        end
        -- Подпись короткая (30.12.2026): график сжался под карточку капа, и
        -- длинная строка «макс … ср. …» в панель не влезала — только итог.
        if maxCount > 0 then
            tactical.chartLabel:SetText(L("CHART_LABEL"):format(NspShortNum(levelN)))
        else tactical.chartLabel:SetText(L("CHART_EMPTY")) end

        -- Карточка «на капе»: число игроков максимального уровня, доля от
        -- игроков с известным уровнем и столбики по классам (maxLevelByClass
        -- из датапака). Доли классов — от capCount, как на сайте.
        if tactical.cap then
            local capLv = capLevel > 0 and capLevel or 60
            local capPct = capCount > 0 and levelN > 0 and 100 * capCount / levelN or nil
            tactical.capCount:SetText(capCount > 0 and NspShortNum(capCount) or "-")
            tactical.capShare:SetText(capPct
                and L("CHART_CAP_SHARE"):format(("%.1f"):format(capPct))
                or L("CHART_EMPTY"))
            tactical.capLabel:SetText(L("CHART_CAP_LABEL"):format(capLv))
            if tactical.capTip then
                tactical.capTip.capTipText = capPct
                    and L("CHART_CAP_SHARE_D"):format(("%.1f"):format(capPct), NspShortNum(levelN))
                    or nil
            end
            local capCls = NspCapClasses(cen)
            local topCls = 0
            for i = 1, #capCls do
                if capCls[i].count > topCls then topCls = capCls[i].count end
            end
            for i = 1, #tactical.capCols do
                local col, item = tactical.capCols[i], capCls[i]
                if item and topCls > 0 and capCount > 0 then
                    col:Show()
                    col.bar:SetHeight(math.max(2, math.floor(50 * item.count / topCls + 0.5)))
                    local r, g, b = ClassColorRGB(item.file)
                    col.bar:SetColorTexture(r, g, b, 0.92)
                    TacticalClassIcon(col.icon, item.file)
                    col.capName = ClassDisplayName(item.file)
                    col.capValue = ("%s (%s%%)"):format(NspShortNum(item.count),
                        ("%.1f"):format(100 * item.count / capCount))
                else
                    col:Hide()
                end
            end
        end

        local top = st.censusTop or st.top
        for i = 1, NSP_CONST.CLASS_BARS do
            local row, item = tactical.classes[i], top[i]
            if item and top[1] and top[1].count > 0 then
                row:Show()
                TacticalClassIcon(row.icon, item.file)
                row.label:SetText(item.label)
                row.label:SetTextColor(0.85, 0.82, 0.75)
                -- count + share of all players: the top classes are nearly
                -- equal (3026/2992/2894), a pure max-relative bar looks flat
                row.value:SetText(("%s (%.0f%%)"):format(NspShortNum(item.count), 100 * item.count / math.max(1, totalKnown)))
                local r, g, b = ClassColorRGB(item.file)
                if row.bar then
                    row.bar:SetMinMaxValues(0, top[1].count)
                    row.bar:SetValue(item.count)
                    row.bar:SetStatusBarColor(r, g, b, 0.9)
                else
                    row.fill:SetWidth(math.max(1, math.floor(100 * item.count / math.max(1, top[1].count) + 0.5)))
                    row.fill:SetColorTexture(r, g, b, 0.9)
                end
            else row:Hide() end
        end

        -- Числа на табах — из NspTabCounts: у «Свежих» и «Обмена» это длина
        -- списка (не спорят с ним), у «Новых» — сколько новых ВСЕГО за сессию,
        -- даже если в список помещается только 500. У «Все» числа нет: это
        -- размер базы, а не список (решение владельца 26.11.2026).
        tactical.filters.all.label:SetText(L("UI_ALL"))
        tactical.filters.fresh.label:SetText(L("UI_FRESH") .. " " .. NspShortNum(tabN.fresh))
        tactical.filters.new.label:SetText(L("UI_NEW") .. " " .. NspShortNum(tabN.newAll))
        tactical.filters.peern.label:SetText(L("UI_PEER_NEW") .. " " .. NspShortNum(tabN.peern))
        for key, button in pairs(tactical.filters) do TacticalFilterState(button, key == tactical.filter) end
        tactical.count:SetText(NspShortNum(TacticalRows()) .. " / " .. NspShortNum(st.total))
        tactical.status:SetText("|cff45dc9b+|r " .. L("UI_LIVE") .. " ; " .. TacticalSources())
    end)
    -- Замер перерисовки (08.12.2026): окно фризило через равный интервал, и
    -- нужно видеть ЦЕНУ в миллисекундах по частям (перебор базы, табы, строки),
    -- а не догадываться. Пишется в SV: winMs/winMsMax/winN + winListMs/winTabMs.
    if tWin > 0 then
        local okD, dbW = pcall(GetDB)
        if okD and type(dbW) == "table" and type(dbW.debug) == "table" then
            local ms = math.floor(((type(NspNow) == "function" and NspNow() or 0) - tWin) + 0.5)
            dbW.debug.winMs = ms
            if ms > (tonumber(dbW.debug.winMsMax) or 0) then dbW.debug.winMsMax = ms end
            dbW.debug.winN = (tonumber(dbW.debug.winN) or 0) + 1
            dbW.debug.winSum = (tonumber(dbW.debug.winSum) or 0) + ms
            -- «медленная» = заметная глазом (>50 мс); именно она и даёт фриз
            if ms >= 50 then
                dbW.debug.winSlow = (tonumber(dbW.debug.winSlow) or 0) + 1
            end
        end
    end
    if not ok then P(L("ERR_LIST") .. tostring(err)) end
end

-- NspRequestRepaint() — «перерисуй окно скоро», а не на каждый пакет.
--
-- Зачем (29.11.2026): TacticalUpdate вызывался только из OnShow, клика по табу
-- и галочки «все миры». Пока окно открыто, приход записей из канала ничего не
-- перерисовывал: в чат шли «Peer in: … new» пачками, а числа на вкладках стояли
-- на месте (жалоба владельца «вкладка обмен не увеличивается»).
--
-- Звать TacticalUpdate прямо из приёма нельзя: он пересчитывает агрегаты и
-- перебирает базу — на пачке из 5 записей это несколько полных перерисовок в
-- секунду. Поэтому вызовы СКЛЕИВАЮТСЯ: первый ставит отложенную перерисовку,
-- остальные в окне ожидания ничего не делают. Задержка — REPAINT_DELAY.
function NspRequestRepaint()
    local shown = NspPlayersShown
    if type(shown) ~= "function" or not shown() then return end
    if tactical.repaintDue then return end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then
        local refresh = NspPlayersRefresh or function() return pcall(TacticalUpdate) end
        refresh()   -- клиент без таймеров: лучше сразу, чем никогда
        return
    end
    tactical.repaintDue = true
    C_Timer.After(NSP_CONST.REPAINT_DELAY, function()
        tactical.repaintDue = nil
        if not shown() then return end
        -- ── Пропуск бесполезной перерисовки (08.12.2026) ────────────────────
        -- Пока список в кэше (TTL 5 с) и режим с поиском не менялись, экран
        -- показал бы ровно то же самое: записи приходят, но в видимую верхушку
        -- не попадают. Перерисовка стоит ~40–90 мс, поэтому в час-пик в столице
        -- она и была «фризом через равный интервал».
        local cache = tactical.listCache
        local skip = false
        if cache and type(time) == "function" and type(GetDB) == "function" then
            local okK, wantKey = pcall(function()
                return table.concat({
                    tostring(tactical.filter), tostring(GetDB().peerAllRealms),
                    tostring(math.floor(time() / 5)), tostring(tactical.search or ""),
                }, "|")
            end)
            skip = okK and cache.key == wantKey
        end
        if skip then
            tactical.repaintSkipped = (tactical.repaintSkipped or 0) + 1
            local okD, dbS = pcall(GetDB)
            if okD and type(dbS) == "table" and type(dbS.debug) == "table" then
                dbS.debug.winSkip = (tonumber(dbS.debug.winSkip) or 0) + 1
            end
            return
        end
        local refresh = NspPlayersRefresh or function() return pcall(TacticalUpdate) end
        refresh()
    end)
end

local function NspBuildPlayersContent(parent)
    -- Верхний блок: три карточки на всю ширину страницы, с самого верха.
    -- Ширины считаются от родителя (страница ~876 px), а не вписаны числами:
    -- иначе на новой странице карточки занимали 684 px и стояли с отступом.
    local pageW = (parent.GetWidth and parent:GetWidth()) or NSP_CONST.WIN_W
    -- Поля 8 px, а не 16 (замечание владельца 08.12.2026: «отступы всё ещё
    -- большие, можно сказать в два раза»). Одно число задаёт рамку всей
    -- страницы: карточки, график, классы, тулбар, шапка и список берут его же,
    -- поэтому поля не могут разъехаться между блоками.
    local x0, topY, gap = 2, -7, 8
    -- Правые поля разные (владелец, 08.12.2026): у верхних блоков 7 px, у списка
    -- 12 px — список читается как таблица и ему нужен воздух у полосы прокрутки.
    local xrBlocks, xrList = 7, 24
    local cardH = 74
    local totalW = math.max(360, pageW - x0 - xrBlocks)
    local cardW = math.floor((totalW - 2 * gap) / 3)
    -- Остаток от деления на три отдаём третьей карточке, иначе ряд кончается на
    -- 1-2 px раньше правого поля, и это видно как неровный край (08.12.2026).
    local cardLastW = totalW - 2 * (cardW + gap)
    -- Ширина всей нижней части — ровно как у верхних карточек (замечание
    -- владельца 08.12.2026: «уменьшить отступы слева и справа, чтобы было как
    -- сверху»). Раньше строки были 812 при тулбаре 848 и правом отступе 32:
    -- список стоял уже карточек и с дыркой справа. 22 px внутри — жёлоб под
    -- полосу прокрутки шаблона: она живёт ВНУТРИ области списка и не должна
    -- налезать на последнюю колонку.
    local listW = math.max(360, pageW - x0 - xrList)
    tactical.listW = listW - 22
    -- Правая колонка («Контакт») — от правого края строки, а не от константы
    -- окна: список теперь шире прежних 812 px.
    tactical.seenX = tactical.listW - NSP_CONST.COL_SEEN_W - 8
    tactical.total = TacticalMetric(parent, x0, topY, cardW, cardH, L("UI_DETECTED"))
    tactical.fresh = TacticalMetric(parent, x0 + cardW + gap, topY, cardW, cardH, L("UI_ACTIVE5"))
    tactical.factions = TacticalMetric(parent, x0 + 2 * (cardW + gap), topY, cardLastW, cardH,
        L("UI_FACTIONS"))
    ApplyFont(tactical.factions.value, 12)
    tactical.topY, tactical.cardH = topY, cardH

    -- ниже — цепочка от низа карточек: график, классы, тулбар, шапка, список
    local chartTop = topY - cardH - 10
    -- Второй ряд выровнен по верхним карточкам (замечание владельца 08.12.2026):
    -- график занимает ширину ДВУХ карточек с зазором, панель классов — ровно
    -- ширину третьей и начинается там же, где карточка «Фракции».
    local areaW = cardW * 2 + gap
    local classesX = x0 + 2 * (cardW + gap)
    local classesW = cardLastW
    -- Карточка «на капе» справа от графика (29.12.2026, как на главной сайта):
    -- 60-й уровень снят с гистограммы и вынесен в отдельный блок. На бывшей
    -- площади графика (две карточки) пропорция 2:1 — уровни 1..59 | кап.
    local capW = math.floor(areaW / 3)
    local capX = x0 + areaW - capW
    local chartW = areaW - capW - gap
    tactical.chartW, tactical.capW, tactical.capX = chartW, capW, capX
    tactical.classesW, tactical.classesX = classesW, classesX
    local chart = TacticalPanel(parent)
    chart:SetPoint("TOPLEFT", x0, chartTop); chart:SetSize(chartW, 100)
    tactical.chartLabel = NewText(chart, 9, 0.62, 0.55, 0.42)
    tactical.chartLabel:SetPoint("TOPLEFT", 9, -7)
    -- Шаг столбцов считается от ширины панели: при выравнивании по карточкам
    -- она изменилась, и константа оставляла бы дырку справа. Столбцов 59:
    -- 60-й уровень уехал в карточку «на капе» справа.
    local chartStep = (chartW - 22) / 59
    tactical.chartStep = chartStep
    for level = 1, 59 do
        local bar = chart:CreateTexture(nil, "ARTWORK")
        bar:SetPoint("BOTTOMLEFT", 9 + (level - 1) * chartStep, 10)
        bar:SetWidth(math.max(2, chartStep - 1.5)); bar:SetHeight(1)
        tactical.bars[level] = bar
        -- ⚠️ Прозрачная кнопка-цель поверх столбца УБРАНА 26.11.2026: клик по
        -- уровню больше не фильтрует (фильтры только на сайте), а кнопка без
        -- обработчика — это 60 лишних фреймов и ложное «сюда можно нажать».
    end
    local axis = chart:CreateTexture(nil, "ARTWORK")
    axis:SetPoint("BOTTOMLEFT", 8, 9)
    axis:SetSize(chartW - 20, 1); axis:SetColorTexture(0.3, 0.24, 0.12, 1)

    -- Карточка «на капе» (справа от графика): сколько игроков на максимальном
    -- уровне, какая это доля от игроков с известным уровнем и как они
    -- разложены по классам — как карточка на главной сайта (29.12.2026).
    local cap = TacticalPanel(parent)
    cap:SetPoint("TOPLEFT", capX, chartTop); cap:SetSize(capW, 100)
    tactical.cap = cap
    tactical.capCount = NewText(cap, 18, 0.94, 0.73, 0.04)
    tactical.capCount:SetPoint("TOPLEFT", 8, -4)
    -- Верх карточки в три колонки (30.12.2026): число слева, доля по центру,
    -- «ур. 60» справа. Разделители не нужны — блоки и так разнесены.
    -- Полная формулировка доли — в подсказке наведения.
    tactical.capShare = NewText(cap, 9, 0.72, 0.68, 0.58)
    tactical.capShare:SetPoint("TOP", 0, -9)
    tactical.capShare:SetWidth(capW - 16); tactical.capShare:SetJustifyH("CENTER")
    pcall(tactical.capShare.SetWordWrap, tactical.capShare, false)
    tactical.capLabel = NewText(cap, 9, 0.72, 0.68, 0.58)
    tactical.capLabel:SetPoint("TOPRIGHT", -8, -9)
    tactical.capLabel:SetWidth(math.max(40, capW / 3)); tactical.capLabel:SetJustifyH("RIGHT")
    pcall(tactical.capLabel.SetWordWrap, tactical.capLabel, false)
    local capTip = CreateFrame("Button", nil, cap)
    capTip:SetPoint("TOPLEFT", 4, -2); capTip:SetSize(capW - 8, 26)
    capTip:SetScript("OnEnter", function(self)
        if not GameTooltip or not self.capTipText then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(self.capTipText, 0.9, 0.86, 0.72)
        GameTooltip:Show()
    end)
    capTip:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    tactical.capTip = capTip
    -- 9 столбиков классов: сам столбец и иконка класса снизу. Проценты над
    -- столбцами не пишем (30.12.2026) — они есть в подсказке при наведении,
    -- а без строки процентов столбцы стали выше. Имена классов в такую ширину
    -- не влезают, иконки классов клиент знает.
    tactical.capCols = {}
    local capGap = 2
    local capColW = math.max(10, math.floor((capW - 16 - 8 * capGap) / 9))
    for i = 1, 9 do
        local col = CreateFrame("Button", nil, cap)
        col:SetSize(capColW, 66)
        col:SetPoint("BOTTOMLEFT", 8 + (i - 1) * (capColW + capGap), 3)
        col.icon = col:CreateTexture(nil, "ARTWORK")
        col.icon:SetSize(12, 12); col.icon:SetPoint("BOTTOM", 0, 0)
        col.bar = col:CreateTexture(nil, "ARTWORK")
        col.bar:SetPoint("BOTTOMLEFT", 0, 15); col.bar:SetWidth(capColW); col.bar:SetHeight(1)
        col.bar:SetColorTexture(0.5, 0.5, 0.5, 0.9)
        col:Hide()
        col:SetScript("OnEnter", function(self)
            local name, value = self.capName, self.capValue
            if not name or not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(name, 1, 1, 1)
            if value then GameTooltip:AddLine(value, 0.82, 0.88, 0.88) end
            GameTooltip:Show()
        end)
        col:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        tactical.capCols[i] = col
    end

    local classes = TacticalPanel(parent)
    classes:SetPoint("TOPLEFT", classesX, chartTop)
    classes:SetSize(classesW, 100)
    local classRowW = classesW - 18
    local classBarW = math.max(40, classRowW - 92 - 8)
    local classTitle = NewText(classes, 9, 0.62, 0.55, 0.42)
    classTitle:SetPoint("TOPLEFT", 9, -7); classTitle:SetText(L("UI_CLASSES"))
    for i = 1, NSP_CONST.CLASS_BARS do
        local row = CreateFrame("Button", nil, classes)
        row:SetSize(classRowW, 20); row:SetPoint("TOPLEFT", 9, -23 - (i - 1) * 23)
        row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(18, 18); row.icon:SetPoint("LEFT")
        row.label = NewText(row, 9, 0.85, 0.82, 0.75); row.label:SetPoint("LEFT", 23, 0); row.label:SetWidth(68); row.label:SetJustifyH("LEFT")
        -- StatusBar is the native bar widget (min/max/value, it fills itself);
        -- texture fallback if the custom beta lacks the widget
        local okBar, bar = pcall(CreateFrame, "StatusBar", nil, row)
        if okBar and bar and bar.SetMinMaxValues then
            bar:SetPoint("LEFT", 92, 0); bar:SetSize(classBarW, 13)
            bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
            bar:SetMinMaxValues(0, 1); bar:SetValue(0)
            local bg = bar:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints(); bg:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.bar = bar
            -- value rides INSIDE the bar (XP-bar style): with the client's
            -- default font a separate right-side label overlapped the fill;
            -- light text + dark shadow stays readable on both the fill and
            -- the dark track
            row.value = NewText(bar, 9, 0.95, 0.93, 0.88)
            row.value:SetPoint("RIGHT", -4, 0)
            row.value:SetShadowOffset(1, -1)
            row.value:SetShadowColor(0, 0, 0, 0.9)
        else
            if bar and bar.Hide then bar:Hide() end
            local track = row:CreateTexture(nil, "BACKGROUND"); track:SetPoint("LEFT", 92, 0); track:SetSize(classBarW, 8); track:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.fill = row:CreateTexture(nil, "ARTWORK"); row.fill:SetPoint("LEFT", 92, 0); row.fill:SetHeight(8); row.fill:SetWidth(1)
            row.value = NewText(row, 9); row.value:SetPoint("RIGHT", -1, 0)
        end
        tactical.classes[i] = row
        -- ⚠️ Клик и подсветка «выбранного класса» УБРАНЫ 26.11.2026: панель
        -- классов стала чисто информационной (фильтры переехали на сайт).
        -- OnEnter/OnLeave оставлены только как подсветка наведения.
        row:SetScript("OnEnter", function(self)
            self.label:SetTextColor(1, 0.9, 0.6)
        end)
        row:SetScript("OnLeave", function(self)
            self.label:SetTextColor(0.85, 0.82, 0.75)
        end)
    end

    local toolbar = TacticalPanel(parent)
    local toolbarTop = chartTop - 112
    -- Плашка табов — по правому полю ВЕРХНИХ блоков (7 px), а не по полю списка
    -- (24): у списка это поле занято полосой прокрутки, и табы с ним не совпадали
    -- (просьба владельца 10.12.2026). Сам список не трогаем — иначе полоса
    -- прокрутки вылезает за блоки.
    local toolbarW = math.max(360, pageW - x0 - xrBlocks)
    toolbar:SetPoint("TOPLEFT", x0, toolbarTop); toolbar:SetSize(toolbarW, 31)
    -- Четыре таба одной строкой. Позиции считаются из констант, а не вписаны
    -- числами: при смене ширины окна или подписи достаточно поправить
    -- FILTER_X0 / FILTER_W / FILTER_STEP, и ряд остаётся ровным.
    -- tile 1..3: все / свежие / новые
    TacticalFilter(toolbar, "all", NSP_CONST.FILTER_X0)
    TacticalFilter(toolbar, "fresh", NSP_CONST.FILTER_X0 + NSP_CONST.FILTER_STEP)
    TacticalFilter(toolbar, "new", NSP_CONST.FILTER_X0 + 2 * NSP_CONST.FILTER_STEP)
    -- tile 4: what the exchange channel taught us THIS SESSION (peerNew).
    -- The "everything the channel ever delivered" tab was dropped: it mixed
    -- records of unknown age with fresh ones and answered no question the
    -- session view does not answer.
    TacticalFilter(toolbar, "peern", NSP_CONST.FILTER_X0 + 3 * NSP_CONST.FILTER_STEP)
    -- Счётчик "показано / всего" — 7pt (small): подпись табов идёт 12pt, и
    -- счётчик того же размера отъедал место у последнего таба.
    -- Поле поиска по имени: справа от табов. Ставится сразу, потому что в окне
    -- иначе нечем ответить на «найди игрока по имени» — фильтров мира/класса в
    -- окне нет (они на сайте), а листать 500 строк глазами бессмысленно.
    local sbox = CreateFrame("EditBox", nil, toolbar)
    sbox:SetSize(150, 21)
    sbox:SetPoint("LEFT", toolbar, "LEFT", NSP_CONST.FILTER_X0 + 4 * NSP_CONST.FILTER_STEP, 0)
    sbox:SetAutoFocus(false)
    -- правый отступ больше: внутри поля справа живёт крестик очистки
    sbox:SetTextInsets(4, 20, 0, 0)
    local fobj = FontObjectFor(10)
    if fobj and sbox.SetFontObject then pcall(sbox.SetFontObject, sbox, fobj) end
    local sbg = sbox:CreateTexture(nil, "BACKGROUND")
    sbg:SetAllPoints()
    sbg:SetColorTexture(0.09, 0.073, 0.05, 1)
    -- Кнопка очистки поиска (08.12.2026): «удалить поиск одним кликом». Внутри
    -- поля, справа, видна только когда есть текст. Символ — ASCII "x": у «×»
    -- (U+00D7) в шрифте этого клиента нет гарантии (· и ★ рисуются квадратиком).
    local sclear = CreateFrame("Button", nil, sbox)
    sclear:SetSize(16, 16)
    sclear:SetPoint("RIGHT", sbox, "RIGHT", -2, 0)
    sclear.label = NewText(sclear, 10, 0.62, 0.55, 0.42)
    sclear.label:SetPoint("CENTER", 0, 0)
    sclear.label:SetText("x")
    sclear:SetScript("OnEnter", function(self) self.label:SetTextColor(1, 0.86, 0.55) end)
    sclear:SetScript("OnLeave", function(self) self.label:SetTextColor(0.62, 0.55, 0.42) end)
    sclear:SetScript("OnClick", function()
        sbox:SetText("")
        tactical.search = ""
        tactical.listCache = nil
        if sbox.placeholder then sbox.placeholder:Show() end
        sclear:Hide()
        pcall(TacticalUpdate)
    end)
    sclear:Hide()
    sbox.clear = sclear
    sbox.placeholder = NewText(sbox, 9, 0.45, 0.40, 0.32)
    sbox.placeholder:SetPoint("LEFT", 5, 0)
    sbox.placeholder:SetText(L("UI_SEARCH"))
    -- Перерисовка не на каждую букву: список из 500 строк перестраивается
    -- заметно, поэтому ввод склеивается тем же приёмом, что и пакеты канала.
    local function SearchChanged(self)
        local txt = (self.GetText and self:GetText()) or ""
        txt = NspFoldCase(txt):gsub("^%s+", ""):gsub("%s+$", "")
        tactical.search = txt
        if self.placeholder then
            if txt == "" then self.placeholder:Show() else self.placeholder:Hide() end
        end
        -- крестик есть только когда есть что очищать
        if self.clear then
            if txt == "" then self.clear:Hide() else self.clear:Show() end
        end
        if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            if not tactical.searchDue then
                tactical.searchDue = true
                C_Timer.After(0.2, function()
                    tactical.searchDue = false
                    TacticalUpdate()
                end)
            end
        else
            TacticalUpdate()
        end
    end
    sbox:SetScript("OnTextChanged", function(self, userInput) SearchChanged(self) end)
    sbox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    sbox:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
    tactical.searchBox = sbox

    tactical.count = NewText(toolbar, 7, 0.6, 0.53, 0.4)
    tactical.count:SetPoint("RIGHT", -NSP_CONST.COUNT_X, 0)

    -- ⚠️ Ряд селекторов (мир / класс / уровень) УДАЛЁН 26.11.2026 по решению
    -- владельца: фильтры живут только на сайте. Вместе с ним освободилось 32 px
    -- по вертикали — таблица, заголовок и скролл подняты на столько же, иначе
    -- осталась бы пустая полоса.
    local tableHeader = CreateFrame("Frame", nil, parent)
    local headerTop = toolbarTop - 33
    tableHeader:SetPoint("TOPLEFT", x0, headerTop); tableHeader:SetSize(listW, 24)
    local thBg = tableHeader:CreateTexture(nil, "BACKGROUND"); thBg:SetAllPoints(); thBg:SetColorTexture(0.07, 0.055, 0.035, 1)
    -- Заголовки берут X из тех же констант, что и строки: при смене ширины
    -- окна они не могут разъехаться с данными.
    local h1 = NewText(tableHeader, 9, 0.62, 0.55, 0.4); h1:SetPoint("LEFT", NSP_CONST.COL_NAME_X, 0); h1:SetText(L("UI_PLAYER"))
    local h2 = NewText(tableHeader, 9, 0.62, 0.55, 0.4); h2:SetPoint("LEFT", NSP_CONST.COL_PROF_X, 0); h2:SetText(L("UI_PROFILE"))
    local h3 = NewText(tableHeader, 9, 0.62, 0.55, 0.4); h3:SetPoint("LEFT", NSP_CONST.COL_ZONE_X, 0); h3:SetText(L("UI_ZONE"))
    local h4 = NewText(tableHeader, 9, 0.62, 0.55, 0.4); h4:SetPoint("LEFT", tactical.seenX, 0); h4:SetText(L("UI_CONTACT"))

    local okSf, sf = pcall(CreateFrame, "ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    if not okSf or not sf then sf = CreateFrame("ScrollFrame", nil, parent) end
    sf:SetPoint("TOPLEFT", x0, headerTop - 24); sf:SetPoint("BOTTOMRIGHT", -xrList, 43)
    local content = CreateFrame("Frame", nil, sf)
    content:SetSize(tactical.listW or NSP_CONST.LIST_W, 1)
    sf:SetScrollChild(content)
    tactical.listHost = content
    -- Прокрутка списка (04.12.2026): строки в пуле переезжают, поэтому на любое
    -- движение полосы или колеса надо перерисовать видимую область.
    tactical.sf = sf
    pcall(function()
        sf:SetScript("OnVerticalScroll", function() TacticalUpdate() end)
        local wheel = function(self, delta) NspTacticalScrollBy(delta) end
        sf:SetScript("OnMouseWheel", wheel)
        content:SetScript("OnMouseWheel", wheel)
    end)

    tactical.status = NewText(parent, 9, 0.55, 0.5, 0.4); tactical.status:SetPoint("BOTTOMLEFT", x0 + 1, 20)
    local hint = NewText(parent, 9, 0.4, 0.36, 0.28)
    hint:SetPoint("BOTTOMLEFT", x0 + 1, 7)
    hint:SetText(L("WIN_HINT"))
end

-- ============ server census window (NearbySpy_Data companion) ============
-- The data module ships a weekly aggregated snapshot as the global
-- NearbySpyData (rendered by the site /api/datapack.lua — the addon itself
-- has no HTTP). Separate window by design (Spy Classic convention: the
-- tactical window stays lean, statistics get their own). Widgets are built
-- once; every Show re-reads the global, so a data-module update between
-- sessions is picked up without a rebuild.
local svr = {}

-- ── Выбор среза «Статистики» (30.12.2026) ───────────────────────────────────
-- Раньше страница показывала только срез своего мира (или общий агрегат, если
-- среза не было). Теперь в шапке есть селектор: все миры, PvE-миры, PvP-миры
-- или конкретный мир. PvE/PvP — не готовые поля снимка: аддон суммирует
-- срезы миров, у которых имя заканчивается на PvE / PvP (так миры названы в
-- realm_modes на сайте: «CAMWOW EU5 Realm 1 PvE», «CAMWOW EU5 Realm 9 RP PvP»).
-- Global, не local: главный чанк стоит у потолка Lua 5.1 в 200 локалов.

function NspSvrRealmMode(name)
    if type(name) ~= "string" then return nil end
    if name:match("[Pp][Vv][Pp]%s*$") then return "pvp" end
    if name:match("[Pp][Vv][Ee]%s*$") then return "pve" end
    return nil
end

function NspSvrGameSnapshot()
    local data = NearbySpyData
    if type(data) ~= "table" or type(data.games) ~= "table" then return nil end
    local db = GetDB()
    local game = type(db) == "table" and db.game or nil
    return data.games[game] or data.games.forever
end

-- Выбранный срез: «all» / «pve» / «pvp». Ничего не выбрано — все миры.
-- Поштучный выбор мира убран 30.12.2026 по просьбе владельца: для выбора
-- достаточно режимов (Hardcore добавим, когда режим появится в realm_modes).
function NspSvrEffectiveChoice()
    if svr.choice then return svr.choice end
    return "all"
end

function NspSvrScopeEntries()
    local entries = { { value = "all", text = L("SVR_SCOPE_ALL") } }
    local g = NspSvrGameSnapshot()
    local hasPve, hasPvp = false, false
    if type(g) == "table" and type(g.realms) == "table" then
        for name in pairs(g.realms) do
            local m = NspSvrRealmMode(name)
            if m == "pve" then hasPve = true
            elseif m == "pvp" then hasPvp = true end
        end
    end
    if hasPve then entries[#entries + 1] = { value = "pve", text = L("SVR_SCOPE_PVE") } end
    if hasPvp then entries[#entries + 1] = { value = "pvp", text = L("SVR_SCOPE_PVP") } end
    return entries
end

-- Сумма срезов миров одного режима. Зоны сливаются по имени и сортируются по
-- числу (в снимке у каждого мира свой топ-10, поэтому сумма по одинаковым
-- зонам — единственный честный способ показать «топ зон PvE»).
function NspSvrAggregate(baseG, mode)
    if type(baseG) ~= "table" or type(baseG.realms) ~= "table" then return nil end
    local out = { total = 0, levels = {}, classes = {}, factions = {}, zones = {}, maxLevelByClass = {} }
    local zoneMap, zoneOrder = {}, {}
    local any = false
    for name, r in pairs(baseG.realms) do
        if type(r) == "table" and NspSvrRealmMode(name) == mode then
            any = true
            out.total = out.total + (tonumber(r.total) or 0)
            if type(r.levels) == "table" then
                for i = 1, 60 do
                    local v = tonumber(r.levels[i])
                    if v then out.levels[i] = (out.levels[i] or 0) + v end
                end
            end
            for k, v in pairs(r.classes or {}) do
                out.classes[k] = (out.classes[k] or 0) + (tonumber(v) or 0)
            end
            for k, v in pairs(r.factions or {}) do
                out.factions[k] = (out.factions[k] or 0) + (tonumber(v) or 0)
            end
            for k, v in pairs(r.maxLevelByClass or {}) do
                out.maxLevelByClass[k] = (out.maxLevelByClass[k] or 0) + (tonumber(v) or 0)
            end
            local zs = r.zones
            if type(zs) == "table" then
                for i = 1, #zs do
                    local z = zs[i]
                    local zn = type(z) == "table" and z[1] or nil
                    if zn then
                        if not zoneMap[zn] then zoneMap[zn] = 0; zoneOrder[#zoneOrder + 1] = zn end
                        zoneMap[zn] = zoneMap[zn] + (tonumber(z[2]) or 0)
                    end
                end
            end
        end
    end
    if not any then return nil end
    table.sort(zoneOrder, function(a, b)
        if zoneMap[a] ~= zoneMap[b] then return zoneMap[a] > zoneMap[b] end
        return a < b
    end)
    for i = 1, math.min(10, #zoneOrder) do
        out.zones[i] = { zoneOrder[i], zoneMap[zoneOrder[i]] }
    end
    return out
end

-- Компактный селектор среза: три уровня (modern DropdownButton → классический
-- UIDropDownMenu → простая кнопка-перебор), как у селекторов настроек.
function NspScopeSelect(parent, width, entriesFn, getCurrent, onPick)
    width = tonumber(width) or 210
    local function currentText()
        local cur = getCurrent()
        local entries = entriesFn()
        for i = 1, #entries do
            if entries[i].value == cur then return entries[i].text end
        end
        return entries[1] and entries[1].text or ""
    end

    local function menuGen(dropdown, rootDescription)
        local entries = entriesFn()
        for i = 1, #entries do
            local e = entries[i]
            rootDescription:CreateRadio(e.text,
                function() return getCurrent() == e.value end,
                function() onPick(e.value) end,
                e.value)
        end
    end

    -- tier 1: современный DropdownButton
    local mdd
    local okModern = pcall(function()
        mdd = CreateFrame("DropdownButton", "NearbySpyScopeDD", parent, "WowStyle2DropdownTemplate")
        if not (mdd.SetupMenu and mdd.SetWidth) then error("WowStyle2 dropdown mixin missing") end
        mdd:SetWidth(width)
        mdd:SetupMenu(menuGen)
    end)
    if okModern and mdd then
        return { kind = "modern", dd = mdd,
            Refresh = function() pcall(mdd.SetupMenu, mdd, menuGen) end }
    end
    if mdd and mdd.Hide then mdd:Hide() end

    -- tier 2: классический UIDropDownMenu
    local dd
    local okDD = pcall(function()
        if type(UIDropDownMenu_Initialize) ~= "function" then error("dropdown api missing") end
        dd = CreateFrame("Frame", "NearbySpyScopeDD", parent, "UIDropDownMenuTemplate")
        UIDropDownMenu_SetWidth(dd, width)
        UIDropDownMenu_Initialize(dd, function()
            local entries = entriesFn()
            local cur = getCurrent()
            for i = 1, #entries do
                local info = UIDropDownMenu_CreateInfo()
                info.text = entries[i].text
                info.value = entries[i].value
                info.checked = (entries[i].value == cur)
                info.func = function(btn)
                    onPick(btn.value)
                    UIDropDownMenu_SetText(dd, currentText())
                end
                UIDropDownMenu_AddButton(info)
            end
        end)
        UIDropDownMenu_SetText(dd, currentText())
    end)
    if okDD and dd then
        return { kind = "classic", dd = dd,
            Refresh = function() UIDropDownMenu_SetText(dd, currentText()) end }
    end
    if dd and dd.Hide then dd:Hide() end

    -- tier 3: кнопка, клик перебирает значения по кругу
    local btn = CreateFrame("Button", "NearbySpyScopeDD", parent)
    btn:SetSize(width, 20)
    local lbl = NewText(btn, 10, 0.9, 0.86, 0.76)
    lbl:SetPoint("LEFT", 4, 0)
    lbl:SetText(currentText())
    local handle = { kind = "button", dd = btn, label = lbl,
        Refresh = function() lbl:SetText(currentText()) end }
    btn:SetScript("OnClick", function()
        local entries = entriesFn()
        local cur = getCurrent()
        local idx = 1
        for i = 1, #entries do
            if entries[i].value == cur then idx = i end
        end
        local nx = entries[idx % #entries + 1]
        if nx then onPick(nx.value); handle.Refresh() end
    end)
    return handle
end

-- ── Содержимое «Сервера» от РЕАЛЬНОГО размера родителя ──────────────────────
-- Раньше раскладка была жёсткой под окно 460x620 с панелями 428 px, поэтому в
-- оболочке (страница ~884x817) данные занимали четверть ширины, а окно висело
-- коробочкой по центру страницы. Теперь геометрия считается от W/H: сетка часов
-- растягивается по ширине панели, полосы классов и зоны — от той же панели, а
-- высота строк классов делит остаток высоты, поэтому на высокой странице низ не
-- пустует. Параметры: top — отступ начала содержимого (в окне с шаблоном под
-- заголовком он больше), heading — рисовать ли свой заголовок раздела.
-- Global, не local: главный чанк стоит у потолка Lua 5.1 в 200 локалов.
function NspBuildServerContent(parent, W, H, top, heading)
    if type(parent) ~= "table" then return end
    W = math.max(360, tonumber(W) or 460)
    H = math.max(420, tonumber(H) or 620)
    local pad = 16
    local panelW = W - pad * 2
    local y = tonumber(top) or -16
    local scopeY = y

    if heading then
        svr.title = NewText(parent, 13, 0.93, 0.88, 0.78)
        svr.title:SetPoint("TOPLEFT", pad, y)
        y = y - 26
    else
        y = y - 24
    end

    -- Селектор среза: все миры / PvE-миры / PvP-миры / конкретный мир.
    svr.scopeDD = NspScopeSelect(parent, 210, NspSvrScopeEntries,
        function() return NspSvrEffectiveChoice() end,
        function(value)
            svr.choice = value
            if type(NspServerRefresh) == "function" then pcall(NspServerRefresh) end
        end)
    if svr.scopeDD and svr.scopeDD.dd and svr.scopeDD.dd.SetPoint then
        pcall(svr.scopeDD.dd.SetPoint, svr.scopeDD.dd, "TOPRIGHT", -pad, scopeY)
    end

    -- ── Шапка: дата снимка, свежесть, всего игроков, фракции полосой ─────────
    svr.date = NewText(parent, 9, 0.62, 0.55, 0.42); svr.date:SetPoint("TOPLEFT", pad, y)
    svr.stale = NewText(parent, 9, 0.9, 0.6, 0.2); svr.stale:SetPoint("TOPRIGHT", -pad, y)
    svr.stale:SetJustifyH("RIGHT")
    y = y - 22
    svr.total = NewText(parent, 18, 0.93, 0.91, 0.87); svr.total:SetPoint("TOPLEFT", pad, y)
    svr.totalLbl = NewText(parent, 9, 0.62, 0.55, 0.42)
    svr.totalLbl:SetPoint("LEFT", svr.total, "RIGHT", 6, -3); svr.totalLbl:SetText(L("SVR_TOTAL"))
    y = y - 28

    -- Фракции: полоса соотношения (орда слева, альянс справа) + подпись с долями.
    -- Раньше была одна строка текстом — по ней не видно перекоса (08.12.2026).
    local facW = panelW - 16
    local facBar = CreateFrame("Frame", nil, parent)
    facBar:SetPoint("TOPLEFT", pad, y); facBar:SetSize(facW, 10)
    local facBg = facBar:CreateTexture(nil, "BACKGROUND")
    facBg:SetAllPoints(); facBg:SetColorTexture(0.1, 0.08, 0.05, 1)
    svr.facBar = facBar
    svr.facH = facBar:CreateTexture(nil, "ARTWORK")
    svr.facH:SetPoint("TOPLEFT", 0, 0); svr.facH:SetPoint("BOTTOMLEFT", 0, 0)
    svr.facH:SetWidth(1); svr.facH:SetColorTexture(0.78, 0.3, 0.26, 1)
    svr.facA = facBar:CreateTexture(nil, "ARTWORK")
    svr.facA:SetPoint("TOPRIGHT", 0, 0); svr.facA:SetPoint("BOTTOMRIGHT", 0, 0)
    svr.facA:SetWidth(1); svr.facA:SetColorTexture(0.36, 0.55, 0.9, 1)
    y = y - 16
    svr.factions = NewText(parent, 10, 0.8, 0.78, 0.7); svr.factions:SetPoint("TOPLEFT", pad, y)
    y = y - 22

    local function Panel(py, ph, pw, px)
        local panel = CreateFrame("Frame", nil, parent)
        panel:SetPoint("TOPLEFT", px or pad, py); panel:SetSize(pw or panelW, ph)
        local bg = panel:CreateTexture(nil, "BACKGROUND"); bg:SetAllPoints()
        bg:SetColorTexture(0.07, 0.055, 0.035, 1)
        local edge = { { "TOPLEFT", "TOPRIGHT", "SetHeight" }, { "BOTTOMLEFT", "BOTTOMRIGHT", "SetHeight" },
                       { "TOPLEFT", "BOTTOMLEFT", "SetWidth" }, { "TOPRIGHT", "BOTTOMRIGHT", "SetWidth" } }
        for i = 1, #edge do
            local e = edge[i]
            local line = panel:CreateTexture(nil, "BORDER")
            line:SetPoint(e[1]); line:SetPoint(e[2]); line[e[3]](line, 1)
            line:SetColorTexture(0.24, 0.19, 0.1, 0.9)
        end
        return panel
    end

    -- Теплокарты «Прайм-тайм» здесь больше нет (29.12.2026): её убрали и с
    -- главной сайта — карта показывала расписание сборщика, а не онлайн.
    -- Колонки классы|уровни начинаются сразу под фракциями.
    -- ── Две колонки: классы | уровни; ниже зоны до кромки страницы ──────────
    -- Строка «моя база: N записей - M снимков» убрана 30.12.2026 по просьбе
    -- владельца; footerH = 4 даёт только зазор до кромки.
    local colGap = 8
    local colW = math.floor((panelW - colGap) / 2)
    local zoneRows = 10
    local footerH = 4
    -- Колонки берут удобную высоту (строки классов до 34 px), а панель зон
    -- тянется от их низа до кромки — иначе на высокой странице под панелью
    -- зон оставалась бы дыра.
    local bottom = -(H - pad)
    local footerY = bottom + footerH
    local colH = math.max(110, math.min(y - footerY - 6 - 230 - 8, 26 + 9 * 35))
    local zonesTop = y - colH - 8
    local zoneH = math.max(118, zonesTop - footerY - 6)

    -- Классы: все 9 с полосами и долями (было топ-3 без процентов)
    local classPanel = Panel(y, colH, colW)
    local ct = NewText(classPanel, 9, 0.62, 0.55, 0.42); ct:SetPoint("TOPLEFT", 8, -7)
    ct:SetText(L("SVR_CLASSES"))
    local classRowH = math.max(14, math.min(34, math.floor((colH - 26) / 9) - 1))
    local classRowW = colW - 16
    -- 96, а не 74: подпись класса по-русски («Чернокнижник») занимает ~76 px,
    -- при 74 она упиралась в полосу
    local classBarLeft = 96
    -- Ширина под число 86 px (а не 60): строка «36 284 (14%)» шире, и число
    -- наезжало на полосу (замечание владельца 08.12.2026). Значение прижато к
    -- правому краю строки, полоса заканчивается перед ним.
    local classValueW = 86
    local classBarW = math.max(40, classRowW - classBarLeft - classValueW - 6)
    svr.classRows = {}
    for i = 1, 9 do
        local row = CreateFrame("Frame", nil, classPanel)
        row:SetSize(classRowW, classRowH)
        row:SetPoint("TOPLEFT", 8, -24 - (i - 1) * (classRowH + 1))
        row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(14, 14); row.icon:SetPoint("LEFT")
        row.label = NewText(row, 9, 0.9, 0.88, 0.8); row.label:SetPoint("LEFT", 18, 0)
        row.label:SetWidth(classBarLeft - 20); row.label:SetJustifyH("LEFT")
        local okBar, bar = pcall(CreateFrame, "StatusBar", nil, row)
        if okBar and bar and bar.SetMinMaxValues then
            bar:SetPoint("LEFT", classBarLeft, 0); bar:SetSize(classBarW, math.max(7, classRowH - 6))
            bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
            bar:SetMinMaxValues(0, 1); bar:SetValue(0)
            local barBg = bar:CreateTexture(nil, "BACKGROUND"); barBg:SetAllPoints()
            barBg:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.bar = bar
            row.value = NewText(row, 9, 0.95, 0.93, 0.88)
            row.value:SetPoint("RIGHT", -2, 0)
            row.value:SetWidth(classValueW); row.value:SetJustifyH("RIGHT")
        else
            if bar and bar.Hide then bar:Hide() end
            local track = row:CreateTexture(nil, "BACKGROUND"); track:SetPoint("LEFT", classBarLeft, 0)
            track:SetSize(classBarW, 7); track:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.fill = row:CreateTexture(nil, "ARTWORK"); row.fill:SetPoint("LEFT", classBarLeft, 0)
            row.fill:SetHeight(7); row.fill:SetWidth(1)
            row.barW = classBarW
            row.value = NewText(row, 9); row.value:SetPoint("RIGHT", -2, 0)
            row.value:SetWidth(classValueW); row.value:SetJustifyH("RIGHT")
        end
        svr.classRows[i] = row
    end

    -- Уровни: три числа (средний, медиана, доля 60-х) + шесть полос по декадам
    local lvlPanel = Panel(y, colH, colW, pad + colW + colGap)
    local lt = NewText(lvlPanel, 9, 0.62, 0.55, 0.42); lt:SetPoint("TOPLEFT", 8, -7)
    lt:SetText(L("SVR_LEVELS"))
    svr.lvlTitle = lt
    svr.lvlStats = NewText(lvlPanel, 9, 0.85, 0.82, 0.75)
    svr.lvlStats:SetPoint("TOPLEFT", 8, -24); svr.lvlStats:SetWidth(colW - 16)
    svr.lvlStats:SetJustifyH("LEFT")
    local lvlRowW = colW - 16
    local lvlBarLeft = 52
    -- «12 345  12%» — под число нужно 96 px, иначе оно налезало на полосу
    local lvlValueW = 96
    local lvlBarW = math.max(40, lvlRowW - lvlBarLeft - lvlValueW - 6)
    svr.lvlRows = {}
    local lvlTop = -46
    -- Шаг строк уровней делит высоту панели (6 декад): без теплокарты
    -- панели стало выше, и жёсткие 20 px оставляли бы пустое дно.
    local lvlStep = math.max(20, math.min(40, math.floor((colH - 52) / 6)))
    local lvlBarH = math.max(9, math.min(16, lvlStep - 14))
    for i = 1, 6 do
        local row = CreateFrame("Frame", nil, lvlPanel)
        row:SetSize(lvlRowW, lvlStep - 2)
        row:SetPoint("TOPLEFT", 8, lvlTop - (i - 1) * lvlStep)
        row.label = NewText(row, 9, 0.8, 0.76, 0.66); row.label:SetPoint("LEFT")
        row.label:SetWidth(lvlBarLeft - 6); row.label:SetJustifyH("LEFT")
        local okBar, bar = pcall(CreateFrame, "StatusBar", nil, row)
        if okBar and bar and bar.SetMinMaxValues then
            bar:SetPoint("LEFT", lvlBarLeft, 0); bar:SetSize(lvlBarW, lvlBarH)
            bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
            bar:SetMinMaxValues(0, 1); bar:SetValue(0)
            bar:SetStatusBarColor(0.78, 0.62, 0.24, 0.95)
            local barBg = bar:CreateTexture(nil, "BACKGROUND"); barBg:SetAllPoints()
            barBg:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.bar = bar
            row.value = NewText(row, 9, 0.9, 0.86, 0.76)
            row.value:SetPoint("RIGHT", -2, 0)
            row.value:SetWidth(lvlValueW); row.value:SetJustifyH("RIGHT")
        else
            if bar and bar.Hide then bar:Hide() end
            local track = row:CreateTexture(nil, "BACKGROUND"); track:SetPoint("LEFT", lvlBarLeft, 0)
            track:SetSize(lvlBarW, 7); track:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.fill = row:CreateTexture(nil, "ARTWORK"); row.fill:SetPoint("LEFT", lvlBarLeft, 0)
            row.fill:SetHeight(7); row.fill:SetWidth(1)
            row.barW = lvlBarW
            row.value = NewText(row, 9); row.value:SetPoint("RIGHT", -2, 0)
            row.value:SetWidth(lvlValueW); row.value:SetJustifyH("RIGHT")
        end
        svr.lvlRows[i] = row
    end

    -- Зоны: десять строк с полосами (в датапаке их до десяти)
    local zonePanel = Panel(zonesTop, zoneH)
    local zt = NewText(zonePanel, 9, 0.62, 0.55, 0.42); zt:SetPoint("TOPLEFT", 8, -7)
    zt:SetText(L("SVR_ZONES"))
    local zoneRowW = panelW - 16
    local zoneBarLeft = 250
    local zoneValueW = 78
    local zoneBarW = math.max(60, zoneRowW - zoneBarLeft - zoneValueW - 6)
    svr.zoneRows = {}
    local zoneStep = math.max(20, math.min(30, math.floor((zoneH - 34) / zoneRows)))
    local zoneBarH = math.max(7, math.min(16, zoneStep - 12))
    for i = 1, zoneRows do
        local row = CreateFrame("Frame", nil, zonePanel)
        row:SetSize(zoneRowW, zoneStep - 2)
        row:SetPoint("TOPLEFT", 8, -24 - (i - 1) * zoneStep)
        row.label = NewText(row, 9, 0.85, 0.82, 0.75); row.label:SetPoint("LEFT")
        row.label:SetWidth(zoneBarLeft - 8); row.label:SetJustifyH("LEFT")
        local okBar, bar = pcall(CreateFrame, "StatusBar", nil, row)
        if okBar and bar and bar.SetMinMaxValues then
            bar:SetPoint("LEFT", zoneBarLeft, 0); bar:SetSize(zoneBarW, zoneBarH)
            bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
            bar:SetMinMaxValues(0, 1); bar:SetValue(0)
            bar:SetStatusBarColor(0.42, 0.62, 0.42, 0.95)
            local barBg = bar:CreateTexture(nil, "BACKGROUND"); barBg:SetAllPoints()
            barBg:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.bar = bar
            row.value = NewText(row, 9, 0.9, 0.86, 0.76)
            row.value:SetPoint("RIGHT", -2, 0)
            row.value:SetWidth(zoneValueW); row.value:SetJustifyH("RIGHT")
        else
            if bar and bar.Hide then bar:Hide() end
            local track = row:CreateTexture(nil, "BACKGROUND"); track:SetPoint("LEFT", zoneBarLeft, 0)
            track:SetSize(zoneBarW, 7); track:SetColorTexture(0.1, 0.08, 0.05, 1)
            row.fill = row:CreateTexture(nil, "ARTWORK"); row.fill:SetPoint("LEFT", zoneBarLeft, 0)
            row.fill:SetHeight(7); row.fill:SetWidth(1)
            row.barW = zoneBarW
            row.value = NewText(row, 9); row.value:SetPoint("RIGHT", -2, 0)
            row.value:SetWidth(zoneValueW); row.value:SetJustifyH("RIGHT")
        end
        svr.zoneRows[i] = row
    end

    svr.nodata = NewText(parent, 11, 0.9, 0.85, 0.7)
    svr.nodata:SetPoint("CENTER"); svr.nodata:SetWidth(math.max(240, W - 80))
    svr.nodata:SetJustifyH("CENTER")
end

local function FillServerWindow()
    local fmt = BreakUpLargeNumbers or tostring
    local data = NearbySpyData
    local db = GetDB()
    local g = nil
    if type(data) == "table" and type(data.games) == "table" then
        g = data.games[db.game] or data.games.forever
    end
    -- Срез выбирается в шапке: все миры (общий агрегат игры), PvE-миры,
    -- PvP-миры (сумма срезов миров режима) или конкретный мир. Срез своего
    -- мира остаётся выбором по умолчанию, пока игрок ничего не переключил.
    local gameG = g
    g = nil
    local scope, realmNote = nil, nil
    if gameG then
        local choice = NspSvrEffectiveChoice()
        if choice == "pve" or choice == "pvp" then
            g = NspSvrAggregate(gameG, choice)
            scope = L(choice == "pve" and "SVR_SCOPE_PVE" or "SVR_SCOPE_PVP")
            if not g then
                g = gameG
                scope = L("SVR_SCOPE_ALL")
                realmNote = L("SVR_NO_REALM"):format(choice)
            end
        else
            g = gameG
            scope = L("SVR_SCOPE_ALL")
        end
    end
    if svr.scopeDD and svr.scopeDD.Refresh then pcall(svr.scopeDD.Refresh) end
    local titleText = svr.title
    if titleText and titleText.SetText then
        titleText:SetText(L("SVR_TITLE") .. " - " .. (scope or L("SVR_SCOPE_ALL")))
    end
    if not g then
        svr.nodata:SetText(L("SVR_NODATA")); svr.nodata:Show()
        svr.date:SetText(""); svr.stale:SetText(""); svr.total:SetText(""); svr.factions:SetText("")
        if svr.lvlStats then svr.lvlStats:SetText("") end
        for i = 1, #(svr.lvlRows or {}) do
            local row = svr.lvlRows[i]
            if row then
                row.label:SetText(""); row.value:SetText("")
                if row.bar then row.bar:SetValue(0) elseif row.fill then row.fill:SetWidth(1) end
            end
        end
        for i = 1, #(svr.zoneRows or {}) do
            local row = svr.zoneRows[i]
            if row then
                row.label:SetText(""); row.value:SetText("")
                if row.bar then row.bar:SetValue(0) elseif row.fill then row.fill:SetWidth(1) end
            end
        end
        if svr.facH then svr.facH:SetWidth(1) end
        if svr.facA then svr.facA:SetWidth(1) end
        for i = 1, 9 do
            local row = svr.classRows[i]
            row.label:SetText(""); row.value:SetText("")
            if row.bar then row.bar:SetValue(0) elseif row.fill then row.fill:SetWidth(1) end
        end
        return
    end
    svr.nodata:Hide()

    local gen = tonumber(data.generated) or 0
    svr.date:SetText(L("SVR_SNAPSHOT"):format(gen > 0 and date("%d.%m.%Y", gen) or "?"))
    local ageDays = gen > 0 and math.floor((time() - gen) / 86400) or 0
    local staleText = ageDays > 10 and L("SVR_STALE"):format(ageDays) or ""
    if realmNote then
        staleText = staleText ~= "" and (staleText .. " ; " .. realmNote) or realmNote
    end
    svr.stale:SetText(staleText)

    svr.total:SetText(fmt(tonumber(g.total) or 0))
    local f = g.factions or {}
    local nHorde, nAlli = tonumber(f.Horde) or 0, tonumber(f.Alliance) or 0
    local sumFac = nHorde + nAlli
    local function share(n) return sumFac > 0 and math.floor(n / sumFac * 100 + 0.5) or 0 end
    local fparts = {}
    if sumFac > 0 then
        fparts[#fparts + 1] = "|cffff6666" .. L("HORDE") .. " " .. fmt(nHorde)
            .. " (" .. share(nHorde) .. "%)|r"
        fparts[#fparts + 1] = "|cff6699ff" .. L("ALLIANCE") .. " " .. fmt(nAlli)
            .. " (" .. share(nAlli) .. "%)|r"
    end
    svr.factions:SetText(table.concat(fparts, "  -  "))
    -- полоса: орда слева, альянс справа; ширины считаются от её реальной ширины
    if svr.facBar and svr.facH and svr.facA then
        local barW = (svr.facBar.GetWidth and svr.facBar:GetWidth()) or 0
        if barW <= 0 then barW = 600 end
        local hW = sumFac > 0 and math.floor(barW * nHorde / sumFac + 0.5) or 1
        if hW < 1 then hW = 1 end
        svr.facH:SetWidth(hW)
        svr.facA:SetWidth(math.max(1, barW - hW))
    end

    local cls = {}
    for file, n in pairs(g.classes or {}) do
        cls[#cls + 1] = { file = file, n = tonumber(n) or 0 }
    end
    table.sort(cls, function(a, b) return a.n > b.n end)
    local top = cls[1] and cls[1].n or 0
    local totalN = tonumber(g.total) or 0
    for i = 1, 9 do
        local row = svr.classRows[i]
        local c = cls[i]
        if c and top > 0 then
            local r, cg, b = ClassColorRGB(c.file)
            local name = LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[c.file] or c.file
            row.label:SetText(name); row.label:SetTextColor(r, cg, b)
            row.value:SetText(("%s (%d%%)"):format(fmt(c.n), totalN > 0 and math.floor(c.n / totalN * 100 + 0.5) or 0))
            if row.bar then
                row.bar:SetMinMaxValues(0, top); row.bar:SetValue(c.n); row.bar:SetStatusBarColor(r, cg, b)
            else
                row.fill:SetWidth(math.max(1, (row.barW or 240) * c.n / top)); row.fill:SetColorTexture(r, cg, b, 1)
            end
            row:Show()
        else
            row:Hide()
        end
    end

    -- ── Уровни: средний, медиана, доля 60-х и шесть полос по декадам ────────
    local lv = {}
    local lvN, lvSum = 0, 0
    for i = 1, 60 do
        local n = tonumber((g.levels or {})[i]) or 0
        lv[i] = n
        lvN = lvN + n
        lvSum = lvSum + n * i
    end
    local lvAvg, lvMed, lvMax = 0, 0, lv[60] or 0
    if lvN > 0 then
        lvAvg = lvSum / lvN
        local acc = 0
        for i = 1, 60 do
            acc = acc + (lv[i] or 0)
            if acc * 2 >= lvN then lvMed = i break end
        end
    end
    if svr.lvlStats then
        svr.lvlStats:SetText(lvN > 0 and L("SVR_LVL_STATS"):format(
            ("%.1f"):format(lvAvg), tostring(lvMed),
            tostring(math.floor(lvMax / lvN * 100 + 0.5))) or "")
    end
    -- декады: 1-9, 10-19, ... 50-59 и 60 отдельно
    local decade = {}
    local decadeMax = 0
    for i = 1, 6 do decade[i] = 0 end
    for levelNum = 1, 60 do
        local bucket = math.min(6, math.floor((levelNum - 1) / 10) + 1)
        decade[bucket] = decade[bucket] + (lv[levelNum] or 0)
    end
    for i = 1, 6 do if decade[i] > decadeMax then decadeMax = decade[i] end end
    for i = 1, #(svr.lvlRows or {}) do
        local row, count = svr.lvlRows[i], decade[i] or 0
        local lo = (i - 1) * 10 + 1
        local hi = (i == 6) and 60 or (i * 10)
        row.label:SetText(lo .. "-" .. hi)
        row.value:SetText(fmt(count) .. (lvN > 0 and ("  " .. math.floor(count / lvN * 100 + 0.5) .. "%") or ""))
        if row.bar then
            row.bar:SetMinMaxValues(0, math.max(1, decadeMax)); row.bar:SetValue(count)
        elseif row.fill then
            row.fill:SetWidth(math.max(1, (row.barW or 100) * count / math.max(1, decadeMax)))
        end
    end

    -- ── Зоны: десять строк с полосами ───────────────────────────────────────
    local zonesList = {}
    for i, z in ipairs(g.zones or {}) do
        if type(z) == "table" then
            zonesList[#zonesList + 1] = { name = tostring(z[1]), n = tonumber(z[2]) or 0 }
        end
    end
    local zoneMax = 0
    for i = 1, #zonesList do if zonesList[i].n > zoneMax then zoneMax = zonesList[i].n end end
    for i = 1, #(svr.zoneRows or {}) do
        local row, z = svr.zoneRows[i], zonesList[i]
        if z then
            row.label:SetText(z.name)
            row.value:SetText(fmt(z.n))
            if row.bar then
                row.bar:SetMinMaxValues(0, math.max(1, zoneMax)); row.bar:SetValue(z.n)
            elseif row.fill then
                row.fill:SetWidth(math.max(1, (row.barW or 100) * z.n / math.max(1, zoneMax)))
            end
            row:Show()
        else
            row.label:SetText(""); row.value:SetText("")
            if row.bar then row.bar:SetValue(0) elseif row.fill then row.fill:SetWidth(1) end
            row:Hide()
        end
    end
end

-- Обновление «Сервера» живёт отдельно от окна: у содержимого два хозяина —
-- прежнее окно (когда оболочки нет) и страница оболочки. Логика одна и та же:
-- перечитать NearbySpyData и перекрасить виджеты.
function NspServerRefresh()
    local ok, err = pcall(FillServerWindow)
    if not ok then P(L("ERR_WINDOW") .. tostring(err)) end
end

-- ============ hub window + minimap button (18.10.2026) ============
-- One menu window (grid of sections) opened from the minimap button or
-- /nspy menu. The minimap button is a standalone frame (no LibDBIcon
-- dependency): drag along the minimap ring, angle persisted in SV;
-- /nspy minimap hides it. Cell "icons" are letter tiles (first character of
-- the localized label): the client font has no emoji, and guessing Blizzard
-- icon paths on a custom client is fragile.
local hubWin
local hub = {}
local miniBtn
local MinimapButton_Update   -- forward: the settings checkbox toggles the icon (defined below)
local BuildMinimapButton     -- forward: showing the icon builds it if it never existed
local Atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

local function Utf8First(s)
    return (type(s) == "string" and s:match("^.[\128-\191]*")) or "?"
end

local function AddonVersion()
    local v
    if GetAddOnMetadata then
        local ok, r = pcall(GetAddOnMetadata, "NearbySpy", "Version")
        if ok then v = r end
    end
    if not v and C_AddOns and C_AddOns.GetAddOnMetadata then
        local ok, r = pcall(C_AddOns.GetAddOnMetadata, "NearbySpy", "Version")
        if ok then v = r end
    end
    return v or "?"
end

function hub.Refresh()
    if not hubWin then return end
    local db = GetDB()
    hub.status:SetText(L("HUB_STATUS"):format(CountPlayers(),
        db.peerEnabled and L("ON") or L("OFF"), AddonVersion()))
end

-- Размеры сетки хаба: подписи на кириллице шире латиницы, и в прежних
-- 96x78 они не влезали — текст вылезал за ячейку и наезжал на соседнюю.
-- Размеры сетки хаба одной таблицей: в Lua 5.1 на главный чанк приходится
-- не больше 200 локалов, а четыре отдельные константы съедают четыре слота.
-- Высота с запасом на худший случай: при переносе и подписи, и описания на две
-- строки содержимое занимает ~94px (плитка 32 + 2×13 + 2×11 + отступы).
local HUBG = { w = 110, h = 96, col = 122, row = 104 }

local function HubCell(parent, col, row, labelKey, descKey, lr, lg, lb, onClick)
    local cell = CreateFrame("Button", nil, parent)
    cell:SetSize(HUBG.w, HUBG.h)
    cell:SetPoint("TOPLEFT", 14 + col * HUBG.col, -58 - row * HUBG.row)
    local bg = cell:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.11, 0.085, 0.045, 1)
    cell:SetHighlightTexture("Interface\\Buttons\\WHITE8x8", "ADD")
    local hl = cell.GetHighlightTexture and cell:GetHighlightTexture() or nil
    if hl and hl.SetVertexColor then hl:SetVertexColor(0.94, 0.73, 0.04, 0.35) end
    local tile = cell:CreateTexture(nil, "ARTWORK")
    tile:SetSize(32, 32)
    tile:SetPoint("TOP", 0, -10)
    tile:SetColorTexture(0.18, 0.14, 0.07, 1)
    local letter = NewText(cell, 15, lr, lg, lb)
    letter:SetPoint("CENTER", tile, "CENTER")
    letter:SetText(Utf8First(L(labelKey)))
    local label = NewText(cell, 10, 0.9, 0.88, 0.8)
    label:SetPoint("TOP", tile, "BOTTOM", 0, -3)
    -- SetWidth включает перенос: без него длинная подпись просто вылезает
    -- за границы ячейки (клиппинга у FontString нет)
    label:SetWidth(HUBG.w - 10)
    label:SetText(L(labelKey))
    local desc = NewText(cell, 8, 0.55, 0.47, 0.32)
    desc:SetPoint("TOP", label, "BOTTOM", 0, -1)
    desc:SetWidth(HUBG.w - 10)
    desc:SetText(L(descKey))
    -- Окно из главного меню ЗАМЕНЯЕТ меню: раньше hub оставался висеть под
    -- открытым окном, и его приходилось закрывать отдельным кликом (просьба
    -- пользователя 15.11.2026). Прячем после вызова, а не вместо него, и в
    -- pcall: падение обработчика не должно оставить меню на экране.
    -- hubWin — forward-объявление выше по файлу, поэтому виден здесь как upvalue.
    cell:SetScript("OnClick", function()
        local okClick, errClick = pcall(onClick)
        if hubWin then hubWin:Hide() end
        if not okClick then P(tostring(errClick)) end
    end)
    return cell, desc
end

local function BuildHubWindow()
    local okTpl, tplWin = pcall(CreateFrame, "Frame", "NearbySpyHubWindow", UIParent, "BasicFrameTemplateWithInset")
    if okTpl and tplWin and tplWin.TitleText and tplWin.Bg and tplWin.CloseButton then
        hubWin = tplWin
    else
        if tplWin and tplWin.Hide then tplWin:Hide() end
        hubWin = CreateFrame("Frame", "NearbySpyHubWindow", UIParent)
        local bg = hubWin:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.03, 0.025, 0.02, 0.97)
        hubWin.TitleText = NewText(hubWin, 14, 1, 0.82, 0)
        hubWin.TitleText:SetPoint("TOPLEFT", 15, -14)
        local btn = CreateFrame("Button", nil, hubWin)
        btn:SetSize(26, 26)
        btn:SetPoint("TOPRIGHT", -8, -8)
        local x = NewText(btn, 15, 0.85, 0.65, 0.25)
        x:SetPoint("CENTER")
        x:SetText("x")
        hubWin.CloseButton = btn
    end
    hubWin:SetSize(260, 274)
    hubWin:SetPoint("CENTER")
    SolidUnderlay(hubWin)
    hubWin:SetFrameStrata("DIALOG")
    StackWindow(hubWin, 400)
    hubWin:SetMovable(true)
    hubWin:EnableMouse(true)
    hubWin:RegisterForDrag("LeftButton")
    hubWin:SetScript("OnDragStart", hubWin.StartMoving)
    hubWin:SetScript("OnDragStop", hubWin.StopMovingOrSizing)
    hubWin:EnableKeyboard(true)
    hubWin:SetScript("OnKeyDown", function(_, key)
        if key == "ESCAPE" then
            NspKeyboardPropagate(hubWin, false)
            hubWin:Hide()
        else
            NspKeyboardPropagate(hubWin, true)
        end
    end)
    ApplyFont(hubWin.TitleText, 14, "OUTLINE")
    hubWin.TitleText:SetText("NEARBYSPY")
    hubWin.TitleText:SetTextColor(1, 0.82, 0, 1)
    hubWin.CloseButton:SetScript("OnClick", function() hubWin:Hide() end)

    hub.status = NewText(hubWin, 8, 0.62, 0.55, 0.42)
    hub.status:SetPoint("TOPLEFT", 15, -36)
    -- ширина с переносом: русский статус («42 записей — обмен вкл — v1.3.0»)
    -- длиннее английского и вылезал за окно
    hub.status:SetWidth(230)

    HubCell(hubWin, 0, 0, "HUB_PLAYERS", "HUB_PLAYERS_D", 0.55, 0.75, 1.0,
        function()
            -- «Игроки» живут в оболочке с 1.6.15: старая плитка открывала
            -- отдельное окно списка мимо неё (живой дефект 08.12.2026).
            NSPSHELL.Select("players")
            if hubWin and hubWin.Hide then hubWin:Hide() end
        end)
    HubCell(hubWin, 1, 0, "HUB_SERVER", "HUB_SERVER_D", 1.0, 0.82, 0.0,
        function()
            NSPSHELL.Select("server")
            if hubWin and hubWin.Hide then hubWin:Hide() end
        end)
    HubCell(hubWin, 0, 1, "HUB_HELP", "HUB_HELP_D", 1.0, 0.5, 0.5,
        function()
            local ok, err = pcall(ShowHelpWindow)
            if not ok then P(L("ERR_WINDOW") .. tostring(err)) end
        end)
    HubCell(hubWin, 1, 1, "HUB_SETTINGS", "HUB_SETTINGS_D", 0.75, 0.75, 0.78,
        function()
            -- вкладка оболочки + штатная вкладка в меню модификаций клиента
            NSPSHELL.Select("settings")
            if hubWin and hubWin.Hide then hubWin:Hide() end
            local ok, err = pcall(NspOpenOptions)
            if not ok then P(L("ERR_WINDOW") .. tostring(err)) end
        end)
    hub.Refresh()
end

local function ShowHubWindow()
    local ok, err = pcall(function()
        if not hubWin then BuildHubWindow() end
        hub.Refresh()
        hubWin:Show()
    end)
    if not ok then P(L("ERR_WINDOW") .. tostring(err)) end
end

local function ToggleHubWindow()
    if hubWin and hubWin.IsShown and hubWin:IsShown() then
        hubWin:Hide()
    else
        ShowHubWindow()
    end
end

-- ============ оболочка: одно окно с сайдбаром ============
-- Ориентир — окно Mastercraft (там 935×580, сайдбар от 13 до 167, ряды навигации
-- шагом 37.6, выбранный ряд подсвечен). Берём ту же СХЕМУ, но на нативной рамке
-- клиента и без чужих текстур: своя панель сайдбара + свои кнопки.
--
-- Этап 1 (08.12.2026): каркас и вкладка «Игроки» — существующее окно списка
-- переезжает внутрь страницы (SetParent), своя рамка и заголовок у него гасятся.
-- Остальные вкладки пока открывают прежние окна; этапы 2–4 перевезут их так же.
NSPSHELL = { tabs = {}, pages = {}, current = nil, nativePlayers = true,
    -- геометрия: ширина сайдбара и шаг вкладок (поля таблицы, а не local —
    -- главный чанк стоит на пределе 200 локалов)
    W = 168, TAB_H = 38, TAB_GAP = 50, TAB_TOP = 22,
    -- отступ содержимого от полосы заголовка: 24 — это высота полосы (26) без
    -- лишнего зазора. Было 34, и владелец видел «лишние отступы от верха».
    PAD_TOP = 24, PAD_LEFT = 12 }

-- Единое оформление оболочки СВОИМИ текстурами.
--
-- Замечание владельца 08.12.2026: «сайдбар сделал в новом стиле, с края окна
-- оставил в старом» — рамка окна оставалась нативной (NineSlice шаблона), и
-- окно выглядело склейкой двух стилей. Поэтому нативные части снимаются, а
-- рисуется своё: тёмный фон окна, тонкая золотая рамка по краю, полоса
-- заголовка и панель сайдбара в одной палитре.
function NSPSHELL.Skin(win)
    if type(win) ~= "table" then return end
    NSPSHELL.StripChrome(win)
    local bg = win:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.055, 0.05, 0.04, 0.98)
    NSPSHELL.bg = bg
    -- рамка: четыре линии на уровне выше содержимого, но ниже заголовка
    local edge = CreateFrame("Frame", nil, win)
    edge:SetAllPoints()
    edge:SetFrameStrata("DIALOG")
    if edge.SetFrameLevel and win.GetFrameLevel then
        pcall(edge.SetFrameLevel, edge, (win:GetFrameLevel() or 1) + 9)
    end
    local sides = {
        { "TOPLEFT", "TOPRIGHT", "SetHeight", 1 },
        { "BOTTOMLEFT", "BOTTOMRIGHT", "SetHeight", 1 },
        { "TOPLEFT", "BOTTOMLEFT", "SetWidth", 1 },
        { "TOPRIGHT", "BOTTOMRIGHT", "SetWidth", 1 },
    }
    for i = 1, #sides do
        local def = sides[i]
        local t = edge:CreateTexture(nil, "BORDER")
        t:SetPoint(def[1])
        t:SetPoint(def[2])
        t[def[3]](t, def[4])
        t:SetColorTexture(0.42, 0.32, 0.14, 1)
    end
    NSPSHELL.edge = edge
end

NSPSHELL.STYLE = {
    frameExtraW = 24,
    frameExtraH = 60,
    frameLevel = 400,
    bg = { 0.055, 0.05, 0.04, 0.98 },
    edge = { 0.42, 0.32, 0.14, 1 },
    fallbackBg = { 0.03, 0.025, 0.02, 0.97 },
    sidebarBg = { 0.10, 0.078, 0.05, 1 },
    titleBg = { 0.115, 0.09, 0.055, 1 },
    tabIdle = { 0.10, 0.078, 0.05, 1 },
    tabHover = { 0.16, 0.125, 0.07, 1 },
    tabActive = { 0.22, 0.17, 0.07, 1 },
    tabAccent = { 1, 0.82, 0.2, 1 },
    tabLabel = { 0.86, 0.82, 0.72 },
    tabLabelActive = { 1, 0.88, 0.5 },
    closeText = { 0.85, 0.65, 0.25 },
}

NSPSHELL.TAB_DEFS = {
    { key = "players",  label = "SHELL_PLAYERS" },
    { key = "server",   label = "SHELL_SERVER" },
    { key = "favs",     label = "SHELL_FAVS" },
    { key = "settings", label = "SHELL_SETTINGS" },
}

function NSPSHELL.BuildWindow()
    local style = NSPSHELL.STYLE
    local W = NSP_CONST.WIN_W + NSPSHELL.W + style.frameExtraW
    local H = NSP_CONST.WIN_H + style.frameExtraH
    local okTpl, tpl = pcall(CreateFrame, "Frame", "NearbySpyShell", UIParent, "BasicFrameTemplateWithInset")
    local win
    if okTpl and tpl and tpl.TitleText and tpl.CloseButton then
        win = tpl
    else
        if tpl and tpl.Hide then tpl:Hide() end
        win = CreateFrame("Frame", "NearbySpyShell", UIParent)
        local bg = win:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(); bg:SetColorTexture(unpack(style.fallbackBg))
        win.TitleText = NewText(win, 14, 1, 0.82, 0)
        win.TitleText:SetPoint("TOPLEFT", 15, -14)
        win.CloseButton = CreateFrame("Button", nil, win)
        win.CloseButton:SetSize(26, 26); win.CloseButton:SetPoint("TOPRIGHT", -8, -8)
        local x = NewText(win.CloseButton, 15, unpack(style.closeText))
        x:SetPoint("CENTER"); x:SetText("x")
    end
    win:SetSize(W, H)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    StackWindow(win, style.frameLevel)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    ApplyFont(win.TitleText, 14, "OUTLINE")
    win.TitleText:SetText("NearbySpy")
    if win.CloseButton and win.CloseButton.SetScript then
        win.CloseButton:SetScript("OnClick", function() NSPSHELL.Hide() end)
    end
    NSPSHELL.Skin(win)
    NSPSHELL.win = win
    -- Показ оболочки (первый или после закрытия) — повод перерисовать страницу:
    -- её геометрия разрешается только когда окно видно.
    if win.HookScript then
        pcall(win.HookScript, win, "OnShow", function() NSPSHELL.RefreshCurrent(0) end)
    end
    return win
end

function NSPSHELL.BuildSidebar(host, win)
    local style = NSPSHELL.STYLE
    local side = CreateFrame("Frame", nil, host)
    side:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
    side:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 0, 0)
    side:SetWidth(NSPSHELL.W)
    side:SetFrameStrata("DIALOG")
    if side.SetFrameLevel and win.GetFrameLevel then
        pcall(side.SetFrameLevel, side, (win:GetFrameLevel() or 1) + 10)
    end
    local sbg = side:CreateTexture(nil, "BACKGROUND")
    sbg:SetAllPoints()
    sbg:SetColorTexture(unpack(style.sidebarBg))
    -- ⚠️ Разделитель — ОТДЕЛЬНЫЙ фрейм ВЫШЕ вкладок, а не текстура сайдбара.
    -- Вкладки шириной во весь сайдбар (168) — дочерние фреймы сайдбара, поэтому
    -- рисуются поверх его текстур и затирали линию на своей высоте
    -- (живое замечание 08.12.2026: «табы с правой стороны затирают линию»).
    -- Граница — это граница: она обязана быть видна всегда.
    local div = CreateFrame("Frame", nil, side)
    div:SetPoint("TOPRIGHT", side, "TOPRIGHT", 0, 0)
    div:SetPoint("BOTTOMRIGHT", side, "BOTTOMRIGHT", 0, 0)
    div:SetWidth(1)
    div:SetFrameStrata("DIALOG")
    if div.SetFrameLevel and win.GetFrameLevel then
        -- Выше сайдбара (+10) и выше его дочерних вкладок (+11): линия границы
        -- не должна зависеть от того, что нарисовано рядом с ней.
        pcall(div.SetFrameLevel, div, (win:GetFrameLevel() or 1) + 14)
    end
    div.tex = div:CreateTexture(nil, "OVERLAY")
    div.tex:SetAllPoints()
    div.tex:SetColorTexture(unpack(style.edge))
    NSPSHELL.sideDivider = div
    NSPSHELL.side = side
    return side
end

function NSPSHELL.BuildPageRoot(host, win)
    -- Страница висит на САМОМ окне оболочки, а не на Inset шаблона: сначала
    -- точка и размер брались из Inset (он бывает недомеренным), и содержимое
    -- «Игроков» рисовалось ВНЕ рамки (живой дефект 08.12.2026). Размер считаем
    -- от реальных габаритов окна, а константы — только запасной вариант.
    local anchor = win or host
    local page = CreateFrame("Frame", nil, anchor)
    local ww = (anchor.GetWidth and anchor:GetWidth()) or 0
    local wh = (anchor.GetHeight and anchor:GetHeight()) or 0
    local pw = NSP_CONST.WIN_W
    local ph = NSP_CONST.WIN_H
    if ww > NSPSHELL.W + 80 then
        pw = math.floor(ww - NSPSHELL.W - NSPSHELL.PAD_LEFT - 8)
    end
    if wh > NSPSHELL.PAD_TOP + 80 then
        ph = math.floor(wh - NSPSHELL.PAD_TOP - 8)
    end
    page:SetPoint("TOPLEFT", anchor, "TOPLEFT", NSPSHELL.W + NSPSHELL.PAD_LEFT, -NSPSHELL.PAD_TOP)
    page:SetSize(pw, ph)
    page:SetFrameStrata("DIALOG")
    if page.SetFrameLevel and anchor.GetFrameLevel then
        pcall(page.SetFrameLevel, page, (anchor:GetFrameLevel() or 1) + 1)
    end
    NSPSHELL.page = page
    return page
end

function NSPSHELL.BuildTitlebar(host, win)
    local style = NSPSHELL.STYLE
    local bar = CreateFrame("Frame", nil, win)
    bar:SetPoint("TOPLEFT", host, "TOPLEFT", -4, 8)
    bar:SetPoint("TOPRIGHT", host, "TOPRIGHT", 0, 8)
    bar:SetHeight(26)
    bar:SetFrameStrata("DIALOG")
    if bar.SetFrameLevel and win.GetFrameLevel then
        pcall(bar.SetFrameLevel, bar, (win:GetFrameLevel() or 1) + 12)
    end
    local barbg = bar:CreateTexture(nil, "BACKGROUND")
    barbg:SetAllPoints()
    barbg:SetColorTexture(unpack(style.titleBg))
    local barln = bar:CreateTexture(nil, "BORDER")
    barln:SetPoint("BOTTOMLEFT", 0, 0)
    barln:SetPoint("BOTTOMRIGHT", 0, 0)
    barln:SetHeight(1)
    barln:SetColorTexture(unpack(style.edge))
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function() win:StartMoving() end)
    bar:SetScript("OnDragStop", function() win:StopMovingOrSizing() end)
    bar.title = NewText(bar, 14, 1, 0.82, 0)
    ApplyFont(bar.title, 14, "OUTLINE")
    bar.title:SetPoint("LEFT", 10, 0)
    bar.title:SetText("NearbySpy")
    bar.close = CreateFrame("Button", nil, bar)
    bar.close:SetSize(24, 20)
    bar.close:SetPoint("RIGHT", -4, 0)
    local cross = NewText(bar.close, 15, unpack(style.closeText))
    cross:SetPoint("CENTER")
    cross:SetText("x")
    bar.close:SetScript("OnClick", function() NSPSHELL.Hide() end)
    NSPSHELL.bar = bar
    if win.TitleText and win.TitleText.Hide then pcall(win.TitleText.Hide, win.TitleText) end
    if win.CloseButton and win.CloseButton.Hide then pcall(win.CloseButton.Hide, win.CloseButton) end
    return bar
end

function NSPSHELL.BuildTabs(side)
    for i, def in ipairs(NSPSHELL.TAB_DEFS) do
        local b = CreateFrame("Button", nil, side)
        b:SetSize(NSPSHELL.W, NSPSHELL.TAB_H)
        b:SetPoint("TOPLEFT", side, "TOPLEFT", 0, -(NSPSHELL.TAB_TOP + (i - 1) * NSPSHELL.TAB_GAP))
        b.bg = b:CreateTexture(nil, "BACKGROUND")
        b.bg:SetAllPoints()
        b.bar = b:CreateTexture(nil, "ARTWORK")
        b.bar:SetPoint("TOPLEFT", 0, 0)
        b.bar:SetPoint("BOTTOMLEFT", 0, 0)
        b.bar:SetWidth(5)
        -- 15, а не 13: подписи вкладок читались как сноска (замечание владельца
        -- 08.12.2026: «текст в сайдбаре давай покрупнее»). Высота вкладки 38 и
        -- шаг 50 держат 15 pt с запасом, поэтому раскладка не едет.
        b.label = NewText(b, 15, unpack(NSPSHELL.STYLE.tabLabel))
        b.label:SetPoint("LEFT", 16, 0)
        b.label:SetText(L(def.label))
        b.key = def.key
        b:SetScript("OnEnter", function(self)
            if NSPSHELL.current ~= self.key then self.bg:SetColorTexture(unpack(NSPSHELL.STYLE.tabHover)) end
        end)
        b:SetScript("OnLeave", function(self) NSPSHELL.Paint(self) end)
        b:SetScript("OnClick", function(self) NSPSHELL.Select(self.key) end)
        NSPSHELL.tabs[def.key] = b
        NSPSHELL.tabs[i] = b
    end
end

function NSPSHELL.Build()
    if NSPSHELL.win then return NSPSHELL.win end
    -- +60 по высоте: под заголовком шаблона остаётся меньше WIN_H, и страница
    -- высотой WIN_H вылезала за нижнюю рамку оболочки (живая проверка 08.12.2026:
    -- «окно налезает на новое и видны следы старого окна»).
    local win = NSPSHELL.BuildWindow()
    local host = win.Inset or win
    NSPSHELL.BuildSidebar(host, win)
    NSPSHELL.BuildPageRoot(host, win)
    NSPSHELL.BuildTitlebar(host, win)
    NSPSHELL.BuildTabs(NSPSHELL.side)
    win:EnableKeyboard(true)
    win:SetScript("OnKeyDown", function(_, key)
        if key == "ESCAPE" then
            NSPSHELL.Hide()
        else
            pcall(NspKeyboardPropagate, win, true)
        end
    end)
    return win
end

function NSPSHELL.Paint(b)
    if not b then return end
    local on = (NSPSHELL.current == b.key)
    if on then
        b.bg:SetColorTexture(0.22, 0.17, 0.07, 1)
        if b.bar then b.bar:SetColorTexture(1, 0.82, 0.2, 1); b.bar:Show() end
        b.label:SetTextColor(1, 0.88, 0.5)
    else
        b.bg:SetColorTexture(0.10, 0.078, 0.05, 1)
        if b.bar then b.bar:SetColorTexture(0, 0, 0, 0); b.bar:Hide() end
        b.label:SetTextColor(0.86, 0.82, 0.72)
    end
end

-- Снять с окна его «оконность»: рамку, заголовок, крестик и СПЛОШНОЙ ФОН.
--
-- Две ловушки, обе вылезли на живых проверках 08.12.2026:
--
-- 1. Рамка шаблона `BasicFrameTemplateWithInset` — это НЕ одно поле, а таблица
--    `NineSlice` из восьми текстур (углы и кромки), плюс отдельная подложка
--    `Bg`. Проверка `child.NineSlice.Hide` бесполезна: у таблицы нет метода
--    Hide, поэтому рамка старого окна продолжала рисоваться внутри страницы
--    («показываются вшитые окна»). Гасить нужно каждый член таблицы.
-- 2. Вложенный `Inset` (он же хост содержимого) рисует СВОЮ сплошную подложку
--    во весь фрейм. Вместе с `SolidUnderlay` самого окна это и давало
--    «окно в окне». Гасим сплошные фоновые текстуры во весь фрейм — и у самого
--    окна, и у его Inset.
--
-- Мелкие фоновые текстуры (подсветка строк, ячейки, поля ввода) не трогаются:
-- проверка идёт по размеру текстуры, а не по слою.

-- Погасить объект и все таблицы-наборы внутри него (NineSlice и подобное).
function NSPSHELL.HideParts(t, depth)
    if type(t) ~= "table" or depth > 2 then return end
    if t.Hide then pcall(t.Hide, t) end
    for k, v in pairs(t) do
        if type(k) == "string" and type(v) == "table" and v.Hide then
            pcall(v.Hide, v)
        end
    end
end

-- Погасить сплошные подложки, занимающие фрейм целиком.
function NSPSHELL.HideFullBgs(frame)
    if type(frame) ~= "table" or not frame.GetRegions then return end
    local ok, regions = pcall(function() return { frame:GetRegions() } end)
    if not ok or type(regions) ~= "table" then return end
    local cw = (frame.GetWidth and frame:GetWidth()) or 0
    local ch = (frame.GetHeight and frame:GetHeight()) or 0
    if cw <= 0 or ch <= 0 then return end
    for i = 1, #regions do
        local r = regions[i]
        if type(r) == "table" and r.GetWidth and r.GetHeight and r.Hide then
            local rw = r:GetWidth() or 0
            local rh = r:GetHeight() or 0
            local layer = (r.GetDrawLayer and r:GetDrawLayer()) or ""
            if rw >= cw - 2 and rh >= ch - 2
                and (layer == "BACKGROUND" or layer == "BORDER") then
                pcall(r.Hide, r)
            end
        end
    end
end

-- Погасить «оконные» полосы и кромки ПО ГЕОМЕТРИИ, не по именам полей.
--
-- Проверка 08.12.2026 (вторая итерация): рамки остались у всех вкладок, хотя
-- именованные части (TitleText/Bg/NineSlice) уже гасились. Причина — у каждого
-- окна СВОЯ рамка: либо таблица NineSlice шаблона, либо запасная ветка
-- (шапка 42 px + четыре линии 1 px), и она нарисована текстурами, которых нет
-- в списке имён. Поэтому правило такое:
--   * полоса во всю ширину и низкая (<= 60 px) — это шапка/полоса рамки;
--   * полоса во всю высоту и узкая (<= 8 px)  — это боковая кромка;
--   * прямоугольник во весь фрейм            — это сплошная подложка.
-- Мелкие украшения содержимого (подсветка строк, ячейки, разделители в слое
-- ARTWORK) под правило не попадают: они не занимают ни всю ширину, ни всю
-- высоту.
function NSPSHELL.HideChromeRegions(frame)
    if type(frame) ~= "table" or not frame.GetRegions then return end
    local fw = (frame.GetWidth and frame:GetWidth()) or 0
    local fh = (frame.GetHeight and frame:GetHeight()) or 0
    if fw <= 0 or fh <= 0 then return end
    local ok, regions = pcall(function() return { frame:GetRegions() } end)
    if not ok or type(regions) ~= "table" then return end
    for i = 1, #regions do
        local r = regions[i]
        if type(r) == "table" and r.GetWidth and r.GetHeight and r.Hide then
            local rw = r:GetWidth() or 0
            local rh = r:GetHeight() or 0
            local layer = (r.GetDrawLayer and r:GetDrawLayer()) or ""
            local fullW = rw >= fw * 0.9
            local fullH = rh >= fh * 0.9
            local band = (fullW and rh <= 60) or (fullH and rw <= 24) or (fullW and fullH)
            -- Слой BORDER у самого фрейма — это ВСЕГДА его рамка (кромки и углы
            -- NineSlice: 15x759, 10x762, 13x13, 5x5). Живой замер 08.12.2026:
            -- полные подложки гасились, а кромки 10–15 px оставались видимы,
            -- потому что правило требовало «узкое <= 8 px». Содержимое окна
            -- лежит в дочерних фреймах, поэтому собственные BORDER-текстуры
            -- фрейма можно гасить целиком.
            if layer == "BORDER" then
                pcall(r.Hide, r)
            elseif band and (layer == "BACKGROUND" or layer == "OVERLAY"
                or layer == "ARTWORK") then
                pcall(r.Hide, r)
            elseif layer == "OVERLAY" and (r.GetObjectType and r:GetObjectType() == "Texture")
                and rh <= 30 then
                -- тонкие ПОЛОСЫ шапки старого окна (живой замер: OVERLAY 400x12,
                -- 535x12, 355x12). До отступа их закрывала наша полоса заголовка,
                -- после отступа они открылись («линии от титульника»). Гасим
                -- только ТЕКСТУРЫ: подписи — это FontString, их не трогаем.
                pcall(r.Hide, r)
            elseif layer == "OVERLAY" and rw <= 40 and rh <= 40 then
                -- квадратные декорации шапки (живой замер: OVERLAY 33x33,
                -- 32x33 в правом верхнем углу — они и проступали «следами
                -- старых окон» в титульнике оболочки)
                pcall(r.Hide, r)
            end
        end
    end
end

function NSPSHELL.StripChrome(child)
    if type(child) ~= "table" then return end
    -- рамка шаблона: таблица из восьми текстур + встроенное отключение
    if NineSliceUtil and NineSliceUtil.DisableNineSlice then
        pcall(NineSliceUtil.DisableNineSlice, child)
    end
    NSPSHELL.HideParts(child.NineSlice, 0)
    local parts = { "TitleText", "CloseButton", "Bg", "TitleBg", "Border",
                    "InsetBg", "BgTop", "BorderBox", "ScrollBar" }
    for i = 1, #parts do
        local part = child[parts[i]]
        if type(part) == "table" and part.Hide then pcall(part.Hide, part) end
    end
    -- подложки и кромки: у самого окна, у вложенного Inset и у дочерних панелей
    -- во весь размер окна (встречается у окна избранного)
    NSPSHELL.HideFullBgs(child)
    NSPSHELL.HideChromeRegions(child)
    local targets = { child.Inset }
    if child.GetChildren then
        local ok, kids = pcall(function() return { child:GetChildren() } end)
        if ok and type(kids) == "table" then
            local fw = (child.GetWidth and child:GetWidth()) or 0
            local fh = (child.GetHeight and child:GetHeight()) or 0
            for i = 1, #kids do
                local kid = kids[i]
                if type(kid) == "table" and kid.GetWidth and fw > 0 then
                    local kw = kid:GetWidth() or 0
                    local kh = (kid.GetHeight and kid:GetHeight()) or 0
                    if kw >= fw - 2 and kh >= fh - 2 then targets[#targets + 1] = kid end
                end
            end
        end
    end
    for i = 1, #targets do
        local t = targets[i]
        if type(t) == "table" then
            if NineSliceUtil and NineSliceUtil.DisableNineSlice then
                pcall(NineSliceUtil.DisableNineSlice, t)
            end
            NSPSHELL.HideParts(t.NineSlice, 0)
            NSPSHELL.HideFullBgs(t)
            NSPSHELL.HideChromeRegions(t)
        end
    end
end

-- Диагностика: что именно нарисовано у встроенных окон (для разбора «рамок»).
function NSPSHELL.Probe()
    P("shell probe: current=" .. tostring(NSPSHELL.current))
    local win = NSPSHELL.win
    if type(win) == "table" then
        P(string.format("shell probe win=%dx%d page=%s host=%s",
            (win.GetWidth and win:GetWidth()) or 0,
            (win.GetHeight and win:GetHeight()) or 0,
            type(NSPSHELL.page) == "table"
                and string.format("%dx%d", NSPSHELL.page:GetWidth() or 0,
                    NSPSHELL.page:GetHeight() or 0) or "nil",
            (win.Inset and string.format("%dx%d", win.Inset:GetWidth() or 0,
                win.Inset:GetHeight() or 0)) or (win.Inset and "?" or "none")))
        -- Где что реально лежит на экране (дефект «контент вне рамки» 08.12.2026):
        -- без этих чисел спор о раскладке идёт по догадкам.
        local function rect(f)
            if type(f) ~= "table" then return "nil" end
            local ok, s = pcall(function()
                return string.format("L%d T%d R%d B%d", f:GetLeft() or 0,
                    f:GetTop() or 0, f:GetRight() or 0, f:GetBottom() or 0)
            end)
            return ok and s or "?"
        end
        P("shell probe rect win=" .. rect(win) .. " page=" .. rect(NSPSHELL.page)
            .. " side=" .. rect(NSPSHELL.side))
        if type(tactical) == "table" and tactical.total then
            local mp = tactical.total.GetParent and tactical.total:GetParent()
            local proot = NSPSHELL.pages and NSPSHELL.pages.players
                and NSPSHELL.pages.players.root
            P("shell probe rect metric=" .. rect(tactical.total)
                .. " metricParentIsRoot=" .. tostring(proot ~= nil and mp == proot)
                .. " sfParentIsRoot=" .. tostring(proot ~= nil and tactical.sf
                    and tactical.sf.GetParent and tactical.sf:GetParent() == proot))
        end
    end
end

-- Геометрия оболочки ОДНОЙ строкой: её пишем в SV, чтобы разбирать раскладку
-- без скриншота (с Мака скриншот агенту недоступен) и без копирования из чата.
function NSPSHELL.Geom()
    local win = NSPSHELL.win
    local function rect(f)
        if type(f) ~= "table" then return "nil" end
        local ok, s = pcall(function()
            return string.format("L%d T%d R%d B%d",
                math.floor((f:GetLeft() or 0) + 0.5), math.floor((f:GetTop() or 0) + 0.5),
                math.floor((f:GetRight() or 0) + 0.5), math.floor((f:GetBottom() or 0) + 0.5))
        end)
        return ok and s or "?"
    end
    local function size(f)
        if type(f) ~= "table" then return "nil" end
        local ok, s = pcall(function()
            return string.format("%dx%d", math.floor(((f.GetWidth and f:GetWidth()) or 0) + 0.5),
                math.floor(((f.GetHeight and f:GetHeight()) or 0) + 0.5))
        end)
        return ok and s or "?"
    end
    local parts = {
        "ver=" .. tostring(NSPSHELL.GEOM_VER or 1),
        "win=" .. rect(win) .. " " .. size(win),
        "host=" .. rect(win and win.Inset),
        "page=" .. rect(NSPSHELL.page) .. " " .. size(NSPSHELL.page),
        "side=" .. rect(NSPSHELL.side),
    }
    if type(tactical) == "table" then
        parts[#parts + 1] = "metric=" .. rect(tactical.total)
        parts[#parts + 1] = "sf=" .. rect(tactical.sf) .. " " .. size(tactical.sf)
        parts[#parts + 1] = "listHost=" .. rect(tactical.listHost)
        -- Контент «Игроков» строится в собственном контейнере страницы; именно
        -- он должен быть родителем метрик/списка и именно он гасится при уходе
        -- на другой таб (иначе шапка висит поверх всех вкладок).
        local proot = NSPSHELL.pages and NSPSHELL.pages.players
            and NSPSHELL.pages.players.root
        parts[#parts + 1] = "root=" .. rect(proot)
        parts[#parts + 1] = "rootShown=" .. tostring(proot and proot.IsShown and proot:IsShown())
        parts[#parts + 1] = "metricParentRoot=" .. tostring(
            proot ~= nil and tactical.total and tactical.total.GetParent
                and tactical.total:GetParent() == proot)
        parts[#parts + 1] = "sfParentRoot=" .. tostring(
            proot ~= nil and tactical.sf and tactical.sf.GetParent
                and tactical.sf:GetParent() == proot)
        parts[#parts + 1] = "status=" .. rect(tactical.status)
        parts[#parts + 1] = "row1=" .. rect(tactical.rows and tactical.rows[1])
        parts[#parts + 1] = "row1ParentHost=" .. tostring(
            tactical.rows and tactical.rows[1] and tactical.rows[1].GetParent
                and tactical.rows[1]:GetParent() == tactical.listHost)
        -- Видимость строки и число нарисованных записей: по ним проверяется
        -- «список вернулся после переключения вкладки» без скриншота.
        parts[#parts + 1] = "row1Shown=" .. tostring(
            tactical.rows and tactical.rows[1] and tactical.rows[1].IsShown
                and tactical.rows[1]:IsShown())
        -- Сколько строк пула реально видимы: row1Shown отвечает только про первую,
        -- а «список пустой» и «первая строка скрыта» — разные вещи.
        local vis = 0
        for _, rr in pairs(tactical.rows or {}) do
            if rr and rr.IsShown and rr:IsShown() then vis = vis + 1 end
        end
        parts[#parts + 1] = "rowsShown=" .. tostring(vis)
        parts[#parts + 1] = "shownCount=" .. tostring(tactical.shownCount)
    end
    return table.concat(parts, " | ")
end

-- Записать геометрию в SV (ключи в белом списке NspPruneDebug, иначе вычистятся).
function NSPSHELL.SaveGeom()
    if type(GetDB) ~= "function" then return end
    local okDb, db = pcall(GetDB)
    if not okDb or type(db) ~= "table" or type(db.debug) ~= "table" then return end
    local okG, s = pcall(NSPSHELL.Geom)
    if okG and type(s) == "string" then
        db.debug.shellGeom = s
        db.debug.shellGeomAt = (type(time) == "function" and time()) or 0
    end
end

function NSPSHELL.BuildPlayersPage()
    return {
        key = "players",
        frame = nil,
        root = nil,
        build = function(self, parent)
            if type(NspBuildPlayersContent) ~= "function" then
                -- Нет построителя контента (обрезанный харнесс): вкладка пустая.
                self.built = true
                return self.frame
            end
            local page = parent or NSPSHELL.page
            if not page then return nil end
            self.frame = page
            if not self.built then
                -- ⚠️ Контент «Игроков» живёт в СВОЁМ контейнере на странице, а не
                -- прямо в `NSPSHELL.page`: страница — общая для всех вкладок, и
                -- содержимое, построенное на ней напрямую, оставалось висеть над
                -- «Сервером»/«Избранным»/«Настройками» (живой дефект 08.12.2026:
                -- «верхняя шапка отображается на всех табах»). Скрывать контент
                -- по частям (метрики, график, тулбар, список) — та же болезнь,
                -- поэтому контейнер один и он же выключается вместе с вкладкой.
                local root = CreateFrame("Frame", nil, page)
                root:SetAllPoints(page)
                if root.SetFrameLevel and page.GetFrameLevel then
                    pcall(root.SetFrameLevel, root, (page:GetFrameLevel() or 1) + 1)
                end
                self.root = root
                NspBuildPlayersContent(root)
                self.built = true
            end
            if self.show then self:show() end
            if self.refresh then self:refresh() end
            return self.frame
        end,
        show = function(self)
            local page = self.frame or NSPSHELL.page
            self.frame = page
            if page and page.Show then pcall(page.Show, page) end
            if self.root and self.root.Show then pcall(self.root.Show, self.root) end
            -- Вся цепочка списка: ScrollFrame и его канвас могли остаться
            -- скрытыми с прошлого визита, и тогда строки «нарисованы», но не
            -- видны (08.12.2026: окно открывается пустым до клика по табу).
            if type(tactical) == "table" then
                if tactical.sf and tactical.sf.Show then pcall(tactical.sf.Show, tactical.sf) end
                if tactical.listHost and tactical.listHost.Show then
                    pcall(tactical.listHost.Show, tactical.listHost)
                end
            end
        end,
        hide = function(self)
            -- Гасим ТОЛЬКО контейнер: он уносит с собой метрики, график, тулбар и
            -- список. Строки пула трогать нельзя — построчное гашение уже дважды
            -- давало «список пуст» (08.12.2026): строка оставалась скрытой, а
            -- рендер считал её уже показанной.
            if self.root and self.root.Hide then pcall(self.root.Hide, self.root) end
        end,
        refresh = function(self)
            NspPlayersRefresh()
        end,
    }
end

-- ── Страница «Настройки» (этап 4) ────────────────────────────────────────────
-- Строки настроек живут одной таблицей (`NspSetRows`) и раскладываются
-- `NspLayRows(parent, y, store, nameSuffix)`, поэтому странице нужен только свой
-- контейнер: контролы строятся в него, а не в отдельное окно 380x412 посреди
-- страницы. `nameSuffix` обязателен: у дропдаунов есть ИМЕНА, и второй набор с
-- теми же именами клиент отвергает как duplicate name (второй хозяин строк —
-- панель в меню модификаций — по этой же причине получает свой суффикс).
NSP_SET_PAGE = NSP_SET_PAGE or {}

function NSPSHELL.BuildSettingsPage()
    return {
        key = "settings",
        frame = nil,
        root = nil,
        store = NSP_SET_PAGE,
        build = function(self, parent)
            local page = parent or NSPSHELL.page
            if not page then return nil end
            self.frame = page
            if not self.built then
                if type(NspLayRows) ~= "function" then
                    -- Раскладчика строк нет (обрезанный харнесс, старая сборка):
                    -- вкладка остаётся пустой, но ничего не ломает.
                    self.built = true
                    return self.frame
                end
                local pw = (page.GetWidth and page:GetWidth()) or 0
                local ph = (page.GetHeight and page:GetHeight()) or 0
                local root = CreateFrame("Frame", nil, page)
                -- Страница занимает ВСЮ площадь вкладки (08.12.2026: «настройки
                -- тоже расширить на весь экран»): колонка 420 px оставляла
                -- пустую половину.
                root:SetPoint("TOPLEFT", page, "TOPLEFT", 4, -4)
                root:SetSize(math.max(360, pw - 8), math.max(320, ph - 8))
                if root.SetFrameLevel and page.GetFrameLevel then
                    pcall(root.SetFrameLevel, root, (page:GetFrameLevel() or 1) + 1)
                end
                self.root = root
                local title = NewText(root, 13, 0.86, 0.82, 0.72)
                title:SetPoint("TOPLEFT", 16, -6)
                title:SetText(L("HUB_SETTINGS"))
                self.title = title
                -- Две колонки: галочки слева, выпадающие списки справа. Ширина
                -- колонки — половина страницы, поэтому контролы остаются
                -- читаемыми (не разъезжаются по краям на 880 px), а место
                -- используется целиком.
                local rw = (root.GetWidth and root:GetWidth()) or math.max(360, pw - 8)
                local gap = 16
                local colW = math.floor((rw - 32 - gap) / 2)
                local left = CreateFrame("Frame", nil, root)
                left:SetPoint("TOPLEFT", 8, -30)
                left:SetSize(colW, 10)
                local right = CreateFrame("Frame", nil, root)
                right:SetPoint("TOPLEFT", left, "TOPRIGHT", gap, 0)
                right:SetSize(colW, 10)
                self.columns = { left, right }
                self.lastY = NspLayRows(left, -6, self.store, "Page", "check")
                self.lastY2 = NspLayRows(right, -6, self.store, "Page", "select")
                self.built = true
            end
            if self.show then self:show() end
            if self.refresh then self:refresh() end
            return self.frame
        end,
        show = function(self)
            local page = self.frame or NSPSHELL.page
            self.frame = page
            if page and page.Show then pcall(page.Show, page) end
            if self.root and self.root.Show then pcall(self.root.Show, self.root) end
        end,
        hide = function(self)
            if self.root and self.root.Hide then pcall(self.root.Hide, self.root) end
        end,
        refresh = function(self)
            -- Значение могло измениться мимо страницы (`/nspy peer off` в чате),
            -- поэтому показ всегда переставляет галочки из базы.
            if type(NspSyncRowValues) == "function" then pcall(NspSyncRowValues, self.store) end
            if type(NspRelabelRows) == "function" then pcall(NspRelabelRows, self.store) end
        end,
    }
end

-- ── Страница «Сервер» (этап 5) ───────────────────────────────────────────────
-- Данные сервера — сетка активности, классы, зоны, тоталы — строятся той же
-- функцией, что и в прежнем окне, но от РЕАЛЬНОГО размера страницы: окно было
-- 460x620 с панелями 428 px, и внутри оболочки выглядело коробочкой по центру.
-- Обновление одно на оба хозяина (`NspServerRefresh`), окно остаётся только
-- путём отката, когда оболочки нет.
function NSPSHELL.BuildServerPage()
    return {
        key = "server",
        frame = nil,
        root = nil,
        build = function(self, parent)
            local page = parent or NSPSHELL.page
            if not page then return nil end
            self.frame = page
            if not self.built then
                if type(NspBuildServerContent) ~= "function" then
                    -- Нет построителя содержимого (обрезанный харнесс):
                    -- вкладка пустая, ничего не ломает.
                    self.built = true
                    return self.frame
                end
                local pw = (page.GetWidth and page:GetWidth()) or 0
                local ph = (page.GetHeight and page:GetHeight()) or 0
                local root = CreateFrame("Frame", nil, page)
                root:SetPoint("TOPLEFT", page, "TOPLEFT", 4, -4)
                root:SetSize(math.max(360, pw - 8), math.max(420, ph - 8))
                if root.SetFrameLevel and page.GetFrameLevel then
                    pcall(root.SetFrameLevel, root, (page:GetFrameLevel() or 1) + 1)
                end
                self.root = root
                -- размер берём защищённо: в клиенте GetWidth есть всегда, но
                -- тестовые моки фреймов его не обязаны реализовывать
                local rw = (root.GetWidth and root:GetWidth()) or math.max(360, pw - 8)
                local rh = (root.GetHeight and root:GetHeight()) or math.max(420, ph - 8)
                NspBuildServerContent(root, rw, rh, -4, true)
                self.built = true
            end
            if self.show then self:show() end
            if self.refresh then self:refresh() end
            return self.frame
        end,
        show = function(self)
            local page = self.frame or NSPSHELL.page
            self.frame = page
            if page and page.Show then pcall(page.Show, page) end
            if self.root and self.root.Show then pcall(self.root.Show, self.root) end
        end,
        hide = function(self)
            if self.root and self.root.Hide then pcall(self.root.Hide, self.root) end
        end,
        refresh = function(self)
            if type(NspServerRefresh) == "function" then pcall(NspServerRefresh) end
        end,
    }
end

-- Реестр страниц: каждая вкладка — настоящая страница оболочки (этапы 3–6).
-- Мост «встроить старое окно и снять ему рамку» снят на этапе 7 — оболочка
-- больше не знает про старые окна.
function NSPSHELL.InitPages()
    if next(NSPSHELL.pages) then return NSPSHELL.pages end
    NSPSHELL.pages.players = NSPSHELL.BuildPlayersPage()
    NSPSHELL.pages.server = NSPSHELL.BuildServerPage()
    if type(NSP_CARD) == "table" and type(NSP_CARD.BuildFavPage) == "function" then
        NSPSHELL.pages.favs = NSP_CARD.BuildFavPage()
    else
        -- Модуль карточки не загрузился: вкладка пустая, но не падает.
        NSPSHELL.pages.favs = { key = "favs", built = true,
            build = function() end, show = function() end,
            hide = function() end, refresh = function() end }
    end
    NSPSHELL.pages.settings = NSPSHELL.BuildSettingsPage()
    return NSPSHELL.pages
end

function NSPSHELL.HideOtherPages(key)
    for other, page in pairs(NSPSHELL.pages or {}) do
        if other ~= key and type(page) == "table" and type(page.hide) == "function" then
            page:hide()
        end
    end
end

function NSPSHELL.ActivatePage(key)
    NSPSHELL.InitPages()
    local page = NSPSHELL.pages[key]
    if not page then return nil end
    if not page.built then
        page:build(NSPSHELL.page)
    else
        page:show()
        if type(page.refresh) == "function" then page:refresh() end
    end
    NSPSHELL.HideOtherPages(key)
    -- Снимок геометрии в SV: раскладку разбираем по числам с Мака, а не по
    -- скриншоту (его агент снять не может) и не по копированию из чата.
    if type(NSPSHELL.SaveGeom) == "function" then
        pcall(NSPSHELL.SaveGeom)
        if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            C_Timer.After(0.2, function() pcall(NSPSHELL.SaveGeom) end)
        end
    end
    return page
end

-- Перерисовать активную страницу. Нужен потому, что первая сборка вкладки идёт
-- ДО `win:Show()`: у прокручиваемой области в этот момент ещё нулевая высота,
-- и список рисовался в пустую геометрию — окно открывалось пустым, а строки
-- появлялись только после щелчка по табу (живая жалоба 08.12.2026: «список не
-- всегда прогружается, только при нажатии табов»). Перерисовка ставится на
-- следующий кадр, когда размеры уже разрешены.
function NSPSHELL.RefreshCurrent(delay)
    local key = NSPSHELL.current
    local page = type(NSPSHELL.pages) == "table" and key and NSPSHELL.pages[key]
    if type(page) ~= "table" or type(page.refresh) ~= "function" then return false end
    local function run() pcall(page.refresh) end
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(tonumber(delay) or 0, run)
    else
        run()
    end
    return true
end

function NSPSHELL.Select(key)
    local win = NSPSHELL.Build()
    NSPSHELL.current = key
    for _, b in ipairs({ NSPSHELL.tabs[1], NSPSHELL.tabs[2], NSPSHELL.tabs[3], NSPSHELL.tabs[4] }) do
        NSPSHELL.Paint(b)
    end
    NSPSHELL.ActivatePage(key)
    win:Show()
    -- окно показано — теперь геометрия списка настоящая: перерисовываем кадром позже
    NSPSHELL.RefreshCurrent(0)
    return true
end

function NSPSHELL.Hide()
    -- Страницы живут внутри окна: спрятать окно достаточно. Режимы, которые
    -- должны гаснуть вместе с вкладкой (ловля ника), гасит page.hide().
    if NSPSHELL.win then NSPSHELL.win:Hide() end
end

function NSPSHELL.Toggle(key)
    local win = NSPSHELL.Build()
    if win:IsShown() and NSPSHELL.current == key then
        NSPSHELL.Hide()
        return
    end
    NSPSHELL.Select(key or "players")
end

-- ============ settings rows ============
-- Одна таблица строк (`NspSetRows`) раскладывается в ДВА места: страницу
-- «Настройки» оболочки и вкладку в меню модификаций клиента. Своё окно настроек
-- удалено на этапе 7 — его заменила вкладка оболочки.
-- Виджеты второго хозяина — вкладки в меню модификаций. Отдельная таблица, иначе
-- оба места писали бы в одну и перезатирали друг друга: после этого перестают
-- обновляться либо галочки окна, либо панели.
local optRows = {}

local function OptCheck(parent, x, y, labelKey, descKey, getter, setter)
    local okTpl, cb = pcall(CreateFrame, "CheckButton", nil, parent, "InterfaceOptionsCheckButtonTemplate")
    if not (okTpl and cb and cb.SetChecked and cb.GetChecked) then
        if cb and cb.Hide then cb:Hide() end
        cb = CreateFrame("Button", nil, parent)
        cb:SetSize(24, 24)
        local box = cb:CreateTexture(nil, "ARTWORK")
        box:SetAllPoints()
        box:SetColorTexture(0.16, 0.13, 0.07, 1)
        local mark = NewText(cb, 14, 1, 0.82, 0)
        mark:SetPoint("CENTER")
        cb.__mark = mark
        cb.__manual = true
        cb.SetChecked = function(self, v)
            self.__checked = v and true or false
            self.__mark:SetText(self.__checked and "x" or "")
        end
        cb.GetChecked = function(self) return self.__checked end
    end
    -- layout like Blizzard options panels: label on the left, the checkbox
    -- docked to the right edge of the row
    cb:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -16, y)
    cb:SetChecked(getter())
    cb:SetScript("OnClick", function(self)
        -- template CheckButtons auto-toggle before OnClick; manual one doesn't.
        -- == true, not truthy: mock/stub tables can answer a table for any key.
        if self.__manual == true then self:SetChecked(not self:GetChecked()) end
        setter(self:GetChecked() and true or false)
    end)
    local label = NewText(parent, 11, 0.93, 0.91, 0.87)
    label:SetPoint("TOPLEFT", x, y - 4)
    label:SetText(L(labelKey))
    local desc = NewText(parent, 8, 0.55, 0.47, 0.32)
    desc:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -3)
    desc:SetWidth(290)
    desc:SetJustifyH("LEFT")
    desc:SetText(L(descKey))
    return cb, label, desc
end

-- Height of a laid-out FontString, or a conservative fallback when the widget
-- cannot measure itself (the height depends on the CLIENT FONT and on the
-- language — a German or Russian description wraps to more lines than English,
-- which is exactly how the settings rows ended up overlapping each other).
-- Global on purpose: the main chunk is at the Lua 5.1 ceiling of 200 locals.
function OptTextHeight(fs, fallback)
    if fs and fs.GetStringHeight then
        local ok, h = pcall(fs.GetStringHeight, fs)
        if ok and type(h) == "number" and h > 0 then return h end
    end
    return fallback
end

-- Language selector data: Auto (client) first in the UI, then the fixed
-- public order en -> zh -> ru -> de -> fr -> ko.
local SET_LANG_ORDER = { "enUS", "zhCN", "ruRU", "deDE", "frFR", "koKR" }
local SET_LANG_NAME = {
    enUS = "English", zhCN = "中文", ruRU = "Русский",
    deDE = "Deutsch", frFR = "Français", koKR = "한국어",
}
-- forward-declared before the help window: assignment, not `local function`
EffectiveLocale = function()
    local db = GetDB()
    local ov = db and db.locale
    if ov then
        for i = 1, #SET_LANG_ORDER do
            if SET_LANG_ORDER[i] == ov then return ov end
        end
    end
    local cl = GetLocale and GetLocale() or "enUS"
    for i = 1, #SET_LANG_ORDER do
        if SET_LANG_ORDER[i] == cl then return cl end
    end
    return "enUS"
end

local RefreshSettingsText -- forward: the language selector relabels the window live

-- value selector, three tiers:
--   1) modern WowStyle2 DropdownButton + Steppers arrow buttons (the default
--      Settings look: dropdown in the middle, < > arrows cycling the options)
--   2) classic UIDropDownMenu template
--   3) ASCII "< value >" stepper built from raw widgets
-- Each tier pcall-falls through to the next when a template/mixin is gutted.
-- entriesFn() returns { { value=..., text=... }, ... } fresh each call
-- (the Auto row carries the current locale/system values in its text).
local function OptSelect(parent, y, ddName, labelKey, descKey, width, entriesFn, getCurrent, onPick)
    local label = NewText(parent, 11, 0.93, 0.91, 0.87)
    label:SetPoint("TOPLEFT", 16, y)
    label:SetText(L(labelKey))
    local desc = NewText(parent, 8, 0.55, 0.47, 0.32)
    desc:SetPoint("TOPLEFT", 16, y - 46)
    desc:SetWidth(330)
    desc:SetJustifyH("LEFT")
    desc:SetText(L(descKey))
    local function currentText()
        local cur = getCurrent()
        local entries = entriesFn()
        for i = 1, #entries do
            if entries[i].value == cur then return entries[i].text end
        end
        return ""
    end

    local function menuGen(dropdown, rootDescription)
        local entries = entriesFn()
        for i = 1, #entries do
            local e = entries[i]
            rootDescription:CreateRadio(e.text,
                function() return getCurrent() == e.value end,
                function() onPick(e.value) end,
                e.value)
        end
    end

    -- tier 1: modern dropdown + arrow steppers
    local mdd, mdec, minc
    local okModern = pcall(function()
        mdd = CreateFrame("DropdownButton", ddName, parent, "WowStyle2DropdownTemplate")
        if not (mdd.SetupMenu and mdd.CollectSelectionData and mdd.Increment and mdd.Decrement) then
            error("WowStyle2 dropdown mixin missing")
        end
        if mdd.SetWidth then pcall(mdd.SetWidth, mdd, width) end
        mdd:SetPoint("TOPLEFT", 56, y - 14)
        mdec = CreateFrame("Button", nil, parent, "SteppersDecrementButtonTemplate")
        minc = CreateFrame("Button", nil, parent, "SteppersIncrementButtonTemplate")
        if not (mdec and minc) then error("stepper button templates missing") end
        mdec:SetPoint("TOPLEFT", 16, y - 16)
        minc:SetPoint("LEFT", mdd, "RIGHT", 4, 0)
        mdd:SetupMenu(menuGen)
        local function UpdateSteppers()
            local ok, prev, nxt = pcall(function() return mdd:CollectSelectionData() end)
            if ok then
                mdec:SetEnabled(prev ~= nil)
                minc:SetEnabled(nxt ~= nil)
            end
        end
        mdec:SetScript("OnClick", function() mdd:Decrement() end)
        minc:SetScript("OnClick", function() mdd:Increment() end)
        if DropdownButtonMixin and DropdownButtonMixin.Event and mdd.RegisterCallback then
            pcall(function()
                mdd:RegisterCallback(DropdownButtonMixin.Event.OnUpdate, UpdateSteppers)
            end)
        end
        UpdateSteppers()
    end)
    if okModern and mdd then
        return {
            Refresh = function() pcall(mdd.SetupMenu, mdd, menuGen) end,
            label = label, desc = desc, dd = mdd,
        }
    end
    if mdd and mdd.Hide then mdd:Hide() end
    if mdec and mdec.Hide then mdec:Hide() end
    if minc and minc.Hide then minc:Hide() end

    -- tier 2: classic UIDropDownMenu
    local dd
    local okDD = pcall(function()
        dd = CreateFrame("Frame", ddName, parent, "UIDropDownMenuTemplate")
        dd:SetPoint("TOPLEFT", -12, y - 14)
        UIDropDownMenu_SetWidth(dd, width)
        UIDropDownMenu_Initialize(dd, function()
            local entries = entriesFn()
            local cur = getCurrent()
            for i = 1, #entries do
                local info = UIDropDownMenu_CreateInfo()
                info.text = entries[i].text
                info.value = entries[i].value
                info.checked = (entries[i].value == cur)
                info.func = function(btn)
                    onPick(btn.value)
                    UIDropDownMenu_SetText(dd, currentText())
                end
                UIDropDownMenu_AddButton(info)
            end
        end)
        UIDropDownMenu_SetText(dd, currentText())
    end)
    if okDD and dd then
        return {
            Refresh = function() UIDropDownMenu_SetText(dd, currentText()) end,
            label = label, desc = desc, dd = dd,
        }
    end
    if dd and dd.Hide then dd:Hide() end

    -- tier 3: "< value >" stepper (all templates gutted)
    local function mkBtn(txt, xOff)
        local b = CreateFrame("Button", nil, parent)
        b:SetSize(22, 18)
        b:SetPoint("TOPLEFT", xOff, y - 16)
        local bg = b:CreateTexture(nil, "ARTWORK")
        bg:SetAllPoints()
        bg:SetColorTexture(0.16, 0.13, 0.07, 1)
        local t = NewText(b, 11, 1, 0.82, 0)
        t:SetPoint("CENTER")
        t:SetText(txt)
        local hl = b:GetHighlightTexture()
        if hl and hl.SetColorTexture then hl:SetColorTexture(1, 0.82, 0, 0.15) end
        return b
    end
    local prev = mkBtn("<", 16)
    local nxt = mkBtn(">", 246)
    local val = NewText(parent, 10, 1, 0.82, 0)
    val:SetPoint("TOPLEFT", 44, y - 20)
    val:SetWidth(196)
    val:SetJustifyH("CENTER")
    local function Refresh() val:SetText(currentText()) end
    local function step(dir)
        local entries = entriesFn()
        local cur = getCurrent()
        local idx = 1
        for i = 1, #entries do
            if entries[i].value == cur then idx = i end
        end
        idx = idx + dir
        if idx > #entries then idx = 1 elseif idx < 1 then idx = #entries end
        onPick(entries[idx].value)
        Refresh()
    end
    prev:SetScript("OnClick", function() step(-1) end)
    nxt:SetScript("OnClick", function() step(1) end)
    Refresh()
    return { Refresh = Refresh, label = label, desc = desc, prev = prev, nxt = nxt }
end

-- Auto (client) first, then the fixed public order en -> zh -> ru -> de -> fr -> ko.
local function LangEntries()
    local t = { { value = "AUTO", text = L("SET_AUTO"):format(SET_LANG_NAME[EffectiveLocale()]) } }
    for i = 1, #SET_LANG_ORDER do
        local code = SET_LANG_ORDER[i]
        t[#t + 1] = { value = code, text = SET_LANG_NAME[code] }
    end
    return t
end

-- ── Строки настроек: ОДНА таблица, ДВА места показа ─────────────────────────
-- Опции показываются в собственном окне аддона (/nspy settings, плитка hub) и
-- во вкладке меню модификаций клиента. Список живёт в ОДНОЙ функции, иначе
-- «добавил галочку в окно, забыл в панель» расходится молча: в меню клиента
-- не хватает настройки, которую видно в окне аддона.
--
-- Global, не local: главный чанк стоит на 195 из 200 локалов Lua 5.1.
--   kind = "check"  → OptCheck(parent, x, y, label, desc, getter, setter)
--   kind = "select" → OptSelect с entries (функция списка) и width
function NspSetRows()
    return {
        { kind = "check", key = "peer", label = "SET_PEER", desc = "SET_PEER_D",
          getter = function() return GetDB().peerEnabled and true or false end,
          setter = function(v)
              local db = GetDB()
              db.peerEnabled = v
              if v then
                  local ok, err = pcall(JoinPeerChannel)
                  if not ok then DbgErr("peerJoin", err) end
              else
                  peerQueue, peerQueued = {}, {}
                  if LeaveChannelByName then pcall(LeaveChannelByName, PeerChannelName()) end
              end
              hub.Refresh()
          end },

        { kind = "check", key = "allRealms", label = "SET_PEER_ALL", desc = "SET_PEER_ALL_D",
          getter = function() return GetDB().peerAllRealms and true or false end,
          setter = function(v)
              local db = GetDB()
              db.peerAllRealms = v
              -- Both directions change what the list shows, so repaint it right
              -- away: with the flag off stored foreign rows disappear, with it on
              -- they come back (nothing is deleted either way).
              -- `parent` here is whichever window hosts the row, so it tells us
              -- nothing about the PLAYER window — ask that window directly.
              local shown = NspPlayersShown
              if type(shown) == "function" and shown() then NspPlayersRefresh() end
              if hub and hub.Refresh then pcall(hub.Refresh) end
          end },

        { kind = "check", key = "minimap", label = "SET_MINIMAP", desc = "SET_MINIMAP_D",
          getter = function() return not GetDB().minimapHide end,
          setter = function(v)
              local db = GetDB()
              -- stored inverted: minimapHide keeps old saved variables working
              db.minimapHide = not v
              -- the icon is created lazily; if the user shows it before it was
              -- ever built, build it first — then the update places it (hiding
              -- then showing must leave a button on screen, not nothing)
              if v and not miniBtn and BuildMinimapButton then pcall(BuildMinimapButton) end
              if MinimapButton_Update then MinimapButton_Update() end
          end },

        { kind = "select", key = "lang", ddName = "NearbySpyLangDD", width = 190,
          label = "SET_LANG", desc = "SET_LANG_D", entries = LangEntries,
          getter = function() return GetDB().locale or "AUTO" end,
          setter = function(v)
              local db = GetDB()
              db.locale = (v ~= "AUTO") and v or nil
              RefreshSettingsText()
              P(L("SET_RELOAD"))
          end },

    }
end

-- Раскладка строк в любом родителе. Возвращает Y, на котором кончилось
-- содержимое (по нему хозяин считает высоту). Шаг считается по ИЗМЕРЕННОЙ высоте
-- текста: описание переносится на две-четыре строки в зависимости от шрифта
-- клиента и языка, и жёсткие 52 px накладывали длинные строки друг на друга.
-- nameSuffix нужен потому, что у дропдаунов есть ИМЕНА: два фрейма с одним
-- именем в WoW — ошибка «duplicate name», поэтому панель клиента получает свои.
-- only = "check" | "select" — разложить только строки этого вида: так страница
-- настроек раскладывает галочки в левую колонку, а выпадающие списки в правую.
function NspLayRows(parent, startY, store, nameSuffix, only)
    local rows = NspSetRows()
    local y = startY or -16
    local suffix = nameSuffix or ""
    for i = 1, #rows do
        local row = rows[i]
        if not only or row.kind == only then
        if row.kind == "select" then
            local sel = OptSelect(parent, y, row.ddName .. suffix, row.label, row.desc,
                row.width, row.entries, row.getter, row.setter)
            store[row.key] = sel
            y = y - (46 + OptTextHeight(sel and sel.desc, 22)) - 18
        else
            local cb, label, desc = OptCheck(parent, 16, y, row.label, row.desc,
                row.getter, row.setter)
            store[row.key] = cb
            store[row.key .. "Label"] = label
            store[row.key .. "Desc"] = desc
            y = y - (4 + OptTextHeight(label, 14) + 3 + OptTextHeight(desc, 22)) - 16
        end
        end
    end
    return y
end

-- Live relabel after a language switch: only the settings surfaces rebuild their
-- text; windows built earlier keep their labels until /reload (hint is shown).
-- Text is relabelled in BOTH hosts — the custom window and the client's AddOns
-- panel — from the same row list, so a new row cannot be relabelled in one
-- place and forgotten in the other.
function NspRelabelRows(store)
    if type(store) ~= "table" then return end
    local rows = NspSetRows()
    for i = 1, #rows do
        local row = rows[i]
        if row.kind == "select" then
            local sel = store[row.key]
            if sel then
                if sel.label then sel.label:SetText(L(row.label)) end
                if sel.desc then sel.desc:SetText(L(row.desc)) end
                if sel.Refresh then sel.Refresh() end
            end
        else
            local lab, desc = store[row.key .. "Label"], store[row.key .. "Desc"]
            if lab then lab:SetText(L(row.label)) end
            if desc then desc:SetText(L(row.desc)) end
        end
    end
end

RefreshSettingsText = function()
    NspRelabelRows(optRows)
    -- Третий хозяин строк — страница «Настройки» в оболочке (этап 4). Без него
    -- смена языка обновляла бы окно и панель клиента, а страницу нет.
    if type(NSP_SET_PAGE) == "table" then
        local page = type(NSPSHELL) == "table" and NSPSHELL.pages
            and NSPSHELL.pages.settings
        if page and page.title then page.title:SetText(L("HUB_SETTINGS")) end
        NspRelabelRows(NSP_SET_PAGE)
    end
end

-- Проставить виджетам сохранённые значения. Нужно ОБОИМ хозяевам: настройку
-- можно поменять мимо панели (`/nspy peer off` в чате), и тогда галочка в меню
-- модификаций показывала бы неправду до /reload.
function NspSyncRowValues(store)
    if type(store) ~= "table" then return end
    local rows = NspSetRows()
    for i = 1, #rows do
        local row = rows[i]
        local w = store[row.key]
        if row.kind == "select" then
            if w and w.Refresh then w:Refresh() end
        elseif w and w.SetChecked then
            w:SetChecked(row.getter() and true or false)
        end
    end
end

-- ── Вкладка в меню модификаций клиента (Settings → AddOns → NearbySpy) ─────
-- Как у остальных аддонов. Порядок ветвей взят из ЖИВОГО клиента (исходник
-- ForeverDungeonJournal/Systems/OptionsPanel.lua): сначала современная
-- Settings-API, при её отсутствии — старая InterfaceOptions. Оба API в этом
-- клиенте есть (замер по Interface/AddOns: Settings.Register* используют
-- Auctionator, Mastercraft, TalkingHeadRu, CatQuest; InterfaceOptions_AddCategory
-- — ForeverDungeonJournal, Details, BetterBlizzFrames).
-- Отдельный фрейм, а не переиспользование окна: у окна свой заголовок, рамка и
-- перетаскивание, а панель клиента сама рисует холст и скролл.
-- Глобалы (NspOptPanel/NspOptCategory), а не локалы: главный чанк стоит на 199
-- из 200 локалов Lua 5.1, и два «удобных» локала стоят дороже, чем одна буква
-- в имени.
local function BuildOptionsPanel()
    if NspOptPanel then return NspOptPanel end
    local p = CreateFrame("Frame", "NearbySpyOptionsPanel")
    -- Панель создаётся СКРЫТОЙ. Так делают оба аддона-образца этого клиента
    -- (Mastercraft: p:Hide(); TalkingHeadRu: panel:Hide()) — холст настроек
    -- показывает сама система при открытии вкладки. Без этого фрейм висит
    -- поверх игры сразу после входа.
    if p.Hide then p:Hide() end
    -- Старая API берёт заголовок вкладки из panel.name (у нового API он в
    -- аргументе), поэтому имя задаётся всегда.
    p.name = "NearbySpy"
    local lastY = NspLayRows(p, -16, optRows, "Opt")
    local h = -lastY + 16
    if h < 120 then h = 120 end
    if p.SetSize then p:SetSize(560, h) end
    p:SetScript("OnShow", function() pcall(NspSyncRowValues, optRows) end)
    NspOptPanel = p
    return p
end

-- true, если вкладка зарегистрирована (или уже была). false — регистрация не
-- удалась, и тогда команда открывает собственное окно аддона: молча ничего не
-- делать нельзя, иначе «настройки не открываются» без причины.
function NspRegisterOptions()
    if NspOptCategory then return true end
    local okBuild, p = pcall(BuildOptionsPanel)
    if not okBuild or not p then return false end
    if type(Settings) == "table" and Settings.RegisterCanvasLayoutCategory
        and Settings.RegisterAddOnCategory then
        local okReg, cat = pcall(function()
            local c = Settings.RegisterCanvasLayoutCategory(p, "NearbySpy")
            -- ID нужен Settings.OpenToCategory: по нему открывается вкладка
            if type(c) == "table" then c.ID = "NearbySpy" end
            Settings.RegisterAddOnCategory(c)
            return c
        end)
        if okReg and cat then
            NspOptCategory = cat
            return true
        end
    end
    if InterfaceOptions_AddCategory then
        local okReg = pcall(InterfaceOptions_AddCategory, p)
        if okReg then
            NspOptCategory = p
            return true
        end
    end
    return false
end

-- NspOpenOptions() — одна точка входа для `/nspy settings` и плитки в hub:
-- сначала вкладка клиента, иначе собственное окно.
function NspOpenOptions()
    if not NspOptCategory then pcall(NspRegisterOptions) end
    if NspOptCategory then
        if type(Settings) == "table" and Settings.OpenToCategory then
            -- Открывать надо по ИДЕНТИФИКАТОРУ категории, который отдаёт
            -- category:GetID() (так делает TalkingHeadRu в этом клиенте).
            -- Строковое имя система молча не находит: pcall не падает, окно не
            -- открывается — и команда «сработала», ничего не показав.
            local id
            if type(NspOptCategory.GetID) == "function" then
                local okId, v = pcall(NspOptCategory.GetID, NspOptCategory)
                if okId then id = v end
            end
            if id == nil then id = NspOptCategory.ID end
            if id ~= nil then
                local okOpen = pcall(Settings.OpenToCategory, id)
                if okOpen then return true end
            end
        end
        if InterfaceOptionsFrame_OpenToCategory then
            -- старый API: первый вызов открывает окно, второй выбирает вкладку —
            -- с одним вызовом игрок попадает на список категорий
            pcall(InterfaceOptionsFrame_OpenToCategory, NspOptCategory)
            pcall(InterfaceOptionsFrame_OpenToCategory, NspOptCategory)
            return true
        end
    end
    -- Своего окна больше нет: если в клиенте нет ни Settings, ни старого
    -- InterfaceOptions — открывать нечего (вкладка оболочки доступна всегда).
    return false
end

function MinimapButton_Update()
    if not miniBtn or not Minimap then return end
    local db = GetDB()
    if db.minimapHide then
        miniBtn:Hide()
        return
    end
    local okW, w = pcall(function() return Minimap:GetWidth() end)
    local r = ((okW and tonumber(w)) or 140) / 2 + 6
    local angle = math.rad(db.minimapAngle or -30)
    miniBtn:ClearAllPoints()
    miniBtn:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
    miniBtn:Show()
end

function BuildMinimapButton()
    if miniBtn or not Minimap then return end
    -- 31x31 как в Mastercraft/LibDBIcon: при этом размере центр кнопки
    -- (15.5) точно совпадает с центром нарисованного кольца (15.5)
    local BTN_SIZE = 31
    -- Иконка крупная и КРУГЛАЯ: исходник — непрозрачный квадрат 64x64, поэтому
    -- при увеличении его углы вылезали бы за обод, а собственные светлые края
    -- картинки читались как «рамка по бокам». Круглая маска
    -- TempPortraitAlphaMask (подтверждена в исходниках билда: её используют ~80
    -- мест FrameXML, есть и Texture:SetMask, и MaskTexture) срезает углы, а
    -- края картинки уходят под золотой обод.
    local ICON_SIZE = 27      -- с маской: чуть отступает от обода кольца
    local ICON_SIZE_SAFE = 24 -- без маски: крупный квадрат вылез бы из кольца
    miniBtn = CreateFrame("Button", "NearbySpyMinimapButton", Minimap)
    miniBtn:SetSize(BTN_SIZE, BTN_SIZE)
    miniBtn:SetFrameStrata("MEDIUM")
    -- уровень как у Mastercraft: иначе кнопка прячется под соседними элементами
    -- миникарты (лупа, календарь рисуются выше)
    miniBtn:SetFrameLevel(8)
    miniBtn:SetMovable(true)
    miniBtn:RegisterForDrag("LeftButton")
    miniBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    -- штатная подсветка кнопок миникарты (как в Mastercraft): WHITE8x8 с
    -- вершинным цветом выглядела как прямоугольная заливка
    pcall(function()
        miniBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    end)

    -- Схема кнопки взята из Mastercraft (Interface/AddOns/Mastercraft/Core.lua)
    -- — эта кнопка у пользователя выглядит правильно, и она же повторяет
    -- LibDBIcon, на котором висят кнопки тысяч аддонов:
    --     кнопка 31x31, frameLevel 8
    --     подложка 24x24 по CENTER  (UI-Minimap-Background)
    --     иконка   18x18 по CENTER
    --     кольцо   50-53 по TOPLEFT БЕЗ офсета (MiniMap-TrackingBorder)
    --
    -- Почему это работает, хотя кольцо прижато к углу: видимое кольцо в
    -- текстуре НЕ центрировано. Blizzard сама ставит эту текстуру с офсетом
    -- CENTER (11,-12), то есть у текстуры 53x53 центр нарисованного кольца
    -- лежит в (53/2-11, 53/2-12) = (15.5, 14.5) от угла. У кнопки 31x31 центр
    -- как раз (15.5, 15.5) — совпадает. Мой прежний расчёт принимал офсет за
    -- 10px, из-за чего кольцо уезжало на 6px: это и было «смещена от иконки».
    -- Иконка строится ПЕРВОЙ: её итоговый размер зависит от того, есть ли в
    -- клиенте круглая маска, и подложка должна получить размер уже после этого
    -- (иначе фон торчит из-под маленькой иконки). Порядок создания не влияет на
    -- порядок отрисовки — он задаётся слоями BACKGROUND/ARTWORK/OVERLAY.
    local icon = miniBtn:CreateTexture(nil, "ARTWORK")
    -- Маска ставится ДО текстуры: в клиенте отмечено, что маска перезаписывает
    -- tex coords, поэтому порядок «маска → текстура», как в самом Blizzard.
    local masked = pcall(function()
        icon:SetMask("Interface\\CharacterFrame\\TempPortraitAlphaMask")
    end)
    local iconSize = ICON_SIZE
    if not masked then
        -- маски нет (чужой клиент): крупный квадрат вылез бы за обод, поэтому
        -- возвращаемся к размеру, который целиком помещается в отверстие
        iconSize = ICON_SIZE_SAFE
    end
    icon:SetSize(iconSize, iconSize)
    -- 1px вправо: обод нарисован неравномерно по толщине, и математический
    -- центр читается как «иконка чуть левее». Подложка остаётся по центру.
    icon:SetPoint("CENTER", 1, 0)
    icon:SetTexture("Interface\\AddOns\\NearbySpy\\NearbySpyIcon")
    -- Подложка — тоже КРУГ и того же размера, что иконка. Квадратную подложку
    -- оставлять нельзя: её углы торчали бы из-под круглой иконки тёмными
    -- клиньями за ободом (ровно тот «квадрат», с которого всё началось).
    -- Без маски в клиенте подложку делаем на 1px меньше — тогда она целиком
    -- прячется за квадратной же иконкой.
    local disc = miniBtn:CreateTexture(nil, "BACKGROUND")
    local bgSize = masked and iconSize or (iconSize - 1)
    disc:SetSize(bgSize, bgSize)
    disc:SetPoint("CENTER")
    if masked then
        pcall(function()
            disc:SetMask("Interface\\CharacterFrame\\TempPortraitAlphaMask")
        end)
    end
    -- именно == false: часть версий API возвращает nil при успехе, и проверка
    -- на ложность вернула бы квадрат поверх круга
    if disc:SetTexture("Interface\\Minimap\\UI-Minimap-Background") == false then
        -- текстуры нет (чужой клиент/пережатые ресурсы) — остаётся плоский фон:
        -- кнопка некрасивая, зато видимая и кликабельная
        disc:SetColorTexture(0.06, 0.05, 0.03, 0.9)
    end

    -- Полупрозрачность: иконка читается как «под стеклом» кольца, и её
    -- квадратные углы меньше спорят с круглой формой кнопки.
    icon:SetAlpha(0.85)

    -- Кольцо по TOPLEFT без офсета — так же, как в Mastercraft и LibDBIcon.
    -- Кладём в OVERLAY, чтобы перекрывало края иконки.
    local ring = miniBtn:CreateTexture(nil, "OVERLAY")
    ring:SetSize(53, 53)
    ring:SetPoint("TOPLEFT")
    ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    local function onDragUpdate()
        local okC, mx, my = pcall(Minimap.GetCenter, Minimap)
        if not okC or not mx then return end
        local px, py = GetCursorPosition()
        local okS, scale = pcall(Minimap.GetEffectiveScale, Minimap)
        scale = (okS and tonumber(scale)) or 1
        px, py = px / scale, py / scale
        GetDB().minimapAngle = math.deg(Atan2(py - my, px - mx))
        MinimapButton_Update()
    end
    miniBtn:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", onDragUpdate) end)
    miniBtn:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
        self.dragged = true
    end)
    miniBtn:SetScript("OnClick", function(self, button)
        if self.dragged then
            self.dragged = false
            return
        end
        -- Новое окно с сайдбаром (08.12.2026): ЛКМ — вкладка «Игроки»,
        -- ПКМ — «Настройки». Старое поведение (отдельное окно списка / хаб)
        -- больше не нужно: всё живёт в одной оболочке.
        if type(NSPSHELL) == "table" then
            if button == "RightButton" then
                NSPSHELL.Toggle("settings")
            else
                NSPSHELL.Toggle("players")
            end
            return
        end
        if button == "RightButton" then
            NSPSHELL.Toggle("players")
        else
            ToggleHubWindow()
        end
    end)
    miniBtn:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("NearbySpy", 1, 0.82, 0)
        GameTooltip:AddLine(L("MINIMAP_TIP_L"), 0.8, 0.78, 0.7)
        GameTooltip:AddLine(L("MINIMAP_TIP_R"), 0.8, 0.78, 0.7)
        GameTooltip:Show()
    end)
    miniBtn:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    MinimapButton_Update()
end

SLASH_NEARBYSPY1 = "/nearbyspy"
SLASH_NEARBYSPY2 = "/nspy"
-- NspParseAsk(rest) — разбор аргументов запроса базы у пиров (26.11.2026).
--
-- rest — хвост после слова ask: для `/nspy ask 60` это «60».
-- Возвращает target (кому), window (минуты), mode ("status" / "list" / nil).
--
-- Вынесено из диспетчера, потому что разбор нужно ПРОВЕРЯТЬ ТЕСТОМ, а не
-- глазами по сорока строкам ветки: команда `/nspy ask ...` долго не
-- существовала вовсе (живой случай 26.11.2026: «/nspy ask 60 не работает»,
-- ввод уходил в else и открывал окно помощи), и заметить это можно было
-- только запуском.
-- global: в главном чанке 195 локалов из 200.
function NspParseAsk(rest)
    if type(rest) ~= "string" then return nil, nil, nil end
    rest = rest:gsub("^%s+", ""):gsub("%s+$", "")
    if rest == "" then return nil, nil, nil end
    if rest == "status" or rest == "list" then return nil, nil, rest end
    -- «имя [минуты]»: имя двусловное у всех (замер по живому SV: 240
    -- отправителей, ни одного однословного), поэтому последний токен считаем
    -- минутами ТОЛЬКО если это чистое число.
    local name, num = rest:match("^(.-)%s+(%d+)$")
    if name and name ~= "" then
        -- Копипаст из чата/`list` тащит лишние пробелы: «Wolff  Magy» после
        -- схлопывания совпадёт с именем персонажа.
        return (name:gsub("%s+", " ")), num, nil
    end
    if rest:match("^%d+$") then return nil, rest, nil end
    return (rest:gsub("%s+", " ")), nil, nil
end

-- NspDumpSelfGear() — снять экипировку СВОЕГО персонажа в SavedVariables.
--
-- Зачем: аддон умеет снимать чужую экипировку (пассивный инспект), но сою
-- никто не записывал — своего персонажа нельзя проинспектировать штатно.
-- А для офлайн-сборки 3D-модели (scripts/wow3d) нужны именно эти данные:
-- раса, пол и 19 слотов. Записываем в db.meGear, /reload сохраняет файл.
--
-- global: в главном чанке нет свободных локалов под таблицу слотов, поэтому
-- обходимся числовым диапазоном 1..19 (порядок слотов INVSLOT).
function NspDumpSelfGear()
    local db = GetDB()
    if type(db) ~= "table" then return nil, "нет db" end

    local name, realm = UnitName("player")
    if not name then return nil, "нет имени игрока" end
    local _, classFile = UnitClass("player")
    local raceName, raceFile = UnitRace("player")
    local level = UnitLevel("player") or 0
    -- UnitSex: 1 неизвестно, 2 мужской, 3 женский. В WoW 3.3.5 функции нет.
    local sex
    if UnitSex then
        local okS, sVal = pcall(UnitSex, "player")
        if okS then sex = sVal end
    end

    local items, names = {}, {}
    for slot = 1, 19 do
        local link = GetInventoryItemLink and GetInventoryItemLink("player", slot) or nil
        local id
        if link then id = tonumber(link:match("item:(%d+)")) end
        if not id and GetInventoryItemID then
            local okI, iVal = pcall(GetInventoryItemID, "player", slot)
            if okI then id = iVal end
        end
        if id then
            items[slot] = id
            local nm = link and link:match("%[(.-)%]")
            if nm then names[slot] = nm end
        end
    end

    -- guid — точное сопоставление своего персонажа с его записью при выгрузке.
    -- Приёмник ищет игрока по тройке name+realm, а клиент отдаёт своё имя
    -- коротко («Wolfy» / мир «Moon»), тогда как запись того же персонажа в SV
    -- названа развёрнуто («Wolfy Moon» / «CAMWOW EU5 Realm 1 PvE»). Без guid
    -- парсеру приходится угадывать, и снимок молча пропускается.
    db.meGear = {
        name = name,
        guid = UnitGUID and UnitGUID("player") or "",
        realm = realm or "",
        race = raceName or "",
        raceFile = raceFile or "",
        class = classFile or "",
        level = level,
        sex = sex,
        at = time and time() or 0,
        items = items,
        names = names,
    }
    return db.meGear
end

SlashCmdList["NEARBYSPY"] = function(msg)
    -- Оригинальный текст до приведения к нижнему регистру: имена миров
    -- регистрозависимы ("CAMWOW EU5 Realm 1 PvE"), и /nspy realm <имя>
    -- обязан получить их как есть, иначе запишется несуществующий мир.
    local rawMsg = (msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
    msg = string.lower(rawMsg)
    local db = GetDB()
    if msg == "" or msg == "show" then
        -- Одно окно с сайдбаром (этап 1, 08.12.2026): вкладка «Игроки»
        NSPSHELL.Select("players")
    elseif msg == "help" then
        local ok, err = pcall(ShowHelpWindow)
        if not ok then P(L("ERR_WINDOW") .. tostring(err)) end
    elseif msg == "server" then
        NSPSHELL.Select("server")
    elseif msg == "favs" or msg == "favorites" then
        if type(NSPSHELL) == "table" then NSPSHELL.Select("favs") end
    elseif msg == "menu" or msg == "hub" then
        ToggleHubWindow()
    elseif msg == "minimap" then
        db.minimapHide = not db.minimapHide
        MinimapButton_Update()
        P(db.minimapHide and L("MM_OFF") or L("MM_ON"))
    elseif msg == "settings" or msg == "options" then
        -- Как у всех аддонов: вкладка в меню модификаций, иначе окно аддона.
        if type(NSPSHELL) == "table" then NSPSHELL.Select("settings") end
        local okS, opened = pcall(NspOpenOptions)
        if not okS then P(L("ERR_WINDOW") .. tostring(opened)) end
    elseif msg == "fav" or msg:match("^fav%s+") then
        if type(NSP_CARD) ~= "table" or type(NSP_CARD.OpenFavorites) ~= "function" then
            P("fav: module is missing (NearbySpy_Card.lua not loaded)")
        else
            -- /nspy fav add <ник> — резервный путь, когда щёлкать по нику в чате
            -- неудобно. Основной способ — кнопка «+ из чата» в окне избранного.
            local name = msg:match("^fav%s+add%s+(.+)$")
            if name then
                local okAdd, why = pcall(NSP_CARD.AddFavName, GetDB(), name)
                if okAdd and why == "added" then
                    P("fav: added " .. name)
                    pcall(NSP_CARD.Refresh)
                elseif okAdd and why == "already" then
                    P("fav: already " .. name)
                else
                    P("fav: /nspy fav add <name>")
                end
            else
                local okF = pcall(NSP_CARD.OpenFavorites)
                P("fav: " .. (okF and "opened" or "failed"))
            end
        end
    elseif msg == "card" or msg:match("^card%s+") then
        -- Карточка игрока из базы: /nspy card <имя>. Поиск — точное имя, затем
        -- подстрока; UI живёт в NearbySpy_Card.lua за глобалом NSP_CARD.
        local q = msg:match("^card%s+(.+)$")
        if type(NSP_CARD) ~= "table" or type(NSP_CARD.Open) ~= "function" then
            P("card: module is missing (NearbySpy_Card.lua not loaded)")
        elseif not q or q == "" then
            P("card: /nspy card <name>")
        else
            local okF, rec = pcall(NSP_CARD.Find, GetDB(), q)
            if not okF or not rec then
                P("card: not found: " .. tostring(q))
            else
                local okC = pcall(NSP_CARD.Open, rec)
                P("card: " .. tostring(rec.name) .. (okC and "" or " (failed)"))
            end
        end
    elseif msg == "find" or msg:match("^find%s") then
        -- /nspy find <текст> — поиск игрока по имени в списке встреч.
        -- Без аргумента поиск сбрасывается. Заодно открывает окно.
        local raw = rawMsg:match("^[Ff][Ii][Nn][Dd]%s+(.+)$")
        local q = ""
        if raw then
            q = tostring(raw):gsub("^%s+", ""):gsub("%s+$", "")
        end
        tactical.search = NspFoldCase(q):gsub("^%s+", ""):gsub("%s+$", "")
        tactical.listCache = nil
        pcall(function() NSPSHELL.Select("players") end)
        if tactical.searchBox then
            pcall(function()
                tactical.searchBox:SetText(q)
                if tactical.searchBox.placeholder then
                    if q == "" then tactical.searchBox.placeholder:Show()
                    else tactical.searchBox.placeholder:Hide() end
                end
                if tactical.searchBox.clear then
                    if q == "" then tactical.searchBox.clear:Hide()
                    else tactical.searchBox.clear:Show() end
                end
            end)
        end
        pcall(NspPlayersRefresh)
        P(q == "" and "find: поиск сброшен" or ("find: " .. q))
    elseif msg == "me" then
        -- Снимок СВОЕЙ экипировки в SavedVariables (для офлайн-сборки модели).
        --   /nspy me         записать и попросить /reload
        local okM, res = pcall(NspDumpSelfGear)
        if okM and type(res) == "table" then
            local n = 0
            for _ in pairs(res.items or {}) do n = n + 1 end
            P(string.format("me: %s (%s %s %d), slots=%d. Run /reload to save.",
                tostring(res.name), tostring(res.raceFile), tostring(res.class),
                tonumber(res.level) or 0, n))
        else
            P("me: failed: " .. tostring(res))
        end
    elseif msg == "builds" then
        -- Кто менял билд талантов. Смена фиксируется в момент новой встречи:
        -- свежая import-строка сравнивается с сохранённой (NearbySpy_Inspect).
        -- История целиком живёт на сайте (player_builds), здесь — последняя смена.
        local db2 = GetDB()
        local list = {}
        for key, e in pairs((db2 and db2.players) or {}) do
            local c = type(e) == "table" and e.buildChg or nil
            if type(c) == "table" and (tonumber(c.n) or 0) > 0 then
                list[#list + 1] = { name = tostring(e[1] or key), chg = c }
            end
        end
        table.sort(list, function(a, b)
            return (tonumber(a.chg.at) or 0) > (tonumber(b.chg.at) or 0)
        end)
        P(string.format("builds: меняли билд %d игрок(ов)", #list))
        for i = 1, math.min(#list, 20) do
            local it = list[i]
            local c = it.chg
            local when = tostring(c.at or 0)
            if type(date) == "function" then
                local okD, txt = pcall(date, "%m.%d %H:%M", tonumber(c.at) or 0)
                if okD and type(txt) == "string" and txt ~= "" then when = txt end
            end
            local kind = "билд"
            if c.kind == "spec" then kind = "смена спеки"
            elseif c.kind == "talents" then kind = "таланты" end
            P(string.format("  %s - %s, %s (spec %s -> %s, раз: %s)",
                it.name, when, kind, tostring(c.specPrev or "?"), tostring(c.spec or "?"),
                tostring(c.n or 1)))
        end
    elseif msg == "gear" or msg:match("^gear%s") then
        -- passive gear/talent snapshots taken on encounters (no window opened)
        --   /nspy gear           status + counters
        --   /nspy gear on|off    toggle collection
        if type(NSP_INSPECT) ~= "table" then
            P("gear: module is missing (NearbySpy_Inspect.lua not loaded)")
        else
            NSP_INSPECT.P, NSP_INSPECT.GetDB, NSP_INSPECT.DbgErr = P, GetDB, DbgErr
            NSP_INSPECT.Dbg = D
            local mode = msg:match("^gear%s+(%a+)$")
            if mode == "on" then
                local okG, errG = pcall(NSP_INSPECT.Toggle, true)
                if not okG then P("gear: " .. tostring(errG)) end
            elseif mode == "off" then
                local okG, errG = pcall(NSP_INSPECT.Toggle, false)
                if not okG then P("gear: " .. tostring(errG)) end
            else
                local okG, errG = pcall(NSP_INSPECT.Report)
                if not okG then P("gear: " .. tostring(errG)) end
            end
        end
    elseif msg == "suggest" or msg == "who" or msg == "whoclass" or msg == "whorace"
        or msg == "who new" or msg == "whospeed" or msg == "who speed"
        or msg == "who speed new" then
        -- assisted /who (70291): programmatic sends are hardware-gated by the
        -- server — only the user's click on the magnifier gets a reply. All
        -- scan commands are assisted; repeating a command stops the scan.
        --
        -- Маршрут "who chat" (запрос текстом в строке чата) ЗАКРЫТ: замер
        -- 07.12.2026 показал ADDON_ACTION_BLOCKED на SendWho даже при закрытом
        -- окне. Диагностика осталась в /nspy whochat (в справку не выводится).
        local forceNew = (msg == "who new" or msg == "who speed new")
        if msg == "who new" then msg = "who" end
        if msg == "who speed new" then msg = "who speed" end
        if whoScan then
            FinishZoneScan("stopped manually")
            if forceNew then
                -- "who new" doubles as "stop and forget", so the next run is fresh
                GetDB().scan = nil
                P(L("SCAN_FORGOTTEN"))
            end
        else
            -- suggest/whoclass go straight to class slices: a wide 1-60 is
            -- pointless — on this server even 1-1 is overfull, the first click
            -- always hits the 50 cap
            local mode = ({ suggest = "class", who = "level", whoclass = "class",
                whorace = "race", whospeed = "speed", ["who speed"] = "speed",
                })[msg]
            local ok, info = StartZoneScan(PlayerZone() or "?", true, mode, true, forceNew)
            if ok then
                if true then
                    P(L("SUGGEST_STARTED"))
                    if mode == "speed" then P(L("WHO_SPEED_ON")) end
                end
            else
                P(L("SUGGEST_FAILED") .. tostring(info))
            end
        end
    elseif msg == "aura" or msg:match("^aura%s+") then
        -- Foreign-aura probe (22.12.2026): /nspy aura <1..5>, one API per run
        -- so a client block points at exactly one function. Report:
        -- db.debug.aura2 (ring, whitelisted in NspPruneDebug) + one P() line.
        if type(NSP_AURA) ~= "table" then
            P("aura: module is missing (NearbySpy_AuraProbe.lua not loaded)")
        else
            NSP_AURA.P, NSP_AURA.GetDB = P, GetDB
            local aKind = rawMsg:match("^[Aa][Uu][Rr][Aa]%s+(%S+)")
            local okAu, errAu = pcall(NSP_AURA.Probe, aKind)
            if not okAu then P("aura: " .. tostring(errAu)) end
        end
    elseif msg == "ahprobe" or msg:match("^ahprobe%s") then
        -- Проба API аукциона для сканера (21.12.2026): инвентарь C_AuctionHouse
        -- и один вызов ReplicateItems с опросом. Отчёт — db.debug.ahProbe.
        --   /nspy ahprobe       полная проба
        --   /nspy ahprobe inv   только инвентарь, без вызовов
        if type(NSP_AH) ~= "table" then
            P("ahprobe: module is missing (NearbySpy_AH.lua not loaded)")
        else
            NSP_AH.P, NSP_AH.GetDB = P, GetDB
            local ahMode = rawMsg:match("^[Aa][Hh][Pp][Rr][Oo][Bb][Ee]%s+(%S+)")
            local okA, errA = pcall(NSP_AH.Probe, ahMode)
            if not okA then P("ahprobe: " .. tostring(errA)) end
        end
    elseif msg == "calprobe" then
        -- Проба игрового календаря (25.12.2026): C_Calendar на Forever —
        -- единственный точный источник дат событий. Отчёт — db.debug.calProbe,
        -- оттуда его забирает parse_nearbyspy.py в раздел calendar.
        if type(NSP_AH) ~= "table" then
            P("calprobe: module is missing (NearbySpy_AH.lua not loaded)")
        else
            NSP_AH.P, NSP_AH.GetDB = P, GetDB
            local okC, rep = pcall(NSP_AH.CalProbe)
            if not okC then
                P("calprobe: " .. tostring(rep))
            elseif type(rep) == "table" then
                if rep.err then P("calprobe: " .. tostring(rep.err)) end
                P(("calprobe: months=%d events=%d errors=%d"):format(
                    #(rep.months or {}), rep.events_total or 0, #(rep.errors or {})))
                if rep.errors and rep.errors[1] then
                    P("calprobe: first error — " .. tostring(rep.errors[1]))
                end
                P("calprobe: saved to db.debug.calProbe — /reload to keep")
            end
        end
    elseif msg == "itemnames" or msg:match("^itemnames%s") then
        -- Имена предметов по ID: спрашиваются у клиента ПО ЗАПРОСУ, потому что
        -- в SavedVariables экипировка лежит числами, а имя есть только в игре.
        --   /nspy itemnames         спросить неизвестные ID (до 2000)
        --   /nspy itemnames 200     ограничить прогон
        --   /nspy itemnames all     весь справочник, без потолка
        --   /nspy itemnames retry   переспросить тех, кто не отдал тултип
        --   /nspy itemnames refresh переспросить ВСЁ (после смены формата записи)
        --   /nspy itemnames show    показать, что уже собрано
        if type(NSP_ITEMS) ~= "table" then
            P("itemnames: модуль не загружен (NearbySpy_Items.lua)")
        else
            NSP_ITEMS.P, NSP_ITEMS.GetDB = P, GetDB
            local arg = msg:match("^itemnames%s+(%S+)$")
            local okI, errI
            if arg == "show" or arg == "list" then
                okI, errI = pcall(NSP_ITEMS.Report)
            elseif arg == "stats" then
                -- разбор ключей статов: какие enum-ключи реально приходят
                okI, errI = pcall(NSP_ITEMS.ReportStats)
            elseif arg == "probe" then
                -- что ФАКТИЧЕСКИ возвращает GetItemStats (форма и типы ключей)
                okI, errI = pcall(NSP_ITEMS.ProbeStats)
            else
                okI, errI = pcall(NSP_ITEMS.Run, arg)
            end
            if not okI then P("itemnames: " .. tostring(errI)) end
        end
    elseif msg == "realm" or msg:match("^realm%s") then
        -- ── Мир игрока (30.11.2026) ──────────────────────────────────────────
        --   /nspy realm            текущий мир + список миров из снимка сайта
        --   /nspy realm 3          выбрать мир из списка
        --   /nspy realm <имя>      задать точное имя (регистр сохраняется)
        --   /nspy realm probe      что реально отдают клиентские API
        -- Зачем команда: в Forever GetRealmName() отдаёт пустую строку, поэтому
        -- без неё мир не определить, а записи копятся с ключом "Имя-?".
        local arg = rawMsg:match("^[Rr][Ee][Aa][Ll][Mm]%s+(.+)$")
        local known = NspKnownRealms()
        local cur = (type(db.realm) == "string" and db.realm ~= "") and db.realm or nil
        if arg == nil then
            P(cur and ("realm: " .. cur) or "realm: unknown")
            -- Тип правил из имени + определённый по признакам флага PvP. Две
            -- разные вещи: первое — свойство выбранного мира, второе — догадка
            -- клиента. Печатаем обе, чтобы расхождение было видно сразу.
            local rules = NspRealmRules(cur)
            local guess = NspPvpModeGuess()
            P(("rules: %s; flag says: %s")
                :format(rules or "?", guess or "unknown"))
            if #known == 0 then
                P("realm: list unavailable (NearbySpy_Data not loaded)")
            else
                for i, r in ipairs(known) do
                    P(("%d) %s%s"):format(i, r, (r == cur) and " *" or ""))
                end
            end
        elseif string.lower(arg) == "probe" then
            for _, pair in ipairs(NspRealmProbe()) do
                P(("realm probe %s = %s"):format(tostring(pair[1]), tostring(pair[2])))
            end
            P("realm probe pvp mode guess = " .. tostring(NspPvpModeGuess() or "unknown"))
        else
            local name = arg
            local idx = tonumber(arg)
            if idx and known[idx] then name = known[idx] end
            -- Сверка с признаком: не отказ, а предупреждение одной строкой.
            -- Признак выведен из флага PvP и может врать (ручной /pvp на PvE),
            -- поэтому решает игрок, а не эвристика.
            local rules = NspRealmRules(name)
            local guess = NspPvpModeGuess()
            local fixed, merged = NspSetRealm(db, name)
            if fixed == nil then
                P("realm: not set (" .. tostring(merged or "?") .. ")")
            else
                P(("realm: %s; records %d, merged %d"):format(db.realm, fixed, merged))
                if rules and guess and string.lower(rules) ~= string.lower(guess) then
                    P(("realm: warning, %s world but the PvP flag says %s")
                        :format(rules, guess))
                end
                if type(NspRequestRepaint) == "function" then NspRequestRepaint() end
            end
        end
    elseif msg == "mem" then
        -- Память базы: сколько занимает Lua и из чего состоит база. Цифра
        -- «записей» — главная: она и определяет вес (поля почти не влияют).
        local kb = 0
        if type(collectgarbage) == "function" then
            local okC, v = pcall(collectgarbage, "count")
            if okC and type(v) == "number" then kb = v end
        end
        local total, own, foreign = 0, 0, 0
        -- Мир берём из PlayerRealm(), а не из GetRealmName(): в Forever тот
        -- возвращает пустую строку, и «свой реалм» показывал 0 при любой базе.
        local myRealm = PlayerRealm()
        for _, p in pairs(db.players) do
            if type(p) == "table" then
                total = total + 1
                if (p.realm or "") == myRealm then own = own + 1 else foreign = foreign + 1 end
            end
        end
        P(("mem: Lua %.1f МБ (%d КБ); записей %d из %d (свой реалм %d, чужие %d); retain %d дн.; вытеснено всего %d")
            :format(kb / 1024, math.floor(kb), total, NSP_CONST.REC_CAP, own, foreign,
                    tonumber(db.retainDays) or 0, tonumber(db.debug and db.debug.evicted) or 0))
    elseif msg == "retain" or msg:match("^retain%s") then
        -- Срок хранения записей в SavedVariables. Умолчание — 7 дней
        -- (NSP_CONST.RETAIN_DAYS): база растёт от числа встреч, и без срока она
        -- упирается в память клиента. Удаление необратимо, поэтому полный снимок
        -- надо сохранить в файл ДО чистки (games/wow/scripts/archive_nspy.py).
        --   /nspy retain           — показать настройку и что будет удалено
        --   /nspy retain 14        — хранить 14 дней
        --   /nspy retain off       — не чистить вовсе (пишется 0, не nil:
        --                            nil вернул бы умолчание при следующем входе)
        local arg = msg:match("^retain%s+(%S+)$")
        if arg == "off" or arg == "0" then
            db.retainDays = 0
            P("retain: чистка выключена, записи не удаляются")
        elseif arg and tonumber(arg) then
            local days = math.floor(tonumber(arg))
            if days < 1 then days = 1 end
            db.retainDays = days
            P(("retain: хранить %d дн.; чистка выполняется при выходе из игры"):format(days))
        else
            local days = tonumber(db.retainDays) or 0
            if days > 0 then
                P(("retain: %d дн. (чистка при выходе включена)"):format(days))
            else
                P("retain: чистка выключена — записи не удаляются")
            end
        end
        -- сухой прогон: считаем, что удалилось бы, НЕ удаляя
        do
            local total = CountPlayers()
            local days = tonumber(db.retainDays)
            if days and days > 0 then
                local now = time()
                local cutoff = now - days * 86400
                local dead = 0
                for _, p in pairs(db.players) do
                    if type(p) == "table" then
                        local seen = tonumber(p.lastSeen) or 0
                        local peer = tonumber(p.peerAt) or 0
                        if peer > seen then seen = peer end
                        if seen <= 0 then seen = tonumber(p.firstSeen) or 0 end
                        if seen > 0 and seen < cutoff then dead = dead + 1 end
                    else
                        dead = dead + 1
                    end
                end
                P(("retain: удалилось бы %d из %d записей (~%.0f КБ)"):format(
                    dead, total, dead * 300 / 1024))
            end
        end
    elseif msg == "count" then
        P(L("COUNT"):format(
            CountPlayers(), newThisSession, db.announce and L("ON") or L("OFF")))
        -- Размер базы в SavedVariables. Нужен, чтобы игрок видел реальную
        -- картину, а не узнавал о ней отказом загрузки на сайте: файл растёт
        -- с числом встреченных игроков, и умолчание об этом — плохой способ
        -- сообщить о пределе.
        do
            local n = CountPlayers()
            -- ~378 байт на запись с экипировкой; оценка нужна без обхода
            -- всех ключей и сериализации, поэтому берём по числу записей
            local est = math.floor(n * 380 / 1024)
            local kb, mb = est, est / 1024
            local sizeTxt
            if mb >= 1 then
                sizeTxt = ("%.1f MB"):format(mb)
            else
                sizeTxt = ("%d KB"):format(kb)
            end
            P(("db size: ~%s (%d records)"):format(sizeTxt, n))
        end
        P(DebugSummary(db))
        -- Блокировки гейта: свои отдельно от чужих, плюс клавиатура в бою и
        -- отправки, совпавшие с отказом (15.11.2026).
        P(("debug: our gate blocks=%s, other addons=%s, keyboard skipped in combat=%d, gate-coincident sends=%d")
            :format(type(db.debug) == "table" and NspCountKeys(db.debug.blocked) or 0,
                type(db.debug) == "table" and NspCountKeys(db.debug.blockedOther) or 0,
                tonumber(db.debug.kbLockdown) or 0,
                tonumber(db.debug.peerGate) or 0))
        -- Ошибки по источникам: видно в чате, без чтения SV. Показываем последнюю
        -- и счётчик — «в логе была ошибка» должно быть проверяемо командой.
        local errKeys = {}
        for src in pairs(type(db.debug.errCount) == "table" and db.debug.errCount or {}) do
            errKeys[#errKeys + 1] = src
        end
        table.sort(errKeys)
        if #errKeys == 0 then
            P("errors: none recorded")
        else
            for _, src in ipairs(errKeys) do
                -- Возраст обязателен: errLast переживает логаут и остаётся в SV
                -- навсегда, поэтому починенная два дня назад ошибка читалась
                -- как «живая» (живой случай 20.11.2026: обе строки errLast были
                -- от 16 и 19 ноября, то есть до сегодняшнего прогона). Без метки
                -- времени команда отвечает не на тот вопрос, который задают.
                local at = type(db.debug.errAt) == "table" and db.debug.errAt[src]
                P(("error[%s] x%d (%s): %s"):format(src, tonumber(db.debug.errCount[src]) or 0,
                    TimeAgo(tonumber(at)),
                    PeerEsc(tostring((db.debug.errLast or {})[src] or "?"), 110)))
            end
        end
    elseif msg == "me" or msg == "journal" then
        -- Per-character journal (1.5.7): playtime, zones, encounters, progress.
        if NSP_JOURNAL then
            NSP_JOURNAL.P, NSP_JOURNAL.L = P, L
            local okJ, errJ = pcall(NSP_JOURNAL.Report, db)
            if not okJ then DbgErr("journalReport", errJ) end
        else
            P("journal module is missing")
        end
    elseif msg == "announce" then
        db.announce = not db.announce
        P(L("ANNOUNCE_TOGGLE") .. (db.announce and L("ON") or L("OFF")))
    elseif msg == "debug" then
        -- debug mode: on → logs (digests, scan progress, gate blocks) print to
        -- chat; off → stealth mode, chat shows only command replies,
        -- announcements and errors. Everything goes to the SV ring in both modes.
        db.debugMode = not db.debugMode
        P(db.debugMode and L("DEBUG_ON") or L("DEBUG_OFF"))
        -- В отладке канал показываем в чате, при выключении — прячем обратно
        -- (если игрок не держит его видимым своим тумблером).
        local wantVisible = (peerChatVisible == true)
        local okV, vis = pcall(NspShowPeerChannel, wantVisible)
        D(("Peer channel shown=%s (%s)"):format(tostring(wantVisible), tostring(okV and vis or "error")))
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer on" then
        db.peerEnabled = true
        local ok, err = pcall(JoinPeerChannel)
        if not ok then DbgErr("peerJoin", err) end
        P(L("PEER_ON"):format(PeerChannelName()))
        D(("Peer join attempt: channel=%s"):format(tostring(GetChannelName(PeerChannelName()))))
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer off" then
        db.peerEnabled = false
        peerQueue, peerQueued = {}, {}
        if peerChatVisible then pcall(SetPeerChatVisible, false) end
        if LeaveChannelByName then pcall(LeaveChannelByName, PeerChannelName()) end
        P(L("PEER_OFF"))
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer chat on" or msg == "peer chat off" then
        local visible = msg == "peer chat on"
        local ok, result = pcall(SetPeerChatVisible, visible)
        -- Действует СРАЗУ, а не только при следующем входе в канал (жалоба
        -- владельца 20.12.2026: «скрыть чаты, они отображаются»): снимаем/
        -- показываем строки каналов во всех окнах чата немедленно.
        if ok and result and type(NspShowPeerChannel) == "function" then
            pcall(NspShowPeerChannel, visible)
        end
        -- 26.12.2026: хук скрытия меню читает тот же флаг — перестраиваем
        -- списки сразу, чтобы строки появились/исчезли без переоткрытия.
        if ok and result and type(NspRefreshChatMenus) == "function" then
            pcall(NspRefreshChatMenus)
        end
        if ok and result then
            P("Peer channel visibility: " .. (visible and "ON" or "OFF") .. " (session only)")
        else
            P("Peer channel visibility unavailable: " .. tostring(result))
        end
    elseif msg == "zones" then
        -- Диагностика словаря зон БЕЗ /who: словарь строится лениво именно при
        -- /who, поэтому проверить его после правки иначе нечем — а сам /who
        -- тратит серверный троттлинг. Команда принудительно пересобирает
        -- словарь и печатает всё, что нужно для решения: сколько нашлось,
        -- сколько корней, какие типы карт запрашивались и есть ли API.
        NSP_ZONE_BY_NAME, NSP_ZONE_NAME_BY_ID = nil, nil
        zoneMapLastScan = 0
        local t0 = time()
        local byName, byId = ZoneMapInit()
        local ms = math.floor((time() - t0) * 1000)
        local n = 0
        for _ in pairs(byId) do n = n + 1 end
        local dbg = (db.debug and db.debug.zoneMap) or {}
        P(("zones: found=%d, roots=%s, %dms, preload=%s enum=%s")
            :format(n, tostring(dbg.roots), ms,
                tostring(dbg.hasPreload), tostring(dbg.hasEnum)))
        if type(dbg.types) == "table" then
            P("zones: map types requested = " .. table.concat(dbg.types, ","))
        end
        -- Примеры: по одному имени на каждые 200 записей — видно, что реально
        -- попало в словарь (и на каком языке), без вываливания всего в чат.
        local shown, list = 0, {}
        for id, name in pairs(byId) do
            shown = shown + 1
            if shown % 200 == 0 then list[#list + 1] = name .. "=" .. tostring(id) end
        end
        table.sort(list)
        if #list > 0 then P("zones: " .. table.concat(list, "; ")) end
        P(("zones: name lookup '%s' -> %s"):format(
            PlayerZone() or "?", tostring(byName[PlayerZone() or ""] or "нет")))
    elseif msg == "peer proto" then
        -- Переходный режим для старых клиентов в канале: без переустановки
        -- аддона. Цикл N7 ↔ N5. N7 — плотный формат; N5 — поля текстом, его
        -- понимает ЛЮБОЙ клиент, включая версии до N6. Отправки N6 нет
        -- намеренно: запись у N6 и N7 одной раскладки, и старый клиент принял
        -- бы код мира за имя (то есть испортил бы запись, а не пропустил её).
        PEER_PROTO = (PEER_PROTO == "N7") and "N5" or "N7"
        db.peerProto = PEER_PROTO
        P(("Peer protocol: %s (приём N2-N7 работает всегда)"):format(PEER_PROTO))
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer gear" or msg:match("^peer gear%s") or msg:match("^peer seed%s") then
        -- Экипировка и билды в канале (20.11.2026).
        --   /nspy peer gear            статус + счётчики
        --   /nspy peer gear on|off     включить/выключить отправку
        --   /nspy peer seed N          догрузить N уже собранных снапшотов
        -- Флаг ХРАНИТСЯ ИНВЕРТИРОВАННО (peerGearOff): старая SV без ключа
        -- означает «включено», а прямая запись нового поля сбросила бы настройку
        -- у всех, у кого файл уже есть.
        local db = GetDB()
        local q = peerStats.gearQueue
        local qn = (type(q) == "table") and #q or 0
        local mode = msg:match("^peer gear%s+(%a+)$") or msg:match("^peer seed%s+(%d+)$")
        if msg:match("^peer seed%s+(%d+)$") then
            local want = math.floor(tonumber(msg:match("^peer seed%s+(%d+)$")) or 0)
            if want < 1 then want = 1 end
            if want > 200 then want = 200 end
            local n, total = 0, 0
            if type(db.gearRing) == "table" then
                total = #db.gearRing
                for _, key in ipairs(db.gearRing) do
                    if n >= want then break end
                    local entry = db.players and db.players[key]
                    local snap = entry and entry.gear
                    if type(snap) == "table" and not snap.from then
                        local before = #peerStats.gearQueue
                        PeerQueueGear(key, snap)
                        if #peerStats.gearQueue > before then n = n + 1 end
                    end
                end
            end
            P(("peer: %d of %d stored snapshots queued (ring has %d)")
                :format(n, want, total))
        elseif mode == "on" then
            db.peerGearOff = nil
            P("peer gear: on (gear and builds are shared)")
        elseif mode == "off" then
            db.peerGearOff = true
            peerStats.gearQueue = {}
            P("peer gear: off (nothing more is sent or accepted)")
        else
            P(("peer gear: %s, queued=%d, sent=%d, in=%d, orphan=%d, stale=%d, bad=%d")
                :format(db.peerGearOff and "off" or "on", qn,
                        peerStats.gearSentCount or 0, peerStats.gearIn or 0,
                        peerStats.gearOrphan or 0, peerStats.gearStale or 0,
                        peerStats.gearBad or 0))
            -- Orphan-буфер (25.11.2026): отложенные снапшоты, которые ждут
            -- появления строки игрока. Если adopted не растёт, а held упирается
            -- в 200 — записи о встречах до нас не доходят, и буфер не при чём.
            if NSP_INSPECT and type(NSP_INSPECT.OrphanStats) == "function" then
                local okO, s = pcall(NSP_INSPECT.OrphanStats)
                if okO and type(s) == "table" then
                    P(("peer gear orphan buffer: held=%d buffered=%d adopted=%d expired=%d evicted=%d stale=%d")
                        :format(s.held or 0, s.buffered or 0, s.adopted or 0,
                                s.expired or 0, s.evicted or 0, s.stale or 0))
                end
            end
        end
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer ask" or msg == "ask"
        or msg:match("^peer ask%s") or msg:match("^ask%s") then
        -- Запрос базы у пиров (Q1/A1, 24.11.2026):
        --   /nspy ask                     запрос всем, за последний час
        --   /nspy ask 180                 запрос всем, за 3 часа (кламп 5…1440)
        --   /nspy ask Wolff               только этому игроку, окно по умолчанию
        --   /nspy ask Wolff 180           только ему, за 3 часа
        --   /nspy ask list                кто вообще говорил в канале (для обхода)
        --   /nspy ask status              состояние и счётчики, без отправки
        -- Приставка "peer" необязательна: игрок ищет команду по смыслу («спросить
        -- у пиров»), а не по внутреннему имени узла. Живой случай 26.11.2026:
        -- `/nspy ask 60` молча открывал окно помощи, потому что ветки для "ask"
        -- не было ни одной.
        -- Имя нужно, чтобы спрашивать по очереди: иначе на каждый запрос
        -- отвечают ВСЕ участники, а канал держит ~10 сообщений в минуту.
        -- Ник приводится к нижнему регистру диспетчером команд — сравнение на
        -- приёме тоже регистронезависимое, поэтому это не мешает.
        local rest = msg:match("^peer ask%s+(.+)$") or msg:match("^ask%s+(.+)$")
        local target, window, askMode = NspParseAsk(rest)
        if askMode == "status" then
            P(("peer ask: sent=%d, outgoing=%d, requests_in=%d, answer_rows=%d, answer_gear=%d, skipped=%d, empty=%d, in=%d, stray=%d")
                :format(peerStats.askSent or 0, peerStats.askOut or 0,
                        peerStats.askReqIn or 0, peerStats.askQueued or 0,
                        peerStats.askGearQueued or 0, peerStats.askSkipped or 0,
                        peerStats.askEmpty or 0, peerStats.askIn or 0,
                        peerStats.askStray or 0))
            -- Открытые запросы: при обходе их несколько, и надо видеть, чей ответ
            -- ещё не пришёл, а чей закрылся по времени.
            local openN, waiting = 0, {}
            if type(peerStats.askOpen) == "table" then
                for n, req in pairs(peerStats.askOpen) do
                    if time() <= (tonumber(req.expires) or 0) then
                        openN = openN + 1
                        if not req.answered then
                            waiting[#waiting + 1] = tostring(req.target or "all")
                        end
                    end
                end
            end
            P(("peer ask: open=%d, waiting for: %s")
                :format(openN, #waiting > 0 and table.concat(waiting, ", ") or "nobody"))
            P(("peer ask: pending answer=%s, ignored(not me)=%d, wrong sender=%d, last answer from=%s")
                :format(tostring(type(peerStats.askPending) == "table"),
                        peerStats.askNotMe or 0, peerStats.askWrongSender or 0,
                        tostring(peerStats.askLastFrom or "nobody")))
        elseif askMode == "list" then
            local peers = PeerAskKnownPeers(db)
            if #peers == 0 then
                P("peer ask list: nobody has spoken in this channel yet - turn sharing on (/nspy peer on) and wait for other players")
            else
                P(("peer ask list: %d known peers (ask them one by one: /nspy peer ask <name>)"):format(#peers))
                local shown = #peers > 15 and 15 or #peers
                for i = 1, shown do
                    P(("  %d. %s (%d packets)"):format(i, peers[i].name, peers[i].count))
                end
                if #peers > shown then
                    P(("  ... and %d more"):format(#peers - shown))
                end
            end
        else
            local okA, done, payload = pcall(PeerAskSend, db, window, target)
            if not okA then
                P("peer ask error: " .. tostring(done))
            elseif not done then
                P("peer ask not sent: " .. tostring(payload))
            else
                P(("peer ask queued: %s"):format(tostring(payload)))
            end
            if PeerSync then pcall(PeerSync) end
        end
    elseif msg == "askall" or msg:match("^askall%s")
        or msg == "peer askall" or msg:match("^peer askall%s") then
        -- Обход пиров по очереди (29.11.2026):
        --   /nspy askall 180        спросить КАЖДОГО пира по очереди, за 3 часа
        --   /nspy askall            то же с окном по умолчанию (60 мин)
        --   /nspy askall stop       остановить обход
        --   /nspy askall status     где обход сейчас
        -- Имена берутся из канала (db.debug.peerSenders) — это ровно те, кто в
        -- нём говорят, поэтому отдельный список вводить не нужно.
        local restAll = msg:match("^peer askall%s+(.+)$") or msg:match("^askall%s+(.+)$")
        restAll = restAll and restAll:gsub("^%s+", ""):gsub("%s+$", "") or nil
        if restAll == "stop" then
            if type(db.peerAskAll) == "table" then
                local done = tonumber(db.peerAskAll.sent) or 0
                local all = type(db.peerAskAll.list) == "table" and #db.peerAskAll.list or 0
                db.peerAskAll = nil
                P(("askall: stopped at %d of %d"):format(done, all))
            else
                P("askall: not running")
            end
            if PeerSync then pcall(PeerSync) end
        elseif restAll == "status" then
            local job = db.peerAskAll
            if type(job) ~= "table" then
                P("askall: not running")
            else
                local all = type(job.list) == "table" and #job.list or 0
                local idx = tonumber(job.index) or 1
                local left = (tonumber(job.nextAt) or 0) - time()
                if left < 0 then left = 0 end
                P(("askall: %d of %d asked, %d skipped, window %d min, next in %ds, queue %d")
                    :format((tonumber(job.sent) or 0), all, tonumber(job.skipped) or 0,
                            tonumber(job.minutes) or 60, math.floor(left), #peerQueue))
            end
        else
            -- Хвост разбираем по СЛОВАМ: число — окно запроса, слово all
            -- отменяет отбор по свежести (спросить и тех, кого давно не слышно).
            local minutes, includeAll = nil, false
            if restAll then
                for tok in restAll:gmatch("%S+") do
                    if tok == "all" then
                        includeAll = true
                    elseif tonumber(tok) then
                        minutes = tonumber(tok)
                    end
                end
            end
            minutes = minutes or 60
            -- Отбор по свежести (02.12.2026): спрашиваем только тех, от кого был
            -- пакет за ASK_ALL_FRESH. Список пиров накопительный и живёт в файле
            -- месяцами, поэтому без отбора обход тратил шаг 45 с на игроков,
            -- вышедших из игры давно: у них нечего спросить и некому ответить.
            local fresh = tonumber(NSP_CONST.ASK_ALL_FRESH) or 2700
            local freshMin = math.floor(fresh / 60 + 0.5)
            local cutoff = time() - fresh
            local peers = PeerAskKnownPeers(db)
            local list, stale = {}, 0
            for i = 1, #peers do
                local nm = tostring(peers[i].name or "")
                if nm ~= "" and not PeerIsMe(nm) then
                    local at = tonumber(peers[i].at) or 0
                    if includeAll or at >= cutoff then
                        list[#list + 1] = nm
                    else
                        stale = stale + 1
                    end
                end
            end
            if #list == 0 then
                if stale > 0 then
                    P(("askall: nobody heard for %d min (%d known are quiet), 180 all overrides")
                        :format(freshMin, stale))
                else
                    P("askall: nobody has spoken in the channel yet")
                end
            else
                -- Потолок открытых запросов: обход держит запрос каждого
                -- спрошенного до истечения окна, и сверх потолка ранние
                -- вытеснялись бы — их ответы пришли бы «чужими».
                local capped = #list
                if capped > NSP_CONST.ASK_OPEN_MAX then capped = NSP_CONST.ASK_OPEN_MAX end
                local picked = {}
                for i = 1, capped do picked[i] = list[i] end
                db.peerAskAll = {
                    list = picked, index = 1, minutes = minutes,
                    nextAt = 0, sent = 0, skipped = 0, at = time(),
                }
                peerStats.ansStreak = 0
                if stale > 0 then
                    P(("askall: %d peers heard for %d min, %d quiet, window %d min")
                        :format(#picked, freshMin, stale, minutes))
                else
                    P(("askall: %d peers, window %d min"):format(#picked, minutes))
                end
                if #list > #picked then
                    P(("askall: %d left out, open-request ceiling is %d")
                        :format(#list - #picked, NSP_CONST.ASK_OPEN_MAX))
                end
            end
            if PeerSync then pcall(PeerSync) end
        end
    elseif msg == "peer send" then
        -- Ручная разгрузка очереди. Очередь штатно уходит только по клику в
        -- 3D-мир (hardware gate беты: WorldFrame OnMouseDown). Если этот гейт
        -- не срабатывает (кастомный клиент, окно поверх мира), пакеты стоят
        -- вечно — что и наблюдалось 10.11.2026: queued=4, sent=0. Команда
        -- пробует отправку тем же путём, но по явному требованию игрока.
        local before = peerStats.sent
        local okSend, errSend = pcall(DrainPeerQueue)
        if not okSend then
            P("Peer send error: " .. tostring(errSend))
        else
            local sent = peerStats.sent - before
            local ch = GetChannelName(PeerChannelName())
            P(("Peer send: %d sent, %d queued, channel=%s (%s)")
                :format(sent, #peerQueue, tostring(ch), PeerChannelName()))
            if sent == 0 and #peerQueue > 0 then
                -- причины по порядку: канал не присоединён, гейт PEER_GAP,
                -- ошибка SendChatMessage в db.debug.peerSendError
                P("  not sent: channel " .. tostring(ch)
                    .. (db.debug.peerSendError and (", error: " .. tostring(db.debug.peerSendError)) or ""))
            end
        end
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer chan" then
        -- Факты о канале вместо догадок: id, число участников, список каналов,
        -- в имени которых встречается база, и счётчики приёма.
        local name = PeerChannelName()
        local id, disp = GetChannelName(name)
        local members = "?"
        if type(GetNumChannelMembers) == "function" and tonumber(id) and tonumber(id) > 0 then
            local okM, n = pcall(GetNumChannelMembers, tonumber(id))
            if okM then members = tostring(n) end
        end
        local listed = {}
        if type(GetChannelList) == "function" then
            local okL, l = pcall(GetChannelList)
            if okL and type(l) == "table" then
                for i = 1, #l, 2 do
                    local cid, cname = l[i], l[i + 1]
                    if type(cname) == "string" and NspIsOurChannel(cname) then
                        listed[#listed + 1] = tostring(cid) .. ":" .. cname
                    end
                end
            end
        end
        P(("peer chan: %s id=%s (%s) members=%s | list={%s}")
            :format(name, tostring(id), tostring(disp), members, table.concat(listed, ", ")))
        P(("  in: addon=%d chan=%d/%d seen=%d valid=%d foreign=%d | out: sent=%d viaAddon=%d viaChannel=%d")
            :format(peerStats.addonIn or 0, peerStats.chanSeen or 0, peerStats.chanAny or 0,
                peerStats.seen or 0, peerStats.valid or 0, peerStats.foreign or 0,
                peerStats.sent or 0, peerStats.viaAddon or 0, peerStats.viaChannel or 0))
        local ring = type(db.debug) == "table" and db.debug.chanNames or nil
        if type(ring) == "table" and #ring > 0 then
            local tail = {}
            for i = math.max(1, #ring - 2), #ring do tail[#tail + 1] = tostring(ring[i]) end
            P("  channels seen: " .. table.concat(tail, " ; "))
        end
        if PeerSync then pcall(PeerSync) end
    elseif msg == "peer new" or msg == "peer list" then
        -- "peer new" = то, чему канал научил ЗА ЭТУ СЕССИЮ (тот же набор, что
        -- вкладка "Peer new"); "peer list" = всё, что канал принёс когда-либо,
        -- включая обновления. peerAt/peerNew лежат в SavedVariables, поэтому
        -- без отсечки по tactical.started "peer new" показывал записи за всё
        -- время — на живом файле это 1451 строка за 19 часов.
        local onlyNew = (msg == "peer new")
        local list, fresh, foreign = {}, 0, 0
        for _, p in pairs(db.players) do
            if (p.peerAt or 0) > 0 then
                local thisSession = (p.peerAt or 0) >= tactical.started
                -- askNew — ответ на наш /nspy ask; считается «новым» для списка
                -- наравне с peerNew (29.11.2026), иначе команда показывала бы
                -- не то, что вкладка.
                local isNewRow = thisSession and (p.peerNew or p.askNew)
                if isNewRow then fresh = fresh + 1 end
                if p.peerForeign then foreign = foreign + 1 end
                if not onlyNew or isNewRow then list[#list + 1] = p end
            end
        end
        if #list == 0 then
            P(L("PEER_LIST_EMPTY"):format(PeerChannelName()))
        else
            table.sort(list, function(a, b) return (a.peerAt or 0) > (b.peerAt or 0) end)
            local shown = #list > 20 and 20 or #list
            P(L("PEER_LIST_HEAD"):format(#list, fresh, shown))
            if foreign > 0 then P(L("PEER_LIST_FOREIGN"):format(foreign)) end
            for i = 1, shown do
                local p = list[i]
                P(("%d. %s (%s %s, %s) - %s, %s%s"):format(i, p.name or "?",
                    p.class or "?", tostring(p.level or "?"), p.faction or "?",
                    (p.peerNew or p.askNew) and L("PEER_TAG_NEW") or L("PEER_TAG_UPD"),
                    TimeAgo(p.peerAt),
                    p.peerForeign and (" [" .. PeerEsc(p.realm or "?", 40) .. "]") or ""))
            end
        end
    elseif msg == "peer" then
        P(L("PEER_STATUS"):format(
            db.peerEnabled and L("ON") or L("OFF"), tostring(GetChannelName(PeerChannelName())),
            #peerQueue, peerStats.sent, peerStats.received, peerStats.dropped,
            db.debug.peerSendError and (", error=" .. db.debug.peerSendError) or ""))
        -- Показываем ТОЛЬКО свой фракционный канал: базовое имя в выводе путало
        -- (казалось, что аддон всё ещё сидит в общем канале). Номер 0 = вход не
        -- состоялся, это единственное, что здесь важно.
        local joinInfo = type(db.debug) == "table" and db.debug.peerJoin or nil
        local ownName = PeerChannelName()
        local ownId = GetChannelName(ownName)
        P(("Peer channel: %s (id=%s)%s")
            :format(ownName, tostring(ownId),
                joinInfo and (("; last join: %s") :format(
                    joinInfo.ok and "ok" or ("FAILED " .. tostring(joinInfo.result)))) or ""))
        P(("Peer transport: seen=%d, valid=%d, rejected=%d, duplicates=%d, merged=%d, foreign=%d, selfEcho=%d, throttled=%d, chat=%s, lastSender=%s")
            :format(peerStats.seen, peerStats.valid, peerStats.rejected,
                peerStats.valid - peerStats.received - peerStats.merged, peerStats.merged,
                peerStats.foreign, peerStats.selfEcho, peerStats.throttled or 0,
                peerChatVisible and "ON" or "OFF",
                peerStats.lastSender or "-"))
        -- Приборы отправки: что вернул вызов канала и сколько отправок совпало с
        -- отказом гейта. Без этого «ушёл пакет или нет» было не проверить.
        P(("Peer send probe: last return %s; gate-coincident sends=%d")
            :format(tostring(db.debug.sendRet or "none"),
                tonumber(db.debug.peerGate) or 0))
        -- counters of the LAST logged session: the only cross-session proof that
        -- the channel carries anything at all (memory-only stats die on logout)
        local last = type(db.debug) == "table" and db.debug.peer or nil
        if type(last) == "table" then
            P(("Peer last session: sent=%d received=%d merged=%d foreign=%d selfEcho=%d seen=%d valid=%d rejected=%d throttled=%d channel=%s lastSender=%s")
                :format(last.sent or 0, last.received or 0, last.merged or 0, last.foreign or 0,
                    last.selfEcho or 0, last.seen or 0, last.valid or 0, last.rejected or 0,
                    last.throttled or 0, tostring(last.channel), PeerEsc(last.lastSender or "-", 40)))
        else
            P("Peer last session: no saved counters yet (written on logout)")
        end
    elseif msg == "world" then
        local vendors, items, fish, mcNew = WR.Counts()
        P(L("WORLD_STATUS"):format(vendors, items, fish))
        -- Сверка с базой MasterCraft: счётчик находок и версия снимка. Версия
        -- важна — по ней видно, насколько сравнение свежее (старый снимок даёт
        -- ложные «новые», если MasterCraft успел обновиться).
        local mcVer = (type(NSP_MC) == "table" and NSP_MC.version) or "?"
        P(L("MC_STATUS"):format(mcNew, mcVer))
    elseif msg == "reset" then
        db.players = {}
        newThisSession = 0
        P(L("DB_CLEARED"))
    else
        local ok, err = pcall(ShowHelpWindow)
        if not ok then P(L("ERR_WINDOW") .. tostring(err)) end
    end
end

-- ============ chat as a name source ============
-- SAY/YELL/CHANNEL give the speaker's name without class/level/zone — a passive
-- backfill for the database: city channels (trade, local) show players that
-- nameplate scans and rosters never reach. Class/level/zone fields are NOT
-- passed (nil, not ""): UpsertPlayer overwrites only present keys, so known
-- players' data is not zeroed; new chat entries' empty fields are filtered
-- downstream anyway (parser -> "", site: class<>'' and level>0).
-- Signature (wowpedia + warcraft.wiki, retail and the classic relaunch match):
--   text, playerName, languageName, channelName, playerName2, specialFlags, ...
-- i.e. the speaker is the event's 2nd argument (after the event name) —
-- confirmed on the live beta via SV dumps (11.10.2026).
-- NspIsOurChannel(nm) — ОДНО место, где решается «это наш канал обмена».
-- Нужно везде: фильтр чата, notice сервера, /nspy peer chan. До этого три
-- места сравнивали имя с "nearbyspy" напрямую, а после перехода на суточные
-- имена (nspy<base36-суток>[a|h], 15.12.2026) перестали узнавать свой же
-- канал: серверные notice игнорировались (chanNoticeN=0, THROTTLED не ловился),
-- строки старого протокола не прятались из чата, в списке каналов суточного
-- не было. Global on purpose — главный чанк у потолка Lua 5.1.
function NspIsOurChannel(nm)
    if type(nm) ~= "string" then return false end
    local base = nm:lower():gsub("^%s+", ""):gsub("%s+$", "")
    base = base:match("^%d+%. (.+)$") or base
    if base == PEER_CHANNEL_BASE then return true end
    -- Фракционный вариант прежнего имени: база + РОВНО один символ
    -- (подчёркивание клиент не принимает).
    if base:match("^" .. PEER_CHANNEL_BASE .. "[%w]$") then return true end
    for _, legacy in ipairs(PEER_CHANNEL_LEGACY) do
        if base == legacy then return true end
    end
    -- Текущее имя: nspy + версия модуля (цифры) + необязательный суффикс
    -- фракции: nspy176a / nspy176h / nspy176.
    if base:match("^nspy%d+[ah]?$") then return true end
    -- Каналы обмена: nspyexch, nspyexch2, nspyexch3 + суффикс фракции.
    if base:match("^nspyexch%d*[ah]?$") then return true end
    -- Старые суточные имена: nspy + base36(номер суток UTC) + суффикс фракции.
    -- Диапазон 20000..30000 отсекает ручные имена вроде "nspya" (владелец
    -- создал такой сам 15.12.2026 — его трогать нельзя).
    local tail = base:match("^nspy([0-9a-z]+)$")
    if tail then
        local cands = { tail }
        local last = tail:sub(-1)
        if last == "a" or last == "h" then cands[2] = tail:sub(1, -2) end
        for _, c in ipairs(cands) do
            if c ~= "" then
                local n = tonumber(c, 36)
                if n and n >= 20000 and n <= 30000 then return true end
            end
        end
    end
    return false
end

-- HasOurChannelInLine(line) — есть ли в строке события (notice сервера) имя
-- нашего канала: args склеены через " | ", имя может прийти как "2. nspyg1ua"
-- или внутри текста "You joined channel: 2. nspyg1ua".
-- NspOurChannelInLine(line) — имя НАШЕГО канала из строки notice (или nil).
-- Нужно имя, а не просто «наше/не наше»: notice YOU_LEFT по СТАРОМУ каналу
-- (который мы только что покинули: nspy177a) нельзя принимать за выход из
-- текущего — иначе машина опускает рабочий канал (живой SV 16.12.2026:
-- up send -> down left -> nspyexcha выброшен, chanIdNow=0).
function NspOurChannelInLine(line)
    if type(line) ~= "string" then return nil end
    local function norm(nm)
        return (nm:lower():gsub("^%s+", ""):gsub("%s+$", ""):gsub("^%d+%.%s*", ""))
    end
    for part in string.gmatch(line, "[^|]+") do
        if NspIsOurChannel(part) then return norm(part) end
        for w in string.gmatch(part, "[%w%.]+") do
            if NspIsOurChannel(w) then return norm(w) end
        end
    end
    return nil
end

function HasOurChannelInLine(line)
    return NspOurChannelInLine(line) ~= nil
end

local chatFrame = CreateFrame("Frame")
local function IsPeerChannel(channelName)
    if type(channelName) ~= "string" or (canaccessvalue and not canaccessvalue(channelName)) then return false end
    return NspIsOurChannel(channelName)
end
-- Hide only our data messages, never suppress channel notices or other channels.
local addMessageFilter = ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter or ChatFrame_AddMessageEventFilter
if addMessageFilter then
    addMessageFilter("CHAT_MSG_CHANNEL", function(_, _, _, _, _, channelName, _, _, _, _, rawChannel)
        return IsPeerChannel(rawChannel) or IsPeerChannel(channelName)
    end)
end

-- ===== Канал обмена в меню «Чаты» и «Параметры → Каналы» (21.12.2026) =====
-- RemoveChatWindowChannel / frame.RemoveChannel снимают канал с ОКНА чата, но у
-- клиента есть ещё два СПИСКА каналов, и они строятся не из окон:
--   * меню «Чаты» (Blizzard_Channels, ChannelFrame) — из GetChannelDisplayInfo,
--     то есть из всех каналов, в которых персонаж состоит;
--   * «Параметры → Каналы» (ChatConfigFrame) — из GetChannelList, тоже членство.
-- Поэтому при занятых слотах nspyexch1..3 наши имена всегда висели в списках
-- (chanList в SV: 1:nspyexch1h, 7:nspyexch2h, 8:nspyexch3h). Прячем их на
-- уровне отрисовки: после того как клиент перестроил список, выкидываем свои
-- строки. Членство и обмен не трогаем.
function NspChatUiDiag()
    local parts = {}
    if not NSP_CHAT_MENU_HOOKS and type(NspInstallChatMenuHooks) == "function" then
        pcall(NspInstallChatMenuHooks)
    end
    if type(GetNumDisplayChannels) == "function" and type(GetChannelDisplayInfo) == "function" then
        local okN, n = pcall(GetNumDisplayChannels)
        if okN and type(n) == "number" then
            local ours = {}
            for i = 1, n do
                local okI, nm = pcall(GetChannelDisplayInfo, i)
                if okI and type(nm) == "string" and NspIsOurChannel(nm) then ours[#ours + 1] = nm end
            end
            parts[#parts + 1] = ("disp=%d ours=%s"):format(n, (#ours > 0) and table.concat(ours, ",") or "-")
        end
    end
    if type(ChannelFrame) == "table" and ChannelFrame.ChannelList
        and type(ChannelFrame.ChannelList.buttons) == "table" then
        local btns = ChannelFrame.ChannelList.buttons
        local ours = {}
        for i = 1, #btns do
            local b = btns[i]
            local nm = nil
            if b and type(b.GetChannelName) == "function" then
                local okG, v = pcall(b.GetChannelName, b)
                if okG then nm = v end
            end
            if type(nm) == "string" and NspIsOurChannel(nm) then ours[#ours + 1] = nm end
        end
        parts[#parts + 1] = ("cf=%d/%s"):format(#btns, (#ours > 0) and table.concat(ours, ",") or "-")
    end
    return table.concat(parts, " ")
end

-- NspHideOurChannelsInChannelFrame(list) — убрать наши строки из окна «Чаты»
-- после того, как клиент его перестроил (ChannelListMixin:Update).
function NspHideOurChannelsInChannelFrame(list)
    -- 26.12.2026: явный показ (/nspy peer chat on) распространяется и на
    -- список «Чаты». Раньше хук вырезал наши строки ВСЕГДА, и команда
    -- выглядела как «ничего не появилось». По умолчанию флаг false → скрыто.
    if peerChatVisible then return 0 end
    local btns = list and list.buttons
    if type(btns) ~= "table" then return 0 end
    local kept, dropped = {}, 0
    local sel = list.selectedChannelButton
    local selDropped = false
    for i = 1, #btns do
        local b = btns[i]
        local nm, isHeader = nil, false
        if b and type(b.GetChannelName) == "function" then
            local okG, v = pcall(b.GetChannelName, b)
            if okG then nm = v end
        end
        if b and type(b.IsHeader) == "function" then
            local okH, v = pcall(b.IsHeader, b)
            if okH and v then isHeader = true end
        end
        if (not isHeader) and type(nm) == "string" and NspIsOurChannel(nm) then
            if type(b.Hide) == "function" then pcall(b.Hide, b) end
            if sel ~= nil and b == sel then selDropped = true end
            dropped = dropped + 1
        else
            kept[#kept + 1] = b
        end
    end
    if dropped == 0 then return 0 end
    -- Выбранным был наш канал (он обычно первый): иначе справа останется
    -- состав нашего канала. Переводим выбор на первый оставшийся.
    if selDropped then
        if kept[1] and type(list.SetSelectedChannel) == "function" then
            pcall(list.SetSelectedChannel, list, kept[1])
        else
            list.selectedChannelButton = nil
        end
    end
    -- Переякорить оставшиеся: иначе на месте убранной строки останется дыра.
    if type(list.ResetChannelButtonAnchors) == "function" and type(list.AnchorChannelButton) == "function" then
        pcall(list.ResetChannelButtonAnchors, list)
        for i = 1, #kept do pcall(list.AnchorChannelButton, list, kept[i]) end
    end
    if type(list.UpdateScrollBar) == "function" then pcall(list.UpdateScrollBar, list) end
    return dropped
end

-- NspHideOurChannelsInChatConfig() — то же для списка «Параметры → Каналы»:
-- CreateChatChannelList кладёт построенный список в CHAT_CONFIG_CHANNEL_LIST, а
-- следующий же вызов (ChatConfig_CreateCheckboxes) рисует чекбоксы по нему.
function NspHideOurChannelsInChatConfig()
    if peerChatVisible then return 0 end
    local lst = CHAT_CONFIG_CHANNEL_LIST
    if type(lst) ~= "table" then return 0 end
    local kept, dropped = {}, 0
    for i = 1, #lst do
        local e = lst[i]
        local nm = (type(e) == "table") and e.channelName or nil
        if type(nm) == "string" and NspIsOurChannel(nm) then
            dropped = dropped + 1
        else
            kept[#kept + 1] = e
        end
    end
    if dropped > 0 then
        for i = 1, #kept do lst[i] = kept[i] end
        for i = #kept + 1, #lst do lst[i] = nil end
    end
    return dropped
end

-- NspRefreshChatMenus() — перестроить списки клиента сразу после
-- /nspy peer chat on/off: хук читает тот же флаг, но сам список клиент
-- перестраивает только при открытии меню, поэтому без этого строки
-- появились/исчезли бы лишь со следующего открытия.
function NspRefreshChatMenus()
    local n = 0
    if type(ChannelFrame) == "table" and type(ChannelFrame.ChannelList) == "table"
        and type(ChannelFrame.ChannelList.Update) == "function" then
        if pcall(ChannelFrame.ChannelList.Update, ChannelFrame.ChannelList) then n = n + 1 end
    end
    if type(ChatConfigFrame) == "table" and type(ChatConfigFrame.Refresh) == "function" then
        if pcall(ChatConfigFrame.Refresh, ChatConfigFrame) then n = n + 1 end
    end
    return n
end

-- NspInstallChatMenuHooks() — перехватить перестроение обоих списков.
-- Идемпотентна; звать на ADDON_LOADED/PLAYER_LOGIN и из NspChatUiDiag (если
-- Blizzard_Channels догрузится позже нас).
function NspInstallChatMenuHooks()
    if NSP_CHAT_MENU_HOOKS then return true end
    if type(hooksecurefunc) ~= "function" then return false end
    local done = 0
    -- «Чаты»: у фрейма СВОЯ копия методов (XML mixin="ChannelListMixin" копирует
    -- таблицу в объект), поэтому хукаем сам ChannelFrame.ChannelList; миксин —
    -- только если фрейма ещё нет (тогда копия получит уже обёрнутый Update).
    local list = (type(ChannelFrame) == "table") and ChannelFrame.ChannelList or nil
    if type(list) == "table" and type(list.Update) == "function" then
        if not list.__nspChatListHooked then
            local ok = pcall(hooksecurefunc, list, "Update", function(l)
                pcall(NspHideOurChannelsInChannelFrame, l)
            end)
            if ok then list.__nspChatListHooked = true; done = done + 1 end
        end
    elseif type(ChannelListMixin) == "table" and type(ChannelListMixin.Update) == "function"
        and not ChannelListMixin.__nspChatListHooked then
        local ok = pcall(hooksecurefunc, ChannelListMixin, "Update", function(l)
            pcall(NspHideOurChannelsInChannelFrame, l)
        end)
        if ok then ChannelListMixin.__nspChatListHooked = true; done = done + 1 end
    end
    if type(CreateChatChannelList) == "function" and not NSP_CHAT_CONFIG_HOOKED then
        local ok = pcall(hooksecurefunc, "CreateChatChannelList", function()
            pcall(NspHideOurChannelsInChatConfig)
        end)
        if ok then NSP_CHAT_CONFIG_HOOKED = true; done = done + 1 end
    end
    if done > 0 then NSP_CHAT_MENU_HOOKS = true end
    return done > 0
end

-- Разгрузка очереди обмена. Сервер требует РЕАЛЬНОГО ввода для отправки в
-- канал (hardware gate беты) — программный SendChatMessage в тишине не
-- проходит. Обойти это нельзя, но можно ловить БОЛЬШЕ реальных вводов:
-- раньше триггер был один (клик по 3D-миру), и очередь стояла вечно, пока
-- игрок специально не кликнет по земле (наблюдалось 10.11.2026: queued=9,
-- sent=0). Теперь разгрузка пробуется на любом действии, которое физически
-- делает игрок: движение, каст, смена цели, клик по миру.
--
-- DrainPeerQueue сам решает, можно ли отправлять (PEER_GAP, наличие канала,
-- пустая очередь), поэтому лишние вызовы ничего не стоят.
-- Диагностика: сколько раз каждый триггер реально пытался отправить. По SV
-- видно, работают ли hardware-ворота в этом клиенте и какие вводы до них
-- доходят (peerSendError покажет отказ сервера).
function PeerDrainStat(why)
    local okDb, db = pcall(GetDB)
    if not okDb or type(db) ~= "table" then return end
    db.debug = db.debug or {}
    db.debug.peerDrain = db.debug.peerDrain or {}
    db.debug.peerDrain[why] = (db.debug.peerDrain[why] or 0) + 1
    -- Последний контекст вызова: по нему NspNoteSendRet атрибутирует блокировку
    -- гейта (см. db.debug.gateWhy). Глобал-поле, а не local — чанк у потолка.
    db.debug.lastDrainWhy = tostring(why)
end

local function PeerTryDrain(why)
    PeerDrainStat(why)
    local ok, err = pcall(DrainPeerQueue)
    if not ok then DbgErr("peerSend:" .. tostring(why), err) end
end

-- Hardware-ввод, который есть у аддона: клик по 3D-миру. События мира (смена
-- цели, каст, лут) гейту не годятся — замерено на peer-канале: 134 отказа и НИ
-- ОДНОЙ отправки, работает только настоящий ввод. Поэтому очередь обмена
-- разгружается по клику в мир.
if WorldFrame and WorldFrame.HookScript then
    WorldFrame:HookScript("OnMouseDown", function()
        PeerTryDrain("world")
    end)
end

-- Разгрузка очереди по игровым событиям — СНЯТА (20.11.2026).
--
-- История: 16.11.2026 отсюда убрали движение (PLAYER_STARTED_MOVING /
-- STOPPED_MOVING): клиент пускает SendChatMessage в канал только из
-- hardware-события, а движение таковым не является — на нём гейт отвечал
-- ADDON_ACTION_BLOCKED, и игрок видел попап «Интерфейсная операция недоступна
-- из-за модификации». Три оставшихся события (UNIT_SPELLCAST_START,
-- PLAYER_TARGET_CHANGED, START_LOOT_ROLL) держались «под замер».
--
-- Замер закончен, живые счётчики одного прогона:
--
--   триггер                  попыток   отказов гейта
--   world (клик по миру)      34 598        0        ← единственный рабочий
--   PLAYER_TARGET_CHANGED      8 822      106
--   UNIT_SPELLCAST_START       1 498       27
--   START_LOOT_ROLL              102        1
--
-- 134 отказа = 134 попапа об ошибке интерфейса при НУЛЕВОМ вкладе в отправку:
-- за тот же прогон отправлено 16 сообщений, и все — по клику по миру.
-- Поэтому события сняты целиком, а не приглушены: отказ приходит на сам вызов,
-- и «пробовать реже» не уменьшило бы показ попапа, только его частоту.
--
-- Если понадобится вернуть источник отправок — возвращать НЕ эти события, а
-- искать другой настоящий hardware-ввод (варианты под замер: нажатие клавиши
-- через модификатор, клик по юнитфрейму). Проверять данными: db.debug.peerDrain
-- против db.debug.gateWhy, а не по названию события.

chatFrame:RegisterEvent("CHAT_MSG_SAY")
chatFrame:RegisterEvent("CHAT_MSG_YELL")
chatFrame:RegisterEvent("CHAT_MSG_CHANNEL")
chatFrame:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
-- Приём по префиксу аддона (26.11.2026). Наш основной транспорт — аддон-сообщение
-- (см. PeerWireSend), но СТАРЫЙ путь в канал остаётся зарегистрированным: клиенты
-- до этой правки префикс не знают и продолжают слать обычным сообщением, и мы
-- обязаны их слышать. Обратное — не так: они нас больше не слышат, это решение
-- владельца.
if C_ChatInfo and type(C_ChatInfo.RegisterAddonMessagePrefix) == "function" then
    chatFrame:RegisterEvent("CHAT_MSG_ADDON")
end
chatFrame:SetScript("OnEvent", function(self, event, ...)
    -- all parsing under pcall: if the beta returns the name as a secret string
    -- (such were caught in combat via canaccessvalue), string operations would
    -- crash the whole chat handler — protect name collection, failures visible
    -- via DbgErr.
    -- pass varargs into the pcall lambda EXPLICITLY (ev, ...): a nested non-vararg
    -- function can't see the outer `...` — Lua 5.1 (client) raises the compile
    -- error "cannot use '...' outside a vararg function", luaparser missed that.
    local okP, errP = pcall(function(ev, ...)
        if ev == "CHAT_MSG_CHANNEL_NOTICE" then
            -- Ground truth about the channel population: JOIN/LEAVE notices name
            -- the addon users actually sitting in nearbyspydata. The event fires
            -- for EVERY channel we are in (Trade/General flood it), so only
            -- notices that mention our channel are kept. Raw arg dump is
            -- debug-mode only (stealth mode keeps the chat clean); the SV ring
            -- gets it in both modes through D().
            local okN, errN = pcall(function(...)
                local parts = {}
                for i = 1, 9 do parts[i] = PeerEsc(select(i, ...), 40) end
                local line = table.concat(parts, " | ")
                local ourNm = NspOurChannelInLine(line)
                if ourNm then
                    D("Channel notice: " .. line)
                    -- Машина канала: YOU_LEFT -> вниз, любой другой notice по
                    -- нашему каналу -> сервер подтвердил членство (up).
                    -- Только для ТЕКУЩЕГО (или запасного) имени: notice по
                    -- старому каналу (nspy177a), из которого мы только что
                    -- вышли, не должен опускать рабочий nspyexch.
                    local curNm = (type(PeerChannelName) == "function") and PeerChannelName() or nil
                    local bkNm = (type(PeerChannelBackupName) == "function") and PeerChannelBackupName() or nil
                    local isCur = (ourNm == curNm) or (bkNm ~= nil and ourNm == bkNm)
                    if isCur then
                        if line:lower():find("you_left", 1, true) then
                            peerStats.joinedOut = (peerStats.joinedOut or 0) + 1
                            if type(NspChanDown) == "function" then NspChanDown("left") end
                        else
                            if type(NspChanUp) == "function" then NspChanUp("notice") end
                            -- Скрыть канал сразу по факту входа (как LayerSwap:
                            -- hideHub на YOU_JOINED) — клиент возвращает канал
                            -- в окно чата именно на этом notice.
                            if not peerChatVisible and type(NspShowPeerChannel) == "function" then
                                pcall(NspShowPeerChannel, false)
                            end
                        end
                    end
                    -- Сервер САМ сообщает, что канал не принимает сообщения
                    -- так часто ("THROTTLED"). Это точнее любого расчёта: на
                    -- живых метках интервал между отправками был 4-6 секунд, а
                    -- троттлинг приходил на 5 из 18 отправок. Реагируем на
                    -- сигнал, а не гадаем лимит.
                    if line:find("THROTTLED", 1, true) then
                        PeerThrottled()
                    end
                    -- Доказательство входа: сервер присылает notice при join/leave.
                    -- Ноль notice за сессию при channel=6 значит, что вход в канал
                    -- не происходил, а id пришёл из прошлой сессии.
                    peerStats.noticeN = (peerStats.noticeN or 0) + 1
                    peerStats.noticeLast = line:sub(1, 80)
                end
            end, ...)
            if not okN then DbgErr("channelNotice", errN) end
            return
        end
        -- ── Приём по префиксу аддона (26.11.2026) ────────────────────────────
        -- Раскладка события: prefix, text, chatType, sender, ...
        -- Фильтр ТОЛЬКО по префиксу: имя канала в событии не приходит (там тип
        -- рассылки — "CHANNEL"), поэтому IsPeerChannel применить нечем. Что
        -- пакет наш, решает содержимое: ReceivePeerMessage проверяет протокол,
        -- игру и мир, а на чужой префикс мы вообще не подписаны.
        if ev == "CHAT_MSG_ADDON" then
            local okA, errA = pcall(function(...)
                local prefix, text, chatType, sender = ...
                if type(prefix) ~= "string" then return end
                -- Секретную строку нельзя даже читать до canaccessvalue: проверка
                -- идёт ПЕРВОЙ, до сравнений и длины.
                if canaccessvalue and not canaccessvalue(text) then return end
                if type(text) ~= "string" or text == "" then return end
                -- Обмен «id мира ; имя мира» (30.11.2026). Отдельный префикс:
                -- старые версии на него не подписаны и не ломаются.
                if prefix:lower() == NSP_CONST.SID_PREFIX:lower() then
                    if type(chatType) == "string" and chatType ~= "CHANNEL" then return end
                    local okD, db = pcall(GetDB)
                    if okD and type(db) == "table" then
                        NspAcceptRealmSid(db, text)
                    end
                    return
                end
                if prefix:lower() ~= NSP_CONST.PEER_PREFIX:lower() then
                    return
                end
                -- Самопроверка (12.12.2026): своя метка Z0;<nonce> вернулась эхом.
                -- Это единственный способ проверить полосу приёма в одиночку.
                if text:sub(1, 3) == "Z0;" then
                    peerStats.selfEcho = (peerStats.selfEcho or 0) + 1
                    peerStats.selfEchoAt = GetTime()
                    local okD0, db0 = pcall(GetDB)
                    if okD0 and type(db0) == "table" and type(db0.debug) == "table" then
                        local ms = peerStats.probeAt and math.floor((GetTime() - peerStats.probeAt) * 1000) or -1
                        db0.debug.selfProbe = ("ok %d ms nonce=%s ch=%s"):format(ms, tostring(text:sub(4, 12)), tostring(peerStats.probeCh))
                    end
                    PeerSync()
                    return
                end
                if type(sender) ~= "string" or sender == "" then return end
                -- Только канальная рассылка: PARTY/GUILD/WHISPER тем же префиксом
                -- могут нести записи, снятые в другом месте, и принимать их за
                -- канал — значит мешать провенанс.
                -- WHISPER — рабочий транспорт на этом сервере (Mastercraft, LayerSwap):
                -- каналы могут быть запрещены, шёпот аддон-сообщением проходит.
                if type(chatType) == "string" and chatType ~= "CHANNEL" and chatType ~= "WHISPER" then
                    return
                end
                peerStats.addonIn = (peerStats.addonIn or 0) + 1
                ReceivePeerMessage(text, sender)
            end, ...)
            if not okA then DbgErr("peerAddon", errA) end
            return
        end
        if ev == "CHAT_MSG_CHANNEL" then
            -- Диагностика (12.12.2026): при полном канале addonIn/seen были нулями,
            -- и нельзя было отличить «в наш канал никто не пишет» от «имя канала в
            -- событии не совпало». chanSeen — сколько строк пришло по нашему имени,
            -- chanNames — последние имена каналов, чтобы увидеть раскладку аргументов.
            local okC, errC = pcall(function(...)
                local a4, a9 = select(4, ...), select(9, ...)
                peerStats.chanAny = (peerStats.chanAny or 0) + 1
                if IsPeerChannel(a9) or IsPeerChannel(a4) then
                    peerStats.chanSeen = (peerStats.chanSeen or 0) + 1
                else
                    local okD, db = pcall(GetDB)
                    if okD and type(db) == "table" and type(db.debug) == "table" then
                        local ring = db.debug.chanNames
                        if type(ring) ~= "table" then ring = {}; db.debug.chanNames = ring end
                        local n = (tonumber(db.debug.chanRingN) or 0) + 1
                        db.debug.chanRingN = n
                        ring[(n - 1) % 8 + 1] = ("a4=%s a9=%s"):format(
                            PeerEsc(a4, 28), PeerEsc(a9, 28))
                    end
                end
            end, ...)
            if not okC then DbgErr("chanProbe", errC) end
        end
        if ev == "CHAT_MSG_CHANNEL" and
            (IsPeerChannel(select(9, ...)) or IsPeerChannel(select(4, ...))) then
            -- ⚠️ Скобки обязательны. `select(1, ...)` в СПИСКЕ АРГУМЕНТОВ
            -- разворачивается во ВСЕ значения от первого, поэтому вызов получал
            -- не два аргумента, а пять, и третий параметр (fromBatch) получал
            -- имя языка — всегда truthy. Следствие в живом SV 20.11.2026:
            -- seen=0 при valid=161, то есть счётчик «сколько сообщений
            -- получено» врал на ноль и живой канал читался как мёртвый.
            -- Скобки вокруг select берут РОВНО одно значение.
            ReceivePeerMessage((select(1, ...)), (select(2, ...)))
            return -- peer speaker is not a new encounter; no rebroadcast
        end
        local speaker = select(2, ...)
        -- ⚠️ Порядок проверок здесь не косметика: клиент может прислать
        -- говорящего СЕКРЕТНОЙ строкой (Midnight-стиль), а `speaker == ""` —
        -- это уже строковая операция, которая на такой строке бросает
        -- «attempt to compare local 'speaker' (a secret string value)».
        -- Гейт обязан стоять ПЕРВЫМ, до любого сравнения и до type() —
        -- type() секретную строку пропускает, поэтому его одного мало.
        if canaccessvalue and type(speaker) == "string" and not canaccessvalue(speaker) then return end
        if type(speaker) ~= "string" or speaker == "" then return end
        local me, surname = UnitName("player")
        if me and (speaker == me or (surname and surname ~= "" and speaker == me .. " " .. surname)
            or speaker == me .. "-" .. PlayerRealm()) then return end
        local db = GetDB()
        -- speaker: "Name" (own realm) or "Name-Realm" (cross). In vanilla a player
        -- name contains no dashes — the first "-" is always the realm separator
        local name, realm = speaker, nil
        local dash = speaker:find("-", 1, true)
        if dash then
            name = speaker:sub(1, dash - 1)
            realm = speaker:sub(dash + 1)
        end
        if name == "" then return end
        -- Пустая строка после дефиса ("Name-") не должна становиться миром:
        -- `realm or PlayerRealm()` её пропускал ("" истинна в Lua).
        if type(realm) ~= "string" or realm == "" then realm = PlayerRealm() end
        UpsertPlayer(db, {
            key = name .. "-" .. realm, -- same key format as in Record()
            name = name,
            realm = realm,
            source = "chat",
            silent = true, -- don't announce chat names in chat even with db.announce
        })
    end, event, ...)  -- varargs outward: the lambda is vararg (see comment above)
    if not okP then DbgErr("chat", errP) end
end)

-- ── Чистка старых записей (по желанию владельца) ───────────────────────────
-- ПО УМОЛЧАНИЮ ВЫКЛЮЧЕНА и ничего не удаляет, пока не включена командой.
--
-- Зачем нужна: файл растёт с каждой встречей. Замер 19.11.2026 на живом файле
-- (57 284 записи, 18.4 МБ в players): приток 1659 своих + 3271 peer в день,
-- то есть ~1.6 МБ/день. Без чистки 48-мегабайтный лимит сайта упирается
-- примерно за 19 дней.
--
-- Что здесь НЕ удаляется ни при каких настройках:
--   * мир (world: торговцы, уловы) и learn — справочники, они малы и
--     накапливаются по смыслу;
--   * журнал персонажа (journal) — своя история игры;
--   * debug — диагностика, её чистят отдельно и вручную.
--
-- Правило простое и по времени наблюдения: запись удаляется, только если её
-- последнее наблюдение старше N дней. Крон на хосте выгружает файл каждые
-- 30 минут, поэтому «старше N дней» при N >= 3 гарантированно означает
-- «давно уехало на сайт» — локальная копия там уже не единственная.
--
-- ⚠️ Обратная сторона, которую надо знать: peer-записи НЕ пересылаются
-- повторно. Если сайт потеряет данные, восстановить их из старого файла
-- нельзя — только собрать заново игрой.
function NspPrune(db, retainDays, now)
    if not db or type(db.players) ~= "table" then return 0, 0 end
    if type(retainDays) ~= "number" or retainDays <= 0 then return 0, 0 end
    now = now or time()
    local cutoff = now - retainDays * 86400
    local removed, kept = 0, 0
    local dead = {}
    for key, p in pairs(db.players) do
        if type(p) ~= "table" then
            dead[#dead + 1] = key
            removed = removed + 1
        else
            -- время последнего наблюдения: своя встреча или пакет канала
            local seen = tonumber(p.lastSeen) or 0
            local peer = tonumber(p.peerAt) or 0
            if peer > seen then seen = peer end
            local first = tonumber(p.firstSeen) or 0
            if seen <= 0 then seen = first end
            if seen > 0 and seen < cutoff then
                dead[#dead + 1] = key
                removed = removed + 1
            else
                kept = kept + 1
            end
        end
    end
    for _, key in ipairs(dead) do db.players[key] = nil end
    -- Буфер окна держит ссылки на записи: после массового удаления его надо
    -- перестроить, иначе окно показывало бы удалённых (26.11.2026).
    if removed > 0 and NspRecentInvalidate then NspRecentInvalidate() end
    -- кольцо экипировки ссылается на ключи игроков: подчищаем висячие ссылки,
    -- иначе gearRing копит ключи удалённых записей
    if type(db.gearRing) == "table" then
        local alive = {}
        for _, key in ipairs(db.gearRing) do
            if db.players[key] then alive[#alive + 1] = key end
        end
        db.gearRing = alive
    end
    db.debug = db.debug or {}
    db.debug.pruned = (db.debug.pruned or 0) + removed
    db.debug.prunedAt = now
    -- Счётчик записей обязан пережить удаление (30.11.2026): по нему решается,
    -- вставлять ли новую запись или сначала вытеснить старые.
    db.nPlayers = kept
    return removed, kept
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
frame:RegisterEvent("PLAYER_TARGET_CHANGED")
frame:RegisterEvent("PLAYER_FOCUS_CHANGED")
frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:RegisterEvent("GUILD_ROSTER_UPDATE")
frame:RegisterEvent("WHO_LIST_UPDATE")
frame:RegisterEvent("UI_ERROR_MESSAGE")
frame:RegisterEvent("UI_INFO_MESSAGE")
frame:RegisterEvent("CHAT_MSG_SYSTEM")
frame:RegisterEvent("HARDCORE_DEATHS")
frame:RegisterEvent("ADDON_ACTION_BLOCKED")
frame:RegisterEvent("ADDON_ACTION_FORBIDDEN")
frame:RegisterEvent("MACRO_ACTION_BLOCKED")
frame:RegisterEvent("MACRO_ACTION_FORBIDDEN")
frame:RegisterEvent("LUA_WARNING")
-- этап 0 сбора данных мира: окна торговца и улова (обработчики выходят сразу,
-- если проба не включена — регистрация ничего не стоит)
frame:RegisterEvent("MERCHANT_SHOW")
frame:RegisterEvent("LOOT_OPENED")
-- Источники предметов: окно профессии даёт пары «предмет-рецепт», лута —
-- «предмет-источник». Без этих событий в карточке нечего показать.
frame:RegisterEvent("TRADE_SKILL_SHOW")
frame:RegisterEvent("TRADE_SKILL_LIST_UPDATE")
-- Journal (1.5.7): session boundaries, zones, level-ups, deaths
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("PLAYER_LEVEL_UP")
frame:RegisterEvent("PLAYER_DEAD")

frame:SetScript("OnEvent", function(self, event, arg1, arg2, arg3)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON_NAME then
            -- GetDB сам приводит записи к позиционной схеме (до миграции имён)
            local db = GetDB()
            -- Retention on load. Чистим сразу после загрузки базы: тогда в
            -- SavedVariables при выходе не уедет старый хвост, и следующая
            -- сессия стартует с меньшей базой. Память ТЕКУЩЕЙ сессии это почти
            -- не уменьшает (Lua не возвращает hash-часть таблицы при удалении
            -- ключей) — размер ограничивается для последующих загрузок.
            do
                local days = tonumber(db.retainDays) or 0
                if days > 0 then
                    local okP, removed = pcall(NspPrune, db, days)
                    if okP and removed and removed > 0 then
                        D(("prune: удалено старых записей при входе: %d (старше %d дн.)"):format(removed, days))
                    end
                end
                -- Потолок записей при входе (30.11.2026): старая база могла быть
                -- больше REC_CAP, и без этой проверки файл оставался бы в опасной
                -- зоне до первой новой встречи. Здесь же пересчитываем nPlayers —
                -- это единственный полный проход по базе за сессию.
                local n = 0
                for _ in pairs(db.players) do n = n + 1 end
                db.nPlayers = n
                if n > NSP_CONST.REC_CAP then
                    local okE, dropped, left = pcall(NspEvict, db, NSP_CONST.REC_CAP)
                    if okE and (dropped or 0) > 0 then
                        D((L("UI_EVICT")):format(dropped, left or 0, NSP_CONST.REC_CAP))
                    end
                end
            end
            -- Списки каналов клиента («Чаты» / «Параметры → Каналы»): ставим
            -- перехват сразу, если UI уже загружен (иначе — на PLAYER_LOGIN).
            pcall(NspInstallChatMenuHooks)
        end
    elseif event == "ADDON_LOADED" and arg1 == "NearbySpy_Data" then
        -- Снимок сайта принёс карту «id мира -> имя мира» (30.11.2026). Аддон
        -- данных грузится ПОЗЖЕ нас (имена сортируются так, что короткое идёт
        -- первым), поэтому первая попытка автоопределения на входе карты ещё не
        -- видит, а NSP_REALM_AUTO уже запомнил неудачу. Сбрасываем кэш и
        -- пробуем снова — иначе мир не появился бы до следующего /reload.
        NSP_REALM_AUTO = nil
        local okD, db = pcall(GetDB)
        if okD and type(db) == "table" then
            local name = NspRealmFromSnapshot()
            if name and (db.realm == nil or db.realm == "" or db.realm == "?") then
                pcall(NspSetRealm, db, name)
                db.debug = db.debug or {}
                db.debug.realmFromSnapshot = name
            end
        end
    elseif event == "PLAYER_LOGIN" then
        -- Списки каналов клиента: перехват ставим, когда интерфейс уже поднят.
        pcall(NspInstallChatMenuHooks)
        local db = GetDB()
        -- Счётчики блокировок ЗА СЕССИЮ (26.11.2026). Накопительные (peerGate,
        -- blocked) живут в SavedVariables годами и на вопрос «проблема сейчас
        -- или это остаток» не отвечают: в живом файле стояло peerGate=694, из
        -- них 437 приросли на старом коде, а сессия после починки дала ровно 0 —
        -- по одному числу это было не видно. Обнуляем ровно на входе; /reload
        -- тоже пересоздаёт сессию, поэтому цифра всегда «с этого входа».
        db.debug = db.debug or {}
        db.debug.gateSession = 0
        db.debug.blockedSession = 0
        -- Замеры окна — ЗА СЕССИЮ (08.12.2026): максимумы прошлых сессий жили в
        -- SV и после оптимизации показывали старые «до», выдавая себя за текущие.
        for _, k in ipairs({ "winMs", "winMsMax", "winN", "winSum", "winSlow",
            "winListMs", "winTabMs", "winListN", "winShown", "winFilter" }) do
            db.debug[k] = nil
        end
        -- Свой id мира (30.11.2026). Хранится в базе, чтобы выгрузка на сайт
        -- могла отправить АВТОРИТЕТНУЮ пару «id + мир»: только сам клиент знает
        -- свой мир, из чужих наблюдений он не выводится (realm в чужой записи —
        -- мир наблюдателя). По этой паре сайт наполняет карту для всех.
        do
            local sid = (type(NspMyRealmId) == "function") and NspMyRealmId() or nil
            if sid and db.mySid ~= sid then db.mySid = sid end
        end
        -- Публикация «id мира ; имя мира» (30.11.2026). Соседи по кластеру
        -- получают свой мир от нас, даже если их клиент имя не отдаёт: id мира
        -- есть в каждом GUID, и его достаточно для сопоставления. Повторяем раз
        -- в 5 минут — мир может определиться позже входа.
        pcall(NspPublishRealmSid, db, true)
        -- Публикация себя (30.11.2026): данные о тех, у кого аддон установлен,
        -- собираются даже без личной встречи. Порядок важен — сперва мир
        -- (NspPublishRealmSid восстанавливает его из кэша), иначе NspSelfData
        -- вернёт nil без мира и публикация не состоится.
        pcall(NspPublishSelf, db, true)
        if not NSP_SELF_TICKER and type(C_Timer) == "table"
            and type(C_Timer.NewTicker) == "function" then
            NSP_SELF_TICKER = true
            pcall(C_Timer.NewTicker, NSP_SELF_GAP, function()
                local okD, d = pcall(GetDB)
                if okD and type(d) == "table" then pcall(NspPublishSelf, d) end
            end)
        end
        if not NSP_SID_TICKER and type(C_Timer) == "table"
            and type(C_Timer.NewTicker) == "function" then
            NSP_SID_TICKER = true
            -- Шаг = NSP_SID_RETRY: функция сама решает, пора ли повторять.
            -- Раньше тикер шёл раз в 300 с, и в коротком заходе пара не уходила.
            pcall(C_Timer.NewTicker, NSP_SID_RETRY, function()
                local okD, d = pcall(GetDB)
                if okD and type(d) == "table" then pcall(NspPublishRealmSid, d) end
            end)
        end
        -- Мир игрока (30.11.2026): одна строка, если он так и не определился.
        -- GetRealmName() в Forever пуст, поэтому без этой строки игрок никогда не
        -- узнает, что мир можно назвать руками, а записи будут копиться с "?"
        -- (пир не видит, с какого мы мира, сайт не привяжет нас к миру).
        if not (type(db.realm) == "string" and db.realm ~= "") then
            local known = NspKnownRealms()
            P(#known > 0 and "realm: unknown (/nspy realm)" or "realm: unknown")
        end
        EnsureNameplates(db)
        ScheduleTick()
        -- Вкладка в меню модификаций (Settings → AddOns → NearbySpy). Регистрация
        -- здесь, а не в ADDON_LOADED: панель клиента к этому моменту уже создана,
        -- а рамки настроек ещё не нужны. Неудача не должна ломать вход — команда
        -- /nspy settings в этом случае откроет собственное окно аддона.
        local okOpt, registered = pcall(NspRegisterOptions)
        if not okOpt then DbgErr("optionsRegister", registered) end
        -- Passive inspector: same injection pattern (no UI, runs on encounters)
        if type(NSP_INSPECT) == "table" then
            NSP_INSPECT.P, NSP_INSPECT.GetDB, NSP_INSPECT.DbgErr = P, GetDB, DbgErr
            NSP_INSPECT.Dbg = D
            -- Хук наружу: инспект отдаёт снапшот в peer-канал (экипировка +
            -- билд), сам он про протокол и очереди ничего не знает.
            NSP_INSPECT.QueuePeerGear = PeerQueueGear
            -- counters are per session (see J.Start): /nspy gear then answers
            -- "how did it go today", not "since installation"
            local okS, errS = pcall(NSP_INSPECT.Start)
            if not okS then DbgErr("inspectStart", errS) end
        end
        -- Item name collector: separate chunk behind NSP_ITEMS (same reason as
        -- the others — the main chunk is at the Lua 5.1 locals ceiling)
        if type(NSP_ITEMS) == "table" then
            NSP_ITEMS.P, NSP_ITEMS.GetDB = P, GetDB
        end
        -- Player card (separate chunk): it cannot see this file's locals, so the
        -- helpers it needs are injected here — same pattern as NSP_INSPECT.
        if type(NSP_CARD) == "table" then
            NSP_CARD.L, NSP_CARD.GetDB = L, GetDB
            NSP_CARD.ClassColor, NSP_CARD.ClassName = ClassColorRGB, ClassDisplayName
            -- Иконки строк избранного — те же, что в списке игроков (08.12.2026):
            -- рисуются родными текстурами клиента по классу и фракции.
            NSP_CARD.ClassIcon, NSP_CARD.FactionIcon = TacticalClassIcon, TacticalFactionIcon
            NSP_CARD.ZoneDisplay, NSP_CARD.Dbg = ZoneDisplay, D
            if type(NSP_INSPECT) == "table" then NSP_CARD.FindUnit = NSP_INSPECT.FindUnit end
        end
        -- Journal (1.5.7): open (or recover) this character's session. P and L
        -- are injected because the journal chunk cannot see this file's locals.
        if NSP_JOURNAL then
            NSP_JOURNAL.P, NSP_JOURNAL.L = P, L
            local okJ, errJ = pcall(NSP_JOURNAL.Login, db, PlayerZone(), PlayerZoneId())
            if not okJ then DbgErr("journalLogin", errJ) end
        end
        if db.peerEnabled then
            local ok, err = pcall(JoinPeerChannel)
            if not ok then DbgErr("peerJoin", err) end
            -- Префикс аддон-сообщений: без регистрации приём CHAT_MSG_ADDON по
            -- нему не придёт ВООБЩЕ. Результат в SV (db.debug.prefix), иначе
            -- «тишина» не отличить от «префикс не зарегистрировался».
            local okP, errP = pcall(PeerRegisterPrefix, db)
            if not okP then DbgErr("peerPrefix", errP) end
            -- Слив очереди по таймеру (26.11.2026): аддон-сообщение не требует
            -- hardware-события, поэтому очередь больше не ждёт клика по миру.
            local okT, errT = pcall(PeerStartTimer)
            if not okT then DbgErr("peerTimer", errT) end
            pcall(PeerLogChannel, "join")
            -- channels may not be ready at PLAYER_LOGIN (GetChannelName = nil):
            -- one retry after 30s if the channel is still not up
            if C_Timer and C_Timer.After then
                C_Timer.After(30, function()
                    if not GetDB().peerEnabled then return end
                    local ch = GetChannelName(PeerChannelName())
                    if not ch or ch == 0 then
                        local okR, errR = pcall(JoinPeerChannel)
                        if not okR then DbgErr("peerJoinRetry", errR) end
                    end
                    pcall(PeerLogChannel, "join retry")
                end)
            end
        end
        do
            local ok, err = pcall(BuildMinimapButton)
            if not ok then DbgErr("minimap", err) end
        end
        D(L("STARTUP"):format(CountPlayers()))
        RequestGuildRoster()
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local db = GetDB()
        db.debug.addedEvents = (db.debug.addedEvents or 0) + 1
        local okE, errE = pcall(Record, arg1)
        if not okE then DbgErr("nameplate", errE) end
    elseif event == "PLAYER_TARGET_CHANGED" then
        local okE, errE = pcall(Record, "target")
        if not okE then DbgErr("target", errE) end
    elseif event == "PLAYER_FOCUS_CHANGED" then
        local okE, errE = pcall(Record, "focus")
        if not okE then DbgErr("focus", errE) end
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        local okE, errE = pcall(Record, "mouseover")
        if not okE then DbgErr("mouseover", errE) end
    elseif event == "GROUP_ROSTER_UPDATE" then
        local okE, errE = pcall(RecordGroup)
        if not okE then DbgErr("group", errE) end
    elseif event == "GUILD_ROSTER_UPDATE" then
        local okE, errE = pcall(RecordGuild)
        if not okE then DbgErr("guild", errE) end
    elseif event == "WHO_LIST_UPDATE" then
        local okE, errE = pcall(HandleWhoList)
        if not okE then DbgErr("who", errE) end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if NSP_JOURNAL then
            local okJ, errJ = pcall(NSP_JOURNAL.Zone, GetDB(), PlayerZone(), PlayerZoneId())
            if not okJ then DbgErr("journalZone", errJ) end
        end
        -- Смена зоны — повод сообщить о себе (30.11.2026): запись у получателя
        -- несёт зону, и без этого она оставалась бы с зоной входа в мир.
        -- Троттлинг внутри NspPublishSelf, отдельный force здесь не нужен.
        do
            local okD, db = pcall(GetDB)
            if okD and type(db) == "table" and type(NspPublishSelf) == "function" then
                pcall(NspPublishSelf, db)
            end
        end
    elseif event == "PLAYER_LEVEL_UP" then
        if NSP_JOURNAL then
            local okJ, errJ = pcall(NSP_JOURNAL.LevelUp, GetDB(), arg1)
            if not okJ then DbgErr("journalLevel", errJ) end
        end
        -- Новый уровень (30.11.2026): force, потому что это заметное изменение,
        -- и получатель должен увидеть его сразу, а не через полчаса.
        do
            local okD, db = pcall(GetDB)
            if okD and type(db) == "table" and type(NspPublishSelf) == "function" then
                pcall(NspPublishSelf, db, true)
            end
        end
    elseif event == "PLAYER_DEAD" then
        if NSP_JOURNAL then
            local okJ, errJ = pcall(NSP_JOURNAL.Died, GetDB())
            if not okJ then DbgErr("journalDeath", errJ) end
        end
    elseif event == "PLAYER_LOGOUT" then
        -- Чистка старых записей: срок берётся из SavedVariables (умолчание —
        -- NSP_CONST.RETAIN_DAYS), 0 = чистка выключена командой /nspy retain off.
        do
            local dbL = GetDB()
            local days = tonumber(dbL.retainDays)
            if days and days > 0 then
                local okP, removed = pcall(NspPrune, dbL, days)
                if okP and removed and removed > 0 then
                    D(("prune: удалено старых записей: %d (старше %d дн.)"):format(removed, days))
                end
            end
        end
        -- SavedVariables are written right after this event, so the session is
        -- finalised here (/reload fires it too).
        if NSP_JOURNAL then
            local okJ, errJ = pcall(NSP_JOURNAL.Logout, GetDB())
            if not okJ then DbgErr("journalLogout", errJ) end
        end
    elseif event == "UI_ERROR_MESSAGE" then
        -- server throttles /who — the event signature varies: (msg) or (errorType, msg)
        local okE, errE = pcall(function()
            local sm = type(arg2) == "string" and arg2 or arg1
            LogSysMsg("err", sm)
            if not CheckWhoThrottle(arg2) then CheckWhoThrottle(arg1) end
        end)
        if not okE then DbgErr("sysmsg", errE) end
    elseif event == "UI_INFO_MESSAGE" then
        local okE, errE = pcall(function()
            local sm = type(arg2) == "string" and arg2 or arg1
            LogSysMsg("info", sm)
            if not CheckWhoThrottle(arg2) then CheckWhoThrottle(arg1) end
        end)
        if not okE then DbgErr("sysmsg", errE) end
    elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN"
        or event == "MACRO_ACTION_BLOCKED" or event == "MACRO_ACTION_FORBIDDEN" then
        -- client guard gate (70291+): arg1 = addon, arg2 = function
        local addon, func = tostring(arg1), tostring(arg2)
        D(("BLOCKED[%s]: %s → %s"):format(event, addon, func))
        -- Только свои блокировки идут в blocked/blockedAt: общий счётчик смешивал
        -- нас с чужими аддонами и не отвечал ни на один вопрос (см. NspNoteBlock).
        local dbB = GetDB()
        if NspNoteBlock(dbB, addon, func, time(), event) then
            D(("client blocked our call: %s (%s)"):format(func, event))
            -- Интерфейсная ошибка «Interface action failed because of an AddOn»
            -- — это и есть попап ADDON_ACTION_BLOCKED/FORBIDDEN. Он всплывает на
            -- отправке в канал (гейт требует hardware-событие), а мы этот вызов
            -- пробуем сами и отказ уже учли в db.debug.blocked/peerGate —
            -- беспокоить игрока нечем. Гасим попап и НЕ трогаем чужие: если
            -- заблокировали другой аддон, его диалог не наше дело.
            -- pcall: в кастомном клиенте попапа может не быть вовсе.
            if StaticPopup_Hide then
                pcall(StaticPopup_Hide, "ADDON_ACTION_BLOCKED")
                pcall(StaticPopup_Hide, "ADDON_ACTION_FORBIDDEN")
                -- Близзард показывает попап по тому же событию и может сделать это
                -- ПОСЛЕ нас: повторяем хайд на следующем кадре, иначе диалог
                -- остаётся на экране и жалоба возвращается.
                if C_Timer and C_Timer.After then
                    -- Близзард показывает попап по тому же событию и может сделать
                    -- это ПОЗЖЕ нас: повторяем хайд. Владелец поймал попап именно
                    -- на отправке /who из чата (07.12.2026).
                    for _, delay in ipairs({ 0, 0.2, 1 }) do
                        C_Timer.After(delay, function()
                            pcall(StaticPopup_Hide, "ADDON_ACTION_BLOCKED")
                            pcall(StaticPopup_Hide, "ADDON_ACTION_FORBIDDEN")
                        end)
                    end
                end
            end
        elseif addon == "UNKNOWN()" or addon == "" or addon == "nil" then
            -- ⚠️ Клиент НЕ ВСЕГДА называет виновника: в живом SV 315 блокировок
            -- пришли как `blocked["UNKNOWN()"]`, то есть arg1 = "UNKNOWN()".
            -- Такая запись не содержит имени аддона, NspNoteBlock относит её к
            -- чужим, и попап НЕ гасится — игрок видит «ошибку интерфейса»,
            -- которую мы же и вызвали. Атрибуция по времени: если наш вызов
            -- отправки был в пределах секунды, это почти наверняка мы (так же
            -- рассуждает NspNoteSendRet). Чужие блокировки без имени не трогаем,
            -- только когда рядом нет нашей отправки.
            local at = type(dbB.debug) == "table" and tonumber(dbB.debug.sendRetAt)
            if at and (time() - at) <= 1 and StaticPopup_Hide then
                D("client blocked an unnamed call right after our send — popup suppressed")
                pcall(StaticPopup_Hide, "ADDON_ACTION_BLOCKED")
                pcall(StaticPopup_Hide, "ADDON_ACTION_FORBIDDEN")
                if C_Timer and C_Timer.After then
                    -- Близзард показывает попап по тому же событию и может сделать
                    -- это ПОЗЖЕ нас: повторяем хайд. Владелец поймал попап именно
                    -- на отправке /who из чата (07.12.2026).
                    for _, delay in ipairs({ 0, 0.2, 1 }) do
                        C_Timer.After(delay, function()
                            pcall(StaticPopup_Hide, "ADDON_ACTION_BLOCKED")
                            pcall(StaticPopup_Hide, "ADDON_ACTION_FORBIDDEN")
                        end)
                    end
                end
            end
        end
    elseif event == "LUA_WARNING" then
        D(("LUA_WARNING: %s | %s"):format(tostring(arg1), tostring(arg2)))
    elseif event == "HARDCORE_DEATHS" then
        local okE, errE = pcall(RecordHardcoreDeath, arg1)
        if not okE then DbgErr("hardcoreDeaths", errE) end
    elseif event == "MERCHANT_SHOW" then
        local okC, errC = pcall(WR.CollectVendor)
        if not okC then DbgErr("vendor", errC) end
    elseif event == "LOOT_OPENED" then
        local okC, errC = pcall(WR.CollectFishing)
        if not okC then DbgErr("fishing", errC) end
        -- Не рыбалка: пишем «с кого падает». Отдельным pcall, чтобы отказ одного
        -- сборщика не убивал другой.
        local okL, errL = pcall(WR.CollectLoot)
        if not okL then DbgErr("loot", errL) end
    elseif event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_LIST_UPDATE" then
        local okR, errR = pcall(WR.ScanRecipes)
        if not okR then DbgErr("recipes", errR) end
    elseif event == "CHAT_MSG_SYSTEM" then
        -- custom server messages ("Интересная операция…") arrive via system chat
        local okE, errE = pcall(function()
            LogSysMsg("sys", arg1)
            CheckWhoThrottle(arg1)
        end)
        if not okE then DbgErr("sysmsg", errE) end
    end
end)
