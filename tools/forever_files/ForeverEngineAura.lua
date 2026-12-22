-- ForeverEngineAura.lua - WoW: Forever.
--
-- Icon and Progress Bar displays with Aura triggers are rendered by Blizzard_AuraContainer
-- (CustomAuraContainerTemplate), so they keep working while auras are secret in combat.
-- The addon never reads aura state. Every inbound call is a secure delegate; the engine writes
-- secret values into regions we hand over and marks them unreadable. Proven in game 2026-09-18.
--
-- Two display modes, both correct by construction:
--   Found / Always : an aura SLOT. The engine draws the live aura (icon, swipe, duration, count)
--                    on a button that covers the WA region while the aura is present.
--   Missing        : an aura GROUP with maxFrameCount 1. The engine sizes the container to a
--                    SECRET width - 1 px while the aura is absent, W+1 px while present. A
--                    clipping frame is anchored from the container's right edge to the region's
--                    right edge, so it is full width while absent and zero width while present.
--                    The "cast this" icon lives inside it. Present = clipped away = nothing drawn.
--                    Pure geometry driven by a value we cannot read.
--
-- Progress Bars (Show On: Found) are engine-driven too: the slot button carries its own StatusBar that
-- Blizzard fills with the aura's duration (SetDurationBar), plus icon, name, timer and stack texts.
-- Progress Textures (Show On: Found): straight ones ride on the same StatusBar, kept invisible: a clipping
-- frame anchored to its fill reveals a copy of the display's texture as the aura runs out. Circular
-- ones are the game's cooldown swipe drawn with the display's texture. Texture displays (Show On: Found
-- or Missing) are icons without a timer: a copy of their texture on the slot button or in the Missing clip.
-- Text displays: plain text the same way, or %p / %s / %n as the engine's own texts, time and stacks
-- together as two of them side by side (Found).
-- Dynamic Groups whose children are all engine-driven Found displays are packed by the game: a chain of
-- containers sized by the children's auras places them (see "dynamic groups" below).
--
-- Time left (icons): 'Remaining Time' on a Found trigger becomes a slot whose duration text is the
-- display's icon, coloured by a Step curve over the remaining duration (alpha 0 outside the range).
-- Composite displays combine one Missing trigger with Found + Remaining Time triggers through 'Any
-- Triggered' or a custom combination of the form (other triggers) and (any Aura trigger), the common
-- "cast it when it is missing or about to run out" aura.
--
-- Other triggers ("gates") may sit next to the Aura trigger(s): delegated Aura triggers report a
-- constant true to WeakAuras, which keeps evaluating the gates itself (plain data in combat).
--
-- Several Aura triggers with 'All Triggers': one is drawn as if it were the only one, inside a frame that hides all
-- outside it and lies on the display only while the others' auras match too (plan.ands, Engine.ApplyAnds).
--
-- Glow: an animated glow (ForeverGlow.lua, the WA glow's own settings) on a frame of ours inside the clip
-- that follows the aura part (Missing clip; a mirrored Found clip from a second container). Time-left
-- parts draw a static glow as curve-driven text.
--
-- Triggers may use spell NAMES: they resolve to every known rank's id (classic ranks are separate
-- spells) and follow the spellbook as you level. Exact ids stay exact.
--
-- Range gate (per display): 'Only while the spell is in range of the unit' hides the display unless
-- C_Spell.IsSpellInRange says the spell can reach the unit. That call answers with a plain boolean on
-- Forever, in combat too (probe 2026-09-19), and honours the spell's own min/max range.
--
-- Brand-free on purpose: works in the upstream tree and after the rename step.
---@type string
local AddonName = ...
---@class Private
local Private = select(2, ...)
local WA = _G[AddonName]
if not WA or not WA.IsLibsOK or not WA.IsLibsOK() then return end
local L = WA.L
local LSM = LibStub("LibSharedMedia-3.0")

local function T(s) return (L and L[s]) or s end

local Engine = {}
Private.ForeverEngine = Engine

local KEY = "fe"
local WARN = "forever_engine"
local UNIT_OK = { player = true, target = true, focus = true, pet = true }
-- group members by their unit token (WeakAuras' 'Specific Unit'): always friendly, and the token moves
-- to another player when the group changes
for i = 1, 4 do UNIT_OK["party" .. i] = "group" end
for i = 1, 40 do UNIT_OK["raid" .. i] = "group" end
local MODE = { showOnActive = "active", showOnMissing = "missing", showAlways = "always" }
-- Aura trigger options the engine cannot express, each refused only where WeakAuras applies it
-- (Engine.OPTION_APPLIES): a box WeakAuras ignores has no effect there either. Not among them: Fetch Tooltip
-- Information and Fetch Affected/Unaffected Names, which only add texts and conditions (BuffTrigger2.lua:3232,
-- 3251, 3390-3419, 3611-3628), the Unit Count (Engine.GroupTrigger's), and use_npcId / use_unitName, settings of
-- other trigger types that BuffTrigger2.lua never reads.
local UNSUPPORTED = {
  "useNamePattern", "useIgnoreName", "useIgnoreExactSpellId",
  "useTotal", "use_tooltip", "use_tooltipValue", "showClones",
}

-- Aura properties Blizzard's containers filter on for EVERY aura (not identity filters, so the rule that
-- keeps addons from picking debuffs on friendly units by spell does not apply to them). WeakAuras' Debuff
-- Type classes -> the aura's dispelName; Enrage has been reported both as "Enrage" and as "".
local DISPEL_NAMES = { magic = { "Magic" }, curse = { "Curse" }, disease = { "Disease" }, poison = { "Poison" },
                       enrage = { "Enrage", "" }, bleed = { "Bleed" } }
local PROPERTY_FLAGS = { { "use_stealable", "isStealable" }, { "use_isBossDebuff", "isBossAura" },
                         { "use_castByPlayer", "isFromPlayerOrPlayerPet" } }

local attachments = setmetatable({}, { __mode = "k" })   -- region -> att
-- read by the dev probes (ForeverDevInfo /fdtext); nothing in the addon uses it
if type(WA) == "table" then
  WA.ForeverEngineDebug = function(region) if region == nil then return attachments end return attachments[region] end
end
local pending = setmetatable({}, { __mode = "k" })       -- region -> true
local decided = {}                                       -- uid -> plan | false (written by the trigger side)
local nameWatch = {}                                     -- uid -> true for aura2 triggers written with spell NAMES
local readd = {}                                         -- uid -> true: re-add when safe (spell learned, eligibility changed)
local available                                          -- nil = not probed yet
local FlushReadds                                        -- defined after Apply
local RefreshStatus                                      -- defined with Engine.Sync

local function SV() return _G[AddonName .. "Saved"] end
local function GloballyEnabled()
  local sv = SV()
  return not (sv and sv.foreverEngine and sv.foreverEngine.disabled)
end

function Engine.IsSafe()
  if InCombatLockdown() then return false end
  if C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret() then return false end
  return true
end

function Engine.IsAvailable()
  if available ~= nil then return available end
  if C_AddOns and C_AddOns.IsAddOnLoaded and not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
    if C_AddOns.LoadAddOn then pcall(C_AddOns.LoadAddOn, "Blizzard_AuraContainer") end
    if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then return false end -- not cached: retry later
  end
  local ok, c = pcall(CreateFrame, "AuraContainer", nil, UIParent, "CustomAuraContainerTemplate")
  available = (ok and c ~= nil and type(c.AddAuraSlot) == "function" and type(c.AddAuraGroup) == "function"
               and type(c.SetUnit) == "function") or false
  if ok and c then c:Hide() end
  return available
end

---------------------------------------------------------------------------- kill switch
-- What '/ea engine' (/faengine) and '/ea check' (ForeverCheck.lua) count as drawn: a display the engine has set up
-- (att.active) that WeakAuras loads and shows now. The engine's frames hang inside the display's region, which WeakAuras
-- hides (Collapse: region.toShow false) when it unloads the display (e.g. Load: In Combat after the fight), when another
-- trigger of it says no, and when the unit its Aura trigger watches is not there (no target, focus or pet, nobody behind
-- party2): the Aura triggers the engine draws report true only while their unit exists, as WeakAuras' own do without
-- 'Show If Unit Does Not Exist' (BuffTrigger2.lua:1604-1605; UpdateDelegatedState in engine_hunks.py). toShow is
-- WeakAuras' own flag, set plainly by its Expand / Collapse, never a secret. Two kinds hang elsewhere: a child of a group
-- sorted by the time left is drawn in the group's row, which WeakAuras shows while it shows any child of the group; and
-- copies on the members' unit frames follow the members and the display's load, not its other triggers
-- (Engine.GateCopies; only while the display draws copies: att.copyLayout outlives them). A display on standby is not
-- counted, though the engine has set it up already (Engine.RunStandby): WeakAuras does not load it, and its Dynamic Group
-- gives it no place (Dyn.GateLinks).
function Engine.DrawnNow(region, att)
  if not (type(att) == "table" and att.active and type(region) == "table") then return false end
  if WA.IsAuraLoaded and region.id and WA.IsAuraLoaded(region.id) ~= true then return false end
  local st = att.sortHidden and att.dyn
  if type(st) == "table" and type(st.gp) == "table" and st.gp.sorted then
    for _, id in ipairs(st.gp.ids or {}) do
      local r = Private.regions[id] and Private.regions[id].region
      if type(r) == "table" and rawget(r, "toShow") == true then return true end
    end
    return false
  end
  if att.kind == "copies" and att.copyLayout == "frame" then return true end
  return rawget(region, "toShow") == true
end

-- First in the file, so it is there even when a new game build stops the rest of the file part way.
-- '/ea engine on|off' says the same.
SLASH_FOREVERENGINE1 = "/faengine"
SlashCmdList["FOREVERENGINE"] = function(msg)
  local sv = SV()
  if not sv then return end
  sv.foreverEngine = sv.foreverEngine or {}
  msg = (msg or ""):lower():gsub("%s", "")
  if msg == "off" then sv.foreverEngine.disabled = true elseif msg == "on" then sv.foreverEngine.disabled = nil end
  -- dev: raid copies stand for the 4 players of a small test raid (Engine.CopyToken). The session keeps the
  -- value it read first (Engine.DevRaidAlias): taken before the toggle, so the switch waits for the /reload.
  if Engine.devAlias == nil then Engine.devAlias = sv.foreverEngine.devRaidAlias and true or false end
  if msg == "devalias" then sv.foreverEngine.devRaidAlias = (not sv.foreverEngine.devRaidAlias) or nil end
  local n, g = 0, 0
  for region, att in pairs(attachments) do
    if Engine.DrawnNow(region, att) then n = n + 1; if att.kind == "group" then g = g + 1 end end   -- drawn now
  end
  local saved = sv.foreverEngine.devRaidAlias and true or false
  local dev = (saved or Engine.devAlias) and (", DEV raid alias %s%s"):format(saved and "on" or "off",
                                                saved ~= Engine.devAlias and " after /reload" or "") or ""
  WA.prettyPrint(("engine-driven auras: %s, %d active (%d in 'missing' mode)%s. on/off (and devalias) take effect after /reload")
    :format(GloballyEnabled() and "on" or "off", n, g, dev))
end

-- Events by name, each on its own (Engine.badEvents: the ones the game does not know): an event a new build
-- renames or drops costs what hangs on it, not the rest of the file.
Engine.badEvents = {}
function Engine.RegisterEvents(frame, events, ...)
  for _, e in ipairs(events) do
    local ok
    if select("#", ...) > 0 then ok = pcall(frame.RegisterUnitEvent, frame, e, ...)
    else ok = pcall(frame.RegisterEvent, frame, e) end
    if not ok then Engine.badEvents[#Engine.badEvents + 1] = e end
  end
end

local function Trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

---------------------------------------------------------------------------- countdown numbers
-- (%p on a secret remaining time is upstream's since 7584179: it formats the duration object itself.)
-- Cooldown countdown numbers round UP (36.4 s left -> "37") while Blizzard's buff frame rounds DOWN
-- ("36 s"), so an aura icon and the buff it mirrors disagree by one for most of every second. Aura icons
-- get a countdown formatter that counts like the buff frame: whole seconds rounded down, minutes and
-- hours rounded up past 90 s / 90 min like Blizzard's aura text (Blizzard_AuraContainerShared.lua).
-- Measured 2026-09-28 (ForeverDevInfo /fdcount). Spell cooldown icons keep the default, which counts
-- like the action bar.
local auraCountdownFormatter
function Private.ForeverAuraCountdownFormatter()
  if auraCountdownFormatter ~= nil then return auraCountdownFormatter or nil end
  auraCountdownFormatter = false
  if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then return nil end
  local R = (Enum and Enum.NumericRuleFormatRounding) or {}
  local ok, f = pcall(C_StringUtil.CreateNumericRuleFormatter)
  if not ok or not f then return nil end
  local okB = pcall(f.SetBreakpoints, f, {
    { threshold = 0, step = 1, rounding = R.Down or 2, format = "%d" },
    { threshold = 90.5, format = "%dm", components = { { div = 60, step = 1, rounding = R.Up or 1 } } },
    { threshold = 5400.5, format = "%dh", components = { { div = 3600, step = 1, rounding = R.Up or 1 } } },
    { threshold = 129600.5, format = "%dd", components = { { div = 86400, step = 1, rounding = R.Up or 1 } } },
  })
  if okB then auraCountdownFormatter = f end
  return auraCountdownFormatter or nil
end

-- A display whose triggers are all Aura triggers shows a buff or debuff: its countdown follows the
-- buff frame. Anything else (cooldowns, mixed) keeps the default countdown.
local function IsAuraOnlyDisplay(data)
  local n = 0
  for _, tr in ipairs(data and data.triggers or {}) do
    local t = tr and tr.trigger
    if not (t and t.type == "aura2") then return false end
    n = n + 1
  end
  return n > 0
end

---------------------------------------------------------------------------- spellbook (rank-aware names)
-- Classic-era spells have one spell id PER RANK, and a new rank is a new aura id on the target.
-- A trigger written with a spell NAME is resolved here to every id of that name the player
-- knows (all known ranks, so downranked casts match too) and re-resolved whenever the spellbook
-- changes. Names and ids from the spellbook are plain data.
local spellbookGen = 0
local spellbookMap = nil         -- lower(name) -> { [spellID] = true }, castable spells only
local watchNames = {}            -- lower(name) -> true, every name any aura2 trigger uses
local spellbookWarned = false

-- Auras SEEN on a unit while auras were plain (out of combat), persisted per account:
-- lower(name) -> { [auraSpellId] = true }. Needed because many classic buffs carry a different id
-- than the castable spell (Bloodrage 2687 -> buff 29131, Last Stand, Vanish, procs), and the engine
-- filters by exact aura id. Hostile DoTs are the exception: their aura id is the cast id.
local function Learned()
  local sv = SV()
  if not sv then return nil end
  sv.foreverEngine = sv.foreverEngine or {}
  sv.foreverEngine.learned = sv.foreverEngine.learned or {}
  return sv.foreverEngine.learned
end

local function RefreshSpellbook()
  local map = {}
  local ok, err = pcall(function()
    local bank = (Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local IT = Enum.SpellBookItemType or {}
    local SPELL, FUTURE = IT.Spell or 1, IT.FutureSpell or 2
    for i = 1, (C_SpellBook.GetNumSpellBookSkillLines() or 0) do
      local line = C_SpellBook.GetSpellBookSkillLineInfo(i)
      if line then
        for j = line.itemIndexOffset + 1, line.itemIndexOffset + (line.numSpellBookItems or 0) do
          local info = C_SpellBook.GetSpellBookItemInfo(j, bank)
          -- passives (talents that share a proc buff's name) and off-spec entries are never the aura
          if info and not info.isPassive and not info.isOffSpec
             and (info.itemType == SPELL or info.itemType == FUTURE) then
            local id, name = info.spellID, info.name
            if id and name and not issecretvalue(id) and not issecretvalue(name) then
              local key = name:lower()
              map[key] = map[key] or {}
              map[key][id] = true
            end
          end
        end
      end
    end
  end)
  if not ok then
    if not spellbookWarned then
      spellbookWarned = true
      WA.prettyPrint("engine: spellbook scan failed: " .. tostring(err))
    end
    spellbookMap = nil        -- never trust a partial map; the next resolve retries
    return
  end
  spellbookMap = map
end

-- A patch can give a spell's aura a spell of its own: from 1.60.2 on, Sunder Armor and Expose Armor leave no debuff of their
-- own on the target, but both 'Sundered Armor', one spell per rank. The spell you cast -> the aura it leaves there: a display
-- set to the one finds the other too. A client from before the patch does not have the new spell (the game has no name for
-- it), and nothing is added there.
Engine.MOVED_AURAS = {
  [7386] = 1334485, [7405] = 1334484, [8380] = 1334483, [11596] = 1334482, [11597] = 1334481,   -- Sunder Armor, rank 1 to 5
  [8647] = 1334485, [8649] = 1334484, [8650] = 1334483, [11197] = 1334482, [11198] = 1334481,   -- Expose Armor, rank 1 to 5
}

-- Those this client has: { ids = { [old id] = new id }, names = { [old name, lower case] = { [new id] = its name } } }, or nil
-- when it has none (asked again with the next spellbook).
function Engine.MovedAuras()
  local m = Engine.moved
  if not m or (not m.any and m.gen ~= spellbookGen) then
    m = { gen = spellbookGen, ids = {}, names = {} }
    Engine.moved = m
    local function name(id)
      local ok, nm = pcall(C_Spell.GetSpellName, id)
      return ok and not issecretvalue(nm) and type(nm) == "string" and nm ~= "" and nm or nil
    end
    for old, new in pairs(C_Spell and C_Spell.GetSpellName and Engine.MOVED_AURAS or {}) do
      local now, was = name(new), name(old)
      if now then
        m.any = true
        m.ids[old] = new
        if was then
          was = was:lower()
          m.names[was] = m.names[was] or {}
          m.names[was][new] = now
        end
      end
    end
  end
  return m.any and m or nil
end

-- The same for a trigger WeakAuras reads itself: its lists of names and of spell ids (BuffTrigger2.lua), the new ones last.
function Engine.AddMovedAuras(names, spellIds)
  local moved = Engine.MovedAuras()
  if not moved then return end
  local function add(list, v)
    for _, there in ipairs(list) do if there == v then return end end
    if v ~= nil then list[#list + 1] = v end
  end
  for i = 1, #(names or {}) do
    for _, now in pairs(moved.names[tostring(names[i]):lower()] or {}) do add(names, now) end
  end
  for i = 1, #(spellIds or {}) do add(spellIds, moved.ids[spellIds[i]]) end
end

-- Adds every id an aura-name entry stands for into `into`.
-- Returns found (anything at all), seen (at least one id came from a real aura sighting).
local ResolveAuraName
ResolveAuraName = function(entry, into, nameMode)
  local n = tonumber(entry)
  if n then
    into[n] = true
    -- The options panel canonicalises a typed name to ONE spell id. In name mode that id stands for
    -- the spell, not the rank: pull in every rank of the same name too.
    if nameMode and C_Spell and C_Spell.GetSpellName then
      local ok, nm = pcall(C_Spell.GetSpellName, n)
      if ok and type(nm) == "string" and nm ~= "" and not issecretvalue(nm) then
        ResolveAuraName(nm, into, false)
      end
    end
    return true, true
  end
  if type(entry) ~= "string" or entry == "" then return false, false end
  if not spellbookMap then RefreshSpellbook() end
  local key, found, seen = entry:lower(), false, false
  local ids = spellbookMap and spellbookMap[key]
  if ids then
    for id in pairs(ids) do into[id] = true; found = true end
  end
  local learned = Learned()
  learned = learned and learned[key]
  if learned then
    for id in pairs(learned) do into[id] = true; found = true; seen = true end
  end
  if not found and C_Spell and C_Spell.GetSpellInfo then
    local ok, info = pcall(C_Spell.GetSpellInfo, entry)
    local id = ok and type(info) == "table" and info.spellID
    if id and not issecretvalue(id) and not (C_Spell.IsSpellPassive and C_Spell.IsSpellPassive(id)) then
      into[id] = true; found = true
    end
  end
  local moved = Engine.MovedAuras()
  moved = moved and moved.names[key]
  if moved then
    for id in pairs(moved) do into[id] = true end
    found, seen = true, true                                  -- the aura's own ids: it need not be seen first
  end
  return found, seen
end

---------------------------------------------------------------------------- eligibility
-- 'Remaining Time' filters the engine can draw without reading the time: the game evaluates a Step colour
-- curve over the aura's remaining duration itself (see RemainCurve). WeakAuras applies the filter to
-- 'Show On: Aura(s) Found' only (CanHaveMatchCheck); its default operator is ">=".
local REM_OPS = { ["<"] = true, ["<="] = true, [">"] = true, [">="] = true }

-- Stack Count (useStacks): WA compares the aura's stacks (its applications, 0 for an aura that does not
-- stack) with a number, on Found triggers only (BuffTrigger2 CanHaveMatchCheck). In whole stacks: at
-- least ge and/or at most le. false = always true (no gate); nil, why = cannot be drawn.
do
  local MAX_STACKS = 100
  function Engine.StackRange(t)
    local op, x = t.stacksOperator or ">=", tonumber(t.stacks) or 0
    local ge, le
    if op == ">=" then ge = math.ceil(x)
    elseif op == ">" then ge = math.floor(x) + 1
    elseif op == "<=" then le = math.floor(x)
    elseif op == "<" then le = math.ceil(x) - 1
    elseif op == "==" then
      if x ~= math.floor(x) then return nil, T("'Stack Count' = %s never matches whole stacks"):format(tostring(x)) end
      ge, le = x, x
    else
      return nil, T("'Stack Count' with != is something the game's engine cannot do (use < or >)")
    end
    if ge and ge <= 0 then ge = nil end          -- every aura has at least 0 stacks
    if le and le < 0 then return nil, T("'Stack Count' below 0 never matches") end
    if (ge and ge > MAX_STACKS) or (le and le >= MAX_STACKS) then
      return nil, T("'Stack Count' above %d stacks is something the game's engine cannot do"):format(MAX_STACKS)
    end
    if not ge and not le then return false end
    return { ge = ge, le = le, key = ("%s-%s"):format(tostring(ge or ""), tostring(le or "")) }
  end
end

-- Conditions on stacks: WA checks each condition in order ("Else If" = linked: only while the ones before
-- it in the chain are false) and the last active one wins per property (Conditions.lua). On a delegated
-- aura trigger they never fire, as the stacks are secret. Instead the stack axis is cut where any
-- condition (or the trigger's own Stack Count) changes, and every stretch gets a look of its own: the
-- display's data with that stretch's changes applied, drawn by its own aura slot behind its own pair of
-- Stack Count gates (Engine.ApplyVariants). Only properties the engine's looks read from the data can
-- vary (per region type below), plus alpha (the variant's host). Returns looks (ordered by stacks, each
-- { ge, le, changes, key }) or nil, the condition indices that were used, and notes for the status line.
do
  local MAX_LOOKS = 4
  local GLOW_KEYS = { glow = true, glowColor = true, useGlowColor = true, glowType = true, glowLines = true,
    glowFrequency = true, glowLength = true, glowThickness = true, glowScale = true, glowBorder = true,
    glowXOffset = true, glowYOffset = true }
  local TEXT_KEYS = { text_color = true, text_visible = true, text_fontSize = true }
  local BORDER_KEYS = { border_color = true, border_visible = true, border_alpha = true }   -- the engine's border
  local PROPS = {
    icon = { color = true, desaturate = true, inverse = true, cooldownSwipe = true, cooldownEdge = true,
             cooldownTextDisabled = true },
    aurabar = { barColor = true, barColor2 = true, enableGradient = true, backgroundColor = true,
                icon_color = true, desaturate = true, inverse = true },
    progresstexture = { foregroundColor = true, backgroundColor = true, desaturateForeground = true,
                        desaturateBackground = true },
    texture = { color = true, desaturate = true },
    text = { color = true },
    stopmotion = { foregroundColor = true, backgroundColor = true, desaturateForeground = true,
                   desaturateBackground = true },
    model = {},
  }

  -- property -> path into the data ({ key } or { sub index, key }), or nil
  local function Path(data, rt, property, noBorder)
    if type(property) ~= "string" then return nil end
    local n, key = property:match("^sub%.(%d+)%.(.+)$")
    if n then
      local sub = type(data.subRegions) == "table" and data.subRegions[tonumber(n)]
      if sub and ((sub.type == "subglow" and GLOW_KEYS[key]) or (sub.type == "subtext" and TEXT_KEYS[key])
                  or (sub.type == "subborder" and BORDER_KEYS[key] and not noBorder
                      and (rt == "icon" or (rt == "aurabar" and Engine.BarBorderArea(data, sub))))) then
        return { tonumber(n), key }
      end
      return nil
    end
    if property == "alpha" or (PROPS[rt] and PROPS[rt][property]) then return { property } end
  end

  local function Show(v)
    if type(v) == "table" then
      local t = {}
      for i = 1, 4 do t[i] = tostring(v[i]) end
      return "{" .. table.concat(t, ",") .. "}"
    end
    return tostring(v)
  end

  -- noBorder: the display keeps WA's own border, so its looks leave the border alone
  function Engine.StackLooks(data, ti, rt, filter, noBorder)
    local conds = type(data.conditions) == "table" and data.conditions or {}
    local entries, used, notes = {}, {}, {}
    local cuts = { [0] = true }
    local function cut(n) if n and n >= 0 then cuts[n] = true end end
    local any = false
    for ci, c in ipairs(conds) do
      local ch = type(c) == "table" and c.check or nil
      local e = { linked = c.linked and ci > 1, changes = {} }
      -- (a list of checks the options kept from an 'All of' or 'Any of' picked before counts for nothing, as in WA)
      if type(ch) == "table" and ch.trigger == ti and ch.variable == "stacks" then
        local r, why = Engine.StackRange({ stacksOperator = ch.op, stacks = ch.value })
        if r == nil then
          notes[#notes + 1] = why
        else
          e.range = r or { always = true }
          if r then cut(r.ge); cut(r.le and r.le + 1) end
          for _, chg in ipairs(c.changes or {}) do
            local p = type(chg) == "table" and Path(data, rt, chg.property, noBorder)
            if p then
              e.changes[#e.changes + 1] = { path = p, value = chg.value }
            else
              local what = Engine.LookName(data, chg)
              if what then notes[#notes + 1] = T("a Stacks condition changes '%s', which the engine cannot vary"):format(what) end
            end
          end
          if #e.changes > 0 then used[ci] = true; any = true end
        end
      end
      entries[ci] = e
    end
    if not any then return nil, used, notes end
    if filter then cut(filter.ge); cut(filter.le and filter.le + 1) end
    local function inRange(r, s)
      if not r then return false end
      if r.always then return true end
      return (not r.ge or s >= r.ge) and (not r.le or s <= r.le)
    end
    local list = {}
    for n in pairs(cuts) do list[#list + 1] = n end
    table.sort(list)
    local looks = {}
    for i, lo in ipairs(list) do
      local hi = list[i + 1] and list[i + 1] - 1 or nil
      if not filter or inRange(filter, lo) then
        -- which conditions are active at lo (constant across the stretch), WA's chain rule included
        local active, chainHit = {}, false
        for ci, e in ipairs(entries) do
          if not e.linked then chainHit = false end
          local on = not chainHit and inRange(e.range, lo)
          if on then chainHit = true end
          if on and used[ci] then active[#active + 1] = e end
        end
        local changes, keys = {}, {}
        for _, e in ipairs(active) do
          for _, chg in ipairs(e.changes) do
            changes[#changes + 1] = chg
            keys[#keys + 1] = table.concat(chg.path, ".") .. "=" .. Show(chg.value)
          end
        end
        local key = table.concat(keys, ";")
        local last = looks[#looks]
        if last and last.key == key and last.le and last.le + 1 == lo then
          last.le = hi
        else
          looks[#looks + 1] = { ge = lo, le = hi, changes = changes, key = key }
        end
      end
    end
    for _, l in ipairs(looks) do if l.ge == 0 then l.ge = nil end end
    if #looks > MAX_LOOKS then
      notes[#notes + 1] = T("the Stacks conditions need more than %d looks; they are not drawn by the engine"):format(MAX_LOOKS)
      return nil, {}, notes
    end
    if #looks == 1 and looks[1].key == "" then return nil, used, notes end
    return looks, used, notes
  end

  -- Conditions on the time left (the trigger's 'Remaining Duration'): as secret as the stacks. The engine
  -- draws ONE threshold X per display (a frame's one duration text is its gate, see SortedExtras): a look
  -- below X and one from X up, each the display's data with the changes of the conditions active on that
  -- side (WA's order and Else If chains, as for stacks). Returns { x, below, above, key } (below/above =
  -- { changes, key }) or nil, the condition indices used, and notes for the status line.
  local TIME_SIDE = { ["<"] = "below", ["<="] = "below", [">"] = "above", [">="] = "above" }
  function Engine.TimeLooks(data, ti, rt, noBorder)
    local conds = type(data.conditions) == "table" and data.conditions or {}
    local entries, used, notes = {}, {}, {}
    local x
    for ci, c in ipairs(conds) do
      local ch = type(c) == "table" and c.check or nil
      local e = { linked = c.linked and ci > 1, changes = {} }
      if type(ch) == "table" and ch.trigger == ti and ch.variable == "expirationTime" then
        local v = tonumber(ch.value)
        if not TIME_SIDE[ch.op] or not v or v <= 0 then
          notes[#notes + 1] = T("'Remaining Duration' %s %s cannot be drawn by the engine (use <= or >= and a time above 0)"):format(
            ch.op == "==" and "=" or ch.op == "~=" and "!=" or tostring(ch.op), tostring(ch.value))
        elseif x and v ~= x then
          notes[#notes + 1] = T("'Remaining Duration' at %s s is not drawn: the engine draws one time per display (%s s)"):format(tostring(v), tostring(x))
        else
          x = v
          e.side = TIME_SIDE[ch.op]
          for _, chg in ipairs(c.changes or {}) do
            local p = type(chg) == "table" and Path(data, rt, chg.property, noBorder)
            if p then
              e.changes[#e.changes + 1] = { path = p, value = chg.value }
            else
              local what = Engine.LookName(data, chg)
              if what then notes[#notes + 1] = T("a 'Remaining Duration' condition changes '%s', which the engine cannot vary"):format(what) end
            end
          end
          if #e.changes > 0 then used[ci] = true end
        end
      end
      entries[ci] = e
    end
    if not x or not next(used) then return nil, used, notes end
    local looks = { x = x }
    for _, side in ipairs({ "below", "above" }) do
      local changes, keys, chainHit = {}, {}, false
      for ci, e in ipairs(entries) do
        if not e.linked then chainHit = false end
        local on = not chainHit and e.side == side
        if on then chainHit = true end
        if on and used[ci] then
          for _, chg in ipairs(e.changes) do
            changes[#changes + 1] = chg
            keys[#keys + 1] = table.concat(chg.path, ".") .. "=" .. Show(chg.value)
          end
        end
      end
      looks[side] = { changes = changes, key = table.concat(keys, ";") }
    end
    if looks.below.key == looks.above.key then return nil, used, notes end
    looks.key = ("%s|%s|%s"):format(tostring(x), looks.below.key, looks.above.key)
    return looks, used, notes
  end

  -- Time looks (Engine.TimeLooks) whose only change is the colour of the display's lone %p text: drawn by
  -- the countdown's own colour curve over the time left (the game evaluates it), no looks needed. Returns
  -- { sub, x, edge, below, above, key } or nil. edge: where the curve turns to the 'above' colour; the
  -- threshold itself belongs to the side of the first condition's operator ('<=' / '>': below).
  -- partial: the %p text's colour out of looks that change other things too (a sorted row's text twin
  -- draws it, the row's gates the rest).
  function Engine.DurationColorLooks(data, tl, used, partial)
    local roles = Engine.SubTextRoles(data)
    local n
    local colour = {}
    for _, side in ipairs({ "below", "above" }) do
      for _, chg in ipairs(tl[side].changes) do
        local p = chg.path
        if #p == 2 and p[2] == "text_color" and roles[p[1]] == "p" and type(chg.value) == "table" then
          if n and n ~= p[1] then return nil end
          n = p[1]
          colour[side] = chg.value
        elseif not partial then
          return nil
        end
      end
    end
    if not n then return nil end
    local base = (data.subRegions[n] and data.subRegions[n].text_color) or { 1, 1, 1, 1 }
    local function C(c) return { c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1 } end
    local below, above = C(colour.below or base), C(colour.above or base)
    local firstOp
    for ci in pairs(used or {}) do
      local ch = data.conditions[ci] and data.conditions[ci].check
      if ch and (not firstOp or ci < firstOp[1]) then firstOp = { ci, ch.op } end
    end
    local op = firstOp and firstOp[2]
    local edge = (op == "<=" or op == ">") and tl.x + 0.001 or tl.x
    return { sub = n, x = tl.x, edge = edge, below = below, above = above,
             key = ("%d|%s|%s|%s"):format(n, tostring(edge), table.concat(below, ","), table.concat(above, ",")) }
  end

  -- 'Show On: Always' on an Icon (plan.sides). Two pictures lie at one place there: WeakAuras' own icon beneath, and the game's live icon over it while
  -- the aura is there. WeakAuras' state of the trigger is that of a missing aura all the time (UpdateDelegatedState), so its own icon has the look
  -- without the aura by itself, by every condition, In Combat and other triggers too. The look with the aura comes from the same conditions, read as
  -- if the aura were there: one for every stretch of its stacks and of its time left.
  local function List(t) return type(t) == "table" and t or {} end
  -- the single checks of a check
  local function Each(ch, fn)
    ch = List(ch)
    if ch.variable == "AND" or ch.variable == "OR" then for _, sc in ipairs(List(ch.checks)) do Each(sc, fn) end
    elseif ch.variable ~= nil then fn(ch) end
  end
  -- What a check says with the aura as at tells: true or false; nil where WeakAuras builds no test of it (half set up); a string where something else
  -- than this aura has a say in it (the same string: the same thing). at: { up, stacks, left }; left: seconds, 0 for an aura without an end. Without the
  -- aura no check on the stacks is true, and the end is never (BuffTrigger2.lua UpdateStateWithNoMatch). stacks or left nil with the aura up: the live
  -- icon does not follow them (too many looks), so checks on them are not true. The aura's other values (which spell it is, how many match) are the ones
  -- WeakAuras' state says here, with the aura as without it (Engine.AuraCheck).
  local function Finds(data, ch, ti, at)
    ch = List(ch)
    local v, x, is = ch.variable, tonumber(ch.value), Engine.COMPARE[ch.op or ""]
    if v == "AND" or v == "OR" then
      local stop, open, any = v == "OR", {}, false
      for _, sc in ipairs(List(ch.checks)) do
        local y = Finds(data, sc, ti, at)
        if y == stop then return stop end
        any = any or y ~= nil
        if type(y) == "string" then open[#open + 1] = y end
      end
      if #open > 0 then
        local own = "own "                                                   -- (all of it the aura's own values: nothing else is asked)
        for _, y in ipairs(open) do if not y:find("^own ") then own = "" end end
        return own .. "(" .. table.concat(open, stop and "|" or "&") .. ")"
      end
      if any then return not stop end
      return nil
    end
    if v == "alwaystrue" then return true end
    if v == nil or ch.trigger == nil or ch.value == nil or ch.value == false then return nil end
    if ch.trigger ~= ti or (v == "activationTime" and x) then return ("%s %s %s %s"):format(tostring(ch.trigger), tostring(v), tostring(ch.op), tostring(ch.value)) end
    if v == "show" then return ch.value ~= 0 end
    if v == "buffed" then return (ch.value ~= 0) == at.up end
    if v ~= "stacks" and v ~= "expirationTime" then
      local r = Engine.CheckTrue(data, ch, { [ti] = true })
      if r == "may" then return "own " .. tostring(v) end
      if r then return r == "always" end
      return nil
    end
    if not (x and is) then return nil end
    if v == "stacks" then return at.up and at.stacks ~= nil and is(at.stacks, x) end
    if not at.up then return is(math.huge, x) end
    if at.left == 0 or ch.op == "==" then return false end
    return ch.op == "~=" or (at.left ~= nil and is(at.left, x))
  end

  -- what these icons' looks can change besides Path's: each is drawn from a copy of the display's data, and no sorted row has to follow
  local SIDE_KEYS = { icon = { zoom = true, iconSource = true, displayIcon = true }, subglow = { glowDuration = true },
                      subtext = { text_text = true, text_anchorXOffset = true, text_anchorYOffset = true, text_alpha = true } }
  local PICKED = { iconSource = true, displayIcon = true, glowType = true }
  Engine.SUB_SWITCH = { subglow = "glow", subborder = "border_visible", subtext = "text_visible" }      -- what switches a sub-element on
  function Engine.SidePath(data, property)
    local p = Path(data, "icon", property)
    if p or type(property) ~= "string" then return p end
    local n, key = property:match("^sub%.(%d+)%.(.+)$")
    if not n then return SIDE_KEYS.icon[property] and { property } or nil end
    return List(SIDE_KEYS[List(List(data.subRegions)[tonumber(n)]).type])[key] and { tonumber(n), key } or nil
  end
  -- a look's data with its changes in it, so without conditions; more: further changes
  function Engine.SideData(data, look, more)
    local list = { { path = { "conditions" }, value = {} } }
    for _, from in ipairs({ look.changes, more or {} }) do
      for _, chg in ipairs(from) do list[#list + 1] = chg end
    end
    return Engine.LookData(data, { changes = list })
  end

  -- what dims the whole display makes the live icon see-through as well: the Group Alpha of a group around it, or a Main animation of the alpha
  local function Main(data, use)
    local main = List(List(data.animation).main)
    if main.type == "preset" then main = List(List(Private.anim_presets)[main.preset]) end
    return main.type == "custom" and main[use] and true or false
  end
  function Engine.Dimmed(data)
    local group = data
    if Main(data, "use_alpha") then return true end
    for _ = 1, 50 do
      group = group.parent and WA.GetData(group.parent)
      if not group then break end
      if (tonumber(group.alpha) or 1) < 0.995 then return true end
    end
    return false
  end

  -- What an Always icon needs beside the plain drawing; nil where no condition asks its aura. sides:
  --   off, looks  the look without the aura, and the ones with it (as Engine.StackLooks'; time: { ge, le }). A look: changes, key, on[ci]: whether
  --               condition ci is on in it (true, false, or "wa": as WeakAuras finds, since it hangs on something else), and set[property]: its value,
  --               may: what those others may make of it ({ ci, value }), and sure: a condition on the aura gives it
  --   asks[ci]    condition ci asks the aura, or is an Else If behind one that does
  --   alpha       the display has an alpha for each side (Engine.LiveAlpha)
  --   split[i]    sub-element i is drawn by the game on each side; offs[i]: it can show without the aura, so it has a copy there; offs[0]: the picture has
  --               one too, as the live icon is see-through and WeakAuras' own would shine through it
  --   game[i]     a text the game writes on one side at least: WeakAuras' own stays dark; bare[i]: without the aura nothing is written there
  --   timed       a check on the time left is true without the aura too, by the end that never comes (Engine.PrepareTriggerInfo); quiet: it changes nothing
  --               the engine draws (a sound ...), and stays as it was: never true
  --   endless     an aura without an end looks otherwise than in WeakAuras, which finds no check on its time true (for the game's gates it has much left)
  --   seen        a condition on the aura changes a look; idle: the plain drawing shows all of it right (the live icon covers what differs)
  --   dimmed      as Engine.Dimmed said: planned anew when that changes with the group around it (Engine.Regroup)
  --   notes       what of it all is not seen, for the Display tab
  function Engine.PlanSides(data, ti)
    local conds, subs, notes = List(data.conditions), List(data.subRegions), {}
    local sides = { asks = {}, later = {}, split = {}, offs = {}, game = {}, bare = {}, notes = notes, trigger = ti }
    local chains, draws, cuts, times, cannot, any, asksLook = {}, {}, { [0] = true }, { [0] = true }, {}, false, false
    local function note(s) for _, n in ipairs(notes) do if n == s then return end end notes[#notes + 1] = s end
    local function changes(c) return List(List(c).changes) end
    for ci, c in ipairs(conds) do
      local chain, look = ci > 1 and List(c).linked and chains[ci - 1] or {}, false
      chains[ci] = chain
      for _, chg in ipairs(changes(c)) do look = look or Engine.SidePath(data, List(chg).property) ~= nil end
      draws[ci], chain.draws = look, chain.draws or look
      Each(List(c).check, function(ch)
        local v, x, op = ch.variable, tonumber(ch.value), ch.op
        if ch.trigger ~= ti or not (v == "buffed" or v == "stacks" or v == "expirationTime") or Finds(data, ch, ti, { up = true }) == nil then return end
        chain.aura, any, sides.found = true, true, sides.found or look and v == "buffed" or nil
        if v == "stacks" then
          local r, why = Engine.StackRange({ stacksOperator = op == "~=" and "==" or op, stacks = x })
          if why and look then note((why:gsub("'Stack Count'", "'Stacks'"))) end           -- (its name in a condition)
          if r and r.ge then cuts[r.ge] = true end
          if r and r.le then cuts[r.le + 1] = true end
        elseif v == "expirationTime" then
          chain.late = chain.late or op == ">" or op == ">=" or op == "~="
          if op == "==" then
            if look then note(T("'Remaining Duration' = %s is true for a moment only and cannot be drawn (use <= or >=)"):format(tostring(ch.value))) end
          elseif op ~= "~=" and x > 0 then times[x] = true end
        end
      end)
      sides.asks[ci], asksLook = chain.aura, asksLook or look and chain.aura
    end
    if not any then return nil end
    for ci = #conds - 1, 1, -1 do                                            -- (one after it in its chain does)
      sides.later[ci] = chains[ci + 1] == chains[ci] and (draws[ci + 1] or sides.later[ci + 1]) or nil
    end

    -- What the conditions make of the display with the aura as at tells. Of several changes of one setting the last in the list wins; of an Else If chain
    -- only the first condition that is on counts. One that hangs on something else counts as not true, but what it would do is kept (may); one whose
    -- answer WeakAuras, which never sees the aura, finds otherwise than here does nothing (blind).
    local off, blind
    local function Look(at)
      local l, keys, hit, before, told = { at = at, says = {}, on = {}, set = {}, changes = {} }, {}, false, false, true
      for ci, c in ipairs(conds) do
        if chains[ci] ~= chains[ci - 1] then hit, before, told = false, false, true end
        local y = not hit and Finds(data, List(c).check, ti, at) or false
        l.says[ci], hit, told = y, hit or y == true, told and (off == nil or y == off.says[ci])
        local open = type(y) == "string"
        l.on[ci] = y == true or open and told and "wa"
        if open and not told and (draws[ci] or sides.later[ci]) then blind = blind or not y:find("^own ") end
        for _, chg in ipairs(y and changes(c) or {}) do
          local p, name = Engine.SidePath(data, List(chg).property), sides.asks[ci] and Engine.LookName(data, chg)
          if not p then
            if name then cannot["'" .. name .. "'"] = true end
          elseif told or not open then
            sides.seen = sides.seen or name and true
            local s, v, base = l.set[chg.property], chg.value, nil
            if p[2] then base = subs[p[1]][p[2]] else base = data[p[1]] end
            if v == nil then                                                 -- as WeakAuras reads it (Conditions.lua formatValueForAssignment): white, no words, 0, no
              v = type(base) == "table" and { 1, 1, 1, 1 } or p[2] == "text_text" and "" or type(base) == "number" and 0 or false
            end
            if not s then s = { path = p, base = base, value = base, may = {} }; l.set[chg.property] = s end
            s.sure = s.sure or sides.asks[ci] and not open or nil
            if chg.value == nil and PICKED[p[2] or p[1]] then                -- (one picked from a list, and a picture: as it was)
            elseif open then s.may[#s.may + 1] = { ci, v }
            elseif before then table.insert(s.may, 1, { ci, s.value }); s.value = v     -- (while one of those before it in its chain is on, this one is not)
            else s.value, s.may = v, {} end
          end
        end
        before = before or l.on[ci] == "wa"
      end
      for id, s in pairs(l.set) do
        if not Engine.Same(s.value, s.base) then
          keys[#keys + 1] = id .. "=" .. Show(s.value)
          l.changes[#l.changes + 1] = { path = s.path, value = s.value }
        end
      end
      for i, sub in ipairs(subs) do                                          -- (the engine's texts have no alpha but their colour's)
        local fade, c = l.set[("sub.%d.text_alpha"):format(i)], l.set[("sub.%d.text_color"):format(i)]
        if fade then
          c = List(c and c.value or sub.text_color)
          l.changes[#l.changes + 1] = { path = { i, "text_color" }, value = { c[1] or 1, c[2] or 1, c[3] or 1, (c[4] or 1) * (tonumber(fade.value) or 1) } }
        end
      end
      table.sort(keys)
      l.key = table.concat(keys, ";")
      return l
    end
    -- a setting in a look: its value and what else it may be
    local function State(l, id)
      local s = l.set[id]
      if not s then return "" end
      local t = { Engine.Same(s.value, s.base) and "" or Show(s.value) }
      for _, e in ipairs(s.may) do t[#t + 1] = e[1] .. " " .. Show(e[2]) end
      return table.concat(t, "|")
    end
    off = Look({ up = false })

    -- the live icon's looks: the stretches of the stacks (cuts) and of the time left (times) between which nothing changes; those that come to the same are one
    local function Sorted(set)
      local list = {}
      for n in pairs(set) do list[#list + 1] = n end
      table.sort(list)
      return list
    end
    local all                                                                -- every state there is, before those are one
    local function Stretches(byStacks, byTime)                               -- (one of them not followed: its checks are not true)
      local rows, list = {}, {}
      all = { off }
      local at, from = byStacks and Sorted(cuts) or { 0 }, byTime and Sorted(times) or { 0 }
      for a, lo in ipairs(at) do
        local row = { key = "", lo = lo, hi = at[a + 1] }
        for b, t in ipairs(from) do
          local to, last = from[b + 1], row[#row]
          local l = Look({ up = true, stacks = byStacks and lo or nil, left = byTime and (to and (t + to) / 2 or t + 60) or nil })
          all[#all + 1], l.apart = l, l.key .. "/" .. State(l, "alpha")
          if last and last.apart == l.apart then last.to = to else l.from, l.to = t, to; row[#row + 1] = l end
        end
        for _, l in ipairs(row) do row.key = ("%s%s-%s:%s\n"):format(row.key, l.from, tostring(l.to), l.apart) end
        if rows[1] and rows[#rows].key == row.key then rows[#rows].hi = row.hi else rows[#rows + 1] = row end
      end
      for _, row in ipairs(rows) do
        for _, l in ipairs(row) do
          l.ge, l.le = row.lo > 0 and row.lo or nil, row.hi and row.hi - 1 or nil
          if #row > 1 then l.time = { ge = l.from > 0 and l.from or nil, le = l.to } end
          list[#list + 1] = l
        end
      end
      return list
    end
    local looks, wanted
    for _, by in ipairs({ { true, true }, { true, false, T("'Remaining Duration'") }, { false, true, T("'Stacks'") },
                          { false, false, T("'Stacks' and 'Remaining Duration'") } }) do
      looks = Stretches(by[1], by[2])
      wanted = wanted or looks
      if #looks <= MAX_LOOKS then
        if by[3] then
          local list = Engine.LookWords(wanted)
          note(T("the conditions on this aura make %d looks while it is there%s, and %d is the most that can be drawn: the conditions on %s are left out")
            :format(#wanted, #list <= 90 and " (" .. list .. ")" or "", MAX_LOOKS, by[3]))
        end
        break
      end
    end
    sides.off, sides.looks = off, looks
    for _, chain in ipairs(chains) do
      sides.timed = sides.timed or chain.late and chain.draws or nil
      sides.quiet = sides.quiet or chain.late and not chain.draws or nil
    end
    for _, l in ipairs(looks) do
      local e = not (l.time and l.time.le) and Look({ up = true, stacks = l.at.stacks, left = 0 })
      sides.endless = sides.endless or e and e.key .. "/" .. State(e, "alpha") ~= l.apart or nil
    end

    -- the settings that are not the same on both sides, by what they belong to (0: the display itself), and what something else changes (open)
    local touched, open = {}, {}
    for _, l in ipairs(all) do
      for id, s in pairs(l.set) do
        local i = id == "alpha" and "alpha" or s.path[2] and s.path[1] or 0
        for _, e in ipairs((i ~= 0 or l == off) and s.may or {}) do open[i] = open[i] or not Engine.Same(e[2], s.value) end
        for _, m in ipairs(all) do touched[i] = touched[i] or State(m, id) ~= State(off, id) end
      end
    end
    -- An element that only something else changes, in an Else If that some of the looks with the aura leave to it and others do not ('3 stacks: red; else In
    -- Combat: a glow'), stays WeakAuras' own on both sides, as in 1.3.0 (kept: its settings): the game's would never have that. Not a text the game writes
    -- (plain: by the Display tab alone; was: in 1.3.0, so not 'x%s' where a condition gives it words only WeakAuras has, Engine.WAText), nor one it writes
    -- in a look only ('Always True' switches it on).
    local kept, plain = {}, Engine.SubTextRoles(Engine.SideData(data, { changes = {} }))
    local was = Engine.SubTextRoles(Engine.LookData(data, { changes = { { path = { "uid" }, value = false } } }))
    for i in ipairs(subs) do
      local same, other, sure, names = false, false, not (open[i] and touched[i]), {}
      for k, l in ipairs(sure and {} or all) do
        local as = true
        for _, m in ipairs({ off, l }) do
          for id, s in pairs(m.set) do
            if s.path[2] and s.path[1] == i then
              sure, as = sure or s.sure, as and State(l, id) == State(off, id)
              names["'" .. tostring(Engine.PropName(data, id) or id) .. "'"] = true
            end
          end
        end
        if k > 1 then same, other = same or as, other or not as end          -- (the first is the one without the aura)
      end
      for _, l in ipairs(same and other and not (sure or plain[i]) and all or {}) do sure = sure or Engine.SubTextRoles(Engine.SideData(data, l))[i] end
      if same and other and not (sure or plain[i] and was[i]) then touched[i], kept[i] = nil, names end
    end
    sides.alpha = touched.alpha or nil
    local differs = sides.endless
    for _, y in pairs(touched) do differs = differs or y end
    if not differs then sides.seen = nil end                                 -- (every look is the one without the aura: nothing to tell)
    -- the alphas: the least and the most a side can have
    local function Range(l)
      local s = l.set.alpha or { value = data.alpha, may = {} }
      local lo, hi = 1, 0
      for _, e in ipairs({ { 0, s.value }, unpack(s.may) }) do
        local a = math.max(0, math.min(1, tonumber(e[2]) or 1))
        lo, hi = math.min(lo, a), math.max(hi, a)
      end
      return lo, hi
    end
    -- whether a look can be fainter than the icon without the aura while the same other things are true (In Combat, another trigger ...)
    local function Fainter(l)
      local function At(x, on)
        local s = x.set.alpha or { value = data.alpha, may = {} }
        local v = s.value
        for _, e in ipairs(s.may) do if on[e[1]] then v = e[2] end end
        return math.max(0, math.min(1, tonumber(v) or 1))
      end
      local list, seen = {}, {}
      for _, x in ipairs({ l, off }) do
        for _, e in ipairs(x.set.alpha and x.set.alpha.may or {}) do if not seen[e[1]] then seen[e[1]] = true; list[#list + 1] = e[1] end end
      end
      for n = 0, 2 ^ math.min(#list, 6) - 1 do
        local on = {}
        for b, ci in ipairs(list) do on[ci] = math.floor(n / 2 ^ (b - 1)) % 2 == 1 end
        if At(l, on) < At(off, on) then return true end
      end
      return false
    end
    local _, most = Range(off)
    sides.dimmed = Engine.Dimmed(data)
    local gone, see, faint, cut = most == 0, sides.dimmed, false, false       -- (gone: on one side nothing at all is to be seen)
    for _, l in ipairs(looks) do
      local lo, hi = Range(l)
      for id in pairs(SIDE_KEYS.icon) do cut = cut or State(l, id) ~= State(off, id) end
      local c = List(l.set.color and l.set.color.value or data.color)
      gone, faint, see = gone or hi == 0, faint or Fainter(l), see or lo * (tonumber(c[4]) or 1) < 0.995
    end

    -- What of sub-element i shows in a look (on: were it switched on): "none", "game" (a text the game writes), "ours" (the engine can draw it) or "wa" (it
    -- cannot). By the look's data alone: its conditions are in it.
    local mine = { auraTriggers = { [ti] = sides.timed and "absent" or true } }
    local code, names = Engine.CodeTouchesSubs(data, mine), {}
    local function Shown(l, i, on)
      local d = Engine.SideData(data, l, on and { { path = { i, Engine.SUB_SWITCH[subs[i].type] }, value = true } })
      local sub = d.subRegions[i]
      if sub.type == "subglow" then return sub.glow and "ours" or "none" end
      if sub.type == "subborder" then
        for _, b in ipairs(Engine.BorderSpecs(d)) do if b.i == i then return "ours" end end
        return "none"
      end
      if sub.text_visible == false or Trim(sub.text_text) == "" then return "none" end
      if Engine.SubTextRoles(d)[i] then return "game" end
      names[i] = names[i] or Engine.NamesOther(data, ti, sub.text_text)
      return not (code or names[i]) and Engine.PlainSubText(d, i, sub, mine, "slot") and "ours" or "wa"
    end
    -- what a player sees of words with an aura's time or stacks in a text of WeakAuras' own: "value" (another trigger's, which WeakAuras has), "words" (what
    -- stands around this aura's: 'Left: %p', '(%s)'), or nil
    local function Reads(words)
      if Engine.ReadsAuraOnly(data, mine, words) == false then return "value" end
      return Engine.WordsWithout(data, mine, words, true) and "words" or nil
    end
    local function name(i, key)
      local words = subs[i].type == "subtext" and Engine.TextShown(subs[i]) or ""
      if words ~= "" then return T("the text '%s'"):format(words) end
      return "'" .. tostring(Engine.PropName(data, ("sub.%d.%s"):format(i, key)) or subs[i].type):gsub(": .*$", "") .. "'"
    end
    local unread, half, coded, named, over, wordy, dim, hidden, lost, empty, taken, only = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
    local need = #looks > 1 or sides.alpha or sides.timed
    for i, sub in ipairs(subs) do
      local key, decor = Engine.SUB_SWITCH[List(sub).type], Engine.DECOR[List(sub).type]
      if key then
        local function May(l)                                                -- ... also where only something else switches it on
          local s, w = l.set[("sub.%d.%s"):format(i, key)], Shown(l, i)
          for _, e in ipairs(s and s.may or {}) do if w == "none" and e[2] then w = Shown(l, i, true) end end
          return w
        end
        -- a text these conditions change, with words around the aura's time or stacks: they are what WeakAuras writes without the aura
        local there = sub.type == "subtext" and Engine.SideData(data, off).subRegions[i].text_text
        local on = there and off.set[("sub.%d.%s"):format(i, key)]
        local words = there and (touched[i] or there ~= sub.text_text or on and on.value and not on.base) and Engine.WordsWithout(data, mine, there)
        if words then
          off.changes[#off.changes + 1] = { path = { i, "text_text" }, value = words }
          if Shown(off, i, true) ~= "ours" then table.remove(off.changes) end
        end
        local without = May(off)
        -- (the time or the stacks a condition gives it for the missing aura, where they are another trigger's: 'Dynamic Information')
        if without == "game" and (there ~= sub.text_text or on and on.value) and Engine.OwnWords(data, there) then without = "wa" end
        sides.bare[i] = without == "game" or nil
        local kinds = { [without] = true }
        only[i] = without == "game" and Shown(off, i) == "none" or nil
        for _, l in ipairs(looks) do
          local w = May(l)
          kinds[w], touched[i] = true, touched[i] or w ~= without and not kept[i]
          only[i] = only[i] and Shown(l, i) == "none" or nil
        end
        local others = there and (only[i] or not (kinds.wa or kinds.ours or kinds.game))
        if only[i] then kinds.game = nil end                                 -- (only something else ever switches it on: WeakAuras' own words, as in 1.3.0)
        if others and not kept[i] then
          local function Given(l)                                            -- (by which conditions something else gives it words a player sees in a look)
            local s, list = l.set[("sub.%d.%s"):format(i, key)], {}
            local lit = not s and sub[key] ~= false or s and s.value
            for _, e in ipairs(s and s.may or {}) do lit = lit or e[2] end
            for _, e in ipairs(lit and List(l.set[("sub.%d.text_text"):format(i)]).may or {}) do
              if Engine.OwnWords(data, e[2]) or Reads(e[2]) then list[#list + 1] = e[1] end
            end
            return table.concat(list, ",")
          end
          local first = Given(off)
          local given, apart = first ~= "", false
          for _, l in ipairs(looks) do
            local g = Given(l)
            given, apart = given or g ~= "", apart or g ~= first
          end
          if touched[i] and only[i] and Reads(there) or given and (touched[i] or apart) then cannot[name(i, key)] = true end
        end
        -- so does one that something else gives other words, where the conditions on the aura leave it alone ('x%s'; In Combat: 'FIGHT'), but not at alpha 0:
        -- none of WeakAuras' own is to be seen there
        local stays = most > 0 and kinds.game and plain[i] and not (was[i] or touched[i])
        if stays then
          kinds.game = nil
          for _, l in ipairs(looks) do l.changes[#l.changes + 1] = { path = { i, key }, value = false } end
        end
        -- Words only WeakAuras can write on one side, and the aura's time or stacks on the other: WeakAuras' own text does not go as the aura comes. So each is
        -- as in 1.3.0: a text that was WeakAuras' own then stays so on both sides, and one the game wrote is the Display tab's in every look. Where a condition
        -- switches on the words for the missing aura, both are seen with the aura (Engine.ShowsOther).
        local both = false
        if kinds.wa and kinds.game then
          local own = not (plain[i] and was[i]) and (without == "wa" or without == "ours")
          both = not own and without == "wa" and on and on.value
          for _, l in ipairs(looks) do
            if own then l.changes[#l.changes + 1] = { path = { i, key }, value = false }
            elseif plain[i] and not both and May(l) == "wa" then l.changes[#l.changes + 1] = { path = { i, "text_text" }, value = sub.text_text } end
          end
          if own then kinds.game = nil end
        end
        sides.game[i] = kinds.game
        if touched[i] and kinds.wa then
          (both and over or kinds.game and half or names[i] and named or code and sub.type == "subtext" and coded or unread)[name(i, key)] = true
        -- one that something else changes too stays WeakAuras' own where only the alpha differs, but where one side is not to be seen at all
        elseif kinds.ours and not kinds.wa and (touched[i] or (sides.alpha and (gone or not (open[i] or code)))) then
          sides.split[i], sides.offs[i], need = true, without == "ours" and most > 0 or nil, true
        end
        for n in pairs(not sides.split[i] and kept[i] or {}) do cannot[n] = true end
        if sides.alpha and not sides.split[i] and (both or not kinds.game) and (without == "ours" or without == "wa" or stays) then dim[name(i, key)] = true end
      elseif decor and sides.alpha and (sub[decor[2]] ~= false or Engine.SubPropOn(data, i, decor[2], mine)) then
        dim[name(i, decor[2])] = true
      end
    end
    for _, l in ipairs(looks) do
      local n, roles, list = 0, Engine.SubTextRoles(Engine.SideData(data, l)), l.changes
      for _, chg in ipairs(list) do                                           -- (what the live icon has of its own: its picture, and the texts the game writes)
        local i = chg.path[2] and chg.path[1]
        need = need or (i and (sides.game[i] or plain[i])) or (not i and chg.path[1] ~= "alpha")
      end
      for i, sub in ipairs(subs) do
        local key = Engine.SUB_SWITCH[List(sub).type]
        if sides.split[i] and sub.type == "subglow" and Shown(l, i) == "ours" then n = n + 1 end
        if roles[i] ~= plain[i] then taken[roles[i] or ""] = true end
        if key and not (sides.split[i] or roles[i]) then list[#list + 1] = { path = { i, key }, value = false } end
      end
      if n > 1 then note(T("only the first Glow that is on with the aura is drawn")) end
      local source = l.set.iconSource and tonumber(l.set.iconSource.value) or -1
      sides.tabIcon = sides.tabIcon or not l.set.iconSource or source == tonumber(data.iconSource) or nil
      if source > 0 and source ~= ti and source ~= data.iconSource then          -- (the one of the Display tab: Engine.SettingNotes)
        note(T("'Icon Source' names trigger %d, whose icon the game cannot show: with the aura the icon is the aura's own"):format(source))
      end
      -- from here a look's changes make the whole data the live icon is drawn from (Engine.LookData): its conditions are in it, what stays WeakAuras' own
      -- lies above it on both sides, and the alpha and WeakAuras' own animations go by the frames around it
      for _, key in ipairs({ "conditions", "animation" }) do list[#list + 1] = { path = { key }, value = {} } end
      list[#list + 1] = { path = { "alpha" }, value = data.alpha }
    end

    -- The live icon is see-through: WeakAuras' own beneath it would shine through, so the picture has a copy too; so has one of another cut or another picture
    -- (cut), as the game's icons have round, see-through corners. Not where that one shows what a still copy cannot (another trigger's picture or swipe, a
    -- colour by something else): there it stays, as in 1.3.0, and the live one is never fainter than it (floor; Engine.LiveAlpha).
    if (see or cut) and most > 0 and asksLook then
      local info, source = Engine.InfoTrigger(data), tonumber(Engine.SideData(data, off).iconSource) or -1
      local function Gives(k)                                              -- the time and the picture another trigger gives WeakAuras' own icon
        local t = k ~= ti and List(List(data.triggers)[k]).trigger
        if not t then return false, false end
        if t.type == "aura2" or Engine.MakesCopies(t) then return true, true end
        return Engine.TriggerGives(t)
      end
      local from = Engine.ProgressFrom(data, data.progressSource) or info
      local icon = source ~= 0 and select(2, Gives(source < 0 and info or source))
      local loose = open[0] or data.foreverPowerColor or Engine.CodeTouchesSubs(data, mine, true) or icon or (data.cooldown and (from == 0 or (Gives(from)))) or false
      sides.noPicture = source ~= 0 and (source < 0 and info or source) ~= ti and not icon or nil          -- (WeakAuras shows the fallback icon then)
      if not loose then sides.offs[0], need = true, true
      elseif faint then
        sides.floor = true
        local function Clear(l) return (tonumber(List(l.set.color and l.set.color.value or data.color)[4]) or 1) < 0.995 end
        local shines = sides.dimmed or Range(off) < 0.995
        for _, l in ipairs(looks) do shines = shines or Clear(l) end
        if shines then note(T("the icon is see-through, so while the aura is there your own icon shows through the one the game draws")) end
        note(T("'Alpha' cannot go below the one without the aura here, as your own icon has to stay beneath the one the game draws: it shows what something else gives it (such as 'In Combat', another trigger or custom code)"))
      elseif see then note(T("the icon is see-through, so while the aura is there your own icon shows through the one the game draws")) end
    end

    -- the changes of condition ci, and of the others with the very same check, which are on and off with it (none of them an Else If)
    local function SameCheck(a, b)
      a, b = List(a), List(b)
      for _, k in ipairs({ "trigger", "variable", "op", "value" }) do if tostring(a[k]) ~= tostring(b[k]) then return false end end
      if a.variable ~= "AND" and a.variable ~= "OR" then return true end     -- (the options keep the list of a check that was several once)
      local x, y = List(a.checks), List(b.checks)
      for k = 1, math.max(#x, #y) do if not SameCheck(x[k], y[k]) then return false end end
      return true
    end
    local function Together(ci)
      local list = {}
      local function Alone(k) return chains[k] ~= chains[k - 1] end
      for cj, c in ipairs(conds) do
        if cj == ci or Alone(cj) and Alone(ci) and SameCheck(List(c).check, List(conds[ci]).check) then
          for _, chg in ipairs(changes(c)) do list[#list + 1] = chg end
        end
      end
      return list
    end
    -- what something else changes and the game's drawing does not follow: on the live icon, and on what is a still copy without the aura too
    for _, l in ipairs(all) do
      for id, s in pairs(l.set) do
        local i, key = s.path[2] and s.path[1], s.path[2]
        for _, e in ipairs(id ~= "alpha" and s.may or {}) do
          local still = key and key ~= Engine.SUB_SWITCH[subs[i].type] or not i and sides.offs[0]
          -- (or the aura's time or stacks in a text of WeakAuras' own, which has none to write)
          local bare = key == "text_text" and Trim(e[2]) ~= "" and not Engine.OwnWords(data, e[2]) and not Engine.Same(e[2], s.value)
          local lit = key == "text_visible" and e[2]
          local own, given, words = false, nil, nil                          -- (switched on with words of its own: WeakAuras' own text then)
          for _, chg in ipairs((key == "text_text" and not bare or lit) and not sides.split[i] and Together(e[1]) or {}) do
            local p = List(chg).property
            if p == ("sub.%d.text_visible"):format(i) then own = chg.value end
            if p == ("sub.%d.text_text"):format(i) then
              words = chg.value
              if Engine.OwnWords(data, words) then given = Trim(words) end
            end
          end
          own = own and (given or key == "text_text")
          if own and given and sides.alpha then dim[T("the text '%s'"):format(given)] = true end
          for _, m in ipairs(own and given and sides.game[i] and looks or {}) do     -- (the game writes it too then: both are seen)
            if Shown(m, i) == "game" then over[name(i, key)] = true end
          end
          if i and only[i] and (lit or key == "text_text") then
            -- (switched on by something else alone, maybe with words of its own: of 'Left: %p' WeakAuras shows the words)
            words = key == "text_text" and e[2] or words or List(off.set[("sub.%d.text_text"):format(i)]).value or subs[i].text_text
            local seen, shown = Reads(words), T("the text '%s'"):format((Trim(words):gsub("|", "||")))
            if seen and lit and sides.alpha then dim[shown] = true end
            if seen == "words" and most > 0 then wordy[shown] = true
            elseif lit and not (seen or own) then hidden["'" .. tostring(Engine.PropName(data, id) or id) .. "'"] = true end
          elseif bare or (not own and not Engine.Same(e[2], s.value) and (not i or sides.split[i] or sides.game[i]) and (still or l ~= off)) then
            (bare and not (sides.split[i] or sides.game[i]) and empty or still and lost or hidden)["'" .. tostring(Engine.PropName(data, id) or id) .. "'"] = true
          end
        end
      end
    end
    if taken.time then note(T("a second text with the aura's time is not drawn (one per display)")) end
    if taken.stacks then note(T("a second text with the aura's stacks is not drawn (one per display)")) end
    local function say(set, text)
      local list = Sorted(set)
      if #list > 0 then note(text:format(#list < 2 and list[1] or table.concat(list, ", ", 1, #list - 1) .. T(" and ") .. list[#list])) end
    end
    say(cannot, T("%s cannot follow the aura: with the aura you see the same as without it"))
    say(unread, T("%s cannot follow the aura: the game draws no text that is turned, stands more than 150 px away or has other values than this aura's %%p, %%t, %%s, %%n and %%i. With the aura you see the same as without it"))
    say(coded, T("%s cannot follow the aura, as the display's custom code may change such a text: with the aura you see the same as without it"))
    say(named, T("%s cannot follow the aura, as the name and the icon are those of another trigger here (see 'Dynamic Information'): with the aura you see the same as without it"))
    say(half, T("of %s you see only the aura's time or stacks, no other words: the game draws none that are turned, more than 150 px away, changed by custom code or with other values than this aura's %%p, %%t, %%s, %%n and %%i"))
    say(most > 0 and over or {}, T("what WeakAuras writes in %s without the aura stays while the aura is there, at the same place as the aura's time or stacks: use two texts at two places"))
    if blind then
      note(T("a condition asks for this aura and for something else at once (such as 'In Combat', also by an Else If): while the aura is there it does nothing. For another look, duplicate the display and let the Load tab or another trigger decide which one shows"))
    end
    local grows = Main(data, "use_scale")
    for ci, c in ipairs(conds) do
      for _, chg in ipairs(sides.asks[ci] and {} or changes(c)) do
        local p = List(chg).property
        grows = grows or (p == "width" or p == "height") and tonumber(chg.value) ~= tonumber(data[p])
      end
    end
    for i in pairs(grows and sides.split or {}) do
      if subs[i].type == "subglow" then note(T("the Glow keeps its size while the icon changes its own")) end
    end
    say(hidden, T("something else (such as 'In Combat') changes %s too: you will not see that while the aura is there"))
    say(lost, T("something else (such as 'In Combat') changes %s too: you will not see that at all"))
    say(wordy, T("something else (such as 'In Combat') switches %s on: you see the words only, as WeakAuras does not have the aura's time and stacks on a display the game draws"))
    say(empty, T("a condition on something else than this aura gives %s the aura's time or stacks. WeakAuras does not have them on a display the game draws, so they stay empty there"))
    say(dim, most > 0 and T("WeakAuras draws %s itself, as bright with the aura as without it")
      or T("WeakAuras draws %s itself, as bright with the aura as without it: at alpha 0 here, so you will not see that at all"))

    if not need then sides.idle = true; return sides end
    -- for the display's signature: all of the above that is drawn
    local keys = { off.key, State(off, "alpha"), tostring(sides.alpha), tostring(sides.floor), tostring(sides.noPicture) }
    for i = 0, #subs do keys[#keys + 1] = (sides.split[i] and "s" or "") .. (sides.offs[i] and "o" or "") .. (sides.game[i] and "g" or "") end
    for _, l in ipairs(looks) do
      keys[#keys + 1] = l.apart
      for ci in ipairs(sides.alpha and conds or {}) do keys[#keys + 1] = tostring(l.on[ci]) end
    end
    sides.key = table.concat(keys, "|")
    return sides
  end

  -- Auto-clone 'All' (Engine.GroupTrigger, pattern "all"): a member's copy draws the live aura while the member
  -- has it and the display while they lack it (Engine.ApplyCopies). WA tells its clones apart by the trigger's
  -- 'Aura(s) Found' (variable 'buffed', a bool: 1 = has it); conditions on it become two looks, 'on' for the live
  -- aura's slot and 'off' for the Missing clip, each the display's data with the changes active on that side
  -- (WA's order and Else If chains, as for stacks). Only what the copies' looks read from the data can vary:
  -- colour and desaturation, and alpha on unit frames only (frame = true): elsewhere the copies lie inside the
  -- display, whose alpha WA sets from its own state, which is never 'buffed' (hunk P3). Returns
  -- { on = { changes, key }, off = { changes, key }, key }, or nil and why it cannot be drawn.
  local BUFFED_PROPS = {
    icon = { color = true, desaturate = true }, texture = { color = true, desaturate = true },
    stopmotion = { foregroundColor = true, backgroundColor = true, desaturateForeground = true,
                   desaturateBackground = true },
  }
  function Engine.BuffedLooks(data, ti, rt, frame)
    local conds = type(data.conditions) == "table" and data.conditions or {}
    local entries, kinds, chain = {}, {}, 0
    -- several checks in one ('All of', 'Any of'); a list the options kept on a single check counts for nothing, as in WA
    local function combined(ch)
      return type(ch.checks) == "table" and (ch.variable == nil or ch.variable == "AND" or ch.variable == "OR")
    end
    local function buffed(ch)
      if type(ch) ~= "table" then return false end
      if combined(ch) then
        for _, sc in ipairs(ch.checks) do if buffed(sc) then return true end end
        return false
      end
      return ch.trigger == ti and ch.variable == "buffed"
    end
    -- what an Else If chain checks: 'buffed', other things, or both (then WA's chain depends on the others)
    local function mark(kind)
      local k = kinds[chain]
      kinds[chain] = (k == nil or k == kind) and kind or "mixed"
    end
    for ci, c in ipairs(conds) do
      if not (type(c) == "table" and c.linked and ci > 1) then chain = chain + 1 end
      local ch = type(c) == "table" and c.check or nil
      if buffed(ch) then
        if combined(ch) then
          return nil, T("a condition combines 'Aura(s) Found' with other checks, which the engine cannot draw per member")
        end
        local e = { chain = chain, on = (ch.value == 1 or ch.value == true), changes = {} }
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          local p = type(chg) == "table" and chg.property or nil
          if p == "alpha" and not frame then
            return nil, T("an 'Aura(s) Found' condition changes the alpha, which the engine draws per member only on unit frames (a Dynamic Group that groups by unit frame): elsewhere the copies lie inside the display, which WeakAuras keeps at one alpha for all of them")
          elseif p == "alpha" or (BUFFED_PROPS[rt] and BUFFED_PROPS[rt][p]) then
            e.changes[#e.changes + 1] = { path = { p }, value = chg.value }
          elseif p ~= nil then
            return nil, T("an 'Aura(s) Found' condition changes '%s'; per member the engine draws changes of colour and desaturation (and of alpha on unit frames)"):format(Engine.PropName(data, p) or tostring(p))
          end
        end
        entries[#entries + 1] = e
        mark("buffed")
      elseif type(ch) == "table" and (ch.variable ~= nil or ch.checks ~= nil) then
        mark("other")
      end
      if kinds[chain] == "mixed" then
        return nil, T("an Else If chain of conditions mixes 'Aura(s) Found' with other checks, which the engine cannot draw per member")
      end
    end
    -- per side, the first condition of each chain that holds there (an active one ends its chain)
    local looks = {}
    for _, side in ipairs({ "on", "off" }) do
      local changes, keys, hit = {}, {}, {}
      for _, e in ipairs(entries) do
        if not hit[e.chain] and e.on == (side == "on") then
          hit[e.chain] = true
          for _, chg in ipairs(e.changes) do
            changes[#changes + 1] = chg
            keys[#keys + 1] = chg.path[1] .. "=" .. Show(chg.value)
          end
        end
      end
      looks[side] = { changes = changes, key = table.concat(keys, ";") }
    end
    looks.key = looks.on.key .. "|" .. looks.off.key
    return looks
  end
end

-- One aura2 trigger -> its part of the plan. Reasons it cannot be drawn go through no().
-- Blizzard's aura containers refuse to pick auras by spell id where that could single out an encounter
-- debuff (Blizzard_AuraContainerUtil.lua, CanApplyIdentityCandidateFilters): debuffs on friendly units
-- (you, your pet, a friendly target) and buffs on hostile units, unless the spell is never secret.
-- Player and pet are always friendly; target and focus depend on who is targeted.
local function NeverSecret(ids)
  if not (C_Secrets and C_Secrets.GetSpellAuraSecrecy and Enum.SecrecyLevel) then return false end
  if #ids == 0 then return false end
  for _, id in ipairs(ids) do
    local ok, level = pcall(C_Secrets.GetSpellAuraSecrecy, id)
    if not ok or level ~= Enum.SecrecyLevel.NeverSecret then return false end
  end
  return true
end

-- Fingerprints of debuffs seen on you while auras were plain: spellId -> { duration, dispel, flags }.
-- Blizzard's containers may not filter debuffs on you by spell, but they may filter by these properties
-- (Blizzard_AuraContainerUtil.lua, DoesAuraPassCandidateFilters), so a debuff is matched by all of them.
local FP_FLAGS = { "canApplyAura", "isStealable", "isBossAura", "nameplateShowAll", "nameplateShowPersonal",
                   "isFromPlayerOrPlayerPet" }

local function Fingerprints()
  local sv = SV()
  if not sv then return nil end
  sv.foreverEngine = sv.foreverEngine or {}
  sv.foreverEngine.fingerprints = sv.foreverEngine.fingerprints or {}
  return sv.foreverEngine.fingerprints
end

-- Every aura with a dispel type (or stealable) EverAuras could read while auras were plain, on any unit
-- it can read, plus the untyped debuffs on you: spellId -> { k = "HARMFUL" | "HELPFUL", d = dispelName
-- or "", s = isStealable, b = isBossAura, pp / np = seen cast by a player / by a non-player, m = seen
-- cast by you, t = last seen }. Property-based displays take their sound spell ids from here: the game
-- plays aura sounds by spell id only.
local MAX_SEEN_TOTAL, MAX_SOUND_IDS = 3000, 5000
local seenCount
local seenVersion = 0   -- bumped whenever the memory learns something; invalidates cached id lists
local function AuraSeen()
  local sv = SV()
  if not sv then return nil end
  sv.foreverEngine = sv.foreverEngine or {}
  local fe = sv.foreverEngine
  if not fe.auraSeen then
    fe.auraSeen = {}
    -- development builds kept one list per display ("HARMFUL;t=Poison" -> ids): fold them in
    for key, set in pairs(fe.propertySeen or {}) do
      local filter, dn = tostring(key):match("^(%u+)"), tostring(key):match("t=(%a+)")
      if filter and type(set) == "table" then
        for id in pairs(set) do
          if type(id) == "number" then fe.auraSeen[id] = { k = filter, d = dn or "", t = 0 } end
        end
      end
    end
    fe.propertySeen = nil
  end
  if not seenCount then
    seenCount = 0
    for _ in pairs(fe.auraSeen) do seenCount = seenCount + 1 end
  end
  return fe.auraSeen
end

-- Would the game's candidate filters pass an aura remembered as e?
local function SeenMatches(e, cand)
  if not cand then return true end
  local dn = (e.d ~= nil and e.d ~= "") and e.d or nil
  if cand.includeDispelTypes and not (dn and cand.includeDispelTypes[dn]) then return false end
  if cand.excludeDispelTypes and dn and cand.excludeDispelTypes[dn] then return false end
  if cand.isStealable ~= nil and (e.s == true) ~= cand.isStealable then return false end
  if cand.isBossAura ~= nil and (e.b == true) ~= cand.isBossAura then return false end
  if cand.isFromPlayerOrPlayerPet == true and not e.pp then return false end
  if cand.isFromPlayerOrPlayerPet == false and not e.np then return false end
  return true
end

-- The candidate filters a plan hands to the game (composites: the part that draws the aura).
local function PlanCandidate(plan)
  if plan.candidate then return plan.candidate end
  local p = plan.parts
  local part = p and (p.found or p.missing or (p.remaining[1] and p.remaining[1].part))
  return part and part.candidate
end

-- The game's own spell tables per dispel type (ForeverDispelData.lua, generated from the client's
-- SpellCategories / SpellEffect tables): a "Poison debuff on you" display has its sounds from the first
-- poison on, without learning. Only for plans whose filters are dispel types alone: the tables know
-- nothing about stealable, boss auras, who cast it or 'Own Only'.
local DATA_TYPE = { Magic = "Magic", Curse = "Curse", Disease = "Disease", Poison = "Poison", Enrage = "Enrage", [""] = "Enrage" }
local ALL_TYPES = { Magic = true, Curse = true, Disease = true, Poison = true, Enrage = true }
local function TableLists(plan, cand)
  local data = Private.ForeverDispelData
  local kinds = data and data[plan.filter]
  if not (kinds and cand) then return nil end
  if (plan.filterString or ""):find("PLAYER", 1, true) then return nil end
  for k in pairs(cand) do
    if k ~= "includeDispelTypes" then return nil end
  end
  local lists, used = {}, {}
  for dn in pairs(cand.includeDispelTypes or ALL_TYPES) do
    local key = DATA_TYPE[dn]
    if key and not used[key] and kinds[key] then used[key] = true; lists[#lists + 1] = kinds[key] end
  end
  return lists
end

-- The spell ids a property-based plan's sounds are registered for: the game's tables plus the learned
-- memory, sorted. Returns ids, how many, how many came from the tables, and a checksum. Cached per plan
-- until the memory learns something: the status line asks on every update.
local idCache = setmetatable({}, { __mode = "k" })
local function SeenIds(plan)
  local c = idCache[plan]
  if c and c.v == seenVersion then return c.ids, #c.ids, c.fromTables, c.sum end
  local set, ids, fromTables = {}, {}, 0
  local cand = PlanCandidate(plan)
  for _, list in ipairs(TableLists(plan, cand) or {}) do
    for _, id in ipairs(list) do
      if not set[id] then set[id] = true; ids[#ids + 1] = id; fromTables = fromTables + 1 end
    end
  end
  local seen = AuraSeen()
  if seen then
    local own = (plan.filterString or ""):find("PLAYER", 1, true) ~= nil
    for id, e in pairs(seen) do
      if #ids >= MAX_SOUND_IDS then break end
      if not set[id] and e.k == plan.filter and (not own or e.m) and SeenMatches(e, cand) then
        set[id] = true
        ids[#ids + 1] = id
      end
    end
  end
  table.sort(ids)
  local sum = 0
  for i, id in ipairs(ids) do sum = (sum + id * (i % 7 + 1)) % 2147483647 end
  idCache[plan] = { v = seenVersion, ids = ids, fromTables = fromTables, sum = sum }
  return ids, #ids, fromTables, sum
end

-- Remember one plain aura; true when that changes which displays it matches.
local function RecordAura(seen, a, filter, unit)
  local id, dn = a.spellId, a.dispelName
  if type(id) ~= "number" or issecretvalue(id) or issecretvalue(dn) then return false end
  local st = a.isStealable
  if issecretvalue(st) then st = nil end
  local typed = type(dn) == "string" and dn ~= ""
  if not typed and st ~= true and not (unit == "player" and filter == "HARMFUL") then return false end
  local e = seen[id]
  local changed = false
  if not e then
    if seenCount >= MAX_SEEN_TOTAL then return false end
    e, changed = {}, true
    seen[id] = e
    seenCount = seenCount + 1
  end
  local function set(k, v) if e[k] ~= v then e[k] = v; changed = true end end
  set("k", filter)
  set("d", typed and dn or "")
  if type(st) == "boolean" then set("s", st) end
  local b = a.isBossAura
  if type(b) == "boolean" and not issecretvalue(b) then set("b", b) end
  local p = a.isFromPlayerOrPlayerPet
  if type(p) == "boolean" and not issecretvalue(p) then
    if p then set("pp", true) else set("np", true) end
  end
  local src = a.sourceUnit
  if type(src) == "string" and not issecretvalue(src) and (src == "player" or src == "pet" or src == "vehicle") then
    set("m", true)
  end
  e.t = time and time() or 0   -- recency only: no re-registration for it
  if changed then seenVersion = seenVersion + 1 end
  return changed
end

-- One fingerprint for a set of ids (the ranks of a spell): the longest duration, and every other
-- property only where all known ranks agree. nil when none of them has been seen yet.
local function FingerprintOf(ids)
  local all = Fingerprints()
  if not all then return nil end
  local out, seen = { flags = {} }, 0
  for _, id in ipairs(ids) do
    local fp = all[id]
    if type(fp) == "table" then
      seen = seen + 1
      out.duration = math.max(out.duration or 0, tonumber(fp.duration) or 0)
      if seen == 1 then
        out.dispel = fp.dispel
        for _, k in ipairs(FP_FLAGS) do out.flags[k] = fp[k] end
      else
        if out.dispel ~= fp.dispel then out.dispel = nil end
        for _, k in ipairs(FP_FLAGS) do if out.flags[k] ~= fp[k] then out.flags[k] = nil end end
      end
    end
  end
  return seen > 0 and out or nil
end

local durWatch = {}   -- uid -> true: a display waiting for a debuff's fingerprint (re-added once seen)
local fpUsers = {}    -- uid -> true: displays that match debuffs on you by fingerprint
local lateUsers = {}  -- uid -> true: time-left displays that want the aura's total duration (late clip)

-- A spell's aura duration from its description ("... over 15 sec", "for 12 sec", "lasts 30 sec",
-- "18 sec." at the end): the only source for a DoT you have never seen out of combat, since casting it
-- starts the fight. Plain data; cached per id. nil when the description has no duration.
local descDurations = {}
local DESC_PATTERNS = {
  "over (%d+%.?%d*) sec", "for (%d+%.?%d*) sec", "lasts (%d+%.?%d*) sec", "lasting (%d+%.?%d*) sec",
  "within (%d+%.?%d*) sec", "next (%d+%.?%d*) sec", "over (%d+%.?%d*) min", "for (%d+%.?%d*) min",
}
local function DescribedDuration(id)
  local cached = descDurations[id]
  if cached ~= nil then return cached or nil end
  descDurations[id] = false
  if not (C_Spell and C_Spell.GetSpellDescription) then return nil end
  local ok, desc = pcall(C_Spell.GetSpellDescription, id)
  if not ok or type(desc) ~= "string" or issecretvalue(desc) or desc == "" then return nil end
  local best
  for _, pat in ipairs(DESC_PATTERNS) do
    for n in desc:gmatch(pat) do
      local v = tonumber(n)
      if v and pat:find("min") then v = v * 60 end
      if v and v > 0 and v > (best or 0) then best = v end
    end
  end
  if best then descDurations[id] = best end
  return best
end

-- The longest known total duration of a set of ids: from a plain sighting (fingerprints, 0.1 s steps,
-- every unit's auras feed them) or, failing that, from the spell descriptions.
local function LearnedDuration(ids)
  local all = Fingerprints()
  local best
  for _, id in ipairs(ids) do
    local fp = all and all[id]
    local d = type(fp) == "table" and tonumber(fp.duration)
    if d and d > 0 and d > (best or 0) then best = d end
  end
  if best then return best end
  for _, id in ipairs(ids) do
    local d = DescribedDuration(id)
    if d and d > (best or 0) then best = d end
  end
  return best
end

-- The candidate filters for WeakAuras' property options of trigger t, or nil; plus a key and a
-- description for the status line.
local function PropertyFilters(t, no)
  local cf, keys, words = {}, {}, {}
  if t.use_debuffClass and type(t.debuffClass) == "table" then
    local inc, names, none = {}, {}, false
    for class, on in pairs(t.debuffClass) do
      if on then
        if class == "none" then
          none = true
        elseif DISPEL_NAMES[class] then
          for _, dn in ipairs(DISPEL_NAMES[class]) do inc[dn] = true end
          names[#names + 1] = DISPEL_NAMES[class][1]
        else
          no(T("the Aura trigger uses the Debuff Type '%s', which the game's engine cannot do"):format(tostring(class)))
        end
      end
    end
    table.sort(names)
    if none and #names > 0 then
      no(T("the Aura trigger uses the Debuff Type 'None' together with other types, which the game's engine cannot do (make a display for each)"))
    elseif none then
      cf.excludeDispelTypes = {}
      for _, list in pairs(DISPEL_NAMES) do
        for _, dn in ipairs(list) do cf.excludeDispelTypes[dn] = true end
      end
      keys[#keys + 1] = "t=none"
      words[#words + 1] = T("without a dispel type")
    elseif #names > 0 then
      cf.includeDispelTypes = inc
      keys[#keys + 1] = "t=" .. table.concat(names, "+")
      words[#words + 1] = T("of type %s"):format(table.concat(names, T(" or ")))
    end
  end
  local FLAG_WORDS = {
    isStealable = { T("stealable"), T("not stealable") },
    isBossAura = { T("a boss aura"), T("not a boss aura") },
    isFromPlayerOrPlayerPet = { T("cast by a player"), T("not cast by a player") },
  }
  for _, pair in ipairs(PROPERTY_FLAGS) do
    local v = t[pair[1]]
    if v == true or v == false then
      cf[pair[2]] = v
      keys[#keys + 1] = pair[2] .. "=" .. tostring(v)
      words[#words + 1] = FLAG_WORDS[pair[2]][v and 1 or 2]
    end
  end
  if not next(cf) then return nil, "", nil end
  return cf, table.concat(keys, ","), table.concat(words, ", ")
end

local function HasEntries(on, list)
  if not on or type(list) ~= "table" then return false end
  for _, v in ipairs(list) do
    if Trim(tostring(v)) ~= "" then return true end
  end
  return false
end

-- WeakAuras' own rules for whether an Aura trigger option takes effect on Forever, where IsRetail and
-- IsCataOrMistsOrRetail are false and IsForever is true (M33kAuras Init.lua:390-399, 451-536), from
-- BuffTrigger2.lua (BuffTrigger.Add, createScanFunc). A box WA ignores (one its options hide for this unit,
-- Show On or Auto-clone mode that stayed ticked, or one ticked without its value) has no effect in WA either,
-- so it does not keep a display from the engine.
-- IsGroupTrigger (BuffTrigger2.lua:200-203): a unit setting that matches several units
function Engine.IsGroupTrigger(t)
  local u = t.unit or "player"
  return u == "group" or u == "party" or u == "raid" or u == "boss" or u == "nameplate" or u == "arena" or u == "multi"
end
-- CanHaveMatchCheck (209-221): whether WA checks each match (stack count, time, the property, ignore, total and
-- tooltip filters): always on several units; on one unit on Found and Match Count, on Always only with
-- Auto-clone, never on Missing
function Engine.CanHaveMatchCheck(t)
  if Engine.IsGroupTrigger(t) then return true end
  local s = t.matchesShowOn
  if s == "showOnMissing" then return false end
  if s == "showOnActive" or s == "showOnMatches" or not s then return true end
  return t.showClones and true or false
end
-- their names on the Trigger tab (M33kAurasOptions BuffTrigger2.lua), for the reasons
Engine.OPTION_NAMES = {
  useNamePattern = "Name Pattern Match", useIgnoreName = "Ignored Name(s)", useIgnoreExactSpellId = "Ignored Exact Spell ID(s)",
  useTotal = "Total Time", use_tooltip = "Tooltip Pattern Match", use_tooltipValue = "Tooltip Value",
  showClones = "Auto-Clone (Show All Matches)", useClass = "Filter by Class", useGroupRole = "Filter by Group Role",
  useRaidRole = "Filter by Raid Role", useUnitName = "Filter by Unit Name", useHostility = "Filter by Hostility",
  useMatch_count = "Match Count", useMatchPerUnit_count = "Match Count per Unit", use_includePets = "Include Pets",
}
-- option -> function(t, cmc), true where WA applies the option (cmc: Engine.CanHaveMatchCheck(t)); the keys
-- are UNSUPPORTED's and Engine.GROUP_UNSUPPORTED's
Engine.OPTION_APPLIES = {
  -- 2804-2806, 2936-2958: on every Show On, not only where matches are checked; an empty pattern passes every
  -- name. '==' never filters in WA (2939 reads 'not name == x') but is refused all the same: a slip upstream
  -- may fix
  useNamePattern = function(t)
    local op, nm = t.namePattern_operator, t.namePattern_name
    return (t.useNamePattern and nm and nm ~= "" and (op == "==" or op == "find('%s')" or op == "match('%s')")) and true or false
  end,
  -- 2801-2802, 2961-2995
  useIgnoreName = function(t, cmc)
    return (cmc and t.unit ~= "multi" and HasEntries(t.useIgnoreName, t.ignoreAuraNames)) and true or false
  end,
  useIgnoreExactSpellId = function(t, cmc)
    return (cmc and t.unit ~= "multi" and HasEntries(t.useIgnoreExactSpellId, t.ignoreAuraSpellids)) and true or false
  end,
  -- 2800, 2817-2824 (an empty Total Time reads 0)
  useTotal = function(t, cmc)
    return (cmc and t.unit ~= "multi" and t.useTotal and t.total) and true or false
  end,
  -- 2798-2799, 2901-2934: only with Fetch Tooltip Information, which by itself adds texts and conditions only
  -- (3232, 3390-3396, 3611-3628)
  use_tooltip = function(t, cmc)
    return (cmc and t.unit ~= "multi" and t.fetchTooltip and t.use_tooltip and t.tooltip_operator and t.tooltip) and true or false
  end,
  -- an empty value (the options accept "", Prototypes.lua ValidateNumeric) breaks WA's scan function, which
  -- then filters nothing (2926-2933: '> ' does not compile): only a number filters
  use_tooltipValue = function(t, cmc)
    return (cmc and t.unit ~= "multi" and t.fetchTooltip and t.use_tooltipValue and t.tooltipValueNumber
            and t.tooltipValue_operator and tonumber(t.tooltipValue)) and true or false
  end,
  -- 3095 (IsSingleMissing, 205-207): not on one unit's Aura(s) Missing
  showClones = function(t)
    return (t.showClones and (Engine.IsGroupTrigger(t) or t.matchesShowOn ~= "showOnMissing")) and true or false
  end,
  -- the group filters (Party, Smart Group, Raid), 3171-3182 and 3254, applied per member by TriggerInfoApplies
  -- (1396-1508); on Forever the role filters count too (3173-3174: IsForever)
  useClass = function(t) return (t.useClass and t.class) and true or false end,
  useGroupRole = function(t) return (t.useGroupRole and t.group_role) and true or false end,
  useRaidRole = function(t) return (t.useRaidRole and t.raid_role) and true or false end,
  useUnitName = function(t) return (t.useUnitName and t.unitName) and true or false end,   -- "" lets nobody count
  useHostility = function(t) return (t.useHostility and t.hostility) and true or false end,
  use_includePets = function(t) return (t.use_includePets and t.includePets) and true or false end,
  -- 3146-3150 (HasMatchCount, 223-229): an operator and a number
  useMatch_count = function(t)
    return (t.useMatch_count and t.match_countOperator and t.match_count and tonumber(t.match_count)) and true or false
  end,
  -- 3095-3102, 3163-3169: Auto-clone with Combine Matches Per Unit for Affected or All, an operator and a number
  useMatchPerUnit_count = function(t)
    return (t.showClones and t.combinePerUnit and (t.perUnitMode or "affected") ~= "unaffected"
            and t.useMatchPerUnit_count and tonumber(t.matchPerUnit_count) and t.matchPerUnit_countOperator) and true or false
  end,
}

-- Unit 'Party' / 'Smart Group' / 'Raid' without clones: WA shows the display while the number of members
-- with the aura passes the trigger's Unit Count. Two counts can be drawn, both as copies of the display, one
-- per member (Engine.ApplyCopies): 'anyone has it' (> 0, >= 1, != 0, > 0%) as Found copies, each showing its
-- member's aura where it is, and 'someone lacks it' (< 100%, != 100%) as Missing copies, one per member
-- who is there (alive and online when the trigger ignores the others). Returns { pattern, units, ... }.
-- The members, as in WeakAuras: 'Party' is you and party1-4 (in a raid that is your own group of it);
-- 'Smart Group' the same out of a raid and raid1..raidN in one; 'Raid' raid1..raidN, and nobody out of a
-- raid; with Auto-clone too, a copy per member (pattern "any", "lacks", or "all": both parts in every copy,
-- shown while its member is there, Engine.ApplyCopies). units: the party set (without you for Ignore Self; empty for
-- 'Raid'); raidUnits: the raid set, whose copies are made the first time you are in a raid at safe time and
-- shown only while you are in one (Engine.GateCopies, where Ignore Self finds you by your GUID: your raid
-- index moves with the roster). Smart Group's clones in a row keep to your party (Engine.RaidSet).
-- (the group filters the engine cannot express, each refused only where WA applies it: Engine.OPTION_APPLIES.
-- Not listed, as WA never applies them to Party, Smart Group or Raid on Forever and its options hide them there:
-- 'Filter by Specialization' (useActualSpec: Cata, Mists and Retail only, BuffTrigger2.lua:3176), 'Filter by
-- Arena Spec' (useArenaSpec: Retail and Unit Arena only, 3177) and 'Filter by Npc ID' (useNpcId: Nameplate and
-- Boss only, 3183).)
Engine.GROUP_UNSUPPORTED = { "useClass", "useGroupRole", "useRaidRole", "useUnitName", "useHostility",
  "useMatch_count", "useMatchPerUnit_count", "use_includePets" }
Engine.RAID_UNITS = {}
for i = 1, 40 do Engine.RAID_UNITS[i] = "raid" .. i end
function Engine.GroupPattern(op, raw)
  raw = Trim(tostring(raw or ""))
  local frac, n = false, nil
  if raw:sub(-1) == "%" then
    n = tonumber(raw:sub(1, -2)); n = n and n / 100; frac = true
  elseif raw:find("/") then
    local a, b = raw:match("(%d+)%s*/%s*(%d+)")
    a, b = tonumber(a), tonumber(b)
    n = (a and b and b > 0) and a / b or nil; frac = true
  else
    n = tonumber(raw)
  end
  if not n then return nil end
  if (op == ">" and n == 0) or (op == "~=" and n == 0) or (not frac and op == ">=" and n == 1) then return "any" end
  if frac and (op == "<" or op == "~=") and n == 1 then return "lacks" end
  return nil
end
function Engine.GroupTrigger(t, no)
  local scope = t.unit                                   -- "party", "group" (Smart Group) or "raid"
  for _, k in ipairs(Engine.GROUP_UNSUPPORTED) do
    if Engine.OPTION_APPLIES[k](t) then
      no(T("the Aura trigger uses '%s', which the game's engine cannot do"):format(T(Engine.OPTION_NAMES[k])))
    end
  end
  local pattern
  if t.showClones then
    -- Auto-clone: a copy per member who has it ('Affected', and a clone per aura), who lacks it, or ('All') a
    -- copy per member either way: the member's aura while they have it, the display while they lack it
    local mode = t.combinePerUnit and (t.perUnitMode or "affected") or "affected"
    if mode == "all" and t.useGroup_count then
      -- WA shows every member's clone only while the count holds: a gate across all copies
      no(T("Auto-Clone with 'Show Matches for' All and a Unit Count is something the game's engine cannot do; untick 'Unit Count'"))
      return nil
    end
    pattern = (mode == "all") and "all" or (mode == "unaffected") and "lacks" or "any"
    if t.useGroup_count and Engine.GroupPattern(t.group_countOperator, t.group_count) ~= "any" then
      no(T("Auto-Clone with a Unit Count other than '> 0' is something the game's engine cannot do; untick 'Unit Count'"))
      return nil
    end
    if t.useGroup_count and mode == "unaffected" then
      no(T("Auto-Clone with 'Show Matches for' Unaffected and a Unit Count is something the game's engine cannot do; untick 'Unit Count'"))
      return nil
    end
  else
    pattern = t.useGroup_count and Engine.GroupPattern(t.group_countOperator, t.group_count) or nil
  end
  if not pattern then
    no(T("a trigger on Party, Smart Group or Raid needs a Unit Count of '> 0' (anyone has it) or '< 100%' (someone lacks it), or Auto-Clone"))
    return nil
  end
  local units = {}
  if scope ~= "raid" then
    if not t.ignoreSelf then units[1] = "player" end
    for i = 1, 4 do units[#units + 1] = "party" .. i end
  end
  local clones = t.showClones and true or false
  local raid = scope ~= "party"                          -- Smart Group and Raid watch the raid in one, clones too
  return { pattern = pattern, units = units, clones = clones, ignoreInvisible = t.ignoreInvisible and true or false,
           scope = scope, raid = raid, raidUnits = raid and Engine.RAID_UNITS or nil,
           ignoreSelf = t.ignoreSelf and true or false,
           ignoreDead = t.ignoreDead and true or false, ignoreDisconnected = t.ignoreDisconnected and true or false,
           key = ("%s:%s:%s:%s:%s:%s:%s"):format(scope, pattern, tostring(clones), tostring(t.ignoreSelf), tostring(t.ignoreDead),
                                                tostring(t.ignoreDisconnected), tostring(t.ignoreInvisible and true or false)) }
end

-- whether a 'Specific Unit' (lower case) is a unit of the game, such as boss1 or targettarget, and not a player's name
function Engine.IsUnitToken(u)
  local base = u:gsub("target$", ""):gsub("target$", ""):gsub("pet$", "")
  if base == "" then return true end                       -- target, targettarget, pet, pettarget
  return base:match("^%a+pet%d+$") ~= nil or base:match("^party%d+$") ~= nil or base:match("^raid%d+$") ~= nil
         or base:match("^boss%d+$") ~= nil or base:match("^arena%d+$") ~= nil or base:match("^nameplate%d+$") ~= nil
         or base == "player" or base == "focus" or base == "mouseover" or base == "vehicle" or base == "npc" or base == "softenemy"
         or base == "softfriend" or base == "softinteract"
end

local function AnalyseAuraTrigger(t, no, data)
  local unit = t.unit or "player"
  local group
  if unit == "party" or unit == "group" or unit == "raid" then
    group = Engine.GroupTrigger(t, no)
    unit = "player"                       -- the display's own slot is not drawn; its copies follow the members
  end
  if unit == "member" then unit = Trim(tostring(t.specificUnit or "")):lower() end
  if not UNIT_OK[unit] then
    if t.unit ~= "member" then
      no(T("the Aura trigger's Unit must be Player, Target, Focus, Pet, Party, Smart Group, Raid or a Specific Unit (party1 to party4, raid1 to raid40)"))
    elseif unit == "" or Engine.IsUnitToken(unit) then
      no(T("the game's engine cannot follow this 'Specific Unit'; party1 to party4 and raid1 to raid40 work"))
    else
      no(T("the game's engine cannot follow a player's name; use a Specific Unit such as party1 or raid3"))
    end
  end
  local filter = t.debuffType or "HELPFUL"
  if filter ~= "HELPFUL" and filter ~= "HARMFUL" then no(T("Aura Type must be 'Buff' or 'Debuff', not 'Buff/Debuff' (make a display for each)")) end
  local mode = MODE[t.matchesShowOn or "showOnActive"]
  if group then mode = (group.pattern == "lacks") and "missing" or "active" end
  if not mode then no(T("'Show On: Match Count' is something the game's engine cannot do")) end
  -- WeakAuras applies the property options only where it checks each match, like Remaining Time (Engine.CanHaveMatchCheck,
  -- BuffTrigger2.lua:2787-2797): on one unit's Aura(s) Found, and on every group trigger, also one drawn for the members
  -- who lack the aura ('< 100%', Auto-clone 'Unaffected'), where they decide who has it; never on one unit's Aura(s)
  -- Missing, on Always only with Auto-clone (which keeps the display with WeakAuras)
  local cmc = Engine.CanHaveMatchCheck(t)
  local props, propsKey, propsText
  if mode and cmc then props, propsKey, propsText = PropertyFilters(t, no) end
  -- no spell list at all: any aura of the filter (and the properties) counts. An EMPTY list is not that:
  -- WeakAuras then matches nothing.
  local nameless = not (t.useName and type(t.auranames) == "table")
               and not (t.useExactSpellId and type(t.auraspellids) == "table")
  local ids, sorted = {}, {}
  local byName, unresolved = false, {}
  if t.useExactSpellId then
    local moved = Engine.MovedAuras()
    for _, s in ipairs(t.auraspellids or {}) do
      local n = tonumber(s)
      if n then
        ids[n] = true
        if moved and moved.ids[n] then ids[moved.ids[n]] = true end
      end
    end
  end
  local unseen = {}
  if t.useName then
    byName = true
    for _, nm in ipairs(t.auranames or {}) do
      nm = Trim(nm)
      if nm ~= "" then
        local found, seen = ResolveAuraName(nm, ids, true)
        if not found then unresolved[#unresolved + 1] = nm
        elseif not seen then unseen[#unseen + 1] = nm end
      end
    end
  end
  for id in pairs(ids) do sorted[#sorted + 1] = id end
  -- a name is looked up in your spellbook and among the auras seen so far; neither knows it yet
  local function NotYours()
    no(T("'%s' is not one of your spells and has not been seen as an aura yet; the game takes over once EverAuras has seen it out of combat (an Exact Spell ID works at once)"):format(table.concat(unresolved, "', '")),
       "wait", T("its spell is not one of yours and has not been seen as an aura yet; the game takes over once EverAuras has seen it out of combat"))
  end
  if nameless then
    if mode and mode ~= "active" then                      -- (without a mode, the reason is given above)
      no(group and T("without spell names the game's engine can only show who has an aura, not who lacks it")
               or T("without spell names the game's engine can only do 'Show On: Aura(s) Found'"))
    end
  elseif #sorted == 0 then
    if #unresolved > 0 then
      NotYours()
    else
      no(T("no spell is entered under 'Name(s)' or 'Exact Spell ID(s)' of the Aura trigger"))
    end
  elseif byName then
    -- Hostile debuffs carry the cast's id, so the spellbook is enough. Everything else waits until
    -- the aura has been seen: self and friendly buffs often carry a different id than the spell.
    local hostileDebuff = (filter == "HARMFUL") and (unit == "target" or unit == "focus")
    if #unresolved > 0 then
      NotYours()
    elseif #unseen > 0 and not hostileDebuff then
      no(T("'%s' has not been seen as an aura yet; the game takes over once EverAuras has seen it out of combat (an Exact Spell ID works at once)"):format(table.concat(unseen, "', '")),
         "wait", T("its spell has not been seen as an aura yet; the game takes over once EverAuras has seen it out of combat"))
    end
  end
  -- the filters the engine cannot express, where WA applies them (Engine.OPTION_APPLIES); a group trigger's
  -- Auto-clone is Engine.GroupTrigger's, and so is the Unit Count (WA ignores a leftover one on a single unit,
  -- BuffTrigger2.lua:3129)
  local groupUnit = t.unit == "party" or t.unit == "group" or t.unit == "raid"
  for _, k in ipairs(UNSUPPORTED) do
    if not (groupUnit and k == "showClones") and Engine.OPTION_APPLIES[k](t, cmc) then
      no(T("the Aura trigger uses '%s', which the game's engine cannot do"):format(T(Engine.OPTION_NAMES[k])))
    end
  end
  if t.ownOnly == false then no(T("'Own Only' is set to 'Not Own Only' (auras others cast), which the game's engine cannot do")) end
  local rem
  if group and (t.useRem or t.useStacks) then
    no(T("a trigger on Party, Smart Group or Raid cannot use 'Remaining Time' or 'Stack Count' (so far)"))
  end
  if t.useRem and mode == "active" then
    local op, x = t.remOperator or ">=", tonumber(t.rem)
    if REM_OPS[op] and x and x >= 0 then
      rem = { op = op, x = x }
    else
      no(T("'Remaining Time' must compare with <, <=, > or >= and a number of seconds"))
    end
  end
  local stacks
  if t.useStacks and mode == "active" then
    local range, why = Engine.StackRange(t)
    if range == nil then no(why) elseif range then stacks = range end
  end
  table.sort(sorted)
  -- Own Only = the filter's PLAYER token ("cast by you"). AuraData.isFromPlayerOrPlayerPet is true for
  -- any player's aura, so another hunter's Serpent Sting passed it.
  local filterString = (t.ownOnly == true) and (filter .. "|PLAYER") or filter
  local candidate, byDuration, durationFromSetting, fingerprint = { includeSpellIDs = ids }, nil, nil, nil
  if nameless then candidate = {} end
  local open = NeverSecret(sorted)
  local friendlyDebuff = not nameless and filter == "HARMFUL" and (unit == "player" or unit == "pet" or UNIT_OK[unit] == "group" or group) and not open
  if friendlyDebuff then
    if unit == "player" and not group and data and data.foreverEngineSelfDebuff == true then
      -- the approximation: a debuff on you with the same fingerprint (duration, dispel type, flags)
      if data.uid then fpUsers[data.uid] = true end
      local fp = FingerprintOf(sorted)
      local n = tonumber(data.foreverEngineSelfDebuffMax)
      local fromSetting = n and n > 0
      if not fromSetting then n = fp and fp.duration end
      if fp or fromSetting then
        candidate = {}
        -- half a second of headroom: the filter is "at most", and durations carry a few ms of noise
        if n and n > 0 then candidate.maxDuration = n + 0.5 end   -- 0 = permanent: a max duration would drop it
        if fp then
          if type(fp.dispel) == "string" and fp.dispel ~= "" then candidate.includeDispelTypes = { [fp.dispel] = true } end
          for _, k in ipairs(FP_FLAGS) do
            if type(fp.flags[k]) == "boolean" then candidate[k] = fp.flags[k] end
          end
        end
        byDuration, durationFromSetting, fingerprint = n or 0, fromSetting and true or false, fp
      else
        if data.uid then durWatch[data.uid] = true end
        no(T("the debuff's properties are not known yet: let it land on you once out of combat, or enter 'Longest duration' on the Display tab"), "wait")
      end
    else
      -- without spell names only 'Aura(s) Found' can be drawn (above), so the Debuff Type is a way out only there
      local byType = mode == "active"
      if unit == "player" and not group then
        no(byType
          and T("the game does not let addons pick this debuff by its spell on you, in combat or out; tick 'Match debuffs on you by their properties' on the Display tab to track it approximately, or leave the spell names empty and use 'Debuff Type'")
          or T("the game does not let addons pick this debuff by its spell on you, in combat or out; tick 'Match debuffs on you by their properties' on the Display tab to track it approximately"))
      elseif unit == "pet" then
        no(byType
          and T("the game does not let addons pick this debuff by its spell on your pet, in combat or out; leave the spell names empty and use 'Debuff Type' (Magic, Poison ...) instead")
          or T("the game does not let addons pick this debuff by its spell on your pet, in combat or out"))
      else
        no(byType
          and T("the game does not let addons pick this debuff by its spell on group members, in combat or out; leave the spell names empty and use 'Debuff Type' (Magic, Poison ...) instead")
          or T("the game does not let addons pick this debuff by its spell on group members, in combat or out"))
      end
    end
  end
  -- target / focus: allowed or not depending on who is targeted, so only a warning (Explain). Not for
  -- your own spells: your DoTs land on enemies and your buffs on friends, where the filter is allowed.
  -- the property filters apply on every unit; the user's Debuff Type wins over a learned fingerprint's
  for k, v in pairs(props or {}) do candidate[k] = v end
  local warn
  if not nameless and not open and (unit == "target" or unit == "focus") then
    local own = false
    local bank = (Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    for _, id in ipairs(sorted) do
      local ok, known = pcall(C_SpellBook.IsSpellKnown, id, bank)
      if ok and known == true then own = true; break end
    end
    if not own then warn = (filter == "HARMFUL") and "friendly" or "hostile" end
  end
  return { unit = unit, group = group, filter = filter, filterString = filterString, mode = mode, rem = rem, stacks = stacks,
           candidate = candidate, ids = sorted, firstId = sorted[1], byDuration = byDuration, warn = warn,
           durationFromSetting = durationFromSetting,
           byName = byName, unresolved = unresolved, unseen = unseen,
           fingerprint = fingerprint, nameless = nameless, propsText = propsText, propsKey = propsKey,
           key = filterString .. ";" .. (props and (propsKey .. ";") or "") .. (nameless and "any" or byDuration and ("fp" .. byDuration .. ":" .. tostring(candidate.includeDispelTypes and next(candidate.includeDispelTypes))
             .. ":" .. (function() local f = {} for _, k in ipairs(FP_FLAGS) do f[#f + 1] = tostring(candidate[k]) end return table.concat(f, ",") end)())
             or table.concat(sorted, ",")) }
end

-- Delegated Aura triggers publish a constant "true" to WeakAuras, and the engine decides which aura
-- part is visible. That is only right when the display's combination is
--   (every other trigger) AND (any Aura trigger)
-- or every trigger ('All Triggers': one Aura trigger is drawn, the game checks the others, Engine.ApplyAnds).
-- The other triggers keep running in WeakAuras (combat state, target attackable, talents, items and
-- cooldowns are plain data on Forever). A custom combination is checked against that shape on every
-- true/false assignment of its triggers; the verdict is cached per logic text.
local logicVerdicts = {}
local function CombinationOK(data, auraIdx, n)
  local how = data.triggers.disjunctive or "all"
  local nOther = n - #auraIdx
  if how == "all" then
    return true
  elseif how == "any" then
    if nOther == 0 then return true end
    return false, T("'Required for Activation: Any Triggers' mixes the Aura trigger with another kind of trigger, which the game's engine cannot do; give the other trigger a display of its own")
  elseif how ~= "custom" then
    return false, T("EverAuras does not know its 'Required for Activation'")
  end
  if n > 8 then return false, T("its custom trigger combination has more than 8 triggers, too many for EverAuras to check") end
  local src = data.triggers.customTriggerLogic or ""
  local cacheKey = table.concat({ src, n, table.concat(auraIdx, ",") }, "\n")
  local verdict = logicVerdicts[cacheKey]
  if verdict == nil then
    verdict = false
    local isAura = {}
    for _, i in ipairs(auraIdx) do isAura[i] = true end
    local okL, f = pcall(WA.LoadFunction, "return " .. src, data.id)
    if okL and type(f) == "function" then
      verdict = true
      local states = {}
      for mask = 0, 2 ^ n - 1 do
        local others, anyAura = true, false
        for i = 1, n do
          local on = math.floor(mask / 2 ^ (i - 1)) % 2 == 1
          states[i] = on
          if isAura[i] then anyAura = anyAura or on else others = others and on end
        end
        local okC, res = pcall(f, states)
        if not okC or (res and true or false) ~= (others and anyAura) then verdict = false; break end
      end
    end
    logicVerdicts[cacheKey] = verdict
  end
  if verdict then return true end
  return false, T("the custom trigger combination must read: (every other trigger) and (any of the Aura triggers); to need all of them, pick 'All Triggers'")
end

-- 'All Triggers' over several Aura triggers: the index of the one the display draws, the one WeakAuras takes its Dynamic
-- Information from (the one picked, else the first Aura trigger); nil for any other display. From the data alone: the
-- texts (TextPlan) ask before there is a plan.
function Engine.DrawnTrigger(data)
  local trs = type(data.triggers) == "table" and data.triggers or {}
  if (trs.disjunctive or "all") ~= "all" then return nil end
  local first, several, picked
  for i, tr in ipairs(trs) do
    if tr and tr.trigger and tr.trigger.type == "aura2" then
      several = first ~= nil
      first = first or i
      if i == trs.activeTriggerMode then picked = i end
    end
  end
  return several and (picked or first) or nil
end

-- behind a reason that another Aura trigger would not have: which one the display is drawn from (i: the trigger it is about)
function Engine.DrawnHint(data, i)
  local drawn = Engine.DrawnTrigger(data)
  local t = drawn and i and type(data.triggers[i]) == "table" and data.triggers[i].trigger
  if not drawn or (i and not (t and t.type == "aura2")) then return "" end
  return T("; with 'All Triggers' the display is drawn from trigger %d ('Dynamic Information' picks another)"):format(drawn)
end

-- A trigger for which WeakAuras draws copies of the display, when it takes the Dynamic Information from it: one per unit
-- of several, or with a Clone option (one left ticked on a Totem trigger that names a slot, or is inverse, makes none), or
-- a custom Trigger State Updater (its code says how many).
function Engine.MakesCopies(t)
  if t and t.type == "custom" then return t.custom_type == "stateupdate" end
  local p = t and t.type ~= "aura2" and (Private.event_prototypes or {})[t.event or ""]
  local how = p and p.statesParameter
  return (how == "unit" and (Private.multiUnitUnits or {})[t.unit or ""] ~= nil)
         or ((how == "all" or how == "full") and (t.use_cloneId or (t.use_clones and not (t.use_totemType or t.use_inverse)))) or false
end

-- Pure function of data (and of the spellbook, for name-based triggers). Returns plan | nil, reasons.
--   single plan    : one Aura trigger, Show On Found / Missing / Always (plan.mode active/missing/always)
--   composite plan : plan.parts = { missing = part | nil, remaining = { {part, op, x}, ... } }, icons only.
--                    Shows the icon while the missing part's aura is absent OR a remaining part's aura
--                    has the given time left. Built from Found + 'Remaining Time' triggers.
local ENGINE_REGIONS = { icon = true, aurabar = true, progresstexture = true, texture = true, text = true, stopmotion = true,
                         model = true }
local KIND_NAME = { aurabar = "Progress Bars", progresstexture = "Progress Textures", texture = "Textures", text = "Texts",
                    stopmotion = "Stop Motions", model = "Models" }

-- What a Text display (or a sub-text) shows: "plain" (no placeholders), one aura value the engine can draw
-- itself (time, stacks, name), or time and stacks together. nil = something else (%c, ...).
local TextPlan
do
  -- WA's placeholder grammar (M33kAuras.lua nextState): "%%" is a literal %, "%{...}" and "%" followed by
  -- [0-9A-Za-z.]+ are symbols, a % before anything else stays a literal %. Returns { {lit=}, {sym=}, ... }.
  local function ParseText(s)
    local parts, buf, i, n = {}, {}, 1, #s
    local function flush()
      if #buf > 0 then parts[#parts + 1] = { lit = table.concat(buf) }; buf = {} end
    end
    while i <= n do
      local c = s:sub(i, i)
      local nx = s:sub(i + 1, i + 1)
      if c ~= "%" then
        buf[#buf + 1] = c; i = i + 1
      elseif nx == "%" then
        buf[#buf + 1] = "%"; i = i + 2
      elseif nx == "{" then
        local close = s:find("}", i + 2, true) or (n + 1)
        flush(); parts[#parts + 1] = { sym = s:sub(i + 2, close - 1) }; i = close + 1
      elseif nx:match("^[%w%.]$") then
        local j = i + 1
        while j <= n and s:sub(j, j):match("^[%w%.]$") do j = j + 1 end
        flush(); parts[#parts + 1] = { sym = s:sub(i + 1, j - 1) }; i = j
      else
        buf[#buf + 1] = "%"; i = i + 1
      end
    end
    flush()
    return parts
  end

  -- The one spell a display's Aura trigger names ({ name = } or { id = }), or nil when it names none or several.
  local function SingleSpell(data)
    local drawn = Engine.DrawnTrigger(data)
    for i, tr in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
      local t = tr and tr.trigger
      if t and t.type == "aura2" and (not drawn or i == drawn) then
        local list = {}
        if t.useName and type(t.auranames) == "table" then
          for _, v in ipairs(t.auranames) do if Trim(v) ~= "" then list[#list + 1] = { name = Trim(v) } end end
        end
        if t.useExactSpellId and type(t.auraspellids) == "table" then
          for _, v in ipairs(t.auraspellids) do if tonumber(v) then list[#list + 1] = { id = tonumber(v) } end end
        end
        return #list == 1 and list[1] or nil, i
      end
    end
  end
  Engine.SingleSpell = SingleSpell

  local DURATION_SYMS = { p = true, t = true }

  -- Time and stacks in one text ("%p (%s)"): the game writes one value into a text, so they are two of the
  -- button's texts side by side. tp.durParts: the duration text's parts (the time and the words on its side,
  -- a format string as for "dur"); tp.cParts: the stack count's (the rest). The words BETWEEN the two go
  -- with the stacks: the game writes the count for every aura it shows, but switches the duration text off
  -- for an aura without a duration. tp.order: "dc" time first, "cd" stacks first. Side by side they are one
  -- line: a line break becomes a space (tp.oneLine, named on the tab).
  local function PairPlan(tp)
    local parts = tp.parts
    local si, d1, d2
    for i, part in ipairs(parts) do
      if part.key == "s" then si = i
      elseif DURATION_SYMS[part.key] then d1 = d1 or i; d2 = i end
    end
    if d1 < si and d2 > si then
      return nil, T("the time is on both sides of the stacks; the engine draws time and stacks as two texts side by side")
    end
    for _, part in ipairs(parts) do
      local lit = part.lit and part.lit:gsub("||", "\2"):gsub("|n", "\n")      -- "||" is a typed |, not the start of a |n
      if lit and lit:find("\n", 1, true) then
        part.lit, tp.oneLine = lit:gsub("%s*\n%s*", " "):gsub("\2", "||"), true
      end
    end
    local timeFirst = d2 < si
    local durParts, cParts = {}, {}
    for i, part in ipairs(parts) do
      if (timeFirst and i <= d2) or (not timeFirst and i >= d1) then durParts[#durParts + 1] = part
      else cParts[#cParts + 1] = part end
    end
    for _, part in ipairs(durParts) do
      local lit = part.lit and (WA.ReplaceRaidMarkerSymbols and WA.ReplaceRaidMarkerSymbols(part.lit) or part.lit)
      if lit and lit:find("[{}]") then return nil, T("the text around %p contains { or }, which the game's time format uses itself") end
    end
    tp.kind, tp.order, tp.durParts, tp.cParts = "pair", timeFirst and "dc" or "cd", durParts, cParts
    return tp
  end

  -- What a Text display shows (or text: a sub-text's), or nil + the reason the engine cannot draw it:
  --   kind "plain": text only; %n and %i become the tracked spell's name and icon when it is one spell
  --   kind "dur"  : text with %p (time left) and/or %t (total time): the engine's duration text, whose
  --                 format string takes the text around them ("Corruption: {}")
  --   kind "count": text with one %s: the engine's stack count, through a rule formatter ("Stacks: %d")
  --   kind "name" : exactly %n: the engine's spell name (any aura the display matches)
  --   kind "pair" : one %s and the time on one side of it (PairPlan): the duration text and the stack count
  -- tp.pure: the text is that one placeholder alone. A typed "\n" is a line break, as WA reads it, before the
  -- placeholders fill in (ReplacePlaceHolders); the game's time and count formats take one.
  function TextPlan(data, text)
    local parts = ParseText((tostring(text or data.displayText or ""):gsub("\\n", "\n")))
    local single, auraIdx = SingleSpell(data)
    -- the Aura trigger whose aura is drawn: the first that is not shown on Missing (a refresh icon's
    -- Found trigger), else the first one; with 'All Triggers' SingleSpell's (Engine.DrawnTrigger)
    for i, tr in ipairs(not Engine.DrawnTrigger(data) and type(data.triggers) == "table" and data.triggers or {}) do
      local t = tr and tr.trigger
      if t and t.type == "aura2" and t.matchesShowOn ~= "showOnMissing" then auraIdx = i; break end
    end
    local kinds, nsyms, lits, blank, key = {}, 0, false, false, nil
    for _, part in ipairs(parts) do
      if part.sym then
        local sym = part.sym
        local tn, rest = sym:match("^(%d+)%.(.+)$")
        if tn then
          if tonumber(tn) ~= auraIdx then
            return nil, T("the text reads trigger %s; the engine draws only the Aura trigger's values"):format(tn) .. Engine.DrawnHint(data, tonumber(tn))
          end
          sym = rest
        end
        part.key, key = sym, sym
        nsyms = nsyms + 1
        if DURATION_SYMS[sym] then kinds.dur = true
        elseif sym == "s" then kinds.count = (kinds.count or 0) + 1
        elseif sym == "n" then if not single then kinds.name = true end
        elseif sym == "i" then
          if not single then return nil, T("%i needs a display that tracks one spell (the engine cannot show the icon inside a text)") end
        else
          return nil, T("the text uses %%%s, which the engine cannot draw (it draws %%p, %%t, %%s, %%n and %%i)"):format(sym)
        end
      elseif part.lit:find("%S") then lits = true
      elseif part.lit:find("\n", 1, true) then blank = true end
    end
    -- an empty line moves the text, as in WA, but is no other words beside a lone %n, which the game writes without it
    if blank and not (nsyms == 1 and key == "n") then lits = true end
    if kinds.name and not (nsyms == 1 and not lits) then
      return nil, T("a text with other words can show the aura's name only when the display tracks one spell")
    end
    if (kinds.count or 0) > 1 then
      return nil, T("the text shows the stacks more than once; the engine draws them once per text")
    end
    local tp = { parts = parts, single = single, pure = nsyms == 1 and not lits }
    if tp.pure then
      for _, part in ipairs(parts) do if part.key == "n" then kinds.name = true end end   -- the engine's name
    end
    if kinds.dur and kinds.count then return PairPlan(tp) end
    if kinds.dur then tp.kind = "dur"
    elseif kinds.count then tp.kind = "count"
    elseif kinds.name then
      if not tp.pure then return nil, T("a text with other words can show the aura's name only when the display tracks one spell") end
      tp.kind = "name"
    else tp.kind = "plain" end
    if tp.kind == "dur" then
      for _, part in ipairs(parts) do
        local lit = part.lit and (WA.ReplaceRaidMarkerSymbols and WA.ReplaceRaidMarkerSymbols(part.lit) or part.lit)
        if lit and lit:find("[{}]") then return nil, T("the text around %p contains { or }, which the game's time format uses itself") end
      end
    end
    return tp
  end

  -- Whether a trigger gives a time ("p", "t") or stacks ("s") of its own, for a text to show: an item's count, a spell's charges
  -- or cooldown, custom code. In Combat, say, gives none.
  function Engine.GivesValue(entry, key)
    local t = type(entry) == "table" and type(entry.trigger) == "table" and entry.trigger or nil
    if not t then return false end
    if t.type == "aura2" then return true end
    if t.type == "custom" then
      local code = t[key == "s" and "customStacks" or "customDuration"]
      return t.custom_type == "stateupdate" or (type(code) == "string" and code:find("%S") ~= nil)
             or (key ~= "s" and t.custom_type == "event" and t.custom_hide ~= "custom" and tonumber(t.duration) ~= nil)
    end
    local proto = type(Private.event_prototypes) == "table" and Private.event_prototypes[t.event or ""]
    if type(proto) ~= "table" then return false end
    if key ~= "s" then
      local ok, kind = true, proto.progressType
      if type(kind) == "function" then ok, kind = pcall(kind, t) end
      return (ok and kind ~= nil and kind ~= "none") or proto.timedrequired ~= nil
    end
    for _, arg in ipairs(type(proto.args) == "table" and proto.args or {}) do
      if type(arg) == "table" and arg.name == "stacks" then return true end
    end
    return proto.stacksFunc ~= nil
  end

  -- Whether all of a text's time and stacks (%p, %t, %s) read an Aura trigger the game draws: nothing for WA's own text
  -- then, as that trigger's state is the engine's constant one. Not one that reads another trigger, by its number or by
  -- 'Dynamic Information' (without a number) where that trigger gives the value: WA does have it. Nil when the text has none.
  -- other: its other values instead (%unitCount, %casterName ...), which that state leaves empty or never changes; the
  -- unit itself is right there, and a custom text (%c) is its function's. plan nil: by the data alone (Engine.AuraSet).
  function Engine.ReadsAuraOnly(data, plan, text, other)
    local aura = plan and plan.auraTriggers or Engine.AuraSet(data)
    local trs = type(data.triggers) == "table" and data.triggers or {}
    local di = trs[trs.activeTriggerMode or 0] and trs.activeTriggerMode or 1
    local any
    for _, part in ipairs(ParseText(tostring(text or ""))) do
      local n, key = (part.sym or ""):match("^(%d+)%.(.+)$")
      key = key or part.sym
      if other and key and key:find("^c%d*$") then return false end
      local timed = key == "p" or key == "t" or key == "s"
      if key and (timed and not other or other and not timed and key ~= "n" and key ~= "i" and key ~= "unit") then
        if not aura[tonumber(n) or di] and (n or other or Engine.GivesValue(trs[di], key)) then return false end
        any = true
      end
    end
    return any
  end

  -- A text as WeakAuras writes it without the aura, whose time and stacks are empty then: the words around them ("Left: %p"), or nil where it has none of
  -- the two or no words (letters or digits; not the brackets of "(%s)", but with signs: anything a player sees, so not a colour's codes).
  function Engine.WordsWithout(data, plan, text, signs)
    local out, empty, words = {}, false, false
    for _, part in ipairs(ParseText(tostring(text or ""))) do
      local sym = part.sym and "%{" .. part.sym .. "}"
      if sym and Engine.ReadsAuraOnly(data, plan, sym) then empty = true
      else
        out[#out + 1] = sym or (part.lit:gsub("%%", "%%%%"))
        local seen = (part.lit or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|[rn]", ""):gsub("\\n", "")
        words = words or sym ~= nil or seen:find(signs and "%S" or "[%w\128-\255]") ~= nil
      end
    end
    return empty and words and table.concat(out) or nil
  end

  -- Whether a text has the name or the icon (%n, %i) of another trigger than ti: the one 'Dynamic Information' is from.
  function Engine.NamesOther(data, ti, text)
    if Engine.InfoTrigger(data) == ti then return false end
    for _, part in ipairs(ParseText(tostring(text or ""))) do
      if part.sym == "n" or part.sym == "i" then return true end
    end
    return false
  end

  -- The placeholders a text reads, as a set ("%1.p" counts as "p"), whatever TextPlan makes of it.
  function Engine.TextKeys(text)
    local keys = {}
    for _, part in ipairs(ParseText(tostring(text or ""))) do
      if part.sym then keys[part.sym:match("^%d+%.(.+)$") or part.sym] = true end
    end
    return keys
  end
end

-- compatibility for callers that only need the kind
local function TextKind(data)
  local tp = TextPlan(data)
  return tp and tp.kind or nil
end
local FOUND_ONLY = { aurabar = true, progresstexture = true }

-- A Progress Texture follows the aura's own duration: progress source Automatic, or the Aura
-- trigger's duration, and no minimum / maximum set (a box ticked without a value sets none: Engine.ProgressLimits).
local function IsCircular(data)
  local o = data.orientation or "VERTICAL"
  return o == "CLOCKWISE" or o == "ANTICLOCKWISE"
end

local function TextureFollowsAura(data, no)
  if IsCircular(data) then
    local fg = data.foregroundTexture
    if type(fg) == "string" and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(fg) then
      no(T("circular Progress Textures need a texture file, not an atlas"))
    end
  end
  if #Engine.ProgressLimits(data) > 0 then
    no(T("it uses 'Set Minimum Progress' or 'Set Maximum Progress' (Progress Settings on the Display tab); untick them to have it drawn in combat"))
  end
  local src, what = Engine.ProgressFrom(data, data.progressSource)
  if src then
    local t = src > 0 and data.triggers[src].trigger
    if not (t and t.type == "aura2" and what == "expirationTime" and src == (Engine.DrawnTrigger(data) or src)) then
      no(T("its 'Progress Source' is not the aura's time; pick 'Automatic'") .. Engine.DrawnHint(data, src))
    end
  end
end

function Engine.JoinLists(a, b)
  if not b or #b == 0 then return a end
  local o = {}
  for _, v in ipairs(a or {}) do o[#o + 1] = v end
  for _, v in ipairs(b) do o[#o + 1] = v end
  return o
end

-- A refresh icon: one 'Aura(s) Missing' and one 'Aura(s) Found' trigger without 'Remaining Time' (the Found
-- one with a Stack Count or conditions on stacks, checked by the caller). Returns missing, found, the Found
-- trigger's index, or nil.
function Engine.RefreshPair(infos, auraIdx)
  if #infos ~= 2 then return nil end
  local m, f, ti
  for k, inf in ipairs(infos) do
    if inf.mode == "missing" and not inf.group then m = inf
    elseif inf.mode == "active" and not inf.rem and not inf.group then f, ti = inf, auraIdx[k] end
  end
  if m and f then return m, f, ti end
  return nil
end

-- The two triggers of a refresh icon must watch the same aura, or both parts could show at once: every
-- spell of the Found trigger is one of the Missing trigger's, of the same kind (buff / debuff), and 'Own
-- Only' on the Missing trigger is on the Found trigger too. Returns a reason, or nil.
function Engine.RefreshSameAura(m, f)
  if #f.ids == 0 and not f.nameless then return nil end        -- not resolved yet: the trigger says why
  local same = not f.nameless and m.filter == f.filter
  if same and (m.filterString or ""):find("PLAYER", 1, true) and not (f.filterString or ""):find("PLAYER", 1, true) then
    same = false
  end
  if same then
    local set = {}
    for _, id in ipairs(m.ids or {}) do set[id] = true end
    for _, id in ipairs(f.ids) do if not set[id] then same = false; break end end
  end
  if not same then
    return T("the 'Aura(s) Missing' and the 'Aura(s) Found' trigger must track the same aura (the same spells, buff or debuff, and 'Own Only' on the Missing trigger needs it on the Found trigger too)")
  end
end

-- Masque skins Icon displays only, each in a group of its own. Its skin sits on WeakAuras' button, and the engine's icon is not
-- that button, so a skinned icon stays with WeakAuras. Disabled in Masque's settings (for the display, or for the whole addon:
-- Masque passes that on to each display's group) it is a plain icon the engine can draw. Asked once per display and session: a
-- change in Masque counts after a /reload, like '/ea engine on|off', since adding a loaded display again does not load its triggers again
-- (and the status line then says what really happens). The same call as Icon.lua's, so the same group, also for displays that do
-- not load here, under their own name; with all of the addon off none is needed. Anything unexpected counts as skinned.
do
  local skins = {}                                         -- uid -> Masque's answer for this session
  function Engine.MasqueSkins(data)
    local msq = data.regionType == "icon" and LibStub("Masque", true)
    if not msq then return false end
    if skins[data.uid] ~= nil then return skins[data.uid] end
    local ok, group = pcall(function()
      local all = msq:Group(AddonName)
      if all.db.Disabled then return all end
      local one = msq:Group(AddonName, data.id:lower():gsub(" ", "_"), data.uid)
      one:SetName(data.id)
      return one
    end)
    local db = ok and type(group) == "table" and group.db
    if type(db) ~= "table" then return true end
    if data.uid then skins[data.uid] = not db.Disabled end
    return not db.Disabled
  end
end

-- Beside each reason (r.kind[i], r.short[i]): its kind, "blind" (the usual one: WeakAuras tracks the aura, which it cannot see
-- in combat), "wait" (only until the spell or the debuff is known) or "own" (WeakAuras shows the display all the time, whatever
-- the aura does), and its form for a line in chat, the same words for the same cause (Engine.ChatForm; mostly the reason itself).
function Engine.Classify(data)
  local r = { kind = {}, short = {} }
  local function no(msg, kind, short)
    for _, m in ipairs(r) do if m == msg then return end end
    r[#r + 1] = msg
    r.kind[#r], r.short[#r] = kind or "blind", short or msg
  end
  local rt = data and data.regionType
  if not ENGINE_REGIONS[rt] then
    no(T("the display is not an Icon, a Progress Bar, a Progress Texture, a Texture, a Stop Motion, a Model or a Text"))
    return nil, r
  end
  if rt == "progresstexture" then TextureFollowsAura(data, no) end
  local all = Engine.AllBlind()
  if all then no(all) end
  if data.foreverEngine == false then no(T("'Let the game engine draw this aura' is off (Display tab)")) end
  if Engine.MasqueSkins(data) then no(T("Masque skins this icon (to let the game engine draw it, disable this display or all of EverAuras in Masque's settings and /reload)")) end
  if data.uid then durWatch[data.uid] = nil; fpUsers[data.uid] = nil; lateUsers[data.uid] = nil end
  local triggers = type(data.triggers) == "table" and data.triggers or {}
  local n, auraIdx = #triggers, {}
  for i = 1, n do
    local t = triggers[i] and triggers[i].trigger
    if t and t.type == "aura2" then
      auraIdx[#auraIdx + 1] = i
    elseif t and t.type == "aura" then
      no(T("trigger %d is an old Aura trigger; set its Type to 'Aura'"):format(i))
    end
  end
  if #auraIdx == 0 then no(T("the trigger is not an Aura trigger")); return nil, r end
  if n > 1 then
    local ok, why = CombinationOK(data, auraIdx, n)
    if not ok then no(why) end
  end
  local infos, auraTriggers = {}, {}
  for _, i in ipairs(auraIdx) do
    infos[#infos + 1] = AnalyseAuraTrigger(triggers[i].trigger, no, data)
    auraTriggers[i] = true
  end
  for _, inf in ipairs(infos) do
    if inf.group and #infos > 1 then no(T("a trigger on Party, Smart Group or Raid must be the display's only Aura trigger")); break end
  end
  local gates = n - #auraIdx
  -- 'All Triggers' over several Aura triggers: one is drawn as if it were the only one (below), the others only decide
  -- whether it shows, each on its own unit (plan.ands: their infos, in the triggers' order; Engine.ApplyAnds)
  local drawn, ands = Engine.DrawnTrigger(data), nil
  if drawn then
    local main, never, neverShort
    ands = {}
    for k, inf in ipairs(infos) do inf.trig = auraIdx[k] end
    -- an aura both there and missing: a refresh icon left at WA's default combination, most likely
    for _, f in ipairs(infos) do
      for _, m in ipairs(infos) do
        if f.mode == "active" and m.mode == "missing" and f.unit == m.unit and not (f.group or m.group) and #f.ids > 0
           and triggers[m.trig].trigger.ownOnly ~= false and not Engine.RefreshSameAura(m, f) then
          never = T("trigger %d waits for an aura and trigger %d for its absence, which 'All Triggers' never shows; for an icon shown while the aura is missing, or while its stacks or time left match, pick %s"):format(f.trig, m.trig,
            gates == 0 and T("'Any Triggers'") or T("'Custom Function': (every other trigger) and (any of the Aura triggers)"))
          neverShort = T("trigger %d waits for an aura and trigger %d for its absence, which 'All Triggers' never shows"):format(f.trig, m.trig)
        end
      end
    end
    if never then no(never, nil, neverShort) end
    for _, inf in ipairs(infos) do
      if inf.mode == "always" then no(T("'Show On: Always' cannot be combined with other Aura triggers")) end
      -- WA counts it as matching while the unit is not there; the game finds no aura on no one
      if inf.mode == "active" and inf.unit ~= "player" and triggers[inf.trig].trigger.unitExists then
        no(T("'Show If Unit Does Not Exist' on an 'Aura(s) Found' trigger cannot be combined with other Aura triggers"))
      end
      if inf.trig == drawn then
        main = inf
      else
        ands[#ands + 1] = inf
        if (inf.rem or inf.stacks) and not never then
          no(T("with 'All Triggers', only the Aura trigger the display is drawn from can use 'Remaining Time' or 'Stack Count' (trigger %d; 'Dynamic Information' picks another)"):format(drawn))
        end
      end
    end
    -- WA's side of it: a trigger that makes WA draw copies, which the engine leaves alone, and custom code that waits for
    -- news of an Aura trigger, which a delegated one never gives
    local di = triggers[triggers.activeTriggerMode or 0] and triggers.activeTriggerMode or 1
    if Engine.MakesCopies(triggers[di].trigger) then
      no(T("trigger %d makes copies of the display; pick an Aura trigger under 'Dynamic Information'"):format(di))
    end
    for i = 1, n do
      local t = triggers[i] and triggers[i].trigger
      if t and t.type == "custom" and (t.custom_type == "event" or t.check ~= "update") then
        for nums in tostring(t.events or ""):upper():gmatch("TRIGGER:([%d:]+)") do
          for k in nums:gmatch("%d+") do
            if auraTriggers[tonumber(k)] then no(T("the custom trigger %d waits for news of Aura trigger %s (TRIGGER:%s), which the game's engine cannot give"):format(i, k, k)) end
          end
        end
      end
    end
    infos, auraIdx = { main }, { drawn }
  end
  -- the others into the plan: its key (a changed one applies the display again) and the names to resolve again
  local function gated(plan)
    plan.ands, plan.drawn = ands, drawn
    for _, a in ipairs(ands or {}) do
      plan.key = table.concat({ plan.key, "and", a.mode, a.unit, a.key }, ";")
      plan.byName = plan.byName or a.byName
    end
    return plan
  end
  local unit = infos[1].unit
  for _, inf in ipairs(infos) do
    if inf.unit ~= unit then no(T("all Aura triggers must watch the same unit, unless they are combined with 'All Triggers'")); break end
  end

  -- Missing OR Found with a Stack Count (a refresh icon: absent, or too few stacks): drawn as the Found plan
  -- behind its stack gates, plus the Missing clip outside them (plan.missingPart)
  local refreshM, refreshF, refreshTi = Engine.RefreshPair(infos, auraIdx)
  if refreshF and not (refreshF.stacks or Engine.StackLooks(data, refreshTi, rt, refreshF.stacks, true)) then
    refreshM, refreshF = nil, nil
  end
  if refreshF then
    if rt ~= "icon" and rt ~= "texture" and rt ~= "stopmotion" then
      no(T("'Aura(s) Missing' together with 'Aura(s) Found' and a 'Stack Count' can be drawn on Icons, Textures and Stop Motions only (so far)"))
    end
    local why = Engine.RefreshSameAura(refreshM, refreshF)
    if why then no(why) end
  end
  if (#infos == 1 and not infos[1].rem) or refreshF then
    local inf, ti = infos[1], auraIdx[1]
    if refreshF then inf, ti = refreshF, refreshTi end
    -- a type that shows all the time on 'Show On: Always', whatever the aura does: WeakAuras' own, in combat too, and no other
    -- reason matters (kind "own"; r.own: what it is). Where WeakAuras reads 'Show On' at all (Engine.IsGroupTrigger); with
    -- 'All Triggers' over several Aura triggers where each is set so, as one that waits for its aura decides too
    local always = inf.mode == "always" and not Engine.IsGroupTrigger(triggers[ti].trigger)
    for _, a in ipairs(ands or {}) do
      always = always and a.mode == "always" and not Engine.IsGroupTrigger(triggers[a.trig].trigger)
    end
    if always then
      local tp = rt == "text" and TextPlan(data)
      local what = rt == "texture" and T("a Texture") or rt == "stopmotion" and T("a Stop Motion") or rt == "model" and T("a Model")
                   or (tp and tp.kind == "plain") and T("a Text") or nil
      if what then
        r = { kind = {}, short = {}, own = what }
        no(T("%s with 'Show On: Always' shows all the time and needs no engine"):format(what), "own")
        return nil, r
      end
    end
    if FOUND_ONLY[rt] and inf.mode and inf.mode ~= "active" then   -- MODE maps showOnActive -> "active"
      no(inf.group and T("%s can only show who has the aura, not who lacks it (so far)"):format(T(KIND_NAME[rt]))
         or T("%s are drawn with 'Show On: Aura(s) Found' only (so far)"):format(T(KIND_NAME[rt])) .. Engine.DrawnHint(data))
    end
    if rt == "stopmotion" then
      local sheet, why = Engine.MotionSheet(data)
      if not sheet then no(why) end
    end
    if rt == "model" then
      local ok, why = Engine.ModelSheet(data)
      if not ok then no(why) end
    end
    if rt == "text" then
      local tp, why = TextPlan(data)
      if inf.mode == "always" then                             -- (a plain one only beside other Aura triggers, named above)
        if not (tp and tp.kind == "plain") then no(T("a Text with more than plain words can be drawn with 'Show On: Aura(s) Found' only (so far)")) end
      elseif not tp then
        no(why)
      elseif tp.kind ~= "plain" and inf.mode == "missing" then
        no(T("a text shown while the aura is missing has no time, stacks or name to show; use plain text (%n and %i of a single tracked spell are fine)"))
      end
    end
    -- Auto-clone 'All': every member's copy holds the live aura and the display for a member who lacks it
    -- (the refresh icon's two parts), so they need a place each and the display's look without the aura
    local buffedLooks
    if inf.group and inf.group.pattern == "all" then
      if rt ~= "icon" and rt ~= "texture" and rt ~= "stopmotion" then
        no(T("Auto-Clone with 'Show Matches for' All can be drawn on Icons, Textures and Stop Motions only (so far)"))
      end
      local layout = Engine.CopyLayout(data, { group = inf.group })
      if layout == "stack" then
        no(T("Auto-Clone with 'Show Matches for' All needs a Dynamic Group, without 'Group by Frame' or with 'Group by Frame: Unit Frames': elsewhere every member's copy would lie on the same spot"))
      end
      local why
      buffedLooks, why = Engine.BuffedLooks(data, ti, rt, layout == "frame")
      if not buffedLooks then no(why) end
    end
    if #r > 0 then return nil, r end
    -- the looks leave the border alone where only WA's own draws it: a refresh icon, or one whose border a
    -- condition WA applies itself changes (then the looks are cut again without the border)
    local looks, lookConds, lookNotes, timeLooks, durColor
    local noBorder = refreshM ~= nil
    for _ = 1, 2 do
      looks, lookConds, lookNotes, timeLooks, durColor = nil, nil, nil, nil, nil
      if inf.mode == "active" then looks, lookConds, lookNotes = Engine.StackLooks(data, ti, rt, inf.stacks, noBorder) end
      -- conditions on the time left: two looks (from X up, below X), each behind a time gate (as for stacks);
      -- when all they change is the colour of the %p text, the countdown's colour curve instead (durColor)
      if inf.group then
        local tl = Engine.TimeLooks(data, ti, rt, noBorder)
        if looks or tl then
          lookNotes = lookNotes or {}
          lookNotes[#lookNotes + 1] = T("conditions on stacks or the time left are not drawn for a group trigger")
          looks, lookConds = nil, nil
        end
      elseif inf.mode == "active" then
        local tl, tconds, tnotes = Engine.TimeLooks(data, ti, rt, noBorder)
        if tnotes and #tnotes > 0 then
          lookNotes = lookNotes or {}
          for _, n in ipairs(tnotes) do lookNotes[#lookNotes + 1] = n end
        end
        if tl and (looks or inf.stacks) then
          lookNotes = lookNotes or {}
          lookNotes[#lookNotes + 1] = T("'Remaining Duration' conditions are not drawn together with 'Stack Count' or conditions on stacks")
        elseif tl then
          durColor = Engine.DurationColorLooks(data, tl, tconds)
          if durColor then
            lookConds = tconds             -- drawn by the countdown's own colour curve: no looks, one slot
          else
            looks = { { time = { side = "above", x = tl.x }, changes = tl.above.changes, key = tl.above.key },
                      { time = { side = "below", x = tl.x }, changes = tl.below.changes, key = tl.below.key } }
            lookConds, timeLooks = tconds, tl.x
          end
        end
      end
      if noBorder or not (looks and Engine.LooksBorder(data, looks)
                          and Engine.BorderLive(data, { lookConds = lookConds, auraTriggers = auraTriggers })) then break end
      noBorder = true
    end
    -- Show On: Always: the look without the aura and the ones with it (asked: also where nothing more has to be drawn, for the Display tab)
    local sides, asked
    if rt == "icon" and inf.mode == "always" and not inf.group then
      asked = Engine.PlanSides(data, ti)
      sides = asked and not asked.idle and asked or nil
      looks, lookNotes = sides and sides.looks, asked and asked.notes
      if sides and sides.timed then auraTriggers[ti] = "absent" end               -- (Engine.AuraCheck)
    end
    local looksKey
    if looks then
      local parts = {}
      for _, l in ipairs(looks) do
        parts[#parts + 1] = ("%s-%s-%s:%s"):format(tostring(l.ge or ""), tostring(l.le or ""),
          l.time and (l.time.side and l.time.side .. l.time.x or ("%s to %s"):format(tostring(l.time.ge), tostring(l.time.le))) or "", l.key)
      end
      looksKey = table.concat(parts, "|")
    elseif durColor then
      looksKey = "dur:" .. durColor.key
    end
    if sides then looksKey = looksKey .. "||" .. sides.key end
    local key = table.concat({ unit, inf.mode, inf.key, inf.group and inf.group.key or "",
                               refreshM and ("M:" .. refreshM.key) or "" }, ";")
    return gated({
             unit = unit, filter = inf.filter, filterString = inf.filterString, mode = inf.mode, missingPart = refreshM,
             candidate = inf.candidate, firstId = inf.firstId, key = key, byDuration = inf.byDuration, warn = inf.warn,
             durationFromSetting = inf.durationFromSetting, fingerprint = inf.fingerprint,
             nameless = inf.nameless, propsText = inf.propsText, propsKey = inf.propsKey,
             ids = inf.ids, byName = inf.byName or (refreshM and refreshM.byName) or false, gen = spellbookGen,
             unresolved = Engine.JoinLists(inf.unresolved, refreshM and refreshM.unresolved),
             unseen = Engine.JoinLists(inf.unseen, refreshM and refreshM.unseen),
             auraTriggers = auraTriggers, gates = gates, stacks = inf.stacks,
             looks = looks, looksKey = looksKey, lookConds = lookConds, lookNotes = lookNotes, timeLooks = timeLooks,
             durColor = durColor, group = inf.group, buffed = buffedLooks, sides = sides, asked = asked })
  end

  if data.uid then lateUsers[data.uid] = true end
  local missing, found, remaining = nil, nil, {}
  local twoFound, timed = false, false
  for _, inf in ipairs(infos) do
    if inf.stacks and inf.rem then
      no(T("'Stack Count' and 'Remaining Time' on the same trigger are something the game's engine cannot do"))
    elseif inf.stacks then
      no(T("'Stack Count' works on a display with one Aura trigger, or with one 'Aura(s) Missing' trigger beside it (so far)"))
    end
  end
  for _, inf in ipairs(infos) do
    if inf.mode == "missing" then
      if missing then no(T("only one Aura trigger may use 'Show On: Aura(s) Missing'")) end
      missing = inf
    elseif inf.mode == "active" then
      if inf.rem then
        timed = true
        remaining[#remaining + 1] = { part = inf, op = inf.rem.op, x = inf.rem.x }
      else
        -- Found + Remaining Time: the Found part draws the aura, the time-left part adds the glow
        twoFound = twoFound or found ~= nil
        found = inf
      end
    elseif inf.mode == "always" then
      no(T("'Show On: Always' cannot be combined with other Aura triggers"))
    end
  end
  local with = data.triggers.disjunctive == "custom" and T("'Custom Function'") or T("'Any Triggers'")
  if twoFound then
    no(T("two 'Aura(s) Found' triggers cannot be combined with %s; put all the spells into one Aura trigger, or pick 'All Triggers' to show the display while both auras are there"):format(with))
  end
  if rt ~= "icon" then
    if timed then
      -- (the way out is drawn for one aura on one unit only)
      no((#infos == 1 and not infos[1].group and T("%s cannot use 'Remaining Time' (so far); use a condition on 'Remaining Duration' that sets the Alpha to 0 instead")
          or T("%s cannot use 'Remaining Time' (so far)")):format(T(KIND_NAME[rt])))
    elseif not twoFound then
      no(T("%s cannot combine several Aura triggers with %s (so far)"):format(T(KIND_NAME[rt]), with))
    end
  elseif found and missing then
    no(T("'Aura(s) Found' and 'Aura(s) Missing' without 'Remaining Time' cannot be combined (together they are 'Show On: Always'; give the Found trigger a 'Stack Count' for an icon shown while the aura is missing or has too few stacks)"))
  end
  -- a time-left part gets an animated glow through a clip that needs the aura's total duration
  local lateTotal
  for _, rp in ipairs(remaining) do
    if rp.op == "<" or rp.op == "<=" then
      local d = LearnedDuration(rp.part.ids)
      if d and d > rp.x then lateTotal = math.max(lateTotal or 0, d) end
    end
  end
  if #r > 0 then return nil, r end
  local keys, union, all, byName, unresolved, unseen = { unit, "composite" }, {}, {}, false, {}, {}
  local function take(inf)
    for _, id in ipairs(inf.ids) do if not union[id] then union[id] = true; all[#all + 1] = id end end
    byName = byName or inf.byName
    for _, nm in ipairs(inf.unresolved) do unresolved[#unresolved + 1] = nm end
    for _, nm in ipairs(inf.unseen) do unseen[#unseen + 1] = nm end
  end
  if missing then keys[#keys + 1] = "M:" .. missing.key; take(missing) end
  if found then keys[#keys + 1] = "F:" .. found.key; take(found) end
  if lateTotal then keys[#keys + 1] = "late" .. lateTotal end
  for _, rp in ipairs(remaining) do
    keys[#keys + 1] = ("R%s%s:%s"):format(rp.op, tostring(rp.x), rp.part.key)
    take(rp.part)
  end
  table.sort(all)
  local first = missing or found or remaining[1].part
  local warn, byDuration, durationFromSetting, fingerprint
  for _, inf in ipairs(infos) do
    warn = warn or inf.warn
    if inf.byDuration and not byDuration then
      byDuration, durationFromSetting, fingerprint = inf.byDuration, inf.durationFromSetting, inf.fingerprint
    end
  end
  return gated({
           unit = unit, mode = "composite", parts = { missing = missing, found = found, remaining = remaining, lateTotal = lateTotal },
           warn = warn, byDuration = byDuration, durationFromSetting = durationFromSetting, fingerprint = fingerprint,
           filter = first.filter, filterString = first.filterString, firstId = first.firstId,
           nameless = (#all == 0 and first.nameless) or nil, propsKey = first.propsKey, propsText = first.propsText,
           key = table.concat(keys, ";"), ids = all, byName = byName, gen = spellbookGen,
           unresolved = unresolved, unseen = unseen, auraTriggers = auraTriggers, gates = gates })
end

-- The spell whose range gates a display: the user's override, else the NAME of the first tracked id
-- (a name resolves to the rank you know; every rank shares the same range).
local function RangeSpell(data, plan)
  local o = Trim(data.foreverEngineRangeSpell)
  if o ~= "" then return tonumber(o) or o end
  if C_Spell and C_Spell.GetSpellName then
    local ok, nm = pcall(C_Spell.GetSpellName, plan.firstId)
    if ok and type(nm) == "string" and nm ~= "" and not issecretvalue(nm) then return nm end
  end
  return plan.firstId
end

local function WantsRangeGate(data, plan)
  return data.foreverEngineRange == true and plan.unit ~= "player"
end

-- A gate that can never answer is worse than none (IsSpellInRange is nil for a spell you do not
-- know, and a rangeless spell is never "in range"). Safe-time plain data. Returns ok, reason.
local function ValidateRangeSpell(spell)
  if spell == nil then return false, T("the display tracks no spell") end
  local ok, id = pcall(C_Spell.GetSpellIDForSpellIdentifier, spell)
  if not ok or type(id) ~= "number" or issecretvalue(id) then
    return false, T("'%s' is not a spell"):format(tostring(spell))
  end
  local known = false
  pcall(function()
    local bank = (Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    if C_SpellBook and C_SpellBook.IsSpellKnown then
      if C_SpellBook.IsSpellKnown(id, bank) then known = true end
    elseif IsSpellKnown and IsSpellKnown(id) then
      known = true
    end
    if not known and C_SpellBook and C_SpellBook.IsSpellInSpellBook and C_SpellBook.IsSpellInSpellBook(id, bank) then known = true end
  end)
  if not known then return false, T("'%s' is not one of your spells"):format(tostring(spell)) end
  local okR, hasRange = pcall(C_Spell.SpellHasRange, spell)
  if not okR or hasRange ~= true then return false, T("'%s' has no range"):format(tostring(spell)) end
  return true
end

---------------------------------------------------------------------------- sounds on show / hide
-- WeakAuras plays 'On Show' / 'On Hide' sounds when ITS state changes, but a delegated display's state
-- is constant: the engine shows and hides the icon, so WeakAuras never sees the aura come or go.
-- C_UnitAuras.AddAuraSound makes the game play a sound itself when an aura is added to or removed from a
-- unit, also in combat. 'On Show' of a Missing display = the aura was removed, of a Found display = it
-- was added; 'On Hide' the other way round. Sounds need spell ids (a display that matches by properties
-- has none) and a sound FILE (the game cannot take a Sound Kit ID here: ApplySounds mutes one).
-- The game counts an aura that is only renewed as one removed and one added: a buff cast again while it is up, another rank
-- of it, every aura of yours after a loading screen. So out of fights EverAuras plays the sounds of the displays on you itself
-- (Engine.WatchSounds), and what the game plays is kept from it at those moments (Engine.CastSounds, Engine.SoundsAway).
local SOUND_ROUTES = {
  missing = { start = "Removed", finish = "Added" },
  active = { start = "Added", finish = "Removed" },
  count = { missing = { start = "Removed" }, active = { start = "Added" } },   -- a group trigger's Unit Count
}

-- The routes of a plan, or nil: Always shows all the time, so its sounds stay WeakAuras' own; an icon shown only
-- for the time left has none either (no aura event marks the time left), and ApplySounds mutes its sounds; nor has a
-- display that needs several auras at once (plan.ands: no aura event marks the moment the last of them comes).
-- Group triggers play them per member (Engine.SoundTokens): Auto-clone like WA's clones, 'Affected' as a
-- Found display and 'Unaffected' as a Missing one. A Unit Count shows with the first member who gains (> 0)
-- or loses (< 100%) the aura and hides with the last, which no aura event marks: 'On Show' only, on each
-- member's gain or loss. 'All' none: WA plays them as a member's clone comes or goes, not the aura.
local function SoundRoutes(plan)
  if not plan or not plan.ids or plan.ands then return nil end
  if #plan.ids == 0 and not plan.nameless then return nil end
  local g = plan.group
  if g then
    if g.pattern == "all" then return nil end
    return (g.clones and SOUND_ROUTES or SOUND_ROUTES.count)[plan.mode]
  end
  if plan.parts then
    if plan.parts.missing then return SOUND_ROUTES.missing end
    if plan.parts.found then return SOUND_ROUTES.active end
    return nil
  end
  -- a refresh icon shows when the aura is lost (its Missing part's spells); it hides when the stacks reach
  -- the count, which no aura event marks
  -- (without a Stack Count, only conditions on stacks: one of the two triggers is always active, as Always)
  if plan.missingPart then return plan.stacks and { start = "Removed" } or nil end
  return SOUND_ROUTES[plan.mode]
end

-- What the game should play for one WeakAuras action table: { soundFileName = ... } or
-- { soundFileID = ... }, or nil plus "kit" when it is a Sound Kit ID.
local function SoundSource(actions)
  if type(actions) ~= "table" or not actions.do_sound or not actions.sound then return nil end
  local snd = actions.sound
  if snd == " KitID" then return nil, "kit" end
  if snd == " custom" then snd = actions.sound_path end
  local id = tonumber(snd)
  if id then return { soundFileID = id } end
  if type(snd) ~= "string" or Trim(snd) == "" then return nil end
  return { soundFileName = Trim(snd) }
end

-- Part of the display's signature: a changed sound must re-register.
local function SoundSig(data)
  local a, out = data.actions or {}, {}
  for _, when in ipairs({ "start", "finish" }) do
    local x = a[when] or {}
    out[#out + 1] = table.concat({ tostring(x.do_sound), tostring(x.sound), tostring(x.sound_path),
      tostring(x.sound_kit_id), tostring(x.sound_channel) }, "/")
  end
  return table.concat(out, ";")
end

-- Group triggers' sounds, and what all sounds share with them (in a block: the main chunk is at Lua's limit of 200
-- locals; ApplySounds and Explain take them from Engine).
do
  -- The spell ids a plan's sounds are registered for, and their part of the sounds' signature.
  local function SoundIds(plan)
    local part = plan.missingPart or (plan.parts and (plan.parts.missing or plan.parts.found)) or plan
    local ids = part.ids or {}
    if #ids == 0 and plan.nameless then
      local seen, n, _, sum = SeenIds(plan)
      return seen, ("%d:%d"):format(n, sum)         -- a thousand ids: a checksum, not a string of them
    end
    return ids, table.concat(ids, ",")
  end

  -- Group triggers: the members' tokens a display's sounds are registered on, those of the set it watches now
  -- (inRaid and Engine.RaidSet: the raid's, else your party's, which leaves you out for Ignore Self), so the
  -- party1 and the raidN of one person never both play. In a raid Ignore Self leaves out the token that is you
  -- (Engine.IsSelf, by GUID: your raid number moves with the roster, and ApplySounds registers again when the
  -- tokens change); Raid out of a raid has nobody. The dev alias leaves them on the real raid tokens. nil plus
  -- why none: "count", a Unit Count in a raid (each member plays it, so a buff on the whole raid would play it
  -- up to 40 times at once, where WA plays it once); "nameless", matching by properties in a raid (hundreds of
  -- spells for 40 members).
  function Engine.SoundTokens(data, plan, inRaid)
    local g = plan.group
    if not (inRaid and Engine.RaidSet(g, g.clones and Engine.CopyLayout(data, plan) or "stack")) then return g.units end
    if not g.clones then return nil, "count" end
    if plan.nameless then return nil, "nameless" end
    local out = {}
    for _, u in ipairs(g.raidUnits) do
      local me = false
      if g.ignoreSelf and UnitExists then
        local ex = UnitExists(u)                     -- should it be secret, Engine.IsSelf tells (it reads no secret)
        if issecretvalue(ex) or ex then me = Engine.IsSelf(u) end
      end
      if not me then out[#out + 1] = u end
    end
    return out
  end

  -- What a group display's sounds are in one set (Engine.SoundTokens): the routed sounds that are set ('start' /
  -- 'finish'), the tokens, the spell ids, and why nothing is registered: "all" (Auto-clone 'All', SoundRoutes),
  -- "count", "nameless", "cap" (more than Engine.SOUND_CAP registrations, sounds x spells x members: the time
  -- of registering grows with them, and it runs again on every change of the display), or nil.
  Engine.SOUND_CAP = 2000
  function Engine.GroupSounds(data, plan, inRaid)
    local routes, acts, whens = SoundRoutes(plan), data.actions or {}, {}
    for _, when in ipairs({ "start", "finish" }) do
      if routes and routes[when] and SoundSource(acts[when]) then whens[#whens + 1] = when end
    end
    local ids = SoundIds(plan)
    if plan.group.pattern == "all" then return whens, {}, ids, "all" end
    local tokens, why = Engine.SoundTokens(data, plan, inRaid)
    if not tokens then return whens, {}, ids, why end
    if #whens * #ids * #tokens > Engine.SOUND_CAP then return whens, tokens, ids, "cap" end
    return whens, tokens, ids, nil
  end
  Engine.SoundRoutes = SoundRoutes

  -- Who stands behind each of a group display's tokens, for its sounds' signature (ApplySounds): a token that
  -- changes hands is registered again (at once, also in combat), whether the game binds a registration to the
  -- token or to the player it named, and whether or not it took a token nobody stood behind (probes G9, G10). ""
  -- for nobody, "?" for a GUID the game keeps secret (registered again as it turns plain).
  function Engine.SoundWho(tokens)
    local out = {}
    for i, u in ipairs(tokens) do
      local ex, w = UnitExists(u), ""
      if issecretvalue(ex) then
        w = "?"
      elseif ex then
        local g = UnitGUID and UnitGUID(u)
        w = (not issecretvalue(g) and type(g) == "string") and g or "?"
      end
      out[i] = w
    end
    return table.concat(out, ",")
  end

  -- Where the game has always taken AddAuraSound: nothing restricts addons, read as Engine.IsSafe (no lockdown,
  -- auras plain) and none of the addon restrictions a fight brings, which can be on before the lockdown is (at the
  -- load scan as combat starts, for one). A Map restriction alone (an instance) is no fight: the engine has
  -- registered there since 0.8. Anywhere else ApplySounds asks the game first (Engine.SoundTaken). Removing a
  -- sound is not restricted.
  Engine.SOUND_RESTRICTIONS = { "Combat", "Encounter", "ChallengeMode", "PvPMatch" }
  -- A boss fight's restriction, from the event on that says it is about to begin: what is taken away from the game then does not come back.
  function Engine.BossLock()
    local get, types, states = C_RestrictedActions and C_RestrictedActions.GetAddOnRestrictionState, Enum and Enum.AddOnRestrictionType, Enum and Enum.AddOnRestrictionState
    if not (get and types and types.Encounter ~= nil and states and states.Inactive ~= nil) then return false end
    local ok, state = pcall(get, types.Encounter)
    return ok and (issecretvalue(state) or state ~= states.Inactive)
  end
  function Engine.SoundSafe()
    if not Engine.IsSafe() then return false end
    local get = C_RestrictedActions and C_RestrictedActions.GetAddOnRestrictionState
    local types = Enum and Enum.AddOnRestrictionType
    local inactive = Enum and Enum.AddOnRestrictionState and Enum.AddOnRestrictionState.Inactive
    if not (get and types and inactive ~= nil) then return true end
    for _, name in ipairs(Engine.SOUND_RESTRICTIONS) do
      local t = types[name]
      if t ~= nil then
        local ok, state = pcall(get, t)
        if ok and (issecretvalue(state) or state ~= inactive) then return false end
      end
    end
    return true
  end

  -- The game takes sounds in a fight too: in combat (the lockdown, auras secret, the Combat restriction on), in an
  -- instance (Map), in a running PvP match and at each moment a fight starts or ends. An encounter's restriction
  -- refuses new ones (no id, no error) from the moment it is active to its end; those registered before stay. What a
  -- Challenge Mode's does is not known. So outside Engine.SoundSafe one registration of the display's first
  -- sound and spell, on the first of its members who is there, tells whether the game takes them now: made
  -- before the display's old sounds go, and removed at once (in the same frame: it never plays). On 'stacks
  -- increased' where the game has it, so it is never the same as one of the display's own (Added / Removed).
  -- Removing it tells too: should the game ever refuse to let one go (never seen, in combat or out), the old sounds
  -- could not be removed either and would play beside the new ones, so the display keeps what it has; the test is
  -- removed again with the retries (Engine.RetrySounds).
  Engine.soundStray = {}
  function Engine.SoundTaken(w, tokens, id)
    local tok = "player"
    for _, u in ipairs(tokens) do
      local ex = UnitExists(u)
      if not issecretvalue(ex) and ex then tok = u; break end
    end
    local trig = Enum.UnitAuraSoundTrigger
    local ok, sid = pcall(C_UnitAuras.AddAuraSound, trig.ApplicationsIncreased or trig[w.trigger],
      { unitToken = tok, spellID = id, soundFileName = w.src.soundFileName, soundFileID = w.src.soundFileID,
        outputChannel = w.channel, throttleSeconds = 0.5 })
    if not ok then return false end
    if issecretvalue(sid) then pcall(C_UnitAuras.RemoveAuraSound, sid); return false end   -- an id it cannot keep
    if type(sid) ~= "number" then return false end
    if not pcall(C_UnitAuras.RemoveAuraSound, sid) then
      Engine.soundStray[#Engine.soundStray + 1] = sid
      return false
    end
    return true
  end

  -- A display WeakAuras loads only in a fight ('In Combat', 'In Encounter', 'Secret Restrictions Active'): its
  -- sounds would be added as it loads and go as it unloads, so a fight whose restriction refuses them (an
  -- encounter's does) would never play them. They stay registered while it is not loaded instead, once it has
  -- loaded (ApplySounds).
  function Engine.FightLoad(data)
    local l = type(data.load) == "table" and data.load or {}
    if l.use_never then return false end
    return l.use_combat == true or l.use_encounter == true or l.use_addonRestrictionsActive == true
  end

  -- Whether a display's other triggers hide what the game draws of it: not its copies on the members' unit frames (Engine.CopyLayout).
  function Engine.Gated(data, plan)
    return (plan.gates or 0) > 0 and not (plan.group and Engine.CopyLayout(data, plan) == "frame")
  end

  -- The line on a display's sounds. plays: the actions ("start" On Show, "finish" On Hide) whose sound the game plays; said:
  -- when it does; off: { { the action's name, why its sound is not played }, ... }; more: sentences for behind the first one.
  -- The sounds follow the Load tab (ApplySounds), but those of a display that loads only in a fight stay registered once it has
  -- been loaded (Engine.FightLoad).
  function Engine.SoundLine(data, plan, plays, said, off, more)
    if #said + #off == 0 then return nil end
    local you = Engine.CanWatch(plan)                             -- (EverAuras' own out of fights: Engine.TurnSounds)
    local s
    if #said > 0 then
      s = (you and T("|cff33ff99Sounds:|r %s; once, also in combat, where the game plays %s itself%s.")
           or T("|cff33ff99Sounds:|r %s; the game plays %s itself, once, also in combat%s.")):format(table.concat(said, "; "), #plays == 1 and T("it") or T("them"),
        Engine.Gated(data, plan) and (you and T(", also while the display's other trigger(s) hide it")
                                      or T(", and also while the display's other trigger(s) hide it")) or "")
    else
      s = T("|cffff9933Sounds:|r")
    end
    local out = { s }
    if #off == 2 and off[1][2] == off[2][2] then
      out[2] = T("%s and %s sounds are not played: %s."):format(off[1][1], off[2][1], off[1][2])
    else
      for _, o in ipairs(off) do out[#out + 1] = T("%s sound is not played: %s."):format(o[1], o[2]) end
    end
    if #plays == 0 then return table.concat(out, " ") end
    for _, m in ipairs(more or {}) do out[#out + 1] = m end
    local routes = SoundRoutes(plan) or {}
    if routes[plays[1]] == "Added" or routes[plays[2]] == "Added" then
      out[#out + 1] = T("In combat the sound for a gained aura also plays when the aura is renewed.")
    end
    local acts = type(data.actions) == "table" and data.actions or {}
    if plays[1] == "start" then
      if type(acts.start) == "table" and acts.start.do_loop then out[#out + 1] = T("'Loop' and 'Repeat After' are not used.") end
      if type(acts.finish) == "table" and acts.finish.stop_sound then out[#out + 1] = T("'Stop Sound' does not stop the 'On Show' sound.") end
    end
    if (plan.filterString or ""):find("PLAYER", 1, true) then
      local ok, spell = pcall(C_Spell.GetSpellName, plan.firstId)
      local one = ok and not plan.nameless and Engine.SingleSpell(data) and type(spell) == "string" and not issecretvalue(spell) and spell ~= ""
      out[#out + 1] = (you and T("In combat it can also play for someone else's %s: the game does not tell a sound whose aura it is.")
                       or T("It can also play for someone else's %s: the game does not tell a sound whose aura it is.")):format(one and spell or T("aura"))
    end
    if Engine.FightLoad(data) and not you then
      out[#out + 1] = T("Its Load tab loads it only in a fight, but once it has been loaded, its sounds play outside of fights too.")
    end
    return table.concat(out, " ")
  end

  -- The line on a group trigger's sounds (Engine.GroupSounds), nil when none is set.
  function Engine.GroupSoundText(data, plan)
    local g, routes = plan.group, SoundRoutes(plan)
    local acts = type(data.actions) == "table" and data.actions or {}
    -- why a set the display watches gets none of them (your party's, the raid's), nil when it gets them
    local function Muted(inRaid)
      local _, _, _, why = Engine.GroupSounds(data, plan, inRaid)
      if why == "count" then return T("every member would play it, a buff on the whole raid up to 40 times at once") end
      return why and T("the display matches too many spells on too many members") or nil
    end
    local raidSet = Engine.RaidSet(g, g.clones and Engine.CopyLayout(data, plan) or "stack")
    local inParty = g.scope ~= "raid" and Muted(false) or nil
    local inRaid = raidSet and Muted(true) or nil
    local none = inParty or (g.scope == "raid" and inRaid) or nil          -- no set gets them
    local said, off, plays, more, loss = {}, {}, {}, {}, false
    for _, when in ipairs({ "start", "finish" }) do
      local src, why = SoundSource(acts[when])
      if src or why == "kit" then
        local label = when == "start" and T("'On Show'") or T("'On Hide'")
        local no = Engine.NoSound(plan, when) or why == "kit" and T("the game plays sound files only, no Sound Kit ID") or none
        if no then
          off[#off + 1] = { label, no }
        else
          local added = routes[when] == "Added"
          plays[#plays + 1], loss = when, loss or not added
          said[#said + 1] = (g.clones and (added and T("%s sound plays when a member gains the aura") or T("%s sound plays when a member loses the aura"))
            or added and T("%s sound plays each time a member gains the aura, also when another one already has it")
            or T("%s sound plays each time a member loses the aura, also when another one already lacks it")):format(label)
        end
      end
    end
    if plan.nameless and #plays > 0 then
      local _, n = SeenIds(plan)
      more[1] = n == 0 and T("The sounds wait until EverAuras has seen a matching aura out of combat, as the game plays aura sounds by spell only.")
                or T("EverAuras knows %s that match, from the game's own data and the auras it has seen."):format(n == 1 and T("1 spell") or T("%d spells"):format(n))
    end
    if inRaid then more[#more + 1] = T("In a raid %s not played: %s."):format(#plays == 1 and T("it is") or T("they are"), inRaid) end
    if loss then
      more[#more + 1] = T("A member who dies loses most auras, so a sound for a lost aura plays then too%s."):format(g.ignoreDead and T(", although dead members do not count") or "")
    end
    if raidSet and not inRaid and Engine.DevRaidAlias() then more[#more + 1] = T("The dev alias leaves them on the real raid1 to raid40.") end
    return Engine.SoundLine(data, plan, plays, said, off, more)
  end
  Engine.SoundIds = SoundIds
end

local MODE_TEXT = {
  active = "shows the live aura while it is present, nothing while it is absent",
  missing = "shows your icon while the aura is absent, nothing while it is present",
  always = "shows your icon while the aura is absent and the live aura while it is present",
  refresh = "shows your icon while the aura is absent and the live aura while its stacks match (below), nothing otherwise",
}
local REM_TEXT = { ["<"] = "less than %s s", ["<="] = "at most %s s", [">"] = "more than %s s", [">="] = "at least %s s" }

-- True when no trigger of this display reads auras (cooldown / usable / range / resource triggers
-- are plain data on Forever, in combat too): the engine has nothing to take over.
-- The learned duration the approximation would use for this display (nil when not seen yet).
function Engine.LearnedSelfDebuffDuration(data)
  local plan = Engine.Classify(data)
  if plan and plan.fingerprint then return plan.fingerprint.duration end
  return nil
end

-- True when a display tracks debuffs on yourself (the case 'Match debuffs on you by their properties' is for).
function Engine.TracksSelfDebuff(data)
  for _, tr in ipairs(data and data.triggers or {}) do
    local t = tr and tr.trigger
    if t and t.type == "aura2" and (t.unit or "player") == "player" and t.debuffType == "HARMFUL"
       and (HasEntries(t.useName, t.auranames) or HasEntries(t.useExactSpellId, t.auraspellids)) then return true end
  end
  return false
end

function Engine.HasNoAuraTrigger(data)
  if not data or type(data.triggers) ~= "table" or #data.triggers == 0 then return false end
  for _, tr in ipairs(data.triggers) do
    local t = type(tr) == "table" and tr.trigger
    if type(t) == "table" and t.type == "aura2" then return false end
  end
  return true
end

-- The Display tab's note on WeakAuras' Crowd Controlled trigger (nil for a display without one). The game keeps
-- loss-of-control data secret from addons (C_LossOfControl.GetActiveLossOfControlData: SecretWhenLossOfControlRestricted),
-- so the trigger (patched in engine_hunks.PROTOTYPES_HUNKS) shows for any crowd control and cannot tell which kind it
-- is: with 'Specific Type' it does not show. Its type as upstream's init reads it (Prototypes.lua ["Crowd Controlled"]:
-- use_controlType, a string controlType, else "STUN"). Without a type, Inverse (use_inverse) shows the display only
-- while no crowd control is on you, as in WeakAuras; a trigger without Inverse decides the note over one with it.
-- The conditions on its duration (Remaining Duration, Total Duration) never match while the game's duration object is
-- secret (the trigger then leaves duration and expirationTime nil).
function Engine.CrowdControlNote(data)
  local typed, any, inverse = nil, false, false
  for _, tr in ipairs(type(data) == "table" and type(data.triggers) == "table" and data.triggers or {}) do
    local t = type(tr) == "table" and tr.trigger
    if type(t) == "table" and t.type == "unit" and t.event == "Crowd Controlled" then
      if t.use_controlType then
        typed = typed or (type(t.controlType) == "string" and t.controlType or "STUN")
      elseif t.use_inverse then
        inverse = true
      else
        any = true
      end
    end
  end
  if typed then
    return T("|cffff9933Crowd Controlled:|r the game keeps the details of a crowd control secret from addons, so this trigger cannot tell which kind it is. With 'Specific Type' (%s) the display does not show, and with Inverse it shows only while no crowd control is on you. Untick 'Specific Type' to show it for any crowd control, with the game's text, spell, icon and time left.")
      :format(typed)
  end
  if any then
    return T("|cff33ff99Crowd Controlled:|r shows for any crowd control, with the game's text, spell, icon and time left. The game keeps the details secret from addons, so conditions on the type, school, spell, text or duration cannot match.")
  end
  if inverse then
    return T("|cff33ff99Crowd Controlled:|r with Inverse, shows only while no crowd control is on you.")
  end
  return nil
end

---------------------------------------------------------------------------- a display's triggers that are not Aura triggers
-- What the game keeps secret from addons in them, in the words of the options: a filter that WeakAuras skips or that never
-- matches, a condition that never matches, a combat log that no longer comes. Read from the saved settings, from WeakAuras'
-- own trigger prototypes (Prototypes.lua) and from what the game answers at any time about a resource or about the trigger's
-- own spell; no trigger and no custom code is run here, and nothing is asked about spells only enemies use (the client may
-- not know one, and closes). The sentences hold for the triggers as EverAuras patches them (engine_hunks.PROTOTYPES_HUNKS).
--
-- The level of a trigger, worst first:
--   never    it cannot become active
--   few      it becomes active only for exceptions, not for what it is there for (r.few: the first line that says for which)
--   combat   not in a fight, right otherwise
--   always   it is active when it should not be: its filter is skipped, or a condition on it was to hide the display
--   part     active as it should be, but a condition or part of a filter reads what the game keeps secret
--   code     custom code decides
--   unknown  nobody knows: nothing is claimed
--   works    nothing it reads is known to be secret
-- KIND has an entry for every kind of trigger in which something can be secret, PLAIN names the kinds that read nothing
-- secret, UNKNOWN the ones nobody could check; the triggers that show what another addon sends are found by their category
-- ('Other Addons'). A kind in none of them claims nothing either.
do
  local RANK = { never = 1, few = 2, combat = 3, always = 4, part = 5, code = 6, unknown = 7, works = 8 }
  local KIND = {}
  Engine.TRIGGER_KINDS = {
    KIND = KIND,
    PLAIN = {
      ["Faction Reputation"] = true, ["Experience"] = true, ["Money"] = true, ["Currency"] = true, ["Location"] = true,
      ["Cooldown Ready (Spell)"] = true, ["Cooldown Progress (Item)"] = true, ["Cooldown Progress (Equipment Slot)"] = true,
      ["Cooldown Ready (Item)"] = true, ["Cooldown Ready (Equipment Slot)"] = true, ["Swing Timer"] = true,
      ["Talent Known"] = true, ["Spell Known"] = true, ["Queued Action"] = true, ["Pet Behavior"] = true,
      ["Stance/Form/Aura"] = true, ["Item Count"] = true, ["Weapon Enchant"] = true, ["Item Equipped"] = true,
      ["Item Type Equipped"] = true, ["Item Bonus Id Equipped"] = true, ["Item Set"] = true, ["Equipment Set"] = true,
      ["Ready Check"] = true, ["Combat Events"] = true, ["Encounter Events"] = true, ["Forever Mana Regen"] = true,
    },
    UNKNOWN = { ["Spell Activation Overlay"] = true },
  }

  -- the kinds in which something is secret in a fight only
  local FIGHT = { ["Cooldown Progress (Spell)"] = true, ["Charges Changed"] = true, ["Action Usable"] = true, ["Global Cooldown"] = true,
                  ["Character Stats"] = true, ["Totem"] = true }
  -- Whether a display is there only in a fight (want = true) or never in one (false): its Load tab says so by 'In Combat', or it
  -- needs all of its triggers and a Conditions trigger does. 'Secret Restrictions Active' set to no leaves out every fight too;
  -- set to yes it is no such limit, as it also holds between the fights of a PvP match.
  local function Limit(t, want)
    return type(t) == "table" and t.type == "unit" and t.event == "Conditions"
           and (t.use_incombat == want or not want and t.use_secret_state == false) or false
  end
  local function FightOnly(data, want)
    if type(data) ~= "table" then return false end
    local l = type(data.load) == "table" and data.load or {}
    if l.use_combat == want or not want and l.use_addonRestrictionsActive == false then return true end
    local trs, n, limits = type(data.triggers) == "table" and data.triggers or {}, 0, 0
    for _, tr in ipairs(trs) do
      n, limits = n + 1, limits + (Limit(type(tr) == "table" and tr.trigger, want) and 1 or 0)
    end
    -- (with 'Any Triggers' only where every one of them is such a limit)
    return limits > 0 and trs.disjunctive ~= "custom" and (trs.disjunctive ~= "any" or limits == n)
  end
  -- What the game hides in a fight only does not matter to a display that is never there in one.
  function Engine.OnlyOutOfCombat(data) return FightOnly(data, false) end
  -- whether a trigger by itself is never active in one, on purpose ('In Combat' set to no)
  function Engine.CalmTrigger(t) return Limit(t, false) end
  -- A check of a condition that can never be true on this display, as it asks for a fight or for none where the display is only
  -- there in the other.
  local function RuledOut(data, check, depth)
    if type(check) ~= "table" or (depth or 0) > 20 then return false end
    if check.variable == "AND" or check.variable == "OR" then
      local n, out = 0, 0
      for _, c in ipairs(type(check.checks) == "table" and check.checks or {}) do
        n, out = n + 1, out + (RuledOut(data, c, (depth or 0) + 1) and 1 or 0)
      end
      return out > 0 and (check.variable == "AND" or out == n)
    end
    if check.trigger ~= -1 or check.variable ~= "incombat" then return false end
    local v = tonumber(check.value)
    return v == 0 and FightOnly(data, true) or v == 1 and FightOnly(data, false) or false
  end

  local function Proto(event) return type(event) == "string" and (Private.event_prototypes or {})[event] or nil end
  -- an option's name without its little pictures and colours
  local function Bare(s)
    return (tostring(s):gsub("|T.-|t%s*", ""):gsub("|A.-|a%s*", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|", ""))
  end
  local function Arg(event, name)
    local p = Proto(event)
    for _, a in ipairs(p and type(p.args) == "table" and p.args or {}) do
      if a.name == name then return a end
    end
  end
  -- in single quotes, as the Trigger tab and the Conditions tab show it
  local function Label(event, name)
    local a = Arg(event, name)
    return "'" .. Bare(a and type(a.display) == "string" and a.display or name) .. "'"
  end
  -- whether WeakAuras builds a test from this option (GenericTrigger.lua ConstructTest): offered by this trigger, ticked,
  -- and with a value
  local function Tested(t, event, name)
    local on, v, a = t["use_" .. name], t[name], Arg(event, name)
    if a then
      local offered = a.enable
      if type(offered) == "function" then
        local ok, r = pcall(offered, t)
        offered = ok and r
      end
      if a.enable ~= nil and not offered then return false end
      if a.type == "tristate" or a.type == "multiselect" then return on ~= nil end
      if a.type == "toggle" then return on and true or false end
    end
    if not on or v == nil then return false end
    if a and a.multiEntry then return type(v) == "table" and #v > 0 end
    return type(v) ~= "table" or next(v) ~= nil
  end
  local function Filters(t, event, names)
    local out = {}
    for _, n in ipairs(names) do
      if Tested(t, event, n) then out[#out + 1] = Label(event, n) end
    end
    return #out > 0 and table.concat(out, ", ") or nil
  end
  -- the conditions every trigger with a time or an amount has (GenericTrigger.lua commonConditions)
  local COMMON = { expirationTime = "Remaining Duration", duration = "Total Duration", value = "Progress Value", total = "Progress Total" }
  -- Which of `names` the display's conditions read from trigger i, as the Conditions tab names them; nil for none. Only
  -- conditions that change something count. The second answer is what they do to the display's alpha: alpha (they change it),
  -- hides (one that can never match was to set it to 0), shows (... to more), otherwise (another one that can match sets it).
  -- done: a change the game already makes by itself (see PowerNotes) does not count, nor does a condition that cannot come true
  -- on this display anyway.
  local function Reads(data, i, event, names, done)
    local want, seen, out, does = {}, {}, {}, {}
    for _, n in ipairs(names) do want[n] = true end
    -- collects the names; answers whether it reads one, and whether it can never match because of that
    local function Walk(check, depth)
      if type(check) ~= "table" or depth > 20 then return false, false end
      local v = check.variable
      if v == "AND" or v == "OR" then                                    -- several checks (others may have some left over)
        local reads, dead, n = false, 0, 0
        for _, c in ipairs(type(check.checks) == "table" and check.checks or {}) do
          if not RuledOut(data, c) then
            local hit, d = Walk(c, depth + 1)
            reads, n, dead = reads or hit, n + 1, dead + (d and 1 or 0)
          end
        end
        return reads, dead > 0 and (v == "AND" or dead == n)
      end
      if check.trigger ~= i or v == nil or not want[v] then return false, false end
      if not seen[v] then
        seen[v] = true
        out[#out + 1] = COMMON[v] and "'" .. T(COMMON[v]) .. "'" or Label(event, v)
      end
      return true, true
    end
    for _, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
      local acts, alpha = false, nil
      for _, change in ipairs(type(c) == "table" and type(c.changes) == "table" and c.changes or {}) do
        if type(change) == "table" and change.property ~= nil and not (done and done(change)) then
          acts = true
          if change.property == "alpha" then alpha = tonumber(change.value) or 0 end
        end
      end
      if acts and not RuledOut(data, c.check) then
        local reads, dead = Walk(c.check, 0)
        if alpha and reads then does.alpha = true end
        if alpha and dead then does[alpha > 0 and "shows" or "hides"] = true
        elseif alpha and alpha > 0 then does.otherwise = true end
      end
    end
    if #out == 0 then return nil end
    return table.concat(out, ", "), does
  end
  -- What conditions that never match mean for the display: one that was to hide it leaves it there ("shown": "always", whatever
  -- other trigger it has); one that was to show a display whose Alpha is 0 leaves it hidden (at: "never" where the value is secret
  -- at all times, or "combat").
  local function Weight(data, does, at)
    if does.hides then return "shown" end
    return does.shows and not does.otherwise and tonumber(data.alpha) == 0 and at or "part"
  end

  -- What the game itself says about a resource or a spell, at any time and not for the moment only: true when it never hides
  -- it, false when it does (always, or as in a fight), nil when it cannot be asked.
  local function NeverHides(fn, arg)
    if type(fn) ~= "function" or arg == nil then return nil end
    local ok, level = pcall(fn, arg)
    if not ok or issecretvalue(level) or type(level) ~= "number" then return nil end
    return level == (Enum and Enum.SecrecyLevel and Enum.SecrecyLevel.NeverSecret or 0)
  end
  -- the spell a trigger asks about, as WeakAuras resolves it (GenericTrigger.lua GetEffectiveSpellId); nil for none, or for a
  -- name the game does not know on this character
  local function OwnSpell(t)
    local s = t.spellName
    if type(s) ~= "number" and type(s) ~= "string" or s == 0 or s == "" then return nil end
    local ok, id = pcall(function()
      return Private.ExecEnv.GetEffectiveSpellId(s, t.use_exact_spellName and true or false, not t.use_ignoreoverride)
    end)
    if not ok then id = s end
    if issecretvalue(id) then return nil end
    return tonumber(id)
  end
  local function OpenCooldown(t)
    return NeverHides(C_Secrets and C_Secrets.GetSpellCooldownSecrecy, OwnSpell(t))
  end
  -- whether the trigger's spell has charges: the number of charges is secret in a fight, for a spell without any WeakAuras
  -- counts 1 when it is ready and 0 when it is not; nil when the game does not know the spell
  local function HasCharges(t)
    local id = OwnSpell(t)
    if not id or not (C_Spell and C_Spell.GetSpellCharges) then return nil end
    local ok, info = pcall(C_Spell.GetSpellCharges, id)
    if not ok then return nil end
    return type(info) == "table"
  end

  local OWN = { player = true, pet = true }
  local MIXED = { group = true, party = true, raid = true }        -- you are one of them
  -- "own": you or your pet, "mixed": you among others, "other"
  local function Whose(t, default)
    local u = tostring(t.unit or default or ""):lower()
    return OWN[u] and "own" or (MIXED[u] or u == "") and "mixed" or "other"
  end
  -- something nobody can vouch for: the options' names, for the one sentence about it (Engine.NoAuraText)
  local function Doubt(r, labels)
    if labels then r.doubt = (r.doubt and r.doubt .. ", " or "") .. labels end
  end
  -- A unit that is another one's target, such as targettarget or boss1target: who it is, the game does not tell in dungeons
  -- and raids.
  local function Compound(unit) return type(unit) == "string" and unit:lower():find("%S%-?target$") ~= nil end
  -- What is secret in dungeons and raids only costs a display its part there, but one that its Load tab loads nowhere else
  -- ('Instance Size Type') all of it: a filter that cannot match keeps it from ever showing (level: "never", or what else it does).
  local INSTANCES = { party = true, ten = true, twenty = true, twentyfive = true, fortyman = true, flexible = true }
  local function InstancesOnly(data)
    local l = type(data.load) == "table" and data.load or {}
    if l.use_size == nil or type(l.size) ~= "table" then return false end
    if l.use_size then return INSTANCES[l.size.single or ""] or false end
    local any = false
    for k, on in pairs(type(l.size.multi) == "table" and l.size.multi or {}) do
      if on and not INSTANCES[k] then return false end
      any = any or on and true or false
    end
    return any
  end
  local function InInstances(data, add, filter, level, text, short)
    local all = filter and InstancesOnly(data)
    add(all and level or "part", all and text .. " " .. T("Its Load tab loads the display only there.") or text, short)
  end
  -- The name, the NPC ID and the class of a creature are secret in dungeons and raids, at all times; a player's, your group's and
  -- its pets' are not. Then no creature matches, or every one where the filter only excludes some NPC IDs with '-'
  -- (ParseStringCheck; ParseNameCheck).
  local function Identity(t, i, data, add, default, names)
    local u = tostring(t.unit or default):lower()
    if OWN[u] or MIXED[u] or not Compound(u) and (u:find("^party%a*%d") or u:find("^raid%a*%d") or u:find("^arena")) then return end
    names = names or { "namerealm", "name", "npcId", "class" }
    local f = Filters(t, t.event, names)
    local c = not f and Reads(data, i, t.event, names)
    if f or c then
      local excludes = f and f == Filters(t, t.event, { "npcId" }) and not ("," .. tostring(t.npcId)):find(",%s*[^%s,%-]")
      InInstances(data, add, f, excludes and "always" or "never",
        (f and T("in dungeons and raids the game keeps the names, NPC IDs and classes of creatures secret from addons, so the filter (%s) does not work there.")
        or T("in dungeons and raids the game keeps the names, NPC IDs and classes of creatures secret from addons, so conditions on them (%s) do not work there.")):format(f or c),
        T("in dungeons and raids it cannot check the name, NPC ID or class of a creature"))
    end
  end
  -- Away from Keyboard and Do Not Disturb are secret in boss fights and PvP matches, for you too. Nobody is away in one, so only
  -- a filter that wants somebody who is not can miss something there.
  local function Away(t, data, add)
    if Engine.OnlyOutOfCombat(data) then return end
    local f = {}
    for _, n in ipairs({ "afk", "dnd" }) do
      if t["use_" .. n] == false and Tested(t, t.event, n) then f[#f + 1] = Label(t.event, n) end
    end
    if #f == 0 then return end
    local all = type(data.load) == "table" and data.load.use_encounter == true             -- ('In Encounter': it is there in nothing else)
    add(all and "never" or "part", T("in boss fights and PvP matches the game keeps it secret from addons who is away or does not want to be disturbed, so the filter (%s) does not match there."):format(table.concat(f, ", "))
      .. (all and " " .. T("Its Load tab loads the display only there.") or ""),
      T("in boss fights and PvP matches it cannot check who is away"))
  end
  -- Raid Mark and In Range: WeakAuras took both options out, as the game never tells them (Prototypes.lua, commented out); a
  -- saved filter is no longer tested.
  local function Skipped(t, add)
    local names = {}
    if t.use_raidMarkIndex ~= nil and t.raidMarkIndex ~= nil then names[1] = T("Raid Mark") end
    if t.use_inRange and MIXED[t.unit or ""] then names[#names + 1] = T("In Range") end
    if #names == 0 then return end
    add("always", T("the game never tells addons a unit's raid mark or whether it is in range, so this filter is skipped: %s. The trigger is active without it.")
      :format("'" .. table.concat(names, "', '") .. "'"), T("its filter on %s is skipped: the game never tells addons"):format(table.concat(names, T(" and "))))
  end

  KIND["Unit Characteristics"] = function(t, i, data, add, r)
    Skipped(t, add)
    Identity(t, i, data, add, "target")
    if t.use_unitisunit and (Compound(t.unit or "target") or Compound(t.unitisunit)) then
      InInstances(data, add, true, "never", T("in dungeons and raids the game does not tell addons who a unit such as 'targettarget' is, so the filter (%s) does not match there."):format(Label(t.event, "unitisunit")),
        T("in dungeons and raids it cannot check who a unit such as 'targettarget' is"))
    end
    Away(t, data, add)
  end

  KIND["Health"] = function(t, i, data, add, r)
    -- WeakAuras no longer offers a filter on health, and skips one that is still saved (Prototypes.lua: hidden, test "true")
    local amounts, f = { "health", "percenthealth", "deficit", "maxhealth", "absorb", "healabsorb" }, {}
    for _, n in ipairs(amounts) do
      if t["use_" .. n] and t[n] ~= nil and (type(t[n]) ~= "table" or next(t[n]) ~= nil) then f[#f + 1] = Label("Health", n) end
    end
    if #f > 0 then
      add("always", T("the game always keeps health secret from addons, so the filter (%s) is skipped: the trigger is active whenever the unit is there. A bar or a text can still show the health, but no display can show or hide by it so far.")
        :format(table.concat(f, ", ")), T("its health filter is skipped: the game keeps health secret, so it shows whenever the unit is there"))
    end
    amounts[#amounts + 1], amounts[#amounts + 2] = "value", "total"
    local c, does = Reads(data, i, "Health", amounts)
    if c then
      add(Weight(data, does, "never"), (#f > 0 and T("conditions on health (%s) never match either.")
          or T("the game always keeps health secret from addons, so conditions on it (%s) never match.")):format(c),
        T("conditions on health never match: the game keeps it secret"))
    end
    Skipped(t, add)
    Identity(t, i, data, add, "player")
  end

  local RESOURCE = { [0] = "mana", [1] = "rage", [2] = "focus", [3] = "energy", [4] = "combo points", [10] = "alternate power" }
  -- 'Hide by the resource' and 'Colour below a threshold' (ForeverEngineAuraOptions.lua, ForeverGate.lua): the game compares
  local GATE_POWER = { [0] = true, [1] = true, [2] = true, [3] = true }
  local GATE_UNIT = { player = true, target = true, focus = true, pet = true }
  local GATE_HIDE = { icon = true, aurabar = true, progresstexture = true, texture = true, text = true }
  local GATE_COLOR = { icon = true, aurabar = true }
  -- the setting of 'Hide by the resource' that does what the filter on 'Power (%)' was to do; nil when it has none for it
  local function HideInstead(t)
    if Filters(t, "Power", { "power", "deficit", "maxpower" }) then return nil end
    local op, at = t.percentpower_operator, t.percentpower
    if type(op) ~= "table" or type(at) ~= "table" or #at ~= 1 then return nil end
    local x = tonumber(at[1])
    op = op[1]
    if not x then return nil end
    if x == 100 and (op == "<" or op == "~=") then return T("While full") end
    if x < 1 or x > 99 or x % 1 ~= 0 then return nil end
    if op == "<" or op == "<=" then return T("At or above the threshold, %d%%"):format(x) end
    if op == ">" or op == ">=" then return T("Below the threshold, %d%%"):format(x) end
  end
  -- whether the filter lets through a plain 0, which a unit without the resource answers (WeakAuras makes a maximum of 1 of it)
  local function PassesZero(t, names)
    for _, n in ipairs(names) do
      if Tested(t, "Power", n) then
        local ops, z = t[n .. "_operator"], n == "maxpower" and 1 or 0
        for k, v in ipairs(type(t[n]) == "table" and t[n] or { t[n] }) do
          local op, x = type(ops) == "table" and ops[k] or type(ops) == "string" and ops or "==", tonumber(v) or 0
          if not (op == "<" and z < x or op == "<=" and z <= x or op == ">" and z > x or op == ">=" and z >= x or op == "==" and x == z
                  or op == "~=" and x ~= z) then return false end
        end
      end
    end
    return true
  end
  local function PowerNotes(t, i, data, add, r, names, ptype)
    local unit = tostring(t.unit or "player"):lower()
    local reads = { "value" }
    -- the most a unit can have is secret too, but for you and your pet; in a group that is one of them
    if MIXED[unit] then Doubt(r, Filters(t, t.event, { "maxpower" }))
    elseif not OWN[unit] then names[#names + 1], reads[2] = "maxpower", "total" end
    for _, n in ipairs(names) do reads[#reads + 1] = n end
    local ask, open, main = C_Secrets and C_Secrets.GetPowerTypeSecrecy, nil, ptype
    if not ptype then
      -- no Power Type chosen: the unit's main resource
      local ok, own = pcall(function() return OWN[unit] and UnitPowerType(unit) or nil end)
      main = ok and not issecretvalue(own) and type(own) == "number" and own or nil
    end
    if main then
      open = NeverHides(ask, main)
    else
      open = NeverHides(ask, 0) and NeverHides(ask, 1) and NeverHides(ask, 3)
    end
    local f = Filters(t, t.event, names)
    -- 'Hide by the resource' and 'Colour below a threshold' already set for this resource: the game does what the condition
    -- was to do
    local set = t.event == "Power" and (data.foreverPowerUnit or "player") == unit and (tonumber(data.foreverPowerType) or 0) == main
    local hidden, coloured = set and data.foreverPowerHide and GATE_HIDE[data.regionType], set and data.foreverPowerColor and GATE_COLOR[data.regionType]
    local c, does = Reads(data, i, t.event, reads, function(change)
      if change.property == "alpha" then return hidden and (tonumber(change.value) or 0) == 0 end
      return coloured and (change.property == "color" or change.property == "barColor")
    end)
    if open or not (f or c) then return end
    if open == nil and ptype ~= 0 then Doubt(r, f or c) return end        -- the game could not be asked
    local what = ptype and RESOURCE[ptype] and T(RESOURCE[ptype]) or T("this resource")
    local them = ptype == 4                                              -- (combo points)
    local gate = t.event == "Power" and GATE_HIDE[data.regionType] and GATE_UNIT[unit] and (ptype == nil or GATE_POWER[ptype])
    -- neither is named where it would do nothing: the colour goes on WeakAuras' own icon or bar, which is hidden where the game draws
    -- the aura, and nothing of the display itself reaches its Dynamic Group's row that is sorted by the time left
    local alone = Engine.HasNoAuraTrigger(data)
    local row = gate and not alone and Engine.DynRowPlan(data)
    local hides = gate and not (row and row.sorted)
    -- (with 'Any Triggers' or an activation of its own the option would hide the display for its other triggers too)
    local trs = data.triggers
    local whole = #trs == 1 or trs.disjunctive ~= "any" and trs.disjunctive ~= "custom"
    if f then
      local instead = whole and hides and HideInstead(t)
      local how = instead and " " .. T("Untick the filter and use 'Hide by the resource' on the Display tab instead, where the game compares (Hide: %s)."):format(instead)
                  or whole and " " .. T("Untick the filter: the amount can still be shown.") or ""
      local short = instead and T("its filter on %s does not match: the game keeps it secret (use 'Hide by the resource' on the Display tab)")
                    or them and T("its filter on %s does not match: the game keeps them secret") or T("its filter on %s does not match: the game keeps it secret")
      if OWN[unit] or not PassesZero(t, names) then
        add("never", T("the game keeps %s secret from addons, also out of combat, so the filter (%s) does not match and the trigger is not active."):format(what, f)
          .. how, short:format(what))
      else
        -- a unit without the resource answers 0, and lets this filter through: nobody waits for that
        r.few = ptype and T("|cffff4444This display shows only on units that have no %s.|r"):format(what) or T("|cffff4444This display shows only on units without a resource such as mana.|r")
        add("few", T("the game keeps %s secret from addons, also out of combat, so the filter (%s) does not match on a unit that has it."):format(what, f)
          .. how, short:format(what))
      end
    else
      local how
      if hides and does.alpha and not hidden then
        -- (the option only hides: one whose own Alpha is 0 stays hidden with it)
        how = whole and T("'Hide by the resource' on the Display tab lets the game compare.")
              .. (tonumber(data.alpha) == 0 and " " .. T("The display's own 'Alpha' there has to be above 0 for that.") or "")
      elseif gate and alone and GATE_COLOR[data.regionType] and not coloured then
        how = T("'Colour below a threshold' on the Display tab lets the game compare.")
      end
      add(Weight(data, does, "never"), (them and T("the game keeps %s secret from addons, also out of combat, so conditions on them (%s) do not match.")
                   or T("the game keeps %s secret from addons, also out of combat, so conditions on it (%s) do not match.")):format(what, c) .. (how and " " .. how or ""),
        (them and T("conditions on %s do not match: the game keeps them secret") or T("conditions on %s do not match: the game keeps it secret")):format(what))
    end
  end
  KIND["Power"] = function(t, i, data, add, r)
    PowerNotes(t, i, data, add, r, { "power", "percentpower", "deficit" }, t.use_powertype and tonumber(t.powertype) or nil)
    Skipped(t, add)
    Identity(t, i, data, add, "player")
  end
  KIND["Alternate Power"] = function(t, i, data, add, r)
    PowerNotes(t, i, data, add, r, { "power" }, 10)
    Skipped(t, add)
    Identity(t, i, data, add, "player")
  end

  -- A filter on the casts of others lets only the few spells through that Blizzard leaves readable, so a display with one misses
  -- nearly all it waits for (in a group your own casts match as well).
  local function FewCasts(r) r.few = T("|cffff4444This display shows only for the few spells Blizzard leaves readable.|r") end
  local function CastConditions(i, data, add, r, whose, event, names)
    local c, does = Reads(data, i, event, names)
    if c then
      FewCasts(r)
      add(Weight(data, does, whose == "mixed" and "part" or "few"), T("the game keeps the casts of everyone but you and your pet secret from addons, so conditions on them (%s) match only for the few spells Blizzard leaves readable."):format(c),
        T("conditions on other units' casts match only for the few spells Blizzard leaves readable"))
    end
  end
  KIND["Cast"] = function(t, i, data, add, r)
    local whose = Whose(t, "player")
    local f = Filters(t, "Cast", { "spellNames", "spellIds", "interruptible", "remaining" })
    -- whom the caster targets (a unit such as target-target); whether the game hides your own target there too is not known
    local to = Filters(t, "Cast", { "destUnit", "destNameRealm" })
    local c = not to and Reads(data, i, "Cast", { "destUnit", "destNameRealm" })
    if whose == "own" then
      Doubt(r, to or c)
    elseif to or c then
      InInstances(data, add, to, "never", (to and T("in dungeons and raids the game does not tell addons whom the caster targets, so the filter (%s) does not match there.")
        or T("in dungeons and raids the game does not tell addons whom the caster targets, so conditions on it (%s) do not match there.")):format(to or c),
        T("in dungeons and raids it cannot check whom the caster targets"))
    end
    if whose == "own" then
      f = nil                                                            -- readable, in a fight too
    elseif f then
      FewCasts(r)
      add(whose == "mixed" and "part" or "few", whose == "mixed"
        and T("the game keeps the casts of everyone but you and your pet secret from addons, so the filter (%s) matches only your own casts and the few spells Blizzard leaves readable ('Browse never-secret casts' on the Trigger tab)."):format(f)
        or T("the game keeps the casts of everyone but you and your pet secret from addons, so the filter (%s) matches only the few spells Blizzard leaves readable ('Browse never-secret casts' on the Trigger tab). Untick it to show every cast, with its name, icon and time."):format(f),
        T("its filter on other units' casts matches only the few spells Blizzard leaves readable"))
    elseif not t.use_inverse then
      CastConditions(i, data, add, r, whose, "Cast", { "spellId", "spell", "interruptible", "expirationTime", "duration" })
    end
    Skipped(t, add)
    Identity(t, i, data, add, "player", { "sourceNameRealm", "npcId", "class" })
  end
  KIND["Spell Cast Succeeded"] = function(t, i, data, add, r)
    local whose = Whose(t)
    if whose == "own" then return end
    local f = Filters(t, "Spell Cast Succeeded", { "spellNames", "spellId" })
    if f then
      FewCasts(r)
      add(whose == "mixed" and "part" or "few", (whose == "mixed"
        and T("the game keeps the spells of everyone but you and your pet secret from addons, so the filter (%s) matches only your own casts and the few Blizzard leaves readable.")
        or T("the game keeps the spells of everyone but you and your pet secret from addons, so the filter (%s) matches only the few Blizzard leaves readable.")):format(f),
        T("its filter on other units' casts matches only the few spells Blizzard leaves readable"))
    else
      CastConditions(i, data, add, r, whose, "Spell Cast Succeeded", { "spellId" })
    end
  end

  KIND["Threat Situation"] = function(t, i, data, add, r)
    if t.unit ~= "none" then
      -- Against your target, your focus and nameplates the amount of your threat is readable, also when that is a boss. With
      -- Unit 'Boss' the game can keep it secret - the amounts only: 'Aggro' and 'Status' are asked on their own then
      -- (engine_hunks.PROTOTYPES_HUNKS, Threat Situation).
      local boss = type(t.unit) == "string" and t.unit:lower():find("^boss%d*$") ~= nil
      local f = boss and Filters(t, "Threat Situation", { "threatpct", "rawthreatpct", "threatvalue" }) or nil
      local c = boss and Reads(data, i, "Threat Situation", { "threatpct", "rawthreatpct", "threatvalue", "value", "total" }) or nil
      if f or c then
        add("part", (f and T("against bosses the game can keep the amount of your threat secret from addons; the filter (%s) then does not match. 'Aggro' and 'Status' still tell whether you have aggro.")
          or T("against bosses the game can keep the amount of your threat secret from addons; conditions on it (%s) then do not match. 'Aggro' and 'Status' still tell whether you have aggro.")):format(f or c),
          T("against bosses the game can keep the amount of your threat secret; what it checks of it then does not match"))
      end
      Identity(t, i, data, add, "target")
    end
  end

  -- a spell's cooldown: its time and its charges are secret in a fight, whether it is ready never is
  local function CooldownConditions(t, i, data, add, r, event, names, charges)
    if charges then names[#names + 1] = "charges" end
    local c, does = Reads(data, i, event, names)
    if c then
      add(Weight(data, does, "combat"), T("in combat the game keeps the time and charges of a cooldown secret from addons, so conditions on them (%s) do not match there."):format(c)
        .. (event == "Cooldown Progress (Spell)" and " " .. T("Conditions on 'On Cooldown' and 'Is Ready' do.") or ""),
        T("in combat it cannot check the time and charges of a cooldown"))
    end
    -- the last change of the charges seen before the fight goes on counting in it
    if charges then Doubt(r, (Reads(data, i, event, { "chargeGainTime", "chargeLostTime" }))) end
    if charges == nil then Doubt(r, (Reads(data, i, event, { "charges" }))) end
  end
  KIND["Cooldown Progress (Spell)"] = function(t, i, data, add, r)
    local ev, show = "Cooldown Progress (Spell)", t.genericShowOn
    if OpenCooldown(t) then return end
    local charges = HasCharges(t)
    -- tested whatever Show is set to (the prototype's init)
    if t.use_trackcharge and t.trackcharge ~= nil and t.trackcharge ~= "" then
      if charges then
        add("combat", T("in combat the game keeps the number of charges secret from addons, so %s does not show there. Untick it to see the cooldown."):format(Label(ev, "trackcharge")),
          T("in combat it cannot check the charges of a cooldown"))
      else
        Doubt(r, Label(ev, "trackcharge"))
      end
      return
    end
    local f = charges and Tested(t, ev, "charges") and Label(ev, "charges") or nil
    if Tested(t, ev, "spellCount") then f = (f and f .. ", " or "") .. Label(ev, "spellCount") end
    if charges == nil then Doubt(r, Filters(t, ev, { "charges" })) end
    if f then
      add("combat", T("in combat the game keeps the number of charges secret from addons, so the filter (%s) does not match there. The number itself can be shown (%%s)."):format(f),
        T("in combat it cannot check the charges of a cooldown"))
      return
    end
    local op, x = t.remaining_operator or "==", tonumber(t.remaining) or 0
    -- (a limit that every time left passes, such as >= 0, or all but for an instant, such as ~= 5, changes nothing)
    if Tested(t, ev, "remaining") and not (op == ">=" and x <= 0 or op == ">" and x < 0 or op == "~=" and x ~= 0) then
      -- WeakAuras compares the limit with 0 while it cannot know the time
      local short = T("in combat it cannot check the time left of a cooldown")
      if not (op == "<" and 0 < x or op == "<=" and 0 <= x or op == ">" and 0 > x or op == ">=" and 0 >= x or op == "==" and x == 0 or op == "~=" and x ~= 0) then
        add("combat", T("in combat the game keeps the time left of a cooldown secret from addons, so 'Remaining Time' cannot be checked there and the trigger is not active. Untick it to see the cooldown."), short)
        return
      elseif show == "showAlways" then
        add("always", T("in combat the game keeps the time left of a cooldown secret from addons, so 'Remaining Time' cannot be checked there: the trigger is then always active."), short)
      else
        add("always", T("in combat the game keeps the time left of a cooldown secret from addons, so 'Remaining Time' cannot be checked there: the trigger is then active for the whole cooldown."), short)
      end
    end
    if charges and t.track ~= "cooldown" and (show ~= "showAlways" or Reads(data, i, ev, { "onCooldown" })) then
      add("part", T("in combat the game tells addons only whether a spell is ready, so a spell with charges counts as on cooldown there only while it has no charge left."),
        T("in combat a spell with charges counts as on cooldown only while it has no charge left"))
    end
    CooldownConditions(t, i, data, add, r, ev, { "expirationTime", "duration", "readyTime", "spellCount" }, charges)
  end
  -- The global cooldown: in a fight its duration object draws it (engine_hunks: GetGCDDurationObject), its times stay secret.
  KIND["Global Cooldown"] = function(t, i, data, add)
    local c, does = Reads(data, i, "Global Cooldown", { "expirationTime", "duration" })
    if c then
      add(Weight(data, does, "combat"), T("in combat the game keeps the time of the global cooldown secret from addons, so conditions on it (%s) do not match there."):format(c),
        T("in combat it cannot check the time of the global cooldown"))
    end
  end
  KIND["Charges Changed"] = function(t, i, data, add)
    if OpenCooldown(t) then return end
    add("combat", T("in combat the game keeps the number of charges secret from addons, so this trigger does not fire there. Use 'Cooldown Ready Event' for the moment the spell is ready."),
      T("in combat it cannot check the charges of a cooldown"))
  end
  KIND["Action Usable"] = function(t, i, data, add, r)
    if t.use_ignoreSpellCooldown or OpenCooldown(t) then return end
    local ev, charges = "Action Usable", HasCharges(t)
    local f = charges and Tested(t, ev, "charges") and Label(ev, "charges") or nil
    if Tested(t, ev, "spellCount") then f = (f and f .. ", " or "") .. Label(ev, "spellCount") end
    if charges == nil then Doubt(r, Filters(t, ev, { "charges" })) end
    if f then
      add("combat", T("in combat the game keeps the number of charges secret from addons, so the filter (%s) does not match there. The number itself can be shown (%%s)."):format(f),
        T("in combat it cannot check the charges of a cooldown"))
      return
    end
    CooldownConditions(t, i, data, add, r, ev, { "readyTime", "spellCount", "stacks" }, charges)
  end

  -- Your stats are secret in a fight. Those WeakAuras hands on as the game gives them can still be shown; those it has to
  -- calculate it leaves empty there (EMPTY: GenericTrigger.lua GetCritChance ..., Prototypes.lua 'not statsAreSecret and').
  local EMPTY = { "criticalpercent", "hitpercent", "hastepercent", "expertisebonus", "attackpower", "spellpower", "movespeedpercent", "runspeedpercent", "defense" }
  KIND["Character Stats"] = function(t, i, data, add)
    local ev, names = "Character Stats", {}
    for _, a in ipairs((Proto(ev) or {}).args or {}) do
      if a.name and a.type == "number" then names[#names + 1] = a.name end
    end
    local f = Filters(t, ev, names)
    if f then
      add("combat", T("in combat the game keeps your stats secret from addons, so the filter (%s) does not match there. Some of them can still be shown."):format(f),
        T("in combat it cannot check your stats"))
      return
    end
    local c, does = Reads(data, i, ev, names)
    if c then
      add(Weight(data, does, "combat"), T("in combat the game keeps your stats secret from addons, so conditions on them (%s) do not match there."):format(c), T("in combat it cannot check your stats"))
    end
    local texts, gone = { type(data.displayText) == "string" and data.displayText or "" }, {}
    for _, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
      if type(sub) == "table" and type(sub.text_text) == "string" and sub.text_visible ~= false then texts[#texts + 1] = sub.text_text end
    end
    local all = table.concat(texts, "\n")
    for _, n in ipairs(EMPTY) do
      if all:find("%%{?[%d%.]*" .. n) then gone[#gone + 1] = Label(ev, n) end
    end
    if #gone > 0 then
      add("part", T("in combat the game keeps your stats secret from addons, and WeakAuras cannot calculate %s from them there: a text with it stays empty."):format(table.concat(gone, ", ")),
        T("in combat some of the stats it shows are empty: the game keeps them secret"))
    end
  end

  KIND["Totem"] = function(t, i, data, add)
    local names, ev = {}, "Totem"
    if t.use_totemName and t.totemName ~= nil and t.totemName ~= "" then names[1] = Label(ev, "totemName") end
    if t.use_totemNamePattern and t.totemNamePattern ~= nil and t.totemNamePattern ~= "" then names[#names + 1] = Label(ev, "totemNamePattern") end
    if t.use_totemSpellId and t.totemSpellId then names[#names + 1] = Label(ev, "totemSpellId") end
    if t.use_icon and t.icon then names[#names + 1] = Label(ev, "icon") end
    if t.use_remaining and not t.use_inverse then names[#names + 1] = Label(ev, "remaining") end
    local f = table.concat(names, ", ")
    local short, how = T("in combat it cannot tell which totem it is; use 'Totem Number'"), T("Use 'Totem Number' instead: each element has its own.")
    if t.use_totemType and tonumber(t.totemType) then
      short = T("in combat it cannot check a totem's name, icon or time, only its 'Totem Number'")
      how = T("Untick it: 'Totem Number' alone works in combat too, for any totem of that element.")
    elseif names[1] == Label(ev, "remaining") then                       -- (no other filter: it is not about which totem it is)
      short = T("in combat it cannot check the time left of a totem")
      how = T("Untick it: the time can still be shown.")
    end
    if #names > 0 and t.use_inverse then
      add("part", T("in combat the game keeps a totem's name, icon and time secret from addons, so the filter (%s) cannot be checked there: with 'Inverse' the trigger is then active only while it finds no totem at all."):format(f) .. " " .. how, short)
    elseif #names > 0 then
      add("combat", T("in combat the game keeps a totem's name, icon and time secret from addons, so the filter (%s) does not match there."):format(f) .. " " .. how, short)
    else
      local c, does = Reads(data, i, ev, { "totemName", "icon", "expirationTime", "duration" })
      if c then
        add(Weight(data, does, "combat"), T("in combat the game keeps a totem's name, icon and time secret from addons, so conditions on them (%s) do not match there."):format(c),
          T("in combat conditions on a totem's name, icon and time do not match: the game keeps them secret"))
      end
    end
  end

  -- messages the game keeps open everywhere
  local CHAT_OPEN = { CHAT_MSG_LOOT = true, CHAT_MSG_BG_SYSTEM_ALLIANCE = true, CHAT_MSG_BG_SYSTEM_HORDE = true, CHAT_MSG_BG_SYSTEM_NEUTRAL = true }
  KIND["Chat Message"] = function(t, i, data, add)
    if t.use_messageType and CHAT_OPEN[t.messageType or ""] then return end
    local ev, names = "Chat Message", { "message", "sourceName", "destName" }
    local f = Filters(t, ev, names)
    local c = not f and Reads(data, i, ev, names)
    if f or c then
      add("part", (f and T("in dungeons, raids and PvP matches the game can keep chat secret from addons; the filter (%s) then does not match.")
        or T("in dungeons, raids and PvP matches the game can keep chat secret from addons; conditions on it (%s) then do not match.")):format(f or c),
        T("in dungeons, raids and PvP matches the game can keep chat secret; what it checks of it then does not match"))
    end
  end

  -- Nothing ticked: WeakAuras' test is 'true'. An import whose kind of trigger is not here ends so, too: WeakAuras makes a
  -- Conditions trigger of it (GenericTrigger.Add) and its options stay without a place. foreverLostKind (ForeverImport.lua)
  -- is the kind it had.
  KIND["Conditions"] = function(t, i, data, add, r, lost, was)
    for _, a in ipairs((Proto("Conditions") or {}).args or {}) do
      if a.name and a.enable ~= false and t["use_" .. a.name] ~= nil then
        if t.use_incombat ~= false and not t.use_resting then Away(t, data, add) end        -- else never active in a fight
        return
      end
    end
    lost = Bare(lost or type(t.foreverLostKind) == "string" and t.foreverLostKind or "")
    if lost ~= "" then
      -- one with 'Show: Always' that compared nothing was to be there all the time anyway: only what it showed is gone
      was = was or t
      local level = was.genericShowOn == "showAlways" and "part" or "always"
      for k in pairs(was) do
        local n = type(k) == "string" and k:match("^(.+)_operator$")
        if n and was["use_" .. n] and was[n] ~= nil then level = "always" end
      end
      r.lost = level == "always"
      add(level, (lost:find("^[AEIOUaeiou]") and T("this was an '%s' trigger, which EverAuras does not have, so it is always active now. Tick what it should check, or delete the trigger.")
          or T("this was a '%s' trigger, which EverAuras does not have, so it is always active now. Tick what it should check, or delete the trigger.")):format(lost),
        T("trigger <#> is of a kind EverAuras does not have (%s)"):format(lost:sub(1, 40)), T("triggers <#> are of a kind EverAuras does not have (%s)"):format(lost:sub(1, 40)))
      return
    end
    -- One that was lost before its kind was kept: a Range Check leaves its distance behind. Without such a trace the trigger
    -- may well be meant to be active all the time: that is said, but it is no fault.
    r.lost = t.use_range and t.range ~= nil or nil
    add(t.use_range and t.range ~= nil and "always" or "works", T("with nothing ticked, such a trigger is always active. An imported trigger that EverAuras does not have, such as Range Check, ends up like this. Tick what it should check, or delete the trigger."),
      T("nothing is ticked in trigger <#> (Conditions), so it is always active"), T("nothing is ticked in triggers <#> (Conditions), so they are always active"))
  end

  -- The text for the Display tab is Engine.CrowdControlNote's; here only its level and its reason for the list.
  KIND["Crowd Controlled"] = function(t, i, data, add)
    if t.use_controlType then
      add(t.use_inverse and "part" or "never", nil, T("'Specific Type' of its Crowd Controlled trigger cannot be checked; untick it"))
    elseif Reads(data, i, "Crowd Controlled", { "locType", "interruptSchool", "lockoutSchool", "spellName", "spellId", "name", "expirationTime", "duration" }) then
      add("part", nil, T("conditions on the kind, spell or time of a crowd control do not match: the game keeps them secret"))
    end
  end

  -- What custom code names once its comments and strings are cut away. It is read, never run, so it can tell what the code
  -- asks the game for, not whether it only shows it (which is allowed) or compares it and stops.
  local CODE = { "custom", "customDuration", "customName", "customIcon", "customTexture", "customStacks", "customVariables", "customOverlay1", "customOverlay2",
                 "customOverlay3", "customOverlay4", "customOverlay5", "customOverlay6", "customOverlay7" }
  local GUARDS = { "issecretvalue", "issecrettable", "hasanysecretvalues", "canaccessvalue", "canaccesstable", "canaccesssecrets", "scrubsecretvalues", "C_Secrets" }
  local AURAS = { "UnitAura", "UnitBuff", "UnitDebuff", "WA_GetUnitAura", "WA_GetUnitBuff", "WA_GetUnitDebuff", "ForEachAura", "FindAura", "FindAuraByName",
                  "GetPlayerAuraBySpellID", "GetUnitAuraBySpellID", "GetAuraDataByIndex", "GetAuraDataBySlot", "GetAuraDataBySpellName", "GetAuraDataByAuraInstanceID",
                  "GetBuffDataByIndex", "GetDebuffDataByIndex", "GetAuraSlots", "GetUnitAuras", "GetUnitAuraInstanceIDs" }
  local COOLDOWNS = { "GetSpellCooldown", "GetSpellCharges", "GetSpellCount", "GetSpellCastCount", "GetActionCooldown", "GetActionCharges",
                      "GetSpellBookItemCooldown", "GetSpellBookItemCharges" }
  local STATS = { "UnitStat", "UnitAttackPower", "UnitRangedAttackPower", "UnitAttackSpeed", "UnitDamage", "UnitRangedDamage", "UnitArmor",
                  "UnitDefenseSkill", "UnitSpellHaste", "GetMeleeHaste", "GetRangedHaste", "GetHaste", "GetCritChance", "GetRangedCritChance",
                  "GetSpellCritChance", "GetHitModifier", "GetRangedHitModifier", "GetSpellHitModifier", "GetExpertise", "GetDodgeChance",
                  "GetParryChance", "GetBlockChance", "GetSpellBonusDamage", "GetSpellBonusHealing", "GetManaRegen", "GetPowerRegen",
                  "GetCombatRating", "GetCombatRatingBonus" }
  local function Words(code)
    code = code:gsub("%-%-%[(=*)%[.-%]%1%]", " "):gsub("%-%-[^\n]*", " "):gsub("%[(=*)%[.-%]%1%]", " ")
    code = code:gsub("\\.", ""):gsub('"[^"\n]*"', " "):gsub("'[^'\n]*'", " ")
    local out = {}
    for w in code:gmatch("[%a_][%w_]*") do out[w] = true end
    return out, code
  end
  local function Any(words, list)
    for _, w in ipairs(list) do if words[w] then return true end end
    return false
  end
  -- What a custom trigger's code (raw; who: its name in the sentence) asks the game for that it keeps secret. Answers whether there was
  -- something to say, or the code looks out for secret values itself; and whether it names aura_env.
  local function ReadCode(raw, who, t, data, add, r)
    local calm = Engine.OnlyOutOfCombat(data)
    local words, code = Words(raw)
    if Any(words, GUARDS) then r.checksSecrets = true return true end
    local said = false
    if Any(words, AURAS) and not calm then
      said = true
      -- code that asks whether you are in combat may well leave them alone there
      add("part", (Any(words, { "UnitAffectingCombat", "InCombatLockdown" })
        and T("%s looks for buffs or debuffs, which the game hides from addons in combat: if it looks there, it finds none, or stops with an error. Use an Aura trigger, which the game draws.")
        or T("%s looks for buffs or debuffs, which the game hides from addons in combat: there it finds none, or stops with an error. Use an Aura trigger, which the game draws.")):format(who),
        T("its custom code looks for buffs or debuffs, which the game hides from addons in combat"))
    end
    local ask = C_Secrets and C_Secrets.GetPowerTypeSecrecy
    local always, combat = {}, {}
    if Any(words, { "UnitHealth", "UnitHealthPercent", "UnitHealthMissing", "UnitPercentHealthFromGUID" }) then always[#always + 1] = T("health") end
    if Any(words, { "UnitGetTotalAbsorbs", "UnitGetTotalHealAbsorbs" }) then always[#always + 1] = T("absorbs") end
    -- resources: which one the code asks for stands in its second argument, when it is written out
    local combo, main = words.GetComboPoints, words.UnitPowerPercent or words.UnitPowerMissing
    for args in code:gmatch("UnitPower%s*(%b())") do
      local second = args:match("^%([^,]*,%s*([^,%)]+)")
      if second and (second:find("ComboPoints") or second:match("^%s*4%s*$")) then combo = true else main = true end
    end
    if main and NeverHides(ask, 0) ~= true then always[#always + 1] = T("resources such as mana") end
    if combo and NeverHides(ask, 4) == false then always[#always + 1] = T("combo points") end
    if Any(words, { "UnitCastingInfo", "UnitChannelInfo", "UnitCastingDuration", "UnitChannelDuration" }) then
      -- only where the code or its events name another unit than you and your pet
      for u in (raw .. " " .. tostring(t.events or "")):gmatch("[%a]+%d*") do
        local base = u:lower():gsub("%d+$", "")
        if base == "target" or base == "focus" or base == "nameplate" or base == "boss" or base == "party" or base == "raid" or base == "mouseover" then
          always[#always + 1] = T("the casts of others")
          break
        end
      end
    end
    if Any(words, { "GetActiveLossOfControlData", "GetActiveLossOfControlDataByUnit" }) then always[#always + 1] = T("crowd control") end
    if not calm and Any(words, COOLDOWNS) then combat[#combat + 1] = T("spell cooldowns") end
    if not calm and Any(words, { "GetTotemInfo", "GetTotemTimeLeft" }) then combat[#combat + 1] = T("totems") end
    if not calm and Any(words, STATS) then combat[#combat + 1] = T("your stats") end
    if not calm and words.GetUnitSpeed then combat[#combat + 1] = T("movement speed") end
    if #always + #combat > 0 then
      said = true
      local what = table.concat(always, ", ")
      if #combat > 0 then what = what .. (#always > 0 and "; " or "") .. T("in combat %s"):format(table.concat(combat, ", ")) end
      add("part", T("%s reads what the game keeps secret from addons (%s). Code may show such a value, but it stops with an error when it compares it or calculates with it."):format(who, what),
        T("its custom code reads what the game keeps secret (%s)"):format(what))
    end
    return said, words.aura_env
  end
  local function CustomNotes(tr, t, data, add, r)
    local parts = {}
    for _, k in ipairs(CODE) do if type(t[k]) == "string" then parts[#parts + 1] = t[k] end end
    if type(tr.untrigger) == "table" and type(tr.untrigger.custom) == "string" then parts[#parts + 1] = tr.untrigger.custom end
    -- its events (GenericTrigger.Add): nothing registers the combat log's any more. A status or state trigger is also asked as
    -- it loads, one of the Event kind only by its events.
    if not (t.check == "update" and (t.custom_type == "status" or t.custom_type == "stateupdate")) then
      local log, others
      for ev in tostring(t.events or ""):gmatch("[^,%s]+") do
        local head = (ev:match("^[^:]+") or ""):upper()
        if head == "CLEU" or head:find("^COMBAT_LOG_EVENT") then log = log or ev else others = true end
      end
      if log then
        add(not others and t.custom_type == "event" and "never" or "part",
          T("it waits for the combat log (%s), which the game no longer lets addons read, so that event never comes. For your own casts, UNIT_SPELLCAST_SUCCEEDED:player still does."):format(Bare(log):sub(1, 60)),
          T("its custom trigger waits for the combat log, which addons can no longer read"))
      end
    end
    local said, env = ReadCode(table.concat(parts, "\n"), T("the code"), t, data, add, r)
    if said or not env then return end
    -- what its triggers call is often set up in On Init (aura_env.low = function ...), which then counts as their code
    local init, set = type(data.actions) == "table" and type(data.actions.init) == "table" and data.actions.init or {}, {}
    if init.do_custom and type(init.custom) == "string" then set[1] = init.custom end
    if init.do_custom_load and type(init.customOnLoad) == "string" then set[#set + 1] = init.customOnLoad end
    if #set > 0 then ReadCode(table.concat(set, "\n"), T("the code in 'On Init'"), t, data, add, r) end
  end

  -- A trigger that is meant to be active all the time: a cooldown with 'Show: Always' and no filter, 'Always active trigger', or an
  -- Aura trigger with 'Show On: Always'.
  local STEADY = { ["Cooldown Progress (Spell)"] = true, ["Cooldown Progress (Item)"] = true, ["Cooldown Progress (Equipment Slot)"] = true }
  local function Steady(t)
    if type(t) ~= "table" then return false end
    if t.type == "aura2" then return t.matchesShowOn == "showAlways" and not Engine.IsGroupTrigger(t) end
    if STEADY[t.event or ""] then
      return t.genericShowOn == "showAlways" and not Filters(t, t.event, { "remaining", "charges", "spellCount", "trackcharge" })
    end
    if t.type ~= "unit" or t.event ~= "Conditions" or not t.use_alwaystrue then return false end
    for _, a in ipairs((Proto("Conditions") or {}).args or {}) do
      if a.name and a.name ~= "alwaystrue" and Tested(t, "Conditions", a.name) then return false end
    end
    return true
  end

  -- Looks at every trigger of a display that is not an Aura trigger; nil when there is none.
  --   r.notes   { { level =, trigs = { 1, 2 }, name = "Power", text = the sentence, short = the same for the list }, ... }, worst
  --             first; the same sentence of several triggers of one kind stands once. text is nil where another note of the
  --             Display tab says it (Engine.CrowdControlNote).
  --   r.level   trigger number -> its level (above)
  --   r.code    custom triggers in none of which something secret is found; r.checksSecrets: their code looks out for secret
  --             values itself
  --   r.addon   a trigger that shows what another addon sends; r.unknown: { the kinds or options nobody can vouch for }
  --   r.lost    trigger number -> true where it is active all the time only because an import lost its kind
  --   r.calm    trigger number -> true where it is never active in a fight, on purpose (Engine.CalmTrigger)
  --   r.few     the display's first line where its level is "few"
  function Engine.TriggerNotes(data)
    local trs = type(data) == "table" and type(data.triggers) == "table" and data.triggers or {}
    local r, found = { notes = {}, level = {} }, {}
    local kinds, calm, steady = Engine.TRIGGER_KINDS, Engine.OnlyOutOfCombat(data), false
    -- 'Any Triggers' with one that is meant to be active all the time: the display is to be there anyway, so one that is active when
    -- it should not be costs it only what is read from that trigger
    for _, tr in ipairs(trs.disjunctive == "any" and #trs > 1 and trs or {}) do
      steady = steady or type(tr) == "table" and Steady(tr.trigger) or false
    end
    for i, tr in ipairs(trs) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type ~= "aura2" then
        local event, kind, name, level = t.event, t.type, nil, "works"
        local state = {}
        -- short, shorts: the same for the list, for one trigger and for several ('<#>' stands for their numbers)
        local function add(l, text, short, shorts)
          if l == "always" and steady then l = "part" elseif l == "shown" then l = "always" end      -- (shown: Weight)
          if RANK[l] < RANK[level] then level = l end
          found[#found + 1] = { level = l, trigs = { i }, name = name, text = text, short = short, shorts = shorts, at = #found }
        end
        local types = Private.category_event_prototype
        local proto = Proto(event)
        name = proto and Bare(proto.name or event) or Bare(event or kind or "?")
        if kind == "custom" then
          name, level = T("Custom"), "code"
          CustomNotes(tr, t, data, add, state)
          if state.checksSecrets then r.checksSecrets = true end
        elseif kind == "combatlog" then
          name = T("Combat Log")
          add("never", T("it is never active: the game no longer lets addons read the combat log. Use 'Spell Cast Succeeded' (Caster Unit 'Player') for your own casts, 'Spell Usable' for abilities such as Overpower or Revenge, and an Aura trigger for buffs and debuffs."),
            T("its Combat Log trigger is never active: addons can no longer read the combat log"))
        elseif kind == "aura" then
          name = T("old Aura trigger")
          add("never", T("it is never active: WeakAuras dropped this kind of trigger long ago. Set its Type to 'Aura' and pick the spell again."),
            T("trigger <#> is an old Aura trigger; set its Type to 'Aura'"), T("triggers <#> are old Aura triggers; set their Type to 'Aura'"))
        elseif type(types) == "table" and next(types) and not types[kind or ""] and not (Private.triggerTypes or {})[kind or ""] then
          add("never", T("it is never active: EverAuras has no such trigger. Pick another Type on the Trigger tab."),
            T("trigger <#> is of a kind EverAuras does not have (%s)"):format(name:sub(1, 40)), T("triggers <#> are of a kind EverAuras does not have (%s)"):format(name:sub(1, 40)))
        elseif KIND[event or ""] then
          if not (calm and FIGHT[event]) then KIND[event](t, i, data, add, state) end
        elseif type(types) == "table" and type(types.addons) == "table" and types.addons[event or ""] then
          r.addon, level = true, "unknown"
        elseif not proto and Proto("Conditions") and type(event) == "string" then
          -- WeakAuras makes an empty Conditions trigger of it as it adds the display (GenericTrigger.Add)
          name = T("Conditions")
          KIND["Conditions"]({}, i, data, add, state, event, t)
        elseif not kinds.PLAIN[event or ""] then
          state.doubt = name
        elseif Tested(t, event, "showgcd") and not calm then
          -- an item's own cooldown is readable, the global one over it is not (a spell's comes with its duration object)
          add("part", T("in combat the game keeps the time of the global cooldown secret from addons, so %s shows nothing there."):format(Label(event, "showgcd")),
            T("in combat it cannot show the global cooldown of an item"))
        end
        if state.doubt and level == "works" then
          level = "unknown"
          r.unknown = r.unknown or {}
          local there = false
          for _, n in ipairs(r.unknown) do there = there or n == state.doubt end
          if not there then r.unknown[#r.unknown + 1] = state.doubt end
        end
        if state.lost and level == "always" then r.lost = r.lost or {}; r.lost[i] = true end
        if Engine.CalmTrigger(t) then r.calm = r.calm or {}; r.calm[i] = true end
        if level == "few" then
          -- (two with different exceptions: their notes say which)
          r.few = (r.few == nil or r.few == state.few) and state.few or T("|cffff4444This display shows only in a few exceptions.|r")
        end
        if kind == "custom" then r.code = r.code ~= false and level == "code" end
        r.level[i] = level
      end
    end
    if next(r.level) == nil then return nil end
    -- one note for the same sentence of several triggers of a kind
    local by = {}
    for _, n in ipairs(found) do
      local key = n.level .. "\n" .. n.name .. "\n" .. (n.text or n.short)
      local first = by[key]
      if first then
        if first.trigs[#first.trigs] ~= n.trigs[1] then first.trigs[#first.trigs + 1] = n.trigs[1] end
      else
        by[key] = n
        r.notes[#r.notes + 1] = n
      end
    end
    table.sort(r.notes, function(a, b)
      if RANK[a.level] ~= RANK[b.level] then return RANK[a.level] < RANK[b.level] end
      return a.at < b.at
    end)
    for _, n in ipairs(r.notes) do
      n.short = ((#n.trigs > 1 and n.shorts or n.short):gsub("<#>", (table.concat(n.trigs, ", "))))
      n.at, n.shorts = nil, nil
    end
    return r
  end

  -- trigger numbers in a row: "1, 2, 4", and "2 to 19" for four or more that follow each other
  local function Numbers(trigs)
    local out, i = {}, 1
    while i <= #trigs do
      local j = i
      while trigs[j + 1] == trigs[j] + 1 do j = j + 1 end
      if j - i >= 3 then out[#out + 1] = T("%d to %d"):format(trigs[i], trigs[j]) else
        for k = i, j do out[#out + 1] = tostring(trigs[k]) end
      end
      i = j + 1
    end
    return table.concat(out, ", ")
  end
  -- A note as a paragraph of the Display tab; nil for one whose sentence another note says.
  function Engine.TriggerNoteText(note)
    if type(note) ~= "table" or not note.text then return nil end
    return (#note.trigs == 1 and T("|cffff9933Trigger %s (%s):|r %s") or T("|cffff9933Triggers %s (%s):|r %s"))
      :format(Numbers(note.trigs), note.name, note.text)
  end

  -- A custom activation that only combines the triggers' own answers: WeakAuras runs it on plain yes and no.
  local LOGIC = { ["function"] = true, ["return"] = true, ["end"] = true, ["and"] = true, ["or"] = true, ["not"] = true, ["true"] = true, ["false"] = true,
                  ["if"] = true, ["then"] = true, ["else"] = true, ["elseif"] = true, ["nil"] = true }
  local function OnlyLogic(code)
    if type(code) ~= "string" then return false end
    local words = Words(code)
    local param = code:match("^%s*function%s*%(%s*([%a_][%w_]*)")
    if not words["function"] or not param then return false end
    for w in pairs(words) do
      if not LOGIC[w] and w ~= param then return false end
    end
    return true
  end

  -- The answers of such a code to every mix of its triggers (bit i - 1 of the key: trigger i is active); nil for any other code, and
  -- for more than 8 triggers. As it is plain logic on its one argument, it can be run here.
  local answers = {}
  function Engine.LogicAnswers(data)
    local trs = type(data.triggers) == "table" and data.triggers or {}
    local n, code = #trs, trs.customTriggerLogic
    if trs.disjunctive ~= "custom" or n > 8 or type(code) ~= "string" then return nil end
    local key = n .. "\n" .. code
    if answers[key] == nil then
      local load = OnlyLogic(code) and loadstring("return " .. code)
      local ok, f = pcall(load or error)
      local says = ok and type(f) == "function" and {} or false
      for mask = 0, says and 2 ^ n - 1 or -1 do
        local on = {}
        for i = 1, n do on[i] = math.floor(mask / 2 ^ (i - 1)) % 2 == 1 end
        local okC, yes = pcall(f, on)
        says[mask] = okC and yes and true or false
      end
      answers[key] = says
    end
    return answers[key] or nil
  end
  -- whether it can say yes while the triggers of dead (number -> true) are not active
  local function CanSay(says, n, dead)
    for mask = 0, 2 ^ n - 1 do
      local alive = says[mask]
      for i = 1, n do alive = alive and not (dead[i] and math.floor(mask / 2 ^ (i - 1)) % 2 == 1) end
      if alive then return true end
    end
    return false
  end
  -- What such a code makes of triggers that cannot become active: "never", "few" or "combat" where the display needs one of them to
  -- show, else nil; nil too for a code that never says yes, and for a display that is there only out of combat anyway.
  local function LogicOutcome(data, r)
    local says, n = Engine.LogicAnswers(data), #data.triggers
    if not says then return nil end
    local none, never, few, calm, fight = {}, {}, {}, {}, {}
    for i, l in pairs(r.level) do
      never[i] = l == "never" or nil
      few[i] = never[i] or l == "few" or nil
      calm[i] = few[i] or r.calm and r.calm[i] or nil
      fight[i] = calm[i] or l == "combat" or nil
    end
    if not CanSay(says, n, none) then return nil end
    if not CanSay(says, n, never) then return "never" end
    if not CanSay(says, n, few) then return "few" end
    return CanSay(says, n, calm) and not CanSay(says, n, fight) and "combat" or nil
  end
  -- Whether such a code still shows a display in a fight where WeakAuras finds none of its auras, and shows it then as it should: so
  -- does one that leaves the Aura triggers to the conditions ('return t[1]'), or one with an 'or'. Not where none of the other triggers
  -- can let it show there, nor where an aura is what hides it ('not t[2]'): that one shows although the aura may be there.
  function Engine.ShowsWithout(data, r)
    local says, n = Engine.LogicAnswers(data), #data.triggers
    if not says then return false end
    local dead, aura = {}, {}
    for i, tr in ipairs(data.triggers) do
      local t, l = type(tr) == "table" and tr.trigger, type(r) == "table" and r.level[i]
      aura[i] = type(t) == "table" and t.type == "aura2" and 2 ^ (i - 1) or 0
      dead[i] = aura[i] > 0 or l == "never" or l == "few" or l == "combat" or Engine.CalmTrigger(t)
    end
    for mask = 0, 2 ^ n - 1 do
      local blind = mask
      for i = 1, n do if aura[i] > 0 and math.floor(mask / aura[i]) % 2 == 1 then blind = blind - aura[i] end end
      if says[blind] and not says[mask] then return false end
    end
    return CanSay(says, n, dead)
  end

  -- What the triggers' levels mean for the display, by 'Required for Activation'. Aura triggers beside them are not in r.
  function Engine.TriggerOutcome(data, r)
    if type(r) ~= "table" or type(r.level) ~= "table" then return nil end
    local trs = type(data) == "table" and type(data.triggers) == "table" and data.triggers or {}
    local n, count, worst = 0, {}, "works"
    for _, level in pairs(r.level) do
      n, count[level] = n + 1, (count[level] or 0) + 1
      if RANK[level] < RANK[worst] then worst = level end
    end
    local never, few, combat, always, part = count.never or 0, count.few or 0, count.combat or 0, count.always or 0, count.part or 0
    local how = trs.disjunctive or "all"
    if how == "custom" then
      local dead = never + few + combat > 0 and LogicOutcome(data, r)
      if dead then return dead end
      if never + few + combat + always + part > 0 then return "part" end
      if worst == "works" and not OnlyLogic(trs.customTriggerLogic) then return "code" end
      return worst
    elseif how == "any" then
      local dead, calm = never + few + combat, 0
      for i in pairs(r.calm or {}) do calm = calm + (r.level[i] == "works" and 1 or 0) end
      if never == n then return "never" end
      if never + few == n then return "few" end
      if dead > 0 and dead + calm == n then return "combat" end          -- (one that is there only out of combat is no help in a fight)
      if always > 0 then return "always" end
      return dead + part > 0 and "part" or worst
    end
    return worst
  end

  -- What a display's triggers that are no Aura triggers can still say no to, for what the game draws without asking them: the copies on
  -- the members' unit frames, and a row sorted by the time left. nil: nothing, they are active all the time (Steady); "calm": only to
  -- being there out of combat ('In Combat'), so nothing is wrong in a fight; "fight": to something in a fight as well. For "calm" also
  -- the option's name, which the Load tab has as well. r: the answer of Engine.TriggerNotes (one that an import lost checks nothing any
  -- more, but it was there to).
  function Engine.HeldBack(data, r)
    local held, option
    for i, tr in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type ~= "aura2" and not Steady(t) then
        local one = "fight"
        if t.type == "unit" and t.event == "Conditions" and not (r and r.lost and r.lost[i]) then
          one = nil
          for _, a in ipairs((Proto("Conditions") or {}).args or {}) do
            local on = a.name and t["use_" .. a.name]
            if on ~= nil and Tested(t, "Conditions", a.name) and not (on and a.name == "alwaystrue") then
              one = (on and (a.name == "incombat" or a.name == "secret_state") and one ~= "fight") and "calm" or "fight"
              option = option or Label("Conditions", a.name)
            end
          end
        end
        held = (one == "fight" or held == nil) and one or held
      end
    end
    return held, held == "calm" and option or nil
  end

  -- Whether a Dynamic Group's row sorted by the time left can show a display's aura although its other triggers say no. The row is
  -- there while any child of the group may show, so it goes by them only where every other child needs the same ones too. ids: the row's.
  local function Flat(v, depth)
    if type(v) ~= "table" or depth > 8 then return tostring(v) end
    local out = {}
    for k, x in pairs(v) do out[#out + 1] = tostring(k) .. "=" .. Flat(x, depth + 1) end
    table.sort(out)
    return "{" .. table.concat(out, ",") .. "}"
  end
  -- a trigger as one text, nil for one that is active all the time; of a Conditions trigger only what it checks, as settings of the kind
  -- it was before may be left in it
  local function Checks(tr)
    local t, out = tr.trigger, {}
    if Steady(t) then return nil end
    if t.type ~= "unit" or t.event ~= "Conditions" then return Flat(tr, 0) end
    for _, a in ipairs((Proto("Conditions") or {}).args or {}) do
      local on = a.name and t["use_" .. a.name]
      if on ~= nil and Tested(t, "Conditions", a.name) and not (on and a.name == "alwaystrue") then out[a.name] = { on, t[a.name] } end
    end
    return next(out) and "Conditions" .. Flat(out, 0) or nil
  end
  local function Others(data)
    local set = {}
    for _, tr in ipairs(type(data) == "table" and type(data.triggers) == "table" and data.triggers or {}) do
      local t = type(tr) == "table" and tr.trigger
      local checks = type(t) == "table" and t.type ~= "aura2" and Checks(tr)
      if checks then set[checks] = true end
    end
    return set
  end
  function Engine.RowIgnores(data, ids)
    local mine, there, free = Others(data), false, false
    for _, id in ipairs(ids or {}) do
      if id == data.id then
        there = true                                             -- (one that is not loaded has no place in it)
      elseif not free then
        local theirs = Others(WA.GetData(id))
        for k in pairs(mine) do free = free or not theirs[k] end
      end
    end
    return there and free
  end

  -- A display without an Aura trigger, what stands around the notes of Engine.TriggerNotes: the first paragraph, and the last
  -- one (nil when there is none). outcome: Engine.TriggerOutcome's, or worse by what only the caller knows.
  local FAILS = {
    never = "|cffff4444This display does not show.|r",
    few = "|cffff4444This display shows only in a few exceptions.|r",
    combat = "|cffff4444This display does not show in combat.|r",
    always = "|cffff4444This display also shows when it should not.|r",
  }
  -- The first line of a display that its triggers make blind, by its level; nil for any other level.
  function Engine.FirstLine(level, r)
    return level == "few" and type(r) == "table" and r.few or FAILS[level or ""] and T(FAILS[level]) or nil
  end
  -- What there is to say of triggers that nobody can judge on a display that is never there in a fight (the game hides less out of one):
  -- an array. code: the name of their code, where a custom trigger has some.
  function Engine.CalmWords(r, code)
    local out = {}
    if code and not r.checksSecrets then
      out[1] = T("EverAuras finds nothing in %s that the game also keeps secret out of combat (health, resources, the casts of others)."):format(code)
    end
    if type(r.unknown) == "table" then out[#out + 1] = T("EverAuras cannot tell whether %s works."):format(table.concat(r.unknown, T(" or "))) end
    return out
  end
  function Engine.NoAuraText(data, r, outcome)
    r = r or Engine.TriggerNotes(data)
    outcome = outcome or Engine.TriggerOutcome(data, r)
    local first = Engine.FirstLine(outcome, r)
    if first then return first, T("It has no Aura trigger, so the engine has nothing to take over.") end
    local parts = { T("|cff33ff99Nothing to take over:|r this display has no Aura trigger, and the engine only draws auras.") }
    -- the note on Crowd Controlled (Engine.CrowdControlNote) says itself what such a trigger does
    if outcome == "works" and Engine.CrowdControlNote(data) then return parts[1] end
    r = r or {}
    if outcome and Engine.OnlyOutOfCombat(data) then                     -- never there in a fight: nothing is said about one
      parts[2] = T("This display is only there out of combat.")
      for _, s in ipairs(Engine.CalmWords(r, (r.code or outcome == "code") and T("the code of its triggers"))) do parts[#parts + 1] = s end
      return table.concat(parts, " ")
    end
    if outcome == "works" then
      parts[2] = #data.triggers == 1 and T("Its trigger works in combat too.") or T("Its triggers work in combat too.")
      return table.concat(parts, " ")
    end
    if r.code or outcome == "code" then
      parts[#parts + 1] = r.checksSecrets and T("Its custom code checks for secret values itself; what it shows in combat is up to that code.")
        or T("Its custom code decides what works in combat. EverAuras finds nothing in the code of its triggers that the game is known to keep secret (health, resources, buffs and debuffs, the casts of others, cooldowns, totems, your stats).")
    end
    if r.addon then parts[#parts + 1] = T("It shows what another addon sends, so that addon decides what works in combat.") end
    if r.unknown then
      parts[#parts + 1] = T("EverAuras cannot tell whether %s works in combat: look at the display in a fight."):format(table.concat(r.unknown, T(" or ")))
    end
    return table.concat(parts, " ")
  end
end

-- The texts WeakAuras' Fetch options add (BuffTrigger2.lua GetAdditionalProperties 3390-3419, named as in the options,
-- M33kAurasOptions BuffTrigger2.lua 762-872), each where WeakAuras applies it (BuffTrigger.Add 3232-3234 and 3251, where
-- Party and Raid count as "group"). Two of them WeakAuras fills itself (lost = true): the affected names
-- (FormatAffectedUnaffected, 1510) and the role (roleForTriggerInfo, 1556). On an engine-driven display those read
-- nothing: the trigger side clears fetchRole (Engine.PrepareTriggerInfo) and WeakAuras' delegated state
-- (UpdateDelegatedState) carries no role or affected names, so each such text reads "" (M33kAuras.lua ValueForSymbol,
-- 5473), also out of combat; with the engine off for the display, WeakAuras fills them again. The other two give nothing
-- on Forever, engine or not: WeakAuras reads aura tooltips only on Retail clients (M33kAuras.lua
-- GetAuraInstanceTooltipInfo 4455: IsRetail, BuildInfo >= 120000, and Forever's is 16001; every match carries an
-- auraInstanceID, BuffTrigger2.lua 1826 and 1915, so UpdateToolTipDataInMatchData, 429, takes that path), so the tooltip
-- texts stay empty, the conditions on its values (GetTriggerConditions 3611-3628) never match (Conditions.lua 322 needs
-- a value) and Tooltip Pattern Match / Tooltip Value let no aura pass (createScanFunc 2901-2934: 'not matchData.tooltip'
-- returns false); the raid mark lookup (markForTriggerInfo, 1565-1572) is commented out upstream.
Engine.FETCH_TEXTS = {
  { key = "fetchTooltip", option = "Fetch Tooltip Information", texts = "%tooltip, %tooltip1 to %tooltip4",
    applies = function(t) return t.unit ~= "multi" and not (not Engine.IsGroupTrigger(t) and t.matchesShowOn == "showOnMissing") end },
  { key = "useAffected", option = "Fetch Affected/Unaffected Names and Units", texts = "%affected, %unaffected", lost = true,
    applies = function(t) return t.unit == "group" or t.unit == "party" or t.unit == "raid" end },
  { key = "fetchRole", option = "Fetch Role Information", texts = "%role, %roleIcon", lost = true,
    applies = function(t) return t.unit ~= "multi" end },
  { key = "fetchRaidMark", option = "Fetch Raid Mark Information", texts = "%raidMark",
    applies = function(t) return t.unit ~= "multi" end },
}

-- The Display tab's notes on a display's Fetch options, over all its Aura triggers (Engine.PrepareTriggerInfo delegates
-- every one of them on an engine-driven display); nil when none is ticked where WeakAuras applies it. engine: whether the
-- engine draws the display. Only then are the role and the affected names lost, and the way back is the engine's box;
-- the tooltip and the raid mark give nothing either way (Engine.FETCH_TEXTS).
function Engine.FetchNote(data, engine)
  local on, filters = {}, false
  for _, tr in ipairs(type(data) == "table" and type(data.triggers) == "table" and data.triggers or {}) do
    local t = type(tr) == "table" and tr.trigger
    if type(t) == "table" and t.type == "aura2" then
      for _, f in ipairs(Engine.FETCH_TEXTS) do
        if t[f.key] and f.applies(t) then on[f.key] = true end
      end
      local cmc = Engine.CanHaveMatchCheck(t)
      if Engine.OPTION_APPLIES.use_tooltip(t, cmc) or Engine.OPTION_APPLIES.use_tooltipValue(t, cmc) then filters = true end
    end
  end
  local out, lost = {}, {}
  for _, f in ipairs(Engine.FETCH_TEXTS) do
    if engine and f.lost and on[f.key] then lost[#lost + 1] = ("'%s' (%s)"):format(T(f.option), f.texts) end
  end
  if #lost > 0 then
    -- a child the game packs or sorts: every child of the row must be engine-driven (Dyn.PackPlan, Dyn.SortPlan)
    out[#out + 1] = (#lost > 1 and T("|cffff9933Note:|r while the game draws this display, %s give nothing: those texts stay empty, also out of combat. To keep them, untick 'Let the game engine draw this aura'; WeakAuras then draws the display itself, blind to most auras in combat%s.")
      or T("|cffff9933Note:|r while the game draws this display, %s gives nothing: those texts stay empty, also out of combat. To keep them, untick 'Let the game engine draw this aura'; WeakAuras then draws the display itself, blind to most auras in combat%s.")
      ):format(table.concat(lost, T(" and ")),
              Engine.InDynRow(data) and T(", and the game no longer packs or sorts its Dynamic Group") or "")
  end
  if on.fetchTooltip then
    out[#out + 1] = filters
      and T("|cffff9933Note:|r 'Fetch Tooltip Information' gives nothing on WoW: Forever, with or without the engine, as WeakAuras reads aura tooltips only on Retail. %tooltip and %tooltip1 to %tooltip4 stay empty in your texts, conditions on the tooltip's values never match, and no aura passes 'Tooltip Pattern Match' or 'Tooltip Value'.")
      or T("|cffff9933Note:|r 'Fetch Tooltip Information' gives nothing on WoW: Forever, with or without the engine, as WeakAuras reads aura tooltips only on Retail. %tooltip and %tooltip1 to %tooltip4 stay empty in your texts, and conditions on the tooltip's values never match.")
  end
  if on.fetchRaidMark then
    out[#out + 1] = T("|cffff9933Note:|r 'Fetch Raid Mark Information' gives nothing, with or without the engine, as the game never tells addons a unit's raid mark: %raidMark stays empty in your texts.")
  end
  return #out > 0 and table.concat(out, "\n\n") or nil
end

---------------------------------------------------------------------------- what conditions do on a display the game draws
-- The Display tab's notes on a display the engine draws: what its conditions do there (Engine.ConditionNotes) and which of
-- its settings the engine does not use (Engine.SettingNotes). A note: { text = the paragraph, short = the same for one line
-- in chat, part = true where something the display would show in combat is not seen }. They read saved data only, so they
-- answer in combat, with the options shut and for a display that is not loaded.
do
  -- the checks WeakAuras offers on an Aura trigger (GetTriggerConditions in BuffTrigger2.lua and M33kAuras.lua), by the names
  -- the Conditions tab gives them
  local CHECKS = {
    show = "Active", activationTime = "Since Active", buffed = "Aura(s) Found", name = "Name", matchCount = "Total Match Count",
    unitCount = "Affected Unit Count", maxUnitCount = "Total Unit Count", stacks = "Stacks", expirationTime = "Remaining Duration",
    duration = "Total Duration", spellId = "Spell Id", debuffClass = "Debuff Type", matchCountPerUnit = "Match Count per Unit",
    totalStacks = "Total Stacks", unitCaster = "Caster Unit", nameCaster = "Casters Name/Realm", initialTime = "Since Apply",
    refreshTime = "Since Apply/Refresh", stackGainTime = "Since Stack Gain", stackLostTime = "Since Stack Lost",
    tooltip1 = "Tooltip Value 1", tooltip2 = "Tooltip Value 2", tooltip3 = "Tooltip Value 3", tooltip4 = "Tooltip Value 4",
  }
  local WORDS = { debuffClass = true, unitCaster = true, nameCaster = true }   -- compared with words, the others with a number
  -- what WeakAuras' state of an Aura trigger the game draws says, whatever the aura does (UpdateDelegatedState in
  -- engine_hunks.py): shown, not found, 0 matches, 1 unit of 1, the trigger's own spell by name, and no more of the aura
  local CONSTANT = { matchCount = 0, unitCount = 1, maxUnitCount = 1 }
  local COMPARE = {
    ["=="] = function(a, b) return a == b end, ["~="] = function(a, b) return a ~= b end,
    [">"] = function(a, b) return a > b end, ["<"] = function(a, b) return a < b end,
    [">="] = function(a, b) return a >= b end, ["<="] = function(a, b) return a <= b end,
  }
  Engine.COMPARE = COMPARE

  local function Trigger(data, i)
    local tr = type(data) == "table" and type(data.triggers) == "table" and data.triggers[i]
    return type(tr) == "table" and type(tr.trigger) == "table" and tr.trigger or nil
  end

  -- how many spells an Aura trigger names (0: any aura counts)
  local function Spells(t)
    local n = 0
    for _, v in ipairs(t.useName and type(t.auranames) == "table" and t.auranames or {}) do if Trim(v) ~= "" then n = n + 1 end end
    for _, v in ipairs(t.useExactSpellId and type(t.auraspellids) == "table" and t.auraspellids or {}) do
      if tonumber(v) then n = n + 1 end
    end
    return n
  end

  -- how many Aura triggers of a display can show it each on its own (1 with 'All Triggers'), and whether WeakAuras finds
  -- every one of them active whenever it shows the display: they watch one unit, so only 'Show If Unit Does Not Exist' on
  -- some of them makes a difference
  local function AuraTriggers(data)
    local trs = type(data) == "table" and type(data.triggers) == "table" and data.triggers or {}
    local n, first, agree = 0, nil, true
    for _, tr in ipairs(trs) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type == "aura2" then
        n = n + 1
        if n == 1 then first = t.unitExists and true or false elseif (t.unitExists and true or false) ~= first then agree = false end
      end
    end
    if (trs.disjunctive or "all") == "all" then return math.min(n, 1), true end
    return n, agree
  end

  -- the name in that state: the first of the trigger's spells the game knows (BuffTrigger2.lua GetNameAndIconSimple); false
  -- for a trigger that names none, nil when it cannot be told now
  function Engine.StateName(data, i)
    local t = Trigger(data, i)
    if not t then return nil end
    if Spells(t) == 0 then return false end
    local sys = type(Private.triggerTypes) == "table" and Private.triggerTypes.aura2
    local ok, name = pcall(type(sys) == "table" and sys.GetNameAndIconSimple or nil, data, i)
    if not ok then return nil end
    if issecretvalue(name) then return "" end
    return type(name) == "string" and name or nil
  end

  -- 'Aura(s) Found' is offered on Show On: Always and on a group trigger's clones per member (BuffTrigger2.lua
  -- GetTriggerConditions); a check on it left over on another trigger finds nothing, in WeakAuras either
  local function OffersFound(t)
    if Engine.IsGroupTrigger(t) then return (t.showClones and t.unit ~= "multi" and t.combinePerUnit) and true or false end
    return t.matchesShowOn == "showAlways"
  end

  -- What a check on Aura trigger ch.trigger finds on a display the game draws: "always", "never", or "may" where it can
  -- change; nil where WeakAuras builds no test of it (half set up, or a check this trigger does not have; Conditions.lua
  -- CreateTestForCondition). 'Since Active' counts from when WeakAuras shows the display, so it does come true.
  -- absent: that state has the end a missing aura has, which never comes (plan.sides.timed)
  function Engine.AuraCheck(data, ch, absent)
    local v, val, t = ch.variable, ch.value, Trigger(data, ch.trigger)
    if not CHECKS[v] or val == nil or val == false then return nil end
    local function is(on) return on and "always" or "never" end
    if v == "show" then
      if not (t and select(2, AuraTriggers(data))) then return "may" end
      return is(val == 1)
    elseif v == "buffed" then
      if not t then return "may" end
      if not OffersFound(t) then return nil end
      return is(val ~= 1)
    elseif v == "name" then
      local name = Engine.StateName(data, ch.trigger)
      if type(val) ~= "string" then return nil end
      if name == false then return "never" end
      if name == nil then return "may" end
      if ch.op == "==" then return is(name == val) end
      if ch.op == "find('%s')" then return is(name:find(val, 1, true) ~= nil) end
      if ch.op == "match('%s')" then
        local ok, hit = pcall(string.match, name, val)
        return is(ok and hit ~= nil)
      end
      return nil
    end
    if not (WORDS[v] or tonumber(val)) or not (ch.op or v == "nameCaster") then return nil end
    if v == "activationTime" then return "may" end
    if CONSTANT[v] then return COMPARE[ch.op] and is(COMPARE[ch.op](CONSTANT[v], tonumber(val))) or nil end
    if absent and v == "expirationTime" then return COMPARE[ch.op] and is(COMPARE[ch.op](math.huge, tonumber(val))) or nil end
    return "never"
  end

  -- When WeakAuras finds a condition's check true on a display the game draws: "always" while it shows the display, "never",
  -- or "may"; nil where it builds no test. All of / Any of go by the checks that have a test, as in WeakAuras; a list of
  -- checks left over on a single check (the options keep it) counts for nothing. aura: plan.auraTriggers.
  function Engine.CheckTrue(data, ch, aura)
    if type(ch) ~= "table" then return nil end
    if ch.variable == "AND" or ch.variable == "OR" then
      local decides, r = ch.variable == "AND" and "never" or "always", nil
      for _, sc in ipairs(type(ch.checks) == "table" and ch.checks or {}) do
        local s = Engine.CheckTrue(data, sc, aura)
        if s == decides then return s end
        if s then r = (r == nil or r == s) and s or "may" end
      end
      return r
    end
    if ch.trigger == nil or ch.variable == nil then return nil end
    if aura[ch.trigger] then return Engine.AuraCheck(data, ch, aura[ch.trigger] == "absent") end
    if ch.variable == "alwaystrue" then return "always" end
    if ch.value == nil or ch.value == false or (ch.variable == "customcheck" and ch.value == "") then return nil end
    return "may"
  end

  -- the changes of a condition that do something instead of changing the look (RegionPrototype.lua AddProperties), by the
  -- names the Conditions tab gives them
  Engine.COND_ACTIONS = { sound = "Sound", chat = "Chat Message", customcode = "Run Custom Code", glowexternal = "Glow External Element" }
  -- whether such a change is set up to do something
  local function Acts(p, v)
    if type(v) ~= "table" then return false end
    if p == "sound" then return v.sound_type ~= "Stop" and v.sound ~= nil and v.sound ~= "" end
    if p == "chat" then return (type(v.message) == "string" and v.message ~= "") or (type(v.custom) == "string" and v.custom ~= "") end
    if p == "customcode" then return type(v.custom) == "string" and v.custom ~= "" end
    return v.glow_action == "show"
  end

  -- a name out of WeakAuras' option lists as plain words: without icons and colour codes
  local function Bare(s)
    return Trim((tostring(s):gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|", "")))
  end
  -- a setting's name in those lists ("Color", { "Icon", "Color" }), or its key
  local function Words(p, key)
    local words = {}
    for _, v in ipairs(type(p.display) == "table" and p.display or { p.display }) do
      if type(v) == "string" then words[#words + 1] = Bare(v) end
    end
    return #words > 0 and table.concat(words, ": ") or key
  end
  -- What a condition changes as the Conditions tab names it ('Color', 'Text 2: Color'); nil for a setting this display does
  -- not have, which WeakAuras passes over too. Where WeakAuras cannot say, the setting's own key. By Private.GetProperties
  -- (Conditions.lua), asked once per display type, as it copies the whole list each time; a sub-element's from its type's own
  -- list, with its number among the sub-elements of its type.
  local names = {}
  function Engine.PropName(data, key)
    if type(key) ~= "string" then return nil end
    local i, sub = key:match("^sub%.(%d+)%.(.+)$")
    if i then
      local subs = type(data.subRegions) == "table" and data.subRegions or {}
      local s = subs[tonumber(i)]
      if type(s) ~= "table" then return nil end
      local kind = Private.subRegionTypes[s.type]
      if type(kind) ~= "table" or not kind.displayName then return key end
      local props = kind.properties
      if type(props) == "function" then local ok, r = pcall(props, data, s); props = ok and r end
      if type(props) ~= "table" or type(props[sub]) ~= "table" then return nil end
      local n = 0
      for k = 1, tonumber(i) do if type(subs[k]) == "table" and subs[k].type == s.type then n = n + 1 end end
      return ("%s %d: %s"):format(Bare(kind.displayName), n, Words(props[sub], sub))
    end
    local list = names[data.regionType]
    if not list then
      local ok, props = pcall(function() return Private.GetProperties(data) end)
      if not ok or type(props) ~= "table" then return key end
      list = {}
      for k, p in pairs(props) do if type(p) == "table" and not tostring(k):find("^sub%.") then list[k] = Words(p, k) end end
      names[data.regionType or ""] = list
    end
    return list[key]
  end
  -- a condition's change of the look by that name; nil for an action, and for a setting the display does not have
  function Engine.LookName(data, chg)
    local p = type(chg) == "table" and chg.property
    if type(p) ~= "string" or Engine.COND_ACTIONS[p] then return nil end
    return Engine.PropName(data, p)
  end

  -- "'a'", "'a' and 'b'", "'a', 'b' and 'c'"
  local function Join(list, last)
    if #list < 2 then return list[1] or "" end
    return table.concat(list, ", ", 1, #list - 1) .. (last or T(" and ")) .. list[#list]
  end
  local function Add(list, name)
    local s = "'" .. name .. "'"
    for _, v in ipairs(list) do if v == s then return end end
    list[#list + 1] = s
  end
  local function Same(a, b)
    if type(a) == "table" and type(b) == "table" then
      for i = 1, 4 do if a[i] ~= b[i] then return false end end
      return true
    end
    return (a or false) == (b or false)
  end
  Engine.Same = Same

  -- Where the game draws a display: "own" (its own place), "row" (a place per group member in a Dynamic Group), "frame" (on
  -- the members' unit frames), "packed" or "sorted" (a Dynamic Group's row of the game's: Dyn.PackPlan, Dyn.SortPlan)
  local function Place(data, plan)
    if plan.group then
      local l = Engine.CopyLayout(data, plan)
      return l == "stack" and "own" or l
    end
    local gp = Engine.DynRowPlan(data)
    for _, id in ipairs(gp and gp.ids or {}) do if id == data.id then return gp.sorted and "sorted" or "packed" end end
    return "own"
  end

  -- Which change of WeakAuras' own condition still shows on what the game draws: the engine's frames hang in WeakAuras' own
  -- (its region), so they take its alpha, size and place, and nothing else of its look. Not in a packed row, which gives
  -- them their place and size, nor in a sorted row or on unit frames, where they hang elsewhere; in a row of members each
  -- copy keeps its size, but a Progress Bar's, which lie on WeakAuras' own bar. A Model's alpha is set on WeakAuras' own
  -- model (Model.lua SetAlpha). The icon shown for the time left only is a text of fixed size.
  local REACH = { alpha = "alpha", alphaFromBoolean = "alpha", width = "size", height = "size", xOffsetRelative = "place", yOffsetRelative = "place" }
  local function Reaches(what, data, plan, place)
    if place == "sorted" or place == "frame" then return false end
    if what == "alpha" then return data.regionType ~= "model" end
    if what == "place" then return place ~= "packed" end
    return (place == "own" or (place == "row" and data.regionType == "aurabar")) and not (plan.parts and not plan.parts.found)
  end

  -- what a setting needs to show anything in WeakAuras, besides itself (false: nothing here shows it)
  local NEEDS = {
    icon = { inverse = "cooldown", cooldownSwipe = "cooldown", cooldownEdge = "cooldown", cooldownTextDisabled = "cooldown",
             progressSource = "cooldown", adjustedMin = "cooldown", adjustedMax = "cooldown" },
    aurabar = { barColor2 = "enableGradient", gradientOrientation = "enableGradient", icon_color = "icon", desaturate = "icon",
                desaturationFromBoolean = "icon", iconSource = "icon", displayIcon = "icon", sparkColor = false, sparkHeight = false,
                sparkWidth = false },
    stopmotion = { progressSource = false, adjustedMin = false, adjustedMax = false },
  }

  -- what the game writes of a display's sub-texts (Engine.SubTextRoles), and the one its name text takes; nothing of data
  -- those cannot read
  local function Writes(data, live)
    local ok, roles = pcall(Engine.SubTextRoles, data)
    if not ok then return {}, nil end
    return roles, live and data.regionType ~= "icon" and Engine.NameTextIndex(data) or nil
  end

  -- the trigger WeakAuras takes a display's icon, name, time and stacks from: the one picked under 'Dynamic Information', else
  -- the first (the first active one, and all of them are active while the game may draw the display)
  local function InfoTrigger(data)
    local picked = type(data.triggers) == "table" and data.triggers.activeTriggerMode
    return picked and Trigger(data, picked) and picked or 1
  end
  Engine.InfoTrigger = InfoTrigger
  -- whether a text has the time or the stacks (%p, %t, %s) of one of these triggers: by its number ("%2.p"), without one that of
  -- InfoTrigger
  local function Takes(data, text, triggers)
    for sym in tostring(text or ""):gsub("%%%%", ""):gmatch("%%{?([%w%.]+)") do
      local n, key = sym:match("^(%d+)%.(.+)$")
      key = key or sym
      if (key == "p" or key == "t" or key == "s") and triggers[tonumber(n) or InfoTrigger(data)] then return true end
    end
    return false
  end

  -- whether the game would draw a text that is off, were it on on the Display tab and left alone by the conditions
  local function DrawnIfOn(data, i, plan)
    if plan.group then return false end
    local on = setmetatable({ text_visible = true }, { __index = data.subRegions[i] })
    local ok, text = pcall(Engine.PlainSubText, setmetatable({ conditions = {} }, { __index = data }), i, on, plan, plan.mode == "missing" and "clip" or "slot")
    return ok and text ~= nil
  end

  -- What the display's conditions do while the game draws it: an array of notes. WeakAuras checks them itself, on its own
  -- frames, so a look they change is not seen on what the game draws; and of the aura it knows nothing there. The ones the
  -- engine draws as looks are not noted (plan.lookConds, and on Auto-Clone 'All' the ones on 'Aura(s) Found').
  function Engine.ConditionNotes(data, plan)
    local out = {}
    if type(data) ~= "table" or type(plan) ~= "table" then return out end
    local function note(text, short, part)
      if #short > 250 then short = T("some of its conditions do not work on a display the game draws") end
      out[#out + 1] = { text = text, short = short, part = part and true or nil }
    end
    for _, n in ipairs(plan.lookNotes or {}) do note(T("|cffff9933Note:|r %s."):format(n), Bare(n), true) end
    local conds = type(data.conditions) == "table" and data.conditions or {}
    if #conds == 0 then return out end

    local rt, aura, parts = data.regionType, plan.auraTriggers or { [1] = true }, plan.parts
    local always = plan.mode == "always"
    local live = always or plan.mode == "active" or (parts ~= nil and parts.found ~= nil)
    local place = Place(data, plan)
    local several = AuraTriggers(data) > 1
    local subs = type(data.subRegions) == "table" and data.subRegions or {}
    local roles, nameAt = Writes(data, live)
    local glowAt
    for i, sub in ipairs(subs) do if type(sub) == "table" and sub.type == "subglow" and sub.glow then glowAt = glowAt or i end end
    -- the trigger whose stacks and time left the engine can draw as looks
    local drawn = plan.mode == "active" and not plan.group and (plan.drawn or nil)
    if plan.mode == "active" and not plan.group and not drawn then
      for i in pairs(aura) do
        local t = Trigger(data, i)
        if t and t.matchesShowOn ~= "showOnMissing" and (not drawn or i < drawn) then drawn = i end
      end
    end
    -- an Aura trigger that is on only where its aura is missing: WeakAuras has no time and no stacks of it either
    local function Gone(t)
      if Engine.IsGroupTrigger(t) then return t.showClones and t.combinePerUnit and t.perUnitMode == "unaffected" end
      return t.matchesShowOn == "showOnMissing"
    end
    local function Turned(p)                            -- a condition sets it too
      for _, c in ipairs(conds) do
        for _, chg in ipairs(type(c) == "table" and type(c.changes) == "table" and c.changes or {}) do
          if type(chg) == "table" and chg.property == p and chg.value then return true end
        end
      end
      return false
    end

    -- What a change comes to: "lost" (the game's drawing does not show it), "seen" (it does), "own" (on an element that
    -- stays WeakAuras' own), "glow" or "label" (WeakAuras' own glow or text, off on the Display tab, switched on), "text" or
    -- "words" (on Show On: Always, a text the game writes, which has nothing to write while the aura is absent; words: other
    -- ones in its place), "empty" (WeakAuras' own text gets the aura's time or stacks, which WeakAuras does not have), "act" (an
    -- action); nil: nothing here, in WeakAuras either, or another note says it. Then its name (a label's words, and whether the
    -- game would draw it were it on).
    local function What(chg)
      local p = type(chg) == "table" and type(chg.property) == "string" and chg.property or nil
      if not p then return nil end
      if Engine.COND_ACTIONS[p] then return Acts(p, chg.value) and "act" or nil, T(Engine.COND_ACTIONS[p]) end
      local name = Engine.PropName(data, p)
      if not name then return nil end
      local i, key = p:match("^sub%.(%d+)%.(.+)$")
      if not i then
        if REACH[p] then
          if Same(data[p] or (REACH[p] == "place" and 0 or nil), chg.value) then return nil end
          -- (missing or about to run out: the icon for the absent aura takes a new size, only the one for the time left does not)
          local half = REACH[p] == "size" and place == "own" and parts ~= nil and parts.missing ~= nil
          return (half or Reaches(REACH[p], data, plan, place)) and "seen" or "lost", name
        end
        local need = NEEDS[rt] and NEEDS[rt][p]
        if need == false or (need and not (data[need] or Turned(need))) or (need == "cooldown" and not live) then return nil end
        if p:find("^overlays%.") or (p == "displayIcon" and data.iconSource ~= 0 and not Turned("iconSource"))
           or (rt == "stopmotion" and data.hideBackground and p:lower():find("background", 1, true))
           or (rt == "aurabar" and ((p == "texture" and data.textureSource == "Picker" and not Turned("textureSource"))
                                    or (p == "textureInput" and data.textureSource ~= "Picker" and not Turned("textureSource"))))
           or Same(data[p], chg.value) then
          return nil
        end
        return "lost", name
      end
      i = tonumber(i)
      local sub = subs[i]
      if type(sub) ~= "table" then return nil end
      if sub.type == "subglow" then
        if always then return "own", name end
        if sub.glow then return i == glowAt and not Same(sub[key], chg.value) and "lost" or nil, name end
        if key ~= "glow" or not chg.value then return nil end
        return place == "frame" and "lost" or "glow", name
      elseif sub.type == "subtext" then
        local role = roles[i]
        if role or i == nameAt then
          -- other words of a condition that switches it on are WeakAuras' own (Engine.ShowsOther)
          if key == "text_text" and (place == "own" or place == "row") and Engine.OwnWords(data, chg.value)
             and Engine.SubPropOn(data, i, "text_visible", plan) then
            return always and "own" or "label", (Trim(chg.value):gsub("|", "||"))
          end
          -- the game writes it, or it is hidden (Engine.SubTextNotes says so)
          if role == "time" or role == "stacks" or Same(sub[key], chg.value) then return nil end
          local words = key == "text_text" and Trim(tostring(chg.value or "")) ~= ""
          if always then return words and "words" or "text", name end
          if live or (parts and role == "p" and Trim(sub.text_text) == "%p") then return "lost", name end
          -- without the aura it has nothing to write, in WeakAuras either, unless the condition gives it other words
          return words and "lost" or nil, name
        end
        if sub.text_visible == false then
          if key ~= "text_visible" or not chg.value then return nil end
          local words = Trim(tostring(sub.text_text or ""))
          -- (also behind a first trigger that has no such value to give, such as In Combat: hidden there too, Engine.WordsOnly)
          local reads = Takes(data, words, aura) or not always and Engine.ReadsAuraOnly(data, plan, words)
          -- what it shows then: the condition's words, or its own with those custom code may give it
          local given = (reads or words == "") and (Engine.GivenWords(data, i) or Engine.WAText(data, i) and words) or nil
          if reads and not given then return always and "text" or live and "lost" or nil, name end
          words = (given or words):gsub("|", "||")
          if words == "" then return nil end
          if not always and place ~= "frame" then return "label", words, not given and DrawnIfOn(data, i, plan) end
        elseif key == "text_text" and Engine.ReadsAuraOnly(data, nil, chg.value) then
          if place == "packed" or place == "sorted" or place == "frame" then return "lost", name end
          local there = live or several                 -- (the values of a missing aura alone are empty in WeakAuras too)
          for k in pairs(aura) do
            local t = Trigger(data, k)
            there = there or t and not Gone(t) and Takes(data, chg.value, { [k] = true })
          end
          return there and "empty" or nil, name
        end
      elseif sub.type == "subborder" then
        if not always then
          -- an Icon's and a bar's border that a condition changes stays WeakAuras' own, but not in a row of the game's or
          -- on unit frames; the other types show none
          if (rt ~= "icon" and rt ~= "aurabar") or parts then return nil end
          if place == "packed" or place == "sorted" then
            local on = sub.border_visible ~= false or rt == "icon" and Engine.SubPropOn(data, i, "border_visible", plan)
            return on and "lost" or nil, name
          end
        end
      end
      return place == "frame" and "lost" or "own", name
    end

    -- looks not seen: by other checks, by the Aura trigger's own (and which); texts, words: on Show On: Always
    local lost, lostAura, lostBy = { texts = {} }, { texts = {} }, {}
    local function Lose(list, names)
      for _, n in ipairs(names.lost or {}) do Add(list, n:sub(2, -2)) end
      for _, k in ipairs({ "text", "words" }) do for _, n in ipairs(names[k] or {}) do Add(list.texts, n:sub(2, -2)) end end
    end
    local blind, consts, blindPart, constPart = {}, {}, false, false
    local combos, never = {}, { stacks = {}, expirationTime = {} }
    local active, activePart, since, sincePart, glow, acts, hint
    -- Show On: Always: the looks of the conditions on the aura are drawn, or plan.lookNotes says what is not; left is what they do beside the look
    local asks, askActs = plan.asked and plan.asked.asks or {}, {}
    local labels, labelsOn = {}, true                   -- texts a condition switches on; the game would draw all of them
    local empty, emptyBy = {}, { by = {} }              -- texts a condition gives the aura's time or stacks; one by the Aura trigger's own checks (which)
    local activeUnit                                    -- 'Active' goes by the unit: not every trigger shows without it
    local before = false                                -- one before it in its Else If chain is always true
    for ci, c in ipairs(conds) do
      if type(c) == "table" then
        if not (c.linked and ci > 1) then before = false end
        local r = not before and Engine.CheckTrue(data, c.check, aura) or nil
        if r == "always" and not asks[ci] then before = true end
        local kinds, names, any, look = {}, { beyond = {} }, false, false
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          local k, name, drawnIfOn = What(chg)
          if k then
            if k == "label" and not drawnIfOn then names.off = true end
            kinds[k], any, look = true, true, look or k ~= "act"
            names[k] = names[k] or {}
            Add(names[k], name)
            if k == "lost" and not (plan.asked and Engine.SidePath(data, chg.property)) then Add(names.beyond, name) end     -- (plan.lookNotes has the others)
          end
        end
        if plan.asked and plan.asked.later[ci] then any, look = true, true end     -- (it keeps the ones after it in its chain from coming)
        if r and any then
          local f = { by = {} }
          local function single(ch, combined)
            if ch.trigger == nil or ch.variable == nil then return end
            if not aura[ch.trigger] then f.other = f.other or Engine.CheckTrue(data, ch, aura) ~= nil; return end
            local s, v, t = Engine.AuraCheck(data, ch), ch.variable, Trigger(data, ch.trigger)
            if not (s and t) or (asks[ci] and (v == "buffed" or v == "stacks" or v == "expirationTime")) then return end
            local group, missing = Engine.IsGroupTrigger(t), Gone(t)
            local pattern = plan.group and plan.group.pattern
            if v == "show" then
              f.active, f.inactive, f.unit = true, f.inactive or s == "never", f.unit or s == "may"
              f.by[#f.by + 1] = T(CHECKS[v])
            elseif v == "activationTime" then
              f.since = true
              f.by[#f.by + 1] = T(CHECKS[v])
            elseif CONSTANT[v] or (v == "name" and Spells(t) > 0) then
              -- another value than WeakAuras would find, left to read the aura itself?
              local other = group
              if v == "matchCount" then other = not missing
              elseif v == "unitCount" then other = group or missing or always
              elseif v == "name" then other = not missing and Spells(t) > 1 end
              if other then
                f.const = true
                Add(consts, T(CHECKS[v]))
                constPart = constPart or look
              else f.by[#f.by + 1] = T(CHECKS[v]) end
            elseif v == "buffed" and pattern == "lacks" then
              f.by[#f.by + 1] = T(CHECKS[v])                                 -- 'False' for every one of them, in WeakAuras too
            elseif missing or v:find("^tooltip") or (v == "buffed" and pattern == "all") then
              -- in WeakAuras nothing either (a Missing display has no aura to read), or drawn per member (Auto-Clone 'All'),
              -- or said with the Fetch options (Engine.FetchNote)
              f.silent = true
            elseif ch.trigger == drawn and not parts and (v == "stacks" or v == "expirationTime") then
              f.silent = true
              if combined and look then combos[v] = true end                 -- (a single one: plan.looks or plan.lookNotes)
              if r == "never" then for _, n in ipairs(names.act or {}) do Add(never[v], n:sub(2, -2)) end end
            elseif plan.group and not combined and look and (v == "stacks" or v == "expirationTime") and #(plan.lookNotes or {}) > 0 then
              f.silent = true                                                 -- plan.lookNotes
            else
              Add(blind, T(CHECKS[v]))
              blindPart = blindPart or look
              if v == "stacks" or v == "expirationTime" then
                hint = hint or ((plan.ands and drawn and ch.trigger ~= drawn) and "drawn") or (not plan.group and plan.mode ~= "active" and "found") or nil
              end
            end
          end
          local function each(ch, combined)
            if type(ch) ~= "table" then return end
            if ch.variable == "AND" or ch.variable == "OR" then
              for _, sc in ipairs(type(ch.checks) == "table" and ch.checks or {}) do each(sc, true) end
            else single(ch, combined) end
          end
          each(c.check, false)
          local on = r ~= "never" and not asks[ci]             -- (the ones the engine draws as looks: never, WeakAuras has no stacks)
          for _, n in ipairs(asks[ci] and names.act or {}) do Add(askActs, n:sub(2, -2)) end
          if f.active and several and ((on and (kinds.seen or kinds.own or kinds.glow or kinds.label or kinds.act)) or (f.inactive and r == "never")) then
            active, activePart, activeUnit = true, activePart or look, activeUnit or f.unit
          end
          if f.since and on and not always then since, sincePart = true, sincePart or look end
          if on then
            if (kinds.lost or kinds.text or kinds.words) and f.other then
              Lose(lost, plan.asked and { lost = names.beyond } or names)
            elseif (kinds.lost or kinds.text or kinds.words) and not (f.const or f.silent or plan.asked and #names.beyond == 0) then
              Lose(lostAura, plan.asked and { lost = names.beyond } or names)
              for _, n in ipairs(f.by) do Add(lostBy, n) end
              if f.since or (f.active and several) then lostBy.free = true end
            end
            local rest = plan.missingPart and not plan.stacks          -- one of its two triggers always shows it
            if kinds.glow and not rest then glow = true end
            if kinds.label and not rest then
              for _, n in ipairs(names.label) do Add(labels, n:sub(2, -2)) end
              labelsOn = labelsOn and not names.off
            end
            if kinds.empty and not plan.asked then
              local by = not f.other and #f.by > 0
              for _, n in ipairs(names.empty) do Add(by and emptyBy or empty, n:sub(2, -2)) end
              for _, n in ipairs(by and f.by or {}) do Add(emptyBy.by, n) end
              if by and (f.since or (f.active and several)) then emptyBy.free = true end
            end
            if kinds.act and not (plan.group and plan.group.pattern == "all") and (f.const or not (always or rest)) then acts = true end
          end
        end
      end
    end

    for _, v in ipairs({ "stacks", "expirationTime" }) do
      if combos[v] then
        local n = v == "stacks" and T("a condition combines several checks; only single 'Stacks' checks are drawn by the engine")
                  or T("a condition combines several checks; only single 'Remaining Duration' checks are drawn by the engine")
        note(T("|cffff9933Note:|r %s."):format(n), n, true)
      end
    end
    if #askActs > 0 then
      local what, heard = Join(askActs):gsub("'", ""), false
      for _, n in ipairs(askActs) do heard = heard or n == "'" .. T("Sound") .. "'" end
      note(T("|cffff9933Note:|r a condition on this aura runs its %s as if the aura were always missing: also while it is there, or never."):format(what)
          .. (heard and " " .. T("For a sound as the aura comes or goes, use 'Play Sound' under 'On Show' of a display with 'Show On: Aura(s) Found' or 'Aura(s) Missing'.") or ""),
        T("with 'Show On: Always' a condition on the aura runs its %s as if the aura were always missing"):format(what))
    end
    -- (Show On: Always) the live icon and the texts the game writes
    local function Live(list, head, only)
      if #list == 0 then return (head .. " " .. T("The game writes that text as it is set on the Display tab, so you will not see that change.")):format(Join(list.texts)) end
      return only:format(Join(list)) .. (#list.texts > 0 and " " .. T("%s you will not see at all: the game writes that text as it is set on the Display tab."):format(Join(list.texts)) or "")
    end
    if #lost + #lost.texts > 0 then
      if always then
        note(Live(lost, T("|cffff9933Note:|r a condition on something else than this aura changes %s."),
            T("|cffff9933Note:|r a condition on something else than this aura changes %s only on your icon while the aura is absent, not on the live one.")),
          T("a condition on something else than the aura does not change the live icon"), true)
      else
        local rest, still = nil, {}
        if place == "sorted" then rest = T("in this Dynamic Group, sorted by the time left, you see none of its changes.")
        elseif place == "frame" then rest = T("on the members' unit frames you see none of its changes. For another look, duplicate the display and let the Load tab decide which of the two shows.")
        elseif place == "packed" then
          rest = Reaches("alpha", data, plan, place) and T("in this packed Dynamic Group you see only changes of the alpha.") or T("in this packed Dynamic Group you see none of its changes.")
        else
          if rt ~= "stopmotion" and Reaches("alpha", data, plan, place) then still[#still + 1] = T("alpha") end
          if rt ~= "text" and Reaches("size", data, plan, place) then still[#still + 1] = T("size") end
          still[#still + 1] = T("position")
          rest = T("one of its %s you will. For another look, duplicate the display and let that trigger or the Load tab decide which of the two shows."):format(Join(still, T(" or ")))
        end
        note(T("|cffff9933Note:|r a condition on something else than this aura (such as 'In Combat' or another trigger) changes %s. The game draws the display as it is set on the Display tab, so you will not see that change; %s"):format(Join(lost), rest),
          T("a condition on something else than the aura (such as 'In Combat') changes a look the game draws as it is set"), true)
      end
    end
    if #lostAura + #lostAura.texts > 0 then
      local by = Join(lostBy)
      note(always
          and Live(lostAura, T("|cffff9933Note:|r a condition on the Aura trigger itself (%s) changes %s."):format(by, "%s"),
              T("|cffff9933Note:|r a condition on the Aura trigger itself (%s) changes %s only on your icon while the aura is absent, not on the live one."):format(by, "%s"))
            .. (lostBy.free and "" or " " .. T("Set it on the Display tab instead."))
          or T("|cffff9933Note:|r a condition on the Aura trigger itself (%s) changes %s. The game draws the display as it is set on the Display tab, so you will not see that change."):format(by, Join(lostAura))
            .. " " .. ((not lostBy.free) and T("Set it on the Display tab instead.") or several and T("For two looks, give each Aura trigger a display of its own.") or ""),
        T("a condition on the Aura trigger itself changes a look the game draws as it is set"), true)
      out[#out].text = Trim(out[#out].text)
    end
    if #blind > 0 then
      note(T("|cffff9933Note:|r conditions on the aura's %s do not work here: WeakAuras gets no aura data on a display the game draws, also out of combat."):format(Join(blind))
        .. (hint == "found" and " " .. T("('Stacks' and 'Remaining Duration' can be drawn on a display with 'Show On: Aura(s) Found' and no 'Remaining Time'.)")
            or hint == "drawn" and " " .. T("('Stacks' and 'Remaining Duration' can be drawn for the aura of trigger %d, the one the display is drawn from.)"):format(drawn) or ""),
        T("conditions on the aura's %s do not work on a display the game draws"):format(Join(blind)), blindPart)
    end
    if #consts > 0 then
      note(T("|cffff9933Note:|r conditions on the aura's %s always see the same here (the trigger's own spell, 0 matches, 1 unit), so they apply all the time or never."):format(Join(consts)),
        T("conditions on the aura's %s always see the same on a display the game draws"):format(Join(consts)), constPart)
    end
    if active then
      note(activeUnit and T("|cffff9933Note:|r an 'Active' condition on an Aura trigger does not follow the aura here: it changes only as its unit comes or goes.")
          or T("|cffff9933Note:|r an 'Active' condition on an Aura trigger is always true here, whether the aura is there or not: changes for 'True' apply all the time, changes for 'False' never."),
        activeUnit and T("an 'Active' condition on an Aura trigger does not follow the aura on a display the game draws")
          or T("an 'Active' condition on an Aura trigger is always true on a display the game draws"), activePart)
    end
    if since then
      note(plan.unit == "player" and not plan.group
          and T("|cffff9933Note:|r a 'Since Active' condition on an Aura trigger counts from when WeakAuras shows the display (as it loads), not from when the aura comes or goes.")
          or T("|cffff9933Note:|r a 'Since Active' condition on an Aura trigger counts from when WeakAuras shows the display (as it loads or as its unit is there, such as a new target), not from when the aura comes or goes."),
        T("a 'Since Active' condition counts from when WeakAuras shows the display, not from the aura"), sincePart)
    end
    if glow then
      note(T("|cffff9933Note:|r the glow a condition switches on is WeakAuras' own, so it also shows while nothing is drawn. Tick 'Show Glow' on the Display tab instead: then it shows only while the display does."),
        T("the glow a condition switches on also shows while nothing is drawn"))
    end
    if #labels > 0 then
      local one = #labels == 1
      note((one and T("|cffff9933Note:|r the text %s a condition switches on is WeakAuras' own, so it also shows while nothing is drawn.")
            or T("|cffff9933Note:|r the texts %s a condition switches on are WeakAuras' own, so they also show while nothing is drawn.")):format(Join(labels))
          .. (not labelsOn and "" or " " .. (one and T("Tick 'Show Text' on the Display tab instead: then it shows only while the display does.")
            or T("Tick 'Show Text' of each on the Display tab instead: then they show only while the display does."))),
        T("a text a condition switches on also shows while nothing is drawn"))
    end
    for _, l in ipairs({ empty, emptyBy }) do
      if #l > 0 then
        note((l.by and T("|cffff9933Note:|r a condition on the Aura trigger itself (%s) gives %s the aura's time or stacks."):format(Join(l.by), Join(l))
              or T("|cffff9933Note:|r a condition gives %s the aura's time or stacks."):format(Join(l)))
            .. " " .. T("WeakAuras does not have them on a display the game draws, so they stay empty there.")
            .. (l.by and not l.free and " " .. T("Set the text on the Display tab instead.") or ""),
          T("the aura's time or stacks that a condition gives a text stay empty"), true)
      end
    end
    if acts then
      note(T("|cffff9933Note:|r a condition that plays a sound, sends a message, runs code or glows another frame does so when its own check becomes true, whether the aura is there or not."),
        T("a condition's sound, message, code or glow on another frame does not wait for the aura"))
    end
    for _, v in ipairs({ "stacks", "expirationTime" }) do
      if #never[v] > 0 then
        local what = Join(never[v]):gsub("'", "")
        local n = (v == "stacks" and T("a Stacks condition never runs its %s on this display") or T("a 'Remaining Duration' condition never runs its %s on this display")):format(what)
        note(T("|cffff9933Note:|r %s."):format(n), n)
      end
    end
    return out
  end

  -------------------------------------------------------------------------------------- settings the engine does not use
  -- The limits of a display's progress that WeakAuras applies (Progress Settings on the Display tab), by their options' names:
  -- a number, or digits before a % (RegionPrototype.lua AddMinMaxProgressSource). A box ticked without one limits nothing,
  -- nor does a minimum of 0 or a maximum of 100%.
  function Engine.ProgressLimits(data)
    local out = {}
    local function limit(on, v, none, number)
      if not on or v == nil or v == false then return false end
      local percent = tostring(v):match("(%d+)%%")
      if percent then return tonumber(percent) ~= none end
      return tonumber(v) ~= nil and tonumber(v) ~= number
    end
    if limit(data.useAdjustededMin, data.adjustedMin, 0, 0) then out[#out + 1] = "'" .. T("Set Minimum Progress") .. "'" end
    if limit(data.useAdjustededMax, data.adjustedMax, 100) then out[#out + 1] = "'" .. T("Set Maximum Progress") .. "'" end
    return out
  end

  -- The trigger a progress source names and what it takes from it (data.progressSource; a sub-element's own): nil for
  -- Automatic, also where it names something the trigger does not have, which WeakAuras reads as Automatic (M33kAuras.lua
  -- GetProgressSourceFor), as it does a trigger alone; 0 for Manual.
  local AURA_SOURCES = { matchCount = true, matchCountPerUnit = true, unitCount = true, stacks = true, totalStacks = true, tooltip1 = true,
                         tooltip2 = true, tooltip3 = true, expirationTime = true, stackGainTime = true, stackLostTime = true,
                         initialTime = true, refreshTime = true }
  function Engine.ProgressFrom(data, source)
    local k = type(source) == "table" and source[1]
    if type(k) ~= "number" or k < 0 then return nil end
    if k == 0 then return 0 end
    local t, what = Trigger(data, k), source[2]
    if not t or type(what) ~= "string" or what == "" or (t.type == "aura2" and not AURA_SOURCES[what]) then return nil end
    return k, what
  end

  -- whether a trigger other than an Aura trigger gives the display a time or a value to show, and an icon
  local function Gives(t)
    local function code(k) return type(t[k]) == "string" and Trim(t[k]) ~= "" end
    if t.type == "custom" then
      return code("customDuration") or code("customStacks") or (t.custom_type == "event" and t.custom_hide ~= "custom" and tonumber(t.duration) ~= nil),
             code("customIcon")
    end
    local p = type(Private.event_prototypes) == "table" and Private.event_prototypes[t.event or ""]
    if type(p) ~= "table" then return false, false end
    return p.progressType ~= nil and p.progressType ~= "none", (p.GetNameAndIcon or p.iconFunc) ~= nil
  end

  Engine.TriggerGives = Gives

  -- whether WeakAuras' own sub-element of a display goes by the time of an aura the game draws, which WeakAuras does not have
  -- there: a Circular or Linear Texture then stands still, a Tick (placed along the bar's own range) is hidden. Not on a
  -- Missing display, whose aura has no time in WeakAuras either, nor on the members' unit frames, where WeakAuras hides the
  -- display with all of its own. (A source of another trigger, or a Manual one, works.)
  function Engine.TimeSub(data, sub, plan)
    if type(sub) ~= "table" or type(plan) ~= "table" or type(data.triggers) ~= "table" then return false end
    local tick = sub.type == "subtick"
    if not (tick or sub.type == "subcirculartexture" or sub.type == "sublineartexture") then return false end
    if plan.mode == "missing" or (plan.group and Engine.CopyLayout(data, plan) == "frame") then return false end
    local aura = plan.auraTriggers or { [1] = true }
    local k
    if not tick then k = Engine.ProgressFrom(data, sub.progressSource) end
    if k == nil then k = Engine.ProgressFrom(data, data.progressSource) end
    if k == nil then k = InfoTrigger(data) end
    return aura[k] and true or false
  end

  -- The settings of a display the game draws that the engine does not use: an array of notes, each only where the setting is
  -- in use and WeakAuras would show something by it.
  function Engine.SettingNotes(data, plan)
    local out = {}
    if type(data) ~= "table" or type(plan) ~= "table" or type(data.triggers) ~= "table" then return out end
    local function note(text, short, part) out[#out + 1] = { text = T("|cffff9933Note:|r %s"):format(text), short = short, part = part and true or nil } end
    local rt, parts, aura = data.regionType, plan.parts, plan.auraTriggers or { [1] = true }
    local always = plan.mode == "always"
    local live = always or plan.mode == "active" or (parts ~= nil and parts.found ~= nil)        -- the live aura is drawn
    local subs = type(data.subRegions) == "table" and data.subRegions or {}
    local roles, nameAt = Writes(data, live)
    local drawn = plan.drawn
    if not drawn then
      for i in pairs(aura) do
        local t = Trigger(data, i)
        if t and (t.matchesShowOn ~= "showOnMissing" or plan.mode == "missing") and (not drawn or i < drawn) then drawn = i end
      end
    end

    -- what the bar and the swipe run by (a Progress Texture with such a setting stays with WeakAuras: TextureFollowsAura)
    if live and (rt == "aurabar" or (rt == "icon" and data.cooldown)) then
      local names = Engine.ProgressLimits(data)
      local k, what = Engine.ProgressFrom(data, data.progressSource)
      local source = k and not (aura[k] and what == "expirationTime" and k == (plan.drawn or k))
      if source then names[#names + 1] = "'" .. T("Progress Source") .. "'" end
      if #names > 0 then
        note(T("%s under Progress Settings %s not used: the game always runs %s over the aura's whole duration."):format(
            Join(names), #names > 1 and T("are") or T("is"), rt == "aurabar" and T("the bar") or T("the swipe")),
          T("%s %s not used: the game always runs %s over the aura's whole duration"):format(Join(names), #names > 1 and T("are") or T("is"), rt == "aurabar" and T("the bar") or T("the swipe")), source)
      end
    end
    if rt == "aurabar" and data.spark then note(T("'Show Spark' is not drawn."), T("'Show Spark' is not drawn")) end

    -- the time, icon and stacks of another trigger
    local info = InfoTrigger(data)
    local t = Trigger(data, info)
    local other = t and not aura[info] and drawn and not Engine.MakesCopies(t)
    local autoIcon = (rt == "icon" or (rt == "aurabar" and data.icon)) and (tonumber(data.iconSource) or -1) < 0
    if other then
      local time, icon = Gives(t)
      local from = { [info] = true }
      -- the bar or the swipe, unless 'Progress Source' names its own, and the texts that read that trigger
      local reads = (rt == "aurabar" or rt == "progresstexture" or (rt == "icon" and data.cooldown)) and not Engine.ProgressFrom(data, data.progressSource)
                    or (rt == "text" and Takes(data, data.displayText, from))
      for i, sub in ipairs(subs) do reads = reads or (roles[i] and Takes(data, sub.text_text, from)) end
      if (time and reads) or (icon and autoIcon) then
        note((plan.mode == "missing"
            and T("WeakAuras would take the icon, time and stacks from trigger %d ('Dynamic Information'); the game draws only the icon of the aura of trigger %d. To show both, use two displays.")
            or T("WeakAuras would take the icon, time and stacks from trigger %d ('Dynamic Information'); the game draws those of the aura of trigger %d. To show both, use two displays.")):format(info, drawn),
          T("its 'Dynamic Information' comes from another trigger, whose icon, time and stacks the game does not draw"), true)
      end
    end
    local from = tonumber(data.iconSource)
    if from and from > 0 and (rt == "icon" or (rt == "aurabar" and data.icon)) and Trigger(data, from)
       and (not aura[from] or (plan.drawn and from ~= plan.drawn)) and (not plan.sides or plan.sides.tabIcon) then
      note((plan.mode == "always" and T("'Icon Source' names trigger %d, whose icon the game cannot show: with the aura the icon is the aura's own. (A Manual Icon is kept.)")
          or T("'Icon Source' names trigger %d, whose icon the game cannot show: the icon is the aura's own. (A Manual Icon is kept.)")):format(from),
        T("'Icon Source' names a trigger whose icon the game cannot show"))
    end

    -- WeakAuras' own icon or bar, which the engine hides or covers (ForeverGate.lua PowerTexture)
    if data.foreverPowerColor and (rt == "icon" or rt == "aurabar") then
      local place = Place(data, plan)
      local hide = (place ~= "sorted" and place ~= "frame") and " " .. T("'Hide by the resource' works.") or ""
      if always and not (plan.sides and plan.sides.offs[0]) then
        note(T("'Colour below a threshold' colours only your icon while the aura is absent, not the live one.") .. hide,
          T("'Colour below a threshold' does not colour the live icon"), true)
      else
        note(T("'Colour below a threshold' colours WeakAuras' own %s, which is hidden while the game draws the aura, so it does nothing here."):format(rt == "icon" and T("icon") or T("bar")) .. hide,
          T("'Colour below a threshold' does nothing on a display the game draws"), true)
      end
    end

    -- the engine draws one glow (on Show On: Always WeakAuras draws its own)
    local glows = 0
    for _, sub in ipairs(subs) do if type(sub) == "table" and sub.type == "subglow" and sub.glow then glows = glows + 1 end end
    if glows > 1 and not always then note(T("only the first Glow that is on is drawn."), T("only the first Glow that is on is drawn")) end

    -- the texts the game writes: the aura's time and stacks, and its name on bars and textures
    for i, sub in ipairs(subs) do
      local writes = type(sub) == "table" and sub.type == "subtext"
                     and ((live and (roles[i] == "p" or roles[i] == "s" or roles[i] == "pair" or i == nameAt))
                          or (parts and roles[i] == "p" and Trim(sub.text_text) == "%p"))
      if writes then
        local turned, fixed = (sub.rotateText or "NONE") ~= "NONE", sub.text_automaticWidth == "Fixed"
        local text = (turned and fixed) and T("the text '%s' is drawn upright and at its own width; its rotation and fixed width are not kept.")
                     or turned and T("the text '%s' is drawn upright; its rotation is not kept.")
                     or fixed and T("the text '%s' is drawn at its own width; its fixed width is not kept.")
        if text then
          note(text:format((Trim(sub.text_text):gsub("|", "||"))), T("a text with the aura's time, stacks or name is drawn upright and at its own width"))
        end
      end
    end

    -- the trigger's own settings
    local preferred, absent = false, false
    for i in pairs(aura) do
      local a = Trigger(data, i)
      if a and not Engine.IsGroupTrigger(a) and a.matchesShowOn ~= "showOnMissing" then
        -- which of several auras: more than one spell, any spell, or others' too
        if (not plan.drawn or i == plan.drawn) and a.combineMode and a.combineMode ~= "showLowest" and (Spells(a) ~= 1 or a.ownOnly ~= true) then preferred = true end
        if not always and (a.unit or "player") ~= "player" and a.unitExists then absent = true end
      end
    end
    if preferred then
      note(T("'Preferred Match' is not used: when several auras match, the game picks the one it shows."), T("'Preferred Match' is not used: the game picks the aura it shows"))
    end
    -- (beside an 'Aura(s) Missing' trigger the icon for the absent aura shows there, as in WeakAuras)
    if absent and not plan.missingPart and not (parts and parts.missing) then
      note(T("'Show If Unit Does Not Exist' does nothing here: on a unit that is not there the game finds no aura, so nothing is drawn."),
        T("'Show If Unit Does Not Exist' does nothing: the game draws no aura on a unit that is not there"), true)
    end

    -- WeakAuras' own sub-elements that go by the aura's time
    local kinds, seen, textures, ticks = {}, {}, false, false
    for i, sub in ipairs(subs) do
      local d = type(sub) == "table" and Engine.DECOR[sub.type]
      if d and not seen[d[1]] and Engine.TimeSub(data, sub, plan) and (sub[d[2]] ~= false or Engine.SubPropOn(data, i, d[2], plan)) then
        seen[d[1]] = true
        kinds[#kinds + 1] = T(d[1])
        if sub.type == "subtick" then ticks = true else textures = true end
      end
    end
    if #kinds > 0 then
      note(T("the display's %s sub-elements follow the aura's time, which WeakAuras does not have on a display the game draws: %s."):format(Join(kinds),
          (textures and ticks) and T("a Circular or Linear Texture does not move, and a Tick is not shown")
          or textures and T("a Circular or Linear Texture does not move") or T("a Tick is not shown")),
        (textures and ticks) and T("its Circular or Linear Texture does not move and its Tick is not shown, as they follow the aura's time")
        or textures and T("its Circular or Linear Texture does not move, as it follows the aura's time") or T("its Tick is not shown, as it follows the aura's time"), true)
    end
    return out
  end
end

function Engine.Explain(data, plan, reasons)
  -- the status text of a display, for the Display tab, the Aura trigger tab and the mark in the options' list; whether the game
  -- draws it; and the whole verdict (below). plan and reasons: Engine.Classify's answer; both nil: asked now
  local v = Engine.Verdict(data, plan, reasons)
  if not v then return "", false end
  return v.text, v.drawn, v
end

---------------------------------------------------------------------------- the verdict
-- What a display does in combat is decided here once (Engine.Verdict): the Display tab, the Aura trigger tab and the mark in the
-- options' list show its text (Engine.Explain), a list of displays takes its level and its short reasons. So they cannot differ.
-- A note is a string (the paragraph it makes), or { text =, short =, part =, red = }: short its form for a line in chat, part: it
-- concerns what the display shows in combat, red: nothing of the display is seen (said before the verdict, as is one with
-- front =). Everything here only reads saved data and flags, so it can be asked at any time, also in combat, and for a half-broken
-- import.
do
  -- the levels, worst first: never active, only for exceptions, not in combat, active when it should not be, not yet, in part, up to
  -- custom code, not known, works
  local RANK = { never = 1, few = 2, combat = 3, always = 4, wait = 5, part = 6, code = 7, unknown = 8, works = 9 }
  local BLIND = { never = true, few = true, combat = true, always = true }
  local HIDES = { never = true, few = true, combat = true }     -- it does not show where it should
  local OWN_LOOK = { icon = "icon", aurabar = "bar", progresstexture = "texture", texture = "texture", text = "text",
                     stopmotion = "animation", model = "model" }

  -- a part of the status text that stops on something broken costs its own sentence, not the rest; said once
  local reported = {}
  local function Report(err)
    local msg = issecretvalue(err) and T("a secret value") or tostring(err)
    if reported[msg] then return end
    reported[msg] = true
    local handler = geterrorhandler and geterrorhandler()
    if handler then handler("engine (status text): " .. msg) end
  end
  local function Ask(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
    Report(a)
  end

  -- the one reason that leaves every display with an Aura trigger to WeakAuras, or nil
  function Engine.AllBlind()
    if not GloballyEnabled() then return T("the engine is switched off (/ea engine on, then /reload)") end
    if not Engine.IsAvailable() then return T("the game's aura engine is not there in this build (/ea check)") end
    return nil
  end

  -- a reason for a line in chat: without colours, pictures, line breaks, '|' and the full stop at its end, at most 250 characters
  function Engine.ChatForm(text)
    local s = tostring(text or "")
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|n", " ")
    s = s:gsub("||", "/"):gsub("|", "/"):gsub("%s+", " ")
    s = Trim(s):gsub("%.$", "")
    if #s > 250 then
      s = s:sub(1, 246):gsub("%s+%S*$", "")
      s = s:gsub("[\192-\255][\128-\191]*$", "") .. " ..."       -- (a letter of several bytes is not cut through)
    end
    return s
  end

  -- How far the engine is with a display it takes: "refused" (the game took none of it, att.broken: for this session), "wait" (the
  -- trigger side has not handed it over yet, or its frames wait for the end of a fight: both only out of combat), else nil.
  function Engine.SetupState(data)
    local r = data.id and Private.regions and Private.regions[data.id]
    local region = type(r) == "table" and r.region or nil
    local att = region and attachments[region]
    if att and att.broken then return "refused" end
    if data.uid and decided[data.uid] == false then return "wait" end
    if region and pending[region] and not (att and att.active) then return "wait" end
    return nil
  end

  -- What WeakAuras' own tracking makes of a display in combat, where its scan finds none of the auras the game hides: "hides",
  -- "missing" (as if the aura were missing) or "shows" (although the aura may be there); nil when it hangs on more than that.
  -- Read from BuffTrigger2.lua UpdateTriggerState with nobody found (SatisfiesGroupMatchCount with 0 units and 0 matches); one
  -- unit's Aura(s) Missing hides there (MakeMissingCountFunc).
  local function NonePass(op, raw)
    raw = Trim(raw)
    local a, b = raw:match("^(%d+)%s*/%s*(%d+)$")
    local n = tonumber(raw) or tonumber((raw:gsub("%%$", ""))) or (a and tonumber(b) ~= 0 and a / b) or nil
    if not n then return false end
    return (op == "<" and 0 < n) or (op == "<=" and 0 <= n) or (op == ">" and 0 > n) or (op == ">=" and 0 >= n)
           or (op == "==" and n == 0) or (op == "~=" and n ~= 0) or false
  end
  local function TriggerLook(t)
    if Engine.IsGroupTrigger(t) then
      if t.unit == "multi" then return nil end
      local counts = t.useMatch_count and t.match_countOperator and tonumber(t.match_count) ~= nil
      if counts and not NonePass(t.match_countOperator, t.match_count) then return "hides" end
      if t.useGroup_count and not NonePass(t.group_countOperator, t.group_count) then return "hides" end
      if t.showClones then
        if not t.combinePerUnit then return counts and "shows" or "hides" end
        local mode = t.perUnitMode or "affected"
        return (mode == "affected" and "hides") or (mode == "all" and "missing") or "shows"
      end
      return (counts or t.useGroup_count) and "shows" or nil      -- without a count WeakAuras shows it all the time
    end
    local on = t.matchesShowOn or "showOnActive"
    if on == "showOnActive" or on == "showOnMissing" then return "hides" end
    if on == "showAlways" then return "missing" end
    if on == "showOnMatches" and t.match_countOperator and tonumber(t.match_count) then
      return NonePass(t.match_countOperator, t.match_count) and "shows" or "hides"
    end
    return nil
  end
  function Engine.BlindLook(data)
    local how, n, auras, hides, look = data.triggers.disjunctive or "all", #data.triggers, 0, 0, nil
    if how ~= "all" and how ~= "any" then return nil end         -- custom code combines them
    for _, tr in ipairs(data.triggers) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type == "aura2" then
        auras = auras + 1
        local l = TriggerLook(t)
        if l == "hides" then hides = hides + 1 else look = l end
      elseif Engine.CalmTrigger(t) then
        hides = hides + 1
      end
    end
    if n == 1 or how == "all" then
      return hides > 0 and "hides" or (auras == 1 and look) or nil
    end
    return how == "any" and hides == n and "hides" or nil
  end

  -- Whether every Aura trigger names its spells by exact id and the game never hides one of them: WeakAuras looks such auras up
  -- one by one in combat (BuffTrigger2.lua SafeForEachAura), so its own tracking works there too.
  function Engine.NeverHidden(data)
    local any = false
    for _, tr in ipairs(data.triggers) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type == "aura2" then
        if t.unit == "multi" or HasEntries(t.useName, t.auranames) or not HasEntries(t.useExactSpellId, t.auraspellids) then
          return false
        end
        local ids = {}
        for _, s in ipairs(t.auraspellids) do ids[#ids + 1] = tonumber(s) end
        if not NeverSecret(ids) then return false end
        any = true
      end
    end
    return any
  end

  -- Whether a condition, a text or a sub-element that runs on the aura's time reads one of the display's Aura triggers.
  local FOLLOWS = { subcirculartexture = "circularTextureVisible", sublineartexture = "linearTextureVisible",
                    subtick = "tick_visible" }
  function Engine.ReadsAura(data)
    local trs = data.triggers
    local function aura(i)
      local t = type(trs[i]) == "table" and trs[i].trigger
      return type(t) == "table" and t.type == "aura2" and t or false
    end
    for i = 1, #trs do if aura(i) and aura(i).showClones then return true end end
    local function reads(ch)
      if type(ch) ~= "table" then return false end
      if type(ch.checks) == "table" then
        for _, c in ipairs(ch.checks) do if reads(c) then return true end end
        return false
      end
      return ch.trigger ~= nil and aura(ch.trigger) and ch.variable ~= nil and ch.variable ~= "show" or false
    end
    for _, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
      if type(c) == "table" and reads(c.check) then return true end
    end
    local info = trs[trs.activeTriggerMode or 0] and trs.activeTriggerMode or 1      -- 'Dynamic Information'
    local function text(s)
      for sym in tostring(s or ""):gsub("%%%%", ""):gmatch("%%{?([%w%.]+)") do
        local n, key = sym:match("^(%d+)%.(.+)$")
        key = key or sym
        if aura(tonumber(n) or info) and not key:match("^c%d*$") and not ((key == "n" or key == "i") and Engine.SingleSpell(data)) then
          return true
        end
      end
      return false
    end
    if data.regionType == "text" and text(data.displayText) then return true end
    if data.regionType == "stopmotion" and data.animationType == "progress" and aura(info) then return true end
    for _, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
      if type(sub) == "table" then
        if sub.type == "subtext" and sub.text_visible ~= false and text(sub.text_text) then return true end
        if FOLLOWS[sub.type or ""] and sub[FOLLOWS[sub.type]] ~= false and aura(info) then return true end
      end
    end
    return false
  end

  -- The display's level from its Aura triggers' (mine) and its other triggers' (others), by 'Required for Activation'. A display the
  -- game draws shows while every other trigger allows it (how "all"); a combination by custom code: the others are no worse than
  -- "part", as the code may do without them. Among the others "calm" is one that is there only out of combat, on purpose.
  local function Weigh(how, level)
    if how == "all" or not BLIND[level] then return level end
    return (how == "any" and level == "always") and "always" or "part"
  end
  local function Combine(how, mine, others)
    if #others == 0 then return mine end
    if how == "any" then
      -- shown while any of them is active: blind only when none of them can be
      local dead, has = true, {}
      for _, l in ipairs({ mine, unpack(others) }) do
        dead, has[l] = dead and (HIDES[l] or l == "calm"), true
      end
      if dead then return (has.combat or has.calm) and "combat" or has.few and "few" or "never" end
      mine = Weigh(how, mine)
    end
    local worst = mine
    for _, l in ipairs(others) do
      l = l == "calm" and "works" or Weigh(how, l)
      if RANK[l] < RANK[worst] then worst = l end
    end
    return worst
  end

  -- custom code that stopped on a value the game keeps secret, this session (Private.ForeverSecretCustomError)
  Engine.secretCode = {}                                      -- uid -> the place ("Trigger 2", "Custom Text Function" ...)
  Engine.secretAt = {}                                        -- uid -> when (GetTime)
  local function SecretCodeNote(data)
    local place = data.uid and Engine.secretCode[data.uid]
    if not place then return nil end
    return { part = true, short = T("its custom code stopped on a value the game keeps secret (%s)"):format(place),
             text = T("|cffff9933Custom code:|r the code in '%s' stopped on a value the game keeps secret from addons."):format((tostring(place):gsub("|", "||"))) }
  end

  -- The name of a trigger as the Trigger tab shows it.
  local function TriggerName(t)
    local p = (Private.event_prototypes or {})[t.event or ""]
    return (tostring(p and p.name or t.event or t.type):gsub("|T.-|t%s*", ""))
  end

  -- What nobody can judge about the triggers that are no Aura triggers, as sentences: custom code, what another addon sends, the
  -- kinds that are not known (r.unknown, else by their names): for a display that has an Aura trigger as well (one without:
  -- Engine.NoAuraText).
  local function Unjudged(data, r)
    local said, unknown, seen, level = {}, {}, {}, type(r) == "table" and type(r.level) == "table" and r.level or {}
    local code = false
    for i, tr in ipairs(data.triggers) do
      local t = type(tr) == "table" and tr.trigger
      code = code or level[i] == "code"
      local name = type(t) == "table" and t.type ~= "addons" and level[i] == "unknown" and TriggerName(t)
      if name and not seen[name] then seen[name] = true; unknown[#unknown + 1] = name end
    end
    if r and Engine.OnlyOutOfCombat(data) then                   -- never there in a fight: nothing is said about one
      return Engine.CalmWords({ checksSecrets = r.checksSecrets, unknown = r.unknown or unknown[1] and unknown }, (r.code or code) and T("the code of its custom trigger"))
    end
    if r and r.checksSecrets then
      said[1] = T("Its custom trigger checks for secret values itself; whether it works in combat is up to that code.")
    elseif r and (r.code or code) then
      said[1] = T("Its custom trigger decides itself whether it works in combat; EverAuras finds nothing in its code that the game is known to keep secret (health, resources, buffs and debuffs, the casts of others, cooldowns, totems, your stats).")
    end
    if r and r.addon then
      said[#said + 1] = T("One of its triggers waits for what another addon sends, so that addon decides whether it works in combat.")
    end
    if r and type(r.unknown) == "table" then unknown = r.unknown end
    if #unknown > 0 then
      said[#said + 1] = T("EverAuras cannot tell whether %s works in combat: look at the display in a fight."):format(table.concat(unknown, T(" or ")))
    end
    return said
  end

  -- The paragraphs on a display without an Aura trigger: the words around the notes (Engine.NoAuraText; r: Engine.TriggerNotes'
  -- answer), and the notes between them, which take(list) adds.
  local function WithoutAura(data, r, level, take)
    local first, final = Ask(Engine.NoAuraText, data, r, level)
    local out = { first }
    take(out)
    out[#out + 1] = final
    return out
  end

  -- What a display does that the engine does not draw: its first paragraph, its level, and the short reasons.
  local function Refused(data, reasons)
    reasons = reasons or {}
    local kinds, shorts = reasons.kind or {}, reasons.short or {}
    local blind, wait, own, short = 0, 0, 0, {}
    for i, why in ipairs(reasons) do
      if kinds[i] == "own" then own = own + 1 elseif kinds[i] == "wait" then wait = wait + 1 else blind = blind + 1 end
    end
    for _, kind in ipairs({ "blind", "wait" }) do                  -- what does not pass by itself first
      for i, why in ipairs(reasons) do
        if kinds[i] ~= "own" and (kinds[i] == "wait") == (kind == "wait") then short[#short + 1] = shorts[i] or why end
      end
    end
    -- (several are numbered: one may have a ';' of its own)
    local said = {}
    for i, why in ipairs(reasons) do said[i] = #reasons > 1 and ("(%d) %s"):format(i, why) or why end
    local why, never = table.concat(said, "; "), Engine.NeverHidden(data)
    if own > 0 and blind + wait == 0 then
      -- beside other triggers it shows all the time only where any one of them is enough
      local s = ((#data.triggers == 1 or data.triggers.disjunctive == "any")
        and T("|cff33ff99Left to WeakAuras:|r %s with 'Show On: Always' shows all the time and needs no engine.")
        or T("|cff33ff99Left to WeakAuras:|r %s with 'Show On: Always' needs no engine: the aura does not decide when it shows.")):format(reasons.own or T("a display"))
      if never then
        return s .. " " .. T("The game never hides this aura from addons, so its conditions and texts work in combat too."), "works", {}
      end
      s = s .. " " .. T("In combat its conditions and texts cannot read the aura; for a display that follows the aura there, pick 'Aura(s) Found' or 'Aura(s) Missing'.")
      if not Engine.ReadsAura(data) then return s, "works", {} end
      return s, "part", { T("in combat its conditions and texts cannot read the aura ('Show On: Always')") }
    end
    if never then
      return T("|cffff8800Not engine-driven:|r WeakAuras tracks this aura itself. The game never hides this aura from addons, so that works in combat too. Why: %s."):format(why), "works", {}
    end
    -- never there in a fight ('In Combat' set to no on its Load tab or in a trigger): what WeakAuras loses there costs it nothing
    if Ask(Engine.OnlyOutOfCombat, data) then
      return T("|cffff8800Not engine-driven:|r WeakAuras tracks this aura itself. In combat it cannot see most auras, but this display is only there out of combat. Why: %s."):format(why), "works", {}
    end
    if blind == 0 and wait > 0 then
      return T("|cffff8800Not engine-driven yet:|r WeakAuras tracks this aura itself, and in combat it cannot see most auras. Why: %s."):format(why), "wait", short
    end
    local look = Engine.BlindLook(data)
    local there = look == "hides" and T(": there the display hides")
                  or look == "missing" and T(": there it looks as if the aura were missing")
                  or look == "shows" and T(": there it finds none, so it can show although the aura is there") or ""
    return T("|cffff8800Not engine-driven:|r WeakAuras tracks this aura itself, and in combat it cannot see most auras%s. Why: %s. /ea blind lists every display like this."):format(there, why), "combat", short
  end

  -- The verdict on a display, nil for a group. plan and reasons: Engine.Classify's answer (both nil: asked now). See above for
  -- the parts: level, blind (never, few, combat or always), drawn (the game draws it now), short (reasons, worst first) and text.
  local function VerdictOf(data, plan, reasons)
    if not plan and reasons == nil then plan, reasons = Engine.Classify(data) end
    local v = { level = "works", drawn = false }
    local first, red, notes, last, shorts = {}, {}, {}, {}, {}
    local function say(level, short)                               -- the Aura triggers' own level, and a reason for it
      if RANK[level] < RANK[v.level] then v.level = level end
      if short then shorts[#shorts + 1] = { RANK[level], #shorts, short } end
    end
    local function take(list, x)
      if type(x) == "string" then
        if x ~= "" then list[#list + 1] = x end
      elseif type(x) == "table" and x.text == nil and x.short == nil then
        for _, n in ipairs(x) do take(list, n) end
      elseif type(x) == "table" then
        take((x.red or x.front) and red or list, x.text)
        if x.red or x.part then say(x.red and "never" or "part", x.short or x.text) end
      end
    end

    -- the triggers that are no Aura triggers: their notes, and their levels
    local trs, aura = type(data.triggers) == "table" and data.triggers or {}, false
    for _, tr in ipairs(trs) do
      if type(tr) == "table" and type(tr.trigger) == "table" and tr.trigger.type == "aura2" then aura = true end
    end
    local r = Ask(Engine.TriggerNotes, data)
    r = type(r) == "table" and r or nil
    local how = (plan or #trs == 1) and "all" or trs.disjunctive or "all"
    -- One an import lost (r.lost) holds nothing back: beside an Aura trigger, where all of them are needed, the display shows
    -- with its aura, and only what that trigger was to check is gone.
    local function level(l, i)
      return l == "always" and aura and how == "all" and r.lost and r.lost[i] and "part" or l
    end
    local because = {}                                            -- a note on another trigger -> what it makes of the display
    local function others(list, weigh)
      local levels = {}
      for i, l in pairs(r and r.level or {}) do
        l = level(l, i)
        if l == "works" and how == "any" and r.calm and r.calm[i] then l = "calm" end
        if RANK[l] or l == "calm" then levels[#levels + 1] = weigh and weigh(l) or l end
      end
      for _, n in ipairs(r and r.notes or {}) do
        local l = level(n.level, n.trigs[1])
        l = weigh and weigh(l) or l
        local text = n.text and Ask(Engine.TriggerNoteText, n)
        if text then because[text] = l; take(list, text) end
        if n.short and RANK[l or ""] then shorts[#shorts + 1] = { RANK[Weigh(how, l)], #shorts, n.short } end
      end
      return levels
    end

    -- The display's level, its other triggers' included. Where they make it blind, and not the aura alone, a red line says so before
    -- everything else (blocked). The notes on those triggers stand right below it, or below what else keeps the game from drawing it: all
    -- that has to change first comes before what it draws then ('Once that is changed').
    local blocked = false
    local function whole(levels)
      local mine = v.level
      v.level = Combine(how, mine, levels)
      local line = v.level ~= mine and Engine.FirstLine(v.level, r) or nil
      if not (line or plan and HIDES[v.level]) then return end
      local up, rest = {}, {}
      for _, p in ipairs(notes) do
        local l = because[p]
        table.insert(l and (l == v.level or HIDES[l] and HIDES[v.level]) and up or rest, p)
      end
      blocked, notes = line ~= nil, rest
      red = line and Engine.JoinLists({ line, unpack(up) }, red) or Engine.JoinLists(red, up)
    end

    local cc, head = Engine.CrowdControlNote(data), nil
    if not aura then
      local level = r and Ask(Engine.TriggerOutcome, data, r)
      v.level = RANK[level or ""] and level or "unknown"
      local secret = SecretCodeNote(data)
      if secret then
        local n = tonumber(tostring(Engine.secretCode[data.uid]):match("%d+"))
        local t = n and type(trs[n]) == "table" and trs[n].trigger
        local dead = #trs == 1 and type(t) == "table" and t.type == "custom"        -- its only trigger: not active where it stops
        secret.part = nil
        say(dead and "combat" or "part", secret.short)
      end
      -- (below a red line first the notes on the triggers that it is about: with 'Any Triggers' not always the worst ones)
      notes = WithoutAura(data, r, v.level, function(list)
        local said, rest = {}, {}
        others(said)
        for _, p in ipairs(said) do table.insert(BLIND[v.level] and because[p] ~= v.level and rest or list, p) end
        take(list, rest)
        take(list, secret)
      end)
    elseif plan then
      local setup = Engine.SetupState(data)
      v.drawn = setup == nil
      if setup == "refused" then
        say("always", T("the game refused to draw it"))
      elseif setup == "wait" then
        first[1] = T("|cffff8800Not engine-driven yet:|r EverAuras can set this display up only out of combat; until then WeakAuras draws it, blind to auras.")
        say("wait", T("EverAuras sets it up again out of combat"))
      end
      -- What the game draws elsewhere than in the display does not go by its other triggers: copies on the members' unit frames, and a
      -- row sorted by the time left of which another child lets the row show. In a fight that costs the display nothing where those
      -- only ask for one ('In Combat'); else it counts as one that works in part: its aura is right, what they check is not.
      local function free(frame)
        -- (what an import lost has its own note in a row; the copies on the unit frames have none of those)
        local held, option = Ask(Engine.HeldBack, data, frame and r or nil)
        if not held then return frame and T("The copies on the unit frames follow only their members and the Load tab, not your other trigger(s).") or nil end
        local fight = held == "fight"
        if frame then
          return { part = fight or nil, short = T("its copies on the unit frames do not go by its other triggers"),
                   text = fight and T("|cffff9933Note:|r the copies on the unit frames follow only their members and the Load tab, not your other trigger(s), so they also show while those say no. What the Load tab can check too, such as 'In Combat', set there instead.")
                          or T("|cffff9933Note:|r the copies on the unit frames follow only their members and the Load tab, not your other trigger(s), so they also show out of combat. Set %s on the Load tab instead."):format(option) }
        end
        return { part = fight or nil, short = T("its row, sorted by the time left, does not go by its other triggers"),
                 text = fight and T("|cffff9933Note:|r the game draws this Dynamic Group as one row, which shows the display's aura while any of its children may show, also while your other trigger(s) say no. Give all children the same ones; what the Load tab can check too, such as 'In Combat', can be set there instead.")
                        or T("|cffff9933Note:|r the game draws this Dynamic Group as one row, which shows the display's aura while any of its children may show, so also out of combat. Give all children the same trigger(s), or set %s on the Load tab instead."):format(option) }
      end
      local gates, levels = {}, {}
      if (plan.gates or 0) > 0 then
        if plan.group and Engine.CopyLayout(data, plan) == "frame" then
          gates[1] = free(true)
        else
          local row = not plan.group and Engine.DynRowPlan(data)
          local sorted = row and row.sorted and Engine.RowIgnores(data, row.ids)
          levels = others(gates, sorted and function(l) return BLIND[l] and "part" or l end)
          local plain = r ~= nil and #gates == 0 and not Engine.OnlyOutOfCombat(data)
          for _, l in ipairs(levels) do plain = plain and l == "works" end
          if sorted then
            local note = free()
            if note then table.insert(gates, 1, note) end
          else
            local said = Unjudged(data, r)
            table.insert(said, 1, plain and T("Your other trigger(s) still decide when the display may show; WeakAuras checks them itself, in combat too.")
                                         or T("Your other trigger(s) still decide when the display may show; WeakAuras checks them itself."))
            table.insert(gates, 1, table.concat(said, " "))
          end
        end
        take(gates, Ask(Engine.CopyNotes, data, plan))
      end
      take(gates, SecretCodeNote(data))
      if setup == "refused" then
        take(notes, gates)                                       -- WeakAuras draws it: nothing else here holds for it
        whole(levels)
        first[1] = (blocked
          and T("|cffff4444Not drawn:|r the game also refused this display (one line in chat says what), so WeakAuras' own %s would show instead. /reload tries again; if it stays, turn off 'Let the game engine draw this aura' and please report that line.")
          or T("|cffff4444Not drawn:|r the game refused this display (one line in chat says what), so WeakAuras' own %s shows all the time instead. /reload tries again; if it stays, turn off 'Let the game engine draw this aura' and please report that line."))
          :format(T(OWN_LOOK[data.regionType] or "icon"))
      else
        local txt, more = Engine.DrivenText(data, plan, gates, setup)
        head = txt
        take(notes, more)
        local line, bad, short = Ask(Engine.DynNote, data)
        if bad then take(red, { text = line, short = short, red = true }) else take(last, line) end
        whole(levels)
        -- (nothing of it shows as it is, or not what it is there for, and what stands above says what to change)
        if not setup and HIDES[v.level] then head = Engine.DrivenText(data, plan, gates, "never") end
      end
    else
      local level, short
      head, level, short = Refused(data, reasons)
      if level == "combat" and how == "custom" and Ask(Engine.ShowsWithout, data, r) then level = "part" end     -- as with 'Any Triggers'
      say(level)
      for _, s in ipairs(short) do shorts[#shorts + 1] = { RANK[Weigh(how, level)], #shorts, s } end
      if level ~= "works" then take(notes, Ask(Engine.ActionNotes, data, nil)) end
      local levels = others(notes)
      take(notes, table.concat(Unjudged(data, r), " "))
      take(notes, SecretCodeNote(data))
      -- the tooltip and the raid mark give nothing here either (Engine.FetchNote)
      take(notes, Ask(Engine.FetchNote, data, false))
      whole(levels)
    end
    take(last, cc)

    v.blind = BLIND[v.level] or false
    v.short = {}
    if RANK[v.level] <= RANK.part then
      table.sort(shorts, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] < b[2] end)
      local said = {}
      for _, s in ipairs(shorts) do
        local c = Engine.ChatForm(s[3])
        if c ~= "" and not said[c] then said[c] = true; v.short[#v.short + 1] = c end
      end
    end
    local all = {}
    for _, list in ipairs({ blocked and red or first, blocked and first or red, { head }, notes, last }) do
      for _, p in ipairs(list) do all[#all + 1] = p end
    end
    v.text = table.concat(all, "\n\n")
    return v
  end
  function Engine.Verdict(data, plan, reasons)
    if type(data) ~= "table" or data.controlledChildren or data.regionType == "group" or data.regionType == "dynamicgroup" then
      return nil
    end
    local ok, v = pcall(VerdictOf, data, plan, reasons)
    if ok then return v end
    Report(v)
    local why = Engine.ChatForm(issecretvalue(v) and T("a secret value") or v)
    return { level = "unknown", blind = false, drawn = false, short = {}, failed = why,
             text = T("EverAuras could not look at this display (%s)."):format(why) }
  end

  -- Whether a party or raid frame shows you now: WeakAuras looks for one, never for the game's own player frame (LibGetFrame's
  -- ignorePlayerFrame). Looked up once a moment, as many displays may ask; true when it cannot be asked: nothing is claimed then.
  local function YouHaveFrame()
    if type(WA.GetUnitFrame) ~= "function" then return true end
    local now, c = GetTime and GetTime() or 0, Engine.youFrame
    if not (c and c.at == now) then
      local ok, f = pcall(WA.GetUnitFrame, "player")
      c = { at = now, found = not ok or f ~= nil }
      Engine.youFrame = c
    end
    return c.found
  end

  -- Where WeakAuras hangs a display by its unit: 'Group by Frame' of its Dynamic Group, else its own 'Anchored To'. The unit is that of
  -- the trigger it takes its 'Dynamic Information' from: an Aura trigger's own Unit setting ("party", "group" or "raid" for one that
  -- watches them all, which is no unit and has no frame), another trigger's, or none. A nameplate is looked up for nameplate1 to
  -- nameplate40 only (AuraEnvironment.lua GetUnitNameplate), and a display without a frame is hidden (DynamicGroup.lua
  -- DoPositionChildrenPerFrame; HiddenFrames in GetAnchorFrame), with all the engine draws in it; one that is anchored by itself
  -- stays at its place when it has no unit at all. Copies on the members' unit frames hang on their own (Engine.CopyLayout "frame").
  function Engine.PlaceNote(data, plan)
    if type(data) ~= "table" or not plan then return {} end
    local gdata = data.parent and WA.GetData(data.parent)
    local whole = plan.group ~= nil                              -- watches a whole group
    local lacks = whole and plan.group.pattern == "lacks"        -- ... for the members without the aura ('< 100%')
    -- di: the trigger it hangs by (the first active one, unless one is picked: they all have to be). own: an Aura trigger; bare: one
    -- that stores no unit ('Conditions', a spell's cooldown ...); unit: the unit, nil where there is none or nobody knows (custom
    -- code may give one)
    local trs, aura, own, bare, unit = data.triggers, nil, false, false, nil
    for i = #trs, 1, -1 do if plan.auraTriggers[i] then aura = i end end
    local di = trs[trs.activeTriggerMode or 0] and trs.activeTriggerMode or 1
    local t = type(trs[di]) == "table" and trs[di].trigger
    if plan.auraTriggers[di] then
      own, unit = true, not whole and plan.unit or nil
    elseif type(t) == "table" and t.type ~= "custom" then
      local p = (Private.event_prototypes or {})[t.event or ""]
      if type(p) == "table" and type(p.args) == "table" then
        bare = p.statesParameter ~= "unit"
        for _, a in ipairs(p.args) do if a.name == "unit" then bare = false end end
        unit = not bare and t.unit or nil
      end
    end
    local none = whole and (own or bare)                         -- watches a whole group, and has no unit from elsewhere
    -- it may hang on a nameplate: by a trigger on nameplates, or one of which the unit is not known
    local plates = not own and not bare and (type(unit) ~= "string" or unit == "nameplate" or unit == "member")
    -- hangs by your own unit, and no party or raid frame shows you (where: the setting)
    local function onlyYou(where)
      if unit ~= "player" or YouHaveFrame() then return {} end
      local text = T("|cffff4444Shown only where a party or raid frame shows you:|r '%s' never uses the game's own player frame, so nothing is seen while you are alone, or without raid-style party frames."):format(where)
      if not own then text = text .. " " .. T("The display goes by trigger %d here, from which it takes its 'Dynamic Information'."):format(di) end
      return { { part = true, front = true, short = T("it shows only where a party or raid frame shows you ('%s')"):format(where), text = text } }
    end
    if type(gdata) == "table" and gdata.regionType == "dynamicgroup" then
      -- 'Custom' growth has no 'Group by Frame'; what WeakAuras does not know there it takes for Nameplates (createAnchorPerUnitFunc)
      if not gdata.useAnchorPerUnit or gdata.grow == "CUSTOM" then return {} end
      local how = gdata.anchorPerUnit
      if how == "UNITFRAME" then
        if whole and plan.group.clones then
          return { T("|cffff9933Note:|r a member gets a copy only where WeakAuras finds a party or raid frame of theirs. The game's own player frame does not count: to see a copy on yourself, use raid-style party frames.") }
        elseif none then
          return { { red = true, short = T("its group uses 'Group by Frame: Unit Frames', which has no place for it"),
                     text = T("|cffff4444Not drawn:|r 'Group by Frame: Unit Frames' places a display by its unit, and one that watches a whole group has none, so nothing of it shows.")
                            .. " " .. (lacks
                              and T("For a copy on the frame of each member who lacks the aura, tick 'Auto-Clone (Show All Matches)' and 'Combine Matches Per Unit', set 'Show Matches for' to 'Unaffected' and untick 'Unit Count'; or move the display to another group.")
                              or T("Tick 'Auto-Clone (Show All Matches)' for a copy on each member's frame, or move the display to another group.")) } }
        elseif bare then
          return { { red = true, short = T("its group uses 'Group by Frame: Unit Frames', which has no place for it"),
                     text = T("|cffff4444Not drawn:|r 'Group by Frame: Unit Frames' places a display by its unit, and trigger %d, from which it takes its 'Dynamic Information', has none, so nothing of it shows. On the Trigger tab, set 'Dynamic Information' to trigger %d (the Aura trigger)."):format(di, aura) } }
        end
        return onlyYou(T("Group by Frame: Unit Frames"))
      elseif how == "CUSTOM" then
        if none then
          return { { part = true, front = true, short = T("its group uses 'Group by Frame: Custom Frames', whose code may have no place for it"),
                     text = T("|cffff4444Probably not drawn:|r 'Group by Frame: Custom Frames' places a display by its unit, and one that watches a whole group has none, so it depends on your anchor code whether it shows.")
                            .. " " .. (lacks
                              and T("For a copy on the frame of each member who lacks the aura, pick 'Unit Frames', tick 'Auto-Clone (Show All Matches)' and 'Combine Matches Per Unit', set 'Show Matches for' to 'Unaffected' and untick 'Unit Count'.")
                              or T("For a copy on each member's frame, pick 'Unit Frames' and tick 'Auto-Clone (Show All Matches)'.")) } }
        end
      elseif not plates then
        return { { red = true, short = T("its group uses 'Group by Frame: Nameplates', which has no place for it"),
                   text = T("|cffff4444Not drawn:|r 'Group by Frame: Nameplates' works only for triggers whose Unit is 'Nameplate', which the engine cannot draw, so nothing of this display shows. Move it to another group, or untick 'Group by Frame'.") } }
      end
    elseif data.anchorFrameType == "NAMEPLATE" and not plates then
      return { T("|cffff9933Note:|r 'Anchored To: Nameplates' works only for triggers whose Unit is 'Nameplate', which the engine cannot draw: this display is drawn at its place on the screen or in its group.") }
    elseif data.anchorFrameType == "UNITFRAME" then
      if whole and own then
        return { { red = true, short = T("it is 'Anchored To: Unit Frames', which has no place for it"),
                   text = T("|cffff4444Not drawn:|r 'Anchored To: Unit Frames' places a display by its unit, and one that watches a whole group has none, so nothing of it shows. Pick 'Anchored To: Screen/Parent Group' instead.") } }
      end
      return onlyYou(T("Anchored To: Unit Frames"))
    end
    return {}
  end

  -- Two ways another trigger gets between a display and what the game draws of its one Aura trigger (with several under 'All
  -- Triggers' Engine.Classify refuses both): WeakAuras takes the display's state from a trigger that makes copies of it, and draws
  -- those itself (the engine leaves clones alone, Engine.Sync), or custom code waits for news of the Aura trigger, whose state is
  -- constant while its unit is there.
  function Engine.CopyNotes(data, plan)
    local out = {}
    -- (copies on the members' unit frames do not hang on the display's own frame, nor do they go by its other triggers)
    if plan.ands or not Engine.Gated(data, plan) then return out end
    local trs, aura = data.triggers, nil
    for i = #trs, 1, -1 do if plan.auraTriggers[i] then aura = i end end
    local di = trs[trs.activeTriggerMode or 0] and trs.activeTriggerMode or 1         -- the first active one: they all have to be
    local t = not plan.auraTriggers[di] and type(trs[di]) == "table" and trs[di].trigger
    if type(t) == "table" and Engine.MakesCopies(t) then
      if t.type == "custom" then                                 -- a Trigger State Updater: only its code knows how many
        out[1] = T("|cffff9933Note:|r the display takes its 'Dynamic Information' from the custom trigger %d. Copies its code may make are drawn by WeakAuras itself, whether the aura is there or not, and what the game draws is then usually not seen. To be sure, set 'Dynamic Information' on the Trigger tab to trigger %d (the Aura trigger)."):format(di, aura)
      else
        out[1] = { red = true, short = T("trigger %d makes copies of it, which WeakAuras draws whether the aura is there or not"):format(di),
                   text = T("|cffff4444Copies from trigger %d:|r the display takes its 'Dynamic Information' from trigger %d, which makes a copy of it for each unit or event. WeakAuras draws those copies itself, whether the aura is there or not, and what the game draws is then usually not seen. On the Trigger tab, set 'Dynamic Information' to trigger %d (the Aura trigger)."):format(di, di, aura) }
      end
    end
    for i = 1, #trs do
      local c = type(trs[i]) == "table" and trs[i].trigger
      if type(c) == "table" and c.type == "custom" and (c.custom_type == "event" or c.check ~= "update") then
        local said = {}
        for nums in tostring(c.events or ""):upper():gmatch("TRIGGER:([%d:]+)") do
          for k in nums:gmatch("%d+") do
            k = tonumber(k)
            if plan.auraTriggers[k] and not said[k] then
              said[k] = true
              out[#out + 1] = { part = true, short = T("its custom trigger %d waits for news of the Aura trigger, which tells only when its unit comes or goes"):format(i),
                text = T("|cffff9933Note:|r the custom trigger %d waits for news of Aura trigger %d (TRIGGER:%d). On a display the game draws, that trigger only tells when its unit comes or goes, not when the aura does."):format(i, k, k) }
            end
          end
        end
      end
    end
    return out
  end

  -- A debuff on you matched by its properties (AnalyseAuraTrigger; p: the Aura trigger's part of the plan): what counts as it, in
  -- combat and out of it. missing: the display shows while it is gone.
  function Engine.ApproxNotes(p, missing)
    local okN, spell = pcall(C_Spell.GetSpellName, p.firstId)
    spell = (okN and type(spell) == "string" and not issecretvalue(spell) and spell ~= "") and spell or T("the debuff")
    local fp = p.fingerprint
    if not fp then                                             -- only the player's own 'Longest duration' is known
      return T("|cffff9933Approximation:|r the game does not let addons pick a debuff on you by its spell, in combat or out, and EverAuras has not seen %s on you yet. Until then any debuff on you that lasts at most %s s (your setting) counts. Let it land on you once out of combat and EverAuras learns the rest.")
        :format(spell, tostring(p.byDuration))
    end
    local parts = {}
    if p.byDuration > 0 then
      parts[#parts + 1] = T("lasting at most %s s%s"):format(tostring(p.byDuration), p.durationFromSetting and T(" (your setting)") or "")
    else
      parts[#parts + 1] = T("without a duration")
    end
    parts[#parts + 1] = (type(fp.dispel) == "string" and fp.dispel ~= "") and T("dispel type %s"):format(fp.dispel) or T("any dispel type")
    local n = 0
    for _, k in ipairs(FP_FLAGS) do if type(fp.flags[k]) == "boolean" then n = n + 1 end end
    parts[#parts + 1] = T("%d more of its properties"):format(n)
    local out = { (missing
      and T("|cffff9933Approximation:|r the game does not let addons pick a debuff on you by its spell, in combat or out, so any debuff on you that looks like %s did when it landed on you counts as it: %s. Another debuff that fits all of this counts too.")
      or T("|cffff9933Approximation:|r the game does not let addons pick a debuff on you by its spell, in combat or out, so this shows any debuff on you that looks like %s did when it landed on you: %s. Another debuff that fits all of this counts too."))
      :format(spell, table.concat(parts, ", ")) }
    if fp.flags.isFromPlayerOrPlayerPet == false and (p.filterString or ""):find("PLAYER") then
      out[2] = { part = true, short = T("'Own Only' is on, but its debuff is not put on you by you, so it never counts"),
                 text = T("|cffff9933Note:|r %s was not put on you by you, but 'Own Only' is on, so it never counts. Turn 'Own Only' off."):format(spell) }
    end
    return out
  end

  -- Target and focus: the game lets addons pick a debuff by its spell only on someone you cannot help, and a buff only on someone
  -- you can (AnalyseAuraTrigger's warn), in combat and out of it. absent: the display shows something without the aura. A buff on
  -- an enemy counts as blind in part: there is no such display that finds it there.
  function Engine.FriendNotes(plan, absent)
    local out, said = {}, {}
    local function note(warn, unit, rest, short)
      local focus = unit == "focus"
      out[#out + 1] = (warn == "friendly")
        and T("|cffff9933Note:|r the game does not let addons pick this debuff by its spell on someone you can help, in combat or out.")
            .. " " .. rest:format(focus and T("a friendly focus") or T("a friendly target"))
        or { part = true, short = short, text = T("|cffff9933Note:|r the game does not let addons pick this buff by its spell on someone you cannot help, in combat or out.")
            .. " " .. rest:format(focus and T("an enemy or neutral focus") or T("an enemy or neutral target")) }
    end
    if plan.warn then
      said[plan.warn] = true
      note(plan.warn, plan.unit, absent and T("So on %s this display shows the aura as missing.")
        or plan.warn == "friendly" and T("So on %s this display finds nothing. To track debuffs there, leave the spell names empty and use 'Debuff Type'.")
        or T("So on %s this display finds nothing. To track buffs there, leave the spell names empty and use 'Debuff Type' or 'Is Stealable'."),
        absent and T("the game does not let addons pick its buff by spell on an enemy or neutral unit, where it counts as missing")
        or T("the game does not let addons pick its buff by spell on an enemy or neutral unit, where it finds nothing"))
    end
    -- 'All Triggers': the same of the other Aura triggers
    for _, a in ipairs(plan.ands or {}) do
      if a.warn then
        note(a.warn, a.unit, T("So on %%s the aura of trigger %d always counts as missing."):format(a.trig),
          T("the game does not let addons pick a buff by its spell on an enemy or neutral unit, where one of its auras counts as missing"))
        if said[a.warn] then                                     -- (the reason stands above already)
          local n = out[#out]
          local text = (type(n) == "table" and n.text or n):gsub("^(|cffff9933Note:|r ).* So on ", "%1" .. T("for the same reason, on "))
          out[#out] = type(n) == "table" and { part = n.part, short = n.short, text = text } or text
        end
        said[a.warn] = true
      end
    end
    return out
  end

  -- The aura and where it is, in words, for a display the game draws: "a debuff cast by you, on your target".
  local ON_UNIT = { player = "on you", target = "on your target", focus = "on your focus", pet = "on your pet" }
  function Engine.AuraWords(data, plan)
    -- 'Own Only' (the filter's PLAYER), where every part of the display has it
    local parts = plan.parts and { plan.parts.missing or plan.parts.found, plan.parts.found } or { plan, plan.missingPart }
    for _, rp in ipairs(plan.parts and plan.parts.remaining or {}) do parts[#parts + 1] = rp.part end
    local own = #parts > 0
    for _, p in ipairs(parts) do own = own and (p.filterString or ""):find("PLAYER", 1, true) ~= nil end
    local where, g = nil, plan.group
    if g then
      where = g.scope == "raid" and T("on each member of the raid")
              or Engine.RaidSet(g, g.clones and Engine.CopyLayout(data, plan) or "stack") and T("on each member of your party or raid")
              or T("on each member of your party")
    else
      where = ON_UNIT[plan.unit] and T(ON_UNIT[plan.unit]) or T("on %s"):format(tostring(plan.unit))
    end
    if plan.filter == "HARMFUL" then return (own and T("a debuff cast by you, %s") or T("a debuff %s")):format(where) end
    return (own and T("a buff cast by you, %s") or T("a buff %s")):format(where)
  end

  -- What such a display loses, behind 'Not available:' in its first sentence: conditions, texts where its type has any, and
  -- what On Show and On Hide do as the aura comes or goes (none of that on 'Show On: Always', where they stay WeakAuras' own).
  function Engine.LostWords(data, plan)
    local rt, all = data.regionType, plan.group and plan.group.pattern == "all"
    local found = plan.mode == "active" and not plan.group
    local list = { plan.mode == "always" and T("conditions on the aura other than 'Aura(s) Found', 'Stacks' and 'Remaining Duration'")
                   or found and (plan.missingPart and T("conditions on the aura other than 'Stacks'")
                              or T("conditions on the aura other than 'Stacks' and 'Remaining Duration'"))
                   or all and T("conditions on the aura other than 'Aura(s) Found'") or T("conditions on the aura") }
    if rt ~= "model" and rt ~= "stopmotion" then
      list[2] = plan.mode == "missing" and T("texts with its values") or (found or all) and T("texts with other values of the aura")
                or T("texts with other values of it")
    end
    if plan.mode == "always" then return table.concat(list, T(", and ")) end
    local sound = Engine.SoundMoment(data, plan, "start") or Engine.SoundMoment(data, plan, "finish")
    list[#list + 1] = sound and T("and On Show and On Hide actions as the aura comes or goes (a sound file excepted)")
                      or T("and On Show and On Hide actions as the aura comes or goes, sounds too")
    return table.concat(list, ", ")
  end

  -- The line on the sounds the game plays itself for On Show and On Hide, and on those nobody plays; nil where none is set.
  function Engine.SoundText(data, plan)
    if plan.mode == "always" then return nil end                  -- WeakAuras' own (Engine.ActionNotes)
    if plan.group then return Engine.GroupSoundText(data, plan) end
    local acts = type(data.actions) == "table" and data.actions or {}
    local said, off, plays = {}, {}, {}
    for _, when in ipairs({ "start", "finish" }) do
      local src, why = SoundSource(acts[when])
      if src or why == "kit" then
        local label = when == "start" and T("'On Show'") or T("'On Hide'")
        local no = Engine.NoSound(plan, when) or why == "kit" and T("the game plays sound files only, no Sound Kit ID")
        if no then
          off[#off + 1] = { label, no }
        else
          local moment, more = Engine.SoundMoment(data, plan, when), ""
          if plan.nameless then
            local _, n, fromTables = SeenIds(plan)
            if n == 0 then
              said[#said + 1] = T("%s sound waits until EverAuras has seen a matching aura out of combat, as the game plays aura sounds by spell only"):format(label)
              moment = nil
            else
              more = (fromTables > 0 and T(" (%s so far, from the game's own data and the auras EverAuras has seen)")
                      or T(" (%s so far; it learns more from every aura it sees out of combat)")):format(n == 1 and T("1 spell") or T("%d spells"):format(n))
            end
          end
          plays[#plays + 1] = when
          if moment then
            said[#said + 1] = T("%s sound plays when %s"):format(label, moment) .. (plan.stacks and T(", whatever its stacks") or "") .. more
          end
        end
      end
    end
    return Engine.SoundLine(data, plan, plays, said, off)
  end

  -- The paragraphs on a group trigger's copies: one for each member of your party or raid, and where.
  function Engine.CopyText(data, plan)
    local g = plan.group
    local layout = g.clones and Engine.CopyLayout(data, plan) or "stack"
    local raidSet = Engine.RaidSet(g, layout)         -- Smart Group's clones in a row keep to your party
    local who = g.scope == "raid" and T("the raid") or raidSet and T("your party or raid") or T("your party")
    who = (g.ignoreSelf and T("%s (without you)") or T("%s (you included)")):format(who)
    local s
    if g.clones then
      local where
      if layout == "frame" then
        where = T("Each copy is on its member's unit frame.")
      elseif layout == "row" then
        local gdata = data.parent and WA.GetData(data.parent)
        local grow = type(gdata) == "table" and gdata.grow or "RIGHT"
        local way = ({ LEFT = "to the left", RIGHT = "to the right", UP = "upwards", DOWN = "downwards" })[grow]
        local types = not way and rawget(Private, "grow_types") or {}
        where = way and T("They stand in a row %s, one fixed place per member."):format(T(way))
                or T("They stand in a row to the right (the group's '%s' cannot be followed), one fixed place per member."):format(tostring(types[grow] or grow))
      else
        where = T("They all lie on the same spot, as in WeakAuras without a Dynamic Group: you see the top one.")
      end
      s = (g.pattern == "all" and T("|cff33ff99Auto-Clone:|r a copy for each member of %s, in combat too: their aura while they have it, your display while they lack it. %s")
           or g.pattern == "lacks" and T("|cff33ff99Auto-Clone:|r a copy for each member of %s who lacks the aura, in combat too. %s")
           or T("|cff33ff99Auto-Clone:|r a copy for each member of %s who has the aura, with that member's aura, in combat too. %s")):format(who, where)
    else
      s = (g.pattern == "lacks" and T("|cff33ff99Group:|r it shows while any member of %s lacks the aura, in combat too.")
           or T("|cff33ff99Group:|r it shows while any member of %s has the aura, in combat too: that member's aura, the top one when several have it.")):format(who)
      if g.pattern ~= "lacks" and data.regionType == "aurabar" then s = s .. " " .. T("The others show through a see-through background.") end
    end
    local skip = {}
    if g.ignoreDead then skip[#skip + 1] = T("dead") end
    if g.ignoreDisconnected then skip[#skip + 1] = T("offline") end
    if g.ignoreInvisible then skip[#skip + 1] = T("out of checking range") end
    if #skip > 0 then
      local last = table.remove(skip)
      s = s .. " " .. T("Members who are %s do not count."):format(#skip > 0 and (table.concat(skip, ", ") .. T(" or ") .. last) or last)
    end
    local lk = g.pattern == "all" and plan.buffed
    if lk and (#lk.on.changes > 0 or #lk.off.changes > 0) then
      s = s .. " " .. T("Conditions on 'Aura(s) Found' are drawn for each member.")
    end
    if g.scope == "party" then
      s = s .. " " .. T("In a raid it watches your own group only.")
    elseif not raidSet then
      s = s .. " " .. T("In a raid the row keeps to your own group. For the whole raid, pick Unit 'Raid', or group by 'Group by Frame: Unit Frames'.")
    else
      if g.scope == "raid" then s = s .. " " .. T("Outside a raid nothing shows.") end
      if layout == "row" then s = s .. " " .. T("The row has 40 places; a Dynamic Group with 'Group by Frame: Unit Frames' suits a raid better.") end
      -- (made at safe time only: Engine.Schedule)
      if not Engine.RaidCopiesMade(data) then
        s = s .. " " .. (g.scope == "raid" and T("It is set up the first time you are in one, out of combat and not in a PvP match.")
                         or T("It is set up for a raid the first time you are in one, out of combat and not in a PvP match; until then it shows your own party."))
      end
    end
    local out = { s }
    if data.regionType == "aurabar" and layout ~= "stack" then
      out[2] = layout == "row"
        and { part = true, short = T("the bars of all group members lie on the first place"),
              text = T("|cffff4444Note:|r the members' bars all lie on the first place, on top of each other. Use an Icon or a Texture for a row of members.") }
        or { red = true, short = T("a Progress Bar's copies cannot be placed on the members' unit frames"),
             text = T("|cffff4444Not drawn:|r a Progress Bar's copies cannot be placed on the members' frames yet; only its glow shows there. Use an Icon or a Texture.") }
    end
    if raidSet and Engine.DevRaidAlias() then
      out[#out + 1] = T("|cffff9933DEV ALIAS:|r raid1 to raid40 stand for you, party1, party2 and party3 in turn (foreverEngine.devRaidAlias, '/faengine devalias'), to see 40 copies with 4 players. Switch it off for real raids.")
    end
    return out
  end

  -- The border (nil for a display that has none to show), the glow, and what is not drawn of them, in the first sentence of an
  -- Icon or a Progress Bar. A group trigger's copies on unit frames or in a row draw the border themselves (Engine.OwnBorder,
  -- Engine.CopyBorder), unless a condition WA applies itself changes it: then only WA's own is left, on the display itself,
  -- which is the first place of a row and is hidden in a Dynamic Group that groups by unit frame.
  local function Decor(data, plan)
    local any, layout = Engine.AnyBorder(data, plan), plan.group and plan.group.clones and Engine.CopyLayout(data, plan) or nil
    local none = layout == "frame" and T("the border, as a condition changes it") or nil
    local waBorder = any and layout == "row" and T("WeakAuras' own border at the row's first place only, as a condition changes it (also while nothing is drawn)") or nil
    if data.regionType == "aurabar" then
      local glow = T("the glow (shown only while the bar is, animated like WeakAuras' own; one on the bar's fill goes around the whole bar)")
      if any and (waBorder or none) and Engine.BorderLive(data, plan) then return waBorder, glow, none end
      return Engine.BarBorderKept(data, plan, layout == "frame"), glow
    elseif plan.mode == "always" then
      return any and T("border") or nil, T("glow")
    elseif plan.group and plan.group.pattern == "all" then
      -- each copy draws the border and glow in both parts (the live aura's slot, the Missing clip)
      local glow = T("the glow (with the aura and without it, animated like WeakAuras' own)")
      if not any then return nil, glow end
      if Engine.OwnBorder(data, plan) then return T("the border (with the aura and without it)"), glow end
      return waBorder, glow, none
    end
    local border, glow = T("the border (also while nothing is drawn)"), T("the glow (shown only while the icon is, animated like WeakAuras' own)")
    local with, own = T("the border (shown only while the icon is)"), T("WeakAuras' own border, as a condition changes it (also while nothing is drawn)")
    if plan.mode == "active" and not plan.missingPart then
      if Engine.OwnBorder(data, plan) or not Engine.BorderLive(data, plan) then border = with       -- (the second: switched on by a look)
      elseif any and none then return nil, glow, none
      elseif waBorder then border = waBorder
      elseif #Engine.BorderSpecs(data) > 0 then border = own end
    elseif plan.mode == "missing" then
      if Engine.CopyBorder(data, plan, layout) or Engine.MissingBorder(data, plan) then border = with   -- each copy's, or in the Missing clip
      elseif any and none then return nil, glow, none
      elseif waBorder then border = waBorder
      elseif not plan.group and #Engine.BorderSpecs(data) > 0 and Engine.BorderLive(data, plan) then border = own end
    end
    return any and border or nil, glow
  end

  -- whether a Glow of the display is on
  local function HasGlow(data)
    for _, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
      if type(sub) == "table" and sub.type == "subglow" and sub.glow then return true end
    end
    return false
  end

  -- The first sentence of a display the game draws: whose aura, what it draws and when, what it keeps of the display's settings,
  -- what it does not draw, and what is lost. setup: Engine.SetupState's answer, or "never" for one of which nothing shows as it is.
  local function FirstSentence(data, plan, setup)
    local rt, group = data.regionType, plan.group
    local all = group and group.pattern == "all"                  -- Auto-Clone 'All': the live aura, or the display while it is missing
    local both = all or (plan.missingPart and not plan.stacks)    -- (without a Stack Count its conditions on stacks make the looks)
    local when = both and T("both while the aura is present and while it is absent")
                 or plan.missingPart and T("while the aura is absent and while its stacks match (below), nothing otherwise")
                 or plan.mode == "missing" and T("while the aura is absent and nothing while it is present")
                 or T("while the aura is present and nothing while it is absent")
    -- the sub-texts, with the aura's name where the game writes it (name); a group's copies draw only the ones the game writes
    local function texts(name)
      if plan.mode == "missing" then
        return group and "" or T(", texts without the aura's time or stacks (%n and %i of one tracked spell are fine)")
      elseif group then
        return name and T(", texts with the aura's time, stacks and name (%p, %t, %s, %n)") or T(", texts with the aura's time and stacks (%p, %t, %s)")
      end
      return name and T(", texts with the aura's time, stacks and name (%p, %t, %s, %n), %i of one tracked spell")
             or T(", texts with the aura's time and stacks (%p, %t, %s), %n and %i of one tracked spell")
    end
    local glow = T(", the glow (shown only while the texture is, animated like WeakAuras' own)")
    local does, kept, lost = nil, nil, {}
    local function border(has) if has then lost[#lost + 1] = T("the border") end end

    if plan.parts then
      local at, missing, soon, g = {}, plan.parts.missing, false, HasGlow(data)
      for i, rp in ipairs(plan.parts.remaining) do
        at[#at + 1] = ((i == 1 and not missing and not plan.parts.found) and T("while the aura has %s left") or T("while it has %s left")):format(T(REM_TEXT[rp.op]):format(tostring(rp.x)))
        soon = soon or rp.op == "<" or rp.op == "<="
      end
      -- a still glow becomes an animated one once the aura's whole duration is known (only on a part that runs out)
      local known = plan.parts.lateTotal and tostring(plan.parts.lateTotal)
      local once = soon and T(" (animated once EverAuras knows how long the aura lasts: from seeing it out of combat, or from the spell's description)") or ""
      if plan.parts.found then
        does = not g and T("shows the live aura while it is present, nothing while it is absent")
               or T("shows the live aura while it is present and adds the glow %s"):format(table.concat(at, T(" or ")))
                  .. (known and T(", animated (the aura lasts %s s)"):format(known) or T(", as a still glow") .. once)
        local has = Engine.OwnBorder(data, { mode = "active" })
        kept = T("size, groups") .. texts() .. T(", the colour, desaturation and zoom set on the Display tab") .. (has and T(", the border (shown only while the aura is)") or "")
        border(not has and #Engine.BorderSpecs(data) > 0)
      else
        if missing then table.insert(at, 1, T("while the aura is absent")) end
        does = T("shows your icon %s, and nothing otherwise"):format(table.concat(at, T(" or ")))
        kept = T("size, groups, plain texts and a '%p' that stands alone, the colour and zoom set on the Display tab")
        if g then
          kept = kept .. (known and T(", the glow, animated like WeakAuras' own")
            or missing and T(", the glow, animated like WeakAuras' own while the aura is missing and still while it runs out") .. once
            or T(", a still glow") .. once)
        end
        border(Engine.AnyBorder(data, plan))
        lost[#lost + 1] = missing and T("on the icon for the time left also the swipe, the stacks and the desaturation") or T("the swipe, the stacks and the desaturation")
      end
    elseif rt == "text" then
      local tp = TextPlan(data)
      local kind, lone = tp and tp.kind, tp and tp.pure and tp.parts[1].key
      local what = T("your text")
      if kind == "dur" then
        what = lone == "p" and T("the aura's time left, counted down by the game,") or lone == "t" and T("the aura's total duration")
               or T("your text with the aura's time, counted down by the game,")
      elseif kind == "count" then
        what = lone and T("the aura's stacks") or Engine.PairRuleOK(tp, plan) == false and T("your text with the aura's stacks (0 stacks read 0)")
               or T("your text with the aura's stacks (0 stacks leave the number out, as in WeakAuras)")
      elseif kind == "name" then
        what = T("the aura's name")
      elseif kind == "pair" then
        -- the stacks' rules are tested when the look is applied (Engine.PairStackFormatter)
        what = Engine.PairRuleOK(tp, plan) == false and T("your text with the aura's time and stacks (0 stacks read 0)")
               or T("your text with the aura's time and stacks (0 stacks leave the number out, as in WeakAuras)")
      end
      does = T("shows %s %s"):format(what, when)
      kept = T("groups, font, size, outline (SLUG drawn as a normal outline), colour, shadow, justify and width")
             .. ((kind == "dur" or kind == "pair") and T(", and the 'Time Format' of its time") or "")
    elseif rt == "model" then
      does = T("shows your model %s"):format(when)
      kept = T("size, groups, the model file or display ID, its position or transform, rotation, portrait zoom, animation and alpha")
      border(data.border)
    elseif rt == "stopmotion" then
      does = T("plays your animation %s"):format(when)
      kept = T("size, groups, the texture's frames, frame rate, 'Loop' or 'Forward, Reverse Loop', 'Inverse', 'Animation End', colours, desaturation, blend mode and the background frame")
    elseif rt == "texture" then
      does = T("shows your texture %s"):format(when)
      kept = T("size, groups, texture, colour, rotation, mirror, desaturation, blend mode") .. texts(true) .. glow
      border(Engine.AnyBorder(data, plan))
    elseif rt == "progresstexture" then
      if Engine.UsesArcPieces(data) then
        local n, step = Engine.ArcPieces(data)
        does = T("shows the texture while the aura is present, and its arc runs out with the aura (it grows with 'Inverse'), in %d steps of %s degrees"):format(n, ("%.1f"):format(step))
        kept = T("size, groups, textures, colours, desaturation, blend mode, crop, mirror, rotation, legacy rotation, start and end angle, the direction, the background")
      elseif IsCircular(data) then
        does = T("shows the texture while the aura is present, and the game's cooldown swipe sweeps it away as the aura runs out (with 'Inverse' it draws the time gone)")
        kept = T("size, groups, textures, colours, crop, mirror, rotation, start angle, the background")
        lost[1] = T("on the sweeping part desaturation, blend mode and legacy rotation")
      else
        does = T("shows the texture while the aura is present and empties it as the aura runs out (with 'Inverse' it fills it)")
        kept = T("size, groups, textures, colours, desaturation, blend mode, crop, rotation, mirror, 'Compress', the background")
        lost[1] = T("slanted ends (they are straight)")
      end
      kept = kept .. texts(true) .. glow
      border(Engine.AnyBorder(data, plan))
    else
      does = T(MODE_TEXT[both and "always" or plan.missingPart and "refresh" or plan.mode])
      local line, shine, gone = Decor(data, plan)
      lost[1] = gone
      kept = T("size, groups") .. texts(rt == "aurabar")
             .. (rt == "aurabar" and T(", the bar colours and gradient, the icon's colour, desaturation and zoom") or T(", the colour, desaturation and zoom set on the Display tab"))
             .. (line and plan.mode == "always" and T(", border and glow") or (line and (", " .. line) or "") .. ", " .. shine)
      -- the numbers on the swipe of the live aura
      if rt == "icon" and plan.mode ~= "missing" and data.cooldown and not data.cooldownTextDisabled then
        kept = kept .. T("; cooldown numbers count like the buff frame")
      end
    end
    return (setup == "wait" and T("|cff33ff99Once it is set up,|r the game draws this aura itself, also in combat (%s). It %s. Kept: position, %s.%s Not available: %s.")
            or setup == "never" and T("|cff33ff99Once that is changed,|r the game draws this aura itself, also in combat (%s). It %s. Kept: position, %s.%s Not available: %s.")
            or T("|cff33ff99Engine-driven:|r the game draws this aura itself, also in combat (%s). It %s. Kept: position, %s.%s Not available: %s."))
      :format(Engine.AuraWords(data, plan), does, kept, #lost > 0 and (" " .. T("Not drawn: %s."):format(table.concat(lost, "; "))) or "", Engine.LostWords(data, plan))
  end

  -- The status text of a display the game draws: its first sentence, and the notes on it in the order they are said, each a paragraph
  -- of its own (gates: what there is to say on its other triggers; setup: Engine.SetupState's answer).
  function Engine.DrivenText(data, plan, gates, setup)
    local notes = {}
    local function add(n) notes[#notes + 1] = n end            -- (nil adds nothing)
    if (plan.parts or plan.missingPart) and Engine.HasGlowPartChoice(data) and (data.foreverEngineGlowPart or "both") ~= "both" then
      add(data.foreverEngineGlowPart == "remaining"
        and (plan.missingPart and T("The glow is drawn only on the live aura.") or T("The glow is drawn only while it runs out."))
        or T("The glow is drawn only while the aura is missing."))
    end
    -- Found + Remaining Time: the time left only adds a glow
    if plan.parts and plan.parts.found and not HasGlow(data) then
      add(T("|cffff9933Note:|r the trigger with 'Remaining Time' adds nothing: it can only switch on a glow here, and this display has none that is on. Add a Glow on the Display tab."))
    end
    if data.regionType == "text" and (TextPlan(data) or {}).kind == "pair" then
      if data.automaticWidth == "Fixed" then
        add(T("|cffff9933Note:|r time and stacks are drawn on one line at their own width: the fixed width only places them, and the text does not wrap."))
      end
      if Engine.TextChainPoint(data) == "CENTER" then
        add(T("|cffff9933Note:|r time and stacks are centred by an estimate of their width, so the text may sit a pixel or two off."))
      end
    end
    add(gates)
    if plan.ands then
      local there, gone, when = {}, {}, {}
      for _, a in ipairs(plan.ands) do table.insert(a.mode == "missing" and gone or there, a.trig) end
      if #there > 0 then
        when[1] = (#there == 1 and T("the aura of trigger %s is there") or T("the auras of triggers %s are all there")):format(table.concat(there, ", "))
      end
      if #gone > 0 then
        when[#when + 1] = (#gone == 1 and T("the aura of trigger %s is missing") or T("the auras of triggers %s are all missing")):format(table.concat(gone, ", "))
      end
      add(T("|cff33ff99All Triggers:|r shown only while %s, in combat too. Icon, time, stacks, texts, conditions and animations are those of trigger %d; 'Dynamic Information' on the Trigger tab picks another Aura trigger.")
        :format(table.concat(when, T(" and ")), plan.drawn))
    end
    if plan.nameless then
      local icon = data.regionType == "icon" or (data.regionType == "aurabar" and data.icon)
      local yours = (plan.filterString or ""):find("PLAYER", 1, true)                   -- 'Own Only'
      add(T("|cff33ff99By properties:|r no spell is named, so any %s%s counts. When several match, the game shows one of them%s.")
        :format(plan.filter == "HARMFUL" and (yours and T("debuff cast by you") or T("debuff")) or yours and T("buff cast by you") or T("buff"), plan.propsText and (" " .. T("that is %s"):format(plan.propsText)) or "",
                icon and (Engine.ManualIcon(data) and T(", with your Manual Icon") or T(", with its own icon")) or ""))
    elseif plan.propsText then
      add(T("Only auras that are %s count."):format(plan.propsText))
    end
    if plan.byName then
      local ids, list, seen = {}, {}, {}
      local function take(more) for _, id in ipairs(more or {}) do if not seen[id] then seen[id] = true; ids[#ids + 1] = id end end end
      take(plan.ids)
      for _, a in ipairs(plan.ands or {}) do take(a.ids) end
      for i = 1, math.min(#ids, 12) do list[i] = tostring(ids[i]) end
      add(T("|cff33ff99Spell IDs:|r %s%s (the ranks you know and the auras EverAuras has seen; new ones are added by themselves).")
        :format(table.concat(list, ", "), #ids > #list and T(" and %d more"):format(#ids - #list) or ""))
    end
    if WantsRangeGate(data, plan) then
      local spell = RangeSpell(data, plan)
      local okV, why = ValidateRangeSpell(spell)
      if okV then
        add(T("|cff33ff99Only in range:|r hidden unless '%s' can reach the unit, in combat too."):format(tostring(spell)))
      else
        add(T("|cffff9933Range is not checked:|r %s. Enter a 'Range check spell' you know that has a range, e.g. Auto Shot."):format(why))
      end
    end
    -- whether it shows without the aura; 'All Triggers': any of its Aura triggers can be one by properties
    local missing = plan.mode == "missing" or (plan.parts and plan.parts.missing) or plan.missingPart
    for _, p in ipairs(Engine.JoinLists({ plan }, plan.ands)) do
      if p.byDuration then add(Engine.ApproxNotes(p, p == plan and missing or p.mode == "missing")) end
    end
    add(Engine.FriendNotes(plan, missing or plan.mode == "always"))
    add(Ask(Engine.SoundText, data, plan))
    add(Ask(Engine.ActionNotes, data, plan))
    if plan.stacks then
      local st = plan.stacks
      local function n(k) return k == 1 and T("1 stack") or T("%d stacks"):format(k) end
      local at = (st.ge and st.le and st.ge == st.le) and T("at exactly %s"):format(n(st.ge)) or (st.ge and st.le) and T("at %d to %s"):format(st.ge, n(st.le))
                 or st.ge and T("at %s or more"):format(n(st.ge)) or T("at %s or fewer"):format(n(st.le))
      if plan.missingPart then
        -- (a Texture and a Stop Motion show themselves with the aura, too)
        add((data.regionType == "icon" and T("|cff33ff99Missing or stacks:|r your %s while the aura is absent, and the live aura %s. The game compares the stacks itself, in combat too.")
          or T("|cff33ff99Missing or stacks:|r your %s while the aura is absent, and also %s. The game compares the stacks itself, in combat too.")):format(
          T(OWN_LOOK[data.regionType] or "icon"), at))
      else
        add(T("|cff33ff99Stack Count:|r shown only %s. The game compares the stacks itself, in combat too."):format(at))
      end
    end
    if plan.group then add(Ask(Engine.CopyText, data, plan)) end
    add(Ask(Engine.PlaceNote, data, plan))
    local row = not plan.group and Engine.DynRowPlan(data)
    if row and row.sorted then
      if plan.durColor and row.tpl == data.id then
        add(T("|cff33ff99Conditions on the time left:|r the game changes the colour of the countdown at %s s, in combat too."):format(tostring(plan.durColor.x)))
      end
    elseif plan.asked then
      if plan.asked.seen then add(Engine.SidesText(plan.asked)) end
    elseif plan.timeLooks then
      add(T("|cff33ff99Conditions on the time left:|r the game switches between two looks, one from %s s up and one below, in combat too."):format(tostring(plan.timeLooks)))
    elseif plan.durColor then
      add(T("|cff33ff99Conditions on the time left:|r the game changes the colour of the countdown at %s s, in combat too."):format(tostring(plan.durColor.x)))
    elseif plan.looks then
      local parts = {}
      for _, l in ipairs(plan.looks) do
        local lo = l.ge or 0
        parts[#parts + 1] = (l.le == lo) and tostring(lo) or l.le and T("%d to %d"):format(lo, l.le) or T("%d or more"):format(lo)
      end
      local last = table.remove(parts)
      add(#parts == 0 and T("|cff33ff99Conditions on stacks:|r the game draws their look, in combat too.")
        or T("|cff33ff99Conditions on stacks:|r the game switches between %d looks (%s and %s stacks), in combat too."):format(#plan.looks, table.concat(parts, ", "), last))
    end
    add(Ask(Engine.ConditionNotes, data, plan))
    add(Ask(Engine.SettingNotes, data, plan))
    -- sub-texts with time and stacks together, drawn with the live aura
    if data.regionType ~= "text" and ((plan.parts and plan.parts.found) or (not plan.parts and plan.mode ~= "missing")) then
      add(Ask(Engine.SubTextNotes, data, (plan.parts and plan.parts.found) or plan))
    end
    -- static sub-texts: drawn with the display, or left to WeakAuras and why (Engine.PlainNotes)
    add(Ask(Engine.PlainNotes, data, plan))
    -- start / finish animations played by the game (Engine.ApplyStartAnim / Engine.ApplyFinishAnim)
    add(Ask(Engine.AnimNotes, data, plan))
    -- the texts the Fetch options add: what the engine loses, and what Forever never gives (Engine.FetchNote)
    add(Ask(Engine.FetchNote, data, true))
    return FirstSentence(data, plan, setup), notes
  end
end

-- When each of these looks shows, for the Display tab.
function Engine.LookWords(looks)
  local list = {}
  for i, l in ipairs(looks) do
    local t, lo = l.time, l.ge or 0
    if t and (l.ge or l.le) then return T("by its stacks and its time left") end
    list[i] = t and (t.ge and t.le and T("%s to %s s"):format(tostring(t.ge), tostring(t.le)) or t.ge and T("from %s s up"):format(tostring(t.ge)) or T("below %s s"):format(tostring(t.le)))
              or l.le == lo and (lo == 1 and T("1 stack") or T("%d stacks"):format(lo)) or l.le and T("%d to %d stacks"):format(lo, l.le)
              or lo == 1 and T("1 stack or more") or T("%d stacks or more"):format(lo)
  end
  return table.concat(list, ", ")
end

-- What the conditions of an icon on 'Show On: Always' make of its aura (Engine.PlanSides), for the Display tab.
function Engine.SidesText(sides)
  local n = #sides.looks
  return T("|cff33ff99Conditions on the aura:|r drawn, in combat too: one look while the aura is absent and %s.")
           :format(n > 1 and T("%d while it is there (%s)"):format(n, Engine.LookWords(sides.looks)) or T("one while it is there"))
         .. (sides.endless and " " .. T("An aura without an end counts as one with more time left than you ask for.") or "")
         .. (sides.found and " " .. T("In the options' preview 'Aura(s) Found' is always False.") or "")
end

-- Auto-clone 'All': the layout of its copies (Engine.CopyLayout), on which its verdict hangs (Engine.Classify:
-- refused at the display's own place, alpha looks only on unit frames); nil for any other display. The trigger
-- side keeps the one its verdict was taken in (uid -> layout), and Engine.Sync adds the display again when its
-- Dynamic Group lays out its children another way since.
Engine.allLayouts = {}
function Engine.AllLayout(data)
  for _, tr in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
    local t = type(tr) == "table" and tr.trigger
    if type(t) == "table" and t.type == "aura2" and (t.unit == "party" or t.unit == "group" or t.unit == "raid")
       and t.showClones and t.combinePerUnit and t.perUnitMode == "all" then
      return (Engine.CopyLayout(data, { group = { clones = true } }))
    end
  end
  return nil
end

-- Trigger side. Called from BuffTrigger.Add with the record that is about to be stored, so the
-- trigger and the region can never disagree about whether a display is engine-driven.
function Engine.PrepareTriggerInfo(info, trigger, data)
  Engine.AddMovedAuras(info.auranames, info.auraspellids)
  local plan = Engine.Classify(data)
  decided[data.uid] = plan or false
  if data.uid then Engine.allLayouts[data.uid] = Engine.AllLayout(data) end   -- what the verdict hangs on (Engine.Sync)
  -- called once per Aura trigger: the display is name-watched when ANY of its Aura triggers uses names
  local anyName = false
  for _, tr in ipairs(data.triggers or {}) do
    local t = tr and tr.trigger
    if t and t.type == "aura2" and t.useName then anyName = true end
  end
  nameWatch[data.uid] = anyName or nil
  if trigger.useName then
    for _, nm in ipairs(trigger.auranames or {}) do
      nm = Trim(nm)
      local id = tonumber(nm)
      if id and C_Spell and C_Spell.GetSpellName then
        local ok, real = pcall(C_Spell.GetSpellName, id)
        if ok and type(real) == "string" and real ~= "" and not issecretvalue(real) then nm = real else nm = "" end
      end
      if nm ~= "" then watchNames[nm:lower()] = true end
    end
  end
  info.engineDelegated = plan ~= nil
  -- UpdateDelegatedState: the end of a missing aura never comes
  info.engineAbsent = plan and plan.mode == "always" and not plan.group and (plan.asked == nil or plan.asked.timed or not plan.asked.quiet) or nil
  if plan then
    info.matchCountFunc, info.remainingFunc, info.remainingCheck = nil, nil, 0
    info.scanFunc, info.fetchTooltip, info.fetchRole, info.fetchRaidMark = nil, nil, nil, nil
    info.groupCountFunc, info.matchPerUnitCountFunc = nil, nil       -- group triggers: the copies decide
    if plan.group then info.combineMode, info.perUnitMode = "showOne", nil end   -- the copies are the clones
    -- The constant state must collapse when target/focus/pet is gone, and LoadAura only registers
    -- the unit-existence kick when unitExists is non-nil. Default it to "hide" for non-player units.
    if plan.unit ~= "player" and info.unitExists == nil then
      info.unitExists = false
    end
  end
end

---------------------------------------------------------------------------- engine objects (safe time only)
local function RegionSize(region)
  local att = attachments[region]
  if att and att.textW then return att.textW, att.textH end
  local w, h = region:GetWidth(), region:GetHeight()
  if issecretvalue(w) or issecretvalue(h) then return 32, 32 end
  -- WA zooms a display by resizing its region (its own Start, Main or Finish, such as Grow or Pulse:
  -- Icon:Scale), also one the engine draws and WA's is hidden: the size at rest, which WA keeps
  if (tonumber(region.scalex) or 1) ~= 1 or (tonumber(region.scaley) or 1) ~= 1 then
    w, h = tonumber(region.width) or w, tonumber(region.height) or h
  end
  return math.max(math.floor(w + 0.5), 1), math.max(math.floor(h + 0.5), 1)
end

local function BuildHost(region, parent, inside)
  -- with the aura containers' ban on layout scripts from the start, so it can hang on a Dynamic Group's
  -- chain of containers; everything of ours is created inside it and inherits the ban. parent: the
  -- display's host, for a member's copy or for a look of conditions on stacks (Engine.ApplyVariants; inside: in
  -- the display's window)
  local host = CreateFrame("Frame", nil, inside or parent or region, "DisableUntrustedLayoutScriptsTemplate")
  host:SetAllPoints(parent or region)
  host:SetFrameLevel(parent and parent:GetFrameLevel() or (region:GetFrameLevel() + 1))
  host:Hide()
  -- a display's window (Engine.ApplyAnds): a plain frame around all it draws, its Missing clip and its looks too. Always
  -- made, as nothing can be moved into it later; it clips only while the display needs several auras at once. Inside the
  -- host, which stays ours to level in combat (ApplyEngineFrameLevels).
  local win
  if not parent then
    win = CreateFrame("Frame", nil, host, "DisableUntrustedLayoutScriptsTemplate")
    win:SetAllPoints(host)
    win:SetFrameLevel(host:GetFrameLevel())
  end
  -- the Stack Count gates (Engine.ApplyStacks): plain frames around the container, clipping only while a
  -- stack filter needs them. The container is created inside them: it cannot change parent later.
  -- An Icon's display and its looks have some more, for 'Show On: Always' (Engine.ApplySides): a plain frame for the alpha of the display's own look, which may
  -- change in a fight, and gates of their own for the time left, as a look may hang on the stacks and on the time. On every Icon, as an edit can make any one so.
  local icon, look, tge, tle = region.regionType == "icon" and (inside or not parent), nil, nil, nil
  if icon and win then
    look = CreateFrame("Frame", nil, win, "DisableUntrustedLayoutScriptsTemplate")
    look:SetAllPoints(host)
    look:SetFrameLevel(host:GetFrameLevel())
  end
  local ge = CreateFrame("Frame", nil, look or win or host, "DisableUntrustedLayoutScriptsTemplate")
  ge:SetAllPoints(host)
  ge:SetFrameLevel(host:GetFrameLevel())
  local le = CreateFrame("Frame", nil, ge, "DisableUntrustedLayoutScriptsTemplate")
  le:SetAllPoints(host)
  le:SetFrameLevel(host:GetFrameLevel())
  -- the start animation's gate (Engine.ApplyStartAnim): inside the Stack Count gates, around the container
  -- only, so the animated copy beside it (a container of its own in "le") still follows the stacks. Clips
  -- only while a start animation is drawn.
  if icon then
    tge = CreateFrame("Frame", nil, le, "DisableUntrustedLayoutScriptsTemplate")
    tge:SetAllPoints(host)
    tge:SetFrameLevel(host:GetFrameLevel())
    tle = CreateFrame("Frame", nil, tge, "DisableUntrustedLayoutScriptsTemplate")
    tle:SetAllPoints(host)
    tle:SetFrameLevel(host:GetFrameLevel())
  end
  local an = CreateFrame("Frame", nil, tle or le, "DisableUntrustedLayoutScriptsTemplate")
  an:SetAllPoints(host)
  an:SetFrameLevel(host:GetFrameLevel())
  local c = CreateFrame("AuraContainer", nil, an, "CustomAuraContainerTemplate")
  -- TOPLEFT only: the engine sets the container's size (secretly). Nothing of ours ever reads it.
  c:SetPoint("TOPLEFT", host, "TOPLEFT")
  c:SetFrameLevel(host:GetFrameLevel())
  return host, c, { ge = ge, le = le, an = an, win = win, look = look, tge = tge, tle = tle }
end

-- Found / Always: a slot whose button draws the live aura on top of the region.
local function BuildSlot(att, region, plan)
  local host, c, s = att.host, att.container, att.shadows
  local ok, button = pcall(c.AddAuraSlot, c, KEY, plan.filterString, {
    candidateFilters = plan.candidate,
    initializeFrame = function(button)
      -- Runs synchronously inside AddAuraSlot, BEFORE DenyTaintedAccessWhenAurasAreSecret is applied.
      button:ClearAllPoints()
      button:SetAllPoints(host)
      button:SetFrameLevel(c:GetFrameLevel())
      pcall(button.SetMouseClickEnabled, button, false)   -- click-through like a WA icon
      pcall(button.EnableMouseMotion, button, false)      -- engine tooltip only with data.useTooltip
      pcall(button.SetHideTooltipInCombat, button, false)
      if att.isBar then
        -- geometry follows WA's own bar and icon frames, which already account for icon side and size
        s.barBg = button:CreateTexture(nil, "BACKGROUND")
        s.bar = CreateFrame("StatusBar", nil, button)
        Engine.SetAnchors(att, s.bar, { { "TOPLEFT", region.bar, "TOPLEFT" }, { "BOTTOMRIGHT", region.bar, "BOTTOMRIGHT" } })
        s.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
        s.bar:SetFrameLevel(button:GetFrameLevel() + 1)
        s.barBg:SetAllPoints(s.bar)
        s.icon = button:CreateTexture(nil, "ARTWORK")
        Engine.SetAnchors(att, s.icon, { { "TOPLEFT", region.icon, "TOPLEFT" }, { "BOTTOMRIGHT", region.icon, "BOTTOMRIGHT" } })
        pcall(s.icon.SetSnapToPixelGrid, s.icon, false)
        s.texts = CreateFrame("Frame", nil, button)
        s.texts:SetAllPoints(button)
        s.texts:SetFrameLevel(button:GetFrameLevel() + 2)
        s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.duration:SetPoint("CENTER")
        s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.count:SetPoint("CENTER")
        s.name = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.name:SetPoint("CENTER")
        local dirs = Enum and Enum.StatusBarTimerDirection
        att.barDirection = dirs and dirs.RemainingTime
        button:SetDurationBar(s.bar, { direction = att.barDirection })
        button:SetIcon(s.icon)
        button:SetDurationText(s.duration, nil)
        button:SetApplicationCount(s.count, nil)
        button:SetSpellName(s.name)
        return
      end
      if att.isText then
        -- a Text display: plain text, or the engine's own time left / stacks / name, on the button
        s.texts = CreateFrame("Frame", nil, button)
        s.texts:SetAllPoints(button)
        s.texts:SetFrameLevel(button:GetFrameLevel() + 2)
        s.label = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.name = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        for _, fs in ipairs({ s.label, s.duration, s.count, s.name }) do fs:SetPoint("CENTER") end
        button:SetDurationText(s.duration, nil)
        button:SetApplicationCount(s.count, nil)
        button:SetSpellName(s.name)
        return
      end
      if att.isPic or att.isMotion or att.isModel then
        -- a Texture display: a copy of its texture, shown with the button (= while the aura is present);
        -- a Stop Motion: its sheet played by a FlipBook animation, which runs where scripts do not
        if att.isMotion then
          s.motion = Engine.NewMotion(button, button)
        elseif att.isModel then
          s.model = Engine.NewModel(button)
          s.model:SetAllPoints(button)
        else
          s.pic = button:CreateTexture(nil, "ARTWORK")
          s.pic:SetAllPoints(button)
          pcall(s.pic.SetSnapToPixelGrid, s.pic, false)
          pcall(s.pic.SetTexelSnappingBias, s.pic, 0)
        end
        s.texts = CreateFrame("Frame", nil, button)
        s.texts:SetAllPoints(button)
        s.texts:SetFrameLevel(button:GetFrameLevel() + 2)
        s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.duration:SetPoint("CENTER")
        s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.count:SetPoint("CENTER")
        s.name = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.name:SetPoint("CENTER")
        button:SetDurationText(s.duration, nil)
        button:SetApplicationCount(s.count, nil)
        button:SetSpellName(s.name)
        return
      end
      if att.isTex then
        -- an invisible StatusBar the engine fills; the clip follows its fill and reveals the texture
        s.texBg = button:CreateTexture(nil, "BACKGROUND")
        s.texBg:SetAllPoints(button)
        s.bar = CreateFrame("StatusBar", nil, button)
        s.bar:SetAllPoints(button)
        s.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
        s.bar:SetStatusBarColor(1, 1, 1, 0)
        s.bar:SetFrameLevel(button:GetFrameLevel() + 1)
        s.fill = s.bar:GetStatusBarTexture()
        s.fill:SetAlpha(0)
        s.texClip = CreateFrame("Frame", nil, button)
        s.texClip:SetClipsChildren(true)
        s.texClip:SetAllPoints(s.fill)
        s.texClip:SetFrameLevel(button:GetFrameLevel() + 1)
        s.texFg = s.texClip:CreateTexture(nil, "ARTWORK")
        s.texFg:SetAllPoints(button)
        -- circular ones: the game's cooldown swipe, drawn with the display's texture
        s.swipe = CreateFrame("Cooldown", nil, button)
        s.swipe:SetAllPoints(button)
        s.swipe:SetFrameLevel(button:GetFrameLevel() + 1)
        pcall(s.swipe.SetDrawBling, s.swipe, false)
        pcall(s.swipe.SetDrawEdge, s.swipe, false)
        pcall(s.swipe.SetHideCountdownNumbers, s.swipe, true)
        button:SetDurationCooldown(s.swipe)
        for _, tex in ipairs({ s.texBg, s.texFg }) do
          pcall(tex.SetSnapToPixelGrid, tex, false)
          pcall(tex.SetTexelSnappingBias, tex, 0)
        end
        att.texBgOffset, att.texCompress = 0, false
        s.texts = CreateFrame("Frame", nil, button)
        s.texts:SetAllPoints(button)
        s.texts:SetFrameLevel(button:GetFrameLevel() + 2)
        s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.duration:SetPoint("CENTER")
        s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.count:SetPoint("CENTER")
        s.name = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.name:SetPoint("CENTER")
        local dirs = Enum and Enum.StatusBarTimerDirection
        att.barDirection = dirs and dirs.RemainingTime
        button:SetDurationBar(s.bar, { direction = att.barDirection })
        button:SetDurationText(s.duration, nil)
        button:SetApplicationCount(s.count, nil)
        button:SetSpellName(s.name)
        return
      end
      s.icon = button:CreateTexture(nil, "ARTWORK")
      s.icon:SetAllPoints(button)
      pcall(s.icon.SetSnapToPixelGrid, s.icon, false)
      pcall(s.icon.SetTexelSnappingBias, s.icon, 0)
      s.cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
      s.cooldown:SetAllPoints(s.icon)
      s.cooldown:SetFrameLevel(button:GetFrameLevel() + 1)
      pcall(s.cooldown.SetDrawBling, s.cooldown, false)
      local fmt = Private.ForeverAuraCountdownFormatter()
      if fmt then pcall(s.cooldown.SetCountdownFormatter, s.cooldown, fmt) end
      -- the texts above the swipe and its countdown numbers, as WA's sub-texts lie above its cooldown (Icon.lua: the
      -- cooldown at the icon's level, every sub-element after Background above it): a frame of their own, made here,
      -- as the bars' (a text on the button can never draw above a child frame); the border lies above them
      s.texts = CreateFrame("Frame", nil, button)
      s.texts:SetAllPoints(button)
      s.texts:SetFrameLevel(button:GetFrameLevel() + 2)
      s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      s.duration:SetPoint("CENTER")
      s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      s.count:SetPoint("CENTER")
      s.glow = button:CreateTexture(nil, "OVERLAY")   -- the static glow: shown with the button, i.e. the aura
      s.glow:Hide()
      button:SetIcon(s.icon)
      button:SetDurationCooldown(s.cooldown)
      button:SetDurationText(s.duration, nil)
      button:SetApplicationCount(s.count, nil)
    end,
  })
  if not ok or not button then
    WA.prettyPrint(("%s: engine slot failed: %s"):format(tostring(region.id), tostring(button)))
    att.broken = true
    return false
  end
  att.button, att.slotBuilt = button, true
  return true
end

-- Stack Count: two gates sit between the host and the container (BuildHost) and clip all the display
-- draws there, glows included. Each hangs on a stack bar in an aura slot of its own (same aura): the
-- engine sets that bar's range to 0..max and its value to the aura's stacks (SetApplicationBar), and the
-- bar is W px wide with its right end MARGIN px right of the display, so its fill edge sits W/max px
-- further left for every stack below max. Gate "ge" spans from the bar's left end to the fill edge:
-- with max = N it reaches past the display only at N stacks or more. Gate "le" spans from the fill edge
-- to the bar's right end: with max = N + 1 it closes only above N stacks. The threshold lives in the
-- bar's range alone, so nothing that hangs on the aura's frames ever moves. Measured with /fdstack
-- (2026-10-06): the engine shows such a bar at 0 stacks (min 0), a clip hangs on an empty fill, a frame
-- around the container may hang on a bar inside the aura button, in combat too; a minimum below 0 is
-- refused. Once built, a gate stays on its slot (only its clipping is switched), and the slot follows the
-- display's aura, so the gate always has a place while the aura is shown.
do
  local STACK_W, STACK_MARGIN = 100000, 300
  local SLOT_KEYS = { ge = KEY .. "S1", le = KEY .. "S2" }

  local function Options(kind, n)
    local I = Enum and Enum.StatusBarInterpolation
    return { minApplications = 0, maxApplications = (kind == "ge") and n or (n + 1), interpolation = I and I.Immediate }
  end

  local function BuildStackSlot(att, kind, plan, n)
    local c, host, gate = att.container, att.host, att.gates[kind]
    local sb
    local ok, button = pcall(c.AddAuraSlot, c, SLOT_KEYS[kind], plan.filterString, {
      candidateFilters = plan.candidate,
      initializeFrame = function(button)
        button:ClearAllPoints()
        button:SetAllPoints(host)
        button:SetFrameLevel(c:GetFrameLevel())
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
        sb = CreateFrame("StatusBar", nil, button)
        sb:SetPoint("TOPRIGHT", button, "TOPRIGHT", STACK_MARGIN, STACK_MARGIN)
        sb:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", STACK_MARGIN, -STACK_MARGIN)
        sb:SetWidth(STACK_W)
        sb:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
        sb:SetStatusBarColor(0, 0, 0, 0)
        sb:SetAlpha(0)                               -- never drawn: only its fill edge serves as an anchor
        button:SetApplicationBar(sb, Options(kind, n))
        local fill = sb:GetStatusBarTexture()
        gate:ClearAllPoints()
        if kind == "ge" then
          gate:SetPoint("TOPLEFT", sb, "TOPLEFT")
          gate:SetPoint("BOTTOMRIGHT", fill, "BOTTOMRIGHT")
        else
          gate:SetPoint("TOPLEFT", fill, "TOPRIGHT")
          gate:SetPoint("BOTTOMRIGHT", sb, "BOTTOMRIGHT")
        end
      end,
    })
    if not ok or not button or not sb then
      WA.prettyPrint(("%s: engine stack gate failed: %s"):format(tostring(att.region.id), tostring(button)))
      return nil
    end
    local ss = { button = button, bar = sb, n = n, filter = plan.filterString, key = plan.key, on = true }
    -- the gate is shared with a time gate (Engine.ApplyTimeGate): hung again on this bar when it is used again
    ss.anchorGate = function()
      local fill = sb:GetStatusBarTexture()
      gate:ClearAllPoints()
      if kind == "ge" then
        gate:SetPoint("TOPLEFT", sb, "TOPLEFT")
        gate:SetPoint("BOTTOMRIGHT", fill, "BOTTOMRIGHT")
      else
        gate:SetPoint("TOPLEFT", fill, "TOPRIGHT")
        gate:SetPoint("BOTTOMRIGHT", sb, "BOTTOMRIGHT")
      end
    end
    att.gateOwner = att.gateOwner or {}
    att.gateOwner[kind] = ss
    return ss
  end

  -- on = the plan's stack range applies (a Found slot); else the gates only stop clipping
  function Engine.ApplyStacks(att, plan, on)
    local want = on and plan and plan.stacks or nil
    local c, slots = att.container, att.stackSlots or {}
    att.stackSlots = slots
    for _, kind in ipairs({ "ge", "le" }) do
      local n = want and want[kind]
      local gate = att.gates and att.gates[kind]
      local ss = slots[kind]
      if gate and n and not ss then
        ss = BuildStackSlot(att, kind, plan, n)
        slots[kind] = ss
      elseif ss and plan then
        if ss.filter ~= plan.filterString then c:SetAuraSlotFilterString(SLOT_KEYS[kind], plan.filterString); ss.filter = plan.filterString end
        if ss.key ~= plan.key then c:SetAuraSlotCandidateFilters(SLOT_KEYS[kind], plan.candidate); ss.key = plan.key end
        if not ss.on then c:SetAuraSlotEnabled(SLOT_KEYS[kind], true); ss.on = true end
        if n and ss.n ~= n and pcall(ss.button.SetApplicationBar, ss.button, ss.bar, Options(kind, n)) then ss.n = n end
        if n and att.gateOwner and att.gateOwner[kind] ~= ss and pcall(ss.anchorGate) then att.gateOwner[kind] = ss end
      end
      -- a gate clips while the stacks or the time left (Engine.ApplyTimeGate) need it
      att.stackClip = att.stackClip or {}
      att.stackClip[kind] = (n and ss) and true or false
      if gate then gate:SetClipsChildren(att.stackClip[kind] or (att.timeClip and att.timeClip[kind]) or false) end
    end
  end

  -- The formatter of a time gate's duration text: wide below x seconds, narrow from x up. Shared with
  -- the frames of sorted rows (Dyn.SortedExtras) and the animations' elapsed-time gates (low: where the wide
  -- rule starts, below 0 for a time counted up that may read a hair under 0; default 0).
  Engine.gateFormatters = {}
  function Engine.GateFormatter(x, wide, low)
    local key = tostring(x) .. "|" .. wide .. (low and ("|" .. tostring(low)) or "")
    local cache = Engine.gateFormatters
    if cache[key] ~= nil then return cache[key] or nil end
    cache[key] = false
    if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then return nil end
    local R = (Enum and Enum.NumericRuleFormatRounding) or {}
    local ok, f = pcall(C_StringUtil.CreateNumericRuleFormatter)
    if not ok or not f then return nil end
    local okB = pcall(f.SetBreakpoints, f, {
      { threshold = low or 0, step = 1, rounding = R.Down or 2, format = wide .. "%d" },
      { threshold = x, step = 1, rounding = R.Down or 2, format = "%d" },
    })
    if okB then cache[key] = f end
    return cache[key] or nil
  end

  -- Conditions on the time left (Engine.TimeLooks): a look's gate opens below X ("le") or from X up
  -- ("ge"). X lives in a duration text: the gate slot's own aura button carries a text the game formats
  -- wide below X and narrow from X up (60 W in a 64 px font, some 3000 px, against at most 7 digits,
  -- some 250 px), drawn invisible. It hangs by one point STACK_MARGIN + 320 px left of the display, and
  -- the gate on its right end: "le" spans from the display's left edge (less the margin) to that end, so
  -- it covers the display only below X; "ge" spans from that end to the display's right edge (plus the
  -- margin), so it closes below X. As with the stacks, the threshold lives in the formatter alone, so
  -- nothing that hangs on the aura's frames moves. Text-width gates follow the time in combat (/fdtgate,
  -- 2026-10-09).
  Engine.TIME_WIDE = string.rep("W", 60)
  local TIME_KEYS = { ge = KEY .. "T1", le = KEY .. "T2" }

  -- the frame a look's time gate is: the stack gate of its side, or on 'Show On: Always' one of its own in it, as a look may hang on both there
  local function TimeGate(att, kind, plan)
    return plan and plan.sides and att.gates and att.gates["t" .. kind] and "t" .. kind or kind
  end
  local function BuildTimeSlot(att, kind, plan, x)
    local c, host, gate = att.container, att.host, att.gates[TimeGate(att, kind, plan)]
    local fmt = Engine.GateFormatter(x, Engine.TIME_WIDE)
    if not fmt then return nil end
    local fs
    local ok, button = pcall(c.AddAuraSlot, c, TIME_KEYS[kind], plan.filterString, {
      candidateFilters = plan.candidate,
      initializeFrame = function(button)
        button:ClearAllPoints()
        button:SetAllPoints(host)
        button:SetFrameLevel(c:GetFrameLevel())
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
        local text = button:CreateFontString(nil, "BACKGROUND")
        text:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 64, "")
        text:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", -STACK_MARGIN - 320, -STACK_MARGIN)
        text:SetTextColor(1, 1, 1, 0)
        button:SetDurationText(text, { textFormatter = fmt })
        gate:ClearAllPoints()
        if kind == "le" then
          gate:SetPoint("TOPLEFT", button, "TOPLEFT", -STACK_MARGIN, STACK_MARGIN)
          gate:SetPoint("BOTTOMRIGHT", text, "BOTTOMRIGHT")
        else
          gate:SetPoint("BOTTOMLEFT", text, "BOTTOMRIGHT")
          gate:SetPoint("TOPRIGHT", button, "TOPRIGHT", STACK_MARGIN, STACK_MARGIN)
        end
        fs = text
      end,
    })
    if not ok or not button or not fs then
      WA.prettyPrint(("%s: engine time gate failed: %s"):format(tostring(att.region.id), tostring(button)))
      return nil
    end
    local ts = { button = button, fs = fs, x = x, filter = plan.filterString, key = plan.key, on = true }
    -- the gate is shared with a stack gate (Engine.ApplyStacks): hung again on this text when it is used again
    ts.anchorGate = function(gate)
      gate:ClearAllPoints()
      if kind == "le" then
        gate:SetPoint("TOPLEFT", button, "TOPLEFT", -STACK_MARGIN, STACK_MARGIN)
        gate:SetPoint("BOTTOMRIGHT", fs, "BOTTOMRIGHT")
      else
        gate:SetPoint("BOTTOMLEFT", fs, "BOTTOMRIGHT")
        gate:SetPoint("TOPRIGHT", button, "TOPRIGHT", STACK_MARGIN, STACK_MARGIN)
      end
    end
    att.gateOwner = att.gateOwner or {}
    att.gateOwner[TimeGate(att, kind, plan)] = ts
    return ts
  end

  -- on = the plan's look applies (a Found slot); else the gates only stop clipping for the time left
  function Engine.ApplyTimeGate(att, plan, on)
    local want = on and plan and plan.timeGate or nil
    local c, slots = att.container, att.timeSlots or {}
    att.timeSlots, att.timeClip, att.stackClip = slots, att.timeClip or {}, att.stackClip or {}
    for _, kind in ipairs({ "ge", "le" }) do
      -- (want.ge, want.le: from one time up and below another, on 'Show On: Always')
      local x = want and (want[kind] or want.side == (kind == "le" and "below" or "above") and want.x) or nil
      local g = TimeGate(att, kind, plan)
      local gate = att.gates and att.gates[g]
      local ts = slots[kind]
      if gate and x and not ts then
        ts = BuildTimeSlot(att, kind, plan, x)
        slots[kind] = ts
      elseif ts and plan then
        if ts.filter ~= plan.filterString then c:SetAuraSlotFilterString(TIME_KEYS[kind], plan.filterString); ts.filter = plan.filterString end
        if ts.key ~= plan.key then c:SetAuraSlotCandidateFilters(TIME_KEYS[kind], plan.candidate); ts.key = plan.key end
        if not ts.on then c:SetAuraSlotEnabled(TIME_KEYS[kind], true); ts.on = true end
        if x and ts.x ~= x then
          local f = Engine.GateFormatter(x, Engine.TIME_WIDE)
          if f and pcall(ts.button.SetDurationText, ts.button, ts.fs, { textFormatter = f }) then ts.x = x end
        end
        if x and att.gateOwner and att.gateOwner[g] ~= ts and pcall(ts.anchorGate, gate) then att.gateOwner[g] = ts end
      end
      att.timeClip[kind] = (x and ts) and true or false
      if gate then gate:SetClipsChildren(att.timeClip[kind] or (g == kind and att.stackClip[kind]) or false) end
      local other = att.gates and att.gates[g == kind and "t" .. kind or kind]        -- (after an edit of 'Show On' the other one may still clip)
      if other then other:SetClipsChildren(g ~= kind and att.stackClip[kind] or false) end
    end
  end
end

-- m = margin: the clip reaches m px past the icon on every side (room for the static glow). The element
-- is 2m wider so that "present" still pushes the clip's left edge onto its right edge (zero width).
local function GroupLayout(w, h, m)
  return { elementWidth = w + 1 + 2 * (m or 0), elementHeight = h }
end

local function AnchorClip(att, m)
  local clip, c, host = att.shadows.clip, att.container, att.host
  clip:ClearAllPoints()
  clip:SetPoint("TOPLEFT", c, "TOPRIGHT", -1 - m, m)
  clip:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", m, -m)
end

-- A clip that is open while the aura is absent (AnchorClip), and what is drawn in it (ApplyUnderlayLook): the Missing icon's (BuildGroup), or one of an
-- Always icon's (Engine.ApplySides)
function Engine.BuildClip(att, parent, m)
  local host, s = att.host, att.shadows
  -- Frames anchored to a container that owns an aura group must carry the layout-script aspect
  -- themselves (Blizzard_CustomAuraContainer.lua:317-322); this template is how addons opt in.
  local clip = CreateFrame("Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")
  clip:SetClipsChildren(true)
  clip:SetFrameLevel(host:GetFrameLevel())
  local u = clip:CreateTexture(nil, "ARTWORK")
  u:SetAllPoints(host)
  pcall(u.SetSnapToPixelGrid, u, false)
  pcall(u.SetTexelSnappingBias, u, 0)
  -- the static glow: anchored to the host (a plain rect), clipped by the clip like the underlay
  s.clip, s.underlay, s.mglow = clip, u, clip:CreateTexture(nil, "OVERLAY")
  s.mglow:Hide()
  AnchorClip(att, m)
end

-- Missing: a group of at most one INVISIBLE button. The container's secret width (1 or W+1+2m) drives a
-- clipping frame that holds the "cast this" underlay: full while absent, zero width while present.
local function BuildGroup(att, region, plan, m)
  local host, c, s = att.host, att.container, att.shadows
  local w, h = RegionSize(region)
  m = m or 0
  local ok, err = pcall(c.AddAuraGroup, c, KEY, plan.filterString, {
    candidateFilters = plan.candidate,
    maxFrameCount = 1,
    layout = GroupLayout(w, h, m),
    initializeFrame = function(button)
      -- Ten of these are pre-created per group (the engine hides counts that way). They draw nothing,
      -- except a finish animation's copy when the aura comes (Engine.ApplyFinishAnim): kept for that.
      button:SetSize(w + 1 + 2 * m, h)
      pcall(button.SetMouseClickEnabled, button, false)
      pcall(button.EnableMouseMotion, button, false)
      att.groupButtons = att.groupButtons or {}
      att.groupButtons[#att.groupButtons + 1] = button
    end,
  })
  if not ok then
    WA.prettyPrint(("%s: engine group failed: %s"):format(tostring(region.id), tostring(err)))
    att.broken = true
    return false
  end
  Engine.BuildClip(att, att.gates and att.gates.win or host, m)
  att.groupBuilt, att.groupW, att.groupH, att.groupM = true, w, h, m
  return true
end

-- Builds the missing-mode group on first use, else points it at the part's filter and candidates.
-- part = a single plan, or the missing part of a composite plan (both carry filterString/candidate/key).
local function EnsureGroup(att, region, part, m)
  local c = att.container
  m = m or 0
  -- the clip reaches as far as the display's plain sub-texts drawn in it may (a label above the icon); a group
  -- trigger's copies draw none (Engine.DrawPlainSubs)
  if not att.copyOf then m = math.max(m, Engine.PlainReach(region.id and WA.GetData(region.id))) end
  if not att.groupBuilt then
    if not BuildGroup(att, region, part, m) then return false end
    att.groupFilter, att.groupKey = part.filterString, part.key
  else
    if att.groupFilter ~= part.filterString then c:SetAuraGroupFilterString(KEY, part.filterString); att.groupFilter = part.filterString end
    if att.groupKey ~= part.key then c:SetAuraGroupCandidateFilters(KEY, part.candidate); att.groupKey = part.key end
    local w, h = RegionSize(region)
    if w ~= att.groupW or h ~= att.groupH or m ~= att.groupM then
      c:SetAuraGroupLayout(KEY, GroupLayout(w, h, m)); att.groupW, att.groupH = w, h
      if m ~= att.groupM then AnchorClip(att, m); att.groupM = m end
    end
    c:SetAuraGroupEnabled(KEY, true)
  end
  att.shadows.clip:Show()
  return true
end

-- Found: the Missing trick mirrored. A second container holds a group of at most one invisible button
-- on the same aura; its secret width (1 or W+1+2m) drives a clip that is full while the aura is present
-- and zero width while it is absent. The animated glow lives in it. Built only for Found icons with a
-- glow. Returns false when it cannot be built; the display then keeps the static glow.
local function EnsurePresentClip(att, region, plan, m)
  local host = att.host
  local w, h = RegionSize(region)
  if not att.pBuilt then
    local c2 = CreateFrame("AuraContainer", nil, host, "CustomAuraContainerTemplate")
    c2:SetPoint("TOPLEFT", host, "TOPLEFT")
    c2:SetFrameLevel(host:GetFrameLevel())
    local ok, err = pcall(c2.AddAuraGroup, c2, KEY, plan.filterString, {
      candidateFilters = plan.candidate,
      maxFrameCount = 1,
      layout = GroupLayout(w, h, m),
      initializeFrame = function(button)
        button:SetSize(w + 1 + 2 * m, h)
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
      end,
    })
    if not ok then
      if not att.pWarned then
        att.pWarned = true
        WA.prettyPrint(("%s: engine glow clip failed: %s"):format(tostring(region.id), tostring(err)))
      end
      c2:Hide()
      return false
    end
    -- inside the Stack Count gates, so a glow shows only while the stacks match
    local clip = CreateFrame("Frame", nil, att.gates and (att.gates.tle or att.gates.le) or host, "DisableUntrustedLayoutScriptsTemplate")
    clip:SetClipsChildren(true)
    att.container2, att.pclip, att.pBuilt = c2, clip, true
    att.pFilter, att.pKey, att.pW, att.pH, att.pM = plan.filterString, plan.key, w, h, m
    att.pAnchoredM = nil
  else
    local c2 = att.container2
    if att.pFilter ~= plan.filterString then c2:SetAuraGroupFilterString(KEY, plan.filterString); att.pFilter = plan.filterString end
    if att.pKey ~= plan.key then c2:SetAuraGroupCandidateFilters(KEY, plan.candidate); att.pKey = plan.key end
    if w ~= att.pW or h ~= att.pH or m ~= att.pM then
      c2:SetAuraGroupLayout(KEY, GroupLayout(w, h, m)); att.pW, att.pH, att.pM = w, h, m
    end
    c2:SetAuraGroupEnabled(KEY, true)
  end
  if att.pAnchoredM ~= m then
    -- right edge from the secret-width container, left and bottom from the plain host
    local clip = att.pclip
    clip:ClearAllPoints()
    clip:SetPoint("TOPRIGHT", att.container2, "TOPRIGHT", -1 - m, m)
    clip:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", -m, -m)
    att.pAnchoredM = m
  end
  -- a group trigger's copy (Engine.ApplyCopies) watches its member, not the display's own unit
  local u = att.copyUnit or plan.unit
  if att.pUnit ~= u then att.container2:SetUnit(u); att.pUnit = u end
  att.container2:Show()
  att.pclip:SetFrameLevel(host:GetFrameLevel() + 2)
  att.pclip:Show()
  return true
end

local function DisablePresentClip(att)
  if not att.pBuilt then return end
  pcall(att.container2.SetAuraGroupEnabled, att.container2, KEY, false)
  att.pclip:Hide()
  att.pclipShown = false
end

-- WA's SubText (SubText.lua modify) resolves selfPoint "AUTO" per region type: an icon's text hugs the
-- inner corner or hangs off the opposite side of an outer one; a bar's takes the anchor itself (without
-- ICON_ / INNER_); anything else (textures) takes the opposite point of its anchor.
local MIRROR = { LEFT = "RIGHT", RIGHT = "LEFT", TOP = "BOTTOM", BOTTOM = "TOP",
  TOPLEFT = "BOTTOMRIGHT", TOPRIGHT = "BOTTOMLEFT", BOTTOMLEFT = "TOPRIGHT", BOTTOMRIGHT = "TOPLEFT", CENTER = "CENTER" }
local function ResolveSelfPoint(sub, regionType)
  local sp, ap = sub.text_selfPoint, sub.anchor_point or "CENTER"
  if sp and sp ~= "AUTO" then return sp end
  if regionType == "icon" then
    if ap:sub(1, 6) == "INNER_" then return ap:sub(7) end
    if ap:sub(1, 6) == "OUTER_" then return MIRROR[ap:sub(7)] or "CENTER" end
    return "CENTER"
  elseif regionType == "aurabar" then
    if ap:sub(1, 5) == "ICON_" then ap = ap:sub(6) elseif ap:sub(1, 6) == "INNER_" then ap = ap:sub(7) end
    return MIRROR[ap] and ap or "CENTER"
  end
  return MIRROR[ap] or "CENTER"
end

-- Anchors one of our objects and remembers the anchors (att.anchors), so a packed Dynamic Group child can
-- move it onto its host. They are never read back: the game answers GetPoint with secrets on a text it
-- binds to an aura (seen 2026-10-02, "cannot be indexed with secret keys"), even out of combat.
function Engine.SetAnchors(att, obj, pts)
  obj:ClearAllPoints()
  for _, p in ipairs(pts) do obj:SetPoint(p[1], p[2], p[3], p[4] or 0, p[5] or 0) end
  if att then
    att.anchors = att.anchors or setmetatable({}, { __mode = "k" })
    att.anchors[obj] = pts
  end
end

-- a WA sub-text's font, size and outline (SLUG drawn as a normal outline)
function Engine.SubFont(sub)
  local font = (sub.text_font and LSM:Fetch("font", sub.text_font)) or STANDARD_TEXT_FONT
  local ft = sub.text_fontType
  local flags = (not ft or ft == "None") and "" or ft:gsub("|?SLUG", "")
  return font, sub.text_fontSize or 12, flags
end

-- Returns the points it set (WA's one point for the sub-text). onto: hung at the same place of that frame of ours
-- instead (Engine.LayerAnchors), never on WA's frames. So are the texts on a member's copy (att.copyOf: the time, the
-- stacks and the name): on the copy's host, which stands at the member's place, in a row or on a unit frame, while WA's
-- frames stay at the display's own. Not a bar's, whose bar and icon still lie on WA's.
local function StyleShadowText(region, fs, sub, isCount, att, onto)
  if not onto and att and att.copyOf and not att.isBar then onto = att.host end
  fs:SetFont(Engine.SubFont(sub))
  if isCount and sub.text_color then fs:SetTextColor(unpack(sub.text_color)) end -- duration colour is engine-owned
  if sub.text_shadowColor then fs:SetShadowColor(unpack(sub.text_shadowColor)) end
  -- WA draws no shadow under its SLUG outlines (SubText.lua modify), whatever the offsets say
  local slug = sub.text_fontType == "OUTLINE|SLUG" or sub.text_fontType == "THICKOUTLINE|SLUG"
  fs:SetShadowOffset(slug and 0 or (sub.text_shadowXOffset or 0), slug and 0 or (sub.text_shadowYOffset or 0))
  fs:SetJustifyH(sub.text_justify or "CENTER")
  -- WA picks the frame and points (it only ever clears and sets points): taken down on a stand-in, then
  -- set on ours. The offsets WA's options set are text_anchorX/YOffset (SubText.lua); anchorX/YOffset is unused.
  local rec = { pts = {} }
  setmetatable(rec, { __index = function() return function() end end })
  function rec.ClearAllPoints(self) self.pts = {} end
  function rec.SetPoint(self, p, rel, rp, x, y) self.pts[#self.pts + 1] = { p, rel, rp or p, x or 0, y or 0 } end
  function rec.SetAllPoints(self, rel)
    self.pts = { { "TOPLEFT", rel, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", rel, "BOTTOMRIGHT", 0, 0 } }
  end
  region:AnchorSubRegion(rec, "point", sub.anchor_point, ResolveSelfPoint(sub, region.regionType),
    tonumber(sub.text_anchorXOffset) or 0, tonumber(sub.text_anchorYOffset) or 0)
  if onto then
    Engine.SetAnchors(nil, fs, Engine.LayerAnchors(region, rec.pts, onto))
  else
    Engine.SetAnchors(att, fs, rec.pts)
  end
  return rec.pts
end

-- Time and stacks in one text (TextPlan kind "pair"): two texts of the game, the second hung by ONE point on
-- the end of the first, so it follows the first as the game rewrites it (probe /fdpair 2026-10-10: in and
-- out of combat, on a duration text and on a count text). base: the one point WA hangs the whole text by
-- { point, rel, relPoint, x, y }; its side picks the layout. LEFT / RIGHT: the piece on that side takes the
-- point, exact. Centred: the time hangs by its own point, shifted by half the stacks' estimated width
-- (Engine.ChainEstimate), so only (stacks' width - estimate) / 2 is off. The lead is set first and every
-- piece is cleared first, so switching sides never hangs a text on one that hangs on it.
-- Engine.chainRetry[region] / att.chainRetry: centred before the font was loaded (estimate 0), so again later.
Engine.chainRetry = setmetatable({}, { __mode = "k" })
function Engine.PlaceChain(att, region, dur, count, timeFirst, base, font, size, flags, prefix, suffix)
  local p = tostring(base[1]):upper()
  local v = p:match("^TOP") or p:match("^BOTTOM") or ""
  local h = p:match("LEFT$") or p:match("RIGHT$") or ""
  for _, fs in ipairs({ dur, count }) do fs:SetWidth(0); fs:SetWordWrap(false) end
  local first, second = dur, count
  if not timeFirst then first, second = count, dur end
  if h == "LEFT" then
    Engine.SetAnchors(att, first, { base })
    Engine.SetAnchors(att, second, { { v .. "LEFT", first, v .. "RIGHT", 0, 0 } })
  elseif h == "RIGHT" then
    Engine.SetAnchors(att, second, { base })
    Engine.SetAnchors(att, first, { { v .. "RIGHT", second, v .. "LEFT", 0, 0 } })
  else
    local est = Engine.ChainEstimate(font, size, flags, prefix, suffix)
    if est <= 0 then
      att.chainRetry = true
      if region then Engine.chainRetry[region] = true end
    end
    local shift = timeFirst and -est / 2 or est / 2
    Engine.SetAnchors(att, dur, { { base[1], base[2], base[3], (base[4] or 0) + shift, base[5] or 0 } })
    if timeFirst then
      Engine.SetAnchors(att, count, { { v .. "LEFT", dur, v .. "RIGHT", 0, 0 } })
    else
      Engine.SetAnchors(att, count, { { v .. "RIGHT", dur, v .. "LEFT", 0, 0 } })
    end
  end
end

-- The stacks piece's width for centring: the mean of 0 stacks (its words alone) and 3 stacks, so 0 to 9
-- stacks are off by a quarter digit at most. Measured on a hidden text of ours outside any aura button (the
-- game's own texts and their widths are secret, even out of combat); spaces at the edges count (/fdpair).
-- 0 while the font is not loaded yet: not kept, the look is applied again (Engine.chainRetry). SetFont says
-- so by returning false and keeping the font it had (the last one measured), so that is checked too.
Engine.chainWidths = {}
function Engine.ChainEstimate(font, size, flags, prefix, suffix)
  local key = table.concat({ tostring(font), tostring(size), tostring(flags), prefix, suffix }, "\1")
  if Engine.chainWidths[key] then return Engine.chainWidths[key] end
  local m = Engine.meter
  if not m then
    local holder = CreateFrame("Frame", nil, UIParent)
    holder:SetSize(1, 1)
    holder:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
    holder:SetAlpha(0)
    m = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    m:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT")
    Engine.meter = m
  end
  if not font then return 0 end
  local okF, set = pcall(m.SetFont, m, font, size, flags)
  if not okF or set == false or not m:GetFont() then return 0 end
  m:SetWordWrap(false)
  local function width(t)
    local ok, w = pcall(function() m:SetText(t); return m:GetStringWidth() end)
    if ok and type(w) == "number" and not issecretvalue(w) then return w end
  end
  local w0, w3 = width(prefix .. suffix), width(prefix .. "3" .. suffix)
  if not (w0 and w3) or w3 <= 0 then return 0 end
  Engine.chainWidths[key] = (w0 + w3) / 2
  return Engine.chainWidths[key]
end

-- A sub-text with time and stacks: both texts in its look, bound to the aura (Engine.BindPair) and chained.
-- att.durBind / att.countBind: what the two are bound to beyond BuildSlot's plain binding. plan: the display's,
-- whose first spell id gives %i (and %n) of a spell tracked by name.
function Engine.MirrorPair(att, region, sub, tp, plan)
  local s = att.shadows
  local base = StyleShadowText(region, s.duration, sub, false, att)[1]
  StyleShadowText(region, s.count, sub, true, att)
  local c = sub.text_color or { 1, 1, 1, 1 }
  local sp = tp.single
  local key = table.concat({ Trim(sub.text_text), table.concat(c, ","), tostring(sp and (sp.name or sp.id) or ""),
                             tostring(plan and plan.firstId or ""), Engine.TimeFormatKey(sub, "text_text_format_") }, "|")
  local prefix, suffix = att.pairWords and att.pairWords[1], att.pairWords and att.pairWords[2]
  if att.durBind ~= key or att.countBind ~= key or not prefix then
    prefix, suffix = Engine.BindPair(att, s.duration, s.count, tp, plan, c,
      function(sym) return Engine.TimeFormatter(sub, "text_text_format_", sym) end)
    att.durBind, att.countBind, att.pairWords = key, key, { prefix, suffix }
  end
  if base then
    local font, size, flags = Engine.SubFont(sub)
    Engine.PlaceChain(att, region, s.duration, s.count, tp.order == "dc", base, font, size, flags, prefix, suffix)
  end
  s.duration:Show()
  s.count:SetAlpha(1)
end

-- The sub-text with time and stacks in one text ("%p (%s)"), as TextPlan reads it, or nil.
function Engine.PairSubPlan(data, txt)
  if txt == "%p" or txt == "%s" or txt == "%n" then return nil end
  local tp = TextPlan(data, txt)
  return tp and tp.kind == "pair" and tp or nil
end

-- A sub-text with the time only, other than a bare "%p": the trigger's form ("%1.p"), the total ("%t") or
-- words around it ("Left: %p"), as TextPlan reads it (kind "dur"), or nil. Drawn on the duration text with
-- the game's format string, as a Text display's.
function Engine.DurSubPlan(data, txt)
  if txt == "%p" or txt == "%s" or txt == "%n" then return nil end
  local tp = TextPlan(data, txt)
  return tp and tp.kind == "dur" and tp or nil
end

-- Which sub-texts take the button's duration text and stack count, first come, first served (each button
-- has one of each), by index in data.subRegions: "p" / "s" the time / the stacks, alone or with words around
-- them ("Left: %p", "x%s": plans[i], their TextPlan), "pair" time and stacks in one text (plans[i] too),
-- "time" / "stacks" a text whose time / stacks another text already took (hidden, not left reading its words
-- alone; by.time / by.stacks, the third value: that other text); nil: anything else. The one walk of
-- MirrorTexts, Engine.SubTextNotes and Engine.UsesDurationText. Stacks with words, and a later text beside one with
-- the time or the stacks alone, stay WA's own where WA has something to show in them (Engine.WAText).
function Engine.SubTextRoles(data)
  local roles, plans, by, haveP, haveS = {}, {}, {}, nil, nil
  local durTexts = {}       -- the time alone in another form: only when no bare %p or pair takes the time
  local countTexts = {}     -- the stacks in another form: the trigger's number ("%1.s"), words around them ("x%s"): likewise
  for i, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subtext" and sub.text_visible ~= false then
      local txt = Trim(sub.text_text)
      if txt == "%p" then
        if not haveP then roles[i], haveP, by.time = "p", "lone", i
        elseif haveP == "pair" or not Engine.WAText(data, i) then roles[i] = "time" end
      elseif txt == "%s" then
        if not haveS then roles[i], haveS, by.stacks = "s", "lone", i
        elseif haveS == "pair" or not Engine.WAText(data, i) then roles[i] = "stacks" end
      else
        local tp = Engine.PairSubPlan(data, txt)
        local dtp = not tp and Engine.DurSubPlan(data, txt)
        if tp and not (haveP or haveS) then
          roles[i], plans[i], haveP, haveS, by.time, by.stacks = "pair", tp, "pair", "pair", i, i
        elseif tp then
          roles[i] = haveP and "time" or "stacks"
        elseif dtp then
          durTexts[#durTexts + 1] = { i = i, tp = dtp }
        else
          local ctp = TextPlan(data, txt)
          if ctp and ctp.kind == "count" and (ctp.pure or not Engine.WAText(data, i)) then
            local first = ctp.pure and not (countTexts[1] and countTexts[1].tp.pure)       -- the stacks alone go first, as a '%s'
            table.insert(countTexts, first and 1 or #countTexts + 1, { i = i, tp = ctp })
          end
        end
      end
    end
  end
  -- like a bare %p, on the duration text (plans[i]: how it reads), when nothing else took it; else hidden like a later %p
  for k, d in ipairs(durTexts) do
    if not haveP and k == 1 then roles[d.i], plans[d.i], by.time = "p", d.tp, d.i
    elseif haveP == "pair" or not Engine.WAText(data, d.i) then roles[d.i] = "time" end
  end
  for k, c in ipairs(countTexts) do
    if not haveS and k == 1 then roles[c.i], plans[c.i], by.stacks = "s", c.tp, c.i
    elseif haveS == "pair" or not Engine.WAText(data, c.i) then roles[c.i] = "stacks" end
  end
  return roles, plans, by
end

-- The display's Aura triggers, as plan.auraTriggers, from the data alone (the roles are asked for before there is a plan).
function Engine.AuraSet(data)
  local set = {}
  for i, tr in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
    local t = type(tr) == "table" and tr.trigger
    if type(t) == "table" and t.type == "aura2" then set[i] = true end
  end
  return set
end

-- Whether words a condition gives a text are more than the aura's time and stacks ("KICK", the time of another trigger): WA
-- has those.
function Engine.OwnWords(data, words)
  return type(words) == "string" and Trim(words) ~= "" and not Engine.ReadsAuraOnly(data, nil, words)
end

-- The first such words a condition WA applies itself can give sub-text i, or nil.
function Engine.GivenWords(data, i)
  local plan = data.uid and decided[data.uid]
  if plan and plan.sides and plan.sides.split[i] then return nil end               -- (they are one side's words, drawn by the game: Engine.PlanSides)
  local aura, name = Engine.AuraSet(data), ("sub.%d.text_text"):format(i)
  for _, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
    if type(c) == "table" and not Engine.NeverFires(c.check, aura, data) then
      for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
        if type(chg) == "table" and chg.property == name and Engine.OwnWords(data, chg.value) then return Trim(chg.value) end
      end
    end
  end
end

-- Whether WA's own sub-text i has something to show on a display the game draws, though it has a time or stacks in it: they
-- are not the aura's but those of the trigger the display takes its Dynamic Information from, which WA does have, or a
-- condition gives it other words, or the display's custom code may. Hidden, the player would miss that.
function Engine.WAText(data, i)
  return Engine.ReadsAuraOnly(data, nil, data.subRegions[i].text_text) == false or Engine.GivenWords(data, i) ~= nil
         or Engine.CodeTouchesSubs(data, { auraTriggers = Engine.AuraSet(data) })
end

-- A text with the aura's time or stacks that is off, and that a condition WA applies itself can switch on: WA's own would
-- show its words only, so it stays hidden (Engine.KeepHidden), unless it has others to show (Engine.WAText). Not on Show
-- On: Always, where WA's texts are its own.
function Engine.WordsOnly(data, i, sub)
  if sub.type ~= "subtext" or sub.text_visible ~= false or not Engine.SubPropOn(data, i, "text_visible") or Engine.WAText(data, i) then return false end
  local plan = data.uid and decided[data.uid] or nil
  return plan and plan.mode ~= "always" and Engine.ReadsAuraOnly(data, plan, sub.text_text) or false
end

-- region.subRegions is built from data.subRegions skipping unknown types (RegionPrototype), so walk
-- both with the same rule. Remembers the live WA sub-texts that read aura state (%p / %s): in slot
-- mode they are mirrored onto engine-fed shadows, in every mode the WA originals are hidden.
-- att.mirrored (and dynHidden, emptySet, emptyOnly) hold the index in region.subRegions, not the frame: WA
-- hands a display's sub-regions back to shared pools and takes them again on every modify, so a frame can
-- move to another place (a %p frame becomes the label's); the frame at that place is looked up each time.
-- The value is the display's own data entry it was marked for (Engine.SubTag): an edit while the engine
-- stays on (the options open while auras are secret out of combat) can drop or move entries, and the entry
-- is then looked up where that data entry is now (Engine.MarkedSub), or left alone once it is gone.
-- A text with time and stacks takes both the duration text and the stack count (each button has one of
-- each), so first come, first served (Engine.SubTextRoles): a later text that needs one of them is hidden
-- and named on the status line (Engine.SubTextNotes). plan: the display's, for %i / %n in such a text.
-- Stacks with words ("x%s") are bound to the stack count with those words (Engine.BindLoneCount); one a sorted
-- row's frame cannot word (Engine.WordsOff) is not drawn, and one the game refuses is left to WA.
-- plan.twinNoP: a sorted row's frame whose duration text is the time gate leaves a lone %p to the row's
-- text twin; plan.twinOnlyP: a twin's frame (no count, no name) draws only that %p (Dyn.SortedLooks).
local function MirrorTexts(att, region, data, useShadows, plan)
  local s = att.shadows
  att.mirrored = {}
  local roles, plans = Engine.SubTextRoles(data)
  local haveP, haveS, haveN, pair, loneP
  local noP, onlyP = plan and plan.twinNoP, plan and plan.twinOnlyP
  local ri = 0
  local base = region.id and WA.GetData(region.id) or data          -- WA's own are on or off by it, not by a look's data
  for i, sub in ipairs(data.subRegions or {}) do
    if Private.subRegionTypes[sub.type] then
      ri = ri + 1
      local live = region.subRegions and region.subRegions[ri]
      local role = roles[i]
      local bsub = type(base.subRegions) == "table" and base.subRegions[i] or sub
      local on = live and Engine.SubOn(bsub)
      -- one that is off there (a look switches it on) shows only by a condition of WA's own, with what WA has for it
      if live and (role and on or Engine.WordsOnly(data, i, bsub)) then att.mirrored[ri] = Engine.SubTag(region, i) end
      if onlyP and role ~= "p" then
        -- the row's own frames draw it
      elseif role == "p" and noP then
        -- the twin draws it
      elseif role == "p" then
        haveP = true
        if useShadows then
          StyleShadowText(region, s.duration, sub, false, att); s.duration:Show()
          loneP = { sub = sub, tp = plans[i], spec = plan and plan.durColor and plan.durColor.sub == i and plan.durColor or nil }
        end
      elseif role == "s" then
        if useShadows and not Engine.WordsOff(att, plans[i], sub) then
          haveS = not att.button or Engine.BindLoneCount(att, s.count, sub, plans[i], plan)
          if haveS then StyleShadowText(region, s.count, sub, true, att); s.count:SetAlpha(1)
          elseif live then att.mirrored[ri] = nil end
        end
      elseif role == "pair" then
        haveP, haveS, pair = true, true, true
        if useShadows and att.button then Engine.MirrorPair(att, region, sub, plans[i], plan) end
      elseif not role and not haveN and useShadows and s.name and sub.type == "subtext" and sub.text_visible ~= false
             and Trim(sub.text_text) == "%n" then
        haveN = true
        if on then att.mirrored[ri] = Engine.SubTag(region, i) end
        StyleShadowText(region, s.name, sub, true, att); s.name:SetAlpha(1)
      end
    end
  end
  if useShadows then
    if not haveP then s.duration:Hide() end     -- Shown is not a secret aspect of the duration text
    if s.count and not haveS then s.count:SetAlpha(0) end   -- Shown IS secret on the count text; Alpha is ours
    if s.name and not haveN then s.name:SetAlpha(0) end
    -- a lone %p first (it takes the duration text over from a pair's binding), then the pair let go
    if loneP and att.button then Engine.BindLoneDuration(att, loneP.sub, loneP.spec, loneP.tp, plan) end
    if not pair then Engine.UnbindPair(att) end
  end
end

-- A note of the tabs: text, its paragraph; short, the same for a chat line (no colour codes, no "|", 250 characters);
-- part, the player does not see something they asked for. Joined to a string it reads as its text.
do
  local joined = {
    __concat = function(a, b) return tostring(a) .. tostring(b) end,
    __tostring = function(note) return note.text end,
  }
  function Engine.TextNote(text, short, part)
    if #short > 250 then short = (short:sub(1, 246):match("^(.*)%s") or "") .. " ..." end
    return setmetatable({ text = text, short = short, part = part }, joined)
  end
end

-- a sub-text as typed, for the notes: not read as a colour or a line break
function Engine.TextShown(sub) return (Trim(sub and sub.text_text):gsub("|", "||")) end

-- a text that is not drawn, as another one (won) already shows the aura's time ("time") or stacks ("stacks")
function Engine.TakenNote(sub, won, what)
  return Engine.TextNote(
    T("|cffff9933Note:|r the text '%s' is not drawn: the text '%s' already shows the aura's %s, and EverAuras draws one time text and one stack text per display. Hide one of the two, or show it in a second display.")
      :format(Engine.TextShown(sub), Engine.TextShown(won), what == "time" and T("time") or T("stacks")),
    what == "time" and T("a second text with the aura's time is not drawn (one per display)")
      or T("a second text with the aura's stacks is not drawn (one per display)"), true)
end

-- The tabs' words on the sub-texts of the live aura: time and stacks in one text, stacks with words the game writes by one
-- rule, and the texts left undrawn because another one took the duration text or the stack count (Engine.SubTextRoles).
-- plan: the display's or its part with the live aura (plan.parts.found), for the stacks' words; nothing for a display
-- without one. Every other word on the texts: Engine.PlainNotes.
function Engine.SubTextNotes(data, plan)
  local out = {}
  if plan and plan.parts then plan = plan.parts.found end
  if not plan or plan.mode == "missing" then return out end
  local roles, plans, by = Engine.SubTextRoles(data)
  for i, sub in ipairs(data.subRegions or {}) do
    local role, tp = roles[i], plans[i]
    if role == "pair" then
      local side = ResolveSelfPoint(sub, data.regionType):upper()
      local centred = not (side:find("LEFT", 1, true) or side:find("RIGHT", 1, true))
      out[#out + 1] = T("|cff33ff99Time and stacks:|r the game writes the text '%s' as two texts side by side%s%s. %s.")
        :format(Engine.TextShown(sub), tp.oneLine and T(", its line break as a space") or "",
                centred and T("; centred, it may sit a pixel or two off") or "",
                Engine.PairRuleOK(tp, plan) == false and T("0 stacks read 0") or T("0 stacks leave the number out, as in WeakAuras"))
    elseif role == "s" and tp and not tp.pure and not Engine.WordsRefused(tp, plan, sub)
           and Engine.PairRuleOK(tp, plan, sub) == false then
      out[#out + 1] = T("|cffff9933Note:|r the text '%s' reads 0 for an aura without stacks, where WeakAuras leaves the number out.")
        :format(Engine.TextShown(sub))
    elseif role == "time" or role == "stacks" then
      out[#out + 1] = Engine.TakenNote(sub, data.subRegions[by[role]], role)
    end
  end
  return out
end

-- Glow. WA's glow sits on the WA region, which stays visible while the engine decides what is drawn,
-- so it would frame an empty spot. Engine-driven icons draw a STATIC glow instead, in the element that
-- follows the aura: the slot button (Found), the missing clip (Missing), a curve-driven text (time
-- left). Texture and coordinates are LibCustomGlow's outer button glow; WA's glow colour, scale and
-- offsets apply, the animation does not. 'Show On: Always' keeps WA's own glow (the icon is always there).
local GLOW_TEX = "Interface\\SpellActivationOverlay\\IconAlert"
local GLOW_TC = { 0.00781250, 0.50781250, 0.27734375, 0.52734375 }
local GLOW_SIZE = 1.4

-- The first glow of the display that is switched on: { r, g, b, a, scale, x, y } or nil.
local function GlowSpec(data)
  for _, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subglow" and sub.glow then
      local c = sub.useGlowColor and sub.glowColor or nil
      return { c and c[1] or 1, c and c[2] or 1, c and c[3] or 1, c and c[4] or 1,
               tonumber(sub.glowScale) or 1, tonumber(sub.glowXOffset) or 0, tonumber(sub.glowYOffset) or 0 }
    end
  end
end

local function GlowSize(w, h, g)
  return math.floor(w * GLOW_SIZE * g[5] + 0.5), math.floor(h * GLOW_SIZE * g[5] + 0.5)
end

-- How far a glow reaches past the icon: the missing clip must be that much larger to show it whole.
local function GlowMargin(w, h, g)
  if not g then return 0 end
  local gw, gh = GlowSize(w, h, g)
  return math.ceil(math.max(gw - w, gh - h) / 2 + math.max(math.abs(g[6]), math.abs(g[7]))) + 1
end

local function StyleGlowTexture(tex, anchor, w, h, g)
  if not g then tex:Hide(); return end
  local gw, gh = GlowSize(w, h, g)
  tex:SetTexture(GLOW_TEX)
  tex:SetTexCoord(GLOW_TC[1], GLOW_TC[2], GLOW_TC[3], GLOW_TC[4])
  tex:SetVertexColor(g[1], g[2], g[3], g[4])
  tex:ClearAllPoints()
  tex:SetPoint("CENTER", anchor, "CENTER", g[6], g[7])
  tex:SetSize(gw, gh)
  tex:Show()
end

-- WA sub-regions that would show at the wrong time while engine-driven: every glow that is switched on
-- (replaced by the static glow) and, when asked, the border. Joins att.mirrored, so OnLayout hides them
-- and TurnOff gives them back. Only ones that are on: handing back cannot show one that was off.
local function HideStaticDecor(att, region, data, withBorder)
  -- on or off as WA draws it (the display's own data): a look that turns an off border or glow on must not hand WA's
  -- back as shown, nor keep WA's glow dark where a condition WA applies itself lights it too
  local base = region.id and WA.GetData(region.id) or data
  local ri = 0
  for i, sub in ipairs(data.subRegions or {}) do
    if Private.subRegionTypes[sub.type] then
      ri = ri + 1
      local live = region.subRegions and region.subRegions[ri]
      local bsub = type(base.subRegions) == "table" and base.subRegions[i] or sub
      if live and ((sub.type == "subglow" and bsub.glow)
                   or (withBorder and sub.type == "subborder" and bsub.border_visible ~= false)) then
        att.mirrored[ri] = Engine.SubTag(region, i)
      end
    end
  end
end

-- A Progress Bar that draws its border itself (Engine.BarOwnBorder): WA's own borders on the bar's areas are hidden
-- while engine-driven (also one on the icon of a bar whose icon is off, which hangs on nothing); one on another
-- sub-element stays (Engine.BarBorderArea). base: the display's own data (a border is on or off as WA draws it).
function Engine.HideBarBorders(att, region, base)
  local ri = 0
  for i, sub in ipairs(type(base.subRegions) == "table" and base.subRegions or {}) do
    if type(sub) == "table" and Private.subRegionTypes[sub.type] then
      ri = ri + 1
      local live = region.subRegions and region.subRegions[ri]
      if live and sub.type == "subborder" and sub.border_visible ~= false and Engine.BarBorderArea(base, sub) ~= nil then
        att.mirrored[ri] = Engine.SubTag(region, i)
      end
    end
  end
end

-- Border. WA's border is a frame on WA's region, which stays shown while the engine decides what is drawn,
-- so it framed an empty spot, and in a Dynamic Group the game packs or sorts only the engine's drawing (WA's
-- frames may not hang on it). A Found icon draws the border itself, inside its aura button, so it goes with
-- the aura, the Stack Count and time gates and the packed or sorted place: WA's edge file in the eight pieces
-- of WA's backdrop (BackdropTemplateM33kAuras: corners, edges between them, its texture coordinates), with
-- WA's size, offset and colour, sized from plain data at safe time like the arc pieces in the same buttons.
-- 'Force pixel perfect scale' scales the sizes the way WA scales its frame. A look (conditions on stacks or
-- the time left) gives its own border colour. A Missing icon draws it in its Missing clip (Engine.MissingBorder).
-- WA's own border stays on a refresh icon (shown with and without the aura, and framing an empty spot at other
-- stacks) and on Always (WA's icon is always there), and where a condition WA applies itself changes it
-- (Engine.BorderLive), unless the display is in a packed or sorted row, where WA's own is hidden.
do
  local C0 = 0.0625
  local C1 = 1 - C0
  -- per piece: ULx, ULy, LLx, LLy, URx, URy, LRx, LRy; "x" / "y": the edge's repeats
  local UV = {
    TopLeftCorner = { 0.5078125, C0, 0.5078125, C1, 0.6171875, C0, 0.6171875, C1 },
    TopRightCorner = { 0.6328125, C0, 0.6328125, C1, 0.7421875, C0, 0.7421875, C1 },
    BottomLeftCorner = { 0.7578125, C0, 0.7578125, C1, 0.8671875, C0, 0.8671875, C1 },
    BottomRightCorner = { 0.8828125, C0, 0.8828125, C1, 0.9921875, C0, 0.9921875, C1 },
    TopEdge = { 0.2578125, "x", 0.3671875, "x", 0.2578125, C0, 0.3671875, C0 },
    BottomEdge = { 0.3828125, "x", 0.4921875, "x", 0.3828125, C0, 0.4921875, C0 },
    LeftEdge = { 0.0078125, C0, 0.0078125, "y", 0.1171875, C0, 0.1171875, "y" },
    RightEdge = { 0.1328125, C0, 0.1328125, "y", 0.2421875, C0, 0.2421875, "y" },
  }
  local PIECES = { "TopLeftCorner", "TopRightCorner", "BottomLeftCorner", "BottomRightCorner",
                   "TopEdge", "BottomEdge", "LeftEdge", "RightEdge" }
  local CORNER = { TopLeftCorner = "TOPLEFT", TopRightCorner = "TOPRIGHT", BottomLeftCorner = "BOTTOMLEFT",
                   BottomRightCorner = "BOTTOMRIGHT" }
  -- an edge spans from one corner to the next (NineSliceUtil's layout): its TOPLEFT and BOTTOMRIGHT
  local EDGE = {
    TopEdge = { "TopLeftCorner", "TOPRIGHT", "TopRightCorner", "BOTTOMLEFT" },
    BottomEdge = { "BottomLeftCorner", "TOPRIGHT", "BottomRightCorner", "BOTTOMLEFT" },
    LeftEdge = { "TopLeftCorner", "BOTTOMLEFT", "BottomLeftCorner", "TOPRIGHT" },
    RightEdge = { "TopRightCorner", "BOTTOMLEFT", "BottomRightCorner", "TOPRIGHT" },
  }

  -- an edge file as WA takes it (Border.lua: SetBackdrop when LibSharedMedia gives one): a path, or a file ID number (a
  -- media addon may register it so); its backdrop and our pieces pass either to Texture:SetTexture
  function Engine.EdgeFile(file)
    return (type(file) == "string" and file ~= "") or type(file) == "number"
  end

  -- the borders WA draws on the display (switched on, with an edge file), as plain data, in WA's order. area: where a
  -- Progress Bar's border hangs, its 'Border Anchor' (Engine.BarBorderArea; nil on other displays)
  function Engine.BorderSpecs(data)
    local out = {}
    for i, sub in ipairs(data.subRegions or {}) do
      if sub.type == "subborder" and sub.border_visible ~= false and sub.border_edge ~= "None" then
        local okF, file = pcall(LSM.Fetch, LSM, "border", sub.border_edge or "Square Full White")
        if okF and Engine.EdgeFile(file) then
          local c = type(sub.border_color) == "table" and sub.border_color or {}
          out[#out + 1] = { i = i, file = file, size = math.max(1, tonumber(sub.border_size) or 2),
                            offset = tonumber(sub.border_offset) or 0,
                            color = { tonumber(c[1]) or 1, tonumber(c[2]) or 1, tonumber(c[3]) or 1, tonumber(c[4]) or 1 },
                            alpha = tonumber(sub.border_alpha) or 1, pp = sub.border_ppscale and true or false,
                            area = data.regionType == "aurabar" and tostring(sub.anchor_area or "bar") or nil }
        end
      end
    end
    return out
  end

  function Engine.BorderKey(data)
    local parts = {}
    for _, b in ipairs(Engine.BorderSpecs(data)) do
      parts[#parts + 1] = table.concat({ b.i, b.file, b.size, b.offset, table.concat(b.color, ","), b.alpha,
                                         tostring(b.pp), b.area or "" }, "/")
    end
    return table.concat(parts, ";")
  end

  -- Progress Bars. WA hangs a bar's border on the area its 'Border Anchor' names (AuraBar.lua AnchorSubRegion, "area"):
  -- the whole display ('bar', WA's default), the bar beside the icon ('bg', its background), the icon ('icon'), or the
  -- fill ('fg'), which moves with the time left. The bar's aura button has each of them (the button, the StatusBar, the
  -- icon, the StatusBar's fill), so the engine draws the border there, where it goes with the aura, the Stack Count
  -- gates and a packed or sorted row. Returns the area; false where neither draws one (the icon of a bar whose icon is
  -- off: WA's icon then has no place, AuraBar.lua, and WA's border hangs on nothing); nil for a border on another
  -- sub-element ('sub.N.tickarea.i', a Tick's area, the only other area WA offers; the Tick is WA's own, shown whenever
  -- WA shows the display, and keeps a Dynamic Group from packing): it stays WA's own.
  Engine.BAR_BORDER_AREAS = { bar = true, bg = true, icon = true, fg = true }
  function Engine.BarBorderArea(data, sub)
    local area = type(sub) == "table" and sub.anchor_area or "bar"
    if not Engine.BAR_BORDER_AREAS[area] then return nil end
    if area == "icon" and not data.icon then return false end
    return area
  end

  -- the borders a Progress Bar draws itself (Engine.BorderSpecs with an area the engine has)
  function Engine.BarBorderSpecs(data)
    local out = {}
    for _, b in ipairs(Engine.BorderSpecs(data)) do
      if Engine.BarBorderArea(data, data.subRegions[b.i]) then out[#out + 1] = b end
    end
    return out
  end

  -- whether a Progress Bar draws its border itself, as a Found icon does (Engine.OwnBorder): bars are Found only
  -- (FOUND_ONLY). WA's own stays where a condition WA applies itself changes it (Engine.BorderLive), unless the bar is
  -- packed or sorted in a Dynamic Group, where WA's own is hidden: the row draws it without that condition's changes.
  function Engine.BarOwnBorder(data, plan)
    if data.regionType ~= "aurabar" or not plan or plan.mode ~= "active" then return false end
    if #Engine.BarBorderSpecs(data) == 0 then return false end
    return not Engine.BorderLive(data, plan) or Engine.InDynRow(data)
  end

  -- the Display tab's words for a Progress Bar's border, or nil where none shows: the engine's (with the bar), WA's own
  -- where a condition WA applies itself changes it (outside a row), WA's own on another sub-element (hidden in a row, as
  -- WA's own sub-elements are there). One that only a look of conditions on stacks or the time left switches on is the
  -- engine's (a condition WA applies itself that switches one on is live, the first case). A border on the icon of a bar
  -- whose icon is off frames nothing (Engine.BarBorderArea false): never named. noWAOwn: WA hides the display itself (a
  -- group trigger's copies on unit frames), so none of WA's own shows.
  function Engine.BarBorderKept(data, plan, noWAOwn)
    if not Engine.AnyBorder(data, plan) then return nil end
    local subs = type(data.subRegions) == "table" and data.subRegions or {}
    local function EdgeOK(sub)
      if sub.border_edge == "None" then return false end
      local okF, file = pcall(LSM.Fetch, LSM, "border", sub.border_edge or "Square Full White")
      return okF and Engine.EdgeFile(file)
    end
    -- the borders that can show at all: switched on, by a condition WA applies itself or by a look, and not on an icon
    -- that is off
    local function LookOn(i)
      for _, l in ipairs(type(plan) == "table" and type(plan.looks) == "table" and plan.looks or {}) do
        for _, chg in ipairs(type(l) == "table" and type(l.changes) == "table" and l.changes or {}) do
          if type(chg) == "table" and type(chg.path) == "table" and chg.path[1] == i and chg.path[2] == "border_visible"
             and chg.value then return true end
        end
      end
      return false
    end
    local any = false
    for i, sub in ipairs(subs) do
      if type(sub) == "table" and sub.type == "subborder" and Engine.BarBorderArea(data, sub) ~= false and EdgeOK(sub)
         and (sub.border_visible ~= false or Engine.SubPropOn(data, i, "border_visible", plan) or LookOn(i)) then
        any = true
      end
    end
    if not any then return nil end
    local gp = Engine.DynRowPlan(data)
    local row, live = gp ~= nil, Engine.BorderLive(data, plan)
    if live and not row then
      return (not noWAOwn) and T("WeakAuras' own border, as a condition changes it (also while nothing is drawn)") or nil
    end
    local ours, waOwn, waRow = false, false, false
    for _, b in ipairs(Engine.BorderSpecs(data)) do
      local area = Engine.BarBorderArea(data, subs[b.i])
      if area then ours = true elseif area == nil and not row then waOwn = true end
    end
    -- one off that a look switches on (the looks vary only borders on the bar's own areas, Path), with an edge WA draws:
    -- drawn by that look, but not in a group sorted by the time left, whose frames all take the first child's own border
    if not ours and not (gp and gp.sorted) then
      for i, sub in ipairs(subs) do
        if type(sub) == "table" and sub.type == "subborder" and Engine.BarBorderArea(data, sub) and EdgeOK(sub) and LookOn(i) then
          ours = true
        end
      end
    end
    -- in a row, one off that a condition WA applies itself switches on: the engine draws none (it draws the borders that
    -- are on) and WA's own is not hidden, so it shows where WA lays the display out, not in the row (HideWASubs)
    if row then
      for i, sub in ipairs(subs) do
        if type(sub) == "table" and sub.type == "subborder" and sub.border_visible == false and Engine.BarBorderArea(data, sub) ~= false
           and EdgeOK(sub) and Engine.SubPropOn(data, i, "border_visible", plan) then
          waRow = true
        end
      end
    end
    if noWAOwn then waOwn, waRow = false, false end
    local parts = {}
    if ours then parts[#parts + 1] = T("the border (shown only while the bar is)") end
    if waOwn then parts[#parts + 1] = T("WeakAuras' own border on another sub-element (also while nothing is drawn)") end
    if waRow then
      parts[#parts + 1] = T("WeakAuras' own border where a condition switches it on (where WeakAuras places the display, not in the row, also while nothing is drawn)")
    end
    return #parts > 0 and table.concat(parts, T(" and ")) or nil
  end

  -- A condition WA applies itself that never comes true here: one on what the aura does (its stacks, its time ...), as WA's
  -- state of an Aura trigger the game draws is the same all the time. One on a value that state has (its name, its counts,
  -- 'Aura(s) Found', 'Active') is always true or never, one on 'Since Active' comes true (Engine.CheckTrue). Half set up on
  -- such a trigger: never. aura: plan.auraTriggers; without data, what only the display's data tells may come true.
  function Engine.NeverFires(ch, aura, data)
    local r = Engine.CheckTrue(data, ch, aura)
    if r then return r == "never" end
    return type(ch) == "table" and ch.variable ~= nil and aura[ch.trigger] and true or false
  end

  -- a condition WA applies itself changes a border (the conditions the engine draws as looks, plan.lookConds,
  -- do not count): only WA's own border follows it

  function Engine.BorderLive(data, plan)
    local used = plan and plan.lookConds or {}
    local aura = plan and plan.auraTriggers or { [1] = true }
    for ci, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
      if type(c) == "table" and not used[ci] and not Engine.NeverFires(c.check, aura, data) then
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          local n = type(chg) == "table" and type(chg.property) == "string" and chg.property:match("^sub%.(%d+)%.border_")
          local sub = n and type(data.subRegions) == "table" and data.subRegions[tonumber(n)]
          if type(sub) == "table" and sub.type == "subborder" then return true end
        end
      end
    end
    return false
  end

  -- a condition WA applies itself changes sub-text i (any of its properties; the conditions the engine draws as
  -- looks, plan.lookConds, do not count): the engine's still copy could not follow it, so the text stays WA's own.
  -- plan: the display's whole plan (default: the one decided); the plans of its parts have no auraTriggers / lookConds.
  function Engine.TextLive(data, i, plan)
    plan = plan or (data and data.uid and decided[data.uid]) or nil
    local used = plan and plan.lookConds or {}
    local aura = plan and plan.auraTriggers or { [1] = true }
    local prefix = ("sub.%d."):format(i)
    for ci, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
      if type(c) == "table" and not used[ci] and not Engine.NeverFires(c.check, aura, data) then
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          if type(chg) == "table" and type(chg.property) == "string" and chg.property:sub(1, #prefix) == prefix then return true end
        end
      end
    end
    return false
  end

  -- a condition WA applies itself (as Engine.TextLive) sets sub-element i's setting prop to a true value
  function Engine.SubPropOn(data, i, prop, plan)
    plan = plan or (data and data.uid and decided[data.uid]) or nil
    local used = plan and plan.lookConds or {}
    local aura = plan and plan.auraTriggers or { [1] = true }
    local name = ("sub.%d.%s"):format(i, prop)
    for ci, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
      if type(c) == "table" and not used[ci] and not Engine.NeverFires(c.check, aura, data) then
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          if type(chg) == "table" and chg.property == name and chg.value then return true end
        end
      end
    end
    return false
  end

  -- the display's own custom code reaches its sub-elements (aura_env.region.subRegions...): it may write a static text
  -- itself (a keybind, a label), which the engine's still copy could not follow, so its static texts stay WA's own. The
  -- code that runs: a condition's Run Custom Code (one that can fire, as Engine.TextLive), the actions' (On Init, On Load,
  -- On Unload, On Show, On Hide), the custom text function, the custom triggers and untriggers, and the animations' custom
  -- functions. plan: the display's whole plan.
  -- icon: asked for the icon itself (its colour, grey, crop or picture) instead: not state.icon, nor a text's own :Color(.
  local ICON_CODE = { "region%.icon", ":SetIcon%w*%(", "%.icon%s*:", "[^%]]:Color%(", ":ColorAnim%(", "[%w_]:SetDesaturated%(", "[%w_]:SetZoom%(" }
  function Engine.CodeTouchesSubs(data, plan, icon)
    if type(data) ~= "table" then return false end
    local function hit(s)
      if type(s) ~= "string" then return false end
      if not icon then return s:find("subRegions", 1, true) ~= nil end
      for _, p in ipairs(ICON_CODE) do if s:find(p) then return true end end
      return false
    end
    plan = plan or (data.uid and decided[data.uid]) or nil
    local used = plan and plan.lookConds or {}
    local aura = plan and plan.auraTriggers or { [1] = true }
    for ci, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
      if type(c) == "table" and not used[ci] and not Engine.NeverFires(c.check, aura, data) then
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          if type(chg) == "table" and chg.property == "customcode" and type(chg.value) == "table" and hit(chg.value.custom) then
            return true
          end
        end
      end
    end
    local a = type(data.actions) == "table" and data.actions or {}
    local init, start, finish = type(a.init) == "table" and a.init or {}, type(a.start) == "table" and a.start or {},
                                type(a.finish) == "table" and a.finish or {}
    if (init.do_custom and hit(init.custom)) or (init.do_custom_load and hit(init.customOnLoad))
       or (init.do_custom_unload and hit(init.customOnUnload))
       or (start.do_custom and hit(start.custom)) or (finish.do_custom and hit(finish.custom)) or hit(data.customText) then
      return true
    end
    -- custom triggers (custom, customDuration, customName, ...) and their untriggers
    for _, tr in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
      local t = type(tr) == "table" and type(tr.trigger) == "table" and tr.trigger or nil
      local un = t and t.type == "custom" and (t.custom_type == "status" or (t.custom_type == "event" and t.custom_hide == "custom"))
                 and type(tr.untrigger) == "table" and tr.untrigger or nil
      for _, part in ipairs({ t or false, un or false }) do
        for k, v in pairs(part or {}) do
          if type(k) == "string" and k:sub(1, 6) == "custom" and hit(v) then return true end
        end
      end
    end
    -- a custom animation's custom functions (WA runs one only when its kind is on and set to custom)
    for _, anim in pairs(type(data.animation) == "table" and data.animation or {}) do
      if type(anim) == "table" and anim.type == "custom" then
        for _, kind in ipairs({ "alpha", "translate", "scale", "rotate", "color" }) do
          if anim["use_" .. kind] and anim[kind .. "Type"] == "custom" and hit(anim[kind .. "Func"]) then return true end
        end
      end
    end
    return false
  end

  -- The marked sets (att.mirrored, dynHidden, emptySet, emptyOnly: MirrorTexts): index ri in region.subRegions -> the
  -- display's own data entry it was marked for (data index i), or true when the display has no data at hand.
  function Engine.SubTag(region, i)
    local base = region and region.id and WA.GetData(region.id)
    local t = base and type(base.subRegions) == "table" and base.subRegions[i]
    return type(t) == "table" and t or true
  end

  -- the frame WA has now for a marked entry: where its data entry is now (WA's modify can drop or move entries while
  -- the engine stays on), else the same sub-element at its place (a replaced list), nil once it is gone (WA's modify
  -- has just shown or hidden it by its data)
  function Engine.MarkedSub(region, ri, tag)
    local subs = region and region.subRegions
    if type(subs) ~= "table" then return nil end
    if tag == true then return subs[ri] end
    local data = region.id and WA.GetData(region.id)
    local list = data and data.subRegions
    if type(list) ~= "table" then return subs[ri] end
    local n, atRi = 0, nil
    for _, s in ipairs(list) do
      if type(s) == "table" and Private.subRegionTypes[s.type] then
        n = n + 1
        if s == tag then return subs[n] end
        if n == ri then atRi = s end
      end
    end
    -- the list was replaced (Paste Settings, an import update copy every entry): the one at the same place, if it is the
    -- same sub-element (Engine.SameSub)
    if atRi and Engine.SameSub(atRi, tag) then return subs[ri] end
    return nil
  end

  -- the same sub-element in a replaced list: its kind, words, place and rotation, and whether it is on (sizes, colours and
  -- fonts may come with the paste)
  function Engine.SameSub(a, b)
    return a.type == b.type and a.text_text == b.text_text and a.anchor_point == b.anchor_point and a.rotateText == b.rotateText
           and Engine.SubOn(a) == Engine.SubOn(b)
  end

  -- whether set holds the entry (the same data entry, wherever it is now)
  function Engine.InMarked(set, ri, tag)
    if type(set) ~= "table" then return false end
    if tag == true then return set[ri] ~= nil end
    if set[ri] == tag then return true end
    for _, t in pairs(set) do if t == tag then return true end end
    return false
  end

  -- a marked entry that WA shows by its data (handing back never shows one that is off now)
  function Engine.SubOn(tag)
    if type(tag) ~= "table" then return true end
    if tag.type == "subtext" then return tag.text_visible ~= false end
    if tag.type == "subborder" then return tag.border_visible ~= false end
    if tag.type == "subglow" then return tag.glow and true or false end
    return true
  end

  -- What a look hid that the next look of the display leaves to WA again: given back (shown where WA's data has it on).
  -- WA's modify shows its sub-regions, but OnLayout, inside that same modify, hid them again with the set from before it
  -- (an edit while the engine stays on), and nothing in WA shows them afterwards. old: the set the look started from.
  function Engine.HandBack(att, region, old)
    if type(old) ~= "table" or old == att.mirrored then return end
    for ri, tag in pairs(old) do
      if not Engine.InMarked(att.mirrored, ri, tag) then
        local live = Engine.MarkedSub(region, ri, tag)
        if live and live.SetShown then live:SetShown(Engine.SubNow(region, ri, tag)) end
      end
    end
  end

  -- looks that change a border (only: and nothing else)
  function Engine.LooksBorder(data, looks, only)
    local any = false
    for _, l in ipairs(looks or {}) do
      for _, chg in ipairs(l.changes or {}) do
        local sub = #chg.path == 2 and type(data.subRegions) == "table" and data.subRegions[chg.path[1]]
        if type(sub) == "table" and sub.type == "subborder" then any = true elseif only then return false end
      end
    end
    return any
  end

  -- a display the game packs or sorts in a Dynamic Group (WA's own sub-elements are hidden there): its group's plan
  function Engine.DynRowPlan(data)
    local gdata = data.parent and WA.GetData(data.parent)
    if not (gdata and gdata.regionType == "dynamicgroup" and Engine.DynPlan) then return nil end
    local ok, gp = pcall(Engine.DynPlan, gdata)
    return ok and type(gp) == "table" and gp or nil
  end
  function Engine.InDynRow(data) return Engine.DynRowPlan(data) ~= nil end

  -- whether a Found icon draws its border itself (see above)
  function Engine.OwnBorder(data, plan)
    if not plan or plan.mode ~= "active" or plan.missingPart then return false end
    if #Engine.BorderSpecs(data) == 0 then return false end
    return not Engine.BorderLive(data, plan) or Engine.InDynRow(data)
  end

  -- whether a group trigger's icon copies draw the border in their Missing clip (Engine.ApplyCopies), for a
  -- member who lacks the aura, as WA draws it on each of its clones: 'All' where the copies draw their border
  -- with the aura (Engine.OwnBorder), and 'Unaffected' on unit frames or in a row (layout: Engine.CopyLayout's).
  -- Not where a condition WA applies itself changes the border (Engine.BorderLive): the copies have no look of
  -- it, so WA's own stays, on the display itself, as for 'All' and 'Affected'. Not at the display's own place
  -- either, where WA's own frames the copies lying on it (also while none shows: a known gap).
  function Engine.CopyBorder(data, plan, layout)
    if data.regionType ~= "icon" or not (plan and plan.group) then return false end
    if plan.group.pattern == "all" then return Engine.OwnBorder(data, plan) end
    if plan.mode ~= "missing" or not plan.group.clones or not (layout == "frame" or layout == "row") then return false end
    return #Engine.BorderSpecs(data) > 0 and not Engine.BorderLive(data, plan)
  end

  -- whether a Missing icon draws WA's border in its Missing clip (Engine.MissingBorderLook), so it shows exactly while
  -- the icon does: WA's own frames an empty spot while the aura is up. Not a group trigger's (Engine.CopyBorder), a
  -- refresh icon, nor where a condition WA applies itself changes the border (Engine.BorderLive): WA's own stays
  -- there. Nor one drawn by time-left parts: ApplyCompositeLook hides WA's own there, and none is drawn (a known gap).
  function Engine.MissingBorder(data, plan)
    if data.regionType ~= "icon" or not plan or plan.mode ~= "missing" or plan.group or plan.parts or plan.missingPart then
      return false
    end
    return #Engine.BorderSpecs(data) > 0 and not Engine.BorderLive(data, plan)
  end

  -- how far past the icon such a border reaches (in the border's own units, Engine.BorderUnit), so the Missing clip
  -- reaches as far (as a group trigger's copies, Engine.ApplyCopies): 0 for none, at most PLAIN_REACH. Never throws:
  -- the Missing group's layout is built from it.
  function Engine.MissingBorderReach(region, data, plan)
    local ok, reach = pcall(function()
      local r = 0
      if Engine.MissingBorder(data, plan) then
        for _, b in ipairs(Engine.BorderSpecs(data)) do
          r = math.max(r, math.ceil(math.max(0, b.offset) * Engine.BorderUnit(region, b.pp) - 0.001))
        end
      end
      return r
    end)
    if not ok or type(reach) ~= "number" or reach ~= reach or reach < 0 then return 0 end
    return math.min(reach, Engine.PLAIN_REACH or 300)
  end

  -- whether the display has a border to show at all, for the Display tab's lists: one of WA's with an edge LibSharedMedia
  -- knows ('None' and an unknown edge give no file: WA sets no backdrop, Engine.BorderSpecs drops it), switched on, or
  -- switched on by a condition WA applies itself that can fire (Engine.SubPropOn) or by a look of conditions on stacks or
  -- the time left (plan.looks). WA's Border has no other condition that could show one. plan: the display's whole plan.
  function Engine.AnyBorder(data, plan)
    local subs = type(data.subRegions) == "table" and data.subRegions or {}
    for i, sub in ipairs(subs) do
      if type(sub) == "table" and sub.type == "subborder" and sub.border_edge ~= "None" then
        local okF, file = pcall(LSM.Fetch, LSM, "border", sub.border_edge or "Square Full White")
        if okF and Engine.EdgeFile(file) then
          if sub.border_visible ~= false or Engine.SubPropOn(data, i, "border_visible", plan) then return true end
          for _, l in ipairs(type(plan) == "table" and type(plan.looks) == "table" and plan.looks or {}) do
            for _, chg in ipairs(type(l) == "table" and type(l.changes) == "table" and l.changes or {}) do
              if type(chg) == "table" and type(chg.path) == "table" and chg.path[1] == i and chg.path[2] == "border_visible"
                 and chg.value then return true end
            end
          end
        end
      end
    end
    return false
  end

  local function NewBorder(parent)
    local f = CreateFrame("Frame", nil, parent)
    local b = { frame = f, parent = parent, pieces = {}, bias = {} }
    for _, name in ipairs(PIECES) do
      local t = f:CreateTexture(nil, "BORDER")
      b.pieces[name] = t
      local okB, bias = pcall(t.GetTexelSnappingBias, t)
      b.bias[name] = okB and type(bias) == "number" and bias or nil
    end
    return b
  end

  -- How many UI units one unit of a border's size and offset is, and the scale its edges tile by. Pixel perfect:
  -- WA's frame takes the screen's pixel scale, so its sizes count pixels; the same in ours (more than 2 units a
  -- pixel on a small screen at a small UI scale). Also how far an 'All' copy's Missing clip reaches.
  function Engine.BorderUnit(region, pp)
    local scale = 1
    local okS, es = pcall(region.GetEffectiveScale, region)
    if okS and type(es) == "number" and not issecretvalue(es) and es > 0 then scale = es end
    if pp and PixelUtil and PixelUtil.GetPixelToUIUnitFactor then
      local okP, px = pcall(PixelUtil.GetPixelToUIUnitFactor)
      if okP and type(px) == "number" and px > 0 then return px / scale, px end
    end
    return 1, scale
  end

  -- w, h: the size of what the border frames, at rest (default: the display's, Engine.BarAreaSize for a bar's areas)
  local function StyleBorder(b, anchor, under, region, spec, w, h)
    local f = b.frame
    local unit, texScale = Engine.BorderUnit(region, spec.pp)
    local e, off = spec.size * unit, spec.offset * unit
    f:ClearAllPoints()
    f:SetPoint("BOTTOMLEFT", anchor, "BOTTOMLEFT", -off, -off)
    f:SetPoint("TOPRIGHT", anchor, "TOPRIGHT", off, off)
    b.under = under
    Engine.BorderLevels({ borders = { b } })
    -- the edges tile as often as WA's backdrop tiles them on a frame of this size
    if not (w and h) then w, h = RegionSize(region) end
    local rx = math.max(0, (w + 2 * off) / e * texScale - 2 - C0)
    local ry = math.max(0, (h + 2 * off) / e * texScale - 2 - C0)
    local c = spec.color
    for _, name in ipairs(PIECES) do
      local t, uv = b.pieces[name], UV[name]
      t:SetTexture(spec.file, true, true)
      local v = {}
      for k = 1, 8 do v[k] = (uv[k] == "x" and rx) or (uv[k] == "y" and ry) or uv[k] end
      t:SetTexCoord(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8])
      t:SetVertexColor(c[1], c[2], c[3], c[4] * spec.alpha)
      pcall(t.SetSnapToPixelGrid, t, not spec.pp)
      if spec.pp then pcall(t.SetTexelSnappingBias, t, 0)
      elseif b.bias[name] then pcall(t.SetTexelSnappingBias, t, b.bias[name]) end
      t:ClearAllPoints()
      if CORNER[name] then
        t:SetPoint(CORNER[name], f, CORNER[name], 0, 0)
        t:SetSize(e, e)
      else
        local ed = EDGE[name]
        t:SetPoint("TOPLEFT", b.pieces[ed[1]], ed[2], 0, 0)
        t:SetPoint("BOTTOMRIGHT", b.pieces[ed[3]], ed[4], 0, 0)
      end
      t:Show()
    end
    f:Show()
  end

  -- s: the shadows that keep the borders (s.borders); parent: the frame inside the aura button they are made
  -- in; anchor: what they frame (the icon); under: the frame they sit just above (the texts frame, which lies above
  -- the cooldown swipe, as WA's sub-elements lie above its cooldown; the swipe where there is none);
  -- region: WA's; specs: Engine.BorderSpecs, or nil to hide them. Safe time only.
  function Engine.StyleBorders(s, parent, anchor, under, region, specs)
    s.borders = s.borders or {}
    local n = specs and #specs or 0
    for i = 1, math.max(n, #s.borders) do
      local spec, b = specs and specs[i], s.borders[i]
      if spec and not b then b = NewBorder(parent); s.borders[i] = b end
      if b then
        if spec then StyleBorder(b, anchor, under, region, spec) else b.frame:Hide() end
      end
    end
  end

  -- after the button's frame level was set again: the borders just above the texts (or the swipe) once more
  function Engine.BorderLevels(s)
    for _, b in ipairs(s and s.borders or {}) do
      pcall(function()
        local lv = b.parent:GetFrameLevel() + 1
        if b.under then lv = math.max(lv, b.under:GetFrameLevel() + 1) end
        b.frame:SetFrameLevel(lv)
      end)
    end
  end

  -- What a Progress Bar's border hangs on in its aura button (Engine.BarBorderArea): the button (the whole display),
  -- the StatusBar (the bar beside the icon, as WA's background), the icon, or the StatusBar's fill, which the game
  -- moves with the time left. att: a slot, a look, a group trigger's copy or a sorted row's frame (each draws the
  -- bar's pieces in its own button: BuildSlot, Dyn.SortedBarFrame). A group trigger's copy in a row or on unit frames
  -- has its button at the member's place, but its bar and icon hang on WA's display (BuildSlot): its whole-display
  -- border hangs there too, with them (a copy at the display's own place covers the display: the same either way).
  function Engine.BarArea(att, area)
    local s = att.shadows
    if area == "bar" then return (att.copyOf and att.region) or att.button end
    if area == "bg" then return s.bar end
    if area == "icon" then return s.icon end
    if area == "fg" and s.bar then return s.bar:GetStatusBarTexture() end
    return nil
  end

  -- the plain size of a bar's area at rest, over which WA's backdrop repeats a border's edges (AuraBar.lua: the icon a
  -- square of the display's shorter side, the bar the rest). The fill counts as the full bar: its edges keep the repeats
  -- of a full bar as it shrinks, where WA's backdrop repeats them anew (alike for an edge of one colour, WA's default).
  function Engine.BarAreaSize(region, data, area)
    local w, h = RegionSize(region)
    if area == "bar" then return w, h end
    local is = data.icon and math.min(w, h) or 0
    if area == "icon" then return math.max(1, is), math.max(1, is) end
    if tostring(data.orientation or "HORIZONTAL"):find("VERTICAL") then return w, math.max(1, h - is) end
    return math.max(1, w - is), h
  end

  -- A Progress Bar's borders in its aura button (specs: Engine.BarBorderSpecs, or nil to hide them), each on its area
  -- (Engine.BarArea), just above the bar's texts (WA adds a border after the bar's own texts). A border the game will
  -- not hang on the fill is drawn around the bar instead, and said once. Safe time, or a sorted row's frame being made.
  local fillRefused = false
  function Engine.StyleBarBorders(att, region, data, specs)
    local s = att.shadows
    s.borders = s.borders or {}
    for i = 1, math.max(specs and #specs or 0, #s.borders) do
      local spec, b = specs and specs[i], s.borders[i]
      local anchor = spec and Engine.BarArea(att, spec.area)
      if anchor and not b then b = NewBorder(att.button); s.borders[i] = b end
      if b and anchor then
        local w, h = Engine.BarAreaSize(region, data, spec.area)
        local ok, err = pcall(StyleBorder, b, anchor, s.texts, region, spec, w, h)
        if not ok and spec.area == "fg" and s.bar then
          if not fillRefused then
            fillRefused = true
            local handler = geterrorhandler and geterrorhandler()
            if handler then handler("engine (a bar's border on its fill, drawn around the bar instead): " .. tostring(err)) end
          end
          w, h = Engine.BarAreaSize(region, data, "bg")
          StyleBorder(b, s.bar, s.texts, region, spec, w, h)
        elseif not ok then
          error(err, 0)
        end
      elseif b then
        b.frame:Hide()
      end
    end
  end
end

-- Animated glow. Where a clip follows the aura part (the Missing clip, or the Found clip of a second
-- container), a frame of ours inside the clip carries the WA glow, drawn by ForeverGlow.lua with the WA
-- glow's own settings, so every glow type animates and shows only with that part. Nothing may be
-- re-parented into these clips (they inherit Blizzard's ban on layout scripts from the aura container):
-- WA's glow frame and LibCustomGlow's pooled frames are refused (tried 2026-09-27), so ForeverGlow
-- creates everything in place. The static glow above stays as the fallback, and a failure is reported.
local function FG() return Private.ForeverGlow end   -- ForeverGlow.lua loads after this file

-- The display's first glow that is switched on (its WA settings), or nil.
local function GlowSub(data)
  for _, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subglow" and sub.glow then return sub end
  end
end

-- The place of the display's glow (GlowSub) in WA's list of sub-regions (region.subRegions skips unknown types), or nil.
function Engine.GlowIndex(data)
  local g = type(data) == "table" and GlowSub(data)
  if not g then return nil end
  local ri = 0
  for _, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
    if type(sub) == "table" and Private.subRegionTypes[sub.type] then
      ri = ri + 1
      if sub == g then return ri end
    end
  end
  return nil
end

-- The level of a glow holder the engine draws a display's glow in: default (just above what it frames), or one below
-- the level WA's own glow would have among the sub-elements WA keeps (Engine.SubRegionLevels: base + index + 4), so the
-- glow drawn (the holder + 1) lies where WA's would: above WA's own sub-elements listed before it, under those after it,
-- as WA orders them. A display's own glows and its looks'; a group trigger's copies keep their bands of 5. a.levelBase:
-- WA's frame level of the display (ApplyEngineFrameLevels).
function Engine.GlowLevel(a, default)
  local o = a.variantOf or a
  local gi, base = (not a.copyOf) and o.glowIdx, o.levelBase
  if not (gi and base) then return default end
  local lift = Engine.BandTop and Engine.BandTop(o) or 0
  return math.max(default, math.min(base + gi + 3 + lift, 9999))
end

-- How far a WA glow reaches past the icon: the clip must be that much larger to show it whole.
local function AnimatedGlowMargin(w, h, sub)
  if not sub then return 0 end
  local off = math.max(math.abs(tonumber(sub.glowXOffset) or 0), math.abs(tonumber(sub.glowYOffset) or 0))
  return math.ceil(math.max(w, h) * 0.5 * (tonumber(sub.glowScale) or 1)) + off + (tonumber(sub.glowThickness) or 1) + 4
end

-- anchor: the rect the glow goes around (default the whole display). Each holder keeps its anchor for
-- good, so a display whose glow moves to another area gets another holder (see PGLOW_KEYS).
local function GlowHolder(att, key, clip, anchor)
  local holder = att[key]
  if not holder then
    holder = CreateFrame("Frame", nil, clip)   -- created in the clip: never re-parented
    -- a plain rect, so its size is readable
    Engine.SetAnchors(att, holder, { { "TOPLEFT", anchor or att.host, "TOPLEFT" }, { "BOTTOMRIGHT", anchor or att.host, "BOTTOMRIGHT" } })
    holder:Hide()
    att[key] = holder
  end
  holder:SetFrameLevel(Engine.GlowLevel(att, clip:GetFrameLevel() + 2))
  return holder
end

local function StopAnimatedGlow(holder)
  if holder and FG() then pcall(FG().Stop, holder) end
end

-- Holders in the Found clip: the whole display, a Progress Bar's icon, a Progress Bar's bar.
local PGLOW_KEYS = { "pglow", "pglowIcon", "pglowBar" }
local function StopPresentGlows(att, except)
  for _, k in ipairs(PGLOW_KEYS) do
    if k ~= except then StopAnimatedGlow(att[k]) end
  end
end

local glowReported = false
-- Starts sub's glow on holder; false when it cannot (the caller then draws the static glow).
local function StartAnimatedGlow(holder, sub, w, h)
  if not (sub and FG()) then return false end
  local ok, started = pcall(FG().Start, holder, sub, w, h)
  if not ok then
    pcall(FG().Stop, holder)
    if not glowReported then
      glowReported = true
      local handler = geterrorhandler and geterrorhandler()
      if handler then handler("engine (animated glow): " .. tostring(started)) end
    end
    return false
  end
  return started and true or false
end

-- Margin of the Missing clip: room for the static glow texture or the animated glow, whichever is used.
local function ClipMargin(w, h, data, staticGlow)
  if not staticGlow then return 0 end
  return math.max(GlowMargin(w, h, staticGlow), AnimatedGlowMargin(w, h, GlowSub(data)))
end

-- Found Progress Bars and Progress Textures: WA's glow, animated, in the Found clip, so it shows only
-- with the aura. The area is WA's own: the whole display, or on a bar its icon or bar ('fg', the moving
-- fill, has no plain size: drawn around the bar). WA's own glow is hidden while engine-driven.
local function GlowArea(att, region, data, sub)
  if att.isBar then
    local area = sub and sub.anchor_area or "bar"
    if area == "icon" and region.icon then return "pglowIcon", region.icon end
    if (area == "bg" or area == "fg") and region.bar and region.bar.bg then return "pglowBar", region.bar.bg end
  end
  return "pglow", att.host
end

local function ApplyFoundGlow(att, region, data, plan)
  local sub = plan.mode == "active" and not plan.noGlow and GlowSub(data) or nil
  local key, anchor = GlowArea(att, region, data, sub)
  StopPresentGlows(att, key)
  local animated = false
  if sub and att.pclipShown then
    local w, h = RegionSize(anchor)
    animated = StartAnimatedGlow(GlowHolder(att, key, att.pclip, anchor), sub, w, h)
  end
  if not animated then StopAnimatedGlow(att[key]) end
  HideStaticDecor(att, region, data, att.isTex or att.isPic or att.isMotion or att.isModel)   -- textures: the border too (always shown)
end

-- Progress Bars: the engine drives its own StatusBar inside the slot button (SetDurationBar ->
-- StatusBar:SetTimerDuration with the aura's duration). WA's own bar, background and icon are hidden
-- while the display is engine-driven, and restored when it stops being so.
local WHITE = "Interface\\Buttons\\WHITE8X8"

local function SetBarVisuals(region, shown)
  local bar = region.bar
  if bar then bar:SetShown(shown); if bar.bg then bar.bg:SetShown(shown) end end
  if region.iconFrame then region.iconFrame:SetShown(shown) end
  if region.secretBar then region.secretBar:SetShown(shown) end
end

local function ApplyBarLook(att, region, data, plan)
  local s = att.shadows
  local fg = region.bar and region.bar.fg
  local atlas = fg and fg.GetAtlas and fg:GetAtlas()
  if atlas == "" then atlas = nil end
  local tex = (not atlas) and fg and fg:GetTexture() or nil
  s.bar:SetStatusBarTexture(atlas and WHITE or (tex or WHITE))
  if atlas then
    pcall(function() s.bar:GetStatusBarTexture():SetAtlas(atlas) end)
    s.barBg:SetAtlas(atlas)
  else
    s.barBg:SetTexture(tex or WHITE)
  end
  local c = data.barColor or { 1, 0, 0, 1 }
  s.bar:SetStatusBarColor(c[1] or 1, c[2] or 0, c[3] or 0, c[4] or 1)
  -- WA's 'Enable Gradient': the bar colour fades into Bar Color 2 across the fill (AuraBar.lua
  -- SetForegroundGradient). Without it, both ends get the bar colour, which clears an earlier gradient.
  local fill = s.bar:GetStatusBarTexture()
  if fill and fill.SetGradient and CreateColor then
    local c2 = (data.enableGradient and data.barColor2) or c
    pcall(fill.SetGradient, fill, data.gradientOrientation == "VERTICAL" and "VERTICAL" or "HORIZONTAL",
      CreateColor(c[1] or 1, c[2] or 0, c[3] or 0, c[4] or 1), CreateColor(c2[1] or 1, c2[2] or 0, c2[3] or 0, c2[4] or 1))
  end
  local bc = data.backgroundColor or { 0, 0, 0, 0.5 }
  s.barBg:SetVertexColor(bc[1] or 0, bc[2] or 0, bc[3] or 0, bc[4] or 0.5)
  local o = data.orientation or "HORIZONTAL"
  local vertical = o:find("VERTICAL") ~= nil
  s.bar:SetOrientation(vertical and "VERTICAL" or "HORIZONTAL")
  -- the end WA's fill hangs from (AuraBar.lua anchorAlignment, and its secret bar's SetReverseFill): the left for
  -- 'Right to Left' (HORIZONTAL), the right for 'Left to Right', the TOP for 'Bottom to Top' (VERTICAL), the bottom for
  -- 'Top to Bottom'. A vertical StatusBar fills from the bottom unless reversed (unlike a Progress Texture, TEX_FILL).
  s.bar:SetReverseFill(o == "HORIZONTAL_INVERSE" or o == "VERTICAL")
  pcall(s.bar.SetRotatesTexture, s.bar, vertical)
  pcall(s.barBg.SetRotation, s.barBg, 0)
  -- WA drains the bar as the aura runs out unless 'Inverse'
  local dirs = Enum and Enum.StatusBarTimerDirection
  local dir = dirs and (data.inverse and dirs.ElapsedTime or dirs.RemainingTime)
  if att.barDirection ~= dir then
    local ok = pcall(att.button.SetDurationBar, att.button, s.bar, { direction = dir })
    if ok then att.barDirection = dir end
  end
  s.icon:SetShown(data.icon and true or false)
  if att.region then Engine.SlotIcon(s, att.button, s.icon, data) end      -- not a sorted row's frame (any child's aura)
  if region.icon then s.icon:SetTexCoord(region.icon:GetTexCoord()) end
  local ic = data.icon_color or { 1, 1, 1, 1 }
  s.icon:SetVertexColor(ic[1] or 1, ic[2] or 1, ic[3] or 1, ic[4] or 1)
  pcall(s.icon.SetDesaturation, s.icon, data.desaturate and 1 or 0)
  MirrorTexts(att, region, data, true, plan)
  Engine.HidePlainSubs(att, region); Engine.DrawPlainSubs(att, region, data, s.texts, "plain")   -- with the aura
  ApplyFoundGlow(att, region, data, plan)
  -- WA's border in the bar's aura button, with the aura (Engine.BarOwnBorder), and WA's own hidden then: also for a
  -- look (data: the look's, base: the display's own) and a sorted row's frame (the first child's)
  local own = Engine.BarOwnBorder(data, plan)
  Engine.StyleBarBorders(att, region, data, own and Engine.BarBorderSpecs(data) or nil)
  local base = region.id and WA.GetData(region.id) or data
  if (base == data and own) or (base ~= data and Engine.BarOwnBorder(base, plan)) then
    Engine.HideBarBorders(att, region, base)
  end
  pcall(att.button.EnableMouseMotion, att.button, data.useTooltip and true or false)
end

-- Progress Textures. Straight ones: the slot button carries an invisible StatusBar the engine fills like a
-- Progress Bar's, and a clipping frame anchored to that bar's fill texture, so the clip grows and shrinks
-- with the aura's time left (geometry driven by a value we cannot read, like the Missing clip). Inside
-- the clip sits a copy of WA's foreground at full progress, with WA's own texture coordinates (crop,
-- rotation, mirror), so the clip reveals it the way WA's vertex offsets do; 'Compress' squeezes the copy
-- into the fill instead. Full circles: the game's cooldown swipe on the same button, drawn with the
-- display's texture. Its edge only ever moves clockwise, so it draws 'Anticlockwise' (and 'Clockwise' +
-- 'Inverse'); the other two, and part circles, are arc pieces revealed by the same bar (Engine.StyleArc).
-- The background is drawn whole. WA's own textures are hidden while the display is engine-driven (SetTexVisuals).
local TEX_FILL = { HORIZONTAL = { "HORIZONTAL", false }, HORIZONTAL_INVERSE = { "HORIZONTAL", true },
                   VERTICAL = { "VERTICAL", false }, VERTICAL_INVERSE = { "VERTICAL", true } }

-- WA's own Progress Texture textures are hidden by alpha, not by their Shown state: WA shows and hides them
-- itself (orientation, its progress and secret-progress paths). But SetVertexColor sets the alpha too, and WA
-- recolours them (Color, ColorAnim, SetBackgroundColor) on colour conditions and whenever one of its
-- animations starts, loops or ends, which showed them again without the aura. So each texture gets a
-- SetVertexColor hook once, which puts the alpha back to 0 while the engine holds the texture and keeps the
-- alpha WA asked for; handing a texture back restores that alpha, not 1 (a background is see-through). WA also
-- makes overlay textures later, without a layout pass: those are held as WA makes them (HoldMade, below).
local SetTexVisuals
do
  -- a number the client lets us read (a colour condition on a secret boolean hands WA secret colours in combat)
  local function Plain(v)
    return type(v) == "number" and not (issecretvalue and issecretvalue(v))
  end

  -- the engine's own fields on WA's textures (read raw: they are the engine's, never inherited)
  local function OnVertexColor(tex, r, g, b, a)
    if rawget(tex, "eaEngineHidden") then
      tex:SetAlpha(0)                                  -- first: nothing below may keep it shown
      if type(a) == "nil" then tex.eaEngineAlpha = 1 elseif Plain(a) then tex.eaEngineAlpha = a end
    end
  end

  local function Hold(tex, shown)
    if type(tex) ~= "table" or not tex.SetAlpha then return end
    if shown then
      if rawget(tex, "eaEngineHidden") then
        tex.eaEngineHidden = nil
        local a = rawget(tex, "eaEngineAlpha")
        tex:SetAlpha(Plain(a) and a or 1)
      end
      return
    end
    if not rawget(tex, "eaEngineHooked") and tex.SetVertexColor then
      tex.eaEngineHooked = true
      hooksecurefunc(tex, "SetVertexColor", function(...) pcall(OnVertexColor, ...) end)
    end
    if not rawget(tex, "eaEngineHidden") then
      local a = tex.GetAlpha and tex:GetAlpha()
      tex.eaEngineAlpha = Plain(a) and a or 1
      tex.eaEngineHidden = true
    end
    tex:SetAlpha(0)
  end

  function SetTexVisuals(region, shown)
    for _, lin in ipairs({ region.foreground, region.background }) do
      if lin then Hold(lin.texture, shown) end
    end
    for _, lin in ipairs(region.extraTextures or {}) do Hold(lin.texture, shown) end
    for _, spin in ipairs({ region.foregroundSpinner, region.backgroundSpinner }) do
      for _, tex in ipairs(spin and spin.textures or {}) do Hold(tex, shown) end
    end
    for _, spin in ipairs(region.extraSpinners or {}) do
      for _, tex in ipairs(spin.textures or {}) do Hold(tex, shown) end
    end
    -- upstream's own secret-progress drawing (f23a183): when a gate trigger before the Aura trigger has
    -- secret progress (Power, Health, a cooldown in combat), WA would draw its fill there too. A frame:
    -- WA never sets its alpha.
    local stf = region.secretTextureFrame
    if type(stf) == "table" and stf.SetAlpha then stf:SetAlpha(shown and 1 or 0) end
  end

  -- WA makes a display's overlay textures when it first needs them (a gate's state that brings more overlays,
  -- its progress readable again after a fight, an Orientation condition), with no layout pass after: a texture
  -- made for an engine-driven Progress Texture is held as WA makes it, before WA shows and colours it. Other
  -- callers (sub-elements, the engine's own arc background) pass a frame that is no engine-driven region.
  local function HoldMade(base)
    local create = type(base) == "table" and base.create
    if type(create) ~= "function" then return end
    base.create = function(frame, ...)
      local made = create(frame, ...)
      local att = attachments[frame]
      if att and att.active and att.isTex and type(made) == "table" then
        pcall(Hold, made.texture, false)
        for _, tex in ipairs(made.textures or {}) do pcall(Hold, tex, false) end
      end
      return made
    end
  end
  HoldMade(Private.LinearProgressTextureBase)
  HoldMade(Private.CircularProgressTextureBase)
end

-- the swipe runs the right way round: WA's arc shrinks towards its start when it drains clockwise
function Engine.SwipeMatchesDirection(data)
  return (data.orientation == "ANTICLOCKWISE") == (not data.inverse)
end

local function StyleTexCopy(tex, coord, data, path, desaturate, color, circular)
  local wrap = data.textureWrapMode
  Private.SetTextureOrAtlas(tex, path, wrap, wrap)
  pcall(tex.SetDesaturated, tex, desaturate and true or false)
  pcall(tex.SetBlendMode, tex, data.blendMode or "BLEND")
  pcall(tex.SetRotation, tex, (tonumber(data.auraRotation) or 0) / 180 * math.pi)
  -- WA's texture at full progress: SetFull, then WA's transform (ProgressTexture.lua modify; the
  -- circular base leaves out the centre shift)
  coord:SetFull()
  coord:Transform(1 + (tonumber(data.crop_x) or 0.41), 1 + (tonumber(data.crop_y) or 0.41),
    tonumber(data.rotation) or 0, data.mirror and true or false, false,
    circular and 0 or -1 * (tonumber(data.user_x) or 0), circular and 0 or tonumber(data.user_y) or 0)
  coord:Apply()
  tex:SetVertexColor(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
end

local function StyleSwipe(swipe, data)
  local c = data.foregroundColor or { 1, 1, 1, 1 }
  local path = data.foregroundTexture
  pcall(swipe.SetSwipeTexture, swipe, tonumber(path) or path, c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
  pcall(swipe.SetSwipeColor, swipe, c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
  -- WA's crop: texture coordinates spread 1.4142 / (1 + crop) around the centre
  local hx = 0.7071 / (1 + (tonumber(data.crop_x) or 0.41))
  local hy = 0.7071 / (1 + (tonumber(data.crop_y) or 0.41))
  local lx, rx = 0.5 - hx, 0.5 + hx
  if data.mirror then lx, rx = rx, lx end
  if CreateVector2D then
    pcall(swipe.SetTexCoordRange, swipe, CreateVector2D(lx, 0.5 - hy), CreateVector2D(rx, 0.5 + hy))
  end
  -- the arc starts at the start angle (clockwise from the top); 'Rotation' turns the whole texture
  local rad = ((tonumber(data.auraRotation) or 0) - (tonumber(data.startAngle) or 0)) / 180 * math.pi
  pcall(swipe.SetRotation, swipe, rad)
  -- not reversed, the swipe covers the time left; 'Inverse' draws the time gone
  pcall(swipe.SetReverse, swipe, data.inverse and true or false)
end

-- Circular Progress Textures the swipe cannot draw: part circles (Start / End Angle), and full circles
-- that WA drains the other way round than the swipe. The invisible StatusBar is laid out W px wide with
-- its right end at the button's centre, so its fill edge travels W px over the aura's duration. WA's arc
-- is cut into N pieces, each in its own clipping frame that ends o_j px right of the fill edge: the frame
-- covers the button while the fill is above (j + 0.5) / N and lies left of it below. So the arc grows and
-- shrinks piece by piece, driven by a value we never read, in any direction. Each piece is WA's own wedge
-- (TextureCoords:SetAngle, as its spinner draws them); the background is a WA spinner with the whole arc.
do
  local MAX_PIECES = 144

  -- WA's arc: start and end angle clockwise from the top, end above start, at most 360 apart
  local function Angles(data)
    local s = (tonumber(data.startAngle) or 0) % 360
    local e = (tonumber(data.endAngle) or 360) % 360
    if e <= s then e = e + 360 end
    return s, e
  end

  function Engine.UsesArcPieces(data)
    if not IsCircular(data) then return false end
    local s, e = Angles(data)
    return e - s < 360 or not Engine.SwipeMatchesDirection(data)
  end

  -- pieces small enough that the arc's end moves about 1.5 px per step (WA moves it every frame)
  function Engine.ArcPieces(data)
    local s, e = Angles(data)
    local w, h = tonumber(data.width) or 64, tonumber(data.height) or 64
    local step = math.max(1, math.deg(1.5 / math.max(1, math.max(w, h) / 2)))
    local n = math.max(math.ceil((e - s) / 90), math.min(MAX_PIECES, math.ceil((e - s) / step)))
    return n, (e - s) / n
  end

  local function Piece(att, s, j)
    local p = s.arcPieces[j]
    if p then return p end
    local clip = CreateFrame("Frame", nil, att.button)
    clip:SetClipsChildren(true)
    clip:SetFrameLevel(att.button:GetFrameLevel() + 1)
    local tex = clip:CreateTexture(nil, "ARTWORK")
    tex:SetAllPoints(att.button)
    pcall(tex.SetSnapToPixelGrid, tex, false)
    pcall(tex.SetTexelSnappingBias, tex, 0)
    p = { clip = clip, tex = tex, coord = Private.TextureCoords.create(tex) }
    s.arcPieces[j] = p
    return p
  end

  local function ShowArc(s, n, shown)
    for j, p in ipairs(s.arcPieces or {}) do p.clip:SetAlpha((shown and j <= n) and 1 or 0) end
    for _, tex in ipairs(s.arcBg and s.arcBg.textures or {}) do tex:SetAlpha(shown and 1 or 0) end
  end

  -- pieces on: lays the bar out wide and styles the arc; off: hides it and puts the bar back on the button
  function Engine.StyleArc(att, data, on)
    local s, button = att.shadows, att.button
    if not on then
      if s.arcPieces then ShowArc(s, 0, false) end
      if att.arcW then
        local ok = pcall(function()
          s.bar:ClearAllPoints()
          s.bar:SetAllPoints(button)
        end)
        if ok then att.arcW = nil end
      end
      return
    end
    s.arcPieces = s.arcPieces or {}
    local a1, a2 = Angles(data)
    local span = a2 - a1
    local n = Engine.ArcPieces(data)
    local w, h = tonumber(data.width) or 64, tonumber(data.height) or 64
    -- a piece passes from hidden to shown while the fill edge moves the drawing's width (rotation
    -- included), a quarter of a step at most
    local ext = 1.5 * math.max(w, h)
    local W = math.min(200000, math.max(20000, 4 * n * ext))
    if att.arcW ~= W then
      local ok = pcall(function()
        s.bar:ClearAllPoints()
        s.bar:SetPoint("TOPRIGHT", button, "TOP")
        s.bar:SetPoint("BOTTOMRIGHT", button, "BOTTOM")
        s.bar:SetWidth(W)
      end)
      if ok then att.arcW = W; att.arcH = nil end
    end
    pcall(s.bar.SetOrientation, s.bar, "HORIZONTAL")
    pcall(s.bar.SetReverseFill, s.bar, false)
    local c = data.foregroundColor or { 1, 1, 1, 1 }
    local cropX, cropY = 1 + (tonumber(data.crop_x) or 0.41), 1 + (tonumber(data.crop_y) or 0.41)
    local texRot, mirror = tonumber(data.rotation) or 0, data.mirror and true or false
    local rad = (tonumber(data.auraRotation) or 0) / 180 * math.pi
    local acw = data.orientation == "ANTICLOCKWISE"
    local relay = att.arcH ~= h
    for j = 1, n do
      local p = Piece(att, s, j)
      local lo, hi
      if acw then lo, hi = a2 - span * j / n, a2 - span * (j - 1) / n
      else lo, hi = a1 + span * (j - 1) / n, a1 + span * j / n end
      local tex = p.tex
      Private.SetTextureOrAtlas(tex, data.foregroundTexture, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
      pcall(tex.SetDesaturated, tex, data.desaturateForeground and true or false)
      pcall(tex.SetBlendMode, tex, data.blendMode or "BLEND")
      pcall(tex.SetRotation, tex, rad)
      tex:SetVertexColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
      p.coord:SetAngle(w, h, lo, hi)
      p.coord:Transform(cropX, cropY, texRot, mirror, false)
      p.coord:Apply()
      local o = W * (1 - (j - 0.5) / n)
      if relay or p.o ~= o then
        local ok = pcall(function()
          p.clip:ClearAllPoints()
          p.clip:SetPoint("TOPLEFT", s.bar, "TOPLEFT", 0, h)
          p.clip:SetPoint("BOTTOMRIGHT", s.fill, "BOTTOMRIGHT", o, -h)
        end)
        p.o = ok and o or nil
      end
    end
    att.arcH = h
    -- the background: WA's spinner with the whole arc
    if not s.arcBg then s.arcBg = Private.CircularProgressTextureBase.create(button, "BACKGROUND", 1) end
    Private.CircularProgressTextureBase.modify(s.arcBg, {
      crop_x = cropX, crop_y = cropY, mirror = mirror, texRotation = texRot,
      texture = data.sameTexture and data.foregroundTexture or data.backgroundTexture,
      blendMode = data.blendMode or "BLEND", desaturated = data.desaturateBackground and true or false,
      auraRotation = rad, width = w, height = h, offset = tonumber(data.backgroundOffset) or 2 })
    s.arcBg:SetProgress(a1, a2)
    ShowArc(s, n, true)
    -- coloured after ShowArc: its SetAlpha(1) would overwrite the background colour's alpha (one alpha per texture)
    local bc = data.backgroundColor or { 0.5, 0.5, 0.5, 0.5 }
    s.arcBg:SetColor(bc[1] or 1, bc[2] or 1, bc[3] or 1, bc[4] or 1)
  end
end

local function ApplyTexLook(att, region, data, plan)
  local s = att.shadows
  local circular = IsCircular(data)
  s.texFgCoord = s.texFgCoord or Private.TextureCoords.create(s.texFg)
  s.texBgCoord = s.texBgCoord or Private.TextureCoords.create(s.texBg)
  local fgPath = data.foregroundTexture
  StyleTexCopy(s.texFg, s.texFgCoord, data, fgPath, data.desaturateForeground, data.foregroundColor or { 1, 1, 1, 1 }, circular)
  StyleTexCopy(s.texBg, s.texBgCoord, data, data.sameTexture and fgPath or data.backgroundTexture,
    data.desaturateBackground, data.backgroundColor or { 0.5, 0.5, 0.5, 0.5 }, circular)
  local off = tonumber(data.backgroundOffset) or 2
  if att.texBgOffset ~= off then
    local ok = pcall(function()
      s.texBg:ClearAllPoints()
      s.texBg:SetPoint("BOTTOMLEFT", att.button, "BOTTOMLEFT", -off, -off)
      s.texBg:SetPoint("TOPRIGHT", att.button, "TOPRIGHT", off, off)
    end)
    if ok then att.texBgOffset = off end
  end
  local pieces = Engine.UsesArcPieces(data)
  s.texClip:SetAlpha(circular and 0 or 1)
  s.swipe:SetAlpha((circular and not pieces) and 1 or 0)
  s.texBg:SetShown(not pieces)            -- not by alpha: StyleTexCopy gave it the background colour's own
  Engine.StyleArc(att, data, pieces)
  if circular and not pieces then
    StyleSwipe(s.swipe, data)
  else
    if not circular then
      local compress = data.compress and true or false
      if att.texCompress ~= compress then
        local ok = pcall(function()
          s.texFg:ClearAllPoints()
          s.texFg:SetAllPoints(compress and s.fill or att.button)
        end)
        if ok then att.texCompress = compress end
      end
      local fill = TEX_FILL[data.orientation or "VERTICAL"] or TEX_FILL.VERTICAL
      pcall(s.bar.SetOrientation, s.bar, fill[1])
      pcall(s.bar.SetReverseFill, s.bar, fill[2])
    end
    -- WA drains the texture as the aura runs out unless 'Inverse'
    local dirs = Enum and Enum.StatusBarTimerDirection
    local dir = dirs and (data.inverse and dirs.ElapsedTime or dirs.RemainingTime)
    if att.barDirection ~= dir then
      local ok = pcall(att.button.SetDurationBar, att.button, s.bar, { direction = dir })
      if ok then att.barDirection = dir end
    end
  end
  MirrorTexts(att, region, data, true, plan)
  Engine.HidePlainSubs(att, region); Engine.DrawPlainSubs(att, region, data, s.texts, "plain")   -- with the aura
  ApplyFoundGlow(att, region, data, plan)
  pcall(att.button.EnableMouseMotion, att.button, data.useTooltip and true or false)
end

-- Texture displays: a copy of WA's texture, on the slot button (Found) or in the Missing clip. WA turns
-- and mirrors it with texture coordinates, so the copy takes them from WA's own texture. WA's texture is
-- hidden by its Shown state while the display is engine-driven, never by alpha: SetVertexColor sets the
-- alpha too, and WA recolours the texture (Color, ColorAnim) on colour conditions and whenever one of its
-- animations starts, loops or ends, which showed it again without the aura (PR #1). WA never calls
-- Show / Hide on that texture, so handing it back shows it in WA's own colour and alpha.
local function SetPicVisuals(region, shown)
  local wa = region.texture and region.texture.texture
  if wa and wa.SetShown then wa:SetShown(shown) end
end

local function CopyPictureLook(tex, region, data)
  local wrap = data.textureWrapMode
  Private.SetTextureOrAtlas(tex, data.texture, wrap, wrap)
  local wa = region.texture and region.texture.texture
  if wa and wa.GetTexCoord then tex:SetTexCoord(wa:GetTexCoord()) end
  pcall(tex.SetDesaturated, tex, data.desaturate and true or false)
  pcall(tex.SetBlendMode, tex, data.blendMode or "BLEND")
  local c = data.color or { 1, 1, 1, 1 }
  tex:SetVertexColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
end

local function ApplyPicLook(att, region, data, plan)
  CopyPictureLook(att.shadows.pic, region, data)
  MirrorTexts(att, region, data, true, plan)
  Engine.HidePlainSubs(att, region); Engine.DrawPlainSubs(att, region, data, att.shadows.texts, "plain")   -- with the aura
  ApplyFoundGlow(att, region, data, plan)
  pcall(att.button.EnableMouseMotion, att.button, data.useTooltip and true or false)
end

-- Stop Motion displays: Textures that animate. WA steps through a sheet of frames from a script, and
-- scripts never run inside the engine's aura buttons; the game's own FlipBook animation plays the same
-- sheet (rows, columns, frames, as WA reads them), shown with the button (Found) or in the Missing clip.
-- Loop and Bounce play on their own; Once and Progress need a start (the aura appearing, its time) that
-- an animation inside the button cannot be given. The background is WA's still frame, copied.
-- (functions on Engine: the file's main chunk is close to Lua 5.1's limit of 200 locals)
do
  local P1 = "%.x(%d+)y(%d+)f(%d+)%.[tb][gl][ap]"
  local P2 = "%.x(%d+)y(%d+)f(%d+)w(%d+)h(%d+)W(%d+)H(%d+)%.[tb][gl][ap]"

  -- rows, columns, frame count and (when the sheet does not fill the file) the frame size in pixels
  local function Sheet(tex, frames, rows, columns, fileW, fileH, frameW, frameH)
    if type(tex) ~= "string" and type(tex) ~= "number" then return nil end
    local td = WA.StopMotion and WA.StopMotion.texture_data and WA.StopMotion.texture_data[tex]
    if td then
      if not (td.rows and td.columns) then return nil end           -- numbered files: one texture per frame
      return { count = td.count, rows = td.rows, columns = td.columns, fw = 0, fh = 0 }
    end
    local s = tostring(tex)
    local r, c, f = s:lower():match(P1)
    if r then return { count = tonumber(f), rows = tonumber(r), columns = tonumber(c), fw = 0, fh = 0 } end
    local r2, c2, f2, fw, fh, W, H = s:match(P2)
    if r2 then
      fw, fh, W, H = tonumber(fw), tonumber(fh), tonumber(W), tonumber(H)
      return { count = tonumber(f2), rows = tonumber(r2), columns = tonumber(c2),
               fw = (W > 0 and fw > 0) and fw or 0, fh = (H > 0 and fh > 0) and fh or 0 }
    end
    rows, columns, frames = tonumber(rows), tonumber(columns), tonumber(frames)
    if not (rows and columns and frames and rows > 0 and columns > 0 and frames > 0) then return nil end
    fileW, fileH, frameW, frameH = tonumber(fileW) or 0, tonumber(fileH) or 0, tonumber(frameW) or 0, tonumber(frameH) or 0
    return { count = frames, rows = rows, columns = columns,
             fw = (fileW > 0 and frameW > 0) and frameW or 0, fh = (fileH > 0 and frameH > 0) and frameH or 0 }
  end

  -- What the game can play of a Stop Motion display, or nil + why (plain data).
  function Engine.MotionSheet(data)
    local anim = data.animationType or "loop"
    if anim ~= "loop" and anim ~= "bounce" then
      local names = WA.StopMotion and WA.StopMotion.animation_types or {}
      return nil, T("its 'Animation Mode' is '%s'; only 'Loop' and 'Forward, Reverse Loop' can play while the aura is up"):format(tostring(names[anim] or anim))
    end
    if (tonumber(data.startPercent) or 0) > 0 then
      return nil, T("its 'Animation Start' is above 0, and the game can only play the animation from its first frame")
    end
    local sh = Sheet(data.foregroundTexture, data.customForegroundFrames, data.customForegroundRows,
      data.customForegroundColumns, data.customForegroundFileWidth, data.customForegroundFileHeight,
      data.customForegroundFrameWidth, data.customForegroundFrameHeight)
    if not sh or not sh.count or sh.count < 1 then
      return nil, T("its texture is not a sheet of frames the game can play (numbered texture files, or a custom texture without rows, columns and frames)")
    end
    local last = sh.count - 1
    sh.frames = math.max(1, math.min(sh.count, math.floor((tonumber(data.endPercent) or 1) * last) + 1))
    return sh
  end

  -- WA's own sheet and still background: hidden by their Shown state while engine-driven, never by alpha:
  -- SetVertexColor sets the alpha too, and WA recolours both (Color and ColorAnim on colour conditions and
  -- whenever one of its animations starts, loops or ends; SetBackgroundColor), which showed them again
  -- without the aura. WA never shows or hides the sheet; the background only in modify (Hide Background), so
  -- a handed-back background follows that setting. Modify ends in ApplyFrameLevel, after which Engine.OnLayout
  -- hides an engine-driven one again.
  function Engine.SetMotionVisuals(region, shown)
    local fg = region.foreground and region.foreground.texture
    if fg and fg.SetShown then fg:SetShown(shown) end
    local bg = region.background and region.background.texture
    if bg and bg.SetShown then
      local data = shown and WA.GetData(region.id)
      bg:SetShown(shown and not (data and data.hideBackground))
    end
  end

  -- a still texture and an animated one (a FlipBook on a looping animation group) in parent
  function Engine.NewMotion(parent, anchor)
    local m = {}
    m.bg = parent:CreateTexture(nil, "BACKGROUND")
    m.bg:SetAllPoints(anchor)
    m.fg = parent:CreateTexture(nil, "ARTWORK")
    m.fg:SetAllPoints(anchor)
    for _, t in ipairs({ m.bg, m.fg }) do
      pcall(t.SetSnapToPixelGrid, t, false)
      pcall(t.SetTexelSnappingBias, t, 0)
    end
    m.ag = m.fg:CreateAnimationGroup()
    m.flip = m.ag:CreateAnimation("FlipBook")
    return m
  end

  local function SetSheetTexture(tex, path)
    if type(path) == "string" and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(path) then
      tex:SetAtlas(path)
    else
      tex:SetTexture(path)
      tex:SetTexCoord(0, 1, 0, 1)
    end
  end

  -- styles m like the WA region: the animated sheet with WA's colour, desaturation and blend mode, and
  -- WA's still background frame (texture and coordinates taken from WA's own background)
  function Engine.StyleMotion(m, region, data)
    local sh = Engine.MotionSheet(data)
    if not sh then return false end
    m.ag:Stop()
    SetSheetTexture(m.fg, data.foregroundTexture)
    local c = data.foregroundColor or { 1, 1, 1, 1 }
    m.fg:SetVertexColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
    pcall(m.fg.SetDesaturated, m.fg, data.desaturateForeground and true or false)
    pcall(m.fg.SetBlendMode, m.fg, data.blendMode or "BLEND")
    m.flip:SetFlipBookRows(sh.rows)
    m.flip:SetFlipBookColumns(sh.columns)
    m.flip:SetFlipBookFrames(sh.frames)
    m.flip:SetFlipBookFrameWidth(sh.fw)
    m.flip:SetFlipBookFrameHeight(sh.fh)
    local rate = tonumber(data.frameRate) or 15
    if rate <= 0 then rate = 15 end
    m.flip:SetDuration(sh.frames / rate)
    m.ag:SetLooping(data.animationType == "bounce" and "BOUNCE" or "REPEAT")
    local wbg = region.background and region.background.texture
    if wbg and not data.hideBackground then
      local atlas = wbg.GetAtlas and wbg:GetAtlas()
      if atlas and atlas ~= "" then m.bg:SetAtlas(atlas) else m.bg:SetTexture(wbg:GetTexture()) end
      m.bg:SetTexCoord(wbg:GetTexCoord())
      local b = data.backgroundColor or { 0.5, 0.5, 0.5, 0.5 }
      m.bg:SetVertexColor(b[1] or 1, b[2] or 1, b[3] or 1, b[4] or 1)
      pcall(m.bg.SetDesaturated, m.bg, data.desaturateBackground and true or false)
      pcall(m.bg.SetBlendMode, m.bg, data.blendMode or "BLEND")
      m.bg:Show()
    else
      m.bg:Hide()
    end
    m.ag:Play(data.inverse and true or false)
    return true
  end
end

-- Model displays: WA shows a pooled PlayerModel on the region (PreShow) and releases it on hide. While
-- engine-driven, WA's model and border are hidden and our own PlayerModel is set up the same way (file or
-- display ID, position or transform, rotation, zoom, animation, alpha): on the slot button (Found) or in
-- the Missing clip. A unit's model is left to WA: it follows its unit through events, and scripts never
-- run inside the engine's buttons.
do
  function Engine.ModelSheet(data)
    if data.modelIsUnit then
      return nil, T("it shows a unit's model, which follows the unit through events, and scripts cannot run inside the engine's frame; pick a model file or display ID")
    end
    if not tonumber(data.model_fileId) then
      return nil, T("its model is not a file or display ID number")
    end
    return true
  end

  -- WA's own model and border: hidden while engine-driven (Show / Hide; WA sets the model's alpha itself)
  function Engine.SetModelVisuals(region, shown)
    if region.model and region.model.SetShown then region.model:SetShown(shown) end
    if region.border and region.border.SetShown then
      local data = shown and WA.GetData(region.id)
      region.border:SetShown(shown and data and data.border and true or false)
    end
  end

  function Engine.NewModel(parent)
    local m = CreateFrame("PlayerModel", nil, parent)
    pcall(m.SetKeepModelOnHide, m, true)
    return m
  end

  -- as Model.lua's ConfigureModel, for a model file or display ID
  function Engine.StyleModel(m, data)
    WA.SetModel(m, nil, data.model_fileId, false, data.modelDisplayInfo)
    pcall(m.SetPortraitZoom, m, data.portraitZoom and 1 or 0)
    pcall(m.ClearTransform, m)
    local rad = math.rad
    if data.api then
      pcall(m.MakeCurrentCameraCustom, m)
      pcall(Private.ModelSetTransformFixed, m, (tonumber(data.model_st_tx) or 0) / 1000, (tonumber(data.model_st_ty) or 0) / 1000,
        (tonumber(data.model_st_tz) or 0) / 1000, rad(tonumber(data.model_st_rx) or 0), rad(tonumber(data.model_st_ry) or 0),
        rad(tonumber(data.model_st_rz) or 0), (tonumber(data.model_st_us) or 40) / 1000)
    else
      pcall(m.SetPosition, m, tonumber(data.model_z) or 0, tonumber(data.model_x) or 0, tonumber(data.model_y) or 0)
      pcall(m.SetFacing, m, rad(tonumber(data.rotation) or 0))
    end
    pcall(m.SetAnimation, m, data.advance and (tonumber(data.sequence) or 1) or 0)
    m:SetAlpha(type(data.alpha) == "number" and data.alpha or 1)
    m:Show()
  end
end

-- Text displays: WA's text is hidden (by its Shown state, see SetTextVisuals) and drawn
-- again on the slot button (Found) or in the Missing clip, in WA's font, size, outline, shadow, justify
-- and width. Plain text is copied as WA shows it (raid markers included); %p / %s / %n are the engine's
-- own duration text, stack count and spell name.
-- (a do-block: the file's main chunk is close to Lua 5.1's limit of 200 locals)
local SetTextVisuals, ApplyTextLook, StyleUnderlayText, PlainText, FitTextHost
do
  -- Hidden by its Shown state, never by alpha: on a FontString, SetTextColor sets the alpha too, and WA
  -- recolours its text whenever an animation starts (ColorAnim), which made the text show again (seen in
  -- game 2026-10-02 with /fdtext mark). WA never calls Show / Hide on a Text display's text.
  function SetTextVisuals(region, shown)
    if region.text and region.text.SetShown then region.text:SetShown(shown) end
  end

  local function TextFont(region)
    local font, size, flags = region.text:GetFont()
    -- SLUG (vector) text ignores the Missing clip (seen in game 2026-10-01: an OUTLINE|SLUG text stayed
    -- visible while the aura was up); the copy is drawn as a normal font, like the icons' texts
    flags = tostring(flags or ""):gsub("[|,]?%s*SLUG", ""):gsub("^[|,]%s*", "")
    return font, size, flags
  end

  local function StyleTextLike(fs, region, data, anchor, isEngineText)
    local font, size, flags = TextFont(region)
    if font then fs:SetFont(font, size, flags) end
    if not isEngineText then
      local c = data.color or { 1, 1, 1, 1 }
      fs:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
    end
    if data.shadowColor then fs:SetShadowColor(unpack(data.shadowColor)) end
    local slug = data.outline == "OUTLINE|SLUG" or data.outline == "THICKOUTLINE|SLUG"
    fs:SetShadowOffset(slug and 0 or (data.shadowXOffset or 1), slug and 0 or (data.shadowYOffset or -1))
    local justify = data.justify or "LEFT"
    fs:SetJustifyH(justify)
    if data.automaticWidth == "Fixed" then
      fs:SetWidth(tonumber(data.fixedWidth) or 200)
      fs:SetWordWrap(data.wordWrap == "WordWrap")
    else
      fs:SetWidth(0)
      fs:SetWordWrap(true)
    end
    fs:ClearAllPoints()
    fs:SetPoint(justify, anchor, justify)
  end

  -- WA's own text as shown, for plain text (no state in it, so readable)
  function PlainText(region, data)
    local ok, t = pcall(region.text.GetText, region.text)
    if ok and type(t) == "string" and not issecretvalue(t) and t ~= "" then return t end
    return tostring(data.displayText or "")
  end

  local function ConstantColorCurve(c)
    local cc = C_CurveUtil.CreateColorCurve()
    cc:SetType(Enum.LuaCurveType.Step)
    cc:AddPoint(0, CreateColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1))
    return cc
  end

  -- %n / %i of the one spell a display tracks: its name and icon (plain data, safe time), as WA writes them: Name(s)
  -- keeps a typed or shift-clicked spell as its ID, which WA shows by the spell's name (BuffTrigger2), and %i is WA's
  -- 12 px icon, cropped as its own (Prototypes.lua dynamic_texts.i)
  local function StaticSymbol(key, tp, plan)
    local sp = tp.single
    local num = sp and sp.name and tonumber(sp.name)
    local id = (sp and sp.id) or num or (plan and plan.firstId)
    if key == "n" then
      if sp and sp.name and not num then return sp.name end
      local ok, nm = pcall(C_Spell.GetSpellName, id)
      if ok and type(nm) == "string" and not issecretvalue(nm) then return nm end
      if num then return sp.name end
    elseif key == "i" then
      local ok, tex = pcall(C_Spell.GetSpellTexture, id)
      if ok and tex and not issecretvalue(tex) then return ("|T%s:12:12:0:0:64:64:4:60:4:60|t"):format(tostring(tex)) end
    end
    return ""
  end

  -- WA's String format of a sub-text's %n (Abbreviate, Pad: Types.lua format_types.string) on the static name; sym: the
  -- placeholder as written ("n", "1.n")
  function Engine.NameFormat(sub, sym, name)
    local base = "text_text_format_" .. tostring(sym)
    if type(sub) ~= "table" or sub[base .. "_format"] ~= "string" then return name end
    if sub[base .. "_abbreviate"] and WA.WA_Utf8Sub then name = WA.WA_Utf8Sub(name, tonumber(sub[base .. "_abbreviate_max"]) or 8) end
    if sub[base .. "_pad"] and WA.PadString then
      name = WA.PadString(name, sub[base .. "_pad_mode"] or "left", tonumber(sub[base .. "_pad_max"]) or 8)
    end
    return name
  end

  -- The display text with its static parts filled in (raid markers like WA); dyn(key) supplies the rest. sub: a sub-text's
  -- settings, for its %n format (Engine.NameFormat).
  local function TextWith(tp, plan, dyn, sub)
    local out = {}
    for _, part in ipairs(tp.parts) do
      if part.lit then
        out[#out + 1] = WA.ReplaceRaidMarkerSymbols and WA.ReplaceRaidMarkerSymbols(part.lit) or part.lit
      elseif part.key == "n" or part.key == "i" then
        local v = StaticSymbol(part.key, tp, plan)
        if sub and part.key == "n" then v = Engine.NameFormat(sub, part.sym or "n", v) end
        out[#out + 1] = v
      else
        out[#out + 1] = dyn(part.key, part)
      end
    end
    return table.concat(out)
  end

  -- WA's own time format of a text's %p / %t (its 'Format: Time Format' options: Built-In, Old or Modern
  -- Blizzard, more digits below a threshold) as a number formatter the game applies to the time it writes,
  -- in combat too; nil when the text does not ask for one (then the game's own aura format: "4 s").
  -- opts: the table holding the options; prefix: "text_text_format_" (sub-texts) or "displayText_format_"
  -- (Text displays); sym: the placeholder as written ("p", "1.p", "t").
  local timeFormatters = {}
  function Engine.TimeFormatter(opts, prefix, sym)
    if type(opts) ~= "table" or not sym then return nil end
    local base = prefix .. sym
    if opts[base .. "_format"] ~= "timed" then return nil end
    if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then return nil end
    local kind = tonumber(opts[base .. "_time_format"]) or 0
    local precision = math.max(1, math.min(3, math.floor(tonumber(opts[base .. "_time_precision"]) or 1)))
    local threshold = tonumber(opts[base .. "_time_dynamic_threshold"]) or 60
    if threshold >= 60 then threshold = 59.999 elseif threshold < 0 then threshold = 0 end
    local key = ("%d|%d|%s"):format(kind, precision, tostring(threshold))
    if timeFormatters[key] ~= nil then return timeFormatters[key] or nil end
    timeFormatters[key] = false
    local f
    if (kind == 1 or kind == 2) and Private.GetTimeFormatter then
      local ok, g = pcall(Private.GetTimeFormatter, kind, precision, threshold)   -- upstream's, as WA draws it
      if ok then f = g end
    else
      -- Built-In: whole seconds rounded up (as WA counts), m:ss past a minute, more digits below the threshold
      local R = (Enum and Enum.NumericRuleFormatRounding) or {}
      local tiny = 2 ^ -1074
      local bps = { { threshold = 0, format = "" } }
      if threshold > 0 then
        bps[#bps + 1] = { threshold = tiny, format = "%." .. precision .. "f" }
        bps[#bps + 1] = { threshold = threshold, step = 1, rounding = R.Up or 1, format = "%d" }
      else
        bps[#bps + 1] = { threshold = tiny, step = 1, rounding = R.Up or 1, format = "%d" }
      end
      bps[#bps + 1] = { threshold = 60.001, step = 1, rounding = R.Up or 1, format = "%d:%02d",
                        components = { { div = 60, step = 1, rounding = R.Down or 2 },
                                       { mod = 60, step = 1, rounding = R.Down or 2 } } }
      local ok, g = pcall(C_StringUtil.CreateNumericRuleFormatter)
      if ok and g and pcall(g.SetBreakpoints, g, bps) then f = g end
    end
    timeFormatters[key] = f or false
    return f
  end

  -- The time format options of a text, as a key (a binding is renewed when they change)
  function Engine.TimeFormatKey(opts, prefix)
    local t = {}
    for k, v in pairs(type(opts) == "table" and opts or {}) do
      if type(k) == "string" and k:sub(1, #prefix) == prefix
         and (k:find("_time_", 1, true) or k:sub(-7) == "_format") then
        t[#t + 1] = k .. "=" .. tostring(v)
      end
    end
    table.sort(t)
    return table.concat(t, ";")
  end

  local function HasSymbols(tp)
    for _, part in ipairs(tp.parts) do if part.sym then return true end end
    return false
  end

  -- Time inside other words: Blizzard's own aura duration format (Blizzard_AuraContainerShared.lua), so a
  -- "Corruption: %p" text counts like a lone "%p" one: whole seconds up to 90 s, then minutes, hours, days.
  local auraDurationFormatter
  local function AuraDurationFormatter()
    if auraDurationFormatter ~= nil then return auraDurationFormatter or nil end
    auraDurationFormatter = false
    if not (C_StringUtil and C_StringUtil.CreateSecondsFormatter) then return nil end
    local ok, f = pcall(C_StringUtil.CreateSecondsFormatter)
    if not ok or not f then return nil end
    local E = Enum or {}
    local I = E.SecondsFormatterInterval or {}
    pcall(f.SetDefaultAbbreviation, f, E.SecondsFormatterAbbreviation and E.SecondsFormatterAbbreviation.OneLetter or 2)
    pcall(f.SetRounding, f, E.SecondsFormatterRounding and E.SecondsFormatterRounding.Truncate or 1)
    pcall(f.SetCanRoundUpLastUnit, f, true)
    if I.Seconds then pcall(f.SetMinInterval, f, I.Seconds) end
    if I.Seconds and I.Minutes and C_CurveUtil and C_CurveUtil.CreateCurve then
      local okC, curve = pcall(C_CurveUtil.CreateCurve)
      if okC and curve then
        curve:SetType(Enum.LuaCurveType.Step)
        curve:AddPoint(0, I.Seconds)
        curve:AddPoint(1 + 1.5 * 60, I.Minutes)
        if I.Hours then curve:AddPoint(1 + 1.5 * 3600, I.Hours) end
        if I.Days then curve:AddPoint(1 + 1.5 * 86400, I.Days) end
        pcall(f.SetMaxIntervalCurve, f, curve)
      end
    end
    pcall(f.SetDesiredUnitCount, f, 1)
    auraDurationFormatter = f
    return f
  end

  -- Stacks inside other words by one rule ("Stacks: %d"; 0 stacks read "Stacks: 0"), where the game formats the two
  -- rules of Engine.PairStackFormatter otherwise: Blizzard formats inside its own aura update, where a bad format
  -- would break the display in combat, so this keeps to one plain %d.
  local stackFormatters = {}
  local function StackFormatter(prefix, suffix)
    local key = prefix .. "\1" .. suffix
    if stackFormatters[key] ~= nil then return stackFormatters[key] or nil end
    stackFormatters[key] = false
    if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then return nil end
    local ok, f = pcall(C_StringUtil.CreateNumericRuleFormatter)
    if not ok or not f then return nil end
    local function esc(x) return (x:gsub("%%", "%%%%")) end
    local R = (Enum and Enum.NumericRuleFormatRounding) or {}
    local okB = pcall(f.SetBreakpoints, f, {
      { threshold = 0, step = 1, rounding = R.Down or 2, format = esc(prefix) .. "%d" .. esc(suffix) },
    })
    if okB then stackFormatters[key] = f end
    return stackFormatters[key] or nil
  end

  -- The stacks of a text with other words, as WA writes %s: nothing at 0 stacks (the words stay), the
  -- number from 1 up. Two rules, the first without a number (allowed: "at most one" %d; probe /fdpair
  -- 2026-10-10 read " ()", " (1)", " (3)", also in combat). Tried once here on plain numbers, out of
  -- combat; when the game formats them otherwise, StackFormatter's one rule (0 stacks read 0).
  -- Engine.pairRuleOK[words]: each try's verdict, for the status line (Engine.PairRuleOK).
  local pairFormatters = {}
  Engine.pairRuleOK = {}
  function Engine.PairStackFormatter(prefix, suffix)
    local key = prefix .. "\1" .. suffix
    if pairFormatters[key] ~= nil then return pairFormatters[key] or StackFormatter(prefix, suffix) end
    pairFormatters[key] = false
    if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then return nil end
    local ok, f = pcall(C_StringUtil.CreateNumericRuleFormatter)
    if not ok or not f then return nil end
    local function esc(x) return (x:gsub("%%", "%%%%")) end
    local R = (Enum and Enum.NumericRuleFormatRounding) or {}
    local okB = pcall(f.SetBreakpoints, f, {
      { threshold = 0, step = 1, rounding = R.Down or 2, format = esc(prefix .. suffix) },
      { threshold = 1, step = 1, rounding = R.Down or 2, format = esc(prefix) .. "%d" .. esc(suffix) },
    })
    local function reads(n, want)
      local okF, out = pcall(f.FormatNumber, f, n)
      return okF and type(out) == "string" and not issecretvalue(out) and out == want
    end
    if okB and reads(0, prefix .. suffix) and reads(2, prefix .. "2" .. suffix) then
      pairFormatters[key], Engine.pairRuleOK[key] = f, true
      return f
    end
    Engine.pairRuleOK[key] = false
    return StackFormatter(prefix, suffix)
  end

  -- The stacks' words before and after the number, in a text with time and stacks or one with the stacks and other
  -- words (plain data, any time). sub: a sub-text's settings, for its %n format (Engine.NameFormat).
  function Engine.PairWords(tp, plan, sub)
    local whole = TextWith({ parts = tp.cParts or tp.parts, single = tp.single }, plan, function() return "\1" end, sub)
    local at = whole:find("\1", 1, true)
    return whole:sub(1, at - 1), whole:sub(at + 1)
  end

  -- Whether the stacks' two rules of that text read right: true, false (one rule: 0 stacks read 0), nil
  -- while not tried (the look is not applied yet).
  function Engine.PairRuleOK(tp, plan, sub)
    local prefix, suffix = Engine.PairWords(tp, plan, sub)
    return Engine.pairRuleOK[prefix .. "\1" .. suffix]
  end

  -- The duration text's options for parts of a text (dtp: { parts, single }); bare: the time alone, in the
  -- game's own format. Its colour is the engine's: a constant colour curve carries WA's.
  -- fmtOf(sym): WA's time format of that placeholder (Engine.TimeFormatter) or nil for the game's own;
  -- bareSym: the placeholder of a bare time ("p", "1.p"), which then takes its format too.
  local function DurationOptions(dtp, bare, plan, c, fmtOf, bareSym)
    local P = (Enum and Enum.DurationTextBindingProperty) or {}
    local opts = {}
    if C_CurveUtil and CreateColor then
      opts.textColor = { curve = ConstantColorCurve(c), property = P.RemainingDuration or 0 }
    end
    if not bare then
      local fmt, comps, all = AuraDurationFormatter(), {}, true
      local formatString = TextWith(dtp, plan, function(key, part)
        local f = (fmtOf and fmtOf(part and part.sym or key)) or fmt
        if not f then all = false end
        comps[#comps + 1] = { property = key == "t" and (P.TotalDuration or 4) or (P.RemainingDuration or 0), formatter = f }
        return "{}"
      end)
      if all then opts.textFormat = { formatString = formatString, components = comps } end
    elseif fmtOf and bareSym then
      local f = fmtOf(bareSym)
      if f then
        opts.textFormat = { formatString = "{}", components = { { property = P.RemainingDuration or 0, formatter = f } } }
      end
    end
    return opts
  end

  -- Time and stacks in one text (TextPlan kind "pair"): the duration text gets the time and the words on its
  -- side, the stack count the rest, in colour c. Returns the stacks' words before and after the number.
  function Engine.BindPair(att, dur, count, tp, plan, c, fmtOf)
    local durParts = tp.durParts
    local bare = #durParts == 1 and durParts[1].key == "p"
    pcall(att.button.SetDurationText, att.button, dur,
      DurationOptions({ parts = durParts, single = tp.single }, bare, plan, c, fmtOf, bare and durParts[1].sym or nil))
    local prefix, suffix = Engine.PairWords(tp, plan)
    local f = Engine.PairStackFormatter(prefix, suffix)
    pcall(att.button.SetApplicationCount, att.button, count, f and { formatter = f } or nil)
    count:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
    return prefix, suffix
  end

  -- A sub-text back to a lone %p / %s (or none) after time and stacks: the duration text keeps the colour
  -- the pair's curve wrote, so it gets a white one (as BuildSlot's plain binding draws it), the stack count
  -- its plain binding. Once: att.durBind / att.countBind say what they are bound to. The bindings of a text of
  -- its own stay ("lone|..." Engine.BindLoneDuration's, "words|..." Engine.BindLoneCount's).
  function Engine.UnbindPair(att)
    if not (att.button and (att.durBind or att.countBind)) then return end
    local s = att.shadows
    local lone = type(att.durBind) == "string" and att.durBind:find("^lone|") ~= nil
    if att.durBind and not lone then
      pcall(att.button.SetDurationText, att.button, s.duration, DurationOptions(nil, true, nil, { 1, 1, 1, 1 }))
    end
    if att.countBind and not tostring(att.countBind):find("^words|") then
      pcall(att.button.SetApplicationCount, att.button, s.count, nil)
      att.countBind = nil
    end
    if not lone then att.durBind = nil end
    if att.pairWords then                            -- their chain is one line each (Engine.PlaceChain)
      for _, fs in ipairs({ s.duration, s.count }) do fs:SetWordWrap(true) end
      att.pairWords = nil
    end
  end

  -- A lone %s shows 1 at one stack, as in WA; false: the game's plain count, which starts at 2. An aura that does not
  -- stack counts 0, so its text stays empty either way; one with charges counts its charges.
  Engine.ONE_STACK = true

  -- The formatter of a stack count with these words around it (Engine.PairStackFormatter), without any the same two rules:
  -- nothing at 0 stacks, the number from 1 up. Nil for the game's plain count (Engine.ONE_STACK off, or a game that reads
  -- the two rules otherwise: one rule would write 0 on every aura that does not stack).
  function Engine.CountFormatter(prefix, suffix)
    if prefix .. suffix ~= "" then return Engine.PairStackFormatter(prefix, suffix) end
    local f = Engine.ONE_STACK and Engine.PairStackFormatter("", "")
    return f and Engine.pairRuleOK["\1"] and f or nil
  end

  -- The stacks of a sub-text without the time, on the stack count fs of o (what holds the button: an attachment, a
  -- look of conditions, a member's copy, a sorted row's frame, an animation's copy), alone ("%s", "%1.s") or with words
  -- around them ("x%s", "%s stacks": tp, its TextPlan), as WA writes them (Engine.CountFormatter). Bound once per button
  -- and words (o.countBind "words|..."). False when the game takes no such words (Engine.countRefused, for the status
  -- line): the text is left to WA then; a lone one keeps the plain count its button was made with. Safe time, or a
  -- frame's initializeFrame.
  Engine.countRefused = {}
  function Engine.BindLoneCount(o, fs, sub, tp, plan)
    local prefix, suffix = "", ""
    if tp and not tp.pure then prefix, suffix = Engine.PairWords(tp, plan, sub) end
    local key = table.concat({ "words", tostring(o.button), prefix, suffix }, "|")
    if o.countBind == key then return true end
    local f = Engine.CountFormatter(prefix, suffix)
    local ok = f ~= nil and pcall(o.button.SetApplicationCount, o.button, fs, { formatter = f })
    if ok then o.countBind = key end
    if prefix .. suffix == "" then
      if not ok and o.countBind then                 -- back to the plain count
        pcall(o.button.SetApplicationCount, o.button, fs, nil)
        o.countBind = nil
      end
      return true
    end
    Engine.countRefused[prefix .. "\1" .. suffix] = not ok or nil
    return ok
  end

  -- whether the game took the words of such a text (plain data: what Engine.BindLoneCount met)
  function Engine.WordsRefused(tp, plan, sub)
    local prefix, suffix = Engine.PairWords(tp, plan, sub)
    return Engine.countRefused[prefix .. "\1" .. suffix] or false
  end

  -- a text whose words name the spell (%n) or show its icon (%i), on a sorted row's frame whose auras are of several
  -- spells: every frame takes the first child's words, so it is not drawn (as its static texts, Engine.DrawPlainSubs)
  function Engine.WordsOff(o, tp, sub)
    if not (tp and not tp.pure and (o.noSpellTexts or o.noIconTexts)) then return false end
    local keys = Engine.TextKeys(sub.text_text)
    return ((keys.n and o.noSpellTexts) or (keys.i and o.noIconTexts)) and true or false
  end

  -- A lone %p in its sub-text's colour (BuildSlot's plain binding draws it white), or with the colour curve
  -- of its conditions on the time left (spec: plan.durColor), which the game evaluates on the time left.
  -- tp: the sub-text's TextPlan when it is not a bare %p ("%1.p", "%t", "Left: %p"): the game's format
  -- string with its words. Bound once per colour and text (att.durBind "lone|...").
  function Engine.BindLoneDuration(att, sub, spec, tp, plan)
    if not (att.button and C_CurveUtil and CreateColor) then return end
    local c = sub.text_color or { 1, 1, 1, 1 }
    local bare = not tp or (tp.pure and tp.parts[1] and tp.parts[1].key == "p")
    local bareSym = bare and (tp and tp.parts[1].sym or "p") or nil
    local function fmtOf(sym) return Engine.TimeFormatter(sub, "text_text_format_", sym) end
    local custom = bare and fmtOf(bareSym) ~= nil
    local key = "lone|" .. tostring(att.button) .. "|"
      .. (spec and spec.key or table.concat({ c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1 }, ","))
      .. "|" .. tostring(sub.text_text) .. "|" .. tostring(plan and plan.firstId or "")
      .. "|" .. Engine.TimeFormatKey(sub, "text_text_format_")
    if att.durBind == key then return end
    -- white on BuildSlot's plain binding (the game's own format) is that already
    local white = (c[1] or 1) == 1 and (c[2] or 1) == 1 and (c[3] or 1) == 1 and (c[4] or 1) == 1
    if not spec and white and bare and not custom and att.durBind == nil then return end
    local opts = DurationOptions(not bare and tp or nil, bare, plan, c, fmtOf, bareSym)
    if spec then
      local P = (Enum and Enum.DurationTextBindingProperty) or {}
      local cc = C_CurveUtil.CreateColorCurve()
      cc:SetType(Enum.LuaCurveType.Step)        -- a point rules from its own x on
      local b, a = spec.below, spec.above
      cc:AddPoint(0, CreateColor(b[1], b[2], b[3], b[4]))
      cc:AddPoint(spec.edge, CreateColor(a[1], a[2], a[3], a[4]))
      opts.textColor = { curve = cc, property = P.RemainingDuration or 0 }
    end
    local ok = pcall(att.button.SetDurationText, att.button, att.shadows.duration, opts)
    att.durBind = ok and key or nil
  end

  -- Where a Text display with time and stacks hangs its two texts: the point of the button that stays put
  -- as WA's text changes width. Auto width: WA sizes the display to its text and pins it by its own
  -- 'Anchor' self point (RegionPrototype SetAnchor), in a Dynamic Group by the group's; only that point's
  -- side counts (the text is one line, centred on the display vertically). Fixed width: the justify.
  function Engine.TextChainPoint(data)
    if data.automaticWidth == "Fixed" then return (tostring(data.justify or "LEFT"):upper()) end
    local gdata = data.parent and WA.GetData(data.parent)
    local ap = (gdata and gdata.regionType == "dynamicgroup") and (gdata.selfPoint or "CENTER") or (data.selfPoint or "BOTTOM")
    ap = tostring(ap):upper()
    return ap:match("LEFT$") or ap:match("RIGHT$") or "CENTER"
  end

  function ApplyTextLook(att, region, data, plan)
    local s = att.shadows
    local tp = TextPlan(data) or { kind = "plain", parts = { { lit = tostring(data.displayText or "") } } }
    local kind = tp.kind
    local fs = ({ plain = s.label, dur = s.duration, count = s.count, name = s.name, pair = s.duration })[kind]
    StyleTextLike(fs, region, data, att.button, kind ~= "plain")
    local c = data.color or { 1, 1, 1, 1 }
    if kind == "plain" then
      fs:SetText(HasSymbols(tp) and TextWith(tp, plan, function() return "" end) or PlainText(region, data))
      fs:Show()
    elseif kind == "pair" then
      -- time and stacks: two texts in WA's look, the second hung on the end of the first
      StyleTextLike(s.count, region, data, att.button, true)
      local prefix, suffix = Engine.BindPair(att, s.duration, s.count, tp, plan, c,
        function(sym) return Engine.TimeFormatter(data, "displayText_format_", sym) end)
      local pt = Engine.TextChainPoint(data)
      local font, size, flags = TextFont(region)
      Engine.PlaceChain(att, region, s.duration, s.count, tp.order == "dc", { pt, att.button, pt, 0, 0 },
                        font, size, flags, prefix, suffix)
    elseif kind == "dur" then
      local bare = tp.pure and tp.parts[1].key == "p"
      pcall(att.button.SetDurationText, att.button, s.duration, DurationOptions(tp, bare, plan, c,
        function(sym) return Engine.TimeFormatter(data, "displayText_format_", sym) end, bare and tp.parts[1].sym or nil))
    elseif kind == "count" then
      local f = Engine.CountFormatter(Engine.PairWords(tp, plan))      -- as a sub-text's (Engine.BindLoneCount)
      pcall(att.button.SetApplicationCount, att.button, s.count, f and { formatter = f } or nil)
      fs:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
    else
      fs:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
    end
    if kind ~= "plain" then s.label:Hide() end
    local pair = kind == "pair"
    if kind == "dur" or pair then s.duration:Show() else s.duration:Hide() end   -- Shown is not secret on it
    s.count:SetAlpha((kind == "count" or pair) and 1 or 0)                        -- Shown IS secret on these two
    s.name:SetAlpha(kind == "name" and 1 or 0)
    MirrorTexts(att, region, data, false)
    ApplyFoundGlow(att, region, data, plan)
    pcall(att.button.EnableMouseMotion, att.button, data.useTooltip and true or false)
  end

  -- a plain text's still copy, hung by its justify point on anchor (the animations' copies, Engine.ApplyStartAnim)
  function Engine.CopyPlainText(fs, region, data, plan, anchor)
    StyleTextLike(fs, region, data, anchor, false)
    local tp = TextPlan(data)
    fs:SetText((tp and HasSymbols(tp)) and TextWith(tp, plan, function() return "" end) or PlainText(region, data))
    fs:Show()
  end

  ---------------------------------------------------------------------------------------- plain sub-texts
  -- A sub-text with no aura value in it (TextPlan kind "plain": words, raid markers, %n / %i of the one tracked
  -- spell; on an icon also a lone %n of the one tracked spell, which icons have no name text of the game for)
  -- stayed on WA's region, which is shown whenever the other triggers allow (the Aura trigger's state is the
  -- engine's constant one), so it showed while the engine drew nothing. It is drawn by the engine now, in the
  -- part that shows the display (the slot button, the Missing clip, a time-left part's own slot, the animations'
  -- copies), so it shows and hides with the display; WA's own is hidden (att.mirrored, as the %p / %s texts).
  -- Left to WA: a rotated text, one a condition WA applies itself changes (Engine.TextLive) or the display's custom
  -- code may write (Engine.CodeTouchesSubs), one placed farther than PLAIN_FAR from the display (past what the clips
  -- reach), in a display drawn by time-left parts one with { } or % (the game's format string) or another escape than
  -- an icon, Show On: Always (WA's icon is always there) and a group trigger's copies. A lone %n of the one tracked
  -- spell on a bar or texture: the Found slot gives the first one to the game's name text (MirrorTexts,
  -- Engine.NameTextIndex) and draws any other as a static text, as the parts without a name text do (the Missing
  -- clip, the animations' copies). The words as WA writes them (SubText.lua
  -- ConfigureTextUpdate, ReplacePlaceHolders): a typed "\n" a line break (first, before the placeholders fill in),
  -- "%%" a %, raid markers as icons. plan: the display's whole plan (default: the one decided). part: "slot" (also
  -- nil: the Found slot, a time-left part's), "clip" (the Missing clip) or "copy" (an animation's copy).
  Engine.PLAIN_FAR = 150
  -- the sub-text a bar's or texture's Found slot gives to the game's name text: the first shown lone '%n' without a
  -- role (MirrorTexts' rule), or nil
  function Engine.NameTextIndex(data)
    local roles = Engine.SubTextRoles(data)
    for i, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
      if type(sub) == "table" and sub.type == "subtext" and not roles[i] and sub.text_visible ~= false
         and Trim(tostring(sub.text_text or "")) == "%n" then
        return i
      end
    end
    return nil
  end
  function Engine.PlainSubText(data, i, sub, plan, part)
    if not (type(sub) == "table" and sub.type == "subtext" and sub.text_visible ~= false) then return nil end
    if (sub.rotateText or "NONE") ~= "NONE" then return nil end
    if math.abs(tonumber(sub.text_anchorXOffset) or 0) > Engine.PLAIN_FAR
       or math.abs(tonumber(sub.text_anchorYOffset) or 0) > Engine.PLAIN_FAR then
      return nil
    end
    local raw = tostring(sub.text_text or "")
    if Trim(raw) == "" then return nil end
    local tp = TextPlan(data, raw)
    local named = tp and tp.kind == "name" and tp.single
                  and (data.regionType == "icon" or (part ~= nil and part ~= "slot") or Engine.NameTextIndex(data) ~= i)
    if not (tp and (tp.kind == "plain" or named)) then return nil end
    local full = plan or (data.uid and decided[data.uid]) or nil
    if Engine.TextLive(data, i, full) or Engine.CodeTouchesSubs(data, full) then return nil end
    local s = TextWith(tp, full, function() return "" end, sub)
    -- a time-left part's icon writes it as a duration text's format string, which reads { } itself (a % is not tried
    -- there, nor a colour code, an atlas or a line break: words and icons, |T...|t, only)
    if full and full.parts and not full.parts.found and #full.parts.remaining > 0
       and tostring(s):gsub("|T.-|t", ""):find("[{}%%\n|]") then
      return nil
    end
    return s
  end

  -- the display's plain sub-texts in a part (data: WA's own or a look's; part: as Engine.PlainSubText's): { i, ri, sub,
  -- live, text }; region.subRegions is data.subRegions without the unknown types (RegionPrototype), walked as
  -- MirrorTexts walks it (ri: the index there)
  function Engine.PlainSubs(region, data, part)
    local out, ri = {}, 0
    for i, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
      if Private.subRegionTypes[sub.type] then
        ri = ri + 1
        local text = Engine.PlainSubText(data, i, sub, nil, part)
        if text then out[#out + 1] = { i = i, ri = ri, sub = sub, live = region.subRegions and region.subRegions[ri], text = text } end
      end
    end
    return out
  end

  -- how far past the display a Missing clip reaches for its plain sub-texts (EnsureGroup): as the stack gates,
  -- STACK_MARGIN-like room (a text more than PLAIN_FAR away stays WA's own); nothing else in the clip hangs outside
  -- the host, so a wide clip draws nothing more
  Engine.PLAIN_REACH = 300
  function Engine.PlainReach(data)
    if type(data) ~= "table" then return 0 end
    for i, sub in ipairs(type(data.subRegions) == "table" and data.subRegions or {}) do
      if Engine.PlainSubText(data, i, sub, nil, "clip") then return Engine.PLAIN_REACH end
    end
    return 0
  end

  -- The tabs' words on a sub-text the game writes (role: Engine.SubTextRoles; tp: its TextPlan), where the player does not
  -- see it as WeakAuras would show it: none on a display shown while its aura is missing, only a lone %p on an icon shown
  -- for the time left; not in a sorted row whose children's spells differ (words with %n or %i); words that go with the
  -- aura. Not one whose time or stacks another text took with the live aura (Engine.SubTextNotes), and no word on a condition
  -- that changes it (Engine.ConditionNotes). plan: the display's whole plan; gp: its Dynamic Group's, when the game packs or
  -- sorts it.
  function Engine.GameTextNotes(data, plan, gp, i, sub, role, tp)
    local out, shown = {}, Engine.TextShown(sub)
    local sorted = gp and gp.sorted
    if plan.mode == "missing" then
      if not tp.pure then                                -- a lone %p or %s is empty then in WeakAuras too
        out[1] = Engine.TextNote(
          T("|cffff9933Note:|r the text '%s' is not drawn: while the aura is missing it has no time and no stacks to write."):format(shown),
          T("a text with the aura's time or stacks is not drawn while the aura is missing (it has none then)"), true)
      end
      return out
    elseif plan.parts and not plan.parts.found then
      local first                                        -- the text its countdown is written in (CountdownSub)
      for k, s in ipairs(data.subRegions) do
        if s.type == "subtext" and s.text_visible ~= false and Trim(s.text_text) == "%p" then first = k; break end
      end
      if i ~= first then
        if tp.pure and tp.kind == "count" then return out end   -- the stack count: in the line's 'Not available'
        out[1] = first and shown == "%p" and Engine.TakenNote(sub, data.subRegions[first], "time")
          or Engine.TextNote(
            T("|cffff9933Note:|r the text '%s' is not drawn: an icon shown for the time left writes the time only in a text that is '%%p' alone, and no stacks."):format(shown),
            T("a text is not drawn: an icon shown for the time left writes the time only in a text that is '%p' alone, and no stacks"), true)
        return out
      end
    elseif role == "time" or role == "stacks" then
      return out
    elseif role == "s" and sorted and Engine.WordsOff({ noSpellTexts = gp.manySpells, noIconTexts = gp.manyIcons }, tp, sub) then
      out[1] = Engine.TextNote(
        T("|cffff9933Note:|r the text '%s' is not drawn in the sorted row: every aura takes the first child's words, and the children's spells differ."):format(shown),
        T("a text with the spell's name or icon is not drawn in the sorted row, as the children's spells differ"), true)
      return out
    elseif not tp.pure and ((plan.mode == "always" and not (plan.sides and not plan.sides.bare[i])) or plan.missingPart or plan.buffed) then
      out[1] = T("|cffff9933Note:|r the text '%s' shows only while the aura is present."):format(shown)
    end
    return out
  end

  -- The tabs' words on the display's other sub-texts: the static ones drawn with the display, the ones the game writes but
  -- not as WeakAuras would show them (Engine.GameTextNotes), and every other text, left to WeakAuras, and why (shown
  -- whenever WeakAuras shows the display). A text with the aura's time or stacks that the engine cannot draw shows its words
  -- only. Not the lone %n a bar's or texture's Found slot gives to the game's name text (Engine.NameTextIndex) where the
  -- display has no Missing part; with one, that %n is drawn only while the aura is present when the Missing part cannot draw
  -- it. Show On: Always: no word on static texts (WA's icon is always there, and so are its texts). In a packed or sorted
  -- Dynamic Group WA's own texts are hidden (Dyn.Note): the ones the engine does not draw are named as hidden there. A
  -- sorted row draws every frame from its first child, by that child's settings (its conditions, its code), and no text with
  -- the spell's name or icon when its children track different spells. Last, WA's other sub-elements (Engine.DECOR), which
  -- WA draws itself. plan: the display's whole plan.
  function Engine.PlainNotes(data, plan)
    local out, drawn = {}, {}
    if not plan then return out end
    local own, ownPlan = data, plan
    local gp = not plan.group and Engine.DynRowPlan(data) or nil
    if gp and gp.sorted and gp.tpl and gp.tpl ~= data.id then
      local td = WA.GetData(gp.tpl)
      local tplan = td and td.uid and decided[td.uid]
      if td and tplan then data, plan = td, tplan end
    end
    local icon = data.regionType == "icon"
    local always = plan.mode == "always"
    local texts = data.regionType ~= "text" and type(data.subRegions) == "table" and data.subRegions or {}
    local nameIdx = not icon and #texts > 0 and Engine.NameTextIndex(data) or nil
    local roles = #texts > 0 and Engine.SubTextRoles(data) or {}
    local live = plan.parts and plan.parts.found or (not plan.parts and plan.mode ~= "missing" and plan) or nil
    if data.regionType == "text" and (TextPlan(data) or {}).oneLine then
      out[1] = T("|cffff9933Note:|r the line break in your text is drawn as a space, as the game writes the time and the stacks side by side.")
    end
    for i, sub in ipairs(texts) do
      local raw = sub.type == "subtext" and sub.text_visible ~= false and Trim(sub.text_text) or ""
      local shown, role, tp, why = Engine.TextShown(sub), roles[i], nil, nil
      if raw ~= "" then tp, why = TextPlan(data, raw) end
      if role == "s" and live and not tp.pure and Engine.WordsRefused(tp, live, sub) then
        role, tp, why = nil, nil, T("the game did not take its words around the stack count")
      elseif not role and tp and tp.kind ~= "plain" and tp.kind ~= "name" then         -- WA's own (Engine.WAText)
        local trs = data.triggers
        tp, why = nil, not Engine.ReadsAuraOnly(data, plan, raw)
            and T("it reads trigger %d ('Dynamic Information'), not the Aura trigger"):format(trs[trs.activeTriggerMode or 0] and trs.activeTriggerMode or 1)
          or Engine.GivenWords(data, i) and T("a condition WeakAuras applies itself changes it") or T("the display's custom code may change it")
      end
      if raw ~= "" and role then
        for _, n in ipairs(Engine.GameTextNotes(own, ownPlan, gp, i, sub, role, tp)) do out[#out + 1] = n end
      elseif raw ~= "" then
        local keys = Engine.TextKeys(raw)
        local lone = tp and tp.kind == "name"
        local row                                         -- the reason is the sorted row's own
        local mute, still, label                          -- WA's own without its values; with ones that never change;
                                                          -- an icon's %n of no one spell
        -- the lone %n the Found slot's name text of the game draws (a bar or texture shown with the aura)
        local nameText = lone and i == nameIdx and plan.mode ~= "missing"
        local far = math.abs(tonumber(sub.text_anchorXOffset) or 0) > Engine.PLAIN_FAR
                    or math.abs(tonumber(sub.text_anchorYOffset) or 0) > Engine.PLAIN_FAR
        if not tp then
          if Engine.ReadsAuraOnly(data, plan, raw) then
            mute = (keys.p or keys.t) and keys.s and T("the time and the stacks") or keys.s and T("the stacks") or T("the time")
            if always and plan.sides and plan.sides.game[i] then why = nil end   -- (with the aura the game writes it: Engine.PlanSides)
          elseif Engine.ReadsAuraOnly(data, plan, raw, true) then
            still = true
          elseif always then
            why = nil                                    -- what WA does have, on WA's icon
          end
        elseif nameText and not (plan.missingPart or plan.buffed) then
          why = nil                                      -- the game's name text, with the aura (the Kept words)
        else
          if lone and not tp.single and icon and (always or not plan.group) then
            label = true
            why = T("on an icon EverAuras draws only the name of one tracked spell")
          elseif always then why = nil                   -- WA's icon is always there, and so are its texts
          elseif plan.group then why = T("a group trigger's copies do not draw it")
          elseif (sub.rotateText or "NONE") ~= "NONE" then why = T("it is rotated")
          elseif Engine.TextLive(data, i, plan) then why = T("a condition WeakAuras applies itself changes it")
          elseif Engine.CodeTouchesSubs(data, plan) then why = T("the display's custom code may change it")
          elseif far then why = T("it is moved more than %d px from its anchor, where the game could cut it off"):format(Engine.PLAIN_FAR)
          elseif lone and not tp.single then
            why = plan.nameless and T("only the name of one tracked spell can be drawn, and the trigger names none")
                  or T("only the name of one tracked spell can be drawn, and the display tracks several")
          elseif not Engine.PlainSubText(data, i, sub, plan, "clip") then
            why = T("on the icon for the time left the game writes only words and icons, no { }, %, colour codes or line breaks")
          elseif gp and gp.sorted and ((gp.manySpells and keys.n) or (gp.manyIcons and keys.i)) then
            why = T("the children's spells differ, and the sorted row draws every aura with the first child's texts")
            row = true
          else
            why = nil
            drawn[#drawn + 1] = "'" .. shown .. "'"
          end
        end
        -- a later child of a sorted row: the first child's settings decide
        if why and not row and data ~= own then
          why = T("the sorted row is drawn from its first child '%s', where %s"):format(tostring(gp.tpl), why)
        end
        why = why and why:gsub("^the text (%a+s) ", "it %1 ")     -- (TextPlan's words, behind the text's name)
        local plainWhy = why and why:gsub("|", "/") or ""
        if why and nameText then
          -- a refresh bar or texture: WA's own is hidden, the name text draws it with the aura, the Missing part cannot
          out[#out + 1] = Engine.TextNote(
            T("|cffff9933Note:|r the text '%s' is drawn only while the aura is present, not while it is absent: %s."):format(shown, why),
            T("a text with the aura's name is not drawn while the aura is missing"), true)
        elseif why and gp then
          out[#out + 1] = Engine.TextNote(
            T("|cffff9933Note:|r the text '%s' is not drawn in this Dynamic Group's row: %s."):format(shown, why),
            T("a text is not drawn in its Dynamic Group's row: %s"):format(plainWhy), true)
        elseif why and mute then
          out[#out + 1] = Engine.TextNote(
            T("|cffff9933Note:|r the text '%s' stays WeakAuras' own, which gets no aura data on a display the game draws, also out of combat, so it shows its words without %s: %s."):format(shown, mute, why),
            T("a text shows its words without %s: %s"):format(mute, plainWhy), true)
        elseif why and still then
          out[#out + 1] = Engine.TextNote(
            T("|cffff9933Note:|r the text '%s' stays WeakAuras' own, which gets no aura data on a display the game draws, also out of combat, so what it reads of the aura is empty or never changes: %s."):format(shown, why),
            T("a text reads what WeakAuras does not get on a display the game draws: %s"):format(plainWhy), true)
        elseif why and label then
          out[#out + 1] = Engine.TextNote(
            (plan.nameless and T("|cffff9933Note:|r the text '%s' does not show the aura's name: the trigger names no spell, and WeakAuras gets no aura data on a display the game draws. On a Progress Bar or a Texture the game writes the name.")
              or T("|cffff9933Note:|r the text '%s' stays WeakAuras' own: it shows whenever WeakAuras shows the display, also without the aura, and reads the same name whichever of its auras is up.")):format(shown),
            T("its text '%n' does not show the name of the aura that is up"), true)
        elseif why then
          out[#out + 1] = T("|cffff9933Note:|r the text '%s' stays WeakAuras' own, so it shows whenever WeakAuras shows the display, also while the game draws nothing there: %s.")
            :format(shown, why)
        end
      end
    end
    if always then return out end
    if #drawn > 0 then
      table.insert(out, 1, (#drawn == 1 and T("The text %s is drawn with the display: it shows only while the display does.")
        or T("The texts %s are drawn with the display: they show only while the display does.")):format(table.concat(drawn, ", ")))
    end
    -- WA's other sub-elements, which WA draws itself on its region, shown whenever WA shows the display: the ones that are
    -- on, or that a condition of WA's own can turn on (a packed display has none; a sorted row's children keep theirs)
    local seen, kinds = {}, {}
    for i, sub in ipairs(type(own.subRegions) == "table" and own.subRegions or {}) do
      local d = type(sub) == "table" and Engine.DECOR[sub.type]
      -- (one that goes by the aura's time has a note of its own: Engine.SettingNotes)
      if d and not seen[d[1]] and not Engine.TimeSub(own, sub, ownPlan)
         and (sub[d[2]] ~= false or Engine.SubPropOn(own, i, d[2], ownPlan)) then
        seen[d[1]] = true
        kinds[#kinds + 1] = T(d[1])
      end
    end
    if #kinds > 0 then
      out[#out + 1] = T("|cffff9933Note:|r WeakAuras draws the display's %s sub-elements itself, so they show whenever WeakAuras shows the display, also while the game draws nothing there.")
        :format(#kinds > 1 and (table.concat(kinds, ", ", 1, #kinds - 1) .. T(" and ") .. kinds[#kinds]) or kinds[1])
    end
    return out
  end
  -- WA's sub-element types the engine leaves to WA: { name, the setting that switches one off }
  Engine.DECOR = { subtexture = { "Texture", "textureVisible" }, submodel = { "Model", "model_visible" },
                   substopmotion = { "Stop Motion", "stopmotionVisible" },
                   subcirculartexture = { "Circular Texture", "circularTextureVisible" },
                   sublineartexture = { "Linear Texture", "linearTextureVisible" }, subtick = { "Tick", "tick_visible" } }

  -- With Auto-Clone on the members' unit frames WeakAuras hides the display itself (Engine.CopyLayout: "frame"), so none of its
  -- own texts and sub-elements is seen there, and the copies draw none of them: each is said not to be drawn, and the rest of
  -- the words are on what the game writes.
  do
    local words = Engine.PlainNotes
    function Engine.PlainNotes(data, plan)
      if not (plan and plan.group and type(data.subRegions) == "table" and Engine.CopyLayout(data, plan) == "frame") then return words(data, plan) end
      local roles, subs, texts, kinds = Engine.SubTextRoles(data), {}, {}, {}
      local nameAt = data.regionType ~= "icon" and plan.mode ~= "missing" and Engine.NameTextIndex(data) or nil
      local function add(list, name) for _, v in ipairs(list) do if v == name then return end end list[#list + 1] = name end
      for i, sub in ipairs(data.subRegions) do
        local d = type(sub) == "table" and Engine.DECOR[sub.type]
        subs[i] = sub
        if d then
          if sub[d[2]] ~= false then add(kinds, T(d[1])) end
          subs[i] = { type = sub.type, [d[2]] = false }
        elseif type(sub) == "table" and sub.type == "subtext" and sub.text_visible ~= false and not roles[i] and i ~= nameAt then
          local shown = Trim(sub.text_text):gsub("|", "||")
          if shown ~= "" then add(texts, "'" .. shown .. "'") end
          subs[i] = { type = sub.type, text_visible = false }
        end
      end
      local out = words(setmetatable({ subRegions = subs, conditions = {} }, { __index = data }), plan)
      local function list(l) return #l < 2 and l[1] or table.concat(l, ", ", 1, #l - 1) .. T(" and ") .. l[#l] end
      local function note(text, short) out[#out + 1] = Engine.TextNote(text, short, true) end
      if #texts > 0 then
        note((#texts == 1 and T("|cffff9933Note:|r the text %s is not drawn: the members' copies draw no static texts, and the display itself does not show in a group by unit frame.")
              or T("|cffff9933Note:|r the texts %s are not drawn: the members' copies draw no static texts, and the display itself does not show in a group by unit frame.")):format(list(texts)),
          T("a static text is not drawn on the members' unit frames"))
      end
      if #kinds > 0 then
        note(T("|cffff9933Note:|r the display's %s sub-elements are not drawn: the members' copies have none, and the display itself does not show in a group by unit frame."):format(list(kinds)),
          T("its %s sub-elements are not drawn on the members' unit frames"):format(list(kinds)))
      end
      return out
    end
  end

  -- WA's own plain sub-texts join o.mirrored (OnLayout hides them, TurnOff gives them back): the ones WA shows, from
  -- the display's own data, so a look that turns one off or on never hands back one that WA had off. Not for a group
  -- trigger's copies (o.copyOf): those draw none, and WA's own stays on the display, as before. part: the one drawn
  -- (Engine.PlainSubText's).
  function Engine.HidePlainSubs(o, region, part)
    if o.copyOf then return end
    local base = region.id and WA.GetData(region.id)
    if not base then return end
    o.mirrored = o.mirrored or {}
    for _, p in ipairs(Engine.PlainSubs(region, base, part)) do
      if p.live then o.mirrored[p.ri] = Engine.SubTag(region, p.i) end
    end
  end

  -- points WA hangs a sub-text by on its own frames, moved onto layer (an animation's copy, which moves on its own; a
  -- member's copy, which stands elsewhere): WA hangs it on its icon or on the icon's inner / outer frame, all on the
  -- display's centre, so the same point of the layer, shifted by half the size difference. WA zooms its region (its own
  -- Start or Main, such as Grow or Pulse: Icon:Scale) and the frames on it with it: their sizes as at rest (one zoomed to
  -- nearly nothing is read as it is). WA sizes the inner / outer frames as the display tells it of a new size, which may be
  -- after this look: told here first.
  function Engine.LayerAnchors(region, pts, layer)
    if region.UpdateInnerOuterSize then pcall(region.UpdateInnerOuterSize) end
    local okW, w, h = pcall(function() return region:GetWidth(), region:GetHeight() end)
    local zx, zy = tonumber(region.scalex) or 1, tonumber(region.scaley) or 1
    if not (zx >= 0.1 and zy >= 0.1) then zx, zy = 1, 1 end
    for _, p in ipairs(pts) do
      local rel = p[2]
      if rel ~= region and okW and type(rel) == "table" and rel.GetWidth then
        local okR, rw, rh = pcall(function() return rel:GetWidth(), rel:GetHeight() end)
        if okR and type(rw) == "number" and type(rh) == "number" and type(w) == "number" and type(h) == "number"
           and not (issecretvalue(rw) or issecretvalue(rh) or issecretvalue(w) or issecretvalue(h)) then
          local rp = tostring(p[3]):upper()
          p[4] = (p[4] or 0) + ((rp:find("RIGHT") and 1) or (rp:find("LEFT") and -1) or 0) * (rw - w) / 2 / zx
          p[5] = (p[5] or 0) + ((rp:find("TOP") and 1) or (rp:find("BOTTOM") and -1) or 0) * (rh - h) / 2 / zy
        end
      end
      p[2] = layer
    end
    return pts
  end

  -- a plain sub-text's width and word wrap, as WA sets its own (SubText.lua modify)
  function Engine.PlainWidth(fs, sub)
    local fixed = sub.text_automaticWidth == "Fixed"
    local wrap = (not fixed) or sub.text_wordWrap == "WordWrap"
    pcall(fs.SetWidth, fs, fixed and (tonumber(sub.text_fixedWidth) or 64) or 0)
    pcall(fs.SetWordWrap, fs, wrap)
    pcall(fs.SetNonSpaceWrap, fs, wrap)
  end

  -- o's copies of the plain sub-texts in parent (key: one set per place, "plain" on the slot button, "uplain" in
  -- the Missing clip), styled as WA styles its own (font, size, outline, colour, shadow, justify, width and word
  -- wrap) and hung where WA hangs it: on WA's frames (o.anchors, so a packed Dynamic Group child moves them onto
  -- its host and a sorted row onto its frames, as the %p / %s texts), or at the same place of layer (the Missing
  -- clip's on the host, an animation's on its copy; never on WA's frames). parent nil (and a group trigger's
  -- copy, Engine.HidePlainSubs): all hidden. Safe time only (or a frame's initializeFrame); created in place
  -- (nothing may be moved into the aura buttons or their clips). The copies are our own texts, never handed to a
  -- button, so Show / Hide / SetAlpha stay ours. One the game refuses is left out (said once), not the look.
  -- o.noSpellTexts / o.noIconTexts: a sorted row's frame or row copy, drawn from the first child for auras of spells
  -- with other names / icons, so no text with the spell's name (%n) / icon (%i); WA's own stays hidden in the row. The part
  -- (Engine.PlainSubText's)
  -- by the place: "uplain" the Missing clip, another on a layer an animation's copy, else the Found slot.
  function Engine.DrawPlainSubs(o, region, data, parent, key, layer)
    if o.copyOf then parent = nil end
    local store = o.shadows or o
    local pool = store[key] or {}
    store[key] = pool
    local used = {}
    local part = (key == "uplain" and "clip") or (layer and "copy") or "slot"
    for _, p in ipairs(parent and Engine.PlainSubs(region, data, part) or {}) do
      local keys = (o.noSpellTexts or o.noIconTexts) and Engine.TextKeys(p.sub.text_text) or {}
      if not ((keys.n and o.noSpellTexts) or (keys.i and o.noIconTexts)) then
        local fs = pool[p.i]
        local ok, err = pcall(function()
          if not fs then fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight"); pool[p.i] = fs end
          StyleShadowText(region, fs, p.sub, true, (not layer) and o or nil, layer)
          Engine.PlainWidth(fs, p.sub)
          fs:SetText("")                                -- as WA: the justify takes only when the text changes
          fs:SetText(p.text)
          fs:SetAlpha(1)
          fs:Show()
        end)
        if ok then
          used[p.i] = true
          -- WA's own copy of a text the Found slot draws is hidden too, where WA's own data has it on: HidePlainSubs goes by
          -- that data, and a look can draw a lone %n by its own (another one takes the game's name text there)
          local bsub = part == "slot" and not o.copyOf and p.live and region.id and WA.GetData(region.id)
          bsub = bsub and type(bsub.subRegions) == "table" and bsub.subRegions[p.i]
          if type(bsub) == "table" and Engine.SubOn(bsub) then
            o.mirrored = o.mirrored or {}
            o.mirrored[p.ri] = Engine.SubTag(region, p.i)
          end
        elseif not o.plainWarned then
          o.plainWarned = true
          WA.prettyPrint(("%s: engine static text failed: %s"):format(tostring(region.id), tostring(err)))
        end
      end
    end
    for i, f in pairs(pool) do if not used[i] then pcall(f.Hide, f) end end
  end

  -- plain text in the Missing clip; created in place, like everything in these clips
  function StyleUnderlayText(att, region, data, plan)
    local s = att.shadows
    if not s.underText then s.underText = s.clip:CreateFontString(nil, "OVERLAY", "GameFontHighlight") end
    StyleTextLike(s.underText, region, data, att.host, false)
    local tp = TextPlan(data)
    s.underText:SetText((tp and HasSymbols(tp)) and TextWith(tp, plan, function() return "" end) or PlainText(region, data))
    s.underText:Show()
  end

  -- A Missing text is clipped by a frame the size of the display. WA sizes a Text display from its own
  -- text when it is set up, and that can come out as nothing (seen in game 2026-10-01/02: an OUTLINE|SLUG
  -- text, a degenerate clip, the text never hidden). So the engine measures its own copy and gives the
  -- host that size, anchored where WA anchors its text (the justify point). Found texts need no clip
  -- and keep the display's rect.
  function FitTextHost(att, region, data, plan)
    local host = att.host
    if plan.mode ~= "missing" then
      if att.textW then
        att.textW, att.textH = nil, nil
        pcall(function() host:ClearAllPoints(); host:SetAllPoints(region) end)
      end
      return
    end
    local s = att.shadows
    if not s.measure then s.measure = host:CreateFontString(nil, "OVERLAY", "GameFontHighlight") end
    -- invisible by colour (set after the styling, which colours it), without outline or shadow
    StyleTextLike(s.measure, region, data, host, false)
    local font, size = s.measure:GetFont()
    if font then s.measure:SetFont(font, size, "") end
    s.measure:SetTextColor(1, 1, 1, 0)
    s.measure:SetShadowColor(0, 0, 0, 0)
    local tp = TextPlan(data)
    s.measure:SetText((tp and HasSymbols(tp)) and TextWith(tp, plan, function() return "" end) or PlainText(region, data))
    local w = data.automaticWidth == "Fixed" and (tonumber(data.fixedWidth) or 200) or s.measure:GetStringWidth()
    local h = s.measure:GetStringHeight()
    if issecretvalue(w) or issecretvalue(h) or not w or not h then return end
    w, h = math.max(math.ceil(w), 1), math.max(math.ceil(h), 1)
    if w == att.textW and h == att.textH then return end
    local justify = data.justify or "LEFT"
    local ok = pcall(function()
      host:ClearAllPoints()
      host:SetPoint(justify, region, justify)
      host:SetSize(w, h)
    end)
    if ok then att.textW, att.textH = w, h end
  end
end

-- The crop of a look's icon: zoom, aspect and offset as WA has them on its own texture. On an Always icon with two sides a condition for the absent aura may
-- have zoomed that one, or given it another picture: there WA works it out for this look's zoom. An atlas brings its own.
function Engine.CropIcon(icon, region, data)
  local att, own, pic = attachments[region], region.icon, Engine.ManualIcon(data)
  local function same(k) return region[k] == nil or region[k] == data[k] end
  if not (att and att.want) or (same("zoom") and (not att.want.sides or same("iconSource") and same("displayIcon"))) then
    icon:SetTexCoord(own:GetTexCoord())
  elseif not (type(pic) == "string" and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(pic)) then
    local zoom, now = region.zoom, { own:GetTexCoord() }
    region.zoom = tonumber(data.zoom) or 0
    region:UpdateTexCoords()
    icon:SetTexCoord(own:GetTexCoord())
    region.zoom = zoom
    own:SetTexCoord(unpack(now))
  end
end

-- An icon's live look: its texture (fed by the game) and cooldown swipe as WA draws them. Also the start
-- animation's copy (Engine.ApplyStartAnim).
function Engine.StyleIconLook(icon, cd, region, data)
  Engine.CropIcon(icon, region, data)
  pcall(icon.SetDesaturation, icon, data.desaturate and 1 or 0)
  local col = data.color or { 1, 1, 1, 1 }
  icon:SetVertexColor(col[1] or 1, col[2] or 1, col[3] or 1, col[4] or 1)
  cd:SetAlpha(data.cooldown and 1 or 0)
  pcall(cd.SetDrawSwipe, cd, data.cooldownSwipe ~= false)
  pcall(cd.SetDrawEdge, cd, data.cooldownEdge and true or false)
  pcall(cd.SetReverse, cd, not data.inverse)                   -- Icon.lua: WA reverses unless 'inverse'
  pcall(cd.SetHideCountdownNumbers, cd, (not data.cooldown) or data.cooldownTextDisabled or false)
end

-- Whether the game has the picture of a path: it draws nothing for a file that is not there (an imported display's, from
-- an addon that is not installed). SetTexture says yes to any path, but GetTexture is nil then; asked of a texture of our
-- own, as an aura button's may keep its picture secret.
do
  local probe
  local there = {}
  function Engine.HasPicture(tex)
    if type(tex) ~= "string" or tonumber(tex) or there[tex] then return true end
    local ok, got = pcall(function()
      probe = probe or WA.HiddenFrames:CreateTexture()
      Private.SetTextureOrAtlas(probe, tex)
      return probe:GetTexture()
    end)
    if ok and got == nil then return false end
    there[tex] = true
    return true
  end
end

-- WA's Icon Source 'Manual Icon' (0) with an icon picked for it that the game has, or nil: the aura's own
function Engine.ManualIcon(data)
  local tex = data.iconSource == 0 and data.displayIcon ~= "" and data.displayIcon or nil
  return tex and Engine.HasPicture(tex) and tex or nil
end

-- The icon on an aura button: the aura's own, which the game writes into the texture bound to it (SetIcon), or the
-- display's Manual Icon: the button lets the texture go (ClearIcon), which keeps the picture it is given here and still
-- shows and hides with the button. s.manual: let go. A call the game refuses leaves the aura's own. Before the texture
-- coordinates (an atlas brings its own). Safe time only.
function Engine.SlotIcon(s, button, icon, data)
  local tex = Engine.ManualIcon(data)
  if tex and not s.manual and pcall(button.ClearIcon, button) then s.manual = true
  elseif s.manual and not tex and pcall(button.SetIcon, button, icon) then s.manual = nil end
  if tex and s.manual then Private.SetTextureOrAtlas(icon, tex) end
end

local function ApplySlotLook(att, region, data, plan)
  if att.isText then return ApplyTextLook(att, region, data, plan) end
  if att.isPic then return ApplyPicLook(att, region, data, plan) end
  if att.isMotion or att.isModel then
    if att.isModel then Engine.StyleModel(att.shadows.model, data)
    else Engine.StyleMotion(att.shadows.motion, region, data) end
    MirrorTexts(att, region, data, true, plan)
    -- the plain sub-texts on the slot's texts frame, with the aura, as a Texture's (ApplyPicLook)
    Engine.HidePlainSubs(att, region); Engine.DrawPlainSubs(att, region, data, att.shadows.texts, "plain")
    ApplyFoundGlow(att, region, data, plan)
    pcall(att.button.EnableMouseMotion, att.button, data.useTooltip and true or false)
    return
  end
  if att.isBar then return ApplyBarLook(att, region, data, plan) end
  if att.isTex then return ApplyTexLook(att, region, data, plan) end
  local s = att.shadows
  if att.region then Engine.SlotIcon(s, att.button, s.icon, data) end      -- not a sorted row's frame (any child's aura)
  Engine.StyleIconLook(s.icon, s.cooldown, region, data)
  local found = plan.mode == "active"                  -- Always: the WA icon is always there, so is WA's glow
  local glowSub = found and not plan.noGlow and GlowSub(data) or nil
  local gw, gh = RegionSize(region)
  local animated = glowSub and att.pclipShown and StartAnimatedGlow(GlowHolder(att, "pglow", att.pclip), glowSub, gw, gh)
  if not animated then StopAnimatedGlow(att.pglow) end
  if s.glow then
    local w, h = RegionSize(region)
    StyleGlowTexture(s.glow, att.button, w, h, (found and not plan.noGlow and not animated) and GlowSpec(data) or nil)
  end
  -- the border in the aura button, with the aura (WA's own is hidden then); in a sorted row's frame with a
  -- Start in its body, shut with it (Engine.RowRest)
  local own = found and Engine.OwnBorder(data, plan)
  Engine.StyleBorders(s, att.body or att.button, s.icon, s.texts or s.cooldown, region, own and Engine.BorderSpecs(data) or nil)
  att.borderOn = own or nil
  local base = found and region.id and WA.GetData(region.id) or data
  local hideWA = found and ((base == data and own) or (base ~= data and Engine.OwnBorder(base, plan)))
  MirrorTexts(att, region, data, true, plan)
  -- the plain sub-texts on the button, with the aura (beside the %p / %s texts); Show On: Always keeps WA's own
  -- (its icon is always there)
  local always = plan.mode == "always"
  if not always then Engine.HidePlainSubs(att, region) end
  Engine.DrawPlainSubs(att, region, data, (not always) and (s.texts or att.body or att.button) or nil, "plain")
  if found then HideStaticDecor(att, region, data, hideWA) end
  pcall(att.button.EnableMouseMotion, att.button, data.useTooltip and true or false)
end

-- The display's own icon choice: the manual icon when one is set, else the first tracked spell's
-- texture (plain data, safe time).
local function DisplayTexture(data, firstId)
  local tex = Engine.ManualIcon(data)
  if not tex and firstId then
    tex = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(firstId)
  end
  if issecretvalue(tex) then tex = nil end
  return tex or data.displayIcon or 134400
end

-- The underlay copies the WA icon's static look.
local function ApplyUnderlayLook(att, region, data, plan, noGlow)
  local u = att.shadows.underlay
  if att.isText then
    -- plain text in the Missing clip; created in place, like everything in these clips
    StyleUnderlayText(att, region, data, plan)
    u:SetAlpha(0)
  elseif att.isPic then
    CopyPictureLook(u, region, data)
  elseif att.isMotion then
    -- the sheet plays in the Missing clip; created in place, like everything in these clips
    local sh = att.shadows
    if not sh.umotion then sh.umotion = Engine.NewMotion(sh.clip, att.host) end
    Engine.StyleMotion(sh.umotion, region, data)
    u:SetAlpha(0)
  elseif att.isModel then
    -- in the Missing clip, and hung on the clip's own edges: zero wide while the aura is present, even
    -- if the game drew a model past a clipping frame
    local sh, m = att.shadows, att.groupM or 0
    if not sh.umodel then sh.umodel = Engine.NewModel(sh.clip) end
    sh.umodel:ClearAllPoints()
    sh.umodel:SetPoint("TOPLEFT", sh.clip, "TOPLEFT", m, -m)
    sh.umodel:SetPoint("BOTTOMRIGHT", sh.clip, "BOTTOMRIGHT", -m, m)
    Engine.StyleModel(sh.umodel, data)
    -- its plain sub-texts on a frame of their own above the model (the clip's own texts lie under it), as the Found slot's
    -- texts frame; created in place, at the display's rect, levelled with the host (Engine.HostLevels)
    if not sh.utexts then
      sh.utexts = CreateFrame("Frame", nil, sh.clip)
      sh.utexts:SetAllPoints(att.host)
    end
    Engine.SafeLevel(sh.utexts, att.host:GetFrameLevel() + 2)
    u:SetAlpha(0)
  else
    local tex = DisplayTexture(data, plan.firstId)
    if type(tex) == "string" and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(tex) then
      u:SetAtlas(tex)
    else
      u:SetTexture(tex)
    end
    Engine.CropIcon(u, region, data)
    pcall(u.SetDesaturation, u, data.desaturate and 1 or 0)
    local col = data.color or { 1, 1, 1, 1 }
    u:SetVertexColor(col[1] or 1, col[2] or 1, col[3] or 1, col[4] or 1)
  end
  local glowSub = not noGlow and GlowSub(data) or nil
  local gw, gh = RegionSize(region)
  local animated = glowSub and att.shadows.clip and StartAnimatedGlow(GlowHolder(att, "mglowHolder", att.shadows.clip), glowSub, gw, gh)
  if not animated then StopAnimatedGlow(att.mglowHolder) end
  if att.shadows.mglow then
    local w, h = RegionSize(region)
    StyleGlowTexture(att.shadows.mglow, att.host, w, h, (not noGlow and not animated) and GlowSpec(data) or nil)
  end
  MirrorTexts(att, region, data, false)
  -- the plain sub-texts in the clip, with the display for the absent aura (on the host, at WA's place)
  Engine.HidePlainSubs(att, region, "clip")
  Engine.DrawPlainSubs(att, region, data, att.shadows.utexts or att.shadows.clip, "uplain", att.host)
  HideStaticDecor(att, region, data, att.isPic or att.isMotion or att.isModel)   -- a Texture's border would frame an empty spot
end

---------------------------------------------------------------------------- start and finish animations
-- WeakAuras plays a display's Start animation when it shows and its Finish when it hides. An engine-driven
-- display shows and hides by the game's aura buttons, where no script of ours runs, so the game plays
-- them: an aura button plays the animation groups handed to it (AddAuraShownAnimation) each time it goes
-- from hidden to shown, also in combat (/fdanim, 2026-10-10). A Found display's slot shows when its aura
-- comes: its Start. A Missing display's group button shows when its aura comes, which is when the display
-- goes: its Finish. Nothing shows when an aura goes, so the other two are out of reach.
-- The game also hides and shows every button whenever it rebuilds a container (each UNIT_FLAGS on you:
-- combat start and end, loot, ...), which plays them again. So an animation plays on a COPY of the display
-- inside a clip that is open only during the first X seconds after the aura was put on (or refreshed): an
-- invisible duration text in the same button counts the aura's ELAPSED time, wide below X and short from X
-- up, and the clip hangs on its end (the time gates' text-width trick, counting up; /fdanim2 2026-10-11:
-- no replay at combat start or end, loot or a rebuild by hand, in combat too).
-- Start: the copy lives in an aura slot of its own beside the display's container (container "A", in the
-- Stack Count gates), and the gate "an" around the container (BuildHost) hangs on the same text the other
-- way round: the display's own drawing shows from X seconds on. Finish: every group button of the Missing
-- display carries a copy at alpha 0, seen only while the animation plays.
-- A group is complete before the hand-over: no animation can be added to it afterwards, no target changed,
-- no progress read (never IsPlaying / GetProgress). Changes go through the setters, which the game still
-- takes after it (/fdanim B). Each group: an Alpha, a Scale and a Path through sampled points (any WA slide
-- function, eased as WA eases it), all on the copy.
do
  local MARGIN, SHIFT = 300, 620            -- room around the display; the text hangs SHIFT px left of it
  local N = 20                              -- the path's samples: N + 1 control points
  local ANIM_KEY = KEY .. "A"
  local LINEAR = function(p) return p end
  -- WA eases its progress, which runs backwards for a Start: WoW's smoothing of the same curve
  local SMOOTH = {
    start = { easeIn = "OUT", easeOut = "IN", easeOutIn = "IN_OUT" },
    finish = { easeIn = "IN", easeOut = "OUT", easeOutIn = "IN_OUT" },
  }
  local animReported = false

  local function Report(o, what, err)
    if animReported then return end
    animReported = true
    WA.prettyPrint(("%s: engine %s animation failed: %s"):format(tostring(o.region and o.region.id), what, tostring(err)))
  end

  -- WA's function strings and custom functions, compiled as WA compiles them (its custom environment)
  Engine.animFuncs = {}
  local function Func(src, id)
    if type(src) ~= "string" or src == "" then return nil end
    local cache = Engine.animFuncs
    if cache[src] == nil then
      local ok, f = pcall(WA.LoadFunction, "return " .. src, id)
      cache[src] = (ok and type(f) == "function") and f or false
    end
    return cache[src] or nil
  end

  -- The elapsed text's options: wide below x seconds. Tried in turn as /fdanim2 does: the wide rule from -60 s
  -- (a time counted up may read a hair under 0), then from 0; 60 W's, then 30 (still far past the display),
  -- in case the game refuses one. nil: no formatter at all, so no gate and nothing drawn (Engine.AnimPlan).
  -- zero: for the buttons of a sorted row, which the game hands from aura to aura. It switches the text off for
  -- an aura without a duration (Blizzard_CustomAuraButton ApplyDurationText), so such a button would keep the
  -- text its last aura left, wide for good when that aura went within X s. So the same format rides inside a
  -- binding of ours that writes "0" for such an aura (probe /fdpair: the game writes a binding's zero text),
  -- next to it if the binding takes no format (inside, nothing the button does after it resets the zero
  -- text). One per x; nil without the API. Not tried in game on such an aura yet (/fdrowanim).
  Engine.zeroOptions = {}
  local function ElapsedOptions(x, zero)
    if zero then
      local cache = Engine.zeroOptions
      if cache[x] == nil then
        local plain = ElapsedOptions(x)
        local ok, opts = pcall(function()
          local b = C_DurationUtil.CreateDurationTextBinding()
          b:SetZeroDurationText("0")
          local tf = plain.textFormat
          if pcall(b.SetTextFormat, b, tf.formatString, tf.components) then return { binding = b } end
          return { binding = b, textFormat = tf }
        end)
        cache[x] = (ok and type(opts) == "table") and opts or false
      end
      return cache[x] or nil
    end
    local f
    for _, t in ipairs({ { -60, 60 }, { 0, 60 }, { -60, 30 }, { 0, 30 } }) do
      f = f or Engine.GateFormatter(x, Engine.TIME_WIDE:sub(1, t[2]), t[1])
    end
    if not f then return nil end
    local P = Enum and Enum.DurationTextBindingProperty
    return { textFormat = { formatString = "{}",
                            components = { { property = (P and P.ElapsedDuration) or 2, formatter = f } } } }
  end

  -- fs as button's elapsed text (zero: with the zero text first, then without it, as ElapsedOptions says):
  -- true when the game took it, and whether with the zero text
  local function BindElapsed(button, fs, x, zero)
    local opts = zero and ElapsedOptions(x, true)
    if opts and pcall(button.SetDurationText, button, fs, opts) then return true, true end
    opts = ElapsedOptions(x)
    if opts and pcall(button.SetDurationText, button, fs, opts) then return true, false end
    return false, false
  end

  local function Finite(...)
    for i = 1, select("#", ...) do
      local v = select(i, ...)
      if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return false end
    end
    return true
  end

  -- an animation's seconds as WA plays them (Animations.lua): its duration read by WA's own ParseNumber (so
  -- also "50%" and "1/2"); none, 0 or less runs over one second
  local function PlayedSeconds(a)
    local ok, d = pcall(Private.ParseNumber or tonumber, a.duration)
    d = ok and tonumber(d) or nil
    return (d and d > 0 and Finite(d)) and d or 1
  end

  -- A display's start or finish animation as the game is to play it (WA's Animate, Animations.lua: a Start
  -- runs WA's progress backwards): { d = seconds, x = gate seconds, a0/a1 = alpha from/to (of the display's
  -- own), s0/s1 = scale from/to, origin, smooth, pts = the path's N + 1 points, key, notes }, or nil plus
  -- why it is not drawn (nil, nil: no animation, or one WA does not play either).
  -- kind: "icon" | "texture" | "text" (WA's Text displays have no Scale).
  function Engine.AnimSpec(data, which, kind)
    local raw = type(data.animation) == "table" and data.animation[which] or nil
    if type(raw) ~= "table" or (raw.type ~= "preset" and raw.type ~= "custom") then return nil end
    local a = raw
    if raw.type == "preset" then
      a = raw.preset and Private.anim_presets and Private.anim_presets[raw.preset] or nil
      if type(a) ~= "table" then return nil, T("its preset '%s' is unknown"):format(tostring(raw.preset)) end
    end
    if (a.duration_type or "seconds") ~= "seconds" then
      return nil, T("its duration is relative to the aura's progress, which addons cannot read")
    end
    local useT, useA, useS = a.use_translate and true or false, a.use_alpha and true or false,
                             (a.use_scale and kind ~= "text") and true or false
    local turns = a.use_rotate and kind == "texture"
    if not (useT or useA or useS) then
      if turns or a.use_color then return nil, T("it only turns or changes colour, which is not drawn yet") end
      return nil
    end
    local notes = {}
    if turns then notes[#notes + 1] = T("its rotation is not drawn") end
    if a.use_color then notes[#notes + 1] = T("its colour change is not drawn") end
    local inverse = which == "start"
    local easeType = a.easeType or "none"
    local ease = (Private.anim_ease_functions and Private.anim_ease_functions[easeType]) or LINEAR
    local power = tonumber(a.easeStrength) or 3
    local function P(t)                       -- WA's eased progress at time fraction t
      local p = inverse and (1 - t) or t
      local ok, e = pcall(ease, p, power)
      return (ok and Finite(e)) and e or p
    end
    local d = PlayedSeconds(a)                -- WA runs a duration of 0 over one second
    -- the gate's whole seconds: the elapsed time counts from when the aura was put on, the animation from
    -- when its button shows, a moment later (0.2 s of room for that)
    local spec = { which = which, d = d, x = math.max(1, math.ceil(d + 0.2)), notes = notes,
                   smooth = SMOOTH[which][easeType] or "NONE", a0 = 1, a1 = 1, s0 = { 1, 1 }, s1 = { 1, 1 } }
    local fns = Private.anim_function_strings or {}
    local function pick(typeKey, funcKey, default)
      local t = a[typeKey] or default
      return Func((t == "custom" and a[funcKey]) or fns[t], tostring(data.id)), t
    end
    if useA then
      local f, t = pick("alphaType", "alphaFunc", "straight")
      if f then
        -- WA fades the region from its own alpha; the copy's alpha multiplies with it
        local base = tonumber(data.alpha) or 1
        local dA = (tonumber(a.alpha) or 0) - base
        local ok0, v0 = pcall(f, P(0), base, dA)
        local ok1, v1 = pcall(f, P(1), base, dA)
        if not (ok0 and ok1 and Finite(v0, v1)) then return nil, T("its fade function failed") end
        local function rel(v)
          v = math.min(1, math.max(0, v))
          return base > 0 and math.min(1, v / base) or 1
        end
        spec.a0, spec.a1 = rel(v0), rel(v1)
        if t ~= "straight" then notes[#notes + 1] = T("its fade is drawn as a straight change") end
      end
    end
    if useS then
      local f, t = pick("scaleType", "scaleFunc", "straightScale")
      if f then
        local sx, sy = tonumber(a.scalex) or 1, tonumber(a.scaley) or 1
        local ok0, x0, y0 = pcall(f, P(0), 1, 1, sx, sy)
        local ok1, x1, y1 = pcall(f, P(1), 1, 1, sx, sy)
        if not (ok0 and ok1 and Finite(x0, y0, x1, y1)) then return nil, T("its zoom function failed") end
        local function cl(v) return math.max(0.01, math.abs(v)) end   -- the game scales by more than 0
        spec.s0, spec.s1 = { cl(x0), cl(y0) }, { cl(x1), cl(y1) }
        if t ~= "straightScale" then notes[#notes + 1] = T("its zoom is drawn as a straight change") end
      end
    end
    -- WA resizes a display around the point it hangs by: its own, in a Dynamic Group the group's
    local gdata = data.parent and WA.GetData(data.parent)
    local origin = (gdata and gdata.regionType == "dynamicgroup" and gdata.selfPoint) or data.selfPoint or "CENTER"
    spec.origin = tostring(origin):upper()
    local pts = {}
    if useT then
      local f = pick("translateType", "translateFunc", "straightTranslate")
      if f then
        local dx, dy = tonumber(a.x) or 0, tonumber(a.y) or 0
        local function at(t)
          local ok, x, y = pcall(f, P(t), 0, 0, dx, dy)
          if ok and Finite(x, y) then return x, y end
        end
        local x0, y0 = at(0)
        if not x0 then return nil, T("its slide function failed") end
        -- the path starts where the copy rests: a start further out jumps there in its first step (hidden by
        -- the fade of every WA preset); else the steps follow the time evenly (the game gives each the same)
        local jump = math.abs(x0) > 0.5 or math.abs(y0) > 0.5
        for j = 0, N do
          local x, y
          if jump then x, y = at(j / N) else x, y = at((j + 1) / (N + 1)) end
          if not x then return nil, T("its slide function failed") end
          pts[#pts + 1] = { math.floor(x * 10 + 0.5) / 10, math.floor(y * 10 + 0.5) / 10 }
        end
      end
    end
    if #pts == 0 then for j = 1, N + 1 do pts[j] = { 0, 0 } end end
    spec.pts = pts
    local k = { which, d, spec.x, spec.a0, spec.a1, spec.s0[1], spec.s0[2], spec.s1[1], spec.s1[2], spec.origin, spec.smooth }
    for _, p in ipairs(pts) do k[#k + 1] = p[1] .. "," .. p[2] end
    spec.key = table.concat(k, "|")
    return spec
  end

  -- one animation's settings as the signature takes them: "which,key=value,...", "" for none WA plays
  local function AnimPart(data, which)
    local a = type(data.animation) == "table" and data.animation[which] or nil
    if not (type(a) == "table" and (a.type == "preset" or a.type == "custom")) then return "" end
    local keys = {}
    for k, v in pairs(a) do
      if type(k) == "string" and type(v) ~= "table" and type(v) ~= "function" then keys[#keys + 1] = k end
    end
    table.sort(keys)
    local parts = { which }
    for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. tostring(a[k]) end
    return table.concat(parts, ",")
  end

  -- One animation as WA plays it on a display of kind (Private.Animate), to tell whether two displays play the
  -- same: by the table WA plays (a preset's own, whatever the display's still holds; none for a preset it
  -- does not know), its duration as WA runs it (PlayedSeconds: none, 0 or less over one second), its easing
  -- and the parts it turns on that this kind shows (an icon does not rotate), with WA's defaults. Never by the
  -- rest of the table: WA's options write one setting at a time and clear none (a part turned off, a custom
  -- Start before a preset, a blank duration), and WA writes its defaults and the parts' functions into the
  -- custom table it plays. "" for none WA plays.
  local function PlayedPart(data, which, kind)
    local a = type(data.animation) == "table" and data.animation[which] or nil
    if type(a) ~= "table" then return "" end
    if a.type == "preset" then
      a = a.preset and Private.anim_presets and Private.anim_presets[a.preset] or nil
      if type(a) ~= "table" then return "" end
    elseif a.type ~= "custom" then
      return ""
    end
    local ease = tostring(a.easeType or "none")
    local out = { "custom", tostring(a.duration_type or "seconds"), tostring(PlayedSeconds(a)),
                  ease == "none" and ease or (ease .. "/" .. tostring(tonumber(a.easeStrength) or 3)) }
    local n = #out
    local function part(use, typeKey, funcKey, default, ...)
      if not use then return end
      local t = a[typeKey] or default
      out[#out + 1] = typeKey .. "=" .. tostring(t) .. ((t == "custom") and ("/" .. tostring(a[funcKey])) or "")
      for i = 1, select("#", ...), 2 do
        local k, d = select(i, ...)
        out[#out + 1] = k .. "=" .. tostring(tonumber(a[k]) or a[k] or d)
      end
    end
    part(a.use_translate, "translateType", "translateFunc", "straightTranslate", "x", 0, "y", 0)
    part(a.use_alpha, "alphaType", "alphaFunc", "straight", "alpha", 0)
    part(a.use_scale and kind ~= "text", "scaleType", "scaleFunc", "straightScale", "scalex", 1, "scaley", 1)
    part(a.use_rotate and kind == "texture", "rotateType", "rotateFunc", "straight", "rotate", 0)
    part(a.use_color, "colorType", "colorFunc", "straightColor", "colorR", 1, "colorG", 1, "colorB", 1, "colorA", 1)
    if #out == n then return "" end
    return table.concat(out, ",")
  end

  -- The Start of a Dynamic Group's sorted row (Dyn.SortPlan). The row plays ONE Start on every frame, and a
  -- frame cannot tell whose aura it shows (its look is the first child's too), so it is the first child's,
  -- and only when every child plays the same (PlayedPart; the alpha and anchor point the spec takes are the
  -- first child's). spec, or nil plus why (nil, nil: no child has a Start WA plays; the first child's own
  -- reason, as its single display's, when none plays one, such as a preset WA does not know). Icons only
  -- (Engine.AnimPlan names Progress Bars). Kept per settings: Dyn.Plan runs often. Never through
  -- Engine.AnimPlan, which asks Dyn.Plan whether the display is in a sorted row, which asks this.
  Engine.rowStarts = {}
  function Engine.RowStart(ids, kind)
    if kind ~= "icon" then return nil end
    local first = WA.GetData(ids[1])
    if not first then return nil end
    local parts, keys = {}, { Engine.AnimKey(first) }
    for i, id in ipairs(ids) do
      local d = WA.GetData(id)
      parts[i] = d and PlayedPart(d, "start", kind) or ""
      keys[#keys + 1] = tostring(id) .. "=" .. parts[i]
    end
    local key = table.concat(keys, "\1")
    local memo = Engine.rowStarts[key]
    if not memo then
      memo = {}
      for i = 2, #ids do
        if parts[i] ~= parts[1] then
          memo.why = T("'%s' has another Start than '%s' (the row plays one Start for every aura, so all its children need the same one)")
            :format(tostring(ids[i]), tostring(ids[1]))
          break
        end
      end
      if not memo.why then memo.spec, memo.why = Engine.AnimSpec(first, "start", "icon") end
      Engine.rowStarts[key] = memo
    end
    if memo.spec and not ElapsedOptions(memo.spec.x) then
      return nil, T("this build of the game lacks what keeps it from playing over and over")
    end
    return memo.spec, memo.why
  end

  -- a display in a Dynamic Group the game draws as one sorted row (its own drawing is hidden there): the
  -- row's plan, else false
  local function InSortedRow(data)
    local gdata = data.parent and WA.GetData(data.parent)
    if not (gdata and gdata.regionType == "dynamicgroup" and Engine.DynPlan) then return false end
    local ok, gp = pcall(Engine.DynPlan, gdata)
    return ok and type(gp) == "table" and gp.sorted and gp or false
  end

  -- Which of a display's Start and Finish the game plays: { start = spec, finish = spec } plus, for one
  -- that is set but not drawn, startWhy / finishWhy. In a sorted row: rowStart = the Start the row plays
  -- on its frames (Engine.RowStart), never start (the display's own slot stays off).
  function Engine.AnimPlan(data, plan)
    local out = {}
    if not plan then return out end
    local rt = data.regionType
    local kind = (rt == "icon" and "icon") or (rt == "texture" and "texture")
                 or (rt == "text" and TextKind(data) == "plain" and "text") or nil
    local parts = plan.parts
    local found = plan.mode == "active" and not parts and not plan.missingPart
    local missing = (plan.mode == "missing" and not parts) or (parts and parts.missing and not parts.found)
    for _, which in ipairs({ "start", "finish" }) do
      local raw = type(data.animation) == "table" and data.animation[which] or nil
      if type(raw) == "table" and (raw.type == "preset" or raw.type == "custom") then
        local spec, why
        if plan.mode == "always" then
          why = (which == "start") and T("WeakAuras' own, played when WeakAuras shows the display (%s)"):format(Engine.ShowMoments(data, plan, "start"))
                or T("WeakAuras' own, played when WeakAuras hides the display (%s)"):format(Engine.ShowMoments(data, plan, "finish"))
        elseif plan.missingPart then
          why = T("not played on a display shown while the aura is missing or its stacks match")
        elseif plan.group and plan.group.pattern == "all" then
          -- each member's copy shows with the aura and without it: the aura coming or going is not when it shows
          why = (which == "start")
            and T("not played with Auto-Clone and 'Show Matches for' All: WeakAuras plays it when a member joins, not when the aura comes")
            or T("not played with Auto-Clone and 'Show Matches for' All: WeakAuras plays it when a member leaves, not when the aura goes")
        elseif which == "start" and not found then
          why = (plan.mode == "missing" and not parts)
            and T("not played: the display shows as the aura goes, and the game gives addons no moment for that")
            or (parts and parts.found) and T("not played yet on a display with a 'Remaining Time' trigger")
            or (parts and parts.missing) and T("not played: the display shows as the aura goes or runs out, and the game gives addons no moment for that")
            or T("not played: the display shows as the aura runs out, and the game gives addons no moment for that")
        elseif which == "finish" and not missing then
          why = found
            and T("not played: the display goes as the aura goes, and the game gives addons no moment for that")
            or T("not played: the display goes as the aura goes, and the game gives addons no moment for that")
        elseif which == "start" and plan.stacks and (plan.stacks.ge or 0) >= 2 then
          -- the game plays it when the slot's button shows: with the aura's first stack, behind the shut
          -- Stack Count gate; reaching N stacks shows nothing anew (a look of conditions on stacks alike)
          why = T("not played on a display shown from %d stacks up: it appears as a stack is added, and the game gives addons no moment for that")
                :format(plan.stacks.ge)
        elseif not kind then
          why = (rt == "text") and T("not played yet on texts with the aura's time, stacks or name (plain texts only)")
                or T("not played yet on %s (Icons, Textures and plain Texts only)"):format(T(KIND_NAME[rt] or tostring(rt)))
        else
          local row = which == "start" and InSortedRow(data)
          if row then
            -- the row plays its Start on each of its frames (Dyn.SortPlan); this display's own slot stays off
            out.rowStart = row.start
            why = (not row.start and row.startWhy) and T("not played in this sorted row: %s"):format(row.startWhy) or nil
          else
            spec, why = Engine.AnimSpec(data, which, kind)
            if spec and not ElapsedOptions(spec.x) then
              spec, why = nil, T("not played: this build of the game lacks what keeps it from playing over and over")
            end
          end
        end
        out[which], out[which .. "Why"] = spec, why
      end
    end
    return out
  end

  -- The status line's sentence on animations, nil when the display has none.
  function Engine.AnimNotes(data, plan)
    local anim = type(data.animation) == "table" and data.animation or {}
    local function set(which)
      local a = anim[which]
      return type(a) == "table" and (a.type == "preset" or a.type == "custom")
    end
    if not (set("start") or set("main") or set("finish")) then return nil end
    local ap = Engine.AnimPlan(data, plan)
    local said = {}
    -- the gate counts the aura's elapsed time: an aura met already on (a new target, a member joining, a reload) is past it,
    -- and an aura without a duration has no elapsed time the game writes. If the game redraws its auras within that time (it
    -- does when you enter or leave combat), the animation plays again.
    local NOT = T("not when you meet someone who already has it, nor for auras without a duration")
    -- why one is not played, as a sentence: Engine.AnimPlan's words ("not played ...", "WeakAuras' own ...") or the animation's
    -- own fault ("its preset ... is unknown")
    local function Not(name, why)
      if not (why:find("^not ") or why:find("^WeakAuras' own")) then why = T("not played: ") .. why end
      return T("%s is %s."):format(name, why)
    end
    if ap.start then
      said[#said + 1] = T("Start is played by the game as the aura is put on, also in combat (%s). If you enter or leave combat within %d s of the aura being put on or refreshed, it plays again."):format(NOT, ap.start.x)
      -- (a copy stands in for the display that long, without the time: StyleStartCopy)
      local timed = false
      for _, role in pairs(data.regionType ~= "text" and Engine.SubTextRoles(data) or {}) do timed = timed or role == "p" or role == "pair" end
      if timed then said[#said + 1] = T("During that time its texts with the aura's time are not there.") end
    elseif ap.rowStart then
      said[#said + 1] = T("Start is played by the game on each aura of the sorted row as that aura is put on, also in combat (%s). If you enter or leave combat within %d s of the aura being put on or refreshed, it plays again. All children of the group have this Start.")
        :format(NOT, ap.rowStart.x)
    elseif ap.startWhy then
      said[#said + 1] = Not(T("Start"), ap.startWhy)
    end
    if ap.finish then
      said[#said + 1] = T("Finish is played by the game as the aura is put on and the display goes, also in combat (%s), without the glow. If you enter or leave combat within %d s of the aura being put on or refreshed, it plays again.")
        :format(NOT, ap.finish.x)
    elseif ap.finishWhy then
      said[#said + 1] = Not(T("Finish"), ap.finishWhy)
    end
    for _, which in ipairs({ "start", "finish" }) do
      local spec = ap[which] or (which == "start" and ap.rowStart) or nil
      for _, n in ipairs(spec and spec.notes or {}) do
        said[#said + 1] = T("%s: %s."):format(which == "start" and T("Start") or T("Finish"), n)
      end
    end
    if set("main") then
      -- WA plays Main on its own region: the engine's drawing hangs in it and moves, grows and fades with it, but turns and
      -- colours are set on WA's own texture, which is hidden. A packed row places and sizes the drawing itself, a sorted row
      -- and copies on unit frames do not hang in the region at all. On 'Show On: Always' WA's icon is seen while the aura is
      -- absent, with all of it.
      local a = anim.main
      if a.type == "preset" then a = type(Private.anim_presets) == "table" and Private.anim_presets[a.preset or ""] or {} end
      if InSortedRow(data) then
        said[#said + 1] = T("Main is not seen in a Dynamic Group sorted by the time left: WeakAuras plays it on this display, which is hidden while the game draws the row.")
      elseif plan and plan.group and Engine.CopyLayout(data, plan) == "frame" then
        said[#said + 1] = T("Main is not seen on the members' unit frames.")
      elseif plan and not plan.group and Engine.DynRowPlan(data) then
        said[#said + 1] = T("Main stays WeakAuras' own, but in this packed Dynamic Group only its fade is seen: slide and zoom move WeakAuras' display, not the game's row.")
      else
        -- (a Model's fade is set on WA's own model, a Text has no zoom)
        said[#said + 1] = data.regionType == "model" and T("Main stays WeakAuras' own: its slide and zoom are seen on what the game draws.")
          or data.regionType == "text" and T("Main stays WeakAuras' own: its slide and fade are seen on what the game draws.")
          or T("Main stays WeakAuras' own: its slide, zoom and fade are seen on what the game draws.")
        if a.use_rotate and data.regionType ~= "icon" then said[#said + 1] = T("Its rotation is not seen.") end
        if a.use_color then
          said[#said + 1] = plan and plan.mode == "always" and not (plan.sides and plan.sides.offs[0]) and T("Its colour change is seen only while the aura is absent.") or T("Its colour change is not seen.")
        end
      end
    end
    -- a Start / Finish with nothing this display type draws (WA does not play it either): no sentence
    if #said == 0 then return nil end
    return T("|cff33ff99Animations:|r %s"):format(table.concat(said, " "))
  end

  -- For the signature: the animations' settings and what their look depends on.
  function Engine.AnimKey(data)
    if type(data.animation) ~= "table" then return "" end
    local out = {}
    for _, which in ipairs({ "start", "finish" }) do
      local part = AnimPart(data, which)
      if part ~= "" then out[#out + 1] = part end
    end
    if #out == 0 then return "" end
    local gdata = data.parent and WA.GetData(data.parent)
    out[#out + 1] = table.concat({ tostring(data.alpha), tostring(data.selfPoint),
      tostring(gdata and gdata.regionType == "dynamicgroup" and gdata.selfPoint or "") }, "/")
    return table.concat(out, ";")
  end

  -- The elapsed time's text: invisible, 64 px (60 W some 3000 px wide, at most 7 digits some 250 px), hung
  -- by ONE point SHIFT px left of anchor's bottom left, so its end lies far right of the display below X
  -- seconds and left of it (less the margin) from X on. It starts out short ("0"): the game writes it only
  -- while the aura has a duration (it switches the text off for one without, Blizzard_CustomAuraButton
  -- ApplyDurationText), so an aura without one leaves the gate on the settled side, not on an empty text.
  -- Not tried in game yet (/fdanim2 step 8), nor a button whose last aura went within X s: its text stays wide.
  local function GateText(button, anchor)
    local fs = button:CreateFontString(nil, "BACKGROUND")
    fs:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 64, "")
    fs:SetPoint("BOTTOMLEFT", anchor, "BOTTOMLEFT", -SHIFT, -MARGIN)
    fs:SetTextColor(1, 1, 1, 0)
    fs:SetText("0")
    return fs
  end

  -- the clip open while that text is wide: from the display's top left (less the margin) to the text's end
  local function FreshClip(button, anchor, fs)
    local clip = CreateFrame("Frame", nil, button)
    clip:SetClipsChildren(true)
    clip:SetPoint("TOPLEFT", anchor, "TOPLEFT", -MARGIN, MARGIN)
    clip:SetPoint("BOTTOMRIGHT", fs, "BOTTOMRIGHT")
    return clip
  end

  -- the animation group on button, aimed at target: complete before it is handed over
  local function NewGroup(rig, button, target)
    local ag = button:CreateAnimationGroup()
    local function new(what)
      local a = ag:CreateAnimation(what)
      a:SetTarget(target)
      return a
    end
    rig.alpha, rig.scale, rig.path = new("Alpha"), new("Scale"), new("Path")
    local curve = rig.path.SetCurveType or rig.path.SetCurve
    if curve then pcall(curve, rig.path, "NONE") end
    rig.cps = {}
    for i = 1, N + 1 do rig.cps[i] = rig.path:CreateControlPoint(nil, nil, i) end
    rig.ag = ag
  end

  -- the spec through the setters (before and after the hand-over alike)
  local function SetRig(rig, spec)
    local A, S, P = rig.alpha, rig.scale, rig.path
    A:SetDuration(spec.d)
    A:SetFromAlpha(spec.a0)
    A:SetToAlpha(spec.a1)
    pcall(A.SetSmoothing, A, spec.smooth)
    S:SetDuration(spec.d)
    S:SetScaleFrom(spec.s0[1], spec.s0[2])
    S:SetScaleTo(spec.s1[1], spec.s1[2])
    S:SetOrigin(spec.origin, 0, 0)
    pcall(S.SetSmoothing, S, spec.smooth)
    P:SetDuration(spec.d)
    for i, cp in ipairs(rig.cps) do
      local q = spec.pts[i] or spec.pts[#spec.pts]
      cp:SetOffset(q[1], q[2])
    end
  end

  -- A rig to spec: the setters when it changed, the gate's time, the hand-over (once: a group handed over
  -- twice is an error). Without its time the gate stays shut and the copy unseen, so not handed over then;
  -- nor without its group (a copy row's whose group the game refused: Engine.RowStartRig).
  -- rig.zero: a copy row's, whose gate writes the zero text (ElapsedOptions); rig.zeroText: it does.
  local function Configure(rig, spec)
    if rig.ag and rig.key ~= spec.key then
      local ok = pcall(SetRig, rig, spec)
      rig.key, rig.stale = ok and spec.key or nil, not ok
    end
    if rig.x ~= spec.x then
      local ok, zero = BindElapsed(rig.button, rig.fs, spec.x, rig.zero)
      if ok then rig.x, rig.zeroText = spec.x, zero end
    end
    if rig.x and rig.ag and not rig.added and pcall(rig.button.AddAuraShownAnimation, rig.button, rig.ag) then rig.added = true end
  end

  -- no animation any more: the group out of the button's list (clear = the gate's text too)
  local function Unhand(rig, clear)
    if rig.added and pcall(rig.button.RemoveAuraShownAnimation, rig.button, rig.ag) then rig.added = false end
    if clear and rig.x then pcall(rig.button.ClearDurationText, rig.button); rig.x = nil end
  end

  -- A copy's place in its button (a start slot's, a copy row's): the gate text, the clip open below X and the
  -- layer the animation moves, in it
  local function CopyLayer(rig, button)
    rig.fs = GateText(button, button)
    rig.fresh = FreshClip(button, button, rig.fs)
    rig.fresh:SetFrameLevel(button:GetFrameLevel() + 1)
    local layer = CreateFrame("Frame", nil, rig.fresh)
    layer:SetAllPoints(button)
    layer:SetFrameLevel(button:GetFrameLevel() + 1)     -- at its clip's level (Engine.RigLevels)
    rig.layer = layer
    return layer
  end

  -- the copy's live icon and swipe, fed by the game like the display's own
  local function CopyIcon(rig, layer, button)
    rig.icon = layer:CreateTexture(nil, "ARTWORK")
    rig.icon:SetAllPoints(layer)
    pcall(rig.icon.SetSnapToPixelGrid, rig.icon, false)
    pcall(rig.icon.SetTexelSnappingBias, rig.icon, 0)
    rig.cd = CreateFrame("Cooldown", nil, layer, "CooldownFrameTemplate")
    rig.cd:SetAllPoints(rig.icon)
    rig.cd:SetFrameLevel(layer:GetFrameLevel() + 1)
    pcall(rig.cd.SetDrawBling, rig.cd, false)
    local fmt = Private.ForeverAuraCountdownFormatter()
    if fmt then pcall(rig.cd.SetCountdownFormatter, rig.cd, fmt) end
    button:SetIcon(rig.icon)
    button:SetDurationCooldown(rig.cd)
  end

  -- the stack count, fed by the game like the display's own: a stacking aura refreshed by each new stack
  -- would otherwise lose its number for X s every time (StyleStartCopy styles it)
  local function CopyCount(rig, layer, button)
    -- the copy's texts above its swipe, as the display's own (BuildSlot): a frame in the copy, made with the copy
    rig.texts = CreateFrame("Frame", nil, layer)
    rig.texts:SetAllPoints(layer)
    rig.texts:SetFrameLevel(layer:GetFrameLevel() + 2)
    rig.count = rig.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    rig.count:SetPoint("CENTER")
    button:SetApplicationCount(rig.count, nil)
  end

  -- a copy's ladder from its button's level b: the clip and the copy b + 1, its swipe b + 2, its texts b + 3, its border
  -- b + 4, the top of a group trigger's copy's band of 5 (Engine.BandCopy). Forbidden in combat: through SafeLevel.
  function Engine.RigLevels(rig, b)
    Engine.SafeLevel(rig.fresh, b + 1)
    Engine.SafeLevel(rig.layer, b + 1)
    Engine.SafeLevel(rig.cd, b + 2)
    Engine.SafeLevel(rig.texts, b + 3)
    Engine.BorderLevels(rig)
  end

  -- Start: container "A" in the display's Stack Count gates with one slot on the display's aura. Its button
  -- holds the gate text, the clip open below X, the copy in it (the live icon and swipe, fed by the game
  -- like the display's own; a texture; a plain text) and the group; the display's gate "an" hangs on the
  -- same text. All of it in initializeFrame, before the game guards the button.
  local function BuildStartSlot(o, region, plan, spec)
    local host, gates = o.host, o.gates
    if not (host and gates and gates.le and gates.an) then return nil end
    local cA = CreateFrame("AuraContainer", nil, gates.le, "CustomAuraContainerTemplate")
    cA:SetPoint("TOPLEFT", host, "TOPLEFT")
    cA:SetFrameLevel(host:GetFrameLevel())
    local rig = { container = cA }
    local ok, button = pcall(cA.AddAuraSlot, cA, ANIM_KEY, plan.filterString, {
      candidateFilters = plan.candidate,
      initializeFrame = function(button)
        button:ClearAllPoints()
        button:SetAllPoints(host)
        button:SetFrameLevel(cA:GetFrameLevel())
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
        rig.button = button
        local layer = CopyLayer(rig, button)
        if o.isPic then
          rig.pic = layer:CreateTexture(nil, "ARTWORK")
          rig.pic:SetAllPoints(layer)
          pcall(rig.pic.SetSnapToPixelGrid, rig.pic, false)
          pcall(rig.pic.SetTexelSnappingBias, rig.pic, 0)
        elseif o.isText then
          rig.text = layer:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        else
          CopyIcon(rig, layer, button)
        end
        if not o.isText then CopyCount(rig, layer, button) end
        -- the display's own drawing: from the text's end to the display's top right (plus the margin)
        local an = gates.an
        an:ClearAllPoints()
        an:SetPoint("BOTTOMLEFT", rig.fs, "BOTTOMRIGHT")
        an:SetPoint("TOPRIGHT", button, "TOPRIGHT", MARGIN, MARGIN)
        NewGroup(rig, button, layer)
        Configure(rig, spec)
      end,
    })
    if not ok or not button or not rig.ag then
      Report(o, "start", ok and "no animation group" or button)
      pcall(cA.Hide, cA)
      o.startBroken = true
      return nil
    end
    rig.filter, rig.pkey, rig.on = plan.filterString, plan.key, true
    o.startRig = rig
    return rig
  end

  local function StyleStartCopy(o, rig, region, data, plan)
    if rig.pic then CopyPictureLook(rig.pic, region, data)
    elseif rig.text then Engine.CopyPlainText(rig.text, region, data, plan, rig.layer)
    elseif rig.icon then
      if o.region then Engine.SlotIcon(rig, rig.button, rig.icon, data) end    -- not a sorted row's copy
      Engine.StyleIconLook(rig.icon, rig.cd, region, data)
      -- the display's border moves with the copy (the display's own is shut while the copy plays)
      Engine.StyleBorders(rig, rig.layer, rig.icon, rig.texts or rig.cd, region, o.borderOn and Engine.BorderSpecs(data) or nil)
    end
    -- the plain sub-texts move with the copy (Engine.DrawPlainSubs; not a group trigger's copy, and Show On: Always
    -- keeps WA's own)
    Engine.DrawPlainSubs(rig, region, data, (not o.copyOf and plan and plan.mode ~= "always") and (rig.texts or rig.layer) or nil,
                         "plain", rig.layer)
    if not rig.count then return end
    -- the stacks' sub-text (%s, alone or with words) as the display draws it (MirrorTexts), hung on the copy so it
    -- moves with it; one with time and stacks waits for the display (its time is the display's duration text)
    local sub, tp
    local roles, plans = Engine.SubTextRoles(data)
    for i, role in pairs(roles) do
      if role == "s" then sub, tp = data.subRegions[i], plans[i] end
    end
    if not sub or Engine.WordsOff(rig, tp, sub) or not Engine.BindLoneCount(rig, rig.count, sub, tp, plan) then
      rig.count:SetAlpha(0)
      return
    end
    Engine.SetAnchors(nil, rig.count, Engine.LayerAnchors(region, StyleShadowText(region, rig.count, sub, true, nil), rig.layer))
    rig.count:SetAlpha(1)                       -- Shown is secret on a count text; Alpha is ours
  end

  -- A sorted row's Start (Dyn.SortedStartTwin): each button of the row's COPY ROW gets, in its initializeFrame,
  -- what the start slot's gets (the gate text, the clip open below X, the live icon, swipe and count in it,
  -- the group handed over), without the display's gate "an": the row's frames shut themselves
  -- (Engine.RowRest). Its gate writes the zero text (ElapsedOptions): the button goes from aura to aura.
  -- The gate is bound once the copy is made and before its group: a copy whose group the game refuses (a
  -- batch made in combat, maybe) still stands in for its shut frame those X s, at rest, as one not handed over
  -- does (rig.err says why; rig.ag nil). One without its gate is never seen: no group then.
  function Engine.RowStartRig(button, spec)
    local rig = { button = button, zero = true }
    local layer = CopyLayer(rig, button)
    CopyIcon(rig, layer, button)
    CopyCount(rig, layer, button)
    local ok, zero = BindElapsed(button, rig.fs, spec.x, true)
    if not ok then return rig end
    rig.x, rig.zeroText = spec.x, zero
    local okG, err = pcall(NewGroup, rig, button, layer)
    if not okG then rig.ag, rig.err = nil, err; return rig end
    Configure(rig, spec)
    return rig
  end

  -- A sorted row's frame with a Start, in its initializeFrame: its own drawing shut while its copy plays, as
  -- the start slot's gate "an" shuts the display's. The frame's one duration text is the elapsed gate (its %p
  -- goes on the text twin, Dyn.SortPlan), and a clip from the text's end to the frame's top right (plus the
  -- margin) holds a body over the frame that takes its icon, swipe, count and static glow, made after it.
  -- Both at the button's level, so the row's levels stay as they are. body, gate, clip and whether the gate
  -- writes the zero text; nil when the game takes no elapsed text (the frame is drawn as without a Start).
  function Engine.RowRest(button, spec)
    local fs = GateText(button, button)
    local ok, zero = BindElapsed(button, fs, spec.x, true)
    if not ok then return nil end
    local lv = button:GetFrameLevel()
    local rest = CreateFrame("Frame", nil, button)
    rest:SetClipsChildren(true)
    rest:SetPoint("BOTTOMLEFT", fs, "BOTTOMRIGHT")
    rest:SetPoint("TOPRIGHT", button, "TOPRIGHT", MARGIN, MARGIN)
    rest:SetFrameLevel(lv)
    local body = CreateFrame("Frame", nil, rest)
    body:SetAllPoints(button)
    body:SetFrameLevel(lv)
    return body, fs, rest, zero
  end

  -- a copy row's frame in the row's look (Dyn.StyleSortedFrame; ctx: the row's, from its first child): as the
  -- start slot's copy, with the row's border just above the copy's texts (which lie above its swipe)
  function Engine.StyleRowCopy(rig, ctx)
    StyleStartCopy({ borderOn = ctx.borderOn }, rig, ctx.region, ctx.data, ctx.plan)
    Engine.BorderLevels(rig)
  end
  Engine.ConfigureRowRig = Configure             -- at safe time (Dyn.ApplyRowStart)

  -- o: the display's attachment, a look of it (Engine.ApplyVariants) or a member's copy (Engine.ApplyCopies);
  -- data: the look's; unit: o's container's. on = o draws the live aura in its slot. Safe time only.
  function Engine.ApplyStartAnim(o, region, data, plan, unit, on)
    local spec = on and not o.startBroken and Engine.AnimPlan(data, plan).start or nil
    if not spec then Engine.StopStartAnim(o); return false end
    local rig = o.startRig
    if not rig then
      rig = BuildStartSlot(o, region, plan, spec)
      if not rig then Engine.StopStartAnim(o); return false end
    else
      local cA = rig.container
      if rig.filter ~= plan.filterString then cA:SetAuraSlotFilterString(ANIM_KEY, plan.filterString); rig.filter = plan.filterString end
      if rig.pkey ~= plan.key then cA:SetAuraSlotCandidateFilters(ANIM_KEY, plan.candidate); rig.pkey = plan.key end
      Configure(rig, spec)
    end
    -- without its elapsed text "an" would hang on a text nobody writes, and without the hand-over the copy
    -- would only stand still where the display is shut: neither is drawn then
    if not (rig.x and rig.added) then
      Report(o, "start", "the game took no elapsed-time text or animation")
      Engine.StopStartAnim(o)
      return false
    end
    if not rig.on then rig.container:SetAuraSlotEnabled(ANIM_KEY, true); rig.on = true end
    if rig.unit ~= unit then rig.container:SetUnit(unit); rig.unit = unit end
    local okS, err = pcall(StyleStartCopy, o, rig, region, data, plan)
    if not okS then Report(o, "start", err) end
    local h = o.host:GetFrameLevel()
    Engine.SafeLevel(rig.container, h)
    Engine.SafeLevel(rig.button, h)
    Engine.RigLevels(rig, h)
    o.gates.an:SetClipsChildren(true)
    o.anClip = true
    rig.container:Show()
    pcall(rig.container.UpdateAllAuras, rig.container)
    return true
  end

  function Engine.StopStartAnim(o)
    local rig = o.startRig
    if rig then
      if rig.on then pcall(rig.container.SetAuraSlotEnabled, rig.container, ANIM_KEY, false); rig.on = false end
      Unhand(rig, false)
    end
    if o.anClip and o.gates and o.gates.an then o.gates.an:SetClipsChildren(false); o.anClip = false end
  end

  -- Finish: in one of the Missing group's buttons (BuildGroup keeps them), hung on the host's plain rect,
  -- not on the button's (the game lays the button out).
  local function BuildFinishRig(o, button)
    local host = o.host
    local rig = { button = button }
    rig.fs = GateText(button, host)
    rig.fresh = FreshClip(button, host, rig.fs)
    local copy = CreateFrame("Frame", nil, rig.fresh)
    copy:SetAllPoints(host)
    copy:SetAlpha(0)                         -- seen only while the animation plays
    rig.layer = copy
    local h = host:GetFrameLevel()
    Engine.SafeLevel(rig.fresh, h + 3)
    Engine.SafeLevel(copy, h + 4)
    if o.isPic then
      rig.pic = copy:CreateTexture(nil, "ARTWORK")
      rig.pic:SetAllPoints(copy)
    elseif o.isText then
      rig.text = copy:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    else
      rig.icon = copy:CreateTexture(nil, "ARTWORK")
      rig.icon:SetAllPoints(copy)
    end
    for _, t in ipairs({ rig.pic or rig.icon }) do
      pcall(t.SetSnapToPixelGrid, t, false)
      pcall(t.SetTexelSnappingBias, t, 0)
    end
    NewGroup(rig, button, copy)
    return rig
  end

  -- the copy looks like the Missing clip's underlay (part: the plan or the composite's missing part), with the
  -- border of a group trigger's copy that draws one there (Engine.CopyUnderBorder)
  local function StyleFinishCopy(o, rig, region, data, part)
    if rig.pic then CopyPictureLook(rig.pic, region, data)
    elseif rig.text then Engine.CopyPlainText(rig.text, region, data, part, rig.layer)
    elseif rig.icon then
      local t = rig.icon
      local tex = DisplayTexture(data, part.firstId)
      if type(tex) == "string" and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(tex) then
        t:SetAtlas(tex)
      else
        t:SetTexture(tex)
      end
      t:SetTexCoord(region.icon:GetTexCoord())
      pcall(t.SetDesaturation, t, data.desaturate and 1 or 0)
      local col = data.color or { 1, 1, 1, 1 }
      t:SetVertexColor(col[1] or 1, col[2] or 1, col[3] or 1, col[4] or 1)
      if o.underBorderOn or rig.borders then
        Engine.StyleBorders(rig, rig.layer, t, nil, region, o.underBorderOn and Engine.BorderSpecs(data) or nil)
      end
    end
    -- the plain sub-texts go with the copy, as the Missing clip draws them (not a group trigger's copy's)
    Engine.DrawPlainSubs(rig, region, data, (not o.copyOf) and rig.layer or nil, "plain", rig.layer)
  end

  -- o: the display's attachment or a member's copy, with its Missing group built (EnsureGroup). on = o
  -- draws a Missing part. Rigs are made when first wanted, in each of the group's buttons. Safe time only.
  function Engine.ApplyFinishAnim(o, region, data, plan, on)
    local spec = on and Engine.AnimPlan(data, plan).finish or nil
    if not spec then
      for _, rig in pairs(o.finRigs or {}) do if rig then Unhand(rig, true) end end
      return false
    end
    o.finRigs = o.finRigs or {}
    local part = (plan.parts and plan.parts.missing) or plan
    for _, b in ipairs(o.groupButtons or {}) do
      local rig = o.finRigs[b]
      if rig == nil then
        local ok, r = pcall(BuildFinishRig, o, b)
        if not (ok and r) then Report(o, "finish", r) end
        rig = (ok and r) or false              -- not tried again on this button
        o.finRigs[b] = rig
      end
      if rig then
        local okS, err = pcall(StyleFinishCopy, o, rig, region, data, part)
        if not okS then Report(o, "finish", err) end
        Configure(rig, spec)
      end
    end
    return true
  end
end

-- Whether an element of WA's own that the engine hides shows something now that the game does not draw in its place, by the
-- conditions WA applies itself that are true: a text with other words than the aura's time and stacks, a glow switched on
-- where a condition the engine draws as a look, before it in the list, switches it off. tag: its data entry (Engine.SubTag).
function Engine.ShowsOther(region, tag)
  local data, at = region.id and WA.GetData(region.id), nil
  for i, sub in ipairs(type(data) == "table" and type(data.subRegions) == "table" and data.subRegions or {}) do
    if sub == tag then at = i; break end
  end
  local ok, active = pcall(WA.GetActiveConditions, region.id, region.cloneId or "")
  if not (at and ok and type(active) == "table") then return false end
  local plan = data.uid and decided[data.uid] or nil
  local used = plan and plan.lookConds or {}
  local words, off, lit = nil, false, false
  for ci, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
    for _, chg in ipairs(type(c) == "table" and type(c.changes) == "table" and c.changes or {}) do
      local key = type(chg) == "table" and type(chg.property) == "string" and chg.property:match("^sub%." .. at .. "%.(.+)$")
      if key == "text_text" and active[ci] then words = chg.value
      elseif key == "glow" and used[ci] then off = off or not chg.value
      elseif key == "glow" and active[ci] then lit = off and chg.value and true or false end
    end
  end
  if tag.type == "subglow" then return lit end
  if words ~= nil then return Engine.OwnWords(data, words) end
  return Engine.ReadsAuraOnly(data, nil, tag.text_text) == false
end

-- A condition WA applies itself switches a text or a glow on by WA's own setter (SetVisible), also when it is undone:
-- one the engine draws or keeps hidden (att.mirrored) then stood there too, a text with its bare words beside the game's,
-- until WA laid the display out again. It goes out again at once, unless it shows what the game does not draw there
-- (Engine.ShowsOther; in a row the game packs or sorts it would stand beside the row); asked again as a condition changes
-- the words of one switched on (sub.foreverOn). WA's modify makes a text's setters anew, so each time it is hidden
-- (Engine.OnLayout, after every modify) they are looked at. The frames are pooled: sub.foreverHider is the display that hid
-- it last, and only while the frame is still that display's (Engine.MarkedSub).
function Engine.KeepHidden(att, sub, tag)
  if type(tag) ~= "table" or (tag.type ~= "subtext" and tag.type ~= "subglow" and not ((att.sided or att.dynHidden) and tag.type == "subborder")) then return end
  sub.foreverHider, sub.foreverOn = att, nil
  local set, change = sub.SetVisible, sub.ChangeText
  if type(set) ~= "function" or set == sub.foreverSetVisible then return end
  sub.foreverSetVisible = function(self, visible, ...)
    set(self, visible, ...)
    local a = self.foreverHider
    self.foreverOn = nil
    if not (a and a.active and (visible or a.offOf)) then return end
    for ri, t in pairs(a.mirrored or {}) do
      if Engine.MarkedSub(a.region, ri, t) == self then
        -- one the game draws on each side of an Always icon: its copy for the absent aura is on while WA has its own on (Engine.ApplySides)
        local two = a.offOf and a.offOf[t]
        if two then two.sw:SetShown(visible and true or false) end
        if not visible then return end
        self.foreverOn = true
        if two or a.dynHidden or not Engine.ShowsOther(a.region, t) then self:SetShown(false) end
        return
      end
    end
  end
  sub.SetVisible = sub.foreverSetVisible
  if type(change) ~= "function" then return end
  function sub.ChangeText(self, ...)
    change(self, ...)
    if self.foreverOn then self:SetVisible(true) end
  end
end

local function SetMirroredShown(att, shown)
  if not att.mirrored then return end
  for ri, tag in pairs(att.mirrored) do
    local sub = Engine.MarkedSub(att.region, ri, tag)   -- the frame WA has for it now (MirrorTexts)
    if sub and sub.SetShown and (not shown or Engine.SubNow(att.region, ri, tag)) then sub:SetShown(shown) end
    if sub and not shown then Engine.KeepHidden(att, sub, tag) end
    -- (its copy for the absent aura: WA's modify has let the frame go and taken it anew, which its own setter could not tell)
    local two = not shown and att.offOf and att.offOf[tag]
    if two then Engine.OffShown(att, two) end
  end
end

function Engine.OnLayout(region)          -- after every ApplyFrameLevel (Expand/modify/group/anchor)
  local att = attachments[region]
  if not (att and att.active) then return end
  SetMirroredShown(att, false)
  if att.isBar then SetBarVisuals(region, false)
  elseif att.isTex then SetTexVisuals(region, false)
  elseif att.isPic then SetPicVisuals(region, false)
  elseif att.isMotion then Engine.SetMotionVisuals(region, false)
  elseif att.isModel then Engine.SetModelVisuals(region, false)
  elseif att.isText then SetTextVisuals(region, false)
  elseif (att.kind == "group" or att.kind == "composite" or (att.sided and att.sided.offs[0])) and region.icon then region.icon:Hide() end
  if att.kind == "composite" and att.want and att.want.parts and att.want.parts.found and region.icon then region.icon:Hide() end
end

local function InPreview()
  return (WA.IsPaused and WA.IsPaused()) or (WA.IsOptionsOpen and WA.IsOptionsOpen())
end

local function DisableKind(att, kind)
  local c = att.container
  if kind == "copies" then
    for _, set in ipairs({ "copies", "fcopies" }) do
      for _, cp in pairs(att[set] or {}) do cp.ok = false; Engine.DisableCopy(cp) end
    end
    if att.copyRoot then att.copyRoot:Hide() end
    att.emptySet, att.emptyOnly = nil, nil          -- in att.mirrored still: TurnOff gives them back, a new look its own
    return
  end
  -- the Found slot: also a composite's Found part (it stayed drawing when a composite lost its Found part)
  if (kind == "slot" or kind == "composite") and att.slotBuilt then pcall(c.SetAuraSlotEnabled, c, KEY, false) end
  if kind == "slot" then DisablePresentClip(att); Engine.StopStartAnim(att) end
  -- the Missing clip: also a refresh icon's (a slot plan with a missing part)
  if (kind == "group" or kind == "composite" or kind == "slot") and att.groupBuilt then
    pcall(c.SetAuraGroupEnabled, c, KEY, false)
    if att.shadows.clip then att.shadows.clip:Hide() end
  end
  if kind == "composite" then
    DisablePresentClip(att)
    for key, rs in pairs(att.rslots or {}) do
      pcall(c.SetAuraSlotEnabled, c, key, false)
      if rs.clip then pcall(rs.clip.Hide, rs.clip) end
    end
  end
end

---------------------------------------------------------------------------- time left (composite plans)
-- "Less than X s left" without reading the time. Each Remaining Time part gets its own slot on the same
-- aura. The slot's duration text is handed a Step colour curve over the remaining duration (visible
-- below X, alpha 0 above) and a text that is only the display's icon as an inline texture, so the icon
-- appears and disappears with the curve. The game evaluates the curve; nothing of ours reads it. A
-- second slot on the same aura carries the %p countdown with the same curve. Proven in game 2026-09-27
-- (Serpent Sting on a mob, in combat, ForeverDevInfo /fdremain).
local REMAIN_EPS = 0.001

local function RemainCurve(op, x, r, g, b, a)
  local cc = C_CurveUtil.CreateColorCurve()
  cc:SetType(Enum.LuaCurveType.Step)          -- a point rules from its own x on ("exact matches promote")
  local on, off = CreateColor(r, g, b, a), CreateColor(r, g, b, 0)
  if op == "<" then
    if x > 0 then cc:AddPoint(0, on); cc:AddPoint(x, off) else cc:AddPoint(0, off) end
  elseif op == "<=" then
    cc:AddPoint(0, on); cc:AddPoint(x + REMAIN_EPS, off)
  elseif op == ">" then
    cc:AddPoint(0, off); cc:AddPoint(x + REMAIN_EPS, on)
  else -- ">="
    if x > 0 then cc:AddPoint(0, off); cc:AddPoint(x, on) else cc:AddPoint(0, on) end
  end
  return cc
end

-- The display's icon as inline text, with WA's zoom (the icon's texcoords) and colour.
local TEXCOORD_UNITS = 1024
local function IconMarkup(tex, w, h, region, col)
  if type(tex) == "string" and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(tex) then
    return ("|A:%s:%d:%d|a"):format(tex, h, w)
  end
  local ulx, uly, _, lly, urx = region.icon:GetTexCoord()
  local function u(v) return math.floor((tonumber(v) or 0) * TEXCOORD_UNITS + 0.5) end
  local function c(v) return math.floor(math.max(0, math.min(1, tonumber(v) or 1)) * 255 + 0.5) end
  return ("|T%s:%d:%d:0:0:%d:%d:%d:%d:%d:%d:%d:%d:%d|t"):format(tostring(tex), h, w,
    TEXCOORD_UNITS, TEXCOORD_UNITS, u(ulx), u(urx), u(uly), u(lly), c(col[1]), c(col[2]), c(col[3]))
end

-- The WA sub-text that shows the time left, if the display has one (same rule as MirrorTexts).
local function CountdownSub(data)
  for _, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subtext" and sub.text_visible ~= false and Trim(sub.text_text) == "%p" then return sub end
  end
end

-- The sub-text drawn on the button's duration text, if the display has one: a lone %p, or time and stacks
-- in one text that is drawn (not one whose stacks an earlier '%s' took: Engine.SubTextRoles, as MirrorTexts).
function Engine.UsesDurationText(data)
  local roles = Engine.SubTextRoles(data)
  for i, sub in ipairs(data.subRegions or {}) do
    if roles[i] == "p" or roles[i] == "pair" then return Trim(sub.text_text), roles[i] end
  end
end

local function BuildRemainSlot(att, key, part)
  local host, c = att.host, att.container
  local rs = {}
  local ok, button = pcall(c.AddAuraSlot, c, key, part.filterString, {
    candidateFilters = part.candidate,
    initializeFrame = function(button)
      -- Runs synchronously inside AddAuraSlot, BEFORE DenyTaintedAccessWhenAurasAreSecret is applied.
      button:ClearAllPoints()
      button:SetAllPoints(host)
      button:SetFrameLevel(c:GetFrameLevel())
      pcall(button.SetMouseClickEnabled, button, false)
      pcall(button.EnableMouseMotion, button, false)
      rs.fs = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      rs.fs:SetPoint("CENTER")
      pcall(rs.fs.SetWordWrap, rs.fs, false)
    end,
  })
  if not ok or not button or not rs.fs then
    WA.prettyPrint(("%s: engine time-left slot failed: %s"):format(tostring(att.region.id), tostring(button)))
    att.broken = true
    return nil
  end
  rs.button, rs.filter, rs.pkey = button, part.filterString, part.key
  return rs
end

-- A display that shows its icon both while the aura is missing and while it runs out lets the user pick
-- where the static glow goes (data.foreverEngineGlowPart: "both" | "remaining" | "missing").
local function GlowParts(data, plan)
  local g = GlowSpec(data)
  if not g then return nil, nil end
  local both = plan.parts.missing and #plan.parts.remaining > 0
  local where = both and data.foreverEngineGlowPart or "both"
  return (where ~= "remaining") and g or nil, (where ~= "missing") and g or nil
end

function Engine.HasGlowPartChoice(data)
  local plan = Engine.Classify(data)
  return plan and ((plan.parts and plan.parts.missing and #plan.parts.remaining > 0) or plan.missingPart)
         and GlowSpec(data) ~= nil or false
end

-- A refresh icon: which of its two parts glow (the user's Glow choice): the icon for the absent aura,
-- and the live aura (in the look of its first stack range).
function Engine.RefreshGlows(data, ldata)
  local where = GlowSpec(data) and data.foreverEngineGlowPart or "both"   -- as HasGlowPartChoice offers it
  return (GlowSpec(data) ~= nil and where ~= "remaining"), (GlowSpec(ldata) ~= nil and where ~= "missing")
end

-- Late clip: an animated glow that appears when X seconds are left (clip geometry proven 2026-09-28,
-- /fdlate). The engine fills a StatusBar by the aura's remaining time (SetDurationBar); with the aura's
-- total duration known, the bar is K px per second wide and placed so the fill edge passes a fixed point
-- exactly when X seconds are left, and the clip spans from the fill edge to that point: zero wide above X,
-- open below. The bar must live in the aura button, but the clip must NOT: aura buttons carry
-- UntrustedScriptExecution, which stops every script of their children, so an OnUpdate-driven glow never
-- moves there. The clip is a child of our present clip instead (closed while the aura is absent) and only
-- ANCHORS to the fill; DisableUntrustedLayoutScriptsTemplate makes that anchor legal.
local LATE_K = 2000   -- px per second

local function BuildLateSlot(att, key, part, x, total, region)
  local host, c = att.host, att.container
  local ls = {}
  local ok, button = pcall(c.AddAuraSlot, c, key, part.filterString, {
    candidateFilters = part.candidate,
    initializeFrame = function(button)
      button:ClearAllPoints()
      button:SetAllPoints(host)
      button:SetFrameLevel(c:GetFrameLevel())
      pcall(button.SetMouseClickEnabled, button, false)
      pcall(button.EnableMouseMotion, button, false)
      local w, h = RegionSize(region)
      local m = AnimatedGlowMargin(w, h, GlowSub(att.data or {}))
      local bar = CreateFrame("StatusBar", nil, button)
      bar:SetSize(total * LATE_K, h + 2 * m)
      bar:SetPoint("LEFT", button, "RIGHT", m - x * LATE_K, 0)
      bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
      bar:SetStatusBarColor(0, 0, 0, 0)
      bar:SetAlpha(0)                               -- never drawn: only its fill edge serves as an anchor
      bar:SetFrameLevel(button:GetFrameLevel())
      local dirs = Enum and Enum.StatusBarTimerDirection
      button:SetDurationBar(bar, { direction = dirs and dirs.RemainingTime })
      -- outside the button (scripts run there), anchored to the fill inside it
      local clip = CreateFrame("Frame", nil, att.pclip, "DisableUntrustedLayoutScriptsTemplate")
      clip:SetClipsChildren(true)
      clip:SetFrameLevel(att.pclip:GetFrameLevel() + 1)
      clip:SetPoint("TOPLEFT", bar:GetStatusBarTexture(), "TOPRIGHT")
      clip:SetPoint("BOTTOMRIGHT", bar, "BOTTOMLEFT", x * LATE_K, 0)
      ls.bar, ls.clip, ls.m = bar, clip, m
    end,
  })
  if not ok or not button or not ls.clip then
    WA.prettyPrint(("%s: engine late glow failed: %s"):format(tostring(att.region.id), tostring(button)))
    return nil
  end
  ls.button, ls.filter, ls.pkey, ls.x, ls.total = button, part.filterString, part.key, x, total
  return ls
end

-- Slot keys: feR<i> = the icon of Remaining Time part i, feG<i> = its static glow, feT<i> = its %p countdown,
-- feL<i> = its late clip (animated glow), feP<i>.<n> = plain sub-text n (Engine.PlainSubs) of the part's icon.
local LEVEL_OF = { R = 0, G = 1, T = 2, L = 3, P = 2 }
local function EnsureComposite(att, region, data, plan)
  local c = att.container
  att.data = data
  local missingGlow, remainGlow = GlowParts(data, plan)
  local glow = remainGlow
  if plan.parts.missing then
    local w, h = RegionSize(region)
    if not EnsureGroup(att, region, plan.parts.missing, ClipMargin(w, h, data, missingGlow)) then return false end
  else
    DisableKind(att, "group")
  end
  -- Found + time left: the Found slot draws the live aura as in a single plan
  if plan.parts.found then
    local f = plan.parts.found
    if not att.slotBuilt then
      if not BuildSlot(att, region, f) then return false end
      att.slotFilter, att.slotKey = f.filterString, f.key
    else
      if att.slotFilter ~= f.filterString then c:SetAuraSlotFilterString(KEY, f.filterString); att.slotFilter = f.filterString end
      if att.slotKey ~= f.key then c:SetAuraSlotCandidateFilters(KEY, f.candidate); att.slotKey = f.key end
      c:SetAuraSlotEnabled(KEY, true)
    end
  elseif att.slotBuilt then
    pcall(c.SetAuraSlotEnabled, c, KEY, false)
  end
  att.rslots = att.rslots or {}
  local used = {}
  local withText = CountdownSub(data) ~= nil and not plan.parts.found
  local late = plan.parts.lateTotal
  -- one time-left part gets the animated glow: its late clip sits in the present clip of that part's aura
  local lateIdx
  if glow and late then
    for i, rp in ipairs(plan.parts.remaining) do
      if (rp.op == "<" or rp.op == "<=") and rp.x < late then lateIdx = i; break end
    end
  end
  if lateIdx then
    local w, h = RegionSize(region)
    local part = plan.parts.remaining[lateIdx].part
    att.pclipShown = EnsurePresentClip(att, region, part, AnimatedGlowMargin(w, h, GlowSub(data)))
    if not att.pclipShown then lateIdx = nil end
  end
  if not lateIdx then DisablePresentClip(att) end
  att.lateActive = lateIdx ~= nil
  for i, rp in ipairs(plan.parts.remaining) do
    local keys = {}
    if not plan.parts.found then keys[#keys + 1] = "feR" .. i end
    local animated = i == lateIdx
    if animated then
      keys[#keys + 1] = "feL" .. i
    elseif glow then
      keys[#keys + 1] = "feG" .. i
    end
    if withText then keys[#keys + 1] = "feT" .. i end
    -- each plain sub-text of the part's icon: the duration text of a slot of its own (ApplyCompositeLook), so it
    -- shows only while the icon does, by the part's curve
    if not plan.parts.found then
      for _, p in ipairs(Engine.PlainSubs(region, data)) do keys[#keys + 1] = ("feP%d.%d"):format(i, p.i) end
    end
    for _, key in ipairs(keys) do
      used[key] = true
      local rs = att.rslots[key]
      -- a late clip is built for one X and total: rebuild when they change
      if rs and key:sub(3, 3) == "L" and (rs.x ~= rp.x or rs.total ~= late) then
        pcall(c.RemoveAuraSlot, c, key)
        StopAnimatedGlow(rs.glowHolder)
        if rs.clip then pcall(rs.clip.Hide, rs.clip) end
        att.rslots[key], rs = nil, nil
      end
      if not rs then
        if key:sub(3, 3) == "L" then rs = BuildLateSlot(att, key, rp.part, rp.x, late, region)
        else rs = BuildRemainSlot(att, key, rp.part) end
        if not rs then return false end
        att.rslots[key] = rs
      else
        if rs.filter ~= rp.part.filterString then c:SetAuraSlotFilterString(key, rp.part.filterString); rs.filter = rp.part.filterString end
        if rs.pkey ~= rp.part.key then c:SetAuraSlotCandidateFilters(key, rp.part.candidate); rs.pkey = rp.part.key end
        c:SetAuraSlotEnabled(key, true)
      end
      if rs.clip then pcall(rs.clip.Show, rs.clip) end
    end
  end
  for key, rs in pairs(att.rslots) do
    if not used[key] then
      pcall(c.SetAuraSlotEnabled, c, key, false)
      if rs.glowHolder then StopAnimatedGlow(rs.glowHolder) end
      if rs.clip then pcall(rs.clip.Hide, rs.clip) end
    end
  end
  att.rslotsUsed = used
  return true
end

-- Blizzard's aura containers and buttons are forbidden to addon code while auras are secret (a login in
-- combat, for one), even to look a method up: their levels wait for the next layout then.
function Engine.SafeLevel(obj, level)
  if obj then pcall(function() obj:SetFrameLevel(level) end) end
end

-- The levels inside a host from the host's own (h): the containers and the Missing clip at h, the present
-- clip at h + 2 and its glows at h + 4 (as an 'All' copy's one glow outside both parts), the start animation's
-- slot (Engine.RigLevels: its copy h + 1, swipe h + 2, texts h + 3, border h + 4). A slot's own swipe, texts
-- and border (h + 1, h + 2, h + 3) follow its button. a: a display (ApplyEngineFrameLevels) or a member's copy
-- (Engine.BandCopy).
function Engine.HostLevels(a, h)
  Engine.SafeLevel(a.container, h)
  Engine.SafeLevel(a.shadows.clip, h)
  Engine.SafeLevel(a.container2, h)
  Engine.SafeLevel(a.pclip, h + 2)
  for _, k in ipairs(PGLOW_KEYS) do
    if a.pclip then Engine.SafeLevel(a[k], Engine.GlowLevel(a, h + 4)) end
  end
  Engine.SafeLevel(a.aglow, Engine.GlowLevel(a, h + 4))
  if a.shadows.clip then Engine.SafeLevel(a.mglowHolder, Engine.GlowLevel(a, h + 2)) end
  Engine.SafeLevel(a.shadows.utexts, h + 2)                  -- a Model's texts in the Missing clip, above the model
  -- the border in the Missing clip (Engine.CopyUnderBorder), above the clip's icon and texts, under its glow
  if a.shadows.clip and a.underBorders then
    for _, b in ipairs(a.underBorders.borders or {}) do Engine.SafeLevel(b.frame, h + 1) end
  end
  local rig = a.startRig                                     -- the start animation's slot (Engine.ApplyStartAnim)
  if rig then
    Engine.SafeLevel(rig.container, h)
    Engine.SafeLevel(rig.button, h)
    Engine.RigLevels(rig, h)
  end
end

-- WA's own elements of a display that the engine leaves to WA (a text it does not draw, the border) at base + index + 4:
-- with the host at base + 2 (WA's region at base + 1), sub-element i lies at host + i + 2, above the engine's swipe
-- (host + 1), texts (host + 2) and border (host + 3), as WA's sub-elements lie above its cooldown. The engine's glow
-- takes the level WA's own glow would have (Engine.GlowLevel), so they keep WA's order against it.
-- With stacked copies of a group trigger as far above the top copy's band (Engine.BandTop), so they stay above every
-- copy as they were above the one copy before.
-- One that WA lists before its Background lies behind the display (a plate under the icon): left where WA put it.
function Engine.SubRegionLevels(att, region, base)
  if not region.subRegions then return end
  local lift, back = Engine.BandTop and Engine.BandTop(att) or 0, 0
  for index, sub in pairs(region.subRegions) do if sub.type == "subbackground" then back = index end end
  for index, sub in pairs(region.subRegions) do
    if index > back and sub.SetFrameLevel then sub:SetFrameLevel(math.min(base + index + 4 + lift, 10000)) end
  end
end

local function SetRemainLevels(att)
  if not (att.rslots and att.container and att.host) then return end
  local base = att.host:GetFrameLevel()                -- the container's level (ApplyEngineFrameLevels)
  -- beside a Found part, the static glow of the last seconds above its swipe, texts and border (base + 1 to + 3), as
  -- WA's glow lies above its texts and border; without one just above the time-left icon, under its countdown
  local found = att.want and att.want.parts and att.want.parts.found
  for key, rs in pairs(att.rslots) do
    local letter = key:sub(3, 3)
    Engine.SafeLevel(rs.button, base + ((letter == "G" and found) and 4 or (LEVEL_OF[letter] or 0)))
    -- the late clip hangs on the aura button's bar and is forbidden to us while an aura is shown (even
    -- GetFrameLevel): its levels come from the present clip, which is ours to ask, and are best effort
    if rs.clip and att.pclip then
      local pl = base + 2                                -- the present clip's level (ApplyEngineFrameLevels)
      pcall(rs.clip.SetFrameLevel, rs.clip, pl + 1)
      if rs.glowHolder then pcall(rs.glowHolder.SetFrameLevel, rs.glowHolder, pl + 2) end
    end
  end
end

local function ApplyCompositeLook(att, region, data, plan)
  local missingGlow, remainGlow = GlowParts(data, plan)
  if plan.parts.missing then ApplyUnderlayLook(att, region, data, plan.parts.missing, not missingGlow) end
  if plan.parts.found then
    -- the Found slot looks like a single Found plan, but its glow belongs to the time-left part
    ApplySlotLook(att, region, data, { mode = "active", filterString = plan.parts.found.filterString, noGlow = true,
                                       firstId = plan.parts.found.firstId })
    StopAnimatedGlow(att.pglow)
    if att.shadows.glow then att.shadows.glow:Hide() end
  end
  local glowSub = GlowSub(data)
  for i, rp in ipairs(plan.parts.remaining) do
    local ls = att.rslotsUsed["feL" .. i] and att.rslots["feL" .. i]
    if ls and glowSub and remainGlow then
      if not ls.glowHolder then
        ls.glowHolder = CreateFrame("Frame", nil, ls.clip)
        ls.glowHolder:SetAllPoints(att.host)
      end
      if att.pclip then pcall(ls.glowHolder.SetFrameLevel, ls.glowHolder, att.pclip:GetFrameLevel() + 2) end
      local gw, gh = RegionSize(region)
      if not StartAnimatedGlow(ls.glowHolder, glowSub, gw, gh) then StopAnimatedGlow(ls.glowHolder) end
    elseif ls then
      StopAnimatedGlow(ls.glowHolder)
    end
  end
  local w, h = RegionSize(region)
  local col = data.color or { 1, 1, 1, 1 }
  local property = (Enum.DurationTextBindingProperty and Enum.DurationTextBindingProperty.RemainingDuration) or 0
  local psub = CountdownSub(data)
  for i, rp in ipairs(plan.parts.remaining) do
    local ri = att.rslots["feR" .. i]
    if ri then
      ri.fs:SetFont(STANDARD_TEXT_FONT, 12, "")
      ri.button:SetDurationText(ri.fs, {
        textFormat = { formatString = IconMarkup(DisplayTexture(data, rp.part.firstId), w, h, region, col), components = {} },
        textColor = { curve = RemainCurve(rp.op, rp.x, 1, 1, 1, col[4] or 1), property = property },
      })
    end
    local rg = att.rslotsUsed["feG" .. i] and att.rslots["feG" .. i]
    local g = remainGlow
    if rg and g then
      local gw, gh = GlowSize(w, h, g)
      local u = TEXCOORD_UNITS
      rg.fs:SetFont(STANDARD_TEXT_FONT, 12, "")
      rg.fs:ClearAllPoints()
      rg.fs:SetPoint("CENTER", att.host, "CENTER", g[6], g[7])
      rg.button:SetDurationText(rg.fs, {
        textFormat = { formatString = ("|T%s:%d:%d:0:0:%d:%d:%d:%d:%d:%d:%d:%d:%d|t"):format(GLOW_TEX, gh, gw, u, u,
          math.floor(GLOW_TC[1] * u + 0.5), math.floor(GLOW_TC[2] * u + 0.5), math.floor(GLOW_TC[3] * u + 0.5),
          math.floor(GLOW_TC[4] * u + 0.5), math.floor(g[1] * 255 + 0.5), math.floor(g[2] * 255 + 0.5),
          math.floor(g[3] * 255 + 0.5)), components = {} },
        textColor = { curve = RemainCurve(rp.op, rp.x, 1, 1, 1, g[4]), property = property },
      })
    end
    local rt = att.rslotsUsed["feT" .. i] and att.rslots["feT" .. i]
    if rt and psub then
      StyleShadowText(region, rt.fs, psub, false, att)
      local tc = psub.text_color or { 1, 1, 1, 1 }
      rt.button:SetDurationText(rt.fs, {
        textColor = { curve = RemainCurve(rp.op, rp.x, tc[1] or 1, tc[2] or 1, tc[3] or 1, tc[4] or 1), property = property },
      })
    end
    -- the plain sub-texts of the part's icon: their words as the format string, in their colour by the curve
    for _, p in ipairs(plan.parts.found and {} or Engine.PlainSubs(region, data)) do
      local key = ("feP%d.%d"):format(i, p.i)
      local rp2 = att.rslotsUsed[key] and att.rslots[key]
      if rp2 then
        local ok, err = pcall(function()
          StyleShadowText(region, rp2.fs, p.sub, false, att)
          Engine.PlainWidth(rp2.fs, p.sub)
          local tc = p.sub.text_color or { 1, 1, 1, 1 }
          rp2.button:SetDurationText(rp2.fs, {
            textFormat = { formatString = p.text, components = {} },
            textColor = { curve = RemainCurve(rp.op, rp.x, tc[1] or 1, tc[2] or 1, tc[3] or 1, tc[4] or 1), property = property },
          })
        end)
        if not ok then                                   -- left out (said once), not the look
          pcall(function() att.container:SetAuraSlotEnabled(key, false) end)
          if not att.plainWarned then
            att.plainWarned = true
            WA.prettyPrint(("%s: engine static text failed: %s"):format(tostring(region.id), tostring(err)))
          end
        end
      end
    end
  end
  if not plan.parts.found then MirrorTexts(att, region, data, false) end   -- WA's own %p/%s/%n would read aura state: hidden
  Engine.HidePlainSubs(att, region)                                         -- the parts draw WA's plain texts
  HideStaticDecor(att, region, data, true, true)  -- WA's glow (the clips have it) and the border: hidden
end

---------------------------------------------------------------------------- range gate
-- The alpha itself is owned by ForeverGate.lua (Private.ForeverGate), which also serves the power
-- gates: one wrapper on the region's SetAlpha, so range and "hide while full" combine instead of
-- fighting over the same widget method. Here: sample the range and hand the answer over.
local rangeTicker
local function Gate() return Private.ForeverGate end   -- ForeverGate.lua loads after this file

local function SampleRange(att)
  local ok, r = pcall(C_Spell.IsSpellInRange, att.rangeSpell, att.unit)
  att.inRange = nil
  if ok then att.inRange = r end                     -- true / false / nil, untested: a secret must reach the gate
  if att.gateInstalled then Gate().SetRange(att.region, att.inRange) end
end

local function InstallGate(att)
  if att.gateInstalled then return true end
  if not (Gate() and Gate().SetRange(att.region, nil)) then return false end
  att.gateInstalled = true
  return true
end

local function RemoveGate(att)
  if not att.gateInstalled then return end
  att.gateInstalled, att.inRange = false, nil
  if Gate() then Gate().ClearRange(att.region) end
end

local function RangeTick()
  local any = false
  for _, att in pairs(attachments) do
    if att.active and att.gateInstalled and att.rangeSpell then any = true; SampleRange(att) end
  end
  if not any and rangeTicker then rangeTicker:Cancel(); rangeTicker = nil end
end

local function EnsureRangeTicker()
  if not rangeTicker then rangeTicker = C_Timer.NewTicker(0.2, RangeTick) end   -- upstream's range cadence
end

-- Every way out of "on" (off, preview, a failed engine build) hands the region back the same way.
local soundReported = false

-- How long registering took, for the record (SavedVariables foreverEngine.soundStats): nothing here
-- runs per frame, only when a display's sounds or its spell list change.
local function SoundStats(count, ms)
  local sv = SV()
  if not sv then return end
  sv.foreverEngine = sv.foreverEngine or {}
  local st = sv.foreverEngine.soundStats or {}
  sv.foreverEngine.soundStats = st
  st.runs = (st.runs or 0) + 1
  st.lastCount, st.lastMs = count, math.floor(ms * 100 + 0.5) / 100
  if count > (st.maxCount or 0) then st.maxCount, st.maxCountMs = count, st.lastMs end
end

-- Does the game keep aura sounds over a /reload? The ids of the last session are saved at logout; the
-- first id the game hands out now tells: a counter that went on means the old sounds are still there,
-- so they are removed (they are ours); a counter that started again means the game cleared them, and
-- the old numbers may belong to other addons' new sounds, so they are left alone.
local staleChecked = false
local function CheckStaleSounds(firstNewId)
  if staleChecked then return end
  staleChecked = true
  local sv = SV()
  local fe = sv and sv.foreverEngine
  local old = fe and fe.soundIDs
  if type(old) ~= "table" or #old == 0 then return end
  local maxOld = 0
  for _, sid in ipairs(old) do
    if type(sid) == "number" and sid > maxOld then maxOld = sid end
  end
  if firstNewId > maxOld then
    for _, sid in ipairs(old) do pcall(C_UnitAuras.RemoveAuraSound, sid) end
    fe.soundRegistry = ("kept over a reload: %d old sounds removed"):format(#old)
  else
    fe.soundRegistry = "cleared by the game on reload"
  end
  fe.soundIDs = nil
end

local function ClearSounds(att)
  for _, sid in ipairs(att.soundIDs or {}) do
    pcall(C_UnitAuras.RemoveAuraSound, sid)
  end
  att.soundIDs, att.soundSig, att.soundRouted, att.soundFailSig = nil, nil, nil, nil
  att.soundOwn, att.soundReg, att.soundNames, att.soundHeld = nil, nil, nil, nil     -- (Engine.WatchSounds, Engine.CastSounds)
  Engine.watched[att] = nil
  if att.soundOwed then att.soundOwed.till = GetTime() + 0.1 end
end

-- WeakAuras' own playback of a routed or muted sound (ApplySounds) would play whenever WeakAuras shows or hides the
-- display (as it loads, as you take a target, as its other triggers allow); skip it while engine-driven. A skipped
-- 'On Show' starts no Loop either.
local function HookSoundPlay(att, region)
  if not region.SoundPlay or region.SoundPlay == att.soundWrapper then return end
  local orig = region.SoundPlay
  att.soundWrapper = function(self, options, ...)
    local a = attachments[self]
    if a and a.active and a.soundRouted then
      local d = WA.GetData(self.id)
      local acts = d and d.actions
      if acts and ((options == acts.start and a.soundRouted.start) or (options == acts.finish and a.soundRouted.finish)) then
        if a.soundOwed and options == acts.start then Engine.SayOwed(a) end
        return
      end
    end
    return orig(self, options, ...)
  end
  region.SoundPlay = att.soundWrapper
end

-- Registers a display's sounds with the game (SoundRoutes), on its unit or, for a group trigger, on each
-- member's token (Engine.GroupSounds): at once, also in combat. Outside Engine.SoundSafe the game is asked first
-- (Engine.SoundTaken), before the old sounds go: should it refuse (as it does in a boss fight), the display
-- keeps what it has and waits (soundSig nil: Engine.RetrySounds), except what has to go
-- (RemoveAuraSound is not restricted). WeakAuras plays nothing of a display it does not load (its Load tab), so
-- neither does the game: the sounds are removed and registered again when it loads (Engine.LoadSounds), except
-- for a display loaded only in a fight that has loaded before (Engine.FightLoad; not one only set up for its first
-- fight, Engine.RunStandby). A registration the game refused is tried again by
-- Engine.RetrySounds, or when something changes (soundFailSig: not on every roster change or load scan with the
-- same signature); it is reported once where the game has always taken them (Engine.SoundSafe).
local function ApplySounds(att, region, data, plan)
  local routes = SoundRoutes(plan)
  local api = C_UnitAuras and C_UnitAuras.AddAuraSound and Enum.UnitAuraSoundTrigger
  local ids, idSig = Engine.SoundIds(plan)
  local loaded = not (WA.IsAuraLoaded and region.id) or WA.IsAuraLoaded(region.id) == true
  att.soundLoaded = loaded                                        -- WeakAuras' load state (Engine.LoadSounds)
  att.soundSeen = att.soundSeen or loaded
  if not loaded and att.soundSeen and Engine.FightLoad(data)
     and not (data.load.use_encounter and not data.load.use_combat and Engine.CanWatch(plan)) then loaded = true end
  local want, sig = {}, { plan.unit, idSig }
  if routes and api then
    for _, when in ipairs({ "start", "finish" }) do
      local acts = data.actions and data.actions[when]
      local src = SoundSource(acts)
      if src and routes[when] then
        local channel = (acts.sound_channel and acts.sound_channel ~= "") and acts.sound_channel or "Master"
        want[#want + 1] = { when = when, trigger = routes[when], src = src, channel = channel }
        sig[#sig + 1] = table.concat({ when, routes[when], tostring(src.soundFileName or src.soundFileID), channel }, "/")
      end
    end
  end
  -- muted, since WeakAuras' constant state would play it at load, and with Loop over and over while the display is
  -- loaded: a sound that is set but has no route (a refresh icon's 'On Hide', every sound of an icon shown only for
  -- the time left), one given by Sound Kit ID (the game takes files only), and every sound of a group trigger (also
  -- those it plays: a failed one stays silent). Not on Show On: Always: WeakAuras shows it all the time, so its
  -- sounds, Loop and all, stay its own.
  local mute, tokens = {}, { plan.unit }
  if plan.mode ~= "always" then
    for _, when in ipairs({ "start", "finish" }) do
      local acts = data.actions and data.actions[when]
      if type(acts) == "table" and acts.do_sound and acts.sound then
        local _, why = SoundSource(acts)
        if plan.group or not (routes and routes[when]) or why == "kit" then
          mute[when] = true; sig[#sig + 1] = "mute/" .. when
        end
      end
    end
  end
  att.soundGroup = (plan.group and next(mute)) and true or nil     -- its tokens follow the roster (Engine.RosterSounds)
  if att.soundGroup then
    -- the raid's tokens once the display's copies for the raid are made (at safe time, the first time you are in a
    -- raid; from then on its sounds follow you in and out of raids in combat too): until then it watches your party
    local inRaid = Engine.InRaid() and not (att.raidWanted and not att.raidBuilt)
    local _, toks, _, why = Engine.GroupSounds(data, plan, inRaid)
    tokens = why and {} or toks
    if why then want = {} end
    sig[#sig + 1] = ("tok/%s/%s/%s"):format(table.concat(tokens, ","), tostring(why), Engine.SoundWho(tokens))
  elseif #want > 0 and UNIT_OK[plan.unit] == "group" then
    -- a display on one member's token (party1, raid3): its sounds follow whoever stands behind it, as a group
    -- trigger's do
    sig[#sig + 1] = "who/" .. Engine.SoundWho(tokens)
  end
  att.soundRoster = (att.soundGroup or (#want > 0 and UNIT_OK[plan.unit] == "group")) and true or nil
  if not loaded then
    for _, w in ipairs(want) do mute[w.when] = true end            -- still kept from WeakAuras' load
    want = {}
    sig[#sig + 1] = "unloaded"
  end
  -- on you, by its spells: EverAuras' own while the auras can be read, the game's in a fight (Engine.TurnSounds)
  att.soundYou = (#want > 0 and Engine.CanWatch(plan)) and true or nil
  local own = att.soundYou and not Engine.GameSounds()
  if own then sig[#sig + 1] = "own" end
  sig = table.concat(sig, ";")
  if att.soundSig == sig or att.soundFailSig == sig then return end
  if own or (Engine.soundsAway and #want > 0 and not Engine.BossLock()) then
    -- nothing is registered with the game: EverAuras plays them, or a loading screen is on (soundSig stays nil then, for
    -- Engine.RetrySounds after it). WeakAuras' own playback stays out of it either way
    ClearSounds(att)
    att.soundRouted, att.soundSig = {}, own and sig or nil
    for when in pairs(mute) do att.soundRouted[when] = true end
    for _, w in ipairs(want) do att.soundRouted[w.when] = true end
    HookSoundPlay(att, region)
    if own then Engine.StartWatch(att, region, plan, want, ids) end
    return
  end
  local safe = Engine.SoundSafe()
  if #want > 0 and #ids > 0 and #tokens > 0 and not safe and not Engine.SoundTaken(want[1], tokens, ids[1]) then
    att.soundSig, att.soundFailSig = nil, sig                     -- refused: what it has stays until the game takes them
    if next(mute) then
      -- and what WeakAuras must not play stays muted, also with nothing to keep (the first registration, after the
      -- options or a /reload): a group trigger's every sound, an unrouted one
      att.soundRouted = att.soundRouted or {}
      for when in pairs(mute) do att.soundRouted[when] = true end
      HookSoundPlay(att, region)
    end
    return
  end
  ClearSounds(att)
  att.soundSig, att.soundIDs, att.soundRouted = sig, {}, {}
  if next(mute) then
    for when in pairs(mute) do att.soundRouted[when] = true end
    HookSoundPlay(att, region)
  end
  if #want == 0 then return end
  HookSoundPlay(att, region)
  local t0 = debugprofilestop and debugprofilestop()
  local info = { unitToken = plan.unit, throttleSeconds = 0.5 }   -- one table for the whole run
  local taken, refused = 0, 0
  -- what each registration is for, and the names of its spells, for Engine.CastSounds (not for a list of hundreds of spells)
  att.soundAsk = { want[1], tokens, ids[1] }                      -- (for Engine.SoundTaken)
  local reg = not plan.nameless and { on = {}, tok = {}, spell = {}, ask = att.soundAsk } or nil
  att.soundReg, att.soundNames = reg, reg and Engine.SoundNames(ids)
  for _, w in ipairs(want) do
    local okCount = 0
    -- nothing known yet: silent, rather than WeakAuras playing it when the options close
    if #ids == 0 then att.soundRouted[w.when] = true end
    info.outputChannel, info.soundFileName, info.soundFileID = w.channel, w.src.soundFileName, w.src.soundFileID
    local trigger = Enum.UnitAuraSoundTrigger[w.trigger]
    for _, tok in ipairs(tokens) do
      info.unitToken = tok
      for _, id in ipairs(ids) do
        info.spellID = id
        local ok, sid = pcall(C_UnitAuras.AddAuraSound, trigger, info)
        if ok and not issecretvalue(sid) and type(sid) == "number" then
          local n = #att.soundIDs + 1
          att.soundIDs[n] = sid
          if reg then reg.on[n], reg.tok[n], reg.spell[n] = w, tok, id end
          okCount = okCount + 1
          if okCount == 1 then CheckStaleSounds(sid) end
        else
          if ok and issecretvalue(sid) then pcall(C_UnitAuras.RemoveAuraSound, sid) end   -- an id it cannot keep
          local ex = plan.group and UnitExists(tok)
          if plan.group and not issecretvalue(ex) and not ex then
            -- a member's token nobody stands behind (raid4..raid40 in a raid of 3): should the game refuse it,
            -- it is no error, and is registered once someone does (Engine.SoundWho in the signature)
          else
            refused = refused + 1
            if safe and not soundReported then
              soundReported = true
              local handler = geterrorhandler and geterrorhandler()
              if handler then handler(("engine (aura sound): %s"):format(ok and ("no sound id for spell " .. id) or tostring(sid))) end
            end
          end
        end
      end
    end
    -- a sound the game took over (for at least one spell) is kept from WeakAuras; otherwise WeakAuras
    -- plays it as before
    if okCount > 0 then att.soundRouted[w.when] = true end
    taken = taken + okCount
  end
  if t0 then SoundStats(#att.soundIDs, debugprofilestop() - t0) end
  -- a failed registration is tried again (Engine.RetrySounds: after combat, a loading screen, a restriction's
  -- change or end): for a display whose sounds to route the game took none of (what is muted does not count); in a
  -- fight, any the game refused although it took the first (all of them again). Not by a roster change or a load
  -- scan that leaves the signature as it is (soundFailSig): in a raid that would be 80 refused calls a time.
  if #ids > 0 and #tokens > 0 and taken == 0 then att.soundSig = nil end
  if refused > 0 and not safe then att.soundSig = nil end
  if att.soundSig == nil then att.soundFailSig = sig end
end

-- WeakAuras' repeat of a looping 'On Show' sound (Loop, Repeat After) it began before the engine took that sound
-- (after a resume, or the options closed, in a fight: WeakAuras draws the display until the fight ends; a sound the
-- game refused in the fight and took after it): its timer plays past the hook on region.SoundPlay, on and on, so it
-- stops once the game plays that sound or the engine mutes it (a Sound Kit ID, an icon shown only for the time left:
-- ApplySounds), after each ApplySounds. WeakAuras' own loop of a sound the game refused (until it takes it), of a
-- Show On: Always display, and of other options (a condition's sound) stays.
function Engine.StopRoutedLoop(att, region, data)
  local acts = type(data) == "table" and data.actions
  if att.soundRouted and att.soundRouted.start and type(acts) == "table" and region.soundRepeatTimer
     and region.soundOptions == acts.start and region.SoundRepeatStop then
    pcall(region.SoundRepeatStop, region)
  end
end

Engine.watched = {}                                              -- att -> region: the displays whose sounds are EverAuras' own now
do
  -- ApplySounds outside Apply (a load scan, a roster change): a bug in it is reported once, as Apply's is.
  local function SoundsAgain(region, att)
    local data = WA.GetData(region.id)
    if not data then return end
    local ok, err = pcall(ApplySounds, att, region, data, att.want)
    if not ok and not soundReported then
      soundReported = true
      local handler = geterrorhandler and geterrorhandler()
      if handler then handler("engine (aura sound): " .. tostring(err)) end
    end
    Engine.StopRoutedLoop(att, region, data)
  end

  -- WeakAuras' load scan: the displays whose load state changed, at once, also in combat. Called as the scan
  -- happens, not a frame later.
  function Engine.LoadSounds()
    if not WA.IsAuraLoaded then return end
    for region, att in pairs(attachments) do
      if att.active and att.want and att.soundLoaded ~= (WA.IsAuraLoaded(region.id) == true) then SoundsAgain(region, att) end
    end
  end

  -- A roster change: a group trigger's sounds follow the members it watches (Engine.SoundTokens), registered again
  -- at once, also in combat, when its tokens changed (you joined or left a raid; with Ignore Self, your raid number
  -- moved) or someone else stands behind one of them (Engine.SoundWho); so do those of a display on one member's
  -- token.
  function Engine.RosterSounds()
    for region, att in pairs(attachments) do
      if att.active and att.want and att.soundRoster then SoundsAgain(region, att) end
    end
  end

  -- The displays whose sounds wait (soundSig nil: refused by the game) are registered again whenever what the game
  -- allows may have changed: after combat, a loading screen, auras turning secret or plain, a restriction's change or
  -- end. In a fight each costs one call should the game still refuse (Engine.SoundTaken).
  function Engine.RetrySounds()
    for i = #Engine.soundStray, 1, -1 do                          -- a test the game would not let go
      if pcall(C_UnitAuras.RemoveAuraSound, Engine.soundStray[i]) then table.remove(Engine.soundStray, i) end
    end
    for region, att in pairs(attachments) do
      if att.active and att.want and att.soundSig == nil then
        att.soundFailSig = nil
        SoundsAgain(region, att)
      end
    end
  end

  -- Is one of the spells (a set) on the unit, by the filter the game draws the display with ('Own Only' too)? nil when that
  -- cannot be read. seen: what a filter found on a unit, for the next display asked about.
  local function OnUnit(unit, plan, set, seen)
    local filter = (plan.missingPart or plan).filterString or "HELPFUL"
    local key = unit .. "/" .. filter
    local there = seen[key]
    if there == nil then
      there = {}
      for i = 1, 200 do
        local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
        if ok and a == nil then break end
        local id
        if ok and not issecretvalue(a) and type(a) == "table" then id = a.spellId end
        if issecretvalue(id) and Engine.IsSafe() then id = 0 end  -- (out of a fight: one that is always secret, none of ours)
        if issecretvalue(id) or id == nil then there = false; break end
        there[id] = true
      end
      seen[key] = there
    end
    if not there then return nil end
    for id in pairs(set) do if there[id] then return true end end
    return false
  end

  -- The sounds of the displays on you, by their spells: out of fights the auras can be read, so EverAuras plays them itself, as an
  -- aura is really gone or new. att.soundOwn: want (the sounds), set (the spells), there (is one of them on you; nil: not known
  -- yet), lost (none of them is there this moment: renewed, or gone for good?).
  function Engine.CanWatch(plan)
    return plan.unit == "player" and not plan.group and not plan.nameless and #(Engine.SoundIds(plan)) > 0
  end

  -- Whether the game has to play them: in a fight, from its very start (Engine.fight, before the lockdown is there), and wherever
  -- else the auras are secret or one of a fight's restrictions holds.
  function Engine.GameSounds()
    return Engine.fight == true or not Engine.SoundSafe()
  end

  local function Sound(w)                                         -- (it ends after five seconds, as the game ends its own)
    local ok, _, handle = pcall(PlaySoundFile, w.src.soundFileName or w.src.soundFileID, w.channel)
    if ok and handle then C_Timer.After(5, function() pcall(StopSound, handle) end) end
  end
  -- As WeakAuras would: not for a display it does not show (another trigger, the Load tab), nor in the options, nor at login.
  local function Play(att, region, trigger)
    att.soundOwed = nil
    if WA.IsOptionsOpen() or Private.SquelchingActions() then return end
    local want = att.soundOwn.want
    if not Engine.DrawnNow(region, att) then att.soundOwed = { trigger = trigger, want = want }; return end
    for _, w in ipairs(want) do
      if w.trigger == trigger then Sound(w) end
    end
  end
  -- WeakAuras runs its On Show (HookSoundPlay): what came or went while it was hidden, if that is what On Show stands for; also in the
  -- moment a fight takes the sounds over (till: ClearSounds), when 'In Combat' shows it.
  function Engine.SayOwed(att)
    local owed = att.soundOwed
    att.soundOwed = nil
    if owed.till and GetTime() > owed.till or WA.IsOptionsOpen() or Private.SquelchingActions() then return end
    for _, w in ipairs(owed.want) do
      if w.when == "start" and w.trigger == owed.trigger then Sound(w) end
    end
  end

  -- sure: an aura that is not there is gone. Else it has a moment to come back, as one that is replaced does.
  local function Look(att, region, seen, sure)
    local own = att.soundOwn
    local there = OnUnit("player", att.want, own.set, seen)
    if there == nil then return end
    if there or own.there ~= true then
      local new = there and own.there == false
      own.there, own.lost = there, nil
      if new then Play(att, region, "Added") end
    elseif sure then
      own.there, own.lost = false, nil
      Play(att, region, "Removed")
    elseif not own.lost then
      own.lost = true
      C_Timer.After(0.4, function()                               -- (longer than a rank seen for the first time takes: QueueSpellbookRefresh)
        if att.soundOwn ~= own or not own.lost then return end
        own.lost = nil
        if not Engine.soundsAway then Look(att, region, {}, true) end
      end)
    end
  end

  local turn                                                      -- what was found on you, for all displays that change hands at once
  function Engine.StartWatch(att, region, plan, want, ids)
    local set = {}
    for _, id in ipairs(ids) do set[id] = true end
    att.soundOwn = { want = want, set = set }
    Engine.watched[att] = region
    if not Engine.soundsAway then att.soundOwn.there = OnUnit("player", plan, set, turn or {}) end
  end

  -- Your auras changed (or may have, over a loading screen).
  function Engine.WatchSounds(sure, now)
    if (Engine.soundsAway and not now) or not next(Engine.watched) then return end
    local seen = {}
    for att, region in pairs(Engine.watched) do Look(att, region, seen, sure) end
  end

  -- A fight starts or ends (fight: true or false), or the auras turn secret or plain without one: the sounds of the displays on you
  -- change hands, at once. An aura that went this very moment is said before that: in the fight nobody could tell.
  function Engine.TurnSounds(fight)
    if fight ~= nil then Engine.fight = fight end
    local game = Engine.GameSounds()
    if game then Engine.WatchSounds(true, fight and Engine.soundsTurn ~= nil) end      -- (soundsTurn: the loading screen itself is over)
    turn = {}
    for region, att in pairs(attachments) do
      if att.active and att.want and att.soundYou and (att.soundOwn ~= nil) == game then SoundsAgain(region, att) end
    end
    turn = nil
  end

  -- A loading screen: the game removes your auras and adds them again. Its sounds wait until two seconds after it; what EverAuras
  -- watches itself is looked at then, and one that did not come back is gone. Those the game would not take back (in a boss
  -- fight) stay where they are.
  function Engine.SoundsAway()
    Engine.soundsTurn = nil                                       -- (the return after the one before: too soon now)
    if Engine.soundsAway then return end
    Engine.soundsAway = true
    local takes = Engine.SoundSafe() or nil                       -- nil: not asked yet
    if Engine.BossLock() then takes = false end
    for _, att in pairs(attachments) do
      if #(att.soundIDs or {}) > 0 then
        if takes == nil then takes = Engine.SoundTaken(unpack(att.soundAsk)) end
        if takes then
          local routed = att.soundRouted
          ClearSounds(att)
          att.soundRouted = routed
        end
      end
    end
  end
  local function Return()
    Engine.soundsTurn, Engine.soundsAway = nil, nil
    Engine.TurnSounds()
    Engine.RetrySounds()
    Engine.WatchSounds()
  end
  function Engine.SoundsBack()
    local turn = {}
    Engine.soundsTurn = turn
    C_Timer.After(2, function() if Engine.soundsTurn == turn then Return() end end)      -- (not after another one since)
  end
  -- An encounter that is about to start refuses them from the next moment on (its restriction is 'Activating'): no waiting then, nor for
  -- what a cast of yours has just taken away.
  function Engine.SoundsNow(kind, state)
    local kinds, states = Enum and Enum.AddOnRestrictionType, Enum and Enum.AddOnRestrictionState
    if not (kinds and states and kind == kinds.Encounter and state == states.Activating) then return end
    Engine.BackNow()
    if Engine.soundsAway then Return() end
  end

  -- The spells a display's sounds are registered for: their ids and their names (lower case), as the spell you cast may have
  -- another id than its aura.
  local function NameOf(id)
    local ok, name = pcall(C_Spell.GetSpellName, id)
    return ok and not issecretvalue(name) and type(name) == "string" and name ~= "" and name:lower() or nil
  end
  function Engine.SoundNames(ids)
    local names = {}
    for _, id in ipairs(ids) do
      names[id] = true
      local name = NameOf(id)
      if name then names[name] = true end
    end
    return names
  end

  -- You or your pet have cast a spell, which the game says just before the auras it puts on. Should it renew an aura, the game would
  -- play the sound for one that is gone: that registration is taken away at every cast, for a second (HOLD), or until a spell that flies
  -- has landed (FLIGHT). So is the one for a gained aura where the unit is seen to have it already (out of fights). to: the name of whom
  -- you cast it on, nil on yourself, for a spell on the whole group or when it is not known. Displays on group members: those you did not
  -- name lose theirs for the moment such a spell takes to reach them (BRIEF), in a fight only when you named nobody. Nothing is taken
  -- away that the game would not take back: in a boss fight the sound file itself is muted instead, for that moment or the flight (not for
  -- a group's members, one of whom may lose his).
  local HOLD, BRIEF, HUSH, FLIGHT = 1, 0.2, 0.2, 1.8             -- (Fireball: 41 yards at 24 a second)
  local hushed = {}                                               -- file -> when it may be heard again
  local function Hush(file, time)
    if not (MuteSoundFile and UnmuteSoundFile and pcall(MuteSoundFile, file)) then return end
    hushed[file] = math.max(hushed[file] or 0, GetTime() + time)
    C_Timer.After(time, function()
      if hushed[file] and GetTime() >= hushed[file] - 0.05 then hushed[file] = nil; pcall(UnmuteSoundFile, file) end
    end)
  end
  -- The game keeps a file muted over a /reload: none may be left so.
  function Engine.Unhush()
    for file in pairs(hushed) do hushed[file] = nil; pcall(UnmuteSoundFile, file) end
  end
  -- The class spells that fly and leave an aura of their own name, which comes as they land (by name, so any rank).
  local flies
  local function Flies(name)
    if not flies then
      flies = {}
      for _, id in ipairs({ 133, 11366, 116, 401502, 412532, 428878,      -- Fireball, Pyroblast, Frostbolt, Frostfire Bolt, Spellfrost Bolt, Balefire Bolt
                            6789, 431655,                                 -- Death Coil, Mind Spike
                            1978, 3034, 3043, 24335, 409495,              -- Serpent, Viper, Scorpid and Wyvern Sting, Chimera Shot - Scorpid
                            5116, 3674, 1310687, 409379,                  -- Concussive Shot, Black Arrow, Sniper Shot, Kill Command
                            398196, 400009 }) do                          -- Quick Draw, Between the Eyes
        flies[NameOf(id) or 0] = true
      end
    end
    return flies[name]
  end
  local function Meant(unit, to)
    local name = UnitName(unit)
    if issecretvalue(name) then return true end
    return name ~= nil and (not to or name == to or name == to:match("^(.-)%-"))
  end
  local function Back(att, held)
    if att.soundHeld ~= held then return end                      -- (registered afresh since, or gone)
    local reg, now, left = att.soundReg, GetTime(), nil
    for i, at in pairs(held) do
      if at <= now + 0.05 then
        local w = reg.on[i]
        local ok, sid = pcall(C_UnitAuras.AddAuraSound, Enum.UnitAuraSoundTrigger[w.trigger],
          { unitToken = reg.tok[i], spellID = reg.spell[i], soundFileName = w.src.soundFileName, soundFileID = w.src.soundFileID,
            outputChannel = w.channel, throttleSeconds = 0.5 })
        if ok and not issecretvalue(sid) and type(sid) == "number" then
          att.soundIDs[i] = sid
        else
          if ok and issecretvalue(sid) then pcall(C_UnitAuras.RemoveAuraSound, sid) end
          att.soundSig, att.soundFailSig = nil, nil               -- refused after all: all of them again, with the retries
        end
        held[i] = nil                                             -- (a field may be cleared while the table is walked)
      else
        left = math.min(left or FLIGHT, at - now)
      end
    end
    if left then C_Timer.After(left, function() Back(att, held) end) else att.soundHeld = nil end
  end
  -- What casts of yours have taken away comes back at once: all of it, or what is registered on one unit (tok).
  function Engine.BackNow(tok)
    for _, att in pairs(attachments) do
      local held = att.soundHeld
      if held then
        for i in pairs(held) do if not tok or att.soundReg.tok[i] == tok then held[i] = 0 end end
        Back(att, held)
      end
    end
  end
  local function Hold(att, to, safe, fly)
    local reg, held, any = att.soundReg, att.soundHeld or {}, nil
    local seen, set, meant = {}, nil, {}                          -- meant: how long the unit's are away, or false
    for i, sid in ipairs(att.soundIDs) do
      local w, tok = reg.on[i], reg.tok[i]
      if w and meant[tok] == nil then
        -- a spell on the whole group reaches members you did not name, in this very moment; in a fight it names nobody, nor does one on you
        local mine, many = Meant(tok, to), att.want.group or UNIT_OK[tok] == "group"
        meant[tok] = mine and (fly and FLIGHT or (to or safe or not many) and HOLD) or many and (mine or safe) and BRIEF or false
      end
      local go = w and meant[tok] and w.trigger == "Removed"
      if w and meant[tok] and w.trigger == "Added" and safe then
        if not set then set = {} for _, id in ipairs(reg.spell) do set[id] = true end end
        go = OnUnit(tok, att.want, set, seen) == true
      end
      if go then
        if not held[i] then
          if not any and not safe and not next(held) and (Engine.BossLock() or not Engine.SoundTaken(unpack(reg.ask))) then
            if not att.want.group then Hush(w.src.soundFileName or w.src.soundFileID, fly and FLIGHT or HUSH) end
            return
          end
          pcall(C_UnitAuras.RemoveAuraSound, sid)
        end
        held[i], any = math.max(held[i] or 0, GetTime() + meant[tok]), math.min(any or FLIGHT, meant[tok])
      end
    end
    if any then
      att.soundHeld = held
      C_Timer.After(any, function() Back(att, held) end)
    end
  end
  function Engine.CastSounds(id, to)
    if issecretvalue(id) or type(id) ~= "number" then return end
    local name, safe
    local moved = Engine.MovedAuras()                             -- (Sunder Armor leaves 'Sundered Armor')
    moved = moved and moved.ids[id]
    for _, att in pairs(attachments) do
      local names = att.active and att.want and att.soundNames
      if names and #(att.soundIDs or {}) > 0 then
        if name == nil then name, safe = NameOf(id) or false, Engine.SoundSafe() end
        if names[id] or (name and names[name]) or (moved and names[moved]) then Hold(att, to, safe, Flies(name)) end
      end
    end
  end

  -- Whom you cast on is said as the cast is sent, by the cast's own id; kept until it succeeds, a few at most (one that fails says
  -- nothing here).
  local sent, count = {}, 0
  function Engine.CastSent(to, cast)
    if issecretvalue(cast) or type(cast) ~= "string" then return end
    if count >= 20 then wipe(sent); count = 0 end
    if sent[cast] == nil then count = count + 1 end
    sent[cast] = not issecretvalue(to) and type(to) == "string" and to ~= "" and to or false
  end
  function Engine.CastDone(cast, id)
    local to
    if not issecretvalue(cast) and type(cast) == "string" and sent[cast] ~= nil then
      to = sent[cast] or nil
      sent[cast], count = nil, count - 1
    end
    Engine.CastSounds(id, to)
  end
end

---------------------------------------------------------------------------- On Show and On Hide
-- WeakAuras runs a display's On Show and On Hide as it shows and hides the display. Where the game draws the display that says
-- nothing about the aura: the state of its Aura trigger is constant (UpdateDelegatedState in engine_hunks.py), so WeakAuras
-- shows the display as it loads, as you take a target or as another trigger of it comes true, and hides it the same way. A
-- chat message, text-to-speech or a glow on another frame would then announce an aura that nobody saw come, so they are not
-- run there. A sound file the game plays itself (ApplySounds). Custom code runs: it may set the display up as well as announce
-- something, and it can tell (aura_env.states[n].engineDelegated is true where the game draws the aura of trigger n). Whatever
-- hides a glow runs too. A condition's message, sound, code or glow is its own: its check became true.
-- (In a block: the main chunk is at Lua's limit of 200 locals.)
do
  local function Action(data, when)                                    -- when: "start" (On Show) or "finish" (On Hide)
    local a = type(data.actions) == "table" and data.actions[when]
    return type(a) == "table" and a or {}
  end

  -- Why a display's On Show and On Hide are WeakAuras' own and all run, nil where the game draws the display:
  --   "scan"     WeakAuras reads the aura itself (no plan)
  --   "always"   'Show On: Always': WeakAuras shows and hides it as it would without the engine
  --   "undrawn"  the game does not draw this one, or not yet: a copy another trigger makes (Engine.Sync leaves those alone), a
  --              display the game refused to build, or one that could not be set up before the fight
  --   "copies"   (no region given) its 'Dynamic Information' comes from a trigger that makes copies, so both may happen
  -- region: the one an action is about to run on. The texts give none: they speak of the display once it is set up.
  function Engine.OwnActions(data, plan, region)
    if not plan or Engine.HasNoAuraTrigger(data) then return "scan" end
    if plan.mode == "always" then return "always" end
    if region then
      local att = attachments[region]
      return not (att and att.active) and "undrawn" or nil
    end
    local trs = data.triggers
    local di = trs[trs.activeTriggerMode or 0] or trs[1]               -- as in Engine.Classify
    if Engine.MakesCopies(type(di) == "table" and di.trigger or nil) then return "copies" end
    local entry = Private.regions and Private.regions[data.id]
    local att = entry and entry.region and attachments[entry.region]
    return att and att.broken and "undrawn" or nil
  end

  -- Why nothing the aura does marks the moment of On Show or On Hide, so that the game plays no sound for it; nil where
  -- something does. plan nil: for a group as a whole.
  function Engine.NoSound(plan, when)
    local routes = plan and SoundRoutes(plan)
    if routes and routes[when] then return nil end
    local function none(moment) return T("the game plays a sound when one aura is gained or lost, not %s"):format(moment) end
    if plan and plan.ands then return none(T("when several auras match together")) end
    if not plan or plan.group then return none(plan and plan.group.pattern == "all" and T("when a member joins or leaves") or T("for a group as a whole")) end
    if plan.parts then return none(T("when the time left reaches your limit")) end
    if plan.missingPart and plan.stacks then return none(T("when the stacks reach your count")) end
    if plan.missingPart then return T("one of the two Aura triggers always matches, so there is no moment for it") end
    return T("its aura has no spell the game could tell it by")
  end

  -- What the game's own sound for On Show or On Hide follows ("the aura is gained"), then true where it plays in your party
  -- but not in a raid; or nil and the sentence that says why none is played. As ApplySounds and Engine.GroupSounds decide it,
  -- also before a sound is set.
  function Engine.SoundMoment(data, plan, when)
    local routes, g = SoundRoutes(plan), plan.group
    local no = Engine.NoSound(plan, when)
    if no then return nil, T("Play Sound is not played: %s."):format(no) end
    local gained = routes[when] == "Added"
    if not g then
      if plan.nameless then
        return gained and T("a matching aura that EverAuras knows is gained") or T("a matching aura that EverAuras knows is lost")
      end
      return gained and T("the aura is gained") or T("the aura is lost")
    end
    -- why a set of members (your party's, the raid's) gets none, counting the sound that would be set here
    local function why(inRaid)
      local whens, tokens, ids, no = Engine.GroupSounds(data, plan, inRaid)
      local sounds = #whens + (SoundSource(Action(data, when)) and 0 or 1)
      return no or (sounds * #ids * #tokens > Engine.SOUND_CAP and "cap") or nil
    end
    local raidSet = Engine.RaidSet(g, g.clones and Engine.CopyLayout(data, plan) or "stack")
    local inRaid = raidSet and why(true) or nil
    local inParty = inRaid                                             -- Raid: nobody outside a raid
    if g.scope ~= "raid" then inParty = why(false) end
    if inParty == "count" then return nil, T("Play Sound is not played: %s."):format(Engine.NoSound(nil, "group")) end
    if inParty then return nil, T("Play Sound is not played: this display matches too many spells on too many members.") end
    local moment
    if plan.nameless then
      moment = gained and T("a member gains a matching aura that EverAuras knows") or T("a member loses a matching aura that EverAuras knows")
    else
      moment = gained and T("a member gains the aura") or T("a member loses the aura")
    end
    return moment, inRaid ~= nil
  end

  -- The one rule for a single action: whether it runs. kind: "message" (chat or text-to-speech), "glow" (one that shows a glow
  -- on another frame) or "sound" (WeakAuras plays it, or the game); custom code always runs. Asked by whatever silences or
  -- describes an action, so that they cannot disagree.
  function Engine.ActionRuns(data, plan, when, kind, region)
    if Engine.OwnActions(data, plan, region) then return true end
    return kind == "sound" and SoundSource(Action(data, when)) ~= nil and Engine.SoundMoment(data, plan, when) ~= nil
  end

  -- The silencing. Both of WeakAuras' callers go through Private each time: a display's On Show and On Hide (PerformActions) and
  -- its conditions (RegionPrototype.lua SendChat, GlowExternal).
  local chat, glow = Private.HandleChatAction, Private.HandleGlowAction
  if type(chat) == "function" then
    function Private.HandleChatAction(kind, message, dest, isUnit, channel, r, g, b, region, cache, when, ...)
      local data = when ~= nil and type(region) == "table" and region.id and WA.GetData(region.id)   -- a condition gives no 'when'
      if data and not Engine.ActionRuns(data, decided[data.uid], when, "message", region) then return end
      return chat(kind, message, dest, isUnit, channel, r, g, b, region, cache, when, ...)
    end
  end
  -- region -> the glows its On Show or On Hide showed: on = { [frame] = what puts it out }; on a unit frame WA's frame monitor
  -- goes on with the action, on a frame found later (the login's first look for them takes a moment) or one that takes the unit
  -- over: action, the stand-in for it that WA got, and unit
  local lit = setmetatable({}, { __mode = "k" })
  if type(glow) == "function" then
    function Private.HandleGlowAction(actions, region, ...)
      local shows = type(actions) == "table" and actions.glow_action == "show" and type(region) == "table" and region.id
      local data = shows and WA.GetData(region.id)
      local a = data and type(data.actions) == "table" and data.actions or {}
      local when = shows and (actions == a.start and "start" or actions == a.finish and "finish") or nil
      local unitFrame = shows and actions.glow_frame_type == "UNITFRAME"
      if not when then                                                  -- hides a glow, or a condition's own
        if unitFrame and lit[region] then lit[region].action = nil end   -- (which WA's monitor follows from now on)
        return glow(actions, region, ...)
      end
      if not Engine.ActionRuns(data, decided[data.uid], when, "glow", region) then return end
      local mine, before = lit[region] or { on = {} }, {}
      lit[region] = mine
      if unitFrame then
        actions = setmetatable({}, { __index = actions })
        mine.action, mine.unit = actions, region.state and region.state.unit
      end
      for frame, out in pairs(region.active_glows_hidefunc or {}) do before[frame] = out end
      glow(actions, region, ...)
      for frame, out in pairs(region.active_glows_hidefunc or {}) do
        if before[frame] ~= out then mine.on[frame] = out end
      end
    end
  end
  -- The game draws the display from now on (ApplyUnguarded): a glow its On Show showed on another frame while WeakAuras still
  -- drew it (the engine's box was off, or it could not be set up in the fight) goes out, as no On Hide may come.
  function Engine.StopActionGlows(region, data)
    local mine = lit[region]
    if not mine or Engine.OwnActions(data, decided[data.uid], region) then return end
    lit[region] = nil
    local glows = region.active_glows_hidefunc or {}
    if mine.action and mine.unit then
      local ok, frame = pcall(WA.GetUnitFrame, mine.unit)              -- the unit's frame now: WA's monitor lit it
      if ok and frame then mine.on[frame] = glows[frame] end
    end
    for frame, out in pairs(mine.on) do
      if glows[frame] == out then glows[frame] = nil; pcall(out) end   -- not one a condition has shown there since
    end
    if mine.action then mine.action.glow_type = "none" end             -- one not found yet: the monitor has nothing to light there
  end

  -- The texts ------------------------------------------------------------------------------------------------------------
  local WHENS = { "start", "finish" }
  -- whether there is such an action: ticked, and with something in it ("glow": one that shows a glow)
  local function IsSet(a, kind)
    if kind == "message" then return (a.do_message and a.message_type and Trim(a.message) ~= "") and true or false end
    if kind == "glow" then
      return (a.do_glow and a.glow_action == "show" and a.glow_frame_type
              and (a.glow_frame_type ~= "FRAMESELECTOR" or Trim(a.glow_frame) ~= "")) and true or false
    end
    if kind == "code" then return (a.do_custom and Trim(a.custom) ~= "") and true or false end
    local src, why = SoundSource(a)
    return src ~= nil or (why == "kit" and Trim(a.sound_kit_id) ~= "")
  end

  -- When WeakAuras shows ("start") or hides ("finish") a display the game draws: never as its aura comes or goes. "member": a
  -- display on one member's token (party1, raid3), which hears that the member left through the GROUP_ROSTER_UPDATE hunk of
  -- engine_hunks.py.
  local TAKE = { target = "as you take a target", focus = "as you set a focus", pet = "as your pet appears", member = "as that group member joins" }
  local LOSE = { target = "as you clear your target", focus = "as you clear your focus", pet = "as your pet goes", member = "as that group member leaves" }
  function Engine.ShowMoments(data, plan, when)
    local start, seen = when == "start", {}
    local out = { start and T("as it loads") or T("as it unloads") }
    for _, tr in ipairs(data.triggers) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type == "aura2" and not t.unitExists then   -- 'Show If Unit Does Not Exist': no unit matters
        local unit = t.unit == "member" and Trim(t.specificUnit):lower() or t.unit or "player"
        local s = (start and TAKE or LOSE)[UNIT_OK[unit] == "group" and "member" or unit]
        if s and not seen[s] then seen[s] = true; out[#out + 1] = T(s) end
      end
    end
    if (plan.gates or 0) > 0 then out[#out + 1] = start and T("as its other triggers come true") or T("as its other triggers stop") end
    local last = table.remove(out)
    return #out > 0 and (table.concat(out, ", ") .. T(" or ") .. last) or last
  end

  -- the end of a sentence on a sound the game plays, after its moment
  local function SoundTail(data, plan, partyOnly)
    return (plan.stacks and T(", whatever its stacks") or "") .. T(", also in combat") .. (partyOnly and T(", not in a raid") or "")
           .. (Engine.Gated(data, plan) and (Engine.CanWatch(plan) and T(", there also while the display's other triggers hide it")
                                             or T(", and also while the display's other triggers hide it")) or "")
  end

  -- An Aura trigger that WeakAuras reads itself and can lose sight of in a fight: none that shows all the time, nor one whose
  -- spells the game never hides.
  local function CanLose(data)
    for _, tr in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
      local t = type(tr) == "table" and tr.trigger
      if type(t) == "table" and t.type == "aura2" and (t.matchesShowOn ~= "showAlways" or Engine.IsGroupTrigger(t)) then
        local ids = {}
        for _, id in ipairs(t.useExactSpellId and not t.useName and type(t.auraspellids) == "table" and t.auraspellids or {}) do
          ids[#ids + 1] = tonumber(id)
        end
        if not NeverSecret(ids) then return true end
      end
    end
    return false
  end

  -- The Display tab on a display's On Show and On Hide, a list of paragraphs (the sounds the game plays have their own line);
  -- empty where no action is set. plan: the display's, nil or false where WeakAuras reads the aura itself.
  function Engine.ActionNotes(data, plan)
    local out, own = {}, Engine.OwnActions(data, plan)
    if own == "copies" then return out end
    if own then
      local any = false
      for _, when in ipairs(WHENS) do
        for _, kind in ipairs({ "message", "glow", "sound", "code" }) do any = any or IsSet(Action(data, when), kind) end
      end
      if not any then return out end
      if own ~= "scan" then
        out[1] = T("|cff33ff99Actions:|r On Show and On Hide, sounds too, run when WeakAuras shows or hides the display (%s; %s), not when the aura comes or goes.")
          :format(Engine.ShowMoments(data, plan, "start"), Engine.ShowMoments(data, plan, "finish"))
      elseif CanLose(data) then
        out[1] = T("Its On Show and On Hide actions follow what WeakAuras can see, so in a fight they can run although nothing happened to the aura.")
      end
      return out
    end
    local off, instead, partyOnly = {}, {}, false
    for _, when in ipairs(WHENS) do
      local a, what = Action(data, when), {}
      if IsSet(a, "message") and not Engine.ActionRuns(data, plan, when, "message") then
        what[1] = a.message_type == "TTS" and T("Text-to-speech") or T("Chat Message")
      end
      if IsSet(a, "glow") and not Engine.ActionRuns(data, plan, when, "glow") then what[#what + 1] = T("Glow External Element") end
      if #what > 0 then
        off[#off + 1] = (when == "start" and T("'On Show' %s") or T("'On Hide' %s")):format(table.concat(what, T(" and ")))
        local moment, limit = Engine.SoundMoment(data, plan, when)
        if moment and not IsSet(a, "sound") then instead[#instead + 1], partyOnly = moment, partyOnly or limit end
      end
    end
    if #off > 0 then
      out[1] = T("|cffff9933Actions:|r %s: not run. The game draws this display, so WeakAuras does not know when its aura comes or goes."):format(table.concat(off, ", "))
      if #instead > 0 then
        out[1] = out[1] .. " " .. T("Use 'Play Sound' with a sound file instead: the game plays it when %s%s."):format(
          table.concat(instead, T(" or when ")), SoundTail(data, plan, partyOnly))
      end
    end
    for _, when in ipairs(WHENS) do
      if IsSet(Action(data, when), "code") then
        out[#out + 1] = (when == "start"
          and T("|cffff9933Note:|r custom code in 'On Show' runs when WeakAuras shows the display (%s), not when the aura comes or goes.")
          or T("|cffff9933Note:|r custom code in 'On Hide' runs when WeakAuras hides the display (%s), not when the aura comes or goes."))
          :format(Engine.ShowMoments(data, plan, when))
      end
    end
    return out
  end

  -- The Actions tab, under On Show ("start") and On Hide ("finish"), also before an action is set: what works there. nil for a
  -- group, a display without an Aura trigger and one whose actions run as in WeakAuras.
  function Engine.ActionsTab(data, when)
    if type(data) ~= "table" or data.controlledChildren or Engine.HasNoAuraTrigger(data) then return nil end
    local plan = Engine.Classify(data)
    local own = Engine.OwnActions(data, plan)
    if own == "scan" and when == "start" and CanLose(data) and not Engine.OnlyOutOfCombat(data) then      -- (one never there in a fight loses nothing)
      -- an Empty Base Region has no such line on its Display tab, only on its Trigger tab
      return ENGINE_REGIONS[data.regionType]
        and T("|cffff8800Not engine-driven:|r WeakAuras reads this aura itself. In a fight it loses sight of most auras, so On Show and On Hide can run although nothing happened to the aura. The Display tab says why the game does not draw it.")
        or T("|cffff8800Not engine-driven:|r WeakAuras reads this aura itself. In a fight it loses sight of most auras, so On Show and On Hide can run although nothing happened to the aura. The Trigger tab says why the game does not draw it.")
    end
    if own then return nil end
    local lines = { T("|cffff9933The game draws this display, so WeakAuras does not know when its aura comes or goes. Here:|r") }
    local function add(line) lines[#lines + 1] = "- " .. line end
    local moment, more = Engine.SoundMoment(data, plan, when)
    add(moment and T("Play Sound works with a sound file (not a Sound Kit ID): the game plays it once when %s%s."):format(moment, SoundTail(data, plan, more))
        or more)
    if when == "finish" and Engine.SoundMoment(data, plan, "start") then add(T("Stop Sound does not stop a sound the game plays.")) end
    add(T("Chat Message (also Text-to-speech) and Glow External Element are not run, except to hide a glow."))
    add((when == "start" and T("Custom runs when WeakAuras shows the display (%s), whether the aura is there or not.")
         or T("Custom runs when WeakAuras hides the display (%s), whether the aura is there or not.")):format(Engine.ShowMoments(data, plan, when)))
    if when == "start" then
      lines[#lines + 1] = T("To send a message or glow a frame anyway, use a condition on the Conditions tab: it does so when its own check becomes true, such as 'In Combat', whether the aura is there or not.")
    end
    return table.concat(lines, "\n")
  end

  -- The sound and speech icons in the options' list (called as a display is added, after the trigger side has taken its
  -- verdict): what is not played is not promised. The keys stay, so a click still opens the Actions tab.
  local icons = Private.UpdateSoundIcon
  if type(icons) == "function" then
    function Private.UpdateSoundIcon(data, ...)
      icons(data, ...)
      local plan = data.uid and decided[data.uid]
      if not plan then return end
      local speech, sound, plays = false, false, false
      for _, when in ipairs(WHENS) do
        local a = Action(data, when)
        if a.message_type == "TTS" and IsSet(a, "message") and not Engine.ActionRuns(data, plan, when, "message") then speech = true end
        if IsSet(a, "sound") then sound, plays = true, plays or Engine.ActionRuns(data, plan, when, "sound") end
      end
      if speech then
        Private.AuraWarnings.UpdateWarning(data.uid, "tts_action", "tts", T("This aura has a Text-to-speech action that is not run here (see its Actions tab)."))
      end
      if sound and not plays then
        Private.AuraWarnings.UpdateWarning(data.uid, "sound_action", "sound", T("This aura has a sound that is not played here (see its Actions tab)."))
      end
      -- the same for a sound or speech that only conditions have which never come true there
      local has, runs = {}, {}
      for _, c in ipairs(type(data.conditions) == "table" and data.conditions or {}) do
        for _, chg in ipairs(type(c) == "table" and type(c.changes) == "table" and c.changes or {}) do
          local kind = type(chg) == "table" and (chg.property == "sound" and "sound"
                       or chg.property == "chat" and type(chg.value) == "table" and chg.value.message_type == "TTS" and "tts")
          if kind then
            has[kind], runs[kind] = true, runs[kind] or Engine.CheckTrue(data, c.check, plan.auraTriggers or { [1] = true }) ~= "never"
          end
        end
      end
      if has.sound and not runs.sound then
        Private.AuraWarnings.UpdateWarning(data.uid, "sound_condition", "sound", T("This aura has a condition with a sound that never plays here (see its Display tab)."))
      end
      if has.tts and not runs.tts then
        Private.AuraWarnings.UpdateWarning(data.uid, "tts_condition", "tts", T("This aura has a condition with a Text-to-speech that never runs here (see its Display tab)."))
      end
    end
  end

  -- The engine's own re-add (Engine.ReAdd: a spell seen for the first time, a spell learned) unloads the display and loads it
  -- again. Nothing happens to the aura, so On Hide says, plays and lights nothing then (Engine.quiet: the display's id); its
  -- custom code runs, and so does what stops a sound or hides a glow.
  local perform = Private.PerformActions
  if type(perform) == "function" then
    function Private.PerformActions(data, when, region, ...)
      if Engine.quiet ~= nil and Engine.quiet == data.id then
        local a = Action(data, when)
        local calm = setmetatable({ do_message = false, do_sound = false, do_glow = a.glow_action ~= "show" and a.do_glow }, { __index = a })
        data = setmetatable({ actions = setmetatable({ [when] = calm }, { __index = data.actions }) }, { __index = data })
      end
      return perform(data, when, region, ...)
    end
  end
end

---------------------------------------------------------------------------- dynamic groups
-- A Dynamic Group closes the gap when a child hides. Engine-driven children never hide for WeakAuras (their
-- trigger is handed to the game), so WA lays the group out as if every child were shown. When every child
-- is an engine-driven Found display, the game packs them instead (probe /fddyn chain, 2026-10-02): a chain
-- of invisible containers, one LINK per child in layout order, each a group of at most one button on that
-- child's aura with 1 px of padding, so a link is 1 px long plus the child and the spacing while the aura
-- is up and 1 px while it is not (AnchorUtil.ApplyFlowLayout reports max(size, 1)). Link k hangs on the far
-- end of link k-1 (less that 1 px) and child k's host hangs 1 px into link k: right after every earlier
-- child that is up. Centred groups hang the chain from a container that holds every child (2 px of
-- padding plus the row), by its middle. The chain starts where WA puts the first child.
-- Whatever hangs on an aura container must carry its ban on layout scripts (DisableUntrustedLayoutScripts-
-- Template). Our hosts do and everything of ours is created inside them; WA's own frames are refused
-- ("Anchoring disallowed as dependent object would inherit forbidden aspects", /fddyn chain). So a packed
-- child shows what the engine draws (icon, bar or texture, %p/%s/%n and static texts, glow), our copies that sat
-- on WA's frames move onto the host, and WA's other texts and the border are hidden.
local Dyn = {}
do
  local GROW = {
    RIGHT = { axis = "x", sign = 1 }, LEFT = { axis = "x", sign = -1 },
    UP = { axis = "y", sign = 1 }, DOWN = { axis = "y", sign = -1 },
    HORIZONTAL = { axis = "x", sign = 1, centred = true }, VERTICAL = { axis = "y", sign = 1, centred = true },
  }
  -- sub-elements a packed child hides (the ones that are on); any other kind keeps the group from packing
  local HIDE_ON = { subtext = "text_visible", subborder = "border_visible", subglow = "glow" }
  local FRAC = { TOPLEFT = { 0, 1 }, TOP = { 0.5, 1 }, TOPRIGHT = { 1, 1 }, LEFT = { 0, 0.5 }, CENTER = { 0.5, 0.5 },
                 RIGHT = { 1, 0.5 }, BOTTOMLEFT = { 0, 0 }, BOTTOM = { 0.5, 0 }, BOTTOMRIGHT = { 1, 0 } }
  local states = {}      -- group id -> the chain
  local lastSig = {}     -- group id -> plan signature (or reason) last acted on
  local queued = {}      -- group id -> what re-applies its children, while that is queued (Requeue)
  local failReported = false

  local function RegionOf(id)
    local r = Private.regions[id]
    return r and r.region
  end

  local function Rect(f)
    if not (f and f.GetLeft) then return nil end
    local l, b, w, h = f:GetLeft(), f:GetBottom(), f:GetWidth(), f:GetHeight()
    if not (l and b and w and h) or issecretvalue(l) or issecretvalue(b) or issecretvalue(w) or issecretvalue(h) then
      return nil
    end
    return l, b, w, h
  end

  -- The packing plan of a dynamic group (plain data): nil + reason when WA keeps laying it out.
  -- A group sorted by the time left that the game cannot draw sorted is still packed in the children's
  -- order when it can be (gp.sortWhy says why): WA would sort it by times it cannot read in combat and
  -- leave gaps.
  function Dyn.Plan(gdata)
    if not (gdata and gdata.regionType == "dynamicgroup") then return nil end
    local grow = gdata.grow or "DOWN"
    local g = GROW[grow]
    if not g then return nil, T("the group grows in a circle, a grid or by custom code") end
    if gdata.useAnchorPerUnit then return nil, T("the group uses 'Group by Frame'") end
    if (tonumber(gdata.stagger) or 0) ~= 0 then return nil, T("the group uses 'Stagger'") end
    local sort = gdata.sort or "none"
    local sortWhy
    if sort == "ascending" or sort == "descending" then
      local sp, why = Dyn.SortPlan(gdata, g, grow)
      if sp then return sp end
      sortWhy = why
    elseif sort ~= "none" then
      return nil, T("the group sorts its children by '%s' (the game sorts by the time left only: Ascending or Descending)")
        :format(tostring((Private.group_sort_types or {})[sort] or sort))
    end
    local gp, why = Dyn.PackPlan(gdata, g, grow)
    if not sortWhy then return gp, why end
    if not gp then return nil, sortWhy end
    gp.sortWhy = sortWhy
    gp.sig = gp.sig .. "|unsorted"
    return gp
  end

  -- The children WeakAuras can load: one it never loads as things stand (Load tab 'Never', another class,
  -- a level or zone not met: WA.IsAuraLoaded nil) has no place in the group (no link in a packed chain,
  -- its spells left out of a sorted row). One on standby (false: 'In Combat', an encounter ...) stays: it
  -- loads in combat, when the game's containers cannot be rebuilt; its link in a packed chain is shut, and its
  -- spells are no candidates of a sorted row, until it loads (Dyn.GateLinks). Re-planned after load scans
  -- (Dyn.FlushLoads). Without the API (the tests' mocks) every child counts.
  function Dyn.Members(gdata)
    local ids, isLoaded = {}, WA.IsAuraLoaded
    for _, id in ipairs(gdata.controlledChildren or {}) do
      if not isLoaded or isLoaded(id) ~= nil then ids[#ids + 1] = id end
    end
    return ids
  end

  -- the group's 'Limit' as WeakAuras reads it (5 where none is saved, its default), math.huge without one
  function Dyn.Limit(gdata)
    return gdata.useLimit and (tonumber(gdata.limit) or 5) or math.huge
  end

  function Dyn.PackPlan(gdata, g, grow)
    local ct = gdata.centerType or "LR"
    if g.centred and ct ~= "LR" and ct ~= "RL" then return nil, T("the group fills from the centre outwards") end
    local space = tonumber(gdata.space) or 0
    if g.centred and space < 0 then return nil, T("the group's spacing is negative") end
    local ids = Dyn.Members(gdata)
    if #ids == 0 then return nil, T("the group has no loaded children") end
    -- A limit the children that can load do not reach changes nothing. One below their number does: a row that closes its
    -- gaps could show more than the limit, which the game cannot count across containers. Asked again as that number
    -- changes (Dyn.FlushLoads) and as the group is edited (Dyn.Refresh).
    if Dyn.Limit(gdata) < #ids then return nil, T("the group's 'Limit' is below the number of its children") end
    if g.centred and ct == "RL" then
      local rev = {}
      for i = #ids, 1, -1 do rev[#rev + 1] = ids[i] end
      ids = rev
    end
    local units, unitAt, unitIx = {}, {}, {}
    local sizes = {}
    for _, id in ipairs(ids) do
      local cd = WA.GetData(id)
      if not cd then return nil, T("a child is missing") end
      sizes[#sizes + 1] = tostring(cd.width) .. "x" .. tostring(cd.height)
      local p = ENGINE_REGIONS[cd.regionType] and cd.uid and decided[cd.uid] or nil
      if not p then return nil, T("'%s' is not engine-driven"):format(tostring(id)) end
      if p.stacks then
        return nil, T("'%s' uses 'Stack Count' (its place would stay empty while the count does not match)"):format(tostring(id))
      end
      if p.ands then
        return nil, T("'%s' needs several auras at once (its place would stay empty while one of them does not match)"):format(tostring(id))
      end
      -- looks (conditions on the stacks or the time left) are fine: they cover the whole range, so the display
      -- is drawn whenever its aura is up, and all of them sit on the host that moves onto the chain
      if p.group then
        return nil, T("'%s' follows a whole group (drawn as a copy per member)"):format(tostring(id))
      end
      if p.parts or p.mode ~= "active" or p.missingPart then
        return nil, T("'%s' is not set to 'Show On: Aura(s) Found' (only such displays leave a gap to close)"):format(tostring(id))
      end
      for _, sub in ipairs(cd.subRegions or {}) do
        -- background and foreground only order frame levels (every Progress Bar has a foreground)
        if Private.subRegionTypes[sub.type] and not HIDE_ON[sub.type] and sub.type ~= "subbackground"
           and sub.type ~= "subforeground" then
          local decor = Engine.DECOR[sub.type]
          return nil, T("'%s' has a %s (a packed display keeps only texts, glows and borders)"):format(tostring(id), decor and T(decor[1]) or tostring(sub.type))
        end
      end
      if g.centred then
        local u = tostring(p.unit)
        if not unitIx[u] then units[#units + 1] = p.unit; unitIx[u] = #units end
        unitAt[id] = unitIx[u]
        sizes[#sizes] = sizes[#sizes] .. "@" .. u
      end
    end
    return { axis = g.axis, sign = g.sign, centred = g.centred, ids = ids, space = space,
             units = g.centred and units or nil, unitAt = g.centred and unitAt or nil,
             selfPoint = tostring(gdata.selfPoint or "TOP"):upper(),
             sig = table.concat({ grow, ct, tostring(space), tostring(gdata.align), tostring(gdata.selfPoint),
                                  table.concat(ids, "\1"), table.concat(sizes, ",") }, "|") }
  end

  local function Retire(st)
    if not st then return end
    st.root:Hide()                                         -- (all of them hang on it; in a fight they may refuse the calls below)
    local function drop(c) if c then pcall(function() c:SetUnit(nil) end); pcall(function() c:Hide() end) end end
    for _, link in pairs(st.links) do drop(link) end
    for _, hc in ipairs(st.half or {}) do drop(hc) end
    drop(st.sortc); drop(st.twinc); drop(st.animc)
  end
  -- A row its group has given up goes at once, or while auras are secret as its children are set up again (Engine.Flush): they have
  -- nothing else to show until then. It waits under a key of its own, so it is still told of a new target (Dyn.UpdateUnit).
  local function GiveUp(gid)
    local st = states[gid]
    states[gid] = nil
    if st and not Engine.IsSafe() then states[{}] = st else Retire(st) end
  end
  function Dyn.RetireGivenUp()
    for key, st in pairs(states) do
      if type(key) == "table" then states[key] = nil; Retire(st) end
    end
  end

  local function NewContainer(st)
    return CreateFrame("AuraContainer", nil, st.root, "CustomAuraContainerTemplate")
  end

  -- The chain of a group: links in layout order, hung on each other. Rebuilt when the plan changes.
  local function State(gregion, gid, gp)
    local st = states[gid]
    if st and st.sig == gp.sig and st.gregion == gregion then return st end
    Retire(st)
    st = { sig = gp.sig, gregion = gregion, gp = gp, links = {}, lg = {}, half = {}, hg = {}, hunit = {} }
    st.root = CreateFrame("Frame", nil, gregion, "DisableUntrustedLayoutScriptsTemplate")
    st.root:SetSize(1, 1)
    st.root:SetPoint("CENTER", gregion, "CENTER")
    local horiz = gp.axis == "x"
    if gp.centred then
      for j = 1, #gp.units do
        local hc = NewContainer(st)
        if horiz then
          hc:SetFlowLayoutPadding(1, 0, 0, 0)
        else
          hc:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Vertical)
          hc:SetFlowLayoutPadding(0, 0, 1, 0)
        end
        local prev = st.half[j - 1]
        if prev then
          if horiz then hc:SetPoint("TOPRIGHT", prev, "TOPLEFT", 1, 0)
          else hc:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, 1) end
        end
        st.half[j] = hc
      end
    end
    for k, id in ipairs(gp.ids) do
      local link = NewContainer(st)
      if horiz then link:SetFlowLayoutPadding(1, 0, 0, 0) else link:SetFlowLayoutPadding(0, 0, 1, 0) end
      local prev = k > 1 and st.links[gp.ids[k - 1]]
      if prev then
        if horiz and gp.sign > 0 then link:SetPoint("TOPLEFT", prev, "TOPRIGHT", -1, 0)
        elseif horiz then link:SetPoint("TOPRIGHT", prev, "TOPLEFT", 1, 0)
        elseif gp.sign > 0 then link:SetPoint("BOTTOMLEFT", prev, "TOPLEFT", 0, -1)
        else link:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, 1) end
      end
      st.links[id] = link
    end
    states[gid] = st
    return st
  end

  -- The chain starts where WA's row starts: at the outermost child it shows on the side the row grows
  -- from (WA leaves out children that are not loaded; their links stay 1 px, their aura being nowhere).
  -- That is the first child, unless WA sorts the group: then it shuffles its children, but its row still
  -- starts at the same place. A centred one hangs by the middle of WA's row.
  -- WA lays the row out from one point of the group region (its 'Anchor' self point), which stays put
  -- whichever children it shows: a row starts there, a centred row is centred on it. So the chain hangs on
  -- that point, at the offset measured now, and does not follow a child that moves when others hide (a
  -- target's displays go when the target does, the player's stay). Across the row it sits on the point too
  -- (st.refCross), and every host keeps its own offset from it. A group without a rect: on the child.
  -- gx, gy: the group's point; fl, fb, fw, fh: the rect of the child the row starts with; lo, hi: the ends of a centred row
  function Dyn.HangOnGroup(st, gx, gy, fl, fb, fw, fh, lo, hi)
    local gp = st.gp
    local function At(f, point, x, y) f:SetPoint(point, st.gregion, gp.selfPoint, x - gx, y - gy) end
    local link = st.links[gp.ids[1]]
    if gp.centred then
      local h1, hn = st.half[1], st.half[#st.half]
      h1:ClearAllPoints()
      if gp.axis == "x" then
        At(h1, "TOPRIGHT", (lo + hi) / 2, gy)
        link:SetPoint("TOPLEFT", hn, "TOPLEFT", gp.space / 2, 0)
      else
        At(h1, "TOPLEFT", gx, (lo + hi) / 2)
        link:SetPoint("BOTTOMLEFT", hn, "BOTTOMLEFT", 0, gp.space / 2)
      end
    elseif gp.axis == "x" and gp.sign > 0 then At(link, "TOPLEFT", fl - 1, gy)
    elseif gp.axis == "x" then At(link, "TOPRIGHT", fl + fw + 1, gy)
    elseif gp.sign > 0 then At(link, "BOTTOMLEFT", gx, fb - 1)
    else At(link, "TOPLEFT", gx, fb + fh + 1) end
  end
  local function AnchorGroupPoint(st, gp, first, lo, hi)
    local gl, gb, gw, gh = Rect(st.gregion)
    local fr = FRAC[gp.selfPoint or ""]
    if not (gl and fr) then return false end
    local fl, fb, fw, fh = Rect(first)
    local fe, ge = first:GetEffectiveScale(), st.gregion:GetEffectiveScale()
    -- the group's point in the children's units (the chain measures in those)
    local gx, gy = (gl + fr[1] * gw) * ge / fe, (gb + fr[2] * gh) * ge / fe
    Dyn.HangOnGroup(st, gx, gy, fl, fb, fw, fh, lo, hi)
    st.refCross = gp.axis == "x" and gy or gx
    return true
  end

  -- Nothing of the group shown since the chain was made: its displays load in the next fight, or there was no target yet. The
  -- chain hangs where WA's row will start, so the first fight finds it in place: WA's rows are plain arithmetic from the group's
  -- own point (DynamicGroup.lua, growers), on which the first child hangs by the same point of its own, and a centred row by
  -- its middle. Measured (AnchorStart) as soon as a child shows out of combat.
  function Dyn.AnchorUnseen(st)
    local gp = st.gp
    local fr = FRAC[gp.selfPoint]
    if not fr then return false end
    local function Size(id)                             -- of WA's frame of it, else (none yet) its settings; its own offset
      local r, d = RegionOf(id), WA.GetData(id) or {}
      local w, h = tonumber(d.width) or 0, tonumber(d.height) or 0
      if r then w, h = RegionSize(r) end
      return w, h, tonumber(d.xOffset) or 0, tonumber(d.yOffset) or 0
    end
    local w, h, x, y = Size(gp.ids[1])
    local lo, hi
    if gp.centred then                                  -- each end as far from the middle as the other, but for this
      local lw, lh, lx, ly = Size(gp.ids[#gp.ids])
      if gp.axis == "x" then lo, hi = (0.5 - fr[1]) * w + x, (0.5 - fr[1]) * lw + lx
      else lo, hi = (0.5 - fr[2]) * h + y, (0.5 - fr[2]) * lh + ly end
    end
    Dyn.HangOnGroup(st, 0, 0, x - fr[1] * w, y - fr[2] * h, w, h, lo, hi)
    st.unseen = true
    return true
  end

  local function AnchorStart(st)
    -- a child being added again is out of WeakAuras' layout for a moment, so where the others stand says nothing: the row stays put
    if Engine.reAdding and st.ref ~= nil then return true end
    local gp = st.gp
    local x = gp.axis == "x"
    local low = gp.centred or gp.sign > 0
    local first, lo, hi
    for _, id in ipairs(gp.ids) do
      local r = RegionOf(id)
      local l, b, w, h
      if r and r:IsShown() then l, b, w, h = Rect(r) end
      if l then
        local a0 = x and l or b
        local a1 = a0 + (x and w or h)
        if not first or (low and a0 < lo) or (not low and a1 > hi) then first = r end
        lo = lo and math.min(lo, a0) or a0
        hi = hi and math.max(hi, a1) or a1
      end
    end
    local link = st.links[gp.ids[1]]
    -- nothing shown (no target): the chain keeps the place it was given last time; never shown: where it will start
    if not first then
      if st.ref ~= nil then return true end
      link:ClearAllPoints()
      return Dyn.AnchorUnseen(st)
    end
    st.ref, st.unseen = first, nil
    local fl, fb = Rect(first)
    -- the chain measures in the children's own units (a group anchored to a scaled frame scales them)
    local want = first:GetEffectiveScale() / st.gregion:GetEffectiveScale()
    if math.abs(st.root:GetScale() - want) > 0.0001 then st.root:SetScale(want) end
    local k = 1
    link:ClearAllPoints()
    if AnchorGroupPoint(st, gp, first, lo, hi) then return true end
    st.refCross = nil
    if gp.centred then
      local h1, hn = st.half[1], st.half[#st.half]
      h1:ClearAllPoints()
      if gp.axis == "x" then
        h1:SetPoint("TOPRIGHT", first, "TOPLEFT", (hi - fl) / 2 * k, 0)
        link:SetPoint("TOPLEFT", hn, "TOPLEFT", gp.space / 2 * k, 0)
      else
        h1:SetPoint("TOPLEFT", first, "BOTTOMLEFT", 0, (hi - fb) / 2 * k)
        link:SetPoint("BOTTOMLEFT", hn, "BOTTOMLEFT", 0, gp.space / 2 * k)
      end
    elseif gp.axis == "x" and gp.sign > 0 then link:SetPoint("TOPLEFT", first, "TOPLEFT", -1, 0)
    elseif gp.axis == "x" then link:SetPoint("TOPRIGHT", first, "TOPRIGHT", 1, 0)
    elseif gp.sign > 0 then link:SetPoint("BOTTOMLEFT", first, "BOTTOMLEFT", 0, -1)
    else link:SetPoint("TOPLEFT", first, "TOPLEFT", 0, 1) end
    return true
  end

  -- A group of at most one invisible button on the child's aura (its slot's filter and candidates).
  local function MeasureGroup(c, key, plan, ew, eh, extra)
    local layout = { elementWidth = ew, elementHeight = eh }
    for k2, v in pairs(extra or {}) do layout[k2] = v end
    return pcall(c.AddAuraGroup, c, key, plan.filterString, {
      candidateFilters = plan.candidate,
      maxFrameCount = 1,
      layout = layout,
      initializeFrame = function(button)
        button:SetSize(ew, eh)
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
      end,
    })
  end

  local function SyncMeasure(c, key, rec, plan, ew, eh, extra)
    if rec.filter ~= plan.filterString then c:SetAuraGroupFilterString(key, plan.filterString); rec.filter = plan.filterString end
    if rec.pkey ~= plan.key then c:SetAuraGroupCandidateFilters(key, plan.candidate); rec.pkey = plan.key end
    if rec.ew ~= ew or rec.eh ~= eh then
      local layout = { elementWidth = ew, elementHeight = eh }
      for k2, v in pairs(extra or {}) do layout[k2] = v end
      c:SetAuraGroupLayout(key, layout); rec.ew, rec.eh = ew, eh
    end
    if rec.on ~= false then c:SetAuraGroupEnabled(key, true) end       -- a shut link stays shut (Dyn.GateLink)
  end

  -- A child's link is open while WeakAuras loads the child, else shut: 1 px, as without its aura, so a display on standby ('In
  -- Encounter' out of one) leaves no gap while its aura is up. It opens as the child loads, also in a fight: the container takes
  -- that from an addon as it takes a refresh (Dyn.UpdateUnit). Should the game refuse it, every link stays open from then on.
  function Dyn.GateLink(st, id)
    local rec, hrec = st.lg[id], st.hg[id]
    local on = not WA.IsAuraLoaded or WA.IsAuraLoaded(id) == true or Dyn.linksOpen or false
    if not rec or rec.on == on then return end
    local ok = pcall(function()
      st.links[id]:SetAuraGroupEnabled(KEY, on)
      if hrec then st.half[st.gp.unitAt[id]]:SetAuraGroupEnabled(hrec.key, on) end
    end)
    if ok then
      rec.on = on
      if hrec then hrec.on = on end
    else
      Dyn.linksOpen = true
    end
  end
  -- A row sorted by the time left likewise: it is one container over all the children's spells, so the ones of a child on standby
  -- are left out of its candidates until the child loads. With none of them loaded WeakAuras hides the group: left as it is, unless
  -- another child keeps the group shown, one the row was planned without (it could not load then). Nothing goes through the row then.
  function Dyn.GateRow(st)
    local gp, on, which = st.gp, {}, {}
    for _, id in ipairs(gp.ids) do
      if not WA.IsAuraLoaded or WA.IsAuraLoaded(id) == true or Dyn.linksOpen then
        which[#which + 1] = id
        for sid in pairs(gp.spells[id]) do on[sid] = true end
      end
    end
    local key = table.concat(which, "\1")
    if st.rowOn == key then return end
    if #which == 0 then
      local gdata, other = WA.GetData(st.gid), false
      for _, id in ipairs(gdata and gdata.controlledChildren or {}) do other = other or WA.IsAuraLoaded(id) == true end
      if not other then return end
    end
    local candidate = {}
    for k, v in pairs(gp.candidate) do candidate[k] = v end
    candidate.includeSpellIDs = on
    local ok = pcall(function()
      st.sortc:SetAuraGroupCandidateFilters(KEY, candidate)
      if st.twinc then st.twinc:SetAuraGroupCandidateFilters(KEY .. "T", candidate) end
      if st.animc and st.startOK then st.animc:SetAuraGroupCandidateFilters(KEY .. "S", candidate) end
    end)
    if ok then st.rowOn = key else Dyn.linksOpen = true end
  end
  function Dyn.GateLinks()
    for _, st in pairs(states) do
      if st.sortc and not st.err then Dyn.GateRow(st) end
      for id in pairs(st.lg) do Dyn.GateLink(st, id) end
    end
  end
  Engine.DynGateLinks = Dyn.GateLinks                   -- for the tests

  local function EnsureLink(st, id, k, plan, w, h)
    local gp = st.gp
    local horiz = gp.axis == "x"
    local link = st.links[id]
    local ew, eh = horiz and (w + gp.space) or w, horiz and h or (h + gp.space)
    local rec = st.lg[id]
    if not rec then
      local ok, err = MeasureGroup(link, KEY, plan, ew, eh)
      if not ok then return false, err end
      st.lg[id] = { filter = plan.filterString, pkey = plan.key, ew = ew, eh = eh, on = true }
      rec = st.lg[id]
    else
      SyncMeasure(link, KEY, rec, plan, ew, eh)
    end
    if rec.unit ~= plan.unit then link:SetUnit(plan.unit); rec.unit = plan.unit end
    pcall(link.UpdateAllAuras, link)
    if gp.centred then
      local j = gp.unitAt[id]
      local hc = st.half[j]
      if gp.units[j] ~= plan.unit then return false end        -- re-planned next time (Dyn.Refresh)
      local key = "h" .. k
      local hw, hh = horiz and (w + gp.space) / 2 or w, horiz and h or (h + gp.space) / 2
      local hrec = st.hg[id]
      if not hrec then
        local ok, err = MeasureGroup(hc, key, plan, hw, hh)
        if not ok then return false, err end
        st.hg[id] = { key = key, filter = plan.filterString, pkey = plan.key, ew = hw, eh = hh, on = rec.on }
        if not rec.on then hc:SetAuraGroupEnabled(key, false) end
      else
        SyncMeasure(hc, key, hrec, plan, hw, hh)
      end
      if st.hunit[j] ~= plan.unit then hc:SetUnit(plan.unit); st.hunit[j] = plan.unit end
      pcall(hc.UpdateAllAuras, hc)
    end
    Dyn.GateLink(st, id)
    return true
  end

  -- 'All Triggers' over several Aura triggers (plan.ands): the display draws one of the auras, and only while each of the
  -- others is there (Aura(s) Found) or gone (Aura(s) Missing) too. The game sees to that: all the display draws lies in
  -- its WINDOW (BuildHost), a frame FAR px wide and high that hides everything outside it and hangs by its middle on the
  -- end of a chain of links, one per other trigger. A link is a packed row's: an invisible container on that trigger's
  -- unit, 1 x 1 px while its aura is gone and, while it is there, FAR px wide (Found) or FAR px high (Missing). The chain
  -- runs right and down from the display's middle and the window hangs FAR px back per Found trigger: it lies on the
  -- display while every Found aura is there and no Missing one, and otherwise at least FAR px to the left or below, its
  -- nearest edge FAR / 2 px from the display's middle. So nothing follows the display's size, and no edge of it ever comes
  -- near what is drawn. The links lie in the host, outside the window. Safe time only; raises what the game refuses.
  local FAR = 10000
  function Engine.ApplyAnds(att, plan)
    local ands, links = plan.ands or {}, att.andLinks or {}
    if #ands == 0 and #links == 0 then return end
    att.andLinks = links
    local rel, point, x = att.host, "CENTER", 0
    for i, a in ipairs(ands) do
      local found = a.mode ~= "missing"
      local w, h = found and FAR or 1, found and 1 or FAR
      local l = links[i]
      if l then
        SyncMeasure(l.container, KEY, l, a, w, h)
      else
        local c = CreateFrame("AuraContainer", nil, att.host, "CustomAuraContainerTemplate")
        local ok, err = MeasureGroup(c, KEY, a, 1, 1, { elementWidth = w, elementHeight = h })   -- its buttons stay 1 x 1 px
        if not ok then error(err, 0) end
        c:SetPoint("TOPLEFT", rel, point)                -- after its group, which makes it fit to hang on a container
        l = { container = c, filter = a.filterString, pkey = a.key, ew = w, eh = h }
        links[i] = l
      end
      if l.unit ~= a.unit then l.container:SetUnit(a.unit); l.unit, l.member = a.unit, Engine.MemberKey(a.unit) end
      l.container:Show()
      rel, point, x = l.container, "BOTTOMRIGHT", found and x - FAR or x
    end
    for i = #ands + 1, #links do links[i].container:Hide(); links[i].unit = nil end
    local at = #ands .. "/" .. x                         -- hung again only when its place changes
    if att.winAt == at then return end
    att.winAt = nil
    local win = att.gates.win
    win:ClearAllPoints()
    if #ands > 0 then
      win:SetSize(FAR, FAR)
      win:SetPoint("CENTER", rel, point, x, 0)
    else
      win:SetAllPoints(att.host)
    end
    win:SetClipsChildren(#ands > 0)
    att.winAt = at
  end

  -- The host hangs 1 px into its link; across the chain it keeps WA's own place (WA's alignment).
  local function PlaceHost(att, region, st, id, w, h)
    local gp = st.gp
    local link = st.links[id]
    local rl, rb, _, rh = Rect(region)
    local fl, fb, _, fh = Rect(st.ref)
    -- across the chain: WA's own offset from the chain's start (its alignment); kept from last time
    -- while the display or the start is not shown (no target). On the group's point: from that point.
    local cross
    if rl and region:IsShown() and st.refCross then
      cross = gp.axis == "x" and ((rb + rh) - st.refCross) or (rl - st.refCross)
      att.dynCross = cross
    elseif rl and fl and region:IsShown() and st.ref:IsShown() and not st.refCross then
      cross = gp.axis == "x" and ((rb + rh) - (fb + fh)) or (rl - fl)
      att.dynCross = cross
    elseif st.refCross or st.unseen then
      -- hidden: WA hangs it by the group's point too (with its own offset), so it follows from its size, which may be another one
      -- than when it was last seen
      local fr, cd = FRAC[gp.selfPoint], WA.GetData(id) or {}
      if gp.axis == "x" then cross = (1 - fr[2]) * h + (tonumber(cd.yOffset) or 0)
      else cross = -fr[1] * w + (tonumber(cd.xOffset) or 0) end
    else
      cross = att.dynCross
    end
    if not cross then return false end
    local host = att.host
    host:ClearAllPoints()
    host:SetSize(w, h)
    if gp.axis == "x" then
      if gp.sign > 0 then host:SetPoint("TOPLEFT", link, "TOPLEFT", 1, cross)
      else host:SetPoint("TOPRIGHT", link, "TOPRIGHT", -1, cross) end
    else
      if gp.sign > 0 then host:SetPoint("BOTTOMLEFT", link, "BOTTOMLEFT", cross, 1)
      else host:SetPoint("TOPLEFT", link, "TOPLEFT", cross, -1) end
    end
    return true
  end

  local function Under(f, top)
    for _ = 1, 12 do
      if f == top then return true end
      if not (f and f.GetParent) then return false end
      f = f:GetParent()
    end
    return false
  end

  -- Our copies that hang on WA's frames (a bar's bar and icon, the sub-texts, a glow around a bar's icon)
  -- move onto the host, at the same place within the display. Their anchors come from Engine.SetAnchors
  -- (att.anchors): reading them back is not possible on texts the game binds to an aura.
  local function OnWA(att, region, rel)
    return type(rel) == "table" and rel ~= att.host and Under(rel, region) and not Under(rel, att.host)
  end

  -- owner: whose anchors these are (a look's variant keeps its own; default the display's). Returns false
  -- when the object stays on WA's frames for now (not laid out yet, never placed before): try again.
  local function Rebase(att, region, obj, pts, owner)
    local any = false
    for _, p in ipairs(pts) do if OnWA(att, region, p[2]) then any = true end end
    if not any then return true end
    att.rebasedPts = att.rebasedPts or setmetatable({}, { __mode = "k" })
    local gl, gb = Rect(region)
    -- places within the display, so a hidden one's are read as well (it may be another size than when it was last seen), but
    -- not while it is zoomed (the end of a WA animation): as worked out last time then
    local rest = region:IsShown() or ((tonumber(region.scalex) or 1) == 1 and (tonumber(region.scaley) or 1) == 1)
    local out = {}
    for i, p in ipairs(pts) do
      if not out then break end
      if OnWA(att, region, p[2]) then
        local l, b, w, h = Rect(p[2])
        if gl and l and (rest or not att.rebasedPts[obj]) then
          local fr = FRAC[tostring(p[3] or p[1]):upper()] or FRAC.CENTER
          out[i] = { p[1], att.host, "BOTTOMLEFT", l - gl + fr[1] * w + (p[4] or 0), b - gb + fr[2] * h + (p[5] or 0) }
        else
          out = nil                                    -- not laid out: as worked out last time
        end
      else
        out[i] = p
      end
    end
    out = out or att.rebasedPts[obj]
    if not out then return false end
    att.rebasedPts[obj] = out
    obj:ClearAllPoints()
    for _, p in ipairs(out) do obj:SetPoint(p[1], p[2], p[3], p[4] or 0, p[5] or 0) end
    att.rebased = att.rebased or {}
    att.rebased[obj] = owner or att
    return true
  end

  -- back on WA's frames, as last set (a fresh look may have set them again since)
  local function Unbase(att)
    for obj, owner in pairs(att.rebased or {}) do
      if type(owner) ~= "table" then owner = att end
      local pts = owner.anchors and owner.anchors[obj]
      if pts then
        obj:ClearAllPoints()
        for _, p in ipairs(pts) do obj:SetPoint(p[1], p[2], p[3], p[4] or 0, p[5] or 0) end
      end
    end
    att.rebased = nil
  end

  -- WA's sub-elements that stay where WA puts the child: hidden (only the ones that are on).
  local function HideWASubs(att, region, data)
    att.dynHidden = att.dynHidden or {}
    att.mirrored = att.mirrored or {}
    local ri = 0
    for i, sub in ipairs(data.subRegions or {}) do
      if Private.subRegionTypes[sub.type] then
        ri = ri + 1
        local live = region.subRegions and region.subRegions[ri]
        local flag = HIDE_ON[sub.type]
        if live and flag and ((sub[flag] ~= false and (sub.type ~= "subglow" or sub.glow))
           or (sub.type == "subborder" and not att.isBar and Engine.SubPropOn(data, i, flag, att.want))) then
          local tag = Engine.SubTag(region, i)
          att.mirrored[ri] = tag
          att.dynHidden[ri] = tag
        end
      end
    end
  end

  -- Every child of the group syncs again next frame: its status line says whether it is packed (WA shows
  -- a group's status lines from its children), and a child whose packing changed applies again, on the
  -- new chain or back in its own place.
  local function Requeue(gdata)
    local gid, ids = gdata.id, {}
    if queued[gid] then return end
    for _, id in ipairs(gdata.controlledChildren or {}) do ids[#ids + 1] = id end
    local function run()
      if queued[gid] ~= run then return end                -- done already (Dyn.RunQueued)
      queued[gid] = nil
      for _, id in ipairs(ids) do
        local r, cd = RegionOf(id), WA.GetData(id)
        if r and cd and attachments[r] then
          local ok = pcall(Engine.Sync, r, cd)
          if not ok then Dyn.Schedule(r) end
        end
      end
    end
    queued[gid] = run
    C_Timer.After(0, run)
  end
  -- The queued ones now: a child left on a chain its group has given up is drawn beside the new one until then, and as a
  -- fight starts the next frame is too late, so for that whole fight (Engine.RunStandby).
  function Dyn.RunQueued()
    local runs = {}
    for _, run in pairs(queued) do runs[#runs + 1] = run end
    for _, run in ipairs(runs) do run() end
  end

  -- The signature of a group's plan; one that is not packed with what its children's copies hang on (Group by
  -- Frame: unit frames or nameplates, Engine.CopyLayout), which one reason ("the group uses 'Group by Frame'") does not tell.
  local function PlanSig(gdata, gp, why)
    if gp then return gp.sig end
    return "-" .. tostring(why) .. (gdata.useAnchorPerUnit and ("/" .. tostring(gdata.anchorPerUnit)) or "")
  end

  -- Re-plans a group; when the plan changed, retires the old chain and re-applies every child.
  function Dyn.Refresh(gdata)
    if not (gdata and gdata.regionType == "dynamicgroup") then return nil end
    local gp, why = Dyn.Plan(gdata)
    local sig = PlanSig(gdata, gp, why)
    if lastSig[gdata.id] ~= sig then
      lastSig[gdata.id] = sig
      if not gp then GiveUp(gdata.id) end
      Requeue(gdata)
    end
    return gp, why
  end

  -- WeakAuras' load scan (login, the Load tab, zone, level ...) can change a group's members
  -- (Dyn.Members): the group re-plans and its children re-apply (their status lines, Group by Frame
  -- places). A frame later, so a scan at combat start (PLAYER_REGEN_DISABLED, before the lockdown) waits
  -- until the auras are not secret (Engine.Flush), like every re-apply: a chain retired then would stay
  -- empty for the whole fight.
  function Dyn.FlushLoads()
    if Dyn.loadsQueued then return end
    Dyn.loadsQueued = true
    C_Timer.After(0, function()
      Dyn.loadsQueued = nil
      if not Engine.IsSafe() then Dyn.loadsDirty = true; return end
      Dyn.loadsDirty = nil
      Dyn.members = Dyn.members or {}
      local seen, changed = {}, false
      for region in pairs(attachments) do
        local data = region.id and WA.GetData(region.id)
        local gdata = data and data.parent and WA.GetData(data.parent)
        if gdata and gdata.regionType == "dynamicgroup" and not seen[gdata.id] then
          seen[gdata.id] = true
          local m = table.concat(Dyn.Members(gdata), "\1")
          if Dyn.members[gdata.id] ~= m then
            Dyn.members[gdata.id], changed = m, true
            pcall(Dyn.Refresh, gdata)
            Requeue(gdata)
          end
        end
      end
      if not changed then return end
      local map = {}                       -- the unit frames looked up once for all displays (PlaceCopies)
      for _, att in pairs(attachments) do
        if att.active and att.fcopies and next(att.fcopies) then pcall(Engine.PlaceCopies, att, map) end
      end
    end)
  end
  if Private.callbacks and Private.callbacks.RegisterCallback then
    Private.callbacks:RegisterCallback("ScanForLoads", function()
      -- copies show and hide with their display's load, the next frame (plain SetShown, also in combat):
      -- one pass however many scans came in this one
      Engine.QueueGate()
      Dyn.GateLinks()                      -- their places in packed and sorted rows open and shut with them, at once
      Dyn.FlushLoads()
      Engine.LoadSounds()                  -- sounds now (at once, also in combat)
      Engine.PrepareStandby()              -- the frames of what may load in the next fight
    end)
    -- A renamed group is drawn anew under its new name (WeakAuras has added it already). What it had under the old one goes: nothing
    -- asks for that again. A renamed child keeps its place in the rows that stand until they are planned anew, which waits while auras
    -- are secret: Dyn.GateLinks asks for each by its name. The place of a deleted one of the same row that had the new name before goes
    -- to a key WeakAuras loads nothing under, so it stays shut. The row's signature gets the new name as well: with the old one, a plan
    -- with another child of that name would pass for this row, which has no place for it. All its children are set up again as it is planned.
    Private.callbacks:RegisterCallback("Rename", function(_, _, old, new)
      local gone = {}
      for gid, st in pairs(states) do
        local gp = st.gp
        local was = table.concat(gp.ids, "\1")
        for i, id in ipairs(gp.ids) do if id == old then gp.ids[i] = new end end
        local now = table.concat(gp.ids, "\1")
        local from, to = st.sig:find("|" .. was .. "|", 1, true)
        if from and now ~= was then
          st.sig, lastSig[gid] = st.sig:sub(1, from) .. now .. st.sig:sub(to), nil
          for _, id in ipairs(gp.ids) do
            local att = attachments[RegionOf(id) or 0]
            if att then att.sig = nil end
          end
        end
        for _, t in ipairs({ st.links, st.lg, st.hg or {}, gp.unitAt or {}, gp.spells or {} }) do
          if t[old] ~= nil then t[gone], t[new], t[old] = t[new], t[old], nil end
        end
        if gp.tpl == old then gp.tpl = new end
      end
      GiveUp(old)
      lastSig[old] = nil
      if Dyn.members then Dyn.members[old] = nil end
      Dyn.GateLinks()                      -- (the load scan of a rename comes before the names are moved)
    end)
  end

  local function ParentOf(data)
    local gdata = data and data.parent and WA.GetData(data.parent)
    return gdata and gdata.regionType == "dynamicgroup" and gdata or nil
  end

  -- Status line of a child (appended to its own), nil outside dynamic groups.

  -- A Progress Bar's border on another sub-element is WA's own, which is hidden where the game packs or sorts the group; nobody
  -- else says so (the other types' border: the first sentence; each hidden text: Engine.PlainNotes). Nil where none is lost.
  function Dyn.RowHides(data)
    if data.regionType ~= "aurabar" or #Engine.BorderSpecs(data) == 0 or #Engine.BarBorderSpecs(data) > 0 then return nil end
    return T("Its border is hidden there.")
  end
  -- Where WeakAuras lays the group out and its 'Limit' is below the number of its children: the limit, and whether it surely
  -- leaves this display no place. WeakAuras counts a child the game draws as shown whether its aura is there or not, so as many of
  -- them before this one take every place: the ones WeakAuras loads now (for a display on standby also the others on standby),
  -- that watch you or the unit this one watches, and that no other trigger hides. Only in the children's own order: every other
  -- 'Sort' goes by times, which these children do not have, or by custom code. By frame the limit counts for each frame, so only
  -- the children on this display's unit count. Custom growth reads no limit.
  function Dyn.LimitBites(gdata, data)
    local limit, own = Dyn.Limit(gdata), data.uid and decided[data.uid] or nil
    if gdata.grow == "CUSTOM" or (gdata.useAnchorPerUnit and not own) then return nil end
    local function Loaded(id) return not WA.IsAuraLoaded or WA.IsAuraLoaded(id) == true end
    local n, before, passed = 0, 0, false
    for _, id in ipairs(Dyn.Members(gdata)) do
      local cd = WA.GetData(id)
      local p = cd and cd.uid and decided[cd.uid] or nil
      local same = p and own and p.unit == own.unit
      passed = passed or id == data.id
      if same or id == data.id or not gdata.useAnchorPerUnit then
        n = n + 1
        if not passed and p and (same or p.unit == "player") and (p.gates or 0) == 0 and (Loaded(id) or not Loaded(data.id)) then
          before = before + 1
        end
      end
    end
    if n <= limit then return nil end
    return limit, before >= limit and (gdata.sort or "none") == "none"
  end

  -- why a group is not packed or sorted, on the tab of one of its children: "it ..." where that child is the reason
  function Dyn.Own(why, data)
    local name = "'" .. tostring(data.id) .. "'"
    why = tostring(why)
    return why:sub(1, #name + 1) == name .. " " and T("it") .. why:sub(#name + 1) or why
  end

  -- The line on the display's Dynamic Group, nil where there is nothing to say; whether the group leaves the display no place at
  -- all (its 'Limit'), so that nothing of it is ever seen; and that in short.
  function Dyn.Note(data)
    local gdata = ParentOf(data)
    if not gdata then return nil end
    -- a group trigger's copies are placed by the engine itself (its Group / Auto-clone line says where)
    local own = data.uid and decided[data.uid]
    if own and own.group then return nil end
    if WA.IsAuraLoaded and WA.IsAuraLoaded(data.id) == nil then
      return T("|cffff9933Dynamic Group:|r this display is not loaded (Load tab), so it has no place in the group and the group is drawn without it.")
    end
    local gp, why = Dyn.Plan(gdata)
    if gp and gp.sorted then
      local tpl = WA.GetData(gp.tpl) or {}
      local s = T("|cff33ff99Dynamic Group:|r sorted by the time left by the game (%s first), in combat too. It draws the group as one row, every aura in the look of '%s'. The row shows its aura; the display itself stays hidden."):format(
        gp.dir == "descending" and T("the most time left") or T("the least time left"), tostring(gp.tpl))
      if gp.kind == "aurabar" and Dyn.RowHides(tpl) then s = s .. " " .. Dyn.RowHides(tpl) end
      if gp.time then
        local what, last = {}, nil
        for i, w in ipairs(gp.time.what or {}) do what[i] = w end
        last = table.remove(what) or T("the look")
        s = s .. " " .. T("The 'Remaining Duration' conditions of '%s' change %s of each aura by itself, below %s s and from %s s up."):format(tostring(gp.tpl),
          #what > 0 and (table.concat(what, ", ") .. T(" and ") .. last) or last, tostring(gp.time.x), tostring(gp.time.x))
      end
      local first = tpl.uid and decided[tpl.uid]
      if own and own.looksKey and tostring(gp.tpl) ~= data.id and not (first and first.looksKey == own.looksKey) then
        s = s .. " " .. T("This display's own conditions on the stacks and the time left are not used there.")
      end
      -- (what the notes on this display's own conditions say as well stands there: Engine.ConditionNotes)
      local said = {}
      for _, n in ipairs(own and own.lookNotes or {}) do said[n] = true end
      for _, n in ipairs(gp.notes or {}) do
        if not said[n] then s = s .. " " .. n:sub(1, 1):upper() .. n:sub(2) .. "." end
      end
      -- the row hangs under the group, not under this display, so what hides or fades the display does not reach it, whatever the other
      -- children have (its other triggers: the verdict's own note, Engine.RowIgnores)
      if own and ((tonumber(data.alpha) or 1) < 1 or data.foreverEngineRange or data.foreverPowerHide) then
        s = s .. " " .. T("The row hangs on the group, not on this display: the display's own alpha, range and resource options do nothing there.")
      end
      return s
    end
    if gp then
      local s = gp.sortWhy
        and T("|cffff9933Dynamic Group:|r not sorted by the time left, because %s. The game packs it in the children's order instead, so it leaves no gap while its aura is absent, in combat too."):format(Dyn.Own(gp.sortWhy, data))
        or T("|cff33ff99Dynamic Group:|r packed by the game, so it leaves no gap while its aura is absent, in combat too.")
      local hides = Dyn.RowHides(data)
      if hides then s = s .. " " .. hides end
      if own and (own.gates or 0) > 0 then s = s .. " " .. T("While its other trigger(s) hide it, its place stays open as long as its aura is up.") end
      return s
    end
    -- WeakAuras lays the group out: a 'Limit' that bites comes first, then the place this display keeps
    local limit, none = Dyn.LimitBites(gdata, data)
    if limit and (own or none) then
      local s = (limit == 1
        and T("%sDynamic Group:|r its 'Limit' is %s, and WeakAuras counts every child the game draws as shown, whether its aura is there or not. So the first that may show takes the one place, and the others get none, even when they should show.")
        or T("%sDynamic Group:|r its 'Limit' is %s, and WeakAuras counts every child the game draws as shown, whether its aura is there or not. So the first %s that may show take all the places, and the others get none, even when they should show."))
        :format(none and "|cffff4444" or "|cffff9933", tostring(limit), tostring(limit))
      if gdata.sort == "ascending" or gdata.sort == "descending" then
        -- asked for already, and not to be had: why not
        s = s .. " " .. T("Untick 'Limit'. The game does not sort this group by the time left, where the limit would count the auras that are there, because %s."):format(Dyn.Own(why, data))
      elseif GROW[gdata.grow or "DOWN"] and not gdata.useAnchorPerUnit and (tonumber(gdata.stagger) or 0) == 0
             and own and own.mode == "active" and not (own.parts or own.missingPart or own.stacks or own.ands or own.nameless or own.byDuration)
             and (data.regionType == "icon" or data.regionType == "aurabar") then       -- (only such a display can be sorted: Dyn.SortPlan)
        s = s .. " " .. T("Untick 'Limit', or pick 'Sort: Ascending' or 'Descending', where the limit counts the auras that are there (for alike Icons or Progress Bars on one unit).")
      else
        s = s .. " " .. T("Untick 'Limit'.")
      end
      return s, none, none and T("its Dynamic Group's 'Limit' of %s leaves no place for it"):format(tostring(limit)) or nil
    end
    -- a display WeakAuras draws itself keeps no place while it is hidden, and one on Show On: Always is always drawn
    if not own or own.mode == "always" then return nil end
    return T("|cffff9933Dynamic Group:|r this display keeps its place in the group also while nothing of it is drawn, because %s."):format(Dyn.Own(why, data))
  end

  -- For the signature: a child re-applies when its group's packing changes.
  function Dyn.Sig(data)
    local gdata = ParentOf(data)
    if not gdata then return "" end
    return PlanSig(gdata, Dyn.Plan(gdata))
  end

  function Dyn.Release(att, region)
    if att.sortHidden then att.sortHidden = nil; if att.host then att.host:SetAlpha(1) end end
    if att.rebased then Unbase(att) end
    if att.dynHidden then
      for ri, tag in pairs(att.dynHidden) do
        local live = Engine.MarkedSub(region, ri, tag)
        if live and not Engine.InMarked(att.mirrored, ri, tag) and live.SetShown and Engine.SubNow(region, ri, tag) then live:SetShown(true) end
      end
      att.dynHidden = nil
    end
    if att.dyn then
      att.dyn = nil
      if att.host then att.host:ClearAllPoints(); att.host:SetAllPoints(region) end
    end
  end

  -- An engine-driven Found slot: packed when its group can be. Called at safe time, after the look.
  -- Sorted groups (sort Ascending / Descending = by the time left). WA orders its children by the aura's
  -- expiration, which is secret in combat; an aura GROUP of the game can be told to order its auras by
  -- expiration itself (sortMethod ExpirationOnly, probe /fdsort 2026-10-07: right in combat). So a group
  -- of alike Found icons on one unit is drawn as ONE row: an aura group over all the children's spells,
  -- hung where WA puts the first child (the group's own anchor point), every frame styled like the
  -- first child. The children themselves stay engine-driven but invisible (their sounds still play).
  local LOOK_KEYS = { "width", "height", "zoom", "keepAspectRatio", "desaturate", "color", "cooldown", "cooldownSwipe",
                      "cooldownEdge", "cooldownTextDisabled", "inverse", "useTooltip" }
  Dyn.BAR_LOOK_KEYS = { "width", "height", "orientation", "inverse", "icon", "icon_side", "icon_color", "zoom",
                        "desaturate", "barColor", "barColor2", "enableGradient", "gradientOrientation",
                        "backgroundColor", "texture", "useTooltip" }
  local function Ser(v)
    if type(v) ~= "table" then return tostring(v) end
    local items = {}
    for k, x in pairs(v) do items[#items + 1] = tostring(k) .. "=" .. Ser(x) end
    table.sort(items)
    return "{" .. table.concat(items, ",") .. "}"
  end

  -- A sorted row's glow and 'Remaining Duration' looks, from the first child's data (plain data). glow: its
  -- glow sub, drawn animated in every frame; time: { x, key, wide, m, overlay, below, above }, each side
  -- { glow = sub or nil, overlay = { r, g, b } or nil } (overlay: a multiplying colour over the icon, used
  -- when the two sides' colours differ); notes for the status line.
  Dyn.GATE_SHIFT = 80
  function Dyn.SortedLooks(data, w, h, kind)
    if not data then return nil end
    local function GlowCopy(sub)
      if not sub then return nil end
      local c = {}
      for k, v in pairs(sub) do c[k] = v end
      return c
    end
    local tl, used, notes = Engine.TimeLooks(data, 1, kind == "aurabar" and "aurabar" or "icon")
    notes = notes or {}
    -- only the %p text's colour: every frame's countdown carries the colour curve itself (MirrorTexts)
    local dp = data.uid and decided[data.uid]
    if tl and dp and dp.durColor then tl = nil end
    local usedBy, usedRole, twin
    if tl and kind ~= "aurabar" then usedBy, usedRole = Engine.UsesDurationText(data) end
    if tl and kind == "aurabar" then
      notes[#notes + 1] = T("'Remaining Duration' conditions are not drawn in a sorted row of bars, so far")
      tl = nil
    elseif usedRole == "p" then
      -- the frames' duration texts are the gates: the %p goes on a TEXT TWIN, a second row of the same
      -- auras sorted the same way on the same spot, on top (probe /fdtwin 2026-10-18: the same aura in the
      -- same place, in and out of combat), with the colour its conditions give the text
      twin = { color = Engine.DurationColorLooks(data, tl, used, true) }
    elseif usedBy then
      notes[#notes + 1] = T("'Remaining Duration' conditions are not drawn in the row, as the text '%s' has the time and the stacks in one (with a lone '%%s' and the countdown numbers for the time they are)")
        :format((usedBy:gsub("|", "||")))
      tl = nil
    end
    if not tl then return GlowCopy(GlowSub(data)), nil, notes end
    -- per frame, the colour and the glow vary (and the twin's text colour); anything else stays the first child's
    local said, drawn, glows = {}, false, false
    local roles = twin and Engine.SubTextRoles(data) or {}
    for _, side in ipairs({ tl.below, tl.above }) do
      for _, chg in ipairs(side.changes) do
        local p = chg.path
        local sub = #p == 2 and type(data.subRegions) == "table" and data.subRegions[p[1]]
        local ok = (#p == 1 and p[1] == "color") or (sub and sub.type == "subglow")
                   or (twin and twin.color and #p == 2 and p[2] == "text_color" and roles[p[1]] == "p")
        local what = table.concat(p, ".")
        if ok then drawn = true end
        if sub and sub.type == "subglow" then glows = true end
        if not ok and not said[what] then
          said[what] = true
          what = #p == 2 and ("sub." .. what) or what
          notes[#notes + 1] = T("a 'Remaining Duration' condition changes '%s', but in a sorted row only the colour and the glow can change for each aura"):format(Engine.PropName(data, what) or what)
        end
      end
    end
    -- nothing the row can vary per frame (a border, desaturation): no gates and no twin for it
    if not drawn then return GlowCopy(GlowSub(data)), nil, notes end
    local below, above = Engine.LookData(data, tl.below), Engine.LookData(data, tl.above)
    local function Col(d) local c = d.color or {}; return { c[1] or 1, c[2] or 1, c[3] or 1 } end
    local cb, ca = Col(below), Col(above)
    local differ = cb[1] ~= ca[1] or cb[2] ~= ca[2] or cb[3] ~= ca[3]
    local function Side(d, c)
      local white = c[1] >= 0.999 and c[2] >= 0.999 and c[3] >= 0.999
      return { glow = GlowCopy(GlowSub(d)), overlay = (differ and not white) and c or nil }
    end
    local time = { x = tl.x, key = tl.key, overlay = differ, below = Side(below, cb), above = Side(above, ca), twin = twin }
    -- (what they change, for the status line)
    time.what = { differ and T("the icon's colour") or nil }
    if twin and twin.color then time.what[#time.what + 1] = T("the time text's colour") end
    if glows then time.what[#time.what + 1] = T("the glow") end
    time.m = math.max(AnimatedGlowMargin(w, h, time.below.glow), AnimatedGlowMargin(w, h, time.above.glow))
    -- wide enough to reach from GATE_SHIFT left of the frame past its right edge (a W is 8+ px)
    time.wide = string.rep("W", math.ceil((Dyn.GATE_SHIFT + 2 * time.m + w + 30) / 8))
    return nil, time, notes
  end

  function Dyn.SortPlan(gdata, g, grow)
    local space = tonumber(gdata.space) or 0
    if space < 0 then return nil, T("the group's spacing is negative") end
    local ids = Dyn.Members(gdata)
    if #ids == 0 then return nil, T("the group has no loaded children") end
    local tplLook, unit, filterString, otherKey, w, h, first, kind, borderLooks, manualIcon
    local union, unionList, spells, owned = {}, {}, {}, {}   -- spells: each child's own (Dyn.GateRow); owned: the same, for the signature
    -- the frames show more than one spell's name, or icon (Engine.DrawPlainSubs)
    local rowSpell, rowIcon, manySpells, manyIcons = nil, nil, false, false
    for _, id in ipairs(ids) do
      local cd = WA.GetData(id)
      if not cd then return nil, T("a child is missing") end
      local p = cd.uid and decided[cd.uid] or nil
      if not (ENGINE_REGIONS[cd.regionType] and p) then return nil, T("'%s' is not engine-driven"):format(tostring(id)) end
      if cd.regionType ~= "icon" and cd.regionType ~= "aurabar" then
        return nil, T("'%s' is not an Icon or a Progress Bar (a group sorted by the time left draws those, so far)"):format(tostring(id))
      end
      if kind and cd.regionType ~= kind then
        return nil, T("'%s' and '%s' are not of one kind (a group sorted by the time left draws Icons or Progress Bars)"):format(tostring(ids[1]), tostring(id))
      end
      kind = cd.regionType
      if kind == "aurabar" and tostring(cd.orientation or "HORIZONTAL"):find("VERTICAL") then
        return nil, T("'%s' is a vertical bar (a group sorted by the time left draws horizontal bars, so far)"):format(tostring(id))
      end
      -- looks that change only the border: the row draws the first child's own border (noted below)
      local borderOnly = p.looks and not p.timeLooks and Engine.LooksBorder(cd, p.looks, true)
      if borderOnly then borderLooks = true end
      if p.ands or p.parts or p.group or p.missingPart or p.mode ~= "active" or p.stacks or (p.looks and not p.timeLooks and not borderOnly) then
        return nil, T("'%s' is not a plain 'Aura(s) Found' display (a group sorted by the time left draws those, so far)"):format(tostring(id))
      end
      if p.nameless or p.byDuration then
        return nil, T("'%s' does not pick its aura by spell (a group sorted by the time left needs spells)"):format(tostring(id))
      end
      if Engine.ManualIcon(cd) and (kind ~= "aurabar" or cd.icon) then manualIcon = true end
      local look = {}
      for _, k in ipairs(kind == "aurabar" and Dyn.BAR_LOOK_KEYS or LOOK_KEYS) do look[#look + 1] = Ser(cd[k]) end
      look[#look + 1] = Ser(cd.subRegions)
      look = table.concat(look, "|")
      local other = {}
      for k, v in pairs(p.candidate or {}) do if k ~= "includeSpellIDs" then other[k] = v end end
      other = Ser(other)
      if not tplLook then
        tplLook, unit, filterString, otherKey, w, h, first = look, p.unit, p.filterString, other, cd.width, cd.height, p
      elseif look ~= tplLook then
        return nil, T("'%s' looks different from '%s' (a group sorted by the time left draws every child in the first one's look)"):format(tostring(id), tostring(ids[1]))
      elseif p.unit ~= unit or p.filterString ~= filterString or other ~= otherKey then
        return nil, T("'%s' watches another unit or kind of aura than '%s'"):format(tostring(id), tostring(ids[1]))
      end
      spells[id] = p.candidate and p.candidate.includeSpellIDs or {}
      local own = {}
      for sid in pairs(spells[id]) do
        own[#own + 1] = sid
        if not union[sid] then union[sid] = true; unionList[#unionList + 1] = sid end
      end
      table.sort(own)
      owned[#owned + 1] = table.concat(own, ",")
      -- the one spell the child tracks, by its name (Name(s) stands for all of a spell's ranks, and keeps a typed or
      -- shift-clicked spell as its ID): another one, or none, means the frames show more than one spell
      local sp = Engine.SingleSpell(cd)
      local num = sp and (sp.id or tonumber(sp.name))
      local nm = sp and sp.name and not tonumber(sp.name) and sp.name or nil
      if not nm and num then
        local okN, name = pcall(C_Spell.GetSpellName, num)
        nm = (okN and type(name) == "string" and not issecretvalue(name)) and name or ("#" .. tostring(num))
      end
      local key = nm and nm:lower() or nil
      if not key or (rowSpell and key ~= rowSpell) then manySpells = true end
      rowSpell = rowSpell or key
      -- %i: the icon StaticSymbol draws (the spell's, else the child's first one)
      local okT, tex = pcall(C_Spell.GetSpellTexture, num or p.firstId)
      local icon = key and (key .. "|" .. tostring((okT and tex and not issecretvalue(tex)) and tex or "")) or nil
      if not icon or (rowIcon and icon ~= rowIcon) then manyIcons = true end
      rowIcon = rowIcon or icon
    end
    table.sort(unionList)
    -- every frame is styled from the first child: a time text that names its spell (%n) or shows its icon
    -- (%i) would read the first child's on every frame
    if #unionList > 1 then
      local fd0 = WA.GetData(ids[1])
      local roles = fd0 and Engine.SubTextRoles(fd0) or {}
      for i, sub in ipairs(fd0 and fd0.subRegions or {}) do
        if roles[i] == "p" or roles[i] == "pair" then
          local keys = Engine.TextKeys(sub.text_text)
          if keys.n or keys.i then
            return nil, T("'%s' shows the spell's name or icon with the time (%%n / %%i), which a group sorted by the time left would draw as the first child's for every aura"):format(tostring(ids[1]))
          end
        end
      end
    end
    local limit = #ids
    if gdata.useLimit then limit = math.max(1, math.min(#ids, math.floor(tonumber(gdata.limit) or #ids))) end
    local candidate = {}
    for k, v in pairs(first.candidate or {}) do candidate[k] = v end
    candidate.includeSpellIDs = union
    local w0, h0 = math.floor((tonumber(w) or 32) + 0.5), math.floor((tonumber(h) or 32) + 0.5)
    local fd = WA.GetData(ids[1])
    local glow, time, notes = Dyn.SortedLooks(fd, w0, h0, kind)
    if borderLooks then
      notes = notes or {}
      notes[#notes + 1] = T("a Stacks condition changes the border, but a sorted row draws every aura with the first child's border")
    end
    if manualIcon then
      notes = notes or {}
      notes[#notes + 1] = T("the Manual Icon is not drawn, as each aura in the row shows its own icon")
    end
    -- the row's signature (a new one builds the row again), the Start's part below; with which of the first child's
    -- sub-texts its frames draw as static texts (the child's conditions and custom code decide it: Engine.PlainSubText)
    local plainSig = {}
    for i, sub in ipairs(fd and type(fd.subRegions) == "table" and fd.subRegions or {}) do
      plainSig[#plainSig + 1] = Engine.PlainSubText(fd, i, sub) and "1" or "0"
    end
    local sig = table.concat({ "sorted", tostring(gdata.sort), grow, tostring(space), tostring(limit),
                               tostring(gdata.selfPoint), table.concat(ids, "\1"), table.concat(owned, "/"),
                               tplLook, unit, filterString, otherKey, time and time.key or "",
                               first.durColor and first.durColor.key or "", tostring(manySpells), tostring(manyIcons),
                               table.concat(plainSig) }, "|")
    -- the row's Start (Engine.RowStart): each frame's one duration text becomes its elapsed gate, so the time
    -- looks and a time-and-stacks text, which need it too, keep it off (so far), and a lone %p goes on the
    -- text twin; nor on this very row (its signature with the Start) after the game refused it when it built
    -- the row or frames made later (Dyn.BreakRowStart): a row changed since tries it again
    local start, startWhy = Engine.RowStart(ids, kind)
    local twin = time and time.twin
    if start then
      local usedBy, role = Engine.UsesDurationText(fd)
      local broken = Dyn.rowStartBroken[gdata.id]
      if time then
        start, startWhy = nil, T("the first child has 'Remaining Duration' conditions, and such a row can have only one of the two (so far)")
      elseif role == "pair" then
        start, startWhy = nil, T("the first child's text '%s' has the time and the stacks in one, and such a row can have only one of the two (so far)")
          :format((usedBy:gsub("|", "||")))
      elseif broken and broken.sig == sig .. "|S" .. start.x then
        start, startWhy = nil, (broken.kind == "later") and T("the game refused it later on (said once in chat)")
                               or T("the game refused it when the row was built (said once in chat)")
      elseif role == "p" then
        twin = {}                   -- no colour of its own: the twin's plan takes the display's (StyleSorted)
      end
    end
    if gdata.animate then
      notes = notes or {}
      notes[#notes + 1] = T("'Animated Expand and Collapse' is not drawn: the game moves the auras to their new places at once")
    end
    -- a bar's icon is a square of the shorter side at its icon side, the bar the rest (AuraBar.lua orient*)
    local geo
    if kind == "aurabar" then
      local is = math.min(w0, h0)
      if not fd.icon then geo = { bar = { 0, 0, w0, h0 } }
      elseif fd.icon_side == "LEFT" then geo = { icon = { 0, (h0 - is) / 2, is }, bar = { is, 0, w0 - is, h0 } }
      else geo = { icon = { w0 - is, (h0 - is) / 2, is }, bar = { 0, 0, w0 - is, h0 } } end
    end
    -- the Start's gate seconds and the containers it takes are built once: a new X builds the row again; the
    -- rest of it goes through the setters (Dyn.ApplyRowStart)
    if start then sig = sig .. "|S" .. start.x end
    return { sorted = true, dir = gdata.sort, grow = grow, axis = g.axis, sign = g.sign, centred = g.centred,
             kind = kind, geo = geo,
             ids = ids, tpl = ids[1], unit = unit, filterString = filterString, candidate = candidate, spells = spells,
             w = w0, h = h0, space = space, limit = limit, selfPoint = gdata.selfPoint or "CENTER",
             glow = glow, time = time, notes = notes, start = start, startWhy = startWhy, twin = twin,
             manySpells = manySpells, manyIcons = manyIcons, sig = sig }
  end

  -- flow per grow: axis, growth (horizontal, vertical) and the corner the first frame takes
  local FLOW = {
    RIGHT = { "x", "Right", "Down", "TOPLEFT" }, LEFT = { "x", "Left", "Down", "TOPRIGHT" },
    DOWN = { "y", "Right", "Down", "TOPLEFT" }, UP = { "y", "Right", "Up", "BOTTOMLEFT" },
    HORIZONTAL = { "x", "Right", "Down", "TOPLEFT" }, VERTICAL = { "y", "Right", "Down", "TOPLEFT" },
  }

  -- A sorted row's containers above the group's own level (their buttons one up). The row: its frames at +3,
  -- their swipe +4, texts +5, border +6, glow holders +6 and glows +7, a Start's gate clip and body at the frame's
  -- own level (Engine.RowRest); with colours on the time left the colour clips +4, swipe +5, texts +6, border and
  -- glow holders +7, glows +8 (Dyn.SortedExtras). The copy row of a Start above all that: its buttons +9, clip and
  -- copy +10, swipe +11, texts +12, border +13 (Engine.RigLevels). The text twin on top, so the %p stays readable
  -- over the flying copies and the colours' glows.
  function Dyn.RowLevels(gp)
    if gp.start then return { sortc = 2, animc = 8, twinc = 14 } end
    return { sortc = 2, twinc = 8 }
  end

  -- A sorted frame's glow and 'Remaining Duration' looks, built once inside the aura button, where they go
  -- with the aura (anchors inside a button are refused once it shows an aura; frames of ours outside that
  -- hang on it stay behind when it goes, and clips there sized by it draw nothing; animations do run
  -- inside it: probe /fdtgate, 2026-10-09). The TIME GATE: the button's duration text, formatted wide below
  -- X and narrow from X up and invisible, hangs by one point GATE_SHIFT left of the frame, so its right end
  -- moves past the frame below X. A clip from the frame's top-left to that end is open below X, one from
  -- that end to the frame's top-right from X up; each holds its side's colour (multiplied over the icon)
  -- and animated glow. Needs no total duration, so it holds for every aura of the row.
  function Dyn.SortedExtras(button, s, gp)
    local level = button:GetFrameLevel()
    -- an icon frame's texts just above its swipe (button + 1); with time looks above the raised swipe (below)
    if s.texts and s.cooldown then
      pcall(s.cooldown.SetFrameLevel, s.cooldown, level + 1)
      pcall(s.texts.SetFrameLevel, s.texts, level + 2)
    end
    local function Content(parent, look, key, hl)
      if look.overlay then
        local t = parent:CreateTexture(nil, "ARTWORK")
        t:SetAllPoints(button)
        t:SetColorTexture(look.overlay[1], look.overlay[2], look.overlay[3], 1)
        pcall(t.SetBlendMode, t, "MOD")
      end
      if look.glow then
        local holder = CreateFrame("Frame", nil, parent)
        holder:SetAllPoints(button)
        holder:SetFrameLevel(hl or (level + 3))
        if not StartAnimatedGlow(holder, look.glow, gp.w, gp.h) then holder:Hide() end
        s[key] = holder
      end
    end
    if not gp.time then
      if gp.glow then Content(button, { glow = gp.glow }, "aglow") end
      return
    end
    local tm = gp.time
    local fmt = Engine.GateFormatter(tm.x, tm.wide)
    if not fmt then return end
    -- the swipe and its countdown numbers above the colour, the texts above them
    pcall(s.cooldown.SetFrameLevel, s.cooldown, level + 2)
    if s.texts then pcall(s.texts.SetFrameLevel, s.texts, level + 3) end   -- the texts above it, untinted by the colours
    local fs = button:CreateFontString(nil, "BACKGROUND", "GameFontHighlight")
    fs:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", -tm.m - Dyn.GATE_SHIFT, -tm.m)
    fs:SetTextColor(1, 1, 1, 0)
    if not pcall(button.SetDurationText, button, fs, { textFormatter = fmt }) then return end
    s.gate = fs
    local late = CreateFrame("Frame", nil, button)
    late:SetClipsChildren(true)
    late:SetFrameLevel(level + 1)
    late:SetPoint("TOPLEFT", button, "TOPLEFT", -tm.m, tm.m)
    late:SetPoint("BOTTOMRIGHT", fs, "BOTTOMRIGHT", 0, 0)
    Content(late, tm.below, "lglow", level + 4)     -- above the border (texts + 1)
    local early = CreateFrame("Frame", nil, button)
    early:SetClipsChildren(true)
    early:SetFrameLevel(level + 1)
    early:SetPoint("BOTTOMLEFT", fs, "BOTTOMRIGHT", 0, 0)
    early:SetPoint("TOPRIGHT", button, "TOPRIGHT", tm.m, tm.m)
    Content(early, tm.above, "eglow", level + 4)
    s.late, s.early = late, early
  end

  -- A sorted row's frame for Progress Bars: the pieces BuildSlot makes for a bar, laid out on the frame
  -- as WA lays out the first child (gp.geo: the icon square on its side, the bar the rest), since the
  -- frame has no WA bar to hang on. ApplyBarLook then styles them like the first child's.
  function Dyn.SortedBarFrame(button, s, gp)
    local g = gp.geo
    s.barBg = button:CreateTexture(nil, "BACKGROUND")
    s.bar = CreateFrame("StatusBar", nil, button)
    s.bar:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", g.bar[1], g.bar[2])
    s.bar:SetSize(math.max(1, g.bar[3]), math.max(1, g.bar[4]))
    s.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    s.bar:SetFrameLevel(button:GetFrameLevel() + 1)
    s.barBg:SetAllPoints(s.bar)
    s.icon = button:CreateTexture(nil, "ARTWORK")
    if g.icon then
      s.icon:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", g.icon[1], g.icon[2])
      s.icon:SetSize(g.icon[3], g.icon[3])
    else
      s.icon:SetSize(1, 1)
      s.icon:SetPoint("CENTER", button, "CENTER")
    end
    pcall(s.icon.SetSnapToPixelGrid, s.icon, false)
    s.texts = CreateFrame("Frame", nil, button)
    s.texts:SetAllPoints(button)
    s.texts:SetFrameLevel(button:GetFrameLevel() + 2)
    s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    s.duration:SetPoint("CENTER")
    s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    s.count:SetPoint("CENTER")
    s.name = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    s.name:SetPoint("CENTER")
    local dirs = Enum and Enum.StatusBarTimerDirection
    local fr = { button = button, shadows = s, isBar = true, barDirection = dirs and dirs.RemainingTime }
    button:SetDurationBar(s.bar, { direction = fr.barDirection })
    button:SetIcon(s.icon)
    button:SetDurationText(s.duration, nil)
    button:SetApplicationCount(s.count, nil)
    button:SetSpellName(s.name)
    return fr
  end

  -- A sorted row's Start that the game did not take, said once in chat per group and kind: "build" (the frames
  -- made with the row: built again without it), "later" (frames made later: built again without it when it
  -- can be), "set" (the setters at safe time), "style".
  Dyn.startSaid = {}
  function Dyn.SayRowStart(st, kind, err)
    local key = tostring(st.gid) .. "|" .. kind
    if Dyn.startSaid[key] then return end
    Dyn.startSaid[key] = true
    local what = (kind == "later" and "refused on frames made later (the row is drawn again without it when it can be)")
                 or (kind == "build" and "failed when the row was built (it is drawn again without it)")
                 or "failed"
    WA.prettyPrint(("%s: engine sorted Start %s: %s"):format(tostring(st.gid), what, tostring(err)))
  end

  -- The game refused a row's Start on frames made with the row (kind "build": the copy row's first batch, a
  -- row frame's gate) or made later (kind "later": a row of more auras than frames gets them in batches of 10,
  -- in combat too): the row is built again without its Start at the next safe time (Dyn.SortPlan reads this;
  -- the children sync again, and the new signature applies them when it is safe). Kept with the row's
  -- signature: the same row is not tried again this session, a row changed since (another X, other children)
  -- is. Till then the row's frames made from now on take no gate (st.startBroken; not st.startOK, which keeps
  -- the copies that work updated and styled): a copy without its gate is never seen, and a frame shut under
  -- it would show nothing for X s of each new aura.
  Dyn.rowStartBroken = {}
  function Dyn.BreakRowStart(st, kind, err)
    st.startBroken = true
    local broken = Dyn.rowStartBroken[st.gid]
    if broken and broken.sig == st.sig then return end
    Dyn.rowStartBroken[st.gid] = { kind = kind, sig = st.sig }
    Dyn.SayRowStart(st, kind, err)
    local gdata = WA.GetData(st.gid)
    if gdata then Requeue(gdata) end
  end

  -- A copy made later whose hand-over the game refused (in combat, maybe): handed over when the row is placed
  -- at the next safe time (Dyn.ApplyRowStart); till then it stands still where its frame is shut.
  function Dyn.RetryRowStart(st)
    if st.retryQueued then return end
    st.retryQueued = true
    C_Timer.After(0, function()
      st.retryQueued = nil
      local r = RegionOf(st.gp.tpl)
      if r and attachments[r] then Dyn.Schedule(r) end
    end)
  end

  -- A row's styling put off while WA zooms its first child's region to nearly nothing or mirrors it
  -- (StyleSorted): the row placed again a moment later, 20 times at most (WA's Starts last a second or two;
  -- false after that: styled as it reads).
  function Dyn.RetryStyle(st)
    if st.styleQueued then return true end
    st.styleTries = (st.styleTries or 0) + 1
    if st.styleTries > 20 then return false end
    st.styleQueued = true
    C_Timer.After(0.05, function()
      st.styleQueued = nil
      local r = RegionOf(st.gp.tpl)
      if r and attachments[r] then Dyn.Schedule(r) end
    end)
    return true
  end

  -- A sorted row's Start (gp.start, Engine.RowStart) is played on a COPY ROW: a third aura group of the same
  -- auras sorted the same way on the same spot (as the text twin: /fdtwin), above the row, whose frames each
  -- carry a copy that the game animates (Engine.RowStartRig); the row's own frames shut their drawing for X s
  -- (Engine.RowRest). Built before the row, so its frames know whether to. The first batch not taken
  -- (st.startOK false): no copy row, the row as without a Start, said once, and built again without it
  -- (Dyn.BreakRowStart, so its status lines say so). A copy made later without its gate or its group: the
  -- row's frames made from then on take no gate, and the row is built again without its Start; a refused
  -- hand-over is tried again (Dyn.RetryRowStart). The two aura groups make their later batches each in its
  -- own update, in no fixed order: a copy that has its gate but no group stands in at rest for a frame made
  -- with its gate before it.
  function Dyn.SortedStartTwin(st, gp, gregion)
    local a = CreateFrame("AuraContainer", nil, st.root, "CustomAuraContainerTemplate")
    st.animc, st.aframes, st.start = a, {}, gp.start
    local f = FLOW[gp.grow] or FLOW.RIGHT
    local A, D = AnchorUtil and AnchorUtil.FlowLayoutAxis, AnchorUtil and AnchorUtil.FlowDirection
    if f[1] == "y" and A then a:SetFlowLayoutAxis(A.Vertical) end
    if D then a:SetFlowLayoutGrowthDirection(D[f[2]], D[f[3]]) end
    a:SetFlowLayoutAnchorPoint(f[4])
    a:SetPoint(gp.selfPoint, gregion, gp.selfPoint)
    a:SetFrameLevel(gregion:GetFrameLevel() + Dyn.RowLevels(gp).animc)
    local M, Dir = AuraContainerSortMethod, AuraContainerSortDirection
    local later = false                         -- the first batch is made inside AddAuraGroup
    local ok, err = pcall(a.AddAuraGroup, a, KEY .. "S", gp.filterString, {
      candidateFilters = gp.candidate,
      maxFrameCount = gp.limit,
      sortMethod = M and M.ExpirationOnly,
      sortDirection = Dir and (gp.dir == "descending" and Dir.Reverse or Dir.Normal),
      layout = { elementWidth = gp.w, elementHeight = gp.h, elementSpacing = gp.space },
      initializeFrame = function(button)
        button:SetSize(gp.w, gp.h)
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
        local okR, rig = pcall(Engine.RowStartRig, button, st.start)
        if not (okR and type(rig) == "table") then rig = { button = button, err = rig } end
        rig.rowCopy = true
        st.aframes[#st.aframes + 1] = rig
        if not later then return end
        if not (rig.x and rig.ag) then
          Dyn.BreakRowStart(st, "later", rig.err or "the game took no elapsed-time text")
        elseif not rig.added then
          Dyn.RetryRowStart(st)
        end
        -- a later batch; one without its gate is never seen
        if rig.x and st.styled then pcall(Dyn.StyleSortedFrame, st, rig) end
      end,
    })
    later = true
    local good = ok and #st.aframes > 0
    local why = not ok and err or nil
    for _, rig in ipairs(st.aframes) do
      good = good and rig.x ~= nil and rig.added == true
      why = why or rig.err
    end
    st.startOK = good
    if good then pcall(a.SetUnit, a, gp.unit); return end
    pcall(a.SetUnit, a, nil)
    a:Hide()
    Dyn.BreakRowStart(st, "build", why or "the game took no elapsed-time text or animation")
  end

  -- At safe time (PlaceSorted): every copy to the row's Start through the setters (an edit that keeps the
  -- gate's seconds; new ones build the row again), and the hand-over of one the game refused then.
  function Dyn.ApplyRowStart(st, gp)
    if not gp.start then return end
    st.start = gp.start
    for _, rig in ipairs(st.aframes) do
      if rig.ag then
        local ok, err = pcall(Engine.ConfigureRowRig, rig, gp.start)
        if not ok then Dyn.SayRowStart(st, "set", err) end
      end
    end
  end

  -- every sorted row styled again on its next placing (a new UI scale)
  function Dyn.Unstyle() for _, st in pairs(states) do st.styled = nil end end

  local function SortedState(gregion, gid, gp)
    local st = states[gid]
    if st and st.sig == gp.sig and st.gregion == gregion then return st end
    Retire(st)
    st = { sig = gp.sig, gregion = gregion, gp = gp, gid = gid, links = {}, lg = {}, tg = {}, frames = {} }
    st.root = CreateFrame("Frame", nil, gregion, "DisableUntrustedLayoutScriptsTemplate")
    st.root:SetAllPoints(gregion)
    states[gid] = st
    local c = CreateFrame("AuraContainer", nil, st.root, "CustomAuraContainerTemplate")
    st.sortc = c
    local f = FLOW[gp.grow] or FLOW.RIGHT
    local A, D = AnchorUtil and AnchorUtil.FlowLayoutAxis, AnchorUtil and AnchorUtil.FlowDirection
    if f[1] == "y" and A then c:SetFlowLayoutAxis(A.Vertical) end
    if D then c:SetFlowLayoutGrowthDirection(D[f[2]], D[f[3]]) end
    c:SetFlowLayoutAnchorPoint(f[4])
    -- WA hangs the first child by the group's anchor point on the same point of the group
    c:SetPoint(gp.selfPoint, gregion, gp.selfPoint)
    local levels = Dyn.RowLevels(gp)
    c:SetFrameLevel(gregion:GetFrameLevel() + levels.sortc)
    local M, Dir = AuraContainerSortMethod, AuraContainerSortDirection
    if gp.start then Dyn.SortedStartTwin(st, gp, gregion) end    -- first: the row's frames shut only with it
    local ok, err = pcall(c.AddAuraGroup, c, KEY, gp.filterString, {
      candidateFilters = gp.candidate,
      maxFrameCount = gp.limit,
      sortMethod = M and M.ExpirationOnly,
      sortDirection = Dir and (gp.dir == "descending" and Dir.Reverse or Dir.Normal),
      layout = { elementWidth = gp.w, elementHeight = gp.h, elementSpacing = gp.space },
      initializeFrame = function(button)
        button:SetSize(gp.w, gp.h)
        pcall(button.SetMouseClickEnabled, button, false)
        pcall(button.EnableMouseMotion, button, false)
        local s = {}
        if gp.kind == "aurabar" then
          local fr = Dyn.SortedBarFrame(button, s, gp)
          Dyn.SortedExtras(button, s, gp)
          st.frames[#st.frames + 1] = fr
          if st.styled then pcall(Dyn.StyleSortedFrame, st, fr) end   -- a later batch
          return
        end
        -- with the row's Start: the frame's drawing in a body behind its elapsed gate (Engine.RowRest), so it
        -- shows from X s on, when its copy is gone; the animated glow stays on the button and shows at once.
        -- No gate: drawn as without a Start, and the row built again without it (one of its first frames, or
        -- one made later: st.rowBuilt). None either once the Start broke (st.startBroken: a copy made later
        -- took no gate or group), so no frame waits shut under a copy that is not drawn
        local parent = button
        if st.startOK and not st.startBroken then
          local okR, body, gate, rest, zero = pcall(Engine.RowRest, button, st.start)
          if okR and body then parent, s.body, s.egate, s.rest, s.zeroText = body, body, gate, rest, zero
          else
            Dyn.BreakRowStart(st, st.rowBuilt and "later" or "build",
                              okR and "the game took no elapsed-time text on the row" or body)
          end
        end
        s.icon = parent:CreateTexture(nil, "ARTWORK")
        s.icon:SetAllPoints(button)
        pcall(s.icon.SetSnapToPixelGrid, s.icon, false)
        pcall(s.icon.SetTexelSnappingBias, s.icon, 0)
        s.cooldown = CreateFrame("Cooldown", nil, parent, "CooldownFrameTemplate")
        s.cooldown:SetAllPoints(s.icon)
        pcall(s.cooldown.SetDrawBling, s.cooldown, false)
        local fmt = Private.ForeverAuraCountdownFormatter()
        if fmt then pcall(s.cooldown.SetCountdownFormatter, s.cooldown, fmt) end
        -- the texts above the swipe (Dyn.SortedExtras sets the levels), in the frame's drawing: with a Start the body,
        -- so they shut with it while the copy flies
        s.texts = CreateFrame("Frame", nil, parent)
        s.texts:SetAllPoints(button)
        s.duration = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.duration:SetPoint("CENTER")
        s.count = s.texts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        s.count:SetPoint("CENTER")
        s.glow = parent:CreateTexture(nil, "OVERLAY")
        s.glow:Hide()
        button:SetIcon(s.icon)
        button:SetDurationCooldown(s.cooldown)
        if not s.body then button:SetDurationText(s.duration, nil) end   -- else the gate is the duration text
        button:SetApplicationCount(s.count, nil)
        Dyn.SortedExtras(button, s, gp)
        local fr = { button = button, shadows = s, body = s.body }
        st.frames[#st.frames + 1] = fr
        if st.styled then pcall(Dyn.StyleSortedFrame, st, fr) end   -- a later batch
      end,
    })
    st.rowBuilt = true                                     -- frames from here on come in later batches
    st.rowOn = table.concat(gp.ids, "\1")                  -- made with every child's spells (Dyn.GateRow)
    if not ok then
      if st.animc then Retire(st) end                      -- no copy row without its row
      st.err = tostring(err)
      return st
    end
    pcall(c.SetUnit, c, gp.unit)
    -- the text twin (Dyn.SortedLooks, Dyn.SortPlan): the same auras sorted the same way on the same spot, above
    -- the row's colours and glows (and a Start's copies); each frame holds only the %p text (its duration text)
    -- and an icon never seen
    if gp.twin then
      local t = CreateFrame("AuraContainer", nil, st.root, "CustomAuraContainerTemplate")
      st.twinc, st.tframes = t, {}
      if f[1] == "y" and A then t:SetFlowLayoutAxis(A.Vertical) end
      if D then t:SetFlowLayoutGrowthDirection(D[f[2]], D[f[3]]) end
      t:SetFlowLayoutAnchorPoint(f[4])
      t:SetPoint(gp.selfPoint, gregion, gp.selfPoint)
      -- just above the row's highest piece: the row's buttons at +3, their glow holders at +6, the glows at +7 (with
      -- colours on the time left +7 and +8: Dyn.SortedExtras);
      -- with a Start above its copy row (Dyn.RowLevels)
      t:SetFrameLevel(gregion:GetFrameLevel() + levels.twinc)
      local okT, errT = pcall(t.AddAuraGroup, t, KEY .. "T", gp.filterString, {
        candidateFilters = gp.candidate,
        maxFrameCount = gp.limit,
        sortMethod = M and M.ExpirationOnly,
        sortDirection = Dir and (gp.dir == "descending" and Dir.Reverse or Dir.Normal),
        layout = { elementWidth = gp.w, elementHeight = gp.h, elementSpacing = gp.space },
        initializeFrame = function(button)
          button:SetSize(gp.w, gp.h)
          pcall(button.SetMouseClickEnabled, button, false)
          pcall(button.EnableMouseMotion, button, false)
          local ts = {}
          ts.icon = button:CreateTexture(nil, "ARTWORK")
          ts.icon:SetSize(1, 1)
          ts.icon:SetPoint("CENTER")
          ts.icon:SetAlpha(0)
          ts.duration = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
          ts.duration:SetPoint("CENTER")
          button:SetIcon(ts.icon)
          button:SetDurationText(ts.duration, nil)
          local fr = { button = button, shadows = ts, twin = true }
          st.tframes[#st.tframes + 1] = fr
          if st.styled then pcall(Dyn.StyleSortedFrame, st, fr) end   -- a later batch
        end,
      })
      if not okT then Retire(st); st.err = tostring(errT); return st end   -- the row without its twin: neither
      pcall(t.SetUnit, t, gp.unit)
    end
    return st
  end

  -- every frame in the first child's look; texts that hang on the first child's frames hang on the same
  -- place within each frame (read out of combat, from WA's layout of that child)
  -- one frame in the first child's look, from StyleSorted's st.ctx. Also a frame the game makes later, in its
  -- initializeFrame: a row of more than 10 auras gets its frames in batches of 10 as they are needed, in
  -- combat too, and those used to keep the bare look of their making.
  function Dyn.StyleSortedFrame(st, fr)
    local ctx = st.ctx
    if not ctx then return false end
    -- a copy row's frame (Dyn.SortedStartTwin): hung on its own copy, read no place of WA's; a failure never
    -- keeps the row from its look
    fr.noSpellTexts, fr.noIconTexts = ctx.manySpells or nil, ctx.manyIcons or nil
    if fr.rowCopy then
      local ok, err = pcall(Engine.StyleRowCopy, fr, ctx)
      if not ok then Dyn.SayRowStart(st, "style", err) end
      return true
    end
    fr.anchors = setmetatable({}, { __mode = "k" })
    fr.chainRetry = nil
    if fr.twin then MirrorTexts(fr, ctx.region, ctx.data, true, ctx.twinPlan)
    else ApplySlotLook(fr, ctx.region, ctx.data, ctx.plan) end
    -- colours that change with the time left are multiplied over a white icon
    if ctx.overlay and not fr.twin then fr.shadows.icon:SetVertexColor(1, 1, 1, 1) end
    for obj, pts in pairs(fr.anchors) do
      local out = {}
      for i, p in ipairs(pts) do
        local rel = p[2]
        if type(rel) == "table" and rel ~= fr.button and Under(rel, ctx.region) then
          -- WA's places, read once per styling (a later frame may be made in combat), as at rest: divided by
          -- WA's zoom of the region (ctx.kx / ky, StyleSorted), with which its icon and inner / outer frames scale
          local r = ctx.rects[rel]
          if not r then
            local l, b, w, h = Rect(rel)
            if not l then return false end
            r = { l, b, w, h }
            ctx.rects[rel] = r
          end
          local q = FRAC[tostring(p[3] or p[1]):upper()] or FRAC.CENTER
          out[i] = { p[1], fr.button, "BOTTOMLEFT", (r[1] - ctx.gl + q[1] * r[3]) * ctx.kx + (p[4] or 0),
                     (r[2] - ctx.gb + q[2] * r[4]) * ctx.ky + (p[5] or 0) }
        else
          out[i] = p
        end
      end
      obj:ClearAllPoints()
      for _, p in ipairs(out) do obj:SetPoint(p[1], p[2], p[3], p[4] or 0, p[5] or 0) end
    end
    return true
  end

  local function StyleSorted(st, gp)
    if st.styled then return true end
    local tplData, tplRegion = WA.GetData(gp.tpl), RegionOf(gp.tpl)
    local tplPlan = tplData and tplData.uid and decided[tplData.uid]
    if not (tplData and tplRegion and tplPlan) then return false end
    local gl, gb = Rect(tplRegion)
    if not gl then return false end
    -- WA plays the children's own Start and Main on their regions, hidden here: a zoom (Grow, Shrink, Pulse
    -- ...: Icon:Scale) resizes the first child's, and its icon and inner / outer frames with it, so its places
    -- are read as at rest, divided by that zoom (sizes: RegionSize). One zoomed to nearly nothing or mirrored
    -- is read again a moment later (Dyn.RetryStyle), as it is once that was tried long enough.
    local zx, zy = tonumber(tplRegion.scalex) or 1, tonumber(tplRegion.scaley) or 1
    if not (zx >= 0.1 and zy >= 0.1) then
      if Dyn.RetryStyle(st) then return false end
      zx, zy = 1, 1
    end
    local twin = gp.twin
    local twinPlan = twin and setmetatable({ twinOnlyP = true, durColor = twin.color }, { __index = tplPlan })
    -- glows are the frames' own animated ones (SortedExtras), not the static texture
    if FG() and (gp.glow or gp.time) then tplPlan = setmetatable({ noGlow = true }, { __index = tplPlan }) end
    -- the %p is the twin's; with a Start the frame's duration text is its gate, which no text may take over
    if twin or gp.start then tplPlan = setmetatable({ twinNoP = true }, { __index = tplPlan }) end
    st.ctx = { data = tplData, region = tplRegion, plan = tplPlan, twinPlan = twinPlan, gl = gl, gb = gb,
               kx = 1 / zx, ky = 1 / zy, overlay = gp.time and gp.time.overlay, rects = {},
               borderOn = st.startOK and Engine.OwnBorder(tplData, tplPlan) or nil,    -- the copies' border
               manySpells = gp.manySpells, manyIcons = gp.manyIcons }   -- static texts left out (Engine.DrawPlainSubs)
    local again = false
    local all = {}
    for _, fr in ipairs(st.frames) do all[#all + 1] = fr end
    for _, fr in ipairs(st.tframes or {}) do all[#all + 1] = fr; fr.twin = true end
    if st.startOK then
      for _, fr in ipairs(st.aframes) do all[#all + 1] = fr; fr.rowCopy = true end
    end
    for _, fr in ipairs(all) do
      if not Dyn.StyleSortedFrame(st, fr) then st.ctx = nil; return false end
      again = again or fr.chainRetry or false
    end
    st.styled = not again   -- a centred text measured before its font was loaded: styled again next time
    st.styleTries = nil
    return true
  end

  local function PlaceSorted(att, region, data, gp, gregion, gid)
    local st = SortedState(gregion, gid, gp)
    if att.dyn and att.dyn ~= st then Dyn.Release(att, region) end   -- was packed: back on its own place first
    if st.err then
      if not failReported then
        failReported = true
        WA.prettyPrint(("%s: engine sorted group failed: %s"):format(tostring(region.id), st.err))
      end
      att.dynRetry = nil                               -- nothing to try again: a retry left over would come every frame
      Dyn.Release(att, region)
      return false
    end
    Dyn.GateRow(st)
    -- not styled yet when the first child has not been laid out: tried again when WA shows it (tries while the
    -- display is hidden do not count, as in Dyn.Place)
    if StyleSorted(st, gp) then att.dynRetry = nil else att.dynRetry = ((region:IsVisible() and att.dynRetry) or 0) + 1 end
    if st.startOK then Dyn.ApplyRowStart(st, gp) end
    att.dyn = st
    if not att.sortHidden then att.host:SetAlpha(0); att.sortHidden = true end
    HideWASubs(att, region, data)
    return true
  end

  function Dyn.Place(att, region, data, plan)
    local gdata = ParentOf(data)
    local gp = gdata and Dyn.Refresh(gdata)
    local gregion = gp and RegionOf(gdata.id)
    local k
    for i, id in ipairs(gp and gp.ids or {}) do if id == data.id then k = i end end
    -- no row (any more): a retry left over from a row would bring the display back every frame, with nothing to place
    if not (gp and gregion and k) then att.dynRetry = nil; Dyn.Release(att, region); return false end
    if gp.sorted then return PlaceSorted(att, region, data, gp, gregion, gdata.id) end
    if att.sortHidden then att.sortHidden = nil; att.host:SetAlpha(1) end   -- was in a sorted row
    local st = State(gregion, gdata.id, gp)
    local w, h = RegionSize(region)
    local ok, err = AnchorStart(st)
    if ok then ok, err = EnsureLink(st, data.id, k, plan, w, h) end
    if ok then
      att.dyn = st                                   -- from here on, Release puts the host back
      ok = PlaceHost(att, region, st, data.id, w, h)
    end
    if not ok then
      if err and not failReported then
        failReported = true
        WA.prettyPrint(("%s: engine dynamic group failed: %s"):format(tostring(region.id), tostring(err)))
      end
      -- no place to read yet (nothing of the group shown): tried again when WA lays the display out, counted as below
      -- (tries while the display is hidden do not count); a failure said in chat is not tried again
      att.dynRetry = (not err) and (((region:IsVisible() and att.dynRetry) or 0) + 1) or nil
      Dyn.Release(att, region)
      return false
    end
    local tries = att.dynRetry
    att.dynRetry = nil
    -- a bar whose icon is off: WA's icon has no place then (AuraBar.lua clears its points and sets none), so ours (hidden,
    -- ApplyBarLook) has none to move to; counted as not placed, it was tried again on every frame (Icon is not a look
    -- property: the variants' icons are off with the display's)
    local function Skip(a, obj) return a.isBar and not data.icon and obj == a.shadows.icon end
    local placed = true
    for obj, pts in pairs(att.anchors or {}) do
      if not Skip(att, obj) and not Rebase(att, region, obj, pts) then placed = false end
    end
    -- the looks' variants (time or stack conditions) sit on the host already; their copies on WA's frames move too
    for _, v in pairs(att.variants or {}) do
      for obj, pts in pairs(v.anchors or {}) do
        if not Skip(v, obj) and not Rebase(att, region, obj, pts, v) then placed = false end
      end
    end
    -- a copy that could not be placed yet (the display hidden): again when WA lays the display out, a few times. Tries
    -- while the display is shown go on counting, so one that never finds a place (a text on a frame WA does not lay
    -- out) stops after a few; while it is hidden they do not count, so it is placed once WA shows it.
    if not placed then att.dynRetry = ((region:IsVisible() and tries) or 0) + 1 end
    -- one WA never showed whose own frames cannot be read: all of it stays on WA's place until it shows, not a part of it
    if not placed and not att.dynCross and not region:IsShown() then Dyn.Release(att, region); return false end
    -- worked out, not measured (Dyn.AnchorUnseen): placed once more as WA shows it (Engine.OnLayout; in a fight, after it)
    if st.unseen and not att.dynRetry then att.dynRetry = 1 end
    HideWASubs(att, region, data)
    return true
  end

  -- A display that stops being a packed slot (off, preview, Missing, ...): its group re-plans.
  function Dyn.Leave(att, region, data)
    att.dynRetry = nil
    Dyn.Release(att, region)
    local gdata = ParentOf(data)
    if gdata then Dyn.Refresh(gdata) end
  end

  Engine.DynPlan, Engine.DynNote, Engine.DynFlushLoads = Dyn.Plan, Dyn.Note, Dyn.FlushLoads   -- the note: Engine.Verdict

  -- A container does not refresh itself when its unit token points at another unit (a new target):
  -- the links and totals of every chain on that unit are told, like the display slots. Missed, a link
  -- kept the old target's aura and its child's successors sat one place too far (seen 2026-10-03/04).
  function Dyn.UpdateUnit(unit)
    for _, st in pairs(states) do
      for id, rec in pairs(st.lg) do
        if unit == nil or rec.unit == unit then pcall(st.links[id].UpdateAllAuras, st.links[id]) end
      end
      for j, hc in ipairs(st.half or {}) do
        if unit == nil or st.hunit[j] == unit then pcall(hc.UpdateAllAuras, hc) end
      end
      if st.sortc and (unit == nil or st.gp.unit == unit) then pcall(st.sortc.UpdateAllAuras, st.sortc) end
      if st.twinc and (unit == nil or st.gp.unit == unit) then pcall(st.twinc.UpdateAllAuras, st.twinc) end
      if st.animc and st.startOK and (unit == nil or st.gp.unit == unit) then pcall(st.animc.UpdateAllAuras, st.animc) end
    end
  end
  Engine.DynUpdateUnit = Dyn.UpdateUnit                 -- for the tests

  -- A child that could not be placed (its group not shown yet) tries again once WA shows it, a few times.
  local onLayout = Engine.OnLayout
  function Engine.OnLayout(region)
    onLayout(region)
    local att = attachments[region]
    if att and att.dynRetry and att.dynRetry <= 3 and not att.dynQueued and region:IsVisible() then
      att.dynQueued = true
      C_Timer.After(0, function() att.dynQueued = nil; Dyn.Schedule(region) end)
    end
  end
end

-- Looks for conditions on stacks (Engine.StackLooks): the first look is the display's own slot, behind
-- its own Stack Count gates; every further look is a variant: a host of its own inside the display's
-- host (so it moves, shows and hides with it), with its own gates, aura slot (same aura), glow clip and
-- look, styled by the same code from the display's data with that look's changes applied.
do
  -- the data with a look's changes applied (copies only what changes)
  function Engine.LookData(data, look)
    if not look or #look.changes == 0 then return data end
    local d = {}
    for k, v in pairs(data) do d[k] = v end
    local subs = {}
    for i, sub in ipairs(data.subRegions or {}) do subs[i] = sub end
    d.subRegions = subs
    for _, chg in ipairs(look.changes) do
      local v = chg.value
      if type(v) == "table" then
        local c = {}
        for k, x in pairs(v) do c[k] = x end
        v = c
      end
      if #chg.path == 2 then
        local i, key = chg.path[1], chg.path[2]
        local copy = {}
        for k, x in pairs(subs[i] or {}) do copy[k] = x end
        copy[key] = v
        subs[i] = copy
      else
        d[chg.path[1]] = v
      end
    end
    return d
  end

  -- the plan with a look's stack range as its Stack Count (false: no gate)
  function Engine.LookPlan(plan, look)
    if not look then return plan end
    local st = false
    if look.ge or look.le then
      st = { ge = look.ge, le = look.le, key = ("%s-%s"):format(tostring(look.ge or ""), tostring(look.le or "")) }
    end
    return setmetatable({ stacks = st, timeGate = look.time or false }, { __index = plan })
  end

  -- alpha: on the look's outer gate, which holds all the look draws (not on the host: the other looks'
  -- hosts sit inside the display's host and would inherit it). The gates sit inside the region, which WA
  -- keeps at the display's own alpha.
  function Engine.LookAlpha(att, data, ldata)
    local base, want = tonumber(data.alpha) or 1, tonumber(ldata.alpha) or tonumber(data.alpha) or 1
    local a = (base > 0) and math.min(1, math.max(0, want / base)) or 1
    local gate = att.gates and att.gates.ge
    if gate and att.lookAlpha ~= a then gate:SetAlpha(a); att.lookAlpha = a end
  end

  -- frame levels inside a variant's host, as ApplyUnguarded sets them for a slot
  local function Levels(v)
    local c, sh = v.container, v.shadows
    if v.underBorders then Engine.BorderLevels(v.underBorders) end   -- a copy's border in its Missing clip ('All', 'Unaffected')
    if not v.button then return end                 -- a Missing copy (Engine.ApplyCopies) has no slot button
    pcall(v.button.SetFrameLevel, v.button, c:GetFrameLevel())
    if v.isBar and sh.bar then
      pcall(sh.bar.SetFrameLevel, sh.bar, c:GetFrameLevel() + 1)
      pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
    elseif (v.isPic or v.isMotion or v.isModel or v.isText) and sh.texts then
      pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
    elseif v.isTex and sh.texClip then
      pcall(sh.bar.SetFrameLevel, sh.bar, c:GetFrameLevel() + 1)
      pcall(sh.texClip.SetFrameLevel, sh.texClip, c:GetFrameLevel() + 1)
      pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
    elseif sh.cooldown and sh.texts then           -- an icon: its swipe, its texts above it
      pcall(sh.cooldown.SetFrameLevel, sh.cooldown, c:GetFrameLevel() + 1)
      pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
    end
    Engine.BorderLevels(sh)                         -- after: the borders lie just above the texts
  end

  local MAX_VARIANTS = 4
  Engine.CopyLevels = Levels

  function Engine.ApplyVariants(att, region, data, plan, on)
    local looks = on and plan and plan.looks or nil
    att.variants = att.variants or {}
    for i = 2, MAX_VARIANTS do
      local look = looks and looks[i]
      local v = att.variants[i]
      if look then
        if not v then
          v = { region = region, shadows = {}, isBar = att.isBar, isTex = att.isTex, isPic = att.isPic,
                isMotion = att.isMotion, isModel = att.isModel, isText = att.isText, variantOf = att }
          v.host, v.container, v.gates = BuildHost(region, att.host, att.gates.win)
          att.variants[i] = v
        end
        if not v.slotBuilt then
          if BuildSlot(v, region, plan) then v.slotFilter, v.slotKey = plan.filterString, plan.key end
        else
          local c = v.container
          if v.slotFilter ~= plan.filterString then c:SetAuraSlotFilterString(KEY, plan.filterString); v.slotFilter = plan.filterString end
          if v.slotKey ~= plan.key then c:SetAuraSlotCandidateFilters(KEY, plan.candidate); v.slotKey = plan.key end
          c:SetAuraSlotEnabled(KEY, true)
        end
        if v.slotBuilt then
          local ldata = Engine.LookData(data, look)
          local fg = true
          if plan.missingPart then fg = select(2, Engine.RefreshGlows(data, ldata)) end
          local glowSub = fg and GlowSub(ldata)
          if glowSub then
            local w, h = RegionSize(region)
            v.pclipShown = EnsurePresentClip(v, region, plan, AnimatedGlowMargin(w, h, glowSub))
          else
            DisablePresentClip(v)
          end
          Engine.ApplyStacks(v, Engine.LookPlan(plan, look), true)
          Engine.ApplyTimeGate(v, Engine.LookPlan(plan, look), true)
          if v.unit ~= plan.unit then v.container:SetUnit(plan.unit); v.unit = plan.unit; v.member = Engine.MemberKey(plan.unit) end
          local okL, errL = pcall(ApplySlotLook, v, region, ldata, fg and plan or setmetatable({ noGlow = true }, { __index = plan }))
          if not okL then
            -- as the display's own look (ApplyUnguarded): no border of an earlier look stays behind, on this look nor on
            -- the ones after it, which the error leaves as they were
            for j = i, MAX_VARIANTS do
              local vj = att.variants[j]
              if vj then pcall(Engine.StyleBorders, vj.shadows, nil, nil, nil, nil, nil); vj.borderOn = nil end
            end
            error(errL, 0)
          end
          Levels(v)
          -- the look's stack range: a look shown from 2 stacks up never shows with the aura (Engine.AnimPlan)
          pcall(Engine.ApplyStartAnim, v, region, ldata, Engine.LookPlan(plan, look), plan.unit, true)
          Engine.LookAlpha(v, data, ldata)
          att.mirrored = att.mirrored or {}
          for ri, tag in pairs(v.mirrored or {}) do att.mirrored[ri] = tag end
          v.host:Show()
        else
          v.host:Hide()
        end
      elseif v then
        if v.slotBuilt then pcall(v.container.SetAuraSlotEnabled, v.container, KEY, false) end
        pcall(Engine.StopStartAnim, v)
        v.host:Hide()
      end
    end
  end
end

-- Who a unit token stands for, as a container last saw it (a.member, taken at SetUnit and at each refresh):
-- the GUID, "" for no one, nil when it cannot be told (a secret GUID), which never matches, so such a
-- container is always refreshed (Engine.RefreshContainers on a roster change). With it whether the game
-- sends that member's auras: one who comes back online or into checking range is no new GUID, and the
-- container may still show what it had before.
function Engine.MemberKey(u)
  if not (UnitExists and UnitGUID) then return nil end
  if not UnitExists(u) then return "" end
  local g = UnitGUID(u)
  if issecretvalue(g) or type(g) ~= "string" then return nil end
  local on = UnitIsConnected and UnitIsConnected(u)
  local seen = UnitIsVisible and UnitIsVisible(u)
  if issecretvalue(on) or issecretvalue(seen) then return nil end
  return g .. (on == false and "|off" or "") .. (seen == false and "|far" or "")
end

-- Are you in a raid? Plain roster state; should the game ever keep it secret, whether raid1 is there tells (kept
-- secret too: not in a raid, your party's tokens, which name your own group in a raid as well).
function Engine.InRaid()
  if IsInRaid then
    local ok, r = pcall(IsInRaid)
    if ok and not issecretvalue(r) and type(r) == "boolean" then return r end
  end
  local ex = UnitExists and UnitExists("raid1")
  return (not issecretvalue(ex) and ex) and true or false
end

-- Is this token you? For Ignore Self on raid tokens, whose index moves with the roster: by your GUID (plain
-- for group members), else by UnitIsUnit (secret on maps that restrict comparing units), else not you.
local myGUID
function Engine.IsSelf(u)
  if myGUID == nil and UnitGUID then
    local g = UnitGUID("player")
    if not issecretvalue(g) and type(g) == "string" then myGUID = g end
  end
  local g = myGUID and UnitGUID and UnitGUID(u)
  if not issecretvalue(g) and type(g) == "string" then return g == myGUID end
  if UnitIsUnit then
    local ok, r = pcall(UnitIsUnit, u, "player")
    if ok and not issecretvalue(r) and type(r) == "boolean" then return r end
  end
  return false                        -- cannot be told: you are counted (the status line says so)
end

-- Dev toggle (SavedVariables foreverEngine.devRaidAlias, '/faengine devalias', after a /reload): raid1..raid40
-- copies stand for you, party1, party2 and party3 in turn, so 40 copies per display can be seen and timed
-- with 4 players. The status line says so. Read once per session (Engine.devAlias), so every display and
-- its status line agree until the next /reload.
local RAID_ALIAS = { "player", "party1", "party2", "party3" }
function Engine.DevRaidAlias()
  if Engine.devAlias == nil then
    local sv = SV()
    if not sv then return false end
    Engine.devAlias = (sv.foreverEngine and sv.foreverEngine.devRaidAlias) and true or false
  end
  return Engine.devAlias
end
function Engine.CopyToken(u)
  local n = Engine.DevRaidAlias() and tonumber(u:match("^raid(%d+)$"))
  return n and RAID_ALIAS[(n - 1) % 4 + 1] or u
end

-- has a display made its copies for the raid (Explain: the status line)
function Engine.RaidCopiesMade(data)
  for region, att in pairs(attachments) do
    if att.raidBuilt and att.want and data and region.id == data.id then return true end
  end
  return false
end

-- Group triggers (Engine.GroupTrigger): a copy of the display per member, inside the display's host, each with
-- its own container on its member's unit token: Found copies draw the member's aura where it is, Missing
-- copies the display while the member lacks it. Engine.GateCopies shows a copy only while its member is
-- there (and alive / online when the trigger ignores the others), from plain unit state.
do
  -- Auto-clone in a Dynamic Group that groups by unit frame: the copies hang on the members' frames, which
  -- WA would do with its clones; they live under a root of their own, since WA hides a region without a
  -- unit in such a group (and the display's region is that). Otherwise they stay in the display's host.
  local function Layout(data, plan)
    if not (plan.group and plan.group.clones) then return "stack" end
    local gdata = data.parent and WA.GetData(data.parent)
    if not (gdata and gdata.regionType == "dynamicgroup") then return "stack" end
    if gdata.useAnchorPerUnit then return gdata.anchorPerUnit == "UNITFRAME" and "frame" or "stack", gdata end
    return "row", gdata
  end
  Engine.CopyLayout = Layout

  -- Is the raid's set of copies part of a display (Engine.GroupTrigger's raidUnits)? Smart Group's and Raid's,
  -- but not Smart Group's clones in a row: 40 fixed places would run off the screen, so those keep to your
  -- party in a raid too, as before (a row of the raid is Unit 'Raid''s).
  function Engine.RaidSet(g, layout)
    return (g.raid and not (layout == "row" and g.scope == "group")) and true or false
  end

  local function Copy(att, region, u, layout)
    local set = (layout == "frame") and "fcopies" or "copies"
    att[set] = att[set] or {}
    local cp = att[set][u]
    if not cp then
      cp = { region = region, shadows = {}, isBar = att.isBar, isTex = att.isTex, isPic = att.isPic,
             isMotion = att.isMotion, isModel = att.isModel, isText = att.isText, copyOf = att, copyUnit = u,
             scope = u:find("^raid") and "raid" or "party" }
      if layout == "frame" then
        if not att.copyRoot then
          att.copyRoot = CreateFrame("Frame", nil, UIParent, "DisableUntrustedLayoutScriptsTemplate")
          att.copyRoot:SetAllPoints(UIParent)
          att.copyRoot:SetFrameStrata("HIGH")
        end
        cp.host, cp.container, cp.gates = BuildHost(region, att.copyRoot)
      else
        cp.host, cp.container, cp.gates = BuildHost(region, att.host)
      end
      att[set][u] = cp
    end
    return cp
  end

  -- Copies at the display's own place lie on each other: each gets a band of 5 frame levels above the one
  -- before (inside a copy, cooldown, texts, borders and glow holders reach host + 4), so the top copy covers the
  -- ones below it where it is opaque (a bar's see-through background lets their fills and texts show through),
  -- and two members' swipes or countdown numbers never draw into each other. The
  -- clips built after it take the band from the host, Engine.CopyLevels from the container. Copies in a
  -- row or on unit frames stand apart and keep one level. i: the copy's place in its set (your party's in
  -- its list's order, the raid's raidN = N): the two sets never show together, so each starts at the host.
  -- cp.bandFrom: the host level the band was taken from at safe time (in combat a level can be refused).
  function Engine.BandCopy(att, cp, i, layout)
    if layout == "frame" then return end              -- under the copies' own root (Copy)
    local h = att.host:GetFrameLevel()
    local k = (layout == "stack") and (i - 1) or 0
    local lv = math.min(h + k * 5, 9995)              -- the band's top stays under the game's 10000
    cp.band, cp.bandLayout = i, layout
    cp.host:SetFrameLevel(lv)
    for _, g in ipairs({ "ge", "le", "an" }) do cp.gates[g]:SetFrameLevel(lv) end
    Engine.HostLevels(cp, lv)
    cp.bandFrom = Engine.IsSafe() and h or nil
  end

  -- how far above its host the top band of a display's stacked copies lies (0 without): WA's own elements of
  -- the display go as far up (Engine.SubRegionLevels), so they stay above every copy
  function Engine.BandTop(att)
    local n = (att.want and att.want.group and att.copyLayout == "stack") and att.bands or 0
    if n <= 1 or not att.host then return 0 end
    local h = att.host:GetFrameLevel()
    return math.min(h + (n - 1) * 5, 9995) - h
  end

  -- whether a copy's set shows now: the raid's only in a raid (and not the one that is you, for Ignore Self),
  -- your party's not once the raid's are made and you are in one (Smart Group), so nobody counts twice.
  -- Changes with the roster only, which places the copies again (Engine.QueueRosterPlace).
  local function SetOn(att, g, cp, tok, inRaid)
    if cp.scope == "raid" then return (inRaid and not (g.ignoreSelf and Engine.IsSelf(tok))) and true or false end
    return not (inRaid and att.raidBuilt)
  end

  -- The unit frame a member's copy hangs on. The one it hung on, while that frame still shows the same
  -- member (by GUID, plain for group members): no lookup, which runs over every unit frame (40 and more in a
  -- raid). Else LibGetFrame's. LibGetFrame matches frames by UnitIsUnit, which the game keeps secret on
  -- addon-restricted maps (dungeons, raids), and then finds none: a frame it gave before that shows this
  -- member now, by GUID (of several, the first in LibGetFrame's own order of frame kinds). map: the answers
  -- of this pass per token (false: none), shared by its displays; unit tokens never clash with its own keys.
  local LGF = LibStub and LibStub("LibGetFrame-1.0", true)
  local PRIO = LGF and LGF.getDefaultFramePriorities and LGF.getDefaultFramePriorities() or {}
  local known = setmetatable({}, { __mode = "k" })     -- the frames LibGetFrame gave -> their place in PRIO
  Engine.frameLookups = 0                                -- LibGetFrame's lookups, for copyStats (CopyPass)
  local function Rank(f)                                 -- by the frame's name, or ElvUI's health bar's parent's
    for _ = 1, 2 do
      local ok, n = pcall(f.GetName, f)
      if ok and not issecretvalue(n) and type(n) == "string" then
        for i, pat in ipairs(PRIO) do if n:find(pat) then return i end end
        return #PRIO + 1
      end
      local okP, p = pcall(f.GetParent, f)
      if not (okP and p) then break end
      f = p
    end
    return #PRIO + 1
  end
  local function UnitOf(f)
    for _ = 1, 2 do                                      -- ElvUI: LibGetFrame gives the frame's health bar
      local ok, u = pcall(SecureButton_GetUnit, f)
      if ok and not issecretvalue(u) and type(u) == "string" then return u end
      local okP, p = pcall(f.GetParent, f)
      if not (okP and p) then return nil end
      f = p
    end
  end
  local function GuidOf(u)
    local g = u and UnitGUID(u)
    if issecretvalue(g) or type(g) ~= "string" then return nil end
    return g
  end
  local function Shown(f)
    local ok, v = pcall(f.IsVisible, f)
    return ok and not issecretvalue(v) and v == true
  end
  -- Returns the frame and whether it is LibGetFrame's own choice (a frame found by GUID is asked of
  -- LibGetFrame again on the next pass: it may know a better one by then).
  function Engine.CopyFrame(cp, tok, map)
    local f = map[tok]
    if f ~= nil then return f or nil, not (map.guessed and map.guessed[tok]) end
    local guid = SecureButton_GetUnit and UnitGUID and GuidOf(tok)
    local guessed = false
    if guid and cp.frame and cp.frameLGF and Shown(cp.frame) and GuidOf(UnitOf(cp.frame)) == guid then
      f = cp.frame
    else
      Engine.frameLookups = Engine.frameLookups + 1
      f = WA.GetUnitFrame and WA.GetUnitFrame(tok) or nil
      if f then
        if not known[f] then known[f] = Rank(f) end
      elseif guid then
        local by = map.byGUID                            -- the known frames by whom they show, once per pass
        if not by then
          by = {}
          for kf, r in pairs(known) do
            local g = Shown(kf) and GuidOf(UnitOf(kf))
            if g and (not by[g] or r < known[by[g]]) then by[g] = kf end
          end
          map.byGUID = by
        end
        f = by[guid]
        guessed = f ~= nil
      end
    end
    map[tok] = f or false
    if guessed then map.guessed = map.guessed or {}; map.guessed[tok] = true end
    return f, not guessed
  end

  local GROW_DIR = { RIGHT = { 1, 0 }, LEFT = { -1, 0 }, UP = { 0, 1 }, DOWN = { 0, -1 } }
  -- the place of each copy: on its member's frame (frame), at its member's place in a row (row), or the
  -- display's own (stack). Plain anchors, also in combat (nothing here hangs on the aura's frames).
  -- map: the members' unit frames of this pass (Engine.CopyFrame), shared by every display the pass
  -- places (CopyPass), so a token is looked up once however many displays hang on it; a token nobody
  -- stands behind, or whose set does not show now, is not looked up at all (its copy is hidden,
  -- Engine.GateCopies).
  function Engine.PlaceCopies(att, map)
    local data = att.region and WA.GetData(att.region.id)
    local plan = att.want
    if not (data and plan and plan.group) then return end
    local g = plan.group
    local layout, gdata = Layout(data, plan)
    local w, h = RegionSize(att.region)
    if layout == "frame" then
      map = map or {}
      local k = 0
      for i, id in ipairs(Dyn.Members(gdata)) do if id == data.id then k = i - 1 end end
      local d = GROW_DIR[gdata.grow or "RIGHT"] or GROW_DIR.RIGHT
      local space = tonumber(gdata.space) or 0
      local dx = d[1] * k * (w + space) + (tonumber(gdata.xOffset) or 0)
      local dy = d[2] * k * (h + space) + (tonumber(gdata.yOffset) or 0)
      local inRaid = g.raid and Engine.InRaid() or false
      for u, cp in pairs(att.fcopies or {}) do
        local tok, f = cp.token or u, nil
        local byLGF
        if cp.ok and UnitExists(tok) and SetOn(att, g, cp, tok, inRaid) then f, byLGF = Engine.CopyFrame(cp, tok, map) end
        cp.frame, cp.frameLGF = f, byLGF
        if f then
          cp.host:ClearAllPoints()
          cp.host:SetSize(w, h)
          cp.host:SetPoint(gdata.selfPoint or "CENTER", f, gdata.anchorPoint or "CENTER", dx, dy)
        end
      end
    elseif layout == "row" then
      -- a fixed place per member, by its set: your party's in the order of its list (you first), the raid's
      -- by number (raidN at place N); the two sets never show together (Engine.GateCopies). Placed when the
      -- display is applied: nothing of a place changes with the roster.
      local d = GROW_DIR[gdata.grow or "RIGHT"] or GROW_DIR.RIGHT
      local space = tonumber(gdata.space) or 0
      for _, list in ipairs({ g.units, att.raidWanted and g.raidUnits or {} }) do
        for i, u in ipairs(list) do
          local cp = att.copies and att.copies[u]
          if cp then
            cp.host:ClearAllPoints()
            cp.host:SetSize(w, h)
            cp.host:SetPoint("CENTER", att.host, "CENTER", d[1] * (i - 1) * (w + space) + 0, d[2] * (i - 1) * (h + space) + 0)
            cp.placed = true
          end
        end
      end
    else
      -- at the display's own place: copies placed in a row before (the display left its Dynamic Group)
      -- cover the host again
      for _, cp in pairs(att.copies or {}) do
        if cp.placed then cp.host:ClearAllPoints(); cp.host:SetAllPoints(att.host); cp.placed = nil end
      end
    end
  end

  -- How long making and styling a display's copies took, placing and showing them included (SavedVariables
  -- foreverEngine.copyStats, for the record): it runs only when a display is applied, and the first time you
  -- are in a raid. And the passes that place the copies on unit frames (CopyPass), in combat too: the last
  -- one's time and lookups of LibGetFrame, and the slowest.
  local function Stats()
    local sv = SV()
    if not sv then return nil end
    sv.foreverEngine = sv.foreverEngine or {}
    local st = sv.foreverEngine.copyStats or {}
    sv.foreverEngine.copyStats = st
    return st
  end
  local function Ms(ms) return math.floor(ms * 100 + 0.5) / 100 end
  local function CopyStats(n, ms)
    local st = Stats()
    if not st then return end
    st.runs = (st.runs or 0) + 1
    st.lastN, st.lastMs = n, Ms(ms)
    if st.lastMs >= (st.maxMs or 0) then st.maxMs, st.maxN = st.lastMs, n end
  end
  local function PlaceStats(ms, looks)
    local st = Stats()
    if not st then return end
    st.places = (st.places or 0) + 1
    st.lastPlaceMs, st.lastLookups = Ms(ms), looks
    if st.lastPlaceMs >= (st.maxPlaceMs or 0) then st.maxPlaceMs, st.maxLookups = st.lastPlaceMs, looks end
  end

  -- A copy's border in its Missing clip ('All', 'Unaffected': Engine.CopyBorder), so it shows exactly while the
  -- display for a member who lacks the aura does; a single Missing icon's too (cp: the display's attachment,
  -- Engine.MissingBorderLook). specs: Engine.BorderSpecs, or nil to hide it. While the copies
  -- draw it, WA's own border on the display is hidden (Engine.ApplyCopies), and the copy's finish animation
  -- carries it (Engine.ApplyFinishAnim).
  function Engine.CopyUnderBorder(cp, region, specs)
    if specs or cp.underBorders then
      cp.underBorders = cp.underBorders or {}
      Engine.StyleBorders(cp.underBorders, cp.shadows.clip, cp.host, nil, region, specs)
    end
    cp.underBorderOn = specs and true or nil
  end

  -- A Missing icon's border, the same way (Engine.MissingBorder): in its Missing clip, with the icon, and on its finish
  -- animation's copy; WA's own is hidden meanwhile (att.mirrored: TurnOff gives it back, as the next look does when it
  -- no longer draws one, Engine.HandBack). After the look (ApplyUnderlayLook), which starts att.mirrored afresh.
  function Engine.MissingBorderLook(att, region, data, plan)
    local specs = Engine.MissingBorder(data, plan) and Engine.BorderSpecs(data) or nil
    Engine.CopyUnderBorder(att, region, specs)
    if specs then HideStaticDecor(att, region, data, true) end
  end

  -- WA's own elements on the display that the copies stand in for (the texts with the aura's time or stacks, the
  -- glow, and the border where the copies draw it) are hidden by each copy's look (cp.mirrored); WA's border stays
  -- where it frames the copies (a Missing display at its own place) or a condition WA applies itself changes it. While
  -- no copy shows, nothing is drawn at the display's place to light or frame: no copy made (Unit 'Raid' out of a raid
  -- before the raid's copies are made, or none could be made), or none shown (Unit 'Raid' after the raid, Ignore Self
  -- with you alone, the members left out or gone). Then, whatever the pattern and layout, they all go, once for the
  -- display. att.emptySet: the ones that are on (MirrorTexts, HideStaticDecor), so handing back shows none that was off.
  function Engine.EmptySet(att, region, data)
    local e = {}
    MirrorTexts(e, region, data, false)
    HideStaticDecor(e, region, data, true)
    att.emptySet = e.mirrored
  end

  -- From Engine.GateCopies, which shows the copies from plain unit state, so in combat too (WA's own elements are
  -- plain frames): the ones of att.emptySet the copies do not hide join att.mirrored while no copy shows (OnLayout keeps
  -- them hidden, TurnOff gives them back), att.emptyOnly; handed back as soon as one shows.
  function Engine.EmptyGate(att, empty)
    if not att.emptySet then return end              -- not drawing copies (DisableKind)
    att.mirrored = att.mirrored or {}
    if empty and not att.emptyOnly then
      local only = {}
      for ri, tag in pairs(att.emptySet) do
        local live = Engine.MarkedSub(att.region, ri, tag)
        if not att.mirrored[ri] then
          att.mirrored[ri], only[ri] = tag, tag
          if live and live.SetShown then live:SetShown(false) end
        end
      end
      att.emptyOnly = only
    elseif not empty and att.emptyOnly then
      for ri, tag in pairs(att.emptyOnly) do
        local live = Engine.MarkedSub(att.region, ri, tag)
        att.mirrored[ri] = nil
        if live and live.SetShown and Engine.SubNow(att.region, ri, tag) then live:SetShown(true) end
      end
      att.emptyOnly = nil
    end
  end

  function Engine.ApplyCopies(att, region, data, plan)
    local g = plan.group
    local layout = Layout(data, plan)
    local set = (layout == "frame") and "fcopies" or "copies"
    att.copies, att.fcopies = att.copies or {}, att.fcopies or {}
    -- hidden while no copy showed (Engine.EmptyGate): handed back below where nothing hides them now, since the
    -- raid's copies are made at a roster change, not in WA's modify, which shows them itself
    local wasEmpty = att.emptyOnly
    att.emptyOnly = nil
    att.mirrored = {}                                  -- rebuilt from the copies (WA's modify shows what left it)
    att.copyLayout = layout
    local want = {}
    -- the raid's copies are made the first time the display is applied while you are in a raid (at safe
    -- time, as every build: the roster handler asks for it), and kept from then on
    att.raidWanted = Engine.RaidSet(g, layout)
    local units, nParty = g.units, #g.units
    local withRaid = att.raidWanted and (att.raidBuilt or Engine.InRaid())
    if withRaid then
      units = {}
      for _, u in ipairs(g.units) do units[#units + 1] = u end
      for _, u in ipairs(g.raidUnits) do units[#units + 1] = u end
    end
    -- Auto-clone 'All': every copy holds both parts on its member's container, as the refresh icon does: the
    -- live aura in its slot and, in a Missing clip on the same aura, the display for a member who lacks it.
    -- Each part in its look of the conditions on 'Aura(s) Found' (Engine.BuffedLooks).
    local all = g.pattern == "all"
    local looks = all and plan.buffed or nil
    local onData = looks and Engine.LookData(data, looks.on) or data
    local offData = looks and Engine.LookData(data, looks.off) or data
    -- alpha: the copies on unit frames do not lie inside the display, so WA's alpha of it does not reach them:
    -- each part takes the display's own, or its look's ('All'); elsewhere they have the display's from WA
    local function Alpha(d)
      return (layout == "frame") and math.min(1, math.max(0, tonumber(d.alpha) or 1)) or 1
    end
    local aOn, aOff = Alpha(onData), Alpha(offData)
    -- an icon's border goes round the display for a member who lacks it too (WA's clones all have it), drawn in
    -- the Missing clip, which then reaches past the border (in the border's own units, Engine.BorderUnit):
    -- 'All''s and, on unit frames or in a row, 'Unaffected''s (Engine.CopyBorder)
    local underBorder = Engine.CopyBorder(data, plan, layout) and Engine.BorderSpecs(data) or nil
    local reach = 0
    for _, b in ipairs(underBorder or {}) do
      reach = math.max(reach, math.ceil(math.max(0, b.offset) * Engine.BorderUnit(region, b.pp) - 0.001))
    end
    -- meanwhile WA's own border on the display goes, once for the display: a row's first place lies on it (while no
    -- copy shows, Engine.EmptyGate)
    if underBorder then HideStaticDecor(att, region, data, true) end
    local t0 = debugprofilestop and debugprofilestop()
    for i, u in ipairs(units) do
      want[u] = true
      local cp = Copy(att, region, u, layout)
      local tok = Engine.CopyToken(u)                  -- u, or what a raid token stands for with the dev alias
      cp.token, cp.copyUnit = tok, tok
      Engine.BandCopy(att, cp, (i > nParty) and (i - nParty) or i, layout)   -- each set from the host
      local ok
      if plan.mode == "missing" then
        -- a copy that drew the live aura before (as 'Affected' or 'All'): its slot goes
        if cp.slotBuilt then pcall(cp.container.SetAuraSlotEnabled, cp.container, KEY, false) end
        DisablePresentClip(cp)
        StopAnimatedGlow(cp.aglow)
        local w, h = RegionSize(region)
        local m = ClipMargin(w, h, data, GlowSpec(data))
        if cp.isText then m = math.max(m, 3) end
        ok = EnsureGroup(cp, region, plan, math.max(m, reach))
        if ok then ApplyUnderlayLook(cp, region, data, plan) end
        -- its border in the Missing clip, as 'All''s (none at the display's own place: WA's own frames them there)
        Engine.CopyUnderBorder(cp, region, ok and underBorder or nil)
        pcall(Engine.StopStartAnim, cp)
        if ok then pcall(Engine.ApplyFinishAnim, cp, region, data, plan, true) end
      else
        if not cp.slotBuilt then
          if BuildSlot(cp, region, plan) then cp.slotFilter, cp.slotKey = plan.filterString, plan.key end
        else
          local c = cp.container
          if cp.slotFilter ~= plan.filterString then c:SetAuraSlotFilterString(KEY, plan.filterString); cp.slotFilter = plan.filterString end
          if cp.slotKey ~= plan.key then c:SetAuraSlotCandidateFilters(KEY, plan.candidate); cp.slotKey = plan.key end
          c:SetAuraSlotEnabled(KEY, true)
        end
        ok = cp.slotBuilt
        local glowSub = ok and GlowSub(onData) or nil
        -- 'All': the glow is the same with the aura and without it (Engine.BuffedLooks takes no glow changes), so
        -- one animated glow on the copy's host, outside both parts, above them as the live part's would be; not
        -- one in each part, the live part's in a second container per copy (45 more for the raid, each with its
        -- aura buttons). Not while the parts differ in alpha; without ForeverGlow, a glow in each part as before.
        local oneGlow = false
        if all and glowSub and aOn == aOff then
          local w, h = RegionSize(region)
          local holder = GlowHolder(cp, "aglow", cp.host)
          oneGlow = StartAnimatedGlow(holder, glowSub, w, h)
          if oneGlow then
            Engine.SafeLevel(holder, cp.host:GetFrameLevel() + 4)          -- as Engine.HostLevels keeps it
            holder:SetAlpha(aOn)
          end
        end
        if not oneGlow then StopAnimatedGlow(cp.aglow) end
        if ok and all then
          -- 'All': the Missing clip on the same aura (filter, candidates), as the refresh icon's; room for the glow
          -- only when it is drawn in there
          local w, h = RegionSize(region)
          ok = EnsureGroup(cp, region, plan, math.max(oneGlow and 0 or ClipMargin(w, h, data, GlowSpec(data)), reach))
        elseif cp.groupBuilt then
          DisableKind(cp, "group")                       -- one from 'Unaffected' or 'All' before
          StopAnimatedGlow(cp.mglowHolder)
        end
        if ok then
          if glowSub and not oneGlow then
            local w, h = RegionSize(region)
            cp.pclipShown = EnsurePresentClip(cp, region, plan, AnimatedGlowMargin(w, h, glowSub))
          else
            DisablePresentClip(cp)
          end
          -- the display for the absent aura first (its MirrorTexts is undone by the live aura's, which keeps the texts)
          if all then ApplyUnderlayLook(cp, region, offData, plan, oneGlow) end
          Engine.CopyUnderBorder(cp, region, underBorder)   -- 'Affected': one from 'All' or 'Unaffected' goes
          ApplySlotLook(cp, region, onData, oneGlow and setmetatable({ noGlow = true }, { __index = plan }) or plan)
          if all then HideStaticDecor(cp, region, data, cp.isPic or cp.isMotion or cp.isModel) end
          pcall(Engine.ApplyStartAnim, cp, region, onData, plan, tok, true)   -- none for 'All' (Engine.AnimPlan)
        else
          StopAnimatedGlow(cp.aglow)
        end
        pcall(Engine.ApplyFinishAnim, cp, region, data, plan, false)
      end
      if ok then
        if cp.unit ~= tok then cp.container:SetUnit(tok); cp.unit = tok; cp.member = Engine.MemberKey(tok) end
        Engine.CopyLevels(cp)
        if (cp.aOn or 1) ~= aOn then cp.gates.ge:SetAlpha(aOn); cp.aOn = aOn end       -- the slot, its glow clip
        if cp.shadows.clip and (cp.aOff or 1) ~= aOff then cp.shadows.clip:SetAlpha(aOff); cp.aOff = aOff end
        for ri, tag in pairs(cp.mirrored or {}) do att.mirrored[ri] = tag end
      end
      cp.ok = ok and true or false
    end
    Engine.EmptySet(att, region, data)
    -- all 40 made: from now on Smart Group shows them in a raid (not a set the display has no more: a row)
    att.raidBuilt = withRaid and true or nil
    att.bands = (layout == "stack") and math.max(nParty, withRaid and #g.raidUnits or 0) or 0
    for _, other in ipairs({ "copies", "fcopies" }) do
      for u, cp in pairs(att[other]) do
        if other ~= set or not want[u] then cp.ok = false; Engine.DisableCopy(cp) end
      end
    end
    if att.copyRoot then att.copyRoot:SetShown(layout == "frame") end
    Engine.PlaceCopies(att)
    Engine.GateCopies(att)
    for ri, tag in pairs(wasEmpty or {}) do
      local live = Engine.MarkedSub(region, ri, tag)
      if live and Engine.InMarked(att.emptySet, ri, tag) and not Engine.InMarked(att.mirrored, ri, tag) and live.SetShown
         and Engine.SubNow(region, ri, tag) then
        live:SetShown(true)
      end
    end
    Engine.SubRegionLevels(att, region, Private.frameLevels and Private.frameLevels[region.id] or 5)
    if t0 then CopyStats(#units, debugprofilestop() - t0) end
    return true
  end

  function Engine.DisableCopy(cp)
    local c = cp.container
    if cp.slotBuilt then pcall(c.SetAuraSlotEnabled, c, KEY, false) end
    if cp.groupBuilt then pcall(c.SetAuraGroupEnabled, c, KEY, false) end
    DisablePresentClip(cp)
    StopAnimatedGlow(cp.aglow)
    pcall(Engine.StopStartAnim, cp)
    cp.host:Hide()
    cp.shown = false
  end

  -- a copy shows while its member is there; plain unit state, also in combat. cp.shown: what the copy was
  -- last given, so a pass touches only the copies whose member changed. The raid's copies show only in a
  -- raid (and not the one that is you, for Ignore Self); once they are made, your party's step aside for
  -- them in a raid (Smart Group), so nobody counts twice, and until then your party's stay (SetOn).
  function Engine.GateCopies(att)
    local g = att.want and att.want.group
    if not g then return end
    -- WeakAuras collapses a display it does not load, but the copies do not all hang on its region
    local loaded = not (WA.IsAuraLoaded and att.region) or WA.IsAuraLoaded(att.region.id) == true
    local inRaid = g.raid and Engine.InRaid() or false
    local any = false                                  -- a copy shows (Engine.EmptyGate)
    for _, set in ipairs({ "copies", "fcopies" }) do
      for u, cp in pairs(att[set] or {}) do
        local tok = cp.token or u
        local on = loaded and cp.ok and UnitExists(tok) and true or false
        if on and set == "fcopies" and not cp.frame then on = false end
        if on then on = SetOn(att, g, cp, tok, inRaid) end
        if on and g.ignoreDead and UnitIsDeadOrGhost(tok) then on = false end
        if on and g.ignoreDisconnected and UnitIsConnected and not UnitIsConnected(tok) then on = false end
        if on and g.ignoreInvisible and UnitIsVisible then
          local seen = UnitIsVisible(tok)               -- out of checking range (another zone, too far)
          if not issecretvalue(seen) and not seen then on = false end
        end
        if cp.shown ~= on then cp.host:SetShown(on); cp.shown = on end
        any = any or on
      end
    end
    Engine.EmptyGate(att, not any)
  end

  -- the passes below run outside WA's and the engine's guarded entry points: a bug in one is reported
  -- once (as Guard does), and the copies keep what they had
  local passReported = {}
  local function Run(label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and not passReported[label] then
      passReported[label] = true
      local handler = geterrorhandler and geterrorhandler()
      if handler then handler(("engine (%s): %s"):format(label, tostring(err))) end
    end
  end

  -- One show/hide pass (and one placing pass of the copies on unit frames) per frame, however many
  -- UNIT_FLAGS, load scans or LibGetFrame callbacks came in it: at a pull or a roster change these come by
  -- the dozen. The members' unit frames are looked up once per pass, for all displays (PlaceCopies' map).
  -- Copies in a row or at the display's own place hang on nothing that moves: placed when it is applied.
  -- A member who went offline or out of checking range, or came back: the containers whose member's state
  -- changed are refreshed (Engine.RefreshContainers, by Engine.MemberKey).
  local gateQueued, placeQueued, placeAgain, refreshQueued = false, false, false, false
  local function CopyPass()
    gateQueued = false
    local place, refresh = placeQueued, refreshQueued
    placeQueued, refreshQueued = false, false
    if refresh then
      for _, att in pairs(attachments) do
        if att.active and (att.copies or Engine.Watches(att, "group")) then
          Run("copies: refresh", Engine.RefreshContainers, att, true)
        end
      end
    end
    if place then
      local map, looks, t0 = {}, Engine.frameLookups, debugprofilestop and debugprofilestop()
      for _, att in pairs(attachments) do
        if att.active and att.copies and att.copyLayout == "frame" then Run("copies: place", Engine.PlaceCopies, att, map) end
      end
      if t0 then PlaceStats(debugprofilestop() - t0, Engine.frameLookups - looks) end
    end
    for _, att in pairs(attachments) do
      if att.active and att.copies then Run("copies: show", Engine.GateCopies, att) end
    end
    if placeAgain then placeAgain = false; Engine.QueuePlace() end
  end
  function Engine.QueueGate()
    if gateQueued then return end
    gateQueued = true
    C_Timer.After(0, CopyPass)
  end
  -- the copies on unit frames (LibGetFrame's callbacks, a roster change)
  function Engine.QueuePlace()
    placeQueued = true
    Engine.QueueGate()
  end
  -- a roster change: placed the next frame, and once more the frame after, since the engine may hear of
  -- the change before Blizzard's raid frames have taken their new units
  function Engine.QueueRosterPlace()
    Engine.QueuePlace()
    placeAgain = true
  end
  -- a member's connection or checking range changed: shown or hidden, and refreshed where that changed
  function Engine.QueueRefresh()
    refreshQueued = true
    Engine.QueueGate()
  end

  -- LibGetFrame tells when a unit frame shows another member, or goes, and when it has scanned the frames
  -- again: the frame copies follow
  if LGF and LGF.RegisterCallback then
    local function moved() Engine.QueuePlace() end
    for _, e in ipairs({ "GETFRAME_REFRESH", "FRAME_UNIT_UPDATE", "FRAME_UNIT_ADDED", "FRAME_UNIT_REMOVED" }) do
      pcall(LGF.RegisterCallback, "EverAurasEngineCopies", e, moved)
    end
  end
end

-- WA's own cooldown swipe and its numbers on an icon: they run on the trigger WA takes the progress from, which may be no Aura
-- trigger (a spell's cooldown, a cast), and would stand on an empty spot while the engine draws nothing. While the engine draws
-- the icon (shown false) they lie under WA's hidden frame, and afterwards where they were, at WA's level (Icon.lua).
function Engine.OwnSwipe(att, region, shown)
  local cd, away = region.cooldown, WA.HiddenFrames
  if type(cd) ~= "table" or not away then return end
  if not shown and not att.swipeFrom then
    att.swipeFrom = cd:GetParent()
    cd:SetParent(away)
  elseif shown and att.swipeFrom then
    cd:SetParent(att.swipeFrom)
    cd:SetFrameLevel(region:GetFrameLevel())
    att.swipeFrom = nil
  end
end

local function TurnOff(att, region, data, mode)
  if att.host then att.host:Hide() end
  pcall(Dyn.Leave, att, region, data)
  DisableKind(att, "slot"); DisableKind(att, "group"); DisableKind(att, "composite"); DisableKind(att, "copies")
  StopPresentGlows(att); StopAnimatedGlow(att.mglowHolder)
  for _, rs in pairs(att.rslots or {}) do if rs.glowHolder then StopAnimatedGlow(rs.glowHolder) end end
  RemoveGate(att)
  if att.isBar then SetBarVisuals(region, true)
  elseif att.isTex then SetTexVisuals(region, true)
  elseif att.isPic then SetPicVisuals(region, true)
  elseif att.isMotion then Engine.SetMotionVisuals(region, true)
  elseif att.isModel then Engine.SetModelVisuals(region, true)
  elseif att.isText then SetTextVisuals(region, true)
  elseif region.icon then region.icon:Show(); Engine.OwnSwipe(att, region, true) end
  SetMirroredShown(att, true)
  -- what the look this apply started from hid, if a part of the new one was set up already (Engine.HandBack)
  if att.handBack and att.handBack ~= att.mirrored then
    local old = att.mirrored
    att.mirrored = att.handBack
    SetMirroredShown(att, true)
    att.mirrored = old
  end
  att.handBack = nil
  Engine.DropSides(att, region)
  ClearSounds(att)
  if region.tooltipFrame and data then region.tooltipFrame:EnableMouseMotion(data.useTooltip and true or false) end
  local was = att.active
  att.mode, att.active, att.sig, att.kind = mode, false, nil, nil
  if was and region.id and region.subRegions then pcall(Private.ApplyFrameLevel, region) end      -- WeakAuras' levels for its own (Engine.SubRegionLevels)
end

-- The two sides of an Always icon (plan.sides, Engine.PlanSides).
do
  -- What a setting is now: the last condition in the list that is on and changes it has the word, else v. active: the conditions WeakAuras has on; on: a
  -- look's own answers (true, false, or "wa": WeakAuras').
  local function Now(data, active, property, v, on)
    local hit
    for ci, c in ipairs(type(data) == "table" and type(data.conditions) == "table" and data.conditions or {}) do
      local y = on and on[ci]
      if not on or y == "wa" then y = active[ci] end
      hit = c.linked and hit
      if y and not hit then
        hit = true
        for _, chg in ipairs(type(c.changes) == "table" and c.changes or {}) do
          if chg.property == property then v = chg.value end
        end
      end
    end
    return v
  end
  local function Active(region)
    local ok, active = pcall(WA.GetActiveConditions, region.id, region.cloneId or "")
    return ok and type(active) == "table" and active or {}
  end

  -- whether WeakAuras has a sub-element of its own on now: by the Display tab and the conditions that are on
  function Engine.SubNow(region, ri, tag)
    local data, n, at = region.id and WA.GetData(region.id), 0, nil
    for i, sub in ipairs(type(data) == "table" and type(data.subRegions) == "table" and data.subRegions or {}) do
      if type(sub) == "table" and Private.subRegionTypes[sub.type] then
        n = n + 1
        if sub == tag then at = i; break end
        if n == ri and type(tag) == "table" and Engine.SameSub(sub, tag) then at = i end
      end
    end
    local key = at and Engine.SUB_SWITCH[data.subRegions[at].type]
    if not key then return Engine.SubOn(tag) end
    return Now(data, Active(region), ("sub.%d.%s"):format(at, key), Engine.SubOn(data.subRegions[at])) and true or false
  end

  -- The alpha of the side with the aura, as WeakAuras asks for base on its own (ForeverGate, G.SetSides): the highest of the live icon's looks. One by
  -- something else (In Combat) counts there too. Each look's part of the highest lies on a plain frame of its own, in a fight too. A fade takes the
  -- alpha's place on both sides, as in WeakAuras, and so does an alpha that is not the conditions' (custom code). The game keeps an alpha in 255 steps:
  -- 0.3 that was set before the gate was there is read back as 0.302, and still is the conditions'.
  function Engine.LiveAlpha(att, base)
    local region, data, top, each = att.region, WA.GetData(att.region.id), 0, {}
    local active, tab = Active(region), tonumber(data and data.alpha) or 1
    local free = region.animAlpha ~= nil or math.abs((tonumber(Now(data, active, "alpha", tab)) or 0) - base) > 0.003
    for k, l in ipairs(att.sided.looks) do
      each[k] = free and base or math.max(0, math.min(1, tonumber(Now(data, active, "alpha", tab, l.on)) or 0))
      if att.sided.floor and not issecretvalue(base) then each[k] = math.max(each[k], base) end
      top = math.max(top, each[k])
    end
    for k, a in ipairs(each) do Engine.LookPart(att, k, top > 0 and a / top or 1) end
    return top
  end
  function Engine.LookPart(att, k, a)
    local v = att.variants and att.variants[k]
    local f = k == 1 and att.gates.look or v and v.host
    if f then f:SetAlpha(a) end
  end

  -- WeakAuras' side in a frame of ours in its region (att.own), whose alpha is that side's: move: its icon, its swipe and its sub-elements, else back in the
  -- region. Plain frames all. The region has the alpha of the brighter side then, so range and resource gates, fades and whatever lies around it (a Group
  -- Alpha, a unit frame) go for both sides by themselves.
  function Engine.OwnSide(att, region, move)
    local own, list = att.own, { region.cooldown }
    if not own then
      own = CreateFrame("Frame", nil, region)
      own:SetAllPoints(region)
      att.own = own
    end
    local from, to = move and region or own, move and own or region
    att.ownMoved, own.button = move and true or nil, region.button       -- (Masque: Glow.lua asks its parent for the button)
    list[#list + 1] = region.button
    for _, sub in pairs(region.subRegions or {}) do if sub.SetParent then list[#list + 1] = sub end end
    for k, f in ipairs(list) do list[k] = { f, f:GetFrameLevel() } end    -- (a frame takes its children's levels along: each gets its own back)
    own:SetFrameLevel(region:GetFrameLevel())
    if region.icon:GetParent() == from then region.icon:SetParent(to) end
    if att.swipeFrom then att.swipeFrom = to end                         -- (Engine.OwnSwipe has it)
    for _, e in ipairs(list) do
      if e[1]:GetParent() == from then e[1]:SetParent(to) end
      e[1]:SetFrameLevel(e[2])
    end
  end

  -- What shows without the aura and would lie over the live icon, or through it: a copy of each (0: the picture), in a clip of its own on the display's
  -- one invisible group, open without the aura and 0 px wide with it, as the Missing clip (Engine.BuildClip). Each clip hangs in a plain frame (sw) that
  -- shows and hides as WeakAuras shows and hides its own, dark one (Engine.KeepHidden), in a fight too: nothing inside may be touched there.
  local function OffCopy(att, region, data, plan, i)
    att.offs = att.offs or {}
    local o, only = att.offs[i], {}
    if not o then
      o = { region = region, host = att.host, container = att.container, shadows = {} }
      o.sw = CreateFrame("Frame", nil, att.own, "DisableUntrustedLayoutScriptsTemplate")
      o.sw:SetAllPoints(region)
      Engine.BuildClip(o, o.sw, Engine.PLAIN_REACH)
      att.offs[i] = o
    end
    for k, sub in ipairs(data.subRegions) do
      if Engine.SUB_SWITCH[sub.type] then only[#only + 1] = { path = { k, Engine.SUB_SWITCH[sub.type] }, value = k == i } end
    end
    local d = Engine.SideData(data, plan.sides.off, only)
    local borders, u = Engine.BorderSpecs(d), o.shadows.underlay
    ApplyUnderlayLook(o, region, d, plan)
    Engine.CopyUnderBorder(o, region, #borders > 0 and borders or nil)
    u:SetShown(i == 0)
    if i == 0 then                                                           -- (as WeakAuras picks its own, Icon.lua UpdateIcon)
      local ok, _, icon = pcall(Private.triggerTypes.aura2.GetNameAndIconSimple, data, plan.sides.trigger)
      if d.iconSource == 0 or plan.sides.noPicture then Private.SetTextureOrAtlas(u, d.displayIcon or "Interface\\Icons\\INV_Misc_QuestionMark")
      elseif ok and icon and not issecretvalue(icon) then u:SetTexture(icon) end        -- (of several spells the first)
    end
    o.on, o.level = true, nil
    return o
  end
  -- whether a copy shows: as WeakAuras has its own on now; none of them: the display no longer has two sides
  function Engine.OffShown(att, o)
    o.sw:SetShown(o.on and (not o.name or Now(WA.GetData(att.region.id), Active(att.region), o.name, Engine.SubOn(o.tag))) and true or false)
    if not o.on then StopAnimatedGlow(o.mglowHolder) end
  end
  -- each copy at the level of WeakAuras' own, the picture's just above its icon; the frames inside go with it
  function Engine.OffLevels(att, region)
    for _, o in pairs(att.offs or {}) do
      local own = o.tag and Engine.MarkedSub(region, o.ri, o.tag)
      local level = own and own:GetFrameLevel() - (own.type == "subtext" and 0 or 1) or region:GetFrameLevel()    -- (a glow and a border lie one above their clip)
      if o.on and o.level ~= level then
        o.level = level
        o.sw:SetFrameLevel(level)
        Engine.SafeLevel(o.shadows.clip, level)
        Engine.SafeLevel(o.mglowHolder, level)
        for _, b in ipairs(o.underBorders and o.underBorders.borders or {}) do Engine.SafeLevel(b.frame, level + 1) end
      end
    end
  end

  -- After the live icon's looks: the copies, and which of WeakAuras' own stay dark (a text the game writes, and all that is drawn on each side, whether it is
  -- on or not, as a condition for the absent aura, true all the time here, switches it on).
  function Engine.ApplySides(att, region, data, plan)
    local sides, ri = plan.sides, 0
    att.sided, att.offOf, att.mirrored = sides, {}, {}
    Engine.OwnSide(att, region, sides.alpha)
    for _, o in pairs(att.offs or {}) do o.on = nil end
    if sides.offs[0] then
      OffCopy(att, region, data, plan, 0)
      region.icon:Hide()
      Engine.OwnSwipe(att, region, false)
    end
    for i, sub in ipairs(data.subRegions) do
      if Private.subRegionTypes[sub.type] then
        ri = ri + 1
        if sides.split[i] or sides.game[i] then att.mirrored[ri] = Engine.SubTag(region, i) end
        if sides.offs[i] then
          local o = OffCopy(att, region, data, plan, i)
          o.ri, o.tag, o.name = ri, Engine.SubTag(region, i), ("sub.%d.%s"):format(i, Engine.SUB_SWITCH[sub.type])
          att.offOf[o.tag] = o
        end
      end
    end
    for _, o in pairs(att.offs or {}) do Engine.OffShown(att, o) end
    Engine.SubRegionLevels(att, region, att.levelBase)
    Engine.OffLevels(att, region)
    Engine.SidesAlpha(att, region, sides.alpha)
  end
  -- one alpha on both sides, or two (Engine.LiveAlpha)
  function Engine.SidesAlpha(att, region, two)
    if two and Private.ForeverGate then
      att.gateSides = Private.ForeverGate.SetSides(region, att.own, att.host, function(base) return Engine.LiveAlpha(att, base) end)
    elseif att.gateSides then
      att.gateSides = nil
      Private.ForeverGate.ClearSides(region)
      for k = 1, 4 do Engine.LookPart(att, k, 1) end
    end
  end
  -- the display no longer has two sides, or the engine lets it go
  function Engine.DropSides(att, region)
    if not att.sided then return end
    for _, o in pairs(att.offs or {}) do o.on = nil; Engine.OffShown(att, o) end
    Engine.SidesAlpha(att, region, false)
    Engine.OwnSide(att, region, false)
    att.sided, att.offOf = nil, nil
  end

  -- every run of a display's conditions, whatever set it off (hunk in Conditions.lua, LoadConditionFunction)
  function Private.ForeverConditions(run)
    return function(region, ...)
      run(region, ...)
      local att = attachments[region]
      if att and att.gateSides then Private.ForeverGate.SidesAgain(region) end
    end
  end
end

-- An Always icon whose group has another Group Alpha than when its looks were planned (Engine.PlanSides): added again a frame later, as in Engine.Sync
function Engine.Regroup(data, asked)
  if asked.dimmed == Engine.Dimmed(data) or readd[data.uid] then return end
  readd[data.uid] = true
  C_Timer.After(0, FlushReadds)
end

local function ApplyUnguarded(region)
  local att = attachments[region]
  if not att then return end
  local data = WA.GetData(region.id)
  local live = data and Private.regions[region.id] and Private.regions[region.id].region == region
  local plan = live and att.want or nil
  local mode = (not plan or att.broken) and "off" or (InPreview() and "preview") or "on"

  if mode ~= "on" then
    if att.mode == mode then return end
    TurnOff(att, region, data, mode)
    return
  end
  if plan.asked then Engine.Regroup(data, plan.asked) end
  -- what the look so far hid, given back at the end where the new one does not (Engine.HandBack); not after TurnOff,
  -- which gave all of it back, and WA's own code or conditions may have hidden some since (On Init at the options' close)
  att.handBack = att.active and att.mirrored or nil

  if not att.host then att.host, att.container, att.gates = BuildHost(region) end
  if att.isText then FitTextHost(att, region, data, plan) end
  -- WeakAuras may have given the display another level while the engine was off (its group in another order)
  if not att.active then
    local h = region:GetFrameLevel() + 1
    if att.host:GetFrameLevel() ~= h then Engine.SafeLevel(att.host, h); Engine.HostLevels(att, h) end
  end
  -- the glow's place in WA's list and WA's frame level, so the glows drawn keep WA's order (Engine.GlowLevel)
  att.glowIdx = Engine.GlowIndex(data)
  att.levelBase = Private.frameLevels and Private.frameLevels[region.id] or 5
  local c = att.container
  local kind = plan.group and "copies" or plan.parts and "composite" or ((plan.mode == "missing") and "group" or "slot")
  if att.kind and att.kind ~= kind then DisableKind(att, att.kind) end
  -- conditions on stacks: the slot draws the first look (the others are variants, below)
  local mainLook = (kind == "slot") and plan.looks and plan.looks[1] or nil
  local ldata = mainLook and Engine.LookData(data, mainLook) or data
  -- 'Show On: Always' with a look for each side: the live icon is drawn as a Found icon's (lplan), the rest by Engine.ApplySides
  local sides = kind == "slot" and plan.sides or nil
  local lplan = sides and setmetatable({ mode = "active" }, { __index = plan }) or plan

  if kind == "slot" then
    if not att.slotBuilt then
      if not BuildSlot(att, region, plan) then TurnOff(att, region, data, "off"); return end
      att.slotFilter, att.slotKey = plan.filterString, plan.key
    else
      if att.slotFilter ~= plan.filterString then c:SetAuraSlotFilterString(KEY, plan.filterString); att.slotFilter = plan.filterString end
      if att.slotKey ~= plan.key then c:SetAuraSlotCandidateFilters(KEY, plan.candidate); att.slotKey = plan.key end
      c:SetAuraSlotEnabled(KEY, true)
    end
    local mGlow, fGlow = true, true
    if plan.missingPart then mGlow, fGlow = Engine.RefreshGlows(data, ldata) end
    local glowSub = lplan.mode == "active" and fGlow and GlowSub(ldata)
    if glowSub then
      local w, h = RegionSize(region)
      att.pclipShown = EnsurePresentClip(att, region, plan, AnimatedGlowMargin(w, h, glowSub))
    else
      DisablePresentClip(att)
    end
    -- a refresh icon: the Missing clip, outside the stack gates (a child of the host)
    if plan.missingPart then
      local w, h = RegionSize(region)
      if not EnsureGroup(att, region, plan.missingPart, ClipMargin(w, h, data, mGlow and GlowSpec(data) or nil)) then
        TurnOff(att, region, data, "off"); return
      end
      att.refreshGlows = { mGlow, fGlow }
    elseif sides and next(sides.offs) then
      -- the invisible group whose width shuts the copies' clips (Engine.ApplySides); its own clip stays empty. Room on every side: a label far from the icon
      -- and a display that grows (Main: zoom) would show in a tight one
      if not EnsureGroup(att, region, plan, Engine.PLAIN_REACH) then TurnOff(att, region, data, "off"); return end
      att.shadows.clip:Hide()
      att.refreshGlows = nil
    else
      DisableKind(att, "group")
      att.refreshGlows = nil
    end
  elseif kind == "group" then
    local w, h = RegionSize(region)
    local m = ClipMargin(w, h, data, GlowSpec(data))
    if att.isText then m = math.max(m, 3) end      -- the outline reaches past the measured text
    m = math.max(m, Engine.MissingBorderReach(region, data, plan))   -- an icon's border, drawn in the clip
    if not EnsureGroup(att, region, plan, m) then TurnOff(att, region, data, "off"); return end
  elseif kind == "copies" then
    local hadRaid = att.raidBuilt
    local okC, errC = pcall(Engine.ApplyCopies, att, region, data, plan)
    -- the raid's copies were just made: the status line stops saying they will be
    if okC and att.raidBuilt and not hadRaid then pcall(RefreshStatus, att, region, data, plan) end
    if not okC then
      if not att.copyWarned then
        att.copyWarned = true
        WA.prettyPrint(("%s: engine group copies failed: %s"):format(tostring(region.id), tostring(errC)))
      end
      TurnOff(att, region, data, "off")
      return
    end
  else
    if not EnsureComposite(att, region, data, plan) then TurnOff(att, region, data, "off"); return end
  end
  local okSt, errSt = pcall(function()
    -- a composite has no filters of its own: a leftover gate slot follows one of its parts
    local gp = plan.parts and (plan.parts.found or plan.parts.missing or (plan.parts.remaining[1] and plan.parts.remaining[1].part))
               or Engine.LookPlan(plan, mainLook)
    Engine.ApplyStacks(att, gp, kind == "slot")
    Engine.ApplyTimeGate(att, gp, kind == "slot")
  end)
  if not okSt and not att.stackWarned then
    att.stackWarned = true
    WA.prettyPrint(("%s: engine stack count failed: %s"):format(tostring(region.id), tostring(errSt)))
  end
  -- 'All Triggers': its other Aura triggers (plan.ands). Without its window it would show whenever the drawn aura does, so a
  -- display whose window the game refuses is not drawn at all (below)
  local okW, errW = pcall(Engine.ApplyAnds, att, plan)
  if not okW and not att.andsWarned then
    att.andsWarned = true
    WA.prettyPrint(("%s: engine All Triggers failed, so it is not drawn: %s"):format(tostring(region.id), tostring(errW)))
  end
  att.kind = kind
  if att.unit ~= plan.unit then c:SetUnit(plan.unit); att.unit = plan.unit; att.member = Engine.MemberKey(plan.unit) end

  local okLook, err
  -- a display that no longer draws its Found slot: its border goes too (ApplySlotLook draws it again)
  if kind ~= "slot" and not (kind == "composite" and plan.parts and plan.parts.found) then
    Engine.StyleBorders(att.shadows, nil, nil, nil, nil, nil)
    att.borderOn = nil
  end
  -- one that is no longer a Missing display: its border in the Missing clip goes too, and its finish animation's copy
  -- draws none (a refresh icon's or a time-left display's clip is the same clip; Engine.MissingBorderLook draws it again)
  if kind ~= "group" then pcall(Engine.CopyUnderBorder, att, region, nil) end
  if kind == "slot" and plan.missingPart then
    -- the icon for the absent aura first (its MirrorTexts is undone by the live aura's, which keeps the texts)
    local g = att.refreshGlows or { true, true }
    okLook, err = pcall(ApplyUnderlayLook, att, region, data, plan.missingPart, not g[1])
    if okLook then
      okLook, err = pcall(ApplySlotLook, att, region, ldata, g[2] and plan or setmetatable({ noGlow = true }, { __index = plan }))
    end
    -- the live look's MirrorTexts started att.mirrored afresh: WA's own decor of the base look is hidden again, and
    -- the plain sub-texts the Missing clip draws (a lone %n of a bar or texture there)
    if okLook then okLook, err = pcall(HideStaticDecor, att, region, data, att.isPic or att.isMotion or att.isModel) end
    if okLook then okLook, err = pcall(Engine.HidePlainSubs, att, region, "clip") end
  elseif kind == "slot" then okLook, err = pcall(ApplySlotLook, att, region, ldata, lplan)
  elseif kind == "group" then
    okLook, err = pcall(ApplyUnderlayLook, att, region, data, plan)
    -- an icon's border in the clip, with the icon (after the look, whose MirrorTexts starts att.mirrored afresh)
    if okLook then okLook, err = pcall(Engine.MissingBorderLook, att, region, data, plan) end
  elseif kind == "copies" then okLook = true       -- each copy took its look in Engine.ApplyCopies
  else okLook, err = pcall(ApplyCompositeLook, att, region, data, plan) end
  if not okLook and not att.lookWarned then
    att.lookWarned = true
    WA.prettyPrint(("%s: engine look failed: %s"):format(tostring(region.id), tostring(err)))
  end
  -- a look that failed part way leaves no border of an earlier look behind, in the slot or the Missing clip, nor for the
  -- Start or Finish copies (att.borderOn, att.underBorderOn); the next look that works draws it again
  if not okLook then
    pcall(Engine.StyleBorders, att.shadows, nil, nil, nil, nil, nil)
    att.borderOn = nil
    pcall(Engine.CopyUnderBorder, att, region, nil)
  end

  -- Underlay policy: Found = nothing beneath; Always = the WA icon beneath the live aura;
  -- Missing = the WA icon is replaced by our clipped copy.
  if att.isBar then SetBarVisuals(region, false)
  elseif att.isTex then SetTexVisuals(region, false)
  elseif att.isPic then SetPicVisuals(region, false)
  elseif att.isMotion then Engine.SetMotionVisuals(region, false)
  elseif att.isModel then Engine.SetModelVisuals(region, false)
  elseif att.isText then SetTextVisuals(region, false)
  else region.icon:SetShown(plan.mode == "always"); Engine.OwnSwipe(att, region, plan.mode == "always") end
  if region.tooltipFrame then region.tooltipFrame:EnableMouseMotion(false) end
  if kind == "slot" then pcall(att.button.SetFrameLevel, att.button, c:GetFrameLevel()) end
  if kind == "composite" then
    SetRemainLevels(att)
    if plan.parts.found and att.button then pcall(att.button.SetFrameLevel, att.button, c:GetFrameLevel()) end
  end
  if att.isBar and att.shadows.bar then                  -- keep bar under texts, both above the button
    local sh = att.shadows
    pcall(sh.bar.SetFrameLevel, sh.bar, c:GetFrameLevel() + 1)
    pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
  elseif (att.isPic or att.isMotion or att.isModel or att.isText) and kind == "slot" and att.shadows.texts then
    pcall(att.shadows.texts.SetFrameLevel, att.shadows.texts, c:GetFrameLevel() + 2)
  elseif att.isTex and att.shadows.texClip then         -- texture under texts, both above the button
    local sh = att.shadows
    pcall(sh.bar.SetFrameLevel, sh.bar, c:GetFrameLevel() + 1)
    pcall(sh.texClip.SetFrameLevel, sh.texClip, c:GetFrameLevel() + 1)
    pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
  elseif att.shadows.cooldown and att.shadows.texts and (kind == "slot" or (kind == "composite" and plan.parts.found)) then
    local sh = att.shadows                               -- an icon: its swipe, its texts above it
    pcall(sh.cooldown.SetFrameLevel, sh.cooldown, c:GetFrameLevel() + 1)
    pcall(sh.texts.SetFrameLevel, sh.texts, c:GetFrameLevel() + 2)
  end
  Engine.BorderLevels(att.shadows)                       -- after: the borders lie just above the texts
  -- the start animation of a Found slot, the finish of a Missing part (each copy has its own)
  local okA, errA = pcall(function()
    Engine.ApplyStartAnim(att, region, ldata, plan, plan.unit, kind == "slot")
    Engine.ApplyFinishAnim(att, region, data, plan, kind == "group" or kind == "composite")
  end)
  if not okA and not att.animWarned then
    att.animWarned = true
    WA.prettyPrint(("%s: engine animations failed: %s"):format(tostring(region.id), tostring(errA)))
  end
  local marked = att.mirrored
  local okV, errV = pcall(function()
    Engine.LookAlpha(att, data, ldata)
    Engine.ApplyVariants(att, region, data, lplan, kind == "slot")
    if sides then Engine.ApplySides(att, region, data, plan) else Engine.DropSides(att, region); Engine.SubRegionLevels(att, region, att.levelBase) end
  end)
  if sides and not okV then
    Engine.DropSides(att, region)
    SetMirroredShown(att, true)
    att.mirrored = marked
    SetMirroredShown(att, true)
    local ri = 0
    att.mirrored = {}
    for i, sub in ipairs(data.subRegions) do
      if Private.subRegionTypes[sub.type] then
        ri = ri + 1
        if sides.game[i] then att.mirrored[ri] = Engine.SubTag(region, i) end
      end
    end
    region.icon:Show(); Engine.OwnSwipe(att, region, true)
  end
  if not okV and not att.variantWarned then
    att.variantWarned = true
    WA.prettyPrint(("%s: engine stack looks failed: %s"):format(tostring(region.id), tostring(errV)))
  end
  -- in a Dynamic Group of engine-driven Found displays, the game packs the children (after the look:
  -- the copies the look hung on WA's frames move onto the host)
  local okD, errD = pcall((kind == "slot" and plan.mode == "active" and not plan.missingPart) and Dyn.Place or Dyn.Leave,
                          att, region, data, plan)
  if not okD then
    pcall(Dyn.Release, att, region)
    if not att.dynWarned then
      att.dynWarned = true
      WA.prettyPrint(("%s: engine dynamic group failed: %s"):format(tostring(region.id), tostring(errD)))
    end
  end
  if okW then att.host:Show() else att.host:Hide() end
  att.mode, att.active, att.sig = "on", true, att.wantSig
  -- a text centred before its font was loaded (Engine.PlaceChain): applied again on the next Sync
  if Engine.chainRetry[region] then Engine.chainRetry[region] = nil; att.sig = nil end
  local okS, errS = pcall(ApplySounds, att, region, data, plan)
  if not okS and not soundReported then
    soundReported = true
    local handler = geterrorhandler and geterrorhandler()
    if handler then handler("engine (aura sound): " .. tostring(errS)) end
  end
  Engine.StopRoutedLoop(att, region, data)
  Engine.StopActionGlows(region, data)
  att.rangeSpell = nil
  if WantsRangeGate(data, plan) then
    local spell = RangeSpell(data, plan)
    if ValidateRangeSpell(spell) and InstallGate(att) then
      att.rangeSpell = spell
      SampleRange(att)               -- right answer now, not 0.2 s from now
      EnsureRangeTicker()
    else
      RemoveGate(att)                -- Explain tells the user why (status line + aura warning)
    end
  else
    RemoveGate(att)
  end
  Engine.HandBack(att, region, att.handBack)
  att.handBack = nil
  Engine.OnLayout(region)
  pcall(c.UpdateAllAuras, c)
  if att.pclipShown then pcall(att.container2.UpdateAllAuras, att.container2) end
end

-- The engine rides on WeakAuras' own modify / layout calls. A bug here must never stop WeakAuras from
-- loading or updating displays: every entry point is guarded, and each kind of error is reported once.
local reported = {}
local function Guard(label, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok and not reported[label] then
    reported[label] = true
    local handler = geterrorhandler and geterrorhandler()
    if handler then handler(("engine (%s): %s"):format(label, tostring(err))) end
  end
  return ok
end

local function Apply(region)
  Guard("apply", ApplyUnguarded, region)
  -- set up at last, or refused by the game: the mark in the list said otherwise
  local att = attachments[region]
  local data = att and att.want and att.said and WA.GetData(region.id)
  if data and att.said ~= (Engine.SetupState(data) or "done") then Guard("status", RefreshStatus, att, region, data, att.want) end
end

local function Schedule(region)
  if Engine.IsSafe() then pending[region] = nil; Apply(region) else pending[region] = true end
end
Dyn.Schedule = Schedule

-- WA.Add on a display that is already loaded makes new triggers and drops the old state, but WeakAuras only loads what is not
-- loaded, so the display would stay hidden until the next real load (a /reload, the options window). So its old triggers are
-- unloaded first and it is loaded again after the Add, also when the Add fails. During the Add it still counts as loaded, as
-- before: what runs inside reads that (its place in a Dynamic Group and on unit frames, its status line, its sounds and copies).
-- While WeakAuras is paused (options window, login) or holds back its load scan, it loads everything itself afterwards.
function Engine.ReAdd(data)
  local id = data.id
  local reload = WA.IsAuraLoaded and WA.IsAuraLoaded(id) == true and not data.controlledChildren and not WA.IsPaused()
     and WA.IsLoginFinished() and not Private.IsOptionsProcessingPaused()
  if reload then
    Engine.quiet = id                  -- its On Hide announces nothing (On Show and On Hide, above)
    local ok, err = pcall(Private.UnloadDisplays, { [id] = true })
    Engine.quiet = nil
    if not ok then error(err, 0) end
  end
  Engine.reAdding = reload             -- its group's row keeps its place meanwhile (AnchorStart)
  xpcall(WA.Add, Private.GetErrorHandlerUid(data.uid, "ForeverEngine re-add"), data)
  Engine.reAdding = nil
  if reload then
    Private.loaded[id] = false       -- WeakAuras' own word for 'not now, but it could be'; the scan writes the real value
    Private.ScanForLoads({ [id] = true })
  end
end

-- A display whose spell was unknown at load is not engine-driven; once the spell is learned only a
-- full re-add lets the trigger side re-classify it. Done at safe time, like everything else.
FlushReadds = function()
  if not Engine.IsSafe() then return end
  -- the ids first: a re-add can show a display whose actions make another display's region, which may ask for a re-add of
  -- its own (Engine.Sync), and a table cannot take a new key while it is walked. That one waits for its timer.
  local uids = {}
  for uid in pairs(readd) do uids[#uids + 1] = uid end
  for _, uid in ipairs(uids) do
    readd[uid] = nil
    local data = Private.GetDataByUID and Private.GetDataByUID(uid)
    if data then xpcall(Engine.ReAdd, Private.GetErrorHandlerUid(uid, "ForeverEngine re-add"), data) end
  end
end

-- WeakAuras makes a display's frame as the display first loads, and the engine can set it up only out of combat. One that its Load
-- tab first lets in while a fight runs ('Secret Restrictions Active', 'In Encounter' where the fight began before the encounter, a
-- group that changes ...) came too late: its own icon stood there for that whole fight, whether the aura was there or not. So the
-- frames of the engine-driven displays on standby (WeakAuras does not load them now, but could: IsAuraLoaded false) are made out of
-- combat, as WeakAuras makes them, and go to the engine from there (Engine.Sync). They stay hidden: WeakAuras shows a display only
-- as it loads. Nothing for a display that cannot load (nil), nor while the options are open or WeakAuras is paused, which ends with
-- a load scan. The list is made afresh each time, so one deleted, renamed or changed meanwhile needs no care; each verdict is tried
-- once (standbyTried: uid -> the plan), so one whose frame fails is said once. A few at a time: ten, or fewer when they take long
-- (a group trigger's has a copy per member).
Engine.standbyTried = setmetatable({}, { __mode = "v" })

-- What all displays are asked to do at once, those that have their frame but are not loaded do in their turn here too: there can be
-- hundreds of them, which makes one long frame, and nobody sees them. att.late: what is to be done, its spell names read again
-- ("names") or also its copies made for the raid you are in ("raid"). Not while the options are open, as no turn comes then.
function Engine.Later(region, att, what)
  if not WA.IsAuraLoaded or WA.IsAuraLoaded(region.id) == true or InPreview() then return false end
  if att.late ~= "raid" then att.late = what end
  return true
end
function Engine.CatchUp(region)
  local att = attachments[region]
  local raid = att.late == "raid"
  att.late = nil
  local data = att.want and WA.GetData(region.id)
  if not data then return end
  Guard("sync", Engine.Sync, region, data)
  if raid and Engine.NeedsRaid(att) then Schedule(region) end
end
-- a display on the whole raid that has yet to make its copies for it: made as it is applied while you are in one (Engine.ApplyCopies)
function Engine.NeedsRaid(att)
  return att.active and att.want and att.want.group and att.raidWanted and not att.raidBuilt
end

function Engine.RunStandby(last)
  if InPreview() or not (WA.IsAuraLoaded and Private.EnsureRegion and Private.GetDataByUID) then return end
  if not Engine.IsSafe() then Engine.standbyDirty = true; return end
  Engine.standbyDirty = nil
  -- first the ones that WeakAuras has loaded before their turn came, then copies for the raid, the frames still missing, spell names
  local first, todo, rest = {}, {}, {}
  for region, att in pairs(attachments) do
    if att.late and WA.IsAuraLoaded(region.id) == true then table.insert(first, 1, region)
    elseif att.late then table.insert(att.late == "raid" and first or rest, region) end
  end
  for uid, plan in pairs(decided) do
    local data = plan and Engine.standbyTried[uid] ~= plan and Private.GetDataByUID(uid)
    local r = data and Private.regions[data.id]
    if data and WA.IsAuraLoaded(data.id) == false and not (r and r.region) then todo[#todo + 1] = uid end
  end
  local n, most, ms, t0 = 0, last and 40 or 10, last and 50 or 5, debugprofilestop and debugprofilestop()
  local function Full()                     -- no room for one more in this frame: the others in the next one
    n = n + 1
    if n <= most and not (t0 and debugprofilestop() - t0 > ms) then return false end
    if last then Engine.standbyDirty = true else Engine.PrepareStandby() end
    return true
  end
  for _, region in ipairs(first) do if Full() then break end Engine.CatchUp(region) end
  for _, uid in ipairs(todo) do
    if Full() then break end
    Engine.standbyTried[uid] = decided[uid]
    xpcall(function()
      local data = Private.GetDataByUID(uid)
      local region = data and Private.EnsureRegion(data.id)
      -- and its place under its Dynamic Group, which WeakAuras would give it as it shows: the frame changes its parent then
      local group = region and data.parent and WA.GetRegion(data.parent)
      if group and group.AddChild then group:AddChild(data.id) end
    end, Private.GetErrorHandlerUid(uid, "ForeverEngine standby"))
  end
  for _, region in ipairs(rest) do if Full() then break end Engine.CatchUp(region) end
  Dyn.RunQueued()                           -- a group these frames, or the fight's own scan, planned anew: its other children
end

-- Asked for after every load scan and as a fight ends (Engine.Flush): the next frame, the first time two seconds after the login's
-- scan, which has enough to do. As a fight starts, before the lockdown (PLAYER_REGEN_DISABLED; the scan as WeakAuras shuts its
-- options then), what is still missing is made at once, as much as fits: the next frame is too late. During the fight it waits
-- (standbyDirty).
function Engine.PrepareStandby()
  if UnitAffectingCombat and UnitAffectingCombat("player") then Guard("standby", Engine.RunStandby, true); return end
  if Engine.standbyQueued then return end
  Engine.standbyQueued = true
  C_Timer.After(Engine.standbyRan and 0 or 2, function()
    Engine.standbyQueued = nil
    if WA.IsLoginFinished and not WA.IsLoginFinished() then Engine.PrepareStandby(); return end
    Engine.standbyRan = true
    Guard("standby", Engine.RunStandby)
  end)
end

function Engine.Flush()
  if not Engine.IsSafe() then return end
  if Dyn.loadsDirty then Dyn.FlushLoads() end      -- load changes seen while auras were secret
  if Dyn.linksOpen then Dyn.GateLinks() end        -- links the game would not open in the fight (Dyn.GateLink)
  Dyn.RetireGivenUp()
  for region in pairs(pending) do pending[region] = nil; Apply(region) end
  FlushReadds()
  if Engine.standbyDirty then Engine.PrepareStandby() end
  if Engine.spellsDirty then Engine.spellsDirty = nil; Engine.QueueSpells(0) end     -- put off in the fight (OnSpellbookChanged)
end

local function ScheduleAll()
  for region, att in pairs(attachments) do if att.want or att.active then Schedule(region) end end
end

local function ComputeSig(region, data, plan)
  local w, h = RegionSize(region)
  local parts = { plan.key, w, h, tostring(data.cooldown), tostring(data.cooldownSwipe), tostring(data.cooldownEdge),
    tostring(data.cooldownTextDisabled), tostring(data.inverse), tostring(data.desaturate), tostring(data.useTooltip),
    tostring(data.iconSource), tostring(data.displayIcon),
    tostring(data.texture), tostring(data.textureSource), tostring(data.textureInput), tostring(data.orientation),
    tostring(data.icon), tostring(data.icon_side), table.concat(data.barColor or {}, ","),
    tostring(data.enableGradient), table.concat(data.barColor2 or {}, ","), tostring(data.gradientOrientation),
    table.concat(data.backgroundColor or {}, ","), table.concat(data.icon_color or {}, ","),
    tostring(data.foreverEngineRange), tostring(data.foreverEngineRangeSpell), tostring(data.foreverEngineGlowPart),
    SoundSig(data), tostring(data.parent), Dyn.Sig(data), plan.stacks and plan.stacks.key or "", plan.looksKey or "",
    plan.buffed and plan.buffed.key or "", (plan.group or plan.looksKey) and tostring(data.alpha) or "",   -- copies on unit frames; Engine.LookAlpha
    table.concat(data.color or {}, ","), region.icon and table.concat({ region.icon:GetTexCoord() }, ",") or "",
    Engine.AnimKey(data) }
  if data.regionType == "progresstexture" then
    for _, k in ipairs({ "foregroundTexture", "backgroundTexture", "sameTexture", "desaturateForeground",
                         "desaturateBackground", "blendMode", "textureWrapMode", "backgroundOffset", "compress",
                         "crop_x", "crop_y", "rotation", "auraRotation", "mirror", "user_x", "user_y",
                         "startAngle", "endAngle" }) do
      parts[#parts + 1] = tostring(data[k])
    end
    parts[#parts + 1] = table.concat(data.foregroundColor or {}, ",")
  elseif data.regionType == "model" then
    for _, k in ipairs({ "model_fileId", "modelIsUnit", "modelDisplayInfo", "api", "model_x", "model_y", "model_z",
                         "model_st_tx", "model_st_ty", "model_st_tz", "model_st_rx", "model_st_ry", "model_st_rz",
                         "model_st_us", "rotation", "sequence", "advance", "portraitZoom", "alpha", "border" }) do
      parts[#parts + 1] = tostring(data[k])
    end
  elseif data.regionType == "stopmotion" then
    for _, k in ipairs({ "foregroundTexture", "backgroundTexture", "sameTexture", "hideBackground", "frameRate",
                         "animationType", "inverse", "startPercent", "endPercent", "backgroundPercent",
                         "desaturateForeground", "desaturateBackground", "blendMode",
                         "customForegroundFrames", "customForegroundRows", "customForegroundColumns",
                         "customForegroundFileWidth", "customForegroundFileHeight", "customForegroundFrameWidth",
                         "customForegroundFrameHeight", "customBackgroundFrames", "customBackgroundRows",
                         "customBackgroundColumns" }) do
      parts[#parts + 1] = tostring(data[k])
    end
    parts[#parts + 1] = table.concat(data.foregroundColor or {}, ",")
    parts[#parts + 1] = table.concat(data.backgroundColor or {}, ",")
  elseif data.regionType == "texture" then
    for _, k in ipairs({ "texture", "rotation", "rotate", "mirror", "desaturate", "blendMode", "textureWrapMode" }) do
      parts[#parts + 1] = tostring(data[k])
    end
    local wa = region.texture and region.texture.texture
    if wa and wa.GetTexCoord then parts[#parts + 1] = table.concat({ wa:GetTexCoord() }, ",") end
  elseif data.regionType == "text" then
    for _, k in ipairs({ "displayText", "font", "fontSize", "outline", "justify", "automaticWidth", "fixedWidth",
                         "wordWrap", "shadowXOffset", "shadowYOffset" }) do
      parts[#parts + 1] = tostring(data[k])
    end
    parts[#parts + 1] = table.concat(data.shadowColor or {}, ",")
    parts[#parts + 1] = Engine.TimeFormatKey(data, "displayText_format_")
    local kind = TextKind(data)
    if region.text and kind == "plain" then parts[#parts + 1] = PlainText(region, data) end
    if kind == "pair" then parts[#parts + 1] = Engine.TextChainPoint(data) end   -- selfPoint, the group's
  end
  for si, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subbackground" then parts[#parts + 1] = "behind:" .. si     -- (the levels of all the others go by its place)
    elseif sub.type == "subtext" then
      parts[#parts + 1] = table.concat({ si, tostring(sub.text_text), tostring(sub.text_visible), tostring(sub.text_font),
        tostring(sub.text_fontSize), tostring(sub.text_fontType), tostring(sub.anchor_point), tostring(sub.text_selfPoint),
        tostring(sub.text_anchorXOffset), tostring(sub.text_anchorYOffset), tostring(sub.text_justify),
        sub.text_color and table.concat(sub.text_color, ",") or "", Engine.TimeFormatKey(sub, "text_text_format_"),
        -- what a copy takes from WA besides (Engine.DrawPlainSubs), and whether a condition, the display's custom code or
        -- another trigger's number keeps it WA's (Engine.TextLive, Engine.CodeTouchesSubs, Engine.WAText)
        tostring(sub.text_automaticWidth), tostring(sub.text_fixedWidth), tostring(sub.text_wordWrap), tostring(sub.rotateText),
        sub.text_shadowColor and table.concat(sub.text_shadowColor, ",") or "", tostring(sub.text_shadowXOffset),
        tostring(sub.text_shadowYOffset), Engine.TextLive(data, si) and "live" or "",
        Engine.CodeTouchesSubs(data) and "code" or "", Engine.WAText(data, si) and "own" or "" }, "/")
    elseif sub.type == "subglow" then
      parts[#parts + 1] = table.concat({ "glow", si, tostring(sub.glow), tostring(sub.useGlowColor),
        sub.glowColor and table.concat(sub.glowColor, ",") or "", tostring(sub.glowScale),
        tostring(sub.glowXOffset), tostring(sub.glowYOffset), tostring(sub.glowType), tostring(sub.glowLines),
        tostring(sub.glowFrequency), tostring(sub.glowLength), tostring(sub.glowThickness), tostring(sub.glowBorder),
        tostring(sub.glowStartAnim), tostring(sub.glowDuration), tostring(sub.anchor_area) }, "/")
    elseif sub.type == "subborder" then
      parts[#parts + 1] = table.concat({ "border", si, tostring(sub.border_visible), tostring(sub.border_edge),
        tostring(sub.border_size), tostring(sub.border_offset), sub.border_color and table.concat(sub.border_color, ",") or "",
        tostring(sub.border_alpha), tostring(sub.border_ppscale), tostring(sub.anchor_area) }, "/")
    end
  end
  parts[#parts + 1] = Engine.BorderLive(data, plan) and "border:wa" or ""
  return table.concat(parts, "|")
end

-- The engine has two marks in the options' list: the yellow triangle (WeakAuras' severity "warning") for a display that is blind in
-- combat (Engine.Verdict), the blue i ("info") for the others it has something to say about. Each has a key of its own, so a group's
-- row can show both. No severity: no mark.
Engine.WARN_BLIND = WARN .. "_blind"
Engine.looked = {}                                         -- uid -> the text of a mark only the options gave (Engine.LookForList)
Engine.redraw = nil                                        -- told of a new mark (its uid) while the options are open: set by them
Engine.unread = {}                                         -- uids whose rows WeakAuras drew while they were closed
function Engine.PutMark(uid, severity, message)
  local W = Private.AuraWarnings
  if not uid or not W then return end                      -- (a warning without a display: WeakAuras would say it in chat)
  local key, other = WARN, Engine.WARN_BLIND
  if severity == "warning" then key, other = other, key end
  if W.foreverAll then
    -- Past WeakAuras' UpdateWarning, which has the rows of all groups around the display drawn anew at once, and again for the next
    -- display: with a big group, seconds. The options draw them together, a moment later.
    local own = W.foreverAll[uid] or {}
    if not (severity or own[key] or own[other]) then return end
    W.foreverAll[uid] = own
    own[other], own[key] = nil, severity and { severity = severity, message = message } or nil
    if Engine.redraw then Engine.redraw(uid) end
  else
    pcall(W.UpdateWarning, uid, other)
    pcall(W.UpdateWarning, uid, key, severity, message)
  end
end
local function SetWarning(att, uid, severity, message)
  local key = tostring(severity) .. "\n" .. tostring(message)
  if att.warn == key then return end
  att.warn = key
  Engine.PutMark(uid, severity, message)
end

-- Region side; runs after every icon modify (incl. the mover's per-frame Add): idempotent and cheap.
function Engine.Sync(region, data)
  if not data then return end
  if region.cloneId and region.cloneId ~= "" then return end
  -- Private.Convert drops Private.regions[id] without a Delete: retire attachments on orphans with our id.
  for other, oatt in pairs(attachments) do
    if other ~= region and other.id == region.id and oatt.want then oatt.want = nil; Schedule(other) end
  end
  local att = attachments[region]
  if not att then
    att = { region = region, shadows = {}, isBar = data.regionType == "aurabar", isTex = data.regionType == "progresstexture",
            isPic = data.regionType == "texture", isText = data.regionType == "text",
            isMotion = data.regionType == "stopmotion", isModel = data.regionType == "model" }
    attachments[region] = att
  end
  local plan = decided[data.uid]
  local isAura2 = false
  for _, tr in ipairs(data.triggers or {}) do
    if tr and tr.trigger and tr.trigger.type == "aura2" then isAura2 = true; break end
  end
  if plan and not isAura2 then
    -- the trigger side only re-classifies aura2 triggers; a display whose Aura triggers all changed
    -- type would otherwise keep yesterday's plan
    plan = false; decided[data.uid] = false; nameWatch[data.uid] = nil
  end
  if plan == nil then plan = Engine.Classify(data) or false end   -- no Add seen yet (should not happen)
  if plan and plan.byName and plan.gen ~= spellbookGen then
    local fresh = Engine.Classify(data)
    if fresh then plan = fresh; decided[data.uid] = fresh          -- new ranks / sightings -> new filters
    else plan.gen = spellbookGen end                               -- eligibility is the trigger side's call
  end
  -- Auto-clone 'All' whose Dynamic Group lays out its children another way than when the trigger side took its
  -- verdict (Engine.allLayouts): added again at safe time (FlushReadds, a frame later: not inside WA's modify),
  -- which takes the verdict afresh. Until then it stays as decided. Not a display with no Aura trigger left: nothing
  -- would take a verdict for it, and it would be added again every frame.
  local lay = data.uid and Engine.allLayouts[data.uid]
  local stale = isAura2 and lay ~= nil and lay ~= Engine.AllLayout(data)
  if stale and not readd[data.uid] then
    readd[data.uid] = true
    C_Timer.After(0, FlushReadds)
  end
  if not plan then
    if att.want or att.active then att.want = nil; Schedule(region) end
    -- asked afresh: should the answer be yes by now, the trigger side's verdict still stands until the display is added again
    -- (Engine.SetupState: 'not engine-driven yet')
    if isAura2 and ENGINE_REGIONS[data.regionType] then
      RefreshStatus(att, region, data)
    else
      att.said = nil                                              -- not the engine's: only the options look whether it is blind
      SetWarning(att, data.uid, nil, nil)                         -- (Engine.LookForList)
    end
    return
  end
  local sig = ComputeSig(region, data, plan)
  att.want, att.wantSig = plan, sig
  -- A shown child still waiting for its place in the row (Dyn.Place found nothing of its group to measure from) is not done: this is its
  -- chance when the others stand, as when its whole group turns engine-driven at once. One that is not shown has nowhere to go yet.
  if not (att.active and att.sig == sig and not pending[region] and not (att.dynRetry and region:IsShown())) then Schedule(region) end
  RefreshStatus(att, region, data, plan)                          -- after: it says whether the display is set up
end

-- As the options open: the marks of displays at the unit frames: one that hangs by your own unit says whether a frame shows you now
-- (Engine.PlaceNote)
function Engine.RefreshFrameMarks()
  for region, att in pairs(attachments) do
    local data = att.said and att.want and not (att.want.group and att.want.group.clones) and WA.GetData(region.id)
    local gdata = data and data.parent and WA.GetData(data.parent)
    if data and (data.anchorFrameType == "UNITFRAME" or (gdata and gdata.useAnchorPerUnit and gdata.anchorPerUnit == "UNITFRAME")) then
      Guard("status", RefreshStatus, att, region, data, att.want)
    end
  end
end

-- the mark in the options' list: the status text of the two tabs (also after the copies for a raid were made, and as a display
-- that had to wait is set up). att.said: what it says of the engine's progress (Engine.SetupState)
RefreshStatus = function(att, region, data, plan)
  att.said = Engine.SetupState(data) or "done"
  local text, _, v = Engine.Explain(data, plan)
  if data.uid then Engine.looked[data.uid] = nil end
  SetWarning(att, data.uid, v and v.blind and "warning" or "info", text)
end

-- whether this character can use a display: it is loaded, or on standby until its Load tab lets it in (WeakAuras' false). nil: it is
-- for another class, level, talent, item ..., or on Load: Never
function Engine.CanLoad(id) return not WA.IsAuraLoaded or WA.IsAuraLoaded(id) ~= nil end

-- The tab of the options where a display's whole answer stands: the Display tab. An Empty Base Region has no such text there: it stands at
-- its Aura triggers, and where it has none of those only the Information tab shows it, with the display's other warnings.
function Engine.AnswerTab(data)
  if data.regionType ~= "empty" then return "region" end
  return Engine.HasNoAuraTrigger(data) and "information" or "trigger"
end

-- A look at one display for the list, while the options are open (ForeverEngineAuraOptions.lua). The engine renews the marks of its
-- own displays as it works on them; what their Dynamic Group or its other children changed for them, it says here. The others (without
-- a frame, as one on standby since the login; without an Aura trigger; an Empty Base Region) get a mark here only: the triangle while
-- they are blind and this character can use them.
function Engine.LookForList(data)
  local uid = data.uid
  local r = data.id and Private.regions and Private.regions[data.id]
  local region = type(r) == "table" and r.region or nil
  local att = region and attachments[region]
  if not uid then return end
  if att and att.said then RefreshStatus(att, region, data, att.want or nil); return end
  local v = Engine.CanLoad(data.id) and Engine.Verdict(data)
  local text = v and v.blind and v.text or nil
  if text == Engine.looked[uid] then return end
  Engine.looked[uid] = text
  Engine.PutMark(uid, text and "warning", text)
end

-- as the options close: the marks only they gave
function Engine.ForgetLooks()
  for uid in pairs(Engine.looked) do
    Engine.looked[uid] = nil
    Engine.PutMark(uid)
  end
end

do
  -- What the list makes of the marks: Private.AuraWarnings.GetAllWarnings (its rows) and FormatWarnings (the Information tab).
  -- WeakAuras shows one message per severity: on a group's row the first child's, as if it spoke for the whole group, and of two
  -- messages of one display either. So where the engine has a mark, the text behind that icon is put together here: on a group's row
  -- how many displays it is about and the first of them, and below it what WeakAuras itself says with the same icon.
  local W = Private.AuraWarnings
  local all, rowOf, textOf = W and W.foreverAll, W and W.GetAllWarnings, W and W.FormatWarnings
  if all and rowOf and textOf then
    local OURS = { [WARN] = true, [Engine.WARN_BLIND] = true }
    local NAMES = 5                                        -- on a group's row at most

    -- The engine's mark of a display, weighed as it is read: the triangle is for displays this character can use (can), and that can
    -- change at any time. A blind one that is not loaded has the blue i. One that only the options gave a mark has none then; it has
    -- its mark for as long as they remember it (Engine.looked), whatever the engine does with the display meanwhile.
    local function Mark(data, can)
      local own = data.uid and all[data.uid]
      if not own then return nil end
      local blind, text = own[Engine.WARN_BLIND], Engine.looked[data.uid]
      if text then
        blind = can and (blind or { severity = "warning", message = text }) or nil
        own[Engine.WARN_BLIND] = blind
      elseif blind then
        blind.severity = can and "warning" or "info"
      end
      return blind or own[WARN]
    end

    local function Name(data) return Engine.ChatForm("'" .. tostring(data.id) .. "'") end
    local function Names(list)
      local out = {}
      for i = 1, math.min(#list, NAMES) do out[i] = Name(list[i]) end
      if #list > NAMES then return T("%s and %d more"):format(table.concat(out, ", "), #list - NAMES) end
      local last = table.remove(out)
      return #out > 0 and T("%s and %s"):format(table.concat(out, ", "), last) or last
    end

    -- a group's row. list: the displays with this icon; n: all displays in the group, can: those of them loaded or on standby
    local function GroupText(severity, list, n, can)
      if severity == "warning" then
        local who = can == 1 and T("the one display loaded or on standby in this group")
                    or #list == can and T("all %d displays loaded or on standby in this group"):format(can)
                    or T("%d of the %d displays loaded or on standby in this group"):format(#list, can)
        return (#list == 1 and T("|cffff8800Blind in combat:|r %s: %s. Its own triangle says why; a click here opens it.")
                or T("|cffff8800Blind in combat:|r %s: %s. The triangle at each one says why; a click here opens the first.")):format(who, Names(list))
      end
      local who = n == 1 and T("the one display in this group") or #list == n and T("all %d displays in this group"):format(n)
                  or T("%d of the %d displays in this group"):format(#list, n)
      return (#list == 1 and T("|cff33ff99Notes on combat:|r %s: %s. Its own i shows the note; a click here opens it.")
              or T("|cff33ff99Notes on combat:|r %s: %s. The i at each one shows its note; a click here opens the first.")):format(who, Names(list))
    end

    -- the displays in a group and in the groups in it, in the order of the list
    local function Leaves(data, see, depth)
      for _, id in ipairs(data.controlledChildren) do
        local child = WA.GetData(id)
        if child and not child.controlledChildren then see(child)
        elseif child and depth < 50 then Leaves(child, see, depth + 1) end
      end
    end

    local function Fill(data, results, seen)
      for severity, list in pairs(seen.ours) do
        local first = list[1]
        -- (WeakAuras goes by its first child with our key: where that one has the other icon, this one comes from the display itself)
        local r = first and (results[severity] or rowOf(first.uid)[severity])
        if r then
          local group, both, keys = data.controlledChildren ~= nil, false, {}
          local said = { group and GroupText(severity, list, seen.n, seen.can) or seen.text }
          for key in pairs(seen.theirs[severity]) do keys[#keys + 1] = key end
          table.sort(keys)
          for _, key in ipairs(keys) do
            local message, of = unpack(seen.theirs[severity][key])
            said[#said + 1] = group and ("%s: %s"):format(Name(of), message) or message
            both = both or of == first
          end
          -- a click opens the (first) display where its status text stands (Engine.AnswerTab); on the Information tab when WeakAuras has
          -- a warning of its own there, as that one lists them all
          r.message, r.auraId, r.key = table.concat(said, "\n\n"), first.id, severity == "warning" and Engine.WARN_BLIND or WARN
          r.tab = both and "information" or Engine.AnswerTab(first)
          results[severity] = r
        end
      end
    end

    function W.GetAllWarnings(uid)
      local data = Private.GetDataByUID(uid)
      if not data then return {} end                       -- a row that stands a moment longer than its display
      -- With the options closed nobody sees the rows, but WeakAuras draws them anew all the same, at every Lua error of a display, in a
      -- fight too, and a group's with it: its own list is enough then, and the options draw such a row anew as they open (Private.Pause
      -- there).
      if not Engine.redraw then
        Engine.unread[uid] = true
        return rowOf(uid)
      end
      local seen = { ours = { info = {}, warning = {} }, theirs = { info = {}, warning = {} }, n = 0, can = 0 }
      local function see(d)
        local can = Engine.CanLoad(d.id)
        local mark = Mark(d, can)
        seen.n, seen.can = seen.n + 1, seen.can + (can and 1 or 0)
        if mark then table.insert(seen.ours[mark.severity], d); seen.text = mark.message end
        for key, o in pairs(d.uid and all[d.uid] or {}) do
          local theirs = not OURS[key] and seen.theirs[o.severity]
          if theirs and not theirs[key] then theirs[key] = { o.message, d } end
        end
      end
      local ok
      if data.controlledChildren then ok = Guard("marks", Leaves, data, see, 1) else ok = Guard("marks", see, data) end
      local results = rowOf(uid)
      if ok then Guard("marks", Fill, data, results, seen) end
      -- a group's row has one icon for sounds and one for speech, with what WeakAuras says of the first display that has any: whose it is
      for _, severity in ipairs(data.controlledChildren and { "sound", "tts" } or {}) do
        local r = results[severity]
        local of = r and r.auraId and WA.GetData(r.auraId)
        if of then r.message = ("%s: %s"):format(Name(of), r.message) end
      end
      return results
    end

    function W.FormatWarnings(uid)
      local data = Private.GetDataByUID(uid)
      if data then Guard("marks", Mark, data, Engine.CanLoad(data.id)) end
      return textOf(uid)
    end
  end
end

---------------------------------------------------------------------------- secret values in custom code
-- An aura's own custom code (custom trigger, custom text, custom check, actions) that reads a value
-- the client keeps secret in combat fails by design on Forever; no addon change can make it compare
-- a secret. Recognised by the error text plus the place: a custom trigger, or a chunk the aura's
-- author wrote (the addon compiles user code as "return <code>"). Anything else stays a real error.
-- ("secret key": a table the game keeps shut, "cannot be indexed with secret keys")
local function IsSecretError(msg)
  return msg:find("a secret [%a ]*value") or msg:find("secret value") or msg:find("when secret") or msg:find("secret key")
end

function Private.ForeverSecretCustomError(data, context, message)
  if issecretvalue(message) then return nil end
  local msg = tostring(message or "")
  if not IsSecretError(msg) then return nil end
  local custom = msg:find('^%[string "return') ~= nil
  local n = tonumber(tostring(context or ""):match("(%d+)"))
  local trig = n and type(data.triggers) == "table" and data.triggers[n] and data.triggers[n].trigger
  if trig and trig.type == "custom" then custom = true end
  if not custom then return nil end
  -- remembered for the display's status text until it is added anew; the mark in the list follows, a frame later (this runs
  -- inside WeakAuras' error handler). The first place stays: of two that stop in turn, perhaps on every frame, the text would be
  -- written anew each time. Only a trigger takes it over from something else, as more hangs on it.
  local uid, place = data.uid, tostring(context or T("custom code"))
  if uid then Engine.secretAt[uid] = GetTime() end
  local old = uid and Engine.secretCode[uid]
  if uid and (not old or (n and not old:find("%d"))) then
    Engine.secretCode[uid] = place
    C_Timer.After(0, function()
      local r = Private.regions and Private.regions[data.id]
      local region = type(r) == "table" and r.region or nil
      local att = region and attachments[region]
      if att and att.said and Engine.secretCode[uid] then Guard("status", RefreshStatus, att, region, data, att.want or nil) end
      if Private.callbacks.Fire then Private.callbacks:Fire("ForeverSecretCode", uid, data.id, data) end   -- (one without an Aura trigger: Engine.LookForList)
    end)
  end
  return T("The custom code in '%s' (%s) reads a value WoW Forever keeps secret from addons (most of them in combat, some such as your current mana always), so that part of the aura cannot work. It is the aura's own code, not an EverAuras bug: turn the aura off, or replace the custom trigger with a built-in one.")
    :format(tostring(data.id), tostring(context or T("custom code")))
end

---------------------------------------------------------------------------- zero-diff hooks into the core
local icon = Private.regionTypes and Private.regionTypes.icon
if not icon then return end
icon.default.foreverEngine = true            -- per-display opt-out (false); Private.validate fills it in
icon.default.foreverEngineRange = false      -- 'only while the spell is in range of the unit'
icon.default.foreverEngineRangeSpell = ""    -- override for the range-check spell (blank = trigger's spell)
icon.default.foreverEngineGlowPart = "both"  -- missing + time left: where the static glow goes
icon.default.foreverEngineSelfDebuff = false  -- debuffs on yourself: match any own debuff by duration
icon.default.foreverEngineSelfDebuffMax = ""  -- its longest duration in seconds (blank = as seen)

for _, rt in ipairs({ "aurabar", "progresstexture", "texture", "text", "stopmotion", "model" }) do
  local regionType = Private.regionTypes and Private.regionTypes[rt]
  if regionType and regionType.modify and regionType.default then
    regionType.default.foreverEngine = true
    regionType.default.foreverEngineRange = false
    regionType.default.foreverEngineRangeSpell = ""
    regionType.default.foreverEngineSelfDebuff = false
    regionType.default.foreverEngineSelfDebuffMax = ""
    local origModify = regionType.modify
    regionType.modify = function(parent, region, data)
      origModify(parent, region, data)
      Guard("sync", Engine.Sync, region, data)
    end
  end
end

do
  -- WA shows every shown display's model again after a cinematic or the world map (PreShowModels),
  -- without a layout pass: engine-driven Models hide WA's own model again right after
  local preShowModels = Private.PreShowModels
  if type(preShowModels) == "function" then
    Private.PreShowModels = function(...)
      preShowModels(...)
      for region, att in pairs(attachments) do
        if att.active and att.isModel then pcall(Engine.SetModelVisuals, region, false) end
      end
    end
  end
end

do
  -- a Dynamic Group re-plans its packing whenever WA sets it up (grow, spacing, children, ...)
  local dyn = Private.regionTypes and Private.regionTypes.dynamicgroup
  if dyn and dyn.modify then
    local origDyn = dyn.modify
    dyn.modify = function(parent, region, data)
      origDyn(parent, region, data)
      Guard("dynamic group", Dyn.Refresh, data)
    end
  end
end

local function ApplyAuraCountdown(region, data)
  local cd = region and region.cooldown
  if not (cd and cd.SetCountdownFormatter) then return end
  local fmt = IsAuraOnlyDisplay(data) and Private.ForeverAuraCountdownFormatter() or nil
  if region.foreverCountdown ~= fmt then
    region.foreverCountdown = fmt
    pcall(cd.SetCountdownFormatter, cd, fmt)
  end
end

local origModify = icon.modify
icon.modify = function(parent, region, data)
  origModify(parent, region, data)
  Guard("countdown", ApplyAuraCountdown, region, data)
  Guard("sync", Engine.Sync, region, data)
end

local origApplyFrameLevel = Private.ApplyFrameLevel
local ApplyEngineFrameLevels
function Private.ApplyFrameLevel(region, frameLevel)
  origApplyFrameLevel(region, frameLevel)
  Guard("layout", ApplyEngineFrameLevels, region, frameLevel)
end
ApplyEngineFrameLevels = function(region, frameLevel)
  local att = attachments[region]
  if not (att and att.active and att.host) then return end
  local base = frameLevel or (Private.frameLevels and Private.frameLevels[region.id]) or 5
  att.levelBase = base                                     -- the glow holders' order against WA's own (Engine.GlowLevel)
  local h = region:GetFrameLevel() + 1                     -- L+2 (region is L+1 via subbackground)
  -- the clips, and in a packed row the host itself, hang on the containers' secret edges and are forbidden to us
  -- while an aura is shown in combat (as the late clip): best effort, every level from the region's, which is ours to ask
  Engine.SafeLevel(att.host, h)
  Engine.HostLevels(att, h)
  -- a group trigger's stacked copies keep their bands above the host (Engine.BandCopy): taken again only
  -- when the host moved, since a Dynamic Group lays its children out (and calls this) again and again
  for _, cp in pairs(att.copies or {}) do
    if cp.band and cp.ok and cp.bandFrom ~= h then
      pcall(Engine.BandCopy, att, cp, cp.band, cp.bandLayout); pcall(Engine.CopyLevels, cp)
    end
  end
  pcall(SetRemainLevels, att)
  if att.sided then Engine.OwnSide(att, region, att.ownMoved) end      -- WeakAuras' new sub-elements, before their levels
  Engine.SubRegionLevels(att, region, base)
  if att.sided then Engine.OffLevels(att, region) end
  Engine.OnLayout(region)
end

local origPause, origResume = Private.Pause, Private.Resume
function Private.Pause(...)  origPause(...);  ScheduleAll(); Engine.RefreshFrameMarks() end
function Private.Resume(...) origResume(...); ScheduleAll() end

-- a full Add: its custom code may be other code now. Told as the Add ends: what stopped in it (the same frame) stays
Private.callbacks:RegisterCallback("Add", function(_, uid, id, data, simpleChange)
  if uid and not simpleChange and Engine.secretAt[uid] ~= GetTime() then Engine.secretCode[uid], Engine.secretAt[uid] = nil, nil end
  -- Turned into an Empty Base Region: WeakAuras drops its old frame without a word, and no Engine.Sync runs for the new one. So the
  -- mark, which spoke of the display as it was, goes here, and the old frame gives it none any more (Apply)
  if type(data) == "table" and not data.controlledChildren and not ENGINE_REGIONS[data.regionType] then
    for region, att in pairs(attachments) do if region.id == id then att.said = nil end end
    Engine.PutMark(uid)
  end
end)
Private.callbacks:RegisterCallback("AboutToDelete", function(_, uid) Engine.secretCode[uid], Engine.secretAt[uid] = nil, nil end)

Private.callbacks:RegisterCallback("AboutToDelete", function(_, uid, id)
  decided[uid], nameWatch[uid], readd[uid], durWatch[uid], fpUsers[uid], lateUsers[uid] = nil, nil, nil, nil, nil, nil
  Engine.allLayouts[uid], Engine.looked[uid] = nil, nil
  for region, att in pairs(attachments) do
    if region.id == id and att.want then att.want = nil; Schedule(region) end
  end
end)
Private.callbacks:RegisterCallback("WA_SECRET_STATE_UPDATE", function() Engine.Flush(); Engine.RetrySounds() end)

---------------------------------------------------------------------------- learning + spellbook events
local QueueSpellbookRefresh   -- defined below

-- Walk a unit's auras while they are plain and remember the ids behind the names our triggers use.
-- While auras are plain, remember every debuff on you as a fingerprint, for displays that match by it.
local function LearnFingerprints(unit)
  if not (next(durWatch) or next(fpUsers) or next(lateUsers)) or not Engine.IsSafe() then return end
  local all = Fingerprints()
  if not all then return end
  local changed = false
  for i = 1, 40 do
    local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL")
    if not ok or type(a) ~= "table" then break end
    local id, dur = a.spellId, a.duration
    if type(id) == "number" and type(dur) == "number" and not issecretvalue(id) and not issecretvalue(dur) then
      -- durations come with a few ms of noise (60 one time, 60.001 the next): keep a tenth
      local fp = { duration = math.floor(dur * 10 + 0.5) / 10 }
      local dispel = a.dispelName
      if type(dispel) == "string" and not issecretvalue(dispel) and dispel ~= "" then fp.dispel = dispel end
      for _, k in ipairs(FP_FLAGS) do
        local v = a[k]
        if type(v) == "boolean" and not issecretvalue(v) then fp[k] = v end
      end
      local old = all[id]
      local same = type(old) == "table" and old.duration == fp.duration and old.dispel == fp.dispel
      if same then
        for _, k in ipairs(FP_FLAGS) do if old[k] ~= fp[k] then same = false; break end end
      end
      if not same then all[id] = fp; changed = true end
    end
  end
  if changed then
    -- A new debuff seldom concerns these displays, and a re-add restarts a display (hidden and shown again, with its On Hide
    -- and On Show): only the ones whose verdict or filter really changes. Classify fills the three tables again, so not in them.
    local uids = {}
    for _, set in ipairs({ durWatch, fpUsers, lateUsers }) do
      for uid in pairs(set) do uids[uid] = true end
    end
    for uid in pairs(uids) do
      local data = Private.GetDataByUID and Private.GetDataByUID(uid)
      local plan, was = data and Engine.Classify(data), decided[uid]
      if data and (plan and plan.key or false) ~= (was and was.key) then
        readd[uid] = true
      elseif data then
        -- the same verdict, perhaps for one reason fewer or with other notes: its status line is read again, the display left alone
        if plan then decided[uid] = plan end
        local r = Private.regions[data.id]
        if r and r.region and attachments[r.region] then Guard("sync", Engine.Sync, r.region, data) end
      end
    end
    FlushReadds()
  end
end

-- Property-based displays with a sound take their spell ids from the shared memory: re-register them.
local function RefreshPropertySounds()
  for region, att in pairs(attachments) do
    local plan = att.active and att.want
    local data = plan and plan.nameless and WA.GetData(region.id)
    local acts = data and data.actions
    if data and SoundRoutes(plan) and acts and (SoundSource(acts.start) or SoundSource(acts.finish)) then
      pcall(ApplySounds, att, region, data, plan)
      Engine.StopRoutedLoop(att, region, data)
      RefreshStatus(att, region, data, plan)
    end
  end
end

-- Units whose auras feed the shared memory. Other players' nameplates are left out (a city would keep
-- it busy for nothing); group members count.
local function Learnable(unit)
  if type(unit) ~= "string" then return false end
  if unit == "player" or unit == "pet" or unit == "target" or unit == "focus" then return true end
  if unit:match("^party%d$") or unit:match("^partypet%d$") or unit:match("^raid%d+$") then return true end
  if unit:match("^nameplate%d+$") then return not UnitIsPlayer(unit) end
  return false
end

local learnDirty, learnQueued = {}, false
local LEARN_PER_SCAN = 12
local function ScanLearnable()
  learnQueued = false
  if not Engine.IsSafe() then wipe(learnDirty); return end
  local seen = AuraSeen()
  if not (seen and C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then wipe(learnDirty); return end
  local changed, done = false, 0
  for unit in pairs(learnDirty) do
    learnDirty[unit] = nil
    done = done + 1
    if UnitExists(unit) then
      for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        for i = 1, 40 do
          local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
          if not ok or type(a) ~= "table" then break end
          if RecordAura(seen, a, filter, unit) then changed = true end
        end
      end
      -- group members: the names our triggers use are learned here too (player, target, focus and pet
      -- learn on their own UNIT_AURA), coalesced like this scan
      if UNIT_OK[unit] == "group" and Engine.LearnFromUnit then Engine.LearnFromUnit(unit) end
    end
    if done >= LEARN_PER_SCAN then break end
  end
  if next(learnDirty) and not learnQueued then learnQueued = true; C_Timer.After(1, ScanLearnable) end
  if changed then RefreshPropertySounds() end
end

local function QueueLearn(unit)
  if not Learnable(unit) or not Engine.IsSafe() then return end
  learnDirty[unit] = true
  if not learnQueued then learnQueued = true; C_Timer.After(1, ScanLearnable) end
end

local function QueueLearnGroup()
  if not Engine.IsSafe() then return end       -- QueueLearn takes nothing then; the roster is not read
  for _, u in ipairs({ "player", "pet", "target", "focus" }) do QueueLearn(u) end
  local n = GetNumGroupMembers and GetNumGroupMembers() or 0
  local raid = Engine.InRaid()
  for i = 1, raid and math.min(n, 40) or math.min(n, 4) do QueueLearn((raid and "raid" or "party") .. i) end
end

local learnEv = CreateFrame("Frame")
Private.frames["ForeverEngine Aura Memory"] = learnEv
Engine.RegisterEvents(learnEv, { "UNIT_AURA", "PLAYER_REGEN_ENABLED", "PLAYER_TARGET_CHANGED", "PLAYER_FOCUS_CHANGED",
                                 "NAME_PLATE_UNIT_ADDED", "GROUP_ROSTER_UPDATE", "PLAYER_LOGOUT" })
learnEv:SetScript("OnEvent", function(_, event, unit)
  if event == "PLAYER_LOGOUT" then
    Engine.Unhush()
    -- keep our aura sound ids, so the next session can tell whether the game kept them (CheckStaleSounds)
    local sv = SV()
    if sv then
      sv.foreverEngine = sv.foreverEngine or {}
      local ids = {}
      for _, att in pairs(attachments) do
        for _, sid in ipairs(att.soundIDs or {}) do ids[#ids + 1] = sid end
      end
      sv.foreverEngine.soundIDs = #ids > 0 and ids or nil
    end
    return
  end
  if event == "UNIT_AURA" or event == "NAME_PLATE_UNIT_ADDED" then QueueLearn(unit)
  elseif event == "PLAYER_TARGET_CHANGED" then QueueLearn("target")
  elseif event == "PLAYER_FOCUS_CHANGED" then QueueLearn("focus")
  else QueueLearnGroup() end   -- combat ended (debuffs still on are readable now), group changed
end)

local function LearnFromUnit(unit)
  if UNIT_OK[unit] and C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
    LearnFingerprints(unit)
  end
  if not UNIT_OK[unit] or not Engine.IsSafe() or not next(watchNames) then return end
  if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
  local learned = Learned()
  if not learned then return end
  local changed = false
  for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
    local i = 1
    while i < 200 do
      local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
      if not ok or type(a) ~= "table" then break end
      local nm, id = a.name, a.spellId
      if type(nm) == "string" and type(id) == "number" and not issecretvalue(nm) and not issecretvalue(id) then
        local key = nm:lower()
        if watchNames[key] then
          learned[key] = learned[key] or {}
          if not learned[key][id] then learned[key][id] = true; changed = true end
        end
      end
      i = i + 1
    end
  end
  if changed then QueueSpellbookRefresh() end   -- bumps the generation: re-classify, re-add, refilter
end

Engine.LearnFromUnit = LearnFromUnit

local function LearnFromAllUnits()
  for unit in pairs(UNIT_OK) do LearnFromUnit(unit) end
end

local spellbookDirty = false
local function OnSpellbookChanged()
  spellbookDirty = false
  -- nothing it finds in a fight could be set up before the fight is over: read then, once (Engine.Flush)
  if not Engine.IsSafe() then Engine.spellsDirty = true; return end
  spellbookGen = spellbookGen + 1
  RefreshSpellbook()
  for uid in pairs(nameWatch) do
    if decided[uid] == false then
      local data = Private.GetDataByUID and Private.GetDataByUID(uid)
      if data and Engine.Classify(data) then
        readd[uid] = true
      elseif data then
        -- still refused, perhaps for one reason fewer: its status line is read again, as in LearnFingerprints
        local r = Private.regions[data.id]
        if r and r.region and attachments[r.region] then Guard("sync", Engine.Sync, r.region, data) end
      end
    end
  end
  local later = false
  for region, att in pairs(attachments) do
    if att.want then
      local data = WA.GetData(region.id)
      if data and data.foreverEngineRange == true then att.sig = nil end   -- re-validate the range spell
      if data and (att.want.byName or att.sig == nil) then
        if Engine.Later(region, att, "names") then later = true else Engine.Sync(region, data) end
      end
    end
  end
  FlushReadds()
  if later then Engine.PrepareStandby() end
end

QueueSpellbookRefresh = function(wait)
  if spellbookDirty then return end
  spellbookDirty = true
  C_Timer.After(wait or 0.3, OnSpellbookChanged)     -- SPELLS_CHANGED bursts at login; coalesce
end
Engine.QueueSpells = QueueSpellbookRefresh

---------------------------------------------------------------------------- events
-- whether a display has a container on this unit ("group": on a party or raid token): its own, or a link of its window's
-- (Engine.ApplyAnds)
function Engine.Watches(att, unit)
  local function on(u) return u ~= nil and (u == unit or UNIT_OK[u] == unit) end
  if on(att.unit) then return true end
  for _, l in ipairs(att.andLinks or {}) do if on(l.unit) then return true end end
  return false
end

-- onlyChanged (a roster change): only the containers whose token now stands for someone else, or for no
-- one, or cannot be told; the others still watch the right member (and refresh themselves on UNIT_AURA).
-- unit (a new target, focus or pet): only the containers on it
function Engine.RefreshContainers(att, onlyChanged, unit)
  local function one(a)
    if not (a and a.container) or (unit and a.unit ~= unit) then return end
    local m = a.unit and Engine.MemberKey(a.unit)
    if onlyChanged and m ~= nil and m == a.member then return end
    a.member = m
    pcall(a.container.UpdateAllAuras, a.container)
    if a.pclipShown and a.container2 then pcall(a.container2.UpdateAllAuras, a.container2) end
    local rig = a.startRig
    if rig and rig.on then pcall(rig.container.UpdateAllAuras, rig.container) end
  end
  one(att)
  for _, l in ipairs(att.andLinks or {}) do one(l) end
  for i = 2, 4 do one(att.variants and att.variants[i]) end
  for _, cp in pairs(att.copies or {}) do one(cp) end
  for _, cp in pairs(att.fcopies or {}) do one(cp) end
end

local REFRESH = { PLAYER_TARGET_CHANGED = "target", PLAYER_FOCUS_CHANGED = "focus", UNIT_PET = "pet" }
local ev = CreateFrame("Frame")
Private.frames["ForeverEngine Events"] = ev
Engine.RegisterEvents(ev, { "PLAYER_TARGET_CHANGED", "PLAYER_FOCUS_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_ENTERING_WORLD",
                            "GROUP_ROSTER_UPDATE", "UNIT_FLAGS", "UNIT_CONNECTION", "PLAYER_ALIVE", "PLAYER_UNGHOST",
                            "PARTY_MEMBER_ENABLE", "PARTY_MEMBER_DISABLE", "UNIT_PHASE",
                            "SPELLS_CHANGED", "LEARNED_SPELL_IN_SKILL_LINE", "PLAYER_LEVEL_UP", "UI_SCALE_CHANGED",
                            "DISPLAY_SIZE_CHANGED", "ADDON_RESTRICTION_STATE_CHANGED",
                            "PLAYER_LEAVING_WORLD", "LOADING_SCREEN_ENABLED", "LOADING_SCREEN_DISABLED" })
Engine.RegisterEvents(ev, { "UNIT_PET", "UNIT_SPELLCAST_SENT" }, "player")
Engine.RegisterEvents(ev, { "UNIT_SPELLCAST_SUCCEEDED" }, "player", "pet")
Engine.RegisterEvents(ev, { "UNIT_AURA" }, "player", "target", "focus", "pet")
ev:SetScript("OnEvent", function(_, event, arg1, arg2, arg3)
  if event == "UNIT_SPELLCAST_SUCCEEDED" then                 -- (unit, the cast's id, spell id)
    Guard("sounds", Engine.CastDone, arg2, arg3)
    return
  end
  if event == "UNIT_SPELLCAST_SENT" then Engine.CastSent(arg2, arg3); return end     -- (unit, the target's name, the cast's id)
  if event == "PLAYER_LEAVING_WORLD" or event == "LOADING_SCREEN_ENABLED" then Guard("sounds", Engine.SoundsAway); return end
  if event == "LOADING_SCREEN_DISABLED" then Engine.SoundsBack(); return end
  if event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
    -- the engine's borders are sized from the scale at safe time (and the sorted rows styled once)
    if Dyn.Unstyle then pcall(Dyn.Unstyle) end
    ScheduleAll()
    return
  end
  if event == "UNIT_AURA" then
    LearnFromUnit(arg1)      -- plain data out of combat; a no-op while auras are secret
    if arg1 == "player" then Guard("sounds", Engine.WatchSounds) end
    return
  end
  if event == "PLAYER_REGEN_DISABLED" then
    Guard("sounds", Engine.TurnSounds, true)
    Guard("standby", Engine.RunStandby, true)   -- before the lockdown: the last moment for displays that first load in this fight
    return
  end
  if event == "ADDON_RESTRICTION_STATE_CHANGED" then
    -- fired before a restriction becomes active and after it has ended: sounds the game refused under it
    -- (Engine.SoundTaken), a frame later, once per frame; and who plays those of the displays on you, at once and then too
    Guard("sounds", Engine.TurnSounds)
    Guard("sounds", Engine.SoundsNow, arg1, arg2)
    if not Engine.soundRetryQueued then
      Engine.soundRetryQueued = true
      C_Timer.After(0, function() Engine.soundRetryQueued = nil; pcall(Engine.TurnSounds); pcall(Engine.RetrySounds) end)
    end
    return
  end
  if event == "UNIT_FLAGS" or event == "UNIT_CONNECTION" or event == "PARTY_MEMBER_ENABLE"
     or event == "PARTY_MEMBER_DISABLE" or event == "UNIT_PHASE" then
    -- a member died, came back, went offline or out of checking range (another zone or phase, too far):
    -- the copies of group triggers follow (one pass per frame); the containers of a member who comes back
    -- online or into range are refreshed (a death is a UNIT_AURA of its own)
    if arg1 == "player" or UNIT_OK[arg1 or ""] == "group" then
      if event == "UNIT_FLAGS" then Engine.QueueGate() else Engine.QueueRefresh() end
    end
    return
  end
  if event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
    Engine.QueueGate()       -- you released your spirit or came back to life: your own copy follows
    return
  end
  if event == "SPELLS_CHANGED" or event == "LEARNED_SPELL_IN_SKILL_LINE" or event == "PLAYER_LEVEL_UP" then
    QueueSpellbookRefresh()
    return
  end
  if event == "PLAYER_ENTERING_WORLD" then
    QueueSpellbookRefresh()                                      -- spellbook may not exist at Add time
    Guard("sounds", Engine.SoundsAway)                            -- (at login nothing has said so before)
    Engine.SoundsBack()
  end
  if event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_ENTERING_WORLD" then
    Guard("sounds", Engine.TurnSounds, event == "PLAYER_ENTERING_WORLD" and InCombatLockdown() or false)
    wipe(descDurations)      -- a new rank changes the description
    LearnFromAllUnits()      -- buffs that procced in combat and are still up become readable now
    Engine.Flush()
    Engine.RetrySounds()     -- sounds the game refused in the fight, or out of it
  end
  local unit = REFRESH[event]
  if unit then Guard("sounds", Engine.BackNow, unit); LearnFromUnit(unit) end
  local roster = event == "GROUP_ROSTER_UPDATE"
  if unit or roster or event == "PLAYER_ENTERING_WORLD" then pcall(Dyn.UpdateUnit, unit) end
  -- you are in a raid: displays on the whole raid make their raid copies now (in combat: as it ends, Flush), the ones not loaded in
  -- their turn
  local inRaid, later = (roster or event == "PLAYER_ENTERING_WORLD") and Engine.InRaid(), false
  for region, att in pairs(attachments) do
    -- Inbound secure delegate, PoC-verified in combat. The container refreshes itself only on
    -- UNIT_AURA/UNIT_FACTION/UNIT_FLAGS/PLAYER_REGEN_*; unit swaps are our job, for every container of
    -- the display (its looks of conditions on stacks or the time left have their own). On a roster change
    -- only the tokens that now stand for someone else; the copies are shown the next frame, those on unit
    -- frames placed then and once more the frame after (Engine.QueueRosterPlace).
    if att.active and (event == "PLAYER_ENTERING_WORLD" or (unit and Engine.Watches(att, unit))
                       or (roster and (Engine.Watches(att, "group") or att.copies))) then
      Engine.RefreshContainers(att, roster, unit)
      if att.copies then
        if att.copyLayout == "frame" then Engine.QueueRosterPlace() else Engine.QueueGate() end
      end
    end
    if inRaid and Engine.NeedsRaid(att) then
      if Engine.Later(region, att, "raid") then later = true else Schedule(region) end
    end
  end
  if later then Engine.PrepareStandby() end
  -- a group trigger's sounds follow the members it watches: registered again at once, also in combat (should the
  -- game refuse them in a fight, ApplySounds leaves soundSig nil for the retries above)
  if roster or event == "PLAYER_ENTERING_WORLD" then Engine.RosterSounds() end
end)


-- the whole file ran (ForeverCheck tells a chunk that stopped half way, e.g. on a game build without an event)
Engine.loaded = true
