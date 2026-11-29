--!strict
-- Notifications courtes (Notify du serveur et retours des demandes).

local TweenService = game:GetService("TweenService")

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

local MAX_TOASTS = 4

local KIND_COLORS: { [string]: Color3 } = {
	info = C.Inox,
	success = C.Anis,
	warning = C.Warning,
	error = C.Danger,
}

export type Toasts = {
	show: (text: string, kind: string?) -> (),
	setTopOffset: (y: number) -> (),
}

local Toasts = {}

function Toasts.new(gui: ScreenGui): Toasts
	local container: Frame = Theme.make("Frame", {
		Name = "Toasts",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 64),
		Size = UDim2.new(0.9, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = gui,
	})
	Theme.make("UISizeConstraint", { MaxSize = Vector2.new(440, math.huge), Parent = container })
	Theme.vlist(container, 6, Enum.HorizontalAlignment.Center)

	local order = 0
	local alive: { Frame } = {}

	local function remove(toast: Frame)
		local index = table.find(alive, toast)
		if not index then
			return
		end
		table.remove(alive, index)
		local fade = TweenService:Create(toast, TweenInfo.new(0.2), { BackgroundTransparency = 1 })
		for _, d in toast:GetDescendants() do
			if d:IsA("TextLabel") then
				TweenService:Create(d, TweenInfo.new(0.2), { TextTransparency = 1 }):Play()
			elseif d:IsA("Frame") then
				TweenService:Create(d, TweenInfo.new(0.2), { BackgroundTransparency = 1 }):Play()
			end
		end
		fade:Play()
		task.delay(0.22, function()
			toast:Destroy()
		end)
	end

	local function show(text: string, kind: string?)
		if type(text) ~= "string" or text == "" then
			return
		end
		local color = KIND_COLORS[kind or "info"] or C.Inox
		order += 1
		local toast: Frame = Theme.make("Frame", {
			Name = "Toast",
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = C.Black,
			BackgroundTransparency = 0.05,
			LayoutOrder = order,
			Parent = container,
		})
		Theme.corner(toast, 10)
		Theme.stroke(toast, color, 1.5, 0.2)
		Theme.make("Frame", {
			Name = "Stripe",
			BackgroundColor3 = color,
			BorderSizePixel = 0,
			Size = UDim2.new(0, 6, 1, 0),
			Parent = toast,
		})
		local label = Theme.label({
			Text = text,
			TextWrapped = true,
			TextSize = 16,
			Position = UDim2.fromOffset(16, 0),
			Size = UDim2.new(1, -26, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			Parent = toast,
		})
		Theme.padding(label, 10, 0, 10, 0)
		table.insert(alive, toast)
		while #alive > MAX_TOASTS do
			remove(alive[1])
		end
		local duration = if kind == "error" or kind == "warning" then 5 else 3.5
		task.delay(duration, function()
			remove(toast)
		end)
	end

	return {
		show = show,
		setTopOffset = function(y: number)
			container.Position = UDim2.new(0.5, 0, 0, y)
		end,
	}
end

return Toasts
