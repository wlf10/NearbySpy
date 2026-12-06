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
local W, H = 430, 560

local ITEM_COLS = 2
local ITEM_MAX = 18          -- два столбца по девять строк
local COL_W = 200            -- ширина ячейки вещи
local ICON = 18
local ROW_STEP = 22
local MAX_SRC = 3            -- сколько строк источника показывать
local FAV_LIST_MAX = 9       -- строк на раздел в окне «Избранное»

local win, content
local rowFs, rowIcon, rowBtn = {}, {}, {}
local line                       -- FontString'ы карточки по ключам
local shownRec
local favWin, favLine = nil, {}
local favItemRows                -- строки предметов в окне избранного (пул)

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

function CARD.IsFavPlayer(db, rec)
    local fav = FavTable(db or DB(), false)
    local key = CARD.PlayerKey(rec)
    return (fav and key and fav.p[key] ~= nil) and true or false
end

function CARD.ToggleFavPlayer(db, rec)
    local fav = FavTable(db or DB(), true)
    local key = CARD.PlayerKey(rec)
    if not fav or not key then return false end
    if fav.p[key] then
        fav.p[key] = nil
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

function CARD.ToggleFavItem(db, id)
    local fav = FavTable(db or DB(), true)
    id = tonumber(id)
    if not fav or not id then return false end
    if fav.i[id] then
        fav.i[id] = nil
        return false
    end
    fav.i[id] = time and time() or 0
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
    return table.concat(parts, "  ·  ")
end

local function ZoneLine(rec)
    if type(CARD.ZoneDisplay) ~= "function" then return "" end
    local ok, z = pcall(CARD.ZoneDisplay, rec.zoneId, rec.zone)
    if not ok or type(z) ~= "string" or z == "" then return "" end
    return L("UI_ZONE") .. ": " .. z
end

-- Тултип строки вещи: имя + откуда берётся + что делает клик. Источники
-- приходят из CARD.SourceLines (свои наблюдения торговцев, лута и рецептов).
function CARD.ShowItemTooltip(anchorFrame, db, id)
    if not GameTooltip or not anchorFrame then return end
    id = tonumber(id)
    if not id then return end
    GameTooltip:SetOwner(anchorFrame, "ANCHOR_RIGHT")
    GameTooltip:AddLine(ItemName(db, id) or L("CARD_ITEM"):format(id), 1, 1, 1, true)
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
    w:SetFrameStrata("DIALOG")
    w:EnableMouse(true)
    w:SetMovable(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    w:SetScript("OnHide", function() shownRec = nil end)
    if type(UISpecialFrames) == "table" then
        local present = false
        for _, name in ipairs(UISpecialFrames) do
            if name == "NearbySpyCardWindow" then present = true; break end
        end
        if not present then table.insert(UISpecialFrames, "NearbySpyCardWindow") end
    end

    local host = w.Inset or w
    content = host
    line = {}
    local defs = {
        { key = "name", big = "large", y = -6 },
        { key = "sub", y = -30 },
        { key = "sub2", y = -50 },
        { key = "sub3", y = -70 },
        { key = "sub4", y = -90 },
        { key = "sub5", y = -110 },
    }
    for _, d in ipairs(defs) do
        local fs = NewLine(host, d.big, 0.9, 0.86, 0.78)
        fs:SetPoint("TOPLEFT", 12, d.y)
        fs:SetWidth(W - 40)
        line[d.key] = fs
    end
    line.gear = NewLine(host, "large", 1, 0.82, 0.2)
    line.gear:SetPoint("TOPLEFT", 12, -142)
    line.gear:SetWidth(W - 40)
    line.gearNote = NewLine(host, "small", 0.62, 0.58, 0.5)
    line.gearNote:SetPoint("TOPLEFT", 12, -162)
    line.gearNote:SetWidth(W - 40)

    local top = -182
    for i = 1, ITEM_MAX do
        local col = (i - 1) % ITEM_COLS
        local rowIdx = math.floor((i - 1) / ITEM_COLS)
        local x = 12 + col * COL_W
        local yy = top - rowIdx * ROW_STEP
        local icon = host:CreateTexture(nil, "ARTWORK")
        icon:SetSize(ICON, ICON)
        icon:SetPoint("TOPLEFT", x, yy)
        icon:Hide()
        local fs = NewLine(host, "small", 0.86, 0.84, 0.78)
        fs:SetPoint("LEFT", icon, "RIGHT", 5, 0)
        fs:SetWidth(COL_W - ICON - 14)
        fs:SetText("")
        -- Кнопка на всю ячейку: текстура мышь не ловит, а наведение и клик нужны.
        local btn = CreateFrame("Button", nil, host)
        btn:SetSize(COL_W - 10, ROW_STEP - 2)
        btn:SetPoint("TOPLEFT", x, yy + 1)
        btn:SetScript("OnEnter", function(self)
            if self.itemID then CARD.ShowItemTooltip(self, DB(), self.itemID) end
        end)
        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        btn:SetScript("OnClick", function(self)
            if not self.itemID then return end
            CARD.ToggleFavItem(DB(), self.itemID)
            CARD.Refresh()
            CARD.ShowItemTooltip(self, DB(), self.itemID)
        end)
        rowIcon[i], rowFs[i], rowBtn[i] = icon, fs, btn
    end

    line.build = NewLine(host, "small", 0.55, 0.6, 0.55)
    line.build:SetPoint("BOTTOMLEFT", 12, 14)
    line.build:SetWidth(W - 40)

    -- Звезда «этот игрок в избранном». Кнопка, потому что текстура и подпись
    -- кликов не ловят.
    local star = CreateFrame("Button", nil, host)
    star:SetSize(26, 26)
    star:SetPoint("TOPRIGHT", -30, 2)
    star.label = NewLine(star, "large", 1, 0.82, 0.2)
    star.label:SetPoint("CENTER")
    star.label:SetText("\226\152\134")
    star:SetScript("OnClick", function(self)
        if not shownRec then return end
        local on = CARD.ToggleFavPlayer(DB(), shownRec)
        self.label:SetText(on and "\226\152\133" or "\226\152\134")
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

    win = w
    return w
end

-- Заполнение карточки записью игрока: отдельной функцией, чтобы повторная
-- отрисовка не пересоздавала окно.
local function Fill(rec)
    local db = DB()
    local name = tostring(rec.name or "?")
    if win.TitleText then win.TitleText:SetText(L("CARD_TITLE")) end
    if line.star and line.star.label then
        line.star.label:SetText(CARD.IsFavPlayer(db, rec) and "\226\152\133" or "\226\152\134")
    end
    local r, g, b = ClassColor(rec.class)
    line.name:SetText(name)
    line.name:SetTextColor(r, g, b)
    line.sub:SetText(ClassLine(rec))

    local rp = {}
    if rec.race and rec.race ~= "" then rp[#rp + 1] = L("CARD_RACE") .. ": " .. tostring(rec.race) end
    if rec.realm and rec.realm ~= "" and rec.realm ~= "?" then
        rp[#rp + 1] = L("UI_REALM") .. ": " .. tostring(rec.realm)
    end
    line.sub2:SetText(table.concat(rp, "  ·  "))
    line.sub3:SetText(ZoneLine(rec))

    local ls = tonumber(rec.lastSeen) or 0
    local pa = tonumber(rec.peerAt) or 0
    local contact = (ls > 0 and When(ls)) or (pa > 0 and (When(pa) .. " (" .. L("UI_PEER") .. ")")) or "?"
    line.sub4:SetText(L("UI_FIRST") .. ": " .. When(rec.firstSeen) .. "  ·  " .. L("UI_CONTACT") .. ": " .. contact)
    line.sub5:SetText(L("UI_ENCOUNTERS") .. ": " .. tostring(rec.count or 1)
        .. "  ·  " .. L("UI_SOURCE") .. ": " .. tostring(rec.source or "?"))

    -- ── Экипировка ──────────────────────────────────────────────────────────
    local gear = type(rec.gear) == "table" and rec.gear or nil
    local items = {}
    if gear and type(gear.ids) == "string" then
        for _slot, id in gear.ids:gmatch("(%d+):(%d+)") do
            items[#items + 1] = tonumber(id)
        end
    end

    line.gear:SetText(L("CARD_GEAR"))
    if #items == 0 then
        line.gearNote:SetText(L("CARD_GEAR_NONE"))
        for i = 1, ITEM_MAX do
            rowIcon[i]:Hide()
            rowFs[i]:SetText("")
            rowBtn[i].itemID = nil
        end
    else
        local ilvl = tonumber(gear.ilvl) or 0
        if ilvl > 0 then
            line.gear:SetText(L("CARD_GEAR") .. "  ·  " .. L("CARD_ILVL"):format(ilvl))
        end
        local note = L("CARD_SLOTS"):format(#items)
        if (tonumber(gear.at) or 0) > 0 then
            note = note .. "  ·  " .. L("CARD_SNAPSHOT"):format(When(gear.at))
        end
        line.gearNote:SetText(note)
        for i = 1, ITEM_MAX do
            local id = items[i]
            if id then
                local tex = ItemTexture(id)
                if tex then
                    rowIcon[i]:SetTexture(tex)
                else
                    rowIcon[i]:SetColorTexture(0.2, 0.16, 0.1, 1)
                end
                rowIcon[i]:Show()
                local nm = ItemName(db, id) or L("CARD_ITEM"):format(id)
                if CARD.IsFavItem(db, id) then nm = "\226\152\133 " .. nm end
                rowFs[i]:SetText(Fit(rowFs[i], nm, COL_W - ICON - 14))
                rowBtn[i].itemID = id
            else
                rowIcon[i]:Hide()
                rowFs[i]:SetText("")
                rowBtn[i].itemID = nil
            end
        end
    end

    local tail = {}
    if gear and type(gear.imp) == "string" and gear.imp ~= "" then
        tail[#tail + 1] = L("CARD_BUILD_YES")
    else
        tail[#tail + 1] = L("CARD_BUILD_NO")
    end
    tail[#tail + 1] = L("CARD_HINT")
    line.build:SetText(table.concat(tail, "  ·  "))

    shownRec = rec
    win:Show()
end

-- ── Окно «Избранное» ────────────────────────────────────────────────────────
-- Списки живут в SavedVariables и переживают перезаход; здесь только отрисовка.
local favRows = { players = {}, items = {} }
local favHead = {}
local favEmpty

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
    return nil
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

local function BuildFavorites()
    local okTpl, w = pcall(CreateFrame, "Frame", "NearbySpyFavWindow", UIParent, "BasicFrameTemplateWithInset")
    if not (okTpl and w and w.TitleText and w.Bg) then
        if w and w.Hide then w:Hide() end
        w = CreateFrame("Frame", "NearbySpyFavWindow", UIParent)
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
    w:SetPoint("CENTER", 24, -16)
    w:SetFrameStrata("DIALOG")
    w:EnableMouse(true)
    w:SetMovable(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    if type(UISpecialFrames) == "table" then
        local present = false
        for _, name in ipairs(UISpecialFrames) do
            if name == "NearbySpyFavWindow" then present = true; break end
        end
        if not present then table.insert(UISpecialFrames, "NearbySpyFavWindow") end
    end
    local host = w.Inset or w
    favHead.players = NewLine(host, "large", 1, 0.82, 0.2)
    favHead.players:SetPoint("TOPLEFT", 12, -8)
    favHead.players:SetWidth(W - 40)
    favHead.items = NewLine(host, "large", 1, 0.82, 0.2)
    favHead.items:SetPoint("TOPLEFT", 12, -232)
    favHead.items:SetWidth(W - 40)
    favEmpty = NewLine(host, "small", 0.72, 0.68, 0.56)
    favEmpty:SetPoint("TOPLEFT", 12, -262)
    favEmpty:SetWidth(W - 40)

    for i = 1, FAV_LIST_MAX do
        local btn = CreateFrame("Button", nil, host)
        btn:SetSize(W - 46, 20)
        btn:SetPoint("TOPLEFT", 12, -32 - (i - 1) * 22)
        btn.label = NewLine(btn, "small", 0.88, 0.84, 0.74)
        btn.label:SetPoint("LEFT", 0, 0)
        btn.label:SetWidth(W - 60)
        btn:SetScript("OnClick", function(self)
            if not self.rec then return end
            CARD.Open(self.rec)
        end)
        btn:Hide()
        favRows.players[i] = btn
    end

    for i = 1, FAV_LIST_MAX do
        local btn = CreateFrame("Button", nil, host)
        btn:SetSize(W - 46, 20)
        btn:SetPoint("TOPLEFT", 12, -256 - (i - 1) * 22)
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetSize(16, 16)
        icon:SetPoint("LEFT", 0, 0)
        btn.icon = icon
        btn.label = NewLine(btn, "small", 0.88, 0.84, 0.74)
        btn.label:SetPoint("LEFT", icon, "RIGHT", 5, 0)
        btn.label:SetWidth(W - 80)
        btn:SetScript("OnEnter", function(self)
            if self.itemID then CARD.ShowItemTooltip(self, DB(), self.itemID) end
        end)
        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        btn:SetScript("OnClick", function(self)
            if not self.itemID then return end
            CARD.ToggleFavItem(DB(), self.itemID)
            CARD.Refresh()
        end)
        btn:Hide()
        favRows.items[i] = btn
    end

    favWin = w
    return w
end

local function FillFavorites()
    local db = DB()
    local fav = FavTable(db, false) or { p = {}, i = {} }
    if favWin.TitleText then favWin.TitleText:SetText(L("FAV_TITLE")) end

    local pkeys = SortedFavKeys(fav.p, db)
    local ilist = SortedFavKeys(fav.i, db)

    local ph = L("FAV_PLAYERS") .. "  (" .. tostring(#pkeys) .. ")"
    if #pkeys > FAV_LIST_MAX then ph = ph .. "  ·  " .. L("FAV_MORE"):format(#pkeys - FAV_LIST_MAX) end
    favHead.players:SetText(ph)

    for i = 1, FAV_LIST_MAX do
        local row = favRows.players[i]
        local entry = pkeys[i]
        if entry then
            local rec = FindPlayerByKey(db, entry.key)
            row.rec = rec
            local name = rec and tostring(rec.name or entry.key) or tostring(entry.key)
            local tail = ""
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
                if #bits > 0 then tail = "  ·  " .. table.concat(bits, " · ") end
            end
            row.label:SetText(Fit(row.label, "\226\152\133 " .. name .. tail, W - 60))
            row.itemID = nil
            row:Show()
        else
            row.rec = nil
            row:Hide()
        end
    end

    local ih = L("FAV_ITEMS") .. "  (" .. tostring(#ilist) .. ")"
    if #ilist > FAV_LIST_MAX then ih = ih .. "  ·  " .. L("FAV_MORE"):format(#ilist - FAV_LIST_MAX) end
    favHead.items:SetText(ih)

    for i = 1, FAV_LIST_MAX do
        local row = favRows.items[i]
        local entry = ilist[i]
        if entry then
            local id = tonumber(entry.key) or tonumber(tostring(entry.key))
            row.itemID = id
            local tex = id and ItemTexture(id)
            if tex then row.icon:SetTexture(tex) else row.icon:SetColorTexture(0.2, 0.16, 0.1, 1) end
            row.icon:Show()
            local nm = (id and ItemName(db, id)) or ("?" .. tostring(entry.key))
            local src = id and CARD.SourceLines(db, id) or {}
            local tail = (#src > 0) and ("  ·  " .. src[1]) or ("  ·  " .. L("SRC_UNKNOWN_SHORT"))
            row.label:SetText(Fit(row.label, "\226\152\133 " .. nm .. tail, W - 80))
            row:Show()
        else
            row.itemID = nil
            row:Hide()
        end
    end

    if #pkeys == 0 and #ilist == 0 then
        favEmpty:SetText(L("FAV_EMPTY"))
        favEmpty:Show()
    else
        favEmpty:Hide()
    end
end

function CARD.OpenFavorites()
    if not favWin then
        local ok, err = pcall(BuildFavorites)
        if not ok then
            if type(CARD.Dbg) == "function" then pcall(CARD.Dbg, "fav build: " .. tostring(err)) end
            return false
        end
    end
    local ok, err = pcall(FillFavorites)
    if not ok then
        if type(CARD.Dbg) == "function" then pcall(CARD.Dbg, "fav fill: " .. tostring(err)) end
        return false
    end
    favWin:Show()
    return true
end

-- Перерисовка того, что сейчас на экране (после смены избранного).
function CARD.Refresh()
    if win and win:IsShown() and shownRec then pcall(Fill, shownRec) end
    if favWin and favWin:IsShown() then pcall(FillFavorites) end
end

function CARD.Open(rec)
    if type(rec) ~= "table" then return false end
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
