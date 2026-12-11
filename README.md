# EverAuras

**WeakAuras-lineage auras for World of Warcraft: Forever — working in combat.**

EverAuras is a fork of [M33kAuras](https://github.com/m33shoq/M33kAuras) (itself a fork of
[WeakAuras 2](https://github.com/WeakAuras/WeakAuras2)), rebuilt for the *World of Warcraft: Forever*
client. Forever runs on the mainline (retail) engine and inherits the 12.1 "secret values" system,
which makes ordinary aura and cooldown data unreadable to addons the moment you enter combat,
anywhere: questing, dungeons or raids. Ported-as-is, WeakAuras is blind exactly when you need it.

EverAuras is not blind. It never reads the secret data; it hands the display to the game engine
and lets the client draw it.

> **Status:** 1.2.1, built on M33kAuras `fd03b21` (release 5.20.7-rg4-m99), for WoW: Forever 1.60.1
> (interface 16001). Safe for everyday use: the core is stable, and what engine-driven displays cannot do
> yet is listed under [How it works](#how-it-works). Blizzard patches can still break things: after a
> patch, `/ea check` tells you whether everything EverAuras needs from the game is still there. Please
> report what you find on [Discord](https://discord.gg/HdRNYvKbY) or in the
> [issues](https://github.com/Hackblarvest/EverAuras/issues).

## What works in combat

| Display | How |
|---|---|
| **Your own auras** on player / target / focus / pet, and your buffs on a group member (*Specific Unit* party1–4, raid1–40; debuffs there by *Debuff Type* only), by spell **name** (every rank you know, re-resolved as you level) or exact spell ID — *show when present*, *show when missing*, or both | The engine draws them through Blizzard's `CustomAuraContainerTemplate`. "Missing" is rendered by geometry the engine controls, so the icon genuinely disappears while the aura is up. |
| **Time left** — an icon that shows only while the aura has less (or more) than X seconds left (*Remaining Time* on *Show On: Aura(s) Found*), and the classic **"missing or about to run out"** icon (a *Missing* trigger plus *Found* + *Remaining Time* triggers, *Required for Activation: Any Triggers*) | The icon is engine-drawn text whose colour comes from a curve over the remaining time. The game evaluates the curve; the addon never reads the time. |
| **Other triggers next to an aura trigger** — e.g. *in combat*, *target attackable*, *talent known* | The engine draws the aura part; WeakAuras evaluates the other triggers itself, which works for plain data (health and power amounts stay secret). |
| **Several auras at once** — a display with two or more Aura triggers and *Required for Activation: All Triggers* shows only while all of them match, *Aura(s) Found* or *Missing*, on one unit or several: an icon while your Bane of Agony, Corruption, Siphon Life and Curse of the Elements are all on the target, a warning while Corruption is up and Curse of the Elements is not, your buff together with a debuff on your target | The engine draws one of the auras, the one *Dynamic Information* names (by default the first Aura trigger's), inside a frame that hides everything outside it. That frame hangs on a chain of invisible aura containers, one for each other trigger, which the game makes thousands of pixels longer while that trigger's aura is up, so it lies on the display only while all of them match. The addon never learns which aura is up. |
| **Manual Icon** (*Icon Source*) on engine-driven icons and Progress Bars: your own picture instead of the aura's (not in a Dynamic Group sorted by the time left) | The aura button lets go of its icon texture, which keeps the picture it is given and still shows and hides with the button. |
| **Animated glow** on engine-driven icons, textures and bars — Button Glow, Pixel Glow, Autocast Shine and Proc Glow, with your colours and settings — shown only while the display is (aura present, missing, or running out; a bar keeps the glow's anchor area) | The glow runs inside a frame whose width the engine controls from the aura, so it is clipped away exactly when the icon is. Everything is created inside that frame, because Blizzard refuses to move frames into it, and everything moves by animation (Path, FlipBook), because the game refuses to let addon code re-position anything anchored to its aura frames while an aura is shown. For the last X seconds of an aura, a clip anchored to the fill edge of a bar the game sizes by the remaining time opens exactly when X seconds are left. A display with a missing and a time-left part chooses where the glow goes. |
| **Start and Finish animations** on engine-driven Icons, Textures and plain Texts, *Preset* or custom (fade, slide, zoom): *Start* on a *Show On: Aura(s) Found* display when the aura is put on (also on each icon of a Dynamic Group sorted by the time left, when all its children have the same *Start*), *Finish* on an *Aura(s) Missing* display when the aura is put on and the display goes; *Main* animations as in WeakAuras (not in a Dynamic Group sorted by the time left, where the game draws the row) | An aura button plays the animation groups handed to it (`AddAuraShownAnimation`) each time it goes from hidden to shown, also in combat: a slot of ours on a Found display's aura shows when the aura comes, and so does a Missing display's group button, which is when that display goes. The game also redraws every aura button at combat start and end and on loot, so each animation plays on a copy of the display in a clip that is open only during the first seconds after the aura was put on: an invisible duration text counts the aura's elapsed time, formatted wide below that and narrow after, and the clip hangs on its end. Later redraws replay out of sight; after a *Start* the display's own drawing takes over. In a group sorted by the time left, the *Start* plays on a copy row: one more aura group of the same auras, sorted the same way on the same spot in front of the row, whose frames each hold such a copy (icon, swipe, border and a lone `%s`) with the *Start* handed to the game, one for all frames (a frame cannot tell whose aura it shows, so all children need the same). The row's own frames stay shut for those first seconds behind the same kind of gate on their own duration text, so a `%p` text goes on a text twin, as with conditions on the time left (below). *Main* stays WeakAuras' own: it moves WeakAuras' display, on which the engine's drawing hangs. |
| **WeakAuras' border on icons**: on *Show On: Aura(s) Found* icons (also packed or sorted in a Dynamic Group) and *Aura(s) Missing* icons, on looks of conditions, group copies and the *Start* and *Finish* animations' copies, with your edge, size, offset, colour and *Force pixel perfect scale*; conditions on stacks or the time left may change its colour (not in a group sorted by the time left) | WeakAuras' border is a frame on WeakAuras' display, which stays shown while the engine decides what is drawn: it framed an empty spot while the icon was gone, and could not follow a packed or sorted row. The engine draws it inside the aura button instead (on a Missing icon, in the Missing clip), in WeakAuras' edge file and backdrop pieces, so it shows and hides with the icon. *Show On: Always* icons keep WeakAuras' own border, as their icon is always there. Refresh icons, a group trigger's icon at the display's own place for someone who lacks the aura, and icons whose border a condition WeakAuras applies itself changes (outside packed and sorted rows; on a group trigger's display only at the display's own place, never on unit frames) keep WeakAuras' own too, which also shows while the icon is gone. An icon shown only for the time left and the "missing or about to run out" icon have no border, nor has an icon with a glow for its last seconds whose border such a condition changes (see What is lost, below). |
| **WeakAuras' border on Progress Bars**, on the part its *Border Anchor* names: *Full Bar*, *Background* (the bar beside the icon), *Icon*, or *Foreground*, which follows the fill as the aura runs out; also packed or sorted in a Dynamic Group and on looks of conditions, with your edge, size, offset, colour and *Force pixel perfect scale*; conditions on stacks or the time left may change its colour (not in a group sorted by the time left) | As on icons: WeakAuras' border framed an empty spot while the bar was gone, and could not follow a packed or sorted row. The engine draws it inside the bar's aura button, in WeakAuras' edge file and backdrop pieces, on the button (*Full Bar*), its bar, its icon or the bar's fill, so it shows and hides with the bar, just above the bar's texts. On *Foreground* the game moves the border with the fill; its edges keep the repeats of a full bar as it shrinks (no difference for an edge of one colour, WeakAuras' default). A border on another sub-element's area (a Tick's, the only other area WeakAuras offers) stays WeakAuras' own, as the Tick does; one on the *Icon* of a bar whose icon is off frames nothing, in WeakAuras too. |
| **Cooldown icons** with swipe and countdown, **progress bars** (with WeakAuras' bar gradient), and `%p` remaining-time text | Duration objects: the engine formats and animates values the addon cannot read. |
| **Texts** for warnings and timers — "NO DEMON SKIN!" while a buff is missing, "Corruption: 12 s" while a DoT runs — plain text, `%p`, `%t`, `%s`, `%n`, also with other words and in WeakAuras' *Time Format* ("4" without the "s", tenths below a threshold, "1:05"), and time and stacks in one text (`%p (%s)`, also as a sub-text of icons, bars and textures) | WeakAuras' text is hidden and drawn again on the engine's aura button (Found) or in the Missing clip, in its font, size, outline, colour and width. So is a sub-text without the aura's values (words, a raid marker, `%n` / `%i` of the one tracked spell): it is drawn in the part that shows the display (the aura button, the Missing clip, a slot of its own on an icon shown while the aura runs out, the animations' copies), so it shows and hides with the display. On a bar, texture or progress texture the first lone `%n` is the game's name text while the aura is present; where the aura is absent, and for any further one, it is drawn as such a sub-text. A rotated one, one changed by a condition that WeakAuras applies itself, one the display's custom code may write, one moved more than 150 px by its *X Offset* or *Y Offset*, one with a colour code, an atlas, a line break, `{ }` or `%` on an icon shown while the aura runs out, and every one on a group trigger's display stay WeakAuras' own (see What is lost, below). Time inside other words is the engine's duration text with a format string ("Corruption: {}"); WeakAuras' *Time Format* becomes a rule formatter the game applies to the time (blank at 0, tenths below the threshold, whole seconds rounded up, minutes and seconds past a minute); stacks inside other words a rule formatter. A Missing text's clip is sized by the engine's own measure of the text. Time and stacks in one text are two of the button's texts side by side: the duration text with the time and the words on its outer side, the stack count with the rest. The piece on the anchored side takes WeakAuras' point and the other hangs by one point on its end, so it follows as the game rewrites the first. Left and right anchored texts sit exactly; a centred one hangs the time by its own point, shifted by half an estimate of the stacks' width (the mean of the stacks' words without a number and with '3', measured on a hidden text of ours, as the game's own text widths are secret). |
| **Textures** for procs and missing buffs (*Show On: Aura(s) Found* or *Missing*), with your texture, colour, rotation and mirror | Icons without a timer: a copy of the texture on the engine's aura button (Found) or in the Missing clip. The copy takes WeakAuras' own texture coordinates, so rotation and mirror match. |
| **Stop Motion** animations for procs and missing buffs (*Found* or *Missing*), Loop or Bounce, with your sheet, frame rate, colours and background | WeakAuras steps through the sheet from a script, and scripts never run inside the engine's aura buttons. The game's own FlipBook animation plays the same sheet (rows, columns, frames as WeakAuras reads them) on the button or in the Missing clip. Once and Progress need a start the game does not give addons. |
| **Models** (*Found* or *Missing*), a model file or display ID with your position or transform, rotation, zoom and animation | WeakAuras' model is hidden and a PlayerModel of ours, set up the same way, lives on the engine's aura button (Found) or in the Missing clip, hung on the clip's edges. A unit's model follows its unit through events, which cannot run there, so it stays with WeakAuras. |
| **Progress Textures** for aura timers, straight, circular and part circles (*Start / End Angle*), in all four directions, with your texture, colours, crop, rotation and background | Straight: a clip anchored to the fill of an invisible bar the engine fills by the aura's duration reveals a copy of the texture with WeakAuras' own texture coordinates. Circular: the game's cooldown swipe drawn with the texture where its clockwise edge matches WeakAuras' direction; otherwise, and for part circles, the arc is cut into small pieces (about 1.5 px of arc each), each in its own clip anchored past the fill edge of the same bar laid out very wide, so the pieces show and hide one by one as the aura runs out. Each piece is WeakAuras' own wedge. |
| **Stack Count and conditions on stacks**: show a display only at N stacks or more, at most N or exactly N (the Aura trigger's *Stack Count*), and change its look by the stacks (*Conditions* on *Stacks*: colours, desaturate, glow, text colour and size, alpha); and the **refresh icon**: an *Aura(s) Missing* trigger plus an *Aura(s) Found* trigger with a *Stack Count* (or conditions on stacks) on the same aura, *Required for Activation: Any Triggers*, shown while the aura is absent or its stacks match (e.g. Sunder Armor missing or below 5 stacks), on Icons, Textures and Stop Motions | The engine fills a status bar of its own by the aura's stacks (`SetApplicationBar`). Two gates around the display hang on the fill edge of such bars, so they open only while the count matches; the threshold lives in the bar's range alone, so nothing that hangs on the aura's frames has to move. Conditions cut the stack axis into stretches, and each stretch is drawn as a look of its own (the display's settings with that stretch's changes) behind its own pair of gates. A refresh icon is the Found display behind its gates plus the Missing clip outside them: your icon, texture or animation while the aura is absent, the live aura (on an icon with its countdown, stacks and swipe) while the count matches (with conditions on stacks alone, at any count, in the look of its stacks); *Display tab → Glow* picks which of the two glows. |
| **Dynamic Groups sorted by the time left** (*Sort: Ascending* or *Descending*), alike icons or horizontal Progress Bars on one unit, with WeakAuras' *Limit* | One aura group of the game over all the children's spells, ordered by expiration by the game itself (`sortMethod = ExpirationOnly`, also in combat), hung where WeakAuras puts the first child; every frame in the first child's look (for bars: the first child's bar and icon, laid out as WeakAuras lays it out, filled by the game), so a static text with the spell's name or icon (`%n`, `%i`) is left out when the children's spells differ (a bar's own name text still names each aura). |
| **Conditions on the time left**: a *Remaining Duration* condition (e.g. at 5 s or less: red, glowing) on an engine-driven icon, bar, progress texture, texture, text, stop motion or model | The display is drawn as two looks, from X up and below X (its settings with each side's changes), each behind a time gate: an aura slot of its own whose duration text the game formats wide below X and narrow from X up, drawn invisible, with the look's gate hung on the text's end. The threshold lives in the formatter alone, so nothing that hangs on the aura's frames moves. |
| **Conditions on the time left in a sorted group**: the first child's *Remaining Duration* condition (e.g. at 4 s or less: red and glowing) on every icon of the row, each on its own, also with a `%p` countdown on the icons | Every frame carries a gate inside its aura button: its duration text, formatted by the game wide below X seconds and narrow from X up and drawn invisible, hangs by one point left of the frame, and two clips hang on its end, one open below X and one from X up, each with that side's colour (multiplied over the icon; the texts lie above it, untinted) and animated glow. No total duration is needed, so DoTs of any length share the row. As the duration text is the gate, a `%p` text goes on a twin: a second aura group of the same auras, sorted the same way on the same spot, just above the row's colours and glows, whose frames hold only the `%p` (in WeakAuras' time format and the colour its conditions give it). The game puts the same aura in the same place in both. |
| **Dynamic Groups** of engine-driven icons, bars, textures or texts (*Show On: Aura(s) Found*): a child whose aura is absent leaves no gap, in combat too — grow left, right, up, down or centred, with your spacing, order and alignment; your buffs and your target's DoTs may share a row, and children with conditions on the time left or the stacks pack too; a child WeakAuras does not load (Load *Never*, another class) has no place in the row | A chain of invisible aura containers, one per child, each 1 px plus the child and the spacing while its aura is up and 1 px while it is not. Every child hangs on the end of the one before it, so the game itself packs the row; a centred row hangs from its middle on a half chain, one container per unit with every child at half its length (plus half the spacing), so its far end is where the row starts. The chain hangs on the group's own anchor point, which WeakAuras keeps fixed whichever children it shows. While packed, a child shows what the engine draws (icon, bar, texture, `%p`/`%s` texts (and `%n` on bars and textures) and the static texts it draws, glow, the border of an icon or a bar); other texts are hidden. |
| **Party and raid auras**: an Aura trigger on *Unit: Party*, *Smart Group* or *Raid* with *Unit Count* '> 0' (someone has it, e.g. your Renew) or '< 100%' (someone lacks it, e.g. "SOMEONE NEEDS FORTITUDE"), and **Auto-Clone (Show All Matches)**: a copy per member who has it, or lacks it (*Combine Matches Per Unit*, *Show Matches for: Unaffected*), or one for every member (*All*: the live aura where a member has it, *Aura(s) Found* conditions greying or colouring the others), at that member's unit frame (party or raid frames) in a Dynamic Group with *Group by Frame: Unit Frames* | The display is drawn once per member (you and party1–4, and raid1–40 for *Smart Group* and *Raid*), each copy with an aura container of its own on that member; the game shows or hides each one, and whether a member is there, dead or offline stays readable in combat. With a Unit Count all copies sit at the display's place, so it shows while anyone has (or lacks) the aura; when several do, the top one shows (on a Progress Bar the others' fills and texts show through its see-through background, and see-through borders grow stronger with every copy shown). With Auto-Clone in a Dynamic Group grouped by *Unit Frames*, each copy hangs on its member's frame (found by WeakAuras' own LibGetFrame, which skips your player frame as WeakAuras does) in the display's fixed place among the group's children, growing Left, Right, Up or Down; in a Dynamic Group without *Group by Frame* the copies stand in a row from the display, one place per member; otherwise they sit at the display. In a raid, *Party* watches your own group of it, *Smart Group* and *Raid* the whole raid (as in WeakAuras; *Smart Group*'s Auto-Clone in a Dynamic Group without *Group by Frame* keeps to your party); the raid's copies are made the first time you are in a raid out of combat. *Ignore Self* follows your raid index, and *Ignore out of checking range* is applied. Sounds on show / hide play per member through the game, also in combat: Auto-Clone (not for *All*) on each member's gain and loss, '> 0' on each gain, '< 100%' on each loss (a Unit Count on *Raid* or *Smart Group* in a raid stays silent, as 40 members would). In a Dynamic Group with *Group by Frame*, a Unit Count display, or an Auto-Clone one (other than for *All*) in a group by *Nameplates* or *Custom Frames*, shows nothing (with *Custom Frames*, usually: it depends on your anchor code); in a Dynamic Group without *Group by Frame* or grouped by *Unit Frames*, an Auto-Clone copy's texts with the aura's time, stacks or name, and on a Progress Bar its bar, icon and border, are not drawn at its member's place (see What is lost, below). |
| **Show On: Ready / On Cooldown** | Exact, from fields Blizzard left readable. |
| **Conditions on secret state** — e.g. *Is Ready (Secret)* → *Alpha (Boolean)* | The secret boolean goes straight to the game (`C_CurveUtil.EvaluateColorValueFromBoolean` turns it into the alpha or colour); the addon never sees it. |
| **Range gate** on engine-driven displays — *only while the spell is in range of the unit* (e.g. Serpent Sting missing **and** target within 8–35 yd) | `C_Spell.IsSpellInRange` answers with a plain boolean on Forever, in combat too, and honours the spell's own min/max range. Sampled 5x per second; the display's own alpha, conditions and animations still apply on top. |
| **Resource bars and text** (mana, rage, energy), plus *hide while full*, *hide at or above / below X%* (a "LOW MANA" text, also on Textures and Progress Textures) and *colour below a threshold* | The values are secret, even your mana out of combat. The engine draws them, and `UnitPowerPercent` with a curve lets the game make the comparison and hand back a secret alpha or colour. |
| **Five Second Rule** timer for mana users | Started by your own mana-costing casts (spell id and cost are readable); regen resumes exactly 5 s later. |
| **Debuffs on you** (Weakened Soul, Forbearance, Recently Bandaged ...) | Blizzard does not let addons pick debuffs on friendly units by spell while auras are secret, so a per-spell filter can never match in combat; EverAuras says so. Optionally it learns the debuff's fingerprint (duration, dispel type and the flags Blizzard does allow) the first time it lands on you and matches on that, marked as an approximation. |
| **Auras by dispel type** — *a poison on me*, *a Magic debuff on me*, *a Magic buff on my target* (Purge / Dispel Magic), *stealable*, *boss debuff*, *cast by a player* — without naming a spell | The trigger's *Debuff Type*, *Is Stealable*, *Is Boss Debuff* and *Cast by a Player Character* become the aura container's dispel-type and flag filters, which Blizzard applies to every aura, also to debuffs on you. The engine draws the matching aura with its own icon (or your *Manual Icon*). |
| **Sounds on show / hide** that play when the aura comes or goes, also in combat | An engine-driven display's WeakAuras state never changes, so its sounds are handed to the game (`C_UnitAuras.AddAuraSound`), which plays them itself when the aura is added or removed. Sounds need spell ids: displays by dispel type use the spell lists taken from the game's own spell tables (`tools/gen_dispel_data.py`, `ForeverDispelData.lua`) plus every typed aura EverAuras could read out of combat. The game clears them on a `/reload` (EverAuras checks, and removes any it finds kept), and takes new ones at once, also in combat and in instances; should it refuse one in a fight, the display keeps the ones it has and asks again later. |
| **Countdown numbers on aura icons** match Blizzard's buff frame | The Cooldown swipe's own numbers round up; aura icons get a countdown formatter that rounds down like the buff frame (minutes over 90 s). Spell cooldown icons keep the action-bar style. |
| **Masque** can stay loaded — it only matters for Icons: an Icon can be engine-driven once it, or all of EverAuras, is disabled in Masque's *Skin Settings* (then `/reload`) | Masque skins only Icons, and its skin sits on WeakAuras' own button, which the engine's icon is not. An Icon that Masque does skin stays with WeakAuras, blind to auras in combat, and says so on its Display tab. |
| **Imports** from WeakAuras, M33kAuras and **ForeverAuras**, also auras whose custom code calls old API names (`GetItemInfo`, `GetSpellInfo`, `GetSpellCooldown`, `GetCurrencyInfo` ...) | The Forever client ships no deprecated-API fallbacks. Inside aura code only, a missing old name falls back to its modern `C_Item` / `C_Spell` / `C_CurrencyInfo` home with the old return values; a real global always wins. Auras exported from current M33kAuras (internal version 90) import too. ForeverAuras strings (their own data version 91) are brought onto EverAuras' data at import: their aura trigger becomes the Aura trigger (drawn by the engine), their flow groups Dynamic Groups, their class load *Class*, and conditions on a resource percentage the power gate; one chat line names what has no counterpart here. Only the aura data is translated. |
| Spell usable (incl. reactive abilities such as Overpower or Mongoose Bite), in range, item cooldowns, casts, swing timers | Plain readable data. |
| **Crowd Controlled** — a display while you are stunned, feared, silenced, rooted or otherwise crowd controlled, with the game's own text (`%n`: "Stunned", "Rooted" ...), the spell, its icon and the time left (swipe, bar, `%p`) | The game keeps the details of a crowd control secret from addons, but not how many are on you. The trigger hands the details to the display as they are, the time left as the game's duration object, so nothing is compared. Which kind of crowd control it is cannot be read: with *Specific Type* ticked the display does not show, whatever type or *Interrupt School* you pick, and with *Inverse* it shows only while no crowd control is on you. Conditions on *Specific Type*, *Interrupt School*, *Name* (the game's text), *Spell Name*, *Spell Id*, *Remaining Duration* or *Total Duration* do not match. |
| Everything **M33kAuras** brings to Forever: Talent, Game Mode (PvE, PvP, RP, Hardcore), PvP Flagged and On Taxi loads; Talent Known, Character Stats, Health, Totem and Threat triggers; an encounter browser for Forever's dungeons and raids; a list of the auras, cooldowns and casts Blizzard keeps readable in combat (*Browse never-secret auras*) | Upstream's own Forever support. EverAuras is rebuilt on top of it (`tools/UPSTREAM`), and its patches only add what upstream does not do. |



## Official auras

- [EverAuras Shield](https://wago.io/_0najWd4T) (curve) and [EverAuras Shield Ring](https://wago.io/G4WYlUMi5):
  how much your absorb shields still take (Power Word: Shield, Sacrifice, Ice Barrier, Fire, Frost and
  Shadow Ward, Templar's Bulwark, protection potions, trinkets ...), as a curved column of segments with
  the number below or as a ring with the number inside, in combat too. Mana Shield too: the game leaves
  it out of the absorb amount addons can read, so it is counted from the game's damage meter and counts
  down with every hit it takes. The curve's design is inspired by nan Shield
  (Hamersteen) and nanShield - Forever (Billie Jeanne).

## Install

1. Have a working Forever install and the Battle.net app running.
2. Install **EverAuras** with the [CurseForge](https://www.curseforge.com/wow/addons/everauras) or
   [Wago](https://addons.wago.io/addons/everauras) app (game version *WoW Forever*), or download the latest `EverAuras-<version>.zip` from
   [Releases](https://github.com/Hackblarvest/EverAuras/releases) and unzip it into
   `_forever_\Interface\AddOns` (`_classic_beta_\Interface\AddOns` for the beta client). It holds `EverAuras`, `EverAurasOptions`, `EverAurasArchive` and
   `EverAurasModelPaths` (an `EverAurasTemplates` folder from 0.8.0 or earlier never loaded and can be
   deleted). Textures in auras imported from WeakAuras, M33kAuras
   or ForeverAuras are pointed at EverAuras' own copy of the same media automatically.
   Upgrading from 0.4.0 or earlier: delete the `M33Auras` and `WeakAuras` folders those zips added, if the
   addon list calls them "EverAuras Settings Migration" (other addons use the same folder names).
3. In game: `/ea` (or `/everauras`, `/wa`).
4. After a game patch: `/ea check` says whether everything the engine draws with is still there in the new
   game build (one line per feature, and a last line to paste on Discord); it also runs by itself once after
   a new build. `/ea engine off` turns the engine off (after `/reload`), `/ea engine on` back on.

Nothing else is needed on build 1.60.1.70009 or newer. Earlier beta builds wrote SavedVariables on
logout but never read them back; `tools/sv_bridge.py` (with `start_sv_bridge.cmd`) worked around that
and is kept only for anyone stuck on an older build.

Every release is built by `tools/rebuild_everauras.sh` from the upstream commit pinned in
`tools/UPSTREAM` and the upstream release (for the bundled libraries) pinned in `tools/UPSTREAM_RELEASE`,
and packed by `tools/make_release_zip.py`; build from source (below) to get the same thing.

## Build from source

The repository does **not** vendor WeakAuras. The build script downloads the latest upstream
release and `main` branch, applies our patches, renames everything to EverAuras and installs it:

```bash
bash tools/rebuild_everauras.sh
# EVERAURAS_ADDONS="<path to Interface/AddOns>"  overrides the install location
# EVERAURAS_UPSTREAM="<commit|tag|branch>"       pins the upstream source (default: latest main);
#                                                 a tools/UPSTREAM file does the same for everyone
# EVERAURAS_UPSTREAM_RELEASE="<release tag>"      pins the release the libraries come from (default:
#                                                 latest); tools/UPSTREAM_RELEASE does the same
```

Requirements: Git Bash, `git`, `gh` (logged in), `curl`, `unzip`, Python 3.

Why this shape: every change we make is either an *anchored patch* (`tools/forever_patches.py`,
`tools/engine_hunks.py`) or a *new file* (`tools/forever_files/`). Upstream fixes stay pullable by
re-running the script, and the build **hard-fails** if upstream moved underneath an anchor —
nothing installs silently broken. `tools/apply_engine_to_installed.py` applies the same hunks to
an already-installed copy without a full rebuild.

## How it works

The Forever client declares, for every API, whether a tainted (third-party) caller gets real
values, secret values, nothing, or an error. Under the *Combat* addon restriction, every aura getter
either throws or returns nothing, so an addon can never learn whether a debuff is on the target.

What it *can* do is configure engine-drawn UI:

- **`Blizzard_AuraContainer`** ships `CustomAuraContainerTemplate` for addons. You give it a unit,
  a filter and a spell-ID list; you hand it your own icon texture, cooldown frame and font strings;
  the engine writes secret values into them and marks them unreadable. Visibility while the aura is
  present is the engine's `SetShown(secret)`. (`tools/forever_files/ForeverEngineAura.lua`)
- **"Missing"** cannot be inverted in Lua, so EverAuras uses an aura *group* whose container width
  the engine sets to a secret 1 px (absent) or W+1 px (present), and hangs a clipping frame off
  that edge: full width while absent, zero width while present. Pure geometry, no reads.
- **Dynamic Groups** use the same geometry in a chain: one such container per child, each hung on the
  end of the one before it, and each child's display hung on its own link. The game resizes the links,
  so the children close up without the addon ever knowing which aura is up. Frames hung on an aura
  container must carry its ban on layout scripts (`DisableUntrustedLayoutScriptsTemplate`), so
  WeakAuras' own frames can never join the chain; EverAuras draws a packed child itself.
- **Cooldowns** come as `LuaDurationObject`s. Their own methods format text and evaluate curves
  internally, and `Cooldown:SetCooldownFromDurationObject` animates the swipe — all from tainted
  code, verified in combat.
- **Secret booleans** can drive alpha, desaturation and colour through the boolean-aware setters
  the client allows tainted code to use.

What is lost for engine-driven displays:

- **Conditions and texts**
  - Conditions on aura state other than *Stacks* and *Remaining Duration* (an *Active* condition on the Aura
    trigger is always true), and texts with other values than `%p`, `%t`, `%s`, `%n` and `%i` (`%affected`,
    `%unaffected`, `%role` and `%roleIcon` stay empty; the Display tab names them)
  - Conditions on *Stacks* or *Remaining Duration* on *Show On: Always* displays and on icons with a *Remaining
    Time* trigger; *Remaining Duration* at a second time on one display, or together with a *Stack Count* or
    conditions on *Stacks*
  - Static sub-texts that are rotated, that a condition WeakAuras applies itself changes or the display's
    custom code may write, that are moved more than 150 px by their *X Offset* or *Y Offset*, or that have a
    colour code, an atlas, a line break, `{ }` or `%` on an icon shown while the aura runs out (they stay
    WeakAuras' own and show whenever WeakAuras shows the display), and the part of a static sub-text more than
    300 px past the display (it can be cut there)
  - Sub-texts with the stacks and other words but no time (`x%s`, `%n (%s)`): they stay WeakAuras' own, so their
    words show whenever WeakAuras shows the display, without the stacks (`%s` alone and `%p (%s)` are drawn)
- **Animations**
  - *Finish* animations on displays shown while the aura is present and *Start* animations on displays shown
    while it is missing (nothing marks the moment an aura goes)
  - *Start* and *Finish* for auras without a duration (such as an aspect or a stance)
  - A *Start* from the game when you switch to a target that already has the aura (WeakAuras' own still
    plays as you pick a target after having none, but not in a group sorted by the time left, whose children
    are hidden)
  - *Start* / *Finish* on bars, progress textures, stop motions, models and texts with the aura's values, on
    refresh icons, on displays shown from 2 stacks up and with *Auto-Clone* for *All* members, and *Start* on
    icons with a *Remaining Time* trigger
  - *Finish* in groups sorted by the time left (and *Start* there, when not all children have the same
    *Start*, or with the first child's time-and-stacks text or *Remaining Duration* conditions the row draws,
    other than ones that only colour the `%p` text)
  - *Main* animations (such as *Pulse*) in a group sorted by the time left: WeakAuras plays them on the child's
    own display, which is hidden while the game draws the row
  - The rotation and colour of *Start* and *Finish* animations, and any timed in % of progress (*Time in:
    Relative*)
- **Borders, glows and other sub-elements**
  - A border that goes with the icon on refresh icons, on a group trigger's icon at the display's own place
    for someone who lacks the aura (*Unit Count* '< 100%', or *Auto-Clone* with *Show Matches for:
    Unaffected* outside a Dynamic Group), and on icons whose border a condition WeakAuras applies itself
    changes: WeakAuras' own stays, and it also shows while nothing is drawn there (a refresh icon at other
    stacks, the group trigger's icon while nobody lacks the aura, a *Found* icon without its aura, an
    *Aura(s) Missing* icon while the aura is up). On a group trigger's display whose border such a condition
    changes, the members' copies draw none: there is only WeakAuras' own, at the display's own place (in a
    row the first member's place, on unit frames none at all). Packed or sorted in a Dynamic Group, the
    engine's border is drawn instead, without that condition's changes (one that is off and that such a
    condition switches on is WeakAuras' own, where WeakAuras places the display, not in the row)
  - Conditions on the border in a group sorted by the time left (every frame has the first child's border)
  - A border that goes with the bar on Progress Bars whose border a condition WeakAuras applies itself
    changes: WeakAuras' own stays, and it also frames an empty spot while the aura is absent (or its *Stack
    Count* does not match); packed or sorted in a Dynamic Group, the engine's border is drawn instead,
    without that condition's changes (one that is off and that such a condition switches on is WeakAuras'
    own, where WeakAuras places the display, not in the row). On a group trigger's display the members'
    copies then draw none: there is only WeakAuras' own, at the display's own place (in a row the first
    place, on unit frames none at all). A bar's border on a Tick's area stays WeakAuras' own too, and is
    hidden in a group sorted by the time left
  - WeakAuras' order of sub-elements for the border the engine draws: it lies above the texts the engine
    draws (which lie above an icon's cooldown swipe and its countdown numbers, as in WeakAuras) and under its
    glow, also where WeakAuras lists it under the *Foreground*, under a text (as older bars that had *Border
    in Front* off are converted) or after a *Glow*. Sub-elements that stay WeakAuras' own lie above the
    engine's texts and border (behind the display, if they are listed before *Background*) and keep their place
    in WeakAuras' list against its glow (on the copy a *Start* or *Finish* animation plays, the first of them
    can lie level with or under that copy's border); the `%p` a sorted row draws on its text twin lies above
    them all
  - In a WeakAuras group without *Flat Framelevels*: an engine-driven display's border, glow and the copy its
    *Start* animation plays, and the sub-elements that stay WeakAuras' own, can lie over a later child of the
    group where they overlap
  - The border of Textures, Progress Textures and Models, of an icon shown only for the time left, of the
    "missing or about to run out" icon, and of an icon with a glow for its last seconds whose border a
    condition WeakAuras applies itself changes: WeakAuras' own is hidden and the engine draws none (a
    condition WeakAuras applies itself that turns the border's *Visibility* on still shows WeakAuras' own,
    also while nothing is drawn)
  - A glow that a condition WeakAuras applies itself switches on (for example one on *In Combat*): it stays
    WeakAuras' own and shows whenever WeakAuras shows the display
  - WeakAuras' own Texture, Model, Stop Motion, Circular Texture, Linear Texture and Tick sub-elements (they
    show whenever WeakAuras shows the display)
- **Dynamic Groups**
  - Groups that stagger their children, grow in a circle, a grid or by custom code, use *Group by Frame* (for
    party and raid auras, see below) or a *Center, then alternating ...* order, sort them in a hybrid or
    custom way or limit them without sorting: WeakAuras lays them out itself, with a place for every child
    whether its aura is there or not
  - A Dynamic Group with a child that cannot pack (such as an *Aura(s) Missing* display, one with a *Stack
    Count*, one that needs several auras at once, or a party or raid aura): WeakAuras lays out the whole group
    the same way
  - In a group sorted by the time left, every child is drawn in the first one's look, with its *Remaining
    Duration* conditions but each with its aura's own icon (no *Manual Icon*), and *Animated Expand and
    Collapse* is not played; a child that looks different (size, colour, zoom, sub-elements ...) keeps the
    group from being sorted
  - Static sub-texts with the spell's name or icon in a group sorted by the time left whose children track
    different spells
- **Several auras at once** (two or more Aura triggers with *All Triggers*)
  - Texts, conditions, an *Icon Source* or a progress source that read an Aura trigger the display is not drawn
    from, and *Start* / *Finish* animations as that trigger's aura comes
  - *On Show* / *On Hide* sounds (no aura event marks the moment the last of the auras comes)
  - *Remaining Time* or *Stack Count* on one of the other triggers, *Show On: Always* or a party or raid aura among
    them, *Show If Unit Does Not Exist* on an *Aura(s) Found* trigger, *Dynamic Information* from a trigger that
    makes copies (such as a *Cast* on *Boss*, or a custom *Trigger State Updater*), a custom trigger that watches
    one of the Aura triggers (`TRIGGER:1`), and a custom combination that needs all of them: the display stays
    with WeakAuras
- **Party and raid auras** (group triggers)
  - *Unit Count* other than '> 0' and '< 100%', *Remaining Time*, *Stack Count* and conditions on stacks or
    the time left, the class / role / name / hostility filters and *Include Pets* with a choice made, *Match
    Count* and *Match Count per Unit* with a count, sounds on a *Unit Count* on *Raid* or *Smart Group* in a raid
    and on *Auto-Clone* for *All* members, and *Auto-Clone* for *All* members other than on icons, textures and
    stop motions in a Dynamic Group without *Group by Frame* or with *Group by Frame: Unit Frames*. A filter
    WeakAuras itself does not apply (ticked without a choice or a count, or left ticked where WeakAuras no longer
    shows it, such as *Filter by Npc ID* after a change of unit) does not keep a display with WeakAuras
  - A *Unit Count* display in a Dynamic Group with *Group by Frame*, and an *Auto-Clone* one other than for
    *All* in a group with *Group by Frame: Nameplates* or *Custom Frames*: nothing is drawn (with *Custom
    Frames*, usually: it depends on your anchor code)
  - The sub-texts with the aura's time, stacks or name on *Auto-Clone* copies in a Dynamic Group (without
    *Group by Frame*, or with *Group by Frame: Unit Frames*), and a Progress Bar copy's bar, background, icon
    and border there: they are not drawn at the member's place. In a row, those of all members are drawn at
    the first place, on top of each other; on unit frames, they are not at the members' frames (a bar copy's
    glow is, around an empty spot)
  - Static sub-texts on a group trigger's display: the members' copies draw none, so WeakAuras' own shows at
    the display's own place whether or not anyone has (or lacks) the aura; for *Auto-Clone* in a Dynamic
    Group without *Group by Frame* that is the first member's place only, and with *Group by Frame: Unit
    Frames* they never show
  - With a *Unit Count*, the members' copies lie on each other at the display's place: on a Progress Bar the
    others' fills and texts show through the top one's see-through background, and see-through or soft-edged
    borders grow stronger with every copy shown
- **Other triggers**
  - In a group sorted by the time left, each child's own other triggers (such as *In Combat*): the row shows
    the auras of all its children while any one child's triggers allow it (give them all the same ones)
  - In a packed Dynamic Group, a child that its other triggers hide keeps its place while its aura is up, so
    the row shows a gap there
  - *Auto-Clone* copies at the members' unit frames (*Group by Frame: Unit Frames*) follow only their members
    and whether the display is loaded, not its other triggers (in a row or at the display's own place they
    come and go with the display)
  - Copies that another trigger makes when the display takes its *Dynamic Information* from that trigger
    (chosen, or by default when it is the first trigger), such as one on *Smart Group*, *Party*, *Raid*,
    *Boss* or *Nameplate*, one with *Clone per Event*, *Clone per Match* or *Clone per Character*, or a
    custom *Trigger State Updater*: WeakAuras draws those copies itself, whether the aura is there or not,
    and the game's own drawing of the display then usually shows nothing (keep *Dynamic Information* on the
    Aura trigger, or make the Aura trigger the first one)
  - Sounds the game plays: it plays them as the aura comes or goes, also while the display's other
    triggers hide it
- **Other**
  - On an Aura trigger, *Name Pattern Match* with a pattern (on every *Show On*), *Auto-Clone* on one unit
    (WeakAuras ignores it on *Aura(s) Missing*), and *Ignored Name(s)*, *Ignored Exact Spell ID(s)*, *Total
    Time*, *Tooltip Pattern Match* and *Tooltip Value* where WeakAuras checks them (*Aura(s) Found*, and party
    and raid auras): the display stays with WeakAuras, and its Display tab names the option by its key
    (`useNamePattern`, `showClones`, `useIgnoreName`, `useIgnoreExactSpellId`, `useTotal`, `use_tooltip`,
    `use_tooltipValue`)
  - *Fetch Tooltip Information* and *Fetch Raid Mark Information* on WoW: Forever, with or without the engine:
    this version of WeakAuras reads aura tooltips only on Retail (it checks the interface number, and Forever's
    is 16001) and looks up no raid marks, so `%tooltip`, `%tooltip1` to `%tooltip4` and `%raidMark` stay empty,
    conditions on the tooltip's values never match, and no aura passes *Tooltip Pattern Match* or *Tooltip Value*
  - The refresh icon on displays other than Icons, Textures and Stop Motions
  - The cooldown swipe, stack count and desaturation on an icon while it shows for the time left (*Remaining
    Time*, also in the "missing or about to run out" icon)
  - *Once* and *Progress* stop motions, ones that start after the first frame or use numbered texture files,
    and a unit's model
  - *On Show* and *On Hide* actions other than sounds (a chat message, a glow on another frame, custom code) as
    the aura comes or goes: WeakAuras runs them when it shows or hides the display (as it loads, as you take a
    target, as its other triggers allow)
  - *Loop* and *Repeat After* on a sound: the game plays a sound once as the aura comes or goes. Not played at
    all: a sound given by *Sound Kit ID* (pick a sound file), every sound of an icon shown only for the time left
    (no aura event marks the moment the time left crosses the limit) or of a display that needs several auras at
    once, a sound the game does not play on a group trigger's display, every sound on a refresh icon without a
    *Stack Count*, and a refresh icon's *On Hide*. A
    *Show On: Always* icon keeps WeakAuras' own sounds, *Loop* included: WeakAuras plays them when it shows or
    hides the display (as it loads, as you take a target, as its other triggers allow), not as the aura comes or
    goes
  - The *On Show* sound of the "missing or about to run out" icon as the aura starts to run out: the game plays
    it only as the aura goes
  - A display that its Load tab loads only in a fight (such as *In Combat*): the game plays its sounds also
    outside the fight, as they are registered before the fight starts

If you pause EverAuras before a fight and resume it during the fight (Shift-Click on its minimap or Addon
Compartment icon), the game takes over the displays again only when the fight ends. Until then WeakAuras draws
them itself: they show whether the aura is there or not, without countdown or stacks, and their sounds do not
play when the aura comes or goes (an *On Show* sound set to *Loop* repeats until the fight ends; on a *Show On:
Always* icon, whose sounds stay WeakAuras' own, it goes on).

The full research trail — every API flag, probe result and dead end — is in `docs/`.

## Repository layout

```
tools/rebuild_everauras.sh        build + install pipeline
tools/forever_patches.py          anchored Forever fixes (IsRetail routing, secrets, spec IDs, ...)
tools/engine_hunks.py             the engine-aura and text hunks, shared by build and live-apply
tools/forever_files/              our new addon files (engine-driven auras, options UI)
tools/rename_to_everauras.py      branding as a build step
tools/apply_engine_to_installed.py  apply the hunks to an installed copy
tools/sv_bridge.py                workaround for the SavedVariables bug of beta builds before 70009
addons/!ForeverCompat             shims for FrameXML globals the engine removed (old AceGUI libs)
addons/ForeverDevInfo             diagnostics: /fdi, /fdsecret, /fdsecret2, /fdsecret3, /fdslot
docs/                             bug reports and notes
logo/                             artwork sources
```

## Credits and licence

EverAuras stands on [WeakAuras 2](https://github.com/WeakAuras/WeakAuras2) and on
[m33shoq's M33kAuras](https://github.com/m33shoq/M33kAuras), whose 12.1 secrets work (duration
objects, boolean-driven properties, secret-aware cooldown triggers) EverAuras builds directly upon.
The CurseForge link inside the addon still points at upstream on purpose.

Community: [EverAuras Discord](https://discord.gg/HdRNYvKbY).

EverAuras is free and stays free. If you would like to say thanks, you can
[buy me a coffee](https://buymeacoffee.com/hackblarvest).

[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-hackblarvest-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/hackblarvest)

Licensed under the **GNU General Public License v2.0**, like the projects it derives from.
See [LICENSE](LICENSE).

Author: Hackblarvest. Modifications and additions © 2026 Hackblarvest.
