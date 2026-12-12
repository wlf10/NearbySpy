-- NearbySpy_Talents: разбор строки талантов и данные для отрисовки дерева.
--
-- Зачем свой декодер. В этом клиенте нет `C_Traits.ParseImportString` (проверено
-- по его же списку API: C_Traits на месте весь, 53 функции, а разбора строки
-- среди них нет). Поэтому строку билда разбираем сами. Формат снят не на глаз, а
-- из клиентских файлов:
--
--   Blizzard_ClassTalentImportExport.lua — спецификация
--   Blizzard_SharedXMLBase/ExportUtil.lua — кодирование
--
-- Каждый СИМВОЛ строки несёт 6 бит, МЛАДШИМИ вперёд, поэтому обычный base64
-- такие строки портит: данные не выровнены по байтам и длина произвольна.
--
-- Раскладка потока:
--   заголовок 152 бита: version(8) specID(16) treeHash(16 x 8)
--   далее для КАЖДОГО узла в порядке NSP_TALENTS_DATA.order[spec]:
--     selected(1)
--       purchased(1)
--         partial(1) -> если 1: ranks(6)
--         choice(1)  -> если 1: entry(2)
--
-- `partial=0` у выбранного узла значит «вкачан максимум»: ранг без maxRanks не
-- восстановить, отсюда зависимость от таблицы max (тоже данные клиента).
--
-- Эталон на стороне сайта: site/talents.go (тот же алгоритм на Go). Совпадение
-- с ним проверяет tests/test_talents_decode.py на живых строках билдов.

NSP_TALENTS = NSP_TALENTS or {}
NSP_TALENTS.ALPHA = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- Позиции символов алфавита: таблица вместо поиска в строке (декодирование идёт
-- на каждую карточку, а строка билда бывает на 200+ символов).
local ALPHA_INDEX = {}
for i = 1, #NSP_TALENTS.ALPHA do
    ALPHA_INDEX[NSP_TALENTS.ALPHA:sub(i, i)] = i - 1
end
NSP_TALENTS.ALPHA_INDEX = ALPHA_INDEX

-- NSP_TALENTS.Reader(s) — поток 6-битных символов, младшие биты первыми.
-- Возвращает таблицу с pos/total и методом Extract(width) -> value, ok.
function NSP_TALENTS.Reader(s)
    if type(s) ~= "string" or s == "" then return nil end
    local vals, n = {}, 0
    for i = 1, #s do
        local v = ALPHA_INDEX[s:sub(i, i)]
        if v == nil then return nil end   -- не наш алфавит: это не строка талантов
        n = n + 1
        vals[n] = v
    end
    if n == 0 then return nil end
    local r = { vals = vals, pos = 0, total = 6 * n }
    function r.Extract(self, width)
        if self.pos + width > self.total then return 0, false end
        local out, got, left = 0, 0, width
        while left > 0 do
            local idx = math.floor(self.pos / 6) + 1
            local off = self.pos % 6
            local take = 6 - off
            if take > left then take = left end
            local chunk = math.floor((self.vals[idx] or 0) / (2 ^ off)) % (2 ^ take)
            out = out + chunk * (2 ^ got)
            got = got + take
            self.pos = self.pos + take
            left = left - take
        end
        return out, true
    end
    return r
end

-- NSP_TALENTS.Header(s) -> version, specID, hashBytes | nil
-- Заголовок читается отдельно: по нему видно, к какому спеку относится строка,
-- даже если справочника для этого спека у нас нет.
function NSP_TALENTS.Header(s)
    local r = NSP_TALENTS.Reader(s)
    if not r or r.total < 152 then return nil end
    local ver, ok = r.Extract(r, 8)
    if not ok then return nil end
    local spec, ok2 = r.Extract(r, 16)
    if not ok2 or spec <= 0 then return nil end
    local nz = 0
    for _ = 1, 16 do
        local b, ok3 = r.Extract(r, 8)
        if not ok3 then return nil end
        if b ~= 0 then nz = nz + 1 end
    end
    return ver, spec, nz
end

-- NSP_TALENTS.Decode(s) -> { {id=, rank=, max=, granted=}, ... } | nil
-- nil означает «разобрать не удалось» (нет справочника, битая строка, поток
-- разъехался) — и это НЕ то же самое, что «талантов нет»: приёмник обязан
-- отличать эти случаи, иначе пустой разбор затирал бы уже сохранённый билд.
function NSP_TALENTS.Decode(s, data)
    data = data or NSP_TALENTS_DATA
    if type(data) ~= "table" then return nil end
    local version, spec = NSP_TALENTS.Header(s)
    if not version then return nil end
    local order = data.order and data.order[spec]
    local maxes = data.max and data.max[spec]
    if type(order) ~= "table" or #order == 0 then return nil end
    local r = NSP_TALENTS.Reader(s)
    if not r then return nil end
    r.Extract(r, 8)                 -- версия
    r.Extract(r, 16)                -- specID
    for _ = 1, 16 do r.Extract(r, 8) end   -- хэш дерева

    local out = {}
    for i = 1, #order do
        local selected, ok = r.Extract(r, 1)
        if not ok then return nil end
        if selected == 1 then
            local nodeID = order[i]
            local maxRank = tonumber(maxes and maxes[i]) or 1
            if maxRank < 1 then maxRank = 1 end
            local purchased, ok2 = r.Extract(r, 1)
            if not ok2 then return nil end
            if purchased == 0 then
                -- granted: выдан игрой, очков не стоит
                out[#out + 1] = { id = nodeID, rank = 1, max = maxRank, granted = true }
            else
                local partial, ok3 = r.Extract(r, 1)
                if not ok3 then return nil end
                local rank = maxRank
                if partial == 1 then
                    local got
                    rank, got = r.Extract(r, 6)
                    if not got then return nil end
                end
                local choice, ok4 = r.Extract(r, 1)
                if not ok4 then return nil end
                if choice == 1 then
                    local _, ok5 = r.Extract(r, 2)
                    if not ok5 then return nil end
                end
                out[#out + 1] = { id = nodeID, rank = rank, max = maxRank }
            end
        end
    end
    return out, spec, version
end

-- NSP_TALENTS.Spent(list) — сколько очков вложено (granted не считаем).
function NSP_TALENTS.Spent(list)
    local sum = 0
    if type(list) ~= "table" then return 0 end
    for _, t in ipairs(list) do
        if not t.granted then sum = sum + (tonumber(t.rank) or 0) end
    end
    return sum
end

-- NSP_TALENTS.Geometry(spec, data) — раскладка дерева для спека (три ветви).
function NSP_TALENTS.Geometry(spec, data)
    data = data or NSP_TALENTS_DATA
    local g = data and data.geom and data.geom[tonumber(spec) or spec]
    if type(g) ~= "table" then return nil end
    return g
end

-- NSP_TALENTS.NodeIndex(spec, data) — «id узла -> узел раскладки» одним проходом,
-- чтобы отрисовка не искала узел в трёх ветвях на каждый талант.
function NSP_TALENTS.NodeIndex(spec, data)
    local g = NSP_TALENTS.Geometry(spec, data)
    if not g then return nil end
    local index = {}
    for _, tree in ipairs(g.trees or {}) do
        for _, node in ipairs(tree.nodes or {}) do
            index[node[1]] = node
        end
    end
    return index, g
end

-- NSP_TALENTS.RankOf(list) — карта «id узла -> {rank, max, granted}».
function NSP_TALENTS.RankOf(list)
    local map = {}
    if type(list) ~= "table" then return map end
    for _, t in ipairs(list) do
        map[t.id] = { rank = t.rank, max = t.max, granted = t.granted and true or false }
    end
    return map
end
