local source = ...

local report = {
	logs = {},
	log_steps = {},
	calls = {},
	settings = {},
	toasts = {},
	sheets = {},
	alerts = {},
	timers = {},
	events = {},
	gateway = {},
	decorations = {},
	relabels = {},
	backgrounds = {},
	inserts = {},
	composer_buttons = {},
	actions = {},
	menu_actions = {},
	profile_tabs = {},
	clipboard = nil,
	composer_text = "",
	step = 0,
}

local fn json_string(text)
	return '"' .. text:gsub('[%c"\\]', fn(character)
		local named = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
		return named[character] or string.format("\\u%04x", character:byte())
	end) .. '"'
end

local fn is_array(value)
	local count = 0
	for _ in pairs(value) do
		count += 1
	end
	return count == #value
end

local fn encode(value, seen)
	seen = seen or {}
	local kind = type(value)
	if kind == "nil" then
		return "null"
	elseif kind == "boolean" then
		return tostring(value)
	elseif kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return "null"
		end
		return math.type(value) == "integer" and tostring(value) or string.format("%.14g", value)
	elseif kind == "string" then
		return json_string(value)
	elseif kind == "table" and rawget(value, "__label") == nil then
		if seen[value] then
			return json_string("<cycle>")
		end
		seen[value] = true
		local parts = {}
		if next(value) ~= nil and is_array(value) then
			for _, item in ipairs(value) do
				parts[#parts + 1] = encode(item, seen)
			end
			seen[value] = nil
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local keys = {}
		for key in pairs(value) do
			keys[#keys + 1] = key
		end
		table.sort(keys, |a, b| -> tostring(a) < tostring(b))
		for _, key in ipairs(keys) do
			parts[#parts + 1] = json_string(tostring(key)) .. ":" .. encode(value[key], seen)
		end
		seen[value] = nil
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return json_string("<" .. kind .. ">")
end

local fn decode(text)
	local position = 1
	local parse_value

	local fn skip()
		position = text:find("[^%s]", position) or #text + 1
	end

	local fn parse_string()
		local result = {}
		position += 1
		while true do
			local character = text:sub(position, position)
			if character == "" then
				error("unterminated string")
			elseif character == '"' then
				position += 1
				return table.concat(result)
			elseif character == "\\" then
				local escape = text:sub(position + 1, position + 1)
				local simple = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
				if escape == "u" then
					result[#result + 1] = utf8.char(tonumber(text:sub(position + 2, position + 5), 16))
					position += 6
				else
					result[#result + 1] = simple[escape] or escape
					position += 2
				end
			else
				result[#result + 1] = character
				position += 1
			end
		end
	end

	fn parse_value()
		skip()
		local character = text:sub(position, position)
		if character == "{" then
			local object = {}
			position += 1
			skip()
			if text:sub(position, position) == "}" then
				position += 1
				return object
			end
			repeat
				skip()
				local key = parse_string()
				skip()
				position += 1
				object[key] = parse_value()
				skip()
				local separator = text:sub(position, position)
				position += 1
			until separator ~= ","
			return object
		elseif character == "[" then
			local array = {}
			position += 1
			skip()
			if text:sub(position, position) == "]" then
				position += 1
				return array
			end
			repeat
				array[#array + 1] = parse_value()
				skip()
				local separator = text:sub(position, position)
				position += 1
			until separator ~= ","
			return array
		elseif character == '"' then
			return parse_string()
		end
		for _, literal in ipairs({ "true", "false", "null" }) do
			if text:sub(position, position + #literal - 1) == literal then
				position += #literal
				return ({ ["true"] = true, ["false"] = false })[literal]
			end
		end
		local number = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", position)
		if number == nil or number == "" then
			error("unexpected character at " .. position)
		end
		position += #number
		return tonumber(number)
	end

	local ok, result = pcall(parse_value)
	return ok and result or nil
end

local fn describe(value)
	local kind = type(value)
	if kind == "function" then
		return "<function>"
	elseif kind == "table" and rawget(value, "__spec") ~= nil then
		return describe(rawget(value, "__spec"))
	elseif kind == "table" and rawget(value, "__label") ~= nil then
		return "<" .. rawget(value, "__label") .. ">"
	elseif kind == "table" then
		local copy = {}
		for key, item in pairs(value) do
			copy[key] = describe(item)
		end
		return copy
	end
	return value
end

local fn describe_all(...)
	local described = {}
	for index = 1, select("#", ...) do
		described[index] = describe((select(index, ...)))
	end
	return described
end

local fn proxy(path)
	return setmetatable({ __label = path }, {
		__index = fn(_, key)
			if type(key) == "number" then
				return nil
			end
			return proxy(path .. "." .. tostring(key))
		end,
		__call = fn(_, ...)
			report.calls[#report.calls + 1] = { call = path, args = describe_all(...), step = report.step }
			return proxy(path .. "()")
		end,
		__tostring = || -> path,
		__concat = |left, right| -> tostring(left) .. tostring(right),
	})
end

local fn log(...)
	local parts = {}
	for index = 1, select("#", ...) do
		parts[index] = tostring((select(index, ...)))
	end
	report.logs[#report.logs + 1] = table.concat(parts, " ")
	report.log_steps[#report.logs] = report.step
end


local sdk_source = rawget(_G, "PLAYGROUND_SDK")
local state = decode(rawget(_G, "PLAYGROUND_STATE") or "{}") or {}
local clock = tonumber(state.clock) or 1767225600000

local ME = "1000000000000000001"
local NELLY = "1000000000000000002"
local CLYDE = "1000000000000000003"
local PHIBI = "1000000000000000004"
local GUILD_ID = "1200000000000000000"
local CHANNEL_ID = "1100000000000000000"

local users = {
	[ME] = { id = ME, username = "wumpus", global_name = "Wumpus", bot = false, premium_type = 2 },
	[NELLY] = { id = NELLY, username = "nelly", global_name = "Nelly", bot = false, premium_type = 0 },
	[CLYDE] = { id = CLYDE, username = "clyde", global_name = "Clyde", bot = true, premium_type = 0 },
	[PHIBI] = { id = PHIBI, username = "phibi", global_name = "Phibi", bot = false, premium_type = 0 },
}

local guild = { id = GUILD_ID, name = "astral", owner_id = ME, icon = "", roles = {} }
local channel = { id = CHANNEL_ID, name = "general", guild_id = GUILD_ID, type = 0, topic = "Say hi" }

local fn message(id, author, content, minutes, extra)
	local built = {
		id = id,
		channel_id = CHANNEL_ID,
		guild_id = GUILD_ID,
		author = users[author],
		content = content,
		type = 0,
		timestamp = "2026-01-01T12:0" .. minutes .. ":00Z",
		attachments = {},
		embeds = {},
		mentions = {},
	}
	for key, value in pairs(extra or {}) do
		built[key] = value
	end
	return built
end

local messages = {
	message("1300000000000000001", NELLY, "has anyone tried the new **astral** build?", 1),
	message("1300000000000000002", PHIBI, "yes, the composer dock is great", 2),
	message("1300000000000000003", CLYDE, "Build `0.10.0` is ready to install.", 3),
	message("1300000000000000004", ME, "Hello from the playground", 4),
	message("1300000000000000005", NELLY, "nice, <@" .. ME .. "> what does your plugin do?", 5, { mentions = { users[ME] } }),
}

local messages_by_id = {}
for _, sample in ipairs(messages) do
	messages_by_id[sample.id] = sample
end

local node_methods = {
	message = |self| -> messages_by_id[rawget(self, "message_id") or ""],
	guild = || -> guild,
	member = fn(self)
		local user = users[rawget(self, "user_id") or rawget(self, "author_id") or ""]
		return user and { user = user, nick = nil, roles = {}, joined_at = "2025-01-01T00:00:00Z" }
	end,
	user = |self| -> users[rawget(self, "user_id") or rawget(self, "author_id") or ""],
	permissions = || -> 8,
	is_bot = fn(self)
		local user = users[rawget(self, "user_id") or rawget(self, "author_id") or ""]
		return user ~= nil and user.bot == true
	end,
}

local fn make_node(fields)
	return setmetatable(fields, { __index = |_, key| -> node_methods[key] })
end

local fn display_name(user)
	return user.global_name or user.username
end

local fn author_node(sample)
	return make_node({
		kind = "author",
		text = display_name(sample.author),
		author_id = sample.author.id,
		user_id = sample.author.id,
		channel_id = CHANNEL_ID,
		guild_id = GUILD_ID,
		message_id = sample.id,
	})
end

local fn channel_node()
	return make_node({ kind = "channel", text = channel.name, channel_id = CHANNEL_ID, guild_id = GUILD_ID })
end

local fn member_node(user)
	return make_node({ kind = "member", text = display_name(user), user_id = user.id, guild_id = GUILD_ID })
end

local fn composer_node()
	return make_node({ kind = "composer", text = "Message #" .. channel.name, channel_id = CHANNEL_ID, guild_id = GUILD_ID })
end

local fn profile_node()
	return make_node({ kind = "profile", text = display_name(users[ME]), user_id = ME, guild_id = GUILD_ID })
end

local fn nodes_for(target)
	local found = {}
	if target == "message.author" then
		for _, sample in ipairs(messages) do
			found[#found + 1] = { key = sample.id, node = author_node(sample) }
		end
	elseif target == "channel.name" then
		found[1] = { key = CHANNEL_ID, node = channel_node() }
	elseif target == "member.name" then
		for _, id in ipairs({ ME, NELLY, CLYDE, PHIBI }) do
			found[#found + 1] = { key = id, node = member_node(users[id]) }
		end
	elseif target == "composer.placeholder" then
		found[1] = { key = CHANNEL_ID, node = composer_node() }
	elseif target == "profile.name" then
		found[1] = { key = ME, node = profile_node() }
	end
	return found
end

local fn fail(where, failure)
	local text = where .. ": " .. tostring(failure)
	report.error = report.error and (report.error .. "\n" .. text) or text
end

local fn attempt(where, func, ...)
	local results = table.pack(pcall(func, ...))
	if not results[1] then
		fail(where, results[2])
		return nil
	end
	return table.unpack(results, 2, results.n)
end

local fn wrap_api(stub, path)
	local wrapped = {}
	for key, value in pairs(stub) do
		local name = path .. "." .. tostring(key)
		if type(value) == "function" then
			wrapped[key] = fn(...)
				report.calls[#report.calls + 1] = { call = name, args = describe_all(...), step = report.step }
				return nil
			end
		elseif type(value) == "table" then
			wrapped[key] = wrap_api(value, name)
		else
			wrapped[key] = value
		end
	end
	return setmetatable(wrapped, {
		__index = |_, key| -> proxy(path .. "." .. tostring(key)),
	})
end

local fn load_stub()
	if type(sdk_source) ~= "string" or sdk_source == "" then
		return {}
	end
	local chunk = load(sdk_source, "=astral.lua", "t")
	if chunk == nil or not pcall(chunk) or type(astral) ~= "table" then
		return {}
	end
	local stub = astral
	astral = nil
	return stub
end

local api = wrap_api(load_stub(), "astral")

local fn merge(target, fields)
	for key, value in pairs(fields) do
		rawset(target, key, value)
	end
	return target
end

local fn table_at(parent, key, path)
	local existing = rawget(parent, key)
	if existing == nil then
		existing = setmetatable({}, { __index = |_, name| -> proxy(path .. "." .. tostring(name)) })
		rawset(parent, key, existing)
	end
	return existing
end

local values = {}
local listeners = {}
local setting_buttons = {}

for key, value in pairs(type(state.settings) == "table" and state.settings or {}) do
	values[key] = value
end

local fn section_named(title)
	title = title or ""
	for _, section in ipairs(report.settings) do
		if section.title == title then
			return section
		end
	end
	local section = { title = title, rows = {} }
	report.settings[#report.settings + 1] = section
	return section
end

local fn add_row(section, row)
	if values[row.key] == nil then
		values[row.key] = row.default
	end
	row.value = values[row.key]
	section.rows[#section.rows + 1] = row
	return values[row.key]
end

local fn subtitle_of(options)
	if type(options) == "string" then
		return options
	end
	return type(options) == "table" and options.subtitle or nil
end

local fn section_of(options)
	return type(options) == "table" and options.section or nil
end

local fn define_rows(section_for)
	return {
		switch = fn(key, title, initial, options)
			return add_row(section_for(options), { kind = "switch", key = key, title = title, default = initial == true, subtitle = subtitle_of(options) })
		end,
		choice = fn(key, title, choices, initial, options)
			return add_row(section_for(options), { kind = "choice", key = key, title = title, options = describe(choices), default = initial, subtitle = subtitle_of(options) })
		end,
		number = fn(key, title, options)
			options = options or {}
			return add_row(section_for(options), { kind = "number", key = key, title = title, default = options.default or options.min or 0, min = options.min, max = options.max, step = options.step, subtitle = options.subtitle })
		end,
		text = fn(key, title, initial, options)
			return add_row(section_for(options), { kind = "text", key = key, title = title, default = initial or "", subtitle = subtitle_of(options) })
		end,
		color = fn(key, title, initial, options)
			return add_row(section_for(options), { kind = "color", key = key, title = title, default = initial or "", subtitle = subtitle_of(options) })
		end,
		entities = fn(key, title, entity_kind, options)
			return add_row(section_for(options), { kind = "text", key = key, title = title, default = "", subtitle = subtitle_of(options), entities = entity_kind })
		end,
		button = fn(key, title, callback, options)
			setting_buttons[key] = callback
			local section = section_for(options)
			section.rows[#section.rows + 1] = { kind = "button", key = key, title = title, subtitle = subtitle_of(options), detail = type(options) == "table" and options.detail or nil }
		end,
		notice = fn(key, title, options)
			local section = section_for(options)
			section.rows[#section.rows + 1] = { kind = "notice", key = key, title = title, subtitle = subtitle_of(options) }
		end,
	}
end

local fn set_setting(key, value)
	values[key] = value
	for _, section in ipairs(report.settings) do
		for _, row in ipairs(section.rows) do
			if row.key == key then
				row.value = value
			end
		end
	end
	for _, listener in ipairs(listeners[key] or {}) do
		attempt("settings.on_change(" .. key .. ")", listener, value)
	end
end

local settings = table_at(api, "settings", "astral.settings")
merge(settings, define_rows(|options| -> section_named(section_of(options))))
merge(settings, {
	values = values,
	option = |value, title, subtitle| -> { value = value, title = title, subtitle = subtitle },
	section = fn(title)
		local scoped = define_rows(|| -> section_named(title))
		local methods = {}
		for name, row in pairs(scoped) do
			methods[name] = fn(_, ...)
				return row(...)
			end
		end
		return methods
	end,
	get = fn(key, fallback)
		local value = values[key]
		if value == nil then
			return fallback
		end
		return value
	end,
	set = set_setting,
	on_change = fn(key, listener)
		listeners[key] = listeners[key] or {}
		table.insert(listeners[key], listener)
	end,
})

local stored = {}
merge(table_at(api, "storage", "astral.storage"), {
	get = |key| -> stored[key],
	set = fn(key, value)
		stored[key] = value
	end,
})

local fn as_color(value)
	return value
end

local Color = setmetatable({
	new = as_color,
	argb = as_color,
	rgb = |red, green, blue, alpha| -> ((math.floor((alpha or 1) * 255) & 0xFF) << 24) | ((red & 0xFF) << 16) | ((green & 0xFF) << 8) | (blue & 0xFF),
	hex = |text| -> text,
	from = as_color,
	is = |value| -> type(value) == "number" or type(value) == "string",
	contrasting = || -> 0xFFFFFFFF,
}, { __index = |_, key| -> rawget(rawget(api, "Color") or {}, key) })

local fn pill(text, options)
	local spec = { text = text }
	for key, value in pairs(type(options) == "table" and options or {}) do
		spec[key] = describe(value)
	end
	local builder = { __pill = spec }
	local fn set(field)
		return fn(self, value)
			spec[field] = value == nil and true or describe(value)
			return self
		end
	end
	builder.color = set("color")
	builder.gradient = set("colors")
	builder.text_colored = set("text_color")
	builder.shaped = set("shape")
	builder.sheen = set("sheen")
	builder.joins_badge = set("joins_badge")
	builder.trailing = set("trailing")
	builder.icon = set("icon")
	return builder
end

local Pill = setmetatable({
	new = pill,
	is = |value| -> type(value) == "table" and rawget(value, "__pill") ~= nil,
}, { __call = |_, text, options| -> pill(text, options) })

local fn pill_specs(result)
	if result == nil or result == false then
		return nil
	end
	if type(result) ~= "table" then
		return { { text = tostring(result) } }
	end
	if rawget(result, "__pill") then
		return { rawget(result, "__pill") }
	end
	if result.text ~= nil then
		return { describe(result) }
	end
	local specs = {}
	for _, item in ipairs(result) do
		for _, spec in ipairs(pill_specs(item) or {}) do
			specs[#specs + 1] = spec
		end
	end
	return #specs > 0 and specs or nil
end

local decorators = {}
local relabelers = {}
local backgrounds = {}
local inserts = {}
local composer_buttons = {}
local actions = {}
local menu_actions = {}
local profile_tabs = {}
local event_handlers = {}
local timers = {}
local sheets = {}
local alerts = {}
local toasts = {}

local fn schedule(repeating)
	return fn(ms, callback)
		local timer = { index = #timers + 1, ms = tonumber(ms) or 0, repeating = repeating, callback = callback, cancelled = false }
		timers[#timers + 1] = timer
		return timer
	end
end

local fn resume(routine, ...)
	local ok, request = coroutine.resume(routine, ...)
	if not ok then
		fail("astral.async", request)
	elseif type(request) == "table" and request.sleep then
		schedule(false)(request.sleep, || -> resume(routine))
	end
end

local time = table_at(api, "time", "astral.time")
merge(time, {
	now_ms = || -> clock,
	after = schedule(false),
	every = schedule(true),
	cancel = fn(timer)
		if type(timer) == "table" then
			timer.cancelled = true
		end
	end,
})
rawset(api, "async", fn(func, ...)
	resume(coroutine.create(func), ...)
end)
rawset(api, "sleep", fn(ms)
	if coroutine.isyieldable() then
		coroutine.yield({ sleep = ms })
	end
end)

local fn toast_handle(entry)
	return {
		id = entry.id,
		options = entry,
		update = fn(_, changes)
			for key, value in pairs(changes or {}) do
				entry[key] = describe(value)
			end
		end,
		close = fn()
			entry.closed = true
		end,
	}
end

local fn show_toast(options, tone)
	options = type(options) == "table" and options or { title = tostring(options) }
	local entry = describe(options)
	entry.id = #toasts + 1
	entry.tone = tone
	entry.step = report.step
	toasts[#toasts + 1] = { entry = entry, options = options }
	report.toasts[#report.toasts + 1] = entry
	return toast_handle(entry)
end

local fn toned(tone)
	return fn(title, options)
		local merged = {}
		for key, value in pairs(type(options) == "table" and options or {}) do
			merged[key] = value
		end
		merged.title = title
		return show_toast(merged, tone)
	end
end

merge(table_at(api, "toasts", "astral.toasts"), {
	show = |options| -> show_toast(options),
	success = toned("success"),
	info = toned("info"),
	warning = toned("warning"),
	error = toned("error"),
})

local fn with_type(kind, fields, extra)
	local item = { type = kind }
	for key, value in pairs(type(fields) == "table" and fields or {}) do
		item[key] = value
	end
	for key, value in pairs(extra or {}) do
		item[key] = value
	end
	return item
end

local build = {
	heading = |text, fields| -> with_type("heading", fields, { text = text }),
	text = |text, fields| -> with_type("text", fields, { text = text }),
	code = |text, fields| -> with_type("code", fields, { text = text }),
	row = fn(fields, children)
		if children == nil then
			return with_type("row", nil, { items = fields })
		end
		return with_type("row", fields, { items = children })
	end,
	column = fn(fields, children)
		if children == nil then
			return with_type("column", nil, { items = fields })
		end
		return with_type("column", fields, { items = children })
	end,
	image = |url, fields| -> with_type("image", fields, { url = url }),
	icon = |name, fields| -> with_type("icon", fields, { icon = name }),
	button = |label, action, fields| -> with_type("button", fields, { label = label, action = action }),
	buttons = |entries, fields| -> with_type("buttons", fields, { buttons = entries }),
	input = |action, fields| -> with_type("input", fields, { action = action }),
	divider = || -> { type = "divider" },
	spacer = |size| -> { type = "spacer", size = size },
	web = |source_url, fields| -> with_type("web", fields, { source = source_url }),
}

local fn open_sheet(spec, handler)
	local entry = { id = #sheets + 1, spec = describe(spec), step = report.step, closed = false }
	sheets[#sheets + 1] = { entry = entry, handler = handler }
	report.sheets[#report.sheets + 1] = entry
	return {
		id = entry.id,
		update = fn(_, next_spec)
			entry.spec = describe(next_spec)
		end,
		close = fn()
			entry.closed = true
		end,
	}
end

local fn open_alert(fields, callback)
	local entry = describe(fields)
	entry.id = #alerts + 1
	entry.step = report.step
	entry.closed = false
	alerts[#alerts + 1] = { entry = entry, callback = callback }
	report.alerts[#report.alerts + 1] = entry
end

local ui = table_at(api, "ui", "astral.ui")
merge(table_at(ui, "build", "astral.ui.build"), build)
merge(ui, {
	toast = |title, content| -> show_toast({ title = title, content = content }),
	sheet = open_sheet,
	alert = |title, text| -> open_alert({ title = title, message = text, buttons = { "OK" } }),
	confirm = fn(spec, callback)
		spec = type(spec) == "table" and spec or { title = tostring(spec) }
		open_alert({ title = spec.title, message = spec.message or spec.body, buttons = { spec.cancel or "Cancel", spec.confirm or "OK" }, danger = spec.danger }, callback)
	end,
	dismiss = fn()
		for _, sheet in ipairs(sheets) do
			sheet.entry.closed = true
		end
		return true
	end,
	decorate = fn(target, decorator, on_press)
		decorators[#decorators + 1] = { target = tostring(target), decorator = decorator, on_press = on_press }
	end,
	relabel = fn(target, relabeler)
		relabelers[#relabelers + 1] = { target = tostring(target), relabeler = relabeler }
	end,
	message_background = fn(decorator)
		backgrounds[#backgrounds + 1] = decorator
	end,
	insert = fn(selector, builder, on_press)
		inserts[#inserts + 1] = { selector = selector, build = builder, on_press = on_press }
	end,
	composer_button = fn(key, options, on_press)
		composer_buttons[#composer_buttons + 1] = { key = key, options = options or {}, on_press = on_press }
	end,
	message_action = fn(label, callback, options)
		actions[#actions + 1] = { label = label, callback = callback, options = options or {} }
	end,
	menu_action = fn(label, callback, options)
		menu_actions[#menu_actions + 1] = { label = label, callback = callback, options = options or {} }
	end,
	profile_tab = fn(label, builder, on_press)
		profile_tabs[#profile_tabs + 1] = { label = label, build = builder, on_press = on_press }
	end,
	copy = fn(value)
		report.clipboard = tostring(value)
	end,
	insert_text = fn(text, options)
		if type(options) == "table" and options.replace then
			report.composer_text = tostring(text)
		else
			report.composer_text ..= tostring(text)
		end
		return true
	end,
	composer_text = || -> report.composer_text,
	composer_dock_size = || -> 0,
	screen = || -> "chat",
	last_message = || -> messages[#messages],
	refresh = fn() end,
})

local commands = {}
local command_order = {}

merge(table_at(api, "commands", "astral.commands"), {
	register = fn(command)
		if type(command) ~= "table" or type(command.name) ~= "string" then
			return
		end
		if not commands[command.name] then
			command_order[#command_order + 1] = command.name
		end
		commands[command.name] = command
	end,
	unregister = fn(name)
		commands[name] = nil
	end,
	list = fn()
		local listed = {}
		for _, name in ipairs(command_order) do
			local command = commands[name]
			if command then
				listed[#listed + 1] = { name = name, description = command.description or "", options = command.options or {}, plugin = "playground" }
			end
		end
		return listed
	end,
	execute = fn(name, args, context)
		local command = commands[name]
		return command and command.execute(args or {}, context or { channel_id = CHANNEL_ID, guild_id = GUILD_ID })
	end,
})

local fn sample_payload(event)
	if event == "message.create" or event == "message.filter" then
		return { message = messages[#messages], channel_id = CHANNEL_ID, guild_id = GUILD_ID }
	end
	return {}
end

merge(table_at(api, "events", "astral.events"), {
	on = fn(event, callback, types)
		local handler = { event = tostring(event), callback = callback, types = types, active = true }
		event_handlers[#event_handlers + 1] = handler
		return handler
	end,
	off = fn(handler)
		if type(handler) == "table" then
			handler.active = false
		end
	end,
})

merge(table_at(api, "discord", "astral.discord"), {
	me = || -> ME,
	user = |id| -> users[id or ""],
	guild = |id| -> id == GUILD_ID and guild or nil,
	guilds = || -> { guild },
	member = fn(_, user_id)
		local user = users[user_id or ""]
		return user and { user = user, roles = {}, joined_at = "2025-01-01T00:00:00Z" }
	end,
	channel_guild = || -> GUILD_ID,
	message = |_, id| -> messages_by_id[id or ""],
	nickname = || -> nil,
	relationship = || -> 0,
	ignored = || -> false,
	muted = || -> false,
	permissions = || -> 8,
})

merge(api, {
	log = log,
	json = { encode = encode, decode = decode, array = |value| -> value or {} },
	i18n = setmetatable({ t = fn(key, variables)
		local text = tostring(key)
		for name, value in pairs(type(variables) == "table" and variables or {}) do
			text = text:gsub("{" .. name .. "}", tostring(value))
		end
		return text
	end }, { __index = |_, key| -> proxy("astral.i18n." .. tostring(key)) }),
	Color = Color,
	Pill = Pill,
	api = "0.1.59",
	id = "playground",
})

astral = api

print = log
local raw_concat = table.concat
table.concat = fn(list, separator, first, last)
	local parts = {}
	for index = first or 1, last or #list do
		local item = list[index]
		parts[#parts + 1] = (type(item) == "string" or type(item) == "number") and item or tostring(item)
	end
	return raw_concat(parts, separator)
end
require = fn(name)
	report.calls[#report.calls + 1] = { call = "require", args = { name }, step = report.step }
	return proxy("require(" .. tostring(name) .. ")")
end

local fn message_node(id)
	local sample = messages_by_id[id or ""] or messages[#messages]
	return author_node(sample)
end

local fn insert_node_for(selector_id)
	if selector_id:find("^message%.content:") then
		return nil
	end
	if selector_id:find("composer") or selector_id == "chat-input-container" then
		return composer_node()
	end
	if selector_id:find("^navigation%.channel") then
		return channel_node()
	end
	return make_node({ kind = "view", text = "", channel_id = CHANNEL_ID, guild_id = GUILD_ID })
end

local sent = 0

local fn post(author, content, extra)
	sent += 1
	local id = string.format("13000000000000%05d", 10 + sent)
	local built = message(id, author, content, 5, extra)
	built.timestamp = string.format("2026-01-01T12:%02d:00Z", math.min(59, 5 + sent))
	messages[#messages + 1] = built
	messages_by_id[id] = built
	return built
end

local fn announce(posted)
	for _, handler in ipairs(event_handlers) do
		if handler.active and (handler.event == "message.create" or handler.event == "message.filter") then
			handler.callback({ message = posted, channel_id = CHANNEL_ID, guild_id = GUILD_ID })
		end
	end
end

local fn command_arguments(command, rest)
	local args = {}
	local option = type(command.options) == "table" and command.options[1]
	if option and rest ~= "" then
		args[option.name] = rest
	end
	return args
end

local fn run_command(text)
	local name, rest = text:match("^/(%S+)%s*(.*)$")
	local command = name and commands[name]
	if not command then
		return false
	end
	local result = command.execute(command_arguments(command, rest or ""), { channel_id = CHANNEL_ID, guild_id = GUILD_ID })
	if type(result) == "string" then
		post(CLYDE, result, { ephemeral = true })
	elseif type(result) == "table" and type(result.send) == "table" then
		announce(post(ME, tostring(result.send.content or "")))
	elseif type(result) == "table" and result.content then
		post(CLYDE, tostring(result.content), { ephemeral = true })
	end
	return true
end

local fn wants_dispatch(handler, kind)
	if not handler.active or handler.event ~= "gateway" then
		return false
	end
	if type(handler.types) ~= "table" then
		return true
	end
	for _, wanted in ipairs(handler.types) do
		if wanted == kind then
			return true
		end
	end
	return false
end

local fn message_index(id)
	for index, existing in ipairs(messages) do
		if existing.id == id then
			return index
		end
	end
	return nil
end

local fn apply_dispatch(kind, data)
	if type(data) ~= "table" then
		return
	end
	local index = data.id and message_index(tostring(data.id))
	if kind == astral.DispatchType.MessageCreate then
		local author = type(data.author) == "table" and users[tostring(data.author.id)] or data.author
		messages[#messages + 1] = merge(merge({}, data), { author = author })
	elseif kind == astral.DispatchType.MessageUpdate and index then
		merge(messages[index], data)
	elseif kind == astral.DispatchType.MessageDelete and index then
		table.remove(messages, index)
	end
end

local fn deliver_dispatch(step)
	local kind = tostring(step.type or "")
	local event = { type = kind, seq = step.seq, data = step.data }
	local outcome = "kept"
	for _, handler in ipairs(event_handlers) do
		if wants_dispatch(handler, kind) then
			local result = handler.callback(event)
			if result == false then
				outcome = "dropped"
				break
			elseif type(result) == "table" then
				event.data = result
				outcome = "replaced"
			end
		end
	end
	report.gateway[#report.gateway + 1] = { step = report.step, type = kind, outcome = outcome }
	if outcome ~= "dropped" then
		apply_dispatch(kind, event.data)
	end
end

local performers = {
	gateway = deliver_dispatch,
	send = fn(step)
		local text = tostring(step.text or "")
		report.composer_text = ""
		if text:match("^%s*$") or run_command(text) then
			return
		end
		announce(post(ME, text))
	end,
	setting = |step| -> set_setting(step.key, step.value),
	setting_button = fn(step)
		local callback = setting_buttons[step.key]
		if callback then
			callback()
		end
	end,
	action = fn(step)
		actions[step.index].callback(message_node(step.message))
	end,
	menu = fn(step)
		menu_actions[step.index].callback(message_node(step.message))
	end,
	sheet = fn(step)
		local sheet = sheets[step.sheet]
		if step.action == "close" or step.action == "dismiss" then
			sheet.entry.closed = true
		end
		if sheet.handler then
			sheet.handler(step.action, step.value)
		end
	end,
	sheet_closed = fn(step)
		sheets[step.sheet].entry.closed = true
	end,
	alert = fn(step)
		local alert = alerts[step.alert]
		alert.entry.closed = true
		if alert.callback then
			alert.callback(step.confirmed == true)
		end
	end,
	toast_button = fn(step)
		local toast = toasts[step.toast]
		local button = toast.options.buttons and toast.options.buttons[step.button]
		if button and type(button.on_press) == "function" then
			button.on_press(toast_handle(toast.entry))
		end
	end,
	toast_closed = fn(step)
		local toast = toasts[step.toast]
		toast.entry.closed = true
		if type(toast.options.on_close) == "function" then
			toast.options.on_close(toast_handle(toast.entry))
		end
	end,
	timer = fn(step)
		local timer = timers[step.index]
		if timer and not timer.cancelled then
			timer.fired = (timer.fired or 0) + 1
			timer.callback()
		end
	end,
	event = fn(step)
		local handler = event_handlers[step.index]
		if handler and handler.active then
			handler.callback(sample_payload(handler.event))
		end
	end,
	composer_button = fn(step)
		local button = composer_buttons[step.index]
		if button.on_press then
			button.on_press(composer_node())
		end
	end,
	decoration = fn(step)
		local decoration = decorators[step.index]
		for _, found in ipairs(nodes_for(decoration.target)) do
			if found.key == step.key and decoration.on_press then
				decoration.on_press(found.node, step.action)
			end
		end
	end,
	insert = fn(step)
		local insert = inserts[step.index]
		if insert.on_press then
			local node = step.message and message_node(step.message) or insert_node_for(step.selector or "")
			insert.on_press(node, step.action, step.value)
		end
	end,
	composer_text = fn(step)
		report.composer_text = tostring(step.text or "")
	end,
}

local fn selector_id(selector)
	if type(selector) == "string" then
		return selector
	end
	if type(selector) == "table" then
		return tostring(selector.id or selector.label or "")
	end
	return ""
end

local fn evaluate_decorations()
	for index, decoration in ipairs(decorators) do
		for _, found in ipairs(nodes_for(decoration.target)) do
			local specs = pill_specs(attempt("decorate(" .. decoration.target .. ")", decoration.decorator, found.node))
			if specs then
				local key = decoration.target .. ":" .. found.key
				report.decorations[key] = report.decorations[key] or {}
				for _, spec in ipairs(specs) do
					spec.decorator = index
					table.insert(report.decorations[key], spec)
				end
			end
		end
	end
	for _, relabel in ipairs(relabelers) do
		for _, found in ipairs(nodes_for(relabel.target)) do
			local label = attempt("relabel(" .. relabel.target .. ")", relabel.relabeler, found.node)
			if label ~= nil then
				report.relabels[relabel.target .. ":" .. found.key] = tostring(label)
			end
		end
	end
	for _, decorator in ipairs(backgrounds) do
		for _, sample in ipairs(messages) do
			local style = attempt("message_background", decorator, author_node(sample))
			if style ~= nil then
				report.backgrounds[sample.id] = describe(style)
			end
		end
	end
end

local fn built_nodes(result)
	if result == nil then
		return nil
	end
	local described = describe(result)
	if type(described) == "table" and (described.type ~= nil or described.text ~= nil or described.icon ~= nil or described.children ~= nil or next(described) == nil or not is_array(described)) then
		return { described }
	end
	return described
end

local fn evaluate_inserts()
	for index, insert in ipairs(inserts) do
		local id = selector_id(insert.selector)
		if id:find("^message%.content:") then
			for _, sample in ipairs(messages) do
				local nodes = built_nodes(attempt("insert(" .. id .. ")", insert.build, author_node(sample)))
				if nodes then
					report.inserts[#report.inserts + 1] = { index = index, selector = id, placement = "message", message = sample.id, nodes = nodes }
				end
			end
		else
			local nodes = built_nodes(attempt("insert(" .. id .. ")", insert.build, insert_node_for(id)))
			if nodes then
				local placement = "elsewhere"
				if id == "chat-input-container" or id == "composer-floating" then
					placement = "dock"
				elseif id:find("composer") then
					placement = "composer"
				elseif id:find("^navigation%.channel") then
					placement = "header"
				end
				report.inserts[#report.inserts + 1] = { index = index, selector = id, placement = placement, nodes = nodes }
			end
		end
	end
end

local fn action_entries(list)
	local entries = {}
	for index, action in ipairs(list) do
		local hidden = {}
		local labels = {}
		if type(action.options.when) == "function" then
			for _, sample in ipairs(messages) do
				local shown = attempt("message_action when", action.options.when, author_node(sample))
				if not shown then
					hidden[sample.id] = true
				elseif type(shown) == "string" then
					labels[sample.id] = shown
				end
			end
		end
		entries[index] = {
			index = index,
			label = tostring(action.label),
			icon = action.options.icon,
			danger = action.options.danger == true,
			place = action.options.place,
			hidden = hidden,
			labels = labels,
		}
	end
	return entries
end

local fn evaluate_surfaces()
	for index, button in ipairs(composer_buttons) do
		local options = button.options
		local visible = true
		if type(options.visible) == "function" then
			visible = attempt("composer_button visible", options.visible, composer_node()) ~= false
		end
		report.composer_buttons[index] = { index = index, key = button.key, label = options.label or button.key, icon = options.icon, color = describe(options.color), visible = visible }
	end
	report.actions = action_entries(actions)
	report.menu_actions = action_entries(menu_actions)
	for index, tab in ipairs(profile_tabs) do
		local nodes = type(tab.build) == "function" and built_nodes(attempt("profile_tab", tab.build, profile_node())) or nil
		report.profile_tabs[index] = { index = index, label = tostring(tab.label), nodes = nodes }
	end
	for index, handler in ipairs(event_handlers) do
		report.events[index] = { index = index, event = handler.event, active = handler.active }
	end
	for index, timer in ipairs(timers) do
		report.timers[index] = { index = index, ms = timer.ms, repeating = timer.repeating, cancelled = timer.cancelled, fired = timer.fired or 0 }
	end
end

local chunk, failure = load(source, "=main.lua", "t")
if chunk == nil then
	report.error = failure
else
	local ok, result = xpcall(chunk, debug and debug.traceback or tostring)
	if not ok then
		report.error = tostring(result)
	end
	for index, step in ipairs(type(state.interactions) == "table" and state.interactions or {}) do
		report.step = index
		local perform = performers[step.kind]
		if perform then
			attempt(step.kind, perform, step)
		end
	end
	evaluate_decorations()
	evaluate_inserts()
	evaluate_surfaces()
end

report.commands = api.commands.list()
report.world = {
	me = ME,
	users = users,
	guild = guild,
	channel = channel,
	messages = messages,
}

return encode(report)
