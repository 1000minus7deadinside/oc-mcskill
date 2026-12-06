-- multiplier.lua : робот-размножитель Botany (OpenComputers 1.7.10)
-- Берёт образцы из сундука INPUT (туда кладутся результаты селекционера), каждый образец = отдельная
-- "линия". Сажает линию в изолированную клетку, собирает копии от самоопыления и выдаёт их в OUTPUT,
-- пока не наберётся cfg.target штук каждой линии. Цвета читать не нужно: линии не смешиваются,
-- потому что клетки стоят дальше радиуса опыления (2 блока).
-- Запуск: multiplier | multiplier status | multiplier home | multiplier reset
package.path = "/home/botany/?.lua;" .. package.path
local L   = require("bot_lib")
local D   = require("botany_data")
local cfg = dofile("/home/botany/multiplier_cfg.lua")
L.init(cfg)
L.GRID = {}          -- крафт не нужен: все слоты под хранение

local args = { ... }
local STATE = "multiplier.state"
local function newState() return { vars = {}, nextId = 1, cells = {}, buf = {}, carried = {}, stats = { out = 0 } } end
local S = L.load(STATE) or newState()
for i = 1, #cfg.cells do S.cells[i] = S.cells[i] or { seen = {} } end
local function save() L.save(STATE, S) end
L.moveHook = function(from, to) S.carried[to] = S.carried[from]; S.carried[from] = nil end

if args[1] == "home" then L.setHome(); print("OK: позиция = база"); return end
if args[1] == "reset" then
  io.write("Стереть состояние размножителя? (yes/no) ")
  if io.read() == "yes" then S = newState(); save(); print("Сброшено") end
  return
end
if args[1] == "status" then
  for id, v in pairs(S.vars) do
    print(string.format("Линия %3d: %-18s выдано %3d/%d, клеток %d%s", id, D.species[v.sp] and D.species[v.sp].ru or v.sp,
      v.made, cfg.target, (function() local n = 0; for _, c in ipairs(S.cells) do if c.v == id then n = n + 1 end end; return n end)(),
      v.noCell and " [нет подходящей клетки]" or (v.done and " [готово]" or "")))
  end
  print("Всего выдано: " .. S.stats.out)
  return
end

local function cellOK(cell, sp)
  for i = 1, 3 do if not L.tolerates(D, sp, cell.soil[i], cfg.temp) then return false end end
  return true
end

local function cellsOf(id)
  local n = 0
  for _, c in ipairs(S.cells) do if c.v == id then n = n + 1 end end
  return n
end

local function waitingCells(id)   -- клетки линии, ещё не засаженные
  local n = 0
  for _, c in ipairs(S.cells) do if c.v == id and not c.planted then n = n + 1 end end
  return n
end

local function bufCount(id)
  local n = 0
  for _, b in pairs(S.buf) do if b == id then n = n + 1 end end
  for s, c in pairs(S.carried) do if c.v == id and (c.dest == "buf" or c.dest == "plant") then n = n + 1 end end
  return n
end

---------------------------------------------------------------- база
local function unload()
  local groups = {}
  for s = 1, L.invSize do
    if L.r.count(s) > 0 and s ~= L.BONE_SLOT then
      local c = S.carried[s]
      if not c then
        local info = L.identifySlot(s, D)
        if info and info.name == "minecraft:dye" and info.dmg == 15 then c = { dest = "bone" }
        else c = { dest = "trash" } end
      end
      if c.dest == "plant" then c.dest = "buf" end
      groups[c.dest] = groups[c.dest] or {}
      table.insert(groups[c.dest], { s = s, c = c })
    end
  end
  for dest, list in pairs(groups) do
    if dest == "bone" then
      for _, it in ipairs(list) do L.r.select(it.s); L.r.transferTo(L.BONE_SLOT) end
    elseif dest == "buf" then
      local side = L.goChest("stock")
      local size = L.inv.getInventorySize(side) or 0
      for _, it in ipairs(list) do
        for cs = 1, size do
          if not S.buf[cs] and not L.inv.getStackInSlot(side, cs) then
            if L.dropToSlot(side, it.s, cs) then S.buf[cs] = it.c.v end
            break
          end
        end
      end
    else
      local side = L.goChest(dest == "out" and "output" or "trash")
      local extra = {}
      for _, it in ipairs(list) do
        if not L.dropSlot(side, it.s) then
          if it.c.extra then extra[#extra + 1] = it   -- лишняя копия готовой линии: можно выбросить
          else L.warn("full" .. dest, 600, "Сундук %s полон! Поставь под него воронку в другой сундук", dest == "out" and "OUTPUT" or "TRASH") end
        end
      end
      if #extra > 0 then
        local ts = L.goChest("trash")
        for _, it in ipairs(extra) do L.dropSlot(ts, it.s) end
      end
    end
  end
  for s = 1, L.invSize do if L.r.count(s) == 0 then S.carried[s] = nil end end
  save()
end

local function processInput()
  local side = L.goChest("input")
  L.scanChest(side, D, function(slot, info, st)
    if info.kind == "botany" or info.kind == "vanilla" then
      local n = st.size or 1
      for k = 1, n do
        local d = L.freeSlot()
        if not d then break end
        L.r.select(d)
        if L.inv.suckFromSlot(side, slot, 1) then
          local id = S.nextId; S.nextId = id + 1
          S.vars[id] = { sp = info.sp, made = 0, label = st.label }
          S.carried[d] = { dest = "buf", v = id }
          L.log("Новая линия %d: %s", id, D.species[info.sp] and D.species[info.sp].ru or info.sp)
        end
      end
    elseif st.name == "minecraft:dye" and st.damage == 15 then
      local need = 64 - L.r.count(L.BONE_SLOT)
      if need > 0 then L.r.select(L.BONE_SLOT); L.inv.suckFromSlot(side, slot, need) end
    elseif st.name == "minecraft:shears" and not L.r.durability() then
      local d = L.freeSlot()
      if d then L.r.select(d); L.inv.suckFromSlot(side, slot, 1); L.inv.equip() end
    end
  end)
  unload()
end

-- взять из буфера по 1 копии для клеток, которые надо засадить
local function prepare()
  -- 1) назначить клетки
  for i, cell in ipairs(cfg.cells) do
    local C = S.cells[i]
    if not C.v then
      for id, v in pairs(S.vars) do
        if not v.done and cellsOf(id) < cfg.maxCellsPerLine and bufCount(id) - waitingCells(id) > 0 and cellOK(cell, v.sp) then
          C.v = id; C.planted = nil; C.seen = {}
          L.log("Клетка %d <- линия %d (%s)", i, id, D.species[v.sp].ru)
          break
        end
      end
    end
  end
  -- 1б) линия, которой не подходит ни одна клетка (например, тёплолюбивый вид на равнине) -> сразу в OUTPUT
  for id, v in pairs(S.vars) do
    if not v.done then
      local any = false
      for _, cell in ipairs(cfg.cells) do if cellOK(cell, v.sp) then any = true; break end end
      if not any then
        v.done = true; v.noCell = true
        L.log("Линия %d (%s): ни одна клетка не подходит (pH/влажность/температура). Образец -> OUTPUT", id, D.species[v.sp] and D.species[v.sp].ru or v.sp)
      end
    end
  end
  -- 2) остатки готовых линий из буфера -> в OUTPUT
  local side = nil
  for cs, id in pairs(S.buf) do
    if S.vars[id] and S.vars[id].done and L.freeSlot() then
      side = side or L.goChest("stock")
      local d = L.takeOne(side, cs)
      if d then S.buf[cs] = nil; S.carried[d] = { dest = "out", v = id } end
    end
  end
  -- 3) забрать родителей для пустых клеток
  for i, C in ipairs(S.cells) do
    if C.v and not C.planted then
      local have = false
      for s, c in pairs(S.carried) do if c.dest == "plant" and c.cell == i then have = true end end
      if not have then
        for cs, id in pairs(S.buf) do
          if id == C.v then
            side = side or L.goChest("stock")
            local d = L.takeOne(side, cs)
            if d then S.buf[cs] = nil; S.carried[d] = { dest = "plant", v = id, cell = i } end
            break
          end
        end
      end
    end
  end
  save()
end

---------------------------------------------------------------- обход
local function carriedFor(i)
  for s, c in pairs(S.carried) do if c.dest == "plant" and c.cell == i and L.r.count(s) > 0 then return s end end
end

local function routeCopy(id, slots)
  local v = S.vars[id]
  for _, s in ipairs(slots) do
    local info = L.identifySlot(s, D)
    if info and (info.kind == "botany" or info.kind == "vanilla") then
      if info.sp ~= v.sp then
        S.carried[s] = { dest = "trash" }            -- чужой вид (переопыление) -> брак
        L.log("Линия %d: чужой вид %s, в брак", id, info.sp)
      elseif v.done then
        S.carried[s] = { dest = "out", v = id, extra = true }  -- линия уже готова: лишние копии тоже отдаём (если есть место)
        v.extra = (v.extra or 0) + 1
      elseif bufCount(id) < 1 or (cellsOf(id) + bufCount(id) < cfg.maxCellsPerLine and v.made >= cfg.expandAfter) then
        S.carried[s] = { dest = "buf", v = id }       -- запас для пересадки/расширения линии
      else
        S.carried[s] = { dest = "out", v = id }
        v.made = v.made + 1; S.stats.out = S.stats.out + 1
        if v.made >= cfg.target then v.done = true; L.log("Линия %d готова (%d шт.)", id, v.made) end
      end
    else
      S.carried[s] = { dest = "trash" }
    end
  end
end

local function visitCell(i)
  local cell, C = cfg.cells[i], S.cells[i]
  local id = C.v
  if not id then return end
  local v = S.vars[id]
  for spot = 1, 3 do
    if L.freeSlots() < 3 then return "full" end
    L.moveTo(cell.x + spot)
    L.faceBed()
    local what = L.look()
    if what == "weed" then L.clearWeed(); what = L.look() end
    if spot == 2 and not v.done then
      if what == "air" then
        local s = carriedFor(i)
        if s and L.plantFrom(s) then
          S.carried[s] = nil; C.planted = L.now()
          if cfg.bonemealParents then L.bonemeal(2) end
        else
          C.planted = nil
        end
      elseif what == "flower" then
        C.planted = C.planted or L.now()
        -- черенок ножницами = точная копия генома родителя (не ломает цветок)
        if cfg.shearParent and L.now() - (C.cut or 0) >= cfg.shearEvery then
          local new = L.shear()
          if #new > 0 then C.cut = L.now(); routeCopy(id, L.evacuateGrid(new)) end
        end
      end
    else
      if what == "flower" then
        if v.done then
          local new = L.evacuateGrid(L.breakFront()); routeCopy(id, new)
        elseif not C.seen[spot] then
          C.seen[spot] = L.now()
        elseif L.now() - C.seen[spot] >= cfg.harvestWait then
          -- ножницы перед сломом: черенок + сам цветок = 2 копии с одного потомка
          local new = cfg.useShears and L.shear() or {}
          for _, x in ipairs(L.breakFront()) do new[#new + 1] = x end
          routeCopy(id, L.evacuateGrid(new))
          C.seen[spot] = nil
        end
      else
        C.seen[spot] = nil
      end
    end
    os.sleep(0)
  end
  if v.done then
    -- линия готова: забрать и родителя
    L.moveTo(cell.x + 2); L.faceBed()
    if L.look() == "flower" then routeCopy(id, L.evacuateGrid(L.breakFront())) end
    C.v = nil; C.planted = nil; C.seen = {}
  end
  save()
end

L.log("Multiplier запущен, линий: %d", S.nextId - 1)
while true do
  L.chargeIfNeeded()
  unload()
  processInput()
  prepare()
  for i = 1, #cfg.cells do
    if S.cells[i].v then
      L.chargeIfNeeded()
      if visitCell(i) == "full" then break end
    end
  end
  L.moveTo(0)
  unload()
  L.moveTo(cfg.charger.x)
  os.sleep(cfg.sweepPause)
end
