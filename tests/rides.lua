local M, test, ok, eq = ...
local DAY = 86400
local function driver(every, more)
	local g = { every = every, picks = 0 }
	for k, v in pairs(more or {}) do g[k] = v end
	local w = M.window("Portal Bob", { gifts = g })
	M.run(5)
	return w
end
local function ask(w, who, text) M.event(w, "CHAT_MSG_WHISPER", text or "!free", who) local c = M.chat[#M.chat] return c and c.to == who and c.text or nil end

test("rides: every 3rd", function()
	local w = driver(3)
	ok(not M.ride(w, "Ann One").gifted, "the 1st is paid")
	eq(M.tally(w, "Ann One").paid, 1, "and counted")
	ok(not M.ride(w, "Ann One").gifted, "the 2nd is paid")
	ok(M.ride(w, "Ann One").gifted, "the 3rd is free")
	eq(M.tally(w, "Ann One").paid, 0, "and the count starts again")
	eq(M.tally(w, "Ann One").free, 1, "one free ride noted")
	ok(not M.ride(w, "Ann One").gifted, "the 4th is paid")
end)
test("rides: every 2nd to 5th, and off", function()
	for _, n in ipairs({ 2, 4, 5 }) do
		M.reset()
		local w = driver(n)
		for i = 1, n - 1 do ok(not M.ride(w, "Ann One").gifted, "every " .. n .. ": ride " .. i .. " is paid") end
		ok(M.ride(w, "Ann One").gifted, "every " .. n .. ": ride " .. n .. " is free")
	end
	M.reset()
	local w = driver(0)
	for _ = 1, 6 do ok(not M.ride(w, "Ann One").gifted, "off: never free") end
end)
test("rides: riders are kept apart", function()
	local w = driver(3)
	M.ride(w, "Ann One") M.ride(w, "Ann Two")
	eq(M.tally(w, "Ann One").paid, 1, "one each") eq(M.tally(w, "Ann Two").paid, 1, "one each")
end)
test("rides: what doesn't count", function()
	local w = driver(3)
	M.pay(w, "Ann One") M.run(30) M.pay(w, "Ann One", 2500)
	eq(M.tally(w, "Ann One").paid, 1, "a tip just after is the same ride")
	M.pay(w, "Bea Two", 0)
	ok(not M.tally(w, "Bea Two"), "nothing paid")
	M.pay(w, "Bea Two", 10000, false)
	ok(not M.tally(w, "Bea Two"), "paid to another driver of the crew")
end)
test("rides: changing the number", function()
	local w = driver(5)
	M.ride(w, "Ann One") M.ride(w, "Ann One")
	w.db.gifts.every = 3
	ok(M.ride(w, "Ann One").gifted, "5th to 3rd: everyone keeps their count")
end)
test("rides: gone after 14 days", function()
	local w = driver(3)
	M.ride(w, "Ann One") M.ride(w, "Ann One")
	M.close(w)
	M.clock = M.clock + 13 * DAY
	w = M.window("Portal Bob", w.db) M.run(5)
	eq(M.tally(w, "Ann One") and M.tally(w, "Ann One").paid, 2, "still there after 13 days")
	M.close(w)
	M.clock = M.clock + 1.1 * DAY
	w = M.window("Portal Bob", w.db) M.run(5)
	ok(not M.ride(w, "Ann One").gifted, "after 14 days the count is gone")
	eq(M.tally(w, "Ann One").paid, 1, "and starts from one")
end)
test("rides: riders of the shift", function()
	local w = driver(0)
	w.db.shiftNow = { rides = { { k = "ann one", n = "Ann One", t = M.base } }, unpaid = {}, places = {}, start = M.base, seen = M.base, open = 0, below = 0, above = 0, under = 0, atTop = 0 }
	eq(#w.NS.giftShiftEnd({ start = 1 }), 0, "off: nobody is picked")
	eq(#w.NS.giftPick(3, 0), 1, "picked, and only who rode")
	ok(M.ride(w, "Ann One").gifted, "their next is free")
	ok(not M.ride(w, "Ann One").gifted, "once")
	w.db.gifts.owed["bea two"] = { name = "Bea Two", at = M.base + math.floor(M.clock) - 15 * DAY }
	ok(not M.ride(w, "Bea Two").gifted, "not after 14 days")
end)
test("rides: a new user gives nothing away", function()
	local w = M.window("Portal Bob", {})
	M.run(5)
	for _ = 1, 6 do ok(not M.ride(w, "Ann One").gifted, "no free rides") end
	eq(w.db.gifts.picks, 0, "riders of the shift are off")
	for _, id in ipairs({ "generous", "chill", "balanced", "busy", "gold" }) do w.NS.styleSet(id) eq(w.db.gifts.picks, 0, id .. " leaves them off") end
	eq(#M.hidden, 0, "and nobody is whispered")
end)
test("rides: shared by two summoners", function()
	local a, b = M.window("Portal Bob", { gifts = { every = 3, picks = 0 } }), M.window("Portal Matt", { gifts = { every = 3, picks = 0 } })
	M.run(5)
	a.NS.giftShare("Portal Matt") b.NS.giftShare("Portal Bob") M.run(30)
	M.ride(a, "Ann One") M.ride(b, "Ann One")
	eq(M.tally(a, "Ann One").paid, 2, "one with each is two") eq(M.tally(b, "Ann One").paid, 2, "on both")
	ok(M.ride(b, "Ann One").gifted, "free with the second")
	ok(not M.ride(a, "Ann One").gifted, "and not again with the first")
	b.closed = true M.ride(a, "Bea Two") M.ride(a, "Bea Two") b.closed = false M.run(150)
	eq((M.tally(b, "Bea Two") or {}).paid, 2, "catches up after being away")
	M.lose = 0.4
	for i = 1, 60 do M.ride(math.random() < 0.5 and a or b, "Rider" .. math.random(15) .. " Test") end
	M.lose = 0 M.run(400)
	for k, e in pairs(a.db.gifts.tally) do eq((b.db.gifts.tally[k] or {}).paid or 0, e.paid, "both agree on " .. k .. " though messages were lost") end
	local before = M.tally(a, "Ann One").paid
	M.event(a, "CHAT_MSG_ADDON", "WUBERHUDGIFT", "R~1~Ann One;" .. (M.base + 1) .. ";" .. (M.base + math.floor(M.clock)) .. ";;;;;", "WHISPER", "Evil Person")
	eq(M.tally(a, "Ann One").paid, before, "a stranger can't change the count")
end)

test("!free: the answer", function()
	local w = driver(3)
	ok((ask(w, "Ann One") or ""):find("2 more paid rides to a free one", 1, true), "a new rider: 2 to go")
	M.ride(w, "Ann One")
	ok((ask(w, "Ann One") or ""):find("1 more paid ride to a free one", 1, true), "after one: 1 to go")
	M.ride(w, "Ann One")
	ok((ask(w, "Ann One") or ""):find("your next ride is FREE!", 1, true), "after two: free")
	w.db.gifts.every = 0 M.run(61)
	ok((ask(w, "Ann One") or ""):find("no free ride waiting", 1, true), "off: says so")
	eq(M.chat[1].kind, "WHISPER", "only by whisper")
end)
test("!free: once a minute", function()
	local w = driver(3)
	ask(w, "Ann One") ask(w, "Ann One", "!gift") M.run(55) ask(w, "Ann One")
	eq(#M.chat, 1, "one answer in a minute, whichever word")
	ask(w, "Bea Two")
	eq(#M.chat, 2, "another rider is answered")
	M.run(6) ask(w, "Ann One")
	eq(#M.chat, 3, "and again after a minute")
end)
test("!free: the words", function()
	local w = driver(3)
	for i, t in ipairs({ "!free", " !FREE ", "free?", "!gift", "!gifts" }) do ask(w, "Rider" .. i .. " Test", t) end
	eq(#M.chat, 5, "all five are understood")
	for _, t in ipairs({ "free", "is it free", "summon", "!freebie", "" }) do ask(w, "Cat Three", t) end
	eq(#M.chat, 5, "ordinary talk isn't answered")
	w.db.gifts.command = false ask(w, "Dan Four")
	eq(#M.chat, 5, "nor anything when it's off")
end)
test("!free: never their gold, never too long", function()
	local w = driver(3)
	for i = 1, 3 do table.insert(w.W.db.drive.log.rides, ("%d,%d,Ann Withaverylongname,1,1,1,1"):format(M.base - i * 100, 77777)) end
	table.insert(w.W.db.drive.log.rides, ("%d,77777,Ann Withaverylongname,1,1,1,1"):format(M.base - 15 * DAY))
	for _ = 1, 12 do w.NS.giftArrived("Ann Withaverylongname", 200) end
	w.NS.giftShare("Averylongfirstname Averylongsurname")
	local line = ask(w, "Ann Withaverylongname") or ""
	ok(line:find("3 rides with me", 1, true), "14 days of rides")
	ok(not line:lower():find("gold") and not line:find("7.7", 1, true), "no amount")
	ok(#line <= 250, "fits in a whisper")
end)
