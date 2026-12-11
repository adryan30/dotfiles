--!nonstrict
-- Network Health panel: LAN vs ISP hop-by-hop loss isolation, DNS health,
-- IPv4/IPv6 comparison, and website timing checks.

local tr = noctalia.tr
local STATE_KEY = "net_health_snapshot"
local COMMAND_KEY = "net_health_command"

local snapshot = noctalia.state.get(STATE_KEY) or {
  status = "loading",
  iface = "",
  gateway = { host = "", loss = 0, rtt_ms = nil },
  external = { host = "8.8.8.8", loss = 0, rtt_ms = nil },
  dns = { server = "8.8.8.8", ok = 0, total = 0, fail = 0 },
  resolved = { current_dns = "", tcp_retrans = nil, delta_retrans = 0 },
  hops = {},
  first_bad_hop = nil,
  destinations = {},
  web = {},
  quickBusy = false,
  fullBusy = false,
  quickUpdatedAt = 0,
  fullUpdatedAt = 0,
}

local requestId = 0
local render

local function send(action)
  requestId += 1
  noctalia.state.set(COMMAND_KEY, {
    action = action,
    requestId = `panel-{requestId}`,
  })
end

local function lossColor(loss)
  local v = tonumber(loss) or 0
  if v <= 0 then
    return "tertiary"
  elseif v < 15 then
    return "primary"
  else
    return "error"
  end
end

local function statusColor(st)
  if st == "ok" then
    return "tertiary"
  elseif st == "high_latency" or st == "loading" then
    return "primary"
  end
  return "error"
end

local function fmtRtt(ms)
  if type(ms) ~= "number" then
    return "--"
  end
  if ms < 10 then
    return string.format("%.1f ms", ms)
  end
  return string.format("%.0f ms", ms)
end

local function fmtLoss(loss)
  return string.format("%.0f%%", tonumber(loss) or 0)
end

local function fmtTime(ts)
  if type(ts) ~= "number" or ts <= 0 then
    return tr("panel.never")
  end
  return noctalia.formatTime("%H:%M:%S", ts)
end

local function sectionLabel(text)
  return ui.label({ text = text, fontSize = 12, fontWeight = "bold", color = "on_surface_variant" })
end

local function header()
  local st = snapshot.status or "loading"
  local busy = snapshot.quickBusy == true or snapshot.fullBusy == true
  local iface = snapshot.iface ~= "" and snapshot.iface or "none"
  local sub
  if st == "ok" and snapshot.external and snapshot.external.rtt_ms ~= nil then
    sub = tr("panel.subtitle_healthy", {
      iface = iface,
      rtt = string.format("%.0f", snapshot.external.rtt_ms),
    })
  else
    sub = tr("panel.subtitle_degraded", {
      status = tr("status." .. st),
      iface = iface,
    })
  end

  return ui.row({ align = "center", gap = 8 }, {
    ui.glyph({
      name = st == "ok" and "activity" or (st == "offline" and "wifi-off" or "alert-triangle"),
      size = 22,
      color = statusColor(st),
    }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("title"), fontSize = 17, fontWeight = "bold" }),
      ui.label({ text = sub, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.button({
      text = snapshot.quickBusy and tr("panel.running") or tr("panel.quick_check"),
      glyph = "refresh",
      variant = "outline",
      controlSize = "sm",
      enabled = not busy,
      onClick = function() send("quick") end,
    }),
    ui.button({
      text = snapshot.fullBusy and tr("panel.running") or tr("panel.full_trace"),
      glyph = "route",
      variant = "primary",
      controlSize = "sm",
      enabled = not busy,
      onClick = function() send("full") end,
    }),
    ui.button({
      glyph = "copy",
      variant = "ghost",
      controlSize = "sm",
      onClick = function() send("copy_report") end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      onClick = function() panel.close() end,
    }),
  })
end

local function verdictBanner()
  local st = snapshot.status or "loading"
  local bad = snapshot.first_bad_hop
  local headline = tr("status." .. st)
  local detail = ""

  if type(bad) == "table" and bad.ip then
    local hostPart = (bad.host and bad.host ~= "") and ` ({bad.host})` or ""
    if bad.ttl == 1 then
      detail = `Loss starts at your router ({bad.ip}, {fmtLoss(bad.loss)} loss) — check cable, Wi-Fi, or router.`
    else
      detail = `Router is clean (0% loss); packet loss starts upstream at hop #{bad.ttl} {bad.ip}{hostPart} ({fmtLoss(bad.loss)} loss).`
    end
  elseif st == "wan_loss" then
    detail = `Gateway ({snapshot.gateway.host}) has 0% loss, while {snapshot.external.host} drops {fmtLoss(snapshot.external.loss)} — likely ISP/upstream loss.`
  elseif st == "lan_loss" then
    detail = `Gateway ({snapshot.gateway.host}) is dropping {fmtLoss(snapshot.gateway.loss)} of packets — check local link or router.`
  elseif st == "dns_error" then
    detail = `Ping looks clean, but UDP DNS queries are timing out ({snapshot.dns.ok}/{snapshot.dns.total} ok).`
  elseif st == "ok" then
    if type(snapshot.external_note) == "string" and snapshot.external_note ~= "" then
      detail = `0% loss via {snapshot.external.host} — note: {snapshot.external_note}.`
    else
      detail = `0% end-to-end loss to gateway ({snapshot.gateway.host}) and {snapshot.external.host}.`
    end
  elseif st == "offline" then
    if snapshot.gateway and snapshot.gateway.host ~= "" and (tonumber(snapshot.gateway.loss) or 100) < 100 then
      detail = `Router ({snapshot.gateway.host}) is reachable, but all external probes failed.`
    else
      detail = "No default route or local router unreachable."
    end
  end

  if snapshot.error and snapshot.error ~= "" then
    detail = snapshot.error
  end

  return ui.row({
    align = "center",
    gap = 10,
    padding = 10,
    fill = "surface_container/0.6",
    radius = 10,
  }, {
    ui.box({ width = 8, height = 8, radius = 4, fill = statusColor(st) }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({ text = headline, fontSize = 13, fontWeight = "bold", color = statusColor(st) }),
      ui.label({ text = detail, fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
    }),
  })
end

local function metricCard(title, value, sub, color)
  return ui.column({
    flexGrow = 1,
    gap = 2,
    padding = 10,
    fill = "surface_container/0.6",
    radius = 10,
  }, {
    ui.label({ text = title, fontSize = 11, color = "on_surface_variant" }),
    ui.label({ text = value, fontSize = 16, fontWeight = "bold", color = color }),
    ui.label({ text = sub, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
  })
end

local function summaryRow()
  local gw = snapshot.gateway or {}
  local ext = snapshot.external or {}
  local dns = snapshot.dns or {}

  local gwVal = gw.host and gw.host ~= "" and `{fmtLoss(gw.loss)} · {fmtRtt(gw.rtt_ms)}` or "--"
  local extVal = ext.host and ext.host ~= "" and `{fmtLoss(ext.loss)} · {fmtRtt(ext.rtt_ms)}` or "--"
  local dnsOk = tonumber(dns.ok) or 0
  local dnsTot = tonumber(dns.total) or 0
  local dnsVal = dnsTot > 0 and `{dnsOk}/{dnsTot} ok` or "--"
  local dnsCol = dnsTot == 0 and "on_surface_variant" or (dnsOk == dnsTot and "tertiary" or (dnsOk == 0 and "error" or "primary"))
  if dnsTot > 0 and (dnsTot - dnsOk) >= math.max(1, math.floor(dnsTot / 2)) then
    dnsCol = "error"
  end
  local dnsSub = dns.avg_ms ~= nil and `@{dns.server} · {string.format("%.0f ms", dns.avg_ms)}` or `@{dns.server or "8.8.8.8"}`

  return ui.row({ gap = 8 }, {
    metricCard(tr("panel.gateway"), gwVal, gw.host or "none", lossColor(gw.loss)),
    metricCard(tr("panel.external"), extVal, ext.host or "8.8.8.8", lossColor(ext.loss)),
    metricCard(tr("panel.dns"), dnsVal, dnsSub, dnsCol),
  })
end

local function hopRow(hop, isFirstBad)
  local hostLabel = hop.ip
  if hop.host and hop.host ~= "" then
    hostLabel = `{hop.ip} ({hop.host})`
  elseif hop.role == "router" then
    hostLabel = `{hop.ip} (router)`
  elseif hop.role == "isp_cgnat" then
    hostLabel = `{hop.ip} (ISP)`
  end

  local loss = tonumber(hop.loss) or 0
  return ui.row({
    align = "center",
    gap = 8,
    padding = 7,
    fill = isFirstBad and "error_container/0.35" or "surface_container/0.45",
    radius = 8,
  }, {
    ui.label({
      text = `#{hop.ttl}`,
      fontSize = 11,
      fontWeight = "bold",
      color = isFirstBad and "error" or "on_surface_variant",
      width = 24,
    }),
    ui.label({
      text = hostLabel,
      fontSize = 12,
      color = "on_surface",
      flexGrow = 1,
      maxLines = 1,
    }),
    ui.label({
      text = fmtRtt(hop.rtt_ms),
      fontSize = 11,
      color = "on_surface_variant",
    }),
    ui.label({
      text = `{fmtLoss(loss)} loss`,
      fontSize = 12,
      fontWeight = "bold",
      color = lossColor(loss),
    }),
  })
end

local function hopsSection()
  local children = { sectionLabel(tr("panel.hops_title")) }
  if snapshot.fullBusy and (#(snapshot.hops or {}) == 0) then
    table.insert(children, ui.label({ text = tr("panel.hops_running"), fontSize = 12, color = "on_surface_variant" }))
  elseif type(snapshot.hops) ~= "table" or #snapshot.hops == 0 then
    table.insert(children, ui.label({ text = tr("panel.hops_empty"), fontSize = 12, color = "on_surface_variant" }))
  else
    local badIp = snapshot.first_bad_hop and snapshot.first_bad_hop.ip or nil
    for _, hop in ipairs(snapshot.hops) do
      table.insert(children, hopRow(hop, badIp ~= nil and hop.ip == badIp))
    end
  end
  return ui.column({ gap = 5, align = "stretch" }, children)
end

local function targetsAndDnsSection()
  local children = { sectionLabel(tr("panel.ipv6_title")) }

  if type(snapshot.destinations) == "table" and #snapshot.destinations > 0 then
    for _, d in ipairs(snapshot.destinations) do
      table.insert(children, ui.row({
        align = "center",
        gap = 8,
        padding = 6,
        fill = "surface_container/0.45",
        radius = 8,
      }, {
        ui.label({ text = d.label, fontSize = 12, flexGrow = 1, maxLines = 1 }),
        ui.label({ text = fmtRtt(d.rtt_ms), fontSize = 11, color = "on_surface_variant" }),
        ui.label({ text = `{fmtLoss(d.loss)} loss`, fontSize = 12, fontWeight = "bold", color = lossColor(d.loss) }),
      }))
    end
  end

  if type(snapshot.dns_cf) == "table" and (snapshot.dns_cf.total or 0) > 0 then
    local g = snapshot.dns or {}
    local cf = snapshot.dns_cf
    table.insert(children, ui.label({
      text = `UDP DNS: {g.server or "8.8.8.8"} {g.ok or 0}/{g.total or 0} ok  ·  {cf.server or "9.9.9.9"} {cf.ok or 0}/{cf.total or 0} ok`,
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end

  local res = snapshot.resolved
  if type(res) == "table" and (res.current_dns or "") ~= "" then
    table.insert(children, ui.label({
      text = tr("panel.active_dns", { server = res.current_dns }),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }))
  end
  if type(res) == "table" and res.tcp_retrans ~= nil then
    local delta = tonumber(res.delta_retrans) or 0
    table.insert(children, ui.label({
      text = tr("panel.tcp_retrans", {
        total = res.tcp_retrans,
        delta = delta,
      }),
      fontSize = 11,
      color = delta >= 10 and "error" or "on_surface_variant",
    }))
  end

  return ui.column({ gap = 5, align = "stretch" }, children)
end

local function webSection()
  if type(snapshot.web) ~= "table" or #snapshot.web == 0 then
    return nil
  end
  local children = { sectionLabel(tr("panel.web_title")) }
  for _, w in ipairs(snapshot.web) do
    local rightText
    local col
    if w.ok then
      rightText = `{w.total_ms} ms (dns {w.dns_ms} · tls {w.tls_ms})`
      col = w.total_ms >= 2500 and "error" or (w.total_ms >= 1000 and "primary" or "tertiary")
    else
      rightText = `TIMEOUT ({w.total_ms} ms)`
      col = "error"
    end
    table.insert(children, ui.row({
      align = "center",
      gap = 8,
      padding = 6,
      fill = "surface_container/0.45",
      radius = 8,
    }, {
      ui.label({ text = w.url, fontSize = 12, flexGrow = 1, maxLines = 1 }),
      ui.label({ text = rightText, fontSize = 11, fontWeight = "bold", color = col }),
    }))
  end
  return ui.column({ gap = 5, align = "stretch" }, children)
end

render = function()
  local scrollItems = {
    hopsSection(),
    targetsAndDnsSection(),
  }
  local web = webSection()
  if web then
    table.insert(scrollItems, web)
  end

  panel.render(ui.column({ flexGrow = 1, gap = 10, align = "stretch" }, {
    header(),
    verdictBanner(),
    summaryRow(),
    ui.scroll({
      key = "net-health-scroll",
      flexGrow = 1,
      gap = 10,
      align = "stretch",
    }, scrollItems),
    ui.label({
      text = tr("panel.updated", {
        quick = fmtTime(snapshot.quickUpdatedAt),
        full = fmtTime(snapshot.fullUpdatedAt),
      }),
      fontSize = 11,
      color = "on_surface_variant",
    }),
  }))
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) ~= "table" then
    return
  end
  snapshot = value
  render()
end)

function onOpen(_context)
  snapshot = noctalia.state.get(STATE_KEY) or snapshot
  send("panel_opened")
  render()
end

render()
