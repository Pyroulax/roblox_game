--!strict
-- Phases de la journée et horloge (spec V1 §2, V1.3 §4) :
-- Preparation -> Ouvert (plage 1) -> [Pause -> Ouvert (plage 2)] -> Fermeture -> Bilan -> NextDay.
-- Semaine : jour 1 = Time.FirstWeekday ; les jours sans plage (lundi) sont sautés automatiquement
-- mais comptent dans le calendrier (péremption, fin de mois).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)
local EconomyService = require(script.Parent.EconomyService)
local CustomerService = require(script.Parent.CustomerService)
local OrderService = require(script.Parent.OrderService)
local CleanlinessService = require(script.Parent.CleanlinessService)
local InspectionService = require(script.Parent.InspectionService)
local CateringService = require(script.Parent.CateringService)
local PaperworkService = require(script.Parent.PaperworkService)

local T = GameConfig.Time
local TICK = 0.25 -- s : boucle légère de l'horloge
local MINUTES_PER_SECOND = 60 / T.RealSecondsPerGameHour
local MAX_SKIPPED_DAYS = 7 -- garde-fou : jamais plus d'une semaine sautée d'un coup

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

-- Début d'une attente de départ des derniers clients (pause ou fermeture).
local function startClosingTimer()
	closingStartedAt = os.clock()
	closingDismissed = false
end

local function enterFermeture(endMinute: number)
	ShopState.clock = endMinute
	startClosingTimer()
	ShopState.SetPhase("Fermeture")
	ShopState.Notify(nil, Format.Clock(endMinute) .. " : la boutique ferme. Sers les derniers clients.", "info")
end

local function enterPause(endMinute: number, nextOpen: number)
	ShopState.clock = endMinute
	startClosingTimer()
	ShopState.SetPhase("Pause")
	ShopState.Notify(nil, Format.Clock(endMinute) .. " : pause de midi. Sers les derniers clients, puis rouvre à "
		.. Format.Clock(nextOpen) .. " avec la touche O.", "info")
end

local function update(dt: number)
	local phase = ShopState.phase
	local data = ShopState.data
	if not ShopState.owner or not data then
		return
	end
	if phase == "Ouvert" then
		local ranges = ShopState.OpenRanges(data.day)
		local range = ranges[ShopState.session]
		if not range then
			enterFermeture(ShopState.clock)
			return
		end
		ShopState.clock = math.min(range[2], ShopState.clock + dt * MINUTES_PER_SECOND)
		secondAccumulator += dt
		if secondAccumulator >= 1 then
			secondAccumulator -= 1
			ShopState.MarkDirty() -- horloge : un StateChanged par seconde
		end
		if ShopState.clock >= range[2] then
			local nextRange = ranges[ShopState.session + 1]
			if nextRange then
				enterPause(range[2], nextRange[1])
			else
				enterFermeture(range[2])
			end
		end
	elseif phase == "Fermeture" or phase == "Pause" then
		if phase == "Fermeture" and CustomerService.ActiveCount() == 0 and not OrderService.HasActiveOrder() then
			enterBilan()
		elseif not closingDismissed and os.clock() - closingStartedAt >= T.ClosingTimeoutSeconds then
			-- Ceux qui attendent encore (non servis) partent sans pénalité ; le client servi reste.
			closingDismissed = true
			CustomerService.DismissWaiting()
		end
	end
end

-- Fin d'un jour calendaire : fin de mois éventuelle. Retourne true en cas de faillite.
local function closeCalendarDay(day: number): boolean
	if ShopState.DayInMonth(day) == T.DaysPerMonth then
		return EconomyService.EndMonth(PaperworkService.LateFineFor(day)) -- V1.5 §5 : papiers en retard
	end
	return false
end

-- Passe au jour suivant (péremption, livraisons). Retourne (déchets, livraisons).
local function advanceCalendarDay(): (number, number)
	local data = ShopState.data :: ShopState.Data
	data.day += 1
	local waste = StockService.ExpireLots(data.day)
	local delivered = StockService.DeliverPending(data.day)
	return waste, delivered
end

-- Saute les jours fermés (lundi) à partir du jour courant. Retourne (faillite, déchets, livraisons).
local function skipClosedDays(player: Player?): (boolean, number, number)
	local data = ShopState.data
	local waste, delivered = 0, 0
	local guard = 0
	while data and ShopState.IsClosedDay(data.day) and guard < MAX_SKIPPED_DAYS do
		guard += 1
		ShopState.Notify(player, ShopState.WeekdayName(data.day) .. " : boutique fermée.", "info")
		if closeCalendarDay(data.day) then
			return true, waste, delivered
		end
		local w, d = advanceCalendarDay()
		waste += w
		delivered += d
	end
	return false, waste, delivered
end

-- Remote : StartDay() -> ok, message. Ouvre la boutique (préparation) ou la rouvre après la pause.
function TimeService.StartDay(player: Player): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	local ranges = ShopState.OpenRanges(data.day)
	if ShopState.phase == "Preparation" then
		local first = ranges[1]
		if not first then
			return false, ShopState.WeekdayName(data.day) .. " : boutique fermée."
		end
		ShopState.session = 1
		ShopState.clock = first[1]
		secondAccumulator = 0
		ShopState.SetPhase("Ouvert")
		InspectionService.OnDayOpened() -- V1.5 §4 : inspection éventuelle aujourd'hui
		return true, "La boutique est ouverte ! (" .. Format.Clock(first[1]) .. ")"
	elseif ShopState.phase == "Pause" then
		local nextRange = ranges[ShopState.session + 1]
		if not nextRange then
			return false, "Pas de réouverture aujourd'hui."
		end
		ShopState.session += 1
		ShopState.clock = nextRange[1]
		secondAccumulator = 0
		ShopState.SetPhase("Ouvert")
		return true, "La boutique rouvre ! (" .. Format.Clock(nextRange[1]) .. ")"
	end
	return false, "La boutique ne peut être ouverte qu'en préparation ou après la pause."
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

	if closeCalendarDay(data.day) then
		EconomyService.RequestSave()
		return true, "Faillite : l'argent est passé sous zéro."
	end

	ShopState.ResetToday()
	local waste, delivered = advanceCalendarDay()
	-- Lundi (jour sans plage) : sauté, mais compté (péremption, fin de mois).
	local bankrupt, w2, d2 = skipClosedDays(player)
	waste += w2
	delivered += d2
	if bankrupt then
		EconomyService.RequestSave()
		return true, "Faillite : l'argent est passé sous zéro."
	end

	-- V1.5 : ménage de nuit, offres traiteur du matin
	CleanlinessService.NightReset()
	CateringService.OnNewDay()
	ShopState.session = 0
	ShopState.clock = ShopState.FirstOpenMinute(data.day)
	ShopState.SetPhase("Preparation")
	ShopState.MarkDirty()
	EconomyService.RequestSave()

	if waste > 0 then
		ShopState.Notify(player, "Produits périmés jetés : " .. Format.Money(waste) .. " perdus.", "warning")
	end
	if delivered > 0 then
		ShopState.Notify(player, "Livraison arrivée : " .. delivered .. (if delivered > 1 then " références" else " référence") .. " en cartons devant la chambre froide, à ranger.", "success")
	end
	return true, ShopState.WeekdayName(data.day) .. " (jour " .. data.day .. ") : préparation."
end

function TimeService.Init()
	-- Une sauvegarde peut tomber sur un jour fermé (anciennes parties) : on le saute au chargement.
	ShopState.DataReplaced:Connect(function()
		local data = ShopState.data
		if not data or ShopState.phase ~= "Preparation" or not ShopState.IsClosedDay(data.day) then
			return
		end
		local bankrupt = skipClosedDays(ShopState.owner)
		if not bankrupt then
			ShopState.clock = ShopState.FirstOpenMinute(data.day)
			ShopState.MarkDirty()
			EconomyService.RequestSave()
		end
	end)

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
