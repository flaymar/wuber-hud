-- lua tests/run.lua : every test, in a few seconds. tools/check.py runs it too.
local here = arg[0]:gsub("[^/\\]*$", "")
local M = dofile(here .. "wow.lua")
local passed, failed = 0, {}
local group
local function ok(is, what)
	if is then passed = passed + 1 else failed[#failed + 1] = group .. ": " .. what end
end
local function eq(got, want, what) ok(got == want, ("%s (got %s, wanted %s)"):format(what, tostring(got), tostring(want))) end
local function test(name, fn)
	group = name
	M.reset()
	local good, err = xpcall(fn, debug.traceback)
	if not good then failed[#failed + 1] = name .. ": stopped: " .. err end
	for _, e in ipairs(M.errors) do failed[#failed + 1] = name .. ": error in the add-on: " .. e end
end
for _, file in ipairs({ "price", "rides", "whisper", "drivers", "scout", "honest", "lists", "words", "crew", "crewview", "evidence", "mana" }) do assert(loadfile(here .. file .. ".lua"))(M, test, ok, eq) end
if #failed > 0 then print(#failed .. " failed, " .. passed .. " passed\n" .. table.concat(failed, "\n")) os.exit(1) end
print(passed .. " tests passed")
