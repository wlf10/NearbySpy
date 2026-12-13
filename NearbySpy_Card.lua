--[[ NearbySpy — карточка игрока (NSP_CARD).

Зачем отдельный файл: главный чанк NearbySpy.lua стоит у потолка Lua 5.1 в 200
top-level locals, и новая фича, объявленная там, ломает загрузку аддона целиком.
Здесь своё пространство за глобалом NSP_CARD; из главного файла приходят только
инъекции (L, GetDB, ClassColor, ClassName, ZoneDisplay) и вызовы через pcall.

Что показывает: имя цветом класса, класс/уровень/фракцию, расу и мир, зону,
время первой и последней встречи, число встреч и источник, снимок экипировки
(ilvl + вещи иконками) и наличие import-строки билда.

Данные берутся ТОЛЬКО из записи игрока (позиционная схема NSP_REC): клиентских
запросов по чужому игроку здесь нет, поэтому карточка работает и для записи,
пришедшей по каналу обмена от другого клиента.
]]

NSP_CARD = {}

local CARD = NSP_CARD

-- Раскладка «как в клиенте»: игрок в центре, вещи колонками по бокам.
-- Порядок слотов — как у настоящей рамки персонажа: слева голова..кисти,
-- справа спина, кольца, аксессуары, оружие, гербовая накидка.
-- Слева — сам игрок (3D-модель) в окружении своих вещей, справа — колонка
-- описания. Так просил владелец: «слева игрок с вещами, справа в столбец
-- описание его».
local W, H = 780, 450
-- Пустой слот в клиенте рисует бледный силуэт типа предмета. Текстуру отдаёт
-- САМ клиент: GetInventorySlotInfo(<ИМЯ СЛОТА>) вторым возвратом. Имена и способ
-- сняты с Mastercraft, который работает на этом же клиенте.
-- Фолбэк — файл `Interface\PaperDoll\UI-PaperDoll-Slot-<Тип>` (он есть в
-- билде: так его строит и сам клиент, и Details).
local SLOT_NAME = {
    [1] = "HEADSLOT", [2] = "NECKSLOT", [3] = "SHOULDERSLOT", [4] = "SHIRTSLOT",
    [5] = "CHESTSLOT", [6] = "WAISTSLOT", [7] = "LEGSSLOT", [8] = "FEETSLOT",
    [9] = "WRISTSLOT", [10] = "HANDSSLOT", [11] = "FINGER0SLOT", [12] = "FINGER1SLOT",
    [13] = "TRINKET0SLOT", [14] = "TRINKET1SLOT", [15] = "BACKSLOT",
    [16] = "MAINHANDSLOT", [17] = "SECONDARYHANDSLOT", [18] = "RANGEDSLOT",
    [19] = "TABARDSLOT",
}
local SLOT_SUFFIX = {
    [1] = "Head", [2] = "Neck", [3] = "Shoulder", [4] = "Shirt", [5] = "Chest",
    [6] = "Waist", [7] = "Legs", [8] = "Feet", [9] = "Wrist", [10] = "Hands",
    [11] = "Finger", [12] = "Finger", [13] = "Trinket", [14] = "Trinket",
    [15] = "Back", [16] = "MainHand", [17] = "SecondaryHand", [18] = "Ranged",
    [19] = "Tabard",
}

function CARD.EmptySlotTexture(slot)
    local name = SLOT_NAME[slot]
    if name and type(GetInventorySlotInfo) == "function" then
        local ok, _id, tex = pcall(GetInventorySlotInfo, name)
        if ok and type(tex) == "string" and tex ~= "" then return tex end
    end
    local suffix = SLOT_SUFFIX[slot]
    if suffix then return "Interface\\PaperDoll\\UI-PaperDoll-Slot-" .. suffix end
    return nil
end

local CELL = 38              -- ячейка слота: как кнопка слота в клиенте
local CELL_STEP = 40         -- шаг колонки (ячейка + 2px зазор)
local ICON = 32              -- иконка внутри ячейки (ячейка 38 → рамка 3px)
local LEFT_X = 12            -- левая колонка слотов
local MODEL_X, MODEL_W = 62, 300   -- 3D-модель между колонками слотов
local MODEL_H = 320
local RIGHT_X = 374          -- правая колонка слотов
local DESC_X, DESC_W = 436, 330    -- колонка описания справа
-- Отступы от верхней кромки врезки. Владелец дважды просил опустить блоки:
-- на нуле они наезжали на рамку окна и заголовок.
local CELL_TOP = -38          -- первая ячейка слотов
local MODEL_TOP = -26         -- 3D-модель
local DESC_TOP = -46          -- первая строка описания
local ROW_H = CELL_STEP
-- Сетка как в окне персонажа клиента (по скриншотам владельца): 8 ячеек
-- слева, 8 справа и 3 внизу — оружие в руках и дальний бой.
local LEFT_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 4 }        -- голова, шея, плечи, грудь, пояс, ноги, ступни, рубаха
local RIGHT_SLOTS = { 9, 10, 15, 11, 12, 13, 14, 19 } -- запястья, кисти, спина, кольца, аксессуары, накидка
local BOTTOM_SLOTS = { 16, 17, 18 }                   -- правая рука, левая рука, дальний бой
local ALL_SLOTS = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19 }
local MAX_SRC = 3            -- сколько строк источника показывать
local FAV_LIST_MAX = 9       -- строк на раздел в окне «Избранное»

local win, content
local rowIcon, rowBtn = {}, {}   -- ячейки слотов: иконка и кнопка
local model3d                    -- DressUpModel: TryOn есть только у него
local line                       -- FontString'ы карточки по ключам
local shownRec
local favItemRows                -- строки предметов в окне избранного (пул)
local lastCloseAt = 0            -- время последнего закрытия (дебаунс)

local function L(key)
    if type(CARD.L) == "function" then
        local ok, v = pcall(CARD.L, key)
        if ok and type(v) == "string" and v ~= "" then return v end
    end
    return key
end

-- DB до избранного: функции избранного зовут его без аргумента, а Lua видит
-- только то, что объявлено ВЫШЕ — иначе вызов уходил в глобал и падал.
local function DB()
    if type(CARD.GetDB) == "function" then
        local ok, db = pcall(CARD.GetDB)
        if ok and type(db) == "table" then return db end
    end
    return nil
end

-- ── Избранное ───────────────────────────────────────────────────────────────
-- Живёт в SavedVariables: db.fav.p — игроки (ключ имя-мир), db.fav.i — предметы
-- (ключ — id). Структуру создаёт FavTable, чтобы старые базы не ломались.
local function FavTable(db, create)
    if type(db) ~= "table" then return nil end
    if type(db.fav) ~= "table" then
        if not create then return nil end
        db.fav = {}
    end
    if type(db.fav.p) ~= "table" then
        if not create then return nil end
        db.fav.p = {}
    end
    if type(db.fav.i) ~= "table" then
        if not create then return nil end
        db.fav.i = {}
    end
    return db.fav
end

-- Ключ игрока: имя-мир. Мир «?» и пустой отбрасываются — иначе один и тот же
-- человек попадал бы в избранное двумя разными записями.
function CARD.PlayerKey(rec)
    if type(rec) ~= "table" then return nil end
    local name = tostring(rec.name or "")
    if name == "" then return nil end
    local realm = rec.realm
    if type(realm) ~= "string" or realm == "" or realm == "?" then return name end
    return name .. "-" .. realm
end

-- Поиск записи по имени без учёта регистра (мир из чата неизвестен).
-- Возвращает самую свежую запись и число совпадений.
local function FindByName(db, name)
    local want = tostring(name or ""):lower()
    if want == "" or type(db) ~= "table" or type(db.players) ~= "table" then return nil, 0 end
    local found, n = nil, 0
    for _, rec in pairs(db.players) do
        if type(rec) == "table" and type(rec.name) == "string" and rec.name:lower() == want then
            n = n + 1
            if not found or (tonumber(rec.lastSeen) or 0) > (tonumber(found.lastSeen) or 0) then found = rec end
        end
    end
    return found, n
end

-- Добавить в избранное ПО ИМЕНИ: из чата мир не известен, поэтому если запись
-- уже есть — берём её ключ (имя-мир), иначе кладём ключ-имя и в списке такая
-- строка честно помечается «не встречался».
function CARD.AddFavName(db, name)
    db = db or DB()
    local fav = FavTable(db, true)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if not fav or name == "" then return false, "name" end
    local rec = FindByName(db, name)
    local key = rec and CARD.PlayerKey(rec) or name
    if not key or key == "" then return false, "name" end
    if fav.p[key] ~= nil then return true, "already", key end
    fav.p[key] = time and time() or 0
    return true, "added", key
end

function CARD.IsFavPlayer(db, rec)
    local fav = FavTable(db or DB(), false)
    local key = CARD.PlayerKey(rec)
    if not (fav and key) then return false end
    if fav.p[key] ~= nil then return true end
    -- в избранное могли добавить по имени, когда мир был неизвестен
    local name = type(rec) == "table" and tostring(rec.name or "") or ""
    return name ~= "" and fav.p[name] ~= nil
end

-- CARD.RemoveFavKey(db, key, kind) — убрать запись избранного по её ключу.
-- Нужен для крестика в окне избранного (08.12.2026): там клик по строке больше
-- не удаляет, удаление стало явным действием. kind: "p" (игроки) или "i" (вещи).
function CARD.RemoveFavKey(db, key, kind)
    if key == nil then return false end
    local fav = FavTable(db or DB(), false)
    if not fav then return false end
    local bucket = (kind == "i") and fav.i or fav.p
    if type(bucket) ~= "table" then return false end
    if bucket[key] == nil then return false end
    bucket[key] = nil
    return true
end

function CARD.ToggleFavPlayer(db, rec)
    local fav = FavTable(db or DB(), true)
    local key = CARD.PlayerKey(rec)
    if not fav or not key then return false end
    local name = type(rec) == "table" and tostring(rec.name or "") or ""
    if fav.p[key] ~= nil or (name ~= "" and fav.p[name] ~= nil) then
        fav.p[key] = nil
        if name ~= "" then fav.p[name] = nil end
        return false
    end
    fav.p[key] = time and time() or 0
    return true
end

function CARD.IsFavItem(db, id)
    local fav = FavTable(db or DB(), false)
    id = tonumber(id)
    return (fav and id and fav.i[id] ~= nil) and true or false
end

function CARD.ToggleFavItem(db, id, link)
    local fav = FavTable(db or DB(), true)
    id = tonumber(id)
    if not fav or not id then return false end
    if fav.i[id] then
        fav.i[id] = nil
        -- ссылка живёт рядом: без удаления она осталась бы мусором в SV
        if type(fav.il) == "table" then fav.il[id] = nil end
        return false
    end
    fav.i[id] = time and time() or 0
    -- Ссылка экземпляра (суффикс/зачарование) — чтобы подсказка в «Избранном»
    -- показывала статы надетой вещи, а не базового предмета.
    if type(link) == "string" and link ~= "" then
        if type(fav.il) ~= "table" then fav.il = {} end
        fav.il[id] = link
    end
    return true
end

-- ── Источники предмета ──────────────────────────────────────────────────────
-- Три слоя, все собраны САМИМ аддоном (серверных таблиц лута в клиенте нет):
--   db.world.vendors — торговцы, у которых игрок открывал окно (WR.CollectVendor);
--   db.world.drops   — с кого падало при луте (WR.CollectLoot);
--   db.world.crafts  — рецепты из открытого окна профессии (WR.ScanRecipes).
-- Чего нет — того нет: карточка пишет «источник пока неизвестен», а не гадает.
local function VendorLines(world, id, out)
    local vendors = type(world) == "table" and world.vendors or nil
    if type(vendors) ~= "table" then return end
    local n = 0
    for _, v in pairs(vendors) do
        if type(v) == "table" and type(v.items) == "table" and v.items[id] then
            local npc = (type(v.n) == "string" and v.n ~= "" and v.n) or "?"
            local zn = type(v.zn) == "string" and v.zn ~= "" and v.zn or nil
            out[#out + 1] = L("SRC_SOLD") .. ": " .. npc .. (zn and (" (" .. zn .. ")") or "")
            n = n + 1
            if n >= 2 then return end
        end
    end
end

local function DropLines(world, id, out)
    local drops = type(world) == "table" and world.drops or nil
    local d = type(drops) == "table" and drops[id] or nil
    -- Структура записи: { n = { [источник] = счётчик }, zn = зона, last = время }.
    -- Счётчики лежат В ПОДТАБЛИЦЕ: в прошлой форме метаданные (zn/last) лежали
    -- рядом и «last» читался как имя источника.
    local counts = type(d) == "table" and d.n or nil
    if type(counts) ~= "table" then return end
    local n = 0
    for npc, cnt in pairs(counts) do
        if type(npc) == "string" and type(cnt) == "number" then
            out[#out + 1] = L("SRC_DROP") .. ": " .. npc .. " x" .. tostring(cnt)
            n = n + 1
            if n >= 2 then return end
        end
    end
end

local function CraftLines(world, id, out)
    local crafts = type(world) == "table" and world.crafts or nil
    local c = type(crafts) == "table" and crafts[id] or nil
    if type(c) ~= "table" then return end
    local rec = (type(c.r) == "string" and c.r ~= "" and c.r) or "?"
    local prof = type(c.prof) == "string" and c.prof ~= "" and c.prof or nil
    out[#out + 1] = L("SRC_CRAFT") .. ": " .. rec .. (prof and (" (" .. prof .. ")") or "")
end

-- Возвращает список строк-источников (может быть пустым).
function CARD.SourceLines(db, id)
    local out = {}
    id = tonumber(id)
    if not id then return out end
    local world = type(db) == "table" and db.world or nil
    CraftLines(world, id, out)
    VendorLines(world, id, out)
    DropLines(world, id, out)
    while #out > MAX_SRC do table.remove(out) end
    return out
end

-- Локализация и хелперы приходят из главного чанка инъекцией (PLAYER_LOGIN).
-- Звезда «избранное» — ТЕКСТУРОЙ, а не символом: в клиентском шрифте нет
-- глифов U+2605/U+2606, и вместо звезды рисовался квадрат (жалоба владельца).
-- Цепочка снята с Mastercraft, который работает на этом же клиенте: сначала
-- атлас аукциона, иначе файл `Interface\Common\ReputationStar`, где четыре
-- состояния лежат в квадрантах листа (он — левый верхний, выкл — правый
-- верхний).
local STAR_ATLAS_ON, STAR_ATLAS_OFF = "auctionhouse-icon-favorite", "auctionhouse-icon-favorite-off"

function CARD.StarTexture(tex, on)
    if not tex then return false end
    local atlas = on and STAR_ATLAS_ON or STAR_ATLAS_OFF
    local drawn = false
    local ct = rawget(_G, "C_Texture")
    if tex.SetAtlas and type(ct) == "table" and type(ct.GetAtlasInfo) == "function" then
        local okInfo, info = pcall(ct.GetAtlasInfo, atlas)
        if okInfo and info then
            local okSet, res = pcall(tex.SetAtlas, tex, atlas, false)
            drawn = okSet and res ~= false
        end
    end
    if not drawn then
        pcall(tex.SetTexture, tex, "Interface\\Common\\ReputationStar")
        if on then
            pcall(tex.SetTexCoord, tex, 0, 0.5, 0, 0.5)
        else
            pcall(tex.SetTexCoord, tex, 0.5, 1, 0, 0.5)
        end
    end
    if tex.SetVertexColor then pcall(tex.SetVertexColor, tex, 1, 1, 1, on and 1 or 0.6) end
    if tex.SetAlpha then pcall(tex.SetAlpha, tex, on and 1 or 0.6) end
    return true
end

local function Now()
    if type(GetTime) == "function" then
        local ok, t = pcall(GetTime)
        if ok and type(t) == "number" then return t end
    end
    return 0
end

-- Счётчики открытия/закрытия пишутся ЛИТЕРАЛЬНЫМИ ключами: тест
-- tests/test_debug_prune.py грепает `debug.<key>` по исходникам, чтобы белый
-- список prune не расходился с кодом. Динамический `db.debug[name]` он не
-- видит — и решает, что ключи в белом списке мёртвые.
local function CountOpen()
    local db = DB()
    if type(db) ~= "table" then return end
    if type(db.debug) ~= "table" then db.debug = {} end
    db.debug.cardOpens = (tonumber(db.debug.cardOpens) or 0) + 1
end

local function CountClose()
    local db = DB()
    if type(db) ~= "table" then return end
    if type(db.debug) ~= "table" then db.debug = {} end
    db.debug.cardCloses = (tonumber(db.debug.cardCloses) or 0) + 1
end

local function ClassColor(classFile)
    if type(CARD.ClassColor) == "function" then
        local ok, r, g, b = pcall(CARD.ClassColor, classFile)
        if ok then return r or 1, g or 1, b or 1 end
    end
    return 1, 1, 1
end

-- Текст карточки: свой минимальный хелпер — NewText/FontObjectFor объявлены
-- local в главном чанке и отсюда не видны.
local function NewLine(parent, big, r, g, b)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    if fs.SetFontObject and GameFontNormal then
        local obj = GameFontNormal
        if big == "small" and _G.GameFontNormalSmall then
            obj = GameFontNormalSmall
        elseif big == "large" and _G.GameFontNormalLarge then
            obj = GameFontNormalLarge
        end
        pcall(fs.SetFontObject, fs, obj)
    end
    fs:SetTextColor(r or 1, g or 1, b or 1, 1)
    fs:SetJustifyH("LEFT")
    -- Перенос по умолчанию включён: длинное имя или зона вторая строкой полезет
    -- на соседнюю подпись (в списке строк это уже ловили). Обрезаем, не переносим.
    if fs.SetWordWrap then pcall(fs.SetWordWrap, fs, false) end
    return fs
end

-- Обрезка по РЕАЛЬНОЙ ширине. Правила из reference window-row-layout: ширина
-- неизвестна (0) — текст не трогать; даже "..." не влезло — не стирать.
local function Fit(fs, text, maxWidth)
    if type(text) ~= "string" or text == "" then return text end
    if not fs or not fs.GetStringWidth then return text end
    local w = tonumber(maxWidth) or 0
    if w < 40 then return text end
    local okW, sw = pcall(fs.GetStringWidth, fs, text)
    if not okW or type(sw) ~= "number" or sw <= 0 then return text end
    if sw <= w then return text end
    local chars = {}
    for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
    for n = #chars - 1, 1, -1 do
        local cut = table.concat(chars, "", 1, n) .. "..."
        local okC, cw = pcall(fs.GetStringWidth, fs, cut)
        if okC and type(cw) == "number" and cw > 0 and cw <= w then return cut end
    end
    return text
end

-- Имя предмета: сначала словарь аддона (NearbySpy_Items), потом клиент. Ключи
-- словаря — СТРОКИ, поэтому проверяются оба варианта.
local function ItemName(db, id)
    local names = type(db) == "table" and db.itemNames or nil
    if type(names) == "table" then
        local loc = db.itemNamesLocale
        local t = (loc and names[loc]) or names[GetLocale()] or nil
        if type(t) ~= "table" then
            for _, v in pairs(names) do
                if type(v) == "table" then t = v; break end
            end
        end
        if type(t) == "table" then
            local n = t[tostring(id)] or t[id]
            if type(n) == "string" and n ~= "" then return n end
        end
    end
    local ci = rawget(_G, "C_Item")
    if ci and type(ci.GetItemNameByID) == "function" then
        local ok, n = pcall(ci.GetItemNameByID, id)
        if ok and type(n) == "string" and n ~= "" then return n end
    end
    return nil
end

-- Иконка предмета: у GetItemInfoInstant иконка ПЯТАЯ, а под pcall все возвраты
-- сдвигаются на один — отсюда шестая переменная после ok.
local function ItemTexture(id)
    local ci = rawget(_G, "C_Item")
    if ci and type(ci.GetItemInfoInstant) == "function" then
        local ok, _id, _t, _st, _inv, icon = pcall(ci.GetItemInfoInstant, id)
        if ok and (type(icon) == "number" or type(icon) == "string") and icon ~= "" then return icon end
    end
    if type(GetItemIcon) == "function" then
        local ok, icon = pcall(GetItemIcon, id)
        if ok and icon then return icon end
    end
    return nil
end

local function When(ts)
    ts = tonumber(ts) or 0
    if ts <= 0 then return "?" end
    local ok, s = pcall(date, "%d.%m.%Y %H:%M", ts)
    if ok and type(s) == "string" and s ~= "" then return s end
    return "?"
end

local function ClassLine(rec)
    local parts = {}
    local cname = rec.class
    if rec.class and rec.class ~= "" and type(CARD.ClassName) == "function" then
        local ok, n = pcall(CARD.ClassName, rec.class, rec.classLoc)
        if ok and type(n) == "string" and n ~= "" then cname = n end
    end
    if cname and cname ~= "" then parts[#parts + 1] = tostring(cname) end
    parts[#parts + 1] = L("LVL_PREFIX") .. tostring(rec.level or "?")
    if rec.faction == "Alliance" then
        parts[#parts + 1] = L("ALLIANCE")
    elseif rec.faction == "Horde" then
        parts[#parts + 1] = L("HORDE")
    end
    return table.concat(parts, "  -  ")
end

local function ZoneLine(rec)
    if type(CARD.ZoneDisplay) ~= "function" then return "" end
    local ok, z = pcall(CARD.ZoneDisplay, rec.zoneId, rec.zone)
    if not ok or type(z) ~= "string" or z == "" then return "" end
    return L("UI_ZONE") .. ": " .. z
end

-- Тултип строки вещи: имя + откуда берётся + что делает клик. Источники
-- приходят из CARD.SourceLines (свои наблюдения торговцев, лута и рецептов).
-- Тултип вещи: СНАЧАЛА родной тултип клиента по id (он сам рисует броню, урон,
-- статы, требования — свой парсер характеристик не нужен и навряд ли совпадёт
-- с игрой), а НИЖЕ наши строки: откуда берётся и что делает клик.
-- `GameTooltip:SetItemByID` в этом клиенте есть (используется Mastercraft,
-- Auctionator — 24 вызова), поэтому характеристики не выдумываются.
-- Ставит подсказку РЯДОМ с рамкой, не накрывая её: справа, если помещается на
-- экране, иначе слева; по вертикали — вниз от верхней кромки, если вниз влезает,
-- иначе вверх от нижней. Если места нет ни справа, ни слева — не двигаем вовсе
-- (лучше пусть клиент поставит у курсора, чем уедет за край наугад).
function CARD.PlaceTooltip(frame)
    if not GameTooltip or not frame then return false end
    local function num(fn)
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn, GameTooltip)
        if ok and type(v) == "number" and v > 0 then return v end
        return nil
    end
    local tw, th = num(GameTooltip.GetWidth), num(GameTooltip.GetHeight)
    if not tw or not th then return false end
    local function geo(name)
        local fn = frame[name]
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn, frame)
        if ok and type(v) == "number" then return v end
        return nil
    end
    local left, right = geo("GetLeft"), geo("GetRight")
    local top, bottom = geo("GetTop"), geo("GetBottom")
    if not left or not right or not top or not bottom then return false end
    local sw = (type(GetScreenWidth) == "function" and GetScreenWidth()) or 0
    local sh = (type(GetScreenHeight) == "function" and GetScreenHeight()) or 0
    if type(sw) ~= "number" or type(sh) ~= "number" or sw <= 0 or sh <= 0 then return false end
    local gap = 8
    local rightSide
    if right + gap + tw <= sw then
        rightSide = true
    elseif left - gap - tw >= 0 then
        rightSide = false
    else
        return false
    end
    -- вниз, если от верхней кромки есть место до низа экрана; иначе вверх
    local fitsDown = (top - th >= 0)
    local fitsUp = (bottom + th <= sh)
    local vertical = "TOP"
    if not fitsDown and fitsUp then vertical = "BOTTOM" end
    local point = vertical .. (rightSide and "LEFT" or "RIGHT")
    local rel = vertical .. (rightSide and "RIGHT" or "LEFT")
    local xOff = rightSide and gap or -gap
    if GameTooltip.ClearAllPoints then pcall(GameTooltip.ClearAllPoints, GameTooltip) end
    GameTooltip:SetPoint(point, frame, rel, xOff, 0)
    GameTooltip:Show()
    return true
end

function CARD.ShowItemTooltip(anchorFrame, db, id, retry, anchorMode, link)
    if not GameTooltip or not anchorFrame then return end
    id = tonumber(id)
    if not id then return end
    -- anchorMode: в списке избранного подсказка идёт ЗА КУРСОРОМ (08.12.2026:
    -- «показывать рядом с иконкой или рядом с мышкой, сейчас сбоку у окна»).
    -- Для слотов карточки остаётся ANCHOR_RIGHT — там подсказка должна стоять
    -- рядом с ячейкой, а не бегать за мышью.
    GameTooltip:SetOwner(anchorFrame, anchorMode or "ANCHOR_RIGHT")
    local native = false
    -- Ссылка экземпляра важнее номера: у предметов со случайным зачарованием
    -- («Базальтовое ожерелье», id 12028) базовый вид статов не имеет вообще —
    -- статы принадлежат суффиксу конкретного экземпляра. SetHyperlink рисует
    -- ровно то, что клиент показывает на надетой вещи (09.12.2026).
    if type(link) == "string" and link ~= "" and GameTooltip.SetHyperlink then
        native = pcall(GameTooltip.SetHyperlink, GameTooltip, link) and true or false
    end
    if not native and GameTooltip.SetItemByID then
        native = pcall(GameTooltip.SetItemByID, GameTooltip, id) and true or false
    end
    if not native then
        -- без родного тултипа показываем хотя бы имя, но не пустоту
        GameTooltip:AddLine(ItemName(db, id) or L("CARD_ITEM"):format(id), 1, 1, 1, true)
    end
    local src = CARD.SourceLines(db, id)
    if #src == 0 then
        GameTooltip:AddLine(L("SRC_UNKNOWN"), 0.72, 0.66, 0.52, true)
    else
        for _, text in ipairs(src) do
            GameTooltip:AddLine(text, 0.8, 0.75, 0.5, true)
        end
    end
    GameTooltip:AddLine(CARD.IsFavItem(db, id) and L("CARD_FAV_DEL") or L("CARD_FAV_ADD"), 0.5, 0.72, 0.55, true)
    GameTooltip:Show()
    -- Подсказка ставится РЯДОМ со строкой, а не поверх неё (08.12.2026: «навожу на
    -- избранную вещь, а попап её перекрывает»). У ANCHOR_CURSOR подсказка висит
    -- у курсора, а курсор — над самой строкой, поэтому она её и накрывала.
    pcall(CARD.PlaceTooltip, anchorFrame)

    -- Данные предмета приходят асинхронно: без запроса родной тултип покажет
    -- «Получение сведений о предмете» без характеристик. Ретрай ОДИН: иначе
    -- пока курсор висит на вещи, которой нет в кэше, получился бы вечный цикл.
    if not retry and not ItemName(db, id) then
        local ci = rawget(_G, "C_Item")
        if ci and type(ci.RequestLoadItemDataByID) == "function" and C_Timer and C_Timer.After then
            pcall(ci.RequestLoadItemDataByID, id)
            C_Timer.After(0.4, function()
                if not GameTooltip.IsShown or not GameTooltip:IsShown() then return end
                local ok, owner = pcall(GameTooltip.GetOwner, GameTooltip)
                if ok and owner == anchorFrame then
                    CARD.ShowItemTooltip(anchorFrame, db, id, true, anchorMode, link)
                end
            end)
        end
    end
end

local function Build()
    local okTpl, w = pcall(CreateFrame, "Frame", "NearbySpyCardWindow", UIParent, "BasicFrameTemplateWithInset")
    if not (okTpl and w and w.TitleText and w.Bg) then
        if w and w.Hide then w:Hide() end
        w = CreateFrame("Frame", "NearbySpyCardWindow", UIParent)
        local bg = w:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.03, 0.025, 0.02, 0.97)
        w.TitleText = NewLine(w, "large", 1, 0.82, 0)
        w.TitleText:SetPoint("TOPLEFT", 14, -12)
        local btn = CreateFrame("Button", nil, w)
        btn:SetSize(24, 24)
        btn:SetPoint("TOPRIGHT", -6, -6)
        local x = NewLine(btn, "large", 0.85, 0.65, 0.25)
        x:SetPoint("CENTER")
        x:SetText("x")
        btn:SetScript("OnClick", function() w:Hide() end)
        w.CloseButton = btn
    end

    w:SetSize(W, H)
    w:SetPoint("CENTER")
    -- Слой ВЫШЕ окна списка: оно тоже DIALOG, но с уровнем 300, поэтому одной
    -- страты DIALOG не хватало — карточка открывалась ПОД списком.
    w:SetFrameStrata("FULLSCREEN_DIALOG")
    if w.SetFrameLevel then pcall(w.SetFrameLevel, w, 400) end
    w:EnableMouse(true)
    w:SetMovable(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    w:SetScript("OnHide", function() shownRec = nil end)
    if type(UISpecialFrames) == "table" then
        local present = false
        for _, nm in ipairs(UISpecialFrames) do
            if nm == "NearbySpyCardWindow" then present = true; break end
        end
        if not present then table.insert(UISpecialFrames, "NearbySpyCardWindow") end
    end

    local host = w.Inset or w
    content = host
    line = {}
    rowIcon, rowBtn = {}, {}

    -- ── Центр: сам игрок ────────────────────────────────────────────────────
    -- ── 3D-модель по центру (как в рамке персонажа) ─────────────────────────
    -- Рамка именно DressUpModel: TryOn есть ТОЛЬКО у неё, PlayerModel отвечает
    -- «attempt to call a nil value» — проверено пробой на живом клиенте.
    local okModel, mdl = pcall(CreateFrame, "DressUpModel", "NearbySpyCardModel", host)
    if okModel and mdl then
        mdl:SetSize(MODEL_W, MODEL_H)
        mdl:SetPoint("TOPLEFT", host, "TOPLEFT", MODEL_X, MODEL_TOP)
        mdl.rot = 0.6
        if mdl.SetCamDistanceScale then pcall(mdl.SetCamDistanceScale, mdl, 1.15) end
        pcall(mdl.SetRotation, mdl, mdl.rot)
        mdl:EnableMouse(true)
        mdl:SetScript("OnMouseWheel", function(self, delta)
            self.rot = (self.rot or 0.6) + (tonumber(delta) or 0) * 0.25
            pcall(self.SetRotation, self, self.rot)
        end)
        model3d = mdl
    end

    -- ── Колонка описания справа ────────────────────────────────────────────
    local TOP = DESC_TOP
    local defs = {
        { key = "name", big = "large", y = TOP },
        { key = "sub", y = TOP - 26 },
        { key = "sub2", y = TOP - 48 },
        { key = "sub3", y = TOP - 70 },
        { key = "sub4", y = TOP - 96 },
        { key = "sub5", y = TOP - 118 },
    }
    for _, d in ipairs(defs) do
        local fs = NewLine(host, d.big, 0.9, 0.86, 0.78)
        fs:SetPoint("TOPLEFT", DESC_X, d.y)
        -- У имени справа стоит звезда избранного: оставляем под неё место,
        -- иначе длинное имя рисуется под иконкой.
        fs:SetWidth((d.key == "name") and (DESC_W - 26) or DESC_W)
        fs:SetJustifyH("LEFT")
        line[d.key] = fs
    end
    line.gear = NewLine(host, "large", 1, 0.82, 0.2)
    line.gear:SetPoint("TOPLEFT", DESC_X, TOP - 152)
    line.gear:SetWidth(DESC_W)
    line.gear:SetJustifyH("LEFT")
    line.gearNote = NewLine(host, "small", 0.62, 0.58, 0.5)
    line.gearNote:SetPoint("TOPLEFT", DESC_X, TOP - 174)
    line.gearNote:SetWidth(DESC_W)
    line.gearNote:SetJustifyH("LEFT")
    line.gearWhen = NewLine(host, "small", 0.55, 0.56, 0.48)
    line.gearWhen:SetPoint("TOPLEFT", DESC_X, TOP - 192)
    line.gearWhen:SetWidth(DESC_W)
    line.gearWhen:SetJustifyH("LEFT")
    line.mode = NewLine(host, "small", 0.7, 0.78, 0.62)
    line.mode:SetPoint("TOPLEFT", DESC_X, TOP - 212)
    line.mode:SetWidth(DESC_W)
    line.mode:SetJustifyH("LEFT")
    do
        local ask = CreateFrame("Button", nil, host)
        ask:SetSize(140, 18)
        ask:SetPoint("TOPLEFT", DESC_X, TOP - 192)
        local bg = ask:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.14, 0.11, 0.07, 0.9)
        local txt = ask:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        txt:SetPoint("CENTER")
        txt:SetText((type(CARD.L) == "function" and CARD.L("GEAR_ASK_BTN")) or "Ask for gear")
        txt:SetTextColor(1, 0.82, 0.3)
        if txt.SetWordWrap then pcall(txt.SetWordWrap, txt, false) end
        ask:SetScript("OnClick", function(self)
            local rec = self.rec
            if type(rec) ~= "table" then return end
            local report = function(msg)
                if type(CARD.P) == "function" then pcall(CARD.P, msg) end
            end
            if type(PeerRequestGear) ~= "function" then
                report("gearask: функция недоступна")
                return
            end
            local ok, sent, why = pcall(PeerRequestGear, rec.name, rec.realm)
            report("gearask: " .. (ok and sent and "запрос отправлен"
                or tostring(ok and why or sent)))
        end)
        line.gearAsk = ask
    end
    line.build = NewLine(host, "small", 0.55, 0.6, 0.55)
    line.build:SetPoint("TOPLEFT", DESC_X, TOP - 236)
    line.build:SetWidth(DESC_W)
    line.build:SetJustifyH("LEFT")

    -- Кнопка дерева талантов (13.12.2026). Строка билда у нас уже есть; окно
    -- рисует ветви по данным клиента (NSP_TALENTS_DATA) и своему разбору
    -- строки. Показываем только когда билд записан.
    do
        local b = CreateFrame("Button", nil, host)
        b:SetSize(110, 20)
        b:SetPoint("TOPLEFT", DESC_X, TOP - 256)
        local bg = b:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.14, 0.11, 0.07, 0.9)
        local txt = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        txt:SetPoint("CENTER")
        txt:SetText((type(CARD.L) == "function" and CARD.L("TALENTS_BTN")) or "Talents")
        txt:SetTextColor(1, 0.82, 0.3)
        -- Как и у остальных подписей карточки: не переносим, иначе подпись
        -- кнопки уезжает второй строкой на соседний блок.
        if txt.SetWordWrap then pcall(txt.SetWordWrap, txt, false) end
        b.label = txt
        b:SetScript("OnEnter", function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine((type(CARD.L) == "function" and CARD.L("TALENTS_TITLE")) or "Talents", 1, 0.82, 0)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        b:SetScript("OnClick", function(self)
            -- Молчать нельзя: «не открылось» без причины — это ровно тот случай,
            -- когда игрок жмёт кнопку и не понимает, работает ли она.
            local function Report(msg)
                if type(CARD.P) == "function" then pcall(CARD.P, msg)
                elseif type(CARD.Dbg) == "function" then pcall(CARD.Dbg, msg) end
            end
            if type(NSP_TALENTUI) ~= "table" or type(NSP_TALENTUI.Show) ~= "function" then
                Report("talents: модуль окна не загружен (NSP_TALENTUI)")
                return
            end
            local ok, opened, why = pcall(NSP_TALENTUI.Show, self.rec, { L = CARD.L, GetDB = CARD.GetDB })
            if ok and opened then return end
            Report("talents: " .. tostring(ok and why or opened))
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                local msg = (why == "no build") and "TALENTS_NONE" or "TALENTS_UNDECODED"
                GameTooltip:AddLine((type(CARD.L) == "function" and CARD.L(msg)) or tostring(msg), 1, 0.4, 0.3)
                GameTooltip:Show()
            end
        end)
        line.talents = b
    end

    -- ── Боковые колонки вещей ───────────────────────────────────────────────
    -- Как в рамке персонажа: КВАДРАТНЫЕ ЯЧЕЙКИ С ИКОНКАМИ, без подписей.
    -- Название, источник и подсказка про избранное — в тултипе при наведении:
    -- в клиенте подписей у слотов нет, и с ними колонки выглядели списком.
    local function SlotCell(slot, x, y)
        local btn = CreateFrame("Button", nil, host)
        btn:SetSize(CELL, CELL)
        btn:SetPoint("TOPLEFT", x, y)
        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.0, 0.0, 0.0, 0.55)
        -- Силуэт пустого слота (как в клиенте): виден, пока вещи нет.
        local ghost = btn:CreateTexture(nil, "BORDER")
        ghost:SetSize(ICON, ICON)
        ghost:SetPoint("CENTER", 0, 0)
        local ghostTex = CARD.EmptySlotTexture(slot)
        if ghostTex then
            ghost:SetTexture(ghostTex)
            ghost:SetAlpha(0.45)
            ghost:Show()
        else
            ghost:Hide()
        end
        btn.ghost = ghost
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetSize(ICON, ICON)
        icon:SetPoint("CENTER", 0, 0)
        icon:Hide()
        btn.icon = icon
        btn.bg = bg
        -- метка избранного — маленькая звезда в углу ячейки
        local st = btn:CreateTexture(nil, "OVERLAY")
        st:SetSize(12, 12)
        st:SetPoint("BOTTOMRIGHT", 1, -1)
        st:Hide()
        btn.star = st
        btn:SetScript("OnEnter", function(self)
            -- Ячейка карточки: подсказка стоит РЯДОМ С НЕЙ (ANCHOR_RIGHT), а не
            -- бегает за мышью — так видно, к какой вещи она относится.
            if self.itemID then CARD.ShowItemTooltip(self, DB(), self.itemID, nil, nil, self.link) end
        end)
        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        btn:SetScript("OnClick", function(self)
            if not self.itemID then return end
            CARD.ToggleFavItem(DB(), self.itemID, self.link)
            CARD.Refresh()
            CARD.ShowItemTooltip(self, DB(), self.itemID, nil, nil, self.link)
        end)
        rowIcon[slot], rowBtn[slot] = icon, btn
    end
    local top = CELL_TOP
    for i, slot in ipairs(LEFT_SLOTS) do SlotCell(slot, LEFT_X, top - (i - 1) * CELL_STEP) end
    for i, slot in ipairs(RIGHT_SLOTS) do SlotCell(slot, RIGHT_X, top - (i - 1) * CELL_STEP) end
    -- Нижний ряд: оружие в руках, дальний бой и накидка — по центру под моделью.
    local bottomW = #BOTTOM_SLOTS * CELL_STEP - (CELL_STEP - CELL)
    local bottomX = MODEL_X + math.floor((MODEL_W - bottomW) / 2)
    local bottomY = MODEL_TOP - MODEL_H - 8
    for i, slot in ipairs(BOTTOM_SLOTS) do
        SlotCell(slot, bottomX + (i - 1) * CELL_STEP, bottomY)
    end

    -- Звезда «этот игрок в избранном» — у заголовка окна.
    local star = CreateFrame("Button", nil, host)
    star:SetSize(22, 22)
    -- Напротив имени игрока, по ПРАВОМУ краю колонки описания (просьба
    -- владельца). Раньше стояла на углу модели и вылезала за врезку.
    -- +26 — ровно то место, что отнято у строки имени под звезду: правый край
    -- звезды совпадает с правым краем колонки описания.
    star:SetPoint("RIGHT", line.name, "RIGHT", 26, 0)
    star.tex = star:CreateTexture(nil, "ARTWORK")
    star.tex:SetAllPoints()
    CARD.StarTexture(star.tex, false)
    star:SetScript("OnClick", function(self)
        if not shownRec then return end
        local on = CARD.ToggleFavPlayer(DB(), shownRec)
        CARD.StarTexture(self.tex, on)
        CARD.Refresh()
    end)
    star:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(CARD.IsFavPlayer(DB(), shownRec) and L("CARD_FAV_DEL") or L("CARD_FAV_ADD"),
            0.95, 0.88, 0.6)
        GameTooltip:Show()
    end)
    star:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    line.star = star

    -- Крестик шаблона может звать HideUIPanel (он требует зарегистрированной
    -- панели) или не иметь обработчика вовсе — вешаем свой: кнопка обязана
    -- закрывать окно безусловно. Жалоба «окно не закрывается» пришла именно
    -- после смены слоя, поэтому закрытие больше не зависит от шаблона.
    if w.CloseButton and w.CloseButton.SetScript then
        pcall(w.CloseButton.SetScript, w.CloseButton, "OnClick", function() CARD.Close() end)
    end

    win = w
    return w
end

local function Fill(rec)
    local db = DB()
    local name = tostring(rec.name or "?")
    if win.TitleText then win.TitleText:SetText(L("CARD_TITLE")) end
    if line.star and line.star.tex then
        CARD.StarTexture(line.star.tex, CARD.IsFavPlayer(db, rec))
    end
    local r, g, b = ClassColor(rec.class)
    line.name:SetText(Fit(line.name, name, DESC_W))
    line.name:SetTextColor(r, g, b)
    line.sub:SetText(Fit(line.sub, ClassLine(rec), DESC_W))

    local rp = {}
    if rec.race and rec.race ~= "" then rp[#rp + 1] = tostring(rec.race) end
    if rec.realm and rec.realm ~= "" and rec.realm ~= "?" then rp[#rp + 1] = tostring(rec.realm) end
    line.sub2:SetText(Fit(line.sub2, table.concat(rp, "  -  "), DESC_W))
    line.sub3:SetText(Fit(line.sub3, ZoneLine(rec), DESC_W))

    local ls = tonumber(rec.lastSeen) or 0
    local pa = tonumber(rec.peerAt) or 0
    local contact = (ls > 0 and When(ls)) or (pa > 0 and When(pa)) or "?"
    line.sub4:SetText(Fit(line.sub4, L("UI_CONTACT") .. ": " .. contact, DESC_W))
    line.sub5:SetText(Fit(line.sub5, L("UI_ENCOUNTERS") .. ": " .. tostring(rec.count or 1)
        .. "  -  " .. L("UI_SOURCE") .. ": " .. tostring(rec.source or "?"), DESC_W))

    -- ── Экипировка по слотам ────────────────────────────────────────────────
    local gear = type(rec.gear) == "table" and rec.gear or nil
    local bySlot, linkBySlot, found = {}, {}, 0
    if gear and type(gear.ids) == "string" then
        for slot, id in gear.ids:gmatch("(%d+):(%d+)") do
            bySlot[tonumber(slot)] = tonumber(id)
            found = found + 1
        end
    end
    -- Ссылки с суффиксом/зачарованием: «2=item:12028:0:0:0:0:1009:0;…»
    if gear and type(gear.links) == "string" then
        for slot, link in gear.links:gmatch("(%d+)=([^;]+)") do
            linkBySlot[tonumber(slot)] = link
        end
    end

    -- Что карточка ФАКТИЧЕСКИ увидела в записи (12.12.2026). Вопрос владельца:
    -- «данные по peer не показывают вещи». Проверить это можно только изнутри:
    -- в SV пишем последние открытые карточки — имя, источник, тип gear.ids и
    -- сколько слотов распознано. Пустая карточка и «данных нет» выглядят
    -- одинаково, а причины разные.
    do
        local okD, dbg = pcall(DB)
        if okD and type(dbg) == "table" then
            dbg.debug = dbg.debug or {}
            local log = dbg.debug.cardLog
            if type(log) ~= "table" then log = {}; dbg.debug.cardLog = log end
            log[#log + 1] = ("%s|src=%s|gear=%s|found=%d|ilvl=%s"):format(
                tostring(rec.name or "?"), tostring(rec.source or rec.peerFrom or "-"),
                tostring(gear and type(gear.ids) or "none"), found,
                tostring(gear and gear.ilvl or "-"))
            while #log > 10 do table.remove(log, 1) end
        end
    end

    local function PaintSlot(slot)
        local btn = rowBtn[slot]
        if not btn then return end
        local id = bySlot[slot]
        if id then
            local tex = ItemTexture(id)
            if tex then
                btn.icon:SetTexture(tex)
            else
                btn.icon:SetColorTexture(0.2, 0.16, 0.1, 1)
            end
            btn.icon:Show()
            -- Рамка слота светлее пустой — так видно, что слот занят
            btn.bg:SetColorTexture(0.12, 0.1, 0.06, 0.85)
            if btn.ghost then btn.ghost:Hide() end
            btn.itemID = id
            btn.link = linkBySlot[slot]
            if CARD.IsFavItem(db, id) then
                CARD.StarTexture(btn.star, true)
                btn.star:Show()
            else
                btn.star:Hide()
            end
        else
            btn.icon:Hide()
            btn.bg:SetColorTexture(0.0, 0.0, 0.0, 0.45)
            -- Пустой слот показывает силуэт типа предмета, как в клиенте
            if btn.ghost then btn.ghost:Show() end
            btn.itemID = nil
            btn.link = nil
            btn.star:Hide()
        end
    end
    for _, slot in ipairs(ALL_SLOTS) do PaintSlot(slot) end

    -- Шапка всегда называет блок; цифры идут отдельными строками, иначе Fit
    -- обрезал «снимок ...» у длинного текста.
    -- ── 3D: тело по сохранённому id модели, шмот через TryOn ────────────────
    -- СНАЧАЛА показать окно и саму модель: в этом клиенте СКРЫТАЯ модель не
    -- грузится (проверено пробой NspModelProbe), поэтому SetModel/TryOn по
    -- скрытой рамке терялись — модель появлялась только после клика по вещи
    -- (клик перерисовывал уже показанное окно), и появлялась голой.
    shownRec = rec
    win:Show()
    if model3d then
        model3d:Show()
        if C_Timer and C_Timer.After then
            -- Геометрия подгружается в следующем кадре; подстраховка на случай
            -- медленной загрузки — та же логика, что и повтор ниже.
            C_Timer.After(0, function()
                if model3d and shownRec == rec then pcall(model3d.Show, model3d) end
            end)
        end
        -- Тело берём ТОЛЬКО через SetUnit — он применяет скин персонажа (раса,
        -- пол, секции). `SetModel(<fileID>)` грузит одну геометрию без скина, и
        -- клиент рисует модель БЕЛОЙ (проверено в игре). Приоритет:
        --   1) живой юнит с тем же GUID — его тело, текстуры, одежда;
        --   2) своё тело — тогда это честно «примерка на вас».
        local liveUnit
        if type(CARD.FindUnit) == "function" and type(rec.guid) == "string" and rec.guid ~= "" then
            local okU, u = pcall(CARD.FindUnit, rec.guid)
            if okU and type(u) == "string" and u ~= "" then liveUnit = u end
        end
        local setOk = false
        if liveUnit then
            setOk = pcall(model3d.SetUnit, model3d, liveUnit, false, true)
        end
        if not setOk then
            pcall(model3d.SetUnit, model3d, "player", false, true)
        end
        -- Просим клиент подгрузить данные предметов ДО примерки: TryOn по
        -- неизвестному предмету не даёт вида.
        local ci = rawget(_G, "C_Item")
        local ids = {}
        for _, slot in ipairs(ALL_SLOTS) do
            local id = bySlot[slot]
            if id then
                ids[#ids + 1] = id
                if ci and type(ci.RequestLoadItemDataByID) == "function" then
                    pcall(ci.RequestLoadItemDataByID, id)
                end
            end
        end
        local function Dress()
            -- СНЯТЬ всё, что на модели уже надето: иначе на «своём» теле видны
            -- МОИ вещи, а не те, что в карточке.
            if model3d.Undress then pcall(model3d.Undress, model3d) end
            -- TryOn ждёт ССЫЛКУ на предмет ("item:<id>"), а не голое число:
            -- с числом этот клиент молча ничего не надевает (так же делают
            -- Mastercraft и Glimpse). Число оставляем вторым заходом.
            local worn, refused, failed = 0, 0, 0
            for i = 1, #ids do
                local ok, why = pcall(model3d.TryOn, model3d, "item:" .. ids[i])
                if not ok then
                    local ok2, why2 = pcall(model3d.TryOn, model3d, ids[i])
                    if ok2 and why2 then worn = worn + 1 else failed = failed + 1 end
                elseif why then
                    worn = worn + 1
                else
                    refused = refused + 1
                end
            end
            local dbg = CARD.GetDB and select(2, pcall(CARD.GetDB)) or nil
            if type(dbg) == "table" and type(dbg.debug) == "table" then
                dbg.debug.cardDress = { worn = worn, refused = refused, failed = failed, items = #ids }
            end
        end
        Dress()
        -- Повтор через 0.6 с: текстуры/модели предметов приходят асинхронно.
        -- Только если карточка всё ещё показывает ТУ ЖЕ запись.
        if #ids > 0 and C_Timer and C_Timer.After then
            C_Timer.After(0.6, function()
                if not model3d or shownRec ~= rec then return end
                pcall(model3d.Show, model3d)
                Dress()
            end)
        end
        if setOk then
            line.mode:SetText(Fit(line.mode, L("CARD_MODEL_REAL"), DESC_W))
        elseif #ids > 0 then
            line.mode:SetText(Fit(line.mode, L("CARD_MODEL_TRYON"), DESC_W))
        else
            line.mode:SetText(Fit(line.mode, L("CARD_MODEL_NONE"), DESC_W))
        end
    else
        line.mode:SetText(Fit(line.mode, L("CARD_MODEL_NONE"), DESC_W))
    end

    line.gear:SetText(L("CARD_GEAR"))
    if found == 0 then
        -- Две РАЗНЫЕ причины пустоты, и путать их нельзя: свою запись аддон
        -- снимет сам при следующей встрече, а экипировку peer-записи присылают
        -- только те, кто осматривал этого игрока инспектом.
        local isPeer = (rec.source == "peer") or ((tonumber(rec.peerAt) or 0) > 0)
        line.gearNote:SetText(Fit(line.gearNote, L(isPeer and "CARD_GEAR_NONE_PEER" or "CARD_GEAR_NONE"), DESC_W))
        line.gearWhen:SetText("")
        -- Кнопка точного запроса вещей (13.12.2026): ответ на общий запрос несёт
        -- не больше пяти снимков, поэтому просить надо адресно.
        if line.gearAsk then
            local show = (isPeer and type(rec.realm) == "string" and rec.realm ~= ""
                and rec.realm ~= "?") and true or false
            if line.gearAsk.SetShown then
                line.gearAsk:SetShown(show)
            elseif show then line.gearAsk:Show() else line.gearAsk:Hide() end
            line.gearAsk.rec = rec
        end
    else
        local ilvl = tonumber(gear.ilvl) or 0
        local note = L("CARD_SLOTS"):format(found)
        if ilvl > 0 then note = L("CARD_ILVL"):format(ilvl) .. "  -  " .. note end
        line.gearNote:SetText(Fit(line.gearNote, note, DESC_W))
        if (tonumber(gear.at) or 0) > 0 then
            line.gearWhen:SetText(Fit(line.gearWhen, L("CARD_SNAPSHOT"):format(When(gear.at)), DESC_W))
        else
            line.gearWhen:SetText("")
        end
    end

    local tail = {}
    if gear and type(gear.imp) == "string" and gear.imp ~= "" then
        tail[#tail + 1] = L("CARD_BUILD_YES")
    else
        tail[#tail + 1] = L("CARD_BUILD_NO")
    end
    tail[#tail + 1] = L("CARD_HINT")
    line.build:SetText(Fit(line.build, table.concat(tail, "  -  "), DESC_W))

    -- Дерево талантов доступно только при записанном билде: пустой кнопки быть
    -- не должно — она обещала бы то, чего нет.
    if line.talents then
        local hasBuild = type(gear) == "table" and type(gear.imp) == "string" and gear.imp ~= ""
        line.talents.rec = hasBuild and rec or nil
        if line.talents.SetShown then line.talents:SetShown(hasBuild) else
            if hasBuild then line.talents:Show() else line.talents:Hide() end
        end
    end

end

-- ── Окно «Избранное» ────────────────────────────────────────────────────────
-- Списки живут в SavedVariables и переживают перезаход; здесь только отрисовка.
local favRows = { players = {}, items = {} }
local favAdd                 -- кнопка «+ из чата»
local favCatch = false       -- режим ловли: следующий клик по нику в чате = добавить
local favHead = {}
local favEmpty = {}          -- пустое состояние своё у каждого раздела
-- Две под-вкладки (08.12.2026: «раздели по-красивому Игроки и Предметы»):
-- сверху два таба, под ними список выбранного раздела на всю высоту. Раньше оба
-- списка делили высоту пополам, и на странице это читалось как две ленты по 16 строк.
local favTab = "players"
local favTabs, favSections = {}, {}

local function FindPlayerByKey(db, key)
    if type(db) ~= "table" or type(db.players) ~= "table" or type(key) ~= "string" then return nil end
    local rec = db.players[key]
    if type(rec) == "table" then return rec end
    for _, r in pairs(db.players) do
        if type(r) == "table" and CARD.PlayerKey(r) == key then return r end
    end
    for _, r in pairs(db.players) do
        if type(r) == "table" and tostring(r.name or "") == key then return r end
    end
    -- Ключ избранного мог устареть: реалм дописали или сменили, и «Имя-Старый
    -- реалм» больше не совпадает ни с одним ключом записи (08.12.2026: строка
    -- избранного теряла описание — класс, уровень, время встречи). Ищем по имени
    -- записи и берём самую свежую встречу: у игрока может быть несколько строк
    -- (миры одного кластера), и описывать его должна последняя.
    local best, bestT
    for _, r in pairs(db.players) do
        if type(r) == "table" then
            local nm = tostring(r.name or "")
            if nm ~= "" and key:sub(1, #nm + 1) == nm .. "-" then
                local t = tonumber(r.lastSeen) or 0
                if not best or t > bestT then best, bestT = r, t end
            end
        end
    end
    return best
end

-- Ссылка экземпляра избранного предмета: хранится рядом с отметкой (fav.il),
-- потому что у случайного зачарования статы принадлежат экземпляру, а не id.
function CARD.FavItemLink(db, id)
    db = db or DB()
    local fav = type(db) == "table" and db.fav or nil
    local il = type(fav) == "table" and fav.il or nil
    if type(il) ~= "table" then return nil end
    return il[tonumber(id) or id]
end

local function SortedFavKeys(t, db)
    local out = {}
    for key, at in pairs(t or {}) do out[#out + 1] = { key = key, at = tonumber(at) or 0 } end
    table.sort(out, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return tostring(a.key) < tostring(b.key)
    end)
    return out
end

-- ── Содержимое «Избранного» от РЕАЛЬНОГО размера родителя ────────────────────
-- Списки строились под окно 780x450: в оболочке (страница ~884x817) половина
-- высоты пустовала, а строки были короткими. Теперь число строк в каждом
-- разделе считается из высоты (сколько влезает, но не больше 40), ширина строк и
-- обрезка подписей — из ширины. Та же функция строит и окно (путь отката), и
-- страницу оболочки, поэтому раскладки не могут разъехаться.
-- Шаг строк РАЗНЫЙ: у игроков строка с иконкой класса и фракции (24), у
-- предметов — крупная иконка и крупный шрифт (30). Раньше обе колонки жили на
-- 22 px, и предметы читались как мелкая сноска (замечание владельца 08.12.2026).
local favMeta = { width = W, playersMax = FAV_LIST_MAX, itemsMax = FAV_LIST_MAX,
    step = 28, itemStep = 30, playerRowH = 26, itemRowH = 28,
    playerIcon = 22, itemIcon = 26, crestW = 14, crestH = 16 }

function CARD.BuildFavContent(parent, width, height, top, minRows)
    if type(parent) ~= "table" then return end
    local w = math.max(360, tonumber(width) or W)
    local h = math.max(320, tonumber(height) or H)
    local step, rowH = favMeta.step, favMeta.playerRowH
    local itemStep, itemRowH = favMeta.itemStep, favMeta.itemRowH
    local iconW, itemIconW = favMeta.playerIcon, favMeta.itemIcon
    local y = tonumber(top) or -8

    -- ── Под-вкладки «Игроки / Предметы» (08.12.2026) ─────────────────────────
    -- Раньше оба списка делили высоту пополам; теперь сверху два таба, а под
    -- ними ОДИН список на всю высоту — так видно втрое больше строк.
    local tabW, tabH, tabGap = 150, 26, 8
    favTabs = {}
    for i, def in ipairs({ { key = "players", label = "FAV_PLAYERS" },
                           { key = "items", label = "FAV_ITEMS" } }) do
        local b = CreateFrame("Button", nil, parent)
        b:SetSize(tabW, tabH)
        b:SetPoint("TOPLEFT", 12 + (i - 1) * (tabW + tabGap), y)
        b.bg = b:CreateTexture(nil, "BACKGROUND")
        b.bg:SetAllPoints()
        b.bg:SetColorTexture(0.10, 0.078, 0.05, 1)
        b.label = NewLine(b, "large", 0.86, 0.82, 0.72)
        b.label:SetPoint("CENTER", 0, 0)
        b.label:SetText(L(def.label))
        b.key = def.key
        b:SetScript("OnClick", function(self) CARD.FavTab(self.key) end)
        favTabs[def.key] = b
    end
    -- Кнопка «поймать ник из чата»: нажал — следующий клик по нику в чате
    -- добавляет игрока, режим гаснет сам. Живёт справа от табов и видна на
    -- разделе игроков (к предметам она не относится).
    local addBtn = CreateFrame("Button", nil, parent)
    addBtn:SetSize(150, 24)
    addBtn:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -14, y - 1)
    addBtn.label = NewLine(addBtn, "small", 1, 0.82, 0.2)
    addBtn.label:SetPoint("RIGHT", -4, 0)
    addBtn:SetScript("OnClick", function()
        if type(CARD.FavCatch) == "function" then CARD.FavCatch(not favCatch) end
    end)
    favAdd = addBtn

    -- ── Секции: свой контейнер у каждого раздела ────────────────────────────
    local secTop = y - tabH - 8
    local secH = math.max(80, h + secTop - 14)
    favSections = {}
    for _, key in ipairs({ "players", "items" }) do
        local sec = CreateFrame("Frame", nil, parent)
        sec:SetPoint("TOPLEFT", 12, secTop)
        sec:SetSize(w - 24, secH)
        favSections[key] = sec
    end
    -- сколько строк помещается в секцию: заголовок раздела 26, отступ снизу 10
    local usable = secH - 26 - 10
    -- minRows — сколько строк обязано быть на самом маленьком хозяине: прежнее
    -- окно держало 9 строк на раздел, и путь отката не должен их потерять.
    local playersMax = math.max(tonumber(minRows) or 1,
        math.min(40, math.floor(usable / step)))
    local itemsMax = math.max(tonumber(minRows) or 1,
        math.min(40, math.floor(usable / itemStep)))
    favMeta.width, favMeta.playersMax, favMeta.itemsMax = w, playersMax, itemsMax
    favMeta.tab = favTab

    local playersSec, itemsSec = favSections.players, favSections.items
    local rowsTop = -26                              -- под заголовком раздела
    local itemsTop = -26

    favHead.players = NewLine(playersSec, "large", 1, 0.82, 0.2)
    favHead.players:SetPoint("TOPLEFT", 0, -6)
    favHead.players:SetWidth(w - 64)
    favHead.items = NewLine(itemsSec, "large", 1, 0.82, 0.2)
    favHead.items:SetPoint("TOPLEFT", 0, -6)
    favHead.items:SetWidth(w - 64)

    for i = 1, playersMax do
        local btn = CreateFrame("Button", nil, playersSec)
        btn:SetSize(w - 46, rowH)
        btn:SetPoint("TOPLEFT", 0, rowsTop - (i - 1) * step)
        -- Иконки как в списке игроков (08.12.2026): класс и фракция рисуются
        -- родными текстурами клиента; место под них зарезервировано ВСЕГДА,
        -- иначе строки прыгают при смене игрока.
        btn.icon = btn:CreateTexture(nil, "ARTWORK")
        btn.icon:SetSize(iconW, iconW)
        btn.icon:SetPoint("LEFT", 0, 0)
        btn.icon:Hide()
        btn.crest = btn:CreateTexture(nil, "ARTWORK")
        btn.crest:SetSize(favMeta.crestW, favMeta.crestH)
        btn.crest:SetPoint("LEFT", iconW + 4, 0)
        btn.crest:Hide()
        -- Имя крупным шрифтом (08.12.2026: «список избранных игроков крупнее»):
        -- normal на 26 px строке читался как мелкая сноска.
        btn.label = NewLine(btn, "large", 0.94, 0.9, 0.8)
        btn.label:SetPoint("LEFT", iconW + favMeta.crestW + 8, 0)
        btn.label:SetWidth(w - 46 - iconW - favMeta.crestW - 8 - 30)
        btn:SetScript("OnClick", function(self)
            if not self.rec then return end
            CARD.Open(self.rec)
        end)
        -- Явное удаление (08.12.2026): крестик справа, а не «клик по строке
        -- удаляет» — клик по строке открывает карточку, и удаление по нему легко
        -- сделать случайно. Символ ASCII «x»: у типографских знаков в шрифте
        -- этого клиента нет гарантии.
        local del = CreateFrame("Button", nil, btn)
        del:SetSize(22, 20)
        del:SetPoint("RIGHT", btn, "RIGHT", -2, 0)
        -- Свой уровень и подложка: без них «x» терялся — владелец его просто не
        -- заметил (08.12.2026: «нашёл, они прямо справа, и мелкое всё»).
        if del.SetFrameLevel and btn.GetFrameLevel then
            pcall(del.SetFrameLevel, del, (btn:GetFrameLevel() or 1) + 6)
        end
        del.bg = del:CreateTexture(nil, "BACKGROUND")
        del.bg:SetAllPoints()
        del.bg:SetColorTexture(0.22, 0.10, 0.08, 0.85)
        del.label = NewLine(del, "normal", 1, 0.72, 0.6)
        del.label:SetPoint("CENTER", 0, 0)
        del.label:SetText("x")
        del:SetScript("OnEnter", function(self)
            self.label:SetTextColor(1, 0.35, 0.25)
            if self.bg then self.bg:SetColorTexture(0.42, 0.10, 0.08, 0.95) end
        end)
        del:SetScript("OnLeave", function(self)
            self.label:SetTextColor(1, 0.72, 0.6)
            if self.bg then self.bg:SetColorTexture(0.22, 0.10, 0.08, 0.85) end
        end)
        del:SetScript("OnClick", function()
            local key = btn.favKey
            if not key then return end
            local ok, why = pcall(CARD.RemoveFavKey, DB(), key, "p")
            if ok and why then pcall(CARD.Refresh) end
        end)
        btn.del = del
        btn:Hide()
        favRows.players[i] = btn
    end

    for i = 1, itemsMax do
        local btn = CreateFrame("Button", nil, itemsSec)
        btn:SetSize(w - 46, itemRowH)
        btn:SetPoint("TOPLEFT", 0, itemsTop - (i - 1) * itemStep)
        -- Иконка и шрифт крупнее (08.12.2026: «для предметов увеличить иконки и
        -- шрифт»): 16 px и normal читались как сноска.
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetSize(itemIconW, itemIconW)
        icon:SetPoint("LEFT", 0, 0)
        btn.icon = icon
        -- Якорь подсказки — ИКОНКА, а не вся строка (08.12.2026: «привяжи к иконке,
        -- сейчас он в конце длинной строки и выглядит плохо»). У текстуры нет
        -- GetLeft/GetTop, поэтому над иконкой лежит невидимый фрейм того же
        -- размера — он и служит владельцем подсказки.
        btn.iconHit = CreateFrame("Frame", nil, btn)
        btn.iconHit:SetPoint("TOPLEFT", icon, "TOPLEFT", 0, 0)
        btn.iconHit:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 0, 0)
        -- Подсказка живёт ТОЛЬКО на иконке (08.12.2026: «показывай при наведении
        -- только на иконку»): рамка ловит мышь сама и стоит выше строки, иначе
        -- OnEnter не дошёл бы до неё.
        if btn.iconHit.EnableMouse then pcall(btn.iconHit.EnableMouse, btn.iconHit, true) end
        if btn.iconHit.SetFrameLevel and btn.GetFrameLevel then
            pcall(btn.iconHit.SetFrameLevel, btn.iconHit, (btn:GetFrameLevel() or 1) + 3)
        end
        btn.iconHit:SetScript("OnEnter", function(self)
            if btn.itemID then
                CARD.ShowItemTooltip(self, DB(), btn.itemID, nil, "ANCHOR_RIGHT",
                    CARD.FavItemLink(DB(), btn.itemID))
            end
        end)
        btn.iconHit:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        btn.label = NewLine(btn, "large", 0.95, 0.92, 0.84)
        btn.label:SetPoint("LEFT", icon, "RIGHT", 8, 0)
        btn.label:SetWidth(w - 46 - itemIconW - 8 - 28)
        -- Наведение на строку подсказку НЕ показывает: она привязана к иконке.
        -- OnLeave оставлен, чтобы закрывать подсказку после клика по строке.
        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        -- Клик по строке раньше удалял предмет — случайное удаление из-за одного
        -- промаха мышью. Теперь строка только показывает тултип, а удаляет
        -- крестик справа (08.12.2026).
        btn:SetScript("OnClick", function(self)
            if self.itemID and CARD.ShowItemTooltip then
                CARD.ShowItemTooltip(self.iconHit or self, DB(), self.itemID, nil, "ANCHOR_RIGHT",
                    CARD.FavItemLink(DB(), self.itemID))
            end
        end)
        local del = CreateFrame("Button", nil, btn)
        del:SetSize(22, 20)
        del:SetPoint("RIGHT", btn, "RIGHT", -2, 0)
        if del.SetFrameLevel and btn.GetFrameLevel then
            pcall(del.SetFrameLevel, del, (btn:GetFrameLevel() or 1) + 6)
        end
        del.bg = del:CreateTexture(nil, "BACKGROUND")
        del.bg:SetAllPoints()
        del.bg:SetColorTexture(0.22, 0.10, 0.08, 0.85)
        del.label = NewLine(del, "normal", 1, 0.72, 0.6)
        del.label:SetPoint("CENTER", 0, 0)
        del.label:SetText("x")
        del:SetScript("OnEnter", function(self)
            self.label:SetTextColor(1, 0.35, 0.25)
            if self.bg then self.bg:SetColorTexture(0.42, 0.10, 0.08, 0.95) end
        end)
        del:SetScript("OnLeave", function(self)
            self.label:SetTextColor(1, 0.72, 0.6)
            if self.bg then self.bg:SetColorTexture(0.22, 0.10, 0.08, 0.85) end
        end)
        del:SetScript("OnClick", function()
            if not btn.itemID then return end
            local ok = pcall(CARD.ToggleFavItem, DB(), btn.itemID)
            if ok then pcall(CARD.Refresh) end
        end)
        btn.del = del
        btn:Hide()
        favRows.items[i] = btn
    end


    favEmpty.players = NewLine(playersSec, "small", 0.72, 0.68, 0.56)
    favEmpty.players:SetPoint("TOPLEFT", 0, -46)
    favEmpty.players:SetWidth(w - 70)
    favEmpty.items = NewLine(itemsSec, "small", 0.72, 0.68, 0.56)
    favEmpty.items:SetPoint("TOPLEFT", 0, -46)
    favEmpty.items:SetWidth(w - 70)
    favHead.rowsTop, favHead.itemsTop = rowsTop, itemsTop
    -- Показать активный раздел: по умолчанию «Игроки», состояние переживает
    -- перестройку страницы.
    if type(CARD.FavTab) == "function" then pcall(CARD.FavTab, favTab) end
    return w, h
end

-- Переключение под-вкладки «Избранного»: подсветка таба + показ нужной секции.
function CARD.FavTab(key)
    if key ~= "players" and key ~= "items" then return false end
    favTab = key
    for k, b in pairs(favTabs or {}) do
        local on = (k == key)
        if b.bg then
            if on then b.bg:SetColorTexture(0.22, 0.17, 0.07, 1)
            else b.bg:SetColorTexture(0.10, 0.078, 0.05, 1) end
        end
        if b.label and b.label.SetTextColor then
            if on then b.label:SetTextColor(1, 0.88, 0.5)
            else b.label:SetTextColor(0.86, 0.82, 0.72) end
        end
    end
    for k, sec in pairs(favSections or {}) do
        if sec.Show and sec.Hide then
            if k == key then sec:Show() else sec:Hide() end
        end
    end
    -- «+ из чата» относится только к игрокам
    if favAdd then
        if key == "players" and favAdd.Show then favAdd:Show()
        elseif favAdd.Hide then favAdd:Hide() end
    end
    return true
end

local function FillFavorites()
    local db = DB()
    local fav = FavTable(db, false) or { p = {}, i = {} }
    local pkeys = SortedFavKeys(fav.p, db)
    local ilist = SortedFavKeys(fav.i, db)
    -- Сколько строк реально построено (зависит от размера хозяина) и какая
    -- ширина отведена под подписи: константы окна 780x450 здесь не годятся.
    local maxP = (type(favMeta) == "table" and favMeta.playersMax) or FAV_LIST_MAX
    local maxI = (type(favMeta) == "table" and favMeta.itemsMax) or FAV_LIST_MAX
    local fitW = (type(favMeta) == "table" and favMeta.width) or W

    local ph = L("FAV_PLAYERS") .. "  (" .. tostring(#pkeys) .. ")"
    if #pkeys > maxP then ph = ph .. "  -  " .. L("FAV_MORE"):format(#pkeys - maxP) end
    favHead.players:SetText(ph)

    for i = 1, maxP do
        local row = favRows.players[i]
        -- Строк в пуле может быть меньше, чем обещает раскладка (её пересобрали
        -- под другой размер, а favMeta остался): без этой проверки FillFavorites
        -- падал на nil-строке, и список выглядел пустым.
        if not row then break end
        local entry = pkeys[i]
        if entry then
            local rec = FindPlayerByKey(db, entry.key)
            row.rec = rec
            -- ключ избранного: по нему крестик удаляет именно эту запись
            row.favKey = entry.key
            -- Иконки строки: класс и герб фракции, как в списке игроков.
            -- Для записи, которой ещё не встречали, места под них остаются
            -- пустыми, а не исчезают (иначе строки прыгают).
            if rec and rec.class and row.icon and type(CARD.ClassIcon) == "function" then
                pcall(CARD.ClassIcon, row.icon, rec.class)
                row.icon:Show()
            elseif row.icon then
                row.icon:Hide()
            end
            if rec and rec.faction and row.crest and type(CARD.FactionIcon) == "function" then
                local okC, drew = pcall(CARD.FactionIcon, row.crest, rec.faction)
                if okC and drew ~= false then row.crest:Show() else row.crest:Hide() end
            elseif row.crest then
                row.crest:Hide()
            end
            local name = rec and tostring(rec.name or entry.key) or tostring(entry.key)
            local tail = ""
            if not rec then tail = "  -  " .. L("FAV_UNSEEN") end
            if rec then
                local bits = {}
                if rec.class and rec.class ~= "" then
                    if type(CARD.ClassName) == "function" then
                        local ok, n = pcall(CARD.ClassName, rec.class, rec.classLoc)
                        if ok and type(n) == "string" then bits[#bits + 1] = n end
                    end
                end
                if rec.level then bits[#bits + 1] = L("LVL_PREFIX") .. tostring(rec.level) end
                local ls = tonumber(rec.lastSeen) or 0
                if ls > 0 then bits[#bits + 1] = L("UI_CONTACT") .. ": " .. When(ls) end
                if #bits > 0 then tail = "  -  " .. table.concat(bits, " - ") end
            end
            row.label:SetText(Fit(row.label, name .. tail, fitW - 46 - 40))
            if rec and rec.class and type(CARD.ClassColor) == "function" then
                local okCol, cr, cg, cb = pcall(CARD.ClassColor, rec.class)
                if okCol then row.label:SetTextColor(cr or 1, cg or 1, cb or 1) end
            elseif row.label.SetTextColor then
                row.label:SetTextColor(0.92, 0.88, 0.78)
            end
            row.itemID = nil
            row:Show()
        else
            row.rec = nil
            row.favKey = nil
            row:Hide()
        end
    end

    local ih = L("FAV_ITEMS") .. "  (" .. tostring(#ilist) .. ")"
    if #ilist > maxI then ih = ih .. "  -  " .. L("FAV_MORE"):format(#ilist - maxI) end
    favHead.items:SetText(ih)

    for i = 1, maxI do
        local row = favRows.items[i]
        if not row then break end
        local entry = ilist[i]
        if entry then
            local id = tonumber(entry.key) or tonumber(tostring(entry.key))
            row.itemID = id
            local tex = id and ItemTexture(id)
            if tex then row.icon:SetTexture(tex) else row.icon:SetColorTexture(0.2, 0.16, 0.1, 1) end
            row.icon:Show()
            local nm = (id and ItemName(db, id)) or ("?" .. tostring(entry.key))
            local src = id and CARD.SourceLines(db, id) or {}
            local tail = (#src > 0) and ("  -  " .. src[1]) or ("  -  " .. L("SRC_UNKNOWN_SHORT"))
            row.label:SetText(Fit(row.label, nm .. tail, fitW - 46 - (favMeta.itemIcon or 26) - 8 - 28))
            row:Show()
        else
            row.itemID = nil
            row:Hide()
        end
    end

    -- Пустое состояние у каждого раздела своё: разделы теперь отдельные вкладки,
    -- и «нет игроков» не должно прятать подсказку про предметы.
    if favEmpty.players then
        if #pkeys == 0 then
            favEmpty.players:SetText(L("FAV_EMPTY"))
            favEmpty.players:Show()
        else
            favEmpty.players:Hide()
        end
    end
    if favEmpty.items then
        if #ilist == 0 then
            favEmpty.items:SetText(L("FAV_EMPTY_ITEMS"))
            favEmpty.items:Show()
        else
            favEmpty.items:Hide()
        end
    end
end

-- Режим ловли ника: включаем подсказку, ждём клик по нику в чате.
-- Клик по нику в чате клиент отдаёт через SetItemRef("player:Имя-Мир"); хук
-- стоит ПОСЛЕ штатного обработчика (hooksecurefunc), поэтому меню клиента и
-- переходы работают как обычно — мы только добавляем игрока в избранное.
local catchHooked = false
local function InstallCatchHook()
    if catchHooked then return end
    if type(hooksecurefunc) ~= "function" then return end
    local ok = pcall(hooksecurefunc, "SetItemRef", function(link)
        if not favCatch or type(link) ~= "string" then return end
        local name = link:match("^player:([^:%s%-]+)")
        if not name or name == "" then return end
        local okAdd, why = CARD.AddFavName(DB(), name)
        CARD.FavCatch(false)
        if okAdd and why == "added" then
            print("|cff33ff99NearbySpy|r " .. L("FAV_ADDED"):format(name))
        elseif okAdd then
            print("|cff33ff99NearbySpy|r " .. L("FAV_ALREADY"):format(name))
        end
        pcall(CARD.Refresh)
    end)
    catchHooked = ok and true or false
end

function CARD.FavCatch(on)
    favCatch = on and true or false
    if favCatch then pcall(InstallCatchHook) end
    if favAdd and favAdd.label then
        favAdd.label:SetText(favCatch and L("FAV_CATCH_ON") or L("FAV_ADD_CHAT"))
        if favAdd.label.SetTextColor then
            if favCatch then
                favAdd.label:SetTextColor(1, 0.96, 0.45)
            else
                favAdd.label:SetTextColor(1, 0.82, 0.2)
            end
        end
    end
    if favCatch then
        print("|cff33ff99NearbySpy|r " .. L("FAV_CATCH_HINT"))
    end
    return favCatch
end

-- ── Страница «Избранное» для оболочки (этап 6) ───────────────────────────────
-- Списки строятся той же функцией, что и в окне (`CARD.BuildFavContent`), но от
-- размера страницы: на странице видно больше строк, подписи шире. Окно остаётся
-- путём отката, когда оболочки нет.
function FavPageShown()
    local shell = type(NSPSHELL) == "table" and NSPSHELL.pages
    local page = shell and shell.favs
    return page ~= nil and page.root ~= nil and page.root.IsShown ~= nil
        and page.root:IsShown() and true or false
end

function CARD.BuildFavPage()
    return {
        key = "favs",
        frame = nil,
        root = nil,
        build = function(self, parent)
            local page = parent or (type(NSPSHELL) == "table" and NSPSHELL.page)
            if not page then return nil end
            self.frame = page
            if not self.built then
                if type(CARD.BuildFavContent) ~= "function" then
                    self.built = true
                    return self.frame
                end
                local pw = (page.GetWidth and page:GetWidth()) or W
                local ph = (page.GetHeight and page:GetHeight()) or H
                local root = CreateFrame("Frame", nil, page)
                root:SetPoint("TOPLEFT", page, "TOPLEFT", 4, -4)
                root:SetSize(math.max(360, pw - 8), math.max(320, ph - 8))
                if root.SetFrameLevel and page.GetFrameLevel then
                    pcall(root.SetFrameLevel, root, (page:GetFrameLevel() or 1) + 1)
                end
                self.root = root
                -- размер защищённо: моки фреймов не обязаны иметь GetWidth
                local rw = (root.GetWidth and root:GetWidth()) or math.max(360, pw - 8)
                local rh = (root.GetHeight and root:GetHeight()) or math.max(320, ph - 8)
                CARD.BuildFavContent(root, rw, rh, -4)
                self.built = true
            end
            if self.show then self:show() end
            if self.refresh then self:refresh() end
            return self.frame
        end,
        show = function(self)
            local page = self.frame or (type(NSPSHELL) == "table" and NSPSHELL.page)
            self.frame = page
            if page and page.Show then pcall(page.Show, page) end
            if self.root and self.root.Show then pcall(self.root.Show, self.root) end
        end,
        hide = function(self)
            -- Режим ловли ника гасится при уходе с вкладки: иначе следующий клик
            -- по нику в чате добавил бы игрока «неожиданно для себя».
            if favCatch and type(CARD.FavCatch) == "function" then pcall(CARD.FavCatch, false) end
            if self.root and self.root.Hide then pcall(self.root.Hide, self.root) end
        end,
        refresh = function(self)
            -- Ошибка не глотается молча: без записи в SV пустая вкладка выглядит
            -- как «избранного нет», и причину не видно ни в чате, ни в файле.
            local ok, err = pcall(FillFavorites)
            if not ok then
                if type(CARD.Dbg) == "function" then
                    pcall(CARD.Dbg, "fav fill: " .. tostring(err))
                elseif type(P) == "function" then
                    P("favourites: " .. tostring(err))
                end
            end
        end,
    }
end

function CARD.OpenFavorites()
    -- «Избранное» — вкладка оболочки; своего окна с этапа 7 больше нет.
    if type(NSPSHELL) == "table" and type(NSPSHELL.Select) == "function" then
        local ok, res = pcall(NSPSHELL.Select, "favs")
        return (ok and res) and true or false
    end
    return false
end

-- Перерисовка того, что сейчас на экране (после смены избранного).
function CARD.Refresh()
    if win and win:IsShown() and shownRec then pcall(Fill, shownRec) end
    -- Избранное живёт на вкладке оболочки; перерисовываем, только когда она видна.
    if type(FavPageShown) == "function" and FavPageShown() then pcall(FillFavorites) end
end

function CARD.Open(rec)
    if type(rec) ~= "table" then return false end
    -- Только что закрыли — этот же клик не должен открыть карточку заново
    -- (клик по крестику проходит и по строке под ним, и окно «не закрывалось»).
    local now = Now()
    if lastCloseAt > 0 and now > 0 and (now - lastCloseAt) < 0.25 then return false end
    CountOpen()
    if not win then
        local ok, err = pcall(Build)
        if not ok then
            if type(CARD.Dbg) == "function" then pcall(CARD.Dbg, "card build: " .. tostring(err)) end
            return false
        end
    end
    local ok, err = pcall(Fill, rec)
    if not ok then
        if type(CARD.Dbg) == "function" then pcall(CARD.Dbg, "card fill: " .. tostring(err)) end
        return false
    end
    return true
end

function CARD.IsShown()
    return win ~= nil and win.IsShown ~= nil and win:IsShown()
end

function CARD.Close()
    lastCloseAt = Now()
    CountClose()
    if win then win:Hide() end
end

-- Приведение к нижнему регистру, включая кириллицу. string.lower в Lua 5.1
-- работает в C-локали и КИРИЛЛИЦУ НЕ ТРОГАЕТ: «Пол»:lower() остаётся «Пол»,
-- поэтому поиск по русским никам молча не находил ничего (поймано тестом).
-- Диапазоны UTF-8: А..П = D0 90..9F -> а..п = D0 B0..BF, Р..Я = D0 A0..AF ->
-- р..я = D1 80..8F, Ё = D0 81 -> ё = D1 91.
local function Fold(s)
    s = tostring(s or ""):lower()
    s = s:gsub("\208([\144-\175])", function(c)
        local b = string.byte(c)
        if b <= 0x9F then return "\208" .. string.char(b + 0x20) end
        return "\209" .. string.char(b - 0xA0 + 0x80)
    end)
    s = s:gsub("\208\129", "\209\145")     -- Ё -> ё
    return s
end

-- Поиск записи по имени для слэш-команды: точное совпадение первым, затем
-- подстрока. Возвращает запись или nil.
function CARD.Find(db, query)
    if type(db) ~= "table" or type(db.players) ~= "table" then return nil end
    local q = Fold(query)
    if q == "" then return nil end
    local exact, partial
    for _, rec in pairs(db.players) do
        if type(rec) == "table" and type(rec.name) == "string" then
            local n = Fold(rec.name)
            if n == q then exact = rec; break end
            if not partial and n:find(q, 1, true) then partial = rec end
        end
    end
    return exact or partial
end
