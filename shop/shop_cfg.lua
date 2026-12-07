-- shop_cfg.lua : настройки магазина (товары, скупка, деньги, владельцы, ПК сети).
-- Меняются только операциями C.apply — одинаково на главном ПК и при импорте с дискеты.
local L = require("shop_lib")
local C = {}

function C.default()
  return { ver = 1, schema = 2, name = "ПК ШОП", unit = "эм", owners = {}, money = nil, goods = {}, scupka = {},
           cap = 2304, strictME = true, nodes = {}, nextId = 1,
           saver = { on = true, text = "WARP SKUP", blink = true, fill = 0x9933FF, shadow = 0xFFFFFF, period = 1 } }
end
local function fpOk(fp)
  if type(fp) ~= "table" or type(fp.id) ~= "string" or #fp.id > 100 then return nil end
  local dmg = L.int(fp.dmg, 0, 100000); if not dmg then return nil end
  local r = { id = fp.id, dmg = dmg, label = tostring(fp.label or fp.id):sub(1, 40) }
  if type(fp.nbt) == "string" and fp.nbt ~= "" then r.nbt = fp.nbt:sub(1, 64) end
  if fp.strictLabel then r.strictLabel = true end
  return r
end
C.fpOk = fpOk
local function find(list, id) for i, e in ipairs(list) do if e.id == id then return i, e end end end
C.find = find
function C.isOwner(cfg, nick)
  local k = L.nickKey(nick)
  if not k then return false end
  for _, o in ipairs(cfg.owners) do if L.nickKey(o) == k then return true end end
  return false
end


C.MAX_CUR = 6
-- цены товара: e.prices = { {cur="1", price=10}, ... } — покупатель выбирает, чем платить.
local function normPrices(list, legacyPrice)
  local out, seen = {}, {}
  if type(list) == "table" and #list > 0 then
    for _, r in ipairs(list) do
      if type(r) == "table" then
        local pr = L.int(r.price, 0, 1000000000)
        local c = tostring(L.int(r.cur, 1, 1000) or 1)
        if not pr then return nil, "цена — целое число" end
        if not seen[c] then seen[c] = true; out[#out + 1] = { cur = c, price = pr } end
      end
    end
  end
  if #out == 0 then out[1] = { cur = "1", price = legacyPrice } end
  if #out > C.MAX_CUR then return nil, "слишком много валют в цене" end
  return out
end
C.MAX_OPTS = 6
-- варианты оплаты скупки: e.pays = { {kind="bal"|"item", amount=, fp=, keep=}, ... }, до 6.
-- Старый формат (один e.pay) переносится автоматически.
local function normPay(pay, soldFp)
  if type(pay) ~= "table" then return nil, "не выбрана оплата" end
  local amount = L.int(pay.amount, 1, 1000000000); if not amount then return nil, "оплата — целое число больше 0" end
  local p = { kind = pay.kind == "item" and "item" or "bal", amount = amount }
  if p.kind == "bal" then p.cur = tostring(L.int(pay.cur, 1, 1000) or 1) end
  if p.kind == "item" then
    p.fp = fpOk(pay.fp); if not p.fp then return nil, "плохой предмет оплаты" end
    if soldFp and L.key(p.fp) == L.key(soldFp) then return nil, "нельзя платить тем же предметом" end
    p.keep = L.int(pay.keep or 0, 0, L.MAXN) or 0
  end
  return p
end
C.normPay = normPay

local function samePay(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  if (a.kind == "item") ~= (b.kind == "item") then return false end
  if a.kind == "item" and L.key(a.fp or {}) ~= L.key(b.fp or {}) then return false end
  if a.kind ~= "item" and tostring(a.cur or "1") ~= tostring(b.cur or "1") then return false end
  return true
end

function C.migrate(cfg)
  if type(cfg) ~= "table" then return cfg end
  local changed = false
  for _, e in ipairs(type(cfg.scupka) == "table" and cfg.scupka or {}) do
    if type(e.pays) ~= "table" or #e.pays == 0 then
      if type(e.pay) == "table" then e.pays = { e.pay }; changed = true end
    end
    if type(e.pays) == "table" and #e.pays > 0 then e.pay = e.pays[1] end
  end
  -- валюты: первая всегда «Эмы» (коротко «эм»); предмет для внесения выбирает владелец из списка МЭ (если в старом конфиге был cfg.money — берём его)
  if type(cfg.currencies) ~= "table" or #cfg.currencies == 0 then
    local c1 = { id = "1", name = "Эмы", short = (type(cfg.unit) == "string" and cfg.unit ~= "" and cfg.unit) or "эм" }
    if type(cfg.money) == "table" and type(cfg.money.fp) == "table" then c1.fp = cfg.money.fp end
    cfg.currencies = { c1 }
    cfg.nextCur = 2
    changed = true
  end
  for _, c in ipairs(cfg.currencies) do c.id = tostring(c.id) end
  cfg.nextCur = cfg.nextCur or (#cfg.currencies + 1)
  if cfg.withdraw == nil then cfg.withdraw = false end
  for _, e in ipairs(type(cfg.goods) == "table" and cfg.goods or {}) do
    if type(e.prices) ~= "table" or #e.prices == 0 then
      e.prices = { { cur = "1", price = e.price or 0 } }; changed = true
    end
    for _, pr in ipairs(e.prices) do pr.cur = tostring(pr.cur or "1") end
    e.price = e.prices[1].price
  end
  for _, e in ipairs(type(cfg.scupka) == "table" and cfg.scupka or {}) do
    for _, p in ipairs(C.pays(e)) do if p.kind ~= "item" then p.cur = tostring(p.cur or "1") end end
  end
  if cfg.schema ~= 2 then cfg.schema = 2; changed = true end
  return cfg, changed
end

function C.cur(cfg, id)
  id = tostring(id or "1")
  for _, c in ipairs(cfg.currencies or {}) do if c.id == id then return c end end
  return nil
end
function C.curName(cfg, id) local c = C.cur(cfg, id); return c and c.name or ("валюта " .. tostring(id)) end
function C.curShort(cfg, id) local c = C.cur(cfg, id); return c and (c.short or c.name) or "" end
function C.prices(e)
  if type(e.prices) == "table" and #e.prices > 0 then return e.prices end
  return { { cur = "1", price = e.price or 0 } }
end

function C.pays(e)
  if type(e) ~= "table" then return {} end
  if type(e.pays) == "table" and #e.pays > 0 then return e.pays end
  if type(e.pay) == "table" then return { e.pay } end
  return {}
end

-- возвращает true или nil, "ошибка"
function C.apply(cfg, op)
  if type(op) ~= "table" then return nil, "плохая операция" end
  local k = op.op
  if k == "good_add" then
    local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
    if fp.nbt == nil and op.tag then return nil, "предметы с NBT (зачарованные, переименованные) продавать нельзя" end
    local price, per = L.int(op.price, 0, 1000000000), L.int(op.per or 1, 1, 2304)
    if not price or not per then return nil, "цена и пачка — целые числа" end
    for _, e in ipairs(cfg.goods) do if L.key(e.fp) == L.key(fp) then return nil, "этот товар уже есть (№" .. e.id .. ")" end end
    if #cfg.goods >= 200 then return nil, "слишком много товаров" end
    local prices, perr = normPrices(op.prices, price)
    if not prices then return nil, perr end
    local e = { id = cfg.nextId, fp = fp, price = prices[1].price, prices = prices, per = per, keep = L.int(op.keep or 0, 0, L.MAXN) or 0, max = L.int(op.max or 0, 0, 100000) or 0 }
    if e.max == 0 then e.max = nil end
    cfg.nextId = cfg.nextId + 1
    cfg.goods[#cfg.goods + 1] = e
  elseif k == "good_set" or k == "sc_set" then
    local list = k == "good_set" and cfg.goods or cfg.scupka
    local _, e = find(list, op.id); if not e then return nil, "нет такого номера" end
    local f = op.field
    local allowed = k == "good_set" and { price = { 0, 1000000000 }, per = { 1, 2304 }, keep = { 0, L.MAXN }, max = { 0, 100000 } }
      or { lot = { 1, 2304 }, amount = { 1, 1000000000 }, maxTotal = { 0, L.MAXN }, stopAt = { 0, L.MAXN }, keep = { 0, L.MAXN } }
    if not allowed[f] then return nil, "нельзя менять " .. tostring(f) end
    local v = L.int(op.value, allowed[f][1], allowed[f][2]); if not v then return nil, "неверное число" end
    if f == "amount" or (f == "keep" and k == "sc_set") then
      local pays = C.pays(e)
      local idx = L.int(op.idx or 1, 1, #pays)
      local p = idx and pays[idx]; if not p then return nil, "нет такого варианта оплаты" end
      if f == "keep" and p.kind ~= "item" then return nil, "запас бывает только у оплаты предметом" end
      p[f] = v
      e.pays = pays; e.pay = pays[1]
    elseif f == "max" then e.max = v > 0 and v or nil else e[f] = v end
  elseif k == "good_del" or k == "sc_del" then
    local list = k == "good_del" and cfg.goods or cfg.scupka
    local i = find(list, op.id); if not i then return nil, "нет такого номера" end
    table.remove(list, i)
  elseif k == "sc_add" then
    local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
    if op.tag and not fp.nbt then return nil, "предметы с NBT скупать нельзя" end
    local lot = L.int(op.lot, 1, 2304); if not lot then return nil, "партия — целое число" end
    local pays = {}
    local src = type(op.pays) == "table" and #op.pays > 0 and op.pays or { op.pay }
    for _, raw in ipairs(src) do
      local p, perr = normPay(raw, fp); if not p then return nil, perr end
      for _, q in ipairs(pays) do if samePay(p, q) then return nil, "такой вариант оплаты уже есть" end end
      pays[#pays + 1] = p
    end
    if #pays > C.MAX_OPTS then return nil, "не больше " .. C.MAX_OPTS .. " вариантов оплаты" end
    for _, e in ipairs(cfg.scupka) do if L.key(e.fp) == L.key(fp) then return nil, "этот предмет уже скупается (№" .. e.id .. ")" end end
    if #cfg.scupka >= 200 then return nil, "слишком много позиций" end
    cfg.scupka[#cfg.scupka + 1] = { id = cfg.nextId, fp = fp, lot = lot, pay = pays[1], pays = pays, maxTotal = L.int(op.maxTotal or 0, 0, L.MAXN) or 0,
      stopAt = L.int(op.stopAt or 0, 0, L.MAXN) or 0 }
    cfg.nextId = cfg.nextId + 1
  elseif k == "sc_opt_add" then
    local _, e = find(cfg.scupka, op.id); if not e then return nil, "нет такого номера" end
    local pays = C.pays(e)
    if #pays >= C.MAX_OPTS then return nil, "не больше " .. C.MAX_OPTS .. " вариантов оплаты" end
    local p, perr = normPay(op.pay, e.fp); if not p then return nil, perr end
    for _, q in ipairs(pays) do if samePay(p, q) then return nil, "такой вариант оплаты уже есть" end end
    pays[#pays + 1] = p
    e.pays = pays; e.pay = pays[1]
  elseif k == "sc_opt_del" then
    local _, e = find(cfg.scupka, op.id); if not e then return nil, "нет такого номера" end
    local pays = C.pays(e)
    local idx = L.int(op.idx, 1, #pays); if not idx then return nil, "нет такого варианта оплаты" end
    if #pays <= 1 then return nil, "нельзя удалить последний вариант оплаты" end
    table.remove(pays, idx)
    e.pays = pays; e.pay = pays[1]
  elseif k == "money_set" then
    local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
    fp.strictLabel = op.fromPim == true or nil
    local v = L.int(op.value or 1, 1, 1000000); if not v then return nil, "цена денег — целое число" end
    cfg.money = { fp = fp, value = v }
    C.migrate(cfg)
    cfg.currencies[1].fp = fp
  elseif k == "cur_add" then
    C.migrate(cfg)
    if #cfg.currencies >= C.MAX_CUR then return nil, "не больше " .. C.MAX_CUR .. " валют" end
    local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
    if fp.nbt == nil and op.tag then return nil, "предметы с NBT не могут быть валютой" end
    for _, c in ipairs(cfg.currencies) do if c.fp and L.key(c.fp) == L.key(fp) then return nil, "этот предмет уже валюта («" .. c.name .. "»)" end end
    local name = type(op.name) == "string" and op.name:sub(1, 30) or ""
    if name == "" then name = fp.label end
    local short = type(op.short) == "string" and op.short:sub(1, 12) or ""
    if short == "" then short = name end
    cfg.currencies[#cfg.currencies + 1] = { id = tostring(cfg.nextCur), name = name, short = short, fp = fp }
    cfg.nextCur = cfg.nextCur + 1
  elseif k == "cur_set" then
    C.migrate(cfg)
    local c = C.cur(cfg, op.id); if not c then return nil, "нет такой валюты" end
    if op.name ~= nil then
      if type(op.name) ~= "string" or #op.name < 1 or #op.name > 30 then return nil, "название 1..30 символов" end
      c.name = op.name
    end
    if op.short ~= nil then
      if type(op.short) ~= "string" or #op.short < 1 or #op.short > 12 then return nil, "короткое имя 1..12 символов" end
      c.short = op.short
      if c.id == "1" then cfg.unit = op.short end
    end
    if op.fp ~= nil then
      local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
      for _, o in ipairs(cfg.currencies) do if o ~= c and o.fp and L.key(o.fp) == L.key(fp) then return nil, "этот предмет уже валюта" end end
      fp.strictLabel = op.fromPim == true or fp.strictLabel
      c.fp = fp
      if c.id == "1" then cfg.money = { fp = fp, value = (cfg.money and cfg.money.value) or 1 } end
    end
  elseif k == "cur_del" then
    C.migrate(cfg)
    local id = tostring(op.id)
    if id == "1" then return nil, "основную валюту «Эмы» удалить нельзя" end
    for _, e in ipairs(cfg.goods) do for _, pr in ipairs(C.prices(e)) do if pr.cur == id then return nil, "валюта используется в цене товара №" .. e.id end end end
    for _, e in ipairs(cfg.scupka) do for _, pp in ipairs(C.pays(e)) do if pp.kind ~= "item" and tostring(pp.cur or "1") == id then return nil, "валюта используется в скупке №" .. e.id end end end
    for i, c in ipairs(cfg.currencies) do if c.id == id then table.remove(cfg.currencies, i); break end end
  elseif k == "good_price" then
    local _, e = find(cfg.goods, op.id); if not e then return nil, "нет такого номера" end
    C.migrate(cfg)
    local c = tostring(L.int(op.cur, 1, 1000) or 1)
    if not C.cur(cfg, c) then return nil, "нет такой валюты" end
    local prices = C.prices(e)
    local at
    for i, pr in ipairs(prices) do if pr.cur == c then at = i end end
    if op.del then
      if not at then return nil, "этой валюты нет в цене" end
      if #prices <= 1 then return nil, "у товара должна остаться хотя бы одна цена" end
      table.remove(prices, at)
    else
      local v = L.int(op.price, 0, 1000000000); if not v then return nil, "цена — целое число" end
      if at then prices[at].price = v
      else
        if #prices >= C.MAX_CUR then return nil, "слишком много валют в цене" end
        prices[#prices + 1] = { cur = c, price = v }
      end
    end
    e.prices = prices; e.price = prices[1].price
  elseif k == "set" then
    local key, v = op.key, op.value
    if key == "unit" or key == "name" then
      if type(v) ~= "string" or #v < 1 or #v > 30 then return nil, "текст 1..30 символов" end
      cfg[key] = v
    elseif key == "cap" then v = L.int(v, 1, 100000); if not v then return nil, "неверное число" end cfg.cap = v
    elseif key == "strictME" then cfg.strictME = v == true
    elseif key == "withdraw" then cfg.withdraw = v == true
    elseif key == "minLog" then v = L.int(v, 0, 1000000000); if not v then return nil, "неверное число" end cfg.minLog = v
    else return nil, "неизвестная настройка" end
  elseif k == "owner_add" then
    if type(op.nick) ~= "string" or not op.nick:match("^[%w_]+$") or #op.nick > 32 then return nil, "плохой ник" end
    if not C.isOwner(cfg, op.nick) then cfg.owners[#cfg.owners + 1] = op.nick end
  elseif k == "owner_del" then
    if #cfg.owners <= 1 then return nil, "нельзя удалить последнего владельца" end
    local k = L.nickKey(op.nick)
    for i, o in ipairs(cfg.owners) do if L.nickKey(o) == k then table.remove(cfg.owners, i); break end end
  elseif k == "node_add" then
    if type(op.addr) ~= "string" or #op.addr ~= 36 then return nil, "плохой адрес" end
    local role = (op.role == "admin" or op.role == "terminal" or op.role == "log") and op.role or "terminal"
    cfg.nodes[op.addr] = { role = role, name = tostring(op.name or role):sub(1, 20) }
  elseif k == "node_del" then
    cfg.nodes[tostring(op.addr)] = nil
  elseif k == "import" then
    local src = op.cfg
    if type(src) ~= "table" or type(src.goods) ~= "table" or type(src.scupka) ~= "table" then return nil, "файл не похож на настройки шопа" end
    local n = C.default()
    n.owners = cfg.owners; n.nodes = cfg.nodes
    for _, o in ipairs(type(src.owners) == "table" and src.owners or {}) do C.apply(n, { op = "owner_add", nick = o }) end
    if src.money then C.apply(n, { op = "money_set", fp = src.money.fp, value = src.money.value }) end
    C.migrate(n)
    if type(src.currencies) == "table" then
      for i, c in ipairs(src.currencies) do
        if i == 1 then
          C.apply(n, { op = "cur_set", id = "1", name = c.name, short = c.short, fp = c.fp })
        elseif c.fp then
          C.apply(n, { op = "cur_add", fp = c.fp, name = c.name, short = c.short })
        end
      end
    end
    for _, e in ipairs(src.goods) do C.apply(n, { op = "good_add", fp = e.fp, price = e.price, prices = e.prices, per = e.per, keep = e.keep, max = e.max }) end
    n.withdraw = src.withdraw == true
    for _, e in ipairs(src.scupka) do C.apply(n, { op = "sc_add", fp = e.fp, lot = e.lot, pay = e.pay, pays = e.pays, maxTotal = e.maxTotal, stopAt = e.stopAt }) end
    n.schema = 2
    for _, key in ipairs({ "unit", "name" }) do if type(src[key]) == "string" then C.apply(n, { op = "set", key = key, value = src[key] }) end end
    if src.cap then C.apply(n, { op = "set", key = "cap", value = src.cap }) end
    n.strictME = src.strictME ~= false
    n.ver = cfg.ver
    for key in pairs(cfg) do cfg[key] = nil end
    for key, v in pairs(n) do cfg[key] = v end
  elseif k == "saver_set" then
    cfg.saver = cfg.saver or { on = true, text = "WARP SKUP", blink = true, fill = 0x9933FF, shadow = 0xFFFFFF, period = 1 }
    local sv = cfg.saver
    if op.on ~= nil then sv.on = op.on == true end
    if op.blink ~= nil then sv.blink = op.blink == true end
    if type(op.text) == "string" then
      local t = {}
      for i = 1, #op.text do
        local c = op.text:sub(i, i)
        if c:match("%a") then t[#t + 1] = c:upper() elseif c:match("[%d ]") then t[#t + 1] = c end
        if #t >= 24 then break end
      end
      local stext = table.concat(t)
      if stext:match("%S") then sv.text = stext end
    end
    if type(op.fill) == "number" then sv.fill = math.max(0, math.min(0xFFFFFF, math.floor(op.fill))) end
    if type(op.shadow) == "number" then sv.shadow = math.max(0, math.min(0xFFFFFF, math.floor(op.shadow))) end
    if op.period ~= nil then
      local n = L.int(op.period, 1, 10); if n then sv.period = n end
    end
  else
    return nil, "неизвестная операция"
  end
  cfg.ver = (cfg.ver or 0) + 1
  return true
end
return C
