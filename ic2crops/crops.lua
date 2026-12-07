-- crops.lua : робот для вывода и прокачки семян IC2 (OpenComputers 1.7.10, McSkill HiTech).
-- Команды: crops help
local args = { ... }
local fs = require("filesystem")
local computer = require("computer")
local sides = require("sides")

local function loadLib()
  local fn, err = loadfile("/home/crops/crops_lib.lua")
  if not fn then fn, err = loadfile("crops_lib.lua") end
  if not fn then error("нет crops_lib.lua: " .. tostring(err), 0) end
  return fn()
end
local L = loadLib()
local D = L.D

local cfg
local function loadCfg()
  local ok, c = pcall(L.loadMod, "crops_cfg")
  if not ok or type(c) ~= "table" then error("ошибка в crops_cfg.lua: " .. tostring(c), 0) end
  c.pos = c.pos or {}
  local defpos = { home = { 0, 0 }, supply = { 0, 1 }, output = { 0, 2 }, trash = { 0, 3 }, input = { 0, 4 }, scan = { 0, 5 } }
  for k, v in pairs(defpos) do c.pos[k] = c.pos[k] or v end
  c.fb = c.fb or {}
  local fbdef = { probeAfter = 4, xTimeout = 90, pTimeout = 150, crossWait = 2, semi = false, hours = 12 }
  for k, v in pairs(fbdef) do if c.fb[k] == nil then c.fb[k] = v end end
  local def = { fieldSize = 9, goalGrowth = 23, goalGain = 31, maxResistance = 1, finalGrowth31 = false, goalParents = 4,
    maxParents = 12, spreadCount = 16, produce = "output", chargeBelow = 0.3, lapPause = 15, sticksMin = 24, useWeedEx = true,
    weedExEvery = 8, fertilizeBelow = 40, hydrateBelow = 60, matureTimeout = 45, allowGregTech = false, mode = "auto", targets = { "stickreed" } }
  for k, v in pairs(def) do if c[k] == nil then c[k] = v end end
  if c.goalGrowth > 23 then
    print("ВНИМАНИЕ: goalGrowth > 23 — такие растения ведут себя как сорняки. Ставлю 23, для 31 используй finalGrowth31 = true.")
    c.goalGrowth = 23
  end
  return c
end

local st, F
local function save()
  st.pos = { L.pos.x, L.pos.z, L.pos.f }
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

---------------------------------------------------------------- цель и этапы
local function target() return st.job and st.job.target end
local function speciesOk(id)
  if D.species[id] then return true end
  if D.gregtech[id] then return cfg.allowGregTech or (st.seenNames and st.seenNames[id]) end
  return false
end
local function startJob()
  st.jobIndex = st.jobIndex or 1
  while st.jobIndex <= #cfg.targets do
    local t = D.id(cfg.targets[st.jobIndex])
    if t and speciesOk(t) then
      if not st.job or st.job.target ~= t then
        st.job = { target = t, phase = "discover", started = L.now(), spreadDone = 0, discovered = 0 }
        st.cells = {}
        L.log("ЦЕЛЬ: " .. D.ru(t) .. ". " .. ((D.species[t] or {}).needs or ""))
        local sp = D.species[t]
        if sp and sp.parents and #sp.parents > 0 then
          local names = {}
          for _, p in ipairs(sp.parents) do names[#names + 1] = D.ru(p) end
          L.log("  родители для открытия: " .. table.concat(names, ", ") .. " (" .. sp.chance .. ")")
        end
      end
      return true
    end
    L.log("Пропускаю цель '" .. tostring(cfg.targets[st.jobIndex]) .. "': неизвестна или нет GregTech (allowGregTech).")
    st.jobIndex = st.jobIndex + 1
  end
  st.job = nil
  return false
end
local function grCap()
  local j = st.job
  if j and (j.phase == "final" or j.finalDone) then return 31 end
  return cfg.goalGrowth
end
local countTarget
local function allowedParent(id)
  local t = target()
  if id == t then return true end
  -- родители-предки нужны при открытии и пока родителей цели меньше 4 (иначе скрещиваться нечему)
  if st.job.phase ~= "discover" and countTarget() >= math.max(4, cfg.goalParents) then return false end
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
  return r and r.id == target() and r.gr and r.gr >= grCap() and r.ga >= cfg.goalGain and r.re <= cfg.maxResistance
end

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

---------------------------------------------------------------- мешки с известными статами (журнал слотов)
st = nil
local function bags()
  st.bags = st.bags or {}
  -- проверить, что в слотах всё ещё мешки
  for slot, _ in pairs(st.bags) do
    local s = L.stack(slot)
    if not s or L.kindOf(s) ~= "bag" then st.bags[slot] = nil end
  end
  return st.bags
end
local function bestBag(filter)
  local best, bslot
  for slot, b in pairs(bags()) do
    if not b.out and (not filter or filter(b)) then
      local sc = b.gr and score(b) or (b.fscore or -999)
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
  while L.energyFrac() < 0.95 and L.now() - t0 < 900 do
    L.sleep(3)
  end
  if L.energyFrac() < 0.5 then L.log("Зарядка идёт медленно: проверь, что под домом Зарядное устройство и на него подан редстоун-сигнал/энергия.") end
end
local function restock(force)
  local need = L.count("stick") < cfg.sticksMin
  if not need and ((L.count("weedex") == 0 and cfg.useWeedEx) or L.count("fert") == 0) then
    -- не ездить каждый обход, если в сундуке этого нет
    need = not st.lastRestock or L.now() - st.lastRestock > 600
  end
  if not force and not need then return end
  st.lastRestock = L.now()
  L.goP(cfg.pos.supply)
  if not L.chestSize() then L.log("Нет сундука «Снабжение» в " .. table.concat(cfg.pos.supply, ",")); return end
  -- палки: до 2 стаков; Weed-EX, удобрение, ячейки, тяпка — по одному стаку, если нет
  local sticks = L.count("stick")
  local want = { stick = (sticks < 64) and 2 or ((sticks < 128) and 1 or 0), weedex = (L.count("weedex") == 0) and 1 or 0, fert = (L.count("fert") < 8) and 1 or 0,
    hydr = (L.count("hydr") == 0) and 1 or 0, trowel = (L.count("trowel") == 0) and 1 or 0 }
  local got = {}
  L.takeFrom(function(s)
    local k = L.kindOf(s)
    if want[k] and (got[k] or 0) < want[k] then got[k] = (got[k] or 0) + 1; return true end
    return false
  end, 6)

end
local function dump(force)
  bags()
  if not force then
    for _, b in pairs(st.bags) do if b.out then force = true end end
  end
  if not force and L.freeSlots() > 4 then return end
  -- готовые мешки и урожай -> «Готовые семена и урожай»
  L.goP(cfg.pos.output)
  if L.chestSize() then
    local moved = 0
    L.dumpTo(function(s, slot)
      local k = L.kindOf(s)
      if k == "bag" then
        local b = st.bags[slot]
        return (b and b.out) and true or false
      end
      if k == "other" and not isPlantable(slot) and cfg.produce ~= "trash" then return true end
      return false
    end, function(slot, s)
      if L.kindOf(s) == "bag" then moved = moved + 1; st.bags[slot] = nil end
    end)
    for _, b in pairs(st.bags) do
      if b.out and not st.warnOut then st.warnOut = true; L.log("!! Сундук «Готовые семена» полон — освободи его или поставь туда трубу/воронку в хранилище.") end
    end
    if moved > 0 and st.job then
      st.job.spreadDone = (st.job.spreadDone or 0) + moved
      L.log("В сундук «Готовые семена» положено мешков: " .. moved .. " (всего " .. st.job.spreadDone .. ")")
    end
  end
  -- мешки «на анализ» (полуавтомат) -> сундук «На анализ»
  local anyScan = false
  for _, b in pairs(st.bags) do if b.toScan then anyScan = true end end
  if anyScan then
    L.goP(cfg.pos.scan)
    if L.chestSize() then
      L.dumpTo(function(s, slot)
        local b = st.bags[slot]
        return L.kindOf(s) == "bag" and b and b.toScan and true or false
      end, function(slot) st.bags[slot] = nil end)
      local left = 0
      for _, b in pairs(st.bags) do if b.toScan then b.toScan = nil; b.junk = true; left = left + 1 end end
      if left > 0 and (not st.warnScan or L.now() - st.warnScan > 1800) then
        st.warnScan = L.now()
        L.log("!! Сундук «На анализ» полон: " .. left .. " мешк. ушли в мусор. Разбери его (Анализатор агрокультур) и введи crops enter.")
      end
    end
  end
  -- запас: держим не больше 4 мешков с журналом (лучшие), остальные — в мусор
  local res = {}
  for slot, b in pairs(st.bags) do
    if not b.out and not b.junk and not b.toScan and b.src ~= "input" then
      res[#res + 1] = { slot = slot, sc = b.gr and score(b) or (b.fscore or -999) }
    end
  end
  table.sort(res, function(a, b) return a.sc > b.sc end)
  for i = 5, #res do st.bags[res[i].slot].junk = true end
  -- лишние мешки (без записи в журнале) -> «Мусор»
  L.goP(cfg.pos.trash)
  if L.chestSize() then
    L.dumpTo(function(s, slot)
      if L.kindOf(s) == "bag" then
        local b = st.bags[slot]
        return not (b and not b.junk)
      end
      return (L.kindOf(s) == "other" and not isPlantable(slot) and cfg.produce == "trash")
    end, function(slot) st.bags[slot] = nil end)
    if L.freeSlots() < 3 then
      -- «Готовые» переполнен: урожай тоже в мусор
      L.dumpTo(function(s, slot) return L.kindOf(s) == "other" and not isPlantable(slot) end)
    end
  end
  if L.freeSlots() < 2 then
    if not st.warnFull or L.now() - st.warnFull > 900 then
      st.warnFull = L.now()
      L.log("!! Инвентарь робота полон, а сундуки не принимают. Освободи «Готовые семена» и «Мусор» (лучше мусорку/ведро из мода).")
    end
    L.sleep(60)
  end
  save()
end

---------------------------------------------------------------- семена от игрока
local function fetchInput(limit)
  L.goP(cfg.pos.input)
  if not L.chestSize() then L.log("Нет сундука «Семена от игрока» в " .. table.concat(cfg.pos.input, ",")); return 0 end
  st.plantables = st.plantables or {}
  local mode = effMode()
  local got = L.takeFrom(function(s, cs)
    local k = L.kindOf(s)
    if k == "stick" or k == "weedex" or k == "fert" or k == "hydr" or k == "trowel" then return false end
    if k == "bag" then
      local lid = D.idFromLabel(s.label)
      if lid and not allowedParent(lid) then return false end
      return true
    end
    -- предметы-семена (тростник, адский нарост, кофейные зёрна...): только нужные для текущей цели
    local id = D.fromDrop(s.name, s.label)
    return id ~= nil and allowedParent(id)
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
  local r = rec(c)
  if s.kind == "air" then
    local ok, why = L.placeStick()
    if not ok then L.log("Не поставить палку в " .. c.key .. ": " .. tostring(why) .. " (под клеткой должна быть ГРЯДКА)"); return false end
  end
  local b = st.bags[slot]
  L.plant(slot)
  if L.R.count(slot) == 0 or (L.stack(slot) and L.kindOf(L.stack(slot)) ~= "bag" and b) then st.bags[slot] = nil end
  local s2 = L.scan()
  local m = effMode()
  if m == "full" then
    if s2.kind == "crop" then
      st.cells[c.key] = { id = s2.id, gr = s2.gr, ga = s2.ga, re = s2.re, planted = L.now(), size = s2.size }
      L.log(string.format("Посадил %s в %s: Gr%s Ga%s Re%s", D.ru(s2.id), c.key, tostring(s2.gr), tostring(s2.ga), tostring(s2.re)))
      return true
    end
    L.log("Посадка в " .. c.key .. " не удалась (предмет не сажается или мало света).")
    if st.plantables then st.plantables[slot] = nil end
    return false
  end
  -- резервный режим: проверить нельзя, верим
  st.cells[c.key] = { planted = L.now(), assumed = b and b.id, gr = b and b.gr, ga = b and b.ga, re = b and b.re,
    fscore = b and b.fscore, src = b and b.src or "item" }
  if b and b.gr then st.cells[c.key].stats = true end
  L.log("Посадил (без проверки вида) в " .. c.key)
  return true
end

-- снять зрелого потомка в X-клетке: вернуть новые слоты мешков
local function pickSeeds(info)
  local diff = L.swing()
  local slots = newBagsFrom(diff, info)
  return slots
end

-- заменить худшего родителя (или занять пустую P-клетку) мешком из слота
local function replaceParent(slot, newScore, back)
  local empty, worst, wsc
  for _, c in ipairs(F.porder) do
    if c.rank <= cfg.maxParents then
      local r = st.cells[c.key]
      if not r or (not r.id and not r.planted) then
        if not empty then empty = c end
      else
        local sc
        if r.id and r.id ~= target() then sc = -10000
        elseif r.gr then sc = score(r)
        else sc = r.fscore or -5000 end
        if not wsc or sc < wsc then worst, wsc = c, sc end
      end
    end
  end
  -- цель сажаем как можно ближе к центру: самая центральная клетка, где пусто или не цель
  local dest
  for _, c in ipairs(F.porder) do
    if c.rank <= cfg.maxParents then
      local r = st.cells[c.key]
      local id = r and (r.id or r.assumed)
      if not r or (not r.id and not r.planted) or (id and id ~= target()) or (r.planted and not id and effMode() ~= "full") then
        dest = c; break
      end
    end
  end
  if dest and dest ~= empty then
    local r = st.cells[dest.key]
    if r and r.id == nil and r.planted and effMode() ~= "full" and r.fscore and wsc and r.fscore > wsc then dest = nil end
  end
  if not dest then
    if not worst or (newScore and wsc and newScore <= wsc) then return false end
    dest = worst
  end
  L.go(dest.x, dest.z)
  local s = L.scan()
  if s.kind == "crop" or s.kind == "weed" or (s.kind == "stick" and st.cells[dest.key] and st.cells[dest.key].planted) then
    local diff = L.swing()
    newBagsFrom(diff, { junk = true })
    s = L.scan()
  end
  clearRec(dest)
  local ok = plantHere(dest, s, slot)
  if back then L.go(back.x, back.z) end
  return ok, dest
end

---------------------------------------------------------------- ПОЛНЫЙ режим: обработка клетки
local function care(s)
  if s.kind ~= "crop" then return end
  if s.fert and s.fert < cfg.fertilizeBelow then L.applyItem("fert") end
  if s.hydr and s.hydr < cfg.hydrateBelow then L.applyItem("hydr") end
end
-- Weed-EX только на ПУСТЫЕ палки: на растении-«сорняке» (Growth ≥ 24) он может срезать статы.
-- s.weedex (полный режим) — запас Weed-EX в палке (0..150, +50 за применение, тает ~1 за 10 тиков кропа).
local function weedex(c, r, s)
  if not cfg.useWeedEx then return end
  if s and s.weedex ~= nil then
    if s.weedex >= 50 then return end
  elseif r.lastEx and L.now() - r.lastEx < cfg.weedExEvery * 60 then return end
  if L.applyItem("weedex") then r.lastEx = L.now() end
end

-- новая двойная палка в X-клетке (после срезания старая палка ломается и Weed-EX пропадает)
local function newDouble(c)
  local r = rec(c)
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
    L.removeWeed(false); clearRec(c); return
  end
  if s.kind == "crop" then
    st.seenNames = st.seenNames or {}
    st.seenNames[s.id] = true
    if not allowedParent(s.id) or c.rank > cfg.maxParents then
      L.log("Убираю " .. D.ru(s.id) .. " из " .. c.key .. " (не нужен для текущей цели).")
      local diff = L.swing()
      newBagsFrom(diff, { junk = true })
      clearRec(c); return
    end
    r.id, r.gr, r.ga, r.re, r.size = s.id, s.gr, s.ga, s.re, s.size
    r.planted = r.planted or L.now()
    care(s)
    return
  end
  -- пусто (воздух или пустая палка)
  r.id = nil
  if c.rank > cfg.maxParents then return end
  local slot = materialSlot(st.job.phase == "discover")
  if slot then plantHere(c, s, slot) end
end

local function fullX(c, s)
  local r = rec(c)
  local nb = plantedNeighbors(c)
  if s.kind == "air" then
    if nb >= 2 then newDouble(c) end
    return
  end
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
  local function discard(why)
    st.stat.removed = (st.stat.removed or 0) + 1
    local diff = L.swing()
    newBagsFrom(diff, { junk = true })
    r.child = nil
    if nb >= 2 then newDouble(c) else r.double = nil end
  end
  if s.id ~= t then
    if s.id ~= "weed" and not r.reported then
      L.log("Кросс в " .. c.key .. " дал " .. D.ru(s.id) .. " — не цель, убираю.")
    end
    return discard("вид")
  end
  if s.gr == nil then return discard("нет статов") end
  if s.gr > grCap() then return discard("Growth выше " .. grCap()) end
  local sc = score(s)
  local purpose
  if st.job.phase == "discover" then purpose = "parent"
  elseif st.job.phase == "spread" and goalOk(s) then purpose = "out"
  else
    -- лучше худшего родителя или есть место?
    local tp, worst = 0, nil
    for _, p in ipairs(parentsList()) do
      if p.c.rank <= cfg.maxParents then
        tp = tp + 1
        local psc = (p.r.id == t) and score(p.r) or -10000
        if not worst or psc < worst then worst = psc end
      end
    end
    local freeP = 0
    for _, pc in ipairs(F.porder) do
      if pc.rank <= cfg.maxParents and not (st.cells[pc.key] and st.cells[pc.key].id) then freeP = freeP + 1 end
    end
    if freeP > 0 or (worst and sc > worst) then purpose = "parent" end
  end
  if not purpose then return discard("не лучше родителей") end
  r.child = r.child or { at = L.now(), purpose = purpose }
  r.child.purpose = purpose
  local mature = s.size and s.maxSize and s.size >= s.maxSize
  if not mature and L.now() - r.child.at < cfg.matureTimeout * 60 then
    care(s)
    return -- ждём дозревания
  end
  if not mature then L.log("Потомок в " .. c.key .. " не дозрел за " .. cfg.matureTimeout .. " мин — срезаю как есть" ..
    ((D.species[t] and D.species[t].block) and (" (нет блока под грядкой? нужно: " .. D.species[t].block .. ")") or "")) end
  local slots = pickSeeds({ id = t, gr = s.gr, ga = s.ga, re = s.re })
  newDouble(c)
  st.stat.kept = (st.stat.kept or 0) + 1
  if #slots == 0 then L.log("Потомок " .. c.key .. " не дал семян (не повезло)."); return end
  L.log(string.format("Потомок %s Gr%d Ga%d Re%d -> %d мешк. (%s)", D.ru(t), s.gr, s.ga, s.re, #slots,
    purpose == "out" and "в готовые" or "в родители"))
  if st.job.phase == "discover" then st.job.discovered = (st.job.discovered or 0) + #slots end
  local first = slots[1]
  if purpose == "parent" then
    replaceParent(first, sc, c)
    table.remove(slots, 1)
  end
  for _, sl in ipairs(slots) do
    local b = st.bags[sl]
    if b and (purpose == "out" or (st.job.phase == "spread" and goalOk(b))) then b.out = true end
  end
end

---------------------------------------------------------------- РЕЗЕРВНЫЙ режим
local function classify(diff)
  local found, amb, raw
  local n = 0
  for _, d in ipairs(diff) do
    local s = L.stack(d.slot)
    if s and L.kindOf(s) ~= "bag" and L.kindOf(s) ~= "stick" then
      n = n + (d.add or 1)
      local id, ambiguous = D.fromDrop(d.name, d.label)
      raw = raw or id
      -- урожай, который сам сажается (тростник, адский нарост...) и нужен цели — оставить как семена
      if id and D.species[id] and D.species[id].base and st.job.phase == "discover" and allowedParent(id) then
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

-- резервный режим: тяпкой проверить/убрать сорняк (виден только так)
local function fbWeed(c, s)
  if s.kind ~= "stick" then return false end
  local w, diff = L.trowelCheck()
  if w == false and diff and #diff > 0 then rec(c).pre = diff end
  if w then
    st.stat.weeds = (st.stat.weeds or 0) + 1
    L.log("Сорняк в " .. c.key .. " — убран тяпкой.")
    return true
  end
  if w == nil and not st.warnTrowel then
    st.warnTrowel = true
    L.log("!! Нет тяпки (Weeding Trowel) в «Снабжении»: в резервном режиме сорняки видны только тяпкой.")
  end
  return false
end

local function fbP(c, s)
  local r = rec(c)
  if fbWeed(c, s) then
    clearRec(c)
    return
  end
  if s.kind == "air" then
    st.cells[c.key] = {}
    if c.rank > cfg.maxParents then return end
    local slot = materialSlot(st.job.phase == "discover")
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
  if not id and amb then id = raw end -- у родителя «тростник» = годится и как предок
  if id then
    if allowedParent(id) then
      r.id = id; r.firstDrop = L.now(); r.speed = L.now() - r.planted; r.drops = n
      r.fscore = r.fscore or fbScore(r.speed, n)
      L.log(string.format("Родитель %s = %s (по урожаю), созрел за %.1f мин", c.key, D.ru(id), r.speed / 60))
    else
      L.log("Родитель " .. c.key .. " оказался " .. D.ru(id) .. " — убираю.")
      local d2 = L.swing(); newBagsFrom(d2, { junk = true }); clearRec(c)
    end
  elseif L.now() - r.planted > cfg.fb.pTimeout * 60 then
    L.log("Родитель " .. c.key .. " без урожая " .. cfg.fb.pTimeout .. " мин (сорняк/погиб?) — сбрасываю.")
    local d2 = L.swing(); newBagsFrom(d2, { junk = true }); clearRec(c)
  end
end

local function fbX(c, s)
  local r = rec(c)
  local nb = plantedNeighbors(c)
  if fbWeed(c, s) then
    st.cells[c.key] = {}
    newDouble(c)
    return
  end
  if s.kind == "air" then
    if nb >= 2 then st.cells[c.key] = {}; newDouble(c) end
    return
  end
  if s.kind == "other" then return end
  if not r.placed then r.placed = L.now(); r.double = true end
  local t = target()
  -- ждём, пока выбранный потомок отрастёт после пробного сбора
  if r.child and r.child.waitUntil then
    if L.now() < r.child.waitUntil then return end
    local info = { id = t, fscore = r.child.fscore, blind = true }
    local slots = pickSeeds(info)
    local keep = r.child.keep
    st.cells[c.key] = {}; newDouble(c)
    st.stat.kept = (st.stat.kept or 0) + 1
    if #slots == 0 then return end
    if st.job.phase == "discover" then st.job.discovered = (st.job.discovered or 0) + #slots end
    if effMode() == "semi" and st.job.phase ~= "discover" then
      for _, sl in ipairs(slots) do st.bags[sl].toScan = true end
      L.log("Потомок " .. D.ru(t) .. ": " .. #slots .. " мешк. -> сундук «На анализ» (просканируй Анализатором агрокультур).")
      return
    end
    if keep then
      replaceParent(slots[1], info.fscore, c)
      table.remove(slots, 1)
    end
    for _, sl in ipairs(slots) do
      if st.bags[sl] and st.job.phase == "spread" then st.bags[sl].out = true end
    end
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
    -- сравнить с худшим родителем
    local worst, freeP = nil, 0
    for _, pc in ipairs(F.porder) do
      if pc.rank <= cfg.maxParents then
        local pr = st.cells[pc.key]
        if pr and (pr.id or pr.planted) then
          local psc = (pr.id and pr.id ~= t) and -10000 or (pr.fscore or -5000)
          if not worst or psc < worst then worst = psc end
        else freeP = freeP + 1 end
      end
    end
    local keep = freeP > 0 or (worst and fsc > worst) or st.job.phase == "discover"
    local sp = D.species[t] or {}
    r.child = { fscore = fsc, keep = keep, waitUntil = L.now() + speed * (sp.regrow or 0.9) * 1.1 + 30 }
    L.log(string.format("Кросс %s: %s (по урожаю), рост ≈%.1f мин, дроп %d -> %s", c.key, D.ru(t), speed / 60, n,
      keep and "оставляю в родители" or "в запас/мусор"))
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
    -- в резервном режиме вид родителей известен только по урожаю/посадке
    for _, c in ipairs(F.porder) do
      local r = st.cells[c.key]
      if r and not r.id and r.assumed == target() then nT = nT + 1 end
    end
  end
  if j.phase == "discover" and nT >= 2 then
    j.phase = "stat"; L.log("ЭТАП: прокачка статов " .. D.ru(target()) .. " (родителей цели: " .. nT .. ")")
  end
  if m == "full" and (j.phase == "stat" or j.phase == "final") then
    local ok = 0
    for _, p in ipairs(parentsList()) do if goalOk(p.r) then ok = ok + 1 end end
    if ok >= cfg.goalParents then
      if j.phase == "stat" and cfg.finalGrowth31 then
        j.phase = "final"
        L.log("ЭТАП: Growth 31. ВНИМАНИЕ: растения с Growth ≥ 24 ведут себя как сорняки и портят соседей. Держи Weed-EX в сундуке «Снабжение».")
      else
        if j.phase == "final" then j.finalDone = true end
        j.phase = "spread"; L.log("ЭТАП: размножение готовых семян -> сундук «Готовые семена».")
      end
    end
  end
  if m ~= "full" and j.phase == "stat" and L.now() - (j.started or 0) > cfg.fb.hours * 3600 then
    j.phase = "spread"; L.log("Резервный режим: " .. cfg.fb.hours .. " ч отбора прошло, перехожу к размножению.")
  end
  if j.phase == "spread" and (j.spreadDone or 0) >= cfg.spreadCount then
    j.phase = "done"; L.log("ЦЕЛЬ ГОТОВА: " .. D.ru(target()) .. ", мешков в сундуке: " .. j.spreadDone)
  end
end

local function clearField(keepBags)
  L.log("Очищаю поле перед следующей целью...")
  for _, c in ipairs(F.route) do
    L.go(c.x, c.z)
    local s = L.scan()
    if s.kind == "crop" or s.kind == "weed" or s.kind == "stick" then
      local r = st.cells[c.key]
      local diff = L.swing()
      local good = keepBags and c.t == "P" and r and r.id == target()
      newBagsFrom(diff, good and { id = r.id, gr = r.gr, ga = r.ga, re = r.re, out = true } or { junk = true })
      if L.freeSlots() < 3 then dump(true) end
    end
  end
  st.cells = {}
  dump(true)
end

---------------------------------------------------------------- обход
local function lap()
  local m = effMode()
  st.stat = st.stat or {}
  chargeIfNeeded()
  restock()
  dump()
  if L.count("stick") == 0 then
    if not st.warnSticks or L.now() - st.warnSticks > 900 then st.warnSticks = L.now(); L.log("!! Нет палок для культур: жду. Положи палки (IC2 Crop) в сундук «Снабжение» — на каждое скрещивание уходит 1 палка.") end
    L.goP(cfg.pos.home)
    L.sleep(60)
    st.lastRestock = nil
    return
  end
  if st.job.phase == "discover" or m == "semi" then
    local haveMat = materialSlot(st.job.phase == "discover")
    local emptyP = 0
    for _, c in ipairs(F.porder) do
      local r = st.cells[c.key]
      if c.rank <= cfg.maxParents and not (r and (r.id or r.planted)) then emptyP = emptyP + 1 end
    end
    if (emptyP > 0 and not haveMat) or m == "semi" then fetchInput(math.min(8, math.max(1, emptyP))) end
    if st.job.phase == "discover" and emptyP > 0 and not materialSlot(true) and countTarget() == 0 then
      local planted = 0
      for _, c in ipairs(F.porder) do local r = st.cells[c.key]; if r and (r.id or r.planted) then planted = planted + 1 end end
      if planted < 2 and (not st.warnMat or L.now() - st.warnMat > 1800) then
        st.warnMat = L.now()
        local sp = D.species[target()] or {}
        local names = {}
        for _, p in ipairs(sp.parents or {}) do names[#names + 1] = D.ru(p) end
        L.log("!! Нечего сажать для открытия " .. D.ru(target()) .. ": положи в сундук «Семена от игрока» семена: " ..
          (#names > 0 and table.concat(names, ", ") or D.ru(target())) .. " (или мешки семян цели).")
      end
    end
  end
  if m == "semi" then
    for slot, b in pairs(bags()) do
      if b.src == "input" and b.gr and (b.id == nil or b.id == target()) then
        b.id = target()
        local ok = replaceParent(slot, score(b))
        if not ok then b.junk = true end
      end
    end
  end
  for i, c in ipairs(F.route) do
    if L.energyFrac() < cfg.chargeBelow * 0.7 then chargeIfNeeded(true) end
    if L.freeSlots() < 2 then dump(true) end
    L.go(c.x, c.z)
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
    if i % 9 == 0 then save() end
    os.sleep(0)
  end
  st.stat.laps = (st.stat.laps or 0) + 1
  updatePhase()
  save()
end

---------------------------------------------------------------- определение режима
local function detect(verbose)
  local function say(x) L.log(x) end
  L.cropKeysSeen = false
  local s = L.scan()
  if L.cropKeysSeen then return "full", "клетка под роботом" end
  -- пройти поле до первого растения
  local sawCrop = false
  for _, c in ipairs(F.route) do
    L.go(c.x, c.z)
    s = L.scan()
    if L.cropKeysSeen then return "full", "клетка " .. c.key end
    if s.kind == "stick" then sawCrop = true end
  end
  -- тестовая посадка в первую клетку родителя
  local c = F.porder[1]
  say("Растений с данными не нашёл. Пробная посадка в " .. c.key .. "...")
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

---------------------------------------------------------------- команды
local function header()
  print("=== IC2-кропы: робот OpenComputers ===")
end
local function init(needRobot)
  cfg = loadCfg()
  st = L.loadState()
  st.stat = st.stat or {}
  st.cells = st.cells or {}
  st.bags = st.bags or {}
  F = L.buildField(cfg)
  if needRobot then
    local ok, why = L.need()
    if not ok then print(why); return false end
    if st.pos then L.pos.x, L.pos.z, L.pos.f = st.pos[1] or 0, st.pos[2] or 0, st.pos[3] or 0 end
  end
  return true
end

local cmd = (args[1] or "help"):lower()
local CMDS = {}

CMDS.help = function()
  header()
  print("crops run            — запуск (Q — остановить после обхода)")
  print("crops test [nomove]  — проверка робота, сундуков, поля и РЕЖИМА (= ic2crops_test)")
  print("crops status         — режим, цель, этап, родители")
  print("crops scan           — пройти поле и показать карту")
  print("crops targets        — список целей и пути выведения")
  print("crops path <вид>     — родители и требования вида")
  print("crops goal <вид>     — сделать вид текущей целью")
  print("crops next           — пропустить текущую цель")
  print("crops mode auto|full|fallback|semi — режим вручную")
  print("crops enter          — полуавтомат: ввести статы мешков из сундука «Семена от игрока»")
  print("crops home           — вернуться домой; crops sethome — «я поставил робота домой»")
  print("crops clear          — снять всё с поля (спросит)")
  print("crops reset          — забыть состояние (поле не трогает)")
  print("crops log            — последние строки журнала")
end

CMDS.targets = function()
  init(false)
  print("Цели из crops_cfg.lua (по порядку):")
  for i, t in ipairs(cfg.targets) do
    local id = D.id(t)
    print(string.format(" %d. %s%s", i, D.ru(id), (st.jobIndex == i) and "  <- сейчас" or ""))
  end
  print("")
  print("Все известные виды IC2:")
  local ids = {}
  for id in pairs(D.species) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local sp = D.species[id]
    print(string.format(" %-11s T%d  %s", id, sp.tier, sp.ru))
  end
  print("GregTech (только если есть мод): plumbilia argentia coppon tine nickelback oilberries")
  print("  bobsyeruncleranks diareed blazereed withereed")
end

CMDS.path = function()
  init(false)
  local id = D.id(args[2] or "")
  local sp = D.species[id or ""]
  if not sp then print("Неизвестный вид. Список: crops targets"); return end
  print(sp.ru .. "  (tier " .. sp.tier .. ")")
  if #sp.parents > 0 then
    local n = {}
    for _, p in ipairs(sp.parents) do n[#n + 1] = D.ru(p) end
    print("Родители для открытия: " .. table.concat(n, ", "))
  end
  print("Шанс: " .. sp.chance)
  if sp.needs ~= "" then print("Требования: " .. sp.needs) end
  if sp.base then print("Можно посадить прямо предметом.") end
end

CMDS.status = function()
  init(false)
  header()
  local m, auto = effMode()
  print("Режим: " .. modeRu(m) .. (auto and "  (авто: пока не видел данных растений)" or ""))
  if not st.job then print("Цель: нет (запусти crops run)"); return end
  print("Цель: " .. D.ru(st.job.target) .. "   этап: " .. tostring(st.job.phase) .. "   готовых мешков: " .. tostring(st.job.spreadDone or 0) .. "/" .. cfg.spreadCount)
  print(string.format("Цель статов: Gr ≥ %d (макс %d), Ga ≥ %d, Re ≤ %d", grCap(), grCap(), cfg.goalGain, cfg.maxResistance))
  print("Родители:")
  for _, p in ipairs(parentsList()) do
    local r = p.r
    if r.gr then print(string.format("  %-6s %-28s Gr%2d Ga%2d Re%2d", p.c.key, D.ru(r.id), r.gr, r.ga, r.re))
    else print(string.format("  %-6s %-28s рост %.1f мин", p.c.key, D.ru(r.id), (r.speed or 0) / 60)) end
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
  print("Состояние забыто. Поставь робота домой (на зарядку, лицом к полю) и запусти crops run.")
end

CMDS.mode = function()
  init(false)
  local m = (args[2] or ""):lower()
  if m ~= "auto" and m ~= "full" and m ~= "fallback" and m ~= "semi" then print("crops mode auto|full|fallback|semi"); return end
  st.modeOverride = (m ~= "auto") and m or nil
  L.saveState(st)
  print("Режим: " .. m)
end

CMDS.goal = function()
  init(false)
  local id = D.id(args[2] or "")
  if not id or not (D.species[id] or D.gregtech[id]) then print("Неизвестный вид. Список: crops targets"); return end
  local found
  for i, t in ipairs(cfg.targets) do if D.id(t) == id then found = i end end
  if not found then print("Вида нет в targets в crops_cfg.lua — добавь его туда."); return end
  st.jobIndex = found; st.job = nil
  L.saveState(st)
  print("Текущая цель: " .. D.ru(id) .. ". Запусти crops run (поле лучше очистить: crops clear).")
end

CMDS.next = function()
  init(false)
  st.jobIndex = (st.jobIndex or 1) + 1; st.job = nil
  L.saveState(st)
  print("Перешёл к цели №" .. st.jobIndex)
end

CMDS.sethome = function()
  init(false)
  st.pos = { 0, 0, 0 }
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
    L.go(c.x, c.z)
    local s = L.scan()
    local ch = ({ air = ".", stick = "#", weed = "w", other = "?", unknown = "!" })[s.kind] or "C"
    rows[c.z] = rows[c.z] or {}
    rows[c.z][c.x] = ch
    if s.kind == "crop" then print(string.format("  %-6s %-26s Gr%s Ga%s Re%s размер %s/%s", c.key, D.ru(s.id),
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
  for _, n in ipairs({ "robot", "inventory_controller", "geolyzer", "internet", "chunkloader" }) do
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
  local m, why = detect(true)
  if m then st.detected = m end
  L.goP(cfg.pos.home); L.faceHome(); save()
  if m == "full" then
    print("РЕЖИМ: ПОЛНЫЙ — геоанализатор отдаёт вид и Growth/Gain/Resistance (" .. tostring(why) .. ").")
    print("Робот сам выведет цели и прокачает статы до Gr " .. cfg.goalGrowth .. " / Ga " .. cfg.goalGain .. " / Re ≤ " .. cfg.maxResistance .. ".")
  elseif m == "fallback" then
    print("РЕЖИМ: РЕЗЕРВНЫЙ — " .. tostring(why) .. ".")
    print("Вид робот узнаёт по урожаю, статы — только косвенно (скорость роста).")
    print("Для точных статов: crops mode semi + Анализатор агрокультур (см. гайд).")
  else
    print("РЕЖИМ НЕ ОПРЕДЕЛЁН: " .. tostring(why))
    print("crops run всё равно можно запускать: робот переключится сам, как только увидит данные растения.")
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
      local line = io.read() or ""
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
  local a = (io.read() or ""):lower()
  if a ~= "y" and a ~= "д" then print("Отмена."); return end
  if not st.job then startJob() end
  clearField(true)
  L.goP(cfg.pos.home); L.faceHome(); save()
  print("Поле очищено.")
end

CMDS.run = function()
  if not init(true) then return end
  header()
  if not st.pos then print("Считаю, что робот стоит дома (над зарядкой) лицом к полю. Если нет — поставь и введи crops sethome.") end
  if not startJob() then print("Все цели из crops_cfg.lua выполнены или недоступны. Измени targets."); return end
  local m = effMode()
  print("Режим: " .. modeRu(m) .. ".  Q — остановиться после обхода.")
  L.stopRequested = false
  while not L.stopRequested do
    local ok, err = pcall(lap)
    if not ok then
      if tostring(err):find("interrupted") then L.stopRequested = true; break end
      L.log("ОШИБКА в обходе: " .. tostring(err))
      save()
      L.sleep(10)
      pcall(function() L.goP(cfg.pos.home) end)
    end
    if st.job and st.job.phase == "done" then
      local spread = st.job
      L.log("Цель выполнена: " .. D.ru(spread.target))
      pcall(clearField, true)
      st.jobIndex = (st.jobIndex or 1) + 1
      st.job = nil
      if not startJob() then L.log("ВСЕ ЦЕЛИ ГОТОВЫ. Семена — в сундуке «Готовые семена»."); break end
    end
    if L.stopRequested then break end
    L.goP(cfg.pos.home); L.faceHome(); save()
    L.sleep(cfg.lapPause)
  end
  pcall(function() L.goP(cfg.pos.home); L.faceHome() end)
  save()
  print("Остановлен. Состояние сохранено: crops run продолжит с того же места.")
end

local fn = CMDS[cmd]
if not fn then print("Неизвестная команда: " .. cmd); CMDS.help(); return end
local ok, err = pcall(fn)
if not ok then
  if tostring(err):find("interrupted") then print("Прервано."); pcall(save) return end
  print("Ошибка: " .. tostring(err))
end
