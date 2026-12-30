--[[ ForeverCompare.lua - WoW: Forever. WeakAuras' own conditions and filters on health and resources, compared by the game.

Health is secret on Forever for every unit, and so are mana, rage, energy and focus, your own too: an addon may hand such a
number on to the game's drawing calls, but it may not compare it. So WeakAuras' checks on them (Conditions tab) are never met,
and its filters (Trigger tab) match nothing. But there is one comparison the game does for us: UnitHealthPercent and
UnitPowerPercent put the number through a curve of ours (C_CurveUtil) and answer with what the curve says there, secret again,
but fit for SetAlpha, SetVertexColor and SetDesaturation.

A property that hangs on one such number is a step function of it. We ask WeakAuras' own checks about one amount in every
stretch between two thresholds, with a stand-in for the trigger's state that has plain numbers in it, see which condition has
the word there, and make the steps of a curve out of the answers. So AND, OR, Else If, In Combat, times and other triggers mean
what they mean in WeakAuras, because WeakAuras says it. After every run of a display's conditions (every event of its unit
leads to one) the game is asked again.

  alpha           ForeverGate.lua (SetStep): with fades, range and 'Hide by the resource', two such numbers at most
  colours, grey   WeakAuras' own setters, with the game's numbers
  on / off        of a sub-element: on for good, and its frame's alpha does the rest
  a filter        its trigger counts as active while the unit is there, and the display's alpha is 0 where the filter says no (with
                  'Any Triggers' or a code of one's own: where that filter is what the display hangs on just then)

What takes no secret number stays as it was: sizes, places, words, pictures, sounds, messages, code. The Display tab says so
(ForeverEngineAura.lua, KIND). Loaded after ForeverGate.lua; Conditions.lua and GenericTrigger.lua look it up when they need it.
Brand-free: works in the upstream tree and after the rename step.
]]
local AddonName, Private = ...
local WA = _G[AddonName]
if not (WA and WA.IsForever and WA.IsForever()) then return end
if not Private then return end

local C = {}
Private.ForeverCompare = C
local engine = Private.ForeverEngine
local floor, ceil, abs, sort, concat, band, bor = math.floor, math.ceil, math.abs, table.sort, table.concat, bit.band, bit.bor
local function List(t) return type(t) == "table" and t or {} end

---------------------------------------------------------------------------- what cannot be read
-- the variables of the two triggers that hang on the hidden number, and what each of them says of it
local READS = {
  Health = { health = "amount", value = "amount", percenthealth = "percent", deficit = "deficit" },
  Power = { power = "amount", value = "amount", percentpower = "percent", deficit = "deficit" },
}
C.READS = READS
local FILTERS = { Health = { "health", "percenthealth", "deficit" }, Power = { "power", "percentpower", "deficit" } }
local GATED = { icon = true, aurabar = true, text = true, texture = true, progresstexture = true, empty = true, stopmotion = true }
-- whose highest amount of a resource may be read: yours and your pet's, and of a group's members, and of who they have as a target, where the game tells it (of a player)
local function Told(unit)
  unit = tostring(unit or "player"):lower()
  return unit == "player" or unit == "pet" or unit == "vehicle" or unit == "group"
    or unit:find("^party") ~= nil or unit:find("^raid") ~= nil
end

-- the event of a trigger whose number may be secret (combo points never are)
function C.Event(trigger)
  if type(trigger) ~= "table" or trigger.type ~= "unit" or not READS[trigger.event] then return nil end
  if trigger.event == "Power" and trigger.use_powertype and (trigger.powertype == 4 or trigger.powertype == 99) then return nil end
  return trigger.event
end

-- one hidden number, as far as the settings say (a druid's main resource is another one in every form)
local function Number(trigger, event)
  local unit = trigger.unit or "player"
  if event == "Health" then return "health " .. tostring(unit) end
  return ("power %s %s"):format(tostring(unit), tostring(trigger.use_powertype and trigger.powertype or "main"))
end
local function OptionNumber(data)                                     -- 'Hide by the resource'
  return ("power %s %s"):format(tostring(data.foreverPowerUnit or "player"), tostring(tonumber(data.foreverPowerType) or 0))
end

---------------------------------------------------------------------------- thresholds
local COMPARE = {
  ["<"] = function(a, b) return a < b end, ["<="] = function(a, b) return a <= b end,
  [">"] = function(a, b) return a > b end, [">="] = function(a, b) return a >= b end,
  ["=="] = function(a, b) return a == b end, ["~="] = function(a, b) return a ~= b end,
}
local UNDER = { ["<"] = true, [">="] = true, ["=="] = true, ["~="] = true }   -- the answer changes just below the number
local OVER = { [">"] = true, ["<="] = true, ["=="] = true, ["~="] = true }    -- ... just above it

local function Cut(kind, value, op)
  local at = tonumber(value)
  if not at or not COMPARE[op] then return nil end
  if kind == "deficit" then return { kind = kind, at = at, under = OVER[op], over = UNDER[op] } end      -- (less missing is more there)
  return { kind = kind, at = at, under = UNDER[op], over = OVER[op] }
end

-- The stretches between the thresholds, and where one goes over into the next (x1 to x2, parts of the whole). most: the highest amount, if it can be read. The
-- amounts are counted in tenths then, as the game keeps rage (WeakAuras gets 15 for 15.5), or in ones where tenths would be lost in the game's arithmetic, and
-- the change lies between two neighbours. If it cannot be read, only percentages can be asked about (and an amount of 0, which is 0 % of any), and the change lies
-- right beside the threshold.
local BESIDE = 0.0001
local function Stretches(cuts, most)
  local s = { n = 1, max = most, x1 = {}, x2 = {}, percent = {}, amount = {}, looks = {} }
  if most then
    local grain = most <= 40000 and 10 or 1
    local all, at, seen = most * grain, {}, {}
    local function Put(b)
      if b >= 0 and b < all and not seen[b] then seen[b] = true; at[#at + 1] = b end
    end
    for _, c in ipairs(cuts) do
      local under, over
      if c.kind == "percent" then
        local q = c.at / 100 * all
        local r = floor(q + 0.5)
        if abs(q - r) < 1e-4 then under, over = r - 1, r else under, over = floor(q), floor(q) end
      else
        local a = c.kind == "deficit" and most - c.at or c.at
        under, over = ceil(a - 1e-9) * grain - 1, (floor(a + 1e-9) + 1) * grain - 1
      end
      if c.under then Put(under) end
      if c.over then Put(over) end
    end
    sort(at)
    s.n = #at + 1
    for i = 1, s.n do
      local lo, hi = i > 1 and (at[i - 1] + 1) / grain or 0, i < s.n and at[i] / grain or most
      local v = floor((lo + hi) / 2)
      if v < lo then v = ceil(lo) end
      if v > hi then v = lo end
      s.amount[i], s.percent[i] = floor(v + 1e-9), v / most * 100
      if i < s.n then s.x1[i], s.x2[i] = (at[i] + 0.3) / all, (at[i] + 0.7) / all end
    end
  else
    local at = {}
    for _, c in ipairs(cuts) do
      if c.kind == "percent" then
        if c.under and c.at > 0 and c.at <= 100 then at[#at + 1] = { c.at, 0 } end
        if c.over and c.at >= 0 and c.at < 100 then at[#at + 1] = { c.at, 1 } end
      elseif c.kind == "amount" and (c.over and c.at == 0 or c.under and c.at == 1) then at[#at + 1] = { 0, 1 } end
    end
    sort(at, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] < b[2] end)
    for i = #at, 2, -1 do
      if at[i][1] == at[i - 1][1] and at[i][2] == at[i - 1][2] then table.remove(at, i) end
    end
    s.n = #at + 1
    for i = 1, s.n do
      local a, b = at[i - 1], at[i]
      if a and b then s.percent[i] = a[1] == b[1] and a[1] or (a[1] + b[1]) / 2
      elseif b then s.percent[i] = b[1] / 2
      elseif a then s.percent[i] = a[1] == 100 and 100 or (a[1] + 100) / 2
      else s.percent[i] = 50 end
      if b then
        local room = 1
        for _, other in ipairs(at) do
          if other[1] ~= b[1] then room = math.min(room, abs(other[1] - b[1]) / 100) end
        end
        local e = math.min(BESIDE, room / 6)
        if b[2] == 0 then s.x1[i], s.x2[i] = b[1] / 100 - 2 * e, b[1] / 100 - e
        else s.x1[i], s.x2[i] = b[1] / 100 + e, b[1] / 100 + 2 * e end
      end
    end
  end
  for i = 1, s.n do                                                    -- (a percentage that is a threshold is it to the last digit)
    for _, c in ipairs(cuts) do
      if c.kind == "percent" and abs(s.percent[i] - c.at) < 1e-6 then s.percent[i] = c.at end
    end
  end
  return s
end
C.Stretches, C.Cut = Stretches, Cut

-- the most a unit can have, where the game tells
local function Most(kind, unit, ptype)
  local most
  if kind == "health" then most = UnitHealthMax(unit) else most = UnitPowerMax(unit, ptype) end
  if type(most) == "number" and not issecretvalue(most) and most >= 1 then return most end
end

-- none at all is 0 whatever the maximum: a check that asks for no more than that needs none
local function Whether(kind, op, at) return kind == "amount" and (at <= 0 or at == 1 and (op == ">=" or op == "<")) end
C.Whether = Whether
-- what one check says in stretch k: percent, amount or deficit against its number; nil where only the maximum could tell, and that one is hidden too
local function Says(s, k, kind, op, at)
  local x
  if kind == "percent" then x = s.percent[k]
  elseif s.max then x = kind == "amount" and s.amount[k] or s.max - s.amount[k]
  elseif kind == "amount" and s.percent[k] == 0 then x = 0
  elseif Whether(kind, op, at) then x = 1 end
  if x then return COMPARE[op](x, at) end
end
-- the filters of a trigger in each stretch: s.f (an amount without a maximum: Health's lets it pass, as ever, a resource's does not)
local function Sift(s, entries, health)
  for _, e in ipairs(entries or {}) do
    s.f = s.f or {}
    for k = 1, s.n do
      local yes = Says(s, k, e.kind, e.op, e.at)
      if yes == nil then yes = health end
      s.f[k] = (yes and s.f[k] ~= 0) and 1 or 0
    end
  end
end
-- what the filters on one number (list: their triggers) say in every stretch: of the display (s.f), and of a trigger that may be inactive while it shows (s.off[h.n]).
-- says: the mix of the triggers, where not all of them have to be active; now: those that are, these ones as well
local function Settle(s, list, says, now)
  s.f = nil
  for _, h in ipairs(list) do
    if h.filter and not says then Sift(s, h.filter, h.kind == "health") end
    if h.own then
      local mine = { n = s.n, max = s.max, percent = s.percent, amount = s.amount }
      Sift(mine, h.own, h.kind == "health")
      s.off = s.off or {}
      s.off[h.n] = mine.f
    end
  end
  if not says then return end
  local f, hides = {}, false
  for k = 1, s.n do
    local mask = now
    for _, h in ipairs(list) do
      if h.filter and s.off[h.n][k] == 0 and band(mask, h.bit) ~= 0 then mask = mask - h.bit end
    end
    f[k] = says[mask] and 1 or 0
    hides = hides or f[k] == 0
  end
  s.f = hides and f or nil                                             -- (the others are enough: nothing to hide)
end
-- m[i][j]: an alpha for each pair of stretches of two numbers. One factor for each of them, if it is that (fa, fb: pairs a filter hides do not count); else nil
local function Factors(m, a, b, fa, fb)
  local top, ti, tj, as, bs = -1, 1, 1, {}, {}
  local function Seen(i, j) return not (fa and fa[i] == 0 or fb and fb[j] == 0) end
  for i = 1, a.n do
    for j = 1, b.n do
      if Seen(i, j) and m[i][j] > top then top, ti, tj = m[i][j], i, j end
    end
  end
  for i = 1, a.n do as[i] = m[i][tj] end
  for j = 1, b.n do bs[j] = top > 0 and m[ti][j] / top or 1 end
  for i = 1, a.n do
    for j = 1, b.n do
      if Seen(i, j) and abs(m[i][j] - as[i] * bs[j]) > 0.004 then return nil end
    end
  end
  return as, bs
end

---------------------------------------------------------------------------- filters (Trigger tab)
-- the number filters of a trigger that are ticked, read as GenericTrigger.lua does
local function Entries(trigger, event)
  local out
  for _, name in ipairs(FILTERS[event]) do
    local values = trigger["use_" .. name] and trigger[name]
    if type(values) == "table" then
      local ops = trigger[name .. "_operator"]
      for i, at in ipairs(values) do
        local op = type(ops) == "table" and ops[i] or "=="
        out = out or {}
        out[#out + 1] = { kind = READS[event][name], name = name, at = tonumber(at) or 0, op = COMPARE[op] and op or "==" }
      end
    end
  end
  return out
end
C.Entries = Entries

-- 'Required for Activation'. Whether the display shows only while every trigger is active
local function All(data, n)
  local how = data.triggers.disjunctive
  if how == nil or how == "all" or n == 1 and how == "any" then return true end
  local says = how == "custom" and engine and engine.LogicAnswers and engine.LogicAnswers(data)
  if not says then return false end
  for mask = 0, 2 ^ n - 1 do
    if (says[mask] and true or false) ~= (mask == 2 ^ n - 1) then return false end
  end
  return true
end

-- What it says of every mix of active triggers: mask -> yes or no. nil: a code nobody can work out, or an aura among them, which WeakAuras does not see in a fight
local function Logic(data, n)
  if n > 8 then return nil end
  for _, td in ipairs(data.triggers) do if List(List(td).trigger).type == "aura2" then return nil end end
  if data.triggers.disjunctive ~= "any" then return engine and engine.LogicAnswers and engine.LogicAnswers(data) or nil end
  local says = {}
  for mask = 0, 2 ^ n - 1 do says[mask] = mask > 0 end
  return says
end

-- whether the display never shows without this trigger
local function Needed(says, n, t)
  local bit = 2 ^ (t - 1)
  for mask = 0, 2 ^ n - 1 do if says[mask] and band(mask, bit) == 0 then return false end end
  return true
end

-- Whether triggers that are always active hold the display by themselves, and it is drawn from one of them ("drawn": it is not). (A Conditions trigger in which nothing
-- is ticked is always active too.)
local function Always(trigger)
  if not (engine and engine.Steady) or type(trigger) ~= "table" then return false end
  return engine.Steady(trigger) or trigger.event == "Conditions" and engine.Steady(setmetatable({ use_alwaystrue = true }, { __index = trigger })) or false
end
local function Held(data, n)
  local triggers, on = data.triggers, 0
  local how, drawn = triggers.disjunctive, triggers.activeTriggerMode
  if type(drawn) ~= "number" or drawn < 1 or drawn > n then drawn = 1 end
  for t = 1, n do if Always(List(triggers[t]).trigger) then on = on + 2 ^ (t - 1) end end
  if n < 2 or on == 0 then return false end
  if not Always(List(triggers[drawn]).trigger) then return false, how == "any" and "drawn" or nil end
  if how == "any" then return true end
  local says = how == "custom" and engine.LogicAnswers(data)
  if not says then return false end
  for mask = 0, 2 ^ n - 1 do if band(mask, on) == on and not says[mask] then return false end end
  return true
end

-- whether a display shows anything of the trigger it is drawn from: a progress, an icon, a text with % in it
local function Takes(data)
  local kind, from = data.regionType, tonumber(List(data.progressSource)[1]) or -1
  if (kind == "aurabar" or kind == "progresstexture" or kind == "icon" and data.cooldown) and from == -1 then return true end
  if (kind == "icon" or kind == "aurabar" and data.icon) and (tonumber(data.iconSource) or -1) == -1 then return true end
  if kind == "text" and tostring(data.displayText):find("%", 1, true) then return true end
  for _, sub in ipairs(List(data.subRegions)) do
    if List(sub).type == "subtext" and tostring(sub.text_text):find("%", 1, true) then return true end
  end
  return false
end

-- A filter on a resource whose trigger the display can do without: up to 1.4 that one was never active, and the display came and went with the others. If it counts as
-- active, WeakAuras shows the display all the time. That is right only where nothing goes by its coming and going, and where it takes nothing from a trigger behind it.
local function Quiet(data, t)
  local triggers = data.triggers
  for _, when in ipairs({ "start", "finish" }) do
    local own, moves = List(List(data.actions)[when]), List(List(data.animation)[when]).type
    if own.do_sound or own.do_message or own.do_glow or own.do_custom or moves and moves ~= "none" then return false end
  end
  for _, c in ipairs(List(data.conditions)) do
    for _, change in ipairs(List(type(c) == "table" and c.changes)) do
      if type(change) == "table" and engine and engine.COND_ACTIONS and engine.COND_ACTIONS[change.property or ""] then return false end
    end
  end
  local group = data.parent and WA.GetData(data.parent)
  if type(group) == "table" and group.regionType == "dynamicgroup" then return false end
  if type(triggers.activeTriggerMode) == "number" and triggers.activeTriggerMode > 0 then return true end
  for i = t + 1, #triggers do
    local other = List(List(triggers[i]).trigger)
    local alike = other.event == "Conditions" or C.Event(other) and not Private.multiUnitUnits[other.unit]
      and (not Takes(data) or Number(other, other.event) == Number(triggers[t].trigger, "Power"))
    if not alike then return false end
  end
  return true
end

-- Whether such a mix leaves the filters a say the game can work out: one that begins to hold never takes the display away (WeakAuras counts its trigger as active all the
-- time), and what two hidden numbers say together is a yes of each. sets: the bits of the filters on each number
local function Fits(says, n, sets)
  local one, two = sets[1], sets[2] or 0
  for mask = 0, 2 ^ n - 1 do
    local yes = says[mask] and true or false
    for i = 0, n - 1 do
      local bit = 2 ^ i
      if yes and band(one + two, bit) ~= 0 and band(mask, bit) == 0 and not says[mask + bit] then return false end
    end
    if two > 0 and yes ~= (says[bor(mask, one)] and says[bor(mask, two)] and true or false) then return false end
  end
  return true
end

-- The filters the game applies: trigger number -> its entries. Their triggers count as active while their unit is there, and the display is seen where the filters let it.
-- For a trigger over several units only where the display needs it and is drawn from it (else one of them would do); for amounts of a resource only where its maximum can
-- be read. One the display never shows without can hide it by itself, whatever a custom function makes of the others, an aura among them. Two hidden numbers can be put
-- together, 'Hide by the resource' is one of them. why[t]: what stands against it.
-- The second answer: filters that show and hide nothing, as the display is there anyway (Held). They say when their trigger is active, for the conditions. The third:
-- what the mix of the triggers says (Logic), where not all of them have to be active.
function C.Filters(data, why)
  local triggers = type(data) == "table" and data.triggers
  if type(triggers) ~= "table" then return nil end
  local found
  for t, td in ipairs(triggers) do
    local trigger = type(td) == "table" and td.trigger
    local event = C.Event(trigger)
    local entries = event and Entries(trigger, event)
    if entries then found = found or {}; found[t] = entries end
  end
  if not found then return nil end
  local n = #triggers
  local all, held, other, says, needs = All(data, n), false, nil, nil, nil
  if not all then
    held, other = Held(data, n)
    says = not held and Logic(data, n) or nil
    needs = says or not held and triggers.disjunctive == "custom" and engine and engine.LogicAnswers and engine.LogicAnswers(data) or nil
  end
  local drawn = triggers.activeTriggerMode
  if type(drawn) ~= "number" or drawn < 1 or drawn > n then drawn = 1 end
  local function Pick(mix)                                               -- mix: also those the display can do without
    local out, free, left, numbers, count = nil, nil, false, {}, 0
    if data.foreverPowerHide then numbers[OptionNumber(data)], count = true, 1 end
    for t = 1, n do
      local entries, no = found[t], nil
      if entries then
        local trigger = triggers[t].trigger
        local event, number, many = trigger.event, Number(trigger, trigger.event), Private.multiUnitUnits[trigger.unit]
        local needed = all or needs and Needed(needs, n, t)
        if held then no = many and "logic" or nil
        elseif not (needed or mix) or many and not needed then no = other or "logic"
        elseif not GATED[data.regionType] then no = "region"
        elseif many and drawn ~= t then no = "units"
        elseif event == "Power" and not needed and (other or not Quiet(data, t)) then no = other or "alone"
        elseif not numbers[number] and count >= 2 then no = "numbers" end
        if not no and event == "Power" and not Told(trigger.unit) then
          for _, e in ipairs(entries) do if e.kind ~= "percent" and not Whether(e.kind, e.op, e.at) then no = "maximum" end end
        end
        if why then why[t] = no and (why[t] or no) or nil end
        if no then left = true
        elseif held then
          free = free or {}
          free[t] = entries
        else
          if not numbers[number] then numbers[number], count = true, count + 1 end
          out = out or {}
          out[t] = entries
        end
      end
    end
    return out, free, left
  end
  local out, free, left = Pick(says)
  if not (says and out) then return out, free end
  local sets, of = {}, {}
  for t in pairs(out) do
    local number = Number(triggers[t].trigger, triggers[t].trigger.event)
    of[number] = of[number] or #sets + 1
    sets[of[number]] = (sets[of[number]] or 0) + 2 ^ (t - 1)
  end
  if not left and Fits(says, n, sets) then return out, nil, says end
  return (Pick(nil))                                                     -- (one that is left out may be what shows the display)
end

-- The triggers that count as active at every amount although the display may show where their filter says no: Health's, as ever, where the game does not apply it, the
-- free ones, and those of a mix. For the conditions such a trigger is active only where its filter says yes. trigger number -> its entries
local function Unapplied(data, filters, free, says)
  local own
  for t, td in ipairs(data.triggers) do
    local trigger = type(td) == "table" and td.trigger
    local mine = filters and filters[t]
    local entries = free and free[t] or says and mine or C.Event(trigger) == "Health" and not mine and Entries(trigger, "Health")
    if entries then own = own or {}; own[t] = entries end
  end
  return own
end

-- GenericTrigger.lua asks while it makes a trigger's function: C.open says which of its filters let a hidden number through (nil: none). Health's always do, as
-- they were always skipped; Power's only where the game answers for them, else the trigger is never active, as before.
local HEALTH = { health = true, percenthealth = true, deficit = true, maxhealth = true }
local POWER = { power = true, percentpower = true, deficit = true }
function C.Open(data, t)
  C.open = nil
  local td = data and data.triggers[t]
  local event = td and C.Event(td.trigger)
  if event == "Health" then C.open = HEALTH
  elseif event == "Power" then
    local filters, free = C.Filters(data)
    if filters and filters[t] or free and free[t] then C.open = POWER end
  end
end

---------------------------------------------------------------------------- the plan of a display: once per Add
-- which property goes by what. on -> the alpha of the same sub-element
local SWITCH = {
  border_visible = "border_alpha", textureVisible = "texture_alpha", stopmotionVisible = "stopmotion_alpha", linearTextureVisible = "linearTexture_alpha",
  circularTextureVisible = "circularTexture_alpha", text_visible = "text_alpha", tick_visible = "tick_alpha", glow = false,
}
C.SWITCH = SWITCH
local GREY = {
  desaturate = true, desaturateForeground = true, desaturateBackground = true, textureDesaturate = true, stopmotionDesaturate = true,
  linearTextureDesaturate = true, circularTextureDesaturate = true,
}

-- a value as the numbers its setter gets
local function Numbers(kind, v)
  if kind == "color" then
    v = List(v)
    return { tonumber(v[1]) or 1, tonumber(v[2]) or 1, tonumber(v[3]) or 1, tonumber(v[4]) or 1 }
  elseif kind == "bool" then return v and 1 or 0 end
  return tonumber(v) or 0
end

local function Split(name)
  local sub, key = name:match("^sub%.(%d+)%.(.+)$")
  return tonumber(sub), key or name
end

-- how a property can take the game's number: "alpha" (ForeverGate.lua), "paint" (the display's own colour), "set" (its setter), "sub" (a sub-element's frame);
-- nil: not at all
local function Gradient(data)                                          -- (a gradient takes plain colours only: one that is on, or that a condition switches on)
  if data.enableGradient then return true end
  for _, c in ipairs(List(data.conditions)) do
    for _, change in ipairs(List(type(c) == "table" and c.changes)) do
      if type(change) == "table" and change.property == "enableGradient" and change.value then return true end
    end
  end
  return false
end
local function Carrier(data, name, property)
  local sub, key = Split(name)
  if sub then
    local kind = List(List(data.subRegions)[sub]).type
    if SWITCH[key] ~= nil then return "sub", "on" end
    if property.setter == "SetAlpha" then return kind ~= "submodel" and "sub" or nil, "alpha" end
    if property.type == "color" and key ~= "glowColor" or GREY[key] then return "set" end
  elseif name == "alpha" then
    return GATED[data.regionType] and "alpha" or nil
  elseif property.type == "color" and not property.arg1 then
    if property.setter == "SetBarColor2" then return nil end               -- (a gradient's other end)
    if property.setter ~= "Color" then return "set" end
    local main = List(List(data.animation).main)
    if main.type == "custom" and main.use_color then return nil end        -- (it runs all the time, from a colour we may not give it)
    return not (data.regionType == "aurabar" and Gradient(data)) and "paint" or nil
  elseif GREY[key] then return "set" end
  return nil
end

local function EachCheck(check, fn)
  if type(check) ~= "table" then return end
  if check.variable == "AND" or check.variable == "OR" then
    for _, c in ipairs(List(check.checks)) do EachCheck(c, fn) end
  elseif check.trigger and check.variable then fn(check) end
end
C.EachCheck = EachCheck

-- A check on health that holds for everybody who has any, such as 'Health (%) > 0'. Up to 1.4 there were no conditions on health, and such a check in an 'All of' was
-- left out: it hindered nothing. So WeakAuras' own function takes it as met while the health is hidden, for what the game cannot do for us (Conditions.lua), unless the
-- unit is dead, which is no secret. Not of a trigger whose filter may say no while the display shows (own, see Unapplied), nor of a resource (event "Power": whether
-- there is any of it): there only the game's side can tell.
local function Alive(data, check, own, event)
  if own and own[check.trigger] then return false end
  local td, at = type(check.trigger) == "number" and data.triggers[check.trigger], tonumber(check.value)
  event = event or "Health"
  local kind = at and td and C.Event(td.trigger) == event and READS[event][check.variable]
  if not kind or kind == "deficit" then return false end
  return (check.op == ">" or check.op == "~=") and at <= 0 or check.op == ">=" and at <= (kind == "amount" and 1 or 0)
end
function C.Alive(data, check, shown, code)
  local some = Alive(data, check, nil, "Power")
  if not some and not Alive(data, check) then return code end
  local value, at, own = ("state[%d][%q]"):format(check.trigger, check.variable), tonumber(check.value), some or not Alive(data, check, Unapplied(data, C.Filters(data)))
  local lives = not own and (at < 0 or at == 0 and check.op == ">=") and "true" or ("Private.ExecEnv.ForeverLives(state[%d], %s)"):format(check.trigger, tostring(own))
  return shown .. ("(issecretvalue(%s) and %s or not issecretvalue(%s) and (%s))"):format(value, lives, value, code)
end

-- what the conditions read of hidden numbers, condition by condition: { [n] = { [trigger] = true } }, with those before it in its Else If chain; other[n]: they
-- read something else too; firm[n]: more than whether somebody is alive. cuts: trigger -> its thresholds
local function Reading(data)
  local reads, other, cuts, any, firm = {}, {}, {}, false, {}
  local own = Unapplied(data, C.Filters(data))
  for n, c in ipairs(List(data.conditions)) do
    local r, o, f = {}, false, false
    if type(c) == "table" then
      if c.linked and n > 1 then
        for t in pairs(reads[n - 1]) do r[t] = true end
        o, f = other[n - 1], firm[n - 1]
      end
      EachCheck(c.check, function(check)
        local td = type(check.trigger) == "number" and data.triggers[check.trigger]
        local event = td and C.Event(td.trigger)
        local kind = event and READS[event][check.variable]
        local cut = kind and Cut(kind, check.value, check.op)
        if cut or own and own[check.trigger] then                        -- (whatever it asks of such a trigger: there is an answer only while that one is active)
          r[check.trigger], any = true, true
          cuts[check.trigger] = cuts[check.trigger] or {}
          if cut then table.insert(cuts[check.trigger], cut) end
          f = f or not Alive(data, check, own)
        end
        if not cut then o = true end
      end)
    end
    reads[n], other[n], firm[n] = r, o, f
  end
  return reads, other, cuts, any, firm
end

-- what a condition plays, sends or lights on another frame, and the region's own function for it (Calmly)
local LOUD = { sound = "SoundPlay", chat = "SendChat", glowexternal = "GlowExternal" }

-- plan = { uid, list: the triggers that count, things: the properties that hang on hidden numbers, ... }, or nil; no: name -> why the game cannot do that one
local function MakePlan(data)
  if type(data) ~= "table" or type(data.triggers) ~= "table" or #data.triggers == 0 then return nil end
  local filters, free, says = C.Filters(data)
  local own = Unapplied(data, filters, free, says)
  local reads, other, cuts, any, firm = Reading(data)
  if not (filters or any) then return nil end
  local plan = { uid = data.uid, id = data.id, list = {}, things = {}, no = {}, filters = filters or {}, says = says, count = #data.triggers, stretches = {} }
  for t in pairs(own or {}) do                                           -- (Away)
    if data.triggers[t].trigger.event == "Power" and not (says and Needed(says, plan.count, t)) then plan.away = plan.away or {}; plan.away[#plan.away + 1] = t end
  end

  -- every property the conditions change: by[n]: what condition n makes of it (the last change in it counts)
  local all, order, given = {}, {}, {}
  if any then
    local properties = Private.GetProperties(data)
    local function Property(name)
      local p = all[name]
      if not p then
        local sub, key = Split(name)
        local at, saved = properties[name], nil
        if sub then saved = List(List(data.subRegions)[sub])[key]
        elseif name ~= key or not name:find(".", 1, true) then saved = data[name] end
        p = { name = name, key = key, sub = sub, setter = at and at.setter, type = at and at.type, by = {}, reads = {}, still = true }
        p.base = Numbers(p.type, saved == nil and (key:find("_alpha$") and 1) or saved)
        all[name], order[#order + 1] = p, name
      end
      return p
    end
    for n, c in ipairs(List(data.conditions)) do
      for _, change in ipairs(List(type(c) == "table" and c.changes)) do
        local name = type(change) == "table" and change.property
        local at = name and properties[name]
        if at and at.type and at.setter then
          if at.valueFromBoolean or at.colorFromBoolean then                 -- (WeakAuras' own way for a secret yes or no: that property is left to it)
            local sub = Split(name)
            given[at.baseProperty and (sub and not at.baseProperty:find("^sub%.") and ("sub.%d.%s"):format(sub, at.baseProperty) or at.baseProperty) or name] = true
            if firm[n] then plan.no[name] = "boolean" end
          else
            local p = Property(name)
            p.by[n] = Numbers(at.type, change.value)
            for t in pairs(reads[n]) do p.reads[t] = true end
            if firm[n] then p.firm = true end
            if other[n] then p.still = false end
          end
        elseif at and at.action then
          if firm[n] then plan.no[name] = "action" end
        end
      end
    end

    -- those that hang on a hidden number, by what can carry them; on, off and alpha of one sub-element together
    local subs = {}
    for _, name in ipairs(order) do
      local p = all[name]
      if next(p.reads) then
        local how, part = Carrier(data, name, properties[name])
        if given[name] or not how then
          if p.firm then plan.no[name] = given[name] and "boolean" or "kind" end
        elseif how ~= "sub" then
          plan.things[#plan.things + 1] = { how = how, p = p, sub = p.sub, reads = p.reads, still = p.still, name = name }
        else
          local e = subs[p.sub]
          if not e then
            e = { how = "sub", sub = p.sub, reads = {}, still = true, name = name }
            subs[p.sub] = e
            plan.things[#plan.things + 1] = e
          end
          e[part] = p
        end
      end
    end
    for sub, e in pairs(subs) do
      -- (for a copy of it, see Copy: a still picture, which only goes on and off)
      if e.on then e.switch = { how = "sub", sub = sub, name = e.name, on = e.on, reads = e.on.reads, still = e.on.still } end
      if not e.alpha then
        local key = SWITCH[e.on.key]
        if key then e.alpha = Property(("sub.%d.%s"):format(sub, key)) end
      elseif not e.on then
        for on, key in pairs(SWITCH) do
          local name = ("sub.%d.%s"):format(sub, on)
          if key == e.alpha.key and all[name] then e.plainOn = true end            -- (WeakAuras goes on switching it itself)
        end
      end
      for _, p in pairs({ e.on or false, e.alpha or false }) do
        if p then
          for t in pairs(p.reads) do e.reads[t] = true end
          if not p.still then e.still = false end
        end
      end
    end
  end

  for _, c in ipairs(filters and List(data.conditions) or {}) do                -- (any of them: see Calmly)
    for _, change in ipairs(List(type(c) == "table" and c.changes)) do
      if type(change) == "table" and LOUD[change.property] then plan.loud = true end
    end
  end

  -- alpha: two hidden numbers at most, with those of the filters and of 'Hide by the resource'
  local numbers, count = {}, 0
  local function Add(number) if not numbers[number] then numbers[number], count = true, count + 1 end end
  if data.foreverPowerHide then Add(OptionNumber(data)) end
  for t in pairs(plan.filters) do Add(Number(data.triggers[t].trigger, data.triggers[t].trigger.event)) end
  for i = #plan.things, 1, -1 do
    local e = plan.things[i]
    local mine, each = 0, {}
    for t in pairs(e.reads) do
      local number = Number(data.triggers[t].trigger, data.triggers[t].trigger.event)
      if not each[number] then each[number], mine = true, mine + 1 end
    end
    if e.how == "alpha" then
      table.remove(plan.things, i)
      local asks = {}                                                    -- (condition -> whether it hangs on such a number)
      for n, r in ipairs(reads) do asks[n] = next(r) ~= nil end
      if engine and engine.AlphaPerSide and engine.AlphaPerSide(data) then
        plan.no[e.name] = "sides"
      elseif engine and engine.AuraSays and engine.AuraSays(data, asks) then
        plan.no[e.name] = "looks"
      else
        for number in pairs(each) do Add(number) end
        if count > 2 then plan.no[e.name] = "numbers" else plan.alpha = e end
      end
    elseif mine > 1 then                                                 -- (one colour for two hidden numbers: nothing multiplies them)
      plan.no[e.name] = "numbers"
      table.remove(plan.things, i)
    elseif e.how == "paint" then
      plan.paint = e
      -- 'Colour below a threshold' on another number has the word (Pass). (A unit's own resource may be the same one)
      local number = data.foreverPowerColor and (data.regionType == "icon" or data.regionType == "aurabar") and next(each)
      if number and number ~= OptionNumber(data) and not number:find(" main$") then plan.no[e.name] = "numbers" end
    end
  end
  sort(plan.things, function(x, y) return x.how ~= "paint" and y.how == "paint" end)      -- (last: the setters of other colours paint it again as it was)
  if not (next(plan.filters) or plan.alpha or #plan.things > 0) then return (next(plan.no) or plan.away) and plan or nil end

  -- the triggers that count, with their thresholds
  local used = {}
  for t in pairs(plan.filters) do used[t] = true end
  for t in pairs(plan.alpha and plan.alpha.reads or {}) do used[t] = true end
  for _, e in ipairs(plan.things) do for t in pairs(e.reads) do used[t] = true end end
  for t = 1, #data.triggers do
    if used[t] then
      local event = data.triggers[t].trigger.event
      local h = { n = t, bit = 2 ^ (t - 1), kind = event == "Health" and "health" or "power", cuts = cuts[t] or {}, filter = plan.filters[t], own = own and own[t] }
      h.amount, h.percent = event == "Health" and "health" or "power", event == "Health" and "percenthealth" or "percentpower"
      for _, f in ipairs(h.filter or h.own or {}) do h.cuts[#h.cuts + 1] = Cut(f.kind, f.at, f.op) end
      if plan.paint and data.foreverPowerColor and h.kind == "power" then                       -- 'Colour below a threshold', if it is on the same number
        h.cuts[#h.cuts + 1] = Cut("percent", math.min(math.max(tonumber(data.foreverPowerThreshold) or 30, 1), 99), "<")
      end
      plan.list[#plan.list + 1] = h
    end
  end
  plan.works = true
  plan.fades = List(List(data.animation).finish).type ~= "none" or nil        -- (it closes with an animation)
  return plan
end
C.MakePlan = MakePlan

-- what a property is with these conditions on: the last one that changes it has the word, else the Display tab
local function Value(p, active)
  local last, v = 0, p.base
  for n, value in pairs(p.by) do
    if n > last and active[n] then last, v = n, value end
  end
  return v, last
end

---------------------------------------------------------------------------- what the Display tab says of it
-- Whether an alpha that hangs on two hidden numbers is one factor of each, whatever else its conditions ask: every other check is tried both ways. nil: there are
-- too many of them to try, and nothing is said.
local ONE = { player = true, pet = true, target = true, focus = true }
local function Splits(data, plan)
  local e, of, two, by = plan.alpha, {}, {}, {}
  for _, read in ipairs({ true, false }) do                              -- (those the alpha reads, then others on the same number)
    for _, h in ipairs(plan.list) do
      local trigger = data.triggers[h.n].trigger
      local number = Number(trigger, trigger.event)
      if read and e.reads[h.n] and not by[number] then
        by[number] = #two + 1
        two[by[number]] = { cuts = {}, most = nil, list = {} }
      end
      local x = by[number] and (e.reads[h.n] and true or false) == read and two[by[number]]
      if x then
        of[h.n], x.list[#x.list + 1] = by[number], h
        for _, c in ipairs(h.cuts) do
          table.insert(x.cuts, c)
          if c.kind ~= "percent" and not x.most then                     -- (the unit's own maximum, else one like any other)
            local unit = trigger.unit or "player"
            x.most = ONE[unit] and Most(h.kind, unit, trigger.use_powertype and tonumber(trigger.powertype) or nil) or 10000
          end
        end
      end
    end
  end
  if #two ~= 2 then return true end
  for i, x in ipairs(two) do x.s = Stretches(x.cuts, x.most) end
  local cases, known, whole = {}, {}, 0                                  -- what the filters hide, in every mix of the other triggers
  for t in pairs(plan.filters) do whole = whole + 2 ^ (t - 1) end
  for now = plan.says and 0 or 2 ^ plan.count - 1, 2 ^ plan.count - 1 do
    if not plan.says or band(now, whole) == whole and plan.says[now] then
      for _, x in ipairs(two) do Settle(x.s, x.list, plan.says, now) end
      local fa, fb = two[1].s.f, two[2].s.f
      local key = (fa and concat(fa) or "") .. "/" .. (fb and concat(fb) or "")
      if not known[key] then known[key], cases[#cases + 1] = true, { a = fa, b = fb } end
    end
  end
  local a, b, at, conditions = two[1].s, two[2].s, {}, List(data.conditions)
  local free, count, tried = {}, 0, 0
  local function Name(c) return ("%s/%s/%s/%s"):format(tostring(c.trigger), tostring(c.variable), tostring(c.op), tostring(c.value)) end
  local function Hidden(c)
    local own = of[c.trigger]
    local kind = own and READS[data.triggers[c.trigger].trigger.event][c.variable]
    return kind and Cut(kind, c.value, c.op) and own, kind
  end
  for n, c in ipairs(conditions) do                                      -- (those of the conditions that change it, and of the ones before them in an Else If chain)
    local matters, i = e.p.by[n], n
    while not matters and type(conditions[i + 1]) == "table" and conditions[i + 1].linked do i = i + 1; matters = e.p.by[i] end
    EachCheck(matters and type(c) == "table" and c.check, function(check)
      local name = Name(check)
      if not Hidden(check) and not free[name] then free[name], count = 2 ^ count, count + 1 end
    end)
  end
  if count > 7 or a.n * b.n * 2 ^ count > 20000 then return nil end
  local function Finds(c)
    if type(c) ~= "table" then return nil end
    if c.variable == "AND" or c.variable == "OR" then
      local stop, any = c.variable == "OR", nil
      for _, sub in ipairs(List(c.checks)) do
        local y = Finds(sub)
        if y == stop then return stop end
        if y ~= nil then any = y end
      end
      return any
    end
    if not (c.trigger and c.variable) then return nil end
    local off = of[c.trigger] and two[of[c.trigger]].s.off
    if off and off[c.trigger] and off[c.trigger][at[of[c.trigger]]] == 0 then return c.variable == "show" and tonumber(c.value) == 0 end
    local own, kind = Hidden(c)
    if own then return Says(two[own].s, at[own], kind, c.op, tonumber(c.value)) end
    local mine = free[Name(c)]
    return mine and tried % (2 * mine) >= mine or false
  end
  local m, on = {}, {}
  for case = 0, 2 ^ count - 1 do
    tried = case
    for i = 1, a.n do
      m[i] = m[i] or {}
      for j = 1, b.n do
        at[1], at[2] = i, j
        wipe(on)
        local hit
        for n, c in ipairs(conditions) do
          hit = type(c) == "table" and c.linked and n > 1 and hit
          if not hit and type(c) == "table" and Finds(c.check) then on[n], hit = true, true end
        end
        m[i][j] = math.max(0, math.min(1, (Value(e.p, on))))
      end
    end
    for _, hides in ipairs(cases) do
      if not Factors(m, a, b, hides.a, hides.b) then return false end
    end
  end
  return true
end

-- In a mix a trigger with a filter counts as active while the display shows by another one. Whether the display takes what it shows (name, icon, progress) from it then:
-- "amount": where WeakAuras would show nothing of the kind; "other": where it would take that from another trigger; "one": it takes nothing, but another trigger makes
-- copies of the display, such as one for each of several units, and WeakAuras would show those; nil: it does not
local function InText(data, find)                                       -- (by a pattern)
  if data.regionType == "text" and tostring(data.displayText):find(find) then return true end
  for _, sub in ipairs(List(data.subRegions)) do
    if List(sub).type == "subtext" and tostring(sub.text_text):find(find) then return true end
  end
  return false
end
local function Drawn(data, t, says)
  local triggers, mode = data.triggers, data.triggers.activeTriggerMode
  if Needed(says, #triggers, t) then return nil end
  if InText(data, "%%{?" .. t .. "%.") then return "amount" end            -- (%1.p names it, whichever one the display is drawn from)
  if not Takes(data) then
    if type(mode) == "number" and mode > 0 and triggers[mode] then return nil end
    for i = t + 1, #triggers do
      local other = List(List(triggers[i]).trigger)
      if other.type ~= "custom" and engine and engine.MakesCopies and engine.MakesCopies(other) then return "one" end
    end
    return nil
  end
  local amount = (data.regionType ~= "icon" or InText(data, "%%")) and "amount" or nil      -- (the swipe of an icon shows none: Swipe)
  if type(mode) == "number" and mode > 0 and triggers[mode] then return mode == t and amount or nil end
  local mine = Number(triggers[t].trigger, triggers[t].trigger.event)
  for i = t + 1, #triggers do
    local other = List(List(triggers[i]).trigger)
    if other.event ~= "Conditions" and not (C.Event(other) and Number(other, other.event) == mine) then return "other" end
  end
  return #triggers > t and amount or nil
end

-- Whether WeakAuras' own function never finds condition n met, as all it could go by there is hidden from it. (The 0 of a unit without the resource is not.)
function C.Never(data, n)
  local own = Unapplied(data, C.Filters(data))
  local function Never(check, depth)
    if type(check) ~= "table" or depth > 20 then return false end
    if check.variable == "AND" or check.variable == "OR" then
      local each, all = check.variable == "AND", nil
      for _, c in ipairs(List(check.checks)) do
        local yes = Never(c, depth + 1)
        if yes and each then return true end
        all = all ~= false and yes
      end
      return not each and all or false
    end
    local td, at = type(check.trigger) == "number" and data.triggers[check.trigger], tonumber(check.value)
    local event = td and C.Event(td.trigger)
    if not (event and at and READS[event][check.variable] and COMPARE[check.op]) or Alive(data, check, own) then return false end
    return event == "Health" or not COMPARE[check.op](0, at)
  end
  return Never(List(List(data.conditions)[n]).check, 0)
end

-- Whether 'Hide by the resource' goes by another amount than the filter's (one). A filter without a Power Type asks for your main resource, which the option names: the
-- same, but for a druid, whose main one changes with the form.
local function Apart(data, one)
  if OptionNumber(data) == one then return false end
  return one ~= ("power %s main"):format(tostring(data.foreverPowerUnit or "player")) or select(2, UnitClass("player")) == "DRUID"
end

-- For the sentences on a trigger's filters and conditions (ForeverEngineAura.lua, KIND), by the saved data alone:
--   filters[t]  the game applies them; why[t]: why it cannot ("region", "logic", "drawn", "alone", "units", "numbers", "maximum"); free[t]: they are for the
--               conditions only (Held)
--   two         two amounts can hide the display: the filters ask for two, or for another one than 'Hide by the resource'
--   drawn(t)    what the display takes from a trigger of a mix while its filter says no (Drawn); mix(t): it is one of a mix, and the display also shows without it
--   reads[n]    the triggers whose hidden number condition n hangs on, with the ones before it in its Else If chain
--   no[name]    what the conditions were to change by such a number, and the game cannot: "kind", "boolean", "action", "numbers", "sides", "looks" or "apart"
--   hidden(check)  whether a check asks for such a number
function C.Reads(data) return (Reading(data)) end
function C.Judge(data)
  local j = { why = {}, no = {} }
  local filters, free, says = C.Filters(data, j.why)
  local own = Unapplied(data, filters, free, says)
  j.filters, j.free, j.reads = filters or {}, free or {}, Reading(data)
  local one
  for t in pairs(j.filters) do
    local number = Number(data.triggers[t].trigger, data.triggers[t].trigger.event)
    one = one or number
    if number ~= one then j.two = true end
  end
  if one and data.foreverPowerHide and Apart(data, one) then j.two = true end
  function j.drawn(t) return says and filters[t] and Drawn(data, t, says) or nil end
  function j.mix(t) return says and filters[t] and not Needed(says, #data.triggers, t) or false end
  function j.alive(check) return Alive(data, check, own) end             -- (one that WeakAuras' own function takes as met)
  function j.known(check)                                                -- (one that is right on a creature too, whose maximum is hidden)
    local td, at = type(check.trigger) == "number" and data.triggers[check.trigger], tonumber(check.value)
    local event = at and td and C.Event(td.trigger)
    return event and Whether(READS[event][check.variable], check.op, at) or false
  end
  function j.hidden(check)
    local td = type(check.trigger) == "number" and data.triggers[check.trigger]
    local event = td and C.Event(td.trigger)
    return event and READS[event][check.variable] and not j.alive(check) or false
  end
  local plan = MakePlan(data)
  if plan then
    j.no = plan.no
    if plan.alpha and Splits(data, plan) == false then j.no.alpha = "apart" end
  end
  return j
end

---------------------------------------------------------------------------- asking WeakAuras' own checks
local texts, plans = {}, {}                                           -- uid -> the checks as text; uid -> plan
function C.PlanOf(uid) return plans[uid] end

-- Conditions.lua, ConstructConditionFunction: ret holds the code so far, the last piece the end of the checks. They are taken once more for a function of our own:
-- no timers, no actions, no setters are in there.
function C.Tests(data, ret)
  texts[data.uid] = nil
  local _, _, _, any = Reading(data)
  if not any then return end
  for i = #ret, 1, -1 do
    if ret[i] == "  if (not hideRegion) then\n" then
      texts[data.uid] = concat(ret, "", i + 1)
      return
    end
  end
end

-- Custom Check, Range Check, Active and the like are functions, some of them the player's own code. While a display's conditions are gone through, each is called
-- once at the most, with WeakAuras' own states, and keeps its answer. In our own pass one that fails over a secret in them says no, and nobody is told: it is asked
-- there at every event, where WeakAuras, for which the check before it is never met, does not come to it at all.
local memo, memoOf, realOf = nil, nil, {}
local NONE = {}                                                       -- the state of a trigger that is not active for the conditions
local env = Private.ExecEnv or {}
-- (Alive: whether somebody has any health, or any of a resource, while it is hidden; in a stand-in the percentage that is asked about says it, else the game says who
-- is dead. own: only the stand-in)
function env.ForeverLives(state, own)
  local percent = state.percenthealth
  if type(percent) == "nil" then percent = state.percentpower end
  if type(percent) == "number" and not issecretvalue(percent) then return percent > 0 end
  return not own and not UnitIsDead(state.unit or "none")
end
local CallTest = env.CallCustomConditionTest
if CallTest then
  function env.CallCustomConditionTest(uid, number, state, ...)
    if not memo or memoOf ~= uid or state == NONE and not realOf.on then return CallTest(uid, number, state, ...) end
    if state == NONE then                                              -- (another answer than while it is active, and none to keep)
      local ok, says = pcall(List(List(env.conditionHelpers[uid]).customTestFunctions)[number], state, ...)
      return ok and not issecretvalue(says) and says or false
    end
    local known = memo[number]
    if type(known) == "nil" then
      if realOf.on then
        local ok, says = pcall(List(List(env.conditionHelpers[uid]).customTestFunctions)[number], state ~= nil and realOf[state] or state, ...)
        if ok then known = says end
      else known = CallTest(uid, number, state, ...) end
      if type(known) == "nil" then known = false end
      if memo then memo[number] = known end
    end
    if realOf.on and issecretvalue(known) then return false end       -- (one of the game's own secrets: no answer we could go by)
    return known
  end
end

-- the stand-ins: one per trigger, each looks up in the real state what it does not have itself
local stands, asked, busy, again = {}, {}, false, {}
local function Stand(t, state)
  local s = stands[t]
  if not s then
    s = setmetatable({}, {})
    stands[t] = s
  end
  wipe(s)
  getmetatable(s).__index = state
  realOf[s] = state
  asked[t] = s
  return s
end
local function Put(h, s, k)                                           -- stretch k of s in the stand-in of trigger h
  local stand = stands[h.n]
  stand[h.percent] = s.percent[k]
  if s.max then
    local amount = s.amount[k]
    stand[h.amount], stand.value, stand.deficit = amount, amount, s.max - amount
    if h.kind == "power" then stand.stacks = amount end
  else
    local none = s.percent[k] == 0 and 0 or nil                        -- (else the hidden one again)
    stand[h.amount], stand.value = none, none
  end
  local off = s.off and s.off[h.n]
  asked[h.n] = off and off[k] == 0 and NONE or stand
end
-- secret again, for the next number
local function Leave(ax)
  for _, h in ipairs(ax) do
    wipe(stands[h.n])
    asked[h.n] = stands[h.n]
  end
end

---------------------------------------------------------------------------- what is on a region
local recs = setmetatable({}, { __mode = "k" })                       -- region -> { plan, axes, of: trigger -> axis, on: thing -> true }
local gate = Private.ForeverGate

local function Active(region)
  return WA.GetActiveConditions(region.id, region.cloneId or "") or {}
end

local function Sub(region, i) return region.subRegions and region.subRegions[i] end
local function IsOn(f, key)
  if key == "glow" then return f.glow and true or false end
  if key == "tick_visible" then return f.tick_visible and true or false end
  if key == "border_visible" or key == "text_visible" then return f:IsShown() end
  return f.visible and true or false
end

-- Where the alpha of a sub-element goes on a display the game draws (Engine.OffFrame): a plain frame around the game's copy of it, as WeakAuras' own stays dark
-- then; nil: WeakAuras' own; false: nowhere, WeakAuras' own would stand alone on the screen while the display is not there
local function Copy(region, sub)
  if engine and engine.OffFrame then return engine.OffFrame(region, sub) end
end
-- whether one is on for good here, its frame's alpha the game's (name: "sub.2.glow"): so is its copy then (Engine.OffShown)
function C.Lit(region, name)
  local rec = recs[region]
  for e in pairs(rec and rec.on or {}) do if e.on and e.on.name == name then return true end end
  return false
end

-- hand a thing its numbers: plain ones or the game's
local function Hand(region, e, r, g, b, a)
  if e.how == "paint" then
    -- lent to WeakAuras' painter for this one call: its fields keep the plain colour, with which its animations compute
    local r0, g0, b0, a0 = region.color_r, region.color_g, region.color_b, region.color_a
    region:Color(r, g, b, a)
    region.color_r, region.color_g, region.color_b, region.color_a = r0, g0, b0, a0
    return
  end
  local to = region
  if e.sub then to = Sub(region, e.sub) end
  if not to then return end
  if e.how == "sub" then
    if e.on and not IsOn(to, e.on.key) then to:SetVisible(true) end
    local copy = Copy(region, to)
    if copy then copy:SetAlpha(r) else to:SetAlpha(r) end
  elseif e.p.type == "color" then to[e.p.setter](to, r, g, b, a)
  else to[e.p.setter](to, r) end
end

-- WeakAuras' own again
local function Back(region, e, active)
  if e.how == "paint" then
    region:Color(region.color_r, region.color_g, region.color_b, region.color_a)
  elseif e.how == "sub" then
    local f = Sub(region, e.sub)
    if not f then return end
    if e.on then
      local on = Value(e.on, active) == 1
      if IsOn(f, e.on.key) ~= on then f:SetVisible(on) end
    end
    local copy = Copy(region, f)
    if copy then copy:SetAlpha(1) end
    f:SetAlpha(e.alpha and Value(e.alpha, active) or 1)                   -- (also beside a copy: after a login in a fight WeakAuras' own was lit first)
  else
    local v = Value(e.p, active)
    if e.p.type == "color" then Hand(region, e, v[1], v[2], v[3], v[4])
    elseif e.p.type == "bool" then
      local to = e.sub and Sub(region, e.sub) or not e.sub and region
      if to then to[e.p.setter](to, v == 1) end
    else Hand(region, e, v) end
  end
end

local function Drop(region, rec)
  local bad
  if next(rec.on) then
    local active = Active(region)
    for e in pairs(rec.on) do
      local ok, err = pcall(Back, region, e, active)
      if not ok then bad = bad or err end
    end
    wipe(rec.on)
  end
  rec.paint = nil
  if rec.step then rec.step = nil; gate.ClearStep(region) end
  if bad then error(bad, 0) end                                         -- (told when all the rest is WeakAuras' own again)
end

---------------------------------------------------------------------------- from answers to curves
-- a curve that is y[k] in stretch k, or the one number it is everywhere
local function StepCurve(s, y, channel)
  local function At(k) if channel then return y[k][channel] end return y[k] end
  local change
  for k = 2, s.n do if At(k) ~= At(1) then change = true; break end end
  if not change then return nil, At(1) end
  local curve = gate.NewCurve()
  if not curve then return nil, nil end
  curve:AddPoint(0, At(1))
  for k = 1, s.n - 1 do
    if At(k) ~= At(k + 1) then
      curve:AddPoint(s.x1[k], At(k))
      curve:AddPoint(s.x2[k], At(k + 1))
    end
  end
  curve:AddPoint(1, At(s.n))
  return curve
end

-- the same for the gate: a (alphas, or nil) and f (the filters, or nil) in one list of corners
local function Step(s, a, f)
  local xs, as, fs, top, dims = { 0 }, a and { a[1] }, f and { f[1] }, 0, nil
  local function Corner(x, k)
    local i = #xs + 1
    xs[i] = x
    if a then as[i] = a[k] end
    if f then fs[i] = f[k] end
  end
  for k = 1, s.n - 1 do
    if a and a[k] ~= a[k + 1] or f and f[k] ~= f[k + 1] then
      Corner(s.x1[k], k)
      Corner(s.x2[k], k + 1)
    end
  end
  Corner(1, s.n)
  for k = 1, a and s.n or 0 do
    if not (f and f[k] == 0) and a[k] > top then top = a[k] end
    if a[k] > 0 and a[k] < 1 then dims = true end
  end
  return { xs = xs, a = as, f = fs, top = top, dims = dims }
end

-- where the display is not seen, nobody sees what it looks like: the nearest stretch where it is lends its look, so that nothing has to change there
local function Unseen(list, s, f)
  local first
  for k = 1, s.n do if f[k] ~= 0 then first = first or k end end
  if not first then return end
  for k = 1, s.n do
    if f[k] == 0 then list[k] = k < first and list[first] or list[k - 1] end
  end
end

---------------------------------------------------------------------------- after every run of the conditions
local function Hidden(v) return issecretvalue(v) end

-- the triggers that are active now, as 'Required for Activation' is asked about them
local function Now(plan, region)
  local now, ok, on = 0, pcall(WA.GetActiveTriggers, region.id)
  for t = 1, ok and type(on) == "table" and plan.count or 0 do if on[t] then now = now + 2 ^ (t - 1) end end
  return now
end

-- the hidden numbers of this moment (rec.axes), and the stretches of each
local function Axes(plan, rec, states, now)
  local axes, of, n = rec.axes, rec.of, 0
  wipe(of)
  for _, h in ipairs(plan.list) do
    local s, ax = states[h.n], nil
    if s and s.show and s.unit and (Hidden(s[h.percent]) or Hidden(s[h.amount])) then
      local ptype = nil
      if h.kind == "power" then ptype = s.powertype end
      for i = 1, n do
        local other = axes[i]
        if other.kind == h.kind and other.unit == s.unit and other.ptype == ptype then ax = other; break end
      end
      if not ax then
        n = n + 1
        ax = axes[n]
        if not ax then ax = { sets = {} }; axes[n] = ax end
        ax.kind, ax.unit, ax.ptype, ax.mask, ax.ready, ax.s = h.kind, s.unit, ptype, 0, nil, nil
        for i = #ax, 1, -1 do ax[i] = nil end
      end
      ax.mask = ax.mask + h.bit
      ax[#ax + 1] = h
      of[h.n] = ax
    end
  end
  rec.n = n
  for i = 1, n do
    local ax = axes[i]
    local most = Most(ax.kind, ax.unit, ax.ptype)
    local by = plan.stretches[ax.mask]
    if not by then by = {}; plan.stretches[ax.mask] = by end
    local key = (most or 0) * 256 + now
    local s = by[key]
    if not s then
      plan.made = (plan.made or 0) + 1                                 -- (a maximum that changes all the time, or many units: not kept for ever)
      if plan.made > 100 then
        plan.made = 1
        wipe(plan.stretches)
        by = {}
        plan.stretches[ax.mask] = by
      end
      local cuts = {}
      for _, h in ipairs(ax) do for _, c in ipairs(h.cuts) do cuts[#cuts + 1] = c end end
      s = Stretches(cuts, most)
      s.now, by[key] = now, s
      Settle(s, ax, plan.says, now)
    end
    ax.s = s
  end
end

-- The conditions that are met with what a stretch has in it. A check that cannot be asked, such as one on a number that a player's own trigger gives as a text, ends that
-- as it ends WeakAuras' own function: none is met there. It is told once, unless WeakAuras' own has told it just now.
local function Ask(plan, set)
  local ok, err = pcall(plan.ask, asked, set, plan.now)
  if ok then return end
  wipe(set)
  if plan.told or plan.broke then return end
  plan.told = true
  geterrorhandler()(("%s: %s"):format(tostring(plan.id), tostring(err)))
end

-- which conditions are on in every stretch of a number: ax.sets
local function Sets(plan, ax)
  if ax.ready then return ax.sets end
  ax.ready = true
  for k = 1, ax.s.n do
    local set = ax.sets[k]
    if not set then set = {}; ax.sets[k] = set end
    wipe(set)
    for _, h in ipairs(ax) do Put(h, ax.s, k) end
    Ask(plan, set)
  end
  Leave(ax)
  return ax.sets
end

-- the one number a thing hangs on now, or two; false: none of its triggers has one that is hidden
local function Which(e, of)
  local one, two
  for t in pairs(e.reads) do
    local ax = of[t]
    if ax and ax ~= one and ax ~= two then
      if not one then one = ax elseif not two then two = ax else return one, two, true end
    end
  end
  return one, two
end

local function Kept(s, e)
  local kept = s.looks[e]
  if not kept then kept = {}; s.looks[e] = kept end
  return kept
end

local scratch, words = {}, {}
-- the look of a thing on one number: what each stretch gives, as curves; kept as long as the same conditions have the word
local function Look(plan, e, ax, seen, below)
  local s, of = ax.s, (seen and "f" or "-") .. (below and "b" or "-")
  local kept = Kept(s, e)
  if e.still and kept[of] then return kept[of] end
  local sets = Sets(plan, ax)
  local p, q = e.p or e.on, e.how == "sub" and e.alpha or nil
  for k = 1, s.n do
    local _, w = Value(p or q, sets[k])
    if p and q then local _, w2 = Value(q, sets[k]); w = w .. "/" .. w2 end
    words[k] = w
  end
  for k = s.n + 1, #words do words[k] = nil end
  if seen then Unseen(words, s, s.f) end
  local key = of .. concat(words, ",")
  local look = kept[key]
  if not look then
    wipe(scratch)
    for k = 1, s.n do
      if e.how == "sub" then
        scratch[k] = (not p and 1 or (Value(p, sets[k]))) * (not q and 1 or math.max(0, math.min(1, (Value(q, sets[k])))))
      else
        scratch[k] = Value(p, sets[k])
        if below and s.percent[k] < below.threshold * 100 then scratch[k] = below.low end
      end
    end
    if seen then Unseen(scratch, s, s.f) end
    look = {}
    if (p or q).type == "color" then
      for i = 1, 4 do
        local curve, same = StepCurve(s, scratch, i)
        look[i], look[i + 4] = curve or false, same
        if curve then look.changes = true end
      end
    else
      local curve, same = StepCurve(s, scratch)
      look[1], look[5] = curve or false, same
      if curve then look.changes = true end
    end
    kept[key] = look
  end
  if e.still then kept[of] = look end
  return look
end

local function Channel(ax, look, i)
  local curve = look[i]
  if not curve then return look[i + 4] end
  local v = gate.Answer(ax, curve)
  if type(v) ~= "number" then return nil end
  return v
end

-- (rec.paint: what the display's painter got last, see Repaint)
local function Show(region, rec, e, ax, look, active)
  local n = (look[8] or look[4]) and 4 or 1
  if not look.changes then
    -- one look whatever the amount is: WeakAuras' own, if that is what it has
    local same
    if e.how == "sub" then
      same = (not e.on or Value(e.on, active) == 1) and look[5] == (e.alpha and Value(e.alpha, active) or 1) or e.on and look[5] == 0 and Value(e.on, active) == 0
    elseif n == 4 then
      local v = Value(e.p, active)
      same = v[1] == look[5] and v[2] == look[6] and v[3] == look[7] and v[4] == look[8]
    else same = Value(e.p, active) == look[5] end
    if same then
      if rec.on[e] then Back(region, e, active); rec.on[e] = nil end
      if e.how == "paint" then rec.paint = nil end
      return
    end
  end
  local r, g, b, a = Channel(ax, look, 1), nil, nil, nil
  if n == 4 then g, b, a = Channel(ax, look, 2), Channel(ax, look, 3), Channel(ax, look, 4) end
  if type(r) == "nil" or n == 4 and (type(g) == "nil" or type(b) == "nil" or type(a) == "nil") then      -- (no answer: WeakAuras' own)
    if rec.on[e] then Back(region, e, active); rec.on[e] = nil end
    return
  end
  rec.on[e] = true
  if e.how == "paint" then
    local last = rec.paint or {}
    last[1], last[2], last[3], last[4] = r, g, b, a
    rec.paint = last
  end
  Hand(region, e, r, g, b, a)
end

-- Two numbers under one alpha: what the conditions say of every pair, as one factor for each number, if it is that (a pair that is not a product: nil).
local function Pairs(plan, e, one, two, seenOne, seenTwo)
  local a, b, m, set, key = one.s, two.s, {}, {}, {}
  for i = 1, a.n do
    m[i] = {}
    for _, h in ipairs(one) do Put(h, a, i) end
    for j = 1, b.n do
      for _, h in ipairs(two) do Put(h, b, j) end
      wipe(set)
      Ask(plan, set)
      m[i][j] = math.max(0, math.min(1, (Value(e.p, set))))
      key[#key + 1] = m[i][j]
    end
  end
  Leave(one)
  Leave(two)
  local fa, fb = seenOne and a.f or nil, seenTwo and b.f or nil
  local as, bs = Factors(m, a, b, fa, fb)
  if not as then return nil end
  if fa then Unseen(as, a, fa) end
  if fb then Unseen(bs, b, fb) end
  return as, bs, concat(key, ",")
end

local function GetStep(plan, ax, list, words, filtered)
  local f = filtered and ax.s.f or nil
  local id = ("%d/%s/%d/%s/%s"):format(ax.mask, tostring(ax.s.max), ax.s.now, f and "f" or "-", list and words or "-")
  local step = plan.steps and plan.steps[id]
  if not step or step.s ~= ax.s then
    if not plan.steps or plan.stepped > 200 then plan.steps, plan.stepped = {}, 0 end
    step = Step(ax.s, list, f)
    step.s = ax.s
    plan.steps[id], plan.stepped = step, plan.stepped + 1
  end
  return step
end

-- the alpha: the conditions' and the filters', in ForeverGate.lua
local function Alpha(plan, region, rec, active, filtered)
  local e, one, two, a, b, key = plan.alpha, nil, nil, nil, nil, nil
  if e then
    local many
    one, two, many = Which(e, rec.of)
    if many then one, two = nil, nil end
  end
  if one and two then
    local kept = e.still and Kept(one.s, e)
    local known = kept and kept[two.s]
    if not (known and known.filtered == filtered) then
      known = { filtered = filtered }
      known.a, known.b, known.key = Pairs(plan, e, one, two, filtered and one.s.f, filtered and two.s.f)
      if kept then kept[two.s] = known end
    end
    a, b, key = known.a, known.b, known.key
    if not a then one, two = nil, nil end                              -- (not two factors: neither has a say, as before 1.5)
  end
  if one and not two then
    local s, seen = one.s, filtered and one.s.f and true
    local kept, whole = Kept(s, e), e.still
    for t in pairs(e.reads) do whole = whole and rec.of[t] end           -- (what another one says may have changed: nobody there, or a plain 0 of a unit without the resource)
    local still = whole and kept[seen and "f" or "-"]
    if still then a, key = still.a, still.key
    else
      local sets = Sets(plan, one)
      a = {}
      for k = 1, s.n do a[k] = math.max(0, math.min(1, (Value(e.p, sets[k])))) end
      if seen then Unseen(a, s, s.f) end
      key = concat(a, ",")
      if whole then kept[seen and "f" or "-"] = { a = a, key = key } end
    end
    -- the same everywhere, and what WeakAuras has: nothing to do
    local same = true
    for k = 1, s.n do if a[k] ~= a[1] then same = false; break end end
    if same and a[1] == Value(e.p, active) then a, one = nil, nil end
  end
  -- the filters: on the same numbers, or on others
  if filtered then
    for i = 1, rec.n do
      local ax = rec.axes[i]
      if ax.s.f and ax ~= one and ax ~= two then
        if not one then one = ax elseif not two then two = ax end
      end
    end
  end
  if not one then
    if rec.step then rec.step = nil; gate.ClearStep(region) end
    return
  end
  rec.step = true
  gate.SetStep(region, one, GetStep(plan, one, a, key, filtered), two, two and GetStep(plan, two, b, b and "2:" .. key, filtered) or nil,
    a and (Value(e.p, active)) or nil, plan.fades)
end

local function Pass(plan, region)
  local states = region.states
  local rec = recs[region]
  if rec and rec.plan ~= plan then Drop(region, rec); rec = nil end
  if not states then return end
  if not rec then rec = { plan = plan, axes = {}, of = {}, on = {}, n = 0 }; recs[region] = rec end
  Axes(plan, rec, states, plan.says and Now(plan, region) or 0)
  local active = Active(region)
  if rec.n == 0 then Drop(region, rec); return end
  local filtered = not WA.IsOptionsOpen()                             -- (with the options open WeakAuras shows a display to edit it, whatever its triggers say)
  if plan.ask then
    wipe(asked)
    for t = -1, #states do asked[t] = states[t] end
    wipe(realOf)
    realOf[asked], realOf.on = states, true
    for i = 1, rec.n do for _, h in ipairs(rec.axes[i]) do Stand(h.n, states[h.n]) end end
    plan.now = GetTime()
    for _, e in ipairs(plan.things) do
      if e.how == "sub" then
        local copy, whole = Copy(region, Sub(region, e.sub)), e
        if copy then e = e.switch elseif copy == false and e.on and e.on.base == 0 then e = nil end
        for i = 1, 2 do                                                -- (which of them it is changes as the engine takes the display, or lets it go)
          local other = i == 1 and whole or whole.switch
          if other and other ~= e and rec.on[other] then Back(region, other, active); rec.on[other] = nil end
        end
      end
      local ax, two
      if e then ax, two = Which(e, rec.of) end
      if ax and not two then
        local below = e.how == "paint" and gate.ColorBelow(region) or nil
        if below and not (ax.kind == "power" and below.unit == ax.unit and below.ptype == ax.ptype) then
          -- 'Colour below a threshold' on another number: the option has the word, over WeakAuras' own colour
          if rec.on[e] then Back(region, e, active); rec.on[e] = nil end
        else
          Show(region, rec, e, ax, Look(plan, e, ax, filtered and ax.s.f and true, below), active)
        end
      elseif e and rec.on[e] then
        Back(region, e, active)
        rec.on[e] = nil
      end
    end
  end
  if gate then Alpha(plan, region, rec, active, filtered) end
end

-- An error of ours is told once, and the display is WeakAuras' own again, with all its copies. One with a filter on a resource is out of sight then, as it was
-- before 1.5: its trigger lets every amount through by now.
local NOBODY, NEVER = { kind = "health", unit = "player" }, { xs = { 0, 1 }, f = { 0, 0 }, top = 0 }
local function Shut(region, shown)
  if not gate then return end
  if shown and not WA.IsOptionsOpen() then gate.SetStep(region, NOBODY, NEVER) else gate.ClearStep(region) end
end
local Compared
local function Failed(plan, region, err)
  plan.works = nil
  for _, h in ipairs(plan.list) do plan.shut = plan.shut or h.filter and h.kind == "power" or nil end
  for r, rec in pairs(recs) do
    if rec.plan == plan then
      recs[r] = nil
      pcall(Drop, r, rec)
      if plan.shut then Shut(r, r.toShow and Compared(plan, r)) end
    end
  end
  geterrorhandler()(("%s: %s"):format(tostring(region.id), tostring(err)))
end

local function Run(plan, region, answers)
  if busy then again[#again + 1] = { plan, region }; return end       -- (a player's check that set off another run)
  busy, memo, memoOf = true, answers or plan.tests and {} or nil, plan.uid
  local ok, err = pcall(Pass, plan, region)
  busy, memo, memoOf, realOf.on = false, nil, nil, nil
  if not ok then Failed(plan, region, err) end
  local more = table.remove(again)
  if more and more[1].works and more[2].toShow then Run(more[1], more[2]) end
end

-- Where the game applies a filter, the display counts as shown while its unit is there, and nobody can tell when the filter lets it be seen (in a mix: while the
-- other triggers are not enough)
function Compared(plan, region)
  local states, hidden = region.states, 0
  for _, h in ipairs(states and plan.list or {}) do
    local s = h.filter and states[h.n]
    if s and (Hidden(s[h.percent]) or Hidden(s[h.amount])) then hidden = hidden + h.bit end
  end
  if hidden == 0 or not plan.says then return hidden > 0 end
  local now = Now(plan, region)
  return not plan.says[now - band(now, hidden)]
end

-- So a sound, a message or a glow on another frame by one of its conditions would come at the wrong moment, and stays out (custom code runs, and what stops a sound or
-- a glow goes through). The generated code calls the region's own functions for them: others stand in for these while it runs.
local loud
local function Calls(name, ends, last)
  return function(region, options, ...)
    if List(options)[ends] == last then return loud[name](region, options, ...) end
  end
end
local CALM = {
  SoundPlay = Calls("SoundPlay", "sound_type", "Stop"), SendChat = function() end, GlowExternal = Calls("GlowExternal", "glow_action", "hide"),
}
local function Calmly(run, handler, region)
  if region.SoundPlay == CALM.SoundPlay then return (xpcall(run, handler, region, false)) end        -- (its own code set off another run)
  local before, mine = loud, {}
  for name, calm in pairs(CALM) do mine[name], region[name] = region[name], calm end
  loud = mine
  local ok = xpcall(run, handler, region, false)
  loud = before
  for name, f in pairs(mine) do region[name] = f end
  return ok
end

-- the engine has taken a display, or let it go: another frame may have to carry an amount now
function C.Again(region)
  local rec = recs[region]
  if rec and rec.plan.works then Run(rec.plan, region) end
end

-- A trigger with a filter on a resource that the display can do without counts as active at every amount. WeakAuras' own function, which does what the game cannot do for
-- us, takes it as not active, as it was before 1.5.
local function Away(plan, states)
  local kept
  for _, t in ipairs(plan.away) do
    local s = states[t]
    if s and s.show and (Hidden(s.percentpower) or Hidden(s.power)) then
      kept = kept or {}
      kept[t], states[t] = s, NONE
    end
  end
  return kept
end
-- Conditions.lua, LoadConditionFunction, by way of Private.ForeverConditions: run is WeakAuras' own function, nil for a display without conditions
function C.Wrap(run, data)
  local plan = MakePlan(data)
  local text = texts[data.uid]
  texts[data.uid], plans[data.uid] = nil, plan
  if not (plan and (plan.works or run and plan.away)) then return run end
  if text and (plan.alpha or #plan.things > 0) then
    plan.ask = Private.LoadFunction("return function(state, newActiveConditions, now)\n" .. text .. "end\n", data.id)
    plan.tests = text:find("CallCustomConditionTest", 1, true) and true or nil
  end
  if not plan.ask then
    wipe(plan.things)
    plan.alpha = nil
    if not next(plan.filters) then
      plan.works = nil
      if not (run and plan.away) then return run end
    end
  end
  local uid = data.uid
  return function(region, hideRegion)
    local answers
    if run then
      local handler = Private.GetErrorHandlerUid(uid, "Execute Conditions")
      local before, of = memo, memoOf
      if plan.tests and not hideRegion then answers = {} end
      memo, memoOf = answers, uid
      local states = region.states
      local kept = plan.away and states and not hideRegion and Away(plan, states)
      if plan.loud and not hideRegion and Compared(plan, region) then plan.broke = not Calmly(run, handler, region)
      else plan.broke = not xpcall(run, handler, region, hideRegion) end
      for t, s in pairs(kept or {}) do if states[t] == NONE then states[t] = s end end
      memo, memoOf = before, of
    end
    if hideRegion then
      local rec = recs[region]
      if rec then recs[region] = nil; pcall(Drop, region, rec) end
    elseif plan.works then
      Run(plan, region, answers)
    end
    if plan.shut then Shut(region, not hideRegion and Compared(plan, region)) end
    if data.parent and next(plan.filters) then C.Tell(data, region, hideRegion) end
  end
end

---------------------------------------------------------------------------- On Show and On Hide
-- Their sound, message and glow on another frame stay out too then. And a display that closes keeps the last answers: its unit may be somebody else by now.
local perform = Private.PerformActions
if type(perform) == "function" then
  function Private.PerformActions(data, when, region, ...)
    local plan = plans[data.uid]
    if plan and (plan.works or plan.shut) then
      if when == "finish" and gate then gate.Freeze(region) end
      local own = List(List(data.actions)[when])
      if next(plan.filters) and (own.do_sound or own.do_message or own.do_glow) and Compared(plan, region) then
        local calm = setmetatable({ do_message = false, do_sound = false, do_glow = own.glow_action ~= "show" and own.do_glow }, { __index = own })
        data = setmetatable({ actions = setmetatable({ [when] = calm }, { __index = data.actions }) }, { __index = data })
      end
    end
    return perform(data, when, region, ...)
  end
end

---------------------------------------------------------------------------- in a group
-- A display that the game hides by a filter counts as shown there, as nobody can know better. Its place in a row stays open, but it takes none of the places a 'Limit'
-- gives, which the others would miss, and the border and background of a group do not come up for such displays alone (DynamicGroup.lua, Group.lua).
local function Maybe(data, region)
  local plan = data and region and plans[data.uid]
  return plan and (plan.works or plan.shut) and next(plan.filters) and region.toShow and not WA.IsOptionsOpen() and Compared(plan, region) or false
end
-- A group asks for that as a display comes or goes. One that stays may be there for certain now (in a mix by another trigger, or its new target answers a plain 0), or
-- no longer: then its group has to look again.
local maybe = setmetatable({}, { __mode = "k" })
function C.Tell(data, region, gone)
  local now, before = nil, maybe[region]
  if not gone and region.toShow then now = Maybe(data, region) and true or false end
  maybe[region] = now
  if now == nil or before == nil or now == before then return end
  local own = Private.regions[data.parent]
  local group = own and own.region
  if not group then return end
  if group.PositionChildren then group:PositionChildren() elseif group.UpdateBorder then group:UpdateBorder(region) end
end
-- grow: WeakAuras' own function, which places the first ones of a list; make: makes one, by the settings
function C.Grow(data, grow, make)
  if not data.useLimit or data.grow == "CUSTOM" or data.useAnchorPerUnit and data.anchorPerUnit == "CUSTOM" then return grow end
  local limit, free = tonumber(data.limit) or 5, nil
  return function(positions, list, ...)
    local places, first, more = {}, {}, false
    for _, child in ipairs(list) do
      local frame = data.useAnchorPerUnit and List(child.region.state).unit or ""
      local taken = places[frame] or 0
      if taken < limit then
        first[#first + 1] = child
        if Maybe(child.data, child.region) then more = true else places[frame] = taken + 1 end
      end
    end
    if not more then return grow(positions, list, ...) end
    free = free or make(setmetatable({ useLimit = false }, { __index = data }))
    return free(positions, first, ...)
  end
end
-- whether all that is shown of these children may be hidden: the children of a row (DynamicGroup.lua), or all of a group's
function C.OnlyMaybe(list)
  for _, child in ipairs(list) do
    if child.shown and not Maybe(child.data, child.region) then return false end
  end
  return true
end
function C.GroupMaybe(data)
  for child in Private.TraverseLeafs(data) do
    local own = Private.regions[child.id]
    if own and own.region and own.region.toShow and not Maybe(child, own.region) then return false end
    for _, region in pairs(Private.clones[child.id] or {}) do
      if region.toShow and not Maybe(child, region) then return false end
    end
  end
  return true
end

---------------------------------------------------------------------------- a region that gets a new owner, or its display again
-- (Regions and sub-elements are pooled.) What modify does not set itself has to be taken back before it: the alpha of sub-elements we dimmed, and the gate's step.
local function Clean(region)
  local rec = recs[region]
  recs[region] = nil
  for e in pairs(rec and rec.on or {}) do
    local f = e.how == "sub" and Sub(region, e.sub)
    if f then (Copy(region, f) or f):SetAlpha(1) end
  end
  if gate then gate.ClearStep(region) end
end

-- WeakAuras' painter goes back to its own colour when a colour animation ends: ours again then, and not only at the unit's next event. The numbers it got last, not
-- new ones: this runs as a display begins to close, too, and its unit may be gone.
local wrapped = setmetatable({}, { __mode = "k" })
local function Repaint(region)
  local rec = recs[region]
  local last, e = rec and rec.paint, rec and rec.plan.paint
  if last and e and rec.on[e] then Hand(region, e, last[1], last[2], last[3], last[4]) end
end
local function WatchAnimation(region)
  local own = region.ColorAnim
  if type(own) ~= "function" or wrapped[region] == own then return end
  local function mine(self, r, ...)
    own(self, r, ...)
    if type(r) == "nil" then pcall(Repaint, region) end
  end
  region.ColorAnim, wrapped[region] = mine, mine
end

for name in pairs(GATED) do
  local regionType = Private.regionTypes and Private.regionTypes[name]
  if regionType and regionType.modify then
    local modify = regionType.modify
    regionType.modify = function(parent, region, data, ...)
      pcall(Clean, region)
      modify(parent, region, data, ...)
      local plan = plans[data.uid]
      if plan and plan.paint then WatchAnimation(region) end
    end
  end
end

if Private.callbacks and Private.callbacks.RegisterCallback then
  Private.callbacks:RegisterCallback("Delete", function(_, uid) plans[uid], texts[uid] = nil, nil end)
end
