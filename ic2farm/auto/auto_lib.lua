-- auto_lib.lua : библиотека робота «АВТО 9x9» (движение в 3D, инструменты, инвентарь, сундуки, сканер).
-- OpenComputers 1.7.10, Lua 5.2. Только компоненты ВНУТРИ робота.
-- Высоты (h): 0 — грядка, 1 — палки/сундуки/зарядка, 2 — путь робота. Ниже 0 робот спускается только
-- на подготовке поля (руда/яма), не глубже 3 блоков под грядкой.
local component = require("component")
local computer = require("computer")
local sides = require("sides")
local event = require("event")
local serialization = require("serialization")
-- запись на диск не удалась (диск полон): сообщить пульту ic2farm (FARM_DISKFULL), если он есть
local function diskFail(p) if FARM_DISKFULL then pcall(FARM_DISKFULL, p) end end

local L = {}
L.HOME = FARM_HOME or "/home/farm"
L.DIR = FARM_DIR or (L.HOME .. "/data/disc9")
L.STATE = L.DIR .. "/auto_state.dat"
L.LOG = L.DIR .. "/auto.log"
L.POS = FARM_POS or (L.HOME .. "/pos.dat")
L.MUT = L.DIR .. "/auto_mut.dat"
L.VERSION = "1.3.0"
L.TRAVEL = 2

local function loadMod(name)
  local fn, err = loadfile(L.HOME .. "/" .. name .. ".lua")
  if not fn then fn, err = loadfile(name .. ".lua") end
  if not fn then error("не загрузился " .. name .. ".lua: " .. tostring(err), 0) end
  return fn()
end
L.loadMod = loadMod
L.D = loadMod("crops_data")
L.PL = loadMod("auto_plan")

---------------------------------------------------------------- компоненты
function L.has(name) return component.isAvailable(name) end
function L.need()
  local miss = {}
  for _, n in ipairs({ "robot", "inventory_controller", "geolyzer" }) do
    if not L.has(n) then miss[#miss + 1] = n end
  end
  if #miss > 0 then
    return false, "нет компонентов: " .. table.concat(miss, ", ") ..
      " (inventory_controller = Улучшение «Контроллер инвентаря»; geolyzer = Геоанализатор в слоте улучшения)"
  end
  -- Кэш описаний слотов. getStackInInternalSlot и select стоят 1 тик каждый — без кэша робот тратил на них
  -- больше времени, чем на саму работу. Описание слота верно, пока не изменилось число предметов в нём
  -- (robot.count — мгновенный вызов) и пока с выбранным слотом ничего не делали (взять в руку, бросить, поставить...).
  local R0 = require("robot")
  local R = setmetatable({}, { __index = R0 })
  for _, n in ipairs({ "swing", "swingUp", "swingDown", "use", "useUp", "useDown", "place", "placeUp", "placeDown",
    "drop", "dropUp", "dropDown", "suck", "suckUp", "suckDown", "transferTo" }) do
    local f = R0[n]
    if f then R[n] = function(a, ...)
      local r = table.pack(f(a, ...))
      L.touch(n == "transferTo" and a or nil)
      return table.unpack(r, 1, r.n)
    end end
  end
  R.select = function(slot)
    if slot == nil then
      if not L.selC then L.selC = R0.select() end
      return L.selC
    end
    if slot == L.selC then return slot end
    L.selC = R0.select(slot)
    return L.selC
  end
  L.R = R
  local IC0 = component.inventory_controller
  local IC = setmetatable({}, { __index = IC0 })
  for _, n in ipairs({ "suckFromSlot", "dropIntoSlot", "equip" }) do
    local f = IC0[n]
    if f then IC[n] = function(...) local r = table.pack(f(...)); L.touch(); return table.unpack(r, 1, r.n) end end
  end
  L.IC = IC
  L.GEO = component.geolyzer
  L.invSize = nil
  L.selC = nil
  L.slotCache = {}
  return true
end
L.slotCache = {}
function L.touch(extra)
  if L.selC then L.slotCache[L.selC] = nil else L.slotCache = {} end
  if extra then L.slotCache[extra] = nil end
end

---------------------------------------------------------------- журнал / время
L.quiet = false
function L.now() return computer.uptime() end
function L.log(msg)
  msg = tostring(msg)
  if not L.quiet then print(msg) end
  pcall(function()
    local fs = require("filesystem")
    if fs.exists(L.LOG) and fs.size(L.LOG) > 65536 then
      pcall(fs.remove, L.LOG .. ".old"); pcall(fs.rename, L.LOG, L.LOG .. ".old")
    end
    local f = io.open(L.LOG, "a")
    if f then local w = f:write(string.format("[%8.0f] %s\n", computer.uptime(), msg)); f:close(); if not w then diskFail(L.LOG) end else diskFail(L.LOG) end
  end)
end
-- сон; Q или Й — стоп после текущего обхода
L.stopRequested = false
function L.sleep(sec)
  local deadline = computer.uptime() + (sec or 0)
  repeat
    local left = deadline - computer.uptime()
    local ev, _, ch = event.pull(math.max(0.05, math.min(left, 1)), "key_down")
    if ev == "key_down" and (ch == 113 or ch == 81 or ch == 1081 or ch == 1049) and not L.stopRequested then
      L.stopRequested = true
      print("Q: остановлюсь после текущего шага.")
    end
  until computer.uptime() >= deadline
end
L.alerts = {}
function L.alert(key, msg, every)
  local now = computer.uptime()
  local last = L.alerts[key]
  if last and now - last < (every or 300) then return end
  L.alerts[key] = now
  L.log("!! " .. msg)
end

---------------------------------------------------------------- состояние
local function readTable(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  local ok, t = pcall(serialization.unserialize, s)
  if ok and type(t) == "table" then return t end
  return nil
end
L.readTable = readTable
local function writeTable(path, t)
  local ok, s = pcall(serialization.serialize, t)
  if not ok then L.log("не сохранить: " .. tostring(s)); return false end
  local tmp = path .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then diskFail(tmp); return false end
  local wok = f:write(s); f:close()
  if not wok then diskFail(tmp); return false end
  local fs = require("filesystem")
  pcall(fs.remove, path)
  if not fs.rename(tmp, path) then
    local g = io.open(path, "w"); if g then g:write(s); g:close() end
  end
  return true
end
L.writeTable = writeTable
function L.loadState() return readTable(L.STATE) or readTable(L.STATE .. ".tmp") or {} end
function L.saveState(st) return writeTable(L.STATE, st) end
-- список «Намутилось» (отдельный файл, не теряется при новой цели)
function L.loadMut() local t = readTable(L.MUT) or readTable(L.MUT .. ".tmp"); return type(t) == "table" and t or { l = {} } end
function L.saveMut(t) return writeTable(L.MUT, t) end

---------------------------------------------------------------- геоанализатор
local function lower(s) return L.D.lower(s) end
L.lower = lower
local NAME_KEYS = { "crop:name", "crop_name", "cropName", "crop.name", "crop:id" }
local GR_KEYS = { "crop:growth", "crop_growth", "crop.growth", "cropGrowth" }
local GA_KEYS = { "crop:gain", "crop_gain", "crop.gain", "cropGain" }
local RE_KEYS = { "crop:resistance", "crop_resistance", "crop.resistance", "cropResistance" }
local function pick(t, keys)
  for _, k in ipairs(keys) do if t[k] ~= nil then return t[k] end end
  for k, v in pairs(t) do
    local lk = tostring(k):lower()
    for _, want in ipairs(keys) do if lk == want:lower() then return v end end
  end
  return nil
end
function L.isCropBlock(name)
  local n = lower(name)
  return n:find("crop") ~= nil and n:find("seed") == nil
end
function L.isFluidName(n)
  n = lower(n)
  return n:find("water") ~= nil or n:find("lava") ~= nil or n:find("fluid") ~= nil or n:find("liquid") ~= nil
    or n:find("flowing") ~= nil or n:find("вода") ~= nil or n:find("лава") ~= nil
end
-- вид блока: air | fluid | crop (IC2 палка/растение) | farmland | soil (земля/трава) | plant (трава, цветы) | solid | hard (не ломается)
-- soil — ТОЛЬКО то, что мотыга сразу делает пашней: обычная земля (metadata 0) и обычный дёрн.
-- Каменистая земля (1), подзол (2), мицелий, «трава» других модов — это НЕ soil: робот их выкапывает и кладёт обычную землю.
function L.blockKind(name, hardness, meta)
  local n = lower(name)
  if n == "" or n == "minecraft:air" or n:find("air$") then return "air" end
  if L.isFluidName(n) then return "fluid" end
  if L.isCropBlock(n) then return "crop" end
  if n == "minecraft:farmland" then return "farmland" end
  if n == "minecraft:grass" then return "soil" end
  if n == "minecraft:dirt" then return ((tonumber(meta) or 0) == 0) and "soil" or "solid" end
  if n:find("tallgrass") or n:find("double_plant") or n:find("flower") or n:find("sapling") or n:find("deadbush")
    or n:find("vine") or n:find("reeds") or n:find("snow_layer") or n:find("mushroom") or n:find("waterlily") or n:find("web") then return "plant" end
  if n:find("bedrock") or (hardness and hardness < 0) then return "hard" end
  return "solid"
end
-- side: sides.down / sides.up / sides.front
function L.analyze(side)
  local ok, r = pcall(L.GEO.analyze, side or sides.down)
  if not ok or type(r) ~= "table" then return { kind = "unknown", name = "?", err = tostring(r) } end
  local name = tostring(r.name or "")
  local meta = tonumber(r.metadata or r.meta)
  local k = L.blockKind(name, tonumber(r.hardness), meta)
  return { kind = k, name = name, raw = r, hardness = tonumber(r.hardness), meta = meta }
end
-- клетка под роботом (h=1): палка / растение / сорняк / воздух / другое. Никогда не падает.
function L.scan(side)
  local a = L.analyze(side or sides.down)
  if a.kind == "unknown" then return { kind = "unknown", err = a.err } end
  if a.kind == "air" then return { kind = "air", raw = a.raw } end
  if a.kind ~= "crop" then return { kind = "other", block = a.name, bk = a.kind, raw = a.raw } end
  local r = a.raw
  local cn = pick(r, NAME_KEYS)
  if cn == nil then return { kind = "stick", block = a.name, raw = r } end
  L.cropKeysSeen = true
  local id = L.D.id(cn)
  if id == nil then return { kind = "stick", block = a.name, raw = r } end
  return {
    kind = (id == "weed") and "weed" or "crop", id = id, rawName = cn, block = a.name, raw = r,
    gr = tonumber(pick(r, GR_KEYS)), ga = tonumber(pick(r, GA_KEYS)), re = tonumber(pick(r, RE_KEYS)),
    size = tonumber(pick(r, { "crop:size", "crop_size" })), maxSize = tonumber(pick(r, { "crop:maxSize", "crop_maxSize", "crop:maxsize" })),
    fert = tonumber(pick(r, { "crop:fertilizer", "crop:nutrientStorage" })),
    hydr = tonumber(pick(r, { "crop:hydration", "crop:hydrationStorage" })),
    weedex = tonumber(pick(r, { "crop:weedex", "crop:weedExStorage" })),
  }
end

---------------------------------------------------------------- инвентарь
local function has(s, p) return s:find(p) ~= nil end
L.oreMetal = nil   -- задаётся программой: { [id] = шаблоны } (P.ORE)
function L.kindOf(st)
  if not st then return nil end
  local n, l = lower(st.name), lower(st.label)
  local s = n .. " " .. l
  if has(n, "cropseed") then return "bag" end
  if n == "ic2:blockcrop" or has(n, "cropstick") or has(l, "crop stick") or has(l, "палк") then return "stick" end
  if has(n, "weedex") or has(n, "weed_ex") or has(l, "weed%-ex") then return "weedex" end
  if has(n, "fertilizer") or has(l, "удобр") then return "fert" end
  if has(n, "hydrant") or has(n, "hydration") or has(l, "гидрат") then return "hydr" end
  if has(n, "trowel") or has(l, "тяпк") then return "trowel" end
  if has(s, "pickaxe") or has(l, "кирк") then return "pickaxe" end
  if has(s, "shovel") or has(s, "spade") or has(l, "лопат") then return "shovel" end
  if has(s, "_hoe") or has(n, "hoe$") or has(s, "%f[%a]hoe%f[%A]") or has(l, "мотыг") then return "hoe" end
  if has(n, "_axe") or has(n, "hatchet") or has(l, "%f[%a]axe%f[%A]") or has(l, "топор") then return "axe" end
  if n == "minecraft:dirt" and (st.damage == nil or st.damage == 0) then return "dirt" end
  if L.oreMetal then
    local isForm = has(s, "ore") or has(s, "руда") or has(s, "block") or has(s, "блок")
    local bad = has(s, "ingot") or has(s, "nugget") or has(s, "dust") or has(s, "слит") or has(s, "самород") or has(s, "пыль")
      or has(s, "crushed") or has(s, "дроблен") or has(s, "plate") or has(s, "пластин")
    if isForm and not bad then
      for id, pats in pairs(L.oreMetal) do
        for _, p in ipairs(pats) do if has(s, p) then return "ore:" .. id end end
      end
    end
  end
  if n == "minecraft:cobblestone" or n == "minecraft:stone" or n == "minecraft:netherrack" or n == "minecraft:sandstone" then return "filler" end
  return "other"
end
local TOOLS = { pickaxe = true, shovel = true, hoe = true, axe = true }
L.TOOLS = TOOLS
function L.size()
  if not L.invSize then L.invSize = L.R.inventorySize() end
  return L.invSize
end
-- стак в слоте робота. robot.count — мгновенный вызов; описание стака кэшируется до следующего действия с инвентарём
function L.stack(slot)
  local n = L.R.count(slot)
  if n == 0 then L.slotCache[slot] = nil; return nil end
  local c = L.slotCache[slot]
  if c and c.n == n then return c.st end
  local st = L.IC.getStackInInternalSlot(slot)
  L.slotCache[slot] = { n = n, st = st }
  return st
end
function L.find(kind)
  for s = 1, L.size() do
    local st = L.stack(s)
    if st and L.kindOf(st) == kind then return s, st end
  end
  return nil
end
function L.count(kind)
  local n = 0
  for s = 1, L.size() do
    local st = L.stack(s)
    if st and L.kindOf(st) == kind then n = n + (st.size or 1) end
  end
  return n
end
function L.freeSlots()
  local n = 0
  for s = 1, L.size() do if L.R.count(s) == 0 then n = n + 1 end end
  return n
end
function L.snapshot()
  local t = {}
  for s = 1, L.size() do
    local st = L.stack(s)
    t[s] = st and { name = st.name, label = st.label, size = st.size } or false
  end
  return t
end
function L.diff(before)
  local res = {}
  for s = 1, L.size() do
    local st = L.stack(s)
    local b = before[s]
    if st then
      if not b or b.name ~= st.name or b.label ~= st.label then
        res[#res + 1] = { slot = s, name = st.name, label = st.label, add = st.size or 1 }
      elseif (st.size or 0) > (b.size or 0) then
        res[#res + 1] = { slot = s, name = st.name, label = st.label, add = st.size - b.size }
      end
    end
  end
  return res
end
function L.unequipSafe(slot)
  L.R.select(slot)
  if L.R.count(slot) > 0 then
    for s = L.size(), 1, -1 do
      if s ~= slot and L.R.count(s) == 0 then L.R.transferTo(s); break end
    end
  end
  L.IC.equip()
end
-- взять предмет в «руку», сделать fn, вернуть. Если инструмент сломался — onBreak(kind).
L.onToolBreak = nil
function L.withItem(slot, fn)
  local prev = L.R.select()
  local before = L.stack(slot)
  L.R.select(slot)
  local okEq = L.IC.equip()
  if not okEq then L.R.select(prev); return false, "equip" end
  local ok, a, b = pcall(fn)
  L.unequipSafe(slot)
  local after = L.stack(slot)
  if before and TOOLS[L.kindOf(before) or ""] and (not after or L.kindOf(after) ~= L.kindOf(before)) then
    L.log("Инструмент сломался: " .. tostring(before.label or before.name))
    if L.onToolBreak then pcall(L.onToolBreak, L.kindOf(before)) end
  end
  L.R.select(prev)
  if not ok then error(a, 0) end
  return a, b
end
-- износ инструмента: осталось ударов (nil — не знаем)
function L.toolLeft(st)
  if not st or not tonumber(st.maxDamage) or tonumber(st.maxDamage) <= 0 then return nil end
  return tonumber(st.maxDamage) - (tonumber(st.damage) or 0)
end
function L.toolWorn(st)
  local left = L.toolLeft(st)
  if left and left <= 2 then return true end
  local l = lower(st and st.label or "")
  return l:find("broken") ~= nil or l:find("сломан") ~= nil
end
-- лучший рабочий инструмент вида kind в инвентаре
function L.findTool(kind)
  local best, bl
  for s = 1, L.size() do
    local st = L.stack(s)
    if st and L.kindOf(st) == kind and not L.toolWorn(st) then
      local left = L.toolLeft(st) or 1e6
      if not bl or left < bl then best, bl = s, left end   -- сначала доиспользуем старый
    end
  end
  return best
end

---------------------------------------------------------------- движение (x вперёд, z вправо, h высота)
L.pos = { x = 0, z = 0, f = 0, h = 2 }
function L.savePos()
  local f = io.open(L.POS, "w")
  if f then local w = f:write(string.format("%d %d %d %d", L.pos.x, L.pos.z, L.pos.f, L.pos.h)); f:close(); if not w then diskFail(L.POS) end else diskFail(L.POS) end
end
function L.loadPos()
  local f = io.open(L.POS, "r")
  if not f then return false end
  local s = f:read("*a") or ""; f:close()
  local x, z, fc, h = s:match("(%-?%d+)%s+(%-?%d+)%s+(%d+)%s*(%-?%d*)")
  if not x then return false end
  L.pos.x, L.pos.z, L.pos.f = tonumber(x), tonumber(z), tonumber(fc) % 4
  L.pos.h = tonumber(h) or 2
  return true
end
local function turnTo(f)
  local d = (f - L.pos.f) % 4
  if d == 1 then L.R.turnRight()
  elseif d == 2 then L.R.turnAround()
  elseif d == 3 then L.R.turnLeft() end
  if d ~= 0 then L.pos.f = f; L.savePos() end
end
L.turnTo = turnTo
L.blockWait = 120
-- где можно ломать блоки: задаёт программа (поле и над ним)
L.canDig = function(x, h, z) return false end
local DX = { [0] = { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }
function L.ahead()
  local d = DX[L.pos.f]
  return L.pos.x + d[1], L.pos.z + d[2]
end
-- сломать блок с нужной стороны подходящим инструментом. Возвращает ok, причина.
-- what: результат L.analyze этой стороны
function L.dig(side, what)
  what = what or L.analyze(side)
  if what.kind == "air" then return true end
  if what.kind == "fluid" then return false, "fluid" end
  if what.kind == "hard" then return false, "hard" end
  local n = lower(what.name)
  local tool
  if what.kind == "plant" then tool = nil
  elseif what.kind == "soil" or what.kind == "farmland" or n:find("sand") or n:find("gravel") or n:find("clay") or n:find("snow") or n:find("soul")
    or n:find("dirt") or n:find("grass") or n:find("mycel") or n:find("podzol") then
    tool = L.findTool("shovel") or L.findTool("pickaxe")
    if not tool then return false, "need:shovel" end
  elseif n:find("log") or n:find("wood") or n:find("plank") or n:find("leaves") or n:find("fence") then
    tool = L.findTool("axe") or L.findTool("pickaxe")
  else
    tool = L.findTool("pickaxe")
    if not tool then return false, "need:pickaxe" end
  end
  local fn = (side == sides.down and L.R.swingDown) or (side == sides.up and L.R.swingUp) or L.R.swing
  local ok, why
  if tool then ok, why = L.withItem(tool, function() return fn() end)
  else ok, why = fn() end
  if not ok then
    local a2 = L.analyze(side)
    if a2.kind == "air" or a2.kind == "fluid" then return true end
    return false, "swing:" .. tostring(why)
  end
  return true
end
local function waitMsg(i, what)
  if i == 1 or i % 15 == 0 then L.log("!! Путь занят (" .. tostring(what) .. ") у " .. L.pos.x .. "," .. L.pos.z .. " h" .. L.pos.h .. " — жду.") end
  if i >= 15 then L.alert("path", "Робот застрял: путь занят (" .. tostring(what) .. ") у x=" .. L.pos.x .. ", z=" .. L.pos.z .. ".", 300) end
  L.sleep(1)
end
-- один шаг в направлении: "f" вперёд, "u" вверх, "d" вниз
function L.step(dir)
  local t0, i = computer.uptime(), 0
  while true do
    i = i + 1
    local ok, why
    if dir == "u" then ok, why = L.R.up() elseif dir == "d" then ok, why = L.R.down() else ok, why = L.R.forward() end
    if ok then
      if dir == "u" then L.pos.h = L.pos.h + 1
      elseif dir == "d" then L.pos.h = L.pos.h - 1
      else L.pos.x, L.pos.z = L.ahead() end
      L.savePos()
      return true
    end
    local side = (dir == "u" and sides.up) or (dir == "d" and sides.down) or sides.front
    local tx, th, tz = L.pos.x, L.pos.h, L.pos.z
    if dir == "u" then th = th + 1 elseif dir == "d" then th = th - 1 else tx, tz = L.ahead() end
    local a = L.analyze(side)
    if (a.kind == "solid" or a.kind == "soil" or a.kind == "farmland" or a.kind == "plant" or a.kind == "crop") and L.canDig(tx, th, tz) then
      local dok, dwhy = L.dig(side, a)
      if not dok and tostring(dwhy):find("^need:") then return false, dwhy end
      if not dok and computer.uptime() - t0 > 20 then return false, "нельзя сломать: " .. tostring(a.name) end
    elseif a.kind == "fluid" then
      return false, "вода/лава на пути (" .. tostring(a.name) .. ")"
    elseif a.kind == "hard" then
      return false, "неразрушимый блок " .. tostring(a.name)
    else
      if computer.uptime() - t0 > L.blockWait then return false, "путь занят: " .. tostring(why or a.name) end
      waitMsg(i, why or a.name)
    end
  end
end
local function must(ok, why)
  if not ok then error("робот не может пройти: " .. tostring(why) .. " (у " .. L.pos.x .. "," .. L.pos.z .. ", высота " .. L.pos.h .. ")", 0) end
end
function L.toH(h)
  while L.pos.h < h do must(L.step("u")) end
  while L.pos.h > h do must(L.step("d")) end
end
-- ехать к x,z на высоте пути. Колонка x=0 (дом, сундуки) — только вдоль сундуков, поэтому
-- к дому: сначала по z над полем, потом на x=0; от дома: сначала x=1, потом z.
function L.go(x, z)
  if L.pos.h ~= L.TRAVEL then L.toH(L.TRAVEL) end
  local function goX()
    if L.pos.x ~= x then
      turnTo(x > L.pos.x and 0 or 2)
      while L.pos.x ~= x do must(L.step("f")) end
    end
  end
  local function goZ()
    if L.pos.z ~= z then
      turnTo(z > L.pos.z and 1 or 3)
      while L.pos.z ~= z do must(L.step("f")) end
    end
  end
  if x == 0 and L.pos.x ~= 0 then goZ(); goX()
  elseif L.pos.x == 0 and x ~= 0 then
    if L.pos.z ~= z then
      turnTo(0); must(L.step("f"))   -- шаг на поле (x=1), дальше над полем
    end
    goZ(); goX()
  else goX(); goZ() end
end
function L.goP(p) L.go(p[1], p[2]) end
function L.faceHome() turnTo(0) end

---------------------------------------------------------------- действия с клеткой под роботом (робот на h=2)
function L.collect()
  for _ = 1, 4 do if not L.R.suckDown() then break end end
end
function L.placeStick()
  local slot = L.find("stick")
  if not slot then return false, "нет палок" end
  local s = L.scan()
  if s.kind == "unknown" then s = L.scan() end   -- геоанализатор иногда сбоит
  if s.kind == "air" or s.kind == "unknown" then
    local prev = L.R.select()
    L.R.select(slot)
    local ok, why = L.R.placeDown(sides.down)
    L.R.select(prev)
    return ok, why
  end
  return L.withItem(slot, function() return L.R.useDown(sides.down) end)
end
function L.placeDouble()
  local s = L.scan()
  if s.kind == "unknown" then s = L.scan() end   -- геоанализатор иногда сбоит
  if s.kind == "air" then
    local ok, why = L.placeStick()
    if not ok then return false, why end
  elseif s.kind ~= "stick" then
    return false, "клетка занята: " .. tostring(s.kind)
  end
  L.placeStick()
  return true
end
function L.applyItem(kind)
  local slot = L.find(kind)
  if not slot then return false end
  return L.withItem(slot, function() return L.R.useDown(sides.down) end)
end
function L.plant(slot) return L.withItem(slot, function() return L.R.useDown(sides.down) end) end
function L.swing()
  local before = L.snapshot()
  L.R.swingDown()
  L.collect()
  return L.diff(before)
end
function L.harvest()
  local before = L.snapshot()
  local prev = L.R.select()
  local empty
  for s = L.size(), 1, -1 do if L.R.count(s) == 0 then empty = s break end end
  if not empty then return {} end
  L.R.select(empty)
  L.IC.equip()
  L.R.useDown(sides.down)
  L.unequipSafe(empty)
  L.R.select(prev)
  L.collect()
  return L.diff(before)
end
-- вспахать: робот на h=2 (высота пути), под ним (h=1) воздух, ниже земля. Луч «use» OpenComputers проходит
-- пустую клетку и достаёт до земли (так же сажаются семена). Робот НИКОГДА не встаёт прямо над пашней:
-- твёрдый блок (робот) над пашней сразу превращает её в землю. Поэтому сразу после вспашки — палка.
function L.till()
  local slot = L.findTool("hoe")
  if not slot then return false, "need:hoe" end
  local ok = L.withItem(slot, function() return L.R.useDown(sides.down) end)
  return ok and true or false
end
-- поставить блок из слота вниз
function L.placeFrom(kind)
  local slot = L.find(kind)
  if not slot then return false, "need:" .. kind end
  local prev = L.R.select()
  L.R.select(slot)
  local ok, why = L.R.placeDown(sides.down)
  L.R.select(prev)
  return ok, why
end

---------------------------------------------------------------- энергия
function L.energyFrac() return computer.energy() / math.max(1, computer.maxEnergy()) end

---------------------------------------------------------------- сундуки (сундук ПОД роботом)
function L.chestSize() return L.IC.getInventorySize(sides.down) end
-- все стаки сундука под роботом одним вызовом (getAllStacks), иначе по слоту. Возвращает { {slot=, st=} }, размер
function L.chestStacks()
  if L.IC.getAllStacks then
    local ok, it = pcall(L.IC.getAllStacks, sides.down)
    if ok and it then
      local t, i = {}, 0
      while i < 400 do
        local ok2, st = pcall(it)
        if not ok2 or st == nil then break end
        i = i + 1
        if type(st) == "table" and st.name then t[#t + 1] = { slot = i, st = st } end
      end
      if i > 0 then return t, i end
    end
  end
  local n = L.chestSize()
  if not n then return nil end
  local t = {}
  for cs = 1, n do
    local st = L.IC.getStackInSlot(sides.down, cs)
    if st then t[#t + 1] = { slot = cs, st = st } end
    if cs % 16 == 0 then os.sleep(0) end
  end
  return t, n
end
function L.dumpTo(filter, onMoved)
  local n = L.chestSize()
  if not n then return 0, "под роботом нет сундука" end
  local moved = 0
  local prev = L.R.select()
  for s = 1, L.size() do
    local st = L.stack(s)
    if st and filter(st, s) then
      L.R.select(s)
      if L.R.dropDown() and L.R.count(s) == 0 then
        moved = moved + 1
        if onMoved then onMoved(s, st) end
      end
    end
  end
  L.R.select(prev)
  return moved
end
-- положить слот в конкретный свободный слот сундука; вернуть номер слота сундука
function L.dropSlotTo(slot, freeList)
  local prev = L.R.select()
  L.R.select(slot)
  local done
  while #freeList > 0 do
    local cs = table.remove(freeList, 1)
    if L.IC.getStackInSlot(sides.down, cs) == nil and L.IC.dropIntoSlot(sides.down, cs) and L.R.count(slot) == 0 then done = cs; break end
  end
  L.R.select(prev)
  return done
end
function L.freeChestSlots()
  local list, n = L.chestStacks()
  local t = {}
  if not list then return t end
  local used = {}
  for _, e in ipairs(list) do used[e.slot] = true end
  for cs = 1, n do if not used[cs] then t[#t + 1] = cs end end
  return t
end
-- взять из сундука: filter(st, cs) -> сколько взять (число) / true (весь стак) / false
-- L.lastList — что осталось в сундуке после взятия (для кэша сундуков)
function L.takeFrom(filter, limit)
  local list = L.chestStacks()
  L.lastList = list
  if not list then return {}, "под роботом нет сундука" end
  local got = {}
  for _, e in ipairs(list) do
    if limit and #got >= limit then break end
    local st, cs = e.st, e.slot
    if st then
      local want = filter(st, cs)
      if want then
        local free
        for s = 1, L.size() do if L.R.count(s) == 0 then free = s break end end
        if not free then break end
        local before = L.snapshot()
        local prev = L.R.select()
        L.R.select(free)
        if type(want) == "number" then L.IC.suckFromSlot(sides.down, cs, want) else L.IC.suckFromSlot(sides.down, cs) end
        L.R.select(prev)
        local taken = 0
        for _, d in ipairs(L.diff(before)) do got[#got + 1] = { slot = d.slot, chestSlot = cs, st = st, n = d.add }; taken = taken + d.add end
        e.left = (st.size or 1) - taken
      end
    end
  end
  local rest = {}
  for _, e in ipairs(list) do
    if e.left == nil then rest[#rest + 1] = e
    elseif e.left > 0 then local c = {}; for k, v in pairs(e.st) do c[k] = v end; c.size = e.left; rest[#rest + 1] = { slot = e.slot, st = c } end
  end
  L.lastList = rest
  return got
end
function L.listChest() return (L.chestStacks()) end

---------------------------------------------------------------- экран
local BIG = {
  ["С"] = { " ████", "█    ", "█    ", "█    ", " ████" }, ["Е"] = { "█████", "█    ", "████ ", "█    ", "█████" },
  ["М"] = { "█   █", "██ ██", "█ █ █", "█   █", "█   █" }, ["Ч"] = { "█   █", "█   █", " ████", "    █", "    █" },
  ["К"] = { "█   █", "█  █ ", "███  ", "█  █ ", "█   █" }, ["О"] = { " ███ ", "█   █", "█   █", "█   █", " ███ " },
  ["Г"] = { "█████", "█    ", "█    ", "█    ", "█    " }, ["Т"] = { "█████", "  █  ", "  █  ", "  █  ", "  █  " },
  ["В"] = { "████ ", "█   █", "████ ", "█   █", "████ " }, ["Н"] = { "█   █", "█   █", "█████", "█   █", "█   █" },
  ["А"] = { " ███ ", "█   █", "█████", "█   █", "█   █" }, ["Ж"] = { "█ █ █", "█ █ █", " ███ ", "█ █ █", "█ █ █" },
  ["Д"] = { " ███ ", " █ █ ", " █ █ ", "█████", "█   █" }, ["Ё"] = { "█████", "█    ", "████ ", "█    ", "█████" },
  ["Р"] = { "████ ", "█   █", "████ ", "█    ", "█    " }, ["У"] = { "█   █", "█   █", " ████", "    █", " ███ " },
  ["Ы"] = { "█   █", "█   █", "███ █", "█ █ █", "███ █" }, ["Х"] = { "█   █", " █ █ ", "  █  ", " █ █ ", "█   █" },
  ["И"] = { "█   █", "█  ██", "█ █ █", "██  █", "█   █" }, ["Л"] = { "  ███", " █  █", " █  █", " █  █", "█   █" },
  [" "] = { "  ", "  ", "  ", "  ", "  " },
}
local function chars(s)
  local t = {}
  for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do t[#t + 1] = ch end
  return t
end
function L.bigLines(word)
  local rows = { "", "", "", "", "" }
  for _, ch in ipairs(chars(word)) do
    local g = BIG[ch] or BIG[" "]
    for r = 1, 5 do rows[r] = rows[r] .. g[r] .. " " end
  end
  return rows
end
-- экран робота без записи в журнал (пульт ПК эти строки не пересылает)
function L.show(lines)
  local ok, term = pcall(require, "term")
  if ok and term and term.clear then pcall(term.clear) end
  for _, l in ipairs(lines) do print(l) end
end
function L.bigText(words)
  local ok, term = pcall(require, "term")
  if ok and term and term.clear then pcall(term.clear) end
  for _, w in ipairs(words) do
    for _, line in ipairs(L.bigLines(w)) do print(line) end
    print("")
  end
end

---------------------------------------------------------------- реальное время (для списка «Намутилось»)
function L.realNow()
  local ok, t = pcall(function()
    local fs = require("filesystem")
    local p = L.DIR .. "/.time"
    local f = io.open(p, "w"); if f then f:write("t"); f:close() end
    local ms = fs.lastModified(p)
    if type(ms) == "number" and ms > 0 then return math.floor(ms / 1000) end
    return nil
  end)
  if ok then return t end
  return nil
end

---------------------------------------------------------------- новая цель (и для пульта ПК)
-- поле (подготовка, клетки, мешки) сохраняется; меняются цель и план
function L.newJob(st, target)
  st.prep = nil      -- ic2farm: новая цель — поле проверить заново (руда под пашней могла понадобиться другая)
  st.verify = nil
  st.job = { target = target, phase = "prep", sub = "discover", step = 1,
    started = computer.uptime(), discovered = 0 }
  st.plan = nil
  st.final = nil
  st.need = nil
  st.replanAt = nil
  return st
end
-- этап для экрана ПК: prep | discover | stat | top | finish | done | wait
function L.phaseOf(st)
  if type(st) ~= "table" or type(st.job) ~= "table" then return (type(st) == "table" and st.final) and "done" or nil end
  if st.need and st.job.phase ~= "done" then return "wait" end
  if st.job.phase == "breed" then return st.job.sub or "discover" end
  return st.job.phase
end

---------------------------------------------------------------- поле
-- cfg.fieldSize, skip = { ["x,z"] = причина } (клетки, которые робот не трогает: вода внутри поля и т.п.)
function L.buildField(cfg, skip)
  local N = math.max(3, math.floor(tonumber(cfg and cfg.fieldSize) or 9))
  if N % 2 == 0 then N = N + 1 end
  local cx, cz = (N + 1) / 2, (N - 1) / 2
  skip = type(skip) == "table" and skip or {}
  local cells, byKey, all = {}, {}, {}
  for x = 1, N do
    for z = 0, N - 1 do
      local key = x .. "," .. z
      local c = { x = x, z = z, key = key, t = ((x + z) % 2 == 1) and "P" or "X", d = math.abs(x - cx) + math.abs(z - cz) }
      all[#all + 1] = c
      if not skip[key] then cells[#cells + 1] = c; byKey[key] = c end
    end
  end
  local route = {}
  for x = 1, N do
    local z0, z1, dz = 0, N - 1, 1
    if x % 2 == 0 then z0, z1, dz = N - 1, 0, -1 end
    for z = z0, z1, dz do local c = byKey[x .. "," .. z]; if c then route[#route + 1] = c end end
  end
  local porder = {}
  for _, c in ipairs(cells) do if c.t == "P" then porder[#porder + 1] = c end end
  table.sort(porder, function(a, b)
    if a.d ~= b.d then return a.d < b.d end
    if a.x ~= b.x then return a.x < b.x end
    return a.z < b.z
  end)
  for i, c in ipairs(porder) do c.rank = i end
  local allRoute = {}
  for x = 1, N do
    local z0, z1, dz = 0, N - 1, 1
    if x % 2 == 0 then z0, z1, dz = N - 1, 0, -1 end
    for z = z0, z1, dz do allRoute[#allRoute + 1] = { x = x, z = z, key = x .. "," .. z, t = ((x + z) % 2 == 1) and "P" or "X" } end
  end
  local function neighbors(c)
    local t = {}
    for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local n = byKey[(c.x + d[1]) .. "," .. (c.z + d[2])]
      if n then t[#t + 1] = n end
    end
    return t
  end
  return { N = N, cells = cells, byKey = byKey, route = route, porder = porder, neighbors = neighbors,
    maxP = #porder, allRoute = allRoute, nX = #cells - #porder }
end

return L
