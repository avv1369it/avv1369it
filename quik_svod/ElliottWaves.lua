-- Elliott waves (auto), indicator for the price chart.
-- ZigZag by ATR -> search for 5-wave impulse (1-2-3-4-5) and 3-wave correction (A-B-C).
-- Impulse: blue line, correction: orange line, other zigzag legs: gray thin line.
-- Marking is formal (rules only), a leg is drawn after its end pivot is confirmed (ATR reversal).
-- Not a trading signal.

Settings = {
    Name = "ElliottWaves",
    ['1. ATR period']          = 0,    -- 0 = from the preset of the chart interval
    ['2. ATR multiplier']      = 0,    -- 0 = from the preset; reversal size in ATR, bigger = larger waves
    ['3. Chart tag for labels'] = "",  -- chart identifier to show 1-5 / A-B-C labels; empty = no labels
    ['4. Bars to analyze']     = 0,    -- 0 = from the preset; only the last N bars are marked
    ['5. Start date DD.MM.YYYY'] = "", -- empty = last N bars; otherwise analysis starts from this date/time
    ['6. Start time HH:MM']      = "00:00",
    line = {
        { Name = "ZigZag",     Type = TYPE_LINE, Width = 1, Color = RGB(150, 150, 150) },
        { Name = "Impulse",    Type = TYPE_LINE, Width = 3, Color = RGB(0, 90, 255) },
        { Name = "Correction", Type = TYPE_LINE, Width = 3, Color = RGB(255, 140, 0) },
    }
}

local function say(t) pcall(message, "Elliott: " .. t, 1) end

-- Presets by chart interval (minutes; day = 1440, week = 10080, month = 43200): {ATR period, multiplier}.
-- Starting values, not optimized: tune the multiplier on your instrument.
local PRESETS = {
    { max = 1,     name = "1 min",       period = 14, mult = 3.5, bars = 500 },
    { max = 5,     name = "5 min",       period = 14, mult = 3, bars = 400 },
    { max = 15,    name = "15 min",      period = 14, mult = 2.5, bars = 300 },
    { max = 60,    name = "1 hour",      period = 14, mult = 2.5, bars = 250 },
    { max = 240,   name = "4 hours",     period = 14, mult = 2.5, bars = 200 },
    { max = 1440,  name = "day",         period = 14, mult = 2.5, bars = 200 },
    { max = 10080, name = "week",        period = 10, mult = 2, bars = 150 },
    { max = 1e9,   name = "month",       period = 6,  mult = 1.5, bars = 100 },
}
local userPeriod, userMult, userBars = 0, 0, 0
local bars = 300
local period, mult, tag = 14, 3, ""

local function applyPreset()
    local ok, info = pcall(getDataSourceInfo)
    local iv = ok and type(info) == "table" and tonumber(info.interval) or 15
    if iv == -1 then iv = 1440 elseif iv == -2 then iv = 10080 elseif iv == -3 then iv = 43200 end
    for _, pr in ipairs(PRESETS) do
        if iv <= pr.max then
            period = userPeriod > 0 and userPeriod or pr.period
            mult = userMult > 0 and userMult or pr.mult
            bars = userBars > 0 and userBars or pr.bars
            say(string.format("interval=%s -> preset %s: ATR period %s, multiplier %s, last %s bars", tostring(iv), pr.name, period, mult, bars))
            return
        end
    end
end
local P, atr, dir, ext, hi, lo
local lastUsed, pending
local started = false
local firstBar = 2
local startDate, startTime = "", "00:00"

local function barTs(i)
    local t = T(i)
    return os.time({ year = t.year, month = t.month, day = t.day, hour = t.hour, min = t.min, sec = t.sec })
end

-- first bar not earlier than the user start date/time; nil if not set or invalid
local function startBar()
    local d, m, y = tostring(startDate):match("^(%d%d?)%.(%d%d?)%.(%d%d%d%d)$")
    if not d then
        if tostring(startDate) ~= "" then say("start date format must be DD.MM.YYYY, using last N bars") end
        return nil
    end
    local hh, mm = tostring(startTime):match("^(%d%d?):(%d%d)$")
    local ts = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(hh) or 0, min = tonumber(mm) or 0, sec = 0 })
    local lo, hi = 1, Size()
    while lo < hi do
        local mid = (lo + hi) // 2
        if barTs(mid) < ts then lo = mid + 1 else hi = mid end
    end
    return lo
end


local function reset()
    P, atr, dir = {}, nil, 0
    vals = { {}, {}, {} }
    ext = nil
    hi, lo = nil, nil
    lastUsed, pending = 0, nil
    if tag ~= "" then pcall(DelAllLabels, tag) end
end

local vals = { {}, {}, {} }

local function seg(series, a, b)
    local n = b.i - a.i
    if n <= 0 then return end
    for k = a.i, b.i do
        local v = a.p + (b.p - a.p) * (k - a.i) / n
        vals[series][k] = v
        SetValue(k, series, v)
    end
end

local function label(pv, text, above)
    if tag == "" then return end
    local t = T(pv.i)
    pcall(AddLabel, tag, {
        TEXT = text,
        YVALUE = pv.p,
        DATE = t.year * 10000 + t.month * 100 + t.day,
        TIME = t.hour * 10000 + t.min * 100 + t.sec,
        ALIGNMENT = above and "TOP" or "BOTTOM",
        R = 0, G = 0, B = 0,
        FONT_FACE_NAME = "Arial", FONT_HEIGHT = 12,
    })
end

local function isHigh(pv) return pv.t == "H" end

local function onPivot()
    local n = #P
    local pv = P[n]
    seg(1, P[n - 1] or pv, pv)

    if pending and n == pending.k + 3 then
        local s, q = pending.s, { P[n - 3], P[n - 2], P[n - 1], P[n] }
        local ok = s * q[2].p < s * q[1].p and s * q[3].p > s * q[2].p
            and s * q[3].p <= s * q[1].p and s * q[4].p < s * q[2].p
        if ok then
            for j = n - 3, n - 1 do seg(3, P[j], P[j + 1]) end
            local names = { "A", "B", "C" }
            for j = 2, 4 do label(q[j], names[j - 1], isHigh(q[j])) end
            lastUsed = n
        end
        pending = nil
        if ok then return end
    end
    if pending then return end

    if n - 5 >= math.max(lastUsed, 1) then
        local p = {}
        for j = 0, 5 do p[j] = P[n - 5 + j] end
        local s = (p[0].t == "L") and 1 or -1
        local v = function(j) return s * p[j].p end
        local w1, w3, w5 = v(1) - v(0), v(3) - v(2), v(5) - v(4)
        if w1 > 0 and w3 > 0 and w5 > 0 and v(2) > v(0) and v(4) > v(1)
            and v(3) > v(1) and v(5) > v(3) and w3 > math.min(w1, w5) then
            for j = 0, 4 do seg(2, p[j], p[j + 1]) end
            for j = 1, 5 do label(p[j], tostring(j), isHigh(p[j])) end
            lastUsed = n
            pending = { k = n, s = s }
        end
    end
end

local function addPivot(i, price, t)
    P[#P + 1] = { i = i, p = price, t = t }
    onPivot()
end

function Init()
    local S = Settings
    userPeriod = tonumber(S['1. ATR period']) or 0
    userMult = tonumber(S['2. ATR multiplier']) or 0
    userBars = tonumber(S['4. Bars to analyze']) or 0
    startDate = tostring(S['5. Start date DD.MM.YYYY'] or "")
    startTime = tostring(S['6. Start time HH:MM'] or "00:00")
    tag = tostring(S['3. Chart tag for labels'] or "")
    started = false
    return 3
end

function OnCalculate(index)
    if not started then
        started = true
        applyPreset()
        reset()
        local sb = startBar()
        if sb then
            firstBar = math.max(2, sb)
            say("analysis starts at bar " .. firstBar .. " (" .. startDate .. " " .. startTime .. ")")
        else
            firstBar = math.max(2, Size() - bars + 1)
        end
    end
    if index < firstBar then return nil, nil, nil end
    local function out() return vals[1][index], vals[2][index], vals[3][index] end

    local h, l, c1 = H(index), L(index), C(index - 1)
    local tr = math.max(h - l, math.abs(h - c1), math.abs(l - c1))
    atr = atr and (atr + (tr - atr) / period) or tr
    local thr = atr * mult

    if dir == 0 then
        if not hi or h > hi.p then hi = { i = index, p = h } end
        if not lo or l < lo.p then lo = { i = index, p = l } end
        if h - lo.p >= thr and lo.i < index then
            addPivot(lo.i, lo.p, "L")
            dir, ext = 1, { i = index, p = h }
        elseif hi.p - l >= thr and hi.i < index then
            addPivot(hi.i, hi.p, "H")
            dir, ext = -1, { i = index, p = l }
        end
    elseif dir == 1 then
        if h > ext.p then
            ext = { i = index, p = h }
        elseif ext.p - l >= thr then
            addPivot(ext.i, ext.p, "H")
            dir, ext = -1, { i = index, p = l }
        end
    else
        if l < ext.p then
            ext = { i = index, p = l }
        elseif h - ext.p >= thr then
            addPivot(ext.i, ext.p, "L")
            dir, ext = 1, { i = index, p = h }
        end
    end
    return out()
end
