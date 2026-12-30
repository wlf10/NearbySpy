-- NearbySpy_Census.lua — поиск по ПОЛНОМУ списку игроков сервера.
--
-- Зачем: локальная база окна держит только свежие встречи под потолком
-- REC_CAP (25 000), поэтому поиск по имени находил лишь тех, кого видел сам.
-- Полный список сервера приходит готовым файлом NearbySpy_Data/
-- NearbySpyDataPlayers.lua: фиксированная запись 38 байт, блоки по 2000
-- записей, отсортировано по фолдженному имени. Индекса в памяти нет — поиск
-- бинарный по блокам, память равна размеру строк (14 МБ на 377 тыс. записей).
-- Раскладка записи и генератор — games/wow/scripts/gen_players_datapack.py.
--
-- Раскладка записи (38 байт, всё ASCII):
--   1..26  имя (UTF-8, добито пробелами справа)
--   27..28 индекс мира, base36 (0 = неизвестен)
--   29..30 уровень, base36
--   31     класс, base36 (1-based индекс в classes, 0 = нет)
--   32     фракция: A / H / N
--   33..38 last_seen в минутах, base36

NSP_CENSUS = {}

local NAME_W = 26

-- Тот же fold, что NspFoldCase (NearbySpy.lua), но локальный: модуль не зависит
-- от порядка загрузки файлов и работает в тестовых срезах. string.lower в
-- Lua 5.1 кириллицу не трогает, поэтому таблица пар явная.
local FOLD
local function Fold(s)
    s = tostring(s or "")
    if FOLD == nil then
        FOLD = {}
        local up = "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
        local lo = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
        for i = 1, #up, 2 do
            FOLD[up:sub(i, i + 1)] = lo:sub(i, i + 1)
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
            out[#out + 1] = FOLD[pair] or pair
            i = i + 2
        end
    end
    return table.concat(out)
end

NSP_CENSUS.Fold = Fold

-- Источник данных: глобал из аддона NearbySpy_Data (грузится после NearbySpy,
-- поэтому читаем его В МОМЕНТ ВЫЗОВА, а не на загрузке файла).
local function Data()
    local d = _G and _G.NearbySpyDataPlayers
    if type(d) ~= "table" or type(d.blocks) ~= "table" then return nil end
    if (tonumber(d.total) or 0) <= 0 then return nil end
    return d
end

function NSP_CENSUS.Ready()
    return Data() ~= nil
end

function NSP_CENSUS.Total()
    local d = Data()
    return (d and tonumber(d.total)) or 0
end

function NSP_CENSUS.Generated()
    local d = Data()
    return (d and tonumber(d.generated)) or 0
end

-- Запись номер i (0-based): блок и 1-based смещение в нём. nil — за границей
-- данных (хвостовой блок короче PER_BLOCK, это норма).
local function RecAt(d, i)
    local per = tonumber(d.perBlock) or 2000
    local w = tonumber(d.width) or 38
    local blk = d.blocks[math.floor(i / per) + 1]
    if type(blk) ~= "string" then return nil end
    local off = (i % per) * w + 1
    if off + w - 1 > #blk then return nil end
    return blk, off
end

local function RecName(blk, off)
    local nm = blk:sub(off, off + NAME_W - 1)
    return (nm:gsub("%s+$", ""))
end

-- Запись в ту же форму, что строка списка: класс — файл-ключ (WARRIOR),
-- фракция — файл-ключ (Alliance/Horde) или nil, lastSeen — секундами.
function NSP_CENSUS.Decode(d, blk, off)
    local w = tonumber(d.width) or 38
    local raw = blk:sub(off, off + w - 1)
    if #raw < w then return nil end
    local name = (raw:sub(1, NAME_W):gsub("%s+$", ""))
    local ridx = tonumber(raw:sub(27, 28), 36) or 0
    local lvl = tonumber(raw:sub(29, 30), 36) or 0
    local cidx = tonumber(raw:sub(31, 31), 36) or 0
    local fs = raw:sub(32, 32)
    local mins = tonumber(raw:sub(33, 38), 36) or 0
    local realms = (type(d.realms) == "table" and d.realms) or {}
    local classes = (type(d.classes) == "table" and d.classes) or {}
    local faction = nil
    if fs == "A" then faction = "Alliance" elseif fs == "H" then faction = "Horde" end
    return {
        name = name,
        realm = (ridx > 0 and realms[ridx]) or "",
        level = lvl,
        class = (cidx > 0 and classes[cidx]) or "",
        faction = faction,
        lastSeen = mins * 60,
        source = "census",
    }
end

-- NSP_CENSUS.Find(query, limit) — игроки сервера, чьё имя начинается с query.
-- Возвращает массив записей (в порядке сортировки) или пустую таблицу.
-- Список отсортирован по фолдженному имени, поэтому ищем нижнюю границу
-- бинарным поиском (log2(377k) ≈ 19 сравнений) и идём вперёд до конца префикса.
function NSP_CENSUS.Find(query, limit)
    local d = Data()
    if not d then return {} end
    local q = Fold(query)
    q = q:gsub("^%s+", ""):gsub("%s+$", "")
    if q == "" then return {} end
    limit = tonumber(limit) or 100
    local total = tonumber(d.total) or 0

    local lo, hi = 0, total
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        local blk, off = RecAt(d, mid)
        if not blk then break end
        if Fold(RecName(blk, off)) < q then lo = mid + 1 else hi = mid end
    end

    local out = {}
    local qn = #q
    local i = lo
    while i < total and #out < limit do
        local blk, off = RecAt(d, i)
        if not blk then break end
        local fn = Fold(RecName(blk, off))
        if fn:sub(1, qn) ~= q then break end
        local rec = NSP_CENSUS.Decode(d, blk, off)
        if rec then out[#out + 1] = rec end
        i = i + 1
    end
    return out
end

-- Точное совпадение по имени (фолд), первое из найденных — для перехода к
-- карточке по имени, когда локальной записи нет.
function NSP_CENSUS.ByName(name)
    local hits = NSP_CENSUS.Find(name, 20)
    local q = Fold(name)
    for i = 1, #hits do
        if Fold(hits[i].name) == q then return hits[i] end
    end
    return nil
end
