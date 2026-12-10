--!strict

local UserInputService = game:GetService("UserInputService")

local Types = require("./Types")

--[[
Cross-platform prompt and glyph resolution helpers built around Roblox's native
[InputAction.PreferredBinding] and [InputActionLabel] APIs.
]]
local Display = {}

local function hasContentSource(content: Content?): boolean
	if content == nil then
		return false
	end
	local ok, sourceType = pcall(function()
		return (content :: any).SourceType
	end)
	if ok and sourceType ~= nil then
		return sourceType ~= Enum.ContentSourceType.None
	end
	return false
end

local function keyLabel(keyCode: Enum.KeyCode): string
	if keyCode == Enum.KeyCode.None then
		return ""
	end
	local ok, str = pcall(function()
		return UserInputService:GetStringForKeyCode(keyCode)
	end)
	if ok and type(str) == "string" and str ~= "" then
		return str
	end
	return keyCode.Name
end

local function keyImage(keyCode: Enum.KeyCode): Content
	if keyCode == Enum.KeyCode.None then
		return Content.none
	end
	local ok, uri = pcall(function()
		return UserInputService:GetImageForKeyCode(keyCode)
	end)
	if ok and type(uri) == "string" and uri ~= "" then
		return Content.fromUri(uri)
	end
	return Content.none
end

--[[
Formats an [InputBinding] into a readable text label (e.g. `"LeftControl + E"` or `"W/A/S/D"`).

Prefers [InputBinding.DisplayName] when set, otherwise falls back to platform strings from
[UserInputService:GetStringForKeyCode].
]]
function Display.FormatBindingText(binding: InputBinding?): string
	if not binding then
		return ""
	end

	if binding.DisplayName ~= "" then
		return binding.DisplayName
	end

	local parts: { string } = {}
	if binding.PrimaryModifier ~= Enum.KeyCode.None then
		table.insert(parts, keyLabel(binding.PrimaryModifier))
	end
	if binding.SecondaryModifier ~= Enum.KeyCode.None then
		table.insert(parts, keyLabel(binding.SecondaryModifier))
	end

	if binding.KeyCode ~= Enum.KeyCode.None then
		table.insert(parts, keyLabel(binding.KeyCode))
		return table.concat(parts, " + ")
	end

	-- Composite directional fallback (e.g. W/A/S/D)
	local compositeParts: { string } = {}
	for _, prop in { "Up", "Left", "Down", "Right", "Forward", "Backward" } do
		local key = (binding :: any)[prop] :: Enum.KeyCode
		if key and key ~= Enum.KeyCode.None then
			table.insert(compositeParts, keyLabel(key))
		end
	end

	if #compositeParts > 0 then
		local compStr = table.concat(compositeParts, "/")
		if #parts > 0 then
			table.insert(parts, compStr)
			return table.concat(parts, " + ")
		end
		return compStr
	end

	if binding.UIButton then
		return binding.UIButton.Name
	end

	return ""
end

--[[
Resolves prompt text and icon content for an [InputAction] (or specific [InputBinding]).

Follows Roblox's official [InputActionLabel] resolution priority:
1. Custom [InputBinding.DisplayImage]
2. Platform key image via [UserInputService:GetImageForKeyCode]
3. Custom [InputBinding.DisplayName]
4. Platform key string via [UserInputService:GetStringForKeyCode]
]]
function Display.GetDisplayInfo(inputAction: InputAction, explicitBinding: InputBinding?): Types.DisplayInfo
	local binding: InputBinding? = explicitBinding or inputAction.PreferredBinding
	if not binding then
		binding = inputAction:FindFirstChildOfClass("InputBinding")
	end

	if not binding then
		return {
			Text = "",
			Image = Content.none,
			HasImage = false,
			KeyCode = Enum.KeyCode.None,
			Modifiers = {},
			Binding = nil,
		}
	end

	local modifiers: { Enum.KeyCode } = {}
	if binding.PrimaryModifier ~= Enum.KeyCode.None then
		table.insert(modifiers, binding.PrimaryModifier)
	end
	if binding.SecondaryModifier ~= Enum.KeyCode.None then
		table.insert(modifiers, binding.SecondaryModifier)
	end

	local resolvedImage: Content = Content.none
	if hasContentSource(binding.DisplayImage) then
		resolvedImage = binding.DisplayImage
	elseif binding.KeyCode ~= Enum.KeyCode.None then
		resolvedImage = keyImage(binding.KeyCode)
	end

	local text = Display.FormatBindingText(binding)
	return {
		Text = text,
		Image = resolvedImage,
		HasImage = hasContentSource(resolvedImage),
		KeyCode = binding.KeyCode,
		Modifiers = modifiers,
		Binding = binding,
	}
end

--[[
Links a native [InputActionLabel] UI object to an [InputAction] so Roblox automatically
renders device-appropriate glyphs and updates live on device switches or rebinds.
]]
function Display.BindLabel(label: InputActionLabel, inputAction: InputAction?)
	(label :: any).InputAction = inputAction
end

--[[ Returns the player's current [Enum.PreferredInput] device mode. ]]
function Display.GetPreferredInput(): Enum.PreferredInput
	return UserInputService.PreferredInput
end

return Display
