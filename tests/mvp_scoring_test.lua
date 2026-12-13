-- Offline tests for the scoreboard MVP pick in UI/ScoreboardFrame.lua.
-- Run from the addon folder with Lua 5.1:
--   lua tests/mvp_scoring_test.lua

local ADDON = arg and arg[1] or "."
StormsDungeonData = {}
-- ScoreboardFrame.lua references frame and UI globals at load time; stub any we don't define.
setmetatable(_G, {__index = function() return function() return {} end end})
dofile(ADDON .. "/UI/ScoreboardFrame.lua")
setmetatable(_G, nil)
local Scoreboard = StormsDungeonData.Scoreboard

local failures, passed = 0, 0

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failures = failures + 1
        print("FAIL " .. name .. "\n  " .. tostring(err))
    end
end

-- Each player sits at their spec's average share of the group in Season 2 top logs
-- (damage, healing, kicks, dispels as percentages), so nobody beat their own norm.
local function NormGroup()
    return {
        {name = "Blood",   role = "TANK",    specID = 250,  class = "DEATHKNIGHT", damage = 16.5, healing = 43.7, interrupts = 32.2, dispels = 0.1,  deaths = 0},
        {name = "HolyPal", role = "HEALER",  specID = 65,   class = "PALADIN",     damage = 4.5,  healing = 50.0, interrupts = 0,    dispels = 62.7, deaths = 0},
        {name = "Aug",     role = "DAMAGER", specID = 1473, class = "EVOKER",      damage = 25.8, healing = 5.0,  interrupts = 19.7, dispels = 29.4, deaths = 0},
        {name = "Fury",    role = "DAMAGER", specID = 72,   class = "WARRIOR",     damage = 27.4, healing = 4.4,  interrupts = 28.1, dispels = 0.8,  deaths = 0},
        {name = "Boomie",  role = "DAMAGER", specID = 102,  class = "DRUID",       damage = 26.5, healing = 2.4,  interrupts = 6.0,  dispels = 21.4, deaths = 0},
    }
end

local function Ranking(players)
    local byName = {}
    for _, row in ipairs(Scoreboard:GetMVPRanking({players = players})) do
        byName[row.name] = row
    end
    return byName
end

local function Find(players, name)
    for _, p in ipairs(players) do
        if p.name == name then return p end
    end
end

test("every spec has a weight row of four non-negative numbers", function()
    local f = assert(io.open(ADDON .. "/UI/ScoreboardFrame.lua", "r"))
    local src = f:read("*a")
    f:close()
    local block = src:match("local SPEC_MVP_WEIGHTS = (%b{})")
    assert(block, "SPEC_MVP_WEIGHTS table not found")
    local rows = 0
    for a, b, c, d in block:gmatch("%[%d+%]%s*=%s*{%s*([%d%.]+),%s*([%d%.]+),%s*([%d%.]+),%s*([%d%.]+)%s*}") do
        rows = rows + 1
        for _, v in ipairs({a, b, c, d}) do assert(tonumber(v) >= 0) end
    end
    assert(rows == 40, "expected 40 spec rows, got " .. rows)
end)

test("a group playing to its specs' norms has no runaway MVP", function()
    local lo, hi = math.huge, 0
    for _, row in pairs(Ranking(NormGroup())) do
        lo, hi = math.min(lo, row.score), math.max(hi, row.score)
    end
    assert(lo > 0)
    assert(hi / lo < 1.25, string.format("scores spread %.3f to %.3f", lo, hi))
end)

test("a healer who out-heals their norm takes MVP", function()
    local g = NormGroup()
    Find(g, "HolyPal").healing = 70
    assert(Scoreboard:ComputeMVPName({players = g}) == "HolyPal")
end)

test("Augmentation at its norm loses to a DPS ahead of theirs", function()
    local g = NormGroup()
    Find(g, "Fury").damage = 33
    assert(Scoreboard:ComputeMVPName({players = g}) == "Fury")
end)

test("a 60s kick doesn't bury Balance under a kick-heavy DPS", function()
    -- Same damage share; Balance has its usual few kicks, Fury its usual many.
    local g = NormGroup()
    Find(g, "Boomie").damage = 28
    Find(g, "Fury").damage = 28
    local r = Ranking(g)
    assert(r.Boomie.score > r.Fury.score,
        string.format("Boomie %.3f vs Fury %.3f", r.Boomie.score, r.Fury.score))
end)

test("Rogue dispels (Cloak self-cleanses, Shiv) add nothing to the score", function()
    for _, spec in ipairs({259, 260, 261}) do
        local g = NormGroup()
        local p = Find(g, "Fury")
        p.specID, p.class = spec, "ROGUE"
        p.dispels = 0
        local without = Ranking(g).Fury.score
        p.dispels = 25
        local with = Ranking(g).Fury.score
        assert(math.abs(with - without) < 1e-9, string.format("spec %d: %.4f vs %.4f", spec, with, without))
    end
end)

test("a Subtlety Rogue topping damage and kicks with no dispels takes MVP", function()
    local g = NormGroup()
    local p = Find(g, "Fury")
    p.name, p.specID, p.class = "Sub", 261, "ROGUE"
    -- Top damage and kicks in the group, nothing to dispel. Placed 3rd when Rogues had a dispel weight.
    p.damage, p.interrupts, p.dispels = 28, 30, 0
    assert(Scoreboard:ComputeMVPName({players = g}) == "Sub")
end)

-- Fury's score with `deaths` deaths over its score with none, when Fury took `share` of the
-- group's avoidable damage (the rest split evenly over the other four).
local function DeathRatio(deaths, share)
    local function Score(d)
        local g = NormGroup()
        for _, p in ipairs(g) do p.avoidableDamageTaken = (1 - share) / 4 * 1000 end
        local fury = Find(g, "Fury")
        fury.avoidableDamageTaken = share * 1000
        fury.deaths = d
        return Ranking(g).Fury.score
    end
    return Score(deaths) / Score(0)
end

test("a death with little avoidable damage costs 3%", function()
    for _, share in ipairs({0, 0.1, 0.2}) do
        local r = DeathRatio(1, share)
        assert(math.abs(r - 0.97) < 1e-9, string.format("share %.2f: ratio %.6f", share, r))
    end
end)

test("a death with double an even share of avoidable damage costs 8%", function()
    for _, share in ipairs({0.4, 0.7}) do
        local r = DeathRatio(2, share)
        assert(math.abs(r - 0.92 ^ 2) < 1e-9, string.format("share %.2f: ratio %.6f", share, r))
    end
end)

test("the death cost climbs evenly between an even and a double share", function()
    local r = DeathRatio(1, 0.3)
    assert(math.abs(r - 0.945) < 1e-9, string.format("ratio %.6f", r))
end)

test("one clean death doesn't cost a clear winner MVP", function()
    local g = NormGroup()
    local fury = Find(g, "Fury")
    fury.damage, fury.deaths = 31, 1
    assert(Scoreboard:ComputeMVPName({players = g}) == "Fury")
end)

test("players without a specID fall back to class, then role, weights", function()
    local g = NormGroup()
    Find(g, "Boomie").specID = nil
    local p = Find(g, "Fury")
    p.specID, p.class = nil, nil
    local r = Ranking(g)
    assert(r.Boomie.score > 0 and r.Fury.score > 0)
end)

print(string.format("%d passed, %d failed", passed, failures))
if failures > 0 then os.exit(1) end
