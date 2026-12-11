-- farm_shell.lua : ic2farm — робот в консоли (#) после ЖЁСТКОЙ ОСТАНОВКИ или Ctrl+Alt+C.
-- Программа робота выключена, но маленький слушатель сети остаётся: ПК видит «ОСТАНОВЛЕН ВРУЧНУЮ»
-- (а не «НЕТ СВЯЗИ»), и с ПК можно нажать «ВКЛЮЧИТЬ ПРОГРАММУ» — робот перезагрузится и запустит ic2farm.
-- На самом роботе то же самое — команда farm.
local component = require("component")
local computer = require("computer")
local event = require("event")
local serialization = require("serialization")

return function(o)
  -- o = { dir, name, kind, mode, mv, note, range }
  local S = package.loaded.farm_shell_state or {}
  package.loaded.farm_shell_state = S
  if S.stop then pcall(S.stop) end
  if not component.isAvailable("modem") then return false end
  local fn = loadfile(o.dir .. "/farm_net.lua")
  if not fn then return false end
  local N = fn()
  local modem = component.modem
  pcall(modem.setWakeMessage, N.WAKE or "ic2farm-wake", true)
  local net = N.new(modem, o.range)
  local recent = {}
  local function status(to)
    net:send(to, "st", { n = o.name, k = o.kind, md = o.mode, s = "manual", mv = o.mv, v = N.VERSION, note = o.note,
      en = math.floor(computer.energy() / math.max(1, computer.maxEnergy()) * 100 + 0.5), sh = true })
  end
  local function setManualOff()
    local p = o.dir .. "/robot.cfg"
    local f = io.open(p, "r")
    if not f then return end
    local s = f:read("*a"); f:close()
    local ok, t = pcall(serialization.unserialize, s)
    if not ok or type(t) ~= "table" then return end
    t.manual = nil
    local w = io.open(p, "w")
    if w then w:write(serialization.serialize(t)); w:close() end
  end
  S.fn = function(...)
    pcall(function(...)
      local from, typ, b = net:accept(table.pack(...))
      if not from then return end
      if typ == "hi" then status(from); return end
      if typ ~= "cmd" or type(b) ~= "table" then return end
      local id = N.str(b.id, 40)
      if not id then return end
      if recent[id] then net:send(from, "res", recent[id]); return end
      local op = N.str(b.op, 20)
      local res
      if op == "unmanual" then
        res = { id = id, ok = true, msg = "Робот перезагружается и включает программу (около 10 с)." }
        recent[id] = res
        net:send(from, "res", res)
        setManualOff()
        S.rebooting = true
        computer.shutdown(true)
        return
      elseif op == "factory" then
        if o.pc and o.pc ~= from then res = { id = id, ok = false, msg = "Сброс принимается только от своего ПК." }
        else
          res = { id = id, ok = true, msg = "Робот очищается и перезагрузится как новый (чистый OpenOS)." }
          recent[id] = res
          net:send(from, "res", res)
          local fs = require("filesystem")
          local function rmAll(p)
            if fs.isDirectory(p) then
              local t = {}
              for n in fs.list(p) do t[#t + 1] = (n:gsub("/$", "")) end
              for _, n in ipairs(t) do rmAll(p .. "/" .. n) end
            end
            pcall(fs.remove, p)
          end
          pcall(modem.setWakeMessage, "")
          local names = {}
          for n in fs.list("/home") do names[#names + 1] = (n:gsub("/$", "")) end
          for _, n in ipairs(names) do rmAll("/home/" .. n) end
          for _, p in ipairs({ "/home/.shrc", "/home/farm" }) do if fs.exists(p) then rmAll(p) end end
          S.stop()
          computer.shutdown(true)
          return
        end
      elseif op == "status" then res = { id = id, ok = true, msg = "ok" }
      else
        res = { id = id, ok = false, msg = "Робот в консоли (ЖЁСТКАЯ ОСТАНОВКА). Сначала нажмите «ВКЛЮЧИТЬ ПРОГРАММУ»." }
      end
      recent[id] = res
      net:send(from, "res", res)
      status(from)
    end, ...)
  end
  event.listen("modem_message", S.fn)
  S.stop = function()
    pcall(event.ignore, "modem_message", S.fn)
    S.fn, S.stop = nil, nil
  end
  pcall(status, nil)
  return true
end
