--!nonstrict
-- niri-exiled popup panel: service state, PoE2 detection, league, key injector,
-- clipboardWatch, Trade2 cookie health, whisper alerts, and quick actions.

local tr = noctalia.tr
local STATE_KEY = "niri_exiled_snapshot"
local COMMAND_KEY = "niri_exiled_command"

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
  tradeHealthStatus = "missing",
  clientLogActive = false,
  currencyRates = nil,
  latestWhisper = nil,
  busy = false,
  actionBusy = false,
  error = "",
  updatedAt = 0,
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

local function fmtTime(ts)
  if type(ts) ~= "number" or ts <= 0 then
    return tr("panel.never")
  end
  return noctalia.formatTime("%H:%M:%S", ts)
end

local function statusAccent()
  if not snapshot.running then
    return "on_surface_variant"
  end
  if snapshot.gameFocused then
    return "primary"
  end
  if snapshot.gameDetected then
    return "tertiary"
  end
  return "on_surface"
end

local function statusHeadline()
  if not snapshot.running then
    if snapshot.status == "loading" then
      return tr("status.loading")
    end
    return tr("status.stopped")
  end
  if snapshot.gameFocused then
    return tr("status.poe2_focused")
  end
  if snapshot.gameDetected then
    return tr("status.poe2_active")
  end
  return tr("status.running")
end

local function statusDetail()
  if type(snapshot.error) == "string" and snapshot.error ~= "" then
    return snapshot.error
  end
  if not snapshot.running then
    return tr("panel.detail_stopped")
  end
  if snapshot.gameFocused then
    return tr("panel.detail_focused")
  end
  if snapshot.gameDetected then
    return tr("panel.detail_detected")
  end
  return tr("panel.detail_running")
end

local function infoCard(title, value, color)
  return ui.column({
    flexGrow = 1,
    gap = 2,
    padding = 8,
    fill = "surface_container/0.55",
    radius = 8,
  }, {
    ui.label({ text = title, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    ui.label({ text = value, fontSize = 13, fontWeight = "bold", color = color, maxLines = 1 }),
  })
end

local function header()
  local busy = snapshot.busy == true or snapshot.actionBusy == true
  local sub
  if snapshot.running and snapshot.league ~= "" then
    sub = tr("panel.subtitle_running", {
      status = statusHeadline(),
      league = snapshot.league,
    })
  else
    sub = statusHeadline()
  end

  return ui.row({ align = "center", gap = 8 }, {
    ui.glyph({
      name = "diamond",
      size = 20,
      color = statusAccent(),
    }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = sub, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      enabled = not busy,
      onClick = function() send("refresh") end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      onClick = function() panel.close() end,
    }),
  })
end

local function statusBanner()
  local hasErr = type(snapshot.error) == "string" and snapshot.error ~= ""
  local dotCol = hasErr and "error" or statusAccent()
  local titleCol = hasErr and "error" or statusAccent()

  return ui.row({
    align = "center",
    gap = 10,
    padding = 10,
    fill = hasErr and "error_container/0.35" or "surface_container/0.6",
    radius = 10,
  }, {
    ui.box({ width = 8, height = 8, radius = 4, fill = dotCol }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({ text = statusHeadline(), fontSize = 13, fontWeight = "bold", color = titleCol, maxLines = 1 }),
      ui.label({ text = statusDetail(), fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
    }),
  })
end

local function metricsGrid()
  local running = snapshot.running == true

  local leagueVal = (running and snapshot.league ~= "") and snapshot.league or tr("values.none")
  local leagueCol = running and "on_surface" or "on_surface_variant"

  local injectorVal = (running and snapshot.keyInjector ~= "") and snapshot.keyInjector or tr("values.none")
  local injectorCol = (running and snapshot.keyInjector ~= "" and snapshot.keyInjector ~= "none") and "tertiary" or "on_surface_variant"

  local clipVal = tr("values.off")
  local clipCol = "on_surface_variant"
  if running then
    if snapshot.clipboardWatch then
      clipVal = tr("values.active")
      clipCol = "tertiary"
    elseif snapshot.clipboardWatchEnabled then
      clipVal = tr("values.armed")
      clipCol = "primary"
    else
      clipVal = tr("values.disabled")
      clipCol = "on_surface_variant"
    end
  end

  local tradeVal = tr("values.none")
  local tradeCol = "on_surface_variant"
  if running then
    local th = snapshot.tradeHealthStatus or "missing"
    if th == "ok" then
      tradeVal = tr("panel.trade_ok", { cookies = tonumber(snapshot.cookies) or 0 })
      tradeCol = "tertiary"
    elseif th == "expiring" then
      tradeVal = tr("panel.trade_expiring")
      tradeCol = "primary"
    else
      tradeVal = tr("panel.trade_missing")
      tradeCol = "error"
    end
  end

  local whisperVal = tr("values.off")
  local whisperCol = "on_surface_variant"
  if running then
    if snapshot.clientLogActive then
      whisperVal = tr("values.active")
      whisperCol = "tertiary"
    else
      whisperVal = tr("values.standby")
      whisperCol = "on_surface_variant"
    end
  end

  local hostVal = tr("values.stopped")
  local hostCol = "on_surface_variant"
  if running then
    if snapshot.hostRunning then
      hostVal = tr("values.ready")
      hostCol = "tertiary"
    else
      hostVal = tr("values.standby")
      hostCol = "on_surface"
    end
  end

  return ui.column({ gap = 6, align = "stretch" }, {
    ui.row({ gap = 6 }, {
      infoCard(tr("panel.league"), leagueVal, leagueCol),
      infoCard(tr("panel.trade_auth"), tradeVal, tradeCol),
    }),
    ui.row({ gap = 6 }, {
      infoCard(tr("panel.clipboard_watch"), clipVal, clipCol),
      infoCard(tr("panel.key_injector"), injectorVal, injectorCol),
    }),
    ui.row({ gap = 6 }, {
      infoCard(tr("panel.whisper_alerts"), whisperVal, whisperCol),
      infoCard(tr("panel.overlay_host"), hostVal, hostCol),
    }),
  })
end

local function actionsSection()
  local running = snapshot.running == true
  local busy = snapshot.actionBusy == true
  local needsTradeAuth = running and (snapshot.tradeHealthStatus ~= "ok")

  local serviceRow
  if running then
    serviceRow = ui.row({ gap = 6 }, {
      ui.button({
        text = tr("actions.stop"),
        glyph = "player-stop",
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("stop") end,
      }),
      ui.button({
        text = tr("actions.restart"),
        glyph = "refresh",
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("restart") end,
      }),
    })
  else
    serviceRow = ui.row({ gap = 6 }, {
      ui.button({
        text = busy and tr("actions.starting") or tr("actions.start"),
        glyph = "player-play",
        variant = "primary",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("start") end,
      }),
      ui.button({
        text = tr("actions.refresh"),
        glyph = "refresh",
        variant = "outline",
        controlSize = "sm",
        enabled = not (busy or snapshot.busy == true),
        onClick = function() send("refresh") end,
      }),
    })
  end

  local appRow = ui.row({ gap = 6 }, {
    ui.button({
      text = tr("actions.open_settings"),
      glyph = "settings",
      variant = (running and not needsTradeAuth) and "primary" or "outline",
      controlSize = "sm",
      flexGrow = 1,
      enabled = running and not busy,
      onClick = function() send("open-settings") end,
    }),
    ui.button({
      text = needsTradeAuth and tr("actions.refresh_trade_login") or tr("actions.open_browser"),
      glyph = "world",
      variant = needsTradeAuth and "primary" or "outline",
      controlSize = "sm",
      flexGrow = 1,
      enabled = running and not busy,
      onClick = function() send("refresh-trade-login") end,
    }),
  })

  local overlayRow = ui.row({ gap = 6 }, {
    ui.button({
      text = tr("actions.toggle_overlay"),
      glyph = "eye",
      variant = "outline",
      controlSize = "sm",
      flexGrow = 1,
      enabled = running and not busy,
      onClick = function() send("toggle-overlay") end,
    }),
  })

  return ui.column({ gap = 6, align = "stretch" }, {
    ui.label({
      text = tr("panel.actions_title"),
      fontSize = 11,
      fontWeight = "bold",
      color = "on_surface_variant",
    }),
    serviceRow,
    appRow,
    overlayRow,
  })
end

local function fmtRate(v)
  if type(v) ~= "number" then
    return tr("values.none")
  end
  if v >= 10 then
    return string.format("%.1f", v)
  end
  return string.format("%.2f", v)
end

local function currencyTickerSection()
  if not snapshot.running then
    return nil
  end
  local r = snapshot.currencyRates
  local divEx = (type(r) == "table" and r.divineInExalted ~= nil) and `{fmtRate(r.divineInExalted)} Ex` or tr("values.none")
  local divC = (type(r) == "table" and r.divineInChaos ~= nil) and `{fmtRate(r.divineInChaos)} C` or tr("values.none")
  local cEx = (type(r) == "table" and r.chaosInExalted ~= nil) and `{fmtRate(r.chaosInExalted)} Ex` or tr("values.none")

  return ui.column({
    gap = 6,
    padding = 8,
    fill = "surface_container/0.55",
    radius = 8,
    align = "stretch",
  }, {
    ui.row({ align = "center", gap = 6 }, {
      ui.label({
        text = tr("panel.currency_title"),
        fontSize = 11,
        fontWeight = "bold",
        color = "on_surface_variant",
        flexGrow = 1,
      }),
      ui.button({
        glyph = "refresh",
        variant = "ghost",
        controlSize = "sm",
        enabled = not (snapshot.actionBusy == true),
        onClick = function() send("refresh-rates") end,
      }),
    }),
    ui.row({ gap = 6 }, {
      infoCard(tr("panel.div_to_ex"), divEx, "primary"),
      infoCard(tr("panel.div_to_chaos"), divC, "tertiary"),
      infoCard(tr("panel.chaos_to_ex"), cEx, "on_surface"),
    }),
  })
end

local function whisperSection()
  local w = snapshot.latestWhisper
  if not snapshot.running or type(w) ~= "table" or type(w.from) ~= "string" or w.from == "" then
    return nil
  end
  local busy = snapshot.actionBusy == true
  return ui.column({
    gap = 6,
    padding = 8,
    fill = "surface_container/0.55",
    radius = 8,
    align = "stretch",
  }, {
    ui.label({
      text = tr("panel.whisper_from", { from = w.from }),
      fontSize = 11,
      fontWeight = "bold",
      color = w.isTrade and "primary" or "on_surface_variant",
      maxLines = 1,
    }),
    ui.label({
      text = w.message,
      fontSize = 11,
      color = "on_surface",
      maxLines = 2,
    }),
    ui.row({ gap = 6 }, {
      ui.button({
        text = tr("actions.whisper_invite"),
        variant = "primary",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("whisper-invite") end,
      }),
      ui.button({
        text = tr("actions.whisper_trade"),
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("whisper-trade") end,
      }),
      ui.button({
        text = tr("actions.whisper_ty"),
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("whisper-ty") end,
      }),
    }),
  })
end

render = function()
  local children = {
    header(),
    statusBanner(),
    metricsGrid(),
  }
  local ticker = currencyTickerSection()
  if ticker then
    table.insert(children, ticker)
  end
  local whisper = whisperSection()
  if whisper then
    table.insert(children, whisper)
  end
  table.insert(children, actionsSection())
  table.insert(children, ui.label({
    text = tr("panel.updated", { time = fmtTime(snapshot.updatedAt) }),
    fontSize = 11,
    color = "on_surface_variant",
  }))

  panel.render(ui.column({ flexGrow = 1, gap = 8, align = "stretch" }, children))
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
