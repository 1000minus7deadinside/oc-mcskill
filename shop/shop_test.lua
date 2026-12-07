-- shop_test.lua : проверка железа для ПК-шопа. Ничего не переносит, только читает.
-- Пишет полный список компонентов и методов в /home/shop/shop_methods.txt (пришлите этот файл, если что-то не так).
local component = require("component")
local computer = require("computer")
local fs = require("filesystem")
local OUT = "/home/shop/shop_methods.txt"
if not fs.exists("/home/shop") then fs.makeDirectory("/home/shop") end
local f = io.open(OUT, "w")
local function both(s) print(s); if f then f:write(s, "\n") end end
local function fileOnly(s) if f then f:write(s, "\n") end end
local function yield() os.sleep(0) end
both("=== ПК-шоп: проверка железа ===")
both(string.format("Память: свободно %d из %d КБ", math.floor(computer.freeMemory() / 1024), math.floor(computer.totalMemory() / 1024)))
local kinds = {}
for addr, kind in component.list() do kinds[kind] = (kinds[kind] or 0) + 1 end
local function has(k) return (kinds[k] or 0) > 0 end
local need = {
  { "gpu", "видеокарта (лучше 2-3 уровня)" }, { "screen", "экран (2-3 уровня, сенсорный)" },
  { "pim", "PIM через адаптер+МФУ (только для кассы)" }, { "me_interface", "МЭ-интерфейс через адаптер (для кассы и списка МЭ)" },
  { "modem", "сетевая карта (если ПК больше одного)" }, { "filesystem", "диск" },
}
for _, n in ipairs(need) do both(string.format("  [%s] %-13s x%d  %s", has(n[1]) and "OK" or "--", n[1], kinds[n[1]] or 0, n[2])) end
if has("gpu") then
  local g = component.gpu
  local w, h = g.maxResolution()
  both(string.format("Видеокарта: максимум %dx%d %s", w, h, (w >= 80 and h >= 25) and "OK" or "МАЛО: нужна видеокарта 2 уровня или лучше"))
end
if has("pim") then
  local p = component.pim
  local ok, n = pcall(p.getInventoryName)
  both("PIM: getInventoryName() = " .. tostring(n) .. (n == "pim" and "  (никто не стоит)" or ""))
  local ok2, all = pcall(p.getAllStacks, 0)
  if ok2 and type(all) == "table" then
    local c = 0; for _ in pairs(all) do c = c + 1 end
    both("PIM: getAllStacks: занято слотов " .. c)
    for slot = 1, 3 do
      local s = all[slot]
      if type(s) == "table" and type(s.basic) == "function" then s = s.basic() end
      if type(s) == "table" then
        both(string.format("  слот %d: id=%s dmg=%s qty=%s name=%s nbt=%s", slot, tostring(s.id), tostring(s.dmg), tostring(s.qty), tostring(s.display_name), tostring(s.nbt_hash)))
      end
    end
  else both("PIM: getAllStacks ошибка: " .. tostring(all)) end
  for _, m in ipairs({ "pushItem", "pullItem", "getStackInSlot", "getAllStacks", "getInventoryName" }) do
    both(string.format("  метод PIM %-17s %s", m, p[m] and "есть" or "НЕТ"))
  end
end
if has("me_interface") then
  local me = component.me_interface
  for _, m in ipairs({ "getItemsInNetwork", "getItemDetail", "exportItem", "getAvailableItems" }) do
    both(string.format("  метод МЭ  %-17s %s", m, me[m] and "есть" or "НЕТ" .. (m == "exportItem" and "  <- без него шоп не сможет выдавать товар (нужен OpenPeripheral)" or "")))
  end
  local ok, list = pcall(me.getItemsInNetwork)
  if ok and type(list) == "table" then
    both("МЭ: видов предметов " .. tostring(list.n or #list))
    local s = list[1]
    if type(s) == "table" then
      local keys = {}
      for k, v in pairs(s) do keys[#keys + 1] = k .. "=" .. tostring(v) end
      table.sort(keys); both("  пример: " .. table.concat(keys, " "):sub(1, 300))
      if me.getItemDetail then
        local ok2, d = pcall(me.getItemDetail, { id = s.name, dmg = s.damage })
        if ok2 and d then
          if type(d.basic) == "function" then d = d.basic() end
          both("  getItemDetail: qty=" .. tostring(d.qty) .. " max_size=" .. tostring(d.max_size) .. " nbt=" .. tostring(d.nbt_hash))
        else both("  getItemDetail: " .. tostring(d)) end
      end
    end
  else both("МЭ: getItemsInNetwork ошибка: " .. tostring(list)) end
end
fileOnly("\n=== Все компоненты и методы ===")
for addr, kind in component.list() do
  fileOnly("\n## " .. kind .. "  " .. addr)
  local ok, ms = pcall(component.methods, addr)
  if ok and type(ms) == "table" then
    local names = {}; for k in pairs(ms) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do
      local okd, d = pcall(component.doc, addr, k)
      fileOnly("  " .. k .. "  " .. tostring(okd and d or ""))
    end
  end
  yield()
end
if f then f:close(); f = nil end
both("")
both("Полный список методов записан в " .. OUT)
both("Если всё OK — запускайте:  shop")
