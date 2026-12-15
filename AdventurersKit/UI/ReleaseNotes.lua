-- Adventurer's Kit: release notes (Options > Release notes, /ak notes) es a bejelentkezo sor.
-- Uj verzional: a .toc fajlokban a Version, es egy uj blokk a NOTES tetejere.
local ADDON_NAME, NS = ...
local L = NS.L

-- A legfelso bejegyzes a kovetkezo kiadas. Csak jatekosnak szolo valtozasok, a felhasznalo jovahagyasaval;
-- a kiadas elotti 0.x fejlesztoi verziok nem szerepelnek (az elso nyilvanos: 0.10.0 beta).
local NOTES = {
    { version = "0.12.0", date = "2026-12-15", items = {
        "Farm session: pause and stop buttons, and an automatic pause when you log out. The summary is now a resizable "
            .. "window with totals and per hour values, kills per mob, pull sizes and net profit (selling on the AH or "
            .. "to a vendor).",
        "Farm session: a new AKPull macro pings the next group of the mobs you are farming. Drag it to an action bar; "
            .. "/ak farm ping 2-8 sets the smallest group size, /ak farm ping off turns it off.",
        "Consumables: pick your flasks, elixirs, scrolls and food in Options > Buffs, or with the + at the end of the "
            .. "row in the buff reminder. The row shows what is missing, uses it with a click and protects you from "
            .. "using one again too early. A farm session counts what you used and its cost.",
        "Buff reminder: finds any XP food in your bags and recognizes its Well Fed buff. Paladins: only your own "
            .. "Blessing counts, and protection gets a Righteous Fury reminder. Buffs you added are listed in Options.",
        "Quest panel: a minimize button, arrows that stay in place, and the next quest is focused after a turn-in. "
            .. "Accepting a quest no longer changes your focus.",
        "Marker and travel: a nearby turn-in or objective comes before a far one. Crates and other quest objects on the "
            .. "ground are learned as you loot them. Open a flight master's map once and the addon can tell you when to "
            .. "fly, with the arrow on the flight master.",
        "AKit macro: in nameplate mode it also finds quest mobs that are too far away for a nameplate, or when the close "
            .. "ones are taken.",
        "City list: a minimize button, and vendors Questie doesn't know are remembered once you have targeted or "
            .. "visited them.",
        "Dungeon list: Scarlet Monastery, Dire Maul, Stratholme and Blackrock Spire are listed by wing.",
        "Bags: with the bank open, move quest items or a whole equipment set to the bank and back in one click. Clicking "
            .. "a quest item highlights it in the bank too, and you get a reminder when a quest needs an item you left "
            .. "there.",
        "Look and settings: standard WoW buttons and one tooltip style everywhere. Zone focus is now saved per character.",
        "Removed: dungeon prep (with the entrance marker, the boss order list and the quest share popup) and the "
            .. "estimated length of quests in the nearby popup and the route. They were not reliable enough. Time left "
            .. "and pace for the focused quest stay.",
        "Fixed: Lua errors from hidden player names, for example in battlegrounds, and the quest log jumping back to the "
            .. "list when you clicked a quest with the map open.",
    } },
    { version = "0.11.1", date = "2026-11-21", items = {
        "Options > Debug: an Enable all button before Copy all turns on the log of every section (when all are on, "
            .. "it reads Disable all and turns them off). Same as /ak debug all on | off.",
        "The Bags and Buffs modules have their own icons in the addon list: the compass with a bag or a glowing "
            .. "up arrow in the corner.",
        "AKit macro: a quest mob that is already your target (alive, not tapped) is always pinged, even when it is "
            .. "behind you or off screen and its nameplate is not visible.",
    } },
    { version = "0.11.0", date = "2026-11-19", items = {
        "Options > Debug: a section for each feature with a snapshot of what it sees, an optional log of its "
            .. "decisions, and Copy debug / Copy all for bug reports (/ak debug, /ak copy).",
        "AKit macro pings are simpler: pressing the button pings your target, turn-in and other friendly or neutral "
            .. "NPCs too. No ping when every nearby quest mob is tapped; attack pings stay out of combat only.",
    } },
    { version = "0.10.0", date = "2026-11-19", items = {
        "First public beta of Adventurer's Kit for WoW: Forever. Please report bugs with /ak copy all (paste the text "
            .. "into a CurseForge comment or a GitHub issue).",
        "Quest focus and targeting: a quest panel with objectives, progress, time left and kill pace; the AKit macro "
            .. "targets a living, untapped quest mob with one key, also for quests nearby.",
        "Markers and route: an arrow (built-in or TomTom) to the nearest spot; your quests in nearest-next order, the "
            .. "next zone and travel time with boats, zeppelins, the tram and the Hearthstone.",
        "Towns: a city list with quests to pick up, errands (repair, ammo, XP food, full bags) and directions to the "
            .. "bank, auction house, flight master, inn and trainers.",
        "Dungeons: the dungeons for your level, WoW: Forever's own included, with a quest checklist, the entrance on "
            .. "the map and objectives in boss order inside.",
        "Modules: a buff reminder, a quest item list next to your bags, a farm session (XP and gold per hour, time to "
            .. "level) and a Quest items tab at the auction house.",
        "Earlier 0.x versions were development builds and are not listed here.",
    } },
}
NS.RELEASE_NOTES = NOTES

local function Version()
    local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    return get and get(ADDON_NAME, "Version") or NOTES[1].version
end
NS.Version = Version

-- Options ful (Debug ele)
local page = NS.AddOptionsTab(L["Release notes"], 80)
local fl = NS.OptFlow(page)
fl:Text((L["Installed: |cffffffff%s|r (alpha test). Bugs and ideas: /qf copy on the Debug tab helps."]):format(Version()), 2)
for _, rel in ipairs(NOTES) do
    fl:Header(("%s  |cff808080%s|r"):format(rel.version, rel.date))
    for _, item in ipairs(rel.items) do
        local fs = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        fs:SetJustifyH("LEFT")
        fs:SetWidth(410)
        fs:SetText("- " .. item)
        fl:Place(fs, 10, 4)
    end
end

NS.OpenReleaseNotes = function() NS.OpenOptionsTab(L["Release notes"]) end

-- Bejelentkezes: egy sor (akkor is, ha a chat uzenetek ki vannak kapcsolva).
-- Frissites utan az uj verzio elso pontja is.
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
    C_Timer.After(3, function()
        local v = Version()
        local quiet = QuestFocusDB.quietChat and L[" (chat messages off)"] or ""
        if QuestFocusDB.lastVersion ~= v then
            local first = NOTES[1].version == v and NOTES[1].items[1] or nil
            NS.PrintAlways(L["v%s alpha loaded%s. |cffffff00New:|r %s |cff808080(/qf notes)|r"], v, quiet,
                first or L["see /qf notes"])
            QuestFocusDB.lastVersion = v
        else
            NS.PrintAlways(L["v%s alpha loaded%s. |cff808080/qf options|r"], v, quiet)
        end
    end)
end)
