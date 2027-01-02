local M, test, ok, eq = ...
-- The warning that only some drivers are heard, and the scout: another character that passes on the drivers it hears.
local function same(a, b) return a:lower() == b:lower() end
-- Drive.on is true on every character, as in Wuber: only IsOpen and Role tell a driver from a rider or a clicker
local function fit(w, rider) w.open, w.role = not rider, "driver" w.W.Drive.IsOpen = function() return w.open end w.W.Drive.Role = function() return w.role end w.W.Mod = function() return {} end w.W.SamePlace = same w.W.DriverList.PlaceSummary = function() return w.sum or {} end return w end
local function pair()
	local a, b = fit(M.window("Portal Bob", {})), fit(M.window("Pal Light", {}), true)
	a.NS.scoutSet("Pal Light") b.NS.scoutSet("Portal Bob")
	return a, b
end
local function drv(w, name, o)
	local d = { name = name, dest = "Stormwind", price = 10000, state = "open", rank = 5, heard = M.clock }
	for k, v in pairs(o or {}) do d[k] = v end
	w.W.drivers[name:lower()] = d
	return d
end
local function n(t) local c = 0 for _ in pairs(t or {}) do c = c + 1 end return c end
test("scout: drivers reach the driver's window", function()
	local a, b = pair()
	local d = drv(b, "Ann One") drv(b, "Bea Two", { told = true, dest = "Ironforge", rank = 9 }) drv(b, "Mag Ic", { class = "MAGE" }) drv(b, "Portal Bob")
	M.run(12)
	eq(n(a.NS.scouted), 2, "two summoners: not the mage, not Bob himself")
	local x = a.NS.scouted["ann one"]
	eq(x.rank, 5, "ride count") eq(x.price, 10000, "price") eq(x.dest, "Stormwind", "place") ok(x.scout, "marked")
	ok(a.NS.scouted["bea two"].told, "second-hand stays second-hand") eq(a.NS.scouted["bea two"].rank, nil, "without a ride count")
	eq(n(a.W.drivers), 0, "Wuber's own list isn't touched")
	d.rank, d.price = 6, 9000 M.run(5)
	eq(a.NS.scouted["ann one"].rank, 6, "a change is passed on") eq(a.NS.scouted["ann one"].price, 9000, "the price too")
	b.W.drivers["ann one"] = nil M.run(5)
	eq(a.NS.scouted["ann one"], nil, "gone there, gone here")
	eq(b.NS.scouted, nil, "nothing the other way")
end)
test("scout: who is the driver", function()
	local a, b = pair()
	drv(b, "Ann One") M.run(12)
	ok(b.W.Drive.on, "the rider's driving code runs too") eq(n(a.NS.scouted), 1, "and still it scouts") ok(b.NS.scoutStatus():find("^telling"), "and says so")
	a.open = false M.run(5) eq(a.NS.scouted, nil, "closed: no longer the driver")
	a.open = true M.run(70) eq(n(a.NS.scouted), 1, "open again: it's back")
	b.open, b.role = true, "helper" M.run(70) eq(n(a.NS.scouted), 1, "a clicker in the crew can be the scout")
	b.role = "driver" M.run(200) eq(a.NS.scouted, nil, "a second driver is no scout")
end)
test("scout: own word first", function()
	local a, b = pair()
	drv(b, "Ann One", { price = 7000 }) drv(b, "Bea Two", { price = 7000 }) drv(b, "Cat Three", { told = true, price = 7000 })
	drv(a, "Ann One", { price = 8000 }) drv(a, "Bea Two", { told = true, price = 8000 }) drv(a, "Cat Three", { told = true, price = 8000 })
	M.run(12)
	local all = a.NS.drivers()
	eq(all["ann one"].price, 8000, "mine before the scout's") eq(all["bea two"].price, 7000, "their own word before hearsay") eq(all["cat three"].price, 8000, "hearsay: mine")
end)
test("scout: places", function()
	local a, b = pair()
	local row = { place = "Stormwind", drivers = 1, open = 1, busy = 0, waiting = 2, mine = true }
	a.sum = { row }
	drv(b, "Ann One", { price = 9000 }) drv(b, "Bea Two", { state = "busy" }) drv(b, "Cat Three", { dest = "Ironforge" }) drv(b, "Dot Four", { state = "paused" })
	M.run(12)
	local s = a.NS.placeSummary()
	eq(s[1].drivers, 3, "Stormwind") eq(s[1].open, 2, "open") eq(s[1].busy, 1, "busy") eq(s[1].lo, 9000, "lowest") eq(s[1].waiting, 2, "riders as Wuber has them")
	eq(#s, 2, "and a place only the scout knows") eq(s[2].drivers, 1, "one driver there")
	eq(row.drivers, 1, "Wuber's own row is left alone") eq(row.lo, nil, "in full")
end)
test("scout: counts don't go back", function()
	local a = fit(M.window("Portal Bob", {}))
	eq(a.NS.rankOf({ n = 7 }, { rank = 5 }), 5, "without a scout as before")
	a.NS.scouted = {}
	eq(a.NS.rankOf({ n = 7 }, { rank = 5 }), 7, "a slow source") eq(a.NS.rankOf({ n = 7 }, { rank = 8 }), 8, "a new ride") eq(a.NS.rankOf({ n = 40 }, { rank = 0 }), 0, "a new day")
	eq(a.NS.rankOf(nil, { rank = 3 }), 3, "first seen")
end)
test("scout: load, prefix and a big list", function()
	local a, b = pair()
	for i = 1, 117 do drv(b, "Driver" .. i .. " Longsurname", { told = i > 59 or nil, dest = i % 3 == 0 and "Stormwind" or "Booty Bay" }) end
	M.run(120)
	eq(n(a.NS.scouted), 117, "all there within two minutes")
	local last = {}
	for _, m in ipairs(M.hidden) do
		eq(m.prefix, "WuberHUD", "prefix") ok(m.to == "Portal Bob" or m.to == "Pal Light", "only between the two") ok(#m.text <= 250, "size")
		if last[m.from] then ok(m.at - last[m.from] >= 1, "a second apart") end
		last[m.from] = m.at
	end
	eq(#M.chat, 0, "nothing in chat")
	local before = #M.hidden M.run(120)
	ok(#M.hidden - before <= 6, "nothing changed: nearly silent, not " .. (#M.hidden - before))
	M.run(900)
	eq(n(a.NS.scouted), 117, "and still there")
end)
test("scout: reload, logout, off", function()
	local a, b = pair()
	drv(b, "Ann One") M.run(12)
	M.close(a) a = fit(M.window("Portal Bob", a.db)) M.run(70)
	eq(n(a.NS.scouted), 1, "back after a reload of the driver")
	b.closed = true M.run(160)
	eq(a.NS.scouted, nil, "the scout is gone: its drivers too") ok(a.NS.coverage():find("isn't answering"), "and it says so")
	for _, line in ipairs(a.say) do ok(not line:find("No player named"), "no 'not found' lines") end
	b.closed = nil M.run(130)
	eq(n(a.NS.scouted), 1, "and back")
	a.NS.scoutSet("off") eq(a.NS.scouted, nil, "off") M.run(200)
	local c = #M.hidden M.run(200) eq(#M.hidden, c, "then nothing is sent")
end)
test("scout: strangers and oddities", function()
	local a = fit(M.window("Portal Bob", {}))
	a.NS.scoutSet("Pal Light")
	M.event(a, "CHAT_MSG_ADDON", "WuberHUD", "SCOUT~1~rows~Ann One;Stormwind;1;o;5;", "WHISPER", "Evil Person-Realm")
	eq(a.NS.scouted, nil, "someone else is ignored")
	for _, t in ipairs({ "SCOUT~1~rows~;;;;;", "SCOUT~1~rows~Ann", "SCOUT~1~rows~Ann One;Stormwind;x;o;5;", "SCOUT~2~rows~Ann One;Stormwind;1;o;5;", "SCOUT", "FREE~1" }) do
		M.event(a, "CHAT_MSG_ADDON", "WuberHUD", t, "WHISPER", "Pal Light-Realm")
	end
	eq(n(a.NS.scouted), 0, "broken rows are left out")
end)
test("scout: not set up, nothing sent", function()
	local a = fit(M.window("Portal Bob", {})) drv(a, "Ann One") M.run(300)
	eq(#M.hidden, 0, "silent") eq(a.NS.drivers(), a.W.drivers, "and Wuber's own list as it was")
end)
test("warning: only some drivers", function()
	local a = fit(M.window("Portal Bob", {}))
	local counts = { [1] = 1, [6] = 9, [8] = 2, [10] = 2 }
	a.W.Mod = function(m) return m == "Net.ChannelSlots" and { named = function() return counts end } or {} end
	a.W.ChannelSlots = function() return { role = "driver", place = 6 } end
	M.run(10) ok(a.NS.partial(), "5 of 14 elsewhere (Bob, 2 January)") ok(a.NS.coverage():find("at least 5"), "says how many")
	counts = { [6] = 14, [8] = 2 } M.run(100) ok(a.NS.partial(), "held a while") M.run(120) ok(not a.NS.partial(), "then clears")
	a.W.ChannelSlots = nil M.run(300) ok(not a.NS.partial(), "no such part: no warning")
end)
test("scout: its drivers count in the figures", function()
	local a, b = pair()
	a.db.mode = "on"
	a.W.DriverBeacon = function() return { dest = "Stormwind", price = 10000, state = "open" } end
	a.W.ValidDest, a.W.CleanDest = function(d) return d, true end, function(d) return d end
	a.W.Mod = function() return {} end
	a.W.Drive.IsOpen = function() return true end
	a.W.Drive.RankCount, a.W.Drive.Dest, a.W.Drive.EffectivePrice = function() return 3 end, function() return "Stormwind" end, function() return 10000 end
	local d, e = drv(b, "Ann One", { price = 9000 }), drv(b, "Bea Two", { dest = "Ironforge", rank = 20 })
	M.run(90)
	d.rank, e.rank = 7, 23
	M.run(20)
	local m = a.NS.model
	ok(m and m.status == "OPEN", "driving: " .. tostring(m and m.status))
	eq(m.rivals[1] and m.rivals[1].price, 9000, "on the list of drivers here") ok(m.rivals[1] and m.rivals[1].scout, "marked as the scout's") eq(m.lowest, 9000, "the cheapest")
	eq(m.share.total, 2, "their 2 rides count in the share")
	local iron for _, r in ipairs(m.places.list) do if r.place == "Ironforge" then iron = r end end
	eq(iron and iron.seen, 3, "3 rides in Ironforge")
	-- Bob hears her himself with an older count, then loses her: nothing counts twice
	drv(a, "Ann One", { rank = 6 }) M.run(10) a.W.drivers["ann one"] = nil M.run(10)
	eq(a.NS.model.share.total, 2, "no ride twice")
end)
