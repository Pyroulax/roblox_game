--!strict
-- Revenus, réputation, fin de mois, faillite, Restart, sauvegarde ponctuelle (spec §2, §4).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared.Format)
local GameConfig = require(Shared.Config.GameConfig)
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

-- V1.5 : les GAINS sont × décoration (reputationGain) et ÷ 2 si la boutique est sale (Cleanliness.DirtyThreshold).
-- raw = true : valeur appliquée telle quelle (bonus d'achat, inspection, amendes...).
function EconomyService.AddReputation(delta: number, raw: boolean?)
	local data = ShopState.data
	if not data then
		return
	end
	if delta > 0 and not raw then
		delta *= ShopState.UpgradeFactor("reputationGain")
		local clean = (data :: any).cleanliness
		if type(clean) == "number" and clean < (GameConfig :: any).Cleanliness.DirtyThreshold then
			delta *= 0.5
		end
	end
	data.reputation = math.clamp(round(data.reputation + delta, 2), 0, 100)
	ShopState.MarkDirty()
end

-- Fin de mois : paie salaires, loyer, factures fournisseurs ; envoie MonthReport.
-- Retourne true si le commerce est en faillite (argent < 0 après paiement).
-- paperworkLateFine (V1.5 §5) : amende des papiers non faits, payée avec les charges.
function EconomyService.EndMonth(paperworkLateFine: number?): boolean
	local data = ShopState.data
	if not data then
		return false
	end
	local salaries, rent = ShopState.MonthlyCosts()
	local supplierBill = round(data.supplierBill, 2)
	local lateFine = round(math.max(0, paperworkLateFine or 0), 2)
	local totalPaid = round(salaries + rent + supplierBill + lateFine, 2)
	local m = data.month :: any
	local inspectionFines = round(m.inspectionFines or 0, 2)
	local paperworkFines = round((m.paperworkFines or 0) + lateFine, 2)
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
		-- V1.5 : amendes du mois (inspection déjà débitée ; papiers : erreurs déjà débitées + retard ci-dessus)
		inspectionFines = inspectionFines,
		paperworkFines = paperworkFines,
		paperworkLateFine = lateFine,
		paperworkFine = paperworkFines, -- alias attendu par l'UI (erreurs + retard)
		cateringRevenue = round(m.cateringRevenue or 0, 2),
	})

	data.supplierBill = 0
	data.month = { revenue = 0, supplierCosts = 0, tips = 0, customersServed = 0, customersLost = 0, waste = 0 }
	local fresh = data.month :: any
	fresh.inspectionFines, fresh.paperworkFines, fresh.cateringRevenue = 0, 0, 0
	ShopState.MarkDirty()

	if data.money < 0 then
		ShopState.SetPhase("Faillite")
		ShopState.FireOwner("GameOver", { month = monthNumber, money = data.money })
		return true
	end
	ShopState.Notify(nil, "Fin du mois : " .. Format.Money(totalPaid) .. " payés.", "info")
	return false
end

-- V1.5 : amende (inspection, papiers) débitée tout de suite et comptée dans le mois (`field`).
function EconomyService.Fine(amount: number, field: string)
	local data = ShopState.data
	if not data or amount <= 0 then
		return
	end
	amount = round(amount, 2)
	data.money = round(data.money - amount, 2)
	local m = data.month :: any
	m[field] = round((m[field] or 0) + amount, 2)
	ShopState.MarkDirty()
end

-- V1.5 : commande traiteur livrée (chiffre d'affaires, sans client compté).
function EconomyService.RecordCatering(amount: number)
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return
	end
	amount = round(amount, 2)
	data.money = round(data.money + amount, 2)
	today.revenue += amount
	data.month.revenue += amount
	local m = data.month :: any
	m.cateringRevenue = round((m.cateringRevenue or 0) + amount, 2)
	data.totals.revenue += amount
	ShopState.MarkDirty()
end

-- V1.5 : achat (amélioration) débité tout de suite. false si l'argent manque.
function EconomyService.Spend(amount: number): boolean
	local data = ShopState.data
	if not data or data.money + 1e-6 < amount then
		return false
	end
	data.money = round(data.money - amount, 2)
	ShopState.MarkDirty()
	return true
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
