-- gendustry_test.lua : диагностика. Что видят транспозеры, что возвращает getStackInSlot для пчелы, слоты машин.
-- Запуск:   gendustry_test                  - все транспозеры, все стороны (кратко) -> /home/gd/test.txt
--           gendustry_test <адр> <сторона> <слот>  - полный дамп одного слота (вся таблица, включая individual)
--           gendustry_test move <адр> <из> <в> <слот> <слотЦели>  - проверить transferItem со слотом-целью
local component = require("component")
local serialization = require("serialization")
local sides = require("sides")
local fs = require("filesystem")
local args = { ... }
fs.makeDirectory("/home/gd")
local out = io.open("/home/gd/test.txt", "w")
local function p(...)
  local s = table.concat({ ... }, " ")
  print(s)
  if out then out:write(s .. "\n") end
end
local SN = { [0] = "down", "up", "north", "south", "west", "east" }
local function tp(addr)
  local full = component.get(addr)
  if not full then error("нет компонента " .. tostring(addr)) end
  return component.proxy(full)
end
local function dumpTable(t, ind, depth)
  ind = ind or ""; depth = depth or 0
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do
    local v = t[k]
    if type(v) == "table" and depth < 4 then p(ind .. tostring(k) .. " = {"); dumpTable(v, ind .. "  ", depth + 1); p(ind .. "}")
    else p(ind .. tostring(k) .. " = " .. tostring(v)) end
  end
end

if args[1] == "move" then
  local t = tp(args[2])
  local n = t.transferItem(tonumber(args[3]), tonumber(args[4]), 1, tonumber(args[5]), tonumber(args[6]))
  p("transferItem вернул: " .. tostring(n))
  if out then out:close() end
  return
end
if args[1] then
  local t = tp(args[1])
  local st = t.getStackInSlot(tonumber(args[2]), tonumber(args[3]))
  if not st then p("слот пуст") else dumpTable(st) end
  if out then out:close() end
  return
end

p("== Компоненты")
for addr, typ in component.list() do
  if typ == "transposer" or typ == "bee_housing" or typ:find("bee") or typ == "adapter" then p(typ, addr) end
end
local MACH = {
  [4]  = "Мутатрон? 1 принцесса, 2 трутень, 3 выход, 4 посуда | Импринтер? 1 шаблон, 2 посуда, 3 пчела, 4 выход",
  [15] = "Промышл. пасека? 1 матка/принцесса, 2 трутень, 3-6 улучшения, 7-15 выход",
}
local beeShown = false
for addr in component.list("transposer") do
  local t = component.proxy(addr)
  p("")
  p("==== Транспозер " .. addr .. "  (в gd_cfg пиши первые 4-8 символов: \"" .. addr:sub(1, 6) .. "\")")
  for side = 0, 5 do
    local size = t.getInventorySize(side)
    if size then
      local name = t.getInventoryName and t.getInventoryName(side) or "?"
      local tank = t.getTankLevel and select(2, pcall(t.getTankLevel, side)) or nil
      p(string.format("-- сторона %d (%s): %s, слотов %d%s", side, SN[side], tostring(name), size,
        type(tank) == "number" and (", жидкость " .. tank .. " мВ") or ""))
      if MACH[size] then p("   " .. MACH[size]) end
      local shown = 0
      for s = 1, size do
        local st = t.getStackInSlot(side, s)
        if st and shown < 20 then
          shown = shown + 1
          local ind = st.individual
          local extra = ""
          if type(ind) == "table" then
            extra = string.format(" | ident=%s natural=%s analyzed=%s", tostring(ind.ident), tostring(ind.isNatural), tostring(ind.isAnalyzed))
          elseif tostring(st.name):find("bee") then
            extra = " | НЕТ поля individual (будет опознание по названию)"
          end
          p(string.format("   [%d] %s x%d  «%s»%s", s, tostring(st.name), st.size or 0, tostring(st.label), extra))
          if type(ind) == "table" and not beeShown then
            beeShown = true
            p("   --- полная таблица этой пчелы:")
            dumpTable(st, "     ")
          end
        end
        if s % 16 == 0 then os.sleep(0) end
      end
      if t.getAllStacks then
        local ok, it = pcall(t.getAllStacks, side)
        local okA, all = false, nil
        if ok and it then okA, all = pcall(function() return it.getAll() end) end
        if okA and type(all) == "table" then
          p("   getAllStacks: работает, первый индекс " .. (all[0] ~= nil and "0" or "1"))
        else
          p("   getAllStacks: НЕ работает (" .. tostring(it) .. ") -> в gd_cfg поставь useGetAllStacks=false")
        end
      end
    end
  end
end
p("")
p("Сохранено в /home/gd/test.txt. Сверь стороны с gd_cfg.lua (cfg.inv).")
if out then out:close() end
