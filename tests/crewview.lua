local M, test, ok, eq = ...
-- The crew view: what a window shows while another one of the crew is the driver riders see.
-- Wuber's drawing kit, so the real looks are drawn and not only the plain one
local function kit(w)
	local new = w.env.CreateFrame
	local function piece() local f = new("Frame") f.SetColor = function() end return f end
	return { Text = piece, Rounded = piece, PillFill = piece, Circle = piece, RGB = function() return 1, 1, 1 end, Code = function() return "|cffffffff" end,
		WorldText = function() end, IsLight = function() return false end, SetFont = function() end }
end
local function window(lead, look)
	local w = M.window("Portal Matt", { mode = "on", look = look or "dash" }, nil, kit)
	local W, DR = w.W, w.W.Drive
	local bob = W.Key("Portal Bob")
	w.lead, w.beacon = lead and bob or nil, not lead and { dest = "Stormwind", price = 10000, state = "open" } or nil
	W.SamePlace = function(a, b) return a:lower() == b:lower() end
	W.Mod = function() return {} end
	W.Full, W.Me = function(n) return n end, function() return "Portal Matt" end
	W.ValidDest, W.CleanDest = function(d) return d, true end, function(d) return d end
	W.DriverBeacon = function() return w.beacon end
	W.DriverList.PlaceSummary = function() return { { place = "Stormwind", drivers = 1, open = 1, busy = 0, waiting = 0, mine = true } } end
	DR.SeenThrough = function() return w.lead, w.lead ~= nil end
	DR.IsCaptain, DR.CaptainKey = function() return w.lead == nil end, function() return w.lead or W.myKey end
	DR.IsOpen, DR.Role, DR.RankCount = function() return true end, function() return "driver" end, function() return 3 end
	DR.Dest, DR.EffectivePrice = function() return "Stormwind" end, function() return 10000 end
	DR.IsWarlock, DR.CantSummon, DR.Shards = function() return true end, function() return false end, function() return w.shards or 44 end
	DR.CastOrder, DR.SummonerHasApp = function() return { bob, W.myKey } end, function() return true end
	DR.peers, DR.units = { [bob] = { name = "Portal Bob", shards = 0 } }, { [bob] = "party1" }
	DR.DayStart = function() return 1 end
	local t = w.env.time()
	w.sum = { start = t - 1800, open = 1800, rides = 2, copper = 20000, crewRides = 1, crewCopper = 12500, tips = 0 }
	DR.ShiftSummary = function() return w.sum end
	DR.LogTotals = function(_, scope) w.scope = scope return { copper = 1, rides = 1, open = 1 } end
	W.db.drive.log = { rides = { (t - 7000) .. ",99999,Old One,Stormwind,t,10000,1", (t - 1200) .. ",10000,Ann One,Stormwind,t,10000,1", (t - 60) .. ",10000,Bea Two,Stormwind,t,10000,1" },
		team = { (t - 600) .. ",12500,Cat Three,Stormwind," .. bob .. "," .. bob .. ",1" } }
	return w
end
local function shows(w, text) for _, f in ipairs(w.frames) do if f.shown and f.text == text then return true end end return false end
test("crew view: a member", function()
	local w = window(true) M.run(30)
	local m = w.NS.model
	eq(m.crew and m.crew.name, "Portal Bob", "who leads") eq(w.scope, "crew", "today is the whole crew's")
	eq(m.crew.shift.rides, 3, "the crew's rides") eq(m.crew.shift.copper, 32500, "and gold") eq(m.crew.shift.mine, 2, "mine of them") eq(m.crew.shift.mineCopper, 20000, "my gold")
	eq(#m.crew.shift.by, 2, "who was paid") eq(m.crew.shift.by[1].name, "Portal Matt", "the most first") eq(m.crew.shift.by[2].name, "Portal Bob", "by name") eq(m.crew.shift.hour, 3, "in the last hour: not the old one")
	eq(m.lights[3].value, "YES", "ready, not NOT LISTED") eq(m.lights[2].value, "2 gold", "what I took") eq(m.best, nil, "no price to set here")
	ok(m.bestWhy:find("Portal Bob leads", 1, true), "and the button says why")
	ok(shows(w, "Portal Bob sets the price"), "the button") ok(shows(w, "Portal Bob's crew"), "the card") ok(shows(w, "You took"), "the light's name") ok(shows(w, "Crew's price"), "the price's name") ok(shows(w, "In line"), "the line")
	for _, f in ipairs(w.frames) do ok(not (f.shown and type(f.text) == "string" and f.text:find("not listed", 1, true)), "nowhere 'not listed'") end
	local l = w.NS.hereList(m) for _, e in ipairs(l) do if e.me then eq(e.name, "Portal Bob", "under the map: the one riders see") eq(e.got, 3, "with the crew's rides") end end
	w.shards = 0 M.run(5) eq(w.NS.model.lights[3].value, "0 SHARDS", "I can't summon any more")
	w.W.Drive.customers = { a = { state = "queued" }, b = { state = "joined" }, c = { state = "paid" }, d = { state = "queued", crewRide = true } } M.run(5) eq(w.NS.model.crew.line, 2, "who is in line")
end)
test("crew view: taking over, and going back", function()
	local w = window(true) M.run(30)
	w.lead, w.beacon = nil, { dest = "Stormwind", price = 10000, state = "open" } M.run(3)
	local m = w.NS.model
	eq(m.crew, nil, "riders see me: my own HUD at once") M.run(20) eq(w.scope, "me", "my own gold again") ok(shows(w, "Available"), "the names are back") ok(shows(w, "Your price"), "all of them") ok(shows(w, "Asked you"), "each one") ok(not shows(w, "You took"), "none left behind")
	w.lead, w.beacon = w.W.Key("Portal Bob"), nil M.run(8) eq(w.NS.model.crew and w.NS.model.crew.name, "Portal Bob", "and the crew view again")
end)
test("crew view: no flicker, and not for everyone", function()
	local w = window(true) M.run(30)
	w.lead = nil M.run(4) ok(w.NS.model.crew, "a moment without word is held") M.run(15) eq(w.NS.model.crew, nil, "then it goes")
	w = window(false) M.run(30) eq(w.NS.model.crew, nil, "the leader") eq(w.scope, "me", "as before")
	w.W.Drive.SeenThrough, w.W.Drive.CaptainKey = nil, nil w.beacon = nil M.run(20) eq(w.NS.model.crew, nil, "a Wuber without these: as before")
end)
test("crew view: the other looks and the hovers", function()
	for _, look in ipairs({ "glass", "plain", "dash" }) do
		M.reset() local w = window(true, look) M.run(30)
		eq(w.NS.look(), look, "the look itself, not the plain one")
		for _, line in ipairs(w.say) do ok(not line:find("look failed", 1, true), look .. " draws: " .. line) end
		for _, f in ipairs(w.frames) do if f.scripts.OnEnter and f.shown then local good, why = pcall(f.scripts.OnEnter, f) ok(good, look .. " hover: " .. tostring(why)) end end
	end
end)
test("crew view: the map and the style page", function()
	local w = window(true) M.run(10)
	w.NS.toggleRadar(true) M.run(10) local page = w.NS.giftsFrame() ok(page, "the style page is there") page.draw()
	local good, why = pcall(w.NS.radarDraw, w.NS.model) ok(good, "the map draws: " .. tostring(why))
	ok(shows(w, "Part of the crew"), "what it's called there") local found, style
	for _, f in ipairs(w.frames) do if type(f.text) == "string" then if f.text:find("^Riders book Portal Bob") then found = f.text end if f.text:find("^Portal Bob leads this crew") then style = true end end end
	eq(found, "Riders book Portal Bob, who leads this crew: the share, the price and the other places are on that HUD. You took 2 of the crew's 3 rides this shift.", "and why") ok(style, "the style page says the steps wait")
	eq(#M.errors, 0, "no errors")
end)
test("crew view: What if, Traffic and the log", function()
	local w = window(true) M.run(10)
	local page = w.NS.whatifFrame() ok(page, "the page is there") page.draw()
	ok(shows(w, "On the leader's HUD"), "says where it is") ok(shows(w, "Portal Bob sets the price, so What if is on that HUD."), "and why") ok(not shows(w, "Measuring..."), "no endless measuring")
	eq(w.NS.trafficWords({ name = "Stormwind", dest = "Stormwind" }), "only your crew", "Traffic, my place") eq(w.NS.trafficWords({ name = "Ironforge", dest = "Ironforge" }), "none lately", "another place as before")
	w.lead, w.beacon = nil, { dest = "Stormwind", price = 10000, state = "open" } M.run(8) page.draw()
	ok(shows(w, "Measuring..."), "and measuring again when I lead") eq(w.NS.trafficWords({ name = "Stormwind", dest = "Stormwind", me = true }), "only you", "only me again")
end)
test("crew view: the driver list", function()
	local w = window(true) M.run(10)
	ok(shows(w, "Drivers here: see Portal Bob's HUD"), "none heard: where to look") ok(shows(w, "on the leader's HUD"), "Traffic too") ok(not shows(w, "No other drivers here"), "never that nobody is here")
	eq(w.NS.listFoot(2, 0, 8), "More on Portal Bob's HUD", "a few heard: there are more") eq(w.NS.listFoot(20, 0, 8), "1 to 8 of 20, scroll for more", "a long list scrolls as always")
	w.lead, w.beacon = nil, { dest = "Stormwind", price = 10000, state = "open" } M.run(8)
	ok(shows(w, "No other drivers here"), "as before when I lead") ok(not shows(w, "on the leader's HUD"), "Traffic as well")
end)
test("crew view: no figures that aren't right", function()
	local w = window(true)
	w.W.drivers = { ["ann one"] = { name = "Ann One", dest = "Ironforge", price = 20000, state = "open", rank = 5, heard = M.clock } }
	w.W.DriverList.PlaceSummary = function() return { { place = "Ironforge", drivers = 1, open = 1, busy = 0, waiting = 3, lo = 20000, hi = 20000 }, { place = "Stormwind", drivers = 1, open = 1, busy = 0, waiting = 7 } } end
	w.NS.toggleRadar(true)
	for i = 1, 30 do local d = w.W.drivers["ann one"] d.heard, d.rank = M.clock, d.rank + 1 M.run(40) end
	local m = w.NS.model
	eq(#m.places.list, 0, "no places") eq(m.places.better, nil, "nowhere named better") eq(m.places.here, nil, "nor a figure for mine")
	local page = w.NS.trafficFrame() ok(page, "the Traffic page is there") page.scripts.OnUpdate(page, 2)
	local function none(text) for _, f in ipairs(w.frames) do if f.shown and type(f.text) == "string" and f.text:find(text, 1, true) then return false, f.text end end return true end
	ok(none("/driver"), "no figures on the map") ok(none("~"), "nor an estimate") ok(none("Ironforge"), "nor another place") ok(none("usual"), "nor a usual share")
	ok(shows(w, "Portal Bob's crew"), "the page's name") ok(shows(w, "Other places and the rides of other drivers are on Portal Bob's HUD, which hears more of them."), "and where they are")
	for _, f in ipairs(w.frames) do if f.scripts.OnEnter and f.shown then local good, why = pcall(f.scripts.OnEnter, f) ok(good, "hover: " .. tostring(why)) end end
	w.lead, w.beacon = nil, { dest = "Stormwind", price = 10000, state = "open" }
	for i = 1, 30 do local d = w.W.drivers["ann one"] d.heard, d.rank = M.clock, d.rank + 1 M.run(40) end -- (places are only measured while riders see me)
	ok(#w.NS.model.places.list > 0, "measured again when I lead") page.scripts.OnUpdate(page, 2) ok(shows(w, "Ironforge"), "on the page too")
	eq(#M.errors, 0, "no errors")
end)
test("crew view: the walkout", function()
	local w = window(true) M.run(10)
	w.env.UnitRace, w.env.UnitLevel = function() return "Night Elf" end, function() return 60 end
	w.W.Drive.customers = { a = { state = "queued", name = "Ann One" }, b = { state = "summoning", name = "Bea Two" } }
	local page = w.NS.trafficFrame()
	local function play(s) for i = 1, s * 5 do M.run(0.2) page.scripts.OnUpdate(page, 0.2) local st = w.NS.walkoutFrame() if st and st.shown and st.scripts.OnUpdate then st.scripts.OnUpdate(st, 0.2) end end end
	play(2)
	local st = w.NS.walkoutFrame()
	ok(st and st.shown, "the stage is up") eq(st.name.text, "Bea Two", "up next: the one furthest along") eq(st.kicker.text, "UP NEXT", "and says so")
	w.NS.walkoutAdd({ name = "Cat Three", bio = { words = "Level 60 Night Elf Druid" }, copper = 12500 })
	w.NS.walkoutAdd({ name = "Dee Four", copper = 10000, tip = true })
	play(3) eq(st.name.text, "Cat Three", "the one who paid walks") eq(st.kicker.text, "NOW DEPARTING", "on the screen") eq(st.sub.text, "Level 60 Night Elf Druid", "who they are") eq(st.pay.text, "", "the gold comes at the portal")
	play(5) ok(st.pay.text:find("1.25 gold", 1, true), "what they paid: " .. tostring(st.pay.text))
	play(4) eq(st.name.text, "Dee Four", "then the next, in turn") eq(st.kicker.text, "PAID, WITH A TIP", "a tip is named")
	play(10) eq(st.name.text, "Bea Two", "and quiet again")
	-- a model frame that has since been given to somebody else is never shown under this name
	local md = { guid = "one" } setmetatable(md, { __index = function() return function() end end })
	w.NS.walkoutAdd({ name = "Eve Five", model = md }) md.guid = "two" play(3)
	local seen st.man.SetAlpha = function(_, a) seen = a end play(0.4) ok((seen or 0) > 0, "the plain figure walks instead")
	play(9) w.NS.walkoutAdd({ name = "Old News" }) M.run(60) play(1) eq(st.name.text, "Bea Two", "an old one isn't played late")
	w.lead, w.beacon = nil, { dest = "Stormwind", price = 10000, state = "open" } M.run(8) page.scripts.OnUpdate(page, 2)
	ok(not st.shown, "the leader keeps the live traffic") eq(#M.errors, 0, "no errors")
end)
test("crew view: coins for a tip only", function()
	local w = window(true) M.run(10) local page = w.NS.trafficFrame() local most
	local function play(s) for i = 1, s * 5 do M.run(0.2) page.scripts.OnUpdate(page, 0.2) local st = w.NS.walkoutFrame() if st and st.shown then st.scripts.OnUpdate(st, 0.2) end
		local n = 0 for _, c in ipairs(st and st.coins or {}) do if (c.a or 0) > 0 then n = n + 1 end end most = math.max(most or 0, n) end end
	play(1) for _, c in ipairs(w.NS.walkoutFrame().coins) do c.SetAlpha = function(self, a) self.a = a end end
	w.NS.walkoutAdd({ name = "Cat Three", copper = 12500 }) most = 0 play(11) eq(most, 0, "no tip: no coins")
	w.NS.walkoutAdd({ name = "Dee Four", copper = 12500, tip = true }) most = 0 play(11) ok(most > 30, "a tip: a burst, " .. most) play(2) local left = 0
	for _, c in ipairs(w.NS.walkoutFrame().coins) do if c.a > 0 then left = left + 1 end end eq(left, 0, "none left behind") eq(#M.errors, 0, "no errors")
end)
test("crew view: Elsewhere says whose HUD has it", function()
	local w = window(true) M.run(30) local n = 0
	for _, f in ipairs(w.frames) do if f.shown and f.text == "on the leader's HUD" then n = n + 1 end ok(not (f.shown and type(f.text) == "string" and f.text:find("^measuring")), "not that it's measuring") end
	ok(n >= 2, "Traffic and Elsewhere both") 
end)
test("the walkout for any driver", function()
	local w = window(false) M.run(10) local page = w.NS.trafficFrame()
	local function look() M.run(1) page.scripts.OnUpdate(page, 2) end
	look() local st = w.NS.walkoutFrame()
	ok(not (st and st.shown), "the live places first") ok(page.switch.shown, "with the switch") eq(page.switch.label.text, "Show the walkout", "says what it does") ok(shows(w, "Live traffic"), "the page's name")
	page.switch.scripts.OnClick(page.switch) look() st = w.NS.walkoutFrame()
	ok(st and st.shown, "the stage") eq(page.switch.label.text, "Show live traffic", "and the way back") ok(shows(w, "The walkout"), "its name")
	M.fire(w, "DRIVE_PAID", "Cat Three", 12500, 2500, nil, true, "t", 10000)
	st.scripts.OnUpdate(st, 0.1) M.run(1) st.scripts.OnUpdate(st, 0.1)
	eq(st.name.text, "Cat Three", "my rider walks") eq(st.kicker.text, "PAID, WITH A TIP", "with the tip")
	for _, e in ipairs({ "OnEnter", "OnLeave" }) do local good, why = pcall(page.switch.scripts[e], page.switch) ok(good, tostring(why)) end
	page.switch.scripts.OnClick(page.switch) look() ok(not st.shown, "back to the places") eq(#M.errors, 0, "no errors")
	w = window(true) M.run(10) page = w.NS.trafficFrame() look() ok(not page.switch.shown, "the crew view has nothing to switch to")
end)
