-- crop_probe.lua : ТЕСТ T0 для IC2-кропов. Ничего не ломает и не двигает.
-- Запуск на роботе (с геолайзером) или на ПК (геолайзер/адаптер рядом):
--   crop_probe            -- смотрит вниз, потом вперёд
--   crop_probe up|down|front|back|left|right
--   crop_probe seeds      -- ещё и разбирает предметы в инвентаре робота (мешки семян)
local component = require("component")
local sides = require("sides")
local args = {...}

local function has(name) return component.isAvailable(name) end
local function sortedKeys(t)
  local ks = {}
  for k in pairs(t) do ks[#ks + 1] = tostring(k) end
  table.sort(ks)
  return ks
end
local function dump(t, indent, depth)
  indent = indent or "  "; depth = depth or 0
  if type(t) ~= "table" then print(indent .. tostring(t)); return end
  for _, k in ipairs(sortedKeys(t)) do
    local v = t[k]; if v == nil then v = t[tonumber(k)] end
    if type(v) == "table" and depth < 2 then
      print(indent .. k .. " = {")
      dump(v, indent .. "  ", depth + 1)
      print(indent .. "}")
    else
      local s = tostring(v)
      if #s > 60 then s = s:sub(1, 57) .. "..." end
      print(indent .. k .. " = " .. s)
    end
  end
end

print("== компоненты ==")
for _, n in ipairs({"geolyzer", "inventory_controller", "robot", "crop", "redstone", "internet"}) do
  print(string.format("%-22s %s", n, has(n) and "ЕСТЬ" or "нет"))
end
-- любые компоненты с именем 'crop' (драйвер DriverCrop есть только в форках OC)
local found = false
for addr, name in component.list() do
  if name:lower():find("crop") then print("компонент: " .. name .. " " .. addr); found = true end
end
if not found then print("компонента 'crop' нет (нормально для обычного OC)") end

if not has("geolyzer") then
  print("!! геолайзера нет -> роботу нечем читать растения. Поставь геолайзер (апгрейд робота или блок рядом).")
else
  local geo = component.geolyzer
  local list = {}
  local a = args[1]
  if a and sides[a] ~= nil and a ~= "seeds" then list = {a} else list = {"down", "front"} end
  for _, sname in ipairs(list) do
    print("== geolyzer.analyze(" .. sname .. ") ==")
    local ok, res, err = pcall(geo.analyze, sides[sname])
    if not ok then print("ошибка: " .. tostring(res))
    elseif not res then print("нет данных: " .. tostring(err))
    else
      dump(res)
      local cropKeys = 0
      for k in pairs(res) do if tostring(k):find("^crop:") then cropKeys = cropKeys + 1 end end
      if res.name == "IC2:blockCrop" then
        if cropKeys > 0 then
          print(">>> ОК: геолайзер отдаёт crop:* (" .. cropKeys .. " ключей). Автоселекция возможна.")
        else
          print(">>> ПЛОХО: блок IC2:blockCrop есть, но crop:* НЕТ. Стандартный OC: статы читать нечем.")
        end
      end
    end
  end
end

if args[1] == "seeds" or args[2] == "seeds" then
  if not has("robot") then print("seeds: только на роботе")
  elseif not has("inventory_controller") then print("seeds: нет inventory_controller")
  else
    local ic = component.inventory_controller
    local robot = require("robot")
    print("== инвентарь робота ==")
    for i = 1, robot.inventorySize() do
      local st = ic.getStackInInternalSlot(i)
      if st then
        print(string.format("[%d] %s x%d label=%s hasTag=%s tag=%s", i, tostring(st.name), st.size or 0,
          tostring(st.label), tostring(st.hasTag), tostring(st.tag ~= nil)))
        if st.crop then print("     crop = " .. tostring(st.crop.name) .. " Gr" .. tostring(st.crop.growth) ..
          " Ga" .. tostring(st.crop.gain) .. " Re" .. tostring(st.crop.resistance)) end
      end
    end
  end
end
