-- gd_lib.lua : общая библиотека (транспозеры, маршруты, опознание пчёл, лог, сохранение)
-- OpenComputers 1.7.x (MC 1.7.10) / OpenOS. Робот НЕ нужен: компьютер + транспозеры.
local component     = require("component")
local computer      = require("computer")
local serialization = require("serialization")
local filesystem    = require("filesystem")

local L = {}
L.dir = "/home/gd"
L.cfg = nil
L.tp  = {}      -- имя транспозера -> proxy
L.inv = {}      -- имя инвентаря -> {name, pts={{t,tp,side}}, size}
L.routes = {}   -- "A>B" -> список шагов

---------------------------------------------------------------- время/лог
function L.now() return os.time() / 72 end          -- реальные секунды при 20 TPS

local function logPath() return L.dir .. "/gd.log" end
function L.log(fmt, ...)
  local ok, msg = pcall(string.format, fmt, ...)
  if not ok then msg = tostring(fmt) end
  local line = string.format("[%7.0f] %s", L.now(), msg)
  print(line)
  local p = logPath()
  if filesystem.exists(p) and filesystem.size(p) > 60000 then
    filesystem.remove(p .. ".old"); filesystem.rename(p, p .. ".old")
  end
  local f = io.open(p, "a")
  if f then f:write(line .. "\n"); f:close() end
end
local warned = {}
function L.warn(key, interval, fmt, ...)
  local t = L.now()
  if warned[key] and t - warned[key] < interval then return end
  warned[key] = t
  L.log("!! " .. fmt, ...)
end

---------------------------------------------------------------- сохранение
function L.save(name, tbl)
  local tmp = L.dir .. "/" .. name .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  f:write(serialization.serialize(tbl)); f:close()
  local dst = L.dir .. "/" .. name
  if filesystem.exists(dst) then filesystem.remove(dst) end
  filesystem.rename(tmp, dst)
  return true
end
function L.load(name)
  local f = io.open(L.dir .. "/" .. name, "r")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  local ok, t = pcall(serialization.unserialize, s)
  if ok and type(t) == "table" then return t end
  return nil
end

---------------------------------------------------------------- компоненты и инвентари
function L.init(cfg)
  L.cfg = cfg
  if not filesystem.exists(L.dir) then filesystem.makeDirectory(L.dir) end
  for name, addr in pairs(cfg.transposers) do
    local full = component.get(addr)          -- можно писать первые 3-8 символов адреса
    if not full then error("Транспозер " .. name .. " (" .. addr .. ") не найден. Запусти gendustry_test") end
    if component.type(full) ~= "transposer" then error("Компонент " .. addr .. " - не транспозер") end
    L.tp[name] = component.proxy(full)
  end
  for name, pts in pairs(cfg.inv) do
    local e = { name = name, pts = {} }
    for _, p in ipairs(pts) do
      local tp = L.tp[p[1]]
      if not tp then error("Инвентарь " .. name .. ": нет транспозера " .. tostring(p[1])) end
      local size = tp.getInventorySize(p[2])
      if not size then error("Инвентарь " .. name .. ": на стороне " .. p[2] .. " транспозера " .. p[1] .. " ничего нет") end
      e.size = size
      e.pts[#e.pts + 1] = { t = p[1], tp = tp, side = p[2] }
    end
    L.inv[name] = e
  end
  L.routes = {}
end

local function isBuffer(name) return L.cfg.buffers and L.cfg.buffers[name] end

-- маршрут A -> B: список шагов {tp, fs, ts, to}. Промежуточные узлы - только буферные сундуки.
function L.route(a, b)
  local key = a .. ">" .. b
  if L.routes[key] then return L.routes[key] end
  local prev, queue, seen = {}, { a }, { [a] = true }
  local found = false
  while #queue > 0 and not found do
    local cur = table.remove(queue, 1)
    local ci = L.inv[cur]
    for _, cp in ipairs(ci.pts) do
      for nname, ni in pairs(L.inv) do
        if not seen[nname] then
          for _, np in ipairs(ni.pts) do
            if np.t == cp.t and np.side ~= cp.side then
              if nname == b or isBuffer(nname) then
                seen[nname] = true
                prev[nname] = { from = cur, tp = cp.tp, fs = cp.side, ts = np.side }
                queue[#queue + 1] = nname
                if nname == b then found = true end
              end
              break
            end
          end
        end
      end
    end
  end
  if not found then error("Нет пути от " .. a .. " до " .. b .. " (проверь cfg.inv и cfg.buffers)") end
  local steps, n = {}, b
  while n ~= a do
    local p = prev[n]
    table.insert(steps, 1, { tp = p.tp, fs = p.fs, ts = p.ts, to = n })
    n = p.from
  end
  L.routes[key] = steps
  return steps
end

---------------------------------------------------------------- чтение слотов
-- st(inv, slot) - стек или nil (через первую точку доступа)
function L.st(inv, slot)
  local e = L.inv[inv]
  return e.pts[1].tp.getStackInSlot(e.pts[1].side, slot)
end
-- scan(inv[, from, to]) -> массив {slot, stack} только непустых. Каждые 16 слотов - пауза (yield).
function L.scan(inv, from, to)
  local e = L.inv[inv]
  local tp, side = e.pts[1].tp, e.pts[1].side
  local res = {}
  from = from or 1; to = to or e.size
  if from == 1 and to == e.size and tp.getAllStacks and L.cfg.useGetAllStacks ~= false then
    local ok, it = pcall(tp.getAllStacks, side)
    if ok and it then
      local okAll, all = pcall(function() return it.getAll() end)
      if okAll and type(all) == "table" then
        for i = 0, e.size do               -- getAll() нумерует с 0 (OC 1.7) - проверяем оба варианта
          local s = all[i]
          if type(s) == "table" and s.name then res[#res + 1] = { slot = (all[0] ~= nil) and (i + 1) or i, stack = s } end
        end
        return res
      end
    end
  end
  for s = from, to do
    local stack = tp.getStackInSlot(side, s)
    if stack then res[#res + 1] = { slot = s, stack = stack } end
    if s % 16 == 0 then os.sleep(0) end
  end
  return res
end
function L.freeSlot(inv)
  local e = L.inv[inv]
  local tp, side = e.pts[1].tp, e.pts[1].side
  for s = 1, e.size do
    if not tp.getStackInSlot(side, s) then return s end
    if s % 16 == 0 then os.sleep(0) end
  end
  return nil
end
function L.fill(inv)  -- доля занятых слотов 0..1
  return #L.scan(inv) / L.inv[inv].size
end
function L.tank(inv)  -- сколько мВ жидкости в машине (nil, если API нет)
  local e = L.inv[inv]
  if not e.pts[1].tp.getTankLevel then return nil end
  local ok, v = pcall(e.pts[1].tp.getTankLevel, e.pts[1].side)
  if ok and type(v) == "number" then return v end
  return nil
end

---------------------------------------------------------------- перемещение
-- move(src, srcSlot, dst, count[, dstSlot]) -> сколько дошло до dst
function L.move(src, srcSlot, dst, count, dstSlot)
  local steps = L.route(src, dst)
  local cur = srcSlot
  for i, h in ipairs(steps) do
    local last = (i == #steps)
    local sink = dstSlot
    if not last then
      sink = L.freeSlot(h.to)
      if not sink then L.warn("buf" .. h.to, 60, "Буфер %s забит", h.to); return 0 end
    end
    local n
    if sink then n = h.tp.transferItem(h.fs, h.ts, count, cur, sink)
    else n = h.tp.transferItem(h.fs, h.ts, count, cur) end
    n = n or 0
    if n <= 0 then
      if i > 1 then L.warn("stuck" .. h.to, 60, "Предмет застрял в буфере %s (уйдёт в склад при следующем проходе)", steps[i - 1].to) end
      return 0
    end
    count = n; cur = sink
  end
  return count
end
-- положить в первый из списка инвентарей, где есть место
function L.store(src, slot, count, list)
  for _, dst in ipairs(list) do
    local n = L.move(src, slot, dst, count)
    if n > 0 then return n, dst end
  end
  return 0
end

---------------------------------------------------------------- опознание
L.names = {}   -- "forest" / "лесная" -> uid  (заполняется L.setData)
function L.setData(D)
  L.D = D
  for uid, s in pairs(D.species) do
    if s.en then L.names[s.en:lower()] = uid end
    if s.ru then L.names[s.ru:lower()] = uid end
  end
end
local function uidFromLabel(label)
  if type(label) ~= "string" then return nil end
  local l = label:lower()
  for _, w in ipairs({ " princess", " drone", " queen", " принцесса", " трутень", " матка", " королева" }) do
    l = l:gsub(w, "")
  end
  return L.names[l]
end
-- ident(stack) -> {kind, uid, natural, size, label}
function L.ident(st)
  if not st then return nil end
  local name = tostring(st.name or "")
  local r = { kind = "other", size = st.size or 1, label = st.label, name = name }
  if name:find("beePrincess") then r.kind = "princess"
  elseif name:find("beeDrone") then r.kind = "drone"
  elseif name:find("beeQueen") then r.kind = "queen"
  elseif name:find("Labware") then r.kind = "labware"
  elseif name:find("Waste") then r.kind = "waste"
  elseif name:find("GeneTemplate") then r.kind = "template" end
  if r.kind == "princess" or r.kind == "drone" or r.kind == "queen" then
    local ind = st.individual
    if type(ind) == "table" and type(ind.ident) == "string" then
      r.uid = ind.ident; r.natural = ind.isNatural; r.analyzed = ind.isAnalyzed
    else
      r.uid = uidFromLabel(st.label)
    end
    if not r.uid then L.warn("unk" .. tostring(st.label), 600, "Не опознана пчела: %s", tostring(st.label)) end
  end
  return r
end
function L.isBee(r) return r and (r.kind == "princess" or r.kind == "drone" or r.kind == "queen") end

---------------------------------------------------------------- климат
-- может ли пчела вида uid работать в пасеке ap (cfg.apiaries[i])? imprinted - прошла импринтер
function L.canHouse(ap, uid, imprinted)
  local s = L.D.species[uid]
  if not s then s = { t = 3, h = 1, td = 0, tu = 0, hd = 0, hu = 0, f = "flowers", c = false, r = false } end
  local T = (imprinted and L.cfg.template) or {}
  local td, tu = T.td or s.td, T.tu or s.tu
  local hd, hu = T.hd or s.hd, T.hu or s.hu
  if ap.t < s.t - td or ap.t > s.t + tu then return false, "температура" end
  if ap.h < s.h - hd or ap.h > s.h + hu then return false, "влажность" end
  local fl = T.f or s.f
  local flowers = ap.flowers or L.cfg.garden
  local okf = false
  for _, f in ipairs(flowers) do if f == fl then okf = true break end end
  if not okf then return false, "цветы " .. fl end
  local cave = (T.c ~= nil) and T.c or s.c
  local fly = (T.r ~= nil) and T.r or s.r
  if not ap.sky and not cave then return false, "нет неба" end
  if not ap.rainproof and not fly and L.cfg.strictRain then return false, "дождь" end
  return true
end

return L
