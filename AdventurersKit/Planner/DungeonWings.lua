-- Tobb szarnyu dungeonok: a Questie egy dungeonkent tarolja oket (pl. a Scarlet Monastery
-- minden questje zoneOrSort 796), pedig a szarnyak kulon instance-ok, sajat szintsavval,
-- bejarattal, bossokkal es questekkel. Itt bontjuk szet:
--   - a szarnyak sorrendje es szintsavja (a ForeverDungeonJournal adataibol masolva),
--   - a questek szarnyai (a Journal szarny-listaibol masolva; ami nincs benne: az objective
--     mobjai / targyai alapjan: szarny boss (Planner\DungeonBosses.lua) vagy a Questie szarny
--     area ID-ja a spawnban; ha igy sem derul ki: minden szarny, hogy ne maradjon ki),
--   - a szarny felismerese bent: alzona neve (GetSubZoneText), vagy egy szarny boss a celpont /
--     nameplate. A kliens a szarnyakat egy instance nevvel / ID-val adja (pl. "Scarlet Monastery").
-- A Maraudon (lila / narancs / belso resz) egy instance, egy listaval: nem bontjuk.
local ADDON_NAME, NS = ...

local WINGS = {
    ["Scarlet Monastery"] = { "Scarlet Monastery: Graveyard", "Scarlet Monastery: Library", "Scarlet Monastery: Armory",
        "Scarlet Monastery: Cathedral" },
    ["Dire Maul"] = { "Dire Maul: East", "Dire Maul: West", "Dire Maul: North" },
    ["Stratholme"] = { "Stratholme: Living", "Stratholme: Undead" },
    ["Blackrock Spire"] = { "Lower Blackrock Spire", "Upper Blackrock Spire" },
}

-- lo, hi: szintsav; quests: quest ID-k; areas: a Questie szarny area ID-jai (spawnoknal);
-- subzones: alzona nevek bent
local INFO = {
    ["Scarlet Monastery: Graveyard"] = { lo = 30, hi = 38,
        quests = { 1051, 1113, 78699 },
        areas = {},
        subzones = { "Chamber of Atonement", "Forlorn Cloister", "Honor's Tomb" } },
    ["Scarlet Monastery: Library"] = { lo = 33, hi = 41,
        quests = { 1050, 96800, 1049, 1394, 1048, 6141, 1053, 1113, 78699, 1951 },
        areas = { 10008 },
        subzones = { "Huntsman's Cloister", "Gallery of Treasures", "Athenaeum" } },
    ["Scarlet Monastery: Armory"] = { lo = 36, hi = 44,
        quests = { 1048, 6141, 1053, 1113 },
        areas = { 10009 },
        subzones = { "Training Grounds", "Footman's Armory", "Crusader's Armory", "Hall of Champions" } },
    ["Scarlet Monastery: Cathedral"] = { lo = 38, hi = 46,
        quests = { 1048, 6141, 1053, 1113, 79946, 79963, 79970 },
        areas = { 10010 },
        subzones = { "Chapel Gardens", "Crusader's Chapel" } },
    ["Dire Maul: East"] = { lo = 54, hi = 60,
        quests = { 7441, 7494, 7488, 7492, 7489, 5526, 7463 },
        areas = { 10026, 10027 },
        subzones = { "Warpwood Quarter", "The Hidden Reach", "The Conservatory", "The Shrine of Eldretharr" } },
    ["Dire Maul: West"] = { lo = 56, hi = 60,
        quests = { 7461, 7481, 7482, 5250, 5247, 7643, 7703, 7631 },
        areas = { 10023, 10024, 10025 },
        subzones = { "Capital Gardens", "Court of the Highborne", "Prison of Immol'thar" } },
    ["Dire Maul: North"] = { lo = 56, hi = 60,
        quests = { 7703, 5525, 5518, 7482, 7481, 7506, 7503, 7500, 7501, 7504, 7498, 7505, 7502, 7499, 7507, 7483,
            7484, 7485 },
        areas = { 10022 },
        subzones = { "Gordok Commons", "Halls of Destruction", "Gordok's Seat" } },
    ["Stratholme: Living"] = { lo = 58, hi = 60,
        quests = { 5251, 5262, 5212, 5243, 5214, 5848, 5122, 5281, 5282 },
        areas = {},
        subzones = { "King's Square", "Market Row", "Crusaders' Square", "Festival Lane", "Elders' Square",
            "The Scarlet Bastion", "The Hall of Lights", "The Crimson Throne" } },
    ["Stratholme: Undead"] = { lo = 58, hi = 60,
        quests = { 5263, 5213, 5281, 5282, 5961, 6163, 5125, 8945, 5463 },
        areas = { 10001 },
        subzones = { "The Gauntlet", "Slaughter Square", "The Slaughter House" } },
    ["Lower Blackrock Spire"] = { lo = 55, hi = 60,
        quests = { 4742, 5001, 4982, 5081, 4903, 4701, 4724, 4729, 4862, 4866, 4867, 5089, 4788 },
        areas = { 10003, 10004, 10005, 10006 },
        subzones = { "Hordemar City", "Tazz'Alor", "Skitterweb Tunnels", "Halycon's Lair", "Mok'Doom" } },
    ["Upper Blackrock Spire"] = { lo = 59, hi = 60,
        quests = { 4743, 7761, 4735, 5102, 4974, 6569, 6502, 6602, 5127, 4766, 4764, 4769, 4768, 5047, 5160 },
        areas = { 10007 },
        subzones = { "Dragonspire Hall", "Hall of Blackhand", "Blackrock Stadium", "The Rookery", "Chamber of Battle" } },
}

local parentOf, qset, areaWing, subWing = {}, {}, {}, {}
for parent, list in pairs(WINGS) do
    for _, w in ipairs(list) do
        parentOf[w] = parent
        local i = INFO[w]
        qset[w] = {}
        for _, id in ipairs(i.quests) do qset[w][id] = true end
        for _, a in ipairs(i.areas) do areaWing[a] = w end
        for _, s in ipairs(i.subzones) do subWing[s:lower()] = w end
    end
end

NS.DungeonWingList = WINGS
NS.DungeonWingsOf = function(parent) return parent and WINGS[parent] end
NS.WingParent = function(name) return name and parentOf[name] end
NS.WingInfo = function(name) return name and INFO[name] end

-- A szarny tabla szerint melyik szarny(ak) questje (sorrendben), vagy nil
NS.WingsOfQuestId = function(qid)
    qid = tonumber(qid)
    if not qid then return end
    local out
    for _, parent in ipairs({ "Scarlet Monastery", "Dire Maul", "Stratholme", "Blackrock Spire" }) do
        for _, w in ipairs(WINGS[parent]) do
            if qset[w][qid] then out = out or {}; out[#out + 1] = w end
        end
    end
    return out
end
NS.WingQuestIds = function(wing) return wing and qset[wing] end
-- Rovid szarny nevek listaja: "Armory, Cathedral" (a "Scarlet Monastery: " elotag nelkul)
NS.WingShortList = function(list)
    local out = {}
    for _, w in ipairs(list or {}) do out[#out + 1] = (w:match("^.-:%s*(.+)$") or w) end
    return table.concat(out, ", ")
end

-- Egy NPC melyik szarnyban van: szarny boss (ID / nev), vagy a spawnja szarny area-ban
local function WingOfNpc(parent, id, name)
    for _, w in ipairs(WINGS[parent] or {}) do
        for _, b in ipairs((NS.DungeonBosses or {})[w] or {}) do
            if (id and b[2] == id) or (name and b[1] == name) then return w end
        end
    end
    local npc = id and NS.GetNPC and NS.GetNPC(id)
    for area in pairs(npc and type(npc.spawns) == "table" and npc.spawns or {}) do
        local w = areaWing[area]
        if w and parentOf[w] == parent then return w end
    end
end

-- Egy objective forrasanak (CollectTargets source) szarnya
NS.WingOfSource = function(parent, src)
    if not (parent and src) then return end
    if src.isNpc ~= false then
        local w = WingOfNpc(parent, src.id, src.name)
        if w then return w end
    end
    for area in pairs(type(src.spawns) == "table" and src.spawns or {}) do
        local w = areaWing[area]
        if w and parentOf[w] == parent then return w end
    end
end

-- Egy quest szarnyai a szarny sorrendjeben (legalabb egy). Gyorsitotar quest ID szerint.
local cache = {}
NS.QuestWings = function(q, qid, parent)
    local wings = WINGS[parent]
    if not wings then return end
    qid = tonumber(qid or (type(q) == "table" and (q.Id or q.id)))
    if qid and cache[qid] then return cache[qid] end
    local set = {}
    for _, w in ipairs(wings) do if qid and qset[w][qid] then set[w] = true end end
    if not next(set) and type(q) == "table" then
        local DB = NS.Module and NS.Module("QuestieDB")
        for _, o in ipairs(type(q.ObjectiveData) == "table" and q.ObjectiveData or {}) do
            if o.Type == "monster" or o.Type == "killcredit" then
                local w = WingOfNpc(parent, tonumber(o.Id))
                if w then set[w] = true end
            elseif o.Type == "item" and DB and type(DB.GetItem) == "function" then
                local ok, it = pcall(DB.GetItem, DB, o.Id)
                for _, s in ipairs(ok and type(it) == "table" and type(it.Sources) == "table" and it.Sources or {}) do
                    if s.Type == "monster" then
                        local w = WingOfNpc(parent, tonumber(s.Id))
                        if w then set[w] = true end
                    end
                end
            end
        end
    end
    local out = {}
    for _, w in ipairs(wings) do if set[w] then out[#out + 1] = w end end
    if #out == 0 then for _, w in ipairs(wings) do out[#out + 1] = w end end
    if qid and type(q) == "table" then cache[qid] = out end
    return out
end
NS.ResetQuestWings = function() wipe(cache) end

-- Bent: melyik szarnyban vagy (alzona neve, vagy a celpont / nameplate egy szarny bossa).
-- parent: a szulo dungeon neve. A celpont alapjan talalt szarny megmarad (seen), amig ki nem lepsz.
local seen = {}
local function NpcIdOf(unit)
    local guid = unit and UnitGUID and UnitGUID(unit)
    local id = guid and guid:match("^%a+%-%d+%-%d+%-%d+%-%d+%-(%d+)")
    return tonumber(id)
end
NS.DetectWing = function(parent)
    if not WINGS[parent] then return end
    for _, f in ipairs({ GetSubZoneText, GetMinimapZoneText }) do
        local s = f and f()
        local w = s and subWing[s:lower()]
        if w and parentOf[w] == parent then seen[parent] = w return w, "subzone" end
    end
    for _, unit in ipairs({ "target", "mouseover", "focus" }) do
        if UnitExists and UnitExists(unit) then
            local w = WingOfNpc(parent, NpcIdOf(unit), UnitName and UnitName(unit))
            if w then seen[parent] = w return w, "npc" end
        end
    end
    if seen[parent] then return seen[parent], "seen" end
end
NS.ResetDetectedWings = function() wipe(seen) end
