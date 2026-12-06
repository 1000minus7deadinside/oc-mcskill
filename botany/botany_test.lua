-- botany_test.lua : проверки в игре ПЕРЕД запуском breeder/multiplier.
--   botany_test info          компоненты, слоты, энергия, инструмент
--   botany_test slot N        полный дамп предмета в слоте N (в файл /home/botany/slotN.txt) + как его понял робот
--   botany_test look          что робот видит перед собой (robot.detect)
--   botany_test plant N       посадить предмет из слота N перед собой
--   botany_test shear         ножницы по цветку перед собой (должен выпасть черенок)
--   botany_test break         сломать цветок перед собой
--   botany_test pigment N     скрафтить пигмент из цветка в слоте N и показать цвет
--   botany_test bone          1 костная мука (слот 4) на цветок перед собой
package.path = "/home/botany/?.lua;" .. package.path
local component = require("component")
local serialization = require("serialization")
local L = require("bot_lib")
local D = require("botany_data")
L.init({ name = "test", chests = {}, charger = { x = 0 }, energyLow = 0, energyFull = 1 })
local a = { ... }

local function dump(t, ind, out)
  ind = ind or ""; out = out or {}
  for k, v in pairs(t) do
    if type(v) == "table" then out[#out + 1] = ind .. tostring(k) .. " = {"; dump(v, ind .. "  ", out); out[#out + 1] = ind .. "}"
    else out[#out + 1] = ind .. tostring(k) .. " = " .. tostring(v) end
  end
  return out
end

if a[1] == "info" or not a[1] then
  for addr, name in component.list() do print(name, addr:sub(1, 8)) end
  print("Слотов инвентаря: " .. L.invSize)
  print("Инструмент (прочность): " .. tostring(L.r.durability()))
  print(string.format("Энергия: %.0f%%", L.energyFrac() * 100))
  print("Crafting: " .. tostring(L.crafting ~= nil) .. ", Inventory controller: " .. tostring(L.inv ~= nil))
elseif a[1] == "slot" then
  local n = tonumber(a[2]) or 1
  local st = L.stackInfo(n)
  if not st then print("Слот пуст"); return end
  local lines = dump(st)
  for _, l in ipairs(lines) do print(l) end
  local f = io.open("/home/botany/slot" .. n .. ".txt", "w"); f:write(table.concat(lines, "\n")); f:close()
  local info = L.identify(st, D)
  print("---- робот понял так:")
  print("kind=" .. tostring(info.kind) .. " sp=" .. tostring(info.sp) .. " germ=" .. tostring(info.germ) .. " col=" .. L.colorName(D, info.col))
  if info.kind == "other" then print("!!! Цветок не распознан. Пришли содержимое slot" .. n .. ".txt, надо поправить L.identify") end
elseif a[1] == "look" then
  print(L.r.detect(require("sides").front))
  print("=> " .. L.look())
elseif a[1] == "plant" then
  print("place: " .. tostring(L.plantFrom(tonumber(a[2]) or 12)))
elseif a[1] == "shear" then
  local new = L.shear()
  print("новых предметов: " .. #new)
  for _, s in ipairs(new) do local i = L.identifySlot(s, D); print(s, i and i.kind, i and i.sp, i and i.germ, i and i.label) end
elseif a[1] == "break" then
  local new = L.breakFront()
  print("новых предметов: " .. #new)
  for _, s in ipairs(new) do local i = L.identifySlot(s, D); print(s, i and i.kind, i and i.sp, i and i.germ, i and i.label) end
elseif a[1] == "pigment" then
  local c, s = L.pigmentColor(tonumber(a[2]) or 12, D)
  print("цвет: " .. tostring(c) .. " = " .. L.colorName(D, c) .. " (пигмент в слоте " .. tostring(s) .. ")")
elseif a[1] == "bone" then
  print("bonemeal: " .. tostring(L.bonemeal(1)))
end
