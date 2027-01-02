local M, test, ok, eq = ...
-- Heard and reported: what Traffic says of a place, and that hearsay never moves a price.
local function window()
	local w = M.window("Portal Bob", { mode = "on" })
	local W = w.W
	W.SamePlace = function(a, b) return a:lower() == b:lower() end
	W.Mod = function() return {} end
	W.ValidDest, W.CleanDest = function(d) return d, true end, function(d) return d end
	W.DriverBeacon = function() return { dest = "Stormwind", price = 10000, state = "open" } end
	W.Drive.IsOpen, W.Drive.RankCount = function() return true end, function() return 3 end
	W.Drive.SetPrice = function() end
	W.Drive.Dest, W.Drive.EffectivePrice = function() return "Stormwind" end, function() return 10000 end
	W.DriverList.PlaceSummary = function()
		local e = { place = "Stormwind", drivers = 1, open = 1, busy = 0, waiting = 0, mine = true }
		for _, d in pairs(W.drivers) do e[d.state] = e[d.state] + 1 e.drivers = e.drivers + 1 end
		return { e }
	end
	return w
end
local function add(w, n, o)
	for i = 1, n do
		local name = (o.told and "Told" or "Own") .. i .. (o.tag or "") .. " One"
		local d = { name = name, dest = "Stormwind", price = o.price or 12000, state = o.state or "open", rank = not o.told and 5 or nil, heard = M.clock - (o.age or 0), told = o.told }
		w.W.drivers[name:lower()] = d
	end
end
local function words(w) return w.NS.trafficWords(w.NS.trafficPlaces()[1]) end
test("honest: heard and reported", function()
	local w = window()
	M.run(1000) -- (so a row can be old)
	eq(words(w), "only you", "nobody else")
	add(w, 2, {}) eq(words(w), "2 heard", "no second-hand rows: only the label")
	add(w, 5, { told = true }) eq(words(w), "2 heard · 5 reported", "both")
	add(w, 3, { told = true, age = 301, tag = "x" }) eq(words(w), "2 heard · 5 reported", "older than 5 minutes: not counted")
	add(w, 1, { told = true, age = 299, tag = "y" }) eq(words(w), "2 heard · 6 reported", "just inside 5 minutes")
	add(w, 1, { state = "busy", tag = "z" }) eq(words(w), "3 heard · 6 reported, 1 busy", "busy as before")
	w.W.drivers["told1 one"].heard = nil eq(words(w), "3 heard · 5 reported, 1 busy", "a row without a time isn't counted")
	w.W.drivers = nil ok(pcall(w.NS.trafficPlaces), "no list at all: no error") w.W.drivers = {}
end)
test("honest: rides landed", function()
	local w = window()
	eq(w.NS.atLeast(39), "39+", "a lower bound") eq(w.NS.atLeast(0), "0", "nothing is nothing") eq(w.NS.atLeast(nil), "0", "nil-safe")
	eq(w.NS.trafficGuess({ heard = 4, reported = 8, z10 = 10 }), 30, "12 drivers for 4") eq(w.NS.trafficGuess({ heard = 2, me = true, reported = 3, z10 = 10 }), 20, "me among those heard")
	eq(w.NS.trafficGuess({ heard = 2, reported = 9, z10 = 10 }), nil, "too few heard to guess from") eq(w.NS.trafficGuess({ heard = 5, reported = 0, z10 = 10 }), nil, "nothing reported")
end)
test("honest: prices don't move by hearsay", function()
	local function price(told)
		M.reset()
		local w = window()
		add(w, 3, { price = 12500 })
		if told then add(w, 5, { told = true, price = 7000 }) add(w, 2, { told = true, price = 30000, tag = "h" }) end
		M.run(1500)
		for _, d in pairs(w.W.drivers) do d.heard = M.clock end
		M.run(5)
		local m = w.NS.model
		return ("%s %s %s %s"):format(tostring(m.best), tostring(m.top), tostring(m.bestWhy), tostring(m.boost and m.boost.to)), m.best
	end
	local without, number = price(false)
	ok(number, "there is a price to compare") eq(price(true), without, "the same with and without")
end)
