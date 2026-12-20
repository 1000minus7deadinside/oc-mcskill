-- ae_lib.lua : библиотека монитора МЭ-сети. МЭ-компонент, кэш, форматирование,
-- конфиг, журнал, заказы крафта и диагностика зависаний.
local component = require("component")
local computer = require("computer")
local unicode = require("unicode")
local fs = require("filesystem")

local L = {}
L.VERSION = "2.0.2"
L.DIR = "/home/ae/"
L.CONF = L.DIR .. "ae_conf.lua"
L.SCAN_MEM_MIN = 192 * 1024

---------------------------------------------------------------- текст и числа
function L.ulen(s) return unicode.len(tostring(s or "")) end
function L.usub(s, i, j) return unicode.sub(tostring(s or ""), i, j) end
function L.lower(s) return unicode.lower(tostring(s or "")) end
function L.fit(s, w)                       -- обрезать / дополнить пробелами до w символов
  s = tostring(s or ""); if w <= 0 then return "" end
  local n = unicode.len(s)
  if n > w then return unicode.sub(s, 1, w - 1) .. "~" end
  return s .. string.rep(" ", w - n)
end
function L.rfit(s, w)                      -- выровнять вправо
  s = tostring(s or ""); local n = unicode.len(s)
  if n >= w then return unicode.sub(s, 1, w) end
  return string.rep(" ", w - n) .. s
end
function L.num(n, mode)
  n = tonumber(n) or 0
  mode = mode or "dot"
  local neg = n < 0; if neg then n = -n end
  local s
  if mode == "short" then
    if n >= 1e9 then s = string.format("%.2fG", n / 1e9)
    elseif n >= 1e6 then s = string.format("%.2fM", n / 1e6)
    elseif n >= 1e4 then s = string.format("%.1fK", n / 1e3)
    else s = string.format("%d", math.floor(n)) end
  else
    s = string.format("%.0f", math.floor(n))
    if mode == "plain" then
      -- без разделителей
    elseif mode == "space" then
      s = (s:reverse():gsub("(%d%d%d)", "%1 ")):reverse()
      s = (s:gsub("^ ", ""))
    else
      -- "dot" и любое неизвестное значение: 1.000, 10.000, 1.250.000
      s = (s:reverse():gsub("(%d%d%d)", "%1.")):reverse()
      s = (s:gsub("^%.", ""))
    end
  end
  return (neg and "-" or "") .. s
end
function L.dur(sec)                        -- 75 -> 1:15, 3700 -> 1ч01м
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  if sec >= 3600 then return string.format("%dч%02dм", math.floor(sec / 3600), math.floor((sec % 3600) / 60)) end
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end
function L.wrap(s, w, ind)                -- перенос по словам (пробелы внутри строки сохраняются)
  s = tostring(s); ind = ind or ""
  local out, line = {}, ""
  for sp, word in s:gmatch("(%s*)(%S+)") do
    local cand = line .. sp .. word
    if unicode.len(cand) <= w or line == "" then line = cand
    else out[#out + 1] = line; line = ind .. word end
    while unicode.len(line) > w do out[#out + 1] = unicode.sub(line, 1, w); line = ind .. unicode.sub(line, w + 1) end
  end
  if line ~= "" or #out == 0 then out[#out + 1] = line end
  return out
end
function L.bytes(n)                        -- 65536 -> 64K
  n = tonumber(n) or 0
  if n >= 1048576 then return string.format("%gM", math.floor(n / 104857.6) / 10) end
  if n >= 1024 then return string.format("%gK", math.floor(n / 102.4) / 10) end
  return tostring(math.floor(n))
end
function L.clock(tz)                       -- ЧЧ:ММ реального времени
  local s = L.now(tz); return s:match("(%d+:%d+):%d+$") or s
end
function L.split(s)                        -- разбить строку по пробелам, "в кавычках" = одно слово
  local t, i = {}, 1
  s = tostring(s or "")
  while i <= #s do
    local c = s:sub(i, i)
    if c == " " then i = i + 1
    elseif c == '"' then
      local j = s:find('"', i + 1, true) or (#s + 1)
      t[#t + 1] = s:sub(i + 1, j - 1); i = j + 1
    else
      local j = s:find(" ", i, true) or (#s + 1)
      t[#t + 1] = s:sub(i, j - 1); i = j
    end
  end
  return t
end

---------------------------------------------------------------- предметы
function L.key(name, damage) return tostring(name) .. "@" .. (damage == nil and "*" or tostring(damage)) end
-- "minecraft:cobblestone" | "minecraft:wool:14" | "minecraft:wool@14" | "fluid:water"
function L.parseId(s)
  s = tostring(s or "")
  local fl = s:match("^fluid:(.+)$"); if fl then return { name = fl, fluid = true } end
  local n, d = s:match("^(.+)@(%d+)$")
  if n then return { name = n, damage = tonumber(d) } end
  n, d = s:match("^(.+:.+):(%d+)$")
  if n then return { name = n, damage = tonumber(d) } end
  if s:find(":", 1, true) then return { name = s, damage = 0 } end
  return nil
end
function L.idStr(it)
  if it.fluid then return "fluid:" .. it.name end
  return it.name .. (it.damage and (":" .. it.damage) or "")
end

---------------------------------------------------------------- сериализация конфига (без load байткода)
local function ser(v, ind, out)
  local t = type(v)
  if t == "string" then out[#out + 1] = string.format("%q", v)
  elseif t == "number" then
    if v == math.floor(v) and math.abs(v) < 2^53 then out[#out + 1] = string.format("%d", v) else out[#out + 1] = tostring(v) end
  elseif t == "boolean" then out[#out + 1] = tostring(v)
  elseif t == "table" then
    local keys, arr = {}, #v
    for k in pairs(v) do
      if not (type(k) == "number" and k >= 1 and k <= arr and k == math.floor(k)) then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    out[#out + 1] = "{\n"
    local pad = string.rep("  ", ind + 1)
    for i = 1, arr do out[#out + 1] = pad; ser(v[i], ind + 1, out); out[#out + 1] = ",\n" end
    for _, k in ipairs(keys) do
      local kv = v[k]
      if type(kv) ~= "function" and type(kv) ~= "userdata" and type(k) ~= "table" then
        out[#out + 1] = pad
        if type(k) == "string" and k:match("^[%a_][%w_]*$") then out[#out + 1] = k .. " = "
        else out[#out + 1] = "["; ser(k, 0, out); out[#out + 1] = "] = " end
        ser(kv, ind + 1, out); out[#out + 1] = ",\n"
      end
    end
    out[#out + 1] = string.rep("  ", ind) .. "}"
  else out[#out + 1] = "nil" end
end
function L.serialize(v) local o = {}; ser(v, 0, o); return table.concat(o) end
function L.readFile(p)
  local f = io.open(p, "r"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end
function L.loadTable(p)                    -- только текст, пустое окружение
  local s = L.readFile(p); if not s then return nil, "нет файла" end
  local fn, err = load(s, "=" .. p, "t", {})
  if not fn then return nil, err end
  local ok, t = pcall(fn)
  if not ok or type(t) ~= "table" then return nil, tostring(t) end
  return t
end
function L.deepcopy(t)
  if type(t) ~= "table" then return t end
  local r = {}; for k, v in pairs(t) do r[k] = L.deepcopy(v) end; return r
end
local MERGE = { alarm = true, auto = true, log = true, theme = true, books = true, robots = true, hud = true }
function L.themeV2()
  local paths = { L.DIR .. "ae_cfg.lua", "ae_cfg.lua", "ae2/ae_cfg.lua" }
  for _, p in ipairs(paths) do
    local f = io.open(p, "r")
    if f then
      f:close()
      local def = dofile(p)
      return L.deepcopy(def.theme)
    end
  end
  error("нет ae_cfg.lua для темы v2")
end
function L.migrateTheme(cfg)
  cfg.theme = cfg.theme or {}
  local bg = tonumber(cfg.theme.bg)
  if bg == nil or bg == 0 then
    cfg.theme = L.themeV2()
  else
    local v2 = L.themeV2()
    for k, v in pairs(v2) do
      if cfg.theme[k] == nil then cfg.theme[k] = v end
    end
  end
  cfg.themeVersion = 2
  return cfg
end
function L.loadConf()
  local def = dofile(L.DIR .. "ae_cfg.lua")
  local user, err = L.loadTable(L.CONF)
  if not user then
    def.themeVersion = def.themeVersion or 2
    return def, (err ~= "нет файла") and err or nil
  end
  local userTV = tonumber(user.themeVersion) or 0
  for k, v in pairs(user) do
    if MERGE[k] and type(v) == "table" and type(def[k]) == "table" then
      for k2, v2 in pairs(v) do def[k][k2] = v2 end
    else def[k] = v end
  end
  if userTV < 2 then L.migrateTheme(def) end
  def.themeVersion = def.themeVersion or 2
  return def
end
function L.saveConf(cfg)
  local tmp = L.CONF .. ".tmp"
  local f, err = io.open(tmp, "w"); if not f then return false, err end
  f:write("-- ae_conf.lua : твои настройки монитора МЭ (пишется программой, можно править руками)\nreturn ")
  f:write(L.serialize(cfg)); f:write("\n"); f:close()
  if fs.exists(L.CONF) then fs.remove(L.CONF) end
  return fs.rename(tmp, L.CONF)
end

---------------------------------------------------------------- реальное время (по времени файла)
local rt = { base = nil, up = 0 }
function L.syncClock()
  local p = "/tmp/.ae_clock"
  local f = io.open(p, "w")
  if f then f:write("t"); f:close()
    local ms = fs.lastModified(p)
    if ms and ms > 0 then rt.base = ms / 1000; rt.up = computer.uptime() end
  end
end
function L.now(tz)                          -- строка «ДД.ММ ЧЧ:ММ:СС» реального времени
  if not rt.base or computer.uptime() - rt.up > 600 then L.syncClock() end
  if not rt.base then return string.format("t+%d", math.floor(computer.uptime())) end
  local t = rt.base + (computer.uptime() - rt.up) + (tz or 0) * 3600
  return os.date("!%d.%m %H:%M:%S", math.floor(t))
end

---------------------------------------------------------------- журнал
L.ring = {}
function L.log(cfg, kind, msg)
  local line = L.now(cfg.tz) .. " [" .. kind .. "] " .. tostring(msg)
  table.insert(L.ring, 1, { t = computer.uptime(), kind = kind, s = line })
  while #L.ring > 60 do table.remove(L.ring) end
  local p = cfg.log and cfg.log.file
  if p then
    if fs.exists(p) and fs.size(p) > (cfg.log.max_kb or 32) * 1024 then
      local old = p .. ".old"; if fs.exists(old) then fs.remove(old) end; fs.rename(p, old)
    end
    local f = io.open(p, "a"); if f then f:write(line, "\n"); f:close() end
  end
end

---------------------------------------------------------------- МЭ-компонент
local ME = {}; ME.__index = ME
L.ME_TYPES = { "me_controller", "me_interface" }
function L.findME(addr)
  if addr then
    local t = component.type(addr)
    if t == "me_controller" or t == "me_interface" then return addr, t end
  end
  for _, kind in ipairs(L.ME_TYPES) do
    for a in component.list(kind, true) do return a, kind end
  end
  return nil
end
function L.listME()
  local out, seen = {}, {}
  for _, kind in ipairs(L.ME_TYPES) do
    for a in component.list(kind, true) do
      if not seen[a] then
        seen[a] = true
        out[#out + 1] = { addr = a, kind = kind }
      end
    end
  end
  table.sort(out, function(a, b) return a.addr < b.addr end)
  return out
end
function L.newME(addr)
  local a, kind = L.findME(addr)
  if not a then return nil, "нет компонента me_controller / me_interface" end
  local p = component.proxy(a)
  if not p then return nil, "proxy вернул nil" end
  local self = setmetatable({ addr = a, kind = kind, p = p, m = {}, calls = 0, errs = 0 }, ME)
  local ok, ms = pcall(component.methods, a)
  if ok and type(ms) == "table" then for k in pairs(ms) do self.m[k] = true end end
  if not self.m.getItemsInNetwork then return nil, "у компонента нет getItemsInNetwork (это не МЭ-контроллер / блок МЭ-интерфейса)" end
  return self
end
function ME:alive() return component.type(self.addr) ~= nil end
function ME:has(m) return self.m[m] == true end
function ME:pcall(m, ...)                  -- true, результаты... | false, ошибка
  if not self.m[m] then return false, "нет метода " .. m end
  local f = self.p[m]
  if not f then return false, "нет метода " .. m end
  self.calls = self.calls + 1
  local r = table.pack(pcall(f, ...))
  if not r[1] then self.errs = self.errs + 1; return false, tostring(r[2]) end
  return true, table.unpack(r, 2, r.n)
end
local function len(t) return t and (t.n or #t) or 0 end
L.len = len
-- количество одного предмета: n, craftable, label
function ME:count(it, fluids)
  if it.fluid then
    if not fluids then return nil, "жидкости не прочитаны" end
    local f = fluids[it.name]; return f and f.amount or 0, false, f and f.label
  end
  if self.m.getItemInNetwork and it.damage ~= nil then   -- быстрый путь (форк GTNH)
    local ok, r = self:pcall("getItemInNetwork", it.name, it.damage)
    if ok then
      if type(r) == "table" then return r.size or 0, r.isCraftable, r.label end
      return 0, false, nil
    end
  end
  local filter = { name = it.name, damage = it.damage }
  local ok, list = self:pcall("getItemsInNetwork", filter)
  if not ok then return nil, list end
  local n, craft, label = 0, false, nil
  for i = 1, len(list) do
    local s = list[i]
    if type(s) == "table" then n = n + (tonumber(s.size) or 0); craft = craft or (s.isCraftable == true); label = label or s.label end
  end
  return n, craft, label
end
function ME:craftable(it)                  -- первый объект-рецепт или nil
  local ok, list = self:pcall("getCraftables", { name = it.name, damage = it.damage })
  if not ok or type(list) ~= "table" then return nil, list end
  return list[1], len(list)
end
function ME:cpus()
  local ok, t = self:pcall("getCpus")
  if not ok then return nil, t end
  local out = {}
  for i = 1, len(t) do
    local c = t[i]
    if type(c) == "table" then
      local nm = (type(c.name) == "string" and c.name ~= "") and c.name or ("ЦП" .. i)
      out[#out + 1] = { i = i, name = nm, storage = tonumber(c.storage) or 0, cop = tonumber(c.coprocessors) or 0,
                        busy = c.busy == true, obj = c.cpu }
    end
  end
  return out
end
function ME:power()
  local p = { raw = {} }
  local map = { stored = "getStoredPower", max = "getMaxStoredPower", use = "getAvgPowerUsage",
                inj = "getAvgPowerInjection", idle = "getIdlePowerUsage" }
  for k, m in pairs(map) do
    if self.m[m] then
      local ok, v = self:pcall(m)
      if ok then
        p.raw[k] = v
        p[k] = tonumber(v)
      else
        p.raw[k] = v
      end
    else
      p.raw[k] = "нет метода"
    end
  end
  if self.m.isNetworkPowered then
    local ok, v = self:pcall("isNetworkPowered")
    if ok then
      p.raw.online = v
      if v == true or v == 1 then p.online = true
      elseif v == false or v == 0 then p.online = false
      else p.online = nil end
    else
      p.raw.online = v
    end
  else
    p.raw.online = "нет метода"
  end
  return p
end
function ME:responding()
  local ok, list = self:pcall("getItemsInNetwork", { name = "minecraft:stone", damage = 0 })
  return ok and type(list) == "table"
end
function L.freeMemory()
  local ok, n = pcall(computer.freeMemory)
  if ok then return tonumber(n) or 0 end
  return 0
end
function L.heavyScanOk(need)
  need = need or L.SCAN_MEM_MIN
  local free = L.freeMemory()
  if free > 0 and free < need then return false, free end
  return true, free
end
-- обойти сырой список МЭ и сразу отпустить его, не держа raw/NBT
function ME:foreachItem(maxTypes, fn)
  maxTypes = maxTypes or 4000
  local okMem, free = L.heavyScanOk()
  if not okMem then
    return nil, "мало ОЗУ (" .. math.floor((free or 0) / 1024) .. " КБ): полный скан сети пропущен"
  end
  local ok, list = self:pcall("getItemsInNetwork")
  if not ok then return nil, list end
  local n = len(list)
  local cap = math.min(n, maxTypes)
  for i = 1, cap do
    local s = list[i]
    list[i] = nil
    if type(s) == "table" then fn(s, i) end
    if i % 400 == 0 and os.sleep then os.sleep(0) end
  end
  for i = cap + 1, n do list[i] = nil end
  list = nil
  return n
end
-- полный список предметов: только name/damage/label/size/craft, без raw и NBT
function ME:listItems(maxTypes)
  maxTypes = maxTypes or 4000
  local out, total = {}, 0
  local n, err = self:foreachItem(maxTypes, function(s)
    if s.name then
      local sz = tonumber(s.size) or 0
      total = total + sz
      out[#out + 1] = {
        name = s.name, damage = s.damage, label = s.label or s.name, size = sz,
        craft = s.isCraftable == true,
      }
    end
  end)
  if not n then return nil, err end
  table.sort(out, function(a, b)
    local la, lb = L.lower(a.label or a.name), L.lower(b.label or b.name)
    if la ~= lb then return la < lb end
    return (a.damage or 0) < (b.damage or 0)
  end)
  return out, n, total
end
function ME:listCraftables(maxN)
  maxN = maxN or 2000
  local okMem, free = L.heavyScanOk()
  if not okMem then
    return nil, "мало ОЗУ (" .. math.floor((free or 0) / 1024) .. " КБ): скан шаблонов пропущен"
  end
  local ok, list = self:pcall("getCraftables")
  if not ok then return nil, list end
  local n = len(list)
  local out = {}
  for i = 1, math.min(n, maxN) do
    local cr = list[i]
    local stack
    if type(cr) == "table" then
      local gs = rawget(cr, "getItemStack") or cr.getItemStack
      if gs then
        local ok2, st = pcall(gs)
        if ok2 then stack = st end
      end
    end
    if type(stack) == "table" and stack.name then
      out[#out + 1] = {
        name = stack.name, damage = stack.damage, label = stack.label or stack.name,
        size = tonumber(stack.size) or 0, craft = true,
      }
    end
    if i % 200 == 0 and os.sleep then os.sleep(0) end
  end
  list = nil
  table.sort(out, function(a, b) return L.lower(a.label or a.name) < L.lower(b.label or b.name) end)
  return out, n
end
function ME:fluids()
  local ok, t = self:pcall("getFluidsInNetwork")
  if not ok then return nil, t end
  local out, list = {}, {}
  for i = 1, len(t) do
    local f = t[i]
    if type(f) == "table" and f.name then
      local e = out[f.name]
      if e then e.amount = e.amount + (tonumber(f.amount) or 0)
      else e = { name = f.name, label = f.label or f.name, amount = tonumber(f.amount) or 0 }; out[f.name] = e; list[#list + 1] = e end
    end
  end
  table.sort(list, function(a, b) return a.amount > b.amount end)
  return out, list
end
-- полный скан: сводка + топ + (опционально) поиск. Большой список сразу отпускаем.
function ME:scan(o)
  o = o or {}
  local free0 = computer.freeMemory()
  local ok, list = self:pcall("getItemsInNetwork")
  if not ok then return nil, list end
  local n = len(list)
  local res = { types = n, total = 0, craft = 0, top = {}, found = {}, t = computer.uptime(), mem = free0 }
  local topN, needle = o.top or 0, o.find and L.lower(o.find)
  local top, watch = res.top, o.watch
  if watch then res.counts = {} end
  for i = 1, n do
    local s = list[i]
    if type(s) == "table" then
      local sz = tonumber(s.size) or 0
      res.total = res.total + sz
      if s.isCraftable then res.craft = res.craft + 1 end
      if watch then                          -- счётчики за один проход (режим count_mode = scan)
        for _, k in ipairs({ tostring(s.name) .. "@" .. tostring(s.damage), tostring(s.name) .. "@*" }) do
          if watch[k] then
            local c = res.counts[k] or { n = 0, craft = false }
            c.n = c.n + sz; c.craft = c.craft or (s.isCraftable == true); c.label = c.label or s.label
            res.counts[k] = c
          end
        end
      end
      if topN > 0 and sz > 0 and (#top < topN or sz > top[#top].size) then
        local e = { name = s.name, damage = s.damage, label = s.label, size = sz }
        local j = #top + 1
        while j > 1 and top[j - 1].size < sz do top[j] = top[j - 1]; j = j - 1 end
        top[j] = e
        if #top > topN then top[#top] = nil end
      end
      if needle and #res.found < 40 then
        local lb = L.lower(s.label or "")
        if lb:find(needle, 1, true) or tostring(s.name):lower():find(needle, 1, true) then
          res.found[#res.found + 1] = { name = s.name, damage = s.damage, label = s.label, size = sz, craft = s.isCraftable }
        end
      end
    end
    if i % 500 == 0 and os.sleep then os.sleep(0) end   -- уступить время на очень больших сетях
  end
  list = nil
  return res
end

---------------------------------------------------------------- методы объекта процессора (форки OC с полем cpu)
local CPU_M = {
  active = { "activeItems", "getActiveItems" },
  pending = { "pendingItems", "getPendingItems" },
  stored = { "storedItems", "getStoredItems" },
  final = { "finalOutput", "getFinalOutput" },
  cancel = { "cancel" },
}
function L.cpuCall(obj, what)
  if type(obj) ~= "table" then return nil, "нет объекта" end
  for _, n in ipairs(CPU_M[what]) do
    local f = rawget(obj, n)
    if f then
      local ok, a, b = pcall(f)
      if ok then return true, a, b end
      return false, tostring(a)
    end
  end
  return nil, "нет метода"
end
local function sumList(t)
  local s, c = 0, 0
  if type(t) == "table" then for i = 1, len(t) do local x = t[i]; if type(x) == "table" then s = s + (tonumber(x.size) or 0); c = c + 1 end end end
  return s, c
end
L.sumList = sumList
-- подробности одного занятого процессора: {final=, active=, pending=, stored=, sig=, remaining=}
function L.cpuDetail(c)
  if not c.obj then return nil end
  local d = {}
  local ok, v = L.cpuCall(c.obj, "final"); if ok and type(v) == "table" then d.final = v end
  ok, v = L.cpuCall(c.obj, "active"); if ok then d.active = v end
  ok, v = L.cpuCall(c.obj, "pending"); if ok then d.pending = v end
  ok, v = L.cpuCall(c.obj, "stored"); if ok then d.stored = v end
  local a, an = sumList(d.active); local p, pn = sumList(d.pending); local s, sn = sumList(d.stored)
  d.remaining = a + p
  d.sig = a .. "/" .. an .. "/" .. p .. "/" .. pn .. "/" .. s .. "/" .. sn
  return d
end

-- полный список методов компонента с описаниями (component.doc), чтобы можно было прислать разработчику
function L.dumpMethods(addr)
  local out = {}
  local ok, ms = pcall(component.methods, addr)
  if not ok or type(ms) ~= "table" then return out, tostring(ms) end
  local names = {}
  for k in pairs(ms) do names[#names + 1] = k end
  table.sort(names)
  for _, k in ipairs(names) do
    local okd, doc = pcall(component.doc, addr, k)
    out[#out + 1] = k .. (ms[k] and "  [direct]" or "") .. "  —  " .. ((okd and doc) and tostring(doc) or "(нет описания)")
  end
  return out
end

---------------------------------------------------------------- тренды
function L.trendPush(st, t, v, window)
  st[#st + 1] = { t, v }
  while #st > 2 and st[1][1] < t - window do table.remove(st, 1) end
  while #st > 40 do table.remove(st, 1) end
end
function L.trend(st)                       -- изменение в минуту
  if #st < 2 then return nil end
  local a, b = st[1], st[#st]
  local dt = b[1] - a[1]; if dt < 20 then return nil end
  return (b[2] - a[2]) * 60 / dt
end

---------------------------------------------------------------- диагностика зависания
-- ctx: { me=, cfg=, power=, cpus=, counts= }; d: { pending=, active=, item=, amount=, remaining=, failed=, reason=, calc= }
function L.diagnose(ctx, d)
  local R, cfg, me = {}, ctx.cfg, ctx.me
  local fmt = cfg.fmt
  local p = ctx.power or {}
  local responding = ctx.meResponding
  if responding == nil and me and me.responding then responding = me:responding() end
  local ev = L.powerEval(p, { responding = responding, alarm = cfg.alarm })
  if ev.alarm then R[#R + 1] = ev.alarm end
  if d.calc then
    local free = 0
    for _, c in ipairs(ctx.cpus or {}) do if not c.busy then free = free + 1 end end
    if free == 0 then R[#R + 1] = "Нет свободного процессора крафта (все заняты)" end
    R[#R + 1] = "AE долго считает заказ (большое дерево крафта или нагрузка сервера)"
  end
  local seen = 0
  if type(d.pending) == "table" and len(d.pending) > 0 then
    for i = 1, len(d.pending) do
      local x = d.pending[i]
      if type(x) == "table" and (tonumber(x.size) or 0) > 0 and seen < 6 then
        local it = { name = x.name, damage = x.damage }
        local have = me:count(it) or 0
        if have <= 0 then
          local cr = me:craftable(it)
          local lb = x.label or x.name
          if cr then R[#R + 1] = "Ждёт подкрафт: " .. lb .. " ×" .. L.num(x.size, fmt) .. " (в сети 0)"
          else R[#R + 1] = "НЕ ХВАТАЕТ: " .. lb .. " ×" .. L.num(x.size, fmt) .. " — нет в сети и нет шаблона" end
          seen = seen + 1
        end
      end
    end
  end
  if type(d.active) == "table" and len(d.active) > 0 then
    local x = d.active[1]
    if type(x) == "table" then
      R[#R + 1] = "Отдано в машину и не вернулось: " .. (x.label or x.name or "?") .. " ×" .. L.num(x.size, fmt) ..
                  " — проверь машину/МЭ-интерфейс (нет энергии, забит выход, нет места)"
    end
  end
  if d.item and seen == 0 then
    local rec = cfg.recipes and cfg.recipes[L.key(d.item.name, d.item.damage)]
    if rec then
      local per = tonumber(rec.out) or 1
      local crafts = math.ceil((d.remaining or d.amount or 1) / per)
      for _, ing in ipairs(rec) do
        local need = (tonumber(ing.n) or 1) * crafts
        local have, _, lb = me:count(ing)
        have = have or 0
        if have < need then
          local cr = me:craftable(ing)
          R[#R + 1] = "НЕ ХВАТАЕТ: " .. (ing.label or lb or ing.name) .. ": есть " .. L.num(have, fmt) .. ", нужно " .. L.num(need, fmt) ..
                      (cr and " (есть шаблон, AE будет крафтить)" or " (и нет шаблона!)")
          seen = seen + 1
        end
      end
    end
  end
  if d.failed then
    R[#R + 1] = "AE отказал: " .. tostring(d.reason or "?") ..
                (seen == 0 and (d.pending == nil and " — точный список недоступен в этой версии OC; задай состав: recipe add" or "") or "")
  end
  if #R == 0 then
    R[#R + 1] = "Нет прогресса. Проверь: работают ли машины с шаблонами, есть ли у них энергия, не забиты ли МЭ-интерфейсы"
  end
  return R
end

---------------------------------------------------------------- энергия: без ложной тревоги
-- McSkill AE2 / me_interface часто отдаёт stored/max = 0, nil или false при живой сети.
-- Тревогу поднимаем только если методы реально поддерживаются (max > 0) и запас ниже порога,
-- либо сеть не отвечает и isNetworkPowered явно false. Сырые значения всегда можно показать.
function L.powerEval(p, o)
  o = o or {}
  p = p or {}
  local alarmCfg = o.alarm or {}
  local responding = o.responding == true
  local stored, maxv = tonumber(p.stored), tonumber(p.max)
  local online = p.online
  local supported = maxv ~= nil and maxv > 0 and stored ~= nil
  local pct = supported and (stored / maxv * 100) or nil
  local info = {
    stored = stored, max = maxv, online = online, supported = supported, pct = pct,
    responding = responding, raw = p.raw or {},
    use = tonumber(p.use), inj = tonumber(p.inj), idle = tonumber(p.idle),
  }
  local enabled = alarmCfg.power_enabled
  if enabled == nil then enabled = true end
  if enabled == false then
    info.status = "alarm_off"
    return info
  end
  if responding then
    if supported and pct < (tonumber(alarmCfg.power_pct) or 5) then
      info.alarm = "Мало энергии в МЭ: " .. math.floor(pct) .. "%"
      info.status = "low"
    else
      info.status = supported and "ok" or "unsupported"
    end
    return info
  end
  if online == false then
    info.alarm = "МЭ-сеть без питания"
    info.status = "offline"
    return info
  end
  if supported and pct < (tonumber(alarmCfg.power_pct) or 5) then
    info.alarm = "Мало энергии в МЭ: " .. math.floor(pct) .. "%"
    info.status = "low"
    return info
  end
  info.status = supported and "ok" or "unknown"
  return info
end

function L.powerLines(p, fmt)
  p = p or {}
  local raw = p.raw or {}
  local function rv(k, v)
    if v == nil then return tostring(raw[k] ~= nil and raw[k] or "nil") end
    return L.num(v, fmt or "dot")
  end
  return {
    "Запас: " .. rv("stored", p.stored) .. " / " .. rv("max", p.max) .. " AE",
    "Расход: " .. rv("use", p.use) .. " AE/т, подача: " .. rv("inj", p.inj) .. " AE/т",
    "isNetworkPowered: " .. tostring(raw.online ~= nil and raw.online or p.online),
    "сырые: stored=" .. tostring(raw.stored) .. " max=" .. tostring(raw.max) ..
      " online=" .. tostring(raw.online),
  }
end

---------------------------------------------------------------- фильтр списка
function L.matchQuery(it, q)
  if not q or q == "" then return true end
  q = L.lower(q)
  local lb = L.lower(it.label or "")
  local nm = tostring(it.name or ""):lower()
  if lb:find(q, 1, true) or nm:find(q, 1, true) then return true end
  if it.damage ~= nil and tostring(it.damage):find(q, 1, true) then return true end
  return false
end

function L.filterList(list, q)
  if not q or q == "" then return list or {} end
  local out = {}
  for _, it in ipairs(list or {}) do
    if L.matchQuery(it, q) then out[#out + 1] = it end
  end
  return out
end
function L.sizeIndex(list)
  local m = {}
  for _, x in ipairs(list or {}) do
    local k = L.key(x.name, x.damage)
    m[k] = (m[k] or 0) + (tonumber(x.size) or 0)
  end
  return m
end
-- виртуальный список: форматирует только видимые строки
function L.virtRows(src, fmtFn)
  src = src or {}
  return {
    n = #src,
    src = src,
    at = function(i)
      local it = src[i]
      if not it then return nil end
      return fmtFn(it, i)
    end,
  }
end

---------------------------------------------------------------- закрепления HUD
function L.pinKey(it)
  if it.fluid then return "fluid:" .. tostring(it.name) end
  return L.key(it.name, it.damage)
end
function L.findPin(pins, it)
  pins = pins or {}
  local k = L.pinKey(it)
  for i, p in ipairs(pins) do
    if L.pinKey(p) == k then return i, p end
  end
end
function L.togglePin(pins, it)
  pins = pins or {}
  local i = L.findPin(pins, it)
  if i then table.remove(pins, i); return false, pins end
  pins[#pins + 1] = {
    name = it.name, damage = it.damage, label = it.label or it.name,
    fluid = it.fluid and true or nil,
  }
  return true, pins
end

---------------------------------------------------------------- модули
function L.modDir() return L.DIR .. "modules/" end
function L.listModuleFiles()
  local dir = L.modDir()
  local out = {}
  if not fs.exists(dir) then return out end
  for name in fs.list(dir) do
    if name:sub(-4) == ".lua" then out[#out + 1] = name:sub(1, -5) end
  end
  table.sort(out)
  return out
end
function L.loadModule(name)
  local path = L.modDir() .. name .. ".lua"
  if not fs.exists(path) then return nil, "нет файла " .. path end
  local fn, err = loadfile(path)
  if not fn then return nil, err end
  local ok, mod = pcall(fn)
  if not ok then return nil, tostring(mod) end
  if type(mod) ~= "table" or not mod.id then return nil, "модуль должен вернуть таблицу с полем id" end
  return mod
end
function L.loadModules()
  local mods, errs = {}, {}
  for _, name in ipairs(L.listModuleFiles()) do
    local mod, err = L.loadModule(name)
    if mod then mods[#mods + 1] = mod
    else errs[#errs + 1] = name .. ": " .. tostring(err) end
  end
  table.sort(mods, function(a, b)
    local oa, ob = tonumber(a.order) or 100, tonumber(b.order) or 100
    if oa ~= ob then return oa < ob end
    return tostring(a.id) < tostring(b.id)
  end)
  return mods, errs
end

---------------------------------------------------------------- удаление программ на ПК
-- Сканируем только пользовательские каталоги. Системные пути OpenOS и файлы монитора МЭ
-- никогда не попадают в список и не удаляются.
local UNINST_SYS = {
  "/", "/bin", "/boot", "/dev", "/etc", "/lib", "/mnt", "/tmp", "/sbin", "/sys", "/proc",
  "/usr", "/usr/lib", "/usr/man", "/usr/misc", "/init.lua",
  "/home", "/home/ae", "/home/bin", "/home/.shrc", "/home/ae_conf.lua",
  "/usr/bin",
}
local UNINST_SYS_PREFIX = {
  "/bin", "/boot", "/dev", "/etc", "/lib", "/mnt", "/tmp", "/sbin", "/sys", "/proc",
  "/usr/lib", "/usr/man", "/usr/misc", "/home/ae",
}
local UNINST_AE2 = {
  ["/home/ae"] = true,
  ["/home/ae_conf.lua"] = true,
  ["/usr/bin/ae"] = true,
  ["/usr/bin/ae.lua"] = true,
  ["/usr/bin/ae_mod"] = true,
  ["/usr/bin/ae_mod.lua"] = true,
  ["/usr/bin/ae_test"] = true,
  ["/usr/bin/ae_test.lua"] = true,
  ["/home/bin/ae"] = true,
  ["/home/bin/ae.lua"] = true,
  ["/home/bin/ae_mod"] = true,
  ["/home/bin/ae_mod.lua"] = true,
  ["/home/bin/ae_test"] = true,
  ["/home/bin/ae_test.lua"] = true,
}
L.UNINST_ROOTS = { "/home", "/usr/bin", "/home/bin" }

function L.normPath(path)
  path = tostring(path or ""):gsub("\\", "/")
  if path:sub(1, 1) ~= "/" then path = "/" .. path end
  path = path:gsub("/+", "/")
  local parts = {}
  for seg in path:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 then table.remove(parts) end
    elseif seg ~= "." and seg ~= "" then
      parts[#parts + 1] = seg
    end
  end
  if #parts == 0 then return "/" end
  return "/" .. table.concat(parts, "/")
end

local function underPrefix(path, prefix)
  return path == prefix or path:sub(1, #prefix + 1) == prefix .. "/"
end

function L.isProtectedPath(path)
  path = L.normPath(path)
  if UNINST_AE2[path] then return true end
  if underPrefix(path, "/home/ae") then return true end
  for i = 1, #UNINST_SYS do
    if path == UNINST_SYS[i] then return true end
  end
  for i = 1, #UNINST_SYS_PREFIX do
    if underPrefix(path, UNINST_SYS_PREFIX[i]) then return true end
  end
  local underHome = underPrefix(path, "/home") and path ~= "/home"
  local underUsrBin = underPrefix(path, "/usr/bin") and path ~= "/usr/bin"
  if not underHome and not underUsrBin then return true end
  return false
end

function L.formatSize(n)
  n = math.floor(tonumber(n) or 0)
  if n < 0 then n = 0 end
  if n < 1024 then return tostring(n) .. " Б" end
  local kb = n / 1024
  if kb < 10 then return string.format("%.1f КБ", kb) end
  return tostring(math.floor(kb + 0.5)) .. " КБ"
end

local function fsOf(fsApi)
  return fsApi or fs
end

local function pathSize(fsApi, path, depth)
  depth = depth or 0
  if depth > 8 then return 0 end
  local okd, isDir = pcall(fsApi.isDirectory, path)
  if okd and isDir then
    local total, n = 0, 0
    local okl, iter = pcall(fsApi.list, path)
    if okl and iter then
      for name in iter do
        n = n + 1
        if n > 200 then break end
        name = tostring(name or ""):gsub("/+$", "")
        if name ~= "" and name ~= "." and name ~= ".." then
          total = total + pathSize(fsApi, L.normPath(path .. "/" .. name), depth + 1)
        end
        if n % 40 == 0 and os.sleep then os.sleep(0) end
      end
    end
    return total
  end
  local oks, sz = pcall(fsApi.size, path)
  if oks then return tonumber(sz) or 0 end
  return 0
end

local function addChildren(fsApi, dir, out, seen)
  if not fsApi.exists or not fsApi.exists(dir) then return end
  local okl, iter = pcall(fsApi.list, dir)
  if not okl or type(iter) ~= "function" then return end
  for name in iter do
    name = tostring(name or ""):gsub("/+$", "")
    if name ~= "" and name ~= "." and name ~= ".." then
      local path = L.normPath(dir .. "/" .. name)
      if not seen[path] and not L.isProtectedPath(path) then
        seen[path] = true
        local isDir = false
        local okd, d = pcall(fsApi.isDirectory, path)
        if okd then isDir = d and true or false end
        out[#out + 1] = {
          path = path,
          name = name,
          kind = isDir and "dir" or "file",
          size = pathSize(fsApi, path),
        }
      end
    end
  end
end

function L.listUserPrograms(fsApi)
  fsApi = fsOf(fsApi)
  local out, seen = {}, {}
  addChildren(fsApi, "/home", out, seen)
  addChildren(fsApi, "/usr/bin", out, seen)
  addChildren(fsApi, "/home/bin", out, seen)
  table.sort(out, function(a, b)
    if a.kind ~= b.kind then return a.kind == "dir" end
    return a.path < b.path
  end)
  return out
end

function L.uninstRowText(entry)
  if not entry then return "" end
  local tag = (entry.kind == "dir") and "[папка]" or "[файл]"
  return tag .. "  " .. tostring(entry.path) .. "  " .. L.formatSize(entry.size)
end

function L.uninstConfirmText(path)
  return "Точно удалить " .. tostring(path) .. "?"
end

function L.removeUserProgram(path, fsApi)
  fsApi = fsOf(fsApi)
  path = L.normPath(path)
  if L.isProtectedPath(path) then return false, "защищённый путь: " .. path end
  if not fsApi.exists(path) then return false, "нет такого пути" end
  local ok, err = fsApi.remove(path)
  if fsApi.exists(path) then
    return false, tostring(err or "filesystem.remove не удалил путь")
  end
  if ok == false then return false, tostring(err or "ошибка удаления") end
  return true
end

return L
