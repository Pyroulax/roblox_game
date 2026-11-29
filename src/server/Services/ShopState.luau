--!strict
-- État central du commerce : propriétaire, données sauvegardées, phase, horloge, stats du jour.
-- Construit le snapshot (spec §6) et l'envoie au propriétaire, regroupé (au plus ~5 fois/s).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local Net = require(Shared.Net)
local Signal = require(script.Parent.Signal)

export type Lot = { qty: number, expiresDay: number }
export type MonthStats = {
	revenue: number,
	supplierCosts: number,
	tips: number,
	customersServed: number,
	customersLost: number,
	waste: number,
}
export type Totals = {
	revenue: number,
	customersServed: number,
	customersLost: number,
	daysPlayed: number,
	bankruptcies: number,
}
export type Data = {
	version: number,
	money: number,
	reputation: number,
	day: number,
	stockLots: { [string]: { Lot } },
	prices: { [string]: number },
	pendingDeliveries: { [string]: number },
	supplierBill: number,
	month: MonthStats,
	totals: Totals,
}
export type Today = {
	revenue: number,
	tips: number,
	customersServed: number,
	customersLost: number,
	waste: number,
}
export type Phase = "Preparation" | "Ouvert" | "Fermeture" | "Bilan" | "Faillite"

local FLUSH_INTERVAL = 0.2 -- s : regroupement des StateChanged (≈ 5/s max)
local EPS = 1e-6

local ShopState = {}

ShopState.owner = nil :: Player?
ShopState.data = nil :: Data?
ShopState.persistence = false
ShopState.canSave = false -- false si le chargement a échoué : ne jamais écraser la sauvegarde
ShopState.phase = "Preparation" :: Phase
ShopState.clock = GameConfig.Time.OpenMinute
ShopState.today = nil :: Today?
ShopState.waitingCustomers = 0

ShopState.PhaseChanged = Signal.new() -- (newPhase, oldPhase)
ShopState.OwnerChanged = Signal.new() -- (owner?)
ShopState.DataReplaced = Signal.new() -- () : chargement ou Restart

ShopState.Runtime = nil :: Folder?

local dirty = false
local events: { [string]: RemoteEvent } = {}

local function newToday(): Today
	return { revenue = 0, tips = 0, customersServed = 0, customersLost = 0, waste = 0 }
end

local function sanitizeData(data: Data)
	-- garde-fous minimaux (le schéma est validé/migré par DataService)
	data.stockLots = data.stockLots or {}
	data.prices = data.prices or {}
	data.pendingDeliveries = data.pendingDeliveries or {}
	for _, p in Products.List do
		data.stockLots[p.id] = data.stockLots[p.id] or {}
		if type(data.prices[p.id]) ~= "number" then
			data.prices[p.id] = p.sellPrice
		end
		table.sort(data.stockLots[p.id], function(a: Lot, b: Lot)
			return a.expiresDay < b.expiresDay
		end)
	end
end

function ShopState.Init()
	for _, name in Net.Events do
		events[name] = Net.Event(name)
	end

	local runtime = workspace:FindFirstChild("Runtime")
	if not runtime then
		runtime = Instance.new("Folder")
		runtime.Name = "Runtime"
		runtime.Parent = workspace
	end
	for _, sub in { "Stations", "Customers", "Display" } do
		if not runtime:FindFirstChild(sub) then
			local f = Instance.new("Folder")
			f.Name = sub
			f.Parent = runtime
		end
	end
	ShopState.Runtime = runtime :: Folder

	task.spawn(function()
		while true do
			task.wait(FLUSH_INTERVAL)
			if dirty then
				dirty = false
				local owner = ShopState.owner
				if owner and ShopState.data then
					events.StateChanged:FireClient(owner, ShopState.BuildSnapshot())
				end
			end
		end
	end)
end

function ShopState.RuntimeFolder(name: string): Folder
	local runtime = ShopState.Runtime
	assert(runtime, "ShopState.Init n'a pas été appelé")
	return runtime:FindFirstChild(name) :: Folder
end

-- Propriétaire -----------------------------------------------------------------

function ShopState.SetOwner(player: Player, data: Data, persistence: boolean, canSave: boolean)
	sanitizeData(data)
	ShopState.owner = player
	ShopState.data = data
	ShopState.persistence = persistence
	ShopState.canSave = canSave
	ShopState.clock = GameConfig.Time.OpenMinute
	ShopState.today = newToday()
	ShopState.waitingCustomers = 0
	local old = ShopState.phase
	ShopState.phase = "Preparation"
	ShopState.OwnerChanged:Fire(player)
	ShopState.DataReplaced:Fire()
	if old ~= "Preparation" then
		ShopState.PhaseChanged:Fire("Preparation", old)
	end
	ShopState.MarkDirty()
end

function ShopState.ClearOwner()
	ShopState.owner = nil
	ShopState.data = nil
	ShopState.persistence = false
	ShopState.canSave = false
	ShopState.today = nil
	ShopState.waitingCustomers = 0
	local old = ShopState.phase
	ShopState.phase = "Preparation"
	ShopState.clock = GameConfig.Time.OpenMinute
	ShopState.OwnerChanged:Fire(nil)
	ShopState.DataReplaced:Fire()
	if old ~= "Preparation" then
		ShopState.PhaseChanged:Fire("Preparation", old)
	end
end

-- Remplace les données (Restart après faillite).
function ShopState.ReplaceData(data: Data)
	sanitizeData(data)
	ShopState.data = data
	ShopState.today = newToday()
	ShopState.clock = GameConfig.Time.OpenMinute
	ShopState.DataReplaced:Fire()
	ShopState.MarkDirty()
end

function ShopState.ResetToday()
	ShopState.today = newToday()
	ShopState.MarkDirty()
end

function ShopState.IsOwner(player: Player): boolean
	return ShopState.owner == player and ShopState.data ~= nil
end

function ShopState.SetPhase(phase: Phase)
	local old = ShopState.phase
	if old == phase then
		return
	end
	ShopState.phase = phase
	ShopState.PhaseChanged:Fire(phase, old)
	ShopState.MarkDirty()
end

function ShopState.IsServicePhase(): boolean
	return ShopState.phase == "Ouvert" or ShopState.phase == "Fermeture"
end

function ShopState.SetWaiting(n: number)
	if ShopState.waitingCustomers ~= n then
		ShopState.waitingCustomers = n
		ShopState.MarkDirty()
	end
end

function ShopState.MarkDirty()
	dirty = true
end

-- Calendrier ---------------------------------------------------------------------

function ShopState.DayInMonth(day: number): number
	return (day - 1) % GameConfig.Time.DaysPerMonth + 1
end

function ShopState.MonthNumber(day: number): number
	return math.floor((day - 1) / GameConfig.Time.DaysPerMonth) + 1
end

-- Stock (lecture) ----------------------------------------------------------------

function ShopState.StockTotal(productId: string): number
	local data = ShopState.data
	if not data then
		return 0
	end
	local total = 0
	for _, lot in data.stockLots[productId] or {} do
		total += lot.qty
	end
	if total < EPS then
		return 0
	end
	return total
end

-- Quantité qui périme ce soir (lots dont expiresDay <= jour courant).
function ShopState.ExpiringTonight(productId: string): number
	local data = ShopState.data
	if not data then
		return 0
	end
	local total = 0
	for _, lot in data.stockLots[productId] or {} do
		if lot.expiresDay <= data.day then
			total += lot.qty
		end
	end
	if total < EPS then
		return 0
	end
	return total
end

function ShopState.MonthlyCosts(): (number, number)
	local salaries = 0
	for _, s in GameConfig.Economy.Salaries do
		salaries += s
	end
	return salaries, GameConfig.Economy.Rent
end

local function round(n: number, decimals: number): number
	local m = 10 ^ decimals
	return math.floor(n * m + 0.5) / m
end
ShopState.Round = round

-- Snapshot (spec §6) ---------------------------------------------------------------
-- ÉCART DE SPEC : la spec utilise la clé `month` deux fois (numéro du mois ET statistiques
-- du mois). Ici `month` = numéro (number) et `monthStats` = statistiques du mois (table).
function ShopState.BuildSnapshot(): { [string]: any }?
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return nil
	end
	local stock, expiring, prices, pending = {}, {}, {}, {}
	for _, p in Products.List do
		stock[p.id] = round(ShopState.StockTotal(p.id), 3)
		expiring[p.id] = round(ShopState.ExpiringTonight(p.id), 3)
		prices[p.id] = data.prices[p.id] or p.sellPrice
		pending[p.id] = data.pendingDeliveries[p.id] or 0
	end
	local salaries, rent = ShopState.MonthlyCosts()
	local m = data.month
	return {
		phase = ShopState.phase,
		day = data.day,
		dayInMonth = ShopState.DayInMonth(data.day),
		month = ShopState.MonthNumber(data.day),
		daysPerMonth = GameConfig.Time.DaysPerMonth,
		clock = math.floor(ShopState.clock),
		money = round(data.money, 2),
		reputation = round(data.reputation, 1),
		stock = stock,
		expiringSoon = expiring,
		prices = prices,
		pendingDeliveries = pending,
		supplierBill = round(data.supplierBill, 2),
		monthlyCosts = { salaries = salaries, rent = rent },
		today = {
			revenue = round(today.revenue, 2),
			tips = round(today.tips, 2),
			customersServed = today.customersServed,
			customersLost = today.customersLost,
			waste = round(today.waste, 2),
		},
		monthStats = {
			revenue = round(m.revenue, 2),
			supplierCosts = round(m.supplierCosts, 2),
			tips = round(m.tips, 2),
			customersServed = m.customersServed,
			customersLost = m.customersLost,
			waste = round(m.waste, 2),
		},
		waitingCustomers = ShopState.waitingCustomers,
		persistence = ShopState.persistence,
	}
end

-- Envois ------------------------------------------------------------------------------

function ShopState.Notify(player: Player?, text: string, kind: "info" | "success" | "warning" | "error")
	local target = player or ShopState.owner
	if target and target.Parent == Players then
		events.Notify:FireClient(target, text, kind)
	end
end

function ShopState.FireOwner(eventName: string, ...: any)
	local owner = ShopState.owner
	local ev = events[eventName]
	if owner and ev then
		ev:FireClient(owner, ...)
	end
end

function ShopState.Event(name: string): RemoteEvent
	return events[name]
end

return ShopState
