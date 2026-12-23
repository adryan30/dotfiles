--!nonstrict
-- Peripheral Battery bar widget: shows mouse, headset, and (when reported)
-- keyboard battery side by side in the Noctalia bar.

local PANEL_ID = "potato/peripheral-battery:panel"
local STATE_KEY = "peripheral_battery_snapshot"
local COMMAND_KEY = "peripheral_battery_command"

local snapshot = noctalia.state.get(STATE_KEY) or {
  timestamp = 0,
  mouse = nil,
  headset = nil,
  earbuds = nil,
  keyboard = nil,
}

local requestId = 0

local function lowThreshold()
  local n = tonumber(noctalia.getConfig("low_threshold")) or 20
  return math.max(5, math.min(50, math.floor(n)))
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
  if pct <= lowThreshold() then
    return "error"
  elseif pct <= 40 then
    return "primary"
  end
  return "on_surface"
end

local function makeItem(glyph, pct, charging, dimmed)
  local col = pctColor(pct, charging, dimmed)
  local txt
  if type(pct) == "number" then
    txt = charging and `{pct}%+` or `{pct}%`
  else
    txt = "--"
  end
  local isLow = (not dimmed) and (not charging) and type(pct) == "number" and pct <= lowThreshold()
  return ui.row({ gap = 3, align = "center" }, {
    ui.glyph({
      name = glyph,
      size = 15,
      color = dimmed and "on_surface_variant" or (charging and "primary" or (isLow and "error" or "on_surface_variant")),
    }),
    ui.label({
      text = txt,
      fontSize = 12,
      fontWeight = isLow and "bold" or "normal",
      color = col,
    }),
  })
end

local function render()
  local showOfflineHeadset = noctalia.getConfig("show_offline_headset") == true
  local showKeyboard = noctalia.getConfig("show_keyboard_if_supported") ~= false

  local children = {}
  local tipLines = {}

  -- 1. Mouse (Rapoo VT7 Max)
  local m = snapshot.mouse
  if type(m) == "table" and (m.present or type(m.battery) == "number") then
    local asleep = m.asleep == true
    table.insert(children, makeItem("mouse", m.battery, m.charging == true, asleep))
    if type(m.battery) == "number" then
      local state = m.charging and "Charging" or (asleep and "Asleep" or "On battery")
      local dpi = (type(m.dpi) == "number" and m.dpi > 0) and ` · {m.dpi} DPI` or ""
      table.insert(tipLines, `{m.name or "Mouse"}: {m.battery}% ({state}{dpi})`)
    else
      table.insert(tipLines, `{m.name or "Mouse"}: waiting for report`)
    end
  end

  -- 2. Headset (HyperX Cloud III S, or Buds 3 Pro when HyperX is off & Buds connected)
  local h = snapshot.headset
  local eb = snapshot.earbuds
  if type(h) == "table" and h.connected == true then
    table.insert(children, makeItem("headphones", h.battery, h.charging == true, false))
    local state = h.charging and "Charging" or "On battery"
    local muteStr = h.muted and " · Muted" or ""
    local pctStr = type(h.battery) == "number" and `{h.battery}%` or "--"
    table.insert(tipLines, `{h.name or "Headset"}: {pctStr} ({state}{muteStr})`)
  elseif type(eb) == "table" and eb.connected == true and type(eb.battery) == "number" then
    table.insert(children, makeItem("headphones", eb.battery, eb.charging == true, false))
    table.insert(tipLines, `{eb.name or "Earbuds"}: {eb.battery}%`)
  elseif showOfflineHeadset and type(h) == "table" and h.present == true then
    table.insert(children, makeItem("headphones", nil, false, true))
    table.insert(tipLines, `{h.name or "Headset"}: Powered off`)
  elseif type(h) == "table" and h.present == true then
    table.insert(tipLines, `{h.name or "Headset"}: Powered off`)
  end

  -- 3. Keyboard (shown in bar automatically if a connected keyboard reports %)
  local k = snapshot.keyboard
  if type(k) == "table" then
    if showKeyboard and k.connected == true and type(k.battery) == "number" then
      table.insert(children, makeItem("keyboard", k.battery, k.charging == true, false))
      table.insert(tipLines, `{k.name or "Keyboard"}: {k.battery}%`)
    elseif k.connected == true then
      table.insert(tipLines, `{k.name or "Keyboard"}: Connected (Fn+B for battery)`)
    end
  end

  if #children == 0 then
    table.insert(children, ui.glyph({
      name = "battery-charging",
      size = 15,
      color = "on_surface_variant",
    }))
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 8, align = "center" }, children))

  table.insert(tipLines, noctalia.tr("widget.click_hint"))
  barWidget.setTooltip(table.concat(tipLines, "\n"))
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
  noctalia.state.set(COMMAND_KEY, { action = "refresh", requestId = `widget-{requestId}` })
  noctalia.notify(noctalia.tr("title"), noctalia.tr("widget.refresh_requested"))
end

function onIpc(event, _payload)
  if event == "panel" then
    noctalia.togglePanel(PANEL_ID)
  elseif event == "refresh" then
    requestId += 1
    noctalia.state.set(COMMAND_KEY, { action = "refresh", requestId = `ipc-{requestId}` })
  end
end
