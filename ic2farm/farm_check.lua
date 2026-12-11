-- farm_check.lua : ПРОВЕРКА ПОЛЯ роботом (ic2farm). Поле готовит игрок — робот ничего не копает, только смотрит.
-- OpenComputers 1.7.10, Lua 5.2. Робот летает на высоте пути h=2 (пашня h=0, палки h=1).
-- Что проверяется на каждой клетке:
--   * на месте палки (h=1) пусто / палка / растение; трава и цветы срезаются, другой блок — «уберите блок»;
--   * пашня: палка для культур ставится ТОЛЬКО на пашню — если встала, пашня точно есть.
--     Не встала — геоанализатор смотрит столбик под роботом: яма / вода / невспаханная земля / камень;
--   * руда под пашней (если нужна культуре): твёрдость блока на 1–2 ниже пашни (руда ≈3, земля 0.5, камень 1.5);
-- Вода: робот пролетает над клеткой воды и смотрит её столбик (твёрдость жидкости 100).
-- Небо: geolyzer.canSeeSky() — если неба нет, только предупреждение (нужен свет 9+).
local C = {}
C.VERSION = "1.3.0"

-- столбик геоанализатора scan(0,0): 64 значения, y = -32..31 относительно робота. Робот на h=2:
-- h=1 → -1 (индекс 32), h=0 (пашня) → -2 (31), h=-1 → -3 (30), h=-2 → -4 (29)
local IDX = { [1] = 32, [0] = 31, [-1] = 30, [-2] = 29 }
C.IDX = IDX

local function column(A)
  if not A.geo or not A.geo.scan then return nil end
  for _ = 1, 3 do
    local ok, t = pcall(A.geo.scan, 0, 0)
    if ok and type(t) == "table" and t[IDX[0]] ~= nil then return t end
  end
  return nil
end
C.column = column

-- что лежит на уровне пашни по твёрдости
function C.groundKind(hd)
  hd = tonumber(hd)
  if not hd then return "unknown" end
  if hd < 0.2 then return "hole" end
  if hd >= 50 then return "fluid" end
  if hd <= 0.75 then return "soil" end      -- земля 0.5, дёрн 0.6, пашня 0.6, песок 0.5, гравий 0.6
  return "solid"
end
local GROUND_TEXT = {
  hole = "нет пашни — там яма (пусто). Положите землю и вспашите мотыгой",
  fluid = "вместо пашни вода/жидкость. Поставьте землю и вспашите",
  soil = "земля не вспахана (или это не земля). Вспашите мотыгой",
  solid = "вместо пашни камень или другой блок. Поставьте землю и вспашите",
  unknown = "нет пашни (палка не ставится). Вспашите землю мотыгой",
}
C.GROUND_TEXT = GROUND_TEXT

local SOFT = { "tallgrass", "flower", "double_plant", "deadbush", "sapling", "snow_layer", "vine", "fern", "mushroom", "reeds", "web" }
function C.isSoft(name)
  local n = tostring(name or ""):lower()
  for _, k in ipairs(SOFT) do if n:find(k, 1, true) then return true end end
  return false
end

local function key(x, z) return x .. "," .. z end

-- A: { go(x,z), scan() -> {kind=air|stick|crop|weed|other|unknown, block}, placeStick() -> ok, hasStick() -> bool,
--      till() (не обязательно), clear() (срезать траву), geo = геоанализатор, log, sleep, checkStop (не обязательно) }
-- spec: { cells = { {x,z,key}... }, water = { {x,z}... }, ore = "Железная руда" (или nil), sky = true }
-- Ответ: { ok, problems = { {key,x,z,t}... }, warns = {...}, good = { [key]=true } }
function C.run(A, spec)
  local res = { ok = true, problems = {}, warns = {}, good = {} }
  local function bad(x, z, text, kind)
    res.ok = false
    res.problems[#res.problems + 1] = { key = key(x, z), x = x, z = z, t = "Клетка " .. key(x, z) .. ": " .. text, k = kind or "farm" }
  end
  local skyChecked, noSky = 0, 0
  for _, c in ipairs(spec.cells or {}) do
    if A.checkStop then A.checkStop() end
    A.go(c.x, c.z)
    local s = A.scan()
    local tries = 0
    while s.kind == "unknown" and tries < 3 do tries = tries + 1; if A.sleep then A.sleep(1) end; s = A.scan() end
    if s.kind == "other" and C.isSoft(s.block) and A.clear then A.clear(); s = A.scan() end
    local farmOk = false
    if s.kind == "unknown" then
      bad(c.x, c.z, "геоанализатор не ответил", "geo")
    elseif s.kind == "crop" or s.kind == "weed" or s.kind == "stick" then
      farmOk = true                       -- палка/растение стоит — под ним пашня
    elseif s.kind == "air" then
      if not A.hasStick() then
        bad(c.x, c.z, "нечем проверить — у робота нет палок для культур", "sticks")
      else
        local ok = A.placeStick()
        if not ok and A.till then
          -- у робота есть мотыга: вспахать сверху (через пустую клетку палки) и поставить палку
          local col = column(A)
          if col and C.groundKind(col[IDX[0]]) == "soil" then A.till(); ok = A.placeStick() end
        end
        if ok then farmOk = true
        else
          local col = column(A)
          bad(c.x, c.z, GROUND_TEXT[C.groundKind(col and col[IDX[0]])], "farm")
        end
      end
    else
      bad(c.x, c.z, "над пашней мешает блок " .. tostring(s.block or "?") .. " — уберите его", "block")
    end
    if farmOk then
      res.good[key(c.x, c.z)] = true
      if spec.ore then
        local col = column(A)
        if col then
          local a, b = tonumber(col[IDX[-1]]) or 0, tonumber(col[IDX[-2]]) or 0
          if math.max(a, b) < 2 then
            res.good[key(c.x, c.z)] = nil
            bad(c.x, c.z, "под пашней нет руды (" .. tostring(spec.ore) .. "). Положите её на 1 блок ниже пашни", "ore")
          end
        end
      end
    end
    if spec.sky ~= false and A.geo and A.geo.canSeeSky and skyChecked < 3 then
      skyChecked = skyChecked + 1
      local ok, v = pcall(A.geo.canSeeSky)
      if ok and v == false then noSky = noSky + 1 end
    end
  end
  -- вода: 1.3.0 — НЕ проверяется (робот с высоты пути не всегда видит воду и писал «нет воды», когда она есть).
  -- Воду ставит игрок по схеме на ПК. Старую проверку можно включить только явно: spec.checkWater = true.
  for _, w in ipairs(spec.checkWater and spec.water or {}) do
    if A.checkStop then A.checkStop() end
    A.go(w[1], w[2])
    local s = A.scan()
    if s.kind == "air" then
      local col = column(A)
      local g = col and C.groundKind(col[IDX[0]])
      if g and g ~= "fluid" then
        res.ok = false
        res.problems[#res.problems + 1] = { key = key(w[1], w[2]), x = w[1], z = w[2], k = "water",
          t = "Вода " .. key(w[1], w[2]) .. ": нет воды на уровне пашни. Налейте 1 блок воды (ведро)" }
      elseif not g then
        res.warns[#res.warns + 1] = "Не удалось проверить воду в " .. key(w[1], w[2])
      end
    elseif s.kind == "other" and tostring(s.block or ""):lower():find("water") then
      -- вода поднялась до уровня палок — тоже поливает, но лучше на уровне пашни
      res.warns[#res.warns + 1] = "Вода " .. key(w[1], w[2]) .. " выше пашни — опустите на уровень пашни"
    elseif s.kind ~= "unknown" then
      -- над водой стоит блок (плита, кувшинка) — под ним не проверить, считаем, что вода есть
      res.warns[#res.warns + 1] = "Над водой " .. key(w[1], w[2]) .. " блок — воду не проверить, надеюсь она есть"
    end
  end
  if noSky > 0 then
    res.warns[#res.warns + 1] = "Над полем нет открытого неба: нужен свет 9+ (лампы/факелы рядом), иначе не растёт"
  end
  return res
end

return C
