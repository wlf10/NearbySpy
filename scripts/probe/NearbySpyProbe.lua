-- NearbySpyProbe: снятие справочника талантов С КЛИЕНТА.
--
-- ОТДЕЛЬНЫЙ аддон, а не файл NearbySpy: в релизный zip он не попадает и на
-- игроков не влияет. Данные кладутся в SavedVariables NearbySpy (переменная
-- `NearbySpy`), чтобы забрать их тем же файлом, что и база аддона.
--
-- Зачем: строку билда NearbySpy разбирает сам (C_Traits.ParseImportString в
-- клиенте нет), а порядок узлов в битовом потоке у каждого спека свой. Порядок —
-- свойство КЛИЕНТА: после обновления 1.60.1.71139 → 1.60.1.71346 старый
-- справочник разъехался (на живых данных 12.12.2026 инвариант «очки = уровень−9»
-- перестал сходиться у 2061 билда из 9304).
--
-- Порядок работы:  /nsptalex  →  выход из игры  →  забрать SV.
--
-- Путь тот же, что 19.11.2026 (он и дал рабочий справочник):
--   C_ClassTalents.GetTraitTreeForSpec(specID)    → treeID
--   C_ClassTalents.InitializeViewLoadout(spec, 60) → смотреть «как в окне»
--   C_Traits.GetTreeNodes(treeID)                 → порядок узлов
--   C_Traits.GetNodeInfo(VIEW_CONFIG, nodeID)     → maxRanks, type, entries, pos
--   C_Traits.GetEntryInfo/GetDefinitionInfo       → имя
--
-- ⚠️ Переключение view loadout АСИНХРОННОЕ: InitializeViewLoadout только
-- запускает переход, чтение GetNodeInfo в том же кадре даёт ПРЕЖНИЙ конфиг
-- (замер 19.11.2026: все узлы с type=0 и одним entryID). Поэтому спеки идут по
-- одному, с паузой, а не в тесном цикле.

local J = {}
NSP_PROBE = J

local function Say(msg)
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99NearbySpy|r " .. tostring(msg))
    end
end
J.Say = Say

local function DB()
    -- SavedVariables NearbySpy объявлен и в этом аддоне (.toc), поэтому клиент
    -- отдаёт одну и ту же таблицу; GetDB из NearbySpy может быть ещё не готов,
    -- если порядок загрузки иной.
    local t = rawget(_G, "NearbySpy")
    if type(t) == "table" then return t end
    return nil
end
J.DB = DB

local function After(seconds, fn)
    if C_Timer and C_Timer.After then
        C_Timer.After(seconds, fn)
    else
        fn()
    end
end

local TALEX_LEVEL = 60      -- уровень, на котором инициализируется просмотр дерева
local TALEX_GAP = 0.4       -- пауза между спеками: переключение должно улечься

local function ViewConfigID()
    local c = rawget(_G, "Constants")
    local t = type(c) == "table" and c.TraitConsts
    if type(t) == "table" and type(t.VIEW_TRAIT_CONFIG_ID) == "number" then
        return t.VIEW_TRAIT_CONFIG_ID
    end
    return -3               -- документированное значение клиента
end

-- Все specID, которые знает клиент: перечисление + числовой перебор (на
-- кастомном сервере перечисление может не знать спеку, и её строки остались бы
-- неразобранными).
local function CollectSpecIDs()
    local seen, out = {}, {}
    local function add(id)
        if type(id) == "number" and id > 0 and not seen[id] then
            seen[id] = true
            out[#out + 1] = id
        end
    end
    local cs = rawget(_G, "C_SpecializationInfo")
    if type(cs) == "table" then
        local ok, classIDs = pcall(function() return cs.GetAllClassIDs and cs.GetAllClassIDs() end)
        if ok and type(classIDs) == "table" then
            for _, classID in ipairs(classIDs) do
                local okS, specs = pcall(function() return cs.GetSpecIDs and cs.GetSpecIDs(classID) end)
                if okS and type(specs) == "table" then
                    for _, specID in ipairs(specs) do add(specID) end
                end
            end
        end
        local okA, specIndex = pcall(function() return cs.GetSpecialization and cs.GetSpecialization() end)
        if okA and type(specIndex) == "number" and type(cs.GetSpecializationInfo) == "function" then
            local okI, specID = pcall(cs.GetSpecializationInfo, specIndex)
            if okI then add(specID) end
        end
    end
    local nEnum = #out
    local cc = rawget(_G, "C_ClassTalents")
    if type(cc) == "table" and type(cc.GetTraitTreeForSpec) == "function" then
        for id = 1400, 1600 do
            if not seen[id] then
                local ok, treeID = pcall(cc.GetTraitTreeForSpec, id)
                if ok and type(treeID) == "number" and treeID > 0 then add(id) end
            end
        end
    end
    return out, nEnum
end

local function EntryName(configID, entryID)
    local ct = rawget(_G, "C_Traits")
    if type(ct) ~= "table" then return nil end
    local okE, entry = pcall(ct.GetEntryInfo, configID, entryID)
    if not okE or type(entry) ~= "table" or type(entry.definitionID) ~= "number" then
        return nil
    end
    local okD, def = pcall(ct.GetDefinitionInfo, entry.definitionID)
    if not okD or type(def) ~= "table" then return nil end
    if type(def.overrideName) == "string" and def.overrideName ~= "" then
        return def.overrideName
    end
    local spellID = def.spellID or def.overriddenSpellID
    local cs = rawget(_G, "C_Spell")
    if type(spellID) == "number" and type(cs) == "table" then
        local okS, nm = pcall(cs.GetSpellName, spellID)
        if okS and type(nm) == "string" and nm ~= "" then return nm end
    end
    return nil
end

-- Один узел: то, что нужно декодеру (порядок, maxRanks) и отрисовке (позиция).
local function ReadNode(configID, nodeID)
    local ct = rawget(_G, "C_Traits")
    local ok, node = pcall(ct.GetNodeInfo, configID, nodeID)
    if not ok or type(node) ~= "table" then return nil end
    local rec = {
        id = nodeID,
        max = tonumber(node.maxRanks) or 1,
        type = tonumber(node.type) or 0,
        entries = {},
        -- Позиция узла: в этом клиенте поля называются posX/posY (как в
        -- TraitNode.PosX/PosY из DB2), но берём и row/col, если клиент отдаёт их.
        posX = tonumber(node.posX or node.x),
        posY = tonumber(node.posY or node.y),
        row = tonumber(node.row),
        col = tonumber(node.col),
        def = tonumber(node.definitionID),
    }
    if type(node.entryIDs) == "table" then
        for i, entryID in ipairs(node.entryIDs) do
            if i <= 4 then
                rec.entries[i] = entryID
                local nm = EntryName(configID, entryID)
                if nm then rec.name = rec.name or nm end
            end
        end
    end
    return rec
end

local function ExportOneSpec(specID)
    local cc = rawget(_G, "C_ClassTalents")
    local ct = rawget(_G, "C_Traits")
    if type(cc) ~= "table" or type(ct) ~= "table" then return nil, "no API" end
    local okT, treeID = pcall(cc.GetTraitTreeForSpec, specID)
    if not okT or type(treeID) ~= "number" or treeID <= 0 then return nil, "no tree" end

    local configID = ViewConfigID()
    local okN, nodeIDs = pcall(ct.GetTreeNodes, treeID)
    if not okN or type(nodeIDs) ~= "table" or #nodeIDs == 0 then return nil, "no nodes" end

    local nodes, named = {}, 0
    for _, nodeID in ipairs(nodeIDs) do
        local rec = ReadNode(configID, nodeID)
        if rec then
            nodes[#nodes + 1] = rec
            if rec.name then named = named + 1 end
        else
            -- Узел, который клиент не описал, всё равно занимает ПОЗИЦИЮ в
            -- битовом потоке — выбрасывать его нельзя, иначе поедут все следующие.
            nodes[#nodes + 1] = { id = nodeID, max = 1, type = 0, entries = {}, missing = true }
        end
    end
    return { treeID = treeID, count = #nodes, named = named, nodes = nodes }, nil
end

-- /nspy talex — снять справочник и положить в SavedVariables (debug.talentTrees).
function J.ExportTalentTrees(level)
    local ct = rawget(_G, "C_Traits")
    local cc = rawget(_G, "C_ClassTalents")
    if type(ct) ~= "table" or type(cc) ~= "table" then
        Say("talex: C_Traits/C_ClassTalents в этом клиенте нет")
        return
    end
    level = tonumber(level) or TALEX_LEVEL
    local specIDs, nEnum = CollectSpecIDs()
    Say(("talex: спек %d (%d из перечисления), уровень=%d, config=%d, пауза %.1fс"):format(
        #specIDs, nEnum, level, ViewConfigID(), TALEX_GAP))

    local db = DB()
    if not db then Say("talex: нет таблицы SavedVariables") return end
    db.debug = db.debug or {}
    local state = { trees = {}, failed = {}, i = 0, done = 0, specIDs = specIDs, level = level }

    local function finish()
        local total, named = 0, 0
        for _, tr in pairs(state.trees) do
            total = total + (tr.count or 0)
            named = named + (tr.named or 0)
        end
        db.debug.talentTrees = {
            at = time(),
            build = tostring(select(3, GetBuildInfo())),
            level = state.level,
            specs = state.done,
            failed = table.concat(state.failed, ","):sub(1, 400),
            trees = state.trees,
        }
        Say(("talex: снято деревьев %d, узлов %d (с именем %d)"):format(state.done, total, named))
        Say("talex: справочник в SavedVariables → debug.talentTrees (пишется на выходе)")
        if #state.failed > 0 then Say("talex: не удалось — " .. table.concat(state.failed, ","):sub(1, 200)) end
    end

    local step
    step = function()
        state.i = state.i + 1
        local specID = state.specIDs[state.i]
        if not specID then finish() return end
        local okInit = pcall(cc.InitializeViewLoadout, specID, state.level)
        if not okInit then
            state.failed[#state.failed + 1] = specID .. ":init"
            After(TALEX_GAP, step)
            return
        end
        After(TALEX_GAP, function()
            local rec, why = ExportOneSpec(specID)
            if rec then
                state.trees[tostring(specID)] = rec
                state.done = state.done + 1
            else
                state.failed[#state.failed + 1] = specID .. ":" .. tostring(why)
            end
            After(TALEX_GAP, step)
        end)
    end
    step()
end

-- ── Вход: /nsptalex [уровень] ─────────────────────────────────────────────────
local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:SetScript("OnEvent", function(self, event, name)
    if event ~= "ADDON_LOADED" then return end
    if name ~= "NearbySpyProbe" then return end
    self:UnregisterEvent("ADDON_LOADED")
    -- Автозапуск: ручная команда — лишний шаг, а справочник нужен один раз за
    -- клиентский билд. Ждём 25 с после входа (чтобы клиент успел поднять
    -- таланты) и снимаем, если для этого билда ещё не снимали.
    local player = CreateFrame("Frame")
    player:RegisterEvent("PLAYER_ENTERING_WORLD")
    player:SetScript("OnEvent", function(self)
        self:UnregisterEvent("PLAYER_ENTERING_WORLD")
        C_Timer.After(25, function()
            local db = rawget(_G, "NearbySpy")
            local build = tostring(select(3, GetBuildInfo()))
            local done = type(db) == "table" and db.debug and db.debug.talentTrees
            if type(done) == "table" and tostring(done.build or "") == build then
                Say("talex: справочник для билда " .. build .. " уже снят")
                return
            end
            local ok, err = pcall(J.ExportTalentTrees)
            if not ok then Say("talex autocall: " .. tostring(err)) end
        end)
    end)

    SLASH_NSPTALEX1 = "/nsptalex"
    SlashCmdList["NSPTALEX"] = function(msg)
        local lvl = tonumber((msg or ""):match("(%d+)"))
        local ok, err = pcall(J.ExportTalentTrees, lvl)
        if not ok then Say("talex: " .. tostring(err)) end
    end
    if NearbySpy ~= nil then
        Say("проба талантов готова: /nsptalex [уровень], результат в SavedVariables → debug.talentTrees")
    else
        Say("проба талантов загружена, но таблица NearbySpy ещё не создана — зайди в мир и повтори")
    end
end)
