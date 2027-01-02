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
	local _, btn, now = g.w.NS.tapFrames() ok(not now.plan.can, "not before it's known what a tap takes") eq(btn.word.text, "Reading the spell", "says so") eq(g.w.NS.tapSay(), nil, "no wrong word about health")
	text = "Converts |cffffffff1,065|r health into |cffffffff1,278|r mana." g.hp = 420 M.run(6) eq(now.takes, 1065, "read through colours and commas") eq(now.gives, 1278, "both") ok(not now.plan.can, "and far too much for this one") eq(#M.errors, 0, "no errors")
end)
