-- seed.lua : РОБОТ 1 «СЕМЕНА» пары IC2-роботов (OpenComputers 1.7.10, McSkill HiTech). Версия duo 1.0
-- Запуск:  duo          — меню целей (или продолжение начатой цели)
--          duo run      — то же;  duo help — все команды
-- Робот 1 выводит и качает семена (как ic2crops 2.0.1). Двойные палки, Weed-EX и сорняки на кросс-клетках
-- делает робот 2 «ПОМОЩНИК» (weed.lua). Связь — беспроводные сетевые карты. Если помощник не на связи
-- дольше partnerTimeout секунд, робот 1 сам делает всю работу, как одиночный робот.
-- Робот засаживает всё поле шахматкой (Р — родители, К — двойные палки), качает статы до цели
-- (по умолчанию Gr 23 / Ga 31 / Re 0–1), потом снимает поле, оставляет 1 лучший мешок у себя,
-- 2 запасных кладёт в «Готовые семена» и пишет «СЕМЕЧКО ГОТОВО».
local args = { ... }
local fs = require("filesystem")
local computer = require("computer")
local event = require("event")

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
  c.pos = c.pos or {}
  local defpos = { home = { 0, 0 }, supply = { 0, 1 }, output = { 0, 2 }, trash = { 0, 3 }, input = { 0, 4 }, scan = { 0, 5 } }
  for k, v in pairs(defpos) do c.pos[k] = c.pos[k] or v end
  c.fb = c.fb or {}
  local fbdef = { probeAfter = 4, xTimeout = 90, pTimeout = 150, crossWait = 2, semi = false, hours = 12 }
  for k, v in pairs(fbdef) do if c.fb[k] == nil then c.fb[k] = v end end
  -- старый crops_cfg.lua (версии 1.x): там maxParents = 12 и список targets. Теперь цель — из меню, поле — целиком.

  local def = { fieldSize = 9, goalGrowth = 23, goalGain = 31, maxResistance = 1, goalParents = 2,
    maxParents = 0, spareTop = 2, extraTop = "trash", topWait = 180, reserveBags = 4,
    produce = "output", chargeBelow = 0.3, lapPause = 15, sticksMin = 48, useWeedEx = true,
    weedExEvery = 60, fertilizeBelow = 40, hydrateBelow = 60, matureTimeout = 45, allowGregTech = false,
    mode = "auto", blockWait = 60, resumeWait = 15, chestWait = 30,
    -- пара роботов
    netId = "duo1", port = 4711, netRange = 48, hbEvery = 4, partnerTimeout = 45, lockTTL = 20, busySec = 30,
    chargeTo = 0.95, pEvery = 3, staleSec = 600, syncWait = 30, syncLaps = 3, seedRestick = false, softWait = 8, sticksMinDuo = 24 }
  for k, v in pairs(def) do if c[k] == nil then c[k] = v end end
  if c.goalGrowth > 23 then
    print("ВНИМАНИЕ: goalGrowth > 23 — такие растения ведут себя как сорняки. Ставлю 23.")
    c.goalGrowth = 23
  end
  c.spareTop = math.max(0, math.floor(tonumber(c.spareTop) or 2))
  c.goalParents = math.max(1, math.floor(tonumber(c.goalParents) or 2))
  L.blockWait = tonumber(c.blockWait) or 120
  return c
end

local st, F
local cellDue
local function save()
  st.pos = { L.pos.x, L.pos.z, L.pos.f }
  st.version = VERSION
  L.saveState(st)
end

---------------------------------------------------------------- режим
local function effMode()
  local m = st.modeOverride or cfg.mode or "auto"
  if m == "auto" then
    if L.cropKeysSeen or st.detected == "full" then return "full" end
    return (cfg.fb.semi and "semi") or "fallback", true
  end
  return m
end
local function modeRu(m)
  return ({ full = "ПОЛНЫЙ (читаю вид и статы)", fallback = "РЕЗЕРВНЫЙ (статы не видны, отбор по скорости роста)",
    semi = "ПОЛУАВТОМАТ (статы вводит игрок по Анализатору агрокультур)" })[m] or tostring(m)
end
local function shortName(id)
  local ru = D.ru(id)
  return ru:match("^(.-) %(") or ru
end

---------------------------------------------------------------- цель и этапы
local function target() return st.job and st.job.target end
local function phase() return st.job and st.job.phase end
local function phaseRu(p)
  return ({ discover = "открытие вида", stat = "прокачка статов", top = "сбор топ-семян",
    finish = "сбор поля", done = "готово" })[p] or tostring(p)
end
local function speciesOk(id)
  if D.species[id] then return true end
  if D.gregtech[id] then return cfg.allowGregTech or (st.seenNames and st.seenNames[id]) end
  return false
end
local function startJob(t)
  st.job = { target = t, phase = "discover", started = L.now(), discovered = 0 }
  st.final = nil
  st.warnMat = nil
  L.log("ЦЕЛЬ: " .. D.ru(t) .. ". " .. ((D.species[t] or {}).needs or ""))
  local sp = D.species[t]
  if sp and sp.parents and #sp.parents > 0 then
    local names = {}
    for _, p in ipairs(sp.parents) do names[#names + 1] = D.ru(p) end
    L.log("  родители для открытия: " .. table.concat(names, ", ") .. " (" .. sp.chance .. ")")
  end
  L.log("  положи в «Семена от игрока»: " .. D.startText(t))
  if sp and sp.ore then L.log("  !! ПОД ГРЯДКОЙ нужна: " .. sp.ore .. " — иначе растение не дозреет.") end
end
local function grCap() return cfg.goalGrowth end
local countTarget
local function allowedParent(id)
  local t = target()
  if id == t then return true end
  -- родители-предки нужны при открытии и пока родителей цели меньше 4 (иначе скрещиваться нечему)
  if phase() ~= "discover" and countTarget() >= math.max(4, cfg.goalParents) then return false end
  local sp = D.species[t]
  if sp then for _, p in ipairs(sp.parents or {}) do if p == id then return true end end end
  return false
end
local function score(r)
  if not r or r.gr == nil then return nil end
  if r.gr > grCap() then return -1000 end
  return r.ga + math.min(r.gr, grCap()) - 4 * math.max(0, r.re - cfg.maxResistance) - r.re * 0.1
end
local function goalOk(r)
  return r and r.id == target() and r.gr and r.gr >= grCap() and r.gr <= grCap()
    and r.ga >= cfg.goalGain and r.re <= cfg.maxResistance
end
local function inLimit(c) return c.rank <= F.maxP end

---------------------------------------------------------------- записи клеток
local function rec(c)
  st.cells = st.cells or {}
  st.cells[c.key] = st.cells[c.key] or {}
  return st.cells[c.key]
end
local function clearRec(c) st.cells[c.key] = {} end
local function parentsList()
  local t = {}
  for _, c in ipairs(F.porder) do
    local r = st.cells[c.key]
    if r and r.id then t[#t + 1] = { c = c, r = r } end
  end
  return t
end
function countTarget()
  local n = 0
  for _, p in ipairs(parentsList()) do if p.r.id == target() then n = n + 1 end end
  return n
end
local function plantedNeighbors(c)
  local n = 0
  for _, nb in ipairs(F.neighbors(c)) do
    local r = st.cells[nb.key]
    if nb.t == "P" and r and (r.id or r.planted) then n = n + 1 end
  end
  return n
end
local function emptyParentCells()
  local n = 0
  for _, c in ipairs(F.porder) do
    local r = st.cells[c.key]
    if inLimit(c) and not (r and (r.id or r.planted)) then n = n + 1 end
  end
  return n
end

---------------------------------------------------------------- связь с роботом 2 «ПОМОЩНИК»
-- Робот 1 — главный: он решает, куда помощнику можно спуститься (замок клетки), и хранит состояние поля.
-- Сообщения помощника: hb (жив, где он, сколько проходов), lock (можно спуститься в клетку?), unlock, ev (что сделал).
local P = { seen = nil, pass = 0 }
local locks = {}     -- клетка -> { n = номер запроса, untilT = до какого времени }
local busy = {}      -- клетка -> время: робот 1 только что сажал/менял родителя здесь (помощнику нельзя)
local lastHB, lastPh = -100, nil
local function partnerOn()
  return P.seen ~= nil and L.now() - P.seen < cfg.partnerTimeout
end
-- двойные палки ставит помощник, только если он на связи и у него есть палки (иначе — робот 1 сам)
local function helperSticks()
  return partnerOn() and (P.sticks == nil or P.sticks >= 2)
end
local function lockActive(k)
  local l = locks[k]
  if l and l.untilT > L.now() then return true end
  locks[k] = nil
  return false
end
-- кросс-клетки, где нужна двойная палка (рядом ≥ 2 посаженных родителя)
local function wantList()
  local t = {}
  local p = phase()
  if not st.job or p == "finish" or p == "done" or st.clearing then return t end
  for _, c in ipairs(F.cells) do
    if c.t == "X" and plantedNeighbors(c) >= 2 then t[#t + 1] = c.key end
  end
  return t
end
local function sendHB()
  lastHB = L.now(); lastPh = phase()
  local g = L.goal or {}
  L.send({ t = "hb", x = L.pos.x, z = L.pos.z, gx = g[1], gz = g[2], lap = st.stat.laps or 0, i = st.lapI or 0, n = st.lapN or 0,
    mode = effMode(), ph = st.clearing and "clear" or (phase() or "none"), want = L.keysToStr(wantList()) })
end
-- можно ли помощнику спуститься в клетку k? (если не уверен — нельзя)
local function decideLock(k)
  local p = phase()
  if not st.job or p == "finish" or p == "done" or st.clearing then return false, "phase" end
  local c = F.byKey[k]
  if not c then return false, "nocell" end
  if L.onPath(c.x, c.z) then return false, "path" end
  if math.abs(c.x - L.pos.x) + math.abs(c.z - L.pos.z) <= 1 then return false, "near" end
  if busy[k] and L.now() - busy[k] < cfg.busySec then return false, "busy" end
  local r = st.cells[k]
  local m = effMode()
  if m ~= "full" then
    if c.t == "P" then return false, "parent" end         -- резервный: на родителях сорняк виден только тяпкой, это делает робот 1
    if r and r.child then return false, "child" end       -- резервный: здесь растёт нужный потомок
  end
  return true
end
local function onEvent(m)
  local c = F.byKey[m.k or ""]
  if not c then return end
  local r = rec(c)
  local now = L.now()
  r.look = now
  local e = m.e
  if e == "double" then
    r.placed, r.double, r.child, r.crop = now, true, nil, nil
    st.stat.p2double = (st.stat.p2double or 0) + 1
  elseif e == "weed" then
    st.stat.weeds = (st.stat.weeds or 0) + 1
    if c.t == "P" then st.cells[c.key] = { look = now }
    else r.child, r.crop = nil, nil; if m.d then r.placed, r.double = now, true else r.placed, r.double = nil, nil end end
  elseif e == "seen" then
    r.crop = { at = now, id = m.id, gr = m.gr, ga = m.ga, re = m.re, size = m.size, max = m.max }
  elseif e == "stick" then
    r.crop = nil
    if c.t == "X" then r.double = true; r.placed = r.placed or now end
  elseif e == "air" then
    r.crop = nil
    if c.t == "X" then r.double, r.placed = nil, nil end
  elseif e == "drop" then
    -- резервный режим: тяпка помощника собрала урожай на кроссе — по нему робот 1 узнает вид потомка
    local items = {}
    for _, it in ipairs(m.items or {}) do items[#items + 1] = { name = it[1], label = it[2], add = it[3] or 1, remote = true } end
    if #items > 0 then r.pre = items end
  elseif e == "wex" then
    r.lastEx = now
  end
end
local function onMsg(from, txt)
  local m = L.parseMsg(txt)
  if not m or m.r ~= "weed" then return end
  local was = partnerOn()
  P.seen = L.now(); P.addr = from
  if not was then L.log("ПОМОЩНИК на связи.") end
  if m.t == "hb" then
    P.x, P.z, P.y, P.pass, P.warn, P.sticks, P.wex, P.e = m.x, m.z, m.y, m.pass or 0, m.warn, m.sticks, m.wex, m.e
  elseif m.t == "lock" then
    -- помощник работает по одной клетке: новый запрос = прежняя клетка свободна (он уже наверху)
    for kk in pairs(locks) do if kk ~= m.k then locks[kk] = nil end end
    local ok, why = decideLock(m.k)
    if ok then locks[m.k] = { n = m.n, untilT = L.now() + cfg.lockTTL } end
    L.send({ t = "lockr", k = m.k, n = m.n, ok = ok, why = why })
  elseif m.t == "unlock" then
    if locks[m.k] and (m.n == nil or locks[m.k].n == m.n) then locks[m.k] = nil end
    if m.e then onEvent(m) end
  elseif m.t == "ev" then
    onEvent(m)
  end
end
-- перед каждым шагом: в клетку, где сейчас помощник (замок), не въезжаем — ждём (не дольше срока замка)
local function beforeStep(nx, nz)
  local k = nx .. "," .. nz
  local t0 = L.now()
  local said = false
  while L.now() - t0 < cfg.lockTTL + 2 do
    local held = lockActive(k) or (partnerOn() and P.y == 0 and P.x == nx and P.z == nz and L.now() - P.seen < 6)
    if not held then break end
    if not said then said = true; L.log("Жду: помощник в клетке " .. k .. ".") end
    L.pump(0.3)
  end
end
local drawDash
local function onTick()
  local p = phase()
  if L.net.on and (L.now() - lastHB >= cfg.hbEvery or p ~= lastPh) then sendHB() end
  if drawDash then drawDash() end
end

---------------------------------------------------------------- мешки с известными статами (журнал слотов)
local function bags()
  st.bags = st.bags or {}
  for slot, _ in pairs(st.bags) do
    local s = L.stack(slot)
    if not s or L.kindOf(s) ~= "bag" then st.bags[slot] = nil end
  end
  return st.bags
end
local function bagScore(b) return (b.gr and score(b)) or b.fscore or -999 end
local function isSpare(b)  -- мешок можно сажать родителем
  return not b.out and not b.junk and not b.top and not b.keep and not b.toScan
end
local function bestBag(filter)
  local best, bslot
  for slot, b in pairs(bags()) do
    if isSpare(b) and (not filter or filter(b)) then
      local sc = bagScore(b)
      if not best or sc > best then best, bslot = sc, slot end
    end
  end
  return bslot
end
local function newBagsFrom(diff, info)
  local t = {}
  for _, d in ipairs(diff) do
    local s = L.stack(d.slot)
    if s and L.kindOf(s) == "bag" and not st.bags[d.slot] then
      local b = {}
      for k, v in pairs(info or {}) do b[k] = v end
      st.bags[d.slot] = b
      t[#t + 1] = d.slot
    end
  end
  return t
end
local function topCount()
  local n = 0
  for _, b in pairs(bags()) do if b.top then n = n + 1 end end
  return n
end

---------------------------------------------------------------- обслуживание: заряд, палки, выгрузка
local function isPlantable(slot)
  local want = st.plantables and st.plantables[slot]
  if not want then return false end
  local s = L.stack(slot)
  if not s or (want ~= true and s.name ~= want) then st.plantables[slot] = nil; return false end
  return true
end
local function chargeIfNeeded(force)
  if not force and L.energyFrac() >= cfg.chargeBelow then return end
  L.log(string.format("Заряд %d%% — еду на зарядку.", math.floor(L.energyFrac() * 100)))
  L.goP(cfg.pos.home)
  local t0 = L.now()
  while L.energyFrac() < (cfg.chargeTo or 0.95) and L.now() - t0 < 900 and not L.stopRequested do
    L.sleep(3)
  end
  if L.energyFrac() < 0.5 then L.alert("charge", "Зарядка идёт медленно: проверь, что под домом Зарядное устройство и на него подан редстоун-сигнал/энергия.", 600) end
end
local function restock(force)
  local duo = partnerOn()
  local need = L.count("stick") < (duo and cfg.sticksMinDuo or cfg.sticksMin)
  if not need and ((L.count("weedex") == 0 and cfg.useWeedEx and not duo) or L.count("fert") == 0) then
    need = not st.lastRestock or L.now() - st.lastRestock > 600
  end
  local surplus = duo and L.count("stick") > 256   -- вдвоём палки копятся у робота 1 (с потомков) — лишние в «Снабжение»
  if not force and not need and not surplus then return end
  st.lastRestock = L.now()
  L.goP(cfg.pos.supply)
  if not L.chestSize() then L.alert("nosupply", "Нет сундука «Снабжение» в " .. table.concat(cfg.pos.supply, ","), 600); return end
  if surplus then
    local keep = 128
    local have = L.count("stick")
    L.dumpTo(function(x)
      if L.kindOf(x) == "stick" and have - (x.size or 0) >= keep then have = have - (x.size or 0); return true end
      return false
    end)
    L.log("Лишние палки — в «Снабжение». Переложи их помощнику в «Снабжение помощника».")
  end
  local sticks = L.count("stick")
  local want = { stick = duo and ((sticks < 64) and 1 or 0) or ((sticks < 64) and 3 or ((sticks < 128) and 2 or ((sticks < 192) and 1 or 0))),
    weedex = (L.count("weedex") == 0) and 1 or 0, fert = (L.count("fert") < 8) and 1 or 0,
    hydr = (L.count("hydr") == 0) and 1 or 0, trowel = (L.count("trowel") == 0) and 1 or 0 }
  local got = {}
  L.takeFrom(function(s)
    local k = L.kindOf(s)
    if want[k] and (got[k] or 0) < want[k] then got[k] = (got[k] or 0) + 1; return true end
    return false
  end, 8)
end

-- положить в сундук pos то, что выбирает filter; вернуть, сколько мешков ушло
local function dumpAt(pos, filter, onMoved)
  L.goP(pos)
  if not L.chestSize() then return nil end
  local moved = 0
  L.dumpTo(filter, function(slot, s)
    if L.kindOf(s) == "bag" then moved = moved + 1 end
    if onMoved then onMoved(slot, s) end
  end)
  return moved
end
local function isWeedItem(s)
  local n = D.lower(tostring(s.name) .. " " .. tostring(s.label))
  return (n:find("weed") or n:find("сорняк")) and not n:find("weedex") and not n:find("weed%-ex")
end
local function outFilter(s, slot)
  local k = L.kindOf(s)
  if k == "bag" then local b = st.bags[slot]; return (b and b.out) and true or false end
  return k == "other" and not isPlantable(slot) and cfg.produce ~= "trash" and not isWeedItem(s)
end
local function trashFilter(s, slot)
  local k = L.kindOf(s)
  if k == "bag" then
    local b = st.bags[slot]
    return not b or b.junk == true
  end
  return k == "other" and not isPlantable(slot) and (cfg.produce == "trash" or isWeedItem(s))
end
local function anyBag(pred) for _, b in pairs(bags()) do if pred(b) then return true end end return false end

-- запас: держим не больше reserveBags лучших запасных мешков, остальные помечаем как мусор
local function trimReserve()
  local res = {}
  for slot, b in pairs(bags()) do
    if isSpare(b) and b.src ~= "input" then res[#res + 1] = { slot = slot, sc = bagScore(b) } end
  end
  table.sort(res, function(a, b) return a.sc > b.sc end)
  for i = cfg.reserveBags + 1, #res do st.bags[res[i].slot].junk = true end
end
local function dumpOnce(force)
  bags()
  trimReserve()
  local hasOut = anyBag(function(b) return b.out end)
  local nJunk = 0
  for _, b in pairs(st.bags) do if b.junk then nJunk = nJunk + 1 end end
  if not force and not hasOut and nJunk < 6 and L.freeSlots() > 4 then return end
  -- 1) готовые мешки и урожай -> «Готовые семена и урожай»
  local moved = dumpAt(cfg.pos.output, outFilter, function(slot, s) if L.kindOf(s) == "bag" then st.bags[slot] = nil end end)
  if moved == nil then L.alert("noout", "Нет сундука «Готовые семена» в " .. table.concat(cfg.pos.output, ",") .. ".", 300) end
  if anyBag(function(b) return b.out end) then
    L.alert("outfull", "Сундук «Готовые семена» полон — освободи его или поставь из него трубу/воронку в хранилище.", 300)
  end
  -- 2) мешки «на анализ» (полуавтомат)
  if anyBag(function(b) return b.toScan end) then
    dumpAt(cfg.pos.scan, function(s, slot)
      local b = st.bags[slot]
      return L.kindOf(s) == "bag" and b and b.toScan and true or false
    end, function(slot) st.bags[slot] = nil end)
    local left = 0
    for _, b in pairs(st.bags) do if b.toScan then b.toScan = nil; b.junk = true; left = left + 1 end end
    if left > 0 then L.alert("scanfull", "Сундук «На анализ» полон: " .. left .. " мешк. ушли в мусор. Разбери его (Анализатор агрокультур) и введи duo enter.", 1800) end
  end
  -- 3) лишние мешки и мусор -> «Мусор»
  local tm = dumpAt(cfg.pos.trash, trashFilter, function(slot) st.bags[slot] = nil end)
  if tm == nil then L.alert("notrash", "Нет сундука «Мусор» в " .. table.concat(cfg.pos.trash, ",") .. ".", 300)
  elseif L.freeSlots() < 3 then
    -- «Готовые» переполнен: урожай тоже в мусор
    L.dumpTo(function(s, slot) return L.kindOf(s) == "other" and not isPlantable(slot) end)
  end
  save()
end
-- выгрузка; если инвентарь почти полон и сундуки не принимают — ждём с сообщением на экране
local function dump(force)
  dumpOnce(force)
  local waited = 0
  while L.freeSlots() < 2 and not L.stopRequested do
    L.alert("invfull", "Инвентарь робота полон, а сундуки «Готовые семена»/«Мусор» не принимают. Освободи их — жду (проверка раз в " .. cfg.chestWait .. " с).", 300)
    L.goP(cfg.pos.home)
    L.sleep(cfg.chestWait)
    waited = waited + 1
    dumpOnce(true)
  end
end

---------------------------------------------------------------- семена от игрока
local function fetchInput(limit, bagsOnly)
  L.goP(cfg.pos.input)
  if not L.chestSize() then L.alert("noinput", "Нет сундука «Семена от игрока» в " .. table.concat(cfg.pos.input, ","), 600); return 0 end
  st.plantables = st.plantables or {}
  local got = L.takeFrom(function(s, cs)
    local k = L.kindOf(s)
    if k == "stick" or k == "weedex" or k == "fert" or k == "hydr" or k == "trowel" then return false end
    if k == "bag" then
      local lid = D.idFromLabel(s.label)
      if lid and not allowedParent(lid) then return false end
      return true
    end
    if bagsOnly then return false end
    -- предметы-семена (тростник, адский нарост, кофейные зёрна...): только нужные для текущей цели
    local id = D.fromSeed(s.name, s.label) or D.fromDrop(s.name, s.label)
    return id ~= nil and D.species[id] and D.species[id].base and allowedParent(id) or false
  end, limit or 6)
  for _, g in ipairs(got) do
    local s = L.stack(g.slot)
    if s and L.kindOf(s) == "bag" then
      local e = st.entered and st.entered[g.chestSlot]
      local info = { src = "input", id = D.idFromLabel(s.label) }
      if e and (e.label == nil or e.label == s.label) then info.gr, info.ga, info.re, info.id = e.gr, e.ga, e.re, e.id or info.id end
      st.bags = st.bags or {}
      st.bags[g.slot] = info
      if st.entered then st.entered[g.chestSlot] = nil end
    else
      st.plantables[g.slot] = s and s.name or true
    end
  end
  if #got > 0 then L.log("Взял из сундука «Семена от игрока»: " .. #got .. " стак(а/ов).") end
  save()
  return #got
end

---------------------------------------------------------------- посадка
local function materialSlot(discover)
  local slot = bestBag(function(b) return b.id == target() or (b.id == nil and b.src == "input") end)
  if slot then return slot, "bag" end
  if discover then
    slot = bestBag(function(b) return b.id and allowedParent(b.id) end)
    if slot then return slot, "bag" end
    for s = 1, L.size() do
      if isPlantable(s) then return s, "item" end
    end
  end
  return nil
end
-- посадить в P-клетку под роботом. s = результат сканирования клетки.
local function plantHere(c, s, slot)
  busy[c.key] = L.now()
  if s.kind == "air" then
    local ok, why = L.placeStick()
    if not ok then L.alert("nostick" .. c.key, "Не поставить палку в " .. c.key .. ": " .. tostring(why) .. " (под клеткой должна быть ГРЯДКА)", 900); return false end
  end
  local b = st.bags[slot]
  L.plant(slot)
  if L.R.count(slot) == 0 or (L.stack(slot) and L.kindOf(L.stack(slot)) ~= "bag" and b) then st.bags[slot] = nil end
  local s2 = L.scan()
  local m = effMode()
  if m == "full" then
    if s2.kind == "crop" then
      st.cells[c.key] = { id = s2.id, gr = s2.gr, ga = s2.ga, re = s2.re, planted = L.now(), size = s2.size,
        confirmed = (b and b.id == target() and s2.id == target()) or nil }
      if b and b.id and b.id ~= s2.id then
        L.log("!! Мешок был записан как «" .. D.ru(b.id) .. "», а выросло «" .. D.ru(s2.id) .. "» — верю сканеру.")
      end
      L.log(string.format("Посадил %s в %s: Gr%s Ga%s Re%s", D.ru(s2.id), c.key, tostring(s2.gr), tostring(s2.ga), tostring(s2.re)))
      save()
      return true
    end
    L.log("Посадка в " .. c.key .. " не удалась (предмет не сажается, двойная палка или мало света).")
    if st.plantables then st.plantables[slot] = nil end
    return false
  end
  -- резервный режим: проверить нельзя, верим
  -- мешок с подтверждённым видом цели: клетка сразу записывается как цель (не «неизвестный» и не тростник по дропу)
  local conf = (b and b.id ~= nil and b.id == target()) or false
  st.cells[c.key] = { planted = L.now(), assumed = b and b.id, gr = b and b.gr, ga = b and b.ga, re = b and b.re,
    fscore = b and b.fscore, src = b and b.src or "item",
    id = conf and b.id or nil, firstDrop = conf and L.now() or nil, confirmed = conf or nil }
  if b and b.gr then st.cells[c.key].stats = true end
  L.log("Посадил (без проверки вида) в " .. c.key)
  save()
  return true
end

-- снять зрелого потомка: вернуть новые слоты мешков
local function pickSeeds(info)
  local diff = L.swing()
  return newBagsFrom(diff, info)
end

-- оценка родителя цели. Вид цели -> настоящая оценка; чужой вид = -10000 (меняем первым);
-- «неизвестно что» (нет id, не подтверждено) = -9000: тоже не цель, меняется раньше родителей цели.
local function parentScore(r)
  if not r or not (r.id or r.planted) then return nil end
  local id = r.id or r.assumed
  if id == nil then return -9000 end
  if id ~= target() then return -10000 end
  if r.gr then return score(r) end
  return r.fscore or -5000
end
-- сколько родителей-предков (напр. тростник для резинового) нужно держать в поле для дальнейшего открытия
local function keepAncestors()
  local n = 0
  for _, c in ipairs(F.porder) do if inLimit(c) then n = n + 1 end end
  local k = tonumber(cfg.keepAncestors) or 12
  return math.max(2, math.min(k, math.floor(n / 2)))
end
-- куда посадить мешок цели. Порядок: пустая Р-клетка -> не-цель (чужой/неизвестный вид, но предков остаётся не меньше
-- keepAncestors) -> худший родитель-цель, только если мешок точно лучше.
-- Возвращает клетку, либо nil и причину: "ancestors" (предки удерживаются), "better" (все родители уже цель и не хуже).
local function pickParentCell(newScore, known)
  local anc = 0
  for _, c in ipairs(F.porder) do
    if inLimit(c) then
      local r = st.cells[c.key]
      if not r or not (r.id or r.planted) then return c, "empty" end
      local id = r.id or r.assumed
      if id ~= target() and (id == nil or allowedParent(id)) then anc = anc + 1 end
    end
  end
  local keepN = keepAncestors()
  local best, bestSc, held
  for _, c in ipairs(F.porder) do
    if inLimit(c) then
      local r = st.cells[c.key]
      local sc = parentScore(r)
      if sc then
        local id = r.id or r.assumed
        local ok
        if id == target() then
          ok = known and newScore ~= nil and newScore > sc
        elseif (id == nil or allowedParent(id)) and anc <= keepN then
          ok = false; held = true
        else
          ok = true
        end
        if ok and (bestSc == nil or sc < bestSc) then best, bestSc = c, sc end
      end
    end
  end
  if best then return best, "replace" end
  return nil, held and "ancestors" or "better"
end
-- посадить мешок из слота (см. pickParentCell). known = у мешка есть оценка (статы или скорость роста).
-- Возвращает ok, клетка, причина отказа.
local function replaceParent(slot, newScore, back, known)
  local dest, why = pickParentCell(newScore, known)
  if not dest then return false, nil, why end
  if not L.tryGo(dest.x, dest.z, cfg.softWait * 2) then
    if back then L.tryGo(back.x, back.z, cfg.softWait) end
    return false, nil, "path"
  end
  local s = L.scan()
  if s.kind == "crop" or s.kind == "weed" or (s.kind == "stick" and st.cells[dest.key] and st.cells[dest.key].planted) then
    local diff = L.swing()
    newBagsFrom(diff, { junk = true })
    s = L.scan()
  end
  clearRec(dest)
  local ok = plantHere(dest, s, slot)
  if back then L.go(back.x, back.z) end
  return ok, dest, ok and nil or "plant"
end

-- запасные мешки цели в инвентаре -> в поле (пустые Р-клетки или вместо слабых/чужих родителей)
local function plantSpares()
  local p = phase()
  if p == "finish" or p == "done" then return end
  local list = {}
  for slot, b in pairs(bags()) do
    if isSpare(b) and (b.id == target() or (b.id == nil and b.src == "input")) then
      if effMode() ~= "semi" or b.gr or b.src ~= "input" then
        list[#list + 1] = { slot = slot, b = b, sc = bagScore(b) }
      end
    end
  end
  if #list == 0 then return end
  table.sort(list, function(a, b) return a.sc > b.sc end)
  local planted, left, failWhy = 0, 0, nil
  for i, e in ipairs(list) do
    if L.energyFrac() < cfg.chargeBelow * 0.7 then chargeIfNeeded(true) end
    if e.b.src == "input" and e.b.gr and e.b.id == nil then e.b.id = target() end
    local known = (e.b.gr ~= nil) or (e.b.fscore ~= nil)
    local ok, _, why = replaceParent(e.slot, e.sc, nil, known)
    if ok then planted = planted + 1 else left = #list - i + 1; failWhy = why; break end
  end
  if planted > 0 then L.log("Посадил запасных мешков цели: " .. planted .. ".") end
  if left > 0 then
    local msg
    if failWhy == "ancestors" then
      msg = "Запасных мешков цели: " .. left .. ". Оставляю не меньше " .. keepAncestors() .. " родителей-предков (для открытия), остальные клетки заняты целью. Держу в запасе (до " .. cfg.reserveBags .. "), лишние уйдут в «Мусор»."
    elseif failWhy == "plant" then
      msg = "Запасных мешков цели: " .. left .. ". Посадка не удалась (смотри строку «Посадка ... не удалась» выше: палка/грядка/свет). Мешок остаётся в роботе."
    else
      msg = "Запасных мешков цели: " .. left .. ". Все клетки родителей уже заняты целью, а эти мешки не лучше худшего родителя. Держу в запасе (до " .. cfg.reserveBags .. "), лишние уйдут в «Мусор»."
    end
    L.alert("spare", msg, 900)
  end
  save()
end

---------------------------------------------------------------- ПОЛНЫЙ режим: обработка клетки
local function care(s)
  if s.kind ~= "crop" then return end
  if s.fert and s.fert < cfg.fertilizeBelow then L.applyItem("fert") end
  if s.hydr and s.hydr < cfg.hydrateBelow then L.applyItem("hydr") end
end
-- Weed-EX только на ПУСТЫЕ палки: на растении-«сорняке» (Growth ≥ 24) он может срезать статы.
local function weedex(c, r, s)
  if not cfg.useWeedEx then return end
  if s and s.weedex ~= nil then
    if s.weedex >= 50 then return end
  elseif r.lastEx and L.now() - r.lastEx < cfg.weedExEvery * 60 then return end
  if L.applyItem("weedex") then r.lastEx = L.now() end
end
-- новая двойная палка в X-клетке
local function newDouble(c)
  local r = rec(c)
  if helperSticks() and cfg.seedRestick and L.count("stick") >= 2 then
    -- настройка seedRestick: робот 1 сразу ставит двойную палку сам (кросс не простаивает), Weed-EX — помощник
    local ok = L.placeDouble(true)
    r.placed, r.double, r.child, r.lastEx, r.crop = L.now(), ok and true or nil, nil, nil, nil
    L.send({ t = "ev", k = c.key, e = ok and "restick" or "freed" })
    return ok
  end
  if helperSticks() then
    -- двойную палку поставит помощник (он же обработает её Weed-EX). Пустая клетка без палки сорняком не зарастает.
    r.placed, r.double, r.child, r.lastEx, r.crop = nil, nil, nil, nil, nil
    L.send({ t = "ev", k = c.key, e = "freed" })
    return false
  end
  local ok = L.placeDouble(true)
  r.placed, r.double, r.child, r.lastEx = L.now(), ok and true or nil, nil, nil
  if ok then weedex(c, r) end
  return ok
end

local function fullP(c, s)
  local r = rec(c)
  if s.kind == "weed" then
    L.log("Сорняк на месте родителя " .. c.key .. " — убираю.")
    st.stat.weeds = (st.stat.weeds or 0) + 1
    L.removeWeed(false); clearRec(c); save(); return
  end
  if s.kind == "crop" then
    st.seenNames = st.seenNames or {}
    st.seenNames[s.id] = true
    if not allowedParent(s.id) or not inLimit(c) then
      L.log("Убираю " .. D.ru(s.id) .. " из " .. c.key .. " (не нужен для текущей цели).")
      local diff = L.swing()
      newBagsFrom(diff, { junk = true })
      clearRec(c); save(); return
    end
    r.id, r.gr, r.ga, r.re, r.size = s.id, s.gr, s.ga, s.re, s.size
    r.planted = r.planted or L.now()
    care(s)
    return
  end
  -- пусто (воздух или пустая палка)
  r.id = nil; r.planted = nil
  if not inLimit(c) then return end
  local slot = materialSlot(phase() == "discover")
  if slot then plantHere(c, s, slot) end
end

local function fullX(c, s)
  local r = rec(c)
  local nb = plantedNeighbors(c)
  r.crop = nil; r.look = L.now()
  local duo = partnerOn()
  if s.kind == "air" then
    if nb >= 2 then newDouble(c) end
    return
  end
  if duo and s.kind == "weed" then
    L.send({ t = "ev", k = c.key, e = "weedhint" })  -- помощник уберёт и поставит двойную палку
    return
  end
  if duo and helperSticks() and s.kind == "stick" then r.double = true; r.placed = r.placed or L.now(); return end
  if s.kind == "weed" then
    st.stat.weeds = (st.stat.weeds or 0) + 1
    L.removeWeed(false)
    if nb >= 2 then newDouble(c) else r.child, r.double = nil, nil end
    return
  end
  if s.kind == "stick" then
    if not r.double then L.placeStick(); r.double = true; r.placed = L.now() end
    weedex(c, r, s)
    return
  end
  -- потомок
  local t = target()
  st.seenNames = st.seenNames or {}
  st.seenNames[s.id] = true
  local function discard()
    st.stat.removed = (st.stat.removed or 0) + 1
    local diff = L.swing()
    newBagsFrom(diff, { junk = true })
    r.child = nil
    if nb >= 2 then newDouble(c) else r.double = nil end
  end
  if s.id ~= t then
    if s.id ~= "weed" then L.log("Кросс в " .. c.key .. " дал " .. D.ru(s.id) .. " — не цель, убираю.") end
    return discard()
  end
  if s.gr == nil then return discard() end
  if s.gr > grCap() then return discard() end
  local sc = score(s)
  local purpose
  if phase() == "discover" then purpose = "parent"
  elseif phase() == "top" and goalOk(s) then purpose = "top"
  else
    if pickParentCell(sc, true) then purpose = "parent" end
  end
  if not purpose then return discard() end
  r.child = r.child or { at = L.now(), purpose = purpose }
  r.child.purpose = purpose
  local mature = s.size and s.maxSize and s.size >= s.maxSize
  if not mature and L.now() - r.child.at < cfg.matureTimeout * 60 then
    care(s)
    return -- ждём дозревания
  end
  if not mature then L.log("Потомок в " .. c.key .. " не дозрел за " .. cfg.matureTimeout .. " мин — срезаю как есть" ..
    ((D.species[t] and D.species[t].ore) and (" (нет блока под грядкой? нужно: " .. D.species[t].ore .. ")") or "")) end
  local info = { id = t, gr = s.gr, ga = s.ga, re = s.re }
  if purpose == "top" then info.top = true end
  local slots = pickSeeds(info)
  newDouble(c)
  st.stat.kept = (st.stat.kept or 0) + 1
  if #slots == 0 then L.log("Потомок " .. c.key .. " не дал семян (не повезло)."); save(); return end
  L.log(string.format("Потомок %s Gr%d Ga%d Re%d -> %d мешк. (%s)", D.ru(t), s.gr, s.ga, s.re, #slots,
    purpose == "top" and "ТОП, оставляю себе" or "в родители"))
  if phase() == "discover" then st.job.discovered = (st.job.discovered or 0) + #slots end
  if purpose == "parent" then replaceParent(slots[1], sc, c, true) end
  -- остальные мешки этого потомка сядут в plantSpares() в начале следующего обхода
  save()
end

---------------------------------------------------------------- РЕЗЕРВНЫЙ режим
local function classify(diff)
  local found, amb, raw
  local n = 0
  for _, d in ipairs(diff) do
    local s = d.remote and d or L.stack(d.slot)
    if s and L.kindOf(s) ~= "bag" and L.kindOf(s) ~= "stick" then
      n = n + (d.add or 1)
      local id, ambiguous = D.fromDrop(d.name, d.label)
      raw = raw or id
      if not d.remote and id and D.species[id] and D.species[id].base and phase() == "discover" and allowedParent(id) then
        st.plantables = st.plantables or {}
        local have = 0
        for sl in pairs(st.plantables) do if sl ~= d.slot and isPlantable(sl) then have = have + 1 end end
        if have < 2 then st.plantables[d.slot] = s.name end
      end
      if id == "reed" and target() == "stickreed" then ambiguous = true; id = "stickreed" end
      if id then
        if ambiguous then amb = amb or id else found = found or id end
      end
    end
  end
  return found, amb, n, raw
end
local function fbScore(speedSec, drops) return -(speedSec / 60) + 0.5 * (drops or 0) end
local function probeDue(r, after)
  local now = L.now()
  if now - (r.planted or r.placed or now) < after then return false end
  if r.lastProbe and now - r.lastProbe < 180 then return false end
  r.lastProbe = now
  return true
end
local function fbWeed(c, s)
  if s.kind ~= "stick" then return false end
  local w, diff = L.trowelCheck()
  if w == false and diff and #diff > 0 then rec(c).pre = diff end
  if w then
    st.stat.weeds = (st.stat.weeds or 0) + 1
    L.log("Сорняк в " .. c.key .. " — убран тяпкой.")
    return true
  end
  if w == nil then L.alert("notrowel", "Нет тяпки (Weeding Trowel) в «Снабжении»: в резервном режиме сорняки видны только тяпкой.", 3600) end
  return false
end

local function fbP(c, s)
  local r = rec(c)
  if fbWeed(c, s) then clearRec(c); save(); return end
  if s.kind == "air" then
    st.cells[c.key] = {}
    if not inLimit(c) then return end
    local slot = materialSlot(phase() == "discover")
    if slot then plantHere(c, s, slot) end
    return
  end
  if s.kind == "other" then return end
  if not r.planted then r.planted = L.now(); r.unknown = true end
  if r.id and r.firstDrop then r.pre = nil; return end -- уже определён
  local pre = r.pre; r.pre = nil
  if not pre and not probeDue(r, cfg.fb.probeAfter * 60) then return end
  local diff = pre or L.harvest()
  local id, amb, n, raw = classify(diff)
  if not id and amb then
    -- двусмысленный дроп (тростник у резинового и т.п.): если родитель посажен как цель — верим посадке, а не дропу
    if r.assumed and amb == r.assumed then id = r.assumed else id = raw end
  end
  if id then
    if allowedParent(id) then
      r.id = id; r.firstDrop = L.now(); r.speed = L.now() - r.planted; r.drops = n
      r.fscore = r.fscore or fbScore(r.speed, n)
      L.log(string.format("Родитель %s = %s (по урожаю), созрел за %.1f мин", c.key, D.ru(id), r.speed / 60))
    else
      L.log("Родитель " .. c.key .. " оказался " .. D.ru(id) .. " — убираю.")
      local d2 = L.swing(); newBagsFrom(d2, { junk = true }); clearRec(c)
    end
    save()
  elseif L.now() - r.planted > cfg.fb.pTimeout * 60 then
    L.log("Родитель " .. c.key .. " без урожая " .. cfg.fb.pTimeout .. " мин (сорняк/погиб?) — сбрасываю.")
    local d2 = L.swing(); newBagsFrom(d2, { junk = true }); clearRec(c); save()
  end
end

local function fbX(c, s)
  local r = rec(c)
  local nb = plantedNeighbors(c)
  if not partnerOn() and fbWeed(c, s) then st.cells[c.key] = {}; newDouble(c); return end
  if s.kind == "air" then
    if nb >= 2 then st.cells[c.key] = {}; newDouble(c) end
    return
  end
  if s.kind == "other" then return end
  if not r.placed then r.placed = L.now(); r.double = true end
  local t = target()
  if r.child and r.child.waitUntil then
    if L.now() < r.child.waitUntil then return end
    local info = { id = t, fscore = r.child.fscore, blind = true }
    if phase() == "top" then info.top = true end
    local slots = pickSeeds(info)
    local keep = r.child.keep
    st.cells[c.key] = {}; newDouble(c)
    st.stat.kept = (st.stat.kept or 0) + 1
    if #slots == 0 then save(); return end
    if phase() == "discover" then st.job.discovered = (st.job.discovered or 0) + #slots end
    if info.top then
      L.log("Потомок " .. D.ru(t) .. ": " .. #slots .. " мешк. -> кандидаты в топ (оставляю себе).")
    elseif effMode() == "semi" and phase() ~= "discover" then
      for _, sl in ipairs(slots) do st.bags[sl].toScan = true end
      L.log("Потомок " .. D.ru(t) .. ": " .. #slots .. " мешк. -> сундук «На анализ» (просканируй Анализатором агрокультур).")
    elseif keep then
      replaceParent(slots[1], info.fscore, c, true)
    end
    save()
    return
  end
  local pre = r.pre; r.pre = nil
  if not pre and not probeDue(r, cfg.fb.probeAfter * 60) then
    if L.now() - r.placed > cfg.fb.xTimeout * 60 then
      local d2 = L.swing(); newBagsFrom(d2, { junk = true })
      st.cells[c.key] = {}; newDouble(c)
    end
    return
  end
  local diff = pre or L.harvest()
  local id, amb, n = classify(diff)
  if id == t then
    local speed = math.max(60, L.now() - r.placed - cfg.fb.crossWait * 60)
    local fsc = fbScore(speed, n)
    local keep = (pickParentCell(fsc, true) ~= nil) or phase() == "discover"
    local sp = D.species[t] or {}
    r.child = { fscore = fsc, keep = keep, waitUntil = L.now() + speed * (sp.regrow or 0.9) * 1.1 + 30 }
    L.log(string.format("Кросс %s: %s (по урожаю), рост ≈%.1f мин, дроп %d -> %s", c.key, D.ru(t), speed / 60, n,
      keep and "оставляю в родители" or "в запас/мусор"))
    save()
    return
  elseif id and not amb then
    L.log("Кросс " .. c.key .. " дал " .. D.ru(id) .. " — убираю.")
    local d2 = L.swing(); newBagsFrom(d2, { junk = true })
    st.cells[c.key] = {}; newDouble(c)
    st.stat.removed = (st.stat.removed or 0) + 1
    return
  end
  if L.now() - r.placed > cfg.fb.xTimeout * 60 then
    local d2 = L.swing(); newBagsFrom(d2, { junk = true })
    st.cells[c.key] = {}; newDouble(c)
  end
end

---------------------------------------------------------------- этапы
local function updatePhase()
  local j = st.job
  if not j then return end
  local m = effMode()
  local nT = 0
  for _, p in ipairs(parentsList()) do if p.r.id == target() then nT = nT + 1 end end
  if m ~= "full" then
    for _, c in ipairs(F.porder) do
      local r = st.cells[c.key]
      if r and not r.id and r.assumed == target() then nT = nT + 1 end
    end
  end
  if j.phase == "discover" and nT >= 2 then
    j.phase = "stat"; j.statStarted = L.now()
    L.log("ЭТАП: прокачка статов " .. D.ru(target()) .. " (родителей цели: " .. nT .. ")")
  end
  if j.phase == "stat" then
    -- родители с известными статами (полный режим или полуавтомат с введёнными статами)
    local ok = 0
    for _, c in ipairs(F.porder) do
      local r = st.cells[c.key]
      if r and r.gr and goalOk({ id = r.id or r.assumed, gr = r.gr, ga = r.ga, re = r.re }) then ok = ok + 1 end
    end
    if ok >= cfg.goalParents then
      if m == "full" then
        j.phase = "top"; j.topStarted = L.now()
        L.log(string.format("ЭТАП: цель статов достигнута у %d родителей. Собираю топ-семена (нужно %d).", ok, 1 + cfg.spareTop))
      else
        j.phase = "finish"; L.log("ЭТАП: цель статов достигнута — снимаю поле.")
      end
    elseif m ~= "full" and L.now() - (j.statStarted or j.started or 0) > cfg.fb.hours * 3600 then
      j.phase = "top"; j.topStarted = L.now()
      L.log("Резервный режим: " .. cfg.fb.hours .. " ч отбора прошло, собираю лучшие семена.")
    end
  end
  if j.phase == "top" then
    local n = topCount()
    if n >= 1 + cfg.spareTop then
      j.phase = "finish"; L.log("Топ-мешков: " .. n .. " — хватает. Снимаю поле.")
    elseif L.now() - (j.topStarted or L.now()) > cfg.topWait * 60 then
      j.phase = "finish"; L.log("Ждал топ-потомков " .. cfg.topWait .. " мин (есть " .. n .. ") — снимаю поле, лучшие мешки возьму с родителей.")
    else
      L.alert("topwait", string.format("Сбор топ-семян: %d из %d. Жду новых потомков с целевыми статами.", n, 1 + cfg.spareTop), 900)
    end
  end
end

---------------------------------------------------------------- финал: снять поле, разложить мешки
local function waitDumpAt(pos, filter, what, onMoved)
  while not L.stopRequested do
    local moved = dumpAt(pos, filter, onMoved)
    local left = false
    for s = 1, L.size() do local x = L.stack(s); if x and filter(x, s) then left = true; break end end
    if moved ~= nil and not left then return true end
    L.alert("wait" .. what, (moved == nil and ("Нет сундука «" .. what .. "»") or ("Сундук «" .. what .. "» полон")) ..
      ". Освободи его — жду (проверка раз в " .. cfg.chestWait .. " с).", 300)
    L.sleep(cfg.chestWait)
  end
  return false
end

local function finish()
  local t = target()
  if L.net.on then sendHB() end  -- помощник увидит этап «сбор поля» и уйдёт домой
  L.log("ЦЕЛЬ ДОСТИГНУТА: снимаю всё поле (растения и палки)...")
  local m = effMode()
  for _, c in ipairs(F.route) do
    if L.stopRequested then return false end
    if L.energyFrac() < cfg.chargeBelow * 0.7 then chargeIfNeeded(true) end
    if L.freeSlots() < 3 then dump(true) end
    if not L.tryGo(c.x, c.z, cfg.softWait * 3) then
      st.finMissed = st.finMissed or {}
      st.finMissed[c.key] = true
      L.log("Клетка " .. c.key .. " недоступна (над ней что-то стоит) — пропускаю. Сними её руками.")
      goto nextf
    end
    local s = L.scan()
    for _ = 1, 3 do
      if s.kind ~= "crop" and s.kind ~= "weed" and s.kind ~= "stick" then break end
      local r = st.cells[c.key]
      local info = { junk = true }
      if c.t == "P" and r and ((r.id or r.assumed) == t) then
        info = { id = t, gr = r.gr, ga = r.ga, re = r.re, fscore = r.fscore }
        if r.gr then
          if goalOk({ id = t, gr = r.gr, ga = r.ga, re = r.re }) then info.top = true end
        elseif m ~= "full" then info.cand = true end
      elseif s.kind == "crop" and s.id == t and s.gr and goalOk(s) then
        info = { id = t, gr = s.gr, ga = s.ga, re = s.re, top = true }
      end
      newBagsFrom(L.swing(), info)
      st.cells[c.key] = nil
      s = L.scan()
    end
    st.cells[c.key] = nil
    save()
    ::nextf::
  end
  if st.finMissed and next(st.finMissed) then
    local t2 = {}
    for k in pairs(st.finMissed) do t2[#t2 + 1] = k end
    L.log("ВНИМАНИЕ: не снял клетки " .. table.concat(t2, " ") .. " — над ними что-то стоит. Сними руками.")
    st.finMissed = nil
  end
  st.cells = {}
  if not anyBag(function(b) return b.keep end) then
    local okSel = (function()
  -- выбор: 1 лучший у робота, spareTop — в «Готовые», остальное — по extraTop / в «Мусор»
  local cands, quality = {}, "top"
  for slot, b in pairs(bags()) do if b.top then cands[#cands + 1] = { slot = slot, b = b } end end
  if #cands == 0 then
    quality = "best"
    for slot, b in pairs(bags()) do
      if (b.cand or b.id == t) and not b.junk then cands[#cands + 1] = { slot = slot, b = b } end
    end
  end
  if #cands == 0 then
    L.log("!! Не выпало ни одного мешка цели. Начинаю заново: положи семена в «Семена от игрока».")
    st.job.phase = "discover"; st.job.started = L.now(); st.job.statStarted = nil; st.job.topStarted = nil
    save()
    return false
  end
  table.sort(cands, function(a, b) return bagScore(a.b) > bagScore(b.b) end)
  for i, e in ipairs(cands) do
    e.b.top, e.b.cand = nil, nil
    if i == 1 then e.b.keep = true; e.b.quality = quality
    elseif i - 1 <= cfg.spareTop or cfg.extraTop == "output" then e.b.out = true
    else e.b.junk = true end
  end
  for _, b in pairs(bags()) do
    if not b.keep and not b.out then b.junk = true end
  end
  save()
  return true
    end)()
    if not okSel then return false end
  end
  -- 1) запасные топ-мешки -> «Готовые семена» (ждём, если сундук полон)
  local function outBag(s, slot) local b = st.bags[slot]; return L.kindOf(s) == "bag" and b and b.out and true or false end
  if not waitDumpAt(cfg.pos.output, outBag, "Готовые семена", function(slot) st.bags[slot] = nil end) then return false end
  -- 2) урожай -> туда же, если влезет; палки -> в «Снабжение»
  if cfg.produce ~= "trash" then dumpAt(cfg.pos.output, function(s, slot) return outFilter(s, slot) and L.kindOf(s) ~= "bag" end) end
  dumpAt(cfg.pos.supply, function(s) return L.kindOf(s) == "stick" end)
  -- 3) всё остальное (лишние мешки, остаток урожая, сорняки) -> «Мусор»
  if not waitDumpAt(cfg.pos.trash, function(s, slot)
    local k = L.kindOf(s)
    if k == "bag" then local b = st.bags[slot]; return not (b and b.keep) end
    return k == "other"
  end, "Мусор", function(slot) st.bags[slot] = nil end) then return false end
  local keepSlot, kb
  for slot, b in pairs(bags()) do if b.keep then keepSlot, kb = slot, b end end
  kb = kb or {}
  st.plantables = {}
  st.final = { target = t, gr = kb.gr, ga = kb.ga, re = kb.re, fscore = kb.fscore, quality = kb.quality or "top", slot = keepSlot }
  st.job.phase = "done"
  L.goP(cfg.pos.home); L.faceHome()
  save()
  L.log("СЕМЕЧКО ГОТОВО: " .. D.ru(t) .. (kb.gr and string.format(" Gr%d Ga%d Re%d", kb.gr, kb.ga, kb.re) or ""))
  return true
end

local function clearField(keepBags)
  L.log("Очищаю поле...")
  st.clearing = true
  if L.net.on then sendHB() end
  local missed = {}
  for _, c in ipairs(F.route) do
    if not L.tryGo(c.x, c.z, cfg.softWait * 3) then
      missed[#missed + 1] = c.key
      L.log("Клетка " .. c.key .. " недоступна (над ней что-то стоит) — пропускаю. Сними её руками.")
      goto nextc
    end
    local s = L.scan()
    if s.kind == "crop" or s.kind == "weed" or s.kind == "stick" then
      local r = st.cells[c.key]
      local diff = L.swing()
      local src = (s.kind == "crop" and s.id) and s or r
      local good = keepBags and src and src.id and src.id == target()
      newBagsFrom(diff, good and { id = src.id, gr = src.gr, ga = src.ga, re = src.re, out = true } or { junk = true })
      if L.freeSlots() < 3 then dump(true) end
    end
    ::nextc::
  end
  if #missed > 0 then L.log("ВНИМАНИЕ: не снял клетки " .. table.concat(missed, " ") .. " — что-то стоит над ними на высоте робота.") end
  st.cells = {}
  st.clearing = nil
  dump(true)
end

---------------------------------------------------------------- сверка после запуска
local function resync()
  L.log("Сверяю поле с сохранённым состоянием...")
  local nCrop, nStick, nAir = 0, 0, 0
  for i, c in ipairs(F.route) do
    if L.energyFrac() < cfg.chargeBelow * 0.7 then chargeIfNeeded(true) end
    if not L.tryGo(c.x, c.z, cfg.softWait * 2) then
      L.log("Сверка: клетка " .. c.key .. " недоступна — пропускаю.")
      goto nextr
    end
    local s = L.scan()
    local r = st.cells[c.key]
    if s.kind == "air" then
      nAir = nAir + 1
      st.cells[c.key] = nil
    elseif s.kind == "crop" or s.kind == "weed" then
      nCrop = nCrop + 1
      if c.t == "P" and s.kind == "crop" then
        if not r or r.id ~= s.id then st.cells[c.key] = { planted = (r and r.planted) or L.now() } end
        local q = st.cells[c.key]
        q.id, q.gr, q.ga, q.re, q.size = s.id, s.gr, s.ga, s.re, s.size
      end
    elseif s.kind == "stick" then
      nStick = nStick + 1
      if L.cropKeysSeen and c.t == "P" and r and r.id then st.cells[c.key] = {} end -- полный режим: палка пустая
      if c.t == "X" and not r then st.cells[c.key] = { placed = L.now(), double = true } end
    end
    if i % 9 == 0 then save() end
    ::nextr::
  end
  if L.cropKeysSeen and (st.modeOverride or cfg.mode) == "auto" then st.detected = "full" end
  -- мешки в инвентаре без записи (после сбоя) — считаем семенами от игрока, а не мусором
  local adopted = 0
  for slot in pairs(L.bagSlots()) do
    if not st.bags[slot] then st.bags[slot] = { src = "input" }; adopted = adopted + 1 end
  end
  L.goP(cfg.pos.home); L.faceHome()
  save()
  L.log(string.format("Сверка: растений %d, пустых палок %d, пусто %d%s.", nCrop, nStick, nAir,
    adopted > 0 and (", мешков без записи: " .. adopted) or ""))
end

---------------------------------------------------------------- обход
-- нужно ли роботу 1 заехать в клетку в этом обходе
function cellDue(c, m, duo)
  if not duo then return true end
  local r = st.cells[c.key]
  local now = L.now()
  if c.t == "X" then
    if m ~= "full" then return true end           -- резервный режим: вид потомка робот 1 узнаёт только сам (по урожаю)
    if r and (r.child or r.crop) then return true end
    local look = r and r.look
    if not look or now - look > cfg.staleSec then return true end  -- помощник давно не смотрел — проверю сам
    return false
  end
  if not r or not (r.id or r.planted) then
    return inLimit(c) and materialSlot(phase() == "discover") ~= nil
  end
  if m == "full" and not r.id then return true end
  if m ~= "full" and not r.firstDrop then return true end
  return ((st.stat.laps or 0) - (r.lastLap or -99)) >= cfg.pEvery
end
local function lap()
  local m = effMode()
  st.stat = st.stat or {}
  chargeIfNeeded()
  restock()
  dump()
  if L.count("stick") < 4 then
    -- без палок обход всё равно нужен: срезанные потомки возвращают палки, родители растут дальше
    L.alert("sticks", "Нет палок для культур! Положи палки (IC2 Crop) в сундук «Снабжение». Пока работаю без новых двойных палок.", 900)
    st.lastRestock = nil
  end
  local emptyP = emptyParentCells()
  if emptyP > 0 and not materialSlot(phase() == "discover") and (phase() == "discover" or phase() == "stat") then
    fetchInput(math.min(8, math.max(1, emptyP)), phase() ~= "discover")
  elseif m == "semi" then
    fetchInput(8, true)
  end
  if phase() == "discover" and emptyP > 0 and not materialSlot(true) and countTarget() == 0 then
    local planted = 0
    for _, c in ipairs(F.porder) do local r = st.cells[c.key]; if r and (r.id or r.planted) then planted = planted + 1 end end
    if planted < 2 then
      L.alert("nomat", "Нечего сажать для открытия " .. D.ru(target()) .. ": положи в сундук «Семена от игрока»: " .. D.startText(target()) .. ".", 1800)
    end
  end
  plantSpares()
  -- какие клетки объехать в этом обходе. Вдвоём (помощник на связи) робот 1 НЕ ездит по пустым кросс-клеткам:
  -- о них заботится помощник и сообщает, где вырос потомок. Устоявшихся родителей проверяет раз в pEvery обходов.
  local duo = partnerOn()
  local list, rest = {}, {}
  for _, c in ipairs(F.route) do
    if cellDue(c, m, duo) then
      local r = st.cells[c.key]
      if duo and c.t == "X" and r and r.crop and r.crop.size and r.crop.max and r.crop.size >= r.crop.max then
        list[#list + 1] = c   -- сначала зрелые потомки (кросс-клетки в приоритете)
      else
        rest[#rest + 1] = c
      end
    end
  end
  for _, c in ipairs(rest) do list[#list + 1] = c end
  st.lapN, st.lapI = #list, 0
  local t0 = L.now()
  local skipped = 0
  for i, c in ipairs(list) do
    if L.stopRequested then break end
    st.lapI = i
    if L.energyFrac() < cfg.chargeBelow * 0.7 then chargeIfNeeded(true) end
    if L.freeSlots() < 2 then dump(true) end
    if not L.tryGo(c.x, c.z, cfg.softWait) then
      skipped = skipped + 1
      L.log("Клетка " .. c.key .. ": путь занят — пропускаю, вернусь в следующем обходе.")
      goto continue
    end
    local s = L.scan()
    if L.cropKeysSeen and m ~= "full" and (st.modeOverride or cfg.mode) == "auto" then
      st.detected = "full"; m = "full"
      L.log("Геоанализатор отдаёт вид и статы — переключаюсь в ПОЛНЫЙ режим.")
    end
    if m == "full" then
      if c.t == "P" then fullP(c, s) else fullX(c, s) end
    else
      if c.t == "P" then fbP(c, s) else fbX(c, s) end
    end
    if c.t == "P" and st.cells[c.key] then st.cells[c.key].lastLap = st.stat.laps or 0 end
    if i % 12 == 0 then save() end
    ::continue::
  end
  st.stat.laps = (st.stat.laps or 0) + 1
  st.stat.lastLapSec = L.now() - t0
  st.stat.lastLapCells = #list
  L.log(string.format("Обход %d: %d клеток за %.0f с%s%s.", st.stat.laps, #list, L.now() - t0,
    duo and " (вдвоём)" or " (один)", skipped > 0 and (", пропущено " .. skipped) or ""))
  updatePhase()
  save()
  if L.net.on then sendHB() end
end

---------------------------------------------------------------- определение режима
local function detect()
  L.cropKeysSeen = false
  local s = L.scan()
  if L.cropKeysSeen then return "full", "клетка под роботом" end
  for _, c in ipairs(F.route) do
    if L.tryGo(c.x, c.z, cfg.softWait * 2) then
      s = L.scan()
      if L.cropKeysSeen then return "full", "клетка " .. c.key end
    end
  end
  local c = F.porder[1]
  L.log("Растений с данными не нашёл. Пробная посадка в " .. c.key .. "...")
  local slot = nil
  for sl = 1, L.size() do
    local stc = L.stack(sl)
    if stc and (L.kindOf(stc) == "bag" or isPlantable(sl)) then slot = sl break end
  end
  if not slot then
    L.goP(cfg.pos.input)
    if L.chestSize() then
      local got = L.takeFrom(function(x) local k = L.kindOf(x); return k == "bag" or k == "other" end, 1)
      if got[1] then slot = got[1].slot; st.plantables = st.plantables or {}; st.plantables[slot] = got[1].st.name end
    end
  end
  if not slot then return nil, "нет семян для пробной посадки (положи любые семена в сундук «Семена от игрока»)" end
  L.go(c.x, c.z)
  s = L.scan()
  if s.kind == "air" then L.placeStick(); s = L.scan() end
  if s.kind ~= "stick" and s.kind ~= "crop" then
    return nil, "в " .. c.key .. " не ставится палка (нет грядки?) — блок: " .. tostring(s.block or s.kind)
  end
  L.plant(slot)
  s = L.scan()
  if L.cropKeysSeen then return "full", "пробная посадка" end
  if s.kind == "stick" then
    st.cells = st.cells or {}
    st.cells[c.key] = { planted = L.now(), src = "test" }
    return "fallback", "растение посажено, но геоанализатор не отдаёт crop:* (обычный OpenComputers)"
  end
  return nil, "не удалось проверить (блок: " .. tostring(s.block or s.kind) .. ")"
end

---------------------------------------------------------------- экран: меню и «СЕМЕЧКО ГОТОВО»
local function header()
  print("=== IC2-кропы ВДВОЁМ: робот 1 «СЕМЕНА», v" .. VERSION .. " ===")
end
local function showReady()
  L.bigText({ "СЕМЕЧКО", "ГОТОВО" })
  local f = st.final or {}
  local line = shortName(f.target or "?")
  if f.gr then line = line .. string.format("  Gr %d  Ga %d  Re %d", f.gr, f.ga, f.re) end
  print(line)
  if f.gr == nil then print("(статы робот не видит — резервный режим; проверь мешок Анализатором агрокультур)")
  elseif f.quality == "best" then print("(цель статов не достигнута: это лучший мешок, что выпал)") end
  print("Лучший мешок — в инвентаре робота. Запасные — в сундуке «Готовые семена».")
  print("Новая цель: duo menu")
end
local function targetLine(i, id)
  local sp = D.species[id]
  local marks = ""
  if sp.ore then marks = marks .. " [руда]" end
  if sp.extra then marks = marks .. " *" end
  return string.format("%2d. %s%s", i, shortName(id), marks)
end
local function readLine()
  local ok, line = pcall(io.read)
  if not ok then return nil end
  return line
end
-- меню: вернуть true, если цель выбрана и сохранена
local function chooseTarget()
  local list = D.order
  local per = 12
  local page = 1
  local pages = math.ceil(#list / per)
  while true do
    print("")
    print(string.format("Что выводим? (стр. %d/%d)  [руда] — нужна руда под грядкой, * — не во всех сборках", page, pages))
    for i = (page - 1) * per + 1, math.min(#list, page * per) do print(targetLine(i, list[i])) end
    io.write("Номер и Enter (Enter — дальше, 0 — выход): ")
    local line = readLine()
    if line == nil then return false end
    line = line:gsub("%s", "")
    if line == "0" then return false end
    local n = tonumber(line)
    if not n then
      page = page % pages + 1
    elseif list[n] then
      local id = list[n]
      local sp = D.species[id]
      print("")
      print(D.ru(id) .. "  (tier " .. sp.tier .. ")")
      if sp.needs ~= "" then print("Условия: " .. sp.needs) end
      if #sp.parents > 0 then
        local names = {}
        for _, p in ipairs(sp.parents) do names[#names + 1] = shortName(p) end
        print("Выводится из: " .. table.concat(names, ", ") .. " (" .. sp.chance .. ")")
      end
      print("Положи в «Семена от игрока»: " .. D.startText(id))
      if sp.ore then print("!! ПОД ГРЯДКОЙ (1–3 блока ниже каждой клетки): " .. sp.ore) end
      if sp.extra then print("* Этой культуры может не быть на сервере — проверь в NEI.") end
      print(string.format("Цель: Gr %d, Ga %d, Re 0–%d.", cfg.goalGrowth, cfg.goalGain, cfg.maxResistance))
      io.write("Начать? (y/n): ")
      local a = (readLine() or ""):lower()
      if a == "y" or a == "д" or a == "да" or a == "" then
        startJob(id)
        save()
        return true
      end
    else
      print("Нет такого номера.")
    end
  end
end
-- ждать клавишу до sec секунд: вернуть символ (нижний регистр) или nil
local function waitKey(sec)
  local deadline = computer.uptime() + sec
  while computer.uptime() < deadline do
    local ev, _, ch = event.pull(math.max(0.05, deadline - computer.uptime()), "key_down")
    if ev == "key_down" then
      if ch == 13 then return "enter" end
      if ch and ch > 0 then return string.char(ch):lower() end
    end
  end
  return nil
end

---------------------------------------------------------------- команды
local function init(needRobot)
  cfg = loadCfg()
  st = L.loadState()
  st.stat = st.stat or {}
  st.cells = st.cells or {}
  st.bags = st.bags or {}
  -- состояние версии 1.x
  if st.job and (st.job.phase == "spread" or st.job.phase == "final") then st.job.phase = "top"; st.job.topStarted = L.now() end
  if st.job and st.job.phase == "done" and not st.final then st.job = nil end
  st.jobIndex = nil
  st.clearing = nil
  F = L.buildField(cfg)
  if needRobot then
    local ok, why = L.need()
    if not ok then print(why); return false end
    L.netInit(cfg, "seed")
    L.area = { 0, F.N, 0, F.N - 1 }  -- робот 1: над полем и над своими сундуками (x=0)
    L.onMsg, L.onTick, L.beforeStep = onMsg, onTick, beforeStep
    if not L.loadPos() and st.pos then L.pos.x, L.pos.z, L.pos.f = st.pos[1] or 0, st.pos[2] or 0, st.pos[3] or 0 end
  end
  return true
end

local cmd = (args[1] or "run"):lower()
local AUTO = (args[2] == "auto")
local CMDS = {}

CMDS.help = function()
  header()
  print("duo / duo run      — меню целей или продолжение (Q — остановить после обхода)")
  print("duo menu           — выбрать новую цель")
  print("duo test [nomove]  — проверка робота, связи, сундуков, поля и РЕЖИМА")
  print("duo status         — режим, цель, этап, родители")
  print("duo scan           — пройти поле и показать карту")
  print("duo targets        — все цели и что класть в сундук")
  print("duo path <вид>     — родители и требования вида")
  print("duo goal <вид>     — сделать вид целью без меню")
  print("duo mode auto|full|fallback|semi — режим вручную")
  print("duo enter          — полуавтомат: ввести статы мешков из «Семена от игрока»")
  print("duo home / sethome — домой / «я поставил робота домой»")
  print("duo clear          — снять всё с поля (спросит)")
  print("duo reset          — забыть состояние (поле не трогает)")
  print("duo log            — последние строки журнала")
end

CMDS.targets = function()
  init(false)
  print("Все цели ([руда] — нужна руда/блок под грядкой, * — не во всех сборках IC2):")
  for i, id in ipairs(D.order) do
    print(targetLine(i, id) .. ((st.job and st.job.target == id) and "  <- сейчас" or ""))
    print("     в сундук: " .. D.startText(id))
  end
end

CMDS.path = function()
  init(false)
  local id = D.id(args[2] or "")
  local sp = D.species[id or ""]
  if not sp then print("Неизвестный вид. Список: duo targets"); return end
  print(sp.ru .. "  (tier " .. sp.tier .. ")")
  if #sp.parents > 0 then
    local n = {}
    for _, p in ipairs(sp.parents) do n[#n + 1] = D.ru(p) end
    print("Родители для открытия: " .. table.concat(n, ", "))
  end
  print("Шанс: " .. sp.chance)
  if sp.needs ~= "" then print("Требования: " .. sp.needs) end
  if sp.ore then print("Под грядкой: " .. sp.ore) end
  print("В сундук «Семена от игрока»: " .. D.startText(id))
end

CMDS.status = function()
  init(false)
  header()
  local m, auto = effMode()
  print("Режим: " .. modeRu(m) .. (auto and "  (авто: пока не видел данных растений)" or ""))
  if st.final then print("ГОТОВО: " .. shortName(st.final.target) .. (st.final.gr and string.format(" Gr%d Ga%d Re%d", st.final.gr, st.final.ga, st.final.re) or "")) end
  if not st.job then print("Цель: нет (запусти duo и выбери номер)"); return end
  print("Цель: " .. D.ru(st.job.target) .. "   этап: " .. phaseRu(st.job.phase))
  print(string.format("Цель статов: Gr %d, Ga ≥ %d, Re ≤ %d.  Поле: родителей до %d из %d Р-клеток",
    grCap(), cfg.goalGain, cfg.maxResistance, F.maxP, #F.porder))
  local spare, top = 0, 0
  for _, b in pairs(st.bags or {}) do
    if b.top then top = top + 1 elseif isSpare(b) then spare = spare + 1 end
  end
  print("Мешков у робота: запасных " .. spare .. ", топ " .. top .. "/" .. (1 + cfg.spareTop))
  print("Родители:")
  for _, p in ipairs(parentsList()) do
    local r = p.r
    if r.gr then print(string.format("  %-6s %-22s Gr%2d Ga%2d Re%2d", p.c.key, shortName(r.id), r.gr, r.ga, r.re))
    else print(string.format("  %-6s %-22s рост %.1f мин", p.c.key, shortName(r.id), (r.speed or 0) / 60)) end
  end
  local s = st.stat or {}
  print(string.format("Обходов: %d, оставлено потомков: %d, убрано: %d, сорняков: %d", s.laps or 0, s.kept or 0, s.removed or 0, s.weeds or 0))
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
  pcall(fs.remove, L.STATE)
  pcall(fs.remove, L.STATE .. ".tmp")
  print("Состояние забыто. Поставь робота домой (на зарядку, лицом к полю), введи duo sethome и duo.")
end

CMDS.mode = function()
  init(false)
  local m = (args[2] or ""):lower()
  if m ~= "auto" and m ~= "full" and m ~= "fallback" and m ~= "semi" then print("duo mode auto|full|fallback|semi"); return end
  st.modeOverride = (m ~= "auto") and m or nil
  L.saveState(st)
  print("Режим: " .. m)
end

CMDS.goal = function()
  init(false)
  local id = D.id(args[2] or "")
  if not id or not speciesOk(id) then print("Неизвестный вид. Список: duo targets"); return end
  startJob(id)
  L.saveState(st)
  print("Цель: " .. D.ru(id) .. ". Запусти duo run.")
end

CMDS.sethome = function()
  init(false)
  st.pos = { 0, 0, 0 }
  L.pos.x, L.pos.z, L.pos.f = cfg.pos.home[1], cfg.pos.home[2], 0
  L.savePos()
  L.saveState(st)
  print("Запомнил: робот дома (над зарядкой), смотрит в сторону поля.")
end

CMDS.home = function()
  if not init(true) then return end
  L.goP(cfg.pos.home); L.faceHome(); save()
  print("Дома.")
end

CMDS.scan = function()
  if not init(true) then return end
  print("Обхожу поле " .. F.N .. "×" .. F.N .. " ...")
  local rows = {}
  for _, c in ipairs(F.route) do
    local s = L.tryGo(c.x, c.z, cfg.softWait * 2) and L.scan() or { kind = "unknown" }
    local ch = ({ air = ".", stick = "#", weed = "w", other = "?", unknown = "!" })[s.kind] or "C"
    rows[c.z] = rows[c.z] or {}
    rows[c.z][c.x] = ch
    if s.kind == "crop" then print(string.format("  %-6s %-22s Gr%s Ga%s Re%s размер %s/%s", c.key, shortName(s.id),
      tostring(s.gr), tostring(s.ga), tostring(s.re), tostring(s.size), tostring(s.maxSize))) end
  end
  L.goP(cfg.pos.home); L.faceHome(); save()
  print("Карта (x вправо = от дома вперёд, строки = z): . пусто, # палка, C растение, w сорняк, ? другой блок")
  for z = 0, F.N - 1 do
    local line = ""
    for x = 1, F.N do line = line .. ((rows[z] and rows[z][x]) or " ") end
    print(string.format("z=%2d  %s", z, line))
  end
  if L.cropKeysSeen then print("Геоанализатор отдаёт вид и статы: ПОЛНЫЙ режим доступен.") end
end

CMDS.test = function()
  header()
  print("1) Компоненты")
  for _, n in ipairs({ "robot", "inventory_controller", "geolyzer", "modem", "gpu", "internet", "chunkloader" }) do
    print(string.format("   %-22s %s", n, require("component").isAvailable(n) and "ЕСТЬ" or "нет"))
  end
  if not init(true) then
    print("Без робота, Контроллера инвентаря и Геоанализатора (улучшение в роботе) работа невозможна.")
    return
  end
  print("2) Инвентарь робота: " .. L.size() .. " слотов" .. (L.size() < 16 and "  (мало! поставь Улучшение «Инвентарь»)" or ""))
  print(string.format("   Энергия: %d%%", math.floor(L.energyFrac() * 100)))
  print(string.format("   палки: %d, Weed-EX: %d, удобрение: %d, гидр. ячейки: %d, тяпка: %d",
    L.count("stick"), L.count("weedex"), L.count("fert"), L.count("hydr"), L.count("trowel")))
  print("3) Под роботом сейчас:")
  local s = L.scan()
  for k, v in pairs(s.raw or {}) do print(string.format("     %s = %s", tostring(k), tostring(v))) end
  if args[2] == "nomove" then
    print(L.cropKeysSeen and "РЕЖИМ: ПОЛНЫЙ (данные растения читаются)" or "Без движения режим не определить (нет растения под роботом).")
    return
  end
  print("4) Сервисная колонка (робот проедет над ней)")
  local names = { home = "Зарядное устройство (дом)", supply = "Сундук «Снабжение»", output = "Сундук «Готовые семена»",
    trash = "Сундук «Мусор»", input = "Сундук «Семена от игрока»", scan = "Сундук «На анализ»" }
  for _, k in ipairs({ "home", "supply", "output", "trash", "input", "scan" }) do
    L.goP(cfg.pos[k])
    local b = L.scan()
    local inv = L.chestSize()
    print(string.format("   %-28s (%d,%d): %s%s", names[k], cfg.pos[k][1], cfg.pos[k][2], tostring(b.block or b.kind),
      inv and (" — инвентарь " .. inv .. " слотов") or ""))
  end
  print("5) Определяю режим (обход поля, при необходимости пробная посадка)...")
  local m, why = detect()
  if m then st.detected = m end
  L.goP(cfg.pos.home); L.faceHome(); save()
  if m == "full" then
    print("РЕЖИМ: ПОЛНЫЙ — геоанализатор отдаёт вид и Growth/Gain/Resistance (" .. tostring(why) .. ").")
  elseif m == "fallback" then
    print("РЕЖИМ: РЕЗЕРВНЫЙ — " .. tostring(why) .. ".")
    print("Вид робот узнаёт по урожаю, статы — только косвенно (скорость роста).")
    print("Для точных статов: duo mode semi + Анализатор агрокультур (см. гайд).")
  else
    print("РЕЖИМ НЕ ОПРЕДЕЛЁН: " .. tostring(why))
    print("duo всё равно можно запускать: робот переключится сам, как только увидит данные растения.")
  end
end

CMDS.enter = function()
  if not init(true) then return end
  L.goP(cfg.pos.input)
  local list = L.listChest()
  if not list then print("Под точкой «Семена от игрока» нет сундука."); return end
  st.entered = st.entered or {}
  local n = 0
  for _, e in ipairs(list) do
    if L.kindOf(e.st) == "bag" then
      n = n + 1
      io.write(string.format("Слот %d: %s. Введи Gr Ga Re (например 21 31 0), Enter — пропустить: ", e.slot, tostring(e.st.label)))
      local line = readLine() or ""
      local gr, ga, re = line:match("(%d+)%D+(%d+)%D+(%d+)")
      if gr then
        st.entered[e.slot] = { gr = tonumber(gr), ga = tonumber(ga), re = tonumber(re), label = e.st.label, id = D.idFromLabel(e.st.label) }
      end
    end
  end
  L.goP(cfg.pos.home); L.faceHome(); save()
  print(n == 0 and "В сундуке нет мешков семян." or "Сохранил. Робот возьмёт эти мешки при следующем обходе (режим semi).")
end

CMDS.clear = function()
  if not init(true) then return end
  io.write("Снять ВСЕ растения и палки с поля? Мешки родителей цели уйдут в «Готовые семена». (y/n): ")
  local a = (readLine() or ""):lower()
  if a ~= "y" and a ~= "д" then print("Отмена."); return end
  clearField(st.job ~= nil)
  L.goP(cfg.pos.home); L.faceHome(); save()
  print("Поле очищено.")
end

local function warnings()
  local w = {}
  if not L.MODEM then w[#w + 1] = "НЕТ БЕСПРОВОДНОЙ КАРТЫ: работаю один"
  elseif not partnerOn() then w[#w + 1] = "НЕТ СВЯЗИ С ПОМОЩНИКОМ: палки и сорняки делаю сам" end
  if L.countFast("stick") < 4 then w[#w + 1] = "НЕТ ПАЛОК: положи в «Снабжение»" end
  if L.energyFrac() < cfg.chargeBelow then w[#w + 1] = "МАЛО ЭНЕРГИИ: проверь зарядку" end
  if not partnerOn() and cfg.useWeedEx and L.countFast("weedex") == 0 then w[#w + 1] = "НЕТ WEED-EX в «Снабжении»" end
  if L.alerts.nomat and L.now() - L.alerts.nomat < 1800 then w[#w + 1] = "НЕЧЕГО САЖАТЬ: семена в «Семена от игрока»" end
  if L.alerts.invfull and L.now() - L.alerts.invfull < 300 then w[#w + 1] = "СУНДУКИ ПОЛНЫ: освободи «Готовые»/«Мусор»" end
  if partnerOn() and P.warn and P.warn ~= "" then w[#w + 1] = "ПОМОЩНИК: " .. P.warn end
  return w
end
local lastWarnCount = -1
drawDash = function()
  if not L.dashDue() then return end
  local st2 = st.stat or {}
  local lines = {
    string.format("Цель: %s   этап: %s", target() and shortName(target()) or "-", phaseRu(phase())),
    string.format("Режим: %s   обход %d, клетка %d/%d", effMode() == "full" and "ПОЛНЫЙ" or "РЕЗЕРВНЫЙ", (st2.laps or 0) + 1, st.lapI or 0, st.lapN or 0),
    string.format("Помощник: %s   заряд %d%%   палок %d", partnerOn() and ("на связи, проходов " .. (P.pass or 0)) or "НЕТ",
      math.floor(L.energyFrac() * 100), L.countFast("stick")),
    string.format("Прошлый обход: %s с, %s клеток", tostring(st2.lastLapSec and math.floor(st2.lastLapSec) or "-"), tostring(st2.lastLapCells or "-")),
  }
  local w = warnings()
  L.dash("СЕМЕНА", lines, w, #w ~= lastWarnCount)
  lastWarnCount = #w
end

local function runLoop()
  L.dashStart()
  L.pump(cfg.hbEvery + 1)  -- услышать помощника до первого обхода
  chargeIfNeeded()
  resync()
  local m, auto = effMode()
  if auto then print("Режим: авто — определю по первому посаженному растению.  Q — остановиться после обхода.")
  else print("Режим: " .. modeRu(m) .. ".  Q — остановиться после обхода.") end
  L.stopRequested = false
  while not L.stopRequested do
    if phase() == "finish" then
      local ok, res = pcall(finish)
      if ok and res then L.dashStop(); if L.net.on then sendHB() end; showReady(); return end
      if not ok then
        if tostring(res):find("interrupted") then error(res, 0) end
        L.log("ОШИБКА при сборе поля: " .. tostring(res)); save(); L.sleep(10)
      end
    else
      local ok, err = pcall(lap)
      if not ok then
        if tostring(err):find("interrupted") then L.stopRequested = true; break end
        L.log("ОШИБКА в обходе: " .. tostring(err))
        save()
        L.sleep(10)
        pcall(function() L.goP(cfg.pos.home) end)
      end
      if L.stopRequested then break end
      if phase() ~= "finish" then
        local hok, herr = pcall(function() L.goP(cfg.pos.home); L.faceHome() end)
        if not hok then
          if tostring(herr):find("interrupted") then L.stopRequested = true; break end
          L.log("Не доехал домой: " .. tostring(herr)); L.sleep(10)
        end
        save()
        L.sleep(cfg.lapPause)
        -- одинаковый темп: если помощник за последние syncLaps обходов не закончил ни одного прохода —
        -- подождать его (не дольше syncWait), чтобы робот 1 не убегал вперёд
        if partnerOn() and (cfg.syncWait or 0) > 0 then
          st.passHist = st.passHist or {}
          local h = st.passHist
          local n = math.max(1, cfg.syncLaps or 2)
          local p0 = h[1]
          if #h >= n and p0 ~= nil and (P.pass or 0) <= p0 then
            L.log("Жду помощника (одинаковый темп)...")
            local tw = L.now()
            L.pump(cfg.syncWait, function() return not partnerOn() or (P.pass or 0) > p0 or L.stopRequested end)
            st.stat.syncWaitSec = (st.stat.syncWaitSec or 0) + (L.now() - tw)
          end
          h[#h + 1] = P.pass or 0
          while #h > n do table.remove(h, 1) end
        end
      end
    end
  end
  pcall(function() L.goP(cfg.pos.home); L.faceHome() end)
  save()
  L.dashStop()
  print("Остановлен. Состояние сохранено: duo продолжит с того же места.")
end

CMDS.run = function()
  if not init(true) then return end
  header()
  -- если стоим над зарядкой — мы дома (после рестарта сервера позиция могла сбиться)
  local under = L.scan()
  if under.block and under.block:lower():find("charger") then
    L.pos.x, L.pos.z = cfg.pos.home[1], cfg.pos.home[2]; L.savePos()
  end
  if st.final then
    if L.find("bag") then showReady(); return end
    print("Семечко «" .. shortName(st.final.target) .. "» уже забрали из робота.")
    if AUTO then print("Новая цель: duo menu"); return end
    st.final = nil; st.job = nil; save()
  end
  if not st.job or phase() == "done" then
    if AUTO then print("Цель не выбрана: введи duo и выбери номер."); return end
    if not chooseTarget() then print("Выход."); return end
  elseif not AUTO then
    print("Продолжаю: " .. shortName(target()) .. ", этап: " .. phaseRu(phase()) .. ".")
    print("Enter — продолжить, M — выбрать другую цель (сам продолжу через " .. cfg.resumeWait .. " с).")
    local k = waitKey(cfg.resumeWait)
    if k == "m" or k == "ь" then
      if not chooseTarget() then print("Выход."); return end
    end
  end
  runLoop()
end

CMDS.menu = function()
  if not init(true) then return end
  header()
  if st.final and L.find("bag") then print("В роботе лежит готовое семечко — забери его, прежде чем выводить новое.") end
  if not chooseTarget() then print("Выход."); return end
  runLoop()
end

local fn = CMDS[cmd]
if not fn then print("Неизвестная команда: " .. cmd); CMDS.help(); return end
local ok, err = pcall(fn)
if not ok then
  if tostring(err):find("interrupted") then print("Прервано."); if st then pcall(save) end return end
  print("Ошибка: " .. tostring(err))
  if cmd == "run" and AUTO then error(err, 0) end  -- run.lua перезапустит
end
