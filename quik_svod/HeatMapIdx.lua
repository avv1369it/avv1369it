-- HeatMap.lua : standalone QLua script (Services -> Lua scripts -> Add -> Run)
-- Shows a table of instruments, row color depends on the change vs previous close:
-- green = growth, red = fall, color strength grows with the size of the move.
-- Tickers: either the fixed list WATCH, or (if WATCH is empty) the TOP_N most traded
-- instruments of CLASS_CODE by today's turnover.

local CLASS_CODE = "INDX"       -- MOEX indices; RTS indices: "RTSIDX"
local WATCH      = {}           -- e.g. { "SBER", "GAZP", "LKOH", "GMKN", "YDEX" }
local TOP_N      = 100           -- total rows: half top gainers, half top losers (WATCH empty)
local MIN_TURNOVER = 0    -- skip instruments with turnover below this (rubles)
local FULL_COLOR = 3.0          -- % move at which the color is strongest
local REFRESH_MS = 5000     -- update period, milliseconds
-- Default window position (used only if no saved position yet); WIN_W = 0 -> never move
local WIN_X, WIN_Y, WIN_W, WIN_H = 0, 0, 900, 700
-- Window caption; name your workspace tab the same to try to bind the window to it
local TAB_NAME   = "Heat_map"
local SORT_BY    = "change"     -- "change" (best first), "turnover" or "ticker"

local running = true
local tid = nil

-- Window position is saved to a file next to the script and restored on start
local POS_FILE = getScriptPath() .. "\\" .. "HeatMapIdx_pos.txt"
local function loadPos()
    local f = io.open(POS_FILE, "r")
    if not f then return nil end
    local x, y, w, h = f:read("*a"):match("(-?%d+)%s+(-?%d+)%s+(%d+)%s+(%d+)")
    f:close()
    if x then return tonumber(x), tonumber(y), tonumber(w), tonumber(h) end
end
local lastPos, warned = "", false
local function warn(t) if not warned then warned = true; message("HeatMap pos: " .. t, 2) end end
local function savePos()
    if not tid then return end
    local ok, top, left, bottom, right = pcall(GetWindowRect, tid)
    if not ok then warn("GetWindowRect error: " .. tostring(top)); return end
    if type(top) == "table" then top, left, bottom, right = top.top, top.left, top.bottom, top.right end
    if not (top and left and bottom and right) then warn("GetWindowRect returned nothing"); return end
    if right <= left or bottom <= top then warn("bad rect " .. table.concat({top, left, bottom, right}, ",")); return end
    local s = string.format("%d %d %d %d", left, top, right - left, bottom - top)
    if s == lastPos then return end
    local f, e = io.open(POS_FILE, "w")
    if not f then warn("cannot write " .. POS_FILE .. ": " .. tostring(e)); return end
    f:write(s); f:close(); lastPos = s
end
local warned = false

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

local function applyPos()
    local sx, sy, sw, sh = loadPos()
    if sx then SetWindowPos(tid, sx, sy, sw, sh)
    elseif WIN_W > 0 then SetWindowPos(tid, WIN_X, WIN_Y, WIN_W, WIN_H) end
end

local function createTable()
    tid = AllocTable()
    AddColumn(tid, 1, "Ticker", true, QTABLE_STRING_TYPE, 10)
    AddColumn(tid, 2, "Name", true, QTABLE_STRING_TYPE, 22)
    AddColumn(tid, 3, "Last", true, QTABLE_STRING_TYPE, 12)
    AddColumn(tid, 4, "Change %", true, QTABLE_STRING_TYPE, 12)
    AddColumn(tid, 5, "Turnover, mln", true, QTABLE_STRING_TYPE, 14)
    CreateWindow(tid)
    SetWindowCaption(tid, TAB_NAME)
    applyPos()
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
    if #list == 0 and not warned then
        warned = true
        local found = {}
        for cls in (getClassesList() or ""):gmatch("[^,]+") do
            if cls:upper():find("IND") then found[#found + 1] = cls end
        end
        message("HeatMap: no securities in class " .. CLASS_CODE .. ". Index-like classes: " ..
            table.concat(found, ","), 2)
    end
    local rows = {}
    for _, sec in ipairs(list) do
        local last = num(CLASS_CODE, sec, "LAST")
        if last == 0 then last = num(CLASS_CODE, sec, "CLOSEPRICE") end
        if last == 0 then last = num(CLASS_CODE, sec, "LASTVALUE") end
        local val = num(CLASS_CODE, sec, "VALTODAY")
        if last > 0 and val >= MIN_TURNOVER then
            rows[#rows + 1] = {
                sec = sec, last = last, val = val,
                chg = (function()
                    local c = num(CLASS_CODE, sec, "LASTCHANGE")
                    if c == 0 then c = num(CLASS_CODE, sec, "CHANGE") end
                    return c
                end)(),
            }
        end
    end
    table.sort(rows, function(a, b) return a.chg > b.chg end)
    if #WATCH == 0 and #rows > TOP_N then
        -- half the rows: biggest growth, half: biggest fall
        local up = TOP_N // 2
        local out = {}
        for i = 1, up do out[#out + 1] = rows[i] end
        for i = #rows - (TOP_N - up) + 1, #rows do out[#out + 1] = rows[i] end
        rows = out
    end
    if SORT_BY == "ticker" then
        table.sort(rows, function(a, b) return a.sec < b.sec end)
    elseif SORT_BY == "turnover" then
        table.sort(rows, function(a, b) return a.val > b.val end)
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
        local c = bg(r.chg)
        for col = 1, 5 do SetColor(tid, row, col, c, RGB(0, 0, 0), c, RGB(0, 0, 0)) end
    end
end

function OnStop()
    running = false
    savePos()
    if tid then DestroyTable(tid); tid = nil end
    return 1000
end

function main()
    createTable()
    sleep(500)
    applyPos()   -- QUIK may ignore a position set right after CreateWindow
    while running do
        local ok, err = pcall(draw)
        if not ok then message("HeatMap error: " .. tostring(err), 3) end
        savePos()
        sleep(REFRESH_MS)
    end
    if tid then DestroyTable(tid) end
end
