-- hit.lua : Удар (ЛКМ). Одиночный (или с интервалом) и зажимной цикл swing.
-- args: dir = forward|up|down, mode = single|hold, interval = секунды для одиночного
local robot = require("robot")

local P = { id = "hit", title = "Удар (ЛКМ)", done = false }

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
  P.interval = tonumber(args and args.interval) or 0.8
  api.setState((P.mode == "hold" and "зажим " or "удар ") .. P.dir)
end

function P.tick(api, args)
  if api.shouldStop() then P.done = true; return end
  swing(P.dir)
  if P.mode == "hold" then
    api.setState("зажим " .. P.dir)
    api.sleep(0.05)          -- крошечная уступка, чтобы ловить Стоп и сеть
  else
    api.setState("удар " .. P.dir)
    api.sleep(P.interval)
  end
end

function P.stop(api)
  P.done = true
end

return P
