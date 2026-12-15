-- Adventurer's Kit offline smoke tests (Lua 5.1 / LuaJIT).
--   lua5.1 tests\run.lua        (or: powershell -File tests\run.ps1)
--   lua5.1 tests\run.lua -v     (also list auto-stubbed globals and chat output)
-- Loads the 3 code addons in .toc order with (ADDON_NAME, NS), fires ADDON_LOADED /
-- PLAYER_LOGIN / PLAYER_ENTERING_WORLD on a fake game (tests\wowstub.lua, tests\fake_questie.lua),
-- then exercises the key logic paths. Exit code 0 = all passed.
-- What it cannot check: rendering / layout, real secure frames and taint, combat lockdown
-- beyond the InCombatLockdown() flag, real Questie data, the real map / world coordinates.

local verbose = false
for _, a in ipairs(arg or {}) do if a == "-v" then verbose = true end end

local scriptDir = ((arg and arg[0]) or ""):match("^(.*)[/\\][^/\\]*$") or "."
local ROOT = scriptDir .. "/.."
local function out(s) io.write(tostring(s), "\n") end

local W = dofile(scriptDir .. "/wowstub.lua")
local Q = assert(loadfile(scriptDir .. "/fake_questie.lua"))(W)
W.metadata = {}
W.loadedAddons = {}

---------------------------------------------------------------------------
-- Tiny test framework
---------------------------------------------------------------------------
local results, current = {}, nil
local function check(cond, msg)
    if not cond then current.fails[#current.fails + 1] = msg end
    return cond
end
local function eq(got, want, msg)
    return check(got == want, ("%s: expected %s, got %s"):format(msg or "value", tostring(want), tostring(got)))
end
local function test(name, fn)
    current = { name = name, fails = {} }
    local errBefore = #W.errors
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then current.fails[#current.fails + 1] = "Lua error: " .. tostring(err) end
    for i = errBefore + 1, #W.errors do
        current.fails[#current.fails + 1] = "Lua error in a handler: " .. W.errors[i]
    end
    results[#results + 1] = current
end
local function firstLine(body) return (body or ""):match("^[^\n]*") end
local function hasLine(body, line) return (("\n" .. (body or "") .. "\n"):find("\n" .. line .. "\n", 1, true)) ~= nil end
local function contains(s, part) return (s or ""):find(part, 1, true) ~= nil end

---------------------------------------------------------------------------
-- Loading
---------------------------------------------------------------------------
local function readToc(folder)
    local files, meta = {}, {}
    for line in io.lines(ROOT .. "/" .. folder .. "/" .. folder .. ".toc") do
        line = line:gsub("\r$", "")
        local k, v = line:match("^##%s*([%w%-]+)%s*:%s*(.-)%s*$")
        if k then
            meta[k] = v
        elseif line:match("%S") and not line:match("^%s*#") then
            files[#files + 1] = (line:gsub("^%s+", ""):gsub("%s+$", ""):gsub("\\", "/"))
        end
    end
    return files, meta
end

local ADDONS = { "AdventurersKit", "AdventurersKit_Bags", "AdventurersKit_Buffs" }
local loadProblems = {}
local sourceFiles = {}

local function loadAddon(folder)
    local files, meta = readToc(folder)
    W.metadata[folder] = meta
    local NS = {} -- every addon gets its own private table, like the game does
    for _, f in ipairs(files) do
        local path = ROOT .. "/" .. folder .. "/" .. f
        sourceFiles[#sourceFiles + 1] = path
        local chunk, err = loadfile(path)
        if not chunk then
            loadProblems[#loadProblems + 1] = "syntax: " .. tostring(err)
        else
            W.trackGlobals = true
            local ok, e = xpcall(function() chunk(folder, NS) end, debug.traceback)
            W.trackGlobals = false
            if not ok then loadProblems[#loadProblems + 1] = folder .. "/" .. f .. ": " .. tostring(e) end
        end
    end
    W.loadedAddons[folder] = true
end

Q.Install()
-- the test world: you stand in Elwynn Forest, 4 quests in the log (103 is ready to turn in)
Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
W.MovePlayer(1429, 0.50, 0.55)

for _, a in ipairs(ADDONS) do loadAddon(a) end
-- SavedVariables arrive after the files ran, right before ADDON_LOADED (first login: none)
for _, a in ipairs(ADDONS) do W.Fire("ADDON_LOADED", a) end
W.Fire("PLAYER_LOGIN")
W.Fire("PLAYER_ENTERING_WORLD", true, false)
W.Advance(12)

local NS = rawget(_G, "QuestFocusNS")

---------------------------------------------------------------------------
-- Tests
---------------------------------------------------------------------------
local ALLOWED_GLOBAL = { "^SLASH_", "^BINDING_", "^QuestFocus", "^AdventurersKit" }

test("load: all files, events, SavedVariables", function()
    for _, p in ipairs(loadProblems) do check(false, p) end
    check(NS ~= nil, "QuestFocusNS (shared namespace) exists")
    check(type(rawget(_G, "QuestFocusDB")) == "table", "QuestFocusDB created at ADDON_LOADED")
    check(type(SlashCmdList.QUESTFOCUS) == "function", "slash handler registered")
    eq(rawget(_G, "SLASH_QUESTFOCUS1"), "/ak", "/ak is the primary slash command")
    eq(rawget(_G, "SLASH_QUESTFOCUS2"), "/qf", "/qf kept as an alias")
    for name, where in pairs(W.newGlobals) do
        local ok = false
        for _, p in ipairs(ALLOWED_GLOBAL) do if name:find(p) then ok = true end end
        check(ok, ("accidental global '%s' (%s)"):format(name, where))
    end
end)

test("version: .toc files match the top release note", function()
    local v = W.metadata.AdventurersKit.Version
    eq(NS.Version(), v, "NS.Version()")
    eq(NS.RELEASE_NOTES[1].version, v, "top entry of NOTES")
    eq(W.metadata.AdventurersKit_Bags.Version, v, "Bags .toc")
    eq(W.metadata.AdventurersKit_Buffs.Version, v, "Buffs .toc")
end)

test("SelectQuest: focus, saved quest, macro", function()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    eq(NS.state.questId, 100, "focused quest")
    eq(QuestFocusDB.lastQuest, 100, "QuestFocusDB.lastQuest")
    local m = W.macros.AKit
    check(m ~= nil, "AKit macro created")
    check(m and contains(m.body, "Kobold Vermin"), "macro targets the quest mob")
    check(#NS.state.objectives == 1, "one objective")
    -- no-ops
    NS.SelectQuest(nil)
    NS.SelectQuest(0)
    eq(NS.state.questId, 100, "SelectQuest(nil / 0) keeps the focus")
end)

test("marker: open world map defers the built-in pin and super-track", function()
    local C, wm = NS.C, WorldMapFrame
    local st, orig = {}, C_SuperTrack.SetSuperTrackedUserWaypoint
    C_SuperTrack.SetSuperTrackedUserWaypoint = function(v) st[#st + 1] = v end
    local p = { map = 1429, x = 40, y = 60 }
    C.ClearWaypoint()
    W.userWaypoint, st = nil, {}
    wm:Show()
    C.SetWaypoint(p, "A")
    eq(W.userWaypoint, nil, "no user waypoint while the map is open")
    eq(#st, 0, "super-tracking untouched while the map is open")
    eq(NS.state.waypoint and NS.state.waypoint.title, "A", "own marker state set at once")
    wm:Hide()
    check(W.userWaypoint ~= nil, "user waypoint set when the map closes")
    eq(st[1], true, "super-track applied when the map closes")
    wm:Show()
    C.ClearWaypoint()
    check(W.userWaypoint ~= nil, "clear deferred while the map is open")
    wm:Hide()
    eq(W.userWaypoint, nil, "user waypoint cleared when the map closes")
    wm:Show()
    C.SetWaypoint(p, "B", true)
    check(W.userWaypoint ~= nil, "forced (map button) pin is set at once")
    wm:Hide()
    C.ClearWaypoint()
    C_SuperTrack.SetSuperTrackedUserWaypoint = orig
end)

test("macro: first line keeps a living hostile target", function()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    local build = function() return NS.C.BuildMacroBody(NS.state.objectives, nil) end
    W.units.target = nil
    local body = build()
    eq(firstLine(body), "/cleartarget [noharm][dead]", "no target")
    check(hasLine(body, "/targetexact [noexists] Kobold Vermin"), "targets by name: " .. body)
    check(hasLine(body, "/cleartarget [dead]"), "drops corpses")
    check(contains(body, "/ping"), "solo 'ask' mode pings a new target")

    W.units.target = { name = "Kobold Vermin", hostile = true }
    body = build()
    eq(firstLine(body), "/cleartarget [noharm][dead]", "living quest mob as target is kept")
    check(contains(body, "/ping [nocombat,@target,harm,nodead] attack"), "already targeted quest mob: still pinged")

    W.units.target = { name = "Murloc Raider", hostile = true }
    eq(firstLine(build()), "/cleartarget", "living non-quest enemy is dropped")

    W.units.target = { name = "Murloc Raider", hostile = true, tapped = true }
    eq(firstLine(build()), "/cleartarget", "tapped enemy is dropped")

    W.units.target = { name = "Kobold Vermin", hostile = true, dead = true }
    eq(firstLine(build()), "/cleartarget [noharm][dead]", "dead target: the [dead] condition clears it")

    W.units.target = { name = "Kobold Vermin", hostile = true, tapped = true }
    eq(firstLine(build()), "/cleartarget", "quest mob tapped by someone else is dropped")

    W.units.target = { name = "Guard Thomas", hostile = false }
    eq(firstLine(build()), "/cleartarget [noharm][dead]", "friendly target: [noharm] clears it")

    -- nameplate mode: /target nameplateN
    W.cvars.nameplateShowEnemies = "1"
    NS.state.pick = "nameplate3"
    W.units.nameplate3 = { name = "Kobold Vermin", hostile = true }
    W.units.target = { name = "Kobold Vermin", hostile = true }
    eq(firstLine(build()), "/target [noharm][dead] nameplate3", "nameplate pick keeps a living target")
    W.units.target = { name = "Murloc Raider", hostile = true }
    eq(firstLine(build()), "/target nameplate3", "nameplate pick replaces a non-quest enemy")
    NS.state.pick = "busy"
    eq(firstLine(build()), "/run QuestFocusNS.Busy()", "all quest mobs tapped: short warning call first")
    NS.state.pick = nil
    W.units.nameplate3 = nil
    W.cvars.nameplateShowEnemies = "0"
    W.units.target = nil

    -- turn-in: friendly NPC, always retarget
    W.Advance(1)
    NS.SelectQuest(103, "Report to Goldshire", true, true)
    W.units.target = { name = "Kobold Vermin", hostile = true }
    body = build()
    eq(firstLine(body), "/cleartarget", "turn-in always retargets")
    check(hasLine(body, "/targetexact [noexists] Marshal McBride"), "turn-in targets the NPC: " .. body)
    W.units.target = nil
end)

test("macro: 255 character limit", function()
    local sources = {}
    for i = 1, 40 do
        sources[#sources + 1] = { id = 5000 + i, name = ("Very Long Named Test Creature %02d"):format(i), isNpc = true }
    end
    local objs = { { desc = "x", completed = false, sources = sources } }
    NS.state.extra = nil -- nearby quests would add names
    QuestFocusDB.startAttack, QuestFocusDB.useSpell, QuestFocusDB.spell = true, true, "Heroic Strike"
    local body, n = NS.C.BuildMacroBody(objs, nil)
    check(#body <= 255, ("body is %d chars"):format(#body))
    eq(n, 40, "every name counts for targeting")
    check(contains(body, "/startattack"), "auto attack line kept")
    check(contains(body, "/cast [@target,harm,nodead] Heroic Strike"), "spell line kept")
    QuestFocusDB.startAttack, QuestFocusDB.useSpell, QuestFocusDB.spell = nil, nil, nil
    -- the real macro, after a refresh
    NS.C.UpdateMacro()
    check(#(W.macros.AKit.body) <= 255, "saved macro under 255")
    -- nothing to target
    local b2, n2 = NS.C.BuildMacroBody({}, nil)
    eq(n2, 0, "empty objective list")
    check(contains(b2, "no targetable mob"), "empty body says so")
end)

test("macro: combat defers the edit", function()
    W.inCombat = true
    NS.C.ApplyMacro("/say combat test")
    eq(NS.state.pendingBody, "/say combat test", "pending body in combat")
    W.inCombat = false
    W.Fire("PLAYER_REGEN_ENABLED")
    -- with a focused quest the macro is rebuilt fresh after combat (the deferred body may be stale)
    check(NS.state.questId ~= nil, "a quest is focused here")
    eq(W.macros.AKit.body, (NS.C.BuildMacroBody(NS.state.objectives, nil)), "fresh body after combat")
    eq(NS.state.pendingBody, nil, "pending cleared")
    NS.C.UpdateMacro()
end)

test("macro: old QFocus macro renamed in place to AKit", function()
    local slot = GetMacroIndexByName("AKit")
    check(slot > 0, "AKit macro exists")
    -- pretend it still has the pre-0.8.0 name
    W.macroOrder[slot], W.macros.QFocus, W.macros.AKit = "QFocus", W.macros.AKit, nil
    local before = #W.macroOrder
    NS.C.ApplyMacro("/say renamed")
    eq(#W.macroOrder, before, "no second macro created")
    eq(GetMacroIndexByName("AKit"), slot, "same macro index (action bar slot kept)")
    eq(GetMacroIndexByName("QFocus"), 0, "old name gone")
    eq(W.macros.AKit and W.macros.AKit.body, "/say renamed", "body written to the renamed macro")
    NS.C.UpdateMacro()
end)

test("next / previous quest: deferral rules", function()
    W.MovePlayer(1429, 0.50, 0.55)
    NS.ClearDeferredQuests()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    local route = NS.QuestNavRoute()
    check(#route >= 2, "route has the other quests")
    for _, s in ipairs(route) do check(s.qid ~= 100, "route leaves out the focused quest") end
    local first = route[1] and route[1].qid
    W.Advance(1)
    NS.NextQuest()
    eq(NS.state.questId, first, "next goes to the first stop of the route")
    check(NS.DeferredQuests()[100], "the quest you left is skipped")
    check(rawget(NS.CharDB(), "deferredQuests") and rawget(NS.CharDB(), "deferredQuests")[100], "skip saved per character")
    local r2 = NS.QuestNavRoute()
    local last = r2[#r2]
    check(last and last.qid == 100 and last.deferred, "skipped quest at the end of the route, flagged")

    W.Advance(1)
    NS.PrevQuest()
    eq(NS.state.questId, 100, "previous goes back")
    check(not NS.DeferredQuests()[100], "picking the quest yourself ends its skip")

    W.Advance(1)
    NS.NextQuest()
    check(NS.DeferredQuests()[100], "skipped again")
    W.Fire("QUEST_REMOVED", 100)
    check(not NS.DeferredQuests()[100], "QUEST_REMOVED ends the skip")

    W.Advance(1)
    NS.SelectQuest(102, "Investigate Echo Ridge", false, true)
    W.Advance(1)
    NS.NextQuest()
    check(NS.DeferredQuests()[102], "102 skipped")
    W.Fire("QUEST_TURNED_IN", 999, 0, 0)
    check(next(NS.DeferredQuests()) == nil, "turning in any quest ends every skip")

    -- (a) the quest you jumped to becomes ready to turn in
    W.Advance(1)
    NS.SelectQuest(102, "Investigate Echo Ridge", false, true)
    W.Advance(1)
    NS.NextQuest()
    local anchor = NS.state.questId
    check(NS.DeferredQuests()[102], "102 skipped (anchor test)")
    for _, e in ipairs(W.log) do if e.qid == anchor then e.complete = true end end
    W.Fire("QUEST_LOG_UPDATE")
    check(next(NS.DeferredQuests()) == nil, "anchor quest ready to turn in ends every skip")
    for _, e in ipairs(W.log) do if e.qid == anchor and e.qid ~= 103 then e.complete = nil end end
    W.Advance(3)
end)

test("bags warning tiers (10 / 5 / 2 free)", function()
    check(NS.BuffsOutsideWarnings ~= nil, "Buffs module exported OutsideWarnings")
    if not NS.BuffsOutsideWarnings then return end
    W.player.resting, W.player.auras = false, {}
    local function scenario(free, yd)
        W.bags = { [0] = { 16, free }, { 10, 0 }, { 10, 0 }, { 10, 0 }, { 10, 0 } }
        W.PlaceNear(1429, 0.30, 0.80, yd) -- the vendor (Test Armorer) stands at 30, 80
        W.Advance(6)                      -- vendor search cache: 5 s
        local rows = {}
        for _, r in ipairs(NS.BuffsOutsideWarnings()) do rows[r.slot.key] = r end
        return rows
    end
    check(not scenario(12, 250).w_bags, "12 free: no bags row")
    local r = scenario(10, 250).w_bags
    check(r and contains(r.status, "|cffffcc33"), "10 free, vendor 250 yd: mild bags row")
    check(not scenario(10, 350).w_bags, "10 free, vendor 350 yd: nothing")
    r = scenario(5, 550).w_bags
    check(r and contains(r.status, "|cffff8833"), "5 free, vendor 550 yd: medium bags row")
    check(not scenario(5, 650).w_bags, "5 free, vendor 650 yd: nothing")
    r = scenario(2, 3000).w_bags
    check(r and contains(r.status, "|cffff2020") and contains(r.status, "almost full"), "2 free: urgent at any distance")
    r = scenario(0, 3000).w_bags
    check(r and contains(r.status, "full"), "0 free: full")
    local rows = scenario(10, 100)
    check(rows.w_vendor and not rows.w_bags, "vendor within 150 yd: one Vendor nearby row instead")
    W.player.resting = true
    rows = scenario(2, 3000)
    check(next(rows) == nil, "in town: no outside warnings")
    W.player.resting = false
    W.bags = { [0] = { 16, 10 }, { 10, 5 }, { 10, 5 }, { 10, 5 }, { 10, 5 } }
end)

test("in town: inn, resting, sleeping bag, taxi", function()
    local BAG = { name = "Cozy Sleeping Bag", spellId = 429959, count = 3, expires = W.time + 3600 }
    local function at(x, y, resting, auras, taxi)
        W.MovePlayer(1429, x, y)
        W.player.resting, W.player.auras, W.player.onTaxi = resting, auras or {}, taxi or false
        W.Advance(5) -- inn / aura caches
        return NS.InTown()
    end
    eq(at(0.30, 0.80, false), false, "out in the world")
    eq(at(0.30, 0.80, true), true, "resting (city / inn building)")
    eq(at(0.30, 0.80, true, { BAG }), false, "sleeping bag out in the world is not town")
    eq(at(0.30, 0.80, true, { { name = "Cozy Sleeping Bag", spellId = 1 } }), false, "sleeping bag found by name")
    eq(at(0.72, 0.20, false), true, "within 250 yd of an innkeeper (village)")
    eq(at(0.72, 0.20, true, { BAG }), true, "sleeping bag next to an inn is still town")
    eq(at(0.72, 0.20, true, nil, true), false, "on a taxi: never town")
    QuestFocusDB.noCityMode = true
    eq(NS.InCity(), false, "city list off: InCity false")
    eq(NS.InTown(), false, "...InTown (taxi) false")
    QuestFocusDB.noCityMode = nil
    at(0.50, 0.55, false)
end)

-- 0.7.9: no per-place ignore list; "Open automatically in towns" option + the panel's town icon
test("city list: auto-open option, town icon toggle", function()
    local city = _G.QuestFocusCityList
    local saveBags = W.bags
    W.bags = { [0] = { 16, 0 }, { 10, 0 }, { 10, 0 }, { 10, 0 }, { 10, 0 } } -- full bags: a Sell errand always shows
    local function arrive(resting)
        W.MovePlayer(1429, 0.30, 0.80) -- no innkeeper nearby: only resting makes it a town
        W.player.resting, W.player.auras, W.player.onTaxi = resting, {}, false
        W.Fire("PLAYER_UPDATE_RESTING")
        W.Advance(9)
    end
    check(NS.panel.cityBtn ~= nil, "panel has the town icon")
    arrive(false)
    eq(city:IsShown(), false, "out of town: closed")
    eq(NS.CityAutoOpen(), true, "auto-open is on by default")
    QuestFocusDB.cityNoAuto = true
    arrive(true)
    eq(city:IsShown(), false, "auto-open off: stays closed in town")
    NS.ToggleCityList()
    eq(city:IsShown(), true, "town icon opens it")
    NS.ToggleCityList()
    eq(city:IsShown(), false, "...and closes it")
    arrive(false)
    QuestFocusDB.cityNoAuto = nil
    arrive(true)
    eq(city:IsShown(), true, "auto-open on: opens in town")
    NS.ToggleCityList()
    W.Advance(9)
    eq(city:IsShown(), false, "closed by hand: stays closed in this town")
    arrive(false)
    NS.ToggleCityList()
    eq(city:IsShown(), true, "town icon opens it outside towns too")
    check(contains(city.title:GetText(), "nearby") or contains(city.title:GetText(), "Not in town"), "...with a not-in-town title")
    W.Advance(10)
    eq(city:IsShown(), true, "opened by hand: stays open outside towns")
    NS.ToggleCityList()
    QuestFocusDB.noCityMode = true
    arrive(true)
    eq(city:IsShown(), false, "city list off: no auto-open")
    NS.ToggleCityList()
    eq(city:IsShown(), true, "city list off: the icon still opens it")
    NS.ToggleCityList()
    QuestFocusDB.noCityMode = nil
    -- "Hide for 20 min": no auto-open for 20 minutes (also in the next town), the icon still opens it
    arrive(false)
    arrive(true)
    eq(city:IsShown(), true, "hide button: list is up in town")
    city.hideBtn:GetScript("OnClick")(city.hideBtn)
    eq(city:IsShown(), false, "hide button closes it")
    local untilT = NS.CharDB().cityHideUntil
    check(untilT and untilT - time() > 1190 and untilT - time() <= 1200, "hidden until now + 20 min (per character)")
    arrive(false)
    arrive(true)
    eq(city:IsShown(), false, "hidden: no auto-open in the next town either")
    NS.ToggleCityList()
    eq(city:IsShown(), true, "hidden: the icon still opens it")
    NS.ToggleCityList()
    NS.CharDB().cityHideUntil = time() - 1
    arrive(false)
    arrive(true)
    eq(city:IsShown(), true, "after 20 minutes it opens by itself again")
    NS.CharDB().cityHideUntil = nil
    check(NS.ResetCityIgnore == nil and NS.CityIgnoredHere == nil, "ignore list functions are gone")
    W.bags = saveBags
    arrive(false)
    W.MovePlayer(1429, 0.50, 0.55)
end)

-- minimize toggle (NS.Style.MinimizeButton): the panel keeps only the title + objectives, the city
-- list only its header; both saved per character
test("minimize: quest panel and city list, per character", function()
    local panel, city = NS.panel, _G.QuestFocusCityList
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    NS.Panel_Update()
    local fullH = panel:GetHeight()
    check(panel.minBtn ~= nil, "panel has a minimize button")
    eq(panel.footer:IsShown(), true, "full panel: footer shown")
    panel.minBtn:GetScript("OnClick")(panel.minBtn)
    eq(NS.CharDB().panelMin, true, "minimized state saved per character")
    eq(rawget(QuestFocusDB, "panelMin"), nil, "...not account-wide")
    eq(panel.stats:IsShown(), false, "minimized: no stat boxes")
    eq(panel.footer:IsShown(), false, "minimized: no footer")
    eq(panel.extraHeader:IsShown(), false, "minimized: no also nearby")
    check(not (panel.tiToggle and panel.tiToggle:IsShown()), "minimized: no route")
    eq(panel.lines[1] and panel.lines[1]:IsShown(), true, "minimized: the objective line stays")
    check(panel:GetHeight() < fullH, ("minimized panel is smaller (%s < %s)"):format(tostring(panel:GetHeight()), tostring(fullH)))
    NS.Panel_Update() -- keeps updating live, still minimized
    eq(panel.footer:IsShown(), false, "update keeps it minimized")
    panel.minBtn:GetScript("OnClick")(panel.minBtn)
    eq(NS.CharDB().panelMin, nil, "restored")
    eq(panel.footer:IsShown(), true, "restored: footer back")
    eq(panel:GetHeight(), fullH, "restored: full height")

    check(city.minBtn ~= nil, "city list has a minimize button")
    NS.ToggleCityList()
    eq(city:IsShown(), true, "city list open")
    local cityH, cityW, cityR = city:GetHeight(), city:GetWidth(), city:GetRight()
    city.minBtn:GetScript("OnClick")(city.minBtn)
    eq(NS.CharDB().cityMin, true, "city minimized, per character")
    check(city:GetWidth() < cityW, "minimized city list is narrower (fits the header)")
    check(city:GetWidth() >= city.title:GetStringWidth() + 100, "minimized width still fits the title and buttons")
    eq(city.guideBtn:IsShown(), false, "minimized: Directions hidden")
    eq(city.__pts[1][1], "TOPRIGHT", "width change keeps the top-right corner")
    eq(city.__pts[1][4], cityR, "top-right corner stays where it was")
    eq(city.hideBtn:IsShown(), false, "minimized: bottom buttons hidden")
    eq(city.foot:IsShown(), false, "minimized: footer hint hidden")
    check(city:GetHeight() < cityH, "minimized city list is only the header")
    eq(city.minBtn.__normalTex, "Interface\\Buttons\\UI-PlusButton-Up", "restore icon while minimized")
    city.minBtn:GetScript("OnClick")(city.minBtn)
    eq(NS.CharDB().cityMin, nil, "city restored")
    eq(city.hideBtn:IsShown(), true, "restored: bottom buttons back")
    eq(city:GetHeight(), cityH, "restored: full height")
    eq(city:GetWidth(), cityW, "restored: full width")
    eq(city.guideBtn:IsShown(), true, "restored: Directions back")
    NS.ToggleCityList()
end)

-- header buttons (prev / next arrows, map, clear focus): fixed size and a fixed slot at the panel's right
-- edge, never anchored to the title's end. Same anchors and sizes for short / long titles, turn-in vs
-- objective state, minimized and the farm view; the title has a fixed width (long names are cut).
test("panel header: arrows keep their size and place", function()
    local panel = NS.panel
    local btns = { prev = panel.prevBtn, next = panel.nextBtn, map = panel.mapBtn, clear = panel.clearBtn }
    local function snap()
        local t = {}
        for k, b in pairs(btns) do
            local p = (b.__pts or {})[1] or {}
            check(#(b.__pts or {}) == 1, k .. ": exactly one anchor")
            check(p[2] ~= panel.title, k .. ": not anchored to the title")
            t[k] = table.concat({ tostring(b:GetWidth()), tostring(b:GetHeight()), tostring(p[1]),
                tostring(p[2]), tostring(p[3]), tostring(p[4]), tostring(p[5]) }, "|")
        end
        return t
    end
    local function same(a, b, what)
        for k in pairs(btns) do eq(b[k], a[k], what .. ": " .. k .. " unchanged") end
    end
    W.Advance(1)
    NS.SelectQuest(100, "Kobold", false, true)
    NS.Panel_Update()
    eq(panel.prevBtn:GetWidth(), 18, "arrow is 18 px wide")
    eq(panel.prevBtn:GetHeight(), 18, "arrow is 18 px tall")
    eq(panel.nextBtn:GetWidth(), panel.prevBtn:GetWidth(), "both arrows the same size")
    check(panel.prevBtn:IsShown() and panel.nextBtn:IsShown(), "arrows shown in quest view")
    local base, titleW = snap(), panel.title:GetWidth()
    NS.SelectQuest(100, "Kobold Camp Cleanup and a Very Long Quest Name That Does Not Fit", false, true)
    NS.Panel_Update()
    same(base, snap(), "long title")
    eq(panel.title:GetWidth(), titleW, "title width does not follow the text")
    NS.SelectQuest(100, "Kobold Camp Cleanup", true, true)
    NS.Panel_Update()
    same(base, snap(), "ready to turn in")
    panel.minBtn:GetScript("OnClick")(panel.minBtn)
    same(base, snap(), "minimized")
    panel.minBtn:GetScript("OnClick")(panel.minBtn)
    if NS.Farm then
        SlashCmdList.QUESTFOCUS("farm start")
        NS.Panel_Update()
        check(NS.Farm.Viewing(), "farm view shown")
        same(base, snap(), "farm view")
        local pb = NS.Farm.pauseBtn
        if pb then
            eq(pb:GetWidth(), panel.nextBtn:GetWidth(), "pause button as wide as the arrows")
            eq(pb:GetHeight(), panel.nextBtn:GetHeight(), "pause button as tall as the arrows")
            -- session controls left of the page arrows, in their own group: [pause][stop] | [prev][next]
            local sb, sep = NS.Farm.stopBtn, NS.Farm.hdrSep
            local sp, pp = (sb.__pts or {})[1] or {}, (pb.__pts or {})[1] or {}
            check(sp[1] == "RIGHT" and sp[2] == panel.prevBtn and sp[3] == "LEFT" and sp[4] <= -10,
                "stop button left of the arrows with a gap")
            check(pp[1] == "RIGHT" and pp[2] == sb and pp[3] == "LEFT", "pause button left of the stop button")
            check(sep and sep:IsShown(), "a divider between the session controls and the arrows")
            check(panel.title:GetWidth() < titleW, "farm title ends before the session controls")
        end
        SlashCmdList.QUESTFOCUS("farm stop")
    end
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    NS.Panel_Update()
end)

-- zone focus is per character: an alt must not inherit the main's focus (its hidden tracked list) or settings
test("zone focus: per character, old account-wide values migrated once", function()
    local db, c = QuestFocusDB, NS.CharDB()
    local savedPrompt, savedFollow = rawget(c, "noZonePrompt"), rawget(c, "zoneAutoFollow")
    c.noZonePrompt, c.zoneAutoFollow, c.zoneFocus = nil, nil, nil
    -- old account-wide values: settings move to this character, the focus (owner unknown) is dropped
    db.zoneFocus = { zone = "Elwynn Forest", removed = { [100] = true }, added = {} }
    db.noZonePrompt, db.zoneAutoFollow = true, true
    c = NS.CharDB()
    eq(rawget(c, "noZonePrompt"), true, "ask setting moved to the character")
    eq(rawget(c, "zoneAutoFollow"), true, "follow setting moved to the character")
    eq(rawget(c, "zoneFocus"), nil, "focus of an unknown character dropped")
    eq(rawget(db, "zoneFocus"), nil, "old focus key cleared")
    eq(rawget(db, "noZonePrompt"), nil, "old ask key cleared")
    eq(rawget(db, "zoneAutoFollow"), nil, "old follow key cleared")
    -- an active focus with a known owner goes only to that character
    local alt, main = {}, {}
    NS.MigrateZoneFocus({ zoneFocus = { zone = "Duskwood", owner = "Main-Realm" } }, alt, "Alt-Realm")
    eq(alt.zoneFocus, nil, "another character's focus is not taken")
    NS.MigrateZoneFocus({ zoneFocus = { zone = "Duskwood", owner = "Main-Realm" } }, main, "Main-Realm")
    eq(main.zoneFocus and main.zoneFocus.zone, "Duskwood", "the owner takes its focus")
    -- the character store never reads another character's focus or a shared one
    db.chars["Other-Realm"] = { zoneFocus = { zone = "Westfall", removed = {}, added = {} }, zoneAutoFollow = true }
    eq(c.zoneFocus, nil, "no focus from another character")
    -- toggling writes the character store, not the account-wide one
    NS.C.ToggleZoneFocus()
    check(rawget(c, "zoneFocus") ~= nil, "focus on: saved per character")
    eq(rawget(db, "zoneFocus"), nil, "focus on: not saved account-wide")
    eq(db.chars["Other-Realm"].zoneFocus.zone, "Westfall", "other character's focus untouched")
    NS.C.ToggleZoneFocus()
    eq(rawget(c, "zoneFocus"), nil, "focus off")
    db.chars["Other-Realm"] = nil
    c.noZonePrompt, c.zoneAutoFollow = savedPrompt, savedFollow
end)

test("ping modes", function()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    QuestFocusDB.pingMode, QuestFocusDB.noPing = nil, nil
    eq(NS.PingMode(), "ask", "default mode")
    eq(NS.UsePing(), true, "ask, solo: pings")
    QuestFocusDB.noPing = true
    eq(NS.PingMode(), "off", "old noPing switch means off")
    QuestFocusDB.noPing = nil
    NS.SetPingMode("on")
    eq(QuestFocusDB.pingMode, "on", "SetPingMode saves")
    W.inGroup = true
    eq(NS.UsePing(), true, "on, in a group")
    NS.SetPingMode("off")
    W.inGroup = false
    eq(NS.UsePing(), false, "off, solo")
    NS.SetPingMode("ask")
    W.Fire("GROUP_ROSTER_UPDATE")
    -- join a group: asks, no ping until answered
    W.inGroup, W.groupSize = true, 3
    W.Fire("GROUP_ROSTER_UPDATE")
    eq(NS.pingSession, nil, "not answered yet")
    eq(NS.UsePing(), false, "ask, in a group, no answer: no ping")
    check(not contains(NS.C.BuildMacroBody(NS.state.objectives, nil), "/ping"), "macro has no ping line")
    NS.pingSession = true
    eq(NS.UsePing(), true, "answered yes")
    -- leave: the answer is forgotten
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    eq(NS.pingSession, nil, "leaving the group clears the answer")
    eq(QuestFocusDB.pingAnswer, nil, "saved answer cleared")
    eq(NS.UsePing(), true, "solo again: pings")
    -- /reload in a group: the saved answer comes back
    QuestFocusDB.pingAnswer = false
    W.inGroup = true
    W.Fire("PLAYER_ENTERING_WORLD", false, true)
    eq(NS.pingSession, false, "saved answer restored after a reload")
    eq(NS.UsePing(), false, "...and used")
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    QuestFocusDB.pingMode = nil
end)

-- Layer swap groups: the question waits PING_ASK_DELAY seconds and is dropped if the player left
-- the group by then; the next real group still asks.
test("ping ask: skipped for a quick layer-swap group, asked in a real one", function()
    local f = NS.PingAskFrame
    local delay = NS.PING_ASK_DELAY
    if not check(f and delay, "ping ask frame and delay exported") then return end
    QuestFocusDB.pingMode, QuestFocusDB.noPing, QuestFocusDB.pingAnswer = "ask", nil, nil
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    f:Hide()
    -- layer swap: join, leave after a few seconds
    W.inGroup, W.groupSize = true, 2
    W.Fire("GROUP_ROSTER_UPDATE")
    check(not f:IsShown(), "no question right after joining")
    W.Advance(4)
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    W.Advance(delay + 5)
    check(not f:IsShown(), "layer swap: no question after leaving")
    eq(NS.pingSession, nil, "layer swap: no answer stored")
    -- real group: still in it after the delay -> asks
    W.inGroup, W.groupSize = true, 3
    W.Fire("GROUP_ROSTER_UPDATE")
    W.Advance(delay - 2)
    check(not f:IsShown(), "real group: not yet")
    W.Advance(3)
    check(f:IsShown(), "real group: asks after the delay")
    f:Hide()
    -- leave and rejoin quickly: only the new join's timer counts
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    W.inGroup = true
    W.Fire("GROUP_ROSTER_UPDATE")
    W.Advance(delay - 5)
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    W.inGroup = true
    W.Fire("GROUP_ROSTER_UPDATE")
    W.Advance(6)
    check(not f:IsShown(), "rejoin: old timer does not ask")
    W.Advance(delay)
    check(f:IsShown(), "rejoin: asks on the new join's timer")
    f:Hide()
    -- in combat when the delay ends: asks after combat
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    W.inGroup = true
    W.Fire("GROUP_ROSTER_UPDATE")
    W.inCombat = true
    W.Advance(delay + 1)
    check(not f:IsShown(), "combat: waits")
    W.inCombat = false
    W.Fire("PLAYER_REGEN_ENABLED")
    check(f:IsShown(), "combat over: asks")
    f:Hide()
    W.inGroup = false
    W.Fire("GROUP_ROSTER_UPDATE")
    QuestFocusDB.pingMode = nil
end)

-- Entering a dungeon: no prompt at all (the dungeon mode offer is gone) and zone focus neither
-- asks nor switches inside an instance; a zone question still open from outside is closed.
test("dungeon entry: no prompt, no zone focus switch inside an instance", function()
    local shown, hidden = {}, {}
    local oldShow, oldHide = StaticPopup_Show, StaticPopup_Hide
    StaticPopup_Show = function(which) shown[#shown + 1] = which end
    StaticPopup_Hide = function(which) hidden[which] = true; if oldHide then return oldHide(which) end end
    local oldZf = rawget(NS.CharDB(), "zoneFocus")
    -- zone focus on another zone: no "switch zone focus?" question, the focus stays
    NS.CharDB().zoneFocus = { zone = "Stranglethorn Vale", removed = { [102] = true }, added = {} }
    W.instance = { name = "The Deadmines", type = "party", instanceID = 36 }
    W.Fire("PLAYER_ENTERING_WORLD", false, false)
    W.Fire("ZONE_CHANGED_NEW_AREA")
    W.Advance(3)
    eq(NS.CharDB().zoneFocus and NS.CharDB().zoneFocus.zone, "Stranglethorn Vale", "zone focus not switched to the dungeon")
    eq(table.concat(shown, ", "), "", "no prompt on entering a dungeon (zone focus on)")
    check(hidden.QUESTFOCUS_ZONESWITCH and hidden.QUESTFOCUS_ZONEFOCUS, "an open zone question is closed inside")
    -- zone focus off: no "focus this zone?" question either, also after combat
    NS.CharDB().zoneFocus = nil
    W.Fire("ZONE_CHANGED_NEW_AREA")
    W.Advance(3)
    W.Fire("PLAYER_REGEN_ENABLED")
    W.Advance(1)
    eq(table.concat(shown, ", "), "", "no prompt on entering a dungeon (zone focus off)")
    eq(NS.CharDB().zoneFocus, nil, "zone focus stays off")
    eq(NS.PrepActive, nil, "no dungeon prep / dungeon mode any more")
    W.instance = nil
    W.Fire("PLAYER_ENTERING_WORLD", false, false)
    W.Advance(3)
    StaticPopup_Show, StaticPopup_Hide = oldShow, oldHide
    NS.CharDB().zoneFocus = oldZf
    NS.trackSuppressUntil = nil
end)

-- Saved keys of the removed dungeon mode / dungeon prep are dropped at login
test("login: removed dungeon prep keys cleaned up", function()
    QuestFocusDB.noDungeonModeAsk, QuestFocusDB.noShareAsk = true, true
    rawset(NS.CharDB(), "prepDungeon", "The Deadmines")
    rawset(NS.CharDB(), "prepPrev", { qid = 101 })
    NS.DropRemovedKeys(QuestFocusDB)
    eq(QuestFocusDB.noDungeonModeAsk, nil, "noDungeonModeAsk removed")
    eq(QuestFocusDB.noShareAsk, nil, "noShareAsk removed")
    eq(rawget(NS.CharDB(), "prepDungeon"), nil, "prepDungeon removed")
    eq(rawget(NS.CharDB(), "prepPrev"), nil, "prepPrev removed")
end)

-- Multi-wing dungeons (Scarlet Monastery, Dire Maul, Stratholme, Blackrock Spire) are listed per
-- wing: own level range and quests; a quest of several wings is under each ("also: ...").
test("dungeon wings: split lists, quest -> wing mapping", function()
    local DB = Q.modules.QuestieDB
    local AQ = Q.modules.AvailableQuests
    -- level 58: Dire Maul 3, Stratholme 2, Blackrock Spire Lower / Upper, no merged entries
    local names = {}
    for _, e in ipairs(NS.DungeonsForLevel(58)) do names[e.name] = true end
    for _, w in ipairs({ "Dire Maul: East", "Dire Maul: West", "Dire Maul: North", "Stratholme: Living",
        "Stratholme: Undead", "Lower Blackrock Spire", "Upper Blackrock Spire" }) do
        check(names[w], "level 58 list: " .. w)
    end
    for _, p in ipairs({ "Dire Maul", "Stratholme", "Blackrock Spire" }) do
        check(not names[p], "no merged entry: " .. p)
    end
    local byName = {}
    for _, e in ipairs(NS.DungeonsForLevel(37)) do byName[e.name] = e end
    local lib = byName["Scarlet Monastery: Library"]
    check(lib and lib.lo == 33 and lib.hi == 41, "Library has its own level range in the level-37 list")
    check(byName["Scarlet Monastery: Graveyard"] and byName["Scarlet Monastery: Cathedral"], "level 37: several SM wings listed")
    check(not byName["Scarlet Monastery"], "level 37: no merged Scarlet Monastery row")

    -- quests: table (Journal wing lists), boss objective, wing-area spawn, unknown
    Q.NPC(3977, "High Inquisitor Whitemane", 10010, { { -1, -1 } })
    Q.NPC(6487, "Arcanist Doan", 10008, { { -1, -1 } })
    Q.NPC(9901, "Scarlet Defender", 10009, { { -1, -1 } })
    Q.NPC(9902, "SM Giver", 85, { { 60, 30 } })
    local function SMQuest(id, name, objs)
        local q = Q.Quest({ id = id, name = name, zone = 796, starter = 9902, finisher = 9902, level = 38, objectives = objs })
        for _, o in ipairs(objs or {}) do q.ObjectiveData[#q.ObjectiveData + 1] = { Type = o.Type, Id = o.Id } end
        return q
    end
    SMQuest(1049, "Compendium of the Fallen")
    SMQuest(1053, "In the Name of the Light")
    SMQuest(9801, "Whitemane Test", { Q.KillObjective(3977, 1) })
    SMQuest(9802, "Defender Test", { Q.KillObjective(9901, 5) })
    SMQuest(9803, "Two Wings", { Q.KillObjective(6487, 1), Q.KillObjective(3977, 1) })
    SMQuest(9804, "Unknown Wing")
    NS.ResetQuestWings()
    local function wings(id) local _, _, ws = NS.QuestDungeon(Q.quests[id], id); return table.concat(ws or {}, ",") end
    eq(NS.QuestDungeon(Q.quests[1049], 1049), "Scarlet Monastery: Library", "Compendium of the Fallen -> Library")
    eq(wings(1053), "Scarlet Monastery: Library,Scarlet Monastery: Armory,Scarlet Monastery: Cathedral",
        "In the Name of the Light: Library, Armory, Cathedral (Journal list)")
    eq(NS.QuestDungeon(Q.quests[9801], 9801), "Scarlet Monastery: Cathedral", "boss objective -> its wing")
    eq(NS.QuestDungeon(Q.quests[9802], 9802), "Scarlet Monastery: Armory", "mob in a wing area -> that wing")
    eq(wings(9803), "Scarlet Monastery: Library,Scarlet Monastery: Cathedral", "objectives in two wings -> both")
    eq(#(select(3, NS.QuestDungeon(Q.quests[9804], 9804)) or {}), 4, "unknown -> every wing (nothing missed)")
    eq(NS.QuestDungeonParent(Q.quests[9801], 9801), "Scarlet Monastery", "parent name")

    local oldPtrs, oldAvail = DB.QuestPointers, AQ.__availableQuests
    DB.QuestPointers = { [1049] = true, [1053] = true, [9801] = true, [9802] = true, [9803] = true, [9804] = true }
    AQ.__availableQuests = { [1049] = true, [1053] = true }
    NS.ResetDungeonQuestIds()
    local e
    for _, x in ipairs(NS.DungeonsForLevel(37)) do if x.name == "Scarlet Monastery: Library" then e = x end end
    local inLib = {}
    for _, d in ipairs(e and e.quests or {}) do inLib[d.qid] = d end
    check(inLib[1049] and inLib[9803] and inLib[1053], "Library list: its quests (and the multi-wing ones)")
    check(not inLib[9801] and not inLib[9802], "Library list: no Cathedral / Armory only quests")
    eq(inLib[1053] and NS.WingShortList(inLib[1053].also), "Armory, Cathedral", "multi-wing quest: also note")

    DB.QuestPointers, AQ.__availableQuests = oldPtrs, oldAvail
    NS.ResetDungeonQuestIds()
    NS.ResetQuestWings()
end)

-- Arriving in town, the city list shows dungeon quests nearby: a tinted row with the dungeon tag
-- (multi-wing dungeons by wing), its "Start dungeon" button, and the "Dungeon quests" button that
-- opens the dungeon list. Must keep working after dungeon prep / dungeon mode were removed.
test("city list: dungeon quest rows on arriving in town (wings)", function()
    local city = _G.QuestFocusCityList
    local AQ = Q.modules.AvailableQuests
    local oldAvail = AQ.__availableQuests
    Q.NPC(9910, "Town SM Giver", 12, { { 30, 80 } })
    Q.Quest({ id = 1049, name = "Compendium of the Fallen", zone = 796, starter = 9910, finisher = 9910, level = 20 })
    Q.Quest({ id = 9811, name = "Town Errand", zone = 12, starter = 9910, finisher = 9910, level = 20 })
    NS.ResetQuestWings()
    AQ.__availableQuests = { [1049] = true, [9811] = true }
    local function arrive(resting)
        W.MovePlayer(1429, 0.30, 0.80)
        W.player.resting, W.player.auras, W.player.onTaxi = resting, {}, false
        W.Fire("PLAYER_UPDATE_RESTING")
        W.Advance(9)
    end
    arrive(false)
    if city:IsShown() then NS.ToggleCityList() end
    arrive(true)
    eq(city:IsShown(), true, "arriving in town opens the city list")
    local dRow, plain
    for _, r in ipairs(city.rows or {}) do
        if r:IsShown() and r.data and r.data.qid == 1049 then dRow = r end
        if r:IsShown() and r.data and r.data.qid == 9811 then plain = r end
    end
    check(dRow, "the dungeon quest has a row")
    check(dRow and dRow.dBtn:IsShown(), "...with the Start dungeon button")
    eq(dRow and dRow.dBtn.dungeon, "Scarlet Monastery: Library", "...for its wing")
    check(dRow and contains(dRow.text:GetText(), "Scarlet Monastery: Library"), "...and the wing in its dungeon tag")
    check(plain and not plain.dBtn:IsShown(), "a normal quest has no dungeon button")
    check(city.dungeonBtn:IsShown(), "the Dungeon quests button is shown")
    city.dungeonBtn:GetScript("OnClick")(city.dungeonBtn)
    check(_G.QuestFocusDungeonList:IsShown(), "...and opens the dungeon list")
    NS.ToggleDungeonList()
    dRow.dBtn:GetScript("OnEnter")(dRow.dBtn)
    if city:IsShown() then NS.ToggleCityList() end
    AQ.__availableQuests = oldAvail
    arrive(false)
    W.MovePlayer(1429, 0.50, 0.55)
    NS.ResetQuestWings()
end)

-- 0.7.4: the "Dungeons for your level" popup lists Forever's own dungeons (The Drowned City at
-- 35-42 was missing for a level 36 character) and the classic ones whose quests Questie files
-- under another area ID (Razorfen Kraul quests are 1717, Uldaman 1517: they showed 0 quests)
test("dungeon list: Forever dungeons and Questie's alternative area IDs", function()
    local DB = Q.modules.QuestieDB
    local oldLevel, oldFaction, oldPtrs = W.player.level, W.player.faction, DB.QuestPointers
    W.player.level, W.player.faction = 36, "Horde"
    Q.NPC(961, "Kraul Giver", 17, { { 40, 80 } })
    Q.Quest({ id = 2101, name = "Blueleaf Tubers", zone = 1717, starter = 961, finisher = 961 })
    Q.Quest({ id = 2102, name = "Badlands Relic", zone = 1517, starter = 961, finisher = 961 })
    -- a Forever quest that Questie does know, filed under its outdoor zone (Stranglethorn)
    Q.Quest({ id = 95776, name = "The Only Good Brinescale...", zone = 33, starter = 961, finisher = 961 })
    DB.QuestPointers = { [2101] = true, [2102] = true, [95776] = true }
    -- the dungeon -> quest ID map is built once (an earlier test may have built it): offer them
    local AQ = Q.modules.AvailableQuests
    local oldAvail = AQ.__availableQuests
    AQ.__availableQuests = { [2101] = true, [2102] = true }
    local byName = {}
    for _, e in ipairs(NS.DungeonsForLevel(36)) do byName[e.name] = e end
    local dc = byName["The Drowned City"]
    check(dc ~= nil, "The Drowned City (35-42) is listed at level 36")
    eq(dc and dc.lo, 35, "...from level 35")
    local q = {}
    for _, d in ipairs(dc and dc.quests or {}) do q[d.qid] = d end
    check(q[95775] and q[95775].name == "The Drowned City", "...a quest Questie does not know comes from the built-in table")
    check(q[95776] ~= nil, "...a quest Questie files under Stranglethorn still belongs to the dungeon")
    check(not q[95787], "...no Alliance quests for a Horde character")
    check(q[95789] ~= nil, "...quests for both factions are listed")
    local function has(name, qid)
        for _, d in ipairs(byName[name] and byName[name].quests or {}) do if d.qid == qid then return true end end
    end
    check(has("Razorfen Kraul", 2101), "Razorfen Kraul: its quests (area 1717) are counted")
    check(byName["Krol'dok Stronghold"] ~= nil, "Krol'dok Stronghold (40-47) is in range too")
    check(not byName["Blackmaw Hold"], "Blackmaw Hold (55-60) is not")
    eq(NS.QuestDungeon(NS.GetQuestieQuest(95776), 95776), "The Drowned City", "dungeon tag for the Forever quest")
    eq(NS.QuestDungeon(NS.GetQuestieQuest(2102), 2102), "Uldaman", "Uldaman quest (area 1517) tagged")
    NS.ToggleDungeonList()
    check(_G.QuestFocusDungeonList:IsShown(), "popup opens")
    NS.ToggleDungeonList()
    W.player.level, W.player.faction, DB.QuestPointers = oldLevel, oldFaction, oldPtrs
    AQ.__availableQuests = oldAvail
end)

-- 0.7.3: dragging the resize grip lays the rows out again right away; the panel does not go
-- below its content (rows used to stay where they were while only the frame shrank)
test("panel resize: rows follow while dragging", function()
    local panel = NS.panel
    if NS.state.questId then NS.C.ClearQuest() end
    QuestFocusDB.panelH = 500
    NS.Panel_Update()
    W.Advance(1)
    local grip = panel.grip
    check(grip:IsShown(), "grip shown in the suggestion view")
    W.cursorX, W.cursorY = 0, 0
    grip:GetScript("OnMouseDown")(grip, "LeftButton")
    W.cursorY = 480                                -- drag far up: smaller than the content
    W.Advance(0.5, 0.25)
    check(panel:GetHeight() > 120, ("mid-drag the panel keeps its content height (got %s)"):format(tostring(panel:GetHeight())))
    grip:GetScript("OnMouseUp")(grip)
    check(QuestFocusDB.panelH >= panel:GetHeight() - 1, "saved height is not below the real one")
    W.cursorX, W.cursorY = nil, nil
    QuestFocusDB.panelH = nil
    NS.Panel_Update()
end)

test("travel route (Dijkstra) sanity", function()
    local TR = NS.TransportRoute
    local t, steps = TR({ wc = 0, wx = 0, wy = 0 }, { wc = 0, wx = 300, wy = 400 }, 7, false)
    check(t and math.abs(t - 500 / 7) < 0.01, "short walk: distance / speed, got " .. tostring(t))
    eq(steps and #steps, 0, "short walk: no transport steps")
    -- Stormwind Harbor -> Auberdine (Alliance boat)
    t, steps = TR({ wc = 0, wx = -8650, wy = 1344 }, { wc = 1, wx = 6548, wy = 950 }, 7, false)
    check(t ~= nil, "Stormwind -> Darkshore has a route")
    local boat
    for _, s in ipairs(steps or {}) do if s.kind == "boat" and s.from == "Stormwind Harbor" then boat = s end end
    check(boat and boat.to == "Auberdine", "...by the Stormwind - Auberdine boat")
    check(t and t < 90 + 1572 / 25 + 60, "...in about the boat's time, got " .. tostring(t))
    -- Alliance never takes a Horde zeppelin
    t, steps = TR({ wc = 1, wx = 1320, wy = -4650 }, { wc = 0, wx = 2060, wy = 290 }, 7, false)
    for _, s in ipairs(steps or {}) do check(s.kind ~= "zeppelin", "Alliance route uses a zeppelin") end
    W.player.faction = "Horde"
    t, steps = TR({ wc = 1, wx = 1320, wy = -4650 }, { wc = 0, wx = 2060, wy = 290 }, 7, false)
    local zep
    for _, s in ipairs(steps or {}) do if s.kind == "zeppelin" then zep = s end end
    check(zep ~= nil, "Horde: Orgrimmar -> Undercity by zeppelin")
    W.player.faction = "Alliance"
    -- no way to an unknown continent
    t = TR({ wc = 0, wx = 0, wy = 0 }, { wc = 999, wx = 0, wy = 0 }, 7, false)
    eq(t, nil, "unreachable continent")
    -- a route is never slower than walking straight (same continent)
    local pairsList = { { -8650, 1344, -3900, -580 }, { -14270, 580, -1100, -550 }, { 0, 0, 5000, 5000 } }
    for _, p in ipairs(pairsList) do
        local d = math.sqrt((p[1] - p[3]) ^ 2 + (p[2] - p[4]) ^ 2) / 7
        local rt = TR({ wc = 0, wx = p[1], wy = p[2] }, { wc = 0, wx = p[3], wy = p[4] }, 7, false)
        check(rt and rt <= d + 0.01, ("route %s <= walk %s"):format(tostring(rt), tostring(d)))
    end
    -- custom transport from QuestFocusDB.customTransports
    QuestFocusDB.customTransports = { { kind = "boat", a = { 0, 50, 50, "Test Dock A" }, b = { 1, 60, 60, "Test Dock B" }, time = 30 } }
    t, steps = TR({ wc = 0, wx = 50, wy = 50 }, { wc = 1, wx = 60, wy = 60 }, 7, false)
    check(t and math.abs(t - 30) < 0.01, "custom transport used, got " .. tostring(t))
    QuestFocusDB.customTransports = nil
    -- the built-in table itself
    local n, bad = NS.TransportCheck()
    check(n > 10, "transport table has routes")
    for _, b in ipairs(bad) do check(false, b) end
end)

test("escort: star icon only on the confirmed escort NPC", function()
    local E = NS.Escort
    check(E and E.Info and E.IsEscortUnit and E.Observe, "Escort exports Info / IsEscortUnit / Observe")
    if not (E and E.IsEscortUnit) then return end
    Q.NPC(1010, "Captive Scout", 12, { { 55, 55 } }, { friendlyToFaction = "AH" })
    Q.NPC(1011, "Shadowmaw Panther", 12, { { 56, 56 } })
    local esc = Q.Quest({ id = 110, name = "Free the Scout", starter = 1010, finisher = 900 })
    esc.ObjectiveData = { { Type = "event", Text = "Escort Captive Scout to safety", Coordinates = { [12] = { { 57, 57 } } } } }
    Q.Quest({ id = 192, name = "Panther Mastery", objectives = { Q.KillObjective(1011, 10) }, finisher = 900, starter = 900 })
    eq(E.Info(192), nil, "a kill quest (Panther Mastery) is not an escort")
    eq(E.Info(100), nil, "Kobold Camp Cleanup is not an escort")
    local info = E.Info(110)
    check(info and info.name == "Captive Scout" and info.npcId == 1010, "escort NPC from the quest data")
    if not info then return end
    local marks = 0
    local realSet = SetRaidTarget
    rawset(_G, "SetRaidTarget", function() marks = marks + 1 end)
    local function try(u)
        W.units.target = u
        local r = E.IsEscortUnit("target", info)
        E.Observe("target", info)
        return r
    end
    eq(try({ name = "Young Panther", hostile = true, id = 2000, guid = "Creature-0-0-0-0-2000-1" }), false, "attacking non-quest mob")
    eq(try({ name = "Captive Scout", hostile = true, id = 1010, guid = "Creature-0-0-0-0-1010-2" }), false, "hostile unit is never the escort")
    eq(try({ name = "Captive Scout", hostile = false, id = 3000, guid = "Creature-0-0-0-0-3000-3" }), false, "same name, other NPC ID")
    eq(try({ name = "Captive Scou", hostile = false, guid = "Player-1-2" }), false, "partial name")
    eq(marks, 0, "no raid icon on any of them")
    eq(try({ name = "Captive Scout", hostile = false, id = 1010, guid = "Creature-0-0-0-0-1010-4" }), true, "the escort NPC")
    eq(marks, 1, "star icon on the escort")
    rawset(_G, "SetRaidTarget", realSet)
    W.units.target = nil
end)

test("macro ping: only out of combat (in combat it would ping any attacker)", function()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    W.units.target = nil
    local body = NS.C.BuildMacroBody(NS.state.objectives, nil)
    check(hasLine(body, "/ping [nocombat,@target,harm,nodead] attack"), "attack ping has [nocombat]: " .. body)
    check(hasLine(body, "/ping [@target,noharm,exists,nodead]"), "plain ping for a non-attackable target: " .. body)
end)

test("macro ping: neutral turn-in NPC, neutral attackable mob, already targeted (0.10.1 rules)", function()
    W.Advance(1)
    W.cvars.nameplateShowEnemies = "0"
    local build = function() return NS.C.BuildMacroBody(NS.state.objectives, nil) end
    -- turn-in to a neutral goblin (Drizzlik: neither harm nor help) - the old harm/help line pinged nothing
    NS.SelectQuest(103, "Report to Goldshire", true, true)
    W.units.target = { name = "Marshal McBride", hostile = false }
    local body = build()
    check(hasLine(body, "/ping [@target,noharm,exists,nodead]"), "turn-in: plain ping, no harm/help condition: " .. body)
    check(not contains(body, "attack"), "turn-in: no attack ping")
    check(not contains(body, "help"), "no [help] condition anywhere")
    check(contains(NS.state.pingWhy or "", "turn-in"), "debug reason: " .. tostring(NS.state.pingWhy))
    -- turn-in in nameplate mode: the NPC can't be tapped, ping stays
    W.cvars.nameplateShowEnemies = "1"
    check(contains(build(), "/ping [@target,noharm,exists,nodead]"), "turn-in, nameplate mode: ping stays")
    W.cvars.nameplateShowEnemies = "0"
    -- hunting: a neutral (yellow) attackable mob is [harm] -> attack ping, also when already targeted
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    W.units.target = { name = "Kobold Vermin", hostile = true }
    body = build()
    check(hasLine(body, "/ping [nocombat,@target,harm,nodead] attack"), "attackable target pinged: " .. body)
    check(hasLine(body, "/ping [@target,noharm,exists,nodead]"), "plus the NPC ping line")
    check(#body <= 255, "fits")
    -- nameplate mode, no quest mob plate: only the NPC ping line (a by-name enemy could be tapped)
    W.cvars.nameplateShowEnemies = "1"
    NS.state.pick = nil
    W.units.target = nil
    body = build()
    check(not contains(body, "attack"), "no attack ping without a picked plate: " .. body)
    check(hasLine(body, "/ping [@target,noharm,exists,nodead]"), "NPC ping stays")
    local dbg = table.concat(NS.C.DebugLines(), "\n")
    check(contains(dbg, "Ping in the macro: NPC ping only"), "debug says why: " .. dbg)
    W.cvars.nameplateShowEnemies = "0"
    W.units.target = nil
end)

test("macro ping: a living untapped quest target is pinged even when its nameplate is not visible", function()
    W.Advance(1)
    W.cvars.nameplateShowEnemies = "1"
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    local build = function() return NS.C.BuildMacroBody(NS.state.objectives, nil) end
    -- the mob is behind us: no plate -> no pick, but it is already our target
    NS.state.pick = nil
    W.units.target = { name = "Kobold Vermin", hostile = true }
    local body = build()
    check(hasLine(body, "/ping [nocombat,@target,harm,nodead] attack"), "off-screen target pinged: " .. body)
    check(contains(body, "/cleartarget [noharm][dead]"), "the target is kept: " .. body)
    check(contains(NS.state.pingWhy or "", "nameplate is not visible"), "debug reason: " .. tostring(NS.state.pingWhy))
    -- nearby plates are all tapped ("busy"), our target is still good: ping it
    NS.state.pick = "busy"
    body = build()
    check(hasLine(body, "/ping [nocombat,@target,harm,nodead] attack"), "busy, good target: pinged: " .. body)
    -- the target is tapped by someone else: no attack ping, it gets dropped
    NS.state.pick = nil
    W.units.target.tapped = true
    body = build()
    check(not contains(body, "attack"), "tapped target: no attack ping: " .. body)
    -- not a quest mob: no attack ping without a plate
    W.units.target = { name = "Defias Thug", hostile = true }
    body = build()
    check(not contains(body, "attack"), "other mob: no attack ping: " .. body)
    W.cvars.nameplateShowEnemies = "0"
    W.units.target = nil
end)

test("secret unit names / GUIDs (battleground enemy players) never index a table", function()
    W.Advance(1)
    W.cvars.nameplateShowEnemies = "1"
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    -- the client's secret value: issecretvalue says so, and indexing targetNames with it throws
    local SECRET = setmetatable({}, { __tostring = function() return "<secret>" end })
    rawset(_G, "issecretvalue", function(v) return v == SECRET end)
    local tn = NS.C.targetNames
    local oldMt = getmetatable(tn)
    setmetatable(tn, { __index = function(_, k)
        if k == SECRET then error("attempted to index a table that cannot be indexed with secret keys") end
    end })
    W.units.nameplate1 = { name = SECRET, guid = SECRET, hostile = true }
    W.units.target = { name = SECRET, guid = SECRET, hostile = true }
    local ok, err = pcall(NS.C.PickNameplate)
    check(ok, "PickNameplate with a secret plate name: " .. tostring(err))
    ok, err = pcall(W.Fire, "PLAYER_TARGET_CHANGED")
    check(ok, "PLAYER_TARGET_CHANGED with a secret target name: " .. tostring(err))
    ok, err = pcall(NS.C.BuildMacroBody, NS.state.objectives, nil)
    check(ok, "macro build with a secret target: " .. tostring(err))
    ok, err = pcall(NS.C.DebugLines)
    check(ok, "debug lines with secret names: " .. tostring(err))
    check(NS.SafeUnitName("target") == nil and NS.SafeUnitGUID("target") == nil, "safe getters return nil")
    W.Advance(1)
    setmetatable(tn, oldMt)
    rawset(_G, "issecretvalue", nil)
    W.units.nameplate1, W.units.target = nil, nil
    W.cvars.nameplateShowEnemies = "0"
end)

test("macro ping: rebuilt after the target dies (next mob gets pinged)", function()
    W.Advance(1)
    W.cvars.nameplateShowEnemies = "0"
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    local body = function() return W.macros.AKit and W.macros.AKit.body or "" end
    -- fighting a quest mob: pinged too (no "already on target" suppression since 0.10.1)
    W.units.target = { name = "Kobold Vermin", hostile = true }
    NS.C.UpdateMacro()
    check(contains(body(), "/ping"), "living quest target: ping: " .. body())
    -- combat, the mob dies, combat ends: no PLAYER_TARGET_CHANGED, the macro must still rebuild
    W.inCombat = true
    W.Fire("PLAYER_REGEN_DISABLED")
    W.units.target.dead = true
    W.Fire("UNIT_HEALTH", "target")
    W.inCombat = false
    W.Fire("PLAYER_REGEN_ENABLED")
    check(contains(body(), "/ping"), "after the kill the next mob is pinged: " .. body())
    -- out of combat (e.g. someone else killed it): the death alone rebuilds
    W.Advance(1)
    W.units.target = { name = "Kobold Vermin", hostile = true }
    NS.C.UpdateMacro()
    check(contains(body(), "/ping"), "living target again: ping")
    W.units.target.dead = true
    W.Fire("UNIT_HEALTH", "target")
    W.Advance(1)
    check(contains(body(), "/ping"), "dead target out of combat: ping back: " .. body())
    -- /ak debug: ping mode + target lines
    local dbg = table.concat(NS.C.DebugLines(), "\n")
    check(contains(dbg, "Ping: "), "debug has the ping mode: " .. dbg)
    check(contains(dbg, "Target: Kobold Vermin  dead=true"), "debug has the target")
    W.units.target = nil
    check(contains(table.concat(NS.C.DebugLines(), "\n"), "Target: none"), "debug: no target")
end)

test("macro ping: never a tapped or unpicked mob (nameplate mode)", function()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    local build = function() return NS.C.BuildMacroBody(NS.state.objectives, nil) end
    W.cvars.nameplateShowEnemies = "1"
    -- all nearby quest mobs tapped: no target line, the old (tapped) target must not be pinged
    W.units.target = { name = "Kobold Vermin", hostile = true, tapped = true }
    NS.state.pick = "busy"
    local body = build()
    eq(firstLine(body), "/run QuestFocusNS.Busy()", "busy message: " .. body)
    check(not contains(body, "/ping"), "busy: no ping line: " .. body)
    W.units.target = nil
    check(not contains(build(), "/ping"), "busy, no target: no ping line")
    -- no visible quest nameplate: by-name fallback could hit a tapped mob -> no ping
    NS.state.pick = nil
    body = build()
    check(hasLine(body, "/targetexact [noexists] Kobold Vermin"), "falls back to names: " .. body)
    check(not contains(body, "attack"), "unpicked by-name target: no attack ping: " .. body)
    -- a real pick (living, untapped): ping it
    NS.state.pick = "nameplate3"
    W.units.nameplate3 = { name = "Kobold Vermin", hostile = true }
    check(contains(build(), "/ping"), "picked mob is pinged")
    -- nameplates off: nothing to decide from, ping stays
    NS.state.pick = nil
    W.units.nameplate3 = nil
    W.cvars.nameplateShowEnemies = "0"
    check(contains(build(), "/ping"), "nameplates off: ping stays")
end)

test("macro: picked nameplate mob's name comes first in the fallback (Goretusk Liver Pie)", function()
    -- /ak debug from the user: Picked: Goretusk (nameplate1); the fallback had only Great Goretusk + Bellygrub
    local src = function(id, name) return { id = id, name = name, isNpc = true } end
    local objs = { { desc = "Goretusk Liver", completed = false, sources = {
        src(157, "Great Goretusk"), src(345, "Bellygrub"), src(454, "Young Goretusk"), src(547, "Goretusk"),
    } } }
    local saveExtra = NS.state.extra
    NS.state.extra = nil
    W.cvars.nameplateShowEnemies = "1"
    W.units.target = nil
    NS.state.pick = "nameplate1"
    W.units.nameplate1 = { name = "Goretusk", hostile = true }
    local body, n = NS.C.BuildMacroBody(objs, nil)
    eq(n, 4, "all four wanted mobs count")
    check(#body <= 255, ("fits: %d chars"):format(#body))
    eq(firstLine(body), "/target [noharm][dead] nameplate1", "nameplate line first")
    local lines = {}
    for l in (body .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
    eq(lines[2], "/cleartarget [dead]", "corpse from the token line cleared")
    eq(lines[3], "/targetexact [noexists] Goretusk", "picked mob's name is the first fallback: " .. body)
    check(contains(body, "/ping"), "ping kept")
    -- without a pick the quest order stays
    NS.state.pick = nil
    W.units.nameplate1 = nil
    W.cvars.nameplateShowEnemies = "0"
    body = NS.C.BuildMacroBody(objs, nil)
    check(contains(body, "/targetexact [noexists] Great Goretusk\n"), "no pick: quest order: " .. body)
    NS.state.extra = saveExtra
end)

test("macro: nameplate pick (mob within ~20 yd) keeps a by-name fallback", function()
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    W.cvars.nameplateShowEnemies = "1"
    W.units.target = nil
    NS.state.pick = "nameplate3"
    W.units.nameplate3 = { name = "Kobold Vermin", hostile = true }
    local body = NS.C.BuildMacroBody(NS.state.objectives, nil)
    eq(firstLine(body), "/target [noharm][dead] nameplate3", "targets the picked nameplate first")
    -- stale token (plate gone or renumbered since the macro was written): names still work
    check(hasLine(body, "/targetexact [noexists] Kobold Vermin"), "by-name fallback after the token: " .. body)
    local l1 = ("\n" .. body .. "\n"):find("\n/cleartarget [dead]\n", 1, true)
    local l2 = ("\n" .. body .. "\n"):find("\n/targetexact [noexists] Kobold Vermin\n", 1, true)
    check(l1 and l2 and l1 < l2, "a corpse left by the token line is cleared before the names")
    check(#body <= NS.C.MACRO_MAX, "fits in the macro limit")
    -- busy: warning, then the by-name lines anyway (farther mobs, beyond nameplate range)
    NS.state.pick = "busy"
    body = NS.C.BuildMacroBody(NS.state.objectives, nil)
    eq(firstLine(body), "/run QuestFocusNS.Busy()", "busy: warning first")
    check(hasLine(body, "/cleartarget [noharm][dead]"), "busy: a living target is kept, a corpse dropped: " .. body)
    check(hasLine(body, "/targetexact [noexists] Kobold Vermin"), "busy: by-name targeting stays: " .. body)
    check(#body <= NS.C.MACRO_MAX, "busy: fits")
    -- the warning call shows the message
    local shown
    local realErr = UIErrorsFrame
    rawset(_G, "UIErrorsFrame", { AddMessage = function(_, m) shown = m end })
    NS.Busy()
    rawset(_G, "UIErrorsFrame", realErr)
    check(shown and contains(shown, "taken"), "NS.Busy shows the warning: " .. tostring(shown))
    -- many wanted mobs: every name that fits in 255 is listed after the pick
    local objs = { { completed = false, sources = {} } }
    for i = 1, 11 do objs[1].sources[i] = { isNpc = true, name = "Bloodscalp Mob " .. i } end
    local saveExtra = NS.state.extra
    NS.state.extra = {}
    for _, p in ipairs({ "nameplate3", "busy" }) do
        NS.state.pick = p
        W.units.nameplate3 = { name = "Bloodscalp Mob 5", hostile = true }
        body = NS.C.BuildMacroBody(objs, nil)
        local count = select(2, body:gsub("/targetexact", ""))
        check(#body <= NS.C.MACRO_MAX, p .. ": fits (" .. #body .. ")")
        check(count >= 1, p .. ": by-name lines: " .. body)
        -- no room for one more name
        check(#body + #"\n/targetexact [noexists] Bloodscalp Mob 10\n/cleartarget [dead]" > NS.C.MACRO_MAX,
            p .. ": as many names as fit: " .. body)
    end
    NS.state.extra = saveExtra
    NS.state.pick = nil
    W.units.nameplate3 = nil
    W.cvars.nameplateShowEnemies = "0"
end)

test("buffs: other players' buffs are not mine", function()
    local mine = NS.BuffsAuraMine
    check(mine ~= nil, "Buffs exports BuffsAuraMine")
    if not mine then return end
    eq(mine("player", "Mark of the Wild"), true, "cast by you")
    eq(mine("pet", "Blood Pact"), true, "your pet")
    eq(mine("vehicle", "Some Buff"), true, "your vehicle")
    W.units.party1 = { name = "Druidfriend", hostile = false }
    eq(mine("party1", "Mark of the Wild"), false, "druid's Mark of the Wild")
    eq(mine("party1", "Well Fed"), false, "food buff with a known other source")
    eq(mine(nil, "Mark of the Wild"), false, "class spell, unknown source")
    eq(mine(nil, "Thorns"), false, "Thorns, unknown source")
    eq(mine(nil, "Well Fed"), true, "consumable, unknown source (XP food row needs it)")
    eq(mine(nil, "Spicy Beefstick"), true, "item buff, unknown source")
    -- end to end: the /ak debug aura lines
    local T = W.time + 3600
    W.player.auras = {
        { name = "Mark of the Wild", spellId = 5234, duration = 1800, expires = T, source = "party1" },
        { name = "Thorns", spellId = 8914, duration = 600, expires = T, noSource = true },
        { name = "Well Fed", spellId = 19705, duration = 900, expires = T, noSource = true },
    }
    local text = table.concat(NS.BuffDebugLines(), "\n")
    check(contains(text, "aura Mark of the Wild (5234) 1800s mine=false"), "MotW from a druid: " .. text)
    check(contains(text, "aura Thorns (8914) 600s mine=false"), "Thorns, nil source")
    check(contains(text, "aura Well Fed (19705) 900s mine=true"), "Well Fed, nil source")
    W.player.auras = {}
    W.units.party1 = nil
end)

test("buffs: XP food's learned Well Fed clears the food row", function()
    local FOOD, WF = 4592, 1249519
    local c = NS.CharDB()
    c.buffItems = c.buffItems or {}
    local saveItem = c.buffItems.food
    c.buffItems.food = FOOD
    W.items = W.items or {}
    local saveCount = W.items[FOOD]
    W.items[FOOD] = 5
    QuestFocusDB.buffLearn[FOOD], QuestFocusDB.buffLearnId[FOOD] = nil, nil
    local function foodLine()
        W.Advance(1)
        for _, l in ipairs(NS.BuffDebugLines()) do
            if contains(l, "XP food:") then return l end
        end
        return ""
    end
    -- eating from the bags: the eating aura starts the learning, the new Well Fed is learned with its spellId
    local saveSpell = C_Item.GetItemSpell
    C_Item.GetItemSpell = function(id) if id == FOOD then return "Food", 1131 end end
    W.player.auras = { { name = "Food", spellId = 1131, duration = 24, expires = W.time + 24, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    W.Advance(10)
    W.player.auras = { { name = "Well Fed", spellId = WF, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    C_Item.GetItemSpell = saveSpell
    eq(QuestFocusDB.buffLearn[FOOD], "Well Fed", "Well Fed learned for the XP food")
    eq(QuestFocusDB.buffLearnId[FOOD], WF, "with its spellId")
    local l = foodLine()
    check(contains(l, "buff: Well Fed (1249519)"), "learned buff kept (not dropped as plain Well Fed): " .. l)
    check(not contains(l, "none"), "food row satisfied, time left shown: " .. l)
    -- another food's Well Fed (other spellId, no XP text) still doesn't count
    W.player.auras = { { name = "Well Fed", spellId = 19705, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    check(contains(foodLine(), "none"), "plain Well Fed of another food: still missing")
    W.player.auras = {}
    W.Fire("UNIT_AURA", "player")
    QuestFocusDB.buffLearn[FOOD], QuestFocusDB.buffLearnId[FOOD] = nil, nil
    c.buffItems.food, W.items[FOOD] = saveItem, saveCount
end)

-- Turn-in far away, another quest's mobs right here: the automatic marker goes to the nearby
-- objectives first (Core\Selection.lua, TurnInDetour); a manual focus / mark stays.
test("turn-in far, nearby objectives first (automatic marker only)", function()
    eq(NS.TurnInDetour(280, { { dist = 22 } }) ~= nil, true, "280 yd turn-in vs 22 yd objectives: detour")
    eq(NS.TurnInDetour(60, { { dist = 20 } }), nil, "turn-in close (60 yd): no detour")
    eq(NS.TurnInDetour(150, { { dist = 80 } }), nil, "objectives not much closer: no detour")
    eq(NS.TurnInDetour(280, {}), nil, "nothing nearby: no detour")
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.PlaceNear(1429, 0.60, 0.60, 20) -- Prowler (quest 101) 20 yd, Marshal McBride ~1000 yd
    NS.state.pick = nil
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
    W.Advance(1)
    -- automatic focus switch to the complete quest (route / zone focus): marker on the turn-in...
    NS.SelectQuest(103, "Report to Goldshire", true, false)
    eq(NS.state.waypoint and NS.state.waypoint.title, "Marshal McBride", "automatic: turn-in marked first")
    W.Advance(4)
    -- ...then the ticker moves it to the nearby objectives
    local e = NS.CurrentDetour()
    eq(e and e.qid, 101, "detour to the nearby quest")
    eq(NS.state.waypoint and NS.state.waypoint.title, "Prowler", "marker on the nearby mobs")
    eq(NS.state.waypoint and NS.state.waypoint.detour, 101, "marker flagged as detour")
    W.Advance(1)
    check(contains(NS.panel.footer:GetText(), "Nearby objectives first: Wolves Across the Border"), "footer says so: " .. tostring(NS.panel.footer:GetText()))
    -- left the area: back to the turn-in
    W.MovePlayer(1429, 0.30, 0.30)
    W.Advance(4)
    eq(NS.CurrentDetour(), nil, "nothing nearby any more")
    eq(NS.state.waypoint and NS.state.waypoint.title, "Marshal McBride", "marker back on the turn-in")
    -- manual focus (click): the turn-in marker stays even with mobs nearby
    W.PlaceNear(1429, 0.60, 0.60, 20)
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
    W.Advance(1)
    NS.SelectQuest(103, "Report to Goldshire", true, true)
    W.Advance(4)
    eq(NS.state.waypoint and NS.state.waypoint.title, "Marshal McBride", "manual focus: turn-in marker kept")
    eq(NS.state.waypoint and NS.state.waypoint.detour, nil, "manual focus: no detour")
end)
-- The focused quest is turned in / removed: focus moves to the next route stop on its own
-- (Core\Events.lua -> Planner\QuestNav.lua AutoFocusNext), not to the empty panel.
test("turn-in of the focused quest: automatic focus on the next route stop", function()
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    NS.ClearDeferredQuests()
    W.PlaceNear(1429, 0.60, 0.60, 20) -- Prowler (quest 101) is the nearest stop
    W.Advance(1)
    NS.SelectQuest(103, "Report to Goldshire", true, true)
    eq(NS.state.questId, 103, "turn-in quest focused")
    W.Advance(1)
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 } }) -- turned in
    W.Fire("QUEST_TURNED_IN", 103, 0, 0)
    W.Fire("QUEST_REMOVED", 103)
    W.Advance(2)
    eq(NS.state.questId, 101, "focus moved to route stop 1")
    check(NS.state.objectives and #NS.state.objectives > 0, "objectives of the new focus are there")
    -- abandon works the same way; nothing left on the route: empty panel as before
    Q.SetLog({})
    W.Fire("QUEST_REMOVED", 101)
    W.Advance(2)
    eq(NS.state.questId, nil, "no other quest: no focus")
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.Advance(1)
end)

-- PACE / TIME LEFT only where a kill pace makes sense (Planner\Pace.lua)
test("pace box: kills and mob drops only, not 0/1 or non-mob items", function()
    local npc = { { isNpc = true, id = 1001, name = "Kobold Vermin" } }
    local cloth = { { qid = 100, completed = false, itemId = 4338, sources = {},
        qo = { Type = "item", Id = 4338, Collected = 17, Needed = 20 } } }
    eq(NS.PaceText(cloth), "-", "item not dropped by a mob (cloth hand-in): no kill pace")
    eq(NS.QuestEta(cloth), nil, "...and no time left either")
    local head = { { qid = 100, completed = false, itemId = 9999, sources = npc,
        qo = { Type = "item", Id = 9999, Collected = 0, Needed = 1 } } }
    eq(NS.PaceText(head), "-", "0/1 boss item: no pace")
    eq(NS.QuestEta(head), nil, "0/1 boss item: no time left")
    local boss = { { qid = 100, completed = false, sources = npc, qo = { Type = "monster", Id = 1001, Collected = 0, Needed = 1 } } }
    eq(NS.PaceText(boss), "-", "0/1 kill: no pace")
    local drop = { { qid = 100, completed = false, itemId = 9998, sources = npc,
        qo = { Type = "item", Id = 9998, Collected = 0, Needed = 8 } } }
    local d = NS.PaceText(drop)
    check(contains(d, "/ item") and d:sub(1, 1) == "~", "mob drop with a drop rate: ~time per item: " .. tostring(d))
    check(NS.QuestEta(drop) ~= nil, "mob drop: time left")
    local obj = { { qid = 100, completed = false, sources = {}, qo = { Type = "object", Id = 5, Collected = 1, Needed = 5 } } }
    eq(NS.PaceText(obj), "-", "object objective: no kill pace")
    local kills = { { qid = 100, completed = false, sources = npc, qo = { Type = "monster", Id = 1001, Collected = 2, Needed = 10 } } }
    local k = NS.PaceText(kills)
    check(k ~= "-" and (contains(k, "kill") or contains(k, "no data")), "kill objective keeps the kill pace: " .. tostring(k))
end)
-- Quest objects on the ground (Core\LootSpawns.lua): spawn points learned from loot when Questie
-- doesn't know the object (WoW: Forever crates), the marker on the nearest crate not yet looted.
test("ground quest objects: spawns learned from loot, nearest unlooted crate", function()
    local saved = QuestFocusDB.learnedObjects
    QuestFocusDB.learnedObjects = nil
    Q.Quest({ id = 4160, name = "Rog'mar Supplies", finisher = 900, starter = 900, objectives = { {
        Type = "item", Id = 78001, Description = "Rog'mar Supply Crate", Needed = 8, Collected = 2, Completed = false,
        spawnList = {} } } })
    Q.SetLog({ { qid = 100 }, { qid = 4160 } })
    NS.ClearSpawnVisited()
    W.MovePlayer(1429, 0.70, 0.70)
    W.Advance(1)
    NS.SelectQuest(4160, "Rog'mar Supplies", false, true)
    eq(#NS.state.objectives[1].sources, 0, "Questie knows no source for the crate")
    -- loot a crate: GameObject source -> spawn point learned at the player's spot
    local crate = "GameObject-0-1-2-3-555001-0000ABCD"
    W.loot = { { link = "|cffffffff|Hitem:78001::::::::|h[Rog'mar Supply Crate]|h|r", name = "Rog'mar Supply Crate", sources = { crate } } }
    W.Fire("LOOT_OPENED")
    local e = QuestFocusDB.learnedObjects and QuestFocusDB.learnedObjects[555001]
    check(e and e.items[78001] and #e.pts == 1, "spawn point learned for the object and the item")
    -- the same spot again (within 5 yd): no second point
    W.MovePlayer(1429, 0.7002, 0.70) -- 1 yd
    W.Advance(1)
    W.Fire("LOOT_OPENED")
    eq(e and #e.pts, 1, "deduplicated within 5 yd")
    -- a second crate 60 yd away, a third 200 yd away
    W.MovePlayer(1429, 0.712, 0.70)
    W.Advance(1)
    W.Fire("LOOT_OPENED")
    W.MovePlayer(1429, 0.74, 0.70)
    W.Advance(1)
    W.Fire("LOOT_OPENED")
    eq(e and #e.pts, 3, "three crate spots")
    W.loot = {}
    -- secret GUID / mob drop: nothing learned, no error
    rawset(_G, "issecretvalue", function(v) return v == "SECRET" end)
    W.loot = { { link = "|Hitem:78001|h", name = "Rog'mar Supply Crate", sources = { "SECRET" } },
        { link = "|Hitem:78001|h", name = "Rog'mar Supply Crate", sources = { "Creature-0-1-2-3-1001-0000AAAA" } } }
    W.MovePlayer(1429, 0.80, 0.80)
    W.Advance(1)
    W.Fire("LOOT_OPENED")
    rawset(_G, "issecretvalue", nil)
    W.loot = {}
    eq(e and #e.pts, 3, "secret GUID and mob drop: no new point")
    -- the objective now has the learned crate as a source; the marker goes to the nearest one,
    -- even right next to it (no "you are in the spawn area" for ground objects)
    NS.ClearSpawnVisited()
    W.MovePlayer(1429, 0.706, 0.70) -- 30 yd from the 1st crate, 30 yd from the 2nd
    NS.C.Refresh(true)
    local src = NS.state.objectives[1].sources
    check(src[1] and src[1].id == 555001 and not src[1].isNpc, "learned object source added")
    W.MovePlayer(1429, 0.702, 0.70) -- 10 yd from the 1st crate
    W.Advance(1)
    NS.C.MarkObjective(nil)
    local w = NS.state.waypoint
    check(w and math.abs(w.x - 70) < 0.05, "marker on the nearest crate: " .. tostring(w and w.x))
    W.Advance(1)
    check(contains(NS.panel.footer:GetText(), "nearest Rog'mar Supply Crate"), "footer names the nearest crate: " .. tostring(NS.panel.footer:GetText()))
    -- loot it: that crate is skipped, the marker moves to the next one (60 yd)
    W.MovePlayer(1429, 0.70, 0.70)
    W.loot = { { link = "|Hitem:78001|h", name = "Rog'mar Supply Crate", sources = { crate } } }
    W.Advance(1)
    W.Fire("LOOT_OPENED")
    W.loot = {}
    w = NS.state.waypoint
    check(w and math.abs(w.x - 71.2) < 0.05, "looted crate skipped, marker on the next: " .. tostring(w and w.x))
    -- PACE: a ground object, not a kill
    eq(NS.PaceText(NS.state.objectives), "-", "crate objective: no kill pace")
    NS.ClearSpawnVisited()
    QuestFocusDB.learnedObjects = saved
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
end)
test("buffs: XP food found by its tooltip text (any Forever XP food)", function()
    local saveContents, saveTip = W.contents, C_TooltipInfo.GetBagItem
    local TIPS = {
        [8801] = { "Mystery Fish Steak", "Requires Level 5",
            "Use: Restores 72 health over 18 sec. Must remain seated while eating. If you spend at least 10 sec eating, "
            .. "you will become well fed and gain 1 Spell Damage for 15 min. Additionally, Experience gained from kills is increased by 5%." },
        [8802] = { "Plain Bread", "Use: Restores 61 health over 18 sec. Must remain seated while eating." },
        [8803] = { "Big XP Roast", "Requires Level 30",
            "Use: ... you will become well fed ... experience gained from kills is increased by 5%." },
    }
    C_TooltipInfo.GetBagItem = function(bag, slot)
        local it = W.contents[bag] and W.contents[bag][slot]
        local t = it and TIPS[it.id]
        if not t then return { lines = {} } end
        local lines = {}
        for _, s in ipairs(t) do lines[#lines + 1] = { leftText = s } end
        return { lines = lines }
    end
    W.itemInfo = W.itemInfo or {}
    local saveInfo = W.itemInfo[8803]
    W.contents = { [0] = { size = 4, { id = 8802, count = 5 }, { id = 8801, count = 3 }, { id = 8803, count = 1 } } }
    for b = 1, 4 do W.contents[b] = { size = 0 } end
    local saveLevel = W.player.level
    W.player.level = 10
    NS.ClearFoodCache()
    local xp, other = NS.FoodCandidates()
    eq(xp[1], 8801, "XP food recognized from the tooltip text (case-insensitive)")
    eq(#xp, 1, "the level-30 XP food is left out at level 10 (stub: req. level 1 unless set)")
    eq(other[1], 8802, "plain food goes to the other list")
    -- the reminder eats it when the set XP food (Longjaw) is gone
    local c = NS.CharDB()
    local saveFood = c.buffItems.food
    c.buffItems.food = 4592
    local text = table.concat(NS.BuffDebugLines(), "\n")
    check(contains(text, "food in bags: XP 8801"), "debug lists the candidate: " .. text)
    -- seed list: Rainbow Fin Albacore counts even with an empty tooltip
    W.contents[0][4] = { id = 5095, count = 2 }
    NS.ClearFoodCache()
    xp = NS.FoodCandidates()
    local has5095 = false
    for _, id in ipairs(xp) do if id == 5095 then has5095 = true end end
    check(has5095, "Rainbow Fin Albacore (5095) is a known XP food")
    c.buffItems.food = saveFood
    W.player.level = saveLevel
    W.contents, C_TooltipInfo.GetBagItem, W.itemInfo[8803] = saveContents, saveTip, saveInfo
    NS.ClearFoodCache()
end)

test("buffs: XP food text variants, incomplete tooltips, Well Fed from any XP food", function()
    local has = NS.BuffsHasXPText
    check(has ~= nil, "Buffs exports BuffsHasXPText")
    if not has then return end
    check(has("additionally, experience gained from kills is increased by 5%."), "Forever wording")
    check(has("gain 5% xp from kills"), "XP")
    check(has("+5% exp from kills"), "% exp")
    check(not has("restores 552 health over 21 sec. you will become well fed and gain 6 spirit"), "plain Well Fed food")
    check(not has("expert cookbook"), "no false hit on 'expert'")

    local saveContents, saveTip = W.contents, C_TooltipInfo.GetBagItem
    local tip = { [8811] = { "Odd Stew" } } -- first only the name line: not loaded yet
    C_TooltipInfo.GetBagItem = function(bag, slot)
        local it = W.contents[bag] and W.contents[bag][slot]
        local lines = {}
        for _, s in ipairs(it and tip[it.id] or {}) do lines[#lines + 1] = { leftText = s } end
        return { lines = lines }
    end
    W.contents = { [0] = { size = 2, { id = 8811, count = 2 } } }
    for b = 1, 4 do W.contents[b] = { size = 0 } end
    NS.ClearFoodCache()
    local xp, other = NS.FoodCandidates()
    eq(#xp, 0, "incomplete tooltip: not XP yet")
    eq(other[1], 8811, "still listed as food")
    local text = table.concat(NS.BuffDebugLines(), "\n")
    check(contains(text, "food 8811 Item 8811: food") and contains(text, "INCOMPLETE"), "debug shows why: " .. text)
    -- the text loads later: the negative result wasn't cached
    tip[8811] = { "Odd Stew", "Use: Restores 500 health over 21 sec. Must remain seated while eating. "
        .. "Additionally, experience gained from kills is increased by 5%." }
    W.Fire("GET_ITEM_INFO_RECEIVED", 8811, true)
    xp = NS.FoodCandidates()
    eq(xp[1], 8811, "recognized once the tooltip is complete")

    -- Well Fed with an unknown spellId, learned from eating an XP food from the bags
    local c = NS.CharDB()
    local saveFood = c.buffItems.food
    c.buffItems.food = 4592 -- the set one is used up
    W.items = W.items or {}
    W.items[4592] = 0
    QuestFocusDB.buffLearn[8811], QuestFocusDB.buffLearnId[8811] = nil, nil
    W.player.auras = {}
    W.Advance(1)
    C_Container.UseContainerItem(0, 1) -- right-click from the bags
    W.Advance(10)
    W.player.auras = { { name = "Well Fed", spellId = 1248421, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    eq(QuestFocusDB.buffLearnId[8811], 1248421, "Well Fed spellId learned for the food eaten from the bags")
    W.Advance(1)
    local line = ""
    for _, l in ipairs(NS.BuffDebugLines()) do if contains(l, "XP food:") then line = l end end
    check(not contains(line, "none"), "XP food row satisfied by that Well Fed: " .. line)
    check(contains(table.concat(NS.BuffDebugLines(), "\n"), "8811=Well Fed(1248421) XP"), "learned list in debug")
    W.player.auras = {}
    W.Fire("UNIT_AURA", "player")
    QuestFocusDB.buffLearn[8811], QuestFocusDB.buffLearnId[8811] = nil, nil
    c.buffItems.food = saveFood
    W.contents, C_TooltipInfo.GetBagItem = saveContents, saveTip
    NS.ClearFoodCache()
end)

test("buffs: an active Well Fed counts by its spell description (no eating watched)", function()
    local WF = 1248999
    local saveDesc = C_Spell.GetSpellDescription
    local desc = "" -- not loaded yet
    C_Spell.GetSpellDescription = function(id) if id == WF then return desc end return "" end
    QuestFocusDB.xpWellFedIds = QuestFocusDB.xpWellFedIds or {}
    QuestFocusDB.xpWellFedIds[WF] = nil
    local function foodLine()
        W.Advance(1)
        for _, l in ipairs(NS.BuffDebugLines()) do if contains(l, "XP food:") then return l end end
        return ""
    end
    W.player.auras = { { name = "Well Fed", spellId = WF, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    check(contains(foodLine(), "none"), "description not loaded: not counted yet")
    local text = table.concat(NS.BuffDebugLines(), "\n")
    check(contains(text, "aura Well Fed (1248999)") and contains(text, "loading"), "debug shows the source: " .. text)
    -- the description loads: no negative was cached, so it's counted now and remembered
    desc = "Increases spell damage by 1. Experience gained from kills is increased by 5%."
    W.Fire("SPELL_DATA_LOAD_RESULT", WF, true)
    check(not contains(foodLine(), "none"), "XP Well Fed counts")
    check(type(QuestFocusDB.xpWellFedIds[WF]) == "string", "remembered account-wide, with the evidence")
    -- a plain Well Fed with a full description stays non-XP
    local PLAIN = 1248998
    C_Spell.GetSpellDescription = function(id) if id == PLAIN then return "Increases Spirit by 6." end return "" end
    W.player.auras = { { name = "Well Fed", spellId = PLAIN, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    check(contains(foodLine(), "none"), "plain Well Fed: still missing")
    eq(QuestFocusDB.xpWellFedIds[PLAIN], nil, "not remembered")
    W.player.auras = {}
    W.Fire("UNIT_AURA", "player")
    C_Spell.GetSpellDescription = saveDesc
    QuestFocusDB.xpWellFedIds[WF] = nil
end)

test("buffs: XP Well Fed marks need evidence; a learned XP Well Fed makes its food XP food", function()
    local WF, PLAIN = 1249597, 1249598
    local saveDesc = C_Spell.GetSpellDescription
    local descs = { [WF] = "Increases spell damage by 22. Experience gained from kills is increased by 5%.",
                    [PLAIN] = "Increases spell damage by 22." }
    C_Spell.GetSpellDescription = function(id) return descs[id] or "" end
    QuestFocusDB.xpWellFedIds = QuestFocusDB.xpWellFedIds or {}
    QuestFocusDB.xpWellFedIds[WF], QuestFocusDB.xpWellFedIds[PLAIN] = nil, nil
    -- real evidence: stored as the matched text
    W.player.auras = { { name = "Well Fed", spellId = WF, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    W.Advance(1)
    NS.BuffDebugLines()
    local m = QuestFocusDB.xpWellFedIds[WF]
    check(type(m) == "string" and contains(m, "experience gained from kills"), "evidence stored: " .. tostring(m))
    -- an old mark without evidence is checked again and dropped when the description has no XP
    QuestFocusDB.xpWellFedIds[PLAIN] = true
    W.player.auras = { { name = "Well Fed", spellId = PLAIN, duration = 900, expires = W.time + 900, noSource = true } }
    W.Fire("UNIT_AURA", "player")
    W.Advance(1)
    local text = table.concat(NS.BuffDebugLines(), "\n")
    eq(QuestFocusDB.xpWellFedIds[PLAIN], nil, "false mark removed")
    check(contains(text, "aura Well Fed (1249598) 900s mine=true xp=false"), "plain Well Fed not XP: " .. text)
    -- food whose tooltip has no XP text, but whose learned Well Fed is a proven XP one
    local saveContents, saveTip = W.contents, C_TooltipInfo.GetBagItem
    C_TooltipInfo.GetBagItem = function(bag, slot)
        local it = W.contents[bag] and W.contents[bag][slot]
        if not it then return { lines = {} } end
        return { lines = { { leftText = "Fish " .. it.id }, { leftText = "Use: Restores 1,673 health over 30 sec. Must remain "
            .. "seated while eating. If you spend at least 10 sec eating, you will become well fed and gain 22 Spell Damage for 15 min." } } }
    end
    W.contents = { [0] = { size = 2, { id = 8821, count = 4 }, { id = 8822, count = 4 } } }
    for b = 1, 4 do W.contents[b] = { size = 0 } end
    QuestFocusDB.buffLearn[8821], QuestFocusDB.buffLearnId[8821] = "Well Fed", WF
    QuestFocusDB.buffLearn[8822], QuestFocusDB.buffLearnId[8822] = "Well Fed", PLAIN
    NS.ClearFoodCache()
    local xp, other = NS.FoodCandidates()
    eq(xp[1], 8821, "learned XP Well Fed: its food counts as XP food")
    eq(#xp, 1, "only that one")
    eq(other[1], 8822, "the plain one stays other food")
    W.player.auras = {}
    W.Fire("UNIT_AURA", "player")
    for _, id in ipairs({ 8821, 8822 }) do QuestFocusDB.buffLearn[id], QuestFocusDB.buffLearnId[id] = nil, nil end
    QuestFocusDB.xpWellFedIds[WF] = nil
    W.contents, C_TooltipInfo.GetBagItem, C_Spell.GetSpellDescription = saveContents, saveTip, saveDesc
    NS.ClearFoodCache()
end)

test("buffs: paladin Blessing row counts only your own blessing", function()
    local H = NS.BuffsTestHooks
    check(H ~= nil, "Buffs exports BuffsTestHooks")
    if not H then return end
    local slot = H.ClassSlot("PALADIN", "c_blessing")
    check(slot ~= nil, "paladin blessing slot")
    if not slot then return end
    local c = NS.CharDB()
    c.classPref = c.classPref or {}
    local savePref = c.classPref.c_blessing
    c.classPref.c_blessing = "Blessing of Kings"
    W.units.party1 = { name = "Holyfriend", hostile = false }
    local T = W.time + 600
    local function set(auras) W.player.auras = auras; W.Advance(1) end
    -- another paladin's Kings: not yours, the row stays and suggests another blessing
    set({ { name = "Blessing of Kings", spellId = 20217, duration = 600, expires = T, source = "party1" } })
    eq(H.Remaining(slot), nil, "other paladin's Kings: yours missing")
    local a = H.Action(slot)
    eq(a and a.name, "Blessing of Might", "suggests a different blessing")
    eq(a and a.covered, "Blessing of Kings", "Kings covered")
    eq(a and a.coveredBy, "Holyfriend", "by the other paladin")
    -- Greater Blessing of Kings from someone else: same
    set({ { name = "Greater Blessing of Kings", spellId = 25898, duration = 1800, expires = T, source = "party1" } })
    eq(H.Remaining(slot), nil, "other paladin's Greater Kings: yours missing")
    a = H.Action(slot)
    eq(a and a.name, "Blessing of Might", "Greater Kings covers Kings too")
    -- source unknown (nil / secret): a class buff isn't counted as yours
    set({ { name = "Blessing of Kings", spellId = 20217, duration = 600, expires = T, noSource = true } })
    eq(H.Remaining(slot), nil, "Kings, unknown source: not yours")
    -- another paladin's Might, nothing of yours: cast your Kings, no note
    set({ { name = "Blessing of Might", spellId = 19740, duration = 600, expires = T, source = "party1" } })
    a = H.Action(slot)
    eq(a and a.name, "Blessing of Kings", "different type from the other: your Kings")
    eq(a and a.covered, nil, "nothing covered")
    -- your own blessing (any type) hides the row
    set({ { name = "Blessing of Kings", spellId = 20217, duration = 600, expires = T, source = "party1" },
          { name = "Blessing of Might", spellId = 19740, duration = 600, expires = T, source = "player" } })
    local left = H.Remaining(slot)
    check(left and left > 0, "own Might up: row satisfied")
    set({ { name = "Greater Blessing of Wisdom", spellId = 25894, duration = 1800, expires = T, source = "player" } })
    left = H.Remaining(slot)
    check(left and left > 0, "own Greater Wisdom up: row satisfied")
    set({})
    W.units.party1 = nil
    c.classPref.c_blessing = savePref
    QuestFocusDB.classSeen = QuestFocusDB.classSeen or {}
    QuestFocusDB.classSeen.c_blessing = nil
end)
test("buffs: spec buffs (Righteous Fury only for a protection paladin)", function()
    local H = NS.BuffsTestHooks
    local rf = H and H.SpecSlot("PALADIN", "c_rf")
    check(rf ~= nil, "paladin Righteous Fury spec slot")
    if not rf then return end
    eq(rf.spec, 2, "RF belongs to the Protection tree")
    local real = rawget(_G, "GetTalentTabInfo")
    -- old return order: name, icon, pointsSpent
    local pts = { 5, 31, 15 }
    rawset(_G, "GetTalentTabInfo", function(tab) return "Tree" .. tab, "icon", pts[tab], "bg" end)
    eq(NS.BuffsSpecIndex(), 2, "most points in Protection")
    eq(H.SpecSlotActive(rf), true, "prot: RF required")
    pts = { 31, 0, 20 }
    eq(H.SpecSlotActive(rf), false, "holy: RF not required")
    pts = { 10, 10, 0 }
    eq(NS.BuffsSpecIndex(), nil, "tie: no spec")
    pts = { 0, 0, 0 }
    eq(H.SpecSlotActive(rf), false, "no talents: RF not required")
    -- new return order: id, name, description, icon, pointsSpent
    rawset(_G, "GetTalentTabInfo", function(tab) return 380 + tab, "Tree", "", 134400, ({ 0, 21, 30 })[tab] end)
    eq(NS.BuffsSpecIndex(), 3, "id-first return order: Retribution")
    rawset(_G, "GetTalentTabInfo", function(tab) return 380 + tab, "Tree", "", 134400, ({ 0, 41, 10 })[tab] end)
    eq(H.SpecSlotActive(rf), true, "id-first return order: Protection")
    -- a custom "Righteous Fury" follows the spec rule: never a reminder of its own
    local custom = { key = "s_25780", custom = true, customSpell = true, buffName = "Righteous Fury", names = {} }
    H.WithSlot(rf, function()
        eq(H.SlotActive(custom), false, "prot: custom RF hidden, the class row carries it")
        eq(H.Action(custom), nil, "no second cast button")
        rawset(_G, "GetTalentTabInfo", function(tab) return "Tree" .. tab, "icon", ({ 0, 5, 31 })[tab], "bg" end)
        eq(H.Action(rf), nil, "ret: the class RF row asks for nothing")
        eq(H.SlotActive(custom), false, "ret: the custom RF is ignored too")
        eq(H.Action(custom), nil, "ret: no custom RF button")
        -- the reminder: no RF row for a non-prot paladin with RF added as custom (RF not on you)
        local auras = W.player.auras
        W.player.auras = {}
        check(H.AddCustomSpell(25780, "Righteous Fury"), "RF added as a custom buff")
        NS.RebuildBuffBar()
        local rows = {}
        for i = 1, 40 do
            local b = _G["QuestFocusBuffAlertBtn" .. i]
            if b and b:IsShown() and b.slot then rows[#rows + 1] = b.slot.label end
        end
        check(not contains(table.concat(rows, ","), "Righteous Fury"), "ret: no Righteous Fury in the reminder: " .. table.concat(rows, ","))
        H.RemoveCustom("s_25780")
        W.player.auras = auras
        NS.RebuildBuffBar()
    end)
    eq(H.SlotActive(custom), true, "not a paladin (no RF spec row): a custom RF is a plain custom buff")
    eq(H.SlotActive({ key = "s_1", custom = true, customSpell = true, buffName = "Arcane Intellect", names = {} }), true,
        "other custom buffs are untouched")
    rawset(_G, "GetTalentTabInfo", real)
end)
test("buffs: custom buffs are listed in Options > Buffs", function()
    local H = NS.BuffsTestHooks
    check(NS.BuffListRows ~= nil, "Buffs exports BuffListRows")
    if not (H and NS.BuffListRows) then return end
    check(H.AddCustomSpell(25780, "Righteous Fury"), "custom spell buff added")
    local function other()
        for _, g in ipairs(NS.BuffListRows()) do
            if g.title == "Other (added by you)" then return g.rows end
        end
        return {}
    end
    local rows = other()
    eq(#rows, 1, "one row under Other (added by you)")
    eq(rows[1] and rows[1].slot.label, "Righteous Fury", "the added buff")
    check(rows[1] and rows[1].tex ~= nil, "it has an icon (a number fileID is fine)")
    check(rows[1] and rows[1].sub:find("spell 25780", 1, true), "its details built without an error: " .. tostring(rows[1] and rows[1].sub))
    local ok, err = pcall(NS.RefreshBuffOptions)
    check(ok, "the Options list builds: " .. tostring(err))
    H.RemoveCustom("s_25780")
    eq(#other(), 0, "removed")
end)

-- Flying (Planner\Travel.lua): flight masters learned at the taxi map, long trips suggest flying
-- with the arrow on the flight master first, back on the real target after landing.
test("travel: learned flight masters, fly to the city, arrow back after landing", function()
    local c = NS.CharDB()
    local savedNodes, savedHearth = rawget(c, "taxiNodes"), QuestFocusDB.hearth
    c.taxiNodes, QuestFocusDB.hearth = nil, nil
    local liveTaxi = C_TaxiMap.GetAllTaxiNodes
    -- at the Goldshire flight master: the taxi map gives the continent's nodes (1415, 0..1)
    C_TaxiMap.GetAllTaxiNodes = function()
        return {
            { name = "Goldshire, Elwynn", state = 0, position = { x = 0.36, y = 0.36 } },
            { name = "Stormwind, Elwynn", state = 1, position = { x = 0.29, y = 0.17 } },
            { name = "Sentinel Hill, Westfall", state = 2, position = { x = 0.15, y = 0.45 } },
        }
    end
    W.units.npc = { name = "Thor" }
    W.MovePlayer(1429, 0.88, 0.88) -- right at the Goldshire node
    W.Fire("TAXIMAP_OPENED")
    W.units.npc = nil
    C_TaxiMap.GetAllTaxiNodes = liveTaxi -- away from the flight master the client gives nothing
    local nodes = rawget(c, "taxiNodes")
    check(nodes and nodes["Goldshire, Elwynn"] and nodes["Goldshire, Elwynn"].npc == "Thor", "flight master learned with its NPC")
    check(nodes and nodes["Sentinel Hill, Westfall"] and nodes["Sentinel Hill, Westfall"].known == false, "unknown node saved as unknown")
    -- far trip to Stormwind (~8000 yd): fly, from the saved nodes
    W.MovePlayer(1429, 0.90, 0.90)
    local sw = { map = 1453, x = 80, y = 38, wc = 0, wx = 11600, wy = 6760 }
    local r = NS.TravelAdvice(sw)
    eq(r and r.best, "fly", "long trip: fly")
    eq(r and r.fly and r.fly.to, "Stormwind, Elwynn", "fly to Stormwind")
    eq(r and r.fly and r.fly.npc, "Thor", "from the learned flight master")
    check(r and r.walk and r.walk > 8000 / 7, "long walk gets the detour factor")
    -- short trip: walking wins
    local near = { wc = 0, wx = 14500 + 200, wy = 14500 }
    eq(NS.TravelAdvice(near).best, "walk", "short trip: walk")
    -- the advice moves the arrow to the flight master, the real target is kept
    NS.SetWaypoint(sw, "Highlord Bolvar Fordragon")
    W.chat = {}
    W.Advance(2)
    eq(NS.state.waypoint and NS.state.waypoint.title, "Thor", "arrow on the flight master")
    check(NS.state.flyDest and NS.state.flyDest.title == "Highlord Bolvar Fordragon", "real target kept")
    local said = table.concat(W.chat, "\n")
    check(contains(said, "Fly to Stormwind, Elwynn") and contains(said, "flight master Thor"), "chat says fly + flight master: " .. said)
    -- flight, landing: the arrow goes back
    W.player.onTaxi = true
    W.Advance(2)
    W.player.onTaxi = false
    W.MovePlayer(1453, 0.30, 0.40)
    W.Advance(2)
    eq(NS.state.waypoint and NS.state.waypoint.title, "Highlord Bolvar Fordragon", "after landing: arrow on the real target")
    eq(NS.state.flyDest, nil, "fly leg over")
    -- target next to a flight path not learned yet: said so
    W.MovePlayer(1429, 0.90, 0.90)
    r = NS.TravelAdvice({ wc = 0, wx = 6050, wy = 18000 })
    eq(r and r.flyUnknown, "Sentinel Hill, Westfall", "unknown flight path near the target")
    NS.C.ClearWaypoint()
    c.taxiNodes, QuestFocusDB.hearth = savedNodes, savedHearth
    W.Advance(2)
end)
-- The other way round: the focused quest's target is far, another quest's turn-in is right here:
-- the automatic marker goes to that turn-in first, then back (Core\Selection.lua CurrentDetour).
test("focus target far, nearby turn-in first (automatic marker only)", function()
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.PlaceNear(1429, 0.48, 0.42, 20) -- Marshal McBride (turn-in of 103) 20 yd, Kobold Worker (102) ~700 yd
    NS.state.pick = nil
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
    W.Advance(1)
    NS.SelectQuest(102, "Investigate Echo Ridge", false, false) -- automatic focus (e.g. on accept)
    eq(NS.state.waypoint and NS.state.waypoint.title, "Kobold Worker", "automatic: the focus target first")
    W.Advance(4)
    local e = NS.CurrentDetour()
    eq(e and e.kind, "turnin", "nearby turn-in wins")
    eq(e and e.qid, 103, "the ready quest")
    eq(NS.state.waypoint and NS.state.waypoint.title, "Marshal McBride", "marker on the turn-in NPC")
    eq(NS.state.waypoint and NS.state.waypoint.detourKind, "turnin", "flagged as a turn-in detour")
    W.Advance(1)
    check(contains(NS.panel.footer:GetText(), "Turn in Report to Goldshire first - Marshal McBride"),
        "footer says so: " .. tostring(NS.panel.footer:GetText()))
    -- turned in: back to the focus target
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 } })
    W.Fire("QUEST_TURNED_IN", 103, 0, 0)
    W.Fire("QUEST_REMOVED", 103)
    W.Advance(4)
    eq(NS.CurrentDetour(), nil, "nothing to detour to")
    eq(NS.state.waypoint and NS.state.waypoint.title, "Kobold Worker", "marker back on the focus target")
    -- manual focus: the marker stays
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
    W.Advance(1)
    NS.SelectQuest(102, "Investigate Echo Ridge", false, true)
    W.Advance(4)
    eq(NS.state.waypoint and NS.state.waypoint.title, "Kobold Worker", "manual focus: no detour")
end)
-- Accepting a quest is not a click: the game / Questie selecting the new quest must not take the
-- focus (Core\Selection.lua InstallHooks).
test("quest accept does not take the focus", function()
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.Advance(3)
    NS.SelectQuest(103, "Report to Goldshire", true, false)
    eq(NS.state.questId, 103, "turn-in focus")
    Q.Quest({ id = 4170, name = "Admiral Lamora", objectives = { Q.KillObjective(1003, 1) }, finisher = 900, starter = 900 })
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true }, { qid = 4170 } })
    -- the client selects the new quest, before and after QUEST_ACCEPTED
    QuestLog_SetSelection(5)
    W.Fire("QUEST_ACCEPTED", 5, 104)
    C_QuestLog.SetSelectedQuest(4170)
    W.Advance(1)
    eq(NS.state.questId, 103, "focus stays after accepting a quest")
    -- later, selecting it yourself still works
    W.Advance(3)
    C_QuestLog.SetSelectedQuest(4170)
    W.Advance(1)
    eq(NS.state.questId, 4170, "a later selection moves the focus")
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
end)
test("TomTom is optional", function()
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true) -- no TomTom: own arrow / map pin
    local added = 0
    rawset(_G, "TomTom", {
        AddWaypoint = function() added = added + 1; return { "uid" } end,
        RemoveWaypoint = function() end,
        SetClosestWaypoint = function() end,
    })
    W.Advance(1)
    NS.SelectQuest(102, "Investigate Echo Ridge", false, true)
    check(added > 0, "TomTom waypoint added when TomTom is there")
    rawset(_G, "TomTom", nil)
    W.Advance(1)
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
end)

-- 0.7.6: farm session (Planner\Farm.lua): looted money / item parsing, XP across a level up,
-- vendor and "best sale" (auction addon) totals, pause, rates, summary, panel button.
test("farm session: parsing", function()
    local F = NS.Farm
    eq(F.ParseMoney("You loot 1 Gold, 2 Silver, 3 Copper"), 10203, "loot money")
    eq(F.ParseMoney("Your share of the loot is 45 Silver, 6 Copper."), 4506, "group share")
    eq(F.ParseMoney("You loot 7 Copper"), 7, "copper only")
    eq(F.ParseMoney("nothing here"), 0, "no money")
    eq(("3 Golds"):match(F.FormatToPattern("%d |4Gold:Golds;")), "3", "plural escape in the format")
    eq(("Hans gets 5"):match(F.FormatToPattern("%1$s gets %2$d")), "Hans", "positional %1$s")
    local link = "|cffffffff|Hitem:2589::::::::36:::::::|h[Linen Cloth]|h|r"
    local id, l, n = F.ParseLoot("You receive loot: " .. link .. "x3.")
    eq(id, 2589, "multiple: item id") eq(n, 3, "multiple: count") eq(l, link, "multiple: link")
    id, l, n = F.ParseLoot("You receive loot: " .. link .. ".")
    eq(id, 2589, "single: item id") eq(n, 1, "single: count")
    eq(F.ParseLoot("You receive item: " .. link .. "."), nil, "pushed item (bought / quest reward) is not loot")
    eq(F.ParseLoot("Bob receives loot: " .. link .. "."), nil, "someone else's loot")
    eq(F.FormatMoney(10203, true), "1g 2s 3c", "money format (plain)")
    eq(F.FormatMoney(506, true), "5s 6c", "money format (plain, silver)")
    -- 0.8.6: one shared formatter with the client's coin icons; height 0 = the text's line height
    local G, Sv, C = NS.COIN_ICONS.g, NS.COIN_ICONS.s, NS.COIN_ICONS.c
    check(contains(G, "UI-GoldIcon:0:0") and contains(Sv, "UI-SilverIcon") and contains(C, "UI-CopperIcon"), "coin icons")
    eq(NS.FormatMoney(10203), "1" .. G .. " 2" .. Sv .. " 3" .. C, "gold, silver, copper icons")
    eq(NS.FormatMoney(50000), "5" .. G, "zero parts left out")
    eq(NS.FormatMoney(0), "0" .. C, "zero")
    eq(NS.FormatMoney(-150), "-1" .. Sv .. " 50" .. C, "negative")
    eq(NS.FormatMoney(123456, nil, true), "12" .. G .. " 34" .. Sv, "short: gold and silver only")
    eq(NS.FormatMoney(123456.6), NS.FormatMoney(123457), "rounds to copper")
    eq(F.FormatMoney(10203), NS.FormatMoney(10203), "farm uses the shared formatter")
    eq(NS.AHQ and NS.AHQ.FormatCoins and NS.AHQ.FormatCoins(10203) or "1g 2s 3c", "1g 2s 3c", "AH tab plain text")
    check(not contains(NS.FormatMoney(10203), "g "), "no letters with icons")
    eq(F.FormatTime(3725), "1:02:05", "time format")
end)

test("farm session: totals, pause, summary", function()
    local F = NS.Farm
    local function item(id, name) return "|cffffffff|Hitem:" .. id .. "::::::::36:::::::|h[" .. name .. "]|h|r" end
    W.money, W.player.xp, W.player.xpMax = 5000, 100, 1000
    local level = W.player.level
    W.itemInfo = { [2589] = { "Linen Cloth", 13 }, [1111] = false, [2222] = { "Quest Thing", 0 }, [3333] = { "BoP Ring", 500, 1 } }
    SlashCmdList.QUESTFOCUS("farm start")
    check(F.IsRunning(), "running after /ak farm start")
    check(F.Viewing(), "the panel shows the farm session")
    check(NS.panel:IsShown(), "panel shown")
    eq(NS.panel.title:GetText(), "Farm session", "panel title")
    eq(NS.panel.statBoxes[1].label:GetText(), "TIME", "stat box 1")
    eq(NS.panel.statBoxes[3].label:GetText(), "GOLD VENDOR", "stat box 3 (first minute: the gain, vendor prices)")
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Mangy Wolf dies, you gain 45 experience.")
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Mangy Wolf dies, you gain 45 experience.")
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Kobold Vermin dies, you gain 40 experience.")
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "You gain 300 experience.") -- quest / exploration: not a kill
    W.Fire("CHAT_MSG_MONEY", "You loot 1 Gold, 2 Silver, 3 Copper")
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(2589, "Linen Cloth") .. "x3.")
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(1111, "Late") .. ".")
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(2222, "Quest Thing") .. ".")
    W.Fire("CHAT_MSG_LOOT", "You receive item: " .. item(2589, "Linen Cloth") .. ".") -- bought: not counted
    W.player.xp = 400; W.Fire("PLAYER_XP_UPDATE", "player")      -- +300
    W.player.xp = 50; W.Fire("PLAYER_XP_UPDATE", "player")       -- level up before UnitLevel updates: +600 +50
    W.player.level = level + 1
    W.player.xp = 80; W.Fire("PLAYER_XP_UPDATE", "player")       -- +30
    local t = F.Totals()
    eq(t.xp, 980, "XP across a level up")
    eq(t.money, 10203, "looted gold")
    eq(t.vendor, 39, "vendor value (3 x 13c; quest item 0)")
    eq(t.pending, 1, "item info not cached yet")
    W.itemInfo[1111] = { "Late", 100 }
    W.Fire("GET_ITEM_INFO_RECEIVED", 1111, true)
    t = F.Totals()
    eq(t.pending, 0, "item info arrived")
    eq(t.vendor, 139, "vendor value after item info")
    eq(t.best, t.vendor, "no auction addon: best = vendor")
    check(F.AHSource() == nil, "no auction addon")

    -- auction addon (Auctionator API): best = max(AH, vendor); unsellable and BoP stay vendor
    rawset(_G, "Auctionator", { API = { v1 = { GetAuctionPriceByItemID = function(caller, itemID)
        return ({ [2589] = 50, [2222] = 99, [3333] = 100000, [1111] = 20 })[itemID]
    end } } })
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(3333, "BoP Ring") .. ".")
    t = F.Totals()
    eq(t.vendor, 639, "vendor value with the BoP ring")
    eq(t.best, 3 * 50 + 100 + 0 + 500, "best sale: AH for cloth, vendor for the rest")
    eq(t.items[1].id, 3333, "top item by value")

    -- time: 1 hour in game; pause stops time, loot and XP
    W.Advance(3600, 5)
    t = F.Totals()
    check(math.abs(t.elapsed - 3600) < 6, "elapsed ~1 h, got " .. tostring(t.elapsed))
    check(t.xpH and math.abs(t.xpH - 980) < 3, "XP per hour")
    eq(t.need, 920, "XP to level")
    check(t.eta and math.abs(t.eta - 920 / 980 * 3600) < 15, "ETA at the current rate")
    check(t.goldH and math.abs(t.goldH - (10203 + 639)) < 5, "gold + vendor per hour")
    W.money = 7000
    eq(F.Totals().net, 2000, "net gold change")
    SlashCmdList.QUESTFOCUS("farm pause")
    check(F.IsPaused(), "paused")
    local e0 = F.Totals().elapsed
    W.Fire("CHAT_MSG_MONEY", "You loot 9 Gold")
    W.player.xp = 180; W.Fire("PLAYER_XP_UPDATE", "player")
    W.Advance(20, 1)
    eq(F.Totals().elapsed, e0, "time stands while paused")
    eq(F.Totals().money, 10203, "no loot while paused")
    eq(F.Totals().xp, 980, "no XP while paused")
    SlashCmdList.QUESTFOCUS("farm resume")
    check(not F.IsPaused(), "resumed")
    W.player.xp = 200; W.Fire("PLAYER_XP_UPDATE", "player")
    eq(F.Totals().xp, 1000, "XP after resume counts from the resume point")

    -- saved per character; a long gap (loading screen / offline) adds at most a few seconds
    local fd = rawget(NS.CharDB(), "farm")
    check(fd and fd.running and fd.items[2589].n == 3, "session saved in the character DB")
    e0 = fd.elapsed
    W.time = W.time + 10000
    W.Fire("PLAYER_LOGIN")
    W.Advance(2, 1)
    check(fd.elapsed - e0 < 10, "a gap of 10000 s is not counted, got +" .. tostring(fd.elapsed - e0))

    eq(fd.killCount, 3, "kills from the XP messages")
    eq(F.TopKills(fd)[1].name, "Mangy Wolf", "most killed mob")

    -- panel rows: every line is set (0.7.6 drew only the first line of the box), hover: top items
    NS.Panel_Update()
    local rowsText = {}
    for _, f in ipairs(W.frames) do
        if f.__parent == NS.panel and f.__kind == "Button" and f:IsShown() and f.text and f.text:GetText() then
            rowsText[#rowsText + 1] = f.text:GetText()
        end
    end
    local all = table.concat(rowsText, "\n")
    for _, want in ipairs({ "XP gained", "To level", "Mobs killed", "Looted gold", "Items (vendor)", "Items (AH)" }) do
        check(contains(all, want), "panel row: " .. want)
    end
    -- 0.8.5: gold per hour is marked AH (with an auction addon) or vendor; items without a better AH
    -- price (Late: AH cheaper, BoP Ring: soulbound) are counted at vendor price, and it says so
    check(contains(all, "Auctionator, 2 at vendor price"), "Items (AH) row: source and vendor fallbacks")
    local t0 = F.Totals()
    eq(t0.ahItems, 1, "items at AH price")
    eq(t0.fallback, 2, "items at vendor price (cheaper on the AH / soulbound)")
    local gH, kind = F.GoldPerHour(t0)
    eq(kind, "AH", "gold per hour from AH prices")
    eq(gH, t0.bestH, "gold per hour = raw gold + items at AH price")
    eq(NS.panel.statBoxes[3].label:GetText(), "GOLD/H (AH)", "stat box 3 says AH")
    eq(#F.PanelLines(F.Totals(), fd), 6, "six farm rows")
    F.RouteTooltip(NS.panel)
    local tip = table.concat(GameTooltip.__lines or {}, "\n")
    check(contains(tip, "[BoP Ring]") and contains(tip, "[Linen Cloth]"), "tooltip lists the top items")
    for _, want in ipairs({ "Total and per hour", "Looted gold", "Items (vendor)", "Items (AH)", "Consumables",
        "Net (sell on AH)", "Net (vendor all)", "AH prices: Auctionator", "2 items count at vendor price" }) do
        check(contains(tip, want), "gold breakdown: " .. want)
    end
    -- the table: a header (Total | /h), then the rows; total and per hour in two aligned columns, per hour
    -- grey, the nets green; then the top items, notes at the bottom
    local lines = GameTooltip.__lines or {}
    local function at(text)
        for i, l in ipairs(lines) do if contains(l, text) then return i end end
    end
    local iT, iTop, iNote = at("Total and per hour"), at("Top looted items"), at("AH prices:")
    check(iT and iTop and iNote and iT < iTop and iTop < iNote, "gold tooltip sections in order, notes last")
    check(iTop and lines[iTop - 1] == " ", "blank line before a section")
    check(iT and contains(lines[iT + 1] or "", "Total") and contains(lines[iT + 1] or "", "/h"), "header row: Total | /h")
    check(contains(tip, "|cff888888"), "per hour values in grey")
    local netV = lines[at("Net (vendor all)") or 0] or ""
    check(contains(netV, "|cff888888") and contains(netV, "    "), "net row: total, padding, per hour")
    -- columns: padding = rate column width - this rate's width (stub: 6 px per char, 6 px per space)
    local r = F.TwoCols({ { "1", "22" }, { "333", "4444" } }, 1)
    eq(r[1], "1   22", "short rate: more padding") eq(r[2], "333 4444", "widest rate: the gap only")
    GameTooltip:Hide()
    W.FireScript(NS.panel.statBoxes[3], "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Net (sell on AH)"), "stat box 3 hover: breakdown")
    GameTooltip:Hide()

    -- stop: summary window (no chat summary), panel back to quests
    local before = #W.chat
    W.player.level = level + 1
    SlashCmdList.QUESTFOCUS("farm stop")
    check(not F.IsRunning(), "stopped")
    check(not F.Viewing(), "farm view ends with the session")
    eq(#W.chat, before, "nothing printed to chat on stop (the summary window opens)")
    local sf = F.SummaryFrame()
    check(sf and sf:IsShown(), "summary window shown")
    local sum = table.concat(F.SummaryLines(fd), "\n")
    for _, want in ipairs({ "TIME AND XP", "KILLS", "LOOT", "Duration", "Mobs killed", "Mangy Wolf x2: avg 45 XP", "XP gained",
        "Levels gained", "Raw gold looted", "Items looted", "Items at vendor price", "Items at AH price",
        "2 at vendor price (no AH price)", "TOTAL AND PER HOUR", "Looted gold: ", "Items (vendor): ", "Items (AH): ",
        "Net (sell on AH): ", "Net (vendor all): ", ": |cff999999Total|r | |cff999999Per hour|r" }) do
        check(contains(sum, want), "summary: " .. want)
    end
    check(not contains(sum, "Gold per hour") and not contains(sum, "XP per hour:"), "summary: no rates mixed into totals")
    -- the debug log keeps a plain one-line summary (F.ChatLine): totals, then per hour
    local dbgLine = F.ChatLine(fd)
    check(contains(dbgLine, "Farm session: ") and contains(dbgLine, "Per hour: "), "debug line: totals and per hour")
    local a, b = F.ChatLines(fd)
    eq(F.PerHour({ elapsed = 1800 }, 100), 200, "per hour rate")
    eq(F.PerHour({ elapsed = 30 }, 100), nil, "no rate under a minute")
    check(a ~= "" and b ~= "", "ChatLines gives two lines")
    local hit
    for _, it in ipairs(sf.items) do if it.hit and it.hit:IsShown() and it.hit.tipKind == "gold" then hit = it.hit break end end
    check(hit ~= nil, "summary LOOT rows are hoverable")
    if hit then
        W.FireScript(hit, "OnEnter")
        check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Net (vendor all)"), "summary hover: gold breakdown")
        GameTooltip:Hide()
    end
    -- 0.8.8: the item lines are item rows: item tooltip on hover, shift-click: link in chat, ctrl-click: dressing room
    local ihit
    for _, it in ipairs(sf.items) do if it.hit and it.hit:IsShown() and it.hit.tipKind == "item" then ihit = it.hit break end end
    if check(ihit and ihit.link and contains(ihit.link, "|Hitem:"), "summary item lines are item rows") then
        local shown
        local orig = GameTooltip.SetHyperlink
        GameTooltip.SetHyperlink = function(_, l) shown = l end
        W.FireScript(ihit, "OnEnter")
        GameTooltip.SetHyperlink = orig
        eq(shown, ihit.link, "hover: the item's own tooltip")
        GameTooltip:Hide()
        local got
        rawset(_G, "HandleModifiedItemClick", function(l) got = l return true end)
        ihit:Click()
        eq(got, ihit.link, "click: the game's modified click (shift: chat link, ctrl: dressing room)")
        rawset(_G, "HandleModifiedItemClick", nil)
        local inserted
        rawset(_G, "IsShiftKeyDown", function() return true end)
        rawset(_G, "ChatEdit_InsertLink", function(l) inserted = l end)
        eq(F.ItemRowClick(ihit.link), "chat", "fallback: shift-click inserts the link")
        eq(inserted, ihit.link, "the link went to chat")
        rawset(_G, "IsShiftKeyDown", function() return false end)
        rawset(_G, "IsControlKeyDown", function() return true end)
        local dressed
        rawset(_G, "DressUpItemLink", function(l) dressed = l end)
        eq(F.ItemRowClick(ihit.link), "dressup", "fallback: ctrl-click opens the dressing room")
        eq(dressed, ihit.link, "dressing room item")
        rawset(_G, "IsControlKeyDown", function() return false end)
        rawset(_G, "ChatEdit_InsertLink", nil)
        rawset(_G, "DressUpItemLink", nil)
    end
    sf.newBtn:Click()
    check(F.IsRunning() and not sf:IsShown(), "Start new: a new session, window closed")
    SlashCmdList.QUESTFOCUS("farm stop")
    sf.closeBtn:Click()
    check(not sf:IsShown(), "Close button")
    QuestFocusDB.noFarmSummary = true
    SlashCmdList.QUESTFOCUS("farm start")
    SlashCmdList.QUESTFOCUS("farm stop")
    check(not sf:IsShown(), "summary window off in Options")
    QuestFocusDB.noFarmSummary = nil
    NS.panel.farmBtn:Click()
    check(F.IsRunning(), "panel button starts a session")
    NS.panel.farmBtn:Click()
    check(not F.IsRunning(), "panel button stops it")

    rawset(_G, "Auctionator", nil)
    W.itemInfo = nil
    W.player.level, W.player.xp, W.money = level, 0, 0
end)

-- 0.8.4: live counters right after the first kill (the boxes showed "-" for the first minute, as if
-- nothing counted), XP even when PLAYER_XP_UPDATE came before / without the chat line, rested XP
-- (part of the gain, ETA from the base pace, pool left), and the summary window's groups.
test("farm session: live counters, rested XP, summary groups", function()
    local F = NS.Farm
    local function rowsText()
        local t = {}
        for _, f in ipairs(W.frames) do
            if f.__parent == NS.panel and f.__kind == "Button" and f:IsShown() and f.text and f.text:GetText() then
                t[#t + 1] = f.text:GetText()
            end
        end
        return table.concat(t, "\n")
    end
    eq(F.ParseRested("Mangy Wolf dies, you gain 250 experience. (+125 exp Rested bonus)"), 125, "rested bonus")
    eq(F.ParseRested("Mangy Wolf dies, you gain 150 experience. (+20 exp group bonus)"), 0, "group bonus is not rested")
    eq(F.ParseRested("Mangy Wolf dies, you gain 125 experience."), 0, "no bonus")
    eq(F.EtaSeconds(1000, 1000, 0), 3600, "ETA without rested")
    eq(F.EtaSeconds(1000, 1000, 300), 2520, "ETA: rested pool covers part")
    eq(F.EtaSeconds(1000, 1000, 5000), 1800, "ETA: rested doubles everything")
    eq(F.EtaSeconds(1000, nil, 0), nil, "no ETA without a pace")

    W.player.xp, W.player.xpMax, W.player.rested = 100, 10000, 3000
    SlashCmdList.QUESTFOCUS("farm start")
    local b = NS.panel.statBoxes
    -- the game sends PLAYER_XP_UPDATE, then the chat line; no clock tick in between
    W.player.xp, W.player.rested = 350, 2875
    W.Fire("PLAYER_XP_UPDATE", "player")
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Mangy Wolf dies, you gain 250 experience. (+125 exp Rested bonus)")
    local txt = rowsText()
    check(contains(txt, "XP gained:|r 250"), "XP row right after the kill")
    check(contains(txt, "Mobs killed:|r 1"), "kill row right after the kill")
    check(contains(txt, "rested 125"), "rested part on the XP row")
    check(contains(txt, "rested left 2,875"), "rested pool left on the To level row")
    eq(b[2].label:GetText(), "XP GAINED", "first minute: the box shows the gain")
    eq(b[2].value:GetText(), "+250", "XP box right after the kill")
    check(contains(NS.panel.sub:GetText(), "1 kills"), "kill count in the sub line")
    -- only the chat line (PLAYER_XP_UPDATE missed / late): XP still counts, once
    W.player.xp = 600
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Kobold Vermin dies, you gain 250 experience. (+125 exp Rested bonus)")
    W.Advance(1, 0.5)
    W.Fire("PLAYER_XP_UPDATE", "player")
    local fd = rawget(NS.CharDB(), "farm")
    eq(fd.xp, 500, "XP from the kill without its own XP event, not counted twice")
    eq(fd.killCount, 2, "two kills")
    -- after a minute: rates; ETA from the base pace with the rested pool
    W.Advance(60, 1)
    local t = F.Totals()
    eq(b[2].label:GetText(), "XP / HOUR", "after a minute: rate")
    eq(t.rested, 250, "rested part")
    check(t.baseH and math.abs(t.baseH - 250 / (t.elapsed / 3600)) < 1, "base pace without rested")
    check(t.eta and math.abs(t.eta - F.EtaSeconds(t.need, t.baseH, 2875)) < 1, "ETA uses the base pace and the pool")

    -- 0.8.7: XP breakdown tooltip: kill XP (base / rested), quests and other, pace (overall, last 5 min),
    -- XP per kill, kills to level, ETA with / without rested, rested pool in kills, level progress
    W.player.xp = 900; W.Fire("PLAYER_XP_UPDATE", "player") -- a quest turn-in: XP without a kill line
    t = F.Totals()
    local s = F.XPStats(t, fd)
    eq(s.killXP, 500, "kill XP from the kill lines")
    eq(s.rested, 250, "rested part of the kill XP")
    eq(s.baseKill, 250, "base kill XP")
    eq(s.other, 300, "quests and other XP")
    eq(s.perKill, 250, "XP per kill")
    eq(s.basePerKill, 125, "base XP per kill")
    eq(s.killsToLevel, math.ceil((9100 - 2875) / 125), "kills to level (rested doubles the first ones)")
    eq(s.poolKills, 23, "rested pool lasts ~23 kills")
    eq(s.cur, 900, "level progress: current")
    check(s.pct and math.abs(s.pct - 9) < 0.01, "level progress %")
    check(s.sessionPct and math.abs(s.sessionPct - 8) < 0.01, "session XP as % of the level")
    check(s.etaRested and s.etaNoRested and s.etaNoRested > s.etaRested, "ETA without rested is longer")
    eq(s.recentH, nil, "last 5 min pace needs 2 minutes of samples")
    W.Advance(150, 5)
    s = F.XPStats(F.Totals(), fd)
    check(s.recentH ~= nil, "last 5 min pace after 2+ minutes")
    W.FireScript(b[2], "OnEnter")
    local xtip = table.concat(GameTooltip.__lines or {}, "\n")
    for _, want in ipairs({ "XP gained", "from kills", "rested bonus", "quests and other", "last 5 minutes",
        "XP per kill", "Kills to level", "Time to level", "without the rested XP", "Rested XP left", "this session", "Pace" }) do
        check(contains(xtip, want), "XP tooltip: " .. want)
    end
    -- tooltip rule (DESIGN.md "Tooltips"): no extra colours on labels, only the time to level highlighted
    check(not contains(xtip, "|cff6fa8ff"), "rested not tinted")
    check(contains(xtip, "Time to level | |cffffd100"), "time to level highlighted")
    GameTooltip:Hide()
    local row1
    for _, f in ipairs(W.frames) do
        if f.__parent == NS.panel and f.__kind == "Button" and f:IsShown() and f.text and contains(f.text:GetText(), "XP gained") then row1 = f end
    end
    if check(row1, "XP row on the panel") then
        W.FireScript(row1, "OnEnter")
        check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Kills to level"), "XP row hover: XP breakdown")
        GameTooltip:Hide()
    end

    SlashCmdList.QUESTFOCUS("farm stop")
    local xhit
    for _, it in ipairs(F.SummaryFrame().items) do
        if it.hit and it.hit:IsShown() and it.hit.tipKind == "xp" then xhit = it.hit break end
    end
    if check(xhit, "summary XP rows are hoverable") then
        W.FireScript(xhit, "OnEnter")
        check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Kills to level"), "summary hover: XP breakdown")
        GameTooltip:Hide()
    end
    local data = F.SummaryData(fd)
    local secs, divs = {}, 0
    for _, e in ipairs(data) do
        if e.sec then secs[#secs + 1] = e.sec end
        if e.div then divs = divs + 1 end
    end
    eq(table.concat(secs, ","), "TIME AND XP,KILLS,PULLS,LOOT,NET,TOTAL AND PER HOUR", "summary groups")
    eq(divs, 5, "dividers between the groups")
    local sum = table.concat(F.SummaryLines(fd), "\n")
    check(contains(sum, "of it rested bonus: 250"), "summary: rested part")
    check(contains(sum, "Rested XP left: 2,875"), "summary: rested pool left")
    local sf = F.SummaryFrame()
    check(sf and sf:IsShown() and sf.newBtn and sf.closeBtn and sf.footLine, "summary window with styled buttons")
    sf.closeBtn:Click()
    W.player.rested, W.player.xp, W.player.xpMax = nil, 0, 1000
end)

-- Farm session per mob and per pull (prot paladin AoE pulls), loot tied to the corpse it came from
-- (loot window source GUIDs, else the last mob killed), consumables (bag count drop = use, AH price,
-- net profit), and the richer summary (window, chat).
test("farm session: per mob, pulls, loot attribution, consumables, net", function()
    local F = NS.Farm
    local function item(id, name) return "|cffffffff|Hitem:" .. id .. "::::::::36:::::::|h[" .. name .. "]|h|r" end
    F.ResetMobCache()
    W.itemInfo = { [2589] = { "Linen Cloth", 13 }, [4306] = { "Silk Cloth", 150 }, [13452] = { "Elixir of the Mongoose", 0 },
        [3928] = { "Superior Healing Potion", 250 } }
    W.items = { [13452] = 5, [3928] = 10 }
    W.player.xp, W.player.xpMax = 0, 100000
    W.player.auras = {}
    local c = NS.CharDB()
    rawset(c, "consumables", nil)
    check(F.ConsAdd(13452), "add the elixir")
    check(F.ConsAdd(3928), "add the potion")
    eq(F.ConsAdd(13452), false, "no duplicates")
    eq(#F.ConsList(), 2, "two consumables, saved per character")
    eq(rawget(c, "consumables")[1], 13452, "in the character DB")
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    QuestFocusDB.buffLearn[13452], QuestFocusDB.buffLearnId[13452] = "Elixir of the Mongoose", 17538

    MerchantFrame:Hide()
    local before = #W.chat
    SlashCmdList.QUESTFOCUS("farm start")
    eq(#W.chat, before, "start: nothing in chat (the missing buff shows on the icon)")
    NS.RebuildBuffBar()
    local b1, b2 = NS.BuffConsButtons[1], NS.BuffConsButtons[2]
    check(NS.BuffAlertFrame:IsShown() and b1 and b1:IsShown(), "consumables row shown in the buff reminder")
    check(F.consStrip == nil, "no icon strip in the farm panel any more")
    if not check(b1 and b2, "an icon per consumable") then return end
    eq(b1:GetAttribute("type1"), "macro", "left click: secure use")
    eq(b1:GetAttribute("macrotext1"), "/use item:13452", "uses the item")
    eq(b1.state, "missing", "elixir buff missing")
    eq(b2.state, "unknown", "the potion's buff is not known")
    eq(#F.PanelLines(F.Totals(), rawget(c, "farm")), 8, "consumables and Net rows")

    -- the elixir is used: one less in the bags, the buff is on
    W.items[13452] = 4
    W.player.auras = { { name = "Elixir of the Mongoose", spellId = 17538, expires = W.time + 3600, duration = 3600 } }
    W.Fire("BAG_UPDATE_DELAYED")
    W.Fire("UNIT_AURA", "player")
    NS.RebuildBuffBar()
    local eb
    for _, x in ipairs(NS.BuffConsButtons) do if x:IsShown() and x.itemId == 13452 then eb = x end end
    check(eb and eb.state == "active", "elixir active")
    check(eb and contains(eb.time:GetText(), "1h"), "time left under the icon")
    eq(NS.BuffConsRowIds()[1], 3928, "the active elixir moved behind the potion")
    -- two potions; a sale at the vendor is not use
    W.items[3928] = 8
    W.Fire("BAG_UPDATE_DELAYED")
    MerchantFrame:Show()
    W.items[3928] = 7
    W.Fire("BAG_UPDATE_DELAYED")
    MerchantFrame:Hide()
    local fd = rawget(c, "farm")
    eq(fd.cons[13452].used, 1, "elixir: 1 used")
    eq(fd.cons[3928].used, 2, "potions: 2 used (the sold one not)")

    -- a pull of 3 Scarlet Defenders (levels from the nameplates), then their loot
    W.units.nameplate1 = { name = "Scarlet Defender", hostile = true, level = 51, guid = "Creature-0-1-2-3-1234-0001" }
    W.units.nameplate2 = { name = "Scarlet Defender", hostile = true, level = 53, guid = "Creature-0-1-2-3-1234-0002" }
    W.Fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    W.Fire("NAME_PLATE_UNIT_ADDED", "nameplate2")
    W.Fire("PLAYER_REGEN_DISABLED")
    W.inCombat = true
    W.Advance(20, 5)
    for _ = 1, 3 do W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Scarlet Defender dies, you gain 1200 experience.") end
    W.inCombat = false
    W.Fire("PLAYER_REGEN_ENABLED")
    W.loot = {
        { name = "Coins", sources = { { "Creature-0-1-2-3-1234-0001", 5000 }, { "Creature-0-1-2-3-1234-0003", 3000 } } },
        { name = "Silk Cloth", link = item(4306, "Silk Cloth"), sources = { { "Creature-0-1-2-3-1234-0002", 2 } } },
    }
    W.Fire("LOOT_OPENED")
    W.Fire("CHAT_MSG_MONEY", "You loot 80 Silver")
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(4306, "Silk Cloth") .. "x2.")
    -- later a Scarlet Sentry alone (no nameplate seen, out of combat), loot from an unknown corpse
    W.Advance(30, 5)
    W.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Scarlet Sentry dies, you gain 1000 experience.")
    W.loot = { { name = "Linen Cloth", link = item(2589, "Linen Cloth"), sources = { "Creature-0-1-2-3-9999-0001" } } }
    W.Fire("LOOT_OPENED")
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(2589, "Linen Cloth") .. ".")
    -- a chest (game object): not a mob's loot
    W.loot = { { name = "Linen Cloth", link = item(2589, "Linen Cloth"), sources = { "GameObject-0-1-2-3-5555-0001" } } }
    W.Fire("LOOT_OPENED")
    W.Fire("CHAT_MSG_LOOT", "You receive loot: " .. item(2589, "Linen Cloth") .. ".")

    local mobs = F.MobStats(fd)
    eq(#mobs, 2, "two mob types")
    local d, s = mobs[1], mobs[2]
    eq(d.name, "Scarlet Defender", "most killed first")
    eq(d.n, 3, "defenders killed")
    eq(d.minL, 51, "lowest level seen") eq(d.maxL, 53, "highest level seen")
    eq(d.xp, 3600, "defender XP") eq(d.avgXP, 1200, "average XP per kill")
    eq(d.money, 8000, "money from both defender corpses")
    eq(d.itemN, 2, "silk from a defender corpse")
    eq(s.name, "Scarlet Sentry", "second mob")
    eq(s.minL, nil, "no level seen for the sentry")
    eq(s.itemN, 1, "loot of an unknown corpse: the last mob killed; a chest: no mob")
    eq(F.MobLabel(d), "Scarlet Defender x3 (51-53)", "mob label")
    eq(F.MobLine(d, true), "avg 1,200 XP | 80s | 2 items (3s)", "mob line (plain)")

    local ps = F.PullStats(fd)
    eq(ps.count, 2, "two pulls")
    eq(ps.biggest.n, 3, "biggest pull")
    eq(ps.avgMobs, 2, "mobs per pull")
    eq(ps.avgXP, 2300, "XP per pull")
    eq(ps.money, 8000, "loot money per pull")
    check(ps.time >= 19 and ps.time <= 21, "time in combat ~20 s, got " .. tostring(ps.time))
    check(ps.xpCombatH and math.abs(ps.xpCombatH - 4600 / (ps.time / 3600)) < 1, "XP per hour in combat")
    check(contains(table.concat(F.PanelLines(F.Totals(), fd), "\n"), "2 pulls, avg 2.0, biggest 3"), "pulls on the kill row")

    -- consumables cost: AH price (Auctionator) for the elixir, vendor price for the potion
    rawset(_G, "Auctionator", { API = { v1 = { GetAuctionPriceByItemID = function(_, id) return ({ [13452] = 3000 })[id] end } } })
    if NS.ItemPriceFlush then NS.ItemPriceFlush() end
    local t = F.Totals(fd)
    eq(t.consCost, 1 * 3000 + 2 * 250, "consumables spent")
    eq(t.cons.list[2].src, "vendor", "no AH price: vendor price")
    eq(t.profit, t.loot - t.consCost, "net = loot value - consumables")
    eq(t.loot, 8000 + t.best, "loot value with an auction addon: AH price")
    eq(t.profitV, 8000 + t.vendor - t.consCost, "net if vendored = gold + vendor value - consumables")
    eq(t.profitAH, 8000 + t.best - t.consCost, "net if sold on the AH")
    -- live panel: a consumables row (uses, cost in red) and a Net row (total first, then /h)
    local pl = F.PanelLines(t, fd)
    check(contains(pl[7], "Consumables:") and contains(pl[7], "3 used") and contains(pl[7], "|cffff4444-35"), "consumables row: uses and cost in red, got " .. tostring(pl[7]))
    check(contains(pl[8], "Net (AH):") and not contains(pl[8], "consumables"), "Net row: the AH net, got " .. tostring(pl[8]))
    check(pl[8]:find("Net %(AH%):|r [^|]") ~= nil, "Net row: the total right after the label")
    F.NetTooltip(UIParent, t)
    local ntip = table.concat(GameTooltip.__lines or {}, "\n")
    for _, want in ipairs({ "Net profit", "Total and per hour", "Net (sell on AH)", "Net (vendor all)", "Consumables used", "Mongoose" }) do
        check(contains(ntip, want), "net tooltip: " .. want)
    end
    GameTooltip:Hide()

    -- reload: everything is in the saved session table
    W.Fire("PLAYER_LOGOUT")
    W.Fire("PLAYER_LOGIN")
    eq(F.MobStats(rawget(c, "farm"))[1].n, 3, "per mob data survives a reload")
    eq(#rawget(c, "farm").pullList, 2, "pulls survive a reload")

    -- stop: summary window, nothing in chat
    before = #W.chat
    SlashCmdList.QUESTFOCUS("farm stop")
    local sum = table.concat(F.SummaryLines(fd), "\n")
    for _, want in ipairs({ "Scarlet Defender x3 (51-53): avg 1,200 XP", "Scarlet Sentry x1: avg 1,000 XP", "PULLS",
        "Pulls: 2", "Biggest pull: 3 mobs", "XP per pull: 2,300", "Time in combat", "XP per hour in combat",
        "CONSUMABLES", "Elixir of the Mongoose]|h|r x1", "Superior Healing Potion]|h|r x2", "Consumables spent", "NET",
        "Loot value (AH)", "Loot value (vendor)", "Net (sell on AH)", "Net (vendor all)" }) do
        check(contains(sum, want), "summary: " .. want)
    end
    local secs = {}
    for _, e in ipairs(F.SummaryData(fd)) do if e.sec then secs[#secs + 1] = e.sec end end
    eq(table.concat(secs, ","), "TIME AND XP,KILLS,PULLS,LOOT,CONSUMABLES,NET,TOTAL AND PER HOUR", "summary groups")
    eq(#W.chat, before, "no chat summary on stop")
    local sf = F.SummaryFrame()
    check(sf.scroll and sf.child, "summary content scrolls")
    local mhit
    for _, it in ipairs(sf.items) do if it.hit and it.hit:IsShown() and it.hit.tipKind == "mob" then mhit = it.hit break end end
    if check(mhit, "mob rows are hoverable") then
        W.FireScript(mhit, "OnEnter")
        local tip = table.concat(GameTooltip.__lines or {}, "\n")
        check(contains(tip, "51-53") and contains(tip, "XP per kill") and contains(tip, "[Silk Cloth]"), "mob tooltip: level, XP, items")
        GameTooltip:Hide()
    end
    sf.closeBtn:Click()

    -- right click on an icon (out of combat) removes it
    SlashCmdList.QUESTFOCUS("farm start")
    NS.RebuildBuffBar()
    b1 = NS.BuffConsButtons[1]
    W.FireScript(b1, "PostClick", "RightButton")
    eq(#F.ConsList(), 1, "right click removed one")
    SlashCmdList.QUESTFOCUS("farm stop")
    F.SummaryFrame():Hide()

    rawset(_G, "Auctionator", nil)
    rawset(c, "consumables", nil)
    QuestFocusDB.buffLearn[13452], QuestFocusDB.buffLearnId[13452] = nil, nil
    W.units.nameplate1, W.units.nameplate2 = nil, nil
    W.loot, W.items, W.itemInfo, W.player.auras = {}, nil, nil, {}
    W.player.xp, W.player.xpMax = 0, 1000
    F.ResetMobCache()
end)

-- Consumable buff learning without the Buffs data: the new long buff that came on right after the use
test("farm session: consumable buff learned on first use", function()
    local F = NS.Farm
    local c = NS.CharDB()
    rawset(c, "consumables", nil)
    W.items = { [9999] = 3 }
    W.player.auras = {}
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    QuestFocusDB.buffLearn[9999], QuestFocusDB.buffLearnId[9999] = nil, nil
    F.ConsAdd(9999)
    SlashCmdList.QUESTFOCUS("farm start")
    eq(F.ConsState(9999), "unknown", "not known before the first use")
    W.items[9999] = 2
    W.player.auras = { { name = "Blessing of Might", spellId = 19740, expires = W.time + 300 - 100, duration = 300 },
        { name = "Well Fed", spellId = 24799, expires = W.time + 900, duration = 900 } }
    W.Fire("BAG_UPDATE_DELAYED")
    W.Fire("UNIT_AURA", "player")
    eq(QuestFocusDB.buffLearn[9999], "Well Fed", "learned the new long buff")
    eq(QuestFocusDB.buffLearnId[9999], 24799, "with its spell ID")
    eq(F.ConsState(9999), "active", "active now")
    eq(rawget(c, "farm").cons[9999].used, 1, "counted as used")
    SlashCmdList.QUESTFOCUS("farm stop")
    F.SummaryFrame():Hide()
    rawset(c, "consumables", nil)
    QuestFocusDB.buffLearn[9999], QuestFocusDB.buffLearnId[9999] = nil, nil
    W.items, W.player.auras = nil, {}
end)

-- Consumables live in the buff reminder (Consumables row): the old farm list is migrated, the row
-- shows while one needs applying (those first, active ones after), the + / toggle list and the hover X
-- edit the list; in combat
-- the reminder (secure buttons) lets go of the panel, so the farm panel can still page / resize.
test("consumables: row in the buff reminder", function()
    local F = NS.Farm
    local c = NS.CharDB()
    rawset(c, "consumables", nil)
    rawset(c, "farmCons", { 9999 })
    W.items = { [9999] = 3 }
    W.player.auras = {}
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    QuestFocusDB.buffLearn[9999], QuestFocusDB.buffLearnId[9999] = "Well Fed", 24799
    eq(F.ConsList()[1], 9999, "old farm consumables list migrated")
    eq(rawget(c, "farmCons"), nil, "old key dropped")
    eq(rawget(c, "consumables")[1], 9999, "kept per character")
    F.RefreshCons(true)
    NS.RebuildBuffBar()
    local alert, b = NS.BuffAlertFrame, NS.BuffConsButtons[1]
    check(alert:IsShown() and b and b:IsShown() and b.itemId == 9999, "row shown without a farm session")
    eq(b:GetAttribute("macrotext1"), "/use item:9999", "secure use")
    eq(b.time:GetText(), "|cffff4444off|r", "missing: red off")
    check(NS.BuffConsAdd and NS.BuffConsAdd:IsShown(), "+ button in the row")
    W.FireScript(NS.BuffConsAdd, "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Add consumable"), "+ tooltip")
    GameTooltip:Hide()
    -- hover X: removes it (a separate, non-secure button)
    W.FireScript(b, "OnEnter")
    check(b.x and b.x:IsShown(), "hover: an X in the corner")
    check(b.x:GetParent() ~= b, "the X is not a child of the secure button")
    GameTooltip:Hide()
    b.x:Click()
    eq(#F.ConsList(), 0, "X removed it")
    NS.RebuildBuffBar()
    check(not b:IsShown(), "no consumables: no row")
    -- toggle list: added ones on top (click = remove), bag items below (click = add)
    local realCC = rawget(_G, "C_Container")
    rawset(_G, "C_Container", { GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
        GetContainerItemID = function(bag, s) return ({ 9999, 8888 })[s] end })
    W.itemClass = { [9999] = 0, [8888] = 0 }
    F.ConsShowPicker(NS.BuffConsAdd or UIParent)
    local pk = F.ConsPicker()
    local function entries()
        local t = {}
        for _, p in ipairs(F.ConsPickButtons) do
            if p.itemId and p:IsShown() then t[#t + 1] = p.itemId .. (p.added and "+" or "") end
        end
        return table.concat(t, ",")
    end
    check(pk:IsShown(), "list opens")
    eq(entries(), "9999,8888", "nothing added: both in the bag section")
    for _, p in ipairs(F.ConsPickButtons) do if p.itemId == 8888 and p:IsShown() then p:Click() break end end
    eq(F.ConsList()[1], 8888, "click a bag item: added")
    eq(entries(), "8888+,9999", "added one on top, marked; still open")
    for _, p in ipairs(F.ConsPickButtons) do if p.itemId == 9999 and p:IsShown() then p:Click() break end end
    eq(entries(), "8888+,9999+", "both added")
    for _, p in ipairs(F.ConsPickButtons) do if p.itemId == 8888 and p.added and p:IsShown() then p:Click() break end end
    eq(table.concat(F.ConsList(), ","), "9999", "click an added one: removed")
    pk:Hide()
    rawset(_G, "C_Container", realCC)
    W.itemClass = nil
    -- order: the ones to apply first, active ones after; all on: the row is gone
    W.itemSub = { [8888] = 2 }
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = "Elixir of Giants", 11405
    F.ConsAdd(8888)
    W.player.auras = { { name = "Well Fed", spellId = 24799, expires = W.time + 1800, duration = 1800 } }
    F.RefreshCons(true)
    NS.RebuildBuffBar()
    eq(table.concat(NS.BuffConsRowIds() or {}, ","), "8888,9999", "missing elixir first, the active food last")
    b = NS.BuffConsButtons[1]
    check(b:IsShown() and b.itemId == 8888 and NS.BuffConsButtons[2].itemId == 9999, "icons in that order")
    check(contains(NS.BuffConsButtons[2].time:GetText(), "30m"), "active: time left under the icon")
    W.player.auras[2] = { name = "Elixir of Giants", spellId = 11405, expires = W.time + 3600, duration = 3600 }
    F.RefreshCons(true)
    eq(NS.BuffConsRowIds(), nil, "all on: no row")
    check(not b:IsShown(), "row hidden")
    W.player.auras = { W.player.auras[2] }
    F.RefreshCons(true)
    check(b:IsShown() and b.itemId == 9999, "the food fell off: row back, food first")
    F.ConsRemove(8888)
    W.player.auras = {}
    F.RefreshCons(true)
    NS.RebuildBuffBar()
    b = NS.BuffConsButtons[1]
    -- the farm panel: no icon strip, the counting rows stay
    SlashCmdList.QUESTFOCUS("farm start")
    check(F.consStrip == nil and F.DrawCons == nil, "no strip in the farm panel")
    check(contains(table.concat(F.PanelLines(F.Totals(), rawget(c, "farm")), "\n"), "Consumables:"), "farm panel: consumables row")
    -- combat: the reminder lets go of the panel (else the panel would be protected)
    W.Fire("PLAYER_REGEN_DISABLED"); W.inCombat = true
    local onPanel = false
    for _, p in ipairs(alert.__pts or {}) do if p[2] == NS.panel then onPanel = true end end
    check(not onPanel and not alert:IsShown(), "combat: reminder hidden, not on the panel")
    F.SetView(false); F.SetView(true) -- paging in combat
    W.inCombat = false; W.Fire("PLAYER_REGEN_ENABLED")
    NS.RebuildBuffBar()
    check(alert:IsShown() and b:IsShown(), "after combat: back")
    -- right click removes it too; an empty list: no row
    W.FireScript(b, "PostClick", "RightButton")
    eq(#F.ConsList(), 0, "right click removed it")
    NS.RebuildBuffBar()
    check(not b:IsShown(), "no consumables: no row")
    SlashCmdList.QUESTFOCUS("farm stop")
    F.SummaryFrame():Hide()
    rawset(c, "consumables", nil)
    QuestFocusDB.buffLearn[9999], QuestFocusDB.buffLearnId[9999] = nil, nil
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = nil, nil
    W.itemSub = nil
    W.items, W.player.auras = nil, {}
end)

-- Summary window: wider default, bottom-right grip resizes it (bounds), the size is saved, the rows
-- reflow to the new width, right click on the grip resets.
test("farm session: summary window resizable", function()
    local F = NS.Farm
    QuestFocusDB.farmSumSize = nil
    SlashCmdList.QUESTFOCUS("farm start")
    SlashCmdList.QUESTFOCUS("farm stop")
    local sf = F.SummaryFrame()
    if not check(sf and sf:IsShown() and sf.grip, "summary shown with a grip") then return end
    eq(sf:GetWidth(), 400, "default width")
    eq(sf.child:GetWidth(), 392, "content fits the width")
    W.FireScript(sf.grip, "OnMouseDown", "LeftButton")
    sf:SetSize(560, 350)
    W.FireScript(sf, "OnSizeChanged", 560, 350)
    eq(sf.child:GetWidth(), 552, "rows reflow while dragging")
    W.FireScript(sf.grip, "OnMouseUp", "LeftButton")
    local s = QuestFocusDB.farmSumSize
    check(s and s.w == 560 and s.h == 350, "size saved")
    W.FireScript(sf.grip, "OnMouseDown", "LeftButton")
    sf:SetSize(5000, 50)
    W.FireScript(sf.grip, "OnMouseUp", "LeftButton")
    s = QuestFocusDB.farmSumSize
    check(s.w == 760 and s.h == 200, "clamped to the bounds")
    sf:Hide()
    QuestFocusDB.farmSumSize = { w = 500, h = 420 }
    F.ShowSummary(rawget(NS.CharDB(), "farm"))
    eq(sf:GetWidth() .. "x" .. sf:GetHeight(), "500x420", "saved size used when it opens")
    local wide = false
    for _, it in ipairs(sf.items) do
        if it.hit and it.hit:GetWidth() == 472 then wide = true end
    end
    check(wide, "row hover areas follow the width")
    W.FireScript(sf.grip, "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Drag to resize"), "grip tooltip")
    GameTooltip:Hide()
    W.FireScript(sf.grip, "OnClick", "RightButton")
    check(QuestFocusDB.farmSumSize == nil, "right click resets the size")
    eq(sf:GetWidth(), 400, "back to the default width")
    sf:Hide()
end)

-- Item cooldown (elixirs share ~5 s, scrolls don't): spiral + seconds on the icon; the missing ones are
-- grouped by kind (elixirs together, scrolls together), not re-sorted by cooldown; a click on a cooling item uses nothing and locks nothing; the 3 s lockout after a
-- use is per item, the other icons stay clickable.
test("consumables: item cooldown spiral, grouped by kind, per-item lockout", function()
    local F = NS.Farm
    local c = NS.CharDB()
    rawset(c, "consumables", nil)
    QuestFocusDB.farmConsGuard = nil
    W.items = { [8888] = 3, [7777] = 3, [6666] = 2 }
    W.itemSub = { [8888] = 2, [7777] = 4, [6666] = 2 }
    W.player.auras = {}
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = "Elixir of Giants", 11405
    QuestFocusDB.buffLearn[6666], QuestFocusDB.buffLearnId[6666] = "Greater Agility", 11334
    F.ConsAdd(8888); F.ConsAdd(7777); F.ConsAdd(6666)
    local CC = rawget(_G, "C_Container")
    local realCD = CC.GetItemCooldown
    local cdUntil = W.time + 5
    CC.GetItemCooldown = function(id)
        if id == 8888 and W.time < cdUntil then return cdUntil - 5, 5, 1 end
        return 0, 0, 1
    end
    F.RefreshCons(true)
    NS.RebuildBuffBar()
    eq(table.concat(NS.BuffConsRowIds() or {}, ","), "8888,6666,7777", "the two elixirs together, then the scroll (no cooldown re-sort)")
    local function B(id)
        for _, x in ipairs(NS.BuffConsButtons) do if x:IsShown() and x.itemId == id then return x end end
    end
    local el, sc = B(8888), B(7777)
    if not check(el and sc, "both icons") then CC.GetItemCooldown = realCD return end
    check(el.cd and el.cd:IsShown(), "cooldown spiral on the elixir")
    check(not sc.cd:IsShown(), "no spiral on the scroll")
    eq(el.time:GetText(), "|cffaaaaaa5s|r", "seconds left under the icon")
    -- a click on the cooling elixir: nothing used, nothing locked, no chat
    local before = #W.chat
    W.FireScript(el, "PreClick", "LeftButton"); W.FireScript(el, "PostClick", "LeftButton")
    check(not el.blocked, "cooling click: no lockout")
    eq(#W.chat, before, "cooling click: nothing in chat")
    -- the scroll is used: only the scroll is locked
    W.FireScript(sc, "PreClick", "LeftButton"); W.FireScript(sc, "PostClick", "LeftButton")
    check(sc.blocked and sc.blockWhy == "used", "the used scroll: locked for a moment")
    F.RefreshCons(true)
    check(not B(8888).blocked, "the elixir is not locked by the scroll's use")
    -- the cooldown ends: the spiral goes, the order stays
    W.Advance(6, 1)
    F.RefreshCons(true)
    NS.RefreshConsRow()
    eq(NS.BuffConsRowIds()[1], 8888, "cooldown over: same order")
    check(not B(8888).cd:IsShown(), "spiral gone")
    eq(B(8888).time:GetText(), "|cffff4444off|r", "missing: red off again")
    CC.GetItemCooldown = realCD
    rawset(c, "consumables", nil)
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = nil, nil
    QuestFocusDB.buffLearn[6666], QuestFocusDB.buffLearnId[6666] = nil, nil
    QuestFocusDB.buffLearn[7777], QuestFocusDB.buffLearnId[7777] = nil, nil
    W.items, W.itemSub, W.player.auras = nil, nil, {}
    NS.RebuildBuffBar()
end)

-- Required level: a listed item above your level is not missing, can't be clicked (grey "Lvl N"), doesn't
-- keep the row up; the toggle list greys such bag items out and won't add them; level up: usable.
test("consumables: required level", function()
    local F = NS.Farm
    local c = NS.CharDB()
    rawset(c, "consumables", nil)
    local lvl = W.player.level
    W.player.level = 20
    W.items = { [5555] = 2, [8888] = 2, [4444] = 1 }
    W.itemSub = { [5555] = 2, [8888] = 2, [4444] = 2 }
    W.itemMinLevel = { [5555] = 30, [4444] = 40 }
    W.player.auras = {}
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    QuestFocusDB.buffLearn[5555], QuestFocusDB.buffLearnId[5555] = "Elixir of Agility", 11328
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = "Elixir of Giants", 11405
    rawset(c, "consumables", { 5555 }) -- e.g. migrated from another character's list
    F.RefreshCons(true)
    NS.RebuildBuffBar()
    eq(NS.BuffConsRowIds(), nil, "only a too-high item: no row")
    F.ConsAdd(8888)
    F.RefreshCons(true)
    NS.RebuildBuffBar()
    eq(table.concat(NS.BuffConsRowIds() or {}, ","), "8888,5555", "the usable one first, the too-high one at the end")
    local hb
    for _, x in ipairs(NS.BuffConsButtons) do if x:IsShown() and x.itemId == 5555 then hb = x end end
    if not check(hb, "too-high icon shown dimmed") then return end
    check(hb.blocked and hb.blockWhy == "level", "not clickable")
    eq(hb:GetAttribute("type1"), nil, "no secure use")
    eq(hb.time:GetText(), "|cff999999Lvl 30|r", "Lvl 30 under the icon")
    W.FireScript(hb, "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Requires level 30"), "tooltip says the level")
    GameTooltip:Hide()
    -- the toggle list: a too-high bag item is greyed out and can't be added
    local CC = rawget(_G, "C_Container")
    local realNum, realId = CC.GetContainerNumSlots, CC.GetContainerItemID
    CC.GetContainerNumSlots = function(bag) return bag == 0 and 1 or 0 end
    CC.GetContainerItemID = function() return 4444 end
    W.itemClass = { [4444] = 0 }
    F.ConsShowPicker(UIParent)
    local p4
    for _, p in ipairs(F.ConsPickButtons) do if p:IsShown() and p.itemId == 4444 then p4 = p end end
    if check(p4 and p4.req == 40, "bag item marked with its level") then
        eq(p4.tex:GetAlpha(), 0.4, "greyed out")
        p4:Click()
        eq(#F.ConsList(), 2, "not added")
    end
    F.ConsPicker():Hide()
    CC.GetContainerNumSlots, CC.GetContainerItemID = realNum, realId
    W.itemClass = nil
    -- level up: the elixir becomes usable (missing, clickable)
    W.player.level = 30
    W.Fire("PLAYER_LEVEL_UP", 30)
    W.Advance(1, 0.5)
    for _, x in ipairs(NS.BuffConsButtons) do if x:IsShown() and x.itemId == 5555 then hb = x end end
    check(not hb.blocked and hb:GetAttribute("type1") == "macro", "after level up: clickable")
    eq(hb.time:GetText(), "|cffff4444off|r", "and missing")
    W.player.level = lvl
    rawset(c, "consumables", nil)
    QuestFocusDB.buffLearn[5555], QuestFocusDB.buffLearnId[5555] = nil, nil
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = nil, nil
    W.items, W.itemSub, W.itemMinLevel, W.player.auras = nil, nil, nil, {}
    NS.RebuildBuffBar()
end)

-- Reuse guard: a consumable icon does not use the item again while its buff has N+ minutes left
-- (Options, default 5, 0 = off), while you eat, or for a few seconds after a click. The secure button
-- loses its "type1" out of combat; the icon is dimmed, a click says why.
test("farm session: consumable reuse guard", function()
    local F = NS.Farm
    local c = NS.CharDB()
    rawset(c, "consumables", nil)
    QuestFocusDB.farmConsGuard = nil
    W.items = { [9999] = 5, [8888] = 2 }
    W.player.auras = {}
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = "Elixir of Giants", 11405
    QuestFocusDB.buffLearn[9999], QuestFocusDB.buffLearnId[9999] = "Well Fed", 24799
    F.ConsAdd(9999)
    F.ConsAdd(8888) -- never on: keeps the row up while the food is guarded
    W.itemSub = { [8888] = 2 } -- an elixir, not food
    local before = #W.chat
    SlashCmdList.QUESTFOCUS("farm start")
    eq(#W.chat, before, "start: nothing in chat")
    NS.RebuildBuffBar()
    local function B()
        for _, x in ipairs(NS.BuffConsButtons) do if x:IsShown() and x.itemId == 9999 then return x end end
    end
    local b = B()
    if not check(b and b.itemId == 9999, "food icon") then return end
    eq(F.ConsGuardMin(), 5, "default: 5 minutes")
    local function refresh() F.ConsReadAuras(); F.RefreshCons(); NS.RebuildBuffBar(); b = B() or b end
    refresh()
    eq(b:GetAttribute("type1"), "macro", "buff missing: a click uses it")
    W.player.auras = { { name = "Well Fed", spellId = 24799, expires = W.time + 1800, duration = 1800 } }
    refresh()
    check(b.blocked, "Well Fed for 30 min: blocked")
    eq(b:GetAttribute("type1"), nil, "blocked: the secure click does nothing")
    eq(b.icon:GetAlpha(), 0.45, "blocked icon is dimmed")
    before = #W.chat
    W.FireScript(b, "PostClick", "LeftButton")
    check(contains(table.concat(W.chat, "\n", before + 1), "still active (30m left)"), "a click says why")
    W.FireScript(b, "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Still active for more than 5 min"), "tooltip says why")
    GameTooltip:Hide()
    W.player.auras = { { name = "Well Fed", spellId = 24799, expires = W.time + 200, duration = 1800 } }
    refresh()
    check(not b.blocked and b:GetAttribute("type1") == "macro", "under 5 min left: usable again")
    eq(b.icon:GetAlpha(), 1, "full icon again")
    W.player.auras = { { name = "Food", spellId = 433, expires = W.time + 20, duration = 30 } }
    refresh()
    check(b.blocked and b.blockWhy == "eating", "eating: no second food")
    W.player.auras = {}
    refresh()
    check(not b.blocked, "done eating, no buff: usable")
    W.FireScript(b, "PostClick", "LeftButton")
    check(b.blocked and b.blockWhy == "used" and b:GetAttribute("type1") == nil, "right after a use: blocked for a moment")
    W.Advance(4, 1)
    refresh()
    check(not b.blocked and b:GetAttribute("type1") == "macro", "a few seconds later: usable")
    QuestFocusDB.farmConsGuard = 0
    W.player.auras = { { name = "Well Fed", spellId = 24799, expires = W.time + 1800, duration = 1800 } }
    refresh()
    check(not b.blocked and b:GetAttribute("type1") == "macro", "guard off (0): always usable")
    -- in combat the attributes stay as they were; after combat they follow the buff
    QuestFocusDB.farmConsGuard = 5
    W.Fire("PLAYER_REGEN_DISABLED"); W.inCombat = true
    F.RefreshCons()
    eq(b:GetAttribute("type1"), "macro", "no attribute change in combat")
    W.inCombat = false; W.Fire("PLAYER_REGEN_ENABLED")
    refresh()
    check(b.blocked and b:GetAttribute("type1") == nil, "after combat: blocked")
    SlashCmdList.QUESTFOCUS("farm stop")
    F.SummaryFrame():Hide()
    rawset(c, "consumables", nil)
    QuestFocusDB.farmConsGuard = nil
    QuestFocusDB.buffLearn[9999], QuestFocusDB.buffLearnId[9999] = nil, nil
    QuestFocusDB.buffLearn[8888], QuestFocusDB.buffLearnId[8888] = nil, nil
    W.itemSub = nil
    W.items, W.player.auras = nil, {}
end)

-- Pause button in the farm view's title row (same as /ak farm pause | resume): Pause <-> Resume, the
-- time box says PAUSED and the timer stands; gone in quest mode / after stop.
test("farm session: pause button", function()
    local F = NS.Farm
    SlashCmdList.QUESTFOCUS("farm start")
    local b = F.pauseBtn
    if not check(b and b:IsShown(), "pause button shown in the farm view") then return end
    check(b.bar1:IsShown() and b.bar2:IsShown() and not b.play:IsShown(), "pause icon (two bars), no text")
    eq(b.state, "pause", "button state: pause")
    local bw, bh = b:GetSize()
    eq(bw .. "x" .. bh, "18x18", "same size as the arrows")
    W.Advance(5, 1)
    b:Click()
    check(F.IsPaused(), "click pauses")
    check(b.play:IsShown() and not b.bar1:IsShown(), "play icon while paused")
    eq(NS.panel.statBoxes[1].label:GetText(), "PAUSED", "time box says PAUSED")
    check(contains(NS.panel.sub:GetText(), "Paused"), "sub line says Paused")
    check(contains(NS.panel.footer:GetText(), "play button"), "footer tells how to resume")
    local e0 = F.Totals().elapsed
    W.Advance(10, 1)
    eq(F.Totals().elapsed, e0, "timer stands while paused")
    W.FireScript(b, "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "/ak farm resume"), "tooltip names the command")
    GameTooltip:Hide()
    b:Click()
    check(not F.IsPaused(), "click resumes")
    check(b.bar1:IsShown() and not b.play:IsShown(), "pause icon again")
    eq(NS.panel.statBoxes[1].label:GetText(), "TIME", "time box label back")
    W.Advance(3, 1)
    check(F.Totals().elapsed > e0, "timer runs again")
    SlashCmdList.QUESTFOCUS("farm pause")
    eq(b.state, "resume", "/ak farm pause updates the button")
    SlashCmdList.QUESTFOCUS("farm resume")
    SlashCmdList.QUESTFOCUS("farm stop")
    local sf = F.SummaryFrame()
    if sf then sf:Hide() end
    check(not b:IsShown(), "no pause button after stop")
end)

-- Logout pauses a running session (offline time doesn't count); a /reload (login within RELOAD_GAP)
-- resumes it, a real logout leaves it paused with a chat note. Subtitle: "Active x · started hh:mm".
test("farm session: logout auto-pause, reload resume, subtitle", function()
    local F = NS.Farm
    local function DB_farm() return NS.CharDB().farm end
    local realTime, clock = time, 50000
    time = function() return clock end
    SlashCmdList.QUESTFOCUS("farm start")
    W.Advance(5, 1)
    local sub = NS.panel.sub:GetText()
    check(contains(sub, "Active ") and contains(sub, "started "), "running subtitle: active time and start")
    check(not contains(sub, "Running since"), "no 'Running since'")
    -- /reload: logout + login within a few seconds -> keeps running
    W.Fire("PLAYER_LOGOUT")
    check(F.IsPaused() and DB_farm().autoPaused, "logout auto-pauses")
    clock = clock + 5
    W.Fire("PLAYER_LOGIN")
    check(F.IsRunning() and not F.IsPaused(), "reload: session continues")
    check(not DB_farm().autoPaused and not DB_farm().logoutAt, "reload: flags cleared")
    -- real logout: an hour later -> stays paused, chat note, subtitle says logged out
    W.Fire("PLAYER_LOGOUT")
    local e0 = F.Totals().elapsed
    clock = clock + 3600
    W.chat = {}
    W.Fire("PLAYER_LOGIN")
    local printed = W.chat
    check(F.IsPaused(), "logout: stays paused after login")
    if printed then check(contains(table.concat(printed, "\n"), "you logged out"), "chat note at login") end
    W.Advance(10, 1)
    eq(F.Totals().elapsed, e0, "offline / paused time not counted")
    NS.Panel_Update()
    check(contains(NS.panel.sub:GetText(), "Paused (logged out)"), "subtitle: Paused (logged out)")
    eq(NS.panel.statBoxes[1].label:GetText(), "PAUSED", "time box says PAUSED")
    SlashCmdList.QUESTFOCUS("farm resume")
    check(not F.IsPaused() and not DB_farm().autoPaused, "resume clears the auto-pause")
    -- a manual pause is not resumed by a reload
    SlashCmdList.QUESTFOCUS("farm pause")
    W.Fire("PLAYER_LOGOUT"); clock = clock + 3; W.Fire("PLAYER_LOGIN")
    check(F.IsPaused(), "manual pause survives a reload")
    check(not contains(NS.panel.sub:GetText(), "logged out"), "manual pause: plain 'Paused'")
    SlashCmdList.QUESTFOCUS("farm stop")
    local sf = F.SummaryFrame()
    if sf then sf:Hide() end
    time = realTime
end)

-- Stop button next to the pause button: same size, ends the session through F.Stop (chat summary +
-- summary window), works while paused too; hidden without a session.
test("farm session: stop button", function()
    local F = NS.Farm
    SlashCmdList.QUESTFOCUS("farm start")
    local s, p = F.stopBtn, F.pauseBtn
    if not check(s and s:IsShown(), "stop button shown in the farm view") then return end
    local sw, sh = s:GetSize()
    eq(sw .. "x" .. sh, "18x18", "same size as the pause button")
    check(contains(NS.panel.footer:GetText(), "stop button"), "footer names the stop button")
    W.FireScript(s, "OnEnter")
    check(contains(table.concat(GameTooltip.__lines or {}, "\n"), "Stop farm session"), "stop tooltip")
    GameTooltip:Hide()
    W.Advance(5, 1)
    p:Click()
    check(F.IsPaused() and s:IsShown(), "stop button stays while paused")
    s:Click()
    check(not F.IsRunning(), "click stops the session")
    local sf = F.SummaryFrame()
    check(sf and sf:IsShown(), "summary window opens")
    if sf then sf:Hide() end
    check(not s:IsShown() and not p:IsShown(), "no stop / pause button after stop")
end)

-- 0.7.8: the farm session is a pseudo-quest on the panel: the first stop of the route while it runs,
-- next arrow to the quests, back arrow to the farm session, a quest click leaves the farm view.

test("farm session: pseudo-quest on the route and the arrows", function()
    local F = NS.Farm
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    SlashCmdList.QUESTFOCUS("farm start")
    check(F.Viewing(), "start shows the farm session")
    eq(NS.state.questId, 100, "the focused quest stays (macro keeps working)")
    check(NS.panel.farmBtn.glow and NS.panel.farmBtn.glow:IsShown(), "clock button glows while running")
    check(NS.panel.farmBtn.stop and NS.panel.farmBtn.stop:IsShown(), "stop mark on the clock button")
    -- farm view: the route lists the focused quest too, no farm row
    NS.PrepareTurnInRoute()
    local route = NS.TurnInRouteList()
    check(#route > 0 and not route[1].farm, "farm view: no farm row on the route")
    local has100 = false
    for _, s in ipairs(route) do if s.qid == 100 then has100 = true end end
    check(has100, "farm view: the focused quest is on the route")
    check(NS.panel.prevBtn:IsShown() and NS.panel.nextBtn:IsShown(), "arrows shown in farm view")
    -- next arrow: back to the focused quest
    NS.NextQuest()
    check(not F.Viewing(), "next arrow leaves the farm view")
    check(F.IsRunning(), "the session keeps running")
    eq(NS.state.questId, 100, "next arrow shows the focused quest")
    -- quest view: the farm session is the first route stop
    NS.PrepareTurnInRoute()
    route = NS.TurnInRouteList()
    check(route[1] and route[1].farm, "quest view: farm session first on the route")
    for i = 2, #route do check(not route[i].farm and route[i].qid ~= 100, "route " .. i .. " is another quest") end
    for _, s in ipairs(NS.QuestNavRoute()) do check(not s.farm, "the next arrow's route has no farm stop") end
    check(contains(F.RouteText(1), "Farm session"), "farm route row text")
    -- back arrow: to the farm session
    check(NS.HasQuestHistory(), "back arrow enabled")
    NS.PrevQuest()
    check(F.Viewing(), "back arrow brings the farm session back")
    eq(NS.state.questId, 100, "quest focus unchanged")
    -- next twice: the quest, then the next route stop; back twice: the quest, the farm session
    NS.NextQuest()
    NS.NextQuest()
    local second = NS.state.questId
    check(second and second ~= 100, "second next goes to another quest")
    NS.PrevQuest()
    eq(NS.state.questId, 100, "back: the quest before")
    NS.PrevQuest()
    check(F.Viewing(), "back again: the farm session")
    -- a quest click leaves the farm view; an automatic selection does not
    NS.SelectQuest(101, "Wolves Across the Border", false, true)
    check(not F.Viewing(), "clicking a quest leaves the farm view")
    F.SetView(true)
    check(F.Viewing(), "the farm route row (F.SetView) brings it back")
    W.Advance(1)
    NS.SelectQuest(102, "Investigate Echo Ridge", false, false)
    check(F.Viewing(), "an automatic selection does not leave the farm view")
    -- stop: the back arrow no longer offers the farm session
    SlashCmdList.QUESTFOCUS("farm stop")
    local sf = F.SummaryFrame()
    if sf then sf:Hide() end
    check(not NS.panel.farmBtn.glow:IsShown(), "no glow after stop")
    if NS.HasQuestHistory() then NS.PrevQuest() end
    check(not F.Viewing(), "no farm view after stop")end)

test("style helpers (NS.Style, DESIGN.md)", function()
    local S = NS.Style
    if not check(S, "NS.Style exists") then return end
    eq(S.GOLD[1] .. "," .. S.GOLD[2] .. "," .. S.GOLD[3], "0.95,0.78,0.4", "gold")
    local f = S.Box("AdventurersKitStyleTestBox", 250, 60, "TEST")
    check(f.accent and f.header and f.close, "box has accent, header, close")
    S.Backdrop(f, "window")
    local b = S.FlatButton(f, "x", 90, 18)
    check(b.text and b.bg, "flat button")
    local seg = S.Segmented(f, { { "a", "A" }, { "b", "B" } })
    seg:Select("b")
    eq(seg.value, "b", "segmented select")
    check(S.Divider(f) and S.ClearButton(f) and S.ArrowButton(f, "next") and S.RowHighlight(b)
        and S.ResizeGrip(f) and S.Section(f, "S") and S.IconButton(f, "Interface\\Icons\\INV_Misc_Gear_01", "t", "d"),
        "other helpers")
    S.Draggable(f, "styleTestPos")
    check(not S.RestorePos(f, "styleTestPos"), "no saved position yet")
    -- dialog buttons: primary / secondary, equal-width row
    local p = S.ActionButton(f, "Yes", "primary")
    local s = S.ActionButton(f, "No")
    eq(p.kind .. "/" .. s.kind, "primary/secondary", "action button kinds")
    check(p.blizz and s.blizz, "dialog buttons are Blizzard panel buttons")
    -- text buttons: Blizzard UIPanelButtonTemplate, standard heights, compact fonts, fit + icon
    local n = S.Button(f, "Start new", 120)
    eq(n.__template, "UIPanelButtonTemplate", "S.Button uses the Blizzard template")
    -- 1.16 client: three-slice template without NormalTexture must still count as the Blizzard button
    check(n:GetNormalTexture() == nil and n.Left and n.Middle and n.Right, "stub template is three-slice")
    eq(n.blizz, true, "three-slice template accepted (no flat fallback)")
    eq(S.HasBlizzButton(), true, "template detected once, not cached as missing")
    eq(n.text, n.Text, "label is the template's own Text")
    eq(n:GetHeight(), S.BTN_H, "normal height 22")
    check(n.text, "label FontString in b.text")
    local c = S.Button(f, "From bank", 66, S.BTN_H_SMALL)
    eq(c:GetHeight(), 18, "compact height 18")
    local fit = S.Button(f, "Directions", nil, S.BTN_H_SMALL, { icon = "Interface\\Icons\\INV_Misc_Gear_01", fit = true })
    check(fit.icon, "icon before the text")
    local w1 = fit:GetWidth()
    fit:SetText("Directions to somewhere far")
    check(fit:GetWidth() > w1, "fit: width follows the text")
    c:Disable()
    check(not c:IsEnabled(), "disable works")
    eq(NS.FlatButton(f, "x", 90).blizz, true, "NS.FlatButton is S.Button")
    local w = S.ButtonRow(f, { p, s }, nil, -30, 6)
    eq(w, math.floor((250 - 24 - 6) / 2), "button row: equal widths inside 12px padding")
    eq(p:GetWidth(), s:GetWidth(), "both buttons the same width")
end)

test("ping ask dialog: big question, equal Yes / No, equal mode row", function()
    local f = NS.PingAskFrame
    if not check(f, "ping ask frame exported") then return end
    QuestFocusDB.pingMode = "on"
    NS.ShowPingAsk()
    check(f:IsShown(), "shown")
    eq(f.yes.kind .. "/" .. f.no.kind, "primary/secondary", "Ping = primary, No ping = secondary")
    eq(f.yes:GetWidth(), f.no:GetWidth(), "Yes / No equal width")
    eq(f.yes:GetWidth(), math.floor((300 - 24 - 6) / 2), "Yes / No fill the width")
    eq(#f.seg.buttons, 3, "three mode buttons")
    for _, m in ipairs(f.seg.buttons) do eq(m:GetWidth(), f.seg.buttons[1]:GetWidth(), "mode buttons equal width") end
    eq(f.seg.value, "on", "current mode selected")
    f:Hide()
    QuestFocusDB.pingMode = nil
end)

test("events and timers smoke", function()
    local events = {
        { "QUEST_ACCEPTED", 5, 104 }, { "QUEST_LOG_UPDATE" }, { "UNIT_QUEST_LOG_CHANGED", "player" },
        { "BAG_UPDATE", 0 }, { "BAG_UPDATE_DELAYED" }, { "UNIT_AURA", "player" }, { "PLAYER_TARGET_CHANGED" },
        { "PLAYER_REGEN_DISABLED" }, { "PLAYER_REGEN_ENABLED" }, { "ZONE_CHANGED_NEW_AREA" }, { "ZONE_CHANGED" },
        { "PLAYER_UPDATE_RESTING" }, { "GROUP_ROSTER_UPDATE" }, { "MERCHANT_SHOW" }, { "MERCHANT_CLOSED" },
        { "PLAYER_LEVEL_UP", 21 }, { "CVAR_UPDATE", "nameplateShowEnemies", "1" }, { "UPDATE_MOUSEOVER_UNIT" },
        { "GOSSIP_SHOW" }, { "GOSSIP_CLOSED" }, { "TAXIMAP_OPENED" }, { "PLAYER_CONTROL_LOST" }, { "PLAYER_CONTROL_GAINED" },
        { "NAME_PLATE_UNIT_ADDED", "nameplate1" }, { "NAME_PLATE_UNIT_REMOVED", "nameplate1" },
        { "PLAYER_EQUIPMENT_CHANGED", 16 }, { "UNIT_INVENTORY_CHANGED", "player" }, { "GET_ITEM_INFO_RECEIVED", 6948, true },
        { "SPELLS_CHANGED" }, { "MINIMAP_UPDATE_TRACKING" }, { "PLAYER_DEAD" }, { "PLAYER_ALIVE" }, { "PLAYER_UNGHOST" },
        { "UPDATE_BINDINGS" }, { "QUEST_DETAIL" }, { "QUEST_COMPLETE" }, { "QUEST_FINISHED" }, { "UI_INFO_MESSAGE", 0, "x" },
        { "CHAT_MSG_SYSTEM", "You are now in a group." }, { "PLAYER_XP_UPDATE", "player" }, { "HEARTHSTONE_BOUND" },
    }
    for _, e in ipairs(events) do W.Fire(unpack(e)) end
    W.Advance(30, 1)
end)

test("slash commands", function()
    for _, cmd in ipairs({ "help", "", "", "debug", "notes", "options", "city", "dungeon", "dungeon", "zone", "zone",
        "next", "all", "mark", "unmark", "arrow", "arrow", "chat", "chat", "clear", "selftest" }) do
        W.safecall("/ak " .. cmd, SlashCmdList.QUESTFOCUS, cmd)
    end
    local sawSummary = false
    for _, l in ipairs(W.chat) do if contains(l, "Self test:") then sawSummary = true end end
    check(sawSummary, "/ak selftest printed a summary")
    W.Advance(5)
end)

test("debug: ring buffer (last N lines, repeats folded)", function()
    local R = NS.DebugRing
    check(R ~= nil, "NS.DebugRing exported")
    if not R then return end
    local r = R.new(3)
    eq(#r:list(), 0, "empty ring")
    r:push("10:00:00", "a")
    r:push("10:00:01", "b")
    eq(#r:list(), 2, "two lines")
    eq(r:list()[1].msg, "a", "oldest first")
    r:push("10:00:02", "c")
    r:push("10:00:03", "d")
    local l = r:list()
    eq(#l, 3, "capped at 3")
    eq(l[1].msg, "b", "the oldest dropped out")
    eq(l[3].msg, "d", "newest last")
    r:push("10:00:04", "d")
    r:push("10:00:05", "d")
    l = r:list()
    eq(#l, 3, "repeats do not take new lines")
    eq(l[3].rep, 3, "repeat count")
    eq(l[3].time, "10:00:05", "repeat updates the time")
    for i = 1, 10 do r:push("t", "x" .. i) end
    l = r:list()
    eq(l[1].msg, "x8", "wraps around many times") eq(l[3].msg, "x10", "newest after wrapping")
    r:clear()
    eq(#r:list(), 0, "cleared")
end)

test("debug: section registry, keys, snapshots", function()
    local want = { "general", "target", "marker", "route", "quest", "city", "escort", "buffs", "bags", "farm", "ah", "zone" }
    eq(#NS.DEBUG_SECTIONS, #want, "section count")
    for i, k in ipairs(want) do
        local s = NS.DEBUG_SECTIONS[i]
        eq(s and s.key, k, "section " .. i)
        check(NS.DebugSection(k) == s, "DebugSection(" .. k .. ")")
        check(s and type(s.title) == "string" and s.title ~= "", k .. ": has a title")
        check(s and #s.snapshots > 0, k .. ": has a snapshot")
        local lines = NS.DebugSnapshotLines(k)
        for _, line in ipairs(lines) do
            check(not contains(line, "snapshot error"), k .. ": " .. line)
        end
        local text = NS.DebugText(k)
        check(contains(text, "Adventurer's Kit v" .. NS.Version()), k .. ": header has the version")
        check(contains(text, "== " .. s.title .. " [" .. k .. "] =="), k .. ": header has the section name")
        check(not contains(text, "|c") and not contains(text, "|r"), k .. ": copy text has no colour codes")
    end
    eq(NS.DebugKey("Targeting"), "target", "alias targeting") eq(NS.DebugKey("AH"), "ah", "key is case-insensitive")
    eq(NS.DebugKey("nope"), nil, "unknown key")
    check(contains(NS.DebugKeyList(), "general, target, marker"), "key list for the help")
    check(contains(NS.DebugText("target"), "Wanted mobs:"), "targeting section = the old /ak debug content")
    local all = NS.DebugTextAll()
    if verbose then out("\n" .. all .. "\n") end
    for _, k in ipairs(want) do check(contains(all, "[" .. k .. "] =="), "Copy all has " .. k) end
end)

test("debug: toggle guard (off = nothing logged), saved account-wide", function()
    QuestFocusDB.debugLog = nil
    NS.DebugClear("target")
    eq(NS.DebugOn("target"), false, "off by default")
    local formatted = false
    local probe = setmetatable({}, { __tostring = function() formatted = true return "probe" end })
    NS.Debug("target", "should not appear %s", probe)
    eq(NS.DebugCount("target"), 0, "off: nothing in the buffer")
    check(not formatted, "off: arguments are not even formatted")
    NS.SetDebugOn("target", true)
    eq(QuestFocusDB.debugLog.target, true, "switch saved in QuestFocusDB.debugLog")
    NS.Debug("target", "pick %s -> %s", "nameplate1", nil)
    NS.Debug("target", "bad format %d", "x") -- a hibas formatum nem dob hibat
    eq(NS.DebugCount("target"), 2, "on: logged")
    check(contains(NS.DebugLogLines("target")[1], "pick nameplate1 -> nil"), "formatted line")
    check(NS.DebugLogLines("target")[1]:match("^%[%d%d:%d%d:%d%d%]") ~= nil, "timestamp")
    -- egy valodi dontes: a macro ujraepul es a naplo megmondja, miert
    W.Advance(1)
    NS.SelectQuest(100, "Kobold Camp Cleanup", false, true)
    NS.state.lastBody = nil
    NS.C.UpdateMacro()
    check(contains(table.concat(NS.DebugLogLines("target"), "\n"), "macro rebuilt"), "macro rebuild logged")
    check(contains(NS.DebugText("target"), "-- log (on,"), "copy text has the log")
    for _, k in ipairs({ "marker", "quest", "zone", "city", "farm", "ah", "route" }) do NS.SetDebugOn(k, true) end
    NS.C.MarkObjective(nil)
    check(NS.DebugCount("marker") > 0, "marker decision logged")
    NS.SetDebugOn("target", false)
    eq(QuestFocusDB.debugLog.target, nil, "switch off removes the key")
    local n = NS.DebugCount("target")
    NS.C.UpdateMacro()
    NS.Debug("target", "x")
    eq(NS.DebugCount("target"), n, "off again: nothing new")
    QuestFocusDB.debugLog = nil
end)

test("debug: slash commands and the copy window", function()
    QuestFocusDB.debugLog = nil
    eq(NS.DebugAllOn(), false, "all off at start")
    NS.SetDebugAll(true)
    eq(NS.DebugAllOn(), true, "Enable all turns every section on")
    for _, s in ipairs(NS.DEBUG_SECTIONS) do eq(QuestFocusDB.debugLog[s.key], true, "enabled: " .. s.key) end
    NS.SetDebugAll(false)
    eq(next(QuestFocusDB.debugLog), nil, "Disable all clears every switch")
    W.safecall("/ak debug all on", SlashCmdList.QUESTFOCUS, "debug all on")
    eq(NS.DebugAllOn(), true, "/ak debug all on")
    W.safecall("/ak debug all off", SlashCmdList.QUESTFOCUS, "debug all off")
    eq(NS.DebugAllOn(), false, "/ak debug all off")
    for _, cmd in ipairs({ "debug list", "debug target", "debug farm on", "debug farm", "debug farm clear", "debug farm off",
        "debug nope", "copy", "copy ah", "copy all", "copy nope", "farm", "farm" }) do
        W.safecall("/ak " .. cmd, SlashCmdList.QUESTFOCUS, cmd)
    end
    local f = rawget(_G, "QuestFocusCopyFrame")
    check(f ~= nil and f:IsShown(), "copy window shown")
    local sawList = false
    for _, l in ipairs(W.chat) do if contains(l, "Debug sections: general, target") then sawList = true end end
    check(sawList, "/ak debug list prints the section keys")
    if f then f:Hide() end
    QuestFocusDB.debugLog = nil
end)

test("in-game self test logic (fake world)", function()
    local pass, total, fails = NS.SelfTest()
    check(total >= 6, "self test has its checks")
    for _, f in ipairs(fails) do
        check(false, "self test failed: " .. f.name .. ": " .. tostring(f.details[1]))
    end
end)

test("tooltips (OnEnter / OnLeave on every visible frame)", function()
    for _, f in ipairs(W.frames) do
        if f.__scripts.OnEnter and f:IsVisible() then W.FireScript(f, "OnEnter") end
        if f.__scripts.OnLeave then W.FireScript(f, "OnLeave") end
    end
end)

test("locale: every L[\"...\"] key has a value", function()
    local seen = {}
    local function specs(s)
        local t = {}
        for x in s:gsub("%%%%", ""):gmatch("%%[%-+ #0]*%d*%.?%d*([sdifxXcgq])") do t[#t + 1] = x end
        return table.concat(t)
    end
    for _, path in ipairs(sourceFiles) do
        local f = io.open(path, "rb")
        local src = f:read("*a")
        f:close()
        local pos = 1
        while true do
            local s, e = src:find('L%["', pos)
            if not s then break end
            local i = e + 1
            while i <= #src do
                local c = src:sub(i, i)
                if c == "\\" then i = i + 2
                elseif c == '"' then break
                else i = i + 1 end
            end
            local lit = src:sub(e, i)
            pos = i + 1
            local fn = loadstring("return " .. lit)
            local ok, key = pcall(fn or function() end)
            if ok and type(key) == "string" and not seen[key] then
                seen[key] = true
                local v = NS.L[key]
                check(type(v) == "string" and v ~= "", "no value for L[" .. lit .. "]")
                if type(v) == "string" then
                    check(specs(v) == specs(key), "format specifiers differ for L[" .. lit .. "]")
                end
            end
        end
    end
    local n = 0
    for _ in pairs(seen) do n = n + 1 end
    check(n > 100, "found the locale keys (" .. n .. ")")
end)

-- 0.7.10: auction house "Quest items" tab (Planner\AuctionQuest.lua): what is still needed,
-- the cheapest set of auctions, and the one-auction-per-click buy flow that never goes over the
-- confirmed price.
test("AH quest items: price math", function()
    local A = NS.AHQ
    eq(A.FormatCoins(10203), "1g 2s 3c", "coins")
    eq(A.FormatCoins(500), "5s", "silver only")
    eq(A.FormatCoins(0), "0c", "zero")
    local ls = {
        { count = 5, buyout = 500 },                    -- 100 / unit
        { count = 2, buyout = 150 },                    -- 75
        { count = 2, buyout = 170 },                    -- 85
        { count = 1, buyout = 50, owner = "Tester" },   -- own auction: never
        { count = 3, buyout = 0 },                      -- bid only: never
    }
    local p = A.Plan(ls, 4, "Tester")
    eq(p.cost, 320, "4 needed: 2 + 2 is cheaper than the stack of 5")
    eq(p.covered, 4, "covered")
    eq(#p.picks, 2, "two auctions")
    eq(p.lowestUnit, 75, "lowest unit price")
    eq(p.maxUnit, 85, "highest unit price in the plan")
    p = A.Plan(ls, 1, "Tester")
    eq(p.cost, 150, "1 needed: the cheapest whole auction")
    p = A.Plan(ls, 5, "Tester")
    eq(p.cost, 500, "5 needed: the stack of 5 (500) beats 2+2+5")
    p = A.Plan(ls, 20, "Tester")
    check(p.partial, "not enough on the AH: partial")
    eq(p.covered, 9, "partial: everything there is")
    eq(p.available, 9, "available")
    eq(A.Plan(ls, 0, "Tester"), nil, "nothing needed")
    eq(A.Plan({ { count = 1, buyout = 0 } }, 2), nil, "no buyout auctions")
    -- buying: the cheapest that still fits the confirmed price
    local st = { maxUnit = 85, spent = 0, cap = 320 }
    eq(A.PickNext(ls, st, "Tester").buyout, 150, "next: cheapest")
    st.spent = 200
    eq(A.PickNext(ls, st, "Tester"), nil, "over the confirmed total: nothing")
    eq(A.PickNext({ { count = 2, buyout = 400 } }, { maxUnit = 85, spent = 0, cap = 1000 }), nil,
        "dearer per unit than confirmed: nothing")
end)

test("AH quest items: needed items, scan, buy one auction per click", function()
    local A = NS.AHQ
    Q.Quest({ id = 104, name = "Cloth for the Poor", finisher = 900, starter = 900, objectives = {
        { Type = "item", Id = 2589, Description = "Linen Cloth", Needed = 6, Collected = 1 },
        { Type = "item", Id = 2592, Description = "Wool Cloth", Needed = 1, Collected = 0 },
        { Type = "item", Id = 5000, Description = "Quest Thing", Needed = 1, Collected = 0 },
        { Type = "item", Id = 5001, Description = "BoP Thing", Needed = 1, Collected = 0 },
    } })
    Q.SetLog({ { qid = 100 }, { qid = 104 } })
    W.itemInfo = { [2589] = { "Linen Cloth", 13 }, [2592] = { "Wool Cloth", 33 },
        [5000] = { "Quest Thing", 0, 4 }, [5001] = { "BoP Thing", 0, 1 } }
    W.items = { [2589] = 2 }
    local items = A.NeededItems()
    eq(#items, 2, "quest-only and BoP items left out")
    eq(items[1].name, "Linen Cloth", "first item")
    eq(items[1].need, 4, "needed 6, have max(collected 1, bags 2) = 2")
    eq(items[1].quest, "Cloth for the Poor", "quest name")
    eq(items[2].need, 1, "wool")

    W.ahAll = {
        { name = "Linen Cloth", count = 5, buyout = 500, owner = "Bob", itemId = 2589 },
        { name = "Linen Cloth", count = 2, buyout = 150, owner = "Bob", itemId = 2589 },
        { name = "Linen Cloth", count = 2, buyout = 170, owner = "Ann", itemId = 2589 },
        { name = "Wool Cloth", count = 20, buyout = 2000, owner = "Bob", itemId = 2592 },
        { name = "Wool Cloth", count = 1, buyout = 300, owner = "Ann", itemId = 2592 },
    }
    W.ahQueries, W.ahBids, W.money = {}, {}, 100000
    W.Fire("AUCTION_HOUSE_SHOW")
    check(A.tab and A.tab:IsShown(), "tab shown at the AH")
    A.tab:Click()
    check(A.frame:IsShown(), "panel opens from the tab")
    for _ = 1, 4 do
        W.Advance(0.5)
        W.Fire("AUCTION_ITEM_LIST_UPDATE")
    end
    eq(#W.ahQueries, 2, "one query per item")
    eq(W.ahQueries[1].text, "Linen Cloth", "query text")
    check(W.ahQueries[1].exact, "exact match")
    eq(A.current[1].plan.cost, 320, "linen price")
    eq(A.current[2].plan.cost, 300, "wool price")
    check(contains(A.frame.total:GetText(), NS.FormatMoney(620)), "total in the footer: " .. tostring(A.frame.total:GetText()))

    -- Buy linen: confirm, then one auction per click
    A.rows[1].buy:Click()
    local pop = rawget(_G, "AdventurersKitAHBuy")
    check(pop and pop:IsShown(), "confirm popup")
    check(contains(pop.text:GetText(), "Buy 4 x Linen Cloth for " .. NS.FormatMoney(320) .. "?"), "confirm text: " .. tostring(pop.text:GetText()))
    check(contains(pop.text:GetText(), "(" .. NS.FormatMoney(80) .. " each)"), "unit price under the question")
    check(pop.rows[1] and not pop.rows[1]:IsShown(), "one item: no list")
    check(not pop.ok:IsEnabled(), "button waits for a fresh list")
    pop.ok:Click()
    eq(#W.ahBids, 0, "no purchase before the fresh query")
    W.Advance(0.5)
    W.Fire("AUCTION_ITEM_LIST_UPDATE")
    check(pop.ok:IsEnabled(), "ready after the fresh query")
    pop.ok:Click()
    eq(#W.ahBids, 1, "one click = one auction")
    eq(W.ahBids[1].amount, 150, "cheapest first, at its buyout")
    pop.ok:Click()
    eq(#W.ahBids, 1, "second click waits for the next query")
    -- meanwhile someone buys the 170 one: only the 500 stack is left, dearer than confirmed
    for k, a in ipairs(W.ahAll) do if a.buyout == 170 then table.remove(W.ahAll, k) break end end
    W.Advance(0.5)
    W.Fire("AUCTION_ITEM_LIST_UPDATE")
    pop.ok:Click()
    eq(#W.ahBids, 1, "never above the confirmed price")
    check(A.buy == nil or A.buy.done, "buying stops")
    eq(A.InMail(2589), 2, "bought count waits for the mailbox")
    eq(A.NeededItems()[1].need, 2, "still needed counts the mailbox")
    pop.ok:Click() -- Close
    check(not pop:IsShown(), "popup closes")

    -- Buy all: wool (1 auction) + the rest of the linen (now 2 x 5-stack? no: only the 500 one)
    A.Scan(A.NeededItems(), true)
    for _ = 1, 4 do
        W.Advance(0.5)
        W.Fire("AUCTION_ITEM_LIST_UPDATE")
    end
    A.Refresh()
    eq(A.current[1].plan.cost, 500, "linen: only the stack of 5 left")
    A.frame.buyAll:Click()
    eq(pop.text:GetText(), "Buy all: 2 items (2 auctions) for " .. NS.FormatMoney(800) .. "?", "buy all text")
    check(pop.rows[1]:IsShown() and pop.rows[2]:IsShown() and not pop.rows[3]:IsShown(), "buy all: the items are listed")
    check(contains(pop.rows[1].name:GetText(), "Linen Cloth"), "list row: item name")
    local guard = 0
    while A.buy and not A.buy.done and guard < 20 do
        guard = guard + 1
        W.Advance(0.5)
        W.Fire("AUCTION_ITEM_LIST_UPDATE")
        pop.ok:Click()
    end
    eq(#W.ahBids, 3, "buy all: two more clicks")
    eq(W.ahBids[3].amount, 300, "wool at 300")

    -- AH closes: tab and panel go; Options off keeps the tab away
    W.Fire("AUCTION_HOUSE_CLOSED")
    check(not A.tab:IsShown(), "tab hidden after closing the AH")
    check(not A.frame:IsShown(), "panel hidden after closing the AH")
    A.SetEnabled(false)
    W.Fire("AUCTION_HOUSE_SHOW")
    check(not A.tab:IsShown(), "option off: no tab")
    W.Fire("AUCTION_HOUSE_CLOSED")
    A.SetEnabled(true)
    QuestFocusDB.ahqOpen = nil
    NS.AHQ.MailDB().buys = {} -- (test) forget the bought items on their way
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.items, W.itemInfo, W.ahAll = {}, nil, {}
end)

-- 0.7.11: WoW: Forever has the modern auction house (C_AuctionHouse); AUCTION_ITEM_LIST_UPDATE
-- does not exist there (registering it was a Lua error at load).
test("AH quest items: modern auction house (commodities and item auctions)", function()
    local A = NS.AHQ
    eq(A.PlanCommodity({ { unit = 40, count = 3 }, { unit = 60, count = 10 } }, 4).cost, 180, "commodity: 3 x 40 + 1 x 60")
    eq(A.PlanCommodity({ { unit = 40, count = 3 } }, 5).partial, true, "commodity: not enough")
    W.InstallModernAH()
    check(A.Modern() ~= nil, "modern AH detected")
    Q.SetLog({ { qid = 100 }, { qid = 104 } })
    W.itemInfo = { [2589] = { "Linen Cloth", 13 }, [2592] = { "Wool Cloth", 33 },
        [5000] = { "Quest Thing", 0, 4 }, [5001] = { "BoP Thing", 0, 1 } }
    W.items = { [2589] = 2 }
    W.ahAll = {
        { itemId = 2589, unit = 40, count = 3 },
        { itemId = 2589, unit = 60, count = 10 },
        { itemId = 2589, unit = 30, count = 2, own = true },          -- mine: not bought
        { itemId = 2592, buyout = 300, count = 1, auctionID = 11 },
        { itemId = 2592, buyout = 2000, count = 20, auctionID = 12 },
        { itemId = 2592, buyout = 100, count = 1, auctionID = 13, own = true },
    }
    W.ahQueries, W.ahBids = {}, {}
    local function respond()
        W.Advance(0.5)
        local q = W.ahQueries[#W.ahQueries]
        if not q then return end
        if q.itemID == 2589 then W.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
        else W.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = q.itemID }) end
    end
    W.Fire("AUCTION_HOUSE_SHOW")
    A.Toggle(true)
    A.Scan(A.NeededItems(), true)
    for _ = 1, 4 do respond() end
    A.Refresh()
    eq(A.current[1].plan and A.current[1].plan.cost, 180, "linen (commodity): cheapest 4 units, own ones left out")
    eq(A.current[2].plan and A.current[2].plan.cost, 300, "wool (item): the single one, own auction left out")

    -- commodity: the Buy click asks the price at once, the next click confirms
    local nq = #W.ahQueries
    A.rows[1].buy:Click()
    local pop = rawget(_G, "AdventurersKitAHBuy")
    eq(#W.ahStarts, 1, "price asked in the Buy click")
    eq(W.ahStarts[1].quantity, 4, "for the missing count")
    W.Fire("COMMODITY_PRICE_UPDATED", 45, 180)
    check(pop.ok:IsEnabled(), "ready at the confirmed price")
    pop.ok:Click()
    eq(#W.ahBids, 1, "confirmed")
    check(W.ahBids[1].commodity and W.ahBids[1].quantity == 4, "commodity purchase of 4")
    check(A.buy and A.buy.done, "done")
    pop.ok:Click()
    eq(#W.ahQueries, nq, "no search needed for a commodity")

    -- Buy all: the commodity price went up -> cancelled and skipped; wool bought by auction ID
    NS.AHQ.MailDB().buys = {} -- (test) forget the bought items on their way
    A.Refresh()
    A.frame.buyAll:Click()
    eq(#W.ahStarts, 2, "first item: price asked")
    W.Fire("COMMODITY_PRICE_UPDATED", 50, 200)
    eq(W.ahCancelled, 1, "dearer than confirmed: cancelled")
    eq(#W.ahBids, 1, "nothing bought for it")
    respond()
    check(pop.ok:IsEnabled(), "wool ready")
    pop.ok:Click()
    eq(#W.ahBids, 2, "wool bought")
    eq(W.ahBids[2].auctionID, 11, "the cheapest auction that is not mine")
    eq(W.ahBids[2].amount, 300, "at its buyout")
    check(A.buy and A.buy.done, "buy all done")
    pop.ok:Click()

    W.Fire("AUCTION_HOUSE_CLOSED")
    W.RemoveModernAH()
    QuestFocusDB.ahqOpen = nil
    NS.AHQ.MailDB().buys = {} -- (test) forget the bought items on their way
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.items, W.itemInfo, W.ahAll = {}, nil, {}
end)

-- 0.7.14 / 0.7.15: All The Things puts its AH button on the shared side bar
-- (AuctionHouseFrameTabSideBar, -52 below the top). Our tab sits right above it by default, drags
-- only up and down that edge (clamped to the AH height, saved as ahqTabY), right click resets.
-- Inside the AH the list uses the AH's own look (ButtonFrameTemplate, UIPanelButtonTemplate).
test("AH quest items: tab above All The Things' button, vertical drag, AH look", function()
    local A = NS.AHQ
    eq(A.AddonIcon(), "Interface\\AddOns\\AdventurersKit\\Media\\icon", "addon icon from the .toc IconTexture")
    eq(A.AddonIcon(), NS.ICON, ".toc IconTexture = NS.ICON (Media\\icon.tga)")
    local mm = _G.QuestFocusMinimapButton
    local mmTex = {}
    if mm and mm.icon then mmTex[1] = mm.icon:GetTexture() end
    eq(mmTex[1], NS.ICON_ROUND, "minimap button uses the round addon icon")
    local host = CreateFrame("Frame", "AuctionHouseFrame", UIParent)
    host:SetSize(800, 600)
    local sb = CreateFrame("Frame", "AuctionHouseFrameTabSideBar", host)
    local att = CreateFrame("Frame", nil, sb)
    sb.Tabs = { att } -- ATT's button
    QuestFocusDB.ahqTabY, QuestFocusDB.ahqPos = nil, nil
    W.Fire("AUCTION_HOUSE_SHOW")
    local p = A.tab.__pts[1]
    check(p and p[1] == "BOTTOMLEFT" and p[2] == att and p[3] == "TOPLEFT" and p[5] > 0, "default: right above ATT's button")
    -- vertical drag: only the y offset changes, clamped to the AH height
    W.cursorX, W.cursorY = 0, 0
    A.tab.__scripts.OnDragStart(A.tab)
    W.cursorX, W.cursorY = 300, -100 -- sideways movement is ignored
    A.tab.__scripts.OnUpdate(A.tab, 0.1)
    p = A.tab.__pts[1]
    check(p[2] == sb and p[1] == "TOPLEFT" and p[3] == "TOPRIGHT", "stays on the edge column")
    eq(p[4], -2, "x does not follow the mouse")
    eq(p[5], -100, "y follows the mouse")
    W.cursorY = -5000
    A.tab.__scripts.OnUpdate(A.tab, 0.1)
    eq(A.tab.__pts[1][5], -(600 - 34 - 30), "clamped to the AH height, 5% margin at the bottom")
    A.tab.__scripts.OnDragStop(A.tab)
    eq(QuestFocusDB.ahqTabY, -536, "vertical offset saved")
    A.tab:Click("RightButton")
    eq(QuestFocusDB.ahqTabY, nil, "right click resets the place")
    check(A.tab.__pts[1][2] == att, "back above ATT's button")
    rawset(_G, "AuctionHouseFrameTabSideBar", nil)
    A.PlaceTab()
    p = A.tab.__pts[1]
    check(p[2] == host and p[5] == -52, "no ATT: near the top of the AH's right edge")
    A.Toggle(true)
    local fp = A.frame.__pts
    check(fp[#fp][2] == A.tab, "panel opens beside the tab")
    check(A.frame.blizz and A.frame.__template == "ButtonFrameTemplate", "panel uses the AH's frame template")
    check(A.frame.buyAll.blizz and A.frame.rescan.blizz, "Buy all / Rescan prices: the AH's red buttons")
    check(A.frame.buyAll.__template == "UIPanelButtonTemplate", "UIPanelButtonTemplate")
    W.cursorX, W.cursorY = nil, nil
    A.Toggle(false)
    W.Fire("AUCTION_HOUSE_CLOSED")
    QuestFocusDB.ahqOpen = nil
    rawset(_G, "AuctionHouseFrame", nil)
    rawset(_G, "AuctionHouseFrameTabSideBar", nil)
end)

-- 0.7.16: bought AH items go to the mailbox. They count as yours (saved per character, survive
-- /reload), the mailbox scan is the truth, 30-day expiry. After a successful buy the list closes.
test("AH quest items: items in the mail count, list closes after buying", function()
    local A = NS.AHQ
    -- top margin of the tab drag (5%)
    local host = CreateFrame("Frame", "AuctionHouseFrame", UIParent)
    host:SetSize(800, 600)
    eq(A.ClampTabY(0), -30, "5% margin at the top")
    rawset(_G, "AuctionHouseFrame", nil)

    local m = A.MailDB()
    m.snap, m.snapT, m.buys = {}, 0, {}
    Q.SetLog({ { qid = 104 } })
    W.itemInfo = { [2589] = { "Linen Cloth", 13 }, [2592] = { "Wool Cloth", 33 },
        [5000] = { "Quest Thing", 0, 4 }, [5001] = { "BoP Thing", 0, 1 } }
    W.items = { [2589] = 2 }
    eq(A.NeededItems()[1].need, 4, "no mail: 6 - max(1, 2)")
    A.AddPending(2589, 3)
    local e = A.NeededItems()[1]
    eq(e.need, 1, "3 bought, on their way")
    eq(e.inMail, 3, "row shows 'in mail'")
    check(NS.CharDB().ahMail and #NS.CharDB().ahMail.buys == 1, "saved per character (survives /reload)")
    A.AddPending(2589, 1)
    eq(#A.NeededItems(), 1, "linen fully covered by the mail: row gone (wool left)")
    -- mailbox open: the inbox is the truth (2 there, 2 already taken out)
    W.inbox = { { { 2589, 2 } }, { { 9999, 5 } } }
    W.Fire("MAIL_SHOW")
    eq(A.InMail(2589), 2, "mailbox scan replaces the guesses")
    eq(#A.MailDB().buys, 0, "our purchase records are folded into the scan")
    W.inbox = {}
    W.Fire("MAIL_INBOX_UPDATE")
    W.Fire("MAIL_CLOSED")
    eq(A.InMail(2589), 0, "all taken out")
    W.Fire("MAIL_INBOX_UPDATE") -- mailbox closed: no scan
    -- 30 days
    A.AddPending(2589, 2)
    A.MailDB().buys[1].t = time() - 31 * 24 * 3600
    eq(A.InMail(2589), 0, "expired after 30 days")

    -- a successful buy closes the list; the tab reopens it
    W.InstallModernAH()
    W.ahAll = { { itemId = 2592, buyout = 300, count = 1, auctionID = 21 } }
    W.ahQueries, W.ahBids = {}, {}
    W.Fire("AUCTION_HOUSE_SHOW")
    A.Toggle(true)
    A.Scan(A.NeededItems(), true)
    for _ = 1, 3 do
        W.Advance(0.5)
        local q = W.ahQueries[#W.ahQueries]
        if q and q.itemID == 2589 then W.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
        elseif q then W.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = q.itemID }) end
    end
    A.Refresh()
    local wool
    for i, x in ipairs(A.current) do if x.entry.id == 2592 then wool = i end end
    check(wool and A.current[wool].plan, "wool priced")
    A.rows[wool].buy:Click()
    W.Advance(0.5)
    W.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 2592 })
    local pop = rawget(_G, "AdventurersKitAHBuy")
    pop.ok:Click()
    eq(#W.ahBids, 1, "bought")
    check(A.frame:IsShown(), "list still open right after the click (a late error could undo it)")
    W.Advance(2)
    check(not A.frame:IsShown(), "list closed after the purchase")
    W.Fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 21) -- the game confirms our purchase
    eq(A.InMail(2592), 1, "wool on its way (our own purchase counted once)")
    pop.ok:Click()
    A.tab:Click()
    check(A.frame:IsShown(), "the tab reopens it")
    A.Toggle(false)
    W.Fire("AUCTION_HOUSE_CLOSED")
    W.RemoveModernAH()
    QuestFocusDB.ahqOpen = nil
    A.MailDB().buys = {}
    Q.SetLog({ { qid = 100 }, { qid = 101 }, { qid = 102 }, { qid = 103, complete = true } })
    W.items, W.itemInfo, W.ahAll = {}, nil, {}
end)

-- 0.7.17: the list is always closed when the AH opens; only the tab opens it
-- 0.7.18: purchases made in the AH's own Buy tab or Auctionator also count as "in the mail",
-- without opening a mailbox (hooks on C_AuctionHouse.PlaceBid / ConfirmCommoditiesPurchase)
test("AH quest items: purchases from any AH UI count without a mailbox", function()
    local A = NS.AHQ
    A.MailDB().buys, A.MailDB().snap = {}, {}
    W.InstallModernAH()
    W.ahAll = { { itemId = 2592, buyout = 300, count = 2, auctionID = 41 } }
    W.Fire("AUCTION_HOUSE_SHOW")
    local C = rawget(_G, "C_AuctionHouse")
    C.PlaceBid(41, 300) -- the AH's own Buy tab
    eq(A.InMail(2592), 0, "not counted before the game confirms it")
    W.Fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 41)
    eq(A.InMail(2592), 2, "item auction bought elsewhere: in the mail")
    C.ConfirmCommoditiesPurchase(2589, 3)
    W.Fire("COMMODITY_PURCHASE_SUCCEEDED")
    eq(A.InMail(2589), 3, "commodity bought elsewhere: in the mail")
    C.ConfirmCommoditiesPurchase(2589, 5)
    W.Fire("COMMODITY_PURCHASE_FAILED")
    W.Fire("COMMODITY_PURCHASE_SUCCEEDED") -- a stray success later must not count the failed one
    eq(A.InMail(2589), 3, "failed purchase not counted")
    W.Fire("AUCTION_HOUSE_CLOSED")
    W.RemoveModernAH()
    A.MailDB().buys = {}
end)

test("AH quest items: list closed when the AH opens", function()
    local A = NS.AHQ
    W.Fire("AUCTION_HOUSE_SHOW")
    A.tab:Click()
    check(A.frame:IsShown(), "the tab opens the list")
    W.Fire("AUCTION_HOUSE_CLOSED")
    W.Fire("AUCTION_HOUSE_SHOW")
    check(A.tab:IsShown(), "tab shown")
    check(not A.frame:IsShown(), "list closed on the next AH visit")
    W.Fire("AUCTION_HOUSE_CLOSED")
end)

test("tooltip helper: title, label | value rows, gaps, hints", function()
    local Tip = NS.Style.Tip
    local owner = CreateFrame("Button", nil, UIParent)
    local tt = Tip.Begin(owner, "ANCHOR_RIGHT", "Title", "5")
    Tip.Line(tt, "Quest giver: Bob")
    Tip.Line(tt, "A sentence. With a colon: in it that is far too long to be a two column row at all")
    Tip.Gap(tt); Tip.Gap(tt)
    Tip.Row(tt, "Kills", 12)
    Tip.Hints(tt, "Click: open / close the list. Drag: move it")
    Tip.Hints(tt, "Right click: reset")
    local l = GameTooltip.__lines or {}
    eq(l[1], "Title | 5", "title with a right value")
    eq(l[2], "Quest giver | Bob", "label: value becomes two columns")
    check(contains(l[3] or "", "A sentence."), "long text stays one line")
    eq(l[4], " ", "gap")
    eq(l[5], "Kills | 12", "row")
    eq(l[6], " ", "one gap before the hints")
    eq(l[7], "Click | open / close the list", "hint 1")
    eq(l[8], "Drag | move it", "hint 2")
    eq(l[9], "Right click | reset", "a second Hints call adds no new gap")
    eq(#l, 9, "line count")
    eq(Tip.Hi("x", "good"), "|cff33ff99x|r", "good highlight")
    GameTooltip:Hide()
end)

test("no errors logged by the addon", function()
    for _, e in ipairs(NS.errors or {}) do check(false, "NS.errors: " .. tostring(e.msg)) end
end)

test("globals read but not stubbed (typo / scope check)", function()
    -- functions the addon defines as `local function X` somewhere: reading X as a global means
    -- a file uses a function that is local to another file (or defined later in the same file)
    local declared = {}
    for _, path in ipairs(sourceFiles) do
        local f = io.open(path, "rb")
        local src = f:read("*a")
        f:close()
        for n in src:gmatch("local%s+function%s+([%a_][%w_]*)") do declared[n] = true end
    end
    for name in pairs(W.autoGlobals) do
        check(not declared[name], ("'%s' is read as a global but is a local function somewhere (scope bug?)"):format(name))
    end
end)

-- 0.7.13: shared item price (Core\Prices.lua): Auctionator present / absent / erroring, TSM and
-- own AH scan fallbacks, per-item cache, source text.
test("item price: Auctionator, fallbacks, cache", function()
    local savedInfo, savedA, savedT = W.itemInfo, rawget(_G, "Auctionator"), rawget(_G, "TSM_API")
    W.itemInfo = { [2589] = { "Linen Cloth", 13 }, [4444] = { "Rune Thing", 0 } }
    local AQ = NS.AHQ and NS.AHQ.prices or {}
    local savedScan = AQ[2589]
    AQ[2589] = nil -- an earlier AH tab test left a scan for it
    rawset(_G, "Auctionator", nil); rawset(_G, "TSM_API", nil)
    NS.ItemPriceFlush()

    -- absent: vendor only
    local v, ah, best, src, age = NS.ItemPrice(2589)
    eq(v, 13, "absent: vendor") eq(ah, nil, "absent: no AH price") eq(best, 13, "absent: best = vendor")
    eq(src, nil, "absent: no source") eq(NS.PriceAddon(), nil, "absent: no price addon")
    eq(NS.PriceSourceText("vendor"), "vendor", "vendor source text")

    -- present: price by ID + age, callerID is our registered string
    local callers, price, registered = {}, { [2589] = 50 }, nil
    rawset(_G, "Auctionator", { API = { v1 = {
        GetAuctionPriceByItemID = function(caller, id) callers[#callers + 1] = caller return price[id] end,
        GetAuctionAge = function(caller, id) return price[id] and 2 or nil end,
        RegisterForDBUpdate = function(caller, fn) registered = fn end,
    } } })
    v, ah, best, src, age = NS.ItemPrice(2589)
    eq(ah, 50, "present: AH price") eq(best, 50, "present: best = AH") eq(src, "Auctionator", "present: source")
    eq(age, 2, "present: age in days") eq(callers[1], "AdventurersKit", "callerID")
    eq(NS.PriceSourceText(src, age), "AH (Auctionator, 2d)", "source text with age")
    eq(NS.PriceSourceText("Auctionator", 0), "AH (Auctionator, today)", "source text today")
    eq(NS.PriceAddon(), "Auctionator", "price addon")
    eq(select(3, NS.ItemPrice("|cffffffff|Hitem:2589::::::::36:::::::|h[Linen Cloth]|h|r")), 50, "item link accepted")
    -- cache: a new scan value shows after the TTL or the Auctionator DB update callback
    price[2589] = 70
    eq(select(2, NS.ItemPrice(2589)), 50, "cached")
    check(type(registered) == "function", "registered for Auctionator DB updates")
    if registered then registered() end
    eq(select(2, NS.ItemPrice(2589)), 70, "DB update clears the cache")
    price[2589] = 80
    W.time = W.time + 31
    eq(select(2, NS.ItemPrice(2589)), 80, "cache expires")
    -- vendor price 0 (not vendorable) still gets the AH price
    price[4444] = 900
    v, ah, best = NS.ItemPrice(4444)
    eq(v, 0, "unvendorable: vendor 0") eq(best, 900, "unvendorable: AH price is the best")

    -- erroring: no Lua error, falls back to TSM
    rawset(_G, "Auctionator", { API = { v1 = {
        GetAuctionPriceByItemID = function() error("boom") end,
        GetAuctionPriceByItemLink = function() error("boom") end,
        GetAuctionAge = function() error("boom") end,
    } } })
    local ok
    ok, v, ah, best, src = pcall(NS.ItemPrice, 2589)
    check(ok, "erroring Auctionator: no error") eq(ah, nil, "erroring Auctionator: no AH price") eq(best, 13, "erroring: vendor")
    rawset(_G, "TSM_API", { GetCustomPriceValue = function(p, s) return s == "i:2589" and 60 or nil end })
    v, ah, best, src = NS.ItemPrice(2589)
    eq(ah, 60, "TSM fallback") eq(src, "TSM", "TSM source")
    rawset(_G, "TSM_API", { GetCustomPriceValue = function() error("tsm boom") end })
    ok, v, ah = pcall(NS.ItemPrice, 2589)
    check(ok and ah == nil, "erroring TSM: no error, no price")

    -- own AH tab scan as the last fallback (cheapest unit price)
    rawset(_G, "Auctionator", nil); rawset(_G, "TSM_API", nil)
    local A = NS.AHQ
    if A and A.prices then
        A.prices[2589] = { listings = { { count = 4, buyout = 200 }, { count = 1, buyout = 45 } }, time = W.time }
        NS.ItemPriceFlush()
        v, ah, best, src, age = NS.ItemPrice(2589)
        eq(ah, 45, "own scan: cheapest unit") eq(src, "AH scan", "own scan source") eq(NS.PriceAgeText(age), "today", "own scan age")
        A.prices[2589] = nil
    end
    AQ[2589] = savedScan

    W.itemInfo = savedInfo
    rawset(_G, "Auctionator", savedA); rawset(_G, "TSM_API", savedT)
    NS.ItemPriceFlush()
end)

-- Bags module: quest items to the bank / back, only while the bank is open, one slot per step
test("bags: quest items to bank / from bank", function()
    local merchantShown = _G.MerchantFrame.__shown
    _G.MerchantFrame.__shown = false
    W.itemClass = { [9001] = 12, [9003] = 12 } -- 9002: an ordinary item, must never move
    local function setup(bankSize)
        W.contents = { [0] = { size = 4, { id = 9001, count = 3 }, { id = 9002, count = 1 }, { id = 9003, count = 2 } },
            [1] = { size = 0 }, [2] = { size = 0 }, [3] = { size = 0 }, [4] = { size = 0 }, [-1] = { size = bankSize } }
        for b = 5, 10 do W.contents[b] = { size = 0 } end
    end
    local function where(id)
        for bag, c in pairs(W.contents) do
            for s = 1, c.size do if c[s] and c[s].id == id then return bag, c[s].count end end
        end
    end
    setup(4)
    eq(NS.BankDeposit(), false, "bank closed: nothing starts")
    eq(where(9001), 0, "bank closed: item stays in the bag")
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    eq(NS.BankDeposit(), true, "bank open: deposit starts")
    eq(NS.BankDeposit(), false, "a second click while moving does nothing")
    W.Advance(2, 0.05)
    eq(NS.BankIsMoving(), false, "deposit finished")
    eq(where(9001), -1, "quest item 9001 in the main bank")
    eq(where(9003), -1, "quest item 9003 in the main bank")
    eq(where(9002), 0, "ordinary item 9002 stays in the bag")
    eq(NS.lastBankMove.moved, 5, "moved count (3 + 2)")
    eq(NS.lastBankMove.left, 0, "nothing left")
    -- withdraw only the given set
    eq(NS.BankMoveIds("withdraw", { [9001] = true }), true, "withdraw starts")
    W.Advance(2, 0.05)
    eq(where(9001), 0, "9001 back in the bag")
    eq(where(9003), -1, "9003 (not in the set) stays in the bank")
    -- bank full: stops cleanly with a summary
    setup(1)
    local chatBefore = #W.chat
    NS.BankDeposit()
    W.Advance(2, 0.05)
    eq(where(9001), -1, "full bank: first stack moved")
    eq(where(9003), 0, "full bank: second stack stays")
    eq(NS.lastBankMove.moved, 3, "full bank: moved 3")
    eq(NS.lastBankMove.left, 2, "full bank: 2 left")
    eq(NS.lastBankMove.reason, "full", "full bank: reason")
    local said = table.concat(W.chat, "\n", chatBefore + 1)
    check(contains(said, "2 left") and contains(said, "bank is full"), "one summary line: " .. said)
    -- a locked slot is waited for, not given up on
    setup(4)
    W.lockNext = 2
    NS.BankDeposit()
    W.Advance(3, 0.05)
    eq(NS.lastBankMove.moved, 5, "locked slot: moved after waiting")
    W.lockNext = nil
    -- bank closed mid-move
    setup(4)
    NS.BankDeposit()
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    eq(NS.BankIsMoving(), false, "closing the bank stops the move")
    eq(NS.lastBankMove.reason, "closed", "...with reason closed")
    -- a merchant window open: never use items (that would sell them)
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    setup(4)
    _G.MerchantFrame.__shown = true
    local uses = #W.UseLog
    NS.BankDeposit()
    W.Advance(1, 0.05)
    eq(#W.UseLog, uses, "merchant open: no UseContainerItem")
    eq(where(9001), 0, "merchant open: item stays")
    _G.MerchantFrame.__shown = false
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    W.contents, W.itemClass = {}, nil
    _G.MerchantFrame.__shown = merchantShown
end)

-- Equipment Manager sets: one click to the bank / back; equipped items stay; nothing outside the set
test("bags: equipment sets to bank / from bank", function()
    local merchantShown = _G.MerchantFrame.__shown
    _G.MerchantFrame.__shown = false
    local function setup()
        -- 7001, 7002 in the set (7002 twice in the bag: only the set's own slot 3 belongs to it), 9002 ordinary
        W.contents = { [0] = { size = 4, { id = 7001, count = 1 }, { id = 7002, count = 1 }, { id = 7002, count = 1 },
            { id = 9002, count = 1 } }, [1] = { size = 0 }, [2] = { size = 0 }, [3] = { size = 0 }, [4] = { size = 0 },
            [-1] = { size = 4 } }
        for b = 5, 10 do W.contents[b] = { size = 0 } end
    end
    local function at(bag, slot) local c = W.contents[bag]; return c and c[slot] and c[slot].id end
    local function inBank(id)
        local n = 0
        for _, b in ipairs({ -1, 5, 6, 7, 8, 9, 10 }) do
            local c = W.contents[b]
            for s = 1, c.size do if c[s] and c[s].id == id then n = n + 1 end end
        end
        return n
    end
    setup()
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    eq(NS.EquipSetCount(), 0, "client without an Equipment Manager: no set rows")
    eq(NS.SetToBank(1), false, "...and no move")
    W.InstallEquipmentSets()
    W.equipSets = { { id = 1, name = "Tank", items = { [1] = 7001, [5] = 7002, [16] = 7003 }, locs = { [1] = 101, [5] = 105, [16] = 116 } } }
    W.locData = { [101] = { isBags = true, bag = 0, slot = 1 }, [105] = { isBags = true, bag = 0, slot = 3 }, [116] = { isPlayer = true, slot = 16 } }
    W.equipped = { [16] = 7003 }
    eq(NS.EquipSetCount(), 1, "bank open: one set row")
    eq(NS.EquipSets()[1].name, "Tank", "set name")
    local chatBefore = #W.chat
    eq(NS.SetToBank(1), true, "set to bank starts")
    W.Advance(2, 0.05)
    eq(at(0, 1), nil, "7001 (set slot) moved")
    eq(at(0, 3), nil, "7002 at the set's own location moved")
    eq(at(0, 2), 7002, "the other 7002 copy stays (only one in the set)")
    eq(at(0, 4), 9002, "ordinary item stays")
    eq(inBank(7001) + inBank(7002), 2, "two items in the bank")
    eq(NS.lastBankMove.moved, 2, "moved 2")
    eq(NS.lastBankMove.equipped, 1, "1 equipped, skipped")
    local said = table.concat(W.chat, "\n", chatBefore + 1)
    check(contains(said, "Tank:") and contains(said, "1 equipped"), "summary names the set and the equipped item: " .. said)
    -- from bank: 7001 comes back; 7002 is already in the bags (the other copy), so it stays in the bank
    eq(NS.SetFromBank(1), true, "set from bank starts")
    W.Advance(2, 0.05)
    eq(inBank(7001), 0, "7001 back in the bags")
    eq(inBank(7002), 1, "7002 stays: one copy already in the bags")
    eq(NS.lastBankMove.moved, 1, "withdraw moved 1")
    -- bank closed: rows gone
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    eq(NS.EquipSetCount(), 0, "bank closed: no set rows")
    W.RemoveEquipmentSets()
    W.equipSets, W.locData, W.equipped, W.contents = nil, nil, nil, {}
    _G.MerchantFrame.__shown = merchantShown
end)

-- A quest item left in the bank: the bank snapshot (per character) makes the panel, the route and the
-- city errands say "take it out"; once it is back in the bags the warning is gone
test("bank snapshot: quest items left in the bank are flagged", function()
    local savedLog, savedQL = W.log, _G.QuestiePlayer.currentQuestlog
    local savedItems = W.items
    local q = Q.Quest({ id = 160, name = "Deliver the Relic", finisher = 900, starter = 900,
        objectives = { { Type = "item", Id = 9202, Description = "Ancient Shard", Needed = 3, Collected = 0, Completed = false } } })
    q.sourceItemId = 9201 -- the relic the quest giver handed over
    Q.SetLog({ { qid = 160 }, { qid = 100 } })
    W.items = {}
    W.contents = { [0] = { size = 4 }, [1] = { size = 0 }, [2] = { size = 0 }, [3] = { size = 0 }, [4] = { size = 0 },
        [-1] = { size = 4, { id = 9201, count = 1 }, { id = 9202, count = 3 }, { id = 9999, count = 5 } } }
    for b = 5, 10 do W.contents[b] = { size = 0 } end
    NS.CharDB().bankSnap = nil
    eq(#NS.QuestBankItems(160), 0, "no snapshot yet: nothing flagged")
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    local snap = NS.CharDB().bankSnap
    check(snap and snap.items[9201] == 1 and snap.items[9202] == 3, "bank opened: snapshot saved per character")
    check(rawget(NS.CharDB(), "bankSnap") ~= nil and QuestFocusDB.bankSnap == nil, "...in the character store, not account-wide")
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")

    local list = NS.QuestBankItems(160)
    eq(#list, 2, "the source item and the collected objective item are in the bank")
    eq(#NS.QuestBankItems(100), 0, "a kill quest is not flagged")
    NS.SelectQuest(160, "Deliver the Relic", false, true)
    NS.Panel_Update()
    check(NS.panel.bankRow and NS.panel.bankRow:IsShown(), "panel: 'Item in the bank' row shown")
    check(contains(NS.panel.bankRow and NS.panel.bankRow.text:GetText(), "Item in the bank"), "...with its text")
    W.Advance(1)
    check(contains(NS.panel.footer:GetText(), "from the bank first"), "footer: get it from the bank first: " .. tostring(NS.panel.footer:GetText()))
    local errand
    for _, l in ipairs(NS.DebugSnapshotLines("city")) do if contains(l, "Banker:") then errand = l end end
    check(errand and contains(errand, "take out 2 quest item"), "city errand: take out 2 quest items: " .. tostring(errand))

    -- the bags hold enough again: the warning goes away
    W.items = { [9201] = 1, [9202] = 3 }
    eq(#NS.QuestBankItems(160), 0, "items back in the bags: not flagged")
    NS.Panel_Update()
    W.Advance(1)
    check(not NS.panel.bankRow:IsShown(), "panel row hidden again")
    check(not contains(NS.panel.footer:GetText(), "from the bank first"), "footer back to normal")

    -- a From bank move updates the snapshot
    local merchantShown = _G.MerchantFrame.__shown
    _G.MerchantFrame.__shown = false -- an open merchant would stop the move (it would sell)
    W.items = {}
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    NS.BankMoveIds("withdraw", { [9201] = true })
    W.Advance(2, 0.05)
    eq(NS.CharDB().bankSnap.items[9201], nil, "after the move the snapshot no longer has the relic")
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    _G.MerchantFrame.__shown = merchantShown

    NS.SelectQuest(nil)
    NS.CharDB().bankSnap = nil
    W.contents, W.items = {}, savedItems
    W.log, _G.QuestiePlayer.currentQuestlog = savedLog, savedQL
    Q.quests[160] = nil
end)

-- Vendors Questie doesn't know (WoW: Forever-only NPCs) are learned live and found as the nearest vendor
test("learned vendors: merchant window and target title", function()
    QuestFocusDB.learnedVendors = nil
    W.MovePlayer(1429, 0.70, 0.30) -- far from the only Questie vendor (Test Armorer at 30, 80)
    local _, d0 = NS.NearestTownsfolk("Sell")
    check(d0 and d0 > 1000, "before: the nearest known vendor is far: " .. tostring(d0))
    local function target(t)
        W.units.target = t
        W.Fire("PLAYER_TARGET_CHANGED")
    end
    local function learned(id) return QuestFocusDB.learnedVendors and QuestFocusDB.learnedVendors[id] end
    -- not vendors / not usable: no entry
    target({ name = "Southern Watch Guard", id = 272400, title = "Brotherhood of the Horse", near = true })
    eq(learned(272400), nil, "a guard (no vendor title) is not learned")
    target({ name = "Far Armorer", id = 272401, title = "Armorer", near = false })
    eq(learned(272401), nil, "out of interact range: not learned")
    target({ name = "Evil Armorer", id = 272402, title = "Armorer", near = true, hostile = true })
    eq(learned(272402), nil, "hostile: not learned")
    rawset(_G, "issecretvalue", function(v) return v == "SECRET" end)
    target({ name = "Hidden Armorer", id = 272403, title = "Armorer", near = true, guid = "SECRET" })
    eq(learned(272403), nil, "secret GUID: ignored, no error")
    rawset(_G, "issecretvalue", nil)
    -- the armorer in front of the player: learned from the target's title, as a repairer
    target({ name = "Goren Grayfellow", id = 272435, title = "Armorer", near = true })
    local v = learned(272435)
    check(v and v.repair and not v.visited, "armorer learned (seen, repairs)")
    local p, d = NS.NearestTownsfolk("Sell")
    check(p and p.name == "Goren Grayfellow" and d < 5, "nearest vendor is now the one in front: " .. tostring(p and p.name) .. " " .. tostring(d))
    local pr = NS.NearestTownsfolk("Repair")
    eq(pr and pr.name, "Goren Grayfellow", "...and the nearest repairer")
    -- a general goods merchant opened (visited, no repair): a sell vendor, not a repairer
    W.MovePlayer(1429, 0.72, 0.30)
    W.units.npc, W.merchantRepair = { name = "Odd Trader", id = 272500 }, false
    W.Fire("MERCHANT_SHOW")
    check(learned(272500) and learned(272500).visited and not learned(272500).repair, "merchant window: visited, no repair")
    eq((NS.NearestTownsfolk("Sell")).name, "Odd Trader", "Sell: the trader is the closest now")
    eq((NS.NearestTownsfolk("Repair")).name, "Goren Grayfellow", "Repair: still the armorer")
    -- a seen update never overwrites a visited entry
    W.MovePlayer(1429, 0.90, 0.90)
    target({ name = "Odd Trader", id = 272500, title = "General Goods", near = true })
    eq(learned(272500).x, 72, "visited position kept")
    -- the other faction's vendor is not offered
    target({ name = "Horde Trader", id = 272600, title = "Trade Supplies", near = true, faction = "Horde" })
    check(learned(272600) ~= nil, "horde vendor stored")
    local pf = NS.NearestTownsfolk("Sell")
    check(pf and pf.name ~= "Horde Trader", "...but not offered to an alliance player")
    -- an NPC Questie knows: its Questie spawn wins over the approximate position
    target({ name = "Test Armorer", id = 950, title = "Armorer", near = true })
    local pq = NS.NearestLearnedVendor(true)
    check(pq and pq.x == 30 and pq.y == 80, "Questie-known vendor: Questie coordinates used")
    W.units.target, W.units.npc, W.merchantRepair = nil, nil, nil
    QuestFocusDB.learnedVendors = nil
    W.MovePlayer(1429, 0.50, 0.55)
end)

-- Highlight clearing (row state, header clear button, auto clear) and the bank move checkboxes
test("bags: highlight clearing and bank checkboxes", function()
    local list = _G.QuestFocusBagList
    local merchantShown = _G.MerchantFrame.__shown
    _G.MerchantFrame.__shown = false
    QuestFocusDB.bagListCollapsed, QuestFocusDB.noBagList = nil, nil
    W.itemClass = { [9001] = 12, [9003] = 12 }
    W.contents = { [0] = { size = 4, { id = 9001, count = 1 }, { id = 9003, count = 2 } }, [1] = { size = 0 },
        [2] = { size = 0 }, [3] = { size = 0 }, [4] = { size = 0 }, [-1] = { size = 4, { id = 9001, count = 2 } } }
    for b = 5, 10 do W.contents[b] = { size = 0 } end
    local B = NS.BagBankButtons
    local function row(id)
        for _, r in ipairs(list.rows) do if r:IsShown() and r.entry and r.entry.id == id then return r end end
    end
    _G.ContainerFrame1:Hide(); _G.ContainerFrame1:Show()
    W.Fire("BAG_UPDATE_DELAYED")
    W.Advance(1)
    check(row(9001) ~= nil, "row for 9001 listed")

    -- 1. highlight: click selects (row marked, clear button shown), click again clears
    row(9001):GetScript("OnClick")(row(9001))
    eq(row(9001).sel:IsShown(), true, "highlighted row is marked")
    eq(B.clear:IsShown(), true, "header clear button shown while a highlight is active")
    row(9001):GetScript("OnClick")(row(9001))
    eq(row(9001).sel:IsShown(), false, "second click clears the mark")
    eq(B.clear:IsShown(), false, "...and hides the clear button")
    NS.BagFocus(9001)
    B.clear:GetScript("OnClick")(B.clear)
    eq(NS.BagFocus(nil), false, "the clear button removes the highlight")
    eq(row(9001).sel:IsShown(), false, "...and the row mark")
    NS.BagFocus(9001)
    _G.ContainerFrame1:Hide() -- bags closed: the list hides and the highlight goes
    eq(B.clear:IsShown(), false, "bags closed: highlight cleared")
    _G.ContainerFrame1:Show()
    W.Advance(1)
    eq(row(9001).sel:IsShown(), false, "reopened bags: nothing highlighted")

    -- 2. checkboxes only at the bank; all ticked by default
    eq(row(9001).check:IsShown(), false, "bank closed: no checkboxes")
    eq(NS.BagAllBox:IsShown(), false, "bank closed: no select-all box")
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    eq(row(9001).check:IsShown(), true, "bank open: row checkbox")
    eq(row(9001).check:GetChecked(), true, "ticked by default")
    eq(NS.BagAllBox:IsShown(), true, "bank open: select-all box")
    eq(NS.BagAllBox:GetChecked(), true, "select-all ticked when all are ticked")
    eq(NS.BankCheckedCount("deposit"), 3, "to bank: 1 + 2 in the bags")
    eq(NS.BankCheckedCount("withdraw"), 2, "from bank: 2 x 9001 in the bank")
    NS.BagFocus(9001)
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    eq(B.clear:IsShown(), false, "bank closed: highlight cleared")
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")

    -- untick 9003: only 9001 moves to the bank
    row(9003).check:SetChecked(false)
    row(9003).check:GetScript("OnClick")(row(9003).check)
    eq(NS.BankCheckedCount("deposit"), 1, "9003 unticked: only 1 to move")
    eq(NS.BagAllBox:GetAlpha(), 0.5, "select-all half shown when some are ticked")
    NS.BankDeposit()
    W.Advance(2, 0.05)
    eq(W.contents[0][2] and W.contents[0][2].id, 9003, "unticked 9003 stays in the bags")
    eq(W.contents[0][1], nil, "ticked 9001 moved to the bank")
    W.Fire("BAG_UPDATE_DELAYED")
    W.Advance(1)

    -- select-all: not all ticked -> all on; again -> all off (buttons disabled)
    NS.BagAllBox:GetScript("OnClick")(NS.BagAllBox)
    eq(NS.BagAllBox:GetChecked(), true, "select-all: all on")
    eq(row(9003).check:GetChecked(), true, "...row ticked again")
    NS.BagAllBox:GetScript("OnClick")(NS.BagAllBox)
    eq(NS.BagAllBox:GetChecked(), false, "select-all: all off")
    eq(NS.BankCheckedCount("deposit") + NS.BankCheckedCount("withdraw"), 0, "nothing to move")
    eq(B[1]:IsEnabled(), false, "To bank disabled with nothing ticked")
    eq(B[2]:IsEnabled(), false, "From bank disabled with nothing ticked")
    NS.BagSetChecked(9001, true)
    eq(B[2]:IsEnabled(), true, "From bank enabled again for a ticked bank item")

    -- unticked items are forgotten when the bank closes
    NS.BagSetChecked(9003, false)
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    eq(row(9003) and row(9003).check:GetChecked(), true, "reopened bank: all ticked again")
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    W.contents, W.itemClass = {}, nil
    _G.MerchantFrame.__shown = merchantShown
    W.Fire("BAG_UPDATE_DELAYED")
    W.Advance(1)
end)

-- The bottom To bank / From bank buttons exist only while the bank is open; closed, they leave no gap
test("bags: bank buttons only at the bank", function()
    local list = _G.QuestFocusBagList
    QuestFocusDB.bagListCollapsed, QuestFocusDB.noBagList = nil, nil
    W.itemClass = { [9001] = 12 }
    W.contents = { [0] = { size = 2, { id = 9001, count = 1 } }, [1] = { size = 0 }, [2] = { size = 0 }, [3] = { size = 0 },
        [4] = { size = 0 }, [-1] = { size = 2 } }
    for b = 5, 10 do W.contents[b] = { size = 0 } end
    local function shown()
        for _, l in ipairs(NS.BagDebugLines()) do
            local v = l:match("bank buttons shown: (%a+)")
            if v then return v == "true" end
        end
    end
    _G.ContainerFrame1:Hide(); _G.ContainerFrame1:Show() -- open the bags: the list attaches and lays out
    W.Fire("BAG_UPDATE_DELAYED")
    W.Advance(1)
    eq(list:IsShown(), true, "list shown next to the bags")
    eq(shown(), false, "bank closed: buttons hidden")
    local h0 = list:GetHeight()
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    eq(shown(), true, "bank open: buttons shown")
    eq(list:GetHeight(), h0 + 26, "bank open: the list grows by the button row")
    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    eq(shown(), false, "bank closed again: buttons hidden")
    eq(list:GetHeight(), h0, "bank closed: no empty gap left")
    W.contents, W.itemClass = {}, nil
    W.Fire("BAG_UPDATE_DELAYED")
    W.Advance(1)
end)

-- Clicking a quest item highlights it in the bank too (Blizzard BankFrame slots, Bagnon bank window),
-- and with the bank open the list shows the bank's quest items (also finished ones)
test("bags: highlight quest items in the bank; bank items in the list", function()
    local savedLog, savedQL = W.log, _G.QuestiePlayer.currentQuestlog
    Q.Quest({ id = 150, name = "Bank Test Quest", finisher = 900, starter = 900,
        objectives = { { Type = "item", Id = 9101, Description = "Test Relic", Needed = 2, Collected = 2, Completed = true } } })
    Q.SetLog({ { qid = 150 } })
    W.contents = { [0] = { size = 1 }, [1] = { size = 0 }, [2] = { size = 0 }, [3] = { size = 0 }, [4] = { size = 0 },
        [-1] = { size = 2, { id = 9101, count = 2 }, { id = 9102, count = 1 } } }
    for b = 5, 10 do W.contents[b] = { size = 0 } end
    -- Blizzard bank: BankFrame with its BankFrameItemN slot buttons
    local bank = CreateFrame("Frame", "BankFrame", UIParent)
    local b1 = CreateFrame("Button", "BankFrameItem1", bank); b1:SetID(1)
    local b2 = CreateFrame("Button", "BankFrameItem2", bank); b2:SetID(2)
    b1.IconBorder, b2.IconBorder = b1:CreateTexture(), b2:CreateTexture() -- item buttons have one
    bank.GetChildren = function() return b1, b2 end
    -- Bagnon bank window: item buttons carry info.itemID
    local bagnonBank = CreateFrame("Frame", nil, UIParent)
    local nb = CreateFrame("Button", nil, bagnonBank)
    nb.info, nb.IconBorder = { itemID = 9101 }, nb:CreateTexture()
    bagnonBank.GetChildren = function() return nb end
    rawset(_G, "Bagnon", { Frames = { Get = function(_, id) if id == "bank" then return bagnonBank end end } })

    local function bankLine()
        for _, l in ipairs(NS.BagDebugLines()) do if contains(l, "bank 9101") then return l end end
    end
    check(bankLine() == nil, "bank closed: the finished quest's bank item is not listed")
    W.bankOpen = true
    W.Fire("BANKFRAME_OPENED")
    check(bankLine() ~= nil, "bank open: the bank item is listed (count from the live bank)")
    check(contains(bankLine() or "", "x2"), "...with its count: " .. tostring(bankLine()))

    NS.BagFocus(9101)
    check(contains(NS.bagFocusDebug or "", "2 button(s) found"), "found in Blizzard bank + Bagnon bank: " .. tostring(NS.bagFocusDebug))
    check(b1.qfFocus and b1.qfFocus:IsShown(), "Blizzard bank slot 1 highlighted")
    eq(b2.qfDimmed, true, "the other bank slot is dimmed")
    check(nb.qfFocus and nb.qfFocus:IsShown(), "Bagnon bank button highlighted")
    NS.BagFocus(nil)
    eq(b1.qfDimmed, nil, "clearing restores the bank slots")

    W.bankOpen = nil
    W.Fire("BANKFRAME_CLOSED")
    bank:Hide()
    rawset(_G, "BankFrame", nil); rawset(_G, "BankFrameItem1", nil); rawset(_G, "BankFrameItem2", nil)
    rawset(_G, "Bagnon", nil)
    W.contents = {}
    W.log, _G.QuestiePlayer.currentQuestlog = savedLog, savedQL
    Q.quests[150] = nil
end)

-- Farm: next pull ping macro (Planner\FarmPull.lua). The cluster search is pure; the nameplate
-- positions are faked through F.PullPos (the stub has no nameplate frames).
test("farm pull ping: cluster, candidates, AKPull macro, footer, command", function()
    local F = NS.Farm
    local function P(u, x, y, name) return { unit = u, name = name or "Murloc", x = x, y = y } end
    -- pure: 4 close + 1 far -> the middle one, 4 mobs
    local pts = { P("np1", 0, 0), P("np2", 5, 0), P("np3", 2.5, 2), P("np4", 2.5, -2), P("np5", 100, 100, "Crab") }
    local r = F.PullCluster(pts, 6, 3)
    check(r, "a group of 4 is found")
    eq(r and r.n, 4, "four mobs in the group")
    check(r and (r.unit == "np3" or r.unit == "np4"), "the pick is the middle of the group: " .. tostring(r and r.unit))
    eq(r and r.top, "Murloc", "the group's name")
    eq(F.PullCluster(pts, 6, 5), nil, "no group of 5")
    eq(F.PullCluster({ P("a", 0, 0), P("b", 50, 0), P("c", 100, 0) }, 6, 3), nil, "spread out mobs are not a group")
    eq(F.PullCluster(pts, 6, 3, "np1").unit, "np1", "the previous pick stays while its group is about as big")
    eq(F.PullCluster({}, 6, 3), nil, "nothing visible")

    -- live: nameplates, farmed names, macro
    QuestFocusDB.farmPull, QuestFocusDB.farmPullMin = nil, nil
    W.macros.AKPull = nil
    for i = #W.macroOrder, 1, -1 do if W.macroOrder[i] == "AKPull" then table.remove(W.macroOrder, i) end end
    SlashCmdList.QUESTFOCUS("farm start")
    local fd = rawget(NS.CharDB(), "farm")
    local pos = {}
    local realPos = F.PullPos
    F.PullPos = function(u) local p = pos[u]; if p then return p[1], p[2], "screen" end end
    W.units.nameplate1 = { name = "Murloc Forager", hostile = true }
    W.units.nameplate2 = { name = "Murloc Forager", hostile = true }
    W.units.nameplate4 = { name = "Murloc Forager", hostile = true }
    W.units.nameplate5 = { name = "Murloc Forager", hostile = true, tapped = true }
    W.units.nameplate6 = { name = "Murloc Forager", hostile = true, combat = true }
    W.units.nameplate7 = { name = "Murloc Forager", hostile = true, dead = true }
    W.units.nameplate8 = { name = "Stormwind Guard", hostile = false }
    W.units.nameplate9 = { name = "Kobold Miner", hostile = true }
    pos.nameplate1, pos.nameplate2, pos.nameplate4 = { 0.50, 0.50 }, { 0.53, 0.50 }, { 0.515, 0.53 }
    pos.nameplate5, pos.nameplate6, pos.nameplate7 = { 0.51, 0.51 }, { 0.52, 0.51 }, { 0.51, 0.52 }
    pos.nameplate8, pos.nameplate9 = { 0.52, 0.52 }, { 0.51, 0.505 }
    -- before the first kill every attackable mob counts (the Kobold too)
    local cands = F.PullCandidates(fd)
    eq(#cands, 4, "no kills yet: living, untapped, idle, attackable mobs (tapped / fighting / dead / friendly left out)")
    fd.mobs = { ["Murloc Forager"] = { n = 3, xp = 0, money = 0, items = {}, itemN = 0 } }
    cands = F.PullCandidates(fd)
    eq(#cands, 3, "after kills only the farmed kind")
    F.PullUpdate()
    local m = W.macros.AKPull
    check(m, "the AKPull macro is created")
    check(m and m.body:match("^/ping %[@nameplate[124],harm,nodead%] attack$"), "pings the group: " .. tostring(m and m.body))
    check(contains(F.FooterText(), "AKPull: 3x Murloc Forager"), "farm footer: " .. tostring(F.FooterText()))
    -- in combat the macro is not written
    local body = m.body
    W.inCombat = true
    W.units.nameplate1, W.units.nameplate2 = nil, nil
    F.PullUpdate()
    eq(W.macros.AKPull.body, body, "in combat the macro stays")
    W.inCombat = false
    F.PullUpdate()
    eq(W.macros.AKPull.body, "/run QuestFocusNS.FarmPullNone()", "no group in sight: a warning instead of a ping")
    check(not contains(F.FooterText(), "AKPull"), "no group: the footer keeps the usual hint")
    -- smaller groups allowed: 2
    W.units.nameplate2 = { name = "Murloc Forager", hostile = true }
    SlashCmdList.QUESTFOCUS("farm ping 2")
    eq(QuestFocusDB.farmPullMin, 2, "/ak farm ping 2")
    check(W.macros.AKPull.body:match("^/ping "), "a group of 2 pings: " .. W.macros.AKPull.body)
    -- off: no more updates, normal footer
    SlashCmdList.QUESTFOCUS("farm ping off")
    eq(QuestFocusDB.farmPull, false, "/ak farm ping off")
    W.units.nameplate4 = nil
    F.PullUpdate()
    check(W.macros.AKPull.body:match("^/ping "), "off: the macro is not rewritten")
    check(not contains(F.FooterText(), "AKPull"), "off: the footer has the usual hint")
    SlashCmdList.QUESTFOCUS("farm ping on")
    eq(QuestFocusDB.farmPull, nil, "/ak farm ping on")
    -- a secret name is left out without an error
    local realSecret = NS.IsSecret
    W.units.nameplate1 = { name = "SECRET", hostile = true }
    NS.IsSecret = function(v) return v == "SECRET" or realSecret(v) end
    local ok = pcall(F.PullCandidates, fd)
    check(ok, "secret names don't error")
    NS.IsSecret = realSecret
    -- cleanup
    F.PullPos = realPos
    for i = 1, 9 do W.units["nameplate" .. i] = nil end
    QuestFocusDB.farmPull, QuestFocusDB.farmPullMin = nil, nil
    SlashCmdList.QUESTFOCUS("farm stop")
    F.PullUpdate()
end)

---------------------------------------------------------------------------
-- Report
---------------------------------------------------------------------------
local failed = 0
for _, r in ipairs(results) do
    if #r.fails == 0 then
        out("PASS  " .. r.name)
    else
        failed = failed + 1
        out("FAIL  " .. r.name)
        for i, m in ipairs(r.fails) do
            if i > 12 and not verbose then out(("      ... %d more (-v)"):format(#r.fails - 12)) break end
            out("      " .. m:gsub("\n", "\n      "))
        end
    end
end
local auto = {}
for k, n in pairs(W.autoGlobals) do auto[#auto + 1] = k .. " x" .. n end
table.sort(auto)
if verbose then
    out("\nAuto-stubbed globals (not in wowstub.lua): " .. table.concat(auto, ", "))
    out("\nChat output:")
    for _, l in ipairs(W.chat) do out("  " .. l) end
else
    out(("\n%d globals were auto-stubbed (-v lists them)"):format(#auto))
end
out(("\n%d/%d tests passed"):format(#results - failed, #results))
os.exit(failed == 0 and 0 or 1)
