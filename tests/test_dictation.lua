-- Tests dictation.lua's logic with a fake `hs` table (no macOS needed).
-- Run from the repo root: lua tests/test_dictation.lua
package.path = "./?.lua;" .. package.path

local now = 100
local tasks, taps, timers, pasted, keystrokes, alerts, menus = {}, {}, {}, {}, {}, {}, {}
local clipboard = { ["public.utf8-plain-text"] = "old clipboard" }
local configJSON = { hotkey = { modifier = "rightalt" }, sounds = false }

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
  fs = { temporaryDirectory = function() return "/private/tmp/user/" end, attributes = function() return nil end },
  menubar = { new = function()
    local m = {
      setTitle = function(self, t) self.title = t end,
      setIcon = function(self, img, template) self.icon, self.template = img, template end,
      setTooltip = function() end, delete = function() end,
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
  execute = function() end,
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
check("rec gets 16 kHz mono 16-bit args",
  rec.path == "/opt/homebrew/bin/rec" and table.concat(rec.args, " ") ==
  "-S -c 1 -r 16000 -b 16 /private/tmp/user/dictation-123456.wav")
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
tasks[#tasks].callback(2, "", "dictate: transcription server not reachable")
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
tasks[#tasks].callback(2, "", "dictate: transcription server not reachable")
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

print(pass .. " passed, " .. fail .. " failed")
os.exit(fail == 0 and 0 or 1)
