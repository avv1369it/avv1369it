-- CandlesExportFutures.lua (FUTURES) : standalone QLua script (Services -> Lua scripts -> Add -> Run)
-- Exports candles (CSV) for the listed instruments and intervals for a date range,
-- plus a snapshot of instrument parameters (params.csv) from the trading table.
-- Files go to OUT_DIR. Existing files are overwritten.

local OUT_DIR = getScriptPath() .. "\\export_futures\\"   -- the folder must exist (create it once)

-- { class, ticker } ; futures: class SPBFUT, REAL contract codes from your table (they expire!)
local INSTRUMENTS = {
    { "SPBFUT", "SiH7" },
    { "SPBFUT", "BRG7" },
    { "SPBFUT", "RIH7" },
}

-- INTERVAL_M1, M5, M15, H1, H4, D1, W1, MN1 (QUIK constants)
local INTERVALS = {
    { INTERVAL_M1, "M1" },
    { INTERVAL_M5, "M5" },
    { INTERVAL_M15, "M15" },
    { INTERVAL_H1, "H1" },
    { INTERVAL_D1, "D1" },
}

local DATE_FROM = "01.11.2026"   -- DD.MM.YYYY, bars before this are skipped
local DATE_TO   = "31.12.2026"   -- DD.MM.YYYY, inclusive
local LOAD_WAIT_SEC = 20         -- max wait for the server to deliver history

-- parameters saved to params.csv (QUIK parameter names)
local PARAMS = { "SHORTNAME", "LOTSIZE", "SEC_SCALE", "SEC_PRICE_STEP", "STEPPRICE", "PREVPRICE",
    "OPEN", "HIGH", "LOW", "LAST", "VOLTODAY", "VALTODAY", "NUMTRADES",
    "BUYDEPO", "SELLDEPO", "NUMCONTRACTS", "MAT_DATE", "PRICEMIN", "PRICEMAX" }

local running = true

local function parseDate(s, endOfDay)
    local d, m, y = tostring(s):match("^(%d+)%.(%d+)%.(%d+)$")
    if not d then return nil end
    return os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d),
        hour = endOfDay and 23 or 0, min = endOfDay and 59 or 0, sec = endOfDay and 59 or 0 })
end

local function stamp(t)
    return os.time({ year = t.year, month = t.month, day = t.day, hour = t.hour, min = t.min, sec = t.sec })
end

local function exportCandles(class, sec, iv, ivName, tFrom, tTo)
    local ds, err = CreateDataSource(class, sec, iv)
    if not ds then return nil, "CreateDataSource: " .. tostring(err) end
    -- history arrives asynchronously: wait until the size stops growing
    local last, still, waited = -1, 0, 0
    while waited < LOAD_WAIT_SEC and running do
        sleep(500)
        waited = waited + 0.5
        local n = ds:Size()
        if n > 0 and n == last then
            still = still + 1
            if still >= 3 then break end
        else
            still = 0
        end
        last = n
    end
    local n = ds:Size()
    if n == 0 then ds:Close(); return nil, "no data" end

    local path = OUT_DIR .. sec .. "_" .. ivName .. ".csv"
    local f, ferr = io.open(path, "w")
    if not f then ds:Close(); return nil, "cannot open " .. path .. ": " .. tostring(ferr) end
    f:write("datetime,open,high,low,close,volume\n")
    local cnt = 0
    for i = 1, n do
        local t = ds:T(i)
        if t then
            local ts = stamp(t)
            if ts >= tFrom and ts <= tTo then
                f:write(string.format("%04d-%02d-%02d %02d:%02d:%02d,%s,%s,%s,%s,%s\n",
                    t.year, t.month, t.day, t.hour, t.min, t.sec,
                    tostring(ds:O(i)), tostring(ds:H(i)), tostring(ds:L(i)),
                    tostring(ds:C(i)), tostring(ds:V(i))))
                cnt = cnt + 1
            end
        end
    end
    f:close()
    ds:Close()
    return cnt, path
end

local function exportParams()
    local f = io.open(OUT_DIR .. "params.csv", "w")
    if not f then message("CandlesExportFutures: cannot write params.csv, check OUT_DIR", 3); return end
    f:write("class,ticker," .. table.concat(PARAMS, ",") .. "\n")
    for _, ins in ipairs(INSTRUMENTS) do
        local row = { ins[1], ins[2] }
        for _, p in ipairs(PARAMS) do
            local ok, r = pcall(getParamEx, ins[1], ins[2], p)
            local v = ok and type(r) == "table" and r.param_image or ""
            row[#row + 1] = '"' .. tostring(v):gsub('"', "'") .. '"'
        end
        f:write(table.concat(row, ",") .. "\n")
    end
    f:close()
end

function OnStop()
    running = false
    return 1000
end

function main()
    local tFrom, tTo = parseDate(DATE_FROM, false), parseDate(DATE_TO, true)
    if not tFrom or not tTo then message("CandlesExportFutures: bad DATE_FROM / DATE_TO", 3); return end
    message("CandlesExportFutures: started", 1)
    exportParams()
    for _, ins in ipairs(INSTRUMENTS) do
        for _, iv in ipairs(INTERVALS) do
            if not running then break end
            local ok, cnt, info = pcall(exportCandles, ins[1], ins[2], iv[1], iv[2], tFrom, tTo)
            if not ok then
                message("CandlesExportFutures " .. ins[2] .. " " .. iv[2] .. ": " .. tostring(cnt), 3)
            elseif not cnt then
                message("CandlesExportFutures " .. ins[2] .. " " .. iv[2] .. ": " .. tostring(info), 2)
            else
                message("CandlesExportFutures " .. ins[2] .. " " .. iv[2] .. ": " .. cnt .. " bars", 1)
            end
        end
    end
    message("CandlesExportFutures: finished, files in " .. OUT_DIR, 1)
end
