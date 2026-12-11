--!nonstrict
-- Network Health bar widget: shows packet loss, latency, and DNS status at a glance.

local PANEL_ID = "potato/net-health:panel"
local STATE_KEY = "net_health_snapshot"
local COMMAND_KEY = "net_health_command"

local snapshot = noctalia.state.get(STATE_KEY) or {
  status = "loading",
  gateway = { host = "", loss = 0, rtt_ms = nil },
  external = { host = "1.1.1.1", loss = 0, rtt_ms = nil },
  dns = { server = "8.8.8.8", ok = 0, total = 0, fail = 0 },
  resolved = { current_dns = "", tcp_retrans = nil, delta_retrans = 0 },
}

local requestId = 0

local function cfgString(key, fallback)
  local v = noctalia.getConfig(key)
  return type(v) == "string" and v or fallback
end

local function fmtRttShort(ms)
  if type(ms) ~= "number" then
    return "--"
  end
  return string.format("%.0fms", ms)
end

local function fmtLoss(loss)
  return string.format("%.0f%%", tonumber(loss) or 0)
end

local function hostSummary(h)
  if type(h) ~= "table" or (h.host or "") == "" then
    return "n/a"
  end
  if (tonumber(h.loss) or 100) >= 100 then
    return "100% loss"
  end
  return `{fmtLoss(h.loss)} loss · {fmtRttShort(h.rtt_ms)}`
end

local function dnsSummary()
  local d = snapshot.dns
  local parts = {}
  if type(d) == "table" and (tonumber(d.total) or 0) > 0 then
    table.insert(parts, `{d.ok}/{d.total} ok (@{d.server})`)
  end
  local r = snapshot.resolved
  if type(r) == "table" and r.delta_retrans ~= nil and r.delta_retrans > 0 then
    table.insert(parts, `+{r.delta_retrans} TCP retrans`)
  end
  return #parts > 0 and table.concat(parts, " · ") or "n/a"
end

local function render()
  local st = snapshot.status or "loading"
  local okColor = cfgString("ok_color", "tertiary")
  local compactHealthy = noctalia.getConfig("compact_when_healthy") == true

  local glyph = "activity"
  local iconColor = "on_surface_variant"
  local text = ""
  local textColor = "on_surface"
  local showDot = false
  local dotColor = "error"

  if st == "ok" then
    glyph = "activity"
    iconColor = okColor
    if not compactHealthy and type(snapshot.external) == "table" and snapshot.external.rtt_ms ~= nil then
      text = fmtRttShort(snapshot.external.rtt_ms)
      textColor = "on_surface_variant"
    end
  elseif st == "high_latency" then
    glyph = "activity"
    iconColor = "primary"
    text = fmtRttShort(snapshot.external and snapshot.external.rtt_ms)
    textColor = "primary"
    showDot = true
    dotColor = "primary"
  elseif st == "wan_loss" then
    glyph = "alert-triangle"
    iconColor = "error"
    local loss = tonumber(snapshot.external and snapshot.external.loss) or 0
    text = `{string.format("%.0f%%", loss)}`
    textColor = "error"
    showDot = true
    dotColor = "error"
  elseif st == "lan_loss" then
    glyph = "alert-triangle"
    iconColor = "error"
    local loss = tonumber(snapshot.gateway and snapshot.gateway.loss) or 0
    text = `LAN {string.format("%.0f%%", loss)}`
    textColor = "error"
    showDot = true
    dotColor = "error"
  elseif st == "dns_error" then
    glyph = "alert-triangle"
    iconColor = "error"
    text = noctalia.tr("widget.dns_label")
    textColor = "error"
    showDot = true
    dotColor = "error"
  elseif st == "offline" then
    glyph = "wifi-off"
    iconColor = "error"
    text = noctalia.tr("widget.offline_label")
    textColor = "error"
    showDot = true
    dotColor = "error"
  end

  local children = {
    ui.glyph({
      name = glyph,
      size = 16,
      color = iconColor,
    }),
  }

  if text ~= "" then
    table.insert(children, ui.label({
      text = text,
      fontWeight = st == "ok" and "normal" or "bold",
      color = textColor,
    }))
  end

  if showDot then
    table.insert(children, ui.box({
      width = 7,
      height = 7,
      radius = 4,
      fill = dotColor,
    }))
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 5, align = "center" }, children))

  local statusLabel = noctalia.tr("status." .. st)
  local gwHost = (snapshot.gateway and snapshot.gateway.host ~= "") and snapshot.gateway.host or "none"
  local extHost = (snapshot.external and snapshot.external.host ~= "") and snapshot.external.host or "1.1.1.1"
  local extSummary = hostSummary(snapshot.external)
  if type(snapshot.external_note) == "string" and snapshot.external_note ~= "" then
    extSummary = `{extSummary} ({snapshot.external_note})`
  end
  barWidget.setTooltip(noctalia.tr("widget.tooltip", {
    status = statusLabel,
    gw = gwHost,
    gw_summary = hostSummary(snapshot.gateway),
    ext = extHost,
    ext_summary = extSummary,
    dns_summary = dnsSummary(),
  }))
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

render()

function update()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  requestId += 1
  noctalia.state.set(COMMAND_KEY, { action = "quick", requestId = `widget-{requestId}` })
  noctalia.notify(noctalia.tr("title"), noctalia.tr("widget.refresh_requested"))
end

function onIpc(event, _payload)
  if event == "panel" then
    noctalia.togglePanel(PANEL_ID)
  elseif event == "quick" or event == "full" then
    requestId += 1
    noctalia.state.set(COMMAND_KEY, { action = event, requestId = `ipc-{requestId}` })
  end
end
