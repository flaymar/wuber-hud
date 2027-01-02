local M, test, ok, eq = ...
-- The price button against what each price got me (NS.judgePrice): { [price] = { my rides, all rides, my seconds, everyone's seconds } }
local function judge(now, prices, low, best)
	M.reset()
	local w = M.window("Portal Bob", {})
	w.W.PlaceLabel = function(p) return p end
	local day = {}
	for p, e in pairs(prices) do day[p] = { on = e[1], tot = e[2], s = e[3] or 7200, ts = e[4] or 72000 } end
	w.db.priceShare = { Stormwind = { [w.env.date("%Y%m%d")] = day } }
	local m = { place = "Stormwind", price = now, bestFrom = low or 10000, best = best or 15000, top = 15000 }
	w.NS.judgePrice(m)
	return m.best, m.evPick, m, w
end
test("evidence: the price in between", function()
	-- Bob, 2 January: 1 gold 25 got 1.23 times the share of 1 gold, 1 gold 50 about half
	local best, how = judge(10000, { [10000] = { 200, 1000 }, [12500] = { 62, 250 }, [15000] = { 26, 250 } })
	eq(best, 12500, "1 gold 25, which was never looked at") eq(how, "sure", "on plenty of rides")
	best, how = judge(10000, { [10000] = { 200, 1000 }, [12500] = { 6, 24 }, [15000] = { 26, 250 } })
	eq(best, 12500, "on few rides too") eq(how, "try", "but as something to try")
	best, how = judge(10000, { [10000] = { 200, 1000 }, [12500] = { 3, 20 }, [15000] = { 26, 250 } }) eq(best, 10000, "3 rides say nothing") eq(how, nil, "no advice on them")
	best = judge(10000, { [10000] = { 200, 1000 }, [12500] = { 30, 250 }, [15000] = { 26, 250 } }) eq(best, 10000, "worse: stay at 1 gold")
	best = judge(10000, { [10000] = { 200, 1000 }, [12500] = { 41, 250 } }, nil, 12500) eq(best, 12500, "a little better and it's the button's own price: as before")
end)
test("evidence: once there", function()
	local best, how = judge(12500, { [10000] = { 200, 1000 }, [12500] = { 62, 250 }, [15000] = { 26, 250 } }) eq(best, 12500, "stays") ok(how, "and says so")
	best, how = judge(12500, { [10000] = { 200, 1000 }, [12500] = { 41, 250 }, [15000] = { 26, 250 } }) eq(best, 12500, "as good as 1 gold: no to and fro") eq(how, "stay", "held")
	best = judge(12500, { [10000] = { 200, 1000 }, [12500] = { 30, 250 }, [15000] = { 26, 250 } }) eq(best, 10000, "it didn't hold up: back to 1 gold")
end)
test("evidence: limits", function()
	local best = judge(10000, { [10000] = { 200, 1000 }, [17500] = { 90, 250 } }) ok(best <= 15000, "never past the shared range")
	best = judge(10000, { [12500] = { 62, 250 } }) ok(best, "1 gold never measured: no error")
	best = judge(10000, { [10000] = { 200, 1000 }, [12500] = { 62, 250, 1200 } }) eq(best, 10000, "under 45 minutes: not yet")
	local _, _, m = judge(10000, {}) eq(m.evPick, nil, "nothing measured: nothing claimed")
end)
test("evidence: the button says when it's still a test", function()
	local function label(rides, shares)
		local _, _, m, w = judge(12500, { [10000] = { 200, 1000 }, [12500] = { rides, shares }, [15000] = { 26, 250 } })
		return (w.NS.bestLabel(m))
	end
	ok(label(12, 48):find("^Testing .* 12 rides so far$"), "few rides: " .. tostring(label(12, 48)))
	ok(label(62, 250):find("earns most here", 1, true), "plenty: " .. tostring(label(62, 250)))
end)
