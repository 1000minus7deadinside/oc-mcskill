-- farm_field.lua : ic2farm (ПК) — режимы, схема поля и инструкция «Подготовьте поле».
-- OpenComputers 1.7.10, Lua 5.2. Только расчёты и рисование через переданный объект g (g:text, g:fill, g:len).
-- Координаты робота: x — вперёд от зарядки (к полю), z — вправо. Высоты: 0 — пашня, 1 — палки/зарядка/сундуки, 2 — робот.
local F = {}
F.VERSION = "1.2.0"

F.MODES = {
  disc3 = { id = "disc3", N = 3, engine = "auto", title = "3x3 вывод семян", btn = "3x3  ВЫВОД СЕМЯН",
    about = "Открыть новый вид на маленьком поле 3x3 (цепочка скрещиваний) и поднять гены до 23/31/0-1.",
    water = { { 2, -1 } }, chests = 5 },
  max3 = { id = "max3", N = 3, engine = "max", title = "3x3 улучшение до 31/31/1", btn = "3x3  УЛУЧШЕНИЕ 31/31/1",
    about = "Семена уже есть (любые гены) — довести до 31/31/1 (рост/урожай/устойчивость).",
    water = { { 2, -1 } }, chests = 3 },
  disc9 = { id = "disc9", N = 9, engine = "auto", title = "9x9 вывод семян", btn = "9x9  ВЫВОД СЕМЯН",
    about = "Большое поле: быстрее открывает вид (цепочка от простых семян) и качает гены до 23/31/0-1.",
    water = { { 5, 4 } }, chests = 5 },
}
F.ORDER = { "disc3", "max3", "disc9" }
F.CHEST_NAMES = { "Всё для робота", "Готовые семена", "Мусор", "Запас", "Побочные семена" }

-- обрезать строку UTF-8 до n букв
local function cutU(s, n)
  s = tostring(s)
  local out, k = {}, 0
  for ch in s:gmatch("[^\128-\191][\128-\191]*") do
    if k >= n then break end
    out[#out + 1] = ch; k = k + 1
  end
  return table.concat(out)
end
F.cutU = cutU
local function short(D, id)
  if D and D.ru then local ok, s = pcall(D.ru, id); if ok and s then return (tostring(s):gsub(" %(.*%)$", "")) end end
  return tostring(id)
end
F.short = short

-- клетки поля (без воды)
function F.cells(mode)
  local m = F.MODES[mode]
  if not m then return {} end
  local wk = {}
  for _, w in ipairs(m.water) do wk[w[1] .. "," .. w[2]] = true end
  local t = {}
  for x = 1, m.N do for z = 0, m.N - 1 do if not wk[x .. "," .. z] then t[#t + 1] = { x = x, z = z } end end end
  return t
end

-- нужна ли руда под пашней: { ore = текст, id } — для цели; second — для промежуточного вида (план)
function F.oreOf(D, PL, target, plan)
  local sp = D and D.species and D.species[target]
  local r = {}
  if sp and sp.ore and PL and PL.ORE and PL.ORE[target] then r.main = sp.ore end
  if plan and type(plan.ores) == "table" then
    for _, o in ipairs(plan.ores) do
      if o ~= target and PL and PL.ORE and PL.ORE[o] then
        local s2 = D.species[o]
        r.second = s2 and s2.ore or o
        r.secondFor = short(D, o)
        break
      end
    end
  end
  if not r.main and r.second then r.main, r.mainFor, r.second, r.secondFor = r.second, r.secondFor, nil, nil end
  return r
end

-- текст условий света: { sky = true|false, text }
function F.lightOf(D, ids)
  local dark, minL = false, 0
  for _, id in ipairs(ids) do
    local sp = D and D.species and D.species[id]
    if sp then
      if tostring(sp.needs or ""):find("не ярче") then dark = true end
      minL = math.max(minL, tonumber(sp.light) or 0)
    end
  end
  if dark then
    return { sky = false, text = "НЕ под открытым небом: нужна крыша и свет 5–10 (днём небо даёт 15 — слишком ярко)" }
  end
  if minL > 0 then
    return { sky = true, text = "Открытое небо над полем. Под крышей — свет " .. minL .. "+ на каждой клетке (лампы вокруг поля, не на клетках)" }
  end
  return { sky = true, text = "Открытое небо над полем (или свет 9+ под крышей)" }
end

---------------------------------------------------------------- инструкция «Подготовьте поле»
-- info: { D, PL, target, plan (для вывода), stock }
-- Ответ: список строк { t = текст, c = "head"|"text"|"warn"|"ok"|"dim" }
function F.instructions(mode, info)
  local m = F.MODES[mode]
  local out = {}
  local function H(t) out[#out + 1] = { t = t, c = "head" } end
  local function T(t, c) out[#out + 1] = { t = t, c = c or "text" } end
  if not m then T("Неизвестный режим", "warn"); return out end
  local D, PL, target, plan = info.D, info.PL, info.target, info.plan
  local N = m.N
  local nCells = #F.cells(mode)
  local ids = { target }
  if plan and plan.ok and type(plan.steps) == "table" then
    for _, s in ipairs(plan.steps) do ids[#ids + 1] = s.id end
  end
  local ore = F.oreOf(D, PL, target, plan)
  local light = F.lightOf(D, ids)

  H("1. МЕСТО")
  T("Поле " .. N .. "x" .. N .. " — прямо ПЕРЕД роботом. Робот стоит НАД зарядкой Р и смотрит на поле.")
  T("Первый ряд поля начинается сразу перед зарядкой. Зарядка — напротив ЛЕВОГО края поля, поле идёт вправо.")
  T("Сундуки 1–" .. m.chests .. " — в ряд справа от зарядки, вплотную, на одной высоте с ней.")
  H("2. ВЫСОТА")
  T("Пашня — на 1 блок НИЖЕ зарядки и сундуков (зарядка стоит на уровне палок).")
  T("Над пашней 2 блока пусто: там палки (их ставит робот) и путь робота. Над зарядкой и сундуками тоже пусто.")
  H("3. СЛОИ — снизу вверх")
  if ore.main then
    T("а) РУДА: " .. ore.main .. (ore.mainFor and (" (для " .. ore.mainFor .. ")") or "") .. " — под КАЖДОЙ клеткой, сразу под землёй: " .. nCells .. " шт.", "warn")
    if ore.second then T("   по желанию ещё ниже: " .. ore.second .. " (для " .. tostring(ore.secondFor) .. ")", "dim") end
    T("б) ЗЕМЛЯ на руде → в) вспашите мотыгой (ПАШНЯ). Руда работает только прямо под пашней (1–2 блока ниже).")
  else
    T("а) ЗЕМЛЯ (под ней — что угодно) → б) вспашите мотыгой: получится ПАШНЯ. Руда не нужна.")
  end
  T("Палки ставит робот сам: пашню оставьте пустой.")
  H("4. ВОДА")
  if N >= 9 then
    T("1 блок ВОДЫ в ЦЕНТРЕ поля (5-й ряд вперёд, 5-я клетка слева) — на уровне пашни (ведро воды).", "warn")
    T("Пашня влажная, если вода не дальше 4 блоков. От центра до краёв 9x9 ровно 4 — одна вода поливает ВСЁ поле.")
    T("Робот эту клетку не засевает. Сверху воду можно закрыть плитой (не обязательно).")
  else
    T("1 блок ВОДЫ СЛЕВА от поля напротив среднего ряда: 2-й блок вперёд от зарядки и 1 блок левее — на уровне пашни.", "warn")
    T("До всех 9 клеток не больше 4 блоков — поливает всё поле. Над водой пусто (робот проверяет её сверху).")
  end
  T("Вода НИЖЕ пашни не поливает. Сухая пашня через минуту становится землёй.", "dim")
  H("5. СВЕТ")
  T(light.text, light.sky and "text" or "warn")
  local sp = D and D.species and D.species[target]
  if sp and sp.needs and sp.needs ~= "" then T("Условия " .. short(D, target) .. ": " .. sp.needs, "dim") end
  H("6. ЗАРЯДКА И СУНДУКИ (в ряд, слева направо)")
  T("Р — Зарядное устройство (Charger) под роботом: дайте энергию и включите рычаг (редстоун).")
  local c1 = {}
  if mode == "max3" then
    c1[#c1 + 1] = "палки для культур — 4 стака (робот берёт сразу 3)"
    c1[#c1 + 1] = "мотыга (любая) — 1 шт.: сорняк превращает пашню в дёрн — робот вспашет сам"
    c1[#c1 + 1] = "Weed-EX — 2–3 шт."
    c1[#c1 + 1] = "удобрение — 16–32 шт. (по желанию)"
    c1[#c1 + 1] = "мешки семян «" .. short(D, target) .. "» (Seed Bag) — 1–5 шт., любые гены. Другие виды робот не берёт"
    c1[#c1 + 1] = "(нет мешков этого вида — сначала режим «вывод семян»)"
  elseif PL and PL.materials then
    local ok, mats = pcall(PL.materials, D, target, plan, { fieldN = N, skipN = (N >= 9) and 1 or 0 })
    if ok and type(mats) == "table" then
      for _, x in ipairs(mats) do if not tostring(x.k or ""):find("^ore:") then c1[#c1 + 1] = x.t end end
    end
  end
  T("1 «Всё для робота»:", "ok")
  for _, l in ipairs(c1) do T("   • " .. l) end
  T("2 «Готовые семена» — пустой: сюда робот кладёт готовые мешки.", "ok")
  T("3 «Мусор» — пустой: сорняки и лишнее. Освобождайте иногда.", "ok")
  if m.chests >= 4 then T("4 «Запас» — пустой: робот хранит семена для следующих шагов.", "ok")
  else T("4 «Запас» — по желанию: робот кладёт туда копию лучшего семени (страховка). Нет сундука — не страшно.", "dim") end
  if m.chests >= 5 then T("5 «Побочные семена» — пустой: если случайно вырос другой вид, робот его не выбрасывает, а кладёт сюда (список — кнопка ПОБОЧНЫЕ СЕМЕНА). Нет сундука 5 — кладёт в 4.", "ok") end
  H("7. РОБОТ ДЕЛАЕТ САМ")
  T("Ставит палки, делает кресты, убирает сорняки и траву (лопатка не нужна), вспахивает мотыгой испорченную пашню, собирает урожай, кладёт семена в сундук 2.")
  T("Перед работой робот ПРОВЕРИТ поле. Если что-то не так — на ПК будет «ЖДЁТ ПОЛЕ» и точный список.")
  return out
end

---------------------------------------------------------------- схема (рисунок поля)
F.COL = {
  bg = 0x101820, farm = 0x7A4F2A, farmT = 0xFFE0B0, water = 0x1E64C8, waterT = 0xFFFFFF, charger = 0xD4A017,
  chest = 0xA0522D, chestT = 0xFFFFFF, robot = 0x6A3D9A, text = 0xFFFFFF, dim = 0xA0A0A0, yel = 0xFFE066,
  ore = 0x8A8A8A, oreT = 0xFFD700, dirt = 0x5A3A1A, air = 0x202830, head = 0x1F4E79, grid = 0x2A3440,
}

-- g: объект с методами text(x, y, s, fg, bg), fill(x, y, w, h, bg), len(s). Область: x0..x0+W-1, y0..y0+H-1.
-- Рисует вид сверху (слева), подписи (справа) и разрез сбоку (снизу). info: { D, PL, target, plan }
function F.drawScheme(g, mode, x0, y0, W, H, info)
  local m = F.MODES[mode]
  if not m then return end
  info = info or {}
  local C = F.COL
  local N = m.N
  local wk = {}
  for _, w in ipairs(m.water) do wk[w[1] .. "," .. w[2]] = true end
  local zmin, zmax = 0, math.max(N - 1, m.chests, 4)
  for _, w in ipairs(m.water) do zmin = math.min(zmin, w[2]); zmax = math.max(zmax, w[2]) end
  local big = (W >= 120 and H >= 40)
  local ore = F.oreOf(info.D, info.PL, info.target, info.plan)
  local sideRows = 4 + (ore.main and 1 or 0)
  -- размер клетки: сколько влезет
  local leftW = big and math.floor(W * 0.62) or math.min(W - 34, 46)
  local cols = zmax - zmin + 1
  local rows = N + 1
  local availH = H - sideRows - 4
  local cw = math.max(2, math.min(big and 14 or 4, math.floor((leftW - 4) / cols)))
  local ch = math.max(1, math.min(big and math.max(2, math.floor(cw / 2)) or 2, math.floor(availH / rows)))
  local gx = x0 + 3                      -- левый край сетки (слева номера рядов)
  local gy = y0 + 1                      -- верх сетки (верхняя строка — подпись)
  g.text(x0, y0, big and "ВИД СВЕРХУ (робот смотрит ВВЕРХ ▲, на поле)" or "СВЕРХУ: ▲ робот", C.yel, C.bg)
  local function cellXY(x, z) return gx + (z - zmin) * cw, gy + (N - x) * ch end
  local function box(x, z, bg, label, fg)
    local px, py = cellXY(x, z)
    local hh = (ch >= 3) and ch - 1 or ch          -- крупные клетки — с просветом между рядами
    g.fill(px, py, cw - (cw > 2 and 1 or 0), hh, bg)
    if label then
      local lw = g.len(label)
      if lw > cw - (cw > 2 and 1 or 0) then label = cutU(label, 1); lw = 1 end
      g.text(px + math.floor((cw - (cw > 2 and 1 or 0) - lw) / 2), py + math.floor((hh - 1) / 2), label, fg or C.text, bg)
    end
  end
  -- номера рядов (вперёд от зарядки)
  for x = 0, N do
    local _, py = cellXY(x, zmin)
    g.text(x0, py + math.floor((((ch >= 3) and ch - 1 or ch) - 1) / 2), string.format("%2d", x), C.dim, C.bg)
  end
  -- клетки
  for x = 1, N do
    for z = zmin, zmax do
      if z >= 0 and z <= N - 1 then
        if wk[x .. "," .. z] then box(x, z, C.water, cw >= 6 and "ВОДА" or "В", C.waterT)
        else box(x, z, C.farm, cw >= 6 and "пашня" or "·", C.farmT) end
      elseif wk[x .. "," .. z] then box(x, z, C.water, cw >= 6 and "ВОДА" or "В", C.waterT)
      end
    end
  end
  -- ряд 0: зарядка и сундуки
  box(0, 0, C.charger, cw >= 6 and "Р ▲" or "Р", 0x000000)
  for i = 1, 5 do
    if i <= m.chests or i == 4 then
      local used = i <= m.chests
      box(0, i, used and C.chest or C.grid, tostring(i), used and C.chestT or C.dim)
    end
  end
  -- подписи справа
  local lx = big and (gx + cols * cw + 3) or (gx + cols * cw + 2)
  local lw = x0 + W - lx
  local ly = y0
  local function L(s, fg, bg)
    if ly >= y0 + H - sideRows - 1 then return end
    if g.len(s) > lw then s = cutU(s, lw) end
    g.text(lx, ly, s, fg or C.text, bg or C.bg); ly = ly + 1
  end
  L("ПОЛЕ " .. N .. "x" .. N .. ": " .. m.title, C.yel)
  if big then ly = ly + 1 end
  L("Р  зарядка, робот НАД ней ▲", C.charger)
  for i = 1, 5 do
    if i <= m.chests then L(i .. "  " .. F.CHEST_NAMES[i], 0xE0B080)
    elseif i == 4 then L("4  " .. F.CHEST_NAMES[4] .. " (по желанию)", C.dim) end
  end
  L("·  пашня (вспахать мотыгой)", C.farmT)
  L("В  вода на уровне пашни", 0x80B0FF)
  if big then ly = ly + 1 end
  if N >= 9 then L("Вода в центре поливает все", C.dim); L("клетки (до краёв 4 блока).", C.dim)
  else L("Вода слева: до всех клеток", C.dim); L("не больше 4 блоков.", C.dim) end
  if ore.main then L("Под пашней РУДА:", C.oreT); L(" " .. ore.main, C.oreT) end
  -- разрез сбоку (по первому ряду z=0, смотрим слева)
  local sy = y0 + H - sideRows - 1
  g.text(x0, sy, "РАЗРЕЗ СБОКУ (ряд с зарядкой):", C.yel, C.bg)
  local labW = big and 22 or 16
  local sw = big and 6 or 3
  local sx = x0 + labW
  local layers = {
    { "робот летает", function(x) return x == 0 and C.robot or C.air, x == 0 and "▲" or "" end },
    { "палки (робот)", function(x) if x == 0 then return C.charger, "Р" end return C.air, x <= N and "¦" or "" end },
    { "ПАШНЯ", function(x) if x == 0 then return C.dirt, "" end; if wk[x .. ",0"] then return C.water, "В" end; return C.farm, "·" end },
  }
  if ore.main then layers[#layers + 1] = { "РУДА", function(x) if x == 0 then return C.dirt, "" end return C.ore, "р" end } end
  layers[#layers + 1] = { "любой блок", function(x) return C.dirt, "" end }
  for i, ly2 in ipairs(layers) do
    local y = sy + i
    g.text(x0, y, ly2[1], (ly2[1] == "ПАШНЯ" or ly2[1] == "РУДА") and C.yel or C.dim, C.bg)
    for x = 0, N do
      local bg, t = ly2[2](x)
      local px = sx + x * sw
      if px + sw - 1 <= x0 + W - 1 then
        g.fill(px, y, sw - 1, 1, bg)
        if t ~= "" then g.text(px + math.floor((sw - 1 - g.len(t)) / 2), y, t, C.text, bg) end
      end
    end
  end
end

return F
