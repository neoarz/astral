local DISCORD_EPOCH_MS = 1420070400000
local NOW = "4194304000"

local guilds = { { id = "1", name = "one" }, { id = "2", name = "two" }, { id = "3", name = "three" } }
local channels = {
	["1"] = {
		{ key = "1:10", value = { id = "10" } },
		{ key = "1:11", value = { id = "11" } },
		{ key = "1:12", value = { id = "12" } },
		{ key = "1:13", value = { id = "13", last_message_id = "900" } },
	},
	["2"] = { { key = "2:20", value = { id = "20" } } },
	["3"] = { { key = "3:30", value = { id = "30", last_message_id = "9999999999" } } },
}
local read_states = {
	["10"] = { ack_message_id = "400", last_message_id = "500", mention_count = 0 },
	["11"] = { ack_message_id = "700", last_message_id = "700", mention_count = 0 },
	["12"] = { ack_message_id = "800", last_message_id = "800", mention_count = 2 },
	["20"] = { ack_message_id = "100", last_message_id = "99", mention_count = 0 },
	["30"] = { ack_message_id = "600", mention_count = 0 },
}

local patcher, inserted, on_message
local toasts, dispatched, requests, timers = {}, {}, {}, {}

astral = {
	i18n = {
		t = fn(key, values)
			return values and $"{key}:{values.count}" or key
		end,
	},
	time = {
		now_ms = || -> DISCORD_EPOCH_MS + 1000,
		after = fn(ms, func)
			timers[#timers + 1] = { ms = ms, func = func }
		end,
	},
	discord = {
		guilds = || -> guilds,
		stored = fn(table_name, key)
			assert(table_name == "read_states")
			return read_states[key]
		end,
		stored_scan = fn(table_name, prefix, limit)
			assert(table_name == "channels" and limit == 200)
			return channels[prefix] or {}
		end,
		request = fn(spec, func)
			requests[#requests + 1] = { spec = spec, respond = func }
		end,
	},
	gateway = {
		dispatch = fn(kind, data)
			dispatched[#dispatched + 1] = { kind = kind, data = data }
			return true
		end,
	},
	toasts = {
		show = fn(options)
			options.close = fn(self)
				self.closed = true
			end
			toasts[#toasts + 1] = options
			return options
		end,
	},
	events = {
		on = fn(event, func)
			assert(event == astral.Event.MessageCreate)
			on_message = func
		end,
	},
	ui = {
		patch = fn(selector, func)
			assert(selector.id == "navigation.messages")
			patcher = func
		end,
		insert = fn(selector, build, on_press)
			assert(selector.id == "navigation.messages")
			inserted = { build = build, press = on_press }
		end,
	},
}
dofile(arg[1])

local fn tap()
	inserted.press({ id = "navigation.messages" }, "read_all")
end

local fn last_toast()
	return toasts[#toasts]
end

local fn reset()
	toasts, dispatched, requests, timers = {}, {}, {}, {}
end

assert(patcher({ id = "navigation.messages" }).size_scale == 2, "doubles the Messages row to make room below it")
assert(patcher({ id = "navigation.messages.badge" }) == nil, "leaves nodes that only share the prefix alone")
assert(inserted.build({ id = "navigation.messages.badge" }) == nil, "adds the button only under Messages itself")

local slot = inserted.build({ id = "navigation.messages" })
assert(slot.margin[2] == 60 and slot.height == 60 and slot.width == 72, "fills the new slot under Messages")
local button = slot.children[1]
assert(button.action == "read_all" and button.label == "READ_ALL", "names the button for VoiceOver")
assert(button.width == 48 and button.height == 48 and button.radius == 16, "matches a server icon")
assert(button.children[1].icon == "res://ic_mana_checkmark_large")

inserted.press({ id = "navigation.messages" }, "other")
assert(#toasts == 0 and #requests == 0, "ignores other actions")

tap()
assert(last_toast().title == "TITLE" and last_toast().content == "MARKED_READ:2", "counts the servers it marked")
local marked = {}
for dispatched as event do
	assert(event.kind == astral.DispatchType.MessageAck and event.data.mention_count == 0 and event.data.flags == 0)
	assert(event.data.version == nil, "never invents a read state version")
	marked[event.data.channel_id] = event.data.message_id
end
assert(marked["10"] == NOW, "acks an older last message with the current time, like Discord")
assert(marked["12"] == NOW, "clears a channel that only has mentions left")
assert(marked["30"] == "9999999999", "acks up to the channel's last message when it is newer")
assert(marked["11"] == nil and marked["20"] == nil, "skips channels already read, comparing ids by length first")
assert(marked["13"] == nil, "skips channels Discord has no read state for")
assert(#requests == 1, "sends one request for a few channels")
local request = requests[1].spec
assert(request.method == "POST" and request.path == "/read-states/ack-bulk")
assert(#request.body.read_states == 3 and request.body.read_states[1].read_state_type == 0)
requests[1].respond({ ok = true, status = 204 })
assert(#timers == 0, "stops after the last batch")

local marked_toast = last_toast()
reset()
tap()
assert(last_toast().content == "NOTHING_UNREAD", "remembers what it read while Discord's store catches up")
assert(marked_toast.closed and not last_toast().closed, "replaces its last toast instead of stacking another")
assert(#requests == 0 and #dispatched == 0)

on_message({ channel_id = "20", guild_id = "2", message_id = "99999999999", from_me = false, open = false })
on_message({ channel_id = "11", guild_id = "1", message_id = "99999999999", from_me = true, open = false })
on_message({ channel_id = "11", guild_id = "1", message_id = "99999999999", from_me = false, open = true })
on_message({ channel_id = "50", message_id = "99999999999", from_me = false, open = false })
reset()
tap()
assert(last_toast().content == "MARKED_READ:1", "catches messages that arrived after launch")
assert(#dispatched == 1 and dispatched[1].data.channel_id == "20" and dispatched[1].data.message_id == "99999999999")

reset()
local many = {}
for index = 1, 150 do
	local id = tostring(1000 + index)
	many[index] = { key = $"4:{id}", value = { id = id } }
	read_states[id] = { ack_message_id = "1", last_message_id = "2", mention_count = 0 }
end
guilds[#guilds + 1] = { id = "4", name = "four" }
channels["4"] = many
tap()
assert(#requests == 1 and #requests[1].spec.body.read_states == 100, "sends at most 100 acks a request")
requests[1].respond({ ok = true, status = 204 })
assert(#timers == 1 and timers[1].ms == 1000, "waits a second between requests")
timers[1].func()
assert(#requests == 2 and #requests[2].spec.body.read_states == 50)
assert(requests[2].spec.body.read_states[1].channel_id == "1101", "picks up where the last request stopped")
requests[2].respond({ ok = false, status = 429 })
assert(last_toast().content == "FAILED", "says so when Discord refuses")
assert(#timers == 1, "stops sending after a failure")

print("read-all-notifications ok")
