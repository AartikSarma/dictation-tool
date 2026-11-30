-- dictation.lua: hold a key, speak, let go; the cleaned-up text is pasted
-- at the cursor.
--
-- This module only handles the key, the microphone and the paste. sox's
-- `rec` records the clip; dictate.sh transcribes it locally and cleans it up
-- with a local model (or Apple's model, or Claude). Settings live in
-- ~/.config/dictation/config.json. The menu bar microphone and the
-- floating pill that shows the level and timer are in dictation_ui.lua.
--
-- In ~/.hammerspoon/init.lua:   dictation = require("dictation").start()

local M = {}

local HOME = os.getenv("HOME")
local CONFIG_PATH = HOME .. "/.config/dictation/config.json"

local DEFAULTS = {
  hotkey = { modifier = "rightalt" }, -- or { mods = {"ctrl", "alt"}, key = "d" }
  min_seconds = 0.3,                  -- shorter presses are ignored
  max_seconds = 300,                  -- recording stops on its own after this
  sounds = true,
  restore_clipboard_after_seconds = 0.5,
  rec_path = "/opt/homebrew/bin/rec",
  script_path = "~/.dictation/dictate.sh",
  overlay = true,                     -- floating pill with level and timer
  overlay_position = "bottom",        -- or "mouse" to show it by the pointer
}

-- Holding one of these keys on its own starts recording.
local MODIFIERS = {
  rightalt   = { keycode = 61, flag = "alt" },
  rightcmd   = { keycode = 54, flag = "cmd" },
  rightctrl  = { keycode = 62, flag = "ctrl" },
  rightshift = { keycode = 60, flag = "shift" },
  fn         = { keycode = 63, flag = "fn" },
}

-- The pill and the drawn icons are optional: without dictation_ui.lua the
-- menu bar falls back to text, and with "overlay": false there's no pill.
local NO_OVERLAY = setmetatable({}, { __index = function() return function() end end })
local hasUI, ui = pcall(require, "dictation_ui")
local overlay = NO_OVERLAY

local cfg
local state = "idle" -- idle -> recording -> stopping -> processing -> idle
local recTask, wavPath, startedAt, cancelled, maxTimer
local menu, taps, hotkey, watchdog = nil, {}, nil, nil

local function expand(path) return (path:gsub("^~", HOME)) end

local function loadConfig()
  local c = {}
  for k, v in pairs(DEFAULTS) do c[k] = v end
  for k, v in pairs(hs.json.read(CONFIG_PATH) or {}) do c[k] = v end
  return c
end

local TEXT_ICONS = { idle = "◦", recording = "●", stopping = "…", processing = "…" }
local function setState(s)
  state = s
  if not menu then return end
  local ok, icon, template = false, nil, nil
  if hasUI then ok, icon, template = pcall(ui.menuIcon, s) end
  if ok and icon then
    menu:setIcon(icon, template)
  else
    menu:setTitle(TEXT_ICONS[s])
  end
end

local function sound(name)
  if cfg.sounds then
    local s = hs.sound.getByName(name)
    if s then s:play() end
  end
end

-- Paste text at the cursor, then put the old clipboard back. The transient
-- marker asks clipboard managers not to keep the dictated text.
local function paste(text)
  local saved = hs.pasteboard.readAllData()
  hs.pasteboard.writeAllData({
    ["public.utf8-plain-text"] = text,
    ["org.nspasteboard.TransientType"] = "",
  })
  hs.eventtap.keyStroke({ "cmd" }, "v", 0)
  hs.timer.doAfter(cfg.restore_clipboard_after_seconds, function()
    if saved and next(saved) then
      hs.pasteboard.writeAllData(saved)
    else
      hs.pasteboard.clearContents()
    end
  end)
end

-- kind is what the overlay flashes before it hides: "done", "raw",
-- "failed", "empty", or nil to hide it straight away.
local function finish(kind)
  overlay.finish(kind)
  if wavPath then os.remove(wavPath) end
  recTask, wavPath, startedAt, cancelled = nil, nil, nil, false
  setState("idle")
end

local function transcribe()
  setState("processing")
  overlay.working()
  local releasedAt = hs.timer.secondsSinceEpoch()
  local task = hs.task.new("/bin/bash", function(code, out, err)
    if err and #err > 0 then print(err) end
    local kind = "empty"
    if code ~= 0 then
      kind = "failed"
      hs.alert.show("Dictation failed: see the Hammerspoon console")
    elseif out and #out > 0 then
      kind = (err or ""):find("pasting raw transcript", 1, true) and "raw" or "done"
      paste(out)
    end
    print(string.format("dictation: %.2fs from release to done",
      hs.timer.secondsSinceEpoch() - releasedAt))
    finish(kind)
  end, { expand(cfg.script_path), wavPath })
  if not task:start() then
    hs.alert.show("Dictation: couldn't run " .. cfg.script_path)
    finish("failed")
  end
end

-- sox's stderr is mostly progress lines; print only its warnings and errors.
local function printSoxProblems(err)
  for line in (err or ""):gsub("\r", "\n"):gmatch("[^\n]+") do
    if line:find(" FAIL ") or line:find(" WARN ") then print("dictation: rec: " .. line) end
  end
end

-- With -S, sox writes a progress line with a peak meter several times a
-- second while it records. The overlay reads the meter from it, so the
-- level costs no extra process and nothing on release.
local function onRecorderOutput(_, _, err)
  overlay.level(err)
  printSoxProblems(err)
  return true
end

-- sox has finished writing the file (it closes the WAV cleanly on SIGINT).
local function onRecorderExit(_, _, err)
  printSoxProblems(err)
  if maxTimer then maxTimer:stop(); maxTimer = nil end
  local held = hs.timer.secondsSinceEpoch() - startedAt
  if cancelled or held < cfg.min_seconds then
    finish()
  else
    transcribe()
  end
end

function M.startRecording()
  if state ~= "idle" then return end
  wavPath = string.format("%s/dictation-%d.wav",
    hs.fs.temporaryDirectory():gsub("/$", ""), hs.timer.absoluteTime())
  cancelled = false
  recTask = hs.task.new(cfg.rec_path, onRecorderExit, onRecorderOutput,
    { "-S", "-c", "1", "-r", "16000", "-b", "16", wavPath })
  if not recTask:start() then
    hs.alert.show("Dictation: couldn't start " .. cfg.rec_path)
    finish()
    return
  end
  startedAt = hs.timer.secondsSinceEpoch()
  setState("recording")
  overlay.recording()
  sound("Tink")
  maxTimer = hs.timer.doAfter(cfg.max_seconds, function() M.stopRecording(false) end)
end

function M.stopRecording(cancel)
  if state ~= "recording" then return end
  cancelled = cancel
  setState("stopping")
  recTask:interrupt()
end

local function bindModifier(name)
  local m = MODIFIERS[name] or error("dictation: unknown modifier " .. tostring(name))
  local down = false
  local types = hs.eventtap.event.types
  taps.flags = hs.eventtap.new({ types.flagsChanged }, function(e)
    if e:getKeyCode() == m.keycode then
      if not down and e:getFlags()[m.flag] then
        down = true
        M.startRecording()
      elseif down then
        down = false
        M.stopRecording(false)
      end
    end
    return false
  end)
  -- Any other key while the modifier is held means it's part of a shortcut
  -- (or a typed character), not dictation: drop the recording.
  taps.keys = hs.eventtap.new({ types.keyDown }, function()
    if state == "recording" then M.stopRecording(true) end
    return false
  end)
  for _, t in pairs(taps) do t:start() end
  -- macOS can switch event taps off; switch them back on.
  watchdog = hs.timer.doEvery(5, function()
    for _, t in pairs(taps) do
      if not t:isEnabled() then t:start() end
    end
  end)
end

function M.start()
  M.stop()
  cfg = loadConfig()
  overlay = (cfg.overlay and hasUI) and ui or NO_OVERLAY
  overlay.configure(cfg.overlay_position)
  menu = hs.menubar.new()
  menu:setTooltip("Dictation")
  menu:setMenu({
    { title = "Reload dictation config", fn = M.start },
    { title = "Open config", fn = function() hs.execute("open -t '" .. CONFIG_PATH .. "'") end },
  })
  setState("idle")
  if cfg.hotkey.modifier then
    bindModifier(cfg.hotkey.modifier)
  else
    hotkey = hs.hotkey.bind(cfg.hotkey.mods, cfg.hotkey.key,
      M.startRecording, function() M.stopRecording(false) end)
  end
  return M
end

function M.stop()
  for _, t in pairs(taps) do t:stop() end
  taps = {}
  if watchdog then watchdog:stop(); watchdog = nil end
  if hotkey then hotkey:delete(); hotkey = nil end
  if menu then menu:delete(); menu = nil end
  overlay.hide()
end

M._state = function() return state end -- for tests

return M
