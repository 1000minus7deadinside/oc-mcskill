-- breeder.lua : робот-селекционер Botany (OpenComputers 1.7.10)
-- Выводит все 47 видов и все 80 основных цветов, по одному образцу каждого кладёт в сундук OUTPUT.
-- Запуск:  breeder          - работа (продолжает с сохранённого места)
--          breeder status   - что найдено, что делает каждая клетка
--          breeder home     - сказать роботу "ты на базе (x=0), смотришь вдоль дорожки"
--          breeder reset    - стереть прогресс (осторожно!)
package.path = "/home/botany/?.lua;" .. package.path
local L     = require("bot_lib")
local D     = require("botany_data")
local sides = require("sides")
local cfg   = dofile("/home/botany/breeder_cfg.lua")
L.init(cfg)

local args = { ... }
local STATE = "breeder.state"

local function newState()
  return { foundSp = {}, foundCol = {}, cells = {}, lib = {}, out = { sp = {}, col = {}, n = {} },
           carried = {}, stats = { harvest = 0, cuts = 0, newSp = 0, newCol = 0, start = L.now() } }
end
local S = L.load(STATE) or newState()
for i = 1, #cfg.cells do S.cells[i] = S.cells[i] or { pt = {}, seen = {}, a0 = {} } end
S.out.n = S.out.n or {}
-- целевые виды участка (cfg.onlyTargets) и сколько копий каждого выдать (cfg.outCopies)
local TARGET = nil
if cfg.onlyTargets then TARGET = {}; for _, t in ipairs(cfg.onlyTargets) do TARGET[t] = true end end
local function outCap(sp) return (TARGET == nil or TARGET[sp]) and (cfg.outCopies or 1) or 1 end
local function outMark(sp, col, d)
  if sp then
    S.out.n[sp] = math.max(0, (S.out.n[sp] or 0) + d)
    S.out.sp[sp] = S.out.n[sp] > 0 or nil
  end
  if col then S.out.col[col] = (d > 0) or nil end
end
-- нужно ещё копий этого вида для OUTPUT (только при outCopies > 1)
local function wantMore(sp) return outCap(sp) > 1 and (S.out.n[sp] or 0) < outCap(sp) end

local function save() L.save(STATE, S) end
L.moveHook = function(from, to) S.carried[to] = S.carried[from]; S.carried[from] = nil end

---------------------------------------------------------------- команды
local function countKeys(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end

if args[1] == "home" then L.setHome(); print("OK: позиция = база (x=0), взгляд вдоль дорожки"); return end
if args[1] == "reset" then
  io.write("Стереть весь прогресс селекции? (yes/no) ")
  if io.read() == "yes" then S = newState(); save(); print("Сброшено") end
  return
end
if args[1] == "status" then
  print(string.format("Видов найдено: %d/47   Цветов найдено: %d/80   Сборов: %d",
    countKeys(S.foundSp), countKeys(S.foundCol), S.stats.harvest))
  local miss = {}
  for _, sp in ipairs(D.order) do if not S.foundSp[sp] then miss[#miss + 1] = D.species[sp].ru end end
  print("Нет видов: " .. table.concat(miss, ", "))
  for i, c in ipairs(cfg.cells) do
    local j = S.cells[i].job
    local txt = "свободна"
    if j then
      if j.k == "col" then txt = "цвет " .. L.colorName(D, j.t)
      elseif j.k == "nur" then txt = "размножение " .. D.species[j.t].ru
      else txt = "мутация " .. D.species[j.t].ru end
      txt = txt .. string.format(" (%s + %s)%s, идёт %.0f мин", tostring(j.p[2]), tostring(j.p[4]),
        j.done and " [ГОТОВО, разбор]" or "", (L.now() - j.started) / 60)
    end
    print(string.format("Клетка %2d [%s] x=%d: %s", i, c.name or "?", c.x, txt))
  end
  return
end

---------------------------------------------------------------- индексы сундуков
local stock, stockCnt, botCnt, libCnt, libSpCnt = {}, {}, {}, {}, {}

local function rebuildLibCounts()
  libCnt, libSpCnt = {}, {}
  for _, e in pairs(S.lib) do
    libCnt[e.col] = (libCnt[e.col] or 0) + 1
    libSpCnt[e.sp] = (libSpCnt[e.sp] or 0) + 1
  end
end

local neededAsParent, neededCol = {}, {}
local stockFree, libFree = 54, 54
local stockCap = 4      -- сколько ботанических копий одного вида держать (считается от размера сундука)
local function avail(sp) return (stockCnt[sp] or 0) + (libSpCnt[sp] or 0) end

local STOCKS = cfg.stockChests or { "stock" }   -- можно несколько сундуков-складов

local function scanStock()
  stock, stockCnt, botCnt = {}, {}, {}
  local used, size = 0, 0
  for _, ch in ipairs(STOCKS) do
  local side = L.goChest(ch)
  size = size + L.scanChest(side, D, function(slot, info)
    used = used + 1
    if info.sp and (info.kind == "botany" or info.kind == "vanilla") then
      stock[info.sp] = stock[info.sp] or {}
      table.insert(stock[info.sp], { ch = ch, slot = slot, van = info.kind == "vanilla", col = info.col, n = info.size or 1 })
      stockCnt[info.sp] = (stockCnt[info.sp] or 0) + (info.size or 1)
      if info.kind == "botany" then botCnt[info.sp] = (botCnt[info.sp] or 0) + 1 end
      if not S.foundSp[info.sp] then S.foundSp[info.sp] = true; L.log("Вид в наличии: %s", D.species[info.sp].ru) end
      if info.col and not S.foundCol[info.col] then S.foundCol[info.col] = true end
    end
  end)
  end
  stockFree = size - used
  -- ёмкость: ванильные стаки + по stockCap копий каждого нужного вида + запас 3 слота
  local vslots, nneed = 0, 0
  for _, list in pairs(stock) do for _, it in ipairs(list) do if it.van then vslots = vslots + 1 end end end
  for _ in pairs(neededAsParent) do nneed = nneed + 1 end
  stockCap = math.max(cfg.minStock, math.floor((size - vslots - 3) / math.max(1, nneed)))
  if cfg.debugRoute then
    local t = {}
    for _, sp in ipairs(D.order) do if stockCnt[sp] then t[#t + 1] = sp:sub(1, 4) .. "=" .. stockCnt[sp] .. "/" .. (botCnt[sp] or 0) end end
    L.log("stock %s free=%d", table.concat(t, " "), stockFree)
  end
  -- ванильные цветы сортируем первыми (они гарантированно чистые)
  for _, list in pairs(stock) do table.sort(list, function(a, b) return (a.van and 1 or 0) > (b.van and 1 or 0) end) end
end

-- если склад почти полон: выкинуть лишние копии (вид больше не нужен или копий больше нормы)
local function evictStock()
  if stockFree >= 3 then return end
  for sp, list in pairs(stock) do
    local extra = (botCnt[sp] or 0) - (neededAsParent[sp] and stockCap or 0)
    for k = #list, 1, -1 do
      local it = list[k]
      if extra <= 0 or stockFree >= 6 then break end
      if not it.van then
        local d = L.takeOne(L.goChest(it.ch), it.slot)
        if not d then return end
        local toOut = (S.out.n[sp] or 0) < outCap(sp)
        S.carried[d] = { dest = toOut and "out" or "trash", sp = sp }
        if toOut then outMark(sp, nil, 1) end
        table.remove(list, k)
        stockCnt[sp] = stockCnt[sp] - 1; botCnt[sp] = botCnt[sp] - 1
        extra = extra - 1; stockFree = stockFree + 1
      end
    end
  end
end

local function scanLib()
  local side = L.goChest("colorlib")
  local seen = {}
  local used = 0
  local size = L.scanChest(side, D, function(slot, info)
    seen[slot] = true; used = used + 1
    local e = S.lib[slot]
    if e and info.sp ~= e.sp then S.lib[slot] = nil end   -- кто-то переложил предмет
  end)
  for slot in pairs(S.lib) do if not seen[slot] then S.lib[slot] = nil end end
  for _, e in pairs(S.lib) do
    S.foundCol[e.col] = true; S.foundSp[e.sp] = true
  end
  libFree = size - used
  rebuildLibCounts()
end

---------------------------------------------------------------- куда девать собранный цветок

local route0
local function route(sp, col) local d = route0(sp, col); if cfg.debugRoute then L.log("route %s %s -> %s", tostring(sp), tostring(col), d) end; return d end
route0 = function(sp, col)
  local needSp  = neededAsParent[sp] or wantMore(sp)
  local needCol = col and neededCol[col]
  -- 1) первый экземпляр того, что ещё нужно для селекции, оставляем себе
  if needCol and (libCnt[col] or 0) < cfg.keepPerColor and libFree > 0 then
    libCnt[col] = (libCnt[col] or 0) + 1; libSpCnt[sp] = (libSpCnt[sp] or 0) + 1; libFree = libFree - 1
    return "lib"
  end
  if needSp and avail(sp) < cfg.minStock and stockFree > 0 then
    stockCnt[sp] = (stockCnt[sp] or 0) + 1; botCnt[sp] = (botCnt[sp] or 0) + 1; stockFree = stockFree - 1
    return "stock"
  end
  -- 2) первый экземпляр каждого вида и каждого цвета -> в OUTPUT (для размножителя)
  if (S.out.n[sp] or 0) < outCap(sp) or (col and not S.out.col[col]) then
    outMark(sp, (col and not S.out.col[col]) and col or nil, 1)
    return "out"
  end
  -- 3) запас родителей
  if needSp and (botCnt[sp] or 0) < math.min(cfg.stockMax, stockCap) and stockFree > 0 then
    stockCnt[sp] = (stockCnt[sp] or 0) + 1; botCnt[sp] = (botCnt[sp] or 0) + 1; stockFree = stockFree - 1
    return "stock"
  end
  return "trash"
end

local function markFound(sp, col, why)
  if sp and not S.foundSp[sp] then
    S.foundSp[sp] = true; S.stats.newSp = S.stats.newSp + 1
    L.log("*** НОВЫЙ ВИД: %s (%s) ***", D.species[sp].ru, why or "")
  end
  if col and not S.foundCol[col] then
    S.foundCol[col] = true; S.stats.newCol = S.stats.newCol + 1
    L.log("*** НОВЫЙ ЦВЕТ: %s (вид %s) ***", L.colorName(D, col), sp and D.species[sp].ru or "?")
  end
end

-- разобрать новые предметы после сбора: пигмент -> цвет, черенок -> маршрут
-- pig = нужно ли определять цвет пигментом (только в цветовых работах: пигмент съедает цветок)
local function processHarvest(slots, cell, pig)
  local flowers, germs = {}, {}
  for _, s in ipairs(slots) do
    local info = L.identifySlot(s, D)
    if info then
      if info.kind == "botany" then
        if info.germ then germs[#germs + 1] = { s = s, sp = info.sp } else flowers[#flowers + 1] = { s = s, sp = info.sp } end
      elseif info.kind == "vanilla" then
        germs[#germs + 1] = { s = s, sp = info.sp, col = info.col }
      elseif info.kind == "pigment" then
        S.carried[s] = { dest = "pig" }
      else
        S.carried[s] = { dest = "trash" }
      end
    end
  end
  -- цветок (возраст>=1) -> пигмент -> цвет. Делаем это только если есть черенок той же особи,
  -- иначе сохраняем сам цветок (чтобы не потерять возможную новинку).
  local col = nil
  if pig and #flowers > 0 and #germs > 0 and cfg.usePigment and L.crafting then
    local c, pslot = L.pigmentColor(flowers[1].s, D)
    if c then
      col = c
      if pslot then S.carried[pslot] = { dest = "pig" } end
      table.remove(flowers, 1)
    end
  end
  local sp = (germs[1] and germs[1].sp) or (flowers[1] and flowers[1].sp)
  local all = {}
  for _, g in ipairs(germs) do all[#all + 1] = g end
  for _, f in ipairs(flowers) do all[#all + 1] = f end
  for _, it in ipairs(all) do
    local c = it.col or col
    -- мутация заменяет весь шаблон -> у нового вида цвета по умолчанию (проверено по исходникам)
    if not c and not pig and it.sp and not S.foundSp[it.sp] then c = D.species[it.sp].col end
    markFound(it.sp, c, cell and ("клетка " .. cell) or "")
    local dest = route(it.sp, c)
    S.carried[it.s] = { dest = dest, sp = it.sp, col = c }
  end
  S.stats.harvest = S.stats.harvest + 1
  return sp, col
end

---------------------------------------------------------------- выдача/выгрузка на базе
local function unload()
  -- всё, что лежит в роботе, раскладываем по сундукам
  local byDest = {}
  for s = 1, L.invSize do
    if L.r.count(s) > 0 and s ~= L.BONE_SLOT then
      local c = S.carried[s]
      if not c then
        local info = L.identifySlot(s, D)
        if info and (info.kind == "botany" or info.kind == "vanilla") then c = { dest = "stock", sp = info.sp, col = info.col }
        elseif info and info.name == "minecraft:dye" and info.dmg == 15 then c = { dest = "bone" }
        elseif info and info.kind == "pigment" then c = { dest = "pig" }
        else c = { dest = "trash" } end
      end
      if c.dest == "plant" then c.dest = c.from or "stock" end
      byDest[c.dest] = byDest[c.dest] or {}
      table.insert(byDest[c.dest], { s = s, c = c })
    end
  end
  for dest, list in pairs(byDest) do
    if dest == "bone" then
      for _, it in ipairs(list) do L.r.select(it.s); L.r.transferTo(L.BONE_SLOT) end
    elseif dest == "lib" then
      local side = L.goChest("colorlib")
      local size = L.inv.getInventorySize(side) or 0
      for _, it in ipairs(list) do
        local placed = false
        for cs = 1, size do
          if not S.lib[cs] and not L.inv.getStackInSlot(side, cs) then
            if L.dropToSlot(side, it.s, cs) then S.lib[cs] = { sp = it.c.sp, col = it.c.col }; placed = true end
            break
          end
        end
        if not placed then L.warn("fulllib", 600, "Сундук-библиотека полон! Предмет остаётся в роботе") end
      end
      rebuildLibCounts()
    elseif dest == "stock" then
      local left = list
      for _, ch in ipairs(STOCKS) do
        if #left == 0 then break end
        local side, rest = L.goChest(ch), {}
        for _, it in ipairs(left) do if not L.dropSlot(side, it.s) then rest[#rest + 1] = it end end
        left = rest
      end
      if #left > 0 then L.warn("fullstock", 600, "Склад полон! Поставь ещё сундук (cfg.stockChests) или убери лишнее") end
    else
      local name = (dest == "out") and "output" or (dest == "pig" and "pigment" or dest)
      if not cfg.chests[name] then name = "trash" end
      local side = L.goChest(name)
      local full, lost = false, {}
      for _, it in ipairs(list) do
        if not L.dropSlot(side, it.s) then full = true; lost[#lost + 1] = it end
      end
      if full and name ~= "trash" then
        -- не стоим с полным инвентарём: выбрасываем, но OUTPUT-образец помечаем «не выдан» -> будет выдан позже
        for _, it in ipairs(lost) do
          if dest == "out" and it.c.sp then outMark(it.c.sp, it.c.col, -1) end
        end
        local ts = L.goChest("trash")
        for _, it in ipairs(lost) do L.dropSlot(ts, it.s) end
      end
      if full then L.warn("full" .. name, 600, "Сундук %s полон! Освободи его (или поставь воронку в следующий сундук)", name) end
    end
  end
  for s = 1, L.invSize do if L.r.count(s) == 0 then S.carried[s] = nil end end
  save()
end

local function processInput()
  local side = L.goChest("input")
  local moved = false
  L.scanChest(side, D, function(slot, info, st)
    if info.kind == "botany" or info.kind == "vanilla" then
      local d = L.freeSlot()
      if d then
        L.r.select(d)
        if L.inv.suckFromSlot(side, slot) then
          S.carried[d] = { dest = "stock", sp = info.sp, col = info.col }; moved = true
        end
      end
    elseif st.name == "minecraft:dye" and st.damage == 15 then
      local need = 64 - L.r.count(L.BONE_SLOT)
      if need > 0 then L.r.select(L.BONE_SLOT); L.inv.suckFromSlot(side, slot, need) end
    elseif st.name == "minecraft:shears" then
      local dur = L.r.durability()
      if not dur then  -- в руке пусто -> взять ножницы и экипировать
        local d = L.freeSlot()
        if d then L.r.select(d); L.inv.suckFromSlot(side, slot, 1); L.inv.equip() end
      end
    end
  end)
  if moved then unload() end
end

---------------------------------------------------------------- выбор работы для клетки
local CHILD = { 1, 3, 5 }
local function tol(sp, cond) return L.tolerates(D, sp, cond, cfg.temp) end

local function fitMut(cell, a, b, c)
  local function ok(x, y)
    if not (tol(x, cell.soil[2]) and tol(y, cell.soil[4])) then return false end
    for _, i in ipairs(CHILD) do if not tol(c, cell.soil[i]) then return false end end
    return true
  end
  if ok(a, b) then return a, b end
  if ok(b, a) then return b, a end
end

-- питомник: родитель в точке 2 (потомки в 1, 3) или, если там не подходит, в точке 4 (потомки в 3, 5).
-- Возвращает номер точки родителя или nil.
local function fitNursery(cell, sp)
  if tol(sp, cell.soil[2]) and tol(sp, cell.soil[1]) and tol(sp, cell.soil[3]) then return 2 end
  if tol(sp, cell.soil[4]) and tol(sp, cell.soil[3]) and tol(sp, cell.soil[5]) then return 4 end
  return nil
end

local function running(kind, t)
  local n = 0
  for _, c in ipairs(S.cells) do if c.job and not c.job.done and c.job.k == kind and c.job.t == t then n = n + 1 end end
  return n
end

-- какие мутации этот участок вообще делает: все, или только cfg.onlyTargets и их предков
local ALLOWED = nil
if cfg.onlyTargets then
  ALLOWED = {}
  local parents = {}
  for _, m in ipairs(D.muts) do parents[m[1]] = { m[2], m[3] } end
  local function add(sp)
    if ALLOWED[sp] then return end
    ALLOWED[sp] = true
    if parents[sp] then add(parents[sp][1]); add(parents[sp][2]) end
  end
  for _, t in ipairs(cfg.onlyTargets) do add(t) end
end
local function allowedMut(M) return ALLOWED == nil or ALLOWED[M] == true end

-- виды, которые вообще можно вывести на этом участке (по температуре хотя бы одной клетки)
local function feasible(sp)
  if not allowedMut(sp) then return false end
  for _, cell in ipairs(cfg.cells) do
    for i = 1, #cell.soil do if L.tolerates(D, sp, cell.soil[i], cfg.temp) then return true end end
  end
  return false
end

local function inCells(sp)
  for _, c in ipairs(S.cells) do
    local j = c.job
    if j and not j.done and (j.t == sp or (j.p and (j.p[2] == sp or j.p[4] == sp))) then return true end
  end
  return false
end

local lastWarn = {}
local function warnLow()
  for sp in pairs(neededAsParent) do
    if S.foundSp[sp] and avail(sp) == 0 and running("nur", sp) == 0 and (lastWarn[sp] or -1e9) < L.now() - 3600 then
      if not inCells(sp) then
        lastWarn[sp] = L.now()
        local van = false
        for _, b in ipairs(D.base) do if b == sp then van = true end end
        L.log("!!! Закончился вид %s. %s", D.species[sp].ru, van and "Положи ванильные цветы этого вида в INPUT." or "Положи хотя бы 1 цветок этого вида в INPUT (или его выведут заново).")
      end
    end
  end
end

local function computeNeeded()
  neededAsParent, neededCol = {}, {}
  for _, m in ipairs(D.muts) do
    if not S.foundSp[m[1]] and allowedMut(m[1]) and feasible(m[1]) then neededAsParent[m[2]] = true; neededAsParent[m[3]] = true end
  end
  -- предки нужных родителей тоже держим живыми: если родитель вымрет, его придётся выводить заново из предков
  -- (без этого вымирает, например, Одуванчик -> нельзя вернуть Ноготки -> нельзя вернуть Циннию -> стоп)
  local PAR = {}
  for _, m in ipairs(D.muts) do PAR[m[1]] = m end
  local changed = true
  while changed do
    changed = false
    for sp in pairs(neededAsParent) do
      local m = PAR[sp]
      if m then
        for _, q in ipairs({ m[2], m[3] }) do
          if not neededAsParent[q] then neededAsParent[q] = true; changed = true end
        end
      end
    end
  end
  if cfg.colors then
    for _, st in ipairs(D.colorPlan) do
      if not S.foundCol[st[1]] then neededCol[st[2]] = true; neededCol[st[3]] = true end
    end
  end
end

-- кандидаты-родители известного цвета: из библиотеки и ванильных цветов на складе
-- источники цвета col: { {sp, n}, ... } (библиотека + ванильные стаки склада), минус уже занятые
local function colorSources(col, taken)
  local cnt = {}
  for _, e in pairs(S.lib) do if e.col == col then cnt[e.sp] = (cnt[e.sp] or 0) + 1 end end
  for sp, list in pairs(stock) do
    for _, it in ipairs(list) do if it.van and it.col == col then cnt[sp] = (cnt[sp] or 0) + it.n end end
  end
  local r = {}
  for sp, n in pairs(cnt) do
    n = n - (taken[sp .. ":" .. col] or 0)
    -- не забирать последнюю копию вида, который ещё нужен для мутаций
    if neededAsParent[sp] and avail(sp) - (taken[sp] or 0) <= cfg.reserve then n = 0 end
    if n > 0 then r[#r + 1] = sp end
  end
  table.sort(r)
  return r
end

local function nextColorJob(cell, busy, taken)
  -- 0) нужный цвет-родитель = цвет вида по умолчанию, но живого образца с известным цветом нет:
  --    сажаем сам вид (размножение с пигментом), потомок с цветом по умолчанию уйдёт в библиотеку
  for t in pairs(neededCol) do
    if not busy[t] and (libCnt[t] or 0) == 0 and #colorSources(t, taken) == 0 then
      for _, sp in ipairs(D.order) do
        if D.species[sp].col == t and avail(sp) - (taken[sp] or 0) > (neededAsParent[sp] and cfg.reserve or 0)
           and fitNursery(cell, sp) then
          taken[sp] = (taken[sp] or 0) + 1
          return { k = "col", t = t, p = { [fitNursery(cell, sp)] = sp }, re = true }
        end
      end
    end
  end
  for _, step in ipairs(D.colorPlan) do
    local t, ca, cb = step[1], step[2], step[3]
    -- цвет ещё не найден, или найден, но все образцы потеряны, а он нужен для следующих шагов
    local lostCol = S.foundCol[t] and neededCol[t] and libCnt[t] == nil and #colorSources(t, {}) == 0
    if (not S.foundCol[t] or lostCol) and S.foundCol[ca] and S.foundCol[cb] and not busy[t] then
      for _, sa in ipairs(colorSources(ca, taken)) do
        for _, sb in ipairs(colorSources(cb, taken)) do
          for _, ord in ipairs({ { sa, ca, sb, cb }, { sb, cb, sa, ca } }) do
            local x, xc, y, yc = ord[1], ord[2], ord[3], ord[4]
            if tol(x, cell.soil[2]) and tol(y, cell.soil[4]) then
              local good = true
              for _, i in ipairs(CHILD) do
                if not (tol(x, cell.soil[i]) or tol(y, cell.soil[i])) then good = false end
              end
              if good then
                for _, k in ipairs({ x .. ":" .. xc, y .. ":" .. yc, x, y }) do taken[k] = (taken[k] or 0) + 1 end
                return { k = "col", t = t, p = { [2] = x, [4] = y }, pc = { [2] = xc, [4] = yc }, re = lostCol or nil }
              end
            end
          end
        end
      end
    end
  end
end

local function assignJobs()
  computeNeeded()
  local busyCol, taken = {}, {}
  for _, c in ipairs(S.cells) do
    local j = c.job
    if j and j.k == "col" then
      busyCol[j.t] = true
      -- родители уже работающих цветовых клеток, которых ещё не посадили, заняты
      for _, sp in ipairs({ 2, 4 }) do
        if j.p[sp] and not c.pt[sp] then
          if j.pc and j.pc[sp] then
            local k = j.p[sp] .. ":" .. j.pc[sp]
            taken[k] = (taken[k] or 0) + 1
          end
          taken[j.p[sp]] = (taken[j.p[sp]] or 0) + 1
        end
      end
    end
  end
  for i, cell in ipairs(cfg.cells) do
    local C = S.cells[i]
    if not C.job then
      local job = nil
      -- 1) размножить вид, который ещё нужен как родитель
      for _, sp in ipairs(D.order) do
        if not job and S.foundSp[sp] and avail(sp) >= 1 and running("nur", sp) == 0 and fitNursery(cell, sp) then
          local low = (neededAsParent[sp] and avail(sp) < cfg.minStock) or wantMore(sp)
          if low then job = { k = "nur", t = sp, p = { [fitNursery(cell, sp)] = sp } } end
        end
      end
      -- 2) мутация (по порядку дерева)
      if not job then
        for _, m in ipairs(D.muts) do
          local M, a, b = m[1], m[2], m[3]
          local lost = S.foundSp[M] and (neededAsParent[M] or not S.out.sp[M]) and avail(M) == 0 and not inCells(M)
          if (not S.foundSp[M] or lost) and allowedMut(M) and S.foundSp[a] and S.foundSp[b] and avail(a) > cfg.reserve and avail(b) > cfg.reserve
             and running("mut", M) < cfg.parallelSame then
            local x, y = fitMut(cell, a, b, M)
            if x then
              job = { k = "mut", t = M, p = { [2] = x, [4] = y }, re = lost or nil }
              if lost then L.log("Вид %s потерян, вывожу заново", D.species[M].ru) end
              break
            end
          end
        end
      end
      -- 3) цвета
      if not job and cfg.colors then
        job = nextColorJob(cell, busyCol, taken)
        if job then busyCol[job.t] = true end
      end
      if job then
        job.started = L.now(); job.fails = 0
        C.job = job; C.pt = {}; C.seen = {}; C.a0 = {}
        local what = job.k == "col" and ("цвет " .. L.colorName(D, job.t)) or (job.k == "nur" and "размножение " or "мутация ") .. (job.k ~= "col" and D.species[job.t].ru or "")
        L.log("Клетка %d: %s, родители %s + %s", i, what, tostring(job.p[2]), tostring(job.p[4]))
      end
    end
  end
  save()
end

local function jobFinished(C)
  local j = C.job
  if not j or j.done then return end
  if j.k == "mut" and S.foundSp[j.t] and (not j.re or avail(j.t) > 0 or S.out.sp[j.t]) then j.done = true end
  if j.k == "col" and S.foundCol[j.t] and (not j.re or (libCnt[j.t] or 0) > 0) then j.done = true end
  if j.k == "nur" then
    if not ((neededAsParent[j.t] and avail(j.t) < cfg.minStock) or wantMore(j.t)) then j.done = true end
  end
  if (L.now() - j.started) > cfg.jobTimeoutHours * 3600 then
    L.log("Работа в клетке слишком долгая, снимаю: %s", tostring(j.t)); j.done = true
  end
  if j.fails and j.fails >= 5 then L.log("Нет родителей для %s, снимаю работу", tostring(j.t)); j.done = true end
end

---------------------------------------------------------------- подготовка родителей перед обходом
local function refreshTime(sp, a0) return cfg.refreshFactor * L.lifeSeconds(D, sp, a0) end

local function takeFromStock(sp, col)
  local list = stock[sp]
  if not list then return nil end
  for k, it in ipairs(list) do
    if (col == nil or it.col == col) and it.n > 0 then
      local d = L.takeOne(L.goChest(it.ch), it.slot)
      if d then
        it.n = it.n - 1; stockCnt[sp] = (stockCnt[sp] or 1) - 1
        if it.n <= 0 then table.remove(list, k) end
        return d, it.van, it.col
      end
    end
  end
end

local function takeFromLib(sp, col)
  for slot, e in pairs(S.lib) do
    if e.sp == sp and (col == nil or e.col == col) then
      local side = L.goChest("colorlib")
      local d = L.takeOne(side, slot)
      if d then
        S.lib[slot] = nil; rebuildLibCounts()
        return d, false, e.col
      end
    end
  end
end

local function prepareParents()
  for i, cell in ipairs(cfg.cells) do
    local C = S.cells[i]
    local j = C.job
    if j and not j.done then
      for _, spot in ipairs({ 2, 4 }) do
        local sp = j.p[spot]
        if sp then
          local due = (C.pt[spot] == nil) or (L.now() - C.pt[spot] > refreshTime(sp, C.a0[spot]))
          local have = false
          for s, c in pairs(S.carried) do if c.dest == "plant" and c.cell == i and c.spot == spot then have = true end end
          if due and not have then
            local col = j.pc and j.pc[spot] or nil
            local d, van, c2
            -- последние cfg.reserve копий вида трогает только «размножение» (иначе вид может исчезнуть)
            if j.k == "mut" and avail(sp) <= cfg.reserve then
              -- не берём
            elseif col then d, van, c2 = takeFromLib(sp, col); if not d then d, van, c2 = takeFromStock(sp, col) end
            else d, van, c2 = takeFromStock(sp); if not d then d, van, c2 = takeFromLib(sp) end end
            if d then
              S.carried[d] = { dest = "plant", cell = i, spot = spot, sp = sp, col = c2, van = van, from = van and "stock" or (col and "lib" or "stock") }
              j.fails = 0
            else
              j.fails = (j.fails or 0) + 1
            end
          end
        end
      end
    end
  end
  save()
end

---------------------------------------------------------------- обход клетки
local function carriedFor(i, spot)
  for s, c in pairs(S.carried) do
    if c.dest == "plant" and c.cell == i and c.spot == spot and L.r.count(s) > 0 then return s, c end
  end
end

local function plantParent(i, spot)
  local s, c = carriedFor(i, spot)
  local C = S.cells[i]
  if not s then C.pt[spot] = nil; return false end
  if L.plantFrom(s) then
    S.carried[s] = nil
    C.pt[spot] = L.now()
    C.a0[spot] = c.van and 2 or 0          -- ванильный цветок после посадки = взрослый (возраст 2)
    if not c.van and cfg.bonemealParents then
      if L.bonemeal(2) then C.a0[spot] = 2 end
    end
    return true
  end
  L.log("Не удалось посадить родителя в клетке %d/%d (почва? свет?)", i, spot)
  return false
end

-- полный сбор с анализом (для детей и устаревших родителей)
local function harvestHere(i, force)
  local new = {}
  local cut = false
  if cfg.useShears then
    new = L.shear()
    cut = #new > 0
    if cut then S.stats.cuts = S.stats.cuts + 1 end
  end
  if not cut and not force then return false end   -- ещё молодой (возраст<=1): ждём
  local broken = L.breakFront()
  for _, s in ipairs(broken) do new[#new + 1] = s end
  new = L.evacuateGrid(new)
  local j = S.cells[i].job
  if #new > 0 then processHarvest(new, i, j and j.k == "col") end
  return true
end

local function visitCell(i)
  local cell, C = cfg.cells[i], S.cells[i]
  local j = C.job
  if not j then return end
  for spot = 1, 5 do
    if L.freeSlots() < 4 then return "full" end
    L.moveTo(cell.x + spot)
    L.faceBed()
    local what = L.look()
    if what == "weed" then L.clearWeed(); what = L.look() end
    local parentSp = (not j.done) and j.p[spot] or nil
    if parentSp then
      if what == "air" then
        plantParent(i, spot)
      elseif what == "flower" then
        local due = C.pt[spot] == nil or (L.now() - C.pt[spot] > refreshTime(parentSp, C.a0[spot]))
        if due then
          harvestHere(i, true)
          plantParent(i, spot)
        end
      end
    else
      if what == "flower" then
        if j.done then
          harvestHere(i, true)
          C.seen[spot] = nil
        elseif not C.seen[spot] then
          C.seen[spot] = L.now()
          if cfg.bonemealChildren and L.bonemeal(2) then C.seen[spot] = L.now() - cfg.harvestWait end
        elseif L.now() - C.seen[spot] >= cfg.harvestWait then
          if harvestHere(i, false) then C.seen[spot] = nil
          else C.seen[spot] = L.now() - cfg.harvestWait / 2 end
        end
      else
        C.seen[spot] = nil
      end
    end
    os.sleep(0)
  end
  if j.done then
    L.log("Клетка %d освобождена (%s)", i, tostring(j.t))
    C.job = nil; C.pt = {}; C.seen = {}; C.a0 = {}
  end
  save()
end

---------------------------------------------------------------- главный цикл
local function allDone()
  for _, m in ipairs(D.muts) do
    if feasible(m[1]) and (S.out.n[m[1]] or 0) < outCap(m[1]) then return false end
  end
  return not cfg.colors or countKeys(S.foundCol) >= 80
end

L.log("Breeder запущен. Видов %d/47, цветов %d/80, энергия %.0f%%", countKeys(S.foundSp), countKeys(S.foundCol), L.energyFrac() * 100)
if L.r.durability() == nil and cfg.useShears then
  L.log("ВНИМАНИЕ: в слоте инструмента нет ножниц. Положи ножницы в сундук INPUT.")
end

while true do
  computeNeeded()
  L.chargeIfNeeded()
  unload()
  processInput()
  scanStock()
  evictStock()
  scanLib()
  for _, C in ipairs(S.cells) do jobFinished(C) end
  assignJobs()
  warnLow()
  prepareParents()
  if allDone() then
    L.log("ГОТОВО: все виды и цвета выведены. Образцы в сундуке OUTPUT.")
    for _, C in ipairs(S.cells) do if C.job then C.job.done = true end end
  end
  -- обход дорожки
  for i = 1, #cfg.cells do
    if S.cells[i].job then
      L.chargeIfNeeded()
      local r = visitCell(i)
      if r == "full" then break end
    end
  end
  L.moveTo(0)
  unload()
  local busy = false
  for _, C in ipairs(S.cells) do if C.job then busy = true end end
  if allDone() and not busy then L.log("Всё сделано, выхожу."); break end
  L.moveTo(cfg.charger.x)
  os.sleep(cfg.sweepPause)
end
