-- ManualWaves: manual Elliott wave marking from chart labels.
-- 1. In the chart settings set an identifier for the price chart and put it into '1. Chart tag'.
-- 2. Place labels (right click on the chart -> add label) at the wave points and type the text:
--    0 1 2 3 4 5  (impulse)   A B C  (correction).  Point 0 is optional.
-- 3. The indicator joins the labels in time order: a leg ending at 1..5 is an impulse (blue),
--    a leg ending at A/B/C is a correction (orange). Line width and label font depend on the
--    chart interval (15 min and below, 1 hour, 4 hours, day, week, month).
-- Labels stay in the chart; the lines are rebuilt about once per second.

local TAG_NAME = "1. Chart tag"

local DEGREES = {
    { max = 15,    name = "15 min",  width = 1, font = 10 },
    { max = 60,    name = "1 hour",  width = 2, font = 11 },
    { max = 240,   name = "4 hours", width = 2, font = 12 },
    { max = 1440,  name = "day",     width = 3, font = 14 },
    { max = 10080, name = "week",    width = 4, font = 16 },
    { max = 1e9,   name = "month",   width = 5, font = 18 },
}

Settings = {
    Name = "ManualWaves",
    [TAG_NAME] = "",
    ['2. Restyle labels (1/0)'] = 1,   -- set label font by interval
    line = {},
}
for _, d in ipairs(DEGREES) do
    -- QUIK joins separate parts of one line, so every wave group gets its own line (3 per kind, used in turn)
    for k = 1, 3 do
        table.insert(Settings.line, { Name = "Impulse " .. d.name .. " #" .. k, Type = TYPE_LINE, Width = d.width, Color = RGB(0, 90, 255) })
    end
    for k = 1, 3 do
        table.insert(Settings.line, { Name = "Correction " .. d.name .. " #" .. k, Type = TYPE_LINE, Width = d.width, Color = RGB(255, 140, 0) })
    end
end

local MAX_LABEL_ID = 500
local tag, restyle = "", true
local degree, nlines = 1, #Settings.line
local drawn = {}      -- [series] = { [index] = true }
local lastScan = -10
local lastSig = nil
local started = false

local function say(t) pcall(message, "ManualWaves: " .. t, 1) end

local function pickDegree()
    local ok, info = pcall(getDataSourceInfo)
    local iv = ok and type(info) == "table" and tonumber(info.interval) or 15
    if iv == -1 then iv = 1440 elseif iv == -2 then iv = 10080 elseif iv == -3 then iv = 43200 end
    for k, d in ipairs(DEGREES) do
        if iv <= d.max then degree = k; say("interval " .. tostring(iv) .. " -> " .. d.name); return end
    end
end

local function barTime(i)
    local t = T(i)
    return os.time({ year = t.year, month = t.month, day = t.day, hour = t.hour, min = t.min, sec = t.sec })
end

-- first bar whose time is >= ts (last bar if ts is later)
local function findBar(ts)
    local lo, hi = 1, Size()
    while lo < hi do
        local mid = (lo + hi) // 2
        if barTime(mid) < ts then lo = mid + 1 else hi = mid end
    end
    return lo
end

local function parseText(s)
    s = tostring(s or ""):upper():gsub("[%s%(%)%[%]]", "")
    if s:match("^[0-5]$") then return "I", s end
    if s:match("^[ABC]$") then return "C", s end
    return nil
end

local function clearDrawn()
    for s, set in pairs(drawn) do
        for i in pairs(set) do SetValue(i, s, nil) end
    end
    drawn = {}
end

local function put(series, i, v)
    SetValue(i, series, v)
    drawn[series] = drawn[series] or {}
    drawn[series][i] = v
end

local function segment(series, a, b)
    local n = b.i - a.i
    if n <= 0 then return end
    for k = a.i, b.i do put(series, k, a.p + (b.p - a.p) * (k - a.i) / n) end
end

local function scan()
    local pts, total = {}, 0
    for id = 1, MAX_LABEL_ID do
        local ok, p = pcall(GetLabelParams, tag, id)
        if ok and type(p) == "table" then
            total = total + 1
            local kind, txt = parseText(p.text or p.TEXT)
            local price, d, tm = tonumber(p.yvalue), tonumber(p.date), tonumber(p.time) or 0
            if kind and price and d then
                local ts = os.time({
                    year = d // 10000, month = d // 100 % 100, day = d % 100,
                    hour = tm // 10000, min = tm // 100 % 100, sec = tm % 100 })
                pts[#pts + 1] = { id = id, kind = kind, txt = txt, p = price, ts = ts }
            end
        end
    end
    local sig = #pts .. ":" .. total
    if sig ~= lastSig then
        lastSig = sig
        say("labels on chart '" .. tag .. "': " .. total .. ", recognized (0-5, A-C): " .. #pts)
    end
    table.sort(pts, function(x, y) if x.ts ~= y.ts then return x.ts < y.ts end return x.id < y.id end)
    for _, q in ipairs(pts) do q.i = findBar(q.ts) end

    clearDrawn()
    local base = (degree - 1) * 6
    local runs, lastEnd = { I = 0, C = 0 }, { I = nil, C = nil }
    -- join only logical neighbours (0>1>2>3>4>5>A>B>C>1), so separate waves never get linked
    local NEXT = { ["0"] = "1", ["1"] = "2", ["2"] = "3", ["3"] = "4", ["4"] = "5",
                   ["5"] = "A", A = "B", B = "C", C = "1" }
    for k = 2, #pts do
        local a, b = pts[k - 1], pts[k]
        if NEXT[a.txt] == b.txt then
            local kind = b.kind
            if lastEnd[kind] ~= a then runs[kind] = runs[kind] + 1 end
            lastEnd[kind] = b
            local series = base + (kind == "I" and 0 or 3) + (runs[kind] - 1) % 3 + 1
            segment(series, a, b)
        end
    end

    if restyle then
        for _, q in ipairs(pts) do
            pcall(SetLabelParams, tag, q.id, {
                TEXT = q.txt, YVALUE = q.p,
                FONT_FACE_NAME = "Arial", FONT_HEIGHT = DEGREES[degree].font,
            })
        end
    end
end

function Init()
    tag = tostring(Settings[TAG_NAME] or "")
    restyle = (tonumber(Settings['2. Restyle labels (1/0)']) or 1) ~= 0
    started = false
    drawn = {}
    return nlines
end

function OnChangeSettings()
    started = false
    lastSig = nil
    lastScan = -10
end

function OnCalculate(index)
    -- read settings here as well: QUIK may apply edited values after Init
    tag = tostring(Settings[TAG_NAME] or "")
    restyle = (tonumber(Settings['2. Restyle labels (1/0)']) or 1) ~= 0
    if not started then
        started = true
        pickDegree()
        say("v3 (line per wave group), chart tag = '" .. tag .. "'")
        if tag == "" then say("set '1. Chart tag' (chart identifier) in the indicator settings") end
    end
    if tag ~= "" and index == Size() then
        local now = os.clock()
        if now - lastScan >= 1 then
            lastScan = now
            local ok, err = pcall(scan)
            if not ok then say("error: " .. tostring(err)) end
        end
    end
    local res = {}
    for s = 1, nlines do res[s] = drawn[s] and drawn[s][index] or nil end
    return table.unpack(res, 1, nlines)
end
