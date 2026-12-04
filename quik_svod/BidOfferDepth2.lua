-- Order book Bid / Offer indicator, version 2 (2 lines in a separate area).
-- MODE = "book"   : total volume of bids / offers from the order book (level 2)
-- MODE = "params" : NUMBIDS / NUMOFFERS from the instrument parameters
-- History is not stored by QUIK: the lines are built from the moment of adding.
-- Diagnostics go to the system messages window and to DebugView (PrintDbgStr).

-- ===== SETTINGS =====
local MODE = "book"
local DEPTH = 0           -- 0 = whole order book, N = first N price levels
-- Set these only if the instrument is not detected automatically (see messages).
local FORCE_CLASS = ""      -- e.g. "SPBFUT"
local FORCE_SEC   = ""      -- e.g. "SVZ6" (the code, not the name shown in the chart title)
-- ====================

Settings = {
    Name = "BidOfferDepth2",
    line = {
        { Name = "Demand (bids > offers)", Type = TYPE_HISTOGRAM, Width = 3, Color = RGB(0, 170, 0) },
        { Name = "Supply (offers > bids)", Type = TYPE_HISTOGRAM, Width = 3, Color = RGB(220, 40, 40) },
        { Name = "Imbalance %", Type = TYPE_LINE, Width = 1, Color = RGB(60, 60, 60) },
    }
}

local class, sec
local bids, offers = {}, {}
local started = false
local lastErr = nil

local function say(text)
    pcall(message, "BidOffer: " .. text, 1)
    pcall(PrintDbgStr, "BidOffer: " .. text)
end

local function sumQty(t, n)
    local total = 0
    n = tonumber(n) or 0
    if DEPTH > 0 and n > DEPTH then n = DEPTH end
    for i = 1, n do
        local row = t and t[i]
        if row then total = total + (tonumber(row.quantity) or 0) end
    end
    return total
end

local function readBook()
    local q = getQuoteLevel2(class, sec)
    if type(q) ~= "table" then return nil, "type=" .. type(q) end
    local nb, no = tonumber(q.bid_count) or 0, tonumber(q.offer_count) or 0
    if nb == 0 and no == 0 then
        return nil, "bid_count=" .. tostring(q.bid_count) .. " offer_count=" .. tostring(q.offer_count)
    end
    -- bids are listed from the worst price to the best, offers from the best
    local b, o
    if DEPTH > 0 and nb > DEPTH then
        b = 0
        for i = nb - DEPTH + 1, nb do b = b + (tonumber(q.bid[i].quantity) or 0) end
    else
        b = sumQty(q.bid, nb)
    end
    o = sumQty(q.offer, no)
    return b, o
end

local function readParams()
    local pb = getParamEx(class, sec, "NUMBIDS")
    local po = getParamEx(class, sec, "NUMOFFERS")
    local b = pb and tonumber(pb.param_value)
    local o = po and tonumber(po.param_value)
    return b, o
end

local subscribed = false

local function resolve()
    if class and class ~= "" and sec and sec ~= "" then return true end
    if FORCE_CLASS ~= "" and FORCE_SEC ~= "" then
        class, sec = FORCE_CLASS, FORCE_SEC
    else
        local ok, info = pcall(getDataSourceInfo)
        if ok and type(info) == "table" then
            class, sec = info.class_code, info.sec_code
            if not started and not subscribed then
                local parts = {}
                for k, v in pairs(info) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
                say("data source: " .. table.concat(parts, " "))
            end
        end
    end
    return class and class ~= "" and sec and sec ~= ""
end

function Init()
    return 3
end

local calls, lastSource = 0, nil

function OnCalculate(index)
    if not resolve() then
        if calls == 0 then say("instrument not detected, set FORCE_CLASS / FORCE_SEC") end
        calls = calls + 1
        return nil, nil, nil
    end
    if not subscribed then
        subscribed = true
        if MODE == "book" then
            local okS, res = pcall(Subscribe_Level_II_Quotes, class, sec)
            say("subscribe " .. class .. " " .. sec .. " -> " .. tostring(okS) .. " " .. tostring(res))
        end
        pcall(ParamRequest, class, sec, "NUMBIDS")
        pcall(ParamRequest, class, sec, "NUMOFFERS")
    end
    if index == Size() then
        calls = calls + 1
        local b, o, src, why
        local okB, b1, o1 = pcall(readBook)
        if okB and b1 and o1 then
            b, o, src = b1, o1, "book"
        else
            why = okB and tostring(o1) or tostring(b1)
            -- retry the subscription from time to time
            if calls % 20 == 1 then
                local okS, res = pcall(Subscribe_Level_II_Quotes, class, sec)
                say("book empty (" .. why .. "), resubscribe -> " .. tostring(okS) .. " " .. tostring(res))
            end
            local okP, b2, o2 = pcall(readParams)
            if okP and b2 and o2 then b, o, src = b2, o2, "params (number of orders)" end
        end
        if b and o then
            if src ~= lastSource then
                lastSource = src
                say(string.format("source=%s bids=%s offers=%s", src, tostring(b), tostring(o)))
            end
            if not started then
                started = true
                if index > 1 then bids[index - 1], offers[index - 1] = b, o end
            end
            bids[index], offers[index] = b, o
        end
    end
    local b, o = bids[index], offers[index]
    if not b or not o then return nil, nil, nil end
    local total = b + o
    local imb = total > 0 and (b - o) / total * 100 or 0
    -- above 0: bids dominate (green), below 0: offers dominate (red)
    if imb >= 0 then return imb, 0, imb end
    return 0, imb, imb
end
