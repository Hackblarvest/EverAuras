# CurseForge listing

Copy-ready texts for the EverAuras project page. Keep in sync with README.md when features change.

## Basics

| Field | Value |
|---|---|
| Name | EverAuras - A WeakAuras Fork (CurseForge and Wago; the page addresses and the in-game name stay EverAuras) |
| Summary | WeakAuras-style auras for WoW Forever that keep working in combat: buffs, debuffs, DoT timer bars, cooldowns, range and resource checks. |
| Primary category | Buffs & Debuffs |
| More categories | Class, Boss Encounters, Combat |
| License | GNU General Public License version 2 (GPLv2) |
| Source | https://github.com/Hackblarvest/EverAuras |
| Issues | https://github.com/Hackblarvest/EverAuras/issues |
| Community (Discord) | https://discord.gg/HdRNYvKbY |
| Project | https://authors.curseforge.com/#/projects/1710578 (project id 1710578) |
| Project image | `logo/build/preview_256.png` (dark edges suit CurseForge's dark theme; `curseforge_400.png` has white edges) |
| Distribution | Allow distribution to 3rd party (WowUp and similar clients) |
| Comments | Off: questions and bug reports go to Discord and GitHub Issues |
| Donation | Buy Me a Coffee: https://buymeacoffee.com/hackblarvest (also `.github/FUNDING.yml` and the README) |
| File | `EverAuras-<version>.zip` from the GitHub release (four folders at the zip root) |
| Game version | CurseForge's own "WoW Forever" group, version matching the client (1.60.1 for build 1.60.1.70009). Do not pick Retail or Classic: the addon only targets Forever. |

## Description

EverAuras is a WeakAuras-style addon for **World of Warcraft: Forever** that keeps working **in combat**.

Forever runs on the modern engine with its "secret values" system: the moment you enter combat, anywhere (questing, dungeons or raids), aura and cooldown data become unreadable to addons. A plain port of WeakAuras goes blind exactly when you need it. EverAuras hands those displays to the game engine instead, so they keep working.

Since **1.0**, EverAuras is safe for everyday use: the core is stable, and what engine-driven displays cannot do yet is listed in the [README](https://github.com/Hackblarvest/EverAuras#how-it-works).

### What works in combat

- **Buffs** on you, your pet and a friendly target or focus, **debuffs** on an enemy target or focus, and **buffs on a party or raid member** (Specific Unit party1–4, raid1–40), by spell name or spell ID, including **"show when missing"**: an icon for Serpent Sting or Corruption that disappears the moment the debuff lands.
- **Timer bars** for DoTs and buffs, filled by the game itself.
- **Progress Textures** for buff and debuff timers, straight, circular (rings) or part circles (arcs), with your own texture, in combat too.
- **Time left:** an icon that shows only while a DoT or buff has less than X seconds left, or the classic "missing or about to run out" icon for refreshing DoTs, with its countdown and a glow.
- **Conditions on the time left**: turn an icon, bar or ring red and glowing, or a text red, when its DoT or buff has less than X seconds left, in combat too.
- **Textures for procs**: show a texture while your proc or buff is up, or while it is missing.
- **Stop Motion animations and Models** for procs and missing buffs, animating in combat too.
- **Absorb shields**: the official *EverAuras Shield* aura (on wago.io) shows how much Power Word: Shield, Sacrifice, Ice Barrier, a ward or Mana Shield still takes, as a curve of segments or a ring, in combat too.
- **Texts**: "NO DEMON SKIN!" while a buff is missing, "Corruption: 12 s" while a DoT runs, the stacks with other words ("x%s") and time and stacks in one text ("%p (%s)"), also on icons and bars, and the time in WeakAuras' own *Time Format* ("4" without the "s", "2.4" below a threshold), in combat too.
- **Icons that are always there and change with their aura**: Slice and Dice grey and faint while it is down, bright while it is up, red and glowing for its last 3 seconds (*Show On: Always* with conditions on *Aura(s) Found*, *Stacks* or *Remaining Duration*), in combat too.
- **Stack Count**: show an aura only at 3+ stacks (or at most, or exactly, N), **refresh icons** that show while a debuff is missing or has fewer than N stacks (Sunder Armor), and **conditions on stacks**: change its colour, glow, text or alpha by the stack count, in combat too.
- **Several auras at once**: one icon while all your DoTs are on the target, or a warning while one is up and another is not, in combat too.
- **Dynamic Groups** that close up in combat: a DoT row with no hole where a DoT is missing (also your buffs and your target's DoTs in one row), growing left, right, up, down or from the centre, or **sorted by the time left** (icons or timer bars), with **conditions on the time left** per icon (e.g. red and glowing below 4 s, also with a countdown on the icons).
- **Party and raid auras for healers**: "someone in the party (or the raid) lacks Fortitude", "someone has my Renew", or, with **Auto-Clone** in a Dynamic Group set to *Group by Frame: Unit Frames*, an icon at each member's party or raid frame: Renew with its swipe and countdown on whoever has it, Fortitude at whoever lacks it (both with a sound per member), or one for everyone, greyed where the buff is missing; in combat too.
- **WeakAuras' border** on these icons and timer bars, shown only with them, also in packed and sorted Dynamic Groups, and coloured by conditions on stacks or the time left outside sorted groups (not yet on refresh, time-left and "someone lacks Fortitude" icons).
- **Animated glows** (Button, Pixel, Autocast, Proc) on these icons, textures and bars, set on the display or by conditions on stacks or the time left, shown only while they are, also in combat, including a glow that starts when an aura has X seconds left.
- **Start and Finish animations**: an icon or texture grows, slides or fades in (a text without the time or stacks slides or fades) when your DoT or buff lands, and a "buff missing" warning fades out as you put the buff back on, in combat too (auras with a duration). In a group sorted by the time left, each icon comes in at its place that way (all the group's icons need the same Start; not yet with conditions on the time left such as red and glowing, or with time and stacks in one text). Main animations such as Pulse play too, without rotation and colour (in a Dynamic Group that closes up only their fade is seen, in one sorted by the time left nothing of them).
- **Debuffs on you** such as Weakened Soul or Forbearance: Blizzard does not let addons pick a debuff on you by its spell, so tick *Match debuffs on you by their properties*, and the display goes by its duration and type.
- **Crowd control on you**: the *Crowd Controlled* trigger shows while you are stunned, feared, rooted, silenced or otherwise crowd controlled, with the game's text ("Stunned", "Rooted" ...), the spell's icon and the time left, in combat too. It shows for every kind alike: the game does not tell addons which kind it is, so a display set to a *Specific Type* does not show while you are crowd controlled.
- **Auras by dispel type**: "a poison on me", "a Magic debuff on me", "a Magic buff on my target" for Purge, with the aura's own icon and countdown.
- **Sounds that play when the aura comes or goes**, in combat too, from the first time (EverAuras ships the game's own spell lists per dispel type).
- **Range check**: only show an aura while your spell can reach the target (for example Serpent Sting's 8–35 yards).
- **Cooldowns** with swipe and timer text, icons that grey out while their spell is on cooldown, the global cooldown, and **spell usable** triggers, including reactive abilities such as Overpower or Mongoose Bite.
- **Casts** of your target, focus or a boss, with name, icon and progress (shown, but not checked: see below).
- **Health, mana, rage, focus and energy in filters and conditions**: "LOW HEALTH" below 35%, an icon while your target is below 20%, a "LOW MANA" text, an icon that is grey until you have the rage for it, in combat too. The game keeps these amounts secret from addons, so EverAuras lets the game do the comparing.
- **Resource bars** (mana, rage, energy) with **hide when full** and **colour below a threshold**.
- A **Five Second Rule** timer for mana users.
- **Spell ranks**: auras set up by name follow your ranks as you level.
- **Up to date with M33kAuras**: Talent, Game Mode (PvE, PvP, RP, Hardcore), PvP Flagged and On Taxi loads, the Talent Known trigger, Character Stats (shown, but not checked: see below), an encounter browser for Forever's dungeons and raids, and a list of the auras and cooldowns Blizzard keeps readable in combat.
- **Imports**: WeakAuras and M33kAuras export strings import as usual, and **ForeverAuras strings import too** (their aura trigger, groups and class loads are translated to EverAuras' own); texture paths from WeakAuras and its forks are pointed at EverAuras' own copy, and custom code that uses old API names (GetItemInfo, GetSpellInfo ...) works on Forever too.

### What no addon can do on Forever

Some values stay secret from every addon. EverAuras can show most of them, but no addon can check them: which spell another unit is casting and whether it can be interrupted, and, in combat, how long your own cooldowns have left and your stats. In dungeons and raids that goes for the names of creatures too. Custom code that compares such a value, or health or mana, cannot work either (use WeakAuras' own filters and conditions for those); EverAuras tells you which aura it is, instead of flooding BugSack. The README lists [these values](https://github.com/Hackblarvest/EverAuras#shown-but-not-checked) and [the displays the game cannot draw](https://github.com/Hackblarvest/EverAuras#what-the-engine-does-not-draw).

### Getting started

Type `/ea` in game (also `/everauras` or `/wa`). `/ea blind` lists your displays that are blind in combat, and why: a good first step after importing a pack. In the options these have a yellow triangle, and the Display tab says what works in combat and what to do instead. After a game patch, `/ea check` tells you whether everything EverAuras needs from the game is still there. Questions, bug reports and aura sharing on the [EverAuras Discord](https://discord.gg/HdRNYvKbY).

### Credits

Built on [WeakAuras 2](https://github.com/WeakAuras/WeakAuras2) and [M33kAuras](https://github.com/m33shoq/M33kAuras). Open source under GPL-2.0: [source on GitHub](https://github.com/Hackblarvest/EverAuras).

EverAuras is free and stays free. If you would like to say thanks, you can [buy me a coffee](https://buymeacoffee.com/hackblarvest).

## Release type

CurseForge distinguishes Release, Beta and Alpha files. The CurseForge app installs Release files by default, and Beta or Alpha files only for users who opted in. EverAuras uploads every version as **Release**, also while the version carries `-alpha` or `-beta`, so everyone gets the update.
