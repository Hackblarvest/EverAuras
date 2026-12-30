# Changelog

## 1.5.0 (2026-12-30)

- **Filters and conditions on health, mana, rage, focus and energy work, in combat too.** The game keeps these amounts
  secret from addons at all times, your own too. So a filter on health was skipped (a "LOW HEALTH" display showed all
  the time), one on mana never matched, and conditions on them did nothing. Now EverAuras lets the game do the
  comparing: a "LOW HEALTH" text below 35%, an icon while your target is below 20%, a mana bar that turns red below
  20% and is gone while it is full, an icon that is grey until you have the rage for it. They are WeakAuras' own
  settings, so the auras you have imported do it as they are.
- The filters are *Health*, *Health (%)*, *Health Deficit* (they are back on the *Trigger* tab), *Power*, *Power (%)*
  and *Power Deficit*, for you, your pet and the players of your group, the two percentages also for your target and
  focus, bosses and nameplates. Conditions on them change the alpha, the colours, *Desaturate*, and which texts,
  borders, glows, ticks and textures of a display show, also inside *All of*, *Any of* and *Else If* and together with
  *In Combat* and other checks. On a display for an aura, only the alpha and one glow of what the game draws can follow
  them.
- **So displays that showed all the time, or never, now do what they say**, and so do conditions that asked for health
  together with something else and went by the something else alone. If one of yours looks different after the update,
  look at its *Trigger* and *Conditions* tabs.
- **If the game was running while you updated, restart it.** This version has a new file, which a `/reload` does not
  find. Until then filters and conditions on these amounts do nothing yet, and a line in the chat reminds you.
- EverAuras itself never learns what the game finds. So a display with such a filter is without sounds and messages
  (sound files for an aura the game draws still play as it comes or goes), its place in a Dynamic Group stays open while
  it is hidden, and a condition on these amounts cannot change a size or a position or play a sound. The *Display* tab
  names what does not work on your display and what to do instead, and the README has more under *Health and resources*.
- *Hide by the resource* beside a condition on *Power (%)* that hides the display by the same resource: only the option
  worked until now, so your display goes on as you know it. The option's threshold goes into the condition. Where you
  had switched the option off, the condition no longer hides the display, and one line in the chat names these
  displays.
- On a display that shows an aura the game draws, the *Display* tab now also tells what comes out of conditions on
  *Stacks* or *Remaining Duration* beside others, such as *In Combat*: their alphas are multiplied, an *Else If* between
  the two does not count, a text that both change follows only one of them, and they cannot make the display brighter
  than its *Alpha*.
- **Borders, texts and glows on the icons and bars that the game draws lie on each other as in the *Display* tab's
  list**, as in WeakAuras. Until now a glow could lie under the border and the texts although it comes after them.
- In a Dynamic Group that closes up, the glows on the icons no longer stay away the first time they should show after
  you have changed the group (its *Space*, its *Grow* ...) or updated it by an import.
- The glow on a bar for health, mana and the like no longer goes away when you edit the bar or update it by an import
  (it came back only after a `/reload`).
- A *Pixel Glow* keeps its colour. Once an *Autocast Shine* glow had been on the screen, it mixed with what lies behind
  it: yellow over a pink border came out white.
- *Hide by the resource* now also hides a *Model* that is on the icon or bar.
- On a Texture, or an icon shown for its time left, a border that a condition such as *In Combat* switches off no longer
  comes up after the fight and stands there without the aura.
- `/ea check` also asks whether the game still offers what this needs.

## 1.4.0 (2026-12-22)

- **Icons on *Show On: Always* change with their aura, in combat too.** Conditions on *Aura(s) Found*, *Stacks* and
  *Remaining Duration* now work on them: Slice and Dice grey and faint while it is down, bright while it is up, and red
  and glowing for its last 3 seconds; a glow until you cast a buff; another colour by its stacks. They can change the
  colour, *Desaturate*, the alpha, the zoom, the icon, the glow, the border and the sub-texts, and can be combined
  (*All of*, *Any of*, *Else If*), with up to four looks while the aura is there. Until now the alpha, texts, glow and
  border for a missing aura stayed on all the time (an icon dimmed to 40% stayed dim), and the look for a present aura
  never came. The *Display* tab says what is drawn and names what is not (a size, a position, a sound).
- **So conditions that did nothing until now do what they say.** If an *Always* icon of yours looks different after the
  update, look at its *Conditions* tab.
- **Outside of fights, sounds play only when the aura really comes or goes.** The game takes a renewed aura for one that
  goes and one that comes. So a "buff is missing" display made its sound when you cast the buff again while it was still
  up, when another rank took its place, and after every loading screen. For auras on you EverAuras now plays the sounds
  itself outside of fights, as WeakAuras would: not while another trigger hides the display, and with *Own Only* only
  for your own auras. In fights, and on other units, the game still plays them. There EverAuras keeps the one for a lost
  aura quiet as you renew the aura yourself (on party and raid displays not always), but the one for a gained aura still
  plays each time.
- **Sunder Armor and Expose Armor are ready for patch 1.60.2.** From that patch on the two leave one debuff that they
  share, *Sundered Armor*, instead of their own. Displays set to one of them, by name or by *Exact Spell ID*, find the
  new one too, and nothing changes for you before the patch. The addon list will not call EverAuras out of date that day
  either.
- No more Lua errors from Dynamic Groups that close up when you pause and resume EverAuras in a fight, or open its
  options while you are dead and the fight goes on.
- After a `/reload` in a fight, WeakAuras' own labels, borders and glows on an icon lay under its dark cooldown swipe,
  also after the fight, and a zoom that *In Combat* changes stayed. Not any more.
- In a Dynamic Group that closes up, a border that a condition switches on no longer stands where no icon is.
- In a Dynamic Group sorted by the time left, an *Always* icon now stands where WeakAuras puts one whose aura is
  missing: last with *Ascending*, first with *Descending*.

## 1.3.0 (2026-12-16)

- **The Display tab now says for every display what works in combat, what does not, and what to do instead.** It names
  displays that do not show at all, filters and conditions the game does not let addons check (health, mana, other
  units' casts, the combat log ...), and settings, texts and actions that do nothing on a display the game draws. The
  most important line comes first. Until now it said of every display without an Aura trigger that it works as it is,
  and kept quiet about much that is lost on the others. With a group or several displays selected, it no longer strings
  all their texts together.
- **`/ea blind` lists your displays that are blind in combat, and why**, also during a fight. `/ea blind all` takes in
  the ones not loaded now, `/ea blind <part of a name>` a display or a group; click a name to open it in the options.
  After an import, one line in chat says how many of the new displays are blind, and `/ea check` counts them too.
- **In the options' list, displays that are blind in combat have a yellow triangle**, where they had the blue i or no
  mark at all, as long as this character can use them. A click on it opens the display on its *Display* tab. On a
  group's row, each mark says how many of the group's displays it is about and names the first ones. Picking a very
  large group is faster, too.
- **Icons that grey out while their spell is on cooldown now do so in combat too**, and get their colour back as the
  cooldown ends. The game keeps the time left secret there, and a condition on *On Cooldown* went by the time, so it
  never matched in a fight and such an icon kept its colour. Now it goes by whether the spell is ready, which the game
  does tell (a spell with charges counts as ready there while it has one left). *Show: Not on Cooldown*, *Spell Usable*
  and *Cooldown Ready Event* also notice the end of a cooldown there, even while you do nothing. The *Charges* filter
  on a spell without charges is right in a fight, cooldown icons of spells you do not know stay hidden, and no *Show:
  On Cooldown* icon flashes up for a ready spell as the fight starts.
- **The *Global Cooldown* trigger works in combat**, with its name, icon and swipe, and so does *Show Global Cooldown*
  on the cooldown of a spell.
- **Dungeons and raids: no more Lua errors from names, *Unit is Unit* and who is away, and displays follow a new
  target at once.** The game keeps the names and classes of creatures secret there, who a unit such as `targettarget`
  is, and in boss fights who is away. Triggers that check one of these stopped with Lua errors; now such a check just
  does not match. And a display on your target, your focus or a nameplate did not always notice that it was another
  creature, or that the nameplate was gone; now it does. A mark on the nameplate of your target (*Unit is Unit*:
  *Target*) works there too: it comes with your target and goes when you clear it.
- More Lua errors from secret values are gone, also outside dungeons: from a *Power* trigger on a mob or a group
  member, the *Time in GCDs* format, names in class colour, class filters on nameplates, filters on DBM timers, and
  animations and sub-elements that follow health or power.
- **On Show and On Hide no longer speak out of turn.** On a display the game draws, WeakAuras does not know when the
  aura comes or goes, so a chat message, text-to-speech or a glow on another frame ran when WeakAuras showed the
  display: as you logged in, as you took a target, as a fight started, whether the aura was there or not. They are not
  run there any more, and the *Actions* tab says what works instead: a sound file, which the game plays as the aura is
  gained or lost, also in combat. For a message at the start of a fight, use a condition (*In Combat*, *Chat Message*).
  Custom code, conditions and *Show On: Always* icons work as before. The sound and speech icons in the options' list
  no longer promise what is not played.
- **Sub-texts with the stacks and other words, such as `x%s` or `%s stacks`, are drawn by the game, in combat too.**
  Until now only their words showed, also without the aura. A text that is just `%s` now shows 1 at one stack, as in
  WeakAuras (auras that do not stack show nothing), a text such as `Stacks: %s` leaves the number out at 0, and a
  typed `\n` is a line break. A text with the time and the stacks on two lines is drawn by the game too, but on one
  line.
- **No leftover words of a second text.** A display has one text with the aura's time and one with its stacks. A
  second one, such as `Left: %p` beside `%p`, showed its words without the number, also without the aura; now it is
  hidden, and the Display tab names it. A condition on the *Visibility* of a text or a glow no longer brings
  WeakAuras' own back on top of the game's.
- **Displays that first load during a fight are drawn by the game from that fight on.** One that loads by *Secret
  Restrictions Active*, for example, showed its own icon through the whole first fight after you logged in, whether
  its aura was there or not.
- **On *Auto-Clone* displays, the time and the stacks stand at each member's place**, in a row and on unit frames (not
  on Progress Bars yet). So does the aura's name (`%n`), except on Icons.
- **Dynamic Groups close more gaps.** A *Limit* that the group's children cannot reach no longer keeps it open, nor
  does a child that is not loaded yet or a group first shown during a fight. As in every group that closes up, texts
  only WeakAuras can draw (a custom text, for example) are hidden there now, and the Display tab names them. A group
  sorted by the time left no longer shows displays that are not loaded, and a display you resize while it is hidden
  keeps its place and its texts.
- *Interruptible* on a *Cast* trigger: *Not Interruptible* let every cast of other units through, as the game does not
  tell addons which ones can be interrupted. Now neither setting matches such a cast; untick it to see them all.
- A display on one group member (party1, raid3) goes as that member leaves the group, also in a fight.
- Renaming a group sorted by the time left no longer leaves its old row on the screen.
- `%n` no longer shows the display's own name where the trigger names no spell (*Debuff Type*, for example).
- A trigger of a kind EverAuras does not have, such as an imported *Range Check*, is named on the Display tab, with what
  to do about it.
- Progress Textures with *Set Minimum Progress* or *Set Maximum Progress* ticked but left empty are drawn by the game,
  and so are conditions on the stacks or the time left that had been set to *All of* or *Any of* before.
- The chat notice on *Aura(s) Missing* displays that hide in a fight comes once per session, not once for each
  display.
- The README has two new lists: what can be shown but not checked, and which displays the game cannot draw.

## 1.2.1 (2026-12-11)

- **Spell cooldowns that were already running when you started your computer now show their real time.** The game
  counts time from the moment the computer starts, so such a cooldown (a profession cooldown such as Mooncloth or a
  transmute) begins before zero. With the default *Track Cooldowns* setting (*Auto*), its start reached the display
  without the correction WeakAuras makes for it: an icon showed the cooldown's whole length, standing still
  (Mooncloth "4d"), and `%p`, the *Remaining Time* filter and *Remaining Duration* conditions read about fifty days.
  Set to *Cooldown*, the times were right, but the icon stood still in the same way and *Show: On Cooldown* hid the
  cooldown. Now they read the real time left, the icon counts down to the real end, and *Show: On Cooldown* shows
  such a cooldown. Its swipe runs from the moment the computer started, so it shows more time left than there is;
  the countdown numbers are right. Your auras need no change. Thanks to XC-D for the detailed report
  ([issue #4](https://github.com/Hackblarvest/EverAuras/issues/4)).
- Icons that WeakAuras draws itself (not engine-driven ones) also count down correctly for a long buff that began
  before the computer started: their swipe and its numbers stood still at the whole duration.

## 1.2.0 (2026-12-08)

- **A display can wait for several auras at once, in combat too: Aura triggers combined with *All Triggers* are now
  drawn by the game.** Give a display one Aura trigger per aura and set *Required for Activation* to *All Triggers*:
  an icon while your Bane of Agony, Corruption, Siphon Life and Curse of the Elements are all on the target, one
  while Corruption is on it and Curse of the Elements is not, or one for a buff on you together with a debuff on
  your target. Until now such a display stayed with WeakAuras, blind to auras in combat. The game draws the aura of
  the trigger *Dynamic Information* names (or else of the first Aura trigger), and only while the others match too,
  *Aura(s) Found* or *Missing*, each on its own unit. Texts, conditions, animations, a *Stack Count* and a
  *Remaining Time* work on that one trigger.
- Displays that this makes engine-driven can lose what the engine cannot do, also out of combat: their *On Show* and
  *On Hide* actions no longer follow the auras (sounds are silent), and a text or condition on a second aura does not
  work. While the auras do not match, sub-elements that WeakAuras draws itself (such as a Texture or a Model) stay on
  screen, and in a Dynamic Group the display keeps its place. The Display tab says more. To keep such a display with
  WeakAuras, turn off *Let the game engine draw this aura* there.
- **Engine-driven icons and Progress Bars show the *Manual Icon* you picked.** Until now they always showed the
  aura's own icon while the aura was up, so one picked long ago, also by the maker of a display you imported, may
  appear now; set *Icon Source* (on a bar *Source*) to *Automatic* for the aura's own. In a Dynamic Group sorted by
  the time left, and for a picture from an addon you do not have, the icon is the aura's own. `/ea check` has a new
  line for it.
- **Engine-driven icons no longer show a stray cooldown swipe.** On an icon that takes its time from another kind of
  trigger, such as a spell's cooldown beside an Aura trigger, WeakAuras' own swipe and numbers stood on the empty
  spot while the aura was absent.
- A stack count written with the trigger's number (`%1.s`) is drawn on engine-driven displays, and Progress Textures
  whose *Progress Source* is their Aura trigger's *Timed Progress* are engine-driven. The Display tab now names
  sub-texts with the stacks and other words (such as `x%s`), which stay WeakAuras' own.
- **Progress Bars draw WeakAuras' border with the bar: it no longer frames an empty spot while the aura is absent,
  and bars packed or sorted in a Dynamic Group have one too.** The engine draws the border inside the bar's own
  aura button, on the part its *Border Anchor* names: *Full Bar*, *Background* (the bar beside the icon), *Icon*,
  or *Foreground*, which follows the fill as the aura runs out. Your edge, size, offset, colour and *Force pixel
  perfect scale* are kept, and a condition on stacks or the time left may change its colour, as on icons. Until now
  WeakAuras' own border stayed where the bar would be while the aura was absent, and packed or sorted bars had
  none. A border that a condition WeakAuras applies itself changes (outside a packed or sorted Dynamic Group) or
  switches on, or one on a Tick's area, stays WeakAuras' own; the Display tab says which.
- **Texts on icons lie above the cooldown swipe, as in WeakAuras.** The `%p` and `%s` texts, time and stacks in one
  text, and the static texts the engine draws on an icon lay under its cooldown swipe, which darkened them, and
  under its countdown numbers. Now they lie above both, also the stack count and static texts on the copy a *Start*
  animation plays, and in Dynamic Groups sorted by the time left, where a *Remaining Duration* colour no longer
  tints the stack count and static texts. The border lies above the texts and under the glow. Texts and borders that
  stay WeakAuras' own on an engine-driven display lie above the engine's swipe, texts and border.

## 1.1.0 (2026-12-06)

- **The *Crowd Controlled* trigger no longer throws Lua errors: it shows for any crowd control, but a display set
  to a *Specific Type* stays hidden.** The game keeps the details of a crowd control secret from addons, so the
  trigger ran into Lua errors each time you were stunned, feared, rooted or otherwise crowd controlled (until the
  game said "There are too many errors in your UI"), and its display never showed (unless set to *Inverse*). It
  now shows for any crowd control, with the game's own text (`%n`: "Stunned", "Rooted", "Silenced" ...), the
  spell, its icon and the time left (`%p`, the icon's swipe, bars). The trigger cannot tell which kind of crowd
  control it is, so a display with *Specific Type* ticked stays hidden, whatever type or *Interrupt School* you
  pick, and with *Inverse* it shows only while no crowd control at all is on you. The trigger's options and the
  Display tab say so; untick *Specific Type* to show the display for any crowd control. Conditions on *Specific
  Type*, *Interrupt School*, *Name* (the game's text), *Spell Name*, *Spell Id*, *Remaining Duration* or *Total
  Duration* never match.
- `/ea check` has a new line, *Crowd Controlled in combat (WeakAuras' own)*.
- **On engine-driven displays, a sound given by *Sound Kit ID* and every sound of an icon shown only for the time
  left are now silent, instead of playing at the wrong moment, or on and on.** The game cannot play these sounds
  as the aura comes or goes, so they stayed WeakAuras' own (on party and raid auras they were already silent).
  WeakAuras played them whenever it showed or hid the display (as it loaded, as you took a target, as its other
  triggers allowed), never as the aura came or went, and an *On Show* sound set to *Loop* (*Repeat After*)
  repeated over and over. The Display tab says they are not played. For a *Sound Kit ID*, pick a sound file
  instead: the game plays it as the aura comes or goes. *Show On: Always* icons keep WeakAuras' own sounds, *Loop*
  included, as WeakAuras shows them all the time.
- **A filter that WeakAuras itself ignores no longer keeps a display from the engine.** Until now a ticked box was
  enough to leave a display to WeakAuras, blind to auras in combat, even where WeakAuras hides the box or does not
  apply it. Now a filter keeps a display with WeakAuras only where WeakAuras applies it, such as a class chosen
  under *Filter by Class*, *Ignored Name(s)* on *Aura(s) Found*, or *Name Pattern Match* with a pattern, which
  WeakAuras checks on every *Show On*; the Display tab still names it, by its key (such as `useClass`). These
  displays are now engine-driven:
  - party and raid auras with *Filter by Specialization*, *Filter by Arena Spec*, *Filter by Npc ID* or *Match
    Count per Unit* left ticked where WeakAuras no longer shows it, as after an import or a change of unit or
    *Auto-Clone* mode;
  - a filter ticked without a choice or a value: *Filter by Class*, *Filter by Group Role*, *Filter by Raid Role*,
    *Filter by Unit Name*, *Filter by Hostility*, *Match Count*, *Match Count per Unit*, *Total Time*, *Name
    Pattern Match*, *Tooltip Pattern Match* or *Tooltip Value*, and *Ignored Name(s)* or *Ignored Exact Spell
    ID(s)* with an empty list;
  - *Ignored Name(s)*, *Ignored Exact Spell ID(s)*, *Total Time*, *Tooltip Pattern Match* and *Tooltip Value* on
    one unit's *Aura(s) Missing* or *Show On: Always*, *Tooltip Pattern Match* without *Fetch Tooltip
    Information*, and *Auto-Clone* on one unit's *Aura(s) Missing*;
  - *Fetch Tooltip Information* and *Fetch Affected/Unaffected Names and Units* by themselves, which only add texts
    and conditions, and settings left over from another trigger type, such as an NPC ID.
- Displays that now become engine-driven can lose what the engine cannot do, also out of combat: an `%affected` or
  `%unaffected` text, for example, stays empty. To keep such a display with WeakAuras, blind to auras in combat as
  before, turn off *Let the game engine draw this aura* on its Display tab. The Display tab now names these texts,
  and those of *Fetch Role Information* (`%role`, `%roleIcon`), which already stayed empty on engine-driven displays.
- The Display tab now also says that *Fetch Tooltip Information* and *Fetch Raid Mark Information* give nothing on
  WoW: Forever, with or without the engine: this version of WeakAuras reads aura tooltips only on Retail (it checks
  the interface number, and Forever's is 16001) and looks up no raid marks. So `%tooltip`, `%tooltip1` to
  `%tooltip4` and `%raidMark` stay empty, conditions on the tooltip's values never match, and no aura passes *Tooltip
  Pattern Match* or *Tooltip Value*. A display with *Fetch Tooltip Information* loses no tooltip values by becoming
  engine-driven.
- **Displays for party or raid members who lack an aura now apply *Debuff Type*, *Is Stealable*, *Is Boss Debuff*
  and *Cast by a Player Character*.** On a *Unit Count* '< 100%' display and on *Auto-Clone* with *Show Matches
  for: Unaffected*, the engine dropped these filters and drew the wrong members. Now, as in WeakAuras, a member
  whose aura does not pass them counts as lacking it.
- **`/ea check` and `/ea engine` count a display as drawn only while WeakAuras shows it.** One that another of its
  triggers hides no longer counts, nor one whose target, focus or pet is not there, so the numbers change as you
  take or drop a target. A child of a group sorted by the time left counts while its row shows, and *Auto-Clone*
  copies on the members' unit frames count while the display is loaded.
- **Vertical Progress Bars run out the same way as in WeakAuras.** While the engine drew them, a *Bottom to Top*
  bar emptied from the top down and a *Top to Bottom* bar from the bottom up, the other way round from WeakAuras.
- **Dynamic Groups the game packs no longer cost frame rate.** A Progress Bar without its icon, and a display still
  waiting for its place when its group stopped being packed (for example as a sibling the engine does not draw was
  loaded), were laid out again on every frame while shown out of combat. A display that waited for its place while
  hidden now also takes it in the row as soon as it shows.
- Borders whose edge a media addon registers by file number now go with the icon too. The engine took only edges
  given as a file path, so such a border stayed WeakAuras' own: it framed an empty spot while the icon was gone,
  and an icon packed or sorted in a Dynamic Group had none.
- On a Model shown while its aura is missing, a text without the aura's values (such as an "E", only possible
  through an import) now lies above the model instead of under it.
- The Display tab of a display left to WeakAuras because the engine is switched off now says to type
  `/ea engine on`, then `/reload` (it named `/faengine on`, without the `/reload` it needs).
- When the engine fails to draw a display, or one of the looks its conditions on stacks or the time left give it
  (the chat then says "engine look failed" or "engine stack looks failed"), the border it drew before no longer
  stays on screen; the next drawing that works brings it back.
- Dispel lists regenerated for client 1.60.1.71309 (31 entries added, such as *Death Mark* and *Frost Blast*, and
  19 removed, among them spells no longer in the game).
- The README has a new row for the *Crowd Controlled* trigger in its table of what works in combat. Its list of
  what engine-driven displays cannot do now says which sounds are not played at all (a sound given by *Sound Kit
  ID*, the sounds of an icon shown only for the time left), that the "missing or about to run out" icon plays
  its *On Show* only as the aura goes, and which texts the *Fetch* options leave empty. It also lists only the
  filters WeakAuras applies, now including *Name Pattern Match*, *Auto-Clone* on one unit, and the ignore, *Total
  Time* and tooltip filters.

## 1.0.0 (2026-11-29)

- **1.0.** EverAuras is now safe for everyday use: the core has been stable for two weeks without a serious bug
  report, and what engine-driven displays cannot do yet is listed in the README, sorted by topic. 1.0 does not
  mean finished: fixes and new things go on from here. Thanks to everyone who reported bugs, asked for features
  and shared auras along the way: Carl, JakeD, Jax, Johnny, kakkakk, MamboWez, Metz, Solos, Soul and zazomazzo.
- **A looping *On Show* sound no longer repeats on and on after a fight in which you resumed EverAuras.** When you
  paused EverAuras before a fight and resumed it during the fight, an *On Show* sound set to *Loop* (*Repeat
  After*) kept repeating after the fight, until you opened the options or reloaded out of combat. It now stops when
  the fight ends, as the game takes the sound over or EverAuras silences it. A sound that stays WeakAuras' own,
  such as one given by *Sound Kit ID*, loops as before (see the README).
- **A party or raid display whose *Include Pets* box you cleared is engine-driven again.** Once *Include Pets* had
  been ticked, the display kept its choice of pets after the box was cleared, and the engine read that as pets
  included and left the display to WeakAuras. It now goes by the box and the choice, as WeakAuras does.
- **`/ea check` and `/ea engine` no longer count displays WeakAuras has unloaded** as drawn, such as one with
  *Load: In Combat* after the fight. `/ea check` still counts broken displays, loaded or not.
- The README's list of what engine-driven displays cannot do now covers sounds: *Loop* and *Repeat After* are not
  kept; some sounds stay WeakAuras' own (one given by *Sound Kit ID*, and those of a *Show On: Always* icon or of
  an icon shown only for the time left) and some are silent; and the game plays a display's sounds even while its
  other triggers hide it, and outside the fight when the display loads only in a fight. The list also names *Main*
  animations in a group sorted by the time left, and party and raid filters that stay ticked although WeakAuras
  no longer shows or applies them (such as *Filter by Npc ID* after a change of unit), which keep the display with
  WeakAuras.

## 0.9.15-beta (2026-11-25)

- **The border on *Aura(s) Missing* icons now goes with the icon.** On a *missing buff* icon, WeakAuras' border
  stayed on screen as an empty frame while the buff was up. The engine now draws it with the icon, with your edge,
  size, offset, colour and *Force pixel perfect scale*, also on its *Finish* animation, so it shows only while the
  icon does. WeakAuras' own border stays, as before, on refresh icons (missing or below N stacks), on a group
  trigger's icon at the display's own place for someone who lacks the aura, and where a condition that WeakAuras
  applies itself changes the border; there it still frames an empty spot while nothing is drawn. The "missing or
  about to run out" icon still has no border.
- **The Display tab no longer promises a border that is not there.** An icon or Progress Bar without a border
  (WeakAuras' default for a new aura) read "the border (also while nothing is drawn)" on its Display tab, and a
  *Show On: Always* icon "border and glow"; they now leave the border out, as does a Progress Bar in a packed or
  sorted Dynamic Group, which has none there.
- On a Stop Motion or Model, a text without the aura's values, such as an "E" (only possible through an import,
  as WeakAuras' own options offer none there), now comes and goes with the display, as on the other kinds since
  0.9.14.
- **The README now lists far more of what engine-driven displays cannot do yet, sorted by topic.** New in the
  list, among others: the time, stack and name texts of *Auto-Clone* copies in a Dynamic Group are not drawn at
  the members' places (in a row they all lie at the first place); in a group sorted by the time left, the row
  shows every child's aura while any one child's other triggers (such as *In Combat*) allow it; and the borders
  that still frame an empty spot.

## 0.9.14-beta (2026-11-15)

- **Static texts now come and go with their display.** On an engine-driven display, a text without the aura's
  values, such as an "E", a label or a raid marker, stayed on screen while the display itself was gone: a *missing
  debuff* icon left its "E" behind once the debuff was on. The engine now draws these texts with the display
  (Icons, Textures, Progress Bars and Progress Textures, also in Dynamic Groups and on *Start* and *Finish*
  animations), so they show only while it does. The same goes for a text that is just `%n` when the display
  tracks one spell: on Icons, on a Texture shown while its aura is missing, and for a second such text on a bar or
  texture. Thanks to MamboWez for the report ([issue #3](https://github.com/Hackblarvest/EverAuras/issues/3)).
- Some static texts stay WeakAuras' own and still show whenever WeakAuras shows the display, as before: a rotated
  text, one changed by a condition that WeakAuras applies itself, one the display's custom code may write, one
  moved more than 150 px from its anchor, one with a colour code, an atlas, a line break, `{ }` or `%` on an icon
  shown while the aura runs out, and the texts of displays with a group trigger (party or raid). In a packed or
  sorted Dynamic Group they stay hidden. A static text with the spell's name or icon (`%n`, `%i`) is hidden too in
  a group sorted by the time left whose children track different spells, as every icon or bar there takes the
  first child's look (a Progress Bar's own name text still names each aura). The Display tab names each one, and
  also WeakAuras' other sub-elements (Texture, Model, Stop Motion, Circular Texture, Linear Texture, Tick), which
  WeakAuras still draws itself whenever it shows the display.
- **`%n` and `%i` as WeakAuras writes them.** A spell entered in *Name(s)* by its ID (typed, or shift-clicked)
  could show its number where a text has `%n`; it shows its name now. `%i` shows the spell's icon at WeakAuras'
  size (12 px, its edges trimmed) instead of the text's height. A static sub-text's `%n` keeps WeakAuras' *String*
  format (*Abbreviate*, *Pad*).
- Sub-texts with a *SLUG* outline no longer get a drop shadow (WeakAuras draws none).
- **Progress Textures and Stop Motions no longer show at the wrong time.** The fix that 0.9.11 brought to
  Textures now covers them too: a WeakAuras animation (*Main* or *Start*) or a *Color* condition could show
  WeakAuras' own texture again without the aura (or, on *Aura(s) Missing*, while the aura was up). A see-through
  background stays see-through.
- A text that stays WeakAuras' own (a rotated one, for instance) could vanish after its display was set up again,
  with WeakAuras' time text in its place. An edit made while auras are secret outside combat, as in a
  battleground, could also leave a text of the display hidden. Both are fixed.

## 0.9.13-beta (2026-11-10)

- **Displays no longer disappear when EverAuras learns something new.** Out of combat EverAuras learns from the
  auras it sees, and when that changes what a display follows, EverAuras sets that display up again. A display that
  was already loaded could then disappear, sometimes until a `/reload` or until the options were opened and closed.
  It hit displays that match a debuff on you by its properties, displays with *Remaining Time* on their trigger,
  most displays with two or more Aura triggers (such as the *missing or about to run out* icon) and, the first time
  their aura was seen, displays written with a spell's name. They now come back by themselves.
- **A new debuff no longer touches the displays it has nothing to do with.** Any new or changed debuff seen out of
  combat used to set up the first three kinds above again, so even a debuff that had nothing to do with them could
  make them disappear. Now only a display whose setup really changes is restarted.
- Two smaller fixes: a Dynamic Group with *Animated Expand and Collapse* on no longer puts two children on one spot
  when all of them become engine-driven at the same moment, and a display that stays off the engine for another
  reason no longer keeps saying its aura has not been seen once it has.

## 0.9.12-beta (2026-11-09)

- **Masque no longer switches the engine off for every display.** As soon as Masque was loaded, no display was
  engine-driven, so auras disappeared in combat, even with EverAuras disabled in Masque's settings. Masque skins
  only Icons, so the other display types no longer care whether it is loaded. An Icon can be engine-driven when
  it, or all of EverAuras, is disabled in Masque's *Skin Settings*; a change there counts after a `/reload`. An
  Icon that Masque does skin (every Icon, until you disable it there) still cannot be engine-driven, so it cannot
  follow its aura in combat unless that aura is never secret, and it says so on its Display tab. Displays that
  now become engine-driven can lose what the engine can't do, also out of combat, such as conditions and texts
  that read the aura. Thanks to kakkakk for the report
  ([issue #2](https://github.com/Hackblarvest/EverAuras/issues/2)).

## 0.9.11-beta (2026-11-06)

- **Texture displays no longer show at the wrong time.** An engine-driven Texture with a WeakAuras
  animation (a *Main* such as *Pulse*, or a *Start*) or a *Color* condition showed WeakAuras' own texture
  again each time WeakAuras coloured it: a display set to *Aura(s) Found* could show with no aura at all (a
  poison warning without any poison on you), and one set to *Aura(s) Missing* while the aura was up, in and
  out of combat and right after closing the options. The engine now hides WeakAuras' texture another way,
  and a see-through colour stays see-through in the options. Thanks to zazomazzo for finding the cause
  ([pull request #1](https://github.com/Hackblarvest/EverAuras/pull/1)) and to the player who reported it.
- Progress Textures and Stop Motions can still do this with an animation or a colour condition; their fix
  comes in a later version.

## 0.9.10-beta (2026-11-04)

- **Start animations in Dynamic Groups sorted by the time left.** Each icon now plays the *Start* (slide,
  grow, fade ...) at its place in the row when its aura is put on, also in combat, with its swipe, border
  and stack count; a `%p` countdown and an animated glow show at once. All children need the same *Start*
  (if not, the status line names one that differs); not yet with a time-and-stacks text or *Remaining
  Duration* conditions (other than ones that only colour the `%p` text) on the first child.
- As on single displays, the *Start* does not play for an aura without a duration or one already on a target
  you switch to, and entering or leaving combat in the first seconds after the aura was put on plays it again
  (a DoT that starts the fight, for example). Should the game refuse the row's copies, the row is drawn as
  before and says so once in chat.
- `/ea check` has a new line, *Start animations in sorted Dynamic Groups*.

## 0.9.9-beta (2026-10-29)

- **Nothing left at a group display's place while no copy shows.** When no member's copy of a *Party*,
  *Smart Group* or *Raid* trigger shows (*Unit: Raid* outside a raid, *Ignore Self* while you are alone,
  everyone else gone, or everyone dead with *Ignore Dead*), WeakAuras' own border, glow and %p/%s texts no
  longer frame an empty spot there. They come back as soon as a copy shows, also in combat.

## 0.9.8-beta (2026-10-24)

- **Sounds on group triggers.** On Show / On Hide sounds of Party, Smart Group and Raid triggers now play per
  member, also in combat: an Auto-Clone on each member's gain and loss, "someone has it" ('> 0') on each gain,
  "someone lacks it" ('< 100%') on each loss. Only the members the display watches now are registered, so one
  person never plays twice when a party becomes a raid, and *Ignore Self* is respected. A Unit Count on the
  whole raid stays silent (40 members would mean 40 sounds).
- **Sounds follow changes at once**, also in combat and in dungeons: someone joining, leaving or moving, or a
  party turning into a raid, mid-fight.
- **Auto-Clone 'All'**: a copy at every member's frame, showing the live aura (countdown, swipe, glow) where the
  member has it and the look of your *Aura(s) Found* conditions (e.g. greyed out) where not, also in combat.
  Icons, textures and stop motions.
- **The border on 'Unaffected' copies**: a "lacks it" icon at a member's frame, or in a row, now has WeakAuras'
  border while it shows.

## 0.9.7-beta (2026-10-21)

- **Raid auras.** Group triggers on *Unit: Raid*, and *Smart Group* in a raid, are now drawn by the engine
  and watch the whole raid, also in combat: "RAID NEEDS FORTITUDE" (*Unit Count* '< 100%') or "someone in
  the raid has my Renew" ('> 0'). *Party* keeps watching your own group of the raid, as in WeakAuras. The
  raid's copies are made the first time you are in a raid out of combat.
- **Auto-Clone at the raid frames**: in a Dynamic Group set to *Group by Frame: Unit Frames*, a copy at each
  raid member's frame, yours too, for *Smart Group* and *Raid*.
- *Ignore Self* follows you when your raid index changes, and *Ignore out of checking range* is now applied.
- Group copies: an animated glow now follows its own member (it followed you), stacked copies show one
  countdown and one swipe, and joining, leaving or moving in a group costs far less.
- Official auras: **EverAuras Shield** and **EverAuras Shield Ring** 1.1 (wago.io) show Mana Shield too,
  counted from the game's damage meter, and the sum of all your shields.

## 0.9.6-beta (2026-10-20)

- **WeakAuras' border on engine-driven icons.** A Found icon's border is now drawn by the engine, inside the
  game's aura button: it shows only while the aura does (no empty frame while it is absent), and it moves
  with the icon in packed and sorted Dynamic Groups, where it was hidden before. Your edge, size, offset,
  colour and *Force pixel perfect scale* are kept, also on group copies and during a *Start* animation, and
  conditions on stacks or the time left can change its colour. WeakAuras' own border stays on refresh,
  Missing and Always icons, and where a condition WeakAuras applies itself changes it.
- **Sorted rows of more than 10 icons**: the 11th icon and on now get the first child's look too.
- **`/ea check`**: one line per feature on whether everything the engine draws with is still there in this
  game build, and a line to paste on Discord. It runs by itself once after a new game build. `/ea engine
  on|off` switches the engine (as `/faengine`).
- Ready for a new game build: an event Blizzard renames or drops no longer stops the rest of the engine, and
  the engine's off switch is always there.
- The status line no longer says *Main* animations play in a Dynamic Group sorted by the time left (the game
  draws that row).

## 0.9.5-beta (2026-10-18)

- **A countdown and "red and glowing" together in a sorted row.** In a Dynamic Group sorted by the time
  left, the first child can now have a `%p` text (in WeakAuras' time format, e.g. "2.1") AND a
  *Remaining Duration* condition that turns the icon red and makes it glow. Before, the condition was
  dropped as soon as the icon had a `%p` text. The numbers stay readable on top of the red.
- **Children that are not loaded leave the row.** A child set to *Load: Never*, or for another class, no
  longer shows in a sorted row or leaves a gap in a packed one. Its status line says it is not loaded.
  A child on standby (*In Combat*) stays in the row, as it loads in combat. Auto-clone copies of a display
  that is not loaded are hidden too.

## 0.9.4-beta (2026-10-16)

- **WeakAuras' time format on `%p`.** The *Format: Time Format* options of a `%p` or `%t` text
  (WeakAuras' Built-In, Old or Modern Blizzard, more digits below a threshold) are now drawn by the game
  too, in combat: "4" without the "s", "2.4" below your threshold, "1:05" past a minute. Without a chosen
  time format the game's own format stays ("4 s").
- **The time in other forms on sub-texts.** Sub-texts with the time of a numbered trigger (`%1.p`), the
  total time (`%t`) or the time inside other words ("Left: %p") are now drawn on engine-driven icons and
  bars, in combat too, when no bare `%p` text or text with time and stacks takes the countdown.
- A group sorted by the time left whose time text shows the spell's name or icon (`%n`, `%i`) is no longer
  sorted: every icon of the row would show the first child's.

## 0.9.3-beta (2026-10-14)

- **No more gaps in mixed rows.** A centred Dynamic Group that holds both your buffs and your target's
  DoTs (like the "Effects" rows of the ForeverAuras class packs) now closes up in combat too: the icons
  sit side by side, centred, and the row closes again when you change or lose your target. Children with
  conditions on the time left or the stacks pack too, and so do rows of Progress Bars.
- **"Red below 3 s" on a countdown.** A condition on the time left that only colours the `%p` text is now
  drawn by the countdown itself (the game turns its colour at that time, in combat too, with one aura slot
  instead of four). A `%p` text with a colour of its own now shows that colour instead of white.

## 0.9.2-beta (2026-10-14)

- **Aura strings from ForeverAuras import.** They carry a data version of their own (91, one above
  WeakAuras and M33kAuras), so EverAuras refused them as "made with a newer version". Now they import, and
  the parts that differ are translated to EverAuras' own:
  - their in-combat aura trigger becomes the Aura trigger, which the engine draws in combat (DoTs, buffs,
    procs, any rank of a spell), with its conditions on the time left and on found / missing;
  - their flow groups become Dynamic Groups, and their class load (*Class and Specialization* with
    Forever's specs) becomes *Class*;
  - "hide at 20% mana and above" and similar conditions on a resource become the power gate (below).

  One chat line per import says what was brought over and what EverAuras does not have (their Blizzard
  Cooldown Manager and Ammo triggers, pandemic conditions, highlight effects and spec load option). Tested
  with 130 ForeverAuras strings from wago.io: 488 of the 522 displays that use their aura trigger are drawn
  by the engine in combat. Only the aura data is translated. Thanks to Jax for asking.
- **Hide a display by a resource at a threshold.** *Display tab, Power*: besides *hide while full*, hide a
  display at or above X% (a "LOW MANA" text hidden from 20% up) or below X% of your mana, rage, energy or
  focus (or your target's, focus' or pet's), now also on Texts, Textures and Progress Textures. The amounts
  are secret on Forever, even your mana out of combat; the game compares them for EverAuras.

## 0.9.1-beta (2026-10-13)

- **The first official EverAuras aura: EverAuras Shield** on wago.io, as a
  [curve](https://wago.io/_0najWd4T) or a [ring](https://wago.io/G4WYlUMi5) (option *Style* switches
  between them). It shows how much your absorb shields still take (Power Word: Shield, Sacrifice, Ice
  Barrier, Fire, Frost and Shadow Ward, Templar's Bulwark, protection potions, trinkets ...): a curved
  column of segments with the number below, or a ring with the number inside, in combat too. Mana Shield
  does not show: the game leaves it out of the absorb amount addons can read. The curve's design is
  inspired by nan Shield (Hamersteen) and nanShield - Forever (Billie Jeanne).
- **Absorb rings and bars without code.** A Health trigger with *Fetch Absorb*, and *Progress Source:
  Trigger 1 - Absorb* on a Progress Texture or a Bar, draws your absorb against your max health, in combat
  too (M33kAuras' feature, now checked on Forever).
- **On Wago Addons.** EverAuras is on [Wago Addons](https://addons.wago.io/addons/everauras), and the Wago
  app (like the CurseForge app) recognises an installed EverAuras and keeps it up to date.
- Lines an aura's own code prints to chat are tagged `[EA]` instead of `[WA]`.

## 0.9.0-beta (2026-10-11)

- **Beta.** EverAuras now builds on the newest M33kAuras (`fd03b21`, release 5.20.7-rg4-m99: 73 changes
  since 0.8.17, most of them for Forever), and it meets the bar set for a beta: every display type works
  in combat, conditions on the stacks and on the time left work, icons and bars sort by the time left, no
  bug from Discord is open, and the tests pass. Thanks to Solos for the party test.
- **New from M33kAuras on Forever.** Load options for Talent, Game Mode (PvE, PvP, RP, Hardcore), PvP
  Flagged and On Taxi; Raid Role now works. Triggers: Talent Known, Character Stats, Health, Totem (also
  while totem info is secret) and Threat with partly secret data. An encounter browser for Forever's
  dungeons and raids, boss1-10 units, focus auras that follow a new focus, and better spell-ready and
  global-cooldown detection for Cooldown and Spell Usable triggers. Faster import and export with the
  game's own compression (export strings keep the same format), and a faster aura list in the options with
  the game's own right-click menus. EverAuras is listed in the minimap's addon compartment.
- **The options know every spell** with a classic spell id: names autocomplete and show their icon, and
  *Browse never-secret auras* (Aura trigger) lists what Blizzard keeps readable in combat. The list is
  built in the background the first time you open the options after an update or a game patch; leave
  `/ea` open for a minute, out of combat. Your own spells come from your spellbook, also the new ones you
  learn. (Forever's own spell ids are left out: asking the game about one of them closes the client with a
  fatal error.)
- **What may look different.** `%p` and `%t` on cooldowns, casts and totems read in combat as they do out
  of combat ("1:54", "2.9"). *Instance Difficulty* and *Instance Type* are no longer offered or checked on
  Forever (upstream): auras that used them now load everywhere; *Instance Size Type* tells Forever's raids
  apart (10, 20, 25 or 40 players). Triggers upstream removed on Forever (PvP Talent Selected, Class/Spec,
  Loot Specialization) become empty Condition triggers. *Spell Usable* checks the exact spell (its rank),
  and *Target Required* now means "has a valid target".
- **Kept as before.** New auras and *Add Trigger* start with an Aura trigger, the kind the game's aura
  engine draws (upstream now starts with *Condition*). The engine's status line replaces upstream's
  "This trigger cannot track secret auras" note on displays the engine draws. The footer of the options
  keeps the EverAuras Discord button; *About EverAuras* opens this project's page.
- An *Aura(s) Missing* display that EverAuras hides in combat (because it cannot know whether the aura is
  there) now shows again as soon as combat ends, and one shown before combat is hidden as combat starts;
  a Missing trigger with spell names is never answered while auras are secret.
- An old *Hardcore* load check (from Classic imports, ignored on Forever until now) becomes the *Game Mode*
  option once, and those auras are named in chat.
- Auras written in M33kAuras whose custom code calls `M33kAuras.` work in EverAuras too.
- A Progress Texture whose first trigger is not the Aura trigger (a Power, Health or cooldown trigger with
  secret progress) no longer shows WeakAuras' own fill on top of the engine's in combat.
- A broken or cut-off import string gives "Error decompressing" instead of a Lua error.

## 0.8.17-alpha (2026-10-11)

- **Refresh icons: missing, or too few stacks.** One *Aura(s) Missing* trigger and one *Aura(s) Found*
  trigger with a *Stack Count* (or conditions on its stacks), combined with *Required for Activation: Any
  Triggers*, now work in combat: for example Sunder Armor while it is absent or below 5 stacks, or Demon
  Armor, which does not stack (0 stacks, as in WeakAuras, so its Found trigger takes *Stack Count* < 1): it
  glows while it is missing and shows as the live buff while it is up. While the aura is absent you see your
  icon, texture or animation; while its stacks match, the live aura (on an icon with its countdown, stacks
  and swipe). With conditions on stacks but no *Stack Count*, the live aura shows at any count, in the look
  of its stacks. The game compares the stacks itself, as for *Stack Count* alone. Both triggers must track
  the same aura (the same spells, buff or debuff, and *Own Only* on the Missing trigger needs it on the
  Found trigger too). *Display tab → Glow* chooses where the glow goes: *Both*, *Only on the live aura (its
  stacks match)* or *Only while it is missing*. With a *Stack Count*, an *On Show* sound plays each time the
  aura is lost (also when the display was already showing because its stacks matched); *On Hide* is not
  played, nor *On Show* when the stacks come into the count, as no aura event marks the moment the stacks
  reach or leave it. With conditions on stacks alone, neither sound plays. Icons, Textures and Stop Motions
  so far (the status line says so).
- **Time and stacks in one text.** A text with the time left and the stacks together, such as '%p (%s)' or
  'Corr %s - %p', now works in combat, on a Text display (*Show On: Aura(s) Found*) and as a sub-text of
  engine-driven icons, bars and textures. The game writes one value into each of its texts, so EverAuras
  draws two of them side by side, one hung on the end of the other, and they stay together as the game
  rewrites the time. At 0 stacks (a DoT that does not stack) the number is left out and the words stay, as
  in WeakAuras. A text hung by a left or right point sits exactly (a Text display's *Anchor*, or its
  *Justify* with *Width: Fixed*; a sub-text's anchor on the icon or bar); one hung by its middle, as a new
  Text display is (*Anchor: Bottom*), is placed by an estimate of the stacks' width, so it may sit a pixel
  or two beside WeakAuras' place. On a Text display, *Width: Fixed* only places the text (no word wrap). A
  display has one time text and one stack text of the game, taken by its texts in the order they are listed:
  a '%p (%s)' sub-text takes both, so a %p or %s sub-text below it is hidden, and a '%p (%s)' below a lone
  %p or %s is hidden itself (a new icon starts with a '%s' text and a new bar with a '%p' one: change that
  text into '%p (%s)', or hide it). The status line names a hidden text. Not drawn, with the reason on the
  status line: the time on both sides of the stacks, %s twice, a line break, or { } next to the time.
- **Start and Finish animations, in combat.** WeakAuras plays a display's *Start* animation when it shows
  and its *Finish* when it hides, but the game shows and hides an engine-driven display, so neither played
  when the aura came or went. The game now plays them itself, also in combat: *Start* on a *Show On: Aura(s)
  Found* display when the aura is put on (Corruption on your target slides or grows in), *Finish* on an
  *Aura(s) Missing* display when the aura is put on and the display goes (a "NO DEMON ARMOR" warning fades
  out as you buff). Icons, Textures and plain Texts, with a *Preset* or a custom animation: *Fade In* /
  *Out*, *Slide In* / *Out* (custom slide functions too) and *Zoom In* / *Out*, with its *Ease type*; a fade
  or zoom of another *Type* than *Normal* (*Pulse*, *Hide*, *Spin*, *Flip* or a *Custom Function*) is drawn
  as a straight change from its first to its last value.
- The game redraws its aura buttons when you enter or leave combat and when you loot, which would play the
  animations again, so each is shown only during the first seconds after the aura was put on (the
  animation's length plus up to about a second): later redraws do not replay it, but one within those
  seconds does (pulling right after a re-buff flashes a *Finish* once). For the same reason the game plays
  none when you switch to a target or meet someone who already has the aura, nor, by design, for an aura
  without a duration (not yet tried in game). WeakAuras still plays its own *Start* and *Finish* when it
  shows or hides the display itself, as before (when you pick a target after having none, or clear it).
  While a *Start* plays, and for those seconds after each refresh of the aura, a copy stands in for the
  display (an icon's copy shows its swipe and a lone %s stack text, not its other texts or a static glow).
- Not drawn, with the reason on the status line: *Finish* on Found displays and *Start* on Missing displays
  (the game gives addons no moment when an aura goes), animations on Progress Bars, Progress Textures, Stop
  Motions, Models and texts with the aura's time, stacks or name, on refresh icons and on displays shown
  from 2 stacks or more, *Start* on displays with a time-left part and in groups sorted by the time left,
  *Rotate In* / *Out* and *Color*, and *Time in: Relative* (% of progress, which addons cannot read). *Main*
  animations stay WeakAuras' own and play on engine-driven displays as usual (Pulse on an icon, for
  example); so do all animations on *Show On: Always* displays.
- A display with a *Missing* part (such as a missing-DoT icon on your target) or a Found icon with an
  animated glow that WeakAuras showed anew in combat, for example as you picked a target, could stop with
  "calling 'SetFrameLevel' on bad self (Attempt to access forbidden object ...)" in BugSack and leave
  WeakAuras' own texts showing next to the engine's. Blizzard closes the frames hung on its aura containers
  to addons while an aura is shown in combat; EverAuras now sets their levels only where the game allows it.
- The status line no longer says that an *Active* condition on an Aura trigger never fires: WeakAuras sees
  an engine-driven trigger as always active, so the condition is always true and its changes apply all the
  time, and the status line now says so.

## 0.8.16-alpha (2026-10-10)

- **Auras on party and raid members.** An Aura trigger on a *Specific Unit* from party1 to party4 or raid1
  to raid40 is engine-driven: your Renew, Power Word: Shield or Fortitude on a group member, in combat too,
  with its countdown and conditions on the time left. When the roster changes, the display follows whoever
  is in that slot. Blizzard does not let addons pick debuffs on group members by spell while auras are
  secret; by *Debuff Type* alone (Magic, Poison ..., no spell names, *Show On: Aura(s) Found*) they work.
- **Group triggers: someone has it, someone lacks it.** An Aura trigger on *Unit: Party* or *Smart Group*
  with *Unit Count* '> 0' (or '>= 1', '!= 0') or '< 100%' (or '!= 100%') now works in combat, for example
  "SOMEONE NEEDS FORTITUDE" while one of you lacks it, gone once all have it. EverAuras keeps a copy of the
  display for each of you (you and party1 to party4), all at the display's place: it shows while anyone has
  (or lacks) the aura, and when several have it you see one of them (not necessarily the one with the least
  time left; Auto-Clone shows each). *Ignore Self*, *Ignore Dead* and *Ignore Disconnected* apply. In a
  raid, Party and Smart Group watch only your own party.
- **Auto-Clone per party member.** *Auto-Clone (Show All Matches)* on *Unit: Party* or *Smart Group* draws a
  copy per member who has the aura, or, with *Combine Matches Per Unit* and *Show Matches for: Unaffected*,
  per member who lacks it. In a Dynamic Group with *Group by Frame* set to *Unit Frames*, each copy sits at
  its member's unit frame in the display's own place among the group's children (for example Renew first,
  Shield second, a "no Fortitude" icon third; a place stays empty while its aura is absent), growing Left,
  Right, Up or Down. Your own copy needs a party frame for you: raid-style party frames have one, Blizzard's
  classic party frames do not, so there you get none, as in WeakAuras. In a Dynamic Group that does not
  group by frame, the copies stand in a row from the display's place, one place per member (they do not
  push the group's other children aside, so put such a display last or in a group of its own); outside a
  Dynamic Group, all copies sit at the display's place, as WeakAuras' clones do.
- Not yet for group triggers (the status line says so): *Unit: Raid*, other Unit Counts, *Remaining Time*
  and *Stack Count* on the trigger, a second Aura trigger on the display, the class / role / name / pet /
  Match Count filters, debuffs by spell, *Auto-Clone* for *All* members or for *Unaffected* together with a
  Unit Count, and sounds on aura gain/loss (they are muted rather than played once at login). Conditions on
  stacks or the time left are not drawn, and *Ignore out of checking range* is not applied yet.
- Spell names you track on others are now also learned from party and raid members' auras out of combat.
- When you switch target or focus, the extra looks drawn for conditions on stacks or the time left are
  refreshed along with the display.
- A trigger switched from Party back to a single unit no longer falls back to the classic scanner over its
  leftover Unit Count.

## 0.8.15-alpha (2026-10-09)

- **Timer bars sorted by the time left.** A Dynamic Group of alike horizontal Progress Bars set to sort
  *Ascending* or *Descending* now stays sorted in combat, like icons: the DoT with the least (or most) time
  left on top, and a refreshed one moves to its new place. Every bar takes the first child's bar, icon,
  colours, gradient, texture and %p/%s/%n texts, and its glow is animated. Not yet: vertical bars, icons and
  bars mixed in one group, and conditions on the time left in a row of bars (the status line says so).
- Logging in while already in combat no longer reports "calling 'SetFrameLevel' on bad self (Attempt to
  access forbidden object ...)": Blizzard's aura containers are closed to addons while auras are secret, so
  their levels now wait for the next layout.
- The status line of a sorted group of bars names %n among the texts it keeps.

## 0.8.14-alpha (2026-10-09)

- **Conditions on the time left on every engine-driven display.** A condition on an Aura trigger's
  *Remaining Duration* (for example: at 5 s or less, red and glowing) now works in combat on icons, bars,
  progress textures, textures, texts, stop motions and models, not only in sorted groups. The display is
  drawn as two looks, from the chosen time up and below it, each behind a gate of its own: an aura slot
  whose duration text the game formats wide below the time and narrow above it, drawn invisible, with the
  gate hung on the text's end. What can change is what conditions on stacks can change: colours, desaturate,
  the glow and its settings, a text's colour, size and visibility, and alpha. One time per display, and not
  together with *Stack Count* or conditions on stacks (the status line says so).

## 0.8.13-alpha (2026-10-09)

- **Conditions on the time left in sorted groups.** In a Dynamic Group sorted by the time left, a condition
  on the first child's *Remaining Duration* (for example: at 4 s or less, red and glowing) now applies to
  every icon of the row on its own, in combat too: the DoT about to run out turns red and glows, the others
  stay as they are, and a refresh puts it back. The time left is secret in combat, so the game does the
  comparing: each icon's duration text is formatted wide below the chosen time and narrow above it, drawn
  invisible, and two clips inside the icon hang on its end, one open below the time and one above, each
  holding that side's colour and glow. No total duration is needed, so DoTs of any length share the row.
  One time per row; colour and glow can change. A %p text in the first child leaves no room for it (the
  countdown numbers show the time instead).
- **Glows in sorted groups are animated** (they were drawn still).
- **No gaps when a sorted group cannot be sorted.** When the children of a group sorted by the time left
  were not alike (one DoT with a glow of its own, another size, another unit ...), the group fell back to
  WeakAuras' own layout, with a gap for every absent aura and an order WeakAuras cannot keep in combat. It
  is now packed by the game in the children's order, and the children's status line says why it is not
  sorted.
- Dispel lists regenerated for client 1.60.1.70291 (a few new Magic and Poison spells).

## 0.8.12-alpha (2026-10-07)

- **Stack Count works in combat.** An Aura trigger's *Stack Count* (show at 3 stacks or more, at most 2,
  exactly 5 ...) kept a display from being engine-driven, as the stacks are secret in combat. The game now
  compares them itself: it fills a status bar of its own by the aura's stacks, and two invisible gates around
  the display hang on the edge of that fill, so they open only while the count matches. Everything the display
  draws, its glow included, is behind them. *Missing* triggers ignore the count, as in WeakAuras. Not drawn by
  the engine: `!=` and displays with several Aura triggers.
- **Conditions on stacks work in combat.** A condition on the trigger's *Stacks* (for example: at 3 stacks or
  more, red and glowing) never fired on an engine-driven display. EverAuras now cuts the stack count into
  stretches wherever a condition changes, and draws each stretch as a look of its own, with that stretch's
  changes applied in WeakAuras' order (the last active condition wins, *Else If* chains included). The game
  shows the look that matches. What can change: colours, desaturate, inverse and cooldown settings, the glow
  and its settings, a text's colour, size and visibility, and alpha. Other changes are named on the status line.
- **Dynamic Groups sorted by the time left.** A group set to *Sort: Ascending* or *Descending* was left to
  WeakAuras, which cannot read the time left in combat. When its children are alike Found icons on one unit,
  the game now draws the group as one row of their auras and orders it by the time left itself, in combat too,
  with WeakAuras' *Limit*. Every icon takes the first child's look.
- The status line no longer calls a spell name that has not been seen as an aura yet "not one of your spells"
  as if it were misspelt; it says the name cannot be looked up before the aura has been seen once.

## 0.8.11-alpha (2026-10-06)

- **Part-circle Progress Textures that work in combat.** A circular Progress Texture with a *Start / End
  Angle* (a half ring, a quarter ring, an arc) is now drawn with the game's aura engine. The game's cooldown
  swipe always draws a whole circle, so the arc is cut into small pieces, about 1.5 px of arc each. Each
  piece sits in its own frame that hangs on the edge of the invisible timer bar the engine already fills
  for Progress Textures, so the pieces show and hide one by one as the aura runs out, without the time left
  ever being read. Each piece is WeakAuras' own wedge, so the arc looks the same, and the background shows
  the arc only.
- **Rings run out the right way round.** The swipe's edge only turns clockwise, so *Clockwise* rings
  (without *Inverse*) and *Anticlockwise* rings with *Inverse* used to run out the mirror way of
  WeakAuras' own. They now use the same pieces and match WeakAuras exactly, with desaturate, blend mode
  and legacy rotation kept. The other two settings keep the smooth swipe.

## 0.8.10-alpha (2026-10-06)

- **Stop Motion animations that work in combat.** A Stop Motion display with an aura trigger (*Show On:
  Aura(s) Found* or *Missing*) is now drawn with the game's aura engine. WeakAuras steps through the
  animation's sheet from a script, and scripts never run inside the engine's aura frames, so the game's own
  FlipBook animation plays the same sheet: WeakAuras' built-in ones, sheets named like `.x8y8f64`, and
  custom ones with rows, columns and frames set. Frame rate, *Loop* or *Bounce*, *Inverse*, *Animation
  End*, colours, desaturate, blend mode and the background frame are kept. Not engine-driven yet, with the
  reason in the status line: *Once* and *Progress* animations, an *Animation Start* above 0%, and textures
  made of numbered files.
- **Models that work in combat.** A Model display with an aura trigger (*Found* or *Missing*) shows its
  model only while the aura is up or gone, in combat too: model file or display ID, position or transform,
  rotation, portrait zoom, animation and alpha as in WeakAuras. A unit's model (target, player) stays with
  WeakAuras: it follows its unit through events, which cannot run inside the engine's frames.
- **Progress Bars keep their gradient.** *Enable Gradient* (the bar colour fading into the second colour)
  was ignored on engine-driven bars. Reported by Soul. Thanks!
- The Model Picker's list no longer raises an error each time the mouse moves over a model (its tooltip
  passed the wrap flag where the game expects alpha).

## 0.8.9-alpha (2026-10-05)

- **Dynamic Groups follow a new target.** After switching between dotted targets, a packed group could
  put a DoT one place too far, or leave a gap, until combat ended: the game's aura containers do not
  notice that "target" now means another unit, and EverAuras refreshed the icons but not the hidden
  chain that places them. Both are refreshed now (target, focus and pet). A group set up again while
  nothing is targeted also keeps its packing instead of falling back to fixed places.
- **Old API names work in imported auras.** The Forever client has no fallbacks for API functions that
  moved, so custom code written for other clients stopped at the first one (`GetItemInfo` in a currency
  tracker from wago). Inside aura code only, `GetItemInfo`, `GetItemCount`, `GetItemInfoInstant`,
  `GetItemQualityColor`, `GetItemIcon`, `GetItemSpell`, `GetDetailedItemLevelInfo`, `IsEquippedItem`,
  `GetSpellInfo`, `GetSpellCooldown`, `GetSpellCharges`, `GetSpellTexture`, `GetSpellLink`,
  `GetSpellDescription`, `IsUsableSpell`, `GetCurrencyInfo`, `IsAddOnLoaded` and `GetAddOnMetadata` now
  fall back to their modern homes, with the old return values. A real global of that name always wins.
- **Auras made in current M33kAuras import.** M33kAuras moved to a newer internal data version, and
  EverAuras refused its export strings as "made with a newer version". They import now. EverAuras does not
  have M33kAuras' new *Ruleset* load option yet: an aura limited to Hardcore or PvP realms loads
  everywhere. Reported by Metz. Thanks!

## 0.8.8-alpha (2026-10-02)

- **Dynamic Groups that close up in combat.** When every child of a Dynamic Group is an engine-driven
  display (Icon, Progress Bar, Progress Texture, Texture or Text with *Show On: Aura(s) Found*), the game
  packs them: a child whose aura is absent leaves no gap, also in combat. Grow left, right, up, down or
  centred (horizontal or vertical), with your spacing, order and alignment; children may watch different
  units (a centred group needs one). Before, engine-driven children kept their place, so a DoT row had
  holes. While packed, a child shows its icon, bar or texture, its `%p` / `%s` / `%n` texts and its glow;
  its border and other texts are hidden. Not packed, with the reason in the children's status line: groups
  that sort by time left (secret in combat), limit or stagger their children, grow in a circle, a grid or
  by custom code, anchor per unit, or have a child that is not engine-driven, not *Found*, or carries a
  model, texture or tick.

## 0.8.7-alpha (2026-10-02)

- **Texts that work in combat.** A Text display with an aura trigger is now drawn by the game's aura
  engine: a "NO DEMON SKIN!" warning (*Show On: Aura(s) Missing*) shows while your buff is gone, a
  "Corruption: %p" timer (*Found*) counts down, also in combat. Plain text, `%p` (time left), `%t` (total),
  `%s` (stacks) and `%n` (name) work, also with other words around them ("Corruption: 12 s"); `%n` and
  `%i` of the one spell a display tracks are filled in ("%n is missing!" reads "Demon Skin is missing!").
  Font, size, outline, colour, shadow, justify, width and animations are kept. The game formats the time
  itself ("12 s"), so WeakAuras' `%p` format options do not apply; with other words, 0 stacks read 0; a
  SLUG outline is drawn as a normal outline. Not engine-driven yet, with the reason in the status line:
  two kinds of values in one text (time and stacks), `%c`, and *Show On: Always*.
- **Texts on engine-driven icons, bars and textures sit where you put them.** The `%p` / `%s` / `%n`
  text of an engine-driven display ignored its X/Y offset and anchored *Automatic* the icon way on every
  display, so it could show elsewhere in combat than in the options. Reported by JakeD. Thanks!
- Dispel spell lists regenerated for client 1.60.1.70170 (three entries changed).

## 0.8.6-alpha (2026-10-01)

- **Textures for procs, in combat.** A Texture display with an aura trigger is now drawn by the game's aura
  engine: *Show On: Aura(s) Found* shows it while your proc or buff is up, *Aura(s) Missing* while it is
  gone (your Demon Skin dropped off), in combat too. Your texture, colour, rotation, mirror, desaturate and
  blend mode look exactly as in WeakAuras. *Show On: Always* needs no engine for a texture and stays with
  WeakAuras. JakeD's other wish. Thanks again, JakeD!
- **Glow on Progress Textures and Progress Bars** shows and hides with the aura, animated like WeakAuras'
  own (Button, Pixel, Autocast, Proc), in combat too. Bars keep the glow's *Anchor Area* (the whole bar,
  its icon or its bar). Before, the glow was hidden on textures and shown all the time on bars.
- While a texture is engine-driven its border is hidden: WeakAuras keeps the display in place even when
  the aura is gone, so the border would frame an empty spot.

## 0.8.5-alpha (2026-10-01)

- **Progress Textures that work in combat.** A Progress Texture display with an aura trigger (*Show On:
  Aura(s) Found*) is now drawn by the game's aura engine, like Icons and Progress Bars, so it keeps
  counting down in combat while auras are secret. Straight ones (vertical, horizontal, either way) empty
  as the aura runs out with your texture, colours, crop, rotation, mirror, *Compress* and background;
  circular ones are the game's cooldown swipe drawn with your texture. `%p`, `%s` and `%n` texts count
  along. Asked for by JakeD, who times his buffs and debuffs with them. Thanks, JakeD!
- The game's swipe only turns clockwise: circular textures set to *Anticlockwise* (or *Clockwise* with
  *Inverse*) look exactly as in WeakAuras; the other two run out the mirror way, and the status line says
  so. Not engine-driven yet, with the reason in the status line: part circles (*Start* / *End Angle*),
  atlas textures on circles, adjusted minimum / maximum progress and other progress sources. While a
  texture is engine-driven its glow and border are hidden, and slanted ends are drawn straight.

## 0.8.1-alpha (2026-09-30)

- **Packaging fix, nothing changes in game.** CurseForge rejected 0.8.0-alpha: the EverAurasTemplates folder
  carried upstream's `M33AurasTemplates.toc`, a name that does not match the folder, so the game never
  loaded that folder in any release (the options said "Templates could not be loaded"). The release no
  longer contains it; its templates are retail class setups that were never checked on Forever. 0.8.1 is
  0.8.0 otherwise.

## 0.8.0-alpha (2026-09-30)

- **Sounds that play at the right moment, in combat too.** An engine-driven display's *On Show* / *On Hide*
  sound used to play only when you logged in or closed the options, never when the aura came or went:
  the game draws these displays, so WeakAuras never sees the aura change. EverAuras now hands those sounds
  to the game, which plays them itself: on a *Missing* display *On Show* plays when the aura drops off (your
  Demon Skin ran out), on a *Found* display when it lands; *On Hide* the other way round. Works in combat and
  for debuffs on you. A *Sound Kit ID* cannot be handed over; pick a sound file (the Trigger tab says so).
  *Show On: Always* keeps WeakAuras' own sounds.
- **Auras by dispel type, in combat.** *Debuff Type* (Magic, Curse, Disease, Poison, Enrage, None), *Is
  Stealable*, *Is Boss Debuff* and *Cast by Player* now work on engine-driven displays, also for debuffs on
  you, where Blizzard does not let addons pick auras by spell. Leave *Name(s)* and *Exact Spell ID(s)* off
  and the display shows any matching aura with its own icon and countdown: "a poison on me", "a Magic
  debuff on me", "a Magic buff on my target" for Purge / Dispel Magic.
- **Their sounds work from the first time.** The game plays aura sounds by spell only, so EverAuras ships
  the spell lists per dispel type, taken from the game's own spell tables (about 1,600 debuffs), and also
  remembers every typed aura it can read out of combat on you, your pet, target, focus, group and nearby
  enemies. A murloc's Frostbolt honks the first time. Registering the sounds takes a few milliseconds when
  you log in or change a display; nothing runs while you play. The game keeps aura sounds over a `/reload`;
  EverAuras removes its old ones when it starts, so a sound never plays twice.
- New developer tool: `tools/gen_dispel_data.py` regenerates the spell lists from an installed client (a
  small WDC5 reader, `tools/wdc5.py`, reads the client's own spell tables).

## 0.7.2-alpha (2026-09-28)

- **Animated glow in the last X seconds.** A display with *Remaining Time* < X on an aura trigger now shows its
  WeakAuras glow *animated* while the aura runs out, in combat too: Button Glow's ants crawl, Pixel Glow's lines
  circle, Autocast Shine sparkles, Proc Glow loops, all with your settings, for the last X seconds only. Two
  recipes: one trigger with *Remaining Time* < 3 gives an icon with an animated glow for the last 3 seconds;
  add a second trigger on the same aura with *Aura(s) Found* and no Remaining Time, set *Required for
  Activation: Any Triggers*, and the one icon shows the whole time with its countdown, glowing for the last
  3 seconds. The engine sizes a bar by the aura's remaining time, which the
  game fills, and a clip anchored to the bar's fill edge opens exactly when X seconds are left; the glow lives in
  it. The aura's total duration comes from what EverAuras learned of it out of combat or from the spell's
  description ("... over 18 sec"). Asked for by Carl. Thanks, Carl!
- **Glows are moved by the game, not by scripts.** While an aura is shown, the game refuses to let addon code
  re-position anything anchored to its aura frames, which is where these glows live, so Pixel Glow and Autocast
  Shine, which moved their lines and sparkles every frame, stood still or filled BugSack ("Attempt to access
  forbidden object"). All four glow types are now driven by animations (Path, FlipBook): nothing runs per frame
  and nothing is re-positioned. Pixel Glow's lines are drawn as squares turned 45 degrees riding the border ring
  under a mask, which bends them round the corners the way LibCustomGlow's do.
- Fixed an error ("engine (layout) ... GetFrameLevel") when frame levels were re-applied while an aura was shown.

## 0.7.1-alpha (2026-09-28)

- **Debuffs on you (Weakened Soul, Forbearance, Recently Bandaged ...):** Blizzard's aura containers refuse to pick
  debuffs on friendly units (you, your pet, a friendly target) and buffs on hostile units by spell while auras are
  secret, so such a display could never match in combat, and the status line wrongly said "Engine-driven". It now
  says why. New option, *Display tab -> Match debuffs on you by their properties (approximation)*: EverAuras learns the
  debuff's fingerprint the first time it lands on you out of combat (duration, dispel type and the flags Blizzard does
  let addons filter on) and the engine shows a debuff on you that matches all of it, e.g. Weakened Soul for a priest.
  *Own Only* decides whether only debuffs you put on yourself count. Reported by Carl, a priest levelling on the beta. Thanks, Carl!
- **Countdown numbers on aura icons match Blizzard's buff frame.** The Cooldown swipe's numbers round up (36.4 s left
  showed "37") while the buff frame rounds down ("36 s"). Icons whose triggers are all Aura triggers now count like the
  buff frame, in and out of combat; over 90 s they show minutes the way Blizzard does. Spell cooldown icons keep the
  default, which counts like the action bar.
- Target and focus displays note when their spell is not yours and the filter cannot apply on a friendly target
  (debuffs) or an enemy target (buffs).
- Learned aura durations are stored to a tenth of a second; the max-duration filter gets half a second of headroom.

## 0.7.0-alpha (2026-09-27)

- **Animated glow on engine-driven icons:** WeakAuras' Button Glow, Pixel Glow, Autocast Shine and Proc Glow, with
  your colour, lines, frequency, length, thickness, scale and offsets, now animate on engine-driven icons, in
  combat too, and show only while the icon does: while the aura is present (*Aura(s) Found*) or missing
  (*Aura(s) Missing*). The glow runs inside a frame whose width the game sets from the aura, so it is clipped away
  exactly when the icon is. Blizzard refuses to move frames into such a frame, so EverAuras draws the four glow
  types itself (`ForeverGlow.lua`) with everything created in place; looks and motion follow LibCustomGlow.
- Time-left icons keep the static glow; on displays with both a missing and a time-left part, *Display tab →
  Glow* still chooses where it goes. *Show On: Always* keeps WeakAuras' own glow as before. The Proc Glow's
  one-off start burst is left out.
- **Safer engine:** an error inside the engine can no longer stop EverAuras from loading. It is reported to
  BugSack once and the displays load as usual.

## 0.6.1-alpha (2026-09-27)

- **Weapon Enchant trigger sees Shaman imbues:** on Forever, Rockbiter, Windfury and the other imbues are
  their own enchant type (*Imbue*), which the old function WeakAuras asked never reported, so a "Rockbiter
  missing" icon stayed on even with Rockbiter up. The trigger now reads the newer API, which reports imbues as
  well as stones, oils and poisons, in and out of combat. Found and diagnosed together with Johnny on our
  Discord. Thanks, Johnny!
- Tip: the Weapon Enchant name is the one on the weapon's tooltip (*Rockbiter 3 (60 min)* → `Rockbiter`,
  *Sharpened +2 (30 min)* → `Sharpened`), not the spell or item name. Leave it empty for "any enchant".

## 0.6.0-alpha (2026-09-27)

- **Time left, in combat:** *Remaining Time* on an Aura trigger (*Show On: Aura(s) Found*; `<`, `<=`, `>`, `>=`)
  is engine-driven for icons. The icon, and its `%p` countdown, show only while the aura has that much time
  left. The game evaluates a colour curve over the remaining time itself; the addon never reads it (tested in
  combat with Serpent Sting under 5 s).
- **Missing or about to run out:** one *Aura(s) Missing* trigger plus *Aura(s) Found* + *Remaining Time*
  triggers, combined with *Any Triggered* or with a custom combination of the form *(other triggers) and (any
  Aura trigger)*: the classic "refresh your DoT" icon. Imported packs built this way become engine-driven, e.g.
  9 of the 10 DoT icons of a TBC Affliction tracker (the tenth mixes units between its triggers).
- **Other triggers next to an Aura trigger** (*in combat*, *target attackable or hostile*, *talent known*, *item
  count* …): the engine draws the aura part and WeakAuras evaluates the other triggers itself, which works in
  combat for plain data. Health and power amounts stay secret on Forever.
- **Glow on engine-driven icons:** WeakAuras' glow sits on the region, which stays visible while the engine
  decides what is drawn, so it framed an empty spot. Engine-driven icons now draw a static glow (the Button
  Glow texture with WeakAuras' colour, scale and offsets) that follows the icon: while the aura is present,
  missing or running out. A display with both a missing and a time-left part chooses where it goes
  (*Display tab → Static glow*). *Show On: Always* keeps WeakAuras' own animated glow.
- Limits of time-left icons: no cooldown swipe, stack count, desaturation or border, and the glow does not
  animate. The status line on the Trigger tab says what applies to each display, and names the reason when a
  combination cannot be engine-driven.
- `tools/classify_imports.py` now loads the engine itself, so its verdicts cannot drift from the addon: 68 of
  116 displays in seven Classic packs are engine-driven (was 49), 4 stay blind.
- GitHub issue forms for bug reports and feature requests.

## 0.5.0-alpha (2026-09-25)

- **Engine-driven Progress Bars** (*Show On: Aura(s) Found*): Blizzard's aura button fills a real status bar with
  the aura's own duration, so DoT and buff timer bars work in combat. Icon, name (`%n`), timer (`%p`) and stacks
  (`%s`) come along; texture, colours, orientation and *Inverse* are taken from the WeakAuras bar. The range gate
  and the power options work on bars too.
- **Own Only now means "cast by you"** for engine-driven icons and bars (Blizzard's `PLAYER` filter). Before, any
  player's copy of the aura counted, e.g. another hunter's Serpent Sting on your target.
- **SavedVariables work on client build 1.60.1.70009.** The bridge watcher is no longer part of the install; the
  README says so and `tools/sv_bridge.py` stays only for older builds.

## 0.4.1-alpha (2026-09-24)

- **Leaner install:** the zip holds only the five EverAuras folders. The `M33Auras` / `WeakAuras`
  settings-migration stubs are gone: there is nothing to migrate from on Forever, the folder names belong to
  other addons, and on an empty database (every login, while SavedVariables are not read back) the migration
  code loaded and disabled whatever addon had those names. It is switched off on Forever. When upgrading,
  delete those two folders if the addon list calls them "EverAuras Settings Migration".
- **Imported media:** texture, sound and font paths pointing into WeakAuras, M33kAuras or ForeverAuras folders
  are rewritten to EverAuras' own copy of the same media on import and load (8.8 MB less to ship).
- `!ForeverCompat` (a shim for idTip's old AceGUI checkbox) is no longer shipped; EverAuras does not need it.
  It stays in the repository for development.
- The build script no longer deletes folders of other addons (M33kAuras, ForeverAuras); only its own stubs.

## 0.4.0-alpha (2026-09-24)

- **Power options** for Icons and Progress Bars (Display tab, *Power (WoW: Forever)*): *Hide while full* and
  *Colour below a threshold*, for player / target / focus / pet and mana / rage / energy / focus. Resource values
  are secret to addons on Forever (the player's mana even out of combat), so upstream's *Power (%)* conditions
  never fire; here Blizzard evaluates the percentage (`UnitPowerPercent` with a curve) and the secret result goes
  straight into the display's alpha or colour.
- **Five Second Rule (mana)** trigger (Player/Unit Info): a 5 s timer on your own mana-costing casts, in combat
  too. Measured on build 69977: regen resumes exactly 5.00 s after the cast and is continuous (no ticks).
- **Custom code that reads a secret value** (an aura's own custom trigger, text, check or action) now gets one
  clear message per aura instead of the generic "install BugSack" error, and reaches BugSack once per aura and
  place instead of on every event.
- **Imported auras:** globals the Forever client no longer has are replaced (`IsCurrentSpell` for the Queued
  Action trigger and the queued-spell watcher, `IsSpellKnown` for Spell Known checks, the missing loss-of-control
  cooldown API).
- The *Aura(s) Missing cannot be answered* notice says why the display is not engine-driven (e.g. the engine
  toggle is off).
- `tools/classify_imports.py` decodes WeakAuras export strings offline and predicts, per display, whether it
  works in combat on Forever. `!ForeverSVCanary` tells after each client patch whether SavedVariables are read
  back yet; `/fdmana` measures mana regeneration.

## 0.3.2-alpha (2026-09-21)

- **Load conditions work on Forever.** The load scanner called the load function with a retail-shaped
  argument list while the prototype builds a different parameter list for Forever, so every condition after
  *In Combat* / *Alive* (Player Class, Mounted, Zone, Level, ...) was evaluated against the wrong value. The
  argument list is now generated from the load prototype, so the two can never disagree.
- `/fdload` probe in ForeverDevInfo (flavour facts + loaded state of class-filtered displays).

## 0.3.1-alpha (2026-09-20)

- **Spell Usable trigger works in combat.** Cooldown, charges and cast count are secret in combat on Forever
  and the trigger's generated code compared them directly ("attempt to compare local 'spellCount'"). It now
  mirrors the Cooldown Progress trigger: ready-ness from `IsSpellReady`, stacks from the secret-aware helpers.
- Displays without an Aura trigger now say *Nothing to delegate* instead of *Not engine-driven (blind while
  auras are secret)*; the engine and range-gate toggles are hidden there since they have no effect.
- Release tooling: `tools/make_release_zip.py`, full upstream hash in `tools/UPSTREAM`, README points at Releases.

## 0.3.0-alpha (2026-09-20)

- **Range gate** for engine-driven displays: *Only while the spell is in range of the unit*, with an optional
  *Range check spell* override. `C_Spell.IsSpellInRange` answers with a plain boolean on Forever, in combat too,
  and honours the spell's own min/max range (Serpent Sting: 8–35 yd). Gated at the region's `SetAlpha`, so the
  display's own alpha, conditions and animations still apply; the range spell is validated (known + has a range)
  and the status line says when the gate cannot work.
- **Spell names on Forever**: the options spell cache is seeded from your spellbook (upstream disables it on test
  builds, which blanked typed names); a name with no match is kept as typed; the icon button beside a Name entry
  shows the spell's icon.
- **Rank-aware names**: a spell name resolves to every rank you know and is re-resolved as you learn spells and
  see auras.
- `/fdrange` probe in ForeverDevInfo.
- Upstream pinned to `f170ed7` (`tools/UPSTREAM`).

## 0.2.0-alpha (2026-09-19)

- Renamed from the working name ForeverAuras to EverAuras, to avoid a clash with an unrelated project of the
  same name (new logo, `/ea` and `/everauras`, project links).
- Engine-driven aura displays (found / missing / always) confirmed working in combat; cooldown displays and
  `%p` remaining-time text through duration objects; *Is Ready (Secret)* → *Alpha (Boolean)* conditions.
- SavedVariables bridge: never-shrink guard against an empty aura database overwriting a good seed.
