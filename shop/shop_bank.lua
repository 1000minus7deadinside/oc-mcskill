-- shop_bank.lua : хранилище балансов (главный ПК / банк). Одна точка правды для всех терминалов.
-- Каждая денежная операция идёт по номеру транзакции (tx): повтор того же tx ничего не меняет.
-- Схема: begin (резерв денег/лимита) -> перенос предметов на терминале -> commit(сколько реально перенесли).
local L = require("shop_lib")
local B = {}; B.__index = B

local DONE_KEEP = 3000
local HIST_MAX = 800

local COMPACT_EVERY = 200

local function emptyState()
  return { acc = {}, open = {}, done = {}, order = {}, lim = {}, owed = {}, stats = { ops = 0 }, names = {}, hist = {} }
end

function B.new(path)
  local self = setmetatable({ path = path or (L.DIR .. "bank.db") }, B)
  local base = self.path:gsub("%.db$", "")
  self.snapPath = base .. ".snap"
  self.oldPath = base .. ".snap.old"
  self.jnlPath = base .. ".jnl"
  self.bakJnlPath = base .. ".jnl.bak"
  self.jnlCount = 0
  self.replaying = false
  self.blocked = false
  self.dirty = false
  self:open()
  return self
end

local function looksState(st)
  return type(st) == "table" and type(st.acc) == "table"
end

function B:loadSnapFile(path)
  local data, err, raw = L.readChecked(path)
  if data then
    local st = L.unser(data)
    if looksState(st) then return st end
    return nil, "снимок не таблица"
  end
  if raw then
    local st = L.unser(raw)
    if looksState(st) then return st, "legacy" end
    st = L.load(path, nil)
    if looksState(st) then return st, "legacy" end
  end
  -- обычный bank.db без подписи
  local st = L.load(path, nil)
  if looksState(st) then return st, "db" end
  return nil, err or "пусто"
end

function B:initState(st)
  if type(st) ~= "table" then st = emptyState() end
  st.acc = st.acc or {}; st.open = st.open or {}; st.done = st.done or {}; st.order = st.order or {}
  st.lim = st.lim or {}; st.owed = st.owed or {}; st.stats = st.stats or { ops = 0 }
  st.names = st.names or {}; st.hist = st.hist or {}
  self.st = st
  self:migrate()
end

function B:open()
  local st, how = self:loadSnapFile(self.snapPath)
  local restored = false
  if not st then
    st, how = self:loadSnapFile(self.oldPath)
    if st then restored = true; L.log("БАНК: восстановлен предыдущий снимок") end
  end
  if not st then
    st, how = self:loadSnapFile(self.path)
  end
  self:initState(st)
  local n = 0
  if restored then
    n = n + self:replayJournalFile(self.bakJnlPath)
  end
  n = n + self:replayJournal()
  if restored or how == "db" or how == "legacy" or (not how and n > 0) then
    pcall(function() self:compact(true) end)
  end
end

function B:replayJournal()
  return self:replayJournalFile(self.jnlPath)
end

function B:replayJournalFile(path)
  if not path then return 0 end
  local f = io.open(path, "r")
  if not f then return 0 end
  self.replaying = true
  local n, bad = 0, 0
  for line in f:lines() do
    local hex, payload = line:match("^(%x+)%s+(.*)$")
    if hex and payload and L.checksum(payload) == hex:lower() then
      local rec = L.unser(payload)
      if type(rec) == "table" and rec.op then
        local ctx = rec._ctx or { replay = true, admin = true }
        self:op(rec, ctx)
        n = n + 1
      else bad = bad + 1 end
    elseif line ~= "" then bad = bad + 1 end
  end
  f:close()
  self.replaying = false
  self.jnlCount = n
  if bad > 0 then L.log("БАНК: пропущены повреждённые строки журнала", bad) end
  return n
end

function B:autoBackup()
  if not L.volumes then return end
  local vols = L.volumes()
  local snap = self.snapPath
  -- не копируем на дискету (~512K) и не на тот же том, что снимок
  for _, v in ipairs(vols) do
    if not v.ro and not v.tmp and (v.total or 0) > 600 * 1024 then
      local destDir = v.path
      if destDir and destDir ~= "" and destDir ~= "/" then
        if destDir:sub(-1) ~= "/" then destDir = destDir .. "/" end
        -- пропускаем, если снимок уже на этом томе
        if snap:sub(1, #destDir) ~= destDir then
          local dest = destDir .. "shop-bank.snap"
          local data = L.readChecked(self.snapPath)
          if data then
            L.writeChecked(dest, data)
            L.log("БАНК: запасная копия снимка", dest)
            return dest
          end
        end
      end
    end
  end
end

function B:compact(force)
  if self.replaying then return true end
  L.faultPoint("before_compact")
  local data = L.ser(self.st)
  local tmp = self.snapPath .. ".new"
  local ok, err = L.writeChecked(tmp, data)
  if not ok then self.blocked = true; L.log("БАНК: не удалось записать снимок", err); return false, err end
  local back = L.readChecked(tmp)
  if not back or back ~= data then self.blocked = true; L.log("БАНК: снимок не прошёл проверку"); return false, "проверка снимка" end
  -- два последних хороших: текущий → .old, новый → текущий
  local function exists(path)
    if L.exists then return L.exists(path) end
    local f = io.open(path, "r"); if f then f:close(); return true end
  end
  local function rm(path)
    if require then
      local okfs, fs = pcall(require, "filesystem")
      if okfs and fs and fs.remove then pcall(fs.remove, path) else os.remove(path) end
    else os.remove(path) end
  end
  local function mv(a, b)
    local okfs, fs = pcall(require, "filesystem")
    if okfs and fs then
      if fs.exists and fs.exists(b) then pcall(fs.remove, b) end
      return fs.rename(a, b)
    end
    os.remove(b); return os.rename(a, b)
  end
  if exists(self.snapPath) then
    mv(self.snapPath, self.oldPath)
  end
  L.faultPoint("mid_compact")
  if not mv(tmp, self.snapPath) then
    self.blocked = true; L.log("БАНК: не удалось активировать снимок"); return false, "rename снимка"
  end
  L.faultPoint("before_truncate_jnl")
  -- журнал этого снимка сохраняем: если новый снимок испортят, накатим его на .old
  do
    local src = io.open(self.jnlPath, "r")
    local data = src and src:read("*a") or ""
    if src then src:close() end
    if data ~= "" and self.bakJnlPath then
      local df = io.open(self.bakJnlPath, "w")
      if df then df:write(data); df:close() end
    end
  end
  local jf = io.open(self.jnlPath, "w")
  if jf then jf:close() end
  -- совместимость: обычный bank.db без подписи (тесты и ручное копирование)
  pcall(L.save, self.path, self.st)
  if not exists(self.oldPath) then
    -- два хороших снимка даже после первого compact
    pcall(function()
      local data = L.readChecked(self.snapPath)
      if data then L.writeChecked(self.oldPath, data) end
    end)
  end
  self.jnlCount = 0
  self.blocked = false
  self.dirty = false
  pcall(function() self:autoBackup() end)
  return true
end
local function foldMap(map, merge)
  local new = {}
  for k, v in pairs(map) do
    local key = L.nickKey(k) or k
    if new[key] ~= nil and merge then new[key] = merge(new[key], v, key) else new[key] = v end
  end
  return new
end
-- Мультивалютность: st.acc[nick] = { [curId] = сумма } (curId — строка "1", "2", ...).
-- Старый формат (число) = баланс в валюте "1" (Эмы).
local function curKey(c)
  local n = L.int(c, 1, 1000)
  return tostring(n or 1)
end
local function asCur(v)
  if type(v) == "table" then return v end
  local n = tonumber(v) or 0
  if n == 0 then return {} end
  return { ["1"] = n }
end
local function mergeCur(a, b)
  a = asCur(a); b = asCur(b)
  for c, v in pairs(b) do a[c] = (tonumber(a[c]) or 0) + (tonumber(v) or 0) end
  return a
end
local function curBal(v, c)
  if type(v) == "number" then return c == "1" and v or 0 end
  if type(v) == "table" then return tonumber(v[c]) or 0 end
  return 0
end
local function setCur(st, k, c, v)
  local a = asCur(st.acc[k])
  a[c] = v
  st.acc[k] = a
end
local function balsCopy(v)
  local a, out = asCur(v), {}
  for c, x in pairs(a) do out[c] = tonumber(x) or 0 end
  return out
end

function B:migrate()
  local st = self.st
  st.acc = foldMap(st.acc, mergeCur)
  for k, v in pairs(st.acc) do st.acc[k] = asCur(v) end
  st.owed = foldMap(st.owed, function(a, b)
    if type(a) ~= "table" then a = {} end
    if type(b) == "table" then for i = 1, #b do a[#a + 1] = b[i] end end
    return a
  end)
  st.hist = foldMap(st.hist, function(a, b) return a end)
  st.names = foldMap(st.names or {}, function(a, b) return a end)
  -- перенос старых ключей open
  local open = {}
  for tx, o in pairs(st.open) do
    if type(o) == "table" and o.nick then o.nick = L.nickKey(o.nick) or o.nick end
    open[tx] = o
  end
  st.open = open
end
function B:canon(nick, display)
  if not L.nickOk(nick) then return nil end
  local k = L.nickKey(nick)
  local st = self.st
  if nick ~= k and st.acc[nick] then st.acc[k] = mergeCur(st.acc[k], st.acc[nick]); st.acc[nick] = nil end
  if nick ~= k and st.owed[nick] then
    local a, b = st.owed[k] or {}, st.owed[nick]
    if type(b) == "table" then for i = 1, #b do a[#a + 1] = b[i] end end
    st.owed[k] = a; st.owed[nick] = nil
  end
  if display or nick then st.names[k] = display or nick end
  return k
end
function B:trimHist()
  local st = self.st
  local n = 0
  for _ in pairs(st.hist) do n = n + 1 end
  if n <= HIST_MAX then return end
  local arr = {}
  for k, h in pairs(st.hist) do
    local keep = false
    for _, v in pairs(asCur(st.acc[k])) do if (tonumber(v) or 0) > 0 then keep = true end end
    keep = keep or (st.owed[k] and #st.owed[k] > 0)
    arr[#arr + 1] = { k = k, last = (h and h.lastu) or 0, keep = keep }
  end
  table.sort(arr, function(a, b)
    if a.keep ~= b.keep then return a.keep end
    return a.last > b.last
  end)
  for i = HIST_MAX + 1, #arr do
    if not arr[i].keep then st.hist[arr[i].k] = nil end
  end
end
function B:save(req)
  if self.replaying then return true end
  if req and type(req) == "table" and req.op then
    if req.op == "visit" then
      local k = L.nickKey(req.nick) or req.nick
      local h = k and self.st.hist[k]
      if h then req.visits, req.last, req.tin, req.tout = h.visits, h.last, h.tin, h.tout end
    end
    local payload = L.ser({
      op = req.op, tx = req.tx, nick = req.nick, kind = req.kind, units = req.units,
      price = req.price, per = req.per, used = req.used, delta = req.delta, item = req.item,
      qty = req.qty, lkey = req.lkey, lmax = req.lmax, info = req.info, realtx = req.realtx,
      idx = req.idx, id = req.id, delivered = req.delivered, by = req.by,
      visits = req.visits, last = req.last, tin = req.tin, tout = req.tout, cur = req.cur
    })
    local ok, err = L.appendChecked(self.jnlPath, payload)
    if not ok then
      self.blocked = true
      L.log("БАНК: журнал не записался", err)
      return false, err
    end
    self.jnlCount = (self.jnlCount or 0) + 1
    local haveSnap = L.exists and L.exists(self.snapPath)
    if not haveSnap then
      local f = io.open(self.snapPath, "r"); if f then f:close(); haveSnap = true end
    end
    if not haveSnap or self.jnlCount >= COMPACT_EVERY then return self:compact() end
    if req.op == "commit" or req.op == "adjust" or req.op == "owe" or req.op == "owedone" then
      local nacc = 0
      for _ in pairs(self.st.acc) do nacc = nacc + 1; if nacc > 200 then break end end
      if nacc <= 200 then pcall(L.save, self.path, self.st) end
    end
    return true
  end
  -- принудительный снимок
  return self:compact(true)
end
B.nickOk = L.nickOk
-- баланс в валюте cur (по умолчанию "1" = Эмы)
function B:bal(nick, cur)
  local k = self:canon(nick)
  return (k and curBal(self.st.acc[k], curKey(cur))) or 0
end
function B:bals(nick)
  local k = self:canon(nick)
  return balsCopy(k and self.st.acc[k])
end
function B:openOf(nick)
  local k = L.nickKey(nick) or nick
  for tx, o in pairs(self.st.open) do if o.nick == k then return tx, o end end
end
function B:touchHist(k, fields)
  local h = self.st.hist[k] or { visits = 0, tin = 0, tout = 0, first = L.stamp(), firstu = L.uptime() }
  if fields.visit then
    h.visits = (h.visits or 0) + 1
    h.last = L.stamp(); h.lastu = L.uptime()
  end
  if fields.tin then h.tin = (h.tin or 0) + fields.tin end
  if fields.tout then h.tout = (h.tout or 0) + fields.tout end
  if fields.name then h.name = fields.name end
  self.st.hist[k] = h
  self:trimHist()
  return h
end
function B:finish(tx, res)
  local st = self.st
  st.done[tx] = res
  st.order[#st.order + 1] = tx
  while #st.order > DONE_KEEP do st.done[table.remove(st.order, 1)] = nil end
  st.stats.ops = (st.stats.ops or 0) + 1
  return res
end
local function cost(units, price, per) return L.ceilDiv(units * price, per) end   -- списание: вверх
local function gain(units, price, per) return math.floor(units * price / per) end -- начисление: вниз

-- Главная точка входа. req: таблица из простых типов. Возвращает таблицу-ответ.
function B:op(req, ctx)
  ctx = ctx or {}
  if type(req) ~= "table" then return { ok = false, err = "плохой запрос" } end
  local op, tx, st = req.op, req.tx, self.st
  local mut = (op ~= "bal" and op ~= "owed" and op ~= "accounts" and op ~= "openlist" and op ~= "visit")
  if mut then
    if type(tx) ~= "string" or #tx < 4 or #tx > 40 then return { ok = false, err = "нет номера операции" } end
    if st.done[tx] then local r = L.copy(st.done[tx]); r.repeated = true; return r end
  end
  local admin = { accounts = true, adjust = true, openlist = true, forceclose = true }
  if admin[op] and not ctx.admin then return { ok = false, err = "только владелец" } end

  if op == "bal" or op == "visit" then
    if not L.nickOk(req.nick) then return { ok = false, err = "плохой ник" } end
    local k = self:canon(req.nick, req.nick)
    local otx = self:openOf(k)
    local owed = st.owed[k]
    local h = st.hist[k]
    local isNew = not h or (h.visits or 0) == 0
    if op == "visit" then
      if self.replaying and tonumber(req.visits) then
        h = self.st.hist[k] or { visits = 0, tin = 0, tout = 0, first = L.stamp(), firstu = L.uptime() }
        h.visits = math.max(h.visits or 0, tonumber(req.visits) or 0)
        if req.last then h.last = req.last end
        if req.tin then h.tin = req.tin end
        if req.tout then h.tout = req.tout end
        if req.nick then h.name = req.nick end
        self.st.hist[k] = h
        isNew = (h.visits or 1) <= 1
      else
        h = self:touchHist(k, { visit = true, name = req.nick })
        isNew = (h.visits or 1) <= 1
        self:save(req)
      end
    end
    return { ok = true, bal = self:bal(k), bals = self:bals(k), busy = otx ~= nil, owed = owed and #owed or 0,
      name = (st.names[k] or req.nick), isNew = isNew, visits = h and h.visits or 0,
      last = h and h.last, tin = h and h.tin or 0, tout = h and h.tout or 0 }

  elseif op == "begin" then
    if st.open[tx] then local o = st.open[tx]; return { ok = true, units = o.units, hold = o.hold, bal = self:bal(o.nick, o.cur), cur = o.cur or "1", repeated = true } end
    local nick, kind = req.nick, req.kind
    nick = self:canon(nick, req.nick); if not nick then return { ok = false, err = "плохой ник" } end
    if kind ~= "buy" and kind ~= "dep" and kind ~= "sell" and kind ~= "barter" then return { ok = false, err = "плохой тип" } end
    local units = L.int(req.units, 1, 100000)
    local price = L.int(req.price, 0, 1000000000)
    local per = L.int(req.per, 1, 100000)
    if not units or not price or not per then return { ok = false, err = "плохие числа" } end
    if self:openOf(nick) then return { ok = false, err = "busy" } end
    local cur = curKey(req.cur)
    local bal = self:bal(nick, cur)
    local o = { nick = nick, kind = kind, units = units, price = price, per = per, hold = 0, term = ctx.from, t = L.uptime(), cur = cur, info = type(req.info) == "string" and req.info:sub(1, 60) or nil }
    if kind == "buy" then
      local afford = price == 0 and units or math.floor(bal * per / price)
      if afford < units then units = afford end
      if units < 1 then return { ok = false, err = "мало средств", bal = bal } end
      o.units = units; o.hold = cost(units, price, per)
      if o.hold > bal then return { ok = false, err = "мало средств", bal = bal } end
    elseif kind == "dep" or kind == "sell" then
      if bal + gain(units, price, per) > L.MAXN then return { ok = false, err = "баланс слишком большой" } end
    end
    if type(req.lkey) == "string" then
      local lmax = L.int(req.lmax, 0, L.MAXN) or 0
      if lmax > 0 then
        local used = st.lim[req.lkey] or 0
        local left = lmax - used
        if left < units then units = math.max(0, left) end
        if units < 1 then return { ok = false, err = "лимит скупки исчерпан" } end
        if kind == "buy" then o.hold = cost(units, price, per) end
        o.units = units; o.lkey = req.lkey
        st.lim[req.lkey] = used + units
      end
    end
    setCur(st, nick, cur, bal - o.hold)
    st.open[tx] = o
    self:save(req)
    return { ok = true, units = o.units, hold = o.hold, bal = self:bal(nick, cur), cur = cur }

  elseif op == "commit" then
    local o = st.open[tx]
    if not o then return self:finish(tx, { ok = true, unknown = true, used = 0 }) end
    local used = L.int(req.used, 0, o.units)
    if not used then return { ok = false, err = "плохое количество" } end
    local cur = curKey(o.cur)
    local bal = self:bal(o.nick, cur)
    local amount = 0
    if o.kind == "buy" then
      amount = cost(used, o.price, o.per)
      if amount > o.hold then amount = o.hold end
      bal = bal + (o.hold - amount)
    elseif o.kind == "dep" or o.kind == "sell" then
      amount = gain(used, o.price, o.per)
      bal = bal + amount
    end
    if o.lkey then st.lim[o.lkey] = math.max(0, (st.lim[o.lkey] or 0) - (o.units - used)) end
    setCur(st, o.nick, cur, bal)
    st.open[tx] = nil
    if o.kind == "dep" or o.kind == "sell" then self:touchHist(o.nick, { tin = amount })
    elseif o.kind == "buy" then self:touchHist(o.nick, { tout = amount }) end
    local typ = o.kind == "buy" and (o.info == "wd" and "wd" or "buy") or o.kind
    if typ == "sell" and o.info == "barter" then typ = "barter" end
    L.emit(typ, { nick = o.nick, qty = used, sum = (o.kind == "buy" and -amount or amount), item = o.info, till = o.term, msg = o.info, cur = cur })
    local res = self:finish(tx, { ok = true, used = used, amount = amount, bal = bal, kind = o.kind, cur = cur })
    self:save(req)
    L.log("БАНК", o.kind, o.nick, "tx=" .. tx, "шт=" .. used .. "/" .. o.units, "сумма=" .. amount, "баланс=" .. bal, o.info or "")
    return res

  elseif op == "owe" then -- долг предметами (не смогли выдать, а забрали)
    local kn = self:canon(req.nick, req.nick); if not kn then return { ok = false, err = "плохой ник" } end
    local qty = L.int(req.qty, 1, 100000)
    if not qty or type(req.item) ~= "table" or type(req.item.id) ~= "string" then return { ok = false, err = "плохие данные" } end
    local list = st.owed[kn] or {}
    list[#list + 1] = { id = req.item.id, dmg = L.int(req.item.dmg, 0, 1000000) or 0, nbt = type(req.item.nbt) == "string" and req.item.nbt or nil,
                        label = tostring(req.item.label or req.item.id):sub(1, 40), qty = qty }
    st.owed[kn] = list
    local res = self:finish(tx, { ok = true })
    self:save(req); L.log("БАНК: долг", req.nick, qty, req.item.id)
    return res
  elseif op == "owed" then
    local kn = self:canon(req.nick, req.nick); return { ok = true, list = (kn and st.owed[kn]) or {} }
  elseif op == "owedone" then
    local kn = self:canon(req.nick, req.nick); local list = kn and st.owed[kn]
    req.nick = kn
    local i = L.int(req.idx, 1, 1000)
    local d = L.int(req.delivered, 0, 100000)
    if not list or not i or not list[i] or not d then return self:finish(tx, { ok = false, err = "нет такого долга" }) end
    if type(req.id) ~= "string" or list[i].id ~= req.id then return { ok = false, err = "долг изменился" } end
    list[i].qty = list[i].qty - math.min(d, list[i].qty)
    if list[i].qty <= 0 then table.remove(list, i) end
    if #list == 0 then st.owed[req.nick] = nil end
    local res = self:finish(tx, { ok = true })
    self:save(req)
    return res

  elseif op == "accounts" then
    local out = {}
    for n, b in pairs(st.acc) do
      local h = st.hist[n] or {}
      out[#out + 1] = { n = st.names[n] or n, key = n, bal = curBal(b, "1"), bals = balsCopy(b), visits = h.visits or 0, last = h.last, tin = h.tin or 0, tout = h.tout or 0 }
    end
    table.sort(out, function(a, b) return a.bal > b.bal end)
    return { ok = true, list = out }
  elseif op == "adjust" then
    local delta = L.int(req.delta, -L.MAXN, L.MAXN)
    local kn = self:canon(req.nick, req.nick)
    if not kn or not delta then return { ok = false, err = "плохие данные" } end
    local cur = curKey(req.cur)
    local nb = self:bal(kn, cur) + delta
    if nb < 0 then nb = 0 end
    setCur(st, kn, cur, nb)
    L.emit("adjust", { nick = kn, sum = delta, by = ctx.by, cur = cur, msg = (tostring(ctx.by or "") .. " изменил на " .. tostring(delta)) })
    local res = self:finish(tx, { ok = true, bal = nb, cur = cur })
    self:save(req); L.log("БАНК: владелец", tostring(ctx.by), "изменил баланс", kn, delta, "->", nb)
    return res
  elseif op == "openlist" then
    local out = {}
    for t, o in pairs(st.open) do out[#out + 1] = { tx = t, nick = o.nick, kind = o.kind, units = o.units, hold = o.hold, info = o.info } end
    return { ok = true, list = out }
  elseif op == "forceclose" then -- владелец закрывает зависшую операцию (used = сколько считать выданным)
    local real = req.realtx
    if type(real) ~= "string" or not st.open[real] then return self:finish(tx, { ok = false, err = "нет такой операции" }) end
    local r = self:op({ op = "commit", tx = real, used = L.int(req.used, 0, 100000) or 0 }, ctx)
    L.log("БАНК: владелец закрыл операцию", real, tostring(ctx.by))
    return self:finish(tx, r)
  end
  return { ok = false, err = "неизвестная операция" }
end
return B
