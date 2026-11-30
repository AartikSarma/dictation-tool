-- dictation.lua: hold a key, speak, let go; the cleaned-up text is pasted
-- at the cursor.
--
-- This module only handles the key, the microphone and the paste. sox's
-- `rec` records the clip; dictate.sh transcribes it locally and cleans it up
-- with a local model (or Apple's model, or Claude). Settings live in
-- ~/.config/dictation/config.json.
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
}

-- Holding one of these keys on its own starts recording.
local MODIFIERS = {
  rightalt   = { keycode = 61, flag = "alt" },
  rightcmd   = { keycode = 54, flag = "cmd" },
  rightctrl  = { keycode = 62, flag = "ctrl" },
  rightshift = { keycode = 60, flag = "shift" },
  fn         = { keycode = 63, flag = "fn" },
}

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

local ICONS = { idle = "◦", recording = "●", stopping = "…", processing = "…" }
local function setState(s)
  state = s
  if menu then menu:setTitle(ICONS[s]) end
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

local function finish()
  if wavPath then os.remove(wavPath) end
  recTask, wavPath, startedAt, cancelled = nil, nil, nil, false
  setState("idle")
end

local function transcribe()
  setState("processing")
  local releasedAt = hs.timer.secondsSinceEpoch()
  local task = hs.task.new("/bin/bash", function(code, out, err)
    if err and #err > 0 then print(err) end
    if code == 0 and out and #out > 0 then
      paste(out)
    elseif code ~= 0 then
      hs.alert.show("Dictation failed: see the Hammerspoon console")
    end
    print(string.format("dictation: %.2fs from release to done",
      hs.timer.secondsSinceEpoch() - releasedAt))
    finish()
  end, { expand(cfg.script_path), wavPath })
  if not task:start() then
    hs.alert.show("Dictation: couldn't run " .. cfg.script_path)
    finish()
  end
end

-- sox has finished writing the file (it closes the WAV cleanly on SIGINT).
local function onRecorderExit(_, _, err)
  if err and #err > 0 then print("dictation: rec: " .. err) end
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
  recTask = hs.task.new(cfg.rec_path, onRecorderExit,
    { "-q", "-c", "1", "-r", "16000", "-b", "16", wavPath })
  if not recTask:start() then
    hs.alert.show("Dictation: couldn't start " .. cfg.rec_path)
    finish()
    return
  end
  startedAt = hs.timer.secondsSinceEpoch()
  setState("recording")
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
  menu = hs.menubar.new()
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
end

M._state = function() return state end -- for tests

return M
