--!strict
-- Palette, polices et petits constructeurs d'interface partagés par les modules UI.
-- Palette de la boutique : noir #1E1F22, vert anis #A5C43A, blanc cassé, inox.

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")

local Theme = {}

export type Snapshot = { [string]: any }

-- Contexte passé par init.client.luau aux modules UI.
export type Ctx = {
	request: (name: string, ...any) -> (boolean, string),
	toast: (text: string, kind: string?) -> (),
	getState: () -> Snapshot?,
	sendMiniGameResult: (token: string, value: any) -> (),
	invoke: ((name: string, ...any) -> (boolean, any))?, -- V1.5 : réponse brute (ex. GetPaperwork)
}

Theme.Colors = {
	Black = Color3.fromRGB(30, 31, 34), -- #1E1F22
	Card = Color3.fromRGB(44, 46, 51),
	CardHi = Color3.fromRGB(62, 65, 71),
	Anis = Color3.fromRGB(165, 196, 58), -- #A5C43A
	AnisDark = Color3.fromRGB(118, 142, 36),
	OffWhite = Color3.fromRGB(244, 241, 232),
	Inox = Color3.fromRGB(184, 189, 194),
	InoxDark = Color3.fromRGB(112, 118, 124),
	Warning = Color3.fromRGB(236, 172, 58),
	Danger = Color3.fromRGB(214, 84, 70),
	Pause = Color3.fromRGB(122, 172, 214), -- bleu calme : pause de midi (à valider par la direction artistique)
}

Theme.Font = {
	Regular = Font.fromEnum(Enum.Font.BuilderSans),
	Medium = Font.fromEnum(Enum.Font.BuilderSansMedium),
	Bold = Font.fromEnum(Enum.Font.BuilderSansBold),
	Heavy = Font.fromEnum(Enum.Font.BuilderSansExtraBold),
}

Theme.TouchSize = 44 -- taille tactile minimale (px)

-- Étoiles d'avis : 4 -> "★★★★☆".
function Theme.stars(n: number): string
	local k = math.clamp(math.floor(n + 0.5), 0, 5)
	return string.rep("★", k) .. string.rep("☆", 5 - k)
end

-- Nombre décimal à la française : 4.25 -> "4,3" (1 décimale).
function Theme.dec1(v: number): string
	return (string.format("%.1f", v):gsub("%.", ","))
end

-- Échéance relative à aujourd'hui : "aujourd'hui 12h", "demain 18h", "jour 7 à 12h".
function Theme.deadlineText(day: number?, minute: number?, today: number?): string
	local hour = if type(minute) == "number" then Theme.hourText(minute) else nil
	local dayText: string
	if type(day) ~= "number" then
		dayText = ""
	elseif type(today) == "number" and day == today then
		dayText = "aujourd'hui"
	elseif type(today) == "number" and day == today + 1 then
		dayText = "demain"
	else
		dayText = string.format("jour %d", day)
	end
	if hour and dayText ~= "" then
		return (if dayText:sub(1, 4) == "jour" then dayText .. " à " else dayText .. " ") .. hour
	end
	return if hour then hour else dayText
end

-- Crée une instance avec ses propriétés ; Parent est appliqué en dernier.
function Theme.make(className: string, props: { [string]: any }?, children: { Instance }?): any
	local inst: any = Instance.new(className :: any)
	if props then
		for key, value in props do
			if key ~= "Parent" then
				inst[key] = value
			end
		end
	end
	if children then
		for _, child in children do
			child.Parent = inst
		end
	end
	if props and props.Parent then
		inst.Parent = props.Parent
	end
	return inst
end

function Theme.corner(parent: Instance, radius: number?): UICorner
	return Theme.make("UICorner", { CornerRadius = UDim.new(0, radius or 10), Parent = parent })
end

function Theme.round(parent: Instance): UICorner
	return Theme.make("UICorner", { CornerRadius = UDim.new(0.5, 0), Parent = parent })
end

function Theme.stroke(parent: Instance, color: Color3, thickness: number?, transparency: number?): UIStroke
	return Theme.make("UIStroke", {
		Color = color,
		Thickness = thickness or 1,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Parent = parent,
	})
end

function Theme.padding(parent: Instance, top: number, right: number?, bottom: number?, left: number?): UIPadding
	local r = right or top
	return Theme.make("UIPadding", {
		PaddingTop = UDim.new(0, top),
		PaddingRight = UDim.new(0, r),
		PaddingBottom = UDim.new(0, bottom or top),
		PaddingLeft = UDim.new(0, left or r),
		Parent = parent,
	})
end

function Theme.vlist(parent: Instance, gap: number, hAlign: Enum.HorizontalAlignment?): UIListLayout
	return Theme.make("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, gap),
		HorizontalAlignment = hAlign or Enum.HorizontalAlignment.Left,
		Parent = parent,
	})
end

function Theme.hlist(parent: Instance, gap: number, vAlign: Enum.VerticalAlignment?, hAlign: Enum.HorizontalAlignment?): UIListLayout
	return Theme.make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, gap),
		VerticalAlignment = vAlign or Enum.VerticalAlignment.Center,
		HorizontalAlignment = hAlign or Enum.HorizontalAlignment.Left,
		Parent = parent,
	})
end

-- Texte : fond transparent, blanc cassé, aligné à gauche.
function Theme.label(props: { [string]: any }): TextLabel
	local defaults: { [string]: any } = {
		BackgroundTransparency = 1,
		FontFace = Theme.Font.Medium,
		TextColor3 = Theme.Colors.OffWhite,
		TextSize = 16,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		Text = "",
	}
	for key, value in props do
		defaults[key] = value
	end
	return Theme.make("TextLabel", defaults)
end

export type ButtonStyle = "primary" | "secondary" | "danger"

-- Bouton tactile (>= 44 px de haut par défaut).
function Theme.button(text: string, style: ButtonStyle, props: { [string]: any }?): TextButton
	local bg, fg = Theme.Colors.Card, Theme.Colors.OffWhite
	if style == "primary" then
		bg, fg = Theme.Colors.Anis, Theme.Colors.Black
	elseif style == "danger" then
		bg, fg = Theme.Colors.Danger, Theme.Colors.OffWhite
	end
	local base: { [string]: any } = {
		Text = text,
		BackgroundColor3 = bg,
		TextColor3 = fg,
		FontFace = Theme.Font.Bold,
		TextSize = 17,
		TextWrapped = true,
		AutoButtonColor = true,
		Size = UDim2.new(1, 0, 0, 48),
	}
	if props then
		for key, value in props do
			base[key] = value
		end
	end
	local btn: TextButton = Theme.make("TextButton", base)
	Theme.corner(btn, 10)
	if style == "secondary" then
		Theme.stroke(btn, Theme.Colors.Inox, 1, 0.55)
	end
	Theme.make("UISizeConstraint", { MinSize = Vector2.new(Theme.TouchSize, Theme.TouchSize), Parent = btn })
	return btn
end

function Theme.setEnabled(btn: GuiButton, enabled: boolean)
	btn:SetAttribute("Disabled", not enabled)
	btn.AutoButtonColor = enabled
	btn.BackgroundTransparency = if enabled then 0 else 0.55
	if btn:IsA("TextButton") then
		btn.TextTransparency = if enabled then 0 else 0.45
	end
end

-- Clic protégé : ignoré si désactivé ou si l'action précédente n'est pas finie.
function Theme.onClick(btn: GuiButton, fn: () -> ()): RBXScriptConnection
	return btn.Activated:Connect(function()
		if btn:GetAttribute("Disabled") or btn:GetAttribute("Busy") then
			return
		end
		btn:SetAttribute("Busy", true)
		task.spawn(function()
			local ok, err = pcall(fn)
			btn:SetAttribute("Busy", nil)
			if not ok then
				warn("[UI] " .. tostring(err))
			end
		end)
	end)
end

-- Vrai si l'objet peut recevoir la sélection manette : sélectionnable, visible (lui et ses parents),
-- dans un ScreenGui activé sous PlayerGui, et déjà mis en page (taille non nulle).
-- Sélectionner un objet qui ne remplit pas ces conditions produit l'avertissement
-- « Setting GuiService.SelectedObject to invalid GuiObject ».
function Theme.isFocusable(obj: GuiObject?): boolean
	if not obj or not obj.Selectable or not obj.Visible then
		return false
	end
	if obj.AbsoluteSize.X <= 0 or obj.AbsoluteSize.Y <= 0 then
		return false
	end
	local cur: Instance? = obj.Parent
	while cur do
		if cur:IsA("GuiObject") and not cur.Visible then
			return false
		elseif cur:IsA("ScreenGui") then
			if not cur.Enabled then
				return false
			end
			return cur:FindFirstAncestorWhichIsA("PlayerGui") ~= nil
		end
		cur = cur.Parent
	end
	return false
end

-- Donne le focus manette à un bouton (navigation au gamepad). Sans manette : ne fait rien.
-- Si l'objet n'est pas encore affiché (fenêtre qui vient de s'ouvrir), on réessaie quelques images.
local focusVersion = 0
function Theme.focus(obj: GuiObject?)
	if not obj or not UserInputService.GamepadEnabled then
		return
	end
	focusVersion += 1
	local version = focusVersion
	if Theme.isFocusable(obj) then
		GuiService.SelectedObject = obj
		return
	end
	task.spawn(function()
		for _ = 1, 30 do
			task.wait()
			if version ~= focusVersion then
				return -- un autre focus a été demandé entre-temps
			end
			if Theme.isFocusable(obj) then
				GuiService.SelectedObject = obj
				return
			end
		end
	end)
end

-- Retire la sélection manette si elle est dans `root` (fenêtre qui se ferme).
function Theme.unfocus(root: Instance)
	focusVersion += 1
	local sel = GuiService.SelectedObject
	if sel and (sel == root or sel:IsDescendantOf(root)) then
		GuiService.SelectedObject = nil
	end
end

-- Dernier mode d'entrée : "gamepad", "touch" ou "keyboard" (clavier/souris).
function Theme.inputMode(): string
	local last = UserInputService:GetLastInputType()
	if last.Name:find("Gamepad") then
		return "gamepad"
	elseif last == Enum.UserInputType.Touch then
		return "touch"
	elseif last == Enum.UserInputType.Keyboard or last.Name:find("Mouse") then
		return "keyboard"
	end
	-- Rien encore : on devine d'après l'appareil.
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		return "touch"
	elseif UserInputService.GamepadEnabled and not UserInputService.KeyboardEnabled then
		return "gamepad"
	end
	return "keyboard"
end

-- Couleur pour RichText : "#RRGGBB".
function Theme.hex(c: Color3): string
	return "#" .. c:ToHex()
end

function Theme.num(v: any, default: number): number
	if type(v) == "number" and v == v then
		return v
	end
	return default
end

-- Fond assombri d'un écran modal : déborde de la zone sûre pour couvrir tout l'écran.
function Theme.dim(parent: Instance): Frame
	return Theme.make("Frame", {
		Name = "Dim",
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(-400, -400),
		Size = UDim2.new(1, 800, 1, 800),
		Active = true,
		Parent = parent,
	})
end

function Theme.screenGui(name: string, displayOrder: number, parent: Instance): ScreenGui
	local old = parent:FindFirstChild(name)
	if old then
		old:Destroy()
	end
	return Theme.make("ScreenGui", {
		Name = name,
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
		DisplayOrder = displayOrder,
		Parent = parent,
	})
end

-- Noms courts des vitrines (Products.display).
Theme.DisplayNames = {
	Etalage_Gauche = "Vitrine droite",
	Etalage_Droit = "Vitrine gauche",
	Etageres_Murales = "Étagère",
} :: { [string]: string }

-- Libellés français des étapes de préparation (V1.3 : pick -> steps -> deposit -> sac).
function Theme.stepName(step: string, display: string?): string
	if step == "slice" then
		return "Trancheuse"
	elseif step == "weigh" then
		return "Balance"
	elseif step == "pick" or step == "take" then
		return (if display then Theme.DisplayNames[display] else nil) or "Vitrine"
	elseif step == "deposit" then
		return "Planche"
	elseif step == "bag" then
		return "Sac"
	elseif step == "pay" then
		return "TPE"
	end
	return step
end

-- Minutes depuis minuit -> "16h" ou "19h30" (horaires affichés).
function Theme.hourText(minutes: number): string
	local m = math.floor(minutes)
	local h, mm = math.floor(m / 60) % 24, m % 60
	if mm == 0 then
		return string.format("%dh", h)
	end
	return string.format("%dh%02d", h, mm)
end

return Theme
