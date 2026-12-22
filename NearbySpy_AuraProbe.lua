-- NearbySpy_AuraProbe.lua — can this build read ANOTHER player's buffs?
--
-- Global NSP_AURA. Question (owner, 22.12.2026): tell herb/ore profession
-- from the Find Herbs / Find Minerals buff of a foreign player.
--
-- History: on 13.12.2026 UnitBuff / C_UnitAuras.GetBuffDataByIndex on a
-- foreign unit were measured as ADDON_ACTION_BLOCKED and the aura channel
-- was cut out entirely. But the popup persisted AFTER the aura code was
-- removed (07.12 discussion), so the attribution was never established —
-- the block may have come from the talent-loadout autostart instead.
-- Therefore every reader is re-measured SEPARATELY: one API per
-- /nspy aura <kind> run, so a blocked call points at exactly one function.
--
-- Probe rules (references/client-api-probing.md):
--   * one targeted call set per command, wrapped in pcall;
--   * control on own unit FIRST — without it "foreign blocked" is not
--     measurable (the reader itself may be broken);
--   * report to db.debug.aura2 (ring, whitelisted in NspPruneDebug) AND
--     one P() line — SavedVariables is written on logout /reload only;
--   * client strings pass through CanRead before touching the report.
--
-- Commands (dispatcher in NearbySpy.lua):
--   /nspy aura <1..5>   1 UnitBuff, 2 C_UnitAuras.GetBuffDataByIndex,
--                       3 C_UnitAuras.GetAuraDataByIndex, 4 UnitAura,
--                       5 GameTooltip:SetUnitBuff (tooltip line)
NSP_AURA = {}

-- Injection by the dispatcher: NSP_AURA.P, NSP_AURA.GetDB = P, GetDB
local function say(text)
    local fn = NSP_AURA.P
    if type(fn) == "function" then fn(text) end
end

local function getDB()
    local fn = NSP_AURA.GetDB
    if type(fn) ~= "function" then fn = _G.GetDB end
    if type(fn) == "function" then return fn() end
    return nil
end

-- Client strings can come back "secret": they must not be compared or
-- sliced before CanRead (see main file). Missing CanRead = trust nothing.
local function safe(s)
    if type(s) ~= "string" or s == "" then return "?" end
    local chk = rawget(_G, "CanRead")
    if type(chk) == "function" then
        local ok, readable = pcall(chk, s)
        if not ok or not readable then return "<secret>" end
    end
    return s
end

-- ── Readers: (unit, index) -> name | nil, err ───────────────────────────────
-- One reader per run; a nil + err from the FIRST call of a foreign unit
-- usually means the client gate, and db.debug.blocked delta names it.

local function readUnitBuff(unit, i)
    local fn = rawget(_G, "UnitBuff")
    if type(fn) ~= "function" then return nil, "no UnitBuff" end
    local ok, name = pcall(fn, unit, i)
    if not ok then return nil, tostring(name) end
    if type(name) ~= "string" then return nil, "nil" end
    return name
end

local function readUnitAura(unit, i)
    local fn = rawget(_G, "UnitAura")
    if type(fn) ~= "function" then return nil, "no UnitAura" end
    local ok, name = pcall(fn, unit, i, "HELPFUL")
    if not ok then return nil, tostring(name) end
    if type(name) ~= "string" then return nil, "nil" end
    return name
end

local function readAuraField(unit, i, which)
    local api = rawget(_G, "C_UnitAuras")
    if type(api) ~= "table" then return nil, "no C_UnitAuras" end
    local fn = api[which]
    if type(fn) ~= "function" then return nil, "no " .. which end
    local ok, data = pcall(fn, unit, i, "HELPFUL")
    if not ok then return nil, tostring(data) end
    if type(data) ~= "table" then return nil, "nil" end
    if type(data.name) ~= "string" then return nil, "noname" end
    return data.name
end

local function readBuffData(unit, i)
    return readAuraField(unit, i, "GetBuffDataByIndex")
end

local function readAuraData(unit, i)
    return readAuraField(unit, i, "GetAuraDataByIndex")
end

-- Tooltip path: GameTooltip:SetUnitBuff is a WIDGET method, not a protected
-- Unit* call — this is the reader most likely to be allowed. The tooltip
-- must be cleared first, otherwise an out-of-range index silently keeps the
-- previous line and the loop never ends.
local function tipFrame()
    local tip = rawget(_G, "NspAuraTip")
    if type(tip) == "table" then return tip end
    local cf = rawget(_G, "CreateFrame")
    if type(cf) ~= "function" then return nil, "no CreateFrame" end
    local ok, fr = pcall(cf, "GameTooltip", "NspAuraTip", rawget(_G, "UIParent"))
    if not ok or type(fr) ~= "table" then return nil, tostring(fr) end
    return fr
end

local function readTip(unit, i)
    local tip, err = tipFrame()
    if not tip then return nil, err end
    if type(tip.SetUnitBuff) ~= "function" then return nil, "no SetUnitBuff" end
    if type(tip.ClearLines) == "function" then pcall(tip.ClearLines, tip) end
    local okS, e2 = pcall(tip.SetUnitBuff, tip, unit, i)
    if not okS then return nil, tostring(e2) end
    local okN, n = pcall(tip.NumLines, tip)
    if not okN or type(n) ~= "number" or n < 1 then return nil, "nolines" end
    local fs = rawget(_G, "NspAuraTipTextLeft1")
    if type(fs) ~= "table" or type(fs.GetText) ~= "function" then
        return nil, "noline1"
    end
    local okG, txt = pcall(fs.GetText, fs)
    if not okG or type(txt) ~= "string" or txt == "" then return nil, "empty" end
    return txt
end

local KINDS = {
    [1] = { name = "UnitBuff", fn = readUnitBuff },
    [2] = { name = "GetBuffDataByIndex", fn = readBuffData },
    [3] = { name = "GetAuraDataByIndex", fn = readAuraData },
    [4] = { name = "UnitAura", fn = readUnitAura },
    [5] = { name = "tip:SetUnitBuff", fn = readTip },
}

local USAGE = "/nspy aura <1..5>: 1 UnitBuff 2 GetBuffDataByIndex " ..
    "3 GetAuraDataByIndex 4 UnitAura 5 tip SetUnitBuff"

local function readMany(reader, unit, maxN)
    local names, err = {}, nil
    for i = 1, maxN do
        local nm, e = reader(unit, i)
        if nm then
            names[#names + 1] = safe(nm):sub(1, 30)
        else
            err = e
            break
        end
    end
    return names, err
end

-- db.debug.blocked is filled by NspNoteBlock in the main file: the delta
-- taken AROUND the probe run names the function the client refused.
local function blockedSnapshot()
    local db = getDB()
    local src = db and type(db.debug) == "table" and db.debug.blocked
    local snap = {}
    if type(src) == "table" then
        for k, v in pairs(src) do snap[k] = v end
    end
    return snap
end

local function blockedDelta(snap)
    local db = getDB()
    local now = db and type(db.debug) == "table" and db.debug.blocked
    local parts = {}
    if type(now) == "table" then
        for k, v in pairs(now) do
            local d = (tonumber(v) or 0) - (tonumber(snap[k]) or 0)
            if d > 0 then parts[#parts + 1] = tostring(k) .. "+" .. d end
        end
    end
    table.sort(parts)
    return table.concat(parts, ",")
end

-- The main handler suppresses our own popup, but an unnamed block
-- (arg1 = "UNKNOWN()") may still flash — repeat the hide like it does.
local function hushPopup()
    local hide = rawget(_G, "StaticPopup_Hide")
    local timer = rawget(_G, "C_Timer")
    if type(hide) ~= "function" then return end
    local delays = { 0, 0.2, 1 }
    if type(timer) == "table" and type(timer.After) == "function" then
        for _, d in ipairs(delays) do
            timer.After(d, function()
                pcall(hide, "ADDON_ACTION_BLOCKED")
                pcall(hide, "ADDON_ACTION_FORBIDDEN")
            end)
        end
    else
        pcall(hide, "ADDON_ACTION_BLOCKED")
        pcall(hide, "ADDON_ACTION_FORBIDDEN")
    end
end

-- NSP_AURA.Probe(kindRaw) — one reader per run. Order inside the run:
-- control on "player" → foreign "target" → blocked delta → ring + P().
function NSP_AURA.Probe(kindRaw)
    local kind = tonumber(kindRaw)
    local entry = kind and KINDS[kind]
    if not entry then
        say("aura: " .. USAGE)
        return
    end
    local db = getDB()
    if type(db) ~= "table" then
        say("aura: no db")
        return
    end
    db.debug = db.debug or {}
    local snap = blockedSnapshot()

    -- Control first: a broken reader on our own unit makes any foreign
    -- result meaningless (the classic false "blocked" conclusion).
    local ctrlNames, ctrlErr = readMany(entry.fn, "player", 4)
    local ctrl = #ctrlNames > 0 and table.concat(ctrlNames, ",")
        or ("-" .. tostring(ctrlErr or "?"))

    -- Foreign target: must exist, be a player, not be us.
    local tgt, why
    local ue = rawget(_G, "UnitExists")
    if type(ue) ~= "function" or not ue("target") then
        why = "no target"
    else
        local uip = rawget(_G, "UnitIsPlayer")
        local okP, isP = false, nil
        if type(uip) == "function" then okP, isP = pcall(uip, "target") end
        if not okP or not isP then
            why = "target not a player"
        else
            local uiu = rawget(_G, "UnitIsUnit")
            if type(uiu) == "function" and uiu("target", "player") then
                why = "target is you"
            else
                local tgtNames, tgtErr = readMany(entry.fn, "target", 8)
                tgt = #tgtNames > 0 and table.concat(tgtNames, ",")
                    or ("-" .. tostring(tgtErr or "?"))
            end
        end
    end
    if why then tgt = why end

    hushPopup()
    local delta = blockedDelta(snap)

    local ring = db.debug.aura2
    if type(ring) ~= "table" then ring = {}; db.debug.aura2 = ring end
    ring[#ring + 1] = ("k%s ctrl=[%s] tgt=[%s] blk=%s"):format(
        tostring(kind), ctrl, tgt, delta ~= "" and delta or "-")
    while #ring > 12 do table.remove(ring, 1) end

    say(("aura#%d %s ctrl=[%s] tgt=[%s]%s"):format(
        kind, entry.name, ctrl, tgt,
        delta ~= "" and (" blocked=" .. delta) or ""))
end
