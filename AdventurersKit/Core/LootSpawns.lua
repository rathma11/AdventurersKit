local ADDON_NAME, NS = ...
local L = NS.L
NS.C = NS.C or {}
local C = NS.C

---------------------------------------------------------------------------
-- Foldon levo quest objectek tanulasa lootbol (pl. WoW: Forever-only ladak, amiket a Questie
-- nem ismer: "Rog'mar Supply Crate").
--   - LOOT_OPENED / LOOT_READY: minden loot slotra GetLootSourceInfo(slot) adja a forras GUID-jat.
--     Ha az item egy quest log-beli quest item objective-je, es a forras "GameObject", a
--     jatekos helye (melletted van a lada) spawn pont lesz ehhez az objecthez es itemhez.
--   - Account-wide: QuestFocusDB.learnedObjects[objectId] = { name, items = { [itemId] = true },
--     pts = { { uiMap, x%, y% }, ... } }, ~5 yd-on belul nem dupla pont.
--   - A Questie forrasok melle kerulnek (Core\Questie.lua CollectTargets): a marker es a panel
--     ugyanugy hasznalja, mint a Questie spawnjait.
--   - A kilootolt pont LOOT_VISIT_R yd-on belul VISIT_TTL ideig kimarad (Core\Map.lua), a marker
--     a kovetkezo ladara lep.
-- Mobbol esett quest item: csak naplozzuk (Debug "marker"), a mob-drop forrast a Questie adja.
-- Secret ertekek: a GUID / link / nev NS.IsSecret-tel szurve (titkos -> kihagyjuk).
---------------------------------------------------------------------------
local DEDUP_YD = 5
local MAX_PTS = 80
NS.LOOT_VISIT_R = 10

local function DB()
    QuestFocusDB = QuestFocusDB or {}
    local t = QuestFocusDB.learnedObjects
    if type(t) ~= "table" then
        t = {}
        QuestFocusDB.learnedObjects = t
    end
    return t
end

-- "GameObject-0-1-2-3-<id>-<spawn>" -> "GameObject", id
local function GuidKind(guid)
    if type(guid) ~= "string" or NS.IsSecret(guid) then return end
    local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)")
    return kind, tonumber(id)
end
NS.LootGuidKind = GuidKind

-- quest log quest item objective-jei: itemId -> true
local function QuestItemIds()
    local out = {}
    for i = 1, C.NumLogEntries() do
        local _, isHeader, qid = C.GetLogEntry(i)
        if not isHeader and qid then
            local q = C.GetQuestieQuest(qid)
            if q and type(q.Objectives) == "table" then
                for _, o in pairs(q.Objectives) do
                    if type(o) == "table" and o.Type == "item" and tonumber(o.Id) then out[tonumber(o.Id)] = true end
                end
            end
        end
    end
    return out
end

-- a jatekos helye: uiMap, x%, y%, vilag koordinata
local function PlayerSpot()
    local map = C_Map.GetBestMapForUnit("player")
    if not map then return end
    local pos = C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return end
    local x, y = pos:GetXY()
    if not (x and y) or (x == 0 and y == 0) then return end
    local wc, wx, wy = C.WorldPos(map, x, y)
    return map, x * 100, y * 100, wc, wx, wy
end

-- Egy pont rogzitese; visszaadja, hogy uj pont lett-e
local function Learn(objectId, itemId, name, map, x, y, wc, wx, wy)
    local db = DB()
    local e = db[objectId]
    if type(e) ~= "table" then
        e = { items = {}, pts = {} }
        db[objectId] = e
    end
    e.items = e.items or {}
    e.pts = e.pts or {}
    e.items[itemId] = true
    if name and not e.name then e.name = name end
    for _, p in ipairs(e.pts) do
        if p[1] == map then
            local pc, px, py = C.WorldPos(p[1], p[2] / 100, p[3] / 100)
            if pc and wc and pc == wc and (px - wx) ^ 2 + (py - wy) ^ 2 < DEDUP_YD * DEDUP_YD then return false end
            if not (pc and wc) and math.abs(p[2] - x) < 0.1 and math.abs(p[3] - y) < 0.1 then return false end
        end
    end
    e.pts[#e.pts + 1] = { map, math.floor(x * 100 + 0.5) / 100, math.floor(y * 100 + 0.5) / 100 }
    while #e.pts > MAX_PTS do table.remove(e.pts, 1) end
    return true
end
NS.LearnObjectSpawn = Learn

-- Forras lista egy itemhez (Core\Questie.lua): a Questie forrasokkal azonos alak, de a spawns
-- kulcsa "ui<uiMap>" (Core\Map.lua UiMapFromArea ezt ismeri)
NS.LearnedObjectSources = function(itemId)
    local out = {}
    local db = QuestFocusDB and QuestFocusDB.learnedObjects
    if type(db) ~= "table" or not itemId then return out end
    for objectId, e in pairs(db) do
        if type(e) == "table" and type(e.items) == "table" and e.items[itemId] and type(e.pts) == "table" and #e.pts > 0 then
            local spawns = {}
            for _, p in ipairs(e.pts) do
                local k = "ui" .. tostring(p[1])
                spawns[k] = spawns[k] or {}
                spawns[k][#spawns[k] + 1] = { p[2], p[3] }
            end
            out[#out + 1] = { id = objectId, name = e.name, spawns = spawns, isNpc = false, learned = true }
        end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

local lastLoot = 0
local function OnLoot()
    if not (GetNumLootItems and GetLootSourceInfo and GetLootSlotLink) then return end
    local now = GetTime()
    if now - lastLoot < 0.3 then return end -- LOOT_READY + LOOT_OPENED: egyszer
    lastLoot = now
    local n = GetNumLootItems() or 0
    if n == 0 then return end
    local wanted = QuestItemIds()
    local map, x, y, wc, wx, wy = PlayerSpot()
    local learnedNew, fromObject = false, false
    for slot = 1, n do
        local link = GetLootSlotLink(slot)
        local itemId = (type(link) == "string" and not NS.IsSecret(link)) and tonumber(link:match("item:(%d+)")) or nil
        if itemId and wanted[itemId] then
            local _, name = GetLootSlotInfo(slot)
            if NS.IsSecret(name) or type(name) ~= "string" then name = nil end
            local src = { GetLootSourceInfo(slot) }
            for i = 1, #src, 2 do
                local kind, id = GuidKind(src[i])
                if kind == "GameObject" and id and map then
                    fromObject = true
                    if Learn(id, itemId, name, map, x, y, wc, wx, wy) then learnedNew = true end
                    NS.Debug("marker", "loot: quest item %s (%s) from object %d at map %d %.1f, %.1f", tostring(name), itemId, id, map, x, y)
                elseif kind == "Creature" or kind == "Vehicle" then
                    NS.Debug("marker", "loot: quest item %s (%s) dropped by mob %s", tostring(name), itemId, tostring(id))
                end
            end
        end
    end
    if not fromObject then return end
    -- a kilootolt lada pontja kimarad, a marker a kovetkezore lep
    if wc and NS.MarkSpawnVisited then NS.MarkSpawnVisited({ wc = wc, wx = wx, wy = wy }, NS.LOOT_VISIT_R) end
    local st = C.state
    if not st.questId then return end
    if learnedNew and C.Refresh then C.Refresh(true) end
    local w = st.waypoint
    if w and w.spawn and w.wx and wc and w.wc == wc and (w.wx - wx) ^ 2 + (w.wy - wy) ^ 2 < 35 * 35
        and not InCombatLockdown() and C.MarkObjective then
        C.MarkObjective(w.objIndex)
    end
end

local f = CreateFrame("Frame")
pcall(f.RegisterEvent, f, "LOOT_OPENED")
pcall(f.RegisterEvent, f, "LOOT_READY")
f:SetScript("OnEvent", function()
    local ok, err = pcall(OnLoot)
    if not ok then NS.Debug("marker", "loot handler error: %s", tostring(err)) end
end)

-- Legkozelebbi meg nem lootolt foldi object a hatralevo objective-ekhez (UI\Panel.lua lablec)
NS.NearestObjectSpawn = function(objectives, onlyIndex)
    local sources = {}
    for i, o in ipairs(objectives or {}) do
        if (onlyIndex == nil or onlyIndex == i) and not o.completed and not o.turnIn then
            for _, s in ipairs(o.sources or {}) do
                if not s.isNpc then sources[#sources + 1] = s end
            end
        end
    end
    if #sources == 0 then return end
    local p, d = C.FindSpawnTarget(sources, true)
    if p and d then return p, d end
end