--!nonstrict
-- niri-exiled bar widget: shows Divine Orb icon, service/PoE2 focus state,
-- and compact Divine->Exalted rate (or league badge) at a glance.

local PANEL_ID = "potato/niri-exiled:panel"
local STATE_KEY = "niri_exiled_snapshot"
local COMMAND_KEY = "niri_exiled_command"
local ASSETS_DIR = noctalia.expandPath("~/.local/share/noctalia/local-plugins/niri-exiled/assets")
local DIVINE_ICON = ASSETS_DIR .. "/divine.png"

local snapshot = noctalia.state.get(STATE_KEY) or {
  status = "loading",
  running = false,
  gameDetected = false,
  gameFocused = false,
  league = "",
  hostRunning = false,
  keyInjector = "",
  clipboardWatch = false,
  clipboardWatchEnabled = false,
  cookies = 0,
  currencyRates = nil,
  divineChange7d = nil,
  liveSniperSummary = nil,
}

local requestId = 0

local function sendCommand(action)
  requestId += 1
  noctalia.state.set(COMMAND_KEY, {
    action = action,
    requestId = `widget-{requestId}`,
  })
end

local function shortLeague(name)
  local s = noctalia.string.trim(tostring(name or ""))
  if s == "" then
    return ""
  end
  if #s > 12 then
    return string.sub(s, 1, 11) .. "…"
  end
  return s
end

local function statusLabel()
  if not snapshot.running then
    if snapshot.status == "loading" then
      return noctalia.tr("status.loading")
    end
    return noctalia.tr("status.stopped")
  end
  if snapshot.gameFocused then
    return noctalia.tr("status.poe2_focused")
  end
  if snapshot.gameDetected then
    return noctalia.tr("status.poe2_active")
  end
  return noctalia.tr("status.running")
end

local function gameLabel()
  if not snapshot.running then
    return noctalia.tr("values.none")
  end
  if snapshot.gameFocused then
    return noctalia.tr("values.focused")
  end
  if snapshot.gameDetected then
    return noctalia.tr("values.detected")
  end
  return noctalia.tr("values.not_detected")
end

local function clipboardLabel()
  if not snapshot.running then
    return noctalia.tr("values.off")
  end
  if snapshot.clipboardWatch then
    return noctalia.tr("values.active")
  end
  if snapshot.clipboardWatchEnabled then
    return noctalia.tr("values.armed")
  end
  return noctalia.tr("values.disabled")
end

local function render()
  local showLeague = noctalia.getConfig("show_league") ~= false
  local running = snapshot.running == true
  local detected = running and (snapshot.gameDetected == true or snapshot.gameFocused == true)
  local focused = running and snapshot.gameFocused == true

  local iconColor = "on_surface_variant"
  local text = ""
  local textColor = "on_surface_variant"
  local showDot = false
  local dotColor = "tertiary"

  if detected then
    iconColor = focused and "primary" or "tertiary"
    textColor = focused and "primary" or "tertiary"
    showDot = true
    dotColor = focused and "primary" or "tertiary"
  elseif running then
    iconColor = "on_surface"
    textColor = "on_surface_variant"
  end

  if running and showLeague then
    local r = snapshot.currencyRates
    if type(r) == "table" and type(r.divineInExalted) == "number" then
      text = string.format("%.0f Ex", r.divineInExalted)
      local chg = snapshot.divineChange7d
      if type(chg) == "number" and math.abs(chg) >= 1 then
        text = text .. (chg >= 1 and " ↑" or " ↓")
      end
    else
      text = shortLeague(snapshot.league)
    end
  end

  local iconWidget
  if noctalia.fileExists(DIVINE_ICON) then
    iconWidget = ui.image({
      path = DIVINE_ICON,
      width = 18,
      height = 18,
      fit = "contain",
    })
  else
    iconWidget = ui.glyph({
      name = "diamond",
      size = 16,
      color = iconColor,
    })
  end

  local children = { iconWidget }

  if text ~= "" then
    table.insert(children, ui.label({
      text = text,
      fontWeight = detected and "bold" or "normal",
      color = textColor,
    }))
  end

  local sniper = running and type(snapshot.liveSniperSummary) == "table" and snapshot.liveSniperSummary or nil
  local sniperHits = sniper and math.floor(tonumber(sniper.hitsCount) or 0) or 0
  if sniperHits > 0 then
    table.insert(children, ui.label({
      text = `⚡{sniperHits}`,
      fontWeight = "bold",
      color = "primary",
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

  local leagueVal = (running and snapshot.league ~= "") and snapshot.league or noctalia.tr("values.none")
  local injectorVal = (running and snapshot.keyInjector ~= "") and snapshot.keyInjector or noctalia.tr("values.none")
  local rightClickHint = running and noctalia.tr("widget.right_click_settings") or noctalia.tr("widget.right_click_start")

  local tip = noctalia.tr("widget.tooltip", {
    status = statusLabel(),
    game = gameLabel(),
    league = leagueVal,
    injector = injectorVal,
    clipboard = clipboardLabel(),
    right_click = rightClickHint,
  })
  if running and type(snapshot.divineChange7d) == "number" and snapshot.divineChange7d == snapshot.divineChange7d then
    local chg = snapshot.divineChange7d
    local sign = chg >= 0 and "+" or ""
    local r = snapshot.currencyRates
    if type(r) == "table" and type(r.divineInExalted) == "number" then
      tip = tip .. string.format("\n1 Divine: %.0f Ex (7d %s%.1f%%)", r.divineInExalted, sign, chg)
    else
      tip = tip .. string.format("\nDivine 7d: %s%.1f%%", sign, chg)
    end
  end
  if sniper then
    local sniperSubs = math.floor(tonumber(sniper.activeSubscriptions) or 0)
    if sniperSubs > 0 or sniperHits > 0 then
      local hitWord = sniperHits == 1 and "hit" or "hits"
      tip = tip .. string.format("\nLive Sniper: %d active · %d %s", sniperSubs, sniperHits, hitWord)
    end
  end

  barWidget.setTooltip(tip)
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

function onConfigChanged()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  if snapshot.running then
    sendCommand("open-settings")
  else
    sendCommand("start")
  end
end

function onIpc(event, _payload)
  if event == "panel" then
    noctalia.togglePanel(PANEL_ID)
  elseif event == "refresh" or event == "start" or event == "stop" or event == "restart"
    or event == "open-settings" or event == "open-browser" or event == "toggle-overlay" then
    sendCommand(event)
  end
end
