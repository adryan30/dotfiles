--!nonstrict
-- Peripheral Battery panel: detailed cards for mouse, headset, earbuds, and keyboard.

local tr = noctalia.tr
local STATE_KEY = "peripheral_battery_snapshot"
local COMMAND_KEY = "peripheral_battery_command"

local snapshot = noctalia.state.get(STATE_KEY) or {
  timestamp = 0,
  busy = false,
  mouse = nil,
  headset = nil,
  earbuds = nil,
  keyboard = nil,
}

local requestId = 0
local render

local function send(action)
  requestId += 1
  noctalia.state.set(COMMAND_KEY, { action = action, requestId = `panel-{requestId}` })
end

local function fmtTime(ts)
  if type(ts) ~= "number" or ts <= 0 then
    return tr("panel.never")
  end
  return noctalia.formatTime("%H:%M:%S", ts)
end

local function pctColor(pct, charging, dimmed)
  if dimmed then
    return "on_surface_variant"
  end
  if charging then
    return "primary"
  end
  if type(pct) ~= "number" then
    return "on_surface_variant"
  end
  if pct <= 20 then
    return "error"
  elseif pct <= 40 then
    return "primary"
  end
  return "tertiary"
end

local function deviceCard(glyph, name, valueText, subtitle, color)
  return ui.row({
    align = "center",
    gap = 10,
    padding = 10,
    fill = "surface_container/0.6",
    radius = 10,
  }, {
    ui.glyph({
      name = glyph,
      size = 20,
      color = color,
    }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({ text = name, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
      ui.label({ text = subtitle, fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
    }),
    ui.label({
      text = valueText,
      fontSize = 16,
      fontWeight = "bold",
      color = color,
    }),
  })
end

render = function()
  local cards = {}

  -- Mouse
  local m = snapshot.mouse
  if type(m) == "table" then
    local asleep = m.asleep == true
    local val = type(m.battery) == "number" and `{m.battery}%` or "--"
    local parts = {}
    if m.charging then
      table.insert(parts, tr("panel.charging"))
    elseif asleep then
      table.insert(parts, tr("panel.asleep"))
    elseif m.connected then
      table.insert(parts, tr("panel.discharging"))
    else
      table.insert(parts, tr("panel.disconnected"))
    end
    if type(m.dpi) == "number" and m.dpi > 0 then
      table.insert(parts, `{m.dpi} DPI`)
    end
    if asleep and type(m.last_seen) == "number" and m.last_seen > 0 then
      table.insert(parts, `seen {noctalia.formatTime("%H:%M", m.last_seen)}`)
    end
    table.insert(cards, deviceCard(
      "mouse",
      m.name or "Rapoo VT7 Max",
      val,
      table.concat(parts, " · "),
      pctColor(m.battery, m.charging == true, asleep or not m.connected)
    ))
  end

  -- Headset (HyperX)
  local h = snapshot.headset
  if type(h) == "table" then
    local on = h.connected == true
    local val = (on and type(h.battery) == "number") and `{h.battery}%` or (on and "--" or "Off")
    local parts = {}
    if not on then
      table.insert(parts, tr("panel.off"))
    else
      table.insert(parts, h.charging and tr("panel.charging") or tr("panel.discharging"))
      if h.muted then
        table.insert(parts, "Mic muted")
      end
    end
    table.insert(cards, deviceCard(
      "headphones",
      h.name or "HyperX Cloud III S",
      val,
      table.concat(parts, " · "),
      pctColor(h.battery, h.charging == true, not on)
    ))
  end

  -- Bluetooth Earbuds (if paired & connected)
  local eb = snapshot.earbuds
  if type(eb) == "table" and eb.connected == true then
    local val = type(eb.battery) == "number" and `{eb.battery}%` or "--"
    table.insert(cards, deviceCard(
      "headphones",
      eb.name or "Bluetooth Earbuds",
      val,
      tr("panel.connected"),
      pctColor(eb.battery, false, false)
    ))
  end

  -- Keyboard (Keychron K8 Pro)
  local k = snapshot.keyboard
  if type(k) == "table" then
    local on = k.connected == true
    local val
    local sub
    if on and type(k.battery) == "number" then
      val = `{k.battery}%`
      sub = tr("panel.connected")
    elseif on then
      val = "BT"
      sub = k.is_k8_pro and tr("panel.k8_note") or tr("panel.connected")
    else
      val = "Off"
      sub = tr("panel.disconnected")
    end
    table.insert(cards, deviceCard(
      "keyboard",
      k.name or "Keychron K8 Pro",
      val,
      sub,
      on and (type(k.battery) == "number" and pctColor(k.battery, false, false) or "on_surface_variant") or "on_surface_variant"
    ))
  end

  local header = ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "battery-charging", size = 20, color = "primary" }),
    ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
    ui.button({
      text = snapshot.busy and tr("panel.refreshing") or tr("panel.refresh"),
      glyph = "refresh",
      variant = "outline",
      controlSize = "sm",
      enabled = not snapshot.busy,
      onClick = function() send("refresh") end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      onClick = function() panel.close() end,
    }),
  })

  panel.render(ui.column({ flexGrow = 1, gap = 10, align = "stretch" }, {
    header,
    ui.column({ flexGrow = 1, gap = 8, align = "stretch" }, cards),
    ui.label({
      text = tr("panel.updated", { time = fmtTime(snapshot.timestamp) }),
      fontSize = 11,
      color = "on_surface_variant",
    }),
  }))
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

function onOpen(_context)
  snapshot = noctalia.state.get(STATE_KEY) or snapshot
  send("quick")
  render()
end

render()
