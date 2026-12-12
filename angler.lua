-- Angler's Logbook
-- Logs every catch that the chat reports as "You gained an item (Bass (Fish)) from fishing.",
-- with the location, the bait the player picked, and the time of day, season and moon phase
-- from the game clock. Catch rates are shown in % by location -> bait -> day / night.
-- A catch made while no bait is picked waits in a pop-up until the player says which bait it was.

local ScriptName = "Angler's Logbook"
local Version = "1.5.0"
local CreatorName = "Morgathys"
local Description = "Logs every fish you catch by location, bait and day or night, with catch rates in percent."
local IconPath = "angler/badge.png"

local UI = Shroud.UI

local PICK = "PICK!"   -- bait value until the player picks one
local ALL = "*"        -- "every bait" / "day and night" in the selection
local NOTIME = "?"     -- daytime of a catch with no game clock

-- All state lives in one table (keeps the top-level local count low).
local A = {
    VERSION = "1.5.0",
    SLUG = "angler",
    SAVE_KEY = "logbook",
    SCOPE = "account",
    MAX_RECENT = 300,      -- catch history kept in saved vars (every catch also goes to angler-catches.csv)
    data = nil,            -- saved, see loadData
    bait = PICK,           -- the bait the player says is on the hook
    chatCatches = true,
    icons = {},            -- [item name] = texture id (this session only)
    tex = {},
    ui = {},
    selLoc = nil,
    selBait = ALL,
    selDay = ALL,
    selFish = nil,         -- fish opened from the Rates list (detail page)
    mode = "rates",        -- "rates" or "history"
    tab = "book",
    uiDirty = true,
    nextUI = 0,
    nextStatus = 0,
    pickDirty = false,
    log = {},
    lastLine = "",
    lastLineAt = -10,
    lastDepth = nil,       -- meters from the last "Your lure splashes down in water about N meters deep."
    resetArmed = false,
    bannerW = nil,
    started = false,
}

-- Bait names (water + lava), from the community wiki. Item names may carry " (Bait)".
local BAITS = {
    "Blood Leech", "Drudge Leech", "Earthworm", "Herring", "Hopper", "Minnow",
    "Pale Leech", "Red Worm", "Sardine", "Tiny Squid", "Gemmed Lure", "Heavy Gemmed Lure",
}

-- Icon sheet icons.png: 8 x 3 cells. { column, row } from 0.
local CELL = {
    dawn = { 0, 0 }, morning = { 1, 0 }, noon = { 2, 0 }, afternoon = { 3, 0 },
    dusk = { 4, 0 }, night = { 5, 0 }, latenight = { 6, 0 }, period_unknown = { 7, 0 },
    spring = { 0, 1 }, summer = { 1, 1 }, autumn = { 2, 1 }, winter = { 3, 1 }, season_unknown = { 4, 1 },
    Day = { 5, 1 }, Night = { 6, 1 }, ["?"] = { 7, 1 },
    moon0 = { 0, 2 }, moon1 = { 1, 2 }, moon2 = { 2, 2 }, moon3 = { 3, 2 },
    moon4 = { 4, 2 }, moon5 = { 5, 2 }, moon6 = { 6, 2 }, moon7 = { 7, 2 },
}

local DAY_LABEL = { Day = "Day", Night = "Night", ["?"] = "No time" }
local DAY_TIP = {
    Day = "Day: dawn, morning, midday and afternoon",
    Night = "Night: dusk, night and late night",
    ["?"] = "Catches logged before the game clock was read",
}

-- ------------------------------------------------------------------ helpers

local function now()
    if type(ShroudTime) == "number" then return ShroudTime end
    return os.clock()
end

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function stamp()
    local ok, s = pcall(os.date, "%Y-%m-%d %H:%M")
    if ok and type(s) == "string" then return s end
    return ""
end

local function addLog(msg)
    table.insert(A.log, stamp() .. "  " .. tostring(msg))
    while #A.log > 200 do table.remove(A.log, 1) end
    if A.tab == "log" then A.uiDirty = true end
end

local function say(msg, color)
    ShroudConsoleLog("[" .. (color or "C9A46A") .. "]" .. tostring(msg) .. "[-]")
end

local function safe(name, fn)
    return function(...)
        local args = { ... }
        local ok, err = xpcall(function() return fn((table.unpack or unpack)(args)) end, debug.traceback)
        if not ok then
            addLog("ERROR in " .. name .. ": " .. tostring(err))
            ShroudConsoleLog("[FF6060]Angler error in " .. name .. " (see the Log tab)[-]")
        end
        return ok
    end
end

local function n0(x)
    return math.floor((tonumber(x) or 0) + 0.5)
end

local function pct(part, whole)
    if not whole or whole <= 0 then return 0 end
    return part / whole * 100
end

local function fmtPct(p)
    return string.format("%.1f%%", p)
end

local function add(t, k, n)
    t[k] = (t[k] or 0) + (n or 1)
end

-- "LateNight" -> "Late Night"
local function words(s)
    s = tostring(s or "")
    return (s:gsub("(%l)(%u)", "%1 %2"))
end

local function sortedCounts(t)
    local list = {}
    for k, v in pairs(t or {}) do table.insert(list, { name = k, count = v }) end
    table.sort(list, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return tostring(a.name) < tostring(b.name)
    end)
    return list
end

local function cleanBaitName(name)
    local n = trim(name):gsub("%s*%(Bait%)$", ""):gsub("%s*%(Lure%)$", "")
    return n
end

local function locationName()
    local name = nil
    if type(ShroudGetSceneInfo) == "function" then
        local ok, info = pcall(ShroudGetSceneInfo)
        if ok and type(info) == "table" and info.loaded and info.name and info.name ~= "" then name = info.name end
    end
    if not name and type(ShroudGetCurrentSceneName) == "function" then
        local ok, n = pcall(ShroudGetCurrentSceneName)
        if ok and type(n) == "string" and n ~= "" and n ~= "INVALID" then name = n end
    end
    if type(ShroudGetCurrentDungeonName) == "function" then
        local ok, d = pcall(ShroudGetCurrentDungeonName)
        if ok and type(d) == "string" and d ~= "" then name = (name or "Dungeon") .. " - " .. d end
    end
    return name or "Unknown place"
end

local function waterHere()
    if type(ShroudGetNearestWaterType) ~= "function" then return nil end
    local ok, kind = pcall(ShroudGetNearestWaterType)
    if ok and type(kind) == "string" and kind ~= "" then return kind end
    return nil
end

-- ------------------------------------------------------------------ game clock

-- Reads a field from a table or a game object (ShroudGetGameTime returns userdata).
local function field(t, ...)
    for _, k in ipairs({ ... }) do
        local ok, v = pcall(function() return t[k] end)
        if ok and v ~= nil then return v end
    end
    return nil
end

local function periodKey(p)
    local l = string.lower(tostring(p or "")):gsub("%s", "")
    if l == "" then return "period_unknown" end
    if l:find("afternoon", 1, true) then return "afternoon" end
    if l:find("late", 1, true) and l:find("night", 1, true) then return "latenight" end
    if l:find("night", 1, true) then return "night" end
    if l:find("dawn", 1, true) or l:find("sunrise", 1, true) or l:find("early", 1, true) then return "dawn" end
    if l:find("morning", 1, true) then return "morning" end
    if l:find("noon", 1, true) or l:find("midday", 1, true) or l == "day" then return "noon" end
    if l:find("dusk", 1, true) or l:find("evening", 1, true) or l:find("sunset", 1, true) or l:find("twilight", 1, true) then return "dusk" end
    return "period_unknown"
end

local function seasonKey(s)
    local l = string.lower(tostring(s or ""))
    if l:find("spring", 1, true) then return "spring" end
    if l:find("summer", 1, true) then return "summer" end
    if l:find("autumn", 1, true) or l:find("fall", 1, true) then return "autumn" end
    if l:find("winter", 1, true) then return "winter" end
    return "season_unknown"
end

local function moonKey(key, name)
    local l = string.lower(tostring(key or "") .. " " .. tostring(name or "")):gsub("%s", "")
    if l:find("waxingcrescent", 1, true) then return "moon1" end
    if l:find("firstquarter", 1, true) then return "moon2" end
    if l:find("waxinggibbous", 1, true) then return "moon3" end
    if l:find("waninggibbous", 1, true) then return "moon5" end
    if l:find("lastquarter", 1, true) or l:find("thirdquarter", 1, true) then return "moon6" end
    if l:find("waningcrescent", 1, true) then return "moon7" end
    if l:find("full", 1, true) then return "moon4" end
    if l:find("new", 1, true) then return "moon0" end
    return nil
end

-- { period, season, moon (names as the game words them), daytime = "Day" | "Night" | "?" }
local function clockNow()
    if type(ShroudGetGameTime) ~= "function" then return nil, "ShroudGetGameTime is missing" end
    local ok, t = pcall(ShroudGetGameTime)
    if not ok then return nil, "ShroudGetGameTime error: " .. tostring(t) end
    local ty = type(t)
    if ty ~= "table" and ty ~= "userdata" then return nil, "ShroudGetGameTime returned " .. ty end
    if (tonumber(field(t, "Month", "month")) or 0) <= 0 then return nil, "game clock not ready" end
    local function str(...) local v = field(t, ...); return v ~= nil and tostring(v) or "" end
    local c = {
        period = str("PeriodOfDay", "periodOfDay"),
        season = str("Season", "season"),
        moon = str("MoonPhase", "moonPhase"),
        moonKey = str("MoonPhaseKey", "moonPhaseKey"),
    }
    local pk = periodKey(c.period)
    if pk == "dawn" or pk == "morning" or pk == "noon" or pk == "afternoon" then c.daytime = "Day"
    elseif pk == "dusk" or pk == "night" or pk == "latenight" then c.daytime = "Night"
    else
        local h = tonumber(field(t, "Hour", "hour")) or -1
        c.daytime = (h < 0) and NOTIME or ((h >= 6 and h < 18) and "Day" or "Night")
    end
    return c
end

-- ------------------------------------------------------------------ saved data
-- data = {
--   v = 3,
--   agg = { [location] = { [bait] = { [daytime] = { [fish] = { n, cat, p = {[period]=n}, s = {[season]=n},
--           m = {[moon]=n}, mk = {[moon]=moonKey} } } } } },
--   water = { [location] = { [kind] = n } },
--   recent = { { at, loc, water, bait, fish, cat, n, period, season, moon, moonKey, daytime }, ... },
--   pending = { same records, bait not yet picked },
-- }

local function save()
    ShroudSetSavedVar(A.SAVE_KEY, A.data, A.SCOPE)
    if type(ShroudFlushSavedVars) == "function" then pcall(ShroudFlushSavedVars) end
end

local function saveSettings()
    ShroudSetSavedVar("settings", { bait = A.bait, chatCatches = A.chatCatches }, A.SCOPE)
end

-- Adds one catch record to the totals.
local function aggregate(rec)
    local d = A.data
    local loc, bait, day = rec.loc or "Unknown place", rec.bait or PICK, rec.daytime or NOTIME
    d.agg[loc] = d.agg[loc] or {}
    d.agg[loc][bait] = d.agg[loc][bait] or {}
    d.agg[loc][bait][day] = d.agg[loc][bait][day] or {}
    local box = d.agg[loc][bait][day]
    local f = box[rec.fish]
    if type(f) ~= "table" then
        f = { n = 0, cat = rec.cat, p = {}, s = {}, m = {}, mk = {}, d = {} }
        box[rec.fish] = f
    end
    local n = rec.n or 1
    f.n = (f.n or 0) + n
    f.cat = rec.cat or f.cat
    if rec.period and rec.period ~= "" then add(f.p, rec.period, n) end
    if rec.season and rec.season ~= "" then add(f.s, rec.season, n) end
    if rec.moon and rec.moon ~= "" then
        add(f.m, rec.moon, n)
        f.mk[rec.moon] = rec.moonKey or f.mk[rec.moon]
    end
    if rec.depth then
        f.d = f.d or {}
        add(f.d, tostring(rec.depth), n) -- string keys: saved as a JSON object
    end
    if rec.water then
        d.water[loc] = d.water[loc] or {}
        add(d.water[loc], rec.water, n)
    end
end

-- Version 1.0 - 1.2 kept { spots, catches }: rebuild the totals from them.
local function migrate(old)
    local recs, covered = {}, {}
    for _, c in ipairs(type(old.catches) == "table" and old.catches or {}) do
        if type(c) == "table" and c.fish and c.loc then
            local r = { at = c.at, loc = c.loc, water = c.water, bait = c.bait, fish = c.fish, cat = c.cat, n = c.n or 1,
                period = c.period, season = c.season, moon = c.moon, daytime = NOTIME }
            if c.period and c.period ~= "" then
                local pk = periodKey(c.period)
                r.daytime = (pk == "dusk" or pk == "night" or pk == "latenight") and "Night"
                    or (pk == "period_unknown" and NOTIME or "Day")
            end
            r.moonKey = moonKey(nil, c.moon)
            table.insert(recs, r)
            local key = r.loc .. "|" .. tostring(r.bait) .. "|" .. r.fish
            covered[key] = (covered[key] or 0) + r.n
        end
    end
    -- counts in the old totals that no record covers (catches before 1.2)
    for loc, s in pairs(type(old.spots) == "table" and old.spots or {}) do
        for fish, f in pairs(type(s) == "table" and s.fish or {}) do
            for bait, c in pairs(type(f) == "table" and f.baits or {}) do
                local key = loc .. "|" .. tostring(bait) .. "|" .. fish
                local left = (tonumber(c) or 0) - (covered[key] or 0)
                if left > 0 then
                    table.insert(recs, { loc = loc, bait = bait, fish = fish, cat = f.cat, n = left, daytime = NOTIME })
                end
            end
        end
    end
    local d = { v = 3, agg = {}, water = {}, recent = {}, pending = {} }
    A.data = d
    local moved = 0
    for _, r in ipairs(recs) do
        if r.bait == nil or r.bait == "" or r.bait == "Unknown" or r.bait == PICK then
            r.bait = nil
            table.insert(d.pending, r)
        else
            aggregate(r)
        end
        if r.at then table.insert(d.recent, r) end
        moved = moved + 1
    end
    addLog(string.format("Moved %d old logbook entries to the new layout (%d need a bait)", moved, #d.pending))
end

local function loadData()
    local d = ShroudGetSavedVar(A.SAVE_KEY, A.SCOPE)
    if type(d) == "table" and d.v == 3 then
        d.agg = type(d.agg) == "table" and d.agg or {}
        d.water = type(d.water) == "table" and d.water or {}
        d.recent = type(d.recent) == "table" and d.recent or {}
        d.pending = type(d.pending) == "table" and d.pending or {}
        A.data = d
    elseif type(d) == "table" and (d.spots or d.catches) then
        migrate(d)
        save()
    else
        A.data = { v = 3, agg = {}, water = {}, recent = {}, pending = {} }
    end
    local s = ShroudGetSavedVar("settings", A.SCOPE)
    if type(s) == "table" then
        if type(s.bait) == "string" and s.bait ~= "" then A.bait = s.bait end
        if type(s.chatCatches) == "boolean" then A.chatCatches = s.chatCatches end
    end
end

-- ------------------------------------------------------------------ totals for the view

local function sumBox(box) -- box = { [fish] = f }
    local n = 0
    for _, f in pairs(box or {}) do n = n + (f.n or 0) end
    return n
end

local function locTotal(loc)
    local n = 0
    for _, days in pairs(A.data.agg[loc] or {}) do
        for _, box in pairs(days) do n = n + sumBox(box) end
    end
    return n
end

local function baitTotals(loc) -- [bait] = n
    local t = {}
    for bait, days in pairs(A.data.agg[loc] or {}) do
        for _, box in pairs(days) do add(t, bait, sumBox(box)) end
    end
    return t
end

local function dayTotals(loc, bait) -- [daytime] = n
    local t = {}
    for day, box in pairs(((A.data.agg[loc] or {})[bait]) or {}) do add(t, day, sumBox(box)) end
    return t
end

-- Fish caught at loc with bait (or ALL) at daytime (or ALL), merged:
-- [fish] = { n, cat, p, s, m, mk, baits = {[bait]=n}, days = {[day]=n} }
local function collect(loc, bait, day)
    local out = {}
    for b, days in pairs(A.data.agg[loc] or {}) do
        if bait == ALL or b == bait then
            for d, box in pairs(days) do
                if day == ALL or d == day then
                    for fish, f in pairs(box) do
                        local o = out[fish]
                        if not o then
                            o = { n = 0, cat = f.cat, p = {}, s = {}, m = {}, mk = {}, d = {}, baits = {}, days = {} }
                            out[fish] = o
                        end
                        o.n = o.n + (f.n or 0)
                        o.cat = o.cat or f.cat
                        for k, v in pairs(f.p or {}) do add(o.p, k, v) end
                        for k, v in pairs(f.s or {}) do add(o.s, k, v) end
                        for k, v in pairs(f.d or {}) do add(o.d, k, v) end
                        for k, v in pairs(f.m or {}) do add(o.m, k, v); o.mk[k] = (f.mk or {})[k] or o.mk[k] end
                        add(o.baits, b, f.n or 0)
                        add(o.days, d, f.n or 0)
                    end
                end
            end
        end
    end
    return out
end

local function sortedLocations()
    local list = {}
    for loc, _ in pairs(A.data.agg) do
        local n = locTotal(loc)
        if n > 0 then table.insert(list, { name = loc, count = n }) end
    end
    table.sort(list, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.name < b.name
    end)
    return list
end

-- ------------------------------------------------------------------ catches

local function stripTags(s)
    s = s:gsub("%[%x%x%x%x%x%x%x?%x?%]", "")
    s = s:gsub("%[%-%]", "")
    s = s:gsub("<[^>]->", "")
    return s
end

-- "You gained an item (Bass (Fish)) from fishing." -> "Bass", "Fish", 1
local function parseCatch(msg)
    if type(msg) ~= "string" then return nil end
    local m = stripTags(msg)
    local part = m:match("[Yy]ou gained (.-) from fishing")
    if not part then return nil end
    local qty = tonumber(part:match("^%s*(%d+)")) or 1
    local inner = part:match("%((.+)%)%s*$")
    if not inner then return nil end
    local name, cat = inner:match("^(.-)%s*%(([^()]*)%)%s*$")
    if not name or trim(name) == "" then name, cat = inner, "Item" end
    return trim(name), trim(cat), qty
end

local CSV_HEAD = "real_time,daytime,period,season,moon,location,water,depth_m,bait,fish,category,count\n"

local function csvLine(r)
    local function q(v) return "\"" .. tostring(v or ""):gsub("\"", "'") .. "\"" end
    return table.concat({ q(r.at), q(DAY_LABEL[r.daytime or NOTIME]), q(words(r.period)), q(r.season), q(r.moon),
        q(r.loc), q(r.water), q(r.depth), q(r.bait), q(r.fish), q(r.cat), tostring(n0(r.n or 1)) }, ",") .. "\n"
end

-- Every catch (once its bait is known) is appended to <Lua>/angler-catches.csv, with no size cap.
local function appendCatchCsv(r)
    local path = (ShroudLuaPath or "") .. "/angler-catches.csv"
    local probe = io.open(path, "r")
    local isNew = (probe == nil)
    if probe then probe:close() end
    local fh = io.open(path, "a")
    if not fh then return end
    if isNew then fh:write(CSV_HEAD) end
    fh:write(csvLine(r))
    fh:close()
end

local function keepRecent(r)
    table.insert(A.data.recent, r)
    while #A.data.recent > A.MAX_RECENT do table.remove(A.data.recent, 1) end
end

-- A record whose bait is known goes into the totals, the history and the CSV.
local function commit(r)
    aggregate(r)
    keepRecent(r)
    appendCatchCsv(r)
end

local function announce(r)
    if not A.chatCatches then return end
    local total = locTotal(r.loc)
    local mine = 0
    for _, days in pairs(A.data.agg[r.loc] or {}) do
        for _, box in pairs(days) do mine = mine + ((box[r.fish] or {}).n or 0) end
    end
    say(string.format("%s with %s%s - %s, %s - %d of %d at %s (%s)", r.fish, r.bait,
        r.depth and string.format(" at %s m", tostring(r.depth)) or "", DAY_LABEL[r.daytime or NOTIME],
        words(r.period ~= "" and r.period or "?"), mine, total, r.loc, fmtPct(pct(mine, total))))
end

local function recordCatch(name, cat, qty)
    local c, why = clockNow()
    if not c then addLog("No game clock for this catch: " .. tostring(why)) end
    local r = { at = stamp(), loc = locationName(), water = waterHere(), fish = name, cat = cat, n = qty,
        period = c and c.period or "", season = c and c.season or "", moon = c and c.moon or "",
        moonKey = c and c.moonKey or "", daytime = c and c.daytime or NOTIME, depth = A.lastDepth }
    A.lastDepth = nil -- one splash per cast
    if A.bait == PICK or A.bait == "" then
        table.insert(A.data.pending, r)
        save()
        addLog(string.format("Caught %s at %s - waiting for a bait", name, r.loc))
        say(string.format("%s caught - pick the bait you used in the Angler's Logbook", name), "FF6060")
        A.pickDirty = true
    else
        r.bait = A.bait
        commit(r)
        save()
        addLog(string.format("Caught %s (%s) x%d at %s with %s - %s", name, cat, n0(qty), r.loc, r.bait,
            words(r.period)))
        announce(r)
    end
    if not A.selLoc then A.selLoc = r.loc end
    A.uiDirty = true
end

-- "Your lure splashes down in water about 4 meters deep." -> 4
local function parseDepth(msg)
    local m = stripTags(msg)
    if not m:find("splashes down", 1, true) then return nil end
    local d = m:match("about%s+(%d+%.?%d*)%s*met") or m:match("(%d+%.?%d*)%s*met")
    return tonumber(d)
end

local function onChatLine(inputType, source, message)
    if type(message) ~= "string" then return end
    if message:find("splashes down", 1, true) then
        local depth = parseDepth(message)
        if depth then A.lastDepth = depth else addLog("Depth not understood: " .. message) end
        return
    end
    if not message:find("fishing", 1, true) then return end
    local name, cat, qty = parseCatch(message)
    if not name then
        if message:find("from fishing", 1, true) then addLog("Not understood: " .. message) end
        return
    end
    local t = now()
    if message == A.lastLine and t - A.lastLineAt < 0.5 then return end -- same line twice
    A.lastLine, A.lastLineAt = message, t
    recordCatch(name, cat, qty)
end

-- ------------------------------------------------------------------ window helpers

local function tex(name)
    if A.tex[name] == nil then
        local id = ShroudLoadTexture(A.SLUG .. "/" .. name .. ".png")
        A.tex[name] = id or -1
    end
    return A.tex[name]
end

local function iconFor(name, fallback)
    local id = A.icons[name]
    if type(id) == "number" and id >= 0 then return id end
    return tex(fallback)
end

local function img(texId, size)
    if type(texId) ~= "number" or texId < 0 then
        return UI.Label{ text = "", style = { width = size, height = size } }
    end
    return UI.Image{ texture = texId, width = size, height = size }
end

-- One icon from the sheet, with a tooltip (an Image only takes the pointer with a click handler).
local function sheetIcon(key, size, tip)
    local cell = CELL[key] or CELL.period_unknown
    local id = tex("icons")
    if type(id) ~= "number" or id < 0 then
        return UI.Label{ text = "", style = { width = size, height = size } }
    end
    local im = UI.Image{ texture = id, width = size, height = size, tooltip = tip, onClick = function() end }
    im:SetUV(cell[1] / 8, cell[2] / 3, 1 / 8, 1 / 3)
    return im
end

local function spacer()
    return UI.Column{ style = { flexGrow = 1 } }
end

local function baitChoices()
    local list, seen = { PICK }, { [PICK] = true }
    local function put(n)
        if n and n ~= "" and not seen[n] then seen[n] = true; table.insert(list, n) end
    end
    for _, b in ipairs(BAITS) do put(b) end
    put(A.bait)
    return list
end

-- Tooltip text "Late Night - 3 of 5 (60.0%)" lines for a [name] = n table.
local function tipLines(t, total, fmt)
    local lines = {}
    for _, e in ipairs(sortedCounts(t)) do
        table.insert(lines, string.format("%s - %d of %d (%s)", fmt and fmt(e.name) or e.name, n0(e.count), n0(total),
            fmtPct(pct(e.count, total))))
    end
    return table.concat(lines, "\n")
end

-- Row of period / season / moon icons for one fish (one icon per value seen).
local function clockIcons(f)
    local row = UI.Row{ style = { alignItems = "center" } }
    local total = f.n or 0
    for _, e in ipairs(sortedCounts(f.p)) do
        row:Add(sheetIcon(periodKey(e.name), 20, "Time of day\n" .. tipLines(f.p, total, words)))
        break
    end
    local np = 0
    for _ in pairs(f.p or {}) do np = np + 1 end
    if np > 1 then row:Add(UI.Label{ text = "+" .. (np - 1), class = "dim", style = { fontSize = 11, marginRight = 4 } }) end
    for _, e in ipairs(sortedCounts(f.s)) do
        row:Add(sheetIcon(seasonKey(e.name), 20, "Season\n" .. tipLines(f.s, total)))
        break
    end
    for _, e in ipairs(sortedCounts(f.m)) do
        row:Add(sheetIcon(moonKey((f.mk or {})[e.name], e.name) or "period_unknown", 20, "Moon phase\n" .. tipLines(f.m, total)))
        break
    end
    return row
end

local function setTab(tab)
    A.tab = tab
    A.ui.book:SetVisible(tab == "book")
    A.ui.logCol:SetVisible(tab == "log")
    A.ui.tabBook:SetStyle({ color = tab == "book" and "@gold" or "@text-dim" })
    A.ui.tabLog:SetStyle({ color = tab == "log" and "@gold" or "@text-dim" })
    A.uiDirty = true
end

local function selectNode(loc, bait, day)
    A.selLoc, A.selBait, A.selDay, A.resetArmed = loc, bait or ALL, day or ALL, false
    A.selFish = nil
    A.uiDirty = true
end

local function rowBox(children)
    return UI.Row{ style = { paddingTop = 5, paddingBottom = 5, paddingLeft = 4, paddingRight = 6,
        borderColor = "#3a3326", borderWidth = 1, marginBottom = 3, alignItems = "start",
        backgroundColor = "#0e151899" }, children = children }
end

-- ------------------------------------------------------------------ bait pop-up

local setBait = nil -- forward declaration

local function resolvePending(bait)
    local list = A.data.pending
    A.data.pending = {}
    for _, r in ipairs(list) do
        r.bait = bait
        commit(r)
    end
    save()
    addLog(string.format("%d catch(es) given the bait %s", #list, bait))
    if #list > 0 then say(string.format("%d catch(es) logged with %s", #list, bait)) end
end

local function buildPickWindow()
    local ui = A.ui
    ui.pickText = UI.Label{ text = "", class = "bright", style = { whiteSpace = "wrap" } }
    local grid = UI.Grid{ columns = 2 }
    for _, b in ipairs(BAITS) do
        local bait = b
        grid:Add(UI.Row{ style = { alignItems = "center", marginBottom = 2 }, children = {
            img(iconFor(bait, "hookline"), 20),
            UI.Button{ text = bait, style = { flexGrow = 1, textAlign = "left", marginLeft = 4 },
                onClick = safe("pickbait", function()
                    resolvePending(bait)
                    setBait(bait)
                    if ui.pick:IsShown() then ui.pick:Hide() end
                end) },
        } })
    end
    ui.pick = UI.Window{ id = "anglerpick", title = "Which bait?", width = 380, height = 330, minWidth = 320,
        minHeight = 260, style = { padding = 10 }, children = {
            UI.Label{ text = "WHICH BAIT DID YOU USE?", style = { color = "#E05050", fontSize = 13, marginBottom = 4 } },
            ui.pickText,
            UI.Label{ text = "Your pick also becomes the bait on the hook for the next catches.", class = "dim",
                style = { whiteSpace = "wrap", fontSize = 12, marginTop = 4, marginBottom = 6 } },
            UI.Scroll{ style = { flexGrow = 1 }, children = { grid } },
        } }
end

local function showPick()
    local list = A.data.pending
    if #list == 0 then
        if A.ui.pick and A.ui.pick:IsShown() then A.ui.pick:Hide() end
        return
    end
    local names = {}
    for i = #list, math.max(1, #list - 3), -1 do table.insert(names, list[i].fish) end
    local more = #list > 4 and string.format(" and %d more", #list - 4) or ""
    A.ui.pickText:SetText(string.format("%s at %s%s.", table.concat(names, ", "), list[#list].loc or "?", more))
    A.ui.pick:SetTitle(#list == 1 and "Which bait? (1 catch)" or string.format("Which bait? (%d catches)", #list))
    if not A.ui.pick:IsShown() then A.ui.pick:Show() end
end

-- ------------------------------------------------------------------ main window content

local function buildTree()
    local box = A.ui.spotList
    box:Clear()
    local locs = sortedLocations()
    if #locs == 0 then
        box:Add(UI.Label{ text = "No catches yet.", class = "dim" })
        return
    end
    local here = locationName()
    for _, e in ipairs(locs) do
        local loc = e.name
        local open = (loc == A.selLoc)
        box:Add(UI.Row{ style = { marginTop = 4, alignItems = "center" }, children = {
            UI.Label{ text = open and "-" or "+", class = "dim", style = { width = 12 } },
            UI.Button{ text = string.format("%s  (%d)", loc, n0(e.count)),
                style = { flexGrow = 1, textAlign = "left", color = (open and A.selBait == ALL) and "@gold" or nil },
                tooltip = (loc == here) and "You are here" or nil,
                onClick = safe("loc", function() selectNode(loc, ALL, ALL) end) },
        } })
        if open then
            for _, b in ipairs(sortedCounts(baitTotals(loc))) do
                local bait = b.name
                local bopen = (A.selBait == bait)
                box:Add(UI.Row{ style = { marginLeft = 14, marginTop = 1, alignItems = "center" }, children = {
                    img(iconFor(bait, "hookline"), 20),
                    UI.Button{ text = string.format("%s  %d", bait, n0(b.count)),
                        style = { flexGrow = 1, textAlign = "left", fontSize = 13, marginLeft = 4,
                            color = (bopen and A.selDay == ALL) and "@gold" or "@text-dim" },
                        tooltip = fmtPct(pct(b.count, e.count)) .. " of the catches here",
                        onClick = safe("bait", function() selectNode(loc, bait, ALL) end) },
                } })
                if bopen then
                    for _, dd in ipairs(sortedCounts(dayTotals(loc, bait))) do
                        local day = dd.name
                        box:Add(UI.Row{ style = { marginLeft = 34, marginTop = 1, alignItems = "center" }, children = {
                            sheetIcon(day, 18, DAY_TIP[day]),
                            UI.Button{ text = string.format("%s  %d", DAY_LABEL[day] or day, n0(dd.count)),
                                style = { flexGrow = 1, textAlign = "left", fontSize = 12, marginLeft = 4,
                                    color = (A.selDay == day) and "@gold" or "@text-dim" },
                                tooltip = fmtPct(pct(dd.count, b.count)) .. " of the " .. bait .. " catches here",
                                onClick = safe("day", function() selectNode(loc, bait, day) end) },
                        } })
                    end
                end
            end
        end
    end
end

local function splitText(t, total, fmt)
    local parts = {}
    for i, e in ipairs(sortedCounts(t)) do
        if i > 6 then table.insert(parts, "..."); break end
        table.insert(parts, string.format("%s %s (%d)", fmt and fmt(e.name) or e.name, fmtPct(pct(e.count, total)), n0(e.count)))
    end
    return table.concat(parts, "     ")
end

local function openFish(fish)
    A.selFish = fish
    A.uiDirty = true
end

local function fishRow(fish, f, total, barColor, note)
    local p = pct(f.n, total)
    local icon = iconFor(fish, "fishline")
    local pic = nil
    if type(icon) == "number" and icon >= 0 then
        pic = UI.Image{ texture = icon, width = 30, height = 30, tooltip = "Details for " .. fish,
            onClick = safe("fish", function() openFish(fish) end) }
    else
        pic = img(icon, 30)
    end
    return rowBox({
        pic,
        UI.Column{ style = { flexGrow = 1, marginLeft = 8 }, children = {
            UI.Row{ style = { alignItems = "center" }, children = {
                UI.Button{ text = fish, tooltip = "Click for the details of " .. fish .. ": time of day, season, moon, bait...",
                    style = { color = "@text-bright", textAlign = "left" },
                    onClick = safe("fish", function() openFish(fish) end) },
                UI.Label{ text = "   " .. tostring(f.cat or ""), class = "dim", style = { fontSize = 12 } },
                spacer(),
                UI.Label{ text = tostring(n0(f.n)), class = "dim", style = { marginRight = 10 } },
                UI.Label{ text = fmtPct(p), style = { color = "@gold", width = 58, textAlign = "right" } },
            } },
            UI.Bar{ value = p / 100, color = barColor, style = { height = 4, marginTop = 3, marginBottom = 3 } },
            UI.Label{ text = note or "", class = "dim", style = { fontSize = 12, whiteSpace = "wrap" } },
        } },
    })
end

-- ---- fish detail page

local PERIOD_ORDER = { "dawn", "morning", "noon", "afternoon", "dusk", "night", "latenight", "period_unknown" }
local SEASON_ORDER = { "spring", "summer", "autumn", "winter", "season_unknown" }

-- One bar line: [icon] label ......bar...... count  pct
local function statLine(iconKey, iconTex, label, count, total, color, tip)
    local kids = {}
    if iconKey then table.insert(kids, sheetIcon(iconKey, 20, tip or label))
    elseif iconTex then table.insert(kids, img(iconTex, 20))
    else table.insert(kids, UI.Label{ text = "", style = { width = 20 } }) end
    local p = pct(count, total)
    table.insert(kids, UI.Label{ text = label, style = { width = 170, marginLeft = 6, fontSize = 13 } })
    table.insert(kids, UI.Bar{ value = p / 100, color = color, style = { flexGrow = 1, height = 6 } })
    table.insert(kids, UI.Label{ text = tostring(n0(count)), class = "dim", style = { width = 40, textAlign = "right", fontSize = 13 } })
    table.insert(kids, UI.Label{ text = fmtPct(p), style = { color = "@gold", width = 58, textAlign = "right", fontSize = 13 } })
    return UI.Row{ style = { alignItems = "center", marginBottom = 2 }, children = kids }
end

local function section(box, title, hint)
    box:Add(UI.Row{ style = { marginTop = 10, marginBottom = 4, alignItems = "center" }, children = {
        UI.Label{ text = title, style = { color = "@gold", fontSize = 12 } },
        UI.Label{ text = hint and ("   " .. hint) or "", class = "dim", style = { fontSize = 11 } },
    } })
end

-- t = [name] = n, keyFn(name) -> sort key; listed in the order of `order`, then by count
local function orderedEntries(t, keyFn, order)
    local rank = {}
    for i, k in ipairs(order or {}) do rank[k] = i end
    local list = {}
    for name, n in pairs(t or {}) do table.insert(list, { name = name, count = n, key = keyFn and keyFn(name) or name }) end
    table.sort(list, function(a, b)
        local ra, rb = rank[a.key] or 99, rank[b.key] or 99
        if ra ~= rb then return ra < rb end
        if a.count ~= b.count then return a.count > b.count end
        return tostring(a.name) < tostring(b.name)
    end)
    return list
end

local function buildFishDetail(box, fish, f, selTotal)
    local loc = A.selLoc
    -- header: back button + fish
    box:Add(UI.Row{ style = { alignItems = "center", marginBottom = 4 }, children = {
        UI.Button{ text = "<  Back to rates", onClick = safe("back", function() A.selFish = nil; A.uiDirty = true end) },
        spacer(),
    } })
    box:Add(rowBox({
        img(iconFor(fish, "fishline"), 40),
        UI.Column{ style = { flexGrow = 1, marginLeft = 10 }, children = {
            UI.Row{ style = { alignItems = "center" }, children = {
                UI.Label{ text = fish, class = "title", style = { fontSize = 18 } },
                UI.Label{ text = "   " .. tostring(f.cat or ""), class = "dim" },
            } },
            UI.Label{ text = string.format("%d caught for this choice  -  %s of its catches", n0(f.n), fmtPct(pct(f.n, selTotal))),
                class = "bright", style = { fontSize = 13 } },
        } },
    }))

    -- summary facts
    local here = collect(loc, ALL, ALL)[fish]
    local hereN = here and here.n or f.n
    local locN = locTotal(loc)
    local first, last, seen = nil, nil, 0
    for _, r in ipairs(A.data.recent) do
        if type(r) == "table" and r.fish == fish and r.loc == loc then
            first = first or r.at
            last = r.at
            seen = seen + (r.n or 1)
        end
    end
    local facts = {
        string.format("At %s: %d of %d catches (%s), any bait, day and night.", loc, n0(hereN), n0(locN), fmtPct(pct(hereN, locN))),
    }
    if here then
        local best = sortedCounts(here.baits)[1]
        if best then
            table.insert(facts, string.format("Best bait here: %s, %d of %d %s (%s).", best.name, n0(best.count), n0(hereN), fish,
                fmtPct(pct(best.count, hereN))))
        end
        -- how often this bait brings this fish (catch rate of the bait for this fish)
        if A.selBait ~= ALL then
            local baitN = (baitTotals(loc))[A.selBait] or 0
            table.insert(facts, string.format("With %s here, %s of the catches are %s.", A.selBait, fmtPct(pct((here.baits or {})[A.selBait] or 0, baitN)), fish))
        end
    end
    if first then table.insert(facts, "First seen (history): " .. first .. "     Last: " .. last) end
    for _, line in ipairs(facts) do
        box:Add(UI.Label{ text = line, class = "dim", style = { whiteSpace = "wrap", fontSize = 13 } })
    end

    local timed = 0
    for _, v in pairs(f.p) do timed = timed + v end

    section(box, "DAY / NIGHT")
    for _, e in ipairs(orderedEntries(f.days, nil, { "Day", "Night", "?" })) do
        box:Add(statLine(e.name, nil, DAY_LABEL[e.name] or e.name, e.count, f.n, "#B89A5E", DAY_TIP[e.name]))
    end

    section(box, "TIME OF DAY", timed < f.n and string.format("(%d without a game clock)", n0(f.n - timed)) or nil)
    if timed == 0 then box:Add(UI.Label{ text = "No timed catches yet.", class = "dim", style = { fontSize = 12 } }) end
    for _, e in ipairs(orderedEntries(f.p, periodKey, PERIOD_ORDER)) do
        box:Add(statLine(periodKey(e.name), nil, words(e.name), e.count, timed, "#B89A5E"))
    end

    section(box, "SEASON")
    for _, e in ipairs(orderedEntries(f.s, seasonKey, SEASON_ORDER)) do
        box:Add(statLine(seasonKey(e.name), nil, e.name, e.count, timed, "#8FAF7A"))
    end

    section(box, "MOON PHASE")
    local mrank = function(name) return moonKey((f.mk or {})[name], name) or "zz" end
    for _, e in ipairs(orderedEntries(f.m, mrank, { "moon0", "moon1", "moon2", "moon3", "moon4", "moon5", "moon6", "moon7" })) do
        box:Add(statLine(mrank(e.name) ~= "zz" and mrank(e.name) or "period_unknown", nil, e.name, e.count, timed, "#9FB4BE"))
    end

    local depthN, depthSum, lo, hi = 0, 0, nil, nil
    for k, v in pairs(f.d or {}) do
        local m = tonumber(k)
        if m then
            depthN = depthN + v
            depthSum = depthSum + m * v
            lo = (lo == nil or m < lo) and m or lo
            hi = (hi == nil or m > hi) and m or hi
        end
    end
    section(box, "DEPTH", depthN > 0 and string.format("average %.1f m, from %s to %s m", depthSum / depthN,
        tostring(lo), tostring(hi)) or nil)
    if depthN == 0 then
        box:Add(UI.Label{ text = "No depth yet: it comes from the \"Your lure splashes down...\" line, from version 1.5.0 on.",
            class = "dim", style = { fontSize = 12, whiteSpace = "wrap" } })
    else
        local ds = {}
        for k, v in pairs(f.d) do if tonumber(k) then table.insert(ds, { m = tonumber(k), n = v }) end end
        table.sort(ds, function(a, b) return a.m < b.m end)
        for _, e in ipairs(ds) do
            box:Add(statLine(nil, nil, string.format("%s m", tostring(e.m)), e.n, depthN, "#5F8FA8"))
        end
        if depthN < f.n then
            box:Add(UI.Label{ text = string.format("%d catch(es) without a depth", n0(f.n - depthN)), class = "dim",
                style = { fontSize = 11 } })
        end
    end

    if A.selBait == ALL then
        section(box, "BAIT", "at this location")
        for _, e in ipairs(sortedCounts(f.baits)) do
            box:Add(statLine(nil, iconFor(e.name, "hookline"), e.name, e.count, f.n, "#6F95A8"))
        end
    elseif here then
        section(box, "ALL BAIT FOR " .. string.upper(fish), "at this location, day and night")
        for _, e in ipairs(sortedCounts(here.baits)) do
            box:Add(statLine(nil, iconFor(e.name, "hookline"), e.name, e.count, hereN, "#6F95A8"))
        end
    end

    -- every location where this fish was caught
    local locs, grand = {}, 0
    for l, _ in pairs(A.data.agg) do
        local o = collect(l, ALL, ALL)[fish]
        if o and o.n > 0 then locs[l] = o.n; grand = grand + o.n end
    end
    section(box, "LOCATIONS", "where you caught " .. fish)
    for _, e in ipairs(sortedCounts(locs)) do
        local line = statLine(nil, nil, e.name, e.count, grand, "#B89A5E",
            nil)
        box:Add(line)
    end
end

local function selTitle()
    local t = A.selLoc or ""
    t = t .. "   -   " .. (A.selBait == ALL and "all bait" or A.selBait)
    if A.selDay ~= ALL then t = t .. "   -   " .. (DAY_LABEL[A.selDay] or A.selDay) end
    return t
end

local function buildRates(box, fishes, total)
    local everyFish = (A.selBait ~= ALL) and collect(A.selLoc, ALL, ALL) or nil
    for _, e in ipairs(sortedCounts((function()
        local t = {}
        for k, f in pairs(fishes) do t[k] = f.n end
        return t
    end)())) do
        local f = fishes[e.name]
        local note = ""
        if A.selBait == ALL then
            note = "Bait:  " .. splitText(f.baits, f.n)
        elseif A.selDay == ALL then
            note = splitText(f.days, f.n, function(k) return DAY_LABEL[k] or k end)
        end
        local all = everyFish and everyFish[e.name]
        if all and all.n > f.n then
            note = note .. (note ~= "" and "     |     " or "") ..
                string.format("%s of all %s caught here", fmtPct(pct(f.n, all.n)), e.name)
        end
        local lo, hi = nil, nil
        for k, _ in pairs(f.d or {}) do
            local m = tonumber(k)
            if m then lo = (lo == nil or m < lo) and m or lo; hi = (hi == nil or m > hi) and m or hi end
        end
        if lo then
            note = note .. (note ~= "" and "     |     " or "") ..
                (lo == hi and string.format("Depth %s m", tostring(lo)) or string.format("Depth %s-%s m", tostring(lo), tostring(hi)))
        end
        box:Add(fishRow(e.name, f, total, A.selBait == ALL and "#B89A5E" or "#6F95A8", note))
    end
end

local function buildHistory(box)
    local shown = 0
    for i = #A.data.recent, 1, -1 do
        local r = A.data.recent[i]
        if type(r) == "table" and r.loc == A.selLoc and (A.selBait == ALL or r.bait == A.selBait)
            and (A.selDay == ALL or (r.daytime or NOTIME) == A.selDay) then
            shown = shown + 1
            if shown > 60 then break end
            local qty = n0(r.n or 1)
            local f = { n = qty, p = {}, s = {}, m = {}, mk = {} }
            if r.period and r.period ~= "" then f.p[r.period] = qty end
            if r.season and r.season ~= "" then f.s[r.season] = qty end
            if r.moon and r.moon ~= "" then f.m[r.moon] = qty; f.mk[r.moon] = r.moonKey end
            box:Add(rowBox({
                img(iconFor(tostring(r.fish), "fishline"), 26),
                UI.Column{ style = { flexGrow = 1, marginLeft = 8 }, children = {
                    UI.Row{ style = { alignItems = "center" }, children = {
                        UI.Label{ text = tostring(r.fish) .. (qty > 1 and (" x" .. qty) or ""), class = "bright" },
                        UI.Label{ text = "   " .. tostring(r.cat or ""), class = "dim", style = { fontSize = 12 } },
                        spacer(),
                        UI.Label{ text = tostring(r.bait or ""), style = { color = "@gold", fontSize = 13 } },
                    } },
                    UI.Row{ style = { alignItems = "center", marginTop = 2 }, children = {
                        UI.Label{ text = tostring(r.at or "") .. (r.water and ("     " .. r.water .. " water") or "")
                            .. (r.depth and ("     " .. tostring(r.depth) .. " m deep") or ""),
                            class = "dim", style = { fontSize = 12, flexGrow = 1 } },
                        sheetIcon(r.daytime or NOTIME, 20, DAY_TIP[r.daytime or NOTIME]),
                        clockIcons(f),
                    } },
                } },
            }))
        end
    end
    if shown == 0 then
        box:Add(UI.Label{ text = "No catches in the history for this choice yet.", class = "dim", style = { whiteSpace = "wrap" } })
    elseif shown > 60 then
        box:Add(UI.Label{ text = "Showing the 60 latest. Every catch is in angler-catches.csv in your Lua folder.",
            class = "dim", style = { whiteSpace = "wrap", fontSize = 12 } })
    end
end

local function buildDetail()
    local box = A.ui.detail
    box:Clear()
    if not A.selLoc or locTotal(A.selLoc) == 0 then
        A.ui.spotTitle:SetText("No catches yet")
        A.ui.spotInfo:SetText("Pick your bait, then fish: every catch the chat reports as \"You gained an item (...) from fishing\" is logged here.")
        return
    end
    local fishes = collect(A.selLoc, A.selBait, A.selDay)
    local total, kinds = 0, 0
    for _, f in pairs(fishes) do total = total + f.n; kinds = kinds + 1 end
    local waters = {}
    for _, w in ipairs(sortedCounts(A.data.water[A.selLoc])) do table.insert(waters, w.name) end
    local info = string.format("%d catches", n0(total))
    if A.selBait ~= ALL or A.selDay ~= ALL then
        if A.selDay ~= ALL then
            local parent = (baitTotals(A.selLoc))[A.selBait] or 0
            info = info .. string.format(" (%s of the %s catches here)", fmtPct(pct(total, parent)), A.selBait)
        else
            info = info .. string.format(" (%s of this location)", fmtPct(pct(total, locTotal(A.selLoc))))
        end
    end
    info = info .. string.format("   |   %d kinds", kinds)
    if #waters > 0 then info = info .. "   |   " .. table.concat(waters, ", ") .. " water" end
    A.ui.spotTitle:SetText(selTitle())
    A.ui.spotInfo:SetText(info)
    if A.mode == "history" then buildHistory(box)
    elseif A.selFish and fishes[A.selFish] then buildFishDetail(box, A.selFish, fishes[A.selFish], total)
    else A.selFish = nil; buildRates(box, fishes, total) end
end

local function buildLog()
    local box = A.ui.logList
    box:Clear()
    if #A.log == 0 then box:Add(UI.Label{ text = "Nothing logged yet.", class = "dim" }) end
    local first = math.max(1, #A.log - 59)
    for i = #A.log, first, -1 do
        box:Add(UI.Label{ text = A.log[i], style = { whiteSpace = "wrap", fontSize = 12 } })
    end
end

local function updateStatus()
    if not A.ui.win then return end
    local where = locationName()
    local w = waterHere()
    A.ui.status:SetText(where .. (w and ("   |   " .. w .. " water") or ""))
    local picked = (A.bait ~= PICK)
    A.ui.baitLbl:SetText(picked and ("On the hook: " .. A.bait) or "On the hook: PICK YOUR BAIT")
    A.ui.baitLbl:SetStyle({ color = picked and "@gold" or "#E05050" })
    A.ui.baitDrop:SetStyle({ color = picked and "@text" or "#E05050" })
    local n = #A.data.pending
    A.ui.pendingBtn:SetVisible(n > 0)
    if n > 0 then A.ui.pendingBtn:SetText(string.format("%d catch%s need%s a bait", n, n == 1 and "" or "es", n == 1 and "s" or "")) end
    if A.ui.hudBtn then
        A.ui.hudBtn:SetTooltip(string.format("Angler's Logbook\n%s: %d catches\nBait: %s", where, n0(locTotal(where)), A.bait))
    end
end

-- Banner fills the window width: show the left part of the 1024-wide picture, never stretch it.
local function fitBanner()
    local b = A.ui.banner
    if not b or not A.ui.head then return end
    local w = A.ui.head:GetSize()
    if type(w) ~= "number" or w <= 0 or w == A.bannerW then return end
    A.bannerW = w
    b:SetSize(w, 72)
    b:SetUV(0, 0, math.min(1, w / 1024), 1)
end

local refreshUI = function()
    A.uiDirty = false
    updateStatus()
    if not A.ui.win or not A.ui.win:IsShown() then return end
    fitBanner()
    if A.tab == "log" then buildLog(); return end
    if not A.selLoc or locTotal(A.selLoc) == 0 then
        local here = locationName()
        if locTotal(here) > 0 then A.selLoc = here
        else
            local list = sortedLocations()
            A.selLoc = list[1] and list[1].name or nil
        end
        A.selBait, A.selDay = ALL, ALL
    end
    if A.selLoc and A.selBait ~= ALL and not (A.data.agg[A.selLoc] or {})[A.selBait] then A.selBait, A.selDay = ALL, ALL end
    if A.selLoc and A.selBait ~= ALL and A.selDay ~= ALL and not ((A.data.agg[A.selLoc] or {})[A.selBait] or {})[A.selDay] then
        A.selDay = ALL
    end
    buildTree()
    buildDetail()
    A.ui.modeRates:SetStyle({ color = A.mode == "rates" and "@gold" or "@text-dim" })
    A.ui.modeHist:SetStyle({ color = A.mode == "history" and "@gold" or "@text-dim" })
    A.ui.resetBtn:SetText(A.resetArmed and "Click again to reset" or "Reset location")
end

setBait = function(bait)
    A.bait = bait
    saveSettings()
    if A.ui.baitDrop then A.ui.baitDrop:SetChoices(baitChoices()); A.ui.baitDrop:SetValue(bait) end
    addLog("Bait on the hook: " .. bait)
    A.uiDirty = true
end

local function exportCsv()
    local path = (ShroudLuaPath or "") .. "/angler-export.csv"
    local fh, err = io.open(path, "w")
    if not fh then say("Export failed: " .. tostring(err)); return end
    fh:write("location,bait,daytime,fish,category,count\n")
    for loc, baits in pairs(A.data.agg) do
        for bait, days in pairs(baits) do
            for day, box in pairs(days) do
                for fish, f in pairs(box) do
                    fh:write(string.format("\"%s\",\"%s\",\"%s\",\"%s\",\"%s\",%d\n", loc, bait, DAY_LABEL[day] or day,
                        fish, f.cat or "", n0(f.n)))
                end
            end
        end
    end
    fh:close()
    say("Logbook exported to " .. path)
    addLog("Exported to " .. path)
end

local function resetLocation(loc)
    A.data.agg[loc] = nil
    A.data.water[loc] = nil
    for i = #A.data.recent, 1, -1 do
        if type(A.data.recent[i]) ~= "table" or A.data.recent[i].loc == loc then table.remove(A.data.recent, i) end
    end
    save()
    addLog("Reset location " .. loc)
end

local function buildWindow()
    local ui = A.ui
    ui.status = UI.Label{ text = "-", class = "bright", style = { flexShrink = 1 } }
    ui.baitLbl = UI.Label{ text = "-", style = { color = "#E05050", flexShrink = 1 } }
    ui.baitDrop = UI.Dropdown{ choices = baitChoices(), value = A.bait, style = { width = 150 },
        tooltip = "The bait on your hook. Every catch is logged with it.",
        onChange = safe("baitpick", function(_, value)
            setBait(value)
            if value ~= PICK and #A.data.pending > 0 then A.pickDirty = true end
        end) }
    ui.pendingBtn = UI.Button{ text = "", visible = false, style = { color = "#E05050", marginLeft = 8 },
        tooltip = "Catches made with no bait picked: say which bait it was",
        onClick = safe("pending", function() showPick() end) }
    ui.tabBook = UI.Button{ text = "Logbook", onClick = safe("tab", function() setTab("book") end) }
    ui.tabLog = UI.Button{ text = "Log", onClick = safe("tab", function() setTab("log") end) }

    ui.spotList = UI.Scroll{ style = { flexGrow = 1 } }
    ui.spotTitle = UI.Label{ text = "", class = "title", style = { fontSize = 17, flexShrink = 1 } }
    ui.spotInfo = UI.Label{ text = "", class = "dim", style = { whiteSpace = "wrap", fontSize = 13 } }
    ui.detail = UI.Scroll{ style = { flexGrow = 1, marginTop = 6 } }
    ui.modeRates = UI.Button{ text = "Rates", tooltip = "Catch rates in % for this choice",
        onClick = safe("mode", function() A.mode = "rates"; A.selFish = nil; A.uiDirty = true end) }
    ui.modeHist = UI.Button{ text = "Catches", tooltip = "Each catch, with its time of day, season and moon",
        onClick = safe("mode", function() A.mode = "history"; A.selFish = nil; A.uiDirty = true end) }
    ui.resetBtn = UI.Button{ text = "Reset location", tooltip = "Delete every catch logged at this location",
        onClick = safe("reset", function()
            if not A.selLoc then return end
            if not A.resetArmed then A.resetArmed = true; A.uiDirty = true; return end
            resetLocation(A.selLoc)
            A.selLoc, A.selBait, A.selDay, A.resetArmed = nil, ALL, ALL, false
            A.uiDirty = true
        end) }

    ui.book = UI.Row{ style = { flexGrow = 1, marginTop = 6, alignItems = "stretch" }, children = {
        UI.Column{ class = "inset", style = { width = 220, padding = 6, marginRight = 8 }, children = {
            UI.Label{ text = "LOCATION  /  BAIT  /  DAYTIME", style = { color = "@gold", fontSize = 12, marginBottom = 2 } },
            ui.spotList,
        } },
        UI.Column{ style = { flexGrow = 1, flexShrink = 1 }, children = {
            UI.Row{ style = { alignItems = "center" }, children = { ui.spotTitle, spacer(), ui.resetBtn } },
            ui.spotInfo,
            UI.Row{ style = { marginTop = 4 }, children = { ui.modeRates, ui.modeHist } },
            ui.detail,
        } },
    } }

    ui.logList = UI.Scroll{ style = { flexGrow = 1 } }
    ui.chatToggle = UI.Toggle{ text = "Print each catch in chat", value = A.chatCatches,
        onChange = safe("chat", function(_, v) A.chatCatches = v; saveSettings() end) }
    ui.logCol = UI.Column{ visible = false, style = { flexGrow = 1, marginTop = 6 }, children = {
        UI.Row{ style = { alignItems = "center" }, children = {
            ui.chatToggle, spacer(),
            UI.Button{ text = "Export CSV", tooltip = "Writes angler-export.csv in your Lua folder",
                onClick = safe("export", exportCsv) },
            UI.Button{ text = "Clear log", onClick = safe("clear", function() A.log = {}; A.uiDirty = true end) },
        } },
        UI.Label{ text = "Catches, bait changes and lines the add-on could not read", class = "dim",
            style = { fontSize = 12, marginTop = 4, marginBottom = 4 } },
        ui.logList,
    } }

    local banner = tex("banner")
    ui.head = UI.Column{ style = { width = "100%", height = 72 } }
    if type(banner) == "number" and banner >= 0 then
        ui.banner = UI.Image{ texture = banner, width = 600, height = 72 }
        ui.banner:SetUV(0, 0, 600 / 1024, 1)
        ui.head:Add(ui.banner)
    else
        ui.head:Add(UI.Label{ text = "ANGLER'S LOGBOOK", class = "title" })
    end

    ui.win = UI.Window{ id = "anglerbook", title = "Angler's Logbook", width = 680, height = 620,
        minWidth = 600, minHeight = 400, escCloses = true, style = { padding = 8 },
        onShow = function() A.bannerW = nil; A.uiDirty = true end,
        children = {
            ui.head,
            UI.Row{ class = "inset", style = { paddingLeft = 8, paddingRight = 8, paddingTop = 5, paddingBottom = 5,
                marginTop = 6, alignItems = "center" }, children = {
                ui.status, spacer(), ui.baitLbl } },
            UI.Row{ style = { marginTop = 6, alignItems = "center" }, children = {
                ui.tabBook, ui.tabLog, ui.pendingBtn, spacer(),
                UI.Label{ text = "Bait  ", class = "dim" }, ui.baitDrop } },
            ui.book,
            ui.logCol,
        } }

    ui.hudBtn = UI.IconButton{ texture = tex("badge"), tooltip = "Angler's Logbook",
        onClick = safe("hud", function()
            if ui.win:IsShown() then ui.win:Hide() else ui.win:Show() end
        end) }
    ui.hud = UI.HudFrame{ id = "anglerhud", x = 40, y = 360, width = 40, height = 40, children = { ui.hudBtn } }

    buildPickWindow()
    setTab("book")
end

local function toggleWindow()
    if not A.ui.win then return end
    if A.ui.win:IsShown() then A.ui.win:Hide() else A.ui.win:Show() end
end

-- ------------------------------------------------------------------ commands

local function runCommand(args)
    local a = trim(type(args) == "table" and table.concat(args, " ") or tostring(args or ""))
    local cmd, rest = a:match("^(%S*)%s*(.-)$")
    cmd = string.lower(cmd or "")
    if cmd == "" then
        toggleWindow()
    elseif cmd == "test" then
        onChatLine("System", "", "You gained an item (" .. (rest ~= "" and rest or "Bass (Fish)") .. ") from fishing.")
    elseif cmd == "time" then
        local c, why = clockNow()
        if c then
            say(string.format("Game clock: %s (%s), %s, %s", words(c.period), DAY_LABEL[c.daytime], c.season, c.moon))
        else
            say("Game clock: none (" .. tostring(why) .. ")")
        end
    elseif cmd == "pick" then
        showPick()
    elseif cmd == "export" then
        exportCsv()
    else
        say("/angler - open the logbook | /angler time - game clock | /angler pick - pending catches | /angler test Bass (Fish) - fake a catch | /angler export")
    end
end

-- ------------------------------------------------------------------ callbacks

local function cacheIcons(items)
    if type(items) ~= "table" then return end
    for _, it in ipairs(items) do
        if type(it) == "table" and type(it.name) == "string" and type(it.icon) == "number" and it.icon >= 0 then
            A.icons[it.name] = it.icon
            A.icons[cleanBaitName(it.name)] = it.icon
        end
    end
end

local function onStart()
    loadData()
    cacheIcons(ShroudGetInventoryItems())
    buildWindow()
    Shroud.Command{ name = "angler", help = "Angler's Logbook: open the window. /angler time | pick | test <Fish (Cat)> | export",
        run = safe("command", runCommand) }
    Shroud.Keybind{ id = "toggle", label = "Open / close the Angler's Logbook", onPress = safe("key", toggleWindow) }
    A.started = true
    if #A.data.pending > 0 then A.pickDirty = true end
    addLog("Angler's Logbook " .. A.VERSION .. " started")
end

local function onUpdate()
    if not A.started then return end
    local t = now()
    if A.pickDirty then
        A.pickDirty = false
        showPick()
    end
    if A.uiDirty and t >= A.nextUI then
        A.nextUI = t + 0.5
        refreshUI()
    elseif t >= A.nextStatus then
        A.nextStatus = t + 1
        updateStatus()
        if A.ui.win and A.ui.win:IsShown() then fitBanner() end
    end
end

ShroudOnStart = safe("ShroudOnStart", onStart)
ShroudOnUpdate = safe("ShroudOnUpdate", onUpdate)
ShroudOnConsoleInput = safe("ShroudOnConsoleInput", onChatLine)
ShroudOnItemsGained = safe("ShroudOnItemsGained", cacheIcons)
ShroudOnInventoryChanged = safe("ShroudOnInventoryChanged", function()
    if not A.started then return end
    cacheIcons(ShroudGetInventoryItems())
end)
ShroudOnSceneLoaded = safe("ShroudOnSceneLoaded", function() A.uiDirty = true end)
