-- dictation.lua: hold a key, speak, let go; the cleaned-up text is pasted
-- at the cursor.
--
-- This module only handles the key, the microphone and the paste. sox's
-- `rec` records the clip; dictate.sh transcribes it locally and cleans it up
-- with a local model (or Apple's model, or Claude). Settings live in
-- ~/.config/dictation/config.json. The menu bar microphone and the
-- floating pill that shows the level and timer are in dictation_ui.lua.
-- The menu can also stop and start the background servers, pause the
-- hotkey, and start Hammerspoon at login.
--
-- In ~/.hammerspoon/init.lua:   dictation = require("dictation").start()

local M = {}

local HOME = os.getenv("HOME")
M.config_path = HOME .. "/.config/dictation/config.json"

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
  cursor_context = true,              -- read the text before the cursor (local backends only)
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
local contextPath, spaceBefore -- the text before the cursor, if read; add a space when pasting?
local menu, taps, hotkey, watchdog = nil, {}, nil, nil
local transcriberDown = false -- last known: is the transcription server off?

local function expand(path) return (path:gsub("^~", HOME)) end

local function loadConfig()
  local c = {}
  for k, v in pairs(DEFAULTS) do c[k] = v end
  for k, v in pairs(hs.json.read(M.config_path) or {}) do c[k] = v end
  return c
end

-- Pausing turns the hotkey off until you unpause, across reloads.
local function paused() return hs.settings.get("dictation.paused") == true end

local TEXT_ICONS = { idle = "◦", paused = "◌", recording = "●", stopping = "…", processing = "…" }
local function setState(s)
  state = s
  if not menu then return end
  local look = (s == "idle" and paused()) and "paused" or s
  menu:setTooltip(look == "paused" and "Dictation (paused)" or "Dictation")
  local ok, icon, template = false, nil, nil
  if hasUI then ok, icon, template = pcall(ui.menuIcon, look) end
  if ok and icon then
    menu:setIcon(icon, template)
  else
    menu:setTitle(TEXT_ICONS[look])
  end
end

-- Background servers --------------------------------------------------------

-- The launchd agents install.sh sets up. Whisper and Parakeet are the two
-- transcription servers (only one runs at a time); llama is the cleanup model.
local AGENT_DIR = HOME .. "/Library/LaunchAgents/"
local TRANSCRIBERS = { "com.dictation.whisper-server", "com.dictation.parakeet-server" }
local LLAMA = "com.dictation.llama-server"

local function needsLlama()
  return cfg.cleanup == nil or cfg.cleanup == "llama"
end

-- Reads launchd's view of the dictation agents: which are running (have a
-- PID) and which are disabled (stopped from the menu, so they stay off
-- after a restart).
function M.servers()
  local s = { running = {}, disabled = {} }
  local list = hs.execute("launchctl list") or ""
  for pid, label in list:gmatch("([%d%-]+)%s+%S+%s+(com%.dictation%.[%w%-]+)") do
    if pid ~= "-" then s.running[label] = true end
  end
  local disabled = hs.execute("launchctl print-disabled gui/$(id -u)") or ""
  for label, value in disabled:gmatch('"(com%.dictation%.[%w%-]+)"%s*=>%s*(%w+)') do
    if value == "disabled" or value == "true" then s.disabled[label] = true end
  end
  s.transcriber = s.running[TRANSCRIBERS[1]] or s.running[TRANSCRIBERS[2]] or false
  s.llama = s.running[LLAMA] or false
  s.any = next(s.running) ~= nil
  transcriberDown = not s.transcriber
  return s
end

local function serverStatus(s)
  if s.transcriber and (s.llama or not needsLlama()) then return "running" end
  if not s.any then return "stopped" end
  return s.transcriber and "cleanup model stopped" or "transcription stopped"
end

-- Runs launchctl for each agent in the background, then reports.
local function runLaunchctl(script, labels, done)
  local args = { "-c", script, "launchctl" } -- the labels become $1, $2...
  for _, l in ipairs(labels) do table.insert(args, l) end
  local task = hs.task.new("/bin/sh", function(_, _, err)
    if err and #err > 0 then print("dictation: launchctl: " .. err) end
    done(M.servers())
  end, args)
  if not task:start() then hs.alert.show("Dictation: couldn't run launchctl") end
end

-- Stop unloads each running agent, so KeepAlive can't bring it back, and
-- disables it, so it stays off after a restart until you start it again.
function M.stopServers()
  local labels = {}
  for label in pairs(M.servers().running) do table.insert(labels, label) end
  table.sort(labels)
  if #labels == 0 then hs.alert.show("Dictation servers are already stopped"); return end
  runLaunchctl([[uid=$(id -u); for l; do launchctl bootout "gui/$uid/$l"; launchctl disable "gui/$uid/$l"; done]],
    labels, function() hs.alert.show("Dictation servers stopped") end)
end

-- Start brings back the agents Stop disabled. If none are disabled, it
-- starts the ones install.sh sets up: Whisper, and llama when the cleanup
-- uses it.
function M.startServers()
  local s, labels = M.servers(), {}
  for label in pairs(s.disabled) do
    if hs.fs.attributes(AGENT_DIR .. label .. ".plist") then table.insert(labels, label) end
  end
  if #labels == 0 then
    local wanted = {}
    if not s.transcriber then table.insert(wanted, TRANSCRIBERS[1]) end
    if needsLlama() and not s.llama then table.insert(wanted, LLAMA) end
    for _, label in ipairs(wanted) do
      if hs.fs.attributes(AGENT_DIR .. label .. ".plist") then table.insert(labels, label) end
    end
  end
  table.sort(labels)
  if #labels == 0 then hs.alert.show("Dictation: no server to start (run install.sh?)"); return end
  runLaunchctl([[uid=$(id -u); for l; do launchctl enable "gui/$uid/$l"; ]] ..
    [[launchctl bootstrap "gui/$uid" "$HOME/Library/LaunchAgents/$l.plist"; done]],
    labels, function(after)
      hs.alert.show(after.transcriber and "Dictation servers started"
        or "Dictation: servers didn't start; see the Hammerspoon console")
    end)
end

-- Says the transcription server is off: on the pill, or as an alert when
-- the pill is turned off.
local function tellStopped()
  if overlay == NO_OVERLAY then
    hs.alert.show("Dictation servers are stopped; start them from the microphone menu")
  end
end

local function sound(name)
  if cfg.sounds then
    local s = hs.sound.getByName(name)
    if s then s:play() end
  end
end

-- Text before the cursor ------------------------------------------------------

local CONTEXT_CHARS = 1000

-- Byte position in s just before the given number of UTF-16 code units,
-- the unit macOS Accessibility counts text in.
local function utf16ToByte(s, units)
  local count = 0
  for pos, code in utf8.codes(s) do
    if count >= units then return pos - 1 end
    count = count + (code >= 0x10000 and 2 or 1)
  end
  return #s
end

-- Reads up to maxChars characters before the cursor in the focused text
-- field through macOS Accessibility. It never uses the clipboard or sends
-- keystrokes and skips password fields. Returns the text ("" when the cursor
-- is at the start of the field) and whether it was cut short, or nil when
-- the app doesn't expose its text this way (many browsers and Electron apps).
local function readBeforeCursor(maxChars)
  local ax = hs.axuielement
  if not ax then return nil end
  local ok, text, cut = pcall(function()
    local system = ax.systemWideElement()
    pcall(function() system:setTimeout(0.25) end) -- don't hang on a busy app
    local el = system:attributeValue("AXFocusedUIElement")
    if not el then return nil end
    if el:attributeValue("AXRole") == "AXSecureTextField"
      or el:attributeValue("AXSubrole") == "AXSecureTextField" then return nil end
    local range = el:attributeValue("AXSelectedTextRange")
    if type(range) ~= "table" or type(range.location) ~= "number" or range.location < 0 then
      return nil
    end
    if range.location == 0 then return "", false end
    local start = math.max(0, range.location - maxChars)
    local before = el:parameterizedAttributeValue("AXStringForRange",
      { location = start, length = range.location - start })
    if type(before) ~= "string" then
      local value = el:attributeValue("AXValue")
      if type(value) ~= "string" then return nil end
      before, start = value:sub(1, utf16ToByte(value, range.location)), 0
    end
    return before, start > 0
  end)
  if not ok or type(text) ~= "string" then return nil end
  local n = utf8.len(text)
  if not n then return nil end
  if n > maxChars then text, cut = text:sub(utf8.offset(text, -maxChars)), true end
  return text, cut
end

-- The context for the cleanup model: whole words, and some non-space text.
local function contextFrom(text, cut)
  if not text then return nil end
  if cut then text = text:gsub("^%S*%s+", "", 1) end
  if not text:find("%S") then return nil end
  return text
end

function M.readCursorContext() return contextFrom(readBeforeCursor(CONTEXT_CHARS)) end

-- Does text pasted after `before` need a space first? Not at the start of a
-- field or line, after a space, or after an opening bracket or quote.
local OPENERS = { ["("] = true, ["["] = true, ["{"] = true, ["/"] = true, ["—"] = true,
  ["“"] = true, ["‘"] = true, ["«"] = true, ["¿"] = true, ["¡"] = true }
function M.needsSpaceAfter(before)
  local last = before:match("[%z\1-\127\194-\244][\128-\191]*$")
  if not last or last:find("^%s$") or last == "\194\160" or OPENERS[last] then return false end
  if last == '"' or last == "'" or last == "-" then
    -- Straight quotes and dashes open when they follow a space ("say "|),
    -- and close or join otherwise (said "yes"|, well-|).
    local prev = before:sub(1, -2):match("[%z\1-\127\194-\244][\128-\191]*$")
    if last == "-" then return prev ~= nil and prev:find("^%s$") ~= nil end
    return prev ~= nil and not prev:find("^[%s%(%[{]$")
  end
  return true
end

-- When Accessibility can't read the field, the last paste stands in: the
-- same app and window within SPACE_MEMORY_SECONDS, with no space typed since,
-- most likely means you're carrying on where the last dictation ended.
-- Typing updates it (see the keyDown tap); moving the cursor with keys
-- forgets it.
local SPACE_MEMORY_SECONDS = 600
local lastPaste -- { app, win, at, endsInSpace }
local target = {} -- the app and window focused when recording started

local function focusedTarget()
  local ok, app, win = pcall(function()
    local a = hs.application.frontmostApplication()
    local w = hs.window.focusedWindow()
    return a and a:bundleID(), w and w:id()
  end)
  if ok then return { app = app, win = win } end
  return {}
end

local function rememberedSpace()
  local l = lastPaste
  return l ~= nil and l.app ~= nil and l.app == target.app and l.win == target.win
    and hs.timer.secondsSinceEpoch() - l.at <= SPACE_MEMORY_SECONDS and not l.endsInSpace
end

local function usesContext()
  return cfg.cursor_context ~= false and cfg.cleanup ~= "anthropic" and cfg.cleanup ~= true
end

-- Works out the spacing, and saves the text before the cursor for dictate.sh
-- next to the clip. The spacing needs only the last character, which is read
-- even with the context feature off or with Claude, and never leaves this
-- function; the file holds only what was already on screen and is deleted
-- with the clip.
local function captureContext()
  contextPath = nil
  target = focusedTarget()
  local text, cut = readBeforeCursor(usesContext() and CONTEXT_CHARS or 2)
  if text then spaceBefore = M.needsSpaceAfter(text) else spaceBefore = rememberedSpace() end
  if not usesContext() then return end
  text = contextFrom(text, cut)
  if not text then return end
  local path = wavPath:gsub("%.wav$", "-context.txt")
  local f = io.open(path, "w")
  if not f then return end
  f:write(text)
  f:close()
  contextPath = path
end

-- Keeps the last-paste memory honest as you type: a space, Return or Tab
-- means no space is needed; another character means one is; Delete, arrows
-- and shortcuts move or change things in ways it can't follow, so it forgets.
local KEEP_SPACE = { [49] = true, [36] = true, [76] = true, [48] = true } -- space, return, enter, tab
local FORGET = { [51] = true, [117] = true, [53] = true, [123] = true, [124] = true, [125] = true,
  [126] = true, [115] = true, [119] = true, [116] = true, [121] = true }
local function trackTyping(e)
  if not lastPaste or not e then return end
  local code, flags = e:getKeyCode(), e:getFlags() or {}
  -- Our own ⌘V arrives here just after the paste; it changes nothing.
  if code == 9 and flags.cmd and hs.timer.secondsSinceEpoch() - lastPaste.at < 2 then return end
  if KEEP_SPACE[code] and not flags.cmd then lastPaste.endsInSpace = true
  elseif FORGET[code] or flags.cmd or flags.ctrl then lastPaste = nil
  else lastPaste.endsInSpace = false end
end

-- Paste text at the cursor, then put the old clipboard back. The transient
-- marker asks clipboard managers not to keep the dictated text.
local function paste(text)
  if spaceBefore and text:find("^[^%s%.,;:!?%)%]}]") then text = " " .. text end
  if target.app then
    lastPaste = { app = target.app, win = target.win, at = hs.timer.secondsSinceEpoch(),
                  endsInSpace = text:find("%s$") ~= nil }
  end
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
-- "failed", "empty", "stopped", or nil to hide it straight away.
local function finish(kind)
  overlay.finish(kind)
  if wavPath then os.remove(wavPath) end
  if contextPath then os.remove(contextPath) end
  recTask, wavPath, startedAt, cancelled = nil, nil, nil, false
  contextPath, spaceBefore = nil, false
  setState("idle")
end

local function transcribe()
  setState("processing")
  overlay.working()
  local releasedAt = hs.timer.secondsSinceEpoch()
  local task = hs.task.new("/bin/bash", function(code, out, err)
    if err and #err > 0 then print(err) end
    local kind = "empty"
    if code ~= 0 and (err or ""):find("transcription server not reachable", 1, true) then
      kind, transcriberDown = "stopped", true
      tellStopped()
    elseif code ~= 0 then
      kind = "failed"
      hs.alert.show("Dictation failed: see the Hammerspoon console")
    elseif out and #out > 0 then
      kind = (err or ""):find("pasting raw transcript", 1, true) and "raw" or "done"
      paste(out)
    end
    print(string.format("dictation: %.2fs from release to done",
      hs.timer.secondsSinceEpoch() - releasedAt))
    finish(kind)
  end, { expand(cfg.script_path), wavPath, contextPath })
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
  if state ~= "idle" or paused() then return end
  -- Last we knew, the transcription server was off: check again before
  -- saying so, since it may have been started from Terminal.
  if transcriberDown and not M.servers().transcriber then
    overlay.notice("stopped")
    tellStopped()
    return
  end
  wavPath = string.format("%s/dictation-%d.wav",
    hs.fs.temporaryDirectory():gsub("/$", ""), hs.timer.absoluteTime())
  cancelled = false
  -- The mic opens at its own rate (often 48 kHz) and the rate effect
  -- resamples to the 16 kHz Whisper wants. Asking the device for 16 kHz
  -- with -r makes sox warn that it can't.
  recTask = hs.task.new(cfg.rec_path, onRecorderExit, onRecorderOutput,
    { "-S", "-c", "1", "-b", "16", wavPath, "rate", "16k" })
  if not recTask:start() then
    hs.alert.show("Dictation: couldn't start " .. cfg.rec_path)
    finish()
    return
  end
  startedAt = hs.timer.secondsSinceEpoch()
  setState("recording")
  overlay.recording()
  sound("Tink")
  captureContext() -- after the mic is open, so a slow app costs no audio
  maxTimer = hs.timer.doAfter(cfg.max_seconds, function() M.stopRecording(false) end)
end

function M.stopRecording(cancel)
  if state ~= "recording" then return end
  cancelled = cancel
  setState("stopping")
  recTask:interrupt()
end

-- Settings menu --------------------------------------------------------------

-- Sets one key in config.json to a JSON value (given as text), keeping the
-- rest of the file as you wrote it, then reloads. A value that would leave
-- the file unreadable isn't written.
function M.set(key, json)
  if state ~= "idle" then hs.alert.show("Dictation is busy; try again in a moment"); return end
  local f = io.open(M.config_path)
  local text = f and f:read("a") or "{\n}\n"
  if f then f:close() end
  local new, n = text, 0
  for _, valuePattern in ipairs({ "%b{}", '"[^"]*"', "[%w%.%-]+" }) do
    new, n = text:gsub('("' .. key .. '"%s*:%s*)' .. valuePattern, "%1" .. json:gsub("%%", "%%%%"), 1)
    if n > 0 then break end
  end
  if n == 0 then
    local sep = text:find('"') and "," or ""
    new = text:gsub("^%s*{", '{\n  "' .. key .. '": ' .. json .. sep, 1)
  end
  local ok, parsed = pcall(hs.json.decode, new)
  if not ok or type(parsed) ~= "table" then
    hs.alert.show("Dictation: couldn't update config.json; edit it by hand")
    return
  end
  f = assert(io.open(M.config_path .. ".tmp", "w"))
  f:write(new)
  f:close()
  os.rename(M.config_path .. ".tmp", M.config_path)
  M.start()
end

local CLEANUPS = {
  { "llama", "Local model (llama.cpp)" },
  { "apple", "Apple's on-device model" },
  { "anthropic", "Claude Haiku (sends text to Anthropic)" },
  { "none", "Off: paste the raw transcript" },
}
local HOTKEY_NAMES = {
  { "rightalt", "Right Option" }, { "rightcmd", "Right Command" },
  { "rightctrl", "Right Control" }, { "rightshift", "Right Shift" }, { "fn", "Fn" },
}

function M.setPaused(on)
  hs.settings.set("dictation.paused", on)
  if on and state == "recording" then M.stopRecording(true) end
  setState(state)
end

-- Built each time the menu opens, so the ticks match config.json and the
-- server status is current.
local function settingsMenu()
  local cleanup, hotkeys = {}, {}
  local current = cfg.cleanup or "llama"
  local appleReady = hs.fs.attributes(expand(cfg.apple_helper_path or "~/.dictation/apple-cleanup")) ~= nil
  for _, c in ipairs(CLEANUPS) do
    local missing = c[1] == "apple" and not appleReady
    table.insert(cleanup, {
      title = c[2] .. (missing and " (not set up; see README)" or ""),
      checked = current == c[1], disabled = missing,
      fn = function() M.set("cleanup", '"' .. c[1] .. '"') end,
    })
  end
  for _, h in ipairs(HOTKEY_NAMES) do
    table.insert(hotkeys, {
      title = "Hold " .. h[2], checked = cfg.hotkey.modifier == h[1],
      fn = function() M.set("hotkey", '{ "modifier": "' .. h[1] .. '" }') end,
    })
  end
  if not cfg.hotkey.modifier then
    table.insert(hotkeys, { title = "Your shortcut in config.json", checked = true, disabled = true })
  end
  local servers = M.servers()
  local status = serverStatus(servers)
  local launchAtLogin = hs.autoLaunch()
  local toClaude = current == "anthropic" or cfg.cleanup == true
  return {
    { title = "Servers: " .. status, disabled = true },
    { title = "Stop servers", disabled = not servers.any, fn = M.stopServers },
    { title = "Start servers", disabled = status == "running", fn = M.startServers },
    { title = "Pause dictation", checked = paused(), fn = function() M.setPaused(not paused()) end },
    { title = "Launch at login", checked = launchAtLogin, fn = function() hs.autoLaunch(not launchAtLogin) end },
    { title = "-" },
    { title = "Cleanup", menu = cleanup },
    { title = "Hotkey", menu = hotkeys },
    { title = "Sounds", checked = cfg.sounds, fn = function() M.set("sounds", tostring(not cfg.sounds)) end },
    { title = "Show overlay", checked = cfg.overlay, fn = function() M.set("overlay", tostring(not cfg.overlay)) end },
    { title = "Use text before cursor" .. (toClaude and " (off with Claude)" or ""),
      checked = cfg.cursor_context ~= false and not toClaude, disabled = toClaude,
      fn = function() M.set("cursor_context", tostring(cfg.cursor_context == false)) end },
    { title = "-" },
    { title = "Reload dictation config", fn = M.start },
    { title = "Open config", fn = function() hs.execute("open -t '" .. M.config_path .. "'") end },
  }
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
  taps.keys = hs.eventtap.new({ types.keyDown }, function(e)
    if state == "recording" then M.stopRecording(true) else trackTyping(e) end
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
  menu:setMenu(settingsMenu)
  setState("idle")
  M.servers()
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
