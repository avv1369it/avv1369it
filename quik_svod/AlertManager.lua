-- AlertManager.lua : price alerts for QUIK (script, not indicator)
-- Services -> Lua scripts -> Add -> Run.
-- Edit the ALERTS list below, then restart the script.

----------------------------- SETTINGS -----------------------------
local CHECK_MS      = 1000     -- check period, ms
local POPUP         = true     -- show message() popup (false = only table + log)
local SOUND         = true     -- PlaySoundFile on alert (if file exists)
local SOUND_FILE    = "C:\\Windows\\Media\\notify.wav"
local LOG_FILE      = ""       -- e.g. "C:\\QUIK\\alerts.log", empty = no log
local TG_TOKEN      = ""       -- Telegram bot token, empty = Telegram off
local TG_CHAT       = ""       -- Telegram chat id
local TG_PROXY      = ""       -- e.g. "socks5h://127.0.0.1:1080", empty = none
local SHOW_TABLE    = true     -- status table window

-- Fields: class, sec, field, op, level, text, repeat_sec
--   field : "LAST" | "BID" | "OFFER"     (price parameter of the table)
--   op    : ">"  ">="  "<"  "<="  "=="(within 1 price step)
--           "up"   = crosses level upward
--           "down" = crosses level downward
--   repeat_sec : 0 = fire once (then state DONE); N = can fire again after N sec
local ALERTS = {
  { class="TQBR", sec="SBER", field="LAST", op=">",    level=300.00, text="SBER above 300",     repeat_sec=0 },
  { class="TQBR", sec="SBER", field="LAST", op="<",    level=250.00, text="SBER below 250",     repeat_sec=0 },
  { class="TQBR", sec="SBER", field="LAST", op="up",   level=280.00, text="SBER crossed 280 up",   repeat_sec=300 },
  { class="TQBR", sec="SBER", field="LAST", op="down", level=280.00, text="SBER crossed 280 down", repeat_sec=300 },
}
--------------------------------------------------------------------

local running = true
local state = {}          -- per alert: {prev=, done=, last_fire=, price=, status=}
local tid = nil

local function log(s)
  if LOG_FILE == "" then return end
  local f = io.open(LOG_FILE, "a")
  if f then f:write(os.date("%Y-%m-%d %H:%M:%S "), s, "\n"); f:close() end
end

local function tg(text)
  if TG_TOKEN == "" or TG_CHAT == "" then return end
  local url = "https://api.telegram.org/bot" .. TG_TOKEN .. "/sendMessage"
  local proxy = (TG_PROXY ~= "") and (' -x "' .. TG_PROXY .. '"') or ""
  local cmd = 'start /B curl -s -m 10' .. proxy .. ' -d chat_id=' .. TG_CHAT ..
              ' --data-urlencode "text=' .. text:gsub('"', "'") .. '" "' .. url .. '"'
  os.execute(cmd)
end

local function notify(text)
  if POPUP then message(text, 1) end
  if SOUND then pcall(PlaySoundFile, SOUND_FILE) end
  log(text)
  tg(text)
end

local function getPrice(a)
  local r = getParamEx(a.class, a.sec, a.field)
  if not r or r.result ~= "1" then return nil end
  local v = tonumber(r.param_value)
  if not v or v == 0 then return nil end
  return v
end

local function check(a, st, p)
  local op, lv, prev = a.op, a.level, st.prev
  if op == ">"  then return p > lv end
  if op == ">=" then return p >= lv end
  if op == "<"  then return p < lv end
  if op == "<=" then return p <= lv end
  if op == "==" then
    local s = tonumber((getParamEx(a.class, a.sec, "SEC_PRICE_STEP") or {}).param_value) or 0.01
    return math.abs(p - lv) < s / 2 + 1e-9
  end
  if op == "up"   then return prev ~= nil and prev < lv and p >= lv end
  if op == "down" then return prev ~= nil and prev > lv and p <= lv end
  return false
end

local function buildTable()
  if not SHOW_TABLE then return end
  tid = AllocTable()
  local cols = { "#", "Ticker", "Field", "Cond", "Level", "Price", "Status", "Text" }
  for i, c in ipairs(cols) do AddColumn(tid, i, c, true, QTABLE_STRING_TYPE, i == 8 and 30 or 10) end
  CreateWindow(tid)
  SetWindowCaption(tid, "Alert manager")
  for i = 1, #ALERTS do InsertRow(tid, -1) end
end

local function refreshTable()
  if not tid then return end
  for i, a in ipairs(ALERTS) do
    local st = state[i]
    SetCell(tid, i, 1, tostring(i))
    SetCell(tid, i, 2, a.sec)
    SetCell(tid, i, 3, a.field)
    SetCell(tid, i, 4, a.op)
    SetCell(tid, i, 5, tostring(a.level))
    SetCell(tid, i, 6, st.price and tostring(st.price) or "?")
    SetCell(tid, i, 7, st.status)
    SetCell(tid, i, 8, a.text or "")
  end
end

function OnStop()
  running = false
  if tid then DestroyTable(tid) end
  return 1000
end

function main()
  for i, a in ipairs(ALERTS) do
    state[i] = { prev = nil, done = false, last_fire = 0, price = nil, status = "wait" }
    local r = getParamEx(a.class, a.sec, a.field)
    if not r or r.result ~= "1" then
      state[i].status = "NO DATA (check class/ticker)"
      message("Alert " .. i .. ": no data for " .. a.class .. "/" .. a.sec .. "/" .. a.field, 3)
    end
  end
  buildTable()
  message("Alert manager started, alerts: " .. #ALERTS, 1)

  while running do
    local now = os.time()
    for i, a in ipairs(ALERTS) do
      local st = state[i]
      local p = getPrice(a)
      if p then
        st.price = p
        if st.status:find("NO DATA") then st.status = "wait" end
        local can = (not st.done) or (a.repeat_sec > 0 and now - st.last_fire >= a.repeat_sec)
        if can and check(a, st, p) then
          notify(string.format("ALERT %s %s %s %s: %s (price %s)", a.sec, a.field, a.op,
                 tostring(a.level), a.text or "", tostring(p)))
          st.last_fire = now
          st.done = a.repeat_sec == 0
          st.status = st.done and "DONE" or ("fired " .. os.date("%H:%M:%S"))
        end
        st.prev = p
      end
    end
    refreshTable()
    sleep(CHECK_MS)
  end
end
