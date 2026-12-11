-- farm_test.lua : ic2farm (робот) — «ТЕСТ ОШИБОК» (около 2 минут) и поиск дома после сбоя.
-- Загружается только когда нужен (экономия памяти робота). Lua 5.2, OpenComputers 1.7.10.
local T = {}

local function low(s) return tostring(s or ""):lower() end
local function below(GEO)
  local ok, r = pcall(GEO.analyze, 0)
  if not ok or type(r) ~= "table" then return nil end
  return low(r.name)
end
local function isCharger(n) return n and n:find("charger", 1, true) ~= nil end
local function isChest(GEO, IC)
  if IC then
    local ok, n = pcall(IC.getInventorySize, 0)
    if ok and tonumber(n) and n > 0 then return true end
  end
  return false
end

-- Робот считает, что он дома (над зарядкой). Проверить: под ним зарядка? смотрит ли «лицом к полю» (+x)?
-- Если под ним сундук — пролететь вдоль ряда сундуков до зарядки. Возвращает ok, текст, исправленный facing.
-- c = { R = robot, GEO, IC, f = facing по файлу (0..3) }
function T.homeCheck(c)
  local R, GEO, IC = c.R, c.GEO, c.IC
  if not (R and GEO) then return true, "нет деталей — проверка пропущена" end
  local n = below(GEO)
  local fixed = nil
  if not isCharger(n) then
    if not isChest(GEO, IC) then
      return false, "Робот не над зарядкой и не над сундуками (под ним: " .. tostring(n) .. ")"
    end
    -- над сундуком k: зарядка где-то вдоль ряда (на -z). Пробуем 4 направления.
    local found = false
    for dir = 1, 4 do
      local steps = 0
      while steps < 6 do
        if not R.forward() then break end
        steps = steps + 1
        local b = below(GEO)
        if isCharger(b) then found = true; break end
        if not isChest(GEO, IC) then break end
      end
      if found then break end
      R.turnAround(); for _ = 1, steps do R.forward() end; R.turnAround()
      R.turnRight()
    end
    if not found then return false, "Робот над сундуком, но не нашёл зарядку вдоль ряда сундуков" end
    -- двигались к зарядке = направление -z (facing 3): повернуть «лицом к полю» (+x)
    R.turnRight()
    return true, "дом найден вдоль ряда сундуков", 0
  end
  -- над зарядкой: проверить направление. Сундук 1 — справа (+z).
  local function chestAhead()
    if not R.forward() then return false end
    local ok = isChest(GEO, IC)
    R.turnAround(); R.forward(); R.turnAround()
    return ok
  end
  -- по файлу: повернуться к +z и проверить
  local f = tonumber(c.f) or 0
  local d = (1 - f) % 4
  for _ = 1, d do R.turnRight() end
  if chestAhead() then
    R.turnLeft()                       -- +z -> +x
    return true, (f == 0) and "дом и направление верны" or "направление исправлено", 0
  end
  -- не там: перебрать остальные направления
  for i = 1, 3 do
    R.turnRight()
    if chestAhead() then R.turnLeft(); return true, "направление исправлено (робот был повёрнут)", 0 end
  end
  return false, "Над зарядкой, но сундук 1 «Всё для робота» не найден рядом (справа от зарядки)"
end

-- ТЕСТ ОШИБОК. c = { R, GEO, IC, L (программа робота или nil), sleep(sec), progress(pct, text), ping() -> ok, ms,
--   E, J, disk() -> КБ, mem() -> КБ, energy() -> %, chestsNeed (3|4), side (нужен ли сундук 5), atHome (bool) }
function T.run(c)
  local r = { lines = {}, geoN = 0, geoFail = 0, icN = 0, icFail = 0, chests = {} }
  local function line(t) r.lines[#r.lines + 1] = t end
  c.progress(2, "детали робота")
  r.noGeo = c.GEO == nil
  r.noIC = c.IC == nil
  -- 1. геоанализатор: 40 опросов
  if c.GEO then
    for i = 1, 40 do
      r.geoN = r.geoN + 1
      local ok, v = pcall(c.GEO.analyze, 0)
      if not ok or type(v) ~= "table" then r.geoFail = r.geoFail + 1 end
      if i % 5 == 0 then
        r.geoN = r.geoN + 1
        local ok2, v2 = pcall(c.GEO.scan, 0, 0)
        if not ok2 or type(v2) ~= "table" then r.geoFail = r.geoFail + 1 end
      end
      if i % 4 == 0 then c.progress(2 + i, "геоанализатор " .. i .. "/40") end
      c.sleep(1.2)
    end
    line("Геоанализатор: не ответил " .. r.geoFail .. " раз из " .. r.geoN)
  else line("Геоанализатора НЕТ") end
  -- 2. контроллер инвентаря
  if c.IC then
    for i = 1, 12 do
      r.icN = r.icN + 1
      local ok = pcall(c.IC.getStackInInternalSlot, 1)
      if not ok then r.icFail = r.icFail + 1 end
      c.sleep(0.5)
    end
    line("Контроллер инвентаря: не ответил " .. r.icFail .. " раз из " .. r.icN)
  else line("Контроллера инвентаря НЕТ") end
  c.progress(55, "полёт домой и вдоль сундуков")
  -- 3. движение и сундуки
  local L, back = c.L, nil
  local okM, merr = pcall(function()
    if L and L.pos and L.goP then
      back = { L.pos.x, L.pos.z }
      L.goP(c.home or { 0, 0 })
      if L.faceHome then L.faceHome() end
    elseif not c.atHome then
      r.move = nil; r.moveWhy = "робот не дома — полёт пропущен"; return
    end
    local n = c.GEO and below(c.GEO)
    r.charger = isCharger(n)
    line(r.charger and "Дома: зарядка под роботом — да" or ("Дома: под роботом НЕ зарядка (" .. tostring(n) .. ")"))
    c.R.turnRight()
    local steps = 0
    local last = c.side and 5 or 4
    for z = 1, last do
      if not c.R.forward() then r.move = false; r.moveWhy = "путь над сундуком " .. z .. " занят"; break end
      steps = steps + 1
      local has = isChest(c.GEO, c.IC)
      if not has then
        if z <= c.chestsNeed then r.chests[#r.chests + 1] = tostring(z)
        elseif z == 5 then r.sideMissing = true
        elseif z == 4 then r.storeMissing = true end
      end
      c.sleep(0.2)
    end
    c.R.turnAround()
    for _ = 1, steps do c.R.forward() end
    c.R.turnRight()
    if r.move == nil then r.move = true end
    if back and L then L.go(back[1], back[2]) end
  end)
  if not okM then
    local e = tostring(merr)
    if e:find("interrupted") then error(merr, 0) end
    r.move = false; r.moveWhy = e
  end
  if r.move then line("Полёт домой и вдоль сундуков: в порядке") elseif r.move == false then line("Полёт: НЕ ВЫШЛО — " .. tostring(r.moveWhy)) else line("Полёт: " .. tostring(r.moveWhy)) end
  if #r.chests > 0 then line("НЕТ сундука: " .. table.concat(r.chests, ", ")) end
  if r.storeMissing then line("Нет сундука 4 «Запас»" .. (c.chestsNeed < 4 and " (в этом режиме — для копии лучшего семени)" or "")) end
  if r.sideMissing then line("Нет сундука 5 «Побочные семена» — побочные семена идут в сундук 4") end
  c.progress(80, "диск, память, энергия, связь")
  -- 4. диск, память, энергия
  r.diskKB, r.memKB, r.energy = c.disk(), c.mem(), c.energy()
  line("Диск: свободно " .. tostring(r.diskKB or "?") .. " КБ   Память: свободно " .. tostring(r.memKB or "?") .. " КБ   Энергия: " .. tostring(r.energy or "?") .. "%")
  -- 5. связь
  local okP, ms = c.ping()
  r.net = { ok = okP, ms = ms }
  line(okP and ("Связь с ПК: ответ за " .. tostring(ms) .. " мс") or "Связь с ПК: НЕТ ответа")
  -- 6. журнал ошибок за сутки
  local sum = c.E.summary(c.J, (c.nowReal or 0) - 86400)
  local parts = {}
  for k, n in pairs(sum.by) do parts[#parts + 1] = (c.E.RU[k] or k) .. " " .. n end
  line("Журнал ошибок за сутки: " .. (#parts > 0 and table.concat(parts, ", ") or "пусто"))
  r.v, r.verdict = c.E.verdict(r, sum)
  c.progress(100, "готово")
  return r
end

return T
