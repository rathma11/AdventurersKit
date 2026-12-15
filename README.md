# Adventurer's Kit

**A questing kit for WoW: Forever, built on Questie.** One key targets the mobs your quests need, a
marker points the way, and a route plans the next quests, zones and boat rides for you. Around the
questing it handles the errands: what to do in town, which buff ran out,
which quest item is in your bags, and how well a farming spot pays.

> Game flavor: **WoW: Forever** (client 1.60.1, Interface 16001). Requires **Questie**.

<!-- Screenshots: add them on CurseForge under Images (quest panel, AKit macro target, city list,
     dungeon list, buff reminder, farm session). -->

## Features

### Quest focus and targeting
- **Quest panel:** the focused quest with its objectives, time left and pace, the other quests nearby and your route. After a turn-in the next quest is focused for you, and the panel can be minimized.
- **AKit macro:** one key targets a living quest mob of your objectives (and of quests nearby), and keeps a living enemy you clicked.
- **Nameplate mode:** with enemy nameplates on, the macro picks a quest mob nobody has tapped, and still finds mobs by name when they are too far away for a nameplate.
- **Zone focus:** only the current zone's quests in the tracker (`/ak zone`), saved per character.

### Markers, route and travel
- **Markers:** the built-in arrow or a TomTom waypoint to the nearest spot of the current objective; a nearby turn-in or objective comes before a far one, and empty spawn points are skipped for 5 minutes.
- **Quest objects on the ground:** crates and similar objects are learned as you loot them, and the arrow leads to the nearest one you haven't looted yet.
- **◀ ▶ stepping** through the route, with skip rules for quests you want to leave for later.
- **Route and next zone:** your quests in nearest-next order, and where to go next ("Hearth back" when that is fastest).
- **Travel planning** with boats, zeppelins, the tram, the Hearthstone and flight paths, including WoW: Forever's own routes. Open a flight master's map once, and the addon tells you when flying is faster and points to the flight master.

### Pace, escorts and pickups
- **Pace:** your kill pace is learned (per group size) and gives the focused quest a time-left estimate.
- **Escort quests:** the escort's health and destination, and the macro targets whatever attacks it.
- **Quest nearby popup:** a quest you can pick up close by, with its distance.

### Towns and dungeons
- **City list:** quests to pick up in town (XP, chain step, dungeon tags), errands (repair, ammo, XP food, full bags, quest items left in the bank) and directions to the bank, auction house, flight master, inn, trainers. It remembers vendors Questie doesn't know.
- **Dungeon list:** the dungeons for your level (WoW: Forever's own dungeons included, multi-wing dungeons split by wing) with their quests.

### Modules
- **Buffs:** reminder for sleeping bag, XP food (any XP food in your bags), weapon enchants (stones, oils, poisons, imbues), class buffs, tracking and buffs you add yourself; bag space, repair and "vendor nearby" warnings.
- **Consumables:** pick your flasks, elixirs, scrolls and food in Options > Buffs. The buff reminder shows what is missing, uses it with a click and protects you from using one again too early.
- **Bags:** quest item list next to the bags (Bagnon highlight), use buttons with a key binding, `/ak junk` for leftovers.
- **Bank:** with the bank open, move quest items or a whole equipment set to the bank and back in one click, and get a reminder when a quest needs an item you left there.
- **Farm session:** time, XP per hour and ETA to level (rested XP counted), kills, gold and item value (AH price when available), with pause and stop buttons and an automatic pause when you log out. The summary shows totals and per hour values, kills per mob, pull sizes, consumable costs and net profit.
- **AKPull macro:** during a farm session, one key pings the next group of the mobs you are farming.
- **Auction house:** a Quest items tab with the items your quests still need and their cheapest price.

### Settings
- Per-character settings, profile export / import as text, and `/ak selftest`.

## Commands

| Command | What it does |
|---|---|
| `/ak` | show / hide the quest panel |
| `/ak options` | settings |
| `/ak next \| all \| mark \| unmark \| clear` | objectives, marker and focus |
| `/ak ping` | ping mode (ask / always / never) |
| `/ak zone` | zone focus on / off |
| `/ak city` | city list |
| `/ak dungeon` | dungeon list |
| `/ak farm [stop \| pause \| resume \| reset]` | farm session |
| `/ak farm ping [on \| off \| 2-8]` | AKPull macro, smallest group size |
| `/ak bags \| junk` | quest item list, destroy leftover quest items |
| `/ak export \| import` | share settings |
| `/ak notes` | release notes |
| `/ak selftest` | self test |
| `/ak debug [section [on \| off]]` | debug snapshot in chat; a section's log on / off |
| `/ak copy [section \| all]` | debug text to copy for a bug report |

`/qf` works as an alias of `/ak`.

## Getting started
1. Install **Questie** and Adventurer's Kit (three folders: `AdventurersKit`, `AdventurersKit_Bags`, `AdventurersKit_Buffs`). The Bags and Buffs modules are optional.
2. In game, open the quest log and click a quest. This creates the **AKit** macro.
3. Type `/macro`, find **AKit** under General Macros and drag it to an action bar. Press it to target your quest mobs.
4. For farming, start a farm session. This creates the **AKPull** macro, which you can drag to an action bar the same way.

## Requirements
- **Required:** [Questie](https://www.curseforge.com/wow/addons/questie) (the quest database).
- **Optional:** TomTom (arrow), Bagnon (bag highlight), Auctionator / TradeSkillMaster / Auctioneer (AH prices), DungeonJournal (opens a dungeon or quest there on click).

## Credits and original projects
Adventurer's Kit is free software under the **GNU GPL v3** (or later), see `LICENSE.md`.
It uses data from these original projects (thank you!):

- **Questie** (GPL-3.0, the Questie team): the quest, NPC, object and item database at runtime.
  [Questie on CurseForge](https://www.curseforge.com/wow/addons/questie) · [Questie on GitHub](https://github.com/Questie/Questie)
- **DungeonJournal** by Exehn: dungeon bosses, WoW: Forever's own dungeon quests and the dungeon wings.
  [DungeonJournal on CurseForge](https://www.curseforge.com/wow/addons/dungeonmanager)
- **OpenMap** (MIT, OpenMap contributors): boat, zeppelin and tram port positions.
  [OpenMap on CurseForge](https://www.curseforge.com/projects/1735937) · [OpenMap on GitHub](https://github.com/openmap-world/openmap)

Full details: `AdventurersKit/CREDITS.txt`.
World of Warcraft is a trademark of Blizzard Entertainment, Inc.

Download: [CurseForge](https://www.curseforge.com/projects/1816789). Source and issues: [GitHub](https://github.com/rathma11/AdventurersKit).
Changes per version: [CHANGELOG.md](CHANGELOG.md).
