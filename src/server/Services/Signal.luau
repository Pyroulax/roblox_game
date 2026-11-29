--!strict
-- Petit signal synchrone (connexions locales au serveur, sans Instance).

export type Signal = {
	Connect: (self: Signal, fn: (...any) -> ()) -> () -> (),
	Fire: (self: Signal, ...any) -> (),
	_handlers: { (...any) -> () },
}

local Signal = {}

local function connect(self: Signal, fn: (...any) -> ()): () -> ()
	table.insert(self._handlers, fn)
	return function()
		local i = table.find(self._handlers, fn)
		if i then
			table.remove(self._handlers, i)
		end
	end
end

local function fire(self: Signal, ...: any)
	-- copie : un handler peut se déconnecter pendant l'appel
	for _, fn in table.clone(self._handlers) do
		local ok, err = pcall(fn, ...)
		if not ok then
			warn("[Signal] erreur dans un handler :", err)
		end
	end
end

function Signal.new(): Signal
	local self = {
		_handlers = {},
		Connect = connect,
		Fire = fire,
	}
	return (self :: any) :: Signal
end

return Signal
