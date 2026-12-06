-- AlertManager.lua : price alert manager for QUIK (script, not indicator)
-- Services -> Lua scripts -> Add -> Run.
-- Main window "Alert manager": first row has buttons [Settings] [Add] [Pause all].
-- [Settings] opens the second table where the selected alert is edited by clicks.
-- Alerts are saved automatically to alerts_data.lua (next to this script).
-- (no text input in QLua tables: ticker/field/condition are cycled by clicks,
--  level is changed by buttons; tickers to choose from are listed in WATCH)

----------------------------- SETTINGS -----------------------------
local CHECK_MS   = 1000
local POPUP      = true      -- show message() popup on alert
local SOUND      = true
local SOUND_FILE = "C:\\Windows\\Media\\notify.wav"
local LOG_FILE   = ""        -- e.g. "C:\\QUIK\\alerts.log", empty = no log
local TG_TOKEN   = ""        -- Telegram bot token, empty = Telegram off
local TG_CHAT    = ""
local TG_PROXY   = ""        -- e.g. "socks5h://127.0.0.1:1080"

-- Tickers available in the settings window (click to cycle): {class, ticker}
local WATCH = {
  { "TQBR", "SBER" }, { "TQBR", "GAZP" }, { "TQBR", "LKOH" },
  { "TQBR", "VTBR" }, { "TQBR", "ROSN" }, { "TQBR", "YDEX" },
  -- { "SPBFUT", "SiH7" },
}
local FIELDS  = { "LAST", "BID", "OFFER" }
local OPS     = { ">", "<", ">=", "<=", "up", "down", "==" }
local REPEATS = { 0, 60, 300, 900, 3600 }   -- 0 = once
--------------------------------------------------------------------

local DATA_FILE = getScriptPath() .. "\\alerts_data.lua"
local running = true
local alerts = {}
local tidM, tidS = nil, nil
local sel = 1
local paused = false
local wantOpen, wantClose = false, false  -- window ops are done in main loop, not in callbacks

local function log(s)
  if LOG_FILE == "" then return end
  local f = io.open(LOG_FILE, "a")
  if f then f:write(os.date("%Y-%m-%d %H:%M:%S "), s, "\n"); f:close() end
end

local function tg(text)
  if TG_TOKEN == "" or TG_CHAT == "" then return end
  local proxy = (TG_PROXY ~= "") and (' -x "' .. TG_PROXY .. '"') or ""
  os.execute('start /B curl -s -m 10' .. proxy .. ' -d chat_id=' .. TG_CHAT ..
    ' --data-urlencode "text=' .. text:gsub('"', "'") ..
    '" "https://api.telegram.org/bot' .. TG_TOKEN .. '/sendMessage"')
end

local function notify(text)
  if POPUP then message(text, 1) end
  if SOUND then pcall(PlaySoundFile, SOUND_FILE) end
  log(text)
  tg(text)
end

---------------------------- data ----------------------------------
local function save()
  local f = io.open(DATA_FILE, "w")
  if not f then return end
  f:write("return {\n")
  for _, a in ipairs(alerts) do
    f:write(string.format(" {class=%q,sec=%q,field=%q,op=%q,level=%s,rep=%d,enabled=%s},\n",
      a.class, a.sec, a.field, a.op, tostring(a.level), a.rep, tostring(a.enabled)))
  end
  f:write("}\n")
  f:close()
end

local function load_()
  local chunk = loadfile(DATA_FILE)
  if not chunk then return end
  local ok, t = pcall(chunk)
  if ok and type(t) == "table" then
    for _, a in ipairs(t) do
      a.done, a.last_fire, a.prev, a.price, a.status = false, 0, nil, nil, "wait"
      alerts[#alerts + 1] = a
    end
  end
end

local function pnum(class, sec, field)
  local r = getParamEx(class, sec, field)
  if not r or r.result ~= "1" then return nil end
  local v = tonumber(r.param_value)
  if not v or v == 0 then return nil end
  return v
end

local function stepOf(a)  return pnum(a.class, a.sec, "SEC_PRICE_STEP") or 0.01 end
local function scaleOf(a) return math.floor(pnum(a.class, a.sec, "SEC_SCALE") or 2) end

local function fmt(a, v)
  if not v then return "?" end
  return string.format("%." .. scaleOf(a) .. "f", v)
end

local function newAlert()
  local w = WATCH[1]
  local a = { class = w[1], sec = w[2], field = "LAST", op = ">", level = 0,
              rep = 0, enabled = true, done = false, last_fire = 0, status = "wait" }
  a.level = pnum(a.class, a.sec, "LAST") or 0
  return a
end

local function cycle(list, cur, dir)
  local idx = 1
  for i, v in ipairs(list) do if v == cur then idx = i end end
  idx = idx + dir
  if idx < 1 then idx = #list elseif idx > #list then idx = 1 end
  return list[idx]
end

local function cycleWatch(a, dir)
  local idx = 1
  for i, w in ipairs(WATCH) do if w[1] == a.class and w[2] == a.sec then idx = i end end
  idx = idx + dir
  if idx < 1 then idx = #WATCH elseif idx > #WATCH then idx = 1 end
  a.class, a.sec = WATCH[idx][1], WATCH[idx][2]
  a.level = pnum(a.class, a.sec, a.field) or pnum(a.class, a.sec, "LAST") or a.level
end

local function moveLevel(a, delta)
  local st = stepOf(a)
  local v = math.floor((a.level + delta) / st + 0.5) * st
  if v < st then v = st end
  a.level = tonumber(string.format("%." .. scaleOf(a) .. "f", v))
end

local function check(a, p)
  local op, lv, prev = a.op, a.level, a.prev
  if op == ">"  then return p > lv end
  if op == ">=" then return p >= lv end
  if op == "<"  then return p < lv end
  if op == "<=" then return p <= lv end
  if op == "==" then return math.abs(p - lv) < stepOf(a) / 2 + 1e-9 end
  if op == "up"   then return prev ~= nil and prev < lv and p >= lv end
  if op == "down" then return prev ~= nil and prev > lv and p <= lv end
  return false
end

---------------------------- windows -------------------------------
local GREY, GREEN, RED, BLACK
local function colors()
  GREY, GREEN, RED, BLACK = RGB(210, 210, 210), RGB(150, 230, 150), RGB(250, 150, 150), RGB(0, 0, 0)
end

local function button(t, r, c, text)
  SetCell(t, r, c, text)
  SetColor(t, r, c, GREY, BLACK, GREY, BLACK)
end

local function opText(a)
  if a.op == "up" then return "cross up" elseif a.op == "down" then return "cross down" end
  return a.op
end

local function repText(rep)
  if rep == 0 then return "once" end
  return tostring(rep) .. " s"
end

local function refreshMain()
  if not tidM then return end
  local need = 1 + #alerts
  while GetTableSize(tidM) < need do InsertRow(tidM, -1) end
  while GetTableSize(tidM) > need do DeleteRow(tidM, GetTableSize(tidM)) end
  button(tidM, 1, 1, "[Settings]")
  button(tidM, 1, 2, "[Add]")
  button(tidM, 1, 3, paused and "[Resume all]" or "[Pause all]")
  SetCell(tidM, 1, 7, "Selected: " .. (alerts[sel] and tostring(sel) or "-"))
  for i, a in ipairs(alerts) do
    local r = i + 1
    SetCell(tidM, r, 1, (i == sel and "> " or "") .. i)
    SetCell(tidM, r, 2, a.sec)
    SetCell(tidM, r, 3, a.field)
    SetCell(tidM, r, 4, opText(a))
    SetCell(tidM, r, 5, fmt(a, a.level))
    SetCell(tidM, r, 6, fmt(a, a.price))
    SetCell(tidM, r, 7, a.status)
    SetCell(tidM, r, 8, a.enabled and "ON" or "OFF")
    local bg = a.enabled and GREEN or RED
    SetColor(tidM, r, 8, bg, BLACK, bg, BLACK)
  end
end

local function refreshSettings()
  if not tidS then return end
  local a = alerts[sel]
  if not a then return end
  SetCell(tidS, 1, 1, "Alert #" .. sel)
  SetCell(tidS, 2, 1, "Ticker");    button(tidS, 2, 2, "<"); SetCell(tidS, 2, 3, a.class .. "/" .. a.sec); button(tidS, 2, 4, ">")
  SetCell(tidS, 3, 1, "Price");     button(tidS, 3, 2, "<"); SetCell(tidS, 3, 3, a.field);                 button(tidS, 3, 4, ">")
  SetCell(tidS, 4, 1, "Condition"); button(tidS, 4, 2, "<"); SetCell(tidS, 4, 3, opText(a));               button(tidS, 4, 4, ">")
  SetCell(tidS, 5, 1, "Level")
  button(tidS, 5, 2, "-1%"); button(tidS, 5, 3, "-10 st"); button(tidS, 5, 4, "-1 st")
  SetCell(tidS, 5, 5, fmt(a, a.level))
  button(tidS, 5, 6, "+1 st"); button(tidS, 5, 7, "+10 st"); button(tidS, 5, 8, "+1%")
  button(tidS, 5, 9, "= Last")
  SetCell(tidS, 6, 1, "Repeat");    button(tidS, 6, 2, "<"); SetCell(tidS, 6, 3, repText(a.rep));          button(tidS, 6, 4, ">")
  SetCell(tidS, 7, 1, "Enabled");   button(tidS, 7, 2, a.enabled and "[ON]" or "[OFF]")
  SetCell(tidS, 7, 3, "Now: " .. fmt(a, a.price))
  button(tidS, 8, 1, "[Delete]"); button(tidS, 8, 2, "[Close]")
end

local function onSettingsClick(r, c)
  local a = alerts[sel]
  if not a then return end
  local dir = (c == 2) and -1 or 1
  if r == 2 and (c == 2 or c == 4) then cycleWatch(a, dir)
  elseif r == 3 and (c == 2 or c == 4) then a.field = cycle(FIELDS, a.field, dir)
  elseif r == 4 and (c == 2 or c == 4) then a.op = cycle(OPS, a.op, dir)
  elseif r == 5 then
    local st = stepOf(a)
    if c == 2 then moveLevel(a, -a.level * 0.01)
    elseif c == 3 then moveLevel(a, -10 * st)
    elseif c == 4 then moveLevel(a, -st)
    elseif c == 6 then moveLevel(a, st)
    elseif c == 7 then moveLevel(a, 10 * st)
    elseif c == 8 then moveLevel(a, a.level * 0.01)
    elseif c == 9 then a.level = pnum(a.class, a.sec, a.field) or a.level end
  elseif r == 6 and (c == 2 or c == 4) then a.rep = cycle(REPEATS, a.rep, dir)
  elseif r == 7 and c == 2 then a.enabled = not a.enabled
  elseif r == 8 and c == 1 then
    table.remove(alerts, sel)
    if sel > #alerts then sel = #alerts end
    if sel < 1 then sel = 1 end
    if #alerts == 0 then wantClose = true end
    save(); refreshMain(); refreshSettings()
    return
  elseif r == 8 and c == 2 then
    wantClose = true
    return
  else
    return
  end
  a.prev, a.done, a.status = nil, false, "wait"
  save(); refreshMain(); refreshSettings()
end

local function openSettings()
  if #alerts == 0 then alerts[1] = newAlert(); sel = 1; save() end
  wantOpen = true
end

local function doOpenSettings()
  if tidS and not IsWindowClosed(tidS) then refreshSettings(); return end
  tidS = AllocTable()
  for i = 1, 9 do AddColumn(tidS, i, "", true, QTABLE_STRING_TYPE, i == 3 and 18 or 11) end
  CreateWindow(tidS)
  SetWindowCaption(tidS, "Alert settings")
  for _ = 1, 8 do InsertRow(tidS, -1) end
  SetTableNotificationCallback(tidS, function(t, msg, row, col)
    if msg == QTABLE_LBUTTONDOWN then onSettingsClick(row, col) end
    return 1
  end)
  refreshSettings()
end

local function onMainClick(r, c)
  if r == 1 then
    if c == 1 then openSettings()
    elseif c == 2 then
      alerts[#alerts + 1] = newAlert(); sel = #alerts; save()
      openSettings()
    elseif c == 3 then paused = not paused; refreshMain() end
    return
  end
  local i = r - 1
  if not alerts[i] then return end
  sel = i
  if c == 8 then
    alerts[i].enabled = not alerts[i].enabled
    alerts[i].prev, alerts[i].done, alerts[i].status = nil, false, "wait"
    save()
  elseif c == 1 or c == 2 then
    openSettings()
  end
  refreshMain(); refreshSettings()
end

local function buildMain()
  tidM = AllocTable()
  local cols = { "#", "Ticker", "Price", "Cond", "Level", "Now", "Status", "On" }
  local w    = { 12, 10, 8, 11, 10, 10, 22, 6 }
  for i, c in ipairs(cols) do AddColumn(tidM, i, c, true, QTABLE_STRING_TYPE, w[i]) end
  CreateWindow(tidM)
  SetWindowCaption(tidM, "Alert manager")
  InsertRow(tidM, -1)
  SetTableNotificationCallback(tidM, function(t, msg, row, col)
    if msg == QTABLE_LBUTTONDOWN then onMainClick(row, col) end
    return 1
  end)
end

function OnStop()
  running = false
  if tidS then DestroyTable(tidS) end
  if tidM then DestroyTable(tidM) end
  return 1000
end

function main()
  colors()
  load_()
  buildMain()
  refreshMain()
  message("Alert manager started, alerts: " .. #alerts, 1)

  while running do
    local now = os.time()
    for _, a in ipairs(alerts) do
      local p = pnum(a.class, a.sec, a.field)
      if not p then
        a.status = "no data"
      else
        a.price = p
        if not a.enabled or paused then
          a.status = "off"
        else
          if a.status == "off" or a.status == "no data" then a.status = "wait" end
          local can = (not a.done) or (a.rep > 0 and now - a.last_fire >= a.rep)
          if can and check(a, p) then
            notify(string.format("ALERT %s %s %s %s (price %s)", a.sec, a.field,
              opText(a), tostring(a.level), tostring(p)))
            a.last_fire = now
            a.done = a.rep == 0
            a.status = a.done and "DONE" or ("fired " .. os.date("%H:%M:%S"))
          end
          a.prev = p
        end
      end
    end
    refreshMain()
    if wantClose and tidS then DestroyTable(tidS); tidS = nil end
    wantClose = false
    if wantOpen then wantOpen = false; doOpenSettings() end
    if tidS and IsWindowClosed(tidS) then tidS = nil end
    if tidS then refreshSettings() end
    sleep(CHECK_MS)
  end
end
