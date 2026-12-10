--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ClientRebind = require("@self/ClientRebind")
local SimAction = require("@self/SimAction")
local StateStore = require("@self/StateStore")
local SATypes = require("@self/SATypes")

--- Re-export of [SATypes.SAInputValue].
export type SAInputValue = SATypes.SAInputValue
--- Re-export of [SATypes.SAKeyInput].
export type SAKeyInput = SATypes.SAKeyInput
--- Re-export of [SATypes.SimActionConfig].
export type SimActionConfig = SATypes.SimActionConfig
--- Re-export of [SATypes.SimActionFrame].
export type SimActionFrame<T = any> = SATypes.SimActionFrame<T>
--- Re-export of [SATypes.ActionSimState].
export type ActionSimState = SATypes.ActionSimState
--- Re-export of [SATypes.ServerSetupOptions].
export type ServerSetupOptions = SATypes.ServerSetupOptions
--- Re-export of [SATypes.RenderSnapshot].
export type RenderSnapshot = SATypes.RenderSnapshot
--- Re-export of [SATypes.ObserverCallbacks].
export type ObserverCallbacks = SATypes.ObserverCallbacks
--- Re-export of [SATypes.ForwardSpec].
export type ForwardSpec = SATypes.ForwardSpec
--- Re-export of [SATypes.SASerializedBinding].
export type SASerializedBinding = SATypes.SASerializedBinding
--- Re-export of [SATypes.SASerializedActionOverride].
export type SASerializedActionOverride = SATypes.SASerializedActionOverride
--- Re-export of [SATypes.SASerializedProfile].
export type SASerializedProfile = SATypes.SASerializedProfile

--[[
Experimental Server Authority edition of Illusion's InputActionSystem.

Built specifically for Roblox's Server Authority model (`Workspace.AuthorityMode = Server`):
- Server clones template `InputContext`s under each `Player` (assigning input ownership) and provisions predicted `Configuration` carriers under `Workspace.__IIAS_State` (since Roblox Server Authority only predicts instances inside `Workspace`).
- Client automatically marks its Workspace carriers with `RunService:SetPredictionMode(..., Enum.PredictionMode.On)` outside simulation so they enter `Enum.PredictionStatus.Predicted`.
- Shared simulation callbacks run inside `RunService:BindToSimulation(dt)` on both Server (all players) and Client (`LocalPlayer`) using synchronized `time()` + fixed `dt`.
- Client visuals/audio react safely outside simulation via [IIASServerAuthority.ObserveClient].
]]
local IIASServerAuthority = {}

--[[ Deterministic simulation-step action evaluator. ]]
IIASServerAuthority.SimAction = SimAction

--[[ Predicted Workspace `Configuration` attribute storage layer. ]]
IIASServerAuthority.StateStore = StateStore

--[[ Client-side keybind customization and DataStore serializer bridge. ]]
IIASServerAuthority.ClientRebind = ClientRebind

--[[ Public Server Authority type definitions. ]]
IIASServerAuthority.SATypes = SATypes

local serverSetupConn: RBXScriptConnection? = nil
local serverCleanupConn: RBXScriptConnection? = nil
local clonedByPlayer: { [Player]: { Instance } } = {}

local function resolveContainer(player: Player, containerName: string?): Instance?
	if containerName then
		return player:FindFirstChild(containerName)
	end
	return player:FindFirstChild("InputContexts") or player:FindFirstChild("Inputs") or player
end

local function resolveCarrier(player: Player, config: SATypes.SimActionConfig, act: InputAction): Instance?
	if config.GetStateCarrier then
		return config.GetStateCarrier(player, act)
	end
	return StateStore.GetCarrier(player, config.Context, config.Action)
end

--[[
Verifies that the active `Workspace` has the script-readable Server Authority
properties enabled (`Workspace.AuthorityMode == Enum.AuthorityMode.Server` and
`Workspace.StreamingEnabled == true`).

Note: `UseFixedSimulation`, `NextGenerationReplication`, `SignalBehavior`, and
`PlayerScriptsUseInputActionSystem` are Studio-only / RobloxScript-scoped flags
that Roblox automatically enables when `Workspace.AuthorityMode` is set to `Server`.

Returns `(allOk, issues)` listing any misconfigured properties.
]]
function IIASServerAuthority.ValidateEnvironment(): (boolean, { string })
	local issues: { string } = {}
	local ws: any = workspace

	local okAuth, authMode = pcall(function()
		return ws.AuthorityMode
	end)
	if not okAuth then
		table.insert(issues, "Workspace.AuthorityMode is unavailable in this Studio build")
	elseif authMode ~= Enum.AuthorityMode.Server then
		table.insert(issues, `Workspace.AuthorityMode must be Enum.AuthorityMode.Server (got {tostring(authMode)})`)
	end

	if not workspace.StreamingEnabled then
		table.insert(issues, "Workspace.StreamingEnabled must be true for Server Authority")
	end

	return #issues == 0, issues
end

--[[
Server-only setup that:
1. Clones template `InputContext`s into every joining `Player` so Roblox assigns input ownership.
2. Creates one predicted Workspace `Configuration` state carrier per `(Player, Context, Action)` under `Workspace.__IIAS_State`.

Returns a cleanup function that disconnects `PlayerAdded`/`PlayerRemoving` listeners.
]]
function IIASServerAuthority.SetupServer(options: SATypes.ServerSetupOptions?): () -> ()
	assert(RunService:IsServer(), "[IIASServerAuthority] SetupServer must be called on the Server")

	local opts: SATypes.ServerSetupOptions = options or {}
	local template = opts.Template or ReplicatedStorage:FindFirstChild("Inputs")
	assert(template and template:IsA("Folder"), "[IIASServerAuthority] Template Folder not found (pass options.Template or create ReplicatedStorage.Inputs)")

	local cloneChildren = if opts.CloneContextsIntoContainer == nil then true else opts.CloneContextsIntoContainer

	local function attachPlayer(player: Player)
		if clonedByPlayer[player] then
			return
		end

		StateStore.CreatePlayerCarriers(player, template)

		local targetContainer: Instance
		if opts.ContainerName then
			local existing = player:FindFirstChild(opts.ContainerName)
			if existing then
				targetContainer = existing
			else
				local folder = Instance.new("Folder")
				folder.Name = opts.ContainerName
				folder.Parent = player
				targetContainer = folder
			end
		else
			local builtin = player:FindFirstChild("InputContexts") or player:WaitForChild("InputContexts", 2)
			if builtin then
				targetContainer = builtin
			else
				local existingInputs = player:FindFirstChild("Inputs")
				if existingInputs then
					targetContainer = existingInputs
				else
					local folder = Instance.new("Folder")
					folder.Name = "Inputs"
					folder.Parent = player
					targetContainer = folder
				end
			end
		end

		local createdList: { Instance } = {}
		if cloneChildren then
			for _, child in template:GetChildren() do
				if child:IsA("InputContext") and not targetContainer:FindFirstChild(child.Name) then
					local clone = child:Clone()
					clone.Parent = targetContainer
					table.insert(createdList, clone)
				end
			end
		else
			local clone = template:Clone()
			clone.Parent = player
			table.insert(createdList, clone)
		end

		clonedByPlayer[player] = createdList
	end

	if serverSetupConn then
		serverSetupConn:Disconnect()
	end
	if serverCleanupConn then
		serverCleanupConn:Disconnect()
	end

	serverSetupConn = Players.PlayerAdded:Connect(attachPlayer)
	serverCleanupConn = Players.PlayerRemoving:Connect(function(player: Player)
		clonedByPlayer[player] = nil
		StateStore.DestroyPlayerCarriers(player)
	end)

	for _, player in Players:GetPlayers() do
		task.spawn(attachPlayer, player)
	end

	return function()
		if serverSetupConn then
			serverSetupConn:Disconnect()
			serverSetupConn = nil
		end
		if serverCleanupConn then
			serverCleanupConn:Disconnect()
			serverCleanupConn = nil
		end
	end
end

--[[ Resolves a player-owned [InputContext] by name. ]]
function IIASServerAuthority.GetPlayerContext(player: Player, contextName: string, containerName: string?): InputContext?
	local container = resolveContainer(player, containerName)
	if not container then
		return nil
	end
	local ctx = container:FindFirstChild(contextName)
	if ctx and ctx:IsA("InputContext") then
		return ctx
	end
	local alt = player:FindFirstChild("Inputs")
	if alt and alt ~= container then
		local altCtx = alt:FindFirstChild(contextName)
		if altCtx and altCtx:IsA("InputContext") then
			return altCtx
		end
	end
	return nil
end

--[[ Resolves a player-owned [InputAction] inside `contextName`. ]]
function IIASServerAuthority.GetPlayerAction(
	player: Player,
	contextName: string,
	actionName: string,
	containerName: string?
): InputAction?
	local ctx = IIASServerAuthority.GetPlayerContext(player, contextName, containerName)
	if not ctx then
		return nil
	end
	local act = ctx:FindFirstChild(actionName)
	if act and act:IsA("InputAction") then
		return act
	end
	return nil
end

--[[
Evaluates one simulation step directly for `inputAction` using [SimAction.Step].

Pass a Workspace-descendant predicted `carrier` (such as [StateStore.GetCarrier] or
`player.Character.HumanoidRootPart`) so attributes replicate and roll back properly.
]]
function IIASServerAuthority.StepAction(
	inputAction: InputAction,
	config: SATypes.SimActionConfig,
	dt: number,
	carrier: Instance,
	nowOverride: number?
): SATypes.SimActionFrame<any>
	return SimAction.Step(inputAction, config, dt, carrier, nowOverride)
end

--[[
Binds a single action's deterministic simulation handler to `RunService:BindToSimulation()`.

Runs authoritatively for every player on the Server and predictively for `Players.LocalPlayer`
on the Client. Automatically starts [StateStore.WatchClientCarriers] on the Client outside
simulation so Workspace state carriers enter `Enum.PredictionStatus.Predicted`.
]]
function IIASServerAuthority.BindSimulation(
	config: SATypes.SimActionConfig,
	callback: (player: Player, frame: SATypes.SimActionFrame<any>, dt: number) -> ()
): RBXScriptConnection
	local isServer = RunService:IsServer()
	if not isServer then
		StateStore.WatchClientCarriers()
	end

	return RunService:BindToSimulation(function(dt: number)
		if isServer then
			for _, player in Players:GetPlayers() do
				local act = IIASServerAuthority.GetPlayerAction(player, config.Context, config.Action, config.ContainerName)
				if not act then
					continue
				end
				local carrier = resolveCarrier(player, config, act)
				if not carrier then
					continue
				end
				local frame = SimAction.Step(act, config, dt, carrier)
				callback(player, frame, dt)
			end
		else
			local player = Players.LocalPlayer
			if not player then
				return
			end
			local act = IIASServerAuthority.GetPlayerAction(player, config.Context, config.Action, config.ContainerName)
			if not act then
				return
			end
			local carrier = resolveCarrier(player, config, act)
			if not carrier then
				return
			end
			local frame = SimAction.Step(act, config, dt, carrier)
			callback(player, frame, dt)
		end
	end)
end

--[[
Binds a unified multi-action simulation loop (e.g. a full character or vehicle controller)
to `RunService:BindToSimulation()`.

Evaluates every spec in `specs` for each simulated player and passes a keyed table
`frames[spec.Key or spec.Action]` into `callback(player, frames, dt)`.
]]
function IIASServerAuthority.BindLoop(
	specs: { SATypes.SimActionConfig },
	callback: (player: Player, frames: { [string]: SATypes.SimActionFrame<any> }, dt: number) -> ()
): RBXScriptConnection
	local isServer = RunService:IsServer()
	if not isServer then
		StateStore.WatchClientCarriers()
	end

	local function simulatePlayer(player: Player, dt: number)
		local frames: { [string]: SATypes.SimActionFrame<any> } = {}
		local anyResolved = false

		for _, spec in specs do
			local act = IIASServerAuthority.GetPlayerAction(player, spec.Context, spec.Action, spec.ContainerName)
			if not act then
				continue
			end
			local carrier = resolveCarrier(player, spec, act)
			if not carrier then
				continue
			end
			local key = spec.Key or spec.Action
			frames[key] = SimAction.Step(act, spec, dt, carrier)
			anyResolved = true
		end

		if anyResolved then
			callback(player, frames, dt)
		end
	end

	return RunService:BindToSimulation(function(dt: number)
		if isServer then
			for _, player in Players:GetPlayers() do
				simulatePlayer(player, dt)
			end
		else
			local player = Players.LocalPlayer
			if player then
				simulatePlayer(player, dt)
			end
		end
	end)
end

--[[
Client-only render observer that watches a predicted action's Workspace carrier attributes on
`RenderStepped`, keeping VFX, audio, and UI safely outside `BindToSimulation()`.

Returns a disconnect function.
]]
function IIASServerAuthority.ObserveClient(
	config: SATypes.SimActionConfig,
	callbacks: SATypes.ObserverCallbacks,
	targetPlayer: Player?
): () -> ()
	assert(RunService:IsClient(), "[IIASServerAuthority] ObserveClient must be called on the Client")
	StateStore.WatchClientCarriers()

	local prevActive: boolean? = nil
	local prevCooldown: boolean? = nil
	local prevProgress: number = -1

	local conn = RunService.RenderStepped:Connect(function()
		local player = targetPlayer or Players.LocalPlayer
		if not player then
			return
		end
		local act = IIASServerAuthority.GetPlayerAction(player, config.Context, config.Action, config.ContainerName)
		if not act then
			return
		end
		local carrier = resolveCarrier(player, config, act)
		if not carrier then
			return
		end

		local snap = SimAction.ReadRenderSnapshot(carrier, config)

		if callbacks.OnActiveChanged and prevActive ~= snap.Active then
			prevActive = snap.Active
			callbacks.OnActiveChanged(snap.Active, snap)
		end

		if callbacks.OnCooldownChanged and prevCooldown ~= snap.OnCooldown then
			prevCooldown = snap.OnCooldown
			callbacks.OnCooldownChanged(snap.OnCooldown, snap.CooldownRemaining)
		end

		if callbacks.OnHoldProgress and math.abs(snap.HoldProgress - prevProgress) > 1e-4 then
			prevProgress = snap.HoldProgress
			callbacks.OnHoldProgress(snap.HoldProgress)
		end

		if callbacks.OnSnapshot then
			callbacks.OnSnapshot(snap)
		end
	end)

	return function()
		conn:Disconnect()
	end
end

--[[
Optional helper implementing Roblox's "Predicting other player inputs" pattern.

Copies each specified `InputAction:GetState()` into a predicted attribute on the
Workspace target returned by `getTarget(player)` (such as a vehicle root or `HumanoidRootPart`)
so remote clients can extrapolate other players' controls smoothly.
]]
function IIASServerAuthority.BindInputForwarding(
	specs: { SATypes.ForwardSpec },
	getTarget: (player: Player) -> Instance?
): RBXScriptConnection
	local isServer = RunService:IsServer()

	local function writeForPlayer(player: Player)
		local target = getTarget(player)
		if not target then
			return
		end
		for _, spec in specs do
			local act = IIASServerAuthority.GetPlayerAction(player, spec.Context, spec.Action, spec.ContainerName)
			if act then
				local attrName = spec.AttributeName or spec.Action
				local val = act:GetState()
				if target:GetAttribute(attrName) ~= val then
					target:SetAttribute(attrName, val)
				end
			end
		end
	end

	return RunService:BindToSimulation(function(_dt: number)
		if isServer then
			for _, player in Players:GetPlayers() do
				writeForPlayer(player)
			end
		else
			local player = Players.LocalPlayer
			if player then
				writeForPlayer(player)
			end
		end
	end)
end

return IIASServerAuthority
