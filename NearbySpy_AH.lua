-- NearbySpy_AH.lua — auction house collection (probe stage, 21.12.2026).
--
-- Global NSP_AH. This file starts as a PROBE for the planned AH scanner:
-- step 1 is to find out what the auction API of this build really offers and
-- whether C_AuctionHouse.ReplicateItems returns the full auction dump (the
-- scanner will aggregate it per item and ship it to the site via SV).
--
-- Probe rules (references/client-api-probing.md):
--   * inventory = names only, no calls (pairs over the namespace is safe);
--   * one targeted call per command, wrapped in pcall, result to SavedVariables;
--   * the report lives in db.debug.ahProbe (whitelisted in NspPruneDebug) —
--     SavedVariables is written on logout /reload only.
--
-- Commands (dispatcher in NearbySpy.lua):
--   /nspy ahprobe        run the probe (ReplicateItems + polling)
--   /nspy ahprobe inv    inventory only, no client calls
NSP_AH = {}

-- Injection by the dispatcher: NSP_AH.P, NSP_AH.GetDB = P, GetDB
local function say(text)
    local fn = NSP_AH.P
    if type(fn) == "function" then fn(text) end
end

local function getDB()
    local fn = NSP_AH.GetDB
    if type(fn) == "function" then return fn() end
    return nil
end

-- Polling: 40 steps x 0.3 s = 12 s ceiling for the server answer.
local POLL_STEP = 0.3
local POLL_MAX = 40
local ROWS_MAX = 3          -- rows dumped to SV (field layout, not the data)
local FIELDS_MAX = 24       -- returns of GetReplicateItemInfo per row

-- pcall over a vararg-returning client function: {pcall(fn, i)} shifts every
-- return by one, so the values are packed by a receiver that counts them.
local function packCall(fn, arg)
    local function receiver(...)
        return { n = select("#", ...), ... }
    end
    local ok, res = pcall(function() return receiver(fn(arg)) end)
    if not ok then return false, tostring(res) end
    if type(res) ~= "table" then return true, { n = 0 } end
    return true, res
end

local function call0(fn)
    local ok, res = pcall(fn)
    if not ok then return false, tostring(res) end
    return true, res
end

-- "1=number:12345 2=string:…" — type AND value, truncated, never guessed.
local function fmtFields(res)
    local parts = {}
    local n = math.min(tonumber(res.n) or 0, FIELDS_MAX)
    for i = 1, n do
        local v = res[i]
        local s = tostring(v)
        if #s > 60 then s = s:sub(1, 60) .. "…" end
        parts[#parts + 1] = i .. "=" .. type(v) .. ":" .. s
    end
    return table.concat(parts, " ")
end

-- ── Inventory: names only, no calls ──────────────────────────────────────────
local LEGACY = { "QueryAuctionItems", "GetAuctionItemInfo", "GetAuctionItemSubClasses",
                 "GetAuctionItemLink", "CanSendAuctionQuery", "GetNumAuctionItems" }

function NSP_AH.Inventory()
    local lines = {}
    local ah = _G.C_AuctionHouse
    if type(ah) ~= "table" then
        lines[#lines + 1] = "C_AuctionHouse: MISSING"
    else
        local names = {}
        for k in pairs(ah) do
            if type(k) == "string" then names[#names + 1] = k end
        end
        table.sort(names)
        lines[#lines + 1] = "C_AuctionHouse keys (" .. #names .. "): "
            .. table.concat(names, " ")
    end
    local legacy = {}
    for _, name in ipairs(LEGACY) do
        legacy[#legacy + 1] = name .. "=" .. type(_G[name])
    end
    lines[#lines + 1] = "legacy: " .. table.concat(legacy, " ")
    -- Frame state is context for the result: the dump may require the window.
    local frame = _G.AuctionFrame
    if frame == nil then
        lines[#lines + 1] = "AuctionFrame: MISSING"
    else
        local ok, shown = pcall(function() return frame:IsShown() end)
        lines[#lines + 1] = "AuctionFrame: "
            .. (ok and (shown and "shown" or "hidden") or ("error " .. tostring(shown)))
    end
    return table.concat(lines, "\n")
end

-- ── Probe ────────────────────────────────────────────────────────────────────
local running = false

local function finish(rep, db)
    running = false
    db.debug.ahProbe = rep
    say(("ahprobe: replicate n=%d after %.1fs (%d steps)"):format(
        rep.n or 0, rep.elapsed or 0, rep.steps or 0))
    if rep.err then say("ahprobe: error: " .. tostring(rep.err)) end
    if rep.rows and rep.rows[1] then say("ahprobe: row1 " .. rep.rows[1]) end
    say("ahprobe: saved to db.debug.ahProbe — /reload to keep")
end

local function startPolling(rep, db)
    local last, stable, steps = -1, 0, 0
    local t0 = GetTime()

    local function step()
        steps = steps + 1
        local okN, n = call0(function() return _G.C_AuctionHouse.GetNumReplicateItems() end)
        n = (okN and tonumber(n)) or 0
        local okT, thr = call0(function()
            return _G.C_AuctionHouse.IsThrottledMessageSystemReady()
        end)
        rep.growth[#rep.growth + 1] = tostring(n)
        rep.throttle[#rep.throttle + 1] = okT and tostring(thr) or "err"
        rep.n, rep.steps = n, steps
        rep.elapsed = GetTime() - t0

        -- Done when the count stopped growing (two equal polls after the
        -- first non-zero one) or the ceiling is reached.
        if n > 0 and n == last then
            stable = stable + 1
        else
            stable = 0
        end
        last = n

        if stable >= 2 or steps >= POLL_MAX then
            rep.growth = table.concat(rep.growth, ",")
            rep.throttle = table.concat(rep.throttle, ",")
            if n > 0 then
                local rows = {}
                for i = 1, math.min(n, ROWS_MAX) do
                    local okI, res = packCall(_G.C_AuctionHouse.GetReplicateItemInfo, i)
                    rows[#rows + 1] = okI and fmtFields(res) or ("error " .. tostring(res))
                end
                local okL, link = call0(function()
                    return _G.C_AuctionHouse.GetReplicateItemLink(1)
                end)
                rep.rows = rows
                rep.link = okL and tostring(link) or ("error " .. tostring(link))
            end
            finish(rep, db)
            return
        end
        C_Timer.After(POLL_STEP, step)
    end

    C_Timer.After(POLL_STEP, step)
end

-- mode: nil/"run" = full probe, "inv" = inventory only.
function NSP_AH.Probe(mode)
    local db = getDB()
    if type(db) ~= "table" then
        say("ahprobe: no database")
        return
    end
    if type(db.debug) ~= "table" then db.debug = {} end

    local rep = {
        at = (type(time) == "function") and time() or 0,
        mode = tostring(mode or "run"),
        inv = NSP_AH.Inventory(),
        growth = {},
        throttle = {},
    }

    if mode == "inv" then
        db.debug.ahProbe = rep
        for line in rep.inv:gmatch("[^\n]+") do say("ahprobe: " .. line) end
        say("ahprobe: saved to db.debug.ahProbe — /reload to keep")
        return
    end

    if running then
        say("ahprobe: already running")
        return
    end

    local ah = _G.C_AuctionHouse
    if type(ah) ~= "table" or type(ah.ReplicateItems) ~= "function" then
        rep.err = "C_AuctionHouse.ReplicateItems is not a function"
        db.debug.ahProbe = rep
        say("ahprobe: " .. rep.err)
        say("ahprobe: saved to db.debug.ahProbe — /reload to keep")
        return
    end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then
        rep.err = "C_Timer.After missing — cannot poll"
        db.debug.ahProbe = rep
        say("ahprobe: " .. rep.err)
        return
    end

    local ok, err = pcall(ah.ReplicateItems)
    if not ok then
        rep.err = tostring(err)
        db.debug.ahProbe = rep
        say("ahprobe: ReplicateItems error: " .. rep.err)
        say("ahprobe: saved to db.debug.ahProbe — /reload to keep")
        return
    end

    running = true
    say("ahprobe: ReplicateItems sent — polling…")
    startPolling(rep, db)
end

return NSP_AH
