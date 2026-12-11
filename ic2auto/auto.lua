-- auto.lua : робот «АВТО 9x9» (OpenComputers 1.7.10, McSkill HiTech, IC2 Experimental). Версия 1.0.1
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
  local fn, err = loadfile("/home/auto/auto_lib.lua")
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
local DEFPOS = { home = { 0, 0 }, supply = { 0, 1 }, output = { 0, 2 }, trash = { 0, 3 }, store = { 0, 4 } }
local function loadCfg()
  local ok, c = pcall(L.loadMod, "auto_cfg")
  if not ok or type(c) ~= "table" then
    print("ошибка в auto_cfg.lua (" .. tostring(c) .. ") — беру настройки по умолчанию")
    c = {}
  end
  c.pos = type(c.pos) == "table" and c.pos or {}
  for k, v in pairs(DEFPOS) do if type(c.pos[k]) ~= "table" then c.pos[k] = v end end
  local def = { fieldSize = 9, goalGrowth = 23, goalGain = 31, maxResistance = 1, goalParents = 2, topBags = 3,
    topWait = 180, stepParents = 6, storeKeep = 8, keepAncestors = 12, reserveBags = 4, mutWait = 20, mutBags = 4, clearAbove = 3, dirtKeep = 128,
    maxFill = 3, chargeBelow = 0.3, lapPause = 15, sticksMin = 48, useWeedEx = true, fertilizeBelow = 40,
    hydrateBelow = 60, matureTimeout = 45, stockEvery = 300, needWait = 30, blockWait = 120, chestWait = 30 }
  for k, v in pairs(def) do if c[k] == nil then c[k] = v end end
  c.goalGrowth = math.min(23, tonumber(c.goalGrowth) or 23)
  c.clearAbove = math.max(2, math.min(4, math.floor(tonumber(c.clearAbove) or 3)))
  c.maxFill = math.max(1, math.min(3, math.floor(tonumber(c.maxFill) or 3)))
  L.blockWait = tonumber(c.blockWait) or 120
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
      tostring(s and s.re), nBags or 0, inPlan(id) and "4 «Запас» (нужен по плану)" or "2 «Готовые семена»"))
  end
  return e
end
local function mutBagsSoFar(id)
  for _, x in ipairs(mutList().l) do if x.id == tostring(id) and x.tg == target() then return x.n or 0 end end
  return 0
end

---------------------------------------------------------------- названия
local CHEST_RU = { supply = "1 «Всё для робота»", output = "2 «Готовые семена»", trash = "3 «Мусор»", store = "4 «Запас»" }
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
  local nOut = (any.output or 0) + (any.store or 0) + (any.trash or 0)
  if not force and nOut < 6 and L.freeSlots() > 4 then return end
  local over = {}
  for _, ch in ipairs({ "output", "store", "trash" }) do
    if (any[ch] or 0) > 0 then
      L.goP(cfg.pos[ch])
      if not L.chestSize() then
        L.alert("nochest" .. ch, "Нет сундука " .. CHEST_RU[ch] .. ".", 300)
      else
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
    if (any.output or 0) + (any.store or 0) + (any.trash or 0) == 0 then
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

---------------------------------------------------------------- ПОДГОТОВКА ПОЛЯ
-- слои под грядкой: [-1] — руда цели (обязательно), [-2] — руда промежуточного вида (если положили)
local function computeLayers()
  local layers = {}
  local t = target()
  local req = PL.ORE[t] and ("ore:" .. t) or nil
  local opt
  for _, o in ipairs((st.plan and st.plan.ores) or {}) do if o ~= t then opt = "ore:" .. o; break end end
  if opt and have(opt) == 0 then takeKind(opt, 64, nil, true) end
  if opt and have(opt) == 0 then opt = nil end
  if req then layers[-1] = req; if opt then layers[-2] = opt end
  elseif opt then layers[-1] = opt end
  st.layers = layers
  st.layersReq = req
  if req then L.log("Под грядку нужна " .. kindRu(req) .. " (на 1 блок ниже грядки, под каждой клеткой).") end
  if opt then L.log("Есть " .. kindRu(opt) .. " — положу её слоем ниже (для промежуточного вида).") end
end
local function blockMatches(a, want)
  if want == "soil" then return a.kind == "soil" or a.kind == "farmland" end   -- soil = только обычная земля/дёрн (см. L.blockKind)
  if want == nil then return a.kind ~= "air" and a.kind ~= "fluid" end
  return L.kindOf({ name = a.name, label = "" }) == want
end
local function digDownLoop()
  for _ = 1, 8 do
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
local function digUpLoop()
  for _ = 1, 8 do
    local a = L.analyze(sides.up)
    if a.kind == "air" or a.kind == "fluid" or a.kind == "hard" or a.kind == "unknown" then return true end
    local ok, why = L.dig(sides.up, a)
    L.collect()
    if not ok then return false, why end
  end
  return true
end
local function upOrDie() local ok, why = L.step("u"); if not ok then error("не подняться из ямы: " .. tostring(why), 0) end end
-- робот на h: поставить блок kind в h-1 (там воздух). Если нет опоры — подсыпать ниже (не глубже maxFill).
local function placeBelow(kind, depthLeft)
  if have(kind) < 1 then return false, "need:" .. kind end
  if L.placeFrom(kind) then return true end
  local a = L.analyze(sides.down)
  if a.kind == "fluid" then return false, "fluid" end
  if a.kind ~= "air" then return true end
  if depthLeft <= 0 or (L.pos.h - 1) <= -cfg.maxFill then return false, "hole" end
  local ok = L.step("d")
  if not ok then return false, "hole" end
  local sk = (L.count("filler") > 0) and "filler" or "dirt"
  local ok2, why2 = placeBelow(sk, depthLeft - 1)
  upOrDie()
  if not ok2 then return false, why2 end
  if L.placeFrom(kind) then return true end
  return false, "hole"
end
-- робот на h = lvl+1. Сделать правильный блок на уровне lvl (и всё ниже до deep).
local function fixLevel(lvl, deep, verified)
  local want = (lvl == 0) and "soil" or st.layers[lvl]
  if lvl < 0 and want and have(want) < 1 and want ~= st.layersReq then want = nil end   -- необязательная руда кончилась
  local a = L.analyze(sides.down)
  if a.kind == "fluid" then return false, "fluid" end
  if a.kind == "hard" then return false, "hard" end
  if a.kind == "unknown" then return false, "unknown" end
  if lvl > deep and not (lvl == 0 and verified and blockMatches(a, "soil")) then
    if a.kind ~= "air" then
      local ok, why = digDownLoop()
      if not ok then return false, why end
    end
    local okd = L.step("d")
    if not okd then return false, "cantdown" end
    local ok, why = fixLevel(lvl - 1, deep)
    upOrDie()
    if not ok then return false, why end
    local pk = (want == "soil" or want == nil) and "dirt" or want
    return placeBelow(pk, 0)
  end
  if blockMatches(a, want) then return true, (lvl == 0 and a.kind == "farmland") and "farmland" or nil end
  if a.kind ~= "air" then
    local ok, why = digDownLoop()
    if not ok then return false, why end
  end
  local pk = (want == "soil" or want == nil) and "dirt" or want
  return placeBelow(pk, cfg.maxFill)
end
local function oldCrop(c, s)
  local info = { junk = true }
  if s.kind == "crop" and s.id then
    if s.id == target() and goalOk(s) then
      info = { id = s.id, gr = s.gr, ga = s.ga, re = s.re, out = true }
      L.log("Старое поле " .. c.key .. ": " .. short(s.id) .. " с целевыми генами — мешки в сундук 2.")
    else
      info = { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true }
      L.log("Старое поле " .. c.key .. ": снимаю " .. short(s.id) .. string.format(" %s/%s/%s", tostring(s.gr), tostring(s.ga), tostring(s.re)) .. " — мешки в сундук 4.")
    end
  end
  for _ = 1, 3 do
    newBagsFrom(L.swing(), info)
    local s2 = L.scan()
    if s2.kind ~= "crop" and s2.kind ~= "weed" and s2.kind ~= "stick" then break end
  end
end
local function needOf(why)
  why = tostring(why)
  if why:sub(1, 5) == "need:" then return "need", why:sub(6) end
  return nil
end
local function layersSig() return (st.layers[-1] or "") .. (st.layers[-2] or "") end
local function deepOf() return st.layers[-2] and -2 or (st.layers[-1] and -1 or 0) end
-- руда под клеткой нужна и ещё не положена — к этой клетке придётся спускаться
local function oreToDo(c) return deepOf() < 0 and (st.prep.ore or {})[c.key] ~= layersSig() end

-- ПРОХОД 1 — расчистка. Робот на высоте пути (h=2) над клеткой: убрать всё на уровне палок (h=1) и над путём (h=3).
-- Ничего не ставит. Возвращает "ok" | "skip", причина | "need", вид | "again", причина
local function clearCell(c)
  if cfg.clearAbove >= 3 then
    local ok, why = digUpLoop()
    if not ok and needOf(why) then return needOf(why) end
  end
  local s = L.scan()
  if s.kind == "unknown" then return "again", "геоанализатор не ответил" end
  if s.kind == "crop" or s.kind == "weed" then oldCrop(c, s); s = L.scan() end
  -- пустая палка на старом поле: под ней точно пашня — оставить (если не нужна руда под клеткой)
  if s.kind == "stick" then
    if not oreToDo(c) then return "ok" end
    oldCrop(c, s); s = L.scan()
  end
  if s.kind == "other" then
    if s.bk == "fluid" then return "skip", "вода/жидкость на уровне палок — не трогаю" end
    if s.bk == "hard" then return "skip", "неразрушимый блок " .. tostring(s.block) end
    local ok, why = digDownLoop()
    if not ok then
      if needOf(why) then return needOf(why) end
      if why == "fluid" then return "skip", "вода/жидкость на уровне палок — не трогаю" end
      return "skip", "не сломать блок над грядкой (" .. tostring(why) .. ")"
    end
  end
  return "ok"
end

-- вспахать с высоты пути и СРАЗУ поставить палку. Палка IC2 ставится только на пашню — значит, если она встала,
-- под ней точно пашня. Робот при этом над пашней не стоит (между ними клетка палки).
local function tillAndStick()
  if not L.findTool("hoe") then return false, "need:hoe" end
  if not L.find("stick") then return false, "need:stick" end
  L.till()
  local ok = L.placeStick()
  if ok then return true end
  return false
end

-- ПРОХОД 2 — грядка. Робот на h=2 над расчищенной клеткой.
local function groundCell(c)
  local s = L.scan()
  if s.kind == "unknown" then return "again", "геоанализатор не ответил" end
  if (s.kind == "stick" or s.kind == "crop") and not oreToDo(c) then return "ok" end
  if s.kind ~= "air" then
    local ok, why = digDownLoop()
    if not ok then
      if needOf(why) then return needOf(why) end
      return "skip", "не расчистить место для палки (" .. tostring(why) .. ")"
    end
  end
  st.prep.ore = st.prep.ore or {}
  if not oreToDo(c) then
    -- обычная клетка: сначала просто вспахать сверху (дёрн/земля), спускаться не нужно
    local ok, why = tillAndStick()
    if ok then return "ok" end
    if needOf(why) then return needOf(why) end
  end
  -- нужен спуск: под клеткой не та земля (камень, песок, подзол, мицелий, яма...) или нужна руда.
  -- Над клеткой сейчас НЕ пашня (палка не встала), так что спускаться можно.
  if not L.find("stick") then return "need", "stick" end
  if not L.findTool("hoe") then return "need", "hoe" end
  local okd = L.step("d")
  if not okd then return "skip", "не спуститься к грядке" end
  local ok, why = fixLevel(0, deepOf(), not oreToDo(c))
  L.toH(2)
  if not ok then
    if needOf(why) then return needOf(why) end
    if why == "fluid" then return "skip", "вода под клеткой — не трогаю" end
    if why == "hole" then return "skip", "глубокая яма/пустота под клеткой" end
    return "skip", "не получилось (" .. tostring(why) .. ")"
  end
  if deepOf() < 0 then st.prep.ore[c.key] = layersSig() end
  local ok2, why2 = tillAndStick()
  if ok2 then return "ok" end
  if needOf(why2) then return needOf(why2) end
  local a = L.analyze(sides.down)
  return "skip", "земля не вспахивается (" .. tostring(a.name) .. ")"
end
-- одна клетка целиком (починка во время выращивания): расчистить, потом грядка
local function prepCell(c)
  local r, w = clearCell(c)
  if r ~= "ok" then return r, w end
  return groundCell(c)
end

-- всё для подготовки — одной поездкой к сундуку 1 (и к 4, только если там это есть)
local function prepFetch()
  local list = {}
  local function add(kind, want, opt)
    local n = want - have(kind)
    if n > 0 then list[#list + 1] = { kind = kind, want = n, opt = opt } end
  end
  add("pickaxe", 1); add("hoe", 1); add("shovel", 1, true)
  add("stick", 96)                                   -- палка на каждую грядку сразу после вспашки
  add("dirt", math.min(64, cfg.dirtKeep), true)      -- для ям; выкопанная земля тоже идёт в дело
  if st.layersReq then add(st.layersReq, 64) end
  if st.layers[-2] and not st.noOpt then add(st.layers[-2], 64, true) end
  if #list > 0 then fetch(list) end
end

-- проход по всем клеткам змейкой; fn(c) -> "ok" | "skip" | "need" | "again"
local function prepPass(done, fn)
  local all = L.buildField(cfg, {}).allRoute
  local tries = {}
  local i = 1
  while i <= #all do
    local c = all[i]
    if done[c.key] or st.skip[c.key] then i = i + 1
    else
      checkStop()
      chargeIfNeeded()
      if L.freeSlots() < 4 then dump(true) end
      if st.layersReq and have(st.layersReq) < 1 and oreToDo(c) then ensure(st.layersReq, 1, 64) end
      if st.layers[-2] and have(st.layers[-2]) < 1 and not st.noOpt and oreToDo(c) then
        if takeKind(st.layers[-2], 64) < 1 then st.noOpt = true end   -- необязательная руда кончилась — дальше без неё
      end
      L.go(c.x, c.z)
      local r, why = fn(c)
      if L.pos.h ~= L.TRAVEL then L.toH(L.TRAVEL) end
      if r == "ok" then
        done[c.key] = true
        i = i + 1
      elseif r == "skip" then
        st.skip[c.key] = why
        L.log("!! Клетка " .. c.key .. " пропущена: " .. tostring(why))
        i = i + 1
      elseif r == "again" then
        -- геоанализатор сбойнул: попробовать ещё (до 5 раз), потом пропустить клетку
        tries["g" .. c.key] = (tries["g" .. c.key] or 0) + 1
        if tries["g" .. c.key] > 5 then st.skip[c.key] = why; L.log("!! Клетка " .. c.key .. " пропущена: " .. tostring(why)); i = i + 1
        else L.sleep(2) end
      elseif r == "need" then
        tries[c.key] = (tries[c.key] or 0) + 1
        if tries[c.key] > 6 then st.skip[c.key] = "не хватило " .. kindRu(why); i = i + 1
        else ensure(why, 1, (why == "dirt") and cfg.dirtKeep or ((why:sub(1, 4) == "ore:") and 64 or ((why == "stick") and 96 or 1))) end
      end
      if i % 9 == 0 or deepOf() < 0 then save() end   -- руда: запомнить сразу (после сбоя питания не перекапывать)
    end
  end
  save()
end

local function prepare()
  st.prep = st.prep or {}
  st.prep.cells = st.prep.cells or {}
  st.prep.clr = st.prep.clr or {}
  st.prep.ore = st.prep.ore or {}
  st.skip = st.skip or {}
  if not st.layers then computeLayers() end
  if not st.prep.started then st.prep.started = L.now(); L.log("ЭТАП: ПОДГОТОВКА ПОЛЯ 9x9: сначала расчистка всего поля, потом земля, " .. (next(st.layers) and "руда, " or "") .. "вспашка и палки.") end
  prepFetch()
  ensure("pickaxe", 1, 1)
  ensure("hoe", 1, 1)
  if not st.prep.cleared then
    L.log("ПОДГОТОВКА 1/2: расчищаю всё поле — трава, цветы, камни, старые растения — от земли до высоты робота.")
    prepPass(st.prep.clr, clearCell)
    st.prep.cleared = true
    save()
  end
  L.log("ПОДГОТОВКА 2/2: земля, " .. (next(st.layers) and "руда под грядкой, " or "") .. "вспашка и сразу палка на каждую грядку.")
  prepPass(st.prep.cells, groundCell)
  st.prep.done = true
  st.prep.doneAt = L.now()
  rebuildField()
  local nSkip = skipCount()
  L.log("ПОЛЕ ГОТОВО: грядок " .. #F.cells .. (nSkip > 0 and (", пропущено " .. nSkip) or "") .. ".")
  st.job.phase = "breed"
  st.job.sub = st.job.sub or "discover"
  save()
  dump(true)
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
  end
  if #list > 0 then fetch(list) end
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
  st.repairAt = st.repairAt or {}
  if st.repairAt[c.key] and L.now() - st.repairAt[c.key] < 3600 and L.now() >= st.repairAt[c.key] then return false end
  st.repairAt[c.key] = L.now()
  L.log("Чиню клетку " .. c.key .. " (" .. tostring(why) .. "): заново грядка.")
  local r, w = prepCell(c)
  if L.pos.h ~= L.TRAVEL then L.toH(L.TRAVEL) end
  if r == "skip" then
    st.skip = st.skip or {}; st.skip[c.key] = w
    L.log("!! Клетка " .. c.key .. " пропущена: " .. tostring(w))
    rebuildField()
  end
  return r == "ok"
end
-- пашня пропала (стала землёй): чаще всего — нет воды в 4 блоках от клетки
local function noteRevert(c)
  st.revert = st.revert or {}
  local n = (st.revert[c.key] or 0) + 1
  st.revert[c.key] = n
  L.log("Пашня в " .. c.key .. " снова стала землёй (" .. n .. "-й раз) — вспахиваю заново.")
  local any, dry = 0, 0
  for _, v in pairs(st.revert) do any = any + 1; if v >= 2 then dry = dry + 1 end end
  if n >= 2 or any >= 5 then
    L.alert("dry", "Пашня пропадает — проверь воду вокруг поля: вода должна быть не дальше 4 блоков от каждой грядки (клетка " .. c.key .. ").", 600)
  end
  if n >= 2 then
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
    newBagsFrom(L.swing(), keep and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true } or { junk = true })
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
  L.log("На клетке " .. c.key .. " лишний блок (" .. tostring(s.block) .. ") — убираю.")
  digDownLoop()
  st.cells[c.key] = {}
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
      newBagsFrom(L.swing(), inPlan(s.id) and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true } or { junk = true })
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
    newBagsFrom(L.swing(), info or { junk = true })
    r.child, r.mut = nil, nil
    if nb >= 2 then newDouble(c) else r.double = nil end
  end
  if s.id ~= S then
    -- копия родителя (предок, вид со старого плана) — не мутация
    local onField = false
    for _, p in ipairs(parentsList()) do if p.r.id == s.id then onField = true; break end end
    if (cs.from and s.id == cs.from) or onField or isAncestor(s.id) then
      return discard(inPlan(s.id) and { id = s.id, gr = s.gr, ga = s.ga, re = s.re, store = true } or nil)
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
    local many = not keep and mutBagsSoFar(s.id) >= cfg.mutBags   -- этого вида уже хватает в сундуке 2
    local slots = pickSeeds({ id = s.id, gr = s.gr, ga = s.ga, re = s.re, out = (not keep and not many) or nil,
      store = keep or nil, junk = many or nil, mut = true })
    addMut(s.id, s, many and 0 or #slots)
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
  -- обновление с 1.0.0: там пашня пропадала (робот вставал прямо над ней), клетки записались как «не вспахивается».
  -- Такие пропуски забыть и подготовить поле заново (руда, которую уже положили, не перекладывается).
  if st.job and tostring(st.version or "1.0.0") < "1.0.1" then
    local n = 0
    for k, why in pairs(st.skip or {}) do
      if tostring(why):find("не вспахивается") or tostring(why):find("не спуститься") then st.skip[k] = nil; n = n + 1 end
    end
    if n > 0 or (st.prep and not st.prep.done) then
      st.prep = { started = st.prep and st.prep.started, ore = st.prep and st.prep.ore }
      if st.job.phase == "breed" then st.job.phase = "prep" end
      st.upgraded = n
    end
  end
  -- с 1.0.0: если в «Запасе» уже что-то есть (записи о мешках) — робот знает, что туда стоит заглядывать
  if st.storeUsed == nil and (next(st.store) ~= nil or (st.prep and st.prep.done)) then st.storeUsed = true end
  if not L.loadPos() and type(st.pos) == "table" then
    L.pos.x, L.pos.z, L.pos.f, L.pos.h = tonumber(st.pos[1]) or 0, tonumber(st.pos[2]) or 0, tonumber(st.pos[3]) or 0, tonumber(st.pos[4]) or 2
  end
  local fld = math.floor(tonumber(cfg.fieldSize) or 9)
  L.canDig = function(x, h, z) return x >= 1 and x <= fld and z >= 0 and z < fld and h >= -3 and h <= cfg.clearAbove end
  L.onToolBreak = function(k) st.stat.broken = (st.stat.broken or 0) + 1 end
  rebuildField()
  MUT = L.loadMut(); st.mutN = #(MUT.l or {})
  return true
end

local function runLoop()
  local ok, err = pcall(function()
    if L.pos.h ~= L.TRAVEL then L.log("Робот не на высоте пути (h=" .. L.pos.h .. ") — поднимаюсь."); L.toH(L.TRAVEL) end
    local dirty = st.running
    st.running = true
    save()
    L.log("АВТО 9x9 v" .. VERSION .. ": " .. short(target()) .. ", этап: " .. tostring(L.phaseOf(st)))
    if st.upgraded then
      L.log("Обновление до " .. VERSION .. ": поле подготовлю заново (в 1.0.0 пашня пропадала). Сначала расчистка, потом грядки.")
      st.upgraded = nil
    end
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
      if ph == "prep" then prepare()
      elseif ph == "breed" then
        lap()
        if not L.stopRequested and st.job.phase == "breed" then L.sleep(cfg.lapPause) end
      elseif ph == "finish" then finish()
      else break end
    end
  end)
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
  print("=== АВТО 9x9 v" .. VERSION .. " ===")
  if not chooseTarget() then print("Выход."); return end
  runLoop()
end
CMDS.start = function()
  if not init() then return end
  print("=== АВТО 9x9 v" .. VERSION .. " ===")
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
