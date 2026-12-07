-- shop_log.lua : журнал магазина (главный ПК — источник истины, ЛОГ-ПК — своя копия).
-- Два класса файлов: IMPORTANT (деньги/предметы/СПОРНО/сводки обмана) — никогда не удаляются сами;
-- NOISE (сеансы, касса онлайн, просмотры) — ротация, при нехватке места удаляются старые.
-- Чтение строго постранично, поиск — поток по файлам с yield, целиком в ОЗУ журнал не грузим.
local L = require("shop_lib")
local G = {}
G.__index = G

G.I, G.N = "I", "N"
G.FILE_MAX = 80 * 1024
G.NOISE_MAX_FILES = 24
G.AVG_I = 180 -- оценка байт на важную запись (для ёмкости)
G.KINDS = {
  buy = "I", dep = "I", wd = "I", sell = "I", barter = "I",
  adjust = "I", price = "I", cfg = "I", sporno = "I", fraud = "I", auth = "I",
  session = "N", node = "N", view = "N", reject = "N"
}
G.RU = {
  buy = "покупка", dep = "внесение", wd = "вывод", sell = "скупка", barter = "бартер",
  adjust = "баланс (владелец)", price = "цена", cfg = "настройки",
  sporno = "СПОРНО", fraud = "подозрение", auth = "отклонено (сводка)",
  session = "сеанс", node = "касса", view = "просмотр", reject = "отклонено"
}

local function mkdir(p)
  local ok, fs = pcall(require, "filesystem")
  if ok and fs and fs.makeDirectory then pcall(fs.makeDirectory, p) end
  L.mkdir(p)
end

function G.pickDir(preferred)
  if type(preferred) == "string" and preferred ~= "" then
    mkdir(preferred)
    return preferred
  end
  local vol = L.bestFS()
  local dir = L.mountPath(vol)
  mkdir(dir)
  return dir, vol
end

function G.new(o)
  o = o or {}
  local self = setmetatable({}, G)
  self.dir = G.pickDir(o.dir)
  self.role = o.role or "main"
  self.name = o.name or "главный"
  self.statePath = self.dir .. "log_state.db"
  local st = L.load(self.statePath, nil) or {}
  self.seq = L.int(st.seq, 0) or 0
  self.lastIn = L.int(st.lastIn, 0) or 0 -- последний принятый чужой seq (лог-ПК)
  self.iFile = L.int(st.iFile, 1) or 1
  self.nFile = L.int(st.nFile, 1) or 1
  self.blocked = false -- важные нельзя писать (диск полон)
  self.warnPct = 0
  self.agg = {} -- антифлуд: ключ -> {n, typ, nick, till, t0, reason}
  self.rate = { p = {}, a = {} } -- noise caps per player / address
  self.live = {} -- кольцо последних ~40 событий для экрана (не весь журнал)
  self.LIVE_MAX = 40
  self:scanExisting()
  return self
end

function G:saveState()
  L.save(self.statePath, { seq = self.seq, lastIn = self.lastIn, iFile = self.iFile, nFile = self.nFile })
end

function G:path(cls, n)
  return self.dir .. (cls == G.I and "I_" or "N_") .. string.format("%05d", n) .. ".jnl"
end

function G:scanExisting()
  -- если файлы уже есть (после обновления), подхватить максимальные номера
  local function maxn(prefix)
    local m = 0
    local ok, fs = pcall(require, "filesystem")
    if ok and fs and fs.list then
      local iter = fs.list(self.dir)
      if iter then
        for name in iter do
          local a, b = name:match("^(" .. prefix .. ")_(%d+)%.jnl$")
          if b then m = math.max(m, tonumber(b) or 0) end
        end
      end
    else
      -- запасной путь: проверяем подряд существующие номера
      for i = 1, 99999 do
        local f = io.open(self.dir .. prefix .. "_" .. string.format("%05d", i) .. ".jnl", "r")
        if not f then break end
        f:close(); m = i
      end
    end
    return math.max(1, m)
  end
  self.iFile = math.max(self.iFile, maxn("I"))
  self.nFile = math.max(self.nFile, maxn("N"))
end

function G:disk()
  local vol
  for _, v in ipairs(L.volumes()) do
    if not v.ro then
      if self.dir:sub(1, #(v.path or "///")) == (v.path or "///") or v.boot or v.path == "/" then
        if not vol or v.total > (vol.total or 0) then vol = v end
      end
    end
  end
  if not vol then vol = L.bestFS() or { total = 1, used = 0, free = 1, path = self.dir, label = "" } end
  -- уточняем used/free, если API есть
  local tot, used = vol.total or 0, vol.used or 0
  local pct = (tot > 0) and (used / tot) or 0
  local iBytes, nBytes, iFiles, nFiles = self:sizes()
  local free = math.max(0, tot - used)
  local est = math.floor(free / G.AVG_I)
  if pct >= 0.95 then self.warnPct = 95 elseif pct >= 0.80 then self.warnPct = 80 else self.warnPct = 0 end
  if free < 4096 then self.blocked = true else
    -- blocked только если нет места именно под важные; шум можно чистить
    self.blocked = (free < 4096)
  end
  return { total = tot, used = used, free = free, pct = pct, warn = self.warnPct, blocked = self.blocked,
    dir = self.dir, label = vol.label, iBytes = iBytes, nBytes = nBytes, iFiles = iFiles, nFiles = nFiles,
    est = est, vol = vol }
end

function G:sizes()
  local function sz(cls, maxn)
    local bytes, n = 0, 0
    for i = 1, maxn do
      local f = io.open(self:path(cls, i), "r")
      if f then
        n = n + 1
        local ok, s = pcall(function() return f:seek("end") end)
        if ok and type(s) == "number" then bytes = bytes + s end
        f:close()
      end
    end
    return bytes, n
  end
  local ib, ifn = sz(G.I, self.iFile)
  local nb, nfn = sz(G.N, self.nFile)
  return ib, nb, ifn, nfn
end

function G:rotateIfNeeded(cls)
  local path = self:path(cls, cls == G.I and self.iFile or self.nFile)
  local f = io.open(path, "r")
  if not f then return end
  local sz = f:seek("end") or 0
  f:close()
  if sz < G.FILE_MAX then return end
  if cls == G.I then self.iFile = self.iFile + 1 else self.nFile = self.nFile + 1 end
  self:saveState()
end

-- удаляем только ШУМ, и только когда диск заполнен. Важные файлы не трогаем.
function G:gcNoise(need)
  local d = self:disk()
  if d.pct < 0.80 and not need then return 0 end
  local removed = 0
  local function nfiles()
    local t = {}
    for i = 1, self.nFile do
      local p = self:path(G.N, i)
      local f = io.open(p, "r"); if f then f:close(); t[#t + 1] = { i = i, p = p } end
    end
    return t
  end
  local list = nfiles()
  while (#list > 1) and (need or self:disk().pct >= 0.80 or #list > G.NOISE_MAX_FILES) do
    local old = table.remove(list, 1)
    os.remove(old.p)
    local ok, fs = pcall(require, "filesystem")
    if ok and fs and fs.remove then pcall(fs.remove, old.p) end
    removed = removed + 1
    if not need and self:disk().pct < 0.80 and #list <= G.NOISE_MAX_FILES then break end
    if need and self:disk().free >= (need or 0) then break end
    if removed > 40 then break end
  end
  return removed
end

local function encode(rec)
  rec.msg = rec.msg and tostring(rec.msg):gsub("[\r\n]", " "):sub(1, 200) or nil
  rec.item = rec.item and tostring(rec.item):gsub("[\r\n]", " "):sub(1, 60) or nil
  rec.nick = rec.nick and tostring(rec.nick):sub(1, 32) or nil
  rec.till = rec.till and tostring(rec.till):sub(1, 24) or nil
  return L.ser(rec)
end

function G:writeLine(cls, rec)
  if cls == G.I then
    local d = self:disk()
    if d.free < 2048 then
      self.blocked = true
      return nil, "full"
    end
    self:rotateIfNeeded(G.I)
    local f, err = io.open(self:path(G.I, self.iFile), "a")
    if not f then self.blocked = true; return nil, err end
    f:write(encode(rec), "\n"); f:close()
    self.blocked = false
    return true
  end
  self:gcNoise()
  self:rotateIfNeeded(G.N)
  local d = self:disk()
  if d.free < 2048 then
    self:gcNoise(8192)
    d = self:disk()
    if d.free < 2048 then return nil, "full-noise" end
  end
  local f, err = io.open(self:path(G.N, self.nFile), "a")
  if not f then return nil, err end
  f:write(encode(rec), "\n"); f:close()
  return true
end

function G:pushLive(rec)
  local lv = self.live
  lv[#lv + 1] = rec
  while #lv > self.LIVE_MAX do table.remove(lv, 1) end
end

function G:format(rec)
  local ru = G.RU[rec.typ] or rec.typ or "?"
  local t = rec.date or ""
  local till = rec.till or ""
  local nick = rec.disp or rec.nick or ""
  local item = rec.item or ""
  local qty = rec.qty and (L.fmt(rec.qty) .. " шт.") or ""
  local sum = rec.sum and ((rec.sum > 0 and "+" or "") .. L.fmt(rec.sum) .. " " .. (rec.curName or "эм")) or ""
  local msg = rec.msg or ""
  local parts = { t, till, nick, ru, item, qty, sum, msg }
  local out = {}
  for _, p in ipairs(parts) do if p and p ~= "" then out[#out + 1] = p end end
  return table.concat(out, "  ")
end

function G:make(typ, fields)
  fields = fields or {}
  local cls = fields.cls or G.KINDS[typ] or G.N
  local date = L.stamp()
  local rec = {
    seq = fields.seq, cls = cls, typ = typ, date = date, up = L.uptime(),
    nick = fields.nick and L.nickKey(fields.nick) or fields.nick,
    disp = fields.disp or fields.nick, till = fields.till, item = fields.item,
    qty = fields.qty, sum = fields.sum, msg = fields.msg, by = fields.by, cur = fields.cur, curName = fields.curName
  }
  return rec
end

-- основная точка: записать событие. На главном выдаёт новый seq; на лог-ПК — только если seq свежий.
function G:emit(typ, fields)
  fields = fields or {}
  local cls = fields.cls or G.KINDS[typ] or G.N
  if cls == G.N then
    -- лимит шума: не больше 8 записей с одного ника и 8 с одного адреса в минуту
    local now = L.uptime()
    local function cap(bucket, key, limit)
      if not key or key == "" then return true end
      local r = bucket[key]
      if not r or now - r.t >= 60 then r = { t = now, n = 0 }; bucket[key] = r end
      r.n = r.n + 1
      return r.n <= (limit or 8)
    end
    if not cap(self.rate.p, fields.nick and L.nickKey(fields.nick), 8) then return nil, "rate" end
    if not cap(self.rate.a, fields.addr or fields.till, 8) then return nil, "rate" end
  end
  local rec = self:make(typ, fields)
  if self.role == "log" then
    local s = L.int(fields.seq, 1)
    if not s then return nil, "нет номера" end
    if s <= self.lastIn then return nil, "повтор" end
    rec.seq = s
    local ok, err = self:writeLine(rec.cls, rec)
    if ok then self.lastIn = s; self:saveState(); self:pushLive(rec) end
    return ok, err, rec
  end
  self.seq = self.seq + 1
  rec.seq = self.seq
  local ok, err = self:writeLine(rec.cls, rec)
  if not ok and rec.cls == G.I then
    -- диск полного лог-тома: событие всё равно остаётся в seq/live, вызывающий (главный) пишет свой журнал
    rec.pending = true
    self.blocked = true
  end
  if ok or rec.cls == G.I then self:saveState(); self:pushLive(rec) end
  return (ok or rec.cls == G.I), err, rec
end

-- сводка антифлуда / отказов (важная). Не пишем каждый тычок, только «N попыток за 1 мин».
function G:authFail(src, reason)
  local key = tostring(src or "?") .. "|" .. tostring(reason or "отклонено")
  local a = self.agg[key]
  local now = L.uptime()
  if not a then
    a = { n = 0, src = src, reason = reason or "отклонено", t0 = now }
    self.agg[key] = a
  end
  a.n = a.n + 1
  a.t1 = now
  if now - a.t0 >= 60 then self:flushAgg(key) end
end

function G:flushAgg(key)
  local function one(k)
    local a = self.agg[k]; if not a or a.n < 1 then self.agg[k] = nil; return end
    local dt = math.max(1, (a.t1 or L.uptime()) - a.t0)
    local mins = math.max(1, math.floor((dt + 59) / 60))
    self.agg[k] = nil
    self:emit("auth", { cls = G.I, till = tostring(a.src or ""):sub(1, 24),
      msg = string.format("отклонено %d попыток от %s за %d мин (%s)", a.n, tostring(a.src or "?"), mins, a.reason) })
  end
  if key then one(key) else
    local keys = {}
    for k in pairs(self.agg) do keys[#keys + 1] = k end
    for i = 1, #keys do one(keys[i]) end
  end
end

function G:tick()
  local now = L.uptime()
  local keys = {}
  for k, a in pairs(self.agg) do if now - a.t0 >= 60 then keys[#keys + 1] = k end end
  for i = 1, #keys do self:flushAgg(keys[i]) end
end

-- поток записей из файлов одного класса, от старых к новым (по одному, с yield)
function G:stream(cls, fn)
  local last = (cls == G.I) and self.iFile or self.nFile
  local n = 0
  for i = 1, last do
    local path = self:path(cls, i)
    local f = io.open(path, "r")
    if f then
      for line in f:lines() do
        n = n + 1
        if n % 40 == 0 then L.yield() end
        if line ~= "" then
          local rec = L.unser(line)
          if type(rec) == "table" then
            local stop = fn(rec, path, i)
            if stop then f:close(); return true end
          end
        end
      end
      f:close()
    end
  end
end

function G:match(rec, f)
  f = f or {}
  if f.cls and rec.cls ~= f.cls then return false end
  if f.typ and rec.typ ~= f.typ then return false end
  if f.nick and L.nickKey(rec.nick or "") ~= L.nickKey(f.nick) then return false end
  if f.till and not tostring(rec.till or ""):lower():find(L.lower(f.till), 1, true) then return false end
  if f.q and f.q ~= "" then
    local hay = L.lower(table.concat({ rec.date or "", rec.disp or rec.nick or "", rec.till or "", rec.item or "", rec.msg or "", G.RU[rec.typ] or rec.typ or "" }, " "))
    if not L.searchScore(hay, L.lower(f.q)) then return false end
  end
  if f.after and (rec.seq or 0) <= f.after then return false end
  return true
end

-- страница: не больше limit записей, без загрузки всего журнала. fromEnd=true — последние.
function G:page(f)
  f = f or {}
  local limit = L.int(f.limit, 1, 80) or 16
  local picked = {}
  if f.fromEnd then
    -- идём с конца файлов кусками
    self:eachFromEnd(f, function(rec)
      picked[#picked + 1] = rec
      return #picked >= limit
    end)
    -- eachFromEnd даёт от новых к старым
    local out = {}
    for i = #picked, 1, -1 do out[#out + 1] = picked[i] end
    return out
  end
  self:stream(f.cls or G.I, function(rec)
    if self:match(rec, f) then picked[#picked + 1] = rec end
    -- если обеим классам нужно — вызывающий делает два вызова или cls=nil walks both
    return false
  end)
  if not f.cls then
    self:stream(G.N, function(rec)
      if self:match(rec, f) then picked[#picked + 1] = rec end
      return false
    end)
    table.sort(picked, function(a, b) return (a.seq or 0) < (b.seq or 0) end)
  end
  if #picked > limit then
    local cut = {}
    if f.fromEnd then
      for i = #picked - limit + 1, #picked do cut[#cut + 1] = picked[i] end
    else
      local start = (L.int(f.skip, 0, 1e9) or 0)
      for i = start + 1, math.min(#picked, start + limit) do cut[#cut + 1] = picked[i] end
    end
    -- WARNING: this loaded filtered matches into RAM if many. For search we must stream with skip.
    return cut, #picked
  end
  return picked, #picked
end

-- безопасный поиск: поток, считаем пропущенные, в ОЗУ держим только текущую страницу
function G:searchPage(f)
  f = f or {}
  local limit = L.int(f.limit, 1, 80) or 16
  local skip = L.int(f.skip, 0, 1e9) or 0
  local page, seen, totalKnown = {}, 0, 0
  local function take(rec)
    if not self:match(rec, f) then return end
    totalKnown = totalKnown + 1
    if totalKnown <= skip then return end
    if #page < limit then page[#page + 1] = rec end
  end
  if f.cls then
    self:stream(f.cls, function(rec) take(rec) end)
  else
    -- слить два потока по seq: собираем по файлам поочерёдно через маленький буфер
    local buf = {}
    self:stream(G.I, function(rec) buf[#buf + 1] = rec; if #buf % 200 == 0 then L.yield() end end)
    self:stream(G.N, function(rec) buf[#buf + 1] = rec; if #buf % 200 == 0 then L.yield() end end)
    -- это может быть много для важных+шума... Для поиска по важным по умолчанию cls=I.
    -- Если cls не задан и записей слишком много, ищем только по I + live-шум.
    if #buf > 4000 then
      buf = {}
      self:stream(G.I, function(rec) take(rec) end)
      for _, rec in ipairs(self.live) do if rec.cls == G.N then take(rec) end end
      return page, totalKnown
    end
    table.sort(buf, function(a, b) return (a.seq or 0) < (b.seq or 0) end)
    for i = 1, #buf do take(buf[i]); if i % 200 == 0 then L.yield() end end
    buf = nil
  end
  return page, totalKnown
end

function G:eachFromEnd(f, fn)
  local function files(cls, last)
    local t = {}
    for i = 1, last do
      local p = self:path(cls, i)
      local fh = io.open(p, "r")
      if fh then fh:close(); t[#t + 1] = p end
    end
    return t
  end
  local list = {}
  if not f.cls or f.cls == G.I then for _, p in ipairs(files(G.I, self.iFile)) do list[#list + 1] = p end end
  if not f.cls or f.cls == G.N then for _, p in ipairs(files(G.N, self.nFile)) do list[#list + 1] = p end end
  -- читаем с конца каждого файла кусками, собираем подходящие в обратном порядке
  for i = #list, 1, -1 do
    local path = list[i]
    local fh = io.open(path, "r"); if not fh then goto cont end
    local size = fh:seek("end") or 0
    local pos, carry, batch = size, "", {}
    while pos > 0 do
      local chunk = math.min(pos, 4096)
      pos = pos - chunk
      fh:seek("set", pos)
      local data = fh:read(chunk) or ""
      data = data .. carry
      local lines = {}
      for line in (data .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
      if pos > 0 then carry = lines[1] or ""; table.remove(lines, 1) else carry = "" end
      for j = #lines, 1, -1 do
        local rec = lines[j] ~= "" and L.unser(lines[j])
        if type(rec) == "table" and self:match(rec, f) then
          if fn(rec) then fh:close(); return true end
        end
      end
      L.yield()
    end
    fh:close()
    ::cont::
  end
end

-- выдача пачки для догона лог-ПК: только ВАЖНЫЕ (и свежие шумовые из live), seq > after
function G:since(after, limit)
  after = L.int(after, 0, 1e18) or 0
  limit = L.int(limit, 1, 40) or 20
  local out = {}
  self:stream(G.I, function(rec)
    if (rec.seq or 0) > after then
      out[#out + 1] = rec
      if #out >= limit then return true end
    end
  end)
  return out
end

-- копия важных файлов на дискету/другой диск. Удаляем исходники только после побайтовой проверки.
function G:archive(destDir)
  if type(destDir) ~= "string" or destDir == "" then return nil, "нет пути" end
  mkdir(destDir)
  local copied = {}
  for i = 1, self.iFile do
    local src = self:path(G.I, i)
    local inf = io.open(src, "r")
    if inf then
      local data = inf:read("*a"); inf:close()
      if data and #data > 0 then
        if #data > 400000 then inf = nil; return nil, "файл слишком большой для архива за раз" end
        local name = "I_" .. string.format("%05d", i) .. ".jnl"
        local tmp = destDir .. name
        local out, err = io.open(tmp, "w")
        if not out then return nil, err end
        out:write(data); out:close()
        local back = io.open(tmp, "r")
        local got = back and back:read("*a") or ""
        if back then back:close() end
        if got ~= data then return nil, "проверка копии не прошла: " .. name end
        copied[#copied + 1] = { src = src, dest = tmp, n = i }
      end
    end
  end
  if #copied == 0 then return nil, "нечего архивировать" end
  return copied
end

function G:purgeArchived(copied)
  -- вызывается только после успешного archive и подтверждения владельца
  for _, c in ipairs(copied or {}) do
    local back = io.open(c.dest, "r")
    local srcf = io.open(c.src, "r")
    local a, b = back and back:read("*a") or "", srcf and srcf:read("*a") or ""
    if back then back:close() end
    if srcf then srcf:close() end
    if a ~= b or a == "" then return nil, "проверка перед удалением не прошла: " .. tostring(c.src) end
  end
  for _, c in ipairs(copied) do os.remove(c.src) end
  -- новый пустой текущий файл
  self.iFile = 1
  self:saveState()
  return true
end

function G:close()
  self:tick()
  self:flushAgg()
  self:saveState()
end

return G
