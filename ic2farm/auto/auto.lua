-- auto.lua (ic2farm) : режимы «3x3 вывод семян» и «9x9 вывод семян». Основа — АВТО 9x9 1.0.1 (ic2auto).
-- ic2farm: поле готовит ИГРОК по инструкции с ПК, робот только проверяет его (farm_check.lua) и работает.
-- Делает всё сам: расчищает и строит поле 9x9 (земля, руда под грядкой, вспашка), выводит культуру по
-- цепочке (например адский нарост -> хмель -> кофе), качает гены до 23/31/0-1 и кладёт топ-мешки в сундук 2.
-- Запуск:  auto            — выбрать культуру и начать (или продолжить)
--          auto plan <id>  — показать план и список для сундука 1
--          auto help       — команды
-- Обычно управляется с ПК (пульт crops_net): на роботе введи  crops
local args = { ... }
local computer = require("computer")
local event = require("event")
local sides = require("sides")

local function loadLib()
  local fn, err = loadfile((FARM_HOME or "/home/farm") .. "/auto/auto_lib.lua")
  if not fn then fn, err = loadfile("auto_lib.lua") end
  if not fn then error("нет auto_lib.lua: " .. tostring(err), 0) end
  return fn()
end
local L = loadLib()
local D, PL = L.D, L.PL
local VERSION = L.VERSION
L.oreMetal = PL.ORE

---------------------------------------------------------------- настройки
local cfg
local DEFPOS = { home = { 0, 0 }, supply = { 0, 1 }, output = { 0, 2 }, trash = { 0, 3 }, store = { 0, 4 }, side = { 0, 5 } }
local function loadCfg()
  local c = {}
  if type(FARM_CFG) == "table" then for k, v in pairs(FARM_CFG) do c[k] = v end end
  c.pos = type(c.pos) == "table" and c.pos or {}
  for k, v in pairs(DEFPOS) do if type(c.pos[k]) ~= "table" then c.pos[k] = v end end
  local def = { fieldSize = 9, goalGrowth = 23, goalGain = 31, maxResistance = 1, goalParents = 2, topBags = 3,
    topWait = 180, stepParents = 6, storeKeep = 8, keepAncestors = 12, reserveBags = 4, mutWait = 20, mutBags = 4, clearAbove = 3, dirtKeep = 128,
    maxFill = 3, chargeBelow = 0.3, lapPause = 15, sticksMin = 48, useWeedEx = true, fertilizeBelow = 40,
    hydrateBelow = 60, matureTimeout = 45, stockEvery = 300, needWait = 30, blockWait = 120, chestWait = 30,
    sideKeep = 16 }   -- sideKeep: сколько мешков одного побочного вида класть в сундук 5 (дальше — в мусор, но в списке считаются)
  for k, v in pairs(def) do if c[k] == nil then c[k] = v end end
  c.goalGrowth = math.min(23, tonumber(c.goalGrowth) or 23)
  c.clearAbove = math.max(2, math.min(4, math.floor(tonumber(c.clearAbove) or 3)))
  c.maxFill = math.max(1, math.min(3, math.floor(tonumber(c.maxFill) or 3)))
  L.blockWait = tonumber(c.blockWait) or 120
  -- поле 3x3: 5 мест для родителей (4 угла + центр) — шаг цепочки засчитывается раньше
  local nP = (c.fieldSize <= 3) and 5 or 41
  c.stepParents = math.max(2, math.min(tonumber(c.stepParents) or 6, nP - 1))
  return c
end

local st, F
local function save()
  st.pos = { L.pos.x, L.pos.z, L.pos.f, L.pos.h }
  st.version = VERSION
  L.saveState(st)
end
local function short(id) return PL.short(D, id) end

---------------------------------------------------------------- цель, план, шаги
local function target() return st.job and st.job.target end
local function steps() return (st.plan and st.plan.steps) or {} end
-- текущий шаг: { id = вид, from = предок } ; без цепочки — сама цель
local function curStep()
  local s = steps()
  local i = st.job and st.job.step or 1
  if #s == 0 then return { id = target(), from = st.plan and st.plan.source ~= target() and st.plan.source or nil }, 0, 0 end
  if i > #s then i = #s end
  return s[i], i, #s
end
local function stepTarget() return curStep().id end
local function isFinalStep() local _, i, n = curStep(); return n == 0 or i >= n end
local function sub() return st.job and st.job.sub or "discover" end
local function grCap() return cfg.goalGrowth end
local countOnField
-- можно ли держать вид родителем сейчас
local function allowedParent(id)
  if id == nil then return false end
  local S = stepTarget()
  if id == S then return true end
  local cs = curStep()
  if cs.from and id == cs.from then
    if sub() == "discover" then return true end
    return countOnField(S) < math.max(4, cfg.goalParents)
  end
  -- после смены плана: любой вид, из которого выводится S, тоже годится в родители, пока S мало
  if sub() == "discover" and PL.chance(D, S, id) and countOnField(S) < cfg.stepParents then return true end
  return false
end
-- вид из более раннего шага цепочки (его потомки — просто копии, не «мутация»)
local function isAncestor(id)
  if id == nil or not st.plan then return false end
  if st.plan.source == id then return true end
  local _, i = curStep()
  for k, s in ipairs(steps()) do if k < i and (s.id == id or s.from == id) then return true end end
  return false
end
local function score(r)
  if not r or r.gr == nil then return nil end
  if r.gr > grCap() then return -1000 end
  return (r.ga or 0) + math.min(r.gr, grCap()) - 4 * math.max(0, (r.re or 0) - cfg.maxResistance) - (r.re or 0) * 0.1
end
local function goalOk(r)
  return r and r.id == target() and r.gr and r.gr == grCap() and r.ga and r.ga >= cfg.goalGain and r.re and r.re <= cfg.maxResistance
end
-- виды, которые есть в плане (их мешки — в «Запас», не в мусор)
local function inPlan(id)
  if id == nil then return false end
  if id == target() then return true end
  if st.plan and st.plan.source == id then return true end
  for _, s in ipairs(steps()) do if s.id == id or s.from == id then return true end end
  return false
end

---------------------------------------------------------------- клетки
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
function countOnField(id)
  local n = 0
  for _, p in ipairs(parentsList()) do if p.r.id == id then n = n + 1 end end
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
    if not (r and (r.id or r.planted)) then n = n + 1 end
  end
  return n
end
local function rebuildField()
  F = L.buildField(cfg, st.skip)
end

---------------------------------------------------------------- мешки (журнал слотов робота)
local function bags()
  st.bags = st.bags or {}
  for slot in pairs(st.bags) do
    local s = L.stack(slot)
    if not s or L.kindOf(s) ~= "bag" then st.bags[slot] = nil end
  end
  return st.bags
end
local function bagScore(b) return (b.gr and score(b)) or -999 end
local function isSpare(b) return not b.out and not b.junk and not b.top and not b.store end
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
  st.bags = st.bags or {}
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
local function isPlantable(slot)
  local want = st.plantables and st.plantables[slot]
  if not want then return false end
  local s = L.stack(slot)
  if not s or (want ~= true and s.name ~= want) then st.plantables[slot] = nil; return false end
  return true
end
local function seedSpecies(s) -- вид семени-предмета (тростник, адский нарост, кофейные зёрна...)
  if not s then return nil end
  local id = D.fromSeed(s.name, s.label)
  if id and D.species[id] and D.species[id].base then return id end
  return nil
end

---------------------------------------------------------------- «Намутилось»
local MUT
local function mutList() MUT = MUT or L.loadMut(); MUT.l = MUT.l or {}; return MUT end
-- одна запись на вид в рамках цели: сколько раз выпал, сколько мешков, лучшие гены, когда впервые/последний раз
local function addMut(id, s, nBags)
  local m = mutList()
  local e
  for _, x in ipairs(m.l) do if x.id == tostring(id) and x.tg == target() then e = x end end
  local first = e == nil
  if not e then
    e = { id = tostring(id), ru = short(id), t = L.realNow(), up = math.floor(L.now()), n = 0, c = 0, tg = target() }
    m.l[#m.l + 1] = e
  end
  e.c = (e.c or 0) + 1
  e.n = (e.n or 0) + (nBags or 0)
  e.last = L.realNow()
  if s and s.gr and (not e.gr or (s.ga or 0) + (s.gr or 0) > (e.ga or 0) + (e.gr or 0)) then e.gr, e.ga, e.re = s.gr, s.ga, s.re end
  while #m.l > 100 do table.remove(m.l, 1) end
  m.total = (tonumber(m.total) or 0) + 1
  L.saveMut(m)
  st.mutN = #m.l
  if first then
    L.log(string.format("*** НАМУТИЛОСЬ: %s  %s/%s/%s — мешков %d -> сундук %s", short(id), tostring(s and s.gr), tostring(s and s.ga),
      tostring(s and s.re), nBags or 0, inPlan(id) and "4 «Запас» (нужен по плану)" or "5 «Побочные семена»"))
  end
  return e
end
-- ПОБОЧНЫЕ СЕМЕНА: вид не тот, что выводим (и не нужен по плану) — не в мусор, а в сундук 5 «Побочные семена»
local function sideInfo(s)
  st.sideIn = st.sideIn or {}
  if (st.sideIn[s.id] or 0) >= cfg.sideKeep then return { junk = true, sideTr = s.id } end
  return { id = s.id, gr = s.gr, ga = s.ga, re = s.re, side = true }
end
local function sideNote(s, slots, info)
  if not (info and (info.side or info.sideTr)) then return end
  local n = #(slots or {})
  st.sideIn = st.sideIn or {}
  if info.side then st.sideIn[s.id] = (st.sideIn[s.id] or 0) + n end
  if n > 0 then L.log("Побочные семена: " .. short(s.id) .. " " .. tostring(s.gr) .. "/" .. tostring(s.ga) .. "/" .. tostring(s.re) .. " — мешков " .. n ..
    (info.side and " -> сундук 5 «Побочные семена»" or " (этого вида в сундуке 5 уже " .. cfg.sideKeep .. " — в мусор)")) end
  if FARM_SIDE then pcall(FARM_SIDE, { id = s.id, ru = short(s.id), gr = s.gr, ga = s.ga, re = s.re, n = n, ch = info.side and 5 or 3 }) end
end
-- не нужен по плану: побочный (не цель, не сорняк, гены видны) — в сундук 5; иначе в мусор
local function spareInfo(s)
  if s and s.id and s.id ~= "weed" and s.id ~= target() and s.gr then return sideInfo(s) end
  return { junk = true }
end
local function mutBagsSoFar(id)
  for _, x in ipairs(mutList().l) do if x.id == tostring(id) and x.tg == target() then return x.n or 0 end end
  return 0
end

---------------------------------------------------------------- названия
local CHEST_RU = { supply = "1 «Всё для робота»", output = "2 «Готовые семена»", trash = "3 «Мусор»", store = "4 «Запас»", side = "5 «Побочные семена»" }
local function kindRu(k)
  local T = { stick = "палки для культур (Crop Sticks)", dirt = "земля (Dirt)", hoe = "мотыга", shovel = "лопата",
    pickaxe = "кирка", axe = "топор", weedex = "Weed-EX", fert = "удобрение (Fertilizer)", hydr = "гидратирующие ячейки",
    filler = "булыжник или земля (засыпать яму)" }
  if T[k] then return T[k] end
  if type(k) == "string" and k:sub(1, 4) == "ore:" then
    local sp = D.species[k:sub(5)]
    return "руда для " .. short(k:sub(5)) .. ": " .. tostring(sp and sp.ore or "руда")
  end
  if type(k) == "string" and k:sub(1, 5) == "seed:" then
    local id = k:sub(6)
    local sp = D.species[id] or {}
    return "семена: " .. tostring(sp.seed or sp.start or short(id))
  end
  return tostring(k)
end

---------------------------------------------------------------- остановка
local STOP = setmetatable({}, { __tostring = function() return "STOP" end })
local function checkStop() if L.stopRequested then error(STOP, 0) end end

---------------------------------------------------------------- заряд
local function chargeIfNeeded(force)
  if not force and L.energyFrac() >= cfg.chargeBelow then return end
  L.log(string.format("Заряд %d%% — еду на зарядку.", math.floor(L.energyFrac() * 100)))
  L.goP(cfg.pos.home); L.faceHome()
  local t0 = L.now()
  while L.energyFrac() < 0.95 and L.now() - t0 < 900 and not L.stopRequested do L.sleep(3) end
  if L.energyFrac() < 0.5 then L.alert("charge", "Зарядка идёт медленно: проверь Зарядное устройство под домом (энергия, рычаг).", 600) end
end
-- на глубине (подготовка): заряд проверяем до спуска
local function chargeLow() if L.energyFrac() < cfg.chargeBelow * 0.7 then chargeIfNeeded(true) end end

---------------------------------------------------------------- сундуки: кэш и взять
-- Кэш содержимого сундуков. Сундук 1 пополняет игрок — его робот перечитывает, когда сам рядом или когда
-- чего-то не хватает. В сундук 4 «Запас» кладёт только робот — туда он едет, только если там точно есть нужное.
local CC = {}
local function noteChest(ch, list)
  if not list then CC[ch] = nil; return end
  local kinds = {}
  for _, e in ipairs(list) do local k = L.kindOf(e.st); if k then kinds[k] = (kinds[k] or 0) + (e.st.size or 1) end end
  CC[ch] = { at = L.now(), kinds = kinds, list = list }
end
local function fresh(ch) local c = CC[ch]; return c and L.now() - c.at < cfg.stockEvery and L.now() >= c.at end
local function storeMayHave(kind)
  if CC.store then return (CC.store.kinds[kind] or 0) > 0 end
  return st.storeUsed == true
end
-- взять сразу несколько видов за одну поездку: list = { {kind=, want=, pred=, opt=} }.
-- opt — «по желанию»: если сундук 1 недавно смотрели и этого там нет, ради него не ехать.
local function fetch(list)
  local have0, got = {}, {}
  for _, e in ipairs(list) do if not L.TOOLS[e.kind] then have0[e.kind] = have0[e.kind] or L.count(e.kind) end end
  local function left(e) return e.want - (got[e.kind] or 0) end
  for _, ch in ipairs({ "supply", "store" }) do
    local todo = {}
    for _, e in ipairs(list) do
      if left(e) > 0 then
        if ch == "supply" then
          if not (e.opt and fresh("supply") and (CC.supply.kinds[e.kind] or 0) == 0) then todo[#todo + 1] = e end
        elseif storeMayHave(e.kind) then todo[#todo + 1] = e end
      end
    end
    if #todo > 0 then
      L.goP(cfg.pos[ch])
      if L.chestSize() then
        L.takeFrom(function(s, cs)
          local k = L.kindOf(s)
          for _, e in ipairs(todo) do
            if e.kind == k and left(e) > 0 and not (L.TOOLS[k] and L.toolWorn(s)) and (not e.pred or e.pred(s, cs)) then
              local n = math.min(s.size or 1, left(e))
              got[k] = (got[k] or 0) + n
              return n
            end
          end
          return false
        end)
        noteChest(ch, L.lastList)
      else
        L.alert("nochest" .. ch, "Нет сундука " .. CHEST_RU[ch] .. " (x=" .. cfg.pos[ch][1] .. ", z=" .. cfg.pos[ch][2] .. ").", 600)
      end
    end
  end
  for k in pairs(have0) do got[k] = L.count(k) - have0[k] end
  return got
end
local function takeKind(kind, want, pred, opt)
  if want <= 0 then return 0 end
  return fetch({ { kind = kind, want = want, pred = pred, opt = opt } })[kind] or 0
end

local function showNeed(text)
  local t = L.bigLines("НЕ ХВАТАЕТ")
  t[#t + 1] = ""
  t[#t + 1] = "Роботу не хватает: " .. text
  t[#t + 1] = "Положите это в сундук 1 «Всё для робота» (у зарядки, первый от робота)."
  t[#t + 1] = "Робот проверяет каждые " .. cfg.needWait .. " с и продолжит сам."
  L.show(t)
end
-- есть ли нужное; если нет — взять из «Запаса», потом из сундука 1; если и там нет — ждать с надписью.
-- minHave — сколько минимум должно быть; want — сколько хорошо бы иметь
local function have(kind)
  if L.TOOLS[kind] then return L.findTool(kind) and 1 or 0 end
  return L.count(kind)
end
local function ensure(kind, minHave, want, pred)
  want = math.max(want or minHave, minHave)
  if have(kind) >= minHave then return true end
  local waited = false
  while true do
    takeKind(kind, want - have(kind), pred)
    if have(kind) >= minHave then
      if st.need then L.log("Взял: " .. kindRu(kind) .. ". Продолжаю работу."); st.need = nil; save() end
      return true
    end
    local text = kindRu(kind) .. ((not L.TOOLS[kind] and minHave > 1) and (" (нужно ещё " .. (minHave - have(kind)) .. " шт.)") or "")
    if kind == "stick" then text = kindRu(kind) .. " — кончились, положи 4–8 стаков" end
    if not waited or not st.need or st.need.k ~= kind then
      st.need = { k = kind, t = text, at = L.now() }
      L.log("!! Роботу не хватает: " .. text .. ". Положите это в сундук 1 «Всё для робота».")
      save()
    end
    waited = true
    L.alert("need" .. kind, "Роботу не хватает: " .. text .. ". Положите это в сундук 1.", 600)
    L.goP(cfg.pos.home); L.faceHome()
    showNeed(text)
    L.sleep(cfg.needWait)
    checkStop()
  end
end

---------------------------------------------------------------- сундуки: выгрузка
local function isWeedItem(s)
  local n = D.lower(tostring(s.name) .. " " .. tostring(s.label))
  return (n:find("weed") or n:find("сорняк")) and not n:find("weedex") and not n:find("weed%-ex")
end
local function prepActive() return not (st.prep and st.prep.done) end
local function neededOre(k)
  for _, v in pairs(st.layers or {}) do if v == k then return true end end
  return false
end
-- куда девать предмет: keep | output | store | trash
local function destOf(s, slot, acc)
  local k = L.kindOf(s)
  if k == "bag" then
    local b = st.bags and st.bags[slot]
    if not b then return "store" end
    if b.out then return "output" end
    if b.side then return st.sideMissing and "store" or "side" end   -- нет сундука 5 — в 4 «Запас»
    if b.junk then return "trash" end
    if b.store then
      local id = b.id or "?"
      acc["sb:" .. id] = (acc["sb:" .. id] or 0) + 1
      local inChest = 0
      for _, r in pairs(st.store or {}) do if r.id == b.id then inChest = inChest + 1 end end
      local lim = (b.id == target() or b.id == stepTarget()) and cfg.storeKeep * 2 or cfg.storeKeep
      if acc["sb:" .. id] + inChest > lim then return "trash" end
      return "store"
    end
    return "keep"
  end
  local function limit(n)
    acc[k] = (acc[k] or 0) + (s.size or 1)
    return acc[k] <= n
  end
  if L.TOOLS[k] then
    if L.toolWorn(s) then return "trash" end
    return limit(2) and "keep" or "store"
  end
  if k == "stick" then return limit(256) and "keep" or "store" end
  if k == "weedex" or k == "fert" or k == "hydr" then return "keep" end
  if k == "trowel" then return "store" end
  if k == "dirt" then return limit(prepActive() and cfg.dirtKeep or 32) and "keep" or "store" end
  if k:sub(1, 4) == "ore:" then return (prepActive() and neededOre(k)) and "keep" or "store" end
  if k == "filler" then return (prepActive() and limit(64)) and "keep" or "trash" end
  if isPlantable(slot) then return "keep" end
  local sid = seedSpecies(s)
  if sid then return "store" end
  if not isWeedItem(s) and D.fromDrop(s.name, s.label) then return "store" end   -- урожай (смола, хмель...)
  return "trash"
end
local function plan_dest()
  local acc, t, any = {}, {}, {}
  for slot = 1, L.size() do
    local s = L.stack(slot)
    if s then
      local d = destOf(s, slot, acc)
      t[slot] = d
      any[d] = (any[d] or 0) + 1
    end
  end
  return t, any
end
local function storeBags(dest)
  local free = L.freeChestSlots()
  st.store = st.store or {}
  for slot = 1, L.size() do
    if dest[slot] == "store" then
      local s = L.stack(slot)
      if s and L.kindOf(s) == "bag" then
        local b = st.bags[slot] or {}
        local cs = L.dropSlotTo(slot, free)
        if cs then
          st.store[cs] = { id = b.id, gr = b.gr, ga = b.ga, re = b.re, label = s.label }
          st.bags[slot] = nil
        end
      end
    end
  end
end
local function dumpAll(force)
  bags()
  local dest, any = plan_dest()
  local nOut = (any.output or 0) + (any.store or 0) + (any.trash or 0) + (any.side or 0)
  if not force and nOut < 6 and L.freeSlots() > 4 then return end
  local over = {}
  for _, ch in ipairs({ "output", "side", "store", "trash" }) do
    if (any[ch] or 0) > 0 then
      L.goP(cfg.pos[ch])
      if not L.chestSize() then
        if ch == "side" then
          st.sideMissing = true
          L.alert("nochestside", "Нет сундука 5 «Побочные семена» (справа после сундука 4) — побочные семена кладу в сундук 4 «Запас».", 900)
          dest, any = plan_dest()
        else
          L.alert("nochest" .. ch, "Нет сундука " .. CHEST_RU[ch] .. ".", 300)
        end
      else
        if ch == "side" and st.sideMissing then st.sideMissing = nil; dest, any = plan_dest() end
        if ch == "store" then storeBags(dest); st.storeUsed = true end
        L.dumpTo(function(s, slot) return dest[slot] == ch and not (ch == "store" and L.kindOf(s) == "bag") end,
          function(slot) if st.bags then st.bags[slot] = nil end end)
        if ch == "store" then noteChest("store", L.listChest()) end
        local left = false
        local nd, na = plan_dest()
        for slot in pairs(over) do if nd[slot] == "store" then nd[slot] = "trash"; na.trash = (na.trash or 0) + 1 end end
        for slot, d in pairs(nd) do if d == ch then left = true end end
        if left and ch == "store" then
          -- «Запас» полон: лишнее — в мусор (робот не встаёт из-за запаса)
          L.alert("fullstore", "Сундук 4 «Запас» полон — лишнее кладу в сундук 3 «Мусор». Освободи сундук 4.", 900)
          for slot, d in pairs(nd) do if d == "store" then nd[slot] = "trash"; over[slot] = true; na.trash = (na.trash or 0) + 1 end end
        elseif left and ch == "side" then
          L.alert("fullside", "Сундук 5 «Побочные семена» полон — побочные семена кладу в сундук 4 «Запас». Освободи сундук 5.", 900)
          for slot, d in pairs(nd) do if d == "side" then nd[slot] = "store"; na.store = (na.store or 0) + 1; if st.bags[slot] then st.bags[slot].side = nil; st.bags[slot].store = true end end end
        elseif left and ch == "trash" then
          -- «Мусор» полон: выбросить мусор на землю у сундука 3 (сам исчезнет через 5 минут), работу не стопорить
          L.alert("fulltrash", "Сундук 3 «Мусор» полон — мусор выбрасываю на землю (исчезнет сам). Совет: поставь на место сундука 3 мусорку (Trash Can).", 1800)
          local prev = L.R.select()
          for slot, d in pairs(nd) do
            if d == "trash" then
              L.R.select(slot)
              if L.R.dropUp() and L.R.count(slot) == 0 then if st.bags then st.bags[slot] = nil end; nd[slot] = nil end
            end
          end
          L.R.select(prev)
        elseif left then
          L.alert("full" .. ch, "Сундук " .. CHEST_RU[ch] .. " полон — освободи его.", 300)
        end
        dest, any = nd, na
      end
    end
  end
  save()
end
-- инвентарь почти полон и сундуки не принимают — ждём с сообщением
local function dump(force)
  dumpAll(force)
  while L.freeSlots() < 2 do
    -- всё, что осталось, робот «держит»: лишние запасные мешки — в «Запас» (или мусор)
    local _, any = plan_dest()
    if (any.output or 0) + (any.store or 0) + (any.trash or 0) + (any.side or 0) == 0 then
      local list = {}
      for slot, b in pairs(bags()) do if (isSpare(b) or b.cand) and not b.top then list[#list + 1] = { slot = slot, sc = bagScore(b) } end end
      table.sort(list, function(a, b) return a.sc < b.sc end)
      for i = 1, math.min(#list, 4) do local b = st.bags[list[i].slot]; b.cand = nil; b.store = true end
      if #list > 0 then dumpAll(true) end
      if L.freeSlots() >= 2 then break end
    end
    checkStop()
    st.need = { k = "space", t = "место в сундуках (полны 2, 3 или 4)" }
    L.alert("invfull", "Инвентарь робота полон, а сундуки не принимают. Освободи сундуки 2/3/4 — жду.", 300)
    L.goP(cfg.pos.home)
    L.sleep(cfg.chestWait)
    dumpAll(true)
  end
  if st.need and st.need.k == "space" then st.need = nil; save() end
end

---------------------------------------------------------------- запасы и план
local function skipCount() local n = 0; for _ in pairs(st.skip or {}) do n = n + 1 end; return n end
local function scanStock()
  local stock = {}
  local function add(id, n) if id then stock[id] = (stock[id] or 0) + (n or 1) end end
  for _, b in pairs(bags()) do if b.id and not b.junk then add(b.id, 1) end end
  for s = 1, L.size() do if isPlantable(s) then local x = L.stack(s); add(seedSpecies(x), x and x.size or 1) end end
  local S = stepTarget and target() and stepTarget() or nil
  local onField = {}
  for _, p in ipairs(parentsList()) do onField[p.r.id] = (onField[p.r.id] or 0) + 1 end
  for id, n in pairs(onField) do
    if id ~= S or n >= cfg.stepParents or id == target() then add(id, n) end
  end
  st.store = st.store or {}
  for _, ch in ipairs({ "supply", "store" }) do
    local list
    if ch == "store" and CC.store then list = CC.store.list
    elseif ch == "store" and not st.storeUsed then list = {}          -- в «Запас» робот ещё ничего не клал
    else
      L.goP(cfg.pos[ch])
      list = L.listChest()
      noteChest(ch, list)
    end
    if list then
      local seen = {}
      for _, e in ipairs(list) do
        local s = e.st
        if L.kindOf(s) == "bag" then
          if ch == "store" then
            local r = st.store[e.slot]
            if r and r.label == s.label and r.id then add(r.id, 1); seen[e.slot] = true
            else add(D.idFromLabel(s.label), 1) end
          else
            local id = D.idFromLabel(s.label)
            if id then add(id, 1) else stock.unknown = (stock.unknown or 0) + 1 end
          end
        else
          local sid = seedSpecies(s)
          if sid then add(sid, s.size or 1) end
        end
      end
      if ch == "store" then for cs in pairs(st.store) do if not seen[cs] then st.store[cs] = nil end end end
    end
  end
  st.stock = stock
  st.stockAt = L.now()
  return stock
end
local function planOpt() return { fieldN = F and F.N or cfg.fieldSize, skipN = skipCount() } end
local function adopt(pl, why)
  st.plan = { ok = true, steps = pl.steps, source = pl.source, sourceHave = pl.sourceHave, hours = pl.hours, direct = pl.direct,
    ores = pl.ores, startNeed = pl.startNeed, startMin = pl.startMin, target = pl.target }
  st.job.step = 1
  st.planSay = PL.sayChain(D, st.plan)
  L.log(why .. ": " .. tostring(st.planSay))
  for _, l in ipairs(PL.stepLines(D, st.plan, 1)) do L.log("  " .. l) end
  save()
end
local function remainingHours()
  local s, i = steps(), (st.job.step or 1)
  local h = 0
  for k = i, #s do h = h + (s[k].hours or 0) end
  return h
end
local function replan(force)
  local pl = PL.plan(D, target(), st.stock or {}, planOpt())
  if not pl.ok then
    st.planErr = pl.err
    L.alert("plan", "Не могу составить план: " .. tostring(pl.err), 900)
    return false
  end
  st.planErr = nil
  if force or not st.plan then adopt(pl, "ПЛАН"); return true end
  if st.job.phase == "done" or st.job.phase == "finish" or sub() ~= "discover" then return true end
  if (pl.hours or 0) < remainingHours() - 0.3 then adopt(pl, "ПЛАН ИЗМЕНЁН (появились новые семена)") end
  return true
end
local function maybeRestockScan(force)
  if force or not st.stockAt or L.now() - st.stockAt > cfg.stockEvery or L.now() < st.stockAt then
    scanStock()
    replan(false)
  end
end

---------------------------------------------------------------- ПРОВЕРКА ПОЛЯ (ic2farm)
-- Поле готовит игрок (экран «Подготовьте поле» на ПК). Робот НИЧЕГО не копает: облетает поле на высоте пути,
-- ставит палки (палка встаёт только на пашню — значит, пашня есть), смотрит руду под пашней и воду.
-- Всё в порядке — работа. Нет — «ЖДЁТ ПОЛЕ» с точным списком (на ПК) и ждёт кнопку «Проверить снова».
local function digDownLoop()   -- убрать лишний блок на уровне палок (трава, упавший блок) — только h=1
  for _ = 1, 4 do
    local a = L.analyze(sides.down)
    if a.kind == "air" then return true end
    if a.kind == "fluid" then return false, "fluid" end
    if a.kind == "hard" then return false, "hard" end
    local ok, why = L.dig(sides.down, a)
    L.collect()
    if not ok then return false, why end
  end
  return L.analyze(sides.down).kind == "air", "gravel"
end
-- клетки с водой: 9x9 — центр поля; 3x3 — снаружи, слева от середины поля (x=2, z=-1)
local function waterCells()
  if type(cfg.water) == "table" then return cfg.water end
  local N = math.floor(tonumber(cfg.fieldSize) or 9)
  if N >= 9 then return { { (N + 1) / 2, (N - 1) / 2 } } end
  return { { 2, -1 } }
end
local function waterKeys()
  local t = {}
  for _, w in ipairs(waterCells()) do t[w[1] .. "," .. w[2]] = true end
  return t
end
local function computeLayers()
  local t = target()
  st.layersReq = PL.ORE[t] and ("ore:" .. t) or nil
  st.layers = {}
  if st.layersReq then st.layers[-1] = st.layersReq end
end
local SKIP_USER = "пропущена по команде с ПК"
-- keepPhase: повторная проверка во время работы (кнопка «Проверить снова»)
local function prepare(keepPhase)
  st.prep = st.prep or {}
  st.skip = st.skip or {}
  computeLayers()
  local wk = waterKeys()
  -- старые пропуски забыть (игрок мог исправить), кроме воды и пропущенных по команде
  for k, why in pairs(st.skip) do if not wk[k] and why ~= SKIP_USER then st.skip[k] = nil end end
  for k in pairs(wk) do st.skip[k] = "вода" end
  rebuildField()
  if not st.prep.started then
    st.prep.started = L.now()
    L.log("ЭТАП: ПРОВЕРКА ПОЛЯ " .. F.N .. "x" .. F.N .. " (поле готовит игрок, робот проверяет пашню" ..
      (st.layersReq and (", руду (" .. kindRu(st.layersReq) .. ")") or "") .. " и воду).")
  end
  local Ck = L.loadMod("farm_check")
  while true do
    checkStop()
    chargeIfNeeded()
    local list = {}
    if L.count("stick") < #F.cells then list[#list + 1] = { kind = "stick", want = 96 - L.count("stick"), opt = true } end
    if not L.findTool("hoe") then list[#list + 1] = { kind = "hoe", want = 1, opt = true } end
    if #list > 0 then fetch(list) end
    if L.count("stick") < 1 then ensure("stick", 1, 96) end
    local cells = {}
    for _, c in ipairs(L.buildField(cfg, {}).allRoute) do
      if not wk[c.key] and st.skip[c.key] ~= SKIP_USER then cells[#cells + 1] = c end
    end
    local A = {
      go = function(x, z) L.go(x, z) end, scan = L.scan, placeStick = L.placeStick, geo = L.GEO,
      hasStick = function() return L.find("stick") ~= nil end,
      till = L.findTool("hoe") and L.till or nil,
      clear = function() digDownLoop() end,
      log = L.log, sleep = L.sleep, checkStop = function() checkStop(); chargeLow() end,
    }
    local res = Ck.run(A, { cells = cells, water = waterCells(), ore = st.layersReq and kindRu(st.layersReq) or nil })
    for i, w in ipairs(res.warns) do L.alert("fw" .. i, w, 1800) end
    if not res.ok and L.skipBad then
      -- игрок решил работать без плохих клеток (вода и палки так не пропустить)
      L.skipBad = false
      local left = {}
      for _, pr in ipairs(res.problems) do
        if pr.k == "farm" or pr.k == "block" or pr.k == "ore" then st.skip[pr.key] = SKIP_USER
        else left[#left + 1] = pr end
      end
      rebuildField()
      if #F.porder >= 2 and #left == 0 then
        res.ok, res.problems = true, {}
        L.log("Плохие клетки пропущены по команде с ПК. Работаю на " .. #F.cells .. " грядках.")
      else res.problems = left; if #F.porder < 2 then res.problems[#res.problems + 1] = { key = "-", t = "Слишком мало хороших клеток — исправьте поле", k = "few" } end end
    end
    st.verify = { ok = res.ok, p = res.problems, w = res.warns, at = L.now() }
    if res.ok then
      st.prep.done = true
      st.prep.doneAt = L.now()
      rebuildField()
      local nSkip = 0
      for k, why in pairs(st.skip) do if why ~= "вода" then nSkip = nSkip + 1 end end
      L.log("ПОЛЕ ПРОВЕРЕНО: грядок " .. #F.cells .. (nSkip > 0 and (", пропущено " .. nSkip) or "") .. ". Начинаю работу.")
      if not keepPhase then
        st.job.phase = "breed"
        st.job.sub = st.job.sub or "discover"
      end
      save()
      return true
    end
    L.log("!! ПОЛЕ НЕ ГОТОВО (" .. #res.problems .. " замеч.): " .. tostring(res.problems[1] and res.problems[1].t))
    for i = 2, math.min(#res.problems, 8) do L.log("   " .. tostring(res.problems[i].t)) end
    L.alert("field", "ЖДЁТ ПОЛЕ: " .. tostring(res.problems[1] and res.problems[1].t), 900)
    save()
    L.goP(cfg.pos.home); L.faceHome()
    L.recheck = false
    local t0 = L.now()
    while not L.recheck and not L.skipBad and (L.now() - t0 < 600) and L.now() >= t0 do L.sleep(2) end
    L.log("Проверяю поле снова...")
  end
end

---------------------------------------------------------------- ВЫРАЩИВАНИЕ: снабжение
local function restock()
  if L.count("stick") < 4 then ensure("stick", 4, 192) end
  local list = {}
  if L.count("stick") < cfg.sticksMin then list[#list + 1] = { kind = "stick", want = 192 - L.count("stick"), opt = true } end
  local due = not st.lastRestock or L.now() - st.lastRestock > 600 or L.now() < st.lastRestock
  if due then
    st.lastRestock = L.now()
    if cfg.useWeedEx and L.count("weedex") == 0 then list[#list + 1] = { kind = "weedex", want = 1, opt = true } end
    if L.count("fert") < 8 then list[#list + 1] = { kind = "fert", want = 64 - L.count("fert"), opt = true } end
    if L.count("hydr") == 0 then list[#list + 1] = { kind = "hydr", want = 1, opt = true } end
    -- 1.2.0: мотыга — если сорняк/засуха испортят пашню, робот вспашет её сам
    if not L.findTool("hoe") then list[#list + 1] = { kind = "hoe", want = 1, opt = true } end
  end
  if st.needHoe and not L.findTool("hoe") and (not st.hoeTry or L.now() - st.hoeTry > 120 or L.now() < st.hoeTry) then
    st.hoeTry = L.now()
    list[#list + 1] = { kind = "hoe", want = 1, opt = true }
  end
  if #list > 0 then fetch(list) end
  -- мотыга появилась: клетки, пропущенные из-за «нет пашни», попробовать снова (робот вспашет сам)
  if st.needHoe and L.findTool("hoe") then
    st.needHoe = nil
    local n = 0
    for k, v in pairs(st.skip or {}) do if v == "нет пашни" then st.skip[k] = nil; n = n + 1 end end
    if st.verify and st.verify.p then
      local keep = {}
      for _, p in ipairs(st.verify.p) do if p.k ~= "farm" then keep[#keep + 1] = p end end
      st.verify.p = keep
    end
    if n > 0 then L.log("Взял мотыгу — снова беру клетки без пашни (" .. n .. "), вспашу сам."); rebuildField() end
    save()
  end
end
local function fetchSeeds(limit)
  st.plantables = st.plantables or {}
  st.bags = st.bags or {}
  st.store = st.store or {}
  local S, cs = stepTarget(), curStep()
  local function want(id) return id ~= nil and (id == S or (cs.from ~= nil and id == cs.from and sub() == "discover")) end
  local got = 0
  local function idIn(ch, e)
    local s = e.st
    if L.kindOf(s) == "bag" then
      local id
      if ch == "store" then local r = st.store[e.slot]; if r and r.label == s.label then id = r.id end end
      id = id or D.idFromLabel(s.label)
      return (id == nil and ch == "supply") or want(id)
    end
    return want(seedSpecies(s))
  end
  local function worth(ch)
    local c = CC[ch]
    if ch == "store" and not c then return st.storeUsed == true end
    if ch == "supply" and not fresh("supply") then return true end
    for _, e in ipairs(c.list or {}) do if idIn(ch, e) then return true end end
    return false
  end
  for _, ch in ipairs({ "store", "supply" }) do
    if got >= limit then break end
    if not worth(ch) then goto nextChest end
    L.goP(cfg.pos[ch])
    if L.chestSize() then
      local res = L.takeFrom(function(s, slot)
        if got >= limit then return false end
        if L.kindOf(s) == "bag" then
          local id
          if ch == "store" then local r = st.store[slot]; if r and r.label == s.label then id = r.id end end
          id = id or D.idFromLabel(s.label)
          if (id == nil and ch == "supply") or want(id) then got = got + 1; return true end
          return false
        end
        if want(seedSpecies(s)) then got = got + 1; return true end
        return false
      end, limit)
      for _, g in ipairs(res) do
        local s = L.stack(g.slot)
        if s and L.kindOf(s) == "bag" then
          local info = { src = ch, id = D.idFromLabel(s.label) }
          local r = (ch == "store") and st.store[g.chestSlot] or nil
          if r and r.label == s.label then info.id, info.gr, info.ga, info.re = r.id, r.gr, r.ga, r.re end
          if ch == "store" then st.store[g.chestSlot] = nil end
          st.bags[g.slot] = info
        elseif s then
          st.plantables[g.slot] = s.name
        end
      end
      noteChest(ch, L.lastList)
      if #res > 0 then L.log("Взял семена из сундука " .. CHEST_RU[ch] .. ": " .. #res .. " стак.") end
    end
    ::nextChest::
  end
  save()
  return got
end
local function materialSlot()
  local S, cs = stepTarget(), curStep()
  local slot = bestBag(function(b) return b.id == S or (b.id == nil and b.src == "supply") end)
  if slot then return slot end
  for s = 1, L.size() do if isPlantable(s) and seedSpecies(L.stack(s)) == S then return s end end
  if sub() == "discover" and cs.from then
    slot = bestBag(function(b) return b.id == cs.from end)
    if slot then return slot end
    for s = 1, L.size() do
      if isPlantable(s) and seedSpecies(L.stack(s)) == cs.from and (L.stack(s).size or 1) >= PL.perPlant(cs.from) then return s end
    end
  end
  return nil
end

---------------------------------------------------------------- посадка
local function repairCell(c, why)
  -- ic2farm: поле чинит игрок. Клетку пока пропустить, на ПК — точная причина и кнопка «Проверить снова».
  st.skip = st.skip or {}
  st.skip[c.key] = "нет пашни"
  local noHoe = not L.findTool("hoe")
  if noHoe then st.needHoe = true end
  local t = "Клетка " .. c.key .. ": пашня пропала (" .. tostring(why) .. "). " ..
    (noHoe and "Положите мотыгу в сундук 1 «Всё для робота» (робот вспашет сам) или вспашите вручную" or "Вспашите её мотыгой") ..
    " и нажмите «Проверить снова»"
  if FARM_PROBLEM then pcall(FARM_PROBLEM, t, noHoe and "Положите мотыгу в сундук 1 «Всё для робота»." or "Вспашите клетку вручную и нажмите «Проверить снова».") end
  st.verify = st.verify or { ok = true, p = {} }
  st.verify.p = st.verify.p or {}
  st.verify.p[#st.verify.p + 1] = { key = c.key, x = c.x, z = c.z, k = "farm", t = t }
  L.alert("cell" .. c.key, t, 900)
  st.cells[c.key] = nil
  rebuildField()
  return false
end
-- пашня пропала (стала землёй): чаще всего — нет воды в 4 блоках от клетки
-- 1.3.0: игрок сам готовит поле и видит воду — пашня могла пропасть и по другой причине (сломали, баг).
-- С мотыгой робот вспахивает снова; клетку бросает, только если пашня пропала 6 раз за час.
local function noteRevert(c)
  st.revert = st.revert or {}
  st.revertAt = st.revertAt or {}
  local t = L.now()
  local at = st.revertAt[c.key]
  if not at or t - at > 3600 or t < at then st.revert[c.key] = 0; st.revertAt[c.key] = t end
  local n = (st.revert[c.key] or 0) + 1
  st.revert[c.key] = n
  L.log("Пашня в " .. c.key .. " пропала (" .. n .. "-й раз за час) — вспахиваю заново и ставлю палку.")
  local lim = L.findTool("hoe") and 6 or 2
  local any, dry = 0, 0
  for _, v in pairs(st.revert) do if v > 0 then any = any + 1 end; if v >= lim then dry = dry + 1 end end
  if n >= 3 then
    L.alert("dry", "Пашня в клетке " .. c.key .. " пропадает уже " .. n .. "-й раз за час — вспахиваю снова. Если часто: проверьте воду рядом (не дальше 4 блоков).", 600)
  end
  if n >= lim then
    if dry <= 4 and any < 10 then
      -- одна-две сухие клетки (например центр далеко от воды): не тратить на них семена
      st.skip = st.skip or {}
      st.skip[c.key] = "пашня высыхает (до воды больше 4 блоков)"
      L.log("!! Пашня пропадает — проверь воду вокруг поля. Клетка " .. c.key .. " сухая — больше её не трогаю.")
      st.cells[c.key] = nil
      rebuildField()
      return true
    end
  end
  return false
end
local function stickHere(c)
  local ok, why = L.placeStick()
  if ok then return true end
  if L.find("stick") and L.scan().kind == "air" then
    -- палка не встала: пашня стала землёй (высохла). Вспахать сверху и сразу палку
    if noteRevert(c) then return false, "сухая клетка" end
    L.till()
    ok = L.placeStick()
    if ok then return true end
    if repairCell(c, "палка не ставится") then return L.placeStick() end
  end
  return false, why
end
local function plantHere(c, s, slot)
  if s.kind == "air" then
    local ok, why = stickHere(c)
    if not ok then L.alert("nostick" .. c.key, "Не поставить палку в " .. c.key .. ": " .. tostring(why), 900); return false end
  end
  local b = st.bags[slot]
  L.plant(slot)
  if L.R.count(slot) == 0 or (L.stack(slot) and L.kindOf(L.stack(slot)) ~= "bag" and b) then st.bags[slot] = nil end
  local s2 = L.scan()
  if s2.kind == "crop" and s2.id then
    st.cells[c.key] = { id = s2.id, gr = s2.gr, ga = s2.ga, re = s2.re, planted = L.now(), size = s2.size }
    L.log(string.format("Посадил %s в %s: %s/%s/%s", short(s2.id), c.key, tostring(s2.gr), tostring(s2.ga), tostring(s2.re)))
    save()
    return true
  end
  L.log("Посадка в " .. c.key .. " не удалась (предмет не сажается, двойная палка или мало света).")
  if st.plantables then st.plantables[slot] = nil end
  return false
end
local function pickSeeds(info) return newBagsFrom(L.swing(), info) end
local function parentScore(r)
  if not r or not (r.id or r.planted) then return nil end
  if r.id == nil then return -9000 end
  if r.id ~= stepTarget() then return -10000 end
  return score(r) or -5000
end
local function keepAncestors()
  return math.max(2, math.min(tonumber(cfg.keepAncestors) or 12, math.floor(#F.porder / 2)))
end
local function pickParentCell(newScore)
  local S = stepTarget()
  local anc = 0
  for _, c in ipairs(F.porder) do
    local r = st.cells[c.key]
    if not r or not (r.id or r.planted) then return c, "empty" end
    if r.id ~= S and allowedParent(r.id) then anc = anc + 1 end
  end
  local keepN = keepAncestors()
  local best, bestSc, held
  for _, c in ipairs(F.porder) do
    local r = st.cells[c.key]
    local sc = parentScore(r)
    if sc then
      local ok
      if r.id == S then ok = newScore ~= nil and newScore > sc
      elseif allowedParent(r.id) and anc <= keepN then ok = false; held = true
      else ok = true end
      if ok and (bestSc == nil or sc < bestSc) then best, bestSc = c, sc end
    end
  end
  if best then return best, "replace" end
  return nil, held and "ancestors" or "better"
end
local function replaceParent(slot, newScore, back)
  local dest, why = pickParentCell(newScore)
  if not dest then return false, nil, why end
  L.go(dest.x, dest.z)
  local s = L.scan()
  if s.kind == "crop" or s.kind == "weed" then
    local r = st.cells[dest.key] or {}
    local keep = s.kind == "crop" and s.id and (inPlan(s.id) or s.id == r.id) and s.id ~= "weed"
    local info = keep and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true } or (s.kind == "crop" and spareInfo(s)) or { junk = true }
    sideNote(s, newBagsFrom(L.swing(), info), info)
    s = L.scan()
  end
  clearRec(dest)
  local ok = plantHere(dest, s, slot)
  if back then L.go(back.x, back.z) end
  return ok, dest, ok and nil or "plant"
end
local function plantSpares()
  local p = st.job.phase
  if p ~= "breed" then return end
  local S = stepTarget()
  local list = {}
  for slot, b in pairs(bags()) do
    if isSpare(b) and (b.id == S or (b.id == nil and b.src == "supply")) then list[#list + 1] = { slot = slot, b = b, sc = bagScore(b) } end
  end
  table.sort(list, function(a, b) return a.sc > b.sc end)
  local planted = 0
  for _, e in ipairs(list) do
    chargeLow()
    local ok = replaceParent(e.slot, e.b.gr and e.sc or nil, nil)
    if ok then planted = planted + 1 else break end
  end
  -- лишние запасные мешки цели -> в «Запас»
  local res = {}
  for slot, b in pairs(bags()) do if isSpare(b) and b.id == S then res[#res + 1] = { slot = slot, sc = bagScore(b) } end end
  table.sort(res, function(a, b) return a.sc > b.sc end)
  for i = cfg.reserveBags + 1, #res do st.bags[res[i].slot].store = true end
  if planted > 0 then L.log("Посадил запасных мешков " .. short(S) .. ": " .. planted .. ".") end
  -- семена-предметы (тростник, адский нарост, кофейные зёрна) — в пустые клетки
  local cs = curStep()
  local guard = 0
  while emptyParentCells() > 0 and guard < 64 do
    guard = guard + 1
    local slot = materialSlot()
    if not slot then break end
    local b = st.bags[slot]
    if b and b.id == S then break end
    local dest = pickParentCell(nil)
    if not dest then break end
    L.go(dest.x, dest.z)
    local s = L.scan()
    if s.kind ~= "air" and s.kind ~= "stick" then break end
    if not plantHere(dest, s, slot) then break end
  end
  save()
end

---------------------------------------------------------------- обход: клетки
local function care(s)
  if s.kind ~= "crop" then return end
  if s.fert and s.fert < cfg.fertilizeBelow then L.applyItem("fert") end
  if s.hydr and s.hydr < cfg.hydrateBelow then L.applyItem("hydr") end
end
local function weedex(c, r, s)
  if not cfg.useWeedEx then return end
  if s and s.weedex ~= nil then
    if s.weedex >= 50 then return end
  elseif r.lastEx and L.now() - r.lastEx < 3600 and L.now() >= r.lastEx then return end
  if L.applyItem("weedex") then r.lastEx = L.now() end
end
local function newDouble(c)
  local r = rec(c)
  local ok = L.placeDouble()
  if not ok and L.scan().kind == "air" and L.scan().kind == "air" and L.find("stick") then
    if noteRevert(c) then return false end
    L.till(); ok = L.placeDouble()
  end
  r.placed, r.double, r.child, r.lastEx, r.mut = L.now(), ok and true or nil, nil, nil, nil
  if ok then weedex(c, r) end
  return ok
end
-- блок не того вида на уровне палок (трава выросла, что-то упало): убрать; вода — клетку пропустить
local function otherHere(c, s)
  if s.kind == "unknown" then return end
  if s.bk == "fluid" or s.bk == "hard" then
    st.skip = st.skip or {}
    st.skip[c.key] = (s.bk == "fluid") and "вода на клетке" or "неразрушимый блок"
    L.log("!! Клетка " .. c.key .. ": " .. st.skip[c.key] .. " — больше её не трогаю.")
    st.cells[c.key] = nil
    rebuildField()
    return
  end
  -- ic2farm: робот поле не копает. Трава/цветок/упавший мягкий блок — срезать; не вышло — клетку пропустить
  -- и сказать игроку (иначе робот бьётся в блок каждый обход).
  local okD = digDownLoop()
  if okD then
    L.log("На клетке " .. c.key .. " был лишний блок (" .. tostring(s.block) .. ") — убрал.")
    st.cells[c.key] = {}
    return
  end
  st.skip = st.skip or {}
  st.skip[c.key] = "блок на клетке"
  local t = "Клетка " .. c.key .. ": над пашней мешает блок " .. tostring(s.block or "?") .. " — уберите его и нажмите «Проверить снова»"
  st.verify = st.verify or { ok = true, p = {} }
  st.verify.p = st.verify.p or {}
  st.verify.p[#st.verify.p + 1] = { key = c.key, x = c.x, z = c.z, k = "block", t = t }
  L.alert("cell" .. c.key, t, 900)
  st.cells[c.key] = nil
  rebuildField()
end
local function fullP(c, s)
  local r = rec(c)
  if s.kind == "other" or s.kind == "unknown" then return otherHere(c, s) end
  if s.kind == "weed" then
    L.log("Сорняк на месте родителя " .. c.key .. " — убираю.")
    st.stat.weeds = (st.stat.weeds or 0) + 1
    newBagsFrom(L.swing(), { junk = true }); clearRec(c); save(); return
  end
  if s.kind == "crop" and s.id then
    if not allowedParent(s.id) then
      L.log("Убираю " .. short(s.id) .. " из " .. c.key .. " (сейчас не нужен).")
      local info = inPlan(s.id) and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true } or spareInfo(s)
      sideNote(s, newBagsFrom(L.swing(), info), info)
      clearRec(c); save(); return
    end
    r.id, r.gr, r.ga, r.re, r.size = s.id, s.gr, s.ga, s.re, s.size
    r.planted = r.planted or L.now()
    care(s)
    return
  end
  r.id = nil; r.planted = nil
  local slot = materialSlot()
  if slot then plantHere(c, s, slot) end
end
local function fullX(c, s)
  local r = rec(c)
  local nb = plantedNeighbors(c)
  if s.kind == "other" or s.kind == "unknown" then return otherHere(c, s) end
  if s.kind == "air" then
    if nb >= 2 then newDouble(c) end
    return
  end
  if s.kind == "weed" then
    st.stat.weeds = (st.stat.weeds or 0) + 1
    newBagsFrom(L.swing(), { junk = true })
    if nb >= 2 then newDouble(c) else r.child, r.double = nil, nil end
    return
  end
  if s.kind == "stick" then
    if not r.double then
      if nb < 2 then return end                 -- палка с подготовки поля: крест — когда рядом будут 2 родителя
      L.placeStick(); r.double = true; r.placed = L.now()
    end
    weedex(c, r, s)
    return
  end
  if s.kind ~= "crop" or not s.id then return otherHere(c, s) end
  -- потомок
  local S, cs = stepTarget(), curStep()
  st.stat.children = (st.stat.children or 0) + 1
  local function discard(info)
    st.stat.removed = (st.stat.removed or 0) + 1
    sideNote(s, newBagsFrom(L.swing(), info or { junk = true }), info)
    r.child, r.mut = nil, nil
    if nb >= 2 then newDouble(c) else r.double = nil end
  end
  if s.id ~= S then
    -- копия родителя (предок, вид со старого плана) — не мутация
    local onField = false
    for _, p in ipairs(parentsList()) do if p.r.id == s.id then onField = true; break end end
    if (cs.from and s.id == cs.from) or onField or isAncestor(s.id) then
      return discard(inPlan(s.id) and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true } or spareInfo(s))
    end
    -- другой вид: «намутилось». Дать дозреть (mutWait), снять мешки
    r.mut = r.mut or { at = L.now(), id = s.id }
    if r.mut.id ~= s.id then r.mut = { at = L.now(), id = s.id } end
    local mature = s.size and s.maxSize and s.size >= s.maxSize
    if not mature and L.now() - r.mut.at < cfg.mutWait * 60 and L.now() >= r.mut.at then
      if not r.mut.seen then r.mut.seen = true; L.log("Кросс в " .. c.key .. " дал новый вид: " .. short(s.id) .. " — жду, пока дозреет.") end
      care(s); return
    end
    local keep = inPlan(s.id)
    -- 1.1.0: побочный вид не в мусор и не в «Готовые семена», а в сундук 5 «Побочные семена»
    local info = keep and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true, mut = true } or sideInfo(s)
    info.mut = true
    local slots = pickSeeds(info)
    sideNote(s, slots, info)
    addMut(s.id, s, info.side and #slots or 0)
    st.stat.muts = (st.stat.muts or 0) + 1
    r.child, r.mut = nil, nil
    if nb >= 2 then newDouble(c) else r.double = nil end
    save()
    return
  end
  if s.gr == nil or s.gr > grCap() then return discard() end
  local sc = score(s)
  local purpose
  if sub() == "discover" then purpose = "parent"
  elseif sub() == "top" and goalOk(s) then purpose = "top"
  elseif pickParentCell(sc) then purpose = "parent" end
  if not purpose then return discard() end
  r.child = r.child or { at = L.now(), purpose = purpose }
  r.child.purpose, r.child.gr, r.child.ga, r.child.re = purpose, s.gr, s.ga, s.re
  local mature = s.size and s.maxSize and s.size >= s.maxSize
  if not mature and L.now() - r.child.at < cfg.matureTimeout * 60 and L.now() >= r.child.at then care(s); return end
  local info = { id = S, gr = s.gr, ga = s.ga, re = s.re }
  if purpose == "top" then info.top = true end
  local slots = pickSeeds(info)
  newDouble(c)
  st.stat.kept = (st.stat.kept or 0) + 1
  if #slots == 0 then L.log("Потомок " .. c.key .. " не дал семян (не повезло)."); save(); return end
  L.log(string.format("Потомок %s %d/%d/%d -> %d мешк. (%s)", short(S), s.gr, s.ga, s.re, #slots,
    purpose == "top" and "ТОП-семена" or "в родители"))
  if purpose == "parent" then replaceParent(slots[1], sc, c) end
  save()
end

---------------------------------------------------------------- этапы
local function updatePhase()
  local j = st.job
  if j.phase ~= "breed" then return end
  local S = stepTarget()
  local nS = countOnField(S)
  if j.sub == "discover" then
    local _, i, n = curStep()
    if not isFinalStep() then
      if nS >= cfg.stepParents then
        L.log(string.format("ШАГ %d/%d ГОТОВ: %s на поле — %d шт.", i, n, short(S), nS))
        j.step = i + 1
        local ns = curStep()
        L.log(string.format("ШАГ %d/%d: вывожу %s из %s.", j.step, n, short(ns.id), short(ns.from)))
      end
    elseif nS >= 2 then
      j.sub = "stat"; j.statStarted = L.now()
      L.log("ЭТАП: прокачка генов " .. short(S) .. " (родителей: " .. nS .. ")")
    end
  end
  if j.sub == "stat" then
    local ok = 0
    for _, p in ipairs(parentsList()) do if goalOk(p.r) then ok = ok + 1 end end
    if ok >= cfg.goalParents then
      j.sub = "top"; j.topStarted = L.now()
      L.log(string.format("ЭТАП: гены %d/%d/0-%d у %d родителей. Собираю топ-семена (нужно %d).", grCap(), cfg.goalGain, cfg.maxResistance, ok, cfg.topBags))
    end
  end
  if j.sub == "top" then
    local n = topCount()
    if n >= cfg.topBags then
      j.phase = "finish"; L.log("Топ-мешков: " .. n .. " — хватает. Снимаю поле.")
    elseif L.now() - (j.topStarted or L.now()) > cfg.topWait * 60 or L.now() < (j.topStarted or 0) then
      j.phase = "finish"; L.log("Ждал топ-потомков " .. cfg.topWait .. " мин (есть " .. n .. ") — снимаю поле, лучшие мешки возьму с родителей.")
    end
  end
end

---------------------------------------------------------------- финал
local function finish()
  local t = target()
  L.log("ЦЕЛЬ ДОСТИГНУТА: снимаю поле...")
  -- держим только лучшие мешки цели (топ + несколько кандидатов), остальные — в «Запас»
  local function trimCands()
    local list = {}
    for slot, b in pairs(bags()) do
      if b.id == t and not b.top and (b.cand or isSpare(b)) then b.cand = true; list[#list + 1] = { b = b, sc = bagScore(b) } end
    end
    table.sort(list, function(a, b) return a.sc > b.sc end)
    for i = cfg.topBags + 3, #list do list[i].b.cand = nil; list[i].b.store = true end
  end
  for _, c in ipairs(F.route) do
    checkStop()
    chargeLow()
    trimCands()
    if L.freeSlots() < 4 then dump(true) end
    L.go(c.x, c.z)
    local s = L.scan()
    for _ = 1, 3 do
      if s.kind ~= "crop" and s.kind ~= "weed" and s.kind ~= "stick" then break end
      local info = { junk = true }
      if s.kind == "crop" and s.id then
        info = { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true }
        if s.id == t then info.store = nil; info.cand = true; if goalOk(s) then info.top = true end end
      end
      newBagsFrom(L.swing(), info)
      s = L.scan()
    end
    st.cells[c.key] = nil
    save()
  end
  st.cells = {}
  local cands, quality = {}, "top"
  for slot, b in pairs(bags()) do if b.top and b.id == t then cands[#cands + 1] = { slot = slot, b = b } end end
  if #cands == 0 then
    quality = "best"
    for slot, b in pairs(bags()) do if b.id == t and not b.junk and not b.out then cands[#cands + 1] = { slot = slot, b = b } end end
  end
  if #cands == 0 then
    L.log("!! Не выпало ни одного мешка цели. Начинаю выращивание заново.")
    st.job.phase = "breed"; st.job.sub = "discover"; st.job.step = 1; st.plan = nil
    save()
    return false
  end
  table.sort(cands, function(a, b) return bagScore(a.b) > bagScore(b.b) end)
  local best = cands[1].b
  for i, e in ipairs(cands) do
    e.b.top, e.b.cand = nil, nil
    if i <= cfg.topBags then e.b.out = true else e.b.store = true end
  end
  for _, b in pairs(bags()) do if not b.out and not b.junk then b.cand = nil; b.top = nil; b.store = true end end
  st.final = { target = t, gr = best.gr, ga = best.ga, re = best.re, quality = quality, n = math.min(#cands, cfg.topBags) }
  st.plantables = {}
  st.job.phase = "done"
  dump(true)
  L.goP(cfg.pos.home); L.faceHome()
  save()
  L.log("СЕМЕЧКО ГОТОВО: " .. short(t) .. (best.gr and string.format(" %d/%d/%d", best.gr, best.ga, best.re) or "") ..
    " — " .. st.final.n .. " мешк. в сундуке 2 «Готовые семена».")
  return true
end

---------------------------------------------------------------- сверка после сбоя
local function resync()
  L.log("Сверяю поле после перезапуска...")
  local nCrop = 0
  for i, c in ipairs(F.route) do
    chargeLow()
    L.go(c.x, c.z)
    local s = L.scan()
    local r = st.cells[c.key]
    if s.kind == "air" then st.cells[c.key] = nil
    elseif s.kind == "crop" and s.id then
      nCrop = nCrop + 1
      if c.t == "P" then
        if not r or r.id ~= s.id then st.cells[c.key] = { planted = (r and r.planted) or L.now() } end
        local q = st.cells[c.key]
        q.id, q.gr, q.ga, q.re, q.size = s.id, s.gr, s.ga, s.re, s.size
      end
    elseif s.kind == "stick" then
      if c.t == "P" and r and r.id then st.cells[c.key] = {} end
      if c.t == "X" and not r then st.cells[c.key] = { placed = L.now(), double = true } end
    end
    if i % 9 == 0 then save() end
  end
  local adopted = 0
  for slot = 1, L.size() do
    local s = L.stack(slot)
    if s and L.kindOf(s) == "bag" and not st.bags[slot] then st.bags[slot] = { src = "supply" }; adopted = adopted + 1 end
  end
  L.log("Сверка: растений " .. nCrop .. (adopted > 0 and (", мешков без записи: " .. adopted) or "") .. ".")
  save()
end

---------------------------------------------------------------- обход
local function needSeeds()
  while true do
    fetchSeeds(8)
    if materialSlot() then
      if st.need then L.log("Семена есть — продолжаю."); st.need = nil; save() end
      return true
    end
    local cs = curStep()
    local src = cs.from or stepTarget()
    local k = "seed:" .. src
    local text = kindRu(k) .. " (" .. PL.field(F.N).P * PL.perPlant(src) .. " шт., минимум " .. 16 * PL.perPlant(src) .. ")"
    if not st.need or st.need.k ~= k then
      st.need = { k = k, t = text, at = L.now() }
      L.log("!! Роботу не хватает: " .. text .. ". Положите это в сундук 1 «Всё для робота».")
      save()
    end
    L.alert("needseed", "Роботу не хватает: " .. text .. ". Положите это в сундук 1.", 600)
    L.goP(cfg.pos.home); L.faceHome()
    showNeed(text)
    L.sleep(cfg.needWait)
    checkStop()
    maybeRestockScan(true)
    -- старый план больше не выполнить (семена кончились) — взять новый, даже если он дольше
    local pl = PL.plan(D, target(), st.stock or {}, planOpt())
    if pl.ok and (pl.source ~= st.plan.source or #pl.steps ~= #steps()) and (st.stock[st.plan.source] or 0) < 2 then
      adopt(pl, "ПЛАН ИЗМЕНЁН (для старого плана нет семян)")
    end
  end
end
local function lap()
  st.stat = st.stat or {}
  chargeIfNeeded()
  restock()
  maybeRestockScan(false)
  dump()
  local emptyP = emptyParentCells()
  if emptyP > 0 and not materialSlot() and sub() ~= "top" then fetchSeeds(math.min(8, emptyP)) end
  local planted = 0
  for _, c in ipairs(F.porder) do local r = st.cells[c.key]; if r and (r.id or r.planted) then planted = planted + 1 end end
  if planted < 2 and not materialSlot() and sub() == "discover" then needSeeds() end
  plantSpares()
  for i, c in ipairs(F.route) do
    if L.stopRequested then break end
    chargeLow()
    if L.freeSlots() < 3 then dump(true) end
    if not F.byKey[c.key] then goto continue end
    L.go(c.x, c.z)
    do
      local s = L.scan()
      if c.t == "P" then fullP(c, s) else fullX(c, s) end
    end
    if i % 9 == 0 then save() end
    ::continue::
  end
  st.stat.laps = (st.stat.laps or 0) + 1
  updatePhase()
  save()
end

---------------------------------------------------------------- экран
local function showReady()
  L.bigText({ "СЕМЕЧКО", "ГОТОВО" })
  local f = st.final or {}
  local line = short(f.target or "?")
  if f.gr then line = line .. string.format("  рост %d  урожай %d  устойч. %d", f.gr, f.ga, f.re) end
  print(line)
  if f.quality == "best" then print("(цель генов не достигнута: это лучшие мешки, что выпали)") end
  print("Мешки — в сундуке 2 «Готовые семена». Новая культура: на ПК или командой  auto")
end
local function printPlan(pl, tg)
  print("")
  print("КУЛЬТУРА: " .. short(tg))
  local sp = D.species[tg] or {}
  if sp.needs and sp.needs ~= "" then print("Условия: " .. sp.needs) end
  print(PL.sayChain(D, pl) or ("План: " .. tostring(pl.err)))
  for _, l in ipairs(PL.stepLines(D, pl)) do print("  " .. l) end
  print("ПОЛОЖИ В СУНДУК 1 «Всё для робота»:")
  for _, m in ipairs(PL.materials(D, tg, pl, planOpt())) do print("  - " .. m.t) end
  for _, l in ipairs(PL.optionLines(D, tg, st.stock or {}, planOpt())) do print(l) end
  print(string.format("Всего (оценка): ≈%.0f ч", PL.totalHours(pl, st.prep and st.prep.done)))
end
local function readLine() local ok, l = pcall(io.read); if ok then return l end; return nil end
local function targets()
  local t = {}
  for _, id in ipairs(D.order) do if not PL.UNSUPPORTED[id] then t[#t + 1] = id end end
  return t
end
local function chooseTarget()
  local list, per, page = targets(), 12, 1
  local pages = math.ceil(#list / per)
  while true do
    print("")
    print(string.format("АВТО 9x9: что выводим? (стр. %d/%d)  [руда] — нужна руда под грядкой", page, pages))
    for i = (page - 1) * per + 1, math.min(#list, page * per) do
      local sp = D.species[list[i]]
      print(string.format("%2d. %s%s", i, short(list[i]), sp.ore and " [руда]" or ""))
    end
    io.write("Номер и Enter (Enter — дальше, 0 — выход): ")
    local line = readLine()
    if line == nil then return false end
    line = line:gsub("%s", "")
    if line == "0" then return false end
    local n = tonumber(line)
    if not n then page = page % pages + 1
    elseif list[n] then
      local pl = PL.plan(D, list[n], st.stock or {}, planOpt())
      printPlan(pl, list[n])
      if not pl.ok then print("Эту культуру этот робот не выводит.")
      else
        io.write("Начать? (y/n): ")
        local a = (readLine() or ""):lower()
        if a == "y" or a == "д" or a == "да" or a == "" then
          L.newJob(st, list[n]); save(); return true
        end
      end
    else print("Нет такого номера.") end
  end
end

---------------------------------------------------------------- запуск
local function init()
  local ok, err = L.need()
  if not ok then print(err); return false end
  if not require("filesystem").exists(L.DIR) then require("filesystem").makeDirectory(L.DIR) end
  cfg = loadCfg()
  st = L.loadState()
  st.cells = st.cells or {}; st.bags = st.bags or {}; st.stat = st.stat or {}; st.store = st.store or {}
  -- с 1.0.0: если в «Запасе» уже что-то есть (записи о мешках) — робот знает, что туда стоит заглядывать
  if st.storeUsed == nil and (next(st.store) ~= nil or (st.prep and st.prep.done)) then st.storeUsed = true end
  if not L.loadPos() and type(st.pos) == "table" then
    L.pos.x, L.pos.z, L.pos.f, L.pos.h = tonumber(st.pos[1]) or 0, tonumber(st.pos[2]) or 0, tonumber(st.pos[3]) or 0, tonumber(st.pos[4]) or 2
  end
  local fld = math.floor(tonumber(cfg.fieldSize) or 9)
  -- ломать можно только на уровне палок и выше (трава, упавший блок) — пашню и землю робот не трогает
  L.canDig = function(x, h, z) return x >= 1 and x <= fld and z >= 0 and z < fld and h >= 1 and h <= cfg.clearAbove end
  L.onToolBreak = function(k) st.stat.broken = (st.stat.broken or 0) + 1 end
  rebuildField()
  MUT = L.loadMut(); st.mutN = #(MUT.l or {})
  return true
end

local function runLoop()
  local ok, err = xpcall(function()
    if L.pos.h ~= L.TRAVEL then L.log("Робот не на высоте пути (h=" .. L.pos.h .. ") — поднимаюсь."); L.toH(L.TRAVEL) end
    local dirty = st.running
    st.running = true
    save()
    L.log("ic2farm " .. (F and F.N or cfg.fieldSize) .. "x" .. (F and F.N or cfg.fieldSize) .. " v" .. VERSION .. ": " .. short(target()) .. ", этап: " .. tostring(L.phaseOf(st)))
    if not st.plan then
      scanStock()
      if not replan(true) then
        st.need = { k = "plan", t = tostring(st.planErr) }
        save()
        error(STOP, 0)
      end
    end
    if dirty and st.job.phase == "breed" then resync() end
    while not L.stopRequested do
      local ph = st.job.phase
      if ph == "prep" then prepare(false)
      elseif ph == "breed" then
        if L.recheck or L.skipBad then L.recheck = false; prepare(true) end
        lap()
        if not L.stopRequested and st.job.phase == "breed" then L.sleep(cfg.lapPause) end
      elseif ph == "finish" then finish()
      else break end
    end
  end, FARM_ONERR or function(e) return e end)   -- FARM_ONERR (пульт ic2farm): запомнить место ошибки для журнала
  if not ok and err ~= STOP then
    pcall(save)
    error(err, 0)
  end
  st.running = false
  pcall(function() L.goP(cfg.pos.home); L.faceHome() end)
  save()
  if st.job and st.job.phase == "done" then showReady()
  elseif L.stopRequested then L.log("Остановлен. Продолжить: auto (или ЗАПУСТИТЬ на ПК).") end
end

local CMDS = {}
CMDS.help = function()
  print("auto            — выбрать культуру (или продолжить) и начать")
  print("auto menu       — выбрать новую культуру")
  print("auto plan <id>  — план и список для сундука 1 (id: hops, coffee, stickreed ...)")
  print("auto run        — продолжить без вопросов (так запускает пульт ПК)")
end
CMDS.plan = function()
  if not init() then return end
  local id = args[2] and D.id(args[2])
  if not id or not D.species[id] then print("Укажи культуру, например: auto plan coffee"); return end
  printPlan(PL.plan(D, id, st.stock or {}, planOpt()), id)
end
CMDS.run = function()
  if not init() then return end
  local AUTO = args[2] == "auto"
  if not st.job then print("Культура не выбрана: выбери её на ПК (пульт crops) или введи  auto"); return end
  if st.job.phase == "done" then showReady(); return end
  runLoop()
end
CMDS.menu = function()
  if not init() then return end
  print("=== ic2farm (вывод семян) v" .. VERSION .. " ===")
  if not chooseTarget() then print("Выход."); return end
  runLoop()
end
CMDS.start = function()
  if not init() then return end
  print("=== ic2farm (вывод семян) v" .. VERSION .. " ===")
  if st.job and st.job.phase ~= "done" then
    print("Продолжаю: " .. short(target()) .. ", этап: " .. tostring(L.phaseOf(st)) .. ". (новая культура: auto menu)")
  elseif not chooseTarget() then print("Выход."); return end
  runLoop()
end

local cmd = args[1] or "start"
local fn = CMDS[cmd]
if not fn then print("Неизвестная команда: " .. tostring(cmd)); CMDS.help(); return end
local ok, err = pcall(fn)
if not ok then
  if tostring(err):find("interrupted") then print("Прервано."); if st then pcall(save) end; return end
  print("Ошибка: " .. tostring(err))
  if cmd == "run" and args[2] == "auto" then error(err, 0) end
end
