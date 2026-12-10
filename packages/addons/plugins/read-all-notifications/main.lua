local t = astral.i18n.t

local MESSAGES = "navigation.messages"
local READ_ALL = "read_all"
local CHECKMARK = "res://ic_mana_checkmark_large"
local RAIL_WIDTH = 72
local ROW_HEIGHT = 60
local BUTTON_SIZE = 48
local BUTTON_INSET = { 12, 6, 0, 0 }
local BUTTON_RADIUS = 16
local BUTTON_BACKGROUND = 0x1F97979F
local CHECKMARK_SIZE = 24
local CHECKMARK_COLOR = 0xFFFFFFFF
local CHANNELS_PER_SERVER = 200
local ACKS_PER_REQUEST = 100
local REQUEST_GAP_MS = 1000
local DISCORD_EPOCH_MS = 1420070400000
local TIMESTAMP_SHIFT = 22

local acked = {}
local latest = {}
local toast

local fn text(value)
	return value != nil and tostring(value) or nil
end

local fn newer(id, than)
	if id == nil or than == nil then
		return id != nil
	end
	if #id != #than then
		return #id > #than
	end
	return id > than
end

local fn later(first, second)
	return newer(first, second) and first or second
end

local fn now_id()
	return tostring((math.floor(astral.time.now_ms()) - DISCORD_EPOCH_MS) << TIMESTAMP_SHIFT)
end

local fn unread_channel(channel)
	local id = text(channel.id)
	local state = id and astral.discord.stored("read_states", id)
	if id == nil or (state == nil and latest[id] == nil) then
		return nil
	end
	state = state or {}
	local ack = later(acked[id], text(state.ack_message_id))
	local last = later(latest[id], later(text(state.last_message_id), text(channel.last_message_id)))
	local mentioned = acked[id] == nil and (tonumber(state.mention_count) or 0) > 0
	if newer(last, ack) or mentioned then
		return { id = id, last = last }
	end
	return nil
end

local fn unread_servers()
	local servers = {}
	for astral.discord.guilds() as guild do
		local channels = {}
		for astral.discord.stored_scan("channels", guild.id, CHANNELS_PER_SERVER) as row do
			local channel = unread_channel(row.value)
			if channel then
				channels[#channels + 1] = channel
			end
		end
		if #channels > 0 then
			servers[#servers + 1] = channels
		end
	end
	return servers
end

local fn announce(content)
	if toast then
		toast:close()
	end
	toast = astral.toasts.show({ title = t("TITLE"), content = content })
end

local fn send(acks, from)
	local batch = {}
	for index = from, math.min(from + ACKS_PER_REQUEST - 1, #acks) do
		batch[#batch + 1] = acks[index]
	end
	astral.discord.request({ method = "POST", path = "/read-states/ack-bulk", body = { read_states = batch } }, fn(response)
		if not response.ok then
			announce(t("FAILED"))
		elseif from + ACKS_PER_REQUEST <= #acks then
			astral.time.after(REQUEST_GAP_MS, || -> send(acks, from + ACKS_PER_REQUEST))
		end
	end)
end

local fn read_all()
	local servers = unread_servers()
	if #servers == 0 then
		announce(t("NOTHING_UNREAD"))
		return
	end
	local now = now_id()
	local acks = {}
	for servers as channels do
		for channels as channel do
			acked[channel.id] = later(channel.last, now)
			local ack = { channel_id = channel.id, message_id = acked[channel.id] }
			astral.gateway.dispatch(astral.DispatchType.MessageAck, { channel_id = ack.channel_id, message_id = ack.message_id, mention_count = 0, flags = 0 })
			acks[#acks + 1] = { channel_id = ack.channel_id, message_id = ack.message_id, read_state_type = 0 }
		end
	end
	send(acks, 1)
	announce(t("MARKED_READ", { count = #servers }))
end

astral.events.on(astral.Event.MessageCreate, fn(event)
	if event.guild_id and not event.from_me and not event.open then
		local channel = text(event.channel_id)
		latest[channel] = later(text(event.message_id), latest[channel])
	end
end)

astral.ui.patch({ id = MESSAGES }, fn(node)
	if node.id == MESSAGES then
		return { size_scale = 2 }
	end
end)

astral.ui.insert({ id = MESSAGES }, fn(node)
	if node.id != MESSAGES then
		return nil
	end
	return {
		type = astral.InsertNodeType.View,
		margin = { 0, ROW_HEIGHT, 0, 0 },
		width = RAIL_WIDTH,
		height = ROW_HEIGHT,
		children = {
			{
				type = astral.InsertNodeType.View,
				action = READ_ALL,
				label = t("READ_ALL"),
				margin = BUTTON_INSET,
				width = BUTTON_SIZE,
				height = BUTTON_SIZE,
				radius = BUTTON_RADIUS,
				background = BUTTON_BACKGROUND,
				justify = astral.Justify.Center,
				align = astral.Align.Center,
				children = {
					{
						type = astral.InsertNodeType.Image,
						icon = CHECKMARK,
						width = CHECKMARK_SIZE,
						height = CHECKMARK_SIZE,
						color = CHECKMARK_COLOR,
					},
				},
			},
		},
	}
end, fn(_, action)
	if action == READ_ALL then
		read_all()
	end
end)
