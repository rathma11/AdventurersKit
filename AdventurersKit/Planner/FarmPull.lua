-- Farm session: "kovetkezo pull" ping makro (AKPull).
-- A prot paladin nagy AoE pullokat csinal: a gombra a kozelben lathato, egymashoz kozeli 3+
-- farmolt mobbol allo csoport kozepso mobjat pingeli ("attack" ping), igy latszik, hova menj.
--
-- Mit tud az addon ezen a kliensen (1.60.1):
-- * Mobok: csak a nameplate-ek (nameplateN unit tokenek). A combat log tiltott, a nem csapattag
--   unitok helye (UnitPosition) a retail API-ban nil -- ha megis ad nem titkos szamot, azt
--   hasznaljuk (vilag yard); kulonben a nameplate kepernyon levo helye a kozelseg kozelitese
--   (a kepernyo magassaganak aranyaban). A kepernyo tavolsag a melysegben nem lat: ket, a
--   latoiranyban egymas mogott allo mob kozelinek tunhet.
-- * "Farmolt" mob: amit ebben a sessionben mar megoltel (fd.mobs nevei); az elso kill elott
--   barmelyik tamadhato, nem jatekos mob szamit.
-- * Kihagyjuk: halott, mas altal tapolt, mar harcban levo (az a mostani pullod), jatekos,
--   titkos nevu unit.
-- * A ping vedett: csak hardveres esemenybol (makro gomb) mehet, a makro pedig harcban nem
--   irhato. Ezert harcon kivul 0,25 mp-enkent ujrairjuk: "/ping [@nameplateN,harm,nodead] attack".
--   Harcban az utolso (harc elotti) valtozat marad; ha az a mob azota meghalt, a feltetel miatt
--   nem pingel semmit.
-- * Ha nincs eleg nagy csoport: rovid /run figyelmeztetes (QuestFocusNS.FarmPullNone).
-- Beallitas: /ak farm ping on | off | 2..8 (a csoport legkisebb merete, alap 3).
local ADDON_NAME, NS = ...
local L = NS.L
local F = NS.Farm
if not F then return end

local MACRO = "AKPull"
local ICON = "Ability_Hunter_MarkedForDeath"
local MIN_DEFAULT = 3
local RADIUS_WORLD = 15    -- yard: egy pull csoport
local RADIUS_SCREEN = 0.09 -- a kepernyo magassaganak aranyaban
F.PULL_MACRO = MACRO

local function Opts()
    local db = QuestFocusDB
    if not db then return true, MIN_DEFAULT end
    local n = tonumber(db.farmPullMin) or MIN_DEFAULT
    return db.farmPull ~= false, math.max(2, math.min(8, n))
end
F.PullOpts = Opts

---------------------------------------------------------------------------
-- Tiszta resz (tests\run.lua): csoport kereses pontok kozott
-- cands = { { unit, name, x, y }, ... } (egy mertekegysegben), radius, minN
-- -> a legtobb szomszedos (radius-on belul, magat is szamolva) jelolt; egyenloseg eseten a
-- szomszedaihoz legkozelebbi (a csoport kozepe). keep: ez a unit marad, ha legalabb best-1 (ne ugraljon).
-- Visszaad: { unit, name, n, names = { [nev] = db } } vagy nil, ha < minN.
---------------------------------------------------------------------------
function F.PullCluster(cands, radius, minN, keep)
    local r2 = radius * radius
    local best, keepRes
    for _, a in ipairs(cands) do
        local n, sum, names = 0, 0, {}
        for _, b in ipairs(cands) do
            local d2 = (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2
            if d2 <= r2 then
                n = n + 1
                sum = sum + d2
                names[b.name] = (names[b.name] or 0) + 1
            end
        end
        local res = { unit = a.unit, name = a.name, n = n, sum = sum, names = names }
        if not best or n > best.n or (n == best.n and sum < best.sum) then best = res end
        if keep and a.unit == keep then keepRes = res end
    end
    if keepRes and best and keepRes.n >= minN and keepRes.n >= best.n - 1 then best = keepRes end
    if not best or best.n < minN then return nil end
    -- a csoport leggyakoribb neve (a kijelzeshez)
    local top, topN = best.name, 0
    for nm, c in pairs(best.names) do
        if c > topN or (c == topN and nm < top) then top, topN = nm, c end
    end
    best.top = top
    return best
end

-- "Farmolt" nevek: ebben a sessionben megolt mobok; nil = meg nincs kill (barmi szamit)
function F.PullFarmed(fd)
    if not (fd and fd.mobs and next(fd.mobs)) then return nil end
    return fd.mobs
end

---------------------------------------------------------------------------
-- Pozicio: vilag (UnitPosition, ha nem titkos szam) vagy kepernyo (nameplate frame kozepe)
---------------------------------------------------------------------------
local function Num(v) return type(v) == "number" and not NS.IsSecret(v) end

local function ScreenPos(unit)
    local np = C_NamePlate and C_NamePlate.GetNamePlateForUnit and C_NamePlate.GetNamePlateForUnit(unit)
    if not (np and np.GetCenter) then return end
    local ok, cx, cy = pcall(np.GetCenter, np)
    if not (ok and Num(cx) and Num(cy)) then return end
    local s = np.GetEffectiveScale and np:GetEffectiveScale() or 1
    local h = (UIParent and UIParent.GetHeight and UIParent:GetHeight() or 768)
        * (UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1)
    if not (type(h) == "number" and h > 0) then h = 768 end
    return cx * s / h, cy * s / h, "screen"
end

function F.PullPos(unit)
    if UnitPosition then
        local ok, y, x = pcall(UnitPosition, unit)
        if ok and Num(x) and Num(y) and (x ~= 0 or y ~= 0) then return x, y, "world" end
    end
    return ScreenPos(unit)
end

local function TapDenied(unit)
    if UnitIsTapDenied then return UnitIsTapDenied(unit) end
    return false
end

-- A lathato, jo farm mobok (nameplateN). Titkos ertek: kimarad.
function F.PullCandidates(fd)
    local farmed = F.PullFarmed(fd)
    local out, mode = {}, nil
    for i = 1, 40 do
        local u = "nameplate" .. i
        local ok, good, name = pcall(function()
            if not UnitExists(u) or UnitIsPlayer(u) then return false end
            local att = UnitCanAttack("player", u)
            if NS.IsSecret(att) or not att then return false end
            local nm = UnitName(u)
            if type(nm) ~= "string" or NS.IsSecret(nm) or nm == "" then return false end
            if farmed and not farmed[nm] then return false end
            local dead, tap, cmb = UnitIsDead(u), TapDenied(u), UnitAffectingCombat(u)
            if NS.IsSecret(dead) or NS.IsSecret(tap) or NS.IsSecret(cmb) then return false end
            if dead or tap or cmb then return false end
            return true, nm
        end)
        if ok and good then
            local x, y, m = F.PullPos(u)
            if x then
                out[#out + 1] = { unit = u, name = name, x = x, y = y, mode = m }
                -- vegyes (nehany unitnak van vilag pozicioja): a kepernyo nem keverheto a vilaggal
                if mode and mode ~= m then mode = "mixed" else mode = mode or m end
            end
        end
    end
    if mode == "mixed" then
        local keep = {}
        for _, c in ipairs(out) do
            if c.mode == "world" then c.x, c.y, c.mode = ScreenPos(c.unit) end
            if c.x then keep[#keep + 1] = c end
        end
        out, mode = keep, "screen"
    end
    return out, mode
end

---------------------------------------------------------------------------
-- Makro
---------------------------------------------------------------------------
NS.FarmPullNone = function()
    local _, minN = Opts()
    if UIErrorsFrame then
        UIErrorsFrame:AddMessage((L["AKit: no group of %d+ farmed mobs in sight"]):format(minN), 1, 0.6, 0.2)
    end
end
local NONE_BODY = "/run QuestFocusNS.FarmPullNone()"

function F.PullBody(res)
    if not res then return NONE_BODY end
    return ("/ping [@%s,harm,nodead] attack"):format(res.unit)
end

local pull = { body = nil, res = nil, mode = nil, written = nil }
F.pull = pull

local function WriteMacro(body)
    if InCombatLockdown() or not (GetMacroIndexByName and EditMacro and CreateMacro) then return false end
    local icon = NS.C and NS.C.IconId and NS.C.IconId(ICON) or ICON
    local idx = GetMacroIndexByName(MACRO)
    if idx and idx > 0 then
        local ok = pcall(EditMacro, idx, MACRO, icon, body)
        if not ok then return false end
    else
        if GetNumMacros() >= (MAX_ACCOUNT_MACROS or 120) then
            if not pull.noRoom then
                pull.noRoom = true
                NS.Print(L["No room for a new account macro, delete one first."])
            end
            return false
        end
        if not pcall(CreateMacro, MACRO, icon, body, nil) then return false end
        NS.Print(L["Created the |cffffff00%s|r macro (farm: pings the next group of mobs). Open /macro and drag it to your action bar."], MACRO)
    end
    pull.written = body
    return true
end

-- egy kor: jeloltek -> csoport -> makro (csak ha valtozott)
function F.PullUpdate()
    local fd = rawget(NS.CharDB(), "farm")
    local on, minN = Opts()
    if not (on and fd and fd.running and not fd.paused) or InCombatLockdown() then return end
    local cands, mode = F.PullCandidates(fd)
    local radius = (mode == "world") and RADIUS_WORLD or RADIUS_SCREEN
    local keep = pull.res and pull.res.unit
    local res = F.PullCluster(cands, radius, minN, keep)
    pull.res, pull.mode, pull.cands = res, mode, #cands
    local body = F.PullBody(res)
    if body ~= pull.written then
        if NS.DebugOn and NS.DebugOn("farm") then
            NS.Debug("farm", "pull ping: %s (%d candidate(s), %s)", res and ("%s, %d mob(s) around %s"):format(res.unit, res.n, tostring(res.top))
                or "no group", #cands, tostring(mode or "-"))
        end
        WriteMacro(body)
    end
end

-- Farm nezet labjegyzete: mit pingel most a gomb. Csak ha van csoport; kulonben a szokasos
-- tipp marad (a gomb megnyomasa ilyenkor kiirja, hogy nincs csoport).
function F.PullStatus()
    local fd = rawget(NS.CharDB(), "farm")
    local on = Opts()
    if not (on and fd and fd.running) or fd.paused then return nil end
    local r = pull.res
    if not r then return nil end
    local others = r.n - (r.names[r.top] or 0)
    return (L["%s: %dx %s in sight"]):format(MACRO, r.n, r.top)
        .. (others > 0 and (" " .. (L["(+%d other)"]):format(others)) or "")
end

-- /ak farm ping [on | off | N]
function F.PullCommand(arg)
    arg = (arg or ""):lower()
    local n = tonumber(arg)
    if arg == "off" then
        QuestFocusDB.farmPull = false
        NS.Print(L["Farm pull ping off (the AKPull macro is no longer updated)."])
    elseif arg == "on" then
        QuestFocusDB.farmPull = nil
        NS.Print(L["Farm pull ping on."])
    elseif n and n >= 2 and n <= 8 then
        QuestFocusDB.farmPull = nil
        QuestFocusDB.farmPullMin = math.floor(n)
        NS.Print((L["Farm pull ping: groups of %d+ mobs."]):format(math.floor(n)))
    else
        local on, minN = Opts()
        NS.Print((L["Farm pull ping (AKPull macro): %s, groups of %d+ mobs. /ak farm ping on | off | 2-8"]):format(
            on and L["on"] or L["off"], minN))
    end
    pull.written, pull.res = nil, nil
    F.PullUpdate()
end

local elapsed = 0
local ticker = CreateFrame("Frame")
ticker:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed < 0.25 then return end
    elapsed = 0
    F.PullUpdate()
end)

-- Debug pillanatkep (Core\DebugLog.lua)
NS.DebugSnapshot("farm", function(out)
    local on, minN = Opts()
    local r = pull.res
    out[#out + 1] = ("Pull ping (%s): %s, min %d | position mode %s | candidates %s | pick %s | macro: %s"):format(MACRO,
        on and "on" or "off", minN, tostring(pull.mode or "-"), tostring(pull.cands or "-"),
        r and ("%s (%d mobs, %s)"):format(r.unit, r.n, tostring(r.top)) or "none", tostring(pull.written))
end)
