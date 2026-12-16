-- ForeverEngineAuraOptions.lua - WoW: Forever. Options-side companion of ForeverEngineAura.lua.
-- Wraps the region options and the Aura trigger options from inside the registerRegions closure,
-- which the options addon runs once it has a Private (the few edits to upstream option files are
-- hunks in tools/engine_hunks.py).
-- Brand-free: works in the upstream tree and after the rename step.
local AddonName, OptionsPrivate = ...
local CoreName = AddonName:gsub("Options$", "")
local WA = _G[CoreName]
if not WA or not WA.IsLibsOK or not WA.IsLibsOK() then return end
local L = WA.L

-- L may be a plain table without a metatable in this fork; never let a missing key blow up.
local function T(s) return (L and L[s]) or s end

OptionsPrivate.registerRegions = OptionsPrivate.registerRegions or {}
table.insert(OptionsPrivate.registerRegions, function()
  local Private = OptionsPrivate.Private
  local Engine = Private and Private.ForeverEngine
  if not Engine then return end

  -- Power gates (ForeverGate.lua): hide while full or at / below a threshold (Icons, Progress Bars,
  -- Progress Textures, Textures, Texts) and colour below a threshold (Icons and Progress Bars), engine-driven
  -- or not. The values are secret on Forever; Blizzard evaluates them for us.
  local POWER_UNITS = { player = T("Player"), target = T("Target"), focus = T("Focus"), pet = T("Pet") }
  local POWER_TYPES = { [0] = T("Mana"), [1] = T("Rage"), [3] = T("Energy"), [2] = T("Focus") }
  local function AddPowerOptions(group, data, base)
    local function redo()
      WA.Add(data)
      if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
    end
    local function any() return data.foreverPowerHide or data.foreverPowerColor end
    group.foreverPowerHeader = { type = "header", order = base, name = T("Power (WoW: Forever)") }
    group.foreverPowerNote = {
      type = "description", order = base + 0.01, width = WA.doubleWidth, fontSize = "medium",
      name = T("Resource values are secret to addons on Forever (your mana even out of combat). These options let the game compare them for you, so they also work in combat."),
    }
    group.foreverPowerHide = {
      type = "toggle", order = base + 0.02, width = WA.normalWidth,
      name = T("Hide by the resource"),
      desc = T("Hides the display while the chosen resource is full, or at / above a threshold, or below it (choose below). For example a 'LOW MANA' text hidden at or above 20%."),
      get = function() return data.foreverPowerHide == true end,
      set = function(_, v) data.foreverPowerHide = v and true or false; redo() end,
    }
    group.foreverPowerHideMode = {
      type = "select", order = base + 0.021, width = WA.normalWidth,
      name = T("Hide"),
      values = { full = T("While full"), above = T("At or above the threshold"), below = T("Below the threshold") },
      get = function() return data.foreverPowerHideMode or "full" end,
      set = function(_, v) data.foreverPowerHideMode, data.foreverPowerHideStrict = v, nil; redo() end,
      hidden = function() return not data.foreverPowerHide end,
    }
    group.foreverPowerHideAt = {
      type = "range", order = base + 0.022, width = WA.normalWidth,
      name = T("Hide threshold (%)"), min = 1, max = 99, step = 1,
      get = function() return tonumber(data.foreverPowerHideAt) or 20 end,
      set = function(_, v) data.foreverPowerHideAt, data.foreverPowerHideStrict = v, nil; WA.Add(data) end,
      hidden = function() return not data.foreverPowerHide or (data.foreverPowerHideMode or "full") == "full" end,
    }
    group.foreverPowerColor = {
      type = "toggle", order = base + 0.03, width = WA.normalWidth,
      name = T("Colour below a threshold"),
      desc = T("Colours the icon or the bar with the low colour while the resource is below the threshold. Applies to the display's own icon or bar texture (not to an engine-drawn aura icon, and not to a gradient bar)."),
      get = function() return data.foreverPowerColor == true end,
      set = function(_, v) data.foreverPowerColor = v and true or false; redo() end,
      hidden = function() return data.regionType ~= "icon" and data.regionType ~= "aurabar" end,
    }
    group.foreverPowerUnit = {
      type = "select", order = base + 0.04, width = WA.normalWidth,
      name = T("Unit"), values = POWER_UNITS,
      get = function() return data.foreverPowerUnit or "player" end,
      set = function(_, v) data.foreverPowerUnit = v; WA.Add(data) end,
      hidden = function() return not any() end,
    }
    group.foreverPowerType = {
      type = "select", order = base + 0.05, width = WA.normalWidth,
      name = T("Resource"), values = POWER_TYPES,
      get = function() return tonumber(data.foreverPowerType) or 0 end,
      set = function(_, v) data.foreverPowerType = tonumber(v) or 0; WA.Add(data) end,
      hidden = function() return not any() end,
    }
    group.foreverPowerThreshold = {
      type = "range", order = base + 0.06, width = WA.normalWidth,
      name = T("Threshold (%)"), min = 1, max = 99, step = 1,
      get = function() return tonumber(data.foreverPowerThreshold) or 30 end,
      set = function(_, v) data.foreverPowerThreshold = v; WA.Add(data) end,
      hidden = function() return not data.foreverPowerColor end,
    }
    group.foreverPowerLowColor = {
      type = "color", order = base + 0.07, width = WA.normalWidth, hasAlpha = true,
      name = T("Low colour"),
      get = function()
        local c = data.foreverPowerLowColor or { 1, 0.25, 0.25, 1 }
        return c[1], c[2], c[3], c[4]
      end,
      set = function(_, r, g, b, a) data.foreverPowerLowColor = { r, g, b, a }; WA.Add(data) end,
      hidden = function() return not data.foreverPowerColor end,
    }
  end

  -- Engine section (status, opt-out, range gate) for Icons, Progress Bars, Progress Textures, Textures, Texts.
  local function AddEngineOptions(group, data)
    group.foreverEngineHeader = {
      type = "header", order = 100.1,
      name = T("Engine-driven aura (WoW: Forever)"),
    }
    group.foreverEngineStatus = {
      type = "description", order = 100.2, width = WA.doubleWidth, fontSize = "medium",
      name = function() return (Engine.Explain(data)) end,
    }
    group.foreverEngine = {
      type = "toggle", order = 100.3, width = WA.doubleWidth,
      name = T("Let the game engine draw this aura"),
      desc = T("Aura triggers (spell names or Exact Spell IDs) on Player, Target, Focus, Pet or a Specific Unit (party1 to party4, raid1 to raid40), Buff or Debuff (not Both). One Missing trigger plus a Found trigger with Stack Count through 'Any Triggers' (Required for Activation) draws an icon shown while the aura is missing or its stacks match (e.g. Sunder Armor below 5). Several Aura triggers with 'All Triggers' (Required for Activation): drawn from the one 'Dynamic Information' names, else the first, as if it were the only one, and shown only while the auras of the others are there (Found) or missing (Missing), each on its own unit. On Party (you and party1 to party4: in a raid your own group of it), Smart Group (in a raid the whole raid; its Auto-Clone in a growing Dynamic Group your party) or Raid (the whole raid, nobody outside one): Unit Count '> 0' or '< 100%', or Auto-Clone (Show All Matches) per member who has it or, with Combine Matches Per Unit and Show Matches for 'Unaffected', who lacks it, or for 'All', every member with the aura or without it (Icons, Textures and Stop Motions in a Dynamic Group; its 'Aura(s) Found' conditions may change colour and desaturation, and alpha when the group groups by unit frame); conditions on stacks or the time left are not drawn there. Icons: Show On Found / Missing / Always, Found with 'Remaining Time', or one Missing trigger plus Found + 'Remaining Time' triggers through 'Any Triggers' (Required for Activation). Progress Bars and Progress Textures: Show On Found (circular textures too, whole or part circles). Textures: Show On Found or Missing. Stop Motions: Show On Found or Missing, Loop or Bounce. Models: Show On Found or Missing (a model file or display ID). Texts: plain text (Found or Missing; %n and %i of a single tracked spell), or text with the time left / total (%p, %t), the stacks (%s), time and stacks together ('%p (%s)': two texts of the game side by side, also as a sub-text of icons, bars and textures) or the name (%n) (Found). A Found trigger may also use 'Stack Count' (not !=), and Conditions on its Stacks may change colours, glow, texts and alpha, on a display with one Aura trigger (with 'All Triggers': on the one it is drawn from). Conditions on Remaining Duration (one time per display) may change the same, not together with Stack Count; in a Dynamic Group sorted by the time left, the first child's change every icon's colour and glow on its own. Other triggers may sit next to them. Start animations (Show On Found) and Finish animations (Show On Missing) of Icons, Textures and plain Texts are played by the game when the aura is put on, also in combat (auras with a duration only; not on a display shown from 2 or more stacks); in a Dynamic Group sorted by the time left, Icons play the Start all children share on every frame (not with 'Remaining Duration' conditions or a time-and-stacks text, so far); Main animations stay WeakAuras' own (not seen in a sorted row). Found Icons and Progress Bars draw their border with the aura, also packed or sorted in a Dynamic Group, and Missing Icons with the icon. The status line above says what applies. Off = the classic scanner, which is blind while auras are secret (combat)."),
      get = function() return data.foreverEngine ~= false end,
      -- A full (non-simple) re-add so BuffTrigger.Add re-classifies the trigger; the plain
      -- framework setter would only re-run the region modify and leave the trigger side stale.
      set = function(_, v)
        data.foreverEngine = v and true or false
        WA.Add(data)
        if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
      end,
      hidden = function() return Engine.HasNoAuraTrigger and Engine.HasNoAuraTrigger(data) end,
    }
    local function gateHidden(needToggle)
      if data.foreverEngine == false then return true end
      if Engine.HasNoAuraTrigger and Engine.HasNoAuraTrigger(data) then return true end
      if needToggle and data.foreverEngineRange ~= true then return true end
      local plan = Engine.Classify(data)
      return not plan or plan.unit == "player"
    end
    group.foreverEngineRange = {
      type = "toggle", order = 100.4, width = WA.doubleWidth,
      name = T("Only while the spell is in range of the unit"),
      desc = T("Hides the display unless the trigger's spell can reach the unit right now (C_Spell.IsSpellInRange: the spell's own minimum and maximum range, sampled 5x per second, also in combat). Hidden while there is no valid unit. The display's own alpha, conditions and animations still apply on top. The spell must be one you know that has a range; the status line above says when it is not."),
      get = function() return data.foreverEngineRange == true end,
      set = function(_, v)
        data.foreverEngineRange = v and true or false
        WA.Add(data)
        if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
      end,
      hidden = function() return gateHidden(false) end,
    }
    group.foreverEngineRangeSpell = {
      type = "input", order = 100.5, width = WA.doubleWidth,
      name = T("Range check spell (blank = the trigger's spell)"),
      desc = T("Name or id of the spell whose range is checked, for example Auto Shot for a hunter's 8-35 yd window. Blank uses the name of the lowest tracked spell id, i.e. the rank you know."),
      get = function() return data.foreverEngineRangeSpell or "" end,
      set = function(_, v)
        data.foreverEngineRangeSpell = strtrim(v or "")
        WA.Add(data)
        if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
      end,
      hidden = function() return gateHidden(true) end,
    }
    group.foreverEngineSelfDebuff = {
      type = "toggle", order = 100.55, width = WA.doubleWidth,
      name = T("Match debuffs on you by their properties (approximation)"),
      desc = T("Blizzard does not let addons pick debuffs on yourself by spell while auras are secret (in combat). With this on, EverAuras learns the debuff's fingerprint the first time it lands on you out of combat (its duration, dispel type and the flags Blizzard lets addons filter on) and the engine shows a debuff on you that matches all of it, e.g. Weakened Soul for a priest. 'Own Only' decides whether only debuffs you put on yourself count. A different debuff with exactly the same fingerprint would count too."),
      get = function() return data.foreverEngineSelfDebuff == true end,
      set = function(_, v)
        data.foreverEngineSelfDebuff = v and true or false
        WA.Add(data)
        if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
      end,
      hidden = function()
        if data.foreverEngine == false then return true end
        return not (Engine.TracksSelfDebuff and Engine.TracksSelfDebuff(data))
      end,
    }
    group.foreverEngineSelfDebuffMax = {
      type = "input", order = 100.56, width = WA.doubleWidth,
      name = function()
        local learned = Engine.LearnedSelfDebuffDuration and Engine.LearnedSelfDebuffDuration(data)
        if learned then return T("Longest duration in seconds (blank = the debuff's own: %s s)"):format(tostring(learned)) end
        return T("Longest duration in seconds (blank = the debuff's own, learned when it lands on you)")
      end,
      desc = T("Debuffs on you that last longer than this are ignored. Blank: EverAuras uses the debuff's own duration (e.g. 15 s for Weakened Soul), learned with its fingerprint the first time it lands on you out of combat."),
      get = function() return data.foreverEngineSelfDebuffMax or "" end,
      set = function(_, v)
        data.foreverEngineSelfDebuffMax = strtrim(v or "")
        WA.Add(data)
        if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
      end,
      hidden = function()
        if data.foreverEngine == false or data.foreverEngineSelfDebuff ~= true then return true end
        return not (Engine.TracksSelfDebuff and Engine.TracksSelfDebuff(data))
      end,
    }
    group.foreverEngineGlowPart = {
      type = "select", order = 100.6, width = WA.doubleWidth,
      name = T("Glow"),
      desc = function()
        local plan = Engine.Classify and Engine.Classify(data)
        if plan and plan.missingPart then
          return T("This display shows your icon while the aura is missing and the live aura while its stacks match. Choose where the glow is drawn.")
        end
        return T("This display shows its icon both while the aura is missing and while it runs out. Choose where the glow is drawn: while the aura is missing it is WeakAuras' own glow type, animated; while it runs out it is a static glow that follows the icon.")
      end,
      values = function()
        local plan = Engine.Classify and Engine.Classify(data)
        return { both = T("Both"), missing = T("Only while it is missing"),
                 remaining = (plan and plan.missingPart) and T("Only on the live aura (its stacks match)") or T("Only while it runs out") }
      end,
      sorting = { "both", "remaining", "missing" },
      get = function() return data.foreverEngineGlowPart or "both" end,
      set = function(_, v)
        data.foreverEngineGlowPart = v
        WA.Add(data)
        if WA.ClearAndUpdateOptions then WA.ClearAndUpdateOptions(data.id) end
      end,
      hidden = function()
        if data.foreverEngine == false then return true end
        return not (Engine.HasGlowPartChoice and Engine.HasGlowPartChoice(data))
      end,
    }
  end

  local barOptions = Private.regionOptions and Private.regionOptions.aurabar
  if barOptions and barOptions.create and not barOptions.foreverPowerWrapped then
    barOptions.foreverPowerWrapped = true
    local origBarCreate = barOptions.create
    barOptions.create = function(id, data)
      local options = origBarCreate(id, data)
      local group = type(options) == "table" and options.aurabar
      if type(group) == "table" then
        AddEngineOptions(group, data)
        AddPowerOptions(group, data, 101)
      end
      return options
    end
  end

  for _, rt in ipairs({ "progresstexture", "texture", "text", "stopmotion", "model" }) do
    local texOptions = Private.regionOptions and Private.regionOptions[rt]
    if texOptions and texOptions.create and not texOptions.foreverEngineWrapped then
      texOptions.foreverEngineWrapped = true
      local origTexCreate = texOptions.create
      texOptions.create = function(id, data)
        local options = origTexCreate(id, data)
        local group = type(options) == "table" and options[rt]
        if type(group) == "table" then
          AddEngineOptions(group, data)
          if rt == "progresstexture" or rt == "texture" or rt == "text" then AddPowerOptions(group, data, 101) end
        end
        return options
      end
    end
  end

  -- Icon region options: a status line, a per-display opt-out and the range gate. Entries without
  -- 'set' get the framework setter, exactly like 'cooldown' in RegionOptions/Icon.lua.
  local iconOptions = Private.regionOptions and Private.regionOptions.icon
  if iconOptions and iconOptions.create and not iconOptions.foreverEngineWrapped then
    iconOptions.foreverEngineWrapped = true
    local origCreate = iconOptions.create
    iconOptions.create = function(id, data)
      local options = origCreate(id, data)
      -- create() returns option GROUPS ({ icon = {...__order=1...}, position = ..., progressOptions = ... });
      -- entries must live inside a group, or CommonOptions' flattener trips on a missing __order.
      local group = type(options) == "table" and options.icon
      if type(group) == "table" then
        AddEngineOptions(group, data)
        AddPowerOptions(group, data, 101)
      end
      return options
    end
  end

  -- Aura trigger options: our status line right under upstream's "Secret values" heading (order 11.16).
  -- Upstream's "This trigger cannot track secret auras" (11.17) is hidden while the engine draws the display.
  local origAura2 = Private.triggerTypesOptions and Private.triggerTypesOptions.aura2
  if origAura2 and not Private.triggerTypesOptions.foreverEngineWrapped then
    Private.triggerTypesOptions.foreverEngineWrapped = true
    Private.triggerTypesOptions.aura2 = function(data, triggernum, ...)
      local options = origAura2(data, triggernum, ...)
      local auraOptions = type(options) == "table" and options["trigger." .. triggernum .. ".aura_options"]
      if auraOptions then
        auraOptions.foreverEngineNotice = {
          type = "description", width = WA.doubleWidth, order = 11.165, fontSize = "medium",
          name = function() return (Engine.Explain(data)) end,
        }
        local warning = auraOptions.restrictions12_1Warning
        if type(warning) == "table" and warning.hidden == nil then
          warning.hidden = function()
            if data.foreverEngine == false then return false end
            local ok, plan = pcall(Engine.Classify, data)
            return (ok and plan) and true or false
          end
        end
      end
      return options
    end
  end

  -- The Actions tab: what On Show and On Hide do on a display the game draws, or in a fight on one it does not draw
  -- (Engine.ActionsTab), right under the headings 'On Show' (order 0.5) and 'On Hide' (20.5), so also before an action is set.
  -- With several displays selected, or a group, the tab shows and changes the options of all of them at once: the note stands
  -- there only when it is the same for every one. The options look GetActionOptions up each time they build the tab.
  local origActions = OptionsPrivate.GetActionOptions
  if origActions and not OptionsPrivate.foreverActionsWrapped then
    OptionsPrivate.foreverActionsWrapped = true
    local function Note(data, when)
      if not data.controlledChildren then return Engine.ActionsTab(data, when) end
      local same
      for child in Private.TraverseLeafs(data) do
        local note = Engine.ActionsTab(child, when)
        if not note or (same and note ~= same) then return nil end
        same = note
      end
      return same
    end
    function OptionsPrivate.GetActionOptions(data, ...)
      local action = origActions(data, ...)
      local args = type(action) == "table" and action.args
      for when, order in pairs(type(args) == "table" and { start = 0.55, finish = 20.55 } or {}) do
        args[when .. "_foreverEngineNote"] = {
          type = "description", order = order, width = WA.doubleWidth, fontSize = "medium",
          name = function() return Note(data, when) or "" end,
          hidden = function() return Note(data, when) == nil end,
        }
      end
      return action
    end
  end
end)
