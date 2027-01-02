local M, test, ok, eq = ...
-- The scrolling list of drivers, the busiest list under the map, and last known ride counts.
local function window()
	local w = M.window("Portal Bob", { mode = "on" })
	local W = w.W
	W.SamePlace = function(a, b) return a:lower() == b:lower() end
	W.Mod = function() return {} end
	W.ValidDest, W.CleanDest = function(d) return d, true end, function(d) return d end
	W.DriverBeacon = function() return { dest = "Stormwind", price = 10000, state = "open" } end
	W.Drive.IsOpen, W.Drive.RankCount = function() return true end, function() return 3 end
	W.Drive.Dest, W.Drive.EffectivePrice = function() return "Stormwind" end, function() return 10000 end
	W.DriverList.PlaceSummary = function() return {} end
	return w
end
local function drv(w, name, o)
	local d = { name = name, dest = "Stormwind", price = 10000, state = "open", rank = 5, heard = M.clock }
	for k, v in pairs(o or {}) do d[k] = v end
	if d.told then d.rank = nil end
	w.W.drivers[name:lower()] = d
	return d
end
test("lists: scrolling", function()
	local w = window()
	local m = { place = "Stormwind", rivals = {} } for i = 1, 20 do m.rivals[i] = {} end
	eq(w.NS.listFrom(m, 8), 0, "starts at the top") eq(w.NS.listFoot(20, 0, 8), "1 to 8 of 20, scroll for more", "says which")
	w.NS.listAt = 99 eq(w.NS.listFrom(m, 8), 12, "stops at the last") eq(w.NS.listFoot(20, 12, 8), "13 to 20 of 20, scroll for more", "the last ones")
	m.rivals = { {}, {} } eq(w.NS.listFrom(m, 8), 0, "a short list doesn't scroll") eq(w.NS.listFoot(2, 0, 8), nil, "and has no line under it")
	eq(w.NS.listFoot(0, 0, 8), "No other drivers here", "nobody")
	for i = 1, 20 do m.rivals[i] = {} end w.NS.listAt = 5 w.NS.listFrom(m, 8) m.place = "Booty Bay" eq(w.NS.listFrom(m, 8), 0, "another place: the top again")
end)
test("lists: busiest first", function()
	local w = window()
	local a, b = drv(w, "Ann One"), drv(w, "Bea Two") drv(w, "Cat Three", { told = true })
	M.run(30) a.rank = 6 b.rank = 8 M.run(10)
	local l = w.NS.hereList(w.NS.model)
	local got = {} for i, e in ipairs(l) do got[i] = e.name .. " " .. (e.unknown and "?" or e.got) end
	eq(table.concat(got, ", "), "Bea Two 3, Ann One 1, You 0, Cat Three ?", "order, with me") ok(l[1].ago and l[1].ago < 15, "when their last ride was") eq(l[3].total, 3, "my own total")
end)
test("lists: the last known count stays", function()
	local w = window()
	local a = drv(w, "Ann One", { rank = 166 }) M.run(30)
	a.told, a.rank = true, nil M.run(10)
	local r = w.NS.model.rivals[1]
	eq(r.rank, 166, "kept") ok(r.rankOld, "marked as old") eq(w.NS.driverSeen("ann one") and select(2, w.NS.driverSeen("ann one")), false, "losing a count is not a ride")
	a.told, a.rank = nil, 166 M.run(10)
	eq(select(2, w.NS.driverSeen("ann one")), false, "nor is getting it back") eq(w.NS.model.share.total, 0, "and none is counted")
	a.rank = 167 M.run(10) eq(select(2, w.NS.driverSeen("ann one")), true, "a real one is")
end)
test("lists: own word before hearsay", function()
	local w = window() drv(w, "Ann One", { told = true }) drv(w, "Zoe Two") M.run(10)
	eq(w.NS.model.rivals[1].name, "Zoe Two", "at the same price")
end)
test("lists: drawing under the map", function()
	local w = window() for i = 1, 20 do drv(w, "Driver" .. i .. " X") end M.run(10)
	w.NS.tabletOn = function() return true end
	local panel, before = w.env.CreateFrame("Frame"), #w.frames
	panel.GetHeight = function() return 400 end w.NS.hereDraw(panel, w.NS.model) eq(#w.frames, before, "no room: nothing drawn")
	panel.GetHeight = function() return 200 end w.NS.hereDraw(panel, w.NS.model)
	local function shows(text) for _, f in ipairs(w.frames) do if f.shown and f.text == text then return true end end return false end
	ok(shows("Busiest here") and not shows("You"), "drawn; I have the fewest rides, so I come last") ok(shows("1 to 11 of 21, scroll for more"), "and how many")
	for i = before + 1, #w.frames do local f = w.frames[i] if f.scripts.OnMouseWheel then for _ = 1, 9 do f.scripts.OnMouseWheel(f, -1) end end end
	ok(shows("11 to 21 of 21, scroll for more"), "the wheel goes to the end and stops") ok(shows("You"), "and there I am")
end)
test("lists: a long place name gives way to the gold", function()
	local w = window()
	local fs = { SetText = function(f, t) f.t = t end, GetUnboundedStringWidth = function(f) return #f.t * 6 end }
	w.NS.fit(fs, "", "Ironforge", " ~41/h", 200) eq(fs.t, "Ironforge ~41/h", "it fits: as it is")
	w.NS.fit(fs, "", "Light's Hope Chapel", " ~41/h", 120) eq(fs.t, "Light's Hop... ~41/h", "cut in the name") ok(#fs.t * 6 <= 120, "and it fits")
	w.NS.fit(fs, "", "Light's Hope Chapel", " ~41/h", 110) eq(fs.t, "Light's H... ~41/h", "never a space before the dots")
	w.NS.fit(fs, "", "Zul\195\169\195\169\195\169\195\169", "", 54) ok(not fs.t:find("\195%.") , "no half letters")
	w.NS.fit(fs, "", "Abcdefgh", " a very long ending indeed", 30) ok(fs.t:find("ending indeed$"), "no endless loop, the ending whole")
end)
