-- auto_plan.lua : планировщик робота «АВТО 9x9» (и для экрана ПК). Только расчёты, без железа.
-- OpenComputers 1.7.10, Lua 5.2.
-- P.plan(D, target, stock, opt) -> план: цепочка видов от того, что есть (или от простых семян), до цели;
-- P.materials(...) -> что положить в сундук 1. Все времена — ОЦЕНКА (в игре всё случайно).
local P = {}
P.VERSION = "1.0.0"

-- шансы открытия вида от родителя (%, оценка по справочнику crops_data: поле «chance»)
P.CHANCE = {
  stickreed = { reed = 1.5 },
  hops = { netherwart = 2.0, redwheat = 2.0 },
  redwheat = { netherwart = 1.9, hops = 2.0 },
  coffee = { hops = 0.8, aurelia = 1.4, shining = 1.4 },
  ferru = { redwheat = 1.4, stagnium = 3.2, plumbiscus = 3.2, cyprium = 3.2 },
  cyprium = { redwheat = 1.4, ferru = 3.2, stagnium = 3.2, plumbiscus = 3.2 },
  stagnium = { redwheat = 1.4, ferru = 3.2, plumbiscus = 3.2, cyprium = 3.2 },
  plumbiscus = { redwheat = 1.4, ferru = 3.2, stagnium = 3.2, cyprium = 3.2 },
  aurelia = { ferru = 2.4, stagnium = 2.4, plumbiscus = 2.4, shining = 3.2 },
  shining = { aurelia = 3.2, ferru = 2.4, stagnium = 2.4, plumbiscus = 2.4 },
  blackthorn = { dandelion = 3.0, rose = 3.0 },
  tulip = { dandelion = 3.0, rose = 3.0 },
  cyazint = { dandelion = 3.0, rose = 3.0 },
  venomilia = { rose = 1.5, tulip = 2.0 },
}
-- простые семена, которые можно достать без IC2 (ванильные)
P.VANILLA = { reed = true, wheat = true, carrots = true, potato = true, pumpkin = true, melon = true,
  dandelion = true, rose = true, cocoa = true, netherwart = true }
-- виды, которые этот робот не выводит (нужна лава под грядкой и т.п.)
P.UNSUPPORTED = { eatingplant = "нужна лава под грядкой — этот робот так не умеет" }
-- руды под грядкой: шаблоны металла (имя/название предмета в нижнем регистре)
P.ORE = {
  ferru = { "iron", "желез" }, aurelia = { "gold", "золот" }, cyprium = { "copper", "медн", "медь" },
  stagnium = { "%f[%a]tin%f[%A]", "олов" }, plumbiscus = { "%f[%a]lead%f[%A]", "свинц" }, shining = { "silver", "серебр" },
}
P.STEP_PARENTS = 6     -- сколько растений промежуточного вида вырастить, прежде чем идти дальше

local function lower(D, s) if D and D.lower then return D.lower(s) end return tostring(s or ""):lower() end
local function short(D, id)
  local ru = (D and D.ru) and D.ru(id) or tostring(id)
  return (tostring(ru):gsub(" %(.*%)$", ""))
end
P.short = short

-- размеры поля
function P.field(n, skipN)
  n = tonumber(n) or 9
  local nP, nX = 0, 0
  for x = 1, n do for z = 0, n - 1 do if (x + z) % 2 == 1 then nP = nP + 1 else nX = nX + 1 end end end
  skipN = tonumber(skipN) or 0
  return { N = n, P = nP, X = math.max(0, nX - skipN), cells = n * n - skipN }
end

-- сколько предметов нужно на одну посадку (одуванчики и маки — по 4)
function P.perPlant(id) if id == "dandelion" or id == "rose" then return 4 end return 1 end

-- рост (часы до зрелости, оценка)
local function growH(D, id)
  local sp = D and D.species and D.species[id]
  local t = sp and tonumber(sp.tier) or 3
  if id == "stickreed" then return 0.3 end
  return 0.15 + t * 0.12
end
P.growH = growH

-- шанс (%) открыть child от parent
function P.chance(D, child, parent)
  local c = P.CHANCE[child]
  if c and c[parent] then return c[parent] end
  local sp = D and D.species and D.species[child]
  if sp and type(sp.parents) == "table" then
    for _, p in ipairs(sp.parents) do if p == parent then return 1.0 end end
  end
  return nil
end

-- скрещиваний в час на поле (оценка: каждая двойная палка ~раз в 12 минут)
function P.crossPerHour(fld) return math.max(1, (fld.X or 40) * 5) end

-- может ли вид быть источником без скрещивания
function P.isSource(D, id, stock)
  stock = stock or {}
  if (tonumber(stock[id]) or 0) > 0 then return true, "есть" end
  if P.VANILLA[id] then return true, "простые семена" end
  return false
end

-- поиск лучшей цепочки (Дейкстра по «часам», от источников к цели)
-- stock: { [id] = сколько есть (семена-предметы или мешки) }; опции: fieldN
function P.plan(D, target, stock, opt)
  opt = opt or {}
  stock = type(stock) == "table" and stock or {}
  local fld = P.field(opt.fieldN or 9, opt.skipN)
  local res = { target = target, steps = {}, ok = false }
  local sp = D and D.species and D.species[target]
  if not sp then res.err = "неизвестная культура: " .. tostring(target); return res end
  if P.UNSUPPORTED[target] then res.err = short(D, target) .. ": " .. P.UNSUPPORTED[target]; return res end
  local cph = P.crossPerHour(fld)
  -- стоимость источника
  local dist, prev, done = {}, {}, {}
  for id in pairs(D.species) do
    if not P.UNSUPPORTED[id] then
      local have = tonumber(stock[id]) or 0
      if have >= (opt.minStock or 2) then dist[id] = 0   -- для скрещивания нужно хотя бы 2 растения
      elseif P.VANILLA[id] then dist[id] = 0.25 end   -- надо положить: чуть дороже, чем «уже есть»
    end
  end
  while true do
    local best, bd
    for id, d in pairs(dist) do if not done[id] and (not bd or d < bd) then best, bd = id, d end end
    if not best then break end
    done[best] = true
    if best == target then break end
    for child, csp in pairs(D.species) do
      if not P.UNSUPPORTED[child] and not done[child] then
        local ch = P.chance(D, child, best)
        if ch then
          local cost = (100 / ch) / cph + growH(D, child) + 0.5
          if csp.extra and not ((tonumber(stock[child]) or 0) > 0) then cost = cost * 3 end   -- может не быть на сервере
          local nd = bd + cost
          if not dist[child] or nd < dist[child] - 1e-9 then dist[child] = nd; prev[child] = { from = best, chance = ch, cost = cost } end
        end
      end
    end
  end
  if not dist[target] then res.err = "не нашёл, из чего вывести " .. short(D, target); return res end
  -- цепочка
  local chain = {}
  local cur = target
  local guard = 0
  while prev[cur] and guard < 30 do
    guard = guard + 1
    table.insert(chain, 1, { id = cur, from = prev[cur].from, chance = prev[cur].chance, hours = prev[cur].cost,
      crosses = math.floor(100 / prev[cur].chance + 0.5) })
    cur = prev[cur].from
  end
  res.source = cur
  res.sourceHave = tonumber(stock[cur]) or 0
  res.steps = chain
  res.hours = dist[target]
  res.ok = true
  res.direct = (#chain == 0)
  -- сколько стартовых предметов
  local per = P.perPlant(cur)
  res.startNeed = fld.P * per
  res.startMin = math.min(res.startNeed, 16 * per)
  -- руды
  local ores = {}
  local function addOre(id) if P.ORE[id] then for _, o in ipairs(ores) do if o == id then return end end; ores[#ores + 1] = id end end
  addOre(target)
  for i = #chain, 1, -1 do addOre(chain[i].id) end
  while #ores > 2 do table.remove(ores) end
  res.ores = ores
  return res
end

-- план «с нуля» (ничего нет) и «проще всего» (сажать прямо цель, если у неё есть семя-предмет)
function P.options(D, target, stock, opt)
  local cur = P.plan(D, target, stock, opt)
  local zero = P.plan(D, target, {}, opt)
  local sp = D and D.species and D.species[target]
  local easy = nil
  if sp and sp.base and sp.seed and not P.VANILLA[target] then easy = sp.seed end
  return { cur = cur, zero = zero, easy = easy }
end

-- два варианта старта: «Проще всего: ...» / «Или: ...» (для экрана и списка покупок)
function P.optionLines(D, target, stock, opt)
  local o = P.options(D, target, stock, opt)
  local out = {}
  local fld = P.field((opt or {}).fieldN or 9, (opt or {}).skipN)
  if o.easy then
    out[#out + 1] = "Проще всего: " .. o.easy .. " (" .. fld.P .. " шт., минимум 16) — сразу прокачка генов."
    local z = o.zero
    if z and z.ok and not z.direct then
      local sp = D.species[z.source] or {}
      local mids = {}
      for i = 1, #z.steps - 1 do mids[#mids + 1] = short(D, z.steps[i].id) end
      local chain = (#mids > 0 and ("робот сам выведет " .. table.concat(mids, ", потом ") .. ", потом ") or "робот сам выведет ") .. short(D, target)
      out[#out + 1] = string.format("Или: %s (%d шт.) — %s (цепочка ≈%.0f ч, оценка).", tostring(sp.seed or short(D, z.source)), z.startNeed, chain, z.hours or 0)
    end
  end
  return out
end

-- текст шагов (для экрана)
function P.stepLines(D, pl, curStep)
  local out = {}
  if not pl or not pl.ok then out[1] = "План: " .. tostring(pl and pl.err or "нет"); return out end
  if pl.direct then
    out[1] = (pl.sourceHave > 0 and "Семена цели есть" or ("Сажаю прямо: " .. short(D, pl.target))) .. " — сразу прокачка генов."
    return out
  end
  out[#out + 1] = "Старт: " .. short(D, pl.source) .. (pl.sourceHave > 0 and (" (есть " .. pl.sourceHave .. " шт.)") or " (положи в сундук 1)")
  for i, s in ipairs(pl.steps) do
    local mark = (curStep and i == curStep) and "► " or ((curStep and i < curStep) and "✓ " or "  ")
    out[#out + 1] = string.format("%sШаг %d/%d: %s из %s — шанс ≈%.1f%%, ≈%d скрещ., ≈%.1f ч (оценка)",
      mark, i, #pl.steps, short(D, s.id), short(D, s.from), s.chance, s.crosses, s.hours)
  end
  return out
end

-- фраза «Сначала выведу ..., потом ...»
function P.sayChain(D, pl)
  if not pl or not pl.ok then return nil end
  if pl.direct then return "Сажаю " .. short(D, pl.target) .. " прямо и сразу качаю гены." end
  if #pl.steps == 1 then return "Вывожу " .. short(D, pl.target) .. " из " .. short(D, pl.source) .. "." end
  local mids = {}
  for i = 1, #pl.steps - 1 do mids[#mids + 1] = short(D, pl.steps[i].id) end
  return "Сначала выведу " .. table.concat(mids, ", потом ") .. ", потом " .. short(D, pl.target) .. "."
end

-- что положить в сундук 1. Возвращает список строк { t = текст, k = вид (для проверки) }
function P.materials(D, target, pl, opt)
  opt = opt or {}
  local fld = P.field(opt.fieldN or 9, opt.skipN)
  local L = {}
  local function add(t, k) L[#L + 1] = { t = t, k = k } end
  local steps = (pl and pl.steps) and #pl.steps or 0
  -- каждое скрещивание съедает палку: поле + ~половина оценочных скрещиваний за всё время
  local sticks = fld.P + 2 * fld.X + math.floor(P.crossPerHour(fld) * P.totalHours(pl, true) * 0.5)
  local stacks = math.max(4, math.ceil(sticks / 64))
  add("Палки для культур (Crop Sticks): ≈" .. stacks .. " стак. (оценка; каждое скрещивание съедает палку — кончатся, робот попросит ещё)", "stick")
  add("Земля (Dirt): до " .. (fld.cells + 32) .. " шт. — робот сначала берёт выкопанную", "dirt")
  add("Мотыга: 1 + 1 запасная", "hoe")
  add("Лопата: 1 + 1 запасная", "shovel")
  add("Кирка: 1 + 1 запасная (железная или лучше)", "pickaxe")
  add("Weed-EX: 2 шт.", "weedex")
  add("Удобрение (Fertilizer): 32–64 шт.", "fert")
  add("Гидратирующие ячейки: по желанию (полив)", "hydr")
  if pl and pl.ores then
    for i, o in ipairs(pl.ores) do
      local sp = D.species[o]
      add("Руда под грядку для " .. short(D, o) .. ": " .. fld.cells .. " шт. — " .. tostring(sp and sp.ore or "руда") ..
        (i == 2 and " (по желанию: второй слой, ниже; без неё промежуточный вид растёт хуже)" or ""), "ore:" .. o)
    end
  end
  if pl and pl.ok then
    if pl.direct and pl.sourceHave > 0 then
      add("Семена цели: уже есть (" .. pl.sourceHave .. " шт.)", "seed")
    elseif pl.direct then
      local sp = D.species[pl.target] or {}
      add("Семена: " .. tostring(sp.seed or sp.start or short(D, pl.target)) .. " — " .. pl.startNeed .. " шт. (минимум " .. pl.startMin .. ")", "seed:" .. pl.target)
    else
      local src = pl.source
      local sp = D.species[src] or {}
      local per = P.perPlant(src)
      add("Стартовые семена: " .. tostring(sp.seed or sp.start or short(D, src)) .. " — " .. pl.startNeed .. " шт. (минимум " .. pl.startMin .. ")" ..
        (pl.sourceHave > 0 and (", есть " .. pl.sourceHave) or ""), "seed:" .. src)
      if #pl.steps > 1 then
        local mids = {}
        for i = 1, #pl.steps - 1 do mids[#mids + 1] = short(D, pl.steps[i].id) end
        add("Промежуточные виды (" .. table.concat(mids, ", ") .. ") робот выведет сам.", nil)
      end
      if per > 1 then add("(" .. short(D, src) .. " сажается по " .. per .. " шт. на клетку)", nil) end
    end
  end
  return L
end

-- оценка всего времени (часы): шаги + прокачка 23/31 (~6 ч) + подготовка поля (~1 ч)
function P.totalHours(pl, prepDone)
  local h = (prepDone and 0 or 1) + 6
  if pl and pl.ok then h = h + (pl.hours or 0) end
  return h
end

return P
