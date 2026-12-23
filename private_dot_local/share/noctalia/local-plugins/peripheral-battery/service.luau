--!nonstrict
-- Peripheral Battery background service: polls mouse, headset, and Bluetooth
-- peripherals asynchronously via probe.py and publishes shared plugin state.

local STATE_KEY = "peripheral_battery_snapshot"
local COMMAND_KEY = "peripheral_battery_command"
local PROBE_PATH = "~/.local/share/noctalia/local-plugins/peripheral-battery/probe.py"
local STUCK_SEC = 20

local snapshot = {
  timestamp = 0,
  busy = false,
  mouse = nil,
  headset = nil,
  earbuds = nil,
  keyboard = nil,
  error = "",
  revision = 0,
}

local pending = false
local startedAt = 0

local function shellQuote(v)
  return "'" .. tostring(v):gsub("'", "'\\''") .. "'"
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
  return cfgInt("refresh_interval", 30, 10, 300) * 1000
end

local function publish()
  snapshot.busy = pending
  snapshot.revision += 1
  noctalia.state.set(STATE_KEY, snapshot)
end

local function runProbe(quick)
  local now = nowSec()
  if pending and startedAt > 0 and (now - startedAt) >= STUCK_SEC then
    pending = false
    startedAt = 0
  end
  if pending then
    return
  end

  pending = true
  startedAt = now
  publish()

  local script = noctalia.expandPath(PROBE_PATH)
  local cmd = "python3 " .. shellQuote(script) .. (quick and " --quick" or "")

  local started = noctalia.runAsync(cmd, function(res)
    pending = false
    startedAt = 0
    if not res or res.exitCode ~= 0 or res.timedOut then
      snapshot.error = noctalia.string.trim(tostring(res and res.stderr or "probe failed"))
      publish()
      return
    end
    local ok, data = pcall(noctalia.json.decode, res.stdout or "")
    if ok and type(data) == "table" then
      snapshot.timestamp = data.timestamp or nowSec()
      snapshot.mouse = type(data.mouse) == "table" and data.mouse or nil
      snapshot.headset = type(data.headset) == "table" and data.headset or nil
      snapshot.earbuds = type(data.earbuds) == "table" and data.earbuds or nil
      snapshot.keyboard = type(data.keyboard) == "table" and data.keyboard or nil
      snapshot.error = ""
    else
      snapshot.error = "invalid probe JSON"
    end
    publish()
  end, 16000)

  if not started then
    pending = false
    startedAt = 0
    snapshot.error = "failed to start probe.py"
    publish()
  end
end

local function handleCommand(cmd)
  if type(cmd) ~= "table" or type(cmd.action) ~= "string" then
    return
  end
  if cmd.action == "refresh" then
    runProbe(false)
  elseif cmd.action == "quick" then
    runProbe(true)
  end
end

noctalia.state.watch(COMMAND_KEY, handleCommand)
noctalia.setUpdateInterval(refreshIntervalMs())
runProbe(false)

function update()
  runProbe(false)
end

function onConfigChanged()
  noctalia.setUpdateInterval(refreshIntervalMs())
  runProbe(false)
end

function onIpc(event, _payload)
  if event == "refresh" then
    runProbe(false)
  end
end
