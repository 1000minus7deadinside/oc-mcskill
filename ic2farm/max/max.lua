-- max.lua : робот OpenComputers «MAX» для IC2 Experimental (MC 1.7.10, McSkill HiTech).
-- Поле 3×3: 5 родителей (4 угла + центр) и 4 клетки скрещивания (середины сторон).
-- Берёт ЛЮБЫЕ семена выбранной культуры (любые гены, 1–5 шт.) и выводит их до Gr 31 / Ga 31 / Re 0–1.
-- Фаза 1: урожайность (Ga) до 31 и рост (Gr) до 23, устойчивость (Re) вниз — безопасно.
-- Фаза 2: рост 24 → 31. Тут растения ведут себя как сорняк, поэтому робот летает без остановки
--         и снимает сорняк с палок за секунды.
-- ic2farm: режим «3x3 улучшение до 31/31/1». Запускает пульт робота (farm_robot.lua), поле готовит игрок,
-- робот его только проверяет (farm_check.lua). Сундуки — общая схема ic2farm:
--   Р (0,0) зарядка, 1 (0,1) «Всё для робота», 2 (0,2) «Готовые семена», 3 (0,3) «Мусор», 4 (0,4) «Запас».
-- 1.2.0: ПРОПОЛКА ПРЕЖДЕ ВСЕГО — быстрый облёт 9 клеток (сорняк/трава → сразу палка) перед любой медленной работой
-- и между медленными шагами; кэш инвентаря (меньше медленных вызовов); потомок Gr 24+ срывается, как только
-- даёт мешок (размер 3), а не ждёт зрелости; МОТЫГА: если сорняк превратил пашню в дёрн — вспахать и сразу палку.
local args = { ... }
local computer = require("computer")
local event = require("event")
local sides = require("sides")

local function loadLib()
  local fn, err = loadfile((FARM_HOME or "/home/farm") .. "/max/max_lib.lua")
  if not fn then fn, err = loadfile("max_lib.lua") end
  if not fn then error("нет max_lib.lua: " .. tostring(err), 0) end
  return fn()
end
local L = loadLib()
local D = L.D
local VERSION = L.VERSION
-- ЦЕЛЬ ЖЁСТКАЯ (не настраивается): только 31 / 31 / 0–1
local GOAL_GR, GOAL_GA, GOAL_RE = 31, 31, 1

local DEF = {
  pos = { home = { 0, 0 }, supply = { 0, 1 }, input = { 0, 1 }, output = { 0, 2 }, trash = { 0, 3 }, store = { 0, 4 } },
  startSeeds = 5, goalCopies = 2, copyWait = 30, spares = 3, safeGrowth = 23, matureTimeout = 120,
  useWeedEx = true, fertilize = true, fertLow = 30, exLow = 40, sticksKeep = 192, produce = "trash",
  lapPause1 = 1, lapPause2 = 0, chargeAt = 0.30, chargeTo = 0.95, homeEvery = 10,
  pickSize24 = 3,    -- потомок с ростом 24+ (ведёт себя как сорняк) срывается на этом размере, не дожидаясь зрелости
  sweepEvery = 20,   -- при угрозе сорняка: облёт поля не реже, чем раз в столько секунд (и во время зарядки)
}
local cfg, st

local function loadCfg()
  local c = {}
  if type(FARM_CFG) == "table" then for k, v in pairs(FARM_CFG) do c[k] = v end end
  if type(c.pos) ~= "table" then c.pos = {} end
  for k, v in pairs(DEF) do if c[k] == nil then c[k] = v end end
  for k, v in pairs(DEF.pos) do if not c.pos[k] then c.pos[k] = v end end
  c.goalCopies = math.max(1, math.floor(tonumber(c.goalCopies) or 2))
  c.startSeeds = math.max(1, math.min(5, math.floor(tonumber(c.startSeeds) or 5)))
  c.safeGrowth = math.max(1, math.min(23, math.floor(tonumber(c.safeGrowth) or 23)))
  return c
end

local function save() L.saveState(st) end
local sweepHook   -- прополка между медленными шагами (задаётся ниже, в разделе «прополка»)

---------------------------------------------------------------- поле 3×3
-- x = вперёд от дома (1..3), z = вправо (0..2). Родители: углы + центр. Скрещивание: середины сторон.
local CELLS, BY = {}, {}
for x = 1, 3 do
  for z = 0, 2 do
    local c = { x = x, z = z, key = x .. "," .. z, t = ((x + z) % 2 == 1) and "P" or "X" }
    c.center = (x == 2 and z == 1)
    CELLS[#CELLS + 1] = c
    BY[c.key] = c
  end
end
local PORDER = { BY["2,1"], BY["1,0"], BY["1,2"], BY["3,0"], BY["3,2"] } -- центр первым
local ROUTE = { "1,0", "1,1", "1,2", "2,2", "2,1", "2,0", "3,0", "3,1", "3,2" }
local function neighbors(c)
  local t = {}
  for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
    local n = BY[(c.x + d[1]) .. "," .. (c.z + d[2])]
    if n then t[#t + 1] = n end
  end
  return t
end

---------------------------------------------------------------- журнал / предупреждения на экран
local events = {}
local rawLog = L.log
L.log = function(msg)
  events[#events + 1] = tostring(msg)
  while #events > 3 do table.remove(events, 1) end
  return rawLog(msg)
end
local warns = {}       -- key -> текст (горит на экране, пока проблема есть)
local function warn(key, msg)
  if L.alert then pcall(L.alert, key, msg, 600) end
  if warns[key] ~= msg then L.log("!! " .. msg) end
  warns[key] = msg
end
local function unwarn(key) warns[key] = nil end
-- проблема поля: на экран/СОСТОЯНИЕ (warn) + в ЖУРНАЛ ОШИБОК пульта (не чаще раза в 30 мин на ключ)
local probAt = {}
local function problem(key, msg, fix)
  warn(key, msg)
  local t = computer.uptime()
  if FARM_PROBLEM and (not probAt[key] or t - probAt[key] > 1800) then
    probAt[key] = t
    pcall(FARM_PROBLEM, msg, fix)
  end
end

---------------------------------------------------------------- гены
local function sname(id) return (D.ru(id or "?"):gsub(" %(.*%)$", "")) end
local function gtxt(r)
  if not r or r.gr == nil then return "?" end
  return string.format("%d / %d / %d", r.gr, r.ga, r.re)
end
local function goalOk(r)
  return r ~= nil and r.id == st.target and r.gr == GOAL_GR and r.ga == GOAL_GA and r.re ~= nil and r.re <= GOAL_RE
end
-- «расстояние до цели»: меньше = лучше. Фаза 1 считает рост только до safeGrowth.
local function dist(r, ph)
  if not r then return 999 end
  if r.id and r.id ~= st.target then return 900 end
  if r.gr == nil then return 500 end
  ph = ph or st.phase
  local rp = math.max(0, r.re - GOAL_RE)
  if ph == 1 then
    local sg = cfg.safeGrowth
    return (GOAL_GA - r.ga) + (sg - math.min(r.gr, sg)) + rp + 2 * math.max(0, r.gr - sg)
  end
  return 3 * (GOAL_GA - r.ga) + (GOAL_GR - r.gr) + 3 * rp
end
local function noteBest(r)
  if not r or r.id ~= st.target or r.gr == nil then return end
  if not st.best or dist(r, 2) < dist(st.best, 2) then
    st.best = { id = r.id, gr = r.gr, ga = r.ga, re = r.re }
  end
end

---------------------------------------------------------------- мешки в роботе
-- st.bags[slot] = { id, gr, ga, re, goal } ; мешок без записи = «гены неизвестны» (стартовый)
local function isSeedItem(stk)
  return stk and L.kindOf(stk) ~= "bag" and D.fromSeed(stk.name, stk.label) == st.target
end
local function validateBags()
  for slot, b in pairs(st.bags) do
    local stk = L.stack(slot)
    if not stk or L.kindOf(stk) ~= "bag" then st.bags[slot] = nil end
  end
end
local function goalCount()
  local n = 0
  for _, b in pairs(st.bags) do if b.goal then n = n + 1 end end
  return n
end
-- слоты, которые можно сажать родителем: мешки (кроме 31/31/1) и стартовые предметы культуры
local function plantables()
  local t = {}
  for s = 1, L.size() do
    local stk = L.stack(s)
    if stk then
      if L.kindOf(stk) == "bag" then
        local b = st.bags[s]
        if not (b and b.goal) then t[#t + 1] = { slot = s, b = b, d = b and dist(b) or 500 } end
      elseif isSeedItem(stk) then
        t[#t + 1] = { slot = s, d = 500 }
      end
    end
  end
  table.sort(t, function(a, b) return a.d < b.d end)
  return t
end
-- какие мешки оставить себе: все 31/31/1 + лучшие запасные
local function keepSet()
  local keep = {}
  for s, b in pairs(st.bags) do if b.goal then keep[s] = true end end
  local n = 0
  local empty = 0
  for _, c in ipairs(PORDER) do local r = st.cells[c.key]; if not r or not r.id then empty = empty + 1 end end
  local lim = math.max(cfg.spares, empty)
  for _, p in ipairs(plantables()) do
    if L.kindOf(L.stack(p.slot)) == "bag" and n < lim then keep[p.slot] = true; n = n + 1 end
  end
  return keep
end
local function registerDrops(diff, info)
  local slots = {}
  for _, d in ipairs(diff) do
    local stk = L.stack(d.slot)
    if stk and L.kindOf(stk) == "bag" then
      if info and info.gr then
        st.bags[d.slot] = { id = info.id, gr = info.gr, ga = info.ga, re = info.re, goal = goalOk(info) or nil }
      end
      slots[#slots + 1] = d.slot
    end
  end
  return slots
end

---------------------------------------------------------------- клетки
local function rec(c) return st.cells[c.key] end
local function exSafe(s)
  -- Weed-EX портит гены (−Gr/−Ga/−Re) у растения, которое уже «как сорняк» (Gr 24+ и размер 2+).
  if s.kind == "stick" then return true end
  if s.id == "weed" then return false end
  return (s.gr or 0) < 24 or (s.size or 1) < 2
end
local function mature(s) return s.size ~= nil and s.maxSize ~= nil and s.size >= s.maxSize end
-- уход: только НЕ зрелым (иначе ПКМ предметом соберёт урожай и растение «сбросится»)
local function care(s, fresh)
  if s.kind == "crop" and mature(s) then return end
  -- Weed-EX нужен только в фазе 2 и только растениям: на пустые палки рядом с «сорняковым»
  -- растением IC2 его не учитывает, а в фазе 1 растений-сорняков нет.
  if cfg.useWeedEx and st.phase == 2 and s.kind == "crop" and exSafe(s) then
    local low = (s.weedex ~= nil and s.weedex < cfg.exLow) or (s.weedex == nil and fresh)
    if low then
      if L.find("weedex") then L.applyItem("weedex"); st.stat.ex = (st.stat.ex or 0) + 1
      else warn("weedex", "Роботу не хватает: Weed-EX (2–3 шт.). Положите в сундук 1 «Всё для робота»") end
    end
  end
  if cfg.fertilize and s.kind == "crop" and s.fert ~= nil and s.fert < cfg.fertLow then
    if L.find("fert") then L.applyItem("fert") end
  end
end
local function noStick()
  warn("sticks", "НЕТ ПАЛОК! Роботу не хватает: палки для культур (2 стака). Положите в сундук 1 «Всё для робота»")
end
-- палка на ПУСТУЮ клетку (под роботом воздух). Не ставится — значит пашня пропала (сорняк/трава сделали
-- её дёрном): вспахать мотыгой и сразу палку. Нет мотыги / не вспахалось — сообщить (журнал + СОСТОЯНИЕ).
local function stickOnAir(c)
  if not L.find("stick") then noStick(); return false end
  local ok = L.placeStick("air")
  if ok then return true end
  local s = L.scan()
  if s.kind == "stick" or s.kind == "crop" or s.kind == "weed" then return true end   -- палка всё-таки встала (лаг)
  if s.kind ~= "air" then return false end
  local t, why = L.till()
  if t == nil then
    st.needHoe = true
    problem("hoe" .. c.key, "Клетка " .. c.key .. ": пашня испорчена (дёрн/земля), а мотыги нет — положите мотыгу в сундук 1 «Всё для робота»",
      "Положите мотыгу в сундук 1 «Всё для робота»: робот возьмёт её сам и вспашет клетку.")
    return false
  end
  ok = t and L.placeStick("air")
  if ok then
    st.needHoe = nil
    unwarn("hoe" .. c.key); unwarn("till" .. c.key)
    st.stat.tilled = (st.stat.tilled or 0) + 1
    L.log("Клетка " .. c.key .. ": пашня стала дёрном — вспахал мотыгой и поставил палку")
    return true
  end
  problem("till" .. c.key, "Клетка " .. c.key .. ": не вспахивается мотыгой (под ней не земля/дёрн?) — вспашите вручную",
    "Посмотрите клетку " .. c.key .. ": под палкой должна быть пашня. Вспашите мотыгой или замените блок землёй.")
  return false
end
-- палка (+ крест на клетке скрещивания) на клетку c. known — что под роботом (air/stick), если уже известно
local function newDouble(c, known)
  if not L.find("stick") then noStick(); return false end
  local kind = known or L.scan().kind
  local ok
  if kind == "air" then
    ok = stickOnAir(c)
    if ok then L.placeStick("stick"); L.placeStick("stick") end
  else
    ok = L.placeDouble(kind)
  end
  local r = rec(c) or {}
  st.cells[c.key] = r
  r.child = nil
  if ok then r.dbl = true; r.clk = 0 end
  return ok
end
local function newSingle(c, known)
  if not L.find("stick") then noStick(); return false end
  local kind = known or L.scan().kind
  if kind == "air" then return stickOnAir(c) end
  if kind == "stick" then return true end
  return false
end

-- на уровне палок не палка и не растение: трава/цветок — срезать и сразу палку; твёрдый блок — сказать игроку
local function otherCell(c, s)
  if L.isSoft(s.block) then
    local r = rec(c)
    if c.t == "P" and r and r.id then L.log("!! Трава вытеснила родителя " .. c.key .. " (" .. gtxt(r) .. ")") end
    L.swing()
    st.stat.grass = (st.stat.grass or 0) + 1
    st.weedAt = L.now()
    L.log("Клетка " .. c.key .. ": трава (" .. tostring(s.block) .. ") — срезал, ставлю палку")
    unwarn("cell" .. c.key)
    if c.t == "X" then newDouble(c, "air") else st.cells[c.key] = nil; newSingle(c, "air") end
    return
  end
  warn("cell" .. c.key, "Клетка " .. c.key .. ": там блок " .. tostring(s.block) .. " (нужна грядка)")
end

local stopFatal = false
local function needStats(s)
  if L.statsReadable(s) then return true end
  stopFatal = true
  warn("nostats", "ГЕОАНАЛИЗАТОР НЕ ВИДИТ ГЕНЫ (Gr/Ga/Re). Без них MAX работать не может.")
  return false
end

-- посадить мешок/семя из slot в клетку-родителя c. replace = можно снести то, что там растёт.
local function plantInto(c, slot, replace)
  L.go(c.x, c.z)
  local s = L.scan()
  if s.kind == "crop" or s.kind == "weed" then
    if s.kind == "crop" and not replace then
      st.cells[c.key] = { id = s.id, gr = s.gr, ga = s.ga, re = s.re, size = s.size, foreign = (s.id ~= st.target) or nil }
      save()
      return false
    end
    local old = rec(c)
    local diff = L.swing()
    local info = (s.kind == "crop" and s.gr) and { id = s.id, gr = s.gr, ga = s.ga, re = s.re } or nil
    if info and info.id == st.target then registerDrops(diff, info) end
    if old and old.id then L.log("Убрал родителя " .. c.key .. " (" .. gtxt(old) .. ")") end
    st.cells[c.key] = nil
    s = { kind = "air" }
  end
  if s.kind == "other" and L.isSoft(s.block) then L.swing(); s = { kind = "air" } end
  if s.kind == "air" then
    if not newSingle(c, "air") then return false end
    s = { kind = "stick" }
  end
  if s.kind ~= "stick" then
    warn("cell" .. c.key, "Клетка " .. c.key .. ": не сажается (" .. tostring(s.block or s.kind) .. ")")
    return false
  end
  local cnt0 = L.R.count(slot)
  L.plant(slot)
  local stk = L.stack(slot)
  if not stk or L.kindOf(stk) ~= "bag" then st.bags[slot] = nil end
  local s2 = L.scan()
  if s2.kind ~= "crop" then
    if s2.kind == "stick" and L.R.count(slot) < cnt0 then
      -- семя ушло, а геоанализатор видит пустую палку: он не показывает растения (нет crop:name)
      needStats(s2)
      return false
    end
    L.log("Посадка в " .. c.key .. " не удалась (предмет не сажается?)")
    return false
  end
  if not needStats(s2) then return false end
  unwarn("cell" .. c.key)
  st.cells[c.key] = { id = s2.id, gr = s2.gr, ga = s2.ga, re = s2.re, size = s2.size, foreign = (s2.id ~= st.target) or nil }
  if s2.id ~= st.target then
    warn("species", "ВИД НЕ ТОТ: посадил «" .. sname(s2.id) .. "», а цель «" .. sname(st.target) .. "». Проверь: max target")
  else
    noteBest(s2)
  end
  L.log("Родитель " .. c.key .. (c.center and " (центр)" or "") .. ": " .. gtxt(s2))
  care(s2, true)
  save()
  return true
end

-- худшая клетка-родитель: сначала пустая (центр первым), потом с наибольшим расстоянием (при равенстве — угол)
local function worstParent()
  for _, c in ipairs(PORDER) do
    local r = rec(c)
    if not r or not r.id then return c, -1 end
  end
  local wc, wd
  for _, c in ipairs(PORDER) do
    local d = rec(c).foreign and 900 or dist(rec(c))
    if not wd or d >= wd then wc, wd = c, d end
  end
  return wc, wd
end
local function emptyParents()
  local n = 0
  for _, c in ipairs(PORDER) do local r = rec(c); if not r or not r.id then n = n + 1 end end
  return n
end
local function parentsOf(id)
  local n = 0
  for _, c in ipairs(PORDER) do local r = rec(c); if r and r.id == id and not r.foreign then n = n + 1 end end
  return n
end

-- посадить лучшие мешки в пустые клетки / вместо худших родителей
local function fillParents()
  for _ = 1, 6 do
    local p = plantables()[1]
    if not p then return end
    local c, wd = worstParent()
    if not c then return end
    if not (wd == -1 or p.d < wd) then return end
    if not plantInto(c, p.slot, wd ~= -1) then
      if wd == -1 and rec(c) and rec(c).id then -- в «пустой» клетке оказалось растение: записал, пробуем дальше
      else return end
    end
  end
end

---------------------------------------------------------------- обработка клеток
-- одно растение не скрещивается (нужно 2+ родителя рядом). Если на поле всего 1 родитель культуры
-- и мешков нет — робот ждёт, пока он дозреет, и срывает его: выпадает 1 мешок (часто 2), робот сажает их снова.
local function needMultiply()
  if parentsOf(st.target) ~= 1 or #plantables() > 0 then return false end
  for _, c in ipairs(CELLS) do local r = rec(c); if c.t == "X" and r and r.child then return false end end
  return true
end
local function multiply(c, s)
  local info = { id = s.id, gr = s.gr, ga = s.ga, re = s.re }
  local diff = L.swing()
  local slots = registerDrops(diff, info)
  st.cells[c.key] = nil
  newSingle(c, "air")
  st.stat.mult = (st.stat.mult or 0) + 1
  L.log("Один родитель: сорвал зрелый " .. gtxt(info) .. " -> мешков " .. #slots .. " (размножаю)")
  if #slots == 0 then
    warn("lost", "Семечко не дало мешка и пропало. Положите ещё семян в сундук 1 «Всё для робота»")
  end
  save()
  fillParents()
end

local function parentCell(c, s)
  local r = rec(c)
  if s.kind == "air" then
    if r and r.id then L.log("!! Родитель " .. c.key .. " пропал (" .. gtxt(r) .. ")") end
    st.cells[c.key] = nil
    -- пустая грядка зарастает травой / сорняк делает её дёрном — сразу палка (1.2.0: в любой фазе)
    newSingle(c, "air")
    return
  end
  if s.kind == "weed" then
    if r and r.id then L.log("!! Сорняк съел родителя " .. c.key .. " (" .. gtxt(r) .. ")") end
    L.swing(); st.cells[c.key] = nil
    st.stat.weeds = (st.stat.weeds or 0) + 1
    st.weedAt = L.now()
    newSingle(c, "air")
    return
  end
  if s.kind == "stick" then
    if r and r.id then L.log("!! Родитель " .. c.key .. " погиб (" .. gtxt(r) .. ")"); st.cells[c.key] = nil end
    care(s)
    return
  end
  if s.kind == "crop" then
    if not needStats(s) then return end
    local foreign = (s.id ~= st.target) or nil
    st.cells[c.key] = { id = s.id, gr = s.gr, ga = s.ga, re = s.re, size = s.size, foreign = foreign }
    if foreign then
      warn("species", "ВИД НЕ ТОТ в клетке " .. c.key .. ": «" .. sname(s.id) .. "», цель «" .. sname(st.target) .. "». max target — сменить")
    else
      noteBest(s)
      if mature(s) and needMultiply() then multiply(c, s); return end
    end
    care(s)
    return
  end
  if s.kind == "other" then otherCell(c, s) end
end

-- нужен ли потомок: "goal" (31/31/0–1), "parent" (лучше худшего родителя) или nil (срезать)
local function childPurpose(s)
  if s.id ~= st.target then return nil end
  if goalOk(s) then return "goal" end
  if st.phase == 1 and s.gr > cfg.safeGrowth then return nil end
  local _, wd = worstParent()
  if wd == -1 or dist(s) < wd then return "parent" end
  return nil
end

local function cutHere(c, why)
  L.swing()
  newDouble(c, "air")
  st.stat.cut = (st.stat.cut or 0) + 1
  if why then L.log(why) end
end

local function pickChild(c, s, r)
  local info = { id = s.id, gr = s.gr, ga = s.ga, re = s.re }
  local p = childPurpose(s)
  local diff = L.swing()
  local slots = registerDrops(diff, info)
  newDouble(c, "air")
  save()
  if p == nil then
    L.log("Потомок " .. gtxt(info) .. " уже не нужен — срезал")
    return
  end
  if #slots == 0 then L.log("Потомок " .. gtxt(info) .. " не дал мешка (не повезло)"); return end
  st.stat.kept = (st.stat.kept or 0) + 1
  if p == "goal" then
    if goalCount() > 0 and not st.firstGoal then st.firstGoal = true; st.goalWait = 0 end
    L.log("*** 31/31 ПОЛУЧЕНО: " .. gtxt(info) .. ", мешков " .. #slots .. ". Всего: " .. goalCount())
  else
    L.log("Потомок " .. gtxt(info) .. " -> " .. #slots .. " мешк., в родители")
  end
  fillParents()
end

local function crossCell(c, s)
  local r = rec(c) or {}
  st.cells[c.key] = r
  if s.kind == "air" then r.child = nil; newDouble(c, "air"); return end
  if s.kind == "stick" then
    if r.child then L.log("!! Потомок в " .. c.key .. " пропал"); r.child = nil end
    -- ещё раз тыкаем палкой: геоанализатор не отличает одиночную палку от двойной. Одиночная станет двойной;
    -- двойная не меняется, палка не тратится. 1.2.0: не каждый заход, а если крест не наш или раз в 4 обхода.
    r.clk = (r.clk or 0) + 1
    if not r.dbl or r.clk >= 4 then
      if L.find("stick") then
        L.placeStick("stick")
        r.dbl = true; r.clk = 0
      elseif not r.dbl then
        noStick()
      end
    end
    return
  end
  if s.kind == "weed" then
    r.child = nil
    -- 1.2.0: сорняк убирается всегда (взрослый сорняк превращает пашню в дёрн)
    L.swing(); newDouble(c, "air")
    st.stat.weeds = (st.stat.weeds or 0) + 1
    st.weedAt = L.now()
    return
  end
  if s.kind == "crop" then
    if not needStats(s) then return end
    if s.id ~= st.target then r.child = nil; cutHere(c); return end
    if not r.child then
      st.stat.children = (st.stat.children or 0) + 1
      noteBest(s)
      local p = childPurpose(s)
      if not p then cutHere(c); return end
      r.child = { at = L.now(), gr = s.gr, ga = s.ga, re = s.re, purpose = p }
      L.log("Потомок " .. c.key .. ": " .. gtxt(s) .. (p == "goal" and " — ЦЕЛЬ! жду дозревания" or " — лучше, жду дозревания"))
      care(s, true)
      save()
    elseif r.child.purpose ~= "goal" and not childPurpose(s) then
      r.child = nil
      cutHere(c, "Потомок " .. c.key .. " " .. gtxt(s) .. " больше не нужен — срезал")
      return
    end
    r.child.gr, r.child.ga, r.child.re = s.gr, s.ga, s.re
    -- рост 24+ на размере 2+ — уже «сорняк»: заражает соседей. Срываем, как только даёт мешок (размер 3), не ждём зрелости
    local weedy = (s.gr or 0) >= 24 and (s.size or 1) >= math.min(cfg.pickSize24, s.maxSize or 99)
    if mature(s) or weedy or L.now() - r.child.at > cfg.matureTimeout * 60 then
      r.child = nil
      pickChild(c, s, r)
    else
      care(s)
    end
    return
  end
  if s.kind == "other" then otherCell(c, s) end
end

---------------------------------------------------------------- склад
local function P(name) return cfg.pos[name] end
local function goPos(name) L.goP(P(name)) end
local function chestHere(name)
  local n = L.chestSize()
  local RU = { supply = "1 «Всё для робота»", input = "1 «Всё для робота»", output = "2 «Готовые семена»", trash = "3 «Мусор»" }
  if not n then warn("chest" .. name, "Нет сундука " .. (RU[name] or name) .. " в " .. P(name)[1] .. "," .. P(name)[2]); return false end
  unwarn("chest" .. name)
  return true
end
local KEEPKIND = { stick = true, weedex = true, fert = true, hydr = true, trowel = true, hoe = true }
-- КОПИЯ ЛУЧШЕГО СЕМЕНИ: лишний мешок (робот его выбросил бы) с генами лучше, чем уже лежит в сундуке 4 «Запас»,
-- кладётся туда — страховка, если поле погибнет. Нужные роботу мешки не отдаются. Нет сундука 4 — пропуск.
local function backupBest(keep)
  if not (cfg.pos.store and st.target) then return end
  local bestSlot, bestD
  for slot, b in pairs(st.bags) do
    if not keep[slot] and not b.goal and b.id == st.target and b.gr then
      local d = dist(b, 2)
      if not bestD or d < bestD then bestSlot, bestD = slot, d end
    end
  end
  if not bestSlot then return end
  if st.backup and dist(st.backup, 2) <= bestD then return end
  local b = st.bags[bestSlot]
  goPos("store")
  if not L.chestSize() then
    if not st.noStore then st.noStore = true; L.log("Нет сундука 4 «Запас» — копию лучшего семени не сохраняю (сундук не обязателен).") end
    return
  end
  st.noStore = nil
  local n = L.dumpTo(function(stk, slot) return slot == bestSlot end, function(slot) st.bags[slot] = nil end)
  if n and n > 0 then
    st.backup = { id = b.id, gr = b.gr, ga = b.ga, re = b.re }
    L.log(string.format("Копия лучшего семени %d/%d/%d -> сундук 4 «Запас» (страховка).", b.gr, b.ga, b.re))
    save()
  end
end
local function dumpTrash()
  local keep = keepSet()
  local okB, eB = pcall(backupBest, keep)
  if not okB and tostring(eB):find("interrupted") then error(eB, 0) end
  local toOut = cfg.produce == "output"
  goPos("trash")
  if not chestHere("trash") then return end
  local moved = L.dumpTo(function(stk, slot)
    local k = L.kindOf(stk)
    if KEEPKIND[k] then return false end
    if k == "bag" then return not keep[slot] end
    if isSeedItem(stk) then return false end
    if toOut then return false end
    return true
  end, function(slot) st.bags[slot] = nil end)
  if L.freeSlots() == 0 then warn("trashfull", "Сундук 3 «Мусор» полон — освободите его") else unwarn("trashfull") end
  if toOut then
    goPos("output")
    if chestHere("output") then
      L.dumpTo(function(stk, slot) local k = L.kindOf(stk); return not KEEPKIND[k] and k ~= "bag" and not isSeedItem(stk) end)
    end
  end
  return moved
end
local function restock()
  goPos("supply")
  if not chestHere("supply") then return end
  local have = L.count("stick")
  if have < cfg.sticksKeep then
    local need = math.ceil((cfg.sticksKeep - have) / 64)
    L.takeFrom(function(stk) return L.kindOf(stk) == "stick" end, need)
  end
  if L.count("stick") < 8 then noStick() else unwarn("sticks") end
  -- мотыга: если сорняк превратит пашню в дёрн, робот вспашет клетку сам
  if not L.find("hoe") then
    L.takeFrom(function(stk) return L.kindOf(stk) == "hoe" end, 1)
    if L.find("hoe") then
      st.needHoe = nil; unwarn("nohoe"); L.log("Взял мотыгу из сундука 1")
    else
      warn("nohoe", "Нет мотыги: положите 1 мотыгу в сундук 1 «Всё для робота» (сорняк может испортить пашню — робот вспашет сам)")
    end
  else unwarn("nohoe") end
  if cfg.useWeedEx and not L.find("weedex") then
    L.takeFrom(function(stk) return L.kindOf(stk) == "weedex" end, 1)
    if not L.find("weedex") then warn("weedex", "Роботу не хватает: Weed-EX (2–3 шт.). Положите в сундук 1 «Всё для робота»") else unwarn("weedex") end
  elseif L.find("weedex") then unwarn("weedex") end
  if cfg.fertilize and not L.find("fert") then
    L.takeFrom(function(stk) return L.kindOf(stk) == "fert" end, 1)
    if not L.find("fert") then warn("fert", "Нет удобрения в сундуке 1 (не обязательно, но быстрее)") else unwarn("fert") end
  elseif L.find("fert") then unwarn("fert") end
end
-- мешок для старта: только выбранной культуры. Мешок без названия вида (не сканирован) — тоже можно.
-- (1.0.1 брал мешки ЛЮБОГО вида — например остатки прошлой культуры — и сажал их как родителей.)
local function bagOk(stk)
  local id = D.idFromLabel and D.idFromLabel(stk.label)
  return id == nil or id == st.target
end
-- стартовые семена: берём столько, сколько пустых клеток-родителей (не больше startSeeds)
local function takeStart()
  local free = emptyParents()
  local have = #plantables()
  -- лишние стартовые предметы (сахарный тростник и т.п.) вернуть в сундук
  goPos("input")
  if not chestHere("input") then return end
  L.dumpTo(function(stk, slot)
    if isSeedItem(stk) then return true end
    -- чужие мешки (другой вид, без записи о генах) не держать в роботе
    if L.kindOf(stk) == "bag" and not st.bags[slot] then
      local id = D.idFromLabel and D.idFromLabel(stk.label)
      return id ~= nil and id ~= st.target
    end
    return false
  end, function(slot) st.bags[slot] = nil end)
  local want = math.min(free, cfg.startSeeds) - have
  local any = parentsOf(st.target) > 0 or have > 0
  if want <= 0 then return end
  local n = L.chestSize() or 0
  local got = 0
  for cs = 1, n do
    if got >= want then break end
    local stk = L.IC.getStackInSlot(sides.down, cs)
    if stk and ((L.kindOf(stk) == "bag" and bagOk(stk)) or isSeedItem(stk)) then
      local cnt = math.min(want - got, stk.size or 1)
      local free2
      for s = 1, L.size() do if L.R.count(s) == 0 then free2 = s; break end end
      if not free2 then break end
      L.R.select(free2)
      if L.IC.suckFromSlot(sides.down, cs, cnt) then got = got + cnt end
    end
    if cs % 8 == 0 then os.sleep(0) end
  end
  if got > 0 then L.log("Взял стартовых семян: " .. got); any = true end
  if not any then
    warn("start", "Роботу не хватает: семена «" .. sname(st.target) .. "» (1–5 шт.). Положите в сундук 1 «Всё для робота»")
  else unwarn("start") end
end
local function charge(force)
  if not force and L.energyFrac() >= cfg.chargeAt then return end
  goPos("home")
  local t0, e0 = L.now(), computer.energy()
  local warned = false
  while L.energyFrac() < cfg.chargeTo and not L.stopRequested do
    L.sleep(2)
    -- зарядка долгая: при угрозе сорняка вылетать на прополку (энергии на облёт хватает) и возвращаться
    if sweepHook and L.energyFrac() > 0.2 then
      local x0, z0 = L.pos.x, L.pos.z
      sweepHook()
      if L.pos.x ~= x0 or L.pos.z ~= z0 then goPos("home"); t0, e0 = L.now(), computer.energy() end
    end
    if not warned and L.now() - t0 > 20 and computer.energy() <= e0 + 1 then
      warn("charger", "Зарядка не заряжает: дай энергию и включи рычаг (редстоун)")
      warned = true
      if L.energyFrac() > 0.15 then break end
    end
  end
  if not warned then unwarn("charger") end
end
local function between() if sweepHook then sweepHook() end end
local function homeRun()
  between()
  validateBags()
  dumpTrash()
  between()
  restock()
  takeStart()
  between()
  charge(L.energyFrac() < cfg.chargeTo - 0.05)
  goPos("home")
  st.homeAge = 0
  save()
end
local function needHome()
  if L.energyFrac() < cfg.chargeAt then return true end
  if L.count("stick") < 16 then return true end
  if st.needHoe and (st.homeAge or 0) > 120 then return true end
  if L.freeSlots() < 3 then return true end
  if (st.homeAge or 0) > cfg.homeEvery * 60 then return true end
  if emptyParents() > 0 and #plantables() == 0 and (st.homeAge or 0) > 60 then return true end
  return false
end

---------------------------------------------------------------- экран
local function cellText(c)
  local r = rec(c)
  if c.t == "P" then
    if not r or not r.id then return "  пусто  " end
    if r.foreign then return " ЧУЖОЙ!  " end
    return string.format("%2d/%2d/%2d ", r.gr or 0, r.ga or 0, r.re or 0)
  end
  if r and r.child then return string.format("+%2d/%2d/%d", r.child.gr, r.child.ga, r.child.re) end
  return "    +    "
end
local function draw(noClear)
  if not noClear then pcall(function() require("term").clear() end) end
  local phase = (st.phase == 2) and "ФАЗА 2: рост 24→31 (опасно, сорняк)" or ("ФАЗА 1: урожай до 31, рост до " .. cfg.safeGrowth)
  print("MAX 3x3 v" .. VERSION .. "  " .. sname(st.target))
  print("ЦЕЛЬ: 31 / 31 / 1    ЛУЧШЕЕ: " .. gtxt(st.best))
  print(phase)
  for x = 3, 1, -1 do
    local line = " "
    for z = 0, 2 do line = line .. "[" .. cellText(BY[x .. "," .. z]) .. "]" end
    print(line)
  end
  print("      робот и сундуки здесь  ↓  (+ = скрещивание)")
  local S = st.stat
  print(string.format("Потомков %d  оставил %d  срезал %d  сорняк %d  трава %d  вспахал %d", S.children or 0, S.kept or 0, S.cut or 0, S.weeds or 0, S.grass or 0, S.tilled or 0))
  print(string.format("Мешков 31/31/1: %d из %d   работа %.1f ч", goalCount(), cfg.goalCopies, (S.work or 0) / 3600))
  print(string.format("Энергия %d%%  Палки %d  Weed-EX %d  Удобр. %d",
    math.floor(L.energyFrac() * 100), L.count("stick"), L.count("weedex"), L.count("fert")))
  local n = 0
  for _, w in pairs(warns) do
    if n < 3 then print("!! " .. w); n = n + 1 end
  end
  if n == 0 and events[#events] then print(events[#events]) end
  print("Q — стоп после обхода")
end

local function showReady()
  L.bigText({ "СЕМЕЧКО", "ГОТОВО" })
  local f = st.final or {}
  print(sname(st.target) .. "  " .. gtxt(f) .. "   мешков: " .. tostring(f.count or "?"))
  print("Мешки 31/31/1 лежат в сундуке 2 «Готовые семена».")
  print("Заново: max new")
end

---------------------------------------------------------------- финиш
local function finish()
  st.phase = "finish"; save()
  L.log("ЦЕЛЬ ДОСТИГНУТА — снимаю поле")
  for _, key in ipairs(ROUTE) do
    local c = BY[key]
    L.go(c.x, c.z)
    local s = L.scan()
    if s.kind == "crop" or s.kind == "weed" or s.kind == "stick" then
      local info = (s.kind == "crop" and s.gr) and { id = s.id, gr = s.gr, ga = s.ga, re = s.re } or nil
      local diff = L.swing()
      if info and info.id == st.target then registerDrops(diff, info) end
    end
    st.cells[key] = nil
    save()
    if L.freeSlots() < 2 then dumpTrash() end
  end
  validateBags()
  local best
  for _, b in pairs(st.bags) do if b.goal and (not best or b.re < best.re) then best = b end end
  goPos("output")
  local n = 0
  while not L.stopRequested do
    if chestHere("output") then
      n = n + L.dumpTo(function(stk, slot) local b = st.bags[slot]; return L.kindOf(stk) == "bag" and b and b.goal or false end,
        function(slot) st.bags[slot] = nil end)
    end
    if goalCount() == 0 then break end
    warn("outfull", "Сундук 2 «Готовые семена» полон или его нет — освободите место")
    draw(); L.sleep(5)
  end
  unwarn("outfull")
  st.final = { gr = best and best.gr or 31, ga = best and best.ga or 31, re = best and best.re or 1, count = (st.final and st.final.count or 0) + n }
  -- остальное (палки — в «Снабжение», прочее — в «Мусор»)
  st.bags = {}
  goPos("supply")
  if chestHere("supply") then L.dumpTo(function(stk) return KEEPKIND[L.kindOf(stk)] or false end) end
  goPos("trash")
  if chestHere("trash") then L.dumpTo(function(stk) return not KEEPKIND[L.kindOf(stk)] end) end
  goPos("home")
  st.phase = "done"
  save()
  showReady()
end

---------------------------------------------------------------- фазы
local function updatePhase()
  if st.phase ~= 1 then return end
  local good = 0
  for _, c in ipairs(PORDER) do
    local r = rec(c)
    if r and r.id == st.target and not r.foreign and r.ga == GOAL_GA and r.re <= GOAL_RE and r.gr >= cfg.safeGrowth - 1 then good = good + 1 end
  end
  if good >= 3 then
    st.phase = 2
    L.log("=== ФАЗА 2: урожай 31 есть, поднимаю рост 24 → 31 ===")
    save()
  end
end
local function goalReady()
  local n = goalCount()
  if n >= cfg.goalCopies then return true end
  if n >= 1 and (st.goalWait or 0) > cfg.copyWait * 60 then
    L.log("2-й мешок 31/31 не выпал за " .. cfg.copyWait .. " мин — заканчиваю с " .. n)
    return true
  end
  return false
end

---------------------------------------------------------------- прополка
local lastSeen = {}   -- key -> когда клетку последний раз смотрели (в памяти)
local sweepAt = 0
-- угроза сорняка: фаза 2, недавно был сорняк/трава, или на поле растение/потомок с ростом 24+
local function threat()
  if st.phase == 2 then return true end
  local now = L.now()
  if st.weedAt and now >= st.weedAt and now - st.weedAt < 900 then return true end
  for _, c in ipairs(CELLS) do
    local r = rec(c)
    if r and ((r.gr or 0) >= 24 or (r.child and (r.child.gr or 0) >= 24)) then return true end
  end
  return false
end
-- быстрый облёт 9 клеток: только сорняк, трава, пустая клетка и «сорняковый» потомок (рост 24+).
-- Остальное (уход, сбор, посадка) — в обычном обходе. maxAge: клетки, которые смотрели позже, — пропустить.
local function sweep(maxAge)
  maxAge = maxAge or 0
  local now = L.now()
  local a, b = BY[ROUTE[1]], BY[ROUTE[#ROUTE]]
  local da = math.abs(L.pos.x - a.x) + math.abs(L.pos.z - a.z)
  local db = math.abs(L.pos.x - b.x) + math.abs(L.pos.z - b.z)
  local from, to, stp = 1, #ROUTE, 1
  if db < da then from, to, stp = #ROUTE, 1, -1 end
  local fixed = 0
  for i = from, to, stp do
    local c = BY[ROUTE[i]]
    if not (lastSeen[c.key] and now >= lastSeen[c.key] and now - lastSeen[c.key] < maxAge) then
      L.go(c.x, c.z)
      local s = L.scan()
      lastSeen[c.key] = L.now()
      local bad = s.kind == "weed" or s.kind == "air" or (s.kind == "other" and L.isSoft(s.block))
      if not bad and s.kind == "crop" and c.t == "X" and (s.gr or 0) >= 24 then
        local r = rec(c)
        bad = not (r and r.child) or (s.size or 1) >= math.min(cfg.pickSize24, s.maxSize or 99)
      end
      if bad then
        fixed = fixed + 1
        if c.t == "P" then parentCell(c, s) else crossCell(c, s) end
      end
      if stopFatal then return end
    end
  end
  sweepAt = L.now()
  st.stat.sweeps = (st.stat.sweeps or 0) + 1
  if fixed > 0 then save() end
end
-- между медленными шагами: если есть угроза сорняка и облёта давно не было — облететь
local function sweepIfDue()
  if stopFatal or L.stopRequested then return end
  local now = L.now()
  if threat() and (now < sweepAt or now - sweepAt >= cfg.sweepEvery) then sweep(5) end
end
sweepHook = sweepIfDue

---------------------------------------------------------------- обход
local function lap()
  local dir = st.lapDir or 1
  local from, to, step = 1, #ROUTE, 1
  if dir < 0 then from, to, step = #ROUTE, 1, -1 end
  for i = from, to, step do
    local c = BY[ROUTE[i]]
    L.go(c.x, c.z)
    local s = L.scan()
    lastSeen[c.key] = L.now()
    if s.kind == "unknown" then
      warn("geo", "Геоанализатор не отвечает: " .. tostring(s.err))
    elseif c.t == "P" then parentCell(c, s) else crossCell(c, s) end
    if stopFatal then return end
  end
  st.lapDir = -dir
  sweepAt = L.now()
  fillParents()
  st.stat.laps = (st.stat.laps or 0) + 1
end

-- ПРОВЕРКА ПОЛЯ (ic2farm): поле готовит игрок, робот только проверяет. Пока поле не в порядке — ждёт.
local function verifyField()
  local okC, Ck = pcall(L.loadMod, "farm_check")
  if not okC or type(Ck) ~= "table" then L.log("!! нет farm_check.lua — проверка поля пропущена"); return true end
  local cells = {}
  for _, k in ipairs(ROUTE) do cells[#cells + 1] = BY[k] end
  local spec = { cells = cells, water = cfg.water or { { 2, -1 } }, ore = cfg.ore, mode = "max3" }
  while true do
    if L.count("stick") < 9 or not L.find("hoe") then
      goPos("supply")
      if chestHere("supply") then
        if L.count("stick") < 9 then L.takeFrom(function(stk) return L.kindOf(stk) == "stick" end, 2) end
        if not L.find("hoe") then L.takeFrom(function(stk) return L.kindOf(stk) == "hoe" end, 1) end
      end
      if L.count("stick") < 9 then noStick() end
    end
    local A = {
      go = function(x, z) L.go(x, z) end, scan = L.scan, placeStick = function() return L.placeStick() end, geo = L.GEO,
      till = L.find("hoe") and function() return L.till() end or nil,
      hasStick = function() return L.find("stick") ~= nil end,
      clear = function() L.swing() end, log = L.log, sleep = L.sleep,
    }
    local res = Ck.run(A, spec)
    st.verify = { ok = res.ok, p = res.problems, w = res.warns, at = L.now() }
    save()
    for _, w in ipairs(res.warns) do warn("fw" .. _, w) end
    if res.ok then
      unwarn("field")
      L.log("ПОЛЕ ПРОВЕРЕНО: всё в порядке.")
      return true
    end
    L.log("!! ПОЛЕ НЕ ГОТОВО (" .. #res.problems .. "): " .. tostring(res.problems[1] and res.problems[1].t))
    for i = 2, math.min(#res.problems, 6) do L.log("   " .. res.problems[i].t) end
    warn("field", "ЖДЁТ ПОЛЕ: " .. tostring(res.problems[1] and res.problems[1].t))
    goPos("home"); L.faceHome()
    L.recheck = false
    local t0 = L.now()
    while not L.recheck and L.now() - t0 < 300 and not L.stopRequested do L.sleep(2) end
    if L.stopRequested then return false end
    L.log("Проверяю поле снова...")
  end
end

local function runLoop()
  L.quiet = true
  if st.phase == "done" then showReady(); return end
  if st.phase == "finish" then finish(); return end
  if not (st.verify and st.verify.ok) then
    if not verifyField() then goPos("home"); save(); return end
  end
  sweep(0)      -- прополка прежде всего: до сундуков и анализа
  homeRun()
  sweep(0)
  local last = L.now()
  while not L.stopRequested and not stopFatal do
    lap()
    local now = L.now()
    local dt = now - last; last = now
    st.stat.work = (st.stat.work or 0) + dt
    st.homeAge = (st.homeAge or 0) + dt
    if st.firstGoal then st.goalWait = (st.goalWait or 0) + dt end
    if stopFatal then break end
    updatePhase()
    if goalReady() then save(); finish(); return end
    if needHome() then
      homeRun()
      if threat() then sweep(0) end
    end
    save()
    draw()
    local hot = threat()
    local p = (st.phase == 2 or hot) and cfg.lapPause2 or cfg.lapPause1
    if parentsOf(st.target) == 0 and #plantables() == 0 and not hot then p = math.max(p, 10) end
    L.sleep(math.max(0.05, p))
  end
  goPos("home")
  save()
  draw()
  if stopFatal then
    print("")
    print("СТОП: геоанализатор не показывает гены растений.")
    print("Нужен Геоанализатор в слоте улучшения робота,")
    print("и сервер должен давать crop:growth/gain/resistance.")
  else
    print("Остановлен. Продолжить: max")
  end
end

---------------------------------------------------------------- меню культуры
local function readLine()
  local ok, line = pcall(io.read)
  if not ok then return nil end
  return line
end
local function chooseTarget()
  local list = D.order
  local per = 12
  local page = 1
  local pages = math.ceil(#list / per)
  while true do
    print("")
    print(string.format("Какую культуру качаем до 31/31/1? (стр. %d/%d)", page, pages))
    for i = (page - 1) * per + 1, math.min(#list, page * per) do
      local sp = D.species[list[i]]
      print(string.format("%2d. %s%s", i, sname(list[i]), sp.ore and " [руда]" or ""))
    end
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
      if sp.needs and sp.needs ~= "" then print("Условия: " .. sp.needs) end
      if sp.ore then print("!! ПОД ГРЯДКОЙ (1–3 блока ниже): " .. sp.ore) end
      print("Положи в сундук 1 «Всё для робота» 1–5 семян этой культуры (любые гены).")
      print("ЦЕЛЬ: 31 / 31 / 1")
      io.write("Начать? (y/n): ")
      local a = (readLine() or ""):lower()
      if a == "y" or a == "д" or a == "да" or a == "" then
        if st.target ~= id then
          st.target = id
          st.phase = 1
          st.best = nil
          for _, b in pairs(st.bags or {}) do b.goal = nil end
          st.firstGoal, st.goalWait = nil, 0
          for _, r in pairs(st.cells or {}) do r.child = nil end
        end
        save()
        return true
      end
    else
      print("Нет такого номера.")
    end
  end
end

---------------------------------------------------------------- проверка
local function test()
  print("=== max test: проверка робота и площадки ===")
  local ok, why = L.need()
  if not ok then print("!! " .. why); return end
  print("OK контроллер инвентаря, геоанализатор")
  local n = L.size()
  print((n >= 32 and "OK " or "!! ") .. "слотов в роботе: " .. n .. (n < 32 and " (лучше 32: 2 улучшения «Инвентарь»)" or ""))
  print(string.format("OK энергия %d%%", math.floor(L.energyFrac() * 100)))
  print("Робот: над зарядкой, лицом к полю.")
  local s = L.scan()
  print((tostring(s.block or ""):lower():find("charger") and "OK " or "?? ") .. "под роботом: " .. tostring(s.block or s.kind))
  local RU = { supply = "1 «Всё для робота»", input = "1 «Всё для робота»", output = "2 «Готовые семена»", trash = "3 «Мусор»" }
  for _, name in ipairs({ "supply", "input", "output", "trash" }) do
    goPos(name)
    local sz = L.chestSize()
    print((sz and "OK " or "!! ") .. RU[name] .. " " .. P(name)[1] .. "," .. P(name)[2] .. ": " .. (sz and (sz .. " слотов") or "НЕТ СУНДУКА"))
  end
  local seen = false
  for _, key in ipairs(ROUTE) do
    local c = BY[key]
    L.go(c.x, c.z)
    local r = L.scan()
    local okc = r.kind == "air" or r.kind == "stick" or r.kind == "crop" or r.kind == "weed"
    local txt = r.kind
    if r.kind == "crop" then
      txt = sname(r.id) .. " " .. gtxt(r)
      if L.statsReadable(r) then seen = true else txt = txt .. " (ГЕНЫ НЕ ВИДНЫ!)" end
    end
    print((okc and "OK " or "!! ") .. "клетка " .. key .. (c.t == "P" and " родитель: " or " скрещ.:   ") .. txt)
  end
  goPos("home")
  if seen then print("OK геоанализатор видит гены") else print("?? гены проверятся после первой посадки") end
  print("Готово. Запуск: max")
end

---------------------------------------------------------------- команды
local function help()
  print("max          — запуск (первый раз спросит культуру)")
  print("max sethome  — робот сейчас дома: над зарядкой, лицом к полю")
  print("max test     — проверка сундуков, поля и генов")
  print("max status   — что сейчас на поле")
  print("max target   — выбрать другую культуру")
  print("max new      — начать заново (сброс прогресса)")
  print("Во время работы: Q — стоп после обхода")
end

local function init(needRobot)
  cfg = loadCfg()
  st = L.loadState()
  st.cells = st.cells or {}
  st.bags = st.bags or {}
  st.stat = st.stat or {}
  st.phase = st.phase or 1
  for _, r in pairs(st.cells) do if r.child then r.child.at = L.now() end end
  if needRobot then
    local ok, why = L.need()
    if not ok then print(why); return false end
    if not L.loadPos() then
      local h = cfg.pos.home
      L.pos.x, L.pos.z, L.pos.f = h[1], h[2], 0
      L.savePos()
    end
    -- после сбоя в «руке» мог остаться предмет: вернуть его в пустой слот
    for s = L.size(), 1, -1 do
      if L.R.count(s) == 0 then L.R.select(s); L.IC.equip(); break end
    end
    validateBags()
  end
  return true
end

local cmd = args[1]
if cmd == "help" or cmd == "-h" then help(); return end
if cmd == "sethome" then
  cfg = loadCfg()
  local h = cfg.pos.home
  L.pos.x, L.pos.z, L.pos.f = h[1], h[2], 0
  L.savePos()
  print("Дом записан: робот над зарядкой (" .. h[1] .. "," .. h[2] .. "), лицом к полю.")
  print("Дальше: max test, потом max")
  return
end
if cmd == "new" then
  init(false)
  io.write("Сбросить прогресс и начать заново? (y/n): ")
  local a = (readLine() or ""):lower()
  if a == "y" or a == "д" or a == "да" then
    st = { cells = {}, bags = {}, stat = {}, phase = 1, target = nil }
    save()
    print("Сброшено. Убери с поля старые растения (или робот сам заменит их). Запуск: max")
  end
  return
end
if not init(cmd ~= "target") then return end
if cmd == "status" then
  if not st.target then print("Культура не выбрана: max") return end
  if st.phase == "done" then showReady() else draw(true) end
  return
end
if cmd == "target" then chooseTarget(); print("Запуск: max"); return end
if cmd == "test" then test(); return end
if st.phase == "done" then showReady(); return end
if not st.target then
  if cmd == "run" then print("Культура не выбрана. Введи: max"); return end
  if not chooseTarget() then return end
end
local ok, err = xpcall(runLoop, FARM_ONERR or function(e) return e end)   -- FARM_ONERR: место ошибки для журнала
save()
if not ok then
  err = tostring(err)
  if not err:find("interrupted") then L.quiet = false; L.log("Сбой: " .. err) end
  error(err, 0)
end
