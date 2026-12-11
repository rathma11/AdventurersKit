-- QuestFocus: kozos tooltip epito a quest tooltipekhez (panel sorok, javaslatok, popupok, quest
-- log). A kinezet a NS.Style.Tip (UI\Style.lua, DESIGN.md "Tooltips"):
--   Cim (feher)                         jobb oldal (feher: haladas / tavolsag)
--   Cimke (arany)                       ertek (feher)
--   [ikon] objective (arany)            tavolsag (feher)
--        forrasok, hely  ·  hatralevo ido (feher, behuzva)
--   megjegyzes (arany)
--   (ures sor)
--   Click                               mit csinal
local ADDON_NAME, NS = ...
local L = NS.L
NS.C = NS.C or {}
local C = NS.C
local FindNearest, ItemSourceLines, ZoneName = C.FindNearest, C.ItemSourceLines, C.ZoneName
local Tip = NS.Style.Tip

local TT = {}
NS.TT = TT

local ICON_DONE = "|TInterface\\RaidFrame\\ReadyCheck-Ready:12:12|t "
local ICON_TI = "|TInterface\\GossipFrame\\ActiveQuestIcon:12:12|t "
local ICON_TODO = "|TInterface\\COMMON\\Indicator-Yellow:12:12|t "
local INDENT = "     "

-- Uj tooltip: cim + (opcionalis) jobb oldali szoveg
function TT.Begin(owner, anchor, title, right)
    return Tip.Begin(owner, anchor or "ANCHOR_LEFT", title, right)
end

function TT.Sub(tt, text) Tip.Line(tt, text) end
function TT.Info(tt, text) if text then tt:AddLine(INDENT .. text, 1, 1, 1) end end
function TT.Note(tt, text) Tip.Line(tt, text) end

-- Kattintas tippek a vegen, egy ures sorral elvalasztva; utana Show
function TT.Finish(tt, ...)
    Tip.Hints(tt, ...)
    tt:Show()
end

-- Haladas szoveg a jobb oldalra: "3/5 · ~10m" vagy "leadhato" (noEta: ido nelkul, pl. az utvonal sorain)
function TT.Progress(objs, isComplete, noEta)
    if isComplete then return "|cff33ff99" .. L["ready to turn in"] .. "|r" end
    local done, total = 0, 0
    for _, o in ipairs(objs or {}) do
        if not o.turnIn then total = total + 1; if o.completed then done = done + 1 end end
    end
    local eta = not noEta and NS.QuestEta and NS.QuestEta(objs)
    return ("%d/%d"):format(done, total) .. (eta and ("  ·  " .. eta) or "")
end

-- Hely szoveg: zona csak ha nem ott vagy
function TT.Where(p)
    if not p then return end
    local here = C_Map.GetBestMapForUnit("player")
    return (p.map ~= here and (ZoneName(p.map) .. " ") or "") .. ("%.0f, %.0f"):format(p.x, p.y)
end

-- Egy objective blokk. opts.sources: max forras (alap 3), opts.highlight: kijelolt (zold)
function TT.Objective(tt, o, opts)
    opts = opts or {}
    if o.completed then
        tt:AddLine(ICON_DONE .. o.desc, Tip.DIM[1], Tip.DIM[2], Tip.DIM[3])
        return
    end
    local p, dist = FindNearest(o.sources)
    local icon = o.turnIn and ICON_TI or ICON_TODO
    local c = opts.highlight and Tip.GOOD or Tip.LABEL
    tt:AddDoubleLine(icon .. o.desc, dist and ("%d yd"):format(dist) or "", c[1], c[2], c[3], 1, 1, 1)
    -- Forrasok (behuzva, ismetles nelkul)
    local limit, seen = opts.sources or 3, {}
    if o.itemId then
        for _, l in ipairs(ItemSourceLines(o, limit)) do
            local t = l[1]:gsub("%s*%(on the ground / in an object%)", "")
            if not seen[t] then
                seen[t] = true
                tt:AddLine(INDENT .. t, 1, 1, 1)
            end
        end
    elseif not o.turnIn then
        local names = {}
        for _, s in ipairs(o.sources or {}) do
            if s.name and not seen[s.name] then
                seen[s.name] = true
                if #names >= limit then names[#names + 1] = "..." break end
                names[#names + 1] = s.name
            end
        end
        if #names > 0 then tt:AddLine(INDENT .. table.concat(names, ", "), 1, 1, 1, true) end
    end
    local info = {}
    info[#info + 1] = TT.Where(p)
    local short = NS.EtaShort and NS.EtaShort(o)
    if short then info[#info + 1] = short .. " " .. L["left"] end
    if #info > 0 then TT.Info(tt, table.concat(info, "   ·   ")) end
end

function TT.Objectives(tt, objs, opts)
    for _, o in ipairs(objs or {}) do TT.Objective(tt, o, opts) end
end

-- Felveheto quest (javaslat sor, popup, varos lista)
function TT.Pickup(owner, anchor, d, extraNote)
    local tt = TT.Begin(owner, anchor, ("[%s] %s"):format(tostring(d.level or "?"), d.name or "?"),
        d.dist and ("%d yd"):format(d.dist) or nil)
    TT.Sub(tt, (L["Quest giver: %s"]):format(d.point and d.point.name or "?"))
    TT.Info(tt, TT.Where(d.point))
    -- dungeon / raid quest: kiemelve
    local dAbbr, dRaid
    if NS.QuestDungeon then dAbbr, dRaid = NS.QuestDungeon(d.quest, d.qid) end
    if dAbbr then
        Tip.Text(tt, dRaid and (L["Raid quest (%s) - needs a raid group"]):format(dAbbr)
            or (L["Dungeon quest (%s) - needs a group"]):format(dAbbr), dRaid and Tip.BAD or Tip.WARN)
    end
    -- XP, lanc, itemmel indul (Planner\City.lua: NS.QuestExtraInfo)
    local info = NS.QuestExtraInfo and d.qid and NS.QuestExtraInfo(d.qid, d.quest)
    if info then
        if info.xp then TT.Info(tt, NS.XpText(info.xp)) end
        if info.chainPos then
            Tip.Line(tt, (L["Quest chain: part %d of %d"]):format(info.chainPos, info.chainLen))
        end
        if info.byItem then TT.Info(tt, L["Can also be started by an item"]) end
    end
    TT.Note(tt, extraNote)
    TT.Finish(tt, L["Click: marker on the quest giver"])
end
