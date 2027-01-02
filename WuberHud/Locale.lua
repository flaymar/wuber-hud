-- The words players see, for Wuber HUD and its Companion. Every one goes through L["..."]; its key is the English text, so English
-- needs no list and a text without a translation simply shows in English.
--   A translation goes below as:  if GetLocale() == "deDE" then L["Drivers here"] = "..." end
--   Keep %s, %d, |cff......, |r and \n as they are, in the same order. "python3 tools/check.py --strings" lists every text.
-- Not in here on purpose: what the HUD writes to other players (thank-yous, !free answers, mail), the phrases it looks for in
-- chat, and place names, which are Wuber's.
local _, P = ...
P.L = setmetatable({}, { __index = function(_, text) return text end })
