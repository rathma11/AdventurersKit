-- QuestFocus
-- Quest kijelolesre: AKit target macro, marker (waypoint + nyil), tooltip.
-- Az adatokat (mobok, itemek, spawn helyek, leado NPC) a Questie-bol veszi.

local ADDON_NAME, NS = ...
local L = NS.L

-- Biztonsagos item API: a globalis GetItemCount / GetItemInfo... ezen a kliensen elavult
-- atiranyitas lehet (vagy mas addon horgolja), ami "attempt to call a nil value"-t dob.
-- Elobb a C_Item valtozat, aztan a regi globalis, mindketto pcall-lal; hiba eseten alapertek.
-- A fajlok tetejen: local GetItemCount = NS.SafeItem.GetItemCount (stb.)
local function Pack(...) return { n = select("#", ...), ... } end
local function Try(names, ...)
    for _, f in ipairs(names) do
        local fn = f()
        if fn then
            local r = Pack(pcall(fn, ...))
            if r[1] then return unpack(r, 2, r.n) end
        end
    end
end
local CI = function(k) return function() return C_Item and C_Item[k] end end
local G = function(k) return function() return _G[k] end end
NS.SafeItem = {
    GetItemCount = function(id, ...)
        if not id then return 0 end
        for _, f in ipairs({ CI("GetItemCount"), G("GetItemCount") }) do
            local fn = f()
            if fn then
                local ok, n = pcall(fn, id, ...)
                if ok then return tonumber(n) or 0 end
            end
        end
        return 0
    end,
    GetItemInfoInstant = function(id) if id then return Try({ CI("GetItemInfoInstant"), G("GetItemInfoInstant") }, id) end end,
    GetItemInfo = function(id) if id then return Try({ CI("GetItemInfo"), G("GetItemInfo") }, id) end end,
    GetItemIcon = function(id) if id then return Try({ CI("GetItemIconByID"), G("GetItemIcon") }, id) end end,
    GetItemSpell = function(id) if id then return Try({ CI("GetItemSpell"), G("GetItemSpell") }, id) end end,
}

local MACRO_NAME = "AKit"
local OLD_MACRO_NAME = "QFocus" -- 0.8.0 elotti nev: atnevezzuk (EditMacro), igy a gyorsgomb hely megmarad
local ICON_FALLBACK = 134400 -- INV_Misc_QuestionMark
local ICON_HUNT = "Ability_Hunter_SniperShot"   -- celkereszt: mobok
local ICON_TURNIN = "INV_Misc_Note_01"          -- level: leadas
local ICON_IDLE = "INV_Misc_Map_01"             -- nincs kijelolt quest
local MACRO_MAX = 255
-- Az addon sajat ikonja (docs\make-icon-textures.ps1 kesziti a docs\curseforge-icon.png-bol; a macro nem hasznalhatja)
NS.ICON = "Interface\\AddOns\\AdventurersKit\\Media\\icon"             -- teljes (sotet lekerekitett negyzet)
NS.ICON_ROUND = "Interface\\AddOns\\AdventurersKit\\Media\\icon-round" -- csak a kerek iranytu (minimap gomb)
local PREFIX = "|cff33ff99Adventurer's Kit|r: "

local QF = CreateFrame("Frame", "QuestFocusEventFrame")
local state = {
    questId = nil,      -- kijelolt quest
    title = nil,
    isComplete = false,
    objectives = nil,   -- CollectTargets eredmenye
    objIndex = nil,     -- ha egy konkret objective van kivalasztva
    lastBody = nil,
    pendingBody = nil,
    macroCount = 0,
    waypoint = nil,
    tomtomUid = nil,
}

-- Chat uzenetek: QuestFocusDB.quietChat eseten csak az kerul ki, amit te kertel
-- (/ak parancsok, gombok: NS.Loud alatt) es a bejelentkezo sor (PrintAlways).
local loud = 0
local function PrintAlways(msg, ...)
    if select("#", ...) > 0 then msg = msg:format(...) end
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. msg)
end
local function Print(msg, ...)
    if loud == 0 and QuestFocusDB and QuestFocusDB.quietChat then return end
    PrintAlways(msg, ...)
end
-- fn(...) futtatasa ugy, hogy a chat uzenetei akkor is kikeruljenek, ha a chat ki van kapcsolva
local function Loud(fn, ...)
    loud = loud + 1
    local ok, err = pcall(fn, ...)
    loud = loud - 1
    if not ok then error(err, 0) end
end
NS.Print, NS.PrintAlways, NS.Loud = Print, PrintAlways, Loud


---------------------------------------------------------------------------
-- Karakterenkenti beallitasok: QuestFocusDB.chars["Nev-Realm"]. Ide kerulnek a buff
-- kapcsolok (noBuff_*), a valasztott itemek / sajat buffok / percek / class buff valasztasok
-- Ami itt nincs, a kozos QuestFocusDB-bol olvas (__index).
-- Elso alkalommal karakterenkent a korabbi kozos ertekek masolatabol indul.
---------------------------------------------------------------------------
NS.CHAR_KEYS = { "buffItems", "customBuffs", "buffWarn", "classPref", "zoneFocus", "noZonePrompt", "zoneAutoFollow",
    "bankSnap" } -- bankSnap: a bank tartalma (Bags modul, nyitott banknal mentve)
-- Zona fokusz: regen kozos volt (QuestFocusDB.zoneFocus / noZonePrompt / zoneAutoFollow), igy egy alt
-- a main fokuszat (es elrejtett quest listajat) orokolte. Egyszeri atkoltoztetes: a beallitasokat az elso
-- belepo karakter kapja, a kozos kulcsok torlodnek. Az aktiv fokuszt csak a sajat karaktere kaphatja meg
-- (zf.owner); a regi adatban ez nincs, igy azt eldobjuk, nehogy rossz karakterre keruljon.
local ZONE_KEYS = { zoneFocus = true, noZonePrompt = true, zoneAutoFollow = true }
NS.MigrateZoneFocus = function(db, c, key)
    if not db or not c then return end
    for _, k in ipairs({ "noZonePrompt", "zoneAutoFollow" }) do
        if db[k] ~= nil then
            if rawget(c, k) == nil then c[k] = db[k] end
            db[k] = nil
        end
    end
    local zf = db.zoneFocus
    if zf ~= nil then
        if type(zf) == "table" and zf.owner ~= nil and zf.owner == key and rawget(c, "zoneFocus") == nil then
            c.zoneFocus = zf
        end
        db.zoneFocus = nil
    end
end
local function DeepCopy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = DeepCopy(x) end
    return t
end
-- Kivett funkciok mentett kulcsai (belepeskor torolve): a dungeon mod es a dungeon prep (0.12.0)
NS.DropRemovedKeys = function(db)
    if type(db) ~= "table" then return end
    db.noDungeonModeAsk, db.noShareAsk = nil, nil
    for _, c in pairs(type(db.chars) == "table" and db.chars or {}) do
        if type(c) == "table" then rawset(c, "prepDungeon", nil); rawset(c, "prepPrev", nil) end
    end
end
local charKey
NS.CharDB = function()
    local db = QuestFocusDB
    if not db then return {} end
    db.chars = db.chars or {}
    charKey = charKey or ((UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?"))
    local c = db.chars[charKey]
    if not c then
        c = {}
        for _, k in ipairs(NS.CHAR_KEYS) do
            if db[k] ~= nil and not ZONE_KEYS[k] then c[k] = DeepCopy(db[k]) end
        end
        for k, v in pairs(db) do
            if type(k) == "string" and k:find("^noBuff_") then c[k] = v end
        end
        db.chars[charKey] = c
    end
    if db.zoneFocus ~= nil or db.noZonePrompt ~= nil or db.zoneAutoFollow ~= nil then
        NS.MigrateZoneFocus(db, c, charKey)
    end
    if not getmetatable(c) then
        -- a karakteres kulcsok soha nem olvasnak a kozosbol (kulonben a kozos tablat kapnad
        -- vissza, es a ket karakter ugyanazt irna); minden mas igen
        local own = {}
        for _, k in ipairs(NS.CHAR_KEYS) do own[k] = true end
        setmetatable(c, { __index = function(_, k)
            if own[k] or (type(k) == "string" and k:find("^noBuff_")) then return nil end
            return db[k]
        end })
    end
    return c
end

---------------------------------------------------------------------------
-- Ping a AKit makroban: "on" (mindig), "off" (soha), "ask" (csapatba lepeskor megkerdezi,
-- az valasz az adott csapatra szol; egyedul nincs ping). Regi beallitas: noPing.
---------------------------------------------------------------------------
NS.PingMode = function()
    local m = QuestFocusDB and QuestFocusDB.pingMode
    if m == "on" or m == "off" or m == "ask" then return m end
    -- alap: kerdezzen csapatba lepeskor (aki a regi kapcsoloval kikapcsolta, annal "off")
    return (QuestFocusDB and QuestFocusDB.noPing) and "off" or "ask"
end
NS.pingSession = nil -- "ask" modban a mostani csapatra adott valasz (true / false)
NS.UsePing = function()
    local m = NS.PingMode()
    if m == "on" then return true end
    if m == "off" then return false end
    -- "ask": egyedul mindig pingel, csapatban a csapatba lepeskor adott valasz szerint
    if not (IsInGroup and IsInGroup()) then return true end
    return NS.pingSession == true
end

---------------------------------------------------------------------------
-- "Secret" ertekek: a kliens nehol (battleground ellenseges jatekosai, korlatozott combat)
-- titkos erteket ad vissza nev / GUID helyett. Ezzel tablat indexelni vagy osszehasonlitani
-- hibat dob ("cannot be indexed with secret keys"), ezert ilyenkor nil-t adunk.
---------------------------------------------------------------------------
local function IsSecret(v)
    if v == nil then return false end
    if issecretvalue then
        local ok, s = pcall(issecretvalue, v)
        if ok and s then return true end
    end
    if canaccessvalue then
        local ok, a = pcall(canaccessvalue, v)
        if ok and a == false then return true end
    end
    return false
end
NS.IsSecret = IsSecret
NS.SafeUnitName = function(unit)
    local n = UnitName(unit)
    if IsSecret(n) then return nil end
    return n
end
NS.SafeUnitGUID = function(unit)
    local g = UnitGUID(unit)
    if IsSecret(g) then return nil end
    return g
end

-- belso exportok a tobbi core fajlnak
NS.C = NS.C or {}
NS.C.ICON_FALLBACK, NS.C.ICON_HUNT, NS.C.ICON_IDLE, NS.C.ICON_TURNIN, NS.C.MACRO_MAX, NS.C.MACRO_NAME, NS.C.Print, NS.C.QF = ICON_FALLBACK, ICON_HUNT, ICON_IDLE, ICON_TURNIN, MACRO_MAX, MACRO_NAME, Print, QF
NS.C.OLD_MACRO_NAME = OLD_MACRO_NAME
NS.C.state = state
