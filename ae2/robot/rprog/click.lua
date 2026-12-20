-- click.lua : Клик (ПКМ). Держит выбранный предмет, пополняет стак, жмёт ПКМ.
-- args: dir = forward|up|down, mode = use|place, interval|delay = секунды
-- interval 0 или < 0.05 = флуд: всё равно уступаем цикл (sleep 0), без таймаута OC.
local robot = require("robot")
local component = require("component")

local P = { id = "click", title = "Клик (ПКМ)", done = false }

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
  if v == nil then v = 0.6 end
  if v < 0 then v = 0 end
  return v
end

function P.sleepDelay(api, delay)
  delay = P.normDelay(delay, 0)
  if delay < 0.05 then
    api.sleep(0) -- уступка даже на флуде
  else
    api.sleep(delay)
  end
end

local function inv()
  return component.inventory_controller
end

local function slotInfo(n)
  local ic = inv()
  if ic then
    local ok, st = pcall(ic.getStackInInternalSlot, n)
    if ok then return st end
  end
  local ok, sz = pcall(robot.count, n)
  if ok and sz and sz > 0 then return { size = sz } end
  return nil
end

local function sameItem(a, b)
  if not a or not b then return false end
  if a.name and b.name then return a.name == b.name and (a.damage or 0) == (b.damage or 0) end
  return true
end

local function refill(api)
  local sel = robot.selectedSlot()
  local cur = slotInfo(sel)
  if cur and (cur.size or 0) > 0 then P.hold = P.hold or cur; return true end
  local want = P.hold
  for i = 1, robot.inventorySize() do
    if i ~= sel then
      local st = slotInfo(i)
      if st and (st.size or 0) > 0 and (not want or sameItem(want, st) or not want.name) then
        robot.select(i)
        local n = robot.count(i)
        if n and n > 0 then
          robot.transferTo(sel, n)
          robot.select(sel)
          P.hold = slotInfo(sel) or want
          return true
        end
        robot.select(sel)
      end
    end
  end
  return (robot.count(sel) or 0) > 0
end

local function click(dir, mode)
  dir = dir or "forward"
  mode = mode or "use"
  if mode == "place" then
    if dir == "up" then return robot.placeUp() end
    if dir == "down" then return robot.placeDown() end
    return robot.place()
  end
  if dir == "up" then return robot.useUp() end
  if dir == "down" then return robot.useDown() end
  return robot.use()
end

function P.start(api, args)
  P.done = false
  P.hold = slotInfo(robot.selectedSlot())
  P.dir = (args and args.dir) or "forward"
  P.mode = (args and args.mode) or "use"
  if P.mode == "hold" or P.mode == "single" then P.mode = "use" end
  local raw = args and (args.interval or args.delay)
  if raw == nil then raw = readCfgDelay() end
  P.interval = P.normDelay(raw, 0.6)
  api.setState("клик " .. P.dir .. " " .. tostring(P.interval) .. "с")
end

function P.tick(api, args)
  if api.shouldStop() then P.done = true; return end
  if not refill(api) then api.setState("нет предмета"); api.sleep(1); return end
  click(P.dir, P.mode)
  api.setState("клик " .. P.dir)
  P.sleepDelay(api, P.interval)
end

function P.stop(api)
  P.done = true
end

return P
