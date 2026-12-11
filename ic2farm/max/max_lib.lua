-- max_lib.lua : библиотека робота IC2 3x3 «MAX» (на основе crops_lib.lua из ic2crops 2.0.1): движение, инвентарь, геоанализатор, состояние.
-- OpenComputers 1.7.10, Lua 5.2. Работает только с компонентами ВНУТРИ робота (робот не видит внешние компоненты).
local component = require("component")
local computer = require("computer")
local sides = require("sides")
local event = require("event")
local serialization = require("serialization")
-- запись на диск не удалась (диск полон): сообщить пульту ic2farm (FARM_DISKFULL), если он есть
local function diskFail(p) if FARM_DISKFULL then pcall(FARM_DISKFULL, p) end end

local L = {}
L.HOME = FARM_HOME or "/home/farm"
L.DIR = FARM_DIR or (L.HOME .. "/data/max3")
L.STATE = L.DIR .. "/max_state.dat"
L.LOG = L.DIR .. "/max.log"
L.POS = FARM_POS or (L.HOME .. "/pos.dat")
L.VERSION = "1.2.0"

local function loadMod(name)
  local fn, err = loadfile(L.HOME .. "/" .. name .. ".lua")
  if not fn then
    fn, err = loadfile(name .. ".lua")
  end
  if not fn then error("не загрузился " .. name .. ".lua: " .. tostring(err), 0) end
  return fn()
end
L.loadMod = loadMod
L.D = loadMod("crops_data")

---------------------------------------------------------------- компоненты
function L.has(name) return component.isAvailable(name) end
function L.need()
  local miss = {}
  for _, n in ipairs({ "robot", "inventory_controller", "geolyzer" }) do
    if not L.has(n) then miss[#miss + 1] = n end
  end
  if #miss > 0 then
    return false, "нет компонентов: " .. table.concat(miss, ", ") ..
      " (robot = это должен быть робот; inventory_controller = Улучшение «Контроллер инвентаря»; geolyzer = Геоанализатор как улучшение робота)"
  end
  -- 1.2.0: кэш описаний слотов (как в auto_lib). getStackInInternalSlot и select стоят 1 тик каждый: без кэша
  -- одно «сорвать» (снимок + сравнение инвентаря) занимало ~3 с. Описание слота верно, пока не изменилось число
  -- предметов (robot.count — мгновенный) и пока с выбранным слотом ничего не делали.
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
  L.selC = nil
  L.slotCache = {}
  L.invSize = nil
  return true
end
L.slotCache = {}
-- что-то сделали с выбранным слотом (и слотом extra): забыть их описание. Выбранный неизвестен — забыть всё.
function L.touch(extra)
  if L.selC then L.slotCache[L.selC] = nil else L.slotCache = {} end
  if extra then L.slotCache[extra] = nil end
end
function L.forgetInv() L.slotCache = {}; L.selC = nil end

---------------------------------------------------------------- журнал / время
L.quiet = false
function L.now() return computer.uptime() end
function L.minutes(sec) return math.floor((sec or 0) / 6 + 0.5) / 10 end
function L.log(msg)
  msg = tostring(msg)
  if not L.quiet then print(msg) end
  local ok = pcall(function()
    local fs = require("filesystem")
    if fs.exists(L.LOG) and fs.size(L.LOG) > 65536 then
      pcall(fs.remove, L.LOG .. ".old"); pcall(fs.rename, L.LOG, L.LOG .. ".old")
    end
    local f = io.open(L.LOG, "a")
    if f then local w = f:write(string.format("[%8.0f] %s\n", computer.uptime(), msg)); f:close(); if not w then diskFail(L.LOG) end else diskFail(L.LOG) end
  end)
  return ok
end

-- сон с проверкой клавиши Q (без регистрации слушателей: только event.pull)
L.stopRequested = false
function L.sleep(sec)
  local deadline = computer.uptime() + (sec or 0)
  repeat
    local left = deadline - computer.uptime()
    local ev, _, ch = event.pull(math.max(0.05, math.min(left, 1)), "key_down")
    if ev == "key_down" and (ch == 113 or ch == 81) then
      L.stopRequested = true
      print("Q: остановлюсь после текущего обхода.")
    end
  until computer.uptime() >= deadline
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
-- состояние; если основной файл пропал/битый (сбой во время записи) — берём .tmp
function L.loadState()
  return readTable(L.STATE) or readTable(L.STATE .. ".tmp") or {}
end
function L.saveState(st)
  local ok, s = pcall(serialization.serialize, st)
  if not ok then L.log("не сохранить состояние: " .. tostring(s)); return false end
  local tmp = L.STATE .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then diskFail(tmp); return false end
  local wok = f:write(s); f:close()
  if not wok then diskFail(tmp); L.log("не записать состояние (диск полон?)"); return false end
  local fs = require("filesystem")
  pcall(fs.remove, L.STATE)
  if not fs.rename(tmp, L.STATE) then
    local g = io.open(L.STATE, "w"); if g then g:write(s); g:close() end
  end
  return true
end

---------------------------------------------------------------- движение
-- координаты: x вперёд от дома (на восток, если дом смотрит на восток), z вправо. facing 0=+x 1=+z 2=-x 3=-z
L.pos = { x = 0, z = 0, f = 0 }
-- позиция пишется в маленький файл после КАЖДОГО шага/поворота: после рестарта сервера робот знает, где он
function L.savePos()
  local f = io.open(L.POS, "w")
  if f then local w = f:write(string.format("%d %d %d", L.pos.x, L.pos.z, L.pos.f)); f:close(); if not w then diskFail(L.POS) end else diskFail(L.POS) end
end
function L.loadPos()
  local f = io.open(L.POS, "r")
  if not f then return false end
  local s = f:read("*a") or ""; f:close()
  local x, z, fc = s:match("(%-?%d+)%s+(%-?%d+)%s+(%d+)")
  if not x then return false end
  L.pos.x, L.pos.z, L.pos.f = tonumber(x), tonumber(z), tonumber(fc) % 4
  return true
end
local function turnTo(f)
  local d = (f - L.pos.f) % 4
  if d == 1 then L.R.turnRight()
  elseif d == 2 then L.R.turnAround()
  elseif d == 3 then L.R.turnLeft() end
  if d ~= 0 then L.pos.f = f; L.savePos() end
end
L.blockWait = 120   -- сколько секунд ждать, если путь занят (игрок, моб, блок)
local function step()
  local i = 0
  local t0 = computer.uptime()
  while true do
    i = i + 1
    local ok, why = L.R.forward()
    if ok then
      if L.pos.f == 0 then L.pos.x = L.pos.x + 1
      elseif L.pos.f == 1 then L.pos.z = L.pos.z + 1
      elseif L.pos.f == 2 then L.pos.x = L.pos.x - 1
      else L.pos.z = L.pos.z - 1 end
      L.savePos()
      return true
    end
    if computer.uptime() - t0 > L.blockWait then break end
    if i == 1 or i % 15 == 0 then L.log("!! Путь занят (" .. tostring(why) .. ") у клетки " .. L.pos.x .. "," .. L.pos.z .. " — жду. Убери блок/моба над полем.") end
    L.sleep(1)
  end
  error("робот не может пройти в " .. L.pos.x .. "," .. L.pos.z .. " (что-то стоит на высоте робота)", 0)
end
function L.go(x, z)
  if L.pos.x ~= x then
    turnTo(x > L.pos.x and 0 or 2)
    while L.pos.x ~= x do step() end
  end
  if L.pos.z ~= z then
    turnTo(z > L.pos.z and 1 or 3)
    while L.pos.z ~= z do step() end
  end
end
function L.goP(p) L.go(p[1], p[2]) end
function L.faceHome() turnTo(0) end

---------------------------------------------------------------- инвентарь робота
local function lower(s) return L.D.lower(s) end
L.kinds = {
  stick   = function(n, l) return n == "ic2:blockcrop" or n:find("cropstick") ~= nil or l:find("crop stick") ~= nil or l:find("палк") ~= nil end,
  bag     = function(n, l) return n:find("cropseed") ~= nil end,
  weedex  = function(n, l) return n:find("weedex") ~= nil or n:find("weed_ex") ~= nil or l:find("weed%-ex") ~= nil end,
  fert    = function(n, l) return n:find("fertilizer") ~= nil or l:find("удобр") ~= nil end,
  hydr    = function(n, l) return n:find("hydrant") ~= nil or n:find("hydration") ~= nil or l:find("гидрат") ~= nil end,
  trowel  = function(n, l) return n:find("trowel") ~= nil or l:find("тяпк") ~= nil or l:find("trowel") ~= nil end,
  hoe     = function(n, l) return n:find("_hoe") ~= nil or n:find("hoe$") ~= nil or l:find("%f[%a]hoe%f[%A]") ~= nil or l:find("мотыг") ~= nil end,
}
function L.kindOf(st)
  if not st then return nil end
  local n, l = lower(st.name), lower(st.label)
  for _, k in ipairs({ "bag", "stick", "weedex", "fert", "hydr", "trowel", "hoe" }) do
    if L.kinds[k](n, l) then return k end
  end
  return "other"
end
function L.size()
  if not L.invSize then L.invSize = L.R.inventorySize() end
  return L.invSize
end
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
function L.bagSlots()
  local t = {}
  for s = 1, L.size() do
    local st = L.stack(s)
    if st and L.kindOf(st) == "bag" then t[s] = st end
  end
  return t
end
function L.snapshot()
  local t = {}
  for s = 1, L.size() do
    local st = L.stack(s)
    t[s] = st and { name = st.name, label = st.label, size = st.size } or false
  end
  return t
end
-- что прибавилось в инвентаре после действия: { {slot, name, label, add} }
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

-- вернуть предмет из «руки» в слот. Если в слот успел упасть дроп (робот кладёт подобранное
-- начиная с выбранного слота), сначала переложить дроп в свободный слот, иначе он уйдёт в «руку».
function L.unequipSafe(slot)
  L.R.select(slot)
  if L.R.count(slot) > 0 then
    for s = L.size(), 1, -1 do
      if s ~= slot and L.R.count(s) == 0 then L.R.transferTo(s); break end
    end
  end
  L.IC.equip()
end

-- выполнить действие предметом: взять в «руку» (слот инструмента), сделать, вернуть
function L.withItem(slot, fn)
  local prev = L.R.select()
  L.R.select(slot)
  local okEq = L.IC.equip()
  if not okEq then L.R.select(prev); return false, "equip" end
  local ok, a, b = pcall(fn)
  L.unequipSafe(slot)
  L.R.select(prev)
  if not ok then error(a, 0) end
  return a, b
end

---------------------------------------------------------------- сканирование клетки под роботом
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
L.cropKeysSeen = false
function L.isCropBlock(name)
  local n = lower(name)
  return n:find("crop") ~= nil and n:find("seed") == nil
end
function L.scan(side)
  local ok, r, err = pcall(L.GEO.analyze, side or sides.down)
  if not ok or not r then return { kind = "unknown", err = tostring(ok and err or r) } end
  local name = tostring(r.name or "")
  if name == "" or name == "minecraft:air" or name:lower():find("air$") then return { kind = "air", raw = r } end
  if not L.isCropBlock(name) then return { kind = "other", block = name, raw = r } end
  local cn = pick(r, NAME_KEYS)
  if cn == nil then
    -- полный режим: пустая палка (crop:* нет). резервный: неизвестно что
    return { kind = "stick", block = name, raw = r }
  end
  L.cropKeysSeen = true
  local id = L.D.id(cn)
  local s = {
    kind = (id == "weed") and "weed" or "crop", id = id, rawName = cn, block = name, raw = r,
    gr = tonumber(pick(r, GR_KEYS)), ga = tonumber(pick(r, GA_KEYS)), re = tonumber(pick(r, RE_KEYS)),
    size = tonumber(pick(r, { "crop:size", "crop_size" })), maxSize = tonumber(pick(r, { "crop:maxSize", "crop_maxSize", "crop:maxsize" })),
    fert = tonumber(pick(r, { "crop:fertilizer", "crop:nutrientStorage" })),
    hydr = tonumber(pick(r, { "crop:hydration", "crop:hydrationStorage" })),
    weedex = tonumber(pick(r, { "crop:weedex", "crop:weedExStorage" })),
  }
  return s
end
-- все ли нужные статы есть в ответе
function L.statsReadable(s)
  return s and s.kind ~= nil and s.id ~= nil and s.gr ~= nil and s.ga ~= nil and s.re ~= nil
end

---------------------------------------------------------------- действия с грядкой под роботом
function L.collect()
  for _ = 1, 8 do
    if not L.R.suckDown() then break end
  end
end
-- палка для культур: на воздух (над грядкой) — robot.placeDown (как ПКМ по верху грядки);
-- по уже стоящей одиночной палке — useDown палками в «руке» (делает двойную палку)
-- known = "air"/"stick": что под роботом, уже известно (без лишнего сканирования)
function L.placeStick(known)
  local slot = L.find("stick")
  if not slot then return false, "нет палок для культур" end
  local kind = known or L.scan().kind
  if kind == "air" then
    local prev = L.R.select()
    L.R.select(slot)
    local ok, why = L.R.placeDown(sides.down)   -- сторона явно: без неё OC пробует и боковые грани (соседние клетки)
    L.R.select(prev)
    return ok, why
  end
  return L.withItem(slot, function() return L.R.useDown(sides.down) end)
end
-- двойная палка (кроссбридер). На воздухе: ставит палку и сразу превращает в двойную.
function L.placeDouble(known)
  local kind = known or L.scan().kind
  if kind == "air" then
    local ok, why = L.placeStick("air")
    if not ok then return false, why end
  elseif kind ~= "stick" then
    return false, "клетка занята: " .. tostring(kind)
  end
  L.placeStick("stick") -- по одиночной палке: станет двойной; по двойной: ничего не происходит
  L.placeStick("stick") -- повтор на случай, если предыдущий клик потерялся (лаг)
  return true
end
-- мягкий блок на уровне палок (трава, цветы): его можно просто срезать
local SOFT = { "tallgrass", "double_plant", "flower", "fern", "deadbush", "sapling", "mushroom", "snow_layer", "vine", "web", "reeds" }
function L.isSoft(name)
  local n = lower(tostring(name or ""))
  for _, k in ipairs(SOFT) do if n:find(k, 1, true) then return true end end
  return false
end
-- вспахать мотыгой: робот на высоте 2, под ним (h=1) пусто, ниже — дёрн/земля. Луч «use» проходит пустую
-- клетку и достаёт до земли. Сразу после — палка (иначе пашня снова станет землёй). nil, "нет мотыги" — мотыги нет.
function L.till()
  local slot = L.find("hoe")
  if not slot then return nil, "нет мотыги" end
  local ok = L.withItem(slot, function() return L.R.useDown(sides.down) end)
  return ok and true or false
end
function L.applyItem(kind)
  local slot = L.find(kind)
  if not slot then return false end
  return L.withItem(slot, function() return L.R.useDown(sides.down) end)
end
function L.plant(slot)
  return L.withItem(slot, function() return L.R.useDown(sides.down) end)
end
-- ЛКМ: снять растение (выпадают мешки семян с шансом) + ломается палка. Возвращает прибавку в инвентаре.
function L.swing()
  local before = L.snapshot()
  L.R.swingDown()
  L.collect()
  return L.diff(before)
end
-- ПКМ пустой рукой: собрать урожай, не ломая растение
function L.harvest()
  local before = L.snapshot()
  local prev = L.R.select()
  local empty
  for s = L.size(), 1, -1 do if L.R.count(s) == 0 then empty = s break end end
  if not empty then return {} end
  L.R.select(empty)
  L.IC.equip() -- в руке ничего (если в руке что-то было, оно ушло в пустой слот)
  L.R.useDown(sides.down)
  L.unequipSafe(empty)
  L.R.select(prev)
  L.collect()
  return L.diff(before)
end
-- резервный режим: тяпка (Weeding Trowel) убирает только сорняк и даёт предмет «Сорняк».
-- Возвращает true, если под роботом был сорняк (он уже убран, палка осталась), nil — нет тяпки.
function L.trowelCheck()
  local slot = L.find("trowel")
  if not slot then return nil end
  local before = L.snapshot()
  L.withItem(slot, function() return L.R.useDown(sides.down) end)
  L.collect()
  local diff = L.diff(before)
  for _, d in ipairs(diff) do
    local n = lower(d.name) .. " " .. lower(d.label)
    if (n:find("weed") or n:find("сорняк")) and not n:find("weedex") and not n:find("weed%-ex") then return true, diff end
  end
  -- если растение было зрелым, ПКМ тяпкой мог собрать урожай: вернём прибавку для определения вида
  return false, diff
end

function L.removeWeed(keepStick)
  local slot = L.find("trowel")
  if slot then
    L.withItem(slot, function() return L.R.useDown(sides.down) end)
    L.collect()
    local s = L.scan()
    if s.kind ~= "weed" then return true end
  end
  L.swing()
  if keepStick then L.placeStick() end
  return true
end

---------------------------------------------------------------- энергия
function L.energyFrac() return computer.energy() / math.max(1, computer.maxEnergy()) end

---------------------------------------------------------------- сундуки (сундук стоит ПОД роботом)
function L.chestSize()
  local n = L.IC.getInventorySize(sides.down)
  return n
end
-- положить слоты, для которых filter(st, slot) == true; onMoved(slot, st) — только если сундук принял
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
-- взять из сундука подходящие предметы (до limit стаков); возвращает список {slot=robotSlot, chestSlot, st}
function L.takeFrom(filter, limit)
  local n = L.chestSize()
  if not n then return {}, "под роботом нет сундука" end
  local got = {}
  for cs = 1, n do
    if limit and #got >= limit then break end
    local st = L.IC.getStackInSlot(sides.down, cs)
    if st and filter(st, cs) then
      local before = L.snapshot()
      local prev = L.R.select()
      local free
      for s = 1, L.size() do if L.R.count(s) == 0 then free = s break end end
      if not free then break end
      L.R.select(free)
      L.IC.suckFromSlot(sides.down, cs)
      L.R.select(prev)
      for _, d in ipairs(L.diff(before)) do got[#got + 1] = { slot = d.slot, chestSlot = cs, st = st } end
    end
    if cs % 8 == 0 then os.sleep(0) end
  end
  return got
end
function L.listChest()
  local n = L.chestSize()
  if not n then return nil end
  local t = {}
  for cs = 1, n do
    local st = L.IC.getStackInSlot(sides.down, cs)
    if st then t[#t + 1] = { slot = cs, st = st } end
    if cs % 16 == 0 then os.sleep(0) end
  end
  return t
end

---------------------------------------------------------------- экран
-- крупные буквы 5×5 для «СЕМЕЧКО ГОТОВО»
local BIG = {
  ["С"] = { " ████", "█    ", "█    ", "█    ", " ████" },
  ["Е"] = { "█████", "█    ", "████ ", "█    ", "█████" },
  ["М"] = { "█   █", "██ ██", "█ █ █", "█   █", "█   █" },
  ["Ч"] = { "█   █", "█   █", " ████", "    █", "    █" },
  ["К"] = { "█   █", "█  █ ", "███  ", "█  █ ", "█   █" },
  ["О"] = { " ███ ", "█   █", "█   █", "█   █", " ███ " },
  ["Г"] = { "█████", "█    ", "█    ", "█    ", "█    " },
  ["Т"] = { "█████", "  █  ", "  █  ", "  █  ", "  █  " },
  ["В"] = { "████ ", "█   █", "████ ", "█   █", "████ " },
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
function L.bigText(words)
  local ok, term = pcall(require, "term")
  if ok and term and term.clear then pcall(term.clear) end
  for _, w in ipairs(words) do
    for _, line in ipairs(L.bigLines(w)) do print(line) end
    print("")
  end
end
-- важное сообщение: на экран сразу, в журнал не чаще раза в every секунд (по ключу)
L.alerts = {}
function L.alert(key, msg, every)
  local now = computer.uptime()
  local last = L.alerts[key]
  if last and now - last < (every or 300) then return end
  L.alerts[key] = now
  L.log("!! " .. msg)
end

---------------------------------------------------------------- поле
function L.buildField(cfg)
  local N = math.max(3, math.floor(tonumber(cfg.fieldSize) or 9))
  if N % 2 == 0 then N = N + 1 end
  local cx, cz = (N + 1) / 2, (N - 1) / 2
  local skip = {}
  for _, s in ipairs(cfg.skip or {}) do
    if s == "center" then skip[cx .. "," .. cz] = true
    elseif type(s) == "table" then skip[tostring(s.x or s[1]) .. "," .. tostring(s.z or s[2])] = true end
  end
  local cells, byKey = {}, {}
  for x = 1, N do
    for z = 0, N - 1 do
      local key = x .. "," .. z
      if not skip[key] then
        local t = ((x + z) % 2 == 1) and "P" or "X" -- угол (1,0) = родитель
        local c = { x = x, z = z, key = key, t = t, d = math.abs(x - cx) + math.abs(z - cz) }
        cells[#cells + 1] = c
        byKey[key] = c
      end
    end
  end
  -- маршрут змейкой
  local route = {}
  for x = 1, N do
    local zs = {}
    for z = 0, N - 1 do zs[#zs + 1] = z end
    if x % 2 == 0 then
      local r = {}
      for i = #zs, 1, -1 do r[#r + 1] = zs[i] end
      zs = r
    end
    for _, z in ipairs(zs) do
      local c = byKey[x .. "," .. z]
      if c then route[#route + 1] = c end
    end
  end
  -- порядок посадки родителей: от центра (при равном расстоянии — по x, потом по z, числами)
  local porder = {}
  for _, c in ipairs(cells) do if c.t == "P" then porder[#porder + 1] = c end end
  table.sort(porder, function(a, b)
    if a.d ~= b.d then return a.d < b.d end
    if a.x ~= b.x then return a.x < b.x end
    return a.z < b.z
  end)
  for i, c in ipairs(porder) do c.rank = i end
  -- сколько Р-клеток занимать: maxParents = 0 / nil / "all" -> все
  local mp = tonumber(cfg.maxParents)
  if not mp or mp <= 0 or mp > #porder then mp = #porder end
  local function neighbors(c)
    local t = {}
    for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local n = byKey[(c.x + d[1]) .. "," .. (c.z + d[2])]
      if n then t[#t + 1] = n end
    end
    return t
  end
  return { N = N, cells = cells, byKey = byKey, route = route, porder = porder, neighbors = neighbors, maxP = mp }
end

return L
