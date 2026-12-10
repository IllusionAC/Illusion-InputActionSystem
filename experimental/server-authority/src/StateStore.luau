--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local SATypes = require("./SATypes")

--[[
Rollback-safe predicted Instance Attribute storage for Server Authority input state.

Under Roblox Server Authority (`Workspace.AuthorityMode = Server`), **only instances
under `Workspace`** can enter `Enum.PredictionStatus.Predicted`, and
`RunService:SetPredictionMode()` must be called **outside** `BindToSimulation()`.

`StateStore` manages a per-player, per-action `Configuration` carrier under
`Workspace.__IIAS_State.<User.Id>/<Context>__<Action>`:
- Server creates each `Configuration` carrier inside [IIASServerAuthority.SetupServer].
- Client automatically calls `RunService:SetPredictionMode(carrier, Enum.PredictionMode.On)`
  outside simulation as carriers replicate, guaranteeing `Enum.PredictionStatus.Predicted`.
- Each carrier holds at most **8 compact boolean/number attributes** (`_p`, `_a`,
  `_cd`, `_hd`, `_hc`, `_tc`, `_td`, `_bf`), staying far below Roblox's 64-attribute
  limit and avoiding string attributes entirely.
]]
local StateStore = {}

--[[ Default root folder name under `Workspace` holding predicted per-player state carriers. ]]
StateStore.RootFolderName = "__IIAS_State"

local ATTR_PRESSED = "_p"
local ATTR_ACTIVE = "_a"
local ATTR_COOLDOWN_END = "_cd"
local ATTR_HOLD_ELAPSED = "_hd"
local ATTR_HOLD_COMMITTED = "_hc"
local ATTR_TAP_COUNT = "_tc"
local ATTR_TAP_DEADLINE = "_td"
local ATTR_BUFFER_DEADLINE = "_bf"

local predictedInstances: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local clientWatcherStarted = false

local function getPlayerKey(player: Player): string
	-- Use the scoped Player.User.Id datatype (never legacy Player.UserId)
	local ok, scopedId = pcall(function()
		return (player :: any).User.Id
	end)
	if ok and scopedId ~= nil then
		return tostring(scopedId)
	end
	return player.Name
end

--[[ Builds the deterministic `Configuration` carrier name for `(contextName, actionName)`. ]]
function StateStore.GetCarrierName(contextName: string, actionName: string): string
	return `{contextName}__{actionName}`
end

--[[
Requests `Enum.PredictionMode.On` on a Workspace-descendant `carrier` **outside** simulation.

Safe to call repeatedly; no-ops on the server or if already marked.
]]
function StateStore.MarkPredicted(carrier: Instance)
	if RunService:IsServer() then
		return
	end
	if predictedInstances[carrier] then
		return
	end
	if not carrier:IsDescendantOf(workspace) then
		return
	end
	predictedInstances[carrier] = true
	pcall(function()
		RunService:SetPredictionMode(carrier, Enum.PredictionMode.On)
	end)
end

--[[
Server-only: creates or retrieves the Workspace state root folder (`Workspace.__IIAS_State`)
and the player's child folder with one `Configuration` carrier per `InputAction` in `template`.
]]
function StateStore.CreatePlayerCarriers(player: Player, template: Folder, rootName: string?): Folder
	assert(RunService:IsServer(), "[StateStore] CreatePlayerCarriers must run on the Server")
	local folderName = rootName or StateStore.RootFolderName
	local existingRoot = workspace:FindFirstChild(folderName)
	local root: Folder
	if existingRoot and existingRoot:IsA("Folder") then
		root = existingRoot
	else
		local created = Instance.new("Folder")
		created.Name = folderName
		created.Parent = workspace
		root = created
	end

	local key = getPlayerKey(player)
	local existingPlayerFolder = root:FindFirstChild(key)
	local playerFolder: Folder
	if existingPlayerFolder and existingPlayerFolder:IsA("Folder") then
		playerFolder = existingPlayerFolder
	else
		local created = Instance.new("Folder")
		created.Name = key
		created.Parent = root
		playerFolder = created
	end

	for _, ctx in template:GetChildren() do
		if not ctx:IsA("InputContext") then
			continue
		end
		for _, act in ctx:GetChildren() do
			if not act:IsA("InputAction") then
				continue
			end
			local carrierName = StateStore.GetCarrierName(ctx.Name, act.Name)
			if not playerFolder:FindFirstChild(carrierName) then
				local cfg = Instance.new("Configuration")
				cfg.Name = carrierName
				cfg.Parent = playerFolder
			end
		end
	end

	return playerFolder
end

--[[ Server-only: destroys a leaving player's Workspace state carrier folder. ]]
function StateStore.DestroyPlayerCarriers(player: Player, rootName: string?)
	if not RunService:IsServer() then
		return
	end
	local root = workspace:FindFirstChild(rootName or StateStore.RootFolderName)
	if not root then
		return
	end
	local playerFolder = root:FindFirstChild(getPlayerKey(player))
	if playerFolder then
		playerFolder:Destroy()
	end
end

--[[
Client-only: watches `Workspace.__IIAS_State.<LocalPlayer.User.Id>` outside simulation and
calls `RunService:SetPredictionMode(carrier, Enum.PredictionMode.On)` on every carrier as
soon as it replicates.
]]
function StateStore.WatchClientCarriers(rootName: string?)
	if RunService:IsServer() or clientWatcherStarted then
		return
	end
	clientWatcherStarted = true

	local folderName = rootName or StateStore.RootFolderName
	local lp = Players.LocalPlayer
	if not lp then
		return
	end
	local myKey = getPlayerKey(lp)

	local function attachPlayerFolder(playerFolder: Instance)
		for _, child in playerFolder:GetChildren() do
			if child:IsA("Configuration") then
				StateStore.MarkPredicted(child)
			end
		end
		playerFolder.ChildAdded:Connect(function(child: Instance)
			if child:IsA("Configuration") then
				StateStore.MarkPredicted(child)
			end
		end)
	end

	local function attachRoot(root: Instance)
		local existing = root:FindFirstChild(myKey)
		if existing then
			attachPlayerFolder(existing)
		end
		root.ChildAdded:Connect(function(child: Instance)
			if child.Name == myKey then
				attachPlayerFolder(child)
			end
		end)
	end

	local existingRoot = workspace:FindFirstChild(folderName)
	if existingRoot then
		attachRoot(existingRoot)
	else
		local conn: RBXScriptConnection? = nil
		conn = workspace.ChildAdded:Connect(function(child: Instance)
			if child.Name == folderName then
				if conn then
					conn:Disconnect()
					conn = nil
				end
				attachRoot(child)
			end
		end)
	end
end

--[[
Resolves the predicted Workspace `Configuration` carrier for `(player, contextName, actionName)`.

Returns `nil` if [IIASServerAuthority.SetupServer] has not replicated the carrier yet.
]]
function StateStore.GetCarrier(player: Player, contextName: string, actionName: string, rootName: string?): Configuration?
	local root = workspace:FindFirstChild(rootName or StateStore.RootFolderName)
	if not root then
		return nil
	end
	local playerFolder = root:FindFirstChild(getPlayerKey(player))
	if not playerFolder then
		return nil
	end
	local carrier = playerFolder:FindFirstChild(StateStore.GetCarrierName(contextName, actionName))
	if carrier and carrier:IsA("Configuration") then
		return carrier
	end
	return nil
end

--[[ Reads the current [ActionSimState] from predicted attributes on `carrier`. ]]
function StateStore.Read(carrier: Instance, prefix: string?): SATypes.ActionSimState
	local p = prefix or ""
	local pressed = carrier:GetAttribute(p .. ATTR_PRESSED)
	local active = carrier:GetAttribute(p .. ATTR_ACTIVE)
	local cdEnd = carrier:GetAttribute(p .. ATTR_COOLDOWN_END)
	local holdElapsed = carrier:GetAttribute(p .. ATTR_HOLD_ELAPSED)
	local holdCommitted = carrier:GetAttribute(p .. ATTR_HOLD_COMMITTED)
	local tapCount = carrier:GetAttribute(p .. ATTR_TAP_COUNT)
	local tapDeadline = carrier:GetAttribute(p .. ATTR_TAP_DEADLINE)
	local bufDeadline = carrier:GetAttribute(p .. ATTR_BUFFER_DEADLINE)

	return {
		Pressed = pressed == true,
		Active = active == true,
		CooldownEnd = if type(cdEnd) == "number" then cdEnd else 0,
		HoldElapsed = if type(holdElapsed) == "number" then holdElapsed else 0,
		HoldCommitted = holdCommitted == true,
		TapCount = if type(tapCount) == "number" then tapCount else 0,
		TapDeadline = if type(tapDeadline) == "number" then tapDeadline else 0,
		BufferDeadline = if type(bufDeadline) == "number" then bufDeadline else 0,
	}
end

--[[
Writes only changed fields of `nextState` compared to `prevState` onto `carrier`'s attributes.

Must only be called inside a `RunService:BindToSimulation()` callback when operating on
predicted instances under Server Authority.
]]
function StateStore.WriteDiff(
	carrier: Instance,
	prefix: string?,
	prevState: SATypes.ActionSimState,
	nextState: SATypes.ActionSimState,
	initialized: boolean
)
	local p = prefix or ""

	if not initialized or prevState.Pressed ~= nextState.Pressed then
		carrier:SetAttribute(p .. ATTR_PRESSED, nextState.Pressed)
	end
	if not initialized or prevState.Active ~= nextState.Active then
		carrier:SetAttribute(p .. ATTR_ACTIVE, nextState.Active)
	end
	if not initialized or prevState.CooldownEnd ~= nextState.CooldownEnd then
		carrier:SetAttribute(p .. ATTR_COOLDOWN_END, nextState.CooldownEnd)
	end
	if not initialized or prevState.HoldElapsed ~= nextState.HoldElapsed then
		carrier:SetAttribute(p .. ATTR_HOLD_ELAPSED, nextState.HoldElapsed)
	end
	if not initialized or prevState.HoldCommitted ~= nextState.HoldCommitted then
		carrier:SetAttribute(p .. ATTR_HOLD_COMMITTED, nextState.HoldCommitted)
	end
	if not initialized or prevState.TapCount ~= nextState.TapCount then
		carrier:SetAttribute(p .. ATTR_TAP_COUNT, nextState.TapCount)
	end
	if not initialized or prevState.TapDeadline ~= nextState.TapDeadline then
		carrier:SetAttribute(p .. ATTR_TAP_DEADLINE, nextState.TapDeadline)
	end
	if not initialized or prevState.BufferDeadline ~= nextState.BufferDeadline then
		carrier:SetAttribute(p .. ATTR_BUFFER_DEADLINE, nextState.BufferDeadline)
	end
end

--[[
Captures a plain table copy of all IIAS attributes on `carrier` (for deterministic rollback tests).
]]
function StateStore.Snapshot(carrier: Instance, prefix: string?): SATypes.ActionSimState
	return StateStore.Read(carrier, prefix)
end

--[[
Restores a previously captured [ActionSimState] onto `carrier` (for deterministic rollback tests).
]]
function StateStore.Restore(carrier: Instance, state: SATypes.ActionSimState, prefix: string?)
	local p = prefix or ""
	carrier:SetAttribute(p .. ATTR_PRESSED, state.Pressed)
	carrier:SetAttribute(p .. ATTR_ACTIVE, state.Active)
	carrier:SetAttribute(p .. ATTR_COOLDOWN_END, state.CooldownEnd)
	carrier:SetAttribute(p .. ATTR_HOLD_ELAPSED, state.HoldElapsed)
	carrier:SetAttribute(p .. ATTR_HOLD_COMMITTED, state.HoldCommitted)
	carrier:SetAttribute(p .. ATTR_TAP_COUNT, state.TapCount)
	carrier:SetAttribute(p .. ATTR_TAP_DEADLINE, state.TapDeadline)
	carrier:SetAttribute(p .. ATTR_BUFFER_DEADLINE, state.BufferDeadline)
end

return StateStore
