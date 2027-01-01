--!optimize 2
-- ============================================================================
-- APL_ExchangeKernel.luau  [v12.0.0 — Script 2 of 2]
-- Complete v12 Upgrade:
--   • Speed Trading Modes: MINUTES (0-5m, >=1% Net Insured), HALF_HOUR (6-30m),
--     HOURLY (30-60m+), ADAPTIVE (All Speeds), NONE (Scan & Analyze Only)
--   • Instant Whole-Pool Scanner + Batch Delta Express Triggers + Zero-Lag Wake
--   • Race-Free Transaction Lock + Accurate Deployable Budget + All 5 SFX (w/ PROFIT)
--   • Movement-Only Live Graphs (No cooldown, moves strictly on real change)
--   • New CHARTS Tab: View 1 (Multi-Stock/Cluster 30% + Zoom + Indicators + 20s Near-Click Suggestions)
--     | View 2 (30s/1m/1h Predictions & Accuracy) | View 3 (3-Panel Algo Brain & Suggestions)
-- ============================================================================

-- after a rejoin the script can start before the game is ready
if not game:IsLoaded() then game.Loaded:Wait(); task.wait(5) end

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService       = game:GetService("HttpService")
local Players           = game:GetService("Players")
local CoreGui           = game:GetService("CoreGui")
local UserInputService  = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")
local SoundService      = game:GetService("SoundService")
local ContentProvider   = game:GetService("ContentProvider")
local VirtualUser       = game:GetService("VirtualUser")

local ALGO_URL = "https://raw.githubusercontent.com/deep9-ship-it/DsAPL-project/refs/heads/main/TradingAlgorithm.luau"

local Shared  = ReplicatedStorage:WaitForChild("Shared")
local Client  = ReplicatedStorage:WaitForChild("Client")
local Remotes = ReplicatedStorage:WaitForChild("Remotes")

local function safeReq(inst)
	if not inst or not inst:IsA("ModuleScript") then return nil end
	local ok, mod = pcall(require, inst)
	return ok and mod or nil
end

local Mods = {
	Contract = safeReq(Shared:FindFirstChild("ExchangeContract")),
	Flags    = safeReq(Shared:FindFirstChild("ExchangeFlags")),
	Items    = safeReq(Shared:FindFirstChild("ExchangeItems")),
	Guides   = safeReq(Shared:FindFirstChild("ExchangeGuidePrices")),
	Pets     = safeReq(Shared:FindFirstChild("Pets")),
	Equip    = safeReq(Shared:FindFirstChild("Equip")),
	Auction  = safeReq(Shared:FindFirstChild("Auction")),
	Defs     = safeReq(Shared:FindFirstChild("Defs")),
	Meta     = safeReq(Shared:FindFirstChild("Meta")),
	PD       = safeReq(Client:FindFirstChild("PlayerData")),
}

local Rem = {
	Guide   = Remotes:WaitForChild("Exchange/Guide"),
	Place   = Remotes:WaitForChild("Exchange/Place"),
	Cancel  = Remotes:WaitForChild("Exchange/Cancel"),
	Collect = Remotes:WaitForChild("Exchange/Collect"),
	History = Remotes:WaitForChild("Exchange/History"),
	Refresh = Remotes:WaitForChild("Exchange/Refresh"),
}

-- ============================================================================
-- Cleanup Guard
-- ============================================================================
if getgenv and type(getgenv().APL_TRADER_CLEANUP) == "function" then
	pcall(getgenv().APL_TRADER_CLEANUP)
end

local myRunId = math.random(100000, 999999) + math.floor(os.clock() * 1000)
local isStopped = false
local uiRoot: ScreenGui? = nil
local sfxFolder: Folder? = nil
local cleanupConns: { any } = {}

if getgenv then
	getgenv().APL_TRADER_RUN_ID = myRunId
	getgenv().APL_TRADER_CLEANUP = function()
		isStopped = true
		for _, c in ipairs(cleanupConns) do
			if typeof(c) == "RBXScriptConnection" then pcall(function() c:Disconnect() end)
			elseif type(c) == "function" then pcall(c) end
		end
		table.clear(cleanupConns)
		if uiRoot then pcall(function() uiRoot:Destroy() end); uiRoot = nil end
		if sfxFolder then pcall(function() sfxFolder:Destroy() end); sfxFolder = nil end
	end
end

local function isActive(): boolean
	return not isStopped and (not getgenv or getgenv().APL_TRADER_RUN_ID == myRunId)
end

-- ============================================================================
-- HTTP Remote Loader for Script 1 (TradingAlgorithm.luau v12+)
-- ============================================================================
local REQ_FUNC = request or http_request or (http and http.request) or (syn and syn.request)
local hasWrite, hasRead, hasIsFile = (type(writefile) == "function"), (type(readfile) == "function"), (type(isfile) == "function")

local function loadRemoteAlgo(): (any, string)
	-- Validate URL
	if type(ALGO_URL) ~= "string" or ALGO_URL == "" or ALGO_URL:find("YOUR_USER", 1, true) then
		return nil, "FAILED (Set ALGO_URL)"
	end
	local sep = ALGO_URL:find("?", 1, true) and "&cb=" or "?cb="
	local fetchUrl = ALGO_URL .. sep .. tostring(os.time())

	local rawBody = nil

	-- Try 1: REQ_FUNC (request / http_request / syn.request)
	if type(REQ_FUNC) == "function" then
		local okR, res = pcall(REQ_FUNC, { Url = fetchUrl, Method = "GET" })
		if okR and type(res) == "table" then
			local statusOk = (res.StatusCode == 200) or (res.Success == true)
			if statusOk and type(res.Body) == "string" and #res.Body > 0 then
				rawBody = res.Body
			end
		end
	end

	-- Try 2: game:HttpGet fallback (fully guarded)
	if not rawBody then
		if type(game) == "table" and type(game.HttpGet) == "function" then
			local okG, resG = pcall(game.HttpGet, game, fetchUrl)
			if okG and type(resG) == "string" and #resG > 0 then
				rawBody = resG
			end
		end
	end

	-- Try 3: Local file fallback
	if not rawBody and hasRead and hasIsFile and isfile("TradingAlgorithm.luau") then
		local okF, loc = pcall(readfile, "TradingAlgorithm.luau")
		if okF and type(loc) == "string" and #loc > 500 then
			rawBody = loc
		end
	end

	-- Validate we have source
	if type(rawBody) ~= "string" or #rawBody < 500 then
		return nil, "FAILED (No source retrieved)"
	end

	-- Validate loadstring exists and is a function
	if type(loadstring) ~= "function" then
		return nil, "FAILED (loadstring not available in this executor)"
	end

	-- Compile with a chunk name for better stack traces
	local chunkName = "TradingAlgorithm_" .. tostring(os.time()):sub(-6)
	local fn, synErr = loadstring(rawBody, chunkName)
	if type(fn) ~= "function" then
		return nil, "Compile error: " .. tostring(synErr or "unknown")
	end

	-- Execute safely inside pcall
	local ok, modOrErr = pcall(fn)
	if not ok then
		return nil, "Runtime error: " .. tostring(modOrErr or "unknown")
	end

	-- Validate module interface (v12+ required)
	if type(modOrErr) ~= "table" then
		return nil, "Invalid module (not a table)"
	end
	if type(modOrErr.AnalyzeMarketCell) ~= "function" then
		return nil, "Invalid module (missing AnalyzeMarketCell)"
	end
	if type(modOrErr.BuildChartSeriesAndClusters) ~= "function" then
		return nil, "Invalid module (missing BuildChartSeriesAndClusters)"
	end

	return modOrErr, "HTTP v" .. tostring(modOrErr.VERSION or "12")
end


-- ============================================================================
-- 3 Separate Timestamped JSON Databases (Schema v4 + 7-Day Pruner)
-- ============================================================================
local FILE_MARKET, FILE_LEARNING, FILE_MEMORY = "apl_market_history.json", "apl_learning_trades.json", "apl_memory_state.json"

-- One table for all persistence helpers (the main chunk is close to Luau's local limit)
local Store: any = { problems = {}, blocked = {} }

function Store.logPath(at: number): string return "apl_price_log_" .. os.date("%Y-%m-%d", at) .. ".jsonl" end

-- append-only journal: written the moment a price or graph point arrives, never trimmed
function Store.log(rec: any)
	if type(appendfile) ~= "function" or not hasWrite then return end
	rec.t = rec.t or os.time()
	pcall(function()
		local line, path = HttpService:JSONEncode(rec) .. "\n", Store.logPath(rec.t)
		if hasIsFile and not isfile(path) then writefile(path, line) else appendfile(path, line) end
	end)
end

local function readJsonFile(path: string): any?
	if not (hasRead and hasIsFile and isfile(path)) then return nil end
	local okR, raw = pcall(readfile, path)
	if okR and raw == "" then return nil end
	if okR and type(raw) == "string" then
		local okD, dec = pcall(function() return HttpService:JSONDecode(raw) end)
		if okD and type(dec) == "table" then return dec end
	end
	-- the file exists but will not load: keep a copy first, and never write over it if that fails
	local copy, saved = path:gsub("%.json$", "") .. "_unreadable_" .. os.time() .. ".json", false
	if okR and type(raw) == "string" and hasWrite then
		pcall(writefile, copy, raw)
		local okC, back = pcall(readfile, copy)
		saved = okC and back == raw
	end
	if not saved then Store.blocked[path] = true end
	table.insert(Store.problems, path .. (saved and (" would not load. Copy kept as " .. copy) or " would not load. It will not be overwritten."))
	return nil
end

local function writeJsonFile(path: string, tbl: any)
	if not hasWrite or Store.blocked[path] then return end
	local okE, enc = pcall(function() return HttpService:JSONEncode(tbl) end)
	if okE and type(enc) == "string" then pcall(writefile, path, enc) end
end

local function mergeDefaults(dst, src)
	for k, v in pairs(src) do
		if dst[k] == nil then dst[k] = type(v) == "table" and table.clone(v) or v
		elseif type(v) == "table" and type(dst[k]) == "table" then mergeDefaults(dst[k], v) end
	end
end

local MarketDB = { schemaVersion = 4, stats = {}, globalTradeTape = {} }
local LearningDB = {
	schemaVersion = 4,
	itemPerf = {}, ledger = {}, tradeAudit = {}, presetDeltas = {}, presetAuditLog = {}, hourStats = {}, unpairedBuys = {},
	predStats = {}, predHistory = {}, pendingPreds = {}, predLastQueued = {}, patternInsights = {}, patternLastLogged = {}, suggestionThoughts = {},
	timeCalibration = 1.0, sessionNetCache = 0,
	totals = {
		realizedNet = 0, flipNet = 0, flipWins = 0, flipLosses = 0,
		bagNet = 0, bagSales = 0, feesPaid = 0, taxPaid = 0, wins = 0, losses = 0,
		historySeeded = false, byStrategy = {},
	},
}
local MemoryDB = {
	schemaVersion = 4,
	config = {
		enabled = false, mode = "OVERDRIVE", speedMode = "ADAPTIVE",
		manualGemBudget = 0, compoundBudget = true,
		soundMode = "ALL", pendingSlotPolicy = "HOLD_SLOT", notifyMinimized = true,
		allowOppGrab = true, exactFastOnly = false, avoidEmptyAndFlooded = true,
		allowPriceProbing = true, strictConfidence = false, antiAfk = true,
		discordWebhook = "",
		autoSellStartup = false, includeAllBagStocks = false, keepOnePerPetGear = false, minDupKeep = 0,
		invSellPricing = "AUTO", marketRarityFilter = "ALL", marketCategoryFilter = "ALL",
		marketSortMode = "PROFIT", activityFilter = "ALL", learnedViewMode = "STATS",
		protectHighGradeBag = true,
		-- Charts Tab State
		uiPage = 120, uiMenu = 32, uiTop = 120, uiChart = 120,
		chartViewMode = 1, chartStyle = "LINES", chartIntervalSec = 1, chartScope = "ALL",
		chartRarity = "ALL", chartCategory = "ALL", chartSearch = "", chartFocusKey = nil,
		chartCluster = true, chartZoom = 1, chartIndEMA = true, chartIndBB = false,
		chartIndSR = true, chartIndVol = true, predHorizon = "1m",
		-- TradingView-Style Chart Selection Defaults
		chartKind = "Candles", chartTf = "AUTO", chartRsi = true, chartTheme = "CLASSIC",
		chartShowEma = true, chartShowSma = false, chartShowBb = false,
		chartShowVol = true, chartShowSr = true,
		chartEmaFast = 9, chartEmaSlow = 21, chartSmaPeriod = 14, chartRsiPeriod = 14,
		userSuggestions = {},
		rarityAllowBuy = { DIVINE=true, SECRET=true, LIMITED=true, MYTHIC=true, LEGENDARY=true, EPIC=true, RARE=true, COMMON=true, VANITY=true },
		rarityAllowSell = { DIVINE=true, SECRET=true, LIMITED=true, MYTHIC=true, LEGENDARY=true, EPIC=true, RARE=true, COMMON=true, VANITY=true },
		rarityConfirmSell = { DIVINE=true, SECRET=true, LIMITED=true },
		categoryAllow = { GEAR=true, PETS=true, CHARMS=true, SKINS=true, UNITS=true, ITEMS=true, PASSES=true },
		selectedInvSell = { ["stack:ekey"] = true },
		bagReserveQty = {}, excludedInvSell = {}, watchAlerts = {}, priceTargets = {},
	},
	activePositions = {}, pendingApprovals = {}, waitingToSell = {}, partialHolds = {}, equityCurve = {},
}

local prevSessionSnapshot: { [string]: any } = {}
do
	local m = readJsonFile(FILE_MARKET)
	if m then
		mergeDefaults(m, MarketDB); MarketDB = m; MarketDB.schemaVersion = 4
		-- items not seen for 7 days leave the live set (the bot treats them as new, as before) but stay in the file
		local cutoff = os.time() - 604800
		MarketDB.archive = MarketDB.archive or {}
		for tag, st in pairs(MarketDB.stats) do
			if type(st) ~= "table" then
				MarketDB.stats[tag] = nil
			elseif (tonumber(st.updatedAt) or 0) < cutoff then
				MarketDB.archive[tag] = MarketDB.archive[tag] or {}
				table.insert(MarketDB.archive[tag], st)
				MarketDB.stats[tag] = nil
			elseif (tonumber(st.market) or 0) > 0 then
				prevSessionSnapshot[tag] = { mkt = st.market, listed = st.listed or 0, ts = st.updatedAt or 0 }
			end
		end
	end
	local l = readJsonFile(FILE_LEARNING); if l then mergeDefaults(l, LearningDB); LearningDB = l; LearningDB.schemaVersion = 4 end
	local s = readJsonFile(FILE_MEMORY); if s then mergeDefaults(s, MemoryDB); MemoryDB = s; MemoryDB.schemaVersion = 4 end
end

local dirty = { market = false, learning = false, memory = false }
local lastFlush = { market = os.clock(), learning = os.clock(), memory = os.clock() }

local function flushJson(which: string, force: boolean?)
	if which == "market" and (dirty.market or force) then
		dirty.market = false; lastFlush.market = os.clock()
		while #MarketDB.globalTradeTape > 140 do table.remove(MarketDB.globalTradeTape) end
		MarketDB.savedAt = os.time()
		writeJsonFile(FILE_MARKET, MarketDB)
	elseif which == "learning" and (dirty.learning or force) then
		dirty.learning = false; lastFlush.learning = os.clock()
		while #LearningDB.ledger > 200 do table.remove(LearningDB.ledger, 1) end
		while #LearningDB.tradeAudit > 300 do table.remove(LearningDB.tradeAudit) end
		while #LearningDB.pendingPreds > 100 do table.remove(LearningDB.pendingPreds, 1) end
		writeJsonFile(FILE_LEARNING, LearningDB)
	elseif which == "memory" and (dirty.memory or force) then
		dirty.memory = false; lastFlush.memory = os.clock()
		while #MemoryDB.equityCurve > 2000 do table.remove(MemoryDB.equityCurve, 1) end
		MemoryDB.savedAt = os.time()
		writeJsonFile(FILE_MEMORY, MemoryDB)
	end
end

local function flushAllJson(force: boolean?)
	flushJson("memory", force); flushJson("learning", force); flushJson("market", force)
end

-- ============================================================================
-- Pre-Warmed 5-State Audio SFX (w/ Dedicated PROFIT Sound) + Discord Alerts
-- ============================================================================
local sfxVoices: { [string]: { list: { Sound }, idx: number, vol: number } } = {}
do
	local SFX_IDS = {
		CLICK  = { id = "rbxassetid://87437544236708",  vol = 0.35 },
		TRADE  = { id = "rbxassetid://17485275274",     vol = 0.50 },
		CANCEL = { id = "rbxassetid://897292373",       vol = 0.50 },
		NOTIFY = { id = "rbxassetid://90577351513883",  vol = 0.55 },
		PROFIT = { id = "rbxassetid://135165335432475", vol = 0.60 },
	}
	local fld = Instance.new("Folder"); fld.Name = "APL_SFX_Pool_V12"; fld.Parent = SoundService; sfxFolder = fld
	local allSounds = {}
	for k, meta in pairs(SFX_IDS) do
		local list = {}
		for v = 1, 3 do
			local snd = Instance.new("Sound"); snd.Name = "SFX_" .. k .. "_" .. v; snd.SoundId = meta.id; snd.Volume = 0; snd.Parent = fld
			list[v] = snd; allSounds[#allSounds + 1] = snd
		end
		sfxVoices[k] = { list = list, idx = 1, vol = meta.vol }
	end
	task.spawn(function()
		pcall(function() ContentProvider:PreloadAsync(allSounds) end)
		for _, snd in ipairs(allSounds) do pcall(function() snd:Play(); task.wait(0.02); snd:Stop() end) end
		for _, entry in pairs(sfxVoices) do for _, snd in ipairs(entry.list) do snd.Volume = entry.vol end end
	end)
end

local function playSfx(kind: string)
	local sm = MemoryDB.config.soundMode or "ALL"
	if sm == "MUTED" or (sm == "TRADES" and kind == "CLICK") then return end
	local entry = sfxVoices[kind]; if not entry then return end
	local snd = entry.list[entry.idx]; entry.idx = (entry.idx % #entry.list) + 1
	pcall(function() snd.Volume = entry.vol; snd.TimePosition = 0; snd:Play() end)
end

local discord = { q = {}, busy = false }
local function sendDiscordAlert(title: string, msg: string)
	local hook = MemoryDB.config.discordWebhook
	if type(REQ_FUNC) ~= "function" or type(hook) ~= "string" or not hook:match("^https://") then return end
	table.insert(discord.q, { title, msg })
	while #discord.q > 20 do table.remove(discord.q, 1) end
	if discord.busy then return end
	discord.busy = true
	task.spawn(function()
		while #discord.q > 0 do
			local m = table.remove(discord.q, 1)
		pcall(REQ_FUNC, {
			Url = hook, Method = "POST", Headers = { ["Content-Type"] = "application/json" },
			Body = HttpService:JSONEncode({ username = "APL Quant v12", content = "**" .. m[1] .. "**\n" .. m[2] }),
		})
			task.wait(2.5)
		end
		discord.busy = false
	end)
end

-- ============================================================================
-- Util Namespace (Formatters, Data & Accurate Exchange Math)
-- ============================================================================
local Util = {}
local parseCache: { [string]: any } = {}
local batchGuides: { [string]: { price: number?, byGrade: { [string]: number } } } = {}

function Util.fmtGems(n: number?): string
	if type(n) ~= "number" or n ~= n then return "0" end
	local rev = tostring(math.floor(math.abs(n) + 0.5)):reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if rev:sub(1, 1) == "," then rev = rev:sub(2) end
	return (n < 0 and "-" or "") .. rev
end

function Util.fmtCompact(n: number?): string
	if type(n) ~= "number" or n ~= n then return "0" end
	local a, sign = math.abs(n), (n < 0 and "-" or "")
	if a >= 1e9 then return string.format("%s%.2fB", sign, a / 1e9)
	elseif a >= 1e6 then return string.format("%s%.2fM", sign, a / 1e6)
	elseif a >= 1e3 then return string.format("%s%.1fK", sign, a / 1e3)
	else return sign .. tostring(math.floor(a + 0.5)) end
end

function Util.fmtDur(sec: number?): string
	if type(sec) ~= "number" or sec <= 0 then return "0s" end
	if sec < 60 then return string.format("%ds", math.floor(sec))
	elseif sec < 3600 then return string.format("%dm %02ds", math.floor(sec / 60), math.floor(sec % 60))
	else return string.format("%dh %02dm", math.floor(sec / 3600), math.floor((sec % 3600) / 60)) end
end

function Util.fmtHMS(sec: number): string
	local s = math.max(0, math.floor(sec))
	return string.format("%02dh %02dm %02ds", math.floor(s / 3600), math.floor((s % 3600) / 60), s % 60)
end

function Util.nowMs(): number return DateTime.now().UnixTimestampMillis end

function Util.getPData(): any
	if Mods.PD and type(Mods.PD.Get) == "function" then
		local ok, d = pcall(Mods.PD.Get); if ok and type(d) == "table" then return d end
	end
	return {}
end

function Util.getEx(pd: any?): any
	local d = pd or Util.getPData()
	return (type(d.exchange) == "table") and d.exchange or nil
end

function Util.getTaxRate(ex: any?): number
	return (ex and type(ex.TaxBps) == "number") and math.clamp(ex.TaxBps / 10000, 0, 0.5) or 0.10
end

function Util.getSellFee(info: any, qty: number, ex: any?): number
	if ex and type(ex.Fees) == "table" and Mods.Items and type(Mods.Items.Fee) == "function" then
		local f = Mods.Items.Fee(info, qty, ex.Fees); if type(f) == "number" then return f end
	end
	local fc = info and info.FeeClass or "low"
	if fc == "unit" then return 25000 * qty elseif fc == "divine" then return 25000 elseif fc == "secret" then return 10000
	elseif fc == "limited" then return 5000 elseif fc == "mythic" then return 2500 else return 500 end
end

function Util.calcNetProfit(buyP: number, sellP: number, qty: number, info: any, ex: any?): (number, number, number)
	local gross = sellP * qty; local tax = math.floor(gross * Util.getTaxRate(ex)); local fee = Util.getSellFee(info, qty, ex)
	return (gross - tax) - (buyP * qty) - fee, fee, tax
end

function Util.calcBreakeven(buyP: number, qty: number, info: any, ex: any?): number
	return math.ceil(((buyP * qty) + Util.getSellFee(info, qty, ex)) / (math.max(1, qty) * (1 - Util.getTaxRate(ex))))
end

function Util.parseKey(key: string): any
	if parseCache[key] ~= nil then return parseCache[key] or nil end
	local info = Mods.Items and Mods.Items.Parse(key) or nil; parseCache[key] = info or false; return info
end

function Util.glTag(key: string, g: number, l: number): string return string.format("%s|%d:%d", key, g, l) end

function Util.getPerf(key: string): any
	local p = LearningDB.itemPerf[key]
	if not p then
		p = {
			bidCount = 0, bidFills = 0, bidCancels = 0, consecBidCancels = 0, bidCooldownUntil = 0, bidBias = 0, sellBias = 0,
			emaBidSec = 240, sellCount = 0, sellFills = 0, sellLiqs = 0, emaSellSec = 900, p75SellSec = 1200,
			sellTimes = {}, probeBuckets = {}, totalNet = 0, consecLoss = 0, cooldownUntil = 0,
		}
		LearningDB.itemPerf[key] = p
	else
		if type(p.sellTimes) ~= "table" then p.sellTimes = {}; p.p75SellSec = p.emaSellSec or 1200 end
		if type(p.probeBuckets) ~= "table" then p.probeBuckets = {} end
		if p.consecBidCancels == nil then p.consecBidCancels = 0 end
		if p.bidCooldownUntil == nil then p.bidCooldownUntil = 0 end
		if p.bidBias == nil then p.bidBias = 0 end
		if p.sellBias == nil then p.sellBias = 0 end
	end
	return p
end

function Util.pushHist(arr: { number }, val: number, cap: number)
	arr[#arr + 1] = val; while #arr > cap do table.remove(arr, 1) end
end

function Util.computeP75(samples: { number }, fallback: number): number
	if #samples == 0 then return fallback end
	local s = table.clone(samples); table.sort(s); return s[math.clamp(math.ceil(#s * 0.75), 1, #s)]
end

function Util.getRemLimit(info: any, ex: any): (number, number?)
	if not ex or type(ex.GroupLimits) ~= "table" or not info then return 999, nil end
	local lim = type(ex.Limits) == "table" and ex.Limits[info.Group] or nil
	local cap = (lim and tonumber(lim.Limit)) or ex.GroupLimits[info.Group]
	return (cap and math.max(0, cap - (lim and (tonumber(lim.Used) or 0) or 0)) or 999), cap
end

function Util.getBatchGuide(key: string, kind: string, g: number): number
	local bg = batchGuides[key]; if not bg then return 0 end
	if kind == "graded" and bg.byGrade and bg.byGrade[tostring(g)] then return bg.byGrade[tostring(g)] end
	return tonumber(bg.price) or 0
end

function Util.estBidAccept(st: any, perf: any, bidPrice: number, fairRef: number, hot: boolean): (number, number)
	local denom = math.max(1, (perf.bidFills or 0) + (perf.bidCancels or 0))
	local bayes = ((perf.bidFills or 0) + 1.5) / (denom + 3.0)
	local comp = math.clamp(((fairRef > 0 and bidPrice / fairRef or 0.8) - 0.55) / 0.40, 0.08, 0.95)
	local bonus = ((st.listed or 0) >= 5 and 0.06 or 0) + (((st.bid or 0) > 0 and bidPrice >= st.bid) and 0.12 or 0) + (hot and 0.06 or 0) + math.min(0.14, (st.churnPerHr or 0) * 0.01)
	return math.clamp(0.45 * bayes + 0.42 * comp + bonus, 0.10, 0.96), math.max(35, (perf.emaBidSec or 220) * (1.15 - 0.35 * comp) * (hot and 0.70 or 1.0))
end

function Util.estSellTime(st: any, perf: any, askPrice: number, fairRef: number, hot: boolean, timeScale: number?): (number, number, string)
	local ratio = (fairRef > 0) and (askPrice / fairRef) or 1.0
	local hint = (ratio < 0.95 and "FAST") or (ratio <= 1.05 and "LIKELY") or (ratio <= 1.20 and "SLOW") or "RISKY"
	local mult = (hint == "FAST" and 0.62) or (hint == "LIKELY" and 1.0) or (hint == "SLOW" and 1.85) or 3.2
	local qFactor = (st.ask and st.ask > 0 and askPrice < st.ask) and 0.72 or (1.0 + math.min(st.listed or 0, 200) / 180)
	local base = (perf.p75SellSec and perf.p75SellSec > 0) and (0.6 * perf.emaSellSec + 0.4 * perf.p75SellSec) or (perf.emaSellSec or 900)
	return (hint == "FAST" and 0.94) or (hint == "LIKELY" and 0.83) or (hint == "SLOW" and 0.60) or 0.35,
		math.clamp(base * mult * qFactor * (hot and 0.68 or 1.0) * (timeScale or 1.0), 45, 14400), hint
end

-- Fixed Deployable Budget (no double deduction of committed capital!)
function Util.getDeployableBudget(pd: any, ex: any, reserveFloor: number, effCap: number?): (number, number, number)
	local liquid = tonumber(pd.gems) or 0
	local lockedBuy, lockedSell = 0, 0
	if ex and type(ex.Offers) == "table" then
		for _, off in ipairs(ex.Offers) do
			if off.Side == "buy" and off.Status ~= "closed" then
				lockedBuy += math.max(0, (off.Qty - off.Filled)) * (tonumber(off.Price) or 0)
			elseif off.Side == "sell" and off.Status ~= "closed" then
				local pos = MemoryDB.activePositions[off.OfferId]
				if pos and pos.buyCost then lockedSell += pos.buyCost end
			end
		end
	end
	local committed = lockedBuy + lockedSell
	local avail = math.max(0, liquid - reserveFloor)
	local manual = tonumber(MemoryDB.config.manualGemBudget) or 0
	if manual <= 0 then return avail, liquid, committed end
	local cap = effCap or manual
	return math.min(avail, math.max(0, cap - committed)), liquid, committed
end

local Runtime = {
	placeCooldowns = {} :: { [string]: number },
	adaptiveGradeQueue = {} :: { { key: string, info: any, g: number, l: number } },
	adaptiveGradeQueued = {} :: { [string]: boolean },
	expressQueue = {} :: { { key: string, info: any, g: number, l: number } },
	postMortemQueue = {} :: { { key: string, g: number, l: number, cancelPrice: number, checkAt: number } },
	calibration = { ready = false, manualSkip = false, startedAt = os.clock(), scannedThisRun = {}, poolTotal = 1, sweptOnce = false, driftShown = false },
	rowByTag = {} :: { [string]: any },
	oppByTag = {} :: { [string]: any },
	needResort = false,
	wakeTradeLoop = false,
	movementVersion = 0,
	rankedOpportunities = {} :: { any },
	allMarketRows = {} :: { any },
	focusedMapCells = {} :: { any },
	marketPulse = { byRarity = {}, byCategory = {}, hottestRarity = "LEGENDARY", hottestCategory = "ITEMS", avgDemand = 0, totalUnitsHr = 0, globalBuyPressure = 50 },
	activitySummary = { tradesPerMin = 0, gemVolPerHr = 0, topVol = nil, topPump = nil, topDump = nil },
	topGemsPerHr = 0, inspectedTag = nil :: string?, dashGraph3Mode = "DEMAND", itemChartSub = "ASK",
	botStatus = "IDLE", statusMessage = "Calibrating market before trading...",
	processStage = "CALIBRATING", scannerHealth = "STARTING", chartsHealth = "LIVE (MOVEMENT)",
	scanSpeedPerSec = 0, scanWorkersActive = 12, scanCycleSec = 0, lastScanTickAt = os.clock(),
	sessionStartGems = tonumber(Util.getPData().gems) or 0, sessionStartedAt = os.clock(), sessionRealizedNet = 0,
	decisionFeed = {} :: { { text: string, col: Color3 } },
	uiDirty = { market = true, activity = true, trades = true, bag = true, rarity = true, logs = true, ctrl = true, charts = true },
	isMinimized = false, pulse1sSeries = {} :: { number }, profit1sSeries = {} :: { number },
	pulseEmaVal = 0, lastRecordedPulse = nil :: number?, lastRecordedProfit = nil :: number?,
	tradeBusy = false, tradeLockTs = 0,
}

local PAL = {
	black    = Color3.fromRGB(10, 11, 15),   obsidian = Color3.fromRGB(15, 17, 23),
	card     = Color3.fromRGB(22, 24, 32),   cardHi   = Color3.fromRGB(29, 32, 42),
	gold     = Color3.fromRGB(238, 190, 74), goldDim  = Color3.fromRGB(178, 142, 62),
	emerald  = Color3.fromRGB(56, 214, 136), amber    = Color3.fromRGB(255, 158, 64),
	crimson  = Color3.fromRGB(240, 82, 92),  purple   = Color3.fromRGB(185, 125, 255),
	cyan     = Color3.fromRGB(88, 196, 255),
	text     = Color3.fromRGB(240, 242, 248),dim      = Color3.fromRGB(142, 148, 168),
	border   = Color3.fromRGB(48, 44, 34),
}

local function acquireTradeLock(): boolean
	if Runtime.tradeBusy and (os.clock() - Runtime.tradeLockTs) < 12 then return false end
	Runtime.tradeBusy = true; Runtime.tradeLockTs = os.clock()
	return true
end

local function releaseTradeLock()
	Runtime.tradeBusy = false
end

local function pushDecision(msg: string, col: Color3?)
	table.insert(Runtime.decisionFeed, 1, { text = string.format("[%s] %s", os.date("%H:%M:%S"), msg), col = col or PAL.text })
	while #Runtime.decisionFeed > 50 do table.remove(Runtime.decisionFeed) end
end

local function recordAuditEvent(evType: string, itemKey: string, price: number, qty: number, st: any?, extra: { [string]: any }?)
	if type(LearningDB.tradeAudit) ~= "table" then LearningDB.tradeAudit = {} end
	local entry: any = {
		ts = os.time(), ev = evType, key = itemKey, price = price, qty = qty,
		ask = st and (st.ask or 0) or 0, bid = st and (st.bid or 0) or 0, mkt = st and (st.market or 0) or 0,
		listed = st and (st.listed or 0) or 0, dem = st and (st.demandScore or 0) or 0,
	}
	if type(extra) == "table" then for k, v in pairs(extra) do entry[k] = v end end
	table.insert(LearningDB.tradeAudit, 1, entry)
	while #LearningDB.tradeAudit > 300 do table.remove(LearningDB.tradeAudit) end
	dirty.learning = true
end

local function computeWindowProfit(winSec: number): number
	local cutoff, sum = os.time() - winSec, 0
	for i = #LearningDB.ledger, 1, -1 do
		local tr = LearningDB.ledger[i]; if (tr.ts or 0) < cutoff then break end; sum += (tr.net or 0)
	end
	return sum
end

local function computeUnrealizedPnl(ex: any?): number
	if not ex or type(ex.Offers) ~= "table" then return 0 end
	local unrl = 0
	for _, off in ipairs(ex.Offers) do
		if off.Side == "sell" and off.Status ~= "closed" then
			local pos = MemoryDB.activePositions[off.OfferId]
			if pos and pos.buyPrice and pos.buyPrice > 0 and not pos.isInvSell then
				local st = MarketDB.stats[Util.glTag(off.ItemKey, pos.g or 0, pos.l or 0)]
				local refExit = (st and (tonumber(st.bid) or 0) > 0 and tonumber(st.bid)) or (st and (tonumber(st.ask) or 0) > 0 and tonumber(st.ask)) or off.Price
				unrl += Util.calcNetProfit(pos.buyPrice, refExit, math.max(1, (off.Qty or 1) - (off.Filled or 0)), Util.parseKey(off.ItemKey), ex)
			end
		end
	end
	return unrl
end

local showPopupNotification: (title: string, msg: string, col: Color3, approvalId: string?) -> () = function() end
local triggerUiRefresh: () -> () = function() end

-- ============================================================================
-- Incremental Market Ingestion, Instant Analysis & User Suggestions
-- ============================================================================
local catMomentumCache: { val: any, ts: number } = { val = nil, ts = 0 }

local function makeAlgoContext(usableBudget: number)
	local nowC = os.clock()
	if not catMomentumCache.val or (nowC - catMomentumCache.ts) >= 5.0 then
		catMomentumCache.val = Algo.ComputeCategoryMomentum and Algo.ComputeCategoryMomentum(LearningDB, Util.parseKey) or nil
		catMomentumCache.ts = nowC
	end
	return {
		PetsMod = Mods.Pets, EquipMod = Mods.Equip, DefsMod = Mods.Defs, MetaMod = Mods.Meta,
		usableBudget = usableBudget, parseKey = Util.parseKey, getRemainingGroupLimit = Util.getRemLimit,
		getPerf = Util.getPerf, getBatchGuide = Util.getBatchGuide,
		getBaseStat = function(k: string) return MarketDB.stats[Util.glTag(k, 0, 0)] end,
		catMomentum = catMomentumCache.val,
		getStaticGuide = function(k: string) return Mods.Guides and tonumber(Mods.Guides[k]) or 0 end,
		getSellFee = Util.getSellFee, getTaxRate = Util.getTaxRate, calcNetProfit = Util.calcNetProfit,
		estimateBidAccept = Util.estBidAccept, estimateSellTime = Util.estSellTime,
	}
end

local function updateCalibrationStatus()
	if Runtime.calibration.ready then return end
	if Runtime.calibration.manualSkip then
		Runtime.calibration.ready = true; pushDecision("Calibration overridden -> Trading READY", PAL.gold); return
	end
	local scanned = 0; for _ in pairs(Runtime.calibration.scannedThisRun) do scanned += 1 end
	local elapsed = os.clock() - Runtime.calibration.startedAt
	local minSwept = Runtime.calibration.sweptOnce or (scanned >= math.max(15, math.floor(Runtime.calibration.poolTotal * 0.80)))
	if minSwept and elapsed >= 8 then
		Runtime.calibration.ready = true
		if not Runtime.calibration.driftShown then
			Runtime.calibration.driftShown = true
			for _, note in ipairs(Algo.ComputeOfflineDrift(prevSessionSnapshot, MarketDB.stats)) do pushDecision(note, PAL.purple) end
		end
		pushDecision(string.format("Market Analyzed (%d cells in %.1fs) -> Trading READY!", scanned, elapsed), PAL.emerald)
	end
end

local function analyzeSingleCell(tag: string, st: any, pd: any?, ex: any?, pol: any?, ctx: any?)
	if type(st) ~= "table" or type(st.key) ~= "string" then return end
	local d = pd or Util.getPData(); local e = ex or Util.getEx(d)
	local p = pol or Algo.ComputeAdaptivePolicy(d, e, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
	local usable = Util.getDeployableBudget(d, e, p.reserveFloor, p.effCap)
	local c = ctx or makeAlgoContext(usable)

	local okA, row, cand = pcall(Algo.AnalyzeMarketCell, tag, st, e, p, MemoryDB.config, LearningDB, c)
	if okA and row then
		Runtime.rowByTag[tag] = row
		if cand and (Runtime.placeCooldowns[st.key] or 0) <= os.clock() then
			Runtime.oppByTag[tag] = cand
		else
			Runtime.oppByTag[tag] = nil
		end
		Runtime.needResort = true
	end
end

local function rebuildSummariesFromCache()
	local pd = Util.getPData(); local ex = Util.getEx(pd)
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
	if not Runtime.inspectedTag and #Runtime.focusedMapCells > 0 then Runtime.inspectedTag = Runtime.focusedMapCells[1].tag end

	-- Multi-Horizon Prediction Evaluator & User Suggestion Evaluator
	if type(Algo.RecordAndEvaluatePredictions) == "function" then
		local evCnt = Algo.RecordAndEvaluatePredictions(MarketDB.stats, allRows, LearningDB, os.time())
		if evCnt > 0 then dirty.learning = true end
	end
	if type(Algo.EvaluateUserSuggestions) == "function" then
		local activeByKey, ownedByKey = {}, {}
		if ex and type(ex.Offers) == "table" then for _, off in ipairs(ex.Offers) do activeByKey[off.ItemKey] = true end end
		if type(pd.gear) == "table" or type(pd.petBag) == "table" then
			-- Lightweight owned check for suggestions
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
	local pd = Util.getPData(); local ex = Util.getEx(pd)
	LearningDB.sessionNetCache = Runtime.sessionRealizedNet
	local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
	local usable = Util.getDeployableBudget(pd, ex, pol.reserveFloor, pol.effCap)
	local ctx = makeAlgoContext(usable)

	table.clear(Runtime.rowByTag); table.clear(Runtime.oppByTag)
	for tag, st in pairs(MarketDB.stats) do
		if type(st) == "table" and type(st.key) == "string" then
			analyzeSingleCell(tag, st, pd, ex, pol, ctx)
		end
	end
	rebuildSummariesFromCache()
end

local function recordMarketSample(tag: string, info: any, g: number, l: number, data: any)
	local st = MarketDB.stats[tag]; local nowSec = os.time()
	if not st then
		st = { key = info.Key, g = g, l = l, samples = 0, updatedAt = 0 }; MarketDB.stats[tag] = st
		local list = MarketDB.archive and MarketDB.archive[tag]
		local old = list and list[#list]
		if old and old.tf then st.tf, old.tf = old.tf, nil end
	end
	local rarity = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
	local category = Algo.ResolveCategory(info)
	local inferred, priceChanged = Algo.IngestTimestampedSample(st, info, g, l, data, nowSec, rarity, category)
	if Util.recordCandles then Util.recordCandles(tag, st) end
	if priceChanged then Store.log({ t = nowSec, tag = tag, key = st.key, mkt = st.market, ask = st.ask, bid = st.bid, listed = st.listed }) end

	Runtime.calibration.scannedThisRun[tag] = true
	updateCalibrationStatus()

	if #inferred > 0 then
		for _, tr in ipairs(inferred) do table.insert(MarketDB.globalTradeTape, 1, tr) end
		while #MarketDB.globalTradeTape > 140 do table.remove(MarketDB.globalTradeTape) end
		Runtime.uiDirty.activity = true
	end

	-- Adaptive Grade + Maxed Star/Level Probes (only when graded supply exists)
	if info.Kind == "graded" and g == 0 and (st.forSale or 0) > (st.listed or 0) then
		if not Runtime.adaptiveGradeQueued[info.Key] then
			Runtime.adaptiveGradeQueued[info.Key] = true
			for _, gg in ipairs({ 1, 2, 3, 4 }) do table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = gg, l = 0 }) end
			if info.Type == "pet" then table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 4, l = 5 })
			elseif info.Type == "gear" then
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 5, l = 0 })
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 4, l = 10 })
				table.insert(Runtime.adaptiveGradeQueue, { key = info.Key, info = info, g = 5, l = 10 })
			end
		end
	end

	-- Incremental real-time cell re-analysis + instant trade wake on actual movement!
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
		local tMsg = string.format("%s Ask=%s (<= %s)", info.Name, Util.fmtGems(askNow), Util.fmtGems(pt.buyAt))
		sendDiscordAlert("TARGET BUY HIT", tMsg)
		if MemoryDB.config.notifyMinimized and Runtime.isMinimized then showPopupNotification("TARGET BUY HIT!", tMsg, PAL.emerald, nil) end
	elseif MemoryDB.config.watchAlerts[info.Key] and (st.samples or 0) >= 2 then
		local ind = Algo.ComputeIndicators(st, (mktNow > 0 and mktNow) or math.max(1, askNow))
		if ind.squeeze or (ind.pctB <= 0.12 and askNow > 0 and mktNow > 0 and askNow < mktNow * 0.86) then
			if MemoryDB.config.notifyMinimized and Runtime.isMinimized then showPopupNotification("WATCH ALERT: " .. info.Name, ind.squeeze and "Supply Squeeze!" or ("Dip Ask: " .. Util.fmtGems(askNow)), PAL.gold, nil) end
		end
	end
	dirty.market = true
	return st
end

-- ============================================================================
-- History Bootstrap, Batch Guides (w/ Delta Express Trigger) & Bag Valuation
-- ============================================================================
local function syncHistoryBootstrap(force: boolean?)
	if LearningDB.totals.historySeeded and not force then return end
	local ok, s, res = pcall(function() return Rem.History:InvokeServer(nil) end)
	if not ok or not s or type(res) ~= "table" or type(res.Offers) ~= "table" then return end
	if force then
		for _, p in pairs(LearningDB.itemPerf) do
			p.bidCount = 0; p.bidFills = 0; p.bidCancels = 0; p.consecBidCancels = 0; p.bidCooldownUntil = 0
			p.sellCount = 0; p.sellFills = 0; p.sellLiqs = 0
		end
	end
	local sorted = table.clone(res.Offers)
	table.sort(sorted, function(a, b) return (tonumber(a.CreatedAtMs) or 0) < (tonumber(b.CreatedAtMs) or 0) end)
	for _, off in ipairs(sorted) do
		local k = tostring(off.ItemKey or "")
		if k ~= "" then
			local perf = Util.getPerf(k)
			local dur = math.max(15, ((tonumber(off.ClosedAtMs) or 0) - (tonumber(off.CreatedAtMs) or 0)) / 1000)
			if off.Side == "buy" then
				perf.bidCount += 1
				if off.CloseReason == "filled" then perf.bidFills += 1; perf.consecBidCancels = 0; perf.emaBidSec = perf.emaBidSec * 0.65 + dur * 0.35
				else perf.bidCancels += 1; perf.consecBidCancels = (perf.consecBidCancels or 0) + 1 end
			elseif off.Side == "sell" then
				perf.sellCount += 1
				if off.CloseReason == "filled" then
					perf.sellFills += 1; perf.emaSellSec = perf.emaSellSec * 0.65 + dur * 0.35
					Util.pushHist(perf.sellTimes, dur, 20); perf.p75SellSec = Util.computeP75(perf.sellTimes, perf.emaSellSec)
				end
			end
		end
	end
	LearningDB.totals.historySeeded = true; dirty.learning = true; flushJson("learning", true); Runtime.uiDirty.logs = true
end

local function refreshBatchGuidesParallel()
	if not Mods.Items then return end
	local pd = Util.getPData(); local ex = Util.getEx(pd)
	local allowed, paidOk = (ex and type(ex.Items) == "table") and ex.Items or { "*" }, (pd.paidOk == true)
	local batchMax = Mods.Contract and Mods.Contract.MAX_GUIDE_KEYS or 50
	local keys = {}
	for _, info in ipairs(Mods.Items.All()) do if Mods.Items.IsEnabled(info, allowed, paidOk) then keys[#keys + 1] = info.Key end end
	local remaining, got = 0, 0
	for i = 1, #keys, batchMax do
		local chunk = {}; for j = i, math.min(#keys, i + batchMax - 1) do chunk[#chunk + 1] = keys[j] end
		remaining += 1
		task.spawn(function()
			local ok, s, prices, extra = pcall(function() return Rem.Guide:InvokeServer(chunk) end)
			if ok and s and type(prices) == "table" then
				got += 1
				for _, k in ipairs(chunk) do
					local p = tonumber(prices[k]); local exRow = type(extra) == "table" and extra[k] or nil
					local byG = (Mods.Contract and type(exRow) == "table") and Mods.Contract.ReadGuideByGrade(exRow.GuideByGrade) or {}
					local prev = batchGuides[k]
					if prev and prev.price and p and p > 0 and math.abs(p - prev.price) / prev.price >= 0.01 then
						local info = Util.parseKey(k)
						if info and #Runtime.expressQueue < 60 then
							table.insert(Runtime.expressQueue, { key = k, info = info, g = 0, l = 0 })
						end
					end
					batchGuides[k] = { price = (p and p > 0) and p or nil, byGrade = byG }
				end
			end
			remaining -= 1
		end)
	end
	local t0 = os.clock(); while remaining > 0 and (os.clock() - t0) < 3.5 and isActive() do task.wait(0.05) end
	return got
end

local function getOwnedSellables(): { any }
	local out = {}; if not Mods.Items then return out end
	local pd = Util.getPData(); local ex = Util.getEx(pd)
	local allowed, paidOk = (ex and type(ex.Items) == "table") and ex.Items or { "*" }, (pd.paidOk == true)

	if Mods.Pets and type(Mods.Pets.Stack) == "table" and type(Mods.Pets.Eggs) == "function" then
		for stackKey in pairs(Mods.Pets.Stack) do
			local key = Mods.Items.KeyOfStack and Mods.Items.KeyOfStack(stackKey) or nil
			local cnt = Mods.Pets.Eggs(pd, stackKey) or 0
			local info = key and Util.parseKey(key) or nil
			if info and cnt > 0 and Mods.Items.IsEnabled(info, allowed, paidOk) then
				local rName, rCol = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
				out[#out + 1] = { selectId = key, key = key, info = info, count = cnt, g = 0, l = 0, npcVal = 0, hot = Algo.IsHot(key, info), rarity = rName, rarCol = rCol, category = Algo.ResolveCategory(info) }
			end
		end
	end

	local copies, countsByKey = {}, {}
	local function addCopy(kind: string, cid: string, rawObj: any)
		if (type(rawObj) == "table" and rawObj.lk) or (kind == "pet" and cid == pd.petId) then return end
		local thing = Mods.Auction and Mods.Auction.Pick(pd, { k = kind, id = cid, n = 1 }) or nil
		local key = thing and Mods.Items.KeyOfThing(thing) or nil
		local info = key and Util.parseKey(key) or nil
		if info and Mods.Items.IsEnabled(info, allowed, paidOk) then
			local g, l = Mods.Items.GradeOf(thing)
			local npc = (kind == "pet" and Mods.Pets and Mods.Pets.SellValue) and (Mods.Pets.SellValue(rawObj) or 0) or 0
			local rName, rCol = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
			countsByKey[key] = (countsByKey[key] or 0) + 1
			copies[#copies + 1] = { selectId = cid, key = key, info = info, count = 1, copyId = cid, g = g or 0, l = l or 0, npcVal = npc, hot = Algo.IsHot(key, info), rarity = rName, rarCol = rCol, category = Algo.ResolveCategory(info) }
		end
	end
	if type(pd.gear) == "table" then for cid, obj in pairs(pd.gear) do addCopy("gear", cid, obj) end end
	if type(pd.petBag) == "table" then for cid, obj in pairs(pd.petBag) do addCopy("pet", cid, obj) end end

	table.sort(copies, function(a, b) if a.key == b.key then return (a.g ~= b.g) and (a.g > b.g) or (a.l > b.l) end; return a.info.Name < b.info.Name end)
	local keptCount, minDupKeep = {}, tonumber(MemoryDB.config.minDupKeep) or 0
	local effKeep = MemoryDB.config.keepOnePerPetGear and math.max(1, minDupKeep) or minDupKeep
	for _, c in ipairs(copies) do
		keptCount[c.key] = (keptCount[c.key] or 0) + 1
		if effKeep > 0 and keptCount[c.key] <= effKeep then c.reservedOneCopy = true end
		out[#out + 1] = c
	end
	table.sort(out, function(a, b) if a.hot ~= b.hot then return a.hot end; if a.info.Name == b.info.Name then return (a.g or 0) > (b.g or 0) end; return a.info.Name < b.info.Name end)
	return out
end

local function isSellBlockedByRules(rarity: string, category: string, isBag: boolean, g: number?, l: number?): (boolean, string?)
	local cfg = MemoryDB.config
	if cfg.rarityAllowSell[rarity] == false then return true, "Sell Off (" .. rarity .. ")" end
	if cfg.categoryAllow and cfg.categoryAllow[category] == false then return true, "Category Off (" .. category .. ")" end
	if isBag and cfg.protectHighGradeBag and ((g or 0) >= 4 or (l or 0) >= 4) then return true, "High Grade/Stars Protected" end
	return false, nil
end

local function computeInvAskPrice(entry: any, ex: any?): (number, number)
	local info = entry.info; local st = MarketDB.stats[Util.glTag(entry.key, entry.g, entry.l)]
	local online, bg = (info.Kind == "fungible") and Algo.GetOnlinePrior(info) or 0, Util.getBatchGuide(entry.key, info.Kind, entry.g)
	local mkt = ((st and tonumber(st.market) or 0) > 0 and tonumber(st.market)) or ((st and tonumber(st.recent) or 0) > 0 and tonumber(st.recent)) or ((st and tonumber(st.guide) or 0) > 0 and tonumber(st.guide)) or bg or online
	local ask, bid, pMode = st and (tonumber(st.ask) or 0) or 0, st and (tonumber(st.bid) or 0) or 0, MemoryDB.config.invSellPricing or "AUTO"

	local unitAsk = 0
	if pMode == "QUICK" then unitAsk = (bid > 0 and (mkt <= 0 or bid >= mkt * 0.85)) and bid or ((ask > 1) and (ask - 1) or math.floor(mkt * 0.93))
	elseif pMode == "MAX" then unitAsk = math.max(ask, mkt, online)
	else unitAsk = (ask > 1 and (mkt <= 0 or ask <= mkt * 1.15)) and (ask - 1) or (mkt > 0 and math.floor(mkt * 0.96) or ask) end
	unitAsk = Algo.AvoidRoundWall(math.max(1, math.floor(unitAsk)), false)

	local reserveKeep = tonumber((MemoryDB.config.bagReserveQty or {})[entry.key]) or 0
	local available = entry.copyId and (entry.reservedOneCopy and 0 or 1) or math.max(0, entry.count - reserveKeep)
	local remLim = Util.getRemLimit(info, ex)
	return unitAsk, math.max(0, math.min(available, Mods.Contract and Mods.Contract.MAX_QTY or 10000, remLim))
end

-- ============================================================================
-- User Suggestion Manager (Buy / Sell / Focus / Target)
-- ============================================================================
local function addUserSuggestion(itemKey: string, name: string, action: string, targetPrice: number?)
	if type(MemoryDB.config.userSuggestions) ~= "table" then MemoryDB.config.userSuggestions = {} end
	local list = MemoryDB.config.userSuggestions
	for _, sg in ipairs(list) do
		if sg.key == itemKey and sg.action == action then
			sg.targetPrice = targetPrice or sg.targetPrice
			sg.ts = os.time(); sg.active = true
			if action == "TARGET" and targetPrice then MemoryDB.config.priceTargets[itemKey] = { buyAt = targetPrice } end
			dirty.memory = true; flushJson("memory", true); rebuildSummariesFromCache(); triggerUiRefresh(); return
		end
	end
	table.insert(list, 1, {
		id = itemKey .. "_" .. action .. "_" .. tostring(math.random(100, 999)),
		key = itemKey, name = name or itemKey, action = action, targetPrice = targetPrice, ts = os.time(), active = true,
	})
	while #list > 30 do table.remove(list) end
	if action == "TARGET" and targetPrice then MemoryDB.config.priceTargets[itemKey] = { buyAt = targetPrice } end
	if action == "SELL" then MemoryDB.config.selectedInvSell[itemKey] = true end
	local info = Util.parseKey(itemKey)
	if info then table.insert(Runtime.expressQueue, 1, { key = itemKey, info = info, g = 0, l = 0 }) end
	pushDecision(string.format("User Suggested [%s] %s%s", action, name or itemKey, targetPrice and (" @ " .. Util.fmtCompact(targetPrice)) or ""), PAL.gold)
	dirty.memory = true; flushJson("memory", true); rebuildRankings(); Runtime.wakeTradeLoop = true; triggerUiRefresh()
end

local function removeUserSuggestion(sugId: string)
	local list = MemoryDB.config.userSuggestions
	if type(list) ~= "table" then return end
	for i = #list, 1, -1 do
		if list[i].id == sugId then
			local sg = list[i]
			if sg.action == "TARGET" and MemoryDB.config.priceTargets then MemoryDB.config.priceTargets[sg.key] = nil end
			table.remove(list, i)
			pushDecision("Removed suggestion: " .. tostring(sg.action) .. " " .. tostring(sg.name), PAL.dim)
			break
		end
	end
	dirty.memory = true; flushJson("memory", true); rebuildSummariesFromCache(); triggerUiRefresh()
end

local function clearAllUserSuggestions()
	MemoryDB.config.userSuggestions = {}
	LearningDB.suggestionThoughts = {}
	dirty.memory = true; flushJson("memory", true); rebuildSummariesFromCache(); triggerUiRefresh()
end

-- ============================================================================
-- Trading Actions, Race-Free Order Lock, Audit Trail & Post-Mortems
-- ============================================================================
local function snapshotBagIds(pd: any, kind: string): { [string]: boolean }
	local set = {}; local tbl = (kind == "gear") and pd.gear or pd.petBag
	if type(tbl) == "table" then for cid in pairs(tbl) do set[cid] = true end end
	return set
end

local function findReturnedCopyId(pd: any, kind: string, beforeSet: { [string]: boolean }?, preferredCid: string?, itemKey: string): string?
	local tbl = (kind == "gear") and pd.gear or pd.petBag; if type(tbl) ~= "table" then return nil end
	if preferredCid and tbl[preferredCid] ~= nil then return preferredCid end
	if beforeSet then
		for cid in pairs(tbl) do
			if not beforeSet[cid] then
				if Mods.Items and Mods.Auction then
					local thing = Mods.Auction.Pick(pd, { k = kind, id = cid, n = 1 })
					if thing and Mods.Items.KeyOfThing(thing) == itemKey then return cid end
				else return cid end
			end
		end
	end
	return nil
end

local function pushUnpairedBuy(itemKey: string, price: number, qty: number) end -- cost lives in costLots

local function recordEquityPoint(pd: any?, ex: any?)
	local d = pd or Util.getPData(); local e = ex or Util.getEx(d)
	local _, liquid, committed = Util.getDeployableBudget(d, e, 0)
	MemoryDB.equityCurve[#MemoryDB.equityCurve + 1] = { ts = os.time(), eq = liquid + committed, net = Runtime.sessionRealizedNet }
	dirty.memory = true
end

local function queueExpressRescan(itemKey: string, info: any, g: number, l: number)
	if not info then return end
	table.insert(Runtime.expressQueue, 1, { key = itemKey, info = info, g = g or 0, l = l or 0 })
end

-- [FIX] Cost book: purchase cost and listing fees live here, not on the listing,
-- so they survive failed relists, bag re-sells, restarts and missing positions.
function Util.addLot(key: string, qty: number, price: number, owner: string?)
	LearningDB.costLots = LearningDB.costLots or {}
	LearningDB.costLots[key] = LearningDB.costLots[key] or {}
	table.insert(LearningDB.costLots[key], { qty = qty, price = price, own = owner or "bot" })
	dirty.learning = true
end

function Util.peekCost(key: string): number?
	local lots = LearningDB.costLots and LearningDB.costLots[key]
	return lots and lots[1] and lots[1].price or nil
end

function Util.takeCost(key: string, qty: number, owner: string?): number
	local lots = LearningDB.costLots and LearningDB.costLots[key]
	local total = 0
	for pass = 1, 2 do -- the seller's own lots first, then any
		local i = 1
		while lots and lots[i] and qty > 0 do
			if pass == 2 or (lots[i].own or "bot") == (owner or "bot") then
				local n = math.min(qty, lots[i].qty)
				total += n * lots[i].price
				lots[i].qty -= n; qty -= n
				if lots[i].qty <= 0 then table.remove(lots, i) else i += 1 end
			else i += 1 end
		end
	end
	dirty.learning = true
	return total
end

function Util.addFee(key: string, fee: number)
	LearningDB.feeDebt = LearningDB.feeDebt or {}
	LearningDB.feeDebt[key] = (LearningDB.feeDebt[key] or 0) + fee
	dirty.learning = true
end

function Util.takeFees(key: string): number
	local fee = LearningDB.feeDebt and LearningDB.feeDebt[key] or 0
	if LearningDB.feeDebt then LearningDB.feeDebt[key] = nil end
	return fee
end

-- [EXPOSURE CAP] gems already tied up in one item (held stock + open buys)
function Util.itemHeld(key: string, ex: any?): number
	local held = 0
	for _, lot in ipairs((LearningDB.costLots and LearningDB.costLots[key]) or {}) do held += lot.qty * lot.price end
	for _, off in ipairs((ex and ex.Offers) or {}) do
		if off.ItemKey == key and off.Side == "buy" and off.Status ~= "closed" then
			held += math.max(0, off.Qty - off.Filled) * off.Price
		end
	end
	return held
end

function Util.itemRoom(key: string, pd: any, ex: any): number
	local _, liquid, committed = Util.getDeployableBudget(pd, ex, 0)
	local cap = (liquid + committed + (Runtime.ultraStock or 0)) * (tonumber(MemoryDB.config.maxItemPct) or 25) / 100
	return math.max(0, cap - Util.itemHeld(key, ex))
end

-- [PROFIT REPORT]
function Util.profitReport(): string
	local t, tied, openPL = LearningDB.totals, 0, 0
	for key, lots in pairs(LearningDB.costLots or {}) do
		local st = MarketDB.stats[Util.glTag(key, 0, 0)]
		local px = st and tonumber(st.market) or 0
		for _, lot in ipairs(lots) do
			local cost = lot.qty * lot.price
			tied += cost
			if px > 0 then openPL += math.floor(px * lot.qty * 0.9) - cost end
		end
	end
	return string.format("Trades:%s | Bag:%s | Fees:%s\nTied up:%s | Unsold P/L (before fees):%s",
		Util.fmtCompact(t.flipNet or 0), Util.fmtCompact(t.bagNet or 0), Util.fmtCompact(t.feesPaid or 0),
		Util.fmtCompact(tied), Util.fmtCompact(openPL))
end

function Util.lossHit(): boolean
	local lim = tonumber(MemoryDB.config.lossLimit) or 0
	if lim <= 0 then
		local curve = MemoryDB.equityCurve
		lim = curve[#curve] and curve[#curve].eq * 0.02 or 0
	end
	return lim > 0 and ((LearningDB.tradeDaily or {})[os.date("%Y-%m-%d")] or 0) <= -lim
end

function Util.botAllowed(): boolean
	return not Runtime.manualMode and not MemoryDB.config.paper
end

function Util.ownerOf(id: string): string
	local v = (MemoryDB.config.manualOffers or {})[id]
	return v == true and "you" or v or "bot"
end

-- stock you or a strategy bought: bag auto-sell must leave it alone
function Util.reserved(key: string): number
	local n = 0
	for _, lot in ipairs((LearningDB.costLots and LearningDB.costLots[key]) or {}) do
		if lot.own and lot.own ~= "bot" then n += lot.qty end
	end
	return n
end

-- [ORDER GATEWAY] every order in the script passes through here
do
	local raw = Rem.Place
	Rem.Place = { InvokeServer = function(_, payload: any)
		if MemoryDB.config.paper then return false, "paper mode is on" end
		if payload.Side == "buy" then
			if Util.lossHit() then return false, "daily loss limit reached" end
			local pd = Util.getPData()
			if payload.Price * payload.Qty > Util.itemRoom(payload.ItemKey, pd, Util.getEx(pd)) then return false, "over the per-item cap" end
		end
		local manual = payload._manual
		payload._manual = nil
		if manual then return raw:InvokeServer(payload) end
		if Runtime.reserveSlot then
			local ex = Util.getEx(Util.getPData())
			local mine = false
			for _, o in ipairs(ex and ex.Offers or {}) do if Util.ownerOf(o.OfferId) == "you" then mine = true end end
			if ex and not mine and (ex.SlotsUsed or 0) + (Runtime.botPlacing or 0) >= (ex.SlotCap or 3) - 1 then
				return false, "slot reserved for manual trading"
			end
		end
		Runtime.botPlacing = (Runtime.botPlacing or 0) + 1
		local out = table.pack(pcall(function() return raw:InvokeServer(payload) end))
		Runtime.botPlacing -= 1
		if not out[1] then error(out[2], 0) end
		return table.unpack(out, 2, out.n)
	end }
end

function Util.crashing(key: string): boolean
	local st = MarketDB.stats[Util.glTag(key, 0, 0)]
	local ev = st and st.movementEvents
	return ev ~= nil and #ev >= 6 and ev[#ev].c < ev[#ev - 5].c * 0.85
end

function Util.queueOrder(side: string, it: any, price: number, qty: number)
	MemoryDB.config.queue = MemoryDB.config.queue or {}
	table.insert(MemoryDB.config.queue, { side = side, key = it.key, g = it.g, l = it.l, copyId = it.copyId, price = price, qty = qty, t = os.time() })
	dirty.memory = true
end

local function recordCompletedFlip(itemKey: string, buyP: number, sellP: number, qty: number, fee: number, tax: number, net: number, holdSec: number, pos: any)
	local perf = Util.getPerf(itemKey)
	perf.sellCount += 1; perf.totalNet += net
	local isBagSale = (pos and pos.isInvSell == true) and (buyP <= 0)
	local sTag = (pos and pos.strategyTag) or (isBagSale and "BAG" or (pos and pos.mode or "PROFIT"))

	if net >= 0 then
		perf.sellFills += 1; perf.consecLoss = 0
		perf.emaSellSec = perf.emaSellSec * 0.70 + math.max(15, holdSec) * 0.30
		Util.pushHist(perf.sellTimes, holdSec, 20); perf.p75SellSec = Util.computeP75(perf.sellTimes, perf.emaSellSec)
		LearningDB.totals.wins += 1
		if not isBagSale then LearningDB.totals.flipWins = (LearningDB.totals.flipWins or 0) + 1 end
	else
		perf.sellLiqs += 1; perf.consecLoss += 1; LearningDB.totals.losses += 1
		if not isBagSale then LearningDB.totals.flipLosses = (LearningDB.totals.flipLosses or 0) + 1 end
		if perf.consecLoss >= 2 then perf.cooldownUntil = os.time() + (900 * math.min(4, perf.consecLoss)) end
	end

	Algo.ApplySellRegret(perf, holdSec, pos and pos.predSellSec, pos and pos.wasInstantBid == true)

	LearningDB.totals.realizedNet += net
	if isBagSale then LearningDB.totals.bagNet = (LearningDB.totals.bagNet or 0) + net; LearningDB.totals.bagSales = (LearningDB.totals.bagSales or 0) + 1
	else LearningDB.totals.flipNet = (LearningDB.totals.flipNet or 0) + net end
	if type(LearningDB.totals.byStrategy) ~= "table" then LearningDB.totals.byStrategy = {} end
	LearningDB.totals.byStrategy[sTag] = (LearningDB.totals.byStrategy[sTag] or 0) + net
	LearningDB.totals.feesPaid += fee; LearningDB.totals.taxPaid += tax
	Runtime.sessionRealizedNet += net
	Runtime.movementVersion += 1
	LearningDB.sessionNetCache = Runtime.sessionRealizedNet

	local nowT = os.time()
	Algo.RecordHourlyLearning(LearningDB, nowT, net, holdSec)
	LearningDB.ledger[#LearningDB.ledger + 1] = {
		key = itemKey, buy = buyP, sell = sellP, qty = qty, fee = fee, tax = tax, net = net,
		holdSec = math.floor(holdSec), predSellSec = pos and pos.predSellSec or nil, predNet = pos and pos.predNet or nil,
		repriced = (pos and (pos.repriceStage or 0) > 0) or false, isBag = isBagSale,
		mode = pos and pos.mode or "PROFIT", strategyTag = sTag, ts = nowT,
	}
	local st = MarketDB.stats[Util.glTag(itemKey, pos and pos.g or 0, pos and pos.l or 0)]
	recordAuditEvent("SELL_FILLED", itemKey, sellP, qty, st, { net = net, buy = buyP, holdSec = math.floor(holdSec), mode = sTag, isProbe = (pos and pos.isProbe) == true })

	if holdSec <= 60 and net > 0 then queueExpressRescan(itemKey, Util.parseKey(itemKey), pos and pos.g or 0, pos and pos.l or 0) end
	if (#LearningDB.ledger % 6) == 0 then
		for _, t in ipairs(Algo.SelfModifyPresets(LearningDB)) do pushDecision("ALGO SELF-TUNE: " .. t, PAL.gold) end
	end

	-- Play dedicated PROFIT SFX (135165335432475) on profitable exit!
	playSfx(net > 0 and "PROFIT" or "TRADE")

	pushDecision(string.format("[%s] %s %s x%d -> %s net (%s)", sTag, net >= 0 and "SOLD" or "EXITED", itemKey, qty, Util.fmtGems(net), Util.fmtDur(holdSec)), net >= 0 and PAL.emerald or PAL.crimson)
	if math.abs(net) >= 100000 then sendDiscordAlert(net >= 0 and "PROFIT CLOSED" or "TRADE EXITED", string.format("%s x%d -> %s net (%s)", itemKey, qty, Util.fmtGems(net), Util.fmtDur(holdSec))) end
	if MemoryDB.config.notifyMinimized and Runtime.isMinimized and math.abs(net) >= 15000 then
		showPopupNotification(net >= 0 and "PROFIT CLOSED" or "TRADE EXITED", string.format("%s x%d: %s gems", itemKey, qty, Util.fmtGems(net)), net >= 0 and PAL.emerald or PAL.amber, nil)
	end
	recordEquityPoint(); dirty.learning = true; flushJson("learning", true); flushJson("memory", true); Runtime.uiDirty.logs = true
end

local function placeSellOrderDirect(itemKey: string, info: any, qty: number, sellPrice: number, posData: any, copyId: string?): boolean
	local pdNow = Util.getPData(); local exNow = Util.getEx(pdNow)
	if not exNow or (exNow.SlotsUsed or 0) >= (exNow.SlotCap or 3) then return false end
	local payload: any = { Side = "sell", ItemKey = itemKey, Qty = qty, Price = sellPrice }
	if copyId then payload.CopyId = copyId; payload.Qty = 1 end

	local feeNeeded = Util.getSellFee(info, payload.Qty, exNow)
	if (tonumber(pdNow.gems) or 0) < feeNeeded then return false end
	local pol = Algo.ComputeAdaptivePolicy(pdNow, exNow, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)

	Runtime.processStage = "LISTING SELL"
	local okP, sP, rP = pcall(function() return Rem.Place:InvokeServer(payload) end)
	if okP and sP and type(rP) == "table" and rP.OfferId then
		Util.addFee(itemKey, feeNeeded)
		local baseBuy = posData.buyPrice or 0
		local known = Util.peekCost(itemKey)
		if known then baseBuy = known; posData.isInvSell = false end
		MemoryDB.activePositions[rP.OfferId] = {
			itemKey = itemKey, side = "sell", g = posData.g or 0, l = posData.l or 0,
			qty = payload.Qty, price = sellPrice, buyPrice = baseBuy,
			buyCost = (posData.isInvSell or baseBuy <= 0) and 0 or (baseBuy * payload.Qty),
			feePaid = (posData.feePaid or 0) + feeNeeded,
			mode = posData.mode or pol.resolvedMode, strategyTag = posData.strategyTag,
			isProbe = posData.isProbe, wasInstantBid = posData.wasInstantBid,
			targetSell = sellPrice, predSellSec = posData.predSellSec,
			predNet = Util.calcNetProfit(baseBuy > 0 and baseBuy or sellPrice, sellPrice, payload.Qty, info, exNow),
			createdAtMs = posData.createdAtMs or Util.nowMs(),
			activeAtMs = tonumber(rP.ActiveAtMs) or (Util.nowMs() + 20000),
			repriceStage = posData.repriceStage or 0, copyId = payload.CopyId, isInvSell = posData.isInvSell,
		}
		recordAuditEvent("SELL_PLACED", itemKey, sellPrice, payload.Qty, MarketDB.stats[Util.glTag(itemKey, posData.g or 0, posData.l or 0)], { buy = baseBuy, mode = posData.strategyTag or pol.resolvedMode })
		playSfx("TRADE"); Runtime.placeCooldowns[itemKey] = os.clock() + 4
		Runtime.statusMessage = string.format("Listed %s x%d @ %s", info.Name, payload.Qty, Util.fmtCompact(sellPrice))
		pushDecision(string.format("Listed Sell: %s x%d @ %s", info.Name, payload.Qty, Util.fmtGems(sellPrice)), PAL.gold)
		dirty.memory = true; Runtime.uiDirty.trades = true; Runtime.uiDirty.bag = true
		return true
	end
	Runtime.placeCooldowns[itemKey] = os.clock() + 25
	return false
end

local function queueOrPlaceSell(itemKey: string, info: any, qty: number, sellPrice: number, posData: any, copyId: string?, skipConfirm: boolean?)
	local rarity, rarCol = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
	local blocked, why = isSellBlockedByRules(rarity, Algo.ResolveCategory(info), posData.isInvSell == true, posData.g, posData.l)
	if blocked then pushDecision(string.format("Skipped Sell %s (%s)", info.Name, why or "Locked"), rarCol); return end
	if not skipConfirm and not posData.confirmedOnce and (posData.repriceStage or 0) == 0 and MemoryDB.config.rarityConfirmSell[rarity] then
		local aid = itemKey .. "_" .. tostring(copyId or qty) .. "_" .. tostring(math.random(100, 999))
		MemoryDB.pendingApprovals[aid] = { id = aid, itemKey = itemKey, name = info.Name, rarity = rarity, qty = qty, sellPrice = sellPrice, copyId = copyId, posData = posData, createdAt = os.time() }
		pushDecision(string.format("Permission Needed: %s [%s] @ %s", info.Name, rarity, Util.fmtGems(sellPrice)), rarCol)
		sendDiscordAlert("APPROVAL NEEDED [" .. rarity .. "]", string.format("%s x%d @ %s", info.Name, qty, Util.fmtGems(sellPrice)))
		if MemoryDB.config.notifyMinimized and Runtime.isMinimized then showPopupNotification("CONFIRM SELL [" .. rarity .. "]", string.format("%s x%d @ %s", info.Name, qty, Util.fmtGems(sellPrice)), rarCol, aid)
		else playSfx("NOTIFY") end
		dirty.memory = true; Runtime.uiDirty.trades = true; return
	end
	placeSellOrderDirect(itemKey, info, qty, sellPrice, posData, copyId)
end

local function relistReturnedInventory(itemKey: string, info: any, qtyReturned: number, pos: any, beforeIds: { [string]: boolean }?)
	if not info or not pos then return end
	task.wait(0.20)
	local pdNow = Util.getPData(); local exNow = Util.getEx(pdNow)
	local cid = nil
	if info.Kind == "graded" then
		cid = findReturnedCopyId(pdNow, info.Type, beforeIds, pos.copyId, itemKey)
		if not cid then return end; qtyReturned = 1
	end

	if not pos.isInvSell and not pos.manualReprice then
		local okF, sF, fRes = pcall(function() return Rem.Guide:InvokeServer(itemKey, pos.g or 0, pos.l or 0) end)
		if okF and sF and type(fRes) == "table" then recordMarketSample(Util.glTag(itemKey, pos.g or 0, pos.l or 0), info, pos.g or 0, pos.l or 0, fRes) end
	end

	local pol = Algo.ComputeAdaptivePolicy(pdNow, exNow, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
	local ctx = makeAlgoContext(0)
	local st = MarketDB.stats[Util.glTag(itemKey, pos.g or 0, pos.l or 0)]
	local perf = Util.getPerf(itemKey)
	local chosenPrice, why, safeQty = pos.targetSell, "MANUAL_TARGET", qtyReturned

	if not pos.manualReprice then
		local liveMkt = st and (tonumber(st.market) or 0) or 0
		local liveAsk = st and (tonumber(st.ask) or 0) or 0
		local freshTarget = pos.targetSell or 1
		if not pos.isInvSell and liveAsk > 1 and liveMkt > 0 and liveAsk > freshTarget then
			freshTarget = Algo.AvoidRoundWall(math.min(liveAsk - 1, math.floor(liveMkt * (pol.sellMult or 0.98))), false)
		end
		chosenPrice, why, safeQty = Algo.PickBestSellPrice(pos.buyPrice or 0, qtyReturned, info, st, exNow, ctx, pol, freshTarget, pos.isInvSell, perf)
		if why == "TAKE_EXACT_BID" then pos.wasInstantBid = true end
	else
		pos.manualReprice = nil
	end

	if not chosenPrice then
		local wid = itemKey .. "_" .. tostring(cid or qtyReturned)
		MemoryDB.waitingToSell[wid] = { id = wid, itemKey = itemKey, qty = qtyReturned, copyId = cid, posData = pos }
		pushDecision("Holding " .. info.Name .. " until live Ask/Bid is profitable", PAL.amber)
		dirty.memory = true; Runtime.uiDirty.trades = true; return
	end

	if safeQty < qtyReturned and not cid then
		local wid = itemKey .. "_rem_" .. tostring(math.random(100, 999))
		MemoryDB.waitingToSell[wid] = { id = wid, itemKey = itemKey, qty = qtyReturned - safeQty, copyId = nil, posData = table.clone(pos) }
	end
	queueOrPlaceSell(itemKey, info, safeQty, chosenPrice, pos, cid, pos.confirmedOnce)
end

local function processWaitingToSellQueue()
	if not Util.botAllowed() then return end
	if not MemoryDB.config.enabled or (MemoryDB.config.speedMode == "NONE") then return end
	if not acquireTradeLock() then return end
	local okErr, err = pcall(function()
		local pd = Util.getPData(); local ex = Util.getEx(pd); if not ex or (ex.SlotsUsed or 0) >= (ex.SlotCap or 3) then return end
		local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
		local ctx = makeAlgoContext(0)

		for wid, w in pairs(MemoryDB.waitingToSell) do
			local info = Util.parseKey(w.itemKey); local st = MarketDB.stats[Util.glTag(w.itemKey, w.posData.g or 0, w.posData.l or 0)]
			if info and st then
				local px, why, safeQty = Algo.PickBestSellPrice(w.posData.buyPrice or 0, w.qty, info, st, ex, ctx, pol, w.posData.targetSell or 1, w.posData.isInvSell, Util.getPerf(w.itemKey))
				if px then
					if why == "TAKE_EXACT_BID" then w.posData.wasInstantBid = true end
					if safeQty < w.qty and not w.copyId then w.qty -= safeQty else MemoryDB.waitingToSell[wid] = nil end
					dirty.memory = true
					queueOrPlaceSell(w.itemKey, info, safeQty, px, w.posData, w.copyId, w.posData.confirmedOnce)
					return
				end
			end
		end
	end)
	releaseTradeLock()
	if not okErr then warn("[APL WaitSell]", err) end
end

local function collectAndProcessOffers()
	if not acquireTradeLock() then return end
	local okErr, err = pcall(function()
		local pd = Util.getPData(); local ex = Util.getEx(pd)
		if not ex or type(ex.Offers) ~= "table" then return end

		for _, off in ipairs(ex.Offers) do
			local label = MemoryDB.config.odds and MemoryDB.config.odds[off.OfferId]
			if label and off.Status == "closed" then
				MemoryDB.config.score = MemoryDB.config.score or {}
				local sc = MemoryDB.config.score[label] or { n = 0, hit = 0 }
				sc.n += 1; if (off.Filled or 0) >= off.Qty then sc.hit += 1 end
				MemoryDB.config.score[label] = sc; MemoryDB.config.odds[off.OfferId] = nil; dirty.memory = true
				if off.Side == "buy" and (off.Filled or 0) > 0 then if Util.fillBanner then Util.fillBanner(off.ItemKey) end end
			end
			if not isActive() then break end
			if off.Status ~= "hold" and ((off.ItemsBox or 0) > 0 or (off.GemsBox or 0) > 0) then
				Runtime.processStage = "COLLECTING"
				local info = Util.parseKey(off.ItemKey); local isGraded = (info and info.Kind == "graded")
				local beforeIds = isGraded and snapshotBagIds(Util.getPData(), info.Type) or nil

				local okC, sC, resC = pcall(function() return Rem.Collect:InvokeServer(off.OfferId) end)
				if okC and sC and isGraded and Mods.PD and type(Mods.PD.WaitForReplyData) == "function" then pcall(Mods.PD.WaitForReplyData) end

				if okC and sC and type(resC) == "table" then
					Runtime.uiDirty.trades = true; Runtime.uiDirty.bag = true
					local pos = MemoryDB.activePositions[off.OfferId]

					if off.Side == "sell" then
						local filled = tonumber(off.Filled) or 0
						if off.Status == "closed" and filled > 0 then
							local cost = Util.takeCost(off.ItemKey, filled, Util.ownerOf(off.OfferId))
							local bp = cost / filled
							local isInv = cost <= 0
							local _, oneFee, tax = Util.calcNetProfit(bp, off.Price, filled, info, ex)
							local fee = Util.takeFees(off.ItemKey)
							if fee <= 0 then fee = oneFee end -- listed before this fix
							local net = math.floor(off.Price * filled - tax - fee - cost)
							if cost > 0 and Util.learnUltra and Util.ownerOf(off.OfferId) == "ultra" then Util.learnUltra(off.ItemKey, net / cost) end
							LearningDB.daily = LearningDB.daily or {}
							local day = os.date("%Y-%m-%d"); LearningDB.daily[day] = (LearningDB.daily[day] or 0) + net
							if cost > 0 then LearningDB.tradeDaily = LearningDB.tradeDaily or {}; LearningDB.tradeDaily[day] = (LearningDB.tradeDaily[day] or 0) + net end
							showPopupNotification("ORDER FILLED", string.format("%s x%d · net %s", info.Name, filled, Util.fmtCompact(net)), PAL.gold, nil)
							playSfx("PROFIT")
							local holdSec = math.max(1, (Util.nowMs() - ((pos and (pos.activeAtMs or pos.createdAtMs)) or off.CreatedAtMs or Util.nowMs())) / 1000)
							recordCompletedFlip(off.ItemKey, isInv and 0 or bp, off.Price, filled, fee, tax, net, holdSec, pos or { isInvSell = isInv })
						end
						local returnedItems = tonumber(resC.Items) or 0
						if returnedItems > 0 and pos and (pos.repriceStage or 0) > 0 and (MemoryDB.config.enabled or pos.manualReprice or MemoryDB.config.autoSellStartup) then
							relistReturnedInventory(off.ItemKey, info, returnedItems, pos, beforeIds)
						end
						if off.Status == "closed" and (tonumber(resC.ItemsLeft) or 0) <= 0 then MemoryDB.activePositions[off.OfferId] = nil; dirty.memory = true end

					elseif off.Side == "buy" then
						local gotItems = tonumber(resC.Items) or 0
						if gotItems > 0 then
							playSfx("TRADE")
							local perf = Util.getPerf(off.ItemKey)
							perf.bidFills += 1; perf.consecBidCancels = 0; perf.bidCooldownUntil = 0
							local fillSec = math.max(5, (Util.nowMs() - ((pos and pos.createdAtMs) or off.CreatedAtMs or Util.nowMs())) / 1000)
							perf.emaBidSec = perf.emaBidSec * 0.70 + fillSec * 0.30
							if fillSec <= 90 then perf.bidBias = math.clamp((perf.bidBias or 0) - 0.01, -0.06, 0.06) end
							if pos and pos.isProbe and pos.probeBucket and perf.probeBuckets[pos.probeBucket] then
								perf.probeBuckets[pos.probeBucket].fills += 1
							end
							Util.addLot(off.ItemKey, gotItems, off.Price, Util.ownerOf(off.OfferId))
							recordAuditEvent("BUY_FILLED", off.ItemKey, off.Price, gotItems, MarketDB.stats[Util.glTag(off.ItemKey, pos and pos.g or 0, pos and pos.l or 0)], {
								fillSec = math.floor(fillSec), isProbe = (pos and pos.isProbe) == true, probeBucket = pos and pos.probeBucket,
							})
							if fillSec <= 60 then queueExpressRescan(off.ItemKey, info, pos and pos.g or 0, pos and pos.l or 0) end
							dirty.learning = true

							local totalQty = math.max(1, off.Qty or 1)
							if not isGraded and off.Status == "open" and ((off.Filled or gotItems) / totalQty) < 0.60 and (ex.SlotCap or 3) <= 3 then
								local ph = MemoryDB.partialHolds[off.OfferId] or { qty = 0, buyPrice = off.Price, pos = pos }
								ph.qty += gotItems; MemoryDB.partialHolds[off.OfferId] = ph; dirty.memory = true
								pushDecision(string.format("Buffered partial %s (%d/%d) to save slot", off.ItemKey, ph.qty, totalQty), PAL.dim)
							else
								local ph = MemoryDB.partialHolds[off.OfferId]
								local sellQty = gotItems + (ph and ph.qty or 0); MemoryDB.partialHolds[off.OfferId] = nil
								if pos and MemoryDB.config.enabled and info then
									pos.buyPrice = off.Price; relistReturnedInventory(off.ItemKey, info, sellQty, pos, beforeIds)
								else pushUnpairedBuy(off.ItemKey, off.Price, sellQty) end
							end
						elseif off.Status == "closed" and MemoryDB.partialHolds[off.OfferId] then
							local ph = MemoryDB.partialHolds[off.OfferId]; MemoryDB.partialHolds[off.OfferId] = nil
							if ph.qty > 0 and ph.pos and info and MemoryDB.config.enabled then
								ph.pos.buyPrice = ph.buyPrice; relistReturnedInventory(off.ItemKey, info, ph.qty, ph.pos, beforeIds)
							elseif ph.qty > 0 then pushUnpairedBuy(off.ItemKey, ph.buyPrice, ph.qty) end
						end
						if off.Status == "closed" and (tonumber(resC.ItemsLeft) or 0) <= 0 then MemoryDB.activePositions[off.OfferId] = nil; dirty.memory = true end
					end
				end
				task.wait(0.15)
			end
		end

		-- [FIX] drop positions whose offer no longer exists (2 min grace for new ones)
		local latest = Util.getEx(Util.getPData())
		if latest and type(latest.Offers) == "table" then
			local live = {}
			for _, off in ipairs(latest.Offers) do live[off.OfferId] = true end
			for id, pos in pairs(MemoryDB.activePositions) do
				if not live[id] and Util.nowMs() - (pos.activeAtMs or pos.createdAtMs or 0) > 120000 then
					MemoryDB.activePositions[id] = nil; dirty.memory = true
				end
			end
		end
	end)
	releaseTradeLock()
	if not okErr then warn("[APL Collect]", err) end
end

local function processPostMortems()
	local nowT = os.time()
	for i = #Runtime.postMortemQueue, 1, -1 do
		local pm = Runtime.postMortemQueue[i]
		if nowT >= pm.checkAt then
			table.remove(Runtime.postMortemQueue, i)
			local st = MarketDB.stats[Util.glTag(pm.key, pm.g, pm.l)]
			if st then
				local perf = Util.getPerf(pm.key)
				local ask, rec = tonumber(st.ask) or 0, tonumber(st.recent) or 0
				if ask > 0 and ask < pm.cancelPrice then
					pushDecision("Post-Mortem (" .. pm.key .. "): Good dodge, Ask fell below cancel", PAL.emerald)
				elseif rec > 0 and rec <= pm.cancelPrice * 1.03 and rec >= pm.cancelPrice then
					perf.bidBias = math.clamp((perf.bidBias or 0) + 0.01, -0.06, 0.06)
					dirty.learning = true
					pushDecision("Post-Mortem (" .. pm.key .. "): Missed fill by <=3%, nudged BidBias +1%", PAL.gold)
				end
			end
		end
	end
end

local function manageLivePositions()
	if not Util.botAllowed() then return end
	if (not MemoryDB.config.enabled and not MemoryDB.config.autoSellStartup) then return end
	if not acquireTradeLock() then return end
	local okErr, err = pcall(function()
		local pd = Util.getPData(); local ex = Util.getEx(pd)
		if not ex or type(ex.Offers) ~= "table" then return end

		local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
		local ctx, curMs = makeAlgoContext(0), Util.nowMs()
		local slotsFull = (ex.SlotsUsed or 0) >= (ex.SlotCap or 3)
		local topOpp = (#Runtime.rankedOpportunities > 0) and Runtime.rankedOpportunities[1] or nil

		for _, off in ipairs(ex.Offers) do
			if not isActive() then break end
			if (off.Status == "open" or off.Status == "pending") and not (MemoryDB.config.manualOffers or {})[off.OfferId] then
				local pos = MemoryDB.activePositions[off.OfferId]
				local st = MarketDB.stats[Util.glTag(off.ItemKey, pos and pos.g or 0, pos and pos.l or 0)]
				local act, newPrice, reason = Algo.EvaluateActivePosition(off, pos, st, ex, pol, topOpp, slotsFull, curMs, ctx)

				if act == "CANCEL_BUY" or act == "OPP_GRAB_CANCEL" then
					if MemoryDB.config.enabled then
						Runtime.processStage = (act == "OPP_GRAB_CANCEL") and "OPP GRAB" or "CANCEL BUY"
						local okC, sC = pcall(function() return Rem.Cancel:InvokeServer(off.OfferId) end)
						if okC and sC then
							playSfx("CANCEL")
							local perf = Util.getPerf(off.ItemKey)
							if not (pos and pos.isProbe) then
								perf.bidCancels += 1; perf.consecBidCancels = (perf.consecBidCancels or 0) + 1
								perf.bidBias = math.clamp((perf.bidBias or 0) + 0.015, -0.06, 0.06)
								if perf.consecBidCancels >= 4 and (perf.bidFills == 0 or (perf.bidFills / math.max(1, perf.bidFills + perf.bidCancels)) < 0.12) then
									perf.bidCooldownUntil = os.time() + 1500; perf.consecBidCancels = 0
									pushDecision("Bid Cooldown 25m on " .. off.ItemKey .. " (0 fills)", PAL.amber)
								else
									pushDecision(string.format("%s (%s): %s", Runtime.processStage, reason or "", off.ItemKey), PAL.amber)
								end
							else
								pushDecision(string.format("%s (%s): %s", Runtime.processStage, reason or "", off.ItemKey), PAL.dim)
							end
							recordAuditEvent("BUY_CANCELLED", off.ItemKey, off.Price, off.Qty or 1, st, { reason = reason, isProbe = (pos and pos.isProbe) == true })
							table.insert(Runtime.postMortemQueue, { key = off.ItemKey, g = pos and pos.g or 0, l = pos and pos.l or 0, cancelPrice = off.Price, checkAt = os.time() + 300 })
							dirty.learning = true; Runtime.uiDirty.trades = true; dirty.memory = true
						end
						task.wait(0.15)
					end
				elseif act == "REPRICE_SELL" and newPrice and newPrice ~= off.Price then
					local info = Util.parseKey(off.ItemKey); local qty = math.max(1, (off.Qty or 1) - (off.Filled or 0))
					if pos and ((pos.isInvSell and MemoryDB.config.autoSellStartup) or (not pos.isInvSell and MemoryDB.config.enabled)) and (pos.repriceStage or 0) < (MemoryDB.config.maxReprices or 3) then
						if (tonumber(pd.gems) or 0) >= Util.getSellFee(info, qty, ex) then
							Runtime.processStage = (newPrice > off.Price) and "TRAILING UP" or "LIVE ADJUST"
							local okC, sC = pcall(function() return Rem.Cancel:InvokeServer(off.OfferId) end)
							if okC and sC then
								playSfx("CANCEL"); pos.targetSell = newPrice; pos.repriceStage = (pos.repriceStage or 0) + 1
								pos.manualReprice = true; pos.confirmedOnce = true
								recordAuditEvent("SELL_REPRICED", off.ItemKey, newPrice, qty, st, { oldPrice = off.Price, reason = reason })
								pushDecision(string.format("%s: %s (%s)", info and info.Name or off.ItemKey, reason or "", Util.fmtGems(newPrice)), (newPrice > off.Price) and PAL.emerald or PAL.amber)
								Runtime.uiDirty.trades = true; dirty.memory = true
							end
							task.wait(0.20)
						end
					end
				end
			end
		end
	end)
	releaseTradeLock()
	if not okErr then warn("[APL Manage]", err) end
end

local function executeSelectedInventorySells(manualTrigger: boolean?)
	if not Util.botAllowed() then return end
	if (not MemoryDB.config.autoSellStartup and not manualTrigger) then return end
	if Mods.Flags and Mods.Flags.Enabled and not Mods.Flags.Enabled:Get() then return end
	if not acquireTradeLock() then return end
	local okErr, err = pcall(function()
		local pd = Util.getPData(); local ex = Util.getEx(pd)
		if not ex or ex.Paused or not ex.Available or (ex.SlotsUsed or 0) >= (ex.SlotCap or 3) then return end

		local selMap, exclMap, includeAll = MemoryDB.config.selectedInvSell or {}, MemoryDB.config.excludedInvSell or {}, (MemoryDB.config.includeAllBagStocks == true)
		local activeKeys, activeCids = {}, {}
		if type(ex.Offers) == "table" then for _, off in ipairs(ex.Offers) do activeKeys[off.ItemKey] = true end end
		for _, pos in pairs(MemoryDB.activePositions) do if pos.copyId then activeCids[pos.copyId] = true end end
		for _, app in pairs(MemoryDB.pendingApprovals) do if app.copyId then activeCids[app.copyId] = true else activeKeys[app.itemKey] = true end end

		local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
		for _, entry in ipairs(getOwnedSellables()) do
			if not isActive() then break end
			local picked = (includeAll and not exclMap[entry.selectId] and not exclMap[entry.key]) or (not includeAll and (selMap[entry.selectId] or selMap[entry.key]))
			if picked and (Runtime.placeCooldowns[entry.key] or 0) <= os.clock() then
				local skipDup = entry.copyId and activeCids[entry.copyId] or (not entry.copyId and activeKeys[entry.key])
				if not skipDup and Util.getRemLimit(entry.info, ex) > 0 and not isSellBlockedByRules(entry.rarity, entry.category, true, entry.g, entry.l) then
					local tag = Util.glTag(entry.key, entry.g, entry.l)
					if not MarketDB.stats[tag] then
						local okG, sG, gRes = pcall(function() return Rem.Guide:InvokeServer(entry.key, entry.g, entry.l) end)
						if okG and sG and type(gRes) == "table" then recordMarketSample(tag, entry.info, entry.g, entry.l, gRes) end
					end
					local unitAsk, qty = computeInvAskPrice(entry, ex)
					qty = math.max(0, qty - Util.reserved(entry.key))
					if qty < 1 then continue end
					if qty > 0 and unitAsk > 0 then
						local fee = Util.getSellFee(entry.info, qty, ex)
						local netAfter = math.floor(unitAsk * qty * (1 - Util.getTaxRate(ex))) - fee
						local known = Util.peekCost(entry.key)
						if known then unitAsk = math.max(unitAsk, math.ceil(Util.calcBreakeven(known, qty, entry.info, ex))) end
						netAfter = math.floor(unitAsk * qty * (1 - Util.getTaxRate(ex))) - fee
						if netAfter > math.max(entry.npcVal * 1.15, 200) and (tonumber(pd.gems) or 0) >= fee then
							queueOrPlaceSell(entry.key, entry.info, qty, unitAsk, {
								g = entry.g, l = entry.l, buyPrice = known or entry.npcVal, mode = pol.resolvedMode, strategyTag = "BAG", isInvSell = known == nil,
							}, entry.copyId, manualTrigger == true)
							return
						end
					end
				end
			end
		end
	end)
	releaseTradeLock()
	if not okErr then warn("[APL BagSell]", err) end
end

local function executeNextTradeIfFree()
	if Util.lossHit() then return end
	if not Util.botAllowed() then return end
	if not MemoryDB.config.enabled or (MemoryDB.config.speedMode == "NONE") then return end
	if Mods.Flags and Mods.Flags.Enabled and not Mods.Flags.Enabled:Get() then return end

	updateCalibrationStatus()
	if not Runtime.calibration.ready then
		Runtime.processStage = "CALIBRATING"
		return
	end
	if not acquireTradeLock() then return end

	local okErr, err = pcall(function()
		local pd = Util.getPData(); local ex = Util.getEx(pd)
		if not ex or ex.Paused or not ex.Available then return end

		LearningDB.sessionNetCache = Runtime.sessionRealizedNet
		local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)
		if not pol.tradingAllowed then return end


		local slotCap, slotsUsed = ex.SlotCap or 3, ex.SlotsUsed or 0
		local pendingCount = 0; for _ in pairs(MemoryDB.pendingApprovals) do pendingCount += 1 end
		local hasPendingOffer = false; if type(ex.Offers) == "table" then for _, off in ipairs(ex.Offers) do if off.Status == "pending" then hasPendingOffer = true; break end end end
		local freeSlots = (slotCap - slotsUsed) - (((MemoryDB.config.pendingSlotPolicy == "HOLD_SLOT") and (pendingCount > 0 or hasPendingOffer)) and 1 or 0)
		if freeSlots <= 0 then return end

		local usableBudget = Util.getDeployableBudget(pd, ex, pol.reserveFloor, pol.effCap)
		if usableBudget < 1000 then return end

		local activeByKey, activeSellFloorByKey, slowCount = {}, {}, 0
		if type(ex.Offers) == "table" then
			for _, off in ipairs(ex.Offers) do
				activeByKey[off.ItemKey] = true
				if off.Side == "sell" and (not activeSellFloorByKey[off.ItemKey] or off.Price < activeSellFloorByKey[off.ItemKey]) then
					activeSellFloorByKey[off.ItemKey] = off.Price
				end
				local pos = MemoryDB.activePositions[off.OfferId]; if pos and pos.isSlow then slowCount += 1 end
			end
		end

		local allowed = {}
		for _, c in ipairs(Runtime.rankedOpportunities) do
			local qty = math.min(c.qty or 1, math.floor(Util.itemRoom(c.key, pd, ex) / math.max(1, c.buyPrice)))
			local cInfo = Util.parseKey(c.key)
			if qty >= 1 and cInfo and not Util.crashing(c.key) and Util.calcNetProfit(c.buyPrice, c.sellPrice, qty, cInfo, ex) > 0 then
				local copy = table.clone(c); copy.qty = qty; table.insert(allowed, copy)
			end
		end

		local cand = Algo.PickNextCandidate(allowed, activeByKey, slowCount, slotCap, slotsUsed, freeSlots, usableBudget, pol, activeSellFloorByKey)
		if not cand and MemoryDB.config.allowPriceProbing ~= false and freeSlots >= 1 then
			cand = Algo.PickProbeCandidate(Runtime.allMarketRows, activeByKey, activeSellFloorByKey, usableBudget, ex, pol, MemoryDB.config, makeAlgoContext(usableBudget))
		end
		if cand and cand.isProbe and Util.itemRoom(cand.key, pd, ex) < cand.buyPrice * (cand.qty or 1) then cand = nil end
		if not cand then return end

		local info = Util.parseKey(cand.key); if not info or Util.getRemLimit(info, ex) < (cand.qty or 1) then return end

		Runtime.processStage = cand.isProbe and "PROBING PRICE" or "VERIFYING LIVE PRICE"
		local finalBuyPrice, finalQty = cand.buyPrice, cand.qty or 1
		local okV, sV, vRes = pcall(function() return Rem.Guide:InvokeServer(cand.key, cand.g, cand.l) end)
		if okV and sV and type(vRes) == "table" then
			local stFresh = recordMarketSample(cand.tag, info, cand.g, cand.l, vRes)
			if cand.action ~= "BID" then
				local liveAsk, liveListed = tonumber(stFresh.ask) or 0, tonumber(stFresh.listed) or 0
				if liveAsk <= 0 or liveListed <= 0 then pushDecision("Aborted buy (0 supply): " .. cand.name, PAL.amber); rebuildSummariesFromCache(); return end
				finalBuyPrice = liveAsk
				local freshNet = Util.calcNetProfit(finalBuyPrice, cand.sellPrice, finalQty, info, ex)
				local freshRoi = freshNet / math.max(1, finalBuyPrice * finalQty) * 100
				local minAllowRoi = (pol.speedMode == "MINUTES") and 0.9 or math.max(1.5, pol.minRoiPct * 0.75)
				if freshNet <= 0 or freshRoi < minAllowRoi or (finalBuyPrice * finalQty) > usableBudget or (finalBuyPrice * finalQty) > Util.itemRoom(cand.key, pd, ex) then
					pushDecision(string.format("Skipped %s (live Ask %s broke profit)", cand.name, Util.fmtCompact(liveAsk)), PAL.amber)
					rebuildSummariesFromCache(); return
				end
			end
		end

		local payload: any = { Side = "buy", ItemKey = cand.key, Qty = finalQty, Price = finalBuyPrice }
		if info.Kind == "graded" then payload.MinGrade = cand.g; payload.MinLevel = cand.l end

		Runtime.botStatus = cand.actionLabel; Runtime.processStage = cand.isProbe and "PLACING PROBE" or "PLACING BUY"
		local okP, sP, rP = pcall(function() return Rem.Place:InvokeServer(payload) end)
		if okP and sP and type(rP) == "table" and rP.OfferId then
			playSfx("TRADE")
			local perf = Util.getPerf(cand.key)
			if cand.isProbe and cand.probeBucket then
				if type(perf.probeBuckets) ~= "table" then perf.probeBuckets = {} end
				local pb = perf.probeBuckets[cand.probeBucket] or { n = 0, fills = 0, lastAt = 0 }
				pb.n += 1; pb.lastAt = os.time(); perf.probeBuckets[cand.probeBucket] = pb
			else
				perf.bidCount += 1
			end
			dirty.learning = true
			MemoryDB.activePositions[rP.OfferId] = {
				itemKey = cand.key, side = "buy", g = cand.g, l = cand.l, qty = payload.Qty, price = finalBuyPrice, buyPrice = finalBuyPrice,
				mode = pol.resolvedMode, strategyTag = cand.strategyTag, isProbe = cand.isProbe, probeBucket = cand.probeBucket,
				targetSell = cand.sellPrice, isSlow = cand.isSlow, predSellSec = cand.estCycleSec, predNet = cand.netProfit,
				createdAtMs = Util.nowMs(), activeAtMs = tonumber(rP.ActiveAtMs) or Util.nowMs(),
			}
			recordAuditEvent("BUY_PLACED", cand.key, finalBuyPrice, payload.Qty, MarketDB.stats[cand.tag], {
				mode = cand.strategyTag or pol.resolvedMode, isProbe = cand.isProbe == true, probeBucket = cand.probeBucket,
				conf = cand.confidence, ratioUsed = (cand.fairRef > 0) and math.floor(finalBuyPrice / cand.fairRef * 100) or 0,
			})
			Runtime.placeCooldowns[cand.key] = os.clock() + 3
			local tagStr = cand.strategyTag and ("[" .. cand.strategyTag .. "] ") or ""
			Runtime.statusMessage = string.format("%s%s: %s x%d @ %s", tagStr, cand.actionLabel, cand.name, payload.Qty, Util.fmtCompact(finalBuyPrice))
			pushDecision(string.format("%s%s %s x%d @ %s -> %s (+%s | C:%d)", tagStr, cand.actionLabel, cand.name, payload.Qty, Util.fmtCompact(finalBuyPrice), Util.fmtCompact(cand.sellPrice), Util.fmtCompact(cand.netProfit), cand.confidence or 0), cand.rarCol)
			dirty.memory = true; Runtime.uiDirty.trades = true
		else
			Runtime.placeCooldowns[cand.key] = os.clock() + 25
		end
	end)
	releaseTradeLock()
	if not okErr then warn("[APL ExecuteTrade]", err) end
end

-- ============================================================================
-- Whole-Pool Concurrent Scanner Queues + High-Frequency Snipe Watch
-- ============================================================================
local fullPoolQueue: { { key: string, info: any, g: number, l: number } } = {}
local hotWatchQueue: { { key: string, info: any, g: number, l: number } } = {}
local poolCursor, hotCursor, queueStepCount = 1, 1, 0

local function buildWholePoolQueues()
	table.clear(fullPoolQueue); table.clear(hotWatchQueue); table.clear(Runtime.adaptiveGradeQueued)
	if not Mods.Items then return end
	local pd = Util.getPData(); local ex = Util.getEx(pd)
	local allowed, paidOk = (ex and type(ex.Items) == "table") and ex.Items or { "*" }, (pd.paidOk == true)
	local owned = {}; for _, e in ipairs(getOwnedSellables()) do owned[e.key] = true end
	local sugKeys = {}; for _, sg in ipairs(MemoryDB.config.userSuggestions or {}) do if sg and sg.key then sugKeys[sg.key] = true end end

	local list = {}
	for _, info in ipairs(Mods.Items.All()) do
		if Mods.Items.IsEnabled(info, allowed, paidOk) then
			local ref = Algo.GetOnlinePrior(info); if ref <= 0 then ref = Util.getBatchGuide(info.Key, info.Kind, 0) end
			if ref <= 0 then ref = Mods.Guides and tonumber(Mods.Guides[info.Key]) or 0 end
			local isHot = Algo.IsHot(info.Key, info) or owned[info.Key] or sugKeys[info.Key] or MemoryDB.config.watchAlerts[info.Key] or (MemoryDB.config.priceTargets[info.Key] ~= nil)
			list[#list + 1] = { info = info, hot = isHot, prio = (isHot and 1e12 or 0) + ref }
		end
	end
	table.sort(list, function(a, b) return a.prio > b.prio end)

	for _, row in ipairs(list) do
		local info = row.info
		local j0 = { key = info.Key, info = info, g = 0, l = 0 }
		fullPoolQueue[#fullPoolQueue + 1] = j0
		if row.hot then hotWatchQueue[#hotWatchQueue + 1] = j0 end
	end
	Runtime.calibration.poolTotal = math.max(1, #fullPoolQueue)
	poolCursor, hotCursor = 1, 1
end

local function popNextScanJob(isSnipeWorker: boolean?)
	if #Runtime.expressQueue > 0 then return table.remove(Runtime.expressQueue, 1), false end
	if isSnipeWorker and #hotWatchQueue > 0 then
		hotCursor = (hotCursor % #hotWatchQueue) + 1; return hotWatchQueue[hotCursor], false
	end
	if #Runtime.adaptiveGradeQueue > 0 then return table.remove(Runtime.adaptiveGradeQueue, 1), false end
	queueStepCount += 1
	if #hotWatchQueue > 0 and (queueStepCount % 3) == 0 then
		hotCursor = (hotCursor % #hotWatchQueue) + 1; return hotWatchQueue[hotCursor], false
	end
	if #fullPoolQueue == 0 then return nil, false end
	poolCursor = (poolCursor % #fullPoolQueue) + 1
	if poolCursor == 1 then Runtime.calibration.sweptOnce = true end
	return fullPoolQueue[poolCursor], (poolCursor == 1)
end

-- ============================================================================
-- Compact 722x450 UI Framework
-- ============================================================================
local u2, u2n, FNT = UDim2.fromOffset, UDim2.new, Enum.Font.GothamBold
local UI = {
	tw = function(obj: Instance, t: number, props: { [string]: any }) pcall(function() TweenService:Create(obj, TweenInfo.new(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play() end) end,
	corner = function(p, r) local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, r or 6); c.Parent = p; return c end,
	stroke = function(p, col, th) local s = Instance.new("UIStroke"); s.Color = col or PAL.border; s.Thickness = th or 1; s.Parent = p; return s end,
	lbl = function(parent, txt, sz, pos, ts, col, align)
		local l = Instance.new("TextLabel"); l.BackgroundTransparency = 1; l.Font = FNT; l.Text = txt; l.Size = sz; l.Position = pos
		l.TextSize = ts or 11; l.TextColor3 = col or PAL.text; l.TextXAlignment = align or Enum.TextXAlignment.Left; l.TextTruncate = Enum.TextTruncate.AtEnd; l.Parent = parent; return l
	end,
	btn = function(parent, txt, sz, pos, bg, col, cb)
		local b = Instance.new("TextButton"); b.AutoButtonColor = true; b.Font = FNT; b.Text = txt; b.Size = sz; b.Position = pos
		b.BackgroundColor3 = bg or PAL.cardHi; b.TextColor3 = col or PAL.text; b.TextSize = 10; b.BorderSizePixel = 0
		local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, 5); c.Parent = b; b.Parent = parent
		b.MouseButton1Click:Connect(function() playSfx("CLICK"); if cb then cb() end end); return b
	end,
	linePool = function(parent: Frame, count: number, z: number)
		local pool = {}; for i = 1, count do local f = Instance.new("Frame"); f.BorderSizePixel = 0; f.AnchorPoint = Vector2.new(0.5, 0.5); f.Visible = false; f.ZIndex = z or 3; f.Parent = parent; pool[i] = f end; return pool
	end,
	setLine = function(seg: Frame, x1: number, y1: number, x2: number, y2: number, col: Color3, thick: number?)
		local dx, dy = x2 - x1, y2 - y1; local len = math.sqrt(dx * dx + dy * dy)
		if len < 0.5 then seg.Visible = false; return end
		seg.Visible = true; seg.BackgroundColor3 = col; seg.Position = u2((x1 + x2) / 2, (y1 + y2) / 2); seg.Size = u2(len, thick or 2); seg.Rotation = math.deg(math.atan2(dy, dx))
	end,
}

local refreshUiCbs: { () -> () } = {}
triggerUiRefresh = function() for _, fn in ipairs(refreshUiCbs) do pcall(fn) end end

-- ============================================================================
-- TAB 1: 🎛️ CONTROLS (Speed Horizon Modes, Strategy Modes, Presets & Toggles)
-- ============================================================================
local function buildControlsTab(pg: Frame)
	UI.lbl(pg, "TRADING COMMAND CENTER", u2(220, 16), u2(8, 4), 11, PAL.gold)
	local calLbl = UI.lbl(pg, "", u2(250, 16), u2(236, 4), 9, PAL.amber)
	local skipCalBtn = UI.btn(pg, "SKIP WAIT", u2(82, 18), u2(496, 3), PAL.card, PAL.gold, function()
		Runtime.calibration.manualSkip = true; updateCalibrationStatus(); triggerUiRefresh()
	end)

	local healthCards = {}
	for i, hm in ipairs({ { title="TRADE BOT", x=6 }, { title="SCANNER POOL", x=150 }, { title="LIVE CHARTS", x=294 }, { title="REMOTE ALGO", x=438 } }) do
		local c = Instance.new("Frame"); c.Size = u2(138, 40); c.Position = u2(hm.x, 23); c.BackgroundColor3 = PAL.card; c.BorderSizePixel = 0; c.Parent = pg
		UI.corner(c, 5); UI.stroke(c, PAL.border, 1); UI.lbl(c, hm.title, u2(126, 12), u2(6, 2), 8, PAL.gold)
		healthCards[i] = { val = UI.lbl(c, "--", u2(126, 14), u2(6, 13), 10, PAL.emerald), sub = UI.lbl(c, "--", u2(126, 11), u2(6, 27), 8, PAL.dim) }
	end

	local masterBtn = UI.btn(pg, "START TRADING", u2(130, 32), u2(6, 67), PAL.emerald, PAL.black, function()
		MemoryDB.config.enabled = not MemoryDB.config.enabled; Runtime.botStatus = MemoryDB.config.enabled and "LIVE" or "PAUSED"
		Runtime.statusMessage = MemoryDB.config.enabled and "Trading active" or "Paused by user"
		pushDecision(Runtime.statusMessage, MemoryDB.config.enabled and PAL.emerald or PAL.amber)
		dirty.memory = true; flushJson("memory", true); Runtime.wakeTradeLoop = true; triggerUiRefresh()
	end)
	masterBtn.TextSize = 10

	UI.lbl(pg, "BUDGET (0=ALL):", u2(92, 12), u2(142, 67), 8, PAL.gold)
	local budgetBox = Instance.new("TextBox"); budgetBox.Size = u2(90, 20); budgetBox.Position = u2(142, 79); budgetBox.BackgroundColor3 = PAL.card
	budgetBox.TextColor3 = PAL.gold; budgetBox.Font = FNT; budgetBox.TextSize = 10; budgetBox.ClearTextOnFocus = false; budgetBox.Text = tostring(MemoryDB.config.manualGemBudget or 0)
	budgetBox.Parent = pg; UI.corner(budgetBox, 4); UI.stroke(budgetBox, PAL.goldDim, 1)
	budgetBox.FocusLost:Connect(function()
		local v = tonumber((budgetBox.Text:gsub("[,%s]", "")))
		if v and v >= 0 then MemoryDB.config.manualGemBudget = math.floor(v); rebuildRankings(); dirty.memory = true; flushJson("memory", true); triggerUiRefresh() end
		budgetBox.Text = tostring(MemoryDB.config.manualGemBudget or 0)
	end)

	local compBtn = UI.btn(pg, "", u2(56, 32), u2(238, 67), PAL.card, PAL.gold, function()
		MemoryDB.config.compoundBudget = not MemoryDB.config.compoundBudget; rebuildRankings(); dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
	end)
	local speedBtn = UI.btn(pg, "SPEED: ADAPTIVE", u2(142, 32), u2(300, 67), PAL.cyan, PAL.black, function()
		local ord = Algo.SPEED_ORDER or { "ADAPTIVE", "MINUTES", "HALF_HOUR", "HOURLY", "NONE" }
		MemoryDB.config.speedMode = ord[((table.find(ord, MemoryDB.config.speedMode) or 1) % #ord) + 1]
		rebuildRankings(); dirty.memory = true; flushJson("memory", true); Runtime.wakeTradeLoop = true; triggerUiRefresh()
	end)
	local modeBtn = UI.btn(pg, "MODE: OVERDRIVE", u2(130, 32), u2(448, 67), PAL.gold, PAL.black, function()
		local ord = Algo.MODE_ORDER or { "OVERDRIVE", "AUTO", "REACTIVE_FAST", "STEADY_FAST", "PROFIT", "SAFE" }
		MemoryDB.config.mode = ord[((table.find(ord, MemoryDB.config.mode) or 1) % #ord) + 1]; rebuildRankings(); dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
	end)

	-- 5 Quick Speed Horizon Buttons
	local speedBtns = {}
	local speedDefs = {
		{ k = "MINUTES",   txt = "MINUTES (1%+)" },
		{ k = "HALF_HOUR", txt = "HALF-HR (6-30m)" },
		{ k = "HOURLY",    txt = "HOURLY (30-60m)" },
		{ k = "ADAPTIVE",  txt = "ALL ADAPTIVE" },
		{ k = "NONE",      txt = "NONE (SCAN)" },
	}
	for i, sd in ipairs(speedDefs) do
		local b = UI.btn(pg, sd.txt, u2(111, 21), u2(6 + (i - 1) * 115, 104), PAL.card, PAL.text, function()
			MemoryDB.config.speedMode = sd.k; rebuildRankings(); dirty.memory = true; flushJson("memory", true)
			pushDecision("Speed Mode -> " .. sd.txt, PAL.cyan); Runtime.wakeTradeLoop = true; triggerUiRefresh()
		end)
		b.TextSize = 8
		speedBtns[#speedBtns + 1] = { key = sd.k, btn = b }
	end

	-- 4 Quick Playstyle Preset Buttons
	local function applyPreset(name: string)
		if name == "SMALL" then
			MemoryDB.config.mode = "STEADY_FAST"; MemoryDB.config.speedMode = "MINUTES"; MemoryDB.config.allowPriceProbing = true; MemoryDB.config.strictConfidence = false; MemoryDB.config.compoundBudget = true
		elseif name == "AFK" then
			MemoryDB.config.mode = "OVERDRIVE"; MemoryDB.config.speedMode = "ADAPTIVE"; MemoryDB.config.allowPriceProbing = true; MemoryDB.config.antiAfk = true; MemoryDB.config.allowOppGrab = true
		elseif name == "SAFE" then
			MemoryDB.config.mode = "SAFE"; MemoryDB.config.speedMode = "HALF_HOUR"; MemoryDB.config.allowPriceProbing = false; MemoryDB.config.strictConfidence = true; MemoryDB.config.compoundBudget = true
		else
			MemoryDB.config.mode = "SNIPER"; MemoryDB.config.speedMode = "HOURLY"; MemoryDB.config.allowPriceProbing = false; MemoryDB.config.strictConfidence = true
		end
		rebuildRankings(); dirty.memory = true; flushJson("memory", true); pushDecision("Applied Preset: " .. name, PAL.gold); triggerUiRefresh()
	end
	UI.btn(pg, "PRESET: SMALL <100K", u2(138, 21), u2(6, 129), PAL.card, PAL.text, function() applyPreset("SMALL") end)
	UI.btn(pg, "PRESET: OVERDRIVE AFK", u2(142, 21), u2(150, 129), PAL.card, PAL.gold, function() applyPreset("AFK") end)
	UI.btn(pg, "PRESET: SAFE COMPOUND", u2(140, 21), u2(298, 129), PAL.card, PAL.emerald, function() applyPreset("SAFE") end)
	UI.btn(pg, "PRESET: WHALE SNIPER", u2(134, 21), u2(444, 129), PAL.card, PAL.purple, function() applyPreset("WHALE") end)

	local tDefs = {
		{ k = "allowPriceProbing",    onTxt = "[✓] IDLE PRICE PROBE: ON (0-Fee)",    offTxt = "[✗] IDLE PRICE PROBE: OFF",      x = 6,   y = 155 },
		{ k = "allowOppGrab",         onTxt = "[✓] OPPORTUNITY GRAB: ON",             offTxt = "[✗] OPPORTUNITY GRAB: OFF",       x = 294, y = 155 },
		{ k = "exactFastOnly",        onTxt = "[✓] EXACT-PRICE ONLY: ON",             offTxt = "[✗] EXACT-PRICE ONLY: OFF",       x = 6,   y = 183 },
		{ k = "avoidEmptyAndFlooded", onTxt = "[✓] AVOID 0-SUPPLY & FLOODED: ON",     offTxt = "[✗] AVOID 0-SUPPLY & FLOODED: OFF",x = 294, y = 183 },
		{ k = "strictConfidence",     onTxt = "[✓] STRICT CONFIDENCE (>=68): ON",     offTxt = "[✗] STRICT CONFIDENCE: AUTO",     x = 6,   y = 211 },
		{ k = "antiAfk",              onTxt = "[✓] ANTI-AFK KEEPALIVE: ON",          offTxt = "[✗] ANTI-AFK KEEPALIVE: OFF",     x = 294, y = 211 },
		{ k = "includeAllBagStocks",  onTxt = "[✓] INCLUDE ALL BAG STOCKS: ON",       offTxt = "[✗] INCLUDE ALL BAG STOCKS: OFF", x = 6,   y = 239 },
		{ k = "notifyMinimized",      onTxt = "[✓] MINIMIZED POPUPS: ON",             offTxt = "[✗] MINIMIZED POPUPS: OFF",       x = 294, y = 239 },
	}
	local tRefs = {}
	for _, td in ipairs(tDefs) do
		local b = UI.btn(pg, "", u2(284, 24), u2(td.x, td.y), PAL.card, PAL.text, function()
			MemoryDB.config[td.k] = not MemoryDB.config[td.k]; rebuildRankings(); dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
		end)
		tRefs[#tRefs + 1] = function() local v = MemoryDB.config[td.k] == true; b.Text = v and td.onTxt or td.offTxt; b.BackgroundColor3 = v and Color3.fromRGB(32, 78, 52) or PAL.card end
	end

	local sfxModeBtn = UI.btn(pg, "", u2(184, 24), u2(6, 268), PAL.card, PAL.gold, function()
		local ord = { "ALL", "TRADES", "MUTED" }; MemoryDB.config.soundMode = ord[((table.find(ord, MemoryDB.config.soundMode) or 1) % #ord) + 1]
		dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
	end)
	local pendBtn = UI.btn(pg, "", u2(190, 24), u2(196, 268), PAL.card, PAL.gold, function()
		MemoryDB.config.pendingSlotPolicy = (MemoryDB.config.pendingSlotPolicy == "HOLD_SLOT") and "STILL_TRADE" or "HOLD_SLOT"
		dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
	end)
	UI.btn(pg, "↻ RELOAD ALGO (HTTPS)", u2(186, 24), u2(392, 268), PAL.gold, PAL.black, function()
		task.spawn(function()
			local newMod, src = loadRemoteAlgo()
			if newMod then Algo = newMod; algoLoadSource = src; rebuildRankings(); pushDecision("Reloaded Algo: " .. src, PAL.gold)
			else pushDecision("Reload Failed: " .. tostring(src), PAL.crimson) end; triggerUiRefresh()
		end)
	end)

	UI.lbl(pg, "DISCORD WEBHOOK (OPTIONAL AFK ALERTS):", u2(260, 12), u2(6, 297), 8, PAL.gold)
	local hookBox = Instance.new("TextBox"); hookBox.Size = u2(572, 21); hookBox.Position = u2(6, 311); hookBox.PlaceholderText = "https://discord.com/api/webhooks/..."
	hookBox.Text = tostring(MemoryDB.config.discordWebhook or ""); hookBox.BackgroundColor3 = PAL.card; hookBox.TextColor3 = PAL.text
	hookBox.Font = FNT; hookBox.TextSize = 9; hookBox.ClearTextOnFocus = false; hookBox.Parent = pg; UI.corner(hookBox, 4); UI.stroke(hookBox, PAL.border, 1)
	hookBox.FocusLost:Connect(function() MemoryDB.config.discordWebhook = hookBox.Text:match("^%s*(.-)%s*$"); dirty.memory = true; flushJson("memory", true) end)

	local stratDesc = UI.lbl(pg, "", u2(572, 60), u2(6, 336), 9, PAL.dim); stratDesc.TextWrapped = true; stratDesc.TextYAlignment = Enum.TextYAlignment.Top

	return function(pol: any)
		local scanned = 0; for _ in pairs(Runtime.calibration.scannedThisRun) do scanned += 1 end
		if Runtime.calibration.ready then
			calLbl.Text = "MARKET READY (INSURANCE ACTIVE)"; calLbl.TextColor3 = PAL.emerald; skipCalBtn.Visible = false
		else
			local remS = math.max(0, math.ceil(8 - (os.clock() - Runtime.calibration.startedAt)))
			calLbl.Text = string.format("ANALYZING: %d/%d (%ds)", scanned, Runtime.calibration.poolTotal, remS); calLbl.TextColor3 = PAL.amber; skipCalBtn.Visible = true
		end

		healthCards[1].val.Text = (pol.speedMode == "NONE") and "SCAN ONLY" or (MemoryDB.config.enabled and ("LIVE • " .. Runtime.botStatus) or "PAUSED")
		healthCards[1].val.TextColor3 = (pol.speedMode == "NONE") and PAL.cyan or (MemoryDB.config.enabled and PAL.emerald or PAL.amber)
		healthCards[1].sub.Text = "Stage: " .. Runtime.processStage
		healthCards[2].val.Text = string.format("%s (%.1f/s)", Runtime.scannerHealth, Runtime.scanSpeedPerSec); healthCards[2].val.TextColor3 = (Runtime.scanSpeedPerSec > 0) and PAL.emerald or PAL.amber
		healthCards[2].sub.Text = string.format("%dw | %ds cyc | %d cells", Runtime.scanWorkersActive, math.floor(Runtime.scanCycleSec), #Runtime.allMarketRows)
		healthCards[3].val.Text = Runtime.chartsHealth; healthCards[3].val.TextColor3 = PAL.emerald; healthCards[3].sub.Text = string.format("Move#%d | P:%d", Runtime.movementVersion, #Runtime.profit1sSeries)
		healthCards[4].val.Text = algoLoadSource; healthCards[4].val.TextColor3 = PAL.gold; healthCards[4].sub.Text = "TimeCal: " .. string.format("%.2fx", LearningDB.timeCalibration or 1.0)

		masterBtn.Text = MemoryDB.config.enabled and "PAUSE TRADING" or "START TRADING"
		masterBtn.BackgroundColor3 = MemoryDB.config.enabled and PAL.crimson or PAL.emerald; masterBtn.TextColor3 = MemoryDB.config.enabled and PAL.text or PAL.black
		compBtn.Text = (MemoryDB.config.compoundBudget == true) and "COMP:\nON" or "COMP:\nFIXED"; compBtn.BackgroundColor3 = (MemoryDB.config.compoundBudget == true) and Color3.fromRGB(32, 78, 52) or PAL.card
		speedBtn.Text = "SPEED:\n" .. tostring(pol.speedMode or "ADAPTIVE")
		modeBtn.Text = (MemoryDB.config.mode == "AUTO") and ("AUTO\n(" .. pol.resolvedMode .. ")") or ("MODE:\n" .. MemoryDB.config.mode)

		for _, sb in ipairs(speedBtns) do
			local active = (pol.speedMode == sb.key)
			sb.btn.BackgroundColor3 = active and ((sb.key == "NONE") and PAL.amber or PAL.cyan) or PAL.card
			sb.btn.TextColor3 = active and PAL.black or PAL.text
		end
		for _, fn in ipairs(tRefs) do pcall(fn) end
		sfxModeBtn.Text = "SFX: " .. (MemoryDB.config.soundMode or "ALL")
		pendBtn.Text = (MemoryDB.config.pendingSlotPolicy == "HOLD_SLOT") and "PENDING: HOLD 1 SLOT" or "PENDING: KEEP TRADING"
		if not budgetBox:IsFocused() then budgetBox.Text = tostring(MemoryDB.config.manualGemBudget or 0) end

		local insReq = (pol.speedCfg and pol.speedCfg.insuranceReq) or 56
		stratDesc.Text = string.format(
			"Speed: %s | Mode: %s (%s) | EffCap: %s | MaxSlot: %d%% | MinROI: %.1f%% | MinConf: %d | Insurance>=%d\n" ..
			"Heat: %.1f/m (%d%% Buy) | MINUTES trades >=1%% net insured flips fast; NONE keeps instant scanner, charts & predictions live.",
			pol.speedMode, pol.rawMode, pol.resolvedMode, Util.fmtCompact(pol.effCap), pol.maxPctPerSlot, pol.minRoiPct, pol.minConfidence or 56, insReq, pol.tradesPerMin or 0, pol.globalBuyPressure or 50
		)
	end
end

-- ============================================================================
-- TAB 2: 📊 DASHBOARD (Movement-Only Graphs — Moves Strictly on Real Change!)
-- ============================================================================
local function buildDashboardTab(pg: Frame)
	local kpiCards = {}
	for i, km in ipairs({
		{ title = "RUN TIME & PACE", x = 6, w = 148 }, { title = "CAPITAL & SLOTS", x = 158, w = 138 },
		{ title = "DEMAND & HEAT",   x = 300, w = 142 }, { title = "FLIP vs BAG & FEES", x = 446, w = 134 },
	}) do
		local c = Instance.new("Frame"); c.Size = u2(km.w, 44); c.Position = u2(km.x, 4); c.BackgroundColor3 = PAL.card; c.BorderSizePixel = 0; c.Parent = pg
		UI.corner(c, 5); UI.stroke(c, PAL.border, 1); UI.lbl(c, km.title, u2(km.w - 8, 12), u2(5, 2), 8, PAL.gold)
		kpiCards[i] = { val = UI.lbl(c, "--", u2(km.w - 8, 15), u2(5, 14), 10, PAL.text), sub = UI.lbl(c, "--", u2(km.w - 8, 12), u2(5, 30), 8, PAL.dim) }
	end

	local sentBg = Instance.new("Frame"); sentBg.Size = u2(574, 6); sentBg.Position = u2(6, 51); sentBg.BackgroundColor3 = PAL.amber; sentBg.BorderSizePixel = 0; sentBg.Parent = pg; UI.corner(sentBg, 3)
	local sentBuy = Instance.new("Frame"); sentBuy.Size = u2n(0.5, 0, 1, 0); sentBuy.BackgroundColor3 = PAL.emerald; sentBuy.BorderSizePixel = 0; sentBuy.Parent = sentBg; UI.corner(sentBuy, 3)
	local stratStrip = UI.lbl(pg, "", u2(574, 14), u2(6, 58), 8, PAL.gold)

	local function mkGraphCard(x: number, title: string)
		local c = Instance.new("Frame"); c.Size = u2(186, 108); c.Position = u2(x, 73); c.BackgroundColor3 = PAL.black; c.BorderSizePixel = 0; c.ClipsDescendants = true; c.Parent = pg
		UI.corner(c, 5); UI.stroke(c, PAL.border, 1)
		return c, UI.lbl(c, title, u2(114, 13), u2(6, 3), 8, PAL.gold), UI.lbl(c, "--", u2(66, 13), u2(96, 3), 8, PAL.emerald, Enum.TextXAlignment.Right),
			UI.lbl(c, "", u2(42, 11), u2(4, 94), 8, PAL.dim), UI.lbl(c, "", u2(42, 11), u2(4, 17), 8, PAL.dim)
	end

	local g1Box, _, g1ValL, g1MinL, g1MaxL = mkGraphCard(6, "📈 LIVE PULSE (DELTA)")
	local g1Pool = UI.linePool(g1Box, 30, 3)
	local g1Dot = Instance.new("Frame"); g1Dot.Size = u2(5, 5); g1Dot.BackgroundColor3 = PAL.gold; g1Dot.BorderSizePixel = 0; g1Dot.AnchorPoint = Vector2.new(0.5, 0.5); g1Dot.ZIndex = 4; g1Dot.Visible = false; g1Dot.Parent = g1Box; UI.corner(g1Dot, 5)

	local g2Box, _, g2ValL, g2MinL, g2MaxL = mkGraphCard(198, "📈 LIVE P&L (DELTA)")
	local g2Zero = Instance.new("Frame"); g2Zero.Size = u2(174, 1); g2Zero.BackgroundColor3 = Color3.fromRGB(55, 58, 74); g2Zero.BorderSizePixel = 0; g2Zero.Parent = g2Box
	local g2Pool = UI.linePool(g2Box, 30, 3)

	local g3Box, g3TitleL, g3ValL, g3MinL, g3MaxL = mkGraphCard(390, "🔥 DEMAND BY RARITY")
	UI.btn(g3Box, "↻", u2(18, 14), u2(164, 2), PAL.card, PAL.gold, function()
		local ord = { "DEMAND", "ITEM", "SPEED" }; Runtime.dashGraph3Mode = ord[((table.find(ord, Runtime.dashGraph3Mode) or 1) % #ord) + 1]; triggerUiRefresh()
	end).ZIndex = 6
	local g3SubBtn = UI.btn(g3Box, "ASK", u2(32, 12), u2(148, 93), PAL.card, PAL.gold, function()
		local ord = { "ASK", "SUPPLY", "BARS" }; Runtime.itemChartSub = ord[((table.find(ord, Runtime.itemChartSub) or 1) % #ord) + 1]; triggerUiRefresh()
	end)
	g3SubBtn.TextSize = 7; g3SubBtn.ZIndex = 6; g3SubBtn.Visible = false

	local g3Bars = {}
	for i = 1, 9 do
		local b = Instance.new("Frame"); b.BorderSizePixel = 0; b.Visible = false; b.ZIndex = 3; b.Parent = g3Box; UI.corner(b, 2)
		local lbl = UI.lbl(g3Box, "", u2(16, 10), u2(0, 96), 7, PAL.dim, Enum.TextXAlignment.Center); lbl.ZIndex = 4; g3Bars[i] = { bar = b, lbl = lbl }
	end
	local g3Lines = UI.linePool(g3Box, 28, 3)

	local inspCard = Instance.new("Frame"); inspCard.Size = u2(574, 26); inspCard.Position = u2(6, 185); inspCard.BackgroundColor3 = PAL.card; inspCard.BorderSizePixel = 0; inspCard.Parent = pg
	UI.corner(inspCard, 4); UI.stroke(inspCard, PAL.border, 1)
	local inspLbl = UI.lbl(inspCard, "Click a Market Map tile to inspect TWAP, Confidence, Insurance & Break-Even", u2(440, 26), u2(8, 0), 9, PAL.text)
	UI.btn(inspCard, "P/L", u2(56, 20), u2(512, 3), PAL.emerald, PAL.black, function()
		Runtime.showReport = not Runtime.showReport; triggerUiRefresh()
	end)
	UI.btn(inspCard, "BUY 1x", u2(56, 20), u2(452, 3), PAL.gold, PAL.black, function()
		local st = Runtime.inspectedTag and MarketDB.stats[Runtime.inspectedTag] or nil; if not st or (st.ask or 0) <= 0 then return end
		task.spawn(function()
			local info = Util.parseKey(st.key)
				local ok, why = Util.placeOrder("buy", { key = st.key, info = info, g = st.g or 0, l = st.l or 0 }, st.ask, 1)
				Runtime.statusMessage = ok and (why == "paper" and "Paper buy saved" or "Buy placed") or ("Buy failed: " .. tostring(why)); triggerUiRefresh()
		end)
	end)
	UI.btn(inspCard, "TARGET", u2(56, 20), u2(512, 3), PAL.obsidian, PAL.gold, function()
		local st = Runtime.inspectedTag and MarketDB.stats[Runtime.inspectedTag] or nil; if not st then return end
		local ref = (st.ask and st.ask > 0) and st.ask or (st.market or 0); if ref <= 0 then return end
		if MemoryDB.config.priceTargets[st.key] then MemoryDB.config.priceTargets[st.key] = nil; pushDecision("Cleared target for " .. st.key, PAL.dim)
		else local targ = math.floor(ref * 0.85); MemoryDB.config.priceTargets[st.key] = { buyAt = targ }; pushDecision("Target: Buy " .. st.key .. " <= " .. Util.fmtGems(targ), PAL.gold) end
		dirty.memory = true; flushJson("memory", true); buildWholePoolQueues(); triggerUiRefresh()
	end)

	UI.lbl(pg, "🗺️ FOCUSED MARKET MAP (CLICK TILE)", u2(284, 14), u2(6, 214), 9, PAL.gold)
	UI.lbl(pg, "⚡ ONGOING TRADES (LIVE CONDITION & TIME)", u2(284, 14), u2(296, 214), 9, PAL.gold)

	local mapBox = Instance.new("Frame"); mapBox.Size = u2(284, 170); mapBox.Position = u2(6, 229); mapBox.BackgroundColor3 = PAL.black; mapBox.BorderSizePixel = 0; mapBox.Parent = pg; UI.corner(mapBox, 6); UI.stroke(mapBox, PAL.border, 1)
	local mapTiles = {}
	for i = 1, 9 do
		local colIdx, rowIdx = (i - 1) % 3, math.floor((i - 1) / 3)
		local t = UI.btn(mapBox, "", u2(88, 50), u2(6 + colIdx * 92, 5 + rowIdx * 54), PAL.card, PAL.text, nil)
		t.Visible = false; local s = UI.stroke(t, PAL.border, 1); local boundTag = { tag = nil :: string? }
		t.MouseButton1Click:Connect(function() if boundTag.tag then Runtime.inspectedTag = boundTag.tag; Runtime.dashGraph3Mode = "ITEM"; triggerUiRefresh() end end)
		mapTiles[i] = { btn = t, stroke = s, ref = boundTag, name = UI.lbl(t, "", u2(80, 12), u2(4, 2), 9, PAL.text), role = UI.lbl(t, "", u2(80, 11), u2(4, 14), 8, PAL.gold), stat = UI.lbl(t, "", u2(80, 11), u2(4, 25), 8, PAL.emerald), price = UI.lbl(t, "", u2(80, 11), u2(4, 36), 8, PAL.dim) }
	end

	local ongoingBox = Instance.new("ScrollingFrame"); ongoingBox.Size = u2(284, 170); ongoingBox.Position = u2(296, 229)
	ongoingBox.BackgroundColor3 = PAL.black; ongoingBox.BorderSizePixel = 0; ongoingBox.ScrollBarThickness = 4; ongoingBox.AutomaticCanvasSize = Enum.AutomaticSize.Y; ongoingBox.CanvasSize = u2n(); ongoingBox.Parent = pg
	UI.corner(ongoingBox, 6); UI.stroke(ongoingBox, PAL.border, 1); Instance.new("UIListLayout", ongoingBox).Padding = UDim.new(0, 4)
	local ongoingRows = {}
	for i = 1, 8 do
		local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 38); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Visible = false; row.Parent = ongoingBox; UI.corner(row, 4)
		local pBg = Instance.new("Frame"); pBg.Size = u2n(1, -10, 0, 4); pBg.Position = u2(5, 32); pBg.BackgroundColor3 = PAL.black; pBg.BorderSizePixel = 0; pBg.Parent = row; UI.corner(pBg, 2)
		local pFill = Instance.new("Frame"); pFill.Size = u2n(0, 0, 1, 0); pFill.BackgroundColor3 = PAL.emerald; pFill.BorderSizePixel = 0; pFill.Parent = pBg; UI.corner(pFill, 2)
		ongoingRows[i] = { frame = row, txt = UI.lbl(row, "", u2n(1, -10, 0, 16), u2(5, 2), 9, PAL.text), tm = UI.lbl(row, "", u2n(1, -10, 0, 12), u2(5, 18), 8, PAL.gold), fill = pFill }
	end

	local function drawSeries(pool, arr: { number }, padL, padT, gW, gH, colPos: Color3, colNeg: Color3?, zeroVal: number?)
		local n = #arr; if n < 2 then for _, f in ipairs(pool) do f.Visible = false end; return 0, 0, nil, nil end
		local minV, maxV = arr[1], arr[1]; for _, v in ipairs(arr) do if v < minV then minV = v end; if v > maxV then maxV = v end end
		if zeroVal then minV = math.min(minV, zeroVal); maxV = math.max(maxV, zeroVal) end; if maxV <= minV then maxV = minV + 10 end
		local lx, ly = 0, 0
		local realMin, realMax = minV, maxV
		local room = (maxV - minV) * 0.12; minV -= room; maxV += room
		for i = 1, #pool do
			if i < n then
				local x1, y1 = padL + ((i - 1) / (n - 1)) * gW, padT + (1 - (arr[i] - minV) / (maxV - minV)) * gH
				local x2, y2 = padL + (i / (n - 1)) * gW, padT + (1 - (arr[i + 1] - minV) / (maxV - minV)) * gH
				UI.setLine(pool[i], x1, y1, x2, y2, (colNeg and zeroVal and arr[i + 1] < zeroVal) and colNeg or colPos, 2); lx, ly = x2, y2
			else pool[i].Visible = false end
		end
		return realMin, realMax, lx, ly
	end

	return function(pd: any, ex: any, pol: any)
		local _, liquid, committed = Util.getDeployableBudget(pd, ex, 0)
		local usable = Util.getDeployableBudget(pd, ex, pol.reserveFloor, pol.effCap)
		local tot = LearningDB.totals
		local feeEff = (tot.feesPaid > 0) and (tot.realizedNet / tot.feesPaid) or 0
		local totalLivePnl = Runtime.sessionRealizedNet + computeUnrealizedPnl(ex)

		kpiCards[1].val.Text = Util.fmtHMS(os.clock() - Runtime.sessionStartedAt); kpiCards[1].val.TextColor3 = PAL.gold
		kpiCards[1].sub.Text = string.format("15m:%s 30m:%s 1h:%s", Util.fmtCompact(computeWindowProfit(900)), Util.fmtCompact(computeWindowProfit(1800)), Util.fmtCompact(computeWindowProfit(3600)))
		kpiCards[2].val.Text = string.format("%s | %d/%d", Util.fmtCompact(usable), ex and ex.SlotsUsed or 0, ex and ex.SlotCap or 3)
		kpiCards[2].sub.Text = string.format("Liq:%s Act:%s", Util.fmtCompact(liquid), Util.fmtCompact(committed))
		kpiCards[3].val.Text = string.format("Dem:%d | Buy:%d%%", Runtime.marketPulse.avgDemand or 0, Runtime.marketPulse.globalBuyPressure or 50); kpiCards[3].val.TextColor3 = PAL.emerald
		kpiCards[3].sub.Text = string.format("Hot:%s | %.1f/m", Runtime.marketPulse.hottestRarity or "-", Runtime.activitySummary.tradesPerMin or 0)
		kpiCards[4].val.Text = string.format("Flip:%s | %.1fx", Util.fmtCompact(tot.flipNet or 0), feeEff); kpiCards[4].val.TextColor3 = (tot.flipNet or 0) >= 0 and PAL.emerald or PAL.crimson
		kpiCards[4].sub.Text = string.format("Bag:%s | W:%d L:%d", Util.fmtCompact(tot.bagNet or 0), tot.wins, tot.losses)

		-- KPI sparklines & heat dots
		local kpiVals = {
			os.clock() - Runtime.sessionStartedAt,
			usable or 0,
			Runtime.marketPulse.avgDemand or 0,
			tot.flipNet or 0,
		}
		local kpiCols = { PAL.gold, PAL.cyan, PAL.emerald, PAL.gold }
		for i = 1, 4 do
			table.insert(kpiHistory[i], 1, kpiVals[i] or 0)
			if #kpiHistory[i] > 8 then table.remove(kpiHistory[i]) end
			local h = kpiHistory[i]
			if #h >= 2 then
				local mn, mx = h[1], h[1]
				for _, v in ipairs(h) do if v < mn then mn = v end; if v > mx then mx = v end end
				if mx > mn then
					for j = 1, #h - 1 do
						local x1 = 5 + (j - 1) * (kpiCards[i].w - 10) / (#h - 1)
						local y1 = 46 - (1 - (h[j] - mn) / (mx - mn)) * 6
						local x2 = 5 + j * (kpiCards[i].w - 10) / (#h - 1)
						local y2 = 46 - (1 - (h[j + 1] - mn) / (mx - mn)) * 6
						UI.setLine(kpiCards[i].sp[j], x1, y1, x2, y2, kpiCols[i], 1)
					end
				end
				local lastV = h[1]; local pct = (mx > mn) and ((lastV - mn) / (mx - mn)) or 0.5
				kpiCards[i].heat.BackgroundColor3 = pct > 0.7 and PAL.crimson or (pct > 0.4 and PAL.amber or PAL.emerald)
			end
		end

		sentBuy.Size = u2n(math.clamp((Runtime.marketPulse.globalBuyPressure or 50) / 100, 0.05, 0.95), 0, 1, 0)
		local bs = tot.byStrategy or {}
		stratStrip.Text = string.format("MIN-1%%:%s | REACTIVE:%s | STEADY:%s | SNIPER:%s | PROBE:%s | BAG:%s",
			Util.fmtCompact(bs["MIN-1%"] or 0), Util.fmtCompact(bs.REACTIVE or 0), Util.fmtCompact(bs.STEADY or 0),
			Util.fmtCompact(bs.SNIPER or 0), Util.fmtCompact(bs.PROBE or 0), Util.fmtCompact(bs.BAG or 0))

		local mn1, mx1, lx, ly = drawSeries(g1Pool, Runtime.pulse1sSeries, 8, 20, 170, 68, PAL.gold, nil, nil)
		g1ValL.Text = Util.fmtCompact(Runtime.pulseEmaVal) .. "/h"; g1MinL.Text = Util.fmtCompact(mn1); g1MaxL.Text = Util.fmtCompact(mx1)
		if lx and ly then g1Dot.Visible = true; g1Dot.Position = u2(lx, ly) else g1Dot.Visible = false end

		local mn2, mx2 = drawSeries(g2Pool, Runtime.profit1sSeries, 8, 20, 170, 68, PAL.emerald, PAL.crimson, 0)
		g2ValL.Text = (totalLivePnl >= 0 and "+" or "") .. Util.fmtCompact(totalLivePnl); g2ValL.TextColor3 = totalLivePnl >= 0 and PAL.emerald or PAL.crimson
		g2MinL.Text = Util.fmtCompact(mn2); g2MaxL.Text = Util.fmtCompact(mx2)
		if mx2 > mn2 then g2Zero.Position = u2(6, math.clamp(20 + (1 - (0 - mn2 + (mx2 - mn2) * 0.12) / ((mx2 - mn2) * 1.24)) * 68, 18, 88)); g2Zero.Visible = true else g2Zero.Visible = false end

		for _, gb in ipairs(g3Bars) do gb.bar.Visible = false; gb.lbl.Visible = false end
		for _, gl in ipairs(g3Lines) do gl.Visible = false end
		g3MinL.Text = ""; g3MaxL.Text = ""; g3SubBtn.Visible = (Runtime.dashGraph3Mode == "ITEM")
		if Runtime.dashGraph3Mode == "DEMAND" then
			g3TitleL.Text = "🔥 DEMAND BY RARITY"; g3ValL.Text = Runtime.marketPulse.hottestRarity or "-"
			local byR = Runtime.marketPulse.byRarity or {}
			for i, rName in ipairs(Algo.RARITY_LIST) do
				local bh = math.max(3, math.floor(((byR[rName] and byR[rName].avgDemand or 0) / 100) * 68)); local x = 10 + (i - 1) * 18
				g3Bars[i].bar.Visible = true; g3Bars[i].bar.Size = u2(12, bh); g3Bars[i].bar.Position = u2(x, 88 - bh); g3Bars[i].bar.BackgroundColor3 = Algo.RARITY_COLORS[rName] or PAL.gold
				g3Bars[i].lbl.Visible = true; g3Bars[i].lbl.Text = rName:sub(1, 2); g3Bars[i].lbl.Position = u2(x - 2, 92); g3Bars[i].lbl.TextColor3 = Algo.RARITY_COLORS[rName] or PAL.dim
			end
		elseif Runtime.dashGraph3Mode == "ITEM" then
			local st = Runtime.inspectedTag and MarketDB.stats[Runtime.inspectedTag] or nil
			g3SubBtn.Text = Runtime.itemChartSub
			g3TitleL.Text = "📊 " .. (st and st.key:sub(1, 13) or "CLICK MAP TILE")
			g3ValL.Text = st and ("Ask:" .. Util.fmtCompact(st.ask or 0)) or "--"
			if st then
				local rawPts, lineCol = {}, PAL.gold
				if Runtime.itemChartSub == "BARS" then
					local since = MarketDB.chartsSince or 0
					for _, hb in ipairs(st.hourlyBars or {}) do if since == 0 or (hb.t or 0) + 3600 > since then rawPts[#rawPts + 1] = hb.avg or 0 end end
					lineCol = PAL.emerald
				else
					local supply = Runtime.itemChartSub == "SUPPLY"
					if supply then lineCol = PAL.purple end
					local ev = Util.recent(st.movementEvents)
					for i = math.max(1, #ev - 27), #ev do rawPts[#rawPts + 1] = supply and (ev[i].listed or 0) or ev[i].c end
				end
				if #rawPts >= 1 then
					local pts = (#rawPts == 1) and { rawPts[1], rawPts[1] } or rawPts
					local mn, mx = drawSeries(g3Lines, pts, 8, 20, 170, 68, lineCol, nil, nil); g3MinL.Text = Util.fmtCompact(mn); g3MaxL.Text = Util.fmtCompact(mx)
				end
			end
		else
			g3TitleL.Text = "⏱️ LAST FLIPS NET"; g3ValL.Text = tostring(#LearningDB.ledger) .. "t"
			local flips = Util.recent(LearningDB.ledger, "ts")
			local pts = {}; for i = math.max(1, #flips - 19), #flips do pts[#pts + 1] = flips[i].net or 0 end
			if #pts >= 2 then local mn, mx = drawSeries(g3Lines, pts, 8, 20, 170, 68, PAL.emerald, PAL.crimson, 0); g3MinL.Text = Util.fmtCompact(mn); g3MaxL.Text = Util.fmtCompact(mx) end
		end

		local stInsp = Runtime.inspectedTag and MarketDB.stats[Runtime.inspectedTag] or nil
		if stInsp then
			local info = Util.parseKey(stInsp.key); local fair = (stInsp.market > 0 and stInsp.market) or (stInsp.ask or 0)
			local ind = Algo.ComputeIndicators(stInsp, math.max(1, fair))
			local conf = Algo.ComputeEntryConfidence(stInsp, info, ind, Util.getPerf(stInsp.key), fair)
			local be = ((stInsp.ask or 0) > 0 and info) and Util.calcBreakeven(stInsp.ask, 1, info, ex) or 0
			inspLbl.Text = string.format("%s | Conf:%d | TWAP:%s Lo:%s | Z:%.1f | BE:%s",
				(info and info.Name or stInsp.key):sub(1, 13), conf, Util.fmtCompact(ind.twapFair), Util.fmtCompact(ind.todayLo), ind.zScore, Util.fmtCompact(be))

			-- [WHY NOT?]
			local row = Runtime.rowByTag[Runtime.inspectedTag]
			local why = row and row.blockReason
			if not why then
				why = "passes filters; waiting for a slot or a better-ranked trade"
				local c = Runtime.oppByTag[Runtime.inspectedTag]
				if not MemoryDB.config.enabled then why = "trading is switched off"
				elseif c and c.buyPrice > Util.itemRoom(stInsp.key, Util.getPData(), ex) then why = "per-item exposure cap reached"
				elseif c and c.buyPrice * (c.qty or 1) > (c.maxAllowedSpend or math.huge) then why = "order is over the per-slot budget"
				elseif ex and (ex.SlotsUsed or 0) >= (ex.SlotCap or 3) then why = "all slots are full" end
			end
			inspLbl.Text = inspLbl.Text .. "\nWhy: " .. why
		end
		if Runtime.showReport then
			inspLbl.Text = Util.profitReport()
		end

		for i = 1, 9 do
			local tile, cell = mapTiles[i], Runtime.focusedMapCells[i]
			if cell then
				tile.btn.Visible = true; tile.ref.tag = cell.tag; local isSel = (cell.tag == Runtime.inspectedTag)
				tile.stroke.Color = isSel and PAL.gold or (cell.thoughtCol or PAL.border); tile.stroke.Thickness = isSel and 2 or 1
				tile.name.Text = cell.name:sub(1, 13); tile.name.TextColor3 = cell.rarCol or PAL.text
				tile.role.Text = cell.mapRole or cell.thought; tile.role.TextColor3 = cell.thoughtCol or PAL.gold
				tile.stat.Text = string.format("+%s (C:%d)", Util.fmtCompact(cell.netProfit), cell.confidence or 0)
				tile.price.Text = string.format("Ask:%s | %s", Util.fmtCompact(cell.ask), cell.demandLabel)
			else tile.btn.Visible = false end
		end

		local offers, curMs = (ex and type(ex.Offers) == "table") and ex.Offers or {}, Util.nowMs()
		for i = 1, 8 do
			local r, off = ongoingRows[i], offers[i]
			if off then
				r.frame.Visible = true; local info = Util.parseKey(off.ItemKey); local rName, rCol = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
				local pos = MemoryDB.activePositions[off.OfferId]; local createdMs = (pos and pos.createdAtMs) or off.CreatedAtMs or curMs
				local inTradeSec = math.max(0, (curMs - createdMs) / 1000)
				local pTag = (pos and pos.isProbe) and "[PROBE] " or ""

				r.txt.Text = string.format("%s[%s|%s] %s x%d @ %s (%d/%d)", pTag, off.Side == "sell" and "SELL" or "BUY", rName:sub(1, 4), (info and info.Name or off.ItemKey):sub(1, 12), off.Qty or 1, Util.fmtCompact(off.Price), off.Filled or 0, off.Qty or 1)
				r.txt.TextColor3 = rCol
				local st = MarketDB.stats[Util.glTag(off.ItemKey, pos and pos.g or 0, pos and pos.l or 0)]
				local pct = 0.25
				if off.Status == "closed" then r.tm.Text = string.format("In: %s | READY TO COLLECT", Util.fmtDur(inTradeSec)); pct = 1; r.fill.BackgroundColor3 = PAL.emerald
				elseif off.Side == "buy" then
					local ttl = (pos and pos.isProbe) and 110 or (pol.bidTtlSec or 210); pct = math.clamp(inTradeSec / math.max(30, ttl), 0, 1)
					r.tm.Text = string.format("In: %s | Live:%s | Max:%s", Util.fmtDur(inTradeSec), st and st.demandLabel or "?", Util.fmtDur(math.max(0, ttl - inTradeSec)))
					r.fill.BackgroundColor3 = (pct > 0.75) and PAL.crimson or ((pos and pos.isProbe) and PAL.purple or PAL.emerald)
				else
					local activeMs = (pos and pos.activeAtMs) or off.ActiveAtMs or createdMs
					if curMs < activeMs then r.tm.Text = string.format("In: %s | Pending %ds", Util.fmtDur(inTradeSec), math.ceil((activeMs - curMs) / 1000)); pct = 0.08; r.fill.BackgroundColor3 = PAL.gold
					else
						local liveAsk, liveBid = st and (tonumber(st.ask) or 0) or 0, st and (tonumber(st.bid) or 0) or 0
						local condTxt = (liveAsk > 0 and liveAsk < off.Price) and "Undercut! Checking" or "Cheapest • Holding"
						pct = math.clamp((st and (st.demandScore or 50) or 50) / 100, 0.15, 1)
						r.tm.Text = string.format("In: %s | %s | Bid:%s", Util.fmtDur(inTradeSec), condTxt, Util.fmtCompact(liveBid))
						r.fill.BackgroundColor3 = (liveAsk > 0 and liveAsk < off.Price) and PAL.amber or PAL.emerald
					end
				end
				r.fill.Size = u2n(pct, 0, 1, 0)
			else r.frame.Visible = false end
		end
	end
end

-- ============================================================================
-- TAB 3: 📉 CHARTS (3 Switchable Views: Market Multi-Stock | Predictions | Algo & Suggestions)
-- ============================================================================
local function buildChartsView1(pg: Frame)
	local plottedCache: { any } = {}
	local hitPts: { { x: number, y: number, ser: any, blkIdx: number } } = {}
	local activePopup = { ser = nil :: any, expiresAt = 0, id = 0 }

	local styleBtn = UI.btn(pg, "LINES", u2(64, 21), u2(6, 0), PAL.gold, PAL.black, function()
		MemoryDB.config.chartStyle = (MemoryDB.config.chartStyle == "LINES") and "BLOCKS" or "LINES"; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh()
	end)
	local b1s = UI.btn(pg, "1s", u2(28, 21), u2(74, 0), PAL.card, PAL.text, function() MemoryDB.config.chartIntervalSec = 1; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local b1m = UI.btn(pg, "1m", u2(28, 21), u2(104, 0), PAL.card, PAL.text, function() MemoryDB.config.chartIntervalSec = 60; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local b5m = UI.btn(pg, "5m", u2(28, 21), u2(134, 0), PAL.card, PAL.text, function() MemoryDB.config.chartIntervalSec = 300; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)

	local scopeBtn = UI.btn(pg, "ALL", u2(68, 21), u2(166, 0), PAL.card, PAL.cyan, function()
		local ord = { "ALL", "STOCK", "RARITY", "CATEGORY" }
		MemoryDB.config.chartScope = ord[((table.find(ord, MemoryDB.config.chartScope) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh()
	end)
	local rarBtn = UI.btn(pg, "RAR:ALL", u2(72, 21), u2(238, 0), PAL.card, PAL.gold, function()
		local ord = { "ALL" }; for _, r in ipairs(Algo.RARITY_LIST) do ord[#ord + 1] = r end
		MemoryDB.config.chartRarity = ord[((table.find(ord, MemoryDB.config.chartRarity) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh()
	end)
	local catBtn = UI.btn(pg, "CAT:ALL", u2(70, 21), u2(314, 0), PAL.card, PAL.text, function()
		local ord = { "ALL" }; for _, c in ipairs(Algo.CATEGORY_LIST) do ord[#ord + 1] = c end
		MemoryDB.config.chartCategory = ord[((table.find(ord, MemoryDB.config.chartCategory) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh()
	end)

	UI.btn(pg, "-", u2(22, 21), u2(388, 0), PAL.cardHi, PAL.gold, function()
		MemoryDB.config.chartZoom = math.clamp((MemoryDB.config.chartZoom or 1) - 1, 1, 5); dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh()
	end)
	local zoomLbl = UI.lbl(pg, "1x", u2(26, 21), u2(411, 0), 9, PAL.gold, Enum.TextXAlignment.Center)
	UI.btn(pg, "+", u2(22, 21), u2(438, 0), PAL.cardHi, PAL.gold, function()
		MemoryDB.config.chartZoom = math.clamp((MemoryDB.config.chartZoom or 1) + 1, 1, 5); dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh()
	end)
	local cluStatL = UI.lbl(pg, "0 -> 0", u2(114, 21), u2(464, 0), 8, PAL.dim, Enum.TextXAlignment.Right)

	local searchBox = Instance.new("TextBox"); searchBox.Size = u2(148, 21); searchBox.Position = u2(6, 24); searchBox.PlaceholderText = "Filter stock name..."
	searchBox.Text = tostring(MemoryDB.config.chartSearch or ""); searchBox.BackgroundColor3 = PAL.card; searchBox.TextColor3 = PAL.text
	searchBox.Font = FNT; searchBox.TextSize = 9; searchBox.ClearTextOnFocus = false; searchBox.Parent = pg; UI.corner(searchBox, 4); UI.stroke(searchBox, PAL.border, 1)
	searchBox:GetPropertyChangedSignal("Text"):Connect(function() MemoryDB.config.chartSearch = searchBox.Text; Runtime.uiDirty.charts = true; triggerUiRefresh() end)

	local indEmaBtn = UI.btn(pg, "EMA", u2(46, 21), u2(158, 24), PAL.card, PAL.text, function() MemoryDB.config.chartIndEMA = not MemoryDB.config.chartIndEMA; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local indBbBtn  = UI.btn(pg, "BB",  u2(40, 21), u2(208, 24), PAL.card, PAL.text, function() MemoryDB.config.chartIndBB = not MemoryDB.config.chartIndBB; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local indSrBtn  = UI.btn(pg, "S/R", u2(42, 21), u2(252, 24), PAL.card, PAL.text, function() MemoryDB.config.chartIndSR = not MemoryDB.config.chartIndSR; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local indVolBtn = UI.btn(pg, "VOL", u2(42, 21), u2(298, 24), PAL.card, PAL.text, function() MemoryDB.config.chartIndVol = not MemoryDB.config.chartIndVol; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local cluBtn    = UI.btn(pg, "CLUST:30%", u2(82, 21), u2(344, 24), PAL.card, PAL.emerald, function() MemoryDB.config.chartCluster = not (MemoryDB.config.chartCluster ~= false); dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local metaRsiL  = UI.lbl(pg, "RSI: --", u2(148, 21), u2(430, 24), 9, PAL.gold, Enum.TextXAlignment.Right)

	local canvas = Instance.new("Frame"); canvas.Size = u2(576, 276); canvas.Position = u2(6, 48); canvas.BackgroundColor3 = PAL.black; canvas.BorderSizePixel = 0; canvas.ClipsDescendants = true; canvas.Active = true; canvas.Parent = pg
	UI.corner(canvas, 6); UI.stroke(canvas, PAL.border, 1)

	-- Gridlines & axis labels
	for g = 1, 3 do
		local gf = Instance.new("Frame"); gf.Size = u2(576, 1); gf.Position = u2(0, math.floor(g * 69)); gf.BackgroundColor3 = Color3.fromRGB(28, 30, 40); gf.BorderSizePixel = 0; gf.ZIndex = 1; gf.Parent = canvas
	end
	local yMaxL = UI.lbl(canvas, "+0%", u2(52, 12), u2(4, 3), 8, PAL.dim); yMaxL.ZIndex = 4
	local yMidL = UI.lbl(canvas, "0%",  u2(52, 12), u2(4, 132), 8, PAL.dim); yMidL.ZIndex = 4
	local yMinL = UI.lbl(canvas, "-0%", u2(52, 12), u2(4, 260), 8, PAL.dim); yMinL.ZIndex = 4

	local linePool = UI.linePool(canvas, 170, 3)
	local indPool = UI.linePool(canvas, 75, 2)
	local blockPool, volPool = {}, {}
	for i = 1, 96 do
		local f = Instance.new("Frame"); f.BorderSizePixel = 0; f.Visible = false; f.ZIndex = 3; f.Parent = canvas; UI.corner(f, 1); blockPool[i] = f
	end
	for i = 1, 40 do
		local v = Instance.new("Frame"); v.BorderSizePixel = 0; v.Visible = false; v.ZIndex = 2; v.BackgroundTransparency = 0.55; v.BackgroundColor3 = PAL.cyan; v.Parent = canvas; volPool[i] = v
	end

	-- Near-Click 20s Floating Inspector Popup (Max 1 active popup at a time)
	local popup = Instance.new("Frame"); popup.Size = u2(224, 118); popup.BackgroundColor3 = PAL.obsidian; popup.BorderSizePixel = 0; popup.Visible = false; popup.ZIndex = 10; popup.Parent = canvas
	UI.corner(popup, 6); local popStroke = UI.stroke(popup, PAL.gold, 1.5)
	local popTitle = UI.lbl(popup, "--", u2(154, 14), u2(6, 4), 9, PAL.gold); popTitle.ZIndex = 11
	local popTtlL  = UI.lbl(popup, "20s", u2(30, 14), u2(164, 4), 8, PAL.amber, Enum.TextXAlignment.Right); popTtlL.ZIndex = 11
	local popClose = UI.btn(popup, "X", u2(18, 16), u2(200, 3), PAL.card, PAL.crimson, function() activePopup.ser = nil; popup.Visible = false end); popClose.ZIndex = 11
	local popStat1 = UI.lbl(popup, "--", u2(212, 13), u2(6, 20), 8, PAL.text); popStat1.ZIndex = 11
	local popStat2 = UI.lbl(popup, "--", u2(212, 13), u2(6, 34), 8, PAL.dim); popStat2.ZIndex = 11
	local popStat3 = UI.lbl(popup, "--", u2(212, 13), u2(6, 48), 8, PAL.emerald); popStat3.ZIndex = 11

	local function actPopupSug(action: string)
		local s = activePopup.ser; if not s then return end
		local targetPx = nil
		if action == "TARGET" then
			local ref = (s.ask and s.ask > 0 and s.ask) or (s.mkt or 0)
			if ref > 0 then targetPx = math.floor(ref * 0.95) end
		end
		addUserSuggestion(s.key, s.name, action, targetPx)
		if action == "FOCUS" then MemoryDB.config.chartFocusKey = s.key; Runtime.inspectedTag = s.tag end
	end
	UI.btn(popup, "SUG BUY", u2(50, 22), u2(6, 66), PAL.emerald, PAL.black, function() actPopupSug("BUY") end).ZIndex = 11
	UI.btn(popup, "SUG SELL", u2(52, 22), u2(60, 66), PAL.amber, PAL.black, function() actPopupSug("SELL") end).ZIndex = 11
	UI.btn(popup, "FOCUS", u2(46, 22), u2(116, 66), PAL.cyan, PAL.black, function() actPopupSug("FOCUS") end).ZIndex = 11
	UI.btn(popup, "TARGET", u2(50, 22), u2(166, 66), PAL.gold, PAL.black, function() actPopupSug("TARGET") end).ZIndex = 11
	UI.btn(popup, "SCOPE: THIS STOCK", u2(212, 20), u2(6, 92), PAL.card, PAL.gold, function()
		if activePopup.ser then MemoryDB.config.chartFocusKey = activePopup.ser.key; MemoryDB.config.chartScope = "STOCK"; Runtime.uiDirty.charts = true; triggerUiRefresh() end
	end).ZIndex = 11

	local function openPopupAt(ser: any, lx: number, ly: number)
		activePopup.ser = ser; activePopup.expiresAt = os.clock() + 20; activePopup.id += 1
		local myId = activePopup.id
		local px = math.clamp(lx + 10, 4, 576 - 228)
		local py = math.clamp(ly - 50, 4, 276 - 122)
		popup.Position = u2(px, py); popup.Visible = true
		popStroke.Color = ser.color or PAL.gold
		popTitle.Text = (ser.isCluster and "[CLUST] " or "") .. tostring(ser.name):sub(1, 18)
		popTitle.TextColor3 = ser.color or PAL.gold
		popStat1.Text = string.format("%s | Ask:%s Bid:%s", ser.rarity or "?", Util.fmtCompact(ser.ask or 0), Util.fmtCompact(ser.bid or 0))
		popStat2.Text = string.format("Mkt:%s Sup:%d Move:%+.1f%%", Util.fmtCompact(ser.mkt or 0), ser.listed or 0, ser.lastPct or 0)
		local r = ser.row
		popStat3.Text = r and string.format("%s | C:%d Ins:%d", r.thought or "-", r.confidence or 0, (r.insurance and r.insurance.score) or 0) or ("Demand: " .. tostring(ser.demand or 0))
		task.spawn(function()
			while isActive() and activePopup.id == myId and popup.Visible do
				local rem = math.ceil(activePopup.expiresAt - os.clock())
				if rem <= 0 then activePopup.ser = nil; popup.Visible = false; break end
				popTtlL.Text = tostring(rem) .. "s"
				task.wait(0.5)
			end
		end)
	end

	canvas.InputBegan:Connect(function(inp)
		if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then
			local k = math.max(0.01, canvas.AbsoluteSize.X / 576) -- undo screen scaling
			local lx = (inp.Position.X - canvas.AbsolutePosition.X) / k
			local ly = (inp.Position.Y - canvas.AbsolutePosition.Y) / k
			local bestPt, bestDist = nil, 1e9
			for _, pt in ipairs(hitPts) do
				local d = (pt.x - lx) ^ 2 + (pt.y - ly) ^ 2
				if d < bestDist then bestDist = d; bestPt = pt end
			end
			if bestPt and bestDist <= (36 ^ 2) then
				playSfx("CLICK")
				openPopupAt(bestPt.ser, lx, ly)
			elseif activePopup.ser then
				activePopup.ser = nil; popup.Visible = false
			end
		end
	end)

	-- Bottom Legend (6 chips)
	local legBtns = {}
	for i = 1, 6 do
		local b = UI.btn(pg, "", u2(92, 28), u2(6 + (i - 1) * 96, 330), PAL.card, PAL.text, nil)
		b.TextSize = 8; b.Visible = false
		local ref = { ser = nil :: any }
		b.MouseButton1Click:Connect(function() if ref.ser then openPopupAt(ref.ser, 20 + (i - 1) * 60, 140) end end)
		legBtns[i] = { btn = b, ref = ref }
	end

	local zoomBars = { 48, 36, 24, 16, 10 }
	return function()
		local style = MemoryDB.config.chartStyle or "LINES"
		local iv = tonumber(MemoryDB.config.chartIntervalSec) or 1
		local scope = MemoryDB.config.chartScope or "ALL"
		local rar, cat = MemoryDB.config.chartRarity or "ALL", MemoryDB.config.chartCategory or "ALL"
		local zIdx = math.clamp(tonumber(MemoryDB.config.chartZoom) or 1, 1, 5)
		local cluOn = (MemoryDB.config.chartCluster ~= false)

		styleBtn.Text = style
		b1s.BackgroundColor3 = (iv == 1) and PAL.gold or PAL.card; b1s.TextColor3 = (iv == 1) and PAL.black or PAL.text
		b1m.BackgroundColor3 = (iv == 60) and PAL.gold or PAL.card; b1m.TextColor3 = (iv == 60) and PAL.black or PAL.text
		b5m.BackgroundColor3 = (iv == 300) and PAL.gold or PAL.card; b5m.TextColor3 = (iv == 300) and PAL.black or PAL.text
		scopeBtn.Text = scope:sub(1, 7); rarBtn.Text = "R:" .. rar:sub(1, 5); catBtn.Text = "C:" .. cat:sub(1, 5)
		zoomLbl.Text = tostring(zIdx) .. "x"
		indEmaBtn.BackgroundColor3 = MemoryDB.config.chartIndEMA and PAL.gold or PAL.card; indEmaBtn.TextColor3 = MemoryDB.config.chartIndEMA and PAL.black or PAL.text
		indBbBtn.BackgroundColor3  = MemoryDB.config.chartIndBB and PAL.purple or PAL.card; indBbBtn.TextColor3 = MemoryDB.config.chartIndBB and PAL.black or PAL.text
		indSrBtn.BackgroundColor3  = MemoryDB.config.chartIndSR and PAL.cyan or PAL.card; indSrBtn.TextColor3 = MemoryDB.config.chartIndSR and PAL.black or PAL.text
		indVolBtn.BackgroundColor3 = MemoryDB.config.chartIndVol and PAL.emerald or PAL.card; indVolBtn.TextColor3 = MemoryDB.config.chartIndVol and PAL.black or PAL.text
		cluBtn.Text = cluOn and "CLUST:30%" or "CLUST:OFF"; cluBtn.BackgroundColor3 = cluOn and Color3.fromRGB(32, 78, 52) or PAL.card

		local plotted, meta = Algo.BuildChartSeriesAndClusters(Util.chartStats(), Runtime.allMarketRows, {
			scope = scope, rarity = rar, category = cat, search = MemoryDB.config.chartSearch or "",
			focusKey = MemoryDB.config.chartFocusKey, intervalSec = iv, clusterEnabled = cluOn,
			similarityThresh = 0.30, maxBars = zoomBars[zIdx],
		})
		plottedCache = plotted
		cluStatL.Text = string.format("%d->%d lines", meta.rawCount or 0, meta.plottedCount or 0)
		metaRsiL.Text = string.format("RSI:%.0f | S/R:%+.1f/%+.1f%%", meta.aggRsi or 50, meta.srLo or 0, meta.srHi or 0)

		for _, f in ipairs(linePool) do f.Visible = false end
		for _, f in ipairs(indPool) do f.Visible = false end
		for _, f in ipairs(blockPool) do f.Visible = false end
		for _, f in ipairs(volPool) do f.Visible = false end
		table.clear(hitPts)

		local minV, maxV = -2, 2
		for _, s in ipairs(plotted) do
			for _, b in ipairs(s.pctBlocks) do
				if b.l < minV then minV = b.l end; if b.h > maxV then maxV = b.h end
			end
		end
		if MemoryDB.config.chartIndBB and meta.bbLo and meta.bbHi then
			for _, v in ipairs(meta.bbLo) do if v < minV then minV = v end end
			for _, v in ipairs(meta.bbHi) do if v > maxV then maxV = v end end
		end
		if maxV <= minV then maxV = minV + 4 end
		yMaxL.Text = string.format("%+.1f%%", maxV); yMidL.Text = string.format("%+.1f%%", (minV + maxV) / 2); yMinL.Text = string.format("%+.1f%%", minV)

		local gL, gT, gW, gH = 14, 14, 548, 246
		local function toY(val: number): number return gT + (1 - (val - minV) / (maxV - minV)) * gH end

		-- Indicators (S/R, EMA, BB, VOL)
		local indIdx = 1
		if MemoryDB.config.chartIndSR and #plotted > 0 then
			if indIdx <= #indPool then UI.setLine(indPool[indIdx], gL, toY(meta.srHi), gL + gW, toY(meta.srHi), PAL.crimson, 1); indIdx += 1 end
			if indIdx <= #indPool then UI.setLine(indPool[indIdx], gL, toY(meta.srLo), gL + gW, toY(meta.srLo), PAL.emerald, 1); indIdx += 1 end
		end
		local function drawInd(arr: { number }?, col: Color3)
			if not arr or #arr < 2 then return end
			for i = 1, #arr - 1 do
				if indIdx > #indPool then break end
				local x1, x2 = gL + ((i - 1) / (#arr - 1)) * gW, gL + (i / (#arr - 1)) * gW
				UI.setLine(indPool[indIdx], x1, toY(arr[i]), x2, toY(arr[i + 1]), col, 1); indIdx += 1
			end
		end
		if MemoryDB.config.chartIndEMA then drawInd(meta.emaFast, PAL.gold); drawInd(meta.emaSlow, PAL.cyan) end
		if MemoryDB.config.chartIndBB then drawInd(meta.bbHi, PAL.purple); drawInd(meta.bbLo, PAL.purple) end
		if MemoryDB.config.chartIndVol and meta.volPts and #meta.volPts >= 1 then
			local vMax = 1; for _, v in ipairs(meta.volPts) do if v > vMax then vMax = v end end
			local vn = #meta.volPts
			for i = 1, math.min(vn, #volPool) do
				local vh = math.max(2, math.floor((meta.volPts[i] / vMax) * 34))
				local vx = gL + ((vn > 1 and (i - 1) / (vn - 1) or 0.5) * gW)
				local vf = volPool[i]; vf.Visible = true; vf.Size = u2(6, vh); vf.Position = u2(vx - 3, 272 - vh)
			end
		end

		-- Plot series (LINES or Red/Green BLOCKS)
		local lIdx, bIdx = 1, 1
		local numSer = math.max(1, #plotted)
		for sIdx, ser in ipairs(plotted) do
			local blks = ser.pctBlocks; local nb = #blks
			if style == "LINES" then
				if nb == 1 then
					local x, y = gL + gW * 0.5, toY(blks[1].c)
					hitPts[#hitPts + 1] = { x = x, y = y, ser = ser, blkIdx = 1 }
					if bIdx <= #blockPool then local d = blockPool[bIdx]; bIdx += 1; d.Visible = true; d.Size = u2(6, 6); d.Position = u2(x - 3, y - 3); d.BackgroundColor3 = ser.color end
				else
					for i = 1, nb - 1 do
						if lIdx > #linePool then break end
						local x1, y1 = gL + ((i - 1) / (nb - 1)) * gW, toY(blks[i].c)
						local x2, y2 = gL + (i / (nb - 1)) * gW, toY(blks[i + 1].c)
						UI.setLine(linePool[lIdx], x1, y1, x2, y2, ser.color, ser.isCluster and 2.5 or 2); lIdx += 1
						hitPts[#hitPts + 1] = { x = x2, y = y2, ser = ser, blkIdx = i + 1 }
					end
					if nb >= 1 then hitPts[#hitPts + 1] = { x = gL, y = toY(blks[1].c), ser = ser, blkIdx = 1 } end
				end
			else
				local slotW = math.max(4, math.floor(gW / math.max(1, nb) / math.min(4, numSer)) - 1)
				local offX = ((sIdx - 1) % math.min(4, numSer)) * (slotW + 1)
				for i = 1, nb do
					if bIdx > #blockPool then break end
					local blk = blks[i]
					local x = gL + ((nb > 1 and (i - 1) / (nb - 1) or 0.5) * (gW - 14)) + offX
					local yO, yC = toY(blk.o), toY(blk.c)
					local topY, h = math.min(yO, yC), math.max(4, math.abs(yC - yO))
					local f = blockPool[bIdx]; bIdx += 1
					f.Visible = true; f.Size = u2(slotW, h); f.Position = u2(x, topY)
					f.BackgroundColor3 = (blk.c >= blk.o) and PAL.emerald or PAL.crimson
					hitPts[#hitPts + 1] = { x = x + slotW / 2, y = topY + h / 2, ser = ser, blkIdx = i }
				end
			end
		end

		for i = 1, 6 do
			local leg, ser = legBtns[i], plotted[i]
			if ser then
				leg.btn.Visible = true; leg.ref.ser = ser
				leg.btn.Text = string.format("%s\n%+.1f%%", tostring(ser.name):sub(1, 11), ser.lastPct or 0)
				leg.btn.TextColor3 = ser.color or PAL.text
			else leg.btn.Visible = false; leg.ref.ser = nil end
		end
	end
end

local function buildChartsView2(pg: Frame)
	local b30s = UI.btn(pg, "30s", u2(44, 22), u2(6, 0), PAL.card, PAL.text, function() MemoryDB.config.predHorizon = "30s"; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local b1m  = UI.btn(pg, "1m",  u2(44, 22), u2(54, 0), PAL.card, PAL.text, function() MemoryDB.config.predHorizon = "1m"; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local b1h  = UI.btn(pg, "1h",  u2(44, 22), u2(102, 0), PAL.card, PAL.text, function() MemoryDB.config.predHorizon = "1h"; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local statL = UI.lbl(pg, "Evaluating predictions...", u2(426, 22), u2(154, 0), 9, PAL.gold, Enum.TextXAlignment.Right)

	local pCanvas = Instance.new("Frame"); pCanvas.Size = u2(576, 158); pCanvas.Position = u2(6, 26); pCanvas.BackgroundColor3 = PAL.black; pCanvas.BorderSizePixel = 0; pCanvas.ClipsDescendants = true; pCanvas.Parent = pg
	UI.corner(pCanvas, 6); UI.stroke(pCanvas, PAL.border, 1)
	UI.lbl(pCanvas, "GOLD = PREDICTED % MOVE  |  GREEN = ACTUAL % MOVE", u2(360, 14), u2(8, 3), 8, PAL.dim)
	local zeroLine = Instance.new("Frame"); zeroLine.Size = u2(576, 1); zeroLine.BackgroundColor3 = Color3.fromRGB(52, 56, 72); zeroLine.BorderSizePixel = 0; zeroLine.Parent = pCanvas
	local predPool = UI.linePool(pCanvas, 44, 3)
	local actPool  = UI.linePool(pCanvas, 44, 4)

	local listBox = Instance.new("Frame"); listBox.Size = u2(576, 174); listBox.Position = u2(6, 188); listBox.BackgroundColor3 = PAL.black; listBox.BorderSizePixel = 0; listBox.Parent = pg
	UI.corner(listBox, 6); UI.stroke(listBox, PAL.border, 1)
	UI.lbl(listBox, "LIVE MULTI-STOCK FORECASTS (ADAPTIVE CALIBRATION)", u2(400, 14), u2(8, 3), 8, PAL.gold)
	local rows = {}
	for i = 1, 7 do
		local r = Instance.new("Frame"); r.Size = u2(564, 20); r.Position = u2(6, 19 + (i - 1) * 22); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Visible = false; r.Parent = listBox; UI.corner(r, 3)
		rows[i] = { frame = r, txt = UI.lbl(r, "", u2(552, 20), u2(6, 0), 9, PAL.text) }
	end

	return function()
		local hKey = MemoryDB.config.predHorizon or "1m"
		b30s.BackgroundColor3 = (hKey == "30s") and PAL.gold or PAL.card; b30s.TextColor3 = (hKey == "30s") and PAL.black or PAL.text
		b1m.BackgroundColor3  = (hKey == "1m") and PAL.gold or PAL.card;  b1m.TextColor3  = (hKey == "1m") and PAL.black or PAL.text
		b1h.BackgroundColor3  = (hKey == "1h") and PAL.gold or PAL.card;  b1h.TextColor3  = (hKey == "1h") and PAL.black or PAL.text

		local ps = LearningDB.predStats and LearningDB.predStats[hKey] or nil
		if ps and (ps.n or 0) > 0 then
			statL.Text = string.format("[%s] DirAcc: %.0f%% (%d/%d) | AvgErr: %.2f%% | Scale: %.2fx | Bias: %+.2f%%",
				hKey, ps.dirHits / ps.n * 100, ps.dirHits, ps.n, ps.emaAbsErr or 0, ps.scaleFactor or 1, ps.biasPct or 0)
		else
			statL.Text = string.format("[%s] Gathering live prediction outcomes (%d queued)...", hKey, #(LearningDB.pendingPreds or {}))
		end

		local hist = Util.recent(LearningDB.predHistory and LearningDB.predHistory[hKey], "ts")
		local nh = #hist
		for _, f in ipairs(predPool) do f.Visible = false end
		for _, f in ipairs(actPool) do f.Visible = false end
		if nh >= 2 then
			local mn, mx = 0, 0
			for _, p in ipairs(hist) do
				mn = math.min(mn, p.predPct or 0, p.actualPct or 0)
				mx = math.max(mx, p.predPct or 0, p.actualPct or 0)
			end
			if mx <= mn then mx = mn + 2 end
			local gL, gT, gW, gH = 12, 22, 552, 126
			local room = (mx - mn) * 0.15; mn -= room; mx += room
			local function yOf(v) return gT + (1 - (v - mn) / (mx - mn)) * gH end
			zeroLine.Position = u2(0, math.clamp(yOf(0), 18, 150))
			for i = 1, math.min(nh - 1, #predPool) do
				local x1, x2 = gL + ((i - 1) / (nh - 1)) * gW, gL + (i / (nh - 1)) * gW
				UI.setLine(predPool[i], x1, yOf(hist[i].predPct or 0), x2, yOf(hist[i + 1].predPct or 0), PAL.gold, 2)
				UI.setLine(actPool[i], x1, yOf(hist[i].actualPct or 0), x2, yOf(hist[i + 1].actualPct or 0), PAL.emerald, 2)
			end
		else
			zeroLine.Position = u2(0, 80)
		end

		-- Live forecasts across top active stocks
		local movers = {}
		for _, r in ipairs(Runtime.allMarketRows) do
			if not r.stale and ((r.ask or 0) > 0 or (r.market or 0) > 0) then movers[#movers + 1] = r end
		end
		table.sort(movers, function(a, b) return (a.demandScore or 0) > (b.demandScore or 0) end)
		for i = 1, 7 do
			local slot, r = rows[i], movers[i]
			local st = r and MarketDB.stats[r.tag] or nil
			if r and st and r.ind then
				local pred = Algo.ComputeMarketPrediction(st, r.ind, LearningDB, hKey)
				slot.frame.Visible = true
				slot.txt.Text = string.format("%-16s | Ask:%-7s | %s Pred:%+.2f%% -> %-7s | Pat:%-11s | Acc:%.0f%%",
					r.name:sub(1, 16), Util.fmtCompact(r.ask), hKey, pred.predPct, Util.fmtCompact(pred.predPrice), pred.pattern, pred.dirHitRate)
				slot.txt.TextColor3 = pred.predPct >= 1.0 and PAL.emerald or (pred.predPct <= -1.0 and PAL.crimson or PAL.text)
			else slot.frame.Visible = false end
		end
	end
end

local function buildChartsView3(pg: Frame)
	-- 3-Panel Display (Not a graph): Thoughts on Suggestions | Learned Patterns | Manage & Delete Suggestions
	local p1 = Instance.new("Frame"); p1.Size = u2(284, 174); p1.Position = u2(6, 0); p1.BackgroundColor3 = PAL.black; p1.BorderSizePixel = 0; p1.Parent = pg; UI.corner(p1, 6); UI.stroke(p1, PAL.border, 1)
	UI.lbl(p1, "1) ALGO DECISIONS ON YOUR SUGGESTIONS", u2(272, 16), u2(6, 3), 8, PAL.gold)
	local p1Rows = {}
	for i = 1, 6 do
		local r = Instance.new("Frame"); r.Size = u2(274, 24); r.Position = u2(5, 21 + (i - 1) * 25); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Visible = false; r.Parent = p1; UI.corner(r, 3)
		p1Rows[i] = { frame = r, txt = UI.lbl(r, "", u2(264, 24), u2(5, 0), 8, PAL.text) }; p1Rows[i].txt.TextWrapped = true
	end

	local p2 = Instance.new("Frame"); p2.Size = u2(286, 174); p2.Position = u2(296, 0); p2.BackgroundColor3 = PAL.black; p2.BorderSizePixel = 0; p2.Parent = pg; UI.corner(p2, 6); UI.stroke(p2, PAL.border, 1)
	UI.lbl(p2, "2) LEARNED PATTERNS & CALIBRATIONS", u2(274, 16), u2(6, 3), 8, PAL.cyan)
	local p2Rows = {}
	for i = 1, 6 do
		local r = Instance.new("Frame"); r.Size = u2(276, 24); r.Position = u2(5, 21 + (i - 1) * 25); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Visible = false; r.Parent = p2; UI.corner(r, 3)
		p2Rows[i] = { frame = r, txt = UI.lbl(r, "", u2(266, 24), u2(5, 0), 8, PAL.text) }; p2Rows[i].txt.TextWrapped = true
	end

	local p3 = Instance.new("Frame"); p3.Size = u2(576, 184); p3.Position = u2(6, 178); p3.BackgroundColor3 = PAL.black; p3.BorderSizePixel = 0; p3.Parent = pg; UI.corner(p3, 6); UI.stroke(p3, PAL.border, 1)
	UI.lbl(p3, "3) YOUR ACTIVE SUGGESTIONS (CLICK LINE/BLOCK IN CHART 1 TO ADD)", u2(440, 18), u2(8, 3), 8, PAL.emerald)
	UI.btn(p3, "CLEAR ALL", u2(78, 18), u2(492, 3), PAL.crimson, PAL.text, function() clearAllUserSuggestions() end)

	local p3Rows = {}
	for i = 1, 6 do
		local r = Instance.new("Frame"); r.Size = u2(564, 24); r.Position = u2(6, 24 + (i - 1) * 26); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Visible = false; r.Parent = p3; UI.corner(r, 4)
		local ref = { id = nil :: string? }
		UI.btn(r, "DEL", u2(42, 18), u2(516, 3), PAL.crimson, PAL.text, function() if ref.id then removeUserSuggestion(ref.id) end end)
		p3Rows[i] = { frame = r, ref = ref, txt = UI.lbl(r, "", u2(506, 24), u2(6, 0), 9, PAL.text) }
	end

	return function()
		local thoughts = LearningDB.suggestionThoughts or {}
		for i = 1, 6 do
			local slot, th = p1Rows[i], thoughts[i]
			if th then
				slot.frame.Visible = true
				slot.txt.Text = string.format("[%s] %s -> %s: %s", th.action, tostring(th.name):sub(1, 11), th.verdict, th.reason)
				slot.txt.TextColor3 = (th.colTag == "GOOD") and PAL.emerald or (th.colTag == "BAD" and PAL.crimson or (th.colTag == "WARN" and PAL.amber or PAL.text))
			else slot.frame.Visible = false end
		end

		local ins = LearningDB.patternInsights or {}
		for i = 1, 6 do
			local slot, item = p2Rows[i], ins[i]
			if item then
				slot.frame.Visible = true
				slot.txt.Text = string.format("%s (%s)", item.text, item.reason)
				slot.txt.TextColor3 = (item.tag == "GOOD") and PAL.emerald or (item.tag == "WARN" and PAL.amber or PAL.cyan)
			else slot.frame.Visible = false end
		end

		local sugs = MemoryDB.config.userSuggestions or {}
		for i = 1, 6 do
			local slot, sg = p3Rows[i], sugs[i]
			if sg then
				slot.frame.Visible = true; slot.ref.id = sg.id
				local tStr = sg.targetPrice and (" @ " .. Util.fmtCompact(sg.targetPrice)) or ""
				slot.txt.Text = string.format("[%s] %s%s | Added %s", sg.action, tostring(sg.name):sub(1, 22), tStr, os.date("%H:%M:%S", sg.ts or os.time()))
				slot.txt.TextColor3 = (sg.action == "BUY" and PAL.emerald) or (sg.action == "SELL" and PAL.amber) or PAL.gold
			else slot.frame.Visible = false; slot.ref.id = nil end
		end
	end
end

-- [SHARED CANDLE CHART] used by the Charts tab and Manual Mode
function Util.icon(parent: any, key: string, x: number, y: number, size: number): any
	local info, img = Util.parseKey(key), nil
	pcall(function()
		for _, field in ipairs({ "Icon", "Image", "ImageId", "Thumbnail" }) do
			local v = info[field] or (info.Def and info.Def[field])
			if type(v) == "number" then img = "rbxassetid://" .. v
			elseif type(v) == "string" and v ~= "" then img = string.match(v, "^%d+$") and ("rbxassetid://" .. v) or v end
			if img then break end
		end
	end)
	local f: any = Instance.new(img and "ImageLabel" or "TextLabel")
	f.Size = u2(size, size); f.Position = u2(x, y); f.BackgroundColor3 = PAL.black; f.BorderSizePixel = 0; f.ZIndex = 3
	if img then f.Image = img
	else
		f.Text = string.sub(info and info.Name or key, 1, 1); f.TextColor3 = PAL.gold
		f.Font = Enum.Font.GothamBold; f.TextSize = math.floor(size * 0.6)
	end
	f.Parent = parent; UI.corner(f, 5)
	return f
end

-- [CHART] layout ported from tstock by Gabe Banks (core.py): framed title, left price
-- axis with ticks, thin wicks, solid fixed-width bodies, time labels, padding.
local TF_KEEP = { ["60"] = 360, ["300"] = 576, ["1800"] = 672 } -- 6h, 2 days, 14 days

function Util.addCandle(st: any, at: number, price: number, listed: number)
	if price <= 0 then return end
	st.tf = st.tf or {}
	for name, keep in pairs(TF_KEEP) do
		local sec = tonumber(name)
		local bucket = at // sec * sec
		local list = st.tf[name] or {}
		st.tf[name] = list
		local c = list[#list]
		if c and c[1] == bucket then
			c[3] = math.max(c[3], price); c[4] = math.min(c[4], price); c[5] = price; c[6] = listed; c[7] = (c[7] or 1) + 1
		elseif not c or bucket > c[1] then
			table.insert(list, { bucket, price, price, price, price, listed, 1 }) -- t,o,h,l,c,listed,readings
			while #list > keep do table.remove(list, 1) end
		end
	end
end

-- price reading for the open chart only: it does not feed the bot's statistics
function Util.liveRead(it: any): any
	local st = MarketDB.stats[it.tag]
	if not st then return nil end
	local ok, sent, res = pcall(function() return Rem.Guide:InvokeServer(it.key, it.g, it.l) end)
	if not (ok and sent and type(res) == "table") then return nil end
	local r = { t = os.time(), market = tonumber(res.Market) or 0, ask = tonumber(res.Ask) or 0, bid = tonumber(res.Bid) or 0, listed = tonumber(res.Listed) or 0 }
	if r.market <= 0 then return nil end
	Util.addCandle(st, r.t, r.market, r.listed)
	if r.market ~= st.chartLast then
		st.chartLast = r.market
		Store.log({ t = r.t, tag = it.tag, key = it.key, mkt = r.market, ask = r.ask, bid = r.bid, listed = r.listed })
	end
	st.chartReadAt = r.t
	dirty.market = true
	return r
end

-- fill in candles older than the recorded ones from the saved price changes
function Util.backfill(st: any)
	if not st then return end
	st.tf = st.tf or {}
	local old = { tf = {} }
	for _, e in ipairs(st.movementEvents or {}) do Util.addCandle(old, e.t, tonumber(e.mkt) or 0, e.listed or 0) end
	for name, keep in pairs(TF_KEEP) do
		local list = st.tf[name] or {}
		local first = list[1] and list[1][1] or math.huge
		local at = 1
		for _, c in ipairs(old.tf[name] or {}) do
			if c[1] < first then table.insert(list, at, c); at += 1 end
		end
		while #list > keep do table.remove(list, 1) end
		st.tf[name] = list
	end
end

-- save real 1m / 5m / 30m candles for items you view, hold or watch
function Util.recordCandles(tag: string, st: any, at: number?, px: number?, listed: number?)
	local cfg = MemoryDB.config
	local key = st.key
	local lots = LearningDB.costLots and LearningDB.costLots[key]
	if not ((cfg.chartWatch or {})[tag] or (lots and #lots > 0) or (cfg.watchAlerts or {})[key]) then return end
	if not st.tf then -- first time: seed from the changes already saved, so switching to candles loses nothing
		for _, e in ipairs(st.movementEvents or {}) do Util.addCandle(st, e.t, tonumber(e.mkt) or 0, e.listed or 0) end
	end
	Util.addCandle(st, at or os.time(), tonumber(px or st.market) or 0, listed or st.listed or 0)
end

-- charts only show points from chartsSince on; nothing is removed from the files
function Util.recent(list: any, field: string?): any
	local since = MarketDB.chartsSince or 0
	if since == 0 then return list or {} end
	local out = {}
	for _, p in ipairs(list or {}) do
		if (p[field or "t"] or 0) >= since then table.insert(out, p) end
	end
	return out
end

function Util.chartStats(): any
	if (MarketDB.chartsSince or 0) == 0 then return MarketDB.stats end
	local out = {}
	for tag, st in pairs(MarketDB.stats) do
		local copy = table.clone(st)
		copy.movementEvents = Util.recent(st.movementEvents)
		out[tag] = copy
	end
	return out
end

function Util.savePoint(name: string, v: number)
	MemoryDB.graph = MemoryDB.graph or {}
	local list = MemoryDB.graph[name] or {}
	MemoryDB.graph[name] = list
	table.insert(list, { t = os.time(), v = v })
	while #list > 200 do table.remove(list, 1) end
	Store.log({ g = name, v = v })
	dirty.memory = true
end

-- runs once per launch: recover journaled points, apply the 24-hour rule, reload dashboard graphs
function Util.startupCharts()
	local now, newest, graphLines = os.time(), 0, {}
	for _, st in pairs(MarketDB.stats) do newest = math.max(newest, tonumber(st.updatedAt) or 0) end
	for _, day in ipairs({ now - 86400, now }) do
		local path = Store.logPath(day)
		local ok, raw = false, nil
		if hasRead and hasIsFile and isfile(path) then ok, raw = pcall(readfile, path) end
		if ok and type(raw) == "string" then
			for line in raw:gmatch("[^\n]+") do
				-- read the time cheaply first; decode only lines the last full save missed
				local t = tonumber(line:match('"t":(%d+)')) or 0
				local graph = line:find('"g":', 1, true) ~= nil
				if not graph then newest = math.max(newest, t) end
				local saved = (graph and MemoryDB.savedAt or MarketDB.savedAt) or 0
				local okD, r = false, nil
				if t > saved then okD, r = pcall(function() return HttpService:JSONDecode(line) end) end
				if okD and type(r) == "table" then
					if r.g then
						table.insert(graphLines, r)
					else
						local st = r.tag and MarketDB.stats[r.tag]
						if st then Util.recordCandles(r.tag, st, r.t, r.mkt, r.listed); dirty.market = true end
					end
				end
			end
		end
	end
	MemoryDB.graph = MemoryDB.graph or {}
	for _, r in ipairs(graphLines) do
		MemoryDB.graph[r.g] = MemoryDB.graph[r.g] or {}
		table.insert(MemoryDB.graph[r.g], { t = r.t, v = r.v })
	end
	if newest > 0 and now - newest > 86400 then
		MarketDB.chartsSince = now
		flushJson("market", true)
	end
	for name, series in pairs({ profit = Runtime.profit1sSeries, pulse = Runtime.pulse1sSeries }) do
		for _, p in ipairs(Util.recent(MemoryDB.graph[name])) do Util.pushHist(series, p.v, 30) end
	end
	for _, msg in ipairs(Store.problems) do
		warn("[APL] " .. msg); pushDecision(msg, PAL.crimson); Runtime.statusMessage = msg
	end
end

local function chartSeries(st: any, tf: string): ({ any }, string, boolean)
	local function build(name: string)
		local out, real, sec = {}, 0, tonumber(name)
		local since = MarketDB.chartsSince or 0
		for _, c in ipairs((st.tf and st.tf[name]) or {}) do
			if c[1] + sec <= since then continue end
			local prev = out[#out]
			if prev then
				local t = math.max(prev.t + sec, c[1] - sec * 60)
				while t < c[1] do -- quiet time shows as dots, like a real time axis
					table.insert(out, { t = t, o = prev.c, h = prev.c, l = prev.c, c = prev.c, n = prev.n, gap = true }); t += sec
				end
			end
			-- open at the previous close, so a move between two readings still shows as a body
			local o = out[#out] and out[#out].c or c[2]
			table.insert(out, { t = c[1], o = o, h = math.max(c[3], o), l = math.min(c[4], o), c = c[5], n = c[6], r = c[7] or 1 })
			if o ~= c[5] or c[3] ~= c[4] then real += 1 end -- count only candles that moved
		end
		return out, real
	end
	local names = { ["1m"] = "60", ["5m"] = "300", ["30m"] = "1800" }
	if names[tf] then
		local out = build(names[tf]); return out, tf, false
	end
	-- shortest timeframe where at least half of the recent candles hold 3 or more readings
	for _, pair in ipairs({ { "60", "1m" }, { "300", "5m" }, { "1800", "30m" } }) do
		local out = build(pair[1])
		local n, rich = math.min(#out, 30), 0
		for i = #out - n + 1, #out do if (out[i].r or 0) >= 3 then rich += 1 end end
		if n >= 5 and rich >= n / 2 then return out, pair[2], tf == "LINE" end
	end
	for _, pair in ipairs({ { "60", "1m" }, { "300", "5m" }, { "1800", "30m" } }) do
		local out, real = build(pair[1])
		if real >= 15 then return out, pair[2], tf == "LINE" end
	end
	-- not enough timed candles yet: one candle per price move (grouped when there are many)
	local moves, last = {}, nil
	for _, e in ipairs(Util.recent(st.movementEvents)) do
		if (e.c or 0) > 0 and e.c ~= last then
			table.insert(moves, { t = e.t, c = e.c, n = e.listed or 0 }); last = e.c
		end
	end
	if st.chartLast and last and st.chartLast ~= last and (st.chartReadAt or 0) > moves[#moves].t then
		table.insert(moves, { t = st.chartReadAt, c = st.chartLast, n = st.listed or 0 })
	end
	local out, per = {}, math.max(1, math.ceil((#moves - 1) / 60))
	for i = 2, #moves, per do
		local o = moves[i - 1].c
		local k = { t = moves[i].t, o = o, h = o, l = o, c = o, n = 0 }
		for j = i, math.min(#moves, i + per - 1) do
			local m = moves[j]
			k.h, k.l, k.c, k.n, k.t = math.max(k.h, m.c), math.min(k.l, m.c), m.c, m.n, m.t
		end
		table.insert(out, k)
	end
	return out, "price moves", false
end

-- [CHART] TradingView-style Luau chart supporting all 6 dash-tvlwc series types + Hollow candles,
-- 5 dark themes from EMA.png, stacked RSI sub-pane, dual EMA/SMA/BB/S&R/Volume overlays,
-- drag to pan, pinch/wheel to zoom, tap or press-and-hold for crosshair.
Util.CHART_KINDS = {
	{ id = "Candles",   label = "Candles",   desc = "Filled OHLC bodies + wicks" },
	{ id = "Hollow",    label = "Hollow",    desc = "Outlined bull, filled bear" },
	{ id = "Bar",       label = "Bar",       desc = "OHLC tick bars" },
	{ id = "Line",      label = "Line",      desc = "Connected close prices" },
	{ id = "Area",      label = "Area",      desc = "Line + vertical fade fill" },
	{ id = "Baseline",  label = "Baseline",  desc = "Split above / below cost" },
	{ id = "Histogram", label = "Histogram", desc = "Vertical column bars" },
}
Util.CHART_KIND_ORDER = { "Candles", "Hollow", "Bar", "Line", "Area", "Baseline", "Histogram" }

Util.CHART_THEMES = {
	CLASSIC = {
		label = "Classic", bg = Color3.fromRGB(16, 17, 20), grid = Color3.fromRGB(34, 36, 42),
		axis = Color3.fromRGB(150, 156, 170), up = Color3.fromRGB(22, 199, 132), down = Color3.fromRGB(234, 57, 67),
		line = Color3.fromRGB(56, 189, 248), areaTop = Color3.fromRGB(56, 189, 248),
		ema1 = Color3.fromRGB(246, 198, 72), ema2 = Color3.fromRGB(217, 130, 43), sma = Color3.fromRGB(110, 231, 183),
		bb = Color3.fromRGB(130, 145, 175), rsi = Color3.fromRGB(246, 198, 72), rsiBand = Color3.fromRGB(180, 90, 190),
	},
	GOLD = {
		label = "Gold", bg = Color3.fromRGB(18, 17, 14), grid = Color3.fromRGB(38, 36, 30),
		axis = Color3.fromRGB(172, 165, 148), up = Color3.fromRGB(230, 212, 46), down = Color3.fromRGB(190, 58, 168),
		line = Color3.fromRGB(246, 198, 72), areaTop = Color3.fromRGB(246, 198, 72),
		ema1 = Color3.fromRGB(250, 214, 78), ema2 = Color3.fromRGB(224, 146, 38), sma = Color3.fromRGB(148, 226, 255),
		bb = Color3.fromRGB(150, 140, 118), rsi = Color3.fromRGB(240, 176, 56), rsiBand = Color3.fromRGB(190, 74, 180),
	},
	SLATE = {
		label = "Slate", bg = Color3.fromRGB(24, 30, 48), grid = Color3.fromRGB(44, 54, 80),
		axis = Color3.fromRGB(165, 180, 210), up = Color3.fromRGB(46, 214, 214), down = Color3.fromRGB(218, 52, 208),
		line = Color3.fromRGB(70, 220, 230), areaTop = Color3.fromRGB(46, 214, 214),
		ema1 = Color3.fromRGB(250, 214, 92), ema2 = Color3.fromRGB(255, 138, 92), sma = Color3.fromRGB(160, 255, 210),
		bb = Color3.fromRGB(130, 160, 220), rsi = Color3.fromRGB(70, 220, 230), rsiBand = Color3.fromRGB(218, 52, 208),
	},
	MIDNIGHT = {
		label = "Midnight", bg = Color3.fromRGB(12, 13, 16), grid = Color3.fromRGB(30, 33, 40),
		axis = Color3.fromRGB(148, 160, 178), up = Color3.fromRGB(38, 198, 218), down = Color3.fromRGB(98, 114, 164),
		line = Color3.fromRGB(56, 189, 248), areaTop = Color3.fromRGB(38, 166, 218),
		ema1 = Color3.fromRGB(246, 198, 72), ema2 = Color3.fromRGB(255, 128, 84), sma = Color3.fromRGB(230, 234, 242),
		bb = Color3.fromRGB(110, 130, 160), rsi = Color3.fromRGB(246, 198, 72), rsiBand = Color3.fromRGB(186, 85, 211),
	},
	INDIGO = {
		label = "Indigo", bg = Color3.fromRGB(13, 16, 24), grid = Color3.fromRGB(30, 36, 52),
		axis = Color3.fromRGB(142, 152, 182), up = Color3.fromRGB(64, 212, 128), down = Color3.fromRGB(84, 96, 134),
		line = Color3.fromRGB(116, 132, 255), areaTop = Color3.fromRGB(96, 112, 245),
		ema1 = Color3.fromRGB(140, 180, 255), ema2 = Color3.fromRGB(246, 198, 72), sma = Color3.fromRGB(110, 235, 190),
		bb = Color3.fromRGB(116, 128, 175), rsi = Color3.fromRGB(116, 132, 255), rsiBand = Color3.fromRGB(150, 90, 220),
	},
}
Util.CHART_THEME_ORDER = { "CLASSIC", "GOLD", "SLATE", "MIDNIGHT", "INDIGO" }

function Util.candleChart(holder: any, tag: string, W: number?, H: number?, o: any): number
	local cfg = MemoryDB.config
	cfg.chartWatch = cfg.chartWatch or {}
	cfg.chartWatch[tag] = os.time()

	local function getDims(opts: any)
		local sc = ((Runtime.uiScale and Runtime.uiScale > 0) and Runtime.uiScale or 1) * ((opts and opts.scale) or 1)
		local auto = (opts and opts.autoSize) or (W == nil) or (H == nil)
		local totalW = auto and math.max(240, math.floor(holder.AbsoluteSize.X / sc)) or ((W :: number) + 64)
		local totalH = auto and math.max(150, math.floor(holder.AbsoluteSize.Y / sc)) or (H :: number)
		local hideHud = opts and opts.hideHud == true
		local LX = hideHud and 4 or 22
		local TOP = (opts and opts.topPad) or (hideHud and 18 or (opts and opts.compact and 18 or 34))
		local AXIS = 52
		local BOT = 22
		local PW = math.max(120, totalW - LX - AXIS)
		local PH = math.max(80, totalH - TOP - BOT)
		return totalW, totalH, LX, TOP, AXIS, PW, PH
	end

	Util.chartStates = Util.chartStates or {}
	local S: any = Util.chartStates[holder]
	if not S then
		local totalW, totalH, LX, TOP, AXIS, PW, PH = getDims(o)
		S = { tool = "cross", zoom = o.zoom, back = o.back, czoom = o.zoom, passed = o.back, returned = o.back,
			totalW = totalW, totalH = totalH, LX = LX, TOP = TOP, AXIS = AXIS, PW = PW, PH = PH }
		Util.chartStates[holder] = S
		local function frame(parent, x, y, w, h, col, z)
			local f = Instance.new("Frame"); f.Position = u2(x, y); f.Size = u2(w, h); f.BackgroundColor3 = col
			f.BorderSizePixel = 0; f.ZIndex = z or 1; f.Parent = parent; return f
		end
		local draw = frame(holder, 0, 0, totalW, totalH, PAL.black); draw.BackgroundTransparency = 1
		local function touchArea(y, h)
			local b = Instance.new("TextButton"); b.Text = ""; b.AutoButtonColor = false; b.BackgroundTransparency = 1
			b.Position = u2(LX, y); b.Size = u2(PW, h); b.ZIndex = 5; b.Parent = holder; return b
		end
		local pad, bar = touchArea(TOP, PH), touchArea(totalH - 12, 12)
		local vline, hline = frame(pad, 0, 0, 1, PH, PAL.dim, 6), frame(pad, 0, 0, PW, 1, PAL.dim, 6)
		local tagP = UI.lbl(pad, "", u2(AXIS - 2, 13), u2(PW + 1, 0), 9, PAL.black, Enum.TextXAlignment.Center)
		tagP.BackgroundTransparency = 0; tagP.BackgroundColor3 = PAL.text; tagP.ZIndex = 7
		vline.Visible, hline.Visible, tagP.Visible = false, false, false

		local function syncChrome()
			local tW, tH, lx, tp, ax, pw, ph = getDims(S.o or o)
			S.totalW, S.totalH, S.LX, S.TOP, S.AXIS, S.PW, S.PH = tW, tH, lx, tp, ax, pw, ph
			draw.Size = u2(tW, tH)
			pad.Position = u2(lx, tp); pad.Size = u2(pw, ph)
			bar.Position = u2(lx, tH - 12); bar.Size = u2(pw, 12)
			vline.Size = u2(1, ph); hline.Size = u2(pw, 1)
			tagP.Size = u2(ax - 2, 13)
		end

		local function local_(inp)
			local k = math.max(0.01, pad.AbsoluteSize.X / math.max(1, S.PW))
			return (inp.Position.X - pad.AbsolutePosition.X) / k, (inp.Position.Y - pad.AbsolutePosition.Y) / k
		end
		local function legend(i)
			local c, g = S.data[i], S.g
			if not (c and g and g.legend) then return end
			local th = g.theme
			local hex = (c.c >= c.o and th.up or th.down):ToHex()
			local function v(n) return string.format('<font color="#%s">%s</font>', hex, Util.fmtCompact(n)) end
			local indTxt = ""
			if g.indText and g.indText ~= "" then indTxt = "  " .. g.indText end
			g.legend.Text = string.format("%s  O %s H %s L %s C %s V %s %s%s", g.name, v(c.o), v(c.h), v(c.l), v(c.c),
				Util.fmtCompact(c.n or 0), os.date("%H:%M", c.t), indTxt)
		end
		local function cross(x, y)
			local g = S.g
			if not g then return end
			local i = math.clamp(g.first + math.floor((x + S.LX - g.start) / g.slot), g.first, g.last)
			local cx = math.floor(g.start + (i - g.first + 0.5) * g.slot) - S.LX
			y = math.clamp(y, 0, g.priceH)
			vline.Position = u2(cx, 0); hline.Position = u2(0, y); tagP.Position = u2(S.PW + 1, y - 6)
			tagP.Text = Util.fmtCompact(math.floor(g.hi - y / g.priceH * (g.hi - g.lo)))
			vline.Visible, hline.Visible, tagP.Visible = true, true, true
			legend(i)
		end
		local function redraw() S.sig = nil; S.render() end
		local press
		pad.InputBegan:Connect(function(inp)
			if inp.UserInputType ~= Enum.UserInputType.Touch and inp.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
			local x, y = local_(inp)
			local mine = { x = x, y = y, back = S.back, moved = false, hold = false }
			press = mine
			task.delay(0.35, function() if press == mine and not mine.moved then mine.hold = true; cross(x, y) end end)
		end)
		pad.InputChanged:Connect(function(inp)
			if not press or not S.g or (inp.UserInputType ~= Enum.UserInputType.Touch and inp.UserInputType ~= Enum.UserInputType.MouseMovement) then return end
			local x, y = local_(inp)
			if math.abs(x - press.x) > 6 or math.abs(y - press.y) > 10 then press.moved = true end
			if press.hold then cross(x, y)
			elseif press.moved then
				local back = math.clamp(press.back + math.floor((x - press.x) / S.g.slot), 0, math.max(0, #S.data - 10))
				if back ~= S.back then S.back = back; vline.Visible, hline.Visible, tagP.Visible = false, false, false; redraw() end
			end
		end)
		pad.InputEnded:Connect(function(inp)
			if inp.UserInputType ~= Enum.UserInputType.Touch and inp.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
			local p = press; press = nil
			local g = S.g
			if not p or p.moved or p.hold or not g then return end
			local price = math.floor(g.hi - math.clamp(p.y, 0, g.priceH) / g.priceH * (g.hi - g.lo))
			if S.tool == "line" then
				cfg.chartLines = cfg.chartLines or {}; cfg.chartLines[g.key] = cfg.chartLines[g.key] or {}
				table.insert(cfg.chartLines[g.key], price); S.tool = "cross"; dirty.memory = true; redraw()
			elseif S.tool == "ruler" then
				local i = math.clamp(g.first + math.floor((p.x + S.LX - g.start) / g.slot), g.first, g.last)
				if S.ruler and not S.ruler.to then S.ruler.to = { i = i, price = price } else S.ruler = { from = { i = i, price = price } } end
				redraw()
			else cross(p.x, p.y) end
		end)
		local function zoomBy(f)
			S.zoom = math.clamp(math.floor(S.zoom * f + 0.5), 20, 180); redraw()
		end
		local lastScale = 1
		pad.TouchPinch:Connect(function(_, scale, _, state)
			press = nil
			if state == Enum.UserInputState.Begin then lastScale = 1 end
			if scale > 0 and math.abs(scale - lastScale) > 0.08 then zoomBy(lastScale / scale); lastScale = scale end
		end)
		pad.MouseWheelForward:Connect(function() zoomBy(0.85) end)
		pad.MouseWheelBackward:Connect(function() zoomBy(1.18) end)
		local sliding = false
		local function slide(inp)
			local x = local_(inp)
			local total = #S.data
			local back = math.clamp(math.floor((1 - math.clamp(x / math.max(1, S.PW), 0, 1)) * total - S.zoom / 2), 0, math.max(0, total - 10))
			if back ~= S.back then S.back = back; redraw() end
		end
		bar.InputBegan:Connect(function(inp) if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then sliding = true; slide(inp) end end)
		bar.InputChanged:Connect(function(inp) if sliding then slide(inp) end end)
		bar.InputEnded:Connect(function() sliding = false end)
		local resizeConn = holder:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			if not S.o then return end
			local oldW, oldH = S.PW, S.PH
			syncChrome()
			if S.PW ~= oldW or S.PH ~= oldH then S.sig = nil; task.defer(function() if Util.chartStates and Util.chartStates[holder] == S then S.render() end end) end
		end)
		holder.Destroying:Connect(function() resizeConn:Disconnect(); Util.chartStates[holder] = nil end)

		S.render = function()
			local st = MarketDB.stats[S.tag]
			if not st then return end
			syncChrome()
			local LX, TOP, AXIS, PW, PH, H = S.LX, S.TOP, S.AXIS, S.PW, S.PH, S.totalH
			local o2 = S.o or {}
			local tf = o2.tf or cfg.chartTf or "AUTO"
			local kind = o2.kind or cfg.chartKind or "Candles"
			local themeKey = o2.theme or cfg.chartTheme or "CLASSIC"
			local th = Util.CHART_THEMES[themeKey] or Util.CHART_THEMES.CLASSIC
			local showRsi = (o2.rsi ~= nil) and o2.rsi or (cfg.chartRsi == true)
			local showEma = (o2.ema ~= nil) and o2.ema or (cfg.chartShowEma ~= false)
			local showSma = (o2.sma ~= nil) and o2.sma or (cfg.chartShowSma == true)
			local showBb  = (o2.bb  ~= nil) and o2.bb  or (cfg.chartShowBb  == true)
			local showVol = (o2.vol ~= nil) and o2.vol or (cfg.chartShowVol ~= false)
			local showSr  = (o2.sr  ~= nil) and o2.sr  or (cfg.chartShowSr  ~= false)
			local emaP1 = math.clamp(tonumber(cfg.chartEmaFast) or 9, 2, 50)
			local emaP2 = math.clamp(tonumber(cfg.chartEmaSlow) or 21, 3, 100)
			local smaP  = math.clamp(tonumber(cfg.chartSmaPeriod) or 14, 2, 60)
			local rsiP  = math.clamp(tonumber(cfg.chartRsiPeriod) or 14, 2, 40)

			local data, used, sparse = chartSeries(st, tf)
			S.data = data
			S.back = math.clamp(S.back, 0, math.max(0, #data - 10))
			local ex = Util.getEx(Util.getPData())
			local orders = {}
			for _, of in ipairs(ex and ex.Offers or {}) do if of.ItemKey == st.key then table.insert(orders, of) end end
			local marks = (cfg.chartLines or {})[st.key] or {}
			local newest = data[#data]
			local sig = table.concat({ S.tag, tf, kind, themeKey, tostring(PW), tostring(PH), tostring(o2.hideHud), tostring(o2.compact),
				tostring(showRsi), tostring(showEma), tostring(showSma), tostring(showBb), tostring(showVol), tostring(showSr),
				S.tool, S.zoom, S.back, #data, newest and newest.t or 0, newest and newest.c or 0, o2.price or 0, #orders, #marks, #(LearningDB.ledger or {}) }, "|")
			if S.sig == sig then return end
			S.sig = sig; draw:ClearAllChildren(); S.g = nil
			vline.Visible, hline.Visible, tagP.Visible = false, false, false

			local function rect(x, y, w, h, col, z) return frame(draw, x, y, w, h, col, z) end
			local function text(t, x, y, w, size, col, align) return UI.lbl(draw, t, u2(w, 12), u2(x, y), size, col, align) end
			local function seg(x1, y1, x2, y2, col, thk) UI.setLine(UI.linePool(draw, 1, 3)[1], x1, y1, x2, y2, col, thk) end
			local function button(t, x, y, w, on, cb)
				local b = UI.btn(draw, t, u2(w, 17), u2(x, y), on and PAL.gold or PAL.card, on and PAL.black or PAL.dim, function() cb(); dirty.memory = true; redraw() end)
				b.TextSize = 8; b.ZIndex = 8; b.BackgroundTransparency = on and 0 or 0.15
				return b
			end

			-- Chart canvas background
			rect(LX, TOP, PW, PH, th.bg, 0)

			-- Compact top toolbar inside chart (hidden in mini preview / hideHud mode)
			if not o2.compact and not o2.hideHud then
				for i, name in ipairs({ "AUTO", "1m", "5m", "30m" }) do
					button(name, LX + (i - 1) * 32, 2, 30, tf == name, function() cfg.chartTf = name; S.back = 0 end)
				end
				button(kind, LX + 132, 2, 56, false, function()
					local ord = Util.CHART_KIND_ORDER
					cfg.chartKind = ord[((table.find(ord, kind) or 1) % #ord) + 1]
				end)
				button("RSI", LX + 191, 2, 28, showRsi, function() cfg.chartRsi = not showRsi end)
				button("EMA", LX + 221, 2, 28, showEma, function() cfg.chartShowEma = not showEma end)
				button("SMA", LX + 251, 2, 28, showSma, function() cfg.chartShowSma = not showSma end)
				button("BB",  LX + 281, 2, 24, showBb,  function() cfg.chartShowBb  = not showBb end)
				button("VOL", LX + 307, 2, 28, showVol, function() cfg.chartShowVol = not showVol end)
				button("S/R", LX + 337, 2, 28, showSr,  function() cfg.chartShowSr  = not showSr end)
				button(th.label:sub(1, 5), LX + 368, 2, 38, false, function()
					local ord = Util.CHART_THEME_ORDER
					cfg.chartTheme = ord[((table.find(ord, themeKey) or 1) % #ord) + 1]
				end)
				button("−", LX + PW - 102, 2, 22, false, function() S.zoom = math.min(180, math.floor(S.zoom * 1.4)) end)
				button("+", LX + PW - 77,  2, 22, false, function() S.zoom = math.max(12, math.floor(S.zoom / 1.4)) end)
				button("⏮", LX + PW - 52,  2, 24, false, function() S.back = math.max(0, #data - math.floor(S.zoom / 2)) end)
				button("⏭", LX + PW - 25,  2, 24, false, function() S.back = 0 end)
			end
			if not o2.hideHud then
				for i, t in ipairs({ { "✛", "cross" }, { "─", "line" }, { "↔", "ruler" }, { "✕", "clear" } }) do
					button(t[1], 1, TOP + (i - 1) * 20, 19, S.tool == t[2], function()
						if t[2] == "clear" then
							S.tool, S.ruler = "cross", nil
							if cfg.chartLines then cfg.chartLines[st.key] = nil end
						else S.tool = t[2] end
					end)
				end
			end

			local info = Util.parseKey(st.key)
			local name = string.format("<b>%s</b> · %s · %s", info and info.Name or S.tag, used, kind)
			local legendL = text(name, LX, (o2.compact or o2.hideHud) and 3 or 19, PW + AXIS, 9, PAL.text); legendL.RichText = true
			if #data < 2 then
				text("Collecting price history. Leave the script running.", LX, TOP + PH / 2 - 6, PW, 10, th.axis, Enum.TextXAlignment.Center)
				return
			end

			local forceLine = sparse and (kind == "Candles" or kind == "Hollow" or kind == "Bar")
			local drawKind = forceLine and "Line" or kind
			local last = #data - S.back
			local shown = math.clamp(S.zoom, 20, math.floor(PW / 4))
			local first = math.max(1, last - shown + 1)

			local closes = {}
			for i = first, last do table.insert(closes, data[i].c) end
			table.sort(closes)
			local med = closes[math.ceil(#closes / 2)] -- prevent one outlier from flattening the scale
			local low, high = math.huge, 0
			for i = first, last do
				low = math.min(low, math.max(med * 0.5, data[i].l))
				high = math.max(high, math.min(med * 2, data[i].h))
			end

			local lines, held = {}, 0
			for _, lot in ipairs((LearningDB.costLots and LearningDB.costLots[st.key]) or {}) do held += lot.qty end
			local cost = Util.peekCost(st.key)
			if cost and info and held > 0 then
				table.insert(lines, { cost, PAL.cyan, "cost" })
				table.insert(lines, { Util.calcBreakeven(cost, held, info, ex), PAL.amber, "even" })
			end
			for _, of in ipairs(orders) do table.insert(lines, { of.Price, PAL.purple, "your " .. of.Side }) end
			if (o2.price or 0) > 0 then table.insert(lines, { o2.price, PAL.gold, "price" }) end
			for _, m in ipairs(marks) do table.insert(lines, { m, PAL.text, "line" }) end
			if showSr then
				table.insert(lines, { high, th.down, "res" })
				table.insert(lines, { low, th.up, "sup" })
			end

			local baselineVal = (cost and held > 0 and cost > 0) and cost or data[first].c
			if drawKind == "Baseline" then
				low = math.min(low, baselineVal)
				high = math.max(high, baselineVal)
			end

			local lo, hi = low, high
			for _, l in ipairs(lines) do
				if l[1] > low * 0.7 and l[1] < high * 1.3 then lo = math.min(lo, l[1]); hi = math.max(hi, l[1]) end
			end
			local pad_ = math.max((hi - lo) * 0.1, hi * 0.005); lo -= pad_; hi += pad_
			local rsiH = showRsi and math.floor(PH * 0.24) or 0
			local priceH = PH - rsiH - (showRsi and 2 or 0)
			local function Y(v) return TOP + (hi - math.clamp(v, lo, hi)) / math.max(1e-6, hi - lo) * priceH end
			local slot = PW / shown
			local start = LX + PW - (last - first + 1) * slot
			local body = math.clamp(math.floor(slot * 0.72), 2, 11)

			-- Precompute indicator arrays across visible window (seeded from earlier bars)
			local k1, k2 = 2 / (emaP1 + 1), 2 / (emaP2 + 1)
			local ema1Arr, ema2Arr, smaArr, bbUpArr, bbLoArr = {}, {}, {}, {}, {}
			local e1, e2 = data[1].c, data[1].c
			for i = 1, last do
				local cl = data[i].c
				e1 = (i == 1) and cl or (cl * k1 + e1 * (1 - k1))
				e2 = (i == 1) and cl or (cl * k2 + e2 * (1 - k2))
				ema1Arr[i] = e1; ema2Arr[i] = e2
				if i >= first then
					local sum, cnt = 0, 0
					for j = math.max(1, i - smaP + 1), i do sum += data[j].c; cnt += 1 end
					local m = sum / math.max(1, cnt)
					smaArr[i] = m
					if showBb then
						local sq = 0
						for j = math.max(1, i - smaP + 1), i do sq += (data[j].c - m) ^ 2 end
						local sd = math.sqrt(sq / math.max(1, cnt))
						bbUpArr[i] = m + 2 * sd; bbLoArr[i] = m - 2 * sd
					end
				end
			end

			local indParts = {}
			if showEma then table.insert(indParts, string.format('<font color="#%s">EMA%d %s</font>', th.ema1:ToHex(), emaP1, Util.fmtCompact(math.floor(ema1Arr[last] or 0)))) end
			if showSma then table.insert(indParts, string.format('<font color="#%s">SMA%d %s</font>', th.sma:ToHex(), smaP, Util.fmtCompact(math.floor(smaArr[last] or 0)))) end
			S.g = { first = first, last = last, start = start, slot = slot, lo = lo, hi = hi, priceH = priceH, key = st.key, legend = legendL, name = name, theme = th, indText = table.concat(indParts, " ") }

			-- Horizontal grid & right price axis
			for i = 0, 4 do
				local y = TOP + priceH * i / 4
				rect(LX, y, PW, 1, th.grid, 1)
				text(Util.fmtCompact(math.floor(hi - (hi - lo) * i / 4)), LX + PW + 4, y - 6, AXIS - 4, 8, th.axis)
			end
			rect(LX + PW, TOP, 1, PH, PAL.border, 2); rect(LX, TOP + PH, PW, 1, PAL.border, 2)

			local most = 1
			for i = first, last do most = math.max(most, data[i].n or 0) end
			local every = math.max(1, math.floor(64 / slot))

			-- Baseline horizontal line
			if drawKind == "Baseline" then
				local by = Y(baselineVal)
				for x = LX, LX + PW - 6, 8 do rect(x, by, 4, 1, th.axis, 2) end
			end

			local px, py, e1px, e1py, e2px, e2py, smpx, smpy, buPx, buPy, blPx, blPy = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil
			local baseY = Y(baselineVal)
			for i = first, last do
				local c = data[i]
				local x = math.floor(start + (i - first + 0.5) * slot)
				local isUp = c.c >= c.o
				local col = isUp and th.up or th.down
				if (i - first) % every == 0 and x > LX + 16 and x < LX + PW - 16 then
					rect(x, TOP, 1, PH, th.grid, 1)
					text(os.date("%H:%M", c.t), x - 20, TOP + PH + 2, 40, 8, th.axis, Enum.TextXAlignment.Center)
				end

				-- Volume / Listed count histogram along bottom of Pane 0
				if showVol and (c.n or 0) > 0 and drawKind ~= "Histogram" then
					local vh = math.max(1, math.floor(c.n / most * priceH * 0.18))
					rect(x - body // 2, TOP + priceH - vh, body, vh, col, 1).BackgroundTransparency = 0.65
				end

				-- Series rendering (all 6 TradingView types + Hollow candles)
				if c.gap and (drawKind == "Candles" or drawKind == "Hollow" or drawKind == "Bar") then
					rect(x - body // 2, Y(c.c), body, 1, th.axis, 2)
				elseif drawKind == "Candles" then
					rect(x, Y(c.h), 1, math.max(1, Y(c.l) - Y(c.h)), col, 2)
					rect(x - body // 2, Y(math.max(c.o, c.c)), body, math.max(2, math.abs(Y(c.o) - Y(c.c))), col, 2)
				elseif drawKind == "Hollow" then
					rect(x, Y(c.h), 1, math.max(1, Y(c.l) - Y(c.h)), col, 2)
					local bh = math.max(2, math.abs(Y(c.o) - Y(c.c)))
					local bf = rect(x - body // 2, Y(math.max(c.o, c.c)), body, bh, isUp and th.bg or col, 2)
					if isUp then UI.stroke(bf, col, 1) end
				elseif drawKind == "Bar" then
					rect(x, Y(c.h), 1, math.max(1, Y(c.l) - Y(c.h)), col, 2)
					local tickW = math.max(2, body // 2)
					rect(x - tickW, Y(c.o), tickW, 1, col, 2)
					rect(x, Y(c.c), tickW + 1, 1, col, 2)
				elseif drawKind == "Line" then
					local cy = Y(c.c)
					if px then seg(px, py, x, cy, th.line, 1.5) end
					px, py = x, cy
				elseif drawKind == "Area" then
					local cy = Y(c.c)
					local fh = math.max(1, (TOP + priceH) - cy)
					local slice = rect(x - slot / 2, cy, math.max(1, math.ceil(slot)), fh, th.areaTop, 1)
					local gr = Instance.new("UIGradient")
					gr.Rotation = 90
					gr.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.58), NumberSequenceKeypoint.new(1, 0.96) })
					gr.Parent = slice
					if px then seg(px, py, x, cy, th.line, 1.5) end
					px, py = x, cy
				elseif drawKind == "Baseline" then
					local cy = Y(c.c)
					local above = c.c >= baselineVal
					local bCol = above and th.up or th.down
					local topY = math.min(cy, baseY)
					local fh = math.max(1, math.abs(baseY - cy))
					local slice = rect(x - slot / 2, topY, math.max(1, math.ceil(slot)), fh, bCol, 1)
					slice.BackgroundTransparency = 0.78
					if px then seg(px, py, x, cy, bCol, 1.5) end
					px, py = x, cy
				elseif drawKind == "Histogram" then
					local cy = Y(c.c)
					local fh = math.max(2, (TOP + priceH) - cy)
					local barCol = (i > first and c.c >= data[i - 1].c) and th.up or th.down
					rect(x - body // 2, cy, body, fh, barCol, 2).BackgroundTransparency = 0.25
				end

				-- Overlays: Dual EMA, SMA, Bollinger Bands
				if showEma then
					local y1, y2 = Y(ema1Arr[i]), Y(ema2Arr[i])
					if e1px then seg(e1px, e1py, x, y1, th.ema1, 1) end
					if e2px then seg(e2px, e2py, x, y2, th.ema2, 1) end
					e1px, e1py, e2px, e2py = x, y1, x, y2
				end
				if showSma and smaArr[i] then
					local ys = Y(smaArr[i])
					if smpx then seg(smpx, smpy, x, ys, th.sma, 1) end
					smpx, smpy = x, ys
				end
				if showBb and bbUpArr[i] and bbLoArr[i] then
					local yu, yl = Y(bbUpArr[i]), Y(bbLoArr[i])
					if buPx then seg(buPx, buPy, x, yu, th.bb, 1); seg(blPx, blPy, x, yl, th.bb, 1) end
					buPx, buPy, blPx, blPy = x, yu, x, yl
				end
			end

			-- Pane 1: Stacked RSI Sub-pane
			if rsiH > 0 then
				local top = TOP + priceH + 2
				rect(LX, top, PW, 1, PAL.border, 2)
				rect(LX, top + rsiH * 0.3, PW, 1, th.rsiBand, 1).BackgroundTransparency = 0.5
				rect(LX, top + rsiH * 0.7, PW, 1, th.rsiBand, 1).BackgroundTransparency = 0.5
				text("70", LX + PW + 4, top + rsiH * 0.3 - 6, AXIS - 4, 7, th.axis)
				text("30", LX + PW + 4, top + rsiH * 0.7 - 6, AXIS - 4, 7, th.axis)
				local rx, ry, value = nil, nil, 50
				for i = math.max(first, rsiP + 1), last do
					local up, down = 0, 0
					for j = i - (rsiP - 1), i do
						local d = data[j].c - data[j - 1].c
						if d > 0 then up += d else down -= d end
					end
					value = (up + down) > 0 and 100 * up / (up + down) or 50
					local x, y = start + (i - first + 0.5) * slot, top + (100 - value) / 100 * rsiH
					if rx then seg(rx, ry, x, y, th.rsi, 1.2) end
					rx, ry = x, y
				end
				text(string.format("RSI %d  %.1f", rsiP, value), LX + 4, top + 2, 110, 8, th.rsi)
			end

			-- Horizontal price lines (cost, breakeven, orders, S/R, user lines)
			for _, l in ipairs(lines) do
				if l[1] >= lo and l[1] <= hi then
					for x = LX, LX + PW - 6, 10 do rect(x, Y(l[1]), 6, 1, l[2], 3) end
					text(l[3], LX + 4, Y(l[1]) - 11, 70, 8, l[2])
				end
			end

			-- Ruler measurement overlay
			local r = S.ruler
			if r and r.to and data[r.from.i] and data[r.to.i] then
				local x1, x2 = start + (r.from.i - first + 0.5) * slot, start + (r.to.i - first + 0.5) * slot
				seg(x1, Y(r.from.price), x2, Y(r.to.price), PAL.text, 1)
				text(string.format("%+.1f%% · %d bars", (r.to.price / math.max(1, r.from.price) - 1) * 100, math.abs(r.to.i - r.from.i)),
					math.clamp(x2 - 60, LX, LX + PW - 120), Y(r.to.price) - 14, 120, 9, PAL.text, Enum.TextXAlignment.Center)
			end

			-- Completed trade markers
			for _, sale in ipairs(LearningDB.ledger or {}) do
				if sale.key == st.key and sale.ts >= data[first].t and sale.ts <= data[last].t + 1800 then
					local i = first
					while i < last and data[i + 1].t <= sale.ts do i += 1 end
					text("◆", start + (i - first + 0.5) * slot - 6, Y(sale.sell or data[i].c) - 6, 12, 9, PAL.gold, Enum.TextXAlignment.Center)
				end
			end

			-- Highlighted live price line + right-axis pill
			local nowC = data[#data]
			if nowC.c >= lo and nowC.c <= hi then
				local col = nowC.c >= nowC.o and th.up or th.down
				for x = LX, LX + PW - 2, 5 do rect(x, Y(nowC.c), 2, 1, col, 3) end
				local t = text(Util.fmtCompact(math.floor(nowC.c)), LX + PW + 1, Y(nowC.c) - 6, AXIS - 2, 8, PAL.black, Enum.TextXAlignment.Center)
				t.BackgroundTransparency = 0; t.BackgroundColor3 = col; t.ZIndex = 4
			end
			legend(last)

			-- Bottom time scrollbar
			rect(LX, H - 9, PW, 5, PAL.card, 1)
			local tw = math.clamp((last - first + 1) / #data, 0.08, 1) * PW
			local tx = (first - 1) / math.max(1, #data - (last - first + 1)) * (PW - tw)
			rect(LX + math.clamp(tx, 0, PW - tw), H - 10, tw, 7, PAL.goldDim, 2)
		end
	end
	if o.zoom ~= S.czoom then S.zoom, S.czoom = o.zoom, o.zoom end
	if o.back ~= S.passed and o.back ~= S.returned then S.back = o.back end
	if S.tag ~= tag then S.tag, S.back, S.ruler = tag, 0, nil end
	S.o, S.passed = o, o.back
	S.render()
	S.returned = S.back
	return S.back
end

function Util.candleView(pg: Frame, switchTab: ((string) -> ())?): () -> ()
	local main = Instance.new("Frame"); main.Size = UDim2.fromScale(1, 1); main.BackgroundTransparency = 1; main.ClipsDescendants = true; main.Parent = pg
	local classic = Instance.new("Frame"); classic.Size = UDim2.fromScale(1, 1); classic.BackgroundTransparency = 1; classic.Parent = pg
	local upClassic = buildChartsView1(classic)
	local zoom, back = 60, 0
	local mainScale = Instance.new("UIScale"); mainScale.Parent = main
	local selTag, lastKey = nil, nil
	local showDrawer, hideHud = false, false
	local function redraw() Runtime.uiDirty.charts = true; triggerUiRefresh() end

	-- Fullscreen chart canvas fills 100% of the tab
	local holder = Instance.new("Frame"); holder.Size = UDim2.fromScale(1, 1); holder.BackgroundColor3 = PAL.black; holder.BorderSizePixel = 0; holder.ClipsDescendants = true; holder.Parent = main

	-- Floating top-right overlay controls INSIDE the chart
	local topOverlay = Instance.new("Frame"); topOverlay.AnchorPoint = Vector2.new(1, 0); topOverlay.Position = u2n(1, -56, 0, 2); topOverlay.Size = u2(246, 18)
	topOverlay.BackgroundTransparency = 1; topOverlay.ZIndex = 12; topOverlay.Parent = main
	local function ovBtn(parent, label, x, w, col, tcol, cb)
		local b = UI.btn(parent, label, u2(w, 16), u2(x, 1), col, tcol, function() cb(); redraw() end)
		b.TextSize = 8; b.ZIndex = 13; b.BackgroundTransparency = 0.12
		return b
	end
	local bStocks = ovBtn(topOverlay, "STOCKS", 0,   42, PAL.cardHi, PAL.gold,    function() showDrawer = not showDrawer end)
	local bHub    = ovBtn(topOverlay, "HUB",    44,  30, PAL.cardHi, PAL.cyan,    function() if switchTab then switchTab("🎨 CHART HUB") end end)
	local bCmp    = ovBtn(topOverlay, "CMP",    76,  30, PAL.cardHi, PAL.text,    function() Runtime.chartCompare = not Runtime.chartCompare end)
	local bPred   = ovBtn(topOverlay, "PRED",   108, 34, PAL.cardHi, PAL.text,    function() MemoryDB.config.chartViewMode = 2; dirty.memory = true end)
	local bAlgo   = ovBtn(topOverlay, "ALGO",   144, 34, PAL.cardHi, PAL.text,    function() MemoryDB.config.chartViewMode = 3; dirty.memory = true end)
	local bTrade  = ovBtn(topOverlay, "TRADE",  180, 36, PAL.gold,   PAL.black,   function() if selTag then Util.tradeSheet(selTag) end end)
	local bHud    = UI.btn(main, "HIDE", u2(28, 16), u2n(1, -54, 0, 3), PAL.cardHi, PAL.dim, function() hideHud = not hideHud; redraw() end)
	bHud.TextSize = 8; bHud.ZIndex = 14; bHud.BackgroundTransparency = 0.15

	-- Collapsible stock picker drawer floating inside the bottom edge of the chart
	local drawer = Instance.new("Frame"); drawer.AnchorPoint = Vector2.new(0, 1); drawer.Position = u2n(0, 4, 1, -18); drawer.Size = u2n(1, -8, 0, 74)
	drawer.BackgroundColor3 = PAL.obsidian; drawer.BackgroundTransparency = 0.08; drawer.BorderSizePixel = 0; drawer.Visible = false; drawer.ZIndex = 15; drawer.Parent = main
	UI.corner(drawer, 6); UI.stroke(drawer, PAL.goldDim, 1)
	local search = Instance.new("TextBox"); search.Size = u2(170, 18); search.Position = u2(6, 4); search.PlaceholderText = "Search stocks…"; search.Text = ""
	search.BackgroundColor3 = PAL.card; search.TextColor3 = PAL.text; search.Font = FNT; search.TextSize = 10; search.ClearTextOnFocus = false; search.ZIndex = 16; search.Parent = drawer
	UI.corner(search, 4); UI.stroke(search, PAL.border, 1)
	search:GetPropertyChangedSignal("Text"):Connect(redraw)
	local count = UI.lbl(drawer, "", u2n(1, -210, 0, 18), u2(182, 4), 9, PAL.dim, Enum.TextXAlignment.Right); count.ZIndex = 16
	local xDrawer = UI.btn(drawer, "✕", u2(18, 18), u2n(1, -24, 0, 4), PAL.card, PAL.dim, function() showDrawer = false; redraw() end); xDrawer.TextSize = 9; xDrawer.ZIndex = 16
	local strip = Instance.new("ScrollingFrame"); strip.Size = u2n(1, -12, 0, 46); strip.Position = u2(6, 25); strip.BackgroundTransparency = 1; strip.BorderSizePixel = 0
	strip.ScrollBarThickness = 3; strip.ScrollingDirection = Enum.ScrollingDirection.X; strip.ZIndex = 16; strip.Parent = drawer
	local chips = {}
	for i = 1, 80 do
		local ref = { row = nil :: any }
		local b = UI.btn(strip, "", u2(118, 40), u2((i - 1) * 124, 0), PAL.card, PAL.text, function()
			local r = ref.row
			if r then selTag, lastKey, back = r.tag, r.key, 0; MemoryDB.config.chartFocusKey = r.key; dirty.memory = true; showDrawer = false; redraw() end
		end)
		b.TextSize = 9; b.TextWrapped = true; b.ZIndex = 17
		chips[i] = { btn = b, ref = ref, edge = UI.stroke(b, PAL.border, 1) }
	end

	return function()
		local compare = Runtime.chartCompare == true
		main.Visible = not compare; classic.Visible = compare
		if compare then upClassic() return end
		local wide = pg.AbsoluteSize.X / math.max(0.01, Runtime.uiScale or 1)
		local z = math.max(1, math.min((MemoryDB.config.uiChart or 120) / 100, wide / 560))
		mainScale.Scale = z; main.Size = UDim2.fromScale(1 / z, 1 / z)
		topOverlay.Visible = not hideHud
		bHud.Text = hideHud and "UI" or "HIDE"
		bHud.TextColor3 = hideHud and PAL.gold or PAL.dim
		bStocks.BackgroundColor3 = showDrawer and PAL.gold or PAL.cardHi
		bStocks.TextColor3 = showDrawer and PAL.black or PAL.gold
		drawer.Visible = showDrawer and not hideHud

		local rows, q = {}, search.Text:lower()
		for _, r in ipairs(Runtime.allMarketRows or {}) do
			if r.name:lower():find(q, 1, true) then table.insert(rows, r) end
		end
		table.sort(rows, function(x, y) return x.name < y.name end)
		local focus = MemoryDB.config.chartFocusKey
		if focus ~= lastKey then
			for _, r in ipairs(Runtime.allMarketRows or {}) do
				if r.key == focus then selTag, lastKey, back = r.tag, focus, 0 break end
			end
		end
		if not selTag and rows[1] then selTag = rows[1].tag end
		if drawer.Visible then
			for i, chip in ipairs(chips) do
				local r = rows[i]
				chip.ref.row = r; chip.btn.Visible = r ~= nil
				if r then
					chip.btn.Text = string.format("%s\n%s · %d%%", r.name, Util.fmtCompact(r.market or 0), r.confidence or 0)
					local base, now = r.tag == selTag and PAL.goldDim or PAL.card, r.market or 0
					if chip.tag == r.tag and chip.px ~= now then
						chip.btn.BackgroundColor3 = now > chip.px and PAL.emerald or PAL.crimson; UI.tw(chip.btn, 0.8, { BackgroundColor3 = base })
					else chip.btn.BackgroundColor3 = base end
					chip.tag, chip.px, chip.edge.Color = r.tag, now, r.rarCol or PAL.border
					if chip.key ~= r.key then
						if chip.icon then chip.icon:Destroy() end
						chip.key, chip.icon = r.key, Util.icon(chip.btn, r.key, 3, 3, 18)
					end
				end
			end
			strip.CanvasSize = u2(math.min(#rows, #chips) * 124, 0)
			count.Text = #rows > #chips and ("80 of " .. #rows) or (#rows .. " stocks")
		end
		if selTag then
			local topPad = hideHud and 18 or 54
			if hideHud then
				back = Util.candleChart(holder, selTag, nil, nil, { autoSize = true, zoom = zoom, back = back, hideHud = true, topPad = topPad, scale = z })
			else
				back = Util.candleChart(holder, selTag, nil, nil, { autoSize = true, zoom = zoom, back = back, topPad = 36, scale = z })
			end
		end
	end
end

local function buildChartsTab(pg: Frame, switchTab: ((string) -> ())?)
	local v1 = Instance.new("Frame"); v1.Size = UDim2.fromScale(1, 1); v1.BackgroundTransparency = 1; v1.Parent = pg
	local v2 = Instance.new("Frame"); v2.Size = UDim2.fromScale(1, 1); v2.Position = u2(0, 26); v2.BackgroundTransparency = 1; v2.Visible = false; v2.Parent = pg
	local v3 = Instance.new("Frame"); v3.Size = UDim2.fromScale(1, 1); v3.Position = u2(0, 26); v3.BackgroundTransparency = 1; v3.Visible = false; v3.Parent = pg

	-- Compact mode bar shown ONLY on Predictions / Algo views (View 1 is 100% fullscreen chart!)
	local altBar = Instance.new("Frame"); altBar.Size = u2n(1, 0, 0, 24); altBar.BackgroundColor3 = PAL.obsidian; altBar.BorderSizePixel = 0; altBar.Visible = false; altBar.ZIndex = 10; altBar.Parent = pg
	local b1 = UI.btn(altBar, "◀ FULL CHART", u2(104, 20), u2(4, 2), PAL.gold, PAL.black, function() MemoryDB.config.chartViewMode = 1; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end); b1.TextSize = 9
	local b2 = UI.btn(altBar, "2: PREDICTIONS", u2(114, 20), u2(112, 2), PAL.card, PAL.text, function() MemoryDB.config.chartViewMode = 2; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end); b2.TextSize = 9
	local b3 = UI.btn(altBar, "3: ALGO & SUGGEST", u2(126, 20), u2(230, 2), PAL.card, PAL.text, function() MemoryDB.config.chartViewMode = 3; dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end); b3.TextSize = 9
	UI.btn(altBar, "🎨 CHART HUB", u2(90, 20), u2(360, 2), PAL.cardHi, PAL.cyan, function() if switchTab then switchTab("🎨 CHART HUB") end end).TextSize = 9

	-- Floating exit button when in COMPARE mode inside View 1
	local cmpExit = UI.btn(v1, "◀ CANDLES", u2(76, 18), u2n(1, -82, 0, 4), PAL.gold, PAL.black, function() Runtime.chartCompare = false; Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	cmpExit.TextSize = 8; cmpExit.ZIndex = 20; cmpExit.Visible = false

	local up1 = Util.candleView(v1, switchTab)
	local up2 = buildChartsView2(v2)
	local up3 = buildChartsView3(v3)

	return function()
		local vm = MemoryDB.config.chartViewMode or 1
		v1.Visible = (vm == 1); v2.Visible = (vm == 2); v3.Visible = (vm == 3)
		altBar.Visible = (vm ~= 1)
		cmpExit.Visible = (vm == 1 and Runtime.chartCompare == true)
		b2.BackgroundColor3 = (vm == 2) and PAL.gold or PAL.card; b2.TextColor3 = (vm == 2) and PAL.black or PAL.text
		b3.BackgroundColor3 = (vm == 3) and PAL.gold or PAL.card; b3.TextColor3 = (vm == 3) and PAL.black or PAL.text
		if vm == 1 then up1() elseif vm == 2 then up2() else up3() end
	end
end

-- ============================================================================
-- NEW TAB: 🎨 CHART HUB (Chart Selection — All 6 TradingView Types + Themes)
-- ============================================================================
local function buildChartSelectTab(pg: Frame, switchTab: ((string) -> ())?)
	local cfg = MemoryDB.config
	local function markDirty() dirty.memory = true; Runtime.uiDirty.charts = true; triggerUiRefresh() end

	-- Header (full width)
	UI.lbl(pg, "CHART SELECTION", u2(180, 22), u2(8, 4), 14, PAL.gold)
	local selSummary = UI.lbl(pg, "", u2n(1, -330, 0, 18), u2(192, 6), 9, PAL.dim, Enum.TextXAlignment.Right)
	UI.btn(pg, "OPEN CHART ▶", u2(124, 22), u2n(1, -132, 0, 4), PAL.gold, PAL.black, function()
		cfg.chartViewMode = 1; Runtime.chartCompare = false
		markDirty()
		if switchTab then switchTab("📉 CHARTS") end
	end)

	-- Row 1: All TradingView Chart Types (scale-width across full screen)
	UI.lbl(pg, "CHART TYPE", u2(120, 14), u2(8, 28), 9, PAL.cyan)
	local kindRow = Instance.new("Frame"); kindRow.Position = u2(8, 43); kindRow.Size = u2n(1, -16, 0, 36)
	kindRow.BackgroundTransparency = 1; kindRow.Parent = pg
	local kindBtns = {}
	local nKinds = #Util.CHART_KINDS
	for i, meta in ipairs(Util.CHART_KINDS) do
		local wScale = 1 / nKinds
		local b = UI.btn(kindRow, meta.label, UDim2.new(wScale, -4, 1, 0), UDim2.new((i - 1) * wScale, 2, 0, 0), PAL.card, PAL.text, function()
			cfg.chartKind = meta.id; markDirty()
		end)
		b.TextSize = 10
		local sub = UI.lbl(b, meta.desc, UDim2.new(1, -4, 0, 14), u2(2, 20), 7, PAL.dim, Enum.TextXAlignment.Center)
		sub.TextTruncate = Enum.TextTruncate.AtEnd
		b.TextYAlignment = Enum.TextYAlignment.Top
		UI.stroke(b, PAL.border, 1)
		kindBtns[meta.id] = { btn = b, sub = sub }
	end

	-- Row 2: Timeframe (left) & EMA.png Theme Presets (right)
	UI.lbl(pg, "TIMEFRAME", u2(90, 14), u2(8, 83), 9, PAL.cyan)
	local tfRow = Instance.new("Frame"); tfRow.Position = u2(8, 98); tfRow.Size = UDim2.new(0.36, -10, 0, 20)
	tfRow.BackgroundTransparency = 1; tfRow.Parent = pg
	local tfBtns = {}
	local tfs = { "AUTO", "1m", "5m", "30m" }
	for i, name in ipairs(tfs) do
		local ws = 1 / #tfs
		local b = UI.btn(tfRow, name, UDim2.new(ws, -4, 1, 0), UDim2.new((i - 1) * ws, 2, 0, 0), PAL.card, PAL.text, function()
			cfg.chartTf = name; markDirty()
		end)
		b.TextSize = 9; tfBtns[name] = b
	end

	local thLbl = UI.lbl(pg, "THEME (EMA.png)", u2(140, 14), UDim2.new(0.38, 0, 0, 83), 9, PAL.cyan)
	local thRow = Instance.new("Frame"); thRow.Position = UDim2.new(0.38, 0, 0, 98); thRow.Size = UDim2.new(0.62, -8, 0, 20)
	thRow.BackgroundTransparency = 1; thRow.Parent = pg
	local themeBtns = {}
	local nTh = #Util.CHART_THEME_ORDER
	for i, tk in ipairs(Util.CHART_THEME_ORDER) do
		local th = Util.CHART_THEMES[tk]
		local ws = 1 / nTh
		local b = UI.btn(thRow, th.label, UDim2.new(ws, -4, 1, 0), UDim2.new((i - 1) * ws, 2, 0, 0), th.bg, th.up, function()
			cfg.chartTheme = tk; markDirty()
		end)
		b.TextSize = 9
		themeBtns[tk] = { btn = b, edge = UI.stroke(b, PAL.border, 1) }
	end

	-- Row 3: Indicator & Sub-pane toggles (scale-width across full screen)
	UI.lbl(pg, "INDICATORS & SUB-PANES", u2(180, 14), u2(8, 122), 9, PAL.cyan)
	local indRow = Instance.new("Frame"); indRow.Position = u2(8, 137); indRow.Size = u2n(1, -16, 0, 22)
	indRow.BackgroundTransparency = 1; indRow.Parent = pg
	local indDefs = {
		{ id = "ema", label = "EMA (9/21)", get = function() return cfg.chartShowEma ~= false end, flip = function() cfg.chartShowEma = not (cfg.chartShowEma ~= false) end },
		{ id = "sma", label = "SMA (14)",   get = function() return cfg.chartShowSma == true end,  flip = function() cfg.chartShowSma = not (cfg.chartShowSma == true) end },
		{ id = "bb",  label = "BOLLINGER",  get = function() return cfg.chartShowBb == true end,   flip = function() cfg.chartShowBb = not (cfg.chartShowBb == true) end },
		{ id = "sr",  label = "S/R LINES",  get = function() return cfg.chartShowSr ~= false end,  flip = function() cfg.chartShowSr = not (cfg.chartShowSr ~= false) end },
		{ id = "vol", label = "VOLUME",     get = function() return cfg.chartShowVol ~= false end, flip = function() cfg.chartShowVol = not (cfg.chartShowVol ~= false) end },
		{ id = "rsi", label = "RSI PANE",   get = function() return cfg.chartRsi == true end,      flip = function() cfg.chartRsi = not (cfg.chartRsi == true) end },
		{ id = "cmp", label = "COMPARE %",  get = function() return Runtime.chartCompare == true end, flip = function() Runtime.chartCompare = not (Runtime.chartCompare == true) end },
	}
	local indBtns = {}
	for i, d in ipairs(indDefs) do
		local ws = 1 / #indDefs
		local b = UI.btn(indRow, d.label, UDim2.new(ws, -4, 1, 0), UDim2.new((i - 1) * ws, 2, 0, 0), PAL.card, PAL.text, function()
			d.flip(); markDirty()
		end)
		b.TextSize = 8; indBtns[d.id] = { btn = b, def = d }
	end

	-- Live Chart Preview Card fills ALL remaining height & width!
	local prevCard = Instance.new("Frame"); prevCard.Position = u2(8, 165); prevCard.Size = u2n(1, -16, 1, -242)
	prevCard.BackgroundColor3 = PAL.black; prevCard.BorderSizePixel = 0; prevCard.Parent = pg
	UI.corner(prevCard, 6); UI.stroke(prevCard, PAL.border, 1)
	local prevHolder = Instance.new("Frame"); prevHolder.Size = UDim2.new(1, -8, 1, -6); prevHolder.Position = u2(4, 3)
	prevHolder.BackgroundTransparency = 1; prevHolder.ClipsDescendants = true; prevHolder.Parent = prevCard
	local prevEmpty = UI.lbl(prevCard, "Waiting for market scan data to preview chart…", UDim2.new(1, -20, 0, 20), UDim2.new(0, 10, 0.5, -10), 10, PAL.dim, Enum.TextXAlignment.Center)

	-- Bottom Stock Picker pinned to bottom edge
	local search = Instance.new("TextBox"); search.AnchorPoint = Vector2.new(0, 1); search.Size = u2(210, 20); search.Position = u2n(0, 8, 1, -52)
	search.PlaceholderText = "Search stock to chart…"; search.Text = ""
	search.BackgroundColor3 = PAL.card; search.TextColor3 = PAL.text; search.Font = FNT; search.TextSize = 10
	search.ClearTextOnFocus = false; search.Parent = pg; UI.corner(search, 5); UI.stroke(search, PAL.border, 1)
	search:GetPropertyChangedSignal("Text"):Connect(function() Runtime.uiDirty.charts = true; triggerUiRefresh() end)
	local stockCount = UI.lbl(pg, "", u2n(1, -234, 0, 20), u2n(0, 224, 1, -72), 9, PAL.dim, Enum.TextXAlignment.Right)

	local strip = Instance.new("ScrollingFrame"); strip.AnchorPoint = Vector2.new(0, 1); strip.Size = u2n(1, -16, 0, 46); strip.Position = u2n(0, 8, 1, -4)
	strip.BackgroundTransparency = 1; strip.BorderSizePixel = 0; strip.ScrollBarThickness = 4
	strip.ScrollingDirection = Enum.ScrollingDirection.X; strip.Parent = pg
	local chips = {}
	for i = 1, 60 do
		local ref = { row = nil :: any }
		local b = UI.btn(strip, "", u2(124, 40), u2((i - 1) * 130, 0), PAL.card, PAL.text, function()
			local r = ref.row
			if r then cfg.chartFocusKey = r.key; markDirty() end
		end)
		b.TextSize = 9; b.TextWrapped = true
		chips[i] = { btn = b, ref = ref, edge = UI.stroke(b, PAL.border, 1) }
	end

	return function()
		local curKind = cfg.chartKind or "Candles"
		local curTf = cfg.chartTf or "AUTO"
		local curTheme = cfg.chartTheme or "CLASSIC"
		for id, entry in pairs(kindBtns) do
			local on = (id == curKind)
			entry.btn.BackgroundColor3 = on and PAL.gold or PAL.card
			entry.btn.TextColor3 = on and PAL.black or PAL.text
			entry.sub.TextColor3 = on and PAL.black or PAL.dim
		end
		for id, b in pairs(tfBtns) do
			local on = (id == curTf)
			b.BackgroundColor3 = on and PAL.gold or PAL.card
			b.TextColor3 = on and PAL.black or PAL.text
		end
		for tk, entry in pairs(themeBtns) do
			local on = (tk == curTheme)
			entry.edge.Color = on and PAL.gold or PAL.border
			entry.edge.Thickness = on and 2 or 1
		end
		for _, entry in pairs(indBtns) do
			local on = entry.def.get()
			entry.btn.BackgroundColor3 = on and PAL.emerald or PAL.card
			entry.btn.TextColor3 = on and PAL.black or PAL.dim
		end

		local rows, q = {}, search.Text:lower()
		for _, r in ipairs(Runtime.allMarketRows or {}) do
			if r.name:lower():find(q, 1, true) or r.key:lower():find(q, 1, true) then
				table.insert(rows, r)
			end
		end
		table.sort(rows, function(a, b) return a.name < b.name end)

		local selRow = nil
		if cfg.chartFocusKey then
			for _, r in ipairs(Runtime.allMarketRows or {}) do
				if r.key == cfg.chartFocusKey then selRow = r; break end
			end
		end
		if not selRow and rows[1] then selRow = rows[1] end

		for i, chip in ipairs(chips) do
			local r = rows[i]
			chip.ref.row = r; chip.btn.Visible = r ~= nil
			if r then
				local isSel = (selRow and r.key == selRow.key)
				chip.btn.Text = string.format("%s\n%s · %d%%", r.name, Util.fmtCompact(r.market or 0), r.confidence or 0)
				chip.btn.BackgroundColor3 = isSel and PAL.goldDim or PAL.card
				chip.edge.Color = isSel and PAL.gold or (r.rarCol or PAL.border)
			end
		end
		strip.CanvasSize = u2(math.min(#rows, #chips) * 130, 0)
		stockCount.Text = string.format("%d stocks · swipe →", #rows)

		if selRow then
			selSummary.Text = string.format("%s · %s · %s · %s", selRow.name, curKind, curTf, curTheme)
			prevEmpty.Visible = false
			Util.candleChart(prevHolder, selRow.tag, nil, nil, { autoSize = true, zoom = 50, back = 0, compact = true })
		else
			selSummary.Text = string.format("%s · %s · %s", curKind, curTf, curTheme)
			prevEmpty.Visible = true
		end
	end
end

-- ============================================================================
-- TAB 4: 📈 ACTIVITY | TAB 5: 🔍 MARKET | TAB 6: ⚡ TRADES | TAB 7: 🎒 SELL BAG
-- ============================================================================
local function buildActivityTab(pg: Frame, switchTab: (string) -> ())
	local moverCards = {}
	for i, mMeta in ipairs({
		{ title = "🔥 TOP VOLUME / HR", x = 6, col = PAL.gold },
		{ title = "📈 BIGGEST PUMP",    x = 198, col = PAL.emerald },
		{ title = "📉 BIGGEST DUMP",    x = 390, col = PAL.amber },
	}) do
		local b = UI.btn(pg, "", u2(186, 52), u2(mMeta.x, 6), PAL.card, PAL.text, nil); UI.stroke(b, PAL.border, 1)
		local ref = { row = nil :: any }
		b.MouseButton1Click:Connect(function() if ref.row then Runtime.inspectedTag = ref.row.tag; Runtime.dashGraph3Mode = "ITEM"; switchTab("📊 DASHBOARD") end end)
		moverCards[i] = { ref = ref, tL = UI.lbl(b, mMeta.title, u2(176, 14), u2(6, 3), 8, mMeta.col), vL = UI.lbl(b, "--", u2(176, 16), u2(6, 18), 10, PAL.text), sL = UI.lbl(b, "--", u2(176, 14), u2(6, 35), 8, PAL.dim) }
	end

	local filtBtn = UI.btn(pg, "FILTER: ALL", u2(118, 22), u2(6, 64), PAL.card, PAL.gold, function()
		local ord = { "ALL", "BUYS", "DUMPS", "SURGE", "WHALES" }
		MemoryDB.config.activityFilter = ord[((table.find(ord, MemoryDB.config.activityFilter) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.activity = true; triggerUiRefresh()
	end)
	local searchBox = Instance.new("TextBox"); searchBox.Size = u2(150, 22); searchBox.Position = u2(130, 64); searchBox.PlaceholderText = "Filter player tape item..."
	searchBox.Text = ""; searchBox.BackgroundColor3 = PAL.card; searchBox.TextColor3 = PAL.text; searchBox.Font = FNT; searchBox.TextSize = 10; searchBox.ClearTextOnFocus = false; searchBox.Parent = pg
	UI.corner(searchBox, 5); UI.stroke(searchBox, PAL.border, 1); searchBox:GetPropertyChangedSignal("Text"):Connect(function() Runtime.uiDirty.activity = true; triggerUiRefresh() end)
	local flowMetaL = UI.lbl(pg, "", u2(290, 22), u2(286, 64), 9, PAL.dim, Enum.TextXAlignment.Right)

	local scroll = Instance.new("ScrollingFrame"); scroll.Size = u2n(1, -12, 1, -98); scroll.Position = u2(6, 92); scroll.BackgroundTransparency = 1
	scroll.ScrollBarThickness = 5; scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y; scroll.CanvasSize = u2n(); scroll.Parent = pg; Instance.new("UIListLayout", scroll).Padding = UDim.new(0, 3)

	local tapePool = {}
	for i = 1, 35 do
		local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 26); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Visible = false; row.Parent = scroll; UI.corner(row, 4)
		local badge = UI.lbl(row, "", u2(68, 18), u2(4, 4), 8, PAL.black, Enum.TextXAlignment.Center); badge.BackgroundTransparency = 0; UI.corner(badge, 3)
		local ref = { key = nil :: string?, g = 0, l = 0 }
		UI.btn(row, "📈", u2(24, 20), u2n(1, -28, 0, 3), PAL.obsidian, PAL.gold, function()
			if ref.key then MemoryDB.config.chartFocusKey = ref.key; MemoryDB.config.chartScope = "STOCK"; MemoryDB.config.chartViewMode = 1; switchTab("📉 CHARTS") end
		end)
		tapePool[i] = { frame = row, badge = badge, txt = UI.lbl(row, "", u2n(1, -110, 1, 0), u2(78, 0), 9, PAL.text), ref = ref }
	end

	return function()
		local actSum = Runtime.activitySummary or {}
		moverCards[1].ref.row = actSum.topVol
		if actSum.topVol then moverCards[1].vL.Text = actSum.topVol.name:sub(1, 20); moverCards[1].vL.TextColor3 = actSum.topVol.rarCol; moverCards[1].sL.Text = string.format("%s/hr | %.0f/h", Util.fmtCompact(actSum.topVol.gemVolPerHr), actSum.topVol.unitsBoughtPerHr or 0)
		else moverCards[1].vL.Text = "Scanning..."; moverCards[1].sL.Text = "--" end
		moverCards[2].ref.row = actSum.topPump
		if actSum.topPump then moverCards[2].vL.Text = actSum.topPump.name:sub(1, 20); moverCards[2].vL.TextColor3 = actSum.topPump.rarCol; moverCards[2].sL.Text = string.format("+%.1f%%/m | Ask:%s", actSum.topPump.ind.slopePctMin, Util.fmtCompact(actSum.topPump.ask))
		else moverCards[2].vL.Text = "No pump yet"; moverCards[2].sL.Text = "--" end
		moverCards[3].ref.row = actSum.topDump
		if actSum.topDump then moverCards[3].vL.Text = actSum.topDump.name:sub(1, 20); moverCards[3].vL.TextColor3 = actSum.topDump.rarCol; moverCards[3].sL.Text = string.format("%.1f%%/m | Ask:%s", actSum.topDump.ind.slopePctMin, Util.fmtCompact(actSum.topDump.ask))
		else moverCards[3].vL.Text = "No dump yet"; moverCards[3].sL.Text = "--" end

		local fMode = MemoryDB.config.activityFilter or "ALL"; filtBtn.Text = "FILTER: " .. fMode
		flowMetaL.Text = string.format("Pace: %.1f/m | EstVol: %s/h | Buy: %d%%", actSum.tradesPerMin or 0, Util.fmtCompact(actSum.gemVolPerHr or 0), Runtime.marketPulse.globalBuyPressure or 50)

		local q, items = searchBox.Text:lower(), {}
		for _, tr in ipairs(MarketDB.globalTradeTape) do
			local okF = (fMode == "ALL") or (fMode == "BUYS" and (tr.side == "BUYER_HIT_ASK" or tr.side == "PRICE_BREAKOUT")) or (fMode == "DUMPS" and tr.side == "SELLER_TO_BID") or (fMode == "SURGE" and tr.side == "SUPPLY_SURGE") or (fMode == "WHALES" and (tr.gems or 0) >= 100000)
			if okF and (q == "" or (tr.name or tr.key):lower():find(q, 1, true)) then items[#items + 1] = tr; if #items >= 35 then break end end
		end

		for i = 1, 35 do
			local slot, tr = tapePool[i], items[i]
			if tr then
				slot.frame.Visible = true; slot.ref.key = tr.key; slot.ref.g = tr.g or 0; slot.ref.l = tr.l or 0
				local bTxt, bCol = "TRADED", PAL.dim
				if tr.side == "BUYER_HIT_ASK" then bTxt = "BOUGHT"; bCol = PAL.emerald elseif tr.side == "PRICE_BREAKOUT" then bTxt = "BREAKOUT"; bCol = PAL.gold
				elseif tr.side == "SELLER_TO_BID" then bTxt = "DUMPED"; bCol = PAL.amber elseif tr.side == "SUPPLY_SURGE" then bTxt = "SURGE"; bCol = PAL.purple end
				slot.badge.Text = bTxt; slot.badge.BackgroundColor3 = bCol; slot.badge.TextColor3 = PAL.black
				slot.txt.Text = string.format("[%s] %dx %s (%s) @ %s | Total: %s", os.date("%H:%M:%S", tr.ts or os.time()), tr.units or 1, (tr.name or tr.key):sub(1, 18), tr.rarity or "?", Util.fmtCompact(tr.price), Util.fmtCompact(tr.gems or tr.price))
				slot.txt.TextColor3 = Algo.RARITY_COLORS[tr.rarity or "COMMON"] or PAL.text
			else slot.frame.Visible = false; slot.ref.key = nil end
		end
	end
end

local function buildMarketTab(pg: Frame, switchTab: (string) -> ())
	local rarBtn = UI.btn(pg, "RAR: ALL", u2(106, 22), u2(6, 6), PAL.card, PAL.gold, function()
		local ord = { "ALL" }; for _, r in ipairs(Algo.RARITY_LIST) do ord[#ord + 1] = r end
		MemoryDB.config.marketRarityFilter = ord[((table.find(ord, MemoryDB.config.marketRarityFilter) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.market = true; triggerUiRefresh()
	end)
	local catBtn = UI.btn(pg, "TYPE: ALL", u2(94, 22), u2(116, 6), PAL.card, PAL.text, function()
		local ord = { "ALL" }; for _, c in ipairs(Algo.CATEGORY_LIST) do ord[#ord + 1] = c end
		MemoryDB.config.marketCategoryFilter = ord[((table.find(ord, MemoryDB.config.marketCategoryFilter) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.market = true; triggerUiRefresh()
	end)
	local sortBtn = UI.btn(pg, "SORT: PROFIT", u2(96, 22), u2(214, 6), PAL.card, PAL.emerald, function()
		local ord = { "PROFIT", "DEMAND", "SPEED", "CONF", "ROI", "PRICE" }
		MemoryDB.config.marketSortMode = ord[((table.find(ord, MemoryDB.config.marketSortMode) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.market = true; triggerUiRefresh()
	end)
	local searchBox = Instance.new("TextBox"); searchBox.Size = u2(170, 22); searchBox.Position = u2(314, 6); searchBox.PlaceholderText = "Search gear / pet / charm..."
	searchBox.Text = ""; searchBox.BackgroundColor3 = PAL.card; searchBox.TextColor3 = PAL.text; searchBox.Font = FNT; searchBox.TextSize = 10; searchBox.ClearTextOnFocus = false; searchBox.Parent = pg
	UI.corner(searchBox, 5); UI.stroke(searchBox, PAL.border, 1); searchBox:GetPropertyChangedSignal("Text"):Connect(function() Runtime.uiDirty.market = true; triggerUiRefresh() end)
	local countLbl = UI.lbl(pg, "", u2(90, 22), u2(490, 6), 9, PAL.dim, Enum.TextXAlignment.Right)

	local scroll = Instance.new("ScrollingFrame"); scroll.Size = u2n(1, -12, 1, -38); scroll.Position = u2(6, 32); scroll.BackgroundTransparency = 1
	scroll.ScrollBarThickness = 5; scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y; scroll.CanvasSize = u2n(); scroll.Parent = pg; Instance.new("UIListLayout", scroll).Padding = UDim.new(0, 4)

	local mktRowPool = {}
	for i = 1, 40 do
		local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 34); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Visible = false; row.Parent = scroll; UI.corner(row, 4); UI.stroke(row, PAL.border, 1)
		local rb = UI.lbl(row, "", u2(40, 14), u2(4, 3), 8, PAL.text, Enum.TextXAlignment.Center); rb.BackgroundTransparency = 0; rb.BackgroundColor3 = PAL.black; UI.corner(rb, 3)
		local cb = UI.lbl(row, "", u2(40, 13), u2(4, 18), 7, PAL.dim, Enum.TextXAlignment.Center); cb.BackgroundTransparency = 0; cb.BackgroundColor3 = PAL.obsidian; UI.corner(cb, 3)
		local slotRef = { row = nil :: any, pol = nil :: any }
		local wBtn = UI.btn(row, "🔔", u2(24, 22), u2n(1, -104, 0, 6), PAL.obsidian, PAL.dim, function()
			local r = slotRef.row; if not r then return end
			MemoryDB.config.watchAlerts[r.key] = (MemoryDB.config.watchAlerts[r.key] ~= true) or nil; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.market = true; triggerUiRefresh()
		end)
		UI.btn(row, "📈", u2(24, 22), u2n(1, -76, 0, 6), PAL.obsidian, PAL.gold, function()
			local r = slotRef.row; if not r then return end
			MemoryDB.config.chartFocusKey = r.key; MemoryDB.config.chartScope = "STOCK"; MemoryDB.config.chartViewMode = 1; switchTab("📉 CHARTS")
		end)
		UI.btn(row, "BUY", u2(44, 22), u2n(1, -48, 0, 6), PAL.gold, PAL.black, function()
			local r, pObj = slotRef.row, slotRef.pol; if not r then return end
			task.spawn(function()
				local info = Util.parseKey(r.key)
					local ok, why = Util.placeOrder("buy", { key = r.key, info = info, g = r.g, l = r.l }, r.buyPrice, r.qty or 1)
					Runtime.statusMessage = ok and (why == "paper" and "Paper buy saved" or "Buy placed: " .. r.name) or ("Buy failed: " .. tostring(why)); triggerUiRefresh()
			end)
		end)
		mktRowPool[i] = { frame = row, rb = rb, cb = cb, wBtn = wBtn, ref = slotRef, nL = UI.lbl(row, "", u2(138, 15), u2(48, 2), 10, PAL.text), tL = UI.lbl(row, "", u2(138, 13), u2(48, 18), 8, PAL.dim), mL = UI.lbl(row, "", u2n(1, -296, 1, 0), u2(188, 0), 9, PAL.text) }
	end

	return function(pol: any)
		local rFilt, cFilt, sMode = MemoryDB.config.marketRarityFilter or "ALL", MemoryDB.config.marketCategoryFilter or "ALL", MemoryDB.config.marketSortMode or "PROFIT"
		rarBtn.Text = "RAR: " .. rFilt; rarBtn.TextColor3 = Algo.RARITY_COLORS[rFilt] or PAL.gold
		catBtn.Text = "TYPE: " .. cFilt; catBtn.TextColor3 = Algo.CATEGORY_COLORS[cFilt] or PAL.text; sortBtn.Text = "SORT: " .. sMode
		local q, filtered = searchBox.Text:lower(), {}
		for _, r in ipairs(Runtime.allMarketRows) do
			if (rFilt == "ALL" or r.rarity == rFilt) and (cFilt == "ALL" or r.category == cFilt) and (q == "" or r.name:lower():find(q, 1, true) or r.key:lower():find(q, 1, true)) then filtered[#filtered + 1] = r end
		end
		table.sort(filtered, function(a, b)
			if sMode == "DEMAND" then return (a.demandScore or 0) > (b.demandScore or 0) elseif sMode == "SPEED" then return (a.churnPerHr or 0) > (b.churnPerHr or 0)
			elseif sMode == "CONF" then return (a.confidence or 0) > (b.confidence or 0) elseif sMode == "ROI" then return (a.roiPct or -999) > (b.roiPct or -999)
			elseif sMode == "PRICE" then return (a.fairRef or 0) > (b.fairRef or 0) else return (a.scorePerHr or 0) > (b.scorePerHr or 0) end
		end)
		countLbl.Text = string.format("%d/%d", #filtered, #Runtime.allMarketRows)
		for i = 1, 40 do
			local slot, r = mktRowPool[i], filtered[i]
			if r then
				slot.frame.Visible = true; slot.ref.row = r; slot.ref.pol = pol
				slot.rb.Text = r.rarity:sub(1, 5); slot.rb.TextColor3 = r.rarCol; slot.cb.Text = r.category; slot.cb.TextColor3 = r.catCol
				slot.nL.Text = string.format("%s (%d:%d) x%d", r.name:sub(1, 15), r.g, r.l, r.qty); slot.nL.TextColor3 = r.rarCol
				local insSc = (r.insurance and r.insurance.score) or 0
				slot.tL.Text = string.format("%s | C:%d I:%d", r.thought, r.confidence or 0, insSc); slot.tL.TextColor3 = r.thoughtCol
				slot.mL.Text = string.format("Ask:%s Mkt:%s | Net:%s(%.1f%%) | Sup:%d", Util.fmtCompact(r.ask), Util.fmtCompact(r.fairRef), Util.fmtCompact(r.netProfit), r.roiPct, r.listed)
				slot.mL.TextColor3 = (r.netProfit > 0) and PAL.text or PAL.dim
				local watched = (MemoryDB.config.watchAlerts[r.key] == true)
				slot.wBtn.BackgroundColor3 = watched and PAL.gold or PAL.obsidian; slot.wBtn.TextColor3 = watched and PAL.black or PAL.dim
			else slot.frame.Visible = false; slot.ref.row = nil end
		end
	end
end

local function buildTradesTab(pg: Frame)
	UI.btn(pg, "COLLECT READY", u2(114, 24), u2(6, 6), PAL.emerald, PAL.black, function()
		task.spawn(function() pcall(function() Rem.Refresh:InvokeServer() end); collectAndProcessOffers(); Runtime.uiDirty.trades = true; triggerUiRefresh() end)
	end)
	UI.btn(pg, "CANCEL UNFILLED BUYS", u2(150, 24), u2(126, 6), PAL.crimson, PAL.text, function()
		task.spawn(function()
			local ex = Util.getEx(nil); if not ex or type(ex.Offers) ~= "table" then return end
			for _, off in ipairs(ex.Offers) do
				if off.Side == "buy" and (off.Status == "open" or off.Status == "pending") and (off.Filled or 0) == 0 then
					pcall(function() Rem.Cancel:InvokeServer(off.OfferId) end); playSfx("CANCEL"); task.wait(0.20)
				end
			end
			Runtime.uiDirty.trades = true; triggerUiRefresh()
		end)
	end)
	local appLbl = UI.lbl(pg, "", u2(290, 24), u2(282, 6), 9, PAL.gold, Enum.TextXAlignment.Right)
	local scroll = Instance.new("ScrollingFrame"); scroll.Size = u2n(1, -12, 1, -38); scroll.Position = u2(6, 34); scroll.BackgroundTransparency = 1; scroll.ScrollBarThickness = 5
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y; scroll.CanvasSize = u2n(); scroll.Parent = pg; Instance.new("UIListLayout", scroll).Padding = UDim.new(0, 5)

	return function(ex: any)
		local appCnt, waitCnt = 0, 0
		for _ in pairs(MemoryDB.pendingApprovals) do appCnt += 1 end; for _ in pairs(MemoryDB.waitingToSell) do waitCnt += 1 end
		appLbl.Text = string.format("Perm:%d | SellWait:%d", appCnt, waitCnt)

		for _, ch in ipairs(scroll:GetChildren()) do if ch:IsA("Frame") then ch:Destroy() end end
		for aid, app in pairs(MemoryDB.pendingApprovals) do
			local card = Instance.new("Frame"); card.Size = u2n(1, -6, 0, 46); card.BackgroundColor3 = Color3.fromRGB(38, 30, 22); card.BorderSizePixel = 0; card.Parent = scroll
			UI.corner(card, 5); UI.stroke(card, Algo.RARITY_COLORS[app.rarity] or PAL.gold, 1.5)
			UI.lbl(card, string.format("[ASK %s] %s x%d -> %s", app.rarity, app.name, app.qty, Util.fmtGems(app.sellPrice)), u2n(1, -220, 1, 0), u2(8, 0), 10, Algo.RARITY_COLORS[app.rarity] or PAL.gold)
			UI.btn(card, "SELL", u2(58, 26), u2n(1, -206, 0, 10), PAL.emerald, PAL.black, function() task.spawn(function() local info = Util.parseKey(app.itemKey); app.posData.confirmedOnce = true; MemoryDB.pendingApprovals[aid] = nil; if info then placeSellOrderDirect(app.itemKey, info, app.qty, app.sellPrice, app.posData, app.copyId) end; dirty.memory = true; Runtime.uiDirty.trades = true; triggerUiRefresh() end) end)
			UI.btn(card, "QUICK -5%", u2(68, 26), u2n(1, -142, 0, 10), PAL.gold, PAL.black, function() task.spawn(function() local info = Util.parseKey(app.itemKey); app.posData.confirmedOnce = true; MemoryDB.pendingApprovals[aid] = nil; if info then placeSellOrderDirect(app.itemKey, info, app.qty, math.max(1, math.floor(app.sellPrice * 0.95)), app.posData, app.copyId) end; dirty.memory = true; Runtime.uiDirty.trades = true; triggerUiRefresh() end) end)
			UI.btn(card, "KEEP", u2(58, 26), u2n(1, -68, 0, 10), PAL.crimson, PAL.text, function() MemoryDB.pendingApprovals[aid] = nil; dirty.memory = true; Runtime.uiDirty.trades = true; triggerUiRefresh() end)
		end

		for wid, w in pairs(MemoryDB.waitingToSell) do
			local card = Instance.new("Frame"); card.Size = u2n(1, -6, 0, 36); card.BackgroundColor3 = PAL.obsidian; card.BorderSizePixel = 0; card.Parent = scroll; UI.corner(card, 5); UI.stroke(card, PAL.amber, 1)
			UI.lbl(card, string.format("[WAIT PROFITABLE ASK/BID] %s x%d (Bought @ %s)", w.itemKey, w.qty, Util.fmtGems(w.posData.buyPrice or 0)), u2n(1, -140, 1, 0), u2(8, 0), 10, PAL.amber)
			UI.btn(card, "FORCE LIST", u2(80, 24), u2n(1, -126, 0, 6), PAL.gold, PAL.black, function() task.spawn(function() local info = Util.parseKey(w.itemKey); MemoryDB.waitingToSell[wid] = nil; if info then placeSellOrderDirect(w.itemKey, info, w.qty, w.posData.targetSell or 1, w.posData, w.copyId) end; dirty.memory = true; Runtime.uiDirty.trades = true; triggerUiRefresh() end) end)
			UI.btn(card, "X", u2(32, 24), u2n(1, -40, 0, 6), PAL.crimson, PAL.text, function() MemoryDB.waitingToSell[wid] = nil; dirty.memory = true; Runtime.uiDirty.trades = true; triggerUiRefresh() end)
		end

		local offers = (ex and type(ex.Offers) == "table") and ex.Offers or {}
		for _, off in ipairs(offers) do
			local info = Util.parseKey(off.ItemKey); local rName, rCol = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta)
			local card = Instance.new("Frame"); card.Size = u2n(1, -6, 0, 46); card.BackgroundColor3 = PAL.card; card.BorderSizePixel = 0; card.Parent = scroll; UI.corner(card, 5); UI.stroke(card, PAL.border, 1)
			local pos = MemoryDB.activePositions[off.OfferId]; local inTrade = math.max(0, (Util.nowMs() - ((pos and pos.createdAtMs) or off.CreatedAtMs or Util.nowMs())) / 1000)
			local pTag = (pos and pos.isProbe) and "[PROBE] " or ""

			UI.lbl(card, string.format("%s[%s|%s|%s] %s x%d @ %s (%d/%d) | In:%s", pTag, off.Side == "sell" and "SELL" or "BUY", off.Status:upper(), rName:sub(1, 4), (info and info.Name or off.ItemKey):sub(1, 14), off.Qty, Util.fmtGems(off.Price), off.Filled or 0, off.Qty or 1, Util.fmtDur(inTrade)), u2n(1, -220, 1, 0), u2(8, 0), 10, rCol)

			if (off.ItemsBox or 0) > 0 or (off.GemsBox or 0) > 0 then
				UI.btn(card, "COLLECT", u2(70, 26), u2n(1, -210, 0, 10), PAL.emerald, PAL.black, function() task.spawn(function() collectAndProcessOffers(); triggerUiRefresh() end) end)
			elseif off.Side == "sell" and (off.Status == "open" or off.Status == "pending") and pos and pos.buyPrice ~= nil then
				UI.btn(card, "QUICK", u2(56, 26), u2n(1, -196, 0, 10), PAL.gold, PAL.black, function()
					task.spawn(function()
						local st = MarketDB.stats[Util.glTag(off.ItemKey, pos.g or 0, pos.l or 0)]
						local ref = (st and (tonumber(st.market) or 0) > 0 and tonumber(st.market)) or off.Price
						local okC, sC = pcall(function() return Rem.Cancel:InvokeServer(off.OfferId) end)
						if okC and sC then playSfx("CANCEL"); pos.targetSell = math.floor(ref * 0.94); pos.repriceStage = 1; pos.manualReprice = true; pos.confirmedOnce = true; dirty.memory = true; task.wait(0.35); collectAndProcessOffers() end
						Runtime.uiDirty.trades = true; triggerUiRefresh()
					end)
				end)
				UI.btn(card, "BREAK-0", u2(62, 26), u2n(1, -134, 0, 10), PAL.amber, PAL.black, function()
					task.spawn(function()
						local be = Util.calcBreakeven(pos.buyPrice, math.max(1, off.Qty or 1), info, ex)
						local okC, sC = pcall(function() return Rem.Cancel:InvokeServer(off.OfferId) end)
						if okC and sC then playSfx("CANCEL"); pos.targetSell = be; pos.repriceStage = 2; pos.manualReprice = true; pos.confirmedOnce = true; dirty.memory = true; task.wait(0.35); collectAndProcessOffers() end
						Runtime.uiDirty.trades = true; triggerUiRefresh()
					end)
				end)
			end
			if off.Status == "open" or off.Status == "pending" then
				UI.btn(card, "CANCEL", u2(60, 26), u2n(1, -66, 0, 10), PAL.crimson, PAL.text, function()
					task.spawn(function() local okC, sC = pcall(function() return Rem.Cancel:InvokeServer(off.OfferId) end); if okC and sC then playSfx("CANCEL") end; Runtime.uiDirty.trades = true; triggerUiRefresh() end)
				end)
			end
		end
	end
end

local function buildBagTab(pg: Frame)
	local autoBtn = UI.btn(pg, "", u2(174, 24), u2(6, 6), PAL.card, PAL.text, function() MemoryDB.config.autoSellStartup = not MemoryDB.config.autoSellStartup; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh() end)
	local allStocksBtn = UI.btn(pg, "", u2(190, 24), u2(186, 6), PAL.card, PAL.text, function() MemoryDB.config.includeAllBagStocks = not MemoryDB.config.includeAllBagStocks; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh() end)
	local dupBtn = UI.btn(pg, "", u2(192, 24), u2(382, 6), PAL.card, PAL.text, function()
		local ord = { 0, 1, 2 }; MemoryDB.config.minDupKeep = ord[((table.find(ord, MemoryDB.config.minDupKeep or 0) or 1) % #ord) + 1]
		MemoryDB.config.keepOnePerPetGear = (MemoryDB.config.minDupKeep >= 1)
		dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
	end)
	local priceBtn = UI.btn(pg, "", u2(114, 24), u2(6, 34), PAL.gold, PAL.black, function()
		local ord = { "AUTO", "QUICK", "MAX" }; MemoryDB.config.invSellPricing = ord[((table.find(ord, MemoryDB.config.invSellPricing) or 1) % #ord) + 1]; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
	end)
	UI.btn(pg, "SELL QUEUE NOW", u2(120, 24), u2(126, 34), PAL.emerald, PAL.black, function() task.spawn(function() executeSelectedInventorySells(true); triggerUiRefresh() end) end)
	UI.btn(pg, "HOT ONLY", u2(80, 24), u2(252, 34), PAL.gold, PAL.black, function()
		table.clear(MemoryDB.config.selectedInvSell); for _, e in ipairs(getOwnedSellables()) do if e.hot then MemoryDB.config.selectedInvSell[e.selectId] = true end end; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
	end)
	UI.btn(pg, "CHECK ALL", u2(80, 24), u2(338, 34), PAL.card, PAL.text, function()
		for _, e in ipairs(getOwnedSellables()) do MemoryDB.config.selectedInvSell[e.selectId] = true end; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
	end)
	UI.btn(pg, "CLEAR", u2(64, 24), u2(424, 34), PAL.card, PAL.crimson, function()
		table.clear(MemoryDB.config.selectedInvSell); dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
	end)

	local scroll = Instance.new("ScrollingFrame"); scroll.Size = u2n(1, -12, 1, -70); scroll.Position = u2(6, 64); scroll.BackgroundTransparency = 1; scroll.ScrollBarThickness = 5
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y; scroll.CanvasSize = u2n(); scroll.Parent = pg; Instance.new("UIListLayout", scroll).Padding = UDim.new(0, 4)

	return function(ex: any)
		local on, incAll, dKeep = MemoryDB.config.autoSellStartup == true, MemoryDB.config.includeAllBagStocks == true, tonumber(MemoryDB.config.minDupKeep) or 0
		autoBtn.Text = (on and "[✓] " or "[✗] ") .. "AUTO-SELL ON LAUNCH"; autoBtn.BackgroundColor3 = on and Color3.fromRGB(34, 86, 58) or PAL.card
		allStocksBtn.Text = (incAll and "[✓] " or "[✗] ") .. "INCLUDE ALL STOCKS"; allStocksBtn.BackgroundColor3 = incAll and Color3.fromRGB(34, 86, 58) or PAL.card
		dupBtn.Text = (dKeep > 0) and string.format("SELL ONLY DUPS > %d", dKeep) or "SELL ALL COPIES (KEEP 0)"; dupBtn.BackgroundColor3 = (dKeep > 0) and Color3.fromRGB(72, 60, 26) or PAL.card
		priceBtn.Text = "PRICE: " .. (MemoryDB.config.invSellPricing or "AUTO")

		for _, ch in ipairs(scroll:GetChildren()) do if ch:IsA("Frame") then ch:Destroy() end end
		local sel, excl, resMap = MemoryDB.config.selectedInvSell or {}, MemoryDB.config.excludedInvSell or {}, MemoryDB.config.bagReserveQty or {}
		for _, entry in ipairs(getOwnedSellables()) do
			local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 30); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Parent = scroll; UI.corner(row, 4)
			local checked = (incAll and not excl[entry.selectId] and not excl[entry.key]) or (not incAll and (sel[entry.selectId] or sel[entry.key])) or false
			local unitAsk, sellQty = computeInvAskPrice(entry, ex)
			local fee = Util.getSellFee(entry.info, math.max(1, sellQty), ex)
			local netEst = (sellQty > 0) and (math.floor(unitAsk * sellQty * (1 - Util.getTaxRate(ex))) - fee) or 0
			local npcBetter = (entry.npcVal > 0 and netEst <= entry.npcVal)
			local locked, lockWhy = isSellBlockedByRules(entry.rarity, entry.category, true, entry.g, entry.l)

			UI.btn(row, checked and "✓" or "✗", u2(26, 22), u2(4, 4), checked and PAL.emerald or PAL.obsidian, checked and PAL.black or PAL.dim, function()
				if incAll then
					if excl[entry.selectId] or excl[entry.key] then excl[entry.selectId] = nil; excl[entry.key] = nil else excl[entry.selectId] = true end; MemoryDB.config.excludedInvSell = excl
				else
					if sel[entry.selectId] or sel[entry.key] then sel[entry.selectId] = nil; sel[entry.key] = nil else sel[entry.selectId] = true end
				end
				dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
			end)
			local rb = UI.lbl(row, entry.rarity:sub(1, 5), u2(40, 18), u2(34, 6), 8, entry.rarCol, Enum.TextXAlignment.Center); rb.BackgroundTransparency = 0; rb.BackgroundColor3 = PAL.black; UI.corner(rb, 3)

			local tag = (entry.hot and "[HOT] " or "") .. (npcBetter and "[NPC BETTER] " or "") .. (locked and "[LOCKED] " or "") .. (entry.reservedOneCopy and "[KEPT BEST] " or "")
			local glTxt = entry.copyId and string.format("(G%d:L%d)", entry.g, entry.l) or ("Owned:" .. tostring(entry.count))
			UI.lbl(row, string.format("%s%s %s | Sell x%d @ %s -> %s", tag, entry.info.Name:sub(1, 14), glTxt, sellQty, Util.fmtCompact(unitAsk), Util.fmtCompact(netEst)),
				u2n(1, -178, 1, 0), u2(78, 0), 9, (locked or entry.reservedOneCopy or npcBetter) and PAL.crimson or entry.rarCol)

			if not entry.copyId then
				UI.lbl(row, "Keep:", u2(34, 22), u2n(1, -94, 0, 4), 9, PAL.dim)
				local kb = Instance.new("TextBox"); kb.Size = u2(50, 22); kb.Position = u2n(1, -58, 0, 4); kb.BackgroundColor3 = PAL.obsidian; kb.TextColor3 = PAL.gold
				kb.Font = FNT; kb.TextSize = 10; kb.ClearTextOnFocus = false; kb.Text = tostring(tonumber(resMap[entry.key]) or 0); kb.Parent = row; UI.corner(kb, 4); UI.stroke(kb, PAL.border, 1)
				kb.FocusLost:Connect(function()
					local v = tonumber((kb.Text:gsub("[,%s]", "")))
					if v and v >= 0 then resMap[entry.key] = math.floor(v); MemoryDB.config.bagReserveQty = resMap; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.bag = true; triggerUiRefresh()
					else kb.Text = tostring(tonumber(resMap[entry.key]) or 0) end
				end)
			else
				UI.lbl(row, lockWhy or ("NPC:" .. Util.fmtCompact(entry.npcVal)), u2(90, 22), u2n(1, -94, 0, 4), 9, PAL.dim, Enum.TextXAlignment.Right)
			end
		end
	end
end

-- ============================================================================
-- TAB 8: 🛡️ RARITIES | TAB 9: 📜 LEARNED | TAB 10: 📘 HELP
-- ============================================================================
local function buildRarityTab(pg: Frame)
	UI.lbl(pg, "BUY / SELL RARITY & CATEGORY CONTROL (SHINY PROTECT REMOVED)", u2(420, 18), u2(8, 6), 10, PAL.gold)
	UI.lbl(pg, "RARITY", u2(76, 16), u2(10, 26), 9, PAL.dim); UI.lbl(pg, "ALLOW BUY", u2(86, 16), u2(92, 26), 9, PAL.emerald, Enum.TextXAlignment.Center)
	UI.lbl(pg, "ALLOW SELL", u2(86, 16), u2(184, 26), 9, PAL.gold, Enum.TextXAlignment.Center); UI.lbl(pg, "ASK FIRST", u2(86, 16), u2(276, 26), 9, PAL.amber, Enum.TextXAlignment.Center)

	local rRefs = {}
	for i, rName in ipairs(Algo.RARITY_LIST) do
		local rCol, y = Algo.RARITY_COLORS[rName], 46 + (i - 1) * 29
		local rb = UI.lbl(pg, rName, u2(78, 23), u2(8, y), 9, rCol, Enum.TextXAlignment.Center); rb.BackgroundTransparency = 0; rb.BackgroundColor3 = PAL.card; UI.corner(rb, 4)
		local bBuy = UI.btn(pg, "", u2(86, 23), u2(92, y), PAL.card, PAL.text, function() MemoryDB.config.rarityAllowBuy[rName] = not (MemoryDB.config.rarityAllowBuy[rName] ~= false); rebuildRankings(); dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.rarity = true; triggerUiRefresh() end)
		local bSell = UI.btn(pg, "", u2(86, 23), u2(184, y), PAL.card, PAL.text, function() MemoryDB.config.rarityAllowSell[rName] = not (MemoryDB.config.rarityAllowSell[rName] ~= false); dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.rarity = true; triggerUiRefresh() end)
		local bAsk = UI.btn(pg, "", u2(86, 23), u2(276, y), PAL.card, PAL.text, function() MemoryDB.config.rarityConfirmSell[rName] = not (MemoryDB.config.rarityConfirmSell[rName] == true); dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.rarity = true; triggerUiRefresh() end)
		rRefs[#rRefs + 1] = function()
			local ab, as, af = MemoryDB.config.rarityAllowBuy[rName] ~= false, MemoryDB.config.rarityAllowSell[rName] ~= false, MemoryDB.config.rarityConfirmSell[rName] == true
			bBuy.Text = ab and "✓ BUY" or "✗ NO"; bBuy.BackgroundColor3 = ab and Color3.fromRGB(34, 86, 58) or Color3.fromRGB(80, 34, 40)
			bSell.Text = as and "✓ SELL" or "✗ LOCK"; bSell.BackgroundColor3 = as and Color3.fromRGB(72, 62, 28) or Color3.fromRGB(80, 34, 40)
			bAsk.Text = af and "✓ ASK" or "✗ AUTO"; bAsk.BackgroundColor3 = af and Color3.fromRGB(92, 60, 28) or PAL.card
		end
	end

	UI.lbl(pg, "ALLOWED CATEGORIES TO TRADE:", u2(220, 14), u2(8, 314), 9, PAL.gold)
	local catRefs = {}
	for i, cName in ipairs(Algo.CATEGORY_LIST) do
		local cb = UI.btn(pg, cName, u2(50, 24), u2(8 + (i - 1) * 52, 332), PAL.card, Algo.CATEGORY_COLORS[cName], function()
			MemoryDB.config.categoryAllow[cName] = not (MemoryDB.config.categoryAllow[cName] ~= false); rebuildRankings(); dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.rarity = true; triggerUiRefresh()
		end)
		catRefs[#catRefs + 1] = function() local on = MemoryDB.config.categoryAllow[cName] ~= false; cb.Text = (on and "✓" or "✗") .. cName:sub(1, 4); cb.BackgroundColor3 = on and Color3.fromRGB(34, 86, 58) or Color3.fromRGB(80, 34, 40) end
	end

	local setCard = Instance.new("Frame"); setCard.Size = u2(204, 346); setCard.Position = u2(374, 44); setCard.BackgroundColor3 = PAL.card; setCard.BorderSizePixel = 0; setCard.Parent = pg; UI.corner(setCard, 6); UI.stroke(setCard, PAL.goldDim, 1)
	UI.lbl(setCard, "RARITY & BAG PROTECTION", u2(190, 18), u2(8, 8), 10, PAL.gold)
	local highGradeBtn = UI.btn(setCard, "", u2(188, 30), u2(8, 36), PAL.obsidian, PAL.text, function() MemoryDB.config.protectHighGradeBag = not MemoryDB.config.protectHighGradeBag; dirty.memory = true; flushJson("memory", true); Runtime.uiDirty.rarity = true; triggerUiRefresh() end)
	UI.lbl(setCard, "• Shiny protection is OFF.\n\n• Protected rarities block Bag Auto-Sell & Re-listing.\n\n• Ask First triggers a live permission popup + Discord alert.", u2(188, 120), u2(8, 76), 9, PAL.dim).TextWrapped = true

	return function() for _, fn in ipairs(rRefs) do pcall(fn) end; for _, fn in ipairs(catRefs) do pcall(fn) end; highGradeBtn.Text = (MemoryDB.config.protectHighGradeBag and "[✓] " or "[✗] ") .. "Protect Bag S/4★+ Copies" end
end

local function buildLogsTab(pg: Frame)
	local sumLbl = UI.lbl(pg, "", u2n(1, -16, 0, 34), u2(8, 4), 9, PAL.text); sumLbl.TextWrapped = true
	UI.btn(pg, "SYNC HIST", u2(86, 22), u2(6, 40), PAL.gold, PAL.black, function() task.spawn(function() syncHistoryBootstrap(true); triggerUiRefresh() end) end)
	UI.btn(pg, "SAVE 3 JSONS", u2(92, 22), u2(98, 40), PAL.emerald, PAL.black, function() flushAllJson(true); Runtime.statusMessage = "Saved 3 JSONs"; triggerUiRefresh() end)
	UI.btn(pg, "EXPORT .TXT", u2(88, 22), u2(196, 40), PAL.card, PAL.gold, function()
		if hasWrite then
			local tot = LearningDB.totals
			pcall(writefile, "apl_session_summary.txt", string.format("APL Quant v12\nAlgo: %s\nRunTime: %s\nTotalNet: %s | FlipNet: %s (%dW/%dL) | BagNet: %s (%d)\nFees: %s | Tax: %s | AuditEvents: %d\n",
				algoLoadSource, Util.fmtHMS(os.clock() - Runtime.sessionStartedAt), Util.fmtGems(tot.realizedNet), Util.fmtGems(tot.flipNet or 0), tot.flipWins or 0, tot.flipLosses or 0, Util.fmtGems(tot.bagNet or 0), tot.bagSales or 0, Util.fmtGems(tot.feesPaid), Util.fmtGems(tot.taxPaid), #(LearningDB.tradeAudit or {})))
			Runtime.statusMessage = "Exported apl_session_summary.txt"; triggerUiRefresh()
		end
	end)
	local viewBtn = UI.btn(pg, "VIEW: STATS", u2(104, 22), u2(290, 40), PAL.cardHi, PAL.gold, function()
		local ord = { "STATS", "AUDIT", "THINKING", "CLOCK" }; MemoryDB.config.learnedViewMode = ord[((table.find(ord, MemoryDB.config.learnedViewMode) or 1) % #ord) + 1]; dirty.memory = true; Runtime.uiDirty.logs = true; triggerUiRefresh()
	end)
	UI.btn(pg, "RESET STATS", u2(88, 22), u2(488, 40), PAL.crimson, PAL.text, function()
		if hasWrite then -- no verified backup, no reset
			local path = "apl_learning_backup_" .. os.time() .. ".json"
			writeJsonFile(path, LearningDB)
			if not (hasRead and readJsonFile(path)) then
				Runtime.statusMessage = "Backup failed, stats NOT reset"; triggerUiRefresh(); return
			end
			Runtime.statusMessage = "Stats reset. Backup: " .. path
		end
		LearningDB.itemPerf = {}; LearningDB.ledger = {}; LearningDB.tradeAudit = {}; LearningDB.presetDeltas = {}; LearningDB.presetAuditLog = {}; LearningDB.hourStats = {}; LearningDB.unpairedBuys = {}; LearningDB.costLots = {}; LearningDB.feeDebt = {}
		LearningDB.predStats = {}; LearningDB.predHistory = {}; LearningDB.pendingPreds = {}; LearningDB.patternInsights = {}; LearningDB.suggestionThoughts = {}
		LearningDB.totals = { realizedNet = 0, flipNet = 0, flipWins = 0, flipLosses = 0, bagNet = 0, bagSales = 0, feesPaid = 0, taxPaid = 0, wins = 0, losses = 0, historySeeded = false, byStrategy = {} }
		dirty.learning = true; flushJson("learning", true); Runtime.uiDirty.logs = true; triggerUiRefresh()
	end)

	local scroll = Instance.new("ScrollingFrame"); scroll.Size = u2n(1, -12, 1, -72); scroll.Position = u2(6, 68); scroll.BackgroundTransparency = 1; scroll.ScrollBarThickness = 5
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y; scroll.CanvasSize = u2n(); scroll.Parent = pg; Instance.new("UIListLayout", scroll).Padding = UDim.new(0, 4)

	return function()
		local mCnt, pCnt = 0, 0; for _ in pairs(MarketDB.stats) do mCnt += 1 end; for _ in pairs(LearningDB.itemPerf) do pCnt += 1 end
		local vm = MemoryDB.config.learnedViewMode or "STATS"; viewBtn.Text = "VIEW: " .. vm
		sumLbl.Text = string.format("JSON1:%d cells | JSON2:%d items, %d audit events (Flip:%s | Bag:%s) | Self-Tune:%s",
			mCnt, pCnt, #(LearningDB.tradeAudit or {}), Util.fmtCompact(LearningDB.totals.flipNet or 0), Util.fmtCompact(LearningDB.totals.bagNet or 0), (LearningDB.presetAuditLog[1] and LearningDB.presetAuditLog[1].text) or "Waiting 6+ flips")
		for _, ch in ipairs(scroll:GetChildren()) do if ch:IsA("Frame") then ch:Destroy() end end

		if vm == "AUDIT" then
			local aud = LearningDB.tradeAudit or {}
			for i = 1, math.min(40, #aud) do
				local a = aud[i]; local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 20); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Parent = scroll; UI.corner(row, 3)
				local col = (a.ev == "SELL_FILLED" and (a.net or 0) >= 0) and PAL.emerald or (a.ev == "BUY_CANCELLED" and PAL.amber or (a.isProbe and PAL.purple or PAL.text))
				UI.lbl(row, string.format("[%s] %-13s %-16s @ %s x%d (C:%d Dem:%d %s)", os.date("%H:%M:%S", a.ts or 0), a.ev, tostring(a.key):sub(1, 16), Util.fmtCompact(a.price), a.qty or 1, a.conf or 0, a.dem or 0, a.isProbe and "PROBE" or (a.mode or "")), u2n(1, -10, 1, 0), u2(5, 0), 9, col)
			end
		elseif vm == "THINKING" then
			for i = 1, math.min(35, #Runtime.decisionFeed) do
				local d = Runtime.decisionFeed[i]; local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 20); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Parent = scroll; UI.corner(row, 3)
				UI.lbl(row, d.text, u2n(1, -10, 1, 0), u2(5, 0), 9, d.col)
			end
		elseif vm == "CLOCK" then
			for hr = 0, 23 do
				local hs = LearningDB.hourStats and LearningDB.hourStats[tostring(hr)] or nil
				if hs and (hs.trades or 0) > 0 then
					local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 22); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Parent = scroll; UI.corner(row, 3)
					UI.lbl(row, string.format("UTC %02d:00 | Trades:%d | WR:%.0f%% | AvgHold:%s | Net:%s", hr, hs.trades, hs.wins / hs.trades * 100, Util.fmtDur(hs.emaHoldSec), Util.fmtGems(hs.net)), u2n(1, -10, 1, 0), u2(5, 0), 9, hs.net >= 0 and PAL.emerald or PAL.crimson)
				end
			end
		else
			local perfList = {}; for k, p in pairs(LearningDB.itemPerf) do perfList[#perfList + 1] = { key = k, p = p } end
			table.sort(perfList, function(a, b) return (a.p.totalNet or 0) > (b.p.totalNet or 0) end)
			for i = 1, math.min(25, #perfList) do
				local item = perfList[i]; local info = Util.parseKey(item.key)
				local _, rCol = Algo.ResolveRarity(info, Mods.Pets, Mods.Equip, Mods.Defs, Mods.Meta); local st = MarketDB.stats[Util.glTag(item.key, 0, 0)]
				local cd = ((item.p.bidCooldownUntil or 0) > os.time()) and " [BID-CD]" or ""
				local row = Instance.new("Frame"); row.Size = u2n(1, -6, 0, 22); row.BackgroundColor3 = PAL.card; row.BorderSizePixel = 0; row.Parent = scroll; UI.corner(row, 4)
				UI.lbl(row, string.format("%-15s%s | Net:%-7s | B:%+.0f%% S:%+.0f%% | BidF:%d/%d | Dem:%s",
					info and info.Name:sub(1, 15) or item.key, cd, Util.fmtCompact(item.p.totalNet), (item.p.bidBias or 0) * 100, (item.p.sellBias or 0) * 100,
					item.p.bidFills or 0, (item.p.bidFills or 0) + (item.p.bidCancels or 0), st and (st.demandLabel or "-") or "-"
				), u2n(1, -10, 1, 0), u2(5, 0), 9, rCol)
			end
		end
	end
end

local function buildManualTab(pg: Frame)
	UI.lbl(pg, "TRADER HANDBOOK & LIVE PROFIT / BREAK-EVEN CALCULATOR", u2(440, 18), u2(8, 6), 11, PAL.gold)
	local calc = Instance.new("Frame"); calc.Size = u2(572, 84); calc.Position = u2(6, 26); calc.BackgroundColor3 = PAL.card; calc.BorderSizePixel = 0; calc.Parent = pg; UI.corner(calc, 6); UI.stroke(calc, PAL.goldDim, 1)
	local feeOpts = { { name = "500 (Low)", fee = 500 }, { name = "2.5K (Mythic)", fee = 2500 }, { name = "5K (Limited)", fee = 5000 }, { name = "10K (Secret)", fee = 10000 }, { name = "25K (Divine)", fee = 25000 } }
	local feeIdx, simBuy, simSell, simQty = 1, 25000, 34000, 1
	local resL = UI.lbl(calc, "", u2(556, 24), u2(8, 54), 10, PAL.emerald)
	local function updateSim()
		local f = feeOpts[feeIdx].fee; local gross = simSell * simQty; local tax = math.floor(gross * 0.10); local net = (gross - tax) - (simBuy * simQty) - f
		resL.Text = string.format("Tax(10%%): %s | Fee: %s | Net: %s (%.1f%% ROI) | Break-Even Sell: %s",
			Util.fmtGems(tax), Util.fmtGems(f), (net >= 0 and "+" or "") .. Util.fmtGems(net), (simBuy > 0) and (net / (simBuy * simQty) * 100) or 0, Util.fmtGems(math.ceil(((simBuy * simQty) + f) / (math.max(1, simQty) * 0.90))))
		resL.TextColor3 = net >= 0 and PAL.emerald or PAL.crimson
	end
	local function mkSimBox(lbl, x, defVal, onChange)
		UI.lbl(calc, lbl, u2(110, 12), u2(x, 6), 8, PAL.dim)
		local b = Instance.new("TextBox"); b.Size = u2(110, 24); b.Position = u2(x, 20); b.BackgroundColor3 = PAL.obsidian; b.TextColor3 = PAL.gold; b.Font = FNT; b.TextSize = 11; b.ClearTextOnFocus = false; b.Text = tostring(defVal); b.Parent = calc; UI.corner(b, 4); UI.stroke(b, PAL.border, 1)
		b.FocusLost:Connect(function() local v = tonumber((b.Text:gsub("[,%s]", ""))); if v and v >= 0 then onChange(math.floor(v)); updateSim() end end)
	end
	mkSimBox("BUY PRICE", 8, simBuy, function(v) simBuy = v end); mkSimBox("SELL PRICE", 126, simSell, function(v) simSell = v end); mkSimBox("QTY", 244, simQty, function(v) simQty = math.max(1, v) end)
	UI.lbl(calc, "FEE CLASS", u2(180, 12), u2(362, 6), 8, PAL.dim)
	local feeBtn; feeBtn = UI.btn(calc, feeOpts[1].name, u2(198, 24), u2(362, 20), PAL.obsidian, PAL.gold, function() feeIdx = (feeIdx % #feeOpts) + 1; feeBtn.Text = feeOpts[feeIdx].name; updateSim() end)
	updateSim()

	local sec = "MODES"
	local mScroll = Instance.new("ScrollingFrame"); mScroll.Size = u2n(1, -12, 1, -150); mScroll.Position = u2(6, 144); mScroll.BackgroundTransparency = 1; mScroll.ScrollBarThickness = 5
	mScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y; mScroll.CanvasSize = u2n(); mScroll.Parent = pg; Instance.new("UIListLayout", mScroll).Padding = UDim.new(0, 4)

	local function renderManual()
		for _, ch in ipairs(mScroll:GetChildren()) do if ch:IsA("Frame") then ch:Destroy() end end
		local docs = Algo.MANUAL_DOCS or { MODES = {}, THOUGHTS = {}, RULES = {} }
		if sec == "MODES" then
			for _, m in ipairs(docs.MODES or {}) do local r = Instance.new("Frame"); r.Size = u2n(1, -6, 0, 32); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Parent = mScroll; UI.corner(r, 4); UI.lbl(r, m.name .. ": " .. m.desc, u2n(1, -12, 1, 0), u2(6, 0), 9, m.name:find("MINUTES") and PAL.cyan or (m.name == "OVERDRIVE" and PAL.gold or PAL.text)).TextWrapped = true end
		elseif sec == "THOUGHTS" then
			for _, th in ipairs(docs.THOUGHTS or {}) do local r = Instance.new("Frame"); r.Size = u2n(1, -6, 0, 30); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Parent = mScroll; UI.corner(r, 4); UI.lbl(r, "[" .. th.tag .. "] " .. th.desc, u2n(1, -12, 1, 0), u2(6, 0), 9, PAL.text).TextWrapped = true end
		else
			for _, rule in ipairs(docs.RULES or {}) do local r = Instance.new("Frame"); r.Size = u2n(1, -6, 0, 32); r.BackgroundColor3 = PAL.card; r.BorderSizePixel = 0; r.Parent = mScroll; UI.corner(r, 4); UI.lbl(r, rule, u2n(1, -12, 1, 0), u2(6, 0), 9, PAL.emerald).TextWrapped = true end
		end
	end
	local bModes = UI.btn(pg, "MODES GUIDE", u2(120, 22), u2(6, 116), PAL.gold, PAL.black, function() sec = "MODES"; renderManual() end)
	local bThgts = UI.btn(pg, "THOUGHTS LEGEND", u2(130, 22), u2(132, 116), PAL.card, PAL.text, function() sec = "THOUGHTS"; renderManual() end)
	local bRules = UI.btn(pg, "FEE & SAFETY RULES", u2(140, 22), u2(268, 116), PAL.card, PAL.text, function() sec = "RULES"; renderManual() end)
	renderManual()
	return function()
		bModes.BackgroundColor3 = (sec == "MODES") and PAL.gold or PAL.card; bModes.TextColor3 = (sec == "MODES") and PAL.black or PAL.text
		bThgts.BackgroundColor3 = (sec == "THOUGHTS") and PAL.gold or PAL.card; bThgts.TextColor3 = (sec == "THOUGHTS") and PAL.black or PAL.text
		bRules.BackgroundColor3 = (sec == "RULES") and PAL.gold or PAL.card; bRules.TextColor3 = (sec == "RULES") and PAL.black or PAL.text
	end
end

-- ============================================================================
-- Main Compact 722x450 Window + Draggable Right-Side Pill + Popups
-- ============================================================================
local tabUpdaters: { [string]: (...any) -> () } = {}

local function makeDraggable(frame: GuiObject, handle: GuiObject, onClickNoDrag: (() -> ())?)
	local dragging, moved, dragInp, dragStart, startPos = false, false, nil :: InputObject?, nil, nil
	handle.InputBegan:Connect(function(inp)
		if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then
			dragging = true; moved = false; dragInp = inp; dragStart = inp.Position; startPos = frame.Position
		end
	end)
	cleanupConns[#cleanupConns + 1] = UserInputService.InputChanged:Connect(function(inp)
		if not dragging then return end
		if (inp.UserInputType == Enum.UserInputType.MouseMovement) or (inp == dragInp) then
			local d = inp.Position - dragStart; if math.abs(d.X) > 4 or math.abs(d.Y) > 4 then moved = true end
			frame.Position = u2n(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end)
	cleanupConns[#cleanupConns + 1] = UserInputService.InputEnded:Connect(function(inp)
		if not dragging then return end
		if (inp == dragInp) or (inp.UserInputType == Enum.UserInputType.MouseButton1) then dragging = false; dragInp = nil; if not moved and onClickNoDrag then onClickNoDrag() end end
	end)
end

local function buildMainUI()
	local guiParent = CoreGui; pcall(function() if gethui then guiParent = gethui() end end)
	local gui = Instance.new("ScreenGui"); gui.Name = "APLQuantFinanceV12"; gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling; gui.Parent = guiParent; uiRoot = gui

	local toastStack = Instance.new("Frame"); toastStack.Size = u2(300, 260); toastStack.Position = u2n(1, -314, 1, -274); toastStack.BackgroundTransparency = 1; toastStack.Parent = gui
	Instance.new("UIListLayout", toastStack).VerticalAlignment = Enum.VerticalAlignment.Bottom

	do -- theme (applied at start)
		local t, c = MemoryDB.config.theme, Color3.fromRGB
		PAL.border = c(46, 46, 52)
		if t == "black" then PAL.black = c(0, 0, 0); PAL.obsidian = c(6, 6, 8); PAL.card = c(14, 14, 17); PAL.cardHi = c(26, 26, 31)
		elseif t == "contrast" then PAL.text = c(255, 255, 255); PAL.dim = c(205, 205, 212); PAL.card = c(32, 34, 44); PAL.border = c(120, 120, 132) end
	end
	local win = Instance.new("Frame"); win.Size = u2(722, 498); win.Position = u2n(0.5, -361, 0.5, -225)
	win.BackgroundColor3 = PAL.black; win.BorderSizePixel = 0; win.Active = true; win.Parent = gui; UI.corner(win, 8); UI.stroke(win, PAL.goldDim, 1.5)

	local minPill = Instance.new("TextButton"); minPill.Size = u2(128, 40); minPill.Position = u2n(1, -140, 0.5, -20)
	minPill.BackgroundColor3 = PAL.obsidian; minPill.Text = ""; minPill.AutoButtonColor = true; minPill.BorderSizePixel = 0; minPill.Visible = false; minPill.Active = true; minPill.Parent = gui
	UI.corner(minPill, 20); local minStroke = UI.stroke(minPill, PAL.gold, 1.5)
	local minGlow = Instance.new("Frame"); minGlow.Size = u2(140, 44); minGlow.Position = u2n(1, -70, 0, 22); minGlow.BackgroundColor3 = PAL.gold; minGlow.BackgroundTransparency = 0.7; minGlow.BorderSizePixel = 0; minGlow.ZIndex = 40; minGlow.Parent = minPill
	local minDot = Instance.new("Frame"); minDot.Size = u2(8, 8); minDot.Position = u2(10, 16); minDot.BackgroundColor3 = PAL.emerald; minDot.BorderSizePixel = 0; minDot.Parent = minPill; UI.corner(minDot, 5)
	local minTxt = UI.lbl(minPill, "APL OPEN", u2(100, 34), u2(22, 3), 10, PAL.gold); minTxt.TextWrapped = true

	-- Priority-based pill animation (TradingView-style status indicator)
	Runtime.pillPulse = Runtime.pillPulse or { level = "NORMAL" }
	local function pulsePill(level: string)
		if Runtime.pillPulse.level == level then return end
		Runtime.pillPulse.level = level
		if level == "CRITICAL" then
			minDot.BackgroundColor3 = PAL.crimson; minStroke.Color = PAL.crimson
			minGlow.BackgroundTransparency = 0.1
			UI.tw(minDot, 0.3, { BackgroundTransparency = 0.3 }); task.wait(0.3)
			UI.tw(minDot, 0.3, { BackgroundTransparency = 0 }); task.wait(0.3)
			UI.tw(minGlow, 0.3, { BackgroundTransparency = 0.3 }); task.wait(0.3)
			UI.tw(minGlow, 0.3, { BackgroundTransparency = 0.1 }); task.wait(0.3)
		elseif level == "HIGH" then
			minDot.BackgroundColor3 = PAL.amber; minStroke.Color = PAL.amber
			minGlow.BackgroundTransparency = 0.2
			UI.tw(minDot, 0.5, { BackgroundTransparency = 0.4 }); task.wait(0.5)
			UI.tw(minDot, 0.5, { BackgroundTransparency = 0 }); task.wait(0.5)
			UI.tw(minGlow, 0.5, { BackgroundTransparency = 0.2 }); task.wait(0.5)
			UI.tw(minGlow, 0.5, { BackgroundTransparency = 0.2 }); task.wait(0.5)
		elseif level == "MEDIUM" then
			minDot.BackgroundColor3 = PAL.gold; minStroke.Color = PAL.gold
			minGlow.BackgroundTransparency = 0.3
			UI.tw(minDot, 0.8, { BackgroundTransparency = 0.5 }); task.wait(0.8)
			UI.tw(minDot, 0.8, { BackgroundTransparency = 0 }); task.wait(0.8)
			UI.tw(minGlow, 0.8, { BackgroundTransparency = 0.3 }); task.wait(0.8)
			UI.tw(minGlow, 0.8, { BackgroundTransparency = 0.3 }); task.wait(0.8)
		else -- NORMAL
			minDot.BackgroundColor3 = PAL.emerald; minStroke.Color = PAL.gold
			minGlow.BackgroundTransparency = 0.5
			UI.tw(minDot, 0.7, { BackgroundTransparency = 0.65 }); task.wait(0.75)
			UI.tw(minDot, 0.7, { BackgroundTransparency = 0 }); task.wait(0.75)
			UI.tw(minGlow, 0.7, { BackgroundTransparency = 0.5 }); task.wait(0.75)
			UI.tw(minGlow, 0.7, { BackgroundTransparency = 0.5 }); task.wait(0.75)
	end
	end
		end
	end

	task.spawn(function()
		while isActive() do
			local appCnt = 0; for _ in pairs(MemoryDB.pendingApprovals) do appCnt += 1 end
			local level = appCnt > 3 and "CRITICAL" or appCnt > 0 and "HIGH" or (MemoryDB.config.enabled and "MEDIUM" or "NORMAL")
			pulsePill(level)
		end
	end)

	local header = Instance.new("Frame"); header.Size = u2n(1, 0, 0, 40); header.BackgroundColor3 = PAL.obsidian; header.BorderSizePixel = 0; header.Parent = win
	UI.corner(header, 8); makeDraggable(win, header, nil)

	local pulseDot = Instance.new("Frame"); pulseDot.Size = u2(8, 8); pulseDot.Position = u2(10, 10); pulseDot.BackgroundColor3 = PAL.emerald; pulseDot.BorderSizePixel = 0; pulseDot.Parent = header; UI.corner(pulseDot, 5)
	task.spawn(function()
		while isActive() do
			local appCnt = 0; for _ in pairs(MemoryDB.pendingApprovals) do appCnt += 1 end
			local hCol = appCnt > 3 and PAL.crimson or appCnt > 0 and PAL.amber or PAL.emerald
			pulseDot.BackgroundColor3 = hCol
			UI.tw(pulseDot, 0.7, { BackgroundTransparency = 0.65 }); UI.tw(minDot, 0.7, { BackgroundTransparency = 0.65 }); task.wait(0.75)
			UI.tw(pulseDot, 0.7, { BackgroundTransparency = 0 }); UI.tw(minDot, 0.7, { BackgroundTransparency = 0 }); task.wait(0.75)
		end
	end)
	local function addScale(obj: GuiObject): UIScale
		local u = Instance.new("UIScale"); u.Parent = obj; return u
	end
	local winScale, toastScale, pillScale = addScale(win), addScale(toastStack), addScale(minPill)
	toastStack.AnchorPoint = Vector2.new(1, 1); toastStack.Position = u2n(1, -14, 1, -14)
	minPill.AnchorPoint = Vector2.new(1, 0.5); minPill.Position = u2n(1, -12, 0.5, 0)
	win.AnchorPoint = Vector2.new(0.5, 0.5); win.Position = u2n(0.5, 0, 0.5, 0)

	local function isFull(): boolean return MemoryDB.config.fullScreen ~= false end
	local function applyScreen()
		local vp = gui.AbsoluteSize
		if vp.X < 100 or vp.Y < 100 then return end
		local fit = math.min(vp.X / 722, vp.Y / 498)
		local s = isFull() and fit or math.min(1, fit * 0.85)
		winScale.Scale = s
		Runtime.uiScale = s
		toastScale.Scale = math.clamp(fit, 0.7, 1.3); pillScale.Scale = toastScale.Scale
		win.Size = isFull() and u2(math.ceil(vp.X / s), math.ceil(vp.Y / s)) or u2(722, 498)
		win.Position = u2n(0.5, 0, 0.5, 0)
		Runtime.uiDirty.charts = true
		if Util.applyLayout then Util.applyLayout() end
	end
	cleanupConns[#cleanupConns + 1] = gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(applyScreen)
	cleanupConns[#cleanupConns + 1] = win:GetPropertyChangedSignal("Position"):Connect(function()
		if isFull() and win.Position ~= u2n(0.5, 0, 0.5, 0) then win.Position = u2n(0.5, 0, 0.5, 0) end
	end)

	local function setMinimized(val: boolean)
		Runtime.isMinimized = val
		if val then win.Visible = false; minPill.Visible = true
		else minPill.Visible = false; win.Visible = true; applyScreen(); triggerUiRefresh() end
	end
	makeDraggable(minPill, minPill, function() playSfx("CLICK"); setMinimized(false) end)

	local header = Instance.new("Frame"); header.Size = u2n(1, 0, 0, 40); header.BackgroundColor3 = PAL.obsidian; header.BorderSizePixel = 0; header.Parent = win
	UI.corner(header, 8); makeDraggable(win, header, nil)

	local pulseDot = Instance.new("Frame"); pulseDot.Size = u2(8, 8); pulseDot.Position = u2(10, 10); pulseDot.BackgroundColor3 = PAL.emerald; pulseDot.BorderSizePixel = 0; pulseDot.Parent = header; UI.corner(pulseDot, 5)
	task.spawn(function()
		while isActive() do
			UI.tw(pulseDot, 0.7, { BackgroundTransparency = 0.65 }); UI.tw(minDot, 0.7, { BackgroundTransparency = 0.65 }); task.wait(0.75)
			UI.tw(pulseDot, 0.7, { BackgroundTransparency = 0 }); UI.tw(minDot, 0.7, { BackgroundTransparency = 0 }); task.wait(0.75)
		end
	end)

	UI.lbl(header, "APL QUANT v12", u2(130, 16), u2(24, 4), 12, PAL.gold)
	local subStatus = UI.lbl(header, Runtime.statusMessage, u2(180, 14), u2(24, 21), 9, PAL.dim)
	UI.lbl(header, "BUDGET:", u2(46, 24), u2(206, 8), 8, PAL.gold)
	local hdrBudgetBox = Instance.new("TextBox"); hdrBudgetBox.Size = u2(66, 22); hdrBudgetBox.Position = u2(252, 9); hdrBudgetBox.BackgroundColor3 = PAL.card; hdrBudgetBox.TextColor3 = PAL.gold; hdrBudgetBox.Font = FNT; hdrBudgetBox.TextSize = 10; hdrBudgetBox.ClearTextOnFocus = false; hdrBudgetBox.Text = tostring(MemoryDB.config.manualGemBudget or 0); hdrBudgetBox.Parent = header
	UI.corner(hdrBudgetBox, 4); UI.stroke(hdrBudgetBox, PAL.goldDim, 1)
	hdrBudgetBox.FocusLost:Connect(function()
		local v = tonumber((hdrBudgetBox.Text:gsub("[,%s]", "")))
		if v and v >= 0 then MemoryDB.config.manualGemBudget = math.floor(v); rebuildRankings(); dirty.memory = true; flushJson("memory", true); triggerUiRefresh() end
		hdrBudgetBox.Text = tostring(MemoryDB.config.manualGemBudget or 0)
	end)

	local runBtn = UI.btn(header, "PAUSED", u2(64, 24), u2(322, 8), PAL.crimson, PAL.text, function()
		MemoryDB.config.enabled = not MemoryDB.config.enabled; Runtime.botStatus = MemoryDB.config.enabled and "LIVE" or "PAUSED"
		Runtime.statusMessage = MemoryDB.config.enabled and "Trading active" or "Paused"; pushDecision(Runtime.statusMessage, MemoryDB.config.enabled and PAL.emerald or PAL.amber)
		dirty.memory = true; flushJson("memory", true); Runtime.wakeTradeLoop = true; triggerUiRefresh()
	end)
	local hdrSpeedBtn = UI.btn(header, "ADAPTIVE", u2(72, 24), u2(390, 8), PAL.cyan, PAL.black, function()
		local ord = Algo.SPEED_ORDER or { "ADAPTIVE", "MINUTES", "HALF_HOUR", "HOURLY", "NONE" }
		MemoryDB.config.speedMode = ord[((table.find(ord, MemoryDB.config.speedMode) or 1) % #ord) + 1]
		rebuildRankings(); dirty.memory = true; flushJson("memory", true); Runtime.wakeTradeLoop = true; triggerUiRefresh()
	end)
	hdrSpeedBtn.TextSize = 8
	local modeBtn = UI.btn(header, "OVERDRIVE", u2(74, 24), u2(466, 8), PAL.gold, PAL.black, function()
		local ord = Algo.MODE_ORDER or { "OVERDRIVE", "AUTO", "REACTIVE_FAST", "STEADY_FAST", "PROFIT", "SAFE" }
		MemoryDB.config.mode = ord[((table.find(ord, MemoryDB.config.mode) or 1) % #ord) + 1]; rebuildRankings(); dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
	end)
	modeBtn.TextSize = 8
	local sfxBtn = UI.btn(header, "🔊", u2(24, 24), u2(544, 8), PAL.card, PAL.gold, function()
		local ord = { "ALL", "TRADES", "MUTED" }; MemoryDB.config.soundMode = ord[((table.find(ord, MemoryDB.config.soundMode) or 1) % #ord) + 1]; dirty.memory = true; flushJson("memory", true); triggerUiRefresh()
	end)
	UI.btn(header, "⛶", u2(24, 24), u2n(1, -84, 0, 8), PAL.card, PAL.cyan, function()
		MemoryDB.config.fullScreen = not isFull(); dirty.memory = true; flushJson("memory", true); applyScreen()
	end)
	UI.btn(header, "⛔ STOP", u2(58, 24), u2n(1, -148, 0, 8), PAL.crimson, PAL.black, function() Util.stopAll() end)
	UI.btn(header, "-", u2(24, 24), u2n(1, -56, 0, 8), PAL.card, PAL.text, function() setMinimized(true) end)
	UI.btn(header, "X", u2(24, 24), u2n(1, -28, 0, 8), PAL.card, PAL.crimson, function() if getgenv and getgenv().APL_TRADER_CLEANUP then getgenv().APL_TRADER_CLEANUP() end end)

	local body = Instance.new("Frame"); body.Size = u2n(1, 0, 1, -42); body.Position = u2(0, 42); body.BackgroundTransparency = 1; body.Parent = win
	local railW = 104
	local sidebar = Instance.new("Frame"); sidebar.Size = u2n(0, railW, 1, -4); sidebar.Position = u2(4, 2); sidebar.BackgroundColor3 = PAL.obsidian; sidebar.BorderSizePixel = 0; sidebar.Parent = body; UI.corner(sidebar, 6); UI.stroke(sidebar, PAL.border, 1)
	local tabScroll = Instance.new("ScrollingFrame"); tabScroll.Size = u2n(1, -4, 1, -66); tabScroll.Position = u2(2, 2); tabScroll.BackgroundTransparency = 1; tabScroll.BorderSizePixel = 0
	tabScroll.ScrollBarThickness = 3; tabScroll.ScrollingDirection = Enum.ScrollingDirection.Y; tabScroll.ScrollBarImageColor3 = PAL.goldDim; tabScroll.Parent = sidebar
	local activeBar = Instance.new("Frame"); activeBar.Size = u2(3, 20); activeBar.Position = u2(1, 4); activeBar.BackgroundColor3 = PAL.gold; activeBar.BorderSizePixel = 0; activeBar.ZIndex = 5; activeBar.Parent = tabScroll; UI.corner(activeBar, 2)
	local metaBox = Instance.new("Frame"); metaBox.Size = u2n(1, -4, 0, 60); metaBox.Position = u2n(0, 2, 1, -62); metaBox.BackgroundColor3 = PAL.card; metaBox.BorderSizePixel = 0; metaBox.Parent = sidebar; UI.corner(metaBox, 4)
	local scanMetaLbl = UI.lbl(metaBox, "Scan: 0/s", u2n(1, -6, 1, -4), u2(4, 2), 8, PAL.dim); scanMetaLbl.TextWrapped = true
	local content = Instance.new("Frame"); content.Size = u2n(1, -(railW + 10), 1, -4); content.Position = u2(railW + 6, 2); content.BackgroundColor3 = PAL.obsidian; content.BorderSizePixel = 0; content.ClipsDescendants = true; content.Parent = body; UI.corner(content, 6); UI.stroke(content, PAL.border, 1)

	local tabNames = { "🏠 HOME", "⚙️ SETTINGS", "📉 CHARTS", "🎨 CHART HUB", "📊 DASHBOARD", "🔍 MARKET", "⚡ TRADES", "🎒 SELL BAG", "🎮 MANUAL TRADE", "🎰 SLOTS", "📈 ACTIVITY", "🎛️ CONTROLS", "🗺️ HEATMAP", "🧰 TOOLS", "🧺 SUPPLY", "⚡ SWEEP", "🛡️ RARITIES", "📜 LEARNED", "📘 HELP" }
	local fullBleedTabs = { ["📉 CHARTS"] = true, ["🎨 CHART HUB"] = true }
	local activeTab = "🏠 HOME"
	local tabPages: { [string]: Frame } = {}; local tabBtns: { [string]: TextButton } = {}

	local function switchTab(name: string)
		if not tabPages[name] then return end
		if name ~= activeTab and not Runtime.goingBack then Runtime.tabHistory = Runtime.tabHistory or {}; table.insert(Runtime.tabHistory, activeTab) end
		activeTab = name; for k in pairs(Runtime.uiDirty) do Runtime.uiDirty[k] = true end
		for i, tn in ipairs(tabNames) do
			tabPages[tn].Visible = (tn == name); local isSel = (tn == name)
			UI.tw(tabBtns[tn], 0.14, { BackgroundColor3 = isSel and PAL.cardHi or PAL.obsidian }); tabBtns[tn].TextColor3 = isSel and PAL.gold or PAL.dim
			if isSel then UI.tw(activeBar, 0.16, { Position = u2(1, 4 + (i - 1) * ((MemoryDB.config.uiMenu or 32) + 4)) }) end
		end
		triggerUiRefresh()
	end

	for i, tn in ipairs(tabNames) do
		tabBtns[tn] = UI.btn(tabScroll, " " .. tn, u2n(1, -10, 0, 22), u2(5, 3 + (i - 1) * 26), PAL.obsidian, PAL.dim, function() switchTab(tn) end)
		tabBtns[tn].TextXAlignment = Enum.TextXAlignment.Left; tabBtns[tn].TextSize = 8; tabBtns[tn].TextTruncate = Enum.TextTruncate.AtEnd
		local pg = Instance.new("Frame")
		if fullBleedTabs[tn] then
			pg.Size = UDim2.fromScale(1, 1); pg.Position = UDim2.fromOffset(0, 0)
		else
			pg.Size = u2n(0, 588, 1, 0); pg.AnchorPoint = Vector2.new(0.5, 0); pg.Position = u2n(0.5, 0, 0, 0)
		end
		pg.BackgroundTransparency = 1; pg.Visible = (tn == activeTab); pg.Parent = content; tabPages[tn] = pg
	end
	do -- [SETTINGS TAB + adjustable sizes]
		local cfg = MemoryDB.config
		local headScale = Instance.new("UIScale"); headScale.Parent = header
		local wraps = {}
		for _, tn in ipairs(tabNames) do
			if not fullBleedTabs[tn] and tn ~= "⚙️ SETTINGS" then
				local pg = tabPages[tn]
				local wrap = Instance.new("ScrollingFrame"); wrap.Size = UDim2.fromScale(1, 1); wrap.BackgroundTransparency = 1; wrap.BorderSizePixel = 0
				wrap.ScrollBarThickness = 6; wrap.ScrollBarImageColor3 = PAL.goldDim; wrap.ScrollingDirection = Enum.ScrollingDirection.XY
				wrap.Visible = pg.Visible; wrap.Parent = content
				pg.AnchorPoint = Vector2.zero; pg.Parent = wrap
				pg:GetPropertyChangedSignal("Visible"):Connect(function() wrap.Visible = pg.Visible end)
				local sc = Instance.new("UIScale"); sc.Parent = pg
				table.insert(wraps, { frame = wrap, page = pg, scale = sc })
			end
		end

		local function pageLayout()
			local s = Runtime.uiScale or 1
			local w, h = content.AbsoluteSize.X / s, content.AbsoluteSize.Y / s
			if w < 100 then return end
			local z = (cfg.uiPage or 120) / 100
			for _, p in ipairs(wraps) do
				p.scale.Scale = z
				p.page.Size = u2(588, h)
				p.page.Position = u2(math.max(0, math.floor((w - 588 * z) / 2)), 0)
				p.frame.CanvasSize = u2(588 * z, h * z)
			end
		end

		Util.applyLayout = function()
			local h = cfg.uiMenu or 32
			local rail = 104 + (h - 22) * 4
			-- the top bar can only grow as far as its buttons still fit side by side
			local top = math.max(1, math.min((cfg.uiTop or 120) / 100, win.Size.X.Offset / 722))
			headScale.Scale = top; header.Size = u2n(1 / top, 0, 0, 40)
			local barH = math.floor(40 * top) + 2
			body.Position = u2(0, barH); body.Size = u2n(1, 0, 1, -barH)
			sidebar.Size = u2n(0, rail, 1, -4)
			content.Position = u2(rail + 6, 2); content.Size = u2n(1, -(rail + 10), 1, -4)
			for i, tn in ipairs(tabNames) do
				local b = tabBtns[tn]
				b.Size = u2n(1, -10, 0, h); b.Position = u2(5, 3 + (i - 1) * (h + 4)); b.TextSize = math.floor(h * 0.36)
				if tn == activeTab then activeBar.Position = u2(1, 4 + (i - 1) * (h + 4)) end
			end
			activeBar.Size = u2(3, h - 2)
			tabScroll.CanvasSize = u2(0, #tabNames * (h + 4) + 6)
			pageLayout()
			Runtime.uiDirty.charts = true
		end
		cleanupConns[#cleanupConns + 1] = content:GetPropertyChangedSignal("AbsoluteSize"):Connect(pageLayout)

		local pg = tabPages["⚙️ SETTINGS"]
		UI.lbl(pg, "Button and text size", u2(560, 26), u2(16, 8), 18, PAL.gold)
		local values = {}
		local rows = {
			{ "uiPage", "Page buttons", 100, 180, 10, "%", 120 },
			{ "uiMenu", "Menu buttons (left)", 22, 44, 2, " px", 32 },
			{ "uiTop", "Top bar buttons", 100, 150, 10, "%", 120 },
			{ "uiChart", "Chart buttons", 100, 150, 10, "%", 120 },
		}
		local function apply()
			for _, r in ipairs(rows) do values[r[1]].Text = tostring(cfg[r[1]] or r[7]) .. r[6] end
			Util.applyLayout(); dirty.memory = true; triggerUiRefresh()
		end
		for i, r in ipairs(rows) do
			local y = 44 + (i - 1) * 62
			local function step(d) cfg[r[1]] = math.clamp((cfg[r[1]] or r[7]) + d, r[3], r[4]); apply(); flushJson("memory", true) end
			UI.lbl(pg, r[2], u2(230, 48), u2(16, y), 16, PAL.text)
			UI.btn(pg, "−", u2(90, 50), u2(260, y), PAL.cardHi, PAL.text, function() step(-r[5]) end).TextSize = 28
			values[r[1]] = UI.lbl(pg, "", u2(100, 50), u2(358, y), 18, PAL.gold, Enum.TextXAlignment.Center)
			UI.btn(pg, "+", u2(90, 50), u2(466, y), PAL.gold, PAL.black, function() step(r[5]) end).TextSize = 28
		end
		UI.btn(pg, "Reset sizes", u2(200, 46), u2(16, 298), PAL.card, PAL.text, function()
			for _, r in ipairs(rows) do cfg[r[1]] = r[7] end
			apply(); flushJson("memory", true)
		end).TextSize = 16
		local note = UI.lbl(pg, "Larger pages scroll. Top bar and chart sizes stop where buttons would overlap. Full screen gives the most room.", u2(556, 40), u2(16, 352), 12, PAL.dim)
		note.TextWrapped = true
		for _, r in ipairs(rows) do values[r[1]].Text = tostring(cfg[r[1]] or r[7]) .. r[6] end
	end

	applyScreen(); task.defer(applyScreen)

	do -- [MANUAL MODE TAB]
		local pg = tabPages["🎮 MANUAL TRADE"]
		UI.lbl(pg, "MANUAL TRADING", u2(560, 26), u2(16, 12), 18, PAL.gold)
		UI.lbl(pg, "Trade by hand while the bot keeps running on the other slots.", u2(560, 18), u2(16, 42), 11, PAL.dim)
		for i, c in ipairs({ { "1 · WATCH", "Pick a stock\nfrom the list" }, { "2 · TRADE", "Quick, limit or\nwaiting orders" }, { "3 · TRACK", "Positions, orders\nand history" } }) do
			local f = Instance.new("Frame"); f.Size = u2(180, 100); f.Position = u2(16 + (i - 1) * 188, 76); f.BackgroundColor3 = PAL.card; f.BorderSizePixel = 0; f.Parent = pg
			UI.corner(f, 10); UI.stroke(f, PAL.goldDim, 1)
			UI.lbl(f, c[1], u2(160, 20), u2(12, 12), 13, PAL.emerald); UI.lbl(f, c[2], u2(160, 44), u2(12, 42), 11, PAL.text)
		end
		local status = UI.lbl(pg, "", u2(556, 18), u2(16, 246), 10, PAL.amber)
		local open = false

		local function place(side, it, price, qty, owner)
			local cfg = MemoryDB.config
			local tag = Util.glTag(it.key, it.g or 0, it.l or 0)
			if cfg.paper then
				cfg.paperBook = cfg.paperBook or {}
				table.insert(cfg.paperBook, { side = side, key = it.key, tag = tag, price = price, qty = qty })
				dirty.memory = true
				return true, "paper"
			end
			if not acquireTradeLock() then return false, "busy, try again" end
			local ran, ok, why = pcall(function()
				local pd = Util.getPData(); local ex = Util.getEx(pd)
				if not ex or ex.Paused or not ex.Available then return false, "exchange unavailable" end
				if (ex.SlotsUsed or 0) >= (ex.SlotCap or 3) then return false, "no free slot" end
				if qty > Util.getRemLimit(it.info, ex) then return false, "game limit" end
				local payload: any = { Side = side, ItemKey = it.key, Qty = qty, Price = price, _manual = (owner or "you") == "you" }
				local fee = 0
				if side == "sell" then
					if it.copyId then payload.CopyId = it.copyId; payload.Qty = 1 end
					fee = Util.getSellFee(it.info, payload.Qty, ex)
					if (tonumber(pd.gems) or 0) < fee then return false, "not enough gems for the fee" end
				else
					if (tonumber(pd.gems) or 0) < price * qty then return false, "not enough gems" end
					if it.info.Kind == "graded" then payload.MinGrade = it.g; payload.MinLevel = it.l end
				end
				local okP, sP, rP = pcall(function() return Rem.Place:InvokeServer(payload) end)
				if not (okP and sP and type(rP) == "table" and rP.OfferId) then return false, tostring(rP or sP) end
				if side == "sell" then Util.addFee(it.key, fee) end
				MemoryDB.config.manualOffers = MemoryDB.config.manualOffers or {}
				MemoryDB.config.manualOffers[rP.OfferId] = owner or "you"
				local row = Runtime.rowByTag[tag]
				local minutes = cfg.manualSession and cfg.manualSession.minutes or 60
				local need = qty / math.max(0.01, (row and row.churnPerHr or 0) * minutes / 60)
				cfg.odds = cfg.odds or {}; cfg.odds[rP.OfferId] = need <= 0.5 and "High" or need <= 1.5 and "Medium" or "Low"
				dirty.memory = true; flushJson("memory", true)
				return true, "placed"
			end)
			releaseTradeLock()
			if not ran then return false, tostring(ok) end
			return ok, why
		end

		local function startManual(A: any)
local UI, PAL, Util, cfg, Run = A.UI, A.PAL, A.Util, A.MemoryDB.config, A.Runtime
local u2 = UDim2.fromOffset
cfg.favs = cfg.favs or {}; cfg.triggers = cfg.triggers or {}

local gui = Instance.new("ScreenGui"); gui.Name = "APLManual"; gui.ResetOnSpawn = false
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling; gui.DisplayOrder = 50; gui.Parent = A.parent
local bg = Instance.new("Frame"); bg.BackgroundColor3 = PAL.black; bg.Active = true; bg.BorderSizePixel = 0; bg.Parent = gui
local scale = Instance.new("UIScale"); scale.Parent = bg
local stage = Instance.new("Frame"); stage.Size = u2(800, 380); stage.AnchorPoint = Vector2.new(0.5, 0.5)
stage.Position = UDim2.fromScale(0.5, 0.5); stage.BackgroundTransparency = 1; stage.Parent = bg
local function fit()
	local v = gui.AbsoluteSize; if v.X < 100 then return end
	local s = math.min(v.X / 800, v.Y / 380); scale.Scale = s; bg.Size = u2(v.X / s, v.Y / s)
end
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit); fit(); task.defer(fit)

local function box(p, x, y, w, h, col)
	local f = Instance.new("Frame"); f.Position = u2(x, y); f.Size = u2(w, h); f.BorderSizePixel = 0
	f.BackgroundColor3 = col or PAL.card; f.Parent = p; UI.corner(f, 8); return f
end
local function txt(p, t, x, y, w, h, size, col, align)
	local l = UI.lbl(p, t, u2(w, h), u2(x, y), size or 13, col or PAL.text, align); l.TextWrapped = true; return l
end
local function btn(p, t, x, y, w, h, col, cb)
	local b = UI.btn(p, t, u2(w, h), u2(x, y), col or PAL.cardHi, (col and col ~= PAL.cardHi) and PAL.black or PAL.text, cb)
	b.TextSize = 13; return b
end
local function input(p, x, y, w, value, hint)
	local t = Instance.new("TextBox"); t.Position = u2(x, y); t.Size = u2(w, 34); t.Text = tostring(value or "")
	t.PlaceholderText = hint or ""; t.ClearTextOnFocus = false; t.BackgroundColor3 = PAL.obsidian
	t.TextColor3 = PAL.text; t.TextSize = 14; t.Font = Enum.Font.GothamMedium; t.ClipsDescendants = true
	t.Parent = p; UI.corner(t, 8); UI.stroke(t, PAL.border, 1); return t
end
local function scroller(p, x, y, w, h)
	local s = Instance.new("ScrollingFrame"); s.Position = u2(x, y); s.Size = u2(w, h); s.BackgroundTransparency = 1
	s.BorderSizePixel = 0; s.ScrollBarThickness = 5; s.CanvasSize = u2(0, 0); s.Parent = p; return s
end
local function fmt(n) return Util.fmtCompact(math.floor(n or 0)) end
local function num(t) return math.floor(tonumber((t:gsub("[,%s]", ""))) or 0) end
local function state() local pd = Util.getPData(); return pd, Util.getEx(pd) end

local head = box(stage, 0, 0, 800, 40, PAL.obsidian)
local info = txt(head, "", 10, 0, 170, 40, 11, PAL.gold)
local body = Instance.new("Frame"); body.Position = u2(0, 46); body.Size = u2(800, 334); body.BackgroundTransparency = 1; body.Parent = stage
local page
local function new()
	if page then page:Destroy() end
	page = Instance.new("Frame"); page.Size = u2(800, 334); page.BackgroundTransparency = 1; page.Parent = body
	return page
end
-- runs f every `every` seconds while page p is on screen
local function live(p, every, f)
	task.spawn(function()
		while p.Parent and gui.Parent do
			task.wait(every)
			if p.Parent and bg.Visible then pcall(f) end
		end
	end)
end

local holdings = {}
local function loadHoldings()
	local _, ex = state()
	holdings = {}
	for _, e in ipairs(A.owned()) do
		local unit, qty = A.invAsk(e, ex)
		if qty > 0 then
			local tag = Util.glTag(e.key, e.g, e.l)
			local h = holdings[tag]
			if h then h.qty += qty else holdings[tag] = { qty = qty, unit = unit, e = e } end
		end
	end
end

local function change(tag)
	local st = A.MarketDB.stats[tag]
	local ev = Util.recent(st and st.movementEvents)
	if #ev < 2 then return 0 end
	local first = ev[math.max(1, #ev - 20)].c
	return first > 0 and (ev[#ev].c / first - 1) * 100 or 0
end

-- quick price: the current price if it still profits, else the nearest profitable one within tolerance
local function quick(it, side, qty)
	local r = Run.rowByTag[it.tag] or it.row or {}
	if it.live and os.time() - it.live.t < 20 then
		r = table.clone(r); r.market, r.ask, r.bid = it.live.market, it.live.ask, it.live.bid
	end
	local _, ex = state()
	local tax, fee, tol = Util.getTaxRate(ex), Util.getSellFee(it.info, qty, ex), (cfg.quickTol or 5) / 100
	if side == "buy" then
		local ask = (r.ask or 0) > 0 and r.ask or r.market or 0
		local exit = (r.sellPrice or 0) > 0 and r.sellPrice or r.market or 0
		local max = math.floor((exit * qty * (1 - tax) - fee) / qty)
		if ask > 0 and ask <= max then return ask end
		if max > 0 and max >= ask * (1 - tol) then return max end
		return nil, ask
	end
	local cur, cost = r.market or 0, Util.peekCost(it.key)
	if not cost then return cur > 0 and cur or nil, cur end
	local min = math.ceil((cost * qty + fee) / (qty * (1 - tax)))
	if cur >= min then return cur end
	if cur > 0 and min <= cur * (1 + tol) then return min end
	return nil, cur
end

local watchlist, stockPage, listPage
local filter, query = "All", ""

watchlist = function()
	local p = new()
	loadHoldings()
	local search = input(p, 0, 0, 260, query, "Search item")
	for i, f in ipairs({ "All", "Favorites", "Holdings", "Movers", "Ideas" }) do
		btn(p, f, 268 + (i - 1) * 107, 0, 101, 34, filter == f and PAL.gold or PAL.cardHi, function() filter = f; watchlist() end)
	end
	local list = scroller(p, 0, 40, 800, 294)
	local shown = {}
	local function build()
		list:ClearAllChildren(); table.clear(shown)
		local rows = {}
		for _, r in ipairs(Run.allMarketRows or {}) do
			local ok = query == "" or string.find(string.lower(r.name or r.key), string.lower(query), 1, true)
			local score = 0
			if filter == "Favorites" then ok = ok and cfg.favs[r.tag]
			elseif filter == "Holdings" then ok = ok and holdings[r.tag]
			elseif filter == "Movers" then score = math.abs(change(r.tag))
			elseif filter == "Ideas" then
				local ask = (r.ask or 0) > 0 and r.ask or r.market or 0
				score = ask > 0 and ((r.sellPrice or 0) - ask) / ask or 0
				ok = ok and score > 0.1
			end
			if ok then table.insert(rows, { r = r, score = score }) end
		end
		table.sort(rows, function(a, b)
			if a.score ~= b.score then return a.score > b.score end
			return tostring(a.r.name) < tostring(b.r.name)
		end)
		for i = 1, math.min(60, #rows) do
			local r = rows[i].r
			local info_ = Util.parseKey(r.key)
			if info_ then
				local y = (#shown) * 48
				local it = { key = r.key, tag = r.tag, name = r.name, g = r.g, l = r.l, info = info_, row = r }
				local b = btn(list, "", 0, y, 790, 44, PAL.card, function() stockPage(it) end)
				txt(b, (cfg.favs[r.tag] and "★ " or "") .. tostring(r.name), 12, 0, 330, 44, 14)
				local price = txt(b, "", 350, 0, 120, 44, 14, PAL.gold)
				local pct = txt(b, "", 480, 0, 90, 44, 13)
				local more = txt(b, "", 580, 0, 200, 44, 11, PAL.dim)
				table.insert(shown, { tag = r.tag, price = price, pct = pct, more = more })
			end
		end
		list.CanvasSize = u2(0, #shown * 48)
		if #shown == 0 then txt(list, "Nothing here yet.", 0, 30, 790, 30, 14, PAL.dim, Enum.TextXAlignment.Center) end
	end
	local function paint()
		for _, s in ipairs(shown) do
			local r, st = Run.rowByTag[s.tag] or {}, A.MarketDB.stats[s.tag] or {}
			local c = change(s.tag)
			s.price.Text = fmt(r.market or st.market)
			s.pct.Text = string.format("%+.1f%%", c); s.pct.TextColor3 = c >= 0 and PAL.emerald or PAL.crimson
			s.more.Text = "Supply " .. fmt(st.listed) .. (holdings[s.tag] and ("  •  You hold " .. holdings[s.tag].qty) or "")
		end
	end
	build(); paint()
	search.FocusLost:Connect(function() query = search.Text; build(); paint() end)
	live(p, 0.25, paint)
end

-- free one slot for manual trading: bot buys first (least filled); a bot sell only when asked
local function freeSlot(alsoSell)
	local _, ex = state()
	if cfg.paper or not ex or (ex.SlotsUsed or 0) < (ex.SlotCap or 3) then return true end -- paper mode never cancels real orders
	local pick, best
	-- your own open order already uses the reserved slot: only the Free a slot button takes another
	for _, o in ipairs(ex.Offers or {}) do if not alsoSell and Util.ownerOf(o.OfferId) == "you" then return false end end
	for _, o in ipairs(ex.Offers or {}) do
		if Util.ownerOf(o.OfferId) == "bot" and o.Status == "open" and (o.Side == "buy" or alsoSell) then
			local score = (o.Side == "buy" and 0 or 10) + (o.Filled or 0) / math.max(1, o.Qty)
			if not best or score < best then pick, best = o, score end
		end
	end
	if not pick then return false end
	A.cancel(pick.OfferId)
	return true
end

stockPage = function(it)
	local p = new()
	Run.reserveSlot = true
	loadHoldings()
	btn(p, "← List", 0, 0, 70, 32, nil, watchlist)
	local title = txt(p, "", 80, 0, 440, 32, 15, PAL.gold)
	local fav
	fav = btn(p, cfg.favs[it.tag] and "★" or "☆", 524, 0, 36, 32, nil, function()
		cfg.favs[it.tag] = not cfg.favs[it.tag] or nil; fav.Text = cfg.favs[it.tag] and "★" or "☆"; A.save()
	end)
	local holder = Instance.new("Frame"); holder.Position = u2(0, 38); holder.Size = u2(560, 250)
	holder.BackgroundTransparency = 1; holder.ClipsDescendants = true; holder.Parent = p
	holder.Destroying:Connect(function() if Util.chartStates then Util.chartStates[holder] = nil end end)
	local quote = txt(p, "", 0, 292, 560, 20, 12, PAL.dim)
	local status = txt(p, "", 0, 312, 560, 22, 12, PAL.amber)
	local side = box(p, 566, 0, 234, 334)
	txt(side, "Quantity", 8, 2, 100, 16, 10, PAL.dim); txt(side, "Your price", 122, 2, 100, 16, 10, PAL.dim)
	local qtyBox = input(side, 8, 18, 104, 1, "Qty")
	local priceBox = input(side, 122, 18, 104, "", "Price")
	local function qty(s)
		local q = math.max(1, num(qtyBox.Text))
		if s == "sell" then
			local h = holdings[it.tag]
			q = h and math.min(q, h.qty) or 0
			if h and h.e.copyId then q = 1 end
		end
		return q
	end
	local busy = false
	local function send(s, price)
		local q = qty(s)
		if busy then return end
		if q < 1 then status.Text = "You don't hold this item." return end
		if not price or price < 1 then status.Text = "Enter a price first." return end
		busy = true; status.Text = "Placing…"
		if not freeSlot(false) then status.Text = "Slots are full. Use Free a slot."; busy = false; return end
		local order = { key = it.key, g = it.g, l = it.l, info = it.info, copyId = s == "sell" and holdings[it.tag].e.copyId or nil }
		local ok, why = A.place(s, order, price, q)
		status.Text = ok and string.format("%s x%d @ %s: %s", string.upper(s), q, fmt(price), why) or tostring(why)
		if ok then loadHoldings() end
		busy = false
	end
	local quickBuy = btn(side, "", 8, 58, 106, 52, PAL.emerald, function()
		local price = quick(it, "buy", qty("buy"))
		if price then send("buy", price) else status.Text = "No profitable buy price close to the market." end
	end)
	local quickSell = btn(side, "", 120, 58, 106, 52, PAL.crimson, function()
		local q = qty("sell")
		local price = q > 0 and quick(it, "sell", q)
		if q < 1 then status.Text = "You don't hold this item."
		elseif price then send("sell", price)
		else status.Text = "Selling now loses money. Use Sell at market if you want to." end
	end)
	btn(side, "Limit buy", 8, 118, 106, 40, nil, function() send("buy", num(priceBox.Text)) end)
	btn(side, "Limit sell", 120, 118, 106, 40, nil, function() send("sell", num(priceBox.Text)) end)
	txt(side, "Or wait until the market reaches your price:", 8, 162, 218, 30, 10, PAL.dim)
	local function wait_(s)
		local target, q = num(priceBox.Text), qty(s)
		local st = A.MarketDB.stats[it.tag] or {}
		local now = s == "buy" and ((st.ask or 0) > 0 and st.ask or st.market) or st.market
		if target < 1 or q < 1 or not now then status.Text = "Need a price, a quantity and a known market price." return end
		table.insert(cfg.triggers, { side = s, key = it.key, tag = it.tag, g = it.g, l = it.l, qty = q, price = target,
			below = target < now, copyId = s == "sell" and holdings[it.tag].e.copyId or nil, t = os.time() })
		A.save(); status.Text = string.format("Waiting to %s when price %s %s", s, target < now and "falls to" or "rises to", fmt(target))
	end
	btn(side, "Wait → buy", 8, 194, 106, 40, PAL.gold, function() wait_("buy") end)
	btn(side, "Wait → sell", 120, 194, 106, 40, PAL.gold, function() wait_("sell") end)
	btn(side, "Sell at market (may lose)", 8, 242, 218, 36, nil, function()
		local r = Run.rowByTag[it.tag] or {}
		send("sell", r.market)
	end)
	btn(side, "Free a slot (cancels a bot order)", 8, 286, 218, 40, nil, function()
		status.Text = freeSlot(true) and "A slot is free. A cancelled sell may lose its fee." or "No bot order can be cancelled."
	end).TextSize = 11
	local back = 0
	local function refresh()
		local r, st = Run.rowByTag[it.tag] or it.row, A.MarketDB.stats[it.tag] or {}
		if it.live then r = table.clone(r); r.market, r.ask, r.bid = it.live.market, it.live.ask, it.live.bid end
		local c, h, cost = change(it.tag), holdings[it.tag], Util.peekCost(it.key)
		title.Text = string.format("%s   %s   %+.1f%%", tostring(it.name), fmt(r.market), c)
		quote.Text = string.format("Ask %s  •  Bid %s  •  Supply %s  •  Held %d  •  Your cost %s", fmt(r.ask), fmt(r.bid), fmt(st.listed), h and h.qty or 0, cost and fmt(cost) or "—")
		quote.Text ..= it.live and string.format("  •  read %ds ago", os.time() - it.live.t) or "  •  reading…"
		local b = quick(it, "buy", qty("buy"))
		local q = qty("sell")
		local s = q > 0 and quick(it, "sell", q)
		quickBuy.Text = "QUICK BUY\n" .. (b and fmt(b) or "no profit")
		quickSell.Text = "QUICK SELL\n" .. (s and fmt(s) or (q < 1 and "none held" or "no profit"))
		local okC, res = pcall(Util.candleChart, holder, it.tag, 496, 250, { zoom = 60, back = back, price = num(priceBox.Text) > 0 and num(priceBox.Text) or r.market, ema = true, info = it.info })
		if okC then back = res else status.Text = "Chart error: " .. tostring(res); warn("[APL] chart: " .. tostring(res)) end
	end
	-- a tap on a stock reserves the slot; only bot BUY orders are cancelled automatically
	task.spawn(function()
		if not freeSlot(false) then status.Text = "Slots are full. Tap Free a slot if you want one." end
	end)
	Util.backfill(A.MarketDB.stats[it.tag])
	it.live = nil
	task.defer(refresh); live(p, 0.5, refresh)
	-- live: ask again as soon as the last answer arrives (one at a time); back off only if the game refuses
	task.spawn(function()
		local retry = 2
		while p.Parent and gui.Parent do
			if not bg.Visible then
				task.wait(0.5)
				continue
			end
			local reading = Util.liveRead(it)
			if reading then
				retry = 2
				local old = it.live
				it.live = reading
				-- redraw at once when anything moved
				if p.Parent and (not old or old.market ~= reading.market or old.ask ~= reading.ask or old.bid ~= reading.bid or old.listed ~= reading.listed) then
					pcall(refresh)
				end
				task.wait() -- one frame, so the game does not freeze
			else
				task.wait(retry)
				retry = math.min(retry * 2, 20)
			end
		end
	end)
end

listPage = function(kind)
	local p = new()
	txt(p, kind, 0, 0, 300, 30, 16, PAL.gold)
	local list = scroller(p, 0, 36, 800, 298)
	local function fill()
		list:ClearAllChildren()
		local n = 0
		local function row(text, label, cb)
			local b = box(list, 0, n * 48, 790, 44)
			txt(b, text, 12, 0, 660, 44, 13)
			if label then btn(b, label, 690, 5, 92, 34, PAL.crimson, cb) end
			n += 1
		end
		if kind == "Positions" then
			loadHoldings()
			for tag, h in pairs(holdings) do
				local r = Run.rowByTag[tag] or {}
				local cost = Util.peekCost(h.e.key)
				row(string.format("%s  x%d   now %s   cost %s", h.e.info.Name, h.qty, fmt(r.market), cost and fmt(cost) or "—"), "Trade", function()
					stockPage({ key = h.e.key, tag = tag, name = h.e.info.Name, g = h.e.g, l = h.e.l, info = h.e.info, row = r })
				end)
			end
		elseif kind == "Orders" then
			local _, ex = state()
			for _, o in ipairs(ex and ex.Offers or {}) do
				if Util.ownerOf(o.OfferId) == "you" then
					row(string.format("%s %s  %d/%d @ %s  (%s)", string.upper(o.Side), o.ItemKey, o.Filled or 0, o.Qty, fmt(o.Price), o.Status), "Cancel", function() A.cancel(o.OfferId); task.wait(0.5); fill() end)
				end
			end
		elseif kind == "Waiting" then
			for i, t in ipairs(cfg.triggers) do
				row(string.format("%s %s x%d when price %s %s", string.upper(t.side), t.key, t.qty, t.below and "falls to" or "rises to", fmt(t.price)), "Remove", function() table.remove(cfg.triggers, i); A.save(); fill() end)
			end
		else
			local ledger = A.LearningDB.ledger or {}
			for i = #ledger, math.max(1, #ledger - 29), -1 do
				local e = ledger[i]
				row(string.format("%s   %s   net %s", os.date("%m-%d %H:%M", e.ts), tostring(e.name or e.key), fmt(e.net)))
			end
		end
		if n == 0 then txt(list, "Nothing here yet.", 0, 30, 790, 30, 14, PAL.dim, Enum.TextXAlignment.Center) end
		list.CanvasSize = u2(0, n * 48)
	end
	if kind == "Orders" then btn(p, "Collect", 690, 0, 100, 32, PAL.emerald, function() A.collect(); fill() end) end
	fill(); live(p, 5, fill)
end

local function close()
	Run.reserveSlot = false
	A.save(); gui:Destroy(); A.onExit()
end
btn(head, "Watchlist", 184, 4, 86, 32, nil, function() watchlist() end)
for i, k in ipairs({ "Positions", "Orders", "Waiting", "History" }) do
	btn(head, k, 274 + (i - 1) * 84, 4, 80, 32, nil, function() listPage(k) end)
end
btn(head, "STOP", 618, 4, 60, 32, PAL.crimson, function() Util.stopAll() end)
btn(head, "–", 682, 4, 36, 32, nil, function()
	bg.Visible = false
	local pill
	pill = UI.btn(gui, "APL TRADE ▲", u2(130, 36), UDim2.new(1, -140, 0.5, -18), PAL.gold, PAL.black, function() bg.Visible = true; pill:Destroy() end)
end)
btn(head, "Exit", 722, 4, 72, 32, PAL.crimson, close)

task.spawn(function()
	while gui.Parent and A.isActive() do
		local pd, ex = state()
		info.Text = string.format("💎 %s   slots %d/%d", fmt(pd and tonumber(pd.gems) or 0), ex and ex.SlotsUsed or 0, ex and ex.SlotCap or 3)
		task.wait(1)
	end
	Run.reserveSlot = false; gui:Destroy()
end)
watchlist()
end

		Util.placeOrder = place
		task.spawn(function()
			while isActive() do
				task.wait(2)
				local list = MemoryDB.config.triggers or {}
				for _, t in ipairs(table.clone(list)) do
					local at = table.find(list, t)
					if not at or Runtime.stopped then continue end
					if os.time() - t.t > 86400 then table.remove(list, at); dirty.memory = true; continue end
					local st = MarketDB.stats[t.tag]
					if not st or os.time() - (st.updatedAt or 0) > 120 then continue end -- never fire on an old price
					local now = t.side == "buy" and (st.ask or 0) > 0 and st.ask or st.market
					if not now or now <= 0 then continue end
					if (t.below and now <= t.price) or (not t.below and now >= t.price) then
						local info = Util.parseKey(t.key)
						if not info then continue end
						table.remove(list, at) -- remove first so it cannot fire twice
						local ok, why = place(t.side, { key = t.key, g = t.g, l = t.l, info = info, copyId = t.copyId }, now, t.qty)
						if not ok and (why == "busy, try again" or why == "no free slot") then table.insert(list, t) end
						pushDecision(string.format("Waiting %s %s: %s", t.side, t.key, tostring(why)), ok and PAL.emerald or PAL.amber)
						dirty.memory = true; flushJson("memory", true)
					end
				end
			end
		end)
		local function enter()
			if open then return end
			status.Text = "Loading…"
			local ok, err = pcall(function()
				startManual({
					UI = UI, PAL = PAL, Util = Util, MarketDB = MarketDB, MemoryDB = MemoryDB, LearningDB = LearningDB, Runtime = Runtime,
					parent = gui.Parent, isActive = isActive, owned = getOwnedSellables, invAsk = computeInvAskPrice, place = place,
					collect = function() collectAndProcessOffers() end,
					cancel = function(id) pcall(function() Rem.Cancel:InvokeServer(id) end); collectAndProcessOffers() end,
					notify = sendDiscordAlert,
					save = function() dirty.memory = true; flushJson("memory", true) end,
					onExit = function() open = false; gui.Enabled = true; triggerUiRefresh() end,
				})
			end)
			if ok then open = true; status.Text = ""; gui.Enabled = false
			else Runtime.manualMode = false; status.Text = "Could not load: " .. tostring(err) end
		end

		UI.btn(pg, "OPEN TRADING  →", u2(556, 48), u2(16, 192), PAL.emerald, PAL.black, enter)
	end

	do -- [APP SHELL] bottom bar, Home, Slots, More, trade sheet, full chart
		local rgb = Color3.fromRGB
		local function box(p, x, y, w, h, col, r)
			local f = Instance.new("Frame"); f.Position = u2(x, y); f.Size = u2(w, h); f.BorderSizePixel = 0
			f.BackgroundColor3 = col or PAL.card; f.Parent = p; UI.corner(f, r or 10); return f
		end
		local function lbl(p, t, x, y, w, h, s, col, al)
			local l = UI.lbl(p, t, u2(w, h), u2(x, y), s, col or PAL.text, al); l.TextWrapped = true; return l
		end
		local function btn(p, t, x, y, w, h, col, cb)
			local b = UI.btn(p, t, u2(w, h), u2(x, y), col or PAL.cardHi, col == PAL.gold and PAL.black or PAL.text, cb); b.TextSize = 12; return b
		end
		local function input(p, x, y, w)
			local t = Instance.new("TextBox"); t.Position = u2(x, y); t.Size = u2(w, 30); t.BackgroundColor3 = PAL.black; t.TextColor3 = PAL.text
			t.Font = Enum.Font.GothamMedium; t.TextSize = 13; t.ClearTextOnFocus = false; t.Parent = p; UI.corner(t, 8); UI.stroke(t, PAL.border, 1); return t
		end
		local function dots(p, cx, cy, rad, n, from, sweep, size, colorAt)
			for i = 1, n do
				local a = from + sweep * (i - 1) / n
				box(p, cx + math.cos(a) * rad - size / 2, cy + math.sin(a) * rad - size / 2, size, size, colorAt(i), size)
			end
		end

		function Util.hold(b: TextButton, cb: () -> ())
			local token = 0
			local fill = Instance.new("Frame"); fill.Size = UDim2.new(0, 0, 0, 6); fill.Position = UDim2.new(0, 0, 1, -6)
			fill.BackgroundColor3 = PAL.text; fill.BorderSizePixel = 0; fill.Parent = b
			local function press(i) return i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 end
			local function stop() token += 1; UI.tw(fill, 0.05, { Size = UDim2.new(0, 0, 0, 6) }) end
			b.InputBegan:Connect(function(i)
				if not press(i) then return end
				token += 1; local mine = token
				UI.tw(fill, 1, { Size = UDim2.new(1, 0, 0, 6) })
				task.delay(1, function() if token == mine and b.Parent then stop(); cb() end end)
			end)
			b.InputEnded:Connect(function(i) if press(i) then stop() end end)
		end

		local sheet: Frame? = nil
		local full: Frame? = nil
		function Util.tradeSheet(tag: string, startSide: string?)
			local r = Runtime.rowByTag[tag]; local info = r and Util.parseKey(r.key)
			if not info then return end
			if sheet then sheet:Destroy() end
			local s = box(win, 0, 0, 600, 300, PAL.obsidian); sheet = s
			s.AnchorPoint = Vector2.new(0.5, 1); s.Position = UDim2.new(0.5, 0, 1, 310); s.ZIndex = 40; s.Active = true; UI.stroke(s, PAL.goldDim, 1.5)
			UI.tw(s, 0.25, { Position = UDim2.new(0.5, 0, 1, -4) })
			local ex = Util.getEx(Util.getPData())
			local owned, ownedQty = nil, 0
			for _, e in ipairs(getOwnedSellables()) do
				if e.key == r.key and e.g == r.g and e.l == r.l then owned = e; local _, q = computeInvAskPrice(e, ex); ownedQty = q break end
			end
			lbl(s, r.name, 12, 6, 500, 26, 15, PAL.gold); btn(s, "✕", 556, 6, 34, 28, nil, function() s:Destroy() end)
			local side = "buy"
			local buyB, sellB, render, preset
			buyB = btn(s, "BUY", 12, 40, 90, 30, nil, function() side = "buy"; preset(false) end)
			sellB = btn(s, "SELL", 106, 40, 90, 30, nil, function() side = "sell"; preset(false) end)
			lbl(s, "Price                              Qty", 12, 72, 190, 12, 9, PAL.dim)
			local price, qty = input(s, 12, 86, 118), input(s, 136, 86, 60)
			btn(s, "Fast", 12, 122, 90, 28, nil, function() preset(true) end)
			btn(s, "Balanced", 106, 122, 90, 28, nil, function() preset(false) end)
			local conf = r.confidence or 0
			dots(s, 300, 112, 58, 21, math.pi, math.pi * 21 / 20, 8, function(i) return (i - 1) * 5 < conf and PAL.gold or PAL.cardHi end)
			lbl(s, conf .. "%", 260, 82, 80, 30, 20, PAL.text, Enum.TextXAlignment.Center)
			lbl(s, "confidence", 260, 108, 80, 14, 9, PAL.dim, Enum.TextXAlignment.Center)
			lbl(s, r.blockReason or "Passes the bot's buy filters.", 215, 126, 172, 44, 10, PAL.dim, Enum.TextXAlignment.Center)
			local msg = lbl(s, "", 400, 40, 188, 126, 12, PAL.amber)
			local bar = box(s, 12, 182, 576, 22, PAL.black, 6); bar.ClipsDescendants = true
			local legend = lbl(s, "", 12, 208, 576, 30, 11)
			preset = function(fast)
				local ask, bid, mkt = r.ask or 0, r.bid or 0, r.market or 0
				local a, b = ask > 0 and ask or mkt, bid > 0 and bid or math.floor(mkt * 0.95)
				local p = side == "buy" and (fast and a or math.floor((a + b) / 2)) or (fast and b or math.floor((a + b) / 2))
				price.Text = tostring(p); qty.Text = tostring(side == "sell" and ownedQty or 1); render()
			end
			render = function()
				local p, q = tonumber(price.Text) or 0, math.floor(tonumber(qty.Text) or 0)
				buyB.BackgroundColor3 = side == "buy" and PAL.emerald or PAL.cardHi
				sellB.BackgroundColor3 = side == "sell" and PAL.crimson or PAL.cardHi
				local exit = (r.sellPrice or 0) > 0 and r.sellPrice or r.market or 0
				local rev = (side == "buy" and exit or p) * q
				local cost = (side == "buy" and p or Util.peekCost(r.key) or 0) * q
				local tax, fee = math.floor(rev * Util.getTaxRate(ex)), Util.getSellFee(info, math.max(1, q), ex)
				local keep = rev - cost - tax - fee
				bar:ClearAllChildren()
				local total, x = math.max(1, rev, cost + tax + fee), 0
				for _, seg in ipairs({ { cost, PAL.goldDim }, { tax, PAL.crimson }, { fee, PAL.amber }, { math.max(0, keep), PAL.emerald } }) do
					local w = 576 * seg[1] / total; box(bar, x, 0, w, 22, seg[2], 0); x += w
				end
				legend.Text = string.format("Cost %s  ·  Tax %s  ·  Fee %s  ·  You keep %s%s", Util.fmtCompact(cost), Util.fmtCompact(tax),
					Util.fmtCompact(fee), Util.fmtCompact(keep), side == "buy" and "  (if it resells near the estimate)" or "")
				msg.Text = side == "sell" and ("You own " .. ownedQty) or "Orders here are yours: the bot leaves them alone."
			end
			price.FocusLost:Connect(function() render() end); qty.FocusLost:Connect(function() render() end)
			Util.hold(btn(s, "HOLD TO CONFIRM", 12, 248, 576, 42, PAL.gold, nil), function()
				local p, q = math.floor(tonumber(price.Text) or 0), math.floor(tonumber(qty.Text) or 0)
				if p < 1 or q < 1 then msg.Text = "Enter a price and quantity." return end
				if side == "sell" and (not owned or q > ownedQty) then msg.Text = "You don't own that many." return end
				local ok, why = Util.placeOrder(side, { key = r.key, info = info, g = r.g, l = r.l, copyId = side == "sell" and owned.copyId or nil }, p, q)
				if not ok and why == "no free slot" then
					Util.queueOrder(side, { key = r.key, g = r.g, l = r.l, copyId = side == "sell" and owned.copyId or nil }, p, q); msg.Text = "Queued until a slot is free."
				else msg.Text = ok and (why == "paper" and "PAPER order, no gems used." or "Order placed. See Slots.") or ("Not placed: " .. tostring(why)) end
			end)
			Util.hold(btn(s, "Hold: sell ladder ×3", 400, 132, 188, 36, nil, nil), function()
				local p, q = math.floor(tonumber(price.Text) or 0), math.floor(tonumber(qty.Text) or 0)
				if side ~= "sell" or not owned or owned.copyId or p < 1 or q < 3 or q > ownedQty then msg.Text = "Ladder: choose SELL with 3+ of a stackable item." return end
				for i = 1, 3 do
					local part = i < 3 and q // 3 or q - 2 * (q // 3)
					local at = math.floor(p * (1 + (i - 1) * 0.05))
					local it = { key = r.key, info = info, g = r.g, l = r.l }
					local ok, why = Util.placeOrder("sell", it, at, part)
					if not ok and (why == "no free slot" or why == "busy, try again") then Util.queueOrder("sell", it, at, part) end
					task.wait(0.7)
				end
				msg.Text = "Ladder sent. Check Slots; extras are queued."
			end)
			side = startSide or "buy"; preset(false)
		end

		function Util.fullChart(tag: string)
			local cover = box(win, 0, 0, 0, 0, PAL.black, 0); cover.Size = UDim2.fromScale(1, 1); cover.ZIndex = 30; cover.Active = true
			local f = box(cover, 0, 0, 600, 400, PAL.black); f.AnchorPoint = Vector2.new(0.5, 0.5); f.Position = UDim2.fromScale(0.5, 0.5); f.ZIndex = 30; f.Active = true
			if full then full:Destroy() end; full = cover
			local r = Runtime.rowByTag[tag]
			lbl(f, r and r.name or tag, 10, 4, 300, 28, 15, PAL.gold)
			local info = lbl(f, "Tap a candle for prices", 10, 376, 580, 20, 11, PAL.dim)
			btn(f, "BUY", 440, 4, 52, 28, PAL.gold, function() Util.tradeSheet(tag, "buy") end)
			btn(f, "SELL", 498, 4, 52, 28, PAL.gold, function() Util.tradeSheet(tag, "sell") end)
			btn(f, "✕", 556, 4, 34, 28, nil, function() cover:Destroy() end)
			local holder = box(f, 8, 46, 584, 324); holder.BackgroundTransparency = 1
			if r then
				local have = 0
				local ex = Util.getEx(Util.getPData())
				for _, e in ipairs(getOwnedSellables()) do if e.key == r.key and e.g == r.g and e.l == r.l then local _, q = computeInvAskPrice(e, ex); have = q break end end
				local best, most = "?", 0
				local hours = {}
				for _, h in ipairs(MarketDB.stats[tag] and MarketDB.stats[tag].hourlyBars or {}) do
					local key = os.date("%H", h.t); hours[key] = (hours[key] or 0) + (h.n or 0)
					if hours[key] > most then best, most = key, hours[key] end
				end
				local cost = Util.peekCost(r.key)
				lbl(f, string.format("Own %d · Paid %s · RSI %d · Busiest %s:00 · %s", have, cost and Util.fmtCompact(cost) or "-",
					r.ind and r.ind.rsi or 50, best, r.blockReason or "passes buy filters"), 10, 30, 580, 14, 10, PAL.dim)
				local at = input(f, 236, 2, 94); at.PlaceholderText = "Alert price"; at.Text = ""
				btn(f, "🔔 Alert", 336, 2, 96, 28, nil, function()
					local v = tonumber(at.Text)
					if v then MemoryDB.config.alerts = MemoryDB.config.alerts or {}; MemoryDB.config.alerts[tag] = v; dirty.memory = true; info.Text = "Alert set: ask at or below " .. v end
				end)
			end
			task.spawn(function()
				while f.Parent do Util.candleChart(holder, tag, 516, 320, { zoom = 60, back = 0, ema = true, sr = true, bb = true, info = info }); task.wait(2) end
			end)
		end

		local home, slots, more = tabPages["🏠 HOME"], tabPages["🎰 SLOTS"], (tabPages["☰ MORE"] or Instance.new("Frame"))
		lbl(home, "Balance", 6, 4, 100, 14, 10, PAL.dim); lbl(home, "Today", 230, 4, 100, 14, 10, PAL.dim)
		local balL, dayL = lbl(home, "--", 6, 18, 220, 34, 28, PAL.gold), lbl(home, "--", 230, 18, 200, 34, 28)
		local themes = { gold = "black", black = "contrast", contrast = "gold" }
		local themeB
		themeB = btn(home, "Theme: " .. (MemoryDB.config.theme or "gold"), 450, 8, 132, 26, nil, function()
			MemoryDB.config.theme = themes[MemoryDB.config.theme or "gold"]; dirty.memory = true; flushJson("memory", true)
			themeB.Text = MemoryDB.config.theme .. ": restart to apply"
		end)
		local area = box(home, 0, 56, 588, 344); area.BackgroundTransparency = 1
		local shown, homeSig = 0, ""
		local function drawHome()
			local pd = Util.getPData(); local ex = Util.getEx(pd)
			local gems = tonumber(pd and pd.gems) or 0
			shown = math.abs(gems - shown) < 10 and gems or shown + (gems - shown) * 0.6
			balL.Text = Util.fmtCompact(math.floor(shown))
			local daily = LearningDB.daily or {}
			local today = daily[os.date("%Y-%m-%d")] or 0
			dayL.Text = (today >= 0 and "+" or "") .. Util.fmtCompact(today); dayL.TextColor3 = today >= 0 and PAL.emerald or PAL.crimson
			local used, cap = ex and ex.SlotsUsed or 0, ex and ex.SlotCap or 3
			local curve, total = Util.recent(MemoryDB.equityCurve, "ts"), LearningDB.totals.realizedNet or 0
			local sig = table.concat({ used, cap, total, #curve, curve[#curve] and curve[#curve].ts or 0 }, "|")
			if sig == homeSig then return end
			homeSig = sig; area:ClearAllChildren()
			for i, c in ipairs({ { "Open orders", used }, { "Free slots", math.max(0, cap - used) }, { "All-time profit", Util.fmtCompact(total) } }) do
				local k = box(area, (i - 1) * 198, 0, 192, 46); lbl(k, c[1], 10, 4, 170, 14, 9, PAL.dim); lbl(k, tostring(c[2]), 10, 18, 170, 24, 18)
			end
			local eq = box(area, 0, 52, 588, 98); lbl(eq, "Equity", 10, 4, 100, 14, 10, PAL.dim)
			local lo, hi = math.huge, 0
			for _, e in ipairs(curve) do lo = math.min(lo, e.eq); hi = math.max(hi, e.eq) end
			if #curve > 1 then
				local room = math.max(1, (hi - lo) * 0.12); lo -= room; hi += room
				local pool = UI.linePool(eq, #curve - 1, 3)
				for i = 1, #curve - 1 do
					UI.setLine(pool[i], 12 + 564 * (i - 1) / (#curve - 1), 20 + 68 * (hi - curve[i].eq) / (hi - lo),
						12 + 564 * i / (#curve - 1), 20 + 68 * (hi - curve[i + 1].eq) / (hi - lo), PAL.gold, 2)
				end
			end
			local best, worst
			for key, p in pairs(LearningDB.itemPerf or {}) do
				local v = p.totalNet or 0
				if v > 0 and (not best or v > best[2]) then best = { key, v } end
				if v < 0 and (not worst or v < worst[2]) then worst = { key, v } end
			end
			local function itemCard(i, title, pick, col)
				local k = box(area, (i - 1) * 297, 154, 291, 40)
				local inf = pick and Util.parseKey(pick[1])
				lbl(k, title, 10, 2, 100, 14, 9, PAL.dim)
				lbl(k, pick and string.format("%s  %s", inf and inf.Name or pick[1], Util.fmtCompact(pick[2])) or "None yet", 10, 16, 272, 22, 13, col)
			end
			itemCard(1, "Best item", best, PAL.emerald); itemCard(2, "Worst item", worst, PAL.crimson)
			local d = box(area, 0, 198, 291, 140); lbl(d, "Gems tied up", 10, 4, 120, 14, 10, PAL.dim)
			local parts, sum = {}, 0
			for key, lots in pairs(LearningDB.costLots or {}) do
				local v = 0; for _, lot in ipairs(lots) do v += lot.qty * lot.price end
				if v > 0 then local inf = Util.parseKey(key); table.insert(parts, { n = inf and inf.Name or key, v = v }); sum += v end
			end
			table.sort(parts, function(a, b) return a.v > b.v end)
			local cols = { PAL.gold, PAL.emerald, PAL.cyan, PAL.purple, PAL.amber, PAL.crimson }
			dots(d, 64, 80, 44, 36, -math.pi / 2, math.pi * 2, 9, function(i)
				local at, acc = (i - 0.5) / 36 * sum, 0
				for j, p in ipairs(parts) do acc += p.v; if acc >= at then return cols[(j - 1) % #cols + 1] end end
				return PAL.cardHi
			end)
			for j = 1, math.min(5, #parts) do lbl(d, string.format("%s  %d%%", parts[j].n, parts[j].v / sum * 100), 126, 2 + j * 22, 158, 20, 10, cols[j]) end
			local cal = box(area, 297, 198, 291, 140); lbl(cal, "Last 14 days", 10, 4, 120, 14, 10, PAL.dim)
			for i = 0, 13 do
				local t = os.time() - (13 - i) * 86400
				local v = daily[os.date("%Y-%m-%d", t)]
				local q = box(cal, 10 + (i % 7) * 39, 28 + (i // 7) * 52, 35, 46, (not v) and PAL.cardHi or v >= 0 and PAL.emerald or PAL.crimson, 6)
				lbl(q, os.date("%d", t), 0, 0, 35, 46, 12, v and PAL.black or PAL.dim, Enum.TextXAlignment.Center)
			end
		end

		local list = Instance.new("ScrollingFrame"); list.Size = u2(588, 400); list.BackgroundTransparency = 1; list.BorderSizePixel = 0; list.ScrollBarThickness = 4; list.Parent = slots
		local slotSig, timers = "", {}
		local function drawSlots()
			local ex = Util.getEx(Util.getPData())
			local offers = ex and ex.Offers or {}
			local cap = math.max(ex and ex.SlotCap or 3, #offers)
			local sig = tostring(cap) .. "q" .. #(MemoryDB.config.queue or {}) .. "p" .. #(MemoryDB.config.paperBook or {})
			for _, o in ipairs(offers) do sig ..= "|" .. o.OfferId .. (o.Filled or 0) .. tostring(o.Status) end
			if sig ~= slotSig then
				slotSig = sig; list:ClearAllChildren(); timers = {}
				for i = 1, cap do
					local o = offers[i]
					local c = box(list, ((i - 1) % 3) * 196, ((i - 1) // 3) * 204, 190, 198)
					UI.stroke(c, o and PAL.goldDim or PAL.border, 1)
					if not o then
						lbl(c, "Empty slot", 0, 60, 190, 20, 13, PAL.dim, Enum.TextXAlignment.Center)
						btn(c, "+ Find a trade", 30, 92, 130, 34, nil, function() switchTab("📉 CHARTS") end)
						continue
					end
					local inf = Util.parseKey(o.ItemKey)
					local done = (o.Filled or 0) / math.max(1, o.Qty)
					lbl(c, (o.Side == "buy" and "BUY " or "SELL ") .. (inf and inf.Name or o.ItemKey), 8, 4, 174, 18, 12, o.Side == "buy" and PAL.emerald or PAL.crimson)
					dots(c, 95, 68, 40, 24, -math.pi / 2, math.pi * 2, 8, function(n) return n <= done * 24 and PAL.gold or PAL.cardHi end)
					lbl(c, math.floor(done * 100) .. "%", 55, 58, 80, 20, 15, PAL.text, Enum.TextXAlignment.Center)
					lbl(c, string.format("%d/%d @ %s", o.Filled or 0, o.Qty, Util.fmtCompact(o.Price)), 8, 114, 174, 14, 10, PAL.text, Enum.TextXAlignment.Center)
					timers[o.OfferId] = lbl(c, "", 8, 128, 174, 14, 10, PAL.dim, Enum.TextXAlignment.Center)
					local stage = o.Status == "closed" and 3 or done > 0 and 2 or 1
					local lastDot
					for n, name in ipairs({ "Placed", "Partial", "Filled", "Collected" }) do
						local lit = n <= stage and PAL.gold or PAL.cardHi
						if n > 1 then box(c, 30 + (n - 2) * 46, 149, 37, 2, lit, 0) end
						lastDot = box(c, 20 + (n - 1) * 46, 145, 10, 10, lit, 5)
						lbl(c, name, 2 + (n - 1) * 46, 156, 46, 12, 8, PAL.dim, Enum.TextXAlignment.Center)
					end
					local dot = lastDot
					Util.icon(c, o.ItemKey, 10, 28, 28)
					btn(c, o.Status == "closed" and "Collect" or "Cancel", 45, 171, 100, 22, nil, function()
						if o.Status ~= "closed" then pcall(function() Rem.Cancel:InvokeServer(o.OfferId) end)
						else dot.BackgroundColor3 = PAL.gold; task.wait(0.8) end
						collectAndProcessOffers()
					end)
				end
				local n = cap
				for _, src in ipairs({ { "QUEUED", MemoryDB.config.queue }, { "PAPER", MemoryDB.config.paperBook } }) do
					for _, q in ipairs(src[2] or {}) do
						local c = box(list, (n % 3) * 196, (n // 3) * 204, 190, 198); UI.stroke(c, PAL.border, 1)
						local inf = Util.parseKey(q.key)
						lbl(c, src[1] .. " · " .. string.upper(q.side), 8, 8, 174, 18, 12, PAL.gold, Enum.TextXAlignment.Center)
						Util.icon(c, q.key, 77, 36, 36)
						lbl(c, string.format("%s\n%d @ %s", inf and inf.Name or q.key, q.qty, Util.fmtCompact(q.price)), 8, 82, 174, 44, 12, PAL.text, Enum.TextXAlignment.Center)
						btn(c, "Remove", 45, 160, 100, 26, nil, function()
							local at = table.find(src[2], q)
							if at then table.remove(src[2], at); dirty.memory = true end
						end)
						n += 1
					end
				end
				list.CanvasSize = u2(0, math.ceil(n / 3) * 204)
			end
			for id, t in pairs(timers) do
				local pos = MemoryDB.activePositions[id]
				if pos then
					local age = math.max(0, (Util.nowMs() - (pos.activeAtMs or pos.createdAtMs or 0)) / 1000)
					local left = (pos.predSellSec or 0) - age
					t.Text = left > 0 and ("est. " .. Util.fmtHMS(left) .. " left") or (Util.fmtHMS(age) .. " waiting")
				else t.Text = "your own order" end
			end
		end

		local others = { "🎨 CHART HUB", "🧺 SUPPLY", "⚡ SWEEP", "🧰 TOOLS", "🗺️ HEATMAP", "🎛️ CONTROLS", "📊 DASHBOARD", "📈 ACTIVITY", "🔍 MARKET", "⚡ TRADES", "🎒 SELL BAG", "🛡️ RARITIES", "📜 LEARNED", "📘 HELP" }
		for i, tn in ipairs(others) do
			local b = btn(more, tn, 6 + ((i - 1) % 3) * 194, 4 + ((i - 1) // 3) * 79, 188, 73, nil, function() switchTab(tn) end)
			b.TextSize = 14; UI.stroke(b, PAL.border, 1)
		end

		local function extras()
			local cfg = MemoryDB.config
			local function save() dirty.memory = true; flushJson("memory", true) end
			local function summary(back: number?) local day = os.date("%Y-%m-%d", os.time() - (back or 0) * 86400); sendDiscordAlert("Daily summary " .. day, string.format("Day: %s\nAll-time: %s\nFees: %s", Util.fmtCompact((LearningDB.daily or {})[day] or 0),
				Util.fmtCompact(LearningDB.totals.realizedNet or 0), Util.fmtCompact(LearningDB.totals.feesPaid or 0))) end

			local tools, heat = tabPages["🧰 TOOLS"], tabPages["🗺️ HEATMAP"]
			local out = Instance.new("ScrollingFrame"); out.Size = u2(388, 360); out.Position = u2(198, 0); out.BackgroundTransparency = 1
			out.BorderSizePixel = 0; out.ScrollBarThickness = 4; out.Parent = tools
			local function report(title, lines)
				out:ClearAllChildren(); lbl(out, title, 4, 0, 370, 22, 15, PAL.gold)
				for i, t in ipairs(lines) do lbl(out, t, 4, i * 30 - 4, 374, 28, 11) end
				out.CanvasSize = u2(0, #lines * 30 + 30)
			end
			for i, p in ipairs({ { "Safe", "SAFE", 15 }, { "Steady", "STEADY_FAST", 25 }, { "Bold", "OVERDRIVE", 40 } }) do
				btn(tools, p[1], 6 + (i - 1) * 63, 0, 60, 32, nil, function()
					cfg.mode, cfg.maxItemPct = p[2], p[3]; save()
					report("Preset: " .. p[1], { "Mode " .. p[2], "Max " .. p[3] .. "% of gems in one item" })
				end)
			end
			lbl(tools, "Loss limit (0=2%)", 6, 40, 90, 30, 10, PAL.dim)
			local lim = input(tools, 98, 40, 92); lim.Text = tostring(cfg.lossLimit or 0)
			lim.FocusLost:Connect(function() cfg.lossLimit = math.max(0, math.floor(tonumber(lim.Text) or 0)); lim.Text = tostring(cfg.lossLimit); save() end)
			local paperB
			paperB = btn(tools, "Paper trading: " .. (cfg.paper and "ON" or "OFF"), 6, 80, 184, 32, nil, function()
				cfg.paper = not cfg.paper; save(); paperB.Text = "Paper trading: " .. (cfg.paper and "ON" or "OFF")
				report("Paper trading", { "No real orders are placed by anything while this is on.", "The bot waits; your orders and strategies are simulated or logged." })
			end)
			local function flipView()
				report("One-tap Flip", {})
				local n, ex = 0, Util.getEx(Util.getPData())
				local owned = getOwnedSellables()
				for key, lots in pairs(LearningDB.costLots or {}) do
					local entry; for _, e in ipairs(owned) do if e.key == key then entry = e break end end
					local lot = (function() for _, l in ipairs(lots or {}) do if l.own ~= "supply" and l.own ~= "sweep" and l.own ~= "ultra" and l.own ~= "bot" then return l end end return nil end)()
					if entry and lot then
						local _, have = computeInvAskPrice(entry, ex)
						local qty = math.min(lot.qty, have)
						if qty > 0 then
							local r = Runtime.rowByTag[Util.glTag(key, entry.g, entry.l)]
							local price = math.max(math.ceil(Util.calcBreakeven(lot.price, qty, entry.info, ex)), r and (r.ask or 0) - 1 or 0)
							lbl(out, string.format("%s ×%d  paid %s → list %s", entry.info.Name, qty, Util.fmtCompact(lot.price), Util.fmtCompact(price)), 4, 26 + n * 36, 274, 32, 11)
							Util.hold(btn(out, "Hold: Flip", 284, 26 + n * 36, 92, 30, PAL.gold, nil), function()
								local ok, why = Util.placeOrder("sell", { key = key, info = entry.info, g = entry.g, l = entry.l, copyId = entry.copyId }, price, qty)
								report("Flip", { ok and (why == "paper" and "Paper order saved." or "Listed.") or ("Not listed: " .. tostring(why)) })
							end)
							n += 1
						end
					end
				end
				if n == 0 then lbl(out, "No bought stock waiting to be sold.", 4, 30, 370, 30, 12, PAL.dim) end
				out.CanvasSize = u2(0, 40 + n * 36)
			end
			btn(tools, "One-tap Flip", 6, 116, 184, 32, PAL.gold, flipView)
			btn(tools, "Leaving checklist", 6, 152, 184, 32, nil, function()
				local ex = Util.getEx(Util.getPData())
				local lines, buys, gems = {}, 0, 0
				for _, o in ipairs(ex and ex.Offers or {}) do
					local left = o.Qty - (o.Filled or 0)
					if o.Side == "buy" then buys += 1; gems += left * o.Price
					else
						local cost, info = Util.peekCost(o.ItemKey), Util.parseKey(o.ItemKey)
						if cost and info and o.Price < Util.calcBreakeven(cost, left, info, ex) then table.insert(lines, "⚠ Selling below break-even: " .. info.Name) end
					end
				end
				table.insert(lines, 1, string.format("%d open buys holding %s gems", buys, Util.fmtCompact(gems)))
				table.insert(lines, #(cfg.queue or {}) .. " queued orders will NOT run while you are away")
				table.insert(lines, "Nothing gets repriced after you close the game.")
				report("Before you leave", lines)
			end)
			btn(tools, "Opportunities", 6, 188, 184, 32, nil, function()
				local ex = Util.getEx(Util.getPData()); local tax, found = Util.getTaxRate(ex), {}
				for _, r in ipairs(Runtime.allMarketRows or {}) do
					local ev = MarketDB.stats[r.tag] and MarketDB.stats[r.tag].movementEvents or {}
					local lo, hi = math.huge, 0
					for _, c in ipairs(ev) do if c.c > 0 then lo = math.min(lo, c.c); hi = math.max(hi, c.c) end end
					if hi > 0 then
						local edge = (hi * (1 - tax) - lo) / lo * 100
						if edge > 0 then table.insert(found, { r.name, edge }) end
					end
				end
				table.sort(found, function(a, b) return a[2] > b[2] end)
				local lines = {}
				for i = 1, math.min(12, #found) do lines[i] = string.format("%s: past swing cleared tax by %.0f%% (before flat fee)", found[i][1], found[i][2]) end
				report("Items that swung past the tax", #lines > 0 and lines or { "None in the saved history." })
			end)
			btn(tools, "Scoreboard", 6, 224, 184, 32, nil, function()
				local lines = {}
				for name, v in pairs(LearningDB.totals.byStrategy or {}) do table.insert(lines, name .. ": " .. Util.fmtCompact(v)) end
				for label, s in pairs(cfg.score or {}) do table.insert(lines, string.format("Fill chance %s: %d of %d filled fully", label, s.hit, s.n)) end
				table.insert(lines, "Paper profit: " .. Util.fmtCompact(cfg.paperPnl or 0) .. " | Paper orders waiting: " .. #(cfg.paperBook or {}))
				report("Scoreboard", lines)
			end)
			btn(tools, "Send daily summary", 6, 260, 184, 32, nil, function() summary(0) end)
			Util.hold(btn(tools, "Hold: Cancel ALL orders", 6, 296, 184, 32, PAL.crimson, nil), function()
				cfg.queue = {}; cfg.enabled = false; save()
				local ex = Util.getEx(Util.getPData())
				for _, o in ipairs(ex and ex.Offers or {}) do pcall(function() Rem.Cancel:InvokeServer(o.OfferId) end); task.wait(0.4) end
				collectAndProcessOffers(); report("Cancel all", { "Done. Auto trading is stopped." })
			end)
			btn(tools, "Clear queue", 6, 332, 184, 32, nil, function() report("Queue", { #(cfg.queue or {}) .. " queued orders removed" }); cfg.queue = {}; save() end)

			local recB
			recB = btn(tools, "Auto reconnect: " .. (cfg.autoReconnect == false and "OFF" or "ON"), 198, 368, 184, 32, nil, function()
				cfg.autoReconnect = cfg.autoReconnect == false; save()
				recB.Text = "Auto reconnect: " .. (cfg.autoReconnect and "ON" or "OFF")
			end)
			btn(tools, "Forget costs of items I no longer own", 6, 368, 184, 32, nil, function()
				local ex, keep = Util.getEx(Util.getPData()), {}
				for _, e in ipairs(getOwnedSellables()) do keep[e.key] = true end
				for _, o in ipairs(ex and ex.Offers or {}) do keep[o.ItemKey] = true end
				local n = 0
				for key, lots in pairs(LearningDB.costLots or {}) do if not keep[key] and #lots > 0 then LearningDB.costLots[key] = nil; n += 1 end end
				dirty.learning = true; report("Cost list cleaned", { n .. " items removed" })
			end)
			local tiles = {}
			for i = 1, 42 do
				local ref = {}
				local b = btn(heat, "", 4 + ((i - 1) % 6) * 97, 4 + ((i - 1) // 6) * 56, 93, 52, nil, function() if ref.tag then Util.fullChart(ref.tag) end end)
				b.TextSize = 10; b.TextWrapped = true; tiles[i] = { b = b, ref = ref }
			end
			local function drawHeat()
				local list = {}
				for _, r in ipairs(Runtime.allMarketRows or {}) do
					local ev = Util.recent(MarketDB.stats[r.tag] and MarketDB.stats[r.tag].movementEvents)
					if #ev > 1 and ev[1].o > 0 then table.insert(list, { r = r, d = (ev[#ev].c - ev[1].o) / ev[1].o * 100 }) end
				end
				table.sort(list, function(a, b) return math.abs(a.d) > math.abs(b.d) end)
				for i, t in ipairs(tiles) do
					local x = list[i]
					t.b.Visible = x ~= nil; t.ref.tag = x and x.r.tag
					if x then
						t.b.Text = string.format("%s\n%+.1f%%", x.r.name, x.d)
						t.b.BackgroundColor3 = PAL.card:Lerp(x.d >= 0 and PAL.emerald or PAL.crimson, math.clamp(math.abs(x.d) / 10, 0.15, 0.75))
					end
				end
			end

			if cfg.lastSummary ~= os.date("%Y-%m-%d") then cfg.lastSummary = os.date("%Y-%m-%d"); save(); summary(1) end

			task.spawn(function()
				local beat = 0
				while gui.Parent and isActive() do
					beat += 1
					local ex = Util.getEx(Util.getPData())
					-- queue: one order per pass, expires after an hour
					local q = cfg.queue and cfg.queue[1]
					if q and os.time() - q.t > 3600 then table.remove(cfg.queue, 1); save()
					elseif q and ex and (ex.SlotsUsed or 0) < (ex.SlotCap or 3) then
						local info = Util.parseKey(q.key)
						if info then
							local ok, why = Util.placeOrder(q.side, { key = q.key, info = info, g = q.g, l = q.l, copyId = q.copyId }, q.price, q.qty)
							if ok or not (why == "no free slot" or why == "busy, try again") then
								table.remove(cfg.queue, 1); save()
								showPopupNotification("QUEUE", info.Name .. (ok and " placed" or (": " .. tostring(why))), PAL.gold, nil)
							end
						else table.remove(cfg.queue, 1); save() end
					end
					-- paper fills (only when the market crosses the price) and price alerts
					for i = #(cfg.paperBook or {}), 1, -1 do
						local o = cfg.paperBook[i]; local r = Runtime.rowByTag[o.tag]
						if r and ((o.side == "buy" and (r.ask or 0) > 0 and r.ask <= o.price) or (o.side == "sell" and (r.bid or 0) >= o.price)) then
							cfg.paperCost = cfg.paperCost or {}
							if o.side == "buy" then cfg.paperCost[o.tag] = o.price
							elseif cfg.paperCost[o.tag] then
								local info = Util.parseKey(o.key)
								local net = o.price * o.qty * (1 - Util.getTaxRate(ex)) - Util.getSellFee(info, o.qty, ex)
								cfg.paperPnl = math.floor((cfg.paperPnl or 0) + net - cfg.paperCost[o.tag] * o.qty)
							end
							showPopupNotification("PAPER FILL", o.side .. " " .. o.key .. " @ " .. Util.fmtCompact(o.price), PAL.gold, nil)
							table.remove(cfg.paperBook, i); save()
						end
					end
					for tag, price in pairs(cfg.alerts or {}) do
						local r = Runtime.rowByTag[tag]
						if r and (r.ask or 0) > 0 and r.ask <= price then
							cfg.alerts[tag] = nil; save()
							local text = r.name .. " is now " .. Util.fmtCompact(r.ask)
							showPopupNotification("PRICE ALERT", text, PAL.gold, nil); sendDiscordAlert("Price alert", text)
						end
					end
					if activeTab == "🗺️ HEATMAP" and gui.Enabled and beat % 2 == 1 then drawHeat() end
					task.wait(3)
				end
			end)
		end
		extras()
		local function polish()
			function Util.stopAll()
				local c = MemoryDB.config
				c.enabled = false; c.autoSellStartup = false; c.queue = {}; c.triggers = {}
				if c.strat then c.strat.auto = false; c.strat.ultra = false; c.strat.supplyOn = false; c.strat.sweepOn = false end
				Runtime.stopped = true
				dirty.memory = true; flushJson("memory", true); pushDecision("EMERGENCY STOP", PAL.crimson); triggerUiRefresh()
			end
			btn(minPill, "⛔ STOP", 0, 44, 128, 30, PAL.crimson, Util.stopAll)

			local over = Instance.new("ScreenGui"); over.Name = "APLBanner"; over.ResetOnSpawn = false; over.DisplayOrder = 60; over.Parent = gui.Parent
			function Util.fillBanner(key: string)
				task.delay(2, function() -- let the collect finish first
					local entry
					for _, e in ipairs(getOwnedSellables()) do if e.key == key then entry = e break end end
					local lot = (function() for _, l in ipairs((LearningDB.costLots and LearningDB.costLots[key]) or {}) do if l.own ~= "supply" and l.own ~= "sweep" and l.own ~= "ultra" and l.own ~= "bot" then return l end end return nil end)()
					if not (entry and lot) then return end
					local ex = Util.getEx(Util.getPData())
					local _, have = computeInvAskPrice(entry, ex)
					local qty = math.min(lot.qty, have)
					if qty < 1 then return end
					local r = Runtime.rowByTag[Util.glTag(key, entry.g, entry.l)]
					local price = math.max(Util.calcBreakeven(lot.price, qty, entry.info, ex), r and (r.ask or 0) - 1 or 0)
					local b = box(over, 0, 0, 360, 84, PAL.obsidian); b.AnchorPoint = Vector2.new(0.5, 0); b.Position = UDim2.new(0.5, 0, 0, -90); UI.stroke(b, PAL.gold, 1.5)
					UI.tw(b, 0.3, { Position = UDim2.new(0.5, 0, 0, 8) })
					lbl(b, string.format("Buy filled: %s ×%d\nList at %s (break-even or better)", entry.info.Name, qty, Util.fmtCompact(price)), 10, 6, 306, 34, 12)
					btn(b, "✕", 322, 6, 30, 26, nil, function() b:Destroy() end)
					local flip = btn(b, "HOLD TO FLIP", 10, 46, 340, 30, PAL.gold, nil)
					local used = false
					Util.hold(flip, function()
						if used then return end
						used = true
						local ok, why = Util.placeOrder("sell", { key = key, info = entry.info, g = entry.g, l = entry.l, copyId = entry.copyId }, price, qty)
						flip.Text = ok and (why == "paper" and "Paper order saved" or "Listed") or ("Not listed: " .. tostring(why))
						task.delay(2, function() b:Destroy() end)
					end)
					playSfx("PROFIT")
					task.delay(20, function() b:Destroy() end)
				end)
			end

			task.spawn(function()
				while gui.Parent and isActive() do
					if MemoryDB.config.enabled and Util.lossHit() then
						MemoryDB.config.enabled = false; dirty.memory = true; flushJson("memory", true)
						local text = "Bot stopped. Today's recorded loss reached your limit."
						showPopupNotification("DAILY LOSS LIMIT", text, PAL.crimson, nil); sendDiscordAlert("Daily loss limit", text)
					end
					task.wait(3)
				end
				over:Destroy()
			end)
		end
		polish()
		local function strategies()
			local cfg = MemoryDB.config
			cfg.strat = cfg.strat or {}
			local S = cfg.strat
			for k, v in pairs({ supplyOn = false, sweepOn = false, shadow = true, itemPct = 8, margin = 5, core = 50, tranche = 25, moon = 15, sweepPct = 3, listSec = 30, minPct = 0.1, maxPct = 12, minSold = 2 }) do
				if S[k] == nil then S[k] = v end
			end
			S.items = S.items or {}
			S.tries = S.tries or {}
			local function save() dirty.memory = true; flushJson("memory", true) end
			local logged, fmt = {}, Util.fmtCompact
			local function isShadow() return S.shadow or cfg.paper end
			local function log(pat, key, data)
				local id = pat .. key .. tostring(data.side)
				if isShadow() and os.time() - (logged[id] or 0) < 600 then return end
				logged[id] = os.time()
				LearningDB.strategyLog = LearningDB.strategyLog or {}
				data.pat, data.key, data.ts, data.shadow = pat, key, os.time(), isShadow()
				table.insert(LearningDB.strategyLog, data)
				while #LearningDB.strategyLog > 300 do table.remove(LearningDB.strategyLog, 1) end
				dirty.learning = true
			end
			local function held(key, own)
				local q, c = 0, 0
				for _, l in ipairs((LearningDB.costLots and LearningDB.costLots[key]) or {}) do
					if l.own == own then q += l.qty; c += l.qty * l.price end
				end
				return q, q > 0 and c / q or 0
			end
			local function median(list)
				if #list == 0 then return 0 end
				table.sort(list); return list[(#list + 1) // 2]
			end
			-- fair price: median of saved half-hour averages, capped by the guide, minus 3%
			local function fair(st)
				local v = {}
				for _, h in ipairs(st.hourlyBars or {}) do if (h.avg or 0) > 0 then table.insert(v, h.avg) end end
				if #v < 6 then return nil end
				local med, guide = median(v), tonumber(st.guide) or 0
				return math.floor((guide > 0 and math.min(med, guide) or med) * 0.97)
			end
			local function flooded(st)
				local v = {}
				for _, n in ipairs(st.listedHist or {}) do if n > 0 then table.insert(v, n) end end
				local usual = median(v)
				return usual > 0 and (st.listed or 0) > usual * 2
			end
			local function order(side, key, info, price, qty, own, entry)
				local ok, why = Util.placeOrder(side, { key = key, info = info, g = 0, l = 0, copyId = entry and entry.copyId or nil }, price, qty, own)
				if ok then task.wait(own == "ultra" and 0.5 or 3); collectAndProcessOffers()
				else
					if side == "buy" and why ~= "busy, try again" then S.failed = S.failed or {}; S.failed[key] = os.time() end
					pushDecision(string.format("%s %s not placed: %s", own, info.Name, tostring(why)), PAL.amber) end
				return ok
			end
			local function refresh(st, tag, info)
				local ok, sent, res = pcall(function() return Rem.Guide:InvokeServer(st.key, 0, 0) end)
				if not (ok and sent and type(res) == "table") then return nil end -- never trade on stale data
				recordMarketSample(tag, info, 0, 0, res)
				return MarketDB.stats[tag]
			end
			-- units we may buy now: keeps one slot free to sell, respects caps, rests refused items 5 min
			local function buyQty(key, info, price, want, gems, ex)
				if not isShadow() then
					local now = Util.getEx(Util.getPData())
					if not now or (now.SlotCap or 3) - (now.SlotsUsed or 0) < 2 then return 0 end
					if os.time() - (S.failed and S.failed[key] or 0) < 300 then return 0 end
				end
				local room = Util.itemRoom(key, Util.getPData(), ex)
				return math.max(0, math.min(want, math.floor(gems / price), math.floor(room / price), (Util.getRemLimit(info, ex))))
			end
			-- break-even that also repays listing fees already spent on relists
			local function floorPrice(key, cost, n, info, ex)
				local paid = LearningDB.feeDebt and LearningDB.feeDebt[key] or 0
				return Util.calcBreakeven(math.ceil(cost), n, info, ex) + math.ceil(paid / (n * (1 - Util.getTaxRate(ex))))
			end
			local lastPick, sweepNote = 0, "Waiting for the first scan"
			local function autoPick(ex, equity)
				if equity <= 0 or os.time() - lastPick < 600 then return end
				local found, tax = {}, Util.getTaxRate(ex)
				for _, r in ipairs(Runtime.allMarketRows or {}) do
					local st, info = MarketDB.stats[r.tag], Util.parseKey(r.key)
					local f = st and fair(st)
					if f and f > 0 and info and info.Kind == "fungible" and r.tag == Util.glTag(r.key, 0, 0) then
						local lo, hi = math.huge, 0
						for _, h in ipairs(st.hourlyBars) do
							if (h.avg or 0) > 0 then lo = math.min(lo, h.avg); hi = math.max(hi, h.avg) end
						end
						local swing, sold = (hi - lo) / f, st.unitsBoughtPerHr or 0
						if math.floor(equity * S.itemPct / 100 / f) >= 4 and sold > 0.5 and swing >= tax + S.margin / 100
							and not flooded(st) and not Util.crashing(r.key) then
							table.insert(found, { key = r.key, score = swing * math.min(sold, 20) })
						end
					end
				end
				if #found == 0 then lastPick = os.time() - 540; return end
				lastPick = os.time()
				table.sort(found, function(a, b) return a.score > b.score end)
				local good, busy, count = {}, {}, 0
				for i = 1, math.min(6, #found) do good[found[i].key] = true end
				for _, o in ipairs(ex.Offers or {}) do busy[o.ItemKey] = true end
				for key, t in pairs(S.items) do
					if t.auto and not good[key] and not busy[key] and held(key, "supply") == 0 then S.items[key] = nil
					else count += 1 end
				end
				for _, c in ipairs(found) do
					if count >= 3 then break end
					if not S.items[c.key] then S.items[c.key] = { auto = true }; count += 1 end
				end
				save()
			end
			local function sellable(key, ex)
				for _, e in ipairs(getOwnedSellables()) do
					if e.key == key then local _, q = computeInvAskPrice(e, ex); return e, q end
				end
				return nil, 0
			end

			local status = {}
			local function supplyTick(ex, gems, equity)
				for key, t in pairs(S.items) do
					local tag = Util.glTag(key, 0, 0)
					local st, info = MarketDB.stats[tag], Util.parseKey(key)
					local f = st and fair(st)
					if not (st and info and f) then status[key] = { text = "Waiting for price history (6 half-hours)" }; continue end
					local have, cost = held(key, "supply")
					t.peak = have > 0 and math.max(t.peak or 0, have) or 0
					local target = math.max(1, math.floor(equity * S.itemPct / 100 / f))
					local maxBuy = math.floor((f * target * (1 - Util.getTaxRate(ex)) - Util.getSellFee(info, target, ex)) / ((1 + S.margin / 100) * target))
					local trigger = have > 0 and math.max(math.floor(f * 1.05), floorPrice(key, math.floor(cost * 1.05), math.max(1, math.floor(t.peak * S.tranche / 100)), info, ex)) or 0
					local text = have >= target and "Holding full target" or "Watching for a cheap listing"
					local paused = (have > 0 and f < cost * 0.85) and "price fell" or flooded(st) and "supply flooded" or nil
					if paused then text = "PAUSED buying: " .. paused
					elseif have < target and (st.ask or 0) > 0 and st.ask <= maxBuy and os.time() - (t.lastBuy or 0) > 60 then
						local live = isShadow() and st or refresh(st, tag, info)
						if live and (live.ask or 0) > 0 and live.ask <= maxBuy then
							local n = buyQty(key, info, live.ask, math.min(math.max(1, math.floor((live.listed or 1) * 0.25)), target - have), gems, ex)
							if n >= 1 then
								log("SUPPLY_GATE", key, { side = "buy", price = live.ask, qty = n, maxBuy = maxBuy, fair = f })
								if not isShadow() and order("buy", key, info, live.ask, n, "supply") then t.lastBuy = os.time(); save() end
							end
						end
					end
					-- sell only into a live offer, one tranche per trigger, never below the core
					if have > 0 and not isShadow() then
						local bid = st.bid or 0
						local core = math.floor(t.peak * S.core / 100) -- floor: small positions can still sell
						local moonAt = math.max(f * 1.25, cost * 1.35)
						local n, floorQty, flag = 0, core, "armed"
						if bid >= moonAt and t.moonArmed ~= false then n, floorQty, flag = math.max(1, math.floor(t.peak * S.moon / 100)), math.floor(core * 0.6), "moonArmed"
						elseif bid >= trigger and t.armed ~= false then n = math.max(1, math.floor(t.peak * S.tranche / 100)) end
						local entry, owned = sellable(key, ex)
						n = math.min(n, have - floorQty, owned)
						local live = n >= 1 and refresh(st, tag, info)
						if live and (live.bid or 0) >= bid and order("sell", key, info, bid, n, "supply", entry) then
							t[flag] = false; log("SUPPLY_SELL", key, { side = "sell", price = bid, qty = n }); save()
						end
						if bid < trigger * 0.98 then t.armed = true end
						if bid < moonAt * 0.98 then t.moonArmed = true end
					end
					status[key] = { text = text, fair = f, maxBuy = maxBuy, ask = st.ask or 0, bid = st.bid or 0, held = have, target = target, cost = cost, trigger = trigger }
				end
			end

			local function sweepTick(ex, gems, equity)
				-- sell what an earlier sweep bought
				for key in pairs(LearningDB.costLots or {}) do
					local have, cost = held(key, "sweep")
					local tag, info = Util.glTag(key, 0, 0), Util.parseKey(key)
					local st = MarketDB.stats[tag]
					if have > 0 and st and info and not isShadow() then
						local open = false
						for _, o in ipairs(ex.Offers or {}) do if o.ItemKey == key and (cfg.manualOffers or {})[o.OfferId] == "sweep" then open = true end end
						local entry, owned = sellable(key, ex)
						local n = math.min(have, owned)
						local live = not open and n >= 1 and refresh(st, tag, info)
						if live then
							local target = (S.tries[key] or 0) == 0 and math.floor((live.bid or 0) * 0.99) or math.floor((live.market or 0) * 0.98)
							local price = math.max(target, floorPrice(key, cost, n, info, ex))
							if order("sell", key, info, price, n, "sweep", entry) then S.tries[key] = (S.tries[key] or 0) + 1; save() end
						end
					end
				end
				local seen, crossed = 0, 0
				local pending = {}
				for _, o in ipairs(ex.Offers or {}) do if o.Status ~= "closed" then pending[o.ItemKey] = true end end
				for _, r in ipairs(Runtime.allMarketRows or {}) do
					local st = MarketDB.stats[r.tag]
					local ask, bid, ref = st and st.ask or 0, st and st.bid or 0, st and st.market or 0
					if st then seen += 1 end
					if ask > 0 and bid > 0 and ask < bid and bid >= ref * 0.9 and held(r.key, "sweep") == 0 and not pending[r.key] then
						crossed += 1
						local info = Util.parseKey(r.key)
						if info and info.Kind == "fungible" and not Util.crashing(r.key) then
							local n = buyQty(r.key, info, ask, math.min(math.floor(equity * S.sweepPct / 100 / ask), math.max(1, math.ceil((st.listed or 1) * 0.25))), gems, ex)
							if n >= 1 and Util.calcNetProfit(ask, math.floor(bid * 0.99), n, info, ex) >= ask * n * S.margin / 100 then
								if isShadow() then
									log("SWEEP_A", r.key, { side = "buy", price = ask, qty = n, bestOffer = bid }) -- keep scanning
								else
									local live = refresh(st, r.tag, info)
									if live and (live.ask or 0) > 0 and live.ask <= ask and (live.bid or 0) >= bid then
										log("SWEEP_A", r.key, { side = "buy", price = ask, qty = n, bestOffer = bid })
										S.tries[r.key] = nil
										if order("buy", r.key, info, ask, n, "sweep") then break end
									end
								end
							end
						end
					end
				end
				sweepNote = string.format("Checked %d items · %d listed below a waiting offer", seen, crossed)
			end

			local ultraNote, lastUltraBuy = "Off", os.time()
			S.learn, S.bought = S.learn or {}, S.bought or {}
			local paper, short, shortAt = {}, {}, -10
			local peeked, tried = {}, {}
			local step, rest, quick, listedAt, lastSec = {}, {}, {}, {}, nil
			-- every finished trade moves the item's average return and time-to-sell
			local function learn(key, roi, sec)
				local L = S.learn[key] or { n = 0, roi = roi, sec = sec }
				L.n += 1; L.roi += (roi - L.roi) * 0.3; L.sec += (sec - L.sec) * 0.3
				S.learn[key] = L; save()
			end
			local function weight(key)
				local L = S.learn[key]
				if not L then return 1 end
				return math.clamp(1 + L.roi * 5, 0.2, 1.5) * math.clamp(60 / math.max(L.sec, 15), 0.25, 2)
			end
			function Util.learnUltra(key, roi) lastSec = os.time() - (S.bought[key] or os.time()); learn(key, roi, lastSec) end
			-- every 5 s: keep only fast-selling items priced to suit the budget
			local function buildShort(lo, hi)
				short, shortAt = {}, os.clock()
				for _, r in ipairs(Runtime.allMarketRows or {}) do
					local st = MarketDB.stats[r.tag]
					local ask, sold = st and st.ask or 0, st and st.unitsBoughtPerHr or 0
					if ask >= lo and ask <= hi * 1.3 and sold >= S.minSold and r.tag == Util.glTag(r.key, 0, 0) then
						local info = Util.parseKey(r.key)
						if info and info.Kind == "fungible" and not flooded(st) and not Util.crashing(r.key) then
							local bids = {}
							for _, h in ipairs(st.hourlyBars or {}) do if (h.hiBid or 0) > 0 then table.insert(bids, h.hiBid) end end
							local ref = #bids >= 2 and median(bids) or 0
							table.insert(short, { r = r, info = info, ref = ref, speed = math.min(sold, 1000) * weight(r.key) })
						end
					end
				end
				table.sort(short, function(a, b) return a.speed > b.speed end)
				for i = 1, math.min(8, #short) do queueExpressRescan(short[i].r.key, short[i].info, 0, 0) end
			end
			local function ultraTick(ex, gems)
				local invested, holdings = 0, {}
				for key in pairs(LearningDB.costLots or {}) do
					local have, cost = held(key, "ultra")
					if have > 0 then invested += have * cost; holdings[key] = { have, cost } end
				end
				Runtime.ultraStock = invested
				local budget = gems + invested
				local manual = tonumber(cfg.manualGemBudget) or 0
				if manual > 0 then budget = math.min(budget, manual) end
				-- 3% stays back, otherwise there are no gems left to pay listing fees
				local free = math.min(gems, budget - invested) - budget * 0.03
				if S.ultra and invested > 0 and free <= 0 then S.dumping = true end
				if invested <= budget * 0.3 and free > 0 and S.dumping then S.dumping = false; lastUltraBuy = os.time() end
				local dumping = S.dumping or not S.ultra
				ultraNote = string.format("%s · %s gems in stock", not S.ultra and "Off" or dumping and "SELLING" or "BUYING", fmt(invested))
				local pending = {}
				for _, o in ipairs(ex.Offers or {}) do if o.Status ~= "closed" then pending[o.ItemKey] = true end end
				-- sell first, in both phases: only into a waiting buy offer, at exactly its price
				if not isShadow() then
					for key, h in pairs(holdings) do
						local tag, info = Util.glTag(key, 0, 0), Util.parseKey(key)
						local st = MarketDB.stats[tag]
						if st and info then
							if os.clock() - (peeked[key] or -10) >= 2 then peeked[key] = os.clock(); queueExpressRescan(key, info, 0, 0) end
							local listing
							for _, o in ipairs(ex.Offers or {}) do
								if o.ItemKey == key and o.Side == "sell" and o.Status == "open" and (cfg.manualOffers or {})[o.OfferId] == "ultra" then listing = o end
							end
							local entry, owned = sellable(key, ex)
							local n = math.min(h[1], owned)
							if listing then
								-- a resting listing above a profitable offer is a wasted slot: pull it
								local low = floorPrice(key, h[2], math.max(1, listing.Qty - (listing.Filled or 0)), info, ex)
								if (st.bid or 0) >= low * 1.01 and listing.Price > st.bid then
									pcall(function() Rem.Cancel:InvokeServer(listing.OfferId) end); collectAndProcessOffers()
									return
								end
							elseif n >= 1 and not pending[key] and os.clock() - (tried[key] or -60) >= 60 then
								local low = floorPrice(key, h[2], n, info, ex)
								local live = (st.bid or 0) >= low * 1.01 and refresh(st, tag, info)
								if live and (live.bid or 0) >= low * 1.01 then
									if (ex.SlotCap or 3) - (ex.SlotsUsed or 0) < 1 then
										-- selling comes first: drop an unfilled buy to free a slot
										for _, o in ipairs(ex.Offers or {}) do
											if o.Side == "buy" and o.Status == "open" and (cfg.manualOffers or {})[o.OfferId] == "ultra" then
												pcall(function() Rem.Cancel:InvokeServer(o.OfferId) end); collectAndProcessOffers()
												break
											end
										end
									else
										tried[key] = os.clock(); quick[key] = nil
										order("sell", key, info, live.bid, n, "ultra", entry)
									end
									return
								elseif S.listSec > 0 and (st.unitsBoughtPerHr or 0) >= 30 and os.time() - (S.bought[key] or 0) >= 15
									and (st.ask or 0) - 1 >= low * (1 + S.margin / 100) and os.clock() - (listedAt[key] or -600) >= 600 then
									-- no offer: be the cheapest listing for a few seconds, once per 10 min
									local fresh = refresh(st, tag, info)
									if fresh and (fresh.ask or 0) - 1 >= low * (1 + S.margin / 100) then
										listedAt[key], quick[key] = os.clock(), true
										order("sell", key, info, fresh.ask - 1, n, "ultra", entry)
										return
									end
								end
							end
						end
					end
				end
				if not S.ultra or dumping or free <= 0 then return end
				if not isShadow() and (ex.SlotCap or 3) - (ex.SlotsUsed or 0) < 2 then return end
				local lo, hi = budget * S.minPct / 100, budget * S.maxPct / 100
				if os.clock() - shortAt >= 5 then buildShort(lo, hi) end
				ultraNote ..= string.format(" · %d fast items in %s-%s", #short, fmt(lo), fmt(hi))
				-- shadow mode learns too: did a simulated buy reach a profit within 15 min?
				for key, p in pairs(paper) do
					local st, info = MarketDB.stats[Util.glTag(key, 0, 0)], Util.parseKey(key)
					local low = Util.calcBreakeven(p.price, p.n, info, ex)
					local got = st.bid or 0
					if got >= low * 1.01 then learn(key, (got - low) / p.price, os.time() - p.t); paper[key] = nil
					elseif os.time() - p.t > 900 then learn(key, -0.05, 900); paper[key] = nil end
				end
				local best, bestScore = nil, 0
				for _, c in ipairs(short) do
					local key = c.r.key
					local st = MarketDB.stats[c.r.tag]
					local ask, bid = st and st.ask or 0, st and st.bid or 0
					local stuck = holdings[key] and os.time() - (S.bought[key] or 0) > 60
					if ask >= lo and ask <= hi * 1.3 and not pending[key] and not stuck and os.time() - (rest[key] or 0) >= 300 then
						local ref = math.max(c.ref, bid)
						local want = math.max(1, math.floor((st.unitsBoughtPerHr or 0) / 60)) -- about a minute of sales
						-- highest buy price that still leaves the target profit after tax and fee
						local top = math.floor((ref * want * (1 - Util.getTaxRate(ex)) - Util.getSellFee(c.info, want, ex)) / (want * (1 + S.margin / 100)))
						local instant = ask <= top
						local price = instant and ask or (step[key] or 0) >= 1 and top or math.max(bid + 1, math.floor(top * 0.96))
						if price > bid - (instant and bid or 0) and price <= top and price <= free then
							local score = (ref - price) / price * c.speed * (instant and 3 or 1)
							if isShadow() or score > bestScore then
								local n = buyQty(key, c.info, price, want, free, ex)
								if n >= 1 and Util.calcNetProfit(price, ref, n, c.info, ex) >= price * n * S.margin / 100 then
									if isShadow() then
										if instant then paper[key] = paper[key] or { price = price, n = n, t = os.time() } end
										log("ULTRA", key, { side = instant and "buy" or "bid", price = price, qty = n })
									end
									if score > bestScore then best, bestScore = { r = c.r, st = st, info = c.info, price = price, instant = instant, n = n }, score end
								end
							end
						end
					end
				end
				if best and not isShadow() then
					local key = best.r.key
					local live = refresh(best.st, best.r.tag, best.info)
					local ask, bid = live and live.ask or 0, live and live.bid or 0
					if ask > 0 and ((best.instant and ask <= best.price) or (not best.instant and bid < best.price and ask > best.price)) then
						local price = best.instant and ask or best.price
						if not holdings[key] then S.bought[key] = os.time() end
						if order("buy", key, best.info, price, best.n, "ultra") then
							lastUltraBuy = os.time(); log("ULTRA", key, { side = "buy", price = price, qty = best.n })
						end
					end
				end
				if lastSec then ultraNote ..= string.format(" · last sale took %ds", lastSec) end
			end

			task.spawn(function()
				local beat = 0
				while gui.Parent and isActive() do
					beat += 1
					local slow = not S.ultra or beat % 20 == 1 -- others keep their 5 s pace
					local okT, err = pcall(function()
						local pd = Util.getPData(); local ex = Util.getEx(pd)
						if not ex or ex.Paused or not ex.Available then return end
						-- withdraw strategy orders that did not fill quickly
						for _, o in ipairs(ex.Offers or {}) do
							local own = (cfg.manualOffers or {})[o.OfferId]
							if (own == "supply" or own == "sweep" or own == "ultra") and o.Status == "open" and o.CreatedAtMs
								and not (o.Side == "sell" and own == "sweep" and (S.tries[o.ItemKey] or 0) >= 2) -- stop paying relist fees
								and Util.nowMs() - o.CreatedAtMs > (own == "ultra" and (o.Side == "buy" and 20000 or quick[o.ItemKey] and S.listSec * 1000 or 8000) or o.Side == "buy" and 20000 or own == "sweep" and 900000 or 240000) then
								pcall(function() Rem.Cancel:InvokeServer(o.OfferId) end); collectAndProcessOffers()
								local t = S.items[o.ItemKey]
								if own == "ultra" and o.Side == "buy" then
									-- unfilled: try the higher price once, then rotate to another item
									local k = o.ItemKey
									step[k] = (o.Filled or 0) > 0 and 0 or (step[k] or 0) + 1
									if step[k] >= 2 then step[k] = 0; rest[k] = os.time() end
								end
								if o.Side == "sell" and own == "supply" and t then t.armed = true; t.moonArmed = true end
							end
						end
						if Runtime.manualMode then return end
						local _, liquid, committed = Util.getDeployableBudget(pd, ex, 0)
						local gems = tonumber(pd.gems) or 0
						if S.ultra or not Runtime.stopped then ultraTick(ex, gems) end
						if not slow then return end
						if S.auto then autoPick(ex, liquid + committed) end
						if S.supplyOn then supplyTick(ex, gems, liquid + committed) end
						if S.sweepOn then sweepTick(ex, gems, liquid + committed) end
					end)
					if not okT then warn("[APL Strategy]", err) end
					task.wait(S.ultra and 0.25 or 5)
				end
			end)

			local function pageTools(pg, onKey, title)
				lbl(pg, title, 6, 2, 200, 24, 15, PAL.gold)
				local onB, shB
				onB = btn(pg, "", 250, 0, 120, 28, nil, function() S[onKey] = not S[onKey]; Runtime.stopped = false; save() end)
				shB = btn(pg, "", 376, 0, 206, 28, nil, function() S.shadow = not S.shadow; save() end)
				return function()
					onB.Text = S[onKey] and "● ON" or "○ OFF"; onB.TextColor3 = S[onKey] and PAL.emerald or PAL.dim
					shB.Text = isShadow() and "SHADOW: logs only" or "LIVE: spends gems"; shB.TextColor3 = isShadow() and PAL.cyan or PAL.crimson
				end
			end
			local function setting(pg, key, label, x, y, lo, hi)
				lbl(pg, label, x, y, 80, 28, 10, PAL.dim)
				local box_ = input(pg, x + 82, y, 54); box_.Text = tostring(S[key])
				box_.FocusLost:Connect(function() S[key] = math.clamp(tonumber(box_.Text) or S[key], lo, hi); box_.Text = tostring(S[key]); save() end)
			end

			local sp, sw = tabPages["🧺 SUPPLY"], tabPages["⚡ SWEEP"]
			local paintSp = pageTools(sp, "supplyOn", "Supply Gate")
			setting(sp, "itemPct", "Per item %", 6, 34, 1, 25); setting(sp, "margin", "Margin %", 152, 34, 1, 50)
			setting(sp, "core", "Core %", 298, 34, 0, 100); setting(sp, "tranche", "Tranche %", 444, 34, 1, 100)
			local name = input(sp, 6, 70, 300); name.PlaceholderText = "Item name to add (max 3)"; name.Text = ""
			local autoB
			autoB = btn(sp, "", 420, 70, 162, 30, PAL.gold, function()
				S.auto = not S.auto; S.supplyOn = S.auto; S.sweepOn = S.auto; lastPick = 0; Runtime.stopped = false; save()
			end)
			local cards = {}
			btn(sp, "Add item", 312, 70, 100, 30, PAL.gold, function()
				local q, count = name.Text:lower(), 0
				for _ in pairs(S.items) do count += 1 end
				if count >= 3 then name.Text = ""; name.PlaceholderText = "Remove one first." return end
				local found
				for _, r in ipairs(Runtime.allMarketRows or {}) do
					local info = Util.parseKey(r.key)
					if q ~= "" and info and info.Kind == "fungible" and r.name:lower():find(q, 1, true) then
						if not found or r.name:lower() == q then found = r end
					end
				end
				if found then S.items[found.key] = {}; save(); name.Text = ""; name.PlaceholderText = "Added " .. found.name else name.Text = ""; name.PlaceholderText = "No stackable item matches." end
			end)
			for i = 1, 3 do
				local c = box(sp, 6, 106 + (i - 1) * 98, 576, 92)
				local ref = {}
				cards[i] = { frame = c, ref = ref, title = lbl(c, "", 10, 4, 470, 20, 13, PAL.gold), body = lbl(c, "", 10, 26, 556, 62, 11) }
				btn(c, "Remove", 490, 6, 76, 24, nil, function() if ref.key then S.items[ref.key] = nil; save() end end)
			end

			local paintSw = pageTools(sw, "sweepOn", "Sweep")
			setting(sw, "sweepPct", "Per buy %", 6, 34, 1, 10); setting(sw, "margin", "Margin %", 152, 34, 1, 50)
			local ultraB = btn(sw, "", 300, 34, 282, 30, PAL.crimson, nil)
			Util.hold(ultraB, function()
				S.ultra = not S.ultra; S.dumping = false; lastUltraBuy = os.time(); Runtime.stopped = false
				if S.ultra then cfg.enabled, S.shadow, cfg.paper = false, false, false end -- real orders; main bot paused
				save()
			end)
			setting(sw, "minPct", "Min price %", 6, 70, 0, 50); setting(sw, "maxPct", "Max price %", 152, 70, 1, 100)
			setting(sw, "minSold", "Min sold/hr", 298, 70, 0, 1000); setting(sw, "listSec", "Quick list s", 444, 70, 0, 60)
			local logL = lbl(sw, "", 6, 102, 576, 160, 11); logL.TextYAlignment = Enum.TextYAlignment.Top
			local calc = box(sw, 6, 268, 576, 120)
			lbl(calc, "Scarcity calculator (manual only, never buys)", 10, 6, 400, 18, 12, PAL.gold)
			local avg, resale, offer = input(calc, 10, 44, 130), input(calc, 150, 44, 130), input(calc, 290, 44, 130)
			lbl(calc, "Average price", 10, 28, 130, 14, 9, PAL.dim); lbl(calc, "Target resale", 150, 28, 130, 14, 9, PAL.dim); lbl(calc, "Best offer", 290, 28, 130, 14, 9, PAL.dim)
			avg.Text, resale.Text, offer.Text = "", "", ""
			local capL = lbl(calc, "", 10, 82, 556, 30, 12)
			btn(calc, "Max price", 432, 44, 134, 30, PAL.gold, function()
				local a, r, o = tonumber(avg.Text), tonumber(resale.Text), tonumber(offer.Text)
				if not (a and r and o) then capL.Text = "Fill in all three." return end
				local cap = math.floor(math.min(1.04 * a, 0.9 * r / 1.22, 0.9 * o / 1.02))
				capL.Text = "Do not pay more than " .. fmt(cap) .. (r < 1.22 * a and " · target is too close to the average" or "")
			end)

			task.spawn(function()
				while gui.Parent and isActive() do
					if gui.Enabled and activeTab == "🧺 SUPPLY" then
						paintSp()
						autoB.Text = S.auto and "AUTOPILOT: ON" or "AUTOPILOT: OFF"
						local keys = {}
						for k in pairs(S.items) do table.insert(keys, k) end
						table.sort(keys)
						for i, c in ipairs(cards) do
							local key = keys[i]; c.ref.key = key; c.frame.Visible = key ~= nil
							if key then
								local info, s = Util.parseKey(key), status[key]
								c.title.Text = (info and info.Name or key) .. (S.items[key].auto and "  (auto)" or "")
								c.body.Text = not S.supplyOn and "Switched off." or not s and "Checking…" or not s.fair and s.text
									or string.format("%s\nFair %s · Max buy %s · Ask %s · Offer %s\nHeld %d of %d · Cost %s · Sells at %s", s.text,
										fmt(s.fair), fmt(s.maxBuy), fmt(s.ask), fmt(s.bid), s.held, s.target, fmt(s.cost), s.held > 0 and fmt(s.trigger) or "-")
							end
						end
					elseif gui.Enabled and activeTab == "⚡ SWEEP" then
						paintSw()
						ultraB.Text = S.ultra and "HOLD: ULTRA FAST (risky) ON" or "HOLD: ULTRA FAST LIVE (spends gems) OFF"
						local lines, list = {}, LearningDB.strategyLog or {}
						for i = #list, math.max(1, #list - 9), -1 do
							local e = list[i]; local info = Util.parseKey(e.key)
							table.insert(lines, string.format("%s %s%s %s ×%d @ %s", os.date("%H:%M", e.ts), e.shadow and "(shadow) " or "", e.pat, info and info.Name or e.key, e.qty, fmt(e.price)))
						end
						table.insert(lines, 1, "Ultra: " .. ultraNote)
						table.insert(lines, 2, S.sweepOn and sweepNote or "Sweep is off")
						logL.Text = #lines > 0 and table.concat(lines, "\n") or "No strategy activity yet."
					end
					task.wait(1)
				end
			end)
		end
		strategies()
		UI.btn(header, "‹ Back", u2(48, 24), u2n(1, -200, 0, 8), PAL.card, PAL.gold, function()
			local last = Runtime.tabHistory and table.remove(Runtime.tabHistory)
			if last then Runtime.goingBack = true; switchTab(last); Runtime.goingBack = false end
		end)
		task.spawn(function()
			while gui.Parent and isActive() do
				if gui.Enabled and win.Visible then
					if activeTab == "🏠 HOME" then drawHome() elseif activeTab == "🎰 SLOTS" then drawSlots() end
				end
				task.wait(0.5)
			end
		end)
	end

	tabUpdaters["🎛️ CONTROLS"]  = buildControlsTab(tabPages["🎛️ CONTROLS"])
	tabUpdaters["📊 DASHBOARD"] = buildDashboardTab(tabPages["📊 DASHBOARD"])
	tabUpdaters["📉 CHARTS"]    = buildChartsTab(tabPages["📉 CHARTS"], switchTab)
	tabUpdaters["🎨 CHART HUB"] = buildChartSelectTab(tabPages["🎨 CHART HUB"], switchTab)
	tabUpdaters["📈 ACTIVITY"]  = buildActivityTab(tabPages["📈 ACTIVITY"], switchTab)
	tabUpdaters["🔍 MARKET"]    = buildMarketTab(tabPages["🔍 MARKET"], switchTab)
	tabUpdaters["⚡ TRADES"]    = buildTradesTab(tabPages["⚡ TRADES"])
	tabUpdaters["🎒 SELL BAG"]  = buildBagTab(tabPages["🎒 SELL BAG"])
	tabUpdaters["🛡️ RARITIES"]  = buildRarityTab(tabPages["🛡️ RARITIES"])
	tabUpdaters["📜 LEARNED"]   = buildLogsTab(tabPages["📜 LEARNED"])
	tabUpdaters["📘 HELP"]    = buildManualTab(tabPages["📘 HELP"])

	showPopupNotification = function(title: string, msg: string, col: Color3, approvalId: string?)
		if not isActive() then return end; playSfx("NOTIFY")
		local wrap = Instance.new("Frame"); wrap.Size = u2(296, approvalId and 82 or 54); wrap.BackgroundTransparency = 1; wrap.ClipsDescendants = true; wrap.Parent = toastStack
		local card = Instance.new("Frame"); card.Size = u2n(1, 0, 1, 0); card.Position = u2(310, 0); card.BackgroundColor3 = PAL.obsidian; card.BorderSizePixel = 0; card.Parent = wrap
		UI.corner(card, 6); UI.stroke(card, col, 1.5); UI.tw(card, 0.22, { Position = u2(0, 0) })
		UI.lbl(card, title, u2(250, 16), u2(8, 5), 10, col); UI.lbl(card, msg, u2(276, 16), u2(8, 22), 10, PAL.text)
		UI.btn(card, "X", u2(18, 18), u2n(1, -24, 0, 5), PAL.card, PAL.dim, function() wrap:Destroy() end)
		if approvalId and MemoryDB.pendingApprovals[approvalId] then
			local app = MemoryDB.pendingApprovals[approvalId]
			UI.btn(card, "SELL", u2(58, 22), u2(8, 50), PAL.emerald, PAL.black, function() task.spawn(function() local info = Util.parseKey(app.itemKey); app.posData.confirmedOnce = true; MemoryDB.pendingApprovals[approvalId] = nil; if info then placeSellOrderDirect(app.itemKey, info, app.qty, app.sellPrice, app.posData, app.copyId) end; wrap:Destroy(); triggerUiRefresh() end) end)
			UI.btn(card, "QUICK -5%", u2(68, 22), u2(72, 50), PAL.gold, PAL.black, function() task.spawn(function() local info = Util.parseKey(app.itemKey); app.posData.confirmedOnce = true; MemoryDB.pendingApprovals[approvalId] = nil; if info then placeSellOrderDirect(app.itemKey, info, app.qty, math.max(1, math.floor(app.sellPrice * 0.95)), app.posData, app.copyId) end; wrap:Destroy(); triggerUiRefresh() end) end)
			UI.btn(card, "KEEP", u2(54, 22), u2(146, 50), PAL.crimson, PAL.text, function() MemoryDB.pendingApprovals[approvalId] = nil; wrap:Destroy(); triggerUiRefresh() end)
			UI.btn(card, "OPEN UI", u2(64, 22), u2(206, 50), PAL.card, PAL.gold, function() setMinimized(false); switchTab("⚡ TRADES"); wrap:Destroy() end)
		else task.delay(8, function() if wrap and wrap.Parent then wrap:Destroy() end end) end
	end

	switchTab("🎛️ CONTROLS")

	refreshUiCbs[#refreshUiCbs + 1] = function()
		if not isActive() then return end
		local pd = Util.getPData(); local ex = Util.getEx(pd)
		local pol = Algo.ComputeAdaptivePolicy(pd, ex, MemoryDB.config, LearningDB, Runtime.marketPulse, Runtime.activitySummary)

		runBtn.Text = MemoryDB.config.enabled and "RUNNING" or "PAUSED"
		runBtn.BackgroundColor3 = MemoryDB.config.enabled and PAL.emerald or PAL.crimson; runBtn.TextColor3 = MemoryDB.config.enabled and PAL.black or PAL.text
		hdrSpeedBtn.Text = tostring(pol.speedMode or "ADAPTIVE"):sub(1, 9)
		hdrSpeedBtn.BackgroundColor3 = (pol.speedMode == "NONE") and PAL.amber or PAL.cyan
		modeBtn.Text = (MemoryDB.config.mode == "AUTO") and ("AUTO(" .. pol.resolvedMode:sub(1, 4) .. ")") or MemoryDB.config.mode:sub(1, 9)
		local sm = MemoryDB.config.soundMode or "ALL"; sfxBtn.Text = (sm == "ALL" and "🔊") or (sm == "TRADES" and "🔔") or "🔇"
		sfxBtn.TextColor3 = (sm == "MUTED") and PAL.dim or PAL.gold
		subStatus.Text = string.format("[%s] %s | %s", Runtime.botStatus, Runtime.statusMessage, Util.fmtHMS(os.clock() - Runtime.sessionStartedAt))
		scanMetaLbl.Text = string.format("Live: %.1f/s\nWorkers: %d\nCycle: %.0fs\nCells: %d\nMoves: %d", Runtime.scanSpeedPerSec, Runtime.scanWorkersActive, Runtime.scanCycleSec, #Runtime.allMarketRows, Runtime.movementVersion)
		if not hdrBudgetBox:IsFocused() then hdrBudgetBox.Text = tostring(MemoryDB.config.manualGemBudget or 0) end

		local appCnt = 0; for _ in pairs(MemoryDB.pendingApprovals) do appCnt += 1 end
		tabBtns["⚡ TRADES"].Text = (appCnt > 0) and (" ⚡ TRADES (" .. appCnt .. "!)") or " ⚡ TRADES"
		minStroke.Color = (appCnt > 0) and PAL.amber or PAL.gold
		minTxt.Text = (appCnt > 0) and string.format("%d ASK!\n%s | %d/%d", appCnt, Util.fmtCompact(Runtime.sessionRealizedNet), ex and ex.SlotsUsed or 0, ex and ex.SlotCap or 3)
			or string.format("APL %s\n%s | %d/%d", MemoryDB.config.enabled and "ON" or "OFF", Util.fmtCompact(Runtime.sessionRealizedNet), ex and ex.SlotsUsed or 0, ex and ex.SlotCap or 3)

		if Runtime.isMinimized then return end
		if activeTab == "🎛️ CONTROLS" then tabUpdaters["🎛️ CONTROLS"](pol)
		elseif activeTab == "📊 DASHBOARD" then tabUpdaters["📊 DASHBOARD"](pd, ex, pol)
		elseif activeTab == "📉 CHARTS" and Runtime.uiDirty.charts then Runtime.uiDirty.charts = false; tabUpdaters["📉 CHARTS"]()
		elseif activeTab == "🎨 CHART HUB" and Runtime.uiDirty.charts then Runtime.uiDirty.charts = false; tabUpdaters["🎨 CHART HUB"]()
		elseif activeTab == "📈 ACTIVITY" and Runtime.uiDirty.activity then Runtime.uiDirty.activity = false; tabUpdaters["📈 ACTIVITY"]()
		elseif activeTab == "🔍 MARKET" and Runtime.uiDirty.market then Runtime.uiDirty.market = false; tabUpdaters["🔍 MARKET"](pol)
		elseif activeTab == "⚡ TRADES" and Runtime.uiDirty.trades then Runtime.uiDirty.trades = false; tabUpdaters["⚡ TRADES"](ex)
		elseif activeTab == "🎒 SELL BAG" and Runtime.uiDirty.bag then Runtime.uiDirty.bag = false; tabUpdaters["🎒 SELL BAG"](ex)
		elseif activeTab == "🛡️ RARITIES" and Runtime.uiDirty.rarity then Runtime.uiDirty.rarity = false; tabUpdaters["🛡️ RARITIES"]()
		elseif activeTab == "📜 LEARNED" and Runtime.uiDirty.logs then Runtime.uiDirty.logs = false; tabUpdaters["📜 LEARNED"]()
		elseif activeTab == "📘 HELP" then tabUpdaters["📘 HELP"]() end
	end
end

-- ============================================================================
-- Startup, Anti-AFK, Movement-Only Charts, Concurrent Scanner & Fast Loop
-- ============================================================================
Util.startupCharts()
buildMainUI()

if Players.LocalPlayer then
	cleanupConns[#cleanupConns + 1] = Players.LocalPlayer.Idled:Connect(function()
		if isActive() and MemoryDB.config.antiAfk then
			pcall(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)
		end
	end)
end

if Mods.PD and type(Mods.PD.Changed) == "function" then
	cleanupConns[#cleanupConns + 1] = Mods.PD.Changed(function(changed)
		if not isActive() then return end
		if changed and (changed.exchange or changed.gems or changed.petBag or changed.gear) then
			Runtime.uiDirty.trades = true; Runtime.uiDirty.bag = true
			if changed.petBag or changed.gear then buildWholePoolQueues() end
			Runtime.wakeTradeLoop = true
			task.spawn(collectAndProcessOffers); triggerUiRefresh()
		end
	end)
end

-- Movement-Only Live Chart Monitor (Zero Cooldown, Updates Strictly on Actual Movement!)
task.spawn(function()
	local lastMovSeen = -1
	local lastUiClock = 0
	while isActive() do
		local pd = Util.getPData(); local ex = Util.getEx(pd)
		local liveTotalPnl = Runtime.sessionRealizedNet + computeUnrealizedPnl(ex)
		local targetPulse = (Runtime.topGemsPerHr > 0) and Runtime.topGemsPerHr or ((Runtime.marketPulse.avgDemand or 0) * 100)
		local pnlMoved = (Runtime.lastRecordedProfit == nil) or (math.abs(liveTotalPnl - Runtime.lastRecordedProfit) >= 1)
		local mktMoved = (Runtime.movementVersion ~= lastMovSeen)

		if mktMoved or pnlMoved then
			lastMovSeen = Runtime.movementVersion
			Runtime.pulseEmaVal = (Runtime.pulseEmaVal > 0) and (Runtime.pulseEmaVal * 0.72 + targetPulse * 0.28) or targetPulse
			if mktMoved and (Runtime.lastRecordedPulse == nil or math.abs(Runtime.pulseEmaVal - Runtime.lastRecordedPulse) >= 1) then
				Runtime.lastRecordedPulse = Runtime.pulseEmaVal
				Util.pushHist(Runtime.pulse1sSeries, Runtime.pulseEmaVal, 30)
				Util.savePoint("pulse", Runtime.pulseEmaVal)
			end
			if pnlMoved then
				Runtime.lastRecordedProfit = liveTotalPnl
				Util.pushHist(Runtime.profit1sSeries, liveTotalPnl, 30)
				Util.savePoint("profit", liveTotalPnl)
			end
			Runtime.uiDirty.charts = true
			triggerUiRefresh()
			lastUiClock = os.clock()
		elseif (os.clock() - lastUiClock) >= 0.8 then
			-- Refresh HUD clocks / timers only without pushing flat points to graphs
			triggerUiRefresh()
			lastUiClock = os.clock()
		end
		task.wait(0.12)
	end
end)

-- Auto reconnect: rejoin after a disconnect, then start the script again
task.spawn(function()
	local GuiService, TeleportService = game:GetService("GuiService"), game:GetService("TeleportService")
	local busy, link = false, nil
	link = GuiService.ErrorMessageChanged:Connect(function(msg)
		if not isActive() then link:Disconnect(); return end
		if busy or msg == "" or MemoryDB.config.autoReconnect == false then return end
		local m = string.lower(msg)
		-- leave kicks, bans and logins from another device alone
		if m:find("kick") or m:find("banned") or m:find("same account") then return end
		busy = true
		pcall(flushAllJson, true) -- save costs and settings first
		local queue = queue_on_teleport or (syn and syn.queue_on_teleport)
		if queue and isfile and isfile("APL_ExchangeKernel.luau") then
			if queue and hasRead and hasIsFile and isfile("APL_ExchangeKernel.luau") then
			local okR, kernelSrc = pcall(readfile, "APL_ExchangeKernel.luau")
			if okR and type(kernelSrc) == "string" and #kernelSrc > 0 and type(loadstring) == "function" then
				local fn, err = loadstring(kernelSrc, "APL_ExchangeKernel_Resume")
				if type(fn) == "function" then
					pcall(queue, function() fn() end)
				else
					warn("[APL Kernel] Resume compile failed: " .. tostring(err or "unknown"))
				end
			end
		end
		end
		for try = 1, 30 do
			if not isActive() or MemoryDB.config.autoReconnect == false then break end
			task.wait(math.min(10 * try, 60))
			pcall(function() TeleportService:Teleport(game.PlaceId, Players.LocalPlayer) end)
		end
		busy = false
	end)
end)

-- Concurrent Whole-Pool Scanner + Race-Free Per-Worker Telemetry + Incremental Cache Aggregator
task.spawn(function()
	syncHistoryBootstrap(false); refreshBatchGuidesParallel(); buildWholePoolQueues(); rebuildRankings(); recordEquityPoint()
	if MemoryDB.config.autoSellStartup then executeSelectedInventorySells(false) end
	triggerUiRefresh()

	local workerDone = table.create(12, 0)
	local workerErrs = table.create(12, 0)
	local cycleStart = os.clock()

	for workerId = 1, 12 do
		task.spawn(function()
			local isSnipeWorker = (workerId <= 2)
			while isActive() do
				if workerId <= Runtime.scanWorkersActive then
					local job, wrapped = popNextScanJob(isSnipeWorker)
					if wrapped then
						Runtime.scanCycleSec = os.clock() - cycleStart; cycleStart = os.clock()
						Runtime.needResort = true
					end
					if job then
						local ok, s, res = pcall(function() return Rem.Guide:InvokeServer(job.key, job.g, job.l) end)
						if ok and s and type(res) == "table" then
							workerErrs[workerId] = 0; Runtime.scannerHealth = "LIVE"; Runtime.lastScanTickAt = os.clock()
							workerDone[workerId] += 1
							recordMarketSample(Util.glTag(job.key, job.g, job.l), job.info, job.g, job.l, res)
						else
							workerErrs[workerId] += 1
							if workerErrs[workerId] >= 4 then
								Runtime.scannerHealth = "ADAPTING"; Runtime.scanWorkersActive = math.max(3, math.floor(Runtime.scanWorkersActive / 2))
								workerErrs[workerId] = 0; task.wait(1.2)
							end
						end
					else task.wait() end
				else task.wait() end
			end
		end)
	end

	-- all items in batches, back to back: a moved guide price jumps that item to the front of the scan
	task.spawn(function()
		local retry = 1
		while isActive() do
			local ok, got = pcall(refreshBatchGuidesParallel)
			-- nothing fetched (refused or failed): back off, asking again at once would get nothing
			if ok and (got or 0) > 0 then retry = 1; task.wait() else task.wait(retry); retry = math.min(retry * 2, 20) end
		end
	end)

	-- Telemetry, Summary Aggregator & Watchdog Loop
	task.spawn(function()
		local lastSampleClock = os.clock()
		local lastSummaryClock = os.clock()
		while isActive() do
			task.wait(0.35)
			local nowC = os.clock()
			if Runtime.needResort and (nowC - lastSummaryClock) >= 0.40 then
				rebuildSummariesFromCache()
				lastSummaryClock = nowC
			end
			if (nowC - lastSampleClock) >= 2.0 then
				local totDone, totErr = 0, 0
				for i = 1, 12 do totDone += workerDone[i]; workerDone[i] = 0; totErr += workerErrs[i] end
				Runtime.scanSpeedPerSec = totDone / math.max(0.1, nowC - lastSampleClock)
				lastSampleClock = nowC
				if totErr == 0 and Runtime.scanWorkersActive < 12 then Runtime.scanWorkersActive += 1 end
			end
			if (nowC - Runtime.lastScanTickAt) >= 16 then
				Runtime.scannerHealth = "RECOVERING"; Runtime.scanWorkersActive = 12; buildWholePoolQueues()
			end
		end
	end)
end)

task.spawn(function()
end)

-- Event-Woken Execution Loop (acts immediately when scanner spots opportunity!)
task.spawn(function()
	local lastMaintAt = 0
	while isActive() do
		local nowC = os.clock()
		if Runtime.wakeTradeLoop or (nowC - lastMaintAt) >= 1.0 then
			Runtime.wakeTradeLoop = false
			lastMaintAt = nowC
			collectAndProcessOffers()
			processWaitingToSellQueue()
			processPostMortems()
			if MemoryDB.config.autoSellStartup then executeSelectedInventorySells(false) end
			if MemoryDB.config.enabled or MemoryDB.config.autoSellStartup then manageLivePositions() end
			if MemoryDB.config.enabled and MemoryDB.config.speedMode ~= "NONE" then executeNextTradeIfFree() end

			if (nowC - lastFlush.memory) >= 20 then flushJson("memory", false) end
			if (nowC - lastFlush.learning) >= 30 then flushJson("learning", false) end
			if (nowC - lastFlush.market) >= 45 then flushJson("market", false) end
		end
		task.wait(0.10)
	end
	flushAllJson(true)
end)
