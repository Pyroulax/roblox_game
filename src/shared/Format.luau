--!strict
-- Formatage français : argent, quantités, heure.

local Format = {}

local function groupThousands(intPart: string): string
	local out = intPart:reverse():gsub("(%d%d%d)", "%1 "):reverse()
	return (out:gsub("^ ", ""))
end

-- 1234.5 -> "1 234,50 €"
function Format.Money(amount: number): string
	local negative = amount < 0
	local cents = math.floor(math.abs(amount) * 100 + 0.5)
	local euros = math.floor(cents / 100)
	local rest = cents % 100
	local s = groupThousands(tostring(euros)) .. "," .. string.format("%02d", rest) .. " €"
	return negative and ("-" .. s) or s
end

-- Quantité de commande : grammes pour "kg", pièces sinon.
function Format.Quantity(unit: string, qty: number): string
	if unit == "kg" then
		if qty >= 1000 then
			return (string.format("%.2f", qty / 1000):gsub("%.", ",")) .. " kg"
		end
		return string.format("%d g", math.floor(qty + 0.5))
	end
	return string.format("%d pièce%s", qty, qty > 1 and "s" or "")
end

-- Quantité de stock : kg (décimal) ou pièces.
function Format.Stock(unit: string, qty: number): string
	if unit == "kg" then
		return (string.format("%.2f", qty):gsub("%.", ",")) .. " kg"
	end
	return string.format("%d", math.floor(qty + 0.5))
end

-- Poids pour un écran de balance : 350 -> "0,350 kg".
function Format.Weight(grams: number): string
	local kg = math.max(0, grams) / 1000
	return (string.format("%.3f", kg):gsub("%.", ",")) .. " kg"
end

-- Prix unitaire : "35,00 €/kg" ou "3,50 €/pièce".
function Format.UnitPrice(unit: string, price: number): string
	return Format.Money(price) .. (unit == "kg" and "/kg" or "/pièce")
end

-- Minutes depuis minuit -> "08h30".
function Format.Clock(minutes: number): string
	local m = math.floor(minutes)
	return string.format("%02dh%02d", math.floor(m / 60) % 24, m % 60)
end

return Format
