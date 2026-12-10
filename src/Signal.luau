--!strict

--[[
Lightweight, strictly typed signal implementation used across IIAS.

Uses a singly-linked listener list and coroutine pooling for low-allocation,
reentrant-safe firing without external dependencies.
]]
local Signal = {}
Signal.__index = Signal

--[[ Handle representing a single listener attached via [Signal:Connect] or [Signal:Once]. ]]
local Connection = {}
Connection.__index = Connection

type ConnectionFields = {
	Connected: boolean,
	_signal: any,
	_fn: (...any) -> (),
	_next: Connection?,
}

--[[ Handle representing a single listener attached via [Signal:Connect] or [Signal:Once]. ]]
export type Connection = typeof(setmetatable({} :: ConnectionFields, Connection))

type SignalFields = {
	_head: Connection?,
}

--[[ Typed event dispatcher supporting `Connect`, `Once`, `Wait`, and `Fire`. ]]
export type Signal<T...> = {
	Connect: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	Once: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	Wait: (self: Signal<T...>) -> T...,
	Fire: (self: Signal<T...>, T...) -> (),
	DisconnectAll: (self: Signal<T...>) -> (),
	Destroy: (self: Signal<T...>) -> (),
}

type SignalInternal = typeof(setmetatable({} :: SignalFields, Signal))

local freeThread: thread? = nil

local function acquireRunner(fn: (...any) -> (), ...: any)
	local acquired = freeThread
	freeThread = nil
	fn(...)
	freeThread = acquired
end

local function runLoop()
	while true do
		acquireRunner(coroutine.yield())
	end
end

--[[ Disconnects this listener from its owning [Signal]. Safe to call multiple times. ]]
function Connection.Disconnect(self: Connection)
	if not self.Connected then
		return
	end
	self.Connected = false

	local sig: SignalInternal? = self._signal
	if not sig then
		return
	end

	if sig._head == self then
		sig._head = self._next
	else
		local prev = sig._head
		while prev and prev._next ~= self do
			prev = prev._next
		end
		if prev then
			prev._next = self._next
		end
	end

	self._next = nil
	self._signal = nil
end

--[[ Creates a new [Signal] instance. ]]
function Signal.new<T...>(): Signal<T...>
	local self: SignalInternal = setmetatable({
		_head = nil :: Connection?,
	}, Signal)
	return (self :: any) :: Signal<T...>
end

--[[ Connects `callback` to run whenever the signal fires and returns a [Connection]. ]]
function Signal.Connect(self: SignalInternal, callback: (...any) -> ()): Connection
	local conn: Connection = setmetatable({
		Connected = true,
		_signal = self :: any,
		_fn = callback,
		_next = self._head,
	}, Connection)
	self._head = conn
	return conn
end

--[[ Connects `callback` for a single firing, automatically disconnecting before invoking it. ]]
function Signal.Once(self: SignalInternal, callback: (...any) -> ()): Connection
	local conn: Connection
	conn = self:Connect(function(...: any)
		conn:Disconnect()
		callback(...)
	end)
	return conn
end

--[[ Yields the current thread until the signal fires and returns the fired arguments. ]]
function Signal.Wait(self: SignalInternal): ...any
	local thread = coroutine.running()
	local conn: Connection
	conn = self:Connect(function(...: any)
		conn:Disconnect()
		if coroutine.status(thread) == "suspended" then
			task.spawn(thread, ...)
		end
	end)
	return coroutine.yield()
end

--[[ Fires all connected listeners with the given arguments. ]]
function Signal.Fire(self: SignalInternal, ...: any)
	local item = self._head
	while item do
		local nextItem = item._next
		if item.Connected then
			if not freeThread then
				freeThread = coroutine.create(runLoop)
				coroutine.resume(freeThread :: thread)
			end
			task.spawn(freeThread :: thread, item._fn, ...)
		end
		item = nextItem
	end
end

--[[ Disconnects every listener attached to this signal. ]]
function Signal.DisconnectAll(self: SignalInternal)
	local item = self._head
	self._head = nil
	while item do
		local nextItem = item._next
		item.Connected = false
		item._next = nil
		item._signal = nil
		item = nextItem
	end
end

--[[ Alias for [Signal:DisconnectAll] to match standard Roblox cleanup conventions. ]]
function Signal.Destroy(self: SignalInternal)
	self:DisconnectAll()
end

return Signal
