--!nonstrict
-- niri-exiled popup panel: PoE2 currency exchange ticker with real orb icons,
-- compact service & Trade2 auth health, latest whisper quick replies, and controls.

local tr = noctalia.tr
local STATE_KEY = "niri_exiled_snapshot"
local COMMAND_KEY = "niri_exiled_command"
local ASSETS_DIR = noctalia.expandPath("~/.local/share/noctalia/local-plugins/niri-exiled/assets")
local DIVINE_ICON = ASSETS_DIR .. "/divine.png"
local EXALTED_ICON = ASSETS_DIR .. "/exa.png"
local CHAOS_ICON = ASSETS_DIR .. "/chaos.png"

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
  divineChange7d = nil,
  latestWhisper = nil,
  sessionSummary = nil,
  liveSniperSummary = nil,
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

local function orbIcon(path, size)
  if noctalia.fileExists(path) then
    return ui.image({
      path = path,
      width = size,
      height = size,
      fit = "contain",
    })
  end
  return ui.glyph({ name = "diamond", size = size, color = "primary" })
end

local function fmtRate(v)
  if type(v) ~= "number" then
    return "—"
  end
  if v >= 10 then
    return string.format("%.1f", v)
  end
  return string.format("%.2f", v)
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
  return "tertiary"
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

local function header()
  local busy = snapshot.busy == true or snapshot.actionBusy == true
  local hasErr = type(snapshot.error) == "string" and snapshot.error ~= ""
  local league = (snapshot.running and snapshot.league ~= "") and snapshot.league or ""
  local sub = hasErr and snapshot.error
    or (league ~= "" and `{statusHeadline()} · {league}` or statusHeadline())

  return ui.row({ align = "center", gap = 10 }, {
    orbIcon(DIVINE_ICON, 26),
    ui.column({ flexGrow = 1, gap = 1 }, {
      ui.row({ align = "center", gap = 6 }, {
        ui.label({ text = tr("title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
        ui.box({ width = 7, height = 7, radius = 4, fill = hasErr and "error" or statusAccent() }),
      }),
      ui.label({
        text = sub,
        fontSize = 11,
        color = hasErr and "error" or "on_surface_variant",
        maxLines = 1,
      }),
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

local function fmtChange7d(chg)
  if type(chg) ~= "number" or chg ~= chg then
    return nil, nil
  end
  local rounded = math.floor(chg * 10 + 0.5) / 10
  if math.abs(rounded) < 0.05 then
    return "(7d +0.0%)", "on_surface_variant"
  elseif rounded > 0 then
    return string.format("(7d +%.1f%%)", rounded), "tertiary"
  end
  return string.format("(7d %.1f%%)", rounded), "error"
end

local function rateRow(leftIcon, leftLabel, valueStr, rightIcon, rightLabel, valueColor, badgeText, badgeColor)
  local leftLabelProps = {
    text = `1 {leftLabel}`,
    fontSize = 12,
    color = "on_surface_variant",
    maxLines = 1,
  }
  if not badgeText then
    leftLabelProps.flexGrow = 1
  end

  local rowChildren = {
    orbIcon(leftIcon, 20),
    ui.label(leftLabelProps),
  }
  if badgeText then
    table.insert(rowChildren, ui.label({
      text = badgeText,
      fontSize = 10,
      fontWeight = "bold",
      color = badgeColor or "on_surface_variant",
      flexGrow = 1,
      maxLines = 1,
    }))
  end
  table.insert(rowChildren, ui.label({ text = "=", fontSize = 12, color = "on_surface_variant" }))
  table.insert(rowChildren, ui.label({ text = valueStr, fontSize = 13, fontWeight = "bold", color = valueColor }))
  table.insert(rowChildren, orbIcon(rightIcon, 20))
  table.insert(rowChildren, ui.label({ text = rightLabel, fontSize = 12, color = "on_surface_variant", width = 46, maxLines = 1 }))

  return ui.row({
    align = "center",
    gap = 8,
    padding = 7,
    fill = "surface_container/0.55",
    radius = 8,
  }, rowChildren)
end

local function currencySection()
  if not snapshot.running then
    return nil
  end
  local r = snapshot.currencyRates
  local divEx = (type(r) == "table") and fmtRate(r.divineInExalted) or "—"
  local divC = (type(r) == "table") and fmtRate(r.divineInChaos) or "—"
  local cEx = (type(r) == "table") and fmtRate(r.chaosInExalted) or "—"
  local divChangeText, divChangeColor = fmtChange7d(snapshot.divineChange7d)

  return ui.column({ gap = 5, align = "stretch" }, {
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
    rateRow(DIVINE_ICON, "Divine", divEx, EXALTED_ICON, "Exalted", "primary", divChangeText, divChangeColor),
    rateRow(DIVINE_ICON, "Divine", divC, CHAOS_ICON, "Chaos", "tertiary"),
    rateRow(CHAOS_ICON, "Chaos", cEx, EXALTED_ICON, "Exalted", "on_surface"),
  })
end

local function statusPill(label, value, color)
  return ui.column({
    flexGrow = 1,
    gap = 1,
    padding = 7,
    fill = "surface_container/0.55",
    radius = 8,
  }, {
    ui.label({ text = label, fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
    ui.label({ text = value, fontSize = 12, fontWeight = "bold", color = color, maxLines = 1 }),
  })
end

local function statusGrid()
  local running = snapshot.running == true

  local tradeVal = "—"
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
    end
  end

  local injectorVal = (running and snapshot.keyInjector ~= "") and snapshot.keyInjector or "—"
  local injectorCol = (running and snapshot.keyInjector ~= "" and snapshot.keyInjector ~= "none")
    and "tertiary" or "on_surface_variant"

  local whisperVal = tr("values.off")
  local whisperCol = "on_surface_variant"
  if running then
    whisperVal = snapshot.clientLogActive and tr("values.active") or tr("values.standby")
    whisperCol = snapshot.clientLogActive and "tertiary" or "on_surface_variant"
  end

  return ui.column({ gap = 5, align = "stretch" }, {
    ui.row({ gap = 5 }, {
      statusPill(tr("panel.trade_auth"), tradeVal, tradeCol),
      statusPill(tr("panel.clipboard_watch"), clipVal, clipCol),
    }),
    ui.row({ gap = 5 }, {
      statusPill(tr("panel.key_injector"), injectorVal, injectorCol),
      statusPill(tr("panel.whisper_alerts"), whisperVal, whisperCol),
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
    gap = 5,
    padding = 8,
    fill = "surface_container/0.6",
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
    ui.row({ gap = 5 }, {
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

local function actionsSection()
  local running = snapshot.running == true
  local busy = snapshot.actionBusy == true
  local needsTradeAuth = running and (snapshot.tradeHealthStatus ~= "ok")

  if not running then
    return ui.row({ gap = 6 }, {
      ui.button({
        text = busy and tr("actions.starting") or tr("actions.start"),
        glyph = "player-play",
        variant = "primary",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("start") end,
      }),
    })
  end

  return ui.column({ gap = 5, align = "stretch" }, {
    ui.row({ gap = 5 }, {
      ui.button({
        text = tr("actions.open_settings"),
        glyph = "settings",
        variant = (not needsTradeAuth) and "primary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("open-settings") end,
      }),
      ui.button({
        text = needsTradeAuth and tr("actions.refresh_trade_login") or tr("actions.open_browser"),
        glyph = "world",
        variant = needsTradeAuth and "primary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("refresh-trade-login") end,
      }),
    }),
    ui.row({ gap = 5 }, {
      ui.button({
        text = tr("actions.toggle_overlay"),
        glyph = "eye",
        variant = "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = not busy,
        onClick = function() send("toggle-overlay") end,
      }),
      ui.button({
        text = tr("actions.restart"),
        glyph = "refresh",
        variant = "outline",
        controlSize = "sm",
        enabled = not busy,
        onClick = function() send("restart") end,
      }),
      ui.button({
        text = tr("actions.stop"),
        glyph = "player-stop",
        variant = "outline",
        controlSize = "sm",
        enabled = not busy,
        onClick = function() send("stop") end,
      }),
    }),
  })
end

local function fmtDuration(sec)
  if type(sec) ~= "number" or sec < 0 then
    return "—"
  end
  local s = math.floor(sec)
  local m = math.floor(s / 60)
  local rem = s % 60
  return string.format("%d:%02d", m, rem)
end

local function sessionSection()
  local s = snapshot.sessionSummary
  if not snapshot.running or type(s) ~= "table" then
    return nil
  end
  if (s.mapsCompleted or 0) == 0 and (s.currentZone or "") == "" then
    return nil
  end
  local pct = math.floor((tonumber(s.mappingRatio) or 0) * 100 + 0.5)
  local avg = fmtDuration(s.averageClearSec)
  return ui.row({
    align = "center",
    gap = 6,
    padding = 7,
    fill = "surface_container/0.55",
    radius = 8,
  }, {
    ui.column({ flexGrow = 1, gap = 1 }, {
      ui.label({ text = tr("panel.session_title"), fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
      ui.label({
        text = `{s.mapsCompleted or 0} maps · avg {avg} · {pct}% map`,
        fontSize = 12,
        fontWeight = "bold",
        color = "tertiary",
        maxLines = 1,
      }),
    }),
  })
end

local function sniperSection()
  local s = snapshot.liveSniperSummary
  if not snapshot.running or type(s) ~= "table" then
    return nil
  end
  local active = math.floor(tonumber(s.activeSubscriptions) or 0)
  local hits = math.floor(tonumber(s.hitsCount) or 0)
  if active <= 0 and hits <= 0 then
    return nil
  end

  local searchWord = active == 1 and "search" or "searches"
  local hitWord = hits == 1 and "hit" or "hits"
  local summaryText = `{active} active {searchWord} · {hits} {hitWord}`

  local colChildren = {
    ui.row({ align = "center", gap = 6 }, {
      ui.label({
        text = tr("panel.sniper_title"),
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.label({
        text = summaryText,
        fontSize = 10,
        fontWeight = "bold",
        color = "tertiary",
        maxLines = 1,
      }),
    }),
  }

  local hit = type(s.latestHit) == "table" and s.latestHit or nil
  if hit then
    local searchName = type(hit.searchName) == "string" and hit.searchName or ""
    local itemName = type(hit.itemName) == "string" and hit.itemName or ""
    local priceLabel = type(hit.priceLabel) == "string" and hit.priceLabel or ""

    local leftParts = {}
    if searchName ~= "" then
      table.insert(leftParts, searchName)
    end
    if itemName ~= "" then
      table.insert(leftParts, itemName)
    end
    local hitText = table.concat(leftParts, " · ")
    if priceLabel ~= "" then
      hitText = hitText ~= "" and `{hitText} — {priceLabel}` or priceLabel
    end

    if hitText ~= "" then
      table.insert(colChildren, ui.label({
        text = hitText,
        fontSize = 12,
        fontWeight = "bold",
        color = "primary",
        maxLines = 1,
      }))
    end
  end

  return ui.row({
    align = "center",
    gap = 6,
    padding = 7,
    fill = "surface_container/0.55",
    radius = 8,
  }, {
    ui.column({ flexGrow = 1, gap = 2 }, colChildren),
  })
end

render = function()
  local children = { header() }
  local currency = currencySection()
  if currency then
    table.insert(children, currency)
  end
  local sess = sessionSection()
  if sess then
    table.insert(children, sess)
  end
  local sniper = sniperSection()
  if sniper then
    table.insert(children, sniper)
  end
  table.insert(children, statusGrid())
  local whisper = whisperSection()
  if whisper then
    table.insert(children, whisper)
  end
  table.insert(children, actionsSection())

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
