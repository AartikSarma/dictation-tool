-- Tests dictation.lua's logic with a fake `hs` table (no macOS needed).
-- Run from the repo root: lua tests/test_dictation.lua
package.path = "./?.lua;" .. package.path

local now = 100
local tasks, taps, timers, pasted, keystrokes, alerts, menus = {}, {}, {}, {}, {}, {}, {}
local clipboard = { ["public.utf8-plain-text"] = "old clipboard" }
local configJSON = { hotkey = { modifier = "rightalt" }, sounds = false }

-- A fake launchd: which agents are running and which are disabled, and
-- the launchctl commands the menu runs.
local launchd = {
  running = { ["com.dictation.whisper-server"] = 812, ["com.dictation.llama-server"] = 813 },
  disabled = {},
}
local installed = { ["com.dictation.whisper-server"] = true, ["com.dictation.llama-server"] = true }
local executed, settings, autoLaunch = {}, {}, false
local function fakeExecute(cmd)
  table.insert(executed, cmd)
  if cmd == "launchctl list" then
    local out = "PID\tStatus\tLabel\n-\t0\tcom.apple.something\n"
    for _, label in ipairs({ "com.dictation.whisper-server", "com.dictation.llama-server",
                             "com.dictation.parakeet-server" }) do
      if launchd.running[label] then
        out = out .. launchd.running[label] .. "\t0\t" .. label .. "\n"
      end
    end
    return out
  elseif cmd:find("print%-disabled") then
    local out = "disabled services = {\n\t\"com.apple.other\" => disabled\n"
    for label in pairs(launchd.disabled) do out = out .. '\t"' .. label .. '" => disabled\n' end
    return out .. "}\n"
  end
  return ""
end

local function newTask(path, callback, stream, args)
  if type(stream) ~= "function" then stream, args = nil, stream end
  local t = { path = path, callback = callback, stream = stream, args = args, interrupted = false }
  function t:start() self.started = true; return true end
  function t:interrupt() self.interrupted = true end
  table.insert(tasks, t)
  return t
end

local function newTimer(fn, secs)
  local t = { fn = fn, secs = secs }
  function t:stop() t.stopped = true end
  table.insert(timers, t)
  return t
end
local function lastTimer(secs)
  for i = #timers, 1, -1 do if timers[i].secs == secs then return timers[i] end end
end

-- A fake canvas: numbered elements, and the calls the overlay makes.
local canvases = {}
local function newCanvas(frame)
  local c = { frame = frame, el = {}, shown = false, deleted = false,
              activates = true, hasMouse = false, lvl = 0, behavior = {} }
  local methods = {
    level = function(self, l) self.lvl = l end,
    behaviorAsLabels = function(self, b) self.behavior = b end,
    clickActivating = function(self, v) self.activates = v end,
    mouseCallback = function(self) self.hasMouse = true end,
    show = function(self) self.shown = true end,
    delete = function(self) self.deleted = true end,
    elementAttribute = function(self, i, k, v) self.el[i][k] = v end,
    imageFromCanvas = function(self) return { drawn = self.el } end,
  }
  setmetatable(c, { __index = methods, __newindex = function(t, i, v) t.el[i] = v end })
  table.insert(canvases, c)
  return c
end

-- Stands in for hs.json.decode: rejects the mistakes a text edit could make.
local function decode(text)
  if text:find(",%s*}") or text:find(",%s*,") or not text:find("^%s*{.*}%s*$") then
    error("invalid JSON")
  end
  return {}
end

hs = {
  json = { read = function() return configJSON end, decode = decode },
  task = { new = newTask },
  timer = {
    secondsSinceEpoch = function() return now end,
    absoluteTime = function() return 123456 end,
    doAfter = function(secs, fn) return newTimer(fn, secs) end,
    doEvery = function(secs, fn) return newTimer(fn, secs) end,
  },
  fs = { temporaryDirectory = function() return "/private/tmp/user/" end,
         attributes = function(path)
           local label = path:match("LaunchAgents/(.-)%.plist$")
           if label and installed[label] then return { mode = "file" } end
           return nil
         end },
  settings = { get = function(k) return settings[k] end, set = function(k, v) settings[k] = v end },
  autoLaunch = function(v) if v ~= nil then autoLaunch = v end; return autoLaunch end,
  menubar = { new = function()
    local m = {
      setTitle = function(self, t) self.title = t end,
      setIcon = function(self, img, template) self.icon, self.template = img, template end,
      setTooltip = function(self, t) self.tooltip = t end, delete = function() end,
      setMenu = function(self, m) self.menu = m end,
    }
    table.insert(menus, m)
    return m
  end },
  sound = { getByName = function() return nil end },
  alert = { show = function(msg) table.insert(alerts, msg) end },
  pasteboard = {
    readAllData = function() return clipboard end,
    writeAllData = function(d) clipboard = d; table.insert(pasted, d) end,
    clearContents = function() clipboard = {} end,
  },
  eventtap = {
    event = { types = { flagsChanged = "flagsChanged", keyDown = "keyDown" } },
    new = function(types, fn)
      local t = { kind = types[1], fn = fn, enabled = false }
      function t:start() self.enabled = true end
      function t:stop() self.enabled = false end
      function t:isEnabled() return self.enabled end
      taps[t.kind] = t
      return t
    end,
    keyStroke = function(mods, key) table.insert(keystrokes, mods[1] .. "+" .. key) end,
  },
  hotkey = { bind = function() return { delete = function() end } end },
  execute = fakeExecute,
  canvas = { new = newCanvas, windowLevels = { overlay = 102 } },
  screen = { mainScreen = function()
    return { frame = function() return { x = 0, y = 25, w = 1440, h = 875 } end }
  end },
  mouse = { absolutePosition = function() return { x = 600, y = 400 } end },
}

local function event(keycode, flags)
  return { getKeyCode = function() return keycode end, getFlags = function() return flags end }
end
local function pressRightOption() taps.flagsChanged.fn(event(61, { alt = true })) end
local function releaseRightOption() taps.flagsChanged.fn(event(61, {})) end

local pass, fail = 0, 0
local function check(desc, ok)
  if ok then pass = pass + 1; print("ok   " .. desc) else fail = fail + 1; print("FAIL " .. desc) end
end

local d = require("dictation").start()
check("taps started", taps.flagsChanged.enabled and taps.keyDown.enabled)

-- 1. Normal dictation: hold, speak 2 s, release.
pressRightOption()
check("press starts recording", d._state() == "recording")
local rec = tasks[#tasks]
check("rec records mono 16-bit, resampled to 16 kHz after the mic",
  rec.path == "/opt/homebrew/bin/rec" and table.concat(rec.args, " ") ==
  "-S -c 1 -b 16 /private/tmp/user/dictation-123456.wav rate 16k")
check("rec doesn't ask the mic for 16 kHz", not table.concat(rec.args, " "):find("-r ", 1, true))
pressRightOption() -- a repeat flagsChanged while held must not restart
check("held key doesn't start a second recording", #tasks == 1)
now = now + 2
releaseRightOption()
check("release interrupts rec (SIGINT)", rec.interrupted and d._state() == "stopping")
rec.callback(0, "", "")
local script = tasks[#tasks]
check("then runs dictate.sh on the clip", script.path == "/bin/bash" and
  script.args[1] == os.getenv("HOME") .. "/.dictation/dictate.sh" and
  script.args[2] == "/private/tmp/user/dictation-123456.wav")
check("state is processing", d._state() == "processing")
script.callback(0, "Hello there.", "dictate: transcribe 0.6s")
check("pastes via cmd+v", keystrokes[#keystrokes] == "cmd+v")
check("clipboard held the text, marked transient",
  pasted[1]["public.utf8-plain-text"] == "Hello there." and pasted[1]["org.nspasteboard.TransientType"] == "")
lastTimer(0.5).fn() -- restore timer fires
check("old clipboard restored", clipboard["public.utf8-plain-text"] == "old clipboard")
check("back to idle", d._state() == "idle")

-- 2. A tap shorter than min_seconds is discarded.
local n = #tasks
pressRightOption(); now = now + 0.1; releaseRightOption()
tasks[#tasks].callback(0, "", "")
check("short tap: no transcription", #tasks == n + 1 and d._state() == "idle")

-- 3. Right Option used in a shortcut (e.g. Option+E): recording is dropped.
n = #tasks
pressRightOption(); now = now + 1
taps.keyDown.fn()
check("other key cancels", d._state() == "stopping")
releaseRightOption()
tasks[#tasks].callback(0, "", "")
check("cancelled: no transcription", #tasks == n + 1 and d._state() == "idle")

-- 4. Busy: a press while processing is ignored.
pressRightOption(); now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
n = #tasks
pressRightOption()
check("press while processing is ignored", #tasks == n)
releaseRightOption()
tasks[#tasks].callback(2, "", "dictate: transcription timed out after 60s")
check("script failure shows an alert, pastes nothing",
  alerts[#alerts]:find("failed") and #pasted == 2 and d._state() == "idle")

-- 5. Empty output (no speech): nothing pasted, no alert.
local a, p = #alerts, #pasted
pressRightOption(); now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
tasks[#tasks].callback(0, "", "dictate: no speech found")
check("no speech: nothing pasted, no alert", #alerts == a and #pasted == p)

-- 6. Other modifiers don't trigger.
n = #tasks
taps.flagsChanged.fn(event(58, { alt = true })) -- left Option
check("left Option doesn't start recording", #tasks == n and d._state() == "idle")

-- 7. Watchdog re-enables a tap macOS switched off.
taps.flagsChanged.enabled = false
for _, t in ipairs(timers) do if not t.stopped then pcall(t.fn) end end
check("watchdog re-enables taps", taps.flagsChanged.enabled)

-- 8. The menu bar microphone.
local menu = menus[#menus]
local function capsule() return menu.icon.drawn[1] end
check("idle: outline microphone that follows light/dark mode",
  menu.template == true and capsule().action == "stroke" and menu.title == nil)
pressRightOption()
check("recording: solid red microphone", menu.template == false and capsule().action == "fill" and
  capsule().fillColor.red == 1 and capsule().fillColor.green < 0.5)
now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
check("working: amber microphone", capsule().fillColor.green == 0.75)
tasks[#tasks].callback(0, "", "")
check("back to the outline", menu.template == true)

-- 9. The overlay.
local ov = require("dictation_ui")
local function label(c) return c.el[#c.el].text end
local meter = "\rIn:0.00%% 00:00:01.02 [00:00:00.00] Out:16.4k [%s] Clip:0    "
check("meter: speech", ov.parseLevel(meter:format(" -====|====- ")) == 0.75)
check("meter: silence", ov.parseLevel(meter:format("      |      ")) == 0)
check("meter: clipping is full", ov.parseLevel(meter:format("!=====|=====!")) == 1)
check("meter: last reading in a chunk wins",
  ov.parseLevel(meter:format("======|======") .. meter:format("    ==|==    ")) == 2 / 6)
check("meter: no meter, no level", ov.parseLevel("Input File     : 'default' (coreaudio)") == nil)

local nc = #canvases
pressRightOption()
local c = canvases[#canvases]
check("recording shows the pill", #canvases == nc + 1 and c.shown and label(c) == "0:00")
check("pill can't take focus or catch clicks",
  c.activates == false and not c.hasMouse and c.lvl == 102)
check("pill sits at the bottom centre of the screen",
  c.frame.x == (1440 - c.frame.w) / 2 and c.frame.y + c.frame.h < 900)
tasks[#tasks].stream(nil, "", meter:format(" -====|====- "))
now = now + 65
lastTimer(0.1).fn()
local bar = c.el[#c.el - 1].frame
check("level raises the newest bar", bar.h > 4)
check("timer counts up", label(c) == "1:05")
releaseRightOption(); tasks[#tasks].callback(0, "", "")
check("working while it transcribes", label(c) == "Working")
tasks[#tasks].callback(0, "Hello.", "dictate: cleanup timed out; pasting raw transcript")
check("fallback flashes Raw text", label(c) == "Raw text" and not c.deleted)
lastTimer(0.8).fn()
check("then it fades out", c.deleted)

pressRightOption(); now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
tasks[#tasks].callback(0, "Hello.", "dictate: transcribe 0.5s, cleanup 0.4s")
check("success flashes Done", label(canvases[#canvases]) == "Done")
pressRightOption(); now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
tasks[#tasks].callback(2, "", "dictate: transcription timed out after 60s")
check("failure flashes Failed", label(canvases[#canvases]) == "Failed")
pressRightOption(); now = now + 0.1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
check("short tap hides the pill", canvases[#canvases].deleted)

configJSON.overlay_position = "mouse"
d.start()
pressRightOption()
check("mouse position puts the pill by the pointer", canvases[#canvases].frame.x == 616)
releaseRightOption(); tasks[#tasks].callback(0, "", "")

configJSON.overlay = false
d.start()
nc = #canvases
pressRightOption()
tasks[#tasks].stream(nil, "", meter:format(" -====|====- "))
check("overlay off: no pill", #canvases == nc and d._state() == "recording")
releaseRightOption()

-- 10. The settings menu writes config.json and keeps the rest of the file.
configJSON = { hotkey = { modifier = "rightalt" }, sounds = false, cleanup = "llama" }
d.config_path = os.tmpname()
local function writeFile(text) local f = io.open(d.config_path, "w"); f:write(text); f:close() end
local function readFile() local f = io.open(d.config_path); local t = f:read("a"); f:close(); return t end
local original = '{\n  "hotkey": { "modifier": "rightalt" },\n  "sounds": false,\n\n' ..
  '  "language": "en",\n  "cleanup": "llama",\n  "llama_url": "http://127.0.0.1:8179/v1"\n}\n'
writeFile(original)
d.start()
menu = menus[#menus]
local function item(items, title)
  for _, it in ipairs(items) do if it.title:find(title, 1, true) == 1 then return it end end
end
local items = menu.menu()
local cleanupMenu = item(items, "Cleanup").menu
check("menu ticks the current cleanup", item(cleanupMenu, "Local model").checked and
  not item(cleanupMenu, "Claude").checked)
check("Apple is greyed out until its helper is built", item(cleanupMenu, "Apple").disabled)
check("menu ticks the current hotkey", item(item(items, "Hotkey").menu, "Hold Right Option").checked)
check("sounds unticked when off", not item(items, "Sounds").checked)

item(cleanupMenu, "Claude").fn()
check("picking Claude writes only the cleanup line",
  readFile() == original:gsub('"cleanup": "llama"', '"cleanup": "anthropic"'))
item(item(items, "Hotkey").menu, "Hold Right Command").fn()
check("picking a hotkey rewrites the hotkey object",
  readFile():find('"hotkey": { "modifier": "rightcmd" },\n  "sounds"', 1, true) ~= nil)
item(items, "Sounds").fn()
check("toggling sounds writes true", readFile():find('"sounds": true,', 1, true) ~= nil)
item(items, "Show overlay").fn()
check("a key the file lacks is added at the top",
  readFile():find('^{\n  "overlay": false,\n  "hotkey"') ~= nil)

local before = readFile()
pressRightOption()
d.set("sounds", "false")
check("no changes while recording", readFile() == before and alerts[#alerts]:find("busy"))
releaseRightOption(); tasks[#tasks].callback(0, "", "")

writeFile("{}\n")
d.set("cleanup", '"none"')
check("adding to an empty file stays valid JSON", readFile() == '{\n  "cleanup": "none"}\n')
writeFile('{ "cleanup": "llama", }')
d.set("cleanup", '"none"')
check("a file it can't parse afterwards is left alone",
  readFile() == '{ "cleanup": "llama", }' and alerts[#alerts]:find("by hand"))
os.remove(d.config_path)

-- 11. Servers, pause and launch at login, from the menu.
configJSON = { hotkey = { modifier = "rightalt" }, sounds = false }
d.config_path = "/nonexistent/config.json"
d.start()
menu = menus[#menus]
items = menu.menu()
check("status says running", item(items, "Servers: running") and item(items, "Servers:").disabled)
check("stop is offered, start isn't", not item(items, "Stop servers").disabled and item(items, "Start servers").disabled)

n = #tasks
item(items, "Stop servers").fn()
local lc = tasks[#tasks]
check("stop runs launchctl in the background, never sudo", #tasks == n + 1 and lc.path == "/bin/sh" and
  not table.concat(lc.args, " "):find("sudo"))
check("stop unloads and disables both agents",
  lc.args[2]:find("bootout", 1, true) and lc.args[2]:find("disable", 1, true) and
  not lc.args[2]:find("enable ", 1, true) and
  table.concat(lc.args, " ", 3) == "launchctl com.dictation.llama-server com.dictation.whisper-server")
-- Run the real shell script against a stub launchctl that logs its
-- arguments, to see the exact calls.
local stubDir = os.tmpname()
os.remove(stubDir)
os.execute("mkdir -p " .. stubDir)
local log = stubDir .. "/calls"
local f = io.open(stubDir .. "/launchctl", "w")
f:write('#!/bin/sh\necho "$@" >> "' .. log .. '"\n'); f:close()
os.execute("chmod +x " .. stubDir .. "/launchctl")
local function shq(x) return "'" .. x:gsub("'", "'\\''") .. "'" end
local function runScript(t)
  local cmd = { "PATH=" .. stubDir .. ":$PATH", "sh", "-c", shq(t.args[2]) }
  for i = 3, #t.args do cmd[#cmd + 1] = shq(t.args[i]) end
  io.open(log, "w"):close()
  os.execute(table.concat(cmd, " "))
  local r = io.open(log):read("a")
  return r
end
local calls = runScript(lc)
local uid = io.popen("id -u"):read("l")
check("stop: bootout then disable, each agent", calls ==
  "bootout gui/" .. uid .. "/com.dictation.llama-server\ndisable gui/" .. uid .. "/com.dictation.llama-server\n" ..
  "bootout gui/" .. uid .. "/com.dictation.whisper-server\ndisable gui/" .. uid .. "/com.dictation.whisper-server\n")
launchd.running, launchd.disabled = {}, { ["com.dictation.whisper-server"] = true, ["com.dictation.llama-server"] = true }
local a0 = #alerts
lc.callback(0, "", "")
check("stop reports when done", alerts[#alerts] == "Dictation servers stopped" and #alerts == a0 + 1)
items = menu.menu()
check("status then says stopped", item(items, "Servers: stopped") and item(items, "Stop servers").disabled and
  not item(items, "Start servers").disabled)

n = #tasks
local nc2 = #canvases
pressRightOption()
check("press while stopped doesn't record", #tasks == n and d._state() == "idle")
check("and flashes Servers stopped", #canvases == nc2 + 1 and label(canvases[#canvases]) == "Servers stopped")
releaseRightOption()

item(items, "Start servers").fn()
lc = tasks[#tasks]
calls = runScript(lc)
check("start enables then bootstraps the agents stop disabled", calls ==
  "enable gui/" .. uid .. "/com.dictation.llama-server\n" ..
  "bootstrap gui/" .. uid .. " " .. os.getenv("HOME") .. "/Library/LaunchAgents/com.dictation.llama-server.plist\n" ..
  "enable gui/" .. uid .. "/com.dictation.whisper-server\n" ..
  "bootstrap gui/" .. uid .. " " .. os.getenv("HOME") .. "/Library/LaunchAgents/com.dictation.whisper-server.plist\n")
launchd.running, launchd.disabled = { ["com.dictation.whisper-server"] = 900, ["com.dictation.llama-server"] = 901 }, {}
lc.callback(0, "", "")
check("start reports when done", alerts[#alerts] == "Dictation servers started")
n = #tasks
pressRightOption()
check("press records again once started", #tasks == n + 1 and d._state() == "recording")
now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
tasks[#tasks].callback(0, "Hi.", "")

-- With nothing disabled (e.g. the servers crashed), start brings up the
-- default agents that aren't running; llama only if the cleanup uses it.
launchd.running = {}
configJSON.cleanup = "apple"
d.start()
menu = menus[#menus]
items = menu.menu()
check("cleanup off llama: only transcription counts", item(items, "Servers: stopped"))
item(items, "Start servers").fn()
check("start falls back to Whisper alone", table.concat(tasks[#tasks].args, " ", 3) ==
  "launchctl com.dictation.whisper-server")
launchd.running = { ["com.dictation.whisper-server"] = 902 }
tasks[#tasks].callback(0, "", "")
items = menu.menu()
check("Whisper alone counts as running with Apple cleanup", item(items, "Servers: running"))
configJSON.cleanup = nil
d.start(); menu = menus[#menus]; items = menu.menu()
check("llama down with llama cleanup shows which", item(items, "Servers: cleanup model stopped"))
launchd.running = { ["com.dictation.parakeet-server"] = 903, ["com.dictation.llama-server"] = 904 }
items = menu.menu()
check("Parakeet counts as the transcription server", item(items, "Servers: running"))

-- A server that dies after the press: the pill says so instead of Failed.
pressRightOption(); now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
a0 = #alerts
tasks[#tasks].callback(2, "", "dictate: transcription server not reachable at http://127.0.0.1:8178/inference")
check("unreachable server flashes Servers stopped, no Failed alert",
  label(canvases[#canvases]) == "Servers stopped" and #alerts == a0)

-- Pause.
items = menu.menu()
check("not paused by default", not item(items, "Pause dictation").checked)
item(items, "Pause dictation").fn()
check("pause fades the menu bar microphone", menu.icon.drawn[1].strokeColor.alpha == 0.35 and
  menu.template == true and menu.tooltip == "Dictation (paused)")
n = #tasks
pressRightOption()
check("paused: the hotkey does nothing", #tasks == n and d._state() == "idle")
releaseRightOption()
d.start(); menu = menus[#menus]
check("pause survives a reload", menu.tooltip == "Dictation (paused)")
item(menu.menu(), "Pause dictation").fn()
pressRightOption()
check("unpaused: the hotkey records", #tasks == n + 1 and d._state() == "recording")
now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
tasks[#tasks].callback(0, "Hi.", "")

-- Launch at login.
items = menu.menu()
check("launch at login unticked when off", not item(items, "Launch at login").checked)
item(items, "Launch at login").fn()
check("ticking it turns on hs.autoLaunch", autoLaunch == true and item(menu.menu(), "Launch at login").checked)

-- 12. The text before the cursor, read through Accessibility.
local tmpDir = os.tmpname(); os.remove(tmpDir); os.execute("mkdir -p " .. tmpDir)
hs.fs.temporaryDirectory = function() return tmpDir .. "/" end
local ctxPath = tmpDir .. "/dictation-123456-context.txt"
local field = { AXRole = "AXTextArea", AXSelectedTextRange = { location = 12, length = 0 },
                AXValue = "Hello world, and the rest" }
local axCalls, stringForRange, longestRead = 0, true, 0
hs.axuielement = { systemWideElement = function()
  return {
    setTimeout = function() end,
    attributeValue = function(_, name)
      axCalls = axCalls + 1
      if name ~= "AXFocusedUIElement" then return nil end
      return {
        attributeValue = function(_, k) return field[k] end,
        parameterizedAttributeValue = function(_, k, r)
          if k ~= "AXStringForRange" then return nil end
          longestRead = math.max(longestRead, r.length)
          if not stringForRange then return nil end
          return field.AXValue:sub(r.location + 1, r.location + r.length) -- ASCII only
        end,
      }
    end,
  }
end }
local function readCtx() local f = io.open(ctxPath); if not f then return nil end
  local t = f:read("a"); f:close(); return t end
local function dictateWith(out) -- returns the dictate.sh task and what was in the context file
  pressRightOption(); now = now + 1; releaseRightOption(); tasks[#tasks].callback(0, "", "")
  local t, saved = tasks[#tasks], readCtx()
  t.callback(0, out, "")
  return t, saved
end
configJSON = { hotkey = { modifier = "rightalt" }, sounds = false, cleanup = "llama" }
d.start()
local t, saved = dictateWith("and more.")
check("context: file passed to dictate.sh", t.args[3] == ctxPath and saved == "Hello world,")
check("context: a space goes before words pasted after a comma",
  pasted[#pasted]["public.utf8-plain-text"] == " and more.")
check("context: file deleted afterwards", readCtx() == nil)
check("context: never touches the clipboard before pasting",
  pasted[#pasted]["public.utf8-plain-text"] == " and more." and keystrokes[#keystrokes] == "cmd+v")

field.AXSelectedTextRange = { location = 13, length = 0 } -- after "Hello world, "
t = dictateWith("and more.")
check("context: no extra space after a space", pasted[#pasted]["public.utf8-plain-text"] == "and more.")
t = dictateWith(", then this.")
check("context: no space before leading punctuation", pasted[#pasted]["public.utf8-plain-text"] == ", then this.")

stringForRange = false
field.AXValue = "Pt 😀 has ARDS"; field.AXSelectedTextRange = { location = 6, length = 0 } -- 😀 is 2 UTF-16 units
t, saved = dictateWith("x")
check("context: falls back to AXValue, counting UTF-16 units", saved == "Pt 😀 ")
stringForRange = true

field.AXValue = string.rep("word ", 300); field.AXSelectedTextRange = { location = 1500, length = 0 }
t, saved = dictateWith("x")
check("context: at most 1,000 characters, starting at a whole word",
  #saved <= 1000 and saved:sub(1, 5) == "word " and saved:sub(-5) == "word ")

field.AXSelectedTextRange = { location = 0, length = 0 }
t = dictateWith("Start.")
check("context: nothing before the cursor means no file", t.args[3] == nil)
check("spacing: none at the start of a field", pasted[#pasted]["public.utf8-plain-text"] == "Start.")

field.AXSelectedTextRange = { location = 12, length = 0 }; field.AXValue = "Hello world, and the rest"
field.AXSubrole = "AXSecureTextField"
t = dictateWith("x")
check("context: password fields are never read", t.args[3] == nil)
field.AXSubrole = nil

configJSON.cleanup = "anthropic"; d.start(); longestRead = 0
t = dictateWith("and more.")
check("context: never passed on when Claude does the cleanup", t.args[3] == nil)
check("context: with Claude, only the last characters are read, for spacing",
  longestRead <= 2 and pasted[#pasted]["public.utf8-plain-text"] == " and more.")
configJSON.cleanup = "llama"; configJSON.cursor_context = false; d.start(); longestRead = 0
t = dictateWith("and more.")
check("context: off in config means none passed on, but spacing still works",
  t.args[3] == nil and longestRead <= 2 and pasted[#pasted]["public.utf8-plain-text"] == " and more.")
configJSON.cursor_context = nil; d.start()

local realAX = hs.axuielement
hs.axuielement = { systemWideElement = function() error("AX unavailable") end }
t = dictateWith("x")
check("context: an Accessibility error just skips it", t.args[3] == nil and d._state() == "idle")
hs.axuielement = realAX

-- 13. Spacing rules, and the last-paste memory for apps Accessibility can't read.
local sp = d.needsSpaceAfter
check("spacing: after a word or full stop", sp("the patient") and sp("ARDS."))
check("spacing: not after a space, newline or nothing", not sp("the ") and not sp("line\n") and not sp(""))
check("spacing: not after an opening bracket or quote", not sp("(") and not sp("say “") and not sp('say "'))
check("spacing: after a closing quote", sp('said "yes"') and sp("said “yes”"))
check("spacing: after accented letters", sp("café"))
check("spacing: not after a hyphen joined to a word, but after a lone dash", not sp("well-") and sp("this -"))

hs.axuielement = { systemWideElement = function() error("AX unavailable") end } -- e.g. Slack
local focus = { app = "com.tinyspeck.slackmacgap", win = 7 }
hs.application = { frontmostApplication = function() return { bundleID = function() return focus.app end } end }
hs.window = { focusedWindow = function() return { id = function() return focus.win end } end }
local function keyEvent(code, flags)
  return { getKeyCode = function() return code end, getFlags = function() return flags or {} end }
end
local function lastPasteText() return pasted[#pasted]["public.utf8-plain-text"] end
d.start()
dictateWith("First part")
check("memory: first dictation gets no space", lastPasteText() == "First part")
dictateWith("second part.")
check("memory: same app and window soon after gets a space", lastPasteText() == " second part.")
taps.keyDown.fn(keyEvent(9, { cmd = true })) -- our own ⌘V arriving late
dictateWith("third.")
check("memory: our own ⌘V doesn't count as typing", lastPasteText() == " third.")
taps.keyDown.fn(keyEvent(49)) -- you typed a space
dictateWith("fourth.")
check("memory: no space after you typed one", lastPasteText() == "fourth.")
taps.keyDown.fn(keyEvent(0)) -- you typed "a"
dictateWith("fifth.")
check("memory: a space after you typed a letter", lastPasteText() == " fifth.")
taps.keyDown.fn(keyEvent(36)) -- Return (sent the message, or a new line)
dictateWith("sixth.")
check("memory: no space after Return", lastPasteText() == "sixth.")
taps.keyDown.fn(keyEvent(123)) -- left arrow: the cursor moved
dictateWith("seventh.")
check("memory: forgotten once the cursor moves", lastPasteText() == "seventh.")
focus.win = 8
dictateWith("eighth.")
check("memory: another window gets no space", lastPasteText() == "eighth.")
now = now + 601
dictateWith("ninth.")
check("memory: forgotten after 10 minutes", lastPasteText() == "ninth.")
dictateWith("Line\n")
dictateWith("tenth.")
check("memory: no space after a paste that ended in a newline", lastPasteText() == "tenth.")
hs.axuielement, hs.application, hs.window = realAX, nil, nil

menu = menus[#menus]
check("menu: text before cursor ticked by default", item(menu.menu(), "Use text before cursor").checked)
configJSON.cleanup = "anthropic"; d.start(); menu = menus[#menus]
local ctxItem = item(menu.menu(), "Use text before cursor")
check("menu: greyed out and unticked with Claude", ctxItem.disabled and not ctxItem.checked and
  ctxItem.title:find("off with Claude", 1, true))
configJSON.cleanup = "llama"; d.start()
os.execute("rm -rf " .. tmpDir)

os.execute("rm -rf " .. stubDir)

print(pass .. " passed, " .. fail .. " failed")
os.exit(fail == 0 and 0 or 1)
