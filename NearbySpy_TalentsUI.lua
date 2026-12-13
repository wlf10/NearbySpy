-- NearbySpy_TalentsUI: окно дерева талантов игрока.
--
-- Данные — клиентские (NSP_TALENTS_DATA): раскладка ветвей, имена, кап ранга,
-- номера заклинаний для иконок. Разбор строки билда — свой (NSP_TALENTS.Decode),
-- потому что C_Traits.ParseImportString в клиенте отсутствует.
--
-- Почему отдельное окно, а не блок в карточке: карточка уже занята листом
-- персонажа (3D-модель + 18 ячеек), а дереву нужно три ветви по четыре колонки.
-- Открывается кнопкой «Таланты» в карточке.
--
-- Что показываем честно:
--   * взятые узлы — золотая рамка и ранг «2/5»;
--   * невзятые — притушены, без ранга;
--   * узел, которого нет в раскладке (клиент его прячет за холстом), не рисуем;
--   * если строка не разобралась — пишем это словами, а не пустое окно.

NSP_TALENTUI = NSP_TALENTUI or {}

local UI = NSP_TALENTUI
local CELL, GAP, COLW = 26, 3, 4
local TREE_GAP = 10
local HEAD = 18
local PAD = 12

local win, body
local L, GetDB, Dbg

local function Lx(key, fallback)
    if type(L) == "function" then
        local ok, v = pcall(L, key)
        if ok and type(v) == "string" and v ~= "" then return v end
    end
    return fallback or key
end

local function ClassName(rec)
    return tostring(rec and rec.class or "")
end

-- Иконка узла: номер заклинания из данных клиента → текстура клиента.
local function NodeIcon(node)
    local spellID = node and tonumber(node[3])
    if spellID and spellID > 0 then
        local ok, tex = pcall(GetSpellTexture, spellID)
        if ok and tex then return tex end
        local ok2, tex2 = pcall(GetSpellTexture, spellID, "mastery")
        if ok2 and tex2 then return tex2 end
    end
    return nil
end

local function NodeName(node, useEnglish)
    if not node then return "?" end
    local ru, en = node[7], node[8]
    if useEnglish then return (en ~= "" and en) or (ru ~= "" and ru) or "?" end
    return (ru ~= "" and ru) or (en ~= "" and en) or "?"
end

-- Цвет рамки: взятый узел — золото, доступный к покупке — серый, остальное — тёмное.
local function FrameColor(rank, maxRank)
    if rank and rank > 0 then
        return 1.0, 0.82, 0.0, (rank >= maxRank) and 1 or 0.85
    end
    return 0.28, 0.24, 0.18, 0.8
end

local function Build()
    local w = CreateFrame("Frame", "NearbySpyTalentWindow", UIParent, "BasicFrameTemplateWithInset")
    if not (w and w.TitleText) then
        w = CreateFrame("Frame", "NearbySpyTalentWindow", UIParent)
        local bg = w:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.03, 0.025, 0.02, 0.97)
        w.TitleText = w:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        w.TitleText:SetPoint("TOPLEFT", 14, -12)
        local close = CreateFrame("Button", nil, w)
        close:SetSize(24, 24)
        close:SetPoint("TOPRIGHT", -6, -6)
        local x = close:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        x:SetPoint("CENTER")
        x:SetText("x")
        close:SetScript("OnClick", function() w:Hide() end)
        w.CloseButton = close
    end
    -- ⚠️ Без якоря фрейм создан, но на экране его нет: «окно не открывается»
    -- при живом окне. Ставим по центру один раз, дальше игрок двигает сам.
    if not w._nspAnchored then
        w._nspAnchored = true
        local where = w._nspWhere
        if type(where) == "table" and where[1] and w.SetPoint then
            pcall(w.SetPoint, w, where[1], UIParent, where[2] or where[1], where[3] or 0, where[4] or 0)
        elseif w.SetPoint then
            pcall(w.SetPoint, w, "CENTER", UIParent, "CENTER", 0, 0)
        end
    end
    if w.SetFrameStrata then w:SetFrameStrata("DIALOG") end
    if w.EnableMouse then w:EnableMouse(true) end
    if w.SetMovable then w:SetMovable(true) end
    if w.RegisterForDrag then
        w:RegisterForDrag("LeftButton")
        w:SetScript("OnDragStart", function(self) self:StartMoving() end)
        w:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            -- Запоминаем, где оставили: иначе следующее открытие вернёт в центр.
            local point, _, relPoint, x, y = self:GetPoint(1)
            self._nspWhere = { point, relPoint, x, y }
        end)
    end
    w.body = CreateFrame("Frame", nil, w)
    w.body:SetPoint("TOPLEFT", PAD, -34)
    body = w.body
    win = w
    return w
end

-- Сетка одной ветви: 4 колонки, строк столько, сколько нужно данным.
local function DrawTree(parent, tree, left, top, ranks, useEnglish)
    local host = CreateFrame("Frame", nil, parent)
    host:SetPoint("TOPLEFT", left, top)
    local name = host:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    name:SetPoint("TOPLEFT", 0, 0)
    name:SetText(Lx("TALENTS_BRANCH", "Ветвь"))
    local rows = 0
    local cells = {}
    for _, node in ipairs(tree.nodes or {}) do
        local row, col = tonumber(node[4]) or 0, tonumber(node[5]) or 0
        if row > rows then rows = row end
        local btn = CreateFrame("Button", nil, host)
        btn:SetSize(CELL, CELL)
        btn:SetPoint("TOPLEFT", col * (CELL + GAP), -(HEAD + row * (CELL + GAP)))
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetPoint("TOPLEFT", 2, -2)
        icon:SetPoint("BOTTOMRIGHT", -2, 2)
        local tex = NodeIcon(node)
        if tex then
            icon:SetTexture(tex)
        else
            icon:SetColorTexture(0.10, 0.09, 0.07, 1)
        end
        btn.icon = icon
        local border = btn:CreateTexture(nil, "OVERLAY")
        border:SetAllPoints()
        border:SetColorTexture(0.28, 0.24, 0.18, 0.8)
        btn.border = border
        local rankText = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        rankText:SetPoint("BOTTOMRIGHT", 1, 1)
        btn.rankText = rankText

        local state = ranks and ranks[node[1]] or nil
        local rank = state and tonumber(state.rank) or 0
        local maxRank = tonumber(node[6]) or (state and state.max) or 1
        local r, g, b, a = FrameColor(rank, maxRank)
        border:SetColorTexture(r, g, b, a)
        if rank > 0 then
            icon:SetDesaturated(false)
            rankText:SetText(("%d/%d"):format(rank, maxRank))
            rankText:SetTextColor(1, 0.85, 0.3)
        else
            icon:SetDesaturated(true)
            icon:SetAlpha(0.45)
            rankText:SetText("")
        end
        btn.node, btn.rank, btn.maxRank = node, rank, maxRank
        btn:SetScript("OnEnter", function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(NodeName(self.node, useEnglish), 1, 0.82, 0)
            GameTooltip:AddLine((Lx("TALENTS_RANK", "Ранг")) .. ": " ..
                ("%d/%d"):format(self.rank or 0, self.maxRank or 1), 0.9, 0.9, 0.9)
            GameTooltip:Show()
        end)
        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        cells[#cells + 1] = btn
    end
    host:SetSize((COLW - 1) * (CELL + GAP) + CELL, HEAD + (rows + 1) * (CELL + GAP))
    return host, #cells
end

-- NSP_TALENTUI.Show(rec) — открыть дерево по сохранённой строке билда.
function UI.Show(rec, inject)
    if type(inject) == "table" then
        L, GetDB, Dbg = inject.L or L, inject.GetDB or GetDB, inject.Dbg or Dbg
    end
    if type(rec) ~= "table" then return false, "no record" end
    local gear = type(rec.gear) == "table" and rec.gear or nil
    local imp = gear and gear.imp
    if type(imp) ~= "string" or imp == "" then return false, "no build" end
    if type(NSP_TALENTS) ~= "table" or type(NSP_TALENTS.Decode) ~= "function" then
        return false, "no decoder"
    end

    local nodes, spec = NSP_TALENTS.Decode(imp)
    if not nodes then return false, "undecoded" end
    local geom = NSP_TALENTS.Geometry(spec)
    if not geom then return false, "no layout" end

    local w = win or Build()
    if not w then return false, "no window" end
    -- чистим предыдущую отрисовку
    if w.trees then
        for _, host in ipairs(w.trees) do
            if host.Hide then host:Hide() end
        end
    end
    w.trees = {}
    local ranks = NSP_TALENTS.RankOf(nodes)
    local useEnglish = (GetLocale and GetLocale() or "enUS"):sub(1, 2) ~= "ru"

    local left, maxH, cells = 0, 0, 0
    for i, tree in ipairs(geom.trees or {}) do
        local host, n = DrawTree(body, tree, left, 0, ranks, useEnglish)
        w.trees[#w.trees + 1] = host
        cells = cells + n
        local h = host:GetHeight() or 0
        if h > maxH then maxH = h end
        left = left + (host:GetWidth() or 0) + TREE_GAP
    end

    local spent = NSP_TALENTS.Spent(nodes)
    w.TitleText:SetText(("%s: %s  -  %d %s")
        :format(Lx("TALENTS_TITLE", "Таланты"), tostring(rec.name or "?"),
            spent, Lx("TALENTS_POINTS", "очков")))
    w:SetSize(math.max(left, 320), maxH + 34 + PAD + 8)
    w.cells = cells
    w:Show()
    return true, { cells = cells, spent = spent, spec = spec,
                   anchored = (w.GetPoint and w:GetPoint(1)) and true or false }
end

-- UI.Window() — окно как есть (nil до первого показа). Нужен тестам и отладке:
-- без него состояние окна не прочитать, а глобальное имя зависит от шаблона.
function UI.Window()
    return win
end

function UI.Hide()
    if win and win.Hide then win:Hide() end
end

function UI.IsShown()
    return (win and win.IsShown and win:IsShown()) and true or false
end
