local ADDON_NAME, NS = ...
local L = NS.L
NS.C = NS.C or {}
local C = NS.C
local ApplyMacro, ClearWaypoint, CollectTargets, CurrentIcon, FindNearest, FindQuestInLog, GetLogEntry, GetQuestieQuest = C.ApplyMacro, C.ClearWaypoint, C.CollectTargets, C.CurrentIcon, C.FindNearest, C.FindQuestInLog, C.GetLogEntry, C.GetQuestieQuest
local ItemSourceLines, MarkObjective, Panel_Update, Print, QuestieAvailable, state, targetNames, UpdateMacro = C.ItemSourceLines, C.MarkObjective, C.Panel_Update, C.Print, C.QuestieAvailable, C.state, C.targetNames, C.UpdateMacro
local SetWaypoint, ZoneName = C.SetWaypoint, C.ZoneName

---------------------------------------------------------------------------
-- Kijeloles
---------------------------------------------------------------------------
local function Refresh(keepObjective)
    if not state.questId then return end
    local quest = GetQuestieQuest(state.questId)
    state.objectives = quest and CollectTargets(quest, state.isComplete) or {}
    -- escort quest: escort sor, vege pont marker, kudarcnal ujrakezdes (Core\Escort.lua)
    if NS.Escort then
        local ok, r = pcall(NS.Escort.Decorate, state.objectives)
        if ok and r then state.objectives = r end
    end
    if not keepObjective then state.objIndex = nil end
    if state.objIndex and not state.objectives[state.objIndex] then state.objIndex = nil end
    UpdateMacro()
    Panel_Update()
end

local function SelectObjective(i)
    state.objIndex = i
    UpdateMacro()
    Panel_Update()
    MarkObjective(i)
end

local function SelectQuest(questId, title, isComplete, mark)
    if not questId or questId == 0 then return end
    -- dungeon prep mod (Planner\Prep.lua): automatikus kijeloles nem veszi at a panelt; ha te
    -- kattintasz egy questre, a prep mod veget er
    if NS.PrepBlocksSelect and NS.PrepBlocksSelect(mark) then return end
    if not QuestieAvailable() then
        Print(L["Questie is not loaded, without it I don't know where the mobs are."])
    end
    -- Egy kattintasra tobb hook is lefuthat (gomb + C_QuestLog): csak egyszer jeloljunk
    local now = GetTime()
    if mark and state.lastMarkQuest == questId and state.lastMarkTime and now - state.lastMarkTime < 0.5 then
        mark = false
    end
    if mark then state.lastMarkQuest, state.lastMarkTime = questId, now end
    local changed = questId ~= state.questId
    local hadQuest = state.questId ~= nil -- belepeskori visszaallitasnal (nem volt elotte) nem jelolunk
    if changed then
        NS.Debug("quest", "focus %s -> %s (%s)%s%s", tostring(state.questId), tostring(questId), tostring(title),
            isComplete and ", turn-in" or "", mark and ", by click" or ", automatic")
    end
    if changed then state.extra, state.nearTurnIns = nil, nil end -- a ticker 3 mp-en belul ujraszamolja
    -- elozmeny a "vissza" nyilnak (Planner\QuestNav.lua): a quest, amirol most ellepsz
    if changed and hadQuest and NS.OnFocusLeave then pcall(NS.OnFocusLeave, state.questId) end
    state.questId = questId
    state.title = title or state.title
    state.isComplete = isComplete and true or false
    -- ha atugrott quest volt (Planner\QuestNav.lua), mar nem az: te valasztottad
    if NS.OnFocusEnter then pcall(NS.OnFocusEnter, questId) end
    QuestFocusDB.lastQuest = questId
    if mark then QuestFocusDB.hidePanel = false end -- kattintasra a bezart panel visszajon
    -- kattintasra a belepeskori varakozas (UI\Panel.lua) se tartsa vissza a panelt
    if mark and NS.ReleasePanelHold then NS.ReleasePanelHold() end
    -- kattintassal valasztott quest a farm nezetrol a questre valt (Planner\Farm.lua; a session fut tovabb)
    if mark and NS.Farm and NS.Farm.OnUserSelect then pcall(NS.Farm.OnUserSelect) end
    -- masik questre valtottal (kattintas, kovetes / track, Questie tracker): a regi quest
    -- markere nem maradhat (a nyil kulonben rossz helyre mutat); az uj quest celjara tesszuk
    if changed then ClearWaypoint() end
    Refresh(not changed)
    if mark or (changed and hadQuest) then MarkObjective(state.objIndex, nil, not mark) end
end

NS.SelectQuest, NS.SelectObjective = SelectQuest, SelectObjective

-- Kozeli tobbi quest figyelese (3 mp-enkent, harcon kivul): a macro es a panel frissul
-- Optimalizalas: ha nem mozdultal (15 yd) es a quest log se valtozott, nem szamolunk ujra
-- (legalabb 15 mp-enkent azert igen).
NS.questLogGen = NS.questLogGen or 0
-- Mozgas-figyelo: Moved(tag, yd) true, ha az utolso true ota legalabb ennyit mentel (vagy mas kontinens)
local movedAt = {}
NS.Moved = function(tag, yd)
    local pc, px, py = NS.C.PlayerWorldPos()
    if not pc then return true end
    local m = movedAt[tag]
    if m and m.c == pc and (m.x - px) ^ 2 + (m.y - py) ^ 2 < yd * yd then return false end
    movedAt[tag] = { c = pc, x = px, y = py }
    return true
end

-- Leadas elott a kozeli objective-ek: ha a fokuszalt quest mar csak leadasra var, a leado NPC
-- messze van (DETOUR_MIN yd folott), es egy masik quest hatralevo mob objective-je legalabb
-- DETOUR_RATIO-szor kozelebb van, eloszor az a cel. Visszaadja a kozeli bejegyzest (state.extra
-- eleme) vagy nil-t. A leadas akkor jon, ha azok keszek, vagy elmentel a kozelukbol.
local DETOUR_MIN, DETOUR_RATIO = 100, 3
local NEAR_MAX = 100 -- objective fokusznal: a kozeli cel legfeljebb ennyire lehet
local function TurnInDetour(turnInDist, extra)
    local e = extra and extra[1]
    if not (e and e.dist) then return end
    if turnInDist and (turnInDist <= DETOUR_MIN or turnInDist < e.dist * DETOUR_RATIO) then return end
    return e
end
NS.TurnInDetour = TurnInDetour

-- A quest log tobbi leadhato questje, aminek a leado NPC-je 'radius' yardon belul van
-- (legkozelebbi elol): { qid, title, dist, sources, name }
local function NearbyTurnIns(exclude, radius)
    local out = {}
    for i = 1, C.NumLogEntries() do
        local title, isHeader, qid, done = GetLogEntry(i)
        if not isHeader and qid and qid ~= exclude and done then
            local q = GetQuestieQuest(qid)
            local objs = q and CollectTargets(q, true)
            local ti = objs and objs[1] and objs[1].turnIn and objs[1]
            if ti then
                local p, d = FindNearest(ti.sources)
                if p and d and d <= radius then
                    out[#out + 1] = { kind = "turnin", qid = qid, title = title, dist = d, sources = ti.sources, name = p.name }
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.dist < b.dist end)
    return out
end
NS.NearbyTurnIns = NearbyTurnIns

-- A fokuszalt quest automatikus celja (leadas vagy a hatralevo objective-ek) messze van, es egy
-- masik quest leadasa / hatralevo objective-je joval kozelebb: elobb az. Visszaad egy bejegyzest
-- { kind = "turnin"|"obj", qid, title, dist, ... } vagy nil-t. A kozeli leadas elozi a kozeli
-- objective-eket. (Leado fokusznal a kozeli objective a regi szabaly: TurnInDetour.)
local function CurrentDetour()
    local objs = state.objectives
    if not objs or state.objIndex ~= nil or state.escort then return end
    local ti = state.isComplete and objs[1] and objs[1].turnIn and objs[1]
    local sources = {}
    if ti then
        sources = ti.sources
    else
        for _, o in ipairs(objs) do
            if not o.completed and not o.turnIn then
                for _, s in ipairs(o.sources or {}) do sources[#sources + 1] = s end
            end
        end
    end
    if #sources == 0 then return end
    local _, focusDist = FindNearest(sources)
    focusDist = focusDist or math.huge -- masik kontinens / ismeretlen: messze
    if focusDist <= DETOUR_MIN then return end
    -- 1) kozeli leadas
    local t = state.nearTurnIns and state.nearTurnIns[1]
    if t and t.dist <= NEAR_MAX and t.dist * DETOUR_RATIO <= focusDist then return t end
    -- 2) kozeli objective-ek
    local e = state.extra and state.extra[1]
    if not (e and e.dist) then return end
    if ti then
        if TurnInDetour(focusDist ~= math.huge and focusDist or nil, state.extra) then e.kind = "obj" return e end
        return
    end
    if e.dist <= NEAR_MAX and e.dist * DETOUR_RATIO <= focusDist then e.kind = "obj" return e end
end
NS.CurrentDetour = CurrentDetour

-- A marker atallitasa a kozeli leadasra / objective-ekre, majd vissza a fokuszra. Csak
-- automatikusan lerakott markert mozgatunk: a kattintassal valasztott quest / objective / marker marad.
local function DetourMarker()
    local w = state.waypoint
    if not (w and (w.auto or w.detour)) then return end
    local e = CurrentDetour()
    if e then
        if w.detour == e.qid and w.detourKind == e.kind then return end
        local list = {}
        if e.kind == "turnin" then
            list = e.sources or {}
        else
            for _, s in ipairs(e.obj and e.obj.sources or {}) do if s.isNpc then list[#list + 1] = s end end
        end
        local p, d = FindNearest(list)
        if not p then return end
        if e.kind == "turnin" then
            NS.Debug("marker", "focus target far, nearby turn-in first: %s (%s, %d yd)", tostring(e.title), tostring(p.name), d or 0)
            Print(L["Turn in |cffffff00%s|r first - %s %d yd."], e.title or "?", p.name or "?", d or e.dist or 0)
        else
            NS.Debug("marker", "%s far, nearby objectives first: %s (%s, %d yd)", state.isComplete and "turn-in" or "focus target",
                tostring(e.title), tostring(e.desc), d or 0)
            Print(L["Nearby objectives first: |cffffff00%s|r (%d yd), then the turn-in."], e.title or "?", d or e.dist or 0)
        end
        SetWaypoint(p, p.name or e.desc)
        if state.waypoint then state.waypoint.detour, state.waypoint.detourKind = e.qid, e.kind end
    elseif w.detour then
        NS.Debug("marker", "nearby turn-in / objectives done or left behind: back to the focused quest")
        Print(state.isComplete and L["Marker back to the turn-in NPC."] or L["Marker back to the focused quest."])
        MarkObjective(nil, nil, true)
    end
end
local extraTicker = CreateFrame("Frame")
local extraElapsed, lastExtraKey, sinceFull, lastGen, lastQid = 0, nil, 0, -1, nil
extraTicker:SetScript("OnUpdate", function(_, dt)
    extraElapsed = extraElapsed + dt
    if extraElapsed < 3 then return end
    sinceFull = sinceFull + extraElapsed
    extraElapsed = 0
    if not state.questId or InCombatLockdown() then return end
    local moved = NS.Moved("extra", 15)
    if not moved and lastGen == NS.questLogGen and lastQid == state.questId and sinceFull < 15 then return end
    sinceFull, lastGen, lastQid = 0, NS.questLogGen, state.questId
    local list = {}
    if not QuestFocusDB.noNearbyQuests and NS.NearbyQuestTargets then
        local ok, r = pcall(NS.NearbyQuestTargets, state.questId, tonumber(QuestFocusDB.nearbyRadius) or 200)
        if ok and r then list = r end
    end
    -- leadasnal a "messze van-e az NPC" is szamit (a macro ennek megfeleloen valt)
    local far = ""
    if state.isComplete and state.objectives and state.objectives[1] and state.objectives[1].turnIn then
        local _, d = FindNearest(state.objectives[1].sources)
        far = (not d or d > 100) and "far" or "near"
    end
    local key = tostring(state.questId) .. "|" .. far .. "|"
    for _, e in ipairs(list) do key = key .. e.qid .. ":" .. tostring(e.desc) .. ";" end
    state.extra = list
    -- kozeli leado questek (a kerulohoz: CurrentDetour)
    local tok, tl = pcall(NearbyTurnIns, state.questId, NEAR_MAX)
    state.nearTurnIns = tok and tl or nil
    if state.nearTurnIns then for _, x in ipairs(state.nearTurnIns) do key = key .. "t" .. x.qid .. ";" end end
    if key ~= lastExtraKey then
        lastExtraKey = key
        UpdateMacro()
        Panel_Update()
    end
    DetourMarker()
end)

local function ClearQuest()
    if state.questId and NS.OnFocusLeave then pcall(NS.OnFocusLeave, state.questId) end
    state.questId, state.title, state.objectives, state.objIndex = nil, nil, nil, nil
    state.extra = nil
    state.escort, state.escortQid, state.escortFailed = nil, nil, nil
    ClearWaypoint()
    QuestFocusDB.lastQuest = nil
    Panel_Update() -- kijeloles nelkul javaslatokat mutat
    state.macroCount = 0
    wipe(targetNames)
    local body = '/run print("AKit: no quest selected")'
    if body ~= state.lastBody or CurrentIcon() ~= state.lastIcon then ApplyMacro(body) end
end

local function SelectByLogIndex(index, mark)
    if not index or index == 0 then return end
    local title, isHeader, questId, done = GetLogEntry(index)
    if isHeader or not questId then return end
    SelectQuest(questId, title, done, mark)
end

---------------------------------------------------------------------------
-- Quest log tooltip
---------------------------------------------------------------------------
-- (a tooltip szerkezete kozos: UI\Tooltip.lua)
local function AddQuestTooltip(tooltip, questId, isComplete)
    local quest = GetQuestieQuest(questId)
    if not quest then return end
    local objs = CollectTargets(quest, isComplete)
    if #objs == 0 then return end
    local TT = NS.TT
    NS.Style.Tip.Gap(tooltip)
    NS.Style.Tip.Title(tooltip, "Adventurer's Kit", TT.Progress(objs, isComplete))
    TT.Objectives(tooltip, objs)
    TT.Finish(tooltip, L["Click: marker + AKit macro"])
end

local function HookQuestLogButtons()
    local hooked = 0
    for i = 1, 50 do
        local btn = _G["QuestLogTitle" .. i]
        if not btn then break end
        if not btn.QuestFocusHooked then
            btn.QuestFocusHooked = true
            hooked = hooked + 1
            btn:HookScript("OnEnter", function(self)
                local index = self:GetID()
                if not index or index == 0 then return end
                local title, isHeader, questId, done = GetLogEntry(index)
                if isHeader or not questId then return end
                if GameTooltip:GetOwner() ~= self then
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(title or "?", 1, 1, 1)
                    self.QuestFocusOwnsTooltip = true
                end
                AddQuestTooltip(GameTooltip, questId, done)
            end)
            btn:HookScript("OnLeave", function(self)
                if self.QuestFocusOwnsTooltip then
                    self.QuestFocusOwnsTooltip = nil
                    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
                end
            end)
        end
    end
    return hooked
end

local function InstallHooks()
    local clickHooked = false
    -- Quest felvetelkor a jatek (es a Questie) maga kijeloli / koveti az uj questet: ez nem a te
    -- kattintasod, a fokusz maradjon (pl. a kozeli leadason). A kijeloles-hookok ezert egy
    -- pillanatot varnak (a QUEST_ACCEPTED johet utana is), es a felvetel utani 2 mp-ben kimaradnak.
    local acceptedAt = -100
    local function Accepting() return GetTime() - acceptedAt < 2 end
    local function SelectUnlessAccept(why, fn)
        C_Timer.After(0.1, function()
            if Accepting() then
                NS.Debug("quest", "%s ignored: quest accepted just now (not a click)", why)
                return
            end
            fn()
        end)
    end

    -- Kattintas a quest log egy soran -> marker + macro
    if type(QuestLogTitleButton_OnClick) == "function" then
        hooksecurefunc("QuestLogTitleButton_OnClick", function(self, button)
            if not GetQuestLogSelection then return end
            SelectByLogIndex(GetQuestLogSelection(), true)
        end)
        clickHooked = true
    end

    -- Barmilyen kijeloles-valtas -> macro frissites (marker csak ha nincs click hook)
    if type(QuestLog_SetSelection) == "function" then
        hooksecurefunc("QuestLog_SetSelection", function(index)
            local _, isHeader, questId = GetLogEntry(index or 0)
            if isHeader or not questId then return end
            if questId ~= state.questId then
                SelectUnlessAccept("quest log selection", function() SelectByLogIndex(index, not clickHooked) end)
            end
        end)
    end

    -- Modern quest log
    if C_QuestLog and type(C_QuestLog.SetSelectedQuest) == "function" then
        hooksecurefunc(C_QuestLog, "SetSelectedQuest", function(questId)
            if not questId or questId == 0 then return end
            SelectUnlessAccept("selected quest", function()
                local title, done = FindQuestInLog(questId)
                SelectQuest(questId, title, done, true)
            end)
        end)
    end

    -- Kovetes (track pipa a quest logban / terkep melletti listaban, shift-klikk): a frissen
    -- kovetett quest lesz a fokuszban, a nyil oda kerul. Quest felvetelkor az automatikus
    -- kovetes (Questie / jatek) nem valt fokuszt (2 mp-en belul a QUEST_ACCEPTED utan).
    local acc = CreateFrame("Frame")
    acc:RegisterEvent("QUEST_ACCEPTED")
    acc:SetScript("OnEvent", function() acceptedAt = GetTime() end)
    local function OnTracked(questId, index)
        if Accepting() or InCombatLockdown() then return end
        -- a zona fokusz (Core\ZoneFocus.lua) maga kovet / enged el questeket: az nem kattintas
        if NS.trackSuppressUntil and GetTime() < NS.trackSuppressUntil then return end
        if index then
            SelectByLogIndex(index, true)
        elseif questId and questId ~= 0 and questId ~= state.questId then
            local title, done = FindQuestInLog(questId)
            if title then SelectQuest(questId, title, done, true) end
        end
    end
    if type(AddQuestWatch) == "function" then
        hooksecurefunc("AddQuestWatch", function(index) OnTracked(nil, index) end)
    end
    if C_QuestLog and type(C_QuestLog.AddQuestWatch) == "function" then
        hooksecurefunc(C_QuestLog, "AddQuestWatch", function(questId) OnTracked(questId) end)
    end
    pcall(acc.RegisterEvent, acc, "QUEST_WATCH_LIST_CHANGED") -- (nem minden kliensen van ilyen esemeny)
    acc:SetScript("OnEvent", function(_, event, questId, added)
        if event == "QUEST_ACCEPTED" then acceptedAt = GetTime() return end
        if added and questId then OnTracked(questId) end
    end)

    HookQuestLogButtons()
    if QuestLogFrame then
        QuestLogFrame:HookScript("OnShow", HookQuestLogButtons)
    end
end


-- belso exportok a tobbi core fajlnak
NS.C.AddQuestTooltip, NS.C.ClearQuest, NS.C.InstallHooks, NS.C.Refresh, NS.C.SelectObjective, NS.C.SelectQuest = AddQuestTooltip, ClearQuest, InstallHooks, Refresh, SelectObjective, SelectQuest
