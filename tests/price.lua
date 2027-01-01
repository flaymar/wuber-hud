local M, test, ok, eq = ...
-- What the button suggests after `minutes` of the same: free = always free, else always busy with a rider waiting
local function watch(w, m, minutes, free)
	local beacon = free and { state = "open", queue = 0, ahead = 0 } or { state = "busy", queue = 1, ahead = 0 }
	for _ = 1, math.max(1, math.floor(minutes * 12)) do
		M.clock = M.clock + 5
		m.best = m.top -- (the HUD works its figures out afresh each time)
		w.NS.boost(m, beacon)
	end
	return m.boost
end
local function me(price, rivals, best) return { status = "OPEN", price = price, rivals = rivals, solo = #rivals == 0, top = best } end
local function rival(price, state) return { price = price, state = state or "open", standing = 4 } end
local function driver(style) local w = M.window("Portal Bob", {}) if style then w.NS.styleSet(style) end return w end

test("price: alone and busy", function()
	local w = driver()
	local m = me(10000, {}, 20000)
	local b = watch(w, m, 11)
	ok(b and b.dir == "up", "suggests going up")
	eq(b and b.to, 12500, "by 25 silver")
	eq(m.best, 12500, "and the button shows that price")
end)
test("price: alone and quiet", function() ok(not watch(driver(), me(10000, {}, 20000), 11, true), "no raise when nobody comes") end)
test("price: alone at the top", function() ok(not watch(driver(), me(20000, {}, 20000), 11), "never over the solo price") end)
test("price: one step at a time", function()
	local w = driver()
	local m = me(10000, {}, 20000)
	watch(w, m, 11)
	w.NS.boostClick(m)
	m.price = 12500
	w.NS.boost(m, { state = "busy", queue = 1 })
	ok(not m.boost, "not again straight after a raise")
	ok(not watch(w, m, 9), "nor within 10 minutes")
	local seen
	for _ = 1, 24 do if watch(w, m, 0.1) then seen = m.boost.to end end
	eq(seen, 15000, "then the next step")
end)
test("price: back down when quiet", function()
	local w = driver()
	local m = me(10000, {}, 20000)
	watch(w, m, 11)
	w.NS.boostClick(m)
	m.price = 12500
	local b = watch(w, m, 12, true)
	ok(b and b.dir == "down", "suggests coming down")
	eq(b and b.to, 10000, "to where the climb began")
	m.price = 10000
	ok(not watch(w, m, 12, true), "and no further")
end)
test("price: others are free", function() ok(not watch(driver("busy"), me(10000, { rival(10000) }), 11), "no raise while another driver sits free") end)
test("price: swamped", function()
	local b = watch(driver("busy"), me(10000, { rival(10000, "busy") }), 11)
	eq(b and b.to, 12500, "everyone busy: a step up, still sharing their fare")
	M.reset()
	ok(not watch(driver("busy"), me(15000, { rival(10000, "busy") }), 11), "never past what still shares it")
end)
test("price: still cheapest", function()
	eq((watch(driver(), me(10000, { rival(20000) }), 11) or {}).to, 12500, "room below the next driver: a step up")
	M.reset()
	ok(not watch(driver("busy"), me(10000, { rival(12500) }), 11), "not up to their price")
end)
test("price: the most a rider pays", function() ok(not watch(driver(), me(100000, {}, 200000), 11), "never over 10 gold") end)
test("price: Generous never raises", function()
	local m = me(10000, {}, 20000)
	ok(not watch(driver("generous"), m, 11), "no step")
	eq(m.best, 10000, "and the button doesn't show a dearer price")
end)
test("price: closed", function() local m = me(10000, {}, 20000) m.status = "PAUSED" ok(not watch(driver(), m, 11), "nothing while paused") end)
test("price: snooze", function()
	local w = driver()
	local m = me(10000, {}, 20000)
	watch(w, m, 11)
	w.NS.boostSnooze()
	ok(not watch(w, m, 1), "quiet after a right-click")
	ok(not watch(w, m, 27), "for 30 minutes")
	local seen
	for _ = 1, 40 do if watch(w, m, 0.1) then seen = true end end
	ok(seen, "then back")
	w.NS.boostSnooze() w.NS.boostSnooze()
	ok(watch(w, m, 0.1), "a second right-click ends it at once")
end)
test("price: kept over a reload", function()
	local w = driver()
	local m = me(10000, {}, 20000)
	watch(w, m, 1)
	m.price = 12500
	watch(w, m, 1)
	w = M.window("Portal Bob", w.db)
	eq(w.db.boostLast.price, 12500, "remembers the price")
	m = me(12500, {}, 20000)
	ok(not watch(w, m, 7), "and the wait goes on")
end)

test("settle: 10 minutes after a cut", function()
	local NS = driver().NS
	ok(not NS.priceSettling(20000, 1000), "the first price: settled")
	ok(not NS.priceSettling(22500, 1010), "a raise counts at once")
	ok(NS.priceSettling(20000, 1020), "a cut: settling")
	ok(NS.priceSettling(20000, 1020 + 599), "for 10 minutes")
	ok(not NS.priceSettling(20000, 1020 + 600), "then settled")
	ok(NS.priceSettling(17500, 2000) and NS.priceSettling(15000, 2500), "a second cut")
	ok(NS.priceSettling(15000, 2700) and not NS.priceSettling(15000, 3100), "starts the 10 minutes again")
end)
test("settle: nothing learnt meanwhile", function()
	local w = driver()
	local function block(unsettled) return { ["*me"] = { s = 300, on = 3, ps = { [10000] = 300 }, unsettled = unsettled }, other = { s = 300, on = 2 } } end
	local db = { blocks = { [1] = block(true), [2] = block(false) } }
	w.NS.shareBlockDone(db, 1, "Stormwind")
	w.NS.shareBlockDone(db, 2, "Stormwind")
	ok(not (w.db.priceShare and w.db.priceShare.Stormwind), "a block while settling is left out")
	w.NS.shareBlockDone(db, 3, "Stormwind")
	local days = w.db.priceShare and w.db.priceShare.Stormwind or {}
	local _, prices = next(days)
	eq(prices and prices[10000] and prices[10000].on, 3, "a settled one counts")
end)
