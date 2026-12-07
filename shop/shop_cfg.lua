-- shop_cfg.lua : настройки магазина (товары, скупка, деньги, владельцы, ПК сети).
-- Меняются только операциями C.apply — одинаково на главном ПК и при импорте с дискеты.
local L = require("shop_lib")
local C = {}

function C.default()
  return { ver = 1, name = "ПК ШОП", unit = "эм", owners = {}, money = nil, goods = {}, scupka = {},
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
    local e = { id = cfg.nextId, fp = fp, price = price, per = per, keep = L.int(op.keep or 0, 0, L.MAXN) or 0, max = L.int(op.max or 0, 0, 100000) or 0 }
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
    if f == "amount" then e.pay.amount = v elseif f == "keep" and k == "sc_set" then e.pay.keep = v
    elseif f == "max" then e.max = v > 0 and v or nil else e[f] = v end
  elseif k == "good_del" or k == "sc_del" then
    local list = k == "good_del" and cfg.goods or cfg.scupka
    local i = find(list, op.id); if not i then return nil, "нет такого номера" end
    table.remove(list, i)
  elseif k == "sc_add" then
    local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
    if op.tag and not fp.nbt then return nil, "предметы с NBT скупать нельзя" end
    local lot = L.int(op.lot, 1, 2304); if not lot then return nil, "партия — целое число" end
    local pay = op.pay
    if type(pay) ~= "table" then return nil, "не выбрана оплата" end
    local amount = L.int(pay.amount, 1, 1000000000); if not amount then return nil, "оплата — целое число больше 0" end
    local p = { kind = pay.kind == "item" and "item" or "bal", amount = amount }
    if p.kind == "item" then
      p.fp = fpOk(pay.fp); if not p.fp then return nil, "плохой предмет оплаты" end
      if L.key(p.fp) == L.key(fp) then return nil, "нельзя платить тем же предметом" end
      p.keep = L.int(pay.keep or 0, 0, L.MAXN) or 0
    end
    for _, e in ipairs(cfg.scupka) do if L.key(e.fp) == L.key(fp) then return nil, "этот предмет уже скупается (№" .. e.id .. ")" end end
    if #cfg.scupka >= 200 then return nil, "слишком много позиций" end
    cfg.scupka[#cfg.scupka + 1] = { id = cfg.nextId, fp = fp, lot = lot, pay = p, maxTotal = L.int(op.maxTotal or 0, 0, L.MAXN) or 0,
      stopAt = L.int(op.stopAt or 0, 0, L.MAXN) or 0 }
    cfg.nextId = cfg.nextId + 1
  elseif k == "money_set" then
    local fp = fpOk(op.fp); if not fp then return nil, "плохой предмет" end
    fp.strictLabel = op.fromPim == true or nil
    local v = L.int(op.value or 1, 1, 1000000); if not v then return nil, "цена денег — целое число" end
    cfg.money = { fp = fp, value = v }
  elseif k == "set" then
    local key, v = op.key, op.value
    if key == "unit" or key == "name" then
      if type(v) ~= "string" or #v < 1 or #v > 30 then return nil, "текст 1..30 символов" end
      cfg[key] = v
    elseif key == "cap" then v = L.int(v, 1, 100000); if not v then return nil, "неверное число" end cfg.cap = v
    elseif key == "strictME" then cfg.strictME = v == true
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
    for _, e in ipairs(src.goods) do C.apply(n, { op = "good_add", fp = e.fp, price = e.price, per = e.per, keep = e.keep, max = e.max }) end
    for _, e in ipairs(src.scupka) do C.apply(n, { op = "sc_add", fp = e.fp, lot = e.lot, pay = e.pay, maxTotal = e.maxTotal, stopAt = e.stopAt }) end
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
