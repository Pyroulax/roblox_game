--!strict
-- Revenus, réputation, fin de mois, faillite, Restart, sauvegarde ponctuelle (spec §2, §4).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)
local DataService = require(script.Parent.DataService) :: any

local EconomyService = {}

local round = ShopState.Round

-- Sauvegarde asynchrone des données du propriétaire (si la sauvegarde est autorisée).
function EconomyService.RequestSave()
	local owner = ShopState.owner
	local data = ShopState.data
	if not owner or not data or not ShopState.canSave then
		return
	end
	task.spawn(function()
		local ok, result = pcall(DataService.SaveAsync, owner, data)
		if not ok then
			warn("[EconomyService] SaveAsync a échoué :", result)
		end
	end)
end

function EconomyService.RecordSale(total: number, tip: number)
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return
	end
	total = round(total, 2)
	tip = round(tip, 2)
	data.money = round(data.money + total + tip, 2)
	today.revenue += total
	today.tips += tip
	today.customersServed += 1
	data.month.revenue += total
	data.month.tips += tip
	data.month.customersServed += 1
	data.totals.revenue += total
	data.totals.customersServed += 1
	ShopState.MarkDirty()
end

function EconomyService.RecordLost()
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return
	end
	today.customersLost += 1
	data.month.customersLost += 1
	data.totals.customersLost += 1
	ShopState.MarkDirty()
end

function EconomyService.AddReputation(delta: number)
	local data = ShopState.data
	if not data then
		return
	end
	data.reputation = math.clamp(round(data.reputation + delta, 2), 0, 100)
	ShopState.MarkDirty()
end

-- Fin de mois : paie salaires, loyer, factures fournisseurs ; envoie MonthReport.
-- Retourne true si le commerce est en faillite (argent < 0 après paiement).
function EconomyService.EndMonth(): boolean
	local data = ShopState.data
	if not data then
		return false
	end
	local salaries, rent = ShopState.MonthlyCosts()
	local supplierBill = round(data.supplierBill, 2)
	local totalPaid = round(salaries + rent + supplierBill, 2)
	local monthNumber = ShopState.MonthNumber(data.day)
	local revenue = round(data.month.revenue, 2)

	data.money = round(data.money - totalPaid, 2)
	ShopState.FireOwner("MonthReport", {
		month = monthNumber,
		salaries = salaries,
		rent = rent,
		supplierBill = supplierBill,
		totalPaid = totalPaid,
		revenue = revenue,
		money = data.money,
	})

	data.supplierBill = 0
	data.month = { revenue = 0, supplierCosts = 0, tips = 0, customersServed = 0, customersLost = 0, waste = 0 }
	ShopState.MarkDirty()

	if data.money < 0 then
		ShopState.SetPhase("Faillite")
		ShopState.FireOwner("GameOver", { month = monthNumber, money = data.money })
		return true
	end
	ShopState.Notify(nil, "Fin du mois : " .. Format.Money(totalPaid) .. " payés.", "info")
	return false
end

-- Remote : Restart() -> ok, message (seulement en faillite)
function EconomyService.Restart(player: Player): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase ~= "Faillite" then
		return false, "La partie ne peut être recommencée qu'après une faillite."
	end
	local bankruptcies = (data.totals and data.totals.bankruptcies or 0) + 1
	local fresh = DataService.NewDefault()
	fresh.totals.bankruptcies = bankruptcies
	ShopState.ReplaceData(fresh)
	ShopState.SetPhase("Preparation")
	StockService.NotifyChanged()
	EconomyService.RequestSave()
	return true, "Nouvelle partie : " .. Format.Money(fresh.money) .. " en caisse. Bonne chance !"
end

return EconomyService
