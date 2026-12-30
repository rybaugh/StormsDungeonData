-- Offline tests for abandon data left over from one key hiding the next key's scoreboard.
-- Drives the real Events.lua with fake WoW events: vote to abandon, leave, start the key
-- again, time it. The timed run must save as completed and open the scoreboard.
-- Run from the addon folder with Lua 5.1:
--   lua tests/stale_abandon_test.lua

local ADDON = arg and arg[1] or "."
local INSTANCE_ID, CHALLENGE_MAP_ID, KEY_LEVEL, RUN_MS = 2521, 399, 20, 1667634

-- ─── Fake client ────────────────────────────────────────────────────────────
local realPrint = print
print = function() end

local clock, timers, tickers = 1000000, {}, {}
time = function() return clock end
date = os.date
C_Timer = {
    After = function(delay, fn) timers[#timers + 1] = {at = clock + delay, fn = fn} end,
    NewTicker = function(interval, fn)
        local t = {fn = fn}
        t.Cancel = function() t.cancelled = true end
        tickers[#tickers + 1] = t
        return t
    end,
}

-- Move the clock one second at a time, running due timers and every live ticker.
local function advance(seconds)
    for _ = 1, seconds do
        clock = clock + 1
        local due, later = {}, {}
        for _, t in ipairs(timers) do
            if t.at <= clock then due[#due + 1] = t else later[#later + 1] = t end
        end
        timers = later
        for _, t in ipairs(due) do t.fn() end
        local live = {}
        for _, t in ipairs(tickers) do
            if not t.cancelled then live[#live + 1] = t end
        end
        tickers = live
        for _, t in ipairs(live) do
            if not t.cancelled then t.fn() end
        end
    end
end

local world = {}
CreateFrame = function()
    return {RegisterEvent = function() end, RegisterUnitEvent = function() end, SetScript = function() end}
end
GetInstanceInfo = function()
    if world.inDungeon then return "Ruby Life Pools", "party", 8 end
    return "The Waking Shores", "none", 0
end
C_ChallengeMode = {
    IsChallengeModeActive = function() return world.active or false end,
    GetActiveChallengeMapID = function() return world.active and CHALLENGE_MAP_ID or nil end,
    GetActiveKeystoneInfo = function() return world.active and KEY_LEVEL or 0, {}, false end,
    GetChallengeCompletionInfo = function() return world.completion end,
    GetMapUIInfo = function() return "Ruby Life Pools", CHALLENGE_MAP_ID, 1800 end,
    GetDeathCount = function() return 5, 75 end,
    GetStartTime = function() return 0 end,
}
UnitAffectingCombat = function() return world.inCombat or false end
UnitExists = function(unit) return unit == "player" end
UnitName = function() return "Stormarc", nil end
UnitClass = function() return "Shaman", "SHAMAN" end
UnitGUID = function() return "Player-57-0E310AB6" end
UnitGroupRolesAssigned = function() return "DAMAGER" end
GetRealmName = function() return "Illidan" end
GetNormalizedRealmName = GetRealmName
GetRealZoneText = function() return "Ruby Life Pools" end

-- ─── Addon with the pieces around Events.lua faked ──────────────────────────
dofile(ADDON .. "/Core.lua")
local MPT = StormsDungeonData

-- Events:OnEvent swallows handler errors and logs them; collect them so a broken step fails the test.
local handlerErrors = {}
MPT.Log = {
    Log = function(_, level, message)
        if level == "ERROR" then handlerErrors[#handlerErrors + 1] = tostring(message) end
    end,
    Info = function() end,
}

local saved, shown = {}, {}
MPT.Database.CreatePlayerStats = function(_, unitID, name, class, role)
    return {unitID = unitID, name = name, class = class, role = role, guid = UnitGUID(unitID),
        damage = 0, healing = 0, interrupts = 0, deaths = 0, dispels = 0, damageTaken = 0}
end
MPT.Database.CreateRunRecord = function(_, dungeonID, name, level, completed, duration, players)
    return {dungeonID = dungeonID, dungeonName = name, keystoneLevel = level, completed = completed,
        duration = duration, players = players}
end
MPT.Database.SaveRun = function(_, run)
    saved[#saved + 1] = run
    return true
end
MPT.UI.ShowScoreboard = function(_, run) shown[#shown + 1] = run end

local METER_ROW = {damage = 1000000, dps = 1000, healing = 1000, hps = 10, interrupts = 3, dispels = 0, class = "SHAMAN"}
local function meter() return {Stormarc = METER_ROW} end
MPT.DamageMeterCompat = {
    IsWoW12Plus = true,
    GetDamageData = meter, GetHealingData = meter, GetInterruptData = meter, GetDispelData = meter,
    IsRestricted = function() return false end,
}
setmetatable(MPT.DamageMeterCompat, {__index = function() return function() return nil end end})
MPT.CombatLog = {
    playerStats = {}, petOwnerByPetName = {}, petOwners = {}, isTracking = false,
    StartTracking = function(self) self.isTracking = true end,
    StopTracking = function(self) self.isTracking = false end,
}

MPT.ReporterElection = {Reset = function() end, BroadcastPresence = function() end}
MPT.CombatLogFileMonitor = {
    StartMonitoring = function() end, StopMonitoring = function() end, ProcessEvent = function() end,
}

dofile(ADDON .. "/Events.lua")
local Events = MPT.Events

-- ─── Scenario steps ─────────────────────────────────────────────────────────
local MPT_RUN_FIELDS = {"CurrentRunData", "RunJustSaved", "KeyWasAbandoned", "InMythicPlus", "_pendingCombatEndSave",
    "MythicPlusMapID", "MythicPlusKeystoneLevel", "MythicPlusRunStartTimestamp", "LastSavedRunTime",
    "RunCompletionRequirements", "LastRewardsPayload"}

local function reset()
    Events:StopCriteriaCompletionTracker()
    Events:StopRunStateWatcher()
    for _, field in ipairs(MPT_RUN_FIELDS) do MPT[field] = nil end
    timers, tickers, world = {}, {}, {}
    saved, shown, handlerErrors = {}, {}, {}
end

local function enterDungeon()
    world.inDungeon = true
    Events:OnEvent("PLAYER_ENTERING_WORLD")
    advance(10)
end

local function startKey()
    world.active, world.completion = true, nil
    Events:OnEvent("CHALLENGE_MODE_START", INSTANCE_ID)
    advance(120)
end

local function voteToAbandon()
    Events:OnEvent("INSTANCE_ABANDON_VOTE_FINISHED", true)
end

-- The client tears the scenario down while the group is still standing in the dungeon.
local function scenarioTeardown()
    world.active = false
    Events:OnEvent("SCENARIO_UPDATE")
    advance(1)
end

local function leaveDungeon()
    world.inDungeon, world.active = false, false
    Events:OnEvent("PLAYER_ENTERING_WORLD")
    advance(30)
end

local function timeTheKey()
    world.active = false
    world.completion = {mapChallengeModeID = CHALLENGE_MAP_ID, level = KEY_LEVEL, time = RUN_MS, onTime = true,
        keystoneUpgradeLevels = 1, members = {}}
    Events:OnEvent("CHALLENGE_MODE_COMPLETED")
    advance(10)
end

local function checkTimedRun(expectedSaves)
    assert(#saved == expectedSaves, "expected " .. expectedSaves .. " saved runs, got " .. #saved)
    local run = saved[#saved]
    assert(run.abandonReason == nil, "timed run saved as an abandon")
    assert(run.completed == true, "timed run not marked completed")
    assert(run.dungeonID == CHALLENGE_MAP_ID, "wrong dungeonID " .. tostring(run.dungeonID))
    assert(math.abs((run.duration or 0) - RUN_MS / 1000) < 0.01, "wrong duration " .. tostring(run.duration))
    assert(#shown == 1 and shown[1] == run, "scoreboard shown " .. #shown .. " times")
end

local failures, passed = 0, 0
local function test(name, fn)
    reset()
    local ok, err = pcall(fn)
    if handlerErrors[1] then
        ok, err = false, "handler error: " .. handlerErrors[1] .. (err and ("\n  " .. tostring(err)) or "")
    end
    if ok then
        passed = passed + 1
    else
        failures = failures + 1
        realPrint("FAIL " .. name .. "\n  " .. tostring(err))
    end
end

-- ─── Tests ──────────────────────────────────────────────────────────────────
test("a timed key on its own opens the scoreboard", function()
    enterDungeon(); startKey(); timeTheKey()
    checkTimedRun(1)
end)

test("an abandoned key is saved once and opens nothing", function()
    enterDungeon(); startKey(); voteToAbandon(); scenarioTeardown(); leaveDungeon()
    assert(#saved == 1, "expected 1 saved run, got " .. #saved)
    assert(saved[1].abandonReason == "abandon" and saved[1].completed == false)
    assert(#shown == 0)
end)

test("leaving after a saved abandon leaves no run data behind", function()
    enterDungeon(); startKey(); voteToAbandon(); scenarioTeardown(); leaveDungeon()
    assert(MPT.CurrentRunData == nil, "abandon data left in CurrentRunData")
end)

test("a timed key after an abandoned one opens the scoreboard", function()
    enterDungeon(); startKey(); voteToAbandon(); scenarioTeardown(); leaveDungeon()
    enterDungeon(); startKey(); timeTheKey()
    checkTimedRun(2)
end)

test("a timed key after three abandoned ones opens the scoreboard", function()
    for _ = 1, 3 do
        enterDungeon(); startKey(); voteToAbandon(); scenarioTeardown(); leaveDungeon()
    end
    enterDungeon(); startKey(); timeTheKey()
    checkTimedRun(4)
end)

test("an abandon still waiting on combat does not carry into the next key", function()
    enterDungeon(); startKey()
    world.inCombat = true
    voteToAbandon()
    assert(#saved == 0 and MPT.CurrentRunData ~= nil)
    world.inCombat = false
    startKey()
    assert(MPT.CurrentRunData == nil, "abandon data survived the key start")
    timeTheKey()
    checkTimedRun(1)
end)

test("an abandon voted in combat saves when combat ends, then the timed key shows", function()
    enterDungeon(); startKey()
    world.inCombat = true
    voteToAbandon()
    world.inCombat = false
    Events:OnEvent("PLAYER_REGEN_ENABLED")
    assert(#saved == 1 and saved[1].abandonReason == "abandon", "deferred abandon was not saved")
    scenarioTeardown(); leaveDungeon()
    enterDungeon(); startKey(); timeTheKey()
    checkTimedRun(2)
end)

test("completion wins over abandon data when the key start was missed", function()
    enterDungeon(); startKey()
    MPT.CurrentRunData = {dungeonID = INSTANCE_ID, dungeonName = "Ruby Life Pools", keystoneLevel = KEY_LEVEL,
        completed = false, onTime = false, abandonReason = "abandon", players = {}, startTime = clock, saved = false}
    timeTheKey()
    checkTimedRun(1)
end)

realPrint(string.format("%d passed, %d failed", passed, failures))
if failures > 0 then os.exit(1) end
