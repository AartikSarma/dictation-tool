-- dictation_ui.lua: what you see of dictation. The menu bar shows a small
-- microphone: an outline when idle, red while recording, amber while it
-- works. A floating pill shows what dictation is doing. While you hold the key it shows a red dot, a live audio level and
-- a timer. Then it says "Working" while it transcribes and cleans up, and
-- flashes "Done", "Raw text", "No speech" or "Failed" before it fades out.
-- If the servers are stopped, a press only flashes "Servers stopped".
--
-- It is a plain hs.canvas with no mouse handler, so clicks pass through it
-- and it never takes focus. The level comes from sox's own progress meter,
-- so it costs no extra process and adds nothing to the paste.

local M = {}

local W, H = 184, 40
local BARS = 7
local COLORS = {
  recording = { red = 1, green = 0.27, blue = 0.23 },
  working   = { red = 1, green = 0.75, blue = 0.2 },
  done      = { red = 0.3, green = 0.85, blue = 0.4 },
  raw       = { red = 1, green = 0.75, blue = 0.2 },
  failed    = { red = 1, green = 0.27, blue = 0.23 },
  empty     = { white = 0.7 },
  stopped   = { white = 0.7 },
}
local LABELS = { done = "Done", raw = "Raw text", failed = "Failed", empty = "No speech",
                 stopped = "Servers stopped" }
local WIDE = { stopped = true } -- labels too long for the space beside the bars

local canvas, ticker, hideTimer
local position = "bottom"
local level, history, startedAt = 0, {}, 0

-- sox -S prints a progress line with a meter like "[ -===|==-  ]": one side
-- per channel half, "=" for a full cell, "-" for half a cell, "!" for
-- clipping. Returns the louder side as 0..1, or nil if the chunk has none.
function M.parseLevel(chunk)
  local meter
  for m in (chunk or ""):gmatch("%[([ %-=!]*|[ %-=!]*)%]") do meter = m end
  if not meter then return nil end
  local best = 0
  for side in meter:gmatch("[^|]+") do
    local _, full = side:gsub("[=!]", "")
    local _, half = side:gsub("%-", "")
    best = math.max(best, (full + half / 2) / 6)
  end
  return math.min(best, 1)
end

local function frame()
  local f = hs.screen.mainScreen():frame()
  if position == "mouse" then
    local p = hs.mouse.absolutePosition()
    local x = math.max(f.x, math.min(p.x + 16, f.x + f.w - W))
    local y = math.max(f.y, math.min(p.y + 24, f.y + f.h - H))
    return { x = x, y = y, w = W, h = H }
  end
  return { x = f.x + (f.w - W) / 2, y = f.y + f.h - H - 72, w = W, h = H }
end

local function build()
  local c = hs.canvas.new(frame())
  c:level(hs.canvas.windowLevels.overlay)
  c:behaviorAsLabels({ "canJoinAllSpaces", "stationary", "ignoresCycle" })
  c:clickActivating(false)
  c[1] = { type = "rectangle", action = "fill", roundedRectRadii = { xRadius = H / 2, yRadius = H / 2 },
           fillColor = { white = 0.08, alpha = 0.82 } }
  c[2] = { type = "circle", action = "fill", center = { x = 20, y = H / 2 }, radius = 6,
           fillColor = COLORS.recording }
  for i = 1, BARS do
    c[2 + i] = { type = "rectangle", action = "fill", fillColor = { white = 1, alpha = 0.9 },
                 roundedRectRadii = { xRadius = 2, yRadius = 2 },
                 frame = { x = 34 + (i - 1) * 7, y = H / 2 - 2, w = 4, h = 4 } }
  end
  c[3 + BARS] = { type = "text", text = "0:00", textSize = 15, textColor = { white = 1 },
                  frame = { x = 90, y = 9, w = W - 100, h = 24 } }
  return c
end

local function setText(t) canvas:elementAttribute(3 + BARS, "text", t) end
local function hideBars()
  for i = 1, BARS do canvas:elementAttribute(2 + i, "fillColor", { white = 1, alpha = 0 }) end
  canvas:elementAttribute(3 + BARS, "frame", { x = 34, y = 9, w = W - 44, h = 24 })
end
local function setDot(color) canvas:elementAttribute(2, "fillColor", color) end
local function setBars(heights)
  for i = 1, BARS do
    local h = math.max(4, math.floor((heights[i] or 0) * (H - 12)))
    canvas:elementAttribute(2 + i, "frame", { x = 34 + (i - 1) * 7, y = (H - h) / 2, w = 4, h = h })
  end
end

local function stopTimers()
  if ticker then ticker:stop(); ticker = nil end
  if hideTimer then hideTimer:stop(); hideTimer = nil end
end

-- Called ten times a second while recording: scroll the level history
-- and update the timer.
local function tick()
  table.remove(history, 1)
  table.insert(history, level)
  level = level * 0.6 -- fall back towards silence if sox goes quiet
  setBars(history)
  local secs = math.floor(hs.timer.secondsSinceEpoch() - startedAt)
  setText(string.format("%d:%02d", secs // 60, secs % 60))
end

function M.configure(cfgPosition) position = cfgPosition or "bottom" end

function M.recording()
  stopTimers()
  if canvas then canvas:delete() end
  canvas = build()
  level, history, startedAt = 0, {}, hs.timer.secondsSinceEpoch()
  for i = 1, BARS do history[i] = 0 end
  canvas:show()
  ticker = hs.timer.doEvery(0.1, tick)
end

-- Takes a chunk of sox's stderr and keeps the loudest level seen since
-- the last tick.
function M.level(chunk)
  local x = M.parseLevel(chunk)
  if x then level = math.max(level, x) end
end

function M.working()
  if not canvas then return end
  stopTimers()
  setDot(COLORS.working)
  setBars({})
  setText("Working")
end

-- kind: "done", "raw", "failed", "empty", "stopped", or nil to just hide.
function M.finish(kind)
  if not canvas then return end
  stopTimers()
  if not LABELS[kind] then M.hide(); return end
  setDot(COLORS[kind])
  setBars({})
  if WIDE[kind] then hideBars() end
  setText(LABELS[kind])
  hideTimer = hs.timer.doAfter((kind == "failed" or kind == "stopped") and 2 or 0.8, M.hide)
end

-- Flashes a message without recording, e.g. "stopped" when a press finds
-- the servers off.
function M.notice(kind)
  stopTimers()
  if canvas then canvas:delete() end
  canvas = build()
  canvas:show()
  M.finish(kind)
end

function M.hide()
  stopTimers()
  if canvas then canvas:delete(0.2); canvas = nil end
end

-- Menu bar icons, drawn once: a microphone 18 points high. The idle and
-- paused ones are templates, so macOS colours them to match a light or dark
-- menu bar; paused is the idle outline, faded.
local function drawMic(color, alpha)
  local ink = color or { white = 0, alpha = alpha or 1 }
  local c = hs.canvas.new({ x = 0, y = 0, w = 18, h = 18 })
  c[1] = { type = "rectangle", action = color and "fill" or "stroke", strokeWidth = 1.5,
           fillColor = ink, strokeColor = ink, roundedRectRadii = { xRadius = 3, yRadius = 3 },
           frame = { x = 6, y = 1.5, w = 6, h = 10 } }
  c[2] = { type = "rectangle", action = "fill", fillColor = ink, frame = { x = 8.25, y = 12, w = 1.5, h = 3 } }
  c[3] = { type = "rectangle", action = "fill", fillColor = ink, frame = { x = 5.5, y = 15, w = 7, h = 1.5 } }
  local img = c:imageFromCanvas()
  c:delete()
  return img
end

local icons
-- Returns the icon for a dictation state and whether it's a template.
function M.menuIcon(state)
  icons = icons or { idle = drawMic(nil), paused = drawMic(nil, 0.35),
                     recording = drawMic(COLORS.recording), working = drawMic(COLORS.working) }
  if icons[state] and state ~= "working" then
    return icons[state], state == "idle" or state == "paused"
  end
  return icons.working, false
end

M._canvas = function() return canvas end -- for tests

return M
