-- link.lua  (test-place build)
-- Custom chat relay — replicated from guppycommunicationdevice/link.lua
-- Test-place changes:
--   debug = true       (prints to output)
--   strict = false     (skips CanUsersChatAsync, works in solo/test servers)
--   rank  = 0          (all players can use ;commands)
--   need.*= 0          (yell / help open to everyone)
--   auto-start kept    (mod.Start() at the bottom)
--   all optional deps  (Introductions, LanguageDictionary, etc.) are soft –
--   the script keeps working when they are absent
-- e2en game support (this test place uses ServerScriptService.MainModule / e2en):
--   TextChatCommands /link /linkw /linkt added so players send via the native bar
--   TextChatService:DisplayBubble() fallback when guppyco template is absent
--   ChatModule.OnMessageDelivered hook for sound/visual effects

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local StarterGui = game:GetService("StarterGui")
local svc = game:GetService(("ecivreStahCtxeT"):reverse())
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local opts = {
	ver = 1,
	range = 75,
	short = 8,
	near = 20,
	burst = 8,
	window = 2,
	maxlen = 200,
	cmdlen = 1000,
	strict = false,   -- TEST: skip CanUsersChatAsync
	rank = 0,         -- TEST: everyone can use ;commands
	guiname = "link",
	linkname = "link",
	tint = "rgb(125, 200, 255)",
	font = "Cartoon",
	debug = true,     -- TEST: verbose output
}

local cmds = {
	m = "Message",
	cm = "CharacterMessage",
	sm = "",
	notif = true,
	snotif = true,
	schat = true,
	yell = true,
	help = true,
	specialsm = true,
}

local need = {
	yell = 0,
	help = 0,
}

local mod = {}
mod.Config = opts

local base = (script and script:FindFirstChild("guppyco")) or ServerStorage:FindFirstChild("guppyco")
local on = false
local link = nil
local cmdlink = nil
local conns = {}
local watch = {}
local rates = {}
local seen = {}
local textCmds = {}  -- TextChatCommand instances created by us

local function log(...)
	if opts.debug then
		print("[link]", ...)
	end
end

local function dig(root, path)
	for part in path:gmatch("[^%.]+") do
		root = root and root:FindFirstChild(part)
	end
	return root
end

local function load(root, path)
	local obj = dig(root, path)
	if not obj or not obj:IsA("ModuleScript") then
		return nil
	end
	local ok, res = pcall(require, obj)
	return ok and res or nil
end

local txt  = load(ReplicatedStorage, "Modules.ChatText")
local fmt  = load(ReplicatedStorage, "Modules.MDify.MDify")
local names = load(ServerScriptService, "ServerModules.Introductions")
local dict = load(ReplicatedStorage, "LanguageDictionary")
local mix  = load(ServerScriptService, "MHandler.GarbleSystem")
local downed = load(ServerScriptService, "ServerModules.DownedEffect")

local function plain(str)
	return str
end

local function uncensor(state)
	if not txt then return end
	if state then
		txt.KeptCensor = txt.KeptCensor or txt.Censor
		txt.Censor = plain
	elseif txt.KeptCensor then
		txt.Censor = txt.KeptCensor
		txt.KeptCensor = nil
	end
end

local function remotes()
	return ReplicatedStorage:FindFirstChild("Remotes")
end

local function fx()
	local folder = remotes()
	return folder and folder:FindFirstChild("ClientEffects")
end

local function trim(str)
	return (str:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function cut(str, max)
	local at = utf8.offset(str, max + 1)
	if at then return str:sub(1, at - 1) end
	return str
end

local function stamp()
	local short = ""
	for _, part in tostring(os.date("%Z")):split(" ") do
		short ..= part:sub(1, 1)
	end
	return os.date("%I") .. ":" .. os.date("%M") .. " " .. short
end

local function allow(plr)
	local now = os.clock()
	local rate = rates[plr]
	if not rate or now - rate.Start > opts.window then
		rate = { Start = now, Count = 0 }
		rates[plr] = rate
	end
	rate.Count += 1
	return rate.Count <= opts.burst
end

local function rank(plr)
	-- always staff-rank in Studio; otherwise read attribute
	if RunService:IsStudio() then return 5 end
	return tonumber(plr:GetAttribute("StaffRank")) or 0
end

local function notice(plr, str)
	local ce = fx()
	if ce then
		ce:FireClient(plr, "PMHolder", { Caller = plr, Message = str })
	end
end

local function reach(loudguy, nosyguy)
	-- strict = false in test build, so always allow
	if not opts.strict or loudguy == nosyguy then return true end
	local key = loudguy.UserId .. ":" .. nosyguy.UserId
	local hit = seen[key]
	local now = os.clock()
	if hit and now - hit.At < 60 then return hit.Ok end
	local ok, res = pcall(svc.CanUsersChatAsync, svc, loudguy.UserId, nosyguy.UserId)
	local allowed = not ok or res == true
	seen[key] = { At = now, Ok = allowed }
	return allowed
end

local function near(origin, range)
	local list = {}
	for _, other in Players:GetPlayers() do
		local char = other.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		if root and (root.Position - origin).Magnitude <= range then
			table.insert(list, other)
		end
	end
	return list
end

local function owner(plr)
	local alive = workspace:FindFirstChild("Alive")
	return (alive and alive:FindFirstChild(plr.Name .. "_Corpse")) or plr.Character
end

local function flagged(plr)
	if mix and type(mix.IsGarbled) == "function" then
		local ok, res = pcall(mix.IsGarbled, plr.UserId)
		if ok then return res == true end
	end
	return plr:GetAttribute("ChatGarbled") == true
end

local function escape(str)
	if txt and txt.Escape then return txt.Escape(str) end
	return (str:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function markup(str)
	if fmt and fmt.MarkdownToRichText then
		local ok, res = pcall(fmt.MarkdownToRichText, str)
		if ok and type(res) == "string" then return res end
	end
	return str
end

local function prep(str, ctx)
	if str:find("{.-}") then str = str:gsub("[{}]", "") end
	str = markup(escape(str))
	if txt then
		if ctx.flagged and txt.Garble then
			local ok, res = pcall(txt.Garble, str)
			if ok and type(res) == "string" then str = res end
		end
		if ctx.down and txt.Downed then
			local ok, res = pcall(txt.Downed, str)
			if ok and type(res) == "string" then str = res end
		end
		if (ctx.merry or 0) > 0 and txt.Merry then
			local ok, res = pcall(txt.Merry, str, ctx.merry)
			if ok and type(res) == "string" then str = res end
		end
	end
	return str
end

local function known(nosyguy)
	local char = nosyguy.Character
	local data = char and char:FindFirstChild("PlayerData")
	return string.split(data and data:GetAttribute("KnownLanguages") or "", ",")
end

local function tint(ctx, msg)
	if not ctx.actor:GetAttribute("FairyFlight") then return msg end
	return '<font color="' .. opts.tint .. '" face="' .. opts.font .. '">' .. msg .. "</font>"
end

local function encode(str, mode, actor, nosyguy)
	local out = {}
	local pos = 1
	while pos <= #str do
		local first, last = str:find("<[^>]*>", pos)
		local efirst, elast = str:find("&#?%w+;", pos)
		if efirst and (not first or efirst < first) then
			first, last = efirst, elast
		end
		if not first then
			table.insert(out, dict.Cipher(str:sub(pos), mode, actor, nosyguy, false))
			break
		end
		if first > pos then
			table.insert(out, dict.Cipher(str:sub(pos, first - 1), mode, actor, nosyguy, false))
		end
		table.insert(out, str:sub(first, last))
		pos = last + 1
	end
	return table.concat(out)
end

local specials = {
	Sinner = function(str, isknown)
		return isknown and ("[SINNER] < " .. str .. " >") or "< . . . >"
	end,
	Scroomspeech = function(str, isknown)
		return isknown and ("[S] " .. str) or ". . ."
	end,
	SignLanguage = function(str, isknown)
		return isknown and ("[SGN] < " .. str .. " >") or nil
	end,
	LM_450 = function(str, isknown)
		if isknown then return "[LM] " .. str end
		local words = {}
		for _ in string.gmatch(str, "%S+") do
			table.insert(words, math.random(1, 2) == 1 and "Beep" or "push")
		end
		return table.concat(words, " ")
	end,
}

local function shape(nosyguy, ctx, msg)
	if ctx.kind == "Thought" then
		msg = "[ " .. msg .. " ]"
	elseif ctx.kind == "Whisper" then
		msg = '<font size="13"> [w] ' .. msg .. "</font>  "
	end
	local mode = ctx.mode
	if mode == "Default" or not dict then
		return tint(ctx, msg)
	end
	local isknown = table.find(known(nosyguy), mode) ~= nil
	local specok, spec = pcall(dict.IsSpecial, mode)
	if specok and spec then
		local rule = specials[mode]
		if rule then return rule(msg, isknown) end
		return isknown and msg or nil
	end
	if isknown then
		local colorok, color = pcall(dict.GetColor, mode)
		if colorok and color then
			msg = '<font color="' .. color .. '">' .. msg .. "</font>"
		end
		return tint(ctx, msg)
	end
	local encodeok, encoded = pcall(encode, msg, mode, ctx.actor, nosyguy)
	return tint(ctx, encodeok and encoded or msg)
end

local function play(src, actor, setup)
	if not src or not src:IsA("Sound") then return end
	local copy = src:Clone()
	copy.Parent = actor:FindFirstChild("Head") or actor
	if setup then setup(copy) end
	copy:Play()
	Debris:AddItem(copy, 5)
end

local sfx = {
	Sinner = function(str, actor)
		local folder = dig(ReplicatedStorage, "Assets.Clockwork")
		if not folder then return end
		local name = "D_Normal"
		if str:find("!!", 1, true) then name = "D_Angry"
		elseif str:find("??", 1, true) then name = "D_Click"
		elseif str:find("!?", 1, true) or str:find("?!", 1, true) then name = "D_Surprise"
		end
		play(folder:FindFirstChild(name), actor)
	end,
	Scroomspeech = function(_, actor)
		play(dig(ReplicatedStorage, "Sounds.Squeak"), actor, function(sound)
			local data = actor:FindFirstChild("PlayerData")
			data = data and data.Value
			local race = data and data:FindFirstChild("Race")
			if not race then return end
			if race.Value ~= "Scroom" then sound.PlaybackSpeed = 0.8 end
			if race.Value == "Metascroom" then
				local reverb = sound:FindFirstChild("ReverbSoundEffect")
				if reverb then reverb.Enabled = true end
			end
		end)
	end,
	SignLanguage = function(str, actor)
		local folder = dig(ReplicatedStorage, "Animations.Sign")
		local hum = actor:FindFirstChildOfClass("Humanoid")
		local anim = hum and hum:FindFirstChildOfClass("Animator")
		if not folder or not anim then return end
		local low = string.lower(str)
		local short = #low < 15
		local yesno = #low <= 3 or low:find("yes") ~= nil or low:find("no") ~= nil
		local name
		if short and not yesno then
			if low:find("mute") and #low <= 9 then
				name = (low:find("im") or low:find("i'm")) and "Mute" or ("Small" .. math.random(1, 3))
			elseif low:find("deaf") and #low <= 9 then
				name = (low:find("im") or low:find("i'm")) and "Deaf" or ("Small" .. math.random(1, 3))
			else
				name = "Small" .. math.random(1, 3)
			end
		elseif short and yesno then
			if low:find("yes") and not low:find("no") then name = "Yes"
			elseif low:find("no") and not low:find("yes") then name = "No"
			else name = "Small" .. math.random(1, 3)
			end
		else
			name = "LongSet" .. math.random(1, 3)
		end
		local animation = folder:FindFirstChild(name)
		if animation then anim:LoadAnimation(animation):Play() end
	end,
	LM_450 = function(str, actor)
		local folder = dig(ReplicatedStorage, "Sounds.Robotica")
		if not folder then return end
		local beeps = {
			folder:FindFirstChild("Beep1"),
			folder:FindFirstChild("Beep2"),
			folder:FindFirstChild("Beep3"),
		}
		local rng = Random.new()
		for _ in string.gmatch(str, "%S+") do
			play(beeps[math.random(1, 3)], actor, function(sound)
				sound.PlaybackSpeed = rng:NextNumber(0.8, 1.15)
				sound.Volume = 0.6
			end)
			task.wait(0.035)
		end
	end,
}

local function effects(ctx)
	local actor = ctx.actor
	if actor:GetAttribute("FairyFlight") then
		local choices = {}
		local folder = dig(ReplicatedStorage, "Sounds.FairyChatSend")
		for _, sound in folder and folder:GetChildren() or {} do
			if sound:IsA("Sound") and sound.SoundId ~= "" then
				table.insert(choices, sound)
			end
		end
		if #choices > 0 then
			play(choices[math.random(1, #choices)], actor, function(sound)
				sound.PlaybackSpeed = math.random(95, 105) / 100
			end)
		end
	end
	local effect = sfx[ctx.mode]
	if effect then
		local ok, err = pcall(effect, ctx.str, ctx.actor)
		if not ok then log("language effect failed: " .. tostring(err)) end
	end
end

local BUBBLE_LIFETIME = 10
local MAX_BUBBLES    = 3
local GUI_PREFIX     = "LinkBubble_"

local function makeBubble(nosyguy, head, str)
	local pgui = nosyguy:FindFirstChildOfClass("PlayerGui")
	if not pgui then return end

	local name = GUI_PREFIX .. (Players:GetPlayerFromCharacter(head.Parent) or nosyguy).UserId
	local gui = pgui:FindFirstChild(name)
	if not gui then
		gui = Instance.new("BillboardGui")
		gui.Name = name
		gui.AlwaysOnTop = false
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
		gui.Parent = pgui
	end
	gui.Adornee = head

	local count = (gui:GetAttribute("Count") or 0) + 1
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
	label.Text = str
	Instance.new("UICorner", label).CornerRadius = UDim.new(0, 10)
	local pad = Instance.new("UIPadding", label)
	pad.PaddingTop    = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.PaddingLeft   = UDim.new(0, 10)
	pad.PaddingRight  = UDim.new(0, 10)
	Instance.new("UISizeConstraint", label).MaxSize = Vector2.new(290, math.huge)
	label.Parent = gui

	-- trim to MAX_BUBBLES
	local bubbles = {}
	for _, c in gui:GetChildren() do
		if c.Name == "Bubble" then table.insert(bubbles, c) end
	end
	table.sort(bubbles, function(a, b) return a.LayoutOrder < b.LayoutOrder end)
	for i = 1, #bubbles - MAX_BUBBLES do bubbles[i]:Destroy() end

	task.delay(BUBBLE_LIFETIME, function()
		if label.Parent then label:Destroy() end
		if gui.Parent and not gui:FindFirstChild("Bubble") then gui:Destroy() end
	end)
end

local function yeet(nosyguy, adornee, str)
	if nosyguy.Parent ~= Players or str == "" then return end
	if link and base then
		link:FireClient(nosyguy, "post", { Adornee = adornee, Text = str })
		return
	end
	-- guppyco not installed: build BillboardGui directly in PlayerGui (server-side)
	local head = adornee and adornee:IsA("BasePart") and adornee
		or (adornee and adornee:FindFirstChild("Head"))
	if head and head:IsA("BasePart") then
		makeBubble(nosyguy, head, str)
	end
end

local function deliver(nosyguy, ctx)
	if not reach(ctx.loudguy, nosyguy) then
		log("not sent to " .. nosyguy.Name .. ", their chat settings block it")
		return
	end
	local msg = prep(ctx.str, ctx)
	local ok, final = pcall(shape, nosyguy, ctx, msg)
	if not ok then final = msg end
	if not final then return end
	yeet(nosyguy, ctx.actor:FindFirstChild("Head") or ctx.actor, final)
end

local function pair(ctx)
	local captured = ctx.str:match("{(.-)}")
	local handler = ServerScriptService:FindFirstChild("MHandler")
	local pd = handler and handler:FindFirstChild("PD")
	if not captured or not names or not pd or pd.Value ~= true then return end
	local name = names.Clean(ctx.loudguy, captured)
	if not name then return end
	local count = 0
	for _, other in near(ctx.origin, math.min(opts.near, ctx.range)) do
		if other ~= ctx.loudguy and reach(ctx.loudguy, other) and names.Introduce(ctx.loudguy, other, name) then
			count += 1
		end
	end
	if count > 0 then
		notice(ctx.loudguy, "You introduced yourself as " .. name .. ".")
	end
end

local function post(ctx)
	local loudguy = ctx.loudguy
	local plain = ctx.str
	if plain:find("{.-}") then plain = plain:gsub("[{}]", "") end
	pcall(function()
		require(ServerScriptService.ServerModules.MindLink).Chat(loudguy, plain)
	end)
	local logs = ServerStorage:FindFirstChild("MessageLogs")
	if logs then
		local entry = Instance.new("StringValue")
		entry.Name = loudguy.Name .. " - Chat"
		entry:SetAttribute("Type", ctx.kind)
		local body = markup(escape(plain))
		if ctx.kind == "Whisper" then
			entry.Value = ctx.stamp .. " | (Whisper) " .. loudguy.Name .. ": " .. body
		elseif ctx.kind == "Thought" then
			entry.Value = ctx.stamp .. " | (Thought) " .. loudguy.Name .. ": " .. body
		else
			entry.Value = ctx.stamp .. " | " .. loudguy.Name .. ": " .. body
		end
		entry.Parent = logs
	end
	if ctx.kind == "Thought" then return end
	if ctx.origin then
		local ok, err = pcall(pair, ctx)
		if not ok then log("introduction failed: " .. tostring(err)) end
	end
	local cam = workspace:FindFirstChild("TGACamera")
	local ce = fx()
	if not cam or not ce then return end
	if cam:GetAttribute("Global") == nil and not ctx.actor:FindFirstChild("TGA") then return end
	local focus = cam:FindFirstChild("Target")
	if not focus then
		focus = Instance.new("ObjectValue")
		focus.Name = "Target"
		focus.Parent = cam
	end
	focus.Value = ctx.actor
	local shown = prep(ctx.str, ctx)
	for _, other in Players:GetPlayers() do
		task.spawn(function()
			if reach(loudguy, other) then
				ce:FireClient(other, "Message", { Message = shown, Caller = loudguy, StyleType = "CharacterMessage" })
			end
		end)
	end
end

local function process(loudguy, str)
	local kind = "Normal"
	local low = str:lower()
	if low:sub(1, 3) == "/w " then
		kind = "Whisper"
		str = trim(str:sub(4))
	elseif low:sub(1, 3) == "/t " then
		kind = "Thought"
		str = trim(str:sub(4))
	end
	if str == "" or not utf8.len(str) then return end
	str = cut(str, opts.maxlen)
	local actor = owner(loudguy)
	if not actor then return end
	local root = actor:FindFirstChild("HumanoidRootPart")
	local own = loudguy.Character
	local active = kind ~= "Thought"
	local loudguydata = actor:FindFirstChild("PlayerData")
	local ctx = {
		loudguy = loudguy,
		mode = loudguydata and loudguydata:GetAttribute("CurrentLanguage") or "Default",
		kind = kind,
		str = str,
		actor = actor,
		origin = root and root.Position,
		range = kind == "Whisper" and opts.short or opts.range,
		stamp = stamp(),
		flagged = active and flagged(loudguy),
		down = active and own ~= nil and own:GetAttribute("Downed") == true,
		merry = active and (tonumber(loudguy:GetAttribute("Merriment")) or 0) or 0,
	}
	local ce = fx()
	if ctx.flagged and ce then
		ce:FireAllClients("GarbleStatic", { Character = actor })
	end
	local targets = { loudguy }
	if active and ctx.origin then
		for _, other in near(ctx.origin, ctx.range) do
			if other ~= loudguy then
				table.insert(targets, other)
			end
		end
	end
	log(loudguy.Name .. " " .. kind .. " to " .. #targets .. ": " .. str)
	for _, nosyguy in targets do
		task.spawn(deliver, nosyguy, ctx)
	end
	if active then task.spawn(effects, ctx) end
	task.spawn(post, ctx)
end

local function clearemote(char)
	for _, name in { "emote", "Emote", "CanUnanchor" } do
		local value = char:FindFirstChild(name)
		if value then value:Destroy() end
	end
end

local function emote(plr, msg)
	local char = plr.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local anim = hum and hum:FindFirstChildOfClass("Animator")
	if not anim then return end
	local emotes = dig(ReplicatedStorage, "Animations.Emotes")
	local words = string.split(msg, " ")
	local animation = emotes and emotes:FindFirstChild(string.lower(words[2] or ""))
	local alivedata = workspace:FindFirstChild("AliveData")
	local data = alivedata and alivedata:FindFirstChild(plr.Name)
	local status = data and data:FindFirstChild("Status")
	if animation and not char:GetAttribute("CuffBound") then
		local track = anim:LoadAnimation(animation)
		track:Play()
		track.Priority = Enum.AnimationPriority.Action3
		track.Name = "emote"
		if animation:GetAttribute("TrueStun") == true and status then
			local stun = Instance.new("StringValue")
			stun.Name = "Stun"
			stun.Parent = status
			local root = char:FindFirstChild("HumanoidRootPart")
			local first = root and root.Position
			local moving
			moving = RunService.Heartbeat:Connect(function()
				local cur = plr.Character
				local curroot = cur and cur:FindFirstChild("HumanoidRootPart")
				if not curroot or not stun.Parent or not first then
					moving:Disconnect()
					return
				end
				if (curroot.Position - first).Magnitude > 0.5 then
					moving:Disconnect()
					local curhum = cur:FindFirstChildOfClass("Humanoid")
					if curhum then
						for _, playing in curhum:GetPlayingAnimationTracks() do
							if playing.Name:find("emote") then playing:Stop() end
						end
					end
					stun:Destroy()
					clearemote(cur)
					curroot.Anchored = false
				end
			end)
			track.Ended:Once(function()
				moving:Disconnect()
				if stun.Parent then stun:Destroy() end
			end)
		elseif animation:GetAttribute("CantAttack") == true then
			local lock = Instance.new("StringValue")
			lock.Name = "CantAttack"
			lock.Parent = char
			if animation:GetAttribute("OneUse") then
				task.spawn(function()
					track.Ended:Wait()
					lock:Destroy()
					clearemote(char)
				end)
			end
		end
		if not char:FindFirstChild("emote") then
			local tag = Instance.new("StringValue")
			tag.Name = "emote"
			tag.Parent = char
		end
	end
	if msg:find("/e un") then
		local stopped = false
		for _, playing in hum:GetPlayingAnimationTracks() do
			if playing.Name:find("emote") then
				stopped = true
				playing:Stop()
			end
		end
		if stopped then
			if status then
				for _, value in status:GetChildren() do
					if value.Name == "Stun" then value:Destroy() end
				end
			end
			for _, name in { "Stun", "CantAttack" } do
				local value = char:FindFirstChild(name)
				if value then value:Destroy() end
			end
			clearemote(char)
			local root = char:FindFirstChild("HumanoidRootPart")
			if root then root.Anchored = false end
		end
	end
end

local function resolve(loudguy, word)
	word = (word or ""):lower()
	if word == "" or word == "me" or word == "self" then return { loudguy } end
	if word == "all" then return Players:GetPlayers() end
	if word == "others" then
		local list = {}
		for _, other in Players:GetPlayers() do
			if other ~= loudguy then table.insert(list, other) end
		end
		return list
	end
	local radius = word:match("^nearby#(%d+)$") or (word == "nearby" and "50")
	if radius then
		local root = loudguy.Character and loudguy.Character:FindFirstChild("HumanoidRootPart")
		return root and near(root.Position, tonumber(radius)) or {}
	end
	for _, other in Players:GetPlayers() do
		if other.Name:lower() == word or other.DisplayName:lower() == word then
			return { other }
		end
	end
	local list = {}
	for _, other in Players:GetPlayers() do
		if other.Name:lower():sub(1, #word) == word or other.DisplayName:lower():sub(1, #word) == word then
			table.insert(list, other)
		end
	end
	return list
end

local colors = {
	PSY = Color3.fromRGB(117, 86, 207),
	FYS = Color3.fromRGB(203, 71, 106),
	MOT = Color3.fromRGB(227, 183, 52),
	INT = Color3.fromRGB(92, 193, 215),
}

local jingles = {
	PSY = "rbxassetid://112138253041605",
	FYS = "rbxassetid://92176160113591",
	MOT = "rbxassetid://136681960041876",
	INT = "rbxassetid://139331195716884",
}

local function hex(color)
	return string.format("#%02X%02X%02X",
		math.floor(color.R * 255),
		math.floor(color.G * 255),
		math.floor(color.B * 255))
end

local idealities = {
	Clarity  = { Color = "rgb(117,86,207)",  Jingle = "rbxassetid://112138253041605", Voices = { "Empathy", "Volition", "Authority", "Drama" } },
	Acuity   = { Color = "rgb(92,193,215)",  Jingle = "rbxassetid://139331195716884", Voices = { "Logic", "Encyclopedia", "Conceptualization", "Suggestion" } },
	Cunning  = { Color = "rgb(227,183,52)",  Jingle = "rbxassetid://136681960041876", Voices = { "Perception", "Savoir Faire", "Reaction Speed", "Composure" } },
	Tenacity = { Color = "rgb(203,71,106)",  Jingle = "rbxassetid://92176160113591",  Voices = { "Physical Instrument", "Pain Threshold", "Shivers", "Half Light" } },
}

local voices = {}
for ideality, data in idealities do
	voices[string.lower(ideality)] = { Name = ideality, Ideality = ideality, Data = data }
	for _, voice in data.Voices do
		voices[string.lower((voice:gsub(" ", "")))] = { Name = voice, Ideality = ideality, Data = data }
	end
end

local function runcmd(loudguy, name, args)
	local ce = fx()
	if not ce then return end
	local words = string.split(args, " ")
	local style = cmds[name]
	if type(style) == "string" then
		if args == "" then return end
		ce:FireAllClients("Message", { Message = args, Caller = loudguy, StyleType = style })
	elseif name == "yell" then
		if args == "" then return end
		local msg = args
		local char = loudguy.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		local dataobj = char and char:FindFirstChild("PlayerData")
		local data = dataobj and dataobj.Value
		if not root or not data then return end
		local who = (data:FindFirstChild("CharacterName") and data.CharacterName.Value ~= "" and data.CharacterName.Value) or "???"
		local side = data:FindFirstChild("Allegiance") and data.Allegiance.Value or ""
		local down = char:GetAttribute("Downed") == true
		if down and downed and type(downed.Apply) == "function" then
			local ok, res = pcall(downed.Apply, msg)
			if ok and type(res) == "string" then msg = res end
		end
		local far = down and 375 or 750
		for _, other in Players:GetPlayers() do
			local otherchar = other.Character
			local otherroot = otherchar and otherchar:FindFirstChild("HumanoidRootPart")
			local gap = otherroot and (otherroot.Position - root.Position).Magnitude
			if gap and gap <= far and reach(loudguy, other) then
				local otherobj = otherchar:FindFirstChild("PlayerData")
				local otherdata = otherobj and otherobj.Value
				local otherside = otherdata and otherdata:FindFirstChild("Allegiance") and otherdata.Allegiance.Value or ""
				local friend = side ~= "" and side == otherside
				local tier = gap <= far / 3 and "Close" or (gap <= far * 2 / 3 and "Nearby" or "Far")
				local label
				if friend then
					if tier == "Close" then label = "[ " .. who .. " ]"
					elseif tier == "Nearby" then label = "From somewhere nearby, " .. who .. " yells:"
					else label = "From far away, " .. who .. " yells:"
					end
				elseif tier == "Close" then
					label = "Close to you; " .. who .. " yells:"
				elseif tier == "Nearby" then
					label = "From somewhere nearby, a yell:"
				else
					label = "From far away, a yell:"
				end
				ce:FireClient(other, "Yell", { Who = label, Message = msg, Tier = tier })
			end
		end
	elseif name == "notif" then
		local word = table.remove(words, 1)
		local msg = table.concat(words, " ")
		if not word or msg == "" then return end
		for _, plr in resolve(loudguy, word) do
			ce:FireClient(plr, "PMHolder", { Caller = plr, Message = msg })
		end
	elseif name == "snotif" then
		local word = words[1]
		local keyword = words[2] and words[2]:upper()
		local msg = table.concat(words, " ", 3)
		if not word or not colors[keyword or ""] or msg == "" then return end
		local now = os.time()
		for _, plr in resolve(loudguy, word) do
			local key = "LastSNotif_" .. keyword
			local jingle = (now - (plr:GetAttribute(key) or 0)) > 30
			if jingle then plr:SetAttribute(key, now) end
			ce:FireClient(plr, "SpecialNotif", { Caller = plr, Message = msg, Keyword = keyword, PlayJingle = jingle })
		end
	elseif name == "schat" then
		local word = table.remove(words, 1)
		local kind = table.remove(words, 1)
		local msg = table.concat(words, " ")
		if not word or not kind or msg == "" then return end
		local key = kind:upper()
		local rich = string.format('<font color="%s">%s</font>', hex(colors[key] or Color3.new(1, 1, 1)), markup(msg))
		for _, plr in resolve(loudguy, word) do
			local head = plr.Character and plr.Character:FindFirstChild("Head")
			if head then
				if jingles[key] then
					local sound = Instance.new("Sound")
					sound.SoundId = jingles[key]
					sound.Volume = 1
					sound.Parent = head
					sound:Play()
					Debris:AddItem(sound, 5)
				end
				for _, nosyguy in Players:GetPlayers() do
					yeet(nosyguy, head, rich)
				end
			end
		end
	elseif name == "help" then
		local helplogs = ServerStorage:FindFirstChild("HelpLogs")
		if not helplogs then return end
		local entry = Instance.new("StringValue")
		entry:SetAttribute("Caller", loudguy.Name)
		entry.Value = args ~= "" and args or "... (The help request was left blank.)"
		entry.Parent = helplogs
	elseif name == "specialsm" then
		local function reply(str)
			ce:FireClient(loudguy, "StatsMessage", { Message = str, StyleType = "Makoto", Time = 5 })
		end
		local list = resolve(loudguy, table.remove(words, 1))
		if #list == 0 then
			reply("No players found. Usage: specialsm player voice message")
			return
		end
		local voice = words[2] and voices[string.lower(words[1] .. words[2])]
		local used = 2
		if not voice then
			voice = words[1] and voices[string.lower(words[1])]
			used = 1
		end
		if not voice then
			reply("Unknown voice. Use an Ideality or one of its voices, e.g. specialsm player shivers message")
			return
		end
		local msg = table.concat(words, " ", used + 1)
		if msg == "" then
			reply("No message. Usage: specialsm player voice message")
			return
		end
		local now = os.time()
		local key = "LastSpecialSM_" .. voice.Ideality
		for _, plr in list do
			local jingle = nil
			if now - (plr:GetAttribute(key) or 0) > 30 then
				plr:SetAttribute(key, now)
				jingle = voice.Data.Jingle
			end
			ce:FireClient(plr, "Message", {
				Message = '<font color="' .. voice.Data.Color .. '"><b>' .. string.upper(voice.Name) .. "</b></font> — " .. msg,
				Caller = loudguy,
				StyleType = "",
				Sound = jingle,
			})
		end
	end
	local logs = ServerStorage:FindFirstChild("CommandLogs")
	if logs then
		local entry = Instance.new("StringValue")
		entry.Name = loudguy.Name
		entry.Value = stamp() .. " | " .. loudguy.Name .. " - " .. name .. " " .. args
		entry.Parent = logs
	end
end

local function forward(plr, msg)
	local moderation = ServerScriptService:FindFirstChild("Moderation")
	local hook = moderation and moderation:FindFirstChild("playerChatted")
	if not hook then
		warn("link: command dropped (no Moderation.playerChatted in test place)")
		return false
	end
	local ok, res = pcall(hook.Invoke, hook, plr, msg)
	if not ok then
		warn("link: command failed: " .. tostring(res))
		return false
	end
	return res
end

local function route(plr, msg)
	if type(msg) ~= "string" then return false end
	local str = msg
	if str:sub(1, 1) == ";" then str = str:sub(2) end
	local name, args = str:match("^(%w+)%s+(.+)$")
	name = (name or str:match("^(%w+)") or ""):lower()
	if cmds[name] ~= nil and rank(plr) >= (need[name] or opts.rank) then
		task.spawn(runcmd, plr, name, args or "")
		return true
	end
	return forward(plr, str)
end
mod.Route = route

local function submit(plr, str)
	if not on or type(str) ~= "string" then return end
	str = trim(str)
	if str == "" or not allow(plr) then return end
	if str:sub(1, 1) == ";" then
		task.spawn(route, plr, cut(str, opts.cmdlen))
	elseif str:lower():match("^/e%s+%S") then
		task.spawn(emote, plr, str)
	else
		task.spawn(process, plr, str)
	end
end
mod.Submit = submit

local function silence(gui)
	if not gui:IsA("ScreenGui") or gui:GetAttribute("linkoff") then return end
	gui:SetAttribute("linkoff", true)
	gui:SetAttribute("linkwasenabled", gui.Enabled)
	gui.Enabled = false
	for _, item in gui:GetDescendants() do
		if item:IsA("LocalScript") then
			item:SetAttribute("linkwasenabled", item.Enabled)
			item.Enabled = false
		end
	end
end

local function unsilence(gui)
	if not gui:GetAttribute("linkoff") then return end
	for _, item in gui:GetDescendants() do
		if item:IsA("LocalScript") and item:GetAttribute("linkwasenabled") ~= nil then
			item.Enabled = item:GetAttribute("linkwasenabled")
			item:SetAttribute("linkwasenabled", nil)
		end
	end
	gui.Enabled = gui:GetAttribute("linkwasenabled") ~= false
	gui:SetAttribute("linkwasenabled", nil)
	gui:SetAttribute("linkoff", nil)
end

local function give(plr, pgui)
	if not base then
		warn("link: Template 'guppyco' not found — place it in ServerStorage or as a child of this script")
		return
	end
	local old = pgui:FindFirstChild(opts.guiname)
	if old then old:Destroy() end
	local src = StarterGui:FindFirstChild("ExperienceChat") or pgui:FindFirstChild("ExperienceChat")
	local gui
	if src and src:IsA("ScreenGui") then
		gui = src:Clone()
		for _, child in gui:GetChildren() do
			if child:IsA("LocalScript") then child:Destroy() end
		end
		for _, item in gui:GetDescendants() do
			if item:IsA("LocalScript") then
				local was = item:GetAttribute("linkwasenabled")
				item.Enabled = was ~= false
				item:SetAttribute("linkwasenabled", nil)
			end
		end
		gui:SetAttribute("linkoff", nil)
		gui:SetAttribute("linkwasenabled", nil)
	else
		gui = Instance.new("ScreenGui")
	end
	gui.Name = opts.guiname
	gui.ResetOnSpawn = false
	gui.Enabled = true
	local client = base:Clone()
	client.Name = "DenDenMushi"
	client.Enabled = true
	client.Parent = gui
	gui.Parent = pgui
end

local function attach(plr)
	local pgui = plr:WaitForChild("PlayerGui", 15)
	if not pgui or not on then return end
	give(plr, pgui)
	for _, child in pgui:GetChildren() do
		if child.Name == "ExperienceChat" then silence(child) end
	end
	if watch[plr] then watch[plr]:Disconnect() end
	watch[plr] = pgui.ChildAdded:Connect(function(child)
		if child.Name == "ExperienceChat" then silence(child) end
	end)
end

local function forwarder(plr, msg)
	forward(plr, msg)
end

-- Returns the game's ChatModule table if this is an e2en MainModule game
local function findE2EnChatModule()
	local mm = ServerScriptService:FindFirstChild("MainModule")
	if not mm then return nil end
	local sys = mm:FindFirstChild("Systems")
	if not sys then return nil end
	local chat = sys:FindFirstChild("Chat")
	if not chat then return nil end
	local chatModuleScript = chat:FindFirstChild("ChatModule")
	if not chatModuleScript then return nil end
	local ok, result = pcall(require, chatModuleScript)
	return ok and result or nil
end

function mod.Start()
	if on then return false, "already on" end
	on = true

	-- Auto-create all infrastructure a test place won't have pre-built
	local function ensureFolder(parent, name)
		local f = parent:FindFirstChild(name)
		if not f then
			f = Instance.new("Folder")
			f.Name = name
			f.Parent = parent
			log("auto-created Folder: " .. name)
		end
		return f
	end
	local function ensureRemoteEvent(parent, name)
		local r = parent:FindFirstChild(name)
		if not r or not r:IsA("RemoteEvent") then
			r = Instance.new("RemoteEvent")
			r.Name = name
			r.Parent = parent
			log("auto-created RemoteEvent: " .. name)
		end
		return r
	end

	local folder = remotes() or ensureFolder(ReplicatedStorage, "Remotes")
	ensureRemoteEvent(folder, "ClientEffects")
	ensureFolder(ServerStorage, "MessageLogs")
	ensureFolder(ServerStorage, "CommandLogs")
	ensureFolder(ServerStorage, "HelpLogs")

	-- Register TextChatCommands so players can send through the game's native chat bar
	-- without needing the guppyco DenDenMushi client GUI installed.
	-- Usage: /link hello   /linkw psst   /linkt *thinks*   /linkcmd yell hello world
	for _, def in {
		{ alias = "/link",    prefix = ""    },
		{ alias = "/linkw",   prefix = "/w " },
		{ alias = "/linkt",   prefix = "/t " },
	} do
		local existing = svc:FindFirstChild("Link_" .. def.alias:sub(2))
		if existing then existing:Destroy() end
		local cmd = Instance.new("TextChatCommand")
		cmd.Name = "Link_" .. def.alias:sub(2)
		cmd.PrimaryAlias = def.alias
		cmd.AutocompleteVisible = false
		local capturedPrefix = def.prefix
		cmd.Triggered:Connect(function(source, text)
			local plr = Players:GetPlayerByUserId(source.UserId)
			local body = text:match("^%S+%s+(.*%S)")
			if not plr or not body then return end
			submit(plr, capturedPrefix .. body)
		end)
		cmd.Parent = svc
		table.insert(textCmds, cmd)
		log("registered " .. def.alias)
	end
	-- /linkcmd for semicolon commands without guppyco
	do
		local existing = svc:FindFirstChild("Link_linkcmd")
		if existing then existing:Destroy() end
		local cmd = Instance.new("TextChatCommand")
		cmd.Name = "Link_linkcmd"
		cmd.PrimaryAlias = "/linkcmd"
		cmd.AutocompleteVisible = false
		cmd.Triggered:Connect(function(source, text)
			local plr = Players:GetPlayerByUserId(source.UserId)
			local body = text:match("^%S+%s+(.*%S)")
			if not plr or not body then return end
			task.spawn(route, plr, body)
		end)
		cmd.Parent = svc
		table.insert(textCmds, cmd)
		log("registered /linkcmd")
	end

	-- Route ALL regular chat through link.lua's full pipeline.
	-- OnMessageDelivered fires once per message (for the sender) after the game's
	-- proximity system approves it. submit() handles bubbles, effects, logging, and
	-- language encoding — no /link prefix needed.
	local E2EnChatModule = findE2EnChatModule()
	if E2EnChatModule and type(E2EnChatModule.OnMessageDelivered) == "function" then
		-- Suppress Roblox auto-bubbles so only link.lua's BillboardGui ones appear
		local bubbleCfg = svc:FindFirstChildOfClass("BubbleChatConfiguration")
		if bubbleCfg and bubbleCfg.Enabled then
			bubbleCfg.Enabled = false
			log("disabled BubbleChatConfiguration")
		end
		E2EnChatModule.OnMessageDelivered(function(message, sender)
			if not on then return end
			local body = message.Text
			body = body:gsub("<[^>]+>", ""):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&")
			body = body:match("^%s*(.-)%s*$") or body
			if body == "" then return end
			local kind = message.Metadata or ""
			local prefix = kind == "Whisper" and "/w " or kind == "InnerThought" and "/t " or ""
			submit(sender, prefix .. body)
		end)
		log("hooked e2en ChatModule.OnMessageDelivered — all chat routes through link")
	end

	uncensor(true)
	link = folder:FindFirstChild(opts.linkname)
	if not link then
		link = Instance.new("RemoteEvent")
		link.Name = opts.linkname
		link.Parent = folder
	end
	table.insert(conns, link.OnServerEvent:Connect(function(plr, kind, str)
		if kind == "push" then submit(plr, str) end
	end))
	local requests = ReplicatedStorage:FindFirstChild("Requests")
	cmdlink = requests and requests:FindFirstChild("Command")
	if cmdlink and cmdlink:IsA("RemoteFunction") then
		cmdlink.OnServerInvoke = function(plr, msg)
			route(plr, msg)
		end
	else
		warn("link: Requests.Command RemoteFunction not found (commands via that remote won't work)")
	end
	table.insert(conns, Players.PlayerAdded:Connect(function(plr)
		task.spawn(attach, plr)
	end))
	table.insert(conns, Players.PlayerRemoving:Connect(function(plr)
		rates[plr] = nil
		if watch[plr] then
			watch[plr]:Disconnect()
			watch[plr] = nil
		end
	end))
	for _, plr in Players:GetPlayers() do
		task.spawn(attach, plr)
	end
	print("link: Enabled!")
	return true
end

function mod.Stop()
	if not on then return false, "already off" end
	on = false
	uncensor(false)
	for _, conn in conns do conn:Disconnect() end
	table.clear(conns)
	for _, conn in watch do conn:Disconnect() end
	table.clear(watch)
	for _, cmd in textCmds do
		if cmd.Parent then cmd:Destroy() end
	end
	table.clear(textCmds)
	if cmdlink and cmdlink.Parent then
		cmdlink.OnServerInvoke = forwarder
	end
	if link then link:FireAllClients("stop") end
	for _, plr in Players:GetPlayers() do
		local pgui = plr:FindFirstChildOfClass("PlayerGui")
		if pgui then
			for _, child in pgui:GetChildren() do
				if child.Name == "ExperienceChat" then unsilence(child) end
			end
			local ours = pgui:FindFirstChild(opts.guiname)
			if ours then
				task.delay(1, function()
					if ours.Parent then ours:Destroy() end
				end)
			end
		end
	end
	local bubbleCfg = svc:FindFirstChildOfClass("BubbleChatConfiguration")
	if bubbleCfg then bubbleCfg.Enabled = true end
	local old = link
	link = nil
	task.delay(3, function()
		if old and old.Parent and not on then old:Destroy() end
	end)
	print("link: Disabled")
	return true
end

mod.Start()

return mod
