--[[ ForeverGate.lua - WoW: Forever. Display gates that act on values addons may not read.

One owner for the two widget methods these features shadow, so they can be combined safely:

  alpha   the region's SetAlpha/GetAlpha. Every WA alpha path ends in self:SetAlpha (data.alpha and
          'Alpha' conditions via SetRegionAlpha, fade/pulse animations via SetAnimAlpha). The wrapper
          remembers the requested ("base") alpha and applies it through the active factors; GetAlpha
          answers with the base so animation seeds never see a gated value.
            range  (engine-driven displays) in range -> base, out of range / no unit -> 0. A secret
                   answer goes through C_CurveUtil.EvaluateColorValueFromBoolean.
            power  "hide while full" (or at / above, or below, a threshold): UnitPowerPercent
                   evaluated against a curve whose output is the base alpha where the display shows
                   and 0 where it hides. The result is secret; only the engine ever sees the percentage.
            steps  what the display's own conditions and filters say of health and resources, worked
                   out by ForeverCompare.lua: again a curve, over one such number or two.
          A Model among the display's sub-elements gets what range, power and the filters say on
          its own frame: the game draws a model without regard to the alpha of the frames around it.
  colour  the SetVertexColor of the display's own texture (Icon: the icon; Progress Bar: the bar
          foreground). Below the threshold the low colour, else the requested colour, again through
          UnitPowerPercent + curves (one per channel).

The player's current mana is secret even out of combat on Forever (measured 2026-09-24), so these
are the only ways to act on it. Shadowing widget methods on the instance has precedent in
RegionPrototype.lua (RealClearAllPoints). Loaded after ForeverEngineAura.lua, which looks it up
at call time.
Brand-free: works in the upstream tree and after the rename step.
]]
local AddonName, Private = ...
local WA = _G[AddonName]
if not (WA and WA.IsForever and WA.IsForever()) then return end
if not Private then return end
local L = WA.L
local function T(s) return (L and L[s]) or s end

local G = {}
Private.ForeverGate = G
local gates = setmetatable({}, { __mode = "k" })     -- region -> state
-- Curves are LINEAR with a near-vertical edge: the documentation does not say which side a Step
-- curve takes between two points, a linear ramp over 0.0001 is unambiguous either way.
local FULL_EDGE = { 0.9994, 0.9995 }                  -- percent is 0..1; the float at full may be a hair short
local EDGE = 0.0005

local function State(region)
  local st = gates[region]
  if not st then st = { region = region }; gates[region] = st end
  return st
end

local function NewCurve()
  if not (C_CurveUtil and C_CurveUtil.CreateCurve) then return nil end
  local ok, c = pcall(C_CurveUtil.CreateCurve)
  if not ok or not c then return nil end
  local linear = Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear
  if linear then pcall(c.SetType, c, linear) end
  return c
end

-- value `below` up to x1, value `above` from x2 on, over the whole 0..1 range
local function SetEdge(c, below, above, x1, x2)
  pcall(c.ClearPoints, c)
  pcall(c.AddPoint, c, 0, below)
  pcall(c.AddPoint, c, x1, below)
  pcall(c.AddPoint, c, x2, above)
  pcall(c.AddPoint, c, 1, above)
end

local function Percent(unit, ptype, curve)
  if not UnitPowerPercent then return nil end
  local ok, v = pcall(UnitPowerPercent, unit, ptype, false, curve)
  if ok then return v end
end

-- the same for any number that is asked about: ask = { kind = "health" or "power", unit, ptype }
local function Answer(ask, curve)
  if ask.kind ~= "health" then return Percent(ask.unit, ask.ptype, curve) end
  if not UnitHealthPercent then return nil end
  local ok, v = pcall(UnitHealthPercent, ask.unit, false, curve)
  if ok then return v end
end
G.NewCurve, G.Answer = NewCurve, Answer

---------------------------------------------------------------------------- alpha
local function PowerAlpha(st, base, c)                  -- (c: who keeps the curve, if it is not the region's)
  local p = st.power
  c = c or p
  if issecretvalue(base) then return base end         -- cannot bake a secret into a curve; leave it
  local key = ("%s/%s/%s/%s"):format(base, p.mode, p.at, tostring(p.strict))
  if c.curveKey ~= key then
    -- the edge sits just below the threshold, or just above it when the threshold itself belongs to
    -- the other side (strict: hidden above it / at or below it)
    local x1, x2 = p.at - EDGE, p.at
    if p.strict then x1, x2 = p.at, p.at + EDGE end
    if p.mode == "above" then                           -- hidden at or above the threshold (strict: above)
      SetEdge(c.curve, base, 0, x1, x2)
    elseif p.mode == "below" then                       -- hidden below it (strict: at or below)
      SetEdge(c.curve, 0, base, x1, x2)
    else                                                -- hidden while full
      SetEdge(c.curve, base, 0, FULL_EDGE[1], FULL_EDGE[2])
    end
    c.curveKey = key
  end
  local v = Percent(p.unit, p.ptype, c.curve)
  if v == nil then return base end
  return v
end

---------------------------------------------------------------------------- the two sides of an Always icon
-- 'Show On: Always' with one alpha without the aura (WeakAuras' own, which it goes on setting) and another with it (Engine.ApplySides). The region has the
-- brighter one, through the same gates, and each side is dimmed by a plain frame of its own in it: off: the one with WeakAuras' icon and sub-elements, on: the
-- one with what the game draws. now(base): the alpha of the side with the aura while WeakAuras asks for base.
local function SideAlpha(st, base)
  local s = st.sides
  if issecretvalue(base) then s.off:SetAlpha(1); s.on:SetAlpha(1); return base end      -- (a secret one cannot be compared: both sides at it)
  local ok, on = pcall(s.now, base)
  if not ok then on = base end
  local top = math.max(base, on)
  s.off:SetAlpha(top > 0 and base / top or 1)
  s.on:SetAlpha(top > 0 and on / top or 1)
  return top
end

---------------------------------------------------------------------------- steps: the display's own conditions and filters
-- What they say of a number nobody may read (ForeverCompare.lua): a step function of it. step = { xs, a, f, top }: the corners xs (parts of the whole, 0 to 1) and at
-- each a: the alpha the conditions give there (nil: none of them has a say), f: 1 where the filters let the display be seen, 0 where not (nil: no filter); top: the
-- highest a; dims: one of them lies between 0 and 1. The alpha a region asks for is then one of four things (How): "own", the conditions' (a takes its place); "fade",
-- one that began at the brightest of them (a's part of top goes on it); "cover", one that began at a plain alpha, before the conditions had a say: WeakAuras lets it
-- cover them until it ends, and so do we, but where they hide the display it stays hidden; "free", something the display's own code has set (a has no say). A filter
-- holds against all four.
local function At(xs, ys, x)                            -- straight lines from corner to corner
  local n = #xs
  if x <= xs[1] then return ys[1] end
  for i = 2, n do
    if x <= xs[i] then
      local w = xs[i] - xs[i - 1]
      if w <= 0 then return ys[i] end
      return ys[i - 1] + (ys[i] - ys[i - 1]) * (x - xs[i - 1]) / w
    end
  end
  return ys[n]
end

local function PowerCorners(p)                          -- 'Hide by the resource' as corners, for a step on the same number
  local x1, x2 = p.at - EDGE, p.at
  if p.strict then x1, x2 = p.at, p.at + EDGE end
  local one, two = 1, 0
  if p.mode == "below" then one, two = 0, 1
  elseif p.mode ~= "above" then x1, x2 = FULL_EDGE[1], FULL_EDGE[2] end
  return { 0, x1, x2, 1 }, { one, one, two, two }
end

-- the points of a curve; what it says, if that is the same everywhere
local function Fill(curve, step, p, base, how)
  local xs, a, f = step.xs, how ~= "free" and step.a or nil, step.f
  local scale = base
  if a and how == "cover" then
    local seen = {}
    for i, v in ipairs(a) do seen[i] = v > 0 and 1 or 0 end
    a = seen
  elseif a then scale = how == "own" and 1 or step.top > 0 and base / step.top or 0 end
  local px, py, all = nil, nil, xs
  if p then
    px, py = PowerCorners(p)
    all = {}
    for i, x in ipairs(xs) do all[i] = x end
    all[#all + 1], all[#all + 2] = px[2], px[3]
    table.sort(all)
  end
  pcall(curve.ClearPoints, curve)
  local first, same = nil, true
  for i, x in ipairs(all) do
    local y = scale
    if p then
      y = y * At(px, py, x)
      if a then y = y * At(xs, a, x) end
      if f then y = y * At(xs, f, x) end
    else
      if a then y = y * a[i] end
      if f then y = y * f[i] end
    end
    if first == nil then first = y elseif y ~= first then same = false end
    pcall(curve.AddPoint, curve, x, y)
  end
  return same and first or nil
end

local function Layer(st, slot, ask, step, p, base, how)
  local l = st.layers[slot]
  if not l then
    l = { curve = NewCurve() }
    if not l.curve then return base end
    st.layers[slot] = l
  end
  local pkey = p and ("%s/%s/%s"):format(p.mode, p.at, tostring(p.strict)) or nil
  if l.step ~= step or l.base ~= base or l.how ~= how or l.pkey ~= pkey then
    l.step, l.base, l.how, l.pkey = step, base, how, pkey
    l.same = Fill(l.curve, step, p, base, how)
  end
  if l.same then return l.same end
  local v = Answer(ask, l.curve)
  if type(v) ~= "number" then return base end           -- (no answer: as if nothing were asked)
  return v
end

local function Same(ask, p) return ask.kind == "power" and ask.unit == p.unit and ask.ptype == p.ptype end

-- The second number. Two alphas nobody may read cannot be multiplied, but two frames do it, one in the other: a plain frame between the region and its parent, which
-- whoever asks the region for its parent never meets. It stays with the region (they are used again), at 1 when there is nothing for it to do.
local function Veil(st)
  local v = st.veil
  if v then return v end
  local region = st.region
  local getParent, setParent = region.GetParent, region.SetParent
  local level, strata = region:GetFrameLevel(), region:GetFrameStrata()
  v = CreateFrame("Frame", nil, getParent(region))
  setParent(region, v)
  region:SetFrameStrata(strata)
  region:SetFrameLevel(level)
  region.GetParent = function() return v:GetParent() end
  region.SetParent = function(_, parent)
    v:SetParent(parent)
    region:SetFrameLevel(v:GetFrameLevel())             -- (one above its parent, as the game puts a frame that gets a new one)
  end
  st.veil, st.setParent = v, setParent
  return v
end
-- one more inside it, for the few cases with something to say thrice: a display with two such numbers that closes, or whose own alpha is a secret already
local function Inner(st)
  local i = st.inner
  if i then return i end
  local v, region = Veil(st), st.region
  local level, strata = region:GetFrameLevel(), region:GetFrameStrata()
  i = CreateFrame("Frame", nil, v)
  st.setParent(region, i)
  region:SetFrameStrata(strata)
  region:SetFrameLevel(level)
  st.inner = i
  return i
end
local function Above(st, outer, inner)                  -- (nil: nothing)
  if type(outer) == "number" then Veil(st):SetAlpha(outer) elseif st.veil then st.veil:SetAlpha(1) end
  if type(inner) == "number" then Inner(st):SetAlpha(inner) elseif st.inner then st.inner:SetAlpha(1) end
end

-- whose alpha a region asks for: see above. own: what the conditions make of it as WeakAuras sees them. (The game keeps an alpha in 255 steps, so one that was read
-- back is a little off. With the options open WeakAuras lets a fade end at half an alpha at least, and a display that has closed there with one still has it when they are
-- closed again: WeakAuras asks for another one when the conditions change theirs, which is our part here.)
local function How(st, base)
  if type(st.region.animAlpha) ~= "nil" then return st.fromTop and "fade" or "cover" end
  local alpha = st.own or 1
  if math.abs(base - alpha) <= 0.003 or math.abs(base - math.max(alpha, 0.5)) <= 0.003 then return "own" end
  return "free"
end

-- what the second number says, or 'Hide by the resource' on a number of its own; nil: there is none
local function Second(st, rest, how)
  if st.step2 then return Layer(st, 2, st.ask2, st.step2, rest and Same(st.ask2, rest) and rest or nil, 1, how) end
  if rest then return PowerAlpha(st, 1) end
end

local function StepAlpha(st, base)
  local p, how = st.power, How(st, base)
  local rest = p and not Same(st.ask, p) and p or nil
  if st.frozen then
    -- closing: the answers of that moment stay (G.Freeze). The second number's is on the outer frame, the first one's goes on the next, and WeakAuras fades the region
    local frame = (st.step2 or rest) and Inner(st) or Veil(st)
    if how == "cover" or how == "free" then
      frame:SetAlpha(st.lastSeen)
      return base
    end
    frame:SetAlpha(st.last)
    if not st.step.a then return base end
    return how == "own" and 1 or st.step.top > 0 and base / st.step.top or 0
  end
  Above(st, (Second(st, rest, how)))
  return Layer(st, 1, st.ask, st.step, p and not rest and p or nil, base, how)
end

-- The region is asked for a secret alpha ('Alpha (Boolean)' by a yes or no nobody may read): nothing can be made of that one, so whatever else has a say goes on the
-- frames above. The conditions' own alpha is left to WeakAuras on such a display (ForeverCompare.lua).
local function SecretAlpha(st)
  if st.frozen then return end
  local p = st.power
  if not st.step then
    if p then Above(st, (PowerAlpha(st, 1))) elseif st.veil then Above(st) end
    return
  end
  local rest = p and not Same(st.ask, p) and p or nil
  Above(st, (Layer(st, 1, st.ask, st.step, p and not rest and p or nil, 1, "free")), (Second(st, rest, "free")))
end

-- A Model among the sub-elements. The game draws a model without regard to the alpha of the frames around it (only whether they are shown counts), so it would stay on
-- the screen where a gate lets nothing of its display be seen. What it does go by is the alpha of its own frame, a secret one too: as that changes it takes the place of
-- the model's own, until WeakAuras sets that one again, and the same alpha once more does nothing. So it is changed each time, and again after WeakAuras. It gets what the
-- gates say and the model's own alpha, nothing else, as WeakAuras' model follows neither the alpha of its display nor its fades. It can take one hidden number (and the
-- range): the first filter, with 'Hide by the resource' if that is on the same number.
local modelsOf, parentOf, touched, last = setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" })
local function Seen(st, alpha)                          -- what a model of that alpha gets; nil: the gates have no say
  local v, step, ask, p = nil, st.step, st.ask, st.power
  if not (step and step.f) then step, ask = st.step2, st.ask2 end
  if step and step.f then
    v = Layer(st, 5, ask, step, p and Same(ask, p) and p or nil, alpha, "free")
  elseif p then
    p.models = p.models or { curve = NewCurve() }
    if p.models.curve then v = PowerAlpha(st, alpha, p.models) end
  end
  if st.rangeOn then
    local r = st.inRange
    if type(v) == "nil" then v = alpha end
    if issecretvalue(r) then
      local ok, both = pcall(C_CurveUtil.EvaluateColorValueFromBoolean, r, v, 0)
      v = ok and both or 0
    elseif not r then v = 0 end
  end
  return v
end
local function LetGo(model, alpha)
  if not (model and touched[model]) then return end
  touched[model] = nil
  model:SetAlpha(1)
  model:SetModelAlpha(alpha)
end
local function Own(sub) return type(sub.alpha) == "number" and sub.alpha or 1 end
local function Model(sub)                               -- hand it to the model that is there now
  local model = sub.model
  local st = model and gates[parentOf[sub]]
  if not st then return end
  if not st.alphaInstalled then return LetGo(model, Own(sub)) end
  if not st.frozen then last[sub] = Seen(st, Own(sub)) end      -- (closing: the answer of that moment stays)
  local v = last[sub]
  if type(v) == "nil" then return LetGo(model, Own(sub)) end
  if type(model.PreShow) == "function" and not model.foreverPreShow then
    -- (WeakAuras shows them all again as one logs in and after a film or the world map, and sets the model's own alpha as it does)
    local again = model.PreShow
    model.foreverPreShow = true
    model.PreShow = function(self, ...)
      again(self, ...)
      if self.region and self.region.model == self then Model(self.region) end
    end
  end
  touched[model] = true
  model:SetAlpha(1)
  model:SetAlpha(v)
end
local function Models(st)
  local own = modelsOf[st.region]
  if own then for sub in pairs(own) do pcall(Model, sub) end end
end
local function Forget(sub)
  local parent = parentOf[sub]
  LetGo(sub.model, Own(sub))
  if parent and modelsOf[parent] then modelsOf[parent][sub] = nil end
  parentOf[sub], last[sub] = nil, nil
end

local function ApplyAlpha(st)
  if not st.alphaInstalled then return end
  local base = st.base
  if type(base) ~= "number" then base = 1 end          -- type() is fine on a secret; == nil is not
  if st.sides then base = SideAlpha(st, base) end
  local value = base
  if issecretvalue(base) then
    SecretAlpha(st)
    st.above = true
  elseif st.step then value = StepAlpha(st, base)
  else
    if st.above then Above(st); st.above = nil end
    if st.power then value = PowerAlpha(st, base) end
  end
  if st.rangeOn then
    local r = st.inRange
    if issecretvalue(r) then
      local ok, v = pcall(C_CurveUtil.EvaluateColorValueFromBoolean, r, value, 0)
      if ok then value = v else value = 0 end
    elseif not r then
      value = 0
    end
  end
  st.realSet(st.region, value)
  if issecretvalue(value) then st.keep = true end        -- (what the widget itself answers is secret from now on)
  Models(st)
end

local function InstallAlpha(st)
  if st.alphaInstalled then return true end
  local region = st.region
  local realSet, realGet = region.SetAlpha, region.GetAlpha
  if type(realSet) ~= "function" or type(realGet) ~= "function" then return false end
  st.shadowSet, st.shadowGet = rawget(region, "SetAlpha"), rawget(region, "GetAlpha")
  st.realSet, st.realGet = realSet, realGet
  -- (a region that is used again may answer with a secret, of whoever had it before: then what WeakAuras asks for now)
  local ok, cur = pcall(realGet, region)
  if ok and type(cur) == "number" and not issecretvalue(cur) then st.base = cur else st.base = region.animAlpha or region.alpha or 1 end
  region.SetAlpha = function(_, alpha) st.base = alpha; ApplyAlpha(st) end
  region.GetAlpha = function()
    -- where the conditions' alpha hangs on a number nobody may read: the brightest of them, so that a fade begins there
    local step = st.step
    local top = step and step.a and type(st.base) == "number" and not issecretvalue(st.base) and How(st, st.base) == "own"
    if type(region.animAlpha) == "nil" then st.fromTop = top or nil end
    if top then return step.top end
    return st.base
  end
  st.alphaInstalled = true
  return true
end

local function RemoveAlphaIfUnused(st)
  -- (keep: what the widget itself answers is secret for good after a secret alpha was on it, and WeakAuras' fades start from the answer)
  if not st.alphaInstalled or st.rangeOn or st.power or st.sides or st.step or st.keep then return end
  local region = st.region
  region.SetAlpha, region.GetAlpha = st.shadowSet, st.shadowGet   -- nil: back to the widget methods
  st.alphaInstalled = false
  local base = st.base
  if type(base) ~= "number" then base = region.animAlpha or region.alpha or 1 end
  pcall(st.realSet, region, base)                      -- hand the plain alpha back to WA
end

-- range: inRange is true / false / nil / a secret boolean
function G.SetRange(region, inRange)
  local st = State(region)
  if not InstallAlpha(st) then return false end
  st.rangeOn, st.inRange = true, inRange
  ApplyAlpha(st)
  return true
end

function G.ClearRange(region)
  local st = gates[region]
  if not (st and st.rangeOn) then return end
  st.rangeOn, st.inRange = false, nil
  ApplyAlpha(st)
  RemoveAlphaIfUnused(st)
end

function G.SetSides(region, off, on, now)
  local st = State(region)
  if not InstallAlpha(st) then return false end
  st.sides = { off = off, on = on, now = now }
  ApplyAlpha(st)
  return true
end

-- a condition may have changed the alpha of the side with the aura alone, of which WeakAuras' own says nothing (Private.ForeverConditions)
function G.SidesAgain(region)
  local st = gates[region]
  if st and st.sides then ApplyAlpha(st) end
end

function G.ClearSides(region)
  local st = gates[region]
  local s = st and st.sides
  if not s then return end
  st.sides = nil
  s.off:SetAlpha(1)
  s.on:SetAlpha(1)
  ApplyAlpha(st)
  RemoveAlphaIfUnused(st)
end

-- one number (ask, step), or two. own: the alpha the conditions give as WeakAuras sees them (nil: they have no say here); closes: the display closes with an
-- animation, for which the answers of now are kept (G.Freeze)
function G.SetStep(region, ask, step, ask2, step2, own, closes)
  local st = State(region)
  if not InstallAlpha(st) then return false end
  st.layers, st.frozen = st.layers or {}, nil
  st.ask, st.step, st.ask2, st.step2, st.own = ask, step, ask2, step2, own
  if closes then
    local p = st.power and Same(ask, st.power) and st.power or nil
    st.last = Layer(st, 3, ask, step, p, 1, "own")
    st.lastSeen = st.last
    if step.dims then st.lastSeen = Layer(st, 4, ask, step, p, 1, "cover") end
  else
    st.last, st.lastSeen = nil, nil
  end
  ApplyAlpha(st)
  return true
end

-- The display closes, and WeakAuras plays its finish animation: whom it asked about may be gone by now, or be somebody else
function G.Freeze(region)
  local st = gates[region]
  if st and st.step and type(st.last) == "number" then st.frozen = true end
end

function G.ClearStep(region)
  local st = gates[region]
  if not (st and st.step) then return end
  st.ask, st.step, st.ask2, st.step2, st.own, st.last, st.lastSeen, st.frozen = nil, nil, nil, nil, nil, nil, nil, nil
  Above(st)
  ApplyAlpha(st)
end

---------------------------------------------------------------------------- watched units
local watched = {}   -- unit -> true while any gate uses it
local function Watch(unit) watched[unit] = true end

---------------------------------------------------------------------------- power: hide while full / at a threshold
-- mode: "full" (default), "above" (hidden at or above `at`) or "below" (hidden below `at`); at: 0..1;
-- strict: the threshold itself belongs to the other side (hidden above it / at or below it)
function G.SetPowerHide(region, unit, ptype, mode, at, strict)
  local st = State(region)
  local p = st.power
  if not p then
    local curve = NewCurve()
    if not curve or not UnitPowerPercent then return false end
    p = { curve = curve }
  end
  if not InstallAlpha(st) then return false end
  p.unit, p.ptype = unit, ptype
  p.mode = (mode == "above" or mode == "below") and mode or "full"
  p.at = math.min(math.max(tonumber(at) or 0.3, 0.01), 0.99)
  p.strict = strict == true
  st.power = p
  Watch(unit)
  ApplyAlpha(st)
  return true
end

function G.ClearPowerHide(region)
  local st = gates[region]
  if not (st and st.power) then return end
  st.power = nil
  ApplyAlpha(st)
  RemoveAlphaIfUnused(st)
end

---------------------------------------------------------------------------- power: colour below a threshold
local function ApplyColor(st)
  local c = st.color
  if not c then return end
  local n = c.normal
  local r, g, b, a = n[1] or 1, n[2] or 1, n[3] or 1, n[4] or 1
  if issecretvalue(r) or issecretvalue(g) or issecretvalue(b) or issecretvalue(a) then
    c.realSet(c.texture, r, g, b, a)                   -- a secret colour cannot go into a curve
    return
  end
  local low = c.low
  local key = table.concat({ r, g, b, a, low[1], low[2], low[3], low[4], c.threshold }, ",")
  if key ~= c.key then
    local want = { r, g, b, a }
    for i = 1, 4 do SetEdge(c.curves[i], low[i], want[i], c.threshold - EDGE, c.threshold) end
    c.key = key
  end
  local out = {}
  local want = { r, g, b, a }
  for i = 1, 4 do
    local v = Percent(c.unit, c.ptype, c.curves[i])
    if v == nil then v = want[i] end
    out[i] = v
  end
  c.realSet(c.texture, out[1], out[2], out[3], out[4])
end

-- texture: the texture to colour; normal: {r,g,b,a} the display asks for; low: {r,g,b,a};
-- threshold: 0..1
function G.SetPowerColor(region, texture, unit, ptype, threshold, low, normal)
  if not (texture and texture.SetVertexColor and UnitPowerPercent) then return false end
  local st = State(region)
  local c = st.color
  if c and c.texture ~= texture then G.ClearPowerColor(region); c = nil end
  if not c then
    local curves = {}
    for i = 1, 4 do
      curves[i] = NewCurve()
      if not curves[i] then return false end
    end
    c = { texture = texture, curves = curves }
    c.realSet = texture.SetVertexColor
    c.shadow = rawget(texture, "SetVertexColor")
    texture.SetVertexColor = function(_, r, g, b, a) c.normal = { r, g, b, a }; ApplyColor(st) end
    st.color = c
  end
  c.unit, c.ptype = unit, ptype
  c.threshold = math.min(math.max(threshold or 0.3, 0.01), 0.99)
  c.low = { low and low[1] or 1, low and low[2] or 0.25, low and low[3] or 0.25, low and low[4] or 1 }
  c.normal = normal and { normal[1], normal[2], normal[3], normal[4] } or { 1, 1, 1, 1 }
  c.key = nil
  Watch(unit)
  ApplyColor(st)
  return true
end

-- the option as it is on a region now, for a colour that hangs on the same number (ForeverCompare.lua)
function G.ColorBelow(region)
  local st = gates[region]
  return st and st.color or nil
end

function G.ClearPowerColor(region)
  local st = gates[region]
  local c = st and st.color
  if not c then return end
  st.color = nil
  c.texture.SetVertexColor = c.shadow                   -- nil: back to the widget method
  local n = c.normal or {}
  pcall(c.realSet, c.texture, n[1] or 1, n[2] or 1, n[3] or 1, n[4] or 1)
end

---------------------------------------------------------------------------- a Model sub-element: which display it belongs to
-- Its own functions show and let go of the game's model (they are kept for the next display that has one), and set the model's alpha, after which the frame's has to be
-- set again: ours come after them.
do
  local kind = Private.subRegionTypes and Private.subRegionTypes.submodel
  if kind and kind.modify and kind.release then
    local modify, release, ours = kind.modify, kind.release, setmetatable({}, { __mode = "k" })
    kind.release = function(sub)
      Forget(sub)
      release(sub)
    end
    kind.modify = function(parent, sub, ...)
      Forget(sub)
      if not ours[sub] and type(sub.SetAlpha) == "function" and type(sub.UpdateVisible) == "function" then
        ours[sub] = true
        local setAlpha, update = sub.SetAlpha, sub.UpdateVisible
        sub.SetAlpha = function(self, ...)
          setAlpha(self, ...)
          if parentOf[self] then Model(self) end
        end
        sub.UpdateVisible = function(self)
          local before = self.model
          update(self)
          if before ~= self.model then LetGo(before, 1) end
          if parentOf[self] then Model(self) end
        end
      end
      parentOf[sub] = parent
      modelsOf[parent] = modelsOf[parent] or setmetatable({}, { __mode = "k" })
      modelsOf[parent][sub] = true
      modify(parent, sub, ...)
      local st = gates[parent]
      if st and st.alphaInstalled then Models(st) end
    end
  end
end

---------------------------------------------------------------------------- events
local UNIT_OF = { PLAYER_TARGET_CHANGED = "target", PLAYER_FOCUS_CHANGED = "focus", UNIT_PET = "pet" }
local ev = CreateFrame("Frame")
Private.frames = Private.frames or {}
Private.frames["Forever Gates"] = ev
-- each on its own (the engine's helper notes the ones a game build does not know)
local reg = Private.ForeverEngine and Private.ForeverEngine.RegisterEvents
if reg then
  reg(ev, { "UNIT_POWER_FREQUENT", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER" }, "player", "target", "focus", "pet")
  reg(ev, { "PLAYER_TARGET_CHANGED", "PLAYER_FOCUS_CHANGED" })
  reg(ev, { "UNIT_PET" }, "player")
else
  for _, e in ipairs({ "UNIT_POWER_FREQUENT", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER" }) do
    pcall(ev.RegisterUnitEvent, ev, e, "player", "target", "focus", "pet")
  end
  pcall(ev.RegisterEvent, ev, "PLAYER_TARGET_CHANGED")
  pcall(ev.RegisterEvent, ev, "PLAYER_FOCUS_CHANGED")
  pcall(ev.RegisterUnitEvent, ev, "UNIT_PET", "player")
end
ev:SetScript("OnEvent", function(_, event, unit)
  unit = UNIT_OF[event] or unit
  if not watched[unit] then return end
  for _, st in pairs(gates) do
    if st.power and st.power.unit == unit then ApplyAlpha(st) end
    if st.color and st.color.unit == unit then ApplyColor(st) end
  end
end)

---------------------------------------------------------------------------- per-display options
local POWER_DEFAULTS = {
  foreverPowerHide = false, foreverPowerColor = false, foreverPowerUnit = "player", foreverPowerType = 0,
  foreverPowerThreshold = 30, foreverPowerLowColor = { 1, 0.25, 0.25, 1 },
  foreverPowerHideMode = "full", foreverPowerHideAt = 20,
}

local function PowerTexture(region, data)
  if data.regionType == "icon" then return region.icon, data.color end
  if data.regionType == "aurabar" then return region.bar and region.bar.fg, data.barColor end
end

local function ApplyPowerOptions(region, data)
  if not (region and data) then return end
  local unit = data.foreverPowerUnit or "player"
  local ptype = tonumber(data.foreverPowerType) or 0
  if data.foreverPowerHide then
    G.SetPowerHide(region, unit, ptype, data.foreverPowerHideMode, (tonumber(data.foreverPowerHideAt) or 20) / 100,
      data.foreverPowerHideStrict)
  else
    G.ClearPowerHide(region)
  end
  local tex, normal = PowerTexture(region, data)
  if data.foreverPowerColor and tex then
    G.SetPowerColor(region, tex, unit, ptype, (tonumber(data.foreverPowerThreshold) or 30) / 100,
      data.foreverPowerLowColor, normal)
  else
    G.ClearPowerColor(region)
  end
end
G.ApplyPowerOptions = ApplyPowerOptions

-- the alpha gate on every display kind with a frame of its own; the colour only on icons and bars
for _, rt in ipairs({ "icon", "aurabar", "text", "texture", "progresstexture" }) do
  local regionType = Private.regionTypes and Private.regionTypes[rt]
  if regionType and regionType.modify and regionType.default then
    for k, v in pairs(POWER_DEFAULTS) do
      if regionType.default[k] == nil then regionType.default[k] = v end
    end
    local origModify = regionType.modify
    regionType.modify = function(parent, region, data)
      origModify(parent, region, data)
      local ok, err = pcall(ApplyPowerOptions, region, data)
      if not ok and not G.warned then
        G.warned = true
        WA.prettyPrint(("%s: power gate failed: %s"):format(tostring(data and data.id), tostring(err)))
      end
    end
  end
end

G.T = T
