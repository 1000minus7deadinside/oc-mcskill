-- shop_bank.lua : хранилище балансов (главный ПК / банк). Одна точка правды для всех терминалов.
-- Каждая денежная операция идёт по номеру транзакции (tx): повтор того же tx ничего не меняет.
-- Схема: begin (резерв денег/лимита) -> перенос предметов на терминале -> commit(сколько реально перенесли).
local L = require("shop_lib")
local B = {}; B.__index = B

local DONE_KEEP = 3000

function B.new(path)
  local self = setmetatable({ path = path or (L.DIR .. "bank.db") }, B)
  local st = L.load(self.path, nil)
  if type(st) ~= "table" then st = {} end
  st.acc = st.acc or {}; st.open = st.open or {}; st.done = st.done or {}; st.order = st.order or {}
  st.lim = st.lim or {}; st.owed = st.owed or {}; st.stats = st.stats or { ops = 0 }
  self.st = st
  return self
end
function B:save()
  local ok, err = L.save(self.path, self.st)
  if not ok then L.log("БАНК: ОШИБКА ЗАПИСИ", err) end
  return ok, err
end
local function nickOk(n) return type(n) == "string" and #n >= 1 and #n <= 32 and n:match("^[%w_]+$") ~= nil end
B.nickOk = nickOk
function B:bal(nick) return self.st.acc[nick] or 0 end
function B:openOf(nick)
  for tx, o in pairs(self.st.open) do if o.nick == nick then return tx, o end end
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
  local mut = (op ~= "bal" and op ~= "owed" and op ~= "accounts" and op ~= "openlist")
  if mut then
    if type(tx) ~= "string" or #tx < 4 or #tx > 40 then return { ok = false, err = "нет номера операции" } end
    if st.done[tx] then local r = L.copy(st.done[tx]); r.repeated = true; return r end
  end
  local admin = { accounts = true, adjust = true, openlist = true, forceclose = true }
  if admin[op] and not ctx.admin then return { ok = false, err = "только владелец" } end

  if op == "bal" then
    if not nickOk(req.nick) then return { ok = false, err = "плохой ник" } end
    local otx = self:openOf(req.nick)
    local owed = st.owed[req.nick]
    return { ok = true, bal = self:bal(req.nick), busy = otx ~= nil, owed = owed and #owed or 0 }

  elseif op == "begin" then
    if st.open[tx] then local o = st.open[tx]; return { ok = true, units = o.units, hold = o.hold, bal = self:bal(o.nick), repeated = true } end
    local nick, kind = req.nick, req.kind
    if not nickOk(nick) then return { ok = false, err = "плохой ник" } end
    if kind ~= "buy" and kind ~= "dep" and kind ~= "sell" and kind ~= "barter" then return { ok = false, err = "плохой тип" } end
    local units = L.int(req.units, 1, 100000)
    local price = L.int(req.price, 0, 1000000000)
    local per = L.int(req.per, 1, 100000)
    if not units or not price or not per then return { ok = false, err = "плохие числа" } end
    if self:openOf(nick) then return { ok = false, err = "busy" } end
    local bal = self:bal(nick)
    local o = { nick = nick, kind = kind, units = units, price = price, per = per, hold = 0, term = ctx.from, t = L.uptime(), info = type(req.info) == "string" and req.info:sub(1, 60) or nil }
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
    st.acc[nick] = bal - o.hold
    st.open[tx] = o
    self:save()
    return { ok = true, units = o.units, hold = o.hold, bal = st.acc[nick] }

  elseif op == "commit" then
    local o = st.open[tx]
    if not o then return self:finish(tx, { ok = true, unknown = true, used = 0 }) end
    local used = L.int(req.used, 0, o.units)
    if not used then return { ok = false, err = "плохое количество" } end
    local bal = self:bal(o.nick)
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
    st.acc[o.nick] = bal
    st.open[tx] = nil
    local res = self:finish(tx, { ok = true, used = used, amount = amount, bal = bal, kind = o.kind })
    self:save()
    L.log("БАНК", o.kind, o.nick, "tx=" .. tx, "шт=" .. used .. "/" .. o.units, "сумма=" .. amount, "баланс=" .. bal, o.info or "")
    return res

  elseif op == "owe" then -- долг предметами (не смогли выдать, а забрали)
    if not nickOk(req.nick) then return { ok = false, err = "плохой ник" } end
    local qty = L.int(req.qty, 1, 100000)
    if not qty or type(req.item) ~= "table" or type(req.item.id) ~= "string" then return { ok = false, err = "плохие данные" } end
    local list = st.owed[req.nick] or {}
    list[#list + 1] = { id = req.item.id, dmg = L.int(req.item.dmg, 0, 1000000) or 0, nbt = type(req.item.nbt) == "string" and req.item.nbt or nil,
                        label = tostring(req.item.label or req.item.id):sub(1, 40), qty = qty }
    st.owed[req.nick] = list
    local res = self:finish(tx, { ok = true })
    self:save(); L.log("БАНК: долг", req.nick, qty, req.item.id)
    return res
  elseif op == "owed" then
    return { ok = true, list = st.owed[req.nick] or {} }
  elseif op == "owedone" then
    local list = st.owed[req.nick]
    local i = L.int(req.idx, 1, 1000)
    local d = L.int(req.delivered, 0, 100000)
    if not list or not i or not list[i] or not d then return self:finish(tx, { ok = false, err = "нет такого долга" }) end
    if type(req.id) ~= "string" or list[i].id ~= req.id then return { ok = false, err = "долг изменился" } end
    list[i].qty = list[i].qty - math.min(d, list[i].qty)
    if list[i].qty <= 0 then table.remove(list, i) end
    if #list == 0 then st.owed[req.nick] = nil end
    local res = self:finish(tx, { ok = true })
    self:save()
    return res

  elseif op == "accounts" then
    local out = {}
    for n, b in pairs(st.acc) do out[#out + 1] = { n, b } end
    table.sort(out, function(a, b) return a[2] > b[2] end)
    return { ok = true, list = out }
  elseif op == "adjust" then
    local delta = L.int(req.delta, -L.MAXN, L.MAXN)
    if not nickOk(req.nick) or not delta then return { ok = false, err = "плохие данные" } end
    local nb = self:bal(req.nick) + delta
    if nb < 0 then nb = 0 end
    st.acc[req.nick] = nb
    local res = self:finish(tx, { ok = true, bal = nb })
    self:save(); L.log("БАНК: владелец", tostring(ctx.by), "изменил баланс", req.nick, delta, "->", nb)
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
