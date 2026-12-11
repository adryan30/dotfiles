--!nonstrict
-- Network Health background service: periodic lightweight quick probes and
-- on-demand full hop-by-hop + IPv6 + website diagnostics via probe.py.

local STATE_KEY = "net_health_snapshot"
local COMMAND_KEY = "net_health_command"
local PROBE_PATH = "~/.local/share/noctalia/local-plugins/net-health/probe.py"
local STUCK_SEC = 25

local snapshot = {
  status = "loading",
  iface = "",
  gateway = { host = "", loss = 0, rtt_ms = nil, ok = false },
  external = { host = "8.8.8.8", loss = 0, rtt_ms = nil, ok = false },
  external_note = "",
  dns = { server = "8.8.8.8", ok = 0, total = 0, fail = 0, avg_ms = nil },
  dns_cf = nil,
  resolved = { current_dns = "", tcp_retrans = nil, delta_retrans = 0 },
  hops = {},
  first_bad_hop = nil,
  destinations = {},
  web = {},
  quickBusy = false,
  fullBusy = false,
  quickUpdatedAt = 0,
  fullUpdatedAt = 0,
  error = "",
  revision = 0,
}

local quickPending = false
local quickStartedAt = 0
local fullPending = false
local fullStartedAt = 0
local prevTcpRetrans = nil

local function trim(v)
  return noctalia.string.trim(tostring(v or ""))
end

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

local function cfgString(key, fallback)
  local v = trim(noctalia.getConfig(key))
  return v ~= "" and v or fallback
end

local function cfgInt(key, fallback, minVal, maxVal)
  local n = tonumber(noctalia.getConfig(key)) or fallback
  return math.max(minVal, math.min(maxVal, math.floor(n)))
end

local function refreshIntervalMs()
  return cfgInt("refresh_interval", 20, 10, 120) * 1000
end

local function probeCommand(mode)
  local script = noctalia.expandPath(PROBE_PATH)
  local parts = {
    "python3",
    shellQuote(script),
    shellQuote(mode),
    "--target-v4", shellQuote(cfgString("target_v4", "8.8.8.8")),
    "--target-v4-fallback", shellQuote(cfgString("target_v4_fallback", "9.9.9.9")),
    "--target-v6", shellQuote(cfgString("target_v6", "2001:4860:4860::8888")),
    "--count", tostring(cfgInt("ping_count", 8, 4, 20)),
    "--warn-rtt", tostring(cfgInt("warn_rtt_ms", 150, 30, 1000)),
  }
  return table.concat(parts, " ")
end

local function publish()
  snapshot.quickBusy = quickPending
  snapshot.fullBusy = fullPending
  snapshot.revision += 1
  noctalia.state.set(STATE_KEY, snapshot)
end

local function applyCommon(data)
  snapshot.status = data.status or "error"
  snapshot.iface = data.iface or ""
  if type(data.gateway) == "table" then
    snapshot.gateway = data.gateway
  end
  if type(data.external) == "table" then
    snapshot.external = data.external
  end
  snapshot.external_note = type(data.external_note) == "string" and data.external_note or ""
  if type(data.dns) == "table" then
    snapshot.dns = data.dns
  end
  if type(data.resolved) == "table" then
    local curRetrans = tonumber(data.resolved.tcp_retrans)
    local delta = 0
    if curRetrans ~= nil and prevTcpRetrans ~= nil and curRetrans >= prevTcpRetrans then
      delta = curRetrans - prevTcpRetrans
    end
    if curRetrans ~= nil then
      prevTcpRetrans = curRetrans
    end
    snapshot.resolved = {
      current_dns = data.resolved.current_dns or "",
      tcp_retrans = curRetrans,
      delta_retrans = delta,
    }
  end
  snapshot.error = ""
end

local function runQuick()
  local now = nowSec()
  if quickPending and quickStartedAt > 0 and (now - quickStartedAt) >= STUCK_SEC then
    quickPending = false
    quickStartedAt = 0
  end
  if quickPending or fullPending then
    return
  end

  quickPending = true
  quickStartedAt = now
  publish()

  local started = noctalia.runAsync(probeCommand("quick"), function(res)
    quickPending = false
    quickStartedAt = 0
    if not res or res.exitCode ~= 0 or res.timedOut then
      snapshot.error = trim(res and res.stderr or "quick probe failed")
      if snapshot.quickUpdatedAt == 0 then
        snapshot.status = "error"
      end
      publish()
      return
    end
    local ok, data = pcall(noctalia.json.decode, res.stdout or "")
    if ok and type(data) == "table" then
      applyCommon(data)
      snapshot.quickUpdatedAt = data.timestamp or nowSec()
    else
      snapshot.error = "invalid probe JSON"
    end
    publish()
  end, 12000)

  if not started then
    quickPending = false
    quickStartedAt = 0
    snapshot.error = "failed to start probe.py"
    publish()
  end
end

local function runFull()
  local now = nowSec()
  if fullPending and fullStartedAt > 0 and (now - fullStartedAt) >= STUCK_SEC then
    fullPending = false
    fullStartedAt = 0
  end
  if fullPending then
    return
  end

  fullPending = true
  fullStartedAt = now
  publish()

  local started = noctalia.runAsync(probeCommand("full"), function(res)
    fullPending = false
    fullStartedAt = 0
    if not res or res.exitCode ~= 0 or res.timedOut then
      snapshot.error = trim(res and res.stderr or "full trace failed")
      publish()
      return
    end
    local ok, data = pcall(noctalia.json.decode, res.stdout or "")
    if ok and type(data) == "table" then
      applyCommon(data)
      if type(data.dns_cf) == "table" then
        snapshot.dns_cf = data.dns_cf
      end
      snapshot.hops = type(data.hops) == "table" and data.hops or {}
      snapshot.first_bad_hop = type(data.first_bad_hop) == "table" and data.first_bad_hop or nil
      snapshot.destinations = type(data.destinations) == "table" and data.destinations or {}
      snapshot.web = type(data.web) == "table" and data.web or {}
      local ts = data.timestamp or nowSec()
      snapshot.quickUpdatedAt = ts
      snapshot.fullUpdatedAt = ts
    else
      snapshot.error = "invalid full trace JSON"
    end
    publish()
  end, 22000)

  if not started then
    fullPending = false
    fullStartedAt = 0
    snapshot.error = "failed to start full trace"
    publish()
  end
end

local function fmtRtt(v)
  if type(v) ~= "number" then
    return "--"
  end
  return string.format("%.1f ms", v)
end

local function buildReport()
  local lines = {}
  local ts = snapshot.fullUpdatedAt > 0 and snapshot.fullUpdatedAt or snapshot.quickUpdatedAt
  local timeStr = ts > 0 and noctalia.formatTime("%Y-%m-%d %H:%M:%S", ts) or "n/a"
  table.insert(lines, `Network Health Report ({timeStr})`)
  table.insert(lines, `Interface: {snapshot.iface ~= "" and snapshot.iface or "none"} | Status: {snapshot.status}`)
  if snapshot.first_bad_hop then
    local b = snapshot.first_bad_hop
    local hostPart = (b.host and b.host ~= "") and ` ({b.host})` or ""
    table.insert(lines, `First degraded hop: #{b.ttl} {b.ip}{hostPart} - {b.loss}% packet loss`)
  end
  table.insert(lines, "")
  table.insert(lines, `Gateway ({snapshot.gateway.host}): {snapshot.gateway.loss}% loss, {fmtRtt(snapshot.gateway.rtt_ms)}`)
  table.insert(lines, `External ({snapshot.external.host}): {snapshot.external.loss}% loss, {fmtRtt(snapshot.external.rtt_ms)}`)
  if snapshot.external_note and snapshot.external_note ~= "" then
    table.insert(lines, `Note: {snapshot.external_note}`)
  end
  if snapshot.dns and (snapshot.dns.total or 0) > 0 then
    table.insert(lines, `DNS UDP @{snapshot.dns.server}: {snapshot.dns.ok}/{snapshot.dns.total} ok`)
  end
  if snapshot.dns_cf and (snapshot.dns_cf.total or 0) > 0 then
    table.insert(lines, `DNS UDP @{snapshot.dns_cf.server}: {snapshot.dns_cf.ok}/{snapshot.dns_cf.total} ok`)
  end
  if snapshot.resolved and snapshot.resolved.current_dns ~= "" then
    table.insert(lines, `Active DNS: {snapshot.resolved.current_dns}`)
  end
  if snapshot.resolved and snapshot.resolved.tcp_retrans ~= nil then
    table.insert(lines, `TCP retransmits: {snapshot.resolved.tcp_retrans} (+{snapshot.resolved.delta_retrans or 0} since last check)`)
  end
  if type(snapshot.hops) == "table" and #snapshot.hops > 0 then
    table.insert(lines, "")
    table.insert(lines, "Hops:")
    for _, h in ipairs(snapshot.hops) do
      local hostPart = (h.host and h.host ~= "") and ` ({h.host})` or ""
      table.insert(lines, string.format("  #%d %-15s%s  loss=%.0f%%  rtt=%s", h.ttl, h.ip, hostPart, h.loss or 0, fmtRtt(h.rtt_ms)))
    end
  end
  if type(snapshot.destinations) == "table" and #snapshot.destinations > 0 then
    table.insert(lines, "")
    table.insert(lines, "IPv4 / IPv6 Targets:")
    for _, d in ipairs(snapshot.destinations) do
      table.insert(lines, string.format("  %-26s  loss=%.0f%%  rtt=%s", d.label, d.loss or 0, fmtRtt(d.rtt_ms)))
    end
  end
  if type(snapshot.web) == "table" and #snapshot.web > 0 then
    table.insert(lines, "")
    table.insert(lines, "Websites:")
    for _, w in ipairs(snapshot.web) do
      if w.ok then
        table.insert(lines, string.format("  %-20s  HTTP %s  total=%dms (dns=%d conn=%d tls=%d)", w.url, w.code, w.total_ms, w.dns_ms, w.conn_ms, w.tls_ms))
      else
        table.insert(lines, string.format("  %-20s  TIMEOUT (%dms)", w.url, w.total_ms))
      end
    end
  end
  return table.concat(lines, "\n")
end

local function handleCommand(cmd)
  if type(cmd) ~= "table" or type(cmd.action) ~= "string" then
    return
  end
  if cmd.action == "quick" then
    runQuick()
  elseif cmd.action == "full" then
    runFull()
  elseif cmd.action == "panel_opened" then
    local age = nowSec() - (snapshot.fullUpdatedAt or 0)
    if snapshot.fullUpdatedAt == 0 or age >= 60 then
      runFull()
    else
      runQuick()
    end
  elseif cmd.action == "copy_report" then
    noctalia.copyToClipboard(buildReport(), "text/plain")
    noctalia.notify(noctalia.tr("title"), noctalia.tr("panel.copied"))
  end
end

noctalia.state.watch(COMMAND_KEY, handleCommand)
noctalia.setUpdateInterval(refreshIntervalMs())
runQuick()

function update()
  runQuick()
end

function onConfigChanged()
  noctalia.setUpdateInterval(refreshIntervalMs())
  runQuick()
end

function onIpc(event, _payload)
  if event == "quick" then
    runQuick()
  elseif event == "full" then
    runFull()
  end
end
