-- Consumables (flask, elixir, kaja, scroll, potion), amiket fent tartasz: logika es szamolas.
-- A lista karakterenkent: NS.CharDB().consumables = { itemID, ... } (regen farmCons: atkoltoztetjuk).
-- Az ikonsor a buff emlekezteto "Consumables" sora (AdventurersKit_Buffs\Buffs.lua): aktiv /
-- hianyzo buff, hatralevo ido, darab a taskaban; kattintasra hasznalja (secure gomb), jobb klikk:
-- kiveszi a listabol; a "+" gomb: ra huzott / kattintott item, vagy a taskaban levo consumables.
-- Itt a kozos resz (a Buffs modul nelkul is megy): buff allapot, ujrahasznalas elleni zar, tanulas,
-- es a farm session szamolasa: elhasznalt darab = a taska darabszam csokkenese a session alatt
-- (barhonnan hasznalod: emlekezteto, taska, action bar; arusnal, banknal, postanal, trade / AH
-- alatt nem szamit); a UNIT_SPELLCAST_SUCCEEDED csak ujranezeti a taskat.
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
F.CONS_MAX = MAX

local function FD() return rawget(NS.CharDB(), "farm") end

-- a kivalasztott consumables (karakterenkent)
local function List()
    local c = NS.CharDB()
    local l = rawget(c, "consumables")
    if type(l) ~= "table" then
        -- 0.12 elotti / teszt: a farm consumables listaja (farmCons) lesz a kozos lista
        local old = rawget(c, "farmCons")
        l = type(old) == "table" and old or {}
        rawset(c, "consumables", l)
        rawset(c, "farmCons", nil)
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
-- Az item szint kovetelmenye (GetItemInfo 5.); 0, ha nincs / meg nincs betoltve. Tul magas: meg nem
-- hasznalhato (masik karakteren vetted fel, atvett lista): nem hianyzik, nem kattinthato, szintlepeskor el.
function F.ConsReqLevel(id)
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local ok, lvl = pcall(function() return select(5, get(id)) end)
    return ok and tonumber(lvl) or 0
end
function F.ConsTooHigh(id)
    local req = F.ConsReqLevel(id)
    return req > (UnitLevel("player") or 0), req
end

function F.ConsGuard(id)
    if id and F.ConsTooHigh(id) then return true, "level", nil end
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

-- Az item sajat cooldownja (az elixirek kozos ~5 mp-e is; a GCD-t nem nezzuk): start, dur, hatra
-- (0 = hasznalhato). C_Container.GetItemCooldown vagy a regi GetItemCooldown, amelyik van.
-- Fajta szerinti csoport (a sorban az egyfajtak egymas mellett): az item alosztalya (Consumable =
-- classID 0): 3 Flask, 2 Elixir, 4 Scroll, 5 Food & Drink, 1 Potion, 6 Item Enhancement, 7 Bandage;
-- ismeretlen / egyeb (0, 8) a vegen. Visszaad: rang (kisebb = elobb).
local KIND_RANK = { [3] = 1, [2] = 2, [4] = 3, [5] = 4, [1] = 5, [6] = 6, [7] = 7 }
function F.ConsKind(id)
    local get = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if not get then return 9 end
    local ok, _, _, _, _, _, classID, subID = pcall(get, id)
    if not ok or classID ~= 0 then return 9 end
    return KIND_RANK[subID] or 8
end

function F.ConsCooldown(id)
    local getItemCD = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
    if not (id and getItemCD) then return 0, 0, 0 end
    local ok, start, dur, enable = pcall(getItemCD, id)
    if not ok or not start or start <= 0 or not dur or dur <= 1.5 or enable == 0 then return 0, 0, 0 end
    local left = start + dur - GetTime()
    if left <= 0 then return 0, 0, 0 end
    return start, dur, left
end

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
-- lista valtozas: a buff emlekezteto sora es a farm panel (Consumables / Net sorok) ujra
local function Relayout()
    if NS.RebuildBuffBar then NS.RebuildBuffBar() end
    if F.ConsDrawPicker then F.ConsDrawPicker() end
    if NS.Panel_Update then NS.Panel_Update() end
end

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
    local high, req = F.ConsTooHigh(itemId)
    if high then
        NS.Loud(NS.Print, (L["%s: requires level %d."]):format(select(2, SI.GetItemInfo(itemId)) or ("item:" .. itemId), req))
        return true
    end
    local ok, why = F.ConsAdd(itemId)
    if not ok and why == "max" then NS.Loud(NS.Print, (L["At most %d consumables."]):format(MAX)) end
    return true
end
F.ConsAddFromCursor = AddFromCursor

---------------------------------------------------------------------------
-- Gombok (az ikonsor a buff emlekezteto "Consumables" soraban van: AdventurersKit_Buffs\Buffs.lua).
-- Itt a kozos logika: a secure gomb beallitasa, allapota, tooltipje, kattintas kezelese, a "+"
-- gomb es a valaszto. A Buffs modul nelkul nincs ikonsor; a szamolas (farm session) igy is megy.
---------------------------------------------------------------------------
local picker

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
    local _, ah = NS.ItemPrice(id)
    local vendor = NS.ItemPrice(id)
    local unit = ah or vendor or 0
    Tip.Row(GameTooltip, L["In bags"], SI.GetItemCount(id))
    local fd = FD()
    if fd and fd.running then
        local r = fd.cons and fd.cons[id]
        Tip.Row(GameTooltip, L["Used this farm session"], (r and r.used or 0) .. "  " .. NS.FormatMoney((r and r.used or 0) * unit))
    end
    Tip.Row(GameTooltip, L["Price each"], NS.FormatMoney(unit) .. (ah and "" or ("  |cff888888" .. L["vendor"] .. "|r")))
    if b.blocked then
        Tip.Text(GameTooltip, b.blockWhy == "level" and (L["Requires level %d: usable from that level."]):format(F.ConsReqLevel(id))
            or b.blockWhy == "eating" and L["You are eating: a click does not use another one."]
            or (L["Still active for more than %d min: a click does not use it again (Options > Buffs)."]):format(F.ConsGuardMin()),
            Tip.WARN)
    end
    Tip.Hints(GameTooltip, b.blockWhy == "level" and L["Click: nothing yet (level)"]
        or b.blocked and L["Click: nothing while it is active"] or L["Click: use it"],
        L["Right-click: remove from the consumables"])
    GameTooltip:Show()
end
F.ConsTooltip = ConsTooltip

-- Egy secure gomb (SecureActionButtonTemplate, a hivo hozza letre) kezeloi: tanulas, ujrahasznalas
-- elleni zar, jobb klikk = torles, ra huzott item = hozzaadas, tooltip. Egyszer hivd gombonkent.
function F.ConsBindButton(b)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetAttribute("type1", "macro")
    b:HookScript("PreClick", function(self, button)
        self.cdAtClick = self.itemId and select(3, F.ConsCooldown(self.itemId)) > 0 or nil
        if button ~= "RightButton" and self.itemId and not self.blocked and not self.cdAtClick then StartLearn(self.itemId) end
    end)
    b:HookScript("PostClick", function(self, button)
        if button ~= "RightButton" and self.itemId then
            if self.blocked then
                -- zarolva: nem hasznalta; rovid visszajelzes (legfeljebb 2 mp-enkent)
                local now = GetTime()
                if not self.saidAt or now - self.saidAt > 2 then
                    self.saidAt = now
                    local _, link = SI.GetItemInfo(self.itemId)
                    local msg = self.blockWhy == "level" and L["%s: requires level %d."]
                        or self.blockWhy == "eating" and L["%s: you are eating, not used again."]
                        or self.blockWhy == "used" and L["%s: just used."]
                        or L["%s: still active (%s left), not used again."]
                    NS.Loud(NS.Print, msg:format(link or ("item:" .. self.itemId), self.blockWhy == "level" and F.ConsReqLevel(self.itemId) or FmtLeft(self.blockLeft or 0)))
                end
            elseif self.cdAtClick then
                -- cooldownon volt (pl. masik elixir utan): nem hasznalta; a spiral mutatja, mikor lehet
            elseif not InCombatLockdown() and F.ConsGuardMin() > 0 then
                -- most hasznalta: par mp-ig zarolva, amig az aura (eves / buff) meg nem latszik
                justUsed[self.itemId] = GetTime()
                ApplyGuard(self)
                C_Timer.After(JUST_USED + 0.2, function() F.RefreshCons(true) end)
            end
        end
        if InCombatLockdown() then return end
        if GetCursorInfo() then F.ConsAddFromCursor() return end
        if button == "RightButton" and self.itemId and not self.removing then
            self.removing = true
            local id = self.itemId
            local _, link = SI.GetItemInfo(id)
            if F.ConsRemove(id) then NS.Loud(NS.Print, (L["%s: removed from the consumables."]):format(link or ("item:" .. id))) end
            self.removing = nil
        end
        C_Timer.After(0.5, function() F.ConsCheckBags() F.RefreshCons(true) end)
    end)
    b:SetScript("OnReceiveDrag", function() F.ConsAddFromCursor() end)
    b:SetScript("OnEnter", ConsTooltip)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Harcon kivul: melyik item (makro), ikon
function F.ConsSetupButton(b, id)
    if InCombatLockdown() then return end
    b.itemId = id
    b:SetAttribute("macrotext1", ("/use item:%d"):format(id))
    b.icon:SetTexture(SI.GetItemIcon(id) or "Interface\\Icons\\INV_Misc_QuestionMark")
    ApplyGuard(b)
end

-- Allapot a gombon (harcban is, a secure resz csak harcon kivul): darab, ido (b.time), szinek, zar.
-- Visszaadja az allapotot ("active" / "missing" / "unknown" / "nobuff").
function F.ConsUpdateButton(b)
    local id = b.itemId
    if not id then return end
    local st, left = F.ConsState(id)
    local n = SI.GetItemCount(id)
    if b.count then
        b.count:SetText(n)
        if n > 0 then b.count:SetTextColor(1, 1, 1) else b.count:SetTextColor(1, 0.3, 0.3) end
    end
    ApplyGuard(b)
    local dimmed = st == "missing" or n == 0
    if b.blockWhy == "level" then dimmed = true end
    if b.icon.SetDesaturated then b.icon:SetDesaturated(dimmed) end
    if st == "missing" and b.blockWhy ~= "level" then b.icon:SetVertexColor(1, 0.45, 0.45) else b.icon:SetVertexColor(1, 1, 1) end
    -- zarolva (meg sokaig tart / eszel): halvany ikon, az ido latszik
    b.icon:SetAlpha(b.blocked and 0.45 or 1)
    local cdStart, cdDur, cdLeft = F.ConsCooldown(id)
    if b.cd and b.cdStart ~= cdStart then
        b.cdStart = cdStart
        if cdLeft > 0 then b.cd:SetCooldown(cdStart, cdDur); b.cd:Show() else b.cd:Hide() end
    end
    b.cdLeft = cdLeft
    if b.time then
        if b.blockWhy == "level" then
            b.time:SetText("|cff999999" .. (L["Lvl %d"]):format(F.ConsReqLevel(id)) .. "|r")
        elseif st == "active" then
            local hex = left < 300 and S.HEX.WARN or S.HEX.GOOD
            b.time:SetText("|cff" .. hex .. FmtLeft(left) .. "|r")
        elseif st == "missing" and cdLeft > 0 then
            b.time:SetText("|cffaaaaaa" .. math.ceil(cdLeft) .. "s|r") -- cooldownon: mikor kattinthato
        elseif st == "missing" then
            b.time:SetText("|cffff4444" .. L["off"] .. "|r")
        elseif st == "unknown" then
            b.time:SetText("|cff999999?|r")
        else
            b.time:SetText("")
        end
    end
    b.state = st
    return st, left
end

-- "+" gomb (sima gomb): kattintas = valaszto a taskaban levo consumables-bol, vagy ra huzott item
function F.ConsMakeAddButton(parent, size)
    local add = CreateFrame("Button", nil, parent)
    add:SetSize(size or 22, size or 22)
    add.bg = add:CreateTexture(nil, "BACKGROUND")
    add.bg:SetAllPoints()
    add.bg:SetColorTexture(0, 0, 0, 0.5)
    add.plus = add:CreateTexture(nil, "ARTWORK")
    add.plus:SetTexture("Interface\\Buttons\\UI-PlusButton-Up")
    add.plus:SetSize(16, 16)
    add.plus:SetPoint("CENTER")
    add:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    add:SetScript("OnReceiveDrag", function() F.ConsAddFromCursor() end)
    add:SetScript("OnClick", function(self)
        if InCombatLockdown() then return end
        if F.ConsAddFromCursor() then return end
        F.ConsShowPicker(self)
    end)
    add:SetScript("OnEnter", function(self)
        S.Tip.Simple(self, "ANCHOR_RIGHT", L["Add consumable"],
            L["Flasks, elixirs, food, scrolls you keep up: their buff shows in this row (click to use), and during a farm session what you use counts as its cost (AH price)."],
            L["Click: pick one from your bags"], L["Drag an item here: add it"])
    end)
    add:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return add
end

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

-- Valaszto (kapcsolo lista): felul "Added" = a listad (pipa, kattintas = torles), alatta "In your bags"
-- = a taskaban levo, meg nem felvett consumables (kattintas = hozzaadas). Nyitva marad, minden
-- kattintasra ujrarajzolja magat. A buff emlekezteto "+" gombja es az Options > Buffs gombja nyitja.
local pickBtns = {}
local PICK_PER, PICK_STEP = 10, 26
local function PickBtn(i)
    local p = pickBtns[i]
    if p then return p end
    p = CreateFrame("Button", nil, picker)
    p:SetSize(22, 22)
    p.tex = p:CreateTexture(nil, "ARTWORK")
    p.tex:SetAllPoints()
    p.tex:SetTexCoord(S.TEXCOORD[1], S.TEXCOORD[2], S.TEXCOORD[3], S.TEXCOORD[4])
    p.check = p:CreateTexture(nil, "OVERLAY")
    p.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    p.check:SetSize(16, 16)
    p.check:SetPoint("BOTTOMRIGHT", 4, -4)
    p:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    p:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        pcall(GameTooltip.SetItemByID, GameTooltip, self.itemId)
        if self.req then S.Tip.Text(GameTooltip, (L["Requires level %d"]):format(self.req), S.Tip.WARN) end
        S.Tip.Hints(GameTooltip, self.added and L["Click: remove from the consumables"]
            or self.req and L["Click: nothing yet (level)"] or L["Click: add to the consumables"])
        GameTooltip:Show()
    end)
    p:SetScript("OnLeave", function() GameTooltip:Hide() end)
    p:SetScript("OnClick", function(self)
        if InCombatLockdown() then return end
        if self.added then F.ConsRemove(self.itemId) elseif not self.req then F.ConsAdd(self.itemId) end
        GameTooltip:Hide()
        F.ConsDrawPicker()
    end)
    pickBtns[i] = p
    return p
end

local function Head(key, text)
    picker[key] = picker[key] or picker:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    local fs = picker[key]
    fs:SetTextColor(S.SECTION[1], S.SECTION[2], S.SECTION[3])
    fs:SetText(text)
    return fs
end

-- a valaszto tartalma (nyitva: ujrarajzolas a lista / taska valtozasa utan)
function F.ConsDrawPicker()
    if not (picker and picker:IsShown()) then return end
    for _, p in ipairs(pickBtns) do p:Hide() end
    local y, i = -26, 0
    local function grid(ids, added)
        for k, id in ipairs(ids) do
            i = i + 1
            local p = PickBtn(i)
            p.itemId, p.added = id, added
            local high, req = F.ConsTooHigh(id)
            p.req = high and req or nil
            if p.tex.SetDesaturated then p.tex:SetDesaturated(high) end
            p.tex:SetAlpha(high and 0.4 or 1)
            p.tex:SetTexture(SI.GetItemIcon(id) or "Interface\\Icons\\INV_Misc_QuestionMark")
            p.check:SetShown(added)
            p:ClearAllPoints()
            p:SetPoint("TOPLEFT", picker, "TOPLEFT", 12 + ((k - 1) % PICK_PER) * PICK_STEP, y - math.floor((k - 1) / PICK_PER) * PICK_STEP)
            p:Show()
        end
        return math.max(1, math.ceil(#ids / PICK_PER)) * PICK_STEP
    end
    local list = List()
    local h1 = Head("headAdded", (L["Added (%d/%d) - click to remove"]):format(#list, MAX))
    h1:ClearAllPoints()
    h1:SetPoint("TOPLEFT", 12, y)
    y = y - 16
    picker.none = picker.none or picker:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    picker.none:ClearAllPoints()
    picker.none:SetPoint("TOPLEFT", 12, y - 4)
    picker.none:SetText(L["None yet."])
    picker.none:SetShown(#list == 0)
    y = y - grid(list, true) - 6
    local bag = {}
    for k, id in ipairs(F.ConsBagCandidates()) do if k <= 40 then bag[#bag + 1] = id end end
    local h2 = Head("headBags", L["In your bags - click to add"])
    h2:ClearAllPoints()
    h2:SetPoint("TOPLEFT", 12, y)
    y = y - 16
    picker.empty = picker.empty or picker:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    picker.empty:ClearAllPoints()
    picker.empty:SetPoint("TOPLEFT", 12, y - 4)
    picker.empty:SetText(L["No other consumables in your bags."])
    picker.empty:SetShown(#bag == 0)
    y = y - grid(bag, false)
    picker.hint:ClearAllPoints()
    picker.hint:SetPoint("TOPLEFT", 12, y - 4)
    picker:SetHeight(-y + 4 + 28)
end

local function ShowPicker(anchor)
    if not picker then
        picker = S.Box("AdventurersKitFarmConsPick", 284, 120, L["CONSUMABLES"], "DIALOG")
        picker:SetClampedToScreen(true)
        picker:EnableMouse(true)
        picker.hint = picker:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        picker.hint:SetWidth(260)
        picker.hint:SetJustifyH("LEFT")
        picker.hint:SetWordWrap(true)
        picker.hint:SetText(L["Or drag any item onto the + button in the reminder row."])
        if UISpecialFrames then table.insert(UISpecialFrames, "AdventurersKitFarmConsPick") end
    end
    if picker:IsShown() and picker.anchor == anchor then picker:Hide() return end
    picker.anchor = anchor
    picker:ClearAllPoints()
    picker:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -6)
    picker:Show()
    F.ConsDrawPicker()
end
F.ConsShowPicker = ShowPicker
F.ConsPicker = function() return picker end
F.ConsPickButtons = pickBtns -- tests\run.lua

-- Aurak ujraolvasasa (harcon kivul, legfeljebb masodpercenkent; force: azonnal), tanulas, es a
-- buff emlekezteto Consumables soranak frissitese (NS.RefreshConsRow, a Buffs modul adja)
local lastRead = 0
function F.RefreshCons(force)
    if not InCombatLockdown() and (force or GetTime() - lastRead >= 1) then
        lastRead = GetTime()
        ReadAuras()
        CheckLearn()
    end
    if NS.RefreshConsRow then NS.RefreshConsRow() end
end

---------------------------------------------------------------------------
-- Esemenyek
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("BAG_UPDATE_DELAYED")
ev:RegisterEvent("PLAYER_REGEN_DISABLED")
ev:RegisterEvent("BAG_UPDATE_COOLDOWN")
ev:RegisterEvent("PLAYER_LEVEL_UP")
ev:RegisterEvent("SPELL_UPDATE_COOLDOWN")
pcall(ev.RegisterUnitEvent, ev, "UNIT_SPELLCAST_SUCCEEDED", "player")
pcall(ev.RegisterUnitEvent, ev, "UNIT_AURA", "player")
ev:SetScript("OnEvent", function(_, event, a1)
    if event == "PLAYER_ENTERING_WORLD" then
        readyAt = GetTime() + 5
        C_Timer.After(6, function() F.ConsCheckBags() end)
    elseif event == "BAG_UPDATE_DELAYED" then
        F.ConsCheckBags()
        if F.ConsDrawPicker then F.ConsDrawPicker() end
        F.RefreshCons()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if a1 == "player" then C_Timer.After(0.3, function() F.ConsCheckBags() F.RefreshCons() end) end
    elseif event == "UNIT_AURA" then
        if a1 == "player" and not InCombatLockdown() then
            F.RefreshCons(true)
        end
    elseif event == "PLAYER_LEVEL_UP" then
        -- az uj szinttol hasznalhato consumable-ok: kattinthatok, hianyzonak szamitanak (UnitLevel kesik)
        C_Timer.After(0.5, function()
            F.RefreshCons(true)
            if NS.RebuildBuffBar then NS.RebuildBuffBar() end
            if F.ConsDrawPicker then F.ConsDrawPicker() end
        end)
    elseif event == "BAG_UPDATE_COOLDOWN" or event == "SPELL_UPDATE_COOLDOWN" then
        if NS.RefreshConsRow then NS.RefreshConsRow() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        if picker then picker:Hide() end
    end
end)

-- Debug pillanatkep (Core\DebugLog.lua)
NS.DebugSnapshot("farm", function(out)
    local l = List()
    out[#out + 1] = ("Consumables: %d (guard %d min)"):format(#l, F.ConsGuardMin())
    local fd = FD()
    for _, id in ipairs(l) do
        local st, left = F.ConsState(id)
        local learned, lid, spell = BuffOf(id)
        local r = fd and fd.cons and fd.cons[id]
        local blocked, why = F.ConsGuard(id)
        out[#out + 1] = ("  %s: %s%s | buff %s (%s) spell %s | bags %d | used %d%s"):format(tostring(id), st,
            left and (" " .. FmtLeft(left)) or "", tostring(learned), tostring(lid), tostring(spell),
            SI.GetItemCount(id), r and r.used or 0, blocked and (" | blocked: " .. tostring(why)) or "")
    end
end)
