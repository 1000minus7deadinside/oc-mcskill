-- hit.lua : Удар (ЛКМ). Одиночный (или с интервалом) и зажимной цикл swing.
-- args: dir = forward|up|down, mode = single|hold, interval|delay = секунды
-- interval 0 или < 0.05 = максимально быстро, но с уступкой цикла.
local robot = require("robot")

local P = { id = "hit", title = "Удар (ЛКМ)", done = false }

local function readCfgDelay()
  for _, p in ipairs({ "/home/ae_robot/interval.txt", "/home/rprog/interval.txt" }) do
    local f = io.open(p, "r")
    if f then
      local s = f:read("*l"); f:close()
      local n = tonumber(s)
      if n then return n end
    end
  end
  return nil
end

function P.normDelay(v, default)
  v = tonumber(v)
  if v == nil then v = default end
  if v == nil then v = 0.8 end
  if v < 0 then v = 0 end
  return v
end

function P.sleepDelay(api, delay)
  delay = P.normDelay(delay, 0)
  if delay < 0.05 then
    api.sleep(0)
  else
    api.sleep(delay)
  end
end

local function swing(dir)
  dir = dir or "forward"
  if dir == "up" then return robot.swingUp() end
  if dir == "down" then return robot.swingDown() end
  return robot.swing()
end

function P.start(api, args)
  P.done = false
  P.dir = (args and args.dir) or "forward"
  P.mode = (args and args.mode) or "single"
  local raw = args and (args.interval or args.delay)
  if raw == nil then raw = readCfgDelay() end
  P.interval = P.normDelay(raw, (P.mode == "hold") and 0.05 or 0.8)
  api.setState((P.mode == "hold" and "зажим " or "удар ") .. P.dir .. " " .. tostring(P.interval) .. "с")
end

function P.tick(api, args)
  if api.shouldStop() then P.done = true; return end
  swing(P.dir)
  if P.mode == "hold" then
    api.setState("зажим " .. P.dir)
    P.sleepDelay(api, P.interval)
  else
    api.setState("удар " .. P.dir)
    P.sleepDelay(api, P.interval)
  end
end

function P.stop(api)
  P.done = true
end

return P
