-- weed.lua : РОБОТ 2 «ПОМОЩНИК» пары IC2-роботов (OpenComputers 1.7.10, McSkill HiTech). Версия duo 1.0
-- Стоит с ДРУГОЙ стороны поля (зеркально роботу 1), летает на 1 блок ВЫШЕ робота 1 (слой Y+3) и спускается
-- (на Y+2) только чтобы: поставить двойную палку, обработать палку Weed-EX, убрать сорняк. Потом сразу вверх.
-- Никогда не трогает растения и родителей: только сорняки и пустые палки (по данным геоанализатора).
-- Куда спускаться, решает робот 1 (замок клетки по сети). Без связи с роботом 1 — только сорняки и Weed-EX,
-- новые палки не ставит, и спускается, только если под ним пусто.
-- Запуск: duo (на роботе с ролью weed).  duo help — команды.
local args = { ... }
local computer = require("computer")
local fs = require("filesystem")

local function loadLib()
  local fn, err = loadfile("/home/duo/duo_lib.lua")
  if not fn then fn, err = loadfile("duo_lib.lua") end
  if not fn then error("нет duo_lib.lua: " .. tostring(err), 0) end
  return fn()
end
local L = loadLib()
local D = L.D
local VERSION = L.VERSION or "duo 1.0"

---------------------------------------------------------------- настройки
local cfg
local function loadCfg()
  local ok, c = pcall(L.loadMod, "duo_cfg")
  if not ok or type(c) ~= "table" then error("ошибка в duo_cfg.lua: " .. tostring(c), 0) end
  local def = { fieldSize = 9, skip = { "center" }, netId = "duo1", port = 4711, netRange = 48, hbEvery = 4,
    partnerTimeout = 45, lockTTL = 20, softWait = 8, blockWait = 60, chargeBelow = 0.2, chargeTo = 0.95, useWeedEx = true }
  for k, v in pairs(def) do if c[k] == nil then c[k] = v end end
  c.helper = c.helper or {}
  local N = math.max(3, math.floor(tonumber(c.fieldSize) or 9)); if N % 2 == 0 then N = N + 1 end
  local hd = { passesPerLap = 2, syncWaitMax = 120, pause = 2, pCheckEvery = 6, weedExEvery = 60, sticksKeep = 64,
    lockWait = 4, soloSticks = false,
    home = { N + 1, N - 1 }, supply = { N + 1, N - 2 }, trash = { N + 1, N - 3 } }
  for k, v in pairs(hd) do if c.helper[k] == nil then c.helper[k] = v end end
  L.blockWait = tonumber(c.blockWait) or 60
  return c
end
local H  -- = cfg.helper

local st, F
local function save()
  st.version = VERSION
  L.saveState(st)
end

---------------------------------------------------------------- связь с роботом 1 «СЕМЕНА»
local P = { seen = nil }
local replies = {}
local seq = 0
local prio = {}       -- клетки, куда робот 1 просит заехать пораньше (освобождён кросс, виден сорняк)
local lastHB = -100
local function partnerOn() return P.seen ~= nil and L.now() - P.seen < cfg.partnerTimeout end
local function want() return L.strToKeys(st.want) end
local function fieldMode()
  if L.cropKeysSeen or st.seenFull then return "full" end
  if partnerOn() and P.mode == "full" then return "full" end
  return "fallback"
end
local warnText = ""
local warnings, shortWarn
local function sendHB()
  lastHB = L.now()
  if warnings then warnText = shortWarn(warnings()) end
  L.send({ t = "hb", x = L.pos.x, z = L.pos.z, y = L.pos.y, pass = st.pass or 0, i = st.passI or 0, n = st.passN or 0,
    warn = warnText, sticks = L.countFast("stick"), wex = L.countFast("weedex"), e = math.floor(L.energyFrac() * 100) })
end
local function onMsg(from, txt)
  local m = L.parseMsg(txt)
  if not m or m.r ~= "seed" then return end
  local was = partnerOn()
  P.seen = L.now(); P.addr = from
  if not was then L.log("Робот СЕМЕНА на связи."); sendHB() end
  if m.t == "hb" then
    P.x, P.z, P.gx, P.gz, P.mode, P.ph, P.i, P.n = m.x, m.z, m.gx, m.gz, m.mode, m.ph, m.i, m.n
    if m.lap ~= P.lap then
      if P.lap ~= nil then st.sinceLap = 0 end
      P.lap = m.lap
    end
    st.want = m.want or ""
    st.partnerPh = m.ph
    if m.mode == "full" then st.seenFull = true end
  elseif m.t == "lockr" then
    replies[m.n] = m
  elseif m.t == "ev" then
    if m.e == "freed" then
      st.cells[m.k] = st.cells[m.k] or {}
      st.cells[m.k].dbl = nil
      prio[m.k] = true
    elseif m.e == "restick" then
      st.cells[m.k] = st.cells[m.k] or {}
      st.cells[m.k].dbl = L.now(); st.cells[m.k].wex = nil
      prio[m.k] = true      -- новая палка без Weed-EX — обработать пораньше
    elseif m.e == "weedhint" then
      prio[m.k] = true
    end
  end
end
local drawDash
local function onTick()
  if L.net.on and L.now() - lastHB >= cfg.hbEvery then sendHB() end
  if drawDash then drawDash() end
end
-- спросить у робота 1 разрешение спуститься в клетку. Запрос уходит ДО перелёта (ответ приходит в пути),
-- ответ ждём уже на месте. Возвращает true / false, причина / nil (нет ответа)
local function sendLock(k)
  seq = seq + 1
  replies[seq] = nil
  L.send({ t = "lock", k = k, n = seq })
  return seq, L.now()
end
local function waitLock(n, tSent)
  local t0 = L.now()   -- ждём ответ не дольше lockWait с момента прилёта
  while L.now() - t0 < H.lockWait do
    L.pump(0.5, function() return replies[n] ~= nil end)
    local r = replies[n]
    if r then
      replies[n] = nil
      st.stat.lockWaitSum = (st.stat.lockWaitSum or 0) + (L.now() - t0); st.stat.lockN = (st.stat.lockN or 0) + 1
      return r.ok and true or false, r.why, n
    end
  end
  return nil, "noreply", n
end
local function unlock(k, n, ev)
  local t = { t = "unlock", k = k, n = n }
  if ev then for a, b in pairs(ev) do t[a] = b end end
  L.send(t)
end
local function evOnly(k, ev)
  local t = { t = "ev", k = k }
  for a, b in pairs(ev) do t[a] = b end
  L.send(t)
end

---------------------------------------------------------------- движение (только на своём слое Y+3)
local function up()
  if (L.pos.y or 0) >= 1 then return true end
  for _ = 1, 6 do
    if L.vert(1, 10) then return true end
    L.log("Не могу подняться — повторяю.")
  end
  error("помощник не может подняться над " .. L.pos.x .. "," .. L.pos.z .. " (над ним блок?)", 0)
end
local function fly(x, z, wait)
  up()
  return L.tryGo(x, z, wait or cfg.softWait)
end
local function landAt(p)  -- сесть над своим блоком (зарядка/сундук) в своей колонке
  if L.pos.x == p[1] and L.pos.z == p[2] and (L.pos.y or 0) == 0 then return end
  if not fly(p[1], p[2], 30) then error("не долететь до " .. p[1] .. "," .. p[2], 0) end
  if not L.vert(-1, 10) then error("не опуститься над " .. p[1] .. "," .. p[2], 0) end
end
local function goHome()
  landAt(H.home)
  L.faceHome2()
end

---------------------------------------------------------------- сундуки помощника (в его колонке)
local function isMine(k) return k == "stick" or k == "weedex" or k == "trowel" end
local function dumpTrash(force)
  if not force and L.freeSlots() > 3 then return end
  landAt(H.trash)
  if not L.chestSize() then L.alert("notrash2", "Нет сундука «Мусор помощника» в " .. H.trash[1] .. "," .. H.trash[2], 600); return end
  L.dumpTo(function(s) return not isMine(L.kindOf(s)) end)
end
local function restock(force)
  local sticks, wex, trw = L.count("stick"), L.count("weedex"), L.count("trowel")
  local need = sticks < H.sticksKeep or (cfg.useWeedEx and wex == 0) or trw == 0
  if not force and not need then return end
  if not force and st.lastRestock and L.now() - st.lastRestock < 300 and sticks >= 8 then return end
  st.lastRestock = L.now()
  landAt(H.supply)
  if not L.chestSize() then L.alert("nosupply2", "Нет сундука «Снабжение помощника» в " .. H.supply[1] .. "," .. H.supply[2], 600); return end
  local wantN = { stick = (sticks < 64) and 2 or ((sticks < 128) and 1 or 0), weedex = (wex == 0) and 2 or 0, trowel = (trw == 0) and 1 or 0 }
  local got = {}
  L.takeFrom(function(s)
    local k = L.kindOf(s)
    if wantN[k] and (got[k] or 0) < wantN[k] then got[k] = (got[k] or 0) + 1; return true end
    return false
  end, 6)
end
local function charge(force)
  if not force and L.energyFrac() >= cfg.chargeBelow then return end
  L.log(string.format("Заряд %d%% — лечу на зарядку.", math.floor(L.energyFrac() * 100)))
  goHome()
  local t0 = L.now()
  while L.energyFrac() < cfg.chargeTo and L.now() - t0 < 900 and not L.stopRequested do L.pump(3) end
end

---------------------------------------------------------------- работа в клетке (робот уже спустился на Y+2)
local function rc(k) st.cells[k] = st.cells[k] or {}; return st.cells[k] end
local function wex(k, s)
  if not cfg.useWeedEx then return false end
  local r = rc(k)
  if s and s.weedex ~= nil then
    if s.weedex >= 50 then return false end
  elseif r.wex and L.now() - r.wex < H.weedExEvery * 60 then return false end
  local s3 = L.scan()  -- свежий взгляд: вдруг на палке только что выросло растение
  if s3.kind == "crop" or s3.kind == "weed" then return false end
  if L.applyItem("weedex") then r.wex = L.now(); st.stat.wex = (st.stat.wex or 0) + 1; return true end
  return false
end
local function double(k)
  if L.count("stick") < 2 then return false end
  local ok = L.placeDouble()
  if ok then local r = rc(k); r.dbl = L.now(); r.wex = nil; st.stat.double = (st.stat.double or 0) + 1 end  -- новая палка — без Weed-EX
  return ok
end
-- возвращает событие для робота 1 (таблица) или nil
local function act(c, s, mode, solo, trowelOk)
  local k = c.key
  local wantK = want()[k] and (not solo or H.soloSticks)
  if mode == "full" then
    if s.kind == "weed" then
      L.log("Сорняк в " .. k .. " — убираю.")
      st.stat.weeds = (st.stat.weeds or 0) + 1
      L.removeWeed(false)
      if c.t == "P" then return { e = "weed" } end
      local s2 = L.scan()
      local d = false
      if wantK or (s2.kind == "stick") then d = double(k); if d then wex(k) end end
      return { e = "weed", d = d }
    end
    if c.t == "P" then return nil end              -- родители: только сорняк
    if s.kind == "crop" then
      return { e = "seen", id = s.id, gr = s.gr, ga = s.ga, re = s.re, size = s.size, max = s.maxSize }
    end
    if s.kind == "air" then
      if wantK and double(k) then wex(k); return { e = "double" } end
      return { e = "air" }
    end
    if s.kind == "stick" then
      local r = rc(k)
      if not r.dbl and L.count("stick") > 0 then L.placeStick(); r.dbl = L.now() end -- одиночную сделать двойной (по двойной — ничего)
      local w = wex(k, s)
      return { e = w and "wex" or "stick" }
    end
    return nil
  end
  -- резервный режим: вид растения не виден, «палка» может быть с растением. Сорняк — только тяпкой.
  if c.t == "P" then return nil end
  if s.kind == "air" then
    if wantK and double(k) then wex(k); return { e = "double" } end   -- свежая двойная палка точно пустая
    return { e = "air" }
  end
  if s.kind == "stick" then
    if not trowelOk then return nil end
    local w, diff = L.trowelCheck()
    if w then
      st.stat.weeds = (st.stat.weeds or 0) + 1
      L.log("Сорняк в " .. k .. " — убран тяпкой.")
      local d = double(k); if d then wex(k) end
      return { e = "weed", d = d }
    end
    if w == nil then L.alert("notrowel2", "Нет тяпки у помощника: в резервном режиме сорняк виден только тяпкой.", 1800) end
    if diff and #diff > 0 then
      local items = {}
      for _, x in ipairs(diff) do items[#items + 1] = { x.name, x.label, x.add } end
      return { e = "drop", items = items }
    end
    return nil
  end
  return nil
end

---------------------------------------------------------------- проход по полю
-- зеркальная змейка: с дальнего от робота 1 края (x = N) к ближнему
local function passRoute(withP)
  local t = {}
  local N = F.N
  local i = 0
  for x = N, 1, -1 do
    i = i + 1
    local z0, z1, dz = N - 1, 0, -1
    if i % 2 == 0 then z0, z1, dz = 0, N - 1, 1 end
    for z = z0, z1, dz do
      local c = F.byKey[x .. "," .. z]
      if c and (c.t == "X" or withP) then t[#t + 1] = c end
    end
  end
  return t
end
local function nearPartner(c)
  if not partnerOn() or not P.x or L.now() - P.seen > 10 then return false end
  if math.max(math.abs(c.x - P.x), math.abs(c.z - P.z)) <= 1 then return true end
  if P.gx and P.gx == c.x and P.gz == c.z then return true end
  return false
end
local idleNow = false
local function partnerIdle()
  local ph = partnerOn() and P.ph or st.partnerPh
  return ph == "finish" or ph == "done" or ph == "none" or ph == "clear"
end
-- обработать одну клетку: "ok" / "defer" (позже) / "skip" / "stop"
local function visit(c)
  local solo = not partnerOn()
  if not solo and partnerIdle() then return "stop" end
  if nearPartner(c) then return "defer" end
  local n, tl, trowelOk = nil, nil, true
  if not solo then n, tl = sendLock(c.key) end
  if not fly(c.x, c.z) then if n then unlock(c.key, n) end return "defer" end
  if not solo then
    local ok, why
    ok, why = waitLock(n, tl)
    if ok == nil then st.stat.noreply = (st.stat.noreply or 0) + 1; unlock(c.key, n); return "defer" end
    if not ok then
      st.stat["deny_" .. tostring(why)] = (st.stat["deny_" .. tostring(why)] or 0) + 1
      if why == "phase" then return "stop" end
      if why == "parent" or why == "child" or why == "nocell" then return "skip" end
      return "defer"
    end
  end
  -- под помощником (слой робота 1) должно быть пусто: там может стоять робот 1
  local below = L.scan()
  if below.kind ~= "air" then
    if not solo then unlock(c.key, n) end
    return "defer"
  end
  if not L.vert(-1, 2) then
    if not solo then unlock(c.key, n) end
    return "defer"
  end
  local s = L.scan()
  local ok, ev = pcall(act, c, s, fieldMode(), solo, trowelOk)
  up()
  if not ok then
    if not solo then unlock(c.key, n) end
    error(ev, 0)
  end
  rc(c.key).look = L.now()
  if not solo then unlock(c.key, n, ev or { e = "look" }) end
  return "ok"
end

local function doPass()
  local mode = fieldMode()
  st.pass = st.pass or 0
  local withP = mode == "full" and (st.pass % H.pCheckEvery == 0)
  local route = passRoute(withP)
  local list, deferred = {}, {}
  local pk = {}
  for k in pairs(prio) do pk[#pk + 1] = k end
  prio = {}
  for _, k in ipairs(pk) do local c = F.byKey[k]; if c then list[#list + 1] = c end end
  for _, c in ipairs(route) do list[#list + 1] = c end
  st.passN, st.passI = #list, 0
  local t0 = L.now()
  local done = {}
  local i = 0
  local function run(c)
    if done[c.key] then return "ok" end
    if L.energyFrac() < cfg.chargeBelow * 0.7 then charge(true) end
    if (i % 5 == 0) and L.freeSlots() < 3 then dumpTrash(true) end
    local r = visit(c)
    if r == "ok" or r == "skip" then done[c.key] = true end
    return r
  end
  for _, c in ipairs(list) do
    if L.stopRequested then break end
    i = i + 1; st.passI = i
    -- срочные клетки (робот 1 только что освободил кросс) — вне очереди
    local pk = {}
    for k in pairs(prio) do pk[#pk + 1] = k end
    prio = {}
    for _, k in ipairs(pk) do
      local pc = F.byKey[k]
      if pc and not done[k] then
        local r = run(pc)
        if r == "stop" then return false end
        if r == "defer" then prio[k] = true end  -- робот 1 ещё рядом — попробую после следующей клетки
      end
    end
    local r = run(c)
    if r == "stop" then return false end
    if r == "defer" then deferred[#deferred + 1] = c end
    if i % 10 == 0 then save() end
  end
  for _, c in ipairs(deferred) do
    if L.stopRequested then break end
    if run(c) == "stop" then return false end
  end
  st.pass = st.pass + 1
  st.sinceLap = (st.sinceLap or 0) + 1
  st.stat.lastPassSec = L.now() - t0
  L.log(string.format("Проход %d: %d клеток за %.0f с%s.", st.pass, #list, L.now() - t0, partnerOn() and "" or " (без связи)"))
  save()
  if L.net.on then sendHB() end
  return true
end

---------------------------------------------------------------- экран
function warnings()
  local w = {}
  if not L.MODEM then w[#w + 1] = "НЕТ БЕСПРОВОДНОЙ КАРТЫ"
  elseif not partnerOn() then w[#w + 1] = "НЕТ СВЯЗИ С РОБОТОМ СЕМЕНА: только сорняки" end
  if L.countFast("stick") < 2 then w[#w + 1] = "НЕТ ПАЛОК: положи в «Снабжение помощника»" end
  if cfg.useWeedEx and L.countFast("weedex") == 0 then w[#w + 1] = "НЕТ WEED-EX: положи в «Снабжение помощника»" end
  if fieldMode() ~= "full" and L.countFast("trowel") == 0 then w[#w + 1] = "НЕТ ТЯПКИ (нужна в резервном режиме)" end
  if L.energyFrac() < cfg.chargeBelow then w[#w + 1] = "МАЛО ЭНЕРГИИ: проверь зарядку помощника" end
  return w
end
local lastWarnCount = -1
function shortWarn(w)
  local short = {}
  for _, x in ipairs(w) do
    if not x:find("СВЯЗИ") then short[#short + 1] = (x:match("^(НЕТ [^:]+)") or x:match("^(МАЛО [^:]+)") or x) end
  end
  return table.concat(short, ", ")
end
drawDash = function()
  if not L.dashDue() then return end
  local w = warnings()
  local s = st.stat or {}
  local lines = {
    string.format("Связь: %s", partnerOn() and ("СЕМЕНА на связи, обход " .. tostring((P.lap or 0) + 1)) or "НЕТ"),
    string.format("Проход %d, клетка %d/%d %s", (st.pass or 0) + 1, st.passI or 0, st.passN or 0, idleNow and "(жду)" or ""),
    string.format("Сорняков %d, двойных палок %d, Weed-EX %d", s.weeds or 0, s.double or 0, s.wex or 0),
    string.format("Палок %d, Weed-EX %d, тяпка %s, заряд %d%%", L.countFast("stick"), L.countFast("weedex"),
      L.countFast("trowel") > 0 and "да" or "нет", math.floor(L.energyFrac() * 100)),
    string.format("Прошлый проход: %s с", tostring(s.lastPassSec and math.floor(s.lastPassSec) or "-")),
  }
  L.dash("ПОМОЩНИК", lines, w, #w ~= lastWarnCount)
  lastWarnCount = #w
end

---------------------------------------------------------------- команды
local function init(needRobot)
  cfg = loadCfg()
  H = cfg.helper
  st = L.loadState()
  st.stat = st.stat or {}
  st.cells = st.cells or {}
  F = L.buildField(cfg)
  if needRobot then
    local ok, why = L.need()
    if not ok then print(why); return false end
    if not L.R.up then print("Это не робот (нет robot.up)."); return false end
    L.netInit(cfg, "weed")
    L.area = { 1, F.N + 1, 0, F.N - 1 }  -- помощник: над полем и над своим столбцом (x=N+1)
    L.onMsg, L.onTick, L.beforeStep = onMsg, onTick, nil
    if not L.loadPos() then return false, "nopos" end
  end
  return true
end
-- повернуться лицом к полю (для помощника это -x)
function L.faceHome2()
  local d = (2 - L.pos.f) % 4
  if d == 0 then return end
  L.savePos(nil, nil, 2)
  if d == 1 then L.R.turnRight() elseif d == 2 then L.R.turnAround() else L.R.turnLeft() end
  L.pos.f = 2
end

local cmd = (args[1] or "run"):lower()
local AUTO = (args[2] == "auto")
local CMDS = {}
local function header() print("=== IC2-кропы ВДВОЁМ: робот 2 «ПОМОЩНИК», v" .. VERSION .. " ===") end

CMDS.help = function()
  header()
  print("duo / duo run   — начать работу (Q — остановить после прохода)")
  print("duo sethome     — «я поставил помощника домой» (над его зарядкой, лицом к полю)")
  print("duo home        — лететь домой")
  print("duo test        — проверить детали, связь и сундуки")
  print("duo status      — счётчики и связь")
  print("duo log         — последние строки журнала")
  print("duo reset       — забыть состояние")
end
CMDS.sethome = function()
  init(false)
  L.pos.x, L.pos.z, L.pos.f, L.pos.y = H.home[1], H.home[2], 2, 0
  L.savePos()
  print(string.format("Запомнил: помощник дома (%d,%d) над своей зарядкой, лицом к полю.", H.home[1], H.home[2]))
end
CMDS.home = function()
  local ok, why = init(true)
  if not ok then print(why == "nopos" and "Сначала: duo sethome" or ""); return end
  goHome(); save(); print("Дома.")
end
CMDS.log = function()
  local f = io.open(L.LOG, "r")
  if not f then print("Журнала нет."); return end
  local lines = {}
  for l in f:lines() do lines[#lines + 1] = l; if #lines > 25 then table.remove(lines, 1) end end
  f:close()
  for _, l in ipairs(lines) do print(l) end
end
CMDS.reset = function()
  pcall(fs.remove, L.STATE); pcall(fs.remove, L.STATE .. ".tmp")
  print("Состояние забыто. Поставь помощника домой и введи duo sethome.")
end
CMDS.status = function()
  init(false)
  header()
  local s = st.stat or {}
  print(string.format("Проходов: %d, сорняков убрано: %d, двойных палок: %d, Weed-EX: %d", st.pass or 0, s.weeds or 0, s.double or 0, s.wex or 0))
  print("Этап робота 1 (последний известный): " .. tostring(st.partnerPh or "неизвестно"))
end
CMDS.test = function()
  header()
  local component = require("component")
  print("1) Детали")
  for _, n in ipairs({ "robot", "inventory_controller", "geolyzer", "modem", "gpu", "internet" }) do
    print(string.format("   %-22s %s", n, component.isAvailable(n) and "ЕСТЬ" or "нет"))
  end
  local ok, why = init(true)
  if not ok then print(why == "nopos" and "Сначала поставь помощника домой и введи duo sethome." or tostring(why)); return end
  print("2) Инвентарь: " .. L.size() .. " слотов, заряд " .. math.floor(L.energyFrac() * 100) .. "%")
  print(string.format("   палки %d, Weed-EX %d, тяпка %d", L.count("stick"), L.count("weedex"), L.count("trowel")))
  print("3) Связь: слушаю 10 с...")
  L.pump(10)
  print(partnerOn() and "   Робот СЕМЕНА на связи." or "   Робота СЕМЕНА не слышно (он запущен? одинаковые netId и port в duo_cfg.lua?)")
  print("4) Свои сундуки")
  for _, e in ipairs({ { "supply", "Снабжение помощника" }, { "trash", "Мусор помощника" } }) do
    landAt(H[e[1]])
    local b = L.scan()
    local inv = L.chestSize()
    print(string.format("   %-22s (%d,%d): %s%s", e[2], H[e[1]][1], H[e[1]][2], tostring(b.block or b.kind), inv and (" — " .. inv .. " слотов") or "  НЕТ СУНДУКА"))
    up()
  end
  goHome()
  local b = L.scan()
  print("   Дом: " .. tostring(b.block or b.kind) .. ((b.block and b.block:lower():find("charger")) and "  (зарядка ОК)" or "  (ЗДЕСЬ ДОЛЖНА БЫТЬ ЗАРЯДКА)"))
  save()
end

local function loop()
  L.dashStart()
  L.stopRequested = false
  -- после сбоя помощник мог остаться внизу, в клетке поля: сначала вверх
  if (L.pos.y or 0) < 1 and L.pos.x >= 1 and L.pos.x <= F.N then up() end
  L.pump(cfg.hbEvery + 1)
  charge()
  while not L.stopRequested do
    idleNow = false
    if partnerIdle() then
      idleNow = true
      if not (L.pos.x == H.home[1] and L.pos.z == H.home[2] and L.pos.y == 0) then
        L.log("Робот 1: этап «" .. tostring(P.ph or st.partnerPh) .. "» — жду дома.")
        goHome()
      end
      L.pump(5)
    else
      local ok, err = pcall(function()
        charge()
        restock()
        dumpTrash(false)
        doPass()
      end)
      if not ok then
        if tostring(err):find("interrupted") then L.stopRequested = true; break end
        L.log("ОШИБКА в проходе: " .. tostring(err))
        save()
        L.pump(5)
        pcall(goHome)
      end
      if L.stopRequested then break end
      -- одинаковый темп: не больше passesPerLap проходов на один обход робота 1
      if partnerOn() and (st.sinceLap or 0) >= H.passesPerLap then
        idleNow = true
        local lap0 = P.lap
        pcall(goHome)
        local t0 = L.now()
        while partnerOn() and P.lap == lap0 and L.now() - t0 < H.syncWaitMax and not L.stopRequested do L.pump(1) end
        st.sinceLap = 0
      else
        L.pump(H.pause)
      end
    end
  end
  pcall(goHome)
  save()
  L.dashStop()
  print("Остановлен. Состояние сохранено.")
end

CMDS.run = function()
  local ok, why = init(true)
  if not ok then
    if why == "nopos" then print("Не знаю, где стою. Поставь помощника над его зарядкой, лицом к полю, и введи duo sethome.") end
    return
  end
  header()
  if not L.MODEM then print("ВНИМАНИЕ: нет беспроводной сетевой карты — буду работать без связи (только сорняки).") end
  loop()
end

local fn = CMDS[cmd]
if not fn then print("Неизвестная команда: " .. cmd); CMDS.help(); return end
local ok, err = pcall(fn)
if not ok then
  if tostring(err):find("interrupted") then print("Прервано."); if st then pcall(save) end return end
  print("Ошибка: " .. tostring(err))
  if cmd == "run" and AUTO then error(err, 0) end
end
