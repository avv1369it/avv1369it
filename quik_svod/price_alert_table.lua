-- Alert table for QUIK (QLua). No charts needed.
-- Click a cell in columns Ticker / Level 1 / Level 2, type the value, press Enter.
-- IMPORTANT: use the English keyboard layout while typing.
--   Enter = save, Esc = cancel, Delete = clear cell, Backspace = erase a char.
-- Class (TQBR, SPBFUT...) is detected automatically from the ticker.
-- Alerts go to the message window, price_alert.log and straight to Telegram (curl.exe, Windows 10/11).
-- Rows are saved to watchlist.csv and restored on the next start.

local IsRun = true

-- ===== SETTINGS =====
local BOT_TOKEN = "PUT_BOT_TOKEN_HERE"
local CHAT_ID   = "1195052797"
local NLEVELS = 5
local ROWS = 30
local CHECK_MS = 500
local CLASSES = { "TQBR", "SPBFUT", "TQTF", "TQIF", "CETS" }  -- search order
local DELETE_LEVEL_AFTER_ALERT = true
-- ====================

local DIR = getScriptPath()
local LOG_PATH = DIR .. "\\price_alert.log"
local WATCH_PATH = DIR .. "\\watchlist.csv"

local t_id

-- Window position: saved next to the script, restored on start
local POS_FILE = getScriptPath() .. "\\price_alert_table_pos.txt"
local WIN_X, WIN_Y, WIN_W, WIN_H = 100, 100, 1000, 600   -- used until a position is saved
local posLast, posWarned = "", false
local function loadPos()
  local fh = io.open(POS_FILE, "r")
  if not fh then return nil end
  local x, y, w, h = fh:read("*a"):match("(-?%d+)%s+(-?%d+)%s+(%d+)%s+(%d+)")
  fh:close()
  if x then return tonumber(x), tonumber(y), tonumber(w), tonumber(h) end
end
local function applyPos()
  if not t_id then return end
  local x, y, w, h = loadPos()
  if not x then x, y, w, h = WIN_X, WIN_Y, WIN_W, WIN_H end
  SetWindowPos(t_id, x, y, w, h)
end
local function savePos()
  if not t_id then return end
  local ok, top, left, bottom, right = pcall(GetWindowRect, t_id)
  if not ok then return end
  if type(top) == "table" then top, left, bottom, right = top.top, top.left, top.bottom, top.right end
  if not (top and left and bottom and right) or right <= left or bottom <= top then return end
  local s = string.format("%d %d %d %d", left, top, right - left, bottom - top)
  if s == posLast then return end
  local fh, e = io.open(POS_FILE, "w")
  if not fh then
    if not posWarned then posWarned = true; message("Cannot write " .. POS_FILE .. ": " .. tostring(e), 2) end
    return
  end
  fh:write(s); fh:close(); posLast = s
end

local COL_CLASS, COL_SEC, COL_LAST = 1, 2, 3
local COL_L1 = 4                       -- levels occupy columns 4 .. 3+NLEVELS
local COL_STATUS = COL_L1 + NLEVELS
local EDITABLE = { [COL_SEC] = true }
for k = 0, NLEVELS - 1 do EDITABLE[COL_L1 + k] = true end

local rows = {}          -- [i] = {class, sec, l = {[1..NLEVELS]}, prev, status}
local sel = nil          -- {row, col} selected cell
local buf = ""           -- text being typed

local function newRow() return { l = {} } end
for i = 1, ROWS do rows[i] = newRow() end

local function log(text)
    local f = io.open(LOG_PATH, "a")
    if f then f:write(os.date("%Y-%m-%d %H:%M:%S "), text, "\n") f:close() end
end

local function sendTelegram(text)
    if BOT_TOKEN == "PUT_BOT_TOKEN_HERE" then
        log("Telegram skipped: BOT_TOKEN not set")
        return
    end
    -- start /b: do not block the script
    -- curl answer or error goes to tg_response.log (token is never logged)
    local cmd = string.format(
        'start "" /b curl.exe -sS -m 20 --data-urlencode "chat_id=%s" --data-urlencode "text=%s" "https://api.telegram.org/bot%s/sendMessage" >> "%s\\tg_response.log" 2>&1',
        CHAT_ID, text, BOT_TOKEN, DIR)
    os.execute(cmd)
end

local function notify(text)
    message(text, 2)
    log(text)
    sendTelegram(text)
end

local function fmt(v)
    if v == nil then return "" end
    return tostring(v)
end

local function save()
    local f = io.open(WATCH_PATH, "w")
    if not f then return end
    for i = 1, ROWS do
        local r = rows[i]
        if r.sec then
            local parts = { r.class or "", r.sec }
            for k = 1, NLEVELS do parts[#parts + 1] = fmt(r.l[k]) end
            f:write(table.concat(parts, ";"), "\n")
        end
    end
    f:close()
end

local function showRow(i)
    local r = rows[i]
    SetCell(t_id, i, COL_CLASS, r.class or "")
    SetCell(t_id, i, COL_SEC, r.sec or "")
    for k = 1, NLEVELS do SetCell(t_id, i, COL_L1 + k - 1, fmt(r.l[k])) end
    SetCell(t_id, i, COL_STATUS, r.status or "")
    if not r.sec then SetCell(t_id, i, COL_LAST, "") end
end

local function findClass(sec)
    for _, v in ipairs({ sec, sec:upper() }) do
        for _, c in ipairs(CLASSES) do
            local ok, info = pcall(getSecurityInfo, c, v)
            if ok and type(info) == "table" then return c, v end
        end
    end
    return nil
end

local function subscribe(r)
    -- ask QUIK to send price for this instrument even if it is not in any table
    pcall(ParamRequest, r.class, r.sec, "LAST")
end

local function commit()
    if not sel then return end
    local i, c = sel.row, sel.col
    local r = rows[i]
    local text = buf:gsub("^%s+", ""):gsub("%s+$", "")
    if c == COL_SEC then
        if text == "" then
            rows[i] = newRow()
        else
            local class, real = findClass(text)
            if class then
                rows[i] = { class = class, sec = real, l = r.l }
                subscribe(rows[i])
            else
                r.status = "not found"
                SetCell(t_id, i, COL_STATUS, r.status)
            end
        end
    else
        local v = tonumber((text:gsub(",", ".")))
        local key = c - COL_L1 + 1
        if text == "" or v then
            r.l[key] = v
            r.prev = nil
            r.status = r.sec and "watching" or ""
        else
            r.status = "bad number"
        end
    end
    buf = ""
    showRow(i)
    save()
end

local function cancel()
    buf = ""
    if sel then showRow(sel.row) end
end

local function onTable(id, msg, par1, par2)
    if msg == QTABLE_LBUTTONDOWN then
        if sel and buf ~= "" then commit() end
        buf = ""
        if par1 >= 1 and EDITABLE[par2] then
            sel = { row = par1, col = par2 }
        else
            sel = nil
        end
    elseif msg == QTABLE_CHAR then
        if sel and par2 >= 32 and par2 < 127 then
            buf = buf .. string.char(par2)
            SetCell(t_id, sel.row, sel.col, buf .. "_")
        end
    elseif msg == QTABLE_VKEY then
        if not sel then return end
        if par2 == 13 then          -- Enter
            commit()
        elseif par2 == 27 then      -- Esc
            cancel()
        elseif par2 == 8 then       -- Backspace
            buf = buf:sub(1, -2)
            SetCell(t_id, sel.row, sel.col, buf .. "_")
        elseif par2 == 46 then      -- Delete
            buf = ""
            commit()
        end
    elseif msg == QTABLE_CLOSE then
        IsRun = false
    end
end

local function load()
    local f = io.open(WATCH_PATH, "r")
    if not f then return end
    local i = 0
    for line in f:lines() do
        local fields = {}
        for fld in (line .. ";"):gmatch("([^;]*);") do fields[#fields + 1] = fld end
        local class, sec = fields[1], fields[2]
        if sec and sec ~= "" and i < ROWS then
            i = i + 1
            rows[i] = { class = class ~= "" and class or nil, sec = sec, l = {}, status = "watching" }
            for k = 1, NLEVELS do rows[i].l[k] = tonumber(fields[2 + k]) end
            if not rows[i].class then
                local c, real = findClass(sec)
                rows[i].class, rows[i].sec = c, real or sec
            end
            if rows[i].class then subscribe(rows[i]) end
        end
    end
    f:close()
end

local function createTable()
    t_id = AllocTable()
    AddColumn(t_id, COL_CLASS,  "Class",   true, QTABLE_STRING_TYPE, 10)
    AddColumn(t_id, COL_SEC,    "Ticker",  true, QTABLE_STRING_TYPE, 14)
    AddColumn(t_id, COL_LAST,   "Last",    true, QTABLE_STRING_TYPE, 14)
    for k = 1, NLEVELS do
        AddColumn(t_id, COL_L1 + k - 1, "Level " .. k, true, QTABLE_STRING_TYPE, 12)
    end
    AddColumn(t_id, COL_STATUS, "Status",  true, QTABLE_STRING_TYPE, 16)
    CreateWindow(t_id)
    SetWindowCaption(t_id, "Price alerts")
    applyPos()
    SetTableNotificationCallback(t_id, onTable)
    for i = 1, ROWS do
        InsertRow(t_id, -1)
    end
    for i = 1, ROWS do showRow(i) end
end

function OnInit()
    log("Script started")
end

function OnStop()
    IsRun = false
    savePos()
    log("Script stopped")
    if t_id then DestroyTable(t_id) end
    return 1000
end

local function crossed(prev, last, level)
    return level and prev and ((prev < level and last >= level) or (prev > level and last <= level))
end

function main()
    createTable()
    load()
    for i = 1, ROWS do showRow(i) end
    message("Alert table ready", 1)
    sleep(500)
    applyPos()   -- QUIK may ignore a position set right after CreateWindow
    local posTick = 0

    while IsRun do
        for i = 1, ROWS do
            local r = rows[i]
            if r.sec and r.class then
                local p = getParamEx(r.class, r.sec, "LAST")
                local last = p and p.result == "1" and tonumber(p.param_value) or nil
                if last and last > 0 then
                    SetCell(t_id, i, COL_LAST, tostring(last))
                    for key = 1, NLEVELS do
                        if crossed(r.prev, last, r.l[key]) then
                            notify(string.format("ALERT %s: price %s crossed level %s", r.sec, tostring(last), tostring(r.l[key])))
                            r.status = "hit " .. tostring(r.l[key])
                            if DELETE_LEVEL_AFTER_ALERT then r.l[key] = nil end
                            showRow(i)
                            save()
                        end
                    end
                    r.prev = last
                end
            end
        end
        posTick = posTick + 1
        if posTick >= 10 then posTick = 0; savePos() end
        sleep(CHECK_MS)
    end
end
