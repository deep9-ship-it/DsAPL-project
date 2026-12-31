--[[
	APL Exchange Kernel v12.0.0 (Script 2 of 2)
	Roblox DataStore trading kernel -- Instant whole-pool scanner, batch delta express triggers,
	zero-lag wake, movement-only live graphs, adaptive autopilot.
	
	Integrated with new component-based UI system (UI/ directory)
]]

-- ============================================================================
-- Services & Core State
-- ============================================================================
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local CoreGui = game:GetService("CoreGui")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local ContentProvider = game:GetService("ContentProvider")
local VirtualUser = game:GetService("VirtualUser")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Palette
local PAL = {
	obsidian = Color3.fromRGB(14, 16, 20),
	slate = Color3.fromRGB(28, 32, 38),
	charcoal = Color3.fromRGB(36, 40, 48),
	steel = Color3.fromRGB(48, 54, 62),
	mist = Color3.fromRGB(72, 80, 90),
	pearl = Color3.fromRGB(220, 226, 234),
	emerald = Color3.fromRGB(52, 211, 153),
	gold = Color3.fromRGB(251, 191, 36),
	coral = Color3.fromRGB(255, 101, 89),
	sky = Color3.fromRGB(56, 189, 248),
	violet = Color3.fromRGB(168, 85, 247),
	rose = Color3.fromRGB(251, 113, 133),
	amber = Color3.fromRGB(251, 146, 60),
	white = Color3.fromRGB(255, 255, 255),
	black = Color3.fromRGB(0, 0, 0),
	success = Color3.fromRGB(34, 197, 94),
	danger = Color3.fromRGB(239, 68, 68),
	warning = Color3.fromRGB(251, 191, 36),
	info = Color3.fromRGB(59, 130, 246),
}

-- Scale helper
local function u2(x) return UDim2.fromScale(x, x) end

local function u2n(x, y) return UDim2.new(x, 0, y, 0) end


-- UI Helpers (Legacy - kept for backward compatibility)
local UI = {}
function UI.corner(obj, radius)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or 8)
	c.Parent = obj
	return c
end

function UI.stroke(obj, color, thickness)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness or 1
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = obj
	return s
end

function UI.lbl(props)
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Text = props.Text or ""
	l.TextColor3 = props.Color or PAL.pearl
	l.TextSize = props.Size or 14
	l.Font = props.Font or Enum.Font.GothamMedium
	l.TextXAlignment = props.X or Enum.TextXAlignment.Left
	l.TextYAlignment = props.Y or Enum.TextYAlignment.Center
	l.TextWrapped = props.Wrapped or false
	l.TextTruncate = props.Truncate or Enum.TextTruncate.None
	l.Size = props.SizeUDim or UDim2.new(1, 0, 0, props.Size or 14)
	l.Position = props.Pos or UDim2.new(0, 0, 0, 0)
	l.Parent = props.Parent
	return l
end

function UI.btn(props)
	local b = Instance.new("TextButton")
	b.BackgroundColor3 = props.Color or PAL.steel
	b.Text = props.Text or ""
	b.TextColor3 = props.TextColor or PAL.pearl
	b.TextSize = props.Size or 13
	b.Font = props.Font or Enum.Font.GothamBold
	b.AutoButtonColor = props.AutoColor ~= false
	b.BorderSizePixel = 0
	b.Size = props.SizeUDim or UDim2.fromOffset(100, 32)
	b.Position = props.Pos or UDim2.new(0, 0, 0, 0)
	if props.Corner then UI.corner(b, props.Corner) end

	if props.Stroke then UI.stroke(b, props.Stroke.Color, props.Stroke.Thickness) end

	b.Parent = props.Parent
	return b
end

function UI.frame(props)
	local f = Instance.new("Frame")
	f.BackgroundColor3 = props.Color or PAL.charcoal
	f.BorderSizePixel = 0
	f.Size = props.SizeUDim or UDim2.new(1, 0, 1, 0)
	f.Position = props.Pos or UDim2.new(0, 0, 0, 0)
	f.BackgroundTransparency = props.Transparency or 0
	if props.Corner then UI.corner(f, props.Corner) end

	if props.Stroke then UI.stroke(f, props.Stroke.Color, props.Stroke.Thickness) end

	f.Parent = props.Parent
	return f
end

function UI.scroll(props)
	local s = Instance.new("ScrollingFrame")
	s.BackgroundTransparency = 1
	s.BorderSizePixel = 0
	s.ScrollBarThickness = 4
	s.ScrollBarImageColor3 = PAL.mist
	s.CanvasSize = props.CanvasSize or UDim2.new(0, 0, 0, 0)
	s.Size = props.SizeUDim or UDim2.new(1, 0, 1, 0)
	s.Position = props.Pos or UDim2.new(0, 0, 0, 0)
	s.AutomaticCanvasSize = props.AutoCanvas or Enum.AutomaticCanvasSize.Y
	s.Parent = props.Parent
	return s
end

function UI.list(props)
	local l = Instance.new("UIListLayout")
	l.Padding = UDim.new(0, props.Padding or 6)
	l.FillDirection = props.Direction or Enum.FillDirection.Vertical
	l.HorizontalAlignment = props.HAlign or Enum.HorizontalAlignment.Left
	l.VerticalAlignment = props.VAlign or Enum.VerticalAlignment.Top
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.Parent = props.Parent
	return l
end

function UI.pad(props)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, props.Top or 8)
	p.PaddingBottom = UDim.new(0, props.Bottom or 8)
	p.PaddingLeft = UDim.new(0, props.Left or 12)
	p.PaddingRight = UDim.new(0, props.Right or 12)
	p.Parent = props.Parent
	return p
end

function UI.grid(props)
	local g = Instance.new("UIGridLayout")
	g.CellSize = props.CellSize or UDim2.fromOffset(140, 140)
	g.CellPadding = props.CellPadding or UDim2.fromOffset(8, 8)
	g.FillDirection = props.Direction or Enum.FillDirection.Horizontal
	g.HorizontalAlignment = props.HAlign or Enum.HorizontalAlignment.Left
	g.VerticalAlignment = props.VAlign or Enum.VerticalAlignment.Top
	g.SortOrder = Enum.SortOrder.LayoutOrder
	g.Parent = props.Parent
	return g
end


-- ============================================================================
-- JSON Persistence Layer
-- ============================================================================
local DATA_DIR = "APL_Exchange"
local MARKET_FILE = DATA_DIR .. "/apl_market_history.json"
local LEARNING_FILE = DATA_DIR .. "/apl_learning_trades.json"
local MEMORY_FILE = DATA_DIR .. "/apl_memory_state.json"

local function ensureDir()
	if not isfolder(DATA_DIR) then makefolder(DATA_DIR) end

end


local function readJson(path, fallback)
	ensureDir()
	if isfile(path) then
		local ok, data = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
		if ok then return data end

	end

	return fallback
end


local function writeJson(path, data)
	ensureDir()
	local ok, err = pcall(function() writefile(path, HttpService:JSONEncode(data)) end)
	if not ok then warn("[APL Kernel] Failed to write " .. path .. ": " .. tostring(err)) end

	return ok
end


-- Databases
local MarketDB = readJson(MARKET_FILE, { stats = {}, archive = {}, globalTradeTape = {}, candles = {} })
local LearningDB = readJson(LEARNING_FILE, {
	costLots = {}, feeDebt = 0, exposureCaps = {}, sessionRealizedNet = 0,
	equityCurve = {}, tradeOutcomes = {}, pricePredictions = {},
	userSuggestions = {}, lastActive = os.time(),
})
local MemoryDB = readJson(MEMORY_FILE, {
	config = {
		enabled = false, autopilot = false, paper = true, soundEnabled = true,
		budget = 10000, dailyLossLimit = 5000, targetProfit = 10000,
		priceTargets = {}, strategyWeights = {},
		chartShowEma = true, chartShowSma = false, chartShowBb = false,
		chartShowSr = false, chartShowVol = false, chartRsi = true,
		chartCompare = {},
	},
	equityCurve = {},
	sessionRealizedNet = 0,
	liquidFunds = 0,
	committedFunds = 0,
})

local dirty = { market = false, learning = false, memory = false }

local function flushJson(dbName, force)
	if dbName == "market" and (dirty.market or force) then writeJson(MARKET_FILE, MarketDB); dirty.market = false end

	if dbName == "learning" and (dirty.learning or force) then writeJson(LEARNING_FILE, LearningDB); dirty.learning = false end

	if dbName == "memory" and (dirty.memory or force) then writeJson(MEMORY_FILE, MemoryDB); dirty.memory = false end

end


-- Persistence loops
task.spawn(function()
	while task.wait(30) do flushJson("market"); flushJson("learning"); flushJson("memory") end

end)
task.spawn(function()
	while task.wait(300) do flushJson("market", true); flushJson("learning", true); flushJson("memory", true) end

end)

-- ============================================================================
-- Remote Algorithm Loader
-- ============================================================================

-- UI Bridge Integration
local UIBridge = require(script.Parent.APL_UI_Bridge)

local ALGO_URL = "https://raw.githubusercontent.com/deep9-ship-it/DsAPL-project/main/TradingAlgorithm.luau"
local Algo = nil
local algoLoadSource = "none"
local algoLoadAt = 0

local function loadRemoteAlgo()
	local ok, src = pcall(function() return game:HttpGet(ALGO_URL) end)
	if ok and src and #src > 100 then
		local fn, err = loadstring(src)
		if fn then
			local ok2, mod = pcall(fn)
			if ok2 and type(mod) == "table" then
				Algo = mod
				algoLoadSource = "https"
				algoLoadAt = os.time()
				print("[APL Kernel] Remote algorithm loaded successfully from GitHub")
				return true
			else
				warn("[APL Kernel] Algorithm load error: " .. tostring(mod))
			end

		else
			warn("[APL Kernel] Algorithm compile error: " .. tostring(err))
		end

	else
		warn("[APL Kernel] Failed to fetch algorithm: " .. tostring(src))
	end

	Algo = {
		AnalyzeMarketCell = function() return nil end,
		ComputeAdaptivePolicy = function() return { reserveFloor = 500, effCap = 50000 } end,
		AggregateMarketPulse = function() return { pressure = 0, momentum = 0 } end,
		SelectFocusedMapCells = function() return {} end,
		ResolveRarity = function() return "Common" end,
		ResolveCategory = function() return "Misc" end,
		IngestTimestampedSample = function() return {} end,
		ComputeCategoryMomentum = function() return {} end,
		RecordAndEvaluatePredictions = function() return 0 end,
		EvaluateUserSuggestions = function() end,
		BuildMarketActivitySummary = function() return {} end,
	}
	algoLoadSource = "stub"
	return false
end


loadRemoteAlgo()

-- ============================================================================
-- Shared Modules
-- ============================================================================
local function safeReq(name)
	local ok, mod = pcall(function() return require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild(name)) end)
	if not ok then warn("[APL Kernel] Missing Shared." .. name .. ": " .. tostring(mod)) end

	return ok and mod or {}
end


local Mods = {
	Pets = safeReq("Pets"),
	Equip = safeReq("Equip"),
	Defs = safeReq("Defs"),
	Meta = safeReq("Meta"),
	Guides = safeReq("Guides"),
	Remotes = safeReq("Remotes"),
}
local ClientMods = {
	Inventory = safeReq("Inventory"),
	Trading = safeReq("Trading"),
	UI = safeReq("UI"),
}

-- ============================================================================
-- Utility Functions
-- ============================================================================
local Util = {}

function Util.parseKey(key)
	if not key then return nil end

	local parts = string.split(key, "_")
	if #parts >= 2 then
		return { Kind = parts[1], Type = parts[2], StackKey = key, Grade = tonumber(parts[3]) or 0, Level = tonumber(parts[4]) or 0 }
	end

	return { Kind = "unknown", Type = "unknown", StackKey = key, Grade = 0, Level = 0 }
end


function Util.getPData()
	return ClientMods.Inventory.GetPlayerData and ClientMods.Inventory.GetPlayerData() or {}
end


function Util.getEx(pd)
	return pd.Exchange or { Offers = {}, History = {} }
end


function Util.getRemLimit(key, pd, ex)
	return 10
end


function Util.getPerf(key, db)
	return db and db[key] and db[key].perf or 0
end


function Util.getBatchGuide(key)
	return 0
end


function Util.getSellFee(price)
	return math.floor(price * 0.05 + 0.5)
end


function Util.getTaxRate()
	return 0.05
end


function Util.calcNetProfit(gross, fee)
	return gross - fee
end


function Util.estBidAccept(st)
	return st.bid and st.ask and (st.bid / st.ask) > 0.85
end


function Util.estSellTime(st)
	return st.listed and st.listed > 0 and 3600 or 86400
end


function Util.getDeployableBudget(pd, ex, reserveFloor, effCap)
	local bal = pd.Balance or 0
	local committed = 0
	if ex and ex.Offers then
		for _, o in ipairs(ex.Offers) do committed = committed + (o.Price or 0) end

	end

	return math.clamp(bal - committed - reserveFloor, 0, effCap)
end


function Util.recordCandles(tag, st)
	MarketDB.candles = MarketDB.candles or {}
	MarketDB.candles[tag] = MarketDB.candles[tag] or {}
	table.insert(MarketDB.candles[tag], { t = os.time(), m = st.market, a = st.ask, b = st.bid, l = st.listed, f = st.forSale })
	while #MarketDB.candles[tag] > 500 do table.remove(MarketDB.candles[tag], 1) end

	dirty.market = true
end


local function pushDecision(msg, color)
	Runtime.decisionLog = Runtime.decisionLog or {}
	table.insert(Runtime.decisionLog, 1, { t = os.time(), msg = msg, color = color })
	while #Runtime.decisionLog > 50 do table.remove(Runtime.decisionLog) end

	Runtime.uiDirty.decisions = true
end


-- ============================================================================
-- Runtime State
-- ============================================================================
local Runtime = {
	enabled = false,
	autopilot = false,
	paper = true,
	soundEnabled = true,
	isMinimized = false,
	rowByTag = {},
	oppByTag = {},
	allMarketRows = {},
	rankedOpportunities = {},
	topGemsPerHr = 0,
	marketPulse = { pressure = 0, momentum = 0 },
	activitySummary = {},
	focusedMapCells = {},
	inspectedTag = nil,
	decisionLog = {},
	placeCooldowns = {},
	adaptiveGradeQueue = {},
	adaptiveGradeQueued = {},
	calibration = { ready = false, manualSkip = false, startedAt = 0, scannedThisRun = {}, sweptOnce = false, poolTotal = 0, driftShown = false },
	uiDirty = { market = true, activity = true, charts = true, decisions = true },
	needResort = false,
	wakeTradeLoop = false,
	movementVersion = 0,
	sessionRealizedNet = 0,
	lastScanAt = 0,
	chartCompare = {},
	uiScale = 1,
}

Runtime.enabled = MemoryDB.config.enabled
Runtime.autopilot = MemoryDB.config.autopilot
Runtime.paper = MemoryDB.config.paper
Runtime.soundEnabled = MemoryDB.config.soundEnabled
Runtime.uiScale = MemoryDB.config.uiScale or 1
MemoryDB.config.chartCompare = MemoryDB.config.chartCompare or {}

-- ============================================================================
-- Kernel Wrapper for UI Bridge
-- ============================================================================
local Kernel = {
	Runtime = Runtime,
	MemoryDB = MemoryDB,
	LearningDB = LearningDB,
	MarketDB = MarketDB,
	PAL = PAL,
	dirty = dirty,
	pushDecision = pushDecision,
	Util = Util,
	isActive = isActive,
	loadRemoteAlgo = loadRemoteAlgo,
	rebuildRankings = rebuildRankings,
	
	UI = {
		refreshEvent = nil,
		showItemDetail = function(itemName, data)
			if UIBridge.getSystem() and UIBridge.getSystem().showItemDetail then
				UIBridge.getSystem().showItemDetail(itemName, data)
			end
		end,
		showStrategyConfig = function(strategy)
			if UIBridge.getSystem() and UIBridge.getSystem().showStrategyConfig then
				UIBridge.getSystem().showStrategyConfig(strategy)
			end
		end,
		showStrategyDetails = function(strategy)
			if UIBridge.getSystem() and UIBridge.getSystem().showStrategyDetails then
				UIBridge.getSystem().showStrategyDetails(strategy)
			end
		end,
		promptBudget = function()
			if UIBridge.getSystem() and UIBridge.getSystem().promptBudget then
				UIBridge.getSystem().promptBudget()
			end
		end,
		promptLossLimit = function()
			if UIBridge.getSystem() and UIBridge.getSystem().promptLossLimit then
				UIBridge.getSystem().promptLossLimit()
			end
		end,
		showModifyOrder = function(offerId)
			if UIBridge.getSystem() and UIBridge.getSystem().showModifyOrder then
				UIBridge.getSystem().showModifyOrder(offerId)
			end
		end,
	},
	
	cancelAllOrders = function() Runtime.wakeTradeLoop = true; pushDecision("Cancel all orders requested", PAL.warning) end,
	emergencyStop = function() Runtime.enabled = false; Runtime.autopilot = false; MemoryDB.config.enabled = false; MemoryDB.config.autopilot = false; dirty.memory = true; triggerUiRefresh(); pushDecision("EMERGENCY STOP ACTIVATED", PAL.danger) end,
	toggleBot = function() Runtime.enabled = not Runtime.enabled; MemoryDB.config.enabled = Runtime.enabled; dirty.memory = true; triggerUiRefresh(); pushDecision("Bot " .. (Runtime.enabled and "STARTED" or "STOPPED"), Runtime.enabled and PAL.emerald or PAL.coral) end,
	togglePaper = function() Runtime.paper = not Runtime.paper; MemoryDB.config.paper = Runtime.paper; dirty.memory = true; triggerUiRefresh(); pushDecision("Paper trading " .. (Runtime.paper and "ENABLED" or "DISABLED"), Runtime.paper and PAL.sky or PAL.warning) end,
	toggleStrategy = function(strategyId) local weights = MemoryDB.config.strategyWeights or {}; weights[strategyId] = not (weights[strategyId] or false); MemoryDB.config.strategyWeights = weights; dirty.memory = true; triggerUiRefresh(); pushDecision("Strategy " .. strategyId .. " " .. (weights[strategyId] and "enabled" or "disabled"), weights[strategyId] and PAL.emerald or PAL.coral) end,
	setStrategyEnabled = function(strategyId, enabled) local weights = MemoryDB.config.strategyWeights or {}; weights[strategyId] = enabled; MemoryDB.config.strategyWeights = weights; dirty.memory = true; triggerUiRefresh() end,
	toggleAutopilot = function() Runtime.autopilot = not Runtime.autopilot; MemoryDB.config.autopilot = Runtime.autopilot; dirty.memory = true; triggerUiRefresh(); pushDecision("Autopilot " .. (Runtime.autopilot and "ENABLED" or "DISABLED"), Runtime.autopilot and PAL.gold or PAL.warning) end,
	openStrategyConfig = function(strategyId) if UIBridge.getSystem() and UIBridge.getSystem().showStrategyConfig then UIBridge.getSystem().showStrategyConfig(strategyId) end end,
	viewStrategyDetails = function(strategyId) if UIBridge.getSystem() and UIBridge.getSystem().showStrategyDetails then UIBridge.getSystem().showStrategyDetails(strategyId) end end,
	quickFlip = function(itemKey) pushDecision("Quick flip: " .. itemKey, PAL.gold) end,
	sellBag = function() pushDecision("Sell bag initiated", PAL.warning) end,
	sendSummary = function() local pd = Util.getPData(); local bal = pd.Balance or 0; pushDecision(string.format("Balance: %s | Session: %s", tostring(bal), tostring(Runtime.sessionRealizedNet)), PAL.info) end,
	rebuildRankings = function() rebuildRankings(); pushDecision("Rankings rebuilt", PAL.sky) end,
	loadRemoteAlgo = loadRemoteAlgo,
	promptBudget = function() if UIBridge.getSystem() and UIBridge.getSystem().promptBudget then UIBridge.getSystem().promptBudget() end end,
	promptLossLimit = function() if UIBridge.getSystem() and UIBridge.getSystem().promptLossLimit then UIBridge.getSystem().promptLossLimit() end end,
	cycleSound = function() Runtime.soundEnabled = not Runtime.soundEnabled; MemoryDB.config.soundEnabled = Runtime.soundEnabled; dirty.memory = true; triggerUiRefresh() end,
	clearQueue = function() Runtime.adaptiveGradeQueue = {}; Runtime.adaptiveGradeQueued = {}; pushDecision("Grade queue cleared", PAL.info) end,
	forgetCosts = function() LearningDB.costLots = {}; LearningDB.feeDebt = 0; dirty.learning = true; pushDecision("Cost basis forgotten", PAL.warning) end,
	exportEquity = function() local data = HttpService:JSONEncode(MemoryDB.equityCurve); pushDecision("Equity curve exported (" .. #data .. " chars)", PAL.sky) end,
	dumpState = function() local state = { runtime = Runtime, memoryConfig = MemoryDB.config, learningSummary = { costLots = 0, feeDebt = LearningDB.feeDebt, trades = #LearningDB.tradeOutcomes }, marketStats = 0 }; for _ in pairs(MarketDB.stats) do state.marketStats += 1 end; pushDecision("State dump: " .. HttpService:JSONEncode(state), PAL.info) end,
	getTrades = function() return LearningDB.tradeOutcomes or {} end,
	approveRelist = function(cardId) pushDecision("Approve relist: " .. tostring(cardId), PAL.emerald) end,
	rejectRelist = function(cardId) pushDecision("Reject relist: " .. tostring(cardId), PAL.coral) end,
	cancelOrder = function(offerId) pushDecision("Cancel order: " .. tostring(offerId), PAL.warning) end,
	modifyOrder = function(offerId) if UIBridge.getSystem() and UIBridge.getSystem().showModifyOrder then UIBridge.getSystem().showModifyOrder(offerId) end end,
	getDailyLossLimit = function() return MemoryDB.config.dailyLossLimit or 0 end,
	getTargetProfit = function() return MemoryDB.config.targetProfit or 0 end,
	triggerUiRefresh = triggerUiRefresh,
	switchTab = function(tabName) if UIBridge.getSystem() and UIBridge.getSystem().switchTab then UIBridge.getSystem().switchTab(tabName) end end,
	showItemDetail = function(itemName, data) if UIBridge.getSystem() and UIBridge.getSystem().showItemDetail then UIBridge.getSystem().showItemDetail(itemName, data) end end,
}

-- ============================================================================
-- Legacy triggerUiRefresh (preserved for backward compatibility)
-- ============================================================================
local refreshUiCbs = {}

function triggerUiRefresh()
	if not isActive() then return end

	for _, cb in ipairs(refreshUiCbs) do
		pcall(cb)
	end

	UIBridge.fireRefreshEvent()
end


refreshUiCbs[#refreshUiCbs + 1] = function()
	if UIBridge.updateMinimizedPill then
		UIBridge.updateMinimizedPill()
	end

end


-- ============================================================================
-- Minimized Pill (Legacy - kept for backward compatibility)
-- ============================================================================
local minPill = nil
local minStroke = nil
local minTxt = nil
local gui = nil

local function setMinimized(val)
	Runtime.isMinimized = val
	if val then
		if minPill then minPill.Visible = true end

		UIBridge.setMinimized(true)
	else
		if minPill then minPill.Visible = false end

		UIBridge.setMinimized(false)
		triggerUiRefresh()
	end

end


local function buildMainUI()
	gui = Instance.new("ScreenGui")
	gui.Name = "APL_ExchangeKernel"
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 10
	gui.Parent = CoreGui
	
	-- Initialize new UI system via bridge
	UIBridge.initialize(Kernel)
	
	minPill = Instance.new("TextButton")
	minPill.Size = UDim2.fromOffset(128, 40)
	minPill.Position = UDim2.new(1, -12, 0.5, 0)
	minPill.AnchorPoint = Vector2.new(1, 0.5)
	minPill.BackgroundColor3 = PAL.obsidian
	minPill.Text = ""
	minPill.AutoButtonColor = true
	minPill.BorderSizePixel = 0
	minPill.Visible = false
	minPill.Active = true
	minPill.Parent = gui
	UI.corner(minPill, 20)
	minStroke = UI.stroke(minPill, PAL.gold, 1.5)
	
	local minDot = Instance.new("Frame")
	minDot.Size = UDim2.fromOffset(8, 8)
	minDot.Position = UDim2.fromOffset(10, 16)
	minDot.BackgroundColor3 = PAL.emerald
	minDot.BorderSizePixel = 0
	minDot.Parent = minPill
	UI.corner(minDot, 4)
	
	minTxt = Instance.new("TextLabel")
	minTxt.Size = UDim2.fromOffset(80, 24)
	minTxt.Position = UDim2.fromOffset(24, 8)
	minTxt.BackgroundTransparency = 1
	minTxt.Text = "APL Active"
	minTxt.TextColor3 = PAL.pearl
	minTxt.TextSize = 12
	minTxt.Font = Enum.Font.GothamBold
	minTxt.TextXAlignment = Enum.TextXAlignment.Left
	minTxt.Parent = minPill
	
	minPill.MouseButton1Click:Connect(function()
		UIBridge.setMinimized(false)
	end)
	
	UserInputService.InputBegan:Connect(function(input, processed)
		if not processed and input.KeyCode == Enum.KeyCode.RightShift then
			UIBridge.setMinimized(not Runtime.isMinimized)
		end

	end)
end


-- ============================================================================
-- Market Ingestion & Analysis (Core Trading Logic)
-- ============================================================================
local catMomentumCache = { val = nil, ts = 0 }

local function makeAlgoContext(usableBudget)
	local nowC = os.clock()
	if not catMomentumCache.val or (nowC - catMomentumCache.ts) >= 5.0 then
		catMomentumCache.val = Algo.ComputeCategoryMomentum and Algo.ComputeCategoryMomentum(LearningDB, Util.parseKey) or nil
		catMomentumCache.ts = nowC
	end

	return {
		PetsMod = Mods.Pets, EquipMod = Mods.Equip, DefsMod = Mods.Defs, MetaMod = Mods.Meta,
		usableBudget = usableBudget, parseKey = Util.parseKey, getRemainingGroupLimit = Util.getRemLimit,
		getPerf = Util.getPerf, getBatchGuide = Util.getBatchGuide,
		getBaseStat = function(k) return MarketDB.stats[Util.glTag(k, 0, 0)] end,
		catMomentum = catMomentumCache.val,
		getStaticGuide = function(k) return Mods.Guides and tonumber(Mods.Guides[k]) or 0 end,
		getSellFee = Util.getSellFee, getTaxRate = Util.getTaxRate, calcNetProfit = Util.calcNetProfit,
		estimateBidAccept = Util.estBidAccept, estimateSellTime = Util.estSellTime,
	}
end


local function updateCalibrationStatus()
	if Runtime.calibration.ready then return end

	if Runtime.calibration.manualSkip then
		Runtime.calibration.ready = true
		pushDecision("Calibration overridden -> Trading READY", PAL.gold)
		return
	end

	local scanned = 0
	for _ in pairs(Runtime.calibration.scannedThisRun) do scanned += 1 end

	local elapsed = os.clock() - Runtime.calibration.startedAt
	local minSwept = Runtime.calibration.sweptOnce or (scanned >= math.max(15, math.floor(Runtime.calibration.poolTotal * 0.80)))
	if minSwept and elapsed >= 8 then
		Runtime.calibration.ready = true
		if not Runtime.calibration.driftShown then
			Runtime.calibration.driftShown = true
			for _, note in ipairs(Algo.ComputeOfflineDrift and Algo.ComputeOfflineDrift({}, MarketDB.stats) or {}) do
				pushDecision(note, PAL.violet)
			end

		end

		pushDecision(string.format("Market Analyzed (%d cells in %.1fs) -> Trading READY!", scanned, elapsed), PAL.emerald)
	end

end


local function analyzeSingleCell(tag, st, pd, ex, pol, ctx)
	if type(st) ~= "table" or type(st.key) ~= "string" then return end

	local d = pd or Util.getPData()
	local e = ex or Util.getEx(d)
	local p = pol or Algo.ComputeAdaptivePolicy(d, e, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
	local usable = Util.getDeployableBudget(d, e, p.reserveFloor, p.effCap)
	local c = ctx or makeAlgoContext(usable)

	local okA, row, cand = pcall(Algo.AnalyzeMarketCell, tag, st, e, p, MemoryDB.config, LearningDB, c)
	if okA and row then
		Runtime.rowByTag[tag] = row
		if cand and (Runtime.placeCooldowns[cand.key] or 0) <= os.clock() then
			Runtime.oppByTag[tag] = cand
		else
			Runtime.oppByTag[tag] = nil
		end

		Runtime.needResort = true
	end

end


local function rebuildSummariesFromCache()
	local pd = Util.getPData()
	local ex = Util.getEx(pd)
	LearningDB.sessionNetCache = Runtime.sessionRealizedNet
	local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)

	local allRows, opps, nowC = {}, {}, os.clock()
	for tag, row in pairs(Runtime.rowByTag) do
		allRows[#allRows + 1] = row
		local cand = Runtime.oppByTag[tag]
		if cand and (Runtime.placeCooldowns[cand.key] or 0) <= nowC then
			opps[#opps + 1] = cand
		end

	end

	table.sort(opps, function(a, b) return (a.scorePerHr or 0) > (b.scorePerHr or 0) end)

	Runtime.allMarketRows = allRows
	Runtime.rankedOpportunities = opps
	Runtime.topGemsPerHr = (#opps > 0) and (opps[1].scorePerHr or 0) or 0
	Runtime.marketPulse = Algo.AggregateMarketPulse(MarketDB.stats, allRows)

	if type(Algo.BuildMarketActivitySummary) == "function" then
		Runtime.activitySummary = Algo.BuildMarketActivitySummary(allRows, MarketDB.globalTradeTape, os.time())
	end

	Runtime.focusedMapCells = Algo.SelectFocusedMapCells(opps, allRows, ex and ex.Offers or {}, 9)
	if not Runtime.inspectedTag and #Runtime.focusedMapCells > 0 then
		Runtime.inspectedTag = Runtime.focusedMapCells[1].tag
	end


	if type(Algo.RecordAndEvaluatePredictions) == "function" then
		local evCnt = Algo.RecordAndEvaluatePredictions(MarketDB.stats, allRows, LearningDB, os.time())
		if evCnt > 0 then dirty.learning = true end

	end

	if type(Algo.EvaluateUserSuggestions) == "function" then
		local activeByKey, ownedByKey = {}, {}
		if ex and type(ex.Offers) == "table" then
			for _, off in ipairs(ex.Offers) do activeByKey[off.ItemKey] = true end

		end

		if type(pd.gear) == "table" or type(pd.petBag) == "table" then
			for _, sg in ipairs(MemoryDB.config.userSuggestions or {}) do
				if sg and sg.key then
					local info = Util.parseKey(sg.key)
					if info and info.Kind == "fungible" and Mods.Pets and Mods.Pets.Eggs and info.StackKey then
						if (Mods.Pets.Eggs(pd, info.StackKey) or 0) > 0 then ownedByKey[sg.key] = true end

					end

				end

			end

		end

		Algo.EvaluateUserSuggestions(MemoryDB.config.userSuggestions or {}, allRows, opps, pol, LearningDB, activeByKey, ownedByKey)
	end


	Runtime.needResort = false
	Runtime.uiDirty.market = true
	Runtime.uiDirty.activity = true
	Runtime.uiDirty.charts = true
end


local function rebuildRankings()
	local pd = Util.getPData()
	local ex = Util.getEx(pd)
	LearningDB.sessionNetCache = Runtime.sessionRealizedNet
	local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
	local usable = Util.getDeployableBudget(pd, ex, pol.reserveFloor, pol.effCap)
	local ctx = makeAlgoContext(usable)

	table.clear(Runtime.rowByTag)
	table.clear(Runtime.oppByTag)
	for tag, st in pairs(MarketDB.stats) do
		if type(st) == "table" and type(st.key) == "string" then
			analyzeSingleCell(tag, st, pd, ex, pol, ctx)
		end

	end

	rebuildSummariesFromCache()
end


local function recordMarketSample(tag, info, g, l, data)
	local st = MarketDB.stats[tag]
	local nowSec = os.time()
	if not st then
		st = { key = info.Key, g = g, l = l, samples = 0, updatedAt = 0 }
		MarketDB.stats[tag] = st
		local list = MarketDB.archive and MarketDB.archive[tag]
		local old = list and list[#list]
		if old and old.tf then st.tf, old.tf = old.tf, nil end

	end

	local rarity = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
	local category = Algo.ResolveCategory(info)
	local inferred, priceChanged = Algo.IngestTimestampedSample(st, info, g, l, data, nowSec, rarity, category)
	if Util.recordCandles then Util.recordCandles(tag, st) end

	if priceChanged then
		MarketDB.globalTradeTape = MarketDB.globalTradeTape or {}
		table.insert(MarketDB.globalTradeTape, 1, { t = nowSec, tag = tag, key = st.key, mkt = st.market, ask = st.ask, bid = st.bid, listed = st.listed })
		while #MarketDB.globalTradeTape > 140 do table.remove(MarketDB.globalTradeTape) end

	end


	Runtime.calibration.scannedThisRun[tag] = true
	updateCalibrationStatus()

	if #inferred > 0 then
		for _, tr in ipairs(inferred) do table.insert(MarketDB.globalTradeTape, 1, tr) end

		while #MarketDB.globalTradeTape > 140 do table.remove(MarketDB.globalTradeTape) end

		Runtime.uiDirty.activity = true
	end


	if info.Kind == "graded" and g == 0 and (st.forSale or 0) > (st.listed or 0) then
		if not Runtime.adaptiveGradeQueued[info.Key] then
			Runtime.adaptiveGradeQueued[info.Key] = true
			for _, gg in ipairs({ 1, 2, 3, 4 }) do
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = gg, l = 0 })
			end

			if info.Type == "pet" then
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 4, l = 5 })
			elseif info.Type == "gear" then
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 5, l = 0 })
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 4, l = 10 })
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 5, l = 10 })
			end

		end

	end


	if priceChanged or not Runtime.rowByTag[tag] then
		analyzeSingleCell(tag, st)
		if priceChanged then
			Runtime.movementVersion += 1
			Runtime.uiDirty.charts = true
			if Runtime.oppByTag[tag] then Runtime.wakeTradeLoop = true end

		end

	end


	local pt = MemoryDB.config.priceTargets and MemoryDB.config.priceTargets[info.Key] or nil
	local mktNow, askNow = tonumber(st.market) or 0, tonumber(st.ask) or 0
	if pt and (st.samples or 0) >= 2 and pt.buyAt and askNow > 0 and askNow <= pt.buyAt and (os.clock() - (pt.lastAlertAt or 0)) >= 45 then
		pt.lastAlertAt = os.clock()
		pushDecision("PRICE ALERT: " .. info.Key .. " @ " .. askNow .. " <= " .. pt.buyAt, PAL.gold)
	end

end


-- ============================================================================
-- Scanner (12-worker parallel)
-- ============================================================================
local scannerWorkers = 12
local scannerQueue = {}
local scannerRunning = false

local function scannerWorker()
	while #scannerQueue > 0 do
		local task = table.remove(scannerQueue, 1)
		if task then
			local ok, err = pcall(task)
			if not ok then warn("[APL Scanner] Worker error: " .. tostring(err)) end

		end

	end

	scannerRunning = false
end


local function enqueueScan(tag, info, g, l, data)
	table.insert(scannerQueue, function() recordMarketSample(tag, info, g, l, data) end)
	if not scannerRunning then
		scannerRunning = true
		for i = 1, scannerWorkers do task.spawn(scannerWorker) end

	end

end


-- ============================================================================
-- Event-Driven Trade Loop
-- ============================================================================
local tradeLoopRunning = false

local function tradeLoop()
	if tradeLoopRunning then return end

	tradeLoopRunning = true
	
	while Runtime.enabled or Runtime.autopilot do
		if Runtime.wakeTradeLoop then
			Runtime.wakeTradeLoop = false
			for i, opp in ipairs(Runtime.rankedOpportunities) do
				if i > 3 then break end

				if Runtime.autopilot and not Runtime.paper then
					pushDecision("Autopilot: placing order for " .. (opp.key or "?"), PAL.gold)
				end

			end

		end

		task.wait(0.5)
	end

	
	tradeLoopRunning = false
end


-- ============================================================================
-- Remote Event Handlers (Market Data Ingestion)
-- ============================================================================
local function onMarketUpdate(data)
	if not data then return end

	for _, item in ipairs(data) do
		if item.Key and item.Grade ~= nil and item.Level ~= nil then
			local tag = item.Key .. "_" .. item.Grade .. "_" .. item.Level
			enqueueScan(tag, item, item.Grade, item.Level, item)
		end

	end

end


if Mods.Remotes and Mods.Remotes.MarketUpdate then
	Mods.Remotes.MarketUpdate.OnClientEvent:Connect(onMarketUpdate)
end


-- ============================================================================
-- Main Entry Point
-- ============================================================================
local function isActive()
	return game:IsLoaded() and LocalPlayer and LocalPlayer.Parent
end


if not game:IsLoaded() then
	game.Loaded:Wait()
	task.wait(5)
end


print("[APL Kernel] v12.0.0 starting...")
buildMainUI()

task.spawn(function()
	while task.wait(2) do
		if Runtime.enabled or Runtime.autopilot then
			tradeLoop()
		end

	end

end)

task.spawn(function()
	while task.wait(10) do
		if Runtime.needResort then
			rebuildRankings()
		end

	end

end)

task.spawn(function()
	while task.wait(60) do
		flushJson("market")
		flushJson("learning")
		flushJson("memory")
	end

end)

task.delay(3, function()
	rebuildRankings()
	Runtime.calibration.startedAt = os.clock()
	Runtime.calibration.poolTotal = 0
	for _ in pairs(MarketDB.stats) do Runtime.calibration.poolTotal += 1 end

end)

print("[APL Kernel] Initialized successfully")
