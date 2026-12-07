-- shop_trade.lua : перенос предметов игрок <-> МЭ через PIM и МЭ-интерфейс с полной проверкой.
-- Правила: перед каждым шагом проверяем, что на PIM тот же игрок; считаем до/после;
-- деньги двигаем только на РЕАЛЬНО перенесённое количество; всё пишем в журнал до переноса.
local L = require("shop_lib")
local T = {}; T.__index = T
T.MAIN_SLOTS = 36 -- 1..36 основной инвентарь (37..40 броня не трогаем)

-- o: { pim, me, dirME, dirPIM, bank = function(req)->res|nil,err, jpath, strictME=true, cap=2304, pause=1.5 }
function T.new(o)
  local self = setmetatable({}, T)
  for k, v in pairs(o) do self[k] = v end
  self.jpath = self.jpath or (L.DIR .. "journal.db")
  self.j = L.load(self.jpath, nil) or { rec = {}, queue = {} }
  self.j.rec = self.j.rec or {}; self.j.queue = self.j.queue or {}
  self.lastOp = {}
  self.cap = self.cap or 2304
  if self.strictME == nil then self.strictME = true end
  return self
end
function T:jsave()
  local ok, err = L.save(self.jpath, self.j)
  if not ok then L.log("ЖУРНАЛ: ОШИБКА ЗАПИСИ", err) end
  return ok
end

---------------------------------------------------------------- PIM
function T:who()
  if not self.pim then return nil end
  local ok, n = pcall(self.pim.getInventoryName)
  if not ok or type(n) ~= "string" or n == "" or n == "pim" then return nil end
  return n
end
function T:scan()
  local ok, all = pcall(self.pim.getAllStacks, 0)
  local out = {}
  if ok and type(all) == "table" then
    for slot = 1, T.MAIN_SLOTS do
      local s = all[slot]
      if s ~= nil then out[slot] = L.norm(s) end
    end
  else
    for slot = 1, T.MAIN_SLOTS do
      local ok2, s = pcall(self.pim.getStackInSlot, slot)
      if not ok2 then return nil, "не читается инвентарь" end
      if s ~= nil then out[slot] = L.norm(s) end
      if slot % 12 == 0 then L.yield() end
    end
  end
  return out
end
function T.count(st, fp)
  local n = 0
  for slot = 1, T.MAIN_SLOTS do local s = st[slot]; if s and L.same(s, fp) then n = n + s.qty end end
  return n
end
-- сколько предметов fp влезет в инвентарь (пустые слоты + неполные такие же стаки)
function T.space(st, fp, max, freed)
  max = max or 64
  local n = 0
  for slot = 1, T.MAIN_SLOTS do
    local s = st[slot]
    if not s or (freed and freed[slot]) then n = n + max
    elseif L.same(s, fp) then n = n + math.max(0, max - s.qty) end
  end
  return n
end
-- какие слоты станут пустыми, если забрать n предметов fp (в том же порядке, что и take)
function T.freedBy(st, fp, n)
  local fr = {}
  for slot = 1, T.MAIN_SLOTS do
    if n <= 0 then break end
    local s = st[slot]
    if s and L.same(s, fp) then
      if s.qty <= n then fr[slot] = true end
      n = n - s.qty
    end
  end
  return fr
end

---------------------------------------------------------------- МЭ
function T:meInfo(fp)
  local me = self.me
  if not me then return nil, "нет МЭ" end
  if me.getItemDetail then
    local ok, d = pcall(me.getItemDetail, L.fingerprint(fp))
    if ok then
      if d == nil then return { qty = 0, max = 64 } end
      local s = L.norm(d)
      if s then return { qty = math.max(0, s.qty), max = math.max(1, math.min(64, s.max)) } end
    end
  end
  if me.getItemsInNetwork then
    local ok, list = pcall(me.getItemsInNetwork, { name = fp.id, damage = fp.dmg })
    if not ok or type(list) ~= "table" then return nil, "МЭ не отвечает" end
    local q, mx = 0, 64
    for i = 1, (list.n or #list) do
      local s = L.norm(list[i])
      if s and s.id == fp.id and s.dmg == fp.dmg and (fp.nbt or not s.tag) then q = q + s.qty; mx = s.max end
    end
    return { qty = q, max = math.max(1, math.min(64, mx)) }
  end
  return nil, "МЭ без нужных методов"
end

---------------------------------------------------------------- журнал
function T:recPut(tx, rec) self.j.rec[tx] = rec; return self:jsave() end
function T:recDel(tx) self.j.rec[tx] = nil; return self:jsave() end
function T:enqueue(req) self.j.queue[#self.j.queue + 1] = req end
-- отправить в банк всё, что ждёт (подтверждения, долги). Повтор безопасен: у каждого запроса свой tx.
function T:flush()
  local q = self.j.queue
  local sent = 0
  while #q > 0 do
    local res = self.bank(q[1])
    if not res then self:jsave(); return false, sent end
    if not res.ok then L.log("ОЧЕРЕДЬ: банк отклонил", q[1].op, q[1].tx, res.err) end
    table.remove(q, 1); sent = sent + 1
    self:jsave()
  end
  return true, sent
end
-- восстановление после перезагрузки/сбоя: незавершённые операции закрываем по фактически записанным цифрам
function T:recover()
  local n = 0
  for tx, r in pairs(self.j.rec) do
    n = n + 1
    if r.inflight then
      L.emit("sporno", { nick = r.nick, qty = r.moved, msg = "сбой во время переноса, учтено " .. tostring(r.moved or 0) }); L.log("СПОРНО: сбой во время переноса tx=" .. tx, r.nick, "шаг до " .. r.inflight .. " шт. не подтверждён, учтено " .. (r.moved or 0))
    end
    if r.kind == "claim" then
      if (r.moved or 0) > 0 then self:enqueue({ op = "owedone", tx = tx, nick = r.nick, idx = r.idx, id = r.fp.id, delivered = r.moved }) end
    elseif r.stage == "intent" then
      self:enqueue({ op = "commit", tx = tx, used = 0 })
    else
      self:enqueue({ op = "commit", tx = tx, used = r.used or r.moved or 0 })
      if r.kind == "barter" and r.needY and (r.paid or 0) < r.needY then
        self:enqueue({ op = "owe", tx = tx .. "o", nick = r.nick, item = r.payItem, qty = r.needY - (r.paid or 0) })
      end
      if r.kind == "barter" and r.rem and r.rem > (r.back or 0) then
        self:enqueue({ op = "owe", tx = tx .. "r", nick = r.nick, item = r.fp, qty = r.rem - (r.back or 0) })
      end
    end
    self.j.rec[tx] = nil
  end
  self:jsave()
  if n > 0 then L.log("ВОССТАНОВЛЕНИЕ: закрыто операций", n) end
  return self:flush()
end

---------------------------------------------------------------- перенос
-- забрать у игрока want шт. предмета fp в МЭ. Возвращает засчитанное количество.
function T:take(nick, fp, want, tx, rec)
  local before = self:scan()
  if not before or self:who() ~= nick then return 0, "Вы сошли с PIM" end
  want = math.min(want, T.count(before, fp))
  local me0 = self:meInfo(fp)
  local moved, flag = 0, nil
  for slot = 1, T.MAIN_SLOTS do
    if moved >= want then break end
    if before[slot] and L.same(before[slot], fp) then
      if self:who() ~= nick then flag = "игрок сошёл с PIM"; break end
      local ok, cur = pcall(self.pim.getStackInSlot, slot)
      cur = ok and L.norm(cur) or nil
      if cur and L.same(cur, fp) then
        local k = math.min(cur.qty, want - moved)
        rec.inflight = k; self:recPut(tx, rec)
        local ok2, r = pcall(self.pim.pushItem, self.dirME, slot, k)
        r = ok2 and L.int(r, 0, k) or nil
        if r == nil then
          flag = "ответ PIM непонятен"; rec.moved = moved; rec.inflight = k; self:recPut(tx, rec); break
        end
        moved = moved + r
        rec.moved = moved; rec.inflight = nil; self:recPut(tx, rec)
        if r < k then flag = "МЭ не приняла (переполнена?)"; break end
      end
    end
  end
  -- Засчитываем только по двум серверным источникам: ответ pushItem и сколько пропало у игрока (повторное чтение PIM).
  -- МЭ — только дополнительный сигнал: владелец может сразу забрать деньги из МЭ, это не должно уменьшать баланс.
  local credited = moved
  local after = self:scan()
  local dec
  if after and self:who() == nick then dec = math.max(0, T.count(before, fp) - T.count(after, fp)) end
  if dec and dec ~= moved then
    credited = math.max(0, math.min(moved, dec))
    L.emit("sporno", { nick = nick, item = L.key(fp), qty = credited, msg = "СПОРНО: pushItem " .. moved .. ", у игрока пропало " .. dec .. ", засчитано " .. credited })
    L.log("СПОРНО: pushItem вернул", moved, ", у игрока пропало", dec, "— засчитано", credited, L.key(fp), "tx=" .. tx)
    flag = (flag and (flag .. "; ") or "") .. "расхождение передано владельцу"
  end
  local me1 = me0 and self:meInfo(fp)
  if me0 and me1 then
    local delta = me1.qty - me0.qty
    if delta < credited then
      L.emit("sporno", { nick = nick, item = L.key(fp), qty = credited, msg = "ПРОВЕРИТЬ: в МЭ пришло меньше: " .. delta .. " из " .. credited .. " (возможно, владелец/автоматика забрали)" })
      L.log("ПРОВЕРИТЬ: в МЭ пришло меньше:", delta, "из", credited, L.key(fp), "tx=" .. tx, "— баланс не уменьшен")
    end
  end
  rec.used = credited; rec.inflight = nil; self:recPut(tx, rec)
  return credited, flag
end
-- выдать игроку want шт. fp из МЭ. Возвращает реально выданное.
function T:give(nick, fp, want, tx, rec, field)
  field = field or "moved"
  local info = self:meInfo(fp)
  if not info then return 0, "МЭ не отвечает" end
  want = math.min(want, info.qty)
  local startGot, flag = rec[field] or 0, nil
  local got = startGot
  local target = startGot + want
  local inv0 = self:scan()
  while got < target do
    if self:who() ~= nick then flag = "игрок сошёл с PIM"; break end
    local k = math.min(info.max, target - got)
    rec.inflight = k; self:recPut(tx, rec)
    local ok, r = pcall(self.me.exportItem, L.fingerprint(fp), self.dirPIM, k)
    local n = 0
    if ok and type(r) == "table" then n = L.int(r.size, 0, k) or 0 elseif ok and type(r) == "number" then n = L.int(r, 0, k) or 0 end
    got = got + n
    rec[field] = got; rec.inflight = nil; self:recPut(tx, rec)
    if n < k then flag = (n == 0 and "нет места в инвентаре" or "выдано частично"); break end
    L.yield()
  end
  -- списание/долг считаем по тому, что реально пришло в инвентарь игрока
  local thisExport = got - startGot
  local delivered = thisExport
  local inv1 = inv0 and self:scan()
  if inv0 and inv1 and self:who() == nick then
    local arrived = math.max(0, T.count(inv1, fp) - T.count(inv0, fp))
    if arrived < thisExport then
      L.emit("sporno", { nick = nick, item = L.key(fp), qty = arrived, msg = "СПОРНО: выдача — МЭ отправила " .. thisExport .. ", у игрока прибавилось " .. arrived })
      L.log("СПОРНО: выдача", L.key(fp), "exportItem", thisExport, "у игрока прибавилось", arrived, "tx=" .. tx)
      delivered = arrived
      flag = (flag and (flag .. "; ") or "") .. "расхождение передано владельцу"
    end
  end
  rec[field] = startGot + delivered
  return delivered, flag
end

---------------------------------------------------------------- сервис
function T:pace(nick)
  local now = L.uptime()
  local t = self.lastOp[nick]
  if t and now - t < (self.pause or 1.5) then return false end
  self.lastOp[nick] = now
  return true
end
function T:pre(nick)
  if not self.pim then return nil, "PIM не подключён" end
  if not self.me then return nil, "МЭ не подключена" end
  if self:who() ~= nick then return nil, "Встаньте на PIM" end
  if not self:pace(nick) then return nil, "Слишком часто, подождите секунду" end
  local okq = self:flush()
  if not okq then return nil, "Нет связи с банком" end
  return true
end
function T:begin(tx, rec, req)
  rec.stage = "intent"
  if not self:recPut(tx, rec) then return nil, "Ошибка записи журнала" end
  req.op = "begin"; req.tx = tx
  local res, err = self.bank(req)
  if not res then
    self:enqueue({ op = "commit", tx = tx, used = 0 }); self:recDel(tx)
    return nil, "Нет связи с банком"
  end
  if not res.ok then
    self:recDel(tx)
    if res.err == "busy" then return nil, "У вас уже идёт операция на другом терминале" end
    return nil, res.err or "Банк отказал"
  end
  rec.stage = "moving"; rec.units = res.units
  self:recPut(tx, rec)
  return res
end
function T:finish(tx, rec, used, extra)
  self:enqueue({ op = "commit", tx = tx, used = used })
  for _, r in ipairs(extra or {}) do self:enqueue(r) end
  self:recDel(tx)
  local ok = self:flush()
  return ok
end

---------------------------------------------------------------- лимиты (для экрана «сколько можно»)
-- покупка: сколько пачек можно максимум и почему
function T:buyLimit(nick, e, bal)
  local st = self:scan(); if not st then return 0, "Встаньте на PIM" end
  local info = self:meInfo(e.fp); if not info then return 0, "МЭ не отвечает" end
  local stock = math.max(0, info.qty - (e.keep or 0))
  local space = T.space(st, e.fp, info.max)
  local per = e.per
  local lim = {
    { math.floor(stock / per), "в наличии только " .. L.fmt(stock) .. " шт." },
    { math.floor(space / per), "в инвентаре место только на " .. L.fmt(space) .. " шт." },
    { e.price > 0 and math.floor(bal / e.price) or math.huge, "денег хватает на " .. L.fmt(e.price > 0 and math.floor(bal / e.price) * per or 0) .. " шт." },
    { math.floor(math.min(self.cap, e.max or self.cap) / per), "за раз не больше " .. L.fmt(math.min(self.cap, e.max or self.cap)) .. " шт." },
  }
  local best, why = math.huge, nil
  for _, l in ipairs(lim) do if l[1] < best then best, why = l[1], l[2] end end
  return math.max(0, best), why, stock, info.max
end
-- варианты оплаты скупки (новый формат e.pays, старый — один e.pay)
function T.options(e)
  if type(e) ~= "table" then return {} end
  if type(e.pays) == "table" and #e.pays > 0 then return e.pays end
  if type(e.pay) == "table" then return { e.pay } end
  return {}
end
local function cp(fp)
  if type(fp) ~= "table" then return nil end
  return { id = fp.id, dmg = fp.dmg, nbt = fp.nbt, label = fp.label, strictLabel = fp.strictLabel }
end
-- снимок условий варианта оплаты + партии: расчёт и восстановление идут по нему
function T.snapshot(e, idx)
  local p = T.options(e)[idx]
  if not p then return nil end
  local snap = { idx = idx, lot = e.lot, amount = p.amount, kind = p.kind == "item" and "item" or "bal" }
  if snap.kind == "item" then snap.fp = cp(p.fp); snap.keep = p.keep or 0
  else snap.cur = tostring(p.cur or "1") end
  return snap
end
function T.sameSnap(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  if a.kind ~= b.kind or a.amount ~= b.amount or a.lot ~= b.lot then return false end
  if a.kind == "item" then return L.key(a.fp or {}) == L.key(b.fp or {}) and (a.keep or 0) == (b.keep or 0) end
  return tostring(a.cur or "1") == tostring(b.cur or "1")
end

-- скупка: сколько партий товара игрок может сдать (без учёта оплаты)
function T:sellBaseLimit(nick, e, limitLeft)
  local st = self:scan(); if not st then return 0, "Встаньте на PIM" end
  local have = T.count(st, e.fp)
  local lot = e.lot
  local lots, why = math.floor(have / lot), "у вас " .. L.fmt(have) .. " шт."
  local function cut(n, w) if n < lots then lots, why = math.max(0, n), w end end
  cut(math.floor(self.cap / lot), "за раз не больше " .. L.fmt(self.cap) .. " шт.")
  if limitLeft then cut(math.floor(limitLeft / lot), "магазину осталось купить " .. L.fmt(limitLeft) .. " шт.") end
  if (e.stopAt or 0) > 0 then
    local ix = self:meInfo(e.fp); if not ix then return 0, "МЭ не отвечает" end
    cut(math.floor(math.max(0, e.stopAt - ix.qty) / lot), "склад этого товара полон")
  end
  return lots, why, have
end
-- сколько из lots партий может оплатить вариант p (предмет из МЭ). Для баланса — без ограничения.
-- возвращает lots, причина ("stock"|"space"|nil), доступно на складе оплаты
function T:payLimit(nick, e, p, lots)
  if type(p) ~= "table" or p.kind ~= "item" then return lots, nil, nil end
  local st = self:scan(); if not st then return 0, "pim" end
  local iy = self:meInfo(p.fp); if not iy then return 0, "me" end
  local stockY = math.max(0, iy.qty - (p.keep or 0))
  local why
  local byStock = math.floor(stockY / p.amount)
  if byStock < lots then lots, why = math.max(0, byStock), "stock" end
  while lots > 0 do
    local fr = T.freedBy(st, e.fp, lots * e.lot)
    if T.space(st, p.fp, iy.max, fr) >= lots * p.amount then break end
    lots = lots - 1; why = why or "space"
  end
  return lots, why, stockY
end
-- скупка: сколько партий можно сдать. optIdx — вариант оплаты; без него — лучший из вариантов
function T:sellLimit(nick, e, limitLeft, optIdx)
  local lots, why, have = self:sellBaseLimit(nick, e, limitLeft)
  if lots < 1 then return lots, why, have end
  local opts = T.options(e)
  local function label(p) return (p and p.fp and p.fp.label) or "оплаты" end
  if optIdx then
    local l, w = self:payLimit(nick, e, opts[optIdx], lots)
    if l < lots then lots, why = l, (w == "space" and "нет места в инвентаре для оплаты" or ("у магазина мало " .. label(opts[optIdx]))) end
    return lots, why, have
  end
  local best, bwhy = 0, nil
  for _, p in ipairs(opts) do
    local l, w = self:payLimit(nick, e, p, lots)
    if l > best then best = l end
    if l < lots and not bwhy then bwhy = w == "space" and "нет места в инвентаре для оплаты" or ("у магазина мало " .. label(p)) end
  end
  if #opts == 0 then best = lots end
  if best < lots then lots, why = best, bwhy or why end
  return lots, why, have
end
-- для экрана выбора оплаты: статус каждого варианта для выбранного числа партий
function T:optionStatus(nick, e, lots)
  local out = {}
  for i, p in ipairs(T.options(e)) do
    local l, w, stockY = self:payLimit(nick, e, p, lots)
    out[i] = { idx = i, pay = p, lots = l, ok = l >= lots, why = w, stock = stockY }
  end
  return out
end

---------------------------------------------------------------- операции
-- ВНЕСТИ ДЕНЬГИ: n штук предмета «Деньги»
function T:deposit(nick, money, n)
  local ok, err = self:pre(nick); if not ok then return { ok = false, msg = err } end
  n = L.int(n, 1, self.cap); if not n then return { ok = false, msg = "Неверное число" } end
  if type(money) ~= "table" or type(money.fp) ~= "table" then return { ok = false, msg = "Владелец ещё не выбрал предмет для этой валюты" } end
  local st = self:scan(); if not st then return { ok = false, msg = "Встаньте на PIM" } end
  local have = T.count(st, money.fp)
  if have < 1 then return { ok = false, msg = "У вас нет подходящих «" .. (money.fp.label or "денег") .. "» (подделки, переименованные и повреждённые не принимаются)" } end
  if n > have then return { ok = false, msg = "У вас только " .. L.fmt(have) .. " шт. «" .. (money.fp.label or "") .. "». Больше внести нельзя." } end
  local cur = tostring(money.cur or "1")
  local rate = money.value or 1
  local tx = L.newId()
  local rec = { kind = "dep", nick = nick, fp = money.fp, want = n, cur = cur }
  local res, e2 = self:begin(tx, rec, { kind = "dep", nick = nick, price = rate, per = 1, units = n, cur = cur, info = "внесение " .. (money.name or money.fp.label or "") })
  if not res then return { ok = false, msg = e2 } end
  local got, flag = self:take(nick, money.fp, res.units, tx, rec)
  local sent = self:finish(tx, rec, got)
  local unit = money.short or ""
  local msg = "Внесено " .. L.fmt(got) .. " шт. «" .. (money.fp.label or "") .. "» = " .. L.fmt(got * rate) .. " " .. unit
  if got < n and flag and flag:find("расхождение") then msg = "Зачислено " .. L.fmt(got * rate) .. " " .. unit .. ", расхождение передано владельцу" end
  if flag then msg = msg .. " (" .. flag .. ")" end
  if not sent then msg = msg .. ". Нет связи с банком: зачислим, как только связь вернётся" end
  return { ok = got > 0, msg = msg, got = got }
end
-- КУПИТЬ: packs пачек товара e (или ВЫВЕСТИ ДЕНЬГИ: e = {fp=деньги, price=value, per=1})
function T:buy(nick, e, packs, bal)
  local ok, err = self:pre(nick); if not ok then return { ok = false, msg = err } end
  packs = L.int(packs, 1, self.cap); if not packs then return { ok = false, msg = "Неверное число" } end
  local max, why = self:buyLimit(nick, e, bal or L.MAXN)
  if packs > max then return { ok = false, msg = max > 0 and ("Можно максимум " .. L.fmt(max * e.per) .. " шт.: " .. why) or ("Нельзя: " .. why), max = max } end
  local units = packs * e.per
  local tx = L.newId()
  local cur = tostring(e.cur or "1")
  local rec = { kind = "buy", nick = nick, fp = e.fp, want = units, cur = cur }
  local res, e2 = self:begin(tx, rec, { kind = "buy", nick = nick, price = e.price, per = e.per, units = units, cur = cur, info = e.wd and "wd" or e.fp.label })
  if not res then return { ok = false, msg = e2 } end
  local got, flag = self:give(nick, e.fp, res.units, tx, rec)
  local sent = self:finish(tx, rec, got)
  local paid = L.ceilDiv(got * e.price, e.per)
  local msg = "Выдано " .. L.fmt(got) .. " шт. " .. (e.fp.label or "") .. ", списано " .. L.fmt(paid)
  if got < res.units then msg = msg .. ". Не выдано " .. L.fmt(res.units - got) .. " шт. — за них деньги не списаны" .. (flag and (" (" .. flag .. ")") or "") end
  if not sent then msg = msg .. ". Банк недоступен: расчёт завершится автоматически" end
  return { ok = got > 0, msg = msg, got = got }
end
-- СКУПКА: игрок сдаёт lots партий товара e.fp, получает баланс или предмет pay.fp
-- optIdx — выбранный вариант оплаты; shown — снимок условий, который видел покупатель (если условия изменились — отказ)
function T:sell(nick, e, lots, limitLeft, optIdx, shown)
  local ok, err = self:pre(nick); if not ok then return { ok = false, msg = err } end
  lots = L.int(lots, 1, self.cap); if not lots then return { ok = false, msg = "Неверное число" } end
  optIdx = optIdx or 1
  local snap = T.snapshot(e, optIdx)
  if not snap then return { ok = false, msg = "Такого варианта оплаты больше нет" } end
  if shown and not T.sameSnap(shown, snap) then return { ok = false, msg = "Условия скупки изменились. Посмотрите ещё раз." } end
  local max, why = self:sellLimit(nick, e, limitLeft, optIdx)
  if lots > max then return { ok = false, msg = max > 0 and ("Можно сдать максимум " .. L.fmt(max * e.lot) .. " шт.: " .. why) or ("Нельзя: " .. why), max = max } end
  local units = lots * e.lot
  local barter = snap.kind == "item"
  local pay = { kind = snap.kind, amount = snap.amount, fp = snap.fp, cur = snap.cur or "1" }
  local tx = L.newId()
  local rec = { kind = barter and "barter" or "sell", nick = nick, fp = e.fp, want = units, opt = optIdx, snap = snap, cur = pay.cur }
  local res, e2 = self:begin(tx, rec, { kind = barter and "barter" or "sell", nick = nick, price = barter and 0 or pay.amount, per = e.lot,
    units = units, cur = pay.cur, lkey = "s:" .. L.key(e.fp), lmax = e.maxTotal or 0, info = "скупка " .. (e.fp.label or "") .. " [вариант " .. optIdx .. "]" })
  if not res then return { ok = false, msg = e2 } end
  local grantedLots = math.floor(res.units / e.lot)
  if grantedLots < 1 then self:finish(tx, rec, 0); return { ok = false, msg = "Лимит скупки исчерпан" } end
  local taken, flag = self:take(nick, e.fp, grantedLots * e.lot, tx, rec)
  if not barter then
    local sent = self:finish(tx, rec, taken)
    local paid = math.floor(taken * pay.amount / e.lot)
    local msg = "Принято " .. L.fmt(taken) .. " шт., начислено " .. L.fmt(paid)
    if flag then msg = msg .. " (" .. flag .. ")" end
    if not sent then msg = msg .. ". Банк недоступен: начислим автоматически" end
    return { ok = taken > 0, msg = msg, got = taken }
  end
  -- бартер: за каждую целую партию выдаём оплату из МЭ, остаток неполной партии возвращаем
  local paidLots = math.floor(taken / e.lot)
  local rem = taken - paidLots * e.lot
  local needY = paidLots * pay.amount
  rec.needY = needY; rec.payItem = pay.fp; rec.paid = 0; rec.used = taken; self:recPut(tx, rec)
  local gotY = 0
  if needY > 0 then gotY = self:give(nick, pay.fp, needY, tx, rec, "paid") end
  local extra = {}
  local msg = "Принято " .. L.fmt(taken) .. " шт., выдано " .. L.fmt(gotY) .. " шт. " .. (pay.fp.label or "")
  if gotY < needY then
    extra[#extra + 1] = { op = "owe", tx = tx .. "o", nick = nick, item = pay.fp, qty = needY - gotY }
    msg = msg .. ". Не влезло " .. L.fmt(needY - gotY) .. " шт. — записано в «Забрать долг»"
  end
  if rem > 0 then
    rec.rem = rem; rec.back = 0
    local back = self:give(nick, e.fp, rem, tx, rec, "back")
    if back < rem then extra[#extra + 1] = { op = "owe", tx = tx .. "r", nick = nick, item = e.fp, qty = rem - back } end
    rec.used = taken - back
    msg = msg .. ". Неполная партия возвращена: " .. L.fmt(back) .. " шт."
  end
  rec.needY = nil; rec.rem = nil -- всё учтено (долги ушли в очередь вместе с подтверждением)
  local sent = self:finish(tx, rec, rec.used, extra)
  if not sent then msg = msg .. ". Банк недоступен: учёт завершится автоматически" end
  return { ok = taken > 0, msg = msg, got = taken }
end
-- ЗАБРАТЬ ДОЛГ
function T:claim(nick, list)
  local ok, err = self:pre(nick); if not ok then return { ok = false, msg = err } end
  local total = 0
  for i = #list, 1, -1 do
    local d = list[i]
    local fp = { id = d.id, dmg = d.dmg, nbt = d.nbt, label = d.label }
    local tx = L.newId()
    local rec = { kind = "claim", nick = nick, fp = fp, stage = "claim", idx = i }
    self:recPut(tx, rec)
    local got = self:give(nick, fp, d.qty, tx, rec)
    if got > 0 then self:enqueue({ op = "owedone", tx = tx, nick = nick, idx = i, id = d.id, delivered = got }); total = total + got end
    self:recDel(tx) -- очередь и журнал сохраняются одной записью
    if got < d.qty then break end
  end
  self:flush()
  return { ok = total > 0, msg = total > 0 and ("Выдано " .. L.fmt(total) .. " шт.") or "Нет места в инвентаре" }
end
return T
