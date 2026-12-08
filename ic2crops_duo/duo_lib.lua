-- duo_lib.lua : общая библиотека ДВУХ роботов IC2-кропов (СЕМЕНА + ПОМОЩНИК): движение (с высотой),
-- инвентарь, действия с грядкой, сканирование, состояние, беспроводная связь, крупный экран.
-- OpenComputers 1.7.10, Lua 5.2. Работает только с компонентами ВНУТРИ робота.
local component = require("component")
local computer = require("computer")
local sides = require("sides")
local event = require("event")
local serialization = require("serialization")

local L = {}
L.DIR = "/home/duo"
L.STATE = L.DIR .. "/duo_state.dat"
L.LOG = L.DIR .. "/duo.log"
L.POS = L.DIR .. "/duo_pos.dat"
L.ROLEFILE = L.DIR .. "/role.txt"
L.VERSION = "duo 1.0"
-- роль робота: "seed" (СЕМЕНА, робот 1) или "weed" (ПОМОЩНИК, робот 2)
function L.readRole()
  local f = io.open(L.ROLEFILE, "r")
  if not f then return nil end
  local s = (f:read("*a") or ""):gsub("%s", ""):lower(); f:close()
  if s == "seed" or s == "weed" then return s end
  return nil
end
function L.writeRole(r)
  local f = io.open(L.ROLEFILE, "w")
  if f then f:write(r .. "\n"); f:close(); return true end
  return false
end

local function loadMod(name)
  local fn, err = loadfile(L.DIR .. "/" .. name .. ".lua")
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
  L.R = require("robot")
  L.IC = component.inventory_controller
  L.GEO = component.geolyzer
  L.MODEM = L.has("modem") and component.modem or nil
  return true
end

---------------------------------------------------------------- журнал / время
L.quiet = false
function L.now() return computer.uptime() end
function L.minutes(sec) return math.floor((sec or 0) / 6 + 0.5) / 10 end
L.recent = {}
function L.log(msg)
  msg = tostring(msg)
  L.recent[#L.recent + 1] = msg
  if #L.recent > 12 then table.remove(L.recent, 1) end
  L.dashDirty = true
  if not L.quiet then print(msg) end
  local ok = pcall(function()
    local fs = require("filesystem")
    if fs.exists(L.LOG) and fs.size(L.LOG) > 65536 then
      pcall(fs.remove, L.LOG .. ".old"); pcall(fs.rename, L.LOG, L.LOG .. ".old")
    end
    local f = io.open(L.LOG, "a")
    if f then f:write(string.format("[%8.0f] %s\n", computer.uptime(), msg)); f:close() end
  end)
  return ok
end

-- ОБРАБОТКА СОБЫТИЙ. Без слушателей (event.listen): только event.pull без фильтра, чтобы
-- ни клавиша Q, ни сообщение напарника не потерялись. L.onMsg(from, text) и L.onTick() задаёт программа роли.
L.stopRequested = false
L.onMsg = nil
L.onTick = nil
local function dispatch(ev, a, b, c, d, e, f, g)
  if ev == "key_down" then
    -- key_down: a = клавиатура, b = символ, c = код клавиши (Q: символ 113/81, код 16)
    if b == 113 or b == 81 or c == 16 then
      if not L.stopRequested then L.log("Q: остановлюсь после текущего обхода.") end
      L.stopRequested = true
    end
  elseif ev == "modem_message" then
    -- a = свой адрес, b = отправитель, c = порт, d = расстояние, e = метка, f = текст
    if L.onMsg and e == "IC2DUO" and type(f) == "string" then
      local ok, err = pcall(L.onMsg, b, f)
      if not ok then L.alert("msgerr", "ошибка в сообщении напарника: " .. tostring(err), 120) end
    end
  end
end
local inTick = false
local function tick()
  if L.onTick and not inTick then
    inTick = true
    local ok, err = pcall(L.onTick)
    inTick = false
    if not ok then
      if tostring(err):find("interrupted") then error(err, 0) end
      L.alert("tickerr", "ошибка: " .. tostring(err), 120)
    end
  end
end
-- разобрать все накопившиеся события и ждать до sec секунд (или пока until() не станет true)
local lastPump = 0
function L.pump(sec, untilFn)
  local deadline = computer.uptime() + (sec or 0)
  lastPump = computer.uptime()
  while true do
    local left = deadline - computer.uptime()
    local ev, a, b, c, d, e, f, g = event.pull(math.max(0, math.min(left, 0.5)))
    if ev then dispatch(ev, a, b, c, d, e, f, g) end
    tick()
    if untilFn and untilFn() then break end
    if not ev and computer.uptime() >= deadline then break end
  end
end
-- быстро разобрать сообщения, но не чаще раза в 0.5 с (каждый event.pull в OpenComputers стоит такт)
function L.pumpMaybe()
  if computer.uptime() - lastPump >= 0.5 then L.pump(0) end
end
function L.sleep(sec) L.pump(sec or 0) end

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
  if not f then return false end
  local wok = f:write(s); f:close()
  if not wok then L.log("не записать состояние (диск полон?)"); return false end
  local fs = require("filesystem")
  pcall(fs.remove, L.STATE)
  if not fs.rename(tmp, L.STATE) then
    local g = io.open(L.STATE, "w"); if g then g:write(s); g:close() end
  end
  return true
end

---------------------------------------------------------------- движение
-- координаты: x вперёд от дома (на восток, если дом смотрит на восток), z вправо. facing 0=+x 1=+z 2=-x 3=-z
L.pos = { x = 0, z = 0, f = 0, y = 0 }  -- y: 0 = слой робота СЕМЕНА (Y+2), 1 = слой ПОМОЩНИКА (Y+3)
-- позиция пишется в маленький файл после КАЖДОГО шага/поворота: после рестарта сервера робот знает, где он
-- Позиция пишется ДО каждого шага/поворота (как будто он уже сделан), а при неудаче — обратно.
-- Если питание пропадёт посреди шага (в OpenComputers действие уже сделано, робот «досыпает» задержку),
-- после перезапуска робот будет знать правильное место и направление.
function L.savePos(x, z, f, y)
  local fh = io.open(L.POS, "w")
  if fh then fh:write(string.format("%d %d %d %d", x or L.pos.x, z or L.pos.z, f or L.pos.f, y or L.pos.y or 0)); fh:close() end
end
function L.loadPos()
  local f = io.open(L.POS, "r")
  if not f then return false end
  local s = f:read("*a") or ""; f:close()
  local x, z, fc = s:match("(%-?%d+)%s+(%-?%d+)%s+(%d+)")
  if not x then return false end
  L.pos.x, L.pos.z, L.pos.f = tonumber(x), tonumber(z), tonumber(fc) % 4
  L.pos.y = tonumber(s:match("^%s*%-?%d+%s+%-?%d+%s+%d+%s+(%-?%d+)") or "0") or 0
  return true
end
local function turnTo(f)
  local d = (f - L.pos.f) % 4
  if d == 0 then return end
  L.savePos(nil, nil, f)
  local ok
  if d == 1 then ok = L.R.turnRight()
  elseif d == 2 then ok = L.R.turnAround()
  else ok = L.R.turnLeft() end
  if ok == false then L.savePos(); return end
  L.pos.f = f
end
L.blockWait = 120   -- сколько секунд ждать, если путь занят (игрок, моб, блок), потом ошибка
L.softWait = nil    -- если задано: ждать столько секунд и вернуть false (обход клетки), без ошибки
L.beforeStep = nil  -- function(nx, nz): программа может подождать (клетка занята напарником)
L.moves = 0
local function nextCell()
  local x, z = L.pos.x, L.pos.z
  if L.pos.f == 0 then x = x + 1 elseif L.pos.f == 1 then z = z + 1 elseif L.pos.f == 2 then x = x - 1 else z = z - 1 end
  return x, z
end
local function step()
  local i = 0
  local t0 = computer.uptime()
  L.pumpMaybe()
  if L.beforeStep then local nx, nz = nextCell(); L.beforeStep(nx, nz) end
  while true do
    i = i + 1
    local nx, nz = nextCell()
    L.savePos(nx, nz)
    local ok, why = L.R.forward()
    if ok then
      L.pos.x, L.pos.z = nx, nz
      L.moves = L.moves + 1
      return true
    end
    L.savePos()
    local lim = L.softWait or L.blockWait
    if computer.uptime() - t0 > lim then break end
    if i == 1 or i % 15 == 0 then
      local nx, nz = nextCell()
      L.log("Путь занят (" .. tostring(why) .. ") в клетку " .. nx .. "," .. nz .. " — жду" .. (L.softWait and " немного" or "") .. ".")
    end
    L.pump(0.7 + math.random() * 0.6)  -- случайная пауза: два робота не толкаются в такт
  end
  if L.softWait then return false end
  error("робот не может пройти в " .. L.pos.x .. "," .. L.pos.z .. " (что-то стоит на высоте робота)", 0)
end
L.goal = nil  -- куда едет робот сейчас (для напарника и проверки пути)
L.curPath = nil  -- клетки, по которым робот сейчас поедет
L.area = nil     -- где роботу можно ездить: { x0, x1, z0, z1 } (задаёт программа)
L.blockedAt = {} -- клетка -> когда в неё не смогли проехать (помним 30 с)
L.BLOCK_MEM = 30
local function ck(x, z) return x .. "," .. z end
-- свободна ли клетка для плана (в пределах области и не была занята недавно)
local function canUse(x, z, now)
  local a = L.area
  if a and (x < a[1] or x > a[2] or z < a[3] or z > a[4]) then return false end
  local b = L.blockedAt[ck(x, z)]
  return not (b and now - b < L.BLOCK_MEM)
end
-- простой путь буквой «Г»: сначала x потом z (или наоборот)
local function lPath(x, z, zFirst)
  local path = {}
  local cx, cz = L.pos.x, L.pos.z
  local function gx() while cx ~= x do cx = cx + (x > cx and 1 or -1); path[#path + 1] = { cx, cz } end end
  local function gz() while cz ~= z do cz = cz + (z > cz and 1 or -1); path[#path + 1] = { cx, cz } end end
  if zFirst then gz(); gx() else gx(); gz() end
  return path
end
local function pathOk(path, now)
  for _, c in ipairs(path) do if not canUse(c[1], c[2], now) then return false end end
  return true
end
-- поиск объезда по сетке (обход в ширину), если прямой путь занят
local function bfs(x, z, now)
  local a = L.area
  if not a then return nil end
  local sx, sz = L.pos.x, L.pos.z
  local prev = { [ck(sx, sz)] = false }
  local q, h = { { sx, sz } }, 1
  local D = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }
  while h <= #q do
    local c = q[h]; h = h + 1
    if c[1] == x and c[2] == z then
      local path, k = {}, ck(x, z)
      local cur = c
      while cur do
        table.insert(path, 1, cur)
        cur = prev[ck(cur[1], cur[2])]
      end
      table.remove(path, 1)  -- без стартовой клетки
      return path
    end
    for _, d in ipairs(D) do
      local nx, nz = c[1] + d[1], c[2] + d[2]
      local k = ck(nx, nz)
      if prev[k] == nil and canUse(nx, nz, now) then
        prev[k] = c
        q[#q + 1] = { nx, nz }
      end
    end
  end
  return nil
end
local function plan(x, z)
  local now = computer.uptime()
  local p1 = lPath(x, z, false)
  if pathOk(p1, now) then return p1 end
  local p2 = lPath(x, z, true)
  if pathOk(p2, now) then return p2 end
  return bfs(x, z, now)
end
-- едет к (x, z). Если клетка занята — ждёт stepWait с, запоминает её и ищет объезд.
-- Сдаётся через total секунд и возвращает false.
local function walk(x, z, total, stepWait)
  local t0 = computer.uptime()
  local oldSoft = L.softWait
  L.softWait = stepWait
  local ok = true
  while L.pos.x ~= x or L.pos.z ~= z do
    if computer.uptime() - t0 > total then ok = false; break end
    local path = plan(x, z)
    if not path then
      L.curPath = nil
      L.pump(1 + math.random())
    else
      L.curPath = path
      for _, c in ipairs(path) do
        local dx, dz = c[1] - L.pos.x, c[2] - L.pos.z
        turnTo(dx == 1 and 0 or dx == -1 and 2 or dz == 1 and 1 or 3)
        if not step() then
          L.blockedAt[ck(c[1], c[2])] = computer.uptime()
          break
        end
        if computer.uptime() - t0 > total then break end
      end
    end
  end
  L.softWait = oldSoft
  L.curPath = nil
  return ok
end
-- переезд: если путь занят — ждёт, объезжает, а через blockWait секунд — ошибка (обход начнётся заново)
function L.go(x, z)
  L.goal = { x, z }
  local ok = walk(x, z, L.softWait or L.blockWait, math.min(L.softWait or 6, 6))
  if not ok and not L.softWait then
    error("робот не может проехать к " .. x .. "," .. z .. " (что-то стоит на высоте робота)", 0)
  end
  return ok
end
-- мягкий переезд: если не доехал за wait секунд — сдаётся и возвращает false (клетку пропускаем)
function L.tryGo(x, z, wait)
  L.goal = { x, z }
  wait = wait or 8
  return walk(x, z, wait, math.min(wait, 4))
end
-- лежит ли клетка (x, z) на пути робота (по плану поездки или прямо к L.goal)
function L.onPath(x, z)
  if x == L.pos.x and z == L.pos.z then return true end
  local g = L.goal
  if g and g[1] == x and g[2] == z then return true end
  if L.curPath then
    for _, c in ipairs(L.curPath) do if c[1] == x and c[2] == z then return true end end
    return false
  end
  if not g then return false end
  local px, pz = L.pos.x, L.pos.z
  if z == pz and ((x - px) * (x - g[1]) <= 0) then return true end
  if x == g[1] and ((z - pz) * (z - g[2]) <= 0) then return true end
  return false
end
-- вверх / вниз (только ПОМОЩНИК). Возвращает true или false, причина
function L.vert(dy, wait)
  local t0 = computer.uptime()
  local i = 0
  while true do
    i = i + 1
    local ok, why
    L.savePos(nil, nil, nil, (L.pos.y or 0) + dy)
    if dy > 0 then ok, why = L.R.up() else ok, why = L.R.down() end
    if ok then L.pos.y = (L.pos.y or 0) + dy; L.moves = L.moves + 1; return true end
    L.savePos()
    if computer.uptime() - t0 > (wait or 5) then return false, why end
    if i == 1 then L.log((dy > 0 and "Вверх" or "Вниз") .. " не могу (" .. tostring(why) .. ") — жду.") end
    L.pump(0.5 + math.random() * 0.5)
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
}
function L.kindOf(st)
  if not st then return nil end
  local n, l = lower(st.name), lower(st.label)
  for _, k in ipairs({ "bag", "stick", "weedex", "fert", "hydr", "trowel" }) do
    if L.kinds[k](n, l) then return k end
  end
  return "other"
end
function L.size() return L.R.inventorySize() end
function L.stack(slot) return L.IC.getStackInInternalSlot(slot) end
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
-- то же, но с памятью на несколько секунд: для экрана и сообщений (не перечитывать 64 слота каждую секунду)
local cntCache = {}
function L.countFast(kind, maxAge)
  local c = cntCache[kind]
  local now = computer.uptime()
  if c and now - c.t < (maxAge or 5) then return c.n end
  local n = L.count(kind)
  cntCache[kind] = { n = n, t = now }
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
-- снимок инвентаря ПО КОЛИЧЕСТВУ (robot.count — быстрый вызов). Полное описание предмета
-- читается только для слотов, где что-то прибавилось: робот не перечитывает все 64 слота после каждого действия.
function L.snapshot()
  local t = {}
  for s = 1, L.size() do t[s] = L.R.count(s) end
  return t
end
-- что прибавилось в инвентаре после действия: { {slot, name, label, add} }
function L.diff(before)
  local res = {}
  for s = 1, L.size() do
    local n = L.R.count(s)
    local b = before[s] or 0
    if n > b then
      local st = L.stack(s)
      if st then res[#res + 1] = { slot = s, name = st.name, label = st.label, add = n - b } end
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
  L.pumpMaybe()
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
  for _ = 1, 3 do
    if not L.R.suckDown() then break end
  end
end
-- палка для культур: на воздух (над грядкой) — robot.placeDown (как ПКМ по верху грядки);
-- по уже стоящей одиночной палке — useDown палками в «руке» (делает двойную палку)
function L.placeStick()
  local slot = L.find("stick")
  if not slot then return false, "нет палок для культур" end
  local s = L.scan()
  if s.kind == "air" then
    local prev = L.R.select()
    L.R.select(slot)
    local ok, why = L.R.placeDown()
    L.R.select(prev)
    return ok, why
  end
  return L.withItem(slot, function() return L.R.useDown() end)
end
-- двойная палка (кроссбридер). На воздухе: ставит палку и сразу превращает в двойную.
function L.placeDouble()
  local s = L.scan()
  if s.kind == "air" then
    local ok, why = L.placeStick()
    if not ok then return false, why end
  elseif s.kind ~= "stick" then
    return false, "клетка занята: " .. tostring(s.kind)
  end
  L.placeStick() -- по одиночной палке: станет двойной; по двойной: ничего не происходит
  return true
end
function L.applyItem(kind)
  local slot = L.find(kind)
  if not slot then return false end
  return L.withItem(slot, function() return L.R.useDown() end)
end
function L.plant(slot)
  return L.withItem(slot, function() return L.R.useDown() end)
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
  L.R.useDown()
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
  L.withItem(slot, function() return L.R.useDown() end)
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
    L.withItem(slot, function() return L.R.useDown() end)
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
  ["Н"] = { "█   █", "█   █", "█████", "█   █", "█   █" },
  ["А"] = { " ███ ", "█   █", "█████", "█   █", "█   █" },
  ["П"] = { "█████", "█   █", "█   █", "█   █", "█   █" },
  ["Щ"] = { "█ █ █", "█ █ █", "█ █ █", "█████", "    █" },
  ["И"] = { "█   █", "█  ██", "█ █ █", "██  █", "█   █" },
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

---------------------------------------------------------------- беспроводная связь двух роботов
-- Сообщение: modem.broadcast(порт, "IC2DUO", текст-таблица). В таблице: id = netId пары, r = роль отправителя.
-- Чужие пары (другой netId) и свои же сообщения игнорируются.
L.net = { on = false, sent = 0, got = 0 }
function L.netInit(cfg, role)
  L.net.role = role
  L.net.id = tostring(cfg.netId or "duo")
  L.net.port = tonumber(cfg.port) or 4711
  if not L.MODEM then L.net.on = false; return false end
  pcall(L.MODEM.open, L.net.port)
  if L.MODEM.isWireless and L.MODEM.isWireless() and L.MODEM.setStrength then pcall(L.MODEM.setStrength, tonumber(cfg.netRange) or 48) end
  L.net.on = true
  return true
end
function L.send(t)
  if not L.net.on then return false end
  t.id = L.net.id; t.r = L.net.role
  local ok, txt = pcall(serialization.serialize, t)
  if not ok then return false end
  local sok = pcall(L.MODEM.broadcast, L.net.port, "IC2DUO", txt)
  if sok then L.net.sent = L.net.sent + 1 end
  return sok
end
-- разобрать текст сообщения; вернуть таблицу или nil (чужая пара / своё / мусор)
function L.parseMsg(txt)
  local ok, t = pcall(serialization.unserialize, txt)
  if not ok or type(t) ~= "table" then return nil end
  if t.id ~= L.net.id or t.r == L.net.role then return nil end
  L.net.got = L.net.got + 1
  return t
end
-- список ключей клеток <-> строка "3,2;5,4"
function L.keysToStr(t) return table.concat(t, ";") end
function L.strToKeys(s)
  local t = {}
  for k in tostring(s or ""):gmatch("[^;]+") do t[k] = true end
  return t
end

---------------------------------------------------------------- крупный экран (панель состояния)
-- Рисует весь экран заново: крупное имя роли, строки состояния, предупреждения (инверсией) и последние записи журнала.
-- Без графической карты — ничего не делает (журнал всё равно пишется в файл).
L.dashOn = false
L.dashDirty = true
local lastDash = 0
function L.dashStart()
  if not component.isAvailable("gpu") then return false end
  L.dashOn = true; L.quiet = true; L.dashDirty = true
  return true
end
function L.dashStop()
  if not L.dashOn then return end
  L.dashOn = false; L.quiet = false
  pcall(function() local term = require("term"); term.clear() end)
end
local function utf8sub(s, n)
  local out, i = {}, 0
  for ch in tostring(s):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    i = i + 1; if i > n then break end; out[i] = ch
  end
  return table.concat(out)
end
-- пора ли перерисовать экран (раз в 2 с); программа роли проверяет это ДО того, как собирать строки
function L.dashDue()
  return L.dashOn and computer.uptime() - lastDash >= 2
end
function L.dash(title, lines, warns, force)
  if not L.dashOn then return end
  local now = computer.uptime()
  lastDash = now
  pcall(function()
    local gpu = component.gpu
    local w, h = gpu.getResolution()
    local color = (gpu.getDepth and gpu.getDepth() or 1) > 1
    gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
    gpu.fill(1, 1, w, h, " ")
    local y = 1
    if h >= 14 then
      if color then gpu.setForeground(0x33FF33) end
      for _, row in ipairs(L.bigLines(title)) do gpu.set(1, y, utf8sub(row, w)); y = y + 1 end
      gpu.setForeground(0xFFFFFF)
    else
      gpu.set(1, y, "== " .. title .. " =="); y = y + 1
    end
    for _, l in ipairs(lines or {}) do
      if y > h then break end
      gpu.set(1, y, utf8sub(l, w)); y = y + 1
    end
    for _, wl in ipairs(warns or {}) do
      if y > h then break end
      if color then gpu.setBackground(0xCC0000) else gpu.setBackground(0xFFFFFF); gpu.setForeground(0x000000) end
      gpu.fill(1, y, w, 1, " ")
      gpu.set(1, y, utf8sub("!! " .. wl, w)); y = y + 1
      gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
    end
    local room = h - y + 1
    if room > 0 then
      local from = math.max(1, #L.recent - room + 1)
      for i = from, #L.recent do
        gpu.set(1, y, utf8sub(L.recent[i], w)); y = y + 1
      end
    end
  end)
  L.dashDirty = false
end

return L
