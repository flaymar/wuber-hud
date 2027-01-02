local M, test, ok, eq = ...
-- "My crew is all me": gold paid to another character of the crew counts as mine, on the captain's window only, and never twice.
local function win(name, on, captain, gifts)
	local w = M.window(name, { mode = "on", crewMine = on or nil, gifts = gifts or { every = 5, picks = 0 } })
	w.W.Drive.IsCaptain = function() return captain ~= false end
	return w
end
local function paid(w, who) local t = M.tally(w, who) return t and t.paid or 0 end
test("crew: off, as before", function()
	local w = win("Portal Bob", false) M.run(5)
	M.pay(w, "Ann One", 10000, false, "Portal Matt")
	eq(paid(w, "Ann One"), 0, "theirs") ok(w.NS.ours(true), "mine is mine") ok(not w.NS.ours(false), "theirs isn't")
	local sum = { rides = 2, copper = 20000, crewRides = 3, crewCopper = 30000 }
	eq(w.NS.shiftSum(sum), sum, "Wuber's figures as they are")
	local n = 0 w.W.db.drive.log = { rides = { "1,2,A,B,t,2" }, team = { "1,2,A,B,c,c" } } w.NS.rideLines(function() n = n + 1 end) eq(n, 1, "only my lines")
end)
test("crew: on, the captain counts everybody's", function()
	local w = win("Portal Bob", true) M.run(5)
	M.pay(w, "Ann One", 10000, false, "Portal Matt") eq(paid(w, "Ann One"), 1, "paid to Matt")
	M.run(95) M.pay(w, "Ann One", 10000, false, "Click Er") eq(paid(w, "Ann One"), 2, "a trade that went to a clicker")
	M.run(95) M.pay(w, "Ann One") eq(paid(w, "Ann One"), 3, "and mine")
	local sum = { rides = 2, copper = 20000, crewRides = 3, crewCopper = 30000, open = 60 }
	local all = w.NS.shiftSum(sum)
	eq(all.rides, 5, "rides") eq(all.copper, 50000, "gold") eq(all.crewRides, 0, "not named apart as well") eq(all.open, 60, "the rest as it was") eq(sum.rides, 2, "Wuber's own table isn't changed")
	local n, crew = 0, 0 w.W.db.drive.log = { rides = { "1,2,A,B,t,2" }, team = { "1,2,A,B,c,c" } } w.NS.rideLines(function(_, c) n = n + 1 if c then crew = crew + 1 end end) eq(n, 2, "both logs") eq(crew, 1, "the crew's told apart")
	eq(w.NS.shiftSum(nil), nil, "no shift, no error")
end)
test("crew: on, but not the one who leads", function()
	local w = win("Portal Matt", true, false) M.run(5)
	M.pay(w, "Ann One", 10000, false, "Portal Bob") eq(paid(w, "Ann One"), 0, "Bob's window counts that one")
	M.pay(w, "Bea Two") eq(paid(w, "Bea Two"), 1, "my own still counts")
end)
test("crew: with free rides shared, never twice", function()
	local a, b = win("Portal Bob", true, true), win("Portal Matt", true, false)
	a.NS.giftShare("Portal Matt") b.NS.giftShare("Portal Bob") M.run(70)
	-- Matt takes the gold: both windows hear of it
	M.pay(b, "Ann One") M.run(3) M.pay(a, "Ann One", 10000, false, "Portal Matt") M.run(70) -- (moments apart, as in the game)
	eq(paid(b, "Ann One"), 1, "Matt: one") eq(paid(a, "Ann One"), 1, "Bob: one, not two")
	-- a clicker takes it
	M.run(95) M.pay(b, "Ann One", 10000, false, "Click Er") M.run(3) M.pay(a, "Ann One", 10000, false, "Click Er") M.run(70)
	eq(paid(a, "Ann One"), 2, "Bob counts it") eq(paid(b, "Ann One"), 2, "and Matt hears it from him, once")
	-- Bob takes it
	M.run(95) M.pay(a, "Ann One") M.run(3) M.pay(b, "Ann One", 10000, false, "Portal Bob") M.run(70)
	eq(paid(a, "Ann One"), 3, "Bob's own") eq(paid(b, "Ann One"), 3, "the same at Matt's")
end)
test("crew: the command", function()
	local w = win("Portal Bob", false) M.run(5)
	w.NS.crewSet("on") ok(w.db.crewMine, "on") ok(w.NS.crewOn(), "and it counts") w.NS.crewSet("off") eq(w.db.crewMine, nil, "off") w.NS.crewSet("") w.NS.crewSet("what") eq(w.db.crewMine, nil, "only on and off change it")
end)
test("crew: the stats by price", function()
	local w = win("Portal Bob", true) M.run(5)
	local env = w.env
	w.W.PlaceLabel = function(d) return d end
	local t = env.time()
	w.db.priceTime = { [env.date("%Y%m%d", t)] = { ["Stormwind|10000"] = 3600 } }
	w.db.crewPaid = { { t = t, n = w.W.Key("Cat Three"), p = 10000 } }
	w.W.db.drive.log = { rides = { t .. ",10000,Ann One,Stormwind,t,10000,1" }, team = {
		t .. ",10000,Bea Two,Stormwind,portal matt,portal matt,1",   -- before the price was kept: exactly what I asked there
		t .. ",12500,Cat Three,Stormwind,portal matt,portal matt,1", -- the price was kept: 1 gold and a tip
		t .. ",12500,Dot Four,Stormwind,portal matt,portal matt,1",  -- price unknown: left out
		t .. ",2500,Bea Two,Stormwind,portal matt,portal matt,0" } } -- more gold for a ride: unknown too
	local p = w.NS.statsOf(7)[1].prices[10000]
	eq(p.rides, 3, "mine, and two of the crew's") eq(p.copper, 32500, "with the tip") eq(p.sec, 3600, "the time once")
	w.db.crewMine = nil
	p = w.NS.statsOf(7)[1].prices[10000] eq(p.rides, 1, "off: only mine")
end)
test("crew: Bob's window hears of it before Matt's", function()
	local a, b = win("Portal Bob", true, true), win("Portal Matt", true, false)
	a.NS.giftShare("Portal Matt") b.NS.giftShare("Portal Bob") M.run(70)
	M.pay(a, "Ann One", 10000, false, "Portal Matt") M.run(3) M.pay(b, "Ann One") M.run(70)
	eq(paid(a, "Ann One"), 1, "Bob: one") eq(paid(b, "Ann One"), 1, "Matt: one")
end)
test("crew: everybody's Soul Shards", function()
	local w = win("Portal Bob", false) M.run(5)
	local DR, mine, warlock, order, app = w.W.Drive, 0, true, {}, {}
	local matt, farra = w.W.Key("Portal Matt"), w.W.Key("Farra Flame")
	w.W.Full = function(n) return n end w.W.Me = function() return "Portal Bob" end
	DR.Shards, DR.IsWarlock, DR.CantSummon = function() return mine end, function() return warlock end, function() return false end
	DR.CastOrder, DR.SummonerHasApp, DR.Online = function() return order end, function(k) return app[k] == true end, function(u) return u ~= "gone" end
	DR.units, DR.peers = { [matt] = "party1", [farra] = "party2" }, { [matt] = { name = "Portal Matt", shards = 54 }, [farra] = { name = "Farra Flame", shards = 3 } }
	local function look() local n, list, unknown = w.NS.crewShards() return n, list and #list, unknown end
	local n, who, unknown = look() eq(n, 0, "alone: mine") eq(who, 1, "just me") eq(unknown, false, "known")
	order, app = { w.W.myKey, matt }, { [matt] = true }
	n, who, unknown = look() eq(n, 54, "Matt's count (2 January)") eq(who, 2, "both, me once") eq(unknown, false, "known")
	eq(w.NS.shardCount(), 54, "the price steps go by it") mine = 2 eq(look(), 56, "added up")
	DR.units[matt] = "gone" eq(look(), 2, "offline: left out") DR.units[matt] = "party1"
	order, app[farra] = { matt, farra }, nil
	n, who, unknown = look() eq(n, 56, "one without Wuber adds nothing") eq(who, 3, "but is named") eq(unknown, true, "and it's known that it isn't known") eq(w.NS.shardCount(), 999, "no saving of shards then")
	app[farra] = true DR.peers[farra].shards = -1 n, who, unknown = look() eq(unknown, true, "never said") DR.peers[farra] = nil ok(pcall(look), "no window of theirs: no error")
	warlock, order = false, { matt } eq(look(), 54, "I needn't be a Warlock") order = {} eq(look(), nil, "nobody who can summon")
	DR.CastOrder, DR.units, DR.peers = nil, nil, nil warlock = true eq(look(), 2, "another Wuber without these: mine, as before")
end)
