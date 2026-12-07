-- FutRisk.lua : futures risk/reward calculator (script: Services -> Lua scripts -> Add -> Run)
-- For each position in POSITIONS shows potential loss at stop, profit at take, R:R, margin.
-- Money = price distance / SEC_PRICE_STEP * STEPPRICE * qty (values from the QUIK params table).

local CLASS_CODE = "SPBFUT"
local REFRESH_MS = 1000
local FEE        = 0          -- commission per contract per side, rubles (0 = ignore)
local TAB_NAME   = "Fut_risk"

-- side: "long" / "short"; entry = 0 -> current last price
-- stop / take: price levels (0 = not set); qty: contracts
local POSITIONS = {
  { sec = "SiH7", side = "long",  entry = 0, stop = 0, take = 0, qty = 1 },
  -- { sec = "BRG7", side = "short", entry = 75.50, stop = 76.20, take = 73.80, qty = 2 },
}

local running = true
local tid = nil

local function num(sec, par)
  local r = getParamEx(CLASS_CODE, sec, par)
  return r and tonumber(r.param_value) or 0
end

local function money(p, price)
  local step, sp = num(p.sec, "SEC_PRICE_STEP"), num(p.sec, "STEPPRICE")
  if step <= 0 or sp <= 0 then return nil end
  local dir = (p.side == "short") and -1 or 1
  local gross = (price - p.entry_) * dir / step * sp * p.qty
  return gross - FEE * 2 * p.qty
end

local function f(v, d) return v and string.format("%." .. (d or 0) .. "f", v) or "-" end

local function createTable()
  tid = AllocTable()
  local cols = { "Ticker", "Side", "Qty", "Entry", "Last", "Stop", "Take",
                 "Loss at stop, RUB", "Profit at take, RUB", "R:R", "Now P/L, RUB", "Margin, RUB" }
  for i, c in ipairs(cols) do AddColumn(tid, i, c, true, QTABLE_STRING_TYPE, i >= 8 and 18 or 10) end
  CreateWindow(tid)
  SetWindowCaption(tid, TAB_NAME)
  for _ = 1, #POSITIONS do InsertRow(tid, -1) end
end

local function draw()
  local RED, GREEN, WHITE = RGB(250, 150, 150), RGB(150, 230, 150), RGB(255, 255, 255)
  for i, p in ipairs(POSITIONS) do
    local last = num(p.sec, "LAST")
    p.entry_ = (p.entry > 0) and p.entry or last
    local loss = p.stop > 0 and money(p, p.stop) or nil
    local prof = p.take > 0 and money(p, p.take) or nil
    local now  = last > 0 and money(p, last) or nil
    local rr = (loss and prof and loss < 0) and (prof / -loss) or nil
    local margin = num(p.sec, p.side == "short" and "SELLDEPO" or "BUYDEPO") * p.qty
    local vals = { p.sec, p.side, tostring(p.qty), f(p.entry_, 4), f(last, 4), f(p.stop > 0 and p.stop or nil, 4),
                   f(p.take > 0 and p.take or nil, 4), f(loss), f(prof), rr and f(rr, 2) or "-", f(now), f(margin) }
    for c, v in ipairs(vals) do SetCell(tid, i, c, v) end
    SetColor(tid, i, 8, RED, RGB(0, 0, 0), RED, RGB(0, 0, 0))
    SetColor(tid, i, 9, GREEN, RGB(0, 0, 0), GREEN, RGB(0, 0, 0))
    if last <= 0 then SetCell(tid, i, 5, "no data") end
  end
end

function OnStop()
  running = false
  if tid then DestroyTable(tid); tid = nil end
  return 1000
end

function main()
  createTable()
  while running do
    local ok, err = pcall(draw)
    if not ok then message("FutRisk error: " .. tostring(err), 3) end
    sleep(REFRESH_MS)
  end
end
