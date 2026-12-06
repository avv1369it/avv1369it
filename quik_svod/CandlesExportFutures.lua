-- CandlesExportFutures.lua (FUTURES) : standalone QLua script (Services -> Lua scripts -> Add -> Run)
-- Exports candles (CSV) for the listed instruments and intervals for a date range,
-- plus a snapshot of instrument parameters (params.csv) from the trading table.
-- Files go to BASE_DIR/TICKER/. With APPEND = true existing files are extended, not lost.

-- Base folder for the export (any local disk or network path). Each ticker gets its own subfolder.
-- Examples: "D:\\MarketData\\shares"   "E:\\Data"   "\\\\PC\\share\\data"; empty = next to the script
local BASE_DIR = ""

-- { class, ticker } ; futures: class SPBFUT, REAL contract codes from your table (they expire!)
local INSTRUMENTS = {
    { "SPBFUT", "SiH7" },
    -- { "SPBFUT", "BRG7" },
    -- { "SPBFUT", "RIH7" },
}

-- INTERVAL_M1, M5, M15, H1, H4, D1, W1, MN1 (QUIK constants)
local INTERVALS = {
    { INTERVAL_M1, "M1" },
    { INTERVAL_M5, "M5" },
    { INTERVAL_M15, "M15" },
    { INTERVAL_H1, "H1" },
    { INTERVAL_D1, "D1" },
    { INTERVAL_W1, "W1" },
    { INTERVAL_MN1, "MN1" },
}

local DATE_FROM = "01.01.2026"   -- DD.MM.YYYY, bars before this are skipped
local DATE_TO   = ""             -- DD.MM.YYYY, inclusive; empty = today
local APPEND = true              -- true: merge with the existing CSV (new bars are added, old ones kept)
local RUN_AT = "00:10"         -- HH:MM computer time: repeat every day at this time (exchange is closed); "" = run once
local MAX_WAIT_SEC = 180         -- max wait for the server to deliver history
local STABLE_SEC   = 8           -- history is considered loaded when its size is unchanged this long

-- parameters saved to params.csv (QUIK parameter names)
local PARAMS = { "SHORTNAME", "LOTSIZE", "SEC_SCALE", "SEC_PRICE_STEP", "STEPPRICE", "PREVPRICE",
    "OPEN", "HIGH", "LOW", "LAST", "VOLTODAY", "VALTODAY", "NUMTRADES",
    "BUYDEPO", "SELLDEPO", "NUMCONTRACTS", "MAT_DATE", "PRICEMIN", "PRICEMAX" }

local LOG_TO_FILE = true         -- true: progress goes to export.log (BASE_DIR), QUIK window gets only warnings and errors
local LOG_FILE_NAME = "export.log"

local running = true

local function ensureDir(dir)
    os.execute('mkdir "' .. dir .. '" >nul 2>&1')
end

local function baseDir()
    local d = BASE_DIR
    if d == "" then d = getScriptPath() .. "\\export_futures" end
    return (d:gsub("[\\/]+$", ""))
end

-- level: 1 info, 2 warning, 3 error. Info goes to the log file, warnings/errors always to QUIK too.
local function say(text, level)
    level = level or 1
    local line = os.date("%Y-%m-%d %H:%M:%S ") .. text
    if LOG_TO_FILE then
        local f = io.open(baseDir() .. "\\" .. LOG_FILE_NAME, "a")
        if not f then ensureDir(baseDir()); f = io.open(baseDir() .. "\\" .. LOG_FILE_NAME, "a") end
        if f then f:write(line, "\n"); f:close() end
    end
    if level >= 2 or not LOG_TO_FILE then message(text, level) end
end

local function parseDate(s, endOfDay)
    local d, m, y = tostring(s):match("^(%d+)%.(%d+)%.(%d+)$")
    if not d then return nil end
    return os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d),
        hour = endOfDay and 23 or 0, min = endOfDay and 59 or 0, sec = endOfDay and 59 or 0 })
end

local function stamp(t)
    return os.time({ year = t.year, month = t.month, day = t.day, hour = t.hour, min = t.min, sec = t.sec })
end

-- opens a file; creates the folder if it does not exist yet
local function openOut(dir, name)
    local path = dir .. "\\" .. name
    local f = io.open(path, "w")
    if not f then
        ensureDir(dir)
        f = io.open(path, "w")
    end
    return f, path
end

local function exportCandles(class, sec, iv, ivName, tFrom, tTo)
    local ds, err = CreateDataSource(class, sec, iv)
    if not ds then return nil, "CreateDataSource: " .. tostring(err) end
    -- history arrives in chunks: wait until the size stops growing for STABLE_SEC
    local last, stable, waited = -1, 0, 0
    while waited < MAX_WAIT_SEC and running do
        sleep(500)
        waited = waited + 0.5
        local n = ds:Size()
        if n > 0 and n == last then stable = stable + 0.5 else stable = 0 end
        last = n
        if stable >= STABLE_SEC then break end
        if n > 1 and stable >= 2 then
            local t2 = ds:T(2)
            if t2 and stamp(t2) <= tFrom then break end   -- already deeper than requested
        end
    end
    local n = ds:Size()
    if n == 0 then ds:Close(); return nil, "no data" end

    -- the first bar delivered by the server is sometimes a stray duplicate: skip it
    local startAt = 1
    if n >= 2 then
        local t1, t2 = ds:T(1), ds:T(2)
        if t1 and t2 and stamp(t1) >= stamp(t2) then startAt = 2 end
    end
    local rows, byTs = {}, {}
    for i = startAt, n do
        local t = ds:T(i)
        if t then
            local ts = stamp(t)
            if ts >= tFrom and ts <= tTo then
                local line = string.format("%04d-%02d-%02d %02d:%02d:%02d,%s,%s,%s,%s,%s",
                    t.year, t.month, t.day, t.hour, t.min, t.sec,
                    tostring(ds:O(i)), tostring(ds:H(i)), tostring(ds:L(i)),
                    tostring(ds:C(i)), tostring(ds:V(i)))
                if byTs[ts] then rows[byTs[ts]].line = line   -- duplicate time: keep the last
                else rows[#rows + 1] = { ts = ts, line = line }; byTs[ts] = #rows end
            end
        end
    end
    ds:Close()

    local path0 = baseDir() .. "\\" .. sec .. "\\" .. sec .. "_" .. ivName .. ".csv"
    local oldCnt, oldMatch, oldTotal = 0, 0, 0
    if APPEND then
        local old = io.open(path0, "r")
        if old then
            for line in old:lines() do
                local y, mo, d, h, mi, se = line:match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+),")
                if y then
                    local ts = os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
                        hour = tonumber(h), min = tonumber(mi), sec = tonumber(se) })
                    oldTotal = oldTotal + 1
                    if not byTs[ts] then   -- the fresh download wins over the old line
                        rows[#rows + 1] = { ts = ts, line = line }; byTs[ts] = #rows
                        oldCnt = oldCnt + 1
                    end
                end
            end
            old:close()
        end
    end
    table.sort(rows, function(a, b) return a.ts < b.ts end)
    if #rows == 0 then return nil, "no bars in the requested period" end
    local firstTs, lastTs = rows[1].line:sub(1, 16), rows[#rows].line:sub(1, 16)
    local added = #rows - oldTotal   -- rows that were not in the file before

    local f, path = openOut(baseDir() .. "\\" .. sec, sec .. "_" .. ivName .. ".csv")
    if not f then return nil, "cannot open " .. path end
    f:write("datetime,open,high,low,close,volume\n")
    for _, r in ipairs(rows) do f:write(r.line, "\n") end
    f:close()
    return #rows, path, firstTs, lastTs, added
end

local function exportParams()
    local f = openOut(baseDir(), "params.csv")
    if not f then say("CandlesExportFutures: cannot write params.csv, check BASE_DIR", 3); return end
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

local function runOnce()
    local tFrom = parseDate(DATE_FROM, false)
    local tTo = DATE_TO ~= "" and parseDate(DATE_TO, true) or os.time()
    if not tFrom or not tTo then say("CandlesExportFutures: bad DATE_FROM / DATE_TO", 3); return end
    say("CandlesExportFutures: started", 1)
    exportParams()
    for _, ins in ipairs(INSTRUMENTS) do
        for _, iv in ipairs(INTERVALS) do
            if not running then break end
            local ok, cnt, info, first, last, added = pcall(exportCandles, ins[1], ins[2], iv[1], iv[2], tFrom, tTo)
            if not ok then
                say("CandlesExportFutures " .. ins[2] .. " " .. iv[2] .. ": " .. tostring(cnt), 3)
            elseif not cnt then
                say("CandlesExportFutures " .. ins[2] .. " " .. iv[2] .. ": " .. tostring(info), 2)
            else
                say("CandlesExportFutures " .. ins[2] .. " " .. iv[2] .. ": file " .. first .. " .. " .. last ..
                    ", total " .. cnt .. ", new records added: " .. added, 1)
            end
        end
    end
    say("CandlesExportFutures: finished, files in " .. baseDir(), 1)
end

-- seconds until the next RUN_AT
local function secondsToNext()
    local h, m = RUN_AT:match("^(%d+):(%d+)$")
    if not h then return nil end
    local now = os.time()
    local d = os.date("*t", now)
    local target = os.time({ year = d.year, month = d.month, day = d.day, hour = tonumber(h), min = tonumber(m), sec = 0 })
    if target <= now then target = target + 86400 end
    return target - now
end

function main()
    runOnce()
    while running do
        local wait = secondsToNext()
        if not wait then break end
        say("CandlesExportFutures: next run at " .. RUN_AT, 1)
        while running and wait > 0 do sleep(1000); wait = wait - 1 end
        if running then runOnce() end
    end
end
