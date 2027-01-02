-- Wuber HUD Companion (unofficial): for drivers who leave their Warlocks summoning on a second screen while they
-- play another character. Two things:
--   1. The link: a small live view of your driver's Wuber HUD on another character of yours (another account).
--      It whispers only between your own two characters (addon prefix WUBERHUD), never on Wuber's channels.
--   2. The history: fares, gold, tips and time open, day by day, kept on this account (/wuhud history).
-- Needs Wuber and Wuber HUD (it uses the HUD's reading of Wuber). Not made by the Wuber team.
-- Licence: GPL-3.0-only, as Wuber.

local W, NS = Wuber, WuberHudAPI
if type(W) ~= "table" or type(NS) ~= "table" then return end
local L = NS.L or setmetatable({}, { __index = function(_, text) return text end }) -- (l10n) the words players see: the HUD's Locale.lua

---------------------------------------------------------------------------
-- The link: a small view of my driver's HUD on another character of mine (another account).
--   Driver:  /wuhud send Name Surname    sends a summary by hidden addon whisper, to that one character
--   Viewer:  /wuhud watch Name Surname   shows it, from that one character
-- Both are saved per character (WuberHudDB.send, .watch), so each window has its own part. It only passes information on: the
-- view has no buttons, and nothing done in one window ever acts in the other.
-- Messages (prefix WUBERHUD), fields after "~":
--   S 1 place price verdict colour mine total share fair speed colour free colour ready colour shift need line best top   (driver to viewer)
--        need: what needs me, "wait,ready,price,edge,low15000": a rider waits, not ready, too dear to share, near the top, could ask more
--   X 1                                                                                                     (the driver closed)
--   T 1 run left best tier nova     my run of fares, the seconds left to keep it, the best one, GLOW UP's tier and SUPERNOVA's minutes
--   R 1 name stage price            a rider of mine: 1 asked, 2 joined, 3 summoning, 4 arrived, 0 gone
--   P 1 name copper tip run best    a fare
--   N 1 name;name;...   who the viewer's Wuber lists at that place: a rider is told of more drivers than a driver is
--   A 1 kind title sub              what Wuber's big button on the driver's window says it does next ("Summon Pancake"):
--        kind go / alert (a click is wanted there), wait, idle. Words only: the player still presses that button on that window.
---------------------------------------------------------------------------
do
local PREFIX = "WUBERHUD"
local EVERY, URGENT = 10, 3       -- s between two summaries, and while something needs me
local NAMES_EVERY = 60
local STALE, GONE = 35, 300       -- s without a word: "No signal", then hidden
local AWAY = 60                   -- s of quiet after the game says the other one is not online
local SETTLED = 60                -- s mine is off the shared price, but still sharing, before that is an alert: drivers come and go
local FLASH = 10                  -- s the frame flashes when something starts to need me
local ASK_AGAIN = 30              -- s between two A that say the same, while a click is wanted (so a lost one is made good)
local NAG, NAG_SOUND = 20, 60     -- s a click has been wanted before the view flashes again, and plays the sound again
local ASK_OLD = 75                -- s without an A before what it said is dropped

local RUN_GAP = 600               -- s between two fares that end a run (as Wuber's own "Run of N")
local TOTALS = 20                 -- s between two T

local lastSent, awayTill, lastState = -1000, -1000, nil
local lastSum, lastTot, totSign = -1000, -1000, nil -- when the last S and the last T went, and what that T said
local offBest, offSince = nil, 0  -- the shared price when mine is another one that still shares, and since when
local view, last, heardAt, namesAt, flashTill, flashColour = nil, nil, nil, -1000, 0, nil
local demo = nil                  -- while a demo runs: what `last` was
local askSign, askSent = nil, -1000 -- the driver's side: the last A sent, and when
local ask = nil                   -- the viewer's side: { kind, title, sub, at, nag, sound, heard }, what the driver's button wants

local function db() return WuberHudDB end
function NS.sends() return db() and db().send ~= nil end

local function clean(v)
	return (tostring(v == nil and "" or v):gsub("[~|%c]", " "))
end

local function whisper(to, ...)
	local CI = C_ChatInfo
	if type(CI) ~= "table" or type(CI.SendAddonMessage) ~= "function" or GetTime() < awayTill then return false end
	local parts = { ... }
	for i = 1, #parts do parts[i] = clean(parts[i]) end
	lastSent = GetTime()
	return pcall(CI.SendAddonMessage, PREFIX, table.concat(parts, "~"):sub(1, 250), "WHISPER", to)
end

---------------------------------------------------------------------------
-- The driver's side
---------------------------------------------------------------------------

local function code(colour)
	for k, c in pairs(NS.colours) do if c == colour then return k end end
	return "w"
end

-- My run of fares: WuberHudDB.run = { n, at = time() of the last fare, best }. Kept through a /reload; Wuber's own starts again then.
local function runNow()
	local r = db().run
	if type(r) ~= "table" then r = { n = 0, at = 0, best = 0 }; db().run = r end
	local left = RUN_GAP - (time() - r.at)
	if left <= 0 or left > RUN_GAP then return 0, 0, r.best, r end
	return r.n, left, r.best, r
end
local function totals(to)
	local n, left, best = runNow()
	local glow = NS.call("GlowInfo", type(W.Drive) == "table" and W.Drive.GlowInfo or nil)
	local tier, nova = 0, 0
	if type(glow) == "table" then tier, nova = tonumber(glow.tier) or 0, math.ceil((tonumber(glow.left) or 0) / 60) end
	local sign = n .. "~" .. best .. "~" .. tier
	if GetTime() - lastTot < (sign == totSign and TOTALS or 1) then return end
	totSign, lastTot = sign, GetTime()
	whisper(to, "T", "1", n, math.floor(left), best, tier, nova)
end

-- My riders and fares as they come, while I drive and send.
local STAGES = { queued = 1, joined = 2, summoning = 3, arrived = 4 }
local told = setmetatable({}, { __mode = "k" }) -- a rider's row -> the last stage sent
W.Listen("DRIVE_STATE", function(c)
	if not NS.sends() or not lastState or type(c) ~= "table" or c.crewRide then return end
	local stage = STAGES[c.state]
	if not stage or told[c] == stage then return end
	told[c] = stage
	C_Timer.After(stage == 1 and 0.3 or 0, function() -- (the price is put on the row just after)
		if db().send then whisper(db().send, "R", "1", W.ShowName(c.name or "?", "rider"), stage, c.price or 0) end
	end)
end)
W.Listen("DRIVE_REMOVED", function(c)
	if type(c) ~= "table" or not told[c] or c.state == "paid" or c.state == "done" then return end
	told[c] = nil
	if NS.sends() then whisper(db().send, "R", "1", W.ShowName(c.name or "?", "rider"), 0) end
end)
W.Listen("DRIVE_PAID", function(name, copper, tip, _, mine)
	copper, tip = tonumber(copper) or 0, tonumber(tip) or 0
	if copper <= 0 or (mine == false and not (NS.ours and NS.ours(mine))) or type(db()) ~= "table" then return end
	local n, _, best, r = runNow()
	n = n + 1
	if type(W.FX) == "table" then n = math.max(n, tonumber(NS.call("FareRun", W.FX.FareRun)) or 0) end
	r.n, r.at, r.best = n, time(), math.max(best, n)
	if NS.sends() and lastState then whisper(db().send, "P", "1", W.ShowName(name or "?", "rider"), copper, tip, n, r.best) end
end)

-- What Wuber's big button on this window does next, read off the button (never pressed, never changed): sent as A, so the main
-- can say "On Bob: Summon Pancake". The click itself stays here, done by the player.
local function buttonNow()
	local check = NS.tradeAlert and NS.tradeAlert() -- (2.12.0: gold far above what the rider owes, from the HUD's trade check)
	if check then return "alert", check, L["look at the trade window before you accept"] end
	local b = type(W.Drive) == "table" and W.Drive.button
	local plan = type(b) == "table" and b.plan
	if type(plan) ~= "table" then return "idle", "", "" end
	local kind = type(plan.color) == "string" and plan.color or "idle"
	local title = type(plan.title) == "string" and plan.title or ""
	if kind == "idle" or kind == "off" or title == "" then return "idle", "", "" end
	return kind, title, type(plan.sub) == "string" and plan.sub or ""
end
C_Timer.NewTicker(1, function()
	if type(db()) ~= "table" or not db().send or not lastState then askSign = nil return end
	local ok, kind, title, sub = pcall(buttonNow)
	if not ok then return end
	local sign = kind .. "|" .. title
	local wanted = kind == "go" or kind == "alert"
	if sign == askSign and not (wanted and GetTime() - askSent >= ASK_AGAIN) then return end
	askSign, askSent = sign, GetTime()
	whisper(db().send, "A", "1", kind, title:sub(1, 60), sub:sub(1, 90))
end)

-- m: what the HUD shows now; nil: I am not driving.
function NS.drive(m, earn)
	local to = db().send
	if m then totals(to) end
	if not m then
		if lastState then
			lastState = nil
			whisper(to, "X", "1")
		end
		return
	end
	local title, colour = NS.verdict(m)
	local s, l = m.share, m.lights
	-- what needs me, in words: a waiting rider, not ready, or a price nobody shares
	local waiting = l[1].value:find("^WAIT") ~= nil
	local dear = m.top and m.price and m.price > m.top
	local off = m.best and m.price and not dear and m.price ~= m.best and not (m.solo and m.price > m.best) and m.best or nil -- (alone, more than the solo price is my own choice)
	local edge = off and m.price > off
	if off ~= offBest then offBest, offSince = off, GetTime() end
	local needs = {}
	if waiting then needs[#needs + 1] = "wait" end
	if l[3].colour == NS.colours.r then needs[#needs + 1] = "ready" end
	if dear then needs[#needs + 1] = "price" end
	if off and GetTime() - offSince >= SETTLED then needs[#needs + 1] = (edge and "edge" or "low") .. off end
	local need = table.concat(needs, ",")
	local line = waiting and l[1].why or l[3].colour == NS.colours.r and l[3].why
		or dear and L["Your price is too high to share the bookings."]
		or edge and L["Still sharing, but one price cut nearby ends it."]
		or off and (m.solo and L["You're the only driver here: you could ask more."] or L["You could ask more and still share."]) or ""
	local gap = waiting and URGENT or EVERY
	if need == lastState and GetTime() - lastSum < gap - 0.5 then return end
	if need ~= lastState and GetTime() - lastSum < 1 then return end -- (the next look, at most 5 s on, sends it)
	lastState, lastSum = need, GetTime()
	whisper(to, "S", "1", m.place or "", m.price or 0, title, code(colour), s.mine, s.total, NS.percent(s.share or 0), NS.percent(s.fair or 0),
		l[1].value, code(l[1].colour), l[2].value, code(l[2].colour), l[3].value, code(l[3].colour), earn and earn.shiftRate or 0,
		need, line:sub(1, 90), m.solo and math.max(m.best, m.price or 0) or m.best or 0, m.top or m.solo and math.max(m.best, m.price or 0) or 0)
end

local function heardNames(list)
	local good = W.Mod("Net.Discovery").goodName
	for raw in list:gmatch("[^;]+") do
		local name = NS.call("goodName", good, raw)
		if name then NS.hint(name) end
	end
end

---------------------------------------------------------------------------
-- The viewer's side
---------------------------------------------------------------------------

local LINE, WIDTH, PAD = 15, 230, 8

local function placeView()
	view:ClearAllPoints()
	if type(db().viewX) == "number" and type(db().viewY) == "number" then
		view:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", db().viewX, db().viewY)
	else
		view:SetPoint("TOPRIGHT", UIParent, "RIGHT", -260, 160)
	end
end

local function drawView()
	if not view then return end
	local age = heardAt and GetTime() - heardAt
	view:SetShown((db().watch ~= nil or demo ~= nil) and last ~= nil and age ~= nil and age < GONE)
	if not view:IsShown() then return end
	if NS.fun and NS.fun.on() then return NS.fun.draw() end
	local put, C = NS.put, NS.colours
	local stale = age >= STALE
	local function colour(k) return stale and C.x or C[k] or C.w end
	put(view.name, W.Short(db().watch), C.w)
	put(view.place, last[3], C.x)
	put(view.big, stale and L["NO SIGNAL"] or last[5], colour(last[6]))
	put(view.small, stale and (L["Last heard "] .. math.floor(age / 60) .. L["m "] .. math.floor(age % 60) .. L["s ago"])
		or (L["%s of %s rides (%s) - fair: %s"]):format(last[7], last[8], last[9], last[10]), stale and C.x or C.w)
	local bg = colour(last[6])
	view.bg:SetColorTexture(bg[1] * 0.25, bg[2] * 0.25, bg[3] * 0.25, 1)
	for i, l in ipairs(view.lights) do
		local c = colour(last[10 + i * 2])
		put(l.value, last[9 + i * 2], c)
		l.bg:SetColorTexture(c[1] * 0.25, c[2] * 0.25, c[3] * 0.25, 1)
	end
	local shift = tonumber(last[17]) or 0
	-- mine beside the shared price: green when they are the same, red when mine is too high to share, else amber
	local mine, best = tonumber(last[4]) or 0, tonumber(last[20]) or 0
	local top = tonumber(last[21]) or best
	put(view.price, L["Price "] .. NS.coins(mine) .. (best > 0 and (mine == best and L["  = shared"] or L["   Shared "] .. NS.coins(best)) or ""),
		colour(best == 0 and "w" or mine == best and "g" or mine > top and "r" or "a"))
	put(view.money, L["Shift "] .. (shift > 0 and (NS.coins(shift) .. "/h") or "-"), colour("w"))
	local a = not stale and NS.askNow()
	local line = a and (L["On "] .. W.Short(db().watch or L["your driver"]) .. ": " .. a.title) or not stale and last[19] or ""
	put(view.line, line, a and (a.kind == "alert" and C.r or a.wanted and C.g or C.x) or (last[18] or ""):find("[wrp]%a") and C.r or C.a)
	view.line:SetShown(line ~= "")
	view:SetHeight(PAD * 2 + LINE * 3 + 88 + (line ~= "" and LINE * 2 or 0))
end

-- For the lively view (NS.fun): the last S and its age, and until when the edge flashes in which colour; whose it is; a demo on or off.
function NS.viewNow() return last, heardAt and GetTime() - heardAt or 1000, flashTill, flashColour or NS.colours.r end
function NS.viewOf() return db().watch or L["Your driver"] end

-- What the driver's big button wants now, as the last A said ({ kind, title, sub, at, wanted }), or nil.
function NS.askNow()
	if not ask then return nil end
	if GetTime() - ask.heard > ASK_OLD then ask = nil return nil end
	return ask
end
-- A click is wanted on the driver's window: flash (green, red for trouble), and the sound only if it's turned on (WuberHudDB.askSound,
-- off at first: the summoner's own Wuber already rings, so two windows would ring twice).
local function poke(kind, sound)
	flashTill, flashColour = GetTime() + FLASH, kind == "alert" and NS.colours.r or NS.colours.g
	if sound and db().askSound == true then
		if type(PlaySound) == "function" then
			pcall(PlaySound, (type(SOUNDKIT) == "table" and SOUNDKIT.READY_CHECK) or 8960, "Master")
		end
		if type(FlashClientIcon) == "function" then pcall(FlashClientIcon) end
	end
end
-- p: the fields of an A.
function NS.heardAsk(p)
	local kind, title, t = p[3] or "idle", p[4] or "", GetTime()
	if kind == "idle" or title == "" then
		ask = nil
	elseif ask and ask.kind == kind and ask.title == title then
		ask.sub, ask.heard = p[5] or ask.sub, t -- (the same, said again)
	else
		local wanted = kind == "go" or kind == "alert"
		ask = { kind = kind, title = title, sub = p[5] or "", at = t, nag = t, sound = t, heard = t, wanted = wanted }
		if wanted then poke(kind, true) end
	end
	drawView()
end
-- Every few seconds: a click still wanted flashes again, and now and then sounds again.
local function nag()
	local a = NS.askNow()
	if not a or not a.wanted or not last or GetTime() - (heardAt or 0) >= STALE then return end
	local t = GetTime()
	if t - a.nag >= NAG then
		a.nag = t
		local again = t - a.sound >= NAG_SOUND
		if again then a.sound = t end
		poke(a.kind, again)
	end
end
function NS.askSound()
	db().askSound = db().askSound ~= true or nil
	NS.say(db().askSound and L["A sound plays when your summoner needs a click. /wuhud ping turns it off again."]
		or L["No sound when your summoner needs a click (the view still flashes)."])
end
function NS.demoOn() return demo ~= nil end
function NS.viewDemo(on)
	if on then
		if demo then return false end
		demo = { last, heardAt }
		last, heardAt = { "S", "1", "Stormwind", "7500", L["ABOVE YOUR SHARE"], "g", "24", "43", "56%", "42%", "25s", "g", "60%", "a", L["YES"], "g", "462000", "", "", "7500", "7500" }, GetTime()
	elseif demo then
		last, heardAt, demo = demo[1], demo[2], nil
	end
	drawView()
	if NS.menuSync then NS.menuSync() end -- (the menu's history shows the pretend week while the demo runs)
	return true
end

local function buildView()
	local f = CreateFrame("Frame", "WuberHudView", UIParent)
	view = f
	f:Hide()
	f:SetSize(WIDTH, 134)
	f:SetFrameStrata("MEDIUM")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(self) self:StartMoving() end)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		self:SetUserPlaced(false)
		if self:GetLeft() and self:GetTop() then db().viewX, db().viewY = self:GetLeft(), self:GetTop() end
		placeView()
	end)
	local p = CreateFrame("Frame", nil, f) -- (the plain look; NS.fun has its own)
	f.plain = p
	p:SetAllPoints(f)
	f.edge = p:CreateTexture(nil, "BACKGROUND", nil, -8)
	f.edge:SetAllPoints()
	f.edge:SetColorTexture(0.25, 0.25, 0.28, 0.9)
	local bg = p:CreateTexture(nil, "BACKGROUND", nil, -7)
	bg:SetPoint("TOPLEFT", 2, -2)
	bg:SetPoint("BOTTOMRIGHT", -2, 2)
	bg:SetColorTexture(0.05, 0.05, 0.07, 0.92)
	f.name = NS.text(p, "LEFT", "GameFontNormalSmall")
	f.name:SetPoint("TOPLEFT", PAD, -PAD)
	f.place = NS.text(p, "RIGHT")
	f.place:SetPoint("TOPRIGHT", -PAD, -PAD)
	f.bg = p:CreateTexture(nil, "BACKGROUND", nil, -6)
	f.bg:SetPoint("TOPLEFT", PAD, -(PAD + LINE))
	f.bg:SetSize(WIDTH - PAD * 2, 40)
	f.big = NS.text(p, "CENTER", "GameFontNormalLarge")
	f.big:SetPoint("TOP", 0, -(PAD + LINE + 4))
	f.small = NS.text(p, "CENTER")
	f.small:SetPoint("TOP", 0, -(PAD + LINE + 23))
	f.lights = {}
	local each = (WIDTH - PAD * 2 - 8) / 3
	for i, name in ipairs({ L["SPEED"], L["AVAILABLE"], L["READY"] }) do -- (1.2.1: was FREE)
		local l, x, y = {}, PAD + (each + 4) * (i - 1), PAD + LINE + 44
		l.bg = p:CreateTexture(nil, "BACKGROUND", nil, -6)
		l.bg:SetPoint("TOPLEFT", x, -y)
		l.bg:SetSize(each, 32)
		l.name = NS.text(p, "CENTER")
		l.name:SetPoint("TOPLEFT", x, -(y + 4))
		l.name:SetWidth(each)
		NS.put(l.name, name, NS.colours.x)
		l.value = NS.text(p, "CENTER", "GameFontNormalSmall")
		l.value:SetPoint("TOPLEFT", x, -(y + 17))
		l.value:SetWidth(each)
		f.lights[i] = l
	end
	f.price = NS.text(p, "LEFT", "GameFontNormalSmall")
	f.price:SetPoint("TOPLEFT", PAD, -(PAD + LINE + 82))
	f.money = NS.text(p, "LEFT")
	f.money:SetPoint("TOPLEFT", PAD, -(PAD + LINE * 2 + 82))
	f.line = NS.text(p, "LEFT")
	f.line:SetPoint("TOPLEFT", PAD, -(PAD + LINE * 3 + 82))
	f.line:SetWidth(WIDTH - PAD * 2)
	f.line:SetWordWrap(true)
	local wait = 0
	p:SetScript("OnUpdate", function(_, elapsed)
		wait = wait - elapsed
		if wait > 0 then return end
		wait = 0.5
		local on = GetTime() < flashTill and math.floor(GetTime() * 2) % 2 == 0
		local c = flashColour or NS.colours.r
		if on then f.edge:SetColorTexture(c[1], c[2], c[3], 1) else f.edge:SetColorTexture(0.25, 0.25, 0.28, 0.9) end
	end)
	placeView()
end

-- Who my Wuber lists where my driver is, for the driver's list. (Open the Ride tab now and then: Wuber looks for drivers only
-- while its window is open.)
-- The names of the drivers my Wuber has at my driver's place, sent to the driver now and then (N): its HUD keeps them on its
-- list of who was here (NS.hint). Names only; the HUD's counts and list come from the driver's own Wuber.
local function sendNames()
	if not last or GetTime() - heardAt > STALE or GetTime() - namesAt < NAMES_EVERY then return end
	local names, me = {}, W.Key(db().watch)
	for key, d in pairs(W.drivers) do
		if key ~= me and type(d.name) == "string" and type(d.dest) == "string" and d.state ~= "paused" and W.SamePlace(d.dest, last[3]) == true then
			names[#names + 1] = clean(d.name):gsub(";", " ")
		end
	end
	if #names == 0 then return end
	namesAt = GetTime()
	table.sort(names)
	local line = ""
	for _, n in ipairs(names) do
		if #line + #n > 220 then
			whisper(db().watch, "N", "1", line)
			line = ""
		end
		line = line == "" and n or line .. ";" .. n
	end
	whisper(db().watch, "N", "1", line)
end

---------------------------------------------------------------------------
-- Both
---------------------------------------------------------------------------

local function split(text)
	local out = {}
	for f in (text .. "~"):gmatch("([^~]*)~") do out[#out + 1] = f end
	return out
end

local function heard(sender, text)
	local key, p = W.Key(sender), split(text)
	if not key or p[2] ~= "1" then return end
	if db().send and key == W.Key(db().send) then
		awayTill = -1000
		if p[1] == "N" then heardNames(p[3] or "") end
	end
	if db().watch and key == W.Key(db().watch) then
		if not demo and NS.noteLink then NS.noteLink(db().watch, p) end -- (the history, below)
		if demo then -- (kept for afterwards)
			if p[1] == "S" and #p >= 19 then demo = { p, GetTime() } elseif p[1] == "X" then demo = {} end
		elseif p[1] == "S" and #p >= 19 then
			-- (only what was not there a moment ago flashes; a price I could raise in amber, the rest in red)
			local before, news = "," .. (last and last[18] or "") .. ",", nil
			for what in p[18]:gmatch("[^,]+") do
				if not before:find("," .. what .. ",", 1, true) and news ~= "r" then news = (what:find("^low") or what:find("^edge")) and "a" or "r" end
			end
			last, heardAt = p, GetTime()
			if news and not (ask and ask.wanted and GetTime() < flashTill) then flashTill, flashColour = GetTime() + FLASH, NS.colours[news] end -- (a click wanted keeps its green)
			drawView()
			sendNames()
		elseif p[1] == "A" then
			NS.heardAsk(p)
		elseif p[1] == "X" then
			last, ask = nil, nil
			if NS.fun then NS.fun.forget() end
			drawView()
		elseif (p[1] == "T" or p[1] == "R" or p[1] == "P") and NS.fun then
			NS.fun.event(p)
		end
	end
end

-- "No player named X ..." about the one I send to, just after I did: kept out of chat, and quiet for a while.
local function notFound(text)
	text = W.Plain(text)
	local fmt = ERR_CHAT_PLAYER_NOT_FOUND_S
	local to = db() and (db().send or db().watch)
	if type(text) ~= "string" or type(fmt) ~= "string" or not to or GetTime() - lastSent > 10 then return false end
	local pattern = "^" .. fmt:gsub("%%%d?%$?s", "\1"):gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"):gsub("\1", "(.+)") .. "$"
	local name = text:match(pattern)
	return name ~= nil and W.Key(name) == W.Key(to)
end

function NS.pair(what, name)
	local other = what == "send" and "watch" or "send"
	local d = db()
	if name == "" then
		NS.say(d[what] and ("/wuhud " .. what .. L[" is set to "] .. d[what] .. L[". /wuhud "] .. what .. L[" off stops it."])
			or (L["Add the other character's full name: /wuhud "] .. what .. L[" Name Surname"]))
		return
	end
	if name:lower() == "off" then
		if what == "send" and d.send then NS.drive(nil) end
		d[what] = nil
		if what == "watch" then last = nil drawView() end
		NS.say("/wuhud " .. what .. L[" is off on this character."])
		return
	end
	local key = W.Key(name)
	if not key or not name:find("%S+[%s%-]+%S+") then
		NS.say(L["That needs the full name, first name and surname."])
		return
	end
	if key == W.myKey then
		NS.say(L["That's this character. Use the name of the one on your other account."])
		return
	end
	d[what], awayTill, lastState = name, -1000, nil
	if what == "watch" then last = nil drawView() end
	NS.say(what == "send" and (L["Sending to "] .. name .. L[" while you drive. On that character type: /wuhud watch "] .. W.Full(W.Me()))
		or (L["Watching "] .. name .. L[". The view shows up when they drive. On that character type: /wuhud send "] .. W.Full(W.Me())))
	d[other] = nil -- (a character is one or the other)
end

function NS.reset()
	db().viewX, db().viewY = nil, nil
	placeView()
end

function NS.start()
	buildView()
	if NS.fun then NS.fun.take(view) end
	local CI = C_ChatInfo
	if type(CI) == "table" and type(CI.RegisterAddonMessagePrefix) == "function" then pcall(CI.RegisterAddonMessagePrefix, PREFIX) end
	local f = CreateFrame("Frame")
	f:RegisterEvent("CHAT_MSG_ADDON")
	f:RegisterEvent("CHAT_MSG_SYSTEM")
	f:SetScript("OnEvent", function(_, event, a, b, c, d)
		if event == "CHAT_MSG_SYSTEM" then
			if notFound(a) then awayTill = GetTime() + AWAY end
			return
		end
		a, b, c, d = W.Plain(a), W.Plain(b), W.Plain(c), W.Plain(d)
		if a == PREFIX and c == "WHISPER" and type(b) == "string" and type(d) == "string" then heard(d, b) end
	end)
	local add = (type(ChatFrameUtil) == "table" and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
	if type(add) == "function" then add("CHAT_MSG_SYSTEM", function(_, _, text) return notFound(text) end) end
	C_Timer.NewTicker(5, drawView)
	C_Timer.NewTicker(1, nag)
end
end

---------------------------------------------------------------------------
-- The view on my other character, with some life in it: the run of fares, the ride going on, coins and sparks
---------------------------------------------------------------------------
-- Drawn from what the link brings (S, T, R and P); without Wuber's design parts the link's plain view stays. Everything that moves runs
-- on the view's own OnUpdate, so only while it is up. Quiet in combat, and with /wuhud calm: the numbers still change, nothing flies.
do

local WIDE, PAD, GAP = 250, 10, 6
local RUN_GAP = 600        -- s between two fares that end a run (Wuber's own rule for "Run of N")
local HURRY = 120          -- s left at which the run's bar turns amber
local FORGET = 240         -- s after which a ride nothing more is heard of is dropped
local SPARKS = 48          -- flying bits at once, at most
local STEP = 1 / 40        -- s between two frames of it
local COIN_ART = "Interface\\MoneyFrame\\UI-%sIcon"
local LEVELS = { { 50, L["Legendary"] }, { 25, L["Unstoppable"] }, { 10, L["On fire"] }, { 5, L["On a roll"] }, { 2, L["Warming up"] } }
local MILES = { 5, 10, 25, 50, 75, 100, 150, 200, 250, 300, 400, 500 }
local HEAT = { { 0.55, 0.52, 0.68 }, { 1, 0.78, 0.35 }, { 1, 0.62, 0.2 }, { 1, 0.42, 0.18 }, { 0.95, 0.4, 0.95 }, { 1, 0.85, 0.35 } } -- by level, 0 to 5
local ROAD = { 0.1, 0.37, 0.64, 0.9, 1 } -- how far along the car is: asked, joined, summoning, arrived, paid
local STAGE = { L["wants a summon"], L["joined the group"], L["is being summoned"], L["has arrived"], "paid" }

local fun = {}
NS.fun = fun
local view, ui, T, K = nil, nil, nil, nil
local seen, aim = { gold = 0, share = 0, fair = 0, car = 0 }, { gold = 0, share = 0, fair = 0 }
local run = { n = 0, best = 0, till = 0, tier = 0, nova = 0 }
local rides, shown = {}, nil          -- [name] = { name, stage, at, last, price }; the one on the road now
local bits, floats, banner = {}, {}, nil
local painted, ember, clock = nil, 0, 0

local function db() return WuberHudDB end
local function quiet() return db().calm == true or (type(InCombatLockdown) == "function" and InCombatLockdown()) end
local function level(n)
	for i, l in ipairs(LEVELS) do if n >= l[1] then return #LEVELS + 1 - i, l[2] end end
	return 0, nil
end
local function clamp(v) return math.max(0, math.min(1, v)) end

---------------------------------------------------------------------------
-- Things that fly
---------------------------------------------------------------------------

-- art: "star", "circle" (Wuber's), "Gold" or "Silver" (coins). x, y: from the view's top left, y down. fall: px/s2.
local function spark(art, x, y, vx, vy, life, size, colour, fall)
	if quiet() then return end
	local b
	for _, o in ipairs(bits) do if not o.on then b = o break end end
	if not b then
		if #bits >= SPARKS then return end
		b = { tex = ui.sky:CreateTexture(nil, "ARTWORK", nil, 1) }
		bits[#bits + 1] = b
	end
	if art == "Gold" or art == "Silver" then
		b.tex:SetTexture(COIN_ART:format(art))
		b.tex:SetTexCoord(0, 1, 0, 1)
	else
		T.SetIcon(b.tex, art)
	end
	local c = colour or { 1, 1, 1 }
	b.tex:SetVertexColor(c[1], c[2], c[3], 1)
	b.tex:SetSize(size, size)
	b.on, b.x, b.y, b.vx, b.vy, b.life, b.left, b.fall = true, x, y, vx, vy, life, life, fall or 0
	b.tex:Show()
end
local function burst(art, n, x, y, speed, size, colour, fall)
	for _ = 1, n do
		local a, v = math.random() * 2 * math.pi, speed * (0.4 + 0.6 * math.random())
		spark(art, x, y, math.cos(a) * v, math.sin(a) * v - (fall and speed * 0.7 or 0), 0.7 + 0.6 * math.random(), size * (0.7 + 0.6 * math.random()), colour, fall)
	end
end
local function float(text, x, y, colour)
	if quiet() then return end
	local f
	for _, o in ipairs(floats) do if not o.on then f = o break end end
	if not f then
		if #floats >= 4 then return end
		f = { fs = T.WorldText and T.WorldText(T.Text(ui.sky, "heading", "white", "CENTER", "bold")) or T.Text(ui.sky, "heading", "white", "CENTER", "bold") }
		floats[#floats + 1] = f
	end
	f.on, f.x, f.y, f.left = true, x, y, 1.8
	f.fs:SetText(text)
	f.fs:SetTextColor(colour[1], colour[2], colour[3])
	f.fs:Show()
end
local function cheer(text, colour)
	if quiet() then return end
	banner = { left = 2.6, age = 0 }
	ui.banner.text:SetText(text)
	ui.banner.text:SetTextColor(colour[1], colour[2], colour[3])
	ui.banner:SetWidth(math.min(WIDE - 24, (T.MeasureText and T.MeasureText(text, "title", "bold") or 170) * 1.1 + 36))
	ui.banner:ClearAllPoints()
	ui.banner:SetPoint("CENTER", 0, db().viewSmall and 0 or 74) -- (over the gauge: the run's own number stays in sight)
	ui.banner:Show()
end

local function fly(dt)
	for _, b in ipairs(bits) do
		if b.on then
			b.left = b.left - dt
			if b.left <= 0 then
				b.on = false
				b.tex:Hide()
			else
				b.vy = b.vy + b.fall * dt
				b.x, b.y = b.x + b.vx * dt, b.y + b.vy * dt
				b.tex:ClearAllPoints()
				b.tex:SetPoint("CENTER", view, "TOPLEFT", b.x, -b.y)
				b.tex:SetAlpha(math.min(1, 2 * b.left / b.life))
			end
		end
	end
	for _, f in ipairs(floats) do
		if f.on then
			f.left = f.left - dt
			f.y = f.y - 26 * dt
			if f.left <= 0 then
				f.on = false
				f.fs:Hide()
			else
				f.fs:ClearAllPoints()
				f.fs:SetPoint("CENTER", view, "TOPLEFT", f.x, -f.y)
				f.fs:SetAlpha(math.min(1, f.left * 1.4))
			end
		end
	end
	if banner then
		banner.left, banner.age = banner.left - dt, banner.age + dt
		if banner.left <= 0 then
			banner = nil
			ui.banner:Hide()
		else
			local a = banner.age
			ui.banner:SetScale(a < 0.18 and 0.6 + 3 * a or math.max(1, 1.14 - (a - 0.18))) -- (pops up, then settles)
			ui.banner:SetAlpha(math.min(1, banner.left * 2))
		end
	end
end

---------------------------------------------------------------------------
-- The frame
---------------------------------------------------------------------------

local function build(root)
	ui = CreateFrame("Frame", nil, root)
	ui:SetAllPoints(root)
	ui.edge = T.Rounded(ui, "accent", nil, "BACKGROUND", -8, 1)
	ui.fill = T.Rounded(ui, "nightTop", nil, "BACKGROUND", -7)
	local w = WIDE - PAD * 2

	ui.dot = T.Circle(ui, 8, "white", "ARTWORK", 1)
	ui.dot:SetPoint("CENTER", ui, "TOPLEFT", PAD + 7, -20)
	ui.name = K.label(ui, "sub", "white", "LEFT", "bold", "TOPLEFT", PAD + 17, -13, 84)
	ui.glow = K.label(ui, "caption", "gold", "RIGHT", "bold", "TOPRIGHT", -(PAD + 28), -14, 108)
	ui.fold = K.pill(ui, 22, 18, "-", function()
		db().viewSmall = not db().viewSmall or nil
		fun.draw()
	end)
	ui.fold:SetPoint("TOPRIGHT", -PAD, -11)

	-- what the driver's big button wants: "On Bob · Summon Pancake", the click still made there
	local a = K.card(ui, PAD, 34, w, 40)
	ui.ask = a
	a.strip = a:CreateTexture(nil, "ARTWORK", nil, 1)
	a.strip:SetPoint("TOPLEFT", 0, 0)
	a.strip:SetPoint("BOTTOMLEFT", 0, 0)
	a.strip:SetWidth(5)
	a.where = K.label(a, "caption", "muted", "LEFT", "medium", "TOPLEFT", 14, -5, w - 70)
	a.title = K.label(a, "sub", "white", "LEFT", "bold", "TOPLEFT", 14, -19, w - 70)
	a.time = K.label(a, "sub", "white", "RIGHT", "bold", "TOPRIGHT", -12, -12, 50)
	a:Hide()

	-- the share, and gold an hour
	local c = K.card(ui, PAD, 34, w, 98)
	ui.main = c
	c.gauge = K.gauge(c, 52, -52, 32, 42)
	c.part = K.label(c, "heading", "white", "CENTER", "bold", "TOP", 52 - w / 2, -42, 58)
	c.fair = K.label(c, "caption", "muted", "CENTER", "medium", "TOP", 52 - w / 2, -80, 66)
	c.place = K.label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -7, 110)
	c.big = K.label(c, "display", "white", "RIGHT", "bold", "TOPRIGHT", -12, -20, 114)
	c.hour = K.label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -49, 110)
	c.hour:SetText(L["gold an hour"])
	c.word = K.label(c, "sub", "white", "RIGHT", "bold", "TOPRIGHT", -12, -65, 116)
	c.rides = K.label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -80, 110)

	-- the run of fares, and the time left to keep it going
	c = K.card(ui, PAD, 0, w, 56)
	ui.run = c
	c.flame = T.Tex(c, "ms_flame", "ARTWORK", 1)
	c.flame:SetPoint("CENTER", c, "TOPLEFT", 26, -24)
	c.title = K.label(c, "heading", "white", "LEFT", "bold", "TOPLEFT", 48, -8, 122)
	c.word = K.label(c, "caption", "muted", "LEFT", "medium", "TOPLEFT", 48, -28, 100)
	c.time = K.label(c, "sub", "white", "RIGHT", "bold", "TOPRIGHT", -12, -11, 50)
	c.best = K.label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -28, 70)
	c.track = c:CreateTexture(nil, "ARTWORK", nil, 0)
	c.track:SetPoint("BOTTOMLEFT", 12, 7)
	c.track:SetSize(w - 24, 3)
	c.bar = c:CreateTexture(nil, "ARTWORK", nil, 1)
	c.bar:SetPoint("BOTTOMLEFT", 12, 7)
	c.bar:SetSize(1, 3)

	-- the ride: a car on its way from the request to the fare
	c = K.card(ui, PAD, 0, w, 58)
	ui.road = c
	c.from, c.long = 22, w - 44
	c.line = c:CreateTexture(nil, "ARTWORK", nil, 0)
	c.line:SetPoint("LEFT", c, "TOPLEFT", c.from, -20)
	c.line:SetSize(c.long, 3)
	c.done = c:CreateTexture(nil, "ARTWORK", nil, 1)
	c.done:SetPoint("LEFT", c, "TOPLEFT", c.from, -20)
	c.done:SetSize(1, 3)
	c.stops = {}
	for i = 1, 4 do
		c.stops[i] = T.Circle(c, 7, "line", "ARTWORK", 2)
		c.stops[i]:SetPoint("CENTER", c, "TOPLEFT", c.from + c.long * ROAD[i], -20)
	end
	c.swirl = T.Tex(c, "summon", "ARTWORK", 3)
	c.swirl:SetSize(34, 34)
	c.car = T.Tex(c, "ride", "ARTWORK", 4)
	c.car:SetSize(26, 26)
	c.what = K.label(c, "caption", "white", "LEFT", "medium", "BOTTOMLEFT", 12, 8, w - 70)
	c.time = K.label(c, "caption", "muted", "RIGHT", "bold", "BOTTOMRIGHT", -12, 8, 44)

	ui.cells = {}
	local each = (w - GAP * 2) / 3
	for i, name in ipairs({ L["Speed"], L["Price"], L["Ready"] }) do
		local l = K.card(ui, PAD + (each + GAP) * (i - 1), 0, each, 38)
		l.name = K.label(l, "caption", "muted", "CENTER", "medium", "TOP", 0, -5, each - 8)
		l.name:SetText(name)
		l.value = K.label(l, "sub", "white", "CENTER", "bold", "BOTTOM", 0, 5, each - 6)
		ui.cells[i] = l
	end
	ui.warn = T.Text(ui, "caption", "white", "CENTER", "bold")
	ui.warn:SetWidth(w)
	ui.warn:SetWordWrap(true)

	ui.sky = CreateFrame("Frame", nil, ui)
	ui.sky:SetAllPoints(ui)
	ui.sky:SetFrameLevel((ui:GetFrameLevel() or 1) + 20)
	local b = CreateFrame("Frame", nil, ui.sky)
	ui.banner = b
	b:SetSize(200, 40)
	b:SetPoint("CENTER", 0, 0)
	b.edge = T.Rounded(b, "gold", nil, "BACKGROUND", 2, 1)
	b.fill = T.Rounded(b, { 0.08, 0.07, 0.16 }, nil, "BACKGROUND", 3) -- (dark in every theme: its words are bright)
	b.text = T.Text(b, "title", "white", "CENTER", "bold")
	b.text:SetPoint("CENTER", 0, 0)
	b:Hide()
	root:SetWidth(WIDE)
end

---------------------------------------------------------------------------
-- What came over the link
---------------------------------------------------------------------------

local function pick() -- the ride furthest along; of two, who asked first
	local best
	for name, r in pairs(rides) do
		if GetTime() - r.last > FORGET then rides[name] = nil
		elseif not best or r.stage > best.stage or (r.stage == best.stage and r.at < best.at) then best = r end
	end
	return best
end
local function others()
	local n = 0
	for _, r in pairs(rides) do if r ~= shown then n = n + 1 end end
	return n
end

-- p: the fields of a T, R or P (what they hold: the link's comment). lines: whether the view is up.
function fun.event(p)
	if p[1] == "A" then return NS.heardAsk(p) end -- (only the demo sends A this way: the link takes its own)
	local t = GetTime()
	if p[1] == "T" then
		run.n, run.best = tonumber(p[3]) or 0, tonumber(p[5]) or 0
		run.till = t + (tonumber(p[4]) or 0)
		run.tier, run.nova = tonumber(p[6]) or 0, tonumber(p[7]) or 0
	elseif p[1] == "R" then
		local name, stage = p[3] or "?", tonumber(p[4]) or 0
		if stage == 0 then
			if shown and shown.name == name then shown = nil end
			rides[name] = nil
		else
			local r = rides[name]
			if not r then r = { name = name, stage = 0, at = t }; rides[name] = r end
			r.last, r.price = t, tonumber(p[5]) or 0
			if stage > r.stage then
				r.stage = stage
				if ui and view:IsShown() and stage == 4 then burst("star", 6, PAD + ui.road.from + ui.road.long * ROAD[4], ui.roadTop + 20, 60, 9, HEAT[5]) end
			end
		end
	elseif p[1] == "P" then
		local name, copper, tip, n, best = p[3] or "?", tonumber(p[4]) or 0, tonumber(p[5]) or 0, tonumber(p[6]) or 0, tonumber(p[7]) or 0
		local r = rides[name]
		if r then r.stage, r.last, r.paid = 5, t, t end
		local before = run.best
		run.n, run.best, run.till = n, best, t + RUN_GAP
		if ui and view:IsShown() then
			local x, y = WIDE - 40, ui.roadTop + 18
			local fare = copper - tip
			burst("Silver", math.min(10, 4 + math.floor(fare / 2500)), x, y, 90, 13, nil, 260)
			float("+" .. NS.coins(copper), WIDE / 2, y - 6, NS.colours.g)
			local said
			for _, m in ipairs(MILES) do if n == m then said = n .. L[" in a row!"] end end
			if tip > 0 then burst("Gold", math.min(14, 4 + math.floor(tip / 1500)), x, y, 120, 14, nil, 260) end
			if tip >= (W.BALLER_TIP or 50000) then
				cheer(L["Huge tip!"], HEAT[6])
				burst("star", 16, WIDE / 2, ui.top / 2, 170, 12, HEAT[6])
			elseif said then
				local c = HEAT[level(n) + 1]
				cheer(said, c)
				burst("star", 16, WIDE / 2, ui.top / 2, 170, 12, c)
			elseif before >= 10 and n == before + 1 then
				cheer(L["New best run!"], HEAT[6])
				burst("star", 12, WIDE / 2, ui.top / 2, 150, 11, HEAT[6])
			elseif tip > 0 and tip >= fare * 0.5 then
				cheer(L["Nice tip!"], HEAT[2])
			end
		end
	end
	if ui then fun.draw() end
end

function fun.forget() rides, shown = {}, nil end

---------------------------------------------------------------------------
-- Drawing: fun.draw when something came in, frame for what moves
---------------------------------------------------------------------------

local function set(fs, text, c)
	fs:SetText(text)
	fs:SetTextColor(K.rgb(c))
end

function fun.draw()
	local s, age = NS.viewNow() -- (the fields of the last S, and the seconds since)
	if not ui or not s then return end
	local C, stale = NS.colours, age >= 35
	local function colour(k) return stale and C.x or C[k] or C.w end
	set(ui.name, W.Short(NS.viewOf()), C.w)
	ui.glow:SetText(run.tier > 0 and (({ L["Lit"], L["Glowing"], L["Blazing"] })[run.tier] or (L["Supernova "] .. run.nova .. "m")) or "")

	local c = ui.main
	local small = db().viewSmall == true
	c:SetShown(not small)
	ui.fold.label:SetText(small and "+" or "-")
	aim.gold = tonumber(s[17]) or 0
	local mine, total = tonumber(s[7]) or 0, tonumber(s[8]) or 0
	aim.share, aim.fair = (tonumber((s[9]:gsub("%%", ""))) or 0) / 100, (tonumber((s[10]:gsub("%%", ""))) or 0) / 100
	aim.compare = total > 0 and aim.fair > 0 and aim.fair < 1
	aim.colour = s[6] == "x" and "accent" or colour(s[6])
	painted = nil
	set(c.fair, aim.compare and (L["fair "] .. s[10]) or L["no share yet"], C.x)
	c.place:SetText(s[3])
	set(c.word, stale and L["No signal"] or K.sentence(s[5]), colour(s[6]))
	c.rides:SetText(stale and (math.floor(age / 60) .. L["m "] .. math.floor(age % 60) .. L["s ago"]) or (mine .. L[" of "] .. total .. L[" rides"]))

	set(ui.cells[1].value, #s[11] > 4 and s[11] or K.sentence(s[11]), colour(s[12]))
	local price, best = tonumber(s[4]) or 0, tonumber(s[20]) or 0
	local top = tonumber(s[21]) or best
	set(ui.cells[2].value, price > 0 and NS.coins(price) or "-", colour(best == 0 and "w" or price == best and "g" or price > top and "r" or "a"))
	set(ui.cells[3].value, K.sentence(s[15]), colour(s[16]))

	local y = 34
	local a = not stale and NS.askNow and NS.askNow()
	ui.ask:SetShown(a and true or false)
	if a then
		local tone = a.kind == "alert" and C.r or a.wanted and C.g or C.x
		ui.ask.where:SetText((a.wanted and L["Needs your click on "] or L["On "]) .. W.Short(NS.viewOf()))
		set(ui.ask.title, a.title, a.wanted and C.w or C.x)
		ui.ask.strip:SetColorTexture(K.rgb(tone))
		y = y + 40 + GAP
	end
	c:ClearAllPoints()
	c:SetPoint("TOPLEFT", PAD, -y)
	if not small then y = y + 98 + GAP end
	for _, part in ipairs({ ui.run, ui.road }) do
		part:ClearAllPoints()
		part:SetPoint("TOPLEFT", PAD, -y)
		if part == ui.run then ui.runTop = y else ui.roadTop = y end
		y = y + part:GetHeight() + GAP
	end
	for i, l in ipairs(ui.cells) do
		l:SetShown(not small)
		l:ClearAllPoints()
		l:SetPoint("TOPLEFT", PAD + (l:GetWidth() + GAP) * (i - 1), -y)
	end
	if not small then y = y + 38 + GAP end
	local line = not stale and s[19] or ""
	if line == "Still sharing, but one price cut nearby ends it." then
		line = line .. (best > 0 and (L[" Safe at "] .. NS.coins(best) .. ".") or "") -- (2.5.0: the price that still shares after that cut)
	elseif line == "You could ask more and still share." or line:find("^You're the only driver") then
		line = line .. (best > 0 and (L[" Top price: "] .. NS.coins(best)) or "")
	end
	ui.warn:SetShown(line ~= "")
	if line ~= "" then
		set(ui.warn, line, (s[18] or ""):find("[wrp]%a") and C.r or C.a)
		ui.warn:ClearAllPoints()
		ui.warn:SetPoint("TOPLEFT", PAD, -y)
		ui.warn:SetHeight(200) -- (room to measure: the card grows to fit the whole message, up to 4 lines)
		local h = math.min(64, math.max(14, math.ceil(ui.warn:GetStringHeight() or 30)))
		ui.warn:SetHeight(h)
		y = y + h + GAP
	end
	ui.top = y - GAP + PAD
	view:SetSize(WIDE, ui.top)
end

-- Moves v towards to, most of the way in half a second.
local function ease(v, to, dt, near)
	v = v + (to - v) * (1 - math.exp(-6 * dt))
	return math.abs(to - v) < near and to or v
end

local function frame(dt)
	local t, still = GetTime(), quiet()
	clock = clock + dt
	local beat = still and 0 or math.sin(clock * 4)
	local s, age, flashTill, flashColour = NS.viewNow()
	local stale = not s or age >= 35

	-- the edge: an alert flashes; else it breathes gold in SUPERNOVA
	if t < flashTill and math.floor(t * 2) % 2 == 0 then
		ui.edge:SetColor(flashColour)
	elseif run.tier >= 4 and not stale then
		ui.edge:SetColor("gold", 0.75 + 0.25 * beat)
	else
		ui.edge:SetColor(stale and "line" or "accent")
	end
	local r, g, b = K.rgb(stale and NS.colours.x or NS.colours.g)
	ui.dot:SetVertexColor(r, g, b, stale and 1 or 0.75 + 0.25 * beat)

	if not db().viewSmall then
		seen.gold = still and aim.gold or ease(seen.gold, aim.gold, dt, 500)
		ui.main.big:SetText(K.bigRate(seen.gold > 0 and seen.gold or nil))
		seen.share = still and aim.share or ease(seen.share, aim.share, dt, 0.002)
		seen.fair = still and aim.fair or ease(seen.fair, aim.fair, dt, 0.002)
		local sign = seen.share .. "|" .. seen.fair
		if sign ~= painted then
			painted = sign
			ui.main.gauge.set(aim.compare and seen.share or nil, aim.compare and seen.fair or nil, aim.colour)
			ui.main.part:SetText(aim.compare and (math.floor(seen.share * 100 + 0.5) .. "%") or "-")
		end
	end

	-- the click wanted on the driver's window: how long it has waited, and a pulse
	if ui.ask:IsShown() then
		local a = NS.askNow()
		if a then
			ui.ask.time:SetText(a.wanted and (math.floor(t - a.at) .. "s") or "")
			ui.ask.time:SetTextColor(K.rgb(a.wanted and t - a.at >= 20 and NS.colours.a or NS.colours.w))
			ui.ask.strip:SetAlpha(a.wanted and not still and 0.6 + 0.4 * beat or 1)
		end
	end

	-- the run
	local c, left = ui.run, run.till - t
	local n = left > 0 and run.n or 0
	local lv, word = level(n)
	local heat = HEAT[lv + 1]
	c.title:SetText(n >= 2 and (n .. L[" in a row"]) or n == 1 and L["First of a run"] or L["No run yet"])
	c.word:SetText(word or (n == 1 and L["Next fare within 10m"] or L["Two fares start one"]))
	c.best:SetText(run.best > 1 and (L["best "] .. run.best) or "")
	c.time:SetText(n > 0 and ("%d:%02d"):format(math.floor(left / 60), math.floor(left % 60)) or "")
	local hurry = n > 0 and left < HURRY
	c.time:SetTextColor(K.rgb(hurry and NS.colours.a or NS.colours.w))
	local size = 56 + lv * 4 + ((lv > 0 and not still) and (4 + lv) * math.sin(clock * 9) * math.sin(clock * 5.3) or 0)
	c.flame:SetSize(size, size)
	local fr, fg, fb = K.rgb(heat)
	c.flame:SetVertexColor(fr, fg, fb, 1)
	c.track:SetColorTexture(T.RGB("line"))
	c.bar:SetShown(n > 0)
	if n > 0 then
		c.bar:SetWidth(math.max(1, (WIDE - PAD * 2 - 24) * clamp(left / RUN_GAP)))
		if hurry then fr, fg, fb = K.rgb(NS.colours.a) end
		c.bar:SetColorTexture(fr, fg, fb, hurry and not still and 0.7 + 0.3 * beat or 1)
	end
	if lv >= 2 and not still then
		ember = ember + dt * (lv - 1) * 1.5
		while ember > 1 do
			ember = ember - 1
			spark("circle", PAD + 26 + math.random(-7, 7), ui.runTop + 20, math.random(-8, 8), -math.random(16, 34), 0.9 + math.random() * 0.6, 2 + math.random() * 2.5, heat)
		end
	end

	-- the ride
	c = ui.road
	if shown and shown.paid and t - shown.paid > 2.2 then
		rides[shown.name], shown = nil, nil
	end
	if not (shown and shown.paid) then
		local new = pick()
		if new ~= shown then
			if not shown or not new then seen.car = 0 end
			shown = new
		end
	end
	local far = shown and ROAD[shown.stage] or 0
	if shown and shown.stage == 3 and not still then far = far + 0.05 * clamp((t - shown.last) / 10) end -- (creeps on while the portal works)
	seen.car = still and far or ease(seen.car, far, dt, 0.002)
	local x = c.from + c.long * seen.car
	local bump = (shown and not still and math.abs(far - seen.car) > 0.01) and math.abs(math.sin(clock * 14)) * 2 or 0
	c.car:ClearAllPoints()
	c.car:SetPoint("CENTER", c, "TOPLEFT", x, -(17 - bump))
	c.car:SetVertexColor(K.rgb(shown and (shown.paid and NS.colours.g or "white") or "off"))
	c.line:SetColorTexture(T.RGB("line"))
	c.done:SetWidth(math.max(1, x - c.from))
	c.done:SetColorTexture(T.RGB("accent"))
	for i, stop in ipairs(c.stops) do stop:SetVertexColor(T.RGB(shown and seen.car >= ROAD[i] - 0.01 and "accent" or "line")) end
	local casting = shown ~= nil and shown.stage == 3
	c.swirl:SetShown(casting)
	if casting then
		local size2 = 38 + (still and 0 or 5 * math.sin(clock * 6))
		c.swirl:SetSize(size2, size2)
		c.swirl:ClearAllPoints()
		c.swirl:SetPoint("CENTER", c, "TOPLEFT", x, -17)
		local ar, ag, ab = T.RGB("accent")
		c.swirl:SetVertexColor(ar, ag, ab, still and 0.6 or 0.55 + 0.25 * math.sin(clock * 6))
	end
	if shown then
		local more = others()
		c.what:SetText(shown.name .. " " .. STAGE[shown.stage] .. (more > 0 and (" (+" .. more .. ")") or ""))
		c.what:SetTextColor(K.rgb(shown.paid and NS.colours.g or NS.colours.w))
		if not shown.paid then c.time:SetText(math.floor(t - shown.at) .. "s") end
	else
		c.what:SetText(L["Waiting for a rider"])
		c.what:SetTextColor(K.rgb(NS.colours.x))
		c.time:SetText("")
	end
	fly(dt)
end

---------------------------------------------------------------------------

local broken = false
local function guard(fn, ...)
	if broken then return false end
	local ok, why = pcall(fn, ...)
	if not ok then
		broken = true
		NS.say(L["|cffff5050The lively view failed, so this is the plain one:|r "] .. tostring(why))
		if ui then ui:Hide() end
		view.plain:Show()
	end
	return ok
end

-- Takes over the link's view frame; false when it can't (its plain look stays).
function fun.take(root)
	view, T, K = root, NS.theme(), NS.kit
	if not T or not K or type(T.Tex) ~= "function" or type(T.SetIcon) ~= "function" then return false end
	if not guard(build, root) then return false end
	root.plain:Hide()
	local wait = 0
	ui:SetScript("OnUpdate", function(_, elapsed) -- (only while shown)
		wait = wait + elapsed
		if wait < STEP then return end
		local dt = math.min(wait, 0.2)
		wait = 0
		guard(frame, dt)
	end)
	local event, draw = fun.event, fun.draw
	fun.event = function(p) guard(event, p) end
	fun.draw = function() guard(draw) end
	return true
end
function fun.on() return ui ~= nil and not broken end

function fun.calm()
	db().calm = not db().calm or nil
	NS.say(db().calm and L["Calm: the view keeps its numbers but nothing flies. /wuhud calm again brings the show back."] or L["The view's animations are on."])
end

-- A made-up shift of half a minute, to see it all: nothing is sent, and what was there comes back afterwards.
function fun.demo()
	if not fun.on() then return NS.say(L["The lively view needs Wuber's design parts, which aren't there."]) end
	if not NS.viewDemo(true) then return NS.say(L["The demo is already running."]) end
	local was = run
	run = { n = 8, best = 22, till = GetTime() + 100, tier = 4, nova = 115 }
	fun.forget()
	NS.say(L["A demo with made-up riders. It takes half a minute."])
	local function at(s, ...)
		local p = { ... }
		C_Timer.After(s, function() fun.event(p) end)
	end
	local start = 1
	for i, d in ipairs({ { "Dan", 0, 9 }, { "Birgitte", 2500, 10 }, { "Doggo", 4000, 24 }, { "Aurelion", 60000, 25 } }) do
		for stage = 1, 4 do at(start + ({ 0, 0.8, 1.7, 4 })[stage], "R", "1", d[1], stage, 7500) end
		at(start + 0.9, "A", "1", "go", L["Summon "] .. d[1], L["click: targets and casts"])
		at(start + 1.7, "A", "1", "wait", L["Summoning "] .. d[1], L["your crew clicks the portal"])
		at(start + 4, "A", "1", "idle", "", "")
		at(start + 5, "P", "1", d[1], 7500 + d[2], d[2], d[3], math.max(22, d[3]))
		start = start + 7
	end
	at(16, "T", "1", 23, 580, 23, 4, 115)
	at(start - 7, "T", "1", 24, 580, 24, 4, 115)
	at(24, "P", "1", "Hitori", 7500, 0, 25, 25)
	C_Timer.After(start + 3, function()
		run = was
		fun.forget()
		NS.viewDemo(false)
	end)
end

end

---------------------------------------------------------------------------
-- The history: day by day, per driver, on this account (WuberHudCompanionDB, account-wide)
--   days["2026-12-28"]["Name Surname"] = { fares, copper, tips, secs, via = "own" | "link" }
-- "own": counted here, from Wuber's own DRIVE_PAID. "link": heard over the link from my driver on another account.
-- It reads and saves only: nothing is sent.
---------------------------------------------------------------------------
do
local KEEP_DAYS = 90
local OPEN_TICK = 60      -- s between two looks at whether I'm open
local LINK_GAP = 35       -- s: a longer gap between two summaries from my driver is not counted as open time

local function hdb()
	if type(WuberHudCompanionDB) ~= "table" then WuberHudCompanionDB = {} end
	local d = WuberHudCompanionDB
	if type(d.days) ~= "table" then d.days = {} end
	return d
end
local function today() return date("%Y-%m-%d") end
local function myName()
	local ok, name = pcall(function() return W.Full(W.Me()) end)
	return ok and type(name) == "string" and name or UnitName("player") or "?"
end
local function row(char, via)
	local days = hdb().days
	local day = days[today()]
	if type(day) ~= "table" then day = {}; days[today()] = day end
	local r = day[char]
	if type(r) ~= "table" then r = { fares = 0, copper = 0, tips = 0, secs = 0, via = via }; day[char] = r end
	if via == "own" then r.via = "own" end -- (counted here beats heard)
	return r
end

local function addFare(char, via, copper, tip)
	copper, tip = tonumber(copper) or 0, tonumber(tip) or 0
	if copper <= 0 then return end
	local r = row(char, via)
	if via == "link" and r.via == "own" then return end -- (the same driver, counted here already)
	r.fares, r.copper, r.tips = r.fares + 1, r.copper + copper, r.tips + tip
end

-- Mine: Wuber's own word that a rider paid me.
W.Listen("DRIVE_PAID", function(_, copper, tip, _, mine)
	if mine == false and not (NS.ours and NS.ours(mine)) then return end -- (1.3.0: or paid my crew, when that is all me)
	addFare(myName(), "own", copper, tip)
end)

-- Mine: a minute open counts as a minute.
C_Timer.NewTicker(OPEN_TICK, function()
	local DR = W.Drive
	if type(DR) ~= "table" or not DR.on or type(DR.IsOpen) ~= "function" then return end
	local ok, open = pcall(DR.IsOpen)
	if ok and open == true then local r = row(myName(), "own"); r.secs = r.secs + OPEN_TICK end
end)

-- My driver on the other account, over the link: P is a fare, S comes every few seconds while they drive.
local lastS = {}
function NS.noteLink(char, p)
	if type(char) ~= "string" or type(p) ~= "table" then return end
	if p[1] == "P" then
		addFare(char, "link", p[4], p[5])
	elseif p[1] == "S" then
		local t, before = GetTime(), lastS[char]
		lastS[char] = t
		if before and t - before <= LINK_GAP then
			local r = row(char, "link")
			if r.via == "link" then r.secs = r.secs + (t - before) end
		end
	elseif p[1] == "X" then
		lastS[char] = nil
	end
end

local function words(copper)
	copper = math.floor(tonumber(copper) or 0)
	local g, s = math.floor(copper / 10000), math.floor(copper % 10000 / 100)
	if g > 0 then return g .. L["g "] .. s .. "s" end
	return s .. "s"
end
local function hours(secs)
	secs = math.floor(secs or 0)
	return (L["%dh %02dm"]):format(math.floor(secs / 3600), math.floor(secs % 3600 / 60))
end

-- While the demo runs, the history shows a pretend week instead (made-up numbers, nothing saved).
local function sampleDays()
	local out = {}
	local week = { -- fares, copper, seconds open
		{ 14, 243000, 11100 }, { 22, 381500, 16800 }, { 9, 157500, 7800 }, { 31, 542000, 22500 },
		{ 18, 300900, 13200 }, { 12, 198000, 9000 }, { 25, 431000, 18600 },
	}
	for i, d in ipairs(week) do
		local key = date("%Y-%m-%d", time() - (i - 1) * 86400)
		if i == 1 then
			out[key] = {
				["Demo Warlock"] = { fares = 9, copper = 161000, tips = 14000, secs = 7500, via = "own" },
				["Demo Alt"] = { fares = 5, copper = 82000, tips = 5500, secs = 3600, via = "link" },
			}
		else
			out[key] = { ["Demo Warlock"] = { fares = d[1], copper = d[2], tips = 0, secs = d[3], via = "own" } }
		end
	end
	return out
end

-- The history as lines: a heading, one line a day (newest first; at most maxShown of them), a total, then today driver by
-- driver. nil when there is none yet. /wuhud history prints them all; the Companion menu shows them.
function NS.historyLines(arg, maxShown)
	local want = math.max(1, math.min(KEEP_DAYS, tonumber(arg) or 7))
	local pretend = NS.demoOn and NS.demoOn()
	local days = pretend and sampleDays() or hdb().days
	local keys = {}
	for k in pairs(days) do keys[#keys + 1] = k end
	table.sort(keys, function(a, b) return a > b end)
	if #keys == 0 then return nil end
	local out = { (L["History, last %d day%s (gold here is fares plus tips):"]):format(want, want == 1 and "" or "s") }
	if pretend then out[1] = L["DEMO: a pretend week. Yours comes back when the demo ends."] end
	local all = { fares = 0, copper = 0, secs = 0 }
	local n = math.min(want, #keys)
	for i = 1, n do
		local f, c, s = 0, 0, 0
		for _, r in pairs(days[keys[i]]) do f, c, s = f + r.fares, c + r.copper, s + r.secs end
		all.fares, all.copper, all.secs = all.fares + f, all.copper + c, all.secs + s
		if not maxShown or i <= maxShown then
			local rate = s >= 600 and (" - " .. words(c / (s / 3600)) .. "/h") or ""
			out[#out + 1] = (L["  %s: %d fares, %s, open %s%s"]):format(keys[i], f, words(c), hours(s), rate)
		end
	end
	if maxShown and n > maxShown then
		out[#out + 1] = (L["  ...and %d more day%s"]):format(n - maxShown, n - maxShown == 1 and "" or "s")
	end
	out[#out + 1] = (L["  Total: %d fares, %s, open %s"]):format(all.fares, words(all.copper), hours(all.secs))
	local t = days[today()]
	if type(t) == "table" then
		for char, r in pairs(t) do
			out[#out + 1] = (L["    today, %s%s: %d fares, %s (%s tips), open %s"]):format(W.Full and W.Full(char) or char,
				r.via == "link" and L[" (via link)"] or "", r.fares, words(r.copper), words(r.tips), hours(r.secs))
		end
	end
	return out
end

-- /wuhud history [days]
function NS.history(arg)
	local out = NS.historyLines(arg)
	local say = NS.say or print
	if not out then return say(L["No history yet. It starts with your next fare (or your driver's, over the link)."]) end
	say(out[1])
	for i = 2, #out do print(out[i]) end
end

local boot = CreateFrame("Frame")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function()
	local days, cut = hdb().days, date("%Y-%m-%d", time() - KEEP_DAYS * 86400)
	for k in pairs(days) do if type(k) ~= "string" or k < cut then days[k] = nil end end
end)
end

---------------------------------------------------------------------------
-- The menu and the minimap icon: the link, the live view and the history, by clicking. Nothing in here is sent anywhere.
--   WuberHudCompanionDB.mm = { angle, hide }   (this account; which character links to which stays in WuberHudDB)
---------------------------------------------------------------------------
do
local K = {}
do
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
local P = { .55, .36, .85 } -- (the purple of the logos)

function K.label(parent, text, font)
	local t = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	t:SetJustifyH("LEFT")
	t:SetText(text or "")
	return t
end

function K.tip(b, title, text)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine(title, 1, 1, 1)
		if text then GameTooltip:AddLine(text, .8, .8, .8, true) end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- A window: dark, a purple edge, a green bar on top, a title, an X. Drag it anywhere; Escape closes it.
function K.panel(name, title, sub, w, h)
	local f = CreateFrame("Frame", name, UIParent)
	f:SetSize(w, h)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetClampedToScreen(true)
	f:EnableMouse(true)
	f:SetMovable(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	local bg = f:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(.06, .05, .09, .96)
	local function edge(a, b, across)
		local t = f:CreateTexture(nil, "BORDER")
		t:SetColorTexture(P[1], P[2], P[3], 1)
		t:SetPoint(a)
		t:SetPoint(b)
		if across then t:SetHeight(1) else t:SetWidth(1) end
	end
	edge("TOPLEFT", "TOPRIGHT", true)
	edge("BOTTOMLEFT", "BOTTOMRIGHT", true)
	edge("TOPLEFT", "BOTTOMLEFT")
	edge("TOPRIGHT", "BOTTOMRIGHT")
	local bar = f:CreateTexture(nil, "ARTWORK")
	bar:SetColorTexture(.35, .9, .45, 1)
	bar:SetPoint("TOPLEFT", 1, -1)
	bar:SetPoint("TOPRIGHT", -1, -1)
	bar:SetHeight(2)
	local t = K.label(f, title, "GameFontNormalLarge")
	t:SetPoint("TOPLEFT", 14, -12)
	local s = K.label(f, sub, "GameFontDisableSmall")
	s:SetPoint("TOPLEFT", 14, -32)
	local x = CreateFrame("Button", nil, f)
	x:SetSize(24, 24)
	x:SetPoint("TOPRIGHT", -6, -6)
	local xt = K.label(x, "X", "GameFontHighlight")
	xt:SetPoint("CENTER")
	x:SetScript("OnClick", function() f:Hide() end)
	x:SetScript("OnEnter", function() xt:SetTextColor(1, .35, .35) end)
	x:SetScript("OnLeave", function() xt:SetTextColor(1, 1, 1) end)
	if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, name) end
	f:Hide()
	return f
end

function K.button(parent, text, w, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, 22)
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetAllPoints()
	local hl = b:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, .1)
	b.t = K.label(b, text)
	b.t:SetJustifyH("CENTER")
	b.t:SetPoint("LEFT", 4, 0)
	b.t:SetPoint("RIGHT", -4, 0)
	b:SetScript("OnClick", function(self) if onClick then onClick(self) end end)
	function b.SetOn(self, on)
		if on then self.bg:SetColorTexture(.18, .45, .26, 1) else self.bg:SetColorTexture(.17, .14, .24, 1) end
	end
	b:SetOn(false)
	return b
end

-- A row of buttons where one is picked: c.set(value) lights it.
function K.choice(parent, items, x, y, w, onPick)
	local c, gap = { buttons = {} }, 4
	local bw = (w - gap * (#items - 1)) / #items
	for i, it in ipairs(items) do
		local b = K.button(parent, it[1], bw, function() onPick(it[2]) end)
		b:SetPoint("TOPLEFT", x + (i - 1) * (bw + gap), y)
		b.value = it[2]
		if it[3] then K.tip(b, it[1], it[3]) end
		c.buttons[i] = b
	end
	function c.set(v) for _, b in ipairs(c.buttons) do b:SetOn(b.value == v) end end
	return c
end

function K.edit(parent, w)
	local e = CreateFrame("EditBox", nil, parent)
	e:SetSize(w, 22)
	e:SetAutoFocus(false)
	e:SetFontObject(ChatFontNormal)
	e:SetTextInsets(6, 6, 0, 0)
	e:SetMaxLetters(60)
	local bg = e:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0, 0, 0, .6)
	local line = e:CreateTexture(nil, "BORDER")
	line:SetColorTexture(P[1], P[2], P[3], .9)
	line:SetPoint("BOTTOMLEFT")
	line:SetPoint("BOTTOMRIGHT")
	line:SetHeight(1)
	e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	return e
end

-- A round button on the minimap's edge, the usual way (no libraries). Drag it round the edge.
-- store() is the saved table to keep its place in: store().mm = { angle = degrees, hide = true when hidden }.
function K.minimap(name, iconPath, store, angle, onClick, onTip)
	if not Minimap then return nil end
	local b = CreateFrame("Button", name, Minimap)
	b:SetSize(31, 31)
	b:SetFrameStrata("MEDIUM")
	b:SetFrameLevel(8)
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	b:RegisterForDrag("LeftButton")
	b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	bg:SetSize(20, 20)
	bg:SetPoint("TOPLEFT", 7, -5)
	local ic = b:CreateTexture(nil, "ARTWORK")
	ic:SetTexture(iconPath)
	ic:SetSize(17, 17)
	ic:SetPoint("TOPLEFT", 7, -6)
	ic:SetTexCoord(.08, .92, .08, .92)
	local bd = b:CreateTexture(nil, "OVERLAY")
	bd:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	bd:SetSize(53, 53)
	bd:SetPoint("TOPLEFT")
	local function s()
		local d = store()
		if type(d.mm) ~= "table" then d.mm = {} end
		return d.mm
	end
	local function put()
		local a = math.rad(tonumber(s().angle) or angle)
		local r = Minimap:GetWidth() / 2 + 5
		b:ClearAllPoints()
		b:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
	end
	local function follow()
		local mx, my = Minimap:GetCenter()
		local px, py = GetCursorPosition()
		local sc = Minimap:GetEffectiveScale()
		if not mx or not sc or sc == 0 then return end
		s().angle = math.deg(atan2(py / sc - my, px / sc - mx))
		put()
	end
	b:SetScript("OnDragStart", function(self)
		self:LockHighlight()
		self:SetScript("OnUpdate", follow)
		GameTooltip:Hide()
	end)
	b:SetScript("OnDragStop", function(self)
		self:UnlockHighlight()
		self:SetScript("OnUpdate", nil)
	end)
	b:SetScript("OnClick", function(_, button) onClick(button) end)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		onTip(GameTooltip)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b.store = s
	function b.Sync()
		b:SetShown(not s().hide)
		put()
	end
	b.Sync()
	return b
end
end

local menu, icon, role, range = nil, nil, nil, 7
local function cdb()
	if type(WuberHudCompanionDB) ~= "table" then WuberHudCompanionDB = {} end
	return WuberHudCompanionDB
end
local function say(text) if NS.say then NS.say(text) else print(text) end end
local function linked()
	local d = type(WuberHudDB) == "table" and WuberHudDB or {}
	if d.send then return "send", d.send end
	if d.watch then return "watch", d.watch end
	return "none", nil
end

local function sync()
	if not menu or not menu:IsShown() then return end
	local as, who = linked()
	role = role or (as ~= "none" and as) or "send"
	menu.role.set(role)
	local asking = role ~= "none"
	menu.ask:SetShown(asking)
	menu.name:SetShown(asking)
	menu.link:SetShown(asking)
	menu.ask:SetText(role == "send" and L["Your MAIN's full name (the character you play):"]
		or L["Your SUMMONER's full name (the Warlock that drives):"])
	if not menu.name:HasFocus() then menu.name:SetText(as == role and who or "") end
	if as == "send" then
		menu.status:SetText(L["|cff59e673Linked:|r sending to "] .. who .. L[" while you drive."])
	elseif as == "watch" then
		menu.status:SetText(L["|cff59e673Linked:|r watching "] .. who .. ".")
	else
		menu.status:SetText(L["|cffaaaaaaNot linked.|r Set it up on both accounts: one is the summoner, one the main."])
	end
	local calm = type(WuberHudDB) == "table" and WuberHudDB.calm == true
	menu.calm.t:SetText(calm and L["Animations: OFF"] or L["Animations: ON"])
	menu.calm:SetOn(not calm)
	local mute = not (type(WuberHudDB) == "table" and WuberHudDB.askSound == true)
	menu.ping.t:SetText(mute and L["Sound when your summoner needs a click: OFF"] or L["Sound when your summoner needs a click: ON"])
	menu.ping:SetOn(not mute)
	menu.range.set(range)
	local lines = NS.historyLines and NS.historyLines(range, 9)
	local pretend = NS.demoOn and NS.demoOn()
	menu.hist:SetText(lines and ((pretend and ("|cffffb43c" .. lines[1] .. "|r\n") or "") .. table.concat(lines, "\n", 2))
		or L["No history yet. It starts with your next fare,\nor your driver's over the link."])
	local hidden = icon and icon.store().hide
	menu.icon.t:SetText(hidden and L["Minimap icon: HIDDEN (click to show it)"] or L["Minimap icon: SHOWN (click to hide it)"])
end

local function buildMenu()
	local f = K.panel("WuberHudCompanionMenu", L["Wuber HUD Companion"], L["Unofficial: for summoners on a second screen"], 360, 560)
	menu = f
	local LEFT_, WIDE, y = 14, 332, -54
	local function head(text)
		local t = K.label(f, text, "GameFontNormalSmall")
		t:SetPoint("TOPLEFT", LEFT_, y)
		y = y - 16
	end

	head(L["THIS CHARACTER IS..."])
	f.role = K.choice(f, {
		{ L["My summoner"], "send", L["The Warlock that drives. It reports to your main."] },
		{ L["My main"], "watch", L["The character you play. It shows your summoner's live view."] },
		{ L["Neither"], "none", L["Not linked on this character."] },
	}, LEFT_, y, WIDE, function(v)
		role = v
		local as = linked()
		if v == "none" and as ~= "none" then NS.pair(as, L["off"]) end
		sync()
	end)
	y = y - 30
	f.ask = K.label(f, "")
	f.ask:SetPoint("TOPLEFT", LEFT_, y)
	y = y - 16
	f.name = K.edit(f, WIDE - 80)
	f.name:SetPoint("TOPLEFT", LEFT_, y)
	f.link = K.button(f, L["Link"], 72, function()
		f.name:ClearFocus()
		NS.pair(role, strtrim and strtrim(f.name:GetText() or "") or (f.name:GetText() or ""))
		sync()
	end)
	f.link:SetPoint("TOPRIGHT", f, "TOPRIGHT", -LEFT_, y)
	f.name:SetScript("OnEnterPressed", function() f.link:Click() end)
	y = y - 28
	f.status = K.label(f, "")
	f.status:SetPoint("TOPLEFT", LEFT_, y)
	f.status:SetWidth(WIDE)
	y = y - 30

	head(L["THE LIVE VIEW (ON YOUR MAIN)"])
	local third = (WIDE - 8) / 3
	local demo = K.button(f, L["Play the demo"], third, function() if NS.fun then NS.fun.demo() end end)
	demo:SetPoint("TOPLEFT", LEFT_, y)
	K.tip(demo, L["Demo"], L["Half a minute of pretend riders, so you can see what the view does."])
	f.calm = K.button(f, "", third, function() if NS.fun then NS.fun.calm() end sync() end)
	f.calm:SetPoint("TOPLEFT", LEFT_ + third + 4, y)
	K.tip(f.calm, L["Animations"], L["Off keeps the numbers but stops the coins and sparks. They're always quiet in combat."])
	local reset = K.button(f, L["Reset its place"], third, function() if NS.reset then NS.reset() end end)
	reset:SetPoint("TOPLEFT", LEFT_ + 2 * (third + 4), y)
	y = y - 30
	f.ping = K.button(f, "", WIDE, function() if NS.askSound then NS.askSound() end sync() end)
	f.ping:SetPoint("TOPLEFT", LEFT_, y)
	K.tip(f.ping, L["Click wanted"], L["When your summoner's Wuber button wants a click (Summon, Thank, Remind...), the view flashes and says what. This is the sound with it. You still press the button on your summoner yourself."])
	y = y - 34

	head(L["HISTORY (FARES PLUS TIPS)"])
	f.range = K.choice(f, { { L["7 days"], 7 }, { L["30 days"], 30 }, { L["90 days"], 90 } }, LEFT_, y, WIDE,
		function(v) range = v sync() end)
	y = y - 28
	f.hist = K.label(f, "")
	f.hist:SetPoint("TOPLEFT", LEFT_, y)
	f.hist:SetWidth(WIDE)
	f.hist:SetHeight(190)
	f.hist:SetJustifyV("TOP")
	y = y - 196
	local pr = K.button(f, L["Print every day to chat"], WIDE, function() if NS.history then NS.history(range) end end)
	pr:SetPoint("TOPLEFT", LEFT_, y)
	y = y - 34

	head(L["MORE"])
	f.icon = K.button(f, "", WIDE, function()
		if not icon then return end
		local s = icon.store()
		s.hide = not s.hide or nil
		icon.Sync()
		if s.hide then say(L["Companion minimap icon hidden. /wuhud companion opens this menu; /wuhud compicon brings the icon back."]) end
		sync()
	end)
	f.icon:SetPoint("TOPLEFT", LEFT_, y)
	y = y - 26
	local hud = K.button(f, L["Open the Wuber HUD menu"], WIDE, function()
		if NS.hudMenu then f:Hide() NS.hudMenu(true) end
	end)
	hud:SetPoint("TOPLEFT", LEFT_, y)
	y = y - 34
	local foot = K.label(f, L["Whispers only between your own two characters.\nNothing on Wuber's network. Not made by the Wuber team."], "GameFontDisableSmall")
	foot:SetPoint("TOPLEFT", LEFT_, y)
	foot:SetWidth(WIDE)
	f:SetHeight(-y + 40)
	f:SetScript("OnShow", sync)
end

NS.menuSync = function() sync() end
function NS.companionMenu(show)
	if not menu then buildMenu() end
	if show == nil then show = not menu:IsShown() end
	menu:SetShown(show)
end
function NS.companionIcon()
	if not icon then return end
	local s = icon.store()
	s.hide = not s.hide or nil
	icon.Sync()
	say(s.hide and L["Companion minimap icon hidden. /wuhud compicon brings it back."] or L["Companion minimap icon shown."])
	sync()
end

local boot = CreateFrame("Frame")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function()
	icon = K.minimap("WuberHudCompanionMinimapButton", "Interface\\Icons\\INV_Misc_Spyglass_02", cdb, 230,
		function(button)
			if button == "RightButton" then
				if NS.history then NS.history(7) end
			else
				NS.companionMenu()
			end
		end,
		function(tt)
			local as, who = linked()
			tt:AddLine(L["Wuber HUD Companion"], .35, .9, .45)
			if as == "send" then tt:AddLine(L["Sending to "] .. who, .8, .8, .8)
			elseif as == "watch" then tt:AddLine(L["Watching "] .. who, .8, .8, .8)
			else tt:AddLine(L["Not linked yet"], .8, .8, .8) end
			tt:AddLine(L["Left-click: the menu"], 1, 1, 1)
			tt:AddLine(L["Right-click: the last 7 days in chat"], 1, 1, 1)
			tt:AddLine(L["Drag: move this icon round the minimap"], .7, .7, .7)
		end)
	local d = cdb()
	if not d.menuHint then
		d.menuHint = true
		C_Timer.After(10, function() say(L["Companion: click the spyglass on your minimap to link your summoner and your main."]) end)
	end
end)
end
