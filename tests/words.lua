local M, test, ok, eq = ...
-- Texts go through L["..."]. English comes out as it is; in another language the HUD decides the same.
local function odd(text) return "<" .. text:gsub("%%%%", "%%%%"):gsub("|c%x%x%x%x%x%x%x%x", "%0") .. ">" end
local function run(words)
	M.reset()
	local w = M.window("Portal Bob", { mode = "on", gifts = { every = 3, picks = 0 } }, words)
	local W = w.W
	W.SamePlace = function(a, b) return a:lower() == b:lower() end
	W.Mod = function() return {} end
	W.ValidDest, W.CleanDest = function(d) return d, true end, function(d) return d end
	W.DriverBeacon = function() return { dest = "Stormwind", price = 10000, state = "open" } end
	W.Drive.IsOpen, W.Drive.RankCount = function() return true end, function() return 3 end
	W.Drive.Dest, W.Drive.EffectivePrice, W.Drive.SetPrice = function() return "Stormwind" end, function() return 10000 end, function() end
	W.DriverList.PlaceSummary = function() return { { place = "Stormwind", drivers = 2, open = 2, busy = 0, waiting = 0, mine = true } } end
	for i = 1, 12 do local n = "Driver" .. i .. " X" W.drivers[n:lower()] = { name = n, dest = "Stormwind", price = 12500 + i * 100, state = "open", rank = 5, heard = M.clock, told = i > 9 or nil } end
	for i = 1, 30 do for _, d in pairs(W.drivers) do d.heard = M.clock if i % 3 == 0 and not d.told then d.rank = d.rank + 1 end end M.run(30) end
	M.ride(w, "Ann One") M.ride(w, "Ann One") M.run(20)
	w.NS.debugDrivers() w.NS.scoutSet("") w.NS.giftShare("")
	local m = w.NS.model
	local share, got = m.share, {}
	for _, l in ipairs(m.lights) do got[#got + 1] = l.colour and l.colour[1] .. "" or "?" end
	return ("%s %s %s %s %s %s"):format(tostring(m.best), tostring(m.top), m.status, share.total, #m.rivals, table.concat(got, ",")), M.told("Ann One"), w
end
test("words: English as it is, and the same decisions in any language", function()
	local plain, told = run(nil)
	ok(#M.errors == 0, "English runs") eq(told, "FREE~1", "the free ride is told")
	local other, toldOther, w = run(odd)
	eq(other, plain, "the same price, share, lights and list") eq(toldOther, told, "the same message to the rider")
	local seen = 0 for _, line in ipairs(w.say) do if line:find("<", 1, true) then seen = seen + 1 end end
	ok(seen > 5, "and the other language is what shows")
	eq(w.NS.giftStats and tostring(w.NS.giftStats("Ann One")):find("<", 1, true), nil, "what riders are told stays as written")
end)

test("words: a line is said shorter, never cut off", function()
	local w = M.window("Portal Bob", {})
	local fs = { SetText = function(self, t) self.text = t end, GetStringWidth = function(self) return #self.text * 6 end }
	local function say(...) w.NS.fitFirst(fs, 132, ...) return fs.text end
	eq(say("7 of 77 rides at this price", "7 of 77 at this price", "7 of 77 rides"), "7 of 77 at this price", "the longest that fits")
	eq(say("7 rides at this price", "7 at this price"), "7 rides at this price", "all of it when there's room")
	eq(say("a wording that is far too long here", "another that is too long as well", "107 of 1077 rides"), "107 of 1077 rides", "the short one last")
end)
