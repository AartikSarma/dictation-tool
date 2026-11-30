-- Tests dictation.lua's logic with a fake `hs` table (no macOS needed).
-- Run from the repo root: lua tests/test_dictation.lua
package.path = "./?.lua;" .. package.path

local now = 100
local tasks, taps, timers, pasted, keystrokes, alerts = {}, {}, {}, {}, {}, {}
local clipboard = { ["public.utf8-plain-text"] = "old clipboard" }
local configJSON = { hotkey = { modifier = "rightalt" }, sounds = false }

local function newTask(path, callback, args)
  local t = { path = path, callback = callback, args = args, interrupted = false }
  function t:start() self.started = true; return true end
  function t:interrupt() self.interrupted = true end
  table.insert(tasks, t)
  return t
end

local function newTimer(fn) local t = { fn = fn }; function t:stop() t.stopped = true end; table.insert(timers, t); return t end

hs = {
  json = { read = function() return configJSON end },
  task = { new = newTask },
  timer = {
    secondsSinceEpoch = function() return now end,
    absoluteTime = function() return 123456 end,
    doAfter = function(_, fn) return newTimer(fn) end,
    doEvery = function(_, fn) return newTimer(fn) end,
  },
  fs = { temporaryDirectory = function() return "/private/tmp/user/" end },
  menubar = { new = function()
    return { setTitle = function(self, t) self.title = t end, setMenu = function() end, delete = function() end }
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
  "-q -c 1 -r 16000 -b 16 /private/tmp/user/dictation-123456.wav")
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
timers[#timers].fn() -- restore timer fires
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

print(pass .. " passed, " .. fail .. " failed")
os.exit(fail == 0 and 0 or 1)
