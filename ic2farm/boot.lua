-- boot.lua : ic2farm — загрузчик (ПК и роботы). Запускается при включении (строка в /home/.shrc).
-- По сети НЕ обновляется (его ставит только установщик) — поэтому всегда может откатить неудачное обновление.
-- После обновления (upd.flag «trial»): если новая версия 3 раза не дошла до «работаю» или упала при запуске —
-- возвращает прежние файлы из /home/farm/old/ и перезагружает компьютер.
local component = require("component")
local computer = require("computer")
local fs = require("filesystem")
local HOME = "/home/farm"
local args = { ... }

local function readAll(p) local f = io.open(p, "rb"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end
local function writeAll(p, d)
  local dir = p:match("^(.*)/[^/]+$")
  if dir and not fs.exists(dir) then fs.makeDirectory(dir) end
  local f = io.open(p, "wb"); if not f then return false end; f:write(d); f:close(); return true
end
local function rollback(why)
  local list = readAll(HOME .. "/old/list.txt")
  if not list then fs.remove(HOME .. "/upd.flag"); return false end
  for p in list:gmatch("[^\n]+") do
    local d = readAll(HOME .. "/old/" .. p)
    if d then writeAll(HOME .. "/" .. p, d) end
  end
  local m = readAll(HOME .. "/old/manifest.txt")
  if m then writeAll(HOME .. "/manifest.txt", m) end
  fs.remove(HOME .. "/upd.flag")
  writeAll(HOME .. "/upd.result", "rollback " .. tostring(why))
  return true
end

local flagTxt = readAll(HOME .. "/upd.flag")
local trial = false
if flagTxt then
  local st, tries, v, prev = flagTxt:match("^(%a+)%s+(%d+)%s+(%S+)%s+(%S+)")
  if st == "trial" then
    tries = tonumber(tries) + 1
    if tries > 3 then
      print("ic2farm: новая версия " .. v .. " не запустилась 3 раза — возвращаю " .. prev)
      if rollback("версия " .. v .. " не запустилась 3 раза") then computer.shutdown(true) end
    else
      writeAll(HOME .. "/upd.flag", string.format("trial %d %s %s", tries, v, prev))
      trial = true
    end
  end
end

local isRobot = component.isAvailable("robot")
local main = isRobot and (HOME .. "/farm_robot.lua") or (HOME .. "/farm_pc.lua")
local fn, err = loadfile(main)
local ok = fn ~= nil
if fn then ok, err = pcall(fn, table.unpack(#args > 0 and args or { "auto" })) end
if not ok then
  err = tostring(err)
  if err:find("interrupted") then return end
  print("ic2farm: ошибка запуска: " .. err)
  if trial then
    print("Это новая версия — возвращаю прежнюю и перезагружаюсь.")
    if rollback("ошибка запуска: " .. err:sub(1, 120)) then os.sleep(2); computer.shutdown(true) end
  end
end
