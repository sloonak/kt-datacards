-- KT HUD: all feedback for players at the top centre, instead of the chat.
-- One entry point, ktHud(color, callout), decides what is shown and to whom:
--   callout = {
--     type    = what the action is (Reposition, Dash, Shoot, ...): player colour
--     text    = the value or instruction (2.0" / 6", Heavy cover, ...): white
--     notes   = extra lines: strings (white) or {text =, color = "RRGGBB"}
--     shared  = true: everyone sees it (the shared row, same panel and version as
--               the move tools' readout, ktmove_hud_v3), for what a tool does on
--               the table. Default: only that player (own panel kttip_hud, one row
--               per colour with visibility = that colour), e.g. menu / button hints.
--     seconds = clear it after this long; nil = it stays until ktHudHide (readouts).
--   }
-- ktHudHide(color, shared) clears that player's row. ktHudFormat only builds the
-- text; ktHudNotice / ktHudClear are the older names (still called by the cards'
-- per-model tools).
-- Composed into the model's action buttons block, the KT nodes and the cone.
-- Wrapped in do/end: its locals don't add to the model chunk's 200-local limit.
do
local KT_HUD_VERSION = "ktmove_hud_v5"
local KT_TIP_VERSION = "kttip_hud_v4"
local KT_HUD_COLORS = { "White", "Brown", "Red", "Orange", "Yellow",
                        "Green", "Teal", "Blue", "Purple", "Pink" }
-- Lines per player row. Every line is its own Text with its own colour: Global UI
-- values must be plain text, because Global.UI.getXml() returns them unescaped,
-- so rich text (<color=...>) in a value broke every later getXml -> setXml round
-- trip on the table (ours, and the base table's datacard overlay).
-- 12: a Burn lists one operative per line.
local KT_HUD_LINES = 12

local function ktHudHex(c)
	local ok, hex = pcall(function()
		return "#" .. Color.fromString(c):lerp(Color.White, 0.25):toHex(false)
	end)
	return ok and hex or "#FFFFFF"
end

-- Removes rich-text tags another script left in the Global UI (plain finds:
-- MoonSharp patterns over the whole XML can fail with "pattern too complex").
-- Any <name=...> is rich text (XML elements never have "=" right after the name);
-- its closing tag goes too.
local KT_RICH_TAGS = { "color", "b", "i", "size", "material" }
function ktHudStripRich(s)
	if type(s) ~= "string" then return "" end
	local tags, seen = {}, {}
	for _, tag in ipairs(KT_RICH_TAGS) do tags[#tags + 1] = tag; seen[tag] = true end
	local from = 1
	while true do
		local a = s:find("<", from, true)
		if not a then break end
		local name = s:sub(a + 1, a + 40):match("^(%a+)=")
		if name and not seen[name] then tags[#tags + 1] = name; seen[name] = true end
		from = a + 1
	end
	for _, tag in ipairs(tags) do
		for _, open in ipairs({ "<" .. tag .. "=", "<" .. tag .. ">", "</" .. tag .. ">" }) do
			local out, from = {}, 1
			while true do
				local a, b = s:find(open, from, true)
				if not a then break end
				out[#out + 1] = s:sub(from, a - 1)
				local close = open:sub(-1) == "=" and s:find(">", b + 1, true) or b
				from = (close or b) + 1
			end
			if from > 1 then
				out[#out + 1] = s:sub(from)
				s = table.concat(out)
			end
		end
	end
	return s
end

-- Lines of rich text as {text, color}: a line splits where its colour changes,
-- the innermost <color> wins, unmarked text takes `default`.
function ktHudLines(rich, default)
	local lines = {}
	for line in (tostring(rich or "") .. "\n"):gmatch("([^\n]*)\n") do
		local stack, pos, last = {}, 1, nil
		while pos <= #line do
			local a = line:find("<", pos, true)
			local chunk = line:sub(pos, (a or #line + 1) - 1)
			if chunk:find("%S") then
				local col = stack[#stack] or default
				if last and last.color == col then
					last.text = last.text .. chunk
				else
					last = { text = chunk, color = col }
					lines[#lines + 1] = last
				end
			end
			if not a then break end
			local b = line:find(">", a, true)
			if not b then break end
			local tag = line:sub(a + 1, b - 1)
			if tag:sub(1, 6) == "color=" then
				stack[#stack + 1] = tag:sub(7)
			elseif tag == "/color" then
				stack[#stack] = nil
			end
			pos = b + 1
		end
	end
	for _, l in ipairs(lines) do
		l.text = l.text:gsub("^%s+", ""):gsub("%s+$", ""):gsub("&", "and")
		if l.color:sub(1, 1) ~= "#" then l.color = "#" .. l.color end
	end
	return lines
end

local moveHudRows = {}

-- Row `id` (ktmove_txt_<Colour> or kttip_txt_<Colour>) shows `rich`; nil hides it.
function ktHudWrite(id, rich)
	local colour = id:match("_txt_(%a+)$") or "White"
	local lines = (rich and rich ~= "") and ktHudLines(rich, ktHudHex(colour)) or {}
	if #lines > KT_HUD_LINES then
		local rest = {}
		for i = KT_HUD_LINES, #lines do rest[#rest + 1] = lines[i].text end
		lines[KT_HUD_LINES].text = table.concat(rest, "  ")
	end
	-- Only change the distance if the same two-line display is still ours.
	local old = moveHudRows[id]
	local shared = id:find("ktmove_txt_", 1, true) == 1
	local quick = shared and #lines == 2 and old and #old.lines == 2 and old.rich ~= rich
		and old.lines[1].text == lines[1].text and old.lines[1].color == lines[1].color
		and old.lines[2].color == lines[2].color
	if quick then
		-- Restoring an older Global UI XML leaves KTHUD_ untouched. Check
		-- the visible text and colours too. Extra lines always start at 3.
		local ok, owns = pcall(function()
			return Global.getVar("KTHUD_" .. id) == old.rich
				and Global.UI.getAttribute(id .. "_1", "active") == "true"
				and Global.UI.getAttribute(id .. "_2", "active") == "true"
				and Global.UI.getAttribute(id .. "_3", "active") == "false"
				and Global.UI.getValue(id .. "_1") == old.lines[1].text
				and Global.UI.getAttribute(id .. "_1", "color") == old.lines[1].color
				and Global.UI.getAttribute(id .. "_2", "color") == old.lines[2].color
		end)
		quick = ok and owns
	end
	moveHudRows[id] = nil
	pcall(function() Global.setVar("KTHUD_" .. id, rich or "") end)
	local wrote = pcall(function()
		if quick then Global.UI.setValue(id .. "_2", lines[2].text); return end
		for i = 1, KT_HUD_LINES do
			local line, lineId = lines[i], id .. "_" .. i
			if line then
				Global.UI.setAttribute(lineId, "color", line.color)
				Global.UI.setValue(lineId, line.text)
				Global.UI.setAttribute(lineId, "active", "true")
			else
				Global.UI.setAttribute(lineId, "active", "false")
				Global.UI.setValue(lineId, " ")
			end
		end
	end)
	if wrote and shared and #lines > 0 then
		moveHudRows[id] = { rich = rich, lines = lines }
	end
	return wrote
end

local function ktHudPanel(panelId, version, rowPrefix, private)
	local rows = {}
	for _, c in ipairs(KT_HUD_COLORS) do
		for i = 1, KT_HUD_LINES do
			rows[#rows + 1] = string.format('<Text id="%s%s_%d" class="ktHudLine"%s active="false"> </Text>',
				rowPrefix, c, i, private and (' visibility="' .. c .. '"') or "")
		end
	end
	-- The old version's class stays listed so older per-model tools, which look
	-- for it, leave this panel alone.
	return '<Defaults><Text class="ktHudLine" fontSize="26" fontStyle="Bold" alignment="UpperCenter" '
		.. 'horizontalOverflow="Wrap" verticalOverflow="Overflow" preferredHeight="32" '
		.. 'resizeTextForBestFit="true" resizeTextMinSize="14" resizeTextMaxSize="26" '
		.. 'outline="#000000" outlineSize="2 -2" raycastTarget="false" /></Defaults>'
		.. '<Panel id="' .. panelId .. '" class="' .. version .. '" active="true" rectAlignment="UpperCenter" '
		.. 'width="1000" height="400" offsetXY="0 -80" color="#00000000" raycastTarget="false">'
		.. '<VerticalLayout childAlignment="UpperCenter" childForceExpandWidth="true" '
		.. 'childForceExpandHeight="false" spacing="0" raycastTarget="false">'
		.. table.concat(rows) .. '</VerticalLayout></Panel>'
end

-- Takes panel `startTag` out of xml up to its closing tag (it holds no other
-- Panel), with the ktHudLine Defaults block right before it. getXml returns the
-- XML re-indented, so nothing here relies on whitespace between tags.
local function ktCut(xml, startTag)
	local s = xml:find(startTag, 1, true)
	if not s then return xml end
	local _, e = xml:find("</Panel>", s, true)
	local d, from = nil, 1
	while true do
		local a = xml:find("<Defaults>", from, true)
		if not a or a > s then break end
		d, from = a, a + 1
	end
	if d then
		local _, de = xml:find("</Defaults>", d, true)
		if de and de < s and xml:sub(d, de):find("ktHudLine", 1, true) and not xml:sub(de + 1, s - 1):find("%S") then
			s = d
		end
	end
	return xml:sub(1, s - 1) .. (e and xml:sub(e + 1) or "")
end

-- Adds panel `panelId` (version `version`) unless the current one is there.
-- Returns true when it added it (its XML loads a few frames later).
local function ktHudEnsurePanel(panelId, version, rowPrefix, private)
	local cur = ""
	pcall(function() cur = Global.UI.getXml() or "" end)
	if type(cur) ~= "string" then cur = "" end
	if cur:find(version, 1, true) then return false end
	cur = ktCut(cur, '<Panel id="' .. panelId .. '"')
	pcall(function() Global.UI.setXml(ktHudStripRich(cur) .. ktHudPanel(panelId, version, rowPrefix, private)) end)
	return true
end

function ktHudEnsureShared()
	-- Older versions stay in the class: their scripts accept this panel and keep it.
	return ktHudEnsurePanel("ktmove_hud", KT_HUD_VERSION .. " ktmove_hud_v4 ktmove_hud_v3", "ktmove_txt_", false)
end

local function ktHudEnsure() return ktHudEnsureShared() end

local function ktTipEnsure()
	return ktHudEnsurePanel("kttip_hud", KT_TIP_VERSION .. " kttip_hud_v3", "kttip_txt_", true)
end

local function ktHudRow(color, shared)
	return (shared and "ktmove_txt_" or "kttip_txt_") .. color
end

-- Per script: the panels this script made sure of, and the text it last sent to
-- each row. Global UI changes go to every client, so an unchanged text (readouts
-- run every tick) isn't sent again; reading the whole Global XML each time is
-- avoided too.
local ktHudReady = {}
local ktHudSent = {}
local ktHudPending = {}

local function ktHudShown(id)
	local ok, shown = pcall(function() return Global.getVar("KTHUD_" .. id) end)
	if ok and type(shown) == "string" then return shown end
end

local function ktHudCurrent(id, message)
	return ktHudSent[id] == message and
		(not message.seq or Global.getVar("KTHUD_SEQ_" .. id) == message.seq)
end

-- A newer message can have exactly the same text, even in a different
-- script. Give each delivery a per-row number shared by the scripts.
local function ktHudSend(id, text, seconds, created)
	local key = "KTHUD_SEQ_" .. id
	local ok, seq = pcall(function()
		local nextSeq = (tonumber(Global.getVar(key)) or 0) + 1
		Global.setVar(key, nextSeq)
		return nextSeq
	end)
	local message = { text = text, timed = seconds, seq = ok and seq or nil }
	ktHudSent[id] = message
	local wrote = ktHudWrite(id, text)
	if not wrote and not created and not ktHudPending[id] then
		-- An XML replacement can remove a whole panel between two writes.
		if id:find("ktmove_txt_", 1, true) == 1 then created = ktHudEnsure() else created = ktTipEnsure() end
	end
	if created and not ktHudPending[id] then
		-- XML takes a few frames to load. Reapply the latest message only
		-- if this script still owns the row and the action was not cancelled.
		ktHudPending[id] = true
		Wait.frames(function()
			ktHudPending[id] = nil
			local latest, shown = ktHudSent[id], ktHudShown(id)
			if latest and ktHudCurrent(id, latest) and (not shown or shown == latest.text) then
				ktHudWrite(id, latest.text)
			end
		end, 5)
	end
	return message
end

-- Global UI XML can be restored without touching the shared string. The
-- visible rows form a prefix, so only check through the first unused line.
local function ktHudMatches(id, text)
	local row = moveHudRows[id]
	if not row then return false, true end
	if row.rich ~= text then return false end
	local ui = Global.UI
	if not ui.getAttribute or not ui.getValue then return true end
	for i = 1, KT_HUD_LINES do
		local key, line = id .. "_" .. i, row.lines[i]
		local active = ui.getAttribute(key, "active")
		if not active or active == "" then return false, true end
		if not line then return active == "false" end
		if active ~= "true" or ui.getValue(key) ~= line.text
			or ui.getAttribute(key, "color") ~= line.color then return false end
	end
	return true
end

-- Repair a hidden readout without taking the row from a newer message.
function ktHudRefresh(color)
	local id = ktHudRow(color, true)
	local message = ktHudSent[id]
	if not message or message.timed or ktHudPending[id] then return end
	local text = message.text
	local shown = ktHudShown(id)
	local created = false
	if shown == text then
		local ok, matches, missing = pcall(ktHudMatches, id, text)
		if ok and matches then return end
		if not ok or missing then created = ktHudEnsure() end
	elseif shown ~= "" then
		return
	end
	if (ktHudShown(ktHudRow(color, false)) or "") == "" then ktHudSend(id, text, nil, created) end
end

-- The {TYPE} / {TEXT} / {NOTES} text of a callout.
function ktHudFormat(color, kind, text, notes)
	local lines = {}
	if type(kind) == "string" and kind ~= "" then
		local hex = (type(color) == "string" and ktHudHex(color) or "#FFFFFF"):sub(2)
		lines[#lines + 1] = "<color=#" .. hex .. ">" .. kind .. "</color>"
	end
	if type(text) == "string" and text ~= "" then
		lines[#lines + 1] = "<color=#FFFFFF>" .. text .. "</color>"
	end
	for _, note in ipairs(type(notes) == "table" and notes or {}) do
		if type(note) == "table" and type(note.text) == "string" then
			lines[#lines + 1] = "<color=#" .. (note.color or "FFFFFF") .. ">" .. note.text .. "</color>"
		elseif type(note) == "string" and note ~= "" then
			lines[#lines + 1] = "<color=#FFFFFF>" .. note .. "</color>"
		end
	end
	return table.concat(lines, "\n")
end

function ktHudHide(color, shared)
	if type(color) ~= "string" then return end
	local id = ktHudRow(color, shared)
	ktHudSent[id] = nil
	ktHudWrite(id, nil)
end

function ktHud(color, callout)
	if type(color) ~= "string" or not Player[color] then return end
	if type(callout) == "string" then callout = {text = callout} end
	if type(callout) ~= "table" then return end
	local shared = callout.shared == true
	local id = ktHudRow(color, shared)
	local text = ktHudFormat(color, callout.type, callout.text, callout.notes)
	local created = false
	if not ktHudReady[shared] then
		if shared then created = ktHudEnsure() else created = ktTipEnsure() end
		ktHudReady[shared] = true
	end
	local last = ktHudSent[id]
	if not callout.seconds and last and not last.timed and last.text == text then
		if shared then ktHudRefresh(color) end
		return
	end
	local other = ktHudRow(color, not shared)
	local message = ktHudSend(id, text, callout.seconds, created)
	-- The private and the shared row sit in the same place: the newest
	-- message replaces whatever that player's other row shows (no overlap).
	if (ktHudShown(other) or "") ~= "" then
		if shared then ktHudSent[other] = nil end
		ktHudWrite(other, nil)
	end
	if callout.seconds then
		-- Only cleared while the row still shows it: a readout or a newer
		-- callout that replaced it is left alone.
		Wait.time(function()
			if ktHudShown(id) == text and ktHudCurrent(id, message) then ktHudHide(color, shared) end
		end, callout.seconds)
	end
end

-- Older names, kept for the cards' per-model tools.
function ktHudNotice(color, text, seconds, shared)
	local callout = type(text) == "table" and text or {text = text}
	callout.seconds = seconds or callout.seconds or 4
	if shared ~= nil then callout.shared = shared end
	ktHud(color, callout)
end

function ktHudClear(color)
	ktHudHide(color, false)
end
end
