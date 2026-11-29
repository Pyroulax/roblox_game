--!strict
-- Phases de la journée et horloge (spec §2) : Preparation -> Ouvert -> Fermeture -> Bilan -> NextDay.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)
local EconomyService = require(script.Parent.EconomyService)
local CustomerService = require(script.Parent.CustomerService)
local OrderService = require(script.Parent.OrderService)

local T = GameConfig.Time
local TICK = 0.25 -- s : boucle légère de l'horloge
local MINUTES_PER_SECOND = (T.CloseMinute - T.OpenMinute) / T.RealSecondsPerDay

local TimeService = {}

local closingStartedAt = 0
local closingDismissed = false
local secondAccumulator = 0

local function enterBilan()
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return
	end
	ShopState.SetPhase("Bilan")
	data.totals.daysPlayed += 1
	ShopState.FireOwner("DayReport", {
		day = data.day,
		revenue = ShopState.Round(today.revenue, 2),
		tips = ShopState.Round(today.tips, 2),
		customersServed = today.customersServed,
		customersLost = today.customersLost,
		waste = ShopState.Round(today.waste, 2),
		money = ShopState.Round(data.money, 2),
	})
end

local function enterFermeture()
	ShopState.clock = T.CloseMinute
	closingStartedAt = os.clock()
	closingDismissed = false
	ShopState.SetPhase("Fermeture")
	ShopState.Notify(nil, "19h00 : la boutique ferme. Servez les derniers clients.", "info")
end

local function update(dt: number)
	local phase = ShopState.phase
	if not ShopState.owner then
		return
	end
	if phase == "Ouvert" then
		ShopState.clock = math.min(T.CloseMinute, ShopState.clock + dt * MINUTES_PER_SECOND)
		secondAccumulator += dt
		if secondAccumulator >= 1 then
			secondAccumulator -= 1
			ShopState.MarkDirty() -- horloge : un StateChanged par seconde
		end
		if ShopState.clock >= T.CloseMinute then
			enterFermeture()
		end
	elseif phase == "Fermeture" then
		if CustomerService.ActiveCount() == 0 and not OrderService.HasActiveOrder() then
			enterBilan()
		elseif not closingDismissed and os.clock() - closingStartedAt >= T.ClosingTimeoutSeconds then
			closingDismissed = true
			CustomerService.DismissWaiting()
		end
	end
end

-- Remote : StartDay() -> ok, message
function TimeService.StartDay(player: Player): (boolean, string)
	if not ShopState.IsOwner(player) then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase ~= "Preparation" then
		return false, "La boutique ne peut être ouverte qu'en préparation."
	end
	ShopState.clock = T.OpenMinute
	secondAccumulator = 0
	ShopState.SetPhase("Ouvert")
	return true, "La boutique est ouverte ! (" .. Format.Clock(T.OpenMinute) .. ")"
end

-- Remote : NextDay() -> ok, message
function TimeService.NextDay(player: Player): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase ~= "Bilan" then
		return false, "Termine d'abord la journée."
	end

	if ShopState.DayInMonth(data.day) == T.DaysPerMonth then
		local bankrupt = EconomyService.EndMonth()
		if bankrupt then
			EconomyService.RequestSave()
			return true, "Faillite : l'argent est passé sous zéro."
		end
	end

	ShopState.ResetToday()
	data.day += 1
	local waste = StockService.ExpireLots(data.day)
	local delivered = StockService.DeliverPending(data.day)
	ShopState.clock = T.OpenMinute
	ShopState.SetPhase("Preparation")
	ShopState.MarkDirty()
	EconomyService.RequestSave()

	if waste > 0 then
		ShopState.Notify(player, "Produits périmés jetés : " .. Format.Money(waste) .. " perdus.", "warning")
	end
	if delivered > 0 then
		ShopState.Notify(player, "Livraison reçue : " .. delivered .. " produit(s) en stock.", "success")
	end
	return true, "Jour " .. data.day .. " : préparation."
end

function TimeService.Init()
	task.spawn(function()
		local last = os.clock()
		while true do
			task.wait(TICK)
			local now = os.clock()
			local dt = now - last
			last = now
			local ok, err = pcall(update, dt)
			if not ok then
				warn("[TimeService] update :", err)
			end
		end
	end)
end

return TimeService
