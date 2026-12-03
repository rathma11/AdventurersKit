-- Adventurer's Kit: kozos UI stilus (DESIGN.md). Uj ablak / gomb / sor ezeket hasznalja, hogy
-- minden ugyanugy nezzen ki, mint a panel. Az ertekek a mar meglevo ablakokbol vannak
-- (Panel.lua, PingAsk.lua, Popup.lua, Buffs.lua, Farm.lua, City.lua) - ne talalj ki ujat.
-- A regi ablakok meg a sajat masolatukat hasznaljak; ha itt valtozik valami, ott is kell.
local ADDON_NAME, NS = ...

local S = {}
NS.Style = S

---------------------------------------------------------------------------
-- Paletta (r, g, b[, a]); a szoveg szinek kodja: "|cff" .. S.HEX.GOOD .. "szoveg|r"
---------------------------------------------------------------------------
S.GOLD = { 0.95, 0.78, 0.40 }            -- keret, elvalaszto, gorgetosav, lapos gomb szele
S.BG = { 0.04, 0.04, 0.06, 0.93 }        -- nagy ablak hattere (panel, city lista)
S.BOX_BG = { 0.04, 0.04, 0.06, 0.92 }    -- kis doboz / popup hattere (buff reminder, quest popup, farm osszegzes)
S.ACCENT = { 1, 0.55, 0.25 }             -- 2px narancs csik balra (kis dobozok)
S.HEADER = { 1, 0.6, 0.3 }               -- kis nagybetus fejlec ("BUFF REMINDER", "AKIT PING")
S.TITLE = { 1, 0.86, 0.5 }               -- ablak cime (panel quest neve, city lista cime)
S.SECTION = { 0.75, 0.65, 0.45 }         -- szekcio fejlec ("OBJECTIVES", "ALSO NEARBY")
S.DESC = { 0.62, 0.62, 0.62 }            -- leiras (Options)
S.BTN_BG = { 0.08, 0.06, 0.03, 0.9 }     -- lapos gomb hattere
S.BTN_SEL = { 0.30, 0.22, 0.05, 0.9 }    -- valaszto kijelolt eleme
S.BTN_EDGE_A = 0.35                      -- lapos gomb 1px arany szele
S.BTN_HL = { 1, 0.82, 0, 0.15 }          -- lapos gomb / menusor hover
S.ROW_HL = { 1, 1, 1, 0.08 }             -- kattinthato sor hover
-- Fo gomb ("primary", pl. "Ping in this group"): sotet narancs kitoltes, vilagos narancs szel
S.BTN_PRIMARY_BG = { 0.30, 0.13, 0.04, 0.95 }
S.BTN_PRIMARY_EDGE = { 1, 0.55, 0.25, 0.9 }   -- = ACCENT
S.BTN_PRIMARY_TEXT = { 1, 0.92, 0.82 }
S.BTN_PRIMARY_HL = { 1, 0.55, 0.25, 0.20 }
S.BTN_TEXT = { 0.92, 0.88, 0.80 }             -- masodlagos gomb szovege (ActionButton)
S.DIVIDER_A = 0.25                       -- elvalaszto vonal
S.SCROLL_TRACK_A, S.SCROLL_THUMB_A = 0.18, 0.75
-- dungeon valtozat (dungeon lista): voros-narancs keret es cim
S.DUNGEON_BORDER = { 0.95, 0.45, 0.30 }
S.DUNGEON_TITLE = { 1, 0.6, 0.45 }
S.HEX = {
    GOOD = "33ff99",   -- kesz, siker, "Target:"
    WARN = "ff9933",   -- figyelmeztetes, "paused"
    BAD = "ff4444",    -- hiba, hianyzik
    DIST = "99ccff",   -- tavolsag ("120 yd")
    NAME = "ffff00",   -- nev / parancs kiemelese chatben
    GOLD = "ffd100",   -- arany kiemeles
    DIM = "999999",    -- masodlagos ertek
    LABEL = "aaaaaa",  -- "cimke:" (farm sorok, farm osszegzes)
}
S.TEXCOORD = { 0.08, 0.92, 0.08, 0.92 } -- ikonok kerete levagva

---------------------------------------------------------------------------
-- Hatter + keret. kind: "window" (panel, city lista: dialog keret, edgeSize 20) vagy
-- "box" (popup, dialog, buff reminder: tooltip keret, edgeSize 12). Template kell hozza:
-- CreateFrame("Frame", name, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
---------------------------------------------------------------------------
function S.Backdrop(frame, kind, border)
    if not frame.SetBackdrop then return end
    local g = border or S.GOLD
    if kind == "box" then
        frame:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        frame:SetBackdropColor(S.BOX_BG[1], S.BOX_BG[2], S.BOX_BG[3], S.BOX_BG[4])
        frame:SetBackdropBorderColor(g[1], g[2], g[3], 0.9)
    else
        frame:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 16, edgeSize = 20,
            insets = { left = 5, right = 5, top = 5, bottom = 5 },
        })
        frame:SetBackdropColor(S.BG[1], S.BG[2], S.BG[3], S.BG[4])
        frame:SetBackdropBorderColor(g[1], g[2], g[3], 1)
    end
end

-- 2px szines csik a bal szelen ("box" keretben). color: alap narancs (S.ACCENT)
function S.Accent(frame, color)
    local c = color or S.ACCENT
    local t = frame:CreateTexture(nil, "ARTWORK")
    t:SetPoint("TOPLEFT", 4, -4)
    t:SetPoint("BOTTOMLEFT", 4, 4)
    t:SetWidth(2)
    t:SetColorTexture(c[1], c[2], c[3], 1)
    return t
end

-- Kis nagybetus fejlec bal felul (a szoveg mar nagybetuvel: L["BUFF REMINDER"])
function S.Header(frame, text, color)
    local c = color or S.HEADER
    local fs = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("TOPLEFT", 12, -8)
    fs:SetTextColor(c[1], c[2], c[3])
    if text then fs:SetText(text) end
    return fs
end

-- Szekcio fejlec a tartalomban ("OBJECTIVES", "ALSO NEARBY"); a hivo helyezi el
function S.Section(parent, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetTextColor(S.SECTION[1], S.SECTION[2], S.SECTION[3])
    fs:SetJustifyH("LEFT")
    if text then fs:SetText(text) end
    return fs
end

-- Bezaro X. big: nagy ablak (24px, -4,-4), kulonben kis doboz (20px, -2,-2)
function S.CloseButton(frame, big)
    local b = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    if big then
        b:SetSize(24, 24)
        b:SetPoint("TOPRIGHT", -4, -4)
    else
        b:SetSize(20, 20)
        b:SetPoint("TOPRIGHT", -2, -2)
    end
    return b
end

-- Lapos gomb: sotet hatter, 1px arany szel (0.35), hoverre arany fenyes. Ugyanaz, mint NS.FlatButton.
function S.FlatButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w or 100, h or 22)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.bg:SetColorTexture(S.BTN_BG[1], S.BTN_BG[2], S.BTN_BG[3], S.BTN_BG[4])
    local g = S.GOLD
    b.edges = {}
    local function edge(p1, p2, ww, hh)
        local t = b:CreateTexture(nil, "BORDER")
        t:SetColorTexture(g[1], g[2], g[3], S.BTN_EDGE_A)
        t:SetPoint(p1); t:SetPoint(p2)
        if ww then t:SetWidth(ww) else t:SetHeight(hh) end
        b.edges[#b.edges + 1] = t
    end
    edge("TOPLEFT", "TOPRIGHT", nil, 1); edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
    edge("TOPLEFT", "BOTTOMLEFT", 1); edge("TOPRIGHT", "BOTTOMRIGHT", 1)
    -- szel szine (r, g, b, a): pl. kijelolt / primary gomb
    function b:SetEdgeColor(r, gg, bb, a)
        for _, t in ipairs(self.edges) do t:SetColorTexture(r, gg, bb, a) end
    end
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetPoint("TOPLEFT", 1, -1); hl:SetPoint("BOTTOMRIGHT", -1, 1)
    hl:SetColorTexture(S.BTN_HL[1], S.BTN_HL[2], S.BTN_HL[3], S.BTN_HL[4])
    b.hl = hl
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    b.text:SetPoint("CENTER")
    b.text:SetText(text or "")
    return b
end

---------------------------------------------------------------------------
-- Szoveges gomb: a WoW sajat piros-arany gombja (UIPanelButtonTemplate, mint az aukcios haz
-- Bid / Buyout / Close gombjai). Ha a sablon nincs a kliensen: lapos gomb (S.FlatButton) a tartalek.
-- Magassag: S.BTN_H (22, normal, GameFontNormal) vagy S.BTN_H_SMALL (18, kompakt, kisebb betu).
-- opts.icon (+ opts.coords): kis ikon a szoveg elott; opts.fit: a szelesseg a szoveghez igazodik
-- (b:SetText utan is). Tiltva (b:Disable / b:SetEnabled) szurke: ezt a gomb maga intezi.
-- b.text: a felirat FontString; b.blizz: igaz, ha Blizzard gomb lett.
---------------------------------------------------------------------------
S.BTN_H, S.BTN_H_SMALL = 22, 18
local blizzOK -- nil: meg nem probaltuk; false: a sablon nincs meg
local function BlizzButton(parent)
    if blizzOK == false then return end
    local ok, b = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
    -- a mai kliensben (1.16 / modern classic) a sablon harom reszes (Left / Middle / Right atlas)
    -- es nincs NormalTexture-je; a regiben NormalTexture van. Barmelyik + felirat = van sablon.
    -- Sablon nelkul a sima gombnak se felirata, se Left / Middle / Right resze nincs.
    local tex = ok and b and (b.Left or b.Middle or b.Right
        or (b.GetNormalTexture and b:GetNormalTexture()))
    local label = ok and b and (b.Text or (b.GetFontString and b:GetFontString()))
    if tex or label then
        blizzOK = true
        return b
    end
    if ok and b and b.Hide then b:Hide() end
    blizzOK = false
end
S.HasBlizzButton = function() return blizzOK end

function S.Button(parent, text, w, h, opts)
    opts = opts or {}
    h = h or S.BTN_H
    local small = opts.small or h < S.BTN_H
    local b = BlizzButton(parent)
    if b then
        b.blizz = true
        if small then
            b:SetNormalFontObject("GameFontNormalSmall")
            b:SetHighlightFontObject("GameFontHighlightSmall")
            b:SetDisabledFontObject("GameFontDisableSmall")
        end
        b:SetSize(w or 100, h)
        b:SetText(text or "")
        b.text = b:GetFontString() or b.Text
    else
        b = S.FlatButton(parent, text, w, h)
        if not small then b.text:SetFontObject("GameFontNormal") end
        local normal = small and "GameFontNormalSmall" or "GameFontNormal"
        local disabled = small and "GameFontDisableSmall" or "GameFontDisable"
        function b:SetText(t) self.text:SetText(t or "") end
        function b:GetText() return self.text:GetText() end
        b:HookScript("OnEnable", function(self) self.text:SetFontObject(normal); self.hl:Show() end)
        b:HookScript("OnDisable", function(self) self.text:SetFontObject(disabled); self.hl:Hide() end)
    end
    if opts.icon then
        local isz = small and 13 or 16
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetSize(isz, isz)
        b.icon:SetPoint("LEFT", 6, 0)
        b.icon:SetTexture(opts.icon)
        local c = opts.coords or S.TEXCOORD
        b.icon:SetTexCoord(c[1], c[2], c[3], c[4])
        if b.text then
            b.text:ClearAllPoints()
            b.text:SetPoint("LEFT", b.icon, "RIGHT", 4, 0)
        end
    end
    if opts.fit then
        local setText = b.SetText
        function b:SetText(t)
            setText(self, t)
            local sw = self.text and tonumber(self.text:GetStringWidth()) or 0
            self:SetWidth(math.max(40, math.ceil(sw) + (self.icon and 34 or 24)))
        end
        b:SetText(text or "")
    end
    return b
end

-- Dialog gomb (valasz egy kerdesre): normal (22px) szoveges gomb (S.Button). A Blizzard gombnal
-- a kind nem latszik; a tartalek lapos gombnal kind "primary": narancs kitoltes + vilagos szel.
function S.ActionButton(parent, text, kind, w, h)
    local b = S.Button(parent, text, w, h)
    b.kind = kind or "secondary"
    if b.blizz then return b end
    if kind == "primary" then
        local c, e, hl = S.BTN_PRIMARY_BG, S.BTN_PRIMARY_EDGE, S.BTN_PRIMARY_HL
        b.bg:SetColorTexture(c[1], c[2], c[3], c[4])
        b:SetEdgeColor(e[1], e[2], e[3], e[4])
        b.hl:SetColorTexture(hl[1], hl[2], hl[3], hl[4])
        local t = S.BTN_PRIMARY_TEXT
        b.text:SetTextColor(t[1], t[2], t[3])
    else
        local t = S.BTN_TEXT
        b.text:SetTextColor(t[1], t[2], t[3])
    end
    b.kind = kind or "secondary"
    return b
end

-- Egyforma szelessegu gombsor a szulo teljes szelessegeben (12px beljebb mindket oldalon).
-- buttons: S.FlatButton / S.ActionButton gombok; anchor + y: ez ala kerul a sor (TOPLEFT).
-- A szelesseget a szulo GetWidth()-jebol szamolja, ezert a szulo merete legyen mar beallitva.
function S.ButtonRow(parent, buttons, anchor, y, gap)
    gap = gap or 6
    local n = #buttons
    local w = math.floor(((parent:GetWidth() or 0) - 24 - gap * (n - 1)) / n)
    for i, b in ipairs(buttons) do
        b:SetWidth(w)
        b:ClearAllPoints()
        if i == 1 then
            b:SetPoint("TOPLEFT", anchor or parent, anchor and "BOTTOMLEFT" or "TOPLEFT", anchor and 0 or 12, y or 0)
        else
            b:SetPoint("LEFT", buttons[i - 1], "RIGHT", gap, 0)
        end
    end
    return w
end

-- Tagolt valaszto (egyszerre egy, mint a ping ablak "Ask / Always / Never" sora).
-- items = { { value, label }, ... }. seg:Select(value); seg.onSelect(value) kattintaskor.
-- Blizzard gombokkal (S.Button): a kijelolt elem vilagit (LockHighlight) es feher a felirata.
-- Tartalek lapos gomboknal: BTN_SEL hatter + narancs (ACCENT) szel.
-- Egyforma szeles sor: S.ButtonRow(f, seg.buttons, ...)
function S.Segmented(parent, items, w, h, gap)
    local seg = { buttons = {} }
    w, h, gap = w or 90, h or 18, gap or 3
    local small = h < S.BTN_H
    function seg:Select(value)
        self.value = value
        for _, b in ipairs(self.buttons) do
            local on = b.value == value
            if b.blizz then
                if on then b:LockHighlight() else b:UnlockHighlight() end
                if on then
                    b:SetNormalFontObject(small and "GameFontHighlightSmall" or "GameFontHighlight")
                else
                    b:SetNormalFontObject(small and "GameFontNormalSmall" or "GameFontNormal")
                end
            else
                local c = on and S.BTN_SEL or S.BTN_BG
                b.bg:SetColorTexture(c[1], c[2], c[3], c[4])
                if on then
                    local e = S.BTN_PRIMARY_EDGE
                    b:SetEdgeColor(e[1], e[2], e[3], e[4])
                else
                    b:SetEdgeColor(S.GOLD[1], S.GOLD[2], S.GOLD[3], S.BTN_EDGE_A)
                end
                b.text:SetFontObject(on and "GameFontHighlightSmall" or "GameFontDisableSmall")
            end
        end
    end
    for i, it in ipairs(items) do
        local b = S.Button(parent, it[2], w, h)
        b.value = it[1]
        if i > 1 then b:SetPoint("LEFT", seg.buttons[i - 1], "RIGHT", gap, 0) end
        b:SetScript("OnClick", function(self)
            seg:Select(self.value)
            if seg.onSelect then seg.onSelect(self.value) end
        end)
        seg.buttons[i] = b
    end
    seg.first = seg.buttons[1] -- ezt kell elhelyezni, a tobbi utana jon
    return seg
end

-- Elvalaszto: 1px arany vonal; a hivo helyezi el (TOPLEFT 12 / TOPRIGHT -12)
function S.Divider(parent, alpha)
    local t = parent:CreateTexture(nil, "ARTWORK")
    t:SetHeight(1)
    t:SetColorTexture(S.GOLD[1], S.GOLD[2], S.GOLD[3], alpha or S.DIVIDER_A)
    return t
end

-- Kis piros kor gomb: torles / megszakitas / "ne figyeld tobbet" (16px, sorban 14px)
function S.ClearButton(parent, size)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size or 16, size or 16)
    b:SetNormalTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")
    b:SetHighlightTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Highlight", "ADD")
    b:SetPushedTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Down")
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

---------------------------------------------------------------------------
-- Tooltip (DESIGN.md "Tooltips"): feher cim (az elso sor a jatek nagyobb fejlec betujevel),
-- alatta cimke + ertek sorok: a cimke mindig ugyanaz az arany (NORMAL_FONT_COLOR) balra, az
-- ertek feher jobbra (AddDoubleLine); a csoportok kozt ures sor. Szin csak arra, ami szamit:
-- jo / kesz zold, figyelmeztetes narancs, hiba piros. Mindegyik a GameTooltip-et (vagy a
-- kapott tt-t) irja; a Bags / Buffs addon is ezt hasznalja (_G.QuestFocusNS.Style.Tip).
--   local Tip = NS.Style.Tip
--   local tt = Tip.Begin(self, "ANCHOR_RIGHT", L["Title"])
--   Tip.Row(tt, L["Kills"], 12)               -- arany cimke, feher ertek
--   Tip.Line(tt, L["Quest giver: %s"]:format(n)) -- "cimke: ertek" -> ket oszlop, kulonben Text
--   Tip.Text(tt, L["Long description ..."])  -- arany, tordelt
--   Tip.Gap(tt)
--   Tip.Hints(tt, L["Click: ..."])           -- ures sor + "Click | ..." sorok; utana Tip.Show(tt)
---------------------------------------------------------------------------
local Tip = {}
S.Tip = Tip
Tip.TITLE = { 1, 1, 1 }
Tip.LABEL = { 1, 0.82, 0 }      -- = NORMAL_FONT_COLOR
Tip.VALUE = { 1, 1, 1 }
Tip.DIM = { 0.6, 0.6, 0.6 }     -- kesz / mellekes sor
Tip.GOOD = { 0.2, 1, 0.6 }      -- = HEX.GOOD
Tip.WARN = { 1, 0.6, 0.2 }      -- = HEX.WARN
Tip.BAD = { 1, 0.27, 0.27 }     -- = HEX.BAD
local INDENT = "    "
local MAX_LABEL, MAX_VALUE = 28, 48 -- ennel hosszabb "cimke: ertek" egy tordelt sor marad

local function rgb(c) c = c or Tip.VALUE return c[1], c[2], c[3] end
local function plainLen(s) return #(tostring(s):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "x")) end

-- Kiemelt szoveg: kind = "good" | "warn" | "bad" | "dim" | "label" (szin kod a szoveg korul)
local HI = { good = Tip.GOOD, warn = Tip.WARN, bad = Tip.BAD, dim = Tip.DIM, label = Tip.LABEL }
function Tip.Hi(text, kind)
    local c = HI[kind] or Tip.VALUE
    return ("|cff%02x%02x%02x%s|r"):format(math.floor(c[1] * 255 + 0.5),
        math.floor(c[2] * 255 + 0.5), math.floor(c[3] * 255 + 0.5), tostring(text))
end

-- Cim sor (feher); right: opcionalis jobb oldali ertek (feher). Meglevo tooltip vegere is mehet.
function Tip.Title(tt, title, right, color)
    tt = tt or GameTooltip
    local r, g, b = rgb(color or Tip.TITLE)
    if right and right ~= "" then
        tt:AddDoubleLine(title or "?", right, r, g, b, rgb(Tip.VALUE))
    else
        tt:AddLine(title or "?", r, g, b)
    end
    return tt
end

-- Uj tooltip: SetOwner + uresre + cim
function Tip.Begin(owner, anchor, title, right, color)
    local tt = GameTooltip
    tt:SetOwner(owner, anchor or "ANCHOR_RIGHT")
    tt:ClearLines()
    tt.akHintAt, tt.akGapAt = nil, nil
    return Tip.Title(tt, title, right, color)
end

-- Cimke (arany, bal) + ertek (feher vagy color, jobb). Ertek nelkul csak a cimke.
function Tip.Row(tt, label, value, color, labelColor)
    tt = tt or GameTooltip
    local lr, lg, lb = rgb(labelColor or Tip.LABEL)
    if value == nil or value == "" then
        tt:AddLine(tostring(label), lr, lg, lb)
    else
        local vr, vg, vb = rgb(color)
        tt:AddDoubleLine(tostring(label), tostring(value), lr, lg, lb, vr, vg, vb)
    end
end

-- Tordelt szoveg sor (alap: arany, mint a cimkek). color: Tip.GOOD / WARN / BAD / VALUE / DIM
function Tip.Text(tt, text, color)
    if not text or text == "" then return end
    tt = tt or GameTooltip
    local r, g, b = rgb(color or Tip.LABEL)
    tt:AddLine(text, r, g, b, true)
end

-- Ertek sor egymagaban (feher): lista elem, koordinata. indent: behuzva
function Tip.Value(tt, text, color, indent)
    if not text or text == "" then return end
    tt = tt or GameTooltip
    local r, g, b = rgb(color)
    tt:AddLine((indent and INDENT or "") .. text, r, g, b, true)
end

-- "Cimke: ertek" szoveg: ha rovid, ket oszlop (Row); kulonben tordelt Text. color: az erteke
function Tip.Line(tt, text, color)
    if not text or text == "" then return end
    local p = text:find(": ", 1, true)
    if p and p > 1 then
        local label, value = text:sub(1, p - 1), text:sub(p + 2)
        if value ~= "" and plainLen(label) <= MAX_LABEL and plainLen(value) <= MAX_VALUE
            and not label:find("[%.!?]") then
            Tip.Row(tt, label, value, color)
            return
        end
    end
    Tip.Text(tt, text, color)
end

-- Ures sor a csoportok kozt (a tooltip elejen es egy masik ures sor utan nem)
function Tip.Gap(tt)
    tt = tt or GameTooltip
    local n = tt.NumLines and tt:NumLines() or 1
    if n == 0 then return end
    local name = tt.GetName and tt:GetName()
    local fs = name and _G[name .. "TextLeft" .. n]
    if fs and fs.GetText and fs:GetText() == " " then return end
    local owner = tt.GetOwner and tt:GetOwner()
    if tt.akGapAt == n and tt.akGapOwner == owner then return end
    tt:AddLine(" ")
    tt.akGapAt, tt.akGapOwner = n + 1, owner
end

-- Szekcio cim egy csoport elejen (feher, elotte ures sor; first: az elso csoport, nincs ures sor)
function Tip.Section(tt, text, first)
    tt = tt or GameTooltip
    if not first then Tip.Gap(tt) end
    tt:AddLine(text, rgb(Tip.TITLE))
end

-- Kattintas tippek a vegen: ures sor, aztan "Click | marker ..." sorok. Egy szovegben tobb tipp
-- is lehet " - " (kozepso pont) vagy ". " koze irva; mindegyik kulon sor lesz. Ha kozvetlenul az
-- elozo tipp utan jon (ugyanaz a tooltip), nincs uj ures sor.
function Tip.Hints(tt, ...)
    tt = tt or GameTooltip
    local n, gap = select("#", ...), false
    for i = 1, n do
        local h = select(i, ...)
        if h and h ~= "" then
            if not gap then
                local n0 = tt.NumLines and tt:NumLines()
                if not (n0 and tt.akHintAt == n0 and tt.akHintOwner == (tt.GetOwner and tt:GetOwner())) then Tip.Gap(tt) end
                gap = true
            end
            local parts = {}
            for part in (h:gsub("%.%s+", "\1"):gsub("%s+\194\183%s+", "\1") .. "\1"):gmatch("(.-)\1") do
                if part ~= "" then parts[#parts + 1] = part end
            end
            for _, part in ipairs(parts) do Tip.Line(tt, part) end
        end
    end
    if gap and tt.NumLines then tt.akHintAt, tt.akHintOwner = tt:NumLines(), tt.GetOwner and tt:GetOwner() end
end

function Tip.Show(tt) (tt or GameTooltip):Show() end

-- Egyszeru gomb tooltip: cim + leiras (+ tippek), Show
function Tip.Simple(owner, anchor, title, desc, ...)
    local tt = Tip.Begin(owner, anchor, title)
    Tip.Text(tt, desc)
    Tip.Hints(tt, ...)
    tt:Show()
    return tt
end

-- Ikon gomb (a panel jobb felso ikonsora): 16px, levagott ikon, negyzet hover, tooltip
function S.IconButton(parent, icon, title, desc, onClick, size)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size or 16, size or 16)
    b.tex = b:CreateTexture(nil, "ARTWORK")
    b.tex:SetAllPoints()
    b.tex:SetTexture(icon)
    b.tex:SetTexCoord(S.TEXCOORD[1], S.TEXCOORD[2], S.TEXCOORD[3], S.TEXCOORD[4])
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    if onClick then b:SetScript("OnClick", onClick) end
    b:SetScript("OnEnter", function(self)
        Tip.Simple(self, "ANCHOR_BOTTOMLEFT", type(title) == "function" and title() or title or "",
            type(desc) == "function" and desc() or desc)
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

-- Elozo / kovetkezo nyil (konyv lapozo), 18px. dir: "prev" vagy "next"
-- Lapos 18px gomb (mint a farm szunet / folytatas gombja), benne arany haromszog. Fix meret:
-- nem a spellbook lapozo texturaja (az a sajat kereteben mas-mas meretunek latszott).
-- Tiltva halvany (a gomb maga intezi: OnDisable / OnEnable).
S.ARROW_BTN = 18
function S.ArrowButton(parent, dir)
    local b = S.FlatButton(parent, "", S.ARROW_BTN, S.ARROW_BTN)
    b.arrow = b:CreateTexture(nil, "ARTWORK")
    b.arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
    b.arrow:SetSize(12, 12)
    b.arrow:SetPoint("CENTER", dir == "next" and 1 or -1, 0)
    if dir ~= "next" then b.arrow:SetTexCoord(1, 0, 0, 1) end -- tukrozve: balra mutat
    b.arrow:SetVertexColor(1, 0.82, 0)
    b:SetScript("OnDisable", function(self) self.arrow:SetDesaturated(true); self.arrow:SetAlpha(0.35) end)
    b:SetScript("OnEnable", function(self) self.arrow:SetDesaturated(false); self.arrow:SetAlpha(1) end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

-- Hover a kattinthato soron (HIGHLIGHT reteg: magatol jelenik meg)
function S.RowHighlight(row, color)
    local c = color or S.ROW_HL
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(c[1], c[2], c[3], c[4])
    return hl
end

-- Atmeretezo fogantyu a jobb also sarokban (a viselkedest a hivo adja: OnMouseDown / Up)
function S.ResizeGrip(frame)
    local g = CreateFrame("Button", nil, frame)
    g:SetSize(16, 16)
    g:SetPoint("BOTTOMRIGHT", -4, 4)
    g:SetFrameLevel(frame:GetFrameLevel() + 5)
    g:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    g:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    g:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    g:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return g
end

-- Huzhato ablak, a bal felso sarok mentve QuestFocusDB[key]-be ({ l, t }), kepernyon belul.
-- S.RestorePos(frame, key) betolteskor (QuestFocusDB csak ADDON_LOADED utan van).
function S.Draggable(frame, key)
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local l, t = self:GetLeft(), self:GetTop()
        if l and t and key and QuestFocusDB then
            QuestFocusDB[key] = { l = math.floor(l + 0.5), t = math.floor(t + 0.5) }
            self:ClearAllPoints()
            self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
        end
        if self.SetUserPlaced then pcall(self.SetUserPlaced, self, false) end
    end)
end

function S.RestorePos(frame, key)
    local p = QuestFocusDB and key and QuestFocusDB[key]
    if p and p.l and p.t then
        frame:ClearAllPoints()
        frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p.l, p.t)
        return true
    end
end

-- Vekony arany gorgetosav egy ScrollFrame-re (UI\Panel.lua: NS.AttachScrollBar)
function S.ScrollBar(scrollFrame, onScroll)
    return NS.AttachScrollBar and NS.AttachScrollBar(scrollFrame, onScroll)
end

-- Minimalizalas / visszaallitas gomb egy ablak fejleceben (a quest log ki / be csukas
-- ikonja: "-" = minimalizal, "+" = visszaallit), 16px. Az allapot karakterenkent
-- (NS.CharDB()[key]). onToggle(min): az ablak ujrarendezese. desc: { min = ..., restore = ... }
-- a tooltip leirasa. Visszaadja a gombot; b.Refresh() az ikont allitja az allapothoz.
S.MIN_PLUS = "Interface\\Buttons\\UI-PlusButton-"
S.MIN_MINUS = "Interface\\Buttons\\UI-MinusButton-"
function S.IsMinimized(key)
    local c = NS.CharDB and NS.CharDB()
    return (c and c[key]) and true or false
end
function S.SetMinimized(key, v)
    local c = NS.CharDB and NS.CharDB()
    if c then c[key] = v and true or nil end
end
function S.MinimizeButton(parent, key, onToggle, desc)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(16, 16)
    b:SetHighlightTexture(S.MIN_PLUS .. "Hilight", "ADD")
    b.Refresh = function()
        local base = S.IsMinimized(key) and S.MIN_PLUS or S.MIN_MINUS
        b:SetNormalTexture(base .. "Up")
        b:SetPushedTexture(base .. "Down")
    end
    local L = NS.L
    local function ShowTip(self)
        local m = S.IsMinimized(key)
        Tip.Simple(self, "ANCHOR_BOTTOMLEFT", m and L["Restore"] or L["Minimize"],
            desc and (m and desc.restore or desc.min) or nil)
    end
    b:SetScript("OnClick", function(self)
        local m = not S.IsMinimized(key)
        S.SetMinimized(key, m)
        self.Refresh()
        if onToggle then onToggle(m) end
        if GameTooltip:IsOwned(self) then ShowTip(self) end
    end)
    b:SetScript("OnEnter", ShowTip)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b.Refresh()
    return b
end

-- Kis "box" ablak egy lepesben: hatter + narancs csik + fejlec + X. Visszaadja: frame
function S.Box(name, w, h, headerText, strata)
    local f = CreateFrame("Frame", name, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(w or 250, h or 40)
    f:SetFrameStrata(strata or "MEDIUM")
    f:Hide()
    S.Backdrop(f, "box")
    f.accent = S.Accent(f)
    f.header = S.Header(f, headerText)
    f.close = S.CloseButton(f)
    return f
end
