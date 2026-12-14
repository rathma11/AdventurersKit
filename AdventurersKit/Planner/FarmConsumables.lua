-- Farm session: consumables (flask, elixir, kaja, scroll, potion), amiket a sessionhoz hasznalsz.
-- A lista karakterenkent (NS.CharDB().farmCons = { itemID, ... }); a farm nezetben a statisztika
-- sorai alatt egy ikonsor: aktiv / hianyzo buff, hatralevo ido, darab a taskaban; kattintasra
-- hasznalja (secure gomb, csak harcon kivul rendezzuk at), jobb klikk: kiveszi a listabol.
-- A "+" gomb: ra huzott / kattintott item, vagy a taskaban levo consumables kozul valasztasz.
-- Elhasznalt darab: a taska darabszam csokkenese a session alatt (arusnal, banknal, postanal,
-- trade / AH alatt nem szamit); a UNIT_SPELLCAST_SUCCEEDED csak ujranezeti a taskat.
-- Ar: AH ar (NS.ItemPrice: Auctionator / TSM / sajat scan), kulonben a vendor ar.
-- A buff: a Buffs modul megtanult buffja (QuestFocusDB.buffLearn / buffLearnId, kozos adat, a
-- modul nelkul is olvashato), kulonben az item spell neve. Ha meg nem ismert, az elso hasznalat
-- utan tanuljuk meg: az az uj, hosszu (> 5 perc) buff, ami az elmult par mp-ben kerult rad.
-- Harcban az aurak "secret" ertekek: csak harcon kivul olvasunk, harcban a legutobbi (abszolut
-- lejarati ido) adat megy.
local ADDON_NAME, NS = ...
local L = NS.L
local F = NS.Farm
if not F then return end
local S = NS.Style
local SI = NS.SafeItem

local MAX = 10
local SIZE, STEP, STRIP_H = 22, 30, 36

local function FD() return rawget(NS.CharDB(), "farm") end

-- a kivalasztott consumables (karakterenkent)
local function List()
    local c = NS.CharDB()
    local l = rawget(c, "farmCons")
    if type(l) ~= "table" then
        l = {}
        rawset(c, "farmCons", l)
    end
    return l
end
F.ConsList = List

---------------------------------------------------------------------------
-- Aurak (csak harcon kivul olvasva)
---------------------------------------------------------------------------
local auraByName, auraById = {}, {}
local function ReadAuras()
    if InCombatLockdown() then return end
    local byName, byId = {}, {}
    local ok = pcall(function()
        for i = 1, 40 do
            local name, dur, exp, sid
            if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
                local a = C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")
                if not a then break end
                name, dur, exp, sid = a.name, a.duration, a.expirationTime, a.spellId
            else
                local n, _, _, _, d, e, _, _, _, s = UnitAura("player", i, "HELPFUL")
                if not n then break end
                name, dur, exp, sid = n, d, e, s
            end
            if type(name) == "string" and not NS.IsSecret(name) then
                local rec = { name = name, duration = tonumber(dur) or 0, expires = tonumber(exp) or 0, spellId = tonumber(sid) }
                byName[name] = rec
                if rec.spellId then byId[rec.spellId] = rec end
            end
        end
    end)
    if ok then auraByName, auraById = byName, byId end
end
F.ConsReadAuras = ReadAuras

-- Az item buffja: tanult nev / spellId (a Buffs modul adata), az item spell neve, es hogy
-- adhat-e tartos buffot (elixir 2, flask 3, scroll 4, kaja 5; a potion 1 nem)
local function BuffOf(id)
    local db = QuestFocusDB or {}
    local learned = db.buffLearn and db.buffLearn[id]
    local learnedId = db.buffLearnId and db.buffLearnId[id]
    local spell = SI.GetItemSpell(id)
    if NS.IsSecret(spell) then spell = nil end
    local _, _, _, _, _, classID, subID = SI.GetItemInfoInstant(id)
    local buffish = classID == 0 and (subID == 2 or subID == 3 or subID == 4 or subID == 5)
    return learned, learnedId, spell, buffish, subID
end

-- Allapot: "active" (+ hatralevo mp, math.huge = nem jar le), "missing", "unknown" (meg nem
-- tudjuk, melyik buff: hasznald egyszer innen), "nobuff" (potion: nincs tartos buff)
function F.ConsState(id)
    local learned, lid, spell, buffish, subID = BuffOf(id)
    local a = (lid and auraById[lid]) or (learned and auraByName[learned])
    if not a and spell then
        a = auraByName[spell]
        -- a 30 mp-es "Food" / "Drink" evo aura nem a buff
        if a and a.duration > 0 and a.duration <= 60 then a = nil end
    end
    if a then
        if a.expires == 0 then return "active", math.huge end
        local left = a.expires - GetTime()
        if left > 0 then return "active", left end
    end
    if learned or lid then return "missing" end
    -- elixir / flask / scroll: a buff neve az item spell neve (a kaja "Well Fed"-je nem)
    if spell and buffish and subID ~= 5 then return "missing" end
    if buffish then return "unknown" end
    return "nobuff"
end

---------------------------------------------------------------------------
-- Ujrahasznalas elleni vedelem: ha a buff meg legalabb N percig tart (Options: farmConsGuard,
-- alap 5, 0 = ki), vagy kajanal eppen eszel ("Food" / "Food & Drink" aura, vagy Well Fed N percnel
-- tobbel), az ikon kattintasa nem hasznalja el ujra. A gomb secure: harcon kivul vesszuk le / tesszuk
-- vissza a "type1" attributumot (harcban a harc elotti allapot marad, harc utan frissul).
---------------------------------------------------------------------------
local EATING = { ["Food"] = true, ["Food & Drink"] = true, ["Drink"] = true }
local justUsed = {} -- id -> GetTime(): kattintas utan par mp-ig zarolva (az aura meg nem latszik)
local JUST_USED = 3

function F.ConsGuardMin()
    local v = QuestFocusDB and tonumber(QuestFocusDB.farmConsGuard)
    if v == nil then return 5 end
    return math.max(0, math.min(120, math.floor(v)))
end

-- zarolva? -> true, ok ("active" / "eating" / "used"), hatralevo mp
function F.ConsGuard(id)
    local n = F.ConsGuardMin()
    if n <= 0 or not id then return false end
    if justUsed[id] and GetTime() - justUsed[id] < JUST_USED then return true, "used", nil end
    local _, _, spell, _, subID = BuffOf(id)
    local st, left = F.ConsState(id)
    if st == "active" and left and left >= n * 60 then return true, "active", left end
    if subID == 5 then
        -- kaja: eves kozben (ne egyen meg egyet), vagy Well Fed meg sokaig (meg nem tanult kaja)
        for name, a in pairs(auraByName) do
            local eat = EATING[name] or (spell and name == spell and a.duration > 0 and a.duration <= 60)
            local l = (a.expires or 0) > 0 and (a.expires - GetTime()) or math.huge
            if eat and l > 0 then return true, "eating", l end
            if name == "Well Fed" and l >= n * 60 then return true, "active", l end
        end
    end
    return false
end

-- harcon kivul: a gombok attributuma a zarolas szerint (zarolva: nincs "type1", a kattintas semmit sem tesz)
local function ApplyGuard(b)
    if InCombatLockdown() or not b.itemId then return end
    local blocked, why, left = F.ConsGuard(b.itemId)
    b.blocked, b.blockWhy, b.blockLeft = blocked, why, left
    local want = (not blocked) and "macro" or nil
    if b:GetAttribute("type1") ~= want then b:SetAttribute("type1", want) end
end
F.ConsApplyGuard = ApplyGuard

---------------------------------------------------------------------------
-- Buff tanulas: hasznalat utan az az uj, > 5 perces buff, ami az utobbi mp-ekben kerult rad
-- (a Buffs modul tablaiba irjuk: ugyanaz az adat, igy a buff emlekezteto is tudja)
---------------------------------------------------------------------------
local learning -- { id, since, untilT }
local function StartLearn(id)
    local learned, lid = BuffOf(id)
    if learned or lid then return end
    learning = { id = id, since = GetTime() - 3, untilT = GetTime() + 20 }
end
F.ConsStartLearn = StartLearn

local function CheckLearn()
    if not learning or InCombatLockdown() then return end
    if GetTime() > learning.untilT then learning = nil return end
    ReadAuras()
    QuestFocusDB.buffLearn = QuestFocusDB.buffLearn or {}
    QuestFocusDB.buffLearnId = QuestFocusDB.buffLearnId or {}
    local taken = {}
    for item, n in pairs(QuestFocusDB.buffLearn) do if item ~= learning.id then taken[n] = true end end
    for name, a in pairs(auraByName) do
        local applied = a.expires - a.duration
        if a.duration > 300 and a.expires > 0 and applied >= learning.since - 1 and not taken[name] then
            QuestFocusDB.buffLearn[learning.id] = name
            QuestFocusDB.buffLearnId[learning.id] = a.spellId
            NS.Debug("farm", "consumable %s gives the buff %s (%s)", tostring(learning.id), name, tostring(a.spellId))
            learning = nil
            return
        end
    end
end
F.ConsCheckLearn = CheckLearn

---------------------------------------------------------------------------
-- Elhasznalt darabok es koltseg
---------------------------------------------------------------------------
local readyAt = 0 -- belepes utan par mp-ig a taska meg nem teljes: csokkenest nem szamolunk

-- arus, bank, posta, trade, AH nyitva: a csokkenes nem hasznalat
local BLOCKERS = { "MerchantFrame", "BankFrame", "SendMailFrame", "MailFrame", "TradeFrame", "AuctionFrame",
    "AuctionHouseFrame", "GuildBankFrame" }
local function Blocked()
    for _, n in ipairs(BLOCKERS) do
        local f = rawget(_G, n)
        if type(f) == "table" and f.IsShown then
            local ok, s = pcall(f.IsShown, f)
            if ok and s then return true end
        end
    end
    return false
end

local function Rec(fd, id)
    fd.cons = fd.cons or {}
    local r = fd.cons[id]
    if not r then r = { used = 0 }; fd.cons[id] = r end
    return r
end

-- session indulasakor: darabszam alapvonal, es szol, ha valamelyik buff hianyzik
function F.ConsBaseline(fd)
    fd = fd or FD()
    if not fd then return end
    ReadAuras()
    local missing = {}
    for _, id in ipairs(List()) do
        local r = Rec(fd, id)
        r.last = SI.GetItemCount(id)
        local st = F.ConsState(id)
        if st == "missing" then
            local _, link = SI.GetItemInfo(id)
            missing[#missing + 1] = link or ("item:" .. id)
        end
    end
    -- nincs chat uzenet: a hianyzo buff az ikonsoron latszik (piros "off")
    if #missing > 0 then NS.Debug("farm", "consumables not active: %s", NS.DebugPlain(table.concat(missing, ", "))) end
    return missing
end

-- taska ellenorzes: a kivalasztott itemek darabszam csokkenese = hasznalat
function F.ConsCheckBags(fd)
    fd = fd or FD()
    if not (fd and fd.running) then return end
    local count = not fd.paused and not Blocked() and GetTime() >= readyAt
    for _, id in ipairs(List()) do
        local r = Rec(fd, id)
        local n = SI.GetItemCount(id)
        if r.last and n < r.last and count then
            r.used = (r.used or 0) + (r.last - n)
            NS.Debug("farm", "consumable %s used x%d (total %d)", tostring(id), r.last - n, r.used)
            StartLearn(id)
        end
        r.last = n
    end
end

-- koltseg: { total, list = { { id, link, used, unit, cost, src } } } (a listaban a kivalasztottak,
-- es amit a session alatt hasznaltal, de mar kivetted a listabol)
function F.ConsCost(fd)
    local out = { total = 0, list = {} }
    if not fd then return out end
    local function add(id, r)
        local used = r and r.used or 0
        local vendor, ah, _, src = NS.ItemPrice(id)
        local unit = ah
        if not unit then unit, src = vendor or 0, "vendor" end
        local name, link = SI.GetItemInfo(id)
        local cost = used * unit
        out.list[#out.list + 1] = { id = id, used = used, unit = unit, cost = cost, src = src,
            link = link or name or ("item:" .. id) }
        out.total = out.total + cost
    end
    local seen = {}
    for _, id in ipairs(List()) do
        seen[id] = true
        add(id, fd.cons and fd.cons[id])
    end
    local extra = {}
    for id, r in pairs(fd.cons or {}) do
        if not seen[id] and (r.used or 0) > 0 then extra[#extra + 1] = id end
    end
    table.sort(extra)
    for _, id in ipairs(extra) do add(id, fd.cons[id]) end
    return out
end

---------------------------------------------------------------------------
-- Lista szerkesztese
---------------------------------------------------------------------------
local function Relayout() if NS.Panel_Update then NS.Panel_Update() end end

function F.ConsAdd(id)
    id = tonumber(id)
    if not id then return false end
    local l = List()
    for _, x in ipairs(l) do if x == id then return false, "dup" end end
    if #l >= MAX then return false, "max" end
    l[#l + 1] = id
    local fd = FD()
    if fd and fd.running then Rec(fd, id).last = SI.GetItemCount(id) end
    Relayout()
    return true
end

function F.ConsRemove(id)
    local l = List()
    for i, x in ipairs(l) do
        if x == id then
            table.remove(l, i)
            Relayout()
            return true
        end
    end
    return false
end

local function AddFromCursor()
    if InCombatLockdown() then return false end
    local kind, itemId = GetCursorInfo()
    if kind ~= "item" or not itemId then return false end
    ClearCursor()
    local ok, why = F.ConsAdd(itemId)
    if not ok and why == "max" then NS.Loud(NS.Print, (L["At most %d consumables."]):format(MAX)) end
    return true
end
F.ConsAddFromCursor = AddFromCursor

---------------------------------------------------------------------------
-- Ikonsor a farm nezetben
---------------------------------------------------------------------------
local strip, addBtn, picker
local btns = {}

local function FmtLeft(sec)
    if sec == math.huge then return L["on"] end
    if sec >= 3600 then return ("%dh"):format(math.floor(sec / 3600)) end
    if sec >= 60 then return ("%dm"):format(math.floor(sec / 60)) end
    return ("%ds"):format(math.floor(sec))
end
F.ConsFmtLeft = FmtLeft

local function ConsTooltip(b)
    local id = b.itemId
    if not id then return end
    GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
    pcall(GameTooltip.SetItemByID, GameTooltip, id)
    local Tip = S.Tip
    local st, left = F.ConsState(id)
    Tip.Gap(GameTooltip)
    if st == "active" then
        Tip.Row(GameTooltip, L["Buff"], (L["active, %s left"]):format(FmtLeft(left)), Tip.GOOD)
    elseif st == "missing" then
        Tip.Row(GameTooltip, L["Buff"], L["missing"], Tip.BAD)
    elseif st == "unknown" then
        Tip.Row(GameTooltip, L["Buff"], L["not known yet"], Tip.DIM)
        Tip.Text(GameTooltip, L["Use it once from here: its buff is learned then."], Tip.DIM)
    end
    local fd = FD()
    local r = fd and fd.cons and fd.cons[id]
    local _, ah = NS.ItemPrice(id)
    local vendor = NS.ItemPrice(id)
    local unit = ah or vendor or 0
    Tip.Row(GameTooltip, L["In bags"], SI.GetItemCount(id))
    Tip.Row(GameTooltip, L["Used this session"], (r and r.used or 0) .. "  " .. NS.FormatMoney((r and r.used or 0) * unit))
    Tip.Row(GameTooltip, L["Price each"], NS.FormatMoney(unit) .. (ah and "" or ("  |cff888888" .. L["vendor"] .. "|r")))
    if b.blocked then
        Tip.Text(GameTooltip, b.blockWhy == "eating" and L["You are eating: a click does not use another one."]
            or (L["Still active for more than %d min: a click does not use it again (Options > Route & progress)."]):format(F.ConsGuardMin()),
            Tip.WARN)
    end
    Tip.Hints(GameTooltip, b.blocked and L["Click: nothing while it is active"] or L["Click: use it"],
        L["Right-click: remove from the farm consumables"])
    GameTooltip:Show()
end

local function Btn(i)
    local b = btns[i]
    if b then return b end
    b = CreateFrame("Button", "AdventurersKitFarmConsBtn" .. i, strip, "SecureActionButtonTemplate")
    b:SetSize(SIZE, SIZE)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetAttribute("type1", "macro")
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints()
    b.icon:SetTexCoord(S.TEXCOORD[1], S.TEXCOORD[2], S.TEXCOORD[3], S.TEXCOORD[4])
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.2)
    b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    b.count:SetPoint("BOTTOMRIGHT", 1, -1)
    b.time = strip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.time:SetPoint("TOP", b, "BOTTOM", 0, -1)
    b:HookScript("PreClick", function(self, button)
        if button ~= "RightButton" and self.itemId and not self.blocked then StartLearn(self.itemId) end
    end)
    b:HookScript("PostClick", function(self, button)
        if button ~= "RightButton" and self.itemId then
            if self.blocked then
                -- zarolva: nem hasznalta; rovid visszajelzes (legfeljebb 2 mp-enkent)
                local now = GetTime()
                if not self.saidAt or now - self.saidAt > 2 then
                    self.saidAt = now
                    local _, link = SI.GetItemInfo(self.itemId)
                    local msg = self.blockWhy == "eating" and L["%s: you are eating, not used again."]
                        or self.blockWhy == "used" and L["%s: just used."]
                        or L["%s: still active (%s left), not used again."]
                    NS.Loud(NS.Print, msg:format(link or ("item:" .. self.itemId), FmtLeft(self.blockLeft or 0)))
                end
            elseif not InCombatLockdown() and F.ConsGuardMin() > 0 then
                -- most hasznalta: par mp-ig zarolva, amig az aura (eves / buff) meg nem latszik
                justUsed[self.itemId] = GetTime()
                ApplyGuard(self)
                C_Timer.After(JUST_USED + 0.2, function() F.RefreshCons() end)
            end
        end
        if InCombatLockdown() then return end
        if GetCursorInfo() then AddFromCursor() return end
        if button == "RightButton" and self.itemId and not self.removing then
            self.removing = true
            local id = self.itemId
            local _, link = SI.GetItemInfo(id)
            if F.ConsRemove(id) then NS.Loud(NS.Print, (L["%s: removed from the farm consumables."]):format(link or ("item:" .. id))) end
            self.removing = nil
        end
        C_Timer.After(0.5, function() F.ConsCheckBags() if F.RefreshCons then F.RefreshCons() end end)
    end)
    b:SetScript("OnReceiveDrag", AddFromCursor)
    b:SetScript("OnEnter", ConsTooltip)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    btns[i] = b
    return b
end

-- a taskaban levo consumables (classID 0), amik meg nincsenek a listaban
function F.ConsBagCandidates()
    local out, seen = {}, {}
    for _, id in ipairs(List()) do seen[id] = true end
    pcall(function()
        local C = C_Container
        local NumSlots = (C and C.GetContainerNumSlots) or rawget(_G, "GetContainerNumSlots")
        local ItemID = (C and C.GetContainerItemID) or rawget(_G, "GetContainerItemID")
        if not (NumSlots and ItemID) then return end
        for bag = 0, 4 do
            for s = 1, (NumSlots(bag) or 0) do
                local id = ItemID(bag, s)
                if id and not seen[id] then
                    seen[id] = true
                    local _, _, _, _, _, classID = SI.GetItemInfoInstant(id)
                    if classID == 0 then out[#out + 1] = id end
                end
            end
        end
    end)
    return out
end

local pickBtns = {}
local function ShowPicker(anchor)
    if not picker then
        picker = S.Box("AdventurersKitFarmConsPick", 280, 80, L["ADD CONSUMABLE"], "DIALOG")
        picker:SetClampedToScreen(true)
        picker:EnableMouse(true)
        picker.hint = picker:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        picker.hint:SetPoint("TOPLEFT", 12, -24)
        picker.hint:SetWidth(256)
        picker.hint:SetJustifyH("LEFT")
        picker.hint:SetWordWrap(true)
        picker.hint:SetText(L["Click a consumable from your bags, or drag any item onto the + button."])
        if UISpecialFrames then table.insert(UISpecialFrames, "AdventurersKitFarmConsPick") end
    end
    if picker:IsShown() then picker:Hide() return end
    local list = F.ConsBagCandidates()
    for _, p in ipairs(pickBtns) do p:Hide() end
    local PER = 10
    for i, id in ipairs(list) do
        if i > 40 then break end
        local p = pickBtns[i]
        if not p then
            p = CreateFrame("Button", nil, picker)
            p:SetSize(22, 22)
            p.tex = p:CreateTexture(nil, "ARTWORK")
            p.tex:SetAllPoints()
            p.tex:SetTexCoord(S.TEXCOORD[1], S.TEXCOORD[2], S.TEXCOORD[3], S.TEXCOORD[4])
            p:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
            p:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                pcall(GameTooltip.SetItemByID, GameTooltip, self.itemId)
                S.Tip.Hints(GameTooltip, L["Click: add to the farm consumables"])
                GameTooltip:Show()
            end)
            p:SetScript("OnLeave", function() GameTooltip:Hide() end)
            p:SetScript("OnClick", function(self)
                if InCombatLockdown() then return end
                F.ConsAdd(self.itemId)
                picker:Hide()
            end)
            pickBtns[i] = p
        end
        p.itemId = id
        p.tex:SetTexture(SI.GetItemIcon(id) or "Interface\\Icons\\INV_Misc_QuestionMark")
        p:ClearAllPoints()
        p:SetPoint("TOPLEFT", picker, "TOPLEFT", 12 + ((i - 1) % PER) * 26, -52 - math.floor((i - 1) / PER) * 26)
        p:Show()
    end
    local rowsN = math.max(1, math.ceil(math.min(#list, 40) / PER))
    picker.empty = picker.empty or picker:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    picker.empty:SetPoint("TOPLEFT", 12, -56)
    picker.empty:SetText(L["No consumables in your bags."])
    picker.empty:SetShown(#list == 0)
    picker:SetHeight(52 + rowsN * 26 + 10)
    picker:ClearAllPoints()
    picker:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -6)
    picker:Show()
end
F.ConsShowPicker = ShowPicker

local function Strip()
    if strip then return strip end
    -- sajat keret a UIParent alatt: harc elott levalasztjuk a panelrol (kulonben a panel is
    -- vedett lenne a secure gombok miatt, es harcban nem lehetne mozgatni)
    strip = CreateFrame("Frame", "AdventurersKitFarmCons", UIParent)
    strip:SetSize(200, STRIP_H)
    strip:Hide()
    addBtn = CreateFrame("Button", nil, strip)
    addBtn:SetSize(SIZE, SIZE)
    addBtn.bg = addBtn:CreateTexture(nil, "BACKGROUND")
    addBtn.bg:SetAllPoints()
    addBtn.bg:SetColorTexture(0, 0, 0, 0.5)
    addBtn.plus = addBtn:CreateTexture(nil, "ARTWORK")
    addBtn.plus:SetTexture("Interface\\Buttons\\UI-PlusButton-Up")
    addBtn.plus:SetSize(16, 16)
    addBtn.plus:SetPoint("CENTER")
    addBtn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    addBtn:SetScript("OnReceiveDrag", AddFromCursor)
    addBtn:SetScript("OnClick", function(self)
        if InCombatLockdown() then return end
        if AddFromCursor() then return end
        ShowPicker(self)
    end)
    addBtn:SetScript("OnEnter", function(self)
        S.Tip.Simple(self, "ANCHOR_RIGHT", L["Add consumable"],
            L["Flasks, elixirs, food, scrolls, potions you use while farming: their buff shows here (click to use), and what you use is counted as a cost of the session (AH price). Click: pick one from your bags; or drag an item here."])
    end)
    addBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    strip.hint = strip:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    strip.hint:SetPoint("LEFT", addBtn, "RIGHT", 8, 0)
    strip.hint:SetText(L["Consumables for this session (click + or drag an item)"])
    strip.hint:SetWordWrap(false)
    F.consStrip, F.consAddBtn = strip, addBtn
    return strip
end

local pendingLayout = false

-- Levalasztja a savot a panelrol (UIParent ala, ugyanarra a helyre). A secure gombok miatt a sav
-- vedett: amig a panelhoz horgonyzott (rejtve is!), harcban a panel sem meretezheto / mozgathato,
-- es a lapozas (nyilak) felig rendezi at a panelt. Ezert rejteskor es harc elott mindig levalasztjuk.
local function Park()
    if not strip then return end
    local l, t = strip:GetLeft(), strip:GetTop()
    strip:ClearAllPoints()
    if l and t then
        strip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    else
        strip:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    end
end
F.ConsPark = Park

-- a farm nezet sorai utan (Farm.lua: DrawPanel); harcban csak a helyet foglalja
function F.DrawCons(panel, y, w)
    local s = Strip()
    if InCombatLockdown() then
        pendingLayout = true
        if s:IsShown() then pcall(s.SetAlpha, s, 1) end
        return y - STRIP_H
    end
    pendingLayout = false
    s:ClearAllPoints()
    s:SetScale(panel:GetScale() or 1)
    s:SetFrameStrata(panel:GetFrameStrata() or "MEDIUM")
    s:SetFrameLevel((panel:GetFrameLevel() or 1) + 10)
    s:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y - 2)
    s:SetSize(w, STRIP_H)
    s:SetAlpha(1)
    local list = List()
    for i, id in ipairs(list) do
        local b = Btn(i)
        b.itemId = id
        b:SetAttribute("macrotext1", ("/use item:%d"):format(id))
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", s, "TOPLEFT", (i - 1) * STEP, 0)
        b.icon:SetTexture(SI.GetItemIcon(id) or "Interface\\Icons\\INV_Misc_QuestionMark")
        b:Show()
        b.time:Show()
    end
    for i = #list + 1, #btns do
        btns[i].itemId = nil
        btns[i]:Hide()
        btns[i].time:Hide()
    end
    addBtn:ClearAllPoints()
    addBtn:SetPoint("TOPLEFT", s, "TOPLEFT", #list * STEP, 0)
    addBtn:SetShown(#list < MAX)
    strip.hint:SetWidth(math.max(40, w - (#list + 1) * STEP - 8))
    strip.hint:SetShown(#list == 0)
    s:Show()
    F.RefreshCons()
    return y - STRIP_H
end

function F.HideCons()
    if not strip then return end
    if picker then picker:Hide() end
    if InCombatLockdown() then
        pcall(strip.SetAlpha, strip, 0) -- harcban nem rejtheto: atlatszo, harc utan elrejtjuk
        pendingLayout = true
        return
    end
    strip:Hide()
    Park()
end

-- szovegek / szinek (harcban is): ido, darab, hianyzo buff piros
local lastRead = 0
function F.RefreshCons()
    if not (strip and strip:IsShown()) then return end
    if not InCombatLockdown() and GetTime() - lastRead >= 1 then
        lastRead = GetTime()
        ReadAuras()
        CheckLearn()
    end
    for _, b in ipairs(btns) do
        if b.itemId and b:IsShown() then
            local st, left = F.ConsState(b.itemId)
            local n = SI.GetItemCount(b.itemId)
            b.count:SetText(n)
            if n > 0 then b.count:SetTextColor(1, 1, 1) else b.count:SetTextColor(1, 0.3, 0.3) end
            ApplyGuard(b) -- harcon kivul: zarolas (ujrahasznalas ellen) a buff ideje szerint
            local dimmed = st == "missing" or n == 0
            if b.icon.SetDesaturated then b.icon:SetDesaturated(dimmed) end
            if st == "missing" then b.icon:SetVertexColor(1, 0.45, 0.45) else b.icon:SetVertexColor(1, 1, 1) end
            -- zarolva (meg sokaig tart / eszel): halvany ikon, az ido latszik
            b.icon:SetAlpha(b.blocked and 0.45 or 1)
            if st == "active" then
                local hex = left < 300 and S.HEX.WARN or S.HEX.GOOD
                b.time:SetText("|cff" .. hex .. FmtLeft(left) .. "|r")
            elseif st == "missing" then
                b.time:SetText("|cffff4444" .. L["off"] .. "|r")
            elseif st == "unknown" then
                b.time:SetText("|cff999999?|r")
            else
                b.time:SetText("")
            end
            b.state = st
        end
    end
end

---------------------------------------------------------------------------
-- Esemenyek
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("BAG_UPDATE_DELAYED")
ev:RegisterEvent("PLAYER_REGEN_DISABLED")
ev:RegisterEvent("PLAYER_REGEN_ENABLED")
pcall(ev.RegisterUnitEvent, ev, "UNIT_SPELLCAST_SUCCEEDED", "player")
pcall(ev.RegisterUnitEvent, ev, "UNIT_AURA", "player")
ev:SetScript("OnEvent", function(_, event, a1)
    if event == "PLAYER_ENTERING_WORLD" then
        readyAt = GetTime() + 5
        C_Timer.After(6, function() F.ConsCheckBags() end)
    elseif event == "BAG_UPDATE_DELAYED" then
        F.ConsCheckBags()
        F.RefreshCons()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if a1 == "player" then C_Timer.After(0.3, function() F.ConsCheckBags() F.RefreshCons() end) end
    elseif event == "UNIT_AURA" then
        if a1 == "player" and not InCombatLockdown() then
            lastRead = 0
            F.RefreshCons()
            if learning then CheckLearn() end
        end
    elseif event == "PLAYER_REGEN_DISABLED" then
        -- meg nincs lockdown: levalasztjuk a panelrol (rejtve is), ugyanott marad a kepernyon
        Park()
        if picker then picker:Hide() end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if pendingLayout then
            pendingLayout = false
            if F.Viewing() then Relayout() elseif strip then strip:SetAlpha(1); strip:Hide(); Park() end
        elseif strip and strip:IsShown() and F.Viewing() then
            Relayout() -- vissza a panelra
        end
    end
end)

-- Debug pillanatkep (Core\DebugLog.lua)
NS.DebugSnapshot("farm", function(out)
    local l = List()
    out[#out + 1] = ("Farm consumables: %d"):format(#l)
    local fd = FD()
    for _, id in ipairs(l) do
        local st, left = F.ConsState(id)
        local learned, lid, spell = BuffOf(id)
        local r = fd and fd.cons and fd.cons[id]
        out[#out + 1] = ("  %s: %s%s | buff %s (%s) spell %s | bags %d | used %d"):format(tostring(id), st,
            left and (" " .. FmtLeft(left)) or "", tostring(learned), tostring(lid), tostring(spell),
            SI.GetItemCount(id), r and r.used or 0)
    end
end)
