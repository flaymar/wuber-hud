-- A very small World of Warcraft for the tests: a clock, timers, events, whispers between windows, and frames that do nothing.
-- It loads the real WuberHud.lua. No pictures are tested, only what the add-on decides and sends.
local M = { clock = 0, base = 1798800000, windows = {}, chat = {}, hidden = {}, errors = {}, lose = 0, offline = {} }
local FILE = (arg and arg[0] or "tests/run.lua"):gsub("[^/\\]*$", "") .. "../WuberHud/WuberHud.lua"
local NOT_FOUND = "No player named '%s' is currently playing."
local unpack = table.unpack or unpack

function M.reset()
	M.clock, M.windows, M.chat, M.hidden, M.errors, M.lose, M.offline, M.wire = 0, {}, {}, {}, {}, 0, {}, {}
	math.randomseed(7)
end
local function guard(what, fn, ...)
	local ok, err = xpcall(fn, function(e) return debug.traceback(tostring(e), 2) end, ...)
	if not ok then M.errors[#M.errors + 1] = what .. ": " .. err end
	return ok
end

local NUMBER = { GetWidth = 420, GetHeight = 420, GetScale = 1, GetEffectiveScale = 1, GetAlpha = 1, GetFrameLevel = 1, GetStringWidth = 50,
	GetStringHeight = 12, GetLeft = 100, GetRight = 500, GetTop = 500, GetBottom = 100, GetNumPoints = 0, GetID = 1, GetUnboundedStringWidth = 50 }
local function frames(window)
	local meta = {}
	local function new(name)
		local f = setmetatable({ events = {}, scripts = {}, shown = true, name = name }, meta)
		window.frames[#window.frames + 1] = f
		return f
	end
	local methods = {
		RegisterEvent = function(f, e) f.events[e] = true end, RegisterUnitEvent = function(f, e) f.events[e] = true end,
		UnregisterEvent = function(f, e) f.events[e] = nil end, UnregisterAllEvents = function(f) f.events = {} end,
		SetScript = function(f, e, fn) f.scripts[e] = fn end, GetScript = function(f, e) return f.scripts[e] end, HookScript = function() end,
		Show = function(f) f.shown = true end, Hide = function(f) f.shown = false end, SetShown = function(f, v) f.shown = v and true or false end,
		IsShown = function(f) return f.shown end, IsVisible = function(f) return f.shown end, IsMouseOver = function() return false end,
		SetText = function(f, t) f.text = t end, GetText = function(f) return f.text or "" end, GetName = function(f) return f.name end,
		GetCenter = function() return 300, 300 end, GetSize = function() return 420, 420 end, GetFont = function() return "", 12, "" end,
		GetPoint = function() return "CENTER", nil, "CENTER", 0, 0 end, GetParent = function() return window.env.UIParent end, GetChildren = function() end,
		GetTextColor = function() return 1, 1, 1 end, IsOwned = function() return false end, IsForbidden = function() return false end,
	}
	meta.__index = function(_, k)
		if methods[k] then return methods[k] end
		if NUMBER[k] then return function() return NUMBER[k] end end
		if type(k) ~= "string" or not k:match("^%u") then return nil end
		if k:match("^Create") then return function() return new() end end
		return function() end
	end
	return new
end

-- A window: one character with the HUD. db: its saved data. Fields: say (what it printed), model, NS, W, db
-- words: a made-up translation, to see that nothing goes by the English text
function M.window(name, db, words, kit)
	local w = { name = name, db = db or {}, frames = {}, timers = {}, say = {}, listens = {} }
	local env = setmetatable({}, { __index = _G })
	w.env, env._G = env, env
	local new = frames(w)
	env.CreateFrame = function(_, n) local f = new(n) if n then env[n] = f end return f end
	for _, n in ipairs({ "UIParent", "Minimap", "GameTooltip" }) do env[n] = new(n) end
	env.WuberHudDB = w.db
	env.time = function(t) if t then return os.time(t) end return M.base + math.floor(M.clock) end
	env.GetServerTime = function() return env.time() end
	env.GetTime = function() return M.clock end
	env.date = function(f, t) return os.date(f, t or env.time()) end
	env.print = function(t) w.say[#w.say + 1] = tostring(t) end
	env.unpack, env.tinsert = unpack, table.insert
	env.strsplit = function(sep, s) local o = {} for x in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do o[#o + 1] = x end return unpack(o) end
	env.hooksecurefunc = function() end
	env.geterrorhandler = function() return function(e) M.errors[#M.errors + 1] = "error handler: " .. tostring(e) end end
	env.SlashCmdList, env.UISpecialFrames, env.SOUNDKIT, env.STANDARD_TEXT_FONT = {}, {}, {}, ""
	env.ERR_CHAT_PLAYER_NOT_FOUND_S = NOT_FOUND
	env.InCombatLockdown, env.IsInGroup, env.IsInRaid = function() return false end, function() return false end, function() return false end
	env.GetNumGroupMembers, env.UnitName, env.UnitExists = function() return 0 end, function() return name end, function() return false end
	env.PlaySound, env.PlaySoundFile, env.StopSound = function() end, function() end, function() end
	env.C_CVar = { GetCVar = function() end, SetCVar = function() end }
	env.C_Item = { GetItemCount = function() return w.shards or 99 end }
	env.C_Timer = {
		After = function(s, fn) table.insert(w.timers, { at = M.clock + s, fn = fn }) end,
		NewTicker = function(s, fn) local t = { at = M.clock + s, every = s, fn = fn } table.insert(w.timers, t) return { Cancel = function() t.dead = true end } end,
	}
	w.filters = {}
	env.ChatFrame_AddMessageEventFilter = function(e, fn) if e == "CHAT_MSG_SYSTEM" then table.insert(w.filters, fn) end end
	local function missing(to)
		local line = NOT_FOUND:format(to)
		for _, fn in ipairs(w.filters) do if fn(nil, nil, line) then w.hid = (w.hid or 0) + 1 return M.event(w, "CHAT_MSG_SYSTEM", line) end end
		w.say[#w.say + 1] = line
		M.event(w, "CHAT_MSG_SYSTEM", line)
	end
	env.C_ChatInfo = {
		RegisterAddonMessagePrefix = function(p) assert(#p <= 16, "prefix too long") end,
		SendChatMessage = function(text, kind, _, to)
			assert(#text <= 255, "chat message over 255 bytes")
			table.insert(M.chat, { at = M.clock, from = name, to = to, text = text, kind = kind })
		end,
		SendAddonMessage = function(prefix, text, kind, to)
			assert(prefix == "WuberHUD" or prefix == "WUBERHUDGIFT", "foreign prefix " .. prefix)
			assert(kind == "WHISPER" and type(to) == "string", "not a whisper")
			assert(#text < 255, "over 255 bytes")
			if w.held then return 3 end
			table.insert(M.hidden, { at = M.clock, from = name, to = to, prefix = prefix, text = text })
			table.insert(M.wire, { at = M.clock + 0.2, from = name, to = to, prefix = prefix, text = text, missing = missing })
			return 0
		end,
	}
	-- Wuber, as little of it as the HUD needs
	local function key(n) return (n:gsub("^(%S+ %S+)%-.+$", "%1"):lower()) end
	local W = {
		Listen = function(e, fn) w.listens[e] = w.listens[e] or {} table.insert(w.listens[e], fn) end, On = function() end,
		Key = key, Short = function(n) return n:match("^%S+") end, Full = function(n) return (n:gsub("^(%S+ %S+)%-.+$", "%1")) end,
		ShowName = function(n) return n end, drivers = {}, DriverList = { CLOSE_FARE = 5000 },
		Me = function() return name end, myKey = key(name), PlaceLabel = function(p) return p end,
		MoneyIcons = function(c) return ("%.2f gold"):format((c or 0) / 10000) end,
		Plain = function(v) return v end, Str = function(v) return type(v) == "string" and v or nil end, Num = function(v) return type(v) == "number" and v or nil end,
		db = { drive = { log = { rides = {} } } }, Drive = { on = true, customers = {} }, Driver = {},
	}
	W.Drive.CanGift = function(c) return not c.gifted end
	W.Drive.GiftRide = function(c) c.gifted = true return true end
	env.Wuber, w.W = W, W
	setmetatable(env, { __index = function(_, k) return _G[k] end })
	local chunk
	if setfenv then chunk = assert(loadfile(FILE)) setfenv(chunk, env) else chunk = assert(loadfile(FILE, "t", env)) end
	if kit then env.Wuber.Theme = kit({ env = env }) end
	local P = {}
	assert(loadfile((FILE:gsub("WuberHud%.lua$", "Locale.lua"))))("WuberHud", P)
	if words then P.L = setmetatable({}, { __index = function(_, text) return words(text) end }) end
	chunk("WuberHud", P)
	w.NS = env.WuberHudAPI
	M.windows[#M.windows + 1] = w
	M.event(w, "PLAYER_LOGIN")
	return w
end
function M.close(w) for i, x in ipairs(M.windows) do if x == w then table.remove(M.windows, i) end end end
function M.event(w, e, ...)
	for _, f in ipairs({ unpack(w.frames) }) do
		if f.events[e] and f.scripts.OnEvent then guard(e, f.scripts.OnEvent, f, e, ...) end
	end
end
function M.fire(w, e, ...) for _, fn in ipairs(w.listens[e] or {}) do guard(e, fn, ...) end end

-- Time passes, in steps of a fifth of a second
function M.run(seconds)
	local stop = M.clock + seconds
	while M.clock < stop - 0.001 do
		M.clock = M.clock + 0.2
		for _, w in ipairs({ unpack(M.windows) }) do
			if not w.closed then
				for _, t in ipairs({ unpack(w.timers) }) do
					if not t.dead and M.clock >= t.at then
						if t.every then t.at = M.clock + t.every else t.dead = true end
						guard("timer", t.fn)
					end
				end
				for i = #w.timers, 1, -1 do if w.timers[i].dead then table.remove(w.timers, i) end end
			end
		end
		for i = #M.wire, 1, -1 do
			local m = M.wire[i]
			if M.clock >= m.at then
				table.remove(M.wire, i)
				local to
				for _, w in ipairs(M.windows) do if w.name:lower() == m.to:lower() then to = w end end
				if M.offline[m.to] or (to and to.closed) then guard("not found", m.missing, m.to)
				elseif to and not (M.lose > 0 and math.random() < M.lose) then M.event(to, "CHAT_MSG_ADDON", m.prefix, m.text, "WHISPER", m.from .. "-SomeRealm7") end
			end
		end
	end
end

-- A driver's doings
function M.book(w, name) local c = { name = name, key = w.W.Key(name), price = 10000, state = "joined" } w.W.Drive.customers[c.key] = c return c end
function M.pay(w, name, copper, mine, from, price) M.fire(w, "DRIVE_PAID", name, copper or 10000, price and math.max(0, (copper or 10000) - price) or 0, from, mine ~= false, "t", price) end
function M.leave(w) w.W.Drive.customers = {} end
function M.ride(w, name) -- booked, landed, paid, gone; the next one can count right after
	local c = M.book(w, name)
	M.run(6)
	c.state = "arrived"
	if not c.gifted then M.pay(w, name) end
	M.leave(w)
	M.run(95)
	return c
end
function M.tally(w, name) return w.db.gifts and w.db.gifts.tally and w.db.gifts.tally[w.W.Key(name)] end
function M.told(to, from) -- the free-ride whispers a rider got
	local o = {}
	for _, m in ipairs(M.hidden) do if m.prefix == "WuberHUD" and m.to == to and (not from or m.from == from) then o[#o + 1] = m.text end end
	return table.concat(o, " ")
end
return M
