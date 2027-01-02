local M, test, ok, eq = ...
-- Life Tap: when the HUD asks for one, and when its button can be clicked
local w = M.window("Portal Bob", {})
local function plan(o)
	local d = { hp = 420, hpMax = 420, mana = 500, manaMax = 560, cost = 150, takes = 65, gives = 65, line = 0, pace = 0 }
	for k, v in pairs(o) do d[k] = v or nil end
	return w.NS.tapPlan(d)
end
test("mana: when it asks", function()
	eq(plan({}).due, nil, "plenty: nothing") eq(plan({}).left, 3, "summons left")
	eq(plan({ mana = 160 }).due, nil, "enough for one and nobody waiting")
	local p = plan({ mana = 160, line = 2 }) eq(p.due, "soon", "two waiting, mana for one") eq(p.taps, 3, "and how many taps: 140 mana short")
	p = plan({ mana = 100 }) eq(p.due, "now", "not enough for a single one") eq(p.taps, 1, "one tap does it")
	eq(plan({ mana = 200, pace = 10 }).due, "soon", "nobody waiting, but ten rides in ten minutes") eq(plan({ mana = 540, line = 9, pace = 40 }).due, nil, "almost full: nothing to gain")
	eq(plan({ cost = false, mana = 50, dry = true }).due, "now", "cost unknown, but the game says there's too little")
end)
test("mana: never too low on health", function()
	for hp = 1, 420 do for _, keep in ipairs({ 0.2, 0.35, 0.9 }) do
		local p = plan({ hp = hp, mana = 20, line = 5, keep = keep })
		if p.can and hp - 65 < 420 * keep then ok(false, "a tap at " .. hp .. " health leaves less than " .. keep) end
		if p.can and hp - 65 * p.taps < 420 * keep then ok(false, p.taps .. " taps at " .. hp .. " are too many") end
	end end
	ok(plan({ hp = 300, mana = 20 }).can, "but it does at 300") ok(not plan({ hp = 200, mana = 20 }).can, "and not at 200")
	ok(not plan({ hp = false, mana = 20 }).can or false, "unknown health: no tap") ok(not plan({ takes = false, mana = 20 }).can, "unknown cost in health: no tap") ok(not plan({ mana = 560 }).can, "full mana: no tap")
end)
-- the real thing: a Warlock in Focus with the tablet up
local function warlock()
	M.reset()
	local g = { hp = 420, mana = 500 }
	local function piece() local f = g.w.env.CreateFrame("Frame") f.SetColor = function() end return f end
	g.w = M.window("Portal Bob", { mode = "on", look = "dash", tablet = true }, nil, function(x) g.w = x return { Text = piece, Rounded = piece, PillFill = piece, Circle = piece, RGB = function() return 1, 1, 1 end, Code = function() return "|cffffffff" end,
		WorldText = function() end, IsLight = function() return false end, SetFont = function() end } end)
	local e, DR = g.w.env, g.w.W.Drive
	e.UnitHealth, e.UnitHealthMax, e.UnitPower, e.UnitPowerMax = function() return g.hp end, function() return 420 end, function() return g.mana end, function() return 560 end
	e.C_Spell = { GetSpellName = function(id) return id == 1454 and "Life Tap" or "Ritual of Summoning" end, GetSpellInfo = function(n) return n == "Life Tap" and { spellID = 1455 } or nil end,
		GetSpellDescription = function() return "Converts 65 health into 65 mana." end, GetSpellPowerCost = function() return { { type = 0, cost = 150 } } end, IsSpellUsable = function() return true, false end }
	e.InCombatLockdown = function() return g.fight end
	DR.IsWarlock, DR.CantSummon, DR.IsOpen, DR.Role, DR.Shards = function() return true end, function() return false end, function() return true end, function() return "driver" end, function() return 20 end
	g.channel = nil e.UnitChannelInfo = function() if g.channel then return "Ritual of Summoning", nil, nil, (M.clock - 1) * 1000, (M.clock + 100) * 1000 end end
	return g
end
test("mana: the button", function()
	local g = warlock() M.run(3)
	local strip, btn, now = g.w.NS.tapFrames()
	for _, err in ipairs(M.errors) do ok(false, tostring(err)) end
	ok(now and now.tap, "knows the spell") eq(now.takes, 65, "what it takes") eq(now.cost, 150, "what a summon costs") ok(btn, "the button is there")
	if not btn then return end
	local at = {} btn.SetAttribute = function(_, k, v) at[k] = v or nil end
	eq(now.due, nil, "nothing asked with 500 mana") eq(g.w.NS.tapSay(), nil, "nothing said")
	g.mana = 100 M.run(1) eq(now.due, "now", "asked") eq(g.w.NS.tapSay(), "Life Tap once", "and said")
	g.hp = 180 M.run(1) eq(at.type, nil, "too low: the click does nothing") eq(g.w.NS.tapSay(), "Health too low for Life Tap: eat or bandage", "and says why")
	g.hp = 420 M.run(1) eq(at.type, "spell", "healthy: it casts") eq(at.spell, "Life Tap", "Life Tap, by name")
	g.channel = true M.run(1) eq(at.type, nil, "never into my own summon") eq(now.due, nil, "nor asked for") g.channel = nil M.run(1) eq(at.type, "spell", "after it again")
	g.fight = true g.hp = 100 local touched btn.SetAttribute = function() touched = true end btn.Hide = function() touched = true end btn.SetPoint = btn.Hide M.run(2) eq(touched, nil, "nothing protected is touched in combat")
	eq(#M.errors, 0, "no errors")
end)
test("mana: not for everyone", function()
	local g = warlock() g.w.W.Drive.Shards = function() return 0 end g.mana = 20 M.run(3) local _, _, now = g.w.NS.tapFrames() eq(now.due, nil, "no shards, so somebody else summons")
	g = warlock() g.w.W.Drive.IsWarlock = function() return false end M.run(3) local _, btn = g.w.NS.tapFrames() eq(btn, nil, "no Warlock: no button")
	g = warlock() g.w.env.UnitHealth = function() return nil end g.mana = 20 M.run(3) _, btn, now = g.w.NS.tapFrames() ok(not now.plan.can, "health kept secret: it can't be clicked")
	g = warlock() g.w.NS.tapSet("off") g.mana = 20 M.run(8) _, btn, now = g.w.NS.tapFrames() eq(now.due, nil, "turned off") g.w.NS.tapSet("60%") eq(g.w.env.WuberHudDB.tapKeep, 60, "a limit of your own") g.w.NS.tapSet("5") eq(g.w.env.WuberHudDB.tapKeep, 20, "never under 20")
end)
test("mana: the spell's text not there yet", function()
	local g = warlock() local text = "" g.w.env.C_Spell.GetSpellDescription = function() return text end g.mana = 20 M.run(3)
	local strip, btn, now = g.w.NS.tapFrames() ok(not now.plan.can, "not before it's known what a tap takes") eq(strip.face.word.text, "Reading the spell", "says so") eq(g.w.NS.tapSay(), nil, "no wrong word about health")
	text = "Converts |cffffffff1,065|r health into |cffffffff1,278|r mana." g.hp = 420 M.run(6) eq(now.takes, 1065, "read through colours and commas") eq(now.gives, 1278, "both") ok(not now.plan.can, "and far too much for this one") eq(#M.errors, 0, "no errors")
end)
-- Forever: my own health and mana are secret. A secret here is a value that can't be counted with, as in the game
local function hush(g)
	local e = g.w.env
	local secret = function(v) return setmetatable({ v = v }, { __lt = function() error("compared a secret") end, __add = function() error("counted with a secret") end }) end
	e.type = function(v) return type(v) == "table" and getmetatable(v) and rawget(v, "v") and "number" or type(v) end
	e.UnitHealth, e.UnitPower = function() return secret(g.hp) end, function() return secret(g.mana) end
	g.w.W.Num = function(v) if type(v) == "number" then return v end end
	e.C_CurveUtil = { CreateCurve = function() local c = { p = {} } function c:AddPoint(x, y) assert(x >= 0 and x <= 1 and (#self.p == 0 or x > self.p[#self.p][1]), "points in order") self.p[#self.p + 1] = { x, y } end
		function c:at(x) local a = self.p[1] for _, b in ipairs(self.p) do if b[1] >= x then return b[1] == a[1] and b[2] or a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1]) end a = b end return a[2] end return c end }
	e.UnitHealthPercent = function(_, _, c) return secret(c:at(g.hp / 420)) end
	e.UnitPowerPercent = function(_, _, _, c) return secret(c:at(g.mana / 560)) end
end
local function shown(list) local out = {} for i, f in ipairs(list) do if f.shown and f.a and f.a.v > 0.5 then out[#out + 1] = i end end return table.concat(out, ",") end
test("mana: hidden by the game", function()
	local g = warlock() hush(g) g.w.NS.focusOn = function() return true end M.run(3)
	for _, x in ipairs(M.errors) do ok(false, tostring(x)) end
	local strip, btn, now = g.w.NS.tapFrames() ok(now.hidden, "hidden") eq(now.hp, nil, "no number") ok(strip and btn, "strip and button") if not btn then return end
	for _, f in ipairs(strip.asks) do f.SetAlpha = function(self, a) self.a = a end end for _, f in ipairs(strip.lefts) do f.SetAlpha = strip.asks[1].SetAlpha end strip.stop.SetAlpha = strip.asks[1].SetAlpha
	local at = {} btn.SetAttribute = function(_, k, v) at[k] = v or nil end btn.live = nil
	local function see() M.run(0.4) return shown(strip.asks), shown(strip.lefts), shown({ strip.stop }) end
	local a, l, s = see() eq(a, "", "500 mana: no tap asked") eq(l, "4", "3 summons") eq(s, "", "healthy") eq(at.type, "spell", "and the button works")
	g.mana = 100 a, l = see() eq(a, "1", "100: one tap") eq(l, "1", "none left")
	for i = 1, 3 do local c = M.book(g.w, "Rider " .. ("abc"):sub(i, i)) end
	a = see() eq(a, "6", "three waiting, 350 short: the most there is a label for") g.mana = 330 a, l = see() eq(a, "2", "120 short of three: two taps") eq(l, "3", "2 summons")
	for mana = 0, 560 do g.mana = mana for _, f in ipairs(strip.lefts) do if f.curve then f.a = { v = f.curve:at(mana / 560) } end end local one = shown(strip.lefts) if one ~= tostring(math.floor(mana / 150) + 1) then ok(false, "at " .. mana .. " mana it says " .. one) break end end
	for hp = 1, 420 do local low = strip.stop.curve:at(hp / 420) > 0.5 if low ~= (hp - 65 < 420 * 0.35) then ok(false, "the warning at " .. hp .. " health is wrong") break end end
	g.hp = 200 _, _, s = see() eq(s, "1", "HEALTH LOW over it") g.hp = 420
	g.channel = true see() eq(at.type, nil, "locked in a summon") eq(strip.face.word.text, "After this cast", "and says so") eq(strip.stop.shown, false, "nothing over that") g.channel = nil see() eq(at.type, "spell", "and back")
	eq(g.w.NS.tapSay(), nil, "the card stays quiet on what can't be known") g.w.env.C_Spell.IsSpellUsable = function() return false, true end see() eq(g.w.NS.tapSay(), "Not enough for a summon: Life Tap", "but the game says when a summon won't go")
	local said = #g.w.say g.w.NS.tapSet("") ok(#g.w.say >= said + 2, "and can tell what it knows")
	g.w.env.C_CurveUtil = nil strip.stop.veil = nil see() eq(at.type, nil, "no warning possible: no button") eq(strip.face.word.text, "Health unknown", "and says why") eq(#M.errors, 0, "no errors")
end)
test("mana: what comes back", function()
	local N = w.NS
	local function near(a, b) return math.abs(a - b) < 0.01 end
	local seen = {} local rest, cast = N.regenSeen(seen, { base = 10, casting = 3 }) ok(rest == 10 and cast == 3, "a game that tells them apart")
	seen = {} rest, cast = N.regenSeen(seen, { base = 9, casting = 9 }) ok(rest == 9 and cast == 0, "one number for both: nothing promised while casting")
	rest, cast = N.regenSeen(seen, { base = 0, casting = 0, sinceCast = 2 }) ok(rest == 9 and cast == 0, "0 after a cast isn't the resting figure")
	seen = {} N.regenSeen(seen, { base = 9, casting = 9, wisdom = 2 }) rest, cast = N.regenSeen(seen, { base = 0, casting = 0, sinceCast = 2, wisdom = 2 }) ok(rest == 11 and cast == 2, "the blessing isn't in it: added")
	seen = {} N.regenSeen(seen, { base = 9, casting = 9, wisdom = 2 }) rest, cast = N.regenSeen(seen, { base = 2, casting = 2, sinceCast = 2, wisdom = 2 }) ok(rest == 9 and cast == 2, "it is in it: not counted twice")
	rest = N.regenSeen(seen, { base = 7, casting = 7, wisdom = 0 }) eq(rest, 7, "the blessing ran out: measured anew") eq(N.regenSeen({}, {}), 0, "hidden: nothing counted")
	ok(near(N.regenIn({ restRate = 10, castRate = 2 }, 15), 110), "5 s slow, 10 s fast") ok(near(N.regenIn({ restRate = 10, castRate = 2 }, 3), 6), "a short gap")
end)
test("mana: a raid of six", function()
	-- as it really goes: summon after summon, `every` s apart, regaining in between. The advice must be enough, and not wildly too much
	local N, o = w.NS, { hpMax = 900, manaMax = 2000, cost = 300, takes = 114, gives = 114, restRate = 9, castRate = 2, every = 15, pace = 0 }
	local function through(mana, riders) for i = 1, riders do if mana < 300 then return false end mana = math.min(2000, mana - 300 + 2 * 5 + 9 * 10) end return true end
	for riders = 1, 8 do o.line = riders local goal = N.tapGoal(o) ok(through(goal, riders), riders .. " riders on " .. goal .. " mana") ok(not through(goal - 2, riders), "and not on less") end
	local b = N.tapBands(o) for n = 1, 8 do local m = b.lefts[n + 1][1] * 2000 ok(through(m + 0.01, n) and not through(m - 2, n), n .. " summons is the truth") end
	o.line = 6 o.manaMax = 900 b = N.tapBands(o) ok(b.taps[1][2] * 900 > 780, "a small bar and six waiting: tap from the start") ok(b.taps[1][2] * 900 <= 786.1, "but never into a full bar")
	o.every = 40 b = N.tapBands(o) ok(b.steady, "slow enough to keep up") ok(math.abs(b.taps[1][2] * 900 - 300) < 0.01, "then only asked when one won't go") eq(b.lefts[2], nil, "no count needed")
end)
test("mana: how far apart my summons are", function()
	local g = warlock() g.w.W.Mod = function() return {} end local DR = g.w.W.Drive M.run(2) eq(g.w.NS.tapEvery(), 15, "until it's seen")
	local a = M.book(g.w, "Ann One") local function go() M.fire(g.w, "DRIVE_RITUAL", "x", "c", { mine = true }) end
	go() M.run(20) go() M.run(24) go() eq(math.floor(g.w.NS.tapEvery() + 0.5), 20, "back to back with somebody waiting") DR.customers = {} go() M.run(60) go() M.run(50) go()
	ok(g.w.NS.tapEvery() < 25, "a quiet spell doesn't count") M.fire(g.w, "DRIVE_RITUAL", "x", "c", { mine = false }) eq(M.errors[1], nil, "no errors")
	g = warlock() hush(g) local e = g.w.env e.GetManaRegen = function() return 9, 9 end e.C_Spell.GetSpellDescription = function(id) return id == 77 and "Restores 10 mana every 5 seconds for 1 hour." or "Converts 65 health into 65 mana." end
	e.C_UnitAuras = { GetAuraDataBySpellName = function() return { spellId = 77 } end } M.run(3) local _, _, now = g.w.NS.tapFrames() eq(now.wisdom, 2, "the blessing, a second") eq(now.restRate, 9, "at rest")
	M.fire(g.w, "DRIVE_RITUAL", "x", "c", { mine = true }) M.run(3) eq(now.castRate, 0, "still casting: nothing known yet") e.GetManaRegen = function() return 0, 0 end M.event(g.w, "UNIT_SPELLCAST_SUCCEEDED", "player", "-", 698) M.run(3) eq(now.castRate, 2, "after a cast: the blessing alone") eq(now.restRate, 11, "and on top at rest") eq(M.errors[1], nil, "no errors")
end)
