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
      name = T("The game keeps resources such as mana, rage and energy secret from addons, also out of combat. With these options the game compares them itself, so they work in combat too. So do the filters of a Power trigger, and conditions on it."),
    }
    group.foreverPowerHide = {
      type = "toggle", order = base + 0.02, width = WA.normalWidth,
      name = T("Hide by the resource"),
      desc = function()
        return T("Hides the display while the chosen resource is full, or at / above a threshold, or below it (choose below). For example a 'LOW MANA' text hidden at or above 20%.")
          .. (Engine.HasTooltip(data) and "\n\n" .. T("Its tooltip comes up under the mouse also while the resource hides it.") or "")
      end,
      get = function() return data.foreverPowerHide == true end,
      set = function(_, v) data.foreverPowerHide, data.foreverPowerVer = v and true or false, 1; redo() end,       -- (Ver: ForeverImport.lua, SettlePowerHide)
    }
    group.foreverPowerHideMode = {
      type = "select", order = base + 0.021, width = WA.normalWidth,
      name = T("Hide"),
      values = { full = T("While full"), above = T("At or above the threshold"), below = T("Below the threshold") },
      get = function() return data.foreverPowerHideMode or "full" end,
      set = function(_, v) data.foreverPowerHideMode, data.foreverPowerHideStrict, data.foreverPowerVer = v, nil, 1; redo() end,
      hidden = function() return not data.foreverPowerHide end,
    }
    group.foreverPowerHideAt = {
      type = "range", order = base + 0.022, width = WA.normalWidth,
      name = T("Hide threshold (%)"), min = 1, max = 99, step = 1,
      get = function() return tonumber(data.foreverPowerHideAt) or 20 end,
      set = function(_, v) data.foreverPowerHideAt, data.foreverPowerHideStrict, data.foreverPowerVer = v, nil, 1; WA.Add(data) end,
      hidden = function() return not data.foreverPowerHide or (data.foreverPowerHideMode or "full") == "full" end,
    }
    group.foreverPowerColor = {
      type = "toggle", order = base + 0.03, width = WA.normalWidth,
      name = T("Colour below a threshold"),
      desc = function()
        local s = T("Colours the display's own icon or bar with the low colour while the resource is below the threshold (not a bar with a gradient).")
        local plan = Engine.Classify(data)
        if not plan then return s end
        return s .. "\n\n" .. (plan.mode == "always"
          and T("Here it colours only your icon while the aura is absent: the game draws the live one.")
          or T("Here it does nothing: the game draws this display's aura, and the display's own icon or bar is hidden."))
      end,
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

  -- Engine section (status, opt-out, range gate) for Icons, Progress Bars, Progress Textures, Textures, Texts. An Empty Base Region has the status alone.
  local function AddStatus(group, data)
    group.foreverEngineHeader = {
      type = "header", order = 100.1,
      name = T("Engine-driven aura (WoW: Forever)"),
    }
    group.foreverEngineStatus = {
      type = "description", order = 100.2, width = WA.doubleWidth, fontSize = "medium",
      name = function() return (Engine.Explain(data)) end,
    }
  end
  local function AddEngineOptions(group, data)
    AddStatus(group, data)
    group.foreverEngine = {
      type = "toggle", order = 100.3, width = WA.doubleWidth,
      name = T("Let the game engine draw this aura"),
      desc = T("On: the game itself draws this display's aura, so it also works in combat, where addons cannot see most auras. EverAuras hands the display over whenever the game can draw it. The line above says whether it does, what is left out, and if not, why.\n\nOff: WeakAuras looks for the aura itself. That works out of combat only, apart from a few auras the game never hides.\n\nLeave it on, unless the line above names something you would rather keep. What the game can and cannot draw is listed in the README on github.com/Hackblarvest/EverAuras."),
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
      desc = T("Hides the display unless the trigger's spell can reach the unit right now, in combat too: by the spell's own minimum and maximum range. The spell must be one you know that has a range; the line above says when it is not."),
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
      desc = T("Name or ID of the spell whose range is checked, for example Auto Shot for a hunter's 8 to 35 yards. Blank: the spell the trigger tracks."),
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
      desc = T("The game does not let addons pick a debuff on you by its spell, in combat or out. With this on, EverAuras learns what the debuff looks like the first time it lands on you out of combat (its duration, dispel type and the flags the game lets addons filter on), and the game shows a debuff on you that fits all of it, e.g. Weakened Soul for a priest. Another debuff that fits counts too, also out of combat. 'Own Only' decides whether only debuffs you put on yourself count.\n\nWith it off, WeakAuras tracks the debuff by its spell, but out of combat only."),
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
      desc = T("Debuffs on you that last longer than this are ignored. Blank: the debuff's own duration (e.g. 15 s for Weakened Soul), which EverAuras learns the first time it lands on you out of combat."),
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
        return T("This display shows its icon both while the aura is missing and while it runs out. Choose where the glow is drawn: while the aura is missing it is WeakAuras' own glow, animated; while it runs out it is animated too once EverAuras knows the aura's full duration, and static until then.")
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

  for _, rt in ipairs({ "progresstexture", "texture", "text", "stopmotion", "model", "empty" }) do
    local texOptions = Private.regionOptions and Private.regionOptions[rt]
    if texOptions and texOptions.create and not texOptions.foreverEngineWrapped then
      texOptions.foreverEngineWrapped = true
      local origTexCreate = texOptions.create
      texOptions.create = function(id, data)
        local options = origTexCreate(id, data)
        local group = type(options) == "table" and options[rt]
        if type(group) == "table" then
          (rt == "empty" and AddStatus or AddEngineOptions)(group, data)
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

  -- The same text (Engine.Explain) for a group, or for several displays selected: WeakAuras strings the names of one option together where
  -- the displays differ, and the status text is such a name, so in a big pack dozens of them would stand there without a word on whose they
  -- are. Where they differ one sentence says what to do instead. WeakAuras keeps the names until something changes (commonOptionsCache).
  local function OneStatus(options, data, ending, shows)
    if not (type(data) == "table" and data.controlledChildren and type(options) == "table" and type(options.args) == "table") then return options end
    local function Read(of)
      local same
      for child in Private.TraverseLeafs(data) do
        if shows(child, of) then
          local text = Engine.Explain(child)
          if same and text ~= same then
            return T("These displays differ: pick one of them to read what the game draws of it and what works in combat. The yellow triangles in the list mark the ones that are blind in combat; /ea blind lists them.")
          end
          same = text
        end
      end
      return same or ""
    end
    for key, option in pairs(options.args) do
      local of = type(key) == "string" and key:sub(-#ending) == ending and key:sub(1, -#ending - 1)
      if of and type(option) == "table" then
        option.name = function(info)
          local cache = type(info) == "table" and OptionsPrivate.commonOptionsCache
          local text = cache and cache:GetNameAll(info)
          if text == nil then
            text = Read(of)
            if cache then cache:SetNameAll(info, text) end
          end
          return text
        end
        option.desc = nil
      end
    end
    return options
  end
  -- the Display tab (a status for each type of display, "icon.foreverEngineStatus") and the Aura triggers on the Trigger tab
  -- ("trigger.2.aura_options.foreverEngineNotice")
  local origDisplay, origTriggers = OptionsPrivate.GetDisplayOptions, OptionsPrivate.GetTriggerOptions
  if origDisplay and origTriggers and not OptionsPrivate.foreverStatusWrapped then
    OptionsPrivate.foreverStatusWrapped = true
    function OptionsPrivate.GetDisplayOptions(data, ...)
      return OneStatus(origDisplay(data, ...), data, ".foreverEngineStatus", function(child, of) return child.regionType == of end)
    end
    function OptionsPrivate.GetTriggerOptions(data, ...)
      return OneStatus(origTriggers(data, ...), data, ".aura_options.foreverEngineNotice", function(child, of)
        local tr = type(child.triggers) == "table" and child.triggers[tonumber(of:match("^trigger%.(%d+)$"))]
        return type(tr) == "table" and type(tr.trigger) == "table" and tr.trigger.type == "aura2"
      end)
    end
  end

  -- The Information tab lists a display's warnings, our mark among them. WeakAuras reads them once, as it builds the tab, and keeps the
  -- tab until the display is changed: a warning that comes later would not be there, although a click on its icon in the list leads here.
  -- So both lines ask for them each time they are drawn. (Right above 'Compatibility Options', where WeakAuras has them.)
  local origInformation = OptionsPrivate.GetInformationOptions
  if origInformation and not OptionsPrivate.foreverInformationWrapped then
    OptionsPrivate.foreverInformationWrapped = true
    function OptionsPrivate.GetInformationOptions(data, ...)
      local info = origInformation(data, ...)
      local args = type(info) == "table" and info.args
      local below = type(args) == "table" and type(args.compabilityTitle) == "table" and args.compabilityTitle.order
      if not below or data.controlledChildren or not data.uid then return info end
      local asked, title, text
      local function Warnings()
        local now = GetTime()
        if asked ~= now then                                   -- (asked for several times as the tab is drawn)
          asked = now
          -- a display the list has not come to yet, as after a click in chat that opened the options
          if Engine.redraw and Engine.LookForList then Engine.LookForList(data) end
          local _
          _, title, text = Private.AuraWarnings.FormatWarnings(data.uid)
        end
        return title, text
      end
      local function none() local a, b = Warnings(); return not (a and b) end
      args.warningTitle = { type = "header", order = below - 0.2, width = WA.doubleWidth, hidden = none, name = function() return (Warnings()) or "" end }
      args.warnings = { type = "description", order = below - 0.1, width = WA.doubleWidth, fontSize = "medium", hidden = none,
                        name = function() return select(2, Warnings()) or "" end }
      return info
    end
  end

  -- The marks in the list: which displays are blind in combat (the yellow triangle). The engine marks the displays it works on by itself,
  -- but one on standby since the login has no frame yet, and one without an Aura trigger or an Empty Base Region is not the engine's at
  -- all. So while the options are open, every display this character can use is looked at (Engine.LookForList): all of them once as the
  -- options open, a few per frame, and later the ones that changed, with the other children of their Dynamic Group, whose places and
  -- texts go by each other. Nothing waits or runs while the options are closed or a fight runs (the options close as one starts).
  -- The rows of displays with a new mark are drawn from here too, whoever gave it (Engine.redraw): together, as the row of a group asks
  -- every display in it.
  if Engine.LookForList then
    local MS, MOST = 4, 40                  -- of looking per frame: milliseconds, displays
    local CALM, LATEST = 0.3, 2             -- what changed is looked at once nothing has changed for so many seconds (a display that is
                                            -- dragged around changes every frame), at the latest so many after the first change
    local DRAW = 0.25                       -- seconds between two times the rows are drawn anew, while there is more to look at
    local opening, waits = 0, false         -- which opening of the options this is; whether the next step is on its way
    local looked, could = {}, {}            -- uid -> looked at since it last changed; uid -> could load when last asked
    local queue, at, rows = {}, 0, {}       -- the displays to look at, how far it is with them; uids whose rows wait to be drawn
    local changed, due, drawn = 0, 0, 0     -- when: the first change not looked at yet, the look at it, the last drawing
    local function Now() return debugprofilestop and debugprofilestop() or 0 end

    local function Changed(data)
      if data.uid then looked[data.uid] = nil end
      local group = data.controlledChildren and data or data.parent and WA.GetData(data.parent)
      if group and group.regionType == "dynamicgroup" then
        for _, id in ipairs(group.controlledChildren or {}) do
          local child = WA.GetData(id)
          if child and child.uid then looked[child.uid] = nil end
        end
      end
    end

    -- what is left to look at
    local function Collect()
      local displays, sv = {}, _G[CoreName .. "Saved"]
      for id, data in pairs(sv and sv.displays or {}) do
        if type(data) == "table" and data.uid and not data.controlledChildren then
          displays[#displays + 1] = data
          local can = Engine.CanLoad(id)
          if can ~= could[data.uid] then
            if could[data.uid] ~= nil then Changed(data) end
            could[data.uid] = can
          end
        end
      end
      queue, at = {}, 0
      for _, data in ipairs(displays) do
        if could[data.uid] and not looked[data.uid] then queue[#queue + 1] = data end
      end
    end

    -- the rows of the displays with another mark now and of the groups they are in, where the list shows them
    local function Draw()
      drawn = GetTime()
      local model = OptionsPrivate.auraListModel
      for uid in pairs(rows) do
        local entry = model and model.byUID[uid]
        if entry then entry:UpdateWarning() end
      end
      wipe(rows)
    end

    local told = false
    local function Look(data)
      if WA.GetData(data.id) ~= data then return end      -- deleted or replaced meanwhile (the new one is still to be looked at)
      looked[data.uid] = true
      local ok, err = pcall(Engine.LookForList, data)
      if not ok and not told then told = true; geterrorhandler()(err) end           -- (one it stumbles over costs the others nothing)
    end

    local Step
    local function Wait(seconds)
      if waits then return end
      waits = true
      local this = opening
      C_Timer.After(seconds, function()
        if this ~= opening then return end                -- the options were closed since
        waits = false
        Step()
      end)
    end
    Step = function()
      if not WA.IsOptionsOpen() or InCombatLockdown() then return end
      if WA.IsImporting() then return Wait(CALM) end      -- its displays get their groups and names one by one
      if next(rows) and (at >= #queue or GetTime() - drawn > DRAW) then      -- (in a frame of its own: a big group's row takes time)
        Draw()
        return Wait(0)
      end
      if at >= #queue then
        if due > GetTime() then return Wait(due - GetTime()) end
        Collect()
        if #queue == 0 then return end
      end
      local start, n = Now(), 0
      repeat
        at, n = at + 1, n + 1
        Look(queue[at])
      until at >= #queue or n >= MOST or Now() - start > MS
      Wait(0)
    end

    local function Forget()
      opening, waits = opening + 1, false
      looked, could, rows, queue, at, changed, due, drawn = {}, {}, {}, {}, 0, 0, 0, 0
    end
    local function Redraw(uid)
      local up, n = Private.GetDataByUID(uid), 0
      while up and up.uid and n < 50 do
        rows[up.uid] = true
        up, n = up.parent and WA.GetData(up.parent), n + 1
      end
      Wait(0)
    end
    -- WeakAuras pauses as the options open (the window shows a moment later) and resumes as they close
    local pause, resume = Private.Pause, Private.Resume
    function Private.Pause(...)
      Forget()
      Engine.redraw = Redraw
      pause(...)
      for uid in pairs(Engine.unread) do rows[uid], Engine.unread[uid] = true, nil end   -- rows WeakAuras drew while they were closed
      Wait(0)
    end
    function Private.Resume(...)
      Forget()
      Engine.redraw = nil
      Engine.ForgetLooks()
      return resume(...)
    end
    local function Again(_, _, _, data)
      if not WA.IsOptionsOpen() then return end
      local now = GetTime()
      if due < now then changed = now end
      due = math.min(now + CALM, changed + LATEST)
      if type(data) == "table" then Changed(data) end
      Wait(CALM)
    end
    Private.callbacks:RegisterCallback("Add", Again)
    Private.callbacks:RegisterCallback("ForeverSecretCode", Again)         -- its custom code has just stopped on a secret value
    Private.callbacks:RegisterCallback("ScanForLoads", function()
      if WA.IsOptionsOpen() then Wait(0) end
    end)
  end
end)
