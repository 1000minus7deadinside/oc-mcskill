-- bot_lib.lua : общая библиотека для breeder.lua и multiplier.lua
-- OpenComputers 1.7.10 / OpenOS. Робот с апгрейдами: Inventory Controller, Inventory x2, Crafting (только breeder).
local component     = require("component")
local computer      = require("computer")
local sides         = require("sides")
local serialization = require("serialization")
local filesystem    = require("filesystem")
local event         = require("event")

local L = {}

---------------------------------------------------------------- компоненты
if not component.isAvailable("robot") then
  error("Эту программу нужно запускать на РОБОТЕ (component.robot не найден)")
end
L.r   = component.robot
L.inv = component.isAvailable("inventory_controller") and component.inventory_controller or nil
L.crafting = component.isAvailable("crafting") and component.crafting or nil
if not L.inv then error("Нет Inventory Controller Upgrade в роботе") end

L.cfg = nil          -- заполняется L.init(cfg)
L.dir = "/home/botany"

---------------------------------------------------------------- время и лог
-- os.time() в OC = игровые секунды (1 тик = 3.6 игровых сек). /72 = реальные секунды при 20 TPS.
function L.now() return os.time() / 72 end

local logFile = nil
function L.log(fmt, ...)
  local ok, msg = pcall(string.format, fmt, ...)
  if not ok then msg = tostring(fmt) end
  local line = string.format("[%8.0f] %s", L.now(), msg)
  print(line)
  local path = L.dir .. "/" .. (L.cfg and L.cfg.name or "bot") .. ".log"
  if filesystem.exists(path) and filesystem.size(path) > 60000 then
    filesystem.remove(path .. ".old"); filesystem.rename(path, path .. ".old")
  end
  local f = io.open(path, "a")
  if f then f:write(line .. "\n"); f:close() end
end

-- то же, что L.log, но не чаще раза в interval секунд для одного key (чтобы не забивать лог)
local warned = {}
function L.warn(key, interval, fmt, ...)
  local t = L.now()
  if warned[key] and t - warned[key] < interval then return end
  warned[key] = t
  L.log(fmt, ...)
end

---------------------------------------------------------------- сохранение
function L.save(name, tbl)
  local tmp = L.dir .. "/" .. name .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  f:write(serialization.serialize(tbl)); f:close()
  local dst = L.dir .. "/" .. name
  if filesystem.exists(dst) then filesystem.remove(dst) end
  filesystem.rename(tmp, dst)
  return true
end

function L.load(name)
  local f = io.open(L.dir .. "/" .. name, "r")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  local ok, t = pcall(serialization.unserialize, s)
  if ok and type(t) == "table" then return t end
  return nil
end

function L.init(cfg)
  L.cfg = cfg
  if not filesystem.exists(L.dir) then filesystem.makeDirectory(L.dir) end
  local p = L.load(cfg.name .. ".pos")
  L.pos = p or { x = 0, f = 0 }   -- f: 0=+x (вдоль дорожки), 1=вправо(+z, к грядке), 2=-x, 3=влево
  L.invSize = L.r.inventorySize()
  if L.invSize < 16 then error("Нужно минимум 16 слотов (1-2 Inventory Upgrade)") end
end

local function savePos() L.save(L.cfg.name .. ".pos", L.pos) end
function L.setHome() L.pos = { x = 0, f = 0 }; savePos() end

---------------------------------------------------------------- движение
function L.turnTo(f)
  local d = (f - L.pos.f) % 4
  if d == 1 then L.r.turn(true)
  elseif d == 2 then L.r.turn(true); L.r.turn(true)
  elseif d == 3 then L.r.turn(false) end
  L.pos.f = f
  savePos()
end

-- шаг вперёд с повторами (игрок/моб на пути)
local function stepForward()
  for try = 1, 30 do
    local ok, why = L.r.move(sides.front)
    if ok then return true end
    if try == 1 then L.log("Путь занят (%s), жду...", tostring(why)) end
    os.sleep(1)
  end
  error("Не могу пройти: дорожка заблокирована на x=" .. L.pos.x)
end

function L.moveTo(x)
  if x == L.pos.x then return end
  L.turnTo(x > L.pos.x and 0 or 2)
  local step = (x > L.pos.x) and 1 or -1
  while L.pos.x ~= x do
    stepForward()
    L.pos.x = L.pos.x + step
    savePos()
  end
end

-- повернуться к грядке (она справа от дорожки, если смотреть с базы)
function L.faceBed() L.turnTo(L.cfg.bedSide == "left" and 3 or 1) end

---------------------------------------------------------------- энергия
function L.energyFrac() return computer.energy() / computer.maxEnergy() end

function L.chargeIfNeeded(force)
  if not force and L.energyFrac() > L.cfg.energyLow then return end
  local c = L.cfg.charger
  L.log("Энергия %.0f%%, еду заряжаться", L.energyFrac() * 100)
  L.moveTo(c.x)
  local t0 = L.now()
  while L.energyFrac() < L.cfg.energyFull do
    os.sleep(5)
    if L.now() - t0 > 600 and L.energyFrac() < L.cfg.energyLow then
      L.log("ВНИМАНИЕ: за 10 минут не зарядился. Проверь зарядник и редстоун-сигнал на нём!")
      t0 = L.now()
    end
  end
end

---------------------------------------------------------------- сундуки базы
-- cfg.chests[name] = {x=..., side="up"|"down"|"left"|"right"|"back"}
-- Переходит к сундуку и возвращает side для inventory_controller (front/up/down)
function L.goChest(name)
  local c = L.cfg.chests[name]
  if not c then error("В конфиге нет сундука " .. name) end
  L.moveTo(c.x)
  if c.side == "up" then return sides.up end
  if c.side == "down" then return sides.down end
  local map = { right = 1, back = 2, left = 3, front = 0 }
  L.turnTo(map[c.side])
  return sides.front
end

---------------------------------------------------------------- внутренний инвентарь
-- Слоты 1,2,3,5,6,7,9,10,11 = сетка крафта (держим пустыми). Слот 4 = костная мука.
L.GRID = { [1]=true,[2]=true,[3]=true,[5]=true,[6]=true,[7]=true,[9]=true,[10]=true,[11]=true }
L.BONE_SLOT = 4
function L.isStorageSlot(s) return not L.GRID[s] and s ~= L.BONE_SLOT end

function L.freeSlot()
  for s = 1, L.invSize do
    if L.isStorageSlot(s) and L.r.count(s) == 0 then return s end
  end
  return nil
end

function L.freeSlots()
  local n = 0
  for s = 1, L.invSize do if L.isStorageSlot(s) and L.r.count(s) == 0 then n = n + 1 end end
  return n
end

function L.stackInfo(slot)
  if L.r.count(slot) == 0 then return nil end
  return L.inv.getStackInInternalSlot(slot)
end

-- хук: вызывается при каждом переносе предмета между слотами робота (breeder обновляет свою таблицу)
L.moveHook = function(from, to) end

-- переложить всё из сетки крафта (кроме keep) в свободные слоты хранения
function L.clearGrid(keep)
  for s in pairs(L.GRID) do
    if s ~= keep and L.r.count(s) > 0 then
      local d = L.freeSlot()
      if not d then return false end
      L.r.select(s); L.r.transferTo(d); L.moveHook(s, d)
    end
  end
  return true
end

-- вынести новые предметы из сетки; возвращает обновлённый список слотов
function L.evacuateGrid(slots)
  local out = {}
  for _, s in ipairs(slots) do
    if L.GRID[s] or s == L.BONE_SLOT then
      local d = L.freeSlot()
      if d then L.r.select(s); L.r.transferTo(d); L.moveHook(s, d); out[#out + 1] = d
      else out[#out + 1] = s end
    else
      out[#out + 1] = s
    end
  end
  return out
end

---------------------------------------------------------------- распознавание цветка
-- ЕДИНСТВЕННОЕ место, где читаются поля стека. Если на сервере поля называются иначе,
-- правь только эту функцию (см. README, шаг "Тест 2").
-- Возвращает: {kind="botany"|"vanilla"|"pigment"|"other", sp="TULIP", col=idx|nil, name=..., label=...}
function L.identify(st, D)
  if not st then return nil end
  local res = { kind = "other", name = st.name, label = st.label, dmg = st.damage, size = st.size }
  local ind = st.individual
  if type(ind) == "table" and type(ind.ident) == "string" then
    -- ident = "botany.flowers.species.tulip"
    local key = ind.ident:match("species%.([%w_%-]+)$")
    if key then
      res.kind = "botany"
      res.sp = key:upper():gsub("%-", "_")
      if res.sp == "FORGET_ME_NOTS" then res.sp = "FORGET" end
      -- признак ростка: в label есть "Росток"/"Germling" или имя предмета содержит seed
      local lab = (st.label or ""):lower()
      res.germ = (st.name and st.name:lower():find("seed") ~= nil) or lab:find("germling") ~= nil or (st.label or ""):find("Росток") ~= nil
      res.pollen = (st.name and st.name:lower():find("pollen") ~= nil) or false
      return res
    end
  end
  local v = st.name and D.vanilla[st.name .. ":" .. tostring(st.damage)]
  if v then
    res.kind = "vanilla"; res.sp = v[1]; res.col = v[2]
    return res
  end
  if st.name and st.name:lower():find("pigment") then
    res.kind = "pigment"; res.col = st.damage
    return res
  end
  return res
end

function L.identifySlot(slot, D) return L.identify(L.stackInfo(slot), D) end

-- Скрафтить пигмент из цветка в слоте src. Возвращает индекс цвета (0-based) или nil.
-- Пигмент получается только из ЦВЕТКА с возрастом >=1 (PigmentRecipe.java), из ростка — нет.
function L.pigmentColor(src, D)
  if not L.crafting then return nil end
  if not L.clearGrid(src) then return nil end
  if src ~= 1 then
    if L.r.count(1) > 0 then return nil end
    L.r.select(src)
    if not L.r.transferTo(1, 1) then return nil end
  end
  -- в сетке должен остаться ровно один предмет
  for g in pairs(L.GRID) do if g ~= 1 and L.r.count(g) > 0 then return nil end end
  local out = L.freeSlot()
  if not out then L.r.select(1); L.r.transferTo(src); return nil end
  L.r.select(out)
  local ok = L.crafting.craft(1)
  if not ok or L.r.count(1) > 0 then
    -- не скрафтилось (росток, возраст 0, или не тот предмет) -> вернуть на место
    if L.r.count(1) > 0 then
      L.r.select(1)
      if src ~= 1 then L.r.transferTo(src) else local d = L.freeSlot(); if d then L.r.transferTo(d); L.moveHook(1, d) end end
    end
    return nil
  end
  for s = 1, L.invSize do
    local info = L.identifySlot(s, D)
    if info and info.kind == "pigment" and s ~= L.BONE_SLOT then
      if L.GRID[s] then local d = L.freeSlot(); if d then L.r.select(s); L.r.transferTo(d); s = d end end
      return info.col, s
    end
  end
  return nil
end

---------------------------------------------------------------- действия с грядкой (робот смотрит на клетку)
-- что перед роботом: "air" | "weed" (заменяемый: сорняк/мёртвый цветок) | "flower" | "solid"
function L.look()
  local blocked, what = L.r.detect(sides.front)
  if what == "air" then return "air" end
  if what == "replaceable" then return "weed" end
  if what == "solid" or what == "entity" then
    if what == "entity" then return "entity" end
    -- некоторые блоки цветка могут считаться solid; считаем цветком (см. README, Тест 3)
    return L.cfg.solidIsFlower and "flower" or "solid"
  end
  return "flower"     -- "passable"
end

function L.clearWeed()
  L.r.swing(sides.front)
end

-- посадить предмет из слота slot перед роботом (на почву под этой клеткой)
function L.plantFrom(slot)
  if L.r.count(slot) == 0 then return false end
  L.r.select(slot)
  local ok = L.r.place(sides.front)
  return ok and true or false
end

-- костная мука на цветок перед роботом (n раз). Мука лежит в L.BONE_SLOT
function L.bonemeal(n)
  if L.r.count(L.BONE_SLOT) == 0 then return false end
  L.r.select(L.BONE_SLOT)
  L.inv.equip()                 -- мука в руку, ножницы в слот 4
  for i = 1, n do
    L.r.use(sides.front)
    os.sleep(0.1)
  end
  L.r.select(L.BONE_SLOT)
  L.inv.equip()                 -- обратно: ножницы в руку, мука в слот 4
  return true
end

local function counts()
  local c = {}
  for s = 1, L.invSize do c[s] = L.r.count(s) end
  return c
end
local function diff(before)
  local new = {}
  for s = 1, L.invSize do
    if L.r.count(s) > before[s] then new[#new + 1] = s end
  end
  return new
end

-- Ножницы (в слоте инструмента) по цветку перед роботом. Botany даёт черенок (копию генома, возраст 0),
-- только если возраст цветка > 1 (TileEntityFlower.onShear). Возвращает список новых слотов.
function L.shear()
  local before = counts()
  L.r.select(L.freeSlot() or 12)
  L.r.use(sides.front)
  os.sleep(0.6)                -- у выпавшего черенка задержка подбора 10 тиков
  L.r.suck(sides.front)
  return diff(before)
end

-- Сломать то, что перед роботом, и подобрать дроп. Возвращает список новых слотов.
function L.breakFront()
  local before = counts()
  L.r.select(L.freeSlot() or 12)
  L.r.swing(sides.front)
  os.sleep(0.25)
  L.r.suck(sides.front)
  return diff(before)
end

---------------------------------------------------------------- поиск в сундуке
-- вызывает fn(slot, info) для каждого непустого слота сундука перед side
function L.scanChest(side, D, fn)
  local n = L.inv.getInventorySize(side) or 0
  for s = 1, n do
    local st = L.inv.getStackInSlot(side, s)
    if st then fn(s, L.identify(st, D), st) end
    if s % 16 == 0 then os.sleep(0) end
  end
  return n
end

-- положить слот робота в сундук; возвращает true если всё ушло
function L.dropSlot(side, slot)
  L.r.select(slot)
  L.r.drop(side)
  return L.r.count(slot) == 0
end

-- положить в конкретный слот сундука
function L.dropToSlot(side, slot, chestSlot)
  L.r.select(slot)
  return L.inv.dropIntoSlot(side, chestSlot) and L.r.count(slot) == 0
end

-- взять 1 предмет из слота сундука в свободный слот робота
function L.takeOne(side, chestSlot)
  local d = L.freeSlot()
  if not d then return nil end
  L.r.select(d)
  if L.inv.suckFromSlot(side, chestSlot, 1) then return d end
  return nil
end

---------------------------------------------------------------- допуски
-- cond = "N1" (pH: A/N/K, влажность 0/1/2), te = температура биома (2..5)
local PHI = { A = 0, N = 1, K = 2 }
function L.parseCond(c) return PHI[c:sub(1, 1)], tonumber(c:sub(2, 2)) end
function L.tolerates(D, sp, cond, te)
  local s = D.species[sp]; if not s then return false end
  local ph, mo = L.parseCond(cond)
  return ph >= s.ph[1] and ph <= s.ph[2] and mo >= s.mo[1] and mo <= s.mo[2]
     and te >= s.te[1] and te <= s.te[2]
end

-- ожидаемое время жизни (сек) цветка от возраста a0: (L+1-a0)/sqrt(2/L) случайных тиков по ~68 c
function L.lifeSeconds(D, sp, a0)
  local s = D.species[sp]; if not s then return 600 end
  local ageChance = math.sqrt(2 / s.life)
  return math.max(1, s.life + 1 - (a0 or 0)) / ageChance * 68.3
end

function L.colorName(D, idx)
  if not idx then return "?" end
  return D.colorsRu[idx + 1] or D.colors[idx + 1] or tostring(idx)
end

return L
