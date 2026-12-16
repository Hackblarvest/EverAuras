-- ForeverBlind.lua: '/ea blind'. Which of your displays are blind in combat, and why.
--   /ea blind                   the displays loaded or on standby on this character
--   /ea blind all               every display that can load (all but those on Load: Never)
--   /ea blind <part of a name>  the displays with that in their own or one of their groups' names, loaded or not
-- It prints to chat, so it answers during a fight, when the options cannot open. It judges nothing itself: what a
-- display can do in combat is the engine's answer (Engine.Verdict), the same one the Display tab's text comes from, so
-- the list and the tab cannot disagree. It reads saved data and changes nothing.
-- A click on a name opens that display in the options, where its whole answer stands.
-- After an import, one line says how many of the new displays are blind: then the list helps most.
local AddonName, Private = ...
local WA = _G[AddonName]
if type(WA) ~= "table" or type(Private) ~= "table" or not (WA.IsLibsOK and WA.IsLibsOK()) then return end

local B = {
  LINES = 30,   -- lines of displays at most, then "... and n more"
  NAMES = 8,    -- names on one line at most
  SLICE = 8,    -- milliseconds of looking per frame: a thousand displays at once would be a stutter
}
Private.ForeverBlind = B
local L = WA.L
local function T(s) return (L and L[s]) or s end
local function Say(msg) if WA.prettyPrint then WA.prettyPrint(msg) else print(msg) end end
local function Now() return debugprofilestop and debugprofilestop() or 0 end

-- the engine, when its file ran to the end (a new game build can stop it part way)
local function Engine()
  local E = Private.ForeverEngine
  return type(E) == "table" and E.loaded and E.Verdict and E.AllBlind and E or nil
end

---------------------------------------------------------------------------- names
-- A name or a reason as a piece of a chat line: without colours, pictures, links and line breaks, and with any other '|'
-- doubled, as the game writes a plain one. Over n bytes it is cut, never inside a character, and ends in mark or "...".
local function Plain(s, n, mark)
  s = tostring(s)
  if s:find("[|%z\1-\31]") then
    s = s:gsub("[%z\1-\31]", " "):gsub("||", "\1")
      :gsub("|[cC]%x%x%x%x%x%x%x%x", ""):gsub("|cn[^|:]*:", ""):gsub("|[rR]", "")
      :gsub("|T[^|]*|t", ""):gsub("|A[^|]*|a", ""):gsub("|H[^|]*|h", ""):gsub("|h", ""):gsub("|n", " ")
      :gsub("|", "\1")
  end
  s = s:gsub("  +", " "):gsub("^ ", ""):gsub(" $", "")
  if n and #s > n then s = s:sub(1, n):gsub("[\192-\255][\128-\191]*$", "") .. (mark or "...") end
  return (s:gsub("\1", "||"))
end

-- a display's name, as a link when a click on one can be heard (B.links). The link carries the uid, which a rename keeps;
-- its addon name is its own, so the core's handler for its own links ([EA] before an aura's print) leaves it alone.
local LINK = AddonName .. "Blind"
local function Name(data)
  local name, uid = "[" .. Plain(data.id, 80) .. "]", data.uid
  if not B.links or type(uid) ~= "string" or uid == "" or uid:find("[|:%[%]%s]") then return name end
  return ("|cffffd100|Haddon:%s:%s|h%s|h|r"):format(LINK, uid, name)
end

-- the outermost group a display is in (nil: none), and whether the filter is in its own name or in one of its groups'
local function Groups(data, filter)
  local top, hit = nil, not filter or Plain(data.id):lower():find(filter, 1, true) ~= nil
  local up, n = data.parent, 0
  while up ~= nil and n < 50 do          -- (a broken import can put a group into itself)
    local group = WA.GetData(up)
    if type(group) ~= "table" then break end
    top, up, n = group, group.parent, n + 1
    hit = hit or Plain(group.id):lower():find(filter, 1, true) ~= nil
  end
  return top, hit
end

---------------------------------------------------------------------------- looking
-- the part of the list each level of the engine's answer goes to, when the display is not blind; "works" goes to none
local PART_OF = { part = "part", wait = "wait", code = "code", unknown = "unknown" }

-- the part of the list a display goes to (nil: none), and its short reasons. off: why the engine draws nothing at all now; the displays
-- that are blind because of that ("off") share the reason in the first line, and only the others are named
local function Judge(E, off, data)
  local v = E.Verdict(data)
  if type(v) ~= "table" then return nil end
  if v.failed then error(v.failed, 0) end            -- the engine caught an error of its own
  if v.blind then return off and not E.HasNoAuraTrigger(data) and "off" or "blind", type(v.short) == "table" and v.short or {} end
  return PART_OF[v.level], type(v.short) == "table" and v.short or {}
end

-- the tab of the options where a display's whole answer stands ("" where that cannot be told)
local function Where(E, data)
  local ok, tab = pcall(E.AnswerTab, data)
  return ok and tab or ""
end

local function Look(E, r, o, data)
  if WA.GetData(data.id) ~= data then return end          -- deleted or replaced since the run began
  local group, hit = Groups(data, o.filter)
  if not hit then return end
  r.found = true
  if type(data.load) == "table" and data.load.use_never then return end
  local here = o.filter or o.all or o.uids or WA.IsAuraLoaded(data.id) ~= nil
  if not here and o.brief then return end
  -- a display the engine stumbles over says so on its own line and does not cost the rest of the list
  local ok, how, why = pcall(Judge, E, r.off, data)
  if not ok then how, why = "failed", { T("EverAuras could not look at it (%s)"):format(Plain(how, 200)) } end
  if not here then
    r.rest = r.rest + 1
    if how == "blind" or how == "off" then r.restBlind = r.restBlind + 1 end
    return
  end
  r.here = r.here + 1
  if how == "off" then r.blind, r.offs = r.blind + 1, r.offs + 1; return end
  if not how then return end
  r[how] = r[how] + 1
  local row = { data = data, how = how, group = group and Plain(group.id, 80) or "", where = Where(E, data),
                why = why[1] and Plain(why[1], 250) or T("no reason given"), more = math.max(#why - 1, 0) }
  row.same = table.concat({ row.why, row.more, row.where }, "\1")       -- equal: they share a line
  row.key = table.concat({ row.group, row.same, Plain(data.id):lower(), data.id }, "\1")     -- the order in the list
  r.rows[#r.rows + 1] = row
end

-- Looks at the displays and hands done what it found (nil: the engine did not load). o.filter and o.all: the scope as in
-- '/ea blind'; o.uids: only these (an import's); o.brief: no look at what is not loaded. Most runs fit into one slice
-- and answer at once, a long one goes on in the next frames.
function B.Collect(o, done)
  local E = Engine()
  if not E then return done(nil) end
  local okOff, off = pcall(E.AllBlind)
  local r = { off = okOff and off or nil, found = false, here = 0, rest = 0, restBlind = 0,
              blind = 0, offs = 0, failed = 0, part = 0, wait = 0, code = 0, unknown = 0, rows = {} }
  local list, i = {}, 0
  local sv = _G[AddonName .. "Saved"]
  for _, data in pairs(sv and sv.displays or {}) do
    if type(data) == "table" and type(data.id) == "string" and not data.controlledChildren
       and (not o.uids or o.uids[data.uid]) then list[#list + 1] = data end
  end
  local function slice()
    local stop = Now() + B.SLICE
    while i < #list do
      i = i + 1
      Look(E, r, o, list[i])
      if i < #list and Now() > stop then C_Timer.After(0, slice); return end
    end
    table.sort(r.rows, function(a, b) return a.key < b.key end)
    done(r)
  end
  slice()
end

---------------------------------------------------------------------------- what it says
local function Some(n) return n == 0 and T("none") or tostring(n) end

-- what was looked at: "the 92 displays loaded or on standby"
local function Scope(r, o)
  local one = r.here == 1
  if o.filter then
    return one and T("1 display with '%s' in its own or its group's name"):format(o.filter)
      or T("the %d displays with '%s' in their own or their group's name"):format(r.here, o.filter)
  elseif o.all then
    return one and T("1 display that can load") or T("the %d displays that can load"):format(r.here)
  end
  return one and T("1 display loaded or on standby") or T("the %d displays loaded or on standby"):format(r.here)
end

local MORE = {
  region = { T(" (and %d more, on its Display tab)"), T(" (and %d more, on their Display tabs)") },
  trigger = { T(" (and %d more, on its Trigger tab)"), T(" (and %d more, on their Trigger tabs)") },
  information = { T(" (and %d more, on its Information tab)"), T(" (and %d more, on their Information tabs)") },
  [""] = { T(" (and %d more)"), T(" (and %d more)") },
}

-- one part of the list as chat lines: displays of one group with the same reason share a line, and a line with the reason of
-- the one above it says so instead of repeating it
local function Lines(r, how)
  local out, line = {}, nil
  for _, row in ipairs(r.rows) do
    if row.how == how then
      local same = line ~= nil and line.row.same == row.same
      local group = same and line.row.group == row.group
      if not group or #line.names == B.NAMES then
        line = { row = row, names = {}, same = same, group = not group and row.group ~= "" and (" (" .. row.group .. ")") or "" }
        out[#out + 1] = line
      end
      line.names[#line.names + 1] = Name(row.data)
    end
  end
  for i, l in ipairs(out) do
    local row, n = l.row, #l.names
    local why = l.same and T("the same") or row.why .. (row.more > 0 and MORE[row.where][n > 1 and 2 or 1]:format(row.more) or "")
    out[i] = { n = n, text = "- " .. table.concat(l.names, ", ") .. l.group .. ": " .. why }
  end
  return out
end

local function Names(r, how)
  local names, n = {}, 0
  for _, row in ipairs(r.rows) do
    if row.how == how then
      n = n + 1
      if n <= B.NAMES then names[n] = Name(row.data) end
    end
  end
  return table.concat(names, ", ") .. (n > B.NAMES and T(" and %d more"):format(n - B.NAMES) or "")
end

local function Show(r, o)
  if o.filter and not r.found then return Say(T("no display or group has '%s' in its name."):format(o.filter)) end
  if r.here == 0 then
    if o.filter then
      return Say(T("every display with '%s' in its own or its group's name is on Load: Never."):format(o.filter))
    end
    Say(o.all and T("you have no display that can load.") or T("you have no display loaded or on standby."))
  else
    local head = T("blind in combat: %s of %s"):format(Some(r.blind), Scope(r, o))
    if r.offs > 0 then
      head = head .. (r.offs == r.blind and T(", because %s"):format(r.off) or T(", %d of them because %s"):format(r.offs, r.off))
    end
    if r.part > 0 then head = head .. T("; in part: %d"):format(r.part) end
    if r.wait > 0 then head = head .. T("; for now: %d"):format(r.wait) end
    if B.links and r.blind - r.offs + r.part + r.wait > 0 then
      Say(head .. ". " .. T("Click a name to open it and read why."))
    else
      Say(head .. ".")
    end
    local left, cut = B.LINES, 0
    for _, how in ipairs({ "blind", "failed", "part" }) do
      for i, l in ipairs(Lines(r, how)) do
        if left > 0 then
          if how == "part" and i == 1 then print(T("Works in combat, but not all of it:")) end
          print(l.text)
          left = left - 1
        else
          cut = cut + l.n
        end
      end
    end
    if cut > 0 then
      print(T("... and %d more. /ea blind <part of a name> lists the displays and groups with that in their name."):format(cut))
    end
    if r.wait > 0 then
      print(T("For now (they start by themselves once the spell is yours, EverAuras has seen its aura out of combat, or the fight is over): %s")
        :format(Names(r, "wait")))
    end
    if r.code > 0 then print(T("Custom code, which EverAuras cannot judge: %s"):format(Names(r, "code"))) end
    if r.unknown > 0 then
      print(T("EverAuras cannot tell whether these work in combat (look at them in a fight): %s"):format(Names(r, "unknown")))
    end
  end
  if r.rest > 0 then
    print(T("Not loaded now (another class, level, talent, item ...), so left out: %s, %s of them blind (/ea blind all).")
      :format(r.rest == 1 and T("1 display") or T("%d displays"):format(r.rest), Some(r.restBlind)))
  end
end

-- '/ea blind', '/ea blind all' and '/ea blind <part of a name>'
function B.Run(arg)
  if not Engine() then
    return Say(T("EverAuras' engine did not load on this game build, so every display with an Aura trigger is blind in combat. /ea check says what is wrong."))
  end
  if WA.IsLoginFinished and not WA.IsLoginFinished() then
    return Say(T("still loading your displays; try again in a moment."))
  end
  arg = Plain(arg or ""):lower()
  local o = { all = arg == "all" }
  if arg ~= "" and not o.all then o.filter = arg end
  B.Collect(o, function(r) Show(r, o) end)
end

-- for '/ea check' (ForeverCheck.lua): the same count as the first line of '/ea blind', and that line's words for what was
-- looked at. done gets nil when nothing is known: no engine, or the displays are still loading.
function B.Count(done)
  if WA.IsLoginFinished and not WA.IsLoginFinished() then return done(nil) end
  B.Collect({ brief = true }, function(r) done(r and r.blind, r and Scope(r, {})) end)
end

---------------------------------------------------------------------------- after an import
-- what to type to see an import's displays: the name of the display or group it brought. The options pick that one as they
-- close the import; else it is the one that is in no group of the import's.
local function ImportCommand(uids)
  local options = Private.OptionsFrame and Private.OptionsFrame()
  local top = options and WA.GetData(options.pickedDisplay)
  if not (top and uids[top.uid]) then
    top = nil
    for uid in pairs(uids) do
      local data = Private.GetDataByUID(uid)
      local group = data and data.parent and WA.GetData(data.parent)
      if data and not (group and uids[group.uid]) and (not top or data.controlledChildren) then top = data end
    end
  end
  -- a part of the name is enough for the list, so a long one is cut without a mark
  local name = top and Plain(top.id, 60, "") or ""
  return "/ea blind " .. (name ~= "" and name or "all")
end

-- One line on the displays an import (or an update) has just added; none when all of them work. That none is listed is no
-- promise (custom code may be among them), so it does not say that all is well.
local function Imported(uids)
  B.Collect({ uids = uids }, function(r)
    if not r or r.blind + r.part + r.wait == 0 then return end
    local cmd = ImportCommand(uids)
    if r.here == 1 then
      return Say((r.blind > 0 and T("just imported: a display that is blind in combat. %s says why.")
        or r.part > 0 and T("just imported: a display that works in combat, but not all of it. %s says why.")
        or T("just imported: a display that is blind in combat for now. %s says why.")):format(cmd))
    end
    local msg = T("just imported: %s of %d displays blind in combat"):format(Some(r.blind), r.here)
    if r.part > 0 then msg = msg .. T("; in part: %d"):format(r.part) end
    if r.wait > 0 then msg = msg .. T("; for now: %d"):format(r.wait) end
    Say(msg .. ". " .. T("%s lists them and says why."):format(cmd))
  end)
end

-- The core adds each display of an import with WA.IsImporting() on, twice, over many frames, and fires "Import" once all of
-- them stand with their final names. One that breaks off never fires it: what it had added is forgotten as the next begins.
if Private.SetImporting and Private.callbacks and WA.IsImporting then
  local new
  local setImporting = Private.SetImporting
  Private.SetImporting = function(on, ...)
    if on then new = {} end
    return setImporting(on, ...)
  end
  Private.callbacks:RegisterCallback("Add", function(_, uid)
    if new and uid and WA.IsImporting() then new[uid] = true end
  end)
  Private.callbacks:RegisterCallback("Import", function()
    local uids = new
    new = nil
    -- a frame later, when the options have closed the import and picked the new display
    if uids then C_Timer.After(0, function() Imported(uids) end) end
  end)
end

---------------------------------------------------------------------------- a click on a name
local WHY_NOT = {
  ["in-combat"] = T("the options cannot open in combat; click again after the fight."),
  ["options-busy"] = T("the options are busy; finish what is open in them, then click again."),
  ["aura-not-found"] = T("that display is no longer there."),
}

-- every link clicked in chat comes by here, also those in messages the game keeps secret
local function OnLink(link)
  if (issecretvalue and issecretvalue(link)) or type(link) ~= "string" then return end
  local uid = link:match("^addon:" .. LINK .. ":(.+)$")
  if not uid then return end
  local id = Private.UIDtoID(uid)
  local data = id and WA.GetData(id)
  local ok, why = false, "aura-not-found"
  if data then ok, why = WA.OpenOptionsForAura(id) end
  if ok then
    local E = Engine()
    local tab = E and Where(E, data) or ""
    WA.PickDisplay(id, tab ~= "" and tab or "region")
  else
    Say(WHY_NOT[why] or T("the options cannot open right now."))
  end
end

-- without someone to hear the click the names stay plain text, and the first line promises nothing
B.links = EventRegistry and EventRegistry.RegisterCallback
  and pcall(EventRegistry.RegisterCallback, EventRegistry, "SetItemRef", function(_, link) OnLink(link) end, B) or false
