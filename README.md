# EverAuras

**WeakAuras-lineage auras for World of Warcraft: Forever — working in combat.**

EverAuras is a fork of [M33kAuras](https://github.com/m33shoq/M33kAuras) (itself a fork of
[WeakAuras 2](https://github.com/WeakAuras/WeakAuras2)), rebuilt for the *World of Warcraft: Forever*
client. Forever runs on the mainline (retail) engine and inherits the 12.1 "secret values" system,
which makes ordinary aura and cooldown data unreadable to addons the moment you enter combat,
anywhere: questing, dungeons or raids. Ported-as-is, WeakAuras is blind exactly when you need it.

EverAuras is not blind. It never reads the secret data; it hands the display to the game engine
and lets the client draw it. What the game cannot draw for it is listed below, and `/ea blind` in game
names those of your own displays that are still blind in combat.

> **Status:** 1.5.0, built on M33kAuras `fd03b21` (release 5.20.7-rg4-m99), for WoW: Forever 1.60.1
> (interface 16001). Safe for everyday use: the core is stable, and what engine-driven displays cannot do
> yet is listed under [How it works](#how-it-works). Blizzard patches can still break things: after a
> patch, `/ea check` tells you whether everything EverAuras needs from the game is still there. Please
> report what you find on [Discord](https://discord.gg/HdRNYvKbY) or in the
> [issues](https://github.com/Hackblarvest/EverAuras/issues).

## What works in combat

| Display | How |
|---|---|
| **Buffs** on you, your pet, a group member (*Specific Unit* party1–4, raid1–40) and a friendly target or focus, and **debuffs** on an enemy target or focus, yours (*Own Only*) or anyone's, by spell **name** (every rank you know, re-resolved as you level) or exact spell ID — *show when present*, *show when missing*, or both (*Show On: Always*, on Icons). Debuffs on you, your pet and group members have rows of their own below | The engine draws them through Blizzard's `CustomAuraContainerTemplate`. "Missing" is rendered by geometry the engine controls, so the icon genuinely disappears while the aura is up. |
| **Time left** — an icon that shows only while the aura has less (or more) than X seconds left (*Remaining Time* on *Show On: Aura(s) Found*), and the classic **"missing or about to run out"** icon (a *Missing* trigger plus *Found* + *Remaining Time* triggers, *Required for Activation: Any Triggers*) | The icon is engine-drawn text whose colour comes from a curve over the remaining time. The game evaluates the curve; the addon never reads the time. |
| **Other triggers next to an aura trigger** — e.g. *in combat*, *target attackable*, *talent known* | With *All Triggers* (or a *Custom Function* that asks for every other trigger and any of the Aura triggers) the engine draws the aura part and WeakAuras evaluates the other triggers itself. That works for plain data, and for [health and resources](#health-and-resources) where the display never shows without them, not for the values that stay secret (see [Shown, but not checked](#shown-but-not-checked)). |
| **Several auras at once** — a display with two or more Aura triggers and *Required for Activation: All Triggers* shows only while all of them match, *Aura(s) Found* or *Missing*, on one unit or several: an icon while your Bane of Agony, Corruption, Siphon Life and Curse of the Elements are all on the target, a warning while Corruption is up and Curse of the Elements is not, your buff together with a debuff on your target | The engine draws one of the auras, the one *Dynamic Information* names (by default the first Aura trigger's), inside a frame that hides everything outside it. That frame hangs on a chain of invisible aura containers, one for each other trigger, which the game makes thousands of pixels longer while that trigger's aura is up, so it lies on the display only while all of them match. The addon never learns which aura is up. |
| **Manual Icon** (*Icon Source*) on engine-driven icons and Progress Bars: your own picture instead of the aura's (not in a Dynamic Group sorted by the time left) | The aura button lets go of its icon texture, which keeps the picture it is given and still shows and hides with the button. |
| **Animated glow** on engine-driven icons, textures and bars — Button Glow, Pixel Glow, Autocast Shine and Proc Glow, with your colours and settings — shown only while the display is (aura present, missing, or running out; on a bar around the whole display, the bar or the icon, as its *Glow Anchor* says) | The glow runs inside a frame whose width the engine controls from the aura, so it is clipped away exactly when the icon is. Everything is created inside that frame, because Blizzard refuses to move frames into it, and everything moves by animation (Path, FlipBook), because the game refuses to let addon code re-position anything anchored to its aura frames while an aura is shown. For the last X seconds of an aura, a clip anchored to the fill edge of a bar the game sizes by the remaining time opens exactly when X seconds are left. A display with a missing and a time-left part chooses where the glow goes. |
| **Start and Finish animations** on engine-driven Icons, Textures and plain Texts, *Preset* or custom (fade, slide, zoom): *Start* on a *Show On: Aura(s) Found* display when the aura is put on (also on each icon of a Dynamic Group sorted by the time left, when all its children have the same *Start*), *Finish* on an *Aura(s) Missing* display when the aura is put on and the display goes; the slide, zoom and fade of *Main* animations (in a packed Dynamic Group only the fade; in one sorted by the time left none, as the game draws the row) | An aura button plays the animation groups handed to it (`AddAuraShownAnimation`) each time it goes from hidden to shown, also in combat: a slot of ours on a Found display's aura shows when the aura comes, and so does a Missing display's group button, which is when that display goes. The game also redraws every aura button at combat start and end and on loot, so each animation plays on a copy of the display in a clip that is open only during the first seconds after the aura was put on: an invisible duration text counts the aura's elapsed time, formatted wide below that and narrow after, and the clip hangs on its end. Later redraws replay out of sight; after a *Start* the display's own drawing takes over. In a group sorted by the time left, the *Start* plays on a copy row: one more aura group of the same auras, sorted the same way on the same spot in front of the row, whose frames each hold such a copy (icon, swipe, border and the stacks) with the *Start* handed to the game, one for all frames (a frame cannot tell whose aura it shows, so all children need the same). The row's own frames stay shut for those first seconds behind the same kind of gate on their own duration text, so a `%p` text goes on a text twin, as with conditions on the time left (below). *Main* stays WeakAuras' own: it moves WeakAuras' display, on which the engine's drawing hangs. |
| **WeakAuras' border on icons**: on *Show On: Aura(s) Found* icons (also packed or sorted in a Dynamic Group) and *Aura(s) Missing* icons, on looks of conditions, group copies and the *Start* and *Finish* animations' copies, with your edge, size, offset, colour and *Force pixel perfect scale*; conditions on stacks or the time left may change its colour (not in a group sorted by the time left) | WeakAuras' border is a frame on WeakAuras' display, which stays shown while the engine decides what is drawn: it framed an empty spot while the icon was gone, and could not follow a packed or sorted row. The engine draws it inside the aura button instead (on a Missing icon, in the Missing clip), in WeakAuras' edge file and backdrop pieces, so it shows and hides with the icon. *Show On: Always* icons keep WeakAuras' own border, as their icon is always there, unless a condition on the aura changes it or the icon's alpha: then each side has its own. Refresh icons and a few others keep WeakAuras' own too, which also shows while the icon is gone; an icon shown only for the time left and the "missing or about to run out" icon have none (see [What is lost](#what-is-lost)). |
| **WeakAuras' border on Progress Bars**, on the part its *Border Anchor* names: *Full Bar*, *Background* (the bar beside the icon), *Icon*, or *Foreground*, which follows the fill as the aura runs out; also packed or sorted in a Dynamic Group and on looks of conditions, with your edge, size, offset, colour and *Force pixel perfect scale*; conditions on stacks or the time left may change its colour (not in a group sorted by the time left) | As on icons: WeakAuras' border framed an empty spot while the bar was gone, and could not follow a packed or sorted row. The engine draws it inside the bar's aura button, in WeakAuras' edge file and backdrop pieces, on the button (*Full Bar*), its bar, its icon or the bar's fill, so it shows and hides with the bar, at its place in the *Display* tab's list. On *Foreground* the game moves the border with the fill; its edges keep the repeats of a full bar as it shrinks (no difference for an edge of one colour, WeakAuras' default). A border on another sub-element's area (a Tick's, the only other area WeakAuras offers) stays WeakAuras' own, as the Tick does; one on the *Icon* of a bar whose icon is off frames nothing, in WeakAuras too. |
| **Cooldown icons** with swipe and countdown, **progress bars** (with WeakAuras' bar gradient), and `%p` remaining-time text | Duration objects: the engine formats and animates values the addon cannot read. |
| **Texts** for warnings and timers — "NO DEMON SKIN!" while a buff is missing, "Corruption: 12 s" while a DoT runs — plain text, `%p`, `%t`, `%s`, `%n`, also with other words (`Left: %p`, `x%s`), on several lines (a typed `\n`) and in WeakAuras' *Time Format* ("4" without the "s", tenths below a threshold, "1:05"), and time and stacks in one text (`%p (%s)`); the same as sub-texts of icons, bars and textures | WeakAuras' text is hidden and drawn again on the engine's aura button (Found) or in the Missing clip, in its font, size, outline, colour and width. So is a sub-text without the aura's values (words, a raid marker, `%n` / `%i` of the one tracked spell): it is drawn in the part that shows the display (the aura button, the Missing clip, a slot of its own on an icon shown while the aura runs out, the animations' copies), so it shows and hides with the display. On a bar, texture or progress texture the first lone `%n` is the game's name text while the aura is present; where the aura is absent, and for any further one, it is drawn as such a sub-text. Some stay WeakAuras' own, such as a rotated one and every one on a group trigger's display (see [What is lost](#what-is-lost)). Time inside other words is the engine's duration text with a format string ("Corruption: {}"); WeakAuras' *Time Format* becomes a rule formatter the game applies to the time (blank at 0, tenths below the threshold, whole seconds rounded up, minutes and seconds past a minute); stacks inside other words a rule formatter too (which leaves the number out at 0 stacks, as WeakAuras does). A Missing text's clip is sized by the engine's own measure of the text. Time and stacks in one text are two of the button's texts side by side: the duration text with the time and the words on its outer side, the stack count with the rest. The piece on the anchored side takes WeakAuras' point and the other hangs by one point on its end, so it follows as the game rewrites the first. Left and right anchored texts sit exactly; a centred one hangs the time by its own point, shifted by half an estimate of the stacks' width (the mean of the stacks' words without a number and with '3', measured on a hidden text of ours, as the game's own text widths are secret). |
| **Textures** for procs and missing buffs (*Show On: Aura(s) Found* or *Missing*), with your texture, colour, rotation and mirror | Icons without a timer: a copy of the texture on the engine's aura button (Found) or in the Missing clip. The copy takes WeakAuras' own texture coordinates, so rotation and mirror match. |
| **Stop Motion** animations for procs and missing buffs (*Found* or *Missing*), *Animation Mode* *Loop* or *Forward, Reverse Loop*, with your sheet, frame rate, colours and background | WeakAuras steps through the sheet from a script, and scripts never run inside the engine's aura buttons. The game's own FlipBook animation plays the same sheet (rows, columns, frames as WeakAuras reads them) on the button or in the Missing clip. *Forward* and *Progress* need a start the game does not give addons. |
| **Models** (*Found* or *Missing*), a model file or display ID with your position or transform, rotation, zoom and animation | WeakAuras' model is hidden and a PlayerModel of ours, set up the same way, lives on the engine's aura button (Found) or in the Missing clip, hung on the clip's edges. A unit's model follows its unit through events, which cannot run there, so it stays with WeakAuras. |
| **Progress Textures** for aura timers, straight, circular and part circles (*Start / End Angle*), in all four directions, with your texture, colours, crop, rotation and background | Straight: a clip anchored to the fill of an invisible bar the engine fills by the aura's duration reveals a copy of the texture with WeakAuras' own texture coordinates. Circular: the game's cooldown swipe drawn with the texture where its clockwise edge matches WeakAuras' direction; otherwise, and for part circles, the arc is cut into small pieces (about 1.5 px of arc each), each in its own clip anchored past the fill edge of the same bar laid out very wide, so the pieces show and hide one by one as the aura runs out. Each piece is WeakAuras' own wedge. |
| **Stack Count and conditions on stacks**: show a display only at N stacks or more, at most N or exactly N (the Aura trigger's *Stack Count*), and change its look by the stacks (*Conditions* on *Stacks*: colours, desaturate, glow, text colour and size, alpha); and the **refresh icon**: an *Aura(s) Missing* trigger plus an *Aura(s) Found* trigger with a *Stack Count* (or conditions on stacks) on the same aura, *Required for Activation: Any Triggers*, shown while the aura is absent or its stacks match (e.g. Sunder Armor missing or below 5 stacks), on Icons, Textures and Stop Motions | The engine fills a status bar of its own by the aura's stacks (`SetApplicationBar`). Two gates around the display hang on the fill edge of such bars, so they open only while the count matches; the threshold lives in the bar's range alone, so nothing that hangs on the aura's frames has to move. Conditions cut the stack axis into stretches, and each stretch is drawn as a look of its own (the display's settings with that stretch's changes) behind its own pair of gates. A refresh icon is the Found display behind its gates plus the Missing clip outside them: your icon, texture or animation while the aura is absent, the live aura (on an icon with its countdown, stacks and swipe) while the count matches (with conditions on stacks alone, at any count, in the look of its stacks); *Display tab → Glow* picks which of the two glows. |
| **Dynamic Groups sorted by the time left** (*Sort: Ascending* or *Descending*), alike icons or horizontal Progress Bars on one unit, with WeakAuras' *Limit* | One aura group of the game over the spells of all the children that are loaded, ordered by expiration by the game itself (`sortMethod = ExpirationOnly`, also in combat), hung where WeakAuras puts the first child; every frame in the first child's look (for bars: the first child's bar and icon, laid out as WeakAuras lays it out, filled by the game), so a static text with the spell's name or icon (`%n`, `%i`) is left out when the children's spells differ (a bar's own name text still names each aura). |
| **Conditions on the time left**: a *Remaining Duration* condition (e.g. at 5 s or less: red, glowing) on an engine-driven icon, bar, progress texture, texture, text, stop motion or model | The display is drawn as two looks, from X up and below X (its settings with each side's changes), each behind a time gate: an aura slot of its own whose duration text the game formats wide below X and narrow from X up, drawn invisible, with the look's gate hung on the text's end. The threshold lives in the formatter alone, so nothing that hangs on the aura's frames moves. |
| ***Show On: Always* icons that change with their aura**: *Conditions* on *Aura(s) Found*, *Stacks* and *Remaining Duration*, alone or together (*All of*, *Any of*, *Else If*): grey and faint while your buff is missing and bright while it is there, a glow until you cast it, red and glowing for its last 3 seconds, another colour by its stacks. They may change the colour, *Desaturate*, the alpha, the zoom, the icon, the glow, the border and sub-texts, with up to four looks while the aura is there | WeakAuras' own icon lies beneath. It never hears of the aura, so its conditions always see a missing one, and it has the look without the aura by itself. The game's live icon lies over it, drawn from the same conditions read with the aura there: one look for each stretch of its stacks and its time left, behind the gates of the rows on the stacks and on the time left. What shows only without the aura (a glow, a border, a label) is drawn once more in clips that an invisible aura group closes while the aura is there. The alpha of each side lies on a plain frame around it, which addons may change in combat; a display hung on such an icon by *Select Frame* takes the brighter of the two. |
| **Conditions on the time left in a sorted group**: the first child's *Remaining Duration* condition (e.g. at 4 s or less: red and glowing) on every icon of the row, each on its own, also with a `%p` countdown on the icons | Every frame carries a gate inside its aura button: its duration text, formatted by the game wide below X seconds and narrow from X up and drawn invisible, hangs by one point left of the frame, and two clips hang on its end, one open below X and one from X up, each with that side's colour (multiplied over the icon; the texts lie above it, untinted) and animated glow. No total duration is needed, so DoTs of any length share the row. As the duration text is the gate, a `%p` text goes on a twin: a second aura group of the same auras, sorted the same way on the same spot, just above the row's colours and glows, whose frames hold only the `%p` (in WeakAuras' time format and the colour its conditions give it). The game puts the same aura in the same place in both. |
| **Dynamic Groups** of engine-driven icons, bars, textures or texts (*Show On: Aura(s) Found*): a child whose aura is absent leaves no gap, in combat too — grow left, right, up, down or centred, with your spacing, order and alignment, and with a *Limit* that its children do not exceed; your buffs and your target's DoTs may share a row, and children with conditions on the time left or the stacks pack too; a child WeakAuras does not load (Load *Never*, another class) has no place in the row | A chain of invisible aura containers, one per child, each 1 px plus the child and the spacing while its aura is up and 1 px while it is not. Every child hangs on the end of the one before it, so the game itself packs the row; a centred row hangs from its middle on a half chain, one container per unit with every child at half its length (plus half the spacing), so its far end is where the row starts. The chain hangs on the group's own anchor point, which WeakAuras keeps fixed whichever children it shows. While packed, a child shows what the engine draws (icon, bar, texture, `%p`/`%s` texts (and `%n` on bars and textures) and the static texts it draws, glow, the border of an icon or a bar); other texts are hidden. |
| **Party and raid auras**: an Aura trigger on *Unit: Party*, *Smart Group* or *Raid* with *Unit Count* '> 0' (someone has it, e.g. your Renew) or '< 100%' (someone lacks it, e.g. "SOMEONE NEEDS FORTITUDE"), and **Auto-Clone (Show All Matches)**: a copy per member who has it, or lacks it (*Combine Matches Per Unit*, *Show Matches for: Unaffected*), or one for every member (*All*: the live aura where a member has it, *Aura(s) Found* conditions greying or colouring the others), at that member's unit frame (party or raid frames) in a Dynamic Group with *Group by Frame: Unit Frames* | The display is drawn once per member (you and party1–4, and raid1–40 for *Smart Group* and *Raid*), each copy with an aura container of its own on that member; the game shows or hides each one, with the time and the stacks in its place (and, except on Icons, the aura's name `%n`), and whether a member is there, dead or offline stays readable in combat. With a Unit Count all copies sit at the display's place, so it shows while anyone has (or lacks) the aura; when several do, the top one shows. With Auto-Clone in a Dynamic Group grouped by *Unit Frames*, each copy hangs on its member's frame (found by WeakAuras' own LibGetFrame, which skips your player frame as WeakAuras does) in the display's fixed place among the group's children, growing Left, Right, Up or Down; in a Dynamic Group without *Group by Frame* the copies stand in a row from the display, one place per member; otherwise they sit at the display. In a raid, *Party* watches your own group of it, *Smart Group* and *Raid* the whole raid (as in WeakAuras; *Smart Group*'s Auto-Clone in a Dynamic Group without *Group by Frame* keeps to your party); the raid's copies are made the first time you are in a raid out of combat. *Ignore Self* follows your raid index, and *Ignore out of checking range* is applied. Sounds on show / hide play per member through the game, also in combat: Auto-Clone (not for *All*) on each member's gain and loss, '> 0' on each gain, '< 100%' on each loss (a Unit Count on *Raid* or *Smart Group* in a raid stays silent, as 40 members would). Some groups have no place for such a display, and a Progress Bar's copies are not drawn at their members' places (see [What is lost](#what-is-lost)). |
| **Spell cooldowns**: *Show: On Cooldown*, *Not on Cooldown* or *Always*, conditions on *On Cooldown* and *Is Ready*, and the **global cooldown** | Exact, in combat too: whether a spell is ready is a field Blizzard left readable. The time left, the charges and the count are secret in combat; they are shown there, but not checked (see [Shown, but not checked](#shown-but-not-checked)). |
| **Conditions on secret state** — e.g. *Is Ready (Secret)* → *Alpha (Boolean)* | The secret boolean goes straight to the game (`C_CurveUtil.EvaluateColorValueFromBoolean` turns it into the alpha or colour); the addon never sees it. |
| **Range gate** on engine-driven displays — *only while the spell is in range of the unit* (e.g. Serpent Sting missing **and** target within 8–35 yd; not in a Dynamic Group sorted by the time left) | `C_Spell.IsSpellInRange` answers with a plain boolean on Forever, in combat too, and honours the spell's own min/max range. Sampled 5x per second; the display's own alpha, conditions and animations still apply on top. |
| **Filters and conditions on health, mana, rage, focus and energy** — a "LOW HEALTH" text below 35%, an icon while your target is below 20%, a mana bar that turns red below 20% and is gone while it is full, an icon that is grey until you have the rage for it | The game keeps these amounts secret, your own too, so the game compares them: `UnitHealthPercent` and `UnitPowerPercent` take a curve with a step at each of your thresholds and hand back a secret alpha or colour for the display. What can depend on them: [Health and resources](#health-and-resources). |
| **Resource bars and text** (mana, rage, energy), plus *hide while full*, *hide at or above / below X%* (a "LOW MANA" text, also on Textures and Progress Textures) and *colour below a threshold* | The values are secret, even your mana out of combat. The engine draws them, and `UnitPowerPercent` with a curve lets the game make the comparison and hand back a secret alpha or colour. |
| **Five Second Rule** timer for mana users | Started by your own mana-costing casts (spell id and cost are readable); regen resumes exactly 5 s later. |
| **Debuffs on you** (Weakened Soul, Forbearance, Recently Bandaged ...) | Blizzard does not let an addon's aura display pick debuffs on friendly units by spell, in combat or out (a few never-secret ones excepted). So such a display stays with WeakAuras, which sees the debuff out of combat only, and EverAuras says so. With *Match debuffs on you by their properties* (Display tab) it learns the debuff's fingerprint (duration, dispel type and the flags Blizzard does allow) the first time it lands on you out of combat and matches on that, marked as an approximation. |
| **Auras by dispel type** — *a poison on me*, *a Magic debuff on me* (or on your pet or a group member), *a Magic buff on my target* (Purge / Dispel Magic), *stealable*, *boss debuff*, *cast by a player* — without naming a spell (*Show On: Aura(s) Found*) | The trigger's *Debuff Type*, *Is Stealable*, *Is Boss Debuff* and *Cast by a Player Character* become the aura container's dispel-type and flag filters, which Blizzard applies to every aura, also to debuffs on you. The engine draws the matching aura with its own icon (or your *Manual Icon*). |
| **Sounds on show / hide** that play when the aura comes or goes, also in combat | An engine-driven display's WeakAuras state never changes, so its sounds are handed to the game (`C_UnitAuras.AddAuraSound`), which plays them itself when the aura is added or removed. It takes a renewed aura for one that is removed and one that is added, so the sounds for auras on you are EverAuras' own outside of fights, where it can read them; elsewhere your own cast and a loading screen take the sounds they would set off away for a moment. Sounds need spell ids: displays by dispel type use the spell lists taken from the game's own spell tables (`tools/gen_dispel_data.py`, `ForeverDispelData.lua`) plus every typed aura EverAuras could read out of combat. The game clears them on a `/reload` (EverAuras checks, and removes any it finds kept), and takes new ones at once, also in combat and in instances, but none in a boss fight: there the display keeps the ones it has and asks again later. |
| **Countdown numbers on aura icons** match Blizzard's buff frame | The Cooldown swipe's own numbers round up; aura icons get a countdown formatter that rounds down like the buff frame (minutes over 90 s). Spell cooldown icons keep the action-bar style. |
| **Masque** can stay loaded — it only matters for Icons: an Icon can be engine-driven once it, or all of EverAuras, is disabled in Masque's *Skin Settings* (then `/reload`) | Masque skins only Icons, and its skin sits on WeakAuras' own button, which the engine's icon is not. An Icon that Masque does skin stays with WeakAuras, blind to auras in combat, and says so on its Display tab. |
| **Imports** from WeakAuras, M33kAuras and **ForeverAuras**, also auras whose custom code calls old API names (`GetItemInfo`, `GetSpellInfo`, `GetSpellCooldown`, `GetCurrencyInfo` ...) | The Forever client ships no deprecated-API fallbacks. Inside aura code only, a missing old name falls back to its modern `C_Item` / `C_Spell` / `C_CurrencyInfo` home with the old return values; a real global always wins. Auras exported from current M33kAuras (internal version 90) import too. ForeverAuras strings (their own data version 91) are brought onto EverAuras' data at import: their aura trigger becomes the Aura trigger (drawn by the engine), their flow groups Dynamic Groups, and their class load *Class*; one chat line names what has no counterpart here. Only the aura data is translated. A trigger of a kind EverAuras does not have, such as *Range Check*, checks nothing here; the Display tab names it. |
| **Plain data**: spell usable (incl. reactive abilities such as Overpower or Mongoose Bite), spell in range, item cooldowns, weapon enchants, your swing timer, your own and your pet's casts, combat, talents, whether your target can be attacked | Addons may read these, in combat too, so WeakAuras' own triggers work, alone or next to an Aura trigger. |
| **Casts of other units** (target, focus, a boss, nameplates, group members): the cast's name, icon and progress | The game keeps them secret, out of combat too, but a *Cast* trigger can hand them to the display unread, the progress as a duration object. So a cast can be shown, but not checked: leave the filters on its name, spell ID, time and *Interruptible* unticked (see [Shown, but not checked](#shown-but-not-checked)). |
| **Crowd Controlled** — a display while you are stunned, feared, silenced, rooted or otherwise crowd controlled, with the game's own text (`%n`: "Stunned", "Rooted" ...), the spell, its icon and the time left (swipe, bar, `%p`) | The game keeps the details of a crowd control secret from addons, but not how many are on you. The trigger hands the details to the display as they are, the time left as the game's duration object, so nothing is compared. Which kind of crowd control it is cannot be read: with *Specific Type* ticked the display does not show, whatever type or *Interrupt School* you pick, and with *Inverse* it shows only while no crowd control is on you. Conditions on *Specific Type*, *Interrupt School*, *Name* (the game's text), *Spell Name*, *Spell Id*, *Remaining Duration* or *Total Duration* do not match. |
| Everything **M33kAuras** brings to Forever: Talent, Game Mode (PvE, PvP, RP, Hardcore), PvP Flagged and On Taxi loads; the Talent Known trigger; Character Stats, Totem and Threat triggers as far as the game lets addons go (see [Shown, but not checked](#shown-but-not-checked)); an encounter browser for Forever's dungeons and raids; a list of the auras, cooldowns and casts Blizzard keeps readable in combat (*Browse never-secret auras*) | Upstream's own Forever support. EverAuras is rebuilt on top of it (`tools/UPSTREAM`), and its patches only add what upstream does not do. |

### Health and resources

The game keeps the health, mana, rage, focus and energy of everybody secret, your own too, in combat and out of it.
EverAuras never learns them. It hands the game your thresholds, and the game answers with an alpha or a colour that goes
straight onto the display. So WeakAuras' own settings on these amounts work, also in the auras you import:

- **Filters** on the *Trigger* tab: *Health*, *Health (%)*, *Health Deficit*, *Power*, *Power (%)* and *Power Deficit*,
  for you, your pet, your target and focus, group members, bosses and nameplates
- **Conditions** on them. They change the alpha, the colours, *Desaturate*, and which texts, borders, glows, ticks and
  textures of a display show, also inside *All of* and *Any of*, after an *Else If*, together with *In Combat* and other
  checks, and by whether such a trigger is active

What only the game knows has its limits. The Display tab names the ones you meet:

- An amount instead of a percentage (*Health* below 500) needs the unit's maximum, which the game does not tell for
  creatures, NPC companions included. For those use *Health (%)* and *Power (%)*. A filter on an amount of a resource
  works for you, your pet and the players of your group
- The game can put two such amounts together, such as your mana and your target's health, to hide a display when either
  of them says so (put the condition that hides it last; *Hide by the resource* counts as one amount). It cannot show or
  dim one when either does: make a display for each. A colour, a text or any other part of the display can depend on one
  amount
- A condition on them cannot change a size, a position, the words of a text, a glow's own colour or the colours of a bar
  with a gradient: use two displays with opposite filters for that. Nor can it play a sound, send a message or run code.
  On a display for an aura, only the alpha and one glow of what the game draws can follow it (see
  [What is lost](#what-is-lost))
- Only the game knows when a display with such a filter is seen. So it is without sounds, messages and glows on other
  frames, and its custom code, its *Start* and *Finish* animations and *Since Active* go as they would without the
  filter. (A sound file on a display that shows an aura the game draws still plays as the aura comes or goes.) In a
  Dynamic Group its place stays open while it is hidden, it does not count for the *Limit*, and the border of a group
  does not come up for it alone. Its tooltip (*Tooltip on Mouseover*) comes up under the mouse also while it is hidden
- With *Any Triggers* or a *Custom Function* such a filter works beside other triggers (rage below 20%, or in combat),
  but not where either of two amounts is enough, under a `not`, or beside an Aura trigger. One on a resource does not
  work there in a Dynamic Group either, nor on a display with actions, sounds or *Start* and *Finish* animations, nor in
  front of a trigger of another kind, such as a spell's cooldown (put it behind that one, or pick a trigger under
  *Dynamic Information*). A filter that the display never shows without, such as the third trigger's in
  `(t[1] or t[2]) and t[3]`, works in all of these. Where a filter does not work, one on health is skipped and one on a
  resource never matches
- A trigger on several units, such as *Nameplate*, has to be the one picked under *Dynamic Information*
- With *Any Triggers* a bar or a text shows the amount also while only another trigger shows the display. And where a
  trigger behind it is on several units, the display shows once and not on each of them: pick that trigger under *Dynamic
  Information* for that
- A unit without the resource counts as one at 0%. Tick *Only if Primary* to leave those out
- *Model* displays take no such filter. A Model inside another display hides with it, but goes by only one amount where
  two can hide the display (*Hide by the resource* counts as one)
- The cooldown swipe of an Icon does not show such an amount: a Progress Bar, a Progress Texture or a text does

### Shown, but not checked

Some values stay secret from every addon on Forever. A display can still show most of them, because the game draws
them, but EverAuras cannot check them: a filter on one is skipped or never matches, a condition on one never matches.
(Health and resources are different: the game compares those itself, see above.) The Display tab says where that happens to
you. A few spells are exceptions: *Browse never-secret auras*, *cooldowns* or *casts* in the trigger options lists them.

| Value | What to expect, and what to use instead |
|---|---|
| **Absorbs, heal absorbs and alternate power** of any unit, your own too, at all times | A bar, a ring or a text shows them. A filter on absorbs is skipped, one on alternate power does not match, and conditions on them never match (combo points are readable). |
| **Casts of other units**, at all times: which spell it is, whether it can be interrupted, the time left | A *Cast* trigger shows every cast of the unit. With *Name(s)*, *Exact Spell ID(s)*, *Interruptible* or *Remaining Time* ticked it shows only the few spells Blizzard leaves readable. |
| **Your spells' cooldowns**, in combat: the time left, the charges, the count | Swipe, countdown and count are shown, and *On Cooldown* and *Is Ready* can be checked; a spell with charges counts as ready there while it has one left. *Remaining Time*, *Spell Count* and the *Charges* of a spell that has them cannot be checked. |
| **Totems**, in combat: which one it is, the time left | Pick the totem by *Totem Number* (one for each element): that shows it there too, with its icon and time. A trigger by name, icon, spell ID or *Remaining Time* does not show there. |
| **Your stats**, in combat | Some, such as *Stamina* or *Armor*, can still be shown; those WeakAuras has to calculate (attack power, crit, hit, haste ...) stay empty. Filters and conditions on your stats do not match. |
| **The amount of your threat** with Unit *Boss* | The game can keep it secret; a filter on *Threat Percent*, *Raw Threat Percent* or *Threat Value* then does not match. *Aggro* and *Status* still tell whether you have aggro, and with the boss as your target all of it can be checked. |
| **Names, NPC IDs and classes** of creatures, in dungeons and raids, in combat or out | A filter on one does not work there: it matches no creature, or every one if it only excludes an NPC ID (`-721`); in the open world it works. Hostility, level and classification can be checked everywhere. |
| **Whom another unit targets**, in dungeons and raids | *Unit is Unit* on a unit such as `targettarget`, and a filter on the target of a caster, do not match there. |
| **Who is away**, in boss fights and PvP matches | *Afk* and *Do Not Disturb* of *Unit Characteristics*, and *Is Away from Keyboard* of *Conditions*, match neither yes nor no there. |
| **Chat**, in dungeons, raids and PvP matches | The game can keep it secret; a filter on the message or the sender then does not match. |
| **Raid marks**, and whether a unit is *In Range* | Never told to addons. A filter that an imported aura still has is skipped. |
| **The combat log** | Addons get none of it: *Combat Log* triggers, *Multi-target* and custom code on `COMBAT_LOG_EVENT_UNFILTERED` never fire. Use *Spell Cast Succeeded* for your own casts and *Spell Usable* for abilities such as Overpower. |

Custom code may show such a value, and health and mana too, but it stops with an error when it compares it or calculates
with it. EverAuras then names the aura and the code.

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
   If the game is running while you update EverAuras, restart it afterwards: a `/reload` does not find new files.
   Upgrading from 0.4.0 or earlier: delete the `M33Auras` and `WeakAuras` folders those zips added, if the
   addon list calls them "EverAuras Settings Migration" (other addons use the same folder names).
3. In game: `/ea` (or `/everauras`, `/wa`).
4. After a game patch: `/ea check` says whether everything the engine draws with is still there in the new
   game build (one line per feature, and a last line to paste on Discord); it also runs by itself once after
   a new build. `/ea engine off` turns the engine off (after `/reload`), `/ea engine on` back on.
5. `/ea blind` lists your displays that are blind in combat, and why, so that an imported pack can be put right
   before a raid: those loaded or on standby on this character, with `/ea blind all` every one that can load, with
   `/ea blind <part of a name>` a display or a group. It also names the ones that are blind in part, the ones that
   wait for a spell EverAuras has not seen yet, and the ones that run custom code, which it cannot judge. It answers
   during a fight too. Click a name to open it in the options, where such displays have a yellow triangle in the list.
   After an import, a line in chat says how many of the new displays are blind, if any.

Nothing else is needed on build 1.60.1.70009 or newer. Earlier beta builds wrote SavedVariables on
logout but never read them back; `tools/sv_bridge.py` (with `start_sv_bridge.cmd`) worked around that
and is kept only for anyone stuck on an older build.

Every release is built by `tools/rebuild_everauras.sh` from the upstream commit pinned in
`tools/UPSTREAM` and the upstream release (for the bundled libraries) pinned in `tools/UPSTREAM_RELEASE`,
and packed by `tools/make_release_zip.py`; build from source (below) to get the same thing.

## Build from source

The repository does **not** vendor WeakAuras. The build script downloads the upstream release and source
that `tools/UPSTREAM_RELEASE` and `tools/UPSTREAM` name, applies our patches, renames everything to EverAuras
and installs it into the folder you name:

```bash
EVERAURAS_ADDONS="<path to Interface/AddOns>" bash tools/rebuild_everauras.sh
# EVERAURAS_UPSTREAM="<commit|tag|branch>"       another upstream source than the one in tools/UPSTREAM
#                                                 (without that file: the latest main)
# EVERAURAS_UPSTREAM_RELEASE="<release tag>"      another release for the libraries than the one in
#                                                 tools/UPSTREAM_RELEASE (without that file: the latest)
```

Requirements: Git Bash, `git`, `gh` (logged in), `curl`, `unzip`, Python 3.

Why this shape: every change we make is either an *anchored patch* (`tools/forever_patches.py`,
`tools/engine_hunks.py`) or a *new file* (`tools/forever_files/`). So upstream fixes stay pullable: name a newer
upstream commit and run the script again. It prints every anchor that moved, and **stops** before installing
anything when a key part of the engine did not land. `tools/apply_engine_to_installed.py` applies the same hunks
to an already-installed copy of the same version without a full rebuild; a copy they do not fit stays as it was.

## How it works

The Forever client declares, for every API, whether a tainted (third-party) caller gets real
values, secret values, nothing, or an error. Under the *Combat* addon restriction, every aura getter
either throws or returns nothing, so an addon can never learn whether a debuff is on the target (a few auras
Blizzard never hides excepted).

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
  code, in combat too.
- **Secret booleans** can drive alpha, desaturation and colour through the boolean-aware setters
  the client allows tainted code to use.

### What the engine does not draw

Such a display stays with WeakAuras. It works out of combat, but in combat WeakAuras cannot see auras (apart from the
few the game never hides): an *Aura(s) Found* or *Aura(s) Missing* display hides, an *Always* one looks as if the aura
were not there, and one that counts (*Match Count*, *Unit Count*) finds nobody, so one set to none or to fewer than a
number shows although the aura is there. The Display tab says *Not engine-driven* and why, and `/ea blind` lists such
displays. These are:

- **Units**
  - *Boss*, *Nameplate*, *Soft Enemy*, *Soft Friend* or *Multi-target*, or a *Specific Unit* other than `player`,
    `target`, `focus`, `pet`, `party1` to `party4` and `raid1` to `raid40` (so no target of target, mouseover, single
    boss, party pet or player's name)
- **Which aura**
  - *Aura Type: Buff/Debuff* (make one display for each), or *Own Only* set to *Not Own Only*
  - A debuff by name or spell ID on your pet or a group member (use *Debuff Type* without names), or on you while
    *Match debuffs on you by their properties* is off
  - The name of a buff, or of a debuff that is not one of your spells, until EverAuras has seen that aura once out of
    combat (an ID under *Exact Spell ID(s)* works at once)
  - *Debuff Type* *None* together with other types
  - *Name Pattern Match* with a pattern (on every *Show On*), *Auto-Clone* on one unit (WeakAuras ignores it on
    *Aura(s) Missing*), and *Ignored Name(s)*, *Ignored Exact Spell ID(s)*, *Total Time*, *Tooltip Pattern Match* and
    *Tooltip Value* where WeakAuras checks them (*Aura(s) Found*, and party and raid auras)
- **Show On**
  - *Match Count*; *Aura(s) Missing* on Progress Bars and Progress Textures
  - *Always* on Progress Bars, Progress Textures and Texts with the aura's values (a Texture, a Stop Motion, a Model or
    a plain Text on *Always* shows all the time and needs no engine)
  - *Aura(s) Missing* or *Always* on a trigger without spell names (any buff or any debuff; *Debuff Type* is offered
    only on *Aura(s) Found* and on party and raid auras)
- **Remaining Time and Stack Count**
  - *Remaining Time* on anything but an Icon: use a condition on *Remaining Duration* that sets the *Alpha* to 0 (not
    on party and raid auras, whose conditions on the time left are not drawn)
  - *Remaining Time* with `=` or `!=`, or next to a *Stack Count* on the same trigger; *Stack Count* with `!=`, or
    above 100 stacks
- **Several triggers** (*Required for Activation*)
  - *Any Triggers* with a trigger that is not an Aura trigger; a *Custom Function* that does not come down to "every
    other trigger, and any of the Aura triggers", or that has more than 8 triggers
  - *Any Triggers* over several Aura triggers, other than for the time-left and refresh icons above (whose Aura
    triggers watch one unit). To show a display while any of several auras is up, list them all in one Aura trigger
- **Text displays**
  - Any value other than `%p`, `%t`, `%s`, `%n` and `%i`, so also custom text (`%c`) and another trigger's values
    (`%2.p`)
  - `%p`, `%t` or `%s` on *Aura(s) Missing*; the stacks twice, the time on both sides of the stacks, or `{ }` next to
    the time; `%n` among other words, or `%i`, unless the trigger tracks exactly one spell
- **Other display types**
  - Progress Textures with a value under *Set Minimum Progress* or *Set Maximum Progress*, or with a *Progress Source*
    other than the aura's time, and circular ones with an atlas instead of a texture file
  - Stop Motions with *Animation Mode* *Forward* or *Progress*, an *Animation Start* above 0%, or a texture that is not
    one sheet of rows and columns; Models of a unit
  - The refresh icon's pair of triggers on anything but Icons, Textures and Stop Motions
  - *Empty Base Region* displays, Icons that Masque skins, and any display whose *Let the game engine draw this aura*
    (Display tab) is off

*Several auras at once* and *Party and raid auras* have limits of their own, in the next list.

### What is lost

On a display the engine draws, these settings of WeakAuras do not work, or not as you may expect. The Display tab names
most of the ones you use.

- **Conditions and texts**
  - Conditions on the aura other than *Stacks* and *Remaining Duration* (and, on *Show On: Always* icons, *Aura(s)
    Found*): WeakAuras gets no aura data there, so they do not match (one on *Active* is always true, one on the name
    or a count always sees the same)
  - Texts with other values than `%p`, `%t`, `%s`, `%n` and `%i` (`%affected`, `%unaffected`, `%role` and `%roleIcon`
    stay empty)
  - Conditions on *Stacks* or *Remaining Duration* on icons with a *Remaining Time* trigger; and except on *Show On:
    Always* icons, *Remaining Duration* at a second time on one display, or together with a *Stack Count* or
    conditions on *Stacks*, and such conditions that combine several checks (*All of*, *Any of*) or compare the time
    with `!=`
  - Such conditions that need more than four looks or compare the time with `=`, and the changes they make besides the
    look (a size, a position, a sound). One that is not drawn, or that changes nothing, does not hold back an *Else If*
    behind it
  - Such conditions beside others, such as *In Combat*: an *Else If* between the two does not count, their alphas are
    multiplied (0.5 and 0.5 make 0.25), and they cannot make the display brighter than the *Alpha* of the Display tab.
    Where one on health or a resource would come out wrong that way, the alpha does not follow it. A text of your own
    words that both change follows only the others, one with the aura's time or stacks only the conditions on the aura.
    A border, a glow or a text of your own words that the others change is not dimmed along with the display. (For
    *Show On: Always* icons see below)
  - Conditions on something else than the aura (*In Combat*, another trigger): of their changes only the alpha, the
    size and the position reach what the game draws (in a packed Dynamic Group only the alpha, in one sorted by the
    time left and on the members' unit frames none). For another look, duplicate the display and let that trigger or
    the Load tab decide which of the two shows
  - Conditions on health or a resource: of their changes only the alpha and one glow reach what the game draws, the glow
    only where no other is on. On party and raid displays, on icons that show for the time left, and on displays with a
    *Stack Count* or conditions on *Stacks* or *Remaining Duration* only the alpha does, in a group sorted by the time
    left and on the members' unit frames nothing. For another look, use two displays with opposite filters on the amount
  - On *Show On: Always* icons, what conditions on the aura do to a size, a position, a Texture, Model or Tick on the
    icon, or a text that only WeakAuras can write (`%c`, another trigger's time, one that is rotated or moved more than
    150 px): with the aura you see those as without it. A condition that asks for the aura and for something else at
    once (such as *In Combat*, also by an *Else If*) does nothing while the aura is there, and an aura without an end
    counts as one with more time left than you ask for. Where something else gives the icon its colour, its picture or
    its cooldown swipe (*In Combat*, another trigger, custom code), it can be brighter with the aura than without it,
    but not fainter
  - A second text with the aura's time or its stacks on one display (EverAuras draws one of each), and texts with words
    around the time or the stacks on *Aura(s) Missing* displays and on icons that show for the time left
  - The rotation and the fixed width of texts with the time, the stacks or, on bars and textures, the name (they are
    drawn upright, at their own width), the *Number* format of `%s`, and a line break between the time and the stacks
    in one text (it becomes a space)
  - Static sub-texts that are rotated, that a condition WeakAuras applies itself changes or the display's
    custom code may write, that are moved more than 150 px by their *X Offset* or *Y Offset*, or that have a
    colour code, an atlas, a line break, `{ }` or `%` on an icon shown while the aura runs out (they stay
    WeakAuras' own and show whenever WeakAuras shows the display), and the part of a static sub-text more than
    300 px past the display (it can be cut there)
- **Which aura it shows**
  - The icon, the time and the stacks are always the Aura trigger's, also where *Dynamic Information*, the *Icon
    Source* or the *Progress Source* names another trigger (a *Manual Icon* is kept), and the swipe and the bar always
    run over the aura's own duration, whatever *Set Minimum Progress* and *Set Maximum Progress* say. The exception:
    stacks with other words (`%s left`) and a second text with the time or the stacks stay WeakAuras' own where the
    trigger under *Dynamic Information* has such a value itself (an item's count, for example), and show that one
  - *Preferred Match*: when several auras match, the game picks the one it shows
  - A debuff by name or spell ID on a friendly target or focus, and a buff by name or spell ID on an enemy or neutral
    one: the game lets addons pick auras by spell only the other way round, in combat or out, so such a display finds
    nothing there, and an *Aura(s) Missing* one shows. *Debuff Type* and *Is Stealable* without names work on both
  - *Show If Unit Does Not Exist* on an *Aura(s) Found* trigger: nothing is drawn while the unit is not there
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
  - *Main* animations move WeakAuras' own display, and the engine's drawing with it: their rotation and colour are not
    seen, in a packed Dynamic Group neither their slide and zoom, and in one sorted by the time left and on the
    members' unit frames nothing of them
  - The rotation and colour of *Start* and *Finish* animations, and any timed in % of progress (*Time in:
    Relative*); a fade or zoom that does not run straight is played straight
- **Borders, glows and other sub-elements**
  - A border that goes with the display: on refresh icons, on a group trigger's icon at the display's own place for
    someone who lacks the aura (*Unit Count* '< 100%', or *Auto-Clone* with *Show Matches for: Unaffected* outside a
    Dynamic Group), and on Icons and Progress Bars whose border a condition WeakAuras applies itself changes. There
    WeakAuras' own stays, and it also shows while nothing is drawn. Packed or sorted in a Dynamic Group, the engine's
    border is drawn instead, without that condition's changes (one that such a condition switches on is WeakAuras' own,
    where WeakAuras places the display, not in the row). Where such a condition changes the border of a group trigger's
    display, the members' copies draw none: there is only WeakAuras' own, at the display's own place (in a row the first
    member's place, on unit frames none at all)
  - A bar's border on a Tick's area: it stays WeakAuras' own, and is hidden in a group sorted by the time left
  - Conditions on the border in a group sorted by the time left (every frame has the first child's border)
  - WeakAuras' order of sub-elements, in a few places. The texts the engine draws lie together, where the last of them
    stands in the list. The glow lies above the border and the texts on a display with a *Start* animation, on one for a
    missing aura whose glow health or a resource switches on, and on the copies of *Auto-Clone* for *All*. What the
    engine draws lies on the icon or the bar also when it is listed before *Background* (on a bar, before *Foreground*).
    The copies for the members of your group keep the order of up to three elements. In a group sorted by the time left
    the time lies above all of an icon that has a *Start* animation, or that changes its colour or its glow by the time
    left. Sub-elements that stay WeakAuras' own lie above all the engine draws (behind the display, if they are listed
    before *Background*) on a display with a *Stack Count* or *Remaining Time*, with conditions on them, with a *Start*
    animation, with a group trigger, for a missing aura or for several auras at once (*All Triggers*)
  - In a WeakAuras group without *Flat Framelevels*: an engine-driven display's texts, border and glow, the sub-elements
    that stay WeakAuras' own, and the copies of a group trigger can lie over a later child of the group where they
    overlap
  - The border of Textures, Progress Textures and Models, of an icon shown only for the time left, of the
    "missing or about to run out" icon, and of an icon with a glow for its last seconds whose border a
    condition WeakAuras applies itself changes: WeakAuras' own is hidden and the engine draws none (where
    the border is off on the *Display* tab and such a condition turns its *Visibility* on, WeakAuras' own
    shows, also while nothing is drawn)
  - A glow or a text that a condition WeakAuras applies itself switches on (for example one on *In Combat*): it stays
    WeakAuras' own and shows also while nothing is drawn (a text with the aura's time or stacks stays hidden, unless the
    condition gives it other words). Switch it on on the Display tab instead
  - A second *Glow* on one display (the first one that is on is drawn). On a bar, one with *Glow Anchor: Foreground*
    goes around the bar, not around its moving fill
  - WeakAuras' own Texture, Model and Stop Motion sub-elements (they show whenever WeakAuras shows the display), and
    Circular Texture, Linear Texture and Tick sub-elements that follow the aura's time (the textures do not move, the
    Tick is not shown)
  - *Show Spark* on Progress Bars, *Slanted* ends on Progress Textures (drawn straight), and, where the game's cooldown
    swipe draws a full circle, *Desaturate*, *Blend Mode* and *Texture Rotation* on the part that sweeps
  - *Colour below a threshold* on Icons and Progress Bars: it colours WeakAuras' own icon or bar, which is hidden while
    the game draws the aura (*Hide by the resource* works, but not in a group sorted by the time left or on the
    members' unit frames)
- **Dynamic Groups**
  - Groups that stagger their children, grow in a circle, a grid or by custom code, use *Group by Frame* (for
    party and raid auras, see below) or a *Center, then alternating ...* order, sort them in a hybrid or
    custom way, or are centred with a negative *Space*: WeakAuras lays them out itself, with a place for every child
    whether its aura is there or not
  - Groups with a child that cannot pack: a cooldown or any other display the engine does not draw, a *Show On: Always*
    icon, an *Aura(s) Missing* display, one with a *Stack Count*, one that needs several auras at once, a party or raid
    aura, or one with a sub-element other than texts, glows and borders (a Tick, a Texture ...). WeakAuras lays out the
    whole group the same way
  - A *Limit* below the number of children that can load, unless the group is sorted by the time left: WeakAuras counts
    every child the game draws as shown, so the first ones take all the places, and the others get none even while
    their aura is up
  - *Group by Frame: Nameplates*: nothing of a display the engine draws is seen there. With *Group by Frame: Unit
    Frames*, one on yourself is seen only where a party or raid frame shows you, not at the game's own player frame
  - In a group sorted by the time left, every child is drawn in the first one's look, with its *Remaining
    Duration* conditions but each with its aura's own icon (no *Manual Icon*), and *Animated Expand and
    Collapse* is not played; a child that looks different (size, colour, zoom, sub-elements ...) keeps the
    group from being sorted, and so do vertical Progress Bars, an aura picked without a spell (by *Debuff Type*), a filter
    on health or a resource, and a first child whose time text names its spell (`%n: %p`)
  - In a group sorted by the time left, *Remaining Duration* conditions that change more than the colour, the glow and
    the `%p` text's colour; on Progress Bars all but those that only colour the `%p` text; and every one of them when
    the first child shows the time and the stacks in one text (`%p (%s)`)
  - Static sub-texts, and ones with the stacks, that show the spell's name or icon, in a group sorted by the time left
    whose children track different spells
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
  - A display stays with WeakAuras if it has a *Unit Count* other than '> 0' and '< 100%', neither a *Unit Count* nor
    *Auto-Clone* (how a new trigger starts), *Auto-Clone* with a *Unit Count* other than '> 0' (for *Unaffected* and
    *All* with any), *Remaining Time*, a *Stack Count*, the class / role / name / hostility filters or *Include Pets*
    with a choice made, or *Match Count* or *Match Count per Unit* with a count. So does '< 100%' or *Unaffected* on
    Progress Bars and Progress Textures, and without spell names. A filter WeakAuras itself does not apply (ticked
    without a choice or a count, or left ticked where WeakAuras no longer shows it, such as *Filter by Npc ID* after a
    change of unit) changes nothing
  - *Auto-Clone* for *All* members stays with WeakAuras other than on Icons, Textures and Stop Motions in a Dynamic
    Group without *Group by Frame* or with *Group by Frame: Unit Frames*, and where a condition on *Aura(s) Found*
    changes more than the colour and the desaturation (and, on unit frames, the alpha) or shares an *Else If*, *All of*
    or *Any of* with other checks
  - Conditions on stacks or the time left, and sounds on a *Unit Count* on *Raid* or *Smart Group* in a raid and on
    *Auto-Clone* for *All* members
  - A *Unit Count* display in a Dynamic Group with *Group by Frame*, and an *Auto-Clone* one in a group with *Group by
    Frame: Nameplates* or *Custom Frames*: nothing is drawn (with *Custom Frames*, usually: it depends on your anchor
    code), nor is a display *Anchored To: Unit Frames*
  - A Progress Bar's *Auto-Clone* copies in a Dynamic Group are not drawn at the members' places: in a row the bars of
    all members lie on the first place, on top of each other, and on unit frames only a glow is there, around an empty
    spot. Use an Icon or a Texture
  - Static sub-texts on a group trigger's display: the members' copies draw none, so WeakAuras' own shows at
    the display's own place whether or not anyone has (or lacks) the aura; for *Auto-Clone* in a Dynamic
    Group without *Group by Frame* that is the first member's place only, and with *Group by Frame: Unit
    Frames* they never show. On Icons the aura's name (`%n`) is such a text, too
  - With a *Unit Count*, the members' copies lie on each other at the display's place: on a Progress Bar the
    others' fills and texts show through the top one's see-through background, and see-through or soft-edged
    borders grow stronger with every copy shown
- **Other triggers**
  - In a group sorted by the time left, each child's own other triggers (such as *In Combat*): the row shows
    the auras of all its children while any one child's triggers allow it (give them all the same ones). A child's
    own alpha, range and resource options do nothing there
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
- **Actions and sounds**
  - *On Show* and *On Hide*: a chat message, text-to-speech and a glow on another frame are not run, since WeakAuras
    does not know when the aura comes or goes; a sound file is played by the game itself. Custom code runs when
    WeakAuras shows or hides the display (as it loads, as you take a target, as its other triggers allow), whether the
    aura is there or not
  - A condition with a sound, a message, code or a glow on another frame runs when its own check becomes true, such as
    *In Combat*, whether the aura is there or not
  - The game plays a sound once as the aura comes or goes, without *Loop* and *Repeat After*, also while the display's
    other triggers hide it. It does not know whose aura it is: on an *Own Only* display the sound can also play for
    someone else's. And it takes a renewed aura for one that goes and one that comes: in a fight the sound for a gained
    aura plays again each time; the one for a lost aura stays quiet when you renew it yourself (on party and raid
    displays not always), and plays when somebody else does
  - For auras on you all this is so in fights only. Outside of them EverAuras plays the sounds itself: only for yours on an
    *Own Only* display, none for a renewed aura, and what came or went while the display was hidden as it shows again
  - Not played at all: a sound given by *Sound Kit ID* (pick a sound file), every sound of an icon shown only for the
    time left (no aura event marks the moment the time left crosses the limit) or of a display that needs several auras
    at once, every sound on a refresh icon without a *Stack Count*, and the *On Hide* of a refresh icon or a *Unit Count*
  - The *On Show* sound of the "missing or about to run out" icon as the aura starts to run out: the game plays
    it only as the aura goes
  - A display that its Load tab loads only in a fight (such as *In Combat*): from its first load after a login on, the
    game plays its sounds outside the fight too (for auras on you only between the fights of a PvP match)
  - A *Show On: Always* icon keeps all its actions and sounds, *Loop* included: WeakAuras runs them when it shows or
    hides the display, as it would without the engine, not as the aura comes or goes
- **Other**
  - *Fetch Tooltip Information* and *Fetch Raid Mark Information* on WoW: Forever, with or without the engine:
    this version of WeakAuras reads aura tooltips only on Retail (it checks the interface number, and Forever's
    is 16001) and looks up no raid marks, so `%tooltip`, `%tooltip1` to `%tooltip4` and `%raidMark` stay empty,
    conditions on the tooltip's values never match, and no aura passes *Tooltip Pattern Match* or *Tooltip Value*
  - The cooldown swipe, stack count and desaturation on an icon while it shows for the time left (*Remaining
    Time*, also in the "missing or about to run out" icon)

If you pause EverAuras before a fight and resume it during the fight (Shift-Click on its minimap or Addon
Compartment icon), or have its options open as a fight begins without you (somebody else pulls the boss), the game
takes over the displays again only when the fight ends. Until then WeakAuras draws them itself: they are on the
screen all the time, with the aura or without it, and have no countdown and no stacks. As it takes over, each *On
Show* sound plays once; after that no sound plays when an aura comes or goes (an *On Show* sound set to *Loop*
repeats until the fight ends; on a *Show On: Always* icon, whose sounds stay WeakAuras' own, it goes on).

Why each of these limits is there is written next to the code that meets it, in `tools/forever_files/`.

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
