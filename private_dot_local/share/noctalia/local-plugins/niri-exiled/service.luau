--!nonstrict
-- niri-exiled background service: polls `niri-exiled ctl status` and dispatches
-- lifecycle & overlay control commands from the bar widget and popup panel.

local STATE_KEY = "niri_exiled_snapshot"
local COMMAND_KEY = "niri_exiled_command"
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
  busy = false,
  actionBusy = false,
  error = "",
  updatedAt = 0,
  revision = 0,
}

local pollPending = false
local pollStartedAt = 0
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

local function refreshIntervalMs()
  return cfgInt("refresh_interval", 5, 2, 60) * 1000
end

local function publish()
  snapshot.busy = pollPending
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
  snapshot.running = true
  snapshot.gameDetected = detected
  snapshot.gameFocused = focused
  snapshot.league = type(st.league) == "string" and trim(st.league) or ""
  snapshot.hostRunning = st.hostRunning == true
  snapshot.keyInjector = type(data.keyInjector) == "string" and trim(data.keyInjector) or ""
  snapshot.clipboardWatch = data.clipboardWatch == true
  snapshot.clipboardWatchEnabled = data.clipboardWatchEnabled == true
  snapshot.cookies = tonumber(data.cookies) or 0
  snapshot.status = (detected or focused) and "active" or "running"
  snapshot.error = ""
  snapshot.updatedAt = nowSec()
end

local function pollStatus()
  local now = nowSec()
  if pollPending and pollStartedAt > 0 and (now - pollStartedAt) >= STUCK_SEC then
    pollPending = false
    pollStartedAt = 0
  end
  if pollPending then
    return
  end

  pollPending = true
  pollStartedAt = now
  publish()

  local started = noctalia.runAsync("niri-exiled ctl status", function(res)
    pollPending = false
    pollStartedAt = 0

    if not res or res.exitCode ~= 0 or res.timedOut then
      setStopped("")
      publish()
      return
    end

    local ok, data = pcall(noctalia.json.decode, res.stdout or "")
    if ok and type(data) == "table" then
      applyStatus(data)
    else
      setStopped("")
    end
    publish()
  end, STATUS_TIMEOUT_MS)

  if not started then
    pollPending = false
    pollStartedAt = 0
    setStopped("")
    publish()
  end
end

local function runAction(cmdLine, refreshAfter, timeoutMs)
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
    if refreshAfter then
      pollStatus()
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
    pollStatus()
  elseif action == "start" then
    runAction("niri-exiled start && sleep 0.35", true, ACTION_TIMEOUT_MS)
  elseif action == "stop" then
    runAction("niri-exiled stop", true, ACTION_TIMEOUT_MS)
  elseif action == "restart" then
    runAction("niri-exiled restart && sleep 0.35", true, ACTION_TIMEOUT_MS)
  elseif action == "open-settings" then
    runAction("niri-exiled ctl open-settings", false, STATUS_TIMEOUT_MS)
  elseif action == "open-browser" then
    runAction("niri-exiled ctl open-browser", false, STATUS_TIMEOUT_MS)
  elseif action == "toggle-overlay" then
    runAction("niri-exiled ctl trigger toggle-overlay", false, STATUS_TIMEOUT_MS)
  end
end

local function handleCommand(cmd)
  if type(cmd) ~= "table" or type(cmd.action) ~= "string" then
    return
  end
  dispatchAction(cmd.action)
end

noctalia.state.watch(COMMAND_KEY, handleCommand)
noctalia.setUpdateInterval(refreshIntervalMs())
pollStatus()

function update()
  pollStatus()
end

function onConfigChanged()
  noctalia.setUpdateInterval(refreshIntervalMs())
  pollStatus()
end

function onIpc(event, _payload)
  if type(event) == "string" then
    dispatchAction(event)
  end
end
