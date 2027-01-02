local M, test, ok, eq = ...
test("drivers: the debug count", function()
	local w = M.window("Portal Bob", {})
	M.run(5)
	local W, t = w.W, M.clock
	eq(w.NS.driverCount().all, 0, "nobody known")
	W.drivers["portal bob"] = { via = "CHANNEL", heard = t }
	W.drivers["a one"] = { via = "CHANNEL", heard = t - 10, rank = 5, dest = "Stormwind" }
	W.drivers["b two"] = { via = "WHISPER", heard = t - 200, rank = 9, dest = "Booty Bay" }
	W.drivers["c three"] = { via = "WHISPER", heard = t - 1000, told = true, dest = "Stormwind" }
	W.SamePlace = function(a, b) return a == b end
	w.NS.model = { place = "Stormwind" }
	local c = w.NS.driverCount()
	eq(c.all, 3, "the others, not me") eq(c.channel, 1, "on the channel") eq(c.whisper, 1, "by whisper") eq(c.told, 1, "second-hand")
	eq(c.ranked, 2, "with a ride count") eq(c.here, 1, "heard here") eq(c.hereTold, 1, "second-hand here")
	eq(table.concat(c.ages, " "), "1 1 0 1", "ages")
	W.Mod = function(n) return n == "Net.ChannelSlots" and { named = function() return { [1] = 12, [6] = 3 } end } or {} end
	W.ChannelSlots = function() return { role = "driver", place = 6, plan = { { joined = true }, { joined = false } } } end
	W.ChannelStatus = function() return { skippedNow = 5, skips = { refused = 5 }, limit = 18 } end
	local sent = #M.hidden + #M.chat
	w.NS.debugDrivers()
	local all = table.concat(w.say, "\n")
	ok(all:find("12 on number 1, 3 on number 6", 1, true) and all:find("in 1 of the 2", 1, true) and all:find("5 refused", 1, true), "says it") eq(#M.hidden + #M.chat, sent, "and sends nothing")
	W.drivers, W.UI, W.Mod, W.ChannelSlots, W.ChannelStatus = nil, nil, nil, nil, nil
	eq(w.NS.driverCount().all, 0, "nothing breaks when Wuber lacks the parts") w.NS.debugDrivers()
end)
