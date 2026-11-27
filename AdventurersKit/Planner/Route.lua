local ADDON_NAME, NS = ...
local L = NS.L
NS.P = NS.P or {}
local P = NS.P
local KillPace, PICKUP_LEN, ROUTE_LEN = P.KillPace, P.PICKUP_LEN, P.ROUTE_LEN

---------------------------------------------------------------------------
-- Vilagkoordinatak cache-elve (spawnok nem valtoznak)
---------------------------------------------------------------------------
local pointCache = {}

local function SourcePoints(src)
    local key = (src.isNpc and "m" or "o") .. tostring(src.id)
    local pts = pointCache[key]
    if pts then return pts end
    pts = {}
    if type(src.spawns) == "table" then
        for areaId, list in pairs(src.spawns) do
            local uiMap = NS.UiMapFromArea(areaId)
            if uiMap and type(list) == "table" then
                for _, c in ipairs(list) do
                    local x, y = c[1], c[2]
                    if type(x) == "number" and type(y) == "number" and x >= 0 and y >= 0 then
                        local wc, wx, wy = NS.WorldPos(uiMap, x / 100, y / 100)
                        if wc and wx then
                            pts[#pts + 1] = { map = uiMap, x = x, y = y, wc = wc, wx = wx, wy = wy, name = src.name }
                        end
                    end
                end
            end
        end
    end
    pointCache[key] = pts
    return pts
end

local function Nearest(sources, c, x, y)
    local best, bestD
    for _, s in ipairs(sources) do
        for _, p in ipairs(SourcePoints(s)) do
            if p.wc == c then
                local d = (p.wx - x) ^ 2 + (p.wy - y) ^ 2
                if not bestD or d < bestD then best, bestD = p, d end
            end
        end
    end
    if best then return best, math.sqrt(bestD) end
end

---------------------------------------------------------------------------
-- Javaslatok
---------------------------------------------------------------------------
-- Quest log: minden questnek egy "kovetkezo allomasa" van (hatralevo objective-ek vagy leadas).
-- Mohó utvonal: mindig a legkozelebbi allomas az elozotol.
local function BuildRoute(pc, px, py, maxN)
    local stops = {}
    for i = 1, NS.NumLogEntries() do
        local title, isHeader, qid, done = NS.GetLogEntry(i)
        if not isHeader and qid then
            local q = NS.GetQuestieQuest(qid)
            if q then
                local objs = NS.CollectTargets(q, done)
                local sources = {}
                for _, o in ipairs(objs) do
                    if not o.completed then
                        for _, s in ipairs(o.sources) do sources[#sources + 1] = s end
                    end
                end
                if #sources > 0 then
                    stops[#stops + 1] = { qid = qid, title = title, done = done, sources = sources, objs = objs }
                end
            end
        end
    end
    -- A "kovetkezo" nyillal atugrott questek (Planner\QuestNav.lua, karakterenkent mentve) az
    -- utvonal vegere kerulnek; ha csak ilyenek vannak, azok jonnek, ugyanugy legkozelebbi elol
    local deferred = NS.DeferredQuests and NS.DeferredQuests() or {}
    local later = {}
    for i = #stops, 1, -1 do
        if deferred[stops[i].qid] then
            stops[i].deferred = true
            later[#later + 1] = table.remove(stops, i)
        end
    end
    local route, cx, cy = {}, px, py
    local maxLen = maxN or ROUTE_LEN
    for _, list in ipairs({ stops, later }) do
        while #route < maxLen and #list > 0 do
            local bi, bp, bd
            for i, s in ipairs(list) do
                local p, d = Nearest(s.sources, pc, cx, cy)
                if p and (not bd or d < bd) then bi, bp, bd = i, p, d end
            end
            if not bi then break end
            local s = table.remove(list, bi)
            -- leg: az elozo allomastol (a sorrendhez); dist: tolad legvonalban (ezt mutatjuk)
            s.point, s.leg = bp, bd
            s.dist = math.sqrt((bp.wx - px) ^ 2 + (bp.wy - py) ^ 2)
            route[#route + 1] = s
            cx, cy = bp.wx, bp.wy
        end
    end
    return route
end

-- A kijelolt mellett: a quest log tobbi questjenek hatralevo mob-objective-jei, amiknek
-- van spawnja 'radius' yardon belul. Legkozelebbi elol, max 4.
NS.NearbyQuestTargets = function(exclude, radius)
    local pc, px, py = NS.PlayerWorldPos()
    if not pc then return {} end
    local out = {}
    for i = 1, NS.NumLogEntries() do
        local title, isHeader, qid, done = NS.GetLogEntry(i)
        if not isHeader and qid and qid ~= exclude and not done then
            local q = NS.GetQuestieQuest(qid)
            if q then
                for _, o in ipairs(NS.CollectTargets(q, false)) do
                    if not o.completed and not o.turnIn then
                        local npcs, names = {}, {}
                        for _, s in ipairs(o.sources) do
                            if s.isNpc and s.name then npcs[#npcs + 1] = s; names[#names + 1] = s.name end
                        end
                        if #npcs > 0 then
                            local _, d = Nearest(npcs, pc, px, py)
                            if d and d <= radius then
                                out[#out + 1] = { qid = qid, title = title, desc = o.desc, names = names, dist = d, obj = o }
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.dist < b.dist end)
    for i = #out, 5, -1 do out[i] = nil end
    return out
end

local function IsDone(qid)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(qid) then return true end
    if IsQuestFlaggedCompleted and IsQuestFlaggedCompleted(qid) then return true end
    local db = _G.Questie and Questie.db and Questie.db.char
    return db and type(db.complete) == "table" and db.complete[qid] and true or false
end

NS.QuestIsDone = IsDone

-- Legkozelebbi NPC egy tipusbol (Questie Townsfolk): "Repair", "Banker", "Innkeeper" a
-- Townsfolk modulbol, "Ammo", "Food", "Drink" a karakter vendor listajabol. A sajat
-- frakciodhoz baratsagosak kozul, ugyanazon a kontinensen. Forras lista tipusonkent egyszer.
local folkCache = {}
local function FolkIds(kind)
    if kind == "Ammo" or kind == "Food" or kind == "Drink" then
        local db = _G.Questie and Questie.db and Questie.db.char
        return db and type(db.vendorList) == "table" and db.vendorList[kind]
    end
    local T = NS.Module("Townsfolk")
    if kind == "Class Trainer" then
        -- a sajat classod trainerei (Questie: classSpecificTownsfolk[CLASS]["Class Trainer"])
        local cls = select(2, UnitClass("player"))
        local c = T and type(T.classSpecificTownsfolk) == "table" and T.classSpecificTownsfolk[cls]
        return c and c["Class Trainer"]
    end
    if kind == "Stable Master" then
        local c = T and type(T.classSpecificTownsfolk) == "table" and T.classSpecificTownsfolk.HUNTER
        return (c and c["Stable Master"]) or (T and type(T.townsfolk) == "table" and T.townsfolk["Stable Master"])
    end
    -- szakma trainer: "Prof:<profession id>" (Questie professionTrainers)
    local prof = tonumber(kind:match("^Prof:(%d+)$"))
    if prof then
        return T and type(T.professionTrainers) == "table" and T.professionTrainers[prof]
    end
    return T and type(T.townsfolk) == "table" and T.townsfolk[kind]
end
---------------------------------------------------------------------------
-- Tanult arusok: a Questie nem ismer minden (pl. WoW: Forever-only) arust. Amit latunk, azt
-- megjegyezzuk (account-wide, QuestFocusDB.learnedVendors[npcId]):
--   - MERCHANT_SHOW: az arus ablaka nyitva -> a jatekos pozicioja (mellette allsz), javit-e
--     (CanMerchantRepair); "visited".
--   - target / mouseover: barati NPC arus-cimmel a tooltip 2. soraban (<Armorer>, <General Goods>,
--     ...), interakcios tavon belul -> a jatekos pozicioja kozelites; "seen".
--   - ha a Questie ismeri az NPC-t (spawn koordinatakkal), azokat hasznaljuk.
-- A legkozelebbi arus keresese (Sell / Repair) ezeket is nezi a Questie listak mellett.
-- Secret ertekek: a GUID / nevet NS.SafeUnitGUID / SafeUnitName adja (titkos -> nil).
---------------------------------------------------------------------------
local VENDOR_TITLES = { "armorer", "weaponsmith", "blacksmith", "merchant", "goods", "supplies", "vendor", "trader",
    "food", "drink", "bowyer", "gunsmith", "baker", "butcher", "grocer", "innkeeper", "reagent", "poison", "wine",
    "tradesman", "tradeswoman", "outfitter", "provision", "quartermaster", "fishmonger", "cook", "brew" }
local REPAIR_TITLES = { "armorer", "weaponsmith", "blacksmith", "smith" }
local function TitleMatch(title, list)
    title = title:lower()
    for _, w in ipairs(list) do if title:find(w, 1, true) then return true end end
    return false
end

local function NpcIdFromGUID(guid)
    if type(guid) ~= "string" then return end
    local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)")
    if kind == "Creature" or kind == "Vehicle" then return tonumber(id) end
end

-- a tooltip 2. sora (NPC cim), titkos szoveg eseten nil
local scanTip
local function UnitTitle(unit)
    local text
    if C_TooltipInfo and type(C_TooltipInfo.GetUnit) == "function" then
        local ok, data = pcall(C_TooltipInfo.GetUnit, unit)
        local line = ok and type(data) == "table" and type(data.lines) == "table" and data.lines[2]
        text = line and line.leftText
    else
        if not scanTip then
            scanTip = CreateFrame("GameTooltip", "AdventurersKitScanTip", UIParent, "GameTooltipTemplate")
        end
        scanTip:SetOwner(UIParent, "ANCHOR_NONE")
        pcall(scanTip.SetUnit, scanTip, unit)
        local fs = _G["AdventurersKitScanTipTextLeft2"]
        text = fs and fs:GetText()
        scanTip:Hide()
    end
    if NS.IsSecret(text) or type(text) ~= "string" then return end
    return text
end

local function PlayerMapPos()
    local map = C_Map.GetBestMapForUnit("player")
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return end
    local x, y = pos:GetXY()
    if not (x and y) or (x == 0 and y == 0) then return end
    return map, x * 100, y * 100
end

-- unit: "npc" (arus ablak), "target", "mouseover"; visited: az arus ablak nyitva volt
local function LearnVendor(unit, visited, repair)
    if not QuestFocusDB then return end
    local guid = NS.SafeUnitGUID(unit)
    local id = NpcIdFromGUID(guid)
    if not id then return end
    local name = NS.SafeUnitName(unit)
    local map, x, y = PlayerMapPos()
    if not (name and map) then return end
    local db = QuestFocusDB.learnedVendors or {}
    QuestFocusDB.learnedVendors = db
    local v = db[id]
    if v and v.visited and not visited then return end -- a latogatott (pontos) adat marad
    local fac = UnitFactionGroup(unit)
    if NS.IsSecret(fac) then fac = nil end
    db[id] = { name = name, map = map, x = math.floor(x * 10 + 0.5) / 10, y = math.floor(y * 10 + 0.5) / 10,
        repair = repair or (v and v.repair) or false, visited = visited or nil,
        faction = (fac == "Alliance" or fac == "Horde") and fac or nil, t = time and time() or 0 }
    if not v then NS.Debug("city", "learned vendor %s (%d) %s at map %d %.1f, %.1f", name, id, visited and "visited" or "seen", map, x, y) end
    return db[id]
end
NS.LearnVendor = LearnVendor

-- target / mouseover: barati, nem jatekos NPC arus-cimmel, interakcios tavon belul (csak harcon kivul)
local function ObserveVendor(unit)
    if InCombatLockdown() or not UnitExists(unit) or UnitIsPlayer(unit) or UnitCanAttack("player", unit) then return end
    if CheckInteractDistance and not CheckInteractDistance(unit, 4) then return end -- ~28 yd: a pozicio jo kozelites
    local title = UnitTitle(unit)
    if not title or not TitleMatch(title, VENDOR_TITLES) then return end
    return LearnVendor(unit, false, TitleMatch(title, REPAIR_TITLES))
end
NS.ObserveVendor = ObserveVendor

local vendorEv = CreateFrame("Frame")
for _, e in ipairs({ "MERCHANT_SHOW", "PLAYER_TARGET_CHANGED", "UPDATE_MOUSEOVER_UNIT" }) do pcall(vendorEv.RegisterEvent, vendorEv, e) end
vendorEv:SetScript("OnEvent", function(_, event)
    if event == "MERCHANT_SHOW" then
        LearnVendor("npc", true, CanMerchantRepair and CanMerchantRepair() and true or false)
    elseif event == "PLAYER_TARGET_CHANGED" then
        ObserveVendor("target")
    else
        ObserveVendor("mouseover")
    end
end)

-- a tanult arusok mint forras lista (repairOnly: csak javitok); a Questie spawnokat elonyben
local function LearnedSources(repairOnly)
    local out = {}
    local db = QuestFocusDB and QuestFocusDB.learnedVendors
    if type(db) ~= "table" then return out end
    local my = UnitFactionGroup("player")
    for id, v in pairs(db) do
        if type(v) == "table" and (not repairOnly or v.repair) and (not v.faction or v.faction == my) then
            local npc = NS.GetNPC and NS.GetNPC(id)
            if npc and type(npc.spawns) == "table" and next(npc.spawns) then
                out[#out + 1] = { id = id, name = v.name or npc.name, spawns = npc.spawns, isNpc = true }
            elseif v.map and v.x and v.y then
                out[#out + 1] = { id = "learned" .. id, name = v.name, map = v.map, x = v.x, y = v.y }
            end
        end
    end
    return out
end

local function NearestLearned(repairOnly, pc, px, py)
    local best, bestD
    for _, s in ipairs(LearnedSources(repairOnly)) do
        local p, d
        if s.spawns then
            p, d = Nearest({ s }, pc, px, py)
        else
            local wc, wx, wy = NS.WorldPos(s.map, s.x / 100, s.y / 100)
            if wc == pc and wx then
                p = { map = s.map, x = s.x, y = s.y, wc = wc, wx = wx, wy = wy, name = s.name }
                d = math.sqrt((wx - px) ^ 2 + (wy - py) ^ 2)
            end
        end
        if p and (not bestD or d < bestD) then best, bestD = p, d end
    end
    return best, bestD
end
NS.NearestLearnedVendor = function(repairOnly)
    local pc, px, py = NS.PlayerWorldPos()
    if not pc then return end
    return NearestLearned(repairOnly, pc, px, py)
end

local QuestieTownsfolk -- lent
NS.NearestTownsfolk = function(kind)
    -- eladas (tele taska): a kozelebbi a javitok (armorer), a kaja arusok es a tanult arusok kozul
    if kind == "Sell" then
        local p1, d1 = NS.NearestTownsfolk("Repair")
        local p2, d2 = QuestieTownsfolk("Food")
        local p3, d3 = NS.NearestLearnedVendor(false)
        local best, bestD = p1, d1
        if p2 and (not best or (d2 or 1e9) < (bestD or 1e9)) then best, bestD = p2, d2 end
        if p3 and (not best or (d3 or 1e9) < (bestD or 1e9)) then best, bestD = p3, d3 end
        return best, bestD
    end
    local p, d = QuestieTownsfolk(kind)
    if kind == "Repair" then
        local p2, d2 = NS.NearestLearnedVendor(true)
        if p2 and (not p or (d2 or 1e9) < (d or 1e9)) then return p2, d2 end
    end
    return p, d
end
QuestieTownsfolk = function(kind)
    local pc, px, py = NS.PlayerWorldPos()
    if not pc then return end
    local src = folkCache[kind]
    if not src then
        local ids = FolkIds(kind)
        if type(ids) ~= "table" or #ids == 0 then return end -- meg nem toltotte be a Questie
        local fac = UnitFactionGroup("player") == "Alliance" and "A" or "H"
        src = {}
        for _, id in ipairs(ids) do
            local npc = NS.GetNPC(id)
            local f = npc and npc.friendlyToFaction
            if npc and type(npc.spawns) == "table" and (not f or f == "AH" or f == fac) then
                src[#src + 1] = { id = id, name = npc.name, spawns = npc.spawns, isNpc = true }
            end
        end
        folkCache[kind] = src
    end
    return Nearest(src, pc, px, py)
end

local starterCache = {} -- qid -> quest giver forrasok
local function QuestStarters(qid, q)
    local sources = starterCache[qid]
    if sources then return sources end
    sources = {}
    starterCache[qid] = sources
    for _, id in ipairs(type(q.Starts.NPC) == "table" and q.Starts.NPC or {}) do
        local npc = NS.GetNPC(id)
        if npc then sources[#sources + 1] = { id = id, name = npc.name, spawns = npc.spawns, isNpc = true } end
    end
    for _, id in ipairs(type(q.Starts.GameObject) == "table" and q.Starts.GameObject or {}) do
        local obj = NS.GetObject(id)
        if obj then sources[#sources + 1] = { id = id, name = obj.name, spawns = obj.spawns, isNpc = false } end
    end
    return sources
end

-- Felveheto-e most (nincs a logban, nincs kesz, szintsavban); a zona ajanlo is ezt hasznalja
local function PickupOk(qid, q, inLog, level, below, above)
    if not q or inLog[qid] or IsDone(qid) then return false end
    local ql = tonumber(q.level) or 0
    return type(q.Starts) == "table" and not q.isHidden
        and (q.requiredLevel or 0) <= level
        and (ql <= 0 or (ql >= level - below and ql <= level + above))
end

local function BuildPickups(pc, px, py, maxN)
    local AQ = NS.Module("AvailableQuests")
    local avail = AQ and AQ.__availableQuests
    if type(avail) ~= "table" then return {} end
    local QP = NS.Module("QuestiePlayer")
    local inLog = QP and QP.currentQuestlog or {}
    local level = UnitLevel("player") or 1
    -- Szintsav: a quest szintje a sajatodnal max 2-vel kisebb, max 10-zel nagyobb (allithato)
    local below = tonumber(QuestFocusDB.pickupBelow) or 2
    local above = tonumber(QuestFocusDB.pickupAbove) or 10
    local list = {}
    for qid in pairs(avail) do
        local q = NS.GetQuestieQuest(qid)
        if PickupOk(qid, q, inLog, level, below, above) then
            local p, d = Nearest(QuestStarters(qid, q), pc, px, py)
            if p then list[#list + 1] = { qid = qid, name = q.name, level = q.level, point = p, dist = d, quest = q } end
        end
    end
    table.sort(list, function(a, b) return a.dist < b.dist end)
    for i = #list, (maxN or PICKUP_LEN) + 1, -1 do list[i] = nil end
    return list
end

-- Felveheto quest becsult hossza (a DB-ben nincs darabszam, ezert durva becsles):
-- mob objective ~8 kill, item ~6 db (drop rate-tel), object ~30 mp, egyeb/beszelgetes ~1 perc.
-- Ha nem lehet ertelmesen becsulni (battleground, honor mark, olyan item, aminek nem
-- ismerjuk a forrasat), nil-t ad: inkabb "?" latszik, mint egy felrevezeto 3 perc.
local BG_ZONES = { [2597] = true, [3277] = true, [3358] = true } -- Alterac Valley, Warsong Gulch, Arathi Basin
local BG_SORTS = { [-25] = true }                                -- QuestSort: Battlegrounds
local BG_ITEMS = { [20558] = true, [20559] = true, [20560] = true } -- WSG / AB / AV Mark of Honor

-- Dungeon / raid questek: a Questie zoneOrSort a dungeon area ID-ja. Teljes nev + raid-e.
local DUNGEONS = {
    [2437] = "Ragefire Chasm", [718] = "Wailing Caverns", [1581] = "The Deadmines", [209] = "Shadowfang Keep",
    [719] = "Blackfathom Deeps", [717] = "The Stockade", [133] = "Gnomeregan", [491] = "Razorfen Kraul",
    [796] = "Scarlet Monastery", [722] = "Razorfen Downs", [1337] = "Uldaman", [1176] = "Zul'Farrak",
    [2100] = "Maraudon", [1477] = "Sunken Temple", [1584] = "Blackrock Depths", [1583] = "Blackrock Spire",
    [2557] = "Dire Maul", [2057] = "Scholomance", [2017] = "Stratholme",
    -- a Questie ezeknel mas area ID-t ad a questeknek (Zones\dungeons.lua: "quests are 1717")
    [1717] = "Razorfen Kraul", [1517] = "Uldaman", [978] = "Zul'Farrak", [1417] = "Sunken Temple",
    [721] = "Gnomeregan",
    -- Forever sajat dungeonjai, amiket a Questie Forever tablaja ismer (a tobbi: quest ID alapjan)
    [16919] = "Hall of Thanes", [16611] = "Ruins of Lordaeron", [16732] = "Excavation Site: Wetlands",
    [16544] = "City of Dalaran",
}
local RAIDS = {
    [2717] = "Molten Core", [2159] = "Onyxia's Lair", [1977] = "Zul'Gurub", [2677] = "Blackwing Lair",
    [3429] = "Ruins of Ahn'Qiraj", [3428] = "Temple of Ahn'Qiraj", [3456] = "Naxxramas",
}
local function QuestDungeon(q, qid)
    if type(q) ~= "table" then return end
    -- Forever dungeon quest (Planner\DungeonQuests.lua): a zoneOrSort-ja a kulso zona
    local fq = NS.ForeverDungeonQuest and NS.ForeverDungeonQuest(qid or q.Id or q.id)
    if fq then return fq[1], false end
    local zs = tonumber(q.zoneOrSort)
    if not zs then return end
    local name = DUNGEONS[zs]
    if name then
        -- tobb szarnyu dungeon (Planner\DungeonWings.lua): a quest szarnya(i); quest nelkul
        -- (csak zoneOrSort) a szulo dungeon neve
        local id = qid or q.Id or q.id
        if id and NS.DungeonWingsOf and NS.DungeonWingsOf(name) then
            local wings = NS.QuestWings(q, id, name)
            return wings[1], false, wings
        end
        return name, false
    end
    if RAIDS[zs] then return RAIDS[zs], true end
end
NS.QuestDungeon = QuestDungeon
-- A szulo dungeon (szarny nelkul), pl. "Scarlet Monastery"
NS.QuestDungeonParent = function(q, qid)
    local name, raid = QuestDungeon(q, qid)
    return (NS.WingParent and NS.WingParent(name)) or name, raid
end
-- Listasor cimke: |cffff7040[Dungeon: Wailing Caverns]|r (raidnel lila); a sor elejere
-- kerul (a hosszu quest nev a vegen vagodik le, igy a cimke mindig latszik)
NS.DungeonTag = function(q, qid)
    local name, raid = QuestDungeon(q, qid)
    if not name then return "" end
    return raid and ("|cffc070ff[" .. L["Raid"] .. ": " .. name .. "]|r ")
        or ("|cffff7040[" .. L["Dungeon"] .. ": " .. name .. "]|r ")
end
local function EstimateQuestTime(q)
    if type(q) ~= "table" then return nil, "?" end
    local zs = tonumber(q.zoneOrSort)
    if zs and (BG_ZONES[zs] or BG_SORTS[zs]) then return nil, "battleground" end
    local pace = KillPace()
    local DB = NS.Module("QuestieDB")
    local total, any = 0, false
    for _, o in ipairs(type(q.ObjectiveData) == "table" and q.ObjectiveData or {}) do
        any = true
        if o.Type == "monster" or o.Type == "killcredit" then
            total = total + 8 * pace
        elseif o.Type == "item" then
            if BG_ITEMS[o.Id] then return nil, "battleground" end
            local best, fromObject
            if DB and type(DB.GetItem) == "function" then
                local ok, item = pcall(DB.GetItem, DB, o.Id)
                if ok and type(item) == "table" and type(item.Sources) == "table" then
                    for _, src in ipairs(item.Sources) do
                        if src.Type == "monster" and not src.Vendor and type(DB.GetItemDroprate) == "function" then
                            local ok2, rate = pcall(DB.GetItemDroprate, o.Id, src.Id)
                            if ok2 and type(rate) == "table" then rate = rate[1] end
                            rate = tonumber(rate)
                            if rate and rate > 0 and (not best or rate > best) then best = rate end
                        elseif src.Type == "object" then
                            fromObject = true
                        end
                    end
                end
            end
            if best then
                total = total + (6 * 100 / math.min(best, 100)) * pace
            elseif fromObject then
                total = total + 6 * 30
            else
                -- nem tudjuk, honnan jon (vendor, crafting, BG, mas quest jutalma...)
                return nil, "unknown source"
            end
        elseif o.Type == "object" then
            total = total + 30
        else
            total = total + 60
        end
    end
    if not any then total = 60 end -- beszelgetos / kezbesito quest
    return total
end
NS.EstimateQuestTime = EstimateQuestTime

---------------------------------------------------------------------------
-- Quest item a bankban: a bank tartalmat csak nyitott banknal lehet olvasni, ezert a
-- Bags modul pillanatkepet ment rola karakterenkent (NS.CharDB().bankSnap = { t, items =
-- { [itemID] = db } }). Ha egy questhez nalad kell lennie egy itemnek (a quest adta / hasznalni
-- kell: sourceItemId, requiredSourceItems; vagy gyujtendo / leadando item objective), de a
-- taskadban nincs eleg, a bankban viszont van, szolunk: a panelen, az utvonalon es a varosban.
---------------------------------------------------------------------------
NS.BankSnapshot = function()
    local s = NS.CharDB and NS.CharDB().bankSnap
    return type(s) == "table" and type(s.items) == "table" and s or nil
end

-- qid -> lista { { id, name, need, have, bank }, ... } (ures, ha nincs ilyen)
NS.QuestBankItems = function(qid)
    local out = {}
    local snap = qid and NS.BankSnapshot()
    if not snap then return out end
    local q = NS.GetQuestieQuest and NS.GetQuestieQuest(qid)
    if not q then return out end
    local GetCount = NS.SafeItem and NS.SafeItem.GetItemCount or GetItemCount
    local seen = {}
    local function check(id, need)
        id = tonumber(id)
        if not id or id <= 0 or seen[id] then return end
        seen[id] = true
        local bank = tonumber(snap.items[id]) or 0
        if bank <= 0 then return end
        local have = GetCount(id) or 0 -- csak a taska (a bank nelkul)
        if have >= need then return end
        local name = (NS.SafeItem and NS.SafeItem.GetItemInfo(id)) or ("item " .. id)
        out[#out + 1] = { id = id, name = name, need = need, have = have, bank = bank }
    end
    if tonumber(q.sourceItemId) and q.sourceItemId > 0 then check(q.sourceItemId, 1) end
    for _, id in pairs(q.requiredSourceItems or {}) do check(id, 1) end
    for _, o in pairs(q.Objectives or {}) do
        if type(o) == "table" and o.Type == "item" and o.Id then check(o.Id, tonumber(o.Needed) or 1) end
    end
    return out
end

-- a quest log osszes questjere: { { id, name, ..., qid, title } } (egy item egyszer)
NS.BankNeededItems = function()
    local out, seen = {}, {}
    if not (NS.BankSnapshot() and NS.NumLogEntries) then return out end
    for i = 1, NS.NumLogEntries() do
        local title, isHeader, qid = NS.GetLogEntry(i)
        if not isHeader and qid and qid > 0 then
            for _, e in ipairs(NS.QuestBankItems(qid)) do
                if not seen[e.id] then
                    seen[e.id] = true
                    e.qid, e.title = qid, title
                    out[#out + 1] = e
                end
            end
        end
    end
    return out
end

-- rovid szoveg: "Relic, Letter (+1)"
NS.BankItemsText = function(list)
    local names = {}
    for i, e in ipairs(list) do
        if i > 2 then names[#names + 1] = ("(+%d)"):format(#list - 2) break end
        names[#names + 1] = e.name
    end
    return table.concat(names, ", ")
end
NS.BANK_ICON = "|TInterface\\Minimap\\Tracking\\Banker:12:12|t"


-- belso exportok a tobbi core fajlnak
NS.P.BuildPickups, NS.P.BuildRoute, NS.P.EstimateQuestTime, NS.P.Nearest = BuildPickups, BuildRoute, EstimateQuestTime, Nearest
NS.P.SourcePoints, NS.P.QuestStarters, NS.P.PickupOk = SourcePoints, QuestStarters, PickupOk
