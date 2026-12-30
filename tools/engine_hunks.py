"""Single source of truth for the ForeverEngineAura integration hunks.

Written with UPSTREAM names (M33kAuras) because forever_patches.py runs before the rename.
apply_engine_to_installed.py maps them to the installed (EverAuras) names.
"""

# (anchor, replacement) pairs for BuffTrigger2.lua. Every anchor must be unique in the file.
BUFFTRIGGER2_HUNKS = [
    # missing-is-unknowable chat notice: name the reason the engine is not driving this display
    # (applies after forever_patches.patch_missing_is_unknowable, which adds the notice)
    ("        M33kAuras.prettyPrint((\"\\\"%s\\\": the client keeps this aura secret during combat, so \\\"Aura(s) Missing\\\" cannot be answered. Hiding it instead of reporting a match that may be false.\"):format(tostring(id)))\n",
     "        -- Forever: say WHY this display is not engine-driven (the engine would answer it in combat)\n        local why = \"\"\n        local Engine = Private.ForeverEngine\n        local data = Engine and Engine.Classify and M33kAuras.GetData(id)\n        if data then\n          local ok, plan, reasons = pcall(Engine.Classify, data)\n          if ok and not plan and type(reasons) == \"table\" and #reasons > 0 then\n            why = \" Not engine-driven because: \" .. table.concat(reasons, \"; \") .. \".\"\n          end\n        end\n        M33kAuras.prettyPrint((\"\\\"%s\\\": the client keeps this aura secret during combat, so \\\"Aura(s) Missing\\\" cannot be answered. Hiding it instead of reporting a match that may be false.%s /ea blind lists every display like this.\"):format(tostring(id), why))\n"),
    # P1 BuffTrigger.Add: let the engine classify and mark the record before it is stored
    ("      triggerInfos[id] = triggerInfos[id] or {}\n      triggerInfos[id][triggernum] = triggerInformation",
     "      if Private.ForeverEngine then\n"
     "        -- Forever: single-unit exact-spell-id Icon triggers are drawn by Blizzard_AuraContainer\n"
     "        Private.ForeverEngine.PrepareTriggerInfo(triggerInformation, trigger, data)\n"
     "      end\n"
     "      triggerInfos[id] = triggerInfos[id] or {}\n      triggerInfos[id][triggernum] = triggerInformation"),
    # P2 LoadAura single-unit branch: no scan funcs; unitExistScanFunc + matchDataChanged kick still run
    ("  else\n    if triggerInfo.debuffType == \"BOTH\" then\n      AddScanFuncs(triggerInfo, \"HELPFUL\", triggerInfo.unit, scanFuncName, scanFuncSpellId, scanFuncGeneral)",
     "  elseif triggerInfo.engineDelegated then\n"
     "    -- Forever: the aura engine renders this trigger; never ask the client about the aura.\n"
     "    unitsToCheck[triggerInfo.unit] = true\n"
     "  else\n    if triggerInfo.debuffType == \"BOTH\" then\n      AddScanFuncs(triggerInfo, \"HELPFUL\", triggerInfo.unit, scanFuncName, scanFuncSpellId, scanFuncGeneral)"),
    # P3 UpdateTriggerState: constant state whose only variable is unit existence
    ("local function UpdateTriggerState(time, id, triggernum)\n"
     "  local triggerStates = M33kAuras.GetTriggerStateForTrigger(id, triggernum)\n"
     "  local triggerInfo = triggerInfos[id][triggernum]\n",
     "-- Forever: an engine-delegated trigger publishes one constant state. Its only variable is\n"
     "-- unit existence (plain-readable); whether the aura is present is the engine's business.\n"
     "local function UpdateDelegatedState(time, triggerInfo, triggerStates)\n"
     "  local unit = triggerInfo.unit\n"
     "  local show = true\n"
     "  if triggerInfo.unitExists ~= nil and not UnitExistsFixed(unit) then\n"
     "    show = triggerInfo.unitExists\n"
     "  end\n"
     "  if not show then\n"
     "    return RemoveState(triggerStates, \"\")\n"
     "  end\n"
     "  local state = triggerStates[\"\"]\n"
     "  if not state then\n"
     "    local name, icon = BuffTrigger.GetNameAndIconSimple(M33kAuras.GetData(triggerInfo.id), triggerInfo.triggernum)\n"
     "    if issecretvalue(name) then name = \"\" end\n"
     "    if issecretvalue(icon) then icon = nil end\n"
     "    -- no spell named (any aura, or by Debuff Type): an empty name, as %n reads the display's own name for none\n"
     "    if not triggerInfo.auranames and not triggerInfo.auraspellids then name = \"\" end\n"
     "    triggerStates[\"\"] = {\n"
     "      show = true, changed = true, time = time,\n"
     "      engineDelegated = true, active = false,\n"
     "      progressType = nil, duration = nil, expirationTime = triggerInfo.engineAbsent and math.huge or nil, stacks = nil,\n"
     "      unit = unit, name = name, icon = icon,\n"
     "      unitName = \"\", destName = \"\", casterName = \"\",\n"
     "      matchCount = 0, unitCount = 1, maxUnitCount = 1,\n"
     "    }\n"
     "    return true\n"
     "  end\n"
     "  state.time = time\n"
     "  if state.show ~= true then\n"
     "    state.show = true\n"
     "    state.changed = true\n"
     "    return true\n"
     "  end\n"
     "  return false\n"
     "end\n"
     "\n"
     "local function UpdateTriggerState(time, id, triggernum)\n"
     "  local triggerStates = M33kAuras.GetTriggerStateForTrigger(id, triggernum)\n"
     "  local triggerInfo = triggerInfos[id][triggernum]\n"
     "  if triggerInfo.engineDelegated then\n"
     "    return UpdateDelegatedState(time, triggerInfo, triggerStates)\n"
     "  end\n"),
    # 'Filter by Class' is offered for groups alone, but it stays in force when the Unit becomes Nameplate or Boss afterwards. The
    #    class of creatures is secret in dungeons and raids, and looking it up in the list of classes is a Lua error, which ended the
    #    event for every display behind it. Like a secret name it matches nothing.
    ("  if triggerInfo.class and not triggerInfo.class[select(2, UnitClass(controllingUnit))] then\n    return false\n  end\n",
     "  if triggerInfo.class then\n"
     "    -- Forever: the class of a creature is secret in dungeons and raids, and a secret value cannot be looked up (a Lua error)\n"
     "    local _, class = UnitClass(controllingUnit)\n"
     "    if issecretvalue(class) or not triggerInfo.class[class] then\n"
     "      return false\n"
     "    end\n"
     "  end\n"),
    # P4 ScanGroupUnit: re-evaluate unit-existence triggers on unit LOSS too. Delegated triggers keep
    #    no matchData, so nothing else kicks them when the target is cleared.
    ("  local unitExists = UnitExistsFixed(unit)\n  if unitExists then\n\n    if unitExistScanFunc[unit] then",
     "  local unitExists = UnitExistsFixed(unit)\n  if unitExists or unitExistScanFunc[unit] then -- Forever: also kick unit-existence triggers on loss\n\n    if unitExistScanFunc[unit] then"),
    # P5 LoadAura: a delegated group trigger (Party / Smart Group / Raid) is not scanned either. Its state is
    #    constant (P3), the engine's copies draw the members, so WeakAuras would scan up to 40 units' auras
    #    for nothing: no RecheckActive per member (it falls through to P2's branch, whose unitsToCheck is
    #    never read) and no entry in groupScanFuncs (roster and unit flag rechecks). matchDataChanged at the
    #    end of LoadAura still publishes the constant state.
    ("  elseif triggerInfo.groupTrigger then\n    triggerInfo.maxUnitCount = 0\n",
     "  elseif triggerInfo.groupTrigger and not triggerInfo.engineDelegated then -- Forever: the engine draws delegated ones\n    triggerInfo.maxUnitCount = 0\n"),
    ("  if triggerInfo.groupTrigger then\n    groupScanFuncs[triggerInfo.unit] = groupScanFuncs[triggerInfo.unit] or {}\n",
     "  if triggerInfo.groupTrigger and not triggerInfo.engineDelegated then -- Forever: nothing to recheck\n    groupScanFuncs[triggerInfo.unit] = groupScanFuncs[triggerInfo.unit] or {}\n"),
    # P6 GROUP_ROSTER_UPDATE: a display on one group member (Unit: Specific Unit, such as party1 or raid3) was asked again as
    #    somebody came, but not as that member left: it stayed up until some other event. Those that go by whether the unit is
    #    there (unitExistScanFunc) are marked now, nothing else: a unit that is not there has no auras to scan.
    ('      if not exists then\n        tinsert(unitsToRemove, unit)\n      else\n        ScanGroupUnit(time, matchDataChanged, "group", unit, nil)\n',
     '      if not exists then\n'
     '        tinsert(unitsToRemove, unit)\n'
     '        -- Forever: a display on this one member is asked again too, as the member may just have left\n'
     '        if unitExistScanFunc[unit] then\n'
     '          for id, idData in pairs(unitExistScanFunc[unit]) do\n'
     '            matchDataChanged[id] = matchDataChanged[id] or {}\n'
     '            for _, triggerInfo in ipairs(idData) do\n'
     '              matchDataChanged[id][triggerInfo.triggernum] = true\n'
     '            end\n'
     '          end\n'
     '        end\n'
     '      else\n'
     '        ScanGroupUnit(time, matchDataChanged, "group", unit, nil)\n'),
]

# Prototypes.lua: the Spell Known helper, the Crowd Controlled trigger, whose loss-of-control data the game keeps
# secret (upstream has no secret path for it), Show: On Cooldown for a cooldown cast before the computer
# booted (issue #4, with the GenericTrigger.lua hunk), and answers of the Cooldown, Power and Cast triggers that were
# wrong while the game keeps a value secret. Upstream now covers the rest on Forever itself (queued spells
# 034d0c5, Spell Usable in combat bf5f5b3, %p on secret durations 7584179).
PROTOTYPES_HUNKS = [
    # Health and resources compared by the game (ForeverCompare.lua). Upstream hides the Health trigger's filters on the amount and skips
    # those that were saved, offers no condition on it, and says of Power that its filters cannot match while it is secret.
    ('    progressType = "static",\n    progressConditions = false,\n',
     '    progressType = "static", -- Forever: with conditions on it, which the game compares\n'),
    ('        text = L["Health is always secret, so advanced computations are not possible."],\n',
     '        text = "The game keeps health secret from addons, for every unit and at all times. Filters and conditions on it work all the same: the game compares the amount itself, and shows, hides or colours the display by it. What it cannot do for this display is on the Display tab.",\n'),
    ('      -- Health amounts are display sources only, including on imported triggers\n'
     '      -- that still have numeric filters saved from older versions.\n'
     '      {\n'
     '        name = "health",\n'
     '        display = L["Health"],\n'
     '        type = "number",\n'
     '        init = "UnitHealth(unit, false)",\n'
     '        store = true,\n'
     '        hidden = true,\n'
     '        test = "true",\n',
     '      -- Forever: health is always secret, and the game compares it (ForeverCompare.lua). An amount it cannot compare lets the\n'
     '      -- display show, as without the filter.\n'
     '      {\n'
     '        name = "health",\n'
     '        desc = "The game compares the amount, and the display shows only while this holds. It needs the unit\'s maximum for that, which it keeps secret for creatures: use Health (%) for them.",\n'
     '        display = L["Health"],\n'
     '        type = "number",\n'
     '        init = "UnitHealth(unit, false)",\n'
     '        store = true,\n'
     '        conditionType = "number",\n'
     '        multiEntry = {\n'
     '          operator = "and",\n'
     '          limit = 2\n'
     '        },\n'),
    ('        init = "UnitHealthPercent(unit, false, CurveConstants.ScaleTo100)",\n'
     '        store = true,\n'
     '        hidden = true,\n'
     '        test = "true",\n',
     '        init = "UnitHealthPercent(unit, false, CurveConstants.ScaleTo100)",\n'
     '        store = true,\n'
     '        desc = "The game compares it, and the display shows only while this holds.", -- Forever\n'
     '        conditionType = "number",\n'
     '        multiEntry = {\n'
     '          operator = "and",\n'
     '          limit = 2\n'
     '        },\n'),
    ('        init = "UnitHealthMissing(unit, false)",\n'
     '        store = true,\n'
     '        hidden = true,\n'
     '        test = "true",\n',
     '        init = "UnitHealthMissing(unit, false)",\n'
     '        store = true,\n'
     '        desc = "The game compares the amount, and the display shows only while this holds. It needs the unit\'s maximum for that, which it keeps secret for creatures: use Health (%) for them.", -- Forever\n'
     '        conditionType = "number",\n'
     '        multiEntry = {\n'
     '          operator = "and",\n'
     '          limit = 2\n'
     '        },\n'),
    ('        name = "maxhealth",\n'
     '        display = L["Max Health"],\n'
     '        type = "number",\n'
     '        init = "total",\n'
     '        store = true,\n'
     '        hidden = true,\n'
     '        test = "true",\n',
     '        name = "maxhealth",\n'
     '        desc = "The game keeps it secret for creatures: this filter lets them through, whatever their maximum is.", -- Forever\n'
     '        display = L["Max Health"],\n'
     '        type = "number",\n'
     '        init = "total",\n'
     '        store = true,\n'
     '        conditionType = "number",\n'
     '        multiEntry = {\n'
     '          operator = "and",\n'
     '          limit = 2\n'
     '        },\n'),
    (' .. "\\n\\n" .. L["When power is secret, it can still be displayed, but filters cannot check its amount. Leave those filters unchecked to display power."],\n',
     ' .. "\\n\\nWhile it is secret, the game itself compares it for the filters and the conditions, and shows, hides or colours the display by it. What it cannot do for this display is on the Display tab.", -- Forever\n'),
    ('        name = "power",\n'
     '        desc = "|cffffd200" .. L["Secret values"] .. "|r\\n" .. L["When power is secret, this filter cannot match. Leave it unchecked to display power without checking its amount."],\n',
     '        name = "power",\n'
     '        desc = "|cffffd200" .. L["Secret values"] .. "|r\\nWhile it is secret, the game compares the amount, and the display shows only while this holds. It does that for you, your pet and the players of your group: for other units use Power (%).", -- Forever\n'),
    ('        name = "percentpower",\n'
     '        desc = "|cffffd200" .. L["Secret values"] .. "|r\\n" .. L["When power is secret, this filter cannot match. Leave it unchecked to display power without checking its amount."],\n',
     '        name = "percentpower",\n'
     '        desc = "|cffffd200" .. L["Secret values"] .. "|r\\nWhile it is secret, the game compares it, and the display shows only while this holds.", -- Forever\n'),
    ('        name = "deficit",\n'
     '        desc = "|cffffd200" .. L["Secret values"] .. "|r\\n" .. L["When power is secret, this filter cannot match. Leave it unchecked to display power without checking its amount."],\n',
     '        name = "deficit",\n'
     '        desc = "|cffffd200" .. L["Secret values"] .. "|r\\nWhile it is secret, the game compares the amount, and the display shows only while this holds. It does that for you, your pet and the players of your group: for other units use Power (%).", -- Forever\n'),
    # Global Cooldown in a fight, with the GenericTrigger.lua hunks: while the game keeps its times secret the trigger goes by its
    # duration object, which draws it. There is no time to compare then, so a condition on the time left does not match.
    ('        local duration, expirationTime, name, icon = M33kAuras.GetGCDInfo()\n'
     '        local hasSpellName = M33kAuras.GcdSpellName();\n',
     '        local duration, expirationTime, name, icon = M33kAuras.GetGCDInfo()\n'
     '        local hasSpellName = M33kAuras.GcdSpellName();\n'
     '        -- Forever: in a fight its times are secret, and its duration object draws it\n'
     '        local durationObject = M33kAuras.GetGCDDurationObject()\n'
     '        if durationObject then duration, expirationTime = nil, nil end\n'),
    ('        init = "\'timed\'",\n'
     '        test = "true",\n'
     '        store = true\n'
     '      },\n'
     '      {\n'
     '        hidden = true,\n'
     '        test = "(inverse and duration == 0) or (not inverse and duration > 0 and hasSpellName)"\n',
     '        init = "durationObject and \'durationObject\' or \'timed\'", -- Forever\n'
     '        test = "true",\n'
     '        store = true\n'
     '      },\n'
     '      {\n'
     '        name = "durationObject", -- Forever: the global cooldown while its times are secret\n'
     '        hidden = true,\n'
     '        test = "true",\n'
     '        store = true\n'
     '      },\n'
     '      {\n'
     '        hidden = true,\n'
     '        test = "(durationObject and not inverse and hasSpellName) or (not durationObject and ((inverse and duration == 0) or (not inverse and duration > 0 and hasSpellName)))"\n'),
    # Spell Known helper: IsSpellKnown moved to C_SpellBook on Forever
    ("local function IsSpellKnownOrOverridesAndBaseIsKnown(spell, pet)\n  if spell == 0 then return false end\n  if IsSpellKnown(spell, pet) then\n",
     "local function IsSpellKnownOrOverridesAndBaseIsKnown(spell, pet)\n  if spell == 0 then return false end\n  if Private.ExecEnv.IsSpellKnown(spell, pet) then\n"),
    ("      return IsSpellKnown(baseSpell, pet)\n",
     "      return Private.ExecEnv.IsSpellKnown(baseSpell, pet)\n"),
    # A trigger on a 'Specific Unit' asks on every event whether the event's unit is its own (2413) and tests the answer. By the game's
    # rules that is secret in dungeons and raids once one of the two is a compound token such as targettarget or boss1target
    # (SecretWhenUnitComparisonRestricted), and testing a secret yes or no is a Lua error. The same token is the same unit and needs
    # no asking, so such a trigger goes on there; whether somebody stands behind the unit is tested beside this (UnitExistsFixed). Any
    # other token is asked for through upstream's own helper, which says no while the game does not tell.
    ('    return string.format([=[\n'
     '      local specificUnitCheck = UnitIsUnit(%q, unit)\n'
     '    ]=], trigger.unit or "")\n',
     '    -- Forever: in dungeons and raids it is secret whether two units are the same once one of them is a unit such as targettarget,\n'
     '    -- and testing a secret answer is a Lua error. The same token is the same unit and needs no asking.\n'
     '    return string.format([=[\n'
     '      local specificUnitCheck = unit == %q or Private.ExecEnv.UnitIsUnit(%q, unit)\n'
     '    ]=], string.lower(trigger.unit or ""), trigger.unit or "")\n'),
    # 'Unit is Unit' (2527) tests the same comparison, with a test of its own: while the game does not tell, it does not match.
    ('        test = "unitisunit",\n',
     '        test = "not issecretvalue(unitisunit) and unitisunit", -- Forever: secret for units such as targettarget in dungeons and raids\n'),
    # Spell Cast Succeeded, the condition on its unit (7752): the same comparison. While the game does not tell, neither 'is' nor
    # 'is not' matches, as upstream has it for the Cast trigger's units (9577, 9630).
    ("          return state and state.show and (UnitIsUnit(needle, state.unit or '') == (op == \"==\"))\n",
     "          if not state or not state.show or not state.unit then return false end\n"
     "          -- Forever: secret in dungeons and raids for units such as targettarget; then neither answer matches\n"
     "          local matches, known = Private.ExecEnv.UnitIsUnit(needle, state.unit)\n"
     "          return known and matches == (op == \"==\")\n"),
    # Crowd Controlled (Prototypes.lua ["Crowd Controlled"], init 8963-9001 at fd03b21): C_LossOfControl.GetActiveLossOfControlData
    # is SecretWhenLossOfControlRestricted since 70755, always secret for addons except a PvP spectator or commentator
    # (apidocs lossofcontroldocumentation.lua:10-25, secretpredicatesdocumentation.lua:99-103; only priority and
    # displayType are NeverSecret, 160-161). Upstream's loop compares data.locType (8976) and adds data.startTime +
    # data.duration (8982): a Lua error on every LOSS_OF_CONTROL_UPDATE, and the display never shows. A secret entry is
    # never compared, truth-tested or computed: Any crowd control hands it on (the game's text, the spell's name and
    # icon by C_Spell.GetSpellName / GetSpellTexture, which take secrets: spelldocumentation.lua:518-533, 595-612), the
    # time left as the game's duration object (GetActiveLossOfControlDuration, 67-82; HasSecretValues is never secret,
    # luadurationobjectapidocumentation.lua:350-364), as upstream's Cast does (9200-9245). A Specific Type cannot be
    # checked, so it does not match and Inverse waits for no crowd control at all ('unknown', as upstream's Totem,
    # 6976-7044). Readable entries (builds before 70755, PvP spectators) take upstream's own lines unchanged. The init
    # string goes through string.format (8993-8999): no '%' in it.
    ("          local duration, expirationTime, spellName, icon, spellName, spellId, locType, lockoutSchool, name, _\n"
     "          for i = 1, C_LossOfControl.GetActiveLossOfControlDataCount() do\n"
     "            local data = C_LossOfControl.GetActiveLossOfControlData(i)\n"
     "            if data then\n",
     "          local duration, expirationTime, spellName, icon, spellName, spellId, locType, lockoutSchool, name, _\n"
     "          -- Forever: loss-of-control data is secret for addons (SecretWhenLossOfControlRestricted). A secret entry\n"
     "          -- is never compared or computed: Any crowd control takes it as it is (the game's text, spell and icon, and\n"
     "          -- the time left from the game's duration object); a Specific Type cannot be checked, so it does not match\n"
     "          -- and Inverse waits for no crowd control at all (unknown). Readable entries take WeakAuras' own path.\n"
     "          local durationObject, progressType, unknown = nil, \"timed\", false\n"
     "          for i = 1, C_LossOfControl.GetActiveLossOfControlDataCount() do\n"
     "            local data = C_LossOfControl.GetActiveLossOfControlData(i)\n"
     "            if data and hasanysecretvalues(data.locType, data.lockoutSchool, data.spellID, data.startTime, data.duration) then\n"
     "              if not use_controlType then\n"
     "                spellId = data.spellID\n"
     "                spellName = C_Spell.GetSpellName(data.spellID)\n"
     "                icon = C_Spell.GetSpellTexture(data.spellID)\n"
     "                locType = data.locType\n"
     "                name = data.displayText\n"
     "                durationObject = C_LossOfControl.GetActiveLossOfControlDuration\n"
     "                  and C_LossOfControl.GetActiveLossOfControlDuration(\"player\", i)\n"
     "                if not M33kAuras.IsDurationObject(durationObject) then\n"
     "                  durationObject = nil\n"
     "                elseif durationObject:HasSecretValues() then\n"
     "                  progressType = \"durationObject\"\n"
     "                else\n"
     "                  if durationObject:GetTotalDuration() > 0 then\n"
     "                    duration, expirationTime = durationObject:GetTotalDuration(), durationObject:GetEndTime()\n"
     "                  end\n"
     "                  durationObject = nil\n"
     "                end\n"
     "                show = true\n"
     "                break\n"
     "              end\n"
     "              unknown = true\n"
     "            elseif data then\n"),
    # ... its trigger options say so, in upstream's Totem / Cast style (7064-7069, 9260-9265)
    ("    args = {\n"
     "      {\n"
     "        name = \"controlType\",\n"
     "        display = L[\"Specific Type\"],\n",
     "    args = {\n"
     "      {\n"
     "        name = \"secretValuesDescription\", -- Forever\n"
     "        type = \"description\",\n"
     "        display = \"|cffffd200\" .. L[\"Secret values\"] .. \"|r\",\n"
     "        text = L[\"On WoW: Forever the game keeps the details of a crowd control secret from addons. This trigger still shows for any crowd control, with the game's text, spell, icon and time left. It cannot check Specific Type, nor the Interrupt School that goes with it: with Specific Type ticked the display does not show, and with Inverse it shows only while no crowd control is on you. Conditions on the type, school, spell, text or duration cannot match.\"],\n"
     "      },\n"
     "      {\n"
     "        name = \"controlType\",\n"
     "        display = L[\"Specific Type\"],\n"),
    # ... the duration object stored with the progress type the loop chose (upstream's Cast: 9443-9447, 9456-9458), and
    # Inverse only where no crowd control is known (9091-9094)
    ("      {\n"
     "        name = \"progressType\",\n"
     "        hidden = true,\n"
     "        init = \"'timed'\",\n"
     "        store = true,\n"
     "        test = \"true\",\n"
     "      },\n"
     "      {\n"
     "        hidden = true,\n"
     "        test = \"inverse ~= show\",\n"
     "      },\n",
     "      {\n"
     "        name = \"durationObject\", -- Forever: the time left while the game keeps it secret\n"
     "        hidden = true,\n"
     "        store = true,\n"
     "        test = \"true\",\n"
     "      },\n"
     "      {\n"
     "        name = \"progressType\",\n"
     "        hidden = true,\n"
     "        init = \"progressType\", -- Forever: 'durationObject' while the time left is secret\n"
     "        store = true,\n"
     "        test = \"true\",\n"
     "      },\n"
     "      {\n"
     "        hidden = true,\n"
     "        test = \"inverse ~= show and not (inverse and unknown)\", -- Forever: Inverse only where no crowd control is known\n"
     "      },\n"),
    # Cooldown Progress (Spell), Show: On Cooldown. With the GenericTrigger.lua hunk (issue #4) a cooldown cast before
    # the computer booted starts below zero (GetTime() counts from the boot), and upstream's 'startTime > 0' would hide
    # it for the whole cooldown. Off cooldown the start reads 0; a paused cooldown keeps upstream's test.
    ('        showOnCheck = "(isSecret and isReady ~= true) or (not isSecret and startTime and startTime > 0 and not gcdCooldown)";\n',
     '        -- Forever: a cooldown cast before the computer booted starts below zero (GenericTrigger.lua, issue #4)\n'
     '        showOnCheck = "(isSecret and isKnown and isReady ~= true) or (not isSecret and startTime and (startTime > 0 or startTime < 0 and not paused) and not gcdCooldown)";\n'),
    # Show: On Cooldown (above) and Show: On Ready leave out a spell you do not know, as its start is nil then. While the cooldown
    # is secret only the readiness was asked, so in a fight a display for a spell you do not have showed up. isKnown: see (b) below.
    ('        showOnCheck = "(isSecret and isReady == true) or (not isSecret and startTime and startTime == 0 or gcdCooldown)";\n',
     '        showOnCheck = "(isSecret and isKnown and isReady == true) or (not isSecret and startTime and startTime == 0 or gcdCooldown)"; -- Forever: isKnown\n'),
    # Cooldown Progress (Spell) while the cooldown is secret (in a fight). The game keeps its times and its charges secret there
    # (SecretWhenCooldownsRestricted), but not whether it runs (SpellCooldownInfo.isActive, isEnabled and isOnGCD are NeverSecret,
    # spellshareddocumentation.lua:25-30), so M33kAuras.IsSpellReady knows whether the spell is ready: true, false, or nil as long
    # as the game has not said whose cooldown it is. 'Show' goes by that (showOnCheck); these answers did not.
    # (a) The condition 'On Cooldown' went by the time alone (5083), which is nil then: neither True nor False matched in a
    # fight, so an icon that greys out on cooldown kept its colour. Not known: neither matches still, so another spell's global
    # cooldown makes nothing blink. Readable times keep upstream's line. A spell with charges counts as ready there while it has
    # one left, as for 'Show: On Cooldown'.
    ('          return state and state.show and (state.paused or (not state.gcdCooldown and state.expirationTime and state.expirationTime > GetTime())) == (needle == 1)\n',
     '          -- Forever: in a fight the cooldown\'s time is secret, whether the spell is ready is not (Show: On Cooldown goes\n'
     '          -- by the same). While that is unknown neither answer matches.\n'
     '          if state and state.show and state.progressType == "durationObject" then\n'
     '            if state.isReady == nil then return false end\n'
     '            return (state.isReady == false) == (needle == 1)\n'
     '          end\n'
     '          return state and state.show and (state.paused or (not state.gcdCooldown and state.expirationTime and state.expirationTime > GetTime())) == (needle == 1)\n'),
    # (b) 'Charges' of a spell that has none is 1 while it is ready and 0 while it is not; it went by the duration (4741), nil in
    # a fight, so it read 0 there all the time. A spell you do not have keeps its 0: WeakAuras asks whether you know it only
    # where the times are readable (GetSpellCooldown, GenericTrigger.lua:2672-2676), so that is asked here (isKnown, also for
    # 'Show') ...
    ("        local isReady = M33kAuras.IsSpellReady(effectiveSpellId)\n",
     "        local isReady = M33kAuras.IsSpellReady(effectiveSpellId)\n"
     "        -- Forever: GetSpellCooldown asks whether you know the spell, but not while its cooldown is secret\n"
     "        local isKnown = not isSecret or ignoreSpellKnown or M33kAuras.IsSpellKnownIncludingPet(effectiveSpellId)\n"),
    # ... and while readiness is not known there is no number, which no filter and no condition takes for 0 ...
    ('          charges = (duration == 0 or gcdCooldown) and 1 or 0;\n',
     '          -- Forever: by whether the spell is ready while its cooldown is secret; no number while that is unknown\n'
     '          if not isSecret then\n'
     '            charges = (duration == 0 or gcdCooldown) and 1 or 0;\n'
     '          elseif isReady ~= nil then\n'
     '            charges = isReady and isKnown and 1 or 0;\n'
     '          end\n'),
    # ... and nothing to compare for 'Show CD of Charge' (4801)
    ('          if issecretvalue(charges) then return false end\n',
     '          if issecretvalue(charges) or charges == nil then return false end -- Forever: nil while it is unknown\n'),
    # Power on Forever takes upstream's branch for the older clients, which hands the maximum to math.max (3882, 3887). The game
    # keeps everybody's maximum but yours and your pet's secret, also out of combat (SecretWhenUnitPowerMaxRestricted), and that
    # is a Lua error. The guard is the one upstream's own retail branch has (3849-3862).
    ("            local total = math.max(1, UnitPowerMax(unit, Enum.PowerType.ComboPoints))\n",
     "            local total = UnitPowerMax(unit, Enum.PowerType.ComboPoints)\n"
     "            if not issecretvalue(total) then -- Forever: no math.max on a secret value\n"
     "              total = math.max(1, total)\n"
     "            end\n"),
    ("            local total = math.max(1, UnitPowerMax(unit, powerType))\n",
     "            local total = UnitPowerMax(unit, powerType)\n"
     "            if not issecretvalue(total) then -- Forever: secret for everybody but you and your pet\n"
     "              total = math.max(1, total)\n"
     "            end\n"),
    # 'Unit is Unit' (2527). In dungeons and raids it is secret whether two units are the same as soon as one of them is a
    # compound token such as targettarget or boss1target (SecretWhenUnitComparisonRestricted), and testing a secret answer is a
    # Lua error. Upstream's own helper says no when the game does not tell. (Without the option extraUnit is "".)
    ('        init = "UnitIsUnit(unit, extraUnit)",\n',
     '        init = "extraUnit ~= \'\' and Private.ExecEnv.UnitIsUnit(unit, extraUnit)", -- Forever: secret for units such as targettarget in dungeons and raids\n'),
    # Threat Situation on a unit asks UnitDetailedThreatSituation for everything. Against bosses the game can keep its answers secret
    # (SecretWhenUnitThreatValuesRestricted), 'Aggro' and 'Status' with them, although whether you have aggro is not to be hidden:
    # UnitThreatSituation goes by another rule (SecretWhenUnitThreatStateRestricted), which leaves you against a boss readable. So the
    # two are asked there when the amounts are secret; a secret answer stays one, and then neither matches, as before.
    ("          aggro, status, threatpct, rawthreatpct, threatvalue = M33kAuras.UnitDetailedThreatSituation('player', unit)\n",
     "          aggro, status, threatpct, rawthreatpct, threatvalue = M33kAuras.UnitDetailedThreatSituation('player', unit)\n"
     "          if hasanysecretvalues(aggro, status) then -- Forever: the amounts are secret, whether you have aggro need not be\n"
     "            status = UnitThreatSituation('player', unit)\n"
     "            if issecretvalue(status) or status == nil then aggro = status else aggro = status == 2 or status == 3 end\n"
     "          end\n"),
    # Cast, 'Interruptible': of a cast the game keeps secret nobody can tell whether it can be interrupted, and the option says
    # that neither setting matches it then. 'Not Interruptible' tests "(not interruptible)", which holds for an unknown answer
    # too, so it let every cast of other units through. With Inverse the option is not part of the trigger.
    ('                        trigger.use_showChargedDuration and "true" or "false"\n'
     '                      );\n',
     '                        trigger.use_showChargedDuration and "true" or "false"\n'
     '                      );\n'
     '\n'
     '      -- Forever: a secret cast matches neither Interruptible nor Not Interruptible\n'
     '      if trigger.use_interruptible ~= nil and not trigger.use_inverse then\n'
     '        ret = ret .. "if castIsSecret then return false end\\n"\n'
     '      end\n'),
]

# Options addon. Upstream builds the full spell cache on Forever since a236d29; three Cache.lua hunks make
# it work there. Options BuffTrigger2.lua: a typed name nothing matches is kept, and a name shows its spell
# icon. TriggerOptions.lua: 'Add Trigger' adds an Aura trigger again (upstream d2465fd made it 'Condition').
OPTIONS_HUNKS = {
    # The tree list's tooltip (Model Picker, ...) passed the wrap flag where the client's SetText takes alpha
    # (text, r, g, b, alpha, wrap): "bad argument #5 to 'SetText'" on every hover (BugGrabber, 2026-10-06).
    "M33kAurasOptions/AceGUI-Widgets/AceGUIContainer-M33kAurasTreeGroup.lua": [
        ('\t\tGameTooltip:SetText(frame.text:GetText() or "", 1, .82, 0, true)\n',
         '\t\tGameTooltip:SetText(frame.text:GetText() or "", 1, .82, 0, 1, true) -- Forever: alpha before wrap\n'),
    ],
    # The list: a click on the engine's triangle or blue i opens the tab its text stands on (ForeverEngineAura.lua says which).
    "M33kAurasOptions/AceGUI-Widgets/AceGUIWidget-M33kAurasDisplayButton.lua": [
        ('          onClick = function()\n            M33kAuras.PickDisplay(warning.auraId, tabsForWarning[warning.key] or "information")\n',
         '          onClick = function()\n            M33kAuras.PickDisplay(warning.auraId, warning.tab or tabsForWarning[warning.key] or "information") -- Forever: tab\n'),
    ],
    "M33kAurasOptions/Cache.lua": [
        # (1) GetIcon asks IsSpellKnown for every name with more than one spell id (classic ranks). Only
        #     C_SpellBook.IsSpellKnown is documented on 1.60.1, and GetIcon is reached unprotected from
        #     Icon/Bar thumbnails.
        ("local IsSpellKnown = IsSpellKnown\n",
         "-- Forever: only C_SpellBook.IsSpellKnown is documented on this client. GetIcon below asks it for every\n"
         "-- name with more than one spell id, which the full spell cache (built on Forever) has for most names.\n"
         "local IsSpellKnown = IsSpellKnown or function(spellID)\n"
         "  return C_SpellBook.IsSpellKnown(spellID)\n"
         "end\n"),
        # (2) The scan stays where upstream stops it on Forever (the miss limit ends it at ~554742). Forever's own
        #     spell ids (1213144 to 1323420 on 1.60.1) must not be scanned: asking the client about one of them
        #     killed it (fatal ERROR #110, "Aura '1251678' used in Client PlayerCondition '144600' is not known
        #     on the client", 2026-10-11, while the scan ran past 1213000). The player's own spells, many of
        #     which live there, come from the spellbook instead: after a build and whenever the options open.
        ("function spellCache.Get()\n",
         "-- Forever: the player's own spells from the spellbook (Forever's own spell ids are never scanned, see\n"
         "-- Build); each id once, so it can run whenever the options open.\n"
         "function spellCache.ForeverSeedSpellbook()\n"
         "  if not (cache and M33kAuras.IsForever() and C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines) then return end\n"
         "  pcall(function()\n"
         "    local bank = (Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0\n"
         "    for i = 1, (C_SpellBook.GetNumSpellBookSkillLines() or 0) do\n"
         "      local line = C_SpellBook.GetSpellBookSkillLineInfo(i)\n"
         "      if line then\n"
         "        for j = line.itemIndexOffset + 1, line.itemIndexOffset + (line.numSpellBookItems or 0) do\n"
         "          local info = C_SpellBook.GetSpellBookItemInfo(j, bank)\n"
         "          local id, name = info and info.spellID, info and info.name\n"
         "          if id and name and name ~= \"\" and not info.isPassive then\n"
         "            local spells = cache[name] and cache[name].spells or \"\"\n"
         "            if not (\",\" .. spells):find(\",\" .. id .. \"=\", 1, true) then\n"
         "              spellCache.AddIcon(name, id, info.iconID or 134400)\n"
         "              bestIcon[name] = nil\n"
         "            end\n"
         "          end\n"
         "        end\n"
         "      end\n"
         "    end\n"
         "  end)\n"
         "end\n"
         "\n"
         "function spellCache.Get()\n"),
        ("    metaData.needsRebuild = false\n"
         "    metaData.rebuilding = false\n"
         "  end)\n"
         "  OptionsPrivate.Private.Threads:Add(\"spellCache\", co, 'background')\n",
         "    spellCache.ForeverSeedSpellbook() -- Forever: the player's own spells (see the function)\n"
         "    metaData.needsRebuild = false\n"
         "    metaData.rebuilding = false\n"
         "  end)\n"
         "  OptionsPrivate.Private.Threads:Add(\"spellCache\", co, 'background')\n"),
        ("    metaData.neverSecretSpells = { aura = {}, cooldown = {}, cast = {} }\n"
         "    wipe(cache)\n"
         "  end\n"
         "end\n",
         "    metaData.neverSecretSpells = { aura = {}, cooldown = {}, cast = {} }\n"
         "    wipe(cache)\n"
         "  end\n"
         "  if not metaData.needsRebuild then\n"
         "    spellCache.ForeverSeedSpellbook() -- Forever: spells learned since the last build\n"
         "  end\n"
         "end\n"),
        # (3) Load() forces a rebuild below 39000 cached names. Forever's SpellName has 17306 distinct names
        #     in all, so the cache would be wiped and rescanned (~745000 ids) every session the options open.
        #     A half-built cache is still caught by upstream's own `interrupted` flag.
        ("  local num = 0;\n"
         "  for _ in pairs(cache) do\n"
         "    num = num + 1;\n"
         "    if num >= 39000 then break end\n"
         "  end\n"
         "\n"
         "  if(num < 39000 or ",
         "  -- Forever: its whole spell table has ~17000 distinct names, never 39000; a lower floor keeps a\n"
         "  -- finished cache instead of rebuilding it every session.\n"
         "  local minNames = M33kAuras.IsForever() and 5000 or 39000\n"
         "  local num = 0;\n"
         "  for _ in pairs(cache) do\n"
         "    num = num + 1;\n"
         "    if num >= minNames then break end\n"
         "  end\n"
         "\n"
         "  if(num < minNames or "),
    ],
    "M33kAurasOptions/BuffTrigger2.lua": [
        ("            else\n              trigger[optionKey][i] = spellCache.BestKeyMatch(v)\n            end\n",
         "            else\n"
         "              local best = spellCache.BestKeyMatch(v)\n"
         "              -- Forever: while the spell cache builds, or for a name it lacks, there may be no match;\n"
         "              -- keep what was typed\n"
         "              trigger[optionKey][i] = (best and best ~= \"\") and best or strtrim(v)\n"
         "            end\n"),
        ("        elseif input and input ~= \"\" then\n"
         "          icon = \"Interface\\\\AddOns\\\\M33kAuras\\\\Media\\\\Textures\\\\info\"\n"
         "        end\n"
         "        return icon and tostring(icon) or \"\", 18, 18\n",
         "        elseif input and input ~= \"\" then\n"
         "          -- Forever: a name shows the spell's own icon (spell cache, then the game by name);\n"
         "          -- the generic info glyph only when nothing matches. Tooltip and click are unchanged.\n"
         "          if M33kAuras.IsForever and M33kAuras.IsForever() then\n"
         "            local ok, tex = pcall(spellCache.GetIcon, input)\n"
         "            if not (ok and tex) then\n"
         "              ok, tex = pcall(OptionsPrivate.Private.ExecEnv.GetSpellIcon, input)\n"
         "            end\n"
         "            if ok and tex and not issecretvalue(tex) then icon = tex end\n"
         "          end\n"
         "          icon = icon or \"Interface\\\\AddOns\\\\M33kAuras\\\\Media\\\\Textures\\\\info\"\n"
         "        end\n"
         "        return icon and tostring(icon) or \"\", 18, 18\n"),
    ],
    # 'Add Trigger' (pairs with the Types.lua data_stub hunk in CORE_HUNKS)
    "M33kAurasOptions/TriggerOptions.lua": [
        ("            trigger =\n"
         "            {\n"
         "              type = \"unit\",\n"
         "              event = \"Conditions\",\n"
         "              use_alwaystrue = true,\n"
         "            },\n",
         "            trigger =\n"
         "            {\n"
         "              type = \"aura2\", -- Forever: Aura triggers are the ones the game's aura engine draws\n"
         "            },\n"),
    ],
}

# Core addon. (Upstream's own Forever load-argument list, 4005346, replaced our BuildLoadArgs; the devtest
# test_load_args.py checks it against the load prototype.)
CORE_HUNKS = {
    # A colour or a grey that hangs on an amount the game keeps secret is a number of the game's (ForeverCompare.lua): 0 to 1 for the grey, which
    # SetDesaturation takes. (Icon.lua takes numbers itself.)
    "M33kAuras/BaseRegions/Texture.lua": [
        ('  SetDesaturated = function(self, b)\n    self.texture:SetDesaturated(b)\n',
         '  SetDesaturated = function(self, b)\n    if type(b) == "number" then self.texture:SetDesaturation(b) return end -- Forever: how grey, a number of the game\'s\n    self.texture:SetDesaturated(b)\n'),
    ],
    "M33kAuras/BaseRegions/StopMotion.lua": [
        ('  SetDesaturated = function(self, b)\n    self.texture:SetDesaturated(b)\n',
         '  SetDesaturated = function(self, b)\n    if type(b) == "number" then self.texture:SetDesaturation(b) return end -- Forever: how grey, a number of the game\'s\n    self.texture:SetDesaturated(b)\n'),
    ],
    "M33kAuras/BaseRegions/LinearProgressTexture.lua": [
        ('  SetDesaturated = function(self, desaturate)\n    self.texture:SetDesaturated(desaturate)\n',
         '  SetDesaturated = function(self, desaturate)\n    if type(desaturate) == "number" then self.texture:SetDesaturation(desaturate) return end -- Forever: how grey, a number of the game\'s\n    self.texture:SetDesaturated(desaturate)\n'),
    ],
    "M33kAuras/BaseRegions/CircularProgressTexture.lua": [
        ('    for i = 1, 3 do\n      self.textures[i]:SetDesaturated(desaturate)\n    end\n',
         '    for i = 1, 3 do\n      if type(desaturate) == "number" then self.textures[i]:SetDesaturation(desaturate) -- Forever: how grey, a number of the game\'s\n      else self.textures[i]:SetDesaturated(desaturate) end\n    end\n'),
    ],
    "M33kAuras/RegionTypes/ProgressTexture.lua": [
        ('    if self.secretProgress then\n      self.secretTexture:SetDesaturated(b)\n    else\n',
         '    if self.secretProgress then\n      if type(b) == "number" then self.secretTexture:SetDesaturation(b) else self.secretTexture:SetDesaturated(b) end -- Forever: how grey, a number of the game\'s\n    else\n'),
        ('    texture:SetDesaturated(self.desaturateForeground)\n    self:UpdateSecretColor()\n',
         '    if type(self.desaturateForeground) == "number" then texture:SetDesaturation(self.desaturateForeground) -- Forever: see SetForegroundDesaturated\n    else texture:SetDesaturated(self.desaturateForeground) end\n    self:UpdateSecretColor()\n'),
    ],
    # A child that the game hides by a filter on health or a resource counts as shown (ForeverCompare.lua, C.Grow). It takes none of the places of
    # 'Limit', and a group's border and background do not come up for such children alone.
    "M33kAuras/RegionTypes/DynamicGroup.lua": [
        ('  region.growFunc, region.growOn = createGrowFunc(data)\n',
         '  region.growFunc, region.growOn = createGrowFunc(data)\n'
         '  if Private.ForeverCompare then region.growFunc = Private.ForeverCompare.Grow(data, region.growFunc, createGrowFunc) end -- Forever: children only the game sees\n'),
        ('      if numVisible > 0 then\n        self:Show()\n',
         '      if numVisible > 0 then\n        self:Show()\n'
         '        if data.border and not data.useAnchorPerUnit and Private.ForeverCompare then -- Forever: not for children only the game sees\n'
         '          self.background:SetShown(not Private.ForeverCompare.OnlyMaybe(self.sortedChildren))\n'
         '        end\n'),
    ],
    "M33kAuras/RegionTypes/Group.lua": [
        ('        -- Show border if child is visible\n        if childVisible then\n',
         '        -- Show border if child is visible (Forever: not for children only the game sees)\n'
         '        if childVisible and not (Private.ForeverCompare and Private.ForeverCompare.GroupMaybe(data)) then\n'),
    ],
    # The marks in the options' list: GetAllWarnings gives one message per severity, on a group's row the first child's. The engine
    # puts its own together from all of them (ForeverEngineAura.lua).
    "M33kAuras/AuraWarnings.lua": [
        ("Private.AuraWarnings = {\n",
         "Private.AuraWarnings = {\n  foreverAll = warnings, -- Forever: for the engine's marks on a group's row (ForeverEngineAura.lua)\n"),
    ],
    "M33kAuras/Init.lua": [
        ("-- Forever: a native install with data has nothing to migrate from M33Auras/WeakAuras.\nif M33kAurasSaved.displays and next(M33kAurasSaved.displays) and not M33kAurasSaved.m33kMigrated then\n  M33kAurasSaved.m33kMigrated = true\nend\n",
         "-- Forever: nothing to migrate from. The M33Auras / WeakAuras settings-migration stubs are not shipped,\n-- and those folder names belong to other addons, which must never be loaded or disabled from here.\nM33kAurasSaved.m33kMigrated = true\nM33kAurasSaved.migrationDisabled = true\n"),
    ],
    "M33kAuras/Compatibility.lua": [
        ("if IsUsableSpell then\n  Private.ExecEnv.IsUsableSpell = IsUsableSpell\nelse\n  Private.ExecEnv.IsUsableSpell = C_Spell.IsSpellUsable\nend\n",
         "if IsUsableSpell then\n  Private.ExecEnv.IsUsableSpell = IsUsableSpell\nelse\n  Private.ExecEnv.IsUsableSpell = C_Spell.IsSpellUsable\nend\n\n-- Forever: IsSpellKnown(spellID, isPet) now lives in C_SpellBook with a spell-bank enum\nif IsSpellKnown then\n  Private.ExecEnv.IsSpellKnown = IsSpellKnown\nelse\n  Private.ExecEnv.IsSpellKnown = function(spellID, isPet)\n    local banks = Enum.SpellBookSpellBank\n    return C_SpellBook.IsSpellKnown(spellID, banks and (isPet and banks.Pet or banks.Player) or nil)\n  end\nend\n"),
        # Weapon Enchant trigger: Shaman imbues are an enchant type only C_Item.GetWeaponEnchantInfo reports
        ("    return C_SpellBook.IsSpellKnown(spellID, banks and (isPet and banks.Pet or banks.Player) or nil)\n  end\nend\n",
         '    return C_SpellBook.IsSpellKnown(spellID, banks and (isPet and banks.Pet or banks.Player) or nil)\n  end\nend\n\n-- Forever: Shaman imbues (Rockbiter, Windfury ...) are their own enchant type\n-- (Enum.ItemEnchantType.Imbue), which only C_Item.GetWeaponEnchantInfo reports. The legacy\n-- GetWeaponEnchantInfo() and C_PaperDollInfo see temporary enchants (stones, oils, poisons) only\n-- (measured 2026-09-27: Rockbiter = type 3, a Sharpening Stone = type 2). Same return shape as the\n-- legacy call: has, ms left, charges, enchant id for main hand, off hand and ranged.\nif C_Item and C_Item.GetWeaponEnchantInfo then\n  local types = Enum.ItemEnchantType or {}\n  local TEMPORARY, IMBUE = types.Temporary or 2, types.Imbue or 3\n  local function plain(v, default)\n    if issecretvalue(v) then return default end\n    return v\n  end\n  local function slotInfo(weaponSlot)\n    local ok, list = pcall(C_Item.GetWeaponEnchantInfo, weaponSlot)\n    if ok and type(list) == "table" then\n      for _, e in ipairs(list) do\n        local kind = plain(e.enchantType, nil)\n        if plain(e.hasEnchant, false) and (kind == TEMPORARY or kind == IMBUE) then\n          return true, plain(e.timeLeft, 1000), plain(e.charges, 0), plain(e.enchantID, 0)\n        end\n      end\n    end\n    return false, nil, nil, nil\n  end\n  local slots = Enum.WeaponSlot or {}\n  Private.ExecEnv.GetWeaponEnchantInfo = function()\n    local a1, a2, a3, a4 = slotInfo(slots.MainHand or 0)\n    local b1, b2, b3, b4 = slotInfo(slots.OffHand or 1)\n    local c1, c2, c3, c4 = slotInfo(slots.Ranged or 2)\n    return a1, a2, a3, a4, b1, b2, b3, b4, c1, c2, c3, c4\n  end\nelse\n  Private.ExecEnv.GetWeaponEnchantInfo = GetWeaponEnchantInfo\nend\n'),
    ],
    # Custom code written for other clients calls old global names (GetItemInfo, GetSpellInfo ...) that
    # the Forever client does not have: it ships no deprecated-API fallbacks. Inside aura code only, a
    # missing old name falls back to its modern home; a real global of that name always wins.
    "M33kAuras/AuraEnvironment.lua": [
        ("  M33kAuras = FakeM33kAuras,\n  WeakAuras = FakeM33kAuras,\n}\n",
         "  M33kAuras = FakeM33kAuras,\n  WeakAuras = FakeM33kAuras,\n}\n" + """
-- Forever: auras written in m33shoq's fork call the addon by its own name. Inside aura code that name
-- means this addon, as WeakAuras already does. Spelled in two parts so the rename step keeps the key.
overridden["M33k" .. "Auras"] = overridden["M33k" .. "Auras"] or FakeM33kAuras

-- Forever: the client ships no deprecated-API fallbacks, so custom code written for other clients
-- stops at the first old global name (seen 2026-10-05: GetItemInfo in a currency tracker from wago).
-- Inside aura code only, a missing old name falls back to its modern home, with the old return
-- values. A real global of that name always wins.
do
  local function plain(v, f)
    if issecretvalue and issecretvalue(v) then return v end
    return f(v)
  end
  local compat = {
    GetItemInfo = C_Item and C_Item.GetItemInfo,
    GetItemInfoInstant = C_Item and C_Item.GetItemInfoInstant,
    GetItemCount = C_Item and C_Item.GetItemCount,
    GetItemQualityColor = C_Item and C_Item.GetItemQualityColor,
    GetItemIcon = C_Item and C_Item.GetItemIconByID,
    GetItemSpell = C_Item and C_Item.GetItemSpell,
    GetDetailedItemLevelInfo = C_Item and C_Item.GetDetailedItemLevelInfo,
    IsEquippedItem = C_Item and C_Item.IsEquippedItem,
    GetSpellTexture = C_Spell and C_Spell.GetSpellTexture,
    GetSpellLink = C_Spell and C_Spell.GetSpellLink,
    GetSpellDescription = C_Spell and C_Spell.GetSpellDescription,
    IsUsableSpell = C_Spell and C_Spell.IsSpellUsable,
    IsAddOnLoaded = C_AddOns and C_AddOns.IsAddOnLoaded,
    GetAddOnMetadata = C_AddOns and C_AddOns.GetAddOnMetadata,
  }
  if C_Spell and C_Spell.GetSpellInfo then
    -- old: name, rank, icon, castTime, minRange, maxRange, spellID, originalIcon
    compat.GetSpellInfo = function(spell)
      local i = C_Spell.GetSpellInfo(spell)
      if type(i) ~= "table" then return nil end
      return i.name, nil, i.iconID, i.castTime, i.minRange, i.maxRange, i.spellID, i.originalIconID
    end
  end
  if C_Spell and C_Spell.GetSpellCooldown then
    -- old: start, duration, enabled (1/0), modRate
    compat.GetSpellCooldown = function(spell)
      local c = C_Spell.GetSpellCooldown(spell)
      if type(c) ~= "table" then return nil end
      return c.startTime, c.duration, plain(c.isEnabled, function(e) return e and 1 or 0 end), c.modRate
    end
  end
  if C_Spell and C_Spell.GetSpellCharges then
    -- old: charges, maxCharges, start, duration, modRate
    compat.GetSpellCharges = function(spell)
      local c = C_Spell.GetSpellCharges(spell)
      if type(c) ~= "table" then return nil end
      return c.currentCharges, c.maxCharges, c.cooldownStartTime, c.cooldownDuration, c.chargeModRate
    end
  end
  if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
    -- old: name, amount, texture, earnedThisWeek, weeklyMax, totalMax, isDiscovered, rarity
    compat.GetCurrencyInfo = function(id)
      local c = C_CurrencyInfo.GetCurrencyInfo(id)
      if type(c) ~= "table" then return nil end
      return c.name, c.quantity, c.iconFileID, c.quantityEarnedThisWeek, c.maxWeeklyQuantity, c.maxQuantity,
        c.discovered, c.quality
    end
  end
  for name, fn in pairs(compat) do
    if fn and _G[name] == nil and overridden[name] == nil then overridden[name] = fn end
  end
end
"""),
        # Auras written for another WeakAuras port on Forever call the addon by that port's name (ScanEvents, GetData,
        # IsOptionsOpen ...). Inside aura code it means this addon too, as the WeakAuras name does, also when that addon
        # is installed as well (auras run here, so their calls belong here); outside aura code nothing changes. Anchored after the hunk above (on the upstream line its block is followed by), so
        # that hunk's text stays in one piece and a second run of the patches changes nothing.
        ('-- WORKAROUND API which return Mixin\'d values need those mixin "rawgettable" in caller\'s fenv #5071\n',
         '-- Forever: auras written for another WeakAuras port on this client call the addon by that port\'s name. Inside aura\n-- code that name means this addon too, like the WeakAuras name, also when that port is loaded as well: the\n-- WeakAuras functions those auras call are the same here, and one only that port has is a nil field. Outside aura\n-- code nothing changes.\noverridden.ForeverAuras = overridden.ForeverAuras or FakeM33kAuras\n\n-- WORKAROUND API which return Mixin\'d values need those mixin "rawgettable" in caller\'s fenv #5071\n'),
    ],
    "M33kAuras/GenericTrigger.lua": [
        # The global cooldown in a fight. The game keeps the times of 29515, the spell WeakAuras reads it from, secret there, so
        # CheckGCD gave up: the Global Cooldown trigger showed nothing in a fight, and Cooldown triggers with 'Show Global
        # Cooldown' were not told of one. Whether it runs is never secret (SpellCooldownInfo.isActive, spellshareddocumentation.lua),
        # and its duration object draws it. No event marks its end, so it is asked for ten times a second while it runs.
        # A spell you queue is sent while the last global cooldown still runs, and its own can begin a moment after that one is over
        # (the game has to answer first). A look in that moment ended it and forgot the name, which was the next spell's already, and
        # the trigger shows no global cooldown without a name. So it is over only once it has been found so for a tenth of a second, the
        # time upstream waits with readable times, and the name of a spell sent within the last second is kept even then (ForgetSpell):
        # after a longer moment, or with another event in it, the next one went without its name out of a fight too.
        ("  local gcdEndCheck;\n  local gcdModrate\n",
         "  local gcdEndCheck;\n  local gcdModrate\n"
         "  local foreverGCD = {} -- Forever: the global cooldown while its times are secret: object (its duration object), over (found over since), polling; sent (your last spell)\n"
         "  local foreverCooling = { running = {} } -- Forever: the spells whose cooldown is secret and runs, see foreverCooling.Watch\n"),
        ("  local function CheckGCD()\n"
         "    if C_Secrets.ShouldSpellCooldownBeSecret(GCD_SPELLID) then return end\n"
         "    local event;\n",
         "  -- Forever: its spell's name goes with a global cooldown, unless you have sent another spell by then: its own begins in a moment\n"
         "  function foreverGCD.ForgetSpell()\n"
         "    if GetTime() - (foreverGCD.sent or 0) > 1 then gcdSpellName, gcdSpellIcon = nil, nil end\n"
         "  end\n"
         "\n"
         "  local function CheckGCD(fromPoll)\n"
         "    if C_Secrets.ShouldSpellCooldownBeSecret(GCD_SPELLID) then\n"
         "      -- Forever: in a fight its times are secret, but not whether it runs; its duration object draws it\n"
         "      local info = C_Spell.GetSpellCooldown(GCD_SPELLID)\n"
         "      local ran, news = (gcdStart or foreverGCD.object or foreverGCD.over) ~= nil, nil\n"
         "      gcdStart, gcdDuration, gcdModrate, gcdEndCheck = nil, nil, nil, 0\n"
         "      if info and info.isActive then\n"
         "        if not (fromPoll and foreverGCD.object) or foreverGCD.over then\n"
         "          foreverGCD.object = C_Spell.GetSpellCooldownDuration(GCD_SPELLID)\n"
         "          news = ran and \"GCD_CHANGE\" or \"GCD_START\"\n"
         "        end\n"
         "        foreverGCD.over = nil\n"
         "      elseif ran then\n"
         "        -- a queued spell begins the next one a moment later, so it is over only when it has been for a tenth of a second\n"
         "        foreverGCD.over = foreverGCD.over or GetTime()\n"
         "        if GetTime() - foreverGCD.over > 0.09 then\n"
         "          foreverGCD.object, foreverGCD.over = nil, nil\n"
         "          foreverGCD.ForgetSpell()\n"
         "          news = \"GCD_END\"\n"
         "        end\n"
         "      end\n"
         "      if (foreverGCD.object or foreverGCD.over) and not foreverGCD.polling then -- no event marks its end\n"
         "        foreverGCD.polling = true\n"
         "        timer:ScheduleTimerFixed(function() foreverGCD.polling = nil; CheckGCD(true) end, 0.1)\n"
         "      end\n"
         "      if news and not M33kAuras.IsPaused() then\n"
         "        Private.ScanEvents(news)\n"
         "      end\n"
         "      return\n"
         "    end\n"
         "    local wasSecret = (foreverGCD.object or foreverGCD.over) ~= nil -- Forever: it ran as the fight ended\n"
         "    foreverGCD.object, foreverGCD.over = nil, nil\n"
         "    local event;\n"),
        ("      if(gcdStart) then\n"
         "        event = \"GCD_END\"\n"
         "      end\n",
         "      if(gcdStart or wasSecret) then -- Forever: wasSecret\n"
         "        event = \"GCD_END\"\n"
         "      end\n"),
        ("      gcdSpellName, gcdSpellIcon = nil, nil;\n"
         "      gcdEndCheck = 0;\n",
         "      foreverGCD.ForgetSpell() -- Forever\n"
         "      gcdEndCheck = 0;\n"),
        ('        if(unit == "player") then\n'
         '          name = Private.ExecEnv.GetSpellName(name);\n'
         '          if(gcdSpellName ~= name) then\n',
         '        if(unit == "player") then\n'
         '          foreverGCD.sent = GetTime() -- Forever: its global cooldown may still be to come, see ForgetSpell\n'
         '          name = Private.ExecEnv.GetSpellName(name);\n'
         '          if(gcdSpellName ~= name) then\n'),
        # A global cooldown begins with SPELL_UPDATE_COOLDOWN. The other events come several times per cast, and with each of them
        # every display that listens to the global cooldown got a new duration object for the same one in a fight: twice the work
        # for icons with 'Show Global Cooldown'. They only ask whether it runs.
        ('  function Private.CheckCooldownReady(spell, baseSpell, fromCooldownEvent)\n'
         '    CheckGCD();\n',
         '  function Private.CheckCooldownReady(spell, baseSpell, fromCooldownEvent)\n'
         '    CheckGCD(not fromCooldownEvent); -- Forever: only this event brings another global cooldown\n'),
        ("  ---@return number duration\n"
         "  function M33kAuras.gcdDuration()\n",
         "  ---@return userdata? durationObject the running global cooldown while its times are secret (Forever), else nil\n"
         "  function M33kAuras.GetGCDDurationObject()\n"
         "    return foreverGCD.object\n"
         "  end\n"
         "\n"
         "  ---@return number duration\n"
         "  function M33kAuras.gcdDuration()\n"),
        ('        _, mh_rem, mh_charges, mh_EnchantID, _, oh_rem, oh_charges, oh_EnchantID, _, rw_rem, rw_charges, rw_EnchantID = GetWeaponEnchantInfo();\n',
         '        -- Forever: through the shim in Compatibility.lua, which also sees Shaman imbues\n        _, mh_rem, mh_charges, mh_EnchantID, _, oh_rem, oh_charges, oh_EnchantID, _, rw_rem, rw_charges, rw_EnchantID = Private.ExecEnv.GetWeaponEnchantInfo();\n'),
        # Secret values in the filters of WeakAuras' own triggers (M33kAuras.lua has the same for the load options, Conditions.lua for
        # the conditions). In dungeons and raids the game keeps names, classes and comparisons with units such as targettarget
        # secret, in boss fights Away from Keyboard and Do Not Disturb, in combat far more. Testing a secret yes or no and comparing
        # a secret value are Lua errors, which came back with every event of the fight. Upstream's tests for numbers, texts and
        # lists ask issecretvalue first; those for yes / no, ticked options and multi-selections did not. They are all written by
        # ConstructTest, so it is asked there, once: a filter on a secret value matches neither way.
        ('  return test, preamble\nend\n',
         '  -- Forever: what the game keeps secret cannot be tested (a Lua error), so a filter that goes by the value of its own\n'
         '  -- name matches neither way then. The tests for numbers, texts and lists above ask the same themselves.\n'
         '  if name and not arg.test and (arg.type == "tristate" or arg.type == "toggle" or arg.type == "multiselect") then\n'
         '    test = "(not issecretvalue("..name..") and "..test..")"\n'
         '  end\n'
         '\n'
         '  return test, preamble\nend\n'),
        # ... and "not" of a secret yes or no is an error already where the value is taken ('Ignore Self', 'Ignore Dead', 'Alive'),
        # ticked or not: it is turned round only once it is known to be readable, and the guard above does the rest.
        ('          init = init.."local "..name.." = "..arg.init.."\\n";\n',
         '          -- Forever: "not" of a secret yes or no is a Lua error too, so it is turned round only when it can be read\n'
         '          local turned = string.match(arg.init, "^not ([%w_.]+%b())$");\n'
         '          if turned then\n'
         '            init = init.."local "..name.." = "..turned.."\\nif not issecretvalue("..name..") then "..name.." = not "..name.." end\\n";\n'
         '          else\n'
         '            init = init.."local "..name.." = "..arg.init.."\\n";\n'
         '          end\n'),
        # Cast on nameplates with 'Advanced Caster's Target Check': five times a second the target's GUID is compared with the one
        # kept as the nameplate came. In dungeons and raids that one was secret (the target of a creature), and it was compared
        # as soon as the new one could be read. 'false' stands for it: anything readable is a change then.
        ('      nameplateTargets[unit] = UnitGUID(unit.."-target") or true\n',
         '      -- Forever: a secret GUID is never kept to compare with later; false means that somebody not known is targeted\n'
         '      local targetGUID = UnitGUID(unit.."-target")\n'
         '      nameplateTargets[unit] = not issecretvalue(targetGUID) and (targetGUID or true)\n'),
        # Unit events whose unit is secret. Triggers on units imported with 'In Range' ticked still ask for UNIT_IN_RANGE_UPDATE, although
        # upstream took the option out, and by the game's rules all that this event carries is secret (SecretPayloads). The event's unit is
        # looked up in a table here, which is a Lua error with a secret one. Each of these frames is registered for one unit alone
        # (RegisterUnitEvent), so the event is about that one.
        ('function HandleUnitEvent(frame, event, unit, ...)\n',
         'function HandleUnitEvent(frame, event, unit, ...)\n'
         '  -- Forever: should an event keep its unit secret, looking it up below is a Lua error. Each of these frames listens to one unit alone\n'
         '  if issecretvalue(unit) then unit = frame.unit end\n'),
        # ... and whether the event's unit is the frame's own was asked of the game even when both are the same word. Where the game
        # keeps a comparison secret (SecretWhenUnitComparisonRestricted: in dungeons and raids always with a unit such as targettarget)
        # upstream's helper says no, and the event would be dropped.
        ('    if Private.ExecEnv.UnitIsUnit(unit, frame.unit)\n',
         '    if unit == frame.unit or Private.ExecEnv.UnitIsUnit(unit, frame.unit) -- Forever: the same word is the same unit\n'),
        # Texts in the format 'Time in GCDs' divide by the length of the global cooldown, which WeakAuras works out from your haste. Your
        # haste is secret in a fight (SecretWhenUnitStatsRestricted), and calculating with it is a Lua error with every change of the
        # text. It counts as none then.
        ('  -- Based on Code by DejaCharacterStats. Ugly code to figure out the GCD\n  local class = select(2, UnitClass("player"))\n',
         '  -- Based on Code by DejaCharacterStats. Ugly code to figure out the GCD\n  local class = select(2, UnitClass("player"))\n'
         '  -- Forever: your haste is secret in a fight, and calculating with it is a Lua error: it counts as none then\n'
         '  local function GetHaste()\n'
         '    return scrubsecretvalues(_G.GetHaste()) or 0\n'
         '  end\n'),
        ("    if M33kAuras.IsTWW() then\n      return C_Spell.GetSpellLossOfControlCooldown(identifier)\n    else\n      return GetSpellLossOfControlCooldown(identifier)\n    end\n",
         "    -- Forever has neither API: answer 'no loss of control' instead of erroring\n    local getLoC = (C_Spell and C_Spell.GetSpellLossOfControlCooldown) or GetSpellLossOfControlCooldown\n    if getLoC then\n      return getLoC(identifier)\n    end\n"),
        # Cooldowns cast before the computer booted (issue #4). GetTime() counts from the boot, so such a cooldown starts
        # below zero, and C_Spell.GetSpellCooldown hands that start out wrapped by 2^32 ms (Mooncloth: 4154336.692 at
        # GetTime() 108977.2, really -140630.6). GetSpellCooldownUnified undoes the wrap, but only on startTimeCooldown:
        # M33kAuras 3c02230 moved the copy of its unified values (returns 3-4, which Track Cooldowns 'Auto', the default,
        # reads) above the secrecy test, while WeakAuras takes them after its workarounds. Take them again there; the
        # secret branch is untouched. Track 'Auto' so also gets WeakAuras' other two workarounds again, as Track
        # 'Cooldown' and WeakAuras have them: a cooldown above a week reads as none, and one on hold for 0.5 s or less as
        # ready. The Icon.lua hunks draw the negative start.
        ('        unifiedCooldownBecauseRune = cooldownBecauseRune\n'
         '      end\n'
         '\n'
         '      if (charges == nil) then\n',
         '        unifiedCooldownBecauseRune = cooldownBecauseRune\n'
         '      end\n'
         '\n'
         '      -- Forever: the unified values again, after the workarounds above, where WeakAuras takes them. Copied before\n'
         '      -- them (3c02230), a cooldown cast before the computer booted kept its start wrapped by 2^32 ms (issue #4).\n'
         '      startTime, duration, unifiedModRate = startTimeCooldown, durationCooldown, modRate\n'
         '\n'
         '      if (charges == nil) then\n'),
        # Readiness as a cooldown turns secret (a fight starts). isOnGCD, which tells the global cooldown from the spell's own, is
        # only to be trusted in SPELL_UPDATE_COOLDOWN (spellshareddocumentation.lua:30), so between two of those the tracker keeps
        # what it knew as long as isActive, isEnabled and the recovery did not change - but not across the moment the times
        # turn secret, although it had just read them. Until the next global cooldown every spell that was on cooldown at the
        # pull was neither ready nor not: 'On Cooldown' matched neither, 'Show: On Cooldown' showed spells that only had the
        # global cooldown, and 'Cooldown Ready Event' missed the end. Nothing but the secrecy changed there, so it is kept too.
        ('      elseif not fromCooldownEvent and previous and previous.ready ~= nil and previous.restricted == restricted\n',
         '      elseif not fromCooldownEvent and previous and previous.ready ~= nil -- Forever: also what was readable a moment ago\n'),
        # The end of a cooldown in a fight. With readable times a timer tells the displays (RecheckHandles); while they are secret
        # HandleSpell takes it away, and nothing asked again until the game's next event: an icon stayed grey, 'Show: Not on Cooldown'
        # away and 'Cooldown Ready Event' silent although the swipe had run out, for as long as you did nothing. Whether a cooldown runs
        # is never secret (isActive, also for charges that come back), so the spells on cooldown are looked at five times a second, all
        # of them by one timer, which runs only while there are any. Under another spell's global cooldown isActive stays true, and the end
        # shows with the end of that one at the latest. (Of several charges the first to come back ends the spell's cooldown and the last
        # one the recharging; those in between cannot be seen this way. The game's docs mark no item's cooldown as secret, so items keep
        # WeakAuras' own timers.)
        ('      self.spellCdsCharges:HandleSpell(effectiveSpellId, startTimeCharges, durationCharges, modRateCharges, paused)\n'
         '    end,\n',
         '      self.spellCdsCharges:HandleSpell(effectiveSpellId, startTimeCharges, durationCharges, modRateCharges, paused)\n'
         '      foreverCooling.Watch(effectiveSpellId) -- Forever: added in a fight (after a /reload, a display that loads there)\n'
         '    end,\n'),
        ('      changed = chargeChanged or changed\n',
         '      changed = chargeChanged or changed\n'
         '      foreverCooling.Watch(effectiveSpellId) -- Forever\n'),
        ('  local mark_ACTIONBAR_UPDATE_COOLDOWN, mark_PLAYER_ENTERING_WORLD\n',
         '  -- Forever: what of a spell runs while its times are secret: 1 its cooldown (unless that is known to be the global one), 2 a charge comes back, 3 both\n'
         '  function foreverCooling.Runs(id, isActive)\n'
         '    local detail = SpellDetails.data[id]\n'
         '    if not detail or not C_Secrets.ShouldSpellCooldownBeSecret(id) then return 0 end\n'
         '    local runs = isActive and spellReadiness[id].ready ~= true and 1 or 0\n'
         '    if detail.chargesMax then\n'
         '      local charges = C_Spell.GetSpellCharges(id)\n'
         '      if charges and charges.isActive then runs = runs + 2 end\n'
         '    end\n'
         '    return runs\n'
         '  end\n'
         '\n'
         '  -- Forever: there is no time to set a timer by then, and no event is sure to mark the end: one timer looks for all of them\n'
         '  function foreverCooling.Watch(id)\n'
         '    local runs = foreverCooling.Runs(id, spellReadiness[id].active)\n'
         '    foreverCooling.running[id] = runs > 0 and runs or nil\n'
         '    if runs > 0 and not foreverCooling.polling then\n'
         '      foreverCooling.polling = true\n'
         '      timer:ScheduleTimerFixed(foreverCooling.Look, 0.2)\n'
         '    end\n'
         '  end\n'
         '\n'
         '  function foreverCooling.Look()\n'
         '    local ended = {}\n'
         '    for id, runs in pairs(foreverCooling.running) do\n'
         '      local info = C_Spell.GetSpellCooldown(id)\n'
         '      if foreverCooling.Runs(id, info and info.isActive) ~= runs then\n'
         '        tinsert(ended, id)\n'
         '      end\n'
         '    end\n'
         '    for _, id in ipairs(ended) do\n'
         '      foreverCooling.running[id] = nil\n'
         '    end\n'
         '    foreverCooling.polling = next(foreverCooling.running) ~= nil\n'
         '    if foreverCooling.polling then\n'
         '      timer:ScheduleTimerFixed(foreverCooling.Look, 0.2)\n'
         '    end\n'
         '    for _, id in ipairs(ended) do\n'
         '      if SpellDetails.data[id] then\n'
         '        Private.CheckSpellCooldown(id, GetRuneDuration())\n'
         '      end\n'
         '    end\n'
         '  end\n'
         '\n'
         '  local mark_ACTIONBAR_UPDATE_COOLDOWN, mark_PLAYER_ENTERING_WORLD\n'),
        # ... and 'Cooldown Ready Event', which wants to see 'on cooldown' turn into 'ready'. In between the tracker does not know
        # whose cooldown runs, when the spell's own ends under a global cooldown: that is no reason to forget that it was on cooldown.
        ('      self.readyState[id] = isReady\n',
         '      if isReady ~= nil then self.readyState[id] = isReady end -- Forever: not known for a moment, then ready: that is an end too\n'),
        # A filter on health or a resource that the game compares lets the secret amount through: the display's alpha says the rest
        # (ForeverCompare.lua, C.Open: which filters of which trigger). An amount that can be read is compared as ever.
        ('  elseif (arg.type == "number") then\n    return "(".. name .." and not',
         '  elseif (arg.type == "number") then\n'
         '    local compare = Private.ForeverCompare and Private.ForeverCompare.open -- Forever: secret, and the game compares it\n'
         '    -- (a game that was running while the addon was updated has no such file yet: a filter on health lets the display show there, as before)\n'
         '    if compare and compare[name] or trigger.event == "Health" and M33kAuras.IsForever() and not Private.ForeverCompare then\n'
         '      return "(issecretvalue(" .. name .. ") or " .. name .. " and " .. name .. (operator or "==") .. (number or 0) .. ")"\n'
         '    end\n'
         '    return "(".. name .." and not'),
        ('            triggerFuncStr = ConstructFunction(prototype, trigger);\n            statesParameter = prototype.statesParameter;\n',
         '            if Private.ForeverCompare then Private.ForeverCompare.Open(data, triggernum) end -- Forever: see singleTest\n'
         '            triggerFuncStr = ConstructFunction(prototype, trigger);\n'
         '            if Private.ForeverCompare then Private.ForeverCompare.Open() end\n'
         '            statesParameter = prototype.statesParameter;\n'),
        # The watcher that tells unit triggers (Unit Characteristics, Health, Power, Cast, Threat) that the target, the focus or a
        # nameplate is another unit now goes by the GUID, which the game keeps secret for creatures in dungeons and raids
        # (SecretWhenUnitIdentityRestricted). It gave up there: what was shown of the last target stayed until some event of the
        # new one came, and a GUID that was secret as the watching began silenced that unit for good. 0 stands for every secret
        # GUID now: somebody is there, but nobody can say who. So it may be another one each time, and the same one as any other
        # unit that is 0, which is what upstream's list of the units per GUID then says by itself: those that compare with this
        # unit ('Unit is Unit') are told as well, also when it was a creature and is a player or nobody now. (The GUID of a player
        # is secret only through a unit such as targettarget, and whether one of those is another unit is always secret there.)
        # Nobody is something else than 0: the game still says that a nameplate's unit exists while the plate goes, so a creature's
        # plate that goes must be told by this alone.
        ('      if  hasanysecretvalues(newGUID, oldGUID) then\n'
         '        return\n'
         '      end\n'
         '      if oldGUID ~= newGUID or oldUnitExists ~= unitExists then\n',
         '      -- Forever: in dungeons and raids the GUID of a creature is secret. 0 stands for it: somebody not known. It may always be\n'
         '      -- another one, and the same one as any other unit that is 0\n'
         '      if issecretvalue(newGUID) then newGUID = 0 end\n'
         '      if oldGUID ~= newGUID or oldUnitExists ~= unitExists or newGUID == 0 then\n'),
        # ... also for who is there as the watching begins, so that no secret GUID is ever kept
        ('  local guid = UnitGUID(unit)\n'
         '  watchUnitChange.trackedUnits[unit] = true\n'
         '  watchUnitChange.unitIdToGUID[unit] = M33kAuras.UnitExistsFixed(unit) and UnitGUID(unit)\n',
         '  local guid = UnitGUID(unit)\n'
         '  if issecretvalue(guid) then guid = 0 end -- Forever: somebody not known, see unitUpdate\n'
         '  watchUnitChange.trackedUnits[unit] = true\n'
         '  watchUnitChange.unitIdToGUID[unit] = M33kAuras.UnitExistsFixed(unit) and guid\n'),
    ],
    # Icon.lua (issue #4): the cooldown swipe of a time that began before the computer booted. Cooldown:SetCooldown wraps
    # a start below zero by 2^32 ms (GetCooldownTimes() reads 4154336696 ms for a start of -140630.6 s) and stands still
    # at the whole duration; SetCooldownFromExpirationTime starts the swipe at the boot and keeps the true end (1 ms and
    # 201369392 ms), so the countdown is right. The three places that set a timed swipe use it then.
    "M33kAuras/RegionTypes/Icon.lua": [
        ('-- WoW API\nlocal _G = _G\n',
         '-- WoW API\nlocal _G = _G\n\n-- Forever (issue #4): a start below zero - a cooldown or aura that began before the computer booted, as GetTime()\n-- counts from the boot - wraps by 2^32 ms (49.7 days) in Cooldown:SetCooldown, and the swipe then stands still at its\n-- whole duration ("4d" on a Mooncloth with 25 h left). SetCooldownFromExpirationTime keeps the true end (the game starts\n-- such a swipe at the boot instead), so the countdown is right. A start of zero or more is drawn as before.\nlocal function ForeverSetCooldown(cooldown, expirationTime, duration, modRate)\n  local start = expirationTime - duration\n  if start < 0 and cooldown.SetCooldownFromExpirationTime then\n    cooldown:SetCooldownFromExpirationTime(expirationTime, duration, modRate or 1)\n  else\n    cooldown:SetCooldown(start, duration, modRate)\n  end\nend\n'),
        ('      cooldown:SetCooldown(cooldown.expirationTime - cooldown.duration,\n                           cooldown.duration,\n                           cooldown.useCooldownModRate and cooldown.modRate or nil)\n',
         '      ForeverSetCooldown(cooldown, cooldown.expirationTime, cooldown.duration,\n                         cooldown.useCooldownModRate and cooldown.modRate or nil)\n'),
        ('        cooldown:SetCooldown(self.expirationTime - self.duration, self.duration,\n                             cooldown.useCooldownModRate and self.modRate or nil)\n',
         '        ForeverSetCooldown(cooldown, self.expirationTime, self.duration,\n                           cooldown.useCooldownModRate and self.modRate or nil)\n'),
        ('        cooldown:SetCooldown(cooldown.expirationTime - cooldown.duration,\n                             cooldown.duration,\n                             cooldown.useCooldownModRate and cooldown.modRate or nil);\n',
         '        ForeverSetCooldown(cooldown, cooldown.expirationTime, cooldown.duration,\n                           cooldown.useCooldownModRate and cooldown.modRate or nil);\n'),
    ],
    # RegionPrototype.lua: the anchors the options offer for an aura walk all its sub-elements and index their options
    # without a check, so a sub-element of a type this addon does not have (or with no type) broke the Display tab with
    # a Lua error. The import drops such sub-elements of foreign data now (ForeverImport.lua); this keeps any that are
    # already saved from breaking the options. Such a sub-element simply offers no anchors.
    "M33kAuras/RegionTypes/RegionPrototype.lua": [
        ('      subElementTypeCounter[subRegion.type] = (subElementTypeCounter[subRegion.type] or 0) + 1\n      local getAnchors = Private.subRegionOptions[subRegion.type].getAnchors\n      if getAnchors then\n',
         '      -- Forever: a sub-element of a type this addon does not have, or one with no type, has no options (and no\n      -- anchors): skipped. Only types with anchors are counted, which names them exactly as before.\n      local subRegionOptions = subRegion.type ~= nil and Private.subRegionOptions[subRegion.type] or nil\n      local getAnchors = subRegionOptions and subRegionOptions.getAnchors\n      if getAnchors then\n        subElementTypeCounter[subRegion.type] = (subElementTypeCounter[subRegion.type] or 0) + 1\n'),
    ],
    # Animations whose duration is a share of the progress ('% of Progress') compared and divided the amount the display follows. Health is
    # always secret and most power too, so that was a Lua error in every frame, and it ended the pass over all animations: those behind it
    # stood still as well. Such an animation stays at its beginning now, as one on a secret time does.
    "M33kAuras/Animations.lua": [
        ('        or (region.progressType == "static" and region.value < 0.01))\n    then\n',
         '        or (region.progressType == "static" and (hasanysecretvalues(region.value, region.total) or region.value < 0.01))) -- Forever: a secret amount\n    then\n'),
    ],
    # Circular Texture, Linear Texture and Stop Motion ('Progress') sub-elements that follow an amount, not a time. Health is always
    # secret and most power too, and these three calculated with them: a Lua error with every change. They stand still now, as
    # upstream's own Stop Motion display does (RegionTypes/StopMotion.lua:356).
    "M33kAuras/SubRegionTypes/CircularProgressTexture.lua": [
        ('      if progressData.progressType == "static" then\n        local progress = 0\n',
         '      if progressData.progressType == "static" then\n'
         '        if hasanysecretvalues(progressData.value, progressData.total) then return end -- Forever: no calculating with them\n'
         '        local progress = 0\n'),
    ],
    "M33kAuras/SubRegionTypes/LinearProgressTexture.lua": [
        ('      if progressData.progressType == "static" then\n        local progress = 0\n',
         '      if progressData.progressType == "static" then\n'
         '        if hasanysecretvalues(progressData.value, progressData.total) then return end -- Forever: no calculating with them\n'
         '        local progress = 0\n'),
    ],
    "M33kAuras/SubRegionTypes/StopMotion.lua": [
        ('      if progressData.progressType == "static" then\n        local progress = 0\n',
         '      if progressData.progressType == "static" then\n'
         '        if hasanysecretvalues(progressData.value, progressData.total) then return end -- Forever: no calculating with them\n'
         '        local progress = 0\n'),
    ],
    # The glow of a Progress Bar is started before it is hung on the bar, so without a size, and is left to the change of size that comes with its place. The game tells of
    # one only where the size is another than before: a bar that was edited, or imported over, went without its glow until a reload, unless a condition lit it again.
    "M33kAuras/SubRegionTypes/Glow.lua": [
        ('      parent:AnchorSubRegion(region, "area", data.anchor_area)\n',
         '      parent:AnchorSubRegion(region, "area", data.anchor_area)\n'
         '      if region.glow then region:SetVisible(true) end -- Forever: it had no size as it was started\n'),
    ],
    # The library takes the lines of a Pixel Glow and the sparks of an Autocast Shine out of one pool, and the sparks alone add their light to what lies behind them.
    # Lines made of former sparks did so too: a yellow glow on a pink border came out white.
    "M33kAuras/Libs/LibCustomGlow-1.0/LibCustomGlow-1.0.lua": [
        ('    tex:Hide()\n    tex:ClearAllPoints()\nend\nlocal GlowTexPool',
         '    tex:Hide()\n    tex:ClearAllPoints()\n'
         '    tex:SetBlendMode("BLEND") -- Forever: the sparks of an Autocast Shine have another\n'
         'end\nlocal GlowTexPool'),
    ],
    # DBM Timer and Boss Mod Timer with 'Message' or 'ID' ticked compare what DBM hands over with the option. DBM puts the game's names
    # into its texts, and a text made from a secret name is secret itself: comparing or searching it is a Lua error. Upstream leaves
    # such bars of BigWigs out altogether; here only the filter does not match, so a trigger without one still shows the bar.
    "M33kAuras/BossMods.lua": [
        ('    local v = self.bars[timerId]\n    if triggerId and triggerId ~= "" and triggerId ~= timerId then\n',
         '    local v = self.bars[timerId]\n'
         '    -- Forever: a filter on a text or an id that the game keeps secret matches nothing (comparing it is a Lua error)\n'
         '    if (message and message ~= "" and operator and issecretvalue(v.message)) or (spellId and spellId ~= "" and issecretvalue(v.spellId)) then\n'
         '      return false\n'
         '    end\n'
         '    if triggerId and triggerId ~= "" and triggerId ~= timerId then\n'),
    ],
    # Conditions on a time left also read the mod rate, whether the time is paused, and what is left of it then. Upstream asks
    # whether the time itself is secret; these three were tested and divided by as they are.
    "M33kAuras/Conditions.lua": [
        ('    local preambleString\n\n    if preamble then\n',
         '    -- Forever: a check of a time left also goes by these, and none of them can be tested or computed with while it is secret\n'
         '    local timerSecretCheck = ""\n'
         '    if cType == "timer" then\n'
         '      for _, property in pairs({ modRateProperty, pausedProperty, remainingProperty }) do\n'
         '        timerSecretCheck = timerSecretCheck .. string.format("not issecretvalue(state[" .. trigger .. "][%q]) and ", property)\n'
         '      end\n'
         '      stateVariableCheck = stateVariableCheck .. timerSecretCheck\n'
         '    end\n'
         '\n'
         '    local preambleString\n\n    if preamble then\n'),
        # ... and the time the condition is checked again at
        ('      recheckCode = "  nextTime = state[" .. trigger .. "] " .. andNotPaused\n',
         '      recheckCode = "  nextTime = state[" .. trigger .. "] and " .. timerSecretCheck .. "true " .. andNotPaused -- Forever: see above\n'),
        # 'Health (%) > 0' and the like count as met while the health is secret: for what the game cannot do, a condition with one goes by the rest
        # of its checks (ForeverCompare.lua, C.Alive)
        ('                  .. op .. v;\n      end\n    elseif (cType == "timer" and value and op) then\n',
         '                  .. op .. v;\n'
         '          if Private.ForeverCompare then check = Private.ForeverCompare.Alive(data, input, stateCheck, check) end -- Forever: health above 0\n'
         '      end\n    elseif (cType == "timer" and value and op) then\n'),
        # Health and resources: the game compares them, by what these checks answer to a stand-in with plain amounts (ForeverCompare.lua). They
        # are what stands in ret between the 'if' and here.
        ('  table.insert(ret, table.concat(recheckCode))\n',
         '  if Private.ForeverCompare then Private.ForeverCompare.Tests(data, ret) end -- Forever: the checks, for amounts the game compares\n'
         '  table.insert(ret, table.concat(recheckCode))\n'),
        # After every run of a display's conditions the game is asked again (also where it has none, but a filter on such an amount). And a
        # 'Show On: Always' icon with one alpha without the aura and another with it works out the second again: the first may be the same as
        # before. (Private.ForeverConditions, ForeverEngineAura.lua)
        ('  checkConditions[data.uid] = checkConditionsFunc;\n',
         '  -- Forever: told after every run (ForeverEngineAura.lua)\n'
         '  checkConditions[data.uid] = Private.ForeverConditions and Private.ForeverConditions(checkConditionsFunc, data) or checkConditionsFunc;\n'),
    ],
    "M33kAuras/M33kAuras.lua": [
        # 'Unit Name/Realm' looks the name up in a table. In dungeons and raids the game keeps the names of creatures secret
        # (SecretWhenUnitIdentityRestricted), and looking something up by a secret value is a Lua error. Such a name matches
        # nothing, as upstream has it for the Cast trigger's names (Prototypes.lua:9613) and for NPC ids (ParseStringCheck).
        ("    Check = function(self, name, realm)\n      if not name or not realm then\n",
         "    Check = function(self, name, realm)\n      if hasanysecretvalues(name, realm) then return false end -- Forever: creatures in dungeons and raids\n      if not name or not realm then\n"),
        ("  local currentErrorHandlerContext\n  local function waErrorHandler(errorMessage)\n",
         "  local currentErrorHandlerContext\n  local foreverSecretForwarded = {}   -- Forever: uid..context -> true once sent to BugSack\n  local function waErrorHandler(errorMessage)\n"),
        # The load options' own tests, written by ConstructFunction. They go by you alone, whose name, class and race the game does not
        # keep secret; should it ever, the display does not load, instead of a Lua error that stops the check for every display.
        ('        if test ~= "(test)" then\n',
         '        -- Forever: a value the game keeps secret cannot be tested (a Lua error), so it matches neither way\n'
         '        if test and arg.init == "arg" and not arg.test then\n'
         '          test = "(not issecretvalue("..name..") and "..test..")"\n'
         '        end\n'
         '\n'
         '        if test ~= "(test)" then\n'),
        ('  if UnitIsGroupLeader("player") then\n    raidMemberType = 1\n  end\n\n  if UnitIsGroupAssistant("player") then\n',
         '  if scrubsecretvalues(UnitIsGroupLeader("player")) then -- Forever: should they be secret, you are neither\n    raidMemberType = 1\n  end\n\n'
         '  if scrubsecretvalues(UnitIsGroupAssistant("player")) then\n'),
        # Texts that show a unit's name in its class colour ('%1.unit' and the like) read the unit's GUID as text to tell players from
        # creatures. Only creatures' GUIDs are secret.
        ('  return guid and guid:sub(1, 6) == "Player"\n',
         '  return guid and not issecretvalue(guid) and guid:sub(1, 6) == "Player" -- Forever: only a creature\'s GUID is secret\n'),
        ("    if data then\n      Private.AuraWarnings.UpdateWarning(data.uid, \"LuaError\", \"error\",\n        L[\"This aura has caused a Lua error.\"] .. \"\\n\" .. L[\"Install the addons BugSack and BugGrabber for detailed error logs.\"], true)\n      table.insert(juicedMessage, L[\"Lua error in Aura '%s': %s\"]:format(data.id, currentErrorHandlerContext or L[\"unknown location\"]))\n",
         "    -- Forever: custom code that reads a value the client keeps secret in combat is the aura's own\n    -- limit, not an addon bug. Say so once per aura, and send it to BugSack once per aura and place.\n    local secretCustom = data and Private.ForeverSecretCustomError\n      and Private.ForeverSecretCustomError(data, currentErrorHandlerContext, errorMessage)\n    if data then\n      if secretCustom then\n        Private.AuraWarnings.UpdateWarning(data.uid, \"ForeverSecretCode\", \"warning\", secretCustom, true)\n      else\n        Private.AuraWarnings.UpdateWarning(data.uid, \"LuaError\", \"error\",\n          L[\"This aura has caused a Lua error.\"] .. \"\\n\" .. L[\"Install the addons BugSack and BugGrabber for detailed error logs.\"], true)\n      end\n      table.insert(juicedMessage, L[\"Lua error in Aura '%s': %s\"]:format(data.id, currentErrorHandlerContext or L[\"unknown location\"]))\n      if secretCustom then table.insert(juicedMessage, secretCustom) end\n"),
        ("      GREMINDER:OnError(err,debugstack(2),currentErrorHandlerContext)\n    end\n    geterrorhandler()(err)\n",
         "      GREMINDER:OnError(err,debugstack(2),currentErrorHandlerContext)\n    end\n    if secretCustom then\n      local key = data.uid .. \"\\n\" .. tostring(currentErrorHandlerContext)\n      if foreverSecretForwarded[key] then return end\n      foreverSecretForwarded[key] = true\n    end\n    geterrorhandler()(err)\n"),
        # '/ea check' (ForeverCheck.lua), '/ea blind' (ForeverBlind.lua) and '/ea engine on|off' (the engine's /faengine)
        ('  elseif msg == "repair" then\n    StaticPopup_Show("M33kAuras_CONFIRM_REPAIR", nil, nil, {reason = "user"})\n',
         '  elseif msg == "check" and Private.ForeverCheck then\n    -- Forever: are the game\'s APIs the engine draws with all there in this build (ForeverCheck.lua)\n    Private.ForeverCheck.Run(args[1])\n  elseif msg == "blind" and Private.ForeverBlind then\n    -- Forever: which displays are blind in combat, and why (ForeverBlind.lua)\n    Private.ForeverBlind.Run(table.concat(args, " "))\n  elseif msg == "engine" and SlashCmdList.FOREVERENGINE then\n    -- Forever: the game\'s aura engine on or off (/faengine)\n    SlashCmdList.FOREVERENGINE(args[1] or "")\n  elseif msg == "repair" then\n    StaticPopup_Show("M33kAuras_CONFIRM_REPAIR", nil, nil, {reason = "user"})\n'),
        ('  print(L["/wa repair - Repair tool"])\n',
         '  print(L["/wa repair - Repair tool"])\n  print("/ea check - EverAuras on WoW: Forever: are the game\'s aura APIs all there (/ea check full: one line each)")\n  print("/ea blind - EverAuras on WoW: Forever: which of your displays are blind in combat, and why (/ea blind all: also those not loaded now; /ea blind <part of a name>)")\n  print("/ea engine on|off - EverAuras on WoW: Forever: let the game\'s aura engine draw auras (after /reload)")\n'),
    ],
    # Upstream d2465fd made 'Condition - Always active' the trigger of a new aura. The engine draws Aura triggers,
    # so EverAuras keeps the Aura trigger as the default (exactly f170ed7's stub; TriggerOptions.lua has the
    # 'Add Trigger' half). The stub is also validated into every aura on load: unchanged from 0.8.x.
    "M33kAuras/Types.lua": [
        ('      trigger = {\n        type = "unit",\n        event = "Conditions",\n        use_alwaystrue = true,\n      },\n      untrigger = {},\n',
         '      trigger = {\n'
         '        -- Forever: EverAuras draws Aura triggers through the game\'s aura engine; a new aura starts as one\n'
         '        type = "aura2",\n'
         '        names = {},\n'
         '        event = "Health",\n'
         '        subeventPrefix = "SPELL",\n'
         '        subeventSuffix = "_CAST_START",\n'
         '        spellIds = {},\n'
         '        unit = "player",\n'
         '        debuffType = "HELPFUL",\n'
         '      },\n'
         '      untrigger = {},\n'),
    ],
    # Saved data: EverAuras 0.8.10-0.8.17 took internalVersion 90 early (so M33kAuras exports would import) without
    # upstream's step 90 (5b8d9f7: the old Hardcore load check -> the Game Mode 'ruleset' load). Run that step once
    # more for auras at 90 that never went through it, told apart by the marker every Modernize sets since 9956a92.
    # Each converted aura is named in chat (ForeverImport.lua).
    "M33kAuras/Modernize.lua": [
        ("  if data.internalVersion < 90 and data.load then\n"
         "    local load = data.load\n"
         "    if load.use_hardcore ~= nil and load.use_ruleset == nil and load.ruleset == nil then\n",
         "  -- Forever: auras saved by EverAuras before it moved onto this upstream already carry internalVersion\n"
         "  -- 90 (taken early, so that exports from upstream would import), but that build never ran the step below,\n"
         "  -- so their load data can still hold the old Hardcore check (from Classic Era imports; the option was\n"
         "  -- hidden and ignored on Forever). They are the auras at 90 without internalVersionM33kAuras, which\n"
         "  -- every Modernize sets since 9956a92: run the step once for them too. Changes nothing on data that\n"
         "  -- went through it already.\n"
         "  local foreverMissed90 = data.internalVersion == 90 and data.internalVersionM33kAuras == nil\n"
         "  if (data.internalVersion < 90 or foreverMissed90) and data.load then\n"
         "    local load = data.load\n"
         "    if load.use_hardcore ~= nil and load.use_ruleset == nil and load.ruleset == nil then\n"
         "      if foreverMissed90 and Private.ForeverNoteRulesetMigration then\n"
         "        Private.ForeverNoteRulesetMigration(data.id, load.use_hardcore)\n"
         "      end\n"),
    ],
    # Import/export through the client's own Deflate (upstream a575cd0): never encode an error message as an
    # export string, and a decompress that answers nothing (documented MayReturnNothing) gives the message.
    "M33kAuras/Transmission.lua": [
        ("    ok, compressed = pcall(C_EncodingUtil.CompressString, serialized, Enum.CompressionMethod.Deflate)\n    if ok then\n",
         "    ok, compressed = pcall(C_EncodingUtil.CompressString, serialized, Enum.CompressionMethod.Deflate)\n"
         "    -- Forever: never encode an error message (or nothing) as an export string; LibDeflate is still loaded\n"
         "    if not ok or type(compressed) ~= \"string\" then\n"
         "      ok, compressed = true, LibDeflate:CompressDeflate(serialized, configForDeflate)\n"
         "    end\n"
         "    if ok then\n"),
        ("    ok, decompressed = pcall(C_EncodingUtil.DecompressString, decoded, Enum.CompressionMethod.Deflate)\n    if not(ok) then\n",
         "    ok, decompressed = pcall(C_EncodingUtil.DecompressString, decoded, Enum.CompressionMethod.Deflate)\n"
         "    -- Forever: the API is documented as MayReturnNothing; a bad string must give the message, not a Lua error\n"
         "    if not(ok) or type(decompressed) ~= \"string\" then\n"),
        # Aura strings from ForeverAuras (data version 91, their own aura trigger) are brought onto this
        # addon's data in place, before the version check below and before PreAdd (ForeverImport.lua).
        ("  local highestVersion = data.internalVersion or 0\n",
         "  -- Forever: aura strings from ForeverAuras are brought onto this addon's data first (ForeverImport.lua)\n"
         "  if Private.ForeverImport and Private.ForeverImport.AdoptForeign then\n"
         "    local ok, err = pcall(Private.ForeverImport.AdoptForeign, data, children)\n"
         "    if not ok then geterrorhandler()(err) end\n"
         "  end\n"
         "  local highestVersion = data.internalVersion or 0\n"),
    ],
}

# TOC line insertions: (relative toc path, anchor, replacement)
TOC_HUNKS = [
    ("M33kAuras/M33kAuras.toc", "DiscordList.lua\n", "DiscordList.lua\nForeverEngineAura.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverEngineAura.lua\n", "ForeverEngineAura.lua\nForeverManaRegen.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverManaRegen.lua\n", "ForeverManaRegen.lua\nForeverGate.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverGate.lua\n", "ForeverGate.lua\nForeverCompare.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverCompare.lua\n", "ForeverCompare.lua\nForeverImport.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverImport.lua\n", "ForeverImport.lua\nForeverGlow.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverGlow.lua\n", "ForeverGlow.lua\nForeverDispelData.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverDispelData.lua\n", "ForeverDispelData.lua\nForeverCheck.lua\n"),
    ("M33kAuras/M33kAuras.toc", "ForeverCheck.lua\n", "ForeverCheck.lua\nForeverBlind.lua\n"),
    ("M33kAurasOptions/M33kAurasOptions.toc", "\nRegionOptions\\ProgressTexture.lua\n",
     "\nRegionOptions\\ProgressTexture.lua\nForeverEngineAuraOptions.lua\n"),
]

# New files: (source basename in tools/forever_files, relative destination)
NEW_FILES = [
    ("ForeverEngineAura.lua", "M33kAuras/ForeverEngineAura.lua"),
    ("ForeverGate.lua", "M33kAuras/ForeverGate.lua"),
    ("ForeverCompare.lua", "M33kAuras/ForeverCompare.lua"),
    ("ForeverImport.lua", "M33kAuras/ForeverImport.lua"),
    ("ForeverManaRegen.lua", "M33kAuras/ForeverManaRegen.lua"),
    ("ForeverGlow.lua", "M33kAuras/ForeverGlow.lua"),
    ("ForeverDispelData.lua", "M33kAuras/ForeverDispelData.lua"),
    ("ForeverCheck.lua", "M33kAuras/ForeverCheck.lua"),
    ("ForeverBlind.lua", "M33kAuras/ForeverBlind.lua"),
    ("ForeverEngineAuraOptions.lua", "M33kAurasOptions/ForeverEngineAuraOptions.lua"),
]

# Markers that must exist afterwards, per relative file. Every hunk above has one: where upstream has changed an anchor, the patches only
# say so and go on, and it is the missing marker that stops the build.
CHECKS = {
    "M33kAuras/BuffTrigger2.lua": ["Not engine-driven because: ", "/ea blind lists every display like this.",
        "ForeverEngine.PrepareTriggerInfo",
        "if issecretvalue(class) or not triggerInfo.class[class] then",
        "elseif triggerInfo.engineDelegated then",
        "return UpdateDelegatedState(time, triggerInfo, triggerStates)",
        "expirationTime = triggerInfo.engineAbsent and math.huge or nil",
        "    if not triggerInfo.auranames and not triggerInfo.auraspellids then name = \"\" end\n",
        "if unitExists or unitExistScanFunc[unit] then",
        "elseif triggerInfo.groupTrigger and not triggerInfo.engineDelegated then",
        "  if triggerInfo.groupTrigger and not triggerInfo.engineDelegated then -- Forever: nothing to recheck",
        "local function SafeForEachAura(unit, filter, maxCount, func, usePackedAura)\n  if not C_Secrets.ShouldAurasBeSecret() then",
        "missingCountFuncs[info.matchCountFunc]",
        "-- Forever: a display on this one member is asked again too, as the member may just have left\n        if unitExistScanFunc[unit] then"],
    "M33kAuras/Prototypes.lua": ["local durationObject = M33kAuras.GetGCDDurationObject()",
        '    progressType = "static", -- Forever: with conditions on it, which the game compares\n',
        'text = "The game keeps health secret from addons, for every unit and at all times. Filters and conditions',
        "-- Forever: health is always secret, and the game compares it (ForeverCompare.lua)",
        'desc = "The game compares it, and the display shows only while this holds.", -- Forever',
        'use Health (%) for them.", -- Forever',
        'desc = "The game keeps it secret for creatures: this filter lets them through',
        "\\nWhile it is secret, the game itself compares it for the filters and the conditions",
        'name = "power",\n        desc = "|cffffd200" .. L["Secret values"] .. "|r\\nWhile it is secret, the game compares',
        'name = "percentpower",\n        desc = "|cffffd200" .. L["Secret values"] .. "|r\\nWhile it is secret, the game compares',
        'name = "deficit",\n        desc = "|cffffd200" .. L["Secret values"] .. "|r\\nWhile it is secret, the game compares',
        'name = "durationObject", -- Forever: the global cooldown while its times are secret',
        "if Private.ExecEnv.IsSpellKnown(spell, pet) then",
        "return Private.ExecEnv.IsSpellKnown(baseSpell, pet)",
        "local specificUnitCheck = unit == %q or Private.ExecEnv.UnitIsUnit(%q, unit)",
        'test = "not issecretvalue(unitisunit) and unitisunit", -- Forever',
        "local matches, known = Private.ExecEnv.UnitIsUnit(needle, state.unit)\n",
        'test = "spellname and C_Spell.IsCurrentSpell(spellname)";',
        "local ready = M33kAuras.IsSpellReady(effectiveSpellId) == true",
        'return M33kAuras.GetDurationObjectValue(remaining, "remaining", formatter)',
        "if data and hasanysecretvalues(data.locType, data.lockoutSchool, data.spellID, data.startTime, data.duration) then",
        'name = "secretValuesDescription", -- Forever',
        'test = "inverse ~= show and not (inverse and unknown)"',
        "(not isSecret and startTime and (startTime > 0 or startTime < 0 and not paused) and not gcdCooldown)",
        'showOnCheck = "(isSecret and isKnown and isReady ~= true) or ',
        'showOnCheck = "(isSecret and isKnown and isReady == true) or ',
        'if state and state.show and state.progressType == "durationObject" then\n            if state.isReady == nil then return false end\n',
        "local isKnown = not isSecret or ignoreSpellKnown or M33kAuras.IsSpellKnownIncludingPet(effectiveSpellId)",
        "          elseif isReady ~= nil then\n            charges = isReady and isKnown and 1 or 0;\n",
        "if issecretvalue(charges) or charges == nil then return false end",
        "if not issecretvalue(total) then -- Forever: no math.max on a secret value",
        "if not issecretvalue(total) then -- Forever: secret for everybody but you and your pet",
        'ret = ret .. "if castIsSecret then return false end\\n"',
        "if issecretvalue(status) or status == nil then aggro = status else aggro = status == 2 or status == 3 end",
        "init = \"extraUnit ~= '' and Private.ExecEnv.UnitIsUnit(unit, extraUnit)\", -- Forever"],
    # what the engine reads there: one message per severity, by key, and the title and icon that go with it
    "M33kAuras/AuraWarnings.lua": ["foreverAll = warnings, -- Forever", "    warnings[uid][key] = {\n      severity = severity,\n      message = message\n    }\n",
        "    results[warning.severity] = {\n      icon = icons[warning.severity],\n"],
    "M33kAurasOptions/AceGUI-Widgets/AceGUIWidget-M33kAurasDisplayButton.lua": ["warning.tab or tabsForWarning[warning.key]",
        "local warnings = OptionsPrivate.Private.AuraWarnings.GetAllWarnings(uid)"],
    "M33kAuras/Init.lua": ["M33kAurasSaved.migrationDisabled = true"],
    "M33kAuras/Animations.lua": ['region.progressType == "static" and (hasanysecretvalues(region.value, region.total) or region.value < 0.01)'],
    "M33kAuras/SubRegionTypes/CircularProgressTexture.lua": ["if hasanysecretvalues(progressData.value, progressData.total) then return end -- Forever"],
    "M33kAuras/SubRegionTypes/LinearProgressTexture.lua": ["if hasanysecretvalues(progressData.value, progressData.total) then return end -- Forever"],
    "M33kAuras/SubRegionTypes/StopMotion.lua": ["if hasanysecretvalues(progressData.value, progressData.total) then return end -- Forever"],
    "M33kAuras/SubRegionTypes/Glow.lua": ["if region.glow then region:SetVisible(true) end -- Forever: it had no size as it was started"],
    "M33kAuras/Libs/LibCustomGlow-1.0/LibCustomGlow-1.0.lua": ['tex:SetBlendMode("BLEND") -- Forever'],
    "M33kAuras/BossMods.lua": ['if (message and message ~= "" and operator and issecretvalue(v.message)) or '],
    "M33kAuras/Conditions.lua": ["stateVariableCheck = stateVariableCheck .. timerSecretCheck\n",
        '"] and " .. timerSecretCheck .. "true " .. andNotPaused -- Forever', "Private.ForeverConditions(checkConditionsFunc, data)",
        "if Private.ForeverCompare then Private.ForeverCompare.Tests(data, ret) end -- Forever",
        "Private.ForeverCompare.Alive(data, input, stateCheck, check) end -- Forever"],
    "M33kAuras/RegionTypes/DynamicGroup.lua": ["Private.ForeverCompare.Grow(data, region.growFunc, createGrowFunc) end -- Forever", "not Private.ForeverCompare.OnlyMaybe(self.sortedChildren)"],
    "M33kAuras/RegionTypes/Group.lua": ["not (Private.ForeverCompare and Private.ForeverCompare.GroupMaybe(data)) then"],
    "M33kAuras/BaseRegions/Texture.lua": ['if type(b) == "number" then self.texture:SetDesaturation(b) return end -- Forever'],
    "M33kAuras/BaseRegions/StopMotion.lua": ['if type(b) == "number" then self.texture:SetDesaturation(b) return end -- Forever'],
    "M33kAuras/BaseRegions/LinearProgressTexture.lua": ['if type(desaturate) == "number" then self.texture:SetDesaturation(desaturate) return end -- Forever'],
    "M33kAuras/BaseRegions/CircularProgressTexture.lua": ['if type(desaturate) == "number" then self.textures[i]:SetDesaturation(desaturate) -- Forever'],
    "M33kAuras/RegionTypes/ProgressTexture.lua": ['if type(b) == "number" then self.secretTexture:SetDesaturation(b) else',
        'if type(self.desaturateForeground) == "number" then texture:SetDesaturation(self.desaturateForeground) -- Forever'],
    "M33kAuras/M33kAuras.lua": ["local internalVersion = 90\n",
        'if test and arg.init == "arg" and not arg.test then\n          test = "(not issecretvalue("..name..") and "..test..")"\n',
        'if scrubsecretvalues(UnitIsGroupLeader("player")) then -- Forever',
        'return guid and not issecretvalue(guid) and guid:sub(1, 6) == "Player"',
        '      if M33kAuras.IsForever() then\n        shouldBeLoaded = loadFunc and loadFunc("ScanForLoads_Auras",',
        "Private.ForeverSecretCustomError(data, currentErrorHandlerContext, errorMessage)",
        'Private.ForeverBlind.Run(table.concat(args, " "))',
        "  local foreverSecretForwarded = {}   -- Forever", "if foreverSecretForwarded[key] then return end",
        'print("/ea blind - EverAuras on WoW: Forever',
        "Private.ForeverCheck.Run(args[1])",
        "if hasanysecretvalues(name, realm) then return false end -- Forever: creatures in dungeons and raids"],
    "M33kAuras/Compatibility.lua": ["Private.ExecEnv.IsSpellKnown = function(spellID, isPet)",
        "Private.ExecEnv.GetWeaponEnchantInfo = function()"],
    "M33kAuras/AuraEnvironment.lua": ["compat.GetSpellInfo = function(spell)",
        "if fn and _G[name] == nil and overridden[name] == nil then overridden[name] = fn end",
        'overridden["M33k" .. "Auras"] = overridden["M33k" .. "Auras"] or FakeM33kAuras',
        'overridden.ForeverAuras = overridden.ForeverAuras or FakeM33kAuras'],
    "M33kAuras/GenericTrigger.lua": ["    if compare and compare[name] or trigger.event == \"Health\" and M33kAuras.IsForever() and not Private.ForeverCompare then\n",
        "            if Private.ForeverCompare then Private.ForeverCompare.Open(data, triggernum) end -- Forever: see singleTest\n",
        "  local foreverGCD = {} -- Forever", "  local foreverCooling = { running = {} } -- Forever",
        "foreverGCD.object = C_Spell.GetSpellCooldownDuration(GCD_SPELLID)",
        "    if GetTime() - (foreverGCD.sent or 0) > 1 then gcdSpellName, gcdSpellIcon = nil, nil end\n",
        "          foreverGCD.ForgetSpell()\n", "      foreverGCD.ForgetSpell() -- Forever\n",
        "          foreverGCD.sent = GetTime() -- Forever",
        "if(gcdStart or wasSecret) then -- Forever: wasSecret",
        "function M33kAuras.GetGCDDurationObject()",
        "    CheckGCD(not fromCooldownEvent); -- Forever",
        "      foreverCooling.Watch(effectiveSpellId) -- Forever: added in a fight",
        "      foreverCooling.Watch(effectiveSpellId) -- Forever\n",
        "  function foreverCooling.Runs(id, isActive)\n", "  function foreverCooling.Watch(id)\n", "  function foreverCooling.Look()\n",
        "      if isReady ~= nil then self.readyState[id] = isReady end -- Forever",
        "    if unit == frame.unit or Private.ExecEnv.UnitIsUnit(unit, frame.unit) -- Forever",
        "local getLoC = (C_Spell and C_Spell.GetSpellLossOfControlCooldown)",
        "= Private.ExecEnv.GetWeaponEnchantInfo();",
        'arg.type == "multiselect") then\n    test = "(not issecretvalue("..name..") and "..test..")"\n  end\n',
        'local turned = string.match(arg.init, "^not ([%w_.]+%b())$");',
        "nameplateTargets[unit] = not issecretvalue(targetGUID) and (targetGUID or true)",
        "if issecretvalue(unit) then unit = frame.unit end",
        "return scrubsecretvalues(_G.GetHaste()) or 0",
        "if maxRank and C_Spell.IsCurrentSpell(maxRank) then",
        'if M33kAuras.IsRetail() or M33kAuras.IsForever() then\n        tenchFrame:RegisterEvent("WEAPON_ENCHANT_CHANGED")',
        "      startTime, duration, unifiedModRate = startTimeCooldown, durationCooldown, modRate\n\n      if (charges == nil) then",
        "elseif not fromCooldownEvent and previous and previous.ready ~= nil -- Forever: also what was readable a moment ago",
        "      if issecretvalue(newGUID) then newGUID = 0 end\n      if oldGUID ~= newGUID or oldUnitExists ~= unitExists or newGUID == 0 then\n",
        "  if issecretvalue(guid) then guid = 0 end -- Forever",
        "  watchUnitChange.unitIdToGUID[unit] = M33kAuras.UnitExistsFixed(unit) and guid\n"],
    "M33kAuras/RegionTypes/RegionPrototype.lua": ["local getAnchors = subRegionOptions and subRegionOptions.getAnchors"],
    "M33kAuras/RegionTypes/Icon.lua": ["local function ForeverSetCooldown(cooldown, expirationTime, duration, modRate)",
        '      ForeverSetCooldown(cooldown, cooldown.expirationTime, cooldown.duration,\n                         cooldown.useCooldownModRate and cooldown.modRate or nil)\n',
        '        ForeverSetCooldown(cooldown, self.expirationTime, self.duration,\n                           cooldown.useCooldownModRate and self.modRate or nil)\n',
        '        ForeverSetCooldown(cooldown, cooldown.expirationTime, cooldown.duration,\n                           cooldown.useCooldownModRate and cooldown.modRate or nil);\n'],
    "M33kAurasOptions/Cache.lua": ["return C_SpellBook.IsSpellKnown(spellID)",
        "function spellCache.ForeverSeedSpellbook()\n",
        "spellCache.ForeverSeedSpellbook() -- Forever: the player's own spells",
        "spellCache.ForeverSeedSpellbook() -- Forever: spells learned since the last build",
        "local minNames = M33kAuras.IsForever() and 5000 or 39000",
        "if IsTestBuild() and not M33kAuras.IsForever() then"],
    "M33kAurasOptions/AceGUI-Widgets/AceGUIContainer-M33kAurasTreeGroup.lua": ["1, .82, 0, 1, true) -- Forever: alpha before wrap"],
    "M33kAurasOptions/BuffTrigger2.lua": ["(best and best ~= \"\") and best or strtrim(v)",
                                          "pcall(spellCache.GetIcon, input)"],
    "M33kAuras/Types.lua": ["a new aura starts as one\n        type = \"aura2\","],
    "M33kAuras/Modernize.lua": ["local foreverMissed90 = data.internalVersion == 90 and data.internalVersionM33kAuras == nil"],
    "M33kAuras/Transmission.lua": ["if not ok or type(compressed) ~= \"string\" then",
                                   "if not(ok) or type(decompressed) ~= \"string\" then",
                                   "pcall(Private.ForeverImport.AdoptForeign, data, children)"],
    "M33kAurasOptions/TriggerOptions.lua": ["type = \"aura2\", -- Forever: Aura triggers are the ones"],
    "M33kAurasOptions/OptionsFrames/OptionsFrame.lua": ["local discordButton = addFooter(L[\"Discord\"]"],
    "M33kAuras/M33kAuras.toc": ["\nForeverEngineAura.lua\n", "\nForeverBlind.lua\n"],
    "M33kAurasOptions/M33kAurasOptions.toc": ["\nForeverEngineAuraOptions.lua\n"],
    "M33kAuras/ForeverEngineAura.lua": ["Private.ForeverEngine = Engine"],
    "M33kAuras/ForeverGlow.lua": ["Private.ForeverGlow = G"],
    "M33kAuras/ForeverDispelData.lua": ["Private.ForeverDispelData = {"],
    "M33kAuras/ForeverCheck.lua": ["Private.ForeverCheck = C"],
    "M33kAuras/ForeverBlind.lua": ["Private.ForeverBlind = B"],
    "M33kAurasOptions/ForeverEngineAuraOptions.lua": ["foreverEngineNotice"],
}
# The same for On Show and On Hide: what ForeverEngineAura.lua and ForeverEngineAuraOptions.lua wrap relies on the places of
# these arguments, on a condition giving no 'when', on who looks a function up each time, and on the keys of the icons.
for _file, _markers in {
    "M33kAuras/M33kAuras.lua": ["r, g, b, region, customCache, when, formatters)\n",
        "actions.b, region, {customFunc = customFunc}, when, formatters);",
        "function Private.HandleGlowAction(actions, region)\n",
        "    Private.UpdateSoundIcon(data)\n",
        'UpdateWarning(data.uid, "sound_action", "sound",', 'UpdateWarning(data.uid, "tts_action", "tts",'],
    "M33kAuras/RegionTypes/RegionPrototype.lua": [
        "options.b, self, {customFunc = options.message_custom}, nil, options.message_formaters);",
        "  Private.HandleGlowAction(options, self)\n", '      Private.PerformActions(data, "finish", region);\n'],
    "M33kAurasOptions/OptionsFrames/OptionsFrame.lua": ["        action = OptionsPrivate.GetActionOptions,\n"],
    "M33kAurasOptions/ActionOptions.lua": ['name = L["On Show"],\n        order = 0.5\n', 'name = L["On Hide"],\n        order = 20.5\n'],
    "M33kAurasOptions/ForeverEngineAuraOptions.lua": ["_foreverEngineNote"],
}.items():
    CHECKS.setdefault(_file, []).extend(_markers)


def rename(s):
    """Map an upstream-named string/path to the installed name, exactly as the build's rename step does
    (its guarded names, e.g. internalVersionM33kAuras, keep their spelling)."""
    import os, sys
    here = os.path.dirname(os.path.abspath(__file__))
    if here not in sys.path:
        sys.path.insert(0, here)
    from rename_to_everauras import rewrite
    return rewrite(s)
