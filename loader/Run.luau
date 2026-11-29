--[[
	Turns OldChat on for a player from the server console (F9 > Server), with
	nothing installed in the game. See "Running from the console" in README.md.

	OldChat replaces the general chat for these players: what they type in Roblox's
	chat bar goes through OldChat, and they stop seeing everyone else's general
	chat. Clients can't loadstring, so the chat bar itself is still Roblox's, and
	the server draws the bubbles.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local TextChatService = game:GetService("TextChatService")

local SERVER_URL = "https://raw.githubusercontent.com/Yazukxa/OldChatSystem/main/src/OldChatServer.luau"
local CONTROL_NAME = "OldChatControl"
local GUI_PREFIX = "OldChatBubbles_"
local INAUDIBLE_TEXT = "[Inaudible]"
local CAN_CHAT_ATTEMPTS = 3
local CAN_CHAT_RETRY_DELAY = 1
local PERMISSION_LIFETIME = 60
local BUBBLE_LIFETIME = 10
local MAX_BUBBLES = 3
local GENERAL_CHANNEL_NAME = "RBXGeneral"
local E2EN_REMOTES_NAME = "e2enServices"
local TALK_KIND = "Proximity"
local UNESCAPE_PASSES = 2
local ESCAPES = {
	{ "&lt;", "<" },
	{ "&gt;", ">" },
	{ "&quot;", '"' },
	{ "&apos;", "'" },
	{ "&amp;", "&" },
}

local COMMANDS = {
	{ alias = "/o", kind = TALK_KIND },
	{ alias = "/ow", kind = "Whisper" },
	{ alias = "/oi", kind = "InnerThought" },
}

type Permission = {
	allowed: boolean,
	expiresAt: number,
}

local service: any = nil
local isStarting = false
local generalChannel: TextChannel? = nil
local enabledUserIds: { [number]: boolean } = {}
local enabledPlayers: { [Player]: boolean } = {}
local permissions: { [Player]: { [Player]: Permission } } = {}
local messageHandlers: { (player: Player, body: string, kind: string) -> () } = {}

-- Roblox decides who may chat (age checks, parental controls, account settings).
-- If it can't answer, the player isn't let in.
local function canChat(player: Player): boolean
	for attempt = 1, CAN_CHAT_ATTEMPTS do
		local success, allowed = pcall(function()
			return (TextChatService :: any):CanUserChatAsync(player.UserId)
		end)
		if success then
			return allowed == true
		end
		if attempt < CAN_CHAT_ATTEMPTS then
			task.wait(CAN_CHAT_RETRY_DELAY)
		end
	end
	return false
end

local function canPlayersChat(sender: Player, recipient: Player): boolean
	if sender == recipient then
		return true
	end

	local now = os.clock()
	local entries = permissions[sender]
	local cached = if entries then entries[recipient] else nil
	if cached and now < cached.expiresAt then
		return cached.allowed
	end

	local success, allowed = pcall(function()
		return (TextChatService :: any):CanUsersChatAsync(sender.UserId, recipient.UserId)
	end)
	if not success then
		return false
	end

	if sender.Parent and recipient.Parent then
		local senderEntries = permissions[sender] or {}
		permissions[sender] = senderEntries
		senderEntries[recipient] = {
			allowed = allowed == true,
			expiresAt = now + PERMISSION_LIFETIME,
		}
	end
	return allowed == true
end

local function formatBody(text: string): string
	local formatted = text:gsub("&", "&amp;")
	formatted = formatted:gsub("<", "&lt;")
	formatted = formatted:gsub(">", "&gt;")
	formatted = formatted:gsub("%*%*%*([^\n]-)%*%*%*", "<b><i>%1</i></b>")
	formatted = formatted:gsub("%*%*([^\n]-)%*%*", "<b>%1</b>")
	formatted = formatted:gsub("%*([^\n]-)%*", "<i>%1</i>")
	return formatted
end

local function getBubbleGui(playerGui: Instance, sender: Player, head: BasePart): BillboardGui
	local name = GUI_PREFIX .. sender.UserId
	local existing = playerGui:FindFirstChild(name)
	if existing then
		local existingGui = existing :: BillboardGui
		existingGui.Adornee = head
		return existingGui
	end

	local gui = Instance.new("BillboardGui")
	gui.Name = name
	gui.Adornee = head
	gui.AlwaysOnTop = true
	gui.ResetOnSpawn = false
	gui.MaxDistance = 100
	gui.Size = UDim2.fromOffset(300, 240)
	gui.SizeOffset = Vector2.new(0, 0.5)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 2, 0)

	local layout = Instance.new("UIListLayout")
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 4)
	layout.Parent = gui

	gui.Parent = playerGui
	return gui
end

-- A gui the server puts in someone's PlayerGui is only seen by that player.
local function showBubble(recipient: Player, sender: Player, character: Model, text: string)
	local playerGui = recipient:FindFirstChildOfClass("PlayerGui")
	local head = character:FindFirstChild("Head")
	if not playerGui or not head or not head:IsA("BasePart") then
		return
	end

	local gui = getBubbleGui(playerGui, sender, head)
	local count = ((gui:GetAttribute("Count") :: number?) or 0) + 1
	gui:SetAttribute("Count", count)

	local label = Instance.new("TextLabel")
	label.Name = "Bubble"
	label.LayoutOrder = count
	label.AutomaticSize = Enum.AutomaticSize.XY
	label.BackgroundColor3 = Color3.fromRGB(250, 250, 250)
	label.BackgroundTransparency = 0.1
	label.Font = Enum.Font.GothamMedium
	label.RichText = true
	label.TextColor3 = Color3.fromRGB(57, 59, 61)
	label.TextSize = 16
	label.TextWrapped = true
	label.Text = text

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = label

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 6)
	padding.PaddingBottom = UDim.new(0, 6)
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = label

	local constraint = Instance.new("UISizeConstraint")
	constraint.MaxSize = Vector2.new(290, math.huge)
	constraint.Parent = label

	label.Parent = gui

	local bubbles: { TextLabel } = {}
	for _, child in gui:GetChildren() do
		if child.Name == "Bubble" then
			table.insert(bubbles, child :: TextLabel)
		end
	end
	table.sort(bubbles, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for index = 1, #bubbles - MAX_BUBBLES do
		bubbles[index]:Destroy()
	end

	task.delay(BUBBLE_LIFETIME, function()
		label:Destroy()
		if gui.Parent and not gui:FindFirstChild("Bubble") then
			gui:Destroy()
		end
	end)
end

local function clearBubbles(player: Player)
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end

	for _, child in playerGui:GetChildren() do
		if string.sub(child.Name, 1, #GUI_PREFIX) == GUI_PREFIX then
			child:Destroy()
		end
	end
end

-- Every bubble goes through canPlayersChat before another player sees it.
local function createBubbleSignal(getText: (...any) -> string): any
	local signal = {}

	function signal:Fire(recipient: Player, character: Model, ...: any)
		local sender = Players:GetPlayerFromCharacter(character)
		if not sender then
			return
		end

		-- Roblox already shows senders their own general chat messages.
		local kind = ...
		if generalChannel and sender == recipient and kind == TALK_KIND then
			return
		end

		local text = getText(...)
		task.spawn(function()
			if canPlayersChat(sender, recipient) and enabledPlayers[recipient] then
				showBubble(recipient, sender, character, text)
			end
		end)
	end

	function signal:Connect() end

	return signal
end

-- Roblox escapes the text it gives the server. formatBody escapes it again
-- before it's shown.
local function unescape(text: string): string
	local result = text
	for _ = 1, UNESCAPE_PASSES do
		for _, entry in ESCAPES do
			result = string.gsub(result, entry[1], entry[2])
		end
	end
	return result
end

local function sendToOldChat(player: Player, body: string, kind: string)
	for _, handler in messageHandlers do
		task.spawn(handler, player, body, kind)
	end
end

-- Runs once for each possible recipient, including the sender.
local function shouldDeliver(message: TextChatMessage, target: TextSource): boolean
	local source = message.TextSource
	local sender = if source then Players:GetPlayerByUserId(source.UserId) else nil
	local recipient = Players:GetPlayerByUserId(target.UserId)

	if sender and enabledPlayers[sender] then
		if recipient ~= sender then
			return false
		end
		sendToOldChat(sender, unescape(message.Text), TALK_KIND)
		return true
	end

	return not (recipient and enabledPlayers[recipient])
end

-- A channel only has one ShouldDeliverCallback, and a script can't read the old
-- one to put it back. e2en games use theirs for mutes and hearing range, so
-- those keep their chat and use /o instead.
local function findReplaceableChannel(): TextChannel?
	if ReplicatedStorage:FindFirstChild(E2EN_REMOTES_NAME) then
		return nil
	end

	local channels = TextChatService:FindFirstChild("TextChannels")
	local channel = if channels then channels:FindFirstChild(GENERAL_CHANNEL_NAME) else nil
	if not channel or not channel:IsA("TextChannel") then
		return nil
	end
	return channel
end

local function updateGeneralChannel()
	local channel: any = generalChannel
	if channel then
		channel.ShouldDeliverCallback = if next(enabledPlayers) then shouldDeliver else nil
	end
end

local function createHost(): any
	local enabled = {}

	function enabled:Get(): boolean
		return false
	end

	function enabled:Set() end

	function enabled:SetTop() end

	function enabled:SetFor(player: Player, value: any)
		enabledPlayers[player] = (if value == true then true else nil) :: any
		updateGeneralChannel()
		if value ~= true then
			clearBubbles(player)
		end
	end

	function enabled:GetFor(player: Player): boolean
		return enabledPlayers[player] == true
	end

	local sendChatMessage = {}

	function sendChatMessage:Fire() end

	function sendChatMessage:Connect(handler: (player: Player, body: string, kind: string) -> ())
		table.insert(messageHandlers, handler)
	end

	local receiveChatLog = {}

	function receiveChatLog:Fire() end

	function receiveChatLog:Connect() end

	return {
		Client = {
			Enabled = enabled,
			SendChatMessage = sendChatMessage,
			ReceiveChatLog = receiveChatLog,
			ReceiveChatMessage = createBubbleSignal(function(kind: string, body: string): string
				return service:GetFilter(kind).Format(formatBody(body))
			end),
			ReceiveInaudible = createBubbleSignal(function(): string
				return INAUDIBLE_TEXT
			end),
		},
	}
end

local function createCommands()
	for _, entry in COMMANDS do
		if generalChannel and entry.kind == TALK_KIND then
			continue
		end

		local command = Instance.new("TextChatCommand")
		command.Name = "OldChat" .. entry.kind
		command.PrimaryAlias = entry.alias
		command.AutocompleteVisible = false
		command.Triggered:Connect(function(source: TextSource, text: string)
			local player = Players:GetPlayerByUserId(source.UserId)
			local body = string.match(text, "^%S+%s+(.*%S)")
			if not player or not body then
				return
			end

			sendToOldChat(player, body, entry.kind)
		end)
		command.Parent = TextChatService
	end
end

local function onPlayerRemoving(player: Player)
	enabledPlayers[player] = nil
	updateGeneralChannel()
	permissions[player] = nil
	for _, entries in permissions do
		entries[player] = nil
	end
end

local function fetchServer(): any
	local chunk, compileError = loadstring(HttpService:GetAsync(SERVER_URL, true), "=OldChatServer")
	if not chunk then
		error(compileError, 0)
	end
	return (chunk :: any)()
end

local function start(): (boolean, string?)
	while isStarting do
		task.wait()
	end
	if service then
		return true, nil
	end

	if TextChatService.ChatVersion ~= Enum.ChatVersion.TextChatService then
		return false, "this game doesn't use TextChatService"
	end

	isStarting = true
	local success, result = pcall(function()
		local newService = fetchServer().Attach(createHost(), {
			-- Brings OldChat back if the player rejoins this server.
			EnabledFor = function(player: Player): boolean
				return enabledUserIds[player.UserId] == true and canChat(player)
			end,
		})
		newService:Start()
		return newService
	end)
	if success then
		service = result
		generalChannel = findReplaceableChannel()
		Players.PlayerRemoving:Connect(onPlayerRemoving)
		createCommands()
	end
	isStarting = false

	if not success then
		return false, tostring(result)
	end
	return true, nil
end

local function findPlayer(name: string): Player?
	for _, player in Players:GetPlayers() do
		if string.lower(player.Name) == string.lower(name) then
			return player
		end
	end
	return nil
end

local function handle(action: string, name: string): (boolean, string)
	local player = findPlayer(name)
	if not player then
		return false, `{name} isn't in this server`
	end

	if action == "unload" then
		enabledUserIds[player.UserId] = nil
		if service then
			service.Client.Enabled:SetFor(player, false)
		end
		return true, `Off for {player.Name}`
	end

	if not canChat(player) then
		return false, `Roblox doesn't allow {player.Name} to chat (or couldn't confirm it), so OldChat stays off for them`
	end

	local started, problem = start()
	if not started then
		return false, `Couldn't start: {problem}`
	end

	if not player.Parent then
		return false, `{player.Name} left`
	end

	enabledUserIds[player.UserId] = true
	service.Client.Enabled:SetFor(player, true)

	if generalChannel then
		return true, `On for {player.Name}, replacing their general chat. They chat normally: /ow whisper, /oi think`
	end
	return true, `On for {player.Name}, but this game's chat can't be replaced: /o talk, /ow whisper, /oi think`
end

-- Every console command runs a new copy of this file. The first copy in a server
-- owns the chat, and later copies pass their commands on to it.
local function run(action: string, ...: any)
	local control = ServerStorage:FindFirstChild(CONTROL_NAME) :: BindableFunction?
	if not control then
		local newControl = Instance.new("BindableFunction")
		newControl.Name = CONTROL_NAME
		newControl.OnInvoke = handle
		newControl.Parent = ServerStorage
		control = newControl
	end

	for _, name in { ... } do
		if typeof(name) ~= "string" then
			warn("[OldChat] Usernames need to be in quotes")
			continue
		end

		local success, message = (control :: BindableFunction):Invoke(action, name)
		if success then
			print(`[OldChat] {message}`)
		else
			warn(`[OldChat] {message}`)
		end
	end
end

local OldChat = {}

function OldChat.load(...: any)
	run("load", ...)
end

function OldChat.unload(...: any)
	run("unload", ...)
end

return setmetatable(OldChat, {
	__call = function(_, ...: any)
		run("load", ...)
	end,
})
