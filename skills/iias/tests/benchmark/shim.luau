--!nonstrict
--[[
Zero-dependency headless Roblox IAS + Server Authority simulator for Lune.
Loads unmodified IIAS (`./src`) and IIASServerAuthority (`./sa_src`) modules
with deterministic virtual time, native InputContext/InputAction/InputBinding
state routing, and Server Authority prediction validation.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")

local function createEnv(opts: { isServer: boolean? }?)
	local isServer = if opts and opts.isServer ~= nil then opts.isServer else false

	-- Virtual clock & deterministic task scheduler
	local simNow = 1.0
	local wallTime = 1700000000
	local delayedTimers: { { at: number, fn: () -> (), active: boolean, co: thread? } } = {}
	local deferredQueue: { () -> () } = {}
	local inSimulation = false

	local fakeTask = {}
	function fakeTask.spawn(fnOrThread: any, ...: any): thread
		if type(fnOrThread) == "thread" then
			local ok, err = coroutine.resume(fnOrThread, ...)
			if not ok then
				error(err)
			end
			return fnOrThread
		end
		local co = coroutine.create(fnOrThread)
		local ok, err = coroutine.resume(co, ...)
		if not ok then
			error(err)
		end
		return co
	end

	function fakeTask.defer(fn: (...any) -> (), ...: any)
		local args = table.pack(...)
		table.insert(deferredQueue, function()
			fn(table.unpack(args, 1, args.n))
		end)
	end

	function fakeTask.delay(seconds: number, fn: () -> ()): any
		local entry = {
			at = simNow + math.max(0, seconds),
			fn = fn,
			active = true,
			co = nil,
		}
		table.insert(delayedTimers, entry)
		return entry
	end

	function fakeTask.cancel(handle: any)
		if type(handle) == "table" and handle.active ~= nil then
			handle.active = false
		end
	end

	function fakeTask.wait(seconds: number?): number
		local dt = seconds or (1 / 60)
		simNow += dt
		return dt
	end

	local function drainDeferred()
		local guard = 0
		while #deferredQueue > 0 and guard < 200 do
			guard += 1
			local copy = deferredQueue
			deferredQueue = {}
			for _, fn in copy do
				fn()
			end
		end
	end

	-- Lightweight RBXScriptSignal clone
	local function makeSignal()
		local listeners: { { fn: (...any) -> (), connected: boolean } } = {}
		local sig = {}
		function sig:Connect(fn: (...any) -> ())
			local entry = { fn = fn, connected = true }
			table.insert(listeners, entry)
			return {
				Connected = true,
				Disconnect = function(selfConn)
					selfConn.Connected = false
					entry.connected = false
				end,
			}
		end
		function sig:Once(fn: (...any) -> ())
			local conn
			conn = self:Connect(function(...)
				conn:Disconnect()
				fn(...)
			end)
			return conn
		end
		function sig:Fire(...)
			local snapshot = table.clone(listeners)
			for _, entry in snapshot do
				if entry.connected then
					entry.fn(...)
				end
			end
		end
		return sig
	end

	-- Datatypes
	local Vector2MT = {}
	Vector2MT.__index = Vector2MT
	local Vector2 = {}
	function Vector2.new(x: number?, y: number?)
		local vx, vy = x or 0, y or 0
		return setmetatable({
			X = vx,
			Y = vy,
			Magnitude = math.sqrt(vx * vx + vy * vy),
			__type = "Vector2",
		}, Vector2MT)
	end
	Vector2.zero = Vector2.new(0, 0)
	function Vector2MT.__eq(a, b)
		return type(a) == "table" and type(b) == "table" and a.__type == "Vector2" and b.__type == "Vector2" and a.X == b.X and a.Y == b.Y
	end
	function Vector2MT.__add(a, b)
		return Vector2.new(a.X + b.X, a.Y + b.Y)
	end
	function Vector2MT.__mul(a, b)
		if type(b) == "number" then
			return Vector2.new(a.X * b, a.Y * b)
		elseif type(a) == "number" then
			return Vector2.new(a * b.X, a * b.Y)
		end
		return Vector2.new(a.X * b.X, a.Y * b.Y)
	end

	local Vector3MT = {}
	Vector3MT.__index = Vector3MT
	local Vector3 = {}
	function Vector3.new(x: number?, y: number?, z: number?)
		local vx, vy, vz = x or 0, y or 0, z or 0
		return setmetatable({
			X = vx,
			Y = vy,
			Z = vz,
			Magnitude = math.sqrt(vx * vx + vy * vy + vz * vz),
			__type = "Vector3",
		}, Vector3MT)
	end
	Vector3.zero = Vector3.new(0, 0, 0)
	function Vector3MT.__eq(a, b)
		return type(a) == "table" and type(b) == "table" and a.__type == "Vector3" and b.__type == "Vector3" and a.X == b.X and a.Y == b.Y and a.Z == b.Z
	end
	function Vector3MT.__add(a, b)
		return Vector3.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
	end
	function Vector3MT.__mul(a, b)
		if type(b) == "number" then
			return Vector3.new(a.X * b, a.Y * b, a.Z * b)
		elseif type(a) == "number" then
			return Vector3.new(a * b.X, a * b.Y, a * b.Z)
		end
		return Vector3.new(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
	end

	-- Enums
	local function makeEnum(enumName: string, names: { string }, aliases: { [string]: string }?, dynamic: boolean?)
		local enumObj: any = { Name = enumName, __type = "Enum" }
		local items: { [string]: any } = {}
		local nextVal = 0

		local function createItem(name: string, val: number)
			local item = setmetatable({
				Name = name,
				Value = val,
				EnumType = enumObj,
				__type = "EnumItem",
			}, {
				__tostring = function(self)
					return `Enum.{enumName}.{self.Name}`
				end,
			})
			items[name] = item
			return item
		end

		for _, n in names do
			createItem(n, nextVal)
			nextVal += 1
		end
		if aliases then
			for alias, target in aliases do
				items[alias] = items[target]
			end
		end

		function enumObj:FromName(name: string)
			if items[name] then
				return items[name]
			end
			return nil
		end
		function enumObj:GetEnumItems()
			local out = {}
			for _, it in items do
				table.insert(out, it)
			end
			return out
		end

		setmetatable(enumObj, {
			__index = function(_t, key)
				if items[key] then
					return items[key]
				end
				if dynamic and type(key) == "string" then
					-- Strict reject of invalid KeyCodes like MouseButton1
					if key == "MouseButton1" or key == "MouseButton2" or key == "MouseButton3" then
						error(`{key} is not a valid member of "Enum.{enumName}"`)
					end
					nextVal += 1
					return createItem(key, nextVal)
				end
				error(`{tostring(key)} is not a valid member of "Enum.{enumName}"`)
			end,
		})
		return enumObj
	end

	local keyCodeNames = {
		"None",
		"A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
		"N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z",
		"Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine",
		"Space", "Return", "Tab", "Escape", "Backspace", "Delete",
		"LeftShift", "RightShift", "LeftControl", "RightControl", "LeftAlt", "RightAlt", "LeftSuper", "RightSuper",
		"Up", "Down", "Left", "Right",
		"F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12", "Print",
		"MouseLeftButton", "MouseRightButton", "MouseMiddleButton", "MouseDelta", "MouseWheel", "MousePosition",
		"TrackpadPan", "TrackpadPinch", "TouchPosition", "TouchDelta", "TouchPinch",
		"ButtonA", "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2", "ButtonR2",
		"ButtonL3", "ButtonR3", "ButtonStart", "ButtonSelect",
		"Thumbstick1", "Thumbstick2", "DPadUp", "DPadDown", "DPadLeft", "DPadRight",
	}

	local Enum: any = {
		InputActionType = makeEnum("InputActionType", { "Bool", "Direction1D", "Direction2D", "Direction3D", "ViewportPosition" }),
		InputBindingType = makeEnum("InputBindingType", { "Automatic", "Scriptable" }),
		KeyCode = makeEnum("KeyCode", keyCodeNames, { Unknown = "None" }, false),
		UserInputType = makeEnum("UserInputType", { "Keyboard", "MouseButton1", "MouseButton2", "MouseButton3", "Gamepad1", "Touch", "None" }),
		PreferredInput = makeEnum("PreferredInput", { "KeyboardAndMouse", "Gamepad", "Touch" }),
		AuthorityMode = makeEnum("AuthorityMode", { "Automatic", "Server" }),
		PredictionMode = makeEnum("PredictionMode", { "Automatic", "On", "Off" }),
		PredictionStatus = makeEnum("PredictionStatus", { "Predicted", "Interpolated", "NotPredicted" }),
		ContentSourceType = makeEnum("ContentSourceType", { "None", "Uri" }),
	}

	local Content: any = {}
	Content.none = { SourceType = Enum.ContentSourceType.None, Uri = nil, __type = "Content" }
	function Content.fromUri(uri: string)
		if uri == "" then
			return Content.none
		end
		return { SourceType = Enum.ContentSourceType.Uri, Uri = uri, __type = "Content" }
	end

	local function fakeTypeof(v: any): string
		if type(v) == "table" then
			local t = rawget(v, "__type")
			if t then
				return t
			end
		end
		return type(v)
	end

	-- Instance system
	local INHERITANCE: { [string]: { string } } = {
		TextButton = { "TextButton", "GuiButton", "GuiObject", "Instance" },
		ImageButton = { "ImageButton", "GuiButton", "GuiObject", "Instance" },
		GuiButton = { "GuiButton", "GuiObject", "Instance" },
		InputActionLabel = { "InputActionLabel", "GuiObject", "Instance" },
		Part = { "Part", "BasePart", "PVInstance", "Instance" },
		Folder = { "Folder", "Instance" },
		Configuration = { "Configuration", "Instance" },
		Model = { "Model", "PVInstance", "Instance" },
		InputContext = { "InputContext", "Instance" },
		InputAction = { "InputAction", "Instance" },
		InputBinding = { "InputBinding", "Instance" },
		Player = { "Player", "Instance" },
		Workspace = { "Workspace", "Instance" },
		ReplicatedStorage = { "ReplicatedStorage", "Instance" },
		DataModel = { "DataModel", "Instance" },
	}

	local function zeroForType(actionType: any): any
		if actionType == Enum.InputActionType.Bool then
			return false
		elseif actionType == Enum.InputActionType.Direction1D then
			return 0
		elseif actionType == Enum.InputActionType.Direction2D or actionType == Enum.InputActionType.ViewportPosition then
			return Vector2.zero
		end
		return Vector3.zero
	end

	local createInstance: (className: string, parent: any?) -> any

	local function updateActionPreferredBinding(act: any)
		local best: any = nil
		for _, ch in rawget(act, "_children") do
			if ch.ClassName == "InputBinding" and ch.Type ~= Enum.InputBindingType.Scriptable then
				best = ch
				break
			end
		end
		local prev = rawget(act, "_props").PreferredBinding
		if prev ~= best then
			rawget(act, "_props").PreferredBinding = best
			local propSig = rawget(act, "_propSignals").PreferredBinding
			if propSig then
				propSig:Fire()
			end
		end
	end

	createInstance = function(className: string, parent: any?)
		local props: { [string]: any } = {
			Name = className,
			ClassName = className,
			Parent = nil,
		}
		if className == "InputContext" then
			props.Priority = 1000
			props.Sink = false
			props.Enabled = true
		elseif className == "InputAction" then
			props.Type = Enum.InputActionType.Bool
			props.Enabled = true
			props.DisplayName = ""
			props.PreferredBinding = nil
		elseif className == "InputBinding" then
			props.Type = Enum.InputBindingType.Automatic
			props.KeyCode = Enum.KeyCode.None
			props.PrimaryModifier = Enum.KeyCode.None
			props.SecondaryModifier = Enum.KeyCode.None
			props.Up = Enum.KeyCode.None
			props.Down = Enum.KeyCode.None
			props.Left = Enum.KeyCode.None
			props.Right = Enum.KeyCode.None
			props.Forward = Enum.KeyCode.None
			props.Backward = Enum.KeyCode.None
			props.UIButton = nil
			props.UIModifier = nil
			props.Scale = 1
			props.Vector2Scale = Vector2.new(1, 1)
			props.Vector3Scale = Vector3.new(1, 1, 1)
			props.ResponseCurve = 1
			props.PressedThreshold = 0.5
			props.ReleasedThreshold = 0.2
			props.ClampMagnitudeToOne = true
			props.PointerIndex = 0
			props.DisplayName = ""
			props.DisplayImage = Content.none
		elseif className == "InputActionLabel" then
			props.InputAction = nil
			props.ResolvedText = ""
			props.ResolvedImageContent = Content.none
		elseif className == "Workspace" then
			props.AuthorityMode = Enum.AuthorityMode.Server
			props.StreamingEnabled = true
		elseif className == "Part" then
			props.AssemblyMass = 10
		end

		local children: { any } = {}
		local attrs: { [string]: any } = {}
		local propSignals: { [string]: any } = {}
		local destroying = makeSignal()
		local childAdded = makeSignal()
		local actionState: any = if className == "InputAction" then false else nil
		local pressedSig = if className == "InputAction" then makeSignal() else nil
		local releasedSig = if className == "InputAction" then makeSignal() else nil
		local stateChangedSig = if className == "InputAction" then makeSignal() else nil

		local obj: any = {
			__type = "Instance",
			_props = props,
			_children = children,
			_attrs = attrs,
			_propSignals = propSignals,
			Destroying = destroying,
			ChildAdded = childAdded,
			Pressed = pressedSig,
			Released = releasedSig,
			StateChanged = stateChangedSig,
		}

		local methods: { [string]: any } = {}
		function methods:IsA(cls: string): boolean
			local chain = INHERITANCE[props.ClassName]
			if chain then
				return table.find(chain, cls) ~= nil
			end
			return props.ClassName == cls or cls == "Instance"
		end
		function methods:GetChildren()
			return table.clone(children)
		end
		function methods:FindFirstChild(name: string)
			for _, ch in children do
				if ch.Name == name then
					return ch
				end
			end
			return nil
		end
		function methods:WaitForChild(name: string, _timeout: number?)
			return self:FindFirstChild(name)
		end
		function methods:FindFirstChildOfClass(cls: string)
			for _, ch in children do
				if ch.ClassName == cls then
					return ch
				end
			end
			return nil
		end
		function methods:IsDescendantOf(ancestor: any): boolean
			local cur = props.Parent
			while cur ~= nil do
				if cur == ancestor then
					return true
				end
				cur = rawget(cur, "_props").Parent
			end
			return false
		end
		function methods:GetAttribute(name: string)
			return attrs[name]
		end
		function methods:SetAttribute(name: string, value: any)
			attrs[name] = value
		end
		function methods:GetAttributes()
			return table.clone(attrs)
		end
		function methods:GetPropertyChangedSignal(propName: string)
			if not propSignals[propName] then
				propSignals[propName] = makeSignal()
			end
			return propSignals[propName]
		end
		function methods:Clone()
			local copy = createInstance(props.ClassName)
			for k, v in props do
				if k ~= "Parent" and k ~= "ClassName" and k ~= "PreferredBinding" then
					rawget(copy, "_props")[k] = v
				end
			end
			for k, v in attrs do
				rawget(copy, "_attrs")[k] = v
			end
			for _, ch in children do
				local chCopy = ch:Clone()
				chCopy.Parent = copy
			end
			return copy
		end
		function methods:Destroy()
			destroying:Fire()
			for _, ch in table.clone(children) do
				ch:Destroy()
			end
			self.Parent = nil
		end

		if className == "InputAction" then
			function methods:GetState()
				return actionState
			end
			function methods:_applyState(nextVal: any)
				if not props.Enabled then
					return
				end
				local pCtx = props.Parent
				if pCtx and pCtx.ClassName == "InputContext" and not pCtx.Enabled then
					return
				end
				local prev = actionState
				actionState = nextVal
				if props.Type == Enum.InputActionType.Bool then
					if (not prev) and nextVal == true then
						pressedSig:Fire()
					elseif prev == true and (not nextVal) then
						releasedSig:Fire()
					end
				end
				if prev ~= nextVal then
					stateChangedSig:Fire(nextVal)
				end
			end
		elseif className == "InputBinding" then
			function methods:Fire(val: any)
				if inSimulation then
					error("Cannot call InputBinding:Fire() inside BindToSimulation")
				end
				if props.Type ~= Enum.InputBindingType.Scriptable then
					error("InputBinding:Fire() requires Type == Enum.InputBindingType.Scriptable")
				end
				local pAct = props.Parent
				if pAct and pAct.ClassName == "InputAction" then
					pAct:_applyState(val)
				end
			end
		end

		setmetatable(obj, {
			__index = function(_t, key)
				if methods[key] ~= nil then
					return methods[key]
				end
				return props[key]
			end,
			__newindex = function(selfInst, key, value)
				if key == "Parent" then
					local oldParent = props.Parent
					if oldParent == value then
						return
					end
					if oldParent then
						local oldKids = rawget(oldParent, "_children")
						local idx = table.find(oldKids, selfInst)
						if idx then
							table.remove(oldKids, idx)
						end
						if oldParent.ClassName == "InputAction" then
							updateActionPreferredBinding(oldParent)
						end
					end
					props.Parent = value
					if value then
						table.insert(rawget(value, "_children"), selfInst)
						rawget(value, "ChildAdded"):Fire(selfInst)
						if value.ClassName == "InputAction" then
							updateActionPreferredBinding(value)
						end
					end
					return
				end
				if key == "Type" and className == "InputAction" then
					props.Type = value
					actionState = zeroForType(value)
					return
				end
				if key == "InputAction" and className == "InputActionLabel" then
					props.InputAction = value
					if value and value.PreferredBinding then
						local b = value.PreferredBinding
						props.ResolvedText = if b.DisplayName ~= "" then b.DisplayName else b.KeyCode.Name
						props.ResolvedImageContent = b.DisplayImage
					else
						props.ResolvedText = ""
						props.ResolvedImageContent = Content.none
					end
					return
				end
				props[key] = value
				if propSignals[key] then
					propSignals[key]:Fire()
				end
				if className == "InputBinding" and props.Parent and props.Parent.ClassName == "InputAction" then
					updateActionPreferredBinding(props.Parent)
				end
			end,
		})

		if parent ~= nil then
			obj.Parent = parent
		end
		return obj
	end

	-- Core Services
	local gameRoot = createInstance("DataModel")
	local workspaceInst = createInstance("Workspace", gameRoot)
	workspaceInst.Name = "Workspace"
	local replicatedStorage = createInstance("ReplicatedStorage", gameRoot)
	replicatedStorage.Name = "ReplicatedStorage"

	local playerList: { any } = {}
	local playerAddedSig = makeSignal()
	local playerRemovingSig = makeSignal()
	local Players: any = {
		LocalPlayer = nil,
		PlayerAdded = playerAddedSig,
		PlayerRemoving = playerRemovingSig,
		GetPlayers = function(_self)
			return table.clone(playerList)
		end,
	}

	local function addPlayer(name: string, userId: number, makeLocal: boolean?)
		local p = createInstance("Player", gameRoot)
		p.Name = name
		rawget(p, "_props").User = { Id = userId, DomainType = "Experience", DomainId = 1 }
		local ic = createInstance("Folder", p)
		ic.Name = "InputContexts"
		local char = createInstance("Model", workspaceInst)
		char.Name = name
		local hrp = createInstance("Part", char)
		hrp.Name = "HumanoidRootPart"
		rawget(p, "_props").Character = char
		table.insert(playerList, p)
		if makeLocal or (not isServer and Players.LocalPlayer == nil) then
			Players.LocalPlayer = p
		end
		playerAddedSig:Fire(p)
		return p
	end

	local function removePlayer(p: any)
		local idx = table.find(playerList, p)
		if idx then
			table.remove(playerList, idx)
		end
		playerRemovingSig:Fire(p)
	end

	local heartbeatSig = makeSignal()
	local renderSteppedSig = makeSignal()
	local steppedSig = makeSignal()
	local simCallbacks: { { fn: (dt: number) -> (), active: boolean } } = {}
	local predictionModes: { [any]: any } = {}

	local RunService: any = {
		Heartbeat = heartbeatSig,
		RenderStepped = renderSteppedSig,
		Stepped = steppedSig,
		IsServer = function(_self)
			return isServer
		end,
		IsClient = function(_self)
			return not isServer
		end,
		IsRunning = function(_self)
			return true
		end,
		BindToSimulation = function(_self, fn: (dt: number) -> ())
			local entry = { fn = fn, active = true }
			table.insert(simCallbacks, entry)
			return {
				Connected = true,
				Disconnect = function(selfConn)
					selfConn.Connected = false
					entry.active = false
				end,
			}
		end,
		SetPredictionMode = function(_self, inst: any, mode: any)
			if inSimulation then
				error("RunService:SetPredictionMode cannot be called inside BindToSimulation")
			end
			predictionModes[inst] = mode
		end,
		GetPredictionStatus = function(_self, inst: any)
			if predictionModes[inst] == Enum.PredictionMode.On and inst:IsDescendantOf(workspaceInst) then
				return Enum.PredictionStatus.Predicted
			end
			return Enum.PredictionStatus.NotPredicted
		end,
	}

	local uisPreferred = Enum.PreferredInput.KeyboardAndMouse
	local uisPrefSig = makeSignal()
	local inputBeganSig = makeSignal()
	local inputEndedSig = makeSignal()
	local UserInputService: any = setmetatable({
		InputBegan = inputBeganSig,
		InputEnded = inputEndedSig,
		GetPropertyChangedSignal = function(_self, prop: string)
			if prop == "PreferredInput" then
				return uisPrefSig
			end
			return makeSignal()
		end,
		GetStringForKeyCode = function(_self, kc: any): string
			if kc == Enum.KeyCode.None then
				return ""
			end
			return kc.Name
		end,
		GetImageForKeyCode = function(_self, kc: any): string
			if string.sub(kc.Name, 1, 6) == "Button" then
				return `rbxasset://textures/ui/Controls/xbox/{kc.Name}.png`
			end
			return ""
		end,
	}, {
		__index = function(_t, k)
			if k == "PreferredInput" then
				return uisPreferred
			end
			return nil
		end,
		__newindex = function(_t, k, v)
			if k == "PreferredInput" and uisPreferred ~= v then
				uisPreferred = v
				uisPrefSig:Fire()
			end
		end,
	})

	local HttpService: any = {
		JSONEncode = function(_self, tbl: any): string
			return serde.encode("json", tbl)
		end,
		JSONDecode = function(_self, raw: string): any
			return serde.decode("json", raw)
		end,
	}

	local services: { [string]: any } = {
		ReplicatedStorage = replicatedStorage,
		Workspace = workspaceInst,
		Players = Players,
		RunService = RunService,
		UserInputService = UserInputService,
		HttpService = HttpService,
	}

	local fakeGame: any = {
		Workspace = workspaceInst,
		Players = Players,
		ReplicatedStorage = replicatedStorage,
		GetService = function(_self, name: string)
			local s = services[name]
			if not s then
				error(`Unknown service: {name}`)
			end
			return s
		end,
	}

	local fakeOs: any = setmetatable({
		clock = function(): number
			return simNow
		end,
		time = function(): number
			return wallTime
		end,
	}, { __index = os })

	local InstanceAPI = {
		new = function(className: string, parent: any?)
			return createInstance(className, parent)
		end,
	}

	-- Module loader injecting Roblox globals into real unmodified Luau source files
	local moduleCache: { [string]: any } = {}

	local function normalizePath(path: string): string
		local p = string.gsub(path, "\\", "/")
		local parts: { string } = {}
		for seg in string.gmatch(p, "[^/]+") do
			if seg == "." then
				continue
			elseif seg == ".." then
				if #parts > 0 then
					table.remove(parts)
				end
			else
				table.insert(parts, seg)
			end
		end
		return table.concat(parts, "/")
	end

	local function dirOf(filePath: string): string
		local p = normalizePath(filePath)
		local idx = string.match(p, ".*()/")
		if idx then
			return string.sub(p, 1, idx - 1)
		end
		return "."
	end

	local function resolveModuleFile(baseFile: string, reqPath: string): string
		local target: string
		if string.sub(reqPath, 1, 6) == "@self/" then
			target = dirOf(baseFile) .. "/" .. string.sub(reqPath, 7)
		elseif string.sub(reqPath, 1, 2) == "./" or string.sub(reqPath, 1, 3) == "../" then
			target = dirOf(baseFile) .. "/" .. reqPath
		else
			target = reqPath
		end
		target = normalizePath(target)
		if fs.isFile(target .. ".luau") then
			return target .. ".luau"
		elseif fs.isFile(target .. "/init.luau") then
			return target .. "/init.luau"
		elseif fs.isFile(target) then
			return target
		end
		error(`Cannot resolve module "{reqPath}" from "{baseFile}" (tried "{target}")`)
	end

	local loadModule: (filePath: string) -> any

	loadModule = function(filePath: string): any
		local key = normalizePath(filePath)
		if moduleCache[key] ~= nil then
			return moduleCache[key]
		end
		local code = fs.readFile(key)
		local modEnv: { [string]: any } = {
			game = fakeGame,
			workspace = workspaceInst,
			Instance = InstanceAPI,
			Enum = Enum,
			Vector2 = Vector2,
			Vector3 = Vector3,
			Content = Content,
			typeof = fakeTypeof,
			task = fakeTask,
			os = fakeOs,
			time = function(): number
				return simNow
			end,
			warn = function(...)
				-- silent in headless tests unless inspected
			end,
			require = function(reqPath: string)
				local resolved = resolveModuleFile(key, reqPath)
				return loadModule(resolved)
			end,
		}
		setmetatable(modEnv, { __index = _G })
		local fn = luau.load(code, { debugName = key, environment = modEnv })
		local result = fn()
		moduleCache[key] = result
		return result
	end

	local function step(dt: number)
		simNow += dt
		-- Fire due task.delay timers
		local due = {}
		for _, timer in delayedTimers do
			if timer.active and simNow >= timer.at - 1e-6 then
				timer.active = false
				table.insert(due, timer.fn)
			end
		end
		for _, fn in due do
			fn()
		end
		drainDeferred()
		heartbeatSig:Fire(dt)
		drainDeferred()
		inSimulation = true
		for _, cb in table.clone(simCallbacks) do
			if cb.active then
				local ok, err = pcall(cb.fn, dt)
				if not ok then
					inSimulation = false
					error(err)
				end
			end
		end
		inSimulation = false
		renderSteppedSig:Fire(dt)
		drainDeferred()
	end

	return {
		game = fakeGame,
		workspace = workspaceInst,
		ReplicatedStorage = replicatedStorage,
		Players = Players,
		RunService = RunService,
		UserInputService = UserInputService,
		HttpService = HttpService,
		Instance = InstanceAPI,
		Enum = Enum,
		Vector2 = Vector2,
		Vector3 = Vector3,
		Content = Content,
		typeof = fakeTypeof,
		task = fakeTask,
		os = fakeOs,
		time = function() return simNow end,
		setWallTime = function(t: number) wallTime = t end,
		setIsServer = function(flag: boolean) isServer = flag end,
		addPlayer = addPlayer,
		removePlayer = removePlayer,
		simulateKeyBegan = function(keyCode: any, userInputType: any?, gameProcessed: boolean?)
			inputBeganSig:Fire({
				KeyCode = keyCode,
				UserInputType = userInputType or Enum.UserInputType.Keyboard,
			}, gameProcessed == true)
		end,
		simulateKeyEnded = function(keyCode: any, userInputType: any?)
			inputEndedSig:Fire({
				KeyCode = keyCode,
				UserInputType = userInputType or Enum.UserInputType.Keyboard,
			})
		end,
		step = step,
		loadModule = loadModule,
		resetCache = function()
			table.clear(moduleCache)
		end,
	}
end

return {
	createEnv = createEnv,
}
