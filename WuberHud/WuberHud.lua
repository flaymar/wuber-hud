-- Wuber HUD (unofficial): a driver dashboard for Wuber. It only reads Wuber's public tables and functions.
-- It sends nothing on Wuber's network: no pings, no questions to other drivers. The one thing it can change is your
-- own price, and only when you click its price button. Not made by the Wuber team; made to sit beside Wuber.
-- Licence: GPL-3.0-only, as Wuber.

local W = Wuber
if type(W) ~= "table" then return end
local NS = {} -- shared with the Wuber HUD Companion add-on (the link to your other account)
WuberHudAPI = NS
local L = (select(2, ...) or {}).L or setmetatable({}, { __index = function(_, text) return text end }) -- (l10n) the words players see: Locale.lua
NS.L = L -- (l10n)

---------------------------------------------------------------------------
-- (2.21.0) Riders on my realm only. Wuber's channel also carries other servers' players. Wuber keeps other realms' drivers out of
-- its driver list, but counts every rider it hears asking and every bounty. So the HUD notes, from the messages this game gets
-- anyway (CHAT_MSG_ADDON, prefix WUBER: it only reads, it sends nothing), each sender's realm: a realm tag in the message
-- ("F6921", a letter and a server id; Wuber.RealmClaimTag() is mine) that isn't mine, or a name with another realm after "-",
-- is another realm's; my tag is mine. NS.otherRealm(key) is true only for a sender known to be elsewhere; one that can't be
-- told (an older Wuber sends no tag) counts as mine. Kept 30 minutes after their last message, 2000 at most.
---------------------------------------------------------------------------
;(function()
local KEEP, MAX = 1800, 2000
local seen, n = {}, 0 -- key -> { other = bool, at = GetTime() }
local myTag, tagAt = nil, -100
local function mine()
	if GetTime() - tagAt > 30 then
		tagAt = GetTime()
		local ok, t = pcall(W.RealmClaimTag or function() end)
		myTag = ok and t or nil
	end
	return myTag
end
local function judge(text, sender)
	local realm = sender:match("%-(.+)$")
	if realm and GetNormalizedRealmName then
		local here = GetNormalizedRealmName()
		if here and realm:gsub("[%s%-]", "") ~= here:gsub("[%s%-]", "") then return true end
	end
	local tag = mine()
	if not tag then return nil end
	local any = false
	for field in (text .. "~"):gmatch("([^~]*)~") do
		if field:match("^%u%d%d%d%d%d?%d?%d?$") then
			if field == tag then return false end
			any = true
		end
	end
	if any then return true end
	return nil
end
local function prune(t)
	for k, e in pairs(seen) do if t - e.at > KEEP then seen[k] = nil n = n - 1 end end
end
local ev = CreateFrame("Frame")
ev:RegisterEvent("CHAT_MSG_ADDON")
ev:SetScript("OnEvent", function(_, _, prefix, text, _, sender)
	if prefix ~= "WUBER" or type(text) ~= "string" or type(sender) ~= "string" then return end
	local kind = text:match("^(%u+)~")
	if kind ~= "Q" and kind ~= "W" and kind ~= "D" and kind ~= "R" then return end
	local other = judge(text, sender)
	if other == nil then return end
	local key = W.Key and W.Key(sender)
	if not key then return end
	local t, e = GetTime(), seen[key]
	if not e then
		if n >= MAX then prune(t) end
		if n >= MAX then return end
		n = n + 1
		e = {}
		seen[key] = e
	end
	e.other, e.at = other, t
end)
function NS.otherRealm(key)
	local e = key and seen[key]
	return e ~= nil and e.other == true and GetTime() - e.at <= KEEP
end
function NS.otherRealmCount()
	local c = 0
	for k in pairs(seen) do if NS.otherRealm(k) then c = c + 1 end end
	return c
end
-- Wuber's bounty demand (W.Bounty.Demand's way: one row a place, riders, the median and the highest not over 3 x it), my realm only.
function NS.bountyDemand()
	local out, t = {}, time()
	for place, list in pairs(type(W.bounties) == "table" and W.bounties or {}) do
		local vals, newest = {}, nil
		for key, e in pairs(list) do
			if type(e) == "table" and (tonumber(e.untilAt) or 0) > t and not NS.otherRealm(key) then
				vals[#vals + 1] = tonumber(e.copper) or 0
				if not newest or (e.at or 0) > newest then newest = e.at or 0 end
			end
		end
		if #vals > 0 then
			table.sort(vals)
			local median = vals[math.floor((#vals + 1) / 2)]
			local high = median
			for _, v in ipairs(vals) do if v <= median * 3 and v > high then high = v end end
			out[#out + 1] = { place = place, riders = #vals, low = median, high = high, newest = math.max(0, t - (newest or t)) }
		end
	end
	table.sort(out, function(a, b)
		if a.riders ~= b.riders then return a.riders > b.riders end
		if a.newest ~= b.newest then return a.newest < b.newest end
		return a.place < b.place
	end)
	return out
end
end)()


---------------------------------------------------------------------------
-- The log: what happens around me, as it happens, in a panel beside the HUD
---------------------------------------------------------------------------
-- It only listens. What another driver is asked never reaches this game (a request is a whisper to that one driver), so of the
-- others there is what their own Wuber tells everybody: open, closed, price, and how their summons count rises (minutes late).
-- WuberHudDB.log: { { t = time(), c = tab, k = colour, x = text }, ... }, oldest first, LOG_MAX at most.
do

local LOG_MAX, ROWS, ROW, WIDE, PAD = 200, 27, 15, 420, 8
local HEARD_FOR = 150      -- s: a driver gone from the list this soon after their last word closed; later, they are out of sight
local BACK_FOR = 1800      -- s in which one who was out of sight is "back"
local TABS = { { "all", L["All"] }, { "mine", L["Mine"] }, { "drivers", L["Drivers"] }, { "rides", L["Rides"] }, { "riders", L["Riders"] } }

local panel, tab, offset = nil, "all", 0
local snap, lost, snapPlace = nil, {}, nil -- the drivers at my place at the last look; those gone since, key -> GetTime()
local myPrice, wasOpen = nil, nil
local asked = setmetatable({}, { __mode = "k" }) -- a rider's row -> GetTime() of the request
local lookers, lookAt, wishes = {}, 0, nil

local function log()
	local db = WuberHudDB
	if type(db) ~= "table" then return {} end
	if type(db.log) ~= "table" then db.log = {} end
	return db.log
end

local function shown()
	local out = {}
	for _, e in ipairs(log()) do if tab == "all" or e.c == tab then out[#out + 1] = e end end
	return out
end

-- A line's colour: Wuber's own words are pale or dark with its theme (NS.theme), so white, grey and red are the theme's.
local function tone(k)
	local T, c = NS.theme(), NS.colours[k] or NS.colours.w
	if not T then return c end
	if k == "w" or k == "x" or k == "r" then return { T.RGB(k == "w" and "white" or k == "x" and "muted" or "red") } end
	local dim = type(T.IsLight) == "function" and T.IsLight() and 0.5 or 1
	return { c[1] * dim, c[2] * dim, c[3] * dim }
end

local function drawLog()
	if not panel or not panel:IsShown() then return end
	local list = shown()
	offset = math.max(0, math.min(offset, #list - ROWS))
	local first = math.max(0, #list - ROWS - offset)
	-- (2.20.6) the time column is as wide as the font draws "00:00:00" (Wuber's theme font and the UI scale change it), so the
	-- times are never cut to "08:..." whatever the size
	local probe = panel.rows[1].time
	probe:SetWidth(0)
	probe:SetText("00:00:00")
	local tw = math.ceil((probe.GetUnboundedStringWidth and probe:GetUnboundedStringWidth() or probe:GetStringWidth()) or 54) + 4
	tw = math.max(40, math.min(90, tw))
	local pw = math.floor(panel:GetWidth() or WIDE)
	if panel.timeW ~= tw or panel.fitW ~= pw then
		panel.timeW, panel.fitW = tw, pw
		for _, r in ipairs(panel.rows) do
			r.time:SetWidth(tw)
			r.text:ClearAllPoints()
			r.text:SetPoint("TOPLEFT", r.time, "TOPLEFT", tw + 4, 0)
			r.text:SetWidth(math.max(100, (pw > 0 and pw or WIDE) - PAD * 2 - tw - 4))
		end
	end
	for i = 1, ROWS do
		local r, e = panel.rows[i], list[first + i]
		r.time:SetText(e and date("%H:%M:%S", e.t) or "")
		NS.put(r.text, e and e.x or "", tone(e and e.k or "w"))
	end
	NS.put(panel.foot, #list == 0 and L["Nothing yet."] or offset > 0 and (offset .. L[" newer below: click here to jump to them"]) or L["Mouse wheel scrolls back"], tone("x"))
	for _, b in ipairs(panel.tabs) do
		local on = b.id == tab
		if b.fill then
			b.fill:SetColor(on and "accent" or "raised")
			b.label:SetTextColor(NS.theme().RGB(on and "ink" or "white"))
		else
			if on then b.bg:SetColorTexture(0.12, 0.42, 0.22, 1) else b.bg:SetColorTexture(0.2, 0.2, 0.22, 1) end
		end
	end
end

local function write(c, k, x)
	local l = log()
	l[#l + 1] = { t = time(), c = c, k = k, x = x }
	while #l > LOG_MAX do table.remove(l, 1) end
	if offset > 0 and (tab == "all" or tab == c) then offset = offset + 1 end -- (scrolled back: the lines stand still)
	drawLog()
end
NS.logWrite = write

local function who(name, role) return W.ShowName(name or "?", role) end
local function label(place) return tostring(W.PlaceLabel(place)) end

---------------------------------------------------------------------------
-- The others, from Wuber's driver list
---------------------------------------------------------------------------

-- n more rides of a driver at my place (track); late: got while they were out of sight.
function NS.rides(name, n, late)
	if wasOpen then write("rides", "w", who(name, "driver") .. " +" .. n .. (n == 1 and L[" ride"] or L[" rides"]) .. (late and L[" (while out of sight)"] or "")) end
end

-- One look at the drivers here: rivals(place) gives { [key] = d }.
local function lookDrivers(place, rivals)
	local t = GetTime()
	if snapPlace and not (place and W.SamePlace(place, snapPlace) == true) then snap = nil end
	snapPlace = place
	if not place then return end
	local new, n = {}, 0
	for key, d in pairs(rivals) do
		n = n + 1
		new[key] = { name = d.name, price = tonumber(d.price) or 0, paused = d.state == "paused", heard = d.heard or t }
	end
	if not snap then
		snap, lost = new, {}
		write("drivers", "x", n .. (n == 1 and L[" other driver"] or L[" other drivers"]) .. L[" in "] .. label(place))
		return
	end
	for key, d in pairs(new) do
		local old, name = snap[key], who(d.name, "driver")
		if not old then
			local back = lost[key] and t - lost[key] < BACK_FOR
			lost[key] = nil
			write("drivers", "w", name .. (back and L[" is back, "] or L[" is here, "]) .. NS.coins(d.price) .. (d.paused and L[" (paused)"] or ""))
		else
			if d.price ~= old.price then
				write("drivers", d.price < old.price and "r" or "g", name .. (d.price < old.price and L[" dropped "] or L[" raised "]) .. NS.coins(old.price) .. L[" to "] .. NS.coins(d.price))
			end
			if d.paused ~= old.paused then write("drivers", "x", name .. (d.paused and L[" paused"] or L[" is open again, "] .. NS.coins(d.price))) end
		end
	end
	for key, old in pairs(snap) do
		if not new[key] then
			local d, name = W.drivers[key], who(old.name, "driver")
			if d and not d.told and type(d.dest) == "string" and W.SamePlace(d.dest, place) ~= true then
				write("drivers", "x", name .. L[" moved to "] .. label(d.dest))
			elseif t - old.heard > HEARD_FOR or NS.call("away", W.Mod("Net.Base").away, key, t) == true then
				lost[key] = t
				write("drivers", "x", name .. L[" is out of sight"])
			else
				write("drivers", "x", name .. L[" closed"])
			end
		end
	end
	snap = new
end

-- Riders heard asking which drivers there are (they name no place), once a minute; and the bounties they post.
local function lookRiders()
	local t = GetTime()
	if t - lookAt >= 60 then
		lookAt = t
		local rows, n = NS.call("riders asking", W.Mod("Net.BusyZones").rows) or {}, 0
		for key, r in pairs(rows) do
			if t - (r.at or 0) <= 60 and not W.HeardDriver(key) and not NS.otherRealm(key) then
				if not lookers[key] then n = n + 1 end
				lookers[key] = t
			end
		end
		for key, at in pairs(lookers) do if t - at > 600 then lookers[key] = nil end end
		if n > 0 then write("riders", "w", n .. (n == 1 and L[" new rider is"] or L[" new riders are"]) .. L[" looking at drivers"]) end
	end
	local now, first = {}, wishes == nil
	for place, list in pairs(type(W.bounties) == "table" and W.bounties or {}) do
		for key, b in pairs(list) do if not NS.otherRealm(key) then
			local id = place .. "|" .. key .. "|" .. tostring(b.copper)
			now[id] = true
			if not first and not wishes[id] then write("riders", "a", L["Bounty: a rider wants "] .. label(place) .. L[" for "] .. NS.coins(b.copper)) end
		end end
	end
	wishes = now
end

-- Every look of the HUD, up or hidden. m: readMe's; rivals: a function giving the other drivers at a place.
function NS.scan(m, price, rivals)
	local open = m.status ~= "OFF"
	if open ~= wasOpen then
		if open then
			write("mine", "g", L["You are open"] .. (m.place and L[" in "] .. label(m.place) or "") .. (price and ", " .. NS.coins(price) or ""))
		elseif wasOpen then
			write("mine", "x", L["You closed"])
		end
		wasOpen, snap, myPrice, wishes = open, nil, price, nil
	end
	if not open then return end
	if price and myPrice and price ~= myPrice then write("mine", "a", L["Your price: "] .. NS.coins(myPrice) .. L[" to "] .. NS.coins(price)) end
	myPrice = price or myPrice
	lookDrivers(m.place, rivals(m.place))
	lookRiders()
end

---------------------------------------------------------------------------
-- My own riders
---------------------------------------------------------------------------

function NS.logLine(c, k, x) write(c, k, x) end -- (2.25.0: for the parts further down)

function NS.turnedAway(n)
	write("mine", "r", n .. (n == 1 and L[" request"] or L[" requests"]) .. L[" turned away"])
	if NS.diagNote then NS.diagNote("away", n) end
end

local REASON = { timeout = L["did not take the invite"], expired = L["waited too long"], declined = L["declined the invite"], left = L["left the group"],
	missing = L["is no longer in the group"], wuber = "cancelled", cancel = "cancelled", cancelled = "cancelled" }

W.Listen("DRIVE_STATE", function(c, was)
	if not wasOpen or type(c) ~= "table" or c.crewRide then return end
	local name = who(c.name, "rider")
	if c.state == "queued" and (was == nil or was == "lead" or was == "done") then
		asked[c] = GetTime()
		C_Timer.After(0.3, function() -- (the app's ride and price are put on the row just after)
			if c.state == "done" then return end
			write("mine", "g", name .. L[" asked for a summon, "] .. NS.coins(c.price or 0) .. (c.wuberRide and L[" (app)"] or NS.crewLead() and "" or L[" (chat)"])) -- (a crew window isn't told how they asked)
		end)
	elseif c.state == "joined" then
		write("mine", "w", name .. L[" joined your group"])
	elseif c.state == "summoning" then
		write("mine", "w", name .. L[": summon started"])
	elseif c.state == "arrived" then
		write("mine", "w", name .. L[" arrived"] .. (asked[c] and ", " .. math.floor(GetTime() - asked[c] + 0.5) .. L["s after asking"] or ""))
		if asked[c] and NS.giftArrived then pcall(NS.giftArrived, c.name, GetTime() - asked[c]) end -- (2.35.2: their waits, for !free)
	end
end)

W.Listen("DRIVE_PAID", function(name, copper, tip)
	copper, tip = tonumber(copper) or 0, tonumber(tip) or 0
	if copper <= 0 then return end
	write("mine", "g", who(name, "rider") .. L[" paid "] .. NS.coins(copper) .. (tip > 0 and ", " .. NS.coins(tip) .. L[" of it a tip"] or ""))
end)

W.Listen("DRIVE_REMOVED", function(c, why)
	if not wasOpen or type(c) ~= "table" or c.crewRide or why == "crew" or why == "rebook" then return end
	if c.state == "lead" or c.state == "paid" or c.state == "done" or not asked[c] then return end
	write("mine", "r", who(c.name, "rider") .. " " .. (REASON[why] or L["is off your list"]))
end)


---------------------------------------------------------------------------
-- Diagnosis (2.6.0): what happened to my riders and to my side of the network, kept for /wuhud diag and the menu's Diagnose.
-- Read only, saved per character: WuberHudDB.diag = { ev = { { t, k, x } ... }, snap = { { t, ... } ... } }.
--   ev k: "ask" (x "app" or "chat"), "join", "cast", "arrive" (x s after asking), "paid", "lost" (x the reason), "away" (x how many)
--   snap, once a minute while the HUD reads: state, price, the open drivers here, the cheapest, the most that shares, my share,
--   Wuber's own network figures (channel joined, drivers by whisper, can't send, messages heard).
-- Why it matters: on each rider's PC Wuber puts a driver who didn't answer, or accepted and then didn't invite, behind every
-- other driver for 15 minutes; one who refused (full, busy, just closed) until they are open again. Lost riders cost more
-- than the one ride.
---------------------------------------------------------------------------
local DIAG_EV, DIAG_SNAP = 400, 300
local function dg()
	local d = WuberHudDB.diag
	if type(d) ~= "table" then d = { ev = {}, snap = {} }; WuberHudDB.diag = d end
	d.ev, d.snap = type(d.ev) == "table" and d.ev or {}, type(d.snap) == "table" and d.snap or {}
	return d
end
local function dnote(k, x)
	if type(WuberHudDB) ~= "table" then return end
	local ev = dg().ev
	ev[#ev + 1] = { time(), k, x }
	while #ev > DIAG_EV do table.remove(ev, 1) end
end
NS.diagNote = dnote
W.Listen("DRIVE_STATE", function(c, was)
	if not wasOpen or type(c) ~= "table" or c.crewRide then return end
	if c.state == "queued" and (was == nil or was == "lead" or was == "done") then
		C_Timer.After(0.3, function() if c.state ~= "done" then dnote("ask", c.wuberRide and "app" or "chat") end end)
	elseif c.state == "joined" then dnote("join")
	elseif c.state == "summoning" then dnote("cast")
	elseif c.state == "arrived" then dnote("arrive", asked[c] and math.floor(GetTime() - asked[c] + 0.5) or nil) end
end)
W.Listen("DRIVE_PAID", function(_, copper) if (tonumber(copper) or 0) > 0 then dnote("paid") end end)
W.Listen("DRIVE_REMOVED", function(c, why)
	if not wasOpen or type(c) ~= "table" or c.crewRide or why == "crew" or why == "rebook" then return end
	if c.state == "lead" or c.state == "paid" or c.state == "done" or not asked[c] then return end
	dnote("lost", tostring(why or "drop"))
end)
-- (2.18.0) A rider who joined somebody else's group while booking me: Wuber's driver side writes it in its own log
-- ("invite.failed", "in-another-group") and puts the rider back among the leads. Read off that call (a hook after it: Wuber's
-- log is unchanged), once per rider in 10 minutes. It names the rider, never who they went to: nobody can tell that from here.
local grouped = {} -- [rider key] = when last noted
if type(hooksecurefunc) == "function" and type(W.Log) == "function" then
	hooksecurefunc(W, "Log", function(ev, why, who)
		if ev ~= "invite.failed" or why ~= "in-another-group" or type(who) ~= "string" then return end
		if not wasOpen or (grouped[who] and time() - grouped[who] < 600) then return end
		grouped[who] = time()
		local c = type(W.Drive) == "table" and type(W.Drive.customers) == "table" and W.Drive.customers[who]
		local name = type(c) == "table" and c.name or who
		dnote("grouped", W.ShowName(name, "rider"))
		write("mine", "a", W.ShowName(name, "rider") .. L[" joined another group while booking you"])
	end)
end

local lastSnap = 0
function NS.diagSnap(m)
	if type(m) ~= "table" or GetTime() - lastSnap < 60 then return end
	lastSnap = GetTime()
	local open = 0
	for _, d in ipairs(m.rivals or {}) do if d.state == "open" and not d.quiet and not d.odd then open = open + 1 end end
	local net = type(W.net) == "table" and W.net or {}
	local s = m.share or {}
	local snap = dg().snap
	snap[#snap + 1] = { time(), m.status, m.price, open, m.lowest, m.top, s.mine, s.total, m.asks,
		(type(W.ChannelIndex) == "function" and W.ChannelIndex()) and 1 or 0, tonumber(net.byWhisper) or 0, net.cantSend == true and 1 or 0,
		tonumber(net.heard) or 0, m.best }
	while #snap > DIAG_SNAP do table.remove(snap, 1) end
end

-- /wuhud diag [minutes]: the last hour (or minutes) in a few lines, and what to do about it.
function NS.diag(arg)
	local mins = math.max(5, math.min(300, tonumber(arg) or 60))
	local since, d = time() - mins * 60, dg()
	local c = { ask = 0, app = 0, chat = 0, join = 0, cast = 0, arrive = 0, paid = 0, lost = 0, away = 0, grouped = 0 }
	local why, waits, groupedNames = {}, {}, {}
	for _, e in ipairs(d.ev) do
		if e[1] >= since then
			local k = e[2]
			if k == "ask" then c.ask = c.ask + 1; c[e[3] == "app" and "app" or "chat"] = c[e[3] == "app" and "app" or "chat"] + 1
			elseif k == "lost" then c.lost = c.lost + 1; why[e[3]] = (why[e[3]] or 0) + 1
			elseif k == "away" then c.away = c.away + (tonumber(e[3]) or 1)
			elseif k == "grouped" then c.grouped = c.grouped + 1; groupedNames[#groupedNames + 1] = tostring(e[3])
			elseif c[k] then c[k] = c[k] + 1 end
			if k == "arrive" and tonumber(e[3]) then waits[#waits + 1] = e[3] end
		end
	end
	local snaps = {}
	for _, x in ipairs(d.snap) do if x[1] >= since then snaps[#snaps + 1] = x end end
	local open, sharing, noChan, cant, deaf = 0, 0, 0, 0, false
	for i, x in ipairs(snaps) do
		if x[2] ~= "OFF" then
			open = open + 1
			if x[3] and x[6] and x[3] <= x[6] then sharing = sharing + 1 end
		end
		if x[10] == 0 then noChan = noChan + 1 end
		if x[12] == 1 then cant = cant + 1 end
	end
	local n = #snaps
	if n >= 6 then deaf = snaps[n][13] <= snaps[n - 5][13] and snaps[n][2] ~= "OFF" end -- (nothing heard for 5 minutes, while open)
	table.sort(waits)
	print((L["|cff59e673Wuber HUD|r: Diagnosis, last %d min (%d minute readings):"]):format(mins, n))
	print((L["  Asked %d (app %d, chat %d) > invited %d > summoned %d > arrived %d > paid %d"]):format(c.ask, c.app, c.chat, c.join, c.cast, c.arrive, c.paid))
	if #waits > 0 then print((L["  Usual time from asking to arriving: %ds"]):format(waits[math.ceil(#waits / 2)])) end
	local lostText = {}
	for k, v in pairs(why) do lostText[#lostText + 1] = v .. " " .. (REASON[k] or k) end
	print((L["  Riders lost: %d%s. Requests Wuber turned away: %d."]):format(c.lost, #lostText > 0 and (" (" .. table.concat(lostText, ", ") .. ")") or "", c.away))
	if c.grouped > 0 then
		local shown = {}
		for i = math.max(1, #groupedNames - 4), #groupedNames do shown[#shown + 1] = groupedNames[i] end
		print((L["  Joined another group while booking you: %d (%s%s)."]):format(c.grouped, #groupedNames > 5 and L["latest: "] or "", table.concat(shown, ", ")))
	end
	if n > 0 then
		print((L["  Open %d of %d min; at a price that shares %d of them."]):format(open, n, sharing))
		local last = snaps[n]
		print((L["  Network now: %s, %d drivers by whisper%s."]):format(last[10] == 1 and L["on Wuber's channel"] or L["NOT on Wuber's channel"], last[11],
			last[12] == 1 and L[", this account CAN'T SEND addon messages"] or ""))
	end
	local tips = {}
	if cant > 0 then tips[#tips + 1] = L["This account couldn't send addon messages: riders can't reach you through Wuber. Log this account out and in again."] end
	if noChan > n / 2 and n > 0 then tips[#tips + 1] = L["Mostly off Wuber's channel: /reload. If it stays, type /wuber status and send it to the Wuber Discord."] end
	if deaf then tips[#tips + 1] = L["Nothing heard from Wuber's network for 5 minutes while open: /reload."] end
	if c.lost + c.away > 0 then tips[#tips + 1] = (L["%d riders lost or turned away: on each of their PCs, Wuber now lists you behind the other drivers for up to 15 minutes. Stay unpaused, keep room, and answer fast."]):format(c.lost + c.away) end
	if c.grouped >= 3 then tips[#tips + 1] = (L["%d riders joined another group while booking you. Some riders just accept the first invite they see; many of these in a short time at one place can mean a driver is inviting riders Wuber didn't offer them. Worth telling the Wuber dev, with the times (the log has them)."]):format(c.grouped) end
	if open > 0 and sharing < open * 0.8 then tips[#tips + 1] = L["Your price was above the shared price for a good part of the time: see the price button."] end
	if c.ask > 0 and c.join < c.ask * 0.8 then tips[#tips + 1] = L["Fewer invites than requests: check every crew member is online and in this zone, with room in the group."] end
	if #tips == 0 then tips[1] = L["Nothing wrong on this side. A gap between two drivers or crews then comes from riders' PCs: favourites, riders let down in the last 15 minutes, and drivers a rider's Wuber hasn't reached yet (they rank after the others until it has)."] end
	for _, t in ipairs(tips) do print("  > " .. t) end
end

---------------------------------------------------------------------------
-- The panel
---------------------------------------------------------------------------

-- (2.11.0) A panel beside `to` on one side: "right", "left", "top" or "bottom", lined up with its top or left edge.
local DOCK = {
	right = { "TOPLEFT", "TOPRIGHT", 4, 0 }, left = { "TOPRIGHT", "TOPLEFT", -4, 0 },
	bottom = { "TOPLEFT", "BOTTOMLEFT", 0, -4 }, top = { "BOTTOMLEFT", "TOPLEFT", 0, 4 },
}
NS.SIDES = { auto = true, right = true, left = true, top = true, bottom = true }
function NS.dock(p, to, side)
	local d = DOCK[side] or DOCK.right
	p:ClearAllPoints()
	p:SetPoint(d[1], to, d[2], d[3], d[4])
end
-- The log's side: WuberHudDB.logSide, or by itself (nil, "auto"): on the right of the HUD, on its left when the screen ends there.
function NS.logSide(hud)
	local side = WuberHudDB.logSide
	if DOCK[side] then return side end
	local right, screen = hud:GetRight(), UIParent:GetRight()
	local k = hud:GetEffectiveScale() / UIParent:GetEffectiveScale() -- (the HUD may be bigger: WuberHudDB.scale)
	return (right and screen and (right + WIDE + 4) * k > screen) and "left" or "right"
end
-- The log when it is up (the map goes past it when both are on one side).
function NS.logPanel() return panel and panel:IsShown() and panel or nil end
function NS.logFrame() return panel end
function NS.placeLog(hud)
	if NS.tabletOn and NS.tabletOn() then return NS.tabletLayout() end
	if not panel then return end
	NS.dock(panel, hud, NS.logSide(hud))
	if NS.radarPlace then NS.radarPlace() end
	if NS.chatPlace then NS.chatPlace() end
end

function NS.toggleLog(on)
	if on == nil then on = not panel:IsShown() end
	WuberHudDB.console = on
	panel:SetShown(on)
	drawLog()
	if NS.radarPlace then NS.radarPlace() end -- (the map may sit past the log)
	if NS.chatPlace then NS.chatPlace() end
end

function NS.buildLog(hud, draggable)
	local f = CreateFrame("Frame", "WuberHudLog", hud)
	panel = f
	f:SetSize(WIDE, PAD * 2 + 25 + ROWS * ROW + 18)
	f:EnableMouse(true)
	draggable(f)
	local T = NS.theme()
	local function words(parent, justify)
		return T and T.Text(parent, "caption", "white", justify, "medium") or NS.text(parent, justify)
	end
	if T then
		T.Rounded(f, "accent", nil, "BACKGROUND", -8, 1)
		T.Rounded(f, "nightTop", nil, "BACKGROUND", -7)
	else
		local edge = f:CreateTexture(nil, "BACKGROUND", nil, -8)
		edge:SetAllPoints()
		edge:SetColorTexture(0.25, 0.25, 0.28, 0.9)
		local bg = f:CreateTexture(nil, "BACKGROUND", nil, -7)
		bg:SetPoint("TOPLEFT", 1, -1)
		bg:SetPoint("BOTTOMRIGHT", -1, 1)
		bg:SetColorTexture(0.05, 0.05, 0.07, 0.92)
	end
	f.tabs = {}
	local each = (WIDE - PAD * 2 - 4 * (#TABS - 1)) / #TABS
	for i, t in ipairs(TABS) do
		local b = CreateFrame("Button", nil, f)
		b.id = t[1]
		b:SetPoint("TOPLEFT", PAD + (each + 4) * (i - 1), -PAD)
		b:SetSize(each, 18)
		if T then
			b.fill = T.PillFill(b, "raised", 18, "BACKGROUND", 0)
		else
			b.bg = b:CreateTexture(nil, "BACKGROUND")
			b.bg:SetAllPoints()
		end
		b.label = words(b, "CENTER")
		b.label:SetPoint("CENTER", 0, 0)
		b.label:SetText(t[2])
		b:SetScript("OnClick", function() tab, offset = b.id, 0; drawLog() end)
		f.tabs[i] = b
	end
	f.rows = {}
	for i = 1, ROWS do
		local y = -(PAD + 25 + ROW * (i - 1))
		local r = { time = words(f, "LEFT"), text = words(f, "LEFT") }
		r.time:SetPoint("TOPLEFT", PAD, y)
		r.time:SetWidth(54)
		if T then r.time:SetTextColor(T.RGB("muted")) else r.time:SetTextColor(0.6, 0.6, 0.6) end
		r.text:SetPoint("TOPLEFT", PAD + 58, y)
		r.text:SetWidth(WIDE - PAD * 2 - 58)
		f.rows[i] = r
	end
	local foot = CreateFrame("Button", nil, f)
	foot:SetPoint("BOTTOMLEFT", PAD, PAD - 2)
	foot:SetSize(WIDE - PAD * 2, 14)
	foot:SetScript("OnClick", function() offset = 0; drawLog() end)
	f.foot = words(foot, "LEFT")
	f.foot:SetPoint("LEFT", 0, 0)
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta) offset = offset + delta * 3; drawLog() end)
	f:SetScript("OnShow", drawLog)
	f:SetShown(WuberHudDB.console ~= false)
	NS.placeLog(hud)
	drawLog()
end

end

---------------------------------------------------------------------------
-- The HUD
---------------------------------------------------------------------------

local WIDTH, PAD, LINE, MAX_ROWS = 260, 8, 15, 8
local BANNER = 58                          -- the height of the share's part of the frame
local LIGHTS = 36                          -- ... and of the three lights under it
local WAIT_AMBER, WAIT_RED = 10, 20        -- s a rider in my group waits for the cast to start
local SHARDS_LOW = 5                       -- soul shards left at which READY turns amber
local MIN_PRICE = W.MIN_PRICE or 5000      -- 50 silver, Wuber's own floor
local HOUR_START, HOUR_END = 980, 1040     -- WUBER HOUR 16:20-17:20 realm time (as W.WuberHourWindow)
-- Your share of the rides (below): the last WINDOW s that I was open, none older than OLDEST s, in blocks of BLOCK s; a driver not heard for GAP s was out of sight
local WINDOW, OLDEST, BLOCK, GAP, GRACE = 3600, 10800, 300, 180, 120

-- (2.7.0, then 2.7.1) Anonymous "#..." codes: NS.scrubAll can turn the saved names into them, but it is not called (names are kept
-- so the history and the log survive a /reload). relink moves any coded row back under its key when that driver is heard.
local function anon(key)
	if type(key) ~= "string" or key == "*me" or key:sub(1, 1) == "#" then return key end
	local h = 5381
	for i = 1, #key do h = (h * 33 + key:byte(i)) % 4294967291 end
	return ("#%x"):format(h)
end
NS.anon = anon
-- t[anon(key)] back to t[key]; merge: how to put two together when both are there (else the newer one, key, is kept)
local function relink(t, key, merge)
	if type(t) ~= "table" then return end
	local a = anon(key)
	local old = t[a]
	if old == nil or a == key then return end
	t[a] = nil
	if t[key] == nil then t[key] = old elseif merge then merge(t[key], old) end
end
local function addRow(into, from)
	for _, f in ipairs({ "s", "on", "all" }) do into[f] = (into[f] or 0) + (from[f] or 0) end
end
-- every key of t (but mine) as its code, a row's name and address dropped
local function scrub(t, deep)
	if type(t) ~= "table" then return end
	local moved = {}
	for k, v in pairs(t) do
		if type(k) == "string" and k ~= "*me" and k:sub(1, 1) ~= "#" then moved[k] = v end
	end
	for k, v in pairs(moved) do
		t[k] = nil
		if type(v) == "table" then v.name, v.addr = nil, nil end
		t[anon(k)] = v
	end
end
local function scrubAll()
	local db = WuberHudDB
	if type(db) ~= "table" then return end
	if type(db.share) == "table" then
		scrub(db.share.last)
		for _, b in pairs(type(db.share.blocks) == "table" and db.share.blocks or {}) do scrub(b) end
	end
	if type(db.places) == "table" then scrub(db.places.last) end
	for _, log in pairs(type(db.prices) == "table" and db.prices or {}) do scrub(log) end
	db.roster, db.log = nil, nil
end
NS.scrubAll = scrubAll
local JUMP = 10                            -- a count that rises by more at once was read wrong before (login), not that many rides
local PER_RIDE = 30                        -- s: nobody lands riders faster than this for long (Wuber's own limit, Net/Counts.lua)
local ENOUGH_RIDES, ENOUGH_YOURS, ENOUGH_SECS = 5, 2, 600 -- fewer than these and the share says nothing yet
-- Drivers who were here and are out of sight: remembered KEEP s (shown only, never asked)
local KEEP = 10800
-- Other places (trackPlaces): nothing is said before PLACE_SECS s of watching, nor of a place with fewer than PLACE_RIDES rides seen;
-- one is called better when it looks PLACE_BETTER times as good as here
local PLACE_SECS, PLACE_RIDES, PLACE_BETTER = 900, 8, 1.25
local PLACE_DRIVERS = 3 -- (2.7.0) different drivers heard at a place before Elsewhere says what it brings
local RIDER_LIMIT = 100000                 -- 10 gold: the most a rider books for unless they change it
local EARN_TTL = 15                        -- s between re-reads of the ride log when nothing was logged

local WHITE, GREY, RED = { 1, 1, 1 }, { 0.6, 0.6, 0.6 }, { 1, 0.3, 0.3 }
local GREEN, AMBER, GOLD = { 0.35, 0.9, 0.45 }, { 1, 0.75, 0.25 }, { 1, 0.82, 0 }

local hud, rows, model = nil, {}, {}
local earn, earnAt, earnDirty = {}, -100, true
local queued, refresh = false, nil

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function say(text) print(L["|cff59e673Wuber HUD|r: "] .. text) end

-- Calls fn, or gives nil when it is missing or fails (each failure is told once, not every refresh).
local told = {}
local function call(what, fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c = pcall(fn, ...)
	if ok then return a, b, c end
	if not told[what] then
		told[what] = true
		say("|cffff5050" .. what .. " failed:|r " .. tostring(a))
	end
	return nil
end
local function dr(name, ...)
	local DR = W.Drive
	return call(name, type(DR) == "table" and DR[name] or nil, ...)
end

local function coins(copper) return W.MoneyIcons(copper) end
local function words(copper) -- for chat: "1 gold 20 silver"
	local g, s = math.floor(copper / 10000), math.floor(copper % 10000 / 100)
	local out = {}
	if g > 0 then out[#out + 1] = g .. L[" gold"] end
	if s > 0 or g == 0 then out[#out + 1] = s .. L[" silver"] end
	return table.concat(out, " ")
end
local function perHour(copper, seconds) -- to whole silver; nil under a minute
	if not copper or not seconds or seconds < 60 then return nil end
	return math.floor(copper / (seconds / 3600) / 100 + 0.5) * 100
end
local function rate(copper) return copper and (coins(copper) .. "/h") or "-" end
local function range(lo, hi)
	if not lo then return nil end
	if not hi or hi == lo then return coins(lo) end
	return coins(lo) .. " - " .. coins(hi)
end
local function duration(s)
	s = math.floor(s)
	if s >= 3600 then return (L["%dh %02dm"]):format(math.floor(s / 3600), math.floor(s % 3600 / 60)) end
	return ("%dm"):format(math.floor(s / 60))
end

---------------------------------------------------------------------------
-- Reading Wuber
---------------------------------------------------------------------------

local function readStatus(m, beacon)
	local DR = W.Drive
	if type(DR) ~= "table" or not DR.on or dr("IsOpen") ~= true then return "OFF" end
	if dr("IsPaused") == true or dr("AutoPauseReason") ~= nil or (beacon and beacon.state == "paused") then
		m.pauseWhy = dr("AutoPauseLine")
		return "PAUSED"
	end
	return "OPEN"
end

-- (2.50.0) My crew is all me: several characters of mine in one crew (WuberHudDB.crewMine; /wuhud crew on, on the one who leads it).
-- Then gold a rider pays to any of them counts as paid to me, in the gold, the stats, the story and the free rides. Off by default, as a
-- crew can be other people with their own gold. Only the crew's captain counts it, so two windows never both do.
function NS.crewOn() return type(WuberHudDB) == "table" and WuberHudDB.crewMine == true and dr("IsCaptain") ~= false end
function NS.crewSet(word)
	word = tostring(word or ""):lower():gsub("%s+", "")
	if word == "on" or word == "off" then
		WuberHudDB.crewMine = word == "on" or nil
		earnDirty = true
		refresh()
	end
	if not WuberHudDB.crewMine then return NS.say(L["Your crew's gold is theirs: only gold paid to this character counts. /wuhud crew on if the whole crew is you."]) end
	if dr("IsCaptain") == false then return NS.say(L["Your crew is all you, but this character doesn't lead it, so nothing is added here. Set it on the one who leads."]) end
	NS.say(L["Your crew is all you: gold a rider pays to any of them counts as yours. /wuhud crew off undoes it."])
end
function NS.ours(mine) return mine ~= false or NS.crewOn() end
-- (2.52.0) The crew view. In somebody's crew riders book the one who leads it, so a share, a price or "listed" says nothing on my own
-- window. NS.crewLead(): who leads, { key, name }, while that isn't me; nil when riders see mine. It is Wuber's own say (DR.SeenThrough; before
-- the group is formed, the captain it has saved), so the HUD changes by itself when I lead or leave. Held LEAD_HOLD s, so it doesn't flicker.
do
local LEAD_HOLD, lead, leadAt, leadLook = 10, nil, -1000, -1000
function NS.nameOf(key)
	local DR = W.Drive
	local peer = type(DR) == "table" and type(DR.peers) == "table" and DR.peers[key]
	local d = type(W.drivers) == "table" and W.drivers[key]
	local name = type(peer) == "table" and peer.name or type(d) == "table" and d.name or key
	return tostring(W.Full and W.Full(name) or name)
end
function NS.crewLead()
	local t = GetTime()
	if t == leadLook then return lead end
	leadLook = t
	local now
	if call("DriverBeacon", W.DriverBeacon) == nil then
		local key = dr("SeenThrough")
		if type(key) ~= "string" and dr("IsCaptain") == false and dr("NetDriver") ~= true then key = dr("CaptainKey") end
		if type(key) == "string" and key ~= W.myKey then now = { key = key, name = NS.nameOf(key) } end
	else leadAt = -1000 end -- (riders see mine: at once)
	if now then lead, leadAt = now, t elseif t - leadAt > LEAD_HOLD then lead = nil end
	return lead
end
end
-- The crew's shift as this window's Wuber logged it: { rides, copper, mine, mineCopper, by = { { name, rides, copper, me } }, bars = { { mine, all } } }
function NS.crewShift(sum, bars)
	local start, out, by, now = type(sum) == "table" and tonumber(sum.start) or nil, { rides = 0, copper = 0, mine = 0, mineCopper = 0, by = {}, bars = {}, hour = 0 }, {}, time()
	for i = 1, bars do out.bars[i] = { 0, 0 } end
	local l = W.db and W.db.drive and W.db.drive.log
	local function read(list, mine)
		for i = type(list) == "table" and #list or 0, 1, -1 do
			local f = {}
			for x in (tostring(list[i]) .. ","):gmatch("([^,]*),") do f[#f + 1] = x end
			local at, copper = tonumber(f[1]), tonumber(f[2]) or 0
			if not at or at < now - 3600 and at < (start or now) then return end
			local ride = f[7] ~= "0" and 1 or 0
			local id = bars - math.floor((now - at) / 300)
			if ride == 1 and id >= 1 and id <= bars then
				out.hour = out.hour + 1
				out.bars[id][2] = out.bars[id][2] + 1
				if mine then out.bars[id][1] = out.bars[id][1] + 1 end
			end
			if start and at >= start then
				local k = mine and "*me" or f[5] or "?"
				local e = by[k]
				if not e then
					e = { name = mine and tostring(W.Full and W.Me and W.Full(W.Me()) or "?") or NS.nameOf(k), rides = 0, copper = 0, me = mine or nil }
					by[k], out.by[#out.by + 1] = e, e
				end
				e.rides, e.copper = e.rides + ride, e.copper + copper
				out.rides, out.copper = out.rides + ride, out.copper + copper
				if mine then out.mine, out.mineCopper = out.mine + ride, out.mineCopper + copper end
			end
		end
	end
	if type(l) == "table" then read(l.rides, true) read(l.team, false) end
	table.sort(out.by, function(a, b) if a.copper ~= b.copper then return a.copper > b.copper end return a.name < b.name end)
	return out
end
-- Wuber's figures of the shift, with the crew's in mine. Wuber's own table isn't changed.
function NS.shiftSum(sum)
	if type(sum) ~= "table" or not (NS.crewOn() or NS.crewLead()) then return sum end
	local out = {}
	for k, v in pairs(sum) do out[k] = v end
	out.rides, out.copper = (tonumber(sum.rides) or 0) + (tonumber(sum.crewRides) or 0), (tonumber(sum.copper) or 0) + (tonumber(sum.crewCopper) or 0)
	out.crewRides, out.crewCopper = 0, 0
	return out
end
-- The lines of Wuber's ride log that are mine: "time,copper,name,dest,how,price[,first]"; the crew's, "time,copper,name,dest,cashier,payee[,first]",
-- only when they count, as fn(line, true).
function NS.rideLines(fn)
	local l = W.db and W.db.drive and W.db.drive.log
	if type(l) ~= "table" then return end
	for _, line in ipairs(type(l.rides) == "table" and l.rides or {}) do fn(tostring(line), false) end
	if NS.crewOn() then for _, line in ipairs(type(l.team) == "table" and l.team or {}) do fn(tostring(line), true) end end
end

-- The ride log is read line by line, so only when something was logged, or every EARN_TTL seconds.
local function readEarnings()
	local t = GetTime()
	if not earnDirty and t - earnAt < EARN_TTL then return end
	earnDirty, earnAt = false, t
	local since = dr("DayStart")
	local tot = since and dr("LogTotals", since, (NS.crewOn() or NS.crewLead()) and "crew" or "me") or nil
	local raw = dr("ShiftSummary")
	local shift = NS.shiftSum(raw)
	earn = {
		today = tot, todayRate = tot and perHour(tot.copper, (tot.open or 0) * 60) or nil,
		shift = shift, shiftRate = shift and perHour(shift.copper, shift.open) or nil,
		crew = NS.crewLead() and NS.crewShift(raw, 12) or nil,
	}
end

local function samePlace(a, b)
	return type(a) == "string" and type(b) == "string" and W.SamePlace(a, b) == true
end

-- Another summon driver: not me, my crew, someone I hid, or a food or raid beacon.
local function isRival(key, d)
	if type(d) ~= "table" or key == W.myKey or d.eats or d.isEats or d.kind == "eats" or d.service == "eats" or d.mode == "raid" then return false end
	if type(d.class) == "string" and d.class:upper() == "MAGE" then return false end
	if d.state ~= "open" and d.state ~= "busy" and d.state ~= "paused" then return false end
	if dr("IsCrewKey", key) == true then return false end
	return not call("IsHidden", W.IsHidden, key)
end

-- (2.47.0) The drivers Wuber knows here, and with them those my scout hears (NS.scouted, further down; nil without one). Wuber's own table
-- is never written to. A driver's own word goes before what others say of them, and mine before the scout's.
function NS.drivers()
	local more = NS.scouted
	if not more then return W.drivers end
	local out = {}
	for key, d in pairs(more) do out[key] = d end
	for key, d in pairs(W.drivers) do
		if not (d.told and out[key] and not out[key].told) then out[key] = d end
	end
	return out
end
-- A ride count to go by: two sources may lag each other, so one a little behind the last count doesn't set it back (it would count twice).
function NS.rankOf(last, d)
	local n = d.rank
	if NS.scouted and last and n < last.n and last.n - n <= 5 then return last.n end
	return n
end
-- Wuber's summary of every place, with the scout's drivers added to copies of its rows. Wuber's own rows stay as they are.
function NS.placeSummary()
	local DL = W.DriverList
	local sum = type(DL) == "table" and call("PlaceSummary", DL.PlaceSummary) or {}
	local more = NS.scouted
	if not more then return sum end
	local old = NS.sumKept
	if old and old.from == sum and old.more == more and GetTime() - old.at < 2 then return old.out end
	local out, at = {}, {}
	for i, e in ipairs(sum) do
		local c = {}
		for k, v in pairs(e) do c[k] = v end
		out[i] = c
	end
	for key, d in pairs(more) do
		if not W.drivers[key] and isRival(key, d) and d.state ~= "paused" then
			local e = at[d.dest]
			if not e then
				for _, c in ipairs(out) do if samePlace(c.place, d.dest) then e = c break end end
				if not e then
					e = { place = d.dest, drivers = 0, open = 0, busy = 0, waiting = 0 }
					out[#out + 1] = e
				end
				at[d.dest] = e
			end
			e[d.state] = (tonumber(e[d.state]) or 0) + 1
			e.drivers = (tonumber(e.open) or 0) + (tonumber(e.busy) or 0)
			if d.state == "open" and not d.told and d.price > 0 and not (W.MIN_PRICE and d.price < W.MIN_PRICE) then
				if not e.lo or d.price < e.lo then e.lo = d.price end
				if not e.hi or d.price > e.hi then e.hi = d.price end
			end
		end
	end
	NS.sumKept = { from = sum, more = more, at = GetTime(), out = out }
	return out
end

-- A driver Wuber still lists who has gone quiet: not heard first-hand for INACTIVE s (d.heard: what Wuber's own list shows as
-- "heard 12 min ago") AND whose ride count has not moved in that time either (Wuber passes counts on through other drivers, so
-- a count that goes up means they are still driving even when not heard directly). A row first seen gets INACTIVE s of grace,
-- also after a /reload. Returns the minutes since last heard, or nil while active. Read only.
local INACTIVE = 300
local moved = {} -- key -> { n = the last ride count, at = GetTime() it changed or was first seen }
-- (2.32.1) For the driver's light: seconds since their ride count last went up (and whether one was seen at all since the HUD first
-- heard them), and seconds since Wuber last heard from them.
function NS.driverSeen(key)
	local t, mv, d = GetTime(), moved[key], W.drivers and (W.drivers[key] or NS.scouted and NS.scouted[key])
	local heard = d and tonumber(d.heard)
	return mv and t - mv.at or nil, mv and mv.ch or false, heard and heard <= t and t - heard or nil
end
local function inactiveFor(key, d)
	local t, n = GetTime(), tonumber(d.rank)
	local mv = moved[key]
	-- (ch: a ride seen, not just first heard. 2.49.0: no count just now, or one source a little behind the other, is no news of a ride)
	if not mv then mv = { n = n, at = t, ch = false }; moved[key] = mv
	elseif n and mv.n == nil then mv.n = n
	elseif n and n ~= mv.n and not (NS.scouted and n < mv.n and mv.n - n <= 5) then mv = { n = n, at = t, ch = n > mv.n }; moved[key] = mv end
	local heard = tonumber(d.heard)
	if not heard or heard > t then return nil end
	if t - heard > INACTIVE and t - mv.at > INACTIVE then return math.floor((t - heard) / 60) end
	return nil
end

---------------------------------------------------------------------------
-- Your share of the rides at your place
---------------------------------------------------------------------------

-- Every driver's Wuber sends its verified summons count (d.rank; mine is DR.RankCount, counted by the same rules), so what a
-- count rises by is the rides that driver got. Kept in WuberHudDB.share, so a /reload loses nothing:
--   place, last = { [key] = { n, at } }, blocks = { [number] = { [key] = { s, on, all, name; mine also: watched, free, turned } } }
-- s: seconds open or busy here while I was open too; on: rides in that time; all: rides here whether I was open or not.
-- watched, free: seconds I was listed, and those of them with nobody ahead or waiting; turned: requests my Wuber turned away.
-- Only time I was open myself counts for the share: what others got while I was closed says nothing about it.
-- Wuber loses sight of drivers who are still there (a silent channel, a lost whisper) for minutes at a time. Their count goes
-- on, so when they are back here within the hour the rides in between are added (catchUp), spread over that time.
-- The fair share is my part of all those seconds: 10 drivers here all along is 10 %, one who came late weighs less.
local ME = "*me"
local trackedAt, dutyAt = nil, -1000

-- Drops the blocks older than the last WINDOW s of open time: a break does not use that time up. open(block): its open seconds.
local function prune(blocks, now, open)
	for id in pairs(blocks) do
		if id > now or id <= now - OLDEST / BLOCK then blocks[id] = nil end
	end
	local sum = 0
	for id = now, now - OLDEST / BLOCK + 1, -1 do
		local b = blocks[id]
		if b then
			if sum >= WINDOW then blocks[id] = nil else sum = sum + open(b) end
		end
	end
end

-- The part of block id, up to time t, that `secs` open seconds make: rides nobody saw one by one count by that part.
local function partOpen(id, t, secs)
	local long = math.min(BLOCK, t - id * BLOCK)
	return long > 0 and math.min(1, secs / long) or 0
end

local function shareDB(place)
	local db = WuberHudDB.share
	if type(db) ~= "table" or type(db.last) ~= "table" or type(db.blocks) ~= "table" or db.v ~= 3 -- (before 1.10.1 rides of a break counted against me)
		or (place and not samePlace(db.place, place)) then
		db = { v = 3, place = place, last = {}, blocks = {} }
		WuberHudDB.share = db
	end
	return db
end

-- As Wuber's DriverList.FreeOnly has it: only a driver free now gets an even share of the bookings.
local function amFree(b)
	return b.state == "open" and (b.queue or 0) == 0 and (b.ahead or 0) == 0 and b.seats ~= 0
end

-- key was out of sight since last.at and has got `more` rides since: they were driving, so those rides, and their time here
-- beside mine, go into the blocks in between that this HUD saw.
local function catchUp(db, key, name, last, more, t)
	local function row(at)
		local block = db.blocks[math.floor(at / BLOCK)]
		if not block then return nil end
		if not block[key] then block[key] = { s = 0, on = 0, all = 0 } end
		block[key].name = name
		return block[key], block[ME]
	end
	for id = math.floor(last.at / BLOCK), math.floor(t / BLOCK) do
		local theirs, mine = row(id * BLOCK)
		if theirs and mine and key ~= ME then theirs.s = math.max(theirs.s, mine.s) end
	end
	for i = 1, more do
		local theirs, mine = row(last.at + (t - last.at) * (i - 0.5) / more)
		if theirs then
			theirs.all = theirs.all + 1
			if mine then theirs.on = theirs.on + partOpen(math.floor((last.at + (t - last.at) * (i - 0.5) / more) / BLOCK), t, mine.s) end
		end
	end
end

local function track(m, beacon)
	if not m.place then trackedAt = nil return end
	local t = time()
	local step = trackedAt and t - trackedAt or 0
	if trackedAt and step == 0 then return end -- (once a second at most)
	trackedAt = t
	if step < 0 or step > 15 then step = 0 end -- (a loading screen or a clock put right is no time here)
	local duty = m.status == "OPEN" and m.listed
	if duty then dutyAt = t end
	local counts = t >= dutyAt and t - dutyAt <= GRACE -- (a count comes up to a minute after its ride)
	local db = shareDB(m.place)
	local now = math.floor(t / BLOCK)
	-- (2.26.0) the share since my price last changed: a running count beside the hour's blocks, started again at each change
	local price = beacon and tonumber(beacon.price)
	local sc = NS.sc
	if price and (not sc or sc.price ~= price or not samePlace(sc.place, m.place)) then
		sc = { price = price, place = m.place, at = t, rows = {} }
		NS.sc = sc
	end
	if NS.shareBlockDone then NS.shareBlockDone(db, now, m.place) end -- (2.24.0: what each price got me, kept by price)
	prune(db.blocks, now, function(b) return b[ME] and b[ME].s or 0 end)
	local block = db.blocks[now]
	if not block then block = {}; db.blocks[now] = block end
	local function note(key, name, n, here)
		if key ~= ME then
			relink(db.last, key)
			for _, b in pairs(db.blocks) do relink(b, key, addRow) end
		end
		local row = block[key]
		if not row then row = { s = 0, on = 0, all = 0 }; block[key] = row end
		row.name = name
		if duty and here then row.s = row.s + step end
		local srow = sc and sc.rows[key]
		if sc and not srow then srow = { s = 0, on = 0 }; sc.rows[key] = srow end
		if srow then
			srow.name = name
			if duty and here then srow.s = srow.s + step end
		end
		local last = db.last[key]
		local more = last and t >= last.at and n - last.n or 0
		if more > 0 and t - last.at > GAP then
			if more <= JUMP + (t - last.at) / PER_RIDE then
				catchUp(db, key, name, last, more, t)
				if key ~= ME then NS.rides(name, more, true) end
			end
		elseif more > 0 and more <= JUMP then
			row.all = row.all + more
			if counts then row.on = row.on + more end
			if counts and srow then srow.on = srow.on + more end
			if key ~= ME then NS.rides(name, more) end
		end
		db.last[key] = { n = n, at = t }
	end
	for key, last in pairs(db.last) do
		if t - last.at > WINDOW or last.at > t then db.last[key] = nil end
	end
	note(ME, nil, tonumber(dr("RankCount")) or 0, duty)
	if duty and beacon then
		local mine = block[ME]
		mine.watched = (mine.watched or 0) + step
		if amFree(beacon) then mine.free = (mine.free or 0) + step end
		local price = tonumber(beacon.price)
		if price and step > 0 then
			mine.ps = mine.ps or {}
			mine.ps[price] = (mine.ps[price] or 0) + step
			if NS.priceSettling and NS.priceSettling(price, t) then mine.unsettled = true end
		end
	end
	local at = {}
	for key, d in pairs(NS.drivers()) do
		local dest = d.dest
		if type(dest) == "string" and type(d.rank) == "number" and not d.told then -- (their own word only)
			if at[dest] == nil then at[dest] = samePlace(dest, m.place) end
			if not at[dest] then
				db.last[key] = nil -- (driving somewhere else: what they get there is no ride of this place)
			elseif isRival(key, d) then
				note(key, d.name, NS.rankOf(db.last[key], d), d.state ~= "paused" and not inactiveFor(key, d)) -- (an inactive driver's time is no part of the fair share)
			end
		end
	end
end

-- Requests turned away since the last look (Wuber's own log of today counts them), while I was not closed.
local turnedBefore = nil
local function noteTurned(m)
	local n = earn.today and tonumber(earn.today.wdec)
	if not n then return end
	local more = turnedBefore and n - turnedBefore or 0
	turnedBefore = n
	if more <= 0 or not m.place or m.status == "OFF" then return end
	NS.turnedAway(more)
	local block = shareDB(m.place).blocks[math.floor(time() / BLOCK)]
	local mine = block and block[ME]
	if mine then mine.turned = (mine.turned or 0) + more end
end

---------------------------------------------------------------------------
-- Other places
---------------------------------------------------------------------------

-- The same counts as for the share, for every place at once, from what Wuber hears anyway (nothing is sent). Only while I am open:
-- closed, Wuber hears hardly anybody. WuberHudDB.places:
--   last = { [key] = { n, at, place } }, blocks = { [number] = { obs, by = { [place] = { rides, gold, secs } } } }
-- obs: seconds watched; secs: driver seconds there; gold: each ride at its driver's price of the moment (copper).
local placesAt = nil

local canon = {} -- a driver's text -> Wuber's own name of a known place, or false
local function placeOf(dest)
	if type(dest) ~= "string" then return nil end
	if canon[dest] == nil then
		local name, known = call("ValidDest", W.ValidDest, W.CleanDest(dest))
		canon[dest] = known and name or false
	end
	return canon[dest] or nil
end

local placeSeen = {} -- [block][place][key] = true: who was counted in a block's row.n, in memory only
local function trackPlaces(m, beacon)
	if not (beacon and m.status == "OPEN") then placesAt = nil return end
	local t = time()
	local step = placesAt and t - placesAt or 0
	if placesAt and step == 0 then return end
	placesAt = t
	if step < 0 or step > 15 then step = 0 end
	local db = WuberHudDB.places
	if type(db) ~= "table" or type(db.last) ~= "table" or type(db.blocks) ~= "table" then
		db = { last = {}, blocks = {} }
		WuberHudDB.places = db
	end
	local now = math.floor(t / BLOCK)
	prune(db.blocks, now, function(b) return b.obs end)
	for key, last in pairs(db.last) do
		if t - last.at > WINDOW or last.at > t then db.last[key] = nil end
	end
	local block = db.blocks[now]
	if not block then block = { obs = 0, by = {} }; db.blocks[now] = block end
	for id in pairs(placeSeen) do if id < now - OLDEST / BLOCK then placeSeen[id] = nil end end
	block.obs = block.obs + step
	local function add(id, place, rides, gold, secs)
		local b = db.blocks[id]
		if not b then return end
		local row = b.by[place]
		if not row then row = { rides = 0, gold = 0, secs = 0 }; b.by[place] = row end
		row.rides, row.gold, row.secs = row.rides + rides, row.gold + gold, row.secs + secs
	end
	local function note(key, place, n, price, working)
		relink(db.last, key)
		if not place then db.last[key] = nil return end
		if working then
			add(now, place, 0, 0, step)
			local seen = placeSeen[now] or {}
			placeSeen[now] = seen
			seen[place] = seen[place] or {}
			if not seen[place][key] then
				seen[place][key] = true
				local row = db.blocks[now].by[place]
				row.n = (row.n or 0) + 1
			end
		end
		local last = db.last[key]
		local more = last and last.place == place and n - last.n or 0
		local gap = last and t - last.at or 0
		if more > 0 and more <= JUMP + (gap > GAP and gap / PER_RIDE or 0) then
			if gap <= GAP then
				add(now, place, more, more * price, 0)
			else -- (out of sight meanwhile, and driving: spread over that time)
				local parts = math.ceil(gap / BLOCK)
				for i = 1, parts do
					local id = math.floor((last.at + gap * (i - 0.5) / parts) / BLOCK)
					local part = db.blocks[id] and partOpen(id, t, db.blocks[id].obs) / parts or 0
					add(id, place, more * part, more * price * part, gap * part)
				end
			end
		end
		db.last[key] = { n = n, at = t, place = place }
	end
	note(ME, placeOf(m.place), tonumber(dr("RankCount")) or 0, beacon.price or 0, true)
	for key, d in pairs(NS.drivers()) do
		if type(d.rank) == "number" and not d.told and isRival(key, d) then
			note(key, placeOf(d.dest), NS.rankOf(db.last[key], d), tonumber(d.price) or 0, d.state ~= "paused")
		end
	end
end

-- (2.7.1, after Wuber Market) A place riders want and no driver serves: riders put a bounty on it (Wuber's own list, offers over
-- 3 x the median left out) and no driver Wuber lists stands anywhere in that zone, nor do I. The most wanted first; nil when
-- none, or when a zone can't be told. Only what Wuber already heard: { place, riders, low, high }.
local function readWanted(m)
	local B, BZ = W.Bounty, W.BusyZones
	local zoneOf = BZ and BZ.ZoneOf
	if not (B and type(zoneOf) == "function") then return nil end
	local served = {}
	local mine = m.place and call("ZoneOf", zoneOf, m.place)
	if mine then served[mine] = true end
	for _, d in pairs(NS.drivers()) do
		if type(d.dest) == "string" and not d.told and d.state ~= "paused" then
			local z = call("ZoneOf", zoneOf, d.dest)
			if z then served[z] = true end
		end
	end
	for _, b in ipairs(call("Bounty.Demand", NS.bountyDemand) or {}) do
		local z = type(b.place) == "string" and call("ZoneOf", zoneOf, b.place)
		if z and not served[z] and (b.riders or 0) >= 1 then return b end
	end
	return nil
end

-- { secs = watched, here = row or nil, list = rows, better = row or nil }; a row: { place, rides and gold an hour (all drivers), drivers
-- (how many at a time), price (the usual one), each and eachRides (what one driver gets: here as it is, elsewhere with me as one more) }.
local function readPlaces(m)
	local out = { secs = 0, list = {} }
	local db, sums = WuberHudDB.places, {}
	if type(db) ~= "table" then return out end
	for _, b in pairs(db.blocks) do
		out.secs = out.secs + b.obs
		for place, row in pairs(b.by) do
			local sum = sums[place]
			if not sum then sum = { rides = 0, gold = 0, secs = 0, n = 0 }; sums[place] = sum end
			sum.rides, sum.gold, sum.secs = sum.rides + row.rides, sum.gold + row.gold, sum.secs + row.secs
			sum.n = math.max(sum.n, row.n or 0)
		end
	end
	if out.secs < 60 then return out end
	local hours, mine = out.secs / 3600, placeOf(m.place)
	for place, sum in pairs(sums) do
		local row = { place = place, seen = sum.rides, rides = sum.rides / hours, gold = sum.gold / hours, drivers = sum.secs / out.secs,
			price = sum.rides > 0 and sum.gold / sum.rides or nil, here = place == mine, many = sum.n }
		row.few = not row.here and sum.n < PLACE_DRIVERS -- (2.7.0, as Wuber Market: too few drivers heard there to say)
		local among = math.max(1, row.here and row.drivers or row.drivers + 1)
		row.each, row.eachRides = row.gold / among, row.rides / among
		out.list[#out.list + 1] = row
		if row.here then out.here = row end
	end
	table.sort(out.list, function(a, b)
		if a.each ~= b.each then return a.each > b.each end
		return a.place < b.place
	end)
	if out.secs >= PLACE_SECS and out.here and out.here.seen >= PLACE_RIDES then
		for _, row in ipairs(out.list) do
			if not row.here and row.seen >= PLACE_RIDES and not row.few then
				if row.each >= out.here.each * PLACE_BETTER then out.better = row end
				break -- (the best of those with enough rides)
			end
		end
	end
	return out
end

---------------------------------------------------------------------------
-- Drivers out of sight
---------------------------------------------------------------------------

-- Wuber drops a driver it hasn't heard for some minutes, keeps the names of 60 at most. So this keeps its own list of who was
-- here (WuberHudDB.roster, [key] = { name, addr, place, at }) and shows who dropped out of sight. It never asks them anything:
-- since 2.0 the HUD sends nothing on Wuber's network, so it adds no load to Wuber's channels however many drivers run it.
local asks = {} -- (always empty since 2.0: nobody is asked)

-- A name another character of mine sees at my place (the Companion's link): listed like any other who is out of sight.
function NS.hint(name)
	local key = W.Key(name)
	local db = WuberHudDB.roster
	if not key or type(db) ~= "table" or W.drivers[key] or not NS.model or not NS.model.place then return end
	db[key] = { name = name, addr = db[key] and db[key].addr or name, place = NS.model.place, at = time() }
end

local function noteRoster()
	local db = WuberHudDB.roster
	if type(db) ~= "table" then db = {}; WuberHudDB.roster = db end
	local t = time()
	for key, d in pairs(W.drivers) do
		if not d.told and type(d.dest) == "string" and type(d.name) == "string" then
			local row = db[key]
			if not row then row = {}; db[key] = row end
			row.name, row.addr, row.place, row.at = d.name, d.addr, d.dest, t
			asks[key] = nil
		end
	end
	for key, row in pairs(db) do
		if t - (row.at or 0) > KEEP or row.at > t + 60 then db[key] = nil end
	end
	return db
end

-- Who was last heard at `place` and is out of sight now, the latest heard first: { key, name, addr, at, n (asks), away }.
local function missing(place)
	local out = {}
	if not place then return out end
	local Base = W.Mod("Net.Base")
	local function add(key, name, addr, at, where)
		if out[key] or W.drivers[key] or (NS.scouted and NS.scouted[key]) or not name or not at or time() - at > KEEP or not samePlace(where, place) then return end
		if key == W.myKey or dr("IsCrewKey", key) == true or call("IsHidden", W.IsHidden, key) then return end
		local a = asks[key]
		local row = { key = key, name = name, addr = addr or name, at = at, n = a and a.n or 0, asked = a and a.at,
			away = call("away", Base.away, key, GetTime()) == true }
		out[key], out[#out + 1] = row, row
	end
	for key, row in pairs(WuberHudDB.roster or {}) do add(key, row.name, row.addr, row.at, row.place) end
	for key, row in pairs(W.db and W.db.seenDrivers or {}) do
		if type(row) == "table" and call("SeenHere", W.SeenHere, row) then
			local known = WuberHudDB.roster and WuberHudDB.roster[key]
			if not known then add(key, row.name, row.addr, row.at, row.place) end -- (mine is as new, and knows where they went)
		end
	end
	table.sort(out, function(a, b)
		if a.at ~= b.at then return a.at > b.at end
		return a.key < b.key
	end)
	return out
end

-- The last hour: { mine, total, share, fair, expected, secs, list = { { name, me, on, s } ... }, all = { [key] = rides } }.
local function readShare(place)
	local sums, out = {}, { mine = 0, total = 0, secs = 0, watched = 0, free = 0, turned = 0, turnedNow = 0, list = {}, all = {} }
	if not place then return out end
	local now = math.floor(time() / BLOCK)
	for id, block in pairs(shareDB(place).blocks) do
		local me = block[ME]
		if me then
			out.watched, out.free = out.watched + (me.watched or 0), out.free + (me.free or 0)
			out.turned = out.turned + (me.turned or 0)
			if id >= now - 1 then out.turnedNow = out.turnedNow + (me.turned or 0) end
		end
		for key, row in pairs(block) do
			local sum = sums[key]
			if not sum then sum = { key = key, me = key == ME, s = 0, on = 0 }; sums[key] = sum end
			sum.s, sum.on = sum.s + row.s, sum.on + row.on
			sum.name = row.name or sum.name
			if id > now - WINDOW / BLOCK then out.all[key] = (out.all[key] or 0) + row.all end -- (the list's: the last hour as it is)
		end
	end
	local present = 0
	for _, sum in pairs(sums) do
		if sum.me or sum.s > 0 or sum.on > 0 then
			out.list[#out.list + 1] = sum
			out.total, present = out.total + sum.on, present + sum.s
			if sum.me then out.mine, out.secs = sum.on, sum.s end
		end
	end
	for _, sum in ipairs(out.list) do sum.on = math.floor(sum.on + 0.5) end
	table.sort(out.list, function(a, b)
		if a.on ~= b.on then return a.on > b.on end
		if a.me ~= b.me then return a.me end
		return tostring(a.name) < tostring(b.name)
	end)
	if present > 0 then out.fair = out.secs / present end
	out.total = math.floor(out.total + 0.5)
	if out.total > 0 then out.share = out.mine / out.total end
	out.expected = (out.fair or 0) * out.total
	return out
end

-- (2.26.0) My share since my price last changed, in readShare's shape (the lights' and the driver list's fields from `hour`).
local function shareSincePrice(hour)
	local sc = NS.sc
	if not sc then return hour end
	local out = { mine = 0, total = 0, secs = 0, list = {}, since = sc.at, price = sc.price, view = "price" }
	for k, v in pairs(hour) do if out[k] == nil and k ~= "list" and k ~= "mine" and k ~= "total" and k ~= "secs" and k ~= "fair" and k ~= "share" and k ~= "expected" then out[k] = v end end
	local present = 0
	for key, row in pairs(sc.rows) do
		local me = key == ME
		if me or row.s > 0 or row.on > 0 then
			out.list[#out.list + 1] = { key = key, me = me, name = row.name, s = row.s, on = row.on }
			out.total, present = out.total + row.on, present + row.s
			if me then out.mine, out.secs = row.on, row.s end
		end
	end
	table.sort(out.list, function(a, b)
		if a.on ~= b.on then return a.on > b.on end
		if a.me ~= b.me then return a.me end
		return tostring(a.name) < tostring(b.name)
	end)
	if present > 0 then out.fair = out.secs / present end
	if out.total > 0 then out.share = out.mine / out.total end
	out.expected = (out.fair or 0) * out.total
	return out
end

-- The words and colour of the banner, and whether it is a verdict.
local function verdict(m)
	local s = m.share
	if m.crew then return L["IN A CREW"], GREY, false end
	if #s.list < 2 then
		return m.status == "OPEN" and L["NO RIVALS TO COMPARE"] or L["OPEN TO MEASURE"], GREY, false
	end
	if s.secs < ENOUGH_SECS or s.total < ENOUGH_RIDES or math.max(s.expected, s.mine) < ENOUGH_YOURS then return L["MEASURING..."], GREY, false end
	local ratio = s.share / s.fair
	if ratio >= 1.25 then return L["ABOVE YOUR SHARE"], GREEN, true end
	if ratio >= 0.8 then return L["GOOD SHARE"], GREEN, true end
	if ratio >= 0.5 then return L["UNDER YOUR SHARE"], AMBER, true end
	return L["WELL UNDER YOUR SHARE"], RED, true
end

---------------------------------------------------------------------------
-- The three lights: each is { value, colour, why }
---------------------------------------------------------------------------

-- The rider who has waited longest in my group for a cast to start, while nobody is being summoned: name, seconds.
local function waitingRider()
	local DR = W.Drive
	local list = type(DR) == "table" and DR.customers
	if type(list) ~= "table" then return nil end
	local name, longest
	for _, c in pairs(list) do
		if c.state == "summoning" then return nil end
		if c.state == "joined" and not c.crewRide and tonumber(c.joinedAt) then
			local unit = type(DR.units) == "table" and DR.units[c.key]
			local waited = GetTime() - c.joinedAt
			if unit and dr("Online", unit) ~= false and dr("Here", unit) ~= true and (not longest or waited > longest) then
				name, longest = c.name, waited
			end
		end
	end
	return name, longest
end

-- SPEED: my usual request to arrival (the figure my Wuber sends to riders) against the middle one of the others here.
local function speedLight(m)
	local total, cast, n = dr("SummonAvg")
	local others = {}
	for _, d in ipairs(m.rivals) do
		if d.avg and not d.told then others[#others + 1] = d.avg end
	end
	table.sort(others)
	local k = #others
	local usual = k > 0 and math.floor((others[math.ceil(k / 2)] + others[math.floor(k / 2) + 1]) / 2 + 0.5) or nil
	local out = { total = total, cast = cast, others = usual, n = n or 0 }
	local name, waited = waitingRider()
	if m.status ~= "OFF" and waited and waited >= WAIT_AMBER then
		out.value, out.colour = "WAIT " .. math.floor(waited) .. "s", waited >= WAIT_RED and RED or AMBER
		out.why = W.ShowName(name or "?", "rider") .. L[" is in your group and waiting to be summoned."]
	elseif not total then
		out.value, out.colour = "-", GREY
		out.why = L["Needs 3 paid summons that Wuber saw from start to finish."]
	else
		out.value = total .. "s"
		if not usual then
			out.colour, out.why = WHITE, L["No other driver here sends their time yet."]
		elseif total <= usual * 1.1 then
			out.colour, out.why = GREEN, L["As quick as the others here, or quicker."]
		elseif total <= usual * 1.4 then
			out.colour, out.why = AMBER, L["A little slower than the others here."]
		else
			out.colour, out.why = RED, L["Clearly slower than the others here."]
		end
	end
	return out
end

-- FREE: the part of my listed time with nobody ahead or waiting.
local function freeLight(m)
	local s = m.share
	if s.watched < ENOUGH_SECS then return { value = "-", colour = GREY, why = L["Needs 10 minutes open."] } end
	local part = s.free / s.watched
	local out = { value = math.floor(part * 100 + 0.5) .. "%", part = part }
	if part >= 0.7 then
		out.colour, out.why = GREEN, L["Usually available when a rider books."]
	elseif part >= 0.5 then
		out.colour, out.why = AMBER, L["Often busy: those bookings go to available drivers first."]
	else
		out.colour, out.why = RED, L["Busy most of the time: a second summoner could take more."]
	end
	return out
end

-- (2.51.0) The Soul Shards of everybody in my crew who can summon: me, and the Warlocks in Wuber's own order of summoning who are online.
-- Their counts are what their Wuber tells the crew anyway. Returns the total, { { name, n (nil: not known) } }, and whether one isn't known;
-- nil when nobody here is a Warlock.
function NS.crewShards()
	local DR = W.Drive
	if type(DR) ~= "table" then return nil end
	local total, list, unknown, done = 0, {}, false, {}
	local function add(name, n)
		n = tonumber(n)
		if n and n < 0 then n = nil end
		list[#list + 1] = { name = tostring(W.Full and W.Full(name) or name), n = n }
		if n then total = total + n else unknown = true end
	end
	if dr("IsWarlock") == true and dr("CantSummon", W.myKey) ~= true then
		done[W.myKey or ""] = true
		add(W.Me and W.Me() or "?", dr("Shards"))
	end
	local order = dr("CastOrder")
	for _, k in ipairs(type(order) == "table" and order or {}) do
		local unit = type(DR.units) == "table" and DR.units[k] or nil
		if type(k) == "string" and not done[k] and k ~= W.myKey and not (unit and dr("Online", unit) == false) then
			done[k] = true
			local peer = type(DR.peers) == "table" and DR.peers[k] or nil
			add(type(peer) == "table" and peer.name or k, type(peer) == "table" and dr("SummonerHasApp", k) and peer.shards or nil)
		end
	end
	if #list == 0 then return nil end
	return total, list, unknown
end

-- READY: whether I can take a rider now.
local AUTO_WHY = {
	crew = { L["CLICKERS"], L["Two clickers must be online in your group."] },
	shards = { L["SHARDS"], L["Not enough soul shards: Wuber has paused you."] },
	flight = { L["FLYING"], L["Wuber pauses you on a flight."] },
	instance = { L["INSTANCE"], L["Wuber pauses you in an instance."] },
	away = { L["AWAY"], L["You're marked away: move to clear it."] },
	dead = { L["DEAD"], L["Wuber pauses you while you're dead (2.9.29): nobody new until you're back in your body."] },
}
local function readyLight(m, beacon)
	local function light(value, colour, why) return { value = value, colour = colour, why = why } end
	if m.status == "OFF" then return light(L["CLOSED"], GREY, L["You're not open."]) end
	if dr("Mode") == "raid" then return light(L["RAID"], GREY, L["Raid summons are not on the rider list."]) end
	local auto = dr("AutoPauseReason")
	if auto then
		local w = AUTO_WHY[auto] or { "PAUSED", L["Wuber has paused you."] }
		return light(w[1], RED, w[2])
	end
	if dr("IsPaused") == true then return light("PAUSED", AMBER, L["You paused: no new riders."]) end
	if dr("CrewShort") == true then return light(L["CLICKERS"], RED, AUTO_WHY.crew[2]) end
	if m.crew then
		local own = dr("IsWarlock") == true and dr("CantSummon", W.myKey) ~= true and tonumber(dr("Shards")) or nil
		local all, _, unknown = NS.crewShards()
		if own == 0 then return light(L["0 SHARDS"], AMBER, L["You have no soul shards left, so others in the crew have to summon."]) end
		if all and not unknown and all <= SHARDS_LOW then return light(all .. (all == 1 and L[" SHARD"] or L[" SHARDS"]), AMBER, L["Your crew's soul shards are running low."]) end
		return light(L["YES"], GREEN, (L["You're in %s's crew. Riders book %s, and you help."]):format(m.crew.name, m.crew.name))
	end
	if dr("CanInvite") == false then return light(L["NO LEAD"], RED, L["Nobody in your crew can invite: you or a crew Warlock must lead the group."]) end
	if not beacon then return light(L["NOT LISTED"], RED, L["Riders can't see you: check Wuber's Drive screen."]) end
	if beacon.state == "paused" then return light("PAUSED", RED, L["Riders see you as paused: check Wuber's Drive screen."]) end
	if dr("LastRide") == true then return light(L["LAST RIDE"], AMBER, L["You chose last ride: new riders are turned away."]) end
	if m.share.turnedNow > 0 then
		return light(m.share.turnedNow .. L[" MISSED"], RED, L["Wuber turned riders away in the last few minutes (paused, full, or an old price)."])
	end
	if beacon.seats == 0 then return light(L["FULL"], AMBER, L["Your group is full."]) end
	local shards, who, unknown = NS.crewShards()
	if shards and not unknown and shards <= SHARDS_LOW then return light(shards .. (shards == 1 and L[" SHARD"] or L[" SHARDS"]), AMBER, #who > 1 and L["Your crew's soul shards are running low."] or L["Your soul shards are running low."]) end
	return light(L["YES"], GREEN, L["Riders can book you now."])
end

-- The other drivers at `place`, cheapest first, and the lowest open or busy price.
-- Who is listed is Wuber's own say (its expiry, its rings): the HUD shows what this client's Wuber has, and counts rides from it.
local STATE_ORDER = { open = 1, busy = 2, paused = 3 }

-- The usual price at a place: the middle of the prices heard there in the last RANGE_DAYS days, one per driver (their latest),
-- mine included. WuberHudDB.prices[place][key] = { p = copper, at = time() }. With fewer than RANGE_MIN drivers on record, the
-- cheapest price there now stands in. A driver dearer than RANGE_TIMES times it (and RANGE_ABOVE more) is "excluded": greyed,
-- listed last, left out of the top price and of being alone. That is for the quest summon chains at 30 gold and the like.
local RANGE_DAYS, RANGE_MIN, RANGE_TIMES, RANGE_ABOVE = 7, 6, 3, 20000
local function usualPrice(place, list, mine)
	local all = WuberHudDB.prices
	if type(all) ~= "table" then all = {}; WuberHudDB.prices = all end
	local log = all[place]
	if type(log) ~= "table" then log = {}; all[place] = log end
	local now = time()
	for _, r in ipairs(list) do
		relink(log, r.key)
		if not r.quiet and not r.told and r.state ~= "paused" then log[r.key] = { p = r.price, at = now } end
	end
	if mine and mine > 0 then log[ME] = { p = mine, at = now } end
	local prices = {}
	for k, e in pairs(log) do
		if type(e) ~= "table" or type(e.p) ~= "number" or now - (tonumber(e.at) or 0) > RANGE_DAYS * 86400 then log[k] = nil
		else prices[#prices + 1] = e.p end
	end
	if #prices >= RANGE_MIN then
		table.sort(prices)
		local n = #prices
		if n % 2 == 1 then return prices[(n + 1) / 2] end
		return (prices[n / 2] + prices[n / 2 + 1]) / 2
	end
	local low = mine and mine > 0 and mine or nil
	for _, r in ipairs(list) do
		if not r.quiet and not r.told and r.state ~= "paused" and (not low or r.price < low) then low = r.price end
	end
	return low
end
NS.usualPrice = function(place) -- (for the tooltip: the usual price at place, from the record only)
	local log = type(WuberHudDB.prices) == "table" and WuberHudDB.prices[place]
	if type(log) ~= "table" then return nil end
	local prices = {}
	for _, e in pairs(log) do if type(e) == "table" and type(e.p) == "number" then prices[#prices + 1] = e.p end end
	if #prices < RANGE_MIN then return nil, #prices end
	table.sort(prices)
	return prices[math.ceil(#prices / 2)], #prices
end
-- (2.17.0, Wuber 3.0.0) A very low fare: under W.MIN_PRICE (1 gold), which only an older Wuber still lets a driver ask. Wuber 3
-- lists such a driver last and never lets their fare set the shared price (DL.Quiet), so neither does the HUD: standing 5.
local function lowFare(key, d)
	local DL = W.DriverList
	if type(DL) == "table" and type(DL.Quiet) == "function" and not d.scout then
		local ok, q = pcall(DL.Quiet, key)
		if ok then return q == true end
	end
	local price = tonumber(d.price) or 0
	return price > 0 and W.MIN_PRICE ~= nil and price < W.MIN_PRICE and d.wuberHour ~= true
end
local function readRivals(place, mine)
	local list, lowest = {}, nil
	if not place then return list, nil end
	local at = {} -- (many drivers name the same place: each name is compared once)
	local t = GetTime()
	for key, d in pairs(NS.drivers()) do
		local dest = d.dest
		if type(dest) == "string" and at[dest] == nil then at[dest] = samePlace(dest, place) end
		if dest and at[dest] and isRival(key, d) then
			local price = tonumber(d.price) or 0
			local quiet = inactiveFor(key, d) -- (minutes since heard, when inactive: listed last, left out of the top price)
			if price > 0 then
				list[#list + 1] = { key = key, name = W.ShowName(d.name or "?", "driver"), price = price, state = d.state, -- (2.27.2: first names again, as before 2.19.2)
					rank = tonumber(d.rank) or moved[key] and moved[key].n, rankOld = tonumber(d.rank) == nil or nil, avg = tonumber(d.avgSummon), told = d.told == true, scout = d.scout, quiet = quiet,
					standing = lowFare(key, d) and 5 or call("VigStanding", W.VigStanding, d) or 4 }
				if d.state ~= "paused" and not quiet and list[#list].standing ~= 5 and (not lowest or price < lowest) then lowest = price end
			end
		end
	end
	-- far above the usual price here: excluded (and the lowest price worked out again without them, nor the quiet)
	local usual = usualPrice(place, list, mine)
	if usual then
		local cap = math.max(usual * RANGE_TIMES, usual + RANGE_ABOVE)
		lowest = nil
		for _, r in ipairs(list) do
			r.odd = r.price > cap or nil
			if r.state ~= "paused" and not r.quiet and not r.odd and r.standing ~= 5 and (not lowest or r.price < lowest) then lowest = r.price end
		end
	end
	table.sort(list, function(a, b)
		local aa, bb = a.quiet ~= nil or a.odd == true or a.standing == 5, b.quiet ~= nil or b.odd == true or b.standing == 5
		if aa ~= bb then return bb end
		if a.price ~= b.price then return a.price < b.price end
		if a.state ~= b.state then return STATE_ORDER[a.state] < STATE_ORDER[b.state] end
		if a.told ~= b.told then return b.told end -- (2.49.0: their own word before what others say of them)
		return a.name < b.name
	end)
	return list, lowest
end

local function myPlace(beacon)
	local place = beacon and (beacon.destShown or beacon.dest) or dr("Dest")
	if type(place) ~= "string" or place == "" or place == "Unknown" or place == "our spot" then return nil end
	return place
end

local function readDemand(m)
	m.asks, m.riders = 0, 0
	if not m.place then return end
	local BZ, B = W.BusyZones, W.Bounty
	for place, n in pairs(BZ and call("HourByPlace", BZ.HourByPlace) or {}) do
		if samePlace(place, m.place) then m.asks = m.asks + n end
	end
	for _, b in ipairs(B and call("Bounty.Demand", NS.bountyDemand) or {}) do
		if samePlace(b.place, m.place) then
			m.riders = m.riders + (b.riders or 0)
			if b.low and (not m.bLow or b.low < m.bLow) then m.bLow = b.low end
			if b.high and (not m.bHigh or b.high > m.bHigh) then m.bHigh = b.high end
		end
	end
end

local function readTraffic(m)
	if not (m.place and W.DriverList) then return end
	for _, e in ipairs(NS.placeSummary()) do
		if e.mine or samePlace(e.place, m.place) then
			m.traffic = e
			if samePlace(e.place, m.place) then return end
		end
	end
end

-- Why no price can be set now, or nil.
local function locked()
	local DR = W.Drive
	if type(DR) ~= "table" or not DR.on or type(DR.SetPrice) ~= "function" then return L["Wuber's driver mode is not running."] end
	if dr("IsCaptain") == false and dr("NetDriver") ~= true then -- (who leads the group sets it for the crew: Wuber takes the settings of the leader)
		local captain = tostring(W.Char().captain or "")
		return L["You're in "] .. (captain ~= "" and W.ShowName(captain, "driver") .. "'s" or L["another driver's"]) .. L[" crew. Lead the group to set the price here, or set it on that character."]
	end
	return nil
end

-- The highest price that still counts as the same fare as `low`, as shareCloseFares and closeTo in Wuber's
-- Net/DriverList.lua have it: `low` goes up to a full step, then at most CLOSE_FARE more and at most half as much again.
local function sharedTop(low)
	local DL = W.DriverList
	local close = type(DL) == "table" and tonumber(DL.CLOSE_FARE) or 0
	if close <= 0 then return low end
	local step = low < 10000 and 1000 or 2500
	local from = math.ceil(low / step) * step
	local top = math.floor(math.min(from + close, from * 1.5) / 100) * 100
	return math.max(low, math.min(top, RIDER_LIMIT))
end

-- The price the button sets: the highest one that would still share if the cheapest came down one more step (10 silver, from
-- 1 gold 25 silver on 25). Up to the top itself the share is the same, but there one small cut nearby ends it, and a lowered
-- price of mine takes 10 minutes to count.
local function sharedSafe(low)
	local step = low < 10000 and 1000 or 2500
	local from = math.ceil(low / step) * step
	local cut = math.max(MIN_PRICE, from - (from <= 10000 and 1000 or 2500))
	return math.max(low, math.min(sharedTop(cut), sharedTop(low)))
end

-- (2.10.3) The button's price in round steps: down to a whole 25 silver (1g, 1g 25s, 75s...), never up, so it never leaves the
-- shared range: any price up to the top shares the same. Not below the cheapest driver's own price (that would undercut them):
-- then a whole 10 silver, then the exact price. /wuhud step exact: the exact price, as before.
local function roundStep(safe, low)
	if WuberHudDB.step == "exact" then return safe end
	for _, step in ipairs({ 2500, 1000 }) do
		local v = math.floor(safe / step) * step
		if v >= low and v >= MIN_PRICE then return v end
	end
	return safe
end

-- With no other driver at my place there is nothing to share: the solo price (WuberHudDB.solo, 3 gold unless /wuhud solo says otherwise).
-- Alone means nobody open or busy listed, also not by hearsay, and nobody heard here SOLO_QUIET s ago who only dropped out of sight; for
-- SOLO_WAIT s on end, because the list starts empty after a login, a /reload or a break. Returns the price, or nil and how long still.
local SOLO, SOLO_WAIT, SOLO_QUIET, aloneAt = 30000, 120, 300, nil
local function soloPrice(m)
	local alone = m.status ~= "OFF" and m.place ~= nil
	for _, d in ipairs(m.rivals) do if d.state ~= "paused" and not d.odd and not d.quiet then alone = false end end
	if alone then
		local gone = missing(m.place)[1]
		if gone and time() - gone.at < SOLO_QUIET then alone = false end
	end
	if not alone then aloneAt = nil return nil end
	aloneAt = aloneAt or GetTime()
	local left = SOLO_WAIT - (GetTime() - aloneAt)
	if left > 0 then return nil, left end
	return tonumber(WuberHudDB.solo) or SOLO
end

-- The shared price at my place and the fare it is worked out from, or nil and why there is none; fourth, the top of the range.
-- By the prices they ask now, though Wuber still ranks a lowered one at the old price for 10 minutes: mine takes as long to count.
-- Only open drivers of my own standing set that fare: WUBER HOUR's drivers and guild rides on the house are asked before any price
-- counts, and (Wuber 3.0.0) a fare under 1 gold is listed last and sets nothing.
local function bestShared(m)
	if not m.place then return nil, L["Wuber doesn't know your place yet."] end
	if dr("WuberHourActive") == true then
		local cap = W.WUBER_HOUR_PRICE or 6700 -- (from 50 silver up, the whole of the hour's prices is one fare)
		if m.price and m.price < cap then return cap, nil, m.price, cap end
		return nil, L["You're at the WUBER HOUR price, which already shares equally."]
	end
	-- (2.5.0) A busy driver counts as if free: Wuber offers riders to open drivers first, but a busy one is free again in minutes,
	-- and a lower price of mine takes 10 minutes to count, so the button plans for them. m.busyLow: the busy driver setting it.
	local own, passed, ahead, busyLow = nil, nil, false, nil
	for _, d in ipairs(m.rivals) do
		if (d.state == "open" or d.state == "busy") and not d.quiet and not d.odd then
			if d.standing == 5 then
				-- a very low fare (Wuber 3.0.0): listed last and sets no fare
			elseif d.standing ~= 4 then
				if d.state == "open" then ahead = true end
			elseif d.told then passed = math.min(passed or d.price, d.price)
			elseif not own or d.price < own or (d.price == own and d.state == "open") then
				own = d.price
				busyLow = d.state == "busy" and d or nil
			end
		end
	end
	m.busyLow = own and busyLow or nil
	local low = own or passed -- (a price passed on by others only when nobody is heard first-hand, as in Wuber)
	if not low then
		return nil, ahead and L["The open drivers here are in WUBER HOUR or give guild rides on the house: they are asked first at any price."]
			or L["No other open driver at your place to share with: price is up to you."]
	end
	return roundStep(sharedSafe(low), low), nil, low, sharedTop(low)
end

-- The other drivers at `place` whose own word my Wuber has: { [key] = d }.
local function rivalsAt(place)
	local out, at = {}, {}
	for key, d in pairs(W.drivers) do
		local dest = d.dest
		if type(dest) == "string" and not d.told then
			if at[dest] == nil then at[dest] = samePlace(dest, place) end
			if at[dest] and isRival(key, d) then out[key] = d end
		end
	end
	return out
end

-- What I am doing now, and the rides that came in since the last look.
local function readMe()
	local m = {}
	local beacon = call("DriverBeacon", W.DriverBeacon)
	m.listed = beacon ~= nil
	m.beacon = beacon -- (2.9.0: the radar reads my queue from it)
	m.status = readStatus(m, beacon)
	m.crew = NS.crewLead()
	if (m.crew and m.crew.key) ~= NS.leadWas then NS.leadWas, earnDirty = m.crew and m.crew.key, true end -- (the crew's figures, or mine again, at once)
	m.place = myPlace(beacon)
	NS.scan(m, beacon and beacon.price or dr("EffectivePrice"), rivalsAt)
	track(m, beacon)
	trackPlaces(m, beacon)
	noteRoster()
	return m, beacon
end

-- Whether this driver's price alone puts mine out of the shared range, so that bookings pass me by: open (a busy or paused one
-- sets no fare), of my own standing, and cheap enough by what they ask now (it counts within 10 minutes, and so does my answer to it). Merely cheaper is no harm.
local function hurts(m, d)
	if d.state ~= "open" or d.told or d.odd or d.quiet or d.standing ~= 4 or not m.price then return false end
	if dr("WuberHourActive") == true then return false end
	return m.price > sharedTop(d.price)
end
-- A busy driver whose price cuts me out as soon as they are free again: amber in the list.
local function soon(m, d)
	if d.state ~= "busy" or d.told or d.odd or d.quiet or d.standing ~= 4 or not m.price then return false end
	if dr("WuberHourActive") == true then return false end
	return m.price > sharedTop(d.price)
end

---------------------------------------------------------------------------
-- (2.29.0) The price ladder: small steps, 25 silver at a time, as Wuber's own + button.
--   Up when riders keep you busy: alone here (everyone else grey, paused or gone), one step every STEP_GAP s while riders still
--   come (free under QUIET_FREE), up to your solo price; with active drivers here, only when you're swamped (free under
--   BUSY_FREE over the last 10 minutes) and none of them is sitting free, and never past the most that still shares their fare.
--   Down one step when it goes quiet after a raise (free over QUIET_FREE for 5 minutes), back to where the climb began.
--   A raise counts at once; a cut only after 10 minutes, so a big jump is the costly mistake. Right-click: not for 30 minutes.
---------------------------------------------------------------------------
;(function()
local STEP, STEP_GAP, DOWN_GAP = 2500, 600, 300
local BUSY_FREE, QUIET_FREE, SNOOZE = 0.4, 0.7, 1800
-- (2.32.0) Styles: one click sets the price steps and the gifts. WuberHudDB.style = the name, or "custom" once anything is changed by hand;
-- WuberHudDB.steps = { solo, soloFree, wait, cheap, busy, busyFree, shards } (the ladder's settings; nil = Balanced).
--   solo: climb when alone (while free under soloFree) · cheap: step up while still the cheapest · busy: step up when free under busyFree
--   and every other driver is busy · wait: seconds between steps · shards: low on Soul Shards (under 20), step up sooner (busy +15 %)
local STYLES = {
	{ id = "generous", name = L["Generous"], blurb = L["Rider-first: always the cheapest, lots of free rides."],
		steps = { solo = false, cheap = false, busy = false }, every = 2 },
	{ id = "chill", name = L["Chill"], blurb = L["Second screen, casual gold: matches the cheapest, climbs slowly when alone."],
		steps = { solo = true, soloFree = 0.7, wait = 900, cheap = false, busy = false }, every = 5 },
	{ id = "balanced", name = L["Balanced"], blurb = L["A bit of everything, and it minds your shards."],
		steps = { solo = true, soloFree = 0.7, wait = 600, cheap = true, busy = true, busyFree = 0.4, shards = true }, every = 5 },
	{ id = "busy", name = L["Busy"], blurb = L["Keep the riders coming: cheapest, up only when swamped."],
		steps = { solo = true, soloFree = 0.3, wait = 600, cheap = false, busy = true, busyFree = 0.25 }, every = 5 },
	{ id = "gold", name = L["Gold"], blurb = L["Gold an hour is all that matters: steps up whenever it can."],
		steps = { solo = true, soloFree = 0.8, wait = 600, cheap = true, busy = true, busyFree = 0.55 }, every = 0 },
}
NS.STYLES = STYLES
local BALANCED = STYLES[3].steps
local function steps() return type(WuberHudDB.steps) == "table" and WuberHudDB.steps or BALANCED end
function NS.styleSet(id)
	for _, st in ipairs(STYLES) do
		if st.id == id then
			local c = {}
			for k, v in pairs(st.steps) do c[k] = v end
			WuberHudDB.steps, WuberHudDB.style = c, id
			local gd = type(WuberHudDB.gifts) == "table" and WuberHudDB.gifts or {}
			if st.every >= 2 and not gd.since then gd.since = time() end
			gd.every = st.every -- (2.43.0: a style leaves riders of the shift as you have them)
			WuberHudDB.gifts = gd
			return st
		end
	end
end
function NS.styleName()
	local id = WuberHudDB.style
	for _, st in ipairs(STYLES) do if st.id == id then return st.name end end
	return id == "custom" and L["Custom"] or nil
end
-- one setting changed by hand: the style becomes Custom (keeping everything else as it was)
function NS.styleTweak(key, value)
	local c = {}
	for k, v in pairs(steps()) do c[k] = v end
	c[key] = value
	WuberHudDB.steps, WuberHudDB.style = c, "custom"
end
function NS.styleSteps() return steps() end
function NS.shardCount() -- (2.51.0: the crew's; one whose count isn't known is no reason to spare them)
	local n, _, unknown = NS.crewShards()
	if n then return unknown and 999 or n end
	local count = (C_Item and C_Item.GetItemCount) or rawget(_G, "GetItemCount")
	if type(count) ~= "function" then return 99 end
	local ok, n = pcall(count, 6265)
	return ok and tonumber(n) or 99
end
local samples, sampledAt = {}, 0
local function stats(win)
	local t, n, free, q = time(), 0, 0, 0
	for i = #samples, 1, -1 do
		local e = samples[i]
		if t - e.t > win then break end
		n = n + 1
		if e.free then free = free + 1 end
		q = q + e.q
	end
	if n == 0 then return 0, 1, 0 end
	return n, free / n, q / n
end
NS.boost = function(m, beacon)
	m.boost = nil
	local db = WuberHudDB
	if type(db) ~= "table" or m.status ~= "OPEN" or not beacon or not m.price then return end
	local t, price = time(), m.price
	if t - sampledAt >= 5 then
		sampledAt = t
		samples[#samples + 1] = { t = t, free = amFree(beacon), q = (tonumber(beacon.queue) or 0) + (tonumber(beacon.ahead) or 0) }
		while samples[1] and t - samples[1].t > 900 do table.remove(samples, 1) end
	end
	-- when my price last changed (kept over a /reload)
	local last = type(db.boostLast) == "table" and db.boostLast or nil
	if not last or last.price ~= price then last = { price = price, at = last and t or t - STEP_GAP } db.boostLast = last end -- (no record yet: as if long ago)
	local since = t - (tonumber(last.at) or t)
	if db.boostFrom and price <= db.boostFrom then db.boostFrom = nil end -- (back where the climb began)
	-- who is really competing: open or summoning, heard lately, of my standing, not way off the usual price
	local lowest, anyFree = nil, false
	for _, d in ipairs(m.rivals or {}) do
		if (d.state == "open" or d.state == "busy") and not d.quiet and not d.odd and not d.told and d.standing == 4 then
			if not lowest or d.price < lowest then lowest = d.price end
			if d.state == "open" then anyFree = true end
		end
	end
	local alone = m.solo == true
	if NS.whatifNote then NS.whatifNote(lowest, alone) end
	local n10, free10, q10 = stats(600)
	local n5, free5, q5 = stats(300)
	local cap = alone and m.best or (lowest and sharedTop(lowest)) or nil
	m.soloCap = alone and m.best or nil
	local snoozed = (tonumber(db.boostSnooze) or 0) > t
	local up = price + STEP
	local st = steps()
	local gap = tonumber(st.wait) or STEP_GAP
	local busyFree = tonumber(st.busyFree) or BUSY_FREE
	if st.shards and NS.shardCount and NS.shardCount() < 20 then busyFree = busyFree + 0.15 m.lowShards = true end -- (few shards: fewer, better-paid rides)
	if cap and up <= cap and up <= RIDER_LIMIT and since >= gap and n10 >= 60 then
		if alone and st.solo and free10 < (tonumber(st.soloFree) or QUIET_FREE) then
			m.boost = { dir = "up", to = up, alone = true, free = free10, queue = q10 }
		elseif not alone and st.busy and lowest and not anyFree and free10 < busyFree and q10 >= 0.5 then
			m.boost = { dir = "up", to = up, free = free10, queue = q10 }
		end
	end
	-- (2.31.2) cheapest with room to spare: one step up still leaves me cheaper than every active driver here, so riders who pick
	-- the cheapest still see me first. Only while riders keep coming (free under QUIET_FREE), and never up to their price.
	if not m.boost and st.cheap and not alone and lowest and up < lowest and up <= RIDER_LIMIT and since >= gap and n10 >= 60 and free10 < QUIET_FREE then
		m.boost = { dir = "up", to = up, gap = lowest, free = free10 }
	end
	local floor = math.max(db.boostFrom or price, MIN_PRICE) -- (back down only as far as where the climb began)
	if not m.boost and price - STEP >= floor and since >= DOWN_GAP and n5 >= 40 and free5 > QUIET_FREE and q5 < 0.2 then
		m.boost = { dir = "down", to = price - STEP, free = free5 }
	end
	if alone and not m.boost then
		m.best = price -- (the solo price is the top of the ladder now, not one jump)
		m.soloNext = st.solo and cap and up <= cap and since < gap and math.ceil((gap - since) / 60) or nil
		m.soloTop = cap and price >= cap or nil
	end
	if m.boost and snoozed then m.boost = nil end
	if m.boost then m.best, m.bestWhy = m.boost.to, nil end
	-- (2.32.0) a style that never raises (Generous): no raise from the button at all, whatever the top price
	if not m.boost and not (st.solo or st.cheap or st.busy) and m.best and m.best > price then m.best, m.styleHold, m.evHold, m.evOk = price, true, nil, nil m.evPick = nil end
end
-- Right-click on the price button: no ladder suggestions for 30 minutes (and again to bring them back)
NS.boostSnooze = function()
	local db = WuberHudDB
	if type(db) ~= "table" then return end
	if (tonumber(db.boostSnooze) or 0) > time() then
		db.boostSnooze = nil
		NS.say(L["Price step suggestions are back on."])
	else
		db.boostSnooze = time() + SNOOZE
		NS.say(L["No price step suggestions for 30 minutes. Right-click the price button again to bring them back."])
	end
end
-- Before a click sets a ladder price: where a climb began, so the way back down stops there
NS.boostClick = function(m)
	local db = WuberHudDB
	if type(db) ~= "table" or not m.boost then return end
	if m.boost.dir == "up" and not db.boostFrom then db.boostFrom = m.price end
end
end)()

local function read()
	local m, beacon = readMe()
	readEarnings()
	noteTurned(m)
	m.share = readShare(m.place)
	m.shareHour = m.share
	if WuberHudDB.shareView == "price" and NS.sc then m.share = shareSincePrice(m.share) end
	m.price = beacon and beacon.price or dr("EffectivePrice")
	m.rivals, m.lowest = readRivals(m.place, m.price)
	local lock = locked()
	m.best, m.bestWhy, m.bestFrom, m.top = bestShared(m)
	local solo, left = soloPrice(m)
	if not m.best and dr("WuberHourActive") ~= true then
		if solo then
			m.best, m.bestWhy, m.solo = solo, nil, true
		elseif left then
			m.bestWhy = L["Nobody else heard here so far. The solo price comes up in "] .. math.ceil(left) .. L[" seconds."]
		end
	end
	if m.crew then lock = (L["%s leads this crew and sets its price."]):format(m.crew.name) end
	if lock then m.best, m.bestWhy, m.solo = nil, lock, nil end
	if NS.judgePrice and m.best and not m.solo and dr("WuberHourActive") ~= true then NS.judgePrice(m) end
	if NS.boost and not lock and dr("WuberHourActive") ~= true then NS.boost(m, beacon) end
	readTraffic(m)
	readDemand(m)
	for _, d in ipairs(m.rivals) do d.hurts, d.soon = hurts(m, d), soon(m, d) end
	-- (2.32.0) undercut but not hurt yet: no "lower" until it shows. Someone cheaper who still shares Summon me with me costs nothing
	-- until my share at this price drops; so the button only suggests coming down when a driver's price cuts me out of the shared
	-- range, or my share since my last price change is under 80 % of fair (with 8 rides here to judge by).
	if m.best and m.price and m.best < m.price and not (m.boost and m.boost.dir == "down") and not m.solo and dr("WuberHourActive") ~= true then
		local hurt, who = false, nil
		for _, d in ipairs(m.rivals) do
			if d.hurts then hurt = true end
			if not who and (d.state == "open" or d.state == "busy") and not d.quiet and not d.odd and d.price < m.price then who = d end
		end
		local sp = NS.sc and m.shareHour and shareSincePrice(m.shareHour)
		if sp and (sp.total or 0) >= 8 and sp.fair and sp.share and sp.share < sp.fair * 0.8 then hurt = true end
		if not hurt then
			m.watchHold = { to = m.best, who = who, share = sp and sp.share, fair = sp and sp.fair, rides = sp and sp.total or 0 }
			m.best, m.evMatch, m.evOk, m.evPick = m.price, nil, nil, nil
		end
	end
	m.places = readPlaces(m)
	m.places.wanted = readWanted(m)
	m.lights = { speedLight(m), freeLight(m), readyLight(m, beacon) }
	if m.crew then NS.crewModel(m) end
	return m
end

---------------------------------------------------------------------------
-- WUBER HOUR
---------------------------------------------------------------------------

-- Text, colour: the time left in it, or until the next one, by the realm's clock.
local function hourText()
	local mins, _, sec = call("RealmClock", W.RealmClock)
	if not mins then return "-", GREY end
	local window = call("WuberHourWindow", W.WuberHourWindow)
	local function left(untilMin)
		local s = ((untilMin - mins) % 1440) * 60 - (sec or 0)
		if s >= 3600 then return duration(s) end
		if not sec then return duration(s) end
		s = math.max(0, s)
		return ("%d:%02d"):format(math.floor(s / 60), s % 60)
	end
	if window == "active" then return L["ON - "] .. left(HOUR_END) .. L[" left"], GREEN end
	return L["in "] .. left(HOUR_START), window == "pre" and AMBER or WHITE
end

---------------------------------------------------------------------------
-- The button
---------------------------------------------------------------------------

local function setPrice(target, old)
	local now = dr("SetPrice", target)
	if not now then return end
	local shown = dr("EffectivePrice") or now
	local text = shown == old and (L["Your price stays at "] .. words(shown) .. ".")
		or (L["Your price is now "] .. words(shown) .. (old and (L[" (was "] .. words(old) .. ").") or "."))
	if shown < now then text = text .. L[" WUBER HOUR caps it; "] .. words(now) .. L[" counts afterwards."] end
	say(text)
end

-- What the price button says: what a click would do. Returns the words and whether a click changes anything worth doing.
--   lower than the top price: "Raise to X · try it" (2.24.0: "· earned more" once measured, or "Set X · earned more here" when the cheapest's price did better);  dearer than it: "Lower to X · get your share";
--   from the button's price up to the most that shares: "You're at the top price"; alone here: the solo price.
local function bestLabel(m, short) -- (short: the narrow glass look)
	if m.crew then return short and L["Leader sets the price"] or (L["%s sets the price"]):format(m.crew.name), false end
	if not m.best then return L["Top price: measuring"], false end
	local p, b = m.price, m.best
	if m.boost then -- (2.29.0: one 25-silver step)
		if m.boost.dir == "up" then return (m.boost.alone and L["Solo"] or m.boost.gap and (short and L["Cheapest"] or L["Still cheapest"]) or L["Busy"]) .. L[" \194\183 try "] .. coins(b), true end
		return L["Quieter \194\183 back to "] .. coins(b), true
	end
	if m.styleHold then return L["At "] .. coins(p) .. " \194\183 " .. (NS.styleName and NS.styleName() or L["your style"]), false end
	if m.watchHold then return short and L["Watching your share"] or (L["At "] .. coins(p) .. L[" \194\183 watching your share"]), false end
	if m.solo and m.soloNext then return L["Solo \194\183 next step in "] .. m.soloNext .. L[" min"], false end
	if m.solo and m.best == p and not m.soloTop then return short and L["Solo \194\183 holding"] or (L["Solo \194\183 holding at "] .. coins(p)), false end
	if m.solo then
		if p == b then return L["At your solo price "] .. coins(b), false end
		return L["Solo price: set "] .. coins(b), true
	end
	if not p then return L["Set to "] .. coins(b), true end
	if m.evHold then -- (2.27.1: a raise not proven by my own figures: none suggested)
		return short and L["Holding your price"] or (L["Stay at "] .. coins(b) .. L[" \194\183 cheapest is listed first"]), false
	end
	if m.evMatch then -- (2.24.0: what each price got me here says the cheapest's price earns more)
		if p == b then return short and L["At the best price"] or (L["At "] .. coins(b) .. L[" \194\183 earns most here"]), false end
		return L["Set "] .. coins(b) .. (short and "" or L[" \194\183 earned more here"]), true
	end
	local e = m.evPick and p == b and m.ev and m.ev[b]
	if e and (e.mine or 0) < 30 then return short and L["Testing this price"] or (L["Testing "] .. coins(b) .. (L[" \194\183 %d rides so far"]):format(math.floor((e.mine or 0) + 0.5))), false end
	if m.evPick and p == b then return short and L["At the best price"] or (L["At "] .. coins(b) .. L[" \194\183 earns most here"]), false end
	if m.evPick == "try" and p < b then return L["Try "] .. coins(b) .. (short and "" or L[" \194\183 may earn more"]), true end
	if p == b then return short and L["At the top price"] or L["You're at the top price"], false end
	if p > b and p <= (m.top or b) then return L["Sharing now \194\183 safe at "] .. coins(b), false end -- (shares until the cheapest cuts a step)
	if p < b then return L["Raise to "] .. coins(b) .. (short and "" or (m.evOk and L[" \194\183 earned more"] or L[" \194\183 try it"])), true end
	return L["Lower to "] .. coins(b) .. (short and "" or L[" \194\183 get your share"]), true
end
NS.bestLabel = bestLabel

-- (both read Wuber again at the click: not the prices of the last redraw)
local function shareBest(_, button)
	if button == "RightButton" then
		if NS.boostSnooze then NS.boostSnooze() end
		refresh()
		return
	end
	local m = read()
	if NS.boostClick then NS.boostClick(m) end
	if m.best then setPrice(m.best, m.price) else say(m.bestWhy) end
	refresh()
end
---------------------------------------------------------------------------
-- The frame
---------------------------------------------------------------------------

local function tooltip(owner)
	local m, tip = model, GameTooltip
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	tip:AddLine(L["Wuber HUD"], 1, 1, 1)
	local function pair(a, b) tip:AddDoubleLine(a, b, 0.7, 0.7, 0.7, 1, 1, 1) end
	if m.crew then tip:AddLine((L["In %s's crew: gold and rides are the whole crew's."]):format(m.crew.name), 0.72, 0.58, 1, true) end
	if m.pauseWhy then tip:AddLine(m.pauseWhy, AMBER[1], AMBER[2], AMBER[3], true) end
	local t, s = earn.today, earn.shift
	if t then pair(L["Today"], coins(t.copper) .. ", " .. t.rides .. L[" rides, "] .. duration((t.open or 0) * 60) .. L[" open"]) end
	if s then pair(m.status == "OFF" and L["Last shift"] or L["This shift"], coins(s.copper) .. ", " .. s.rides .. L[" rides, "] .. duration(s.open) .. L[" open"]) end
	local e = not m.crew and m.traffic
	if e then
		pair(L["Drivers here"], e.open .. L[" open, "] .. e.busy .. L[" busy"] .. (e.mine and not m.crew and L[" (you included)"] or ""))
		if e.lo then pair(L["Other open drivers' prices"], range(e.lo, e.hi)) end
	end
	NS.coverLine(tip)
	if not m.crew then pair(L["Riders who asked you, last hour"], tostring(m.asks or 0)) end
	if m.places.here and m.places.secs >= 300 then pair(L["Rides an hour here, all drivers"], NS.atLeast(m.places.here.rides)) end
	pair(L["Riders with a bounty here"], (m.riders or 0) .. (m.bLow and (", " .. range(m.bLow, m.bHigh)) or ""))
	if dr("WuberHourOptedIn") == true then
		pair(L["WUBER HOUR"], L["joined: price capped at "] .. coins(W.WUBER_HOUR_PRICE or 6700))
	else
		pair(L["WUBER HOUR"], L["not joined today"])
	end
	pair(L["WUBER HOUR time"], (hourText()))
	tip:AddLine(" ")
	tip:AddLine(L["Driver list: verified summons in all, and in green those of the last hour here. Red is an open driver so cheap that your price no longer shares the bookings with theirs. ~ is a price passed on by others. Amber: busy now, but cuts you out of the share once free again. The light left of each name: green open, amber busy, red cutting you out, purple paused, grey inactive or excluded, blue under 1 gold. Hover a light for what it means."], 0.7, 0.7, 0.7, true)
	tip:AddLine(L["Drag to move. /wuhud hides it for now; /wuhud auto, on, off or reset."], 0.7, 0.7, 0.7, true)
	tip:Show()
end

local function percent(v) return math.floor(v * 100 + 0.5) .. "%" end

local function shareTip(owner)
	local s, tip = model.share, GameTooltip
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	if model.crew then NS.crewTip(tip, model) tip:Show() return end
	if s.view == "price" then
		tip:AddLine((L["Your share since you set %s (%s ago)"]):format(coins(s.price), duration(time() - (s.since or time()))), 1, 1, 1)
	else
		tip:AddLine(L["Your share of the rides, last hour you were open"], 1, 1, 1)
	end
	tip:AddLine(s.view == "price" and L["Click: the last hour instead."] or L["Click: only since your last price change."], 0.6, 0.8, 1)
	local function pair(a, b, c) tip:AddDoubleLine(a, b, 0.7, 0.7, 0.7, c and c[1] or 1, c and c[2] or 1, c and c[3] or 1) end
	pair(L["Your rides"], s.mine .. L[" of "] .. s.total .. (s.share and " (" .. percent(s.share) .. ")" or ""))
	if s.fair and #s.list > 1 then pair(L["A fair share"], (L["%.1f rides (%s)"]):format(s.expected, percent(s.fair))) end
	pair(L["You were open"], duration(s.secs))
	if #s.list > 1 then
		tip:AddLine(" ")
		tip:AddLine(L["Busiest here while you were open"], 1, 1, 1)
		local shownMe = false
		for i, d in ipairs(s.list) do
			if i <= 10 or (d.me and not shownMe) then
				shownMe = shownMe or d.me
				local name = d.me and L["You"] or (d.name and W.ShowName(d.name, "driver") or "?")
				tip:AddDoubleLine(i .. ". " .. name, d.on .. (d.on == 1 and L[" ride in "] or L[" rides in "]) .. duration(d.s),
					d.me and GREEN[1] or 0.7, d.me and GREEN[2] or 0.7, d.me and GREEN[3] or 0.7, 1, 1, 1)
			end
		end
	end
	NS.coverLine(tip)
	tip:AddLine(" ")
	tip:AddLine(L["Counts app rides that both sides' Wuber confirmed, one per rider a day, for you and for them alike. Rides from plain whispers are in nobody's count, and a few drivers send none. Theirs can arrive 5 minutes late or more, and those of a driver Wuber lost sight of are added when they are back."], 0.7, 0.7, 0.7, true)
	tip:Show()
end

local function gold(copper) return coins(math.floor(copper / 10000 + 0.5) * 10000) end

local function placesTip(owner)
	if NS.placesCard(owner) then return end
	NS.placesText(owner)
end
function NS.placesText(owner) -- (2.45.2: all of it in words, for the plain look and while Shift is held)
	local p, tip = model.places, GameTooltip
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	tip:AddLine(L["What one driver would make, by place"], 1, 1, 1)
	if model.crew then tip:AddLine(NS.placesAway(model), 0.7, 0.7, 0.7, true) tip:Show() return end
	NS.coverLine(tip)
	local w = p.wanted
	if w then
		tip:AddLine((L["Wanted: %s. %d %s offering %s%s, and no driver anywhere in that zone."]):format(tostring(W.PlaceLabel(w.place)),
			w.riders, w.riders == 1 and L["rider is"] or L["riders are"], coins(w.low or 0), (w.high and w.low and w.high > w.low) and (L[" to "] .. coins(w.high)) or ""),
			AMBER[1], AMBER[2], AMBER[3], true)
	end
	if p.secs < PLACE_SECS then
		tip:AddLine(L["Watched for "] .. duration(p.secs) .. L[" of the 15 minutes this needs."], AMBER[1], AMBER[2], AMBER[3], true)
	end
	local n = 0
	for _, row in ipairs(p.list) do
		if (n < 10 and row.seen >= 1) or row.here then
			n = n + 1
			local few = row.seen < PLACE_RIDES or row.few
			local c = row.here and GREEN or few and GREY or WHITE
			local why = row.few and L[" (too few drivers to say)"] or row.seen < PLACE_RIDES and L[" (few rides)"] or ""
			tip:AddDoubleLine(tostring(W.PlaceLabel(row.place)) .. (row.here and L[" (here)"] or "") .. why, row.few and "?" or ("~" .. gold(row.each) .. "/h"), c[1], c[2], c[3], c[1], c[2], c[3])
			tip:AddLine((L["   %s rides/h, %.1f drivers%s"]):format(NS.atLeast(row.rides), row.drivers, row.price and (L[", about "] .. coins(math.floor(row.price / 100 + 0.5) * 100)) or ""), 0.6, 0.6, 0.6)
		end
	end
	if n == 0 then tip:AddLine(L["No rides seen anywhere yet."], 0.7, 0.7, 0.7) end
	tip:AddLine(L["All rides seen there in the last hour you were open, at their drivers' prices, shared by the drivers there and you as one more. A place needs 3 different drivers heard before it gets a figure. An estimate: a place far off is heard less well, so it may be better than it looks. Leave some gold for the time it takes to move."], 0.7, 0.7, 0.7, true)
	tip:Show()
end

-- (2.45.2) Elsewhere as a card: the answer first, then the best places with a bar each (mine in violet, green where it beats mine), and
-- the ones there's too little to say about in one line. Shift shows the full figures (placesText), and so does the plain look. It
-- watches its owner's hover itself, so nothing else needs to hide it.
;(function()
local WIDE, PAD_, ROW_, BEST, UNSURE = 320, 14, 46, 5, 5
local VIO, LINE_, SOFT = { 0.72, 0.5, 1 }, { 0.34, 0.76, 0.44 }, { 0.67, 0.64, 0.75 }
local frame, owner_, wait = nil, nil, 0
local function fs(size, justify, weight, colour)
	local t = NS.theme().Text(frame, size, "white", justify, weight)
	t:SetWordWrap(false)
	if colour then t:SetTextColor(colour[1], colour[2], colour[3]) end
	return t
end
local function flat(layer, h, c, a)
	local t = frame:CreateTexture(nil, layer)
	t:SetTexture("Interface\\Buttons\\WHITE8X8")
	t:SetHeight(h)
	t:SetVertexColor(c[1], c[2], c[3], a or 1)
	return t
end
local function label(row) return tostring(W.PlaceLabel(row.place)) end

local draw
local function build()
	frame = CreateFrame("Frame", "WuberHudPlaces", hud)
	frame:SetFrameStrata("TOOLTIP")
	frame:SetClampedToScreen(true)
	frame:EnableMouse(false)
	frame:SetWidth(WIDE)
	NS.nine(frame, "tb_shadow", 30, "BACKGROUND", -8, { 0, 0, 0, 0.7 }, -10)
	NS.nine(frame, "tb_round", 14, "BACKGROUND", -7, { 0.36, 0.3, 0.56 })
	NS.nine(frame, "tb_round", 13, "BACKGROUND", -6, { 0.075, 0.065, 0.12 }, 1)
	frame.title = fs("sub", "LEFT", "bold")
	frame.title:SetPoint("TOPLEFT", PAD_, -12)
	frame.title:SetText(L["Elsewhere"])
	frame.unit = fs("caption", "RIGHT", "medium", SOFT)
	frame.unit:SetPoint("TOPRIGHT", -PAD_, -14)
	frame.unit:SetText(L["gold an hour, for one driver"])
	frame.head = fs("caption", "LEFT", "bold")
	frame.head:SetPoint("TOPLEFT", PAD_, -34)
	frame.head:SetWidth(WIDE - PAD_ * 2)
	frame.rows = {}
	for i = 1, BEST do
		local r, y = {}, -58 - (i - 1) * ROW_
		r.name = fs("caption", "LEFT", "bold")
		r.name:SetPoint("TOPLEFT", PAD_, y)
		r.name:SetWidth(210)
		r.each = fs("caption", "RIGHT", "bold", { 1, 0.82, 0.35 })
		r.each:SetPoint("TOPRIGHT", -PAD_, y)
		r.track = flat("BORDER", 5, { 1, 1, 1 }, 0.08)
		r.track:SetPoint("TOPLEFT", PAD_, y - 15)
		r.track:SetWidth(WIDE - PAD_ * 2)
		r.bar = flat("ARTWORK", 5, LINE_)
		r.bar:SetPoint("LEFT", r.track, "LEFT")
		r.sub = fs("caption", "LEFT", "medium", SOFT)
		r.sub:SetPoint("TOPLEFT", PAD_, y - 23)
		r.sub:SetWidth(200)
		r.drivers = fs("caption", "RIGHT", "medium", SOFT)
		r.drivers:SetPoint("TOPRIGHT", -PAD_, y - 23)
		frame.rows[i] = r
	end
	frame.line = flat("BORDER", 1, { 1, 1, 1 }, 0.1)
	frame.unsure = fs("caption", "LEFT", "medium", SOFT)
	frame.unsure:SetWordWrap(true)
	frame.unsure:SetWidth(WIDE - PAD_ * 2)
	frame.cover = fs("caption", "LEFT", "medium", AMBER)
	frame.cover:SetWordWrap(true)
	frame.cover:SetWidth(WIDE - PAD_ * 2)
	frame.foot = fs("caption", "LEFT", "medium", { 0.48, 0.45, 0.57 })
	frame.foot:SetText(L["An estimate from the last hour. Hold Shift for more."])
	frame:SetScript("OnUpdate", function(_, dt)
		if not (owner_ and owner_:IsVisible() and owner_:IsMouseOver()) then
			owner_ = nil
			frame:Hide()
			return
		end
		if IsShiftKeyDown and IsShiftKeyDown() then
			frame:SetAlpha(0)
			if not GameTooltip:IsOwned(owner_) then NS.placesText(owner_) end
			return
		end
		if GameTooltip:IsOwned(owner_) then GameTooltip:Hide() end
		frame:SetAlpha(1)
		wait = wait - dt
		if wait <= 0 then wait = 1 draw() end
	end)
	frame:Hide()
end

function draw()
	local p = model and model.places
	if not p then return end
	-- the places with enough to go on, best first, mine always among them
	local list, unsure = {}, {}
	for _, row in ipairs(p.list) do
		if row.here or (row.seen >= PLACE_RIDES and not row.few) then list[#list + 1] = row
		elseif row.seen >= 1 then unsure[#unsure + 1] = row end
	end
	while #list > BEST do
		local cut = #list
		if list[cut].here then cut = cut - 1 end
		table.remove(list, cut)
	end
	-- the answer
	local b, w, here = p.better, p.wanted, p.here
	if p.secs < PLACE_SECS then
		NS.put(frame.head, (L["Still measuring: %s of the 15 minutes it needs"]):format(duration(p.secs)), AMBER)
	elseif b then
		NS.put(frame.head, (L["%s: about %s more than here"]):format(label(b), gold(b.each - here.each)), GREEN)
	elseif w then
		NS.put(frame.head, (L["%s: %d waiting, and no driver there"]):format(tostring(W.PlaceLabel(w.place)), w.riders), AMBER)
	else
		NS.put(frame.head, L["Nowhere clearly better than here"], WHITE)
	end
	local most = 1
	for _, row in ipairs(list) do most = math.max(most, row.each or 0) end
	for i, r in ipairs(frame.rows) do
		local row = list[i]
		for _, x in pairs(r) do x:SetShown(row ~= nil) end
		if row then
			local c = row.here and VIO or here and row.each > here.each and LINE_ or { 0.5, 0.48, 0.6 }
			NS.put(r.name, label(row) .. (row.here and L[", you're here"] or ""), row.here and VIO or WHITE)
			r.each:SetText("~" .. gold(row.each))
			r.bar:SetWidth(math.max(2, (WIDE - PAD_ * 2) * (row.each or 0) / most))
			r.bar:SetVertexColor(c[1], c[2], c[3], 1)
			local rides, n = NS.atLeast(row.rides), math.max(1, math.floor(row.drivers + 0.5))
			r.sub:SetText((L["%s rides an hour%s"]):format(rides, row.price and (L[", about "] .. coins(math.floor(row.price / 2500 + 0.5) * 2500)) or ""))
			r.drivers:SetText(("%d driver%s"):format(n, n == 1 and "" or "s"))
		end
	end
	local y = -58 - #list * ROW_
	if #list == 0 then y = -56 end
	frame.line:ClearAllPoints()
	frame.line:SetPoint("TOPLEFT", PAD_, y)
	frame.line:SetWidth(WIDE - PAD_ * 2)
	y = y - 9
	frame.unsure:SetShown(#unsure > 0 or #list == 0)
	if #unsure > 0 or #list == 0 then
		local names = {}
		for i = 1, math.min(UNSURE, #unsure) do names[i] = label(unsure[i]) end
		frame.unsure:SetText(#unsure == 0 and L["No rides seen anywhere yet."] or (L["Too early to say: "] .. table.concat(names, ", ") .. (#unsure > UNSURE and (" +" .. (#unsure - UNSURE) .. L[" more"]) or "")))
		frame.unsure:ClearAllPoints()
		frame.unsure:SetPoint("TOPLEFT", PAD_, y)
		y = y - (frame.unsure:GetStringHeight() or 12) - 6
	end
	local cover, tint = NS.coverage()
	frame.cover:SetShown(cover ~= nil)
	if cover then
		NS.put(frame.cover, cover, tint)
		frame.cover:ClearAllPoints()
		frame.cover:SetPoint("TOPLEFT", PAD_, y)
		y = y - (frame.cover:GetStringHeight() or 24) - 6
	end
	frame.foot:ClearAllPoints()
	frame.foot:SetPoint("TOPLEFT", PAD_, y)
	frame:SetHeight(-y + 12 + 12)
end

-- True when the card shows; false where the text has to do (no design parts, or the plain look)
function NS.placesCard(owner)
	if model and model.crew then return false end -- (nothing to show here: the words say where)
	if not (NS.theme and NS.theme() and NS.nine and NS.look and NS.look() ~= "plain") then return false end
	if not frame then build() end
	if owner_ ~= owner or not frame:IsShown() then
		owner_, wait = owner, 1
		GameTooltip:Hide()
		frame:ClearAllPoints()
		frame:SetPoint("LEFT", owner, "RIGHT", 14, 0)
		frame:SetAlpha(1)
		draw()
		frame:Show()
	end
	return true
end
end)()

local LIGHT_NAMES = { L["SPEED"], L["AVAILABLE"], L["READY"] } -- (2.33.2: was FREE, now that free means a gifted ride)
local function lightTip(owner)
	local i, tip = owner.index, GameTooltip
	local l, s = model.lights[i], model.share
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	tip:AddLine(i == 2 and model.crew and L["YOU TOOK"] or LIGHT_NAMES[i], 1, 1, 1)
	local function pair(a, b) tip:AddDoubleLine(a, b, 0.7, 0.7, 0.7, 1, 1, 1) end
	tip:AddLine(l.why, l.colour[1], l.colour[2], l.colour[3], true)
	if i == 1 then
		if l.total then
			pair(L["Your usual time, request to arrival"], l.total .. "s")
			pair(L["Invite, joining and your cast starting"], math.max(0, l.total - l.cast) .. "s")
			pair(L["Cast to arrival"], l.cast .. "s")
		end
		if l.others then pair(L["The others here, request to arrival"], l.others .. "s") end
		tip:AddLine(L["From your last 20 paid summons with nobody else in line. The light shows WAIT when a rider is in your group and you have not started casting: that part is yours."], 0.7, 0.7, 0.7, true)
	elseif i == 2 and model.crew then
		tip:AddLine(" ")
		NS.crewTip(tip, model)
	elseif i == 2 then
		pair(L["Listed, last hour you were open"], duration(s.watched))
		pair(L["Of that, available (nobody ahead or waiting)"], duration(s.free))
		tip:AddLine(L["Available drivers are offered to riders first. From 70% green, under 50% red."], 0.7, 0.7, 0.7, true)
	else
		if not model.crew then pair(L["Requests turned away, last hour"], tostring(s.turned)) end
		local shards, who = NS.crewShards()
		if shards and #who > 1 then
			pair(L["Soul shards, everyone who can summon"], tostring(shards))
			for _, e in ipairs(who) do pair("   " .. e.name, e.n and tostring(e.n) or L["not known"]) end
		elseif shards then pair(L["Soul shards in your bags"], tostring(shards)) end
	end
	tip:Show()
end

local function bestTip(owner)
	local m, tip = model, GameTooltip
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	if m.boost then -- (2.29.0)
		local b = m.boost
		tip:AddLine((NS.styleName and NS.styleName() and (NS.styleName() .. ": ") or "") .. (b.dir == "up" and L["one step up"] or L["one step down"]), 1, 1, 1)
		tip:AddDoubleLine(L["Your new price"], coins(b.to), 0.7, 0.7, 0.7, 1, 1, 1)
		if b.dir == "up" then
			tip:AddLine(b.alone and L["Nobody else is driving here and riders keep coming."]
				or b.gap and (L["You're the cheapest open driver here, and at %s you still would be (the next cheapest asks %s). Riders who pick the cheapest still see you first."]):format(coins(b.to), coins(b.gap))
				or (L["You're busy (available %d%% of the last 10 minutes) and the other drivers here are busy too."]):format(math.floor(b.free * 100 + 0.5)), 0.7, 0.7, 0.7, true)
			tip:AddLine(L["A raise counts at once, but coming back down takes 10 minutes to count. So: 25 silver at a time, then it waits 10 minutes before the next step."], AMBER[1], AMBER[2], AMBER[3], true)
		else
			tip:AddLine((L["It's gone quiet since your raise (available %d%% of the last 5 minutes)."]):format(math.floor(b.free * 100 + 0.5)), 0.7, 0.7, 0.7, true)
			tip:AddLine(L["A lower price takes 10 minutes to count in Wuber's order."], AMBER[1], AMBER[2], AMBER[3], true)
		end
		tip:AddLine(L["Happy with the traffic? Just ignore it. Right-click: no step suggestions for 30 minutes."], 0.5, 0.5, 0.5, true)
		tip:Show()
		return
	end
	if m.watchHold then -- (2.32.0)
		local w = m.watchHold
		tip:AddLine(L["Watching your share"], 1, 1, 1)
		tip:AddLine((w.who and (w.who.name .. L[" is cheaper at "] .. coins(w.who.price)) or L["A driver here is cheaper"]) .. L[", but at "] .. coins(m.price)
			.. L[" you still share the rides Summon me hands out. The button suggests "] .. coins(w.to) .. L[" only once your share at this price drops under 80% of fair."], 0.7, 0.7, 0.7, true)
		if w.share and w.fair then
			tip:AddDoubleLine(L["Your share since your price changed"], (L["%d%% (fair %d%%)"]):format(math.floor(w.share * 100 + 0.5), math.floor(w.fair * 100 + 0.5)), 0.7, 0.7, 0.7, 1, 1, 1)
		end
		if (w.rides or 0) < 8 then tip:AddLine((L["%d of 8 rides here to judge by so far."]):format(w.rides or 0), 0.5, 0.5, 0.5, true) end
		tip:Show()
		return
	end
	tip:AddLine(m.solo and L["Solo price"] or L["Top price"], 1, 1, 1)
	if m.solo and m.soloNext then
		tip:AddLine((L["Nobody else is driving here. Next 25 silver step in %d min, if riders keep coming (up to your solo price %s)."]):format(m.soloNext, coins(m.soloCap or 0)), 0.7, 0.7, 0.7, true)
		tip:Show()
		return
	end
	if m.solo and m.best == m.price and not m.soloTop then
		tip:AddLine(L["Nobody else is driving here, but riders aren't keeping you busy, so the price holds. /wuhud solo 3g sets the top of the steps."], 0.7, 0.7, 0.7, true)
		tip:Show()
		return
	end
	if m.solo then
		tip:AddDoubleLine(L["Your new price"], coins(m.best), 0.7, 0.7, 0.7, 1, 1, 1)
		tip:AddLine(L["No other driver is open here. When one comes, this button goes back to the top price: lower yours soon then, as a lower price counts only after 10 minutes. /wuhud solo 3g sets this price."], 0.7, 0.7, 0.7, true)
	elseif m.best then
		if NS.priceTip then NS.priceTip(m, tip) end
		if m.evHold then
			tip:AddLine(L["A dearer price would still share the bookings Wuber hands out itself, but riders who pick from the lists or search see the cheapest first, and where a dearer price was tried it lost the rides. So the button only suggests going up once your own figures show it earned more here."], AMBER[1], AMBER[2], AMBER[3], true)
			tip:AddLine(" ")
		end
		tip:AddDoubleLine(L["Worked out from"], coins(m.bestFrom), 0.7, 0.7, 0.7, 1, 1, 1)
		tip:AddDoubleLine(L["Your new price"], coins(m.best), 0.7, 0.7, 0.7, 1, 1, 1)
		tip:AddDoubleLine(L["The most that shares now"], coins(m.top), 0.7, 0.7, 0.7, 1, 1, 1)
		if m.price and m.price > m.best and m.price <= m.top then
			tip:AddLine((L["You share now at %s, but if the cheapest driver cuts one step, only %s still shares. The button sets that safe price."]):format(coins(m.price), coins(m.best)), AMBER[1], AMBER[2], AMBER[3], true)
		end
		local usual, n = NS.usualPrice(m.place)
		if usual then tip:AddDoubleLine(L["Usual price here (7 days, "] .. n .. L[" drivers)"], coins(usual), 0.7, 0.7, 0.7, 1, 1, 1) end
		if m.busyLow then
			tip:AddLine((L["%s (%s) is busy now and sets this price: when free again in a few minutes, they are the cheapest here. Your lower price takes 10 minutes to count, so this plans ahead."]):format(m.busyLow.name, coins(m.busyLow.price)), AMBER[1], AMBER[2], AMBER[3], true)
		end
		if m.price and m.price > m.top then tip:AddLine(L["You're too dear to share now. A lower price counts after 10 minutes."], RED[1], RED[2], RED[3], true) end
		tip:AddLine(L["The most you can ask and still share the rides Wuber hands out here. Click to set your price to it."], 1, 1, 1, true)
		tip:AddLine(L["An equal share when a rider books the place, while you're open with nobody waiting, with room for the cheapest to drop one more step. Riders who pick by hand or on the map see the cheapest first."], 0.7, 0.7, 0.7, true)
		tip:AddLine(L["But Summon me names your own price to the rider, and the driver lists and searches show the cheapest first, so a dearer price can still lose riders. The HUD measures what each price really gets you here and goes by that once it knows."], 0.7, 0.7, 0.7, true)
	else
		tip:AddLine(m.bestWhy, AMBER[1], AMBER[2], AMBER[3], true)
	end
	tip:Show()
end

local function text(parent, justify, font)
	local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end
local function put(fs, value, colour)
	fs:SetText(value)
	if colour then fs:SetTextColor(colour[1], colour[2], colour[3]) end
end

local function savePosition()
	local left, top = hud:GetLeft(), hud:GetTop()
	if left and top then WuberHudDB.x, WuberHudDB.y = left, top end
end
local function place()
	hud:ClearAllPoints()
	if type(WuberHudDB.x) == "number" and type(WuberHudDB.y) == "number" then
		hud:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", WuberHudDB.x, WuberHudDB.y) -- (by its top: a longer list grows down)
	else
		hud:SetPoint("TOPRIGHT", UIParent, "RIGHT", -260, 160)
	end
end

-- The size: WuberHudDB.scale (nil is 1), 0.7 to 2.0 in steps of 5%. The log beside it grows with it. Its top-left corner stays
-- where it is on screen (the saved place is in the HUD's own units, so it is worked out again).
local SCALE_MIN, SCALE_MAX = 0.7, 2
local function setScale(v)
	v = math.max(SCALE_MIN, math.min(SCALE_MAX, math.floor((tonumber(v) or 1) * 20 + 0.5) / 20))
	local old = hud:GetScale()
	if type(WuberHudDB.x) ~= "number" then savePosition() end
	local x, y = WuberHudDB.x, WuberHudDB.y
	hud:SetScale(v)
	WuberHudDB.scale = v ~= 1 and v or nil
	if type(x) == "number" and type(y) == "number" then WuberHudDB.x, WuberHudDB.y = x * old / v, y * old / v end
	place()
	NS.placeLog(hud)
	return v
end
NS.setScale = setScale

---------------------------------------------------------------------------
-- The looks: "dash" (cards and a gauge, as Wuber's own screens), "glass" (a small see-through one) and "plain" (build, below)
---------------------------------------------------------------------------
-- Fonts, shapes and colours are Wuber's (W.Theme), so they follow the theme picked there. When that is missing or fails, the plain
-- look stays. WuberHudDB.look: nil is "dash". Each look is made the first time it is shown.
do

local T, drag = W.Theme, nil
for _, name in ipairs({ "Text", "Rounded", "PillFill", "RGB", "SetFont", "Circle" }) do
	if type(T) ~= "table" or type(T[name]) ~= "function" then T = nil break end
end

local PAD, GAP = 10, 6
local PALE, NIGHT, VIOLET = { 0.85, 0.85, 0.93 }, { 0.03, 0.03, 0.08 }, { 0.66, 0.45, 0.96 }
local TOKEN = { [WHITE] = "white", [GREY] = "muted", [RED] = "red" }
local STATUS = { OPEN = GREEN, PAUSED = AMBER, OFF = GREY }
local STATUS_WORD = { OPEN = L["Open"], PAUSED = L["Paused"], OFF = L["Closed"] }
local looks = {}

function NS.theme() return T end
function NS.look()
	if not T then return "plain" end
	local v = WuberHudDB.look
	return (v == "glass" or v == "plain") and v or "dash"
end

local function light() return type(T.IsLight) == "function" and T.IsLight() == true end
-- A colour of the HUD's or a name of Wuber's -> r, g, b. fixed: on the dark glass, whatever the theme.
local function rgb(c, fixed)
	if fixed then
		if c == "accent" then
			if light() then return VIOLET[1], VIOLET[2], VIOLET[3] end
			return T.RGB("accent")
		end
		return c[1], c[2], c[3]
	end
	c = TOKEN[c] or c
	if type(c) == "string" then return T.RGB(c) end
	local k = light() and 0.5 or 1
	return c[1] * k, c[2] * k, c[3] * k
end
local function ink(fs, value, c, fixed)
	fs:SetText(value)
	fs:SetTextColor(rgb(c, fixed))
end
-- (2.50.1) A place name and what follows it, in `room`: a name too long is cut short, never the gold behind it (a coin cut off shows as "|").
function NS.wide(fs) return tonumber(fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth()) or 0 end
function NS.fit(fs, before, name, after, room)
	fs:SetText(before .. name .. after)
	local cut = name
	while NS.wide(fs) > room and #cut > 3 do
		cut = cut:gsub("[^\128-\191][\128-\191]*$", "") -- (a whole letter, accents too)
		fs:SetText(before .. cut:gsub("%s+$", "") .. "..." .. after)
	end
end
-- (2.57.1) The first of these wordings that fits in `room`, the last if none does: a line is said shorter, never cut off.
function NS.fitFirst(fs, room, ...)
	for i = 1, select("#", ...) do
		fs:SetText((select(i, ...)))
		if NS.wide(fs) <= room then return end
	end
end
local function sentence(s) return s:sub(1, 1) .. s:sub(2):lower() end

-- Gold, as a bare number ("gold an hour" stands under it): whole from 10 up, else to a tenth. (No coin: the game draws one far too big
-- beside large letters.)
local function bigRate(copper)
	if not copper then return "-" end
	local g = copper / 10000
	return g >= 9.95 and tostring(math.floor(g + 0.5)) or ("%.1f"):format(g)
end

local function hover(part, tip)
	part:EnableMouse(true)
	part.hudTip = tip
	part:SetScript("OnEnter", tip)
	part:SetScript("OnLeave", function() GameTooltip:Hide() end)
end
local function label(parent, size, colour, justify, weight, point, x, y, width)
	local fs = T.Text(parent, size, colour, justify, weight)
	fs:SetPoint(point, x, y)
	if width then fs:SetWidth(width) end
	return fs
end
local function card(parent, x, y, w, h, tip)
	local c = CreateFrame("Frame", nil, parent)
	c:SetSize(w, h)
	c:SetPoint("TOPLEFT", x, -y)
	c.fill = T.Rounded(c, "card", nil, "BACKGROUND", 0)
	if tip then
		hover(c, tip)
		drag(c)
	end
	return c
end
local function pill(parent, w, h, words_, onClick, tip)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, h)
	b.fill = T.PillFill(b, "raised", h, "BACKGROUND", 0)
	local over = T.PillFill(b, "white", h, "HIGHLIGHT", 0)
	over:SetColor("white", 0.14)
	b.label = T.Text(b, "caption", "white", "CENTER", "medium")
	b.label:SetPoint("CENTER", 0, 0)
	b.label:SetWidth(w - 6)
	b.label:SetText(words_)
	b:SetScript("OnClick", onClick)
	if tip then hover(b, tip) end
	return b
end

local function setLook(v)
	if v ~= "dash" and WuberHudDB.tablet and NS.setTablet then NS.setTablet(false) end
	WuberHudDB.look = v
	GameTooltip:Hide()
	refresh()
	NS.placeLog(hud)
end
function NS.setLook(v)
	if not T and v ~= "plain" then return say(L["Wuber's design parts aren't there, so only the plain look works."]) end
	setLook(v)
	say(v == "dash" and L["The dashboard look."] or v == "glass" and L["The small windscreen look."] or L["The plain look."])
end
local function switchTip(owner)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:ClearLines()
	GameTooltip:AddLine(NS.look() == "dash" and L["To the small see-through look"] or L["To the full dashboard"], 1, 1, 1)
	GameTooltip:AddLine(L["/wuhud look plain gives the old one."], 0.7, 0.7, 0.7, true)
	GameTooltip:Show()
end

---------------------------------------------------------------------------
-- The gauge: ticks on three quarters of a circle, from nothing (bottom left) to every ride (bottom right)
---------------------------------------------------------------------------

local TICKS = 45
local function angle(part) return math.rad(225 - 270 * part) end
-- One stroke from radius a to b; where the game has no lines, a dot in between.
local function stroke(parent, thick, sub)
	local s = {}
	if type(parent.CreateLine) == "function" then
		s.line = parent:CreateLine(nil, "ARTWORK", nil, sub)
		s.line:SetThickness(thick)
	else
		s.dot = T.Circle(parent, thick + 1, "white", "ARTWORK", sub)
	end
	function s.at(x, y, part, a, b)
		local c, n = math.cos(angle(part)), math.sin(angle(part))
		if s.line then
			s.line:SetStartPoint("TOPLEFT", parent, x + c * a, y + n * a)
			s.line:SetEndPoint("TOPLEFT", parent, x + c * b, y + n * b)
		else
			s.dot:ClearAllPoints()
			s.dot:SetPoint("CENTER", parent, "TOPLEFT", x + c * (a + b) / 2, y + n * (a + b) / 2)
		end
	end
	function s.colour(r, g, b, a)
		if s.line then s.line:SetColorTexture(r, g, b, a or 1) else s.dot:SetVertexColor(r, g, b, a or 1) end
	end
	function s.shown(on) (s.line or s.dot):SetShown(on) end
	return s
end
local function gauge(parent, x, y, inner, outer)
	local g = { ticks = {} }
	for i = 1, TICKS do
		g.ticks[i] = stroke(parent, 2.5, 0)
		g.ticks[i].at(x, y, (i - 0.5) / TICKS, inner, outer)
	end
	g.mark = stroke(parent, 3, 2)
	function g.set(part, fair, colour)
		local r, gr, b = rgb(colour)
		local lr, lg, lb = T.RGB("line")
		for i, t in ipairs(g.ticks) do
			if part and (i - 0.5) / TICKS <= part then t.colour(r, gr, b) else t.colour(lr, lg, lb) end
		end
		g.mark.shown(fair ~= nil)
		if fair then
			g.mark.at(x, y, fair, inner - 4, outer + 4)
			g.mark.colour(T.RGB("white"))
		end
	end
	return g
end

---------------------------------------------------------------------------
-- The chart: rides of the last hour here, in blocks of five minutes
---------------------------------------------------------------------------

local BARS = WINDOW / BLOCK
-- { { mine, all } ... }, the oldest first.
local function byBlock(place)
	local out, now = {}, math.floor(time() / BLOCK)
	local blocks = place and shareDB(place).blocks or {}
	for i = 1, BARS do
		local mine, all = 0, 0
		for key, row in pairs(blocks[now - BARS + i] or {}) do
			all = all + row.all
			if key == ME then mine = row.all end
		end
		out[i] = { mine, all }
	end
	return out
end
local function chartTip(owner)
	local m, tip = model, GameTooltip
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	if model.crew then
		tip:AddLine(L["The crew's paid rides, last hour"], 1, 1, 1)
		local a, b = 0, 0
		for _, v in ipairs(model.crew.shift.bars or {}) do a, b = a + v[1], b + v[2] end
		tip:AddDoubleLine(L["Paid to you"], tostring(a), 0.7, 0.7, 0.7, 1, 1, 1)
		tip:AddDoubleLine(L["The whole crew"], tostring(b), 0.7, 0.7, 0.7, 1, 1, 1)
		tip:AddLine(L["Each bar is 5 minutes."], 0.7, 0.7, 0.7, true)
		tip:Show()
		return
	end
	tip:AddLine(L["Rides here, last hour"], 1, 1, 1)
	local mine, all = 0, 0
	for _, v in ipairs(byBlock(m.place)) do mine, all = mine + v[1], all + v[2] end
	tip:AddDoubleLine(L["Yours"], tostring(math.floor(mine + 0.5)), 0.7, 0.7, 0.7, 1, 1, 1)
	tip:AddDoubleLine(L["Everybody's"], tostring(math.floor(all + 0.5)), 0.7, 0.7, 0.7, 1, 1, 1)
	tip:AddLine(L["Each bar is 5 minutes. The others' rides arrive about 5 minutes late, so the last bars still grow. Nothing is counted while you're closed."], 0.7, 0.7, 0.7, true)
	tip:Show()
end

---------------------------------------------------------------------------
-- "dash"
---------------------------------------------------------------------------

local WIDE = 280
local ROW = 16
local BAR_H = 32

local function buildDash(root)
	local f = CreateFrame("Frame", nil, root)
	f:SetAllPoints(root)
	f.edge = T.Rounded(f, "accent", nil, "BACKGROUND", -8, 1)
	f.fill = T.Rounded(f, "nightTop", nil, "BACKGROUND", -7)
	local w = WIDE - PAD * 2

	local s = CreateFrame("Frame", nil, f)
	f.state = s
	s:SetSize(110, 20)
	s:SetPoint("TOPLEFT", PAD, -PAD)
	s.fill = T.PillFill(s, "card", 20, "BACKGROUND", 0)
	s.label = T.Text(s, "caption", "white", "CENTER", "bold")
	s.label:SetPoint("CENTER", 0, 0)
	s.label:SetWidth(104)
	f.view = pill(f, 44, 20, L["Small"], function() setLook("glass") end, switchTip)
	f.view:SetPoint("TOPRIGHT", -PAD, -PAD)
	f.log = pill(f, 34, 20, L["Log"], function() NS.toggleLog() end)
	f.log:SetPoint("TOPRIGHT", -(PAD + 48), -PAD)
	f.radarBtn = pill(f, 44, 20, L["Map"], function() if NS.toggleRadar then NS.toggleRadar() end end)
	f.radarBtn:SetPoint("TOPRIGHT", -(PAD + 90), -PAD)

	local y = PAD + 20 + GAP
	local c = card(f, PAD, y, w, 106, shareTip)
	f.share = c
	c:HookScript("OnDragStart", function() c.dragged = true end)
	c:HookScript("OnMouseDown", function() c.dragged = false end)
	c:HookScript("OnMouseUp", function(_, button)
		if c.dragged or button ~= "LeftButton" then return end
		WuberHudDB.shareView = WuberHudDB.shareView ~= "price" and "price" or nil
		refresh()
		if GameTooltip:IsOwned(c) then shareTip(c) end
	end)
	c.gauge = gauge(c, 56, -56, 35, 45)
	c.part = label(c, "title", "white", "CENTER", "bold", "TOP", 56 - w / 2, -42, 66)
	c.fair = label(c, "caption", "muted", "CENTER", "medium", "TOP", 56 - w / 2, -87, 70)
	c.when = label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -8, 134)
	c.big = label(c, "display", "white", "RIGHT", "bold", "TOPRIGHT", -12, -22, 140)
	c.hour = label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -52, 134)
	c.hour:SetText(L["gold an hour"])
	c.word = label(c, "sub", "white", "RIGHT", "bold", "TOPRIGHT", -12, -70, 138)
	c.rides = label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -86, 134)
	y = y + 106 + GAP

	f.lights = {}
	local each = (w - GAP * 2) / 3
	for i, name in ipairs({ L["Speed"], L["Available"], L["Ready"] }) do
		local l = card(f, PAD + (each + GAP) * (i - 1), y, each, 40, lightTip)
		l.index = i
		l.name = label(l, "caption", "muted", "CENTER", "medium", "TOP", 0, -5, each - 8)
		l.name:SetText(name)
		l.value = label(l, "body", "white", "CENTER", "bold", "BOTTOM", 0, 5, each - 8)
		f.lights[i] = l
	end
	y = y + 40 + GAP

	c = card(f, PAD, y, w, 78, chartTip)
	f.chart = c
	c.title = label(c, "caption", "white", "LEFT", "medium", "TOPLEFT", 12, -7, 120)
	c.title:SetText(L["Rides, last hour"])
	c.pace = label(c, "caption", "muted", "RIGHT", "medium", "TOPRIGHT", -12, -7, 110)
	c.bars = {}
	local step = (w - 24 + 3) / BARS
	for i = 1, BARS do
		local b = { mine = c:CreateTexture(nil, "ARTWORK", nil, 1), rest = c:CreateTexture(nil, "ARTWORK", nil, 0) }
		for _, t in pairs(b) do t:SetPoint("BOTTOMLEFT", 12 + step * (i - 1), 20) end
		for _, t in pairs(b) do t:SetWidth(step - 3) end
		c.bars[i] = b
	end
	c.from = label(c, "caption", "muted", "LEFT", "medium", "BOTTOMLEFT", 12, 5, 76)
	c.from:SetText(L["1 hour ago"])
	c.key = label(c, "caption", "muted", "CENTER", "medium", "BOTTOM", 0, 5, 90)
	c.to = label(c, "caption", "muted", "RIGHT", "medium", "BOTTOMRIGHT", -12, 5, 40)
	c.to:SetText(L["now"])
	y = y + 78 + GAP

	f.infoTop = y
	c = card(f, PAD, y, w, 10, tooltip)
	f.info = c
	c.lines = {}
	for i, name in ipairs({ L["Your price"], L["Traffic"], L["Asked you"], L["Elsewhere"], L["WUBER HOUR"] }) do
		local at = -(7 + ROW * (i - 1))
		c.lines[i] = {
			label = label(c, "caption", "muted", "LEFT", "medium", "TOPLEFT", 12, at, 74),
			value = label(c, "caption", "white", "RIGHT", "medium", "TOPRIGHT", -12, at, w - 24 - 76),
		}
		c.lines[i].label:SetText(name)
	end
	local o = CreateFrame("Frame", nil, c)
	o:SetPoint("TOPLEFT", 6, -(5 + ROW * 3))
	o:SetSize(w - 12, ROW)
	hover(o, placesTip)
	drag(o)

	f.best = pill(f, w, 28, "", shareBest, bestTip)
	f.best:RegisterForClicks("LeftButtonUp", "RightButtonUp") -- (2.29.0: right-click pauses the price steps)
	T.SetFont(f.best.label, "sub", "bold")
	f.list = card(f, PAD, 0, w, 10, tooltip)
	NS.listWheel(f.list)
	f.rows = {}
	for i = 1, MAX_ROWS do
		local at = -(7 + ROW * (i - 1))
		f.rows[i] = {
			name = label(f.list, "caption", "white", "LEFT", "medium", "TOPLEFT", 12, at, 142), -- (2.19.2: room for a surname)
			rank = label(f.list, "caption", "muted", "RIGHT", "medium", "TOPLEFT", 154, at, 52),
			price = label(f.list, "caption", "white", "RIGHT", "medium", "TOPRIGHT", -12, at, 62),
		}
	end
	f.more = label(f.list, "caption", "muted", "LEFT", "medium", "TOPLEFT", 12, -7, w - 24)
	return f
end

---------------------------------------------------------------------------
-- (2.27.2) A driver's state as a small light left of their name, with what it means on hover, in place of the words after it.
---------------------------------------------------------------------------
;(function()
local DOT = "Interface\\AddOns\\WuberHud\\Media\\dot"
local function stateOf(d)
	if d.quiet then return { 110, 110, 120 }, L["Inactive"], (L["Not heard for %d minutes and no new rides in 5, though Wuber still lists them. Left out of the top price and your fair share."]):format(d.quiet) end
	if d.odd then return { 110, 110, 120 }, L["Excluded"], L["Over 3 times the usual price here (the middle price of the last 7 days), such as a quest summon chain. Left out of the top price and your fair share."] end
	if d.standing == 5 then return { 90, 150, 230 }, L["Under 1 gold"], L["A fare only an older Wuber allows. Wuber 3 lists them last, and they set no shared price."] end
	if d.hurts then return { 235, 85, 85 }, L["Open, and cutting you out"], L["Open, and so cheap that your price no longer shares the bookings with theirs."] end
	if d.soon then return { 245, 180, 65 }, L["Busy, then cutting you out"], L["Busy now, but cuts you out of the share once free again."] end
	if d.state == "paused" then return { 150, 140, 175 }, L["Paused"], L["Paused: riders aren't offered them."] end
	if d.state == "busy" then return { 245, 180, 65 }, L["Busy"], L["Serving a rider right now."] end
	if d.state == "full" then return { 245, 180, 65 }, L["Full"], L["Their group is full."] end
	return { 90, 230, 115 }, L["Open"], L["Open and taking riders."]
end
-- the text for a row's name: the light, then the name
function NS.driverName(d)
	local c = stateOf(d)
	return ("|T%s:9:9:0:0:128:128:0:128:0:128:%d:%d:%d|t %s"):format(DOT, c[1], c[2], c[3], d.name or "?")
end
-- the hover over a row's light (made the first time, sitting on the light)
function NS.driverLight(r, d)
	local fs = r.name
	if not fs then return end
	local hit = r.hit
	if not hit then
		hit = CreateFrame("Frame", nil, fs:GetParent())
		hit:SetSize(14, 14)
		hit:EnableMouse(true)
		hit:SetScript("OnEnter", function(self)
			local x = self.d
			if not x then return end
			local c, head, words = stateOf(x)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:ClearLines()
			GameTooltip:AddLine(x.name or "?", 1, 1, 1)
			GameTooltip:AddLine(head, c[1] / 255, c[2] / 255, c[3] / 255)
			GameTooltip:AddLine(words, 0.8, 0.8, 0.8, true)
			if x.scout then GameTooltip:AddLine(L["Seen by your scout, not by this character."], 0.6, 0.6, 0.65, true) end
			if x.rankOld then GameTooltip:AddLine(x.rank and L["Their ride count is the last one known: nobody hears them directly right now."] or L["No ride count: other players' lists don't say how many rides a driver has."], 0.6, 0.6, 0.65, true) end
			if x.told then GameTooltip:AddLine(L["~ before the price: passed on by other drivers, not heard from them."], 0.6, 0.6, 0.65, true) end
			-- (2.32.1) when they last got a ride, and when Wuber last heard them
			if NS.driverSeen and x.key then
				local ride, saw, heard = NS.driverSeen(x.key)
				local function ago(sec)
					if not sec then return "-" end
					if sec < 60 then return math.floor(sec) .. L[" s ago"] end
					if sec < 3600 then return math.floor(sec / 60) .. L[" min ago"] end
					return math.floor(sec / 3600) .. L[" h "] .. math.floor(sec % 3600 / 60) .. L[" min ago"]
				end
				GameTooltip:AddLine(" ")
				GameTooltip:AddDoubleLine(L["Last ride"], ride and (saw and ago(ride) or (L["none in the "] .. ago(ride):gsub(" ago", "") .. L[" heard"])) or "-", 0.7, 0.7, 0.7, 1, 1, 1)
				GameTooltip:AddDoubleLine(L["Last heard"], ago(heard), 0.7, 0.7, 0.7, 1, 1, 1)
			end
			GameTooltip:Show()
		end)
		hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
		r.hit = hit
	end
	hit:ClearAllPoints()
	hit:SetPoint("LEFT", fs, "LEFT", -3, 0)
	hit.d = d
	hit:SetShown(d ~= nil and fs:IsShown())
end
end)()

-- (2.49.0) The lists of drivers scroll with the mouse wheel. Where the list starts: 0 is the top, and again at another place.
function NS.listFrom(m, most)
	if NS.listPlace ~= m.place then NS.listPlace, NS.listAt = m.place, 0 end
	NS.listAt = math.max(0, math.min(NS.listAt or 0, #m.rivals - most))
	return NS.listAt
end
function NS.listWheel(f)
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta)
		local was = NS.listAt or 0
		NS.listAt = math.max(0, was - delta * 3)
		if NS.listAt ~= was then refresh() end
	end)
end
-- The line under a list: nobody, or which of them are shown
function NS.listFoot(n, from, most)
	local led = NS.crewLead() -- (2.52.2: in a crew this window hears few drivers, so an empty or short list isn't how it is)
	if led and n <= most then return (n == 0 and L["Drivers here: see %s's HUD"] or L["More on %s's HUD"]):format(led.name) end
	if n == 0 then return L["No other drivers here"] end
	return n > most and (L["%d to %d of %d, scroll for more"]):format(from + 1, math.min(n, from + most), n) or nil
end

---------------------------------------------------------------------------
-- (2.49.0) Everybody at my place, under the map in the tablet, where there's room: the most rides in the last hour first, me among them.
-- NS.hereList(m): rows { d (the list's row; nil: me), me, got (rides in the last hour), total, ago (s since their last ride seen), price }.
---------------------------------------------------------------------------
;(function()
local LINE_, TOP_ = 16, 20
local box, lines, from, placeWas = nil, {}, 0, nil
function NS.hereList(m)
	local out, all = {}, m.share and m.share.all or {}
	for _, d in ipairs(m.rivals or {}) do
		local sec, saw
		if NS.driverSeen then sec, saw = NS.driverSeen(d.key) end
		local got = math.floor((all[d.key] or 0) + 0.5)
		out[#out + 1] = { d = d, name = d.name or "?", got = got, total = d.rank, ago = saw and sec or nil, price = d.price,
			unknown = d.rank == nil and got == 0 }
	end
	if m.crew and m.place then -- (the crew is one driver to the riders: the one who leads, with everybody's rides)
		local d = type(W.drivers) == "table" and W.drivers[m.crew.key]
		out[#out + 1] = { me = true, name = m.crew.name, got = m.crew.shift and m.crew.shift.hour or 0, total = type(d) == "table" and tonumber(d.rank) or nil, price = m.price }
	elseif m.place and m.status ~= "OFF" then
		out[#out + 1] = { me = true, name = L["You"], got = math.floor((all[ME] or 0) + 0.5), total = tonumber(dr("RankCount")), price = m.price }
	end
	table.sort(out, function(a, b)
		if a.got ~= b.got then return a.got > b.got end
		if (a.unknown or false) ~= (b.unknown or false) then return b.unknown end
		if (a.total or 0) ~= (b.total or 0) then return (a.total or 0) > (b.total or 0) end
		return a.name < b.name
	end)
	return out
end
local function ago(s)
	if not s then return "-" end
	return s < 60 and "now" or s < 3600 and math.floor(s / 60) .. L[" min"] or math.floor(s / 3600) .. L[" h"]
end
local function word_(parent, x, w, justify)
	local th = NS.theme and NS.theme()
	local fs = th and th.Text(parent, "caption", "white", justify, "medium") or parent:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	fs:SetJustifyH(justify)
	fs:SetWordWrap(false)
	fs:SetWidth(w)
	fs.x = x
	return fs
end
local function line(i)
	local r = lines[i]
	if r then return r end
	r = { name = word_(box, 6, 148, "LEFT"), got = word_(box, 154, 64, "RIGHT"), total = word_(box, 222, 50, "RIGHT"), last = word_(box, 276, 62, "RIGHT"),
		price = word_(box, 340, 72, "RIGHT") }
	for _, fs in pairs(r) do fs:SetPoint("TOPLEFT", fs.x, -(TOP_ + LINE_ * (i - 2))) end
	lines[i] = r
	return r
end
local function put_(fs, text, c) fs:SetText(text) fs:SetTextColor(c[1], c[2], c[3]) end
function NS.hereDraw(panel, m)
	local room = NS.tabletOn and NS.tabletOn() and (hud:GetHeight() or 0) - (panel:GetHeight() or 0) or 0
	local most = math.floor((room - TOP_ - LINE_ - 4) / LINE_)
	if most < 2 then if box then box:Hide() end return end
	if not box then
		box = CreateFrame("Frame", nil, panel)
		box:SetPoint("TOPLEFT", panel, "BOTTOMLEFT", 0, 0)
		box:SetPoint("TOPRIGHT", panel, "BOTTOMRIGHT", 0, 0)
		box:EnableMouseWheel(true)
		box:SetScript("OnMouseWheel", function(_, delta) from = math.max(0, from - delta * 3) NS.hereDraw(panel, model) end)
		box.foot = word_(box, 6, 400, "LEFT")
	end
	box:SetHeight(room)
	box:Show()
	if placeWas ~= m.place then placeWas, from = m.place, 0 end
	local list, soft = NS.hereList(m), { 0.67, 0.64, 0.75 }
	from = math.max(0, math.min(from, #list - most))
	local h = line(1)
	put_(h.name, L["Busiest here"], WHITE) put_(h.got, L["last hour"], soft) put_(h.total, L["total"], soft) put_(h.last, L["last ride"], soft) put_(h.price, L["price"], soft)
	for i = 2, math.max(#lines, most + 1) do
		local r, e = line(i), i <= most + 1 and list[i - 1 + from] or nil
		if e then
			local c = e.me and { 0.72, 0.58, 1 } or WHITE
			put_(r.name, e.me and e.name or NS.driverName(e.d), c)
			put_(r.got, e.unknown and L["not known"] or tostring(e.got), e.got > 0 and GREEN or soft)
			put_(r.total, e.total and tostring(e.total) or "-", soft)
			put_(r.last, e.me and "" or ago(e.ago), soft)
			put_(r.price, e.price and ((e.d and e.d.told and "~" or "") .. coins(e.price)) or "-", c)
		end
		for _, fs in pairs(r) do if fs.SetText then fs:SetShown(e ~= nil) end end
		NS.driverLight(r, e and e.d or nil)
	end
	local foot = #list == 0 and L["No drivers here yet"] or #list > most and (L["%d to %d of %d, scroll for more"]):format(from + 1, math.min(#list, from + most), #list) or ""
	put_(box.foot, foot, soft)
	box.foot:ClearAllPoints()
	box.foot:SetPoint("TOPLEFT", 6, -(TOP_ + LINE_ * most))
end
end)()

-- The rows of drivers, `most` at most from the cheapest; returns how many lines it takes.
local function drawRows(rows_, more, m, most, fixed, top, line)
	local n, from = #m.rivals, NS.listFrom(m, most)
	for i, r in ipairs(rows_) do
		local d = i <= most and m.rivals[i + from] or nil
		if d then
			local colour = (d.quiet or d.odd) and GREY or d.hurts and RED or d.soon and AMBER or (d.state == "paused" and GREY) or WHITE
			ink(r.name, NS.driverName(d), colour, fixed)
			if r.rank then
				local got = m.share.all[d.key] or 0
				ink(r.rank, (d.rank and tostring(d.rank) or "-") .. (got > 0 and (L[" |cff"] .. (light() and "2c7338" or "59e673") .. "+" .. got .. "|r") or ""), GREY, fixed)
			end
			ink(r.price, (d.told and "~" or "") .. coins(d.price), colour, fixed)
		end
		for _, fs in pairs(r) do fs:SetShown(d ~= nil) end
		NS.driverLight(r, d)
	end
	-- (2.21.1) the ride count sits just left of the widest price, so a long price never runs into it; the name gets the rest
	local first = rows_[1]
	if first and first.rank then
		local function wide(fs)
			fs:SetWidth(0)
			return math.ceil(fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth() or 0)
		end
		local pw, rw = 30, 20
		for i = 1, math.min(n, most, #rows_) do
			pw = math.max(pw, wide(rows_[i].price))
			rw = math.max(rw, wide(rows_[i].rank))
		end
		pw, rw = pw + 2, rw + 2
		local parent = first.name:GetParent()
		local full = parent and math.floor(parent:GetWidth() or 0) or 0
		for _, r in ipairs(rows_) do
			r.price:SetWidth(pw)
			r.rank:ClearAllPoints()
			r.rank:SetPoint("TOPRIGHT", r.price, "TOPLEFT", -6, 0)
			r.rank:SetWidth(rw)
			if full > 0 then r.name:SetWidth(math.max(60, full - 24 - pw - rw - 12)) end
		end
	end
	local shown = math.min(n, most)
	local extra = NS.listFoot(n, from, most)
	more:SetShown(extra ~= nil)
	if extra then
		ink(more, extra, GREY, fixed)
		more:ClearAllPoints()
		more:SetPoint("TOPLEFT", 12, -(top + line * shown))
	end
	return shown + (extra and 1 or 0)
end

-- How many riders are on the way: asked, invited, in the group, being summoned or with the summon on their screen
function NS.lineNow()
	local n = 0
	for _, x in pairs(type(W.Drive) == "table" and type(W.Drive.customers) == "table" and W.Drive.customers or {}) do
		local st = type(x) == "table" and not x.crewRide and x.state
		if st == "queued" or st == "invited" or st == "joined" or st == "summoning" or st == "waiting" then n = n + 1 end
	end
	return n
end
-- (2.52.0) The crew view's own figures, in the places of those that are the leader's
function NS.crewModel(m)
	local c = earn.crew or { rides = 0, copper = 0, mine = 0, mineCopper = 0 }
	m.top = nil
	m.crew.part = c.copper > 0 and c.mineCopper / c.copper or nil
	m.crew.shift = c
	m.crew.mood = (L["Riders book %s, who leads this crew: the share, the price and the other places are on that HUD. You took %d of the crew's %d rides this shift."]):format(m.crew.name, c.mine, c.rides)
	m.lights[2] = { value = math.floor(c.mineCopper / 10000 + 0.5) .. L[" gold"], colour = c.mineCopper > 0 and GREEN or GREY, why = L["What riders paid to this character this shift."] }
	m.crew.line = NS.lineNow()
	-- (2.53.0) what other places earn rests on the drivers this window hears, far fewer than the leader's with a scout: not shown at all
	m.places = { list = {}, secs = 0, off = true }
end
function NS.placesAway(m) return (L["Other places and the rides of other drivers are on %s's HUD, which hears more of them."]):format(m.crew.name) end
-- Who in the crew was paid what this shift
function NS.crewTip(tip, m)
	local c = m.crew.shift
	tip:AddLine((L["%s's crew, this shift"]):format(m.crew.name), 1, 1, 1)
	for _, e in ipairs(c and c.by or {}) do
		tip:AddDoubleLine(e.name, coins(e.copper) .. ", " .. e.rides .. (e.rides == 1 and L[" ride"] or L[" rides"]), 0.8, 0.8, 0.8, 1, 1, 1)
	end
	if not c or c.rides == 0 then tip:AddLine(L["No rides paid yet."], 0.7, 0.7, 0.7) end
	tip:AddLine(L["As this window's Wuber heard it. Your share, the price and being listed are the leader's: they come back here when riders book you."], 0.7, 0.7, 0.7, true)
end
local function drawDash(f, m)
	local s = m.share
	local crew = m.crew
	local where = m.place and tostring(W.PlaceLabel(m.place)) or nil
	ink(f.state.label, (crew and m.status == "OPEN" and L["Crew"] or STATUS_WORD[m.status]) .. (where and (" · " .. where) or ""), STATUS[m.status])
	-- (2.52.1) as wide as its words; beside the HUD's own buttons there's less room than in the tablet, which hides them
	f.state.label:SetWidth(0)
	local wide = math.min(math.max(104, math.ceil(NS.wide(f.state.label)) + 4), NS.tabletOn and NS.tabletOn() and 240 or 120)
	f.state.label:SetWidth(wide)
	f.state:SetWidth(wide + 6)

	local title, colour, sure = verdict(m)
	local c = f.share
	local compare = #s.list > 1 and s.total > 0
	c.gauge.set(compare and (s.share or 0) or nil, compare and s.fair or nil, sure and colour or "accent")
	ink(c.part, compare and percent(s.share or 0) or "-", WHITE)
	ink(c.fair, compare and (L["fair "] .. percent(s.fair or 0)) or (s.view == "price" and L["new price"] or L["no share yet"]), GREY)
	c.when:SetText(m.status == "OFF" and L["Last shift"] or L["This shift"])
	ink(c.big, bigRate(earn.shiftRate), WHITE)
	ink(c.word, sentence(title), colour)
	local count = #s.list > 1 and s.mine .. L[" of "] .. s.total or tostring(s.mine)
	local plain = count .. (#s.list <= 1 and s.mine == 1 and L[" ride"] or L[" rides"])
	if s.view == "price" then NS.fitFirst(c.rides, 132, plain .. L[" at this price"], count .. L[" at this price"], plain)
	else NS.fitFirst(c.rides, 132, plain, count) end
	if crew then
		c.gauge.set(crew.part, nil, "accent")
		ink(c.part, crew.part and percent(crew.part) or "-", WHITE)
		ink(c.fair, L["paid to you"], GREY)
		ink(c.word, (L["%s's crew"]):format(crew.name), WHITE)
		NS.fitFirst(c.rides, 132, (L["you %d of %d rides"]):format(crew.shift.mine, crew.shift.rides), (L["you %d of %d"]):format(crew.shift.mine, crew.shift.rides))
	end

	f.lights[2].name:SetText(crew and L["You took"] or L["Available"])
	for i, l in ipairs(m.lights) do ink(f.lights[i].value, #l.value > 4 and l.value or sentence(l.value), l.colour) end

	c = f.chart
	local data, top = crew and crew.shift.bars or byBlock(m.place), 4
	c.title:SetText(crew and L["Crew rides, 1 hour"] or L["Rides, last hour"])
	for _, v in ipairs(data or {}) do top = math.max(top, v[2]) end
	local lr, lg, lb = T.RGB("line")
	local ar, ag, ab = T.RGB("accent")
	local cr, cg, cb = T.RGB("card")
	for i, v in ipairs(data or {}) do
		local b = c.bars[i]
		b.rest:SetHeight(math.max(2, BAR_H * v[2] / top))
		if v[2] > 0 then b.rest:SetColorTexture(cr + (ar - cr) * 0.35, cg + (ag - cg) * 0.35, cb + (ab - cb) * 0.35, 1) else b.rest:SetColorTexture(lr, lg, lb, 1) end
		b.mine:SetHeight(math.max(1, BAR_H * v[1] / top))
		b.mine:SetColorTexture(ar, ag, ab, 1)
		b.mine:SetShown(v[1] > 0)
	end
	local here = m.places.here
	c.pace:SetText(here and m.places.secs >= 300 and (NS.atLeast(here.rides) .. L[" an hour here"]) or L["measuring"])
	c.key:SetText(T.Code and (T.Code("accent") .. L["You|r and others"]) or L["You and others"])
	if crew then
		c.pace:SetText((crew.shift.hour or 0) .. L[" paid"])
		c.key:SetText(T.Code and (T.Code("accent") .. L["You|r and crew"]) or L["You and crew"])
	end

	local lines = f.info.lines
	ink(lines[1].value, (m.price and coins(m.price) or "-") .. (m.status == "OPEN" and not m.listed and not crew and L[" (not listed)"] or ""), (m.listed or crew) and WHITE or GREY)
	lines[1].label:SetText(crew and L["Crew's price"] or L["Your price"])
	lines[3].label:SetText(crew and L["In line"] or L["Asked you"])
	local e = m.traffic
	ink(lines[2].value, e and (L["%d open, %d busy, %d waiting"]):format(e.open, e.busy, e.waiting) or L["nobody heard here"], NS.partial() and AMBER or e and WHITE or GREY)
	ink(lines[3].value, m.asks .. L[" in the last hour"], m.asks > 0 and WHITE or GREY)
	if crew then ink(lines[2].value, L["on the leader's HUD"], GREY) end
	if crew then ink(lines[3].value, crew.line == 0 and L["nobody"] or crew.line .. (crew.line == 1 and L[" rider"] or L[" riders"]), crew.line > 0 and WHITE or GREY) end
	local p = m.places
	if crew then ink(lines[4].value, L["on the leader's HUD"], GREY)
	elseif p.better then
		ink(lines[4].value, "", GREEN)
		NS.fit(lines[4].value, "", tostring(W.PlaceLabel(p.better.place)), " ~" .. gold(p.better.each) .. "/h", lines[4].value:GetWidth() or 200)
	elseif p.wanted then
		ink(lines[4].value, "", AMBER)
		NS.fit(lines[4].value, L["Wanted: "], tostring(W.PlaceLabel(p.wanted.place)), ", " .. coins(p.wanted.low or 0), lines[4].value:GetWidth() or 200)
	else
		ink(lines[4].value, p.secs < PLACE_SECS and (L["measuring, "] .. duration(p.secs) .. L[" of 15m"]) or L["nowhere clearly better"], GREY)
	end
	local soon = call("WuberHourWindow", W.WuberHourWindow) ~= nil
	for _, fs in pairs(lines[5]) do fs:SetShown(soon) end
	if soon then ink(lines[5].value, hourText()) end
	local h = 14 + ROW * (soon and 5 or 4) - 2
	f.info:SetHeight(h)
	local y = f.infoTop + h + GAP

	f.best:ClearAllPoints()
	f.best:SetPoint("TOPLEFT", PAD, -y)
	local label, act = bestLabel(m)
	f.best.fill:SetColor(m.boost and "gold" or act and "accent" or "raised") -- (2.29.0: a price step is gold)
	ink(f.best.label, label, m.best and ((act or m.boost) and "ink" or WHITE) or GREY) -- (2.55.1: dark letters only on a bright button)
	y = y + 28 + GAP

	f.list:ClearAllPoints()
	f.list:SetPoint("TOPLEFT", PAD, -y)
	h = 14 + ROW * drawRows(f.rows, f.more, m, MAX_ROWS, false, 7, ROW) - 2
	f.list:SetHeight(h)
	return WIDE, y + h + PAD
end

---------------------------------------------------------------------------
-- "glass"
---------------------------------------------------------------------------

local SLIM, FEW = 230, 3

local function buildGlass(root)
	local f = CreateFrame("Frame", nil, root)
	f:SetAllPoints(root)
	f.fill = T.Rounded(f, NIGHT, nil, "BACKGROUND", -7)
	f.fill:SetColor(NIGHT, 0.6)
	local w = SLIM - 24
	local function words_(...)
		local fs = label(f, ...)
		if T.WorldText then T.WorldText(fs) end
		return fs
	end
	f.state = words_("caption", WHITE, "LEFT", "bold", "TOPLEFT", 12, -11, 118)
	f.view = pill(f, 34, 18, L["Big"], function() setLook("dash") end, switchTip)
	f.view:SetPoint("TOPRIGHT", -10, -9)
	f.log = pill(f, 34, 18, L["Log"], function() NS.toggleLog() end)
	f.log:SetPoint("TOPRIGHT", -48, -9)
	f.big = words_("hero", WHITE, "CENTER", "bold", "TOP", 0, -31, w)
	f.hour = words_("caption", PALE, "CENTER", "medium", "TOP", 0, -75, w)

	local s = CreateFrame("Frame", nil, f)
	f.share = s
	s:SetPoint("TOPLEFT", 12, -94)
	s:SetSize(w, 32)
	hover(s, shareTip)
	drag(s)
	s.track = s:CreateTexture(nil, "ARTWORK", nil, 0)
	s.track:SetPoint("TOPLEFT", 0, -4)
	s.track:SetSize(w, 5)
	s.track:SetColorTexture(1, 1, 1, 0.2)
	s.bar = s:CreateTexture(nil, "ARTWORK", nil, 1)
	s.bar:SetPoint("TOPLEFT", 0, -4)
	s.bar:SetSize(1, 5)
	s.mark = s:CreateTexture(nil, "ARTWORK", nil, 2)
	s.mark:SetSize(2, 13)
	s.mark:SetColorTexture(1, 1, 1, 1)
	s.you = label(s, "caption", WHITE, "LEFT", "medium", "BOTTOMLEFT", 0, 1, w / 2 + 20)
	s.fair = label(s, "caption", PALE, "RIGHT", "medium", "BOTTOMRIGHT", 0, 1, w / 2 - 22)
	for _, fs in ipairs({ s.you, s.fair }) do if T.WorldText then T.WorldText(fs) end end

	f.nums = {}
	for i, name in ipairs({ "speed", "price", "drivers" }) do
		local x = (i - 2) * w / 3
		f.nums[i] = words_("heading", WHITE, "CENTER", "bold", "TOP", x, -134, w / 3)
		words_("caption", PALE, "CENTER", "medium", "TOP", x, -154, w / 3):SetText(name)
	end
	f.warn = words_("caption", AMBER, "CENTER", "bold", "TOP", 0, -174, w)
	f.best = pill(f, w, 24, "", shareBest, bestTip)
	f.best:RegisterForClicks("LeftButtonUp", "RightButtonUp") -- (2.29.0: right-click pauses the price steps)
	T.SetFont(f.best.label, "sub", "bold")
	f.rows = {}
	for i = 1, FEW do
		f.rows[i] = {
			name = words_("caption", WHITE, "LEFT", "medium", "TOPLEFT", 12, 0, 130),
			price = words_("caption", WHITE, "RIGHT", "medium", "TOPRIGHT", -12, 0, 72),
		}
	end
	f.more = words_("caption", PALE, "LEFT", "medium", "TOPLEFT", 12, 0, w)
	NS.listWheel(f)
	return f
end

-- What needs me, in a few words, or nil: a rider waiting, not ready, or a price nobody shares.
local function trouble(m)
	local speed, ready = m.lights[1], m.lights[3]
	if speed.value:find("^WAIT") then return L["Rider waiting: start the summon"], RED end
	if m.status == "OFF" then return nil end
	if ready.colour == RED or ready.colour == AMBER then return sentence(ready.value), ready.colour end
	if m.top and m.price and m.price > m.top then return L["Too dear to share the rides"], RED end
	return nil
end

local function drawGlass(f, m)
	local s = m.share
	local where = m.place and tostring(W.PlaceLabel(m.place)) or nil
	ink(f.state, (m.crew and m.status == "OPEN" and L["Crew"] or STATUS_WORD[m.status]) .. (where and (" · " .. where) or ""), STATUS[m.status], true)
	ink(f.big, bigRate(earn.shiftRate), WHITE, true)
	f.hour:SetText(m.status == "OFF" and L["gold an hour, last shift"] or L["gold an hour, this shift"])

	local _, colour, sure = verdict(m)
	local w, compare = SLIM - 24, #s.list > 1 and s.total > 0
	local share = compare and math.min(1, s.share or 0) or 0
	f.share.bar:SetWidth(math.max(1, w * share))
	f.share.bar:SetShown(share > 0)
	local r, g, b = rgb(sure and colour or "accent", true)
	f.share.bar:SetColorTexture(r, g, b, 1)
	f.share.mark:SetShown(compare)
	if compare then
		f.share.mark:ClearAllPoints()
		f.share.mark:SetPoint("TOPLEFT", w * math.min(1, s.fair or 0) - 1, 0)
	end
	ink(f.share.you, compare and (L["You "] .. percent(s.share or 0) .. L[" of "] .. s.total) or L["No share yet"], sure and colour or WHITE, true)
	f.share.fair:SetText(compare and (L["Fair "] .. percent(s.fair or 0)) or "")

	if m.crew then
		local part = m.crew.part or 0
		f.share.bar:SetWidth(math.max(1, w * math.min(1, part)))
		f.share.bar:SetShown(part > 0)
		f.share.mark:Hide()
		ink(f.share.you, (L["You took %d of %d rides"]):format(m.crew.shift.mine, m.crew.shift.rides), WHITE, true)
		f.share.fair:SetText("")
	end
	local speed, e = m.lights[1], m.traffic
	ink(f.nums[1], #speed.value > 4 and speed.value or sentence(speed.value), speed.colour, true)
	ink(f.nums[2], m.price and coins(m.price) or "-", WHITE, true)
	ink(f.nums[3], e and tostring(e.open + e.busy) or "-", WHITE, true)

	local y = 174
	local wrong, why = trouble(m)
	f.warn:SetShown(wrong ~= nil)
	if wrong then
		ink(f.warn, wrong, why, true)
		y = y + 18
	end
	f.best:ClearAllPoints()
	f.best:SetPoint("TOPLEFT", 12, -y)
	local label, act = bestLabel(m, true)
	f.best.fill:SetColor(m.boost and "gold" or act and "accent" or "raised") -- (2.29.0: a price step is gold)
	ink(f.best.label, label, m.best and ((act or m.boost) and "ink" or WHITE) or GREY) -- (2.55.1: dark letters only on a bright button)
	y = y + 24 + 8
	for i, row in ipairs(f.rows) do
		row.name:SetPoint("TOPLEFT", 12, -(y + ROW * (i - 1)))
		row.price:SetPoint("TOPRIGHT", -12, -(y + ROW * (i - 1)))
	end
	y = y + ROW * drawRows(f.rows, f.more, m, FEW, true, y, ROW)
	return SLIM, y + 8
end

---------------------------------------------------------------------------

local MADE = { dash = { buildDash, drawDash }, glass = { buildGlass, drawGlass } }
local function drawOne(name, root, m)
	local how = MADE[name]
	if not looks[name] then looks[name] = how[1](root) end
	for other, f in pairs(looks) do f:SetShown(other == name) end
	root.plain:Hide()
	local w, h = how[2](looks[name], m)
	root:SetSize(w, h)
end

function NS.setDrag(fn) drag = fn end
NS.kit = { label = label, card = card, pill = pill, gauge = gauge, rgb = rgb, sentence = sentence, bigRate = bigRate } -- (for NS.fun)
NS.looks = looks

-- Draws the look in use; false when it is the plain one (draw goes on with that).
function NS.drawLook(root, m)
	local name = NS.look()
	if name ~= "plain" then
		local ok, why = pcall(drawOne, name, root, m)
		if ok then
			local tip = GameTooltip
			local owner = tip:IsShown() and type(tip.GetOwner) == "function" and tip:GetOwner() or nil
			if type(owner) == "table" and owner.hudTip then owner.hudTip(owner) elseif owner == root then tooltip(root) end
			return true
		end
		T = nil
		say(L["|cffff5050The new look failed, so this is the plain one:|r "] .. tostring(why))
	end
	for _, f in pairs(looks) do f:Hide() end
	root.plain:Show()
	root:SetWidth(WIDTH)
	return false
end

end


local function build()
	local f = CreateFrame("Frame", "WuberHudFrame", UIParent)
	hud = f
	f:Hide()
	f:SetSize(WIDTH, 200)
	f:SetFrameStrata("MEDIUM")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	local function draggable(part)
		part:RegisterForDrag("LeftButton")
		part:SetScript("OnDragStart", function() GameTooltip:Hide(); f:StartMoving() end)
		part:SetScript("OnDragStop", function()
			f:StopMovingOrSizing()
			f:SetUserPlaced(false) -- (WuberHudDB keeps the place, not the game's layout file)
			savePosition()
			place()
			NS.placeLog(f)
		end)
	end
	draggable(f)
	f:SetScript("OnEnter", tooltip)
	f:SetScript("OnLeave", function() GameTooltip:Hide() end)
	f:SetScale(math.max(SCALE_MIN, math.min(SCALE_MAX, tonumber(WuberHudDB.scale) or 1)))

	-- the corner grip: drag it to make the whole HUD (and its log) bigger or smaller
	local grip = CreateFrame("Button", nil, f)
	f.grip = grip
	grip:SetSize(16, 16)
	grip:SetPoint("BOTTOMRIGHT", -2, 2)
	grip:SetFrameLevel(f:GetFrameLevel() + 50)
	grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	grip:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine(L["Drag to resize"], 1, 1, 1)
		GameTooltip:AddLine((L["Now %d%%. The menu has sizes too; /wuhud reset puts it back."]):format(math.floor(f:GetScale() * 100 + 0.5)), 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	grip:SetScript("OnLeave", function() GameTooltip:Hide() end)
	grip:SetScript("OnMouseDown", function(self)
		GameTooltip:Hide()
		if type(WuberHudDB.x) ~= "number" then savePosition() end
		local ui = UIParent:GetEffectiveScale()
		local cx = GetCursorPosition() / ui
		local w = f:GetWidth() * f:GetEffectiveScale() / ui -- (on-screen width, in UIParent units)
		local start = f:GetScale()
		self:SetScript("OnUpdate", function()
			local now = GetCursorPosition() / ui
			if w > 0 then setScale(start * math.max(40, w + now - cx) / w) end
		end)
	end)
	grip:SetScript("OnMouseUp", function(self)
		self:SetScript("OnUpdate", nil)
		if NS.hudMenuSync then NS.hudMenuSync() end
	end)

	-- the plain look, on a frame of its own (the others: above)
	local p = CreateFrame("Frame", nil, f)
	f.plain = p
	p:SetAllPoints(f)

	local edge = p:CreateTexture(nil, "BACKGROUND", nil, -8)
	edge:SetAllPoints()
	edge:SetColorTexture(0.25, 0.25, 0.28, 0.9)
	local bg = p:CreateTexture(nil, "BACKGROUND", nil, -7)
	bg:SetPoint("TOPLEFT", 1, -1)
	bg:SetPoint("BOTTOMRIGHT", -1, 1)
	bg:SetColorTexture(0.05, 0.05, 0.07, 0.92)

	f.title = text(p, "LEFT", "GameFontNormalSmall")
	f.title:SetPoint("TOPLEFT", PAD, -PAD)
	f.title:SetText(L["Wuber HUD"])
	f.status = text(p, "RIGHT", "GameFontNormalSmall")
	f.status:SetPoint("TOPRIGHT", -PAD, -PAD)

	local logs = CreateFrame("Button", nil, p)
	f.logs = logs
	logs:SetPoint("TOP", 0, -PAD + 2)
	logs:SetSize(36, 15)
	local logBg = logs:CreateTexture(nil, "BACKGROUND")
	logBg:SetAllPoints()
	logBg:SetColorTexture(0.2, 0.2, 0.22, 1)
	local logLight = logs:CreateTexture(nil, "HIGHLIGHT")
	logLight:SetAllPoints()
	logLight:SetColorTexture(1, 1, 1, 0.12)
	logs.label = text(logs, "CENTER")
	logs.label:SetPoint("CENTER")
	logs.label:SetText(L["Log"])
	logs:SetScript("OnClick", function() NS.toggleLog() end)

	-- the share: a verdict in big letters, the numbers, and a gauge whose middle mark is the fair share
	local w = CreateFrame("Frame", nil, p)
	f.share = w
	w:SetPoint("TOPLEFT", PAD, -(PAD + LINE + 2))
	w:SetSize(WIDTH - PAD * 2, BANNER - 6)
	w:EnableMouse(true)
	draggable(w)
	w:SetScript("OnEnter", shareTip)
	w:SetScript("OnLeave", function() GameTooltip:Hide() end)
	w.bg = w:CreateTexture(nil, "BACKGROUND")
	w.bg:SetAllPoints()
	w.big = text(w, "CENTER", "GameFontNormalLarge")
	w.big:SetPoint("TOP", 0, -5)
	w.small = text(w, "CENTER")
	w.small:SetPoint("TOP", 0, -24)
	w.width = WIDTH - PAD * 2 - 16
	w.track = w:CreateTexture(nil, "ARTWORK", nil, 0)
	w.track:SetPoint("BOTTOMLEFT", 8, 6)
	w.track:SetSize(w.width, 5)
	w.track:SetColorTexture(0, 0, 0, 0.6)
	w.fill = w:CreateTexture(nil, "ARTWORK", nil, 1)
	w.fill:SetPoint("BOTTOMLEFT", 8, 6)
	w.fill:SetSize(1, 5)
	w.mark = w:CreateTexture(nil, "ARTWORK", nil, 2)
	w.mark:SetPoint("BOTTOMLEFT", 8 + w.width / 2 - 1, 4)
	w.mark:SetSize(2, 9)
	w.mark:SetColorTexture(1, 1, 1, 0.9)

	f.lights = {}
	local each = (WIDTH - PAD * 2 - 8) / 3
	for i, name in ipairs(LIGHT_NAMES) do
		local l = CreateFrame("Frame", nil, p)
		l.index = i
		l:SetPoint("TOPLEFT", PAD + (each + 4) * (i - 1), -(PAD + LINE + 2 + BANNER - 2))
		l:SetSize(each, LIGHTS - 4)
		l:EnableMouse(true)
		draggable(l)
		l:SetScript("OnEnter", lightTip)
		l:SetScript("OnLeave", function() GameTooltip:Hide() end)
		l.bg = l:CreateTexture(nil, "BACKGROUND")
		l.bg:SetAllPoints()
		l.name = text(l, "CENTER")
		l.name:SetPoint("TOP", 0, -4)
		put(l.name, name, GREY)
		l.value = text(l, "CENTER", "GameFontNormalSmall")
		l.value:SetPoint("BOTTOM", 0, 4)
		f.lights[i] = l
	end

	f.lines = {}
	for i, label in ipairs({ L["Today"], L["Shift"], L["Place"], L["Price"], L["Traffic"], L["Rides here"], L["Asked you"], L["Bounties"], L["WUBER HOUR"], L["Elsewhere"] }) do
		local y = -(PAD + 4 + BANNER + LIGHTS + LINE * i)
		local l = text(p, "LEFT")
		l:SetPoint("TOPLEFT", PAD, y)
		put(l, label, GREY)
		local v = text(p, "RIGHT")
		v:SetPoint("TOPRIGHT", -PAD, y)
		v:SetWidth(WIDTH - PAD * 2 - 72)
		f.lines[i] = { label = l, value = v }
	end
	local names = { "today", "shift", "place", "price", "traffic", "volume", "demand", "bounty", "hour", "other" }
	for i, n in ipairs(names) do f[n] = f.lines[i] end
	local o = CreateFrame("Frame", nil, p) -- (its own hover: the places)
	f.places = o
	o:SetPoint("TOPLEFT", PAD, -(PAD + 4 + BANNER + LIGHTS + LINE * 10))
	o:SetSize(WIDTH - PAD * 2, LINE)
	o:EnableMouse(true)
	draggable(o)
	o:SetScript("OnEnter", placesTip)
	o:SetScript("OnLeave", function() GameTooltip:Hide() end)

	local function button(y, height, onClick, tip)
		local b = CreateFrame("Button", nil, p)
		b:SetPoint("TOPLEFT", PAD, -y)
		b:SetSize(WIDTH - PAD * 2, height)
		b.bg = b:CreateTexture(nil, "BACKGROUND")
		b.bg:SetAllPoints()
		local hl = b:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.12)
		b.label = text(b, "CENTER")
		b.label:SetPoint("CENTER")
		b:SetScript("OnClick", onClick)
		b:SetScript("OnEnter", tip)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		return b
	end
	local top = PAD + 4 + BANNER + LIGHTS + LINE * 11 + 4
	f.best = button(top, 22, shareBest, bestTip)
	f.best:RegisterForClicks("LeftButtonUp", "RightButtonUp") -- (2.29.0: right-click pauses the price steps)

	f.listTop = top + 22 + 6
	f.more = text(p, "LEFT")
	NS.listWheel(p)
	f.more:SetTextColor(GREY[1], GREY[2], GREY[3])
	for i = 1, MAX_ROWS do
		local y = -(f.listTop + LINE * (i - 1))
		local r = { name = text(p, "LEFT"), rank = text(p, "RIGHT"), price = text(p, "RIGHT") }
		r.name:SetPoint("TOPLEFT", PAD, y)
		r.name:SetWidth(112)
		r.rank:SetPoint("TOPLEFT", PAD + 114, y)
		r.rank:SetWidth(62)
		r.price:SetPoint("TOPRIGHT", -PAD, y)
		r.price:SetWidth(66)
		rows[i] = r
	end

	local wait = 0
	f:SetScript("OnUpdate", function(_, elapsed) -- (only while shown: the countdown's seconds)
		wait = wait - elapsed
		if wait > 0 then return end
		wait = 1
		put(f.hour.value, hourText())
	end)
	place()
	NS.setDrag(draggable)
	NS.buildLog(f, draggable)
end

local STATUS = { OPEN = GREEN, PAUSED = AMBER, OFF = GREY }

local function draw()
	local f, m = hud, model
	if NS.drawLook(f, m) then return end
	put(f.status, m.status, STATUS[m.status])
	local w, s = f.share, m.share
	local title, colour, sure = verdict(m)
	put(w.big, title, colour)
	w.bg:SetColorTexture(colour[1] * 0.25, colour[2] * 0.25, colour[3] * 0.25, 1)
	if m.crew then
		put(w.small, (L["%s's crew: you took %d of %d rides"]):format(m.crew.name, m.crew.shift.mine, m.crew.shift.rides), WHITE)
	elseif #s.list > 1 then
		put(w.small, (L["You: %d of %d rides (%s) - fair: %s"]):format(s.mine, s.total, percent(s.share or 0), percent(s.fair or 0)), WHITE)
	else
		put(w.small, s.mine == 1 and L["You: 1 ride"] or L["You: "] .. s.mine .. L[" rides"], GREY)
	end
	local part = (sure and s.fair > 0) and math.min(1, s.share / s.fair / 2) or 0
	w.fill:SetWidth(math.max(1, w.width * part))
	w.fill:SetColorTexture(colour[1], colour[2], colour[3], 1)
	w.fill:SetShown(part > 0)
	for i, l in ipairs(m.lights) do
		local box = f.lights[i]
		if i == 2 then put(box.name, m.crew and L["YOU TOOK"] or LIGHT_NAMES[2], GREY) end
		put(box.value, l.value, l.colour)
		box.bg:SetColorTexture(l.colour[1] * 0.25, l.colour[2] * 0.25, l.colour[3] * 0.25, 1)
	end
	put(f.today.value, rate(earn.todayRate), GOLD)
	f.shift.label:SetText(m.status == "OFF" and L["Last shift"] or L["Shift"])
	put(f.shift.value, rate(earn.shiftRate), GOLD)
	put(f.place.value, (m.place and tostring(W.PlaceLabel(m.place)) or L["Unknown"]) .. ((m.listed or m.crew) and "" or L[" (not listed)"]), (m.listed or m.crew) and WHITE or GREY)
	put(f.price.value, m.price and coins(m.price) or "-", (m.listed or m.crew) and WHITE or GREY)
	local e = m.traffic
	if e then
		put(f.traffic.value, (L["%d open, %d busy, %d waiting"]):format(e.open, e.busy, e.waiting), NS.partial() and AMBER or WHITE)
	else
		put(f.traffic.value, L["nobody heard here"], GREY)
	end
	local here = m.places.here
	if here and m.places.secs >= 300 then
		put(f.volume.value, NS.atLeast(here.rides) .. L["/hour, all drivers"], WHITE)
	else
		put(f.volume.value, L["measuring"], GREY)
	end
	put(f.demand.value, m.asks .. L[" in the last hour"], m.asks > 0 and WHITE or GREY)
	put(f.bounty.value, m.riders > 0 and (m.riders .. (m.bLow and (L[" at "] .. range(m.bLow, m.bHigh)) or "")) or L["none"], m.riders > 0 and WHITE or GREY)
	put(f.hour.value, hourText())

	local p = m.places
	if p.better then
		put(f.other.value, tostring(W.PlaceLabel(p.better.place)) .. " ~" .. gold(p.better.each) .. "/h", GREEN)
	elseif p.wanted then
		put(f.other.value, L["Wanted: "] .. tostring(W.PlaceLabel(p.wanted.place)) .. ", " .. coins(p.wanted.low or 0), AMBER)
	elseif p.secs < PLACE_SECS then
		put(f.other.value, L["measuring, "] .. duration(p.secs) .. L[" of 15m"], GREY)
	elseif not p.here or p.here.seen < PLACE_RIDES then
		put(f.other.value, L["too few rides here to compare"], GREY)
	else
		put(f.other.value, L["nowhere clearly better"], GREY)
	end

	if m.crew then for _, l in ipairs({ f.traffic, f.volume, f.other }) do put(l.value, L["on the leader's HUD"], GREY) end end
	local label, act = bestLabel(m)
	if m.boost then f.best.bg:SetColorTexture(0.6, 0.45, 0.08, 1) elseif act then f.best.bg:SetColorTexture(0.12, 0.42, 0.22, 1) else f.best.bg:SetColorTexture(0.2, 0.2, 0.22, 1) end
	put(f.best.label, label, m.best and WHITE or GREY)

	local n = #m.rivals
	for i = 1, MAX_ROWS do
		local r, d = rows[i], i <= MAX_ROWS and m.rivals[i + NS.listFrom(m, MAX_ROWS)] or nil
		if d then
			local colour = (d.quiet or d.odd) and GREY or d.hurts and RED or d.soon and AMBER or (d.state == "paused" and GREY) or WHITE
			put(r.name, NS.driverName(d), colour)
			local got = m.share.all[d.key] or 0
			put(r.rank, (d.rank and tostring(d.rank) or "-") .. (got > 0 and (" |cff59e673+" .. got .. "|r") or ""), GREY)
			put(r.price, (d.told and "~" or "") .. coins(d.price), colour)
		end
		for _, fs in pairs(r) do fs:SetShown(d ~= nil) end
		NS.driverLight(r, d)
	end
	-- (2.21.1) the columns fit what they hold: the price as wide as the widest price, the ride count just left of it, the name
	-- in what is left (a long price such as 1 gold 50 silver ran into the count in the fixed columns)
	local function wide(fs)
		fs:SetWidth(0)
		local w = fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth() or 0
		return math.ceil(w)
	end
	local pw, rw = 30, 20
	for i = 1, math.min(n, MAX_ROWS) do
		pw = math.max(pw, wide(rows[i].price))
		rw = math.max(rw, wide(rows[i].rank))
	end
	pw, rw = pw + 2, rw + 2
	local full = math.floor(f:GetWidth() or 230)
	local nameW = math.max(60, full - PAD * 2 - pw - rw - 12)
	for i = 1, MAX_ROWS do
		local r, y = rows[i], -(f.listTop + LINE * (i - 1))
		r.price:ClearAllPoints()
		r.price:SetPoint("TOPRIGHT", -PAD, y)
		r.price:SetWidth(pw)
		r.rank:ClearAllPoints()
		r.rank:SetPoint("TOPRIGHT", r.price, "TOPLEFT", -6, 0)
		r.rank:SetWidth(rw)
		r.name:SetWidth(nameW)
	end
	local shown = math.min(n, MAX_ROWS)
	local extra = NS.listFoot(n, NS.listFrom(m, MAX_ROWS), MAX_ROWS)
	f.more:SetShown(extra ~= nil)
	if extra then
		f.more:SetText(extra)
		f.more:ClearAllPoints()
		f.more:SetPoint("TOPLEFT", PAD, -(f.listTop + LINE * shown))
	end
	f:SetHeight(f.listTop + LINE * (shown + (extra and 1 or 0)) + PAD - 2)

	if GameTooltip:IsShown() then
		if GameTooltip:IsOwned(f) then tooltip(f) elseif GameTooltip:IsOwned(f.places) then NS.placesText(f.places) elseif GameTooltip:IsOwned(f.share) then shareTip(f.share) elseif GameTooltip:IsOwned(f.best) then bestTip(f.best)
		else
			for _, l in ipairs(f.lights) do if GameTooltip:IsOwned(l) then lightTip(l) end end
		end
	end
end

---------------------------------------------------------------------------
-- When to redraw
---------------------------------------------------------------------------

-- WuberHudDB.mode: "auto" (nil too: up while I drive, open or paused), "on" (always) or "off" (never).
-- peek: /wuhud alone shows or hides it for now, until I next open or close.
local peek, drove = nil, nil

-- Whether this character runs the service now. A crew's clickers and second Warlocks see their captain's "open" as
-- theirs in Wuber, but nothing here is about them.
local function driving(m)
	-- (a Warlock in somebody's crew drives too while they lead the group: NetDriver, the window the riders see)
	return m.status ~= "OFF" and dr("Role") == "driver" and (dr("IsCaptain") ~= false or dr("NetDriver") == true)
end

local function wanted(m)
	local now = driving(m)
	if now ~= drove then drove, peek = now, nil end
	if peek ~= nil then return peek end
	if WuberHudDB.mode == "on" then return true end
	return WuberHudDB.mode ~= "off" and now
end

function refresh()
	if not hud then return end
	local me = readMe() -- (the rides are counted whether the HUD is up or not)
	local on = wanted(me)
	hud:SetShown(on)
	local link = NS.sends and NS.sends()
	if not on and not (link and driving(me)) then
		if link then NS.drive(nil) end
		return
	end
	model = read()
	NS.model = model
	if NS.diagSnap then NS.diagSnap(model) end
	if NS.radarDraw then NS.radarDraw(model) end
	if link then NS.drive(driving(model) and model or nil, earn) end
	if on then draw() end
end

local function soon() -- (Wuber's messages come in bursts: one redraw for each)
	if queued or not hud then return end
	queued = true
	C_Timer.After(0.25, function() queued = false; refresh() end)
end
local function logged() earnDirty = true; soon() end

for _, name in ipairs({ "DRIVERS", "DRIVE", "DRIVE_STATE", "DRIVE_MODE", "DRIVE_RANK", "BOUNTY", "BUSYZONES", "WUBER_HOUR_CHANGED" }) do W.Listen(name, soon) end
for _, name in ipairs({ "DRIVE_PAID", "DRIVE_LOG", "DRIVE_EARNINGS_RESET", "SETTINGS" }) do W.Listen(name, logged) end

NS.say, NS.coins, NS.percent, NS.verdict, NS.text, NS.put, NS.call = say, coins, percent, verdict, text, put, call
NS.colours = { g = GREEN, a = AMBER, r = RED, x = GREY, w = WHITE }

local MODES = {
	auto = L["The HUD now shows while you're driving and hides when you close."],
	on = L["The HUD now stays up on this character. /wuhud auto hides it when you're not driving."],
	off = L["The HUD is now off on this character. /wuhud auto brings it back while you're driving."],
}

---------------------------------------------------------------------------
-- The menu and the minimap icon: what the slash commands do, by clicking. Nothing in here is sent anywhere.
--   WuberHudDB.mm = { angle = degrees round the minimap, hide = true while the icon is hidden }
---------------------------------------------------------------------------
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

---------------------------------------------------------------------------
-- The radar, as a map of Azeroth (2.9.0, map look 2.10.0): why rides come or don't, at a glance, under the HUD. Read only.
--   middle: me, beating faster the better I do; dots: the other drivers here (nearer the middle: cheaper; the faint ring is my
--   price, so a dot inside it is cheaper than me); a ping: a ride (big and green: mine, with a coin sound); the sweep slows down
--   when it's quiet. The words under it say which of these it is, in this order:
--   closed, not listed, paused, busy (my queue: new riders go to available drivers meanwhile), undercut now (my price is out of the
--   share), my lowered price settling (Wuber ranks a lowered price at the old one for 10 minutes), a rival's cut on its way
--   (theirs settles too), on fire / good flow / slow / quiet everywhere (my rides of the last 15 minutes against my fair share).
--   WuberHudDB.radar: open or not; WuberHudDB.radarSound: false to switch the coin off.
---------------------------------------------------------------------------
do
local SETTLE = 600
local PW = 420     -- the map panel's width
local CONT_MAPS = { [0] = 1415, [1] = 1414 } -- the continents' uiMapIDs (Eastern Kingdoms, Kalimdor), as Wuber has them -- s: Wuber's NETK.PRICE_SETTLE: a lowered price counts for the order this long after
local MEDIA = "Interface\\AddOns\\WuberHud\\Media\\"
local GREENC, AMBERC, REDC, GREYC = { .35, .9, .45 }, { .95, .7, .25 }, { .92, .33, .33 }, { .55, .55, .6 }
local STYLE = {
	fire = { L["On fire"], GREENC, 1.9, 115 }, good = { L["Good flow"], GREENC, 1.2, 85 }, busy = { L["Busy"], AMBERC, .9, 80 },
	settle = { L["Your price is settling"], AMBERC, .6, 60 }, threat = { L["A cut is on its way"], AMBERC, .7, 70 },
	crew = { L["Part of the crew"], GREENC, .9, 70 }, slow = { L["Slow"], AMBERC, .5, 55 }, cut = { L["Undercut"], REDC, .35, 45 }, quiet = { L["Quiet everywhere"], GREYC, .3, 40 },
	paused = { L["Paused"], GREYC, .2, 35 }, hidden = { L["Not visible"], REDC, .2, 35 }, off = { L["Closed"], GREYC, 0, 0 },
}
local panel, state, why, sub = nil, "off", "", ""
local mine, others = {}, {}       -- GetTime() of my rides; { at, n, key } of the others'
local lastPrice, dropAt = {}, {}  -- a rival's last price, and when it went down
local myLast, myDrop = nil, nil   -- my last price; { at, from } when I lowered it
local pings, dots = {}, {}
local journeys, coins_ = {}, {}   -- my riders on their way in; coins flying up after a fare
local streak, streakAt, mult = 0, nil, 1
local function now() return GetTime() end
local function angleOf(key)
	local h = 0
	for i = 1, #key do h = (h * 31 + key:byte(i)) % 100003 end
	return h / 100003 * math.pi * 2
end
local function mmss(s) s = math.max(0, math.floor(s)) return ("%d:%02d"):format(math.floor(s / 60), s % 60) end

W.Listen("DRIVE_PAID", function(_, copper)
	if (tonumber(copper) or 0) <= 0 then return end
	mine[#mine + 1] = now()
	if streakAt and now() - streakAt > 300 then streak = 0 end
	streak, streakAt = streak + 1, now()
	if panel and panel:IsShown() then
		pings[#pings + 1] = { me = true, at = now() }
		for i = 1, 8 do coins_[#coins_ + 1] = { at = now() + i * .04, a = math.random() * math.pi * 2, v = 26 + math.random() * 22 } end
		local newMult = math.min(5, 1 + math.floor(streak / 3))
		if newMult > mult and WuberHudDB.radarSound ~= false and type(PlaySound) == "function" then
			local kit = type(SOUNDKIT) == "table" and SOUNDKIT
			C_Timer.After(.35, function() pcall(PlaySound, (kit and kit.IG_QUEST_LIST_COMPLETE) or 878, "Master") end)
			panel.flashAt = now()
		end
		mult = newMult
		if WuberHudDB.radarSound ~= false and type(PlaySound) == "function" then
			local kit = type(SOUNDKIT) == "table" and SOUNDKIT
			pcall(PlaySound, (kit and kit.LOOT_WINDOW_COIN_SOUND) or 120, "Master")
		end
	end
end)
W.Listen("DRIVE_STATE", function(c, was)
	if type(c) ~= "table" or c.crewRide then return end
	local j = journeys[c]
	if c.state == "queued" and not j then journeys[c] = { at = now(), p = 0, goal = .25 }
	elseif j and c.state == "joined" then j.goal = .4
	elseif j and c.state == "summoning" then j.goal, j.castAt = .95, now()
	elseif j and (c.state == "arrived" or c.state == "paid") then j.goal, j.doneAt = 1, j.doneAt or now()
	elseif j and c.state == "done" then j.doneAt = j.doneAt or now() end
end)
W.Listen("DRIVE_REMOVED", function(c) if journeys[c] then journeys[c].lost = now() end end)
local ridesBefore = NS.rides
function NS.rides(name, n, late)
	ridesBefore(name, n, late)
	if late then return end
	local key = W.Key(name)
	others[#others + 1] = { at = now(), n = tonumber(n) or 1, key = key }
	if panel and panel:IsShown() and key then pings[#pings + 1] = { key = key, at = now() } end
end

-- The state, from the latest reading of the HUD (model)
local function judge(m)
	local t = now()
	while mine[1] and t - mine[1] > 900 do table.remove(mine, 1) end
	while others[1] and t - others[1].at > 900 do table.remove(others, 1) end
	local all = #mine
	local top, topN = nil, 0
	local by = {}
	for _, e in ipairs(others) do
		all = all + e.n
		if e.key then by[e.key] = (by[e.key] or 0) + e.n; if by[e.key] > topN then top, topN = e.key, by[e.key] end end
	end
	-- prices: mine and the rivals', to see a cut coming
	if m.price then
		if myLast and m.price < myLast then myDrop = { at = t, from = myLast } elseif myLast and m.price > myLast then myDrop = nil end
		myLast = m.price
	end
	if myDrop and t - myDrop.at >= SETTLE then myDrop = nil end
	local threat
	for _, d in ipairs(m.rivals or {}) do
		local was = lastPrice[d.key]
		if was and d.price < was then dropAt[d.key] = t elseif was and d.price > was then dropAt[d.key] = nil end
		lastPrice[d.key] = d.price
		local at = dropAt[d.key]
		if at and t - at < SETTLE and not d.quiet and not d.odd and d.standing == 4 and m.price and m.price > sharedTop(d.price)
			and (not threat or at < threat.at) then threat = { d = d, at = at } end
	end
	local fair = m.share and m.share.fair or 0
	local ratio = #mine / math.max(.5, all * fair)
	local b = m.beacon
	local name = function(d) return W.ShowName(d.name or "?", "driver") end
	if streakAt and t - streakAt > 300 then streak, mult = 0, 1 end
	sub = (L["Your rides, 15 min: %d of %d here  \194\183  fair %d%%"]):format(#mine, all, math.floor(fair * 100 + .5))
	if m.status == "OFF" then state, why = "off", L["You're not open, so no rider can book you."]
	elseif m.crew then state, why, sub = "crew", m.crew.mood, ""
	elseif not m.listed then state, why = "hidden", L["Wuber isn't listing you to riders right now. Try the menu's Diagnose."]
	elseif m.status == "PAUSED" then state, why = "paused", L["Paused: riders see you at the end of their list."]
	elseif b and not amFree(b) then
		local q = (b.queue or 0) + (b.ahead or 0)
		state, why = "busy", (q > 0 and (q .. (q == 1 and L[" rider"] or L[" riders"]) .. L[" in your queue. "]) or "")
			.. L["While you're busy, Wuber offers new riders to available drivers. That's the wave: you're first in line again once it clears."]
	elseif m.price and m.top and m.price > m.top then
		local who
		for _, d in ipairs(m.rivals or {}) do if d.hurts and (not who or d.price < who.price) then who = d end end
		state, why = "cut", (who and (name(who) .. L[" at "] .. coins(who.price) .. L[" puts you out of the share. "]) or L["Your price is out of the share. "])
			.. (m.best and (L["Safe price: "] .. coins(m.best) .. ".") or "")
	elseif myDrop then
		state, why = "settle", (L["You lowered from %s. Riders see the new price now, but Wuber ranks you at the old one for another %s."]):format(coins(myDrop.from), mmss(SETTLE - (t - myDrop.at)))
	elseif threat then
		state, why = "threat", (L["%s dropped to %s: it counts against you in %s. Safe price: %s."]):format(name(threat.d), coins(threat.d.price),
			mmss(SETTLE - (t - threat.at)), m.best and coins(m.best) or "?")
	elseif all == 0 then state, why = "quiet", L["No rides at this spot in 15 minutes. It's the whole spot, not you."]
	elseif ratio >= 1.3 and #mine >= 2 then state, why = "fire", L["More than your fair share of the rides here. Visible, ready and well priced."]
	elseif ratio >= .7 then state, why = "good", L["About your fair share of the rides here."]
	else
		local d = top and NS.drivers()[top]
		state, why = "slow", (top and (W.ShowName(d and d.name or top, "driver") .. L[" got "] .. topN .. L[" of the last "] .. all .. L[" rides here. "]) or "")
			.. L["Check the price button and the list for who is cheaper."]
	end
end


-- Map art and positions, from the game itself (the same calls Wuber's rider map uses; the art is the game's, not Wuber's)
local function art(mapID)
	if type(C_Map) ~= "table" then return nil end
	local ok, layers = pcall(C_Map.GetMapArtLayers, mapID)
	local info = ok and type(layers) == "table" and layers[1]
	if type(info) ~= "table" then return nil end
	local lw, lh, tw, th = tonumber(info.layerWidth), tonumber(info.layerHeight), tonumber(info.tileWidth), tonumber(info.tileHeight)
	if not (lw and lh and tw and th) or lw <= 0 or lh <= 0 or tw <= 0 or th <= 0 then return nil end
	local ok2, files = pcall(C_Map.GetMapArtLayerTextures, mapID, 1)
	if not ok2 or type(files) ~= "table" then return nil end
	local cols, rows = math.ceil(lw / tw), math.ceil(lh / th)
	if cols * rows < 1 or cols * rows > 64 then return nil end
	return { lw = lw, lh = lh, tw = tw, th = th, cols = cols, rows = rows, files = files }
end
local placeCache = {}
local function placeRow(name)
	if type(name) ~= "string" then return nil end
	for _, p in ipairs(type(W.PLACES) == "table" and W.PLACES or {}) do
		if p.name == name or (W.SamePlace and W.SamePlace(p.name, name) == true) then return p end
	end
end
-- a place -> continent (0 or 1) and where on that continent's map (0..1)
local function where(name)
	if type(name) ~= "string" or name == "" then return nil end -- (just after login Wuber may not know my spot yet)
	local c = placeCache[name]
	if c ~= nil then return c and c.cont, c and c.x, c and c.y end
	placeCache[name] = false
	local p = placeRow(name)
	if not (p and p.mapID and W.WorldPos) then return nil end
	local ok, cont, wx, wy = pcall(W.WorldPos, p.mapID, p.x, p.y)
	cont = ok and tonumber(cont)
	if type(wx) == "table" and wx.GetXY then wx, wy = wx:GetXY() end
	if not (cont and CONT_MAPS[cont] and wx and wy and type(CreateVector2D) == "function") then return nil end
	local okv, vec = pcall(CreateVector2D, wx, wy)
	if not okv then return nil end
	local ok2, a, b = pcall(C_Map.GetMapPosFromWorldPos, cont, vec, CONT_MAPS[cont])
	if not ok2 then return nil end
	local v = (type(b) == "table" and b) or (type(a) == "table" and a)
	if not (v and v.GetXY) then return nil end
	local x, y = v:GetXY()
	if not (x and y) or x < -0.1 or x > 1.1 or y < -0.1 or y > 1.1 then return nil end
	placeCache[name] = { cont = cont, x = x, y = y }
	return cont, x, y
end

-- The map's side: WuberHudDB.mapSide, or by itself (nil, "auto"): under the HUD, above it when the screen ends there.
-- On the log's side while the log is up, it goes past the log.
local function place()
	if not panel then return end
	if NS.tabletOn and NS.tabletOn() then return NS.tabletLayout() end
	local side = WuberHudDB.mapSide
	if not NS.SIDES[side] or side == "auto" then
		local bottom = hud:GetBottom()
		side = (bottom and bottom < panel:GetHeight() + 8) and "top" or "bottom"
	end
	local log = NS.logPanel and NS.logPanel()
	NS.dock(panel, (log and NS.logSide(hud) == side) and log or hud, side)
end

-- one map (big, or the small one for the other continent): its tiles on a canvas
local function newMap(parent, w)
	local m = CreateFrame("Frame", nil, parent)
	m.tiles, m.w = {}, w
	m:SetSize(w, math.floor(w * .66)) -- (it clips what it holds, so it must have a size from the start)
	if m.SetClipsChildren then m:SetClipsChildren(true) end
	return m
end
local function drawMap(m, mapID)
	if m.mapID == mapID then return m.ok end
	m.mapID = mapID
	local a = art(mapID)
	for _, t in ipairs(m.tiles) do t:Hide() end
	if not a then m.ok = false m:SetHeight(m.w * .66) return false end
	local k = m.w / a.lw
	m:SetHeight(math.floor(a.lh * k + .5))
	for i = 1, a.cols * a.rows do
		local t = m.tiles[i]
		if not t then
			t = m:CreateTexture(nil, "BACKGROUND")
			if t.SetDesaturated then t:SetDesaturated(true) end
			t:SetVertexColor(.42, .36, .55) -- dusk violet, so the pins glow on it
			m.tiles[i] = t
		end
		t:SetTexture(a.files[i])
		t:SetSize(a.tw * k, a.th * k)
		t:ClearAllPoints()
		t:SetPoint("TOPLEFT", (i - 1) % a.cols * a.tw * k, -math.floor((i - 1) / a.cols) * a.th * k)
		t:Show()
	end
	m.ok = true
	return true
end

local function tex(parent, file, size, layer)
	local t = parent:CreateTexture(nil, layer or "ARTWORK")
	t:SetTexture(MEDIA .. file)
	t:SetSize(size, size)
	return t
end

local function build()
	local f = CreateFrame("Frame", nil, hud)
	panel = f
	f:SetWidth(PW)
	local bg = f:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(.06, .05, .09, .96)
	f.edges = {}
	for _, e in ipairs({ { "TOPLEFT", "TOPRIGHT", true }, { "BOTTOMLEFT", "BOTTOMRIGHT", true }, { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
		local t = f:CreateTexture(nil, "BORDER")
		t:SetColorTexture(1, 1, 1, 1)
		t:SetPoint(e[1])
		t:SetPoint(e[2])
		if e[3] then t:SetHeight(2) else t:SetWidth(2) end
		f.edges[#f.edges + 1] = t
	end
	f.map = newMap(f, PW - 8)
	f.map:SetPoint("TOPLEFT", 4, -4)
	f:SetHeight(f.map:GetHeight() + 8 + 92)
	f.inset = newMap(f.map, 116)
	f.inset:SetPoint("BOTTOMRIGHT", -4, 4)
	f.insetEdge = f.inset:CreateTexture(nil, "OVERLAY")
	f.insetEdge:SetAllPoints()
	f.insetEdge:SetColorTexture(0, 0, 0, .0)
	f.layer = CreateFrame("Frame", nil, f.map) -- pins above the art (and above the small map)
	f.layer:SetAllPoints(f.map)
	f.layer:SetFrameLevel(f.inset:GetFrameLevel() + 5)
	f.glow = tex(f.layer, "dot", 40, "ARTWORK")
	f.pin = tex(f.layer, "pin", 26, "OVERLAY")
	f.placePins, f.labels, f.cars, f.riders, f.coinTex, f.pingTex = {}, {}, {}, {}, {}, {}
	for i = 1, 10 do local p = tex(f.layer, "ring", 10, "OVERLAY") p:Hide() f.pingTex[i] = p end
	for i = 1, 16 do
		local c = f.layer:CreateTexture(nil, "OVERLAY")
		c:SetTexture("Interface\\MoneyFrame\\UI-GoldIcon")
		c:SetSize(12, 12)
		c:Hide()
		f.coinTex[i] = c
	end
	for i = 1, 4 do local r = tex(f.layer, "rider", 14, "OVERLAY") r:Hide() f.riders[i] = r end
	-- the card under the map
	local card = CreateFrame("Frame", nil, f)
	f.card = card
	card:SetPoint("TOPLEFT", f.map, "BOTTOMLEFT", 0, -6)
	card:SetPoint("TOPRIGHT", f.map, "BOTTOMRIGHT", 0, -6)
	card:SetHeight(86)
	f.title = K.label(card, "", "GameFontNormalLarge")
	f.title:SetPoint("TOPLEFT", 6, -2)
	f.streak = K.label(card, "", "GameFontNormalLarge")
	f.streak:SetPoint("TOPRIGHT", -6, -2)
	f.streak:SetJustifyH("RIGHT")
	f.why = K.label(card, "", "GameFontHighlightSmall")
	f.why:SetPoint("TOPLEFT", 6, -24)
	f.why:SetWidth(PW - 140)
	f.why:SetJustifyV("TOP")
	f.gold = K.label(card, "", "GameFontNormalHuge")
	f.gold:SetPoint("TOPRIGHT", -6, -26)
	f.gold:SetJustifyH("RIGHT")
	f.goldLbl = K.label(card, L["gold this shift"], "GameFontDisableSmall")
	f.goldLbl:SetPoint("TOPRIGHT", f.gold, "BOTTOMRIGHT", 0, -2)
	f.sub = K.label(card, "", "GameFontDisableSmall")
	f.sub:SetPoint("BOTTOMLEFT", 6, 4)
	local close = CreateFrame("Button", nil, f)
	close:SetSize(20, 20)
	close:SetPoint("TOPRIGHT", -6, -6)
	close:SetFrameLevel(f.layer:GetFrameLevel() + 5)
	local x = K.label(close, "X", "GameFontHighlight")
	x:SetPoint("CENTER")
	close:SetScript("OnClick", function() NS.toggleRadar(false) end)
	f.close = close
	f.goldShown, f.goldTo = nil, nil
	local beatAt, orbitAt = 0, 0
	f:SetScript("OnUpdate", function(self, el)
		local st = STYLE[state] or STYLE.off
		local col, t = st[2], now()
		beatAt = beatAt + el * st[4] / 60
		orbitAt = orbitAt + el * st[3] * .35
		local beat = st[4] > 0 and (math.sin(beatAt * math.pi * 2) + 1) / 2 or 0
		local mx, my = self.meX, self.meY
		-- my spot: the pin and its heartbeat
		if mx then
			self.glow:SetSize(30 + 26 * beat, 30 + 26 * beat)
			self.glow:SetVertexColor(col[1], col[2], col[3], .2 + .35 * beat)
			self.pin:SetVertexColor(col[1], col[2], col[3])
		end
		-- the card's edge: the tier's colour; bright for a moment when the multiplier goes up
		local flash = self.flashAt and math.max(0, 1 - (t - self.flashAt) / 1.2) or 0
		for _, e in ipairs(self.edges) do e:SetVertexColor(col[1], col[2], col[3], .45 + .35 * beat * (state == "fire" and 1 or .3) + .2 * flash) end
		-- the other drivers here, circling my spot (inner ring: cheaper than me)
		for _, c in pairs(self.cars) do
			if c.on and mx then
				local a = c.a + orbitAt
				c.tex:ClearAllPoints()
				c.tex:SetPoint("CENTER", self.layer, "TOPLEFT", mx + math.cos(a) * c.r, my + math.sin(a) * c.r)
				if c.tex.SetRotation then c.tex:SetRotation(a + math.pi) end
				c.px, c.py = mx + math.cos(a) * c.r, my + math.sin(a) * c.r
			end
		end
		-- (2.27.0) a wanted place pulses
		if not self.wantRing then self.wantRing = tex(self.layer, "ring", 10, "OVERLAY") end
		if self.wantedAt then
			local k = (t % 1.6) / 1.6
			self.wantRing:ClearAllPoints()
			self.wantRing:SetPoint("CENTER", self.layer, "TOPLEFT", self.wantedAt[1], self.wantedAt[2])
			self.wantRing:SetSize(12 + 30 * k, 12 + 30 * k)
			self.wantRing:SetVertexColor(AMBERC[1], AMBERC[2], AMBERC[3], .9 * (1 - k))
			self.wantRing:Show()
		else self.wantRing:Hide() end
		-- pings: a ride
		local n = 0
		for i = #pings, 1, -1 do
			local p = pings[i]
			local k = (t - p.at) / (p.me and 1.4 or 1.1)
			local car = p.key and self.cars[p.key]
			if k >= 1 or n >= 10 or (p.key and not (car and car.on and car.px)) or not mx then table.remove(pings, i) else
				n = n + 1
				local tx = self.pingTex[n]
				local x, y = mx, my
				if car then x, y = car.px, car.py end
				local size = p.me and (24 + 90 * k) or (8 + 26 * k)
				tx:ClearAllPoints()
				tx:SetPoint("CENTER", self.layer, "TOPLEFT", x, y)
				tx:SetSize(size, size)
				if p.me then tx:SetVertexColor(.35, .9, .45, 1 - k) else tx:SetVertexColor(.85, .85, .9, .8 * (1 - k)) end
				tx:Show()
			end
		end
		for i = n + 1, 10 do self.pingTex[i]:Hide() end
		-- coins after a fare of mine
		local c = 0
		for i = #coins_, 1, -1 do
			local e = coins_[i]
			local k = (t - e.at) / .9
			if k >= 1 or not mx then table.remove(coins_, i) elseif k >= 0 and c < 16 then
				c = c + 1
				local ct = self.coinTex[c]
				ct:ClearAllPoints()
				ct:SetPoint("CENTER", self.layer, "TOPLEFT", mx + math.cos(e.a) * e.v * k, my - 10 + math.sin(e.a) * e.v * k * .6 + 40 * k * k)
				ct:SetAlpha(1 - k)
				ct:Show()
			end
		end
		for i = c + 1, 16 do self.coinTex[i]:Hide() end
		-- my riders on their way in: from the map's top-left towards my spot, as the ride goes on
		local r = 0
		for key, j in pairs(journeys) do
			if j.lost and t - j.lost > 1 or j.doneAt and t - j.doneAt > 1.5 or t - j.at > 240 then journeys[key] = nil
			elseif mx and r < 4 then
				r = r + 1
				if j.castAt and j.goal < 1 then j.goal = math.min(.97, .4 + (t - j.castAt) / 10 * .57) end
				j.p = j.p + (j.goal - j.p) * math.min(1, el * 3)
				local sx, sy = mx - 70, my - 55
				local rt = self.riders[r]
				rt:ClearAllPoints()
				rt:SetPoint("CENTER", self.layer, "TOPLEFT", sx + (mx - sx) * j.p, sy + (my - sy) * j.p - math.sin(j.p * math.pi) * 18)
				local fade = j.lost and math.max(0, 1 - (t - j.lost)) or j.doneAt and math.max(0, 1 - (t - j.doneAt) / 1.5) or 1
				rt:SetVertexColor(j.lost and .9 or .35, j.lost and .35 or .9, j.lost and .35 or .45, fade)
				rt:Show()
			end
		end
		for i = r + 1, 4 do self.riders[i]:Hide() end
		-- the gold counter rolls up to what Wuber counted
		if self.goldTo then
			local shown = self.goldShown or self.goldTo
			if shown < self.goldTo then shown = math.min(self.goldTo, shown + math.max(1, (self.goldTo - shown) * el * 4)) end
			self.goldShown = shown
			self.gold:SetText(math.floor(shown / 10000))
		end
	end)
	f:SetScript("OnShow", place)
	f:Hide()
end

-- With every redraw of the HUD: the state, the words, the maps and pins
local drawFailed = false
local function radarDraw(m)
	NS.hereDraw(panel, m)
	judge(m)
	local st = STYLE[state] or STYLE.off
	panel.title:SetText(st[1])
	panel.title:SetTextColor(st[2][1], st[2][2], st[2][3])
	panel.why:SetText(why)
	panel.sub:SetText(sub)
	panel.streak:SetText(streak > 0 and ("x" .. mult .. "  " .. streak .. L[" in a row"]) or "")
	panel.streak:SetTextColor(st[2][1], st[2][2], st[2][3])
	local copper = earn and earn.shift and tonumber(earn.shift.copper)
	panel.goldTo = copper
	if not copper then panel.gold:SetText("-") end
	-- the maps: my continent big, the other small in the corner
	local cont, x, y = where(m.place)
	cont = cont or 0
	drawMap(panel.map, CONT_MAPS[cont])
	local other = cont == 0 and 1 or 0
	drawMap(panel.inset, CONT_MAPS[other])
	panel:SetHeight(panel.map:GetHeight() + 8 + 92)
	local MW, MH = panel.map:GetWidth(), panel.map:GetHeight()
	local IW, IH = panel.inset:GetWidth(), panel.inset:GetHeight()
	if x then
		panel.meX, panel.meY = x * MW, -y * MH
		panel.glow:ClearAllPoints()
		panel.glow:SetPoint("CENTER", panel.layer, "TOPLEFT", panel.meX, panel.meY)
		panel.pin:ClearAllPoints()
		panel.pin:SetPoint("BOTTOM", panel.layer, "TOPLEFT", panel.meX, panel.meY - 2)
		panel.glow:Show() panel.pin:Show()
	else
		panel.meX, panel.meY = nil, nil
		panel.glow:Hide() panel.pin:Hide()
	end
	-- the other drivers here: cars around my spot
	local seen, lo = {}, m.price
	for _, d in ipairs(m.rivals or {}) do
		if not d.quiet and not d.odd then
			seen[d.key] = true
			local c = panel.cars[d.key]
			if not c then
				c = { tex = tex(panel.layer, "car", 13, "OVERLAY"), a = angleOf(d.key) }
				panel.cars[d.key] = c
			end
			c.on = true
			c.r = (m.price and d.price < m.price) and 17 or 27
			local col = d.hurts and REDC or (d.soon or d.state == "busy") and AMBERC or d.state == "paused" and { .4, .4, .45 } or { .85, .85, .9 }
			c.tex:SetVertexColor(col[1], col[2], col[3], d.state == "paused" and .6 or 1)
			c.tex:Show()
		end
	end
	for key, c in pairs(panel.cars) do if not seen[key] then c.on = false c.tex:Hide() end end
	-- (2.27.0) the other places by supply and demand, price left out: the size is how busy a place is (rides an hour, all its
	-- drivers), the colour the rides an hour ONE more driver would get there against what one gets at my spot. Green: clearly
	-- more (too few drivers for its riders); amber: about the same; grey-blue: fewer (too many drivers). A place with too few
	-- drivers heard to say is a faint ring. The best three are named; a wanted place (riders, no driver) pulses. Hover: the figures.
	local here = m.places and m.places.here
	local mineEach = here and here.eachRides
	local rows = {}
	for _, row in ipairs(m.places and m.places.list or {}) do if not row.here and (row.seen or 0) >= 1 then rows[#rows + 1] = row end end
	table.sort(rows, function(a2, b2)
		if (a2.few and true or false) ~= (b2.few and true or false) then return not a2.few end
		return (a2.eachRides or 0) > (b2.eachRides or 0)
	end)
	local wanted = m.places and m.places.wanted
	if wanted then table.insert(rows, 1, { place = wanted.place, wanted = wanted }) end
	local used, named = 0, 0
	panel.wantedAt = nil
	for _, row in ipairs(rows) do
		local pc, px, py = where(row.place)
		if pc and used < 24 then
			used = used + 1
			local pin = panel.placePins[used]
			if not pin then
				pin = { dot = tex(panel.layer, "dot", 10, "ARTWORK"), halo = tex(panel.layer, "dot", 20, "BORDER"), ring = tex(panel.layer, "ringthin", 10, "ARTWORK"),
					label = K.label(panel.layer, "", "GameFontHighlightSmall") }
				pin.hit = CreateFrame("Frame", nil, panel.layer)
				pin.hit:EnableMouse(true)
				pin.hit:SetScript("OnEnter", function(self) if NS.placeTip then NS.placeTip(self, self.row, self.mine) end end)
				pin.hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
				panel.placePins[used] = pin
			end
			local W_, H_, ox, oy = MW, MH, 0, 0
			if pc ~= cont then W_, H_, ox, oy = IW, IH, MW - 4 - IW, -(MH - 4 - IH) end
			local cx, cy = ox + px * W_, oy - py * H_
			local ratio = (not row.wanted and not row.few and mineEach and mineEach > 0) and (row.eachRides or 0) / mineEach or nil
			local col = row.wanted and AMBERC or row.few and { .7, .68, .8 } or not ratio and { .85, .85, .9 }
				or ratio >= 1.25 and GREENC or ratio >= 0.8 and AMBERC or { .45, .55, .75 }
			local size = row.wanted and 12 or math.max(6, math.min(22, 4 + math.sqrt(row.rides or 0) * 1.7))
			if pc ~= cont then size = math.max(4, size * .55) end
			for _, t2 in ipairs({ pin.dot, pin.halo, pin.ring }) do t2:ClearAllPoints() t2:SetPoint("CENTER", panel.layer, "TOPLEFT", cx, cy) end
			if row.few then
				pin.dot:Hide() pin.halo:Hide()
				pin.ring:SetSize(size, size)
				pin.ring:SetVertexColor(col[1], col[2], col[3], .45)
				pin.ring:Show()
			else
				pin.ring:Hide()
				pin.dot:SetSize(size, size)
				pin.dot:SetVertexColor(col[1], col[2], col[3], .95)
				pin.dot:Show()
				local glowIt = row.wanted or (ratio and ratio >= 1.25)
				pin.halo:SetSize(size * 2.4, size * 2.4)
				pin.halo:SetVertexColor(col[1], col[2], col[3], .25)
				pin.halo:SetShown(glowIt and true or false)
			end
			if row.wanted and pc == cont then panel.wantedAt = { cx, cy } end
			pin.hit:ClearAllPoints()
			pin.hit:SetPoint("CENTER", panel.layer, "TOPLEFT", cx, cy)
			pin.hit:SetSize(math.max(14, size), math.max(14, size))
			pin.hit.row, pin.hit.mine = row, mineEach
			pin.hit:Show()
			local name = (row.wanted or (not row.few and pc == cont and named < 3))
			if name then
				if not row.wanted then named = named + 1 end
				pin.label:SetText(row.wanted and (L["Wanted: "] .. tostring(W.PlaceLabel(row.place)))
					or (tostring(W.PlaceLabel(row.place)) .. " · " .. math.floor((row.eachRides or 0) + .5) .. L["/driver"]))
				pin.label:SetTextColor(col[1], col[2], col[3])
				pin.label:ClearAllPoints()
				if cx + size / 2 + 3 + NS.wide(pin.label) > MW - 4 then pin.label:SetPoint("RIGHT", panel.layer, "TOPLEFT", cx - size / 2 - 3, cy) -- (no room on the right)
				else pin.label:SetPoint("LEFT", panel.layer, "TOPLEFT", cx + size / 2 + 3, cy) end
				pin.label:Show()
			else pin.label:Hide() end
		end
	end
	-- mine, beside my pin, to compare
	if not panel.hereLabel then panel.hereLabel = K.label(panel.layer, "", "GameFontHighlightSmall") end
	if panel.meX and mineEach then
		panel.hereLabel:SetText(L["you · "] .. math.floor(mineEach + .5) .. L["/driver"])
		panel.hereLabel:SetTextColor(1, 1, 1)
		panel.hereLabel:ClearAllPoints()
		panel.hereLabel:SetPoint("TOP", panel.layer, "TOPLEFT", panel.meX, panel.meY - 6)
		panel.hereLabel:Show()
	else panel.hereLabel:Hide() end
	for i = used + 1, #panel.placePins do local q = panel.placePins[i] q.dot:Hide() q.label:Hide() q.halo:Hide() q.ring:Hide() q.hit:Hide() end
	place()
end
-- (2.27.0) a place's figures, on hover
function NS.placeTip(owner, row, mineEach)
	if not row then return end
	local tip = GameTooltip
	tip:SetOwner(owner, "ANCHOR_RIGHT")
	tip:ClearLines()
	tip:AddLine(tostring(W.PlaceLabel(row.place)), 1, 1, 1)
	if row.wanted then
		local w = row.wanted
		tip:AddLine((L["%d %s offering %s, and no driver anywhere in that zone."]):format(w.riders or 1, (w.riders or 1) == 1 and L["rider is"] or L["riders are"], coins(w.low or 0)), AMBERC[1], AMBERC[2], AMBERC[3], true)
	else
		local function pair(a, b) tip:AddDoubleLine(a, b, .7, .7, .7, 1, 1, 1) end
		pair(L["Rides an hour (all drivers)"], math.floor((row.rides or 0) + .5))
		pair(L["Drivers there, on average"], ("%.1f"):format(row.drivers or 0))
		if row.few then
			tip:AddLine(L["Too few drivers heard there to say how it would go for one more."], .7, .7, .7, true)
		else
			pair(L["Rides an hour for one more driver"], math.floor((row.eachRides or 0) + .5))
			if mineEach then pair(L["For one driver at your spot"], math.floor(mineEach + .5)) end
		end
	end
	tip:AddLine(L["Price left out: riders against drivers only. The HUD hears places far off less well, so they can look quieter than they are."], .6, .6, .65, true)
	tip:Show()
end

function NS.radarDraw(m)
	if not (panel and panel:IsShown() and type(m) == "table") then return end
	local ok, err = pcall(radarDraw, m)
	if not ok and not drawFailed then -- (once to BugSack, not every second; the HUD carries on)
		drawFailed = true
		local h = geterrorhandler and geterrorhandler()
		if h then h(err) end
	end
end

function NS.toggleRadar(on)
	if not hud then return end
	if not panel then build() end
	if on == nil then on = not panel:IsShown() end
	WuberHudDB.radar = on and true or nil
	panel:SetShown(on)
	if on then NS.radarDraw(model) place() end
end
function NS.radarPlace() place() end
function NS.radarFrame() return panel end
NS._radarJudge = function(m) judge(m) return state, why, sub end -- (for tests)
end

---------------------------------------------------------------------------
-- (2.12.0) Chats: the whispers of this driving, by player, in one small panel beside the HUD, with a reply box.
--   Thank-yous are put aside by themselves (no unread mark); a message that mentions someone else ("my friend", "+1") is marked.
--   My own lines show whether I typed them or Wuber sent them for me ("auto"). A "Chat" tab on the HUD shows the unread count.
--   It reads the game's whisper events and sends only what I type in its box. WuberHudDB.chats keeps the last 12 hours.
-- And the trade check: gold far above what a rider owes (the fare, plus their BALLER tip if they pressed it) gets a red
-- warning on the trade window, before I accept. Words only: it never blocks the trade or presses anything.
-- (a function, not a do block: the file's main chunk is near Lua 5.1's 200 locals)
---------------------------------------------------------------------------
;(function()
local CW, ROWS_C, ROW_C, KEEP, MAX_LINES, MAX_CHATS = 300, 5, 17, 12 * 3600, 40, 40
local lastGroupTo, lastGroupAt = nil, 0 -- the chat my own party or raid lines go under: who I answered, or who spoke there last
local GROUP_FOR = 300                   -- s after which my party or raid line goes under nobody's chat
local OVER_TIMES, OVER_MIN = 3, 10000 -- the trade check: 3 times what is owed, and at least 1 gold more
local chatPanel, tabBtn, sel, handTill = nil, nil, nil, 0
local mainBtn = nil -- "Main window", beside the Chat tab: into the tablet

local function cdb()
	if type(WuberHudDB.chats) ~= "table" then WuberHudDB.chats = {} end
	return WuberHudDB.chats
end
local function txt(parent, justify, size)
	local fs = T and T.Text(parent, size or "caption", "white", justify, "medium") or NS.text(parent, justify)
	fs:SetWordWrap(false)
	return fs
end
local function rgbOf(k) local c = NS.colours[k] or NS.colours.w return c[1], c[2], c[3] end
local function btn(parent, w, h, words, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, h)
	if T then
		b.fill = T.PillFill(b, "raised", h, "BACKGROUND", 0)
		local over = T.PillFill(b, "white", h, "HIGHLIGHT", 0)
		over:SetColor("white", 0.14)
	else
		local bg = b:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.2, 0.2, 0.24, 1)
		b.bg = bg
	end
	b.label = txt(b, "CENTER")
	b.label:SetPoint("CENTER", 0, 0)
	b.label:SetText(words)
	b:SetScript("OnClick", onClick)
	return b
end
local function back(f)
	if T then
		T.Rounded(f, "accent", nil, "BACKGROUND", -8, 1)
		T.Rounded(f, "nightTop", nil, "BACKGROUND", -7)
	else
		local edge = f:CreateTexture(nil, "BACKGROUND", nil, -8)
		edge:SetAllPoints()
		edge:SetColorTexture(0.25, 0.25, 0.28, 0.9)
		local bg = f:CreateTexture(nil, "BACKGROUND", nil, -7)
		bg:SetPoint("TOPLEFT", 1, -1)
		bg:SetPoint("BOTTOMRIGHT", -1, 1)
		bg:SetColorTexture(0.05, 0.05, 0.07, 0.94)
	end
end

-- What kind of message: thanks (put aside), friend (mentions someone else), or plain.
local THANKS = { "^ty$", "^ty ", "^tyty", "^tyvm", "^tysm", "^thx", "^thnx", "^tnx", "^ta$", "^cheers", "^thank", "^many thanks", "^much appreciated", "^appreciate" }
local OTHERS = { "friend", "my mate", "buddy", "my wife", "husband", "partner", "brother", "sister", "guildie", "my alt", "another one", "2 of us",
	"two of us", "+1", "%f[%a]also%f[%A]", "%f[%a]too%f[%A]", "for my ", "one more" }
-- (2.19.1) Lines a rider's (or driver's) Wuber writes by itself: the booking whisper, its cancel, Wuber's own replies. Shown
-- greyed as "their Wuber" and never counted as new: Wuber answers them itself.
local AUTO = { "^wtb%s+summons?%s+to%s", "^sorry, i have to cancel %- thanks anyway", "^%[wuber%]", "^a wuber 4u:", "^wuber:",
	"^summoning%s.-please click the portal" } -- (2.25.1: a driver's Wuber announcing a summon in the group)
local function kindOf(x)
	local s = x:lower():gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("^%s+", "")
	for _, p in ipairs(AUTO) do if s:find(p) then return "auto" end end
	for _, p in ipairs(OTHERS) do if s:find(p) then return "friend" end end -- (first: "thanks, can you get my friend too")
	if #s <= 45 then
		for _, p in ipairs(THANKS) do if s:find(p) then return "thanks" end end
		if s:find("thank") or s:find("%f[%a]ty%f[%A]") then return "thanks" end
	end
	return "plain"
end

local function prune()
	local all, now, n = cdb(), time(), 0
	for _, c in pairs(all) do -- (2.25.1: my own Wuber's group announcements filed as a reply before this version go)
		if type(c) == "table" and type(c.lines) == "table" then
			for i = #c.lines, 1, -1 do
				local l = c.lines[i]
				if type(l) == "table" and l.d == "auto" and l.ch and tostring(l.x):lower():find("^summoning%s.-please click the portal") then table.remove(c.lines, i) end
			end
		end
	end
	for key, c in pairs(all) do
		if type(c) ~= "table" or type(c.lines) ~= "table" or now - (c.at or 0) > KEEP then all[key] = nil else n = n + 1 end
	end
	while n > MAX_CHATS do
		local oldest, at
		for key, c in pairs(all) do if not at or c.at < at then oldest, at = key, c.at end end
		all[oldest], n = nil, n - 1
	end
end

-- Chats, most pressing first: unread (marked ones before others), then the newest.
local function sorted()
	local out = {}
	for key, c in pairs(cdb()) do out[#out + 1] = { key = key, c = c } end
	table.sort(out, function(a, b)
		local ua, ub = (a.c.unread or 0) > 0, (b.c.unread or 0) > 0
		if ua ~= ub then return ua end
		if ua and (a.c.friend or false) ~= (b.c.friend or false) then return a.c.friend == true end
		return (a.c.at or 0) > (b.c.at or 0)
	end)
	return out
end
local function unread()
	local n, marked = 0, false
	for _, c in pairs(cdb()) do
		if (c.unread or 0) > 0 then n = n + 1; marked = marked or c.friend == true end
	end
	return n, marked
end

local draw -- (below)
-- ch: where it was said, "W" whisper (nil too), "P" party, "R" raid. A chat's `via` is where they last spoke to me.
local function add(name, dir, x, ch)
	if type(name) ~= "string" or name == "" or type(x) ~= "string" then return end
	local key = W.Key(name) or name:lower()
	local all = cdb()
	local c = all[key]
	if not c then c = { name = name, lines = {}, unread = 0 }; all[key] = c end
	local kind = dir == "in" and kindOf(x) or nil
	ch = (ch == "P" or ch == "R") and ch or nil
	c.lines[#c.lines + 1] = { t = time(), d = dir, x = x, k = kind, ch = ch }
	if dir == "in" then c.via, c.reply = ch, nil end -- (the reply goes where they last spoke, until I pick another)
	while #c.lines > MAX_LINES do table.remove(c.lines, 1) end
	c.at = time()
	local looking = chatPanel and chatPanel:IsShown() and sel == key
	if dir == "in" then
		local quiet = kind == "thanks" or kind == "auto"
		if not quiet and not looking then c.unread = (c.unread or 0) + 1 end
		if not quiet and NS.notify then NS.notify(kind == "friend" and "friend" or "chat") end
		if kind == "friend" then c.friend = true end
		if kind == "thanks" and (c.unread or 0) == 0 then c.friend = nil end
	elseif dir == "out" then
		c.unread, c.friend = 0, nil
	end
	prune()
	if draw then draw() end
end
NS.chatAdd = add

-- Where my reply to a chat goes: what I picked, else where they last spoke; party or raid only while I'm in one.
local function replyVia(c)
	local v = c.via
	if c.reply == false then v = nil elseif c.reply then v = c.reply end
	if v == "R" and not (type(IsInRaid) == "function" and IsInRaid()) then v = "P" end
	if v == "P" and not (type(IsInGroup) == "function" and IsInGroup()) then v = nil end
	return v
end
local VIA_WORDS = { P = L["Party"], R = L["Raid"] }
local function send(text)
	if not sel or type(text) ~= "string" or not text:find("%S") then return end
	local c = cdb()[sel]
	if not c then return end
	handTill = GetTime() + 2
	local fn = (type(C_ChatInfo) == "table" and C_ChatInfo.SendChatMessage) or SendChatMessage
	if type(fn) ~= "function" then return end
	local v = replyVia(c)
	if v then
		lastGroupTo = sel -- (my party or raid line is filed under this chat)
		pcall(fn, text, v == "R" and "RAID" or "PARTY")
	else
		pcall(fn, text, "WHISPER", nil, c.name)
	end
end

local function pick(key)
	sel = key
	local c = key and cdb()[key]
	if c then c.unread = 0 end
	draw()
end

-- The "Chat" tab on the HUD, with the unread count: above it, or under it when a panel is docked on top.
local function placeTab()
	if not tabBtn then return end
	tabBtn:ClearAllPoints()
	local top = (NS.logPanel and NS.logPanel() and NS.logSide(hud) == "top") or WuberHudDB.mapSide == "top" or WuberHudDB.chatSide == "top"
	if top then tabBtn:SetPoint("TOPRIGHT", hud, "BOTTOMRIGHT", -10, 2) else tabBtn:SetPoint("BOTTOMRIGHT", hud, "TOPRIGHT", -10, -2) end
end
local function chatSide()
	local s = WuberHudDB.chatSide
	if s == "left" or s == "right" or s == "top" or s == "bottom" then return s end
	return NS.logSide(hud) == "right" and "left" or "right" -- (by itself: the other side from the log)
end
function NS.chatPlace()
	placeTab()
	if NS.tabletOn and NS.tabletOn() then return NS.tabletLayout() end
	if not chatPanel then return end
	local side, log = chatSide(), NS.logPanel and NS.logPanel()
	NS.dock(chatPanel, (log and NS.logSide(hud) == side) and log or hud, side)
end

local function ago(t)
	local s = time() - t
	if s < 60 then return "now" elseif s < 3600 then return math.floor(s / 60) .. "m" end
	return math.floor(s / 3600) .. "h"
end

draw = function()
	if tabBtn then
		local n, marked = unread()
		tabBtn.label:SetText(n > 0 and (L["Chat "] .. n) or L["Chat"])
		tabBtn.label:SetTextColor(rgbOf(n > 0 and (marked and "a" or "r") or "w"))
		tabBtn:SetShown(hud and hud:IsShown() and not (NS.tabletOn and NS.tabletOn()))
		if mainBtn then mainBtn:SetShown(tabBtn:IsShown()) end
	end
	if not chatPanel or not chatPanel:IsShown() then return end
	local list = sorted()
	if not sel or not cdb()[sel] then sel = list[1] and list[1].key or nil end
	for i = 1, ROWS_C do
		local r, e = chatPanel.rows[i], list[i]
		r.key = e and e.key or nil
		r:SetShown(e ~= nil)
		if e then
			local c, last = e.c, e.c.lines[#e.c.lines]
			local un = (c.unread or 0) > 0
			r.dot:SetColorTexture(rgbOf(un and (c.friend and "a" or "r") or "x"))
			r.name:SetText(W.Short(c.name) .. (un and (" (" .. c.unread .. ")") or ""))
			r.name:SetTextColor(rgbOf(e.key == sel and "g" or "w"))
			local x = last and last.x or ""
			if last and last.d ~= "in" then x = (last.d == "auto" and L["auto: "] or last.d == "sys" and "" or L["you: "]) .. x end
			if last and last.ch then x = (last.ch == "R" and L["|cffff8000Raid|r "] or L["|cffaaaaffParty|r "]) .. x end
			r.snip:SetText(x)
			r.snip:SetTextColor(rgbOf((last and (last.k == "thanks" or last.k == "auto")) and "x" or c.friend and un and "a" or "x"))
			r.when:SetText(last and ago(last.t) or "")
			r.sel:SetShown(e.key == sel)
		end
	end
	local more = #list - ROWS_C
	chatPanel.more:SetText(more > 0 and ("+" .. more .. L[" more (oldest)"]) or "")
	local m = chatPanel.msgs
	m:Clear()
	local c = sel and cdb()[sel]
	chatPanel.who:SetText(c and (L["To "] .. W.Short(c.name)) or L["No whispers yet"])
	if c then
		for _, l in ipairs(c.lines) do
			local stamp = "|cff808080" .. date("%H:%M", l.t) .. "|r " .. (l.ch == "R" and L["|cffff8000[Raid]|r "] or l.ch == "P" and L["|cffaaaaff[Party]|r "] or "")
			if l.d == "in" and l.k == "auto" then
				m:AddMessage(stamp .. L["their Wuber: "] .. l.x, 0.5, 0.5, 0.55)
			elseif l.d == "in" then
				local k = l.k == "thanks" and "x" or l.k == "friend" and "a" or "w"
				local r, g, b = rgbOf(k)
				m:AddMessage(stamp .. l.x, r, g, b)
			elseif l.d == "out" then
				m:AddMessage(stamp .. L["|cff8fc8ffYou:|r "] .. l.x, 0.75, 0.85, 1)
			elseif l.d == "auto" then
				m:AddMessage(stamp .. L["auto: "] .. l.x, 0.5, 0.5, 0.55)
			else
				local r, g, b = rgbOf("r")
				m:AddMessage(stamp .. l.x, r, g, b)
			end
		end
	end
	chatPanel.box:SetShown(c ~= nil)
	chatPanel.via:SetShown(c ~= nil)
	if c then
		local v = replyVia(c)
		chatPanel.via.label:SetText(VIA_WORDS[v] or L["Whisper"])
		if v == "R" then chatPanel.via.label:SetTextColor(1, 0.5, 0) elseif v == "P" then chatPanel.via.label:SetTextColor(0.67, 0.67, 1) else chatPanel.via.label:SetTextColor(1, 0.5, 1) end
	end
end
NS.chatDraw = function() if draw then draw() end end
function NS.chatFrame() return chatPanel end
NS.chatUnread = function() return unread() end
function NS.chatSeen() if sel and cdb()[sel] then cdb()[sel].unread = 0 end end

function NS.toggleChat(on)
	if not chatPanel then return end
	if on == nil then on = not chatPanel:IsShown() end
	chatPanel:SetShown(on)
	WuberHudDB.chatOpen = on or nil
	if on and sel and cdb()[sel] then cdb()[sel].unread = 0 end
	NS.chatPlace()
	draw()
end

-- Puts aside every chat that ends in a thank-you, or has nothing unread, older than 2 minutes.
local function tidy()
	local all, now = cdb(), time()
	for key, c in pairs(all) do
		local last = c.lines[#c.lines]
		if (c.unread or 0) == 0 and (not last or now - last.t > 120 or last.k == "thanks") then all[key] = nil end
	end
	if sel and not all[sel] then sel = nil end
	draw()
end

-- (2.19.1) Saved chats from before: their unread count again, by the new rule (only lines a person wrote count).
local function recount()
	for _, c in pairs(cdb()) do
		if type(c.lines) == "table" then
			local n = 0
			for i = #c.lines, 1, -1 do
				local l = c.lines[i]
				if l.d == "out" then break end
				if l.d == "in" then
					if l.k ~= "auto" and type(l.x) == "string" then l.k = kindOf(l.x) end
					if l.k ~= "thanks" and l.k ~= "auto" then n = n + 1 end
				end
			end
			c.unread = math.min(c.unread or 0, n)
		end
	end
end
local function build()
	recount()
	local f = CreateFrame("Frame", "WuberHudChat", hud)
	chatPanel = f
	local listH = ROWS_C * ROW_C
	f:SetSize(CW, 8 + 20 + 4 + listH + 14 + 132 + 6 + 22 + 8)
	f.baseW, f.baseH = f:GetWidth(), f:GetHeight() -- (the tablet stretches it to fill its screen, and gives this back)
	f:EnableMouse(true)
	f:SetFrameStrata(hud:GetFrameStrata())
	back(f)
	local head = txt(f, "LEFT", "sub")
	head:SetPoint("TOPLEFT", 10, -10)
	head:SetText(L["Chats"])
	local close = btn(f, 22, 18, "x", function() NS.toggleChat(false) end)
	close:SetPoint("TOPRIGHT", -8, -8)
	f.close = close
	local clear = btn(f, 84, 18, L["Clear read"], tidy)
	clear:SetPoint("TOPRIGHT", close, "TOPLEFT", -4, 0)
	clear:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(L["Clear read"])
		GameTooltip:AddLine(L["Removes chats with nothing unread that ended in a thank-you or went quiet 2 minutes ago. Right-click a name to remove that one."], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	clear:SetScript("OnLeave", function() GameTooltip:Hide() end)
	f.rows = {}
	for i = 1, ROWS_C do
		local r = CreateFrame("Button", nil, f)
		r:SetPoint("TOPLEFT", 8, -(32 + ROW_C * (i - 1)))
		r:SetPoint("RIGHT", f, "RIGHT", -8, 0)
		r:SetHeight(ROW_C)
		r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		r.sel = r:CreateTexture(nil, "BACKGROUND", nil, 1)
		r.sel:SetAllPoints()
		r.sel:SetColorTexture(1, 1, 1, 0.07)
		local hl = r:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.05)
		r.dot = r:CreateTexture(nil, "ARTWORK")
		r.dot:SetSize(6, 6)
		r.dot:SetPoint("LEFT", 4, 0)
		r.name = txt(r, "LEFT")
		r.name:SetPoint("LEFT", 14, 0)
		r.name:SetWidth(96)
		r.when = txt(r, "RIGHT")
		r.when:SetPoint("RIGHT", -4, 0)
		r.when:SetWidth(32)
		r.snip = txt(r, "LEFT")
		r.snip:SetPoint("LEFT", 112, 0)
		r.snip:SetPoint("RIGHT", r.when, "LEFT", -4, 0)
		r:SetScript("OnClick", function(self, button)
			if not self.key then return end
			if button == "RightButton" then
				cdb()[self.key] = nil
				if sel == self.key then sel = nil end
				draw()
			else
				pick(self.key)
			end
		end)
		f.rows[i] = r
	end
	f.more = txt(f, "LEFT")
	f.more:SetPoint("TOPLEFT", 12, -(32 + listH))
	f.more:SetTextColor(rgbOf("x"))
	f.who = txt(f, "RIGHT")
	f.who:SetPoint("TOPRIGHT", -12, -(32 + listH))
	f.who:SetTextColor(rgbOf("x"))
	local line = f:CreateTexture(nil, "ARTWORK")
	line:SetPoint("TOPLEFT", 10, -(32 + listH + 14))
	line:SetPoint("TOPRIGHT", -10, -(32 + listH + 14))
	line:SetHeight(1)
	line:SetColorTexture(1, 1, 1, 0.12)
	local m = CreateFrame("ScrollingMessageFrame", nil, f)
	f.msgs = m
	m:SetPoint("TOPLEFT", 10, -(32 + listH + 18))
	m:SetPoint("BOTTOMRIGHT", -10, 8 + 22 + 6)
	m:SetFontObject(GameFontHighlightSmall)
	m:SetJustifyH("LEFT")
	m:SetFading(false)
	m:SetMaxLines(MAX_LINES + 5)
	m:SetInsertMode("BOTTOM")
	m:EnableMouseWheel(true)
	m:SetScript("OnMouseWheel", function(self, delta) if delta > 0 then self:ScrollUp() else self:ScrollDown() end end)
	local box = CreateFrame("EditBox", nil, f)
	f.box = box
	box:SetPoint("BOTTOMLEFT", 70, 8)
	box:SetPoint("BOTTOMRIGHT", -10, 8)
	box:SetHeight(22)
	f.via = btn(f, 56, 22, L["Whisper"], function()
		local c = sel and cdb()[sel]
		if not c then return end
		local now = replyVia(c)
		local group = (type(IsInRaid) == "function" and IsInRaid()) and "R" or "P"
		c.reply = (not now) and group or false -- (false: a whisper, even when they spoke in the group)
		draw()
	end)
	f.via:SetPoint("BOTTOMLEFT", 10, 8)
	f.via:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(L["Reply in"])
		GameTooltip:AddLine(L["Where your reply goes: a whisper, or party or raid chat. It starts as wherever they last spoke to you. Click to switch."], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	f.via:SetScript("OnLeave", function() GameTooltip:Hide() end)
	box:SetAutoFocus(false)
	box:SetFontObject(ChatFontNormal or GameFontHighlightSmall)
	box:SetTextInsets(6, 6, 0, 0)
	box:SetMaxLetters(255)
	local bbg = box:CreateTexture(nil, "BACKGROUND")
	bbg:SetAllPoints()
	bbg:SetColorTexture(0, 0, 0, 0.5)
	local hint = txt(box, "LEFT")
	hint:SetPoint("LEFT", 6, 0)
	hint:SetText(L["Type a reply, Enter sends"])
	hint:SetTextColor(0.5, 0.5, 0.55)
	box:SetScript("OnTextChanged", function(self) hint:SetShown(self:GetText() == "" and not self:HasFocus()) end)
	box:SetScript("OnEditFocusGained", function() hint:Hide() end)
	box:SetScript("OnEditFocusLost", function(self) hint:SetShown(self:GetText() == "") end)
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEnterPressed", function(self)
		send(self:GetText())
		self:SetText("")
		self:ClearFocus()
	end)
	f:Hide()

	tabBtn = btn(hud, 58, 18, L["Chat"], function() NS.toggleChat() end)
	mainBtn = btn(hud, 86, 18, L["Main window"], function() if NS.setTablet then NS.setTablet(true) end end)
	mainBtn:SetFrameLevel((hud:GetFrameLevel() or 1) + 10)
	mainBtn:SetPoint("RIGHT", tabBtn, "LEFT", -4, 0)
	mainBtn:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(L["Main window"])
		GameTooltip:AddLine(L["The tablet: the HUD with the map, log and chats in one screen. Compact in its dock comes back to this."], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	mainBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
	tabBtn:SetFrameLevel((hud:GetFrameLevel() or 1) + 10)
	tabBtn:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(L["Chats"])
		GameTooltip:AddLine(L["Your whispers by player, with a reply box. Red: unread. Amber: mentions someone else (a friend, +1)."], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	tabBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
	hud:HookScript("OnShow", function() draw() end)
	hud:HookScript("OnHide", function() if tabBtn then tabBtn:Hide() end if mainBtn then mainBtn:Hide() end end)
	NS.chatPlace()
	if WuberHudDB.chatOpen then NS.toggleChat(true) end
	draw()
end

---------------------------------------------------------------------------
-- The trade check
---------------------------------------------------------------------------
local warn, alert, okFor = nil, nil, nil -- the warning frame; what it says now { name, money, owed, tip, due, typo }; money I said was fine

local function owedNow()
	local DR = W.Drive
	local t = type(DR) == "table" and DR.trade
	if type(t) ~= "table" or not t.key or type(DR.customers) ~= "table" then return nil end
	local c = DR.customers[t.key]
	if type(c) ~= "table" or c.gifted then return nil end
	local due = tonumber(NS.call("Due", DR.Due, c)) or 0
	local tip = c.baller and (tonumber(c.ballerTip) or W.BALLER_TIP or 50000) or 0
	local money = (type(GetTargetTradeMoney) == "function" and tonumber(GetTargetTradeMoney())) or tonumber(t.money) or 0
	return c.name or t.name or "?", money, due, tip
end

local function buildWarn()
	local f = CreateFrame("Frame", "WuberHudTradeCheck", UIParent)
	warn = f
	f:SetSize(330, 104)
	f:SetFrameStrata("DIALOG")
	f:SetClampedToScreen(true)
	local edge = f:CreateTexture(nil, "BACKGROUND", nil, -8)
	edge:SetAllPoints()
	edge:SetColorTexture(0.85, 0.15, 0.15, 1)
	local bg = f:CreateTexture(nil, "BACKGROUND", nil, -7)
	bg:SetPoint("TOPLEFT", 2, -2)
	bg:SetPoint("BOTTOMRIGHT", -2, 2)
	bg:SetColorTexture(0.1, 0.03, 0.03, 0.96)
	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	f.title:SetPoint("TOP", 0, -8)
	f.title:SetTextColor(1, 0.35, 0.3)
	f.title:SetText(L["CHECK THE GOLD BEFORE YOU ACCEPT"])
	f.body = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.body:SetPoint("TOP", 0, -30)
	f.body:SetWidth(310)
	f.body:SetJustifyH("CENTER")
	f.body:SetWordWrap(true)
	local ask = btn(f, 150, 20, L["Ask them in a whisper"], function()
		if not alert then return end
		handTill = GetTime() + 2
		local fn = (type(C_ChatInfo) == "table" and C_ChatInfo.SendChatMessage) or SendChatMessage
		local line = ("Hi! You've put %s in the trade, but your fare is %s. Did you mean that much? No worries either way :)")
			:format(W.Money(alert.money), W.Money(alert.owed))
		if type(fn) == "function" then pcall(fn, line, "WHISPER", nil, alert.name) end
	end)
	ask:SetPoint("BOTTOMLEFT", 10, 8)
	local fine = btn(f, 150, 20, L["It's a tip, all good"], function()
		if alert then okFor = alert.money end
		f:Hide()
	end)
	fine:SetPoint("BOTTOMRIGHT", -10, 8)
	f:Hide()
end

local function place()
	warn:ClearAllPoints()
	if TradeFrame and TradeFrame:IsShown() then
		warn:SetPoint("BOTTOM", TradeFrame, "TOP", 0, 4)
	else
		warn:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
	end
end

local function check()
	local name, money, due, tip = owedNow()
	local owed = name and due + tip
	if not name or owed <= 0 or money < owed * OVER_TIMES or money - owed < OVER_MIN or money == okFor then
		alert = nil
		if warn then warn:Hide() end
		return
	end
	local fresh = not alert or alert.money ~= money
	local typo = due > 0 and (money == due * 100 or money == owed * 100 or money == due * 10000)
	alert = { name = name, money = money, owed = owed, tip = tip, due = due, typo = typo }
	if not warn then buildWarn() end
	warn.body:SetText((L["%s offers |cffffd100%s|r.\nTheir fare is %s%s.\n%s"]):format(W.Short(name), W.Money(money), W.Money(due),
		tip > 0 and (L[" plus a "] .. W.Money(tip) .. L[" BALLER tip"]) or L[", and they didn't press BALLER"],
		typo and L["That's 100 times it: gold typed for silver?"] or L["Far more than they owe: a tip, or a typo?"]))
	place()
	warn:Show()
	if fresh then
		if type(PlaySound) == "function" then pcall(PlaySound, (type(SOUNDKIT) == "table" and SOUNDKIT.RAID_WARNING) or 8959, "Master") end
		if NS.logWrite then NS.logWrite("mine", "r", (L["Check the trade: %s offers %s for a %s fare"]):format(W.ShowName(name, "rider"), W.Money(money), W.Money(owed))) end
		add(name, "sys", (L["Trade check: offered %s, owes %s"]):format(W.Money(money), W.Money(owed)))
		if NS.notify then NS.notify("alert") end
	end
end
-- For the Companion's card on the other screen: the warning in a few words, or nil.
function NS.tradeAlert()
	if not alert then return nil end
	return (L["Check the trade: %s from %s (owes %s)"]):format(W.Money(alert.money), W.Short(alert.name), W.Money(alert.owed))
end

---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
local GROUP = { CHAT_MSG_PARTY = "P", CHAT_MSG_PARTY_LEADER = "P", CHAT_MSG_RAID = "R", CHAT_MSG_RAID_LEADER = "R", CHAT_MSG_RAID_WARNING = "R" }
for _, e in ipairs({ "PLAYER_LOGIN", "CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM", "TRADE_SHOW", "TRADE_MONEY_CHANGED",
	"TRADE_ACCEPT_UPDATE", "TRADE_CLOSED" }) do ev:RegisterEvent(e) end
for e in pairs(GROUP) do ev:RegisterEvent(e) end
local function isMe(name)
	local me = type(UnitName) == "function" and UnitName("player")
	return name == me or W.Key(name) == W.myKey or (me and name:match("^([^%-]+)") == me)
end
ev:SetScript("OnEvent", function(_, e, a, b)
	if e == "PLAYER_LOGIN" then
		C_Timer.After(0.5, function()
			if not hud then return end
			prune()
			local ok, why = pcall(build)
			if not ok then say(L["The Chats panel couldn't start: "] .. tostring(why)) end
		end)
		if type(hooksecurefunc) == "function" and type(ChatEdit_SendText) == "function" then
			hooksecurefunc("ChatEdit_SendText", function(box)
				local t = box and box.GetAttribute and box:GetAttribute("chatType")
				if t == "WHISPER" or t == "PARTY" or t == "RAID" or t == "RAID_WARNING" then handTill = GetTime() + 2 end
			end)
		end
		return
	end
	if GROUP[e] then
		local name, x = W.Plain(b), W.Plain(a)
		if type(name) ~= "string" or name == "" or type(x) ~= "string" then return end
		-- (2.25.1) In the group my own Wuber talks too ("Summoning Pancake, please click the portal!"), and so do my crew's
		-- windows: none of that is a conversation, so it stays out of Chats. Only what I type myself goes in, under the chat I
		-- answered (or the one who spoke there last, if that was lately).
		local DR = W.Drive
		local crew = type(DR) == "table" and type(DR.IsCrewKey) == "function" and pcall(DR.IsCrewKey, W.Key(name)) and DR.IsCrewKey(W.Key(name)) == true
		if isMe(name) then
			if GetTime() < handTill and lastGroupTo and GetTime() - lastGroupAt < GROUP_FOR and cdb()[lastGroupTo] then
				add(cdb()[lastGroupTo].name, "out", x, GROUP[e])
				lastGroupAt = GetTime()
			end
		elseif crew then
			return
		else
			add(name, "in", x, GROUP[e])
			lastGroupTo, lastGroupAt = W.Key(name) or name:lower(), GetTime()
		end
	elseif e == "CHAT_MSG_WHISPER" then
		add(W.Plain(b), "in", W.Plain(a))
	elseif e == "CHAT_MSG_WHISPER_INFORM" then
		add(W.Plain(b), GetTime() < handTill and "out" or "auto", W.Plain(a))
	elseif e == "TRADE_CLOSED" then
		alert, okFor = nil, nil
		if warn then warn:Hide() end
	else
		C_Timer.After(0.1, function() pcall(check) end) -- (after Wuber has read the trade)
	end
end)
end)()

---------------------------------------------------------------------------
-- (2.58.0) The walkout, told as it happens: where the riders of this HUD are, on a stage. The Traffic page of the crew view, and of any driver who
-- chose it (WuberHudDB.stage). The tunnel is the summoning portal: it wakes while somebody is being summoned. Who lands comes out of it in
-- person, down the ramp, and waits on the stage until they've paid (SLOTS at a time); then a pose (coins for a tip) and off into the city.
--   The screen along the bottom: the one thing to know now. The screens on the wall: everyone on the way, once there are two or more.
--   NS.walkoutArrive{ key, name, model, bio }: they landed. NS.walkoutAdd{ key, name, model, bio, copper, tip }: they paid.
--   NS.walkoutLay(page, top, height): the page lays the stage out each second and shows it. NS.riders(): everyone on the way, furthest along first.
--   /wuhud walkout: a rehearsal with your own character.
-- Only drawn on your own screen: nothing is sent.
---------------------------------------------------------------------------
;(function()
local MEDIA = "Interface\\AddOns\\WuberHud\\Media\\"
local WALK, CHEER, OFF = 3.4, 2.4, 1.5             -- s: down the ramp, the pose, off the stage
local STALE, UNPAID, FRESH = 40, 300, 5            -- s: a payment this old isn't played; who never pays leaves the stage; "just arrived"
local BACK, DOOR, MARK = 0.34, 0.45, 0.31          -- how big they are at the door; where their feet are (part of the height): at the door, on the stage
local SLOTS = { { 0.5, 1, 0 }, { 0.37, 0.84, 0.05 }, { 0.63, 0.84, 0.05 } } -- across, size, a little further back
local LAMPS, LAMP_Y = { 0.12, 0.28, 0.72, 0.88 }, 0.12
local POSES = { 66, 68, 82, 69, 70 }               -- wave, cheer, flex, dance, laugh
local GOLD, WHITE, SOFT, VIOLET = { 1, 0.82, 0.3 }, { 1, 1, 1 }, { 0.72, 0.68, 0.84 }, { 0.66, 0.46, 1 }
local GREEN, AMBER, BLUE = { 0.36, 0.9, 0.45 }, { 1, 0.7, 0.3 }, { 0.5, 0.75, 1 }
local st, actors, early, demoTill, demoFrom = nil, {}, {}, 0, nil

local function tex(file, layer, sub, add)
	local t = st:CreateTexture(nil, layer, nil, sub or 0)
	t:SetTexture(MEDIA .. file, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	if add then t:SetBlendMode("ADD") end
	return t
end
local function words(size, justify, weight)
	local T = NS.theme and NS.theme()
	local fs = T and T.Text(st.top, size, "white", justify, weight or "bold") or NS.text(st.top, justify)
	fs:SetWordWrap(false)
	return fs
end
-- a picture turned inside a flat oval
local function turn(t, a)
	local c, s = math.cos(a) * 0.707, math.sin(a) * 0.707
	t:SetTexCoord(0.5 - c - s, 0.5 - c + s, 0.5 - c + s, 0.5 + c + s, 0.5 + c - s, 0.5 - c - s, 0.5 + c + s, 0.5 + c - s)
end
local function ease(k) k = math.max(0, math.min(1, k)) return k * k * (3 - 2 * k) end
local function paint(t, c) t:SetVertexColor(c[1], c[2], c[3]) end
local function write(fs, text, c) fs:SetText(text) fs:SetTextColor(c[1], c[2], c[3]) end
local function since(s) s = math.max(0, math.floor(s)) return ("%d:%02d"):format(math.floor(s / 60), s % 60) end

-- "Level 60 Night Elf Druid", while they're in the group
function NS.riderBio(unit)
	if not unit or not (UnitExists and UnitExists(unit)) then return nil end
	local level, race, class, file = tonumber(UnitLevel and UnitLevel(unit)) or 0, UnitRace and UnitRace(unit), nil, nil
	if UnitClass then class, file = UnitClass(unit) end
	local out = (level > 0 and (L["Level %d"]):format(level) or "") .. (type(race) == "string" and " " .. race or "") .. (type(class) == "string" and " " .. class or "")
	local c = type(RAID_CLASS_COLORS) == "table" and file and RAID_CLASS_COLORS[file]
	return { words = (out:gsub("^%s+", "")), colour = type(c) == "table" and { c.r, c.g, c.b } or nil }
end

---------------------------------------------------------------------------
-- Who is where, from Wuber's list
---------------------------------------------------------------------------
local RANK = { summoning = 6, waiting = 5, arrived = 4, joined = 3, invited = 2, queued = 1 }
local function full(name) return tostring(W.Full and W.Full(name) or name) end
local function customers() return type(W.Drive) == "table" and type(W.Drive.customers) == "table" and W.Drive.customers or {} end
function NS.riders()
	local out = {}
	for key, c in pairs(customers()) do
		if type(c) == "table" and not c.crewRide and RANK[c.state] and type(c.name) == "string" then
			out[#out + 1] = { key = W.Key and W.Key(c.name) or key, name = c.name, state = c.state, at = tonumber(c.at), rank = RANK[c.state], c = c }
		end
	end
	table.sort(out, function(a, b)
		if a.rank ~= b.rank then return a.rank > b.rank end
		if (a.at or 0) ~= (b.at or 0) then return (a.at or 0) < (b.at or 0) end
		return a.key < b.key
	end)
	return out
end
local function due(c)
	local d = type(W.Drive) == "table" and type(W.Drive.Due) == "function" and select(2, pcall(W.Drive.Due, c))
	if type(d) == "number" then return d end
	return c.gifted and 0 or math.max(0, (tonumber(c.price) or 0) - (tonumber(c.paid) or 0))
end
-- what the screens say of them: short (on the wall), long (along the bottom), colour
local function say(r, now)
	local s, t = r.state, r.at and since(now - r.at) or nil
	if s == "summoning" then return L["summoning"], L["SUMMONING NOW"], VIOLET end
	if s == "waiting" then return t and (L["has summon %s"]):format(t) or L["has summon"], L["SUMMON SENT, THEY HAVE TO ACCEPT IT"], AMBER end
	if s == "arrived" then
		local d = due(r.c)
		if d > 0 then return (L["owes %s"]):format(NS.coins(d)), L["HERE, WAITING TO PAY"], GOLD end
		return L["here"], L["HERE"], GREEN
	end
	if s == "joined" then return L["in your group"], L["NEXT UP"], BLUE end
	if s == "invited" then return L["invited"], L["INVITED, NOT IN YOUR GROUP YET"], SOFT end
	return L["asked"], L["ASKED FOR A RIDE"], SOFT
end

---------------------------------------------------------------------------
-- Who is on the stage: { key, name, model, guid, bio, slot, from (they step out of the portal), paidAt, goneAt, copper, tip }
---------------------------------------------------------------------------
local function find(key) for _, a in ipairs(actors) do if a.key == key and not a.goneAt then return a end end end
local function enter(e, now)
	e.key = e.key or W.Key and W.Key(e.name) or e.name
	e.at, e.guid, e.pose = now, e.model and e.model.guid, POSES[math.random(#POSES)]
	actors[#actors + 1] = e
	while #actors > 12 do
		if actors[1].model and st then actors[1].model:Hide() end
		table.remove(actors, 1)
	end
	return e
end
function NS.walkoutArrive(e)
	if type(e) ~= "table" or type(e.name) ~= "string" then return end
	local now = GetTime()
	e.key = e.key or W.Key and W.Key(e.name) or e.name
	if find(e.key) then return end
	local a, p = enter(e, now), early[e.key]
	early[e.key] = nil
	if p and now - p.at < 600 then a.paid, a.copper, a.tip = now, p.copper, p.tip end -- (paid before they were here)
end
function NS.walkoutAdd(e)
	if type(e) ~= "table" or type(e.name) ~= "string" then return false end
	local now = GetTime()
	local key = e.key or W.Key and W.Key(e.name) or e.name
	local c = customers()[key]
	if type(c) == "table" and (c.state == "summoning" or c.state == "waiting" or c.state == "joined" or c.state == "invited" or c.state == "queued") then
		early[key] = { at = now, copper = e.copper, tip = e.tip }
		return true
	end
	if type(c) == "table" and c.state == "arrived" and due(c) > 0 then return true end -- (only part of it: they stay where they are)
	local a = find(key) or enter(e, now)
	a.paid, a.copper, a.tip = a.paid or now, e.copper or a.copper, e.tip or a.tip
	return true
end
function NS.walkoutOn() return GetTime() < demoTill end
function NS.walkoutTry()
	if NS.toggleTraffic then NS.toggleTraffic(true) end
	local now = GetTime()
	demoFrom, demoTill = now, now + 16
	for i = #actors, 1, -1 do if actors[i].test then if actors[i].model then actors[i].model:Hide() end table.remove(actors, i) end end
	local a = enter({ key = "?test", name = full(W.Me and W.Me() or UnitName("player") or "?"), model = NS.trafficModel and NS.trafficModel("player"), bio = NS.riderBio("player"), test = true, tip = true }, now + 3)
	a.paid = now + 9
	NS.say(L["The walkout plays on the tablet's Traffic page."])
end

---------------------------------------------------------------------------
-- The stage
---------------------------------------------------------------------------
local function build(page)
	st = CreateFrame("Frame", nil, page)
	st:Hide()
	if st.SetClipsChildren then st:SetClipsChildren(true) end
	st.art = tex("st_arena", "BACKGROUND", 0)
	st.art:SetAllPoints()
	st.portal = tex("st_vortex", "BORDER", 1, true)
	st.portal2 = tex("st_vortex2", "BORDER", 2, true)
	st.door = tex("st_glow", "BORDER", 3, true)
	st.spots = {}
	for i = 1, #LAMPS do st.spots[i] = tex("st_beam", "ARTWORK", 1, true) st.spots[i].seed = i * 1.9 end
	st.flash = {} -- the crowd's phones
	for i = 1, 14 do st.flash[i] = tex("st_glow", "ARTWORK", 2, true) st.flash[i]:SetSize(16, 16) st.flash[i]:SetAlpha(0) st.flash[i].next = math.random() * 3 st.flash[i].at = -9 end
	st.rim = tex("tb_pad", "ARTWORK", 3, true)
	st.men = {}
	for i = 1, #SLOTS do
		st.men[i] = { pool = tex("st_glow", "ARTWORK", 4, true), flat = tex("tb_person", "ARTWORK", 7) }
		st.men[i].pool:SetAlpha(0) st.men[i].flat:SetAlpha(0)
	end
	-- over the 3D figures: the burst at the portal, coins and words
	st.top = CreateFrame("Frame", nil, st)
	st.top:SetAllPoints()
	local function over(file, sub) local t = st.top:CreateTexture(nil, "ARTWORK", nil, sub) t:SetTexture(MEDIA .. file) t:SetBlendMode("ADD") t:SetAlpha(0) return t end
	st.burst, st.bits = over("st_glow", 2), {}
	for i = 1, 16 do st.bits[i] = over("tb_star", 3) st.bits[i].seed = (i * 0.618 + i * i * 0.013) % 1 end
	st.coins = {} -- (2.56.0) a tip: coins burst out of them
	for i = 1, 44 do
		local c = st.top:CreateTexture(nil, "ARTWORK", nil, 3)
		c:SetTexture(MEDIA .. "st_coin")
		c:SetAlpha(0)
		st.coins[i] = c
	end
	st.shine = over("st_glow", 2)
	paint(st.shine, GOLD)
	-- the screens on the wall
	st.cards, st.seats = {}, {}
	for i = 1, 6 do
		local k = { bg = st.top:CreateTexture(nil, "ARTWORK", nil, 4), edge = st.top:CreateTexture(nil, "ARTWORK", nil, 5), name = words("caption", "LEFT"), what = words("caption", "LEFT", "medium") }
		k.bg:SetColorTexture(0.05, 0.03, 0.12, 0.86)
		k.bg:SetSize(118, 32)
		k.edge:SetSize(2, 24)
		k.edge:SetPoint("LEFT", k.bg, "LEFT", 4, 0)
		k.name:SetPoint("TOPLEFT", k.bg, "TOPLEFT", 11, -4)
		k.what:SetPoint("BOTTOMLEFT", k.bg, "BOTTOMLEFT", 11, 4)
		k.name:SetWidth(104)
		k.what:SetWidth(104)
		st.cards[i] = k
	end
	st.plate = st.top:CreateTexture(nil, "ARTWORK", nil, 4)
	st.plate:SetColorTexture(0.05, 0.03, 0.12, 0.82)
	st.bar = st.top:CreateTexture(nil, "ARTWORK", nil, 5)
	st.bar:SetSize(3, 38)
	st.kicker, st.name, st.sub, st.pay = words("caption", "LEFT"), words("title", "LEFT"), words("caption", "RIGHT", "medium"), words("title", "RIGHT")
	st:SetScript("OnUpdate", function() local ok, why = pcall(st.draw) if not ok and not st.told then st.told = true geterrorhandler()("Wuber HUD walkout: " .. tostring(why)) end end)
	st:SetScript("OnHide", function() for _, a in ipairs(actors) do if a.model then a.model:Hide() end end end)
end

-- the cast moves on: who gets a place on the stage, who leaves it. Returns whether somebody is at the door right now
local function direct(now)
	local taken = {}
	for i = #actors, 1, -1 do
		local a = actors[i]
		-- (a model frame is used again for a later rider: never somebody else under this name)
		if a.model and a.model.guid ~= a.guid then a.model = nil end
		if a.from then
			local c = not a.test and customers()[a.key]
			if not a.paid and not a.goneAt and not a.test then
				if type(c) == "table" and (c.state == "paid" or c.state == "done") then -- (nothing to pay, or told late)
					a.over = a.over or now
					if now - a.over > 1.5 then a.paid = now end
				elseif type(c) ~= "table" or c.state ~= "arrived" then
					a.lost = a.lost or now
					if now - a.lost > 3 then a.goneAt = now end
				else a.lost = nil end
				if now - a.from > UNPAID then a.goneAt = a.goneAt or now end
			end
			if a.paid and not a.cheer and now - a.paid > STALE then a.goneAt = a.goneAt or now end -- (paid while this page was closed)
			if a.paid and not a.cheer and not a.goneAt then a.cheer = math.max(a.paid, now, a.from + WALK + 0.2) end
			if a.cheer and not a.goneAt and now > a.cheer + CHEER then a.goneAt = now end
			if a.goneAt and now > a.goneAt + OFF then
				if a.model then a.model:Hide() end
				table.remove(actors, i)
			else taken[a.slot] = true end
		end
	end
	for i = 1, #actors do
		local a = actors[i]
		if a and not a.from and now >= a.at then
			local loading = a.model and now - a.at < 1.5 and NS.trafficEmpty and NS.trafficEmpty(a.model)
			local slot = not taken[1] and 1 or not taken[2] and 2 or not taken[3] and 3 or nil
			if a.paid and now - a.paid > STALE then
				if a.model then a.model:Hide() end
				table.remove(actors, i)
				break -- (the rest next time round)
			elseif slot and not loading then
				if a.model and NS.trafficEmpty and NS.trafficEmpty(a.model) then a.model = nil end -- (nothing loaded in it: the small figure walks)
				a.slot, a.from, taken[slot] = slot, now, true
				if a.model then
					a.model:SetParent(st)
					a.model:SetFrameLevel(st:GetFrameLevel() + (slot == 1 and 4 or 3))
					a.model.anim = nil
				end
			end
		end
	end
end

-- one rider, where they are right now. Returns where their feet are and how tall they are
local function play(a, now, w, h)
	local place, man = SLOTS[a.slot], st.men[a.slot]
	local t = now - a.from
	local u = math.max(0, math.min(1, t / WALK))
	local size = BACK / (BACK + (1 - BACK) * (1 - u)) -- (as somebody walking up to you grows: slowly at first)
	local near = (size - BACK) / (1 - BACK)
	local out = a.goneAt and ease((now - a.goneAt) / OFF) or 0
	local x = w * (0.5 + (place[1] - 0.5) * near)
	local feet = h * (DOOR + (MARK + place[3] - DOOR) * near) - h * 0.10 * out
	local tall = h * 0.64 * size * (1 + (place[2] - 1) * near) * (1 + 0.3 * out)
	local seen = math.min(ease(t / 0.5), 1 - ease((out - 0.35) / 0.65))
	if a.model then
		local md = a.model
		local function anim(n) if md.anim ~= n then md.anim = n pcall(md.SetAnimation, md, n) end end
		md:ClearAllPoints()
		md:SetSize(tall * 0.78, tall)
		md:SetPoint("BOTTOM", st, "BOTTOMLEFT", x, feet - tall * 0.06)
		md:SetAlpha(seen)
		if not md:IsShown() then md:Show() end
		pcall(md.SetFacing, md, 0)
		anim((u < 1 or a.goneAt) and 4 or a.cheer and now >= a.cheer and a.pose or 0)
	else
		local c = a.bio and a.bio.colour or GOLD
		man.flat:ClearAllPoints()
		man.flat:SetSize(tall * 0.62, tall * 0.8)
		man.flat:SetPoint("BOTTOM", st, "BOTTOMLEFT", x, feet + ((u < 1 or a.goneAt) and math.abs(math.sin(t * 7)) * 4 * size or 0))
		paint(man.flat, c)
	end
	man.flat:SetAlpha(a.model and 0 or seen)
	man.pool:ClearAllPoints()
	man.pool:SetPoint("CENTER", st, "BOTTOMLEFT", x, feet)
	man.pool:SetSize(w * 0.3 * size + 20, h * 0.14 * size + 8)
	man.pool:SetAlpha(0.25 * seen)
	return x, feet, tall
end

local function drawCoins(a, x, feet, tall, now, w, h)
	local t = a and now - a.cheer
	if a and st.coinsOf ~= a then
		st.coinsOf = a
		for i, c in ipairs(st.coins) do -- two bursts: a big one as they strike the pose, then another
			c.go = (i <= 28 and 0.1 or 0.85) + math.random() * 0.12
			c.vx, c.vy, c.floor = (math.random() * 2 - 1) * 0.5, 0.75 + math.random() * 0.75, 0.25 + math.random() * 0.13
			c.spin, c.size = 7 + math.random() * 9, 12 + math.random() * 8
		end
	end
	if a then st.cx, st.chest = x / w, (feet + tall * 0.42) / h end
	local G = 2.7
	for _, c in ipairs(st.coins) do -- thrown up and out from their chest, falling, one bounce on the ramp, then gone
		local age = t and t - c.go or -1
		if age >= 0 and age < 2.4 then
			local fall = (c.vy + math.sqrt(c.vy * c.vy + 2 * G * math.max(0, st.chest - c.floor))) / G -- s until it lands
			local up, y = c.vy * 0.38, nil
			local bounce = 2 * up / G
			if age < fall then y = st.chest + c.vy * age - G * age * age / 2
			elseif age < fall + bounce then local k = age - fall y = c.floor + up * k - G * k * k / 2
			else y = c.floor end
			local flying = math.min(age, fall) + math.max(0, math.min(age - fall, bounce)) * 0.4
			c:ClearAllPoints()
			c:SetPoint("CENTER", st.top, "BOTTOMLEFT", w * (st.cx + c.vx * flying), h * y)
			c:SetSize(c.size * math.max(0.18, math.abs(math.cos(math.min(age, fall + bounce) * c.spin))), c.size) -- (turning in the air)
			c:SetAlpha(math.min(1, (2.4 - age) / 0.5))
		else c:SetAlpha(0) end
	end
	local pop = t and math.max(0, 1 - math.abs(t - 0.2) / 0.3, 0.7 - math.abs(t - 0.95) / 0.3) or 0
	st.shine:SetAlpha(pop * 0.7)
	if pop > 0 then
		st.shine:ClearAllPoints()
		st.shine:SetPoint("CENTER", st.top, "BOTTOMLEFT", x, h * st.chest)
		st.shine:SetSize(w * (0.15 + 0.35 * pop), w * (0.15 + 0.35 * pop))
	end
end

-- The screen along the bottom: who pays now, who just landed, who is being summoned, who is here, who comes next
local function news(riders, now)
	local paying, fresh, here
	for _, a in ipairs(actors) do
		if a.from then
			if a.cheer and now >= a.cheer then if not paying or a.cheer > paying.cheer then paying = a end
			elseif now - a.from < FRESH then if not fresh or a.from > fresh.from then fresh = a end
			elseif not a.goneAt then here = here or a end
		end
	end
	local a = paying or fresh
	local first = riders[1]
	if not a and here and not (first and first.rank > RANK.arrived) then a = here end
	if a then
		local c = customers()[a.key]
		local owes = not a.cheer and type(c) == "table" and due(c) or 0
		return { name = a.name, colour = a.bio and a.bio.colour or VIOLET, sub = a.bio and a.bio.words,
			kicker = a.test and L["REHEARSAL"] or paying and (a.tip and L["PAID, WITH A TIP"] or (tonumber(a.copper) or 0) > 0 and L["PAID"] or L["ENJOY THE CITY"]) or fresh and L["JUST ARRIVED"] or L["HERE, WAITING TO PAY"],
			kc = a.tip and paying and GOLD or paying and GREEN or fresh and WHITE or GOLD,
			pay = paying and (tonumber(a.copper) or 0) > 0 and "+" .. NS.coins(a.copper) or owes > 0 and (L["owes %s"]):format(NS.coins(owes)) or "" }
	end
	if demoTill > now and demoFrom and now < demoFrom + 3 then return { name = L["Your rider"], colour = VIOLET, kicker = L["SUMMONING NOW"], kc = VIOLET, heat = 1 } end
	if first then
		local _, long, c = say(first, now)
		return { name = full(first.name), colour = c, kicker = long, kc = c, pay = first.state == "waiting" and first.at and since(now - first.at) or "" }
	end
	return { name = L["Waiting for the next rider"], colour = VIOLET, kicker = L["THE RAMP IS CLEAR"], kc = SOFT }
end

local function draw()
	local now, w, h = GetTime(), st:GetWidth() or 0, st:GetHeight() or 0
	if w < 80 or h < 80 then return end
	direct(now)
	local riders = NS.riders()
	st.top:SetFrameLevel(st:GetFrameLevel() + 8)
	-- who is on the stage
	for _, m in ipairs(st.men) do m.flat:SetAlpha(0) m.pool:SetAlpha(0) end
	local landed, star, sx, sy, tall, live = 0, nil, nil, nil, nil, 0
	for _, a in ipairs(actors) do
		if a.from then
			local x, y, s = play(a, now, w, h)
			live = 1
			landed = math.max(landed, 1 - math.abs(now - a.from - 0.25) / 0.6)
			if a.cheer and now >= a.cheer and (not star or a.cheer > star.cheer) then star, sx, sy, tall = a, x, y, s end
			if not star then sx, sy = sx or x, sy or y end
		end
	end
	st.live = (st.live or 0) + (live - (st.live or 0)) * 0.08 -- (the lights come up and go down)
	live = st.live
	local tip = star and star.tip and star or nil
	drawCoins(tip, sx, sy, tall, now, w, h)
	local top = news(riders, now)
	-- the tunnel is the portal: the closer somebody is to coming through, the brighter it is
	local first = riders[1]
	local heat = top.heat or first and (first.state == "summoning" and 1 or first.state == "waiting" and 0.6 + 0.2 * math.sin(now * 4)) or 0
	for _, r in ipairs(riders) do if r.state == "waiting" then heat = math.max(heat, 0.6 + 0.2 * math.sin(now * 4)) end end
	st.heat = (st.heat or 0) + (math.max(heat, landed) - (st.heat or 0)) * 0.12
	heat = st.heat
	st.spin = (st.spin or 0) + math.min(0.1, now - (st.last or now)) * (0.5 + 3 * heat)
	st.last = now
	for i, p in ipairs({ st.portal, st.portal2 }) do
		p:ClearAllPoints()
		p:SetPoint("CENTER", st, "BOTTOMLEFT", w * 0.5, h * 0.625)
		p:SetSize(w * 0.235, h * 0.55)
		turn(p, st.spin * (i == 1 and 1 or -1.6))
		p:SetAlpha(math.min(1, 0.12 + 0.95 * heat))
	end
	local glow = 0.6 + 0.4 * live
	st.art:SetVertexColor(glow, glow, glow)
	st.door:ClearAllPoints()
	st.door:SetPoint("CENTER", st, "BOTTOMLEFT", w * 0.5, h * 0.60)
	st.door:SetSize(w * (0.26 + 0.12 * heat), h * (0.55 + 0.15 * heat))
	paint(st.door, VIOLET)
	st.door:SetAlpha(0.14 + 0.05 * math.sin(now * 1.3) + 0.5 * heat)
	st.burst:ClearAllPoints()
	st.burst:SetPoint("CENTER", st.top, "BOTTOMLEFT", w * 0.5, h * 0.6)
	st.burst:SetSize(w * (0.2 + 0.5 * landed), h * (0.3 + 0.6 * landed))
	st.burst:SetAlpha(landed * landed * 0.6)
	for i, b in ipairs(st.bits) do -- sparks out of the portal as somebody lands
		if landed > 0 then
			b:ClearAllPoints()
			b:SetPoint("CENTER", st.top, "BOTTOMLEFT", w * (0.5 + (b.seed - 0.5) * (0.65 - 0.5 * landed)), h * (0.5 + (i * 7 % 5) * 0.08))
			paint(b, i % 2 == 0 and VIOLET or WHITE)
			b:SetSize(9, 9)
			b:SetAlpha(landed)
		else b:SetAlpha(0) end
	end
	-- the spotlights: sweeping, and on whoever is the news
	for i, s in ipairs(st.spots) do
		local lx, ly = w * LAMPS[i], h * (1 - LAMP_Y)
		local tx, ty = w * (0.5 + 0.34 * math.sin(now * 0.45 + s.seed)), -h * 0.06
		if sx then tx, ty = tx + (sx - tx) * live, ty + (sy - ty) * live end
		local dx, dy = tx - lx, ly - ty
		s:ClearAllPoints()
		s:SetSize(w * 0.17, math.max(10, dy + h * 0.04))
		s:SetPoint("TOP", st, "BOTTOMLEFT", lx, ly)
		if s.SetVertexOffset then s:SetVertexOffset(2, dx, 0) s:SetVertexOffset(4, dx, 0) end -- (the lower corners pushed aside: it leans, and stays a clean cone)
		paint(s, tip and GOLD or i % 2 == 0 and { 0.78, 0.62, 1 } or { 0.9, 0.85, 1 })
		s:SetAlpha(0.13 + (star and 0.42 or 0.2) * live)
	end
	for _, p in ipairs(st.flash) do
		if now > p.next then
			p.at, p.next = now, now + (star and 0.25 + math.random() * 0.9 or live > 0.5 and 1 + math.random() * 4 or 3 + math.random() * 8)
			local side, y = math.random() < 0.5 and -1 or 1, math.random()
			p:ClearAllPoints()
			p:SetPoint("CENTER", st, "BOTTOMLEFT", w * (0.5 + side * (0.17 + 0.19 * y + math.random() * (0.27 - 0.13 * y))), h * (0.38 - 0.16 * y))
		end
		p:SetAlpha(math.max(0, 1 - (now - p.at) / 0.22) * 0.85)
	end
	st.rim:ClearAllPoints()
	st.rim:SetPoint("CENTER", st, "BOTTOMLEFT", w * 0.5, h * MARK)
	st.rim:SetSize(w * 0.36, h * 0.145)
	paint(st.rim, tip and GOLD or VIOLET)
	st.rim:SetAlpha(0.3 + 0.4 * live)
	-- the screens on the wall: everyone on the way, once there's more than one to keep apart
	local many, seats, on = #riders >= 2, st.seats, {}
	for _, r in ipairs(many and riders or {}) do on[r.key] = r end
	for key in pairs(seats) do if not on[key] then seats[key] = nil end end
	for _, r in ipairs(many and riders or {}) do -- (each keeps its screen while it's on the way)
		if not seats[r.key] then
			local full_ = {}
			for _, i in pairs(seats) do full_[i] = true end
			for i = 1, #st.cards do if not full_[i] then seats[r.key] = i break end end
		end
	end
	local sits = {}
	for key, i in pairs(seats) do sits[i] = on[key] end
	for i, k in ipairs(st.cards) do
		local r = sits[i]
		for _, p in pairs(k) do p:SetAlpha(r and 1 or 0) end
		if r then
			local row = math.floor((i - 1) / 2)
			k.bg:ClearAllPoints()
			if i % 2 == 1 then k.bg:SetPoint("TOPLEFT", st.top, "TOPLEFT", 6, -h * 0.14 - row * 35)
			else k.bg:SetPoint("TOPRIGHT", st.top, "TOPRIGHT", -6, -h * 0.14 - row * 35) end
			local short, _, c = say(r, now)
			write(k.name, tostring(W.Short and W.Short(r.name) or r.name), WHITE)
			write(k.what, short, c)
			k.edge:SetColorTexture(c[1], c[2], c[3], 1)
		end
	end
	-- the screen along the bottom
	local c = top.colour
	st.plate:ClearAllPoints()
	st.plate:SetPoint("BOTTOMLEFT", 0, 0)
	st.plate:SetSize(w, 50)
	st.bar:ClearAllPoints()
	st.bar:SetPoint("LEFT", st.plate, "LEFT", 8, 0)
	st.bar:SetColorTexture(c[1], c[2], c[3], 1)
	for _, fs in ipairs({ st.kicker, st.name, st.sub, st.pay }) do fs:ClearAllPoints() end
	st.kicker:SetPoint("TOPLEFT", st.plate, "TOPLEFT", 18, -5)
	st.name:SetPoint("BOTTOMLEFT", st.plate, "BOTTOMLEFT", 18, 5)
	st.sub:SetPoint("TOPRIGHT", st.plate, "TOPRIGHT", -12, -5)
	st.pay:SetPoint("BOTTOMRIGHT", st.plate, "BOTTOMRIGHT", -12, 5)
	write(st.kicker, top.kicker, top.kc)
	st.name:SetText(top.name)
	write(st.sub, top.sub or "", c)
	write(st.pay, top.pay or "", GOLD)
end

function NS.walkoutLay(page, top, height)
	if not st then build(page) st.draw = draw end
	local wide = (page:GetWidth() or 420) - 20
	st:ClearAllPoints()
	st:SetPoint("TOPLEFT", page, "TOPLEFT", 10, -top)
	st:SetSize(wide, math.max(90, math.min(height, wide * 0.85)))
	st:Show()
end
function NS.walkoutHide() if st then st:Hide() end end
function NS.walkoutFrame() return st end
end)()

---------------------------------------------------------------------------
-- (2.19.0) Traffic: the tablet's fourth app. The busiest places as little stations, read from Wuber's driver list (my realm
--   only, as Wuber lists them): a green figure for each rider waiting in a driver's queue (D field 13), a gold one on the pad
--   for each busy driver (summoning), and a beam when a ride lands: a driver's verified count going up, or my own fare.
--   Under it the last summons (time, place, price), as WuberMarket shows them. Nothing is sent; nothing about riders but the
--   numbers each driver announces: no rider names exist here to show.
---------------------------------------------------------------------------
;(function()
local MEDIA = "Interface\\AddOns\\WuberHud\\Media\\"
local STATIONS, MEN, RECENT, ZAP_FOR = 5, 11, 6, 6.2 -- (2.40.0: 6.2 s, was 4.2: a longer walk across the row) -- (2.19.3: a walk to the pad, a charge, then the beam: 4 s, one at a time)
local WALK, CHARGE = 0.62, 0.76 -- (parts of ZAP_FOR: walking until WALK, standing in the light until CHARGE, then beamed up)
local padFree = {} -- [place] = when the pad is free for the next landing
-- (2.36.0) who walks in: a little scene each time, picked at random (the riders' classes aren't known: this is for fun).
-- Each comes in its own way, then the portal swallows them in a spiral ("classic": the old walk and beam).
local ACTS = { "warrior", "rogue", "mage", "priest", "paladin", "hunter", "druid", "warlock", "shaman", "granny", "classic" }
-- (2.37.0) who's waiting at each place: a queue of scenes, so the one at the front is the one who walks into the portal
local lineUp = {} -- [place] = { act, act, ... }
local castClasses -- (2.39.0: set below, with the cast)
local function queueOf(place)
	local q = lineUp[place]
	if not q then q = {} lineUp[place] = q end
	local pool_ = castClasses()
	while #q < MEN do
		q[#q + 1] = (#pool_ > 0 and math.random() < 0.85) and pool_[math.random(#pool_)] or ACTS[math.random(#ACTS)] -- (mostly who's around)
	end
	return q
end
-- (2.40.1) a model frame that caught nothing (the rider's character not loaded yet when we looked): empty
local function emptyModel(md)
	if not md or type(md.GetModelFileID) ~= "function" then return false end
	local ok, id = pcall(md.GetModelFileID, md)
	return ok and (not id or id == 0)
end
NS.trafficEmpty = emptyModel
-- look again a little later while it's the same person in that unit, until the model has something in it
local function retryModel(md, unit)
	local guid = UnitGUID and UnitGUID(unit)
	for _, delay in ipairs({ 0.5, 1.5, 3, 6 }) do
		C_Timer.After(delay, function()
			if emptyModel(md) and UnitExists(unit) and (not guid or UnitGUID(unit) == guid) then pcall(md.SetUnit, md, unit) end
		end)
	end
	return guid
end
-- (2.39.0) the cast: real players around me (target, group, friendly nameplates), each caught once in a 3D model frame of their own,
-- to stand in for the riders at other places. Their real class picks their scene. CAST models at most; an old one makes way for someone new.
-- Purely on screen: nothing is sent, and no names are shown for them.
local CAST, cast, castAt = 8, {}, 0
local CLASSACT = { WARRIOR = "warrior", ROGUE = "rogue", MAGE = "mage", PRIEST = "priest", PALADIN = "paladin", HUNTER = "hunter",
	DRUID = "druid", WARLOCK = "warlock", SHAMAN = "shaman" }
castClasses = function()
	local out = {}
	for _, e in ipairs(cast) do if e.act then out[#out + 1] = e.act end end
	return out
end
local function castScan()
	if GetTime() - castAt < 2 then return end
	castAt = GetTime()
	-- (2.41.0) never anyone in my group, nor me: seeing your own crew "taken for a ride" elsewhere breaks the spell
	local mine = {}
	if UnitGUID then
		mine[UnitGUID("player") or ""] = true
		local n = GetNumGroupMembers and GetNumGroupMembers() or 0
		local kind = IsInRaid and IsInRaid() and "raid" or "party"
		for i = 1, math.max(n, 4) do local g = UnitGUID(kind .. i) if g then mine[g] = true end end
	end
	for i = #cast, 1, -1 do
		local e = cast[i]
		if e.guid and mine[e.guid] and (e.busyTill or 0) < GetTime() then e.guid, e.act, e.at = nil, nil, 0 pcall(e.m.ClearModel, e.m) end
	end
	local have = {}
	for _, e in ipairs(cast) do if e.guid then have[e.guid] = true end end
	local units = { "target", "mouseover", "focus" }
	for i = 1, 40 do units[#units + 1] = "nameplate" .. i end
	for _, u in ipairs(units) do
		if UnitExists and UnitExists(u) and UnitIsPlayer and UnitIsPlayer(u) and not (UnitIsUnit and UnitIsUnit(u, "player")) then
			local guid = UnitGUID and UnitGUID(u)
			local cls = select(2, UnitClass(u))
			if guid and not have[guid] and not mine[guid] and CLASSACT[cls] then
				-- one new face per scan: reuse the oldest idle frame once the cast is full
				local slot
				if #cast < CAST then
					local ok, m = pcall(CreateFrame, "PlayerModel", nil, hud)
					if not ok or not m then return end
					if m.SetKeepModelOnHide then pcall(m.SetKeepModelOnHide, m, true) end
					m:Hide()
					slot = { m = m }
					cast[#cast + 1] = slot
				else
					local oldest
					for _, e in ipairs(cast) do if (e.busyTill or 0) < GetTime() and (not oldest or e.at < oldest.at) then oldest = e end end
					if not oldest or (oldest.act and GetTime() - oldest.at < 20) then return end -- (faces change at most every 20 s)
					slot = oldest
				end
				pcall(slot.m.ClearModel, slot.m)
				if not pcall(slot.m.SetUnit, slot.m, u) then return end
				retryModel(slot.m, u) -- (2.40.1: nameplates load late too)
				if slot.m.SetPortraitZoom then pcall(slot.m.SetPortraitZoom, slot.m, 0) end
				if slot.m.SetCamDistanceScale then pcall(slot.m.SetCamDistanceScale, slot.m, 1.15) end
				slot.guid, slot.act, slot.at, slot.m.anim = guid, CLASSACT[cls], GetTime(), nil
				return
			end
		end
	end
end
C_Timer.NewTicker(2, function() if hud then pcall(castScan) end end)
-- a free cast member for a scene: of that class if there is one, else anyone free; marked busy for the scene
local function castFor(act, till)
	local any
	for _, e in ipairs(cast) do
		if e.act and (e.busyTill or 0) < GetTime() and not emptyModel(e.m) then -- (2.40.1: never one that hasn't loaded)
			if e.act == act then e.busyTill = till return e end
			any = any or e
		end
	end
	if any then any.busyTill = till end
	return any
end
local function nextAct(place)
	local q = queueOf(place)
	local a = table.remove(q, 1)
	local pool_ = castClasses()
	q[#q + 1] = (#pool_ > 0 and math.random() < 0.85) and pool_[math.random(#pool_)] or ACTS[math.random(#ACTS)]
	return a
end
-- (2.41.0) the comedy turns, for 3D riders: each its own little story before the portal takes them (see the scene player)
local GAGS = { "trip", "scared", "chicken", "showoff", "rude", "cry", "point", "bored" }
local SZ = 21 -- (2.36.2: the arriving rider's size, up from 14, so the scenes read at a glance)
local CLASS = { warrior = { 0.78, 0.61, 0.43 }, rogue = { 1, 0.96, 0.41 }, mage = { 0.25, 0.78, 0.92 }, priest = { 1, 1, 1 },
	paladin = { 0.96, 0.55, 0.73 }, hunter = { 0.67, 0.83, 0.45 }, druid = { 1, 0.49, 0.04 }, warlock = { 0.53, 0.53, 0.93 },
	shaman = { 0.2, 0.55, 1 }, granny = { 0.75, 0.72, 0.7 } }
-- (2.28.2) One pool of riders, shared out between the places: each place's share of all the realm's landings in the last
-- WINDOW seconds against its usual share of the hour before (in points of the whole: 12% of summons, usually 8% = +4).
--   A swing counts once it is at least WARM points, or a quarter of the place's usual share if that is more (SIZE):
--   that far below: cold · within: steady · that far above: on fire · SURGE points (or 60% of usual, BIG) above: INFERNO
--   Points, not ratios, so a quiet place going from 1% to 4% stays steady; a big place needs a bigger swing to change.
--   When the realm is quiet the share leans on the usual one (PRIOR rides' worth), so one ride can't swing a small pool.
--   A look holds HOLD seconds before it changes (drivers announce about once a minute, so landings come in bursts);
--   INFERNO lights at once. Until WARMUP seconds have been heard (2.28.3: 10 minutes, was 15) every place is "warming up".
local WINDOW, WARM, SIZE, SURGE, BIG = 300, 5, 0.25, 15, 0.6
local PRIOR, HOLD, WARMUP = 10, 20, 600
local FEL = { 0.45, 1, 0.35 }
local burning = {} -- [place] = true while it is in INFERNO (for the log line, once each time)
local watchFrom = time() -- when this session started hearing landings (kept over a /reload: see restore)
local held = {} -- [place] = { heat, at }
local restored -- (the last hour, brought back once WuberHudDB has loaded)
local GREEN, GOLD, MUTED = { 0.36, 0.9, 0.45 }, { 1, 0.82, 0.3 }, { 0.55, 0.53, 0.63 }
local frame, rows, list, head
local ranks, zaps, recent = {}, {}, {}

local function placeName(dest) return tostring(W.PlaceLabel and W.PlaceLabel(dest) or dest) end

-- A ride landed at a place (n of them: a count can go up by more than one between two announcements)
local function landed(place, price, n, mine, model, who, tip)
	for i = 1, math.min(n, 4) do
		local at = math.max(GetTime(), padFree[place] or 0) -- (in turn: a second landing waits for the first to finish)
		padFree[place] = at + ZAP_FOR + 0.3
		-- (2.38.0) my own rider, still in my group: their real character walks in, in 3D ("real", with their name in gold);
		-- (2.39.0) anyone else: the front of the line (2.37.0), played by a real player from around me when there's one free
		local z = { place = place, at = at, price = price, mine = mine }
		if i == 1 and model then z.model, z.act, z.who, z.tip = model, "real", who, tip
		else
			z.act = nextAct(place)
			local c = CLASSACT[string.upper(z.act)] and castFor(z.act, at + ZAP_FOR + 0.5)
			if c then z.model, z.act, z.cast = c.m, c.act, true end
		end
		-- (2.41.0) now and then a comedy turn instead (3D only): tripping, cold feet, chickening out, showing off...
		if z.model and math.random() < (z.act == "real" and 0.3 or 0.45) then z.gag = GAGS[math.random(#GAGS)] end
		zaps[#zaps + 1] = z
		table.insert(recent, 1, { t = time() + 0, place = place, price = price, mine = mine })
	end
	while #recent > 1200 do table.remove(recent) end -- (2.28.0: an hour of a busy realm, for the surge; 2.19.3: was 20, then 300)
	while #zaps > 40 do table.remove(zaps, 1) end
end
-- (2.38.0) the group unit of a rider by name ("party2", "raid7"), while they're still with me
local function unitOf(rider)
	if type(rider) ~= "string" or not W.Key then return nil end
	local k = W.Key(rider)
	local n = GetNumGroupMembers and GetNumGroupMembers() or 0
	local kind = IsInRaid and IsInRaid() and "raid" or "party"
	for i = 1, math.max(n, 4) do
		local u = kind .. i
		local nm = UnitExists and UnitExists(u) and UnitName(u)
		if nm and W.Key(nm) == k then return u end
	end
	return nil
end
-- (2.38.1) the 3D figure is made when the rider ARRIVES (they're surely in my group then: Wuber's own unit for them, or found by
-- name), from a small pool of model frames that keep the look once made; the payment then uses it. Kept 5 minutes.
local pool, poolAt, preload = {}, 0, {}
local function loadModel(unit)
	if not unit or not (UnitExists and UnitExists(unit)) then return nil end
	poolAt = poolAt % 6 + 1
	local md = pool[poolAt]
	if not md then
		local ok, m = pcall(CreateFrame, "PlayerModel", nil, hud)
		if not ok or not m then return nil end
		if m.SetKeepModelOnHide then pcall(m.SetKeepModelOnHide, m, true) end
		pool[poolAt], md = m, m
	end
	for k, e in pairs(preload) do if e.m == md then preload[k] = nil end end
	md:Hide()
	pcall(md.ClearModel, md)
	local ok = pcall(md.SetUnit, md, unit)
	if not ok then return nil end
	if md.SetPortraitZoom then pcall(md.SetPortraitZoom, md, 0) end
	if md.SetCamDistanceScale then pcall(md.SetCamDistanceScale, md, 1.15) end
	md.anim = nil
	md.unit, md.guid = unit, retryModel(md, unit)
	return md
end
NS.trafficModel = loadModel
-- (2.58.0) my rides paid in the last `secs`
function NS.mineIn(secs)
	local n = 0
	for _, e in ipairs(recent) do if e.mine and time() - e.t < secs then n = n + 1 end end
	return n
end
W.Listen("DRIVE_STATE", function(c)
	if type(c) ~= "table" or c.crewRide or c.state ~= "arrived" or type(c.name) ~= "string" or not W.Key then return end
	local DRv = W.Drive
	local u = type(DRv) == "table" and type(DRv.units) == "table" and c.key and DRv.units[c.key] or nil
	if type(u) ~= "string" then u = unitOf(c.name) end
	local md = loadModel(u)
	local bio = NS.riderBio(u)
	if md then preload[W.Key(c.name)] = { m = md, at = GetTime(), bio = bio } end
	if NS.crewLead() or WuberHudDB.stage then NS.walkoutArrive({ name = tostring(W.Full and W.Full(c.name) or c.name), key = W.Key(c.name), model = md, bio = bio }) end -- (2.58.0)
end)
W.Listen("DRIVE_PAID", function(rider, copper, tipped, _, mine)
	if not NS.ours(mine) or (tonumber(copper) or 0) <= 0 then return end
	local pm = type(rider) == "string" and W.Key and preload[W.Key(rider)]
	if pm then preload[W.Key(rider)] = nil end
	if pm and GetTime() - pm.at > 300 then pm = nil end
	if pm and emptyModel(pm.m) and pm.m.unit and UnitExists(pm.m.unit) and (not pm.m.guid or UnitGUID(pm.m.unit) == pm.m.guid) then
		pcall(pm.m.SetUnit, pm.m, pm.m.unit) -- (2.40.1: one more try now they've loaded)
	end
	local here = dr("Dest")
	if type(here) == "string" and here ~= "" then
		local name = placeName(here)
		local DL = W.DriverList
		for _, e in ipairs(type(DL) == "table" and call("PlaceSummary", DL.PlaceSummary) or {}) do
			if type(e) == "table" and (e.mine or samePlace(e.place, here)) then name = placeName(e.place) break end
		end
		if NS.crewLead() or WuberHudDB.stage then -- (2.55.0: the crew view has a stage for them; 2.57.0: so has anyone who chose it)
			NS.walkoutAdd({ name = type(rider) == "string" and tostring(W.Full and W.Full(rider) or rider) or "?", model = pm and pm.m, bio = pm and pm.bio, copper = tonumber(copper), tip = (tonumber(tipped) or 0) > 0 })
			table.insert(recent, 1, { t = time() + 0, place = name, price = tonumber(copper), mine = true })
			return
		end
		landed(name, tonumber(copper), 1, true, pm and pm.m or nil, type(rider) == "string" and (W.Short and W.Short(rider) or rider) or nil, (tonumber(tipped) or 0) > 0)
	end
end)

-- (2.48.0) What the HUD knows of a place, said as it is. heard and reported: see places(). The drivers it can't hear land rides too, so
-- its counts of rides are the least there were.
function NS.atLeast(n) n = math.floor((tonumber(n) or 0) + 0.5) return n > 0 and n .. "+" or "0" end
function NS.trafficWords(s)
	local heard, reported = s.heard or 0, s.reported or 0
	local crew = NS.model and NS.model.crew and samePlace(NS.model.place, s.dest or s.name)
	local words = heard > 0 and heard .. L[" heard"] or s.me and L["only you"] or crew and L["only your crew"] or reported > 0 and L["0 heard"] or L["none lately"]
	if reported > 0 then words = (heard == 0 and L["0 heard"] or words) .. " · " .. reported .. L[" reported"] end
	return words .. ((s.busy or 0) > 0 and ", " .. s.busy .. L[" busy"] or "")
end
-- Rides landed there in 10 minutes if those reported did as well as those heard: for the tooltip only, never for a price. nil: too little to go by
function NS.trafficGuess(s)
	local base = (s.heard or 0) + (s.me and 1 or 0)
	if base < 3 or (s.reported or 0) == 0 or (s.z10 or 0) == 0 then return nil end
	return math.floor(s.z10 * (base + s.reported) / base + 0.5)
end
local function countsTip(owner)
	local s, tip = owner.s, GameTooltip
	if not s then return end
	tip:SetOwner(owner, "ANCHOR_TOP")
	tip:ClearLines()
	tip:AddLine(s.name, 1, 1, 1)
	tip:AddLine(L["Heard: drivers your Wuber heard itself. Reported: drivers other players' lists mention. Wuber splits drivers across several hidden channels, so no one sees them all."], 0.8, 0.8, 0.8, true)
	if NS.scouted then tip:AddLine(L["Drivers your scout heard itself count as heard."], 0.8, 0.8, 0.8, true) end
	local guess = NS.trafficGuess(s)
	tip:AddLine(NS.atLeast(s.z10) .. L[" landed in 10 minutes, from the drivers heard"] .. (guess and (L[". With those reported, about "] .. guess .. L[" (a guess)."]) or "."), 0.8, 0.8, 0.8, true)
	tip:Show()
end

-- Every place with summon drivers now: { name, dest, drivers, open, busy, waiting, low, high, me, z10, heat }.
-- (2.20.4) The places, their drivers (me among them), riders waiting and prices are Wuber's own summary (DL.PlaceSummary:
-- one entry for every name of a place, as Wuber groups them); only the landings are the HUD's, from each driver's count.
local function places()
	local out, byName = {}, {}
	local sum = NS.placeSummary()
	for _, e in ipairs(type(sum) == "table" and sum or {}) do
		if type(e) == "table" and e.place and (tonumber(e.drivers) or 0) > 0 then
			local s = { name = placeName(e.place), dest = e.place, drivers = tonumber(e.drivers) or 0, open = tonumber(e.open) or 0,
				busy = tonumber(e.busy) or 0, waiting = tonumber(e.waiting) or 0, low = tonumber(e.lo), high = tonumber(e.hi), me = e.mine == true }
			out[#out + 1], byName[s.name] = s, s
		end
	end
	local known = {} -- (many drivers name the same place: each name is looked up once)
	local function stationOf(dest)
		if known[dest] then return known[dest] end
		for _, s in ipairs(out) do if samePlace(dest, s.dest) then known[dest] = s.name return s.name end end
		known[dest] = placeName(dest)
		return known[dest]
	end
	for _, s in ipairs(out) do s.heard, s.reported = 0, 0 end
	for key, d in pairs(W.drivers and NS.drivers() or {}) do
		if isRival(key, d) and type(d.dest) == "string" and d.dest ~= "" then
			-- (2.48.0) heard: their own word (to this character or its scout). Reported: in other players' lists, in the last 5 minutes
			local s = d.state ~= "paused" and byName[stationOf(d.dest)]
			if s and not d.told then s.heard = s.heard + 1
			elseif s and GetTime() - (tonumber(d.heard) or -1000) <= 300 then s.reported = s.reported + 1 end
			local r = not d.told and tonumber(d.rank)
			if r then
				local was = ranks[key]
				if was and r > was and r - was <= 6 then landed(stationOf(d.dest), tonumber(d.price), r - was) end
				if not (NS.scouted and was and r < was and was - r <= 5) then ranks[key] = r end
			end
		end
	end
	local t = GetTime()
	for _, s in ipairs(out) do
		local z = 0
		for _, e in ipairs(zaps) do if e.place == s.name and t - e.at < 300 then z = z + 1 end end
		s.z10, s.z5 = 0, 0
		for _, e in ipairs(recent) do
			if e.place == s.name then
				local age = time() - e.t
				if age < 600 then s.z10 = s.z10 + 1 end
				if age < WINDOW then s.z5 = s.z5 + 1 end
			end
		end
		s.heat = s.waiting * 2 + s.busy * 3 + s.z10 * 4 + z + s.open
	end
	table.sort(out, function(a, b) -- (my own place always first, then the busiest)
		if (a.me or false) ~= (b.me or false) then return a.me == true end
		if a.heat ~= b.heat then return a.heat > b.heat end
		return a.name < b.name
	end)
	return out
end
-- (2.28.3) keep the last hour over a /reload (a login after more than 3 minutes away starts fresh); called every tick, page open or not
local function keep()
	-- (2.28.1) keep the last hour over a /reload (a login after more than 3 minutes away starts fresh)
	if not restored and type(WuberHudDB) == "table" then
		restored = true
		local sv = type(WuberHudDB.traffic) == "table" and WuberHudDB.traffic or nil
		if sv and type(sv.recent) == "table" and tonumber(sv.seen) and time() - sv.seen < 180 then
			for _, e in ipairs(sv.recent) do
				if type(e) == "table" and tonumber(e.t) and time() - e.t < 3600 and e.place then recent[#recent + 1] = e end
			end
			table.sort(recent, function(a, b) return a.t > b.t end)
			watchFrom = math.min(watchFrom, tonumber(sv.from) or watchFrom)
		end
		WuberHudDB.traffic = { recent = recent, from = watchFrom, seen = time() }
	end
	if restored and type(WuberHudDB.traffic) == "table" then WuberHudDB.traffic.seen, WuberHudDB.traffic.from = time(), watchFrom end
end
NS.trafficPlaces = function() return places() end
NS.trafficRows = function() return rows end -- (for /wuhud checks)
-- (2.36.1) /wuhud acts: every scene once, one after another, on the top place (to see them without waiting for riders)
NS.trafficActs = function()
	local r = rows and rows[1]
	if not (r and r.place) then return false end
	local t0 = GetTime()
	local q = queueOf(r.place)
	for i, a in ipairs(ACTS) do
		zaps[#zaps + 1] = { place = r.place, at = t0 + (i - 1) * (ZAP_FOR + 0.3), act = a, price = 10000, test = true }
	end
	for i = 1, math.min(#ACTS, MEN) do q[i] = ACTS[i] end -- (the line shows them in the order they'll come)
	local me3d = loadModel("player")
	if me3d then zaps[#zaps + 1] = { place = r.place, at = t0 + #ACTS * (ZAP_FOR + 0.3), act = "real", model = me3d, price = 10000, test = true } end -- (2.38.0: and you, in 3D)
	-- (2.41.0) then each comedy turn, played by you
	local gt = t0 + (#ACTS + 1) * (ZAP_FOR + 0.3)
	for gi, gname in ipairs(GAGS) do
		zaps[#zaps + 1] = { place = r.place, at = gt + (gi - 1) * (ZAP_FOR + 0.3), act = "real", model = me3d, gag = gname, price = 10000, test = true }
	end
	while #zaps > 40 do table.remove(zaps, 1) end
	padFree[r.place] = gt + #GAGS * (ZAP_FOR + 0.3)
	return true, r.place, #ACTS + 1 + #GAGS
end

local function tex(parent, file, layer, sub)
	local t = parent:CreateTexture(nil, layer or "ARTWORK", nil, sub or 0)
	t:SetTexture(MEDIA .. file)
	return t
end
local function text(parent, size, justify)
	local fs = T and T.Text(parent, size or "caption", "white", justify or "LEFT", "medium") or NS.text(parent, justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function build()
	local f = CreateFrame("Frame", "WuberHudTraffic", hud)
	frame = f
	f:SetSize(420, 420)
	f.baseW, f.baseH = 420, 420
	f:Hide()
	head = text(f, "sub", "LEFT")
	head:SetPoint("TOPLEFT", 12, -10)
	head:SetText(L["Live traffic"])
	f.totals = text(f, "caption", "RIGHT")
	f.totals:SetPoint("TOPRIGHT", -12, -12)
	f.totals:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	rows = {}
	for i = 1, STATIONS do
		local r = CreateFrame("Frame", nil, f)
		r:SetHeight(52)
		r.name = text(r, "caption", "LEFT")
		r.name:SetPoint("TOPLEFT", 12, -2)
		r.info = text(r, "caption", "RIGHT")
		r.info:SetPoint("TOPRIGHT", -12, -2)
		r.info:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
		r.hit = CreateFrame("Frame", nil, r) -- (only the hover: clicks and drags go through)
		r.hit:SetAllPoints(r.info)
		r.hit:EnableMouse(true)
		if r.hit.SetMouseClickEnabled then r.hit:SetMouseClickEnabled(false) end
		r.hit:SetScript("OnEnter", countsTip)
		r.hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
		r.lane = r:CreateTexture(nil, "BACKGROUND")
		r.lane:SetPoint("BOTTOMLEFT", 12, 8)
		r.lane:SetPoint("BOTTOMRIGHT", -12, 8)
		r.lane:SetHeight(1)
		r.lane:SetColorTexture(1, 1, 1, 0.07)
		r.pad = tex(r, "tb_pad", "BORDER")
		r.pad:SetSize(64, 22)
		r.pad:SetPoint("BOTTOMRIGHT", -14, 0)
		r.fire = {} -- (2.20.2) flames over a hot pad
		for k = 1, 5 do
			local fl = tex(r, "tb_flame", "OVERLAY", 2)
			fl:SetSize(12, 12)
			fl:SetBlendMode("ADD")
			fl:SetAlpha(0)
			fl.seed = k * 1.7
			r.fire[k] = fl
		end
		-- (2.28.0) INFERNO's layers: a fel vortex under the pad, a column of light, sparks spiralling up, a badge
		r.vortex = tex(r, "st_vortex", "BORDER", 1)
		r.vortex:SetTexture(MEDIA .. "st_vortex", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE") -- (past its edge: nothing, not a repeat)
		r.vortex:SetSize(130, 42) -- (2.30.1: the picture turns inside a flat oval, so it is drawn 1.41x larger: see spin below)
		r.vortex:SetPoint("CENTER", r.pad, "CENTER", 0, 0)
		r.vortex:SetBlendMode("ADD")
		r.vortex:SetAlpha(0)
		r.column = tex(r, "st_beam", "ARTWORK", 2)
		r.column:SetSize(40, 70)
		r.column:SetPoint("BOTTOM", r.pad, "CENTER", 0, 0)
		r.column:SetBlendMode("ADD")
		r.column:SetAlpha(0)
		r.sparks = {}
		for k = 1, 10 do
			local sp = tex(r, "tb_star", "OVERLAY", 3)
			sp:SetSize(6, 6)
			sp:SetBlendMode("ADD")
			sp:SetAlpha(0)
			sp.seed = k * 0.61
			r.sparks[k] = sp
		end
		r.badge = text(r, "caption", "LEFT")
		r.badge:SetPoint("LEFT", r.name, "RIGHT", 8, 0)
		r.badge:SetAlpha(0)
		r.beam = tex(r, "tb_beam", "OVERLAY")
		r.beam:SetSize(34, 60)
		r.beam:SetPoint("BOTTOM", r.pad, "CENTER", 0, -2)
		r.beam:SetBlendMode("ADD")
		r.beam:SetAlpha(0)
		r.flyer = tex(r, "tb_person", "OVERLAY", 1)
		r.flyer:SetSize(14, 14)
		r.flyer:SetAlpha(0)
		-- (2.36.0) the extras some of them bring: a pet, a walker, a bubble, and a word over their head
		r.pet = tex(r, "tb_person", "OVERLAY", 1)
		r.pet:SetSize(8, 7)
		r.pet:SetAlpha(0)
		r.walker = r:CreateTexture(nil, "OVERLAY", nil, 2)
		r.walker:SetColorTexture(0.8, 0.8, 0.82, 1)
		r.walker:SetSize(2, 13)
		r.walker:SetAlpha(0)
		r.walkerTop = r:CreateTexture(nil, "OVERLAY", nil, 2)
		r.walkerTop:SetColorTexture(0.8, 0.8, 0.82, 1)
		r.walkerTop:SetSize(8, 2)
		r.walkerTop:SetAlpha(0)
		r.bubble = tex(r, "ringthin", "OVERLAY", 3)
		r.bubble:SetSize(26, 26)
		r.bubble:SetBlendMode("ADD")
		r.bubble:SetAlpha(0)
		-- (2.38.0) a real 3D figure for my own riders, and soft shadows under the waiting line
		-- (2.40.0) a gold shimmer for my own riders (brighter, with falling coins, when they tipped)
		r.aura = tex(r, "st_glow", "ARTWORK", 2)
		r.aura:SetBlendMode("ADD")
		r.aura:SetSize(90, 90)
		r.aura:SetAlpha(0)
		r.glints = {}
		for g = 1, 8 do
			local gl = tex(r, "tb_star", "OVERLAY", 4)
			gl:SetBlendMode("ADD")
			gl:SetSize(9, 9)
			gl:SetAlpha(0)
			gl.seed = g / 8
			r.glints[g] = gl
		end
		r.shadows = {}
		for m = 1, MEN do
			local sh = tex(r, "tb_round", "ARTWORK", -1)
			sh:SetVertexColor(0, 0, 0, 1)
			sh:SetSize(11, 3)
			sh:SetAlpha(0)
			r.shadows[m] = sh
		end
		r.gag = T and T.Text(r, "body", "white", "CENTER", "bold") or text(r, "body", "CENTER")
		r.gag:SetWordWrap(false)
		if r.gag.GetFont then local fnt, sz = r.gag:GetFont() if fnt then r.gag:SetFont(fnt, sz or 13, "OUTLINE") end end
		r.gag:SetAlpha(0)
		r.plus = text(r, "caption", "CENTER")
		r.plus:SetPoint("BOTTOM", r.pad, "TOP", 0, 26)
		r.plus:SetAlpha(0)
		r.men = {}
		for m = 1, MEN do
			local p = tex(r, "tb_person", "ARTWORK")
			p:SetSize(13, 13)
			p:SetPoint("BOTTOMLEFT", 14 + (m - 1) * 17, 10)
			r.men[m] = p
		end
		r.more = text(r, "caption", "LEFT")
		r.more:SetPoint("BOTTOMLEFT", 14 + MEN * 17, 11)
		r.more:SetTextColor(GREEN[1], GREEN[2], GREEN[3])
		r.busy = {}
		for b = 1, 3 do
			local p = tex(r, "tb_person", "ARTWORK", 1)
			p:SetSize(14, 14)
			p:SetPoint("BOTTOM", r.pad, "CENTER", (b - 2) * 13, 2)
			r.busy[b] = p
		end
		rows[i] = r
	end
	f.lastHead = text(f, "caption", "LEFT")
	f.lastHead:SetText(L["LAST SUMMONS"])
	f.lastHead:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	-- (2.57.0) the live places or the walkout: kept (WuberHudDB.stage). In the crew view it's always the walkout
	local sw = CreateFrame("Button", nil, f)
	sw.label = text(sw, "caption", "RIGHT")
	sw.label:SetPoint("RIGHT")
	sw:SetHeight(18)
	sw:SetScript("OnClick", function() WuberHudDB.stage = not WuberHudDB.stage or nil f.again() end)
	sw:SetScript("OnEnter", function(self)
		self.label:SetTextColor(1, 1, 1)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(WuberHudDB.stage and L["Live traffic"] or L["The walkout"], 1, 1, 1)
		GameTooltip:AddLine(WuberHudDB.stage and L["The busiest places, side by side, with their summons as they land."] or L["Your riders as they go: who is next, who is being summoned, who steps out of the portal and who has paid, with coins for a tip."], 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	sw:SetScript("OnLeave", function(self) self.label:SetTextColor(0.72, 0.58, 1) GameTooltip:Hide() end)
	sw.label:SetTextColor(0.72, 0.58, 1)
	f.switch = sw
	list = {}
	for i = 1, RECENT do
		local l = {}
		l.when = text(f, "caption", "LEFT")
		l.place = text(f, "caption", "LEFT")
		l.price = text(f, "caption", "RIGHT")
		list[i] = l
	end
	-- (2.39.0) friendly nameplates off: the other pads can only borrow your target and group. A tip, with a click to turn them on.
	-- (2.42.2) The setting has two names, by game version: nameplateShowFriends, and the newer nameplateShowFriendlyPlayers. Whichever
	-- the game has is read and set (nil: it has neither, so no tip). Right-click: no tip any more (WuberHudDB.npTipOff).
	local PLATES = { "nameplateShowFriends", "nameplateShowFriendlyPlayers" }
	local function plate(name, value)
		local CV = type(C_CVar) == "table" and C_CVar or {}
		local fn
		if value then fn = CV.SetCVar or SetCVar else fn = CV.GetCVar or GetCVar end
		if type(fn) ~= "function" then return nil end
		local ok, v = pcall(fn, name, value)
		return ok and v or nil
	end
	function f.platesOn()
		local known = nil
		for _, name in ipairs(PLATES) do
			local v = plate(name)
			if v ~= nil then
				if tostring(v) == "1" then return true end
				known = false
			end
		end
		return known
	end
	local tip = CreateFrame("Button", nil, f)
	tip:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	tip:SetHeight(16)
	tip:SetPoint("BOTTOMLEFT", 12, 4)
	tip:SetPoint("BOTTOMRIGHT", -12, 4)
	tip.label = text(tip, "caption", "LEFT")
	tip.label:SetAllPoints()
	tip.label:SetText(L["|cffffd24dTip:|r friendly nameplates are off. |cffb894ffClick to turn them on|r"])
	tip:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(L["Friendly nameplates"], 1, 1, 1)
		GameTooltip:AddLine(L["With them on, the riders at the other places are played in 3D by real players around you (never your group). Click to turn them on; Shift+V turns them off and on."], 0.8, 0.8, 0.8, true)
		GameTooltip:AddLine(L["Right-click to hide this tip for good."], 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	tip:SetScript("OnLeave", function() GameTooltip:Hide() end)
	tip:SetScript("OnClick", function(self, button)
		if button == "RightButton" then
			WuberHudDB.npTipOff = true
			self:Hide()
			return
		end
		if InCombatLockdown and InCombatLockdown() then say(L["Nameplates can't be changed in combat: try again after."]) return end
		for _, name in ipairs(PLATES) do if plate(name) ~= nil then plate(name, "1") end end
		if not f.platesOn() then return say(L["Couldn't turn them on from here. Press Shift+V, or turn on friendly nameplates in the game's options."]) end
		self:Hide()
		say(L["Friendly nameplates are on (Shift+V turns them off and on)."])
	end)
	tip:Hide()
	f.npTip = tip
	f.empty = text(f, "caption", "CENTER")
	f.empty:SetPoint("CENTER", 0, 40)
	f.empty:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	f.empty:SetText(L["No summon drivers heard on your realm yet"])

	local wait, data = 0, {}
	function f.again() wait = 0 end
	f:SetScript("OnUpdate", function(_, dt)
		local t = GetTime()
		wait = wait - dt
		if wait <= 0 then
			wait = 1
			data = places()
			local led = NS.model and NS.model.crew -- (2.53.0: in a crew only my own place, and only what this window knows for sure)
			if led then
				local own = {}
				for _, s in ipairs(data) do
					if samePlace(NS.model.place, s.dest or s.name) and #own == 0 then s.waiting, s.busy, own[1] = led.line or 0, 0, s end
				end
				data = own
			end
			local W_, H = f:GetWidth(), f:GetHeight()
			local listTop = H - 34 - RECENT * 16
			local stationH = math.max(44, math.min(64, (listTop - 40) / STATIONS))
			local waiting, busy = 0, 0
			for _, s in ipairs(data) do waiting, busy = waiting + s.waiting, busy + (s.busy or 0) end
			keep()
			local inTen, hour, now5, total5, totalRest = 0, {}, {}, 0, 0
			for _, e in ipairs(recent) do
				local age = (led or WuberHudDB.stage) and not e.mine and 1e9 or time() - e.t
				if age < 600 then inTen = inTen + 1 end
				if age < WINDOW then now5[e.place], total5 = (now5[e.place] or 0) + 1, total5 + 1
				elseif age < 3600 then hour[e.place], totalRest = (hour[e.place] or 0) + 1, totalRest + 1 end
			end
			head:SetText(led and (L["%s's crew"]):format(led.name) or L["Live traffic"] .. (NS.partial() and L["  |cffffbf40partial|r"] or NS.scouted and L["  |cff5ce673with scout|r"] or ""))
			f.totals:SetText((L["%d waiting · %d summoning · %s landed in 10 min"]):format(waiting, busy, NS.atLeast(inTen)))
			if led then f.totals:SetText((L["%d in line · you landed %d in 10 min"]):format(waiting, inTen)) end
			f.empty:SetText(led and NS.placesAway(NS.model) or L["No summon drivers heard on your realm yet"])
			if f.npTip then f.npTip:SetShown(not WuberHudDB.npTipOff and f.platesOn() == false) end
			f.empty:SetShown(#data == 0)
			local solo = led or WuberHudDB.stage or NS.walkoutOn()
			f.switch:SetShown(not led)
			f.switch.label:SetText(WuberHudDB.stage and L["Show live traffic"] or L["Show the walkout"])
			f.switch:SetWidth((f.switch.label:GetStringWidth() or 90) + 8)
			f.switch:ClearAllPoints()
			f.switch:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -listTop + 5)
			if solo and not led then
				head:SetText(L["The walkout"])
				if WuberHudDB.stage then f.totals:SetText((L["%d in line · you landed %d in 10 min"]):format(NS.lineNow(), inTen)) end -- (2.58.0: your own)
			end
			if solo and f.npTip then f.npTip:Hide() end -- (nameplates only play the other places' riders)
			if solo then
				data = {} -- (no rows: the stage has the room)
				f.empty:SetShown(led ~= nil)
				f.empty:ClearAllPoints()
				f.empty:SetPoint("BOTTOM", f, "TOP", 0, -listTop + 8)
				NS.walkoutLay(f, 32, listTop - 36 - (led and 34 or 8))
				if led then f.totals:SetText((L["%d in line · you landed %d in 10 min"]):format(waiting, inTen)) end
			else
				NS.walkoutHide()
				f.empty:ClearAllPoints()
				f.empty:SetPoint("CENTER", 0, 40)
			end
			f.empty:SetWordWrap(true)
			f.empty:SetWidth(W_ - 60)
			for i, r in ipairs(rows) do
				local s = data[i]
				r:SetShown(s ~= nil)
				if s then
					r:ClearAllPoints()
					r:SetPoint("TOPLEFT", 0, -(34 + (i - 1) * stationH))
					r:SetPoint("RIGHT", f, "RIGHT")
					r:SetHeight(stationH)
					r.place = s.name
					do local pl, rl = r.pad:GetCenter(), r:GetLeft() pl, rl = tonumber(pl), tonumber(rl) if pl and rl and pl - rl > 150 then r.laneW = pl - rl - 22 end end
					-- (2.28.2) its share of the pool now against its usual share
					local heard = time() - watchFrom
					local usual = not led and heard >= WARMUP and totalRest > 0 and 100 * (tonumber(hour[s.name]) or 0) / totalRest or nil
					local share = usual and 100 * ((tonumber(now5[s.name]) or 0) + PRIOR * usual / 100) / (total5 + PRIOR) or nil
					local gain = share and share - usual or nil
					r.share, r.usual = share, usual
					local want
					local swing = usual and math.max(WARM, SIZE * usual) or 0
					if not gain then want = "warming"
					elseif gain >= math.max(SURGE, BIG * usual) then want = "inferno"
					elseif gain >= swing then want = "hot"
					elseif gain <= -swing then want = "cold"
					else want = "steady" end
					local h = held[s.name]
					if not h or h.heat == "warming" or want == "inferno" or (want ~= h.heat and time() - h.at >= HOLD) then
						if not h or want ~= h.heat then h = { heat = want, at = time() } held[s.name] = h end
					end
					local inferno = h.heat == "inferno"
					if inferno and not burning[s.name] and NS.logLine then NS.logLine("drivers", "g", (L["INFERNO at %s: %d%% of the realm's summons in 5 minutes (usually %d%%)"]):format(s.name, math.floor(share + 0.5), math.floor(usual + 0.5))) end
					burning[s.name] = inferno or nil
					r.heat = h.heat
					r.name:SetText(s.name .. (s.me and L["  |cffb894ff(you)|r"] or ""))
					r.badgeText = inferno and (L["INFERNO  +%d%%"]):format(math.floor(gain + 0.5)) or nil
					local price = s.low and (s.low == s.high and NS.coins(s.low) or (NS.coins(s.low) .. " – " .. NS.coins(s.high))) or ""
					local paceText = led and "" or not share and L["  ·  warming up"] or (L["  ·  %d%% · usual %d%%"]):format(math.floor(share + 0.5), math.floor(usual + 0.5))
					r.hit.s = s
					r.info:SetText(led and L["your crew"] or ("%s%s%s"):format(NS.trafficWords(s),
						price ~= "" and ("  ·  " .. price) or "", paceText))
					-- (2.29.1) the right-hand line never runs over the name or the INFERNO badge: it is cut short instead
					r.badge:SetText(r.badgeText or "")
					r.info:ClearAllPoints()
					r.info:SetPoint("TOPRIGHT", -12, -2)
					r.info:SetPoint("LEFT", r.badgeText and r.badge or r.name, "RIGHT", 8, 0)
					local shown = math.min(MEN, s.waiting)
					for m, p in ipairs(r.men) do
						p:SetShown(m <= shown)
					end
					r.more:SetText(s.waiting > MEN and ("+" .. (s.waiting - MEN)) or (s.waiting == 0 and L["no one waiting"] or ""))
					r.more:SetTextColor((s.waiting == 0 and MUTED or GREEN)[1], (s.waiting == 0 and MUTED or GREEN)[2], (s.waiting == 0 and MUTED or GREEN)[3])
					for b, p in ipairs(r.busy) do
						p:SetShown(b <= (s.busy or 0))
						p:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 1)
					end
				end
			end
			f.lastHead:ClearAllPoints()
			f.lastHead:SetPoint("TOPLEFT", 12, -listTop + 2)
			local last = recent
			if led then
				last = {}
				for _, e in ipairs(recent) do if e.mine and #last < RECENT then last[#last + 1] = e end end
			end
			for i, l in ipairs(list) do
				local e = last[i]
				local y = -(listTop + 16 + (i - 1) * 16)
				l.when:ClearAllPoints()
				l.when:SetPoint("TOPLEFT", 12, y)
				l.place:ClearAllPoints()
				l.place:SetPoint("TOPLEFT", 62, y)
				l.price:ClearAllPoints()
				l.price:SetPoint("TOPRIGHT", -12, y)
				l.when:SetShown(e ~= nil)
				l.place:SetShown(e ~= nil)
				l.price:SetShown(e ~= nil)
				if e then
					l.when:SetText(date("%H:%M", e.t))
					l.when:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
					l.place:SetText(e.place .. (e.mine and L["  |cffb894ff(you)|r"] or ""))
					l.price:SetText(e.price and NS.coins(e.price) or "")
					l.price:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
				end
			end
		end
		-- the motion: pads breathe, waiting riders bob a little, and a landing beams a figure up from the pad
		for i, r in ipairs(rows) do
			if r:IsShown() then
				-- (2.20.2) the pad by heat: hot burns red with flames and beats fast, steady stays purple, cold goes grey and slow
				local heat = r.heat or "steady"
				local fel = heat == "inferno"
				if fel then
					-- white-hot, flickering between fel green and gold, beating fast
					local beat = 0.5 + 0.5 * math.sin(t * 9 + i)
					local g = 0.5 + 0.5 * math.sin(t * 3.1 + i)
					r.pad:SetVertexColor(0.75 + 0.25 * beat, 1, 0.45 + 0.35 * (1 - g), 0.85 + 0.15 * beat)
					r.vortex:SetVertexColor(FEL[1], FEL[2], FEL[3], 1)
					r.vortex:SetAlpha(0.65 + 0.3 * beat)
					-- (2.30.1) spin flat, like the pad: the picture's corners turn inside the squashed oval (not the oval itself)
					local a = -t * 3
					local c, sn = math.cos(a) * 0.7071, math.sin(a) * 0.7071
					r.vortex:SetTexCoord(0.5 - c + sn, 0.5 - sn - c, 0.5 - c - sn, 0.5 - sn + c, 0.5 + c + sn, 0.5 + sn - c, 0.5 + c - sn, 0.5 + sn + c)
					r.column:SetVertexColor(0.6, 1, 0.5, 1)
					r.column:SetAlpha(0.35 + 0.3 * math.sin(t * 4 + i))
					for k, sp in ipairs(r.sparks) do
						local life = (t * 0.7 + sp.seed) % 1
						local a = t * 4 + sp.seed * 10
						sp:ClearAllPoints()
						sp:SetPoint("CENTER", r.pad, "CENTER", math.cos(a) * 22 * (1 - life * 0.7), 4 + life * 46)
						sp:SetVertexColor(life < 0.5 and 0.7 or 1, 1, life < 0.5 and 0.4 or 0.75, 1)
						sp:SetAlpha((1 - life) * 0.95)
					end
					r.badge:SetText(r.badgeText or L["INFERNO"])
					r.badge:SetTextColor(FEL[1], FEL[2], FEL[3])
					r.badge:SetAlpha(0.7 + 0.3 * math.sin(t * 6))
				else
					r.vortex:SetAlpha(0)
					r.column:SetAlpha(0)
					for _, sp in ipairs(r.sparks) do sp:SetAlpha(0) end
					r.badge:SetAlpha(0)
				end
				if fel then
					-- (drawn above)
				elseif heat == "hot" then
					local beat = 0.5 + 0.5 * math.sin(t * 5 + i)
					r.pad:SetVertexColor(1, 0.32 + 0.15 * beat, 0.18, 0.6 + 0.35 * beat)
				elseif heat == "cold" then
					r.pad:SetVertexColor(0.5, 0.49, 0.55, 0.28 + 0.12 * math.sin(t * 0.8 + i))
				elseif heat == "warming" then -- (2.28.1: still learning this place's usual pace)
					r.pad:SetVertexColor(0.62, 0.56, 0.8, 0.3 + 0.1 * math.sin(t * 1.2 + i))
				else
					r.pad:SetVertexColor(0.72, 0.58, 1, 0.45 + 0.2 * math.sin(t * 2 + i))
				end
				for k, fl in ipairs(r.fire) do
					if fel then -- tall fel flames
						local life = ((t * 1.4 + fl.seed) % 1)
						local x = (k - 3) * 10 + math.sin(t * 5 + fl.seed) * 3
						fl:ClearAllPoints()
						fl:SetPoint("BOTTOM", r.pad, "CENTER", x, 2 + life * 34)
						local size = 22 * (1 - life * 0.55)
						fl:SetSize(size * 0.8, size)
						fl:SetVertexColor(0.55 + 0.45 * life, 1, 0.3 + 0.3 * life, 1)
						fl:SetAlpha((1 - life) * (0.8 + 0.2 * math.sin(t * 23 + fl.seed)))
					elseif heat == "hot" then
						local life = ((t * 0.9 + fl.seed) % 1) -- (each flame rises, shrinks and fades, then starts again)
						local x = (k - 3) * 9 + math.sin(t * 3 + fl.seed) * 2
						fl:ClearAllPoints()
						fl:SetPoint("BOTTOM", r.pad, "CENTER", x, 2 + life * 22)
						local size = 14 * (1 - life * 0.6)
						fl:SetSize(size * 0.8, size)
						fl:SetVertexColor(1, 0.75 - life * 0.5, 0.2 - life * 0.15, 1)
						fl:SetAlpha((1 - life) * (0.7 + 0.3 * math.sin(t * 17 + fl.seed)))
					else
						fl:SetAlpha(0)
					end
				end
				-- the waiting line: little green riders bobbing (2.40.0: back to this, from the class colours of 2.37.0)
				for m, p in ipairs(r.men) do
					if p:IsShown() then
						if p.SetRotation then p:SetRotation(0) end
						p:SetTexCoord(0, 1, 0, 1)
						p:SetSize(13, 13)
						p:SetPoint("BOTTOMLEFT", 14 + (m - 1) * 17, 10 + 1.2 * math.max(0, math.sin(t * 3 + m * 0.7 + i)))
						p:SetVertexColor(GREEN[1], GREEN[2], GREEN[3], 1)
						p:SetAlpha(1)
					end
					if r.shadows and r.shadows[m] then r.shadows[m]:SetAlpha(0) end
				end
				local z
				for _, e in ipairs(zaps) do
					if e.place == r.place and t >= e.at and t - e.at < ZAP_FOR then z = e break end
				end
				-- (2.36.0) the extras are off unless a scene uses them
				r.pet:SetAlpha(0) r.walker:SetAlpha(0) r.walkerTop:SetAlpha(0) r.bubble:SetAlpha(0) r.gag:SetAlpha(0)
				r.pet:SetSize(12, 11) r.bubble:SetSize(38, 38)
				if r.aura then r.aura:SetAlpha(0) for _, gl in ipairs(r.glints) do gl:SetAlpha(0) end end
				if r.flyer.SetRotation then r.flyer:SetRotation(0) end
				r.flyer:SetTexCoord(0, 1, 0, 1)
				if z then
					local k = (t - z.at) / ZAP_FOR
					local laneLen = tonumber(r.laneW) or 130 -- (2.40.0: from the left of the row to the pad, so they walk the whole way)
					local tint = z.mine and { 0.78, 0.62, 1 } or { 0.55, 0.95, 1 }
					local act = z.act or "classic"
					local col = CLASS[act] or GREEN
					local function at(x, y, w, h)
						r.flyer:ClearAllPoints()
						r.flyer:SetPoint("BOTTOM", r.pad, "CENTER", x, y)
						r.flyer:SetSize(w or SZ, h or SZ)
					end
					local function spin(a) if r.flyer.SetRotation then r.flyer:SetRotation(a) end end
					local function say(words, c, y)
						r.gag:SetText(words)
						r.gag:SetTextColor(c[1], c[2], c[3])
						r.gag:ClearAllPoints()
						r.gag:SetPoint("BOTTOM", r.flyer, "TOP", 0, y or 2)
						r.gag:SetAlpha(1)
					end
					r.flyer:SetVertexColor(col[1], col[2], col[3], 1)
					r.flyer:SetAlpha(1)
					r.beam:SetAlpha(0)
					if r.live and r.live ~= z.model then r.live:Hide() r.live = nil end
					if z.model and not z.checked then
						z.checked = true
						if emptyModel(z.model) then -- (2.40.1: nothing loaded in it: the 2D figure plays instead)
							if z.act == "real" then z.act = "classic" end
							local was = z.model
							z.model = nil
							if z.cast then for _, e in ipairs(cast) do if e.m == was then e.busyTill = 0 end end end
						end
					end
					if z.model then
						-- (2.38.0) a real character in 3D: my own rider (act "real": walks in, waves, name in gold), or (2.39.0) a player from
						-- around me playing their class's scene; then the portal swallows them, spinning
						local md = z.model
						if r.live ~= md then
							r.live = md
							md:SetParent(r)
							md:SetFrameLevel(r:GetFrameLevel() + 5)
							md:SetAlpha(0)
						end
						local function anim(n) if md.anim ~= n then md.anim = n pcall(md.SetAnimation, md, n) end end
						local function place3(x, y, sc, alpha)
							sc = sc or 1
							md:ClearAllPoints()
							md:SetSize(44 * sc, 62 * sc)
							md:SetPoint("BOTTOM", r.pad, "CENTER", x, y - 8)
							md:SetAlpha(alpha or 1)
						end
						local function face(f) pcall(md.SetFacing, md, f) end
						local function quip(words, c, dy)
							r.gag:SetText(words)
							r.gag:SetTextColor(c[1], c[2], c[3])
							r.gag:ClearAllPoints()
							r.gag:SetPoint("BOTTOM", md, "TOP", 0, dy or -6)
							r.gag:SetAlpha(1)
						end
						local RIGHT, FRONT, LEFT = math.pi / 2, 0, -math.pi / 2
						r.flyer:SetAlpha(0)
						md:Show()
						if act == "real" and r.aura then
							-- (2.40.0) mine: a gold glow behind them and glints circling; a tip makes it brighter, with coins falling
							local pulse = 0.5 + 0.5 * math.sin(t * 4)
							local fadeOut = k >= CHARGE and math.max(0, 1 - (k - CHARGE) / (1 - CHARGE) * 1.5) or 1
							r.aura:ClearAllPoints()
							r.aura:SetPoint("CENTER", md, "CENTER", 0, 0)
							r.aura:SetSize(z.tip and 110 or 84, z.tip and 110 or 84)
							r.aura:SetVertexColor(1, z.tip and 0.82 or 0.78, z.tip and 0.25 or 0.45, 1)
							r.aura:SetAlpha(((z.tip and 0.75 or 0.45) + 0.2 * pulse) * fadeOut * (md:GetAlpha() or 1))
							for g, gl in ipairs(r.glints) do
								if z.tip or g <= 4 then
									gl:ClearAllPoints()
									if z.tip and g > 4 then -- (coins raining down)
										local life = (t * 0.8 + gl.seed) % 1
										gl:SetPoint("CENTER", md, "TOP", (gl.seed - 0.75) * 80, 10 - life * 70)
										gl:SetVertexColor(1, 0.85, 0.2, 1)
										gl:SetSize(8, 8)
										gl:SetAlpha((1 - life) * fadeOut)
									else
										local ang = t * 3 + gl.seed * 6.283
										gl:SetPoint("CENTER", md, "CENTER", math.cos(ang) * 22, math.sin(ang) * 30)
										gl:SetVertexColor(1, 0.9, 0.5, 1)
										gl:SetSize(z.tip and 11 or 8, z.tip and 11 or 8)
										gl:SetAlpha((0.6 + 0.4 * math.sin(t * 9 + g)) * fadeOut)
									end
								end
							end
						end
						if z.gag then
							-- (2.41.0) a comedy turn: walk up (to 0.42), the bit (to 0.82), then the portal pulls them in (to the end).
							-- Animations by the game's numbers: 0 stand, 1 death, 4 walk, 5 run, 6 lie dead, 7 rise, 13 walk backwards,
							-- 37/38 jump, 73 rude, 75 kneel, 77 cry, 78 chicken, 79 beg, 82 flex, 84 point
							local g = z.gag
							local stop = ({ trip = -0.35, scared = -0.5, chicken = -0.35, showoff = -0.3, rude = -0.25, cry = -0.35, point = -0.35, bored = -0.3 })[g] * laneLen
							local yell = { 1, 0.9, 0.55 }
							if k < 0.42 then
								local w = k / 0.42
								local ease = 1 - (1 - w) * (1 - w)
								face(RIGHT)
								place3(-laneLen + (laneLen + stop) * ease, 0, 1, math.min(1, w * 5))
								anim(g == "showoff" and 5 or 4)
								if g == "trip" and w > 0.8 then anim(1) quip(L["Oof!"], yell) end -- (catches a foot right at the end)
							elseif k < 0.82 then
								local b = (k - 0.42) / 0.4
								local x = stop
								if g == "trip" then -- flat on their face, a moment, then back up, dusting off
									if b < 0.45 then anim(6) quip(L["Ow..."], yell) elseif b < 0.7 then anim(7) else face(FRONT) anim(0) quip(L["I meant that."], yell) end
								elseif g == "scared" then -- backs off, then begs
									if b < 0.5 then face(RIGHT) anim(13) x = stop - laneLen * 0.2 * (b / 0.5) quip(L["Is it safe?"], yell)
									else face(FRONT) anim(79) x = stop - laneLen * 0.2 quip(L["Please, no!"], yell) end
								elseif g == "chicken" then -- bawk, then legs it
									if b < 0.45 then face(FRONT) anim(78) quip(L["Bawk bawk!"], yell)
									else face(LEFT) anim(5) x = stop - laneLen * 0.4 * ((b - 0.45) / 0.55) quip(L["Nope nope nope"], yell) end
								elseif g == "showoff" then -- flexes, then takes a run-up and dives in
									if b < 0.55 then face(FRONT) anim(82) quip(L["Watch this!"], yell)
									else face(RIGHT) anim(38) local j = (b - 0.55) / 0.45 x = stop * (1 - j) place3(x, math.sin(j * math.pi) * 18) end
								elseif g == "rude" then -- a rude gesture at the portal
									face(RIGHT) anim(73) quip(L["Pfft. Portals."], yell)
								elseif g == "cry" then -- kneels and cries
									if b < 0.35 then face(FRONT) anim(75) quip(L["I don't wanna go!"], yell) else face(FRONT) anim(77) quip("*sob*", yell) end
								elseif g == "point" then -- points and laughs at the portal, which takes offence
									face(RIGHT) anim(84) quip(L["Ha! Who'd fall for-"], yell)
								elseif g == "bored" then -- waits, and waits
									face(FRONT) anim(0) quip(b < 0.5 and L["Any time now..."] or "*yawn*", yell)
								end
								if not (g == "showoff" and b >= 0.55) then place3(x, 0) end
								r.beam:SetAlpha(b * 0.4)
								r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
								z.gx = x
							else
								-- dragged in from wherever they ended up, spinning
								local z2 = (k - 0.82) / 0.18
								local from = z.gx or stop
								local ang = z2 * 10
								local rad = 20 * (1 - z2)
								place3(from * (1 - z2) + math.cos(ang) * rad, 4 + math.sin(ang) * rad * 0.35, math.max(0.05, 1 - z2 * 0.95), math.max(0, 1 - z2 * z2))
								face(z2 * 25)
								anim(g == "trip" and 1 or 14) -- (stunned)
								if z2 < 0.5 then quip(({ trip = L["Not agaaain-"], scared = L["Aaaah!"], chicken = "BAWK!", showoff = L["Wheee!"], rude = L["Hey!"], cry = L["Waaah!"], point = L["Oh no-"], bored = L["Finally!"] })[g], yell) end
								r.beam:SetAlpha(math.max(0, 0.6 * (1 - z2)))
								r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
							end
							if act == "real" and z.who and k < 0.82 and r.gag:GetAlpha() == 0 then quip(z.who .. (z.tip and L["  tipped!"] or ""), { 1, 0.82, 0.3 }) end
						elseif k < WALK then
							local w = k / WALK
							local ease = 1 - (1 - w) * (1 - w)
							local fade = math.min(1, w * 5)
							face(RIGHT)
							if act == "warrior" then
								if w < 0.55 then place3(-laneLen, 0, 1, fade) anim(0) quip("!", { 1, 0.3, 0.2 })
								else local d = (w - 0.55) / 0.45 place3(-laneLen * (1 - d * d), 0) anim(5) end -- (CHARGE)
							elseif act == "rogue" then place3(-laneLen * (1 - w), 0, 0.92, 0.3 + 0.1 * math.sin(t * 3)) anim(4)
							elseif act == "mage" then
								local hop = math.min(3, math.floor(w * 4))
								local inHop = w * 4 - math.floor(w * 4)
								place3(-laneLen + hop * laneLen / 3, 0, 1, inHop < 0.12 and 0.1 or 1) anim(0)
								if inHop < 0.2 then r.beam:SetAlpha(0.35) r.beam:SetVertexColor(col[1], col[2], col[3], 1) end
							elseif act == "priest" then place3(-laneLen * (1 - ease), 8 + math.sin(t * 3) * 3, 1, fade) anim(0)
							elseif act == "paladin" then
								place3(-laneLen * (1 - ease), 0, 1, fade) anim(4)
								r.bubble:ClearAllPoints() r.bubble:SetPoint("CENTER", md, "CENTER", 0, 0)
								r.bubble:SetSize(58, 58) r.bubble:SetVertexColor(1, 0.85, 0.35, 1) r.bubble:SetAlpha(0.7)
							elseif act == "druid" then place3(-laneLen * (1 - ease), 2, 1, fade) face(-t * 12) anim(5) -- (spinning in)
							elseif act == "shaman" then place3(-laneLen * (1 - ease), math.abs(math.sin(t * 6)) * 11, 1, fade) anim(5)
							else place3(-laneLen * (1 - ease), 0, 1, fade) anim(4) end -- (my rider, the warlock, anyone)
							if act == "real" and z.who then quip(z.who .. (z.tip and L["  tipped!"] or ""), { 1, 0.82, 0.3 }) end
						elseif k < CHARGE then
							local c = (k - WALK) / (CHARGE - WALK)
							place3(0, 0)
							r.beam:SetAlpha(c * 0.6)
							r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
							if act == "real" then face(FRONT) anim(66) if z.who then quip(z.who .. (z.tip and L["  tipped!"] or ""), { 1, 0.82, 0.3 }) end
							elseif act == "warrior" then face(t * 25) anim(0) quip(L["Whirlwind!"], col)
							elseif act == "rogue" then face(RIGHT) anim(0) place3(0, 0, 0.92, c < 0.3 and 0.35 or 1) if c >= 0.3 then quip("!", { 1, 0.2, 0.2 }) end
							elseif act == "mage" then face(FRONT) anim(0) quip("*blink*", col)
							elseif act == "priest" then face(FRONT) anim(0) place3(0, 8 + math.sin(t * 3) * 3) r.beam:SetAlpha(c * 0.9) r.beam:SetVertexColor(1, 1, 0.85, 1)
							elseif act == "paladin" then face(FRONT) anim(0)
								r.bubble:ClearAllPoints() r.bubble:SetPoint("CENTER", md, "CENTER", 0, 0)
								r.bubble:SetSize(58, 58) r.bubble:SetVertexColor(1, 0.85, 0.35, 1) r.bubble:SetAlpha(0.7 + 0.3 * math.sin(t * 12)) quip(L["Bubble!"], col)
							elseif act == "druid" then face(-t * 4) anim(0) quip(L["Moonkin!"], col)
							elseif act == "warlock" then -- second thoughts: turns round and walks off
								local back = math.min(1, c * 1.6)
								place3(-24 * back, 0) face(-RIGHT) anim(4)
								if c > 0.3 then quip(L["Nope!"], col) end
							elseif act == "shaman" then face(FRONT) place3(0, math.abs(math.sin(t * 8)) * 4) anim(0)
							else face(FRONT) anim(0) end
						else
							local z2 = (k - CHARGE) / (1 - CHARGE)
							local from = act == "warlock" and -24 or 0
							local ang, rad = z2 * 11, (20 + math.abs(from) * 0.5) * (1 - z2)
							place3(math.cos(ang) * rad, 4 + math.sin(ang) * rad * 0.35, math.max(0.05, 1 - z2 * 0.95), math.max(0, 1 - z2 * z2))
							face(z2 * 25) -- (spun round and round)
							anim(0)
							r.beam:SetAlpha(math.max(0, 0.6 * (1 - z2)))
							r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
							if act == "warlock" and z2 < 0.4 then quip(L["Nooo-"], col)
							elseif act == "paladin" and z2 < 0.25 then
								r.bubble:ClearAllPoints() r.bubble:SetPoint("CENTER", r.pad, "CENTER", 0, 14)
								r.bubble:SetSize(58 + z2 * 120, 58 + z2 * 120) r.bubble:SetAlpha(0.8 * (1 - z2 * 4))
							end
						end
					elseif act == "classic" then
						-- a rider walks in along the lane, stops on the pad as the light comes up, then is stretched thin and beamed away
						r.flyer:ClearAllPoints()
						if k < WALK then
							local w = k / WALK
							local ease = 1 - (1 - w) * (1 - w)
							local step = math.abs(math.sin(t * 9)) * 2.2
							r.flyer:SetPoint("BOTTOM", r.pad, "CENTER", -laneLen * (1 - ease), 2 + step)
							r.flyer:SetSize(14, 14)
							r.flyer:SetVertexColor(GREEN[1], GREEN[2], GREEN[3], 1)
							r.flyer:SetAlpha(math.min(1, w * 5))
						elseif k < CHARGE then
							local c = (k - WALK) / (CHARGE - WALK)
							r.flyer:SetPoint("BOTTOM", r.pad, "CENTER", 0, 2)
							r.flyer:SetSize(14, 14)
							local m = 1 - c
							r.flyer:SetVertexColor(GREEN[1] * m + tint[1] * c, GREEN[2] * m + tint[2] * c, GREEN[3] * m + tint[3] * c, 1)
							r.beam:SetAlpha(c * (0.75 + 0.25 * math.sin(t * 20)))
							r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
						else
							local z2 = (k - CHARGE) / (1 - CHARGE)
							r.flyer:SetPoint("BOTTOM", r.pad, "CENTER", 0, 2 + 50 * z2 * z2)
							r.flyer:SetSize(14 * (1 - 0.7 * z2), 14 * (1 + 1.4 * z2))
							r.flyer:SetVertexColor(1, 1, 1, 1)
							r.flyer:SetAlpha(math.max(0, 1 - z2 * 1.2))
							r.beam:SetAlpha(math.max(0, 1 - z2))
							r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
						end
					elseif k < WALK then
						-- coming in, each their own way
						local w = k / WALK
						local ease = 1 - (1 - w) * (1 - w)
						local step = math.abs(math.sin(t * 9)) * 2
						r.flyer:SetAlpha(math.min(1, w * 6))
						if act == "warrior" then -- waits, then CHARGES
							if w < 0.6 then at(-laneLen, 2 + math.abs(math.sin(t * 14)) * 1) say("!", { 1, 0.3, 0.2 }, 0)
							else local d = (w - 0.6) / 0.4 at(-laneLen * (1 - d * d), 2) spin(-0.35) end
						elseif act == "rogue" then -- sneaks in, crouched, half seen
							at(-laneLen * (1 - w), 2, SZ, SZ * 0.7)
							r.flyer:SetAlpha(0.3 + 0.1 * math.sin(t * 3))
						elseif act == "mage" then -- blinks in three hops
							local hop = math.min(3, math.floor(w * 4))
							local inHop = w * 4 - math.floor(w * 4)
							at(-laneLen + hop * laneLen / 3, 2)
							r.flyer:SetAlpha(inHop < 0.12 and 0.15 or 1)
							if inHop < 0.2 then r.beam:SetAlpha(0.35) r.beam:SetVertexColor(col[1], col[2], col[3], 1) end
						elseif act == "priest" then -- floats in
							at(-laneLen * (1 - ease), 9 + math.sin(t * 3) * 3)
						elseif act == "paladin" then -- walks in proud, in a bubble
							at(-laneLen * (1 - ease), 2 + step)
							r.bubble:ClearAllPoints() r.bubble:SetPoint("CENTER", r.flyer, "CENTER", 0, 0)
							r.bubble:SetVertexColor(1, 0.85, 0.35, 1) r.bubble:SetAlpha(0.8)
						elseif act == "hunter" then -- with the pet hopping behind
							at(-laneLen * (1 - ease), 2 + step)
							r.pet:ClearAllPoints() r.pet:SetPoint("BOTTOM", r.flyer, "BOTTOM", -19, math.abs(math.sin(t * 12)) * 3)
							r.pet:SetVertexColor(0.8, 0.6, 0.35, 1) r.pet:SetAlpha(1)
						elseif act == "druid" then -- cartwheels
							at(-laneLen * (1 - ease), 5)
							spin(-t * 10)
						elseif act == "warlock" then -- strolls in
							at(-laneLen * (1 - ease), 2 + step)
						elseif act == "shaman" then -- big bounces
							at(-laneLen * (1 - ease), 2 + math.abs(math.sin(t * 6)) * 11)
						elseif act == "granny" then -- her walker, tiny steps, in no hurry
							at(-laneLen * 0.55 * (1 - w), 2 + math.abs(math.sin(t * 5)) * 0.8, SZ * 0.85, SZ * 0.85)
							r.walker:ClearAllPoints() r.walker:SetPoint("BOTTOMLEFT", r.flyer, "BOTTOMRIGHT", 3, 0) r.walker:SetAlpha(1)
							r.walkerTop:ClearAllPoints() r.walkerTop:SetPoint("BOTTOMRIGHT", r.walker, "TOPRIGHT", 0, 0) r.walkerTop:SetAlpha(1)
						end
					elseif k < CHARGE then
						-- on the pad: the moment
						local c = (k - WALK) / (CHARGE - WALK)
						at(0, 2)
						r.beam:SetAlpha(c * 0.5)
						r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
						if act == "warrior" then spin(t * 25) say(L["Whirlwind!"], col)
						elseif act == "rogue" then at(0, 2, SZ, SZ * 0.7) r.flyer:SetAlpha(c < 0.3 and 0.35 or 1) if c >= 0.3 then say("!", { 1, 0.2, 0.2 }, 0) end
						elseif act == "mage" then at(0, 2) say("*blink*", col)
						elseif act == "priest" then at(0, 9 + math.sin(t * 3) * 3) r.beam:SetAlpha(c * 0.8) r.beam:SetVertexColor(1, 1, 0.85, 1)
						elseif act == "paladin" then
							r.bubble:ClearAllPoints() r.bubble:SetPoint("CENTER", r.flyer, "CENTER", 0, 0)
							r.bubble:SetVertexColor(1, 0.85, 0.35, 1) r.bubble:SetAlpha(0.8 + 0.2 * math.sin(t * 12)) say(L["Bubble!"], col)
						elseif act == "hunter" then
							r.pet:ClearAllPoints() r.pet:SetPoint("BOTTOM", r.flyer, "BOTTOM", -17, 0)
							r.pet:SetVertexColor(0.8, 0.6, 0.35, 1) r.pet:SetAlpha(1)
						elseif act == "druid" then at(0, 3) spin(-t * 4) say(L["Moonkin!"], col)
						elseif act == "warlock" then -- has second thoughts: turns round and tries to walk off
							local back = math.min(1, c * 1.6)
							at(-22 * back, 2 + math.abs(math.sin(t * 9)) * 2)
							r.flyer:SetTexCoord(1, 0, 0, 1)
							if c > 0.3 then say(L["Nope!"], col) end
						elseif act == "shaman" then at(0, 2 + math.abs(math.sin(t * 8)) * 4)
						elseif act == "granny" then
							at(0, 2, SZ * 0.85, SZ * 0.85)
							r.walker:ClearAllPoints() r.walker:SetPoint("BOTTOMLEFT", r.flyer, "BOTTOMRIGHT", 3, 0) r.walker:SetAlpha(1)
							r.walkerTop:ClearAllPoints() r.walkerTop:SetPoint("BOTTOMRIGHT", r.walker, "TOPRIGHT", 0, 0) r.walkerTop:SetAlpha(1)
							say(L["Ooh!"], col)
						end
					else
						-- the portal swallows them: a shrinking spiral into the middle
						local z2 = (k - CHARGE) / (1 - CHARGE)
						local from = act == "warlock" and -22 or 0
						local ang, rad = z2 * 11, (20 + math.abs(from) * 0.5) * (1 - z2)
						local size = SZ * (1 - 0.85 * z2)
						at(math.cos(ang) * rad, 4 + math.sin(ang) * rad * 0.35, size, size)
						spin(z2 * 18)
						local m = 1 - z2
						r.flyer:SetVertexColor(col[1] * m + tint[1] * z2, col[2] * m + tint[2] * z2, col[3] * m + tint[3] * z2, 1)
						r.flyer:SetAlpha(math.max(0, 1 - z2 * z2))
						r.beam:SetAlpha(math.max(0, 0.6 * (1 - z2)))
						r.beam:SetVertexColor(tint[1], tint[2], tint[3], 1)
						if act == "hunter" then
							r.pet:ClearAllPoints() r.pet:SetPoint("CENTER", r.pad, "CENTER", math.cos(ang + 2) * rad, 4 + math.sin(ang + 2) * rad * 0.35)
							r.pet:SetSize(12 * (1 - 0.8 * z2), 11 * (1 - 0.8 * z2)) r.pet:SetAlpha(math.max(0, 1 - z2))
						elseif act == "paladin" and z2 < 0.25 then -- the bubble pops
							r.bubble:ClearAllPoints() r.bubble:SetPoint("CENTER", r.pad, "CENTER", 0, 10)
							r.bubble:SetSize(38 + z2 * 100, 38 + z2 * 100) r.bubble:SetAlpha(0.8 * (1 - z2 * 4))
						elseif act == "warlock" and z2 < 0.4 then say(L["Nooo-"], col)
						end
					end
					local rise, risen = 0, false -- (2.41.0: written out plainly; the "+1" rises once the portal takes them)
					if k >= CHARGE then rise, risen = (k - CHARGE) / (1 - CHARGE), true end
					r.plus:SetText("+1" .. (z.price and ("  " .. NS.coins(z.price)) or ""))
					r.plus:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
					r.plus:ClearAllPoints()
					local lift = 26 + 10 * rise
					r.plus:SetPoint("BOTTOM", r.pad, "TOP", 0, lift)
					local pa = 0
					if risen then pa = math.max(0, 1 - rise * 0.8) end
					r.plus:SetAlpha(pa)
				else
					r.beam:SetAlpha(0)
					r.flyer:SetAlpha(0)
					r.plus:SetAlpha(0)
					if r.live then r.live:Hide() r.live = nil end
				end
			end
		end
	end)
end
function NS.trafficFrame() return frame end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
	C_Timer.After(0.8, function()
		if not hud then return end
		local ok, why = pcall(build)
		if not ok then say(L["The Traffic app couldn't start: "] .. tostring(why)) end
	end)
end)
-- counts change while the app is closed too: a quiet scan every 5 s keeps the landings (and their times) coming
C_Timer.NewTicker(5, function() if not (frame and frame:IsShown()) and W.drivers then pcall(keep) pcall(places) end end)
end)()

---------------------------------------------------------------------------
-- (2.20.0) Stats: the tablet's fifth app. Which price earned me most, at each place.
--   Rides and gold: Wuber's own ride log for this account (W.db.drive.log.rides: "time,copper,name,dest,how,price[,first]"),
--   read only, so there is history from the first look. Gold an hour: the time I was open (or busy) at each price and place,
--   which only the HUD records (WuberHudDB.priceTime[day]["place|price"] = seconds), from 2.20.0 on; a price with under
--   30 minutes recorded shows its rides but no rate yet. Kept 35 days.
---------------------------------------------------------------------------
;(function()
local TICK, MIN_SEC, KEEP_DAYS, SHOW_PLACES, SHOW_PRICES = 10, 1800, 35, 3, 4
local GREEN, GOLD, MUTED = { 0.36, 0.9, 0.45 }, { 1, 0.82, 0.3 }, { 0.55, 0.53, 0.63 }
local frame, period = nil, 7

local function placeName(dest) return tostring(W.PlaceLabel and W.PlaceLabel(dest) or dest) end
local function today() return date("%Y%m%d") end
local function ptime()
	if type(WuberHudDB.priceTime) ~= "table" then WuberHudDB.priceTime = {} end
	return WuberHudDB.priceTime
end

-- every TICK s while open: the time goes to today's place and price
C_Timer.NewTicker(TICK, function()
	if type(WuberHudDB) ~= "table" then return end
	local m = NS.model
	if type(m) ~= "table" or (m.status ~= "OPEN" and m.status ~= "FULL") or not m.place or not m.price then return end
	local all = ptime()
	local day = today()
	local d = all[day]
	if not d then
		d = {}
		all[day] = d
		local cut = date("%Y%m%d", time() - KEEP_DAYS * 86400)
		for k in pairs(all) do if k < cut then all[k] = nil end end
	end
	local key = placeName(m.place) .. "|" .. tostring(m.price)
	d[key] = (d[key] or 0) + TICK
end)

-- (2.20.5, Wuber 3.0.2) A regular's lower fare: Wuber logs the lower price for that ride. The ride still belongs to the price I
-- was asking then, so the price asked is kept beside it (only for those rides, kept KEEP_DAYS) and Stats counts it there.
local function regs()
	if type(WuberHudDB.regularRides) ~= "table" then WuberHudDB.regularRides = {} end
	return WuberHudDB.regularRides
end
W.Listen("DRIVE_PAID", function(name, copper, _, _, mine, _, price)
	if type(WuberHudDB) ~= "table" or not NS.ours(mine) then return end
	local m, paid = NS.model, tonumber(price) or 0
	if mine == false and paid > 0 and type(name) == "string" then -- (Wuber's crew lines hold no price: kept here)
		local kept, from = WuberHudDB.crewPaid, time() - KEEP_DAYS * 86400
		if type(kept) ~= "table" then kept = {} WuberHudDB.crewPaid = kept end
		while kept[1] and ((tonumber(kept[1].t) or 0) < from or #kept >= 3000) do table.remove(kept, 1) end
		kept[#kept + 1] = { t = time(), n = W.Key(name), p = paid }
	end
	local ask = type(m) == "table" and tonumber(m.price) or nil
	if not ask or paid <= 0 or paid >= ask or type(name) ~= "string" then return end
	local list, cut = regs(), time() - KEEP_DAYS * 86400
	while list[1] and (tonumber(list[1].t) or 0) < cut do table.remove(list, 1) end
	list[#list + 1] = { t = time(), n = W.Key(name), p = paid, ask = ask }
end)
-- The price I was asking for this logged ride: the kept one for a regular's ride, else the logged price.
local function askedFor(at, name, price)
	local list = WuberHudDB.regularRides
	if type(list) ~= "table" or #list == 0 or not name or name == "" then return price end
	local key = W.Key(name)
	for i = #list, 1, -1 do
		local e = list[i]
		if e.n == key and e.p == price and math.abs((tonumber(e.t) or 0) - at) <= 300 then return tonumber(e.ask) or price end
	end
	return price
end

-- The price of a ride the crew was paid for: the kept one; for one from before, the gold itself when I asked exactly that there that day.
local function crewPrice(at, name, place, copper)
	local kept, k = WuberHudDB.crewPaid, name and W.Key(name)
	for i = type(kept) == "table" and #kept or 0, 1, -1 do
		local e = kept[i]
		if (tonumber(e.t) or 0) < at - 60 then break end
		if e.n == k and math.abs((tonumber(e.t) or 0) - at) <= 5 then return tonumber(e.p) end
	end
	local day = ptime()[date("%Y%m%d", at)]
	return type(day) == "table" and day[place .. "|" .. copper] and copper or nil
end

-- { [place] = { name, rides, copper, prices = { [price] = { price, rides, copper, sec } } } } for the last `days`
local function gather(days)
	local from = time() - days * 86400
	local out = {}
	local function slot(place, price)
		local p = out[place]
		if not p then p = { name = place, rides = 0, copper = 0, prices = {} }; out[place] = p end
		local s = p.prices[price]
		if not s then s = { price = price, rides = 0, copper = 0, sec = 0 }; p.prices[price] = s end
		return p, s
	end
	local log = type(W.db) == "table" and type(W.db.drive) == "table" and type(W.db.drive.log) == "table" and W.db.drive.log.rides
	if type(log) == "table" then
		for i = #log, 1, -1 do
			local f = {}
			for x in (tostring(log[i]) .. ","):gmatch("([^,]*),") do f[#f + 1] = x end
			local at, copper, price = tonumber(f[1]), tonumber(f[2]), tonumber(f[6])
			if at and at < from then break end
			if at and copper and price and price > 0 and f[4] and f[4] ~= "" then
				local p, s = slot(placeName(f[4]), askedFor(at, f[3], price))
				s.copper, p.copper = s.copper + copper, p.copper + copper
				if f[7] ~= "0" then s.rides, p.rides = s.rides + 1, p.rides + 1 end -- ("0": more gold for a ride paid before)
			end
		end
	end
	NS.rideLines(function(line, crew)
		if not crew then return end
		local f = {}
		for x in (line .. ","):gmatch("([^,]*),") do f[#f + 1] = x end
		local at, copper = tonumber(f[1]), tonumber(f[2])
		if not at or at < from or not copper or not f[4] or f[4] == "" then return end
		local place = placeName(f[4])
		local price = crewPrice(at, f[3], place, copper)
		if not price then return end
		local p, s = slot(place, askedFor(at, f[3], price))
		s.copper, p.copper = s.copper + copper, p.copper + copper
		if f[7] ~= "0" then s.rides, p.rides = s.rides + 1, p.rides + 1 end
	end)
	local cut = date("%Y%m%d", from)
	for day, d in pairs(ptime()) do
		if day >= cut and type(d) == "table" then
			for key, sec in pairs(d) do
				local place, price = key:match("^(.*)|(%d+)$")
				price = tonumber(price)
				if place and price then
					local _, s = slot(place, price)
					s.sec = s.sec + (tonumber(sec) or 0)
				end
			end
		end
	end
	local list = {}
	for _, p in pairs(out) do
		local prices = {}
		for _, s in pairs(p.prices) do
			s.rate = s.sec >= MIN_SEC and s.copper / (s.sec / 3600) or nil
			if s.rides > 0 or s.sec >= 600 then prices[#prices + 1] = s end
		end
		table.sort(prices, function(a, b) return a.price < b.price end)
		p.list = prices
		if #prices > 0 then list[#list + 1] = p end
	end
	table.sort(list, function(a, b) return a.copper > b.copper end)
	return list
end
NS.statsOf = gather -- (for the tests)

local function text(parent, size, justify, weight)
	local fs = T and T.Text(parent, size or "caption", "white", justify or "LEFT", weight or "medium") or NS.text(parent, justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end
local function gold(copper)
	if not copper then return "-" end
	local g = copper / 10000
	return (g >= 10 and ("%d"):format(math.floor(g + 0.5)) or ("%.1f"):format(g)) .. L[" gold"]
end

local function build()
	local f = CreateFrame("Frame", "WuberHudStats", hud)
	frame = f
	f:SetSize(420, 420)
	f.baseW, f.baseH = 420, 420
	f:Hide()
	local head = text(f, "sub", "LEFT", "bold")
	head:SetPoint("TOPLEFT", 12, -10)
	head:SetText(L["Which price earned most"])
	f.tabs = {}
	for i, days in ipairs({ 7, 30 }) do
		local b = CreateFrame("Button", nil, f)
		b:SetSize(64, 20)
		b:SetPoint("TOPRIGHT", -12 - (2 - i) * 68, -8)
		b.bg = b:CreateTexture(nil, "BACKGROUND")
		b.bg:SetAllPoints()
		b.label = text(b, "caption", "CENTER")
		b.label:SetPoint("CENTER")
		b.label:SetText(days .. L[" days"])
		b:SetScript("OnClick", function() period = days f.draw() end)
		b.days = days
		f.tabs[i] = b
	end
	-- (2.20.6) Table or Chart (WuberHudDB.statsView)
	f.views = {}
	for i, v in ipairs({ { "table", L["Table"] }, { "chart", L["Chart"] } }) do
		local b = CreateFrame("Button", nil, f)
		b:SetSize(64, 18)
		b:SetPoint("TOPRIGHT", -12 - (2 - i) * 68, -32)
		b.bg = b:CreateTexture(nil, "BACKGROUND")
		b.bg:SetAllPoints()
		b.label = text(b, "caption", "CENTER")
		b.label:SetPoint("CENTER")
		b.label:SetText(v[2])
		b:SetScript("OnClick", function() WuberHudDB.statsView = v[1] f.draw() end)
		b.view = v[1]
		f.views[i] = b
	end
	f.segs, f.ctexts = {}, {}
	f.cols = text(f, "caption", "LEFT")
	f.cols:SetPoint("TOPLEFT", 12, -36)
	f.cols:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	f.lines = {}
	local function line(i)
		local l = f.lines[i]
		if l then return l end
		l = {}
		l.a = text(f, "caption", "LEFT")
		l.b = text(f, "caption", "RIGHT")
		l.c = text(f, "caption", "RIGHT")
		l.d = text(f, "caption", "RIGHT")
		l.bar = f:CreateTexture(nil, "BORDER")
		l.bar:SetColorTexture(GREEN[1], GREEN[2], GREEN[3], 0.16)
		f.lines[i] = l
		return l
	end
	f.note = text(f, "caption", "LEFT")
	f.note:SetWordWrap(true)
	f.note:SetJustifyV("TOP")
	f.note:SetTextColor(MUTED[1], MUTED[2], MUTED[3])

	-- (2.20.6) The chart: one bar a place, as long as its gold (the top place fills the width), cut into the fares it came from.
	-- A fare has one colour on every bar (the seven that earned most; the rest grey). Returns the y under it.
	local PALETTE = { { 0.72, 0.58, 1 }, { 1, 0.78, 0.3 }, { 0.36, 0.85, 0.5 }, { 0.38, 0.7, 1 }, { 1, 0.52, 0.32 },
		{ 1, 0.5, 0.75 }, { 0.3, 0.85, 0.82 } }
	local OTHER = { 0.5, 0.5, 0.56 }
	local function seg(i)
		local t = f.segs[i]
		if not t then t = f:CreateTexture(nil, "ARTWORK") f.segs[i] = t end
		t:ClearAllPoints()
		t:Show()
		return t
	end
	local function ctext(i, justify)
		local t = f.ctexts[i]
		if not t then t = text(f, "caption", justify or "LEFT") f.ctexts[i] = t end
		t:ClearAllPoints()
		t:SetJustifyH(justify or "LEFT")
		t:SetTextColor(1, 1, 1)
		t:Show()
		return t
	end
	function f.chart(list, W_)
		local y, si, ti = -56, 0, 0
		local inner = W_ - 24
		if #list == 0 then
			ti = ti + 1
			local t = ctext(ti)
			t:SetPoint("TOPLEFT", 12, y)
			t:SetText(L["No rides in the last "] .. period .. L[" days yet."])
			t:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
			return y - 18
		end
		local places = {}
		for i = 1, math.min(SHOW_PLACES + 1, #list) do places[i] = list[i] end
		-- colours: the fares that earned most over the places shown
		local fareGold = {}
		for _, p in ipairs(places) do for _, s in ipairs(p.list) do fareGold[s.price] = (fareGold[s.price] or 0) + s.copper end end
		local fares = {}
		for price, c in pairs(fareGold) do if c > 0 then fares[#fares + 1] = price end end
		table.sort(fares, function(a, b) return fareGold[a] > fareGold[b] end)
		local colourOf, legend, other = {}, {}, false
		for i, price in ipairs(fares) do
			if i <= #PALETTE then colourOf[price] = PALETTE[i] legend[#legend + 1] = price else other = true end
		end
		table.sort(legend)
		-- the key, in rows
		local x = 12
		local function key(col, label)
			ti = ti + 1
			local t = ctext(ti)
			t:SetText(label)
			local w = (t.GetUnboundedStringWidth and t:GetUnboundedStringWidth() or t:GetStringWidth() or 40) + 26
			if x + w > W_ - 12 then x, y = 12, y - 16 end
			si = si + 1
			local sw = seg(si)
			sw:SetColorTexture(col[1], col[2], col[3], 1)
			sw:SetSize(10, 10)
			sw:SetPoint("TOPLEFT", x, y - 1)
			t:SetPoint("TOPLEFT", x + 14, y)
			x = x + w
		end
		for _, price in ipairs(legend) do key(colourOf[price], NS.coins(price)) end
		if other then key(OTHER, "other") end
		y = y - 24
		local top = places[1].copper > 0 and places[1].copper or 1
		for _, p in ipairs(places) do
			ti = ti + 1
			local name = ctext(ti)
			name:SetPoint("TOPLEFT", 12, y)
			name:SetText(p.name)
			ti = ti + 1
			local sum = ctext(ti, "RIGHT")
			sum:SetPoint("TOPRIGHT", -12, y)
			sum:SetText((L["%s  ·  %d rides"]):format(gold(p.copper), p.rides))
			sum:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
			y = y - 16
			si = si + 1
			local track = seg(si)
			track:SetColorTexture(1, 1, 1, 0.05)
			track:SetPoint("TOPLEFT", 12, y)
			track:SetSize(inner, 18)
			local full = math.max(2, inner * p.copper / top)
			local bx = 12
			local parts = {}
			for _, s in ipairs(p.list) do if s.copper > 0 then parts[#parts + 1] = s end end -- (cheapest first, left to right)
			local otherC = 0
			for _, s in ipairs(parts) do if not colourOf[s.price] then otherC = otherC + s.copper end end
			local function block(copper, col)
				if copper <= 0 or p.copper <= 0 then return end
				local w = full * copper / p.copper
				if w < 1 then return end
				si = si + 1
				local b = seg(si)
				b:SetColorTexture(col[1], col[2], col[3], 0.85)
				b:SetPoint("TOPLEFT", bx, y)
				b:SetSize(math.max(1, w - 1), 18)
				local pct = math.floor(100 * copper / p.copper + 0.5)
				if w >= 34 then
					ti = ti + 1
					local t = ctext(ti, "CENTER")
					t:SetPoint("CENTER", b, "CENTER", 0, 0)
					t:SetText(pct .. "%")
					t:SetTextColor(0.08, 0.06, 0.12)
				end
				bx = bx + w
			end
			for _, s in ipairs(parts) do if colourOf[s.price] then block(s.copper, colourOf[s.price]) end end
			block(otherC, OTHER)
			y = y - 22
			local best, rate = nil, 0
			for _, s in ipairs(p.list) do if s.rate and s.rate > rate then best, rate = s, s.rate end end
			if best then
				ti = ti + 1
				local t = ctext(ti)
				t:SetPoint("TOPLEFT", 12, y)
				t:SetText((L["Best gold an hour: %s at %s"]):format(gold(rate), NS.coins(best.price)))
				t:SetTextColor(GREEN[1], GREEN[2], GREEN[3])
				y = y - 16
			end
			y = y - 8
		end
		return y
	end

	function f.draw()
		for _, b in ipairs(f.tabs) do
			local on = b.days == period
			b.bg:SetColorTexture(0.72, 0.58, 1, on and 0.28 or 0.08)
			b.label:SetTextColor(on and 1 or 0.7, on and 1 or 0.68, on and 1 or 0.78)
		end
		local view = WuberHudDB.statsView == "chart" and "chart" or "table"
		for _, b in ipairs(f.views) do
			local on = b.view == view
			b.bg:SetColorTexture(0.72, 0.58, 1, on and 0.28 or 0.08)
			b.label:SetTextColor(on and 1 or 0.7, on and 1 or 0.68, on and 1 or 0.78)
		end
		local W_ = f:GetWidth()
		f.cols:SetText(view == "chart" and L["Where your gold came from"] or L["price"])
		local list = gather(period)
		for _, l in pairs(f.lines) do l.a:Hide() l.b:Hide() l.c:Hide() l.d:Hide() l.bar:Hide() end
		for _, t in ipairs(f.segs) do t:Hide() end
		for _, t in ipairs(f.ctexts) do t:Hide() end
		local y, n = -54, 0
		if view == "chart" then
			y = f.chart(list, W_)
			f.note:ClearAllPoints()
			f.note:SetPoint("TOPLEFT", 12, y - 8)
			f.note:SetWidth(W_ - 24)
			f.note:SetText(L["Each bar is a place, as long as the gold it earned; the colours are the fares it came from. Gold from Wuber's own ride log."])
			return
		end
		local function put(a, b, c, d, colour, barK)
			n = n + 1
			local l = line(n)
			for _, fs in ipairs({ l.a, l.b, l.c, l.d }) do fs:ClearAllPoints() fs:Show() end
			l.a:SetPoint("TOPLEFT", 12, y)
			l.b:SetPoint("TOPRIGHT", -232, y)
			l.c:SetPoint("TOPRIGHT", -132, y)
			l.d:SetPoint("TOPRIGHT", -12, y)
			l.a:SetText(a) l.b:SetText(b or "") l.c:SetText(c or "") l.d:SetText(d or "")
			local col = colour or { 1, 1, 1 }
			l.a:SetTextColor(col[1], col[2], col[3])
			l.d:SetTextColor((colour == GREEN and GREEN or GOLD)[1], (colour == GREEN and GREEN or GOLD)[2], (colour == GREEN and GREEN or GOLD)[3])
			l.b:SetTextColor(0.85, 0.83, 0.9) l.c:SetTextColor(0.85, 0.83, 0.9)
			if barK then
				l.bar:ClearAllPoints()
				l.bar:SetPoint("TOPRIGHT", -12, y + 2)
				l.bar:SetSize(math.max(2, 100 * barK), 16)
				l.bar:Show()
			end
			y = y - 18
		end
		if #list == 0 then
			put(L["No rides in the last "] .. period .. L[" days yet."], nil, nil, nil, MUTED)
		end
		for i = 1, math.min(SHOW_PLACES, #list) do
			local p = list[i]
			y = y - 6
			put(p.name, p.rides .. (p.rides == 1 and L[" ride"] or L[" rides"]), gold(p.copper), L["gold an hour"], nil)
			local lastHead = f.lines[n]
			lastHead.a:SetTextColor(1, 1, 1)
			lastHead.b:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
			lastHead.c:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
			lastHead.d:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
			local best, top = nil, 0
			for _, s in ipairs(p.list) do if s.rate and s.rate > top then best, top = s, s.rate end end
			-- (2.20.6) the prices that earned most here (and the one I ask now), shown cheapest first; the rest on one line.
			-- (2.20.0-2.20.5 showed the cheapest five, so a higher price, often the one asked now, could fall off the end.)
			local pick, byGold = {}, {}
			for _, s in ipairs(p.list) do byGold[#byGold + 1] = s end
			table.sort(byGold, function(a, b) return a.copper > b.copper end)
			local m = NS.model
			local now = type(m) == "table" and m.place and placeName(m.place) == p.name and tonumber(m.price) or nil
			for _, s in ipairs(byGold) do if s.price == now then pick[s] = true end end
			local k = now and 1 or 0
			for _, s in ipairs(byGold) do
				if k >= SHOW_PRICES then break end
				if not pick[s] then pick[s], k = true, k + 1 end
			end
			local restR, restC, restN = 0, 0, 0
			for _, s in ipairs(p.list) do
				if not pick[s] then restR, restC, restN = restR + s.rides, restC + s.copper, restN + 1 end
			end
			for _, s in ipairs(p.list) do
				if pick[s] then
					local isBest = best == s and #p.list > 1
					local rate = s.rate and gold(s.rate) or (s.sec > 0 and (L["%dm open"]):format(math.floor(s.sec / 60)) or L["not timed yet"])
					put(L["   at "] .. NS.coins(s.price) .. (isBest and L["  |cff5ce673best|r"] or ""), s.rides .. (s.rides == 1 and L[" ride"] or L[" rides"]), gold(s.copper), rate,
						isBest and GREEN or nil, s.rate and top > 0 and s.rate / top or nil)
					if not s.rate then f.lines[n].d:SetTextColor(MUTED[1], MUTED[2], MUTED[3]) end
					if s.price == now then f.lines[n].a:SetText(f.lines[n].a:GetText() .. L["  |cffb894ff(now)|r"]) end
				end
			end
			if restN > 0 then
				put((L["   %d other price%s"]):format(restN, restN == 1 and "" or "s"), restR .. (restR == 1 and L[" ride"] or L[" rides"]), gold(restC), "", MUTED)
				f.lines[n].d:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
			end
		end
		local first
		for day in pairs(ptime()) do if not first or day < first then first = day end end
		f.note:ClearAllPoints()
		f.note:SetPoint("TOPLEFT", 12, y - 10)
		f.note:SetWidth(W_ - 24)
		f.note:SetText(L["Rides and gold come from Wuber's own ride log. Gold an hour counts the time you were open at that price, which the HUD only records"]
			.. (first and (L[" since "] .. first:sub(7, 8) .. "/" .. first:sub(5, 6)) or L[" from now on"]) .. L["; a price needs 30 minutes open before it gets a rate."])
	end
	local wait = 0
	f:SetScript("OnShow", function() wait = 0 end)
	f:SetScript("OnUpdate", function(_, dt)
		wait = wait - dt
		if wait > 0 then return end
		wait = 5
		local ok, why = pcall(f.draw)
		if not ok and not f.told then f.told = true geterrorhandler()("Wuber HUD stats: " .. tostring(why)) end
	end)
end
function NS.statsFrame() return frame end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
	C_Timer.After(0.8, function()
		if not hud then return end
		local ok, why = pcall(build)
		if not ok then say(L["The Stats app couldn't start: "] .. tostring(why)) end
	end)
end)
end)()

---------------------------------------------------------------------------
-- (2.25.0) Can riders see you? Wuber's own check (W.Driver.ReachState: the red or amber row under its big button, "You're not on
-- the riders' channel" and the like) read every 5 s while you drive. It only reads: it joins nothing and sends nothing. A "bad" or
-- "warn" row lights the tablet's action light (after a rider's click and the trade check, which matter more at that moment), puts
-- an alert in the status bar and a line in the log (once each time it changes), and says what to do in the action light's tooltip.
-- NS.reachNow() -> { level, line, todo } or nil.
---------------------------------------------------------------------------
;(function()
local now, lastKey, wait = nil, nil, 0
local function read()
	local m = NS.model
	if type(m) ~= "table" or m.status == nil or m.status == "OFF" then return nil end
	local D = W.Driver
	if type(D) ~= "table" or type(D.ReachState) ~= "function" then return nil end
	local ok, r = pcall(D.ReachState)
	if not ok or type(r) ~= "table" then return nil end
	if r.level ~= "bad" and r.level ~= "warn" then return nil end
	if r.key == "busy" or r.key == "paused" then return nil end -- (serving a rider, or paused on purpose: as it should be)
	return { level = r.level, key = tostring(r.key or r.line or ""), line = tostring(r.line or ""), todo = type(r.todo) == "string" and r.todo or nil }
end
local tick = CreateFrame("Frame")
tick:SetScript("OnUpdate", function(_, dt)
	wait = wait - dt
	if wait > 0 then return end
	wait = 5
	now = read()
	local key = now and (now.level .. "|" .. now.key) or nil
	if key ~= lastKey then
		if now then
			if NS.logLine then NS.logLine("mine", now.level == "bad" and "r" or "a", L["Wuber: "] .. now.line .. (now.todo and (". " .. now.todo) or "")) end
			if NS.notify and now.level == "bad" then NS.notify("alert") end
		elseif lastKey and NS.logLine then
			NS.logLine("mine", "g", L["Wuber: riders can see you again"])
		end
		lastKey = key
	end
end)
function NS.reachNow() return now end
end)()

---------------------------------------------------------------------------
-- (2.30.0) What if: the tablet's sixth app. Replays your last 30 minutes, hour or 3 hours of driving under other pricing plans,
-- from what the HUD measured, so you can see how much a plan would really have changed. Each 5-minute block of the share
-- count (WuberHudDB.share) is kept here when it ends (WuberHudDB.whatif, 4 days): your price, your rides, everyone's rides at
-- your place, your open time and everyone's, how free you were, the cheapest active driver and whether you were alone.
-- A plan's rides in a block: alone, the same as you got ("if riders kept coming", up to your solo price); with others, your
-- rides scaled by what each price earned against a fair share here (NS.priceEvidence, 21 days): rides x r(new) / r(yours).
-- A price never measured here can't be judged, so plans only use measured prices. Tips are left out. Nothing here is sent.
---------------------------------------------------------------------------
;(function()
local BLOCK, KEEP, STEP = 300, 4 * 86400, 2500
local WINDOWS = { { 1800, L["30 min"] }, { 3600, L["1 hour"] }, { 10800, L["3 hours"] } }
local GREEN, GOLD, MUTED, VIOLET, WHITE = { 0.36, 0.9, 0.45 }, { 1, 0.82, 0.3 }, { 0.55, 0.53, 0.63 }, { 0.72, 0.58, 1 }, { 1, 1, 1 }
local MEDIA = "Interface\\AddOns\\WuberHud\\Media\\"
local GAGS = {
	L["Counting the shards. Twice."],
	L["Interviewing the gryphons..."],
	L["Asking a goblin economist (he wants a fee)..."],
	L["Teaching the Voidwalker spreadsheets..."],
	L["Polishing the crystal ball..."],
	L["Checking under the portal for loose silver..."],
	L["Consulting the Cartel's price charts..."],
	L["Running the numbers. Then running them again."],
	L["The Imp says it knows. The Imp does not know."],
}
local frame
local function placeName(p) return p and tostring(W.PlaceLabel and W.PlaceLabel(p) or p) or nil end
local function store()
	if type(WuberHudDB.whatif) ~= "table" then WuberHudDB.whatif = {} end
	return WuberHudDB.whatif
end
local function gold(copper) return NS.coins(math.floor((copper or 0) / 100 + 0.5) * 100) end

-- what NS.boost sees each second: the cheapest active driver and whether I'm alone, by block
local seen = {}
function NS.whatifNote(lowest, alone)
	local id = math.floor(time() / BLOCK)
	local s = seen[id]
	if not s then
		s = { n = 0, alone = 0 }
		seen[id] = s
		for k in pairs(seen) do if k < id - 3 then seen[k] = nil end end
	end
	s.n = s.n + 1
	if alone then s.alone = s.alone + 1 end
	if lowest and (not s.low or lowest < s.low) then s.low = lowest end
end

-- a block of the share count has ended
function NS.whatifBlock(b, place, id)
	local me = b["*me"]
	if type(me) ~= "table" or (me.s or 0) < 120 or type(me.ps) ~= "table" then return end
	local price, top = nil, 0
	for p, sec in pairs(me.ps) do if sec > top then top, price = sec, p end end
	if not price then return end
	local tot, ts = 0, 0
	for _, row in pairs(b) do if type(row) == "table" then tot, ts = tot + (row.on or 0), ts + (row.s or 0) end end
	local s = seen[id] or { n = 0, alone = 0 }
	local list = store()
	for i = #list, math.max(1, #list - 40), -1 do if list[i].id == id then return end end
	list[#list + 1] = { id = id, place = placeName(place), dest = place, price = price, on = me.on or 0, tot = tot, s = me.s, ts = math.max(ts, me.s),
		free = (me.watched or 0) > 0 and (me.free or 0) / me.watched or nil, low = s.low,
		alone = (s.n > 0 and s.alone >= s.n * 0.5) or (s.n == 0 and ts <= me.s * 1.05) or nil } -- (not seen by NS.boost: alone if nobody else had time here)
	local cut = math.floor((time() - KEEP) / BLOCK)
	while list[1] and (list[1].id or 0) < cut do table.remove(list, 1) end
end

-- The analysis for the last `secs` of open time at my place: nil and how far along, or the plans.
local function analyse(secs)
	local m = NS.model
	local here = type(m) == "table" and placeName(m.place) or nil
	local list, need = store(), secs / BLOCK
	local blocks = {}
	for i = #list, 1, -1 do
		local b = list[i]
		if here and b.place == here then blocks[#blocks + 1] = b end
		if #blocks >= need then break end
	end
	if #blocks < need then return nil, #blocks, need end
	local ev = NS.priceEvidence and NS.priceEvidence(blocks[1].dest) or {}
	local function r(p) local e = ev[p] return e and e.ok and e.r or nil end
	local soloCap = tonumber(WuberHudDB.solo) or 30000
	local measured = {}
	for p, e in pairs(ev) do if e.ok and e.r then measured[#measured + 1] = p end end
	table.sort(measured)
	-- rides at price p in block b, or nil when it can't be judged
	local function rides(b, p)
		if p == b.price then return b.on end
		if b.alone then return p <= math.max(soloCap, b.price) and p <= b.price + 2 * STEP and b.on or nil end -- (alone: riders assumed to keep coming, but only for two steps up)
		local rn, ro = r(p), r(b.price)
		if rn and ro and ro > 0 then return b.on * rn / ro end
		if rn and b.ts > 0 then return b.tot * (b.s / b.ts) * rn end
		return nil
	end
	local open = 0
	for _, b in ipairs(blocks) do open = open + b.s end
	local hours = math.max(open, 60) / 3600
	-- a plan: price(b) for each block; blocks it can't judge stay as you drove them
	local function plan(name, why, price)
		local copper, rideN, kept = 0, 0, 0
		for _, b in ipairs(blocks) do
			local p = price(b)
			local n = p and rides(b, p)
			if not n then p, n, kept = b.price, b.on, kept + 1 end
			copper, rideN = copper + n * p, rideN + n
		end
		return { name = name, why = why, rate = copper / hours, rides = rideN, kept = kept }
	end
	local plans = {}
	plans[#plans + 1] = plan(L["What you did"], nil, function(b) return b.price end)
	plans[1].you = true
	local cheapest = nil
	for _, b in ipairs(blocks) do if b.low and (not cheapest or b.low < cheapest) then cheapest = b.low end end
	plans[#plans + 1] = plan(L["Chill: always the cheapest"], L["matched the cheapest driver every 5 minutes; alone, stayed put"],
		function(b) return b.alone and b.price or b.low or cheapest end)
	for _, p in ipairs(measured) do
		if #plans >= 6 then break end
		local few = (ev[p].mine or 0) < 30
		plans[#plans + 1] = plan(L["Always "] .. NS.coins(p) .. (few and L["  |cff8c8aa0few rides|r"] or ""), few and (L["Rests on only %d of your rides at this price, so it can be well off."]):format(math.floor((ev[p].mine or 0) + 0.5)) or nil, function() return p end)
	end
	plans[#plans + 1] = plan(L["Perfect hindsight"], L["the best measured price in every 5 minutes; alone, up to 50 silver more (as far as riders can be assumed to keep coming)"], function(b)
		local best, bestC = b.price, b.on * b.price
		local cands = { unpack(measured) }
		if b.alone then for p = b.price + STEP, math.min(math.max(soloCap, b.price), b.price + 2 * STEP), STEP do cands[#cands + 1] = p end end
		for _, p in ipairs(cands) do
			local n = rides(b, p)
			if n and n * p > bestC then best, bestC = p, n * p end
		end
		return best
	end)
	plans[#plans].perfect = true
	local alone = 0
	for _, b in ipairs(blocks) do if b.alone then alone = alone + 1 end end
	return { plans = plans, blocks = #blocks, hours = hours, measured = measured, alone = alone, here = here }
end

-- Patterns: rides an hour at my place by time of day, once there's enough
local function patterns()
	local m = NS.model
	local here = type(m) == "table" and placeName(m.place) or nil
	local byHour, days, open = {}, {}, 0
	for _, b in ipairs(store()) do
		if b.place == here then
			local t = b.id * BLOCK
			local h = tonumber(date("%H", t))
			local e = byHour[h] or { tot = 0, s = 0 }
			e.tot, e.s = e.tot + b.tot, e.s + BLOCK
			byHour[h] = e
			days[date("%Y%m%d", t)] = true
			open = open + BLOCK
		end
	end
	local nd = 0
	for _ in pairs(days) do nd = nd + 1 end
	if open < 12 * 3600 or nd < 2 then return nil, open / 3600, nd end
	local best, bestRate
	for h, e in pairs(byHour) do
		if e.s >= 1800 then
			local rate = e.tot / (e.s / 3600)
			if not bestRate or rate > bestRate then best, bestRate = h, rate end
		end
	end
	return { hour = best, rate = bestRate, days = nd }
end

local function text(parent, size, justify, weight)
	local fs = T and T.Text(parent, size or "caption", "white", justify or "LEFT", weight or "medium") or NS.text(parent, justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end
local function hourName(h) return ((h % 12 == 0) and 12 or h % 12) .. (h < 12 and L[" am"] or L[" pm"]) end

local function build()
	-- the first time: the last hour the share count already holds, so there's something to show straight away
	local sh = WuberHudDB.share
	if #store() == 0 and type(sh) == "table" and type(sh.blocks) == "table" and sh.place then
		local ids, cur = {}, math.floor(time() / BLOCK)
		for id in pairs(sh.blocks) do if id < cur then ids[#ids + 1] = id end end
		table.sort(ids)
		for _, id in ipairs(ids) do pcall(NS.whatifBlock, sh.blocks[id], sh.place, id) end
	end
	local f = CreateFrame("Frame", "WuberHudWhatIf", hud)
	frame = f
	f:SetSize(420, 420)
	f.baseW, f.baseH = 420, 420
	f:Hide()
	local head = text(f, "sub", "LEFT", "bold")
	head:SetPoint("TOPLEFT", 12, -10)
	head:SetText(L["What if..."])
	WuberHudDB.whatifWin = WuberHudDB.whatifWin or 3600
	f.tabs = {}
	for i, w in ipairs(WINDOWS) do
		local b = CreateFrame("Button", nil, f)
		b:SetSize(60, 20)
		b:SetPoint("TOPRIGHT", -12 - (#WINDOWS - i) * 64, -8)
		b.bg = b:CreateTexture(nil, "BACKGROUND")
		b.bg:SetAllPoints()
		b.label = text(b, "caption", "CENTER")
		b.label:SetPoint("CENTER")
		b.label:SetText(w[2])
		b.secs = w[1]
		b:SetScript("OnClick", function() WuberHudDB.whatifWin = w[1] f.draw() end)
		f.tabs[i] = b
	end
	-- measuring: a spinning coin, sparks, a bar and a joke
	local mz = CreateFrame("Frame", nil, f)
	mz:SetPoint("TOPLEFT", 0, -40)
	mz:SetPoint("TOPRIGHT", 0, -40)
	mz:SetHeight(220)
	f.mz = mz
	mz.glow = mz:CreateTexture(nil, "BACKGROUND")
	mz.glow:SetTexture(MEDIA .. "st_glow")
	mz.glow:SetSize(160, 160)
	mz.glow:SetPoint("CENTER", 0, 40)
	mz.glow:SetBlendMode("ADD")
	mz.glow:SetVertexColor(VIOLET[1], VIOLET[2], VIOLET[3], 0.5)
	mz.coin = mz:CreateTexture(nil, "ARTWORK")
	mz.coin:SetTexture(MEDIA .. "tb_coin")
	mz.coin:SetSize(48, 48)
	mz.coin:SetPoint("CENTER", 0, 40)
	mz.coin:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 1)
	mz.sparks = {}
	for i = 1, 6 do
		local s = mz:CreateTexture(nil, "OVERLAY")
		s:SetTexture(MEDIA .. "tb_star")
		s:SetSize(10, 10)
		s:SetBlendMode("ADD")
		s.seed = i / 6
		mz.sparks[i] = s
	end
	mz.title = text(mz, "body", "CENTER", "bold")
	mz.title:SetPoint("TOP", 0, -118)
	mz.title:SetText(L["Measuring..."])
	mz.barBg = mz:CreateTexture(nil, "BORDER")
	mz.barBg:SetColorTexture(1, 1, 1, 0.08)
	mz.barBg:SetSize(240, 6)
	mz.barBg:SetPoint("TOP", 0, -142)
	mz.bar = mz:CreateTexture(nil, "ARTWORK")
	mz.bar:SetColorTexture(VIOLET[1], VIOLET[2], VIOLET[3], 0.9)
	mz.bar:SetHeight(6)
	mz.bar:SetPoint("LEFT", mz.barBg, "LEFT")
	mz.count = text(mz, "caption", "CENTER")
	mz.count:SetPoint("TOP", mz.barBg, "BOTTOM", 0, -6)
	mz.count:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	mz.gag = text(mz, "caption", "CENTER")
	mz.gag:SetPoint("TOP", mz.count, "BOTTOM", 0, -14)
	mz.gag:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
	mz.gagN, mz.gagAt = math.random(#GAGS), 0
	-- results
	local rz = CreateFrame("Frame", nil, f)
	rz:SetPoint("TOPLEFT", 0, -36)
	rz:SetPoint("BOTTOMRIGHT", 0, 0)
	f.rz = rz
	rz.big = text(rz, "title", "LEFT", "bold")
	rz.big:SetPoint("TOPLEFT", 12, -8)
	rz.sub = text(rz, "caption", "LEFT")
	rz.sub:SetPoint("TOPLEFT", rz.big, "BOTTOMLEFT", 0, -2)
	rz.sub:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	rz.rows = {}
	for i = 1, 8 do
		local row = CreateFrame("Frame", nil, rz)
		row:SetHeight(30)
		row.bg = row:CreateTexture(nil, "BACKGROUND")
		row.bg:SetPoint("TOPLEFT", 0, -15)
		row.bg:SetHeight(10)
		row.bg:SetPoint("RIGHT", row, "RIGHT")
		row.bg:SetColorTexture(1, 1, 1, 0.05)
		row.bar = row:CreateTexture(nil, "ARTWORK")
		row.bar:SetPoint("TOPLEFT", 0, -15)
		row.bar:SetHeight(10)
		row.name = text(row, "caption", "LEFT")
		row.name:SetPoint("TOPLEFT", 0, 0)
		row.val = text(row, "caption", "RIGHT", "bold")
		row.val:SetPoint("TOPRIGHT", 0, 0)
		row:SetScript("OnEnter", function(self)
			if not self.why then return end
			GameTooltip:SetOwner(self, "ANCHOR_LEFT")
			GameTooltip:AddLine(self.plan, 1, 1, 1)
			GameTooltip:AddLine(self.why, 0.8, 0.8, 0.8, true)
			GameTooltip:Show()
		end)
		row:SetScript("OnLeave", function() GameTooltip:Hide() end)
		rz.rows[i] = row
	end
	rz.verdict = text(rz, "body", "LEFT", "bold")
	rz.verdict:SetWordWrap(true)
	rz.verdict:SetJustifyV("TOP")
	rz.note = text(rz, "caption", "LEFT")
	rz.note:SetWordWrap(true)
	rz.note:SetJustifyV("TOP")
	rz.note:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	rz.pat = text(rz, "caption", "LEFT")
	rz.pat:SetWordWrap(true)
	rz.pat:SetJustifyV("TOP")

	function f.draw()
		local W_ = f:GetWidth() or 420
		local win = WuberHudDB.whatifWin or 3600
		for _, b in ipairs(f.tabs) do
			local on = b.secs == win
			b.bg:SetColorTexture(on and VIOLET[1] or 1, on and VIOLET[2] or 1, on and VIOLET[3] or 1, on and 0.35 or 0.06)
		end
		local led = NS.crewLead() -- (2.52.1: in somebody's crew there's no share of my own to judge a price by)
		local a, have, need
		if led then have, need = 0, 1 else a, have, need = analyse(win) end
		f.mz:SetShown(a == nil)
		f.rz:SetShown(a ~= nil)
		if not a then
			local part = math.min(1, have / need)
			f.mz.bar:SetWidth(math.max(1, 240 * part))
			local m = NS.model
			f.mz.count:SetText((type(m) == "table" and m.place) and (L["%d of %d minutes at %s"]):format(have * 5, need * 5, placeName(m.place))
				or L["Open up in Wuber to start measuring"])
			f.mz.title:SetText(led and L["On the leader's HUD"] or L["Measuring..."])
			if led then f.mz.count:SetText((L["%s sets the price, so What if is on that HUD."]):format(led.name)) end
			f.mz.gag:SetShown(led == nil) f.mz.bar:SetShown(led == nil) f.mz.barBg:SetShown(led == nil)
			return
		end
		local you, top = a.plans[1], 0
		for _, p in ipairs(a.plans) do top = math.max(top, p.rate) end
		f.rz.big:SetText(gold(you.rate) .. L[" an hour"])
		f.rz.sub:SetText((L["What you made at %s, the last %s"]):format(a.here or L["your place"], WINDOWS[1][1] == win and L["30 minutes"] or win == 3600 and "hour" or L["3 hours"]))
		local order = {}
		for i, p in ipairs(a.plans) do order[i] = p end
		table.sort(order, function(x, y) if x.rate ~= y.rate then return x.rate > y.rate end return x.you == true end)
		local y = -54
		for i, row in ipairs(f.rz.rows) do
			local p = order[i]
			row:SetShown(p ~= nil)
			if p then
				row:ClearAllPoints()
				row:SetPoint("TOPLEFT", 12, y)
				row:SetPoint("RIGHT", f.rz, "RIGHT", -12, 0)
				local c = p.you and VIOLET or p.perfect and GOLD or MUTED
				row.bar:SetColorTexture(c[1], c[2], c[3], p.you and 0.95 or 0.7)
				row.bar:SetWidth(math.max(2, (W_ - 24) * (top > 0 and p.rate / top or 0)))
				local diff = p.rate - you.rate
				local mine = p.name:find("^Chill") and (WuberHudDB.style == "generous" or WuberHudDB.style == "chill" or WuberHudDB.style == "busy") -- (2.32.0: the plan your style follows)
				row.name:SetText(p.name .. (p.you and "" or (p.kept > 0 and "  |cff8c8aa0*|r" or "")) .. (mine and L["  |cffb894ff(your style)|r"] or ""))
				row.name:SetTextColor(p.you and 1 or 0.85, p.you and 1 or 0.85, p.you and 1 or 0.9)
				row.val:SetText(gold(p.rate) .. (p.you and "" or (math.abs(diff) >= 100 and (L["  |cff%s%s%s|r"]):format(diff > 0 and "5ce67a" or "ff6b6b", diff > 0 and "+" or "-", gold(math.abs(diff))) or L["  same"])))
				row.plan, row.why = p.name, p.why or (p.you and L["Your own prices and rides."] or L["This price in every 5 minutes, where it was measured here."])
				if p.kept > 0 then row.why = row.why .. (L["\n\n* %d of %d blocks couldn't be judged at this price, so they count as you drove them."]):format(p.kept, a.blocks) end
				y = y - 32
			end
		end
		-- the verdict
		local perfect = a.plans[#a.plans]
		local gain = perfect.rate - you.rate
		local pct = math.floor(you.rate > 0 and gain / you.rate * 100 or 0)
		local line
		if gain < 100 then line = L["Nailed it. Even perfect pricing wouldn't have beaten you."]
		elseif pct < 5 then line = (L["Perfect pricing: +%s an hour (+%d%%). Not worth the stress. Chill."]):format(gold(gain), pct)
		elseif pct < 15 then line = (L["Perfect pricing: +%s an hour (+%d%%). A little on the table. No need to lose sleep."]):format(gold(gain), pct)
		else line = (L["Perfect pricing: +%s an hour (+%d%%). There's real gold in getting this right."]):format(gold(gain), pct) end
		f.rz.verdict:ClearAllPoints()
		f.rz.verdict:SetPoint("TOPLEFT", 12, y - 6)
		f.rz.verdict:SetWidth(W_ - 24)
		f.rz.verdict:SetText(line)
		f.rz.verdict:SetTextColor(gain < 100 and GREEN[1] or GOLD[1], gain < 100 and GREEN[2] or GOLD[2], gain < 100 and GREEN[3] or GOLD[3])
		y = y - 6 - (f.rz.verdict:GetStringHeight() or 16) - 8
		local ms = {}
		for _, p in ipairs(a.measured) do ms[#ms + 1] = NS.coins(p) end
		f.rz.note:ClearAllPoints()
		f.rz.note:SetPoint("TOPLEFT", 12, y)
		f.rz.note:SetWidth(W_ - 24)
		f.rz.note:SetText((L["%d blocks of 5 minutes%s. Prices measured here: %s. Plans only use measured prices; alone, riders are assumed to keep coming for up to 50 silver more. Tips aren't counted. Hindsight is easy: this is what could have been, not a promise."])
			:format(a.blocks, a.alone > 0 and (", " .. a.alone .. L[" of them alone"]) or "", #ms > 0 and table.concat(ms, ", ") or L["none yet (try another price for a while)"]))
		y = y - (f.rz.note:GetStringHeight() or 30) - 10
		local pat, hrs, nd = patterns()
		f.rz.pat:ClearAllPoints()
		f.rz.pat:SetPoint("TOPLEFT", 12, y)
		f.rz.pat:SetWidth(W_ - 24)
		if pat and pat.hour then
			f.rz.pat:SetText((L["|cffb894ffPatterns|r  Busiest here: %s to %s, at least %d rides an hour (%d days of data). More patterns as the data grows."])
				:format(hourName(pat.hour), hourName((pat.hour + 1) % 24), math.floor(pat.rate + 0.5), pat.days))
		else
			f.rz.pat:SetText((L["|cffb894ffPatterns|r  %d of 12 hours here collected%s. Time-of-day patterns come once there's enough."])
				:format(math.floor(hrs or 0), (nd or 0) < 2 and L[", over 2 days or more"] or ""))
		end
	end
	local wait = 0
	f:SetScript("OnShow", function() wait = 0 end)
	f:SetScript("OnUpdate", function(_, dt)
		local t = GetTime()
		if f.mz:IsShown() then
			local mzz = f.mz
			local bob = math.sin(t * 2.2) * 6
			mzz.coin:ClearAllPoints()
			mzz.coin:SetPoint("CENTER", 0, 40 + bob)
			local spin = math.abs(math.cos(t * 3)) -- (a coin turning on its edge)
			mzz.coin:SetSize(48 * math.max(0.08, spin), 48)
			mzz.glow:SetAlpha(0.35 + 0.2 * math.sin(t * 1.5))
			for _, s in ipairs(mzz.sparks) do
				local life = (t * 0.45 + s.seed) % 1
				local ang = s.seed * 6.28 + t
				s:ClearAllPoints()
				s:SetPoint("CENTER", mzz.coin, "CENTER", math.cos(ang) * (18 + life * 30), -10 + life * 50)
				s:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 1)
				s:SetAlpha((1 - life) * 0.9)
			end
			if t - mzz.gagAt > 4 then
				mzz.gagAt = t
				mzz.gagN = mzz.gagN % #GAGS + 1
				mzz.gag:SetText(GAGS[mzz.gagN])
			end
		end
		wait = wait - dt
		if wait > 0 then return end
		wait = 5
		local ok, why = pcall(f.draw)
		if not ok and not f.told then f.told = true geterrorhandler()("Wuber HUD what if: " .. tostring(why)) end
	end)
end
function NS.whatifFrame() return frame end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
	C_Timer.After(0.8, function()
		if not hud then return end
		local ok, why = pcall(build)
		if not ok then NS.say(L["The What if app couldn't start: "] .. tostring(why)) end
	end)
end)
end)()

---------------------------------------------------------------------------
-- (2.31.0) Gifts: the tablet's seventh app. Free rides for your regulars, given with Wuber's own Gift ride (the same as the button):
--   * every Nth ride free (WuberHudDB.gifts.every: 2 to 5, or off): once a rider has had N-1 paid rides with you since their last
--     free one (Wuber's own log, DR.FaresSince), their next booking is gifted as soon as it's listed, before you cast, so Wuber's
--     greeting says "The ride is free." (with Wuber's own greeting wording) and their Wuber tells them.
--   * Riders of the shift (WuberHudDB.gifts.picks: 0 to 3; 2.43.0: off until you turn it on): when a shift ends, that many of its riders are picked at random,
--     weighted by their rides that shift; each is owed a free next ride (gifted when they next book, kept 14 days), and the app
--     writes a thank-you mail for each to send from a mailbox (you press Send: add-ons can't send mail).
-- Sent to riders: Wuber's own gift notice, the !free answer, and (2.46.0) one hidden whisper when a free ride is waiting or used up, for Wuber
-- Community Edition's favourites card. (2.42.0: shared free rides whisper to your own other summoner.) Only the captain or a Warlock can gift (Wuber's rule).
---------------------------------------------------------------------------
;(function()
local EVERY = { { 0, L["Off"] }, { 2, "2nd" }, { 3, "3rd" }, { 4, "4th" }, { 5, "5th" } }
local PICKS = { { 0, L["Off"] }, { 1, "1" }, { 2, "2" }, { 3, "3" } } -- (2.32.0: 3 at most, so it's never a lot of mail)
local OWED_DAYS = 14
local GREEN, GOLD, MUTED, VIOLET, AMBER = { 0.36, 0.9, 0.45 }, { 1, 0.82, 0.3 }, { 0.55, 0.53, 0.63 }, { 0.72, 0.58, 1 }, { 1, 0.7, 0.25 }
local frame
local function g()
	local d = WuberHudDB.gifts
	if type(d) ~= "table" then d = { every = 0, picks = 0 } WuberHudDB.gifts = d end
	d.last = type(d.last) == "table" and d.last or {}   -- [key] = when the HUD last gave them a free ride
	d.owed = type(d.owed) == "table" and d.owed or {}   -- [key] = { name, at, rides, place }
	d.gone = type(d.gone) == "table" and d.gone or {}   -- [key] = when a free ride they were owed was used or dropped (2.42.0)
	d.given = type(d.given) == "table" and d.given or {} -- { { t, name, worth, why } }, the last 50
	return d
end
local function key(n) return n and W.Key and W.Key(n) or n end
local function short(n) return n and (W.Short and W.Short(n) or tostring(n):gsub("%-.*$", "")) or "?" end

-- Whether customer c's ride should be free now, and why
-- (2.34.0) The HUD's own tally per rider, kept across shifts: WuberHudDB.gifts.tally[key] = { name, paid (since their last free ride),
-- free (all the free rides they've had), at (their last ride) }. A paid ride adds one; a free ride sets paid back to 0. Whether the
-- next ride is free is worked out from it each time, so changing "every 2nd" to "every 5th" moves everyone at once. A rider with no
-- ride for TALLY_DAYS drops off. The first time, it starts from Wuber's own log: paid rides since gifting was first turned on.
local TALLY_DAYS = 14
local function tally(d)
	d = d or g()
	if type(d.tally) ~= "table" then
		d.tally = {}
		local DR = W.Drive
		if type(DR) == "table" and type(DR.Customers) == "function" and type(DR.FaresSince) == "function" and d.since then
			local ok, list = pcall(DR.Customers)
			for _, e in ipairs(ok and type(list) == "table" and list or {}) do
				if e.key and e.last and e.last >= d.since then
					local from = math.max(tonumber(d.last[e.key]) or 0, d.since)
					local okF, paid = pcall(DR.FaresSince, e.name, from)
					paid = okF and tonumber(paid) or 0
					if paid > 0 then d.tally[e.key] = { name = e.name, paid = paid, free = 0, at = e.last } end
				end
			end
		end
	end
	local cut = time() - TALLY_DAYS * 86400
	for k, e in pairs(d.tally) do if type(e) ~= "table" or (e.at or 0) < cut then d.tally[k] = nil end end
	for k, at in pairs(d.gone) do if (tonumber(at) or 0) < cut - 2 * 86400 then d.gone[k] = nil end end
	return d.tally
end
local function ordinal(n) return n == 2 and "2nd" or n == 3 and "3rd" or (n .. "th") end

---------------------------------------------------------------------------
-- (2.42.0) Shared free rides, for two summoners of your own run at once (WuberHudDB.gifts.share = the other one's full name, set on
-- both; /wuhud share). Both count the same: a paid ride with either moves the rider on, a free ride with either starts them again, and
-- a rider of the shift gets theirs once, from whichever they book next.
--   Kept per rider as times, not as a count, so the two can be put together in any order, and twice, and come out the same:
--   tally[key].ts = the times of their paid rides since the last free one (MOST at most), .fr = the time of that free ride; .paid is
--   always how many of ts are left. d.gone[key] = when an owed ride was used or dropped: one picked before that no longer counts.
--   Sent by hidden addon whisper between those two characters only (prefix WUBERHUDGIFT), never on Wuber's channels:
--     H~1~sum~every~answer    every minute, and at login: a sum over all riders. When it isn't mine, I send all of mine.
--     R~1~rider~rider~...     name;times;free;picked;rides;mailed;gone;place. Also at once, whenever a rider's count changes.
---------------------------------------------------------------------------
local S = { PREFIX = "WUBERHUDGIFT", MOST = 10, SENT = 5, KEEP = 13 * 86400, queue = {}, queued = {}, away = -1000, sentAt = -1000, dumpAt = -1000 }
function S.now() return (type(GetServerTime) == "function" and GetServerTime()) or time() end -- (the same clock for both, also on two PCs)
function S.fix(e, last) -- a rider's times, made from the plain count where there are none yet
	e.fr = tonumber(e.fr) or tonumber(last) or 0
	local want = math.min(tonumber(e.paid) or 0, S.MOST)
	if type(e.ts) == "table" and #e.ts == want then return e end
	local at = tonumber(e.paidAt) or tonumber(e.at) or S.now()
	e.ts = {}
	for i = 1, want do e.ts[i] = at - (want - i) end
	if want > 0 and e.fr >= e.ts[1] then e.fr = e.ts[1] - 1 end
	return e
end
function S.trim(e) -- in order, each once, none from before the free ride, the newest kept
	table.sort(e.ts)
	local out = {}
	for _, t in ipairs(e.ts) do if t > e.fr and t ~= out[#out] then out[#out + 1] = t end end
	while #out > S.MOST do table.remove(out, 1) end
	e.ts, e.paid = out, #out
end
function S.paid(k, e) -- one more paid ride, here
	S.fix(e, g().last[k])
	e.ts[#e.ts + 1] = math.max(S.now(), e.fr + 1, (e.ts[#e.ts] or 0) + 1)
	S.trim(e)
	S.tell(k)
end
function S.free(k, e) -- their free ride, given here
	local d = g()
	S.fix(e, d.last[k])
	e.fr = math.max(S.now(), e.ts[#e.ts] or 0)
	d.gone[k] = math.max(e.fr, d.owed[k] and d.owed[k].at or 0)
	d.owed[k] = nil
	S.trim(e)
	S.tell(k)
end
function S.drop(k) -- an owed ride taken back by hand
	local d = g()
	d.gone[k] = math.max(S.now(), d.owed[k] and d.owed[k].at or 0)
	d.owed[k] = nil
	S.tell(k)
end
function S.on() return type(WuberHudDB) == "table" and type(g().share) == "string" and g().share or nil end
function S.full() local n = S.on() return n and (W.Full and W.Full(n) or n) end -- (2.42.1: first name and surname, as yours may share a first name)

-- What the other one needs to know of rider k: the text, and the part of it the sum is made of. nil: nothing recent.
function S.record(k)
	local d = g()
	local e, o, from = d.tally[k], d.owed[k], S.now() - S.KEEP
	local ts, fr, newest = {}, 0, 0
	if e then
		S.fix(e, d.last[k])
		for i = math.max(1, #e.ts - S.SENT + 1), #e.ts do ts[#ts + 1] = ("%d"):format(e.ts[i]) end
		fr = e.fr
		newest = math.max(fr, e.ts[#e.ts] or 0)
	end
	local at = o and (o.at or 0) >= from and o.at or 0
	local gone = (d.gone[k] or 0) >= from and d.gone[k] or 0
	newest = math.max(newest, at, gone)
	if newest < from then return nil end
	local function num(v) v = tonumber(v) or 0 return v > 0 and ("%d"):format(v) or "" end
	local function word(v) return (tostring(v or ""):gsub("[~;|%c]", " ")) end
	local name = word(e and e.name or o and o.name or k)
	if key(name) ~= k then name = k end
	local mailed = at > 0 and o.mailed or 0
	local core = table.concat({ table.concat(ts, ","), num(fr), num(at), num(mailed), num(gone) }, ";")
	local head = table.concat({ name, table.concat(ts, ","), num(fr), num(at), num(at > 0 and o.rides), num(mailed), num(gone) }, ";") .. ";"
	local place = at > 0 and word(o.place) or ""
	if #head + #place <= 240 then head = head .. place end
	return head, k .. ";" .. core
end
function S.sum()
	local d, list = g(), {}
	tally(d)
	local seen = {}
	for _, t in ipairs({ d.tally, d.owed, d.gone }) do
		for k in pairs(t) do
			if not seen[k] then
				seen[k] = true
				local _, core = S.record(k)
				if core then list[#list + 1] = core end
			end
		end
	end
	table.sort(list)
	local h = #list
	for _, s in ipairs(list) do for i = 1, #s do h = (h * 31 + s:byte(i)) % 1000000007 end end
	return h, seen
end

-- What the other one says of a rider, put together with mine
function S.merge(text)
	local p = {}
	for field in (text .. ";"):gmatch("([^;]*);") do p[#p + 1] = field end
	local name, k = p[1], key(p[1])
	if not k or #p < 8 or #name > 80 then return end
	local now = S.now()
	local function when(v) v = tonumber(v) return v and v > 1500000000 and v <= now + 300 and math.floor(v) or 0 end
	local d = g()
	local t = tally(d)
	local fr, newest = when(p[3]), 0
	local e = t[k]
	if not e and (fr > 0 or p[2] ~= "") then e = { name = name, paid = 0, free = 0, at = 0 } end
	if e then
		S.fix(e, d.last[k])
		e.fr = math.max(e.fr, fr)
		for v in p[2]:gmatch("%d+") do v = when(v) if v > 0 then e.ts[#e.ts + 1] = v newest = math.max(newest, v) end end
		S.trim(e)
		e.at = math.max(e.at or 0, fr, newest)
		t[k] = e
	end
	d.gone[k] = math.max(d.gone[k] or 0, when(p[7]))
	if d.gone[k] == 0 then d.gone[k] = nil end
	local at, o = when(p[4]), d.owed[k]
	if at > now - OWED_DAYS * 86400 and at > (o and o.at or 0) then
		o = { name = name, at = at, rides = tonumber(p[5]) or 0, place = p[8] ~= "" and p[8] or nil }
		d.owed[k] = o
	end
	if o and at == o.at and when(p[6]) > 0 then o.mailed = math.max(o.mailed or 0, when(p[6])) end
	if o and (o.at or 0) <= (d.gone[k] or 0) then d.owed[k] = nil end
end

-- Sending: one at a time, about one a second (the game's own limit), what just happened first. The records are written as they go.
function S.send(text)
	local CI, to = C_ChatInfo, S.on()
	if not to or type(CI) ~= "table" or type(CI.SendAddonMessage) ~= "function" then return true end
	S.sentAt = GetTime()
	local ok, got = pcall(CI.SendAddonMessage, S.PREFIX, text, "WHISPER", to)
	return ok and got ~= false and (type(got) ~= "number" or got == 0)
end
function S.pump()
	if not S.on() or GetTime() < S.away then return end
	if S.hello then
		if S.send(("H~1~%d~%d~%d"):format(S.sum(), tonumber(g().every) or 0, S.hello == "ask" and 1 or 0)) then S.hello = nil end
		return
	end
	local text, n = "R~1", 0
	for _, k in ipairs(S.queue) do
		local r = S.record(k)
		if r and #text + 1 + #r > 250 then break end
		n = n + 1
		if r then text = text .. "~" .. r end
	end
	if n == 0 or (text ~= "R~1" and not S.send(text)) then return end -- (held back by the game: the same again next time)
	for _ = 1, n do S.queued[table.remove(S.queue, 1)] = nil end
end
function S.tell(k)
	if not S.on() or GetTime() < S.away then return end
	if S.queued[k] then
		for i, q in ipairs(S.queue) do if q == k then table.remove(S.queue, i) break end end
	end
	table.insert(S.queue, 1, k)
	S.queued[k] = true
	S.hello = nil
	S.nextHello = GetTime() + 5 -- (and soon after, check that it got there)
	S.pump()
end
function S.restart()
	S.queue, S.queued, S.away, S.dumpAt, S.heardAt, S.theirs, S.same = {}, {}, -1000, -1000, nil, nil, nil
	S.hello, S.nextHello = S.on() and "ask" or nil, GetTime() + 60
end
function S.heard(text)
	local p = {}
	for field in (text .. "~"):gmatch("([^~]*)~") do p[#p + 1] = field end
	if p[2] ~= "1" then return end
	S.heardAt, S.away = GetTime(), -1000
	if p[1] == "R" then
		for i = 3, #p do S.merge(p[i]) end
	elseif p[1] == "H" then
		S.theirs = tonumber(p[4]) or 0
		local mine, all = S.sum()
		S.same = p[3] == ("%d"):format(mine)
		if S.same then
			if not S.said then S.said = true NS.say(L["Free rides are shared with "] .. S.on() .. L[": both count the same."]) end
		elseif #S.queue == 0 and GetTime() - S.dumpAt > 20 then
			S.dumpAt = GetTime()
			for k in pairs(all) do S.queue[#S.queue + 1] = k S.queued[k] = true end
			S.nextHello = GetTime() + 5
		end
		if p[5] == "1" then S.hello = S.hello or "say" end
	end
end
function S.notFound(text) -- "No player named X ..." about the other one, just after I sent: kept out of chat, and quiet for a while
	text = W.Plain(text)
	local fmt, to = ERR_CHAT_PLAYER_NOT_FOUND_S, S.on()
	if type(text) ~= "string" or type(fmt) ~= "string" or not to or GetTime() - S.sentAt > 10 then return false end
	local pattern = "^" .. fmt:gsub("%%%d?%$?s", "\1"):gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"):gsub("\1", "(.+)") .. "$"
	local name = text:match(pattern)
	return name ~= nil and key(name) == key(to)
end
function S.tick()
	if not S.on() then return end
	local now = GetTime()
	if now < S.away then return end
	if not S.hello and #S.queue == 0 and now >= (S.nextHello or 0) then
		S.hello, S.nextHello = (not S.heardAt or now - S.heardAt > 90) and "ask" or "say", now + 60
	end
	if S.hello or #S.queue > 0 then S.pump() end
end
function S.start()
	local CI = C_ChatInfo
	if type(CI) == "table" and type(CI.RegisterAddonMessagePrefix) == "function" then pcall(CI.RegisterAddonMessagePrefix, S.PREFIX) end
	local f = CreateFrame("Frame")
	f:RegisterEvent("CHAT_MSG_ADDON")
	f:RegisterEvent("CHAT_MSG_SYSTEM")
	f:SetScript("OnEvent", function(_, event, a, b, c, d)
		if not S.on() then return end
		if event == "CHAT_MSG_SYSTEM" then
			if S.notFound(a) then S.queue, S.queued, S.hello, S.heardAt, S.away, S.nextHello = {}, {}, nil, nil, GetTime() + 60, 0 end
			return
		end
		a, b, c, d = W.Plain(a), W.Plain(b), W.Plain(c), W.Plain(d)
		if a ~= S.PREFIX or c ~= "WHISPER" or type(b) ~= "string" or type(d) ~= "string" then return end
		if key(d) == key(S.on()) then S.heard(b) end -- (only the one I share with)
	end)
	local add = (type(ChatFrameUtil) == "table" and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
	if type(add) == "function" then add("CHAT_MSG_SYSTEM", function(_, _, text) return S.notFound(text) end) end
	S.restart()
	C_Timer.NewTicker(1.1, S.tick)
end
-- How it stands, in words, and a colour
function S.status()
	local to = S.on()
	if not to then return "off", MUTED end
	if not S.heardAt or GetTime() - S.heardAt > 150 then
		return (L["no answer from %s yet (is it online, with this set to %s?)"]):format(to, tostring((W.Full and W.Me and W.Full(W.Me())) or L["this character"])), AMBER
	end
	if S.theirs and S.theirs ~= (tonumber(g().every) or 0) then
		return (L["with %s, who has %s here. Set both the same."]):format(to, S.theirs >= 2 and (L["every "] .. ordinal(S.theirs)) or L["Off"]), AMBER
	end
	if not S.same or #S.queue > 0 then return L["with "] .. to .. L[", catching up"], AMBER end
	return L["with "] .. to .. L[", up to date"], GREEN
end
function NS.giftShare(name)
	name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local d = g()
	if name == "" then
		return NS.say(L["Shared free rides: "] .. S.status() .. L[". /wuhud share Name Surname shares them with your other summoner, /wuhud share off stops it."])
	end
	if name:lower() == "off" then
		d.share = nil
		S.restart()
		return NS.say(L["Free rides are no longer shared on this character. Everyone keeps the count they have now."])
	end
	local k = key(name)
	if not k or not name:find("%S+[%s%-]+%S+") or name:find("[~;|%c]") then return NS.say(L["That needs the full name, first name and surname."]) end
	if k == key(W.Me and W.Me() or "") then return NS.say(L["That's this character. Use the name of your other summoner."]) end
	d.share, S.said = name, nil
	S.restart()
	NS.say(L["Sharing free rides with "] .. name .. L[". On that character, type: /wuhud share "] .. tostring((W.Full and W.Full(W.Me())) or L["this one's name"]))
	return true
end

---------------------------------------------------------------------------
-- (2.46.0) Telling a rider that a free ride is waiting, for the favourites card in Wuber Community Edition (4.2.0-ce.2): a hidden whisper to
-- that rider alone, on the HUD's own prefix WuberHUD, never Wuber's: FREE~1 (one is waiting with me) or FREE~0 (not any more). Theirs
-- shows it beside my name for 14 days; a Wuber that doesn't know it never sees it.
--   Worked out, not pushed: every 2 s, for the riders who are surely online (on my list now, or a ride with me in the last SEEN s),
--   whether the number differs from the last one I told them (d.told[key] = { n, at }, saved, so a /reload tells nobody twice).
--   Only while I drive (or just after), one rider at a time, and the same rider once in GAP s at most. A rider who was never told
--   and has nothing waiting hears nothing.
---------------------------------------------------------------------------
local F = { PREFIX = "WuberHUD", SEEN = 300, GAP = 60, SETTLE = 3, AFTER = 120, FORGET = 14 * 86400, since = {}, skip = {}, sentAt = -1000, droveAt = -1000 }
function F.waiting(k, d) -- 1 or 0: a free ride settles both kinds at once, so there's never more than one
	local o = d.owed[k]
	if o and S.now() - (o.at or 0) <= OWED_DAYS * 86400 then return 1 end
	local every, e = tonumber(d.every) or 0, d.tally[k]
	return every >= 2 and e and (e.paid or 0) >= every - 1 and 1 or 0
end
function F.tick()
	local DR = W.Drive
	if type(WuberHudDB) ~= "table" or type(DR) ~= "table" then return end
	if DR.on then F.droveAt = GetTime() end
	if GetTime() - F.droveAt > F.AFTER then return end
	local d, now = g(), S.now()
	tally(d)
	d.told = type(d.told) == "table" and d.told or {}
	for k, t in pairs(d.told) do if type(t) ~= "table" or now - (t.at or 0) > F.FORGET then d.told[k] = nil end end
	local online = {}
	for k, e in pairs(d.tally) do if now - (e.at or 0) <= F.SEEN then online[k] = e.name end end
	for k, c in pairs(DR.on and type(DR.customers) == "table" and DR.customers or {}) do if type(c) == "table" and c.name then online[key(c.name) or k] = c.name end end
	for k in pairs(F.since) do if not online[k] then F.since[k] = nil end end
	local CI = C_ChatInfo
	for k, name in pairs(online) do
		local told, n = d.told[k], F.waiting(k, d)
		if n == (told and told.n or 0) or (F.skip[k] or 0) > now then
			F.since[k] = nil
		else
			F.since[k] = F.since[k] or GetTime() -- (a moment to settle: a booking that is made free at once says so once, not twice)
			if GetTime() - F.since[k] >= F.SETTLE and now - (told and told.at or 0) >= F.GAP and type(CI) == "table" and type(CI.SendAddonMessage) == "function" then
				local ok, got = pcall(CI.SendAddonMessage, F.PREFIX, "FREE~" .. n, "WHISPER", name)
				if ok and got ~= false and (type(got) ~= "number" or got == 0) then
					d.told[k] = { n = n, at = now }
					F.sentAt, F.to, F.was, F.since[k] = GetTime(), k, told, nil
				end
				return -- (one at a time; what the game held back is tried again)
			end
		end
	end
end
function F.notFound(text) -- "No player named X ..." just after telling X: kept out of chat
	text = W.Plain(text)
	local fmt = ERR_CHAT_PLAYER_NOT_FOUND_S
	if not F.to or GetTime() - F.sentAt > 5 or type(text) ~= "string" or type(fmt) ~= "string" then return false end
	local pattern = "^" .. fmt:gsub("%%%d?%$?s", "\1"):gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"):gsub("\1", "(.+)") .. "$"
	local name = text:match(pattern)
	return name ~= nil and key(name) == F.to
end
function F.start()
	local CI = C_ChatInfo
	if type(CI) == "table" and type(CI.RegisterAddonMessagePrefix) == "function" then pcall(CI.RegisterAddonMessagePrefix, F.PREFIX) end
	local f = CreateFrame("Frame")
	f:RegisterEvent("CHAT_MSG_SYSTEM")
	f:SetScript("OnEvent", function(_, _, text)
		if not F.notFound(text) then return end
		g().told[F.to] = F.was -- (they never got it: told again when they're next here)
		F.skip[F.to] = S.now() + F.SEEN
	end)
	local add = (type(ChatFrameUtil) == "table" and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
	if type(add) == "function" then add("CHAT_MSG_SYSTEM", function(_, _, text) return F.notFound(text) end) end
	C_Timer.NewTicker(2, F.tick)
end

W.Listen("DRIVE_PAID", function(name, copper, _, from, mine)
	-- (2.50.0: gold the summoner I share free rides with took: they count it and tell me, so it isn't counted here as well)
	if mine == false and S.on() and from and key(from) == key(S.on()) then return end
	if not NS.ours(mine) or type(WuberHudDB) ~= "table" or type(name) ~= "string" or (tonumber(copper) or 0) <= 0 then return end
	local t, k = tally(), key(name)
	if not k then return end
	local e = t[k] or { name = name, paid = 0, free = 0 }
	local another = time() - (e.paidAt or 0) > 90 -- (a tip paid a moment later is the same ride)
	t[k] = e
	e.name = name
	if another then S.paid(k, e) end
	e.at, e.paidAt = time(), time()
end)

local function freeWhy(c, d)
	local k = c.key or key(c.name)
	local o = k and d.owed[k]
	if o then
		if time() - (o.at or 0) > OWED_DAYS * 86400 then d.owed[k] = nil else return L["rider of the shift"] end
	end
	local every = tonumber(d.every) or 0
	if every < 2 or not k then return nil end
	local e = tally(d)[k]
	if e and (e.paid or 0) >= every - 1 then return L["every "] .. ordinal(every) .. L[" ride free"] end
	return nil
end

-- Every second while driving: gift the rides that are due, as soon as they're listed
local busy = false
C_Timer.NewTicker(1, function()
	if busy or type(WuberHudDB) ~= "table" then return end
	local DR = W.Drive
	if type(DR) ~= "table" or not DR.on or type(DR.customers) ~= "table" or type(DR.CanGift) ~= "function" then return end
	local d = g()
	if (tonumber(d.every) or 0) < 2 and next(d.owed) == nil then return end
	busy = true
	for k, c in pairs(DR.customers) do
		if type(c) == "table" and c.name and not c.gifted and not c.crewRide and not c.guildHouse and c.state ~= "arrived" then
			local okCan, can = pcall(DR.CanGift, c)
			local why = okCan and can and freeWhy(c, d)
			if why then
				local price = tonumber(c.price) or (NS.model and tonumber(NS.model.price)) or 0
				local D = W.Driver
				local ok, done
				if type(D) == "table" and type(D.GiveRide) == "function" then ok, done = pcall(D.GiveRide, c) -- (Wuber's own toast, with Undo)
				else ok, done = pcall(DR.GiftRide, c, true) end
				if ok and done then
					local te = tally(d)[k] or { name = c.name, paid = 0, free = 0 }
					te.free, te.at, te.name = (te.free or 0) + 1, time(), c.name
					d.tally[k] = te
					S.free(k, te)
					d.last[k] = time()
					table.insert(d.given, { t = time(), name = c.name, worth = price, why = why })
					while #d.given > 50 do table.remove(d.given, 1) end
					if NS.logLine then NS.logLine("mine", "g", (L["Free ride for %s (%s)"]):format(short(c.name), why)) end
					if NS.notify then NS.notify("tip") end
				end
			end
		end
	end
	busy = false
end)

-- (2.35.0) Wuber's Thanks and Tip messages, written from your style (WuberHudDB.msgs = { tone = "short" | "full" | nil (off),
-- saved = { kind = the text you had before } }). Set with Wuber's own DR.SetTemplate, only when the words change; off puts yours
-- back. The greeting is left as Wuber's own, which says "The ride is free." for a gifted ride by itself.
local function msgsDB()
	local m = WuberHudDB.msgs
	if type(m) ~= "table" then m = {} WuberHudDB.msgs = m end
	m.saved = type(m.saved) == "table" and m.saved or {}
	return m
end
local function wording(kind, tone, d)
	local every, picks = tonumber(d.every) or 0, tonumber(d.picks) or 0
	local short_ = tone == "short"
	local open = kind == "tip" and (short_ and "Thanks for the tip, {name}!" or "Thank you for the tip, {name}! Enjoy {dest}.") or (short_ and "Thx {name}!" or "Thanks {name}, enjoy {dest}!")
	if every >= 2 then
		return open .. (short_ and (" Every " .. ordinal(every) .. " ride with me is free - whisper !free to check yours.")
			or (" I gift every " .. ordinal(every) .. " ride to regulars instead of discounts. Whisper me !free to see how close you are."))
	elseif picks > 0 then
		return open .. (short_ and " Riders of the shift get a free ride - whisper !free to check."
			or " Each shift I pick riders for a free ride as a thank-you. Whisper me !free to see if you're one.")
	end
	return nil
end
local function applyMessages()
	local DR = W.Drive
	if type(WuberHudDB) ~= "table" or type(DR) ~= "table" or type(DR.SetTemplate) ~= "function" or type(DR.Template) ~= "function" then return end
	local m, d = msgsDB(), g()
	for _, kind in ipairs({ "thanks", "tip" }) do
		local want = m.tone and wording(kind, m.tone, d) or nil
		local now = DR.Template(kind)
		if want then
			if m.saved[kind] == nil then m.saved[kind] = (now ~= DR.TEMPLATES[kind]) and now or false end -- (yours, to put back)
			if now ~= want then pcall(DR.SetTemplate, kind, want) end
		elseif m.saved[kind] ~= nil then
			local back = m.saved[kind]
			pcall(DR.SetTemplate, kind, back or nil)
			m.saved[kind] = nil
		end
	end
end
NS.giftMessages = applyMessages

-- (2.35.0) "!free" in a whisper: their rides with me in the last 14 days, their free rides and whether the next is free.
-- (Not "rides": Wuber takes summon, sum, inv, invite, ride and taxi in a whisper as a booking.) Once a minute per rider at most.
-- (2.35.2) how long each rider waited, booking to landing: the last 10, in their tally
function NS.giftArrived(name, secs)
	secs = tonumber(secs)
	if type(WuberHudDB) ~= "table" or type(name) ~= "string" or not secs or secs <= 0 or secs > 900 then return end
	local t, k = tally(), key(name)
	if not k then return end
	local e = t[k] or { name = name, paid = 0, free = 0 }
	e.waits = type(e.waits) == "table" and e.waits or {}
	table.insert(e.waits, math.floor(secs + 0.5))
	while #e.waits > 10 do table.remove(e.waits, 1) end
	e.at = time()
	t[k] = e
end
local CMDS = { ["!free"] = true, ["free?"] = true, ["!gift"] = true, ["!gifts"] = true }
local asked = {}
local function statsLine(name)
	local d, k = g(), key(name)
	local from, rides, copper = time() - TALLY_DAYS * 86400, 0, 0
	NS.rideLines(function(line)
		local at, c, n = line:match("^(%d+),(%-?%d+),([^,]*)")
		at, c = tonumber(at), tonumber(c)
		if at and at >= from and n and n ~= "" and key(n) == k then
			local more = select(7, strsplit(",", line))
			if more ~= "0" then rides = rides + 1 end
			copper = copper + math.max(0, c or 0)
		end
	end)
	local e = tally(d)[k]
	local free = e and e.free or 0
	local every = tonumber(d.every) or 0
	local next_
	if d.owed[k] then next_ = "your next ride is FREE (rider of the shift)!"
	elseif every >= 2 and e and (e.paid or 0) >= every - 1 then next_ = "your next ride is FREE!"
	elseif every >= 2 then
		local left = every - 1 - (e and e.paid or 0)
		next_ = ("%d more paid ride%s to a free one (every %s ride is free)."):format(left, left == 1 and "" or "s", ordinal(every))
	else next_ = "no free ride waiting right now." end
	if S.on() and every >= 2 and not d.owed[k] then next_ = next_ .. " Rides with " .. S.full() .. " count too." end
	-- (2.35.2) no gold total: what they spent stays out of it (their Wuber shows it if they want it). Their waits, when known.
	local wait = ""
	if e and type(e.waits) == "table" and #e.waits > 0 then
		local sum, fast = 0, nil
		for _, w in ipairs(e.waits) do sum = sum + w if not fast or w < fast then fast = w end end
		wait = (" Usual wait %ds, fastest %ds."):format(math.floor(sum / #e.waits + 0.5), fast)
	end
	return ("Hi %s! Last 14 days: %d ride%s with me, %d free.%s Next: %s"):format(short(name), rides, rides == 1 and "" or "s", free, wait, next_)
end
NS.giftStats = statsLine
local cmdEv = CreateFrame("Frame")
cmdEv:RegisterEvent("CHAT_MSG_WHISPER")
cmdEv:SetScript("OnEvent", function(_, _, text, sender)
	if type(text) ~= "string" or type(sender) ~= "string" or type(WuberHudDB) ~= "table" then return end
	local cmd = text:lower():gsub("^%s+", ""):gsub("%s+$", "")
	if not CMDS[cmd] or g().command == false then return end
	local k = key(sender) or sender
	if asked[k] and GetTime() - asked[k] < 60 then return end
	asked[k] = GetTime()
	local ok, line = pcall(statsLine, sender)
	if not ok or type(line) ~= "string" then return end
	local fn = (type(C_ChatInfo) == "table" and C_ChatInfo.SendChatMessage) or SendChatMessage
	if type(fn) == "function" then pcall(fn, line:sub(1, 250), "WHISPER", nil, sender) end
end)

-- Riders of the shift: picked when Wuber ends a shift
local function pick(n, since)
	local d = g()
	local s = WuberHudDB.shiftNow
	if type(s) ~= "table" or type(s.rides) ~= "table" then return {} end
	local count, names = {}, {}
	for _, r in ipairs(s.rides) do
		if r.k and (r.t or 0) >= (since or 0) and not d.owed[r.k] then count[r.k] = (count[r.k] or 0) + 1 names[r.k] = r.n end
	end
	local out = {}
	for _ = 1, n do
		local total = 0
		for _, c in pairs(count) do total = total + c end
		if total <= 0 then break end
		local roll, at = math.random() * total, nil
		for k, c in pairs(count) do
			roll = roll - c
			if roll <= 0 then at = k break end
		end
		at = at or next(count)
		local m = NS.model
		d.owed[at] = { name = names[at], at = math.max(S.now(), (d.gone[at] or 0) + 1), rides = count[at], place = m and m.place and tostring(W.PlaceLabel and W.PlaceLabel(m.place) or m.place) or nil }
		out[#out + 1] = short(names[at])
		count[at] = nil
		S.tell(at)
	end
	return out
end
NS.giftPick = function(n, since) return pick(n, since) end
local hooked = false
local function hook()
	if hooked or type(W.Driver) ~= "table" or type(W.Driver.ShiftEnded) ~= "function" then return end
	hooked = true
	hooksecurefunc(W.Driver, "ShiftEnded", function(sum) NS.giftShiftEnd(sum) end)
end
-- (2.33.0) once per shift, whoever gets there first (this hook or the shift story, which shows them): the riders of the shift
local pickedFor = nil
function NS.giftShiftEnd(sum)
	local start = type(sum) == "table" and tonumber(sum.start) or 0
	if pickedFor == start and NS.lastPicks then return NS.lastPicks.names end
	pickedFor = start
	local n = tonumber(g().picks) or 0
	local list = {}
	if n > 0 then
		local ok, got = pcall(pick, n, start > 0 and start or nil)
		if ok then list = got end
	end
	NS.lastPicks = { at = time(), names = list }
	if #list > 0 then
		NS.say(L["Riders of the shift: "] .. table.concat(list, ", ") .. L[". Their next ride is free. You can send each a thank-you mail from the Style app if you like."])
		if NS.notify then NS.notify("trophy") end
	end
	return list
end

-- A thank-you mail, written into the open mailbox (you press Send)
local mailing = nil
local mev = CreateFrame("Frame")
mev:RegisterEvent("MAIL_SEND_SUCCESS")
mev:SetScript("OnEvent", function()
	local o = mailing and type(WuberHudDB) == "table" and g().owed[mailing]
	if o then o.mailed = S.now() S.tell(mailing) end
	mailing = nil
end)
local function mailFor(k)
	local o = g().owed[k]
	if not o then return end
	if not (MailFrame and MailFrame:IsShown() and SendMailNameEditBox) then
		NS.say(L["Open a mailbox first, then press Mail again."])
		return
	end
	if MailFrameTab_OnClick then pcall(MailFrameTab_OnClick, nil, 2) end
	-- (2.33.1) whole names, theirs and mine ("Darth Vadeer", "Portal Bob"), not just the first
	local me = (W.Full and W.Me and W.Full(W.Me())) or UnitName("player") or "me"
	me = tostring(me):gsub("%-.*$", "")
	local full = tostring(o.name or ""):gsub("%-.*$", "")
	SendMailNameEditBox:SetText(o.name or "")
	if SendMailSubjectEditBox then SendMailSubjectEditBox:SetText("Your next summon's on me!") end
	if SendMailBodyEditBox then
		SendMailBodyEditBox:SetText(("Hi %s,\n\nThanks for riding with me%s. You were picked as one of my riders of the shift, so your next summon%s is on me: just book as usual through Wuber and it'll be free.\n\nSee you soon,\n%s")
			:format(full, (o.rides or 0) > 1 and (" - " .. o.rides .. L[" rides last shift"]) or "", o.place and (L[" to "] .. o.place) or "", me))
	end
	mailing = k -- (marked as mailed once the game says the mail went)
end

-- (2.31.1) Who gets the next ride free by the every-Nth rule, and who is one paid ride away: { due = { names }, near = { names } }
local function dueList() -- (2.34.0: from the HUD's own tally)
	local d, out = g(), { due = {}, near = {}, riders = 0, free = 0 }
	local every = tonumber(d.every) or 0
	local rows = {}
	for k, e in pairs(tally(d)) do
		out.riders, out.free = out.riders + 1, out.free + (e.free or 0)
		rows[#rows + 1] = { k = k, e = e }
	end
	table.sort(rows, function(a, b) return (a.e.at or 0) > (b.e.at or 0) end)
	if every < 2 then return out end
	for _, r in ipairs(rows) do
		local paid = r.e.paid or 0
		if not d.owed[r.k] then
			if paid >= every - 1 then out.due[#out.due + 1] = short(r.e.name)
			elseif paid == every - 2 and paid > 0 then out.near[#out.near + 1] = short(r.e.name) end
		end
	end
	return out
end
local dueCache, dueAt
local function names(list, most)
	if #list == 0 then return L["nobody yet"] end
	local shown = {}
	for i = 1, math.min(most, #list) do shown[i] = list[i] end
	return table.concat(shown, ", ") .. (#list > most and (" +" .. (#list - most) .. L[" more"]) or "")
end

local function text(parent, size, justify, weight)
	local fs = T and T.Text(parent, size or "caption", "white", justify or "LEFT", weight or "medium") or NS.text(parent, justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end
local function chip(parent, w, label, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, 20)
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetAllPoints()
	b.label = text(b, "caption", "CENTER")
	b.label:SetPoint("CENTER")
	b.label:SetText(label)
	b:SetScript("OnClick", onClick)
	return b
end
local function lit(b, on) b.bg:SetColorTexture(on and VIOLET[1] or 1, on and VIOLET[2] or 1, on and VIOLET[3] or 1, on and 0.35 or 0.06) end

local function build()
	local f = CreateFrame("Frame", "WuberHudGifts", hud)
	frame = f
	f:SetSize(420, 420)
	f.baseW, f.baseH = 420, 420
	f:Hide()
	local y = -10
	local head = text(f, "sub", "LEFT", "bold")
	head:SetPoint("TOPLEFT", 12, y)
	head:SetText(L["Your style"])
	f.head = head
	-- (2.32.0) the styles: one click sets the price steps and the gifts below
	f.styles = {}
	for i, st in ipairs(NS.STYLES or {}) do
		local b = chip(f, 72, st.name, function() NS.styleSet(st.id) applyMessages() f.draw() end)
		b:SetPoint("TOPLEFT", 12 + (i - 1) * 76, -34)
		b.id = st.id
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(st.name, 1, 1, 1)
			GameTooltip:AddLine(st.blurb, 0.8, 0.8, 0.8, true)
			local sp = st.steps
			GameTooltip:AddLine(" ")
			GameTooltip:AddDoubleLine(L["Price steps"], (not (sp.solo or sp.cheap or sp.busy)) and L["never up"] or table.concat((function()
				local o = {}
				if sp.solo then o[#o + 1] = "alone" end
				if sp.cheap then o[#o + 1] = L["still cheapest"] end
				if sp.busy then o[#o + 1] = "busy" end
				return o end)(), ", "), 0.7, 0.7, 0.7, 1, 1, 1)
			GameTooltip:AddDoubleLine(L["Free ride"], st.every >= 2 and (L["every "] .. st.every .. (st.every == 2 and "nd" or st.every == 3 and "rd" or "th")) or L["off"], 0.7, 0.7, 0.7, 1, 1, 1)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		f.styles[i] = b
	end
	f.blurb = text(f, "caption", "LEFT")
	f.blurb:SetPoint("TOPLEFT", 12, -60)
	f.blurb:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	local lp = text(f, "body", "LEFT", "bold")
	lp:SetPoint("TOPLEFT", 12, -82)
	lp:SetText(L["Price steps up"])
	f.lp = lp
	-- (2.35.1) two tabs, as the page grew: Style (style, price steps, messages) and Free rides (gifts, riders of the shift)
	WuberHudDB.styleTab = WuberHudDB.styleTab or "style"
	f.tabs = {}
	for i, tb in ipairs({ { "style", L["Style"] }, { "gifts", L["Free rides"] } }) do
		local b = chip(f, 76, tb[2], function() WuberHudDB.styleTab = tb[1] f.draw() end)
		b:SetPoint("TOPRIGHT", -12 - (2 - i) * 80, -8)
		b.id = tb[1]
		f.tabs[i] = b
	end
	f.stepChips = {}
	for i, e in ipairs({ { "solo", L["When alone"] }, { "cheap", L["Still cheapest"] }, { "busy", L["When busy"] } }) do
		local b = chip(f, 100, e[2], function()
			local sp = NS.styleSteps()
			NS.styleTweak(e[1], not sp[e[1]])
			f.draw()
		end)
		b:SetPoint("TOPLEFT", 12 + (i - 1) * 104, -100)
		b.key = e[1]
		f.stepChips[i] = b
	end
	-- every Nth ride
	local l1 = text(f, "body", "LEFT", "bold")
	l1:SetPoint("TOPLEFT", 12, -130)
	l1:SetText(L["Free ride every"])
	f.l1 = l1
	f.every = {}
	for i, e in ipairs(EVERY) do
		local b = chip(f, 52, e[2], function()
			local d = g()
			if e[1] >= 2 and not d.since then d.since = time() end -- (2.31.1: paid rides count from the very first time it's on; off and on again keeps everyone's count)
			d.every = e[1]
			WuberHudDB.style = "custom" -- (2.32.0: changed by hand)
			applyMessages()
			f.draw()
		end)
		b:SetPoint("TOPLEFT", 12 + (i - 1) * 56, -148)
		b.v = e[1]
		f.every[i] = b
	end
	-- (2.42.0) shared with my other summoner: the button, and a box for the name in its place while it's typed
	f.share = chip(f, 116, L["Share"], function()
		f.shareBox:SetText(S.on() or "")
		f.shareBox:Show()
		f.shareBox:SetFocus()
		f.shareBox:HighlightText()
		GameTooltip:Hide()
	end)
	f.share:SetPoint("TOPRIGHT", -12, -52)
	f.share:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(L["Share free rides"], 1, 1, 1)
		GameTooltip:AddLine(L["For two summoners of your own at once: a ride with either counts, and a free ride is given once, by whichever they book. Set it on both, each with the other's full name."], 0.8, 0.8, 0.8, true)
		local st, col = S.status()
		GameTooltip:AddLine(L["Now: "] .. st, col[1], col[2], col[3], true)
		GameTooltip:AddLine(L["Click to type the name. Leave it empty to stop sharing."], 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	f.share:SetScript("OnLeave", function() GameTooltip:Hide() end)
	local sb = CreateFrame("EditBox", nil, f)
	f.shareBox = sb
	sb:SetSize(230, 20)
	sb:SetPoint("TOPRIGHT", -12, -30)
	sb:SetFrameLevel(f:GetFrameLevel() + 10)
	sb:SetAutoFocus(false)
	sb:SetFontObject(ChatFontNormal or GameFontHighlightSmall)
	sb:SetTextInsets(6, 6, 0, 0)
	sb:SetMaxLetters(60)
	local sbg = sb:CreateTexture(nil, "BACKGROUND")
	sbg:SetAllPoints()
	sbg:SetColorTexture(0, 0, 0, 0.9)
	sb.hint = text(sb, "caption", "LEFT")
	sb.hint:SetPoint("LEFT", 6, 0)
	sb.hint:SetText(L["Other summoner's full name, Enter"])
	sb.hint:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	sb:SetScript("OnTextChanged", function(self) self.hint:SetShown(self:GetText() == "") end)
	sb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	sb:SetScript("OnEditFocusLost", function(self) self:Hide() end)
	sb:SetScript("OnEnterPressed", function(self)
		local name = self:GetText() or ""
		if not name:find("%S") then
			if S.on() then NS.giftShare("off") end
		else
			NS.giftShare(name)
		end
		self:ClearFocus()
		f.draw()
	end)
	sb:Hide()
	f.everyNote = text(f, "caption", "LEFT")
	f.everyNote:SetPoint("TOPLEFT", 12, -174)
	f.everyNote:SetWordWrap(true)
	f.everyNote:SetJustifyV("TOP")
	-- riders of the shift
	f.l2 = text(f, "body", "LEFT", "bold")
	f.l2:SetText(L["Riders of the shift"])
	f.picks = {}
	for i, p in ipairs(PICKS) do
		local b = chip(f, 40, p[2], function() g().picks = p[1] applyMessages() f.draw() end)
		b.v = p[1]
		f.picks[i] = b
	end
	f.picksNote = text(f, "caption", "LEFT")
	f.picksNote:SetWordWrap(true)
	f.picksNote:SetJustifyV("TOP")
	f.picksNote:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	-- (2.35.0) messages
	f.l4 = text(f, "body", "LEFT", "bold")
	f.l4:SetText(L["Thanks & tip messages"])
	f.tones = {}
	for i, tn in ipairs({ { nil, L["Yours"] }, { "short", L["Short"] }, { "full", L["Detailed"] } }) do
		local b = chip(f, 76, tn[2], function() msgsDB().tone = tn[1] applyMessages() f.draw() end)
		b.tone = tn[1] or false
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(tn[2], 1, 1, 1)
			if not tn[1] then
				GameTooltip:AddLine(L["Your own words, as you set them in Wuber's Messages. The HUD leaves them alone."], 0.8, 0.8, 0.8, true)
			else
				local th, tp = wording("thanks", tn[1], g()), wording("tip", tn[1], g())
				GameTooltip:AddLine(th and (L["Thanks: "] .. th) or L["Nothing to say with no free rides on: yours stay."], 0.8, 0.8, 0.8, true)
				if tp then GameTooltip:AddLine(L["Tip: "] .. tp, 0.8, 0.8, 0.8, true) end
			end
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		f.tones[i] = b
	end
	f.cmdNote = text(f, "caption", "LEFT")
	f.cmdNote:SetWordWrap(true)
	f.cmdNote:SetJustifyV("TOP")
	f.cmdNote:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	f.pickNow = chip(f, 96, L["Pick now"], function()
		local n = tonumber(g().picks) or 0
		local s = WuberHudDB.shiftNow
		local list = pick(n > 0 and n or 3, type(s) == "table" and s.start or nil)
		NS.say(#list > 0 and (L["Riders of the shift: "] .. table.concat(list, ", ") .. L[". Their next ride is free."]) or L["Nobody to pick yet: no rides this shift."])
		f.draw()
	end)
	-- owed
	f.l3 = text(f, "body", "LEFT", "bold")
	f.l3:SetText(L["Riders of the shift: free ride waiting"])
	-- (2.43.0) every waiting free ride taken back at once: a second click within 4 s does it
	f.clear = chip(f, 64, L["Clear all"], function(self)
		if GetTime() > (self.sure or 0) then
			self.sure = GetTime() + 4
		else
			self.sure = nil
			local ks = {}
			for k in pairs(g().owed) do ks[#ks + 1] = k end
			for _, k in ipairs(ks) do S.drop(k) end
		end
		f.draw()
	end)
	f.clear:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine(L["Clear all"], 1, 1, 1)
		GameTooltip:AddLine(L["Cancels every free ride waiting here. Anyone you've mailed has been promised theirs. Click twice to do it."], 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	f.clear:SetScript("OnLeave", function() GameTooltip:Hide() end)
	f.rows = {}
	for i = 1, 4 do -- (2.35.1: four, with "+N more" under them, so it stays on the page)
		local r = CreateFrame("Frame", nil, f)
		r:SetHeight(22)
		r.name = text(r, "caption", "LEFT", "bold")
		r.name:SetPoint("LEFT", 0, 0)
		r.info = text(r, "caption", "LEFT")
		r.info:SetPoint("LEFT", 120, 0)
		r.info:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
		r.mail = chip(r, 46, L["Mail"], function() mailFor(r.k) end)
		r.mail:SetPoint("RIGHT", -52, 0)
		r.mail:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_LEFT")
			GameTooltip:AddLine(L["Thank-you mail"], 1, 1, 1)
			GameTooltip:AddLine(L["At an open mailbox: fills in their name and a thank-you saying their next summon is free. It's optional, and nothing goes until you press Send."], 0.8, 0.8, 0.8, true)
			GameTooltip:Show()
		end)
		r.mail:SetScript("OnLeave", function() GameTooltip:Hide() end)
		r.drop = chip(r, 46, L["Drop"], function() S.drop(r.k) f.draw() end)
		r.drop:SetPoint("RIGHT", 0, 0)
		f.rows[i] = r
	end
	f.none = text(f, "caption", "LEFT")
	f.none:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	f.given = text(f, "caption", "LEFT")
	f.given:SetWordWrap(true)
	f.given:SetJustifyV("TOP")

	function f.draw()
		local d, W_ = g(), f:GetWidth() or 420
		local sid, blurb = WuberHudDB.style, nil
		for i, b in ipairs(f.styles) do
			lit(b, b.id == sid)
			if b.id == sid then blurb = NS.STYLES[i].blurb end
		end
		local led = NS.crewLead()
		f.blurb:SetText(led and (L["%s leads this crew. Your price steps wait until you lead one."]):format(led.name) or blurb or (sid == "custom" and L["Custom: your own mix. Pick a style to set everything at once."] or L["Pick a style to set the price steps and gifts in one click."]))
		local sp = NS.styleSteps()
		for _, b in ipairs(f.stepChips) do lit(b, sp[b.key] == true) end
		for _, b in ipairs(f.every) do lit(b, b.v == (tonumber(d.every) or 0)) end
		-- (2.35.1) the tab: what shows, and where
		local tab = WuberHudDB.styleTab == "gifts" and "gifts" or "style"
		for _, b in ipairs(f.tabs) do lit(b, b.id == tab) end
		local onStyle, onGifts = tab == "style", tab == "gifts"
		f.head:SetText(onStyle and L["Your style"] or L["Free rides"])
		for _, b in ipairs(f.styles) do b:SetShown(onStyle) end
		for _, b in ipairs(f.stepChips) do b:SetShown(onStyle) end
		f.blurb:SetShown(onStyle)
		f.lp:SetShown(onStyle)
		f.l4:SetShown(onStyle)
		for _, b in ipairs(f.tones) do b:SetShown(onStyle) end
		f.cmdNote:SetShown(onStyle)
		f.l1:SetShown(onGifts)
		for _, b in ipairs(f.every) do b:SetShown(onGifts) end
		f.everyNote:SetShown(onGifts)
		f.share:SetShown(onGifts)
		if not onGifts then f.shareBox:Hide() end
		f.l2:SetShown(onGifts)
		for _, b in ipairs(f.picks) do b:SetShown(onGifts) end
		f.pickNow:SetShown(onGifts)
		f.picksNote:SetShown(onGifts)
		f.l3:SetShown(onGifts)
		f.given:SetShown(onGifts)
		if not onGifts then for _, r in ipairs(f.rows) do r:Hide() end f.none:Hide() f.clear:Hide() end
		if onStyle then
			local ys = -130
			f.l4:ClearAllPoints()
			f.l4:SetPoint("TOPLEFT", 12, ys)
			local tone = msgsDB().tone or false
			for i, b in ipairs(f.tones) do
				b:ClearAllPoints()
				b:SetPoint("TOPLEFT", 12 + (i - 1) * 80, ys - 20)
				lit(b, b.tone == tone)
			end
			f.cmdNote:ClearAllPoints()
			f.cmdNote:SetPoint("TOPLEFT", 12, ys - 46)
			f.cmdNote:SetWidth(W_ - 24)
			f.cmdNote:SetText(L["Riders can whisper you |cffffffff!free|r to see their rides and free rides with you, how quickly you summon them, and whether their next ride is free."])
			return
		end
		f.l1:ClearAllPoints()
		f.l1:SetPoint("TOPLEFT", 12, -34)
		for i, b in ipairs(f.every) do b:ClearAllPoints() b:SetPoint("TOPLEFT", 12 + (i - 1) * 56, -52) end
		f.everyNote:ClearAllPoints()
		f.everyNote:SetPoint("TOPLEFT", 12, -78)
		for _, b in ipairs(f.picks) do lit(b, b.v == (tonumber(d.picks) or 0)) end
		local every = tonumber(d.every) or 0
		local DR = W.Drive
		local own = type(DR) == "table" and type(DR.Template) == "function" and DR.TEMPLATES and DR.Template("greet") ~= DR.TEMPLATES.greet
		local note
		if every < 2 then note = L["|cff8c8aa0Off. Pick a number to give regulars a free ride every so often.|r"]
		else
			note = (L["After %d paid ride%s with you, the next one is free, gifted before you cast (Wuber's greeting then says \"The ride is free.\")."])
				:format(every - 1, every - 1 == 1 and "" or "s")
			if own then note = note .. L["\n|cffffb340Your greeting has your own wording, so it will still name the fare. Reset to default (Wuber > Messages > Greeting) to say \"The ride is free.\"|r"] end
			if DR and DR.Regulars and DR.Regulars() then note = note .. L["\n|cffffb340Wuber's regulars discount is on too: you may want it off, so riders don't get both.|r"] end
		end
		if every >= 2 then -- (2.31.1: who's next)
			local du = dueList()
			note = note .. (L["\n|cff5ce67aNext ride free (%d):|r %s\n|cff8c8aa0One paid ride away (%d):|r %s\n|cff8c8aa0Counting %d riders (a rider drops off after %d days without a ride).|r"])
				:format(#du.due, names(du.due, 5), #du.near, names(du.near, 5), du.riders, TALLY_DAYS)
		end
		local sharing = S.on()
		f.share.label:SetText(sharing and (L["Shared: "] .. S.full()) or L["Share: off"])
		lit(f.share, sharing ~= nil)
		if sharing then
			local st, col = S.status()
			note = note .. (L["\n|cff%02x%02x%02xShared %s.|r"]):format(math.floor(col[1] * 255), math.floor(col[2] * 255), math.floor(col[3] * 255), st)
		end
		f.everyNote:SetWidth(W_ - 24)
		f.everyNote:SetText(note)
		local y = -78 - (f.everyNote:GetStringHeight() or 14) - 16
		f.l2:ClearAllPoints()
		f.l2:SetPoint("TOPLEFT", 12, y)
		for i, b in ipairs(f.picks) do b:ClearAllPoints() b:SetPoint("TOPLEFT", 12 + (i - 1) * 44, y - 20) end
		f.pickNow:ClearAllPoints()
		f.pickNow:SetPoint("TOPRIGHT", -12, y - 20)
		f.picksNote:ClearAllPoints()
		f.picksNote:SetPoint("TOPLEFT", 12, y - 46)
		f.picksNote:SetWidth(W_ - 24)
		local nPicks = tonumber(d.picks) or 0
		f.pickNow:SetShown(nPicks > 0)
		f.picksNote:SetText(nPicks > 0
			and (L["When you end a shift, %s of its riders %s picked at random to get their next ride free (more rides, better odds). Mail is optional: it's never sent for you."]):format(nPicks, nPicks == 1 and "is" or "are")
			or L["Off. Turn it on to give a few random riders their next ride free when you end a shift. It's separate from the free ride above, and you never have to send mail."])
		y = y - 46 - (f.picksNote:GetStringHeight() or 14) - 14
		f.l3:ClearAllPoints()
		f.l3:SetPoint("TOPLEFT", 12, y)
		y = y - 22
		local list = {}
		for k, o in pairs(d.owed) do
			if time() - (o.at or 0) > OWED_DAYS * 86400 then d.owed[k] = nil else list[#list + 1] = { k = k, o = o } end
		end
		table.sort(list, function(a, b) -- (2.33.1: not yet mailed first, then the newest)
			if (a.o.mailed ~= nil) ~= (b.o.mailed ~= nil) then return a.o.mailed == nil end
			return (a.o.at or 0) > (b.o.at or 0)
		end)
		-- (2.43.0) off and nobody waiting: nothing to show here
		local quiet = nPicks == 0 and #list == 0
		f.l3:SetShown(not quiet)
		f.l3:SetText(("%s (%d)"):format(nPicks > 0 and L["Free ride waiting"] or L["Still waiting for a free ride"], #list))
		f.clear:SetShown(#list > 0)
		f.clear:ClearAllPoints()
		f.clear:SetPoint("TOPRIGHT", -12, y + 25)
		f.clear.label:SetText(GetTime() <= (f.clear.sure or 0) and L["Sure?"] or L["Clear all"])
		if quiet then y = y + 22 end
		-- (2.43.0) as many names as the page has room for, with the lines under them
		local most = math.max(1, math.min(#f.rows, math.floor(((f:GetHeight() or 420) + y - 62) / 24)))
		for i, r in ipairs(f.rows) do
			local e = i <= most and list[i] or nil
			r:SetShown(e ~= nil)
			if e then
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", 12, y)
				r:SetPoint("RIGHT", f, "RIGHT", -12, 0)
				r.k = e.k
				r.name:SetText((tostring(e.o.name or "?"):gsub("%-.*$", "")))
				r.mail.label:SetText(e.o.mailed and L["Mailed"] or L["Mail"])
				r.mail.label:SetTextColor(e.o.mailed and 0.36 or 1, e.o.mailed and 0.9 or 1, e.o.mailed and 0.45 or 1)
				r.info:SetText(((e.o.rides or 0) > 0 and (e.o.rides .. L[" ride"] .. (e.o.rides == 1 and "" or "s") .. " · ") or "") .. date("%d %b", e.o.at or time()))
				y = y - 24
			end
		end
		f.none:SetShown(not quiet and (#list == 0 or #list > most))
		f.none:ClearAllPoints()
		f.none:SetPoint("TOPLEFT", 12, y)
		f.none:SetText(#list == 0 and L["Nobody right now."] or (L["+%d more (each waits until they next book, or %d days)"]):format(#list - most, OWED_DAYS))
		if not quiet and (#list == 0 or #list > most) then y = y - 18 end
		-- given
		local n, worth, since = 0, 0, time() - 86400
		for _, e in ipairs(d.given) do if (e.t or 0) >= since then n, worth = n + 1, worth + (e.worth or 0) end end
		f.given:ClearAllPoints()
		f.given:SetPoint("TOPLEFT", 12, y - 10)
		f.given:SetWidth(W_ - 24)
		local last = d.given[#d.given]
		f.given:SetText(n > 0 and (L["|cff5ce67aLast 24 hours: %d free ride%s given, worth about %s.|r%s"]):format(n, n == 1 and "" or "s", NS.coins(worth),
			last and (L["\n|cff8c8aa0Latest: %s (%s), %s.|r"]):format(short(last.name), last.why or "gift", date("%H:%M", last.t)) or "")
			or L["|cff8c8aa0No free rides given in the last 24 hours.|r"])
	end
	local wait = 0
	f:SetScript("OnShow", function() wait = 0 end)
	f:SetScript("OnUpdate", function(_, dt)
		wait = wait - dt
		if wait > 0 then return end
		wait = 2
		local ok, why = pcall(f.draw)
		if not ok and not f.told then f.told = true geterrorhandler()("Wuber HUD gifts: " .. tostring(why)) end
	end)
end
function NS.giftsFrame() return frame end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
	C_Timer.After(1, hook)
	C_Timer.After(3, S.start) -- (2.42.0)
	C_Timer.After(3, F.start) -- (2.46.0)
	C_Timer.After(0.8, function()
		if not hud then return end
		local ok, why = pcall(build)
		if not ok then NS.say(L["The Gifts app couldn't start: "] .. tostring(why)) end
	end)
end)
end)()

---------------------------------------------------------------------------
-- (2.46.1) /wuhud debug drivers: how many drivers Wuber holds on this character, and how it came by them. Numbers only, no names; it
-- reads, and asks nobody anything. Heard: the driver's own word, on the channel or by whisper. Second-hand (d.told): from another
-- driver's list, which Wuber only collects while its window or a map with its pins is open, 60 at the most.
---------------------------------------------------------------------------
;(function()
local function safe(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a = pcall(fn, ...)
	return ok and a or nil
end
local function part(name) local m = safe(W.Mod, name) return type(m) == "table" and m or {} end
function NS.driverCount()
	local c = { all = 0, channel = 0, whisper = 0, told = 0, ranked = 0, open = 0, here = 0, hereTold = 0, ages = { 0, 0, 0, 0 } }
	local t, place = GetTime(), NS.model and NS.model.place
	for key, d in pairs(type(W.drivers) == "table" and W.drivers or {}) do
		if type(d) == "table" and key ~= W.myKey then
			c.all = c.all + 1
			if d.told then c.told = c.told + 1
			elseif d.via == "CHANNEL" then c.channel = c.channel + 1
			else c.whisper = c.whisper + 1 end
			if type(d.rank) == "number" and not d.told then c.ranked = c.ranked + 1 end
			if d.state == "open" and not d.told then c.open = c.open + 1 end
			if place and type(d.dest) == "string" and W.SamePlace and safe(W.SamePlace, d.dest, place) == true then
				if d.told then c.hereTold = c.hereTold + 1 else c.here = c.here + 1 end
			end
			local age = t - (tonumber(d.heard) or 0)
			local i = age <= 60 and 1 or age <= 300 and 2 or age <= 660 and 3 or 4
			c.ages[i] = c.ages[i] + 1
		end
	end
	c.place = place
	c.looking = safe(W.UI and W.UI.IsShown) == true or safe(part("Net.Discovery").mapLooks) == true
	return c
end
function NS.debugDrivers()
	local c = NS.driverCount()
	NS.say((L["Wuber knows %d other drivers: %d heard on the channel, %d by whisper, %d second-hand."]):format(c.all, c.channel, c.whisper, c.told))
	NS.say((L["Last heard: %d within a minute, %d within 5, %d within 11, %d longer ago. %d send a ride count."]):format(c.ages[1], c.ages[2], c.ages[3], c.ages[4], c.ranked))
	if c.place then NS.say((L["At %s: %d heard, %d second-hand."]):format(tostring(W.PlaceLabel and W.PlaceLabel(c.place) or c.place), c.here, c.hereTold)) end
	local more = 0
	for key in pairs(NS.scouted or {}) do if not W.drivers[key] then more = more + 1 end end
	if type(WuberHudDB) == "table" and WuberHudDB.scout then NS.say(L["Scout: "] .. (NS.scoutStatus()) .. (NS.scouted and (" " .. more .. L[" drivers only your scout knows."]) or "")) end
	NS.say(L["Wuber's window: "] .. (c.looking and L["open, so it is collecting second-hand lists."] or L["closed, so it collects no second-hand lists."]))
	local st = safe(W.ChannelSlots)
	if type(st) == "table" then
		local joined, names = 0, 0
		for _, r in ipairs(type(st.plan) == "table" and st.plan or {}) do names = names + 1 if r.joined then joined = joined + 1 end end
		NS.say((L["Channel: %s, in %d of the %d it wants, speaking on number %s."]):format(tostring(st.role or L["not in use"]), joined, names, tostring(st.place or L["- (its own messages aren't coming back)"])))
	end
	-- (2.46.2) which channel number the other open drivers say they speak on, and why this character isn't on a lower one
	local counts = safe(part("Net.ChannelSlots").named)
	local list, said = {}, 0 -- (Wuber leaves out the numbers this character was refused, so the rest is said as well)
	for i, n in pairs(type(counts) == "table" and counts or {}) do
		if type(i) == "number" and type(n) == "number" and n > 0 then list[#list + 1] = { i, n } said = said + n end
	end
	table.sort(list, function(a, b) return a[1] < b[1] end)
	for i, e in ipairs(list) do list[i] = (L["%d on number %d"]):format(e[2], e[1]) end
	NS.say(L["Others speak: "] .. (#list > 0 and table.concat(list, ", ") or L["nobody on a number this character can use"])
		.. (L["; %d more don't say, or are on one it was refused."]):format(math.max(0, c.open - said)))
	local cs = safe(W.ChannelStatus)
	if type(cs) == "table" then
		local sk = type(cs.skips) == "table" and cs.skips or {}
		NS.say((L["Passed over: %d now. This session: %d refused, %d locked, %d silent. Room for %s channels in all."]):format(tonumber(cs.skippedNow) or 0,
			tonumber(sk.refused) or 0, tonumber(sk.lock) or 0, tonumber(sk.silent) or 0, tostring(cs.limit or "?")))
	end
end
end)()

---------------------------------------------------------------------------
-- (2.47.0) How much of the market this character hears. Drivers are spread over several of Wuber's channels, and a driver only hears the
-- ones on their own, so shares, prices and Elsewhere can rest on a few of them.
--   NS.partial(): true when drivers say they speak on other channels than mine (APART at least, and a quarter of those who say) and no
--   scout makes up for it. Held for HOLD s, so it doesn't flicker.
-- The scout: another character of your own, logged in and not driving, tells this one which drivers it hears (WuberHudDB.scout = the other
-- one's full name, set on both; /wuhud scout). Off until you set it. Hidden whispers between those two alone, on the prefix WuberHUD:
--     SCOUT~1~want~n~place     driver to scout, once a minute while open; n: how many it has now
--     SCOUT~1~live~n~open      scout to driver, every 45 s; open: 1 while Wuber's window is open there
--     SCOUT~1~rows~row~row     scout to driver: name;place;price;state;rides;flags. A change at once, the rest every RESEND s.
--   flags: t passed on by others (not their own word), h WUBER HOUR, q not heard for 5 minutes. State x: gone.
--   At most one message every 2 s. Nothing is asked of other players, nothing goes on Wuber's channels, and nothing is saved.
---------------------------------------------------------------------------
;(function()
local K = { PREFIX = "WuberHUD", APART = 3, PART = 0.25, HOLD = 180, ASK = 60, LIVE = 45, SILENT = 150, RESEND = 300, KEEP = 700, MOST = 400 }
local LETTER, STATE = { open = "o", busy = "b", paused = "p" }, { o = "open", b = "busy", p = "paused" }
local askAt, heardAt, windowOpen, sentAt, awayTill = -1000, nil, nil, -1000, -1000 -- the driver's side (the last two: both)
local wantedAt, liveAt, fullAt, place, sent = nil, -1000, -1000, nil, {} -- the scout's side
local look, apartAt, apart, noticed = -1000, -1000, 0, false

local function other() local n = type(WuberHudDB) == "table" and WuberHudDB.scout return type(n) == "string" and n or nil end
-- Open for riders, paused too, and not as a crew's clicker. (2.48.1: W.Drive.on is true on every character, riders as well)
local function driving() return type(W.Drive) == "table" and W.Drive.on and dr("IsOpen") == true and dr("Role") ~= "helper" and not NS.crewLead() or false end
local function first(name) return W.Short and W.Short(name) or name end

local function countApart()
	local ok, part = pcall(W.Mod, "Net.ChannelSlots")
	local okS, st = pcall(W.ChannelSlots)
	if not (ok and okS and type(part) == "table" and type(part.named) == "function" and type(st) == "table" and tonumber(st.place)) then return 0 end
	local okN, counts = pcall(part.named)
	local away, all = 0, 0
	for i, n in pairs(okN and type(counts) == "table" and counts or {}) do
		if type(i) == "number" and type(n) == "number" then
			all = all + n
			if i ~= st.place then away = away + n end
		end
	end
	return away >= K.APART and away >= all * K.PART and away or 0
end
function NS.partial()
	if not driving() or NS.scouted then return false end
	local t = GetTime()
	if t - look >= 5 then
		look = t
		local n = countApart()
		if n > 0 then apart, apartAt = n, t end
	end
	return t - apartAt < K.HOLD
end
-- What to say of it, and the colour; nil when there's nothing to say
function NS.coverage()
	if not driving() then return nil end
	local to = other()
	if NS.scouted then
		if windowOpen == false then return (L["Open Wuber's window on your scout %s, so it hears more drivers."]):format(first(to)), AMBER end
		local more = 0
		for key in pairs(NS.scouted) do if not W.drivers[key] then more = more + 1 end end
		return (L["With your scout %s: %d more driver%s."]):format(first(to), more, more == 1 and "" or "s"), GREEN
	end
	local quiet = to and (L["Your scout %s isn't answering."]):format(first(to))
	if NS.partial() then
		return (L["Only some drivers: at least %d speak on channels you can't hear, so these figures can be off."]):format(apart) .. (quiet and " " .. quiet or ""), AMBER
	end
	if quiet then return quiet, AMBER end
	return nil
end
function NS.coverLine(tip)
	local words, c = NS.coverage()
	if words then tip:AddLine(words, c[1], c[2], c[3], true) end
end

local function send(text)
	local CI, to = C_ChatInfo, other()
	if not to or #text > 250 or type(CI) ~= "table" or type(CI.SendAddonMessage) ~= "function" then return false end
	sentAt = GetTime()
	local ok, got = pcall(CI.SendAddonMessage, K.PREFIX, text, "WHISPER", to)
	return ok and got ~= false and (type(got) ~= "number" or got == 0)
end
local function word(v, most) return (tostring(v or ""):gsub("[~;|%c]", " "):sub(1, most)) end

-- The scout: what it has to tell, the drivers at my driver's place first, then those heard first-hand, then the longest waiting
local function tell()
	local t, due, now = GetTime(), {}, {}
	local them = W.Key(other())
	for key, d in pairs(W.drivers) do
		if key ~= them and isRival(key, d) and type(d.name) == "string" and type(d.dest) == "string" and W.Key(d.name) == key then
			local told = d.told == true
			local heard = tonumber(d.heard)
			local row = table.concat({ word(d.name, 60), word(d.dest, 60), ("%d"):format(tonumber(d.price) or 0), LETTER[d.state],
				not told and type(d.rank) == "number" and ("%d"):format(d.rank) or "",
				(told and "t" or "") .. (d.wuberHour == true and "h" or "") .. (heard and t - heard > 300 and "q" or "") }, ";")
			now[key] = true
			local was = sent[key]
			if not was or was.row ~= row or t - was.at > K.RESEND then
				due[#due + 1] = { key = key, row = row, at = was and was.at or 0, top = (place and samePlace(d.dest, place) and 2 or 0) + (told and 0 or 1) }
			end
		end
	end
	for key, was in pairs(sent) do
		if not now[key] then due[#due + 1] = { key = key, row = was.row:match("^[^;]*") .. ";;0;x;;", gone = true, at = was.at, top = 1 } end
	end
	table.sort(due, function(a, b)
		if a.top ~= b.top then return a.top > b.top end
		if a.at ~= b.at then return a.at < b.at end
		return a.key < b.key
	end)
	local text, n = "SCOUT~1~rows", 0
	for _, e in ipairs(due) do
		if #text + 1 + #e.row > 250 then break end
		text, n = text .. "~" .. e.row, n + 1
	end
	if n == 0 or not send(text) then return end -- (held back by the game: the same again next time)
	for i = 1, n do
		local e = due[i]
		sent[e.key] = not e.gone and { row = e.row, at = t } or nil
	end
end

local function take(row)
	local p = {}
	for field in (row .. ";"):gmatch("([^;]*);") do p[#p + 1] = field end
	local key = p[1] and p[1] ~= "" and W.Key(p[1])
	if not key or key == W.myKey or #p < 6 then return end
	local state, price, rank = STATE[p[4]], tonumber(p[3]), tonumber(p[5])
	if p[4] == "x" or not state or not price or price < 0 or p[2] == "" then NS.scouted[key] = nil return end
	local n = 0
	for _ in pairs(NS.scouted) do n = n + 1 end
	if n >= K.MOST and not NS.scouted[key] then return end
	local t, told, quiet = GetTime(), p[6]:find("t") ~= nil, p[6]:find("q") ~= nil
	NS.scouted[key] = { key = key, name = p[1], dest = p[2], price = price, state = state, rank = not told and rank or nil, told = told or nil,
		wuberHour = p[6]:find("h") ~= nil or nil, quietRow = quiet or nil, heard = quiet and t - 330 or t, at = t, scout = true }
end
local function forget() NS.scouted, heardAt, windowOpen, askAt = nil, nil, nil, -1000 end

local function heard(text)
	local p = {}
	for field in (text .. "~"):gmatch("([^~]*)~") do p[#p + 1] = field end
	if p[1] ~= "SCOUT" or p[2] ~= "1" then return end
	awayTill = -1000
	if p[3] == "want" then
		if driving() then return end
		local t, have, n = GetTime(), tonumber(p[4]) or 0, 0
		for _ in pairs(sent) do n = n + 1 end
		-- it has lost what I told it (a /reload there, a long break): all of it again
		if not wantedAt or t - wantedAt > K.SILENT or (have < n / 2 and t - fullAt > 50) then sent, fullAt, liveAt = {}, t, -1000 end
		wantedAt, place = t, p[5] ~= "" and p[5] or nil
		return
	end
	if not driving() then return end
	NS.scouted = NS.scouted or {}
	heardAt = GetTime()
	if p[3] == "live" then windowOpen = p[5] == "1"
	elseif p[3] == "rows" then for i = 4, #p do take(p[i]) end end
	if not noticed then
		noticed = true
		NS.say(L["Your scout "] .. first(other()) .. L[" is connected."])
	end
end

local function tick()
	local to, t = other(), GetTime()
	if driving() then
		wantedAt = nil
		if NS.partial() and not noticed and not to and NS.model and NS.model.status == "OPEN" then
			noticed = true
			NS.say(NS.coverage() .. L[" Another character of yours can listen for you: /wuhud scout"])
		end
		if not to then return end
		if heardAt and t - heardAt > K.SILENT then NS.scouted, heardAt, windowOpen = nil, nil, nil end
		local n = 0
		for key, d in pairs(NS.scouted or {}) do
			if t - d.at > K.KEEP then NS.scouted[key] = nil
			else
				n = n + 1
				if not d.quietRow then d.heard = t end -- (the scout says so when it stops hearing them)
			end
		end
		if t - askAt >= K.ASK and t >= awayTill then
			if send(("SCOUT~1~want~%d~%s"):format(n, word(NS.model and NS.model.place, 60))) then askAt = t end
		end
		return
	end
	if NS.scouted or heardAt then forget() end
	if not to or not wantedAt or t < awayTill then return end
	if t - wantedAt > K.SILENT then wantedAt = nil return end
	if t - liveAt >= K.LIVE then
		local c = NS.driverCount()
		if send(("SCOUT~1~live~%d~%d"):format(c.all, c.looking and 1 or 0)) then liveAt = t end
		return
	end
	tell()
end

local function notFound(text) -- "No player named X ..." about the other one, just after I sent: kept out of chat, and quiet for a while
	text = W.Plain(text)
	local fmt, to = ERR_CHAT_PLAYER_NOT_FOUND_S, other()
	if type(text) ~= "string" or type(fmt) ~= "string" or not to or GetTime() - sentAt > 10 then return false end
	local name = text:match("^" .. fmt:gsub("%%%d?%$?s", "\1"):gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"):gsub("\1", "(.+)") .. "$")
	return name ~= nil and W.Key(name) == W.Key(to)
end

-- How it stands, in words
function NS.scoutStatus()
	local to = other()
	if not to then return "off." end
	if driving() then
		if NS.scouted then return to .. L[" is telling this character which drivers it hears"] .. (windowOpen == false and L[", but Wuber's window is closed there. Open it so it hears more."] or ".") end
		return to .. L[" isn't answering yet. Is it online, closed for riders, and set to this character?"]
	end
	return wantedAt and (L["telling "] .. to .. L[" which drivers it hears here."]) or (L["ready. "] .. to .. L[" hasn't asked yet: it does within a minute while it's open for riders."])
end
function NS.scoutSet(name)
	name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local mine = tostring((W.Full and W.Me and W.Full(W.Me())) or L["this one's name"])
	if name == "" then
		NS.say(L["Scout: "] .. NS.scoutStatus())
		if not other() then NS.say(L["/wuhud scout Name Surname, on both your driver and the character that listens for it. Keep that one logged in, not driving, with Wuber's window open. /wuhud scout off stops it."]) end
		return
	end
	if name:lower() == "off" then
		WuberHudDB.scout, wantedAt, sent = nil, nil, {}
		forget()
		return NS.say(L["Scout off on this character."])
	end
	local k = W.Key(name)
	if not k or not name:find("%S+[%s%-]+%S+") or name:find("[~;|%c]") then return NS.say(L["That needs the full name, first name and surname."]) end
	if k == W.myKey then return NS.say(L["That's this character. Use the name of your other one."]) end
	WuberHudDB.scout, wantedAt, sent, noticed, awayTill = name, nil, {}, false, -1000
	forget()
	NS.say(L["Scouting is set up with "] .. name .. L[". On that character, type: /wuhud scout "] .. mine)
	NS.say(L["Whichever of the two is driving gets the list. Keep the other one logged in, with Wuber's window open."])
	return true
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function(_, event, a, b, c, d)
	if event == "PLAYER_LOGIN" then
		if type(C_ChatInfo) == "table" and type(C_ChatInfo.RegisterAddonMessagePrefix) == "function" then pcall(C_ChatInfo.RegisterAddonMessagePrefix, K.PREFIX) end
		f:RegisterEvent("CHAT_MSG_ADDON")
		f:RegisterEvent("CHAT_MSG_SYSTEM")
		local add = (type(ChatFrameUtil) == "table" and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
		if type(add) == "function" then
			add("CHAT_MSG_SYSTEM", function(_, _, text)
				local ok, hide = pcall(notFound, text)
				return ok and hide or false
			end)
		end
		C_Timer.NewTicker(2, function() pcall(tick) end)
		return
	end
	if not other() then return end
	if event == "CHAT_MSG_SYSTEM" then
		local ok, gone = pcall(notFound, a)
		if ok and gone then awayTill, wantedAt = GetTime() + 60, nil end
		return
	end
	a, b, c, d = W.Plain(a), W.Plain(b), W.Plain(c), W.Plain(d)
	if a ~= K.PREFIX or c ~= "WHISPER" or type(b) ~= "string" or type(d) ~= "string" then return end
	if W.Key(d) == W.Key(other()) then pcall(heard, b) end -- (only my own other character)
end)
end)()

---------------------------------------------------------------------------
-- (2.44.0) Focus: everything but the tablet and Wuber's windows fades out, and back with the same button (the dock, /wuhud focus).
-- Nothing is moved, hidden or saved: the game's whole interface (UIParent) is made see-through, and Wuber's frames, the HUD's and the
-- few game windows a driver needs (KEEP: trades, questions, mail, bags, the game menu, tooltips) are told to ignore that. The world is
-- darkened behind it. It ends by itself in combat, when you die, on a ready check or a dungeon invite, and when the tablet closes; it
-- is never on after a login or /reload. Only ever turned on out of combat.
-- (2.44.1) The game's "Are you sure you want to accept this trade?" is its own locked window: no add-on may touch it, so it can't be told
-- to stay. While it's up the interface comes back, under a cover that darkens all but that question (PEEK), and goes again after it.
-- NS.castNow(): what I am casting, for the tablet's own cast bar: { name, from, to (GetTime), channel }, or nil.
---------------------------------------------------------------------------
;(function()
local KEEP = { "TradeFrame", "MailFrame", "OpenMailFrame", "MerchantFrame", "GossipFrame", "GameMenuFrame", "SettingsPanel", "AddonList",
	"GameTooltip", "ItemRefTooltip", "ReadyCheckFrame", "LFGDungeonReadyPopup", "ContainerFrameCombinedBags", "UIErrorsFrame",
	"DropDownList1", "DropDownList2", "BugSackFrame" }
for i = 1, 4 do KEEP[#KEEP + 1] = "StaticPopup" .. i end
for i = 1, 13 do KEEP[#KEEP + 1] = "ContainerFrame" .. i end
for i = 1, 10 do KEEP[#KEEP + 1] = "ChatFrame" .. i .. "EditBox" end -- (so what you type is seen)
local DARK, FADE, LOOK = 0.72, 0.3, 1 -- how dark the world gets, s the fade takes, s between two looks for new windows
local on, at, base, look = false, 0, 1, 0
local PEEK = 0.6
local peek, cover = false, nil
local shade
local kept = setmetatable({}, { __mode = "k" })
local function fighting() return type(InCombatLockdown) == "function" and InCombatLockdown() and true or false end

local function keep(f)
	if type(f) ~= "table" or kept[f] or type(f.SetIgnoreParentAlpha) ~= "function" then return end
	if f.IsForbidden and f:IsForbidden() then return end
	if f.IsIgnoringParentAlpha and f:IsIgnoringParentAlpha() then return end
	if pcall(f.SetIgnoreParentAlpha, f, true) then kept[f] = true end
end
local function ours(f) -- Wuber's and the HUD's by name; Wuber's toasts have none, and are known by their parts
	if f.IsForbidden and f:IsForbidden() then return false end
	local name = f.GetName and f:GetName()
	if type(name) == "string" then return name:find("^Wuber") ~= nil end
	return rawget(f, "card") ~= nil and rawget(f, "medal") ~= nil
end
local function keepAll()
	for _, name in ipairs(KEEP) do keep(rawget(_G, name)) end
	for _, f in ipairs({ UIParent:GetChildren() }) do
		local ok, is = pcall(ours, f)
		if ok and is then keep(f) end
	end
end
local function letGo()
	if fighting() then return end -- (they can stay as they are till the fight is over: with the interface back it makes no difference)
	for f in pairs(kept) do pcall(f.SetIgnoreParentAlpha, f, false) kept[f] = nil end
end

-- (2.45.0) Low graphics while in Focus (WuberHudDB.focusLow, off until you right-click the Focus button): the world is dark behind the
-- tablet anyway. LOW is what it sets, once the fade is done. Everything a preset may drag along (TOO) is noted as well, so hidden
-- values set by hand or by a graphics add-on come back too. Texture quality and anti-aliasing are left alone: they make the game stall.
-- (2.45.1, learnt from Potato Mode by Anita Lift, GPL-3.0) In a raid group the game uses a second set of the same settings (raidGraphics...),
-- so both are set; the new lighting and texture filtering go down too; particles stop at 1, as 0 isn't there on every PC; and the frame
-- rate is capped (CAPS), which is what frees the PC for your other windows. While Potato Mode has this window asleep, it's left to that. Your values (WuberHudDB.focusGfx) go back when Focus ends, at logout and /reload, and at the next login if
-- that didn't happen. WuberHudDB.gfxMine is the last set known to be yours, for after a crash.
local LOW = { graphicsViewDistance = 0, graphicsEnvironmentDetail = 0, graphicsGroundClutter = 0, graphicsShadowQuality = 0, graphicsLiquidDetail = 0,
	graphicsParticleDensity = 1, graphicsSSAO = 0, graphicsDepthEffects = 0, graphicsComputeEffects = 0, graphicsSpellDensity = 0, graphicsLightMode = 0 }
for name, v in pairs((function() local o = {} for k, v in pairs(LOW) do o["raidG" .. k:sub(2)] = v end return o end)()) do LOW[name] = v end
LOW.RenderScale, LOW.textureFilteringMode = 0.5, 0
local CAPS = { { "useMaxFPS", "maxFPS", 30 }, { "useMaxFPSBk", "maxFPSBk", 20 } } -- the switch, its number, and the most in Focus
local TOO = { "graphicsQuality", "farclip", "horizonStart", "horizonClip", "lodObjectCullSize", "lodObjectCullDist", "lodObjectMinSize", "lodObjectFadeScale",
	"terrainLodDist", "TerrainLodDiv", "wmoLodDist", "doodadLodScale", "doodadLodDist", "entityLodDist", "groundEffectDensity", "groundEffectDist", "groundEffectFade",
	"waterDetail", "rippleDetail", "reflectionMode", "refraction", "shadowMode", "shadowTextureSize", "shadowSoft", "shadowCull", "shadowInstancing", "shadowBlendCascades",
	"shadowNumCascades", "shadowRt", "SSAO", "SSAOBlur", "DepthBasedOpacity", "sunShafts", "particleDensity", "particleMTDensity", "weatherDensity", "volumeFog", "volumeFogLevel" }
local lowered = false
local function getVar(name)
	local fn = type(C_CVar) == "table" and C_CVar.GetCVar or GetCVar
	local ok, v = pcall(fn, name)
	return ok and v ~= nil and W.Plain(v) ~= nil and tostring(v) or nil
end
local function setVar(name, v) pcall(type(C_CVar) == "table" and C_CVar.SetCVar or SetCVar, name, tostring(v)) end
local function same(a, b)
	local x, y = tonumber(a), tonumber(b)
	if x and y then return math.abs(x - y) < 0.001 end
	return a == b
end
local function putBack(mine) -- presets first (they drag the rest along), then whatever still differs. True when all of it took.
	if mine.graphicsQuality and not same(getVar("graphicsQuality"), mine.graphicsQuality) then setVar("graphicsQuality", mine.graphicsQuality) end
	for name in pairs(LOW) do if mine[name] and not same(getVar(name), mine[name]) then setVar(name, mine[name]) end end
	for _, name in ipairs(TOO) do if name ~= "graphicsQuality" and mine[name] and not same(getVar(name), mine[name]) then setVar(name, mine[name]) end end
	for _, c in ipairs(CAPS) do for i = 2, 1, -1 do if mine[c[i]] and not same(getVar(c[i]), mine[c[i]]) then setVar(c[i], mine[c[i]]) end end end
	for name in pairs(LOW) do if mine[name] and not same(getVar(name), mine[name]) then return false end end
	for _, c in ipairs(CAPS) do for i = 1, 2 do if mine[c[i]] and not same(getVar(c[i]), mine[c[i]]) then return false end end end
	return true
end
local function restore()
	local mine = type(WuberHudDB) == "table" and WuberHudDB.focusGfx
	lowered = false
	if type(mine) ~= "table" then return end
	if putBack(mine) then WuberHudDB.focusGfx = nil end -- (else once more when the fight is over, or at the next login)
end
local told = false
local function lower()
	if lowered or not WuberHudDB.focusLow or fighting() then return end
	local potato = rawget(_G, "PotatoModeCharDB")
	if type(potato) == "table" and potato.potato == true then return end
	if type(WuberHudDB.focusGfx) == "table" then restore() end
	if WuberHudDB.focusGfx then return end -- (never note low values as yours)
	local mine, n, no = {}, 0, 0
	for name in pairs(LOW) do mine[name] = getVar(name) end
	for _, name in ipairs(TOO) do mine[name] = getVar(name) end
	for _, c in ipairs(CAPS) do for i = 1, 2 do mine[c[i]] = getVar(c[i]) end end
	WuberHudDB.focusGfx, WuberHudDB.gfxMine, lowered = mine, mine, true
	for name, v in pairs(LOW) do
		local now = tonumber(mine[name] or "")
		if now and now > v then
			setVar(name, v)
			if same(getVar(name), v) then n = n + 1 else no = no + 1 end
		end
	end
	for _, c in ipairs(CAPS) do
		local use, most = tonumber(mine[c[1]] or ""), tonumber(mine[c[2]] or "")
		if use and most and (use == 0 or most > c[3]) then setVar(c[2], c[3]) setVar(c[1], 1) end
	end
	if not told then -- (once a session)
		told = true
		NS.say((L["Low graphics: %d settings turned down%s, and at most %d frames a second here (%d while you're in another window). All back when Focus ends."]):format(n,
			no > 0 and (L[" (the game refused "] .. no .. ")") or "", CAPS[1][3], CAPS[2][3]))
	end
end
local function afterCrash() -- at login: still as low as Focus makes it, and that isn't how you had it
	local mine = WuberHudDB.gfxMine
	if type(mine) ~= "table" or not mine.RenderScale or same(mine.RenderScale, LOW.RenderScale) then return end
	for name, v in pairs(LOW) do
		local now = tonumber(getVar(name) or "")
		if now and now > v + 0.001 then return end
	end
	if putBack(mine) then NS.say(L["Your graphics settings were still low from Focus, so they've been put back."]) end
end
function NS.focusLow() return type(WuberHudDB) == "table" and WuberHudDB.focusLow == true end
function NS.focusLowSet(want)
	if want == nil then want = not NS.focusLow() end
	WuberHudDB.focusLow = want or nil
	if on and at >= 1 then if want then lower() else restore() end end
	NS.say(want and L["Low graphics in Focus: on. Your own settings come back when Focus ends."] or L["Low graphics in Focus: off."])
end

local function paint()
	UIParent:SetAlpha(peek and base or base * (1 - at))
	shade:SetAlpha(DARK * at)
	cover:SetShown(peek)
end
local function finish()
	at, peek = 0, false
	paint()
	shade:Hide()
	letGo()
end
local function build()
	shade = CreateFrame("Frame", "WuberHudShade", UIParent)
	shade:SetAllPoints(UIParent)
	shade:SetFrameStrata("BACKGROUND")
	shade:SetFrameLevel(0)
	shade:EnableMouse(false)
	shade:SetIgnoreParentAlpha(true)
	local t = shade:CreateTexture(nil, "BACKGROUND")
	t:SetAllPoints()
	t:SetColorTexture(0.01, 0.008, 0.02, 1)
	shade:Hide()
	cover = CreateFrame("Frame", "WuberHudCover", UIParent)
	cover:SetAllPoints(UIParent)
	cover:SetFrameStrata("HIGH")
	cover:SetFrameLevel(500)
	cover:EnableMouse(false)
	local ct = cover:CreateTexture(nil, "BACKGROUND")
	ct:SetAllPoints()
	ct:SetColorTexture(0.01, 0.008, 0.02, PEEK)
	cover:Hide()
	shade:SetScript("OnUpdate", function(_, dt)
		if on then
			look = look - dt
			if look <= 0 then look = LOOK keepAll() end
			at = math.min(1, at + dt / FADE)
			paint()
			if at >= 1 and not lowered then lower() end
		else
			at = at - dt / FADE
			if at <= 0 then finish() else paint() end
		end
	end)
end

function NS.focusOn() return on end
-- want: true, false, or nil for the other one. why: said in chat when it ends by itself.
function NS.focus(want, why)
	if want == nil then want = not on end
	if want == on then return end
	if want then
		if fighting() then return NS.say(L["Focus can't start in combat."]) end
		if not (NS.tabletOn and NS.tabletOn() and hud and hud:IsShown()) then return NS.say(L["Focus needs the tablet: open it first with /wuhud tablet."]) end
		if not shade then build() end
		if not shade:IsShown() then base = UIParent:GetAlpha() or 1 end -- (not while it's still fading back)
		on, look = true, LOOK
		keepAll()
		shade:Show()
		paint()
	else
		on, peek = false, false
		restore()
		if why then finish() NS.say(L["Focus is off: "] .. why .. ".") end -- (by itself: at once, without the fade)
	end
end
local WHY = { PLAYER_REGEN_DISABLED = L["you're in combat"], PLAYER_DEAD = L["you died"], READY_CHECK = L["there's a ready check"], LFG_PROPOSAL_SHOW = L["your dungeon group is ready"] }
local ev = CreateFrame("Frame")
for e in pairs(WHY) do pcall(ev.RegisterEvent, ev, e) end
ev:RegisterEvent("PLAYER_REGEN_ENABLED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("PLAYER_LOGOUT")
ev:SetScript("OnEvent", function(_, e)
	if WHY[e] then
		if on then NS.focus(false, WHY[e]) end
	elseif e == "PLAYER_LOGOUT" then
		if type(WuberHudDB) == "table" and WuberHudDB.focusGfx then restore() lowered = true end -- (and not lowered again on the way out)
	elseif e == "PLAYER_LOGIN" then
		C_Timer.After(2, function()
			if WuberHudDB.focusGfx then restore() else afterCrash() end
		end)
	elseif not on then
		if WuberHudDB.focusGfx then restore() end
		if shade and not shade:IsShown() then letGo() end
	end
end)

-- The game's question: up from its event, or (should this version not tell) when my accept of a trade with gold in it doesn't take
local function ask(up)
	up = up and on and true or false
	if peek == up then return end
	peek = up
	if shade then paint() end
end
local trading, agreed = false, false
local tev = CreateFrame("Frame")
for _, e in ipairs({ "SECURE_TRANSFER_CONFIRM_TRADE_ACCEPT", "SECURE_TRANSFER_CONFIRM_SEND_MAIL", "SECURE_TRANSFER_CANCEL", "TRADE_SHOW", "TRADE_CLOSED",
	"TRADE_REQUEST_CANCEL", "TRADE_ACCEPT_UPDATE", "MAIL_SEND_SUCCESS", "MAIL_FAILED", "MAIL_CLOSED" }) do pcall(tev.RegisterEvent, tev, e) end
tev:SetScript("OnEvent", function(_, e, mine)
	if e == "SECURE_TRANSFER_CONFIRM_TRADE_ACCEPT" or e == "SECURE_TRANSFER_CONFIRM_SEND_MAIL" then return ask(true) end
	if e == "TRADE_SHOW" then trading, agreed = true, false return end
	if e == "TRADE_ACCEPT_UPDATE" then
		agreed = W.Num(mine) == 1
		if agreed then ask(false) end
		return
	end
	if e == "TRADE_CLOSED" or e == "TRADE_REQUEST_CANCEL" then trading, agreed = false, false end
	ask(false)
end)
if type(AcceptTrade) == "function" then
	hooksecurefunc("AcceptTrade", function()
		C_Timer.After(0.25, function()
			local gold = type(GetTargetTradeMoney) == "function" and W.Num(GetTargetTradeMoney()) or 0
			if trading and not agreed and gold > 0 then ask(true) end
		end)
	end)
end

local function cast(fn, channel)
	if type(fn) ~= "function" then return nil end
	local ok, name, _, _, from, to = pcall(fn, "player")
	if not ok then return nil end
	name, from, to = W.Str(name), W.Num(from), W.Num(to) -- (nil when the game keeps them secret)
	if not name or not from or not to then return nil end
	return { name = name, from = from / 1000, to = to / 1000, channel = channel }
end
function NS.castNow() return cast(UnitCastingInfo, false) or cast(UnitChannelInfo, true) end
local broke = -100
local cev = CreateFrame("Frame")
for _, e in ipairs({ "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED" }) do pcall(cev.RegisterUnitEvent or cev.RegisterEvent, cev, e, "player") end
cev:SetScript("OnEvent", function() broke = GetTime() end)
function NS.castBroke() return GetTime() - broke < 0.4 end
-- (2.44.1) Whether a summon went out is Wuber's to say (it counts the clicks and the Soul Shard, up to a second after the portal closes):
-- NS.summonSaid = { ok, at, name }, the last it said.
W.Listen("DRIVE_RITUAL", function(name, phase)
	if phase == "s" or phase == "f" then NS.summonSaid = { ok = phase == "s", at = GetTime(), name = name } end
end)
end)()

---------------------------------------------------------------------------
-- (2.13.0) The tablet: the HUD's main window, like a car's centre screen beside Wuber's phone. One device round it all:
--   a status bar on top, the HUD on the left, and on the right one app at a time (Map, Log or Chats) chosen in the dock below.
--   WuberHudDB.tablet = true; WuberHudDB.tabletApp: "map", "log" or "chat". It moves and sizes with the HUD (drag it anywhere,
--   the corner grip, /wuhud size). The small look and the side-by-side panels stay as they were; Compact goes back to them.
-- (2.14.0) It looks like a tablet: a bezel with a camera, the screen inside it, a status bar (the time, notifications that
--   come and go by themselves, the GLOW UP flame, Soul Shards as the battery, settings) and an app dock with a home bar.
--   Notifications are only pictures: nothing to click, each gone 25 s after its last news.
-- (2.15.0) Our own art (Media/tb_*.tga, none of Wuber's): a rounded device with a soft shadow, a splash screen when it opens,
--   and a dock that lights up under the mouse. New art files need the game restarted once, not just a /reload.
---------------------------------------------------------------------------
;(function()
local BZ, SB, DOCK = 14, 26, 52                 -- the bezel, the status bar and the dock
local M, TOP, BOT, GAPX, PANE_W = BZ + 10, BZ + SB + 6, 8 + DOCK + BZ, 10, 420
local NOTE_FOR, NOTE_MAX, SHARD = 25, 6, 6265   -- s a notification stays; how many at once; the Soul Shard's item id
local APPS = { { "map", L["Map"], "ms_pin" }, { "log", L["Log"], "note" }, { "chat", L["Chats"], "chat" }, { "traffic", L["Traffic"], "traffic" }, { "stats", L["Stats"], "stats" }, { "whatif", L["What if"], "coin" }, { "gifts", L["Style"], "gift" } }
local TIERS = { { L["Lit"], { 1, 0.78, 0.35 } }, { L["Glowing"], { 1, 0.6, 0.2 } }, { L["Blazing"], { 1, 0.38, 0.18 } } }
local NOVA = { 1, 0.5, 0.95 }
local ACCENT, MUTED = { 0.72, 0.58, 1 }, { 0.55, 0.53, 0.63 }
local bezel, layingOut = nil, false
local orig = {} -- the toggles as they are outside the tablet
local notes = {} -- the status bar's notifications, oldest first: { kind, icon, colour, n, at, till }

function NS.bezelFrame() return bezel end
function NS.tabletOn() return WuberHudDB.tablet == true and NS.look() == "dash" and hud ~= nil end

local function frames()
	return { map = NS.radarFrame and NS.radarFrame(), log = NS.logFrame and NS.logFrame(), chat = NS.chatFrame and NS.chatFrame(),
		traffic = NS.trafficFrame and NS.trafficFrame(), stats = NS.statsFrame and NS.statsFrame(), whatif = NS.whatifFrame and NS.whatifFrame(), gifts = NS.giftsFrame and NS.giftsFrame() }
end

local MEDIA = "Interface\\AddOns\\WuberHud\\Media\\"
-- One of our pictures (white, tinted).
local function glyph(parent, file, size, colour, layer, sub)
	local t = parent:CreateTexture(nil, layer or "OVERLAY", nil, sub or 0)
	t:SetTexture(MEDIA .. file)
	t:SetSize(size, size)
	local c = colour or { 1, 1, 1 }
	t:SetVertexColor(c[1], c[2], c[3], c[4] or 1)
	return t
end
-- A rounded shape of any size from one square picture cut in nine. px: the corner's size; inset: inside the frame (minus: out).
local NINE = {
	{ "TOPLEFT", 0, .495, 0, .495 }, { "TOP", .495, .505, 0, .495 }, { "TOPRIGHT", .505, 1, 0, .495 },
	{ "LEFT", 0, .495, .495, .505 }, { "CENTER", .495, .505, .495, .505 }, { "RIGHT", .505, 1, .495, .505 },
	{ "BOTTOMLEFT", 0, .495, .505, 1 }, { "BOTTOM", .495, .505, .505, 1 }, { "BOTTOMRIGHT", .505, 1, .505, 1 },
}
local function nine(f, file, px, layer, sub, colour, inset)
	local o, p = inset or 0, {}
	for _, n in ipairs(NINE) do
		local t = f:CreateTexture(nil, layer or "BACKGROUND", nil, sub or 0)
		t:SetTexture(MEDIA .. file)
		t:SetTexCoord(n[2], n[3], n[4], n[5])
		p[n[1]] = t
	end
	p.TOPLEFT:SetPoint("TOPLEFT", o, -o)
	p.TOPRIGHT:SetPoint("TOPRIGHT", -o, -o)
	p.BOTTOMLEFT:SetPoint("BOTTOMLEFT", o, o)
	p.BOTTOMRIGHT:SetPoint("BOTTOMRIGHT", -o, o)
	for _, k in ipairs({ "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT" }) do p[k]:SetSize(px, px) end
	p.TOP:SetPoint("TOPLEFT", p.TOPLEFT, "TOPRIGHT")
	p.TOP:SetPoint("BOTTOMRIGHT", p.TOPRIGHT, "BOTTOMLEFT")
	p.BOTTOM:SetPoint("TOPLEFT", p.BOTTOMLEFT, "TOPRIGHT")
	p.BOTTOM:SetPoint("BOTTOMRIGHT", p.BOTTOMRIGHT, "BOTTOMLEFT")
	p.LEFT:SetPoint("TOPLEFT", p.TOPLEFT, "BOTTOMLEFT")
	p.LEFT:SetPoint("BOTTOMRIGHT", p.BOTTOMLEFT, "TOPRIGHT")
	p.RIGHT:SetPoint("TOPLEFT", p.TOPRIGHT, "BOTTOMLEFT")
	p.RIGHT:SetPoint("BOTTOMRIGHT", p.BOTTOMRIGHT, "TOPRIGHT")
	p.CENTER:SetPoint("TOPLEFT", p.TOPLEFT, "BOTTOMRIGHT")
	p.CENTER:SetPoint("BOTTOMRIGHT", p.BOTTOMRIGHT, "TOPLEFT")
	local obj = { parts = p }
	function obj.SetColor(_, c, a)
		for _, t in pairs(p) do t:SetVertexColor(c[1], c[2], c[3], a or c[4] or 1) end
	end
	function obj.SetAlpha(_, a) for _, t in pairs(p) do t:SetAlpha(a) end end
	obj:SetColor(colour or { 1, 1, 1 })
	return obj
end
NS.nine = nine
local function mix(a, b, k) return { a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k } end
local function words(parent, size, justify, weight)
	local fs = T and T.Text(parent, size, "white", justify, weight or "bold") or NS.text(parent, justify)
	fs:SetWordWrap(false)
	return fs
end

---------------------------------------------------------------------------
-- Notifications: NS.notify(kind) puts (or renews) one picture in the status bar.
---------------------------------------------------------------------------
local KINDS = {
	chat = { "tb_chat", { 0.55, 0.75, 1 } },          -- a new message (not a thank-you)
	friend = { "tb_chat", { 1, 0.72, 0.25 } },        -- a message that mentions someone else
	star = { "tb_star", { 1, 0.82, 0.3 } },           -- a rider rated you 4 or 5 stars
	tip = { "tb_coin", { 1, 0.82, 0.3 } },            -- a tip
	baller = { "tb_crown", { 1, 0.82, 0.3 } },        -- a rider went BALLER
	trophy = { "tb_trophy", { 1, 0.82, 0.3 } },       -- a milestone
	alert = { "tb_alert", { 1, 0.35, 0.3 } },         -- something needs you (a warning of Wuber's, the trade check)
}
function NS.notify(kind)
	local k = KINDS[kind]
	if not k then return end
	local t = GetTime()
	for i, n in ipairs(notes) do
		if n.kind == kind then
			n.n, n.till = n.n + 1, t + NOTE_FOR
			table.remove(notes, i)
			notes[#notes + 1] = n -- (the newest last, beside the others)
			return
		end
	end
	notes[#notes + 1] = { kind = kind, icon = k[1], colour = k[2], n = 1, at = t, till = t + NOTE_FOR }
	while #notes > NOTE_MAX do table.remove(notes, 1) end
end

W.Listen("RATING", function(_, _, stars) if (tonumber(stars) or 0) >= 4 then NS.notify("star") end end)
W.Listen("DRIVE_PAID", function(_, copper, tip, _, mine) if NS.ours(mine) and (tonumber(tip) or 0) > 0 then NS.notify("tip") end end)
W.Listen("DRIVE_BALLER", function() NS.notify("baller") end)
W.Listen("MILESTONE", function() NS.notify("trophy") end)
W.Listen("DRIVE_ALERT", function(_, kind) if kind ~= "info" then NS.notify("alert") end end)
W.Listen("DRIVE_DANGER", function() NS.notify("alert") end)

local function drawNotes()
	local t, tray = GetTime(), bezel.tray
	for i = #notes, 1, -1 do if t >= notes[i].till then table.remove(notes, i) end end
	for i = 1, NOTE_MAX do
		local slot, n = tray[i], notes[i]
		slot:SetShown(n ~= nil)
		if n then
			if slot.icon ~= n.icon then
				slot.icon = n.icon
				slot.tex:SetTexture(MEDIA .. n.icon)
			end
			slot.tex:SetVertexColor(n.colour[1], n.colour[2], n.colour[3], 1)
			slot.count:SetText(n.n > 1 and tostring(n.n) or "")
			local a = math.min(1, (t - n.at) / 0.3, (n.till - t) / 2) -- (in quickly, out over its last 2 s)
			slot:SetAlpha(math.max(0, a))
			local pop = math.min(1, (t - n.at) / 0.25) -- (pops in: from small to a little big to its size)
			slot.tex:SetSize(14 * (0.6 + 0.55 * pop - 0.15 * math.max(0, pop * 4 - 3)), 14 * (0.6 + 0.55 * pop - 0.15 * math.max(0, pop * 4 - 3)))
		end
	end
end

---------------------------------------------------------------------------
-- The status bar's right side, and the dock
---------------------------------------------------------------------------
local function paint()
	if not bezel then return end
	bezel.clock:SetText(date("%H:%M"))
	-- GLOW UP: the flame in its tier's colour, SUPERNOVA with its minutes
	local glow = type(W.Drive) == "table" and NS.call("GlowInfo", W.Drive.GlowInfo) or nil
	local tier = type(glow) == "table" and tonumber(glow.tier) or 0
	local fl = bezel.flame
	fl:SetShown(tier > 0)
	bezel.flameText:SetShown(tier > 0)
	if tier > 0 then
		local word, c = nil, NOVA
		if TIERS[tier] then word, c = TIERS[tier][1], TIERS[tier][2]
		else word = L["Supernova "] .. math.ceil((tonumber(glow.left) or 0) / 60) .. "m" end
		fl:SetVertexColor(c[1], c[2], c[3], 1)
		bezel.flameText:SetText(word)
		bezel.flameText:SetTextColor(c[1], c[2], c[3])
	end
	-- the battery: the Soul Shards of everybody in the crew who can summon
	local shards = NS.crewShards()
	if not shards then
		local count = (type(C_Item) == "table" and C_Item.GetItemCount) or GetItemCount
		shards = type(count) == "function" and tonumber((select(2, pcall(count, SHARD)))) or 0
	end
	local bc = shards >= 10 and NS.colours.g or shards >= 4 and NS.colours.a or NS.colours.r
	local frac = math.max(0.08, math.min(1, shards / 28))
	bezel.batFill:SetVertexColor(bc[1], bc[2], bc[3], 1)
	bezel.batFill:SetTexCoord(0, (9 + 40 * frac) / 64, 0, 1)
	bezel.batFill:SetWidth(20 * (9 + 40 * frac) / 64)
	bezel.shards:SetText(tostring(shards))
	-- the dock: the app that's on, and the unread chats on the Chats icon
	local n, marked = 0, false
	if NS.chatUnread then n, marked = NS.chatUnread() end
	local app = WuberHudDB.tabletApp or "map"
	for _, b in ipairs(bezel.apps) do
		b.isOn = b.id == app
		if b.badge then
			b.badge:SetShown(n > 0)
			b.badgeText:SetText(n > 9 and "9+" or tostring(n))
			local bcol = marked and NS.colours.a or NS.colours.r
			b.badgeDot:SetVertexColor(bcol[1], bcol[2], bcol[3], 1)
		end
	end
	drawNotes()
end

-- (2.16.0) Seamless: inside the tablet the HUD and the apps lose their own frames (edge, fill, the map's coloured border) and
-- the buttons the dock already has (the HUD's Map, Log and Small; the apps' x), so they sit on the screen itself; Chats
-- stretches to fill its side. Out of the tablet they get it all back.
local function skin(f, plain)
	if not f or f.tabletPlain == plain then return end
	if not plain and f.tabletPlain == nil then f.tabletPlain = false return end -- (never in the tablet yet: left as it is)
	f.tabletPlain = plain
	for _, r in ipairs({ f:GetRegions() }) do
		if r.GetObjectType and r:GetObjectType() == "Texture" then
			local layer, sub = r:GetDrawLayer()
			if layer == "BACKGROUND" and (f.edges or sub == -8 or sub == -7) then r:SetShown(not plain) end
		end
	end
	if f.edges then for _, e in ipairs(f.edges) do e:SetShown(not plain) end end
	if f.close then f.close:SetShown(not plain) end
end
local function skinAll(plain)
	local f, dash = frames(), NS.looks and NS.looks.dash
	skin(f.map, plain)
	skin(f.log, plain)
	skin(f.chat, plain)
	skin(dash, plain)
	if dash then
		for _, k in ipairs({ "log", "radarBtn", "view" }) do if dash[k] then dash[k]:SetShown(not plain) end end
	end
	if f.chat and f.chat.baseW and not plain then f.chat:SetSize(f.chat.baseW, f.chat.baseH) end
	if f.traffic and not plain then f.traffic:Hide() end -- (Traffic and Stats are the tablet's only)
	if f.stats and not plain then f.stats:Hide() end
	if f.whatif and not plain then f.whatif:Hide() end
	if f.gifts and not plain then f.gifts:Hide() end
end

-- Puts everything in its place: the app on the right of the HUD, the tablet round both.
function NS.tabletLayout()
	if layingOut or not bezel then return end
	layingOut = true
	local on = NS.tabletOn() and hud:IsShown()
	bezel:SetShown(on)
	skinAll(on)
	if on then
		local app = WuberHudDB.tabletApp or "map"
		local f, tallest = frames(), 0
		for id, p in pairs(f) do
			if p then
				p:SetShown(id == app)
				if id == app then
					p:ClearAllPoints()
					p:SetPoint("TOPLEFT", hud, "TOPRIGHT", GAPX, 0)
					tallest = ((id == "chat" or id == "traffic" or id == "stats" or id == "whatif" or id == "gifts") and p.baseH) or p:GetHeight() or 0
				end
			end
		end
		local w, h = hud:GetWidth() or 280, math.max(hud:GetHeight() or 200, tallest)
		if app == "chat" and f.chat then f.chat:SetSize(PANE_W, h) end -- (Chats fills its side)
		if app == "traffic" and f.traffic then f.traffic:SetSize(PANE_W, h) end
		if app == "stats" and f.stats then f.stats:SetSize(PANE_W, h) end
		if app == "whatif" and f.whatif then f.whatif:SetSize(PANE_W, h) end
		if app == "gifts" and f.gifts then f.gifts:SetSize(PANE_W, h) end
		bezel.divider:ClearAllPoints()
		bezel.divider:SetPoint("TOP", hud, "TOPRIGHT", GAPX / 2, -6)
		bezel.divider:SetHeight(math.max(1, h - 12))
		bezel:SetScale(hud:GetScale())
		bezel:ClearAllPoints()
		bezel:SetPoint("TOPLEFT", hud, "TOPLEFT", -M, TOP)
		bezel:SetSize(M + w + GAPX + PANE_W + M, TOP + h + BOT)
		hud:SetClampRectInsets(-M, -(GAPX + PANE_W + M), TOP, -(BOT + math.max(0, tallest - (hud:GetHeight() or 0))))
		paint()
	else
		hud:SetClampRectInsets(0, 0, 0, 0)
	end
	layingOut = false
end

local function show(app)
	WuberHudDB.tabletApp = app
	local f = frames()
	if app == "map" and not f.map and orig.radar then
		local keep = WuberHudDB.radar
		orig.radar(true) -- (builds the map the first time)
		WuberHudDB.radar = keep
	end
	if app == "chat" and NS.chatSeen then NS.chatSeen() end
	NS.tabletLayout()
	if app == "map" and NS.radarDraw then NS.radarDraw(model) end
	if NS.chatDraw then NS.chatDraw() end
end
NS.tabletShow = show

-- (2.16.0) The action light: what Wuber's big button wants from me, read off the button (never pressed). Red and pulsing when
-- a click is mine (summon, accept the trade, thank...), amber while Wuber or the crew is busy, dim when all is clear.
local function actionNow()
	local check = NS.tradeAlert and NS.tradeAlert()
	if check then return "alert", check end
	local bt = type(W.Drive) == "table" and W.Drive.button
	local plan = type(bt) == "table" and bt.plan
	if type(plan) ~= "table" then return "idle" end
	local kind = type(plan.color) == "string" and plan.color or "idle"
	local title = type(plan.title) == "string" and plan.title or ""
	if title == "" or kind == "off" then return "idle" end
	if kind == "go" or kind == "alert" then return "go", title end
	local reach = NS.reachNow and NS.reachNow()
	if reach then return reach.level == "bad" and "reach" or "reachwarn", reach.line end
	if kind == "wait" then return "wait", title end
	return "idle"
end
local function drawAction(clock)
	local a = bezel and bezel.action
	if not a then return end
	local ok, kind, title = pcall(actionNow)
	if not ok then kind = "idle" end
	local tap = (kind == "idle" or kind == "wait") and NS.tapSay and NS.tapSay() -- (2.58.0: nothing else to click, and mana to make)
	if tap then kind, title = "tap", tap end
	a.kind = kind
	local C = NS.colours
	if kind == "go" or kind == "alert" then
		local beat = 0.5 + 0.5 * math.sin(clock * 6)
		a.led:SetVertexColor(1, 0.25 + 0.15 * beat, 0.2, 1)
		a.glow:SetVertexColor(1, 0.2, 0.15, 0.35 + 0.45 * beat)
		a.head:SetText(kind == "alert" and L["CHECK BEFORE YOU CLICK"] or L["YOUR TURN"])
		a.head:SetTextColor(1, 0.4, 0.35)
		a.what:SetText(title or "")
		a.what:SetTextColor(1, 1, 1)
		a.pill:SetColor({ 1, 0.25, 0.2 }, 0.1 + 0.08 * beat)
	elseif kind == "reach" or kind == "reachwarn" then -- (2.25.0: riders may not see you; steady, not beating: nothing to click)
		local col = kind == "reach" and { 1, 0.42, 0.3 } or { 1, 0.75, 0.25 }
		a.led:SetVertexColor(col[1], col[2], col[3], 1)
		a.glow:SetVertexColor(col[1], col[2], col[3], 0.35)
		a.head:SetText(kind == "reach" and L["RIDERS MAY NOT SEE YOU"] or L["CHECK WUBER"])
		a.head:SetTextColor(col[1], col[2], col[3])
		a.what:SetText(title or "")
		a.what:SetTextColor(1, 1, 1)
		a.pill:SetColor(col, 0.08)
	elseif kind == "tap" then
		a.led:SetVertexColor(0.45, 0.65, 1, 1)
		a.glow:SetVertexColor(0.35, 0.55, 1, 0.3 + 0.2 * math.sin(clock * 4))
		a.head:SetText(L["LOW ON MANA"])
		a.head:SetTextColor(0.5, 0.7, 1)
		a.what:SetText(title)
		a.what:SetTextColor(1, 1, 1)
		a.pill:SetColor({ 0.35, 0.55, 1 }, 0.1)
	elseif kind == "wait" then
		a.led:SetVertexColor(C.a[1], C.a[2], C.a[3], 1)
		a.glow:SetVertexColor(C.a[1], C.a[2], C.a[3], 0.25)
		a.head:SetText(L["WORKING"])
		a.head:SetTextColor(C.a[1], C.a[2], C.a[3])
		a.what:SetText(title or "")
		a.what:SetTextColor(0.8, 0.78, 0.86)
		a.pill:SetColor({ 1, 1, 1 }, 0.04)
	else
		a.led:SetVertexColor(0.3, 0.29, 0.36, 1)
		a.glow:SetVertexColor(0, 0, 0, 0)
		a.head:SetText(L["ALL CLEAR"])
		a.head:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
		a.what:SetText(L["Nothing for you to do"])
		a.what:SetTextColor(0.42, 0.4, 0.5)
		a.pill:SetColor({ 1, 1, 1 }, 0.03)
	end
end

-- (2.44.0) The tablet's cast bar, on every app: a line along the top of the dock, and a small bar with the seconds in the action light.
-- Gold fills for a cast, violet runs down for a channel (one of over a minute only glows), then a green flash, or a red one if it broke.
-- (2.44.1) After a summon it waits for Wuber's word (NS.summonSaid) before it turns green or red, and a summon that failed makes the whole
-- tablet flash red twice and says so in the action light. A channel cut short just goes: nothing tells whether it did its work.
local castWas, castEnd, castGood = nil, -100, nil -- castGood: true, false, or nil (can't tell)
local waitTill, SAY_WAIT, FAIL_FOR, FAIL_SAY = nil, 2.5, 1.2, 5
local CAST, CHANNEL, FLASH_FOR = { 1, 0.78, 0.25 }, { 0.72, 0.5, 1 }, 0.6
local function drawCast(clock)
	local a, t = bezel and bezel.action, GetTime()
	if not a or not bezel.castLine then return end
	local c = NS.castNow()
	local said = NS.summonSaid
	if c then
		c.ritual = type(W.Drive) == "table" and W.Drive.cast ~= nil or castWas ~= nil and castWas.ritual and castWas.name == c.name
		castWas, castEnd, waitTill = c, -100, nil
	elseif castWas then
		local was = castWas
		castWas = nil
		if NS.castBroke() then castEnd, castGood = t, false
		elseif was.ritual then waitTill = t + SAY_WAIT
		elseif was.channel and t < was.to - 0.3 then castEnd = -100
		else castEnd, castGood = t, true end
	end
	if waitTill then
		if said and said.at > waitTill - SAY_WAIT - 0.5 then
			waitTill, castEnd, castGood = nil, t, said.ok
		elseif t > waitTill then waitTill = nil end
	end
	-- the whole tablet, for a summon that failed
	local ago = said and not said.ok and t - said.at or 100
	bezel.fail:SetShown(ago < FAIL_FOR)
	if ago < FAIL_FOR then bezel.fail:SetAlpha(0.5 * math.abs(math.sin(ago / FAIL_FOR * 2 * math.pi))) end
	if ago < FAIL_SAY then
		a.head:SetText(L["SUMMON FAILED"])
		a.head:SetTextColor(1, 0.4, 0.35)
		if a.kind ~= "go" then
			a.what:SetText(tostring(said.name or ""):gsub("%-.*$", "") .. "")
			a.what:SetTextColor(1, 1, 1)
		end
	end
	local frac, col, alpha, left = nil, nil, 1, nil
	if c then
		local all = c.to - c.from
		left = math.max(0, c.to - t)
		col = c.channel and CHANNEL or CAST
		if all <= 0 or all > 60 then
			frac, left, alpha = 1, nil, 0.6 + 0.3 * math.sin(clock * 4)
		else
			frac = math.max(0, math.min(1, c.channel and left / all or (t - c.from) / all))
		end
		if a.kind == "idle" and ago >= FAIL_SAY then
			a.head:SetText(c.channel and L["CHANNELLING"] or L["CASTING"])
			a.head:SetTextColor(col[1], col[2], col[3])
			a.what:SetText(c.name)
			a.what:SetTextColor(0.8, 0.78, 0.86)
		end
	elseif waitTill then
		frac, col, alpha = 1, CHANNEL, 0.35 + 0.15 * math.sin(clock * 8)
	elseif t - castEnd < FLASH_FOR then
		frac, col, alpha = 1, castGood and { 0.36, 0.9, 0.45 } or { 1, 0.3, 0.25 }, 1 - (t - castEnd) / FLASH_FOR
	end
	for _, x in ipairs({ bezel.castLine, bezel.castEdge, a.castTrack, a.castBar }) do x:SetShown(frac ~= nil) end
	a.secs:SetText(left and (a.kind == "idle" or a.kind == "wait") and ("%.1f"):format(left) or "") -- (the longer heads need the room)
	if not frac then return end
	local wide = math.max(1, (bezel.screen:GetWidth() or 0) - 44)
	bezel.castLine:SetWidth(math.max(1, wide * frac))
	bezel.castLine:SetVertexColor(col[1], col[2], col[3], alpha)
	bezel.castEdge:SetVertexColor(col[1], col[2], col[3], c and 0.9 * alpha or 0)
	a.castBar:SetWidth(math.max(1, 140 * frac))
	a.castBar:SetVertexColor(col[1], col[2], col[3], alpha)
end

-- In or out of the tablet. Out: the panels come back as they were before.
function NS.setTablet(on)
	if on then
		if NS.look() ~= "dash" then WuberHudDB.look = "dash" end
		if not WuberHudDB.tablet then
			WuberHudDB.tabletWas = { console = WuberHudDB.console, radar = WuberHudDB.radar, chat = WuberHudDB.chatOpen }
		end
		WuberHudDB.tablet = true
		refresh()
		show(WuberHudDB.tabletApp or "map")
		if NS.tabletSplash then NS.tabletSplash() end
	else
		WuberHudDB.tablet = nil
		NS.focus(false)
		local w = type(WuberHudDB.tabletWas) == "table" and WuberHudDB.tabletWas or {}
		WuberHudDB.tabletWas = nil
		NS.tabletLayout()
		if orig.log then orig.log(w.console ~= false) end
		if orig.radar and (w.radar or NS.radarFrame and NS.radarFrame()) then orig.radar(w.radar == true) end
		if orig.chat then orig.chat(w.chat == true) end
		refresh()
		NS.placeLog(hud)
	end
	if NS.chatDraw then NS.chatDraw() end
end

local function tip(frame, title, text)
	frame:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(title)
		GameTooltip:AddLine(text, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- The splash: the logo and a bar on the screen for a moment when the tablet opens, then it fades into the apps.
local splash, splashAt = nil, nil
local SPLASH_FOR, SPLASH_FADE = 1.3, 0.45
local function splashFrame()
	local f = CreateFrame("Frame", "WuberHudSplash", UIParent)
	splash = f
	f:SetFrameStrata("HIGH")
	f:EnableMouse(false)
	nine(f, "tb_round", 20, "BACKGROUND", 0, { 0.045, 0.035, 0.08 })
	local glow = glyph(f, "tb_shadow", 220, { ACCENT[1], ACCENT[2], ACCENT[3], 0.22 }, "BORDER")
	glow:SetPoint("CENTER", 0, 20)
	f.logo = glyph(f, "tb_logo", 84, ACCENT, "ARTWORK")
	f.logo:SetPoint("CENTER", 0, 34)
	f.title = words(f, "title", "CENTER")
	f.title:SetPoint("TOP", f.logo, "BOTTOM", 0, -6)
	f.title:SetText(L["WUBER  HUD"])
	f.sub = words(f, "caption", "CENTER", "medium")
	f.sub:SetPoint("TOP", f.title, "BOTTOM", 0, -4)
	f.sub:SetText(L["Your shift, behind the scenes"])
	f.sub:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	f.track = f:CreateTexture(nil, "ARTWORK")
	f.track:SetSize(160, 3)
	f.track:SetPoint("TOP", f.sub, "BOTTOM", 0, -16)
	f.track:SetColorTexture(1, 1, 1, 0.1)
	f.bar = f:CreateTexture(nil, "OVERLAY")
	f.bar:SetHeight(3)
	f.bar:SetPoint("LEFT", f.track, "LEFT")
	f.bar:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 1)
	f:Hide()
end
local function playSplash()
	if not bezel then return end
	if not splash then splashFrame() end
	splash:SetScale(hud:GetScale())
	splash:ClearAllPoints()
	splash:SetPoint("TOPLEFT", bezel.screen, "TOPLEFT")
	splash:SetPoint("BOTTOMRIGHT", bezel.screen, "BOTTOMRIGHT")
	splashAt = GetTime()
	splash:SetAlpha(1)
	splash:Show()
end
local function stepSplash()
	if not splashAt or not splash then return end
	local t = GetTime() - splashAt
	local k = math.min(1, t / SPLASH_FOR)
	splash.bar:SetWidth(math.max(1, 160 * (1 - (1 - k) ^ 3)))
	splash.logo:SetAlpha(math.min(1, t / 0.35))
	local s = 84 * (0.9 + 0.1 * math.min(1, t / 0.5))
	splash.logo:SetSize(s, s)
	if t > SPLASH_FOR then
		local a = 1 - (t - SPLASH_FOR) / SPLASH_FADE
		if a <= 0 then splash:Hide() splashAt = nil else splash:SetAlpha(a) end
	end
end
NS.tabletSplash = playSplash

local function build()
	local b = CreateFrame("Frame", "WuberHudTablet", UIParent)
	bezel = b
	b:SetFrameStrata("LOW")
	b:EnableMouse(true)
	b:RegisterForDrag("LeftButton")
	b:SetScript("OnDragStart", function() if hud:IsMovable() then hud:StartMoving() end end)
	b:SetScript("OnDragStop", function()
		local stop = hud:GetScript("OnDragStop")
		if stop then stop(hud) else hud:StopMovingOrSizing() end
	end)

	-- the device: a soft shadow, a light rim, the graphite body, and the screen set into it with a faint edge
	nine(b, "tb_shadow", 46, "BACKGROUND", -8, { 0, 0, 0, 0.75 }, -16)
	nine(b, "tb_round", 34, "BACKGROUND", -7, { 0.44, 0.42, 0.52 })
	nine(b, "tb_round", 33, "BACKGROUND", -6, { 0.115, 0.108, 0.15 }, 1.5)
	local shine = nine(b, "tb_rim", 32, "BACKGROUND", -5, { 1, 1, 1, 0.05 }, 3) -- (a second, inner rim: the glass's edge)
	local screen = CreateFrame("Frame", nil, b)
	screen:SetPoint("TOPLEFT", BZ, -BZ)
	screen:SetPoint("BOTTOMRIGHT", -BZ, BZ)
	screen:SetFrameLevel(b:GetFrameLevel() + 1)
	b.screen = screen
	nine(screen, "tb_round", 22, "BACKGROUND", -8, { 0.026, 0.022, 0.042 })
	nine(screen, "tb_rim", 22, "BACKGROUND", -7, { 0.6, 0.5, 1, 0.08 })
	local sheen = screen:CreateTexture(nil, "BACKGROUND", nil, -6) -- (light from above on the glass)
	sheen:SetTexture(MEDIA .. "tb_sheen")
	sheen:SetPoint("TOPLEFT", 18, -1)
	sheen:SetPoint("TOPRIGHT", -18, -1)
	sheen:SetHeight(70)
	sheen:SetVertexColor(0.7, 0.6, 1, 0.07)
	local cam = glyph(b, "tb_round", 8, { 0.03, 0.03, 0.045 }, "ARTWORK")
	cam:SetPoint("CENTER", b, "TOP", 0, -BZ / 2 - 1)
	local lens = glyph(b, "tb_round", 3, { 0.25, 0.3, 0.55 }, "OVERLAY")
	lens:SetPoint("CENTER", cam, "CENTER", 0.6, 0.6)

	-- the status bar: the time and the notifications on the left; GLOW UP, LIVE, Soul Shards and settings on the right
	b.clock = words(screen, "sub", "LEFT")
	b.clock:SetPoint("TOPLEFT", 18, -7)
	b.tray = {}
	for i = 1, NOTE_MAX do
		local s = CreateFrame("Frame", nil, screen)
		s:SetSize(22, 16)
		s:SetPoint("TOPLEFT", b.clock, "TOPRIGHT", 12 + (i - 1) * 24, 1)
		s.tex = glyph(s, "tb_chat", 14, nil, "OVERLAY")
		s.tex:SetPoint("CENTER", s, "LEFT", 7, 0)
		s.count = words(s, "caption", "LEFT")
		s.count:SetPoint("BOTTOMLEFT", s, "LEFT", 13, -7)
		s:EnableMouse(false)
		s:Hide()
		b.tray[i] = s
	end
	local gear = CreateFrame("Button", nil, screen)
	gear:SetSize(20, 20)
	gear:SetPoint("TOPRIGHT", -16, -5)
	gear.tex = glyph(gear, "tb_gear", 15, MUTED)
	gear.tex:SetPoint("CENTER", 0, 0)
	gear:SetScript("OnClick", function() SlashCmdList["WUBERHUD"]("menu") end)
	tip(gear, L["Settings"], L["The Wuber HUD menu: looks, size, where things open, your solo price."])
	gear:HookScript("OnEnter", function() gear.hover = true end)
	gear:HookScript("OnLeave", function() gear.hover = false end)
	b.gear = gear
	local shardBox = CreateFrame("Frame", nil, screen)
	shardBox:SetSize(46, 18)
	shardBox:SetPoint("RIGHT", gear, "LEFT", -10, 0)
	b.shards = words(shardBox, "caption", "RIGHT")
	b.shards:SetPoint("RIGHT", 0, 0)
	b.battery = glyph(shardBox, "tb_battery", 20, { 0.75, 0.73, 0.82 })
	b.battery:SetPoint("RIGHT", b.shards, "LEFT", -3, 0)
	b.batFill = shardBox:CreateTexture(nil, "ARTWORK")
	b.batFill:SetTexture(MEDIA .. "tb_batfill")
	b.batFill:SetHeight(20)
	b.batFill:SetPoint("LEFT", b.battery, "LEFT")
	shardBox:EnableMouse(true)
	tip(shardBox, L["Soul Shards"], L["Your battery: the Soul Shards of everyone in your crew who can summon. Green from 10, amber from 4. Hover over Ready to see who has how many."])
	local live = CreateFrame("Frame", nil, screen)
	live:SetSize(40, 18)
	live:SetPoint("RIGHT", shardBox, "LEFT", -10, 0)
	b.liveDot = glyph(live, "tb_round", 7, NS.colours.g)
	b.liveDot:SetPoint("LEFT", 0, 0)
	local lw = words(live, "caption", "LEFT")
	lw:SetPoint("LEFT", b.liveDot, "RIGHT", 4, 0)
	lw:SetText(L["LIVE"])
	lw:SetTextColor(MUTED[1], MUTED[2], MUTED[3])
	live:EnableMouse(true)
	tip(live, L["Live"], L["Reading Wuber on this character. The HUD only reads: it sends nothing on Wuber's network."])
	b.flameText = words(screen, "caption", "RIGHT")
	b.flameText:SetPoint("RIGHT", live, "LEFT", -10, 0)
	b.flame = glyph(screen, "tb_flame", 16, TIERS[1][2])
	b.flame:SetPoint("RIGHT", b.flameText, "LEFT", -3, 1)
	local brand = words(screen, "caption", "CENTER")
	brand:SetPoint("TOP", 0, -9)
	brand:SetText(L["WUBER  HUD"])
	brand:SetTextColor(0.6, 0.52, 0.86)

	-- the dock: icons over their names, lit under the mouse and purple when on; Compact on the right; the home bar under it
	local line = screen:CreateTexture(nil, "BORDER")
	line:SetPoint("BOTTOMLEFT", 22, DOCK + 4)
	line:SetPoint("BOTTOMRIGHT", -22, DOCK + 4)
	line:SetHeight(1)
	line:SetColorTexture(1, 1, 1, 0.06)
	b.apps = {}
	local each, n = 54, #APPS -- (2.31.0: seven apps now, a little narrower)
	local left = -((n * each + (n - 1) * 4) / 2)
	local function dockButton(parent, w, icon, word)
		local btn = CreateFrame("Button", nil, parent)
		btn:SetSize(w, 44)
		btn.hover, btn.lit = 0, 0
		btn.pill = nine(btn, "tb_round", 12, "BACKGROUND", 0, ACCENT, 2)
		btn.pill:SetAlpha(0)
		btn.icon = glyph(btn, icon, 20, MUTED)
		btn.icon:SetPoint("TOP", 0, -5)
		btn.label = words(btn, "caption", "CENTER")
		btn.label:SetPoint("BOTTOM", 0, 5)
		btn.label:SetText(word)
		btn:SetScript("OnEnter", function(self) self.over = true end)
		btn:SetScript("OnLeave", function(self) self.over = false end)
		return btn
	end
	for i, a in ipairs(APPS) do
		local btn = dockButton(screen, each, ({ map = "tb_map", log = "tb_log", chat = "tb_chat", traffic = "tb_traffic", stats = "tb_stats", whatif = "tb_coin", gifts = "tb_crown" })[a[1]], a[2])
		btn.id = a[1]
		btn:SetPoint("BOTTOMLEFT", screen, "BOTTOMLEFT", 14 + 160 + 10 + (i - 1) * (each + 4), 12) -- (2.31.1: after the action light, never under it)
		if a[1] == "chat" then
			btn.badge = CreateFrame("Frame", nil, btn)
			btn.badge:SetSize(16, 16)
			btn.badge:SetPoint("CENTER", btn.icon, "TOPRIGHT", 3, -1)
			btn.badge:SetFrameLevel(btn:GetFrameLevel() + 2)
			btn.badgeDot = glyph(btn.badge, "tb_round", 16, NS.colours.r, "ARTWORK")
			btn.badgeDot:SetPoint("CENTER", 0, 0)
			btn.badgeText = words(btn.badge, "caption", "CENTER")
			btn.badgeText:SetPoint("CENTER", 0, 0)
			btn.badge:Hide()
		end
		btn:SetScript("OnClick", function() show(btn.id) end)
		b.apps[i] = btn
	end
	local compact = dockButton(screen, 62, "tb_compact", L["Compact"])
	compact:SetPoint("BOTTOMRIGHT", -14, 12)
	compact:SetScript("OnClick", function() NS.setTablet(false) end)
	compact:HookScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(L["Compact"])
		GameTooltip:AddLine(L["Back to the HUD on its own, with the map, log and chats beside it as you had them. Main window above the HUD comes back here."], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	compact:HookScript("OnLeave", function() GameTooltip:Hide() end)
	b.compact = compact
	-- (2.44.0) Focus, beside it. Its picture is drawn here: the four corners of a frame, and a dot
	local focus = dockButton(screen, each, "tb_round", L["Focus"])
	focus:SetPoint("RIGHT", compact, "LEFT", -2, 0)
	focus.icon:Hide()
	do
		local box, parts = CreateFrame("Frame", nil, focus), {}
		box:SetPoint("TOP", 0, -5)
		box:SetSize(20, 20)
		for _, q in ipairs({ { "TOPLEFT", 1, -1 }, { "TOPRIGHT", -1, -1 }, { "BOTTOMLEFT", 1, 1 }, { "BOTTOMRIGHT", -1, 1 } }) do
			for _, wh in ipairs({ { 6, 2 }, { 2, 6 } }) do
				local p = box:CreateTexture(nil, "OVERLAY")
				p:SetTexture("Interface\\Buttons\\WHITE8X8")
				p:SetSize(wh[1], wh[2])
				p:SetPoint(q[1], q[2], q[3])
				parts[#parts + 1] = p
			end
		end
		local dot = glyph(box, "tb_round", 6, MUTED)
		dot:SetPoint("CENTER", 0, 0)
		parts[#parts + 1] = dot
		focus.icon = { SetSize = function(_, x, y) box:SetSize(x, y) end,
			SetVertexColor = function(_, ...) for _, p in ipairs(parts) do p:SetVertexColor(...) end end }
	end
	focus:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	focus:SetScript("OnClick", function(self, button)
		if button ~= "RightButton" then return NS.focus() end
		NS.focusLowSet()
		local enter = self:GetScript("OnEnter")
		if enter and self:IsMouseOver() then enter(self) end -- (the tooltip, with the new state)
	end)
	focus:HookScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(NS.focusOn() and L["Focus is on"] or L["Focus"])
		GameTooltip:AddLine(L["Fades out everything but this tablet and Wuber's windows. Press it again to bring it all back, just as it was. Trades, mail, bags and pop-ups still show."], 1, 1, 1, true)
		GameTooltip:AddLine(L["Low graphics in Focus: "] .. (NS.focusLow() and "|cff5ce67aon|r" or "off") .. L[". Right-click to change."], 1, 0.82, 0.3, true)
		GameTooltip:AddLine(L["It ends by itself in combat. Buttons you can't see can still be clicked."], 0.7, 0.7, 0.7, true)
		GameTooltip:Show()
	end)
	focus:HookScript("OnLeave", function() GameTooltip:Hide() end)
	b.focus = focus
	-- the cast line along the top of the dock
	b.castLine = screen:CreateTexture(nil, "ARTWORK")
	b.castLine:SetTexture("Interface\\Buttons\\WHITE8X8")
	b.castLine:SetHeight(3)
	b.castLine:SetPoint("BOTTOMLEFT", 22, DOCK + 3)
	b.castLine:Hide()
	b.castEdge = glyph(screen, "tb_shadow", 22, { 1, 1, 1 }, "OVERLAY")
	b.castEdge:SetPoint("CENTER", b.castLine, "RIGHT", 0, 0)
	b.castEdge:Hide()
	-- the red over all of it when a summon fails: above the HUD and the app, and never in the way of the mouse
	local fail = CreateFrame("Frame", nil, b)
	fail:SetAllPoints(b)
	fail:SetFrameStrata("HIGH")
	fail:EnableMouse(false)
	nine(fail, "tb_round", 33, "OVERLAY", 7, { 1, 0.12, 0.1 }, 1.5)
	fail:Hide()
	b.fail = fail
	-- the action light, on the dock's left (Compact is on its right)
	local act = CreateFrame("Frame", nil, screen)
	act:SetSize(160, 40)
	act:SetPoint("BOTTOMLEFT", screen, "BOTTOMLEFT", 14, 14) -- (2.16.1: on the dock's left, clear of the apps)
	act.pill = nine(act, "tb_round", 12, "BACKGROUND", 0, { 1, 1, 1, 0.03 })
	act.glow = glyph(act, "tb_shadow", 40, { 1, 0.2, 0.15, 0 }, "BORDER")
	act.glow:SetPoint("CENTER", act, "LEFT", 18, 0)
	act.led = glyph(act, "tb_round", 12, { 0.3, 0.29, 0.36 }, "ARTWORK")
	act.led:SetPoint("CENTER", act, "LEFT", 18, 0)
	local spec = glyph(act, "tb_round", 4, { 1, 1, 1, 0.55 }, "OVERLAY") -- (the light on the LED's glass)
	spec:SetPoint("CENTER", act.led, "CENTER", -2, 2)
	act.head = words(act, "caption", "LEFT")
	act.head:SetPoint("TOPLEFT", 34, -6)
	act.what = words(act, "caption", "LEFT", "medium")
	act.what:SetPoint("TOPLEFT", 34, -21)
	act.what:SetWidth(120)
	act.secs = words(act, "caption", "RIGHT")
	act.secs:SetPoint("TOPRIGHT", -10, -6)
	act.castTrack = act:CreateTexture(nil, "ARTWORK")
	act.castTrack:SetColorTexture(1, 1, 1, 0.1)
	act.castTrack:SetSize(140, 2)
	act.castTrack:SetPoint("BOTTOMLEFT", 10, 2)
	act.castTrack:Hide()
	act.castBar = act:CreateTexture(nil, "OVERLAY")
	act.castBar:SetTexture("Interface\\Buttons\\WHITE8X8")
	act.castBar:SetHeight(2)
	act.castBar:SetPoint("LEFT", act.castTrack, "LEFT")
	act.castBar:Hide()
	act:EnableMouse(true)
	tip(act, L["Action"], L["Red: Wuber's big button needs your click (summon, accept the trade, thank...). Press it in Wuber, on this window. Amber: Wuber or your crew is busy. The tablet only shows it: it never presses anything."])
	act:HookScript("OnEnter", function() -- (2.25.0: what to do when riders may not see you)
		local r = NS.reachNow and NS.reachNow()
		if not r then return end
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(r.line, 1, r.level == "bad" and 0.45 or 0.75, r.level == "bad" and 0.35 or 0.25, true)
		if r.todo then GameTooltip:AddLine(r.todo, 1, 1, 1, true) end
		GameTooltip:AddLine(L["Until it's fixed, riders mostly hear of you through other drivers, and Wuber offers them every driver heard first-hand before you."], 0.7, 0.7, 0.7, true)
		GameTooltip:Show()
	end)
	b.action = act
	-- the line between the HUD and the app
	b.divider = screen:CreateTexture(nil, "BORDER")
	b.divider:SetWidth(1)
	b.divider:SetColorTexture(1, 1, 1, 0.07)
	local home = CreateFrame("Frame", nil, screen)
	home:SetSize(120, 4)
	home:SetPoint("BOTTOM", 0, 5)
	nine(home, "tb_round", 2, "ARTWORK", 0, { 1, 1, 1, 0.5 })

	-- the motion: the dock eases its light, the gear turns under the mouse, the LIVE dot breathes, notifications fade
	local function ease(v, to, dt) return v + (to - v) * math.min(1, dt * 12) end
	local spin, clock = 0, 0
	local function animate(dt)
		clock = clock + dt
		focus.isOn = NS.focusOn()
		local buttons = { compact, focus }
		for _, x in ipairs(b.apps) do buttons[#buttons + 1] = x end
		for _, x in ipairs(buttons) do
			x.hover = ease(x.hover, x.over and 1 or 0, dt)
			x.lit = ease(x.lit, x.isOn and 1 or 0, dt)
			x.pill:SetColor(mix({ 1, 1, 1 }, ACCENT, x.lit), 0.06 * x.hover + 0.2 * x.lit)
			local c = mix(mix(MUTED, { 1, 1, 1 }, x.hover), ACCENT, x.lit)
			x.icon:SetVertexColor(c[1], c[2], c[3], 1)
			x.label:SetTextColor(c[1], c[2], c[3])
			local s = 20 + 2 * x.hover
			x.icon:SetSize(s, s)
		end
		if gear.hover then spin = spin + dt * 2.5 end
		if gear.tex.SetRotation then pcall(gear.tex.SetRotation, gear.tex, spin) end
		local gc = gear.hover and { 1, 1, 1 } or MUTED
		gear.tex:SetVertexColor(gc[1], gc[2], gc[3], 1)
		b.liveDot:SetAlpha(0.55 + 0.45 * (0.5 + 0.5 * math.sin(clock * 3)))
		drawAction(clock)
		drawCast(clock)
		drawNotes()
		stepSplash()
	end

	b:Hide()
	local wait = 0
	b:SetScript("OnUpdate", function(_, dt)
		animate(math.min(dt, 0.1))
		wait = wait - dt
		if wait > 0 then return end
		wait = 1
		NS.tabletLayout() -- (the clock, the flame, the shards, the unread count, and the HUD's height as its list grows)
	end)
	hud:HookScript("OnShow", function() NS.tabletLayout() end)
	hud:HookScript("OnHide", function() NS.focus(false) if bezel then bezel:Hide() end if splash then splash:Hide() end end)
	hud:HookScript("OnSizeChanged", function() NS.tabletLayout() end)

	-- inside the tablet the panels' own buttons (the HUD's Map and Log, the map's x, the Chat tab) pick the app instead
	orig.radar, orig.log, orig.chat = NS.toggleRadar, NS.toggleLog, NS.toggleChat
	NS.toggleRadar = function(on)
		if not NS.tabletOn() then return orig.radar(on) end
		if on ~= false then show("map") end
	end
	NS.toggleLog = function(on)
		if not NS.tabletOn() then return orig.log(on) end
		if on ~= false then show("log") end
	end
	NS.toggleChat = function(on)
		if not NS.tabletOn() then return orig.chat(on) end
		if on ~= false then show("chat") end
	end
	if NS.tabletOn() then
		show(WuberHudDB.tabletApp or "map")
		if hud:IsShown() then playSplash() end
	end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
	C_Timer.After(1, function() -- (after the HUD, its log and the chats; the map is built when it is first shown)
		if not hud then return end
		local ok, why = pcall(build)
		if not ok then say(L["The tablet couldn't start: "] .. tostring(why)) end
	end)
end)
end)()

---------------------------------------------------------------------------
-- (2.58.0) Health, mana and Life Tap, under the tablet: Focus hides the game's own bars, and a summoner runs dry after a few rides.
--   Seen in Focus, and outside it while a Life Tap is due. The button is the game's own secure kind: one click of yours is one Life Tap.
--   It asks for one when the riders on the way, and those of the next two minutes at your pace, need more mana than you have; never while
--   you cast or channel (it would break the summon). It can't be clicked when it would leave you under KEEP of your health
--   (WuberHudDB.tapKeep, /wuhud tap 40), nor when the game keeps your health from add-ons. /wuhud tap off: no advice, no button.
-- (2.58.1) Forever keeps your own health and mana from add-ons (secret values), also out of combat; only the most you can have is told. What it
--   allows is a curve: the HUD says "show this between 0 and 54%", and the game sets how visible it is. So then the labels lie ready on top of each
--   other ("LIFE TAP x2", "HEALTH LOW") and the game shows the right one; the HUD never learns which. The price: it can't lock the button at
--   KEEP, only cover it with HEALTH LOW. The game itself refuses a tap you haven't the health for.
--   What a summon costs and what a tap takes and gives are read from the game's own spell texts, and a tap seen to take more counts.
--   The button hangs on the screen itself and only follows the tablet: hung on the tablet, it would lock all of it in combat.
---------------------------------------------------------------------------
;(function()
local RITUAL, TAP = 698, 1454 -- Ritual of Summoning; Life Tap (rank 1: only for its name)
local KEEP, AHEAD, MOST = 0.35, 120, 10 -- the part of your health a tap leaves; s looked ahead; summons' worth of mana at the most
local WIDE, TALL = 420, 38
local RED, AMBER, BLUE, GREY, WHITE = { 1, 0.35, 0.3 }, { 1, 0.75, 0.3 }, { 0.35, 0.6, 1 }, { 0.6, 0.57, 0.7 }, { 1, 1, 1 }
local strip, btn, seen, now = nil, nil, nil, {}
local WISDOM = 19742 -- Blessing of Wisdom (rank 1: only for its name)
local watch, spent, gaps, lastAt, lastWaiting = {}, nil, {}, nil, false -- regen as seen; when I last paid for a summon; s between my summons, back to back
local TAPS, LEFTS = 6, 12 -- how many labels lie ready: taps needed, summons left
local function fighting() return type(InCombatLockdown) == "function" and InCombatLockdown() and true or false end
local function drive(name, ...)
	local d = type(W.Drive) == "table" and W.Drive[name]
	if type(d) ~= "function" then return nil end
	local ok, v = pcall(d, ...)
	return ok and v or nil
end
local function spell(name, ...)
	local fn = type(C_Spell) == "table" and C_Spell[name]
	if type(fn) ~= "function" then return nil end
	local ok, a, b = pcall(fn, ...)
	if ok then return W.Plain(a), W.Plain(b) end
end
local function unit(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, v = pcall(fn, "player", ...)
	return ok and W.Num(v) or nil
end

-- The Life Tap I know: its name, and the health it takes and the mana it gives
local function tapSpell()
	local name = W.Str(spell("GetSpellName", TAP))
	local info = name and spell("GetSpellInfo", name) -- (by name the game only answers for a spell you know, with your highest rank)
	local id = type(info) == "table" and W.Num(info.spellID)
	if not id then return nil end
	local out, said = { name = name, id = id }, W.Str(spell("GetSpellDescription", id))
	if said then
		said = said:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("(%d)[,.](%d%d%d)", "%1%2")
		local a, b = said:match("(%d+)%D+(%d+)")
		a, b = tonumber(a or said:match("%d+")), tonumber(b)
		if a and a >= 5 then out.takes, out.gives = a, b and b >= a * 0.8 and b <= a * 2 and b or a end
	end
	if seen and seen.id == id then out.takes, out.gives = math.max(out.takes or 0, seen.takes), out.gives or seen.gives end
	return out
end
local function summonCost()
	local list = spell("GetSpellPowerCost", RITUAL)
	for _, c in ipairs(type(list) == "table" and list or {}) do
		if type(c) == "table" and W.Num(c.type) == 0 and (W.Num(c.cost) or 0) > 0 then return W.Num(c.cost) end
	end
end

-- A curve that is 1 from a up to b (parts of the whole), and 0 elsewhere. Steep straight lines, so it needs no special kind of curve.
local function band(a, b)
	if type(C_CurveUtil) ~= "table" or type(C_CurveUtil.CreateCurve) ~= "function" then return nil end
	local c, e = C_CurveUtil.CreateCurve(), 0.0002
	a, b = math.max(0, a), math.min(1, b)
	if a > 0 then c:AddPoint(0, 0) c:AddPoint(math.max(e / 2, a - e), 0) end
	if b > a then
		c:AddPoint(a, 1)
		if b < 1 then c:AddPoint(math.max(a + e / 2, b - e), 1) c:AddPoint(b, 0) c:AddPoint(1, 0) else c:AddPoint(1, 1) end
	else c:AddPoint(1, 0) end
	return c
end
-- Lets the game set how visible f is: by my health or my mana. key: what the curve was made for, so it's only made again when that changes
local function veil(f, what, a, b)
	local key = ("%s %.4f %.4f"):format(what, a, b)
	if f.veil ~= key then f.veil, f.curve = key, band(a, b) end
	if not f.curve then return false end
	local ok, v
	if what == "health" then ok, v = pcall(UnitHealthPercent, "player", true, f.curve) else ok, v = pcall(UnitPowerPercent, "player", 0, false, f.curve) end
	return ok and type(v) == "number" and pcall(f.SetAlpha, f, v) or false
end
-- (2.59.0) What comes back by itself. GetManaRegen tells what you regain a second, resting and while casting; in some versions both are the
-- same number, 0 for 5 s after a cast, and without Blessing of Wisdom. So it's watched: the most it says at rest, what it says just after
-- a summon, and the blessing added when the number can't hold it. Nothing known yet counts as nothing regained: sooner a tap too many than a
-- summon too few. o: { base, casting, sinceCast, wisdom }, w: what was seen before (changed here). Returns resting, casting (mana a second)
function NS.regenSeen(w, o)
	if o.wisdom ~= w.wisdom then w.rest, w.cast, w.wisdom = nil, nil, o.wisdom end -- (another blessing: measured anew)
	if o.base then
		if o.casting and o.casting < o.base - 0.01 then w.rest, w.cast = o.base, o.casting -- (a game that tells them apart)
		elseif o.sinceCast and o.sinceCast > 0.5 and o.sinceCast < 4.5 then w.cast = o.base
		elseif not o.sinceCast or o.sinceCast > 6 then w.rest = o.base end
	end
	local rest, cast, more = w.rest or 0, w.cast or 0, o.wisdom or 0
	if more > 0 and w.cast and w.cast < more * 0.9 then rest, cast = rest + more, cast + more end
	return math.max(rest, cast), cast
end
-- Mana back in `secs` from one summon to the next: the first 5 s at the casting rate
function NS.regenIn(o, secs) return (o.castRate or 0) * math.min(5, secs) + (o.restRate or 0) * math.max(0, secs - 5) end
-- The mana to have now for everyone in line one after the other (o.every s apart), and the rides expected after them at my pace; and what each
-- summon really costs, regained mana taken off
function NS.tapGoal(o)
	local gap = o.every or 15
	local net = math.max(0, o.cost - NS.regenIn(o, gap))
	local line = math.min(MOST, o.line or 0)
	local extra = math.min(MOST - line, math.floor((o.pace or 0) * AHEAD / 600 + 0.5))
	local goal = o.cost + math.max(0, line - 1) * net
	if line == 0 then extra = extra - 1 end -- (the first of them is the one summon always kept ready)
	if extra > 0 then goal = goal + extra * math.max(0, o.cost - NS.regenIn(o, math.max(gap, 600 / o.pace))) end
	return goal, net
end

-- Where the labels change, as parts of all my mana and health. Plain numbers in and out, so it can be tested:
--   taps[n] = { from, to }: that many taps are needed; lefts[n]: mana for n - 1 summons; low: under this much health a tap leaves too little
function NS.tapBands(o)
	local out = { taps = {}, lefts = {} }
	if o.hpMax and o.takes and o.hpMax > 0 then out.low = math.min(1, (o.keep or KEEP) + o.takes / o.hpMax) end
	if not (o.manaMax and o.cost and o.manaMax > 0) then return out end
	local m = o.manaMax
	local want, net = NS.tapGoal(o)
	out.net = net
	out.lefts[1] = { 0, math.min(1, o.cost / m) }
	if net < 1 then out.steady = { math.min(1, o.cost / m), 2 } -- (as much comes back as a summon takes)
	else
		for n = 1, LEFTS - 1 do -- (in a row, with what comes back in between)
			local from = o.cost + (n - 1) * net
			if from <= m then out.lefts[n + 1] = { from / m, n == LEFTS - 1 and 2 or (from + net) / m } end
		end
	end
	if o.gives and o.gives > 0 then
		-- (never asking for more than fits: a tap when there's no room for all of it is health thrown away)
		local goal = math.min(want, math.max(o.cost, m - o.gives))
		for n = 1, TAPS do
			local to = goal - (n - 1) * o.gives
			if to > 0 then out.taps[n] = { n == TAPS and 0 or math.max(0, to - o.gives) / m, math.min(1, to / m) } end
		end
	end
	return out
end

-- How much mana to have: { left = summons in a row, due = "now" (not enough for one) or "soon", taps, why }. Plain numbers in, so it can be tested.
--   o: { hp, hpMax, mana, manaMax, cost, takes, gives, line = riders still to be summoned, pace = rides in the last 10 minutes, keep, dry }
function NS.tapPlan(o)
	local out, want, net = {}, nil, nil
	if o.cost then
		want, net = NS.tapGoal(o)
		out.left = o.mana and (o.mana < o.cost and 0 or net < 1 and 99 or math.min(99, 1 + math.floor((o.mana - o.cost) / net))) or nil
	end
	out.safe = o.hp ~= nil and o.hpMax ~= nil and o.takes ~= nil and o.hp - o.takes >= o.hpMax * (o.keep or KEEP)
	local room = o.mana and o.manaMax and o.manaMax - o.mana or 0
	if o.mana and o.cost then
		local goal = math.min(want, math.max(o.cost, (o.manaMax or o.mana) - (o.gives or 0)))
		if o.mana < o.cost then out.due = "now" elseif o.mana < goal and room >= (o.gives or 0) then out.due = "soon" end
		if out.due and o.gives and o.gives > 0 then out.taps = math.max(1, math.ceil((goal - o.mana) / o.gives)) end
	elseif o.dry then out.due = "now" end
	if out.due and out.taps and o.hp and o.hpMax and o.takes and out.safe then
		out.taps = math.min(out.taps, math.floor((o.hp - o.hpMax * (o.keep or KEEP)) / o.takes)) -- (as many as are safe)
	end
	out.can = out.safe and room > 0
	return out
end

-- How far apart my summons are when somebody is waiting: the middle one of the last 9, 15 s until two have been seen
function NS.tapEvery()
	if #gaps < 2 then return 15 end
	local list = {}
	for i, g in ipairs(gaps) do list[i] = g end
	table.sort(list)
	return list[math.ceil(#list / 2)]
end
W.Listen("DRIVE_RITUAL", function(_, phase, data)
	if type(data) ~= "table" or not data.mine then return end
	if phase == "c" then
		local t = GetTime()
		if lastAt and lastWaiting and t - lastAt > 4 and t - lastAt < 90 then gaps[#gaps + 1] = t - lastAt if #gaps > 9 then table.remove(gaps, 1) end end
		lastAt, lastWaiting = t, false
		for _, x in ipairs(NS.riders()) do if x.state == "joined" then lastWaiting = true end end -- (the next one is already here)
	end
end)
local function busy() return NS.castNow() ~= nil or type(W.Drive) == "table" and W.Drive.cast ~= nil end
local function look()
	local o = now
	o.hp, o.hpMax, o.mana, o.manaMax = unit(UnitHealth), unit(UnitHealthMax), unit(UnitPower, 0), unit(UnitPowerMax, 0)
	o.hidden = o.hp == nil or o.mana == nil
	o.lock = drive("IsWarlock") == true
	if not o.readAt or GetTime() - o.readAt > 5 or seen ~= o.seen then -- (the spell texts hardly ever change)
		o.readAt, o.seen = GetTime(), seen
		o.know, o.cost = o.lock and tapSpell() or nil, o.lock and summonCost() or nil
	end
	o.tap = WuberHudDB.tapKeep ~= "off" and o.know or nil
	o.takes, o.gives = o.tap and o.tap.takes, o.tap and o.tap.gives
	o.keep = (tonumber(WuberHudDB.tapKeep) or KEEP * 100) / 100
	o.summons = o.lock and drive("CantSummon", W.myKey) ~= true
	local shards = tonumber(drive("Shards"))
	o.works = o.summons and drive("IsOpen") == true and drive("Role") ~= "helper" and shards ~= 0
	o.line = 0
	for _, r in ipairs(NS.riders()) do if r.state == "joined" or r.state == "invited" or r.state == "queued" then o.line = o.line + 1 end end
	o.pace = NS.mineIn and NS.mineIn(600) or 0
	local _, dry = spell("IsSpellUsable", RITUAL)
	o.dry = dry == true
	o.busy, o.dead = busy(), type(UnitIsDeadOrGhost) == "function" and UnitIsDeadOrGhost("player") and true or false
	-- what comes back: the game's figures, the blessing, and how far apart my summons really are
	local ok, base, casting = pcall(GetManaRegen)
	local wise = o.wiseAt and GetTime() - o.wiseAt < 5 and o.wisdom or nil
	if not wise then
		o.wiseAt, wise = GetTime(), 0
		local name = W.Str(spell("GetSpellName", WISDOM))
		local has = type(C_UnitAuras) == "table" and type(C_UnitAuras.GetAuraDataBySpellName) == "function" and name
		local good, aura = pcall(has and C_UnitAuras.GetAuraDataBySpellName or tostring, "player", has or nil)
		local id = good and type(aura) == "table" and W.Num(aura.spellId)
		local said = id and W.Str(spell("GetSpellDescription", id))
		wise = said and (tonumber(said:match("(%d+)%D+5 sec")) or tonumber(said:match("%d+")) or 0) / 5 or 0
		if wise > 20 then wise = 0 end -- (not a number of mana every 5 s)
	end
	o.wisdom = wise
	o.regenKnown = ok and W.Num(base) ~= nil
	o.restRate, o.castRate = NS.regenSeen(watch, { base = ok and W.Num(base) or nil, casting = ok and W.Num(casting) or nil, sinceCast = spent and GetTime() - spent or nil, wisdom = wise })
	o.every = NS.tapEvery()
	o.plan = NS.tapPlan(o)
	o.bands = o.hidden and NS.tapBands(o) or nil
	o.due = o.tap and o.works and not o.busy and not o.dead and o.plan.due or nil
	return o
end
-- For the action light: what to say, or nil
function NS.tapSay()
	local p = now.plan
	if not now.due or not p or not now.takes then return nil end
	if now.hidden then return L["Not enough for a summon: Life Tap"] end
	if not p.safe then return L["Health too low for Life Tap: eat or bandage"] end
	return p.taps and p.taps > 1 and (L["Life Tap %d times"]):format(p.taps) or L["Life Tap once"]
end

local function label(f, justify, weight)
	local T = NS.theme and NS.theme()
	local fs = T and T.Text(f, "caption", "white", justify, weight or "medium") or NS.text(f, justify)
	fs:SetWordWrap(false)
	return fs
end
local function bar(f, x, wide, colour, title)
	local b = CreateFrame("StatusBar", nil, f)
	b:SetPoint("BOTTOMLEFT", x, 9)
	b:SetSize(wide, 7)
	b:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
	b:SetStatusBarColor(colour[1], colour[2], colour[3])
	local back = b:CreateTexture(nil, "BACKGROUND")
	back:SetAllPoints()
	back:SetColorTexture(1, 1, 1, 0.1)
	b.title, b.value = label(f, "LEFT", "bold"), label(f, "RIGHT")
	b.title:SetPoint("BOTTOMLEFT", b, "TOPLEFT", 0, 3)
	b.value:SetPoint("BOTTOMRIGHT", b, "TOPRIGHT", 0, 3)
	b.title:SetText(title)
	return b
end
local function build(bezel)
	strip = CreateFrame("Frame", nil, bezel)
	strip:SetSize(WIDE, TALL)
	strip:Hide()
	local T = NS.theme and NS.theme()
	if T and T.Rounded then T.Rounded(strip, "card", nil, "BACKGROUND", 0) else
		local bg = strip:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.05, 0.03, 0.12, 0.9)
	end
	strip.hp, strip.mana = bar(strip, 12, 118, { 0.3, 0.8, 0.4 }, L["Health"]), bar(strip, 142, 138, BLUE, L["Mana"])
	strip.seat = CreateFrame("Frame", nil, strip) -- where the button goes
	strip.seat:SetSize(118, 28)
	strip.seat:SetPoint("RIGHT", -6, 0)
	-- the button's looks, under the button itself (that one is only the click): a label, and those the game shows
	local function face(level, text, colour, back)
		local f = CreateFrame("Frame", nil, strip.seat)
		f:SetAllPoints()
		f:SetFrameLevel(strip.seat:GetFrameLevel() + level)
		f.back = f:CreateTexture(nil, "BACKGROUND")
		f.back:SetAllPoints()
		f.back:SetColorTexture(back[1], back[2], back[3], back[4])
		f.word = label(f, "CENTER", "bold")
		f.word:SetPoint("CENTER")
		f.word:SetText(text)
		f.word:SetTextColor(colour[1], colour[2], colour[3])
		return f
	end
	strip.face = face(1, L["Life Tap"], GREY, { 0.16, 0.13, 0.28, 1 })
	strip.asks = {}
	for n = 1, TAPS do
		strip.asks[n] = face(2, n == 1 and L["LIFE TAP"] or n == TAPS and (L["LIFE TAP x%d+"]):format(n) or (L["LIFE TAP x%d"]):format(n), WHITE, { 0.45, 0.25, 0.95, 1 })
		strip.asks[n]:Hide()
	end
	strip.stop = face(4, L["HEALTH LOW"], WHITE, { 0.7, 0.12, 0.12, 1 })
	strip.stop:Hide()
	strip.lefts = {}
	for n = 1, LEFTS do
		local f = CreateFrame("Frame", nil, strip)
		f:SetAllPoints()
		f.word = label(f, "RIGHT")
		f.word:SetPoint("BOTTOMRIGHT", strip.mana, "TOPRIGHT", 0, 3)
		f.word:SetText(n == 2 and L["1 summon"] or (L["%d summons"]):format(n - 1))
		local c = n == 1 and RED or GREY
		f.word:SetTextColor(c[1], c[2], c[3])
		f:Hide()
		strip.lefts[n] = f
	end
	strip.lefts[LEFTS].word:SetText((L["%d+ summons"]):format(LEFTS - 1))
	strip.steady = CreateFrame("Frame", nil, strip)
	strip.steady:SetAllPoints()
	strip.steady.word = label(strip.steady, "RIGHT")
	strip.steady.word:SetPoint("BOTTOMRIGHT", strip.mana, "TOPRIGHT", 0, 3)
	strip.steady.word:SetText(L["keeps up"])
	strip.steady.word:SetTextColor(0.36, 0.9, 0.45)
	strip.steady:Hide()
end
local function buildButton()
	if fighting() then return end
	local ok, b = pcall(CreateFrame, "Button", "WuberHudLifeTap", UIParent, "SecureActionButtonTemplate")
	if not ok or not b then return end
	btn = b
	b:Hide()
	b:SetFrameStrata("HIGH")
	if b.SetIgnoreParentAlpha then b:SetIgnoreParentAlpha(true) end -- (Focus fades the whole interface)
	b:RegisterForClicks("LeftButtonUp", "LeftButtonDown") -- (the game's template acts on one of the two, as your settings say)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(now.tap and now.tap.name or L["Life Tap"], 1, 1, 1)
		if now.takes then GameTooltip:AddLine((L["Takes %d health, gives %d mana. One click, one tap."]):format(now.takes, now.gives or now.takes), 0.8, 0.8, 0.8, true) end
		if now.cost then
			GameTooltip:AddLine((L["A summon costs %d mana. You regain about %d before the next one (%d s apart, %.1f mana a second at rest, %.1f right after a cast)."]):format(now.cost,
				math.floor(NS.regenIn(now, now.every or 15) + 0.5), math.floor((now.every or 15) + 0.5), now.restRate or 0, now.castRate or 0), 0.8, 0.8, 0.8, true)
		end
		if now.hidden then GameTooltip:AddLine((L["HEALTH LOW covers it when a tap would leave you under %d%%. The game hides your health from add-ons, so the HUD can't lock the button: stop when you see that. It is locked while you're casting. /wuhud tap 50 changes the limit, /wuhud tap off turns it off."]):format(math.floor((now.keep or KEEP) * 100 + 0.5)), 0.6, 0.6, 0.6, true)
		else GameTooltip:AddLine((L["It can't be clicked when it would leave you under %d%% health, or while you're casting. /wuhud tap 50 changes that, /wuhud tap off turns it off."]):format(math.floor((now.keep or KEEP) * 100 + 0.5)), 0.6, 0.6, 0.6, true) end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- what the button does, and where it is: only ever touched out of combat
local function setButton(o)
	if not btn or fighting() then return end
	local up = strip:IsVisible() and o.tap ~= nil and o.summons and true or false
	local live = up and (o.plan.can or o.hp == nil and o.warns) and not o.busy and not o.dead and true or false
	if btn.live ~= live or btn.cast ~= (live and o.tap.name or nil) then
		btn.live, btn.cast = live, live and o.tap.name or nil
		btn:SetAttribute("type", live and "spell" or nil)
		btn:SetAttribute("spell", btn.cast)
	end
	if up then
		local seat = strip.seat
		local x, y, s, base = seat:GetLeft(), seat:GetBottom(), seat:GetEffectiveScale(), UIParent:GetEffectiveScale()
		if not (x and y and s and base and base > 0) then return btn:Hide() end
		if btn.x ~= x or btn.y ~= y or btn.s ~= s then
			btn.x, btn.y, btn.s = x, y, s
			btn:SetScale(s / base)
			btn:SetSize(seat:GetWidth(), seat:GetHeight())
			btn:ClearAllPoints()
			btn:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
		end
	end
	btn:SetShown(up)
end

local function draw()
	local bezel = NS.bezelFrame and NS.bezelFrame()
	if not bezel or not NS.tabletOn() then if strip then strip:Hide() end now.due = nil if btn and not fighting() then btn:Hide() end return end
	local o = look()
	if not strip then build(bezel) end
	if not btn and o.tap then buildButton() end
	local up = NS.focusOn() or o.due ~= nil
	strip:SetShown(up)
	if up then
		-- under the tablet, or over it when there's no room
		local low = (bezel:GetBottom() or 100) < TALL + 10
		if strip.low ~= low then
			strip.low = low
			strip:ClearAllPoints()
			if low then strip:SetPoint("BOTTOM", bezel, "TOP", 0, 4) else strip:SetPoint("TOP", bezel, "BOTTOM", 0, -4) end
		end
		-- (the bars take the game's values as they are, also when they're secret; the words only known ones)
		pcall(strip.hp.SetMinMaxValues, strip.hp, 0, UnitHealthMax("player"))
		pcall(strip.hp.SetValue, strip.hp, UnitHealth("player"))
		pcall(strip.mana.SetMinMaxValues, strip.mana, 0, UnitPowerMax("player", 0))
		pcall(strip.mana.SetValue, strip.mana, UnitPower("player", 0))
		local part = o.hp and o.hpMax and o.hpMax > 0 and o.hp / o.hpMax or nil
		if part then strip.hp.value:SetText(("%d%%"):format(math.floor(part * 100 + 0.5)))
		elseif type(UnitHealthPercent) == "function" and type(CurveConstants) == "table" and CurveConstants.ScaleTo100 then -- (written by the game)
			pcall(function() strip.hp.value:SetFormattedText("%.0f%%", UnitHealthPercent("player", true, CurveConstants.ScaleTo100)) end)
		end
		local hc = part and part < (o.keep or KEEP) + 0.1 and RED or { 0.3, 0.8, 0.4 }
		strip.hp:SetStatusBarColor(hc[1], hc[2], hc[3])
		local has = o.manaMax == nil or o.manaMax > 0
		for _, x in ipairs({ strip.mana, strip.mana.title, strip.mana.value }) do x:SetShown(has) end
		local left = o.summons and o.plan.left
		strip.mana.value:SetText(left and (left == 99 and L["keeps up"] or left == 1 and L["1 summon"] or (L["%d summons"]):format(left)) or o.mana and tostring(o.mana) or "")
		local mc = left == 0 and RED or o.due and AMBER or GREY
		strip.mana.value:SetTextColor(mc[1], mc[2], mc[3])
	end
	if strip:IsShown() then
		-- what the game shows for us: summons left, taps to do, and the warning over it all
		local b = o.bands
		for n, f in ipairs(strip.lefts) do f:SetShown(b ~= nil and o.summons and o.mana == nil and b.lefts[n] ~= nil and veil(f, "mana", b.lefts[n][1], b.lefts[n][2] >= 1 and 2 or b.lefts[n][2])) end
		strip.steady:SetShown(b ~= nil and o.summons and o.mana == nil and b.steady ~= nil and veil(strip.steady, "mana", b.steady[1], b.steady[2]))
		local ready = o.tap ~= nil and o.takes ~= nil and not o.busy and not o.dead
		for n, f in ipairs(strip.asks) do
			f:SetShown(b ~= nil and ready and o.works and b.taps[n] ~= nil and veil(f, "mana", b.taps[n][1], b.taps[n][2]))
			f.back:SetColorTexture(0.45, 0.25, 0.95, 1)
			f.word:SetAlpha(0.75 + 0.25 * math.sin(GetTime() * 6))
		end
		o.warns = b ~= nil and ready and b.low ~= nil and veil(strip.stop, "health", 0, b.low)
		strip.stop:SetShown(o.warns)
		local p = o.plan
		local text, c, back = L["Life Tap"], GREY, { 0.16, 0.13, 0.28, 1 }
		if o.busy then text = L["After this cast"]
		elseif o.takes == nil then text = L["Reading the spell"]
		elseif o.hp == nil then if not o.warns then text = L["Health unknown"] end
		elseif not p.safe then text, c = L["Health too low"], RED
		elseif o.due then
			text = p.taps and p.taps > 1 and (L["LIFE TAP x%d"]):format(p.taps) or L["LIFE TAP"]
			c, back = WHITE, { 0.45, 0.25, 0.95, 0.65 + 0.3 * math.sin(GetTime() * 6) }
		end
		strip.seat:SetShown(o.tap ~= nil and o.summons and true or false)
		strip.face.word:SetText(text)
		strip.face.word:SetTextColor(c[1], c[2], c[3])
		strip.face.back:SetColorTexture(back[1], back[2], back[3], back[4])
	end
	setButton(o)
end

function NS.tapSet(arg)
	arg = tostring(arg or ""):lower():gsub("%%", ""):gsub("%s", "")
	local n = tonumber(arg)
	if arg == "off" then WuberHudDB.tapKeep = "off" return NS.say(L["Life Tap: no button and no advice. /wuhud tap on brings it back."]) end
	if arg == "on" then WuberHudDB.tapKeep = nil
	elseif n then WuberHudDB.tapKeep = math.max(20, math.min(90, math.floor(n + 0.5)))
	elseif arg ~= "" then return NS.say(L["/wuhud tap 40: a Life Tap never leaves you under 40% health (20 to 90). /wuhud tap off or on."]) end
	if WuberHudDB.tapKeep == "off" then return NS.say(L["Life Tap: no button and no advice. /wuhud tap on brings it back."]) end
	NS.say((now.hidden and L["Life Tap warns you with HEALTH LOW under %d%% health."] or L["Life Tap never leaves you under %d%% health."]):format(tonumber(WuberHudDB.tapKeep) or KEEP * 100))
	if arg == "" and now.hidden then -- (what the game tells here, for when something's missing)
		local function yes(v) return v and "|cff5ce67aok|r" or "|cffff5a4dmissing|r" end
		NS.say((L["The game hides your health and mana here. Most health %s, most mana %s, spell texts %s, summon cost %s, curves %s, warning %s, mana regained %s."]):format(yes(now.hpMax), yes(now.manaMax), yes(now.takes), yes(now.cost), yes(band(0, 0.5)), yes(now.warns), yes(now.regenKnown)))
	end
end
function NS.tapFrames() return strip, btn, now end

local told = false
C_Timer.NewTicker(0.2, function()
	if type(WuberHudDB) ~= "table" then return end
	local ok, why = pcall(draw)
	if not ok and not told then told = true geterrorhandler()("Wuber HUD Life Tap: " .. tostring(why)) end
end)
local ev = CreateFrame("Frame")
pcall(ev.RegisterEvent, ev, "PLAYER_REGEN_DISABLED")
pcall(ev.RegisterUnitEvent or ev.RegisterEvent, ev, "UNIT_SPELLCAST_SUCCEEDED", "player")
ev:SetScript("OnEvent", function(_, e, _, _, id)
	if e == "PLAYER_REGEN_DISABLED" then -- (the last moment before the game locks it)
		if btn and not fighting() then pcall(btn.Hide, btn) end
		return
	end
	id = W.Num(id)
	if id == RITUAL then spent = GetTime() end -- (the mana goes when the cast is through)
	if not (now.tap and id and id == now.tap.id and now.hp and now.mana) then return end
	local hp, mana = now.hp, now.mana -- (what a tap really takes and gives, to be on the safe side of the text)
	C_Timer.After(0.35, function()
		local h, m = unit(UnitHealth), unit(UnitPower, 0)
		if h and m and hp - h >= 5 and m - mana >= 5 then seen = { id = id, takes = hp - h, gives = m - mana } end
	end)
end)
end)()


local menu, icon
local function slash(s) SlashCmdList["WUBERHUD"](s) end

local function soloGold()
	local g = (tonumber(WuberHudDB.solo) or 30000) / 10000
	return (("%.2f"):format(g):gsub("%.?0+$", ""))
end

local function menuSync()
	if not menu or not menu:IsShown() then return end
	menu.mode.set(WuberHudDB.mode or "auto")
	menu.look.set(NS.tabletOn and NS.tabletOn() and "tablet" or WuberHudDB.look or "dash")
	menu.size.set(tonumber(WuberHudDB.scale) or 1)
	local logOn = WuberHudDB.console ~= false
	menu.log.t:SetText(logOn and L["Log beside the HUD: ON"] or L["Log beside the HUD: OFF"])
	menu.log:SetOn(logOn)
	menu.logSide.set(WuberHudDB.logSide or "auto")
	menu.mapSide.set(WuberHudDB.mapSide or "auto")
	menu.chatSide.set(WuberHudDB.chatSide or "auto")
	if not menu.solo:HasFocus() then menu.solo:SetText(soloGold()) end
	local hidden = icon and icon.store().hide
	menu.icon.t:SetText(hidden and L["Minimap icon: HIDDEN (click to show it)"] or L["Minimap icon: SHOWN (click to hide it)"])
	menu.crew.t:SetText(WuberHudDB.crewMine and L["My crew is all me: ON"] or L["My crew is all me: OFF"])
	menu.crew:SetOn(WuberHudDB.crewMine == true)
	if NS.companionMenu then
		menu.comp.t:SetText(L["Open the Companion menu (second screen, history)"])
		menu.comp:SetAlpha(1)
	else
		menu.comp.t:SetText(L["Companion not installed (second screen, history)"])
		menu.comp:SetAlpha(.45)
	end
end

local function buildMenu()
	local f = K.panel("WuberHudMenu", L["Wuber HUD"], L["Unofficial dashboard for Wuber drivers"], 300, 400)
	menu = f
	local LEFT_, WIDE, y = 14, 272, -54
	local function head(text)
		local t = K.label(f, text, "GameFontNormalSmall")
		t:SetPoint("TOPLEFT", LEFT_, y)
		y = y - 16
	end
	local function row(b, gap)
		b:SetPoint("TOPLEFT", LEFT_, y)
		y = y - (gap or 26)
	end

	head(L["SHOW THE HUD"])
	f.mode = K.choice(f, {
		{ L["While driving"], "auto", L["Up while you're open for business, gone when you close. The usual."] },
		{ L["Always"], "on", L["Up all the time on this character."] },
		{ L["Never"], "off", L["Off on this character. It still counts your rides in the background."] },
	}, LEFT_, y, WIDE, function(v) slash(v) menuSync() end)
	y = y - 26
	local now = K.button(f, L["Show / hide it for now"], WIDE, function() slash("") menuSync() end)
	K.tip(now, L["Show / hide for now"], L["Until you next open or close for business."])
	row(now, 34)

	head(L["LOOK"])
	f.look = K.choice(f, {
		{ L["Dash"], "dash", L["The full one: gauge, lights, chart and the drivers here."] },
		{ L["Glass"], "glass", L["Small and see-through."] },
		{ L["Plain"], "plain", L["The classic one."] },
		{ L["Tablet"], "tablet", L["The main window: the HUD and the map, log or chats in one screen, like a car's display. Compact in its bar goes back."] },
	}, LEFT_, y, WIDE, function(v) slash("look " .. v) menuSync() end)
	y = y - 26
	f.log = K.button(f, "", WIDE, function() slash("log") menuSync() end)
	K.tip(f.log, L["The log"], L["Drivers arriving and leaving, price changes and your riders, beside the HUD."])
	row(f.log, 30)
	local SIDES = {
		{ L["Auto"], "auto", L["Picks a side by where the HUD is on your screen."] }, { L["Left"], "left" }, { L["Right"], "right" },
		{ L["Top"], "top" }, { L["Bottom"], "bottom" },
	}
	head(L["WHERE THE LOG OPENS"])
	f.logSide = K.choice(f, SIDES, LEFT_, y, WIDE, function(v) slash("log side " .. v) menuSync() end)
	y = y - 30
	head(L["WHERE THE MAP OPENS"])
	f.mapSide = K.choice(f, SIDES, LEFT_, y, WIDE, function(v) slash("radar side " .. v) menuSync() end)
	y = y - 30
	head(L["WHERE THE CHATS OPEN"])
	f.chatSide = K.choice(f, SIDES, LEFT_, y, WIDE, function(v) slash("chat side " .. v) menuSync() end)
	y = y - 34

	head(L["SIZE (OR DRAG THE HUD'S CORNER)"])
	f.size = K.choice(f, { { "85%", 0.85 }, { "100%", 1 }, { "125%", 1.25 }, { "150%", 1.5 }, { "200%", 2 } }, LEFT_, y, WIDE,
		function(v) NS.setScale(v) menuSync() end)
	y = y - 34

	head(L["YOUR PRICE WHEN YOU'RE THE ONLY DRIVER HERE"])
	f.solo = K.edit(f, 90)
	f.solo:SetPoint("TOPLEFT", LEFT_, y)
	local gold = K.label(f, "gold")
	gold:SetPoint("LEFT", f.solo, "RIGHT", 6, 0)
	local set = K.button(f, L["Set"], 70, function()
		local v = f.solo:GetText() or ""
		local n = tonumber((v:gsub(",", ".")))
		if n then
			local copper = math.floor(n * 10000 + .5)
			v = math.floor(copper / 10000) .. L["g "] .. math.floor(copper % 10000 / 100) .. "s"
		end
		f.solo:ClearFocus()
		slash("solo " .. v)
		menuSync()
	end)
	set:SetPoint("TOPRIGHT", f, "TOPRIGHT", -LEFT_, y)
	f.solo:SetScript("OnEnterPressed", function() set:Click() end)
	K.tip(set, L["Solo price"], L["What the price button offers when no other driver is at your spot. Your price only changes when you click that button on the HUD."])
	y = y - 34

	head(L["MORE"])
	row(K.button(f, L["Put the HUD back where it started"], WIDE, function() slash("reset") menuSync() end))
	local rd = K.button(f, L["Map: why rides come or don't"], WIDE, function() slash("radar") end)
	K.tip(rd, L["Radar"], L["Opens under the HUD. The middle beats faster the better you do; the words say why it's busy, slow or quiet. /wuhud radar sound switches the coin off."])
	row(rd)
	local dg = K.button(f, L["Diagnose: the last hour, in chat"], WIDE, function() slash("diag") end)
	K.tip(dg, L["Diagnose"], L["Your riders from asking to paid, riders lost, and how this side of Wuber's network is doing, with what to do about it."])
	row(dg)
	f.icon = K.button(f, "", WIDE, function()
		if not icon then return end
		local s = icon.store()
		s.hide = not s.hide or nil
		icon.Sync()
		if s.hide then say(L["Minimap icon hidden. /wuhud menu opens this menu; /wuhud icon brings the icon back."]) end
		menuSync()
	end)
	row(f.icon)
	f.crew = K.button(f, "", WIDE, function() NS.crewSet(WuberHudDB.crewMine and "off" or "on") menuSync() end)
	K.tip(f.crew, L["My crew is all me"], L["For several characters of your own in one crew. Gold a rider pays to any of them counts as yours: gold an hour, stats, the shift's story, free rides and the Companion's history. Set it on the character that leads the crew."])
	row(f.crew)
	f.comp = K.button(f, "", WIDE, function()
		if not NS.companionMenu then return end
		f:Hide()
		NS.companionMenu(true)
	end)
	row(f.comp, 34)

	local foot = K.label(f, L["Reads Wuber. Sends nothing on Wuber's network.\nNot made by the Wuber team."], "GameFontDisableSmall")
	foot:SetPoint("TOPLEFT", LEFT_, y)
	foot:SetWidth(WIDE)
	f:SetHeight(-y + 40)
	f:SetScript("OnShow", menuSync)
end

NS.hudMenuSync = function() menuSync() end
function NS.hudMenu(show)
	if not menu then buildMenu() end
	if show == nil then show = not menu:IsShown() end
	menu:SetShown(show)
end

local function buildIcon()
	icon = K.minimap("WuberHudMinimapButton", "Interface\\Icons\\Spell_Shadow_Twilight", function() return WuberHudDB end, 200,
		function(button)
			if button == "RightButton" then slash("") menuSync() else NS.hudMenu() end
		end,
		function(tt)
			tt:AddLine(L["Wuber HUD"], .35, .9, .45)
			tt:AddLine(L["Left-click: the menu"], 1, 1, 1)
			tt:AddLine(L["Right-click: show / hide the HUD for now"], 1, 1, 1)
			tt:AddLine(L["Drag: move this icon round the minimap"], .7, .7, .7)
		end)
end

---------------------------------------------------------------------------
-- (2.24.0) What each price really gets me at a place. Wuber's Summon me shares close prices evenly, but it names my own price to
-- the rider, and the lists and searches put the cheapest first, so a dearer price can lose riders the button's sum doesn't see.
-- So the HUD measures: each 5-minute block of the share count (WuberHudDB.share) ends with my price in it (if one price held
-- 90 % of it), my rides, everyone's rides here, my open time and everyone's; kept by place, day and price
-- (WuberHudDB.priceShare, 21 days). A price's "share against fair" r = (my rides / all rides) / (my time / everyone's time):
-- 1 is a fair share, 2 twice it. What a price earns, for the same traffic, goes as r x price. Blocks within 10 minutes after
-- I lowered my price are left out (Wuber still ranks a lowered price at the old one for 10 minutes).
-- The price button then goes by it once both prices have MIN_OPEN of my open time and MIN_RIDES rides here.
---------------------------------------------------------------------------
;(function()
local KEEP_DAYS, MIN_OPEN, MIN_RIDES, MIN_BLOCK, SETTLE = 21, 2700, 20, 200, 600
local lastId, lastPlace, lastPrice, settleTill = nil, nil, nil, 0
local function key(place) return place and tostring(W.PlaceLabel and W.PlaceLabel(place) or place) or nil end
local function store()
	if type(WuberHudDB.priceShare) ~= "table" then WuberHudDB.priceShare = {} end
	return WuberHudDB.priceShare
end
local function finish(b, place)
	local mine = b["*me"]
	if type(mine) ~= "table" or (mine.s or 0) < MIN_BLOCK or mine.unsettled or type(mine.ps) ~= "table" then return end
	local sum, top, price = 0, 0, nil
	for p, sec in pairs(mine.ps) do
		sum = sum + sec
		if sec > top then top, price = sec, p end
	end
	if not price or top < sum * 0.9 then return end
	local on, tot, ts = mine.on or 0, 0, 0
	for _, row in pairs(b) do
		if type(row) == "table" then tot, ts = tot + (row.on or 0), ts + (row.s or 0) end
	end
	if ts <= mine.s then return end -- (alone: nothing to share, nothing learned)
	local st, day = store(), date("%Y%m%d")
	local k = key(place)
	st[k] = st[k] or {}
	st[k][day] = st[k][day] or {}
	local e = st[k][day][price]
	if not e then e = { on = 0, tot = 0, s = 0, ts = 0 } st[k][day][price] = e end
	e.on, e.tot, e.s, e.ts = e.on + on, e.tot + tot, e.s + mine.s, e.ts + ts
	-- the oldest days go
	local cut = date("%Y%m%d", time() - KEEP_DAYS * 86400)
	for _, days in pairs(st) do for d in pairs(days) do if d < cut then days[d] = nil end end end
end
function NS.shareBlockDone(db, now, place)
	if lastId and lastId ~= now and lastPlace then
		local b = db.blocks[lastId]
		if b then pcall(finish, b, lastPlace) end
		if b and NS.whatifBlock then pcall(NS.whatifBlock, b, lastPlace, lastId) end -- (2.30.0: kept for What if)
	end
	lastId, lastPlace = now, place
end
function NS.priceSettling(price, t)
	if lastPrice and price < lastPrice then settleTill = t + SETTLE end
	lastPrice = price
	return t < settleTill
end
-- { [price] = { r, s (my open seconds), rides (all rides here then), ok } } for a place
function NS.priceEvidence(place)
	local out = {}
	local days = store()[key(place) or ""]
	if type(days) ~= "table" then return out end
	for _, prices in pairs(days) do
		for price, e in pairs(prices) do
			local o = out[price] or { on = 0, tot = 0, s = 0, ts = 0 }
			o.on, o.tot, o.s, o.ts = o.on + e.on, o.tot + e.tot, o.s + e.s, o.ts + e.ts
			out[price] = o
		end
	end
	for _, o in pairs(out) do
		o.r = (o.tot > 0 and o.ts > 0 and o.s > 0) and (o.on / o.tot) / (o.s / o.ts) or nil
		o.rides = o.tot
		o.ok = o.r ~= nil and o.s >= MIN_OPEN and o.tot >= MIN_RIDES
		o.mine = o.on -- (my own rides at that price: what the figure really rests on)
	end
	return out
end
-- The button's price, judged: m.best stays (and m.evOk) when it earned at least as much as the cheapest's price; it becomes the
-- cheapest's price (m.evMatch) when that earned 5 % more. Not measured yet: as it was, worded "try it".
-- (2.54.0) Is the dearer price a really better than b? "sure": also when both counts of my rides were unlucky by one standard error; "try":
-- 10 % better so far on TRY_RIDES of my rides or more, so it's worth finding out. nil: no.
local TRY_RIDES = 5
function NS.priceBeats(ev, a, b)
	local ea, eb = ev[a], ev[b]
	if not (ea and eb and ea.ok and eb.ok and ea.r and eb.r) or (ea.mine or 0) < TRY_RIDES or (eb.mine or 0) < 1 then return nil end
	local va, vb = ea.r * a, eb.r * b
	if va * (1 - math.sqrt(1 / ea.mine + 1 / eb.mine)) > vb then return "sure", va end
	return va > vb * 1.1 and "try" or nil, va
end
-- The prices between the cheapest's and the top of the shared range (the button's sum gives only those two ends; with everybody at 1 gold
-- it never looked at 1 gold 25). The best one that beats the price judged so far. At such a price already: stay while it does as well.
local function between(m, ev, low)
	local top, cur = tonumber(m.top) or tonumber(m.best), tonumber(m.price)
	local base = ev[low] and ev[low].ok and low or nil
	if not (top and cur and base) then return end
	local pick, how, most
	for p in pairs(ev) do
		if p > low and p <= top then
			local word, v = NS.priceBeats(ev, p, base)
			if word and (not most or v > most) then pick, how, most = p, word, v end
		end
	end
	if cur > low and cur <= top and pick ~= cur and ev[cur] and ev[cur].ok and ev[cur].r and ev[cur].r * cur >= ev[base].r * base
		and not (pick and how == "sure" and most > ev[cur].r * cur * 1.05) then pick, how = cur, "stay" end
	if pick then
		m.best, m.evMatch, m.evHold, m.evOk, m.evPick = pick, nil, nil, true, how
	end
end
function NS.judgePrice(m)
	local ev = NS.priceEvidence(m.place)
	m.ev = ev
	local low, best = tonumber(m.bestFrom), tonumber(m.best)
	if not (low and best) then return end
	local function v(p) local e = ev[p] return e and e.ok and e.r * p or nil end
	local vl, vb = v(low), v(best)
	if best ~= low and vl and vb then
		if vl > vb * 1.05 then m.best, m.evMatch = low, true else m.evOk = true end
	end
	-- (2.27.1) a dearer price measured well under a fair share (as 1 gold 50 at a crowded Stormwind: 0 of 21 rides): the cheapest's
	-- price, without waiting for that one to be measured too
	local eb = ev[best]
	if best ~= low and not m.evOk and not m.evMatch and eb and eb.ok and eb.r and eb.r < 0.8 then m.best, m.evMatch = low, true end
	-- (2.27.1) never a raise on faith: Summon me shares close prices, but the lists and searches show the cheapest first, and a
	-- dearer price lost the rides where it was tried. The button only suggests going up once my own figures say it earned more.
	local cur = tonumber(m.price)
	if not m.evOk and not m.evMatch and cur and m.best > cur then m.best, m.evHold = cur, true end
	between(m, ev, low)
end
-- The tooltip's lines: what each price got me here
function NS.priceTip(m, tip)
	local ev, list = m.ev or NS.priceEvidence(m.place), {}
	for price, e in pairs(ev) do if e.s >= 600 then list[#list + 1] = { price, e } end end
	table.sort(list, function(a, b) return a[1] < b[1] end)
	if #list == 0 then
		tip:AddLine(L["What each price gets you here: not measured yet. The HUD learns it as you drive at different prices (45 minutes at each)."], 0.7, 0.7, 0.7, true)
		tip:AddLine(" ")
		return
	end
	tip:AddLine(L["What each price got you here (21 days)"], 1, 0.82, 0)
	for _, row in ipairs(list) do
		local e = row[2]
		local left = NS.coins(row[1]) .. (L["  (%dh %02dm open)"]):format(math.floor(e.s / 3600), math.floor(e.s % 3600 / 60))
		local right = e.r and ((L["%.1fx a fair share, %d of your rides"]):format(e.r, math.floor((e.mine or 0) + 0.5)) .. (e.ok and "" or L[", still measuring"])) or "-"
		local good = e.ok and e.r and e.r >= 1
		tip:AddDoubleLine(left, right, 0.8, 0.8, 0.8, good and 0.4 or 1, good and 0.9 or (e.ok and 0.6 or 0.8), good and 0.45 or (e.ok and 0.4 or 0.8))
	end
	if m.evPick == "try" and m.price and m.best > m.price then
		tip:AddLine((L["%s looks better so far, but on few rides. Try it for an hour: if it doesn't hold up, the button brings you back."]):format(NS.coins(m.best)), 1, 0.82, 0.3, true)
	elseif m.evMatch then
		tip:AddLine(L["Here the cheapest's price earned you more than a dearer one: the button sets it."], 0.4, 0.9, 0.45, true)
	elseif m.evOk then
		tip:AddLine(L["The dearer price earned you as much or more here: the button sets it."], 0.4, 0.9, 0.45, true)
	end
	tip:AddLine(" ")
end
end)()

---------------------------------------------------------------------------
-- (2.22.0) The shift story: when you click Stop driving, your shift as a few screens, one after another (like a year in
--   review). (2.23.0) One painted scene the camera moves over, screen by screen: a portal turning on Azeroth's sea and riders
--   pulled into it, your own character live on the cliff, the gryphons (wyverns for the Horde) who lost the fares, and the
--   other places as islands on the horizon. Riders first, gold after; a title at the end. Our own music (Media/st_music_*.ogg),
--   looped; Music/Muted on the window. Tap to go on, the left side to go back, X or Escape to close.
--   /wuhud story plays the last one again, /wuhud story demo shows one made up, /wuhud story off stops it popping up,
--   /wuhud story music off plays it without music.
-- It waits for Wuber's own shift summary: it plays once Wuber's window is closed (or isn't on the Drive tab), never in a fight.
-- The figures: rides, gold, tips and open time are Wuber's own (DR.ShiftSummary); what the HUD noted while you drove
-- (WuberHudDB.shiftNow) adds each ride's price, the suggested and the cheapest price then, and who left without paying.
-- The what-ifs are estimates and say so ("~"): the price one counts each ride at the price the HUD suggested then (it said
-- "same rides"), less the extra rides a lower price won over your fair share; the place one is the gold an hour one driver
-- gets at each place the HUD watched (Wuber Market's way, with you as one more driver).
-- Saved: WuberHudDB.shifts (the last 30, for "your usual"), WuberHudDB.lastStory (to play again).
---------------------------------------------------------------------------
;(function()
local MEDIA = "Interface\\AddOns\\WuberHud\\Media\\"
local FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
local SW, SH, SCREEN_FOR, KEEP_SHIFTS = 380, 580, 7, 30
local function db() return type(WuberHudDB) == "table" and WuberHudDB or nil end
local function goldOf(c) return math.floor((tonumber(c) or 0) / 10000 + 0.5) end
local function commas(n)
	local s = tostring(math.floor(n + 0.5))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (out:gsub("^,", ""))
end
local function goldWords(c)
	c = tonumber(c) or 0
	local g = c / 10000
	if g >= 10 then return commas(g) .. L[" gold"] end
	if g >= 1 then return ("%.1f gold"):format(g) end
	return math.floor(c / 100 + 0.5) .. L[" silver"]
end
local function placeName(p) return p and tostring(W.PlaceLabel and W.PlaceLabel(p) or p) or nil end
local function key(n) return n and W.Key and W.Key(n) or n end
local function hoursText(sec)
	local m = math.floor((sec or 0) / 60 + 0.5)
	if m < 60 then return m .. L[" min"] end
	return (L["%dh %02dm"]):format(math.floor(m / 60), m % 60)
end

---------------------------------------------------------------------------
-- What the HUD notes while you drive
---------------------------------------------------------------------------
local function shiftNow()
	local d = db()
	if not d then return nil end
	if type(d.shiftNow) ~= "table" then d.shiftNow = nil end
	return d.shiftNow
end
local function newShift()
	local d = db()
	d.shiftNow = { start = time(), seen = time(), open = 0, below = 0, above = 0, under = 0, atTop = 0, places = {},
		rides = {}, unpaid = {}, baller = 0 }
	return d.shiftNow
end
local function onShift() -- open, full or paused
	local m = NS.model
	return type(m) == "table" and m.status ~= nil and m.status ~= "OFF"
end

local ticker = CreateFrame("Frame")
local wait = 0
ticker:SetScript("OnUpdate", function(_, dt)
	wait = wait - dt
	if wait > 0 then return end
	wait = 10
	if not db() or not onShift() then return end
	local s, t = shiftNow(), time()
	if not s or s.done or t - (s.seen or 0) > 600 then s = newShift() end -- (a long gap: the game was shut; a new shift)
	-- (2.28.4) follow Wuber's own shift: when it starts a fresh one (closed and opened again, or back after more than 2 minutes
	-- away), so does the HUD, keeping only the rides since then; the story then counts the same shift as Wuber's summary
	local sh = W.db and W.db.drive and W.db.drive.log and W.db.drive.log.shift
	local ws = type(sh) == "table" and tonumber(sh.start) or nil
	if ws and ws > (s.start or 0) + 60 and ws ~= s.wuberStart then
		local keep = {}
		for _, r in ipairs(s.rides or {}) do if (r.t or 0) >= ws then keep[#keep + 1] = r end end
		s = newShift()
		s.start, s.rides = ws, keep
	end
	s.wuberStart = ws or s.wuberStart
	s.seen = t
	local m = NS.model
	if m.status ~= "OPEN" and m.status ~= "FULL" then return end
	s.open = s.open + 10
	local p = placeName(m.place)
	if p then s.places[p] = (s.places[p] or 0) + 10 end
	local ask, best = tonumber(m.price), not m.solo and tonumber(m.best) or nil
	if ask and best then
		if ask < best then s.below = s.below + 10 elseif ask > (tonumber(m.top) or best) then s.above = s.above + 10 else s.atTop = s.atTop + 10 end
	end
	if ask and tonumber(m.lowest) and ask < tonumber(m.lowest) then s.under = s.under + 10 end
end)

W.Listen("DRIVE_PAID", function(name, copper, tip, _, mine, _, price, c)
	if not NS.ours(mine) or not db() then return end
	copper = tonumber(copper) or 0
	if copper <= 0 then return end
	local s = shiftNow()
	if not s or s.done and time() - (s.endAt or 0) > 900 then return end -- (the last riders still pay for 15 min after closing)
	local m = NS.model or {}
	s.rides[#s.rides + 1] = { t = time(), c = copper, tip = tonumber(tip) or 0, n = name, k = key(name), paid = tonumber(price),
		ask = tonumber(m.price), best = not m.solo and tonumber(m.best) or nil, top = tonumber(m.top), low = tonumber(m.lowest), evOk = m.evOk or nil,
		baller = type(c) == "table" and c.baller and true or nil, crew = mine == false or nil }
	if #s.rides > 600 then table.remove(s.rides, 1) end
	if s.unpaid[key(name) or ""] then s.unpaid[key(name)] = nil end
end)
W.Listen("DRIVE_REMOVED", function(c, why)
	if type(c) ~= "table" or c.crewRide or not db() then return end
	if c.state ~= "arrived" or not (why == "left" or why == "missing") then return end -- (summoned, landed, gone: no fare)
	local s = shiftNow()
	if s and not s.done and c.key then s.unpaid[c.key] = c.name or c.key end
end)
W.Listen("DRIVE_BALLER", function()
	local s = shiftNow()
	if s and not s.done then s.baller = (s.baller or 0) + 1 end
end)

---------------------------------------------------------------------------
-- The story: the figures, then the screens
---------------------------------------------------------------------------
local function usual(shifts)
	local sum, n, top = 0, 0, 0
	for i = #shifts, math.max(1, #shifts - 9), -1 do
		local h = shifts[i]
		if (h.open or 0) >= 1800 and (h.rate or 0) > 0 then sum, n = sum + h.rate, n + 1 end
	end
	for _, h in ipairs(shifts) do if (h.open or 0) >= 1800 and (h.rate or 0) > top then top = h.rate end end
	return n > 0 and sum / n or nil, n, top
end

-- names that paid me before this shift (Wuber's ride log): for first-time riders
local function knownBefore(start)
	local out = {}
	NS.rideLines(function(line)
		local at, _, name = line:match("^(%d+),(%-?%d+),([^,]*)")
		at = tonumber(at)
		if at and at < start and name and name ~= "" then out[key(name)] = true end
	end)
	return out
end

local function build(sum, s, demo)
	sum = type(sum) == "table" and sum or {}
	s = type(s) == "table" and s or { rides = {}, unpaid = {}, places = {}, open = 0, below = 0, above = 0, under = 0, atTop = 0 }
	local start = tonumber(sum.start) or s.start or time()
	-- (2.28.4) only this shift's rides (Wuber's start and stop), whatever the HUD noted before it
	if not demo and tonumber(sum.start) then
		local stop, mine = (tonumber(sum.stop) or time()) + 900, {}
		for _, r in ipairs(s.rides or {}) do if (r.t or 0) >= start and (r.t or 0) <= stop then mine[#mine + 1] = r end end
		s = setmetatable({ rides = mine }, { __index = s })
	end
	local open = tonumber(sum.open) or s.open or 0
	local hours = math.max(open, 60) / 3600
	local rides, copper = tonumber(sum.rides) or #s.rides, tonumber(sum.copper) or 0
	if copper == 0 then for _, r in ipairs(s.rides) do copper = copper + r.c end end
	local crewRides, crewCopper = tonumber(sum.crewRides) or 0, tonumber(sum.crewCopper) or 0
	local rate = copper / hours
	local d = db() or {}
	d.shifts = type(d.shifts) == "table" and d.shifts or {}
	local avg, n, top = usual(d.shifts)
	local mood = "good"
	if avg then
		if rate >= avg * 1.15 then mood = "great" elseif rate < avg * 0.8 then mood = "slow" end
	elseif rides >= 15 or rate >= 300000 then mood = "great" elseif rides < 4 then mood = "slow" end
	local record = n >= 3 and rate > top and open >= 1800
	local place, most = nil, 0
	for p, sec in pairs(s.places or {}) do if sec > most then place, most = p, sec end end
	place = place or placeName(NS.model and NS.model.place) or L["your spot"]
	local horde = (s.faction or (UnitFactionGroup and UnitFactionGroup("player"))) == "Horde"

	-- the riders
	local before = demo and {} or knownBefore(start)
	local tips, tipSum, bigTip, bigWho, firsts, back, seen, distinct = 0, tonumber(sum.tips) or 0, 0, nil, 0, 0, {}, 0
	local ballers = s.baller or 0
	for _, r in ipairs(s.rides) do
		if r.tip > 0 then
			tips = tips + 1
			if r.tip > bigTip then bigTip, bigWho = r.tip, r.n end
		end
		if r.baller then ballers = math.max(ballers, 1) end
		if r.k and not seen[r.k] then
			seen[r.k], distinct = true, distinct + 1
			if before[r.k] then back = back + 1 else firsts = firsts + 1 end
		end
	end
	if demo then firsts, back = s.firsts or 0, s.back or 0 end
	local all = tipSum == 0 -- (Wuber's tips are only those paid to this character)
	for _, r in ipairs(s.rides) do if all or r.crew then tipSum = tipSum + r.tip end end
	local unpaid = 0
	for _ in pairs(s.unpaid or {}) do unpaid = unpaid + 1 end
	local bestHour = tonumber(sum.bestHour)
	local function hourName(h) return ((h % 12 == 0) and 12 or h % 12) .. (h < 12 and L[" am"] or L[" pm"]) end

	local screens = {}
	local function add(t) screens[#screens + 1] = t end

	-- 1. hello: the whole scene
	add({ kind = "hello", mood = mood, cam = { 800, 640, 0.92 }, eyebrow = date("%A %d %B", start), big = hoursText(open),
		lines = { L["open in "] .. place .. ".", mood == "great" and L["What a shift. Let's look back."] or mood == "slow" and L["A quieter one. Here's how it went."] or L["Here's how your shift went."] } })

	-- 2. the riders pulled through the portal
	add({ kind = "riders", mood = mood, cam = { 820, 760, 1.7 }, eyebrow = L["This shift you summoned"], count = rides, suffix = rides == 1 and L[" rider"] or L[" riders"],
		star = bestHour and open >= 5400 and (L["Best hour "] .. hourName(bestHour) .. L[" to "] .. hourName((bestHour + 1) % 24)) or nil,
		lines = { L["to "] .. place .. (distinct > 0 and (": " .. distinct .. L[" different "] .. (distinct == 1 and "person," or "people,")) or "."),
			(not demo and distinct > 0 or demo) and (firsts > 0 and (firsts .. L[" of them for the first time."]) or L["all of them riders you'd had before."]) or nil } })

	-- 3. the gag: the flights the gryphons (or wyverns) didn't get
	add({ kind = "gag", mood = mood == "slow" and "good" or mood, cam = { 960, 420, 1.15 }, eyebrow = L["That's"], count = rides, suffix = rides == 1 and L[" flight"] or L[" flights"],
		lines = { L["the "] .. (horde and "wyverns" or "gryphons") .. L[" didn't get."], horde and L["Sorry, Wyv."] or L["Sorry, Gryph."] } })

	-- 4. the riders: tips, regulars, BALLER, who didn't pay
	local rows = {}
	if tips > 0 then rows[#rows + 1] = { L["Tipped you"], tips, tips .. " · " .. goldWords(tipSum) } end
	if back > 0 then rows[#rows + 1] = { L["Came back"], back, tostring(back) } end
	if firsts > 0 then rows[#rows + 1] = { L["First ride with you"], firsts, tostring(firsts) } end
	if ballers > 0 then rows[#rows + 1] = { L["Went BALLER"], ballers, ballers .. "x" } end
	if unpaid > 0 then rows[#rows + 1] = { L["Didn't pay"], unpaid, tostring(unpaid), bad = true } end
	if #rows > 0 then
		add({ kind = "thanks", mood = tips >= 3 and "great" or unpaid > tips and "slow" or "good", cam = { 820, 510, 0.95 }, top = true,
			eyebrow = L["Your riders"], big = tips > 0 and (tips .. (tips == 1 and L[" tip"] or L[" tips"])) or (distinct .. (distinct == 1 and L[" rider"] or L[" riders"])),
			lines = { bigTip > 0 and (L["Biggest: "] .. goldWords(bigTip) .. L[" from "] .. (tostring(bigWho or L["a rider"]):gsub("%-.*$", "")) .. ".") or L["Nobody tipped this time."] },
			rows = rows })
	end

	-- 4b. (2.33.0) giving back: the free rides given this shift (the HUD's, and any given with Wuber's own button), and the riders of the shift
	local gifts, giftWorth, giftSeen = 0, 0, {}
	local stopAt = (tonumber(sum.stop) or time()) + 900
	local gd = type(d.gifts) == "table" and d.gifts or {}
	for _, e in ipairs(type(gd.given) == "table" and gd.given or {}) do
		if (e.t or 0) >= start and (e.t or 0) <= stopAt then
			gifts, giftWorth = gifts + 1, giftWorth + (tonumber(e.worth) or 0)
			giftSeen[key(e.name) or ""] = true
		end
	end
	local avgFare = rides > 0 and copper / rides or 10000
	local DRv = W.Drive
	if not demo and type(DRv) == "table" and type(DRv.Customers) == "function" then
		local ok, list = pcall(DRv.Customers)
		for _, c in ipairs(ok and type(list) == "table" and list or {}) do
			local gt = tonumber(c.gift)
			if gt and gt >= start and gt <= stopAt and not giftSeen[c.key] then gifts, giftWorth = gifts + 1, giftWorth + avgFare end
		end
	end
	local picks = (not demo and NS.lastPicks and time() - (NS.lastPicks.at or 0) < 60) and NS.lastPicks.names or {}
	if demo then gifts, giftWorth, picks = 4, 40000, { "Pissy", "Manna" } end
	if gifts > 0 or #picks > 0 then
		local grows = {}
		if gifts > 0 then grows[#grows + 1] = { L["Free rides given"], gifts, tostring(gifts) } end
		if giftWorth > 0 then grows[#grows + 1] = { L["Kept in riders' pockets"], gifts, goldWords(giftWorth) } end
		if #picks > 0 then grows[#grows + 1] = { L["Riders of the shift"], #picks, table.concat(picks, ", ") } end
		add({ kind = "thanks", mood = "great", cam = { 820, 510, 0.95 }, top = true, eyebrow = L["Giving back"],
			big = gifts > 0 and (gifts .. (gifts == 1 and L[" free ride"] or L[" free rides"])) or L["Thank-yous"],
			lines = { gifts > 0 and L["Real players, travelling on you. That's what it's about."] or (L["Your next free rides go to "] .. table.concat(picks, ", ") .. ".") },
			rows = grows })
	end

	-- 5. the gold
	local vs = avg and (rate / avg - 1) or nil
	add({ kind = "gold", mood = record and "great" or mood, cam = { 820, 800, 1.3 }, eyebrow = L["Your riders paid you"], count = goldOf(copper), suffix = L[" gold"],
		star = record and L["Your best gold an hour yet"] or nil, confetti = record,
		lines = { goldWords(rate) .. L[" an hour"] .. (vs and (vs >= 0.05 and (", " .. math.floor(vs * 100 + 0.5) .. L["% above your usual."])
			or vs <= -0.05 and (", " .. math.floor(-vs * 100 + 0.5) .. L["% under your usual."]) or L[", right on your usual."]) or "."),
			crewRides > 0 and (L["Your crew: "] .. crewRides .. L[" rides, "] .. goldWords(crewCopper) .. ".") or nil } })

	-- 6. the price
	local lost, under, extra, overSec = 0, 0, 0, s.above or 0
	for _, r in ipairs(s.rides) do
		local ask = r.ask or r.paid
		if ask and r.best and r.evOk and ask < r.best then lost = lost + (r.best - ask) end
		if ask and r.low and ask < r.low then under = under + 1 end
	end
	local share = NS.model and (NS.model.shareHour or NS.model.share)
	local fair = share and tonumber(share.fair) and tonumber(share.total) and share.fair * share.total or nil
	local avgFare = rides > 0 and copper / rides or 0
	if fair and share.mine then extra = share.mine - fair end
	local onTop = (s.atTop or 0) / math.max(1, s.open or open)
	if demo then lost, under, extra, onTop, overSec = s.dLost or 0, s.dUnder or 0, s.dExtra or 0, s.dTop or 0, 0 end
	if lost >= 10000 or overSec >= 900 or onTop > 0.05 then
		local sc = { kind = "price", cam = { 700, 720, 1.1 }, eyebrow = L["Your price"] }
		if lost >= 10000 then
			local won = extra >= 1 and math.floor(extra + 0.5) or 0
			local net = won * avgFare - lost
			sc.mood, sc.count, sc.suffix, sc.prefix = net >= 0 and "good" or "slow", goldOf(lost), L[" gold"], "~"
			sc.lines = { L["more at the dearer price that earned you more here."],
				won > 0 and (L["Your lower price won ~"] .. won .. L[" extra rides, so it "] .. (net >= 0 and "gained" or "cost") .. " ~" .. goldWords(math.abs(net)) .. L[" overall."])
					or L["It said you'd have had the same rides."] }
			sc.rows = { { L["What you earned"], copper, goldWords(copper) }, { L["At the suggested price"], copper + lost, "~" .. goldWords(copper + lost), good = true } }
		elseif overSec >= 900 and extra <= -1 then
			local miss = math.floor(-extra + 0.5)
			sc.mood, sc.count, sc.suffix, sc.prefix = "slow", miss, miss == 1 and L[" ride"] or L[" rides"], "~"
			sc.lines = { L["missed while above the top price,"], L["about "] .. goldWords(miss * avgFare) .. L[" left with other drivers."] }
		else
			sc.mood, sc.big = "great", math.floor(onTop * 100 + 0.5) .. "%"
			sc.lines = { L["of your shift at the top price:"], L["the most riders would still share."] }
		end
		add(sc)
	end

	-- 7. the place: the islands on the horizon are the other places
	local list = NS.model and NS.model.places and NS.model.places.list or {}
	if demo then list = s.dPlaces or {} end
	local better = {}
	for _, row in ipairs(list) do if not row.here and not row.few and (row.each or 0) > 0 then better[#better + 1] = row end end
	table.sort(better, function(a, b) return a.each > b.each end)
	if #better > 0 then
		local isles = {}
		for i = 1, math.min(4, #better) do isles[i] = { placeName(better[i].place), "~" .. goldWords(better[i].each) .. "/h", better[i].each > rate * 1.1 } end
		local b = better[1]
		local gain = (b.each - rate) * hours
		local sc = { kind = "isles", cam = { 800, 700, 1.0 }, eyebrow = L["Your place"], isles = isles, here = { place, goldWords(rate) .. "/h" } }
		if gain >= 20000 and b.each > rate * 1.1 then
			sc.mood, sc.count, sc.suffix, sc.prefix = "good", goldOf(gain), L[" gold"], "~"
			sc.lines = { L["more at "] .. placeName(b.place) .. L[", from the traffic"], L["the HUD saw there. Worth a look next shift."] }
		else
			sc.mood, sc.big = "great", place
			sc.lines = { L["was the place to be: no place the"], L["HUD watched paid more an hour."] }
		end
		add(sc)
	end

	-- 8. the title
	local title, why
	if record then title, why = L["Record Breaker"], L["Your best gold an hour yet"]
	elseif gifts >= 5 then title, why = L["Community Hero"], gifts .. L[" free rides given"] -- (2.33.0)
	elseif tips >= 5 then title, why = L["Tip Magnet"], tips .. L[" riders tipped you"]
	elseif back >= 5 and back >= firsts then title, why = L["Regulars' Favourite"], back .. L[" riders came back to you"]
	elseif firsts >= 10 then title, why = L["Crowd Puller"], firsts .. L[" riders tried you for the first time"]
	elseif rides / hours >= 12 then title, why = L["Rush Hour Hero"], (L["%.0f rides an hour"]):format(rides / hours)
	elseif bestHour and (bestHour >= 22 or bestHour < 5) then title, why = L["Night Owl"], L["Your best hour was after dark"]
	elseif onTop >= 0.7 then title, why = L["Price Master"], math.floor(onTop * 100 + 0.5) .. L["% of your shift at the top price"]
	elseif mood == "great" then title, why = L["Portal Pro"], rides .. L[" riders summoned"]
	elseif mood == "slow" then title, why = L["Calm Keeper"], L["Every portal counts"]
	else title, why = L["Steady Summoner"], rides .. L[" riders summoned"] end
	add({ kind = "finale", mood = mood, cam = { 330, 690, 1.55 }, final = true, title = title, why = why, confetti = mood == "great",
		lines = { goldWords(copper) .. "  ·  " .. rides .. L[" rides"] .. (tips > 0 and ("  ·  " .. tips .. (tips == 1 and L[" tip"] or L[" tips"])) or "") .. (gifts > 0 and ("  ·  " .. gifts .. L[" free"]) or "") } })

	return { at = time(), mood = mood, screens = screens, copper = copper, rides = rides, open = open, rate = rate, place = place, horde = horde, v = 2 }
end

---------------------------------------------------------------------------
-- The player: one painted scene (Media/st_world: sky, sea, the islands, the cliff) that the camera moves over, screen by
-- screen; on it the portal turning, riders pulled in, gryphons (wyverns for the Horde) on their old routes, and your own
-- character, live, on the cliff. The words sit over it, Tesla-style.
---------------------------------------------------------------------------
local WW, WH, HOR, VX, VY = 1600, 1200, 744, 820, 846 -- the world, the horizon, the portal
local ISLES = { { "Ironforge", 230, 70 }, { "Darnassus", 560, 40 }, { "Booty Bay", 980, 34 }, { "Orgrimmar", 1390, 60 } }
local MUSIC_FILE = { great = MEDIA .. "st_music_great.ogg", calm = MEDIA .. "st_music_calm.ogg" }
local MUSIC_LEN = { great = 36.9, calm = 58.1 }
local TINT = { great = { 1, 0.62, 0.3, 0.1 }, good = { 0.5, 0.4, 1, 0.06 }, slow = { 0.25, 0.35, 0.55, 0.28 } }
local RIDERS = { great = 26, good = 18, slow = 9 }
local SPIN = { great = 1.2, good = 0.8, slow = 0.4 }

local frame, story, idx, t0, camFrom, musicHandle, musicTill, musicKind, gagAt
local clock, castAt, counted, revealed = 0, 0, nil, nil
local function fs(parent, size, justify, flags)
	local f = parent:CreateFontString(nil, "OVERLAY")
	f:SetFont(FONT, size, flags or "")
	f:SetJustifyH(justify or "LEFT")
	f:SetShadowOffset(1, -1)
	f:SetShadowColor(0, 0, 0, 0.7)
	f:SetWordWrap(false)
	return f
end
local function sound(kind)
	local S = SOUNDKIT or {}
	local id = kind == "coin" and (S.LOOT_WINDOW_COIN_SOUND or 120) or kind == "win" and (S.LEVELUPSOUND or 888)
		or kind == "zap" and (S.IG_ABILITY_ICON_DROP or 838) or (S.IG_QUEST_LIST_OPEN or 875)
	pcall(PlaySound, id, "SFX")
end
local function ease(x) x = math.max(0, math.min(1, x)) return 1 - (1 - x) ^ 3 end
local function easeIO(x) x = math.max(0, math.min(1, x)) return x < 0.5 and 4 * x * x * x or 1 - (-2 * x + 2) ^ 3 / 2 end

local function musicStop()
	if musicHandle then pcall(StopSound, musicHandle, 500) end
	musicHandle, musicTill, musicKind = nil, nil, nil
end
local function musicStart(kind)
	musicStop()
	local d = db()
	if not d or d.storyMusic == false then return end
	local ok, will, h = pcall(PlaySoundFile, MUSIC_FILE[kind], "Master")
	if ok and will then musicHandle, musicTill, musicKind = h, GetTime() + MUSIC_LEN[kind] - 0.05, kind end
end

local function stop() if frame then frame:Hide() end end

-- a texture in the world, at world x, y (its centre) and size
local function wtex(parent, file, layer, sub, add)
	local t = parent:CreateTexture(nil, layer or "ARTWORK", nil, sub or 0)
	t:SetTexture(MEDIA .. file)
	if add then t:SetBlendMode("ADD") end
	return t
end
local function at(t, x, y, w, h)
	t:ClearAllPoints()
	t:SetPoint("CENTER", frame.scene, "TOPLEFT", x, -y)
	t:SetSize(w, h or w)
end

local function make()
	local f = CreateFrame("Frame", "WuberHudStory", UIParent)
	frame = f
	f:SetSize(SW, SH)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetClampedToScreen(true)
	f:EnableMouse(true)
	f:SetMovable(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	f:Hide()
	tinsert(UISpecialFrames, "WuberHudStory") -- (Escape closes it)
	local shadow = f:CreateTexture(nil, "BACKGROUND", nil, -8)
	shadow:SetPoint("TOPLEFT", -16, 16)
	shadow:SetPoint("BOTTOMRIGHT", 16, -16)
	shadow:SetTexture(MEDIA .. "tb_shadow")
	shadow:SetVertexColor(0, 0, 0, 0.85)
	local back = f:CreateTexture(nil, "BACKGROUND", nil, -7)
	back:SetAllPoints()
	back:SetColorTexture(0.02, 0.03, 0.06, 1)

	-- the window onto the world
	local clip = CreateFrame("Frame", nil, f)
	clip:SetAllPoints()
	if clip.SetClipsChildren then clip:SetClipsChildren(true) end
	f.clip = clip
	local scene = CreateFrame("Frame", nil, clip)
	scene:SetSize(WW, WH)
	f.scene = scene
	local world = scene:CreateTexture(nil, "BACKGROUND")
	world:SetTexture(MEDIA .. "st_world")
	world:SetTexCoord(0, 1, 0, 0.75)
	world:SetPoint("TOPLEFT")
	world:SetSize(WW, WH)
	-- the portal
	f.glow = wtex(scene, "st_glow", "BORDER", 0, true)
	f.beam = wtex(scene, "st_beam", "BORDER", 1, true)
	f.v2 = wtex(scene, "st_vortex2", "ARTWORK", 0, true)
	f.v1 = wtex(scene, "st_vortex", "ARTWORK", 1, true)
	f.core = wtex(scene, "st_glow", "ARTWORK", 2, true)
	f.glow:SetVertexColor(0.55, 0.35, 1, 0.6)
	f.beam:SetVertexColor(0.75, 0.63, 1, 0.9)
	f.core:SetVertexColor(0.9, 0.86, 1, 0.95)
	-- (2.41.1) the whirlpool lies flat on the sea and turns like one (its picture spins inside the flat oval, as on the Traffic pads),
	-- and softer, so the words stay the thing you read
	f.v2:SetTexture(MEDIA .. "st_vortex2", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	f.v1:SetTexture(MEDIA .. "st_vortex", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	f.v1:SetAlpha(0.55)
	f.v2:SetAlpha(0.4)
	-- the riders
	f.riders = {}
	for i = 1, 26 do
		local r = wtex(scene, "st_rider", "ARTWORK", 3)
		r:SetVertexColor(i % 5 == 0 and 0.6 or 1, i % 5 == 0 and 1 or 0.93, i % 5 == 0 and 0.68 or 0.7)
		f.riders[i] = r
	end
	-- the flyers on their old route, one for the gag
	f.flyers = {}
	for i = 1, 3 do
		local g = wtex(scene, "st_gryphon", "ARTWORK", 2)
		g:SetVertexColor(0.1, 0.09, 0.16, 1)
		f.flyers[i] = g
	end
	f.bolt = {}
	for i = 1, 14 do
		local b = wtex(scene, "st_glow", "OVERLAY", 1, true)
		b:SetVertexColor(0.7, 0.4, 1, 1)
		b:Hide()
		f.bolt[i] = b
	end
	f.flash = wtex(scene, "st_glow", "OVERLAY", 2, true)
	f.flash:SetVertexColor(0.8, 0.55, 1, 1)
	f.feathers, f.dizzy = {}, {}
	for i = 1, 16 do
		local fe = wtex(scene, "st_feather", "OVERLAY", 3)
		fe:SetVertexColor(0.95, 0.9, 0.82, 1)
		fe:Hide()
		f.feathers[i] = { t = fe }
	end
	for i = 1, 3 do
		local st = wtex(scene, "tb_star", "OVERLAY", 4)
		st:SetVertexColor(1, 0.85, 0.4, 1)
		st:Hide()
		f.dizzy[i] = st
	end
	-- the islands' labels and mine over the portal
	f.isles = {}
	for i, isle in ipairs(ISLES) do
		local l = CreateFrame("Frame", nil, scene)
		l:SetSize(170, 52)
		l:SetPoint("CENTER", scene, "TOPLEFT", isle[2], -(HOR - isle[3] - 40))
		l.bg = l:CreateTexture(nil, "BACKGROUND")
		l.bg:SetAllPoints()
		l.bg:SetColorTexture(0, 0, 0, 0.6)
		l.stem = l:CreateTexture(nil, "BACKGROUND")
		l.stem:SetColorTexture(1, 1, 1, 0.45)
		l.stem:SetSize(2, 22)
		l.stem:SetPoint("TOP", l, "BOTTOM", 0, 0)
		l.name = fs(l, 20, "CENTER", "")
		l.name:SetPoint("TOP", 0, -6)
		l.val = fs(l, 18, "CENTER")
		l.val:SetPoint("BOTTOM", 0, 6)
		l:Hide()
		f.isles[i] = l
	end
	local me = CreateFrame("Frame", nil, scene)
	me:SetSize(200, 56)
	me:SetPoint("CENTER", scene, "TOPLEFT", VX, -(VY - 140))
	me.bg = me:CreateTexture(nil, "BACKGROUND")
	me.bg:SetAllPoints()
	me.bg:SetColorTexture(1, 0.82, 0.35, 0.92)
	me.name = fs(me, 20, "CENTER")
	me.name:SetPoint("TOP", 0, -6)
	me.name:SetTextColor(0.12, 0.08, 0.02)
	me.name:SetShadowOffset(0, 0)
	me.val = fs(me, 18, "CENTER")
	me.val:SetPoint("BOTTOM", 0, 6)
	me.val:SetTextColor(0.16, 0.11, 0.04)
	me.val:SetShadowOffset(0, 0)
	me:Hide()
	f.me = me
	-- your character, live, on the cliff
	local ok, model = pcall(CreateFrame, "PlayerModel", nil, scene)
	if ok and model then
		model:SetSize(170, 220)
		model:SetPoint("CENTER", scene, "TOPLEFT", 250, -592)
		f.model = model
	end
	f.halo = wtex(scene, "st_glow", "BORDER", 2, true)
	f.halo:SetVertexColor(0.6, 0.35, 1, 0.45)
	at(f.halo, 255, 640, 300, 300)

	-- over the world: the mood's tint, the shades behind the words, the finale's dark and glow
	f.tint = clip:CreateTexture(nil, "OVERLAY", nil, 0)
	f.tint:SetAllPoints()
	f.tint:SetColorTexture(1, 1, 1, 0)
	local ui = CreateFrame("Frame", nil, f)
	ui:SetAllPoints()
	ui:SetFrameLevel(scene:GetFrameLevel() + 20)
	f.ui = ui
	f.dark = ui:CreateTexture(nil, "BACKGROUND", nil, 0)
	f.dark:SetAllPoints()
	f.dark:SetColorTexture(0.02, 0.015, 0.04, 0)
	f.shadeB = ui:CreateTexture(nil, "BACKGROUND", nil, 1)
	f.shadeB:SetTexture(MEDIA .. "st_shade")
	f.shadeB:SetPoint("BOTTOMLEFT")
	f.shadeB:SetPoint("BOTTOMRIGHT")
	f.shadeB:SetHeight(SH * 0.55)
	f.shadeT = ui:CreateTexture(nil, "BACKGROUND", nil, 1)
	f.shadeT:SetTexture(MEDIA .. "st_shade")
	f.shadeT:SetTexCoord(0, 1, 1, 0)
	f.shadeT:SetPoint("TOPLEFT")
	f.shadeT:SetPoint("TOPRIGHT")
	f.shadeT:SetHeight(150)
	f.shadeT:SetAlpha(0.7)
	-- (2.41.3) on the screens with their words at the top, a deeper shade behind them (like the dark band behind film subtitles)
	f.dimT = ui:CreateTexture(nil, "BACKGROUND", nil, 0)
	f.dimT:SetColorTexture(0.01, 0.008, 0.03, 1)
	f.dimT:SetPoint("TOPLEFT")
	f.dimT:SetPoint("TOPRIGHT")
	f.dimT:SetAlpha(0)
	f.topMix = 0
	f.badgeGlow = ui:CreateTexture(nil, "BORDER")
	f.badgeGlow:SetTexture(MEDIA .. "st_glow")
	f.badgeGlow:SetBlendMode("ADD")
	f.badgeGlow:SetVertexColor(1, 0.6, 0.25, 0.8)
	f.badgeGlow:SetSize(360, 360)
	f.badgeGlow:SetPoint("CENTER", 0, 110)
	f.badge = ui:CreateTexture(nil, "ARTWORK")
	f.badge:SetTexture(MEDIA .. "st_vortex")
	f.badge:SetBlendMode("ADD")
	f.badge:SetVertexColor(1, 0.78, 0.42, 1)
	f.badge:SetSize(150, 150)
	f.badge:SetPoint("CENTER", 0, 110)
	f.sparks = {}
	for i = 1, 24 do
		local s = ui:CreateTexture(nil, "ARTWORK", nil, 2)
		s:SetTexture(MEDIA .. "tb_star")
		s:SetBlendMode("ADD")
		s:Hide()
		f.sparks[i] = { t = s }
	end

	-- the chrome: a title, sound and close, the progress rail on the left (as Tesla's)
	f.head = fs(ui, 15, "CENTER", "")
	f.head:SetPoint("TOP", 0, -24)
	f.head:SetText(L["Your shift"])
	local function chip(x, label, fn, w)
		local b = CreateFrame("Button", nil, ui)
		b:SetSize(w or 32, 32)
		b:SetPoint("TOPRIGHT", x, -16)
		b.bg = b:CreateTexture(nil, "BACKGROUND")
		b.bg:SetAllPoints()
		b.bg:SetColorTexture(1, 1, 1, 0.14)
		b.t = fs(b, 13, "CENTER", "")
		b.t:SetPoint("CENTER")
		b.t:SetText(label)
		b:SetScript("OnClick", fn)
		b:SetScript("OnEnter", function() b.bg:SetColorTexture(1, 1, 1, 0.26) end)
		b:SetScript("OnLeave", function() b.bg:SetColorTexture(1, 1, 1, 0.14) end)
		b:SetFrameLevel(ui:GetFrameLevel() + 6)
		return b
	end
	f.close = chip(-14, "X", stop)
	f.mute = chip(-52, "", function()
		local d = db()
		if not d then return end
		if d.storyMusic == false then
			d.storyMusic = nil
			musicStart(story and story.mood == "slow" and "calm" or "great")
		else
			d.storyMusic = false
			musicStop()
		end
		NS.storyMuteLabel()
	end, 62)
	f.rail = {}
	-- the words
	f.star = fs(ui, 14, "LEFT", "")
	f.eyebrow = fs(ui, 15, "LEFT")
	f.big = fs(ui, 50, "LEFT", "")
	f.lines = { fs(ui, 15, "LEFT"), fs(ui, 15, "LEFT") }
	for _, l in ipairs(f.lines) do l:SetWidth(SW - 52) l:SetWordWrap(true) end
	f.rows = {}
	for i = 1, 5 do
		local r = { label = fs(ui, 14, "LEFT"), value = fs(ui, 14, "RIGHT"), track = ui:CreateTexture(nil, "ARTWORK"), fill = ui:CreateTexture(nil, "ARTWORK", nil, 1) }
		r.track:SetColorTexture(1, 1, 1, 0.12)
		r.fill:SetTexture("Interface\\Buttons\\WHITE8X8")
		f.rows[i] = r
	end
	f.title = fs(ui, 40, "CENTER", "")
	f.why = fs(ui, 15, "CENTER")
	f.sum = fs(ui, 14, "CENTER")
	-- back and next, and the finale's buttons
	local prev = CreateFrame("Button", nil, ui)
	prev:SetPoint("TOPLEFT", 0, -56)
	prev:SetPoint("BOTTOMLEFT", 0, 0)
	prev:SetWidth(SW * 0.3)
	prev:SetScript("OnClick", function() NS.storyGo(math.max(1, idx - 1)) end)
	local nxt = CreateFrame("Button", nil, ui)
	nxt:SetPoint("TOPRIGHT", 0, -56)
	nxt:SetPoint("BOTTOMRIGHT", 0, 0)
	nxt:SetWidth(SW * 0.7)
	nxt:SetScript("OnClick", function() if idx < #story.screens then NS.storyGo(idx + 1) end end)
	local function pill(label, y, blue, fn)
		local b = CreateFrame("Button", nil, ui)
		b:SetSize(SW - 60, 38)
		b:SetPoint("BOTTOM", 0, y)
		b.bg = b:CreateTexture(nil, "BACKGROUND")
		b.bg:SetAllPoints()
		if blue then b.bg:SetColorTexture(0.27, 0.43, 1, 1) else b.bg:SetColorTexture(1, 1, 1, 0.12) end
		b.t = fs(b, 15, "CENTER", "")
		b.t:SetPoint("CENTER")
		b.t:SetText(label)
		b:SetScript("OnClick", fn)
		b:SetFrameLevel(ui:GetFrameLevel() + 8)
		b:Hide()
		return b
	end
	f.again = pill(L["Watch again"], 70, true, function() NS.storyGo(1) end)
	f.done = pill(L["Done"], 24, false, stop)

	f:SetScript("OnHide", function()
		musicStop()
		if f.model then f.model:Hide() end
	end)
	f:SetScript("OnUpdate", function(_, dt) NS.storyTick(dt) end)
end

function NS.storyMuteLabel()
	if not frame then return end
	local off = db() and db().storyMusic == false
	frame.mute.t:SetText(off and L["|cff999999Muted|r"] or L["Music"])
end

local function camNow()
	local sc = story.screens[idx]
	local to = sc.cam
	local k = easeIO(t0 / 1.6)
	local cx, cy, z = to[1], to[2], to[3] * (1 + 0.025 * math.min(t0, 7)) -- (and a slow push in)
	if camFrom and k < 1 then
		cx, cy, z = camFrom[1] + (cx - camFrom[1]) * k, camFrom[2] + (cy - camFrom[2]) * k, camFrom[3] + (z - camFrom[3]) * k
	end
	return cx, cy, z
end

-- where the camera puts a world point on the screen (from the window's top left)
local function onScreen(x, y, cx, cy, z)
	local s = 0.5 * z
	return SW / 2 + (x - cx) * s, SH / 2 + (y - cy) * s
end

function NS.storyGo(i)
	if not (frame and story) then return end
	local f = frame
	if idx and story.screens[idx] then local cx, cy, z = camNow() camFrom = { cx, cy, z } end
	idx, t0, gagAt = math.max(1, math.min(i, #story.screens)), 0, nil
	local sc = story.screens[idx]
	if i == 1 and not camFrom then camFrom = nil end
	local tint = TINT[sc.mood] or TINT.good
	f.tint:SetColorTexture(tint[1], tint[2], tint[3], tint[4])
	f.tint:SetBlendMode(sc.mood == "slow" and "BLEND" or "ADD")
	-- the rail
	for i2 = 1, #story.screens do
		local r = f.rail[i2]
		if not r then r = f.ui:CreateTexture(nil, "OVERLAY") f.rail[i2] = r end
		local h = math.min(30, 220 / #story.screens - 6)
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", 8, -(200 + (i2 - 1) * (h + 6)))
		r:SetSize(i2 == idx and 3 or 2, h)
		r:SetColorTexture(1, 1, 1, i2 == idx and 1 or 0.35)
		r:Show()
	end
	for i2 = #story.screens + 1, #f.rail do f.rail[i2]:Hide() end
	-- the words
	local final = sc.kind == "finale"
	f.star:SetText(sc.star and ("|cffe8b65c* " .. sc.star .. "|r") or "")
	f.eyebrow:SetText(sc.eyebrow or "")
	f.eyebrow:SetTextColor(0.78, 0.77, 0.83)
	f.big:SetText(sc.big or "")
	f.big:SetFont(FONT, (sc.big and #sc.big > 11) and 36 or 50, "")
	for k, l in ipairs(f.lines) do
		l:SetText(sc.lines and sc.lines[k] or "")
		l:SetTextColor(0.78, 0.77, 0.83)
		l:SetShown(not final)
	end
	for _, w in ipairs({ f.star, f.eyebrow, f.big }) do w:SetShown(not final) end
	local maxV = 0
	for _, r in ipairs(sc.rows or {}) do maxV = math.max(maxV, tonumber(r[2]) or 0) end
	for k, r in ipairs(f.rows) do
		local row = sc.rows and sc.rows[k]
		for _, x in ipairs({ r.label, r.value, r.track, r.fill }) do x:SetShown(row ~= nil) end
		if row then
			r.label:SetText(row[1])
			r.label:SetTextColor(0.8, 0.79, 0.85)
			r.value:SetText(row[3])
			r.value:SetTextColor(row.bad and 1 or 1, row.bad and 0.55 or 1, row.bad and 0.5 or 1)
			r.k = maxV > 0 and (tonumber(row[2]) or 0) / maxV or 0
			if row.bad then r.fill:SetVertexColor(1, 0.45, 0.4, 0.9) elseif row.good then r.fill:SetVertexColor(1, 0.8, 0.35, 0.95) else r.fill:SetVertexColor(0.72, 0.6, 1, 0.9) end
		end
	end
	-- the islands
	for k, l in ipairs(f.isles) do
		local isle = sc.kind == "isles" and sc.isles and sc.isles[k]
		l:SetShown(isle and true or false)
		if isle then
			l.name:SetText(isle[1])
			l.val:SetText(isle[2])
			l.val:SetTextColor(isle[3] and 1 or 0.8, isle[3] and 0.82 or 0.76, isle[3] and 0.4 or 0.9)
		end
	end
	f.me:SetShown(sc.kind == "isles")
	if sc.kind == "isles" and sc.here then f.me.name:SetText(sc.here[1] .. L[" (you)"]) f.me.val:SetText(sc.here[2]) end
	-- the finale
	f.title:SetText(sc.title or "")
	f.why:SetText(sc.why or "")
	f.sum:SetText(final and sc.lines and sc.lines[1] or "")
	for _, w in ipairs({ f.title, f.why, f.sum, f.badge, f.badgeGlow }) do w:SetShown(final) end
	f.again:SetShown(final)
	f.done:SetShown(final)
	-- the flyers: gryphons or wyverns
	for _, g in ipairs(f.flyers) do g:SetTexture(MEDIA .. (story.horde and "st_wyvern" or "st_gryphon")) g:SetRotation(0) end
	for _, fe in ipairs(f.feathers) do fe.t:Hide() end
	for _, st in ipairs(f.dizzy) do st:Hide() end
	for _, b in ipairs(f.bolt) do b:Hide() end
	f.flash:SetAlpha(0)
	-- your character
	if f.model then
		f.model:SetUnit("player")
		pcall(f.model.SetFacing, f.model, 0.85)
		pcall(f.model.SetAnimation, f.model, final and (story.mood == "great" and 68 or story.mood == "slow" and 0 or 66) or 0)
		castAt = 0
	end
	for _, sp in ipairs(f.sparks) do sp.on = false sp.t:Hide() end
	if sc.confetti then
		for _, sp in ipairs(f.sparks) do
			sp.on, sp.x, sp.y = true, SW / 2 + math.random(-150, 150), SH - 200 + math.random(-40, 40)
			sp.vx, sp.vy, sp.life = math.random(-60, 60), math.random(60, 200), 0
			sp.t:SetVertexColor(1, 0.85 - math.random() * 0.3, 0.4, 1)
			sp.t:SetSize(8 + math.random(0, 10), 8 + math.random(0, 10))
		end
		sound("win")
	elseif idx > 1 then sound("page") end
	counted = nil
end

function NS.storyTick(dt)
	local f = frame
	if not (f and story and idx) then return end
	local sc = story.screens[idx]
	local final = sc.kind == "finale"
	t0 = t0 + dt
	clock = clock + dt
	local T = clock
	-- the music loops
	if musicHandle and musicTill and GetTime() >= musicTill then musicStart(musicKind) end
	-- the camera
	local cx, cy, z = camNow()
	local s = 0.5 * z
	f.scene:SetScale(s)
	f.scene:ClearAllPoints()
	f.scene:SetPoint("TOPLEFT", f.clip, "TOPLEFT", (SW / 2 - cx * s) / s, -(SH / 2 - cy * s) / s)
	-- the portal turns (slower on a quiet shift), the light breathes
	local spin = SPIN[sc.mood] or 0.8
	at(f.glow, VX, VY - 10, 900, 330)
	f.glow:SetAlpha(0.22 + 0.08 * math.sin(T * 1.3))
	at(f.beam, VX, VY - 300, 200, 620)
	f.beam:SetAlpha(0.18 + 0.07 * math.sin(T * 0.9))
	-- (2.41.1) flat on the water: 1.41x the old size, as the picture turns inside its corners
	local function flat(tex, a)
		local c, sn = math.cos(a) * 0.7071, math.sin(a) * 0.7071
		tex:SetTexCoord(0.5 - c + sn, 0.5 - sn - c, 0.5 - c - sn, 0.5 - sn + c, 0.5 + c + sn, 0.5 + sn - c, 0.5 + c - sn, 0.5 + sn + c)
	end
	at(f.v2, VX, VY, 905, 240)
	flat(f.v2, T * 0.7 * spin)
	at(f.v1, VX, VY, 790, 210)
	flat(f.v1, T * 1.2 * spin)
	at(f.core, VX, VY, 110 + 10 * math.sin(T * 3), 30)
	f.core:SetAlpha(0.6)
	-- the riders spiral in, smaller as they go
	local want = RIDERS[sc.mood] or 18
	for i, r in ipairs(f.riders) do
		if i <= want then
			local k = (i * 0.137 + T * 0.06 * spin) % 1
			local ang = i * 2.4 + k * 7.5
			local rad = (1 - k) ^ 1.3
			local x = VX + math.cos(ang) * 330 * rad
			local y = VY + math.sin(ang) * 95 * rad - (i % 3 == 0 and (1 - k) * 220 or 0)
			local size = 14 + 30 * rad
			at(r, x, y, size, size)
			r:SetRotation(ang)
			r:SetAlpha(math.min(1, (1 - k) * 3, k * 8))
			r:Show()
		else
			r:Hide()
		end
	end
	-- the flyers cross the sky; on the gag screen one meets a Shadow Bolt
	local gag = sc.kind == "gag"
	for i, g in ipairs(f.flyers) do
		local speed = 40 + i * 12
		local x = (i * 520 + T * speed) % (WW + 300) - 150
		local y = 150 + i * 70 + 12 * math.sin(T * 1.5 + i)
		local size = 70 + i * 12
		if gag and i == 1 then x, y = 1150, 330 end
		at(g, x, y, size, size)
	end
	if gag then
		local tb = t0 - 1.0 -- the bolt flies for 0.7 s, then the hit
		if tb > 0 and not gagAt then gagAt = t0 sound("zap") if f.model then pcall(f.model.SetAnimation, f.model, 52) end end
		for i, b in ipairs(f.bolt) do
			local k = i / #f.bolt
			local p = math.min(1, math.max(0, tb / 0.7))
			local kk = k * p
			local x = 300 + (1150 - 300) * kk
			local y = 560 + (330 - 560) * kk - math.sin(kk * math.pi) * 120
			at(b, x, y, 8 + 22 * k, 8 + 22 * k)
			b:SetAlpha(tb > 0 and tb < 1.4 and (0.25 + 0.75 * k) * math.min(1, (1.4 - tb) * 2) or 0)
			b:SetShown(tb > 0 and tb < 1.4)
		end
		local hit = tb - 0.7
		if hit > 0 then
			local g = f.flyers[1]
			at(g, 1150 + hit * 30, 330 + hit * hit * 160, 120, 120)
			g:SetRotation(-0.6 - hit * 1.4)
			at(f.flash, 1150, 330, 240 * (1 + hit), 240 * (1 + hit))
			f.flash:SetAlpha(math.max(0, 1 - hit * 1.5))
			for i, fe in ipairs(f.feathers) do
				local a = i * 0.9
				local v = 70 + (i * 37) % 90
				local x = 1150 + math.cos(a) * v * hit
				local y = 330 + math.sin(a) * v * hit * 0.6 + 50 * hit * hit
				at(fe.t, x, y, 18, 18)
				fe.t:SetRotation(a + hit * 3)
				fe.t:SetAlpha(math.max(0, 1 - hit / 3))
				fe.t:Show()
			end
			for i, st in ipairs(f.dizzy) do
				local a = T * 4 + i * 2.1
				at(st, 1150 + hit * 30 + math.cos(a) * 34, 330 + hit * hit * 160 - 70 + math.sin(a) * 10, 18, 18)
				st:SetAlpha(math.min(1, hit * 2) * math.max(0, 1 - (hit - 3) / 1))
				st:Show()
			end
		end
	end
	-- your character: casting at the portal now and then; hidden whenever the camera can't show all of it
	if f.model then
		local mx, my = onScreen(250, 592, cx, cy, z)
		local hw, hh = 85 * s, 110 * s
		local inside = mx - hw > 0 and mx + hw < SW and my - hh > 0 and my + hh < SH
		f.model:SetShown(inside)
		if inside and not final and not gag then
			castAt = castAt - dt
			if castAt <= 0 then castAt = 6 pcall(f.model.SetAnimation, f.model, 52) end
		end
	end
	f.halo:SetAlpha(0.35 + 0.15 * math.sin(T * 2))
	-- the words: in from below, the number counting up
	local k = ease((t0 - 0.35) / 0.6)
	local topText = sc.top
	local y = topText and 70 or (sc.rows and 330 or 392)
	-- (2.41.3) the shade behind top words, eased in and out between screens
	f.topMix = f.topMix + ((topText and 1 or 0) - f.topMix) * math.min(1, dt * 4)
	f.shadeT:SetHeight(150 + (SH * 0.88 - 150) * f.topMix)
	f.shadeT:SetAlpha(0.7 + 0.3 * f.topMix)
	f.dimT:SetHeight(SH * 0.64)
	f.dimT:SetAlpha(0.7 * f.topMix)
	if sc.star then
		f.star:ClearAllPoints()
		f.star:SetPoint("TOPLEFT", 26, -(y - 22 + 12 * (1 - k)))
		f.star:SetAlpha(k)
	end
	f.eyebrow:ClearAllPoints()
	f.eyebrow:SetPoint("TOPLEFT", 26, -(y + 12 * (1 - k)))
	f.eyebrow:SetAlpha(k)
	local k2 = ease((t0 - 0.5) / 0.6)
	f.big:ClearAllPoints()
	f.big:SetPoint("TOPLEFT", 23, -(y + 20 + 14 * (1 - k2)))
	f.big:SetAlpha(k2)
	if sc.count then
		local c = ease((t0 - 0.6) / 1.4)
		f.big:SetText((sc.prefix or "") .. commas(sc.count * c) .. (sc.suffix or ""))
		if c >= 1 and not counted then counted = true sound("coin") end
	end
	local k3 = ease((t0 - 0.8) / 0.6)
	local ly = y + 80
	for _, l in ipairs(f.lines) do
		l:ClearAllPoints()
		l:SetPoint("TOPLEFT", 26, -(ly + 10 * (1 - k3)))
		l:SetAlpha(k3)
		if (l:GetText() or "") ~= "" then ly = ly + math.max(18, math.ceil(l:GetStringHeight() or 18)) + 3 end
	end
	ly = ly + 12
	for i, r in ipairs(f.rows) do
		if r.label:IsShown() then
			local kr = ease((t0 - 1.0 - i * 0.15) / 0.6)
			r.label:ClearAllPoints()
			r.label:SetPoint("TOPLEFT", 26, -ly)
			r.value:ClearAllPoints()
			r.value:SetPoint("TOPRIGHT", -26, -ly)
			r.track:ClearAllPoints()
			r.track:SetPoint("TOPLEFT", 26, -(ly + 18))
			r.track:SetSize(SW - 52, 4)
			r.fill:ClearAllPoints()
			r.fill:SetPoint("TOPLEFT", r.track, "TOPLEFT")
			r.fill:SetSize(math.max(0.01, (SW - 52) * (r.k or 0) * kr), 4)
			for _, x in ipairs({ r.label, r.value, r.track }) do x:SetAlpha(kr) end
			ly = ly + 30
		end
	end
	-- the finale: the dark comes down, "This shift you're a...", then the title
	local dark = final and math.min(0.6, t0 / 1.2) or 0
	f.dark:SetColorTexture(0.02, 0.015, 0.04, dark)
	if final then
		local reveal = t0 - 1.6
		f.title:ClearAllPoints()
		f.title:SetPoint("CENTER", 0, -70)
		f.why:ClearAllPoints()
		f.why:SetPoint("TOP", f.title, "BOTTOM", 0, -10)
		f.sum:ClearAllPoints()
		f.sum:SetPoint("TOP", f.why, "BOTTOM", 0, -8)
		if reveal < 0 then
			f.title:SetText(L["This shift you're a..."])
			f.title:SetFont(FONT, 22, "")
			f.title:SetAlpha(ease(t0 / 0.8))
			f.why:SetAlpha(0) f.sum:SetAlpha(0)
			f.badge:SetAlpha(0) -- (2.41.1: no spinning badge over your character)
			f.badgeGlow:SetAlpha(0.12 * ease(t0 / 1.2))
		else
			if not revealed then
				revealed = true
				if sc.confetti then sound("win") else sound("coin") end
				for _, sp in ipairs(f.sparks) do
					sp.on, sp.x, sp.y = true, SW / 2 + math.random(-40, 40), SH / 2 - 110 + math.random(-30, 30)
					sp.vx, sp.vy, sp.life = math.random(-140, 140), math.random(20, 220), 0
					sp.t:SetVertexColor(1, 0.86 - math.random() * 0.3, 0.42, 1)
					sp.t:SetSize(6 + math.random(0, 10), 6 + math.random(0, 10))
				end
			end
			f.title:SetText(sc.title or "")
			f.title:SetFont(FONT, 40, "")
			f.title:SetAlpha(ease(reveal / 0.5))
			f.why:SetAlpha(ease((reveal - 0.3) / 0.5))
			f.sum:SetAlpha(ease((reveal - 0.5) / 0.5))
			f.badge:SetAlpha(0)
			f.badgeGlow:SetAlpha((0.3 + 0.1 * math.sin(T * 2)) * ease(reveal / 0.6))
		end
		f.badge:SetRotation(T * 0.5)
		f.why:SetTextColor(1, 0.86, 0.55)
		f.sum:SetTextColor(0.78, 0.77, 0.83)
	else
		revealed = nil
	end
	-- the sparks: up, out and down, fading
	for _, sp in ipairs(f.sparks) do
		if sp.on then
			sp.life = sp.life + dt
			sp.x, sp.y = sp.x + sp.vx * dt, sp.y - sp.vy * dt
			sp.vy = sp.vy - 160 * dt
			sp.t:ClearAllPoints()
			sp.t:SetPoint("CENTER", f, "TOPLEFT", sp.x, -sp.y)
			sp.t:SetAlpha(math.max(0, 1 - sp.life / 2.2))
			sp.t:Show()
			if sp.life > 2.2 then sp.on = false sp.t:Hide() end
		end
	end
	if not final and t0 >= SCREEN_FOR then NS.storyGo(idx + 1) end
end

local function play(s)
	if not s or type(s.screens) ~= "table" or #s.screens == 0 then return NS.say(L["No shift story yet: one is made when you stop driving after a ride."]) end
	if not s.v then return NS.say(L["That shift story was made by an older version; your next shift makes a new one. /wuhud story demo shows the new look."]) end
	if InCombatLockdown and InCombatLockdown() then return NS.say(L["The shift story waits until you're out of the fight."]) end
	if not frame then make() end
	story = s
	idx, camFrom = nil, nil
	frame:ClearAllPoints()
	frame:SetPoint("CENTER")
	frame:Show()
	NS.storyMuteLabel()
	musicStart(s.mood == "slow" and "calm" or "great")
	NS.storyGo(1)
end

---------------------------------------------------------------------------
-- When a shift ends
---------------------------------------------------------------------------
local pending
local function wuberBusy()
	local U = W.UI
	if not (U and type(U.IsShown) == "function") then return false end
	local ok, up = pcall(U.IsShown)
	return ok and up and U.state and U.state.tab == "Drive"
end
local waiter = CreateFrame("Frame")
waiter:Hide()
local waited, look = 0, 0
waiter:SetScript("OnUpdate", function(self, dt)
	waited, look = waited + dt, look - dt
	if look > 0 then return end
	look = 0.5
	if not pending then self:Hide() return end
	if waited < 3 then return end
	if (wuberBusy() and waited < 180) or (InCombatLockdown and InCombatLockdown()) then return end
	self:Hide()
	local s = pending
	pending = nil
	play(s)
end)

local function ended(sum)
	sum = NS.shiftSum(sum)
	local d = db()
	if not d then return end
	local s = shiftNow()
	local rides = type(sum) == "table" and ((tonumber(sum.rides) or 0) + (tonumber(sum.crewRides) or 0)) or (s and #s.rides or 0)
	if NS.giftShiftEnd then pcall(NS.giftShiftEnd, sum) end -- (2.33.0: the riders of the shift, for the story's giving screen)
	if s then s.done, s.endAt = true, time() end
	if rides < 1 then return end
	local ok, st = pcall(build, sum, s, false)
	if not ok then geterrorhandler()("Wuber HUD shift story: " .. tostring(st)) return end
	d.lastStory = st
	d.shifts = type(d.shifts) == "table" and d.shifts or {}
	d.shifts[#d.shifts + 1] = { at = st.at, copper = st.copper, rides = st.rides, open = st.open, rate = st.rate, place = st.place }
	while #d.shifts > KEEP_SHIFTS do table.remove(d.shifts, 1) end
	if d.storyAuto == false then
		NS.say(L["Your shift story is ready: /wuhud story"])
		return
	end
	pending, waited, look = st, 0, 0
	waiter:Show()
end

local hooked = false
local function hook()
	if hooked then return end
	local D = W.Driver
	if type(D) == "table" and type(D.ShiftEnded) == "function" then
		hooksecurefunc(D, "ShiftEnded", function(sum) ended(sum) end)
		hooked = true
	end
end
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function() C_Timer.After(1, hook) end)

local function demo()
	local t = time()
	local s = { start = t - 3 * 3600, rides = {}, unpaid = { a = "Grumbles" }, places = { Stormwind = 10000 }, baller = 1, firsts = 9, back = 14,
		faction = UnitFactionGroup and UnitFactionGroup("player") or "Alliance",
		dLost = 0, dUnder = 0, dExtra = 0, dTop = 0.82,
		dPlaces = { { place = "Stormwind", here = true, each = 410000 }, { place = "Ironforge", each = 360000 }, { place = "Orgrimmar", each = 290000 } } }
	for i = 1, 38 do s.rides[i] = { t = t - i * 280, c = i % 7 == 0 and 15000 or 10000, tip = i % 7 == 0 and 5000 or 0, n = "Rider" .. (i % 23), k = "rider" .. (i % 23) } end
	s.rides[5].tip, s.rides[5].n = 50000, "Bigspender"
	local sum = { start = s.start, open = 3 * 3600 - 600, rides = 38, copper = 455000, tips = 75000, bestHour = 20, bestCopper = 190000 }
	return build(sum, s, true)
end

function NS.story(arg)
	arg = (arg or ""):lower()
	local d = db()
	if not d then return end
	if arg == "demo" then return play(demo()) end
	if arg == "off" then d.storyAuto = false return NS.say(L["The shift story won't pop up; /wuhud story plays the last one."]) end
	if arg == "on" then d.storyAuto = nil return NS.say(L["The shift story pops up when you stop driving."]) end
	if arg == "music off" then d.storyMusic = false return NS.say(L["The shift story plays without music."]) end
	if arg == "music on" then d.storyMusic = nil return NS.say(L["The shift story plays the game's music."]) end
	play(d.lastStory)
end
end)()

SLASH_WUBERHUD1 = "/wuhud"
SlashCmdList["WUBERHUD"] = function(msg)
	if not hud then return end
	local arg, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
	arg = arg:lower()
	if arg == "menu" or arg == "options" or arg == "config" then return NS.hudMenu(true) end
	if arg == "story" then return NS.story(rest) end
	if arg == "debug" then
		if rest:lower():find("^drivers") then return NS.debugDrivers() end
		return NS.say(L["/wuhud debug drivers: how many drivers Wuber knows of here, and how it heard of them."])
	end
	if arg == "share" then return NS.giftShare(rest) end
	if arg == "scout" then return NS.scoutSet(rest) end
	if arg == "crew" then return NS.crewSet(rest) end
	if arg == "tap" then return NS.tapSet(rest) end
	if arg == "walkout" then return NS.walkoutTry() end
	if arg == "focus" then
		if rest:lower():find("^graphics") or rest:lower():find("^low") then return NS.focusLowSet() end
		return NS.focus()
	end
	if arg == "companion" then
		if NS.companionMenu then return NS.companionMenu(true) end
		return say(L["The Wuber HUD Companion add-on isn't installed."])
	end
	if arg:match("^size") then
		local n = tonumber(arg:match("^size%s+(%d+)"))
		if n then
			local v = setScale(n / 100)
			say((L["Size %d%%."]):format(math.floor(v * 100 + 0.5)))
			menuSync()
		else
			say((L["Size %d%%. /wuhud size 150 makes it half as big again (70 to 200); or drag its bottom-right corner."]):format(math.floor(hud:GetScale() * 100 + 0.5)))
		end
		return
	end
	if arg == "compicon" then
		if NS.companionIcon then return NS.companionIcon() end
		return say(L["The Wuber HUD Companion add-on isn't installed."])
	end
	if arg == "icon" or arg == "minimap" then
		if icon then
			local s = icon.store()
			s.hide = not s.hide or nil
			icon.Sync()
			say(s.hide and L["Minimap icon hidden. /wuhud icon brings it back."] or L["Minimap icon shown."])
			menuSync()
		end
		return
	end
	if (arg == "send" or arg == "watch" or arg == "demo" or arg == "calm" or arg == "ping") and not NS.pair then
		return say(L["That's part of the Wuber HUD Companion add-on (the view on your other account). Install it beside Wuber HUD."])
	end
	if arg == "send" or arg == "watch" then
		NS.pair(arg, rest)
		refresh()
		return
	end
	if arg == "acts" then
		local ok, place, n = false, nil, 0
		if NS.trafficActs then ok, place, n = NS.trafficActs() end
		say(ok and (L["Playing all %d arrivals on %s's pad, one after another (open Traffic to watch)."]):format(n, place) or L["Open the Traffic app first."])
		return
	end
	if arg == "solo" then
		local copper = rest ~= "" and call("ParseMoney", W.ParseMoney, rest) or nil
		if copper then
			WuberHudDB.solo = math.max(MIN_PRICE, math.min(RIDER_LIMIT, copper))
			refresh()
		end
		say(L["With no other driver here, the button offers "] .. words(tonumber(WuberHudDB.solo) or 30000) .. "." .. (copper and "" or L[" To change it: /wuhud solo 3g"]))
		return
	end
	if arg == "step" then
		local r = rest:lower()
		if r == "exact" then WuberHudDB.step = "exact" elseif r ~= "" then WuberHudDB.step = nil end
		refresh()
		return say(WuberHudDB.step == "exact" and L["The price button offers the exact top safe price (like 1g 5s). /wuhud step 25 for round steps."]
			or L["The price button offers round 25 silver steps (like 1g), rounding down so you still share. /wuhud step exact for the exact price."])
	end
	if arg == "chat" and not rest:lower():find("^side") then return NS.toggleChat and NS.toggleChat() end
	if (arg == "log" or arg == "radar" or arg == "map" or arg == "chat") and rest:lower():find("^side") then
		local side = rest:lower():match("^side%s*(%a*)")
		local key = arg == "log" and "logSide" or arg == "chat" and "chatSide" or "mapSide"
		if NS.SIDES[side] then
			WuberHudDB[key] = side ~= "auto" and side or nil
			NS.placeLog(hud)
			if NS.radarPlace then NS.radarPlace() end
		end
		if NS.chatPlace then NS.chatPlace() end
		local what = arg == "log" and "log" or arg == "chat" and "chat" or "map"
		return say((L["The %s opens %s. /wuhud %s side left, right, top, bottom or auto."]):format(what,
			WuberHudDB[key] and (L["on the "] .. WuberHudDB[key]) or L["on whichever side fits"], what == "map" and "radar" or what))
	end
	if arg == "map" then arg = "radar" end
	if arg == "radar" and rest:lower() ~= "sound" then return NS.toggleRadar() end
	if arg == "radar" then
		WuberHudDB.radarSound = WuberHudDB.radarSound == false and nil or false
		return say(WuberHudDB.radarSound == false and L["Radar coin sound off."] or L["Radar coin sound on."])
	end
	if arg:match("^diag") then return NS.diag(arg:match("^diag%s+(%d+)")) end
	if arg == "history" then
		if NS.history then return NS.history(rest) end
		return say(L["The history is part of the Wuber HUD Companion add-on."])
	end
	if arg == "demo" then return NS.fun.demo() end
	if arg == "calm" then return NS.fun.calm() end
	if arg == "ping" then return NS.askSound() end
	if arg == "log" then
		NS.toggleLog()
		return
	end
	if arg == "tablet" or (arg == "look" and rest:lower() == "tablet") then
		if NS.setTablet then NS.setTablet(not (NS.tabletOn and NS.tabletOn())) end
		return
	end
	if arg == "look" then
		rest = rest:lower()
		if rest == "dash" and WuberHudDB.tablet and NS.setTablet then return NS.setTablet(false) end
		if rest ~= "dash" and rest ~= "glass" and rest ~= "plain" then
			say(L["Looks: /wuhud look dash (the full one), glass (small, see-through), plain (the old one) or tablet (the main window)."])
		else
			NS.setLook(rest)
		end
		return
	end
	if arg == "" then
		peek = not hud:IsShown()
	elseif MODES[arg] then
		WuberHudDB.mode, peek = arg, nil
		say(MODES[arg])
	elseif arg == "reset" then
		WuberHudDB.x, WuberHudDB.y = nil, nil
		WuberHudDB.mode, peek = "auto", true
		hud:SetScale(1)
		WuberHudDB.scale = nil
		place()
		NS.placeLog(hud)
		if NS.reset then NS.reset() end
	else
		say(L["/wuhud menu: the settings menu (or click the icon on your minimap). /wuhud shows or hides it for now. /wuhud auto: only while driving. /wuhud on: always. /wuhud off: never. /wuhud chat: your whispers beside it. /wuhud log: the log beside it (/wuhud log side right, left, top, bottom or auto; /wuhud radar side ... for the map). /wuhud solo 3g: the price for when you are the only driver. /wuhud focus: only the tablet and Wuber on screen, and back (/wuhud focus graphics: with low graphics meanwhile, or not). /wuhud share Name Surname: one free ride count with your other summoner. /wuhud crew on: your crew is all you, so gold paid to any of them counts as yours. /wuhud scout Name Surname: let another character of yours listen for drivers too. /wuhud step exact or 25: the price button's exact price, or round 25 silver steps. /wuhud look dash, glass or plain: how it looks. /wuhud tablet: the main window (HUD plus map, log and chats in one). /wuhud story: your last shift story again (demo, off, on, music off). /wuhud size 150: bigger (70 to 200). /wuhud reset: back to its first place and size."] .. (NS.pair and L[" With the Companion: /wuhud send Name Surname on the driver, /wuhud watch Name Surname on the other; /wuhud history, /wuhud demo, /wuhud calm and /wuhud ping (the sound when your summoner needs a click) there; /wuhud companion opens its menu."] or L[" The view on another account and the history are in the Wuber HUD Companion add-on."]))
		return
	end
	refresh()
end

local boot = CreateFrame("Frame")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function()
	if type(WuberHudDB) ~= "table" then WuberHudDB = {} end
	if WuberHudDB.shown == false and not WuberHudDB.mode then WuberHudDB.mode = "off" end -- (turned off before 1.4.0)
	WuberHudDB.shown = nil
	build()
	buildIcon()
	if WuberHudDB.radar and not WuberHudDB.tablet then C_Timer.After(2, function() if NS.toggleRadar then NS.toggleRadar(true) end end) end
	if NS.start then NS.start() end
	if not WuberHudDB.menuHint then
		WuberHudDB.menuHint = true
		C_Timer.After(8, function() say(L["Settings by clicking: the Wuber HUD icon on your minimap, or /wuhud menu."]) end)
	end
	C_Timer.After(1, function() -- (Wuber's own login work first)
		refresh()
		C_Timer.NewTicker(5, refresh)
	end)
end)
