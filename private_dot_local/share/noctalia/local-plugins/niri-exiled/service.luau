--!nonstrict
-- niri-exiled background service: subscribes to the backend's SSE `/status-stream`
-- for instant event-driven updates (reconnecting automatically on `update()`),
-- and dispatches lifecycle & overlay control commands from the bar widget and panel.

local STATE_KEY = "niri_exiled_snapshot"
local COMMAND_KEY = "niri_exiled_command"
local STREAM_URL = "http://127.0.0.1:8584/status-stream"
local STATUS_TIMEOUT_MS = 4000
local ACTION_TIMEOUT_MS = 8000
local STUCK_SEC = 12

local snapshot = {
  status = "loading", -- "loading" | "stopped" | "running" | "active"
  running = false,
  gameDetected = false,
  gameFocused = false,
  league = "",
  hostRunning = false,
  keyInjector = "",
  clipboardWatch = false,
  clipboardWatchEnabled = false,
  cookies = 0,
  tradeHealthStatus = "missing", -- "ok" | "expiring" | "missing"
  clientLogActive = false,
  currencyRates = nil,
  divineChange7d = nil,
  latestWhisper = nil,
  sessionSummary = nil,
  liveSniperSummary = nil,
  busy = false,
  actionBusy = false,
  error = "",
  updatedAt = 0,
  revision = 0,
}

local streamHandle = nil
local actionPending = false
local actionStartedAt = 0

local function trim(v)
  return noctalia.string.trim(tostring(v or ""))
end

local function nowSec()
  if type(noctalia.nowMs) == "function" then
    local ms = noctalia.nowMs()
    if type(ms) == "number" and ms > 0 then
      return math.floor(ms / 1000)
    end
  end
  return os.time()
end

local function cfgInt(key, fallback, minVal, maxVal)
  local n = tonumber(noctalia.getConfig(key)) or fallback
  return math.max(minVal, math.min(maxVal, math.floor(n)))
end

local function reconnectIntervalMs()
  return cfgInt("refresh_interval", 5, 2, 60) * 1000
end

local function publish()
  snapshot.busy = false
  snapshot.actionBusy = actionPending
  snapshot.revision += 1
  noctalia.state.set(STATE_KEY, snapshot)
end

local function setStopped(errText)
  snapshot.status = "stopped"
  snapshot.running = false
  snapshot.gameDetected = false
  snapshot.gameFocused = false
  snapshot.league = ""
  snapshot.hostRunning = false
  snapshot.keyInjector = ""
  snapshot.clipboardWatch = false
  snapshot.clipboardWatchEnabled = false
  snapshot.cookies = 0
  snapshot.tradeHealthStatus = "missing"
  snapshot.clientLogActive = false
  snapshot.currencyRates = nil
  snapshot.divineChange7d = nil
  snapshot.latestWhisper = nil
  snapshot.sessionSummary = nil
  snapshot.liveSniperSummary = nil
  snapshot.error = errText or ""
  snapshot.updatedAt = nowSec()
end

local function applyStatus(data)
  local st = type(data.state) == "table" and data.state or {}
  local running = st.running == true
  if not running then
    setStopped("")
    return
  end

  local detected = st.gameDetected == true
  local focused = st.gameFocused == true
  local th = type(data.tradeHealth) == "table" and data.tradeHealth or {}

  snapshot.running = true
  snapshot.gameDetected = detected
  snapshot.gameFocused = focused
  snapshot.league = type(st.league) == "string" and trim(st.league) or ""
  snapshot.hostRunning = st.hostRunning == true
  snapshot.keyInjector = type(data.keyInjector) == "string" and trim(data.keyInjector) or ""
  snapshot.clipboardWatch = data.clipboardWatch == true
  snapshot.clipboardWatchEnabled = data.clipboardWatchEnabled == true
  snapshot.cookies = tonumber(data.cookies) or 0
  snapshot.tradeHealthStatus = type(th.status) == "string" and th.status or "missing"
  snapshot.clientLogActive = data.clientLogActive == true
  if type(data.currencyRates) == "table" then
    snapshot.currencyRates = {
      league = type(data.currencyRates.league) == "string" and data.currencyRates.league or "",
      divineInExalted = tonumber(data.currencyRates.divineInExalted),
      divineInChaos = tonumber(data.currencyRates.divineInChaos),
      chaosInExalted = tonumber(data.currencyRates.chaosInExalted),
    }
  else
    snapshot.currencyRates = nil
  end
  local chg = tonumber(data.divineChange7d)
  snapshot.divineChange7d = (type(chg) == "number" and chg == chg) and chg or nil
  snapshot.latestWhisper = nil
  if type(data.recentWhispers) == "table" and #data.recentWhispers > 0 then
    local pick = nil
    for _, w in ipairs(data.recentWhispers) do
      if type(w) == "table" and w.isTrade == true then
        pick = w
        break
      end
    end
    pick = pick or data.recentWhispers[1]
    if type(pick) == "table" and type(pick.from) == "string" then
      snapshot.latestWhisper = {
        from = pick.from,
        message = type(pick.message) == "string" and pick.message or "",
        isTrade = pick.isTrade == true,
      }
    end
  end
  if type(data.sessionSummary) == "table" then
    snapshot.sessionSummary = {
      currentZone = type(data.sessionSummary.currentZone) == "string" and data.sessionSummary.currentZone or "",
      currentZoneKind = type(data.sessionSummary.currentZoneKind) == "string" and data.sessionSummary.currentZoneKind or "",
      mapsCompleted = tonumber(data.sessionSummary.mapsCompleted) or 0,
      averageClearSec = tonumber(data.sessionSummary.averageClearSec),
      mappingRatio = tonumber(data.sessionSummary.mappingRatio) or 0,
    }
  else
    snapshot.sessionSummary = nil
  end
  if type(data.liveSniperSummary) == "table" then
    local lss = data.liveSniperSummary
    local latestHit = nil
    if type(lss.latestHit) == "table" then
      local lh = lss.latestHit
      local searchName = type(lh.searchName) == "string" and lh.searchName or ""
      local itemName = type(lh.itemName) == "string" and lh.itemName or ""
      local priceLabel = type(lh.priceLabel) == "string" and lh.priceLabel or ""
      if searchName ~= "" or itemName ~= "" or priceLabel ~= "" then
        latestHit = {
          searchName = searchName,
          itemName = itemName,
          priceLabel = priceLabel,
        }
      end
    end
    snapshot.liveSniperSummary = {
      activeSubscriptions = tonumber(lss.activeSubscriptions) or 0,
      hitsCount = tonumber(lss.hitsCount) or 0,
      latestHit = latestHit,
    }
  else
    snapshot.liveSniperSummary = nil
  end
  snapshot.status = (detected or focused) and "active" or "running"
  snapshot.error = ""
  snapshot.updatedAt = nowSec()
end

local function stopStream()
  if streamHandle then
    streamHandle.stop()
    streamHandle = nil
  end
end

local function handleSseLine(line)
  if type(line) ~= "string" then
    return
  end
  if string.sub(line, 1, 5) ~= "data:" then
    return
  end
  local payload = trim(string.sub(line, 6))
  if payload == "" then
    return
  end
  local ok, data = pcall(noctalia.json.decode, payload)
  if ok and type(data) == "table" then
    applyStatus(data)
    publish()
  end
end

local function startStream()
  if streamHandle then
    return true
  end
  local handle
  handle = noctalia.httpStream({
    url = STREAM_URL,
    headers = {
      "Accept: text/event-stream",
    },
  }, handleSseLine, function(_result)
    if streamHandle ~= handle then
      return
    end
    streamHandle = nil
    setStopped("")
    publish()
  end)
  if handle then
    streamHandle = handle
    return true
  end
  setStopped("")
  publish()
  return false
end

local function reconnectStream()
  stopStream()
  startStream()
end

local function runAction(cmdLine, reconnectAfter, timeoutMs)
  local now = nowSec()
  if actionPending and actionStartedAt > 0 and (now - actionStartedAt) >= STUCK_SEC then
    actionPending = false
    actionStartedAt = 0
  end
  if actionPending then
    return
  end

  actionPending = true
  actionStartedAt = now
  snapshot.error = ""
  publish()

  local started = noctalia.runAsync(cmdLine, function(res)
    actionPending = false
    actionStartedAt = 0

    if not res or res.timedOut then
      snapshot.error = noctalia.tr("errors.command_timeout")
    elseif res.exitCode ~= 0 then
      local msg = trim(res.stderr)
      if msg == "" then
        msg = trim(res.stdout)
      end
      snapshot.error = msg ~= "" and msg or noctalia.tr("errors.command_failed")
    else
      snapshot.error = ""
    end

    publish()
    if reconnectAfter then
      reconnectStream()
    end
  end, timeoutMs or ACTION_TIMEOUT_MS)

  if not started then
    actionPending = false
    actionStartedAt = 0
    snapshot.error = noctalia.tr("errors.command_failed")
    publish()
  end
end

local function dispatchAction(action)
  if action == "refresh" or action == "panel_opened" then
    if not streamHandle then
      startStream()
    end
  elseif action == "start" then
    runAction("niri-exiled start && sleep 0.35", true, ACTION_TIMEOUT_MS)
  elseif action == "stop" then
    stopStream()
    runAction("niri-exiled stop", false, ACTION_TIMEOUT_MS)
  elseif action == "restart" then
    stopStream()
    runAction("niri-exiled restart && sleep 0.35", true, ACTION_TIMEOUT_MS)
  elseif action == "open-settings" then
    runAction("niri-exiled ctl open-settings", false, STATUS_TIMEOUT_MS)
  elseif action == "open-browser" or action == "refresh-trade-login" then
    runAction("niri-exiled ctl open-browser https://www.pathofexile.com/trade2", false, STATUS_TIMEOUT_MS)
  elseif action == "toggle-overlay" then
    runAction("niri-exiled ctl toggle-overlay", false, STATUS_TIMEOUT_MS)
  elseif action == "refresh-rates" then
    runAction("niri-exiled ctl refresh-rates", false, ACTION_TIMEOUT_MS)
  elseif action == "whisper-invite" then
    runAction("niri-exiled ctl whisper-reply invite", false, STATUS_TIMEOUT_MS)
  elseif action == "whisper-trade" then
    runAction("niri-exiled ctl whisper-reply trade", false, STATUS_TIMEOUT_MS)
  elseif action == "whisper-ty" then
    runAction("niri-exiled ctl whisper-reply ty", false, STATUS_TIMEOUT_MS)
  end
end

local function handleCommand(cmd)
  if type(cmd) ~= "table" or type(cmd.action) ~= "string" then
    return
  end
  dispatchAction(cmd.action)
end

noctalia.state.watch(COMMAND_KEY, handleCommand)
noctalia.setUpdateInterval(reconnectIntervalMs())
startStream()

function update()
  if not streamHandle then
    startStream()
  end
end

function onConfigChanged()
  noctalia.setUpdateInterval(reconnectIntervalMs())
  if not streamHandle then
    startStream()
  end
end

function onIpc(event, _payload)
  if type(event) == "string" then
    dispatchAction(event)
  end
end
