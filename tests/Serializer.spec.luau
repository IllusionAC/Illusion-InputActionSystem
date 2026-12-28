--!strict

return function(IIAS: any, t: any)
	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	local function makeTestRoot(): Folder
		local f = Instance.new("Folder")
		f.Name = "__IIAS_SerTest_" .. tostring(math.random(100000, 999999))
		f.Parent = ReplicatedStorage
		IIAS.DestroyAll(false)
		IIAS.SetRoot(f)
		return f
	end

	t.test("sparse ExportOverrides emits empty map when unchanged and minimal diff when changed", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Gameplay")
		local jump = ctx:Action("Jump", {
			Bindings = { Keyboard = "Space", Gamepad = "ButtonA" },
			Metadata = { AllowHoldToggleSwitch = true },
		})
		ctx:Action("Interact", {
			Bindings = { Keyboard = "E", Gamepad = "ButtonX" },
		})

		local initial = IIAS.ExportOverrides()
		t.expect(initial.SchemaVersion).toBe(1)
		t.expect(next(initial.Overrides)).toBe(nil)

		jump:Bind("Keyboard", "F")
		local diff = IIAS.ExportOverrides()
		t.expect(diff.Overrides["Gameplay/Interact"]).toBe(nil)
		t.expect(diff.Overrides["Gameplay/Jump"]).toBeTruthy()
		t.expect(diff.Overrides["Gameplay/Jump"].Bindings.Keyboard.KeyCode).toBe("F")
		-- Unchanged Gamepad slot should NOT be emitted
		t.expect(diff.Overrides["Gameplay/Jump"].Bindings.Gamepad).toBe(nil)

		-- Resetting brings Overrides back to empty
		jump:ResetToDefaults()
		t.expect(next(IIAS.ExportOverrides().Overrides)).toBe(nil)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("JSON roundtrip preserves composites, modifiers, sensitivity, and unknown cross-place overrides", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Gameplay")
		local move = ctx:Action("Move", {
			Type = Enum.InputActionType.Direction2D,
			Bindings = {
				Keyboard = { Up = "W", Down = "S", Left = "A", Right = "D" },
				Gamepad = { KeyCode = "Thumbstick1", Scale = 1, ResponseCurve = 1 },
			},
		})
		local save = ctx:Action("QuickSave", {
			Bindings = { Keyboard = { KeyCode = "S", PrimaryModifier = "LeftControl" } },
		})

		-- Customize composite + curve + modifier
		move:Bind("Keyboard", { Up = "I", Down = "K", Left = "J", Right = "L" })
		move:Bind("Gamepad", { KeyCode = "Thumbstick1", Scale = 1.5, ResponseCurve = 3.0, Vector2Scale = Vector2.new(1, -1) })
		save:Bind("Keyboard", { KeyCode = "F5", PrimaryModifier = "LeftShift", SecondaryModifier = "LeftAlt" })

		local json = IIAS.ExportJSON(false)
		t.expect(type(json)).toBe("string")

		-- Simulate another place's override already saved in DataStore
		local decoded = IIAS.Serializer.DecodeJSON(json)
		decoded.Overrides["ShipHelm/Steer"] = {
			Bindings = { Keyboard = { Up = "E", Down = "Q" } },
			UpdatedAt = os.time(),
		}

		IIAS.ResetAll()
		local report = IIAS.ImportOverrides(decoded, { MergeByTimestamp = false, PreserveUnknown = true })
		t.expect(#report.Errors).toBe(0)
		t.expect(#report.Applied).toBe(2)
		t.expect(#report.Preserved).toBe(1)

		t.expect(move:GetBinding("Keyboard").Up).toBe(Enum.KeyCode.I)
		t.expect(move:GetBinding("Gamepad").ResponseCurve).toBeNear(3.0)
		t.expect(move:GetBinding("Gamepad").Vector2Scale.Y).toBeNear(-1)
		t.expect(save:GetBinding("Keyboard").PrimaryModifier).toBe(Enum.KeyCode.LeftShift)
		t.expect(save:GetBinding("Keyboard").SecondaryModifier).toBe(Enum.KeyCode.LeftAlt)

		-- Re-exporting from this place MUST still preserve ShipHelm/Steer!
		local reexported = IIAS.ExportOverrides()
		t.expect(reexported.Overrides["ShipHelm/Steer"]).toBeTruthy()
		t.expect(reexported.Overrides["ShipHelm/Steer"].Bindings.Keyboard.Up).toBe("E")

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("enforces UpdatedAt LWW merge, permission guards, aliases, and schema migration", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Core")
		local locked = ctx:Action("Locked", {
			Bindings = { Keyboard = "Space" },
			Metadata = { AllowRebind = false, AllowDisable = false, AllowHoldToggleSwitch = false },
		})
		local fire = ctx:Action("Fire", {
			Bindings = { Keyboard = "MouseButton1" }, -- legacy alias!
		})

		t.expect(fire:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.MouseLeftButton)

		-- Register a v0 -> v1 schema migrator
		IIAS.RegisterMigrator(0, function(oldProfile: any)
			return {
				SchemaVersion = 1,
				Overrides = oldProfile.LegacyBinds,
			}
		end)

		local now = os.time()
		fire:Bind("Keyboard", "F")
		fire:_setUpdatedAt(now + 100) -- newer local edit

		local report = IIAS.ImportOverrides({
			SchemaVersion = 0,
			LegacyBinds = {
				["Core/Locked"] = {
					Enabled = false,
					Hold = false,
					Bindings = { Keyboard = { KeyCode = "X" } },
					UpdatedAt = now + 200,
				},
				["Core/Fire"] = {
					Bindings = { Keyboard = { KeyCode = "G" } },
					UpdatedAt = now + 50, -- older than local!
				},
			},
		} :: any)

		t.expect(#report.Errors).toBe(0)
		-- Locked must be untouched
		t.expect(locked:IsEnabled()).toBe(true)
		t.expect(locked:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.Space)
		-- Fire must keep newer local "F"
		t.expect(fire:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.F)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("Conflict policies: Block, Swap, UnbindOther and Presets", function()
		local root = makeTestRoot()
		local ctx = IIAS.CreateContext("Gameplay")
		local interact = ctx:Action("Interact", { Bindings = { Keyboard = "E" } })
		local reload = ctx:Action("Reload", { Bindings = { Keyboard = "R" } })

		-- Block policy rejects binding Reload to E
		local blocked = reload:Rebind("Keyboard", "E", { ConflictPolicy = "Block" })
		t.expect(blocked.Ok).toBe(false)
		t.expect(blocked.Reason).toBe("ConflictBlocked")
		t.expect(#blocked.Conflicts).toBe(1)
		t.expect(reload:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.R)

		-- Swap policy atomically swaps E and R!
		local swapped = reload:Rebind("Keyboard", "E", { ConflictPolicy = "Swap" })
		t.expect(swapped.Ok).toBe(true)
		t.expect(reload:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.E)
		t.expect(interact:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.R)

		-- UnbindOther clears Interact when Reload takes R back
		local unbound = reload:Rebind("Keyboard", "R", { ConflictPolicy = "UnbindOther" })
		t.expect(unbound.Ok).toBe(true)
		t.expect(reload:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.R)
		t.expect(interact:GetBinding("Keyboard")).toBe(nil)

		-- Preset application
		IIAS.RegisterPreset("LeftHanded", {
			["Gameplay/Interact"] = { Bindings = { Keyboard = { KeyCode = "U" } } },
		})
		local presetRep = IIAS.ApplyPreset("LeftHanded")
		t.expect(#presetRep.Errors).toBe(0)
		t.expect(IIAS.GetActivePreset()).toBe("LeftHanded")
		t.expect(interact:GetBinding("Keyboard").KeyCode).toBe(Enum.KeyCode.U)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)

	t.test("ExportOverrides and ExportFull serialize manual enabled flag, not disabled context state", function()
		local root = makeTestRoot()
		local menu = IIAS.CreateContext("Menu")
		local confirm = menu:Action("Confirm", { Bindings = { Keyboard = "Return" } })
		local optOut = menu:Action("OptOut", { Bindings = { Keyboard = "Backspace" } })
		optOut:SetEnabled(false)

		local closed = IIAS.CreateContext("ClosedMenu", { Enabled = false })
		local closedAction = closed:Action("Back", { Bindings = { Keyboard = "Escape" } })

		-- Disable Menu (e.g. menu closed when saving keybinds)
		menu:SetEnabled(false)
		t.expect(confirm:IsEnabled()).toBe(false)
		t.expect(confirm:IsManuallyEnabled()).toBe(true)
		t.expect(optOut:IsManuallyEnabled()).toBe(false)
		t.expect(closedAction:IsEnabled()).toBe(false)
		t.expect(closedAction:IsManuallyEnabled()).toBe(true)

		local sparse = IIAS.ExportOverrides()
		t.expect(sparse.Overrides["Menu/Confirm"]).toBe(nil)
		t.expect(sparse.Overrides["ClosedMenu/Back"]).toBe(nil)
		t.expect(sparse.Overrides["Menu/OptOut"]).toBeTruthy()
		t.expect(sparse.Overrides["Menu/OptOut"].Enabled).toBe(false)

		local full = IIAS.ExportFull()
		t.expect(full.Overrides["Menu/Confirm"].Enabled).toBe(true)
		t.expect(full.Overrides["ClosedMenu/Back"].Enabled).toBe(true)
		t.expect(full.Overrides["Menu/OptOut"].Enabled).toBe(false)

		-- Roundtrip both exports while contexts are disabled, then re-enable contexts
		IIAS.ImportOverrides(sparse, { MergeByTimestamp = false })
		IIAS.ImportOverrides(full, { MergeByTimestamp = false })
		menu:SetEnabled(true)
		closed:SetEnabled(true)

		t.expect(confirm:IsEnabled()).toBe(true)
		t.expect(confirm:IsManuallyEnabled()).toBe(true)
		t.expect(closedAction:IsEnabled()).toBe(true)
		t.expect(optOut:IsEnabled()).toBe(false)
		t.expect(optOut:IsManuallyEnabled()).toBe(false)

		IIAS.DestroyAll(true)
		root:Destroy()
	end)
end
