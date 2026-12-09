-- FutRisk.lua : futures risk/reward from the QUIK trades table (Services -> Lua scripts -> Add -> Run)
-- Position (net qty, average entry) and commissions come from the "Trades" table;
-- price step / step price / last come from the futures current-trades parameters.
-- STOP / TAKE are taken from your active stop-orders (stop_orders table);
-- if there is none for the ticker, manual levels are used.
-- Manual input in the table: click a Stop or Take cell, type the price (digits and . or ,),
-- Enter = save, Esc = cancel, Delete = clear. Saved to futrisk_levels.lua next to the script.

local CLASS_CODE = "SPBFUT"
local REFRESH_MS = 1000
local TAB_NAME   = "Fut_risk"
local EXIT_FEE   = true   -- add expected exit commission (same per-contract fee as on entry)

local LEVELS_FILE = getScriptPath() .. "\\futrisk_levels.lua"
local LEVELS = {}          -- sec -> { stop =, take = }
do
  local chunk = loadfile(LEVELS_FILE)
  if chunk then local ok, t = pcall(chunk); if ok and type(t) == "table" then LEVELS = t end end
end
local function saveLevels()
  local fh = io.open(LEVELS_FILE, "w")
  if not fh then message("FutRisk: cannot write " .. LEVELS_FILE, 2); return end
  fh:write("return {\n")
  for sec, l in pairs(LEVELS) do
    fh:write(string.format(" [%q]={stop=%s,take=%s},\n", sec, tostring(l.stop or 0), tostring(l.take or 0)))
  end
  fh:write("}\n"); fh:close()
end

local rows_by = {}
local shown = {}           -- row -> sec (for clicks)
local edit = nil           -- { sec=, field="stop"/"take", buf="" }

local running = true
local tid = nil

-- Window position: saved next to the script, restored on start
local POS_FILE = getScriptPath() .. "\\FutRisk_pos.txt"
local WIN_X, WIN_Y, WIN_W, WIN_H = 0, 0, 1100, 300   -- used until a position is saved
local posLast, posWarned = "", false
local function loadPos()
  local fh = io.open(POS_FILE, "r")
  if not fh then return nil end
  local x, y, w, h = fh:read("*a"):match("(-?%d+)%s+(-?%d+)%s+(%d+)%s+(%d+)")
  fh:close()
  if x then return tonumber(x), tonumber(y), tonumber(w), tonumber(h) end
end
local function applyPos()
  if not tid then return end
  local x, y, w, h = loadPos()
  if not x then x, y, w, h = WIN_X, WIN_Y, WIN_W, WIN_H end
  SetWindowPos(tid, x, y, w, h)
end
local function savePos()
  if not tid then return end
  local ok, top, left, bottom, right = pcall(GetWindowRect, tid)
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

local function num(sec, par)
  local r = getParamEx(CLASS_CODE, sec, par)
  return r and tonumber(r.param_value) or 0
end

-- net position from trades table: sec -> {qty (+long/-short), cost, bq (qty of net side), fee, n}
-- Broker commission as % of trade volume (broker report: 0.015% -> 1.87 RUB on 12449, 47.32 on 315461).
-- The "broker_comission" field of the QUIK trades table does not match the report, so it is not used.
local BROKER_PCT = 0.015
-- Trades-table fields summed as fees: "Komissiya TS" matches the exchange fee in the report.
-- optional: "clearing_comission", "tech_center_comission"
local FEE_FIELDS = { "exchange_comission" }
-- exchange fee per contract (RUB) used to ESTIMATE fees of positions carried from previous days
-- (there are no trades for them in today's table); take the value from a broker report
local EST_EXCH_FEE = 0
local diagDone = false
local function readPositions()
  local pos, order = {}, {}
  for i = 0, getNumberOf("trades") - 1 do
    local t = getItem("trades", i)
    if t and t.class_code == CLASS_CODE then
      local p = pos[t.sec_code]
      if not p then p = { buy = 0, sell = 0, bcost = 0, scost = 0, bfee = 0, sfee = 0 }; pos[t.sec_code] = p; order[#order + 1] = t.sec_code end
      local sell = bit.band(t.flags, 4) ~= 0
      if sell then p.sell = p.sell + t.qty; p.scost = p.scost + t.price * t.qty
      else p.buy = p.buy + t.qty; p.bcost = p.bcost + t.price * t.qty end
      local fee = 0
      for _, k in ipairs(FEE_FIELDS) do fee = fee + (tonumber(t[k]) or 0) end
      fee = fee + (tonumber(t.value) or t.price * t.qty) * BROKER_PCT / 100
      if false and not diagDone then
        diagDone = true
        local parts = {}
        for k, v in pairs(t) do
          if tostring(k):find("comis") or tostring(k):find("commis") then parts[#parts + 1] = k .. "=" .. tostring(v) end
        end
        table.sort(parts)
        message("FutRisk fee fields of first trade: " .. table.concat(parts, "; "), 1)
      end
      if sell then p.sfee = p.sfee + fee else p.bfee = p.bfee + fee end
    end
  end
  return pos, order
end

-- active stop-orders closing the position: levels below the last price (long) / above (short) = stop,
-- the other side = take profit. The nearest level to the last price wins.
local function readStops(sec, long, last)
  local stop, take
  for i = 0, getNumberOf("stop_orders") - 1 do
    local o = getItem("stop_orders", i)
    if o and o.class_code == CLASS_CODE and o.sec_code == sec and bit.band(o.flags, 1) ~= 0 then
      local sell = bit.band(o.flags, 4) ~= 0
      if sell == long then
        for _, pr in ipairs({ o.condition_price or 0, o.condition_price2 or 0 }) do
          if pr > 0 then
            local isStop = long and pr < last or (not long and pr > last)
            if isStop then
              if not stop or math.abs(last - pr) < math.abs(last - stop) then stop = pr end
            else
              if not take or math.abs(last - pr) < math.abs(last - take) then take = pr end
            end
          end
        end
      end
    end
  end
  return stop, take
end

local function f(v, d) return v and string.format("%." .. (d or 0) .. "f", v) or "-" end

local function createTable()
  tid = AllocTable()
  local cols = { "Ticker", "Side", "Qty", "Entry (avg)", "Last", "Stop", "Take",
                 "Loss at stop, RUB", "Profit at take, RUB", "R:R", "Now P/L, RUB", "Fees, RUB", "Levels from" }
  for i, c in ipairs(cols) do AddColumn(tid, i, c, true, QTABLE_STRING_TYPE, i >= 8 and 18 or 11) end
  CreateWindow(tid)
  SetWindowCaption(tid, TAB_NAME)
  applyPos()
  SetTableNotificationCallback(tid, function(t, msg, par1, par2)
    if msg == QTABLE_LBUTTONDOWN then
      local sec = shown[par1]
      if sec and (par2 == 6 or par2 == 7) then
        edit = { sec = sec, field = (par2 == 6) and "stop" or "take", buf = "" }
      else
        edit = nil
      end
    elseif edit and msg == QTABLE_CHAR then
      local ch = string.char(par2 % 256)
      if ch:match("[%d%.,]") then edit.buf = edit.buf .. ch:gsub(",", ".") end
    elseif edit and msg == QTABLE_VKEY then
      if par2 == 13 then
        local v = tonumber(edit.buf)
        if v then
          LEVELS[edit.sec] = LEVELS[edit.sec] or {}
          LEVELS[edit.sec][edit.field] = v
          saveLevels()
        end
        edit = nil
      elseif par2 == 27 then edit = nil
      elseif par2 == 8 then edit.buf = edit.buf:sub(1, -2)
      elseif par2 == 46 then
        LEVELS[edit.sec] = LEVELS[edit.sec] or {}
        LEVELS[edit.sec][edit.field] = 0
        saveLevels(); edit = nil
      end
    end
    return 1
  end)
end

local function draw()
  local RED, GREEN, BLACK = RGB(250, 150, 150), RGB(150, 230, 150), RGB(0, 0, 0)
  local pos = readPositions()
  local rows = {}
  -- open positions come from "Positions on client accounts (futures)": totalnet <> 0
  for i = 0, getNumberOf("futures_client_holding") - 1 do
    local h = getItem("futures_client_holding", i)
    local net = h and tonumber(h.totalnet) or 0
    if net ~= 0 then
      local r = rows_by[h.sec_code]
      if r then r.net = r.net + net
      else
        r = { sec = h.sec_code, net = net, avg = tonumber(h.avrposnprice) or 0, p = pos[h.sec_code] }
        rows_by[h.sec_code] = r; rows[#rows + 1] = r
      end
    end
  end
  rows_by = {}
  local have = GetTableSize(tid) or 0
  for _ = have + 1, #rows do InsertRow(tid, -1) end
  for r = have, #rows + 1, -1 do DeleteRow(tid, r) end

  shown = {}
  for i, row in ipairs(rows) do
    shown[i] = row.sec
    local net = row.net
    local long = net > 0
    local qty = math.abs(net)
    local p = row.p
    -- entry: effective price from the holdings table; fallback = average of today's trades
    local entry = row.avg
    if entry <= 0 and p then entry = long and (p.buy > 0 and p.bcost / p.buy or 0) or (p.sell > 0 and p.scost / p.sell or 0) end
    local last = num(row.sec, "LAST")
    local step, sp = num(row.sec, "SEC_PRICE_STEP"), num(row.sec, "STEPPRICE")
    local lv = LEVELS[row.sec] or {}
    -- only trades in the direction of the position (entries); fee per contract scaled to the open qty
    local entryFee
    local tq, tf = 0, 0
    if p then
      tq, tf = long and p.buy or p.sell, long and p.bfee or p.sfee
    end
    if tq > 0 then entryFee = tf / tq * qty          -- real fees of today's entry trades
    else                                              -- carried position: estimate
      local perContract = (step > 0 and sp > 0) and entry / step * sp or 0
      entryFee = (perContract * BROKER_PCT / 100 + EST_EXCH_FEE) * qty
    end
    local fees = entryFee * (EXIT_FEE and 2 or 1)
    local dir = long and 1 or -1
    local function pl(price)
      if step <= 0 or sp <= 0 then return nil end
      return (price - entry) * dir / step * sp * qty - fees
    end
    local stop, take = nil, nil
    if last > 0 then stop, take = readStops(row.sec, long, last) end
    local src = (stop or take) and "orders" or "manual"
    if not stop and (lv.stop or 0) > 0 then stop = lv.stop end
    if not take and (lv.take or 0) > 0 then take = lv.take end
    if src == "manual" and not (stop or take) then src = "click Stop/Take to enter" end
    local loss, prof = stop and pl(stop), take and pl(take)
    local now = last > 0 and pl(last) or nil
    local rr = (loss and prof and loss < 0) and prof / -loss or nil  -- R:R only while the stop is a loss
    local vals = { row.sec, long and "long" or "short", tostring(qty), f(entry, 4), f(last, 4),
                   f(stop, 4), f(take, 4), f(loss), f(prof), rr and f(rr, 2) or "-", f(now), f(entryFee, 2), src }
    if edit and edit.sec == row.sec then
      vals[edit.field == "stop" and 6 or 7] = edit.buf .. "_"
    end
    for c, v in ipairs(vals) do SetCell(tid, i, c, v) end
    local lc = (loss and loss >= 0) and GREEN or RED   -- stop at breakeven or in profit = green
    SetColor(tid, i, 8, lc, BLACK, lc, BLACK)
    SetColor(tid, i, 9, GREEN, BLACK, GREEN, BLACK)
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
    if not ok then message("FutRisk error: " .. tostring(err), 3) end
    savePos()
    sleep(REFRESH_MS)
  end
end
