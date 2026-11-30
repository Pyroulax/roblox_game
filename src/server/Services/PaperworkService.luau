--!strict
-- Papiers mensuels (spec V1.5 Lot B §5) : questions générées depuis les vrais chiffres du mois,
-- bonnes réponses gardées côté serveur, amende par erreur, amende de retard en fin de mois.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local EconomyService = require(script.Parent.EconomyService)

local CFG = (GameConfig :: any).Paperwork

local PaperworkService = {}

type Question = { text: string, choices: { string }, correct: number }
-- Questionnaire en cours (un seul patron) : régénéré si le mois change.
local current: { month: number, questions: { Question } }? = nil
local rng = Random.new()

-- Deux leurres distincts à ±15–40 % de la bonne valeur (entiers pour les comptes).
local function decoys(value: number, integer: boolean, fallback: number): { number }
	local out: { number } = {}
	local tries = 0
	while #out < 2 and tries < 50 do
		tries += 1
		local base = if math.abs(value) < 1e-6 then fallback else value
		local sign = if (#out == 0) == (rng:NextNumber() < 0.5) then 1 else -1
		local v = base * (1 + sign * rng:NextNumber(0.15, 0.4))
		v = if integer then math.max(0, math.floor(v + 0.5)) else math.max(0, math.floor(v + 0.5))
		local distinct = math.abs(v - value) >= (if integer then 1 else 1) and (out[1] == nil or math.abs(v - out[1]) >= 1)
		if distinct then
			table.insert(out, v)
		end
	end
	while #out < 2 do
		table.insert(out, math.floor(value + (#out + 1) * (if integer then 2 else 25) + 0.5))
	end
	return out
end

local function makeQuestion(text: string, value: number, integer: boolean, fallback: number): Question
	local correctValue = math.floor(value + 0.5) -- montants arrondis à l'euro
	local values = { correctValue }
	for _, v in decoys(correctValue, integer, fallback) do
		table.insert(values, v)
	end
	-- mélange
	local order = { 1, 2, 3 }
	for i = 3, 2, -1 do
		local j = rng:NextInteger(1, i)
		order[i], order[j] = order[j], order[i]
	end
	local choices, correct = {}, 1
	for pos, idx in order do
		local v = values[idx]
		-- Montants arrondis à l'euro : affichés sans centimes (« 38 € » et non « 38,00 € », qui ne
		-- correspondrait pas au chiffre exact de l'onglet Comptes, ex. 37,81 €).
		table.insert(choices, if integer then tostring(v) else (string.gsub(Format.Money(v), ",00 ", " ")))
		if idx == 1 then
			correct = pos
		end
	end
	return { text = text, choices = choices, correct = correct }
end

-- Chiffres du mois en cours jusqu'à hier (le mois moins la journée en cours).
local function generate(): { Question }
	local data = ShopState.data :: ShopState.Data
	local today = ShopState.today
	local m = data.month
	local tRevenue = if today then today.revenue else 0
	local tServed = if today then today.customersServed else 0
	local tTips = if today then today.tips else 0
	local pool: { Question } = {
		makeQuestion("Chiffre d'affaires du mois jusqu'à hier (arrondi à l'euro) ?", math.max(0, m.revenue - tRevenue), false, 400),
		makeQuestion("Nombre de clients servis ce mois-ci (jusqu'à hier) ?", math.max(0, m.customersServed - tServed), true, 12),
		makeQuestion("Montant des achats fournisseur ce mois-ci (arrondi à l'euro) ?", math.max(0, m.supplierCosts), false, 300),
		makeQuestion("Pourboires reçus ce mois-ci, jusqu'à hier (arrondi à l'euro) ?", math.max(0, m.tips - tTips), false, 30),
		makeQuestion("Valeur des produits périmés jetés ce mois-ci (arrondi à l'euro) ?", math.max(0, m.waste), false, 40),
	}
	-- Les 3 premières (CA, clients, achats) sont toujours posées ; les autres complètent si Questions > 3.
	local out: { Question } = {}
	for i = 1, math.min(CFG.Questions, #pool) do
		table.insert(out, pool[i])
	end
	return out
end

local function monthNow(): number
	local data = ShopState.data
	return if data then ShopState.MonthNumber(data.day) else 0
end

-- Remote : GetPaperwork() -> true, { questions = { { text, choices } }, month } | false, message
function PaperworkService.GetPaperwork(player: Player): (boolean, any)
	if not ShopState.IsOwner(player) or not ShopState.data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase == "Faillite" then
		return false, "Impossible : le commerce est en faillite."
	end
	if not ShopState.PaperworkAvailable() then
		return false, "Les papiers du mois seront disponibles à partir du jour " .. CFG.AvailableFromDayInMonth .. " du mois."
	end
	if ShopState.PaperworkDone() then
		return false, "Les papiers de ce mois sont déjà faits."
	end
	local month = monthNow()
	local form = current
	if not form or form.month ~= month then
		form = { month = month, questions = generate() }
		current = form
	end
	local view = {}
	for _, q in (form :: any).questions do
		table.insert(view, { text = q.text, choices = table.clone(q.choices) })
	end
	return true, { questions = view, month = month }
end

-- Remote : SubmitPaperwork({ [questionIndex] = choiceIndex }) -> ok, message
function PaperworkService.SubmitPaperwork(player: Player, answers: any): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase == "Faillite" then
		return false, "Impossible : le commerce est en faillite."
	end
	if ShopState.PaperworkDone() then
		return false, "Les papiers de ce mois sont déjà faits."
	end
	local form = current
	if not form or form.month ~= monthNow() then
		return false, "Ouvre d'abord le formulaire du mois."
	end
	if type(answers) ~= "table" then
		return false, "Réponses invalides."
	end
	local errors = 0
	for i, q in form.questions do
		local a = answers[i]
		if type(a) ~= "number" or a ~= q.correct then
			errors += 1
		end
	end
	local d = data :: any
	d.paperwork = d.paperwork or {}
	d.paperwork.monthDone = form.month
	current = nil
	local fine = errors * CFG.ErrorFine
	if fine > 0 then
		EconomyService.Fine(fine, "paperworkFines")
	end
	ShopState.MarkDirty()
	EconomyService.RequestSave()
	local text = if errors == 0
		then "Papiers envoyés : tout est juste !"
		else "Papiers envoyés : " .. errors .. " erreur" .. (if errors > 1 then "s" else "") .. ", amende de " .. Format.Money(fine) .. "."
	ShopState.Notify(player, text, if errors == 0 then "success" else "warning")
	return true, text
end

-- Fin de mois : amende de retard si les papiers du mois `day` ne sont pas faits.
function PaperworkService.LateFineFor(day: number): number
	local data = ShopState.data
	if not data then
		return 0
	end
	local pw = (data :: any).paperwork
	if type(pw) == "table" and pw.monthDone == ShopState.MonthNumber(day) then
		return 0
	end
	ShopState.Notify(nil, "Papiers du mois non faits : amende de " .. Format.Money(CFG.LateFine) .. ".", "warning")
	return CFG.LateFine
end

function PaperworkService.Init()
	ShopState.DataReplaced:Connect(function()
		current = nil
	end)
end

return PaperworkService
