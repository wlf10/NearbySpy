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
    -- Fallback to the global: the passive watcher must work before (and
    -- without) any /nspy ahprobe call, which is what injects NSP_AH.GetDB.
    if type(fn) ~= "function" then fn = _G.GetDB end
    if type(fn) == "function" then return fn() end
    return nil
end

-- Polling: 70 steps x 0.3 s ≈ 21 s ceiling — Mastercraft waits up to 20 s
-- (GETALL_LIMIT) for the replicate list on this very client, and the answer
-- arrives as REPLICATE_ITEM_LIST_UPDATE, which the watcher reports too.
local POLL_STEP = 0.3
local POLL_MAX = 70
-- ReplicateItems is allowed about once per 15 minutes per account and the
-- server silently ignores the rest (measured on Forever by Mastercraft), so
-- a re-probe inside the window would look like a dead API.
local GETALL_COOLDOWN = 15 * 60
local ROWS_MAX = 3          -- rows dumped to SV (field layout, not the data)
local FIELDS_MAX = 24       -- returns of GetReplicateItemInfo per row

-- pcall over a vararg-returning client function: {pcall(fn, i)} shifts every
-- return by one, so the values are packed by a receiver that counts them.
local function packCall(fn, ...)
    local args = { n = select("#", ...), ... }
    local function receiver(...)
        return { n = select("#", ...), ... }
    end
    local ok, res = pcall(function()
        return receiver(fn(unpack(args, 1, args.n)))
    end)
    if not ok then return false, tostring(res) end
    if type(res) ~= "table" then return true, { n = 0 } end
    return true, res
end

local function call0(fn)
    local ok, res = pcall(fn)
    if not ok then return false, tostring(res) end
    return true, res
end

-- One value as text; tables are expanded (browse results may come back as a
-- single table) — an obfuscated "table: 0x…" would hide the very fields the
-- probe exists to learn.
local function fmtValue(v, depth)
    if type(v) == "table" then
        if (depth or 0) >= 2 then return "{…}" end
        local parts, n = {}, 0
        for k, val in pairs(v) do
            n = n + 1
            if n > 15 then
                parts[#parts + 1] = "…"
                break
            end
            local s = tostring(val)
            if #s > 40 then s = s:sub(1, 40) .. "…" end
            parts[#parts + 1] = tostring(k) .. "=" .. s
        end
        return "{" .. table.concat(parts, " ") .. "}"
    end
    local s = tostring(v)
    if #s > 60 then s = s:sub(1, 60) .. "…" end
    return s
end

-- "1=number:12345 2=string:…" — type AND value, truncated, never guessed.
local function fmtFields(res)
    local parts = {}
    local n = math.min(tonumber(res.n) or 0, FIELDS_MAX)
    for i = 1, n do
        parts[#parts + 1] = i .. "=" .. type(res[i]) .. ":" .. fmtValue(res[i], 0)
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
    -- AuctionFrame does not exist on this build (first probe run) — the real
    -- window global other addons use is AuctionHouseFrame.
    for _, name in ipairs({ "AuctionFrame", "AuctionHouseFrame" }) do
        local fr = _G[name]
        if fr == nil then
            lines[#lines + 1] = name .. ": MISSING"
        else
            local ok, shown = pcall(function() return fr:IsShown() end)
            lines[#lines + 1] = name .. ": "
                .. (ok and (shown and "shown" or "hidden")
                    or ("error " .. tostring(shown)))
        end
    end
    return table.concat(lines, "\n")
end

-- ── Probe ────────────────────────────────────────────────────────────────────
local running = false

local function finish(rep, db)
    running = false
    NSP_AH.poll = nil
    db.debug.ahProbe = rep
    say(("ahprobe: replicate n=%d after %.1fs (%d steps, %d replicate events)"):format(
        rep.n or 0, rep.elapsed or 0, rep.steps or 0, rep.repEvt or 0))
    if rep.err then say("ahprobe: error: " .. tostring(rep.err)) end
    if rep.rows and rep.rows[1] then say("ahprobe: row1 " .. rep.rows[1]) end
    say("ahprobe: saved to db.debug.ahProbe — /reload to keep")
end

local function startPolling(rep, db)
    local last, stable, steps = -1, 0, 0
    local t0 = GetTime()
    rep.repEvt = tonumber(rep.repEvt) or 0
    NSP_AH.poll = rep   -- the watcher counts REPLICATE_ITEM_LIST_UPDATE here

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

    -- 15-minute per-account cooldown (measured by Mastercraft on Forever):
    -- inside the window the server ignores the call and the probe would look
    -- like a dead API, so ask once and remember when.
    local nowT = (type(time) == "function") and time() or 0
    local lastAt = tonumber(db.debug.ahGetAllAt) or 0
    if lastAt > 0 and nowT >= lastAt and (nowT - lastAt) < GETALL_COOLDOWN then
        rep.err = ("cooldown: %ds left of the 15 min per-account window"):format(
            GETALL_COOLDOWN - (nowT - lastAt))
        db.debug.ahProbe = rep
        say("ahprobe: " .. rep.err)
        say("ahprobe: saved to db.debug.ahProbe — /reload to keep")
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
    db.debug.ahGetAllAt = nowT

    running = true
    say("ahprobe: ReplicateItems sent — polling…")
    startPolling(rep, db)
end

-- ── Passive capture: what the player already browses (21.12.2026) ────────────
-- Every search the player runs ships a page of results to the client anyway;
-- reading it costs no extra request and no throttle risk. The probe dumps the
-- field layout of the first few pages (BROWSE_CAPS) and keeps counters after
-- that — the scanner phase will aggregate the same events into daily rows.
local BROWSE_CAPS = 3

local function ensureBrowse(db)
    if type(db.debug) ~= "table" then db.debug = {} end
    local rep = db.debug.ahBrowse
    if type(rep) ~= "table" then
        rep = { events = 0, caps = 0, rows = {} }
        db.debug.ahBrowse = rep
    end
    return rep
end

local function tryNum(fn)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn)
    if not ok then return nil end
    return tonumber(v)
end

local function dumpRows(fn, n)
    local rows = {}
    for i = 1, math.min(n, ROWS_MAX) do
        local ok, res = packCall(fn, i)
        rows[#rows + 1] = ok and fmtFields(res) or ("error " .. tostring(res))
    end
    return rows
end

function NSP_AH.Capture()
    local db = getDB()
    if type(db) ~= "table" then return nil end
    local rep = ensureBrowse(db)
    rep.events = (tonumber(rep.events) or 0) + 1
    rep.lastAt = (type(time) == "function") and time() or 0
    if (tonumber(rep.caps) or 0) >= BROWSE_CAPS then return rep end

    local ah = _G.C_AuctionHouse
    if type(ah) ~= "table" then
        rep.note = "C_AuctionHouse missing"
        return rep
    end

    local sources = {
        { "itemSearch", tryNum(ah.GetNumItemSearchResults), ah.GetItemSearchResultInfo },
        { "commodity", tryNum(ah.GetNumCommoditySearchResults), ah.GetCommoditySearchResultInfo },
    }
    for _, src in ipairs(sources) do
        local name, n, fn = src[1], src[2], src[3]
        if n and n > 0 and type(fn) == "function" then
            rep.source = name
            rep.n = n
            rep.rows = dumpRows(fn, n)
            rep.caps = (tonumber(rep.caps) or 0) + 1
            rep.note = nil
            return rep
        end
    end

    -- Fallback: whatever GetBrowseResults returns with no arguments.
    if type(ah.GetBrowseResults) == "function" then
        local ok, res = packCall(ah.GetBrowseResults)
        if ok and (tonumber(res.n) or 0) > 0 then
            rep.source = "browse"
            rep.n = res.n
            rep.rows = { fmtFields(res) }
            rep.caps = (tonumber(rep.caps) or 0) + 1
            rep.note = nil
            return rep
        end
        rep.note = ok and "browse empty" or ("browse error: " .. tostring(res))
        return rep
    end
    rep.note = "no search-result API"
    return rep
end

-- ── Watcher: the auction events of this build, registered once at load ───────
-- Which of these names exist is exactly what the probe has to find out, so a
-- rejected registration is swallowed and the counters tell the story.
-- REPLICATE_ITEM_LIST_UPDATE is the answer to ReplicateItems (seen in the
-- Auctionator FullScan code on this client); there is no AUCTION_ITEM_UPDATE
-- here — the browse list event is AUCTION_ITEM_LIST_UPDATE.
local EVENTS = { "REPLICATE_ITEM_LIST_UPDATE", "AUCTION_ITEM_LIST_UPDATE",
                 "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }

local function installWatcher()
    if NSP_AH.watchFrame then return end
    if type(CreateFrame) ~= "function" then return end  -- test harness has none
    local f = CreateFrame("Frame")
    for _, ev in ipairs(EVENTS) do
        pcall(function() f:RegisterEvent(ev) end)
    end
    f:SetScript("OnEvent", function(_, event)
        local ok, err = pcall(function()
            local db = getDB()
            if type(db) ~= "table" then return end
            local rep = ensureBrowse(db)
            if event == "AUCTION_HOUSE_SHOW" then
                rep.shown = (tonumber(rep.shown) or 0) + 1
            elseif event == "AUCTION_HOUSE_CLOSED" then
                rep.closed = (tonumber(rep.closed) or 0) + 1
            elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
                -- The answer to ReplicateItems: counted into the running probe
                -- (if any), never treated as a browse page.
                if type(NSP_AH.poll) == "table" then
                    NSP_AH.poll.repEvt = (tonumber(NSP_AH.poll.repEvt) or 0) + 1
                end
            else
                NSP_AH.Capture()
            end
        end)
        if not ok then
            local db = getDB()
            if type(db) == "table" then
                ensureBrowse(db).err = event .. ": " .. tostring(err)
            end
        end
    end)
    NSP_AH.watchFrame = f
end

-- ── CalProbe: игровой календарь (25.12.2026) ────────────────────────────────
--
-- Зачем. Полоса событий на /ah держится на датах, а единственный точный их
-- источник — календарь сервера (C_Calendar). В клиенте Forever API есть
-- (GetMonthInfo, GetNumDayEvents, GetDayEvent — см. docs/client-api-inventory.md),
-- но данные с сервера НЕ замерены: сервер может не присылать праздники вовсе.
-- Поэтому проба максимально защитная:
--   * каждый вызов в pcall — падение одного дня не роняет отчёт;
--   * ошибки кладутся в rep.errors рядом с данными («пусто» и «сломалось» —
--     разные вещи);
--   * отчёт живёт в db.debug.calProbe (белый список NspPruneDebug);
--   * SV пишется на /reload или выходе из игры.
-- После OpenCalendar ответ сервера может прийти с задержкой, поэтому дамп
-- делается дважды: сразу и через 1.5 с (второй помечен afterOpen).
local CAL_MAX_MONTHS = 3      -- текущий + два следующих
local CAL_MAX_ERRORS = 12
local CAL_MAX_EVENTS = 200    -- потолок: календарь может быть забит событиями

local function calCall(name, ...)
    if type(C_Calendar) ~= "table" then return false, "no C_Calendar" end
    local fn = C_Calendar[name]
    if type(fn) ~= "function" then return false, "no C_Calendar." .. name end
    local ok, res = pcall(fn, ...)
    if not ok then return false, tostring(res) end
    return true, res
end

local function calStore(rep)
    local db = getDB()
    if type(db) == "table" then
        if type(db.debug) ~= "table" then db.debug = {} end
        db.debug.calProbe = rep
    end
end

local function calDump()
    local rep = { at = time(), months = {}, errors = {}, events_total = 0 }
    local function noteErr(what, e)
        if #rep.errors < CAL_MAX_ERRORS then
            rep.errors[#rep.errors + 1] = what .. ": " .. tostring(e)
        end
    end
    if type(C_Calendar) ~= "table" then
        rep.err = "C_Calendar отсутствует в клиенте"
        return rep
    end
    for off = 0, CAL_MAX_MONTHS - 1 do
        local okMi, mi = calCall("GetMonthInfo", off)
        if not okMi or type(mi) ~= "table" then
            noteErr("GetMonthInfo(" .. off .. ")", mi)
        else
            local m = {
                off = off,
                year = tonumber(mi.year) or 0,
                month = tonumber(mi.month) or 0,
                numDays = tonumber(mi.numDays) or 0,
                days = {},
            }
            for day = 1, m.numDays do
                local okN, n = calCall("GetNumDayEvents", off, day)
                if okN and type(n) == "number" and n > 0 then
                    local evs = {}
                    for i = 1, n do
                        if rep.events_total >= CAL_MAX_EVENTS then break end
                        local okE, e = calCall("GetDayEvent", off, day, i)
                        if okE and type(e) == "table" then
                            local rec = {
                                title = tostring(e.title or e.name or ""),
                                calType = tostring(e.calendarType or ""),
                                holiday = tostring(e.holiday or ""),
                                startTime = tonumber(e.startTime) or 0,
                                endTime = tonumber(e.endTime) or 0,
                            }
                            -- Описание (25.12.2026): клиент может держать его в
                            -- самой записи дня или отдавать отдельной таблицей
                            -- праздника. Оба источника пробуем молча — если API
                            -- нет, это не ошибка пробы, а «описания нет».
                            local d = e.description or e.desc or e.text
                            if type(d) == "string" and d ~= "" then rec.desc = d:sub(1, 400) end
                            local okH, hi = calCall("GetHolidayInfo", off, day, i)
                            if okH and type(hi) == "table" then
                                local hd = hi.description or hi.desc
                                if type(hd) == "string" and hd ~= "" then rec.hDesc = hd:sub(1, 400) end
                                local hn = hi.name
                                if type(hn) == "string" and hn ~= "" and hn ~= rec.title then
                                    rec.hName = hn:sub(1, 120)
                                end
                            end
                            evs[#evs + 1] = rec
                            rep.events_total = rep.events_total + 1
                        else
                            noteErr("GetDayEvent(" .. off .. "," .. day .. "," .. i .. ")", e)
                        end
                    end
                    if #evs > 0 then
                        m.days[#m.days + 1] = { d = day, events = evs }
                    end
                elseif not okN then
                    noteErr("GetNumDayEvents(" .. off .. "," .. day .. ")", n)
                end
            end
            rep.months[#rep.months + 1] = m
        end
    end
    return rep
end

function NSP_AH.CalProbe()
    local rep = calDump()
    calStore(rep)
    local okOpen = calCall("OpenCalendar")
    if okOpen and type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(1.5, function()
            local rep2 = calDump()
            rep2.afterOpen = true
            calStore(rep2)
            say(("calprobe: after OpenCalendar months=%d events=%d errors=%d"):format(
                #rep2.months, rep2.events_total or 0, #rep2.errors))
        end)
    end
    return rep
end

installWatcher()

return NSP_AH
