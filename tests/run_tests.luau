--!strict

--[[
Minimal zero-dependency assertion harness for running IIAS v2.0 spec modules in Studio.
]]
local Runner = {}

export type TestContext = {
	test: (name: string, fn: () -> ()) -> (),
	expect: (actual: any) -> {
		toBe: (expected: any) -> (),
		toNotBe: (expected: any) -> (),
		toBeTruthy: () -> (),
		toBeFalsy: () -> (),
		toBeNear: (expected: number, eps: number?) -> (),
		toEqualTable: (expected: { [any]: any }) -> (),
	},
}

local function tablesEqual(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in a do
		if not tablesEqual(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

function Runner.run(suites: { { name: string, fn: (t: TestContext) -> () } }): (boolean, string)
	local passed = 0
	local failed = 0
	local lines: { string } = {}

	local function makeExpect(actual: any)
		return {
			toBe = function(expected: any)
				if actual ~= expected then
					error(`Expected {tostring(expected)}, got {tostring(actual)}`, 2)
				end
			end,
			toNotBe = function(expected: any)
				if actual == expected then
					error(`Expected value not to be {tostring(expected)}`, 2)
				end
			end,
			toBeTruthy = function()
				if not actual then
					error(`Expected truthy value, got {tostring(actual)}`, 2)
				end
			end,
			toBeFalsy = function()
				if actual then
					error(`Expected falsy value, got {tostring(actual)}`, 2)
				end
			end,
			toBeNear = function(expected: number, eps: number?)
				local tol = eps or 1e-3
				if type(actual) ~= "number" or math.abs(actual - expected) > tol then
					error(`Expected {expected} (+/- {tol}), got {tostring(actual)}`, 2)
				end
			end,
			toEqualTable = function(expected: { [any]: any })
				if not tablesEqual(actual, expected) then
					error("Tables did not match structurally", 2)
				end
			end,
		}
	end

	for _, suite in suites do
		table.insert(lines, `=== {suite.name} ===`)
		local ctx: TestContext = {
			test = function(name: string, fn: () -> ())
				local ok, err = pcall(fn :: () -> any)
				if ok then
					passed += 1
					table.insert(lines, `  [PASS] {name}`)
				else
					failed += 1
					table.insert(lines, `  [FAIL] {name}: {tostring(err)}`)
				end
			end,
			expect = makeExpect,
		}
		suite.fn(ctx)
	end

	table.insert(lines, "")
	table.insert(lines, `TOTAL: {passed} passed, {failed} failed`)
	return failed == 0, table.concat(lines, "\n")
end

return Runner
