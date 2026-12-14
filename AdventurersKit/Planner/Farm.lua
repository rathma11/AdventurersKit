-- Farm session: ido, XP (+ /ora, ETA a szintig), lootolt arany, lootolt itemek erteke
-- (vendor ar, es "legjobb eladas" = max(AH ar, vendor ar), ha van aukcios addon).
-- Inditas / leallitas: a panel ikonsoraban az ora gomb, vagy /ak farm (start / stop / pause / reset).
-- Futas kozben a quest panelen latszik, mint egy quest (UI\Panel.lua: NS.FarmViewing), az utvonal
-- elso allomasakent; leallitaskor osszegzo ablak (kill, XP, szint, arany, itemek).
-- A futo session karakterenkent mentve (NS.CharDB().farm): /reload es ujra belepes utan folytatodik.
-- Az eltelt idobe a kijelentkezett ido NEM szamit bele: masodpercenkent adjuk hozza a jatekban
-- toltott idot (GetTime kulonbseg), igy offline / betoltokepernyon toltott ido kimarad.
-- Lootolt arany: csak a CHAT_MSG_MONEY (felvett / csapatban elosztott penz); vendor eladas es quest
-- jutalom nem ilyen uzenet, azok csak a "Net gold change" sorban latszanak (GetMoney kulonbseg).
-- Lootolt item: csak a "You receive loot" uzenetek (LOOT_ITEM_SELF*), a vasarolt / quest jutalom
-- ("You receive item") nem.
local ADDON_NAME, NS = ...
local L = NS.L
local GetItemInfo = NS.SafeItem.GetItemInfo
local GetItemInfoInstant = NS.SafeItem.GetItemInfoInstant

local F = {}
NS.Farm = F

---------------------------------------------------------------------------
-- Tiszta segedfuggvenyek (tests\run.lua is hivja oket)
---------------------------------------------------------------------------
-- Formatum string (pl. "%d Gold", "You receive loot: %sx%d.") -> Lua minta: a %s / %d elkapva,
-- a tobbes szam jeloles (|4arany:aranyak;) barmilyen szo.
local function FormatToPattern(fmt)
    local out, i = {}, 1
    while i <= #fmt do
        local c = fmt:sub(i, i)
        local spec, len = fmt:match("^%%%d*%$?([sd])()", i)
        if spec then
            out[#out + 1] = spec == "s" and "(.+)" or "(%d+)"
            i = len
        elseif fmt:find("^|4[^;]*;", i) then
            local _, e = fmt:find("^|4[^;]*;", i)
            out[#out + 1] = "%S+"
            i = e + 1
        else
            out[#out + 1] = c:find("[%^%$%(%)%%%.%[%]%*%+%-%?]") and ("%" .. c) or c
            i = i + 1
        end
    end
    return table.concat(out)
end
F.FormatToPattern = FormatToPattern

local moneyPatterns
local function MoneyPatterns()
    if moneyPatterns then return moneyPatterns end
    moneyPatterns = {
        { FormatToPattern(rawget(_G, "GOLD_AMOUNT") or "%d Gold"), 10000 },
        { FormatToPattern(rawget(_G, "SILVER_AMOUNT") or "%d Silver"), 100 },
        { FormatToPattern(rawget(_G, "COPPER_AMOUNT") or "%d Copper"), 1 },
    }
    return moneyPatterns
end
-- "You loot 1 Gold, 2 Silver, 3 Copper" / "Your share of the loot is 5 Silver." -> rezben
function F.ParseMoney(msg)
    if type(msg) ~= "string" then return 0 end
    local total = 0
    for _, p in ipairs(MoneyPatterns()) do
        local n = msg:match(p[1])
        if n then total = total + tonumber(n) * p[2] end
    end
    return total
end

local lootPatterns
local function LootPatterns()
    if lootPatterns then return lootPatterns end
    lootPatterns = {}
    -- a tobbszoros elol, kulonben az egyszeres elnyelne az "x3"-at
    for _, k in ipairs({ { "LOOT_ITEM_SELF_MULTIPLE", "You receive loot: %sx%d." },
        { "LOOT_ITEM_SELF", "You receive loot: %s." } }) do
        lootPatterns[#lootPatterns + 1] = "^" .. FormatToPattern(rawget(_G, k[1]) or k[2]) .. "$"
    end
    return lootPatterns
end
-- sajat loot uzenet -> itemID, link, darab (mas uzenetre nil)
function F.ParseLoot(msg)
    if type(msg) ~= "string" then return end
    for _, p in ipairs(LootPatterns()) do
        local link, n = msg:match(p)
        if link then
            local id = tonumber(link:match("|Hitem:(%d+)") or link:match("item:(%d+)"))
            if id then return id, link, tonumber(n) or 1 end
        end
    end
end

-- rez -> penz ermeikonokkal (a kozos NS.FormatMoney, Core\Prices.lua); plain: "1g 2s 3c" szoveg
function F.FormatMoney(c, plain) return NS.FormatMoney(c, plain) end

function F.FormatTime(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h, m, s = math.floor(sec / 3600), math.floor(sec / 60) % 60, sec % 60
    if h > 0 then return ("%d:%02d:%02d"):format(h, m, s) end
    return ("%d:%02d"):format(m, s)
end
local function FormatETA(sec)
    if not sec or sec ~= sec or sec == math.huge then return "?" end
    sec = math.floor(sec + 0.5)
    local h, m = math.floor(sec / 3600), math.floor(sec / 60) % 60
    if h > 0 then return ("%dh %02dm"):format(h, m) end
    return ("%dm"):format(math.max(1, m))
end
local function Num(n)
    n = math.floor((tonumber(n) or 0) + 0.5)
    local s = tostring(math.abs(n))
    s = s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    return (n < 0 and "-" or "") .. s
end
F.Num = Num

---------------------------------------------------------------------------
-- Aukcios ar: a kozos NS.ItemPrice (Core\Prices.lua: Auctionator, TSM, Auctioneer, sajat AH scan)
---------------------------------------------------------------------------
local function AHPrice(id, link)
    local _, ah, _, src, age = NS.ItemPrice(link or id)
    if ah then return ah, src, age end
end
F.AHPrice = AHPrice
-- van-e aukcios addon (a "Best sale" sor csak ekkor latszik)
function F.AHSource() return NS.PriceAddon() end

---------------------------------------------------------------------------
-- Session adatok
---------------------------------------------------------------------------
local function DB()
    local c = NS.CharDB()
    return rawget(c, "farm")
end

local pendingInfo = {} -- itemID -> true: GetItemInfo meg nem adott sellPrice-t

-- sellPrice (11.) es bindType (14.) bekerese; nil = meg nem tolt be
local function ItemPrice(rec, id)
    if rec.sell ~= nil then return rec.sell end
    local name, link, _, _, _, _, _, _, _, _, sell, _, _, bind = GetItemInfo(id)
    if not name then pendingInfo[id] = true return nil end
    rec.sell = tonumber(sell) or 0
    rec.bop = (bind == 1) or nil
    rec.name = name
    if link then rec.link = link end
    pendingInfo[id] = nil
    return rec.sell
end

-- Egy item ertekei: vendor (darab * sellPrice), legjobb (darab * max(AH, vendor)); a nem
-- eladhato (sellPrice 0) 0, a BoP nem mehet AH-ra.
local function ItemValue(rec, id)
    local sell = ItemPrice(rec, id)
    if sell == nil then return nil end
    local n = rec.n or 0
    if sell <= 0 then return 0, 0 end
    local best, src, age, why = sell, "vendor", nil, nil
    if rec.bop then
        why = "bop"                                   -- soulbound: csak vendor
    else
        local ah, s, a = AHPrice(id, rec.link)
        if not ah then why = "noah"                   -- nincs AH ara: vendor ar
        elseif ah > best then best, src, age = ah, s, a
        else why = "lower" end                        -- az AH ar kevesebb a vendor arnal
    end
    return n * sell, n * best, src, age, why
end

-- ETA a szintig az alap (rested nelkuli) tempobol: amig van rested pool, a kill dupla XP-t ad
-- (a bonus a poolbol fogy), utana sima. need XP-hez: rested resz = min(pool, need / 2),
-- a tobbit alap tempoval kell osszeszedni: ido = (need - min(pool, need / 2)) / alap ora.
function F.EtaSeconds(need, baseH, pool)
    if not (need and baseH and baseH > 0) then return nil end
    local fromRested = math.min(math.max(0, pool or 0), need / 2)
    return (need - fromRested) / baseH * 3600
end

-- "Mangy Wolf dies, you gain 250 experience. (+125 exp Rested bonus)" -> 125. A csapat bonus
-- ("+20 exp group bonus") nem rested. Csak az angol kliens szovege (a felhasznalo enUS).
function F.ParseRested(msg)
    if type(msg) ~= "string" then return 0 end
    for n, what in msg:gmatch("%(%s*%+?(%d+)%s+exp%s+([^%)]-)%s+bonus%)") do
        if what:lower() == "rested" then return tonumber(n) or 0 end
    end
    return 0
end

-- Osszesites: idot, XP-t, penzt, erteket es oras rataikat egy tablaba
function F.Totals(fd, now)
    fd = fd or DB()
    if not fd then return nil end
    local t = { elapsed = fd.elapsed or 0, xp = fd.xp or 0, money = fd.money or 0,
        vendor = 0, best = 0, pending = 0, items = {}, ahItems = 0, fallback = 0 }
    for id, rec in pairs(fd.items or {}) do
        local v, b, src, age, why = ItemValue(rec, id)
        if v == nil then
            t.pending = t.pending + 1
        else
            t.vendor, t.best = t.vendor + v, t.best + b
            -- AH aron szamolt / vendor arra visszaeso (nincs AH ar, BoP, vagy az AH olcsobb) eladhato itemek
            if v > 0 then
                if why then t.fallback = t.fallback + 1 else t.ahItems = t.ahItems + 1 end
            end
            t.items[#t.items + 1] = { id = id, n = rec.n, link = rec.link or rec.name or ("item:" .. id), vendor = v, best = b, src = src, age = age }
        end
    end
    table.sort(t.items, function(a, b)
        if a.best ~= b.best then return a.best > b.best end
        return a.id < b.id
    end)
    local h = t.elapsed / 3600
    -- rested: a kill XP-bol ennyi volt a rested bonus; a "sajat" (alap) XP ennyivel kevesebb
    t.rested = math.min(fd.rested or 0, t.xp)
    t.restedLeft = math.max(0, tonumber(GetXPExhaustion and GetXPExhaustion()) or 0)
    if t.elapsed >= 60 then
        t.xpH = t.xp / h
        t.baseH = (t.xp - t.rested) / h
        t.goldH = (t.money + t.vendor) / h
        t.bestH = (t.money + t.best) / h
    end
    local lvl = UnitLevel("player") or 1
    local maxLvl = (GetMaxPlayerLevel and GetMaxPlayerLevel()) or 60
    if lvl < maxLvl then
        t.need = math.max(0, (UnitXPMax("player") or 0) - (UnitXP("player") or 0))
        t.eta = F.EtaSeconds(t.need, t.baseH, t.restedLeft)
    end
    if fd.moneyStart then t.net = (GetMoney() or 0) - fd.moneyStart end
    -- consumables (Planner\FarmConsumables.lua) es a tiszta haszon: loot ertek - consumables
    t.loot = t.money + (F.AHSource() and t.best or t.vendor)
    t.cons = F.ConsCost and F.ConsCost(fd) or { total = 0, list = {} }
    t.consCost = t.cons.total or 0
    t.profit = t.loot - t.consCost
    -- ket tiszta haszon: ha mindent eladsz az AH-n (csak aukcios addonnal), es ha mindent vendorolsz
    -- (sok item 1 ezustert all az AH-n es sosem kel el: ez a biztos szam)
    t.profitV = t.money + t.vendor - t.consCost
    t.profitAH = F.AHSource() and (t.money + t.best - t.consCost) or nil
    if t.elapsed >= 60 then
        t.profitH = t.profit / h
        t.profitVH = t.profitV / h
        t.profitAHH = t.profitAH and t.profitAH / h or nil
    end
    return t
end

-- Osszeg + ora rata tabla (osszegzo "TOTAL AND PER HOUR", arany tooltip): mindig ugyanazok a sorok,
-- hogy a sessionok osszevethetok. { label, total (szoveg), rate (szoveg vagy nil), tip = "xp" | "gold" }
function F.RateTable(t, fd)
    local src = F.AHSource()
    local h = t.elapsed >= 60 and (t.elapsed / 3600) or nil
    local function num(v) return { Num(v), h and Num(math.floor(v / h + 0.5)) or nil } end
    local function money(v) return { F.FormatMoney(v), h and F.FormatMoney(v / h) or nil } end
    local out = {}
    local function add(label, pair, tip, color)
        out[#out + 1] = { label = label, total = pair[1], rate = pair[2], tip = tip, color = color }
    end
    add(L["XP"], num(t.xp), "xp")
    add(L["Kills"], num(fd and fd.killCount or 0), "xp")
    add(L["Looted gold"], money(t.money), "gold")
    add(L["Items (vendor)"], money(t.vendor), "gold")
    if src then add(L["Items (AH)"], money(t.best), "gold") else add(L["Items (AH)"], { "-" }, "gold") end
    add(L["Consumables"], money(-(t.consCost or 0)), "gold")
    if src then add(L["Net (sell on AH)"], money(t.profitAH), "gold", t.profitAH >= 0 and "good" or "bad") end
    add(L["Net (vendor all)"], money(t.profitV), "gold", t.profitV >= 0 and "good" or "bad")
    return out
end

function F.IsRunning() local fd = DB() return fd and fd.running or false end
function F.IsPaused() local fd = DB() return fd and fd.running and fd.paused or false end

local lastTick -- GetTime() az utolso idohozzaadaskor (nem mentjuk: belepeskor ujraindul)
local function Accumulate()
    local fd = DB()
    local now = GetTime()
    if fd and fd.running and not fd.paused and lastTick then
        local d = now - lastTick
        -- nagy ugras (pl. betoltes alatt megallt a kliens): legfeljebb 5 mp szamit
        if d > 0 then fd.elapsed = (fd.elapsed or 0) + math.min(d, 5) end
    end
    lastTick = now
end
F.Accumulate = Accumulate

local function BaselineXP(fd)
    fd.lastXP, fd.lastMax, fd.lastLevel = UnitXP("player") or 0, UnitXPMax("player") or 0, UnitLevel("player") or 1
end

-- XP valtozas; szintlepesnel (akar elobb jon az XP esemeny, mint a szint) az elozo szint maradeka + az uj XP
function F.OnXP()
    local fd = DB()
    if not (fd and fd.running) then return end
    local cur, max, lvl = UnitXP("player") or 0, UnitXPMax("player") or 0, UnitLevel("player") or 1
    if fd.lastXP == nil then BaselineXP(fd) return end
    local d
    if lvl > (fd.lastLevel or lvl) then
        d = math.max(0, (fd.lastMax or 0) - fd.lastXP) + cur
        fd.lastLevel = lvl
    elseif cur < fd.lastXP then
        d = math.max(0, (fd.lastMax or 0) - fd.lastXP) + cur
        fd.lastLevel = lvl + 1 -- a szint meg nem frissult; a kovetkezo esemenyen mar ez lesz
    else
        d = cur - fd.lastXP
    end
    if not fd.paused and d > 0 then fd.xp = (fd.xp or 0) + d end
    if d ~= 0 then NS.Debug("farm", "xp %+d%s (total %d)", d, fd.paused and " ignored: paused" or "", fd.xp or 0) end
    fd.lastXP, fd.lastMax = cur, max
end

function F.OnMoneyMsg(msg)
    local fd = DB()
    if not (fd and fd.running) or fd.paused then return end
    local c = F.ParseMoney(msg)
    if c > 0 then
        fd.money = (fd.money or 0) + c
        F.AttributeMoney(fd, c)
    end
    NS.Debug("farm", "money %s -> %d copper (looted total %d)", tostring(msg), c, fd.money or 0)
end

function F.OnLootMsg(msg)
    local fd = DB()
    if not (fd and fd.running) or fd.paused then return end
    local id, link, n = F.ParseLoot(msg)
    if not id then
        if NS.DebugOn("farm") then NS.Debug("farm", "loot line not mine / not parsed: %s", NS.DebugPlain(tostring(msg))) end
        return
    end
    NS.Debug("farm", "loot item %s x%d", tostring(id), n or 0)
    fd.items = fd.items or {}
    local rec = fd.items[id]
    if not rec then rec = {}; fd.items[id] = rec end
    rec.n = (rec.n or 0) + n
    rec.link = rec.link or link
    ItemPrice(rec, id)
    F.AttributeItem(fd, id, n)
end

function F.OnItemInfo(id)
    id = tonumber(id)
    if not (id and pendingInfo[id]) then return end
    local fd = DB()
    local rec = fd and fd.items and fd.items[id]
    if rec then ItemPrice(rec, id) else pendingInfo[id] = nil end
end

-- Kill: "X dies, you gain N experience" (CHAT_MSG_COMBAT_XP_GAIN; a combat log tiltott, mint a Pace.lua-ban)
function F.OnKillMsg(msg)
    local fd = DB()
    if not (fd and fd.running) or fd.paused or type(msg) ~= "string" or NS.IsSecret(msg) then return end
    local name = msg:match("^(.-) dies")
    if not name or name == "" then NS.Debug("farm", "xp line, not a kill: %s", msg) return end
    NS.Debug("farm", "kill %s: %s", name, msg)
    fd.kills = fd.kills or {}
    fd.kills[name] = (fd.kills[name] or 0) + 1
    fd.killCount = (fd.killCount or 0) + 1
    fd.rested = (fd.rested or 0) + F.ParseRested(msg)
    -- kill XP (a rested bonusszal egyutt): a tobbi XP (quest leadas, felfedezes) = osszes - kill XP
    local xp = tonumber(msg:match("you gain (%d+) experience")) or 0
    fd.killXP = (fd.killXP or 0) + xp
    F.RecordKill(fd, name, xp, F.InCombat(), GetTime())
end

---------------------------------------------------------------------------
-- Mobonkent es pullonkent (prot paladin nagy AoE pullok)
-- fd.mobs[nev] = { n, xp, minL, maxL, money, items = { [itemID] = db }, itemN }
-- fd.pullList = { { n, xp, d (mp harcban), c (rez), i (item db) }, ... } (max PULL_CAP)
-- A kill a CHAT_MSG_COMBAT_XP_GAIN uzenetbol jon (a combat log ezen a kliensen tiltott, lasd
-- Planner\Events.lua), ezert az XP nelkuli (szurke) mob kill nem szamit.
-- A mob szintje: amit a celpont / mouseover / nameplate mutatott errol a nevrol (UnitLevel).
-- Loot: a LOOT_OPENED forras GUID-jabol (GetLootSourceInfo) a mob neve; ha nem ismert, az utolso
-- megolt mob kapja. Egy pull = egy harc (PLAYER_REGEN_DISABLED .. ENABLED) killjei; a harc utani
-- loot az utolso pullhoz megy.
---------------------------------------------------------------------------
local PULL_CAP = 2000
local seenLevel = {}  -- mob nev -> { min, max } (csak memoriaban)
local guidName = {}   -- GUID -> mob nev
local npcName = {}    -- NPC ID -> mob nev
local combatStart, lastPullEnd
local lootPending     -- { at, money = { { name, c } }, items = { [id] = { { name, n } } } }

function F.InCombat()
    if InCombatLockdown and InCombatLockdown() then return true end
    local ok, c = pcall(UnitAffectingCombat, "player")
    return ok and c == true
end

-- "Creature-0-1-2-3-<npcID>-<spawn>" -> tipus, npcID
function F.GuidNpc(guid)
    if type(guid) ~= "string" or NS.IsSecret(guid) then return end
    local kind, id = guid:match("^(%a+)%-[^%-]*%-[^%-]*%-[^%-]*%-[^%-]*%-(%d+)")
    return kind, tonumber(id)
end

-- egy unit (celpont, mouseover, nameplate) neve, GUID-ja, szintje; secret / jatekos / barat: kimarad
function F.SeeUnit(unit)
    local fd = DB()
    if not (fd and fd.running) then return end
    pcall(function()
        if not UnitExists(unit) or UnitIsPlayer(unit) then return end
        local att = UnitCanAttack("player", unit)
        if NS.IsSecret(att) or not att then return end
        local name, guid, lvl = UnitName(unit), UnitGUID(unit), UnitLevel(unit)
        if type(name) ~= "string" or NS.IsSecret(name) or name == "" then return end
        if type(guid) == "string" and not NS.IsSecret(guid) then
            guidName[guid] = name
            local kind, id = F.GuidNpc(guid)
            if id and (kind == "Creature" or kind == "Vehicle") then npcName[id] = name end
        end
        if not NS.IsSecret(lvl) then
            lvl = tonumber(lvl)
            if lvl and lvl > 0 then
                local s = seenLevel[name]
                if not s then seenLevel[name] = { lvl, lvl }
                else s[1], s[2] = math.min(s[1], lvl), math.max(s[2], lvl) end
                local m = fd.mobs and fd.mobs[name]
                if m then
                    m.minL, m.maxL = math.min(m.minL or lvl, lvl), math.max(m.maxL or lvl, lvl)
                end
            end
        end
    end)
end

local function MobRec(fd, name)
    fd.mobs = fd.mobs or {}
    local m = fd.mobs[name]
    if not m then
        m = { n = 0, xp = 0, money = 0, items = {}, itemN = 0 }
        fd.mobs[name] = m
    end
    return m
end

function F.CombatStart(now) combatStart = now or GetTime() end

-- harc vege: a nyitott pull lezarul (hossza a harc ideje)
function F.CombatEnd(fd, now)
    fd = fd or DB()
    now = now or GetTime()
    if fd and fd.pullOpen then
        local p = fd.pullList and fd.pullList[fd.pullOpen]
        if p and p.t0 then p.d = math.max(0, now - p.t0) end
        if p then p.t0 = nil end
        fd.pullOpen = nil
        lastPullEnd = now
    end
    combatStart = nil
end

-- egy kill: mob rekord (db, XP, szint) es a pull (harcban az aktualis, kulonben ha most ert
-- veget egy harc, ahhoz, egyebkent egy 1 mobos pull)
function F.RecordKill(fd, name, xp, inCombat, now)
    if not (fd and type(name) == "string" and name ~= "") then return end
    now = now or GetTime()
    xp = tonumber(xp) or 0
    local m = MobRec(fd, name)
    m.n, m.xp = m.n + 1, m.xp + xp
    local s = seenLevel[name]
    if s then m.minL, m.maxL = math.min(m.minL or s[1], s[1]), math.max(m.maxL or s[2], s[2]) end
    fd.lastMob = name
    fd.pullList = fd.pullList or {}
    local p
    if fd.pullOpen then
        p = fd.pullList[fd.pullOpen]
    elseif inCombat then
        p = { n = 0, xp = 0, d = 0, c = 0, i = 0, t0 = combatStart or now }
        if #fd.pullList >= PULL_CAP then table.remove(fd.pullList, 1) end
        fd.pullList[#fd.pullList + 1] = p
        fd.pullOpen = #fd.pullList
    elseif lastPullEnd and now - lastPullEnd < 5 and fd.pullList[#fd.pullList] then
        p = fd.pullList[#fd.pullList] -- a harc vege utan meghalt (DoT, Consecration)
    else
        p = { n = 0, xp = 0, d = 0, c = 0, i = 0 }
        if #fd.pullList >= PULL_CAP then table.remove(fd.pullList, 1) end
        fd.pullList[#fd.pullList + 1] = p
    end
    if p then p.n, p.xp = p.n + 1, p.xp + xp end
end

-- loot ablak: forrasonkent (GUID) melyik mobbol mi jon (penz: a forras mennyisege a rez)
function F.OnLootOpened()
    local fd = DB()
    if not (fd and fd.running) or fd.paused then return end
    if not (GetNumLootItems and GetLootSourceInfo) then return end
    local pend = { at = GetTime(), money = {}, items = {} }
    local function NameOf(guid)
        if type(guid) ~= "string" or NS.IsSecret(guid) then return nil end
        local kind, id = F.GuidNpc(guid)
        if kind and kind ~= "Creature" and kind ~= "Vehicle" then return false end -- lada, banyaszat: nem mob
        return guidName[guid] or (id and npcName[id]) or nil
    end
    pcall(function()
        for slot = 1, (GetNumLootItems() or 0) do
            local link = GetLootSlotLink and GetLootSlotLink(slot)
            local id = type(link) == "string" and not NS.IsSecret(link) and tonumber(link:match("item:(%d+)")) or nil
            local src = { GetLootSourceInfo(slot) }
            for k = 1, #src, 2 do
                local name, q = NameOf(src[k]), tonumber(src[k + 1]) or 0
                if id then
                    pend.items[id] = pend.items[id] or {}
                    table.insert(pend.items[id], { name = name, n = math.max(1, q) })
                elseif q > 0 then
                    table.insert(pend.money, { name = name, c = q })
                end
            end
        end
    end)
    lootPending = pend
end

local function Pending()
    if lootPending and GetTime() - lootPending.at < 60 then return lootPending end
end

local function LastPull(fd) return fd.pullList and fd.pullList[#fd.pullList] end

-- item loot -> mob(ok) es pull; nev nelkuli forras (nem ismert GUID): az utolso megolt mob,
-- false (lada / banyaszat): egyik mob sem
function F.AttributeItem(fd, id, n)
    local list = Pending() and Pending().items[id]
    local left, object = n, false
    local function give(name, k)
        if not name then return end
        local m = MobRec(fd, name)
        m.items[id] = (m.items[id] or 0) + k
        m.itemN = m.itemN + k
    end
    while left > 0 and list and list[1] do
        local e = list[1]
        local take = math.min(left, e.n)
        if e.name == false then object = true else give(e.name or fd.lastMob, take) end
        e.n, left = e.n - take, left - take
        if e.n <= 0 then table.remove(list, 1) end
    end
    if left > 0 and not object then give(fd.lastMob, left) end
    local p = LastPull(fd)
    if p then p.i = (p.i or 0) + n end
end

-- penz loot: a loot ablak forrasai kozott aranyosan, kulonben az utolso megolt mob
function F.AttributeMoney(fd, c)
    local pend = Pending()
    local list, total = pend and pend.money or {}, 0
    for _, e in ipairs(list) do total = total + e.c end
    if total > 0 then
        local given = 0
        for k, e in ipairs(list) do
            local part = (k == #list) and (c - given) or math.floor(c * e.c / total + 0.5)
            given = given + part
            local name = e.name
            if name == nil then name = fd.lastMob end
            if name and part > 0 then local m = MobRec(fd, name); m.money = m.money + part end
        end
        pend.money = {}
    elseif fd.lastMob then
        local m = MobRec(fd, fd.lastMob)
        m.money = m.money + c
    end
    local p = LastPull(fd)
    if p then p.c = (p.c or 0) + c end
end

-- egy item darabjanak erteke (AH aron, ha van aukcios addon, kulonben vendor)
local function UnitValue(fd, id)
    local rec = fd.items and fd.items[id]
    if not rec or (rec.n or 0) <= 0 then return 0 end
    local v, b = ItemValue(rec, id)
    if v == nil then return 0 end
    return (F.AHSource() and b or v) / rec.n
end

-- mobonkenti tabla, a legtobbet olt elol
function F.MobStats(fd)
    fd = fd or DB()
    local out = {}
    for name, m in pairs(fd and fd.mobs or {}) do
        local value = 0
        for id, n in pairs(m.items or {}) do value = value + n * UnitValue(fd, id) end
        out[#out + 1] = { name = name, n = m.n or 0, xp = m.xp or 0, avgXP = (m.n or 0) > 0 and m.xp / m.n or nil,
            minL = m.minL, maxL = m.maxL, money = m.money or 0, itemN = m.itemN or 0, value = value, items = m.items }
    end
    table.sort(out, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return a.name < b.name
    end)
    return out
end

function F.LevelText(minL, maxL)
    if not minL then return nil end
    if minL == maxL then return tostring(minL) end
    return minL .. "-" .. maxL
end

-- "Scarlet Defender x30 (51-53)"
function F.MobLabel(m)
    local lv = F.LevelText(m.minL, m.maxL)
    return m.name .. " x" .. m.n .. (lv and (" (" .. lv .. ")") or "")
end

-- "avg 1,250 XP | 2g 10s | 14 items (4g)"
function F.MobLine(m, plain)
    local parts = { (L["avg %s XP"]):format(m.avgXP and Num(m.avgXP) or "0") }
    parts[#parts + 1] = F.FormatMoney(m.money, plain)
    parts[#parts + 1] = (L["%d items"]):format(m.itemN) .. (m.value > 0 and (" (" .. F.FormatMoney(m.value, plain) .. ")") or "")
    return table.concat(parts, " | ")
end

-- pull statisztika: db, atlag mob, legnagyobb, atlag XP, XP / perc harcban
function F.PullStats(fd)
    fd = fd or DB()
    local s = { count = 0, mobs = 0, xp = 0, time = 0, money = 0, items = 0 }
    for _, p in ipairs(fd and fd.pullList or {}) do
        if (p.n or 0) > 0 then
            s.count, s.mobs, s.xp = s.count + 1, s.mobs + p.n, s.xp + (p.xp or 0)
            s.time = s.time + (p.d or 0)
            s.money, s.items = s.money + (p.c or 0), s.items + (p.i or 0)
            if not s.biggest or p.n > s.biggest.n or (p.n == s.biggest.n and (p.xp or 0) > (s.biggest.xp or 0)) then
                s.biggest = p
            end
        end
    end
    if s.count > 0 then
        s.avgMobs = s.mobs / s.count
        s.avgXP = s.xp / s.count
    end
    if s.time >= 1 then s.xpMin = s.xp / (s.time / 60) end
    return s
end

-- tests\run.lua: a memoriabeli cache-ek
function F.ResetMobCache()
    wipe(seenLevel); wipe(guidName); wipe(npcName)
    combatStart, lastPullEnd, lootPending = nil, nil, nil
end

---------------------------------------------------------------------------
-- XP minta az utolso ~5 perc tempojahoz: 30 mp-enkent { eltelt ido, XP } (csak memoriaban)
---------------------------------------------------------------------------
local xpSamples = {}
local RECENT = 300
function F.SampleXP(fd)
    fd = fd or DB()
    if not (fd and fd.running) then return end
    local e = fd.elapsed or 0
    local last = xpSamples[#xpSamples]
    if last and e - last.e < 30 then return end
    xpSamples[#xpSamples + 1] = { e = e, xp = fd.xp or 0 }
    while #xpSamples > 2 and e - xpSamples[2].e >= RECENT do table.remove(xpSamples, 1) end
end
function F.ResetSamples() wipe(xpSamples) end
-- XP / ora az utolso ~5 percben (legalabb 2 perc minta kell), kulonben nil
function F.RecentXPH(fd)
    fd = fd or DB()
    local first = xpSamples[1]
    if not (fd and first) then return nil end
    local span = (fd.elapsed or 0) - first.e
    if span < 120 then return nil end
    return ((fd.xp or 0) - first.xp) / span * 3600, span
end

-- XP adatok a tooltiphez: kill XP (alap / rested), quest es egyeb XP, kill atlag, killek a szintig,
-- ETA rested poollal es anelkul, a rested pool hany killig tart, szint haladas, session a szint %-aban
function F.XPStats(t, fd)
    fd = fd or DB()
    local s = {}
    local kills = fd and fd.killCount or 0
    s.killXP = math.min(t.xp, fd and fd.killXP or 0)
    s.rested = math.min(t.rested or 0, s.killXP)
    s.baseKill = s.killXP - s.rested
    s.other = math.max(0, t.xp - s.killXP)
    s.kills = kills
    if kills > 0 then
        s.perKill = s.killXP / kills
        s.basePerKill = s.baseKill / kills
    end
    s.cur, s.max = UnitXP("player") or 0, UnitXPMax("player") or 0
    s.pct = s.max > 0 and s.cur / s.max * 100 or nil
    s.sessionPct = s.max > 0 and t.xp / s.max * 100 or nil
    s.pool = t.restedLeft or 0
    if t.need and s.basePerKill and s.basePerKill > 0 then
        -- rested killnel a bonus = alap XP (dupla), amig van pool: killek = (need - min(pool, need/2)) / alap
        s.killsToLevel = math.ceil((t.need - math.min(s.pool, t.need / 2)) / s.basePerKill)
        if s.pool > 0 then s.poolKills = math.ceil(s.pool / s.basePerKill) end
    end
    s.recentH = F.RecentXPH(fd)
    if t.need then
        s.etaRested = t.eta
        if t.baseH and t.baseH > 0 then s.etaNoRested = t.need / t.baseH * 3600 end
    end
    return s
end

-- legtobbet olt mobok: { { name, n }, ... } csokkeno sorrendben
function F.TopKills(fd, max)
    local out = {}
    for name, n in pairs(fd and fd.kills or {}) do out[#out + 1] = { name = name, n = n } end
    table.sort(out, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
    while max and #out > max do out[#out] = nil end
    return out
end

---------------------------------------------------------------------------
-- Megjelenites a quest panelen: a farm session "pszeudo-quest" (UI\Panel.lua hivja)
---------------------------------------------------------------------------
local S = NS.Style
local HEX = S and S.HEX or { LABEL = "aaaaaa", DIM = "999999", WARN = "ff9933", GOOD = "33ff99" }
F.ICON = "Interface\\Icons\\INV_Misc_PocketWatch_01"

-- a farm nezet latszik a panelen (fut, es nem lapoztal el rola a nyillal / quest kattintassal)
function F.Viewing()
    local fd = DB()
    return fd and fd.running and fd.view and true or false
end
NS.FarmViewing = F.Viewing

local function PanelUpdate() if NS.Panel_Update then NS.Panel_Update() end end

-- on: a farm nezetre valt; off: vissza a questekhez (a "vissza" nyil a farmra hoz)
function F.SetView(on)
    local fd = DB()
    if not (fd and fd.running) then return end
    on = on and true or nil
    if fd.view == on then return end
    fd.view = on
    if not on and NS.QuestNavPushFarm then NS.QuestNavPushFarm() end
    if on and QuestFocusDB then QuestFocusDB.hidePanel = false end
    PanelUpdate()
end
-- Core\Selection.lua: kattintassal valasztott quest (quest log, route sor, kovetes) elviszi a farm nezetrol
function F.OnUserSelect()
    if F.Viewing() then F.SetView(false) end
end

-- statisztika dobozba roviden, ermeikonokkal: "12[g] 34[s]" / "34[s] 56[c]" / "7[c]"
local function Short(c) return NS.FormatMoney(c, nil, true) end
F.Short = Short

-- A panel sorai (objective stilusban): { text }, a sorrend fix, hogy a sorok ne ugraljanak
function F.PanelLines(t, fd)
    local function lab(s) return "|cff" .. HEX.LABEL .. s .. ":|r " end
    local function dim(s) return "  |cff" .. HEX.DIM .. s .. "|r" end
    local ico = function(path) return "|T" .. path .. ":12:12|t " end
    local out = {}
    out[#out + 1] = ico("Interface\\COMMON\\Indicator-Yellow") .. lab(L["XP gained"]) .. Num(t.xp)
        .. ((t.rested or 0) > 0 and dim((L["rested %s"]):format(Num(t.rested))) or "")
        .. (t.xpH and dim(Num(t.xpH) .. L["/h"]) or "")
    if t.need then
        out[#out + 1] = ico("Interface\\COMMON\\Indicator-Yellow") .. lab(L["To level"]) .. Num(t.need)
            .. (t.eta and dim("ETA " .. FormatETA(t.eta)) or "")
            .. ((t.restedLeft or 0) > 0 and dim((L["rested left %s"]):format(Num(t.restedLeft))) or "")
    else
        out[#out + 1] = ico("Interface\\COMMON\\Indicator-Gray") .. lab(L["To level"]) .. L["max level"]
    end
    local ps = F.PullStats(fd)
    out[#out + 1] = ico("Interface\\TargetingFrame\\UI-RaidTargetingIcon_8") .. lab(L["Mobs killed"]) .. Num(fd.killCount or 0)
        .. (ps.count > 0 and dim((L["%d pulls, avg %.1f, biggest %d"]):format(ps.count, ps.avgMobs, ps.biggest.n)) or "")
    out[#out + 1] = ico("Interface\\Icons\\INV_Misc_Coin_01") .. lab(L["Looted gold"]) .. F.FormatMoney(t.money)
    out[#out + 1] = ico("Interface\\Icons\\INV_Misc_Bag_10") .. lab(L["Items (vendor)"]) .. F.FormatMoney(t.vendor)
        .. (t.pending > 0 and dim("+" .. t.pending .. "?") or "")
    local src = F.AHSource()
    if src then
        out[#out + 1] = ico("Interface\\Icons\\INV_Misc_Coin_02") .. lab(L["Items (AH)"]) .. F.FormatMoney(t.best)
            .. dim(src .. (t.fallback > 0 and (", " .. (L["%d at vendor price"]):format(t.fallback)) or ""))
    else
        out[#out + 1] = ico("Interface\\Icons\\INV_Misc_Coin_02") .. "|cff777777" .. L["Items (AH): needs Auctionator, TSM or Auctioneer"] .. "|r"
    end
    -- consumables beallitva: 1) mennyit hasznaltal es mennyibe kerult (piros, ha > 0), 2) tiszta haszon:
    -- osszeg, utana az ora rata (mint az XP sor). AH addonnal az AH-s netto, hoverre mindketto.
    if F.ConsList and #F.ConsList() > 0 then
        local used = 0
        for _, c in ipairs(t.cons.list or {}) do used = used + (c.used or 0) end
        local cost = t.consCost or 0
        out[#out + 1] = ico("Interface\\Icons\\INV_Potion_93") .. lab(L["Consumables"])
            .. (L["%d used"]):format(used) .. "  "
            .. (cost > 0 and ("|cffff4444-" .. Short(cost) .. "|r") or ("|cff" .. HEX.DIM .. Short(0) .. "|r"))
        local ah = t.profitAH ~= nil
        local v, vh = ah and t.profitAH or t.profitV, ah and t.profitAHH or t.profitVH
        local val = Short(v)
        if v < 0 then val = "|cffff4444" .. val .. "|r" end
        out[#out + 1] = ico("Interface\\Icons\\INV_Misc_Coin_17") .. lab(ah and L["Net (AH)"] or L["Net (vendor all)"])
            .. val .. (vh and dim(Short(vh) .. L["/h"]) or "")
    end
    return out
end

-- Szunet / folytatas gomb a farm nezet cimsoraban, a nyilak utan: a szokasos ikon (|| szunet, > lejatszas),
-- akkora, mint a nyilak (18px, NS.Style lapos gomb). A "⏸" jel nincs a jatek betukeszleteben, ezert
-- texturabol: a szunet ket arany csik (SetColorTexture), a lejatszas a chat kinyito haromszoge (zold).
-- Ugyanaz, mint /ak farm pause | resume.
local pauseBtn
function F.UpdatePauseButton(panel, fd)
    if not (panel and S) then return end
    if not pauseBtn then
        pauseBtn = S.FlatButton(panel, "", 18, 18)
        local g = { 1, 0.82, 0 }
        pauseBtn.bar1 = pauseBtn:CreateTexture(nil, "ARTWORK")
        pauseBtn.bar1:SetColorTexture(g[1], g[2], g[3], 1)
        pauseBtn.bar1:SetSize(3, 10)
        pauseBtn.bar1:SetPoint("CENTER", -2.5, 0)
        pauseBtn.bar2 = pauseBtn:CreateTexture(nil, "ARTWORK")
        pauseBtn.bar2:SetColorTexture(g[1], g[2], g[3], 1)
        pauseBtn.bar2:SetSize(3, 10)
        pauseBtn.bar2:SetPoint("CENTER", 2.5, 0)
        pauseBtn.play = pauseBtn:CreateTexture(nil, "ARTWORK")
        pauseBtn.play:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
        pauseBtn.play:SetSize(12, 12)
        pauseBtn.play:SetPoint("CENTER", 1, 0)
        pauseBtn.play:SetVertexColor(0.3, 1, 0.5)
        pauseBtn:SetScript("OnClick", function() NS.Loud(F.TogglePause) end)
        pauseBtn:SetScript("OnEnter", function(self)
            if F.IsPaused() then
                NS.Style.Tip.Simple(self, "ANCHOR_BOTTOMLEFT", L["Resume"],
                    L["The farm session goes on: the timer runs again and XP, kills and loot count. Same as /ak farm resume."])
            else
                NS.Style.Tip.Simple(self, "ANCHOR_BOTTOMLEFT", L["Pause"],
                    L["Pauses the farm session: the timer stops and XP, kills and loot don't count until you resume. Same as /ak farm pause."])
            end
        end)
        pauseBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
        F.pauseBtn = pauseBtn
    end
    fd = fd or DB()
    local paused = fd and fd.paused
    pauseBtn.bar1:SetShown(not paused)
    pauseBtn.bar2:SetShown(not paused)
    pauseBtn.play:SetShown(paused and true or false)
    pauseBtn.state = paused and "resume" or "pause"
    pauseBtn:ClearAllPoints()
    if panel.nextBtn then
        pauseBtn:SetPoint("LEFT", panel.nextBtn, "RIGHT", 4, 0)
    else
        pauseBtn:SetPoint("LEFT", panel.title, "RIGHT", 6, 0)
    end
    pauseBtn:Show()
    F.UpdateStopButton(panel)
end

-- Stop gomb a szunet gomb utan: ugyanakkora lapos gomb, piros negyzet (a "■" sincs a betukeszletben).
-- Ugyanaz, mint az ora gomb / /ak farm stop (F.Stop: chat osszegzes + osszegzo ablak). Csak a farm
-- nezetben latszik, az pedig csak futo (vagy szunetelo) sessionnel van; quest modban rejtve.
local stopBtn
function F.UpdateStopButton(panel)
    if not (panel and S and pauseBtn) then return end
    if not stopBtn then
        stopBtn = S.FlatButton(panel, "", 18, 18)
        stopBtn.square = stopBtn:CreateTexture(nil, "ARTWORK")
        stopBtn.square:SetColorTexture(S.Tip.BAD[1], S.Tip.BAD[2], S.Tip.BAD[3], 1)
        stopBtn.square:SetSize(9, 9)
        stopBtn.square:SetPoint("CENTER", 0, 0)
        stopBtn:SetScript("OnClick", function() NS.Loud(F.Stop) end)
        stopBtn:SetScript("OnEnter", function(self)
            NS.Style.Tip.Simple(self, "ANCHOR_BOTTOMLEFT", L["Stop farm session"],
                L["Ends the farm session: the summary goes to the chat and the summary window opens. Same as the clock button or /ak farm stop."])
        end)
        stopBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
        F.stopBtn = stopBtn
    end
    stopBtn:ClearAllPoints()
    stopBtn:SetPoint("LEFT", pauseBtn, "RIGHT", 2, 0)
    stopBtn:SetShown(F.IsRunning() and true or false)
end

-- Statisztika dobozok: ido / XP per ora / arany + ertek per ora; csik: XP a szintig
function F.UpdatePanelStats(panel)
    local fd = DB()
    if not (fd and panel and panel.statBoxes) then return end
    local t = F.Totals(fd)
    local b = panel.statBoxes
    b[1].label:SetText(L["TIME"]); b[2].label:SetText(L["XP / HOUR"]); b[3].label:SetText(L["GOLD / HOUR"])
    b[1].value:SetText(fd.paused and ("|cff" .. HEX.WARN .. F.FormatTime(t.elapsed) .. "|r") or F.FormatTime(t.elapsed))
    -- szunet: az ido doboz cimkeje "PAUSED" (narancs), az ido all; a cim melletti gomb "Resume"
    if fd.paused then
        b[1].label:SetText(L["PAUSED"])
        b[1].label:SetTextColor(1, 0.6, 0.2)
    else
        b[1].label:SetTextColor(S.SECTION[1], S.SECTION[2], S.SECTION[3])
    end
    F.UpdatePauseButton(panel, fd)
    -- az elso percben meg nincs megbizhato ora rata: addig a szerzett osszeg latszik ("+250"),
    -- igy az elso killtol latod, hogy szamol (0.7.8-ban ilyenkor "-" volt: mintha nem szamolna)
    b[2].label:SetText(t.xpH and L["XP / HOUR"] or L["XP GAINED"])
    -- arany: AH aron, ha van aukcios addon (a cimke mutatja), kulonben vendor aron; hoverre bontas
    local gH, kind = F.GoldPerHour(t)
    local gained = t.money + (kind == "AH" and t.best or t.vendor)
    b[3].label:SetText(gH and (kind == "AH" and L["GOLD/H (AH)"] or L["GOLD/H VENDOR"])
        or (kind == "AH" and L["GOLD (AH)"] or L["GOLD VENDOR"]))
    b[2].value:SetText(t.xpH and Num(t.xpH) or ((t.xp > 0) and ("+" .. Num(t.xp)) or "-"))
    b[3].value:SetText(gH and Short(gH) or ((gained > 0) and ("+" .. Short(gained)) or "-"))
    if not b[3].qfFarmTip then
        b[3].qfFarmTip = true
        b[3]:SetScript("OnEnter", function(self) if F.Viewing() and F.RouteTooltip then F.RouteTooltip(self) end end)
        b[3]:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    b[3]:EnableMouse(true)
    if not b[2].qfFarmTip then
        b[2].qfFarmTip = true
        b[2]:SetScript("OnEnter", function(self) if F.Viewing() and F.XPTooltip then F.XPTooltip(self) end end)
        b[2]:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    b[2]:EnableMouse(true)
    local max = UnitXPMax("player") or 0
    panel.bar:SetValue(max > 0 and (UnitXP("player") or 0) / max or 0)
    panel.bar:SetStatusBarColor(0.58, 0.35, 0.85) -- XP lila (mint a jatek XP csikja)
    panel.sub:SetText(F.SubText(fd, t) .. "  |cff" .. HEX.DIM .. (L["%d kills"]):format(fd.killCount or 0) .. "|r")
    return t
end

-- Alcim: szunetben "Paused" (kilepes utan "Paused (logged out)"), WARN szinnel; futas kozben az
-- aktiv (szamolt) ido es a kezdes ora:perce: "Active 1:12 · started 15:45".
function F.SubText(fd, t)
    if fd.paused then
        return "|cff" .. HEX.WARN .. (fd.autoPaused and L["Paused (logged out)"] or L["Paused"]) .. "|r"
    end
    local active = (L["Active %s"]):format(F.FormatTime((t or F.Totals(fd)).elapsed))
    if fd.started and fd.started > 0 and date then
        return active .. " |cff" .. HEX.DIM .. "·|r " .. (L["started %s"]):format(date("%H:%M", fd.started))
    end
    return active
end

function F.FooterText()
    local fd = DB()
    if fd and fd.paused then return L["Paused: the timer stands. Click the play button (or /ak farm resume)."] end
    -- a kovetkezo pull ping makro allapota (Planner\FarmPull.lua)
    local pull = F.PullStatus and F.PullStatus()
    if pull then return pull end
    return L["Hover a row: top items. Stop: the stop button (or the clock button)."]
end

-- Arany per ora: aukcios addonnal AH aron (az item max(AH, vendor) aron), kulonben vendor aron.
-- Visszaadja: ertek (nil az elso percben), "AH" / "vendor"
function F.GoldPerHour(t)
    if F.AHSource() then return t.bestH, "AH" end
    return t.goldH, "vendor"
end

-- Tooltip tagolas (DESIGN.md "Tooltips", NS.Style.Tip): szekcio cim (feher), uresen elvalasztva; cimke
-- arany (al sor behuzva), ertek feher jobbra; az ora rata halvanyabb, igy az osszeg kiemelkedik;
-- a magyarazat a vegen.
local C_RATE = "888888"      -- per ora: halvany
local C_SRC = "888888"       -- ar forrasa (Auctionator): halvany
local C_HL = HEX.GOLD or "ffd100" -- kiemelt ertek (ETA)
local Tip = NS.Style.Tip
local function Section(tt, text, first) Tip.Section(tt, text, first) end
local function Row(tt, label, value, sub) Tip.Row(tt, (sub and "   " or "") .. label, value) end
local function Note(tt, text) Tip.Text(tt, text, Tip.DIM) end
local function Col(hex, s) return "|cff" .. hex .. s .. "|r" end

-- Arany bontas a tooltipbe: Coins / Items / Totals / hogyan szamolja; osszeg es ora rata (1 perc utan)
-- extra(tt): tovabbi szekciok a megjegyzesek ele (elo nezet: top itemek, legtobbet olt mobok);
-- visszaadhat egy tovabbi megjegyzest
-- Tooltipben ket igazitott oszlop (osszeg | ora rata) a jobb oldalon: a GameTooltip csak ket oszlopos,
-- ezert a jobb szoveg "osszeg + szokozok + rata"; a szokozok szamat a rata merheto szelessegebol
-- szamoljuk, igy az osszeg oszlop jobb szele mindenhol ugyanott van (szokoznyi pontossaggal).
local measure
local function TextW(s)
    if not measure then
        measure = UIParent:CreateFontString(nil, "OVERLAY")
        local fo = rawget(_G, "GameTooltipText")
        if fo then measure:SetFontObject(fo) else measure:SetFontObject("GameFontHighlight") end
        measure:Hide()
    end
    measure:SetText(s)
    return measure:GetStringWidth() or 0
end
local function SpaceW()
    local w = (TextW("x          x") - TextW("xx")) / 10
    return w > 0 and w or 3
end
-- rows: { total, rate } (szoveg); visszaadja a jobb oldali szovegeket ugyanabban a sorrendben
function F.TwoCols(rows, gap)
    local colW = 0
    for _, r in ipairs(rows) do colW = math.max(colW, TextW(r[2] or "-")) end
    local sw = SpaceW()
    local out = {}
    for i, r in ipairs(rows) do
        local rate = r[2] or "-"
        local pad = math.max(1, math.floor((colW - TextW(rate)) / sw + 0.5) + (gap or 4))
        out[i] = r[1] .. string.rep(" ", pad) .. rate
    end
    return out
end

function F.GoldBreakdown(tt, t, extra)
    local src = F.AHSource()
    local h = t.elapsed >= 60 and (t.elapsed / 3600) or nil
    -- tabla: fejlec (Total | /h), aztan a sorok (osszegzo "TOTAL AND PER HOUR" sorai)
    local tbl = F.RateTable(t, DB())
    local pairs_ = { { L["Total"], L["/h"] } }
    for _, r in ipairs(tbl) do
        pairs_[#pairs_ + 1] = { r.total, r.rate and Col(C_RATE, r.rate) or Col(C_RATE, "-") }
    end
    local right = F.TwoCols(pairs_)
    Section(tt, L["Total and per hour"], true)
    tt:AddDoubleLine(" ", right[1], 1, 1, 1, Tip.DIM[1], Tip.DIM[2], Tip.DIM[3])
    for i, r in ipairs(tbl) do
        Tip.Row(tt, r.label, right[i + 1], r.color == "good" and Tip.GOOD or (r.color == "bad" and Tip.BAD or nil))
    end
    local extraNote = extra and extra(tt)
    Tip.Gap(tt)
    if extraNote then Note(tt, extraNote) end
    if src then
        Note(tt, (L["AH prices: %s."]):format(src))
        if t.fallback > 0 then
            Note(tt, (L["%d items count at vendor price (no AH price, soulbound, or the AH pays less)."]):format(t.fallback))
        end
    else
        Note(tt, L["Items (AH): needs Auctionator, TSM or Auctioneer"])
    end
    Note(tt, L["Net = looted gold + items - consumables. Net (vendor all) is the safe number: what you get if you vendor every item."])
    if not h then Note(tt, L["Per hour values come after the first minute."]) end
end

-- XP bontas a tooltipbe (elo nezet: XP doboz, XP / szint / kill sorok; osszegzo: TIME AND XP sorok)
function F.XPBreakdown(tt, t, fd)
    local s = F.XPStats(t, fd)
    local h = t.elapsed >= 60 and (t.elapsed / 3600) or nil
    local function rate(v) return h and ("  " .. Col(C_RATE, Num(v / h) .. L["/h"])) or "" end
    Section(tt, L["XP gained"], true)
    Row(tt, L["Total"], Num(t.xp) .. rate(t.xp))
    Row(tt, L["from kills"], Num(s.killXP) .. rate(s.killXP), true)
    Row(tt, L["base"], Num(s.baseKill), true)
    if s.rested > 0 then Row(tt, L["rested bonus"], Num(s.rested), true) end
    Row(tt, L["quests and other"], Num(s.other) .. rate(s.other), true)

    Section(tt, L["Pace"])
    Row(tt, L["XP per hour"], t.xpH and Num(t.xpH) or Col(C_RATE, L["after the first minute"]))
    Row(tt, L["last 5 minutes"], s.recentH and Num(s.recentH) or Col(C_RATE, L["after 2 minutes"]), true)
    Row(tt, L["Kills"], Num(s.kills) .. (h and ("  " .. Col(C_RATE, Num(s.kills / h) .. L["/h"])) or ""))
    if s.perKill then
        Row(tt, L["XP per kill"], Num(s.perKill)
            .. (s.rested > 0 and ("  " .. Col(C_RATE, (L["base %s"]):format(Num(s.basePerKill)))) or ""), true)
    end

    Section(tt, (L["Level %d"]):format(UnitLevel("player") or 0))
    Row(tt, L["Progress"], ("%s / %s"):format(Num(s.cur), Num(s.max)) .. (s.pct and ("  " .. Col(C_RATE, ("%.1f%%"):format(s.pct))) or ""))
    if s.sessionPct then Row(tt, L["this session"], ("%.1f%%"):format(s.sessionPct) .. "  " .. Col(C_RATE, L["of a level"]), true) end
    if t.need then
        Row(tt, L["XP to level"], Num(t.need))
        Row(tt, L["Kills to level"], s.killsToLevel and Num(s.killsToLevel) or "?")
        Row(tt, L["Time to level"], s.etaRested and Col(C_HL, FormatETA(s.etaRested)) or "?")
        if s.pool > 0 and s.etaNoRested then Row(tt, L["without the rested XP"], FormatETA(s.etaNoRested), true) end
    else
        Row(tt, L["XP to level"], L["max level"])
    end
    Row(tt, L["Rested XP left"], Num(s.pool)
        .. (s.poolKills and ("  " .. Col(C_RATE, (L["~%d kills"]):format(s.poolKills))) or ""))
    Tip.Gap(tt)
    Note(tt, L["Kill XP comes from the kill lines in chat; quests and other = the rest. The time to level uses your "]
        .. L["pace without rested XP, plus the rested XP you have left (it doubles kill XP until it runs out)."])
end
local function XPTooltip(owner, t, anchor)
    t = t or F.Totals()
    if not t then return end
    local tt = NS.TT.Begin(owner, anchor or "ANCHOR_LEFT", L["Farm session"], F.FormatTime(t.elapsed))
    F.XPBreakdown(tt, t, DB())
    NS.TT.Finish(tt)
end
F.XPTooltip = XPTooltip

-- A Net sor hovere: mindket tiszta haszon (osszeg | ora rata) es az elhasznalt consumables
function F.NetTooltip(owner, t, anchor)
    t = t or F.Totals()
    if not t then return end
    local tt = NS.TT.Begin(owner, anchor or "ANCHOR_LEFT", L["Net profit"], F.FormatTime(t.elapsed))
    local h = t.elapsed >= 60 and (t.elapsed / 3600) or nil
    local function rate(v) return Col(C_RATE, (h and F.FormatMoney(v / h) or "-")) end
    local rows = { { L["Total"], L["/h"] } }
    local labels, colors = {}, {}
    local function add(label, v, color)
        rows[#rows + 1] = { F.FormatMoney(v), rate(v) }
        labels[#labels + 1], colors[#colors + 1] = label, color
    end
    add(L["Looted gold"], t.money)
    if t.profitAH then add(L["Items (AH)"], t.best) end
    add(L["Items (vendor)"], t.vendor)
    add(L["Consumables"], -(t.consCost or 0), (t.consCost or 0) > 0 and Tip.BAD or nil)
    if t.profitAH then add(L["Net (sell on AH)"], t.profitAH, t.profitAH >= 0 and Tip.GOOD or Tip.BAD) end
    add(L["Net (vendor all)"], t.profitV, t.profitV >= 0 and Tip.GOOD or Tip.BAD)
    local right = F.TwoCols(rows)
    Section(tt, L["Total and per hour"], true)
    tt:AddDoubleLine(" ", right[1], 1, 1, 1, Tip.DIM[1], Tip.DIM[2], Tip.DIM[3])
    for i, label in ipairs(labels) do Tip.Row(tt, label, right[i + 1], colors[i]) end
    local list = t.cons and t.cons.list or {}
    if #list > 0 then
        Section(tt, L["Consumables used"])
        for _, c in ipairs(list) do
            Row(tt, c.link .. " x" .. c.used, c.used > 0 and F.FormatMoney(c.cost) or Col(C_RATE, "-"))
        end
    end
    Tip.Gap(tt)
    Note(tt, L["Net = looted gold + items - consumables. Net (vendor all) is the safe number: what you get if you vendor every item."])
    if not h then Note(tt, L["Per hour values come after the first minute."]) end
    NS.TT.Finish(tt)
end

-- Sorok (sajat keszlet a panelen)
local rows = {}
local function TopItemsTooltip(owner)
    local t = F.Totals()
    if not t then return end
    local fd = DB()
    local tt = NS.TT.Begin(owner, "ANCHOR_LEFT", L["Farm session"], F.FormatTime(t.elapsed))
    F.GoldBreakdown(tt, t, function()
        Section(tt, L["Top looted items"])
        if #t.items == 0 then Tip.Text(tt, L["Nothing looted yet."], Tip.DIM) end
        local src = F.AHSource()
        for i = 1, math.min(5, #t.items) do
            local it = t.items[i]
            tt:AddDoubleLine(("%s x%d"):format(it.link, it.n or 1), F.FormatMoney(src and it.best or it.vendor)
                .. ((src and it.best > 0) and ("  " .. Col(C_SRC, NS.PriceSourceText(it.src, it.age))) or ""), Tip.LABEL[1], Tip.LABEL[2], Tip.LABEL[3], 1, 1, 1)
        end
        local mobs = F.MobStats(fd)
        if mobs[1] then
            Section(tt, L["Most killed"])
            for i = 1, math.min(5, #mobs) do
                local m = mobs[i]
                Row(tt, F.MobLabel(m), (L["avg %s XP"]):format(m.avgXP and Num(m.avgXP) or "0")
                    .. "  " .. Col(C_RATE, F.FormatMoney(m.money + m.value)))
            end
        end
        local ps = F.PullStats(fd)
        if ps.count > 0 then
            Section(tt, L["Pulls"])
            Row(tt, L["Pulls"], Num(ps.count) .. "  " .. Col(C_RATE, (L["avg %.1f mobs"]):format(ps.avgMobs)))
            Row(tt, L["Biggest pull"], (L["%d mobs"]):format(ps.biggest.n))
            if ps.xpMin then Row(tt, L["XP per minute in combat"], Num(ps.xpMin)) end
        end
        return t.net and (L["Net gold change (vendor, quests, repairs too): %s"]):format(F.FormatMoney(t.net)) or nil
    end)
    Note(tt, L["Looted gold is only money you loot, not vendor sales or quest rewards."])
    tt:Show()
end
local function GetRow(panel, i)
    local r = rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, panel)
    r.text = r:CreateFontString(nil, "OVERLAY", "QuestFocusFontSmall")
    r.text:SetAllPoints()
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(false)
    if S then S.RowHighlight(r) end
    -- az elso harom sor (XP, szint, kill) az XP bontast mutatja, a tobbi (arany, itemek) az aranyat
    -- 1-3: XP bontas; 4-6: arany / top itemek; 7-8 (consumables, Net): tiszta haszon
    r:SetScript("OnEnter", function(self)
        if i <= 3 then XPTooltip(self) elseif i >= 7 then F.NetTooltip(self) else TopItemsTooltip(self) end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[i] = r
    return r
end

-- y-tol rajzolja a sorokat (w szeles, rh magas), visszaadja az uj y-t
function F.DrawPanel(panel, y, w, rh)
    local fd = DB()
    if not fd then return y end
    local lines = F.PanelLines(F.Totals(fd), fd)
    local step = rh + 1
    for i, text in ipairs(lines) do
        local r = GetRow(panel, i)
        r:SetSize(w, rh)
        r.text:SetText(text)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y)
        r:Show()
        y = y - step
    end
    for i = #lines + 1, #rows do rows[i]:Hide() end
    -- consumables ikonsor (Planner\FarmConsumables.lua)
    if F.DrawCons then y = F.DrawCons(panel, y, w) end
    return y
end
function F.HidePanelRows()
    for _, r in ipairs(rows) do r:Hide() end
    if F.HideCons then F.HideCons() end
    -- quest modban a 3. stat doboz nem a farm tooltipje
    local b3 = NS.panel and NS.panel.statBoxes and NS.panel.statBoxes[3]
    if b3 and b3.qfFarmTip then b3:EnableMouse(false) end
    local b2 = NS.panel and NS.panel.statBoxes and NS.panel.statBoxes[2]
    if b2 and b2.qfFarmTip then b2:EnableMouse(false) end
    -- quest modban: nincs szunet gomb, az ido doboz cimkeje a szokasos szinu
    if pauseBtn then pauseBtn:Hide() end
    if stopBtn then stopBtn:Hide() end
    local b1 = NS.panel and NS.panel.statBoxes and NS.panel.statBoxes[1]
    if b1 and S then b1.label:SetTextColor(S.SECTION[1], S.SECTION[2], S.SECTION[3]) end
end

-- masodpercenkent: csak a szovegek (a sorok helye nem valtozik)
local function RefreshPanel()
    local panel = NS.panel
    if not (panel and F.Viewing() and panel:IsShown() and rows[1] and rows[1]:IsShown()) then return end
    local fd = DB()
    local t = F.UpdatePanelStats(panel)
    for i, text in ipairs(F.PanelLines(t, fd)) do
        if rows[i] then rows[i].text:SetText(text) end
    end
    if F.RefreshCons then F.RefreshCons() end
    panel.footer:SetText(F.FooterText())
end

-- Az utvonal elso sora (Planner\Suggestions.lua): a futo session, ha nem az latszik
function F.RouteEntry()
    local fd = DB()
    if not (fd and fd.running) or fd.view then return nil end
    return { farm = true, title = L["Farm session"] }
end
function F.RouteText(i)
    local t = F.Totals()
    local fd = DB()
    local extra = t and (F.FormatTime(t.elapsed) .. (t.goldH and ("  " .. F.FormatMoney(t.goldH) .. L["/h"]) or "")) or ""
    return ("%d. |T%s:12:12|t |cff33ff99%s|r  |cff999999%s%s|r"):format(i, F.ICON, L["Farm session"], extra,
        fd and fd.paused and ("  " .. L["paused"]) or "")
end
F.RouteTooltip = TopItemsTooltip

---------------------------------------------------------------------------
-- A panel ora gombja: allo: szurke ora; fut: zold fenyes + piros X (stop) ugyanott
---------------------------------------------------------------------------
local function UpdateButton()
    local btn = NS.panel and NS.panel.farmBtn
    if not (btn and btn.tex) then return end
    local on = F.IsRunning()
    if not btn.glow then
        btn.glow = btn:CreateTexture(nil, "BACKGROUND")
        btn.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
        btn.glow:SetBlendMode("ADD")
        btn.glow:SetVertexColor(0.2, 1, 0.3, 0.9)
        btn.glow:SetPoint("CENTER")
        btn.glow:SetSize(30, 30)
        btn.stop = btn:CreateTexture(nil, "OVERLAY")
        btn.stop:SetTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")
        btn.stop:SetSize(11, 11)
        btn.stop:SetPoint("BOTTOMRIGHT", 4, -4)
    end
    if btn.tex.SetDesaturated then btn.tex:SetDesaturated(not on) end
    btn.tex:SetAlpha(on and 1 or 0.8)
    btn.glow:SetShown(on)
    btn.stop:SetShown(on)
end
F.UpdateButton = UpdateButton

---------------------------------------------------------------------------
-- Osszegzo ablak leallitaskor (DESIGN.md: kis "box" dialog, mint a panel: szekcio fejlecek,
-- elvalasztok a csoportok kozott, cimke balra / ertek jobbra, lapos NS.Style gombok kozepen)
---------------------------------------------------------------------------
-- Ora rata (egy perc alatt nincs): ertek / ora, vagy nil
local function PerHour(t, v)
    if not (t and v) or (t.elapsed or 0) < 60 then return nil end
    return v / (t.elapsed / 3600)
end
F.PerHour = PerHour

-- Az osszegzes adatai csoportokban: { sec = "FEJLEC" } / { label, value, sub = true } / { div = true }
function F.SummaryData(fd)
    fd = fd or DB()
    local t = fd and F.Totals(fd)
    if not t then return {} end
    local out = {}
    local function sec(s) out[#out + 1] = { sec = s } end
    local function row(label, value, sub) out[#out + 1] = { label = label, value = value, sub = sub } end
    local function div() out[#out + 1] = { div = true } end
    local function dim(s) return "|cff" .. HEX.DIM .. s .. "|r" end
    local short = t.elapsed < 60 -- egy perc alatt nincs ora rata
    -- TIME AND XP es a kill sor: hoverre XP bontas (tip = "xp"); a LOOT sorok: arany (tip = "gold")
    local function xrow(label, value, sub) row(label, value, sub); out[#out].tip = "xp" end

    sec(L["TIME AND XP"])
    xrow(L["Duration"], F.FormatTime(t.elapsed))
    xrow(L["XP gained"], Num(t.xp))
    if (t.rested or 0) > 0 then xrow(L["of it rested bonus"], Num(t.rested), true) end
    local lv = (UnitLevel("player") or 0) - (fd.startLevel or UnitLevel("player") or 0)
    if lv > 0 then xrow(L["Levels gained"], ("|cff%s+%d|r  (%d)"):format(HEX.GOOD, lv, UnitLevel("player") or 0)) end
    if t.need then xrow(L["To level"], Num(t.need) .. (t.eta and ("  " .. dim("ETA " .. FormatETA(t.eta))) or "")) end
    if (t.restedLeft or 0) > 0 then xrow(L["Rested XP left"], Num(t.restedLeft)) end
    div()

    sec(L["KILLS"])
    xrow(L["Mobs killed"], Num(fd.killCount or 0))
    -- mobonkent: "Scarlet Defender x30 (51-53)  avg 1,250 XP", alatta a loot (penz, itemek, ertek)
    for _, m in ipairs(F.MobStats(fd)) do
        row(F.MobLabel(m), (L["avg %s XP"]):format(m.avgXP and Num(m.avgXP) or "0"), true)
        out[#out].tip, out[#out].mob = "mob", m.name
        row("   " .. dim(F.FormatMoney(m.money) .. " + " .. (L["%d items"]):format(m.itemN)),
            m.value > 0 and dim(F.FormatMoney(m.value)) or "", true)
        out[#out].tip, out[#out].mob, out[#out].minor = "mob", m.name, true
    end
    div()

    local ps = F.PullStats(fd)
    if ps.count > 0 then
        sec(L["PULLS"])
        row(L["Pulls"], Num(ps.count))
        row(L["Mobs per pull"], ("%.1f"):format(ps.avgMobs), true)
        local b = ps.biggest
        row(L["Biggest pull"], (L["%d mobs"]):format(b.n) .. "  " .. dim(F.FormatTime(b.d or 0) .. ", " .. Num(b.xp or 0) .. " XP"), true)
        row(L["XP per pull"], Num(ps.avgXP), true)
        if ps.money > 0 or ps.items > 0 then
            row(L["Loot per pull"], F.FormatMoney(ps.money / ps.count) .. "  " .. dim((L["%.1f items"]):format(ps.items / ps.count)), true)
        end
        row(L["Time in combat"], F.FormatTime(ps.time))
        row(L["XP per minute in combat"], ps.xpMin and Num(ps.xpMin) or dim("-"), true)
        div()
    end

    sec(L["LOOT"])
    local function trow(label, value, sub) row(label, value, sub); out[#out].tip = "gold" end
    trow(L["Raw gold looted"], F.FormatMoney(t.money))
    local nItems = 0
    for _, it in pairs(fd.items or {}) do nItems = nItems + (it.n or 0) end
    trow(L["Items looted"], Num(nItems))
    trow(L["Items at vendor price"], F.FormatMoney(t.vendor))
    local src = F.AHSource()
    if src then
        trow(L["Items at AH price"], F.FormatMoney(t.best) .. "  " .. dim(src))
        if t.fallback > 0 then trow((L["%d at vendor price (no AH price)"]):format(t.fallback), "", true) end
    end
    for i = 1, math.min(3, #t.items) do
        local it = t.items[i]
        trow(it.link .. " x" .. (it.n or 1), F.FormatMoney(src and it.best or it.vendor)
            .. (src and it.src == "vendor" and it.vendor > 0 and ("  " .. dim(L["vendor"])) or ""), true)
        -- item sor: hoverre az item tooltipje, shift-klikk: link a chatbe, ctrl-klikk: probababu
        out[#out].tip, out[#out].link = "item", it.link
    end
    div()

    -- CONSUMABLES: amit a session alatt elhasznaltal (darab x egysegar), es a tiszta haszon
    local cons = t.cons or { list = {} }
    if #cons.list > 0 then
        sec(L["CONSUMABLES"])
        for _, c in ipairs(cons.list) do
            row(c.link .. " x" .. c.used, c.used > 0 and (F.FormatMoney(c.cost) .. (c.src == "vendor" and ("  " .. dim(L["vendor"])) or "")) or dim("-"), true)
            out[#out].tip, out[#out].link = "item", c.link
        end
        trow(L["Consumables spent"], F.FormatMoney(t.consCost))
        div()
    end
    -- NET: ket tiszta haszon egymas alatt: ha az AH-n adod el (csak aukcios addonnal), es ha mindent
    -- vendorolsz (biztos szam: sok item 1 ezustert all az AH-n es nem kel el)
    local function net(v) return ("|cff%s%s|r"):format(v >= 0 and HEX.GOOD or "ff4444", F.FormatMoney(v)) end
    sec(L["NET"])
    if src then trow(L["Loot value (AH)"], F.FormatMoney(t.money + t.best)) end
    trow(L["Loot value (vendor)"], F.FormatMoney(t.money + t.vendor))
    trow(L["Consumables spent"], F.FormatMoney(-t.consCost))
    if src then trow(L["Net (sell on AH)"], net(t.profitAH)) end
    trow(L["Net (vendor all)"], net(t.profitV))
    div()

    -- TOTAL AND PER HOUR: tabla (fejlec + osszeg | ora rata oszlop); mindig ugyanazok a sorok, hogy
    -- a sessionok osszevethetok
    sec(L["TOTAL AND PER HOUR"])
    out[#out + 1] = { label = "", value = dim(L["Total"]), rate = dim(L["Per hour"]), head = true }
    local none = dim(short and L["after 1 min"] or "-")
    for _, r in ipairs(F.RateTable(t, fd)) do
        local total = r.total
        if r.color then total = ("|cff%s%s|r"):format(r.color == "good" and HEX.GOOD or "ff4444", total) end
        out[#out + 1] = { label = r.label, value = total, rate = r.rate or none, tip = r.tip }
    end
    out.totals = t
    return out
end

-- Sima szoveg sorok (teszt, regi hivok): "FEJLEC" / "cimke: ertek"
function F.SummaryLines(fd)
    local out = {}
    for _, e in ipairs(F.SummaryData(fd)) do
        if e.sec then out[#out + 1] = e.sec
        elseif e.label then
            out[#out + 1] = e.label .. ": " .. e.value .. (e.rate and (" | " .. e.rate) or "")
        end
    end
    return out
end

-- Chat osszegzo, ket sor: 1) a session tenyleges osszegei, 2) ora rata. A masodik sor formaja mindig
-- ugyanaz (nincs AH ar / egy perc alatt: "-"), hogy a sessionok egymassal osszevethetok legyenek.
function F.ChatLines(fd)
    fd = fd or DB()
    local t = fd and F.Totals(fd)
    if not t then return "", "" end
    local src = F.AHSource()
    local function money(v) return v and F.FormatMoney(v) or "-" end
    local function num(v) return v and Num(math.floor(v + 0.5)) or "-" end
    local total = (L["Farm session: %s, %d kills, %s XP, looted gold %s, items %s (vendor) / %s (AH)"]):format(
        F.FormatTime(t.elapsed), fd.killCount or 0, Num(t.xp), F.FormatMoney(t.money),
        F.FormatMoney(t.vendor), src and F.FormatMoney(t.best) or "-")
    local rate = (L["Per hour: %s XP, %s kills, looted gold %s, items %s (vendor) / %s (AH)"]):format(
        num(PerHour(t, t.xp)), num(PerHour(t, fd.killCount or 0)), money(PerHour(t, t.money)),
        money(PerHour(t, t.vendor)), src and money(PerHour(t, t.best)) or "-")
    return total, rate
end

-- egy sor (debug log, regi hivok): a ket sor egyben
function F.ChatLine(fd)
    local a, b = F.ChatLines(fd)
    return a .. (b ~= "" and (" | " .. b) or "")
end

-- Tovabbi chat sorok (rovid): pullok, consumables + tiszta haszon, a 3 legtobbet olt mob
function F.ChatExtraLines(fd)
    fd = fd or DB()
    local t = fd and F.Totals(fd)
    if not t then return {} end
    local out = {}
    local ps = F.PullStats(fd)
    if ps.count > 0 then
        out[#out + 1] = (L["Pulls: %d, avg %.1f mobs, biggest %d, %s XP per pull, %s XP/min in combat"]):format(
            ps.count, ps.avgMobs, ps.biggest.n, Num(ps.avgXP), ps.xpMin and Num(ps.xpMin) or "-")
    end
    local parts = {}
    for _, c in ipairs(t.cons.list) do
        if c.used > 0 then parts[#parts + 1] = c.used .. "x " .. c.link end
    end
    -- tiszta haszon: AH-n eladva es mindent vendorolva (osszeg, ora rata), utana a consumables
    local function m(v) return v and F.FormatMoney(v) or "-" end
    local netLine
    if t.profitAH then
        netLine = (L["Net (sell on AH): %s, %s/h | Net (vendor all): %s, %s/h"]):format(
            m(t.profitAH), m(t.profitAHH), m(t.profitV), m(t.profitVH))
    else
        netLine = (L["Net (vendor all): %s, %s/h"]):format(m(t.profitV), m(t.profitVH))
    end
    if #t.cons.list > 0 or t.consCost > 0 then
        netLine = netLine .. (L[" (consumables -%s%s)"]):format(F.FormatMoney(t.consCost),
            #parts > 0 and (": " .. table.concat(parts, ", ")) or "")
    end
    out[#out + 1] = netLine
    for i, m in ipairs(F.MobStats(fd)) do
        if i > 3 then break end
        out[#out + 1] = "  " .. F.MobLabel(m) .. ": " .. F.MobLine(m)
    end
    return out
end

local function PrintSummary(fd)
    local a, b = F.ChatLines(fd)
    NS.Print(a)
    NS.Print(b)
    for _, l in ipairs(F.ChatExtraLines(fd)) do NS.Print(l) end
end

local SUM_W, ROW_H = 400, 15
local SUM_VIEW = 430 -- ennel hosszabb tartalom gorgetheto (fix magassagu ablak)
-- atmeretezes (jobb also fogantyu): mentve QuestFocusDB.farmSumSize = { w, h }
local SUM_MIN_W, SUM_MAX_W, SUM_MIN_H, SUM_MAX_H = 320, 760, 200, 900
local SUM_CHROME = 26 + 52 -- cim + lablec (gombok)
local function SumSize()
    local s = QuestFocusDB and QuestFocusDB.farmSumSize
    local w = s and tonumber(s.w) or SUM_W
    local h = s and tonumber(s.h)
    w = math.max(SUM_MIN_W, math.min(SUM_MAX_W, w))
    if h then h = math.max(SUM_MIN_H, math.min(SUM_MAX_H, h)) end
    return w, h
end
F.SumSize = SumSize
local sum
local function SummaryFrame()
    if sum then return sum end
    sum = S.Box("AdventurersKitFarmSummary", SUM_W, 200, L["FARM SESSION SUMMARY"], "DIALOG")
    sum:SetPoint("TOP", UIParent, "TOP", 0, -160)
    S.Draggable(sum, "farmSumPos")
    sum.items = {} -- ujrahasznalt elemek: { kind, a, b }
    -- tartalom: gorgetheto terulet (sok mob / consumable eseten)
    sum.scroll = CreateFrame("ScrollFrame", nil, sum)
    sum.scroll:SetPoint("TOPLEFT", sum, "TOPLEFT", 0, -26)
    sum.scroll:SetPoint("BOTTOMRIGHT", sum, "BOTTOMRIGHT", -8, 52)
    sum.child = CreateFrame("Frame", nil, sum.scroll)
    sum.child:SetSize(SUM_W - 8, 10)
    sum.scroll:SetScrollChild(sum.child)
    sum.scroll:EnableMouseWheel(true)
    sum.bar = NS.AttachScrollBar and NS.AttachScrollBar(sum.scroll)
    sum.scroll:SetScript("OnMouseWheel", function(self, d)
        local maxS = math.max(0, sum.child:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(math.max(0, math.min(maxS, self:GetVerticalScroll() - d * ROW_H * 3)))
        if sum.bar then sum.bar.Update() end
    end)
    sum.footLine = S.Divider(sum)
    sum.footLine:SetPoint("BOTTOMLEFT", 12, 44)
    sum.footLine:SetPoint("BOTTOMRIGHT", -12, 44)
    local function Btn(text, tip, onClick)
        local b = S.Button(sum, text, 120)
        b:SetScript("OnClick", onClick)
        b:SetScript("OnEnter", function(self)
            NS.Style.Tip.Simple(self, "ANCHOR_TOP", text, tip)
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return b
    end
    sum.newBtn = Btn(L["Start new"], L["Starts a new farm session from zero. Same as /ak farm start."],
        function() sum:Hide(); NS.Loud(F.Start) end)
    sum.closeBtn = Btn(L["Close"], L["Closes this window (Esc works too)."], function() sum:Hide() end)
    sum.newBtn:SetPoint("BOTTOMRIGHT", sum, "BOTTOM", -4, 12)
    sum.closeBtn:SetPoint("BOTTOMLEFT", sum, "BOTTOM", 4, 12)
    -- atmeretezo fogantyu (DESIGN.md: S.ResizeGrip); huzas kozben a sorok elo ujrarendezese
    sum:SetResizable(true)
    if sum.SetResizeBounds then
        sum:SetResizeBounds(SUM_MIN_W, SUM_MIN_H, SUM_MAX_W, SUM_MAX_H)
    elseif sum.SetMinResize then
        sum:SetMinResize(SUM_MIN_W, SUM_MIN_H)
        sum:SetMaxResize(SUM_MAX_W, SUM_MAX_H)
    end
    local grip = S.ResizeGrip(sum)
    grip:SetFrameLevel(sum:GetFrameLevel() + 20) -- a gorgetett tartalom folott
    grip:RegisterForClicks("RightButtonUp")
    grip:SetScript("OnMouseDown", function(_, btn)
        if btn ~= "LeftButton" then return end
        sum.sizing = true
        sum:StartSizing("BOTTOMRIGHT")
    end)
    grip:SetScript("OnMouseUp", function()
        if not sum.sizing then return end
        sum:StopMovingOrSizing()
        sum.sizing = nil
        local w = math.floor(math.max(SUM_MIN_W, math.min(SUM_MAX_W, sum:GetWidth() or SUM_W)) + 0.5)
        local h = math.floor(math.max(SUM_MIN_H, math.min(SUM_MAX_H, sum:GetHeight() or SUM_MIN_H)) + 0.5)
        QuestFocusDB.farmSumSize = { w = w, h = h }
        -- a bal felso sarok is mentve (a StartSizing atirhatta a horgonyt)
        local l, t = sum:GetLeft(), sum:GetTop()
        if l and t then
            QuestFocusDB.farmSumPos = { l = math.floor(l + 0.5), t = math.floor(t + 0.5) }
            sum:ClearAllPoints()
            sum:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
        end
        sum:SetSize(w, h)
        F.LayoutSummary()
    end)
    grip:SetScript("OnClick", function(_, btn)
        if btn ~= "RightButton" then return end
        QuestFocusDB.farmSumSize = nil
        if sum.fd then F.ShowSummary(sum.fd) end
    end)
    grip:SetScript("OnEnter", function(self)
        NS.Style.Tip.Simple(self, "ANCHOR_RIGHT", L["Drag to resize"], nil, L["Right click: reset size"])
    end)
    sum.grip = grip
    sum:HookScript("OnSizeChanged", function(self)
        if self.sizing then F.LayoutSummary() end
    end)
    if UISpecialFrames then table.insert(UISpecialFrames, "AdventurersKitFarmSummary") end
    return sum
end

-- az i. elem (szekcio fejlec / sor / elvalaszto) a keszletbol
-- Item sor kattintasa (osszegzo LOOT sorai): a jatek sajat modositos klikkje. HandleModifiedItemClick
-- kezeli a shift (link a chatbe) es a ctrl (probababu) klikket; ha nincs, kezzel ugyanez.
function F.ItemRowClick(link)
    if not link then return end
    local H = rawget(_G, "HandleModifiedItemClick")
    if type(H) == "function" then
        local ok, handled = pcall(H, link)
        if ok and handled then return "handled" end
    end
    if IsShiftKeyDown and IsShiftKeyDown() then
        local ins = rawget(_G, "ChatEdit_InsertLink")
        if type(ins) == "function" then pcall(ins, link) return "chat" end
    elseif IsControlKeyDown and IsControlKeyDown() then
        local d = rawget(_G, "DressUpItemLink")
        if type(d) == "function" then pcall(d, link) return "dressup" end
    end
end

-- Egy mob reszletei (osszegzo mob sorai, hover): kill, szint, XP, penz, itemek ertekkel
function F.MobTooltip(owner, name, fd, anchor)
    fd = fd or DB()
    local m
    for _, x in ipairs(F.MobStats(fd)) do if x.name == name then m = x break end end
    if not m then return end
    local tt = NS.TT.Begin(owner, anchor or "ANCHOR_RIGHT", name, (L["%d kills"]):format(m.n))
    Section(tt, L["Kills"], true)
    Row(tt, L["Killed"], Num(m.n))
    local lv = F.LevelText(m.minL, m.maxL)
    Row(tt, L["Level"], lv or Col(C_RATE, L["not seen"]))
    Row(tt, L["XP"], Num(m.xp))
    Row(tt, L["XP per kill"], m.avgXP and Num(m.avgXP) or "-", true)
    Section(tt, L["Loot"])
    Row(tt, L["Raw gold looted"], F.FormatMoney(m.money) .. (m.n > 0 and ("  " .. Col(C_RATE, F.FormatMoney(m.money / m.n) .. L["/kill"])) or ""))
    Row(tt, L["Items"], Num(m.itemN) .. (m.value > 0 and ("  " .. F.FormatMoney(m.value)) or ""))
    local list = {}
    for id, n in pairs(m.items or {}) do
        local rec = fd.items and fd.items[id]
        list[#list + 1] = { id = id, n = n, link = rec and (rec.link or rec.name) or ("item:" .. id) }
    end
    table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.id < b.id end)
    for i = 1, math.min(8, #list) do
        tt:AddDoubleLine("   " .. list[i].link, "x" .. list[i].n, Tip.LABEL[1], Tip.LABEL[2], Tip.LABEL[3], 1, 1, 1)
    end
    Row(tt, L["Total value"], Col(HEX.GOOD, F.FormatMoney(m.money + m.value)))
    Tip.Gap(tt)
    Note(tt, L["Loot goes to the mob whose corpse it came from (loot window); if that is not known, to the last mob killed."])
    NS.TT.Finish(tt)
end

local function SumItem(i, kind)
    local it = sum.items[i]
    local parent = sum.child
    if it and it.kind ~= kind then
        if it.a then it.a:Hide() end
        if it.b then it.b:Hide() end
        if it.c then it.c:Hide() end
        if it.hit then it.hit:Hide() end
        it = nil
    end
    if not it then
        it = { kind = kind }
        if kind == "sec" then
            it.a = S.Section(parent)
        elseif kind == "div" then
            it.a = S.Divider(parent)
        else
            it.a = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            it.a:SetJustifyH("LEFT")
            it.a:SetWordWrap(false)
            it.b = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            it.b:SetJustifyH("RIGHT")
            it.b:SetWordWrap(false)
            -- harmadik oszlop (TOTAL AND PER HOUR tabla: ora rata)
            it.c = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            it.c:SetJustifyH("RIGHT")
            it.c:SetWordWrap(false)
            -- hover terulet (LOOT sorok): arany bontas tooltip
            it.hit = CreateFrame("Button", nil, parent)
            S.RowHighlight(it.hit)
            it.hit:SetScript("OnEnter", function(self)
                local t = sum.totals
                if not t then return end
                if self.tipKind == "xp" then XPTooltip(self, t, "ANCHOR_RIGHT") return end
                if self.tipKind == "mob" then F.MobTooltip(self, self.mob, sum.fd) return end
                if self.tipKind == "item" and self.link then
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    local ok = pcall(GameTooltip.SetHyperlink, GameTooltip, self.link)
                    if not ok then GameTooltip:SetText(self.link) end
                    GameTooltip:Show()
                    return
                end
                local tt = NS.TT.Begin(self, "ANCHOR_RIGHT", L["Farm session"], F.FormatTime(t.elapsed))
                F.GoldBreakdown(tt, t)
                NS.TT.Finish(tt)
            end)
            it.hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
            -- item sor kattintasa: a jatek szokasos modositos klikkje (shift: link a chatbe, ctrl: probababu)
            it.hit:SetScript("OnClick", function(self) F.ItemRowClick(self.link) end)
        end
        sum.items[i] = it
    end
    return it
end

-- A sorok elhelyezese az ablak aktualis szelessegere (megjeleneskor es atmeretezes kozben).
-- Visszaadja a tartalom magassagat.
function F.LayoutSummary()
    local f = sum
    local data = f and f.data
    if not data then return 0 end
    local c = f.child
    local y = -2
    local W = math.max(SUM_MIN_W, f:GetWidth() or SUM_W) - 8
    c:SetWidth(W)
    for i, e in ipairs(data) do
        local kind = e.sec and "sec" or (e.div and "div" or "row")
        local it = SumItem(i, kind)
        it.a:ClearAllPoints()
        if kind == "sec" then
            it.a:SetText(e.sec)
            it.a:SetPoint("TOPLEFT", c, "TOPLEFT", 14, y)
            y = y - 15
        elseif kind == "div" then
            y = y - 4
            it.a:SetPoint("TOPLEFT", c, "TOPLEFT", 12, y)
            it.a:SetPoint("TOPRIGHT", c, "TOPRIGHT", -12, y)
            y = y - 7
        else
            it.a:SetText(e.label)
            it.a:SetTextColor(e.sub and 0.75 or 1, e.sub and 0.75 or 1, e.sub and 0.75 or 1)
            it.a:SetPoint("TOPLEFT", c, "TOPLEFT", e.sub and 24 or 14, y)
            it.b:ClearAllPoints()
            it.b:SetText(e.value)
            if e.rate then
                -- tabla sor: cimke | osszeg | ora rata (ket jobbra igazitott oszlop)
                local colW = math.floor(W * 0.30)
                it.a:SetWidth(W - 28 - 2 * colW - 8)
                it.b:SetPoint("TOPRIGHT", c, "TOPRIGHT", -14 - colW - 8, y)
                it.b:SetWidth(colW)
                it.c:ClearAllPoints()
                it.c:SetText(e.rate)
                it.c:SetPoint("TOPRIGHT", c, "TOPRIGHT", -14, y)
                it.c:SetWidth(colW)
                it.c:Show()
            else
                it.a:SetWidth(W * 0.58 - (e.sub and 10 or 0))
                it.b:SetPoint("TOPRIGHT", c, "TOPRIGHT", -14, y)
                it.b:SetWidth(W * 0.40)
                it.c:Hide()
            end
            it.b:Show()
            it.hit:ClearAllPoints()
            it.hit:SetPoint("TOPLEFT", c, "TOPLEFT", 10, y + 1)
            it.hit:SetSize(W - 20, ROW_H)
            it.hit.tipKind, it.hit.link, it.hit.mob = e.tip, e.link, e.mob
            it.hit:SetShown(e.tip and true or false)
            y = y - ROW_H
        end
        it.a:Show()
    end
    for i = #data + 1, #f.items do
        local it = f.items[i]
        if it.a then it.a:Hide() end
        if it.b then it.b:Hide() end
        if it.c then it.c:Hide() end
        if it.hit then it.hit:Hide() end
    end
    local contentH = -y + 6
    c:SetHeight(contentH)
    -- a gorgetes ne logjon tul a (most rovidebb / magasabb) tartalmon
    local viewH = (f:GetHeight() or 0) - SUM_CHROME
    local maxS = math.max(0, contentH - viewH)
    if (f.scroll:GetVerticalScroll() or 0) > maxS then f.scroll:SetVerticalScroll(maxS) end
    if f.bar then f.bar.Update() end
    return contentH
end

function F.ShowSummary(fd)
    local f = SummaryFrame()
    S.RestorePos(f, "farmSumPos")
    local data = F.SummaryData(fd)
    f.data = data
    f.totals = data.totals -- a LOOT sorok tooltipje ebbol bont
    f.fd = fd or DB()
    local w, h = SumSize()
    f:SetWidth(w)
    f.scroll:SetVerticalScroll(0)
    local contentH = F.LayoutSummary()
    -- mentett magassag (fogantyu), kulonben a tartalomhoz igazodik (SUM_VIEW folott gorget)
    f:SetHeight(h or math.max(SUM_MIN_H, SUM_CHROME + math.min(contentH, SUM_VIEW)))
    f:Show()
    if f.bar then f.bar.Update() end
end
F.SummaryFrame = function() return sum end

---------------------------------------------------------------------------
-- Inditas / leallitas
---------------------------------------------------------------------------
local ticker, tickN = nil, 0
local function EnsureTicker()
    local fd = DB()
    if fd and fd.running then
        if not ticker then
            lastTick = GetTime()
            ticker = C_Timer.NewTicker(1, function()
                Accumulate()
                F.SampleXP() -- az utolso 5 perc XP tempojahoz
                tickN = tickN + 1
                -- 10 mp-enkent a teljes panel (az utvonal sorrendje, quest modban a farm sor ideje),
                -- kozben csak a farm nezet szovegei
                if tickN % 10 == 0 and NS.panel and NS.panel:IsShown() and not NS.panel:IsMouseOver() then
                    PanelUpdate()
                else
                    RefreshPanel()
                end
            end)
        end
    elseif ticker then
        ticker:Cancel()
        ticker = nil
    end
end

function F.Start()
    local c = NS.CharDB()
    local fd = { running = true, view = true, elapsed = 0, xp = 0, money = 0, items = {}, kills = {}, killCount = 0,
        moneyStart = GetMoney() or 0, started = time and time() or 0, startLevel = UnitLevel("player") or 1,
        mobs = {}, pullList = {}, cons = {} }
    BaselineXP(fd)
    rawset(c, "farm", fd)
    if F.InCombat() then F.CombatStart(GetTime()) end
    if F.ConsBaseline then F.ConsBaseline(fd) end
    NS.Debug("farm", "session started (level %d, money %d)", fd.startLevel, fd.moneyStart)
    F.ResetSamples()
    lastTick = GetTime()
    if QuestFocusDB then QuestFocusDB.hidePanel = false end
    NS.Print(L["Farm session started. Click the stop button in its window (or the clock button, or /ak farm) to stop it."])
    EnsureTicker()
    UpdateButton()
    PanelUpdate()
end

function F.Stop()
    local fd = DB()
    if not (fd and fd.running) then NS.Print(L["No farm session is running."]) return end
    F.CombatEnd(fd)
    Accumulate()
    NS.Debug("farm", "session stopped: %s", NS.DebugPlain(F.ChatLine(fd)))
    PrintSummary(fd)
    fd.running, fd.view = false, nil
    EnsureTicker()
    UpdateButton()
    PanelUpdate()
    if not (QuestFocusDB and QuestFocusDB.noFarmSummary) then F.ShowSummary(fd) end
end

function F.TogglePause()
    local fd = DB()
    if not (fd and fd.running) then return end
    Accumulate()
    fd.paused = not fd.paused or nil
    fd.autoPaused = nil
    NS.Debug("farm", "session %s at %d s", fd.paused and "paused" or "resumed", math.floor(fd.elapsed or 0))
    if not fd.paused then BaselineXP(fd) end -- szunet alatti XP nem szamit
    lastTick = GetTime()
    NS.Print(fd.paused and L["Farm session paused."] or L["Farm session resumed."])
    RefreshPanel()
end

-- Kilepeskor (logout / quit / reload) a futo session automatikusan szunetel (autoPaused), igy az
-- offline ido nem szamit, es belepeskor latszik, hogy all. A /reload is PLAYER_LOGOUT-ot kuld, ezert
-- a kilepes idejet elmentjuk: ha belepeskor RELOAD_GAP mp-en belul vagyunk, az reload volt (vagy
-- gyors relog), es a session megy tovabb; kulonben szunetelve marad, amig a play gombra nem kattintasz.
-- (A kliensnek nincs megbizhato "ez reload" jelzese a PLAYER_LOGOUT-nal; az ido alapu dontes egyszeru,
-- es a ritka hibaja -- 60 mp-en beluli relog -- csak annyi, hogy a session nem all meg.)
F.RELOAD_GAP = 60
local function Now() return time and time() or 0 end

function F.OnLogout()
    Accumulate()
    local fd = DB()
    if not (fd and fd.running) then return end
    if not fd.paused then fd.paused, fd.autoPaused = true, true end
    fd.logoutAt = Now()
end

function F.OnLogin()
    local fd = DB()
    if not (fd and fd.running) then return end
    local gap = fd.logoutAt and (Now() - fd.logoutAt)
    fd.logoutAt = nil
    lastTick = GetTime()
    if not fd.autoPaused then return end
    if gap and gap >= 0 and gap < F.RELOAD_GAP then
        fd.paused, fd.autoPaused = nil, nil
        NS.Debug("farm", "reload (%d s): session continues", gap)
    else
        NS.Debug("farm", "logged out %s s ago: session stays paused", tostring(gap))
        NS.Print(L["Farm session is paused (you logged out). Click the play button in its window (or /ak farm resume) to continue."])
    end
end

function F.Toggle()
    if F.IsRunning() then F.Stop() else F.Start() end
end
NS.FarmToggle = function() NS.Loud(F.Toggle) end

-- /ak farm [start | stop | pause | resume | reset | show]
function F.Command(arg)
    arg = (arg or ""):lower()
    -- /ak farm ping [on | off | N]: a kovetkezo pull ping makro (Planner\FarmPull.lua)
    local pingArg = arg:match("^ping%s*(.*)$")
    if pingArg and F.PullCommand then return F.PullCommand(pingArg) end
    if arg == "" then F.Toggle()
    elseif arg == "start" then
        if F.IsRunning() then NS.Print(L["A farm session is already running (/ak farm reset starts over)."]) else F.Start() end
    elseif arg == "stop" then F.Stop()
    elseif arg == "show" then
        if F.IsRunning() then F.SetView(true) else NS.Print(L["No farm session is running."]) end
    elseif arg == "pause" or arg == "resume" then
        if (arg == "pause") ~= (F.IsPaused() and true or false) then F.TogglePause() end
    elseif arg == "reset" then
        if F.IsRunning() then Accumulate() PrintSummary() end
        F.Start()
    else
        NS.Print(L["  /ak farm - start / stop a farm session; /ak farm pause | resume | reset | show | ping"])
    end
end
NS.FarmCommand = F.Command

---------------------------------------------------------------------------
-- Esemenyek
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("PLAYER_XP_UPDATE")
ev:RegisterEvent("CHAT_MSG_MONEY")
ev:RegisterEvent("CHAT_MSG_LOOT")
ev:RegisterEvent("CHAT_MSG_COMBAT_XP_GAIN")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:RegisterEvent("PLAYER_LOGOUT")
-- mobonkent / pullonkent: harc eleje / vege, loot ablak, a mobok szintje (celpont, mouseover, nameplate)
ev:RegisterEvent("PLAYER_REGEN_DISABLED")
ev:RegisterEvent("PLAYER_REGEN_ENABLED")
ev:RegisterEvent("LOOT_OPENED")
ev:RegisterEvent("PLAYER_TARGET_CHANGED")
ev:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
pcall(ev.RegisterEvent, ev, "NAME_PLATE_UNIT_ADDED")
ev:SetScript("OnEvent", function(_, event, a1)
    if event == "PLAYER_LOGIN" then
        local fd = DB()
        -- belepeskor / reload utan: az XP alapvonal ujra (offline nem jon XP), az ido innen megy tovabb
        if fd and fd.running then BaselineXP(fd) end
        -- reload harcon kivul: a nyitott pull lezarul
        if fd and fd.pullOpen and not F.InCombat() then F.CombatEnd(fd) end
        F.OnLogin()
        EnsureTicker()
        UpdateButton()
    elseif event == "PLAYER_XP_UPDATE" then
        F.OnXP()
        RefreshPanel()
    elseif event == "CHAT_MSG_MONEY" then
        F.OnMoneyMsg(a1)
        RefreshPanel()
    elseif event == "CHAT_MSG_LOOT" then
        F.OnLootMsg(a1)
        RefreshPanel()
    elseif event == "CHAT_MSG_COMBAT_XP_GAIN" then
        F.OnKillMsg(a1)
        -- az XP a UnitXP kulonbsegbol jon; ha a PLAYER_XP_UPDATE a chat uzenet elott jott (vagy
        -- elmaradt), kicsit kesobb meg egyszer megnezzuk (kulonbseg alapu: dupla szamolas nincs)
        F.OnXP()
        RefreshPanel()
        C_Timer.After(0.3, function() F.OnXP() RefreshPanel() end)
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        F.OnItemInfo(a1)
    elseif event == "PLAYER_LOGOUT" then
        F.OnLogout()
    elseif event == "PLAYER_REGEN_DISABLED" then
        F.CombatStart(GetTime())
    elseif event == "PLAYER_REGEN_ENABLED" then
        F.CombatEnd(nil, GetTime())
        RefreshPanel()
    elseif event == "LOOT_OPENED" then
        F.OnLootOpened()
    elseif event == "PLAYER_TARGET_CHANGED" then
        F.SeeUnit("target")
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        F.SeeUnit("mouseover")
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        if type(a1) == "string" and not NS.IsSecret(a1) then F.SeeUnit(a1) end
    end
end)

-- Debug: farm session pillanatkep (Core\DebugLog.lua)
NS.DebugSnapshot("farm", function(out)
    local fd = DB()
    if not fd then out[#out + 1] = "Farm session: none" return end
    out[#out + 1] = ("Farm session: %s%s | view %s | elapsed %d s | started level %s"):format(fd.running and "running" or "stopped",
        fd.paused and " (paused)" or "", tostring((F.Viewing())), math.floor(fd.elapsed or 0), tostring(fd.startLevel))
    local t = F.Totals(fd)
    if t then
        out[#out + 1] = ("XP %d (rested %d, kills %d) | money %d | vendor %d | best %d | items %d (pending price %d, AH %d, vendor fallback %d)"):format(
            t.xp, t.rested or 0, fd.killXP or 0, t.money, t.vendor, t.best, #t.items, t.pending, t.ahItems, t.fallback)
        out[#out + 1] = ("Per hour: xp %s | gold %s | best %s | net money %s | price source %s"):format(tostring(t.xpH and math.floor(t.xpH) or "-"),
            tostring(t.goldH and math.floor(t.goldH) or "-"), tostring(t.bestH and math.floor(t.bestH) or "-"), tostring(t.net), tostring((F.AHSource()) or "vendor only"))
        for i, it in ipairs(t.items) do
            if i > 10 then out[#out + 1] = "  ..." break end
            out[#out + 1] = ("  %s x%d vendor %d best %d (%s)"):format(NS.DebugPlain(it.link), it.n or 0, it.vendor or 0, it.best or 0, tostring(it.src or "-"))
        end
    end
    out[#out + 1] = ("Kills: %d | XP samples: %d"):format(fd.killCount or 0, #xpSamples)
end)
