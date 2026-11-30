--!strict
-- Sélection d'un article 3D en vitrine pour le mini-jeu « pick » (spec V1.3 §2-§3).
-- Cibles : Workspace.Runtime.Display.<productId>.Exemplaire* (repli : le modèle entier sans l'étiquette « Prix »),
-- plus les copies locales étiquetées CollectionService « EpiPickCopy » avec l'attribut ProductId.
-- Seuls les produits de `options` sont sélectionnables ; un clic ailleurs est ignoré.
--
-- Les pièces des vitrines ont CanQuery = false (DisplayService) : un raycast ne les touche pas.
-- On projette donc la boîte englobante de chaque cible à l'écran (workspace.CurrentCamera) et on garde
-- la plus proche de la caméra sous le pointeur. La caméra n'est jamais modifiée ici.
-- Souris : survol = surbrillance (Highlight), clic = choix. Tactile : toucher = choix.
-- Manette / clavier : gauche-droite pour parcourir, confirmation par l'appelant (confirm()).

local CollectionService = game:GetService("CollectionService")
local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

local LOCAL_COPY_TAG = "EpiPickCopy"
local MOUSE_TOLERANCE = 4 -- px autour de la boîte projetée
local TOUCH_TOLERANCE = 14
local TAP_MAX_MOVE = 14 -- px : au-delà, un toucher est un glissement (défilement), pas un choix

export type Picker = {
	start: (options: { string }, onPick: (productId: string) -> ()) -> (),
	stop: () -> (),
	cycle: (direction: number) -> (),
	confirm: () -> boolean,
	isActive: () -> boolean,
}

type Target = {
	inst: Instance,
	productId: string,
	corners: { Vector3 },
	parts: { BasePart },
}

local Picker = {}

-- Boîte englobante (8 coins monde) des BaseParts données.
local function cornersOf(parts: { BasePart }): { Vector3 }?
	local minV: Vector3? = nil
	local maxV: Vector3? = nil
	for _, p in parts do
		local half = p.Size / 2
		local cf = p.CFrame
		for _, sx in { -1, 1 } do
			for _, sy in { -1, 1 } do
				for _, sz in { -1, 1 } do
					local w = cf:PointToWorldSpace(Vector3.new(half.X * sx, half.Y * sy, half.Z * sz))
					minV = if minV then minV:Min(w) else w
					maxV = if maxV then maxV:Max(w) else w
				end
			end
		end
	end
	if not minV or not maxV then
		return nil
	end
	local a, b = minV :: Vector3, maxV :: Vector3
	local out = {}
	for _, x in { a.X, b.X } do
		for _, y in { a.Y, b.Y } do
			for _, z in { a.Z, b.Z } do
				table.insert(out, Vector3.new(x, y, z))
			end
		end
	end
	return out
end

-- BaseParts d'une cible, sans l'étiquette de prix.
local function partsOf(inst: Instance): { BasePart }
	local parts = {}
	local function add(p: Instance)
		if p:IsA("BasePart") then
			table.insert(parts, p)
		end
	end
	add(inst)
	for _, d in inst:GetDescendants() do
		local inLabel = false
		local cur: Instance? = d
		while cur and cur ~= inst do
			if cur.Name == "Prix" then
				inLabel = true
				break
			end
			cur = cur.Parent
		end
		if not inLabel then
			add(d)
		end
	end
	return parts
end

local function isHidden(t: Target): boolean
	for _, p in t.parts do
		if p.Parent and p.Transparency < 0.95 and p.LocalTransparencyModifier < 0.95 then
			return false
		end
	end
	return true
end

function Picker.new(): Picker
	local active = false
	local targets: { Target } = {}
	local hovered: Target? = nil
	local selectedIndex = 0 -- sélection manette/clavier (0 = aucune)
	local onPickFn: ((string) -> ())? = nil
	local conns: { RBXScriptConnection } = {}

	local highlight: Highlight? = nil
	local Products = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Config"):WaitForChild("Products")) :: any

	-- Étiquette du nom de l'article survolé : suit le pointeur (ScreenGui, toujours au premier plan).
	local nameGui: ScreenGui? = nil
	local nameLabel: TextLabel? = nil
	local function nameTag(): TextLabel
		if nameLabel and nameLabel.Parent then
			return nameLabel
		end
		local pgui = game:GetService("Players").LocalPlayer:FindFirstChildOfClass("PlayerGui")
		local g = Instance.new("ScreenGui")
		g.Name = "EpiPickName"
		g.ResetOnSpawn = false
		g.IgnoreGuiInset = true
		g.DisplayOrder = 50
		local lbl = Instance.new("TextLabel")
		lbl.Name = "Texte"
		lbl.AnchorPoint = Vector2.new(0.5, 1)
		lbl.Size = UDim2.fromOffset(220, 30)
		lbl.BackgroundColor3 = Color3.fromRGB(30, 31, 34)
		lbl.BackgroundTransparency = 0.15
		lbl.TextColor3 = Color3.fromRGB(240, 238, 232)
		lbl.TextScaled = true
		lbl.Font = Enum.Font.GothamBold
		lbl.Visible = false
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 8)
		corner.Parent = lbl
		lbl.Parent = g
		g.Parent = pgui
		nameGui, nameLabel = g, lbl
		return lbl
	end
	-- Centre monde d'une cible.
	local function centerOf(t: Target): Vector3
		local sum = Vector3.zero
		for _, w in t.corners do
			sum += w
		end
		return sum / math.max(#t.corners, 1)
	end

	local function moveNameTag()
		if nameLabel and nameLabel.Visible then
			local cur = hovered
			local cam = workspace.CurrentCamera
			if selectedIndex ~= 0 and cur and cam then
				-- Sélection manette/clavier : l'étiquette se place au-dessus de l'article.
				local v = cam:WorldToViewportPoint(centerOf(cur))
				nameLabel.Position = UDim2.fromOffset(v.X, v.Y - 40)
			else
				local m = UserInputService:GetMouseLocation()
				nameLabel.Position = UDim2.fromOffset(m.X, m.Y - 18)
			end
		end
	end

	-- Module Animation (facultatif) : recentrage du gros plan sur l'article sélectionné.
	local function setPanFocus(pos: Vector3?)
		local client = script.Parent and script.Parent.Parent
		local anim = client and client:FindFirstChild("Animation")
		if anim then
			pcall(function()
				local mod = require(anim :: any) :: any
				if mod.PickFocus then
					mod.PickFocus(pos)
				end
			end)
		end
	end

	local function setHover(t: Target?)
		moveNameTag()
		if hovered == t then
			return
		end
		hovered = t
		local lbl = nameTag()
		if t then
			local prod = Products.Get(t.productId)
			lbl.Text = if prod then prod.name else t.productId
			lbl.Visible = selectedIndex ~= 0 or (UserInputService.MouseEnabled and not UserInputService.TouchEnabled)
			moveNameTag()
		else
			lbl.Visible = false
		end
		if t then
			local h = highlight
			if not h then
				local created: Highlight = Theme.make("Highlight", {
					Name = "EpiPickHighlight",
					FillColor = C.Anis,
					FillTransparency = 0.55,
					OutlineColor = C.OffWhite,
					OutlineTransparency = 0,
					DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, -- visible à travers la vitre
				})
				h = created
				highlight = created
			end
			local hl = h :: Highlight
			hl.Adornee = t.inst
			hl.Parent = workspace.CurrentCamera -- local, jamais répliqué
		elseif highlight then
			highlight.Adornee = nil
			highlight.Parent = nil
		end
	end

	local function collect(options: { string })
		table.clear(targets)
		local allowed: { [string]: boolean } = {}
		for _, id in options do
			if type(id) == "string" then
				allowed[id] = true
			end
		end
		local function addTarget(inst: Instance, productId: string)
			local parts = partsOf(inst)
			local corners = cornersOf(parts)
			if corners then
				table.insert(targets, { inst = inst, productId = productId, corners = corners, parts = parts })
			end
		end
		local runtime = workspace:FindFirstChild("Runtime")
		local display = if runtime then runtime:FindFirstChild("Display") else nil
		if display then
			for id in allowed do
				local model = display:FindFirstChild(id)
				if model then
					local found = false
					for _, c in model:GetChildren() do
						if c.Name:match("^Exemplaire") then
							addTarget(c, id)
							found = true
						end
					end
					if not found then
						addTarget(model, id) -- repli V1 (Parts simples, sans « Exemplaire »)
					end
				end
			end
		end
		for _, inst in CollectionService:GetTagged(LOCAL_COPY_TAG) do
			local id = inst:GetAttribute("ProductId")
			if type(id) == "string" and allowed[id] and inst:IsDescendantOf(workspace) then
				addTarget(inst, id)
			end
		end
	end

	-- Cible sous un point de l'écran (coordonnées viewport, barre du haut incluse).
	local function targetAt(point: Vector2, tolerance: number): Target?
		local camera = workspace.CurrentCamera
		if not camera then
			return nil
		end
		local best: Target? = nil
		local bestDepth = math.huge
		for _, t in targets do
			if not isHidden(t) then
				local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
				local depthSum, behind = 0, false
				for _, w in t.corners do
					local v = camera:WorldToViewportPoint(w)
					if v.Z <= 0 then
						behind = true
						break
					end
					minX, maxX = math.min(minX, v.X), math.max(maxX, v.X)
					minY, maxY = math.min(minY, v.Y), math.max(maxY, v.Y)
					depthSum += v.Z
				end
				if not behind
					and point.X >= minX - tolerance and point.X <= maxX + tolerance
					and point.Y >= minY - tolerance and point.Y <= maxY + tolerance
				then
					local depth = depthSum / #t.corners
					if depth < bestDepth then
						best, bestDepth = t, depth
					end
				end
			end
		end
		return best
	end

	local function choose(t: Target?)
		if not active or not t then
			return
		end
		local fn = onPickFn
		if fn then
			fn(t.productId)
		end
	end

	local function stop()
		active = false
		onPickFn = nil
		for _, c in conns do
			c:Disconnect()
		end
		table.clear(conns)
		setHover(nil)
		table.clear(targets)
		selectedIndex = 0
		setPanFocus(nil)
	end

	local function start(options: { string }, onPick: (string) -> ())
		stop()
		active = true
		onPickFn = onPick
		collect(options)

		-- La vitrine peut être reconstruite par le serveur (stock modifié) : on recalcule les cibles.
		local runtime = workspace:FindFirstChild("Runtime")
		local display = if runtime then runtime:FindFirstChild("Display") else nil
		if display then
			local queued = false
			local function recollect()
				if queued then
					return
				end
				queued = true
				task.defer(function()
					queued = false
					if active then
						local keep = hovered
						collect(options)
						if keep and not keep.inst:IsDescendantOf(workspace) then
							setHover(nil)
						end
					end
				end)
			end
			table.insert(conns, display.DescendantAdded:Connect(recollect))
			table.insert(conns, display.DescendantRemoving:Connect(recollect))
		end
		local localCopies = CollectionService:GetInstanceAddedSignal(LOCAL_COPY_TAG)
		table.insert(conns, localCopies:Connect(function()
			if active then
				collect(options)
			end
		end))

		-- Survol à la souris : suivi tant que la fenêtre est ouverte (déconnecté dans stop()).
		table.insert(conns, RunService.RenderStepped:Connect(function()
			if selectedIndex ~= 0 then
				moveNameTag() -- la vue peut défiler : l'étiquette suit l'article sélectionné
				return -- sélection manette/clavier en cours : elle prime sur le pointeur
			end
			-- Survol dès qu'une souris existe (ne dépend plus du dernier type d'entrée : après la touche E,
			-- l'article sous le pointeur doit déjà être en surbrillance avec son nom).
			if UserInputService.MouseEnabled and not UserInputService.TouchEnabled then
				setHover(targetAt(UserInputService:GetMouseLocation(), MOUSE_TOLERANCE))
			end
		end))
		table.insert(conns, UserInputService.InputChanged:Connect(function(input: InputObject)
			if input.UserInputType == Enum.UserInputType.MouseMovement and selectedIndex ~= 0 then
				selectedIndex = 0 -- la souris reprend la main
				setPanFocus(nil)
			end
		end))
		-- Clic : choix (les clics sur les boutons de l'interface sont ignorés).
		-- Toucher : choix au relâcher, seulement si le doigt n'a presque pas bougé
		-- (glisser fait défiler la vitrine, voir Animation/Placement).
		local touchStarts: { [InputObject]: Vector3 } = {}
		table.insert(conns, UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
			if processed or not active then
				return
			end
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				choose(targetAt(UserInputService:GetMouseLocation(), MOUSE_TOLERANCE))
			elseif input.UserInputType == Enum.UserInputType.Touch then
				touchStarts[input] = input.Position
			end
		end))
		table.insert(conns, UserInputService.InputEnded:Connect(function(input: InputObject)
			local start = touchStarts[input]
			touchStarts[input] = nil
			if not start or not active or input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end
			if (input.Position - start).Magnitude > TAP_MAX_MOVE then
				return -- c'était un glissement
			end
			local inset = GuiService:GetGuiInset()
			local p = Vector2.new(input.Position.X, input.Position.Y) + inset
			local t = targetAt(p, TOUCH_TOLERANCE)
			if t then
				setHover(t)
				choose(t)
			end
		end))
	end

	-- Parcours manette/clavier : cibles visibles triées de gauche à droite à l'écran.
	local function cycle(direction: number)
		if not active then
			return
		end
		local camera = workspace.CurrentCamera
		if not camera then
			return
		end
		local visible: { { t: Target, x: number } } = {}
		for _, t in targets do
			if not isHidden(t) then
				-- Articles devant la caméra, même hors champ : la vue glisse ensuite jusqu'à eux.
				local v = camera:WorldToViewportPoint(centerOf(t))
				if v.Z > 0 then
					table.insert(visible, { t = t, x = v.X })
				end
			end
		end
		if #visible == 0 then
			return
		end
		table.sort(visible, function(a, b)
			return a.x < b.x
		end)
		local current = 0
		for i, e in visible do
			if e.t == hovered then
				current = i
			end
		end
		local nextIndex = if current == 0
			then (if direction >= 0 then 1 else #visible)
			else ((current - 1 + (if direction >= 0 then 1 else -1)) % #visible) + 1
		selectedIndex = nextIndex
		local chosen = visible[nextIndex].t
		setHover(chosen)
		setPanFocus(centerOf(chosen))
		if nameLabel then
			nameLabel.Visible = true
			moveNameTag()
		end
	end

	return {
		start = start,
		stop = stop,
		cycle = cycle,
		-- Valide la cible en surbrillance (manette A / Entrée / Espace). Renvoie false s'il n'y en a pas.
		confirm = function(): boolean
			local t = hovered
			if active and t then
				choose(t)
				return true
			end
			return false
		end,
		isActive = function(): boolean
			return active
		end,
	}
end

return Picker
