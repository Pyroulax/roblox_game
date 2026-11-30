--!strict
-- Onglet « Boutique » de la tablette (V1.5) : améliorations achetées une fois (GameConfig.Upgrades).
-- Affiche nom, description, prix ; « Acheter » -> BuyUpgrade(id) ; le serveur valide (argent, phase, déjà acheté).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript) :: any

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

export type Tab = {
	refresh: () -> (),
	onHide: () -> (),
}

local TabUpgrades = {}

function TabUpgrades.new(page: Frame, kit: any): Tab
	local ctx = kit.ctx
	local list: ScrollingFrame = kit.makeScroll(page, 0)
	local upgrades = if type(GameConfig.Upgrades) == "table" then GameConfig.Upgrades else {}

	Theme.label({
		Text = "Améliorations achetées une fois pour toutes, payées immédiatement.",
		TextColor3 = C.Inox,
		TextSize = 14,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 0,
		Parent = list,
	})
	if #upgrades == 0 then
		Theme.label({
			Text = "Aucune amélioration disponible.",
			TextColor3 = C.Inox,
			TextSize = 15,
			Size = UDim2.new(1, 0, 0, 30),
			LayoutOrder = 1,
			Parent = list,
		})
	end

	type Row = { id: string, price: number, priceLabel: TextLabel, button: TextButton, frame: Frame }
	local rows: { Row } = {}

	for i, u in upgrades do
		if type(u) == "table" and type(u.id) == "string" then
			local frame: Frame = Theme.make("Frame", {
				Name = "Upgrade_" .. u.id,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundColor3 = C.Card,
				LayoutOrder = i,
				Parent = list,
			})
			Theme.corner(frame, 10)
			Theme.padding(frame, 8, 10)
			Theme.make("UISizeConstraint", { MinSize = Vector2.new(0, 64), Parent = frame })
			local info: Frame = Theme.make("Frame", {
				Size = UDim2.new(1, -150, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				Parent = frame,
			})
			Theme.vlist(info, 2)
			Theme.label({
				Text = if type(u.name) == "string" then u.name else u.id,
				FontFace = Theme.Font.Bold,
				TextSize = 17,
				TextWrapped = true,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				LayoutOrder = 1,
				Parent = info,
			})
			Theme.label({
				Text = if type(u.desc) == "string" then u.desc else "",
				TextColor3 = C.Inox,
				TextSize = 14,
				TextWrapped = true,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				LayoutOrder = 2,
				Parent = info,
			})
			local price = Theme.num(u.price, 0)
			local priceLabel = Theme.label({
				Text = Format.Money(price),
				FontFace = Theme.Font.Heavy,
				TextColor3 = C.Anis,
				TextSize = 16,
				Size = UDim2.new(1, 0, 0, 20),
				LayoutOrder = 3,
				Parent = info,
			})
			local button = Theme.button("Acheter", "primary", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.fromScale(1, 0.5),
				Size = UDim2.fromOffset(140, 48),
				Parent = frame,
			})
			local id: string = u.id
			Theme.onClick(button, function()
				ctx.request("BuyUpgrade", id)
			end)
			table.insert(rows, { id = id, price = price, priceLabel = priceLabel, button = button, frame = frame })
		end
	end

	local function refresh()
		local s = kit.getState()
		if not s then
			return
		end
		local owned = if type(s.upgrades) == "table" then s.upgrades else {}
		local money = Theme.num(s.money, 0)
		local canBuyPhase = s.phase ~= "Faillite"
		for _, r in rows do
			if owned[r.id] == true then
				r.button.Text = "Acheté ✓"
				r.button.BackgroundColor3 = C.Card
				r.button.TextColor3 = C.Anis
				Theme.setEnabled(r.button, false)
				r.priceLabel.Text = "Installée"
				r.priceLabel.TextColor3 = C.Inox
			else
				local affordable = money >= r.price
				r.button.Text = if affordable then "Acheter" else "Trop cher"
				r.button.BackgroundColor3 = C.Anis
				r.button.TextColor3 = C.Black
				Theme.setEnabled(r.button, affordable and canBuyPhase)
				r.priceLabel.Text = Format.Money(r.price)
				r.priceLabel.TextColor3 = if affordable then C.Anis else C.Danger
			end
		end
	end

	return {
		refresh = refresh,
		onHide = function() end,
	}
end

return TabUpgrades
