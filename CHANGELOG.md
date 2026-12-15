# Changelog

All notable changes to Adventurer's Kit (formerly QuestFocus). The same notes are in game:
Options > Release notes, or `/ak notes`. Generated from `AdventurersKit/UI/ReleaseNotes.lua`.

## 0.12.0 (2026-12-15)

- Farm session: pause and stop buttons, and an automatic pause when you log out. The summary is now a resizable window with totals and per hour values, kills per mob, pull sizes and net profit (selling on the AH or to a vendor).
- Farm session: a new AKPull macro pings the next group of the mobs you are farming. Drag it to an action bar; /ak farm ping 2-8 sets the smallest group size, /ak farm ping off turns it off.
- Consumables: pick your flasks, elixirs, scrolls and food in Options > Buffs, or with the + at the end of the row in the buff reminder. The row shows what is missing, uses it with a click and protects you from using one again too early. A farm session counts what you used and its cost.
- Buff reminder: finds any XP food in your bags and recognizes its Well Fed buff. Paladins: only your own Blessing counts, and protection gets a Righteous Fury reminder. Buffs you added are listed in Options.
- Quest panel: a minimize button, arrows that stay in place, and the next quest is focused after a turn-in. Accepting a quest no longer changes your focus.
- Marker and travel: a nearby turn-in or objective comes before a far one. Crates and other quest objects on the ground are learned as you loot them. Open a flight master's map once and the addon can tell you when to fly, with the arrow on the flight master.
- AKit macro: in nameplate mode it also finds quest mobs that are too far away for a nameplate, or when the close ones are taken.
- City list: a minimize button, and vendors Questie doesn't know are remembered once you have targeted or visited them.
- Dungeon list: Scarlet Monastery, Dire Maul, Stratholme and Blackrock Spire are listed by wing.
- Bags: with the bank open, move quest items or a whole equipment set to the bank and back in one click. Clicking a quest item highlights it in the bank too, and you get a reminder when a quest needs an item you left there.
- Look and settings: standard WoW buttons and one tooltip style everywhere. Zone focus is now saved per character.
- Removed: dungeon prep (with the entrance marker, the boss order list and the quest share popup) and the estimated length of quests in the nearby popup and the route. They were not reliable enough. Time left and pace for the focused quest stay.
- Fixed: Lua errors from hidden player names, for example in battlegrounds, and the quest log jumping back to the list when you clicked a quest with the map open.

## 0.11.1 (2026-11-21)

- Options > Debug: an Enable all button before Copy all turns on the log of every section (when all are on, it reads Disable all and turns them off). Same as /ak debug all on | off.
- The Bags and Buffs modules have their own icons in the addon list: the compass with a bag or a glowing up arrow in the corner.
- AKit macro: a quest mob that is already your target (alive, not tapped) is always pinged, even when it is behind you or off screen and its nameplate is not visible.

## 0.11.0 (2026-11-19)

- Options > Debug: a section for each feature with a snapshot of what it sees, an optional log of its decisions, and Copy debug / Copy all for bug reports (/ak debug, /ak copy).
- AKit macro pings are simpler: pressing the button pings your target, turn-in and other friendly or neutral NPCs too. No ping when every nearby quest mob is tapped; attack pings stay out of combat only.

## 0.10.0 (2026-11-19)

- First public beta of Adventurer's Kit for WoW: Forever. Please report bugs with /ak copy all (paste the text into a CurseForge comment or a GitHub issue).
- Quest focus and targeting: a quest panel with objectives, progress, time left and kill pace; the AKit macro targets a living, untapped quest mob with one key, also for quests nearby.
- Markers and route: an arrow (built-in or TomTom) to the nearest spot; your quests in nearest-next order, the next zone and travel time with boats, zeppelins, the tram and the Hearthstone.
- Towns: a city list with quests to pick up, errands (repair, ammo, XP food, full bags) and directions to the bank, auction house, flight master, inn and trainers.
- Dungeons: the dungeons for your level, WoW: Forever's own included, with a quest checklist, the entrance on the map and objectives in boss order inside.
- Modules: a buff reminder, a quest item list next to your bags, a farm session (XP and gold per hour, time to level) and a Quest items tab at the auction house.
- Earlier 0.x versions were development builds and are not listed here.
