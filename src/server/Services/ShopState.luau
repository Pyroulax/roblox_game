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
	-- V1.4 (schéma v2, DataService) : vitrine, cartons à ranger, ingrédients, employés
	displayLots: { [string]: { Lot } },
	toStoreLots: { [string]: { Lot } },
	ingredientLots: { [string]: { Lot } },
	employees: { [string]: { level: number, xp: number } },
}
export type Today = {
	revenue: number,
	tips: number,
	customersServed: number,
	customersLost: number,
	waste: number,
}
export type Phase = "Preparation" | "Ouvert" | "Pause" | "Fermeture" | "Bilan" | "Faillite"

local FLUSH_INTERVAL = 0.2 -- s : regroupement des StateChanged (≈ 5/s max)
local EPS = 1e-6
local DEFAULT_OPEN_MINUTE = 9 * 60 -- heure affichée hors partie (aucun jour chargé)

local ShopState = {}

ShopState.owner = nil :: Player?
ShopState.data = nil :: Data?
ShopState.persistence = false
ShopState.canSave = false -- false si le chargement a échoué : ne jamais écraser la sauvegarde
ShopState.phase = "Preparation" :: Phase
ShopState.clock = DEFAULT_OPEN_MINUTE
-- Plage d'ouverture en cours ou qui vient de se terminer (1 ou 2 ; 0 avant la 1re ouverture du jour).
ShopState.session = 0
ShopState.today = nil :: Today?
ShopState.waitingCustomers = 0

ShopState.PhaseChanged = Signal.new() -- (newPhase, oldPhase)
ShopState.OwnerChanged = Signal.new() -- (owner?)
ShopState.DataReplaced = Signal.new() -- () : chargement ou Restart

ShopState.Runtime = nil :: Folder?
-- V1.4 : fourni par EmployeeService (liste des employés pour le snapshot).
ShopState.EmployeesSnapshot = nil :: (() -> { any })?

local dirty = false
local events: { [string]: RemoteEvent } = {}

local function newToday(): Today
	return { revenue = 0, tips = 0, customersServed = 0, customersLost = 0, waste = 0 }
end

local function sortLots(lots: { Lot })
	table.sort(lots, function(a: Lot, b: Lot)
		return a.expiresDay < b.expiresDay
	end)
end

local function lotsTotal(lots: { Lot }?): number
	local total = 0
	for _, lot in lots or {} do
		total += lot.qty
	end
	if total < EPS then
		return 0
	end
	return total
end
ShopState.LotsTotal = lotsTotal

-- Améliorations (V1.5 §7) ----------------------------------------------------------------

function ShopState.HasUpgrade(id: string): boolean
	local data = ShopState.data
	local ups = data and (data :: any).upgrades
	return type(ups) == "table" and ups[id] == true
end

-- Produit des facteurs `key` des améliorations possédées (GameConfig.UpgradeEffects) ; 1 sans effet.
function ShopState.UpgradeFactor(key: string): number
	local data = ShopState.data
	local ups = data and (data :: any).upgrades
	local factor = 1
	if type(ups) == "table" then
		for id, owned in ups do
			local fx = owned == true and (GameConfig :: any).UpgradeEffects[id]
			if type(fx) == "table" and type(fx[key]) == "number" then
				factor *= fx[key]
			end
		end
	end
	return factor
end

-- Capacité de vitrine d'un produit (V1.4 §2, × vitrine agrandie V1.5), en unités de stock (kg ou pièces).
function ShopState.DisplayCapacity(p: Products.Product): number
	local base = if p.unit == "kg" then GameConfig.Display.CapacityKg else GameConfig.Display.CapacityPieces
	local cap = base * ShopState.UpgradeFactor("displayCapacity")
	return if p.unit == "kg" then cap else math.floor(cap + 1e-6)
end

-- Transfère `qty` d'une liste de lots vers une autre en FIFO, en gardant l'échéance d'origine.
-- Retourne la quantité réellement déplacée.
local function moveLots(from: { Lot }, to: { Lot }, qty: number): number
	sortLots(from)
	local moved = 0
	while qty - moved > EPS and #from > 0 do
		local lot = from[1]
		local take = math.floor(math.min(lot.qty, qty - moved) * 1e6 + 0.5) / 1e6
		if lot.qty - take <= EPS then
			table.remove(from, 1)
		else
			lot.qty = math.floor((lot.qty - take) * 1e6 + 0.5) / 1e6
		end
		table.insert(to, { qty = take, expiresDay = lot.expiresDay })
		moved += take
	end
	sortLots(to)
	return moved
end
ShopState.MoveLots = moveLots

local function sanitizeData(data: Data)
	-- garde-fous minimaux (le schéma est validé/migré par DataService)
	data.stockLots = data.stockLots or {}
	data.prices = data.prices or {}
	data.pendingDeliveries = data.pendingDeliveries or {}
	-- V1.4 : repli si DataService ne fournit pas encore le schéma v2 (même règle que la migration
	-- v1 -> v2 prévue : vitrine remplie à StartFillFraction de sa capacité depuis la réserve, FIFO).
	local fillDisplay = type(data.displayLots) ~= "table"
	data.displayLots = if type(data.displayLots) == "table" then data.displayLots else {}
	data.toStoreLots = if type(data.toStoreLots) == "table" then data.toStoreLots else {}
	data.ingredientLots = if type(data.ingredientLots) == "table" then data.ingredientLots else {}
	data.employees = if type(data.employees) == "table" then data.employees else {}
	for _, p in Products.List do
		data.stockLots[p.id] = data.stockLots[p.id] or {}
		data.displayLots[p.id] = data.displayLots[p.id] or {}
		if type(data.prices[p.id]) ~= "number" then
			data.prices[p.id] = p.sellPrice
		end
		sortLots(data.stockLots[p.id])
		sortLots(data.displayLots[p.id])
		if fillDisplay then
			local target = ShopState.DisplayCapacity(p) * GameConfig.Display.StartFillFraction
			if p.unit ~= "kg" then
				target = math.floor(target)
			end
			moveLots(data.stockLots[p.id], data.displayLots[p.id], math.min(target, lotsTotal(data.stockLots[p.id])))
		end
	end
	for _, ing in Products.Ingredients do
		data.ingredientLots[ing.id] = data.ingredientLots[ing.id] or {}
		sortLots(data.ingredientLots[ing.id])
	end
	for id, lots in data.toStoreLots do
		if type(lots) ~= "table" then
			data.toStoreLots[id] = nil
		end
	end

	-- V1.5 (schéma v3, DataService) : repli si un champ manque.
	local d = data :: any
	local LB = GameConfig :: any
	d.cleanliness = if type(d.cleanliness) == "number" then math.clamp(d.cleanliness, 0, 100) else LB.Cleanliness.Start
	local ups = {}
	if type(d.upgrades) == "table" then
		for _, u in LB.Upgrades do
			if d.upgrades[u.id] == true then
				ups[u.id] = true
			end
		end
	end
	d.upgrades = ups
	if type(d.reviews) ~= "table" then
		d.reviews = { recent = {}, total = 0, count = 0 }
	end
	d.reviews.recent = if type(d.reviews.recent) == "table" then d.reviews.recent else {}
	d.reviews.total = tonumber(d.reviews.total) or 0
	d.reviews.count = tonumber(d.reviews.count) or 0
	if type(d.catering) ~= "table" then
		d.catering = { offers = {}, active = {}, nextId = 1 }
	end
	d.catering.offers = if type(d.catering.offers) == "table" then d.catering.offers else {}
	d.catering.active = if type(d.catering.active) == "table" then d.catering.active else {}
	d.catering.nextId = tonumber(d.catering.nextId) or 1
	if type(d.paperwork) ~= "table" then
		d.paperwork = { monthDone = 0 }
	end
	d.paperwork.monthDone = tonumber(d.paperwork.monthDone) or 0
	if type(d.inspection) ~= "table" then
		d.inspection = { lastMonth = 0 }
	end
	d.inspection.lastMonth = tonumber(d.inspection.lastMonth) or 0
	if type(d.month) == "table" then
		d.month.inspectionFines = tonumber(d.month.inspectionFines) or 0
		d.month.paperworkFines = tonumber(d.month.paperworkFines) or 0
		d.month.cateringRevenue = tonumber(d.month.cateringRevenue) or 0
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
	for _, sub in { "Stations", "Customers", "Display", "Employees", "Dirt", "Decor", "Catering", "Visitors" } do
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
	ShopState.clock = ShopState.FirstOpenMinute(data.day)
	ShopState.session = 0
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
	ShopState.clock = DEFAULT_OPEN_MINUTE
	ShopState.session = 0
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
	ShopState.clock = ShopState.FirstOpenMinute(data.day)
	ShopState.session = 0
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

-- Phases où l'on sert les clients présents (V1.3 : la pause de midi en fait partie).
function ShopState.IsServicePhase(): boolean
	local phase = ShopState.phase
	return phase == "Ouvert" or phase == "Pause" or phase == "Fermeture"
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

-- Semaine et horaires (spec V1.3 §4) ------------------------------------------------
-- 1 = lundi … 7 = dimanche ; le jour 1 de la partie est Time.FirstWeekday.
function ShopState.Weekday(day: number): number
	return ((GameConfig.Time.FirstWeekday - 1 + day - 1) % 7) + 1
end

function ShopState.WeekdayName(day: number): string
	return GameConfig.Time.WeekdayNames[ShopState.Weekday(day)] or ""
end

-- Plages d'ouverture du jour : { {début, fin}, … } en minutes (vide = fermé).
function ShopState.OpenRanges(day: number): { { number } }
	return GameConfig.Time.Schedule[ShopState.Weekday(day)] or {}
end

function ShopState.IsClosedDay(day: number): boolean
	return #ShopState.OpenRanges(day) == 0
end

function ShopState.FirstOpenMinute(day: number): number
	local first = ShopState.OpenRanges(day)[1]
	return if first then first[1] else DEFAULT_OPEN_MINUTE
end

-- Plage en cours (phase Ouvert) : { début, fin } ou nil.
function ShopState.CurrentRange(): { number }?
	local data = ShopState.data
	if not data or ShopState.phase ~= "Ouvert" or ShopState.session < 1 then
		return nil
	end
	return ShopState.OpenRanges(data.day)[ShopState.session]
end

-- Heure de la prochaine ouverture du jour (préparation : 1re plage ; pause : plage suivante).
function ShopState.NextOpenMinute(): number?
	local data = ShopState.data
	if not data then
		return nil
	end
	local ranges = ShopState.OpenRanges(data.day)
	if ShopState.phase == "Preparation" then
		return if ranges[1] then ranges[1][1] else nil
	elseif ShopState.phase == "Pause" then
		local nextRange = ranges[ShopState.session + 1]
		return if nextRange then nextRange[1] else nil
	end
	return nil
end

-- De nouveaux clients peuvent-ils encore arriver ? (pas dans les dernières minutes d'une plage)
function ShopState.CustomersMayArrive(): boolean
	local range = ShopState.CurrentRange()
	return range ~= nil and ShopState.clock < range[2] - GameConfig.Time.LastCustomerMarginMinutes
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

-- V1.4 : quantité en vitrine, en cartons à ranger, et kits d'ingrédients en réserve.
function ShopState.DisplayTotal(productId: string): number
	local data = ShopState.data
	return if data and data.displayLots then lotsTotal(data.displayLots[productId]) else 0
end

function ShopState.ToStoreTotal(id: string): number
	local data = ShopState.data
	return if data and data.toStoreLots then lotsTotal(data.toStoreLots[id]) else 0
end

function ShopState.IngredientTotal(id: string): number
	local data = ShopState.data
	return if data and data.ingredientLots then lotsTotal(data.ingredientLots[id]) else 0
end

-- Vrai s'il reste des cartons de livraison à ranger.
function ShopState.HasToStore(): boolean
	local data = ShopState.data
	if not data or not data.toStoreLots then
		return false
	end
	for _, lots in data.toStoreLots do
		if lotsTotal(lots) > 0 then
			return true
		end
	end
	return false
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
	for _, lot in (data.displayLots and data.displayLots[productId]) or {} do -- V1.4 : vitrine comprise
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
	local display, displayCapacity, toStore, ingredients = {}, {}, {}, {}
	local stock, expiring, prices, pending = {}, {}, {}, {}
	for _, p in Products.List do
		stock[p.id] = round(ShopState.StockTotal(p.id), 3)
		display[p.id] = round(ShopState.DisplayTotal(p.id), 3)
		displayCapacity[p.id] = ShopState.DisplayCapacity(p)
		expiring[p.id] = round(ShopState.ExpiringTonight(p.id), 3)
		prices[p.id] = data.prices[p.id] or p.sellPrice
		pending[p.id] = data.pendingDeliveries[p.id] or 0
	end
	for _, ing in Products.Ingredients do
		ingredients[ing.id] = round(ShopState.IngredientTotal(ing.id), 3)
		pending[ing.id] = data.pendingDeliveries[ing.id] or 0
	end
	for id, lots in data.toStoreLots do
		local q = lotsTotal(lots)
		if q > 0 then
			toStore[id] = round(q, 3)
		end
	end
	local salaries, rent = ShopState.MonthlyCosts()
	local m = data.month
	local openRanges = {}
	for _, r in ShopState.OpenRanges(data.day) do
		table.insert(openRanges, { r[1], r[2] })
	end
	return {
		phase = ShopState.phase,
		day = data.day,
		dayInMonth = ShopState.DayInMonth(data.day),
		month = ShopState.MonthNumber(data.day),
		daysPerMonth = GameConfig.Time.DaysPerMonth,
		clock = math.floor(ShopState.clock),
		-- V1.3 §4 : semaine et horaires
		weekday = ShopState.Weekday(data.day),
		weekdayName = ShopState.WeekdayName(data.day),
		session = if ShopState.phase == "Ouvert" then ShopState.session else 0,
		nextOpenMinute = ShopState.NextOpenMinute(),
		openRanges = openRanges,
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
			-- V1.5
			inspectionFines = round((m :: any).inspectionFines or 0, 2),
			paperworkFines = round((m :: any).paperworkFines or 0, 2),
			cateringRevenue = round((m :: any).cateringRevenue or 0, 2),
		},
		-- V1.5 (Lot B) : note, propreté, papiers, traiteur, améliorations
		rating = ShopState.Rating(),
		cleanliness = round((data :: any).cleanliness or 100, 1),
		paperwork = {
			available = ShopState.PaperworkAvailable(),
			done = ShopState.PaperworkDone(),
		},
		catering = ShopState.CateringView(),
		upgrades = table.clone((data :: any).upgrades or {}),
		-- V1.4 : vitrine, cartons, ingrédients, employés
		display = display,
		displayCapacity = displayCapacity,
		toStore = toStore,
		ingredients = ingredients,
		employees = if ShopState.EmployeesSnapshot then ShopState.EmployeesSnapshot() else {},
		waitingCustomers = ShopState.waitingCustomers,
		persistence = ShopState.persistence,
	}
end

-- V1.5 : vues partagées (snapshot) ------------------------------------------------------

-- Note moyenne des derniers avis (Reviews.RecentCount).
function ShopState.Rating(): { average: number, count: number }
	local data = ShopState.data
	local reviews = data and (data :: any).reviews
	if type(reviews) ~= "table" or type(reviews.recent) ~= "table" or #reviews.recent == 0 then
		return { average = 0, count = if type(reviews) == "table" then (reviews.count or 0) else 0 }
	end
	local sum = 0
	for _, s in reviews.recent do
		sum += tonumber(s) or 0
	end
	return { average = round(sum / #reviews.recent, 2), count = reviews.count or #reviews.recent }
end

function ShopState.PaperworkAvailable(): boolean
	local data = ShopState.data
	if not data or ShopState.phase == "Faillite" then
		return false
	end
	return ShopState.DayInMonth(data.day) >= (GameConfig :: any).Paperwork.AvailableFromDayInMonth
end

function ShopState.PaperworkDone(): boolean
	local data = ShopState.data
	local pw = data and (data :: any).paperwork
	return type(pw) == "table" and pw.monthDone == ShopState.MonthNumber((data :: Data).day)
end

local function cateringEntry(o: any, withStatus: boolean): { [string]: any }
	local items = {}
	for id, qty in o.items or {} do
		items[id] = qty
	end
	local e: { [string]: any } = {
		id = o.id,
		name = o.name,
		items = items,
		price = o.price,
		deadlineDay = o.deadlineDay,
		deadlineMinute = o.deadlineMinute,
	}
	if withStatus then
		e.status = o.status
	end
	return e
end

function ShopState.CateringView(): { offers: { any }, active: { any } }
	local data = ShopState.data
	local c = data and (data :: any).catering
	local view = { offers = {}, active = {} }
	if type(c) == "table" then
		for _, o in c.offers or {} do
			table.insert(view.offers, cateringEntry(o, false))
		end
		for _, o in c.active or {} do
			table.insert(view.active, cateringEntry(o, true))
		end
	end
	return view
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
