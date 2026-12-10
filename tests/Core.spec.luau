--!strict

return function(IIAS: any, t: any)
	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	local function makeTestRoot(): Folder
		local f = Instance.new("Folder")
		f.Name = "__IIAS_TestRoot_" .. tostring(math.random(100000, 999999))
		f.Parent = ReplicatedStorage
		IIAS.DestroyAll(false)
		IIAS.SetRoot(f)
		return f
	end

	t.test("builds true InputContext > InputAction > N InputBindings hierarchy", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Gameplay", { Priority = 1000, Sink = false })
		local jump = ctx:Action("Jump", {
			Type = Enum.InputActionType.Bool,
			Bindings = {
				Keyboard = Enum.KeyCode.Space,
				Gamepad = "ButtonA",
			},
		})

		t.expect(ctx.Instance.Parent).toBe(root)
		t.expect(jump.Instance.Parent).toBe(ctx.Instance)
		t.expect(jump:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.Space)
		t.expect(jump:GetBinding("Gamepad").KeyCode).toBe(Enum.KeyCode.ButtonA)
		-- Only ONE InputContext and ONE InputAction exist (not 1-per-binding!)
		t.expect(#root:GetChildren()).toBe(1)
		t.expect(#ctx.Instance:GetChildren()).toBe(1)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("adopts existing edit-time IAM tree and snapshots authored defaults", function()
		local root = makeTestRoot()
		local authoredCtx = Instance.new("InputContext")
		authoredCtx.Name = "Menu"
		authoredCtx.Priority = 1200
		authoredCtx.Sink = true
		authoredCtx.Parent = root

		local authoredAct = Instance.new("InputAction")
		authoredAct.Name = "Confirm"
		authoredAct.Type = Enum.InputActionType.Bool
		authoredAct.Parent = authoredCtx

		local kb = Instance.new("InputBinding")
		kb.Name = "Keyboard"
		kb.KeyCode = Enum.KeyCode.Return
		kb.Parent = authoredAct

		IIAS.Adopt(root)
		local ctx = IIAS.GetContext("Menu")
		t.expect(ctx).toBeTruthy()
		t.expect(ctx.Instance).toBe(authoredCtx)
		t.expect(ctx:GetPriority()).toBe(1200)
		t.expect(ctx:GetSink()).toBe(true)

		local act = ctx:GetAction("Confirm")
		t.expect(act).toBeTruthy()
		t.expect(act.Instance).toBe(authoredAct)
		t.expect(act:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.Return)

		-- Rebind then ResetToDefaults should restore Return
		act:Bind("Keyboard", "F")
		t.expect(act:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.F)
		act:ResetToDefaults()
		t.expect(act:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.Return)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("context stack and manual vs context enabled isolation", function()
		local root = makeTestRoot()
		local gameCtx = IIAS.CreateContext("Gameplay", { Priority = 1000 })
		local invCtx = IIAS.CreateContext("Inventory", { Priority = 1100, Sink = true, Enabled = false })
		local pauseCtx = IIAS.CreateContext("Pause", { Priority = 1200, Sink = true, Enabled = false })

		local disabledAct = gameCtx:Action("Optional", { Bindings = { Keyboard = "G" } })
		disabledAct:SetEnabled(false)

		IIAS.PushContext("Gameplay")
		t.expect(gameCtx:IsEnabled()).toBe(true)
		t.expect(disabledAct:IsEnabled()).toBe(false)

		IIAS.PushContext("Inventory")
		t.expect(gameCtx:IsEnabled()).toBe(false)
		t.expect(invCtx:IsEnabled()).toBe(true)

		IIAS.PushContext("Pause")
		t.expect(invCtx:IsEnabled()).toBe(false)
		t.expect(pauseCtx:IsEnabled()).toBe(true)

		IIAS.PopContext()
		t.expect(pauseCtx:IsEnabled()).toBe(false)
		t.expect(invCtx:IsEnabled()).toBe(true)

		IIAS.PopContext()
		t.expect(invCtx:IsEnabled()).toBe(false)
		t.expect(gameCtx:IsEnabled()).toBe(true)
		-- Manually disabled action MUST stay disabled when its context re-enables!
		t.expect(disabledAct:IsEnabled()).toBe(false)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("Hold vs Toggle, Scriptable Fire, and SetActive sync", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Gameplay")
		local act = ctx:Action("Inventory", {
			Hold = false, -- Toggle mode
			Bindings = { Keyboard = "Tab" },
		})

		local activations = 0
		local ends = 0
		act.Activated:Connect(function()
			activations += 1
		end)
		act.Ended:Connect(function()
			ends += 1
		end)

		-- Press 1 -> toggle ON
		act:Fire(true)
		task.wait()
		act:Fire(false)
		task.wait()
		t.expect(act:IsActive()).toBe(true)
		t.expect(activations).toBe(1)
		t.expect(ends).toBe(0)

		-- UI close button calls SetActive(false) -> next press opens cleanly without double-tap!
		act:SetActive(false)
		t.expect(act:IsActive()).toBe(false)
		t.expect(ends).toBe(1)

		act:Fire(true)
		task.wait()
		act:Fire(false)
		task.wait()
		t.expect(act:IsActive()).toBe(true)
		t.expect(activations).toBe(2)

		-- Switching to Hold while toggled ON cleans up active state
		act:SetHold(true)
		t.expect(act:IsActive()).toBe(false)
		t.expect(ends).toBe(2)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("Cooldown + Input Buffering (including released-before-consume fix)", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Combat")
		local dash = ctx:Action("Dash", {
			Hold = true,
			Cooldown = 0.12,
			BufferTime = 0.25,
			Bindings = { Keyboard = "Q" },
		})

		local activations = 0
		local ends = 0
		local cdEnds = 0
		dash.Activated:Connect(function()
			activations += 1
		end)
		dash.Ended:Connect(function()
			ends += 1
		end)
		dash.CooldownEnded:Connect(function()
			cdEnds += 1
		end)

		-- First press triggers + enters cooldown
		dash:Fire(true)
		task.wait()
		dash:Fire(false)
		task.wait()
		t.expect(activations).toBe(1)
		t.expect(ends).toBe(1)
		t.expect(dash:IsOnCooldown()).toBe(true)

		-- Second quick tap during cooldown buffers & releases before cooldown expires
		dash:Fire(true)
		task.wait()
		dash:Fire(false)
		task.wait()
		t.expect(activations).toBe(1)

		-- Wait for cooldown to complete -> buffered press fires AND cleanly releases!
		task.wait(0.18)
		t.expect(cdEnds).toBe(1)
		t.expect(activations).toBe(2)
		t.expect(ends).toBe(2)
		t.expect(dash:IsActive()).toBe(false)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("Hold-to-Charge completion and early cancellation", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Interact")
		local revive = ctx:Action("Revive", {
			HoldDuration = 0.12,
			Bindings = { Keyboard = "E" },
		})

		local completed = 0
		local canceled = 0
		revive.HoldCompleted:Connect(function()
			completed += 1
		end)
		revive.HoldCanceled:Connect(function()
			canceled += 1
		end)

		-- Short press -> cancels
		revive:Fire(true)
		task.wait(0.04)
		revive:Fire(false)
		task.wait()
		t.expect(completed).toBe(0)
		t.expect(canceled).toBe(1)

		-- Full hold -> completes
		revive:Fire(true)
		task.wait(0.18)
		t.expect(completed).toBe(1)
		t.expect(revive:IsActive()).toBe(true)
		revive:Fire(false)
		task.wait()
		t.expect(revive:IsActive()).toBe(false)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("Multi-Tap (Double-Tap) activation", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Move")
		local sprint = ctx:Action("DoubleTapSprint", {
			TapCount = 2,
			TapWindow = 0.3,
			Bindings = { Keyboard = "W" },
		})

		local hits = 0
		sprint.Activated:Connect(function()
			hits += 1
		end)

		sprint:Fire(true)
		task.wait()
		sprint:Fire(false)
		task.wait()
		t.expect(hits).toBe(0)

		sprint:Fire(true)
		task.wait()
		t.expect(hits).toBe(1)
		sprint:Fire(false)
		task.wait()

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("Direction2D multi-device aggregation and UIButton cleanup", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Move")
		local move = ctx:Action("Move", {
			Type = Enum.InputActionType.Direction2D,
			Bindings = {
				Keyboard = { Up = "W", Down = "S", Left = "A", Right = "D", ClampMagnitudeToOne = true },
				Gamepad = { KeyCode = "Thumbstick1", ResponseCurve = 2.5, Vector2Scale = Vector2.new(1, -1) },
			},
		})

		local kb = move:GetBinding("Keyboard")
		local gp = move:GetBinding("Gamepad")
		t.expect(kb.Up).toBe(Enum.KeyCode.W)
		t.expect(kb.Right).toBe(Enum.KeyCode.D)
		t.expect(gp.KeyCode).toBe(Enum.KeyCode.Thumbstick1)
		t.expect(gp.ResponseCurve).toBeNear(2.5)
		t.expect(gp.Vector2Scale.Y).toBeNear(-1)

		move:Fire(Vector2.new(0.5, -0.5))
		task.wait()
		local st = move:GetState()
		t.expect(typeof(st)).toBe("Vector2")
		t.expect(st.X).toBeNear(0.5)

		-- UIButton auto-cleans when destroyed
		local btn = Instance.new("TextButton")
		local jump = ctx:Action("Jump", { Bindings = { Keyboard = "Space" } })
		jump:BindUIButton(btn)
		t.expect(jump:GetBinding("Touch")).toBeTruthy()
		t.expect(jump:GetBinding("Touch").UIButton).toBe(btn)
		btn:Destroy()
		task.wait()
		t.expect(jump:GetBinding("Touch")).toBe(nil)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)
end
