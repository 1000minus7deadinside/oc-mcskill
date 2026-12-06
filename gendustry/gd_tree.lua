-- gd_tree.lua : прочитать РЕАЛЬНОЕ дерево мутаций сервера и сохранить в /home/gd/tree.dat
-- Нужен Адаптер, стоящий вплотную к любой пасеке/Промышленной пасеке (компонент bee_housing, OC 1.7)
-- или OpenPeripheral (компонент с методом getBeeParents). Если tree.dat есть - gendustry.lua берёт мутации из него.
package.path = "/home/gd/?.lua;" .. package.path
local component = require("component")
package.loaded.gd_lib = nil
local L = require("gd_lib")

local dev
for addr, t in component.list() do
  local p = component.proxy(addr)
  if p and p.getBeeParents and p.listAllSpecies then dev = p; print("Использую " .. t .. " " .. addr:sub(1, 8)); break end
end
if not dev then
  print("Не найден компонент с getBeeParents/listAllSpecies.")
  print("Поставь Адаптер вплотную к пасеке и подключи кабелем к компьютеру. Без него программа использует gd_data.lua.")
  return
end

local ok, all = pcall(dev.listAllSpecies)
if not ok or type(all) ~= "table" then print("listAllSpecies ошибка: " .. tostring(all)); return end
local byName, list = {}, {}
for _, s in pairs(all) do
  if type(s) == "table" and s.uid then byName[s.name or s.uid] = s.uid; list[#list + 1] = s end
end
print("Видов на сервере: " .. #list)
local function uidOf(a)
  if type(a) == "table" then return a.uid or byName[a.name or ""] end
  if type(a) == "string" then return byName[a] or a end
  return nil
end
local muts, n = {}, 0
for i, s in ipairs(list) do
  local okp, parents = pcall(dev.getBeeParents, s.uid)
  if okp and type(parents) == "table" then
    for _, m in pairs(parents) do
      if type(m) == "table" then
        local a, b = uidOf(m.allele1), uidOf(m.allele2)
        if a and b and a ~= s.uid and b ~= s.uid then
          muts[#muts + 1] = { a = a, b = b, c = s.uid, p = tonumber(m.chance) or 0 }
          n = n + 1
        end
      end
    end
  end
  if i % 8 == 0 then os.sleep(0) end
end
L.dir = "/home/gd"
L.save("tree.dat", { mutations = muts, species = list })
print("Мутаций: " .. n .. ". Сохранено в /home/gd/tree.dat")
print("Сравни с таблицей: в gd_data.lua их " .. (function() local D = dofile("/home/gd/gd_data.lua"); return #D.mutations end)())
