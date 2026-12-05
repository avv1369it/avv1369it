-- HeatMap.lua : standalone QLua script (Services -> Lua scripts -> Add -> Run)
-- FUTURES version (SPBFUT). Shows a table of instruments, row color depends on the change vs previous close:
-- green = growth, red = fall, color strength grows with the size of the move.
-- Tickers: either the fixed list WATCH, or (if WATCH is empty) the TOP_N most traded
-- instruments of CLASS_CODE by today's turnover.

local CLASS_CODE = "SPBFUT"
local WATCH      = {}           -- e.g. { "SiH6", "BRG6", "RIH6" } (your contract codes)
local TOP_N      = 30           -- used only when WATCH is empty
local FULL_COLOR = 3.0          -- % move at which the color is strongest
local REFRESH_MS = 5000     -- update period, milliseconds
local SORT_BY    = "change"     -- "change" (best first), "turnover" or "ticker"

local running = true
local tid = nil

local function num(class, sec, par)
    local ok, r = pcall(getParamEx, class, sec, par)
    if ok and type(r) == "table" then return tonumber(r.param_value) or 0 end
    return 0
end

local function name(class, sec)
    local ok, r = pcall(getParamEx, class, sec, "SHORTNAME")
    if ok and type(r) == "table" and r.param_image and r.param_image ~= "" then return r.param_image end
    return sec
end

-- background color by change in percent
local function bg(p)
    local k = math.min(math.abs(p) / FULL_COLOR, 1)
    local base = 235 - math.floor(k * 130)        -- 235 (almost white) .. 105
    local full = 255 - math.floor(k * 55)
    if p > 0 then return RGB(base, full, base) end
    if p < 0 then return RGB(full, base, base) end
    return RGB(235, 235, 235)
end

local function createTable()
    tid = AllocTable()
    AddColumn(tid, 1, "Ticker", true, QTABLE_STRING_TYPE, 10)
    AddColumn(tid, 2, "Name", true, QTABLE_STRING_TYPE, 22)
    AddColumn(tid, 3, "Last", true, QTABLE_STRING_TYPE, 12)
    AddColumn(tid, 4, "Change %", true, QTABLE_STRING_TYPE, 12)
    AddColumn(tid, 5, "Turnover, mln", true, QTABLE_STRING_TYPE, 14)
    AddColumn(tid, 6, "Open interest", true, QTABLE_STRING_TYPE, 14)
    AddColumn(tid, 7, "Expiry", true, QTABLE_STRING_TYPE, 12)
    CreateWindow(tid)
    SetWindowCaption(tid, "HeatMap futures")
    SetWindowPos(tid, 50, 50, 800, 700)
    SetTableNotificationCallback(tid, function(t, msg)
        if msg == QTABLE_CLOSE then running = false end
        return 1
    end)
end

local function collect()
    local list = WATCH
    if #list == 0 then
        local s = getClassSecurities(CLASS_CODE) or ""
        list = {}
        for code in s:gmatch("[^,]+") do list[#list + 1] = code end
    end
    local rows = {}
    for _, sec in ipairs(list) do
        local last = num(CLASS_CODE, sec, "LAST")
        if last > 0 then
            rows[#rows + 1] = {
                sec = sec, last = last,
                chg = num(CLASS_CODE, sec, "LASTCHANGE"),
                val = num(CLASS_CODE, sec, "VALTODAY"),
                oi = num(CLASS_CODE, sec, "NUMCONTRACTS"),
                mat = num(CLASS_CODE, sec, "MAT_DATE"),
            }
        end
    end
    if SORT_BY == "change" then
        table.sort(rows, function(a, b) return a.chg > b.chg end)
    elseif SORT_BY == "ticker" then
        table.sort(rows, function(a, b) return a.sec < b.sec end)
    else
        table.sort(rows, function(a, b) return a.val > b.val end)
    end
    if #WATCH == 0 and SORT_BY ~= "turnover" then
        -- keep the TOP_N by turnover, then sort the selection
        local byVal = {}
        for i, r in ipairs(rows) do byVal[i] = r end
        table.sort(byVal, function(a, b) return a.val > b.val end)
        local keep = {}
        for i = 1, math.min(TOP_N, #byVal) do keep[byVal[i]] = true end
        local out = {}
        for _, r in ipairs(rows) do if keep[r] then out[#out + 1] = r end end
        rows = out
    elseif #WATCH == 0 then
        for i = #rows, TOP_N + 1, -1 do rows[i] = nil end
    end
    return rows
end

local function draw()
    local rows = collect()
    -- update rows in place (no Clear) to avoid flicker
    local have = GetTableSize(tid) or 0
    for _ = have + 1, #rows do InsertRow(tid, -1) end
    for row = have, #rows + 1, -1 do DeleteRow(tid, row) end
    for row, r in ipairs(rows) do
        SetCell(tid, row, 1, r.sec)
        SetCell(tid, row, 2, name(CLASS_CODE, r.sec))
        SetCell(tid, row, 3, string.format("%.4g", r.last))
        SetCell(tid, row, 4, string.format("%+.2f%%", r.chg))
        SetCell(tid, row, 5, string.format("%.1f", r.val / 1e6))
        SetCell(tid, row, 6, string.format("%d", r.oi))
        SetCell(tid, row, 7, r.mat > 0 and string.format("%02d.%02d.%04d", r.mat % 100, r.mat // 100 % 100, r.mat // 10000) or "")
        local c = bg(r.chg)
        for col = 1, 7 do SetColor(tid, row, col, c, RGB(0, 0, 0), c, RGB(0, 0, 0)) end
    end
end

function OnStop()
    running = false
    return 1000
end

function main()
    createTable()
    while running do
        local ok, err = pcall(draw)
        if not ok then message("HeatMap error: " .. tostring(err), 3) end
        sleep(REFRESH_MS)
    end
    if tid then DestroyTable(tid) end
end
