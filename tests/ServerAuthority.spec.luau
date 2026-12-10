--!strict

return function(SA: any, t: any)
	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	local function makeMockAction(actionType: Enum.InputActionType?): (InputContext, InputAction, InputBinding)
		local ctx = Instance.new("InputContext")
		ctx.Name = "__SA_TestCtx"
		ctx.Parent = ReplicatedStorage

		local act = Instance.new("InputAction")
		act.Name = "TestAction"
		act.Type = actionType or Enum.InputActionType.Bool
		act.Parent = ctx

		local sb = Instance.new("InputBinding")
		sb.Name = "__Scriptable"
		sb.Type = Enum.InputBindingType.Scriptable
		sb.Parent = act

		return ctx, act, sb
	end

	t.test("ValidateEnvironment passes in Server Authority place", function()
		local ok, issues = SA.ValidateEnvironment()
		t.expect(ok).toBe(true)
		t.expect(#issues).toBe(0)
	end)

	t.test("deterministic Hold, Cooldown, and Input Buffer (including released-before-consume)", function()
		local ctx, act, sb = makeMockAction(Enum.InputActionType.Bool)
		local cfg = { Context = ctx.Name, Action = act.Name, Hold = true, Cooldown = 0.5, BufferTime = 0.25 }
		local dt = 1 / 60

		-- Frame 1 (t=1.00): press -> activates + starts 0.5s cooldown (ends at 1.50)
		sb:Fire(true)
		local f1 = SA.SimAction.Step(act, cfg, dt, act, 1.00)
		t.expect(f1.JustPressed).toBe(true)
		t.expect(f1.JustActivated).toBe(true)
		t.expect(f1.Active).toBe(true)
		t.expect(f1.OnCooldown).toBe(true)

		-- Frame 2 (t=1.10): release
		sb:Fire(false)
		local f2 = SA.SimAction.Step(act, cfg, dt, act, 1.10)
		t.expect(f2.JustReleased).toBe(true)
		t.expect(f2.JustDeactivated).toBe(true)
		t.expect(f2.Active).toBe(false)

		-- Frame 3 (t=1.40): press during cooldown -> buffered until 1.65
		sb:Fire(true)
		local f3 = SA.SimAction.Step(act, cfg, dt, act, 1.40)
		t.expect(f3.JustActivated).toBe(false)
		t.expect(f3.OnCooldown).toBe(true)

		-- Frame 4 (t=1.45): release BEFORE cooldown expires
		sb:Fire(false)
		local f4 = SA.SimAction.Step(act, cfg, dt, act, 1.45)
		t.expect(f4.JustActivated).toBe(false)

		-- Frame 5 (t=1.52): cooldown ends -> buffer consumes with clean activate + deactivate!
		local f5 = SA.SimAction.Step(act, cfg, dt, act, 1.52)
		t.expect(f5.JustActivated).toBe(true)
		t.expect(f5.JustDeactivated).toBe(true)
		t.expect(f5.Active).toBe(false)
		t.expect(f5.OnCooldown).toBe(true)

		ctx:Destroy()
	end)

	t.test("deterministic Hold-to-Charge and Multi-Tap", function()
		local ctx, act, sb = makeMockAction(Enum.InputActionType.Bool)
		local chargeCfg = { Context = ctx.Name, Action = act.Name, HoldDuration = 0.30 }
		local dt = 0.10

		sb:Fire(true)
		local c1 = SA.SimAction.Step(act, chargeCfg, dt, act, 1.0)
		t.expect(c1.HoldProgress).toBeNear(1 / 3)
		t.expect(c1.JustActivated).toBe(false)

		local c2 = SA.SimAction.Step(act, chargeCfg, dt, act, 1.1)
		t.expect(c2.HoldProgress).toBeNear(2 / 3)

		-- Release early -> canceled!
		sb:Fire(false)
		local c3 = SA.SimAction.Step(act, chargeCfg, dt, act, 1.2)
		t.expect(c3.JustHoldCanceled).toBe(true)
		t.expect(c3.JustActivated).toBe(false)

		-- Full 3 steps -> completes!
		sb:Fire(true)
		SA.SimAction.Step(act, chargeCfg, dt, act, 2.0)
		SA.SimAction.Step(act, chargeCfg, dt, act, 2.1)
		local cDone = SA.SimAction.Step(act, chargeCfg, dt, act, 2.2)
		t.expect(cDone.HoldProgress).toBeNear(1)
		t.expect(cDone.JustActivated).toBe(true)
		t.expect(cDone.Active).toBe(true)

		ctx:Destroy()
	end)

	t.test("Server Authority rollback and resimulation produces bit-identical state", function()
		local ctx, act, sb = makeMockAction(Enum.InputActionType.Bool)
		local cfg = { Context = ctx.Name, Action = act.Name, Hold = false, Cooldown = 0.25, TapCount = 2, TapWindow = 0.4 }
		local dt = 0.05

		-- Run authoritative timeline frames 1..5
		local authInputs = { true, false, true, false, false }
		local snapAtFrame2: any = nil
		local authFinalFrame: any = nil
		local authFinalState: any = nil

		for i, pressed in authInputs do
			sb:Fire(pressed)
			local f = SA.SimAction.Step(act, cfg, dt, act, i * dt)
			if i == 2 then
				snapAtFrame2 = SA.StateStore.Snapshot(act)
			end
			if i == #authInputs then
				authFinalFrame = f
				authFinalState = SA.StateStore.Snapshot(act)
			end
		end

		t.expect(authFinalState.Active).toBe(true)

		-- Now corrupt state with a misprediction after frame 2
		SA.StateStore.Restore(act, snapAtFrame2)
		sb:Fire(false)
		SA.SimAction.Step(act, cfg, dt, act, 3 * dt)
		SA.SimAction.Step(act, cfg, dt, act, 4 * dt)
		SA.SimAction.Step(act, cfg, dt, act, 5 * dt)
		t.expect(SA.StateStore.Snapshot(act).Active).toBe(false) -- diverged!

		-- Rollback to frame 2 and resimulate frames 3..5 with authoritative inputs
		SA.StateStore.Restore(act, snapAtFrame2)
		local resimFinalFrame: any = nil
		for i = 3, #authInputs do
			sb:Fire(authInputs[i])
			resimFinalFrame = SA.SimAction.Step(act, cfg, dt, act, i * dt)
		end

		local resimFinalState = SA.StateStore.Snapshot(act)
		t.expect(resimFinalState).toEqualTable(authFinalState)
		t.expect(resimFinalFrame.Active).toBe(authFinalFrame.Active)
		t.expect(resimFinalFrame.OnCooldown).toBe(authFinalFrame.OnCooldown)
		t.expect(resimFinalFrame.CooldownRemaining).toBeNear(authFinalFrame.CooldownRemaining)

		ctx:Destroy()
	end)

	t.test("StateStore stays strictly within Roblox Server Authority attribute limits", function()
		local ctx, act, sb = makeMockAction(Enum.InputActionType.Bool)
		sb:Fire(true)
		SA.SimAction.Step(act, { Context = ctx.Name, Action = act.Name, Cooldown = 1 }, 1 / 60, act, 1.0)

		local attrs = act:GetAttributes()
		local count = 0
		for name, val in attrs do
			count += 1
			t.expect(#name <= 50).toBe(true)
			t.expect(type(val) ~= "string").toBe(true) -- zero string attributes
		end
		t.expect(count <= 8).toBe(true)
		t.expect(count <= 64).toBe(true)

		ctx:Destroy()
	end)
end
