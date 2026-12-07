-- shop.lua : ПК-шоп для OpenComputers 1.7.10 (McSkill HiTech). Запуск: shop   Перенастройка: shop setup
-- Роли: ГЛАВНЫЙ ПК (банк балансов + настройки) и ТЕРМИНАЛЫ (точки продажи с PIM или админ-экраны без PIM).
local DIR = _G.SHOP_DIR or "/home/shop/"
package.path = DIR .. "?.lua;" .. package.path
local component = require("component")
local computer = require("computer")
local event = require("event")
local unicode = require("unicode")
local L = require("shop_lib")
local B = require("shop_bank")
local N = require("shop_net")
local T = require("shop_trade")
local C = require("shop_cfg")
local U = require("shop_ui")
local args = { ... }
local COL = U.C

L.mkdir(DIR)
local LC_PATH, CFG_PATH = DIR .. "local.cfg", DIR .. "shop.cfg"
local lc = L.load(LC_PATH, nil)
local cfg = L.load(CFG_PATH, nil) or C.default()
local ui, net, bank, trade
local pim, me, modem
local S = { pairUntil = 0, nextFlush = 0, nextSync = 0, allowExit = false, meCache = nil }

---------------------------------------------------------------- компоненты
local function comp(kind)
  for a in component.list(kind, true) do
    local p = component.proxy(a)
    if p then return p, a end
  end
end
local function countComp(kind) local n = 0; for _ in component.list(kind, true) do n = n + 1 end return n end
local function attach()
  pim = comp("pim")
  me = comp("me_interface")
  modem = comp("modem")
end

---------------------------------------------------------------- события
local handleMsg -- вперёд
local function onNet(ev) if net then local m = net:accept(ev); if m then handleMsg(m) end end end
local function drain()
  while net and #net.pending > 0 do
    local m = table.remove(net.pending, 1)
    if not m.ev then handleMsg(m) end
  end
end
local syncCfg
local function periodic()
  local now = computer.uptime()
  if trade and now >= S.nextFlush then S.nextFlush = now + 10; pcall(trade.flush, trade) end
  if lc and lc.role ~= "main" and net and lc.main and now >= S.nextSync then S.nextSync = now + 60; pcall(syncCfg) end
end
-- ждём касания экрана. who = чьё касание принимать (nil — любое). watch = следить, что игрок всё ещё на PIM.
local function waitTouch(who, timeout, watch)
  local deadline = computer.uptime() + (timeout or 90)
  local nextCheck = computer.uptime() + 1
  while true do
    drain(); periodic()
    local ev = table.pack(event.pull(1))
    local n = ev[1]
    if n == "touch" then
      if who == nil or ev[6] == who then return ev[3], ev[4], ev[6] end
    elseif n == "modem_message" then onNet(ev)
    elseif n == "player_off" and watch and ev[2] == who then return nil, "left"
    elseif n == "interrupted" and S.allowExit then error("выход", 0)
    end
    local now = computer.uptime()
    if watch and now >= nextCheck then
      nextCheck = now + 1
      if trade:who() ~= who then return nil, "left" end
    end
    if now > deadline then return nil, "timeout" end
  end
end
-- показать кнопки (уже нарисованы) и вернуть id нажатой
local function pick(who, timeout, watch)
  while true do
    local x, y, err = waitTouch(who, timeout, watch)
    if not x then return nil, err end
    local id = ui:hit(x, y)
    if id then return id end
  end
end
local function say(who, title, text, color, secs, watch)
  ui:clear(title or cfg.name, who)
  ui:para(3, 4, ui.w - 4, text, color or COL.text, ui.h - 8)
  ui:bar({ { "ok", "ПОНЯТНО", COL.btn } })
  pick(who, secs or 15, watch)
end

---------------------------------------------------------------- ввод числа на экране
-- o: { title, lines (текст слева), def, max (кнопка МАКС), maxWhy, min, hard }
local function inputNumber(who, watch, o)
  local v = o.def and tostring(o.def) or ""
  local hint
  local function draw()
    ui:clear(o.title, who)
    local kx = ui.w - 3 * ((ui.small and 5 or 7) + 1)
    ui:para(2, 3, kx - 4, o.lines or "", COL.text, ui.h - 8)
    if hint then ui:text(2, ui.h - 4, ui:cut(hint, kx - 3), COL.bad) end
    ui:keypad(v, kx)
    local bar = { { "ok", "ГОТОВО", COL.ok } }
    if o.max then bar[#bar + 1] = { "max", "МАКС " .. L.fmt(o.max), COL.sel } end
    bar[#bar + 1] = { "back", "ОТМЕНА", COL.bad }
    ui:bar(bar)
  end
  draw()
  while true do
    local id, err = pick(who, 120, watch)
    if not id or id == "back" then return nil, err end
    if id == "ok" then
      local n = L.int(v == "" and 0 or v, o.min or 1, o.hard or L.MAXN)
      if n then return n end
      hint = "Нужно целое число от " .. L.fmt(o.min or 1) .. (o.hard and (" до " .. L.fmt(o.hard)) or "")
      v = ""
    elseif id == "max" then v = tostring(o.max); hint = nil
    elseif id == "kC" then v = ""
    elseif id == "k<" then v = unicode.sub(v, 1, -2)
    elseif id:sub(1, 1) == "k" and #v < 12 then
      v = v .. id:sub(2); if v:match("^0%d") then v = v:sub(2) end
    end
    draw()
  end
end

---------------------------------------------------------------- список с листанием
-- o: { title, count, row = function(i)->text,color ; extra = {{id,label,color}} ; header }
local function listScreen(who, watch, o)
  local per = math.max(3, math.floor((ui.h - 6) / 2))
  local page = 1
  while true do
    local pages = math.max(1, math.ceil(o.count / per))
    if page > pages then page = pages end
    ui:clear(o.title, (o.right or "") .. "  стр. " .. page .. "/" .. pages)
    if o.header then ui:text(2, 2, ui:cut(o.header, ui.w - 2), COL.dim) end
    if o.count == 0 then ui:center(8, o.empty or "Список пуст", COL.dim) end
    for k = 1, per do
      local i = (page - 1) * per + k
      if i > o.count then break end
      local txt, color = o.row(i)
      ui:btn("r" .. i, 2, 3 + (k - 1) * 2, ui.w - 2, 1, "", (k % 2 == 0) and 0x1C2A3A or 0x24364A)
      ui:text(3, 3 + (k - 1) * 2, ui:cut(txt, ui.w - 4), color or COL.text, (k % 2 == 0) and 0x1C2A3A or 0x24364A)
    end
    local bar = {}
    if pages > 1 then bar[#bar + 1] = { "prev", "◄ НАЗАД" }; bar[#bar + 1] = { "next", "ВПЕРЁД ►" } end
    for _, e in ipairs(o.extra or {}) do bar[#bar + 1] = e end
    bar[#bar + 1] = { "back", "ВЫХОД", COL.bad }
    ui:bar(bar)
    local id, err = pick(who, 120, watch)
    if not id or id == "back" then return nil, err end
    if id == "prev" then page = page > 1 and page - 1 or pages
    elseif id == "next" then page = page < pages and page + 1 or 1
    elseif id:sub(1, 1) == "r" then return "row", tonumber(id:sub(2))
    else return id end
  end
end

---------------------------------------------------------------- банк и настройки (локально или по сети)
local function bankCall(req)
  if lc.role == "main" then
    return bank:op(req, { from = "local", admin = req.by ~= nil and C.isOwner(cfg, req.by), by = req.by })
  end
  if not net or not lc.main then return nil, "нет сети" end
  return net:request(lc.main, "bank", req, 3, 3)
end
local function applyLocalCfg()
  if trade then trade.cap = cfg.cap or 2304; trade.strictME = cfg.strictME ~= false end
end
local function saveCfg()
  local ok, err = L.save(CFG_PATH, cfg)
  if not ok then L.log("НАСТРОЙКИ: ошибка записи", err) end
  applyLocalCfg()
  if lc.role == "main" and net then net:broadcast("cfgver", { ver = cfg.ver }) end
end
function syncCfg()
  if lc.role == "main" or not net or not lc.main then return end
  local r = net:request(lc.main, "getcfg", { i = 1 }, 3, 2)
  if not r or not r.ok then return false end
  if r.ver == cfg.ver then return true end
  local parts, ver = { r.data }, r.ver
  for i = 2, L.int(r.n, 1, 200) or 1 do
    local p = net:request(lc.main, "getcfg", { i = i }, 3, 2)
    if not p or not p.ok or p.ver ~= ver then return false end
    parts[i] = p.data
  end
  local new = L.unser(table.concat(parts))
  if type(new) ~= "table" or type(new.goods) ~= "table" then return false end
  cfg = new
  saveCfg()
  L.log("НАСТРОЙКИ: получена версия", ver)
  return true
end
local function cfgOp(op, nick)
  if not C.isOwner(cfg, nick) then return nil, "только владелец" end
  if lc.role == "main" then
    if op.op == "pair" then S.pairUntil = computer.uptime() + 180; return true end
    local ok, err = C.apply(cfg, op)
    if ok then saveCfg(); L.log("НАСТРОЙКИ:", nick, op.op) end
    return ok, err
  end
  local r = net and net:request(lc.main, "cfgop", { op = op, by = nick }, 3, 3)
  if not r then return nil, "главный ПК не отвечает" end
  if r.ok then S.nextSync = 0; syncCfg() end
  return r.ok, r.err
end

---------------------------------------------------------------- список предметов МЭ (для настройки)
local function meListLocal(refresh)
  if not me or not me.getItemsInNetwork then return nil, "к этому ПК не подключён МЭ-интерфейс" end
  if not refresh and S.meCache and computer.uptime() - S.meCache.t < 30 then return S.meCache.list end
  S.meCache = nil
  local ok, raw = pcall(me.getItemsInNetwork)
  if not ok or type(raw) ~= "table" then return nil, "МЭ не отвечает: " .. tostring(raw) end
  local out = {}
  for i = 1, (raw.n or #raw) do
    local s = L.norm(raw[i])
    if s then out[#out + 1] = { id = s.id, dmg = s.dmg, label = s.label, qty = s.qty, tag = s.tag } end
    if i % 1000 == 0 then os.sleep(0) end -- очень большая МЭ: даём игре вздохнуть (только в меню владельца)
  end
  raw = nil
  table.sort(out, function(a, b) if a.label == b.label then return a.dmg < b.dmg end return a.label < b.label end)
  S.meCache = { t = computer.uptime(), list = out }
  return out
end
local PAGE = 8
local function mePage(p)
  local list, err = meListLocal(p == 1)
  if not list then return { ok = false, err = err } end
  local items = {}
  for i = (p - 1) * PAGE + 1, math.min(#list, p * PAGE) do items[#items + 1] = list[i] end
  return { ok = true, total = #list, items = items }
end
local function mePageAny(p, exclude)
  if me then return mePage(p) end
  if lc.role == "main" then
    for addr, n in pairs(cfg.nodes) do
      local r = (addr ~= exclude) and net and net:request(addr, "melist", { p = p }, 3, 1)
      if r and r.ok then return r end
    end
    return { ok = false, err = "ни у одного ПК нет МЭ-интерфейса" }
  end
  return (net and net:request(lc.main, "melist", { p = p }, 4, 2)) or { ok = false, err = "главный ПК не отвечает" }
end
-- владелец выбирает предмет из МЭ по номеру
local function pickME(who, title)
  local p = 1
  while true do
    ui:clear(title, who); ui:center(10, "Читаю МЭ-сеть…", COL.dim)
    local r = mePageAny(p)
    if not r or not r.ok then say(who, title, "Не удалось получить список МЭ: " .. tostring(r and r.err), COL.bad); return nil end
    local pages = math.max(1, math.ceil(r.total / PAGE))
    ui:clear(title, "всего " .. r.total .. ", стр. " .. p .. "/" .. pages)
    ui:text(2, 2, "Коснитесь предмета или нажмите «НОМЕР» и введите его номер", COL.dim)
    for k, it in ipairs(r.items) do
      local i = (p - 1) * PAGE + k
      local y = 3 + (k - 1) * 2
      ui:btn("r" .. i, 2, y, ui.w - 2, 1, "", 0x24364A)
      ui:text(3, y, string.format("%4d. %s", i, ui:cut(it.label, ui.w - 30)), it.tag and COL.dim or COL.text, 0x24364A)
      ui:text(ui.w - 22, y, (it.tag and "NBT! " or "") .. L.fmt(it.qty) .. " шт.", COL.yel, 0x24364A)
    end
    ui:bar({ { "prev", "◄" }, { "next", "►" }, { "num", "НОМЕР", COL.sel }, { "back", "ОТМЕНА", COL.bad } })
    local id = pick(who, 180)
    if not id or id == "back" then return nil end
    local idx
    if id == "prev" then p = p > 1 and p - 1 or pages
    elseif id == "next" then p = p < pages and p + 1 or 1
    elseif id == "num" then idx = inputNumber(who, false, { title = title, lines = "Номер предмета из списка (1–" .. r.total .. ")", hard = r.total })
    elseif id:sub(1, 1) == "r" then idx = tonumber(id:sub(2)) end
    if idx then
      local pp = math.ceil(idx / PAGE)
      local rr = (pp == p) and r or mePageAny(pp)
      local it = rr and rr.ok and rr.items[idx - (pp - 1) * PAGE]
      if it then
        if it.tag then say(who, title, "У этого предмета есть NBT (зачарование, имя, заряд). Такие предметы нельзя добавить: их легко подделать.", COL.bad)
        else return it end
      end
    end
  end
end

---------------------------------------------------------------- дискета
local function floppies()
  local out = {}
  local boot = computer.getBootAddress and computer.getBootAddress()
  local tmp = computer.tmpAddress and computer.tmpAddress()
  for a in component.list("filesystem", true) do
    if a ~= boot and a ~= tmp then
      local p = component.proxy(a)
      local ok, tot = pcall(p.spaceTotal)
      local okr, ro = pcall(p.isReadOnly)
      if p and ok and tot and tot <= 600 * 1024 and okr and not ro then out[#out + 1] = p end
    end
  end
  return out
end
local function fwrite(p, path, data)
  local h = p.open(path, "w"); if not h then return false end
  local ok = p.write(h, data); p.close(h); return ok
end
local function fread(p, path)
  if not p.exists(path) then return nil end
  local h = p.open(path, "r"); if not h then return nil end
  local t = {}
  while true do local c = p.read(h, 4096); if not c then break end t[#t + 1] = c; if #t > 200 then break end end
  p.close(h); return table.concat(t)
end
local EXPORT = "/shop_export.cfg"

---------------------------------------------------------------- сервер (главный ПК) / ответы терминала
function handleMsg(m)
  local b = type(m.b) == "table" and m.b or {}
  if lc.role == "main" then
    if m.t == "hello" then
      if computer.uptime() < S.pairUntil then
        local ok, err = C.apply(cfg, { op = "node_add", addr = m.from, role = b.role, name = b.name })
        if ok then
          saveCfg(); L.log("СЕТЬ: добавлен ПК", m.from, tostring(b.name))
          net:reply(m, { ok = true, name = cfg.name, ver = cfg.ver })
        else L.log("СЕТЬ: не добавлен ПК", m.from, err) end
      end
    elseif m.t == "bank" then
      local by = type(b.by) == "string" and b.by or nil
      net:reply(m, bank:op(b, { from = m.from, admin = by ~= nil and C.isOwner(cfg, by), by = by }))
    elseif m.t == "getcfg" then
      if not S.cfgStr or S.cfgVer ~= cfg.ver then S.cfgStr = L.ser(cfg); S.cfgVer = cfg.ver end
      local n = math.max(1, math.ceil(#S.cfgStr / 6000))
      local i = L.int(b.i, 1, n) or 1
      net:reply(m, { ok = true, ver = cfg.ver, n = n, data = S.cfgStr:sub((i - 1) * 6000 + 1, i * 6000) })
    elseif m.t == "cfgop" then
      local ok, err
      if type(b.op) ~= "table" or type(b.by) ~= "string" or not C.isOwner(cfg, b.by) then ok, err = nil, "только владелец"
      elseif b.op.op == "import" then ok, err = nil, "импорт — только на главном ПК"
      else ok, err = cfgOp(b.op, b.by) end
      net:reply(m, { ok = ok == true, err = err, ver = cfg.ver })
    elseif m.t == "melist" then
      net:reply(m, mePageAny(L.int(b.p, 1, 10000) or 1, m.from))
    elseif m.t == "ping" then
      net:reply(m, { ok = true, ver = cfg.ver })
    end
  else
    if m.from ~= lc.main then return end
    if m.t == "cfgver" then if b.ver ~= cfg.ver then S.nextSync = 0 end
    elseif m.t == "melist" then net:reply(m, mePage(L.int(b.p, 1, 10000) or 1)) end
  end
end

---------------------------------------------------------------- админ-меню (только владельцы)
local function nodeCount() local n = 0; for _ in pairs(cfg.nodes) do n = n + 1 end return n end
local function admGoodEdit(who, e)
  while true do
    ui:clear("Товар №" .. e.id, who)
    ui:text(3, 3, e.fp.label, COL.yel)
    ui:text(3, 5, "Цена: " .. L.fmt(e.price) .. " " .. cfg.unit .. " за " .. L.fmt(e.per) .. " шт.")
    ui:text(3, 6, "Не продавать последние: " .. L.fmt(e.keep or 0) .. " шт.")
    ui:text(3, 7, "Лимит за одну покупку: " .. (e.max and L.fmt(e.max) or "нет"))
    ui:text(3, 8, "ID: " .. e.fp.id .. ":" .. e.fp.dmg, COL.dim)
    ui:btn("price", 3, 10, 24, 3, "ЦЕНА"); ui:btn("per", 29, 10, 24, 3, "ШТУК В ПАЧКЕ"); ui:btn("keep", 55, 10, 24, 3, "ОСТАВЛЯТЬ")
    ui:btn("max", 3, 14, 24, 3, "ЛИМИТ ЗА РАЗ"); ui:btn("del", 55, 14, 24, 3, "УДАЛИТЬ", COL.bad)
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "del" then
      ui:clear("Удалить товар?", who); ui:center(8, e.fp.label, COL.yel)
      ui:bar({ { "yes", "ДА, УДАЛИТЬ", COL.bad }, { "no", "НЕТ" } })
      if pick(who, 60) == "yes" then local ok, err = cfgOp({ op = "good_del", id = e.id }, who); if not ok then say(who, "Ошибка", err, COL.bad) end return end
    else
      local names = { price = "Цена за пачку (" .. cfg.unit .. ")", per = "Сколько штук в одной пачке", keep = "Сколько штук всегда оставлять в МЭ (0 — продавать всё)", max = "Максимум штук за одну покупку (0 — без лимита)" }
      local n = inputNumber(who, false, { title = names[id], lines = names[id], min = (id == "per") and 1 or 0, def = (id == "max" and (e.max or 0)) or e[id] })
      if n then
        local ok, err = cfgOp({ op = "good_set", id = e.id, field = id, value = n }, who)
        if not ok then say(who, "Ошибка", err, COL.bad) else local _, ne = C.find(cfg.goods, e.id); e = ne or e end
      end
    end
  end
end
local function admGoods(who)
  while true do
    local act, i = listScreen(who, false, { title = "ТОВАРЫ НА ПРОДАЖУ", count = #cfg.goods, header = "№   Товар                                   Цена",
      row = function(k) local e = cfg.goods[k]; return string.format("%-3d ", e.id) .. ui:pad(e.fp.label, 38) .. " " .. L.fmt(e.price) .. " " .. cfg.unit .. " / " .. e.per .. " шт" end,
      extra = { { "add", "+ ДОБАВИТЬ", COL.ok } }, empty = "Товаров нет. Нажмите «+ ДОБАВИТЬ»" })
    if not act then return end
    if act == "row" then admGoodEdit(who, cfg.goods[i])
    elseif act == "add" then
      local it = pickME(who, "Какой предмет продавать?")
      if it then
        local per = inputNumber(who, false, { title = "Пачка", lines = it.label .. "\n\nСколько штук продавать одной пачкой? (1 — поштучно, 64 — стаком)", def = 1, hard = 2304 })
        local price = per and inputNumber(who, false, { title = "Цена", lines = it.label .. "\n\nЦена за пачку " .. per .. " шт. в " .. cfg.unit .. " (0 — бесплатно)", min = 0 })
        if per and price then
          local ok, err = cfgOp({ op = "good_add", fp = { id = it.id, dmg = it.dmg, label = it.label }, tag = it.tag, price = price, per = per }, who)
          say(who, ok and "Готово" or "Ошибка", ok and ("Добавлено: " .. it.label .. " — " .. L.fmt(price) .. " " .. cfg.unit .. " за " .. per .. " шт.") or err, ok and COL.ok or COL.bad, 6)
        end
      end
    end
  end
end
local function payText(e)
  if e.pay.kind == "item" then return L.fmt(e.pay.amount) .. " " .. (e.pay.fp.label or "?") end
  return L.fmt(e.pay.amount) .. " " .. cfg.unit
end
local function admScEdit(who, e)
  while true do
    ui:clear("Скупка №" .. e.id, who)
    ui:text(3, 3, "Берём: " .. e.fp.label, COL.yel)
    ui:text(3, 4, "За партию " .. L.fmt(e.lot) .. " шт. платим: " .. payText(e))
    ui:text(3, 5, "Лимит скупки всего: " .. (e.maxTotal > 0 and L.fmt(e.maxTotal) or "нет"))
    ui:text(3, 6, "Не скупать, если в МЭ уже есть: " .. (e.stopAt > 0 and L.fmt(e.stopAt) or "без ограничения"))
    if e.pay.kind == "item" then ui:text(3, 7, "Оставлять в МЭ оплаты минимум: " .. L.fmt(e.pay.keep or 0)) end
    ui:btn("lot", 3, 10, 24, 3, "ПАРТИЯ (ШТ)"); ui:btn("amount", 29, 10, 24, 3, "ОПЛАТА ЗА ПАРТИЮ"); ui:btn("maxTotal", 55, 10, 24, 3, "ЛИМИТ ВСЕГО")
    ui:btn("stopAt", 3, 14, 24, 3, "ПОТОЛОК В МЭ")
    if e.pay.kind == "item" then ui:btn("keep", 29, 14, 24, 3, "ЗАПАС ОПЛАТЫ") end
    ui:btn("del", 55, 14, 24, 3, "УДАЛИТЬ", COL.bad)
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "del" then
      ui:clear("Удалить из скупки?", who); ui:center(8, e.fp.label, COL.yel)
      ui:bar({ { "yes", "ДА, УДАЛИТЬ", COL.bad }, { "no", "НЕТ" } })
      if pick(who, 60) == "yes" then cfgOp({ op = "sc_del", id = e.id }, who); return end
    else
      local cur = { lot = e.lot, amount = e.pay.amount, maxTotal = e.maxTotal, stopAt = e.stopAt, keep = e.pay.keep or 0 }
      local n = inputNumber(who, false, { title = "Изменить", lines = "Новое значение (0 — без ограничения, где можно)", min = (id == "lot" or id == "amount") and 1 or 0, def = cur[id] })
      if n then
        local ok, err = cfgOp({ op = "sc_set", id = e.id, field = id, value = n }, who)
        if not ok then say(who, "Ошибка", err, COL.bad) else local _, ne = C.find(cfg.scupka, e.id); e = ne or e end
      end
    end
  end
end
local function itemFromSlot1(who)
  if not pim or not trade then say(who, "Нет PIM", "У этого ПК нет PIM. Выберите предмет из МЭ или настройте на терминале с PIM.", COL.bad); return nil end
  ui:clear("Предмет из инвентаря", who)
  ui:para(3, 4, ui.w - 6, "Встаньте на PIM и положите нужный предмет в ПЕРВЫЙ слот хотбара (крайний левый). Потом нажмите ГОТОВО.")
  ui:bar({ { "ok", "ГОТОВО", COL.ok }, { "back", "ОТМЕНА", COL.bad } })
  if pick(who, 120) ~= "ok" then return nil end
  if trade:who() ~= who then say(who, "Ошибка", "На PIM должны стоять вы (" .. who .. ").", COL.bad); return nil end
  local ok, s = pcall(pim.getStackInSlot, 1)
  s = ok and L.norm(s)
  if not s then say(who, "Ошибка", "В первом слоте пусто.", COL.bad); return nil end
  return s
end
local function admScupka(who)
  while true do
    local act, i = listScreen(who, false, { title = "СКУПКА (магазин покупает у игроков)", count = #cfg.scupka,
      header = "№   Что берём                         Партия   Платим",
      row = function(k) local e = cfg.scupka[k]; return string.format("%-3d ", e.id) .. ui:pad(e.fp.label, 32) .. string.format(" %6d → ", e.lot) .. payText(e) end,
      extra = { { "add", "+ ДОБАВИТЬ", COL.ok } }, empty = "Скупка пуста. Нажмите «+ ДОБАВИТЬ»" })
    if not act then return end
    if act == "row" then admScEdit(who, cfg.scupka[i])
    elseif act == "add" then
      ui:clear("Что будем скупать?", who)
      ui:btn("me", 3, 5, 36, 5, "ВЫБРАТЬ ИЗ МЭ-СПИСКА", COL.btn); ui:btn("inv", 42, 5, 36, 5, "ПРЕДМЕТ ИЗ МОЕЙ РУКИ (слот 1)", COL.sel)
      ui:para(3, 12, ui.w - 6, "Если такого предмета ещё нет в МЭ — встаньте на PIM с ним в первом слоте и выберите правую кнопку.", COL.dim)
      ui:bar({ { "back", "ОТМЕНА", COL.bad } })
      local src = pick(who, 60)
      local it
      if src == "me" then it = pickME(who, "Что скупать?") elseif src == "inv" then it = itemFromSlot1(who) end
      if it and it.tag and not it.nbt then say(who, "Нельзя", "У предмета есть NBT — такие не скупаем (подделки).", COL.bad); it = nil end
      if it then
        local lot = inputNumber(who, false, { title = "Партия", lines = it.label .. "\n\nСколько штук магазин берёт за одну партию? (например 64)", def = 64, hard = 2304 })
        local kind
        if lot then
          ui:clear("Чем платить за " .. lot .. " шт.?", who)
          ui:btn("bal", 3, 5, 36, 5, "НА БАЛАНС (" .. cfg.unit .. ")", COL.ok); ui:btn("item", 42, 5, 36, 5, "ПРЕДМЕТОМ ИЗ МЭ (бартер)", COL.sel)
          ui:bar({ { "back", "ОТМЕНА", COL.bad } })
          kind = pick(who, 60)
        end
        local pay
        if kind == "bal" then
          local a = inputNumber(who, false, { title = "Оплата", lines = "Сколько " .. cfg.unit .. " платить за партию " .. lot .. " шт.?" })
          if a then pay = { kind = "bal", amount = a } end
        elseif kind == "item" then
          local y = pickME(who, "Чем платить (предмет из МЭ)?")
          local a = y and inputNumber(who, false, { title = "Оплата", lines = "Сколько штук «" .. y.label .. "» давать за партию " .. lot .. " шт.?" })
          local keep = a and inputNumber(who, false, { title = "Запас", lines = "Сколько «" .. y.label .. "» всегда оставлять в МЭ (не отдавать)? 0 — можно отдать всё", min = 0, def = 0 })
          if a and keep then pay = { kind = "item", amount = a, fp = { id = y.id, dmg = y.dmg, label = y.label }, keep = keep } end
        end
        local maxTotal = pay and inputNumber(who, false, { title = "Лимит", lines = "Сколько штук скупить ВСЕГО, потом стоп? 0 — без лимита", min = 0, def = 0 })
        local stopAt = maxTotal and inputNumber(who, false, { title = "Потолок склада", lines = "Не скупать, если в МЭ уже лежит столько штук или больше. 0 — без ограничения", min = 0, def = 0 })
        if stopAt then
          local ok, err = cfgOp({ op = "sc_add", fp = { id = it.id, dmg = it.dmg, nbt = it.nbt, label = it.label }, lot = lot, pay = pay, maxTotal = maxTotal, stopAt = stopAt }, who)
          say(who, ok and "Готово" or "Ошибка", ok and ("Скупка: " .. it.label .. ", " .. lot .. " шт. → " .. (pay.kind == "item" and (pay.amount .. " " .. pay.fp.label) or (pay.amount .. " " .. cfg.unit))) or err, ok and COL.ok or COL.bad, 8)
        end
      end
    end
  end
end
local function admMoney(who)
  ui:clear("ДЕНЬГИ", who)
  if cfg.money then
    ui:text(3, 3, "Сейчас: " .. cfg.money.fp.label .. "  (" .. cfg.money.fp.id .. ":" .. cfg.money.fp.dmg .. ")", COL.yel)
    ui:text(3, 4, "1 шт. = " .. cfg.money.value .. " " .. cfg.unit .. (cfg.money.fp.nbt and "   NBT: да" or ""))
  else ui:text(3, 3, "Деньги ещё не заданы — покупатели не смогут вносить деньги.", COL.bad) end
  ui:btn("inv", 3, 7, 36, 5, "ВЗЯТЬ ИЗ СЛОТА 1 (лучше)", COL.ok); ui:btn("me", 42, 7, 36, 5, "ВЫБРАТЬ ИЗ МЭ", COL.btn)
  ui:para(3, 14, ui.w - 6, "Лучше брать из слота 1: так шоп запомнит точное имя и NBT, и подделки не пройдут.", COL.dim)
  ui:bar({ { "back", "НАЗАД" } })
  local id = pick(who, 60)
  local it, fromPim
  if id == "inv" then it = itemFromSlot1(who); fromPim = true elseif id == "me" then it = pickME(who, "Какой предмет — Деньги?") end
  if not it then return end
  local v = inputNumber(who, false, { title = "Ценность", lines = "Сколько " .. cfg.unit .. " стоит 1 шт. «" .. it.label .. "»? (обычно 1)", def = 1 })
  if v then
    local ok, err = cfgOp({ op = "money_set", fp = { id = it.id, dmg = it.dmg, nbt = it.nbt, label = it.label }, value = v, fromPim = fromPim }, who)
    say(who, ok and "Готово" or "Ошибка", ok and ("Деньги: " .. it.label .. ", 1 шт. = " .. v .. " " .. cfg.unit) or err, ok and COL.ok or COL.bad, 6)
  end
end
local function admAccounts(who)
  local r = bankCall({ op = "accounts", by = who })
  if not r or not r.ok then say(who, "Ошибка", "Банк: " .. tostring(r and r.err or "нет связи"), COL.bad); return end
  local list = r.list
  local act, i = listScreen(who, false, { title = "БАЛАНСЫ ИГРОКОВ", count = #list, row = function(k) return ui:pad(list[k][1], 24) .. " " .. L.fmt(list[k][2]) .. " " .. cfg.unit end })
  if act ~= "row" then return end
  local nick = list[i][1]
  ui:clear("Баланс " .. nick, who)
  ui:center(5, L.fmt(list[i][2]) .. " " .. cfg.unit, COL.yel)
  ui:btn("plus", 3, 8, 36, 5, "+ НАЧИСЛИТЬ", COL.ok); ui:btn("minus", 42, 8, 36, 5, "− СПИСАТЬ", COL.bad)
  ui:bar({ { "back", "НАЗАД" } })
  local id = pick(who, 60)
  if id == "plus" or id == "minus" then
    local n = inputNumber(who, false, { title = id == "plus" and "Начислить" or "Списать", lines = "Сколько " .. cfg.unit .. "? Записывается в журнал." })
    if n then
      local rr = bankCall({ op = "adjust", tx = L.newId(), nick = nick, delta = id == "plus" and n or -n, by = who })
      say(who, "Баланс", rr and rr.ok and ("Теперь " .. L.fmt(rr.bal) .. " " .. cfg.unit) or ("Ошибка: " .. tostring(rr and rr.err)), nil, 5)
    end
  end
end
local function admStuck(who)
  local r = bankCall({ op = "openlist", by = who })
  if not r or not r.ok then say(who, "Ошибка", "Банк: " .. tostring(r and r.err or "нет связи"), COL.bad); return end
  local list = r.list
  local act, i = listScreen(who, false, { title = "НЕЗАВЕРШЁННЫЕ ОПЕРАЦИИ", count = #list, empty = "Всё чисто — зависших операций нет",
    row = function(k) local o = list[k]; return string.format("%s %s %d шт. резерв %s %s", o.nick, o.kind, o.units, L.fmt(o.hold), o.info or "") end })
  if act ~= "row" then return end
  local o = list[i]
  ui:clear("Закрыть операцию?", who)
  ui:para(3, 3, ui.w - 6, "Игрок " .. o.nick .. ", " .. o.kind .. ", " .. o.units .. " шт. Обычно терминал сам закрывает такие операции после перезагрузки. Закрывайте вручную, только если терминал разобран. Будет считаться, что НИЧЕГО не перенесено (резерв вернётся игроку). Проверьте журнал терминала.")
  ui:bar({ { "yes", "ЗАКРЫТЬ (0 ШТ.)", COL.bad }, { "no", "НАЗАД" } })
  if pick(who, 60) == "yes" then
    local rr = bankCall({ op = "forceclose", tx = L.newId(), realtx = o.tx, used = 0, by = who })
    say(who, "Готово", rr and rr.ok and "Закрыто" or ("Ошибка: " .. tostring(rr and rr.err)), nil, 5)
  end
end
local function admNet(who)
  while true do
    ui:clear("ПК СЕТИ", who)
    ui:text(3, 3, "Роль этого ПК: " .. (lc.role == "main" and "ГЛАВНЫЙ" or "терминал"), COL.yel)
    ui:text(3, 4, "Код сети: " .. tostring(lc.secret), COL.grn)
    ui:text(3, 5, "Подключено ПК: " .. nodeCount() .. (net and ("   отброшено чужих сообщений: " .. net.dropped) or "   (нет сетевой карты)"))
    local y = 7
    for addr, n in pairs(cfg.nodes) do if y < 15 then ui:text(5, y, ui:cut(n.name .. "  " .. addr, ui.w - 8), COL.dim); y = y + 1 end end
    ui:btn("pair", 3, 16, 24, 3, "ДОБАВИТЬ ПК (3 мин)", COL.ok); ui:btn("del", 29, 16, 24, 3, "УДАЛИТЬ ВСЕ ПК", COL.bad)
    ui:btn("exp", 55, 16, 24, 3, "ЭКСПОРТ НА ДИСКЕТУ", COL.sel)
    local bar = { { "back", "НАЗАД" } }
    if lc.role == "main" then table.insert(bar, 1, { "imp", "ИМПОРТ С ДИСКЕТЫ", COL.sel }) end
    ui:bar(bar)
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "pair" then
      local ok, err = cfgOp({ op = "pair" }, who)
      say(who, "Добавление ПК", ok and ("3 минуты главный ПК принимает новые ПК. На новом ПК запустите  shop setup , выберите ЕЩЁ ОДИН ПК и введите код сети: " .. tostring(lc.secret)) or err, ok and COL.ok or COL.bad, 30)
    elseif id == "del" then
      ui:clear("Удалить все ПК из сети?", who); ui:para(3, 4, ui.w - 6, "Терминалы перестанут работать, пока их не добавят снова. Удобно, если код сети мог утечь (тогда ещё и смените код: shop setup на главном ПК).")
      ui:bar({ { "yes", "ДА", COL.bad }, { "no", "НЕТ" } })
      if pick(who, 60) == "yes" then for addr in pairs(L.copy(cfg.nodes)) do cfgOp({ op = "node_del", addr = addr }, who) end end
    elseif id == "exp" then
      local fl = floppies()[1]
      if not fl then say(who, "Нет дискеты", "Вставьте пустую дискету в дисковод этого ПК.", COL.bad)
      else
        ui:clear("Что записать?", who)
        ui:btn("full", 3, 5, 36, 5, "ВСЁ + КОД СЕТИ", COL.warn); ui:btn("goods", 42, 5, 36, 5, "ТОЛЬКО ТОВАРЫ И ЦЕНЫ", COL.btn)
        ui:para(3, 12, ui.w - 6, "С кодом сети дискета = ключ от вашего магазина. Не давайте её никому и храните в привате.", COL.bad)
        ui:bar({ { "back", "ОТМЕНА" } })
        local w = pick(who, 60)
        if w == "full" or w == "goods" then
          local data = { cfg = cfg, net = (w == "full") and { secret = lc.secret, port = lc.port } or nil }
          local ok = fwrite(fl, EXPORT, L.ser(data))
          say(who, "Экспорт", ok and "Записано на дискету: shop_export.cfg" or "Не удалось записать", ok and COL.ok or COL.bad, 6)
        end
      end
    elseif id == "imp" then
      local fl = floppies()[1]
      local d = fl and L.unser(fread(fl, EXPORT) or "")
      if type(d) ~= "table" or type(d.cfg) ~= "table" then say(who, "Импорт", "На дискете нет shop_export.cfg", COL.bad)
      else
        ui:clear("Заменить товары и скупку?", who); ui:para(3, 4, ui.w - 6, "Товары, скупка, деньги и цены будут заменены данными с дискеты. Балансы игроков не меняются.")
        ui:bar({ { "yes", "ДА, ЗАМЕНИТЬ", COL.warn }, { "no", "НЕТ" } })
        if pick(who, 60) == "yes" then local ok, err = cfgOp({ op = "import", cfg = d.cfg }, who); say(who, "Импорт", ok and "Готово" or err, ok and COL.ok or COL.bad, 6) end
      end
    end
  end
end
local function admSettings(who)
  while true do
    ui:clear("НАСТРОЙКИ", who)
    ui:text(3, 3, "Максимум штук за одну операцию: " .. L.fmt(cfg.cap))
    ui:text(3, 4, "Строгая сверка с МЭ: " .. (cfg.strictME and "ВКЛ (рекомендуется)" or "выкл"))
    ui:text(3, 5, "Владельцы: " .. table.concat(cfg.owners, ", "), COL.yel)
    ui:btn("cap", 3, 8, 24, 3, "ЛИМИТ ЗА РАЗ"); ui:btn("strict", 29, 8, 24, 3, "СВЕРКА С МЭ"); ui:btn("own", 55, 8, 24, 3, "+ ВЛАДЕЛЕЦ", COL.ok)
    ui:btn("unown", 55, 12, 24, 3, "− ВЛАДЕЛЕЦ", COL.bad)
    if lc.role ~= "main" or true then ui:btn("exit", 3, 12, 24, 3, "ВЫЙТИ В OpenOS", COL.btn2) end
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "cap" then
      local n = inputNumber(who, false, { title = "Лимит", lines = "Сколько штук максимум за одну покупку/продажу (2304 = 36 стаков)", def = cfg.cap, hard = 100000 })
      if n then cfgOp({ op = "set", key = "cap", value = n }, who) end
    elseif id == "strict" then cfgOp({ op = "set", key = "strictME", value = not cfg.strictME }, who)
    elseif id == "own" then
      ui:clear("Новый владелец", who); ui:para(3, 4, ui.w - 6, "Пусть новый владелец коснётся экрана в течение 60 секунд.")
      local _, _, nick = waitTouch(nil, 60)
      if nick then local ok, err = cfgOp({ op = "owner_add", nick = nick }, who); say(who, "Владельцы", ok and ("Добавлен " .. nick) or err, nil, 5) end
    elseif id == "unown" then
      local list = cfg.owners
      local act, i = listScreen(who, false, { title = "Кого убрать из владельцев?", count = #list, row = function(k) return list[k] end })
      if act == "row" then local ok, err = cfgOp({ op = "owner_del", nick = list[i] }, who); if not ok then say(who, "Ошибка", err, COL.bad) end end
    elseif id == "exit" then error("выход", 0) end
  end
end
local function admLog(who)
  local lines = L.tail(ui.h - 5)
  ui:clear("ЖУРНАЛ (последние записи, файл " .. L.logPath .. ")", who)
  for i, l in ipairs(lines) do ui:text(1, 1 + i, ui:cut(l, ui.w), l:find("ПОДОЗР") and COL.bad or (l:find("СПОРНО") and COL.warn or COL.dim)) end
  ui:bar({ { "back", "НАЗАД" } })
  pick(who, 120)
end
local function adminMenu(who)
  if not C.isOwner(cfg, who) then return end
  L.log("АДМИН: вход", who)
  while true do
    ui:clear("МЕНЮ ВЛАДЕЛЬЦА — " .. cfg.name, who)
    local bw = math.floor((ui.w - 4) / 3)
    local items = { { "goods", "ТОВАРЫ (продажа)", COL.ok }, { "sc", "СКУПКА", COL.ok }, { "money", "ДЕНЬГИ", COL.warn },
      { "acc", "БАЛАНСЫ", COL.btn }, { "net", "ПК СЕТИ", COL.btn }, { "set", "НАСТРОЙКИ", COL.btn },
      { "log", "ЖУРНАЛ", COL.btn2 }, { "stuck", "ЗАВИСШИЕ ОПЕРАЦИИ", COL.btn2 } }
    for k, it in ipairs(items) do
      local c, r = (k - 1) % 3, math.floor((k - 1) / 3)
      ui:btn(it[1], 2 + c * (bw + 1), 3 + r * 6, bw, 5, it[2], it[3])
    end
    ui:bar({ { "back", "ВЫЙТИ ИЗ МЕНЮ", COL.bad } })
    local id = pick(who, 180)
    if not id or id == "back" then L.log("АДМИН: выход", who); return end
    local f = ({ goods = admGoods, sc = admScupka, money = admMoney, acc = admAccounts, net = admNet, set = admSettings, log = admLog, stuck = admStuck })[id]
    if f then
      local ok, err = pcall(f, who)
      if not ok then if err == "выход" then error(err, 0) end L.log("ОШИБКА меню:", err); say(who, "Ошибка", tostring(err), COL.bad, 10) end
    end
  end
end

---------------------------------------------------------------- покупатель
local function getBal(nick)
  local r = bankCall({ op = "bal", nick = nick })
  if r and r.ok then return r.bal, r.owed or 0 end
  return nil
end
local function result(nick, r) say(nick, r.ok and "ГОТОВО" or "НЕ ПОЛУЧИЛОСЬ", r.msg, r.ok and COL.ok or COL.bad, 10, true) end
local function custBuyItem(nick, e, bal)
  local max, why, stock = trade:buyLimit(nick, e, bal)
  if max < 1 then say(nick, e.fp.label, "Сейчас купить нельзя: " .. why, COL.bad, 10, true); return end
  local n = inputNumber(nick, true, { title = "Купить: " .. e.fp.label, max = max * e.per, hard = trade.cap,
    lines = "Цена: " .. L.fmt(e.price) .. " " .. cfg.unit .. " за " .. e.per .. " шт.\nВ наличии: " .. L.fmt(stock) .. " шт.\nВаш баланс: " .. L.fmt(bal) .. " " .. cfg.unit ..
    "\n\nМожно купить максимум " .. L.fmt(max * e.per) .. " шт. (" .. why .. ")" .. (e.per > 1 and ("\n\nКоличество кратно " .. e.per) or "") .. "\n\nВведите сколько штук купить:" })
  if not n then return end
  local packs = math.floor(n / e.per)
  if packs > max then
    ui:clear("Столько нет", nick)
    ui:para(3, 4, ui.w - 6, "Доступно только " .. L.fmt(max * e.per) .. " шт. (" .. why .. ").", COL.warn)
    ui:bar({ { "max", "КУПИТЬ " .. L.fmt(max * e.per) .. " ШТ.", COL.ok }, { "back", "НАЗАД", COL.bad } })
    if pick(nick, 60, true) ~= "max" then return end
    packs = max
  end
  if packs < 1 then say(nick, "Мало", "Минимум " .. e.per .. " шт.", COL.warn, 6, true); return end
  local cost = packs * e.price
  ui:clear("Подтвердите покупку", nick)
  ui:para(3, 4, ui.w - 6, e.fp.label .. "\n" .. L.fmt(packs * e.per) .. " шт. за " .. L.fmt(cost) .. " " .. cfg.unit, COL.yel)
  ui:bar({ { "yes", "КУПИТЬ", COL.ok }, { "no", "ОТМЕНА", COL.bad } })
  if pick(nick, 60, true) ~= "yes" then return end
  ui:clear("Выдаю…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
  result(nick, trade:buy(nick, e, packs, bal))
end
local function custBuy(nick)
  while true do
    local bal = getBal(nick)
    if not bal then say(nick, "Нет связи", "Банк магазина не отвечает. Попробуйте позже.", COL.bad, 8, true); return end
    local act, i = listScreen(nick, true, { title = "КУПИТЬ", right = "Баланс: " .. L.fmt(bal) .. " " .. cfg.unit, count = #cfg.goods,
      header = "Товар                                            Цена", empty = "Пока нечего купить",
      row = function(k) local e = cfg.goods[k]; return ui:pad(e.fp.label, 46) .. " " .. L.fmt(e.price) .. " " .. cfg.unit .. " за " .. e.per .. " шт." end })
    if act ~= "row" then return end
    custBuyItem(nick, cfg.goods[i], bal)
  end
end
local function custSell(nick)
  while true do
    local act, i = listScreen(nick, true, { title = "СКУПКА — магазин покупает у вас", count = #cfg.scupka, empty = "Сейчас магазин ничего не скупает",
      header = "Что берём                            Сколько    Что даём",
      row = function(k) local e = cfg.scupka[k]; return ui:pad(e.fp.label, 36) .. string.format(" %6d шт. → ", e.lot) .. payText(e) end })
    if act ~= "row" then return end
    local e = cfg.scupka[i]
    local max, why, have = trade:sellLimit(nick, e)
    if max < 1 then say(nick, e.fp.label, "Сдать нельзя: " .. why .. "\nПринимаются только целые партии по " .. e.lot .. " шт., без зачарований и переименований.", COL.bad, 10, true)
    else
      local n = inputNumber(nick, true, { title = "Сдать: " .. e.fp.label, max = max * e.lot, hard = trade.cap,
        lines = "За каждые " .. e.lot .. " шт. вы получите " .. payText(e) .. "\nУ вас подходящих: " .. L.fmt(have) .. " шт.\nМожно сдать: " .. L.fmt(max * e.lot) .. " шт. (" .. why .. ")\n\nСколько штук сдать?" })
      if n then
        local lots = math.floor(n / e.lot)
        if lots > max then lots = max end
        if lots < 1 then say(nick, "Мало", "Нужно минимум " .. e.lot .. " шт.", COL.warn, 6, true)
        else
          ui:clear("Подтвердите", nick)
          ui:para(3, 4, ui.w - 6, "Сдать " .. L.fmt(lots * e.lot) .. " шт. «" .. e.fp.label .. "»\nи получить " .. (e.pay.kind == "item" and (L.fmt(lots * e.pay.amount) .. " " .. e.pay.fp.label) or (L.fmt(lots * e.pay.amount) .. " " .. cfg.unit)), COL.yel)
          ui:bar({ { "yes", "СДАТЬ", COL.ok }, { "no", "ОТМЕНА", COL.bad } })
          if pick(nick, 60, true) == "yes" then
            ui:clear("Принимаю…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
            result(nick, trade:sell(nick, e, lots))
          end
        end
      end
    end
  end
end
local function custDeposit(nick, have)
  local m = cfg.money
  local n = inputNumber(nick, true, { title = "ВНЕСТИ ДЕНЬГИ", max = math.min(have, trade.cap), hard = trade.cap, def = math.min(have, trade.cap),
    lines = "У вас " .. L.fmt(have) .. " шт. «" .. m.fp.label .. "».\n1 шт. = " .. m.value .. " " .. cfg.unit .. "\n\nВведите сколько штук внести:" })
  if not n then return end
  ui:clear("Принимаю деньги…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
  result(nick, trade:deposit(nick, m, n))
end
local function custWithdraw(nick, bal)
  local m = cfg.money
  local e = { fp = m.fp, price = m.value, per = 1, keep = 0 }
  local max, why = trade:buyLimit(nick, e, bal)
  if max < 1 then say(nick, "ВЫВЕСТИ", "Сейчас вывести нельзя: " .. why, COL.bad, 8, true); return end
  local n = inputNumber(nick, true, { title = "ВЫВЕСТИ ДЕНЬГИ", max = max, hard = trade.cap,
    lines = "Баланс: " .. L.fmt(bal) .. " " .. cfg.unit .. "\n1 шт. «" .. m.fp.label .. "» = " .. m.value .. " " .. cfg.unit .. "\nМожно вывести: " .. L.fmt(max) .. " шт. (" .. why .. ")\n\nСколько штук выдать?" })
  if not n then return end
  if n > max then n = max end
  ui:clear("Выдаю деньги…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
  result(nick, trade:buy(nick, e, n, bal))
end
local function session(nick)
  L.log("ИГРОК встал на PIM:", nick)
  local offered = false
  while trade:who() == nick do
    local bal, owed = getBal(nick)
    local have = 0
    if cfg.money then local st = trade:scan(); have = st and T.count(st, cfg.money.fp) or 0 end
    -- «у вас 128, хотите внести?»
    if bal and have > 0 and not offered then
      offered = true
      ui:clear(cfg.name, nick)
      ui:center(6, "Здравствуйте, " .. nick .. "!", COL.yel)
      ui:center(9, "У вас " .. L.fmt(have) .. " шт. «" .. cfg.money.fp.label .. "». Хотите внести деньги на баланс?")
      ui:btn("yes", 6, 13, 32, 5, "ДА, ВНЕСТИ", COL.ok); ui:btn("no", ui.w - 37, 13, 32, 5, "НЕТ", COL.btn2)
      local id, why = pick(nick, 30, true)
      if id == "yes" then custDeposit(nick, have) elseif why == "left" then break end
    else
      ui:clear(cfg.name, nick .. "  |  Баланс: " .. (bal and (L.fmt(bal) .. " " .. cfg.unit) or "нет связи"))
      if not bal then ui:center(3, "Нет связи с банком магазина — операции с балансом временно недоступны", COL.bad) end
      local bw = math.floor((ui.w - 3) / 2)
      ui:btn("buy", 2, 3, bw, 5, "КУПИТЬ", COL.ok); ui:btn("sell", 3 + bw, 3, bw, 5, "ПРОДАТЬ (СКУПКА)", COL.sel)
      ui:btn("dep", 2, 9, bw, 5, "ВНЕСТИ ДЕНЬГИ" .. (have > 0 and (" (" .. L.fmt(have) .. ")") or ""), COL.warn)
      ui:btn("wd", 3 + bw, 9, bw, 5, "ВЫВЕСТИ ДЕНЬГИ", COL.btn)
      if (owed or 0) > 0 then ui:btn("owed", 2, 15, bw, 3, "ЗАБРАТЬ ДОЛГ (" .. owed .. ")", COL.bad) end
      local bar = { { "bye", "ГОТОВО / ВЫЙТИ", COL.btn2 } }
      if C.isOwner(cfg, nick) then table.insert(bar, 1, { "adm", "⚙ МЕНЮ ВЛАДЕЛЬЦА", COL.head }) end
      ui:bar(bar)
      local id, why = pick(nick, 60, true)
      if why == "left" then break end
      if id == "bye" then
        ui:clear(cfg.name, nick)
        ui:center(8, "Спасибо за покупки! До свидания!", COL.yel)
        ui:center(11, "Сойдите с плиты PIM. Коснитесь экрана, чтобы продолжить.", COL.dim)
        local x, w2 = waitTouch(nick, 600, true)
        if not x then break end
      elseif id == "adm" then adminMenu(nick)
      elseif not bal then say(nick, "Нет связи", "Банк не отвечает. Подождите немного.", COL.bad, 5, true)
      elseif id == "buy" then custBuy(nick)
      elseif id == "sell" then custSell(nick)
      elseif id == "dep" then
        if not cfg.money then say(nick, "Нет", "Владелец ещё не настроил деньги.", COL.bad, 6, true)
        elseif have < 1 then say(nick, "Нет денег", "В инвентаре нет «" .. cfg.money.fp.label .. "». Подделки, переименованные и чужие предметы не принимаются.", COL.warn, 8, true)
        else custDeposit(nick, have) end
      elseif id == "wd" then
        if not cfg.money then say(nick, "Нет", "Владелец ещё не настроил деньги.", COL.bad, 6, true) else custWithdraw(nick, bal) end
      elseif id == "owed" then
        local r = bankCall({ op = "owed", nick = nick })
        if r and r.ok then result(nick, trade:claim(nick, r.list)) end
      end
    end
  end
  L.log("ИГРОК ушёл:", nick)
end

---------------------------------------------------------------- мастер настройки
local DIRS = { "DOWN", "UP", "NORTH", "SOUTH", "EAST", "WEST" }
local OPP = { DOWN = "UP", UP = "DOWN", NORTH = "SOUTH", SOUTH = "NORTH", EAST = "WEST", WEST = "EAST" }
local function detectDirs(owner)
  while true do
    ui:clear("Шаг: проверка PIM и МЭ-интерфейса", owner)
    ui:para(3, 3, ui.w - 6, "1) Встаньте на PIM.\n2) Положите 1 любой обычный предмет (лучше «Деньги») в ПЕРВЫЙ слот хотбара.\n3) Нажмите ПРОВЕРИТЬ.\n\nШоп отправит 1 шт. в МЭ и вернёт обратно — так он узнает, с какой стороны МЭ-интерфейс.")
    ui:bar({ { "go", "ПРОВЕРИТЬ", COL.ok }, { "skip", "ПРОПУСТИТЬ", COL.btn2 } })
    local id = pick(owner, 600)
    if id == "skip" then return nil end
    local tmp = T.new({ pim = pim, me = me, bank = function() return nil end, jpath = DIR .. "setup_j.db" })
    if tmp:who() ~= owner then say(owner, "Ошибка", "На PIM стоите не вы (или никто). PIM видит: " .. tostring(tmp:who()), COL.bad)
    else
      local ok, s = pcall(pim.getStackInSlot, 1)
      s = ok and L.norm(s)
      if not s then say(owner, "Ошибка", "Первый слот пуст.", COL.bad)
      elseif s.tag then say(owner, "Ошибка", "Возьмите предмет без NBT (не зачарованный, не переименованный).", COL.bad)
      else
        local found
        for _, d in ipairs(DIRS) do
          local ok2, r = pcall(pim.pushItem, d, 1, 1)
          if ok2 and r == 1 then
            local ok3, r3 = pcall(me.exportItem, L.fingerprint(s), OPP[d], 1)
            local n = ok3 and type(r3) == "table" and r3.size or (ok3 and r3) or 0
            if n == 1 then found = d; break end
            say(owner, "Внимание", "Предмет ушёл в сторону " .. d .. ", но МЭ не вернула его в PIM. Скорее всего там стоит не МЭ-интерфейс (сундук?). Заберите предмет оттуда.", COL.bad, 30)
            return nil
          end
        end
        if found then
          say(owner, "Отлично", "МЭ-интерфейс найден: сторона " .. found .. " от PIM. Предмет вернулся к вам.", COL.ok, 8)
          return found, OPP[found], s
        end
        say(owner, "Не найдено", "PIM не смог отдать предмет ни в одну сторону. МЭ-интерфейс должен стоять ВПЛОТНУЮ к PIM (обычно прямо под ним), МЭ-сеть должна быть включена.", COL.bad)
      end
    end
  end
end
local function codeInput(owner)
  while true do
    local n = inputNumber(owner, false, { title = "Код сети", lines = "Введите код сети (12 цифр). Он показан на главном ПК: ⚙ → ПК СЕТИ.", hard = 999999999999, min = 100000000000 })
    if not n then return nil end
    return string.format("%012d", n)
  end
end
local function setup()
  attach()
  ui:clear("МАСТЕР НАСТРОЙКИ ПК-ШОПА")
  ui:para(3, 4, ui.w - 6, "Здравствуйте! Сейчас настроим магазин за несколько касаний.\n\nКоснитесь экрана. ВНИМАНИЕ: кто коснётся сейчас, тот станет ВЛАДЕЛЬЦЕМ магазина.", COL.yel)
  local _, _, owner = waitTouch(nil, 1e9)
  -- дискета с готовыми настройками?
  local fl = floppies()[1]
  local imp = fl and L.unser(fread(fl, EXPORT) or "")
  if type(imp) ~= "table" then imp = nil end
  ui:clear("Какой это ПК?", owner)
  local bw = math.floor((ui.w - 4) / 2)
  ui:btn("main", 2, 3, bw, 6, "ГЛАВНЫЙ ПК", COL.ok); ui:btn("terminal", 3 + bw, 3, bw, 6, "ЕЩЁ ОДИН ПК (терминал / админ)", COL.btn)
  ui:para(2, 10, ui.w - 3, "ГЛАВНЫЙ — один на магазин: хранит балансы и цены. Если ПК всего один — выбирайте ГЛАВНЫЙ.\nЕЩЁ ОДИН — вторая касса на варпе (с PIM) или админ-экран без PIM за прилавком. Нужна сетевая карта и кабель до главного ПК." ..
    (imp and "\n\nНайдена дискета с настройками — данные возьмём с неё." or ""), COL.dim)
  ui:bar({ { "quit", "ВЫЙТИ", COL.bad } })
  local role = pick(owner, 600)
  if role ~= "main" and role ~= "terminal" then return false end
  local newlc = { role = role, port = 4711 }
  if role == "main" then
    cfg = L.load(CFG_PATH, nil) or C.default()
    if imp and imp.cfg then C.apply(cfg, { op = "import", cfg = imp.cfg }) end
    C.apply(cfg, { op = "owner_add", nick = owner })
    newlc.secret = (imp and imp.net and imp.net.secret) or (lc and lc.secret) or string.format("%06d%06d", math.random(0, 999999), math.random(0, 999999))
  else
    if not modem then say(owner, "Нужна сетевая карта", "Вставьте сетевую карту (Network Card) и соедините этот ПК кабелем с главным. Потом запустите  shop setup  ещё раз.", COL.bad, 60); return false end
    newlc.secret = (imp and imp.net and imp.net.secret) or codeInput(owner)
    if not newlc.secret then return false end
    newlc.port = (imp and imp.net and L.int(imp.net.port, 1, 65535)) or 4711
    lc = newlc
    while true do
      ui:clear("Подключение к главному ПК", owner)
      ui:para(3, 4, ui.w - 6, "На ГЛАВНОМ ПК: ⚙ МЕНЮ ВЛАДЕЛЬЦА → ПК СЕТИ → ДОБАВИТЬ ПК.\nПотом здесь нажмите ПОДКЛЮЧИТЬ.")
      ui:bar({ { "go", "ПОДКЛЮЧИТЬ", COL.ok }, { "quit", "ОТМЕНА", COL.bad } })
      if pick(owner, 600) ~= "go" then return false end
      local tnet = N.new({ modem = modem, port = newlc.port, secret = newlc.secret, pull = event.pull, peers = function() return true end, statePath = DIR .. "net.db" })
      local id = tnet:broadcast("hello", { role = pim and "terminal" or "admin", name = (pim and "касса " or "админ ") .. modem.address:sub(1, 4) })
      local deadline = computer.uptime() + 5
      local mainAddr
      while computer.uptime() < deadline and not mainAddr do
        local ev = table.pack(event.pull(deadline - computer.uptime(), "modem_message"))
        if ev[1] then local m = tnet:accept(ev); if m and m.t == "hello_r" and m.re == id and type(m.b) == "table" and m.b.ok then mainAddr = m.from end end
      end
      tnet:close()
      if mainAddr then newlc.main = mainAddr; break end
      say(owner, "Нет ответа", "Главный ПК не ответил. Проверьте: кабель/ретранслятор, код сети, нажата ли «ДОБАВИТЬ ПК» на главном (действует 3 минуты).", COL.bad, 30)
    end
  end
  if pim and me then
    local dME, dPIM, s = detectDirs(owner)
    if dME then newlc.dirME, newlc.dirPIM = dME, dPIM end
    if s and role == "main" and not cfg.money then
      ui:clear("Это «Деньги»?", owner)
      ui:para(3, 4, ui.w - 6, "Предмет из первого слота: «" .. s.label .. "». Это предмет-валюта, который игроки будут вносить?")
      ui:bar({ { "yes", "ДА, ЭТО ДЕНЬГИ", COL.ok }, { "no", "НЕТ", COL.btn2 } })
      if pick(owner, 120) == "yes" then
        local v = inputNumber(owner, false, { title = "Ценность", lines = "Сколько " .. cfg.unit .. " стоит 1 шт.? (обычно 1)", def = 1 }) or 1
        C.apply(cfg, { op = "money_set", fp = { id = s.id, dmg = s.dmg, nbt = s.nbt, label = s.label }, value = v, fromPim = true })
      end
    end
  end
  lc = newlc
  L.save(LC_PATH, lc)
  if role == "main" then L.save(CFG_PATH, cfg) end
  -- автозапуск
  ui:clear("Автозапуск", owner)
  ui:para(3, 4, ui.w - 6, "Запускать магазин сам после перезагрузки ПК? (рекомендуется)")
  ui:bar({ { "yes", "ДА", COL.ok }, { "no", "НЕТ", COL.btn2 } })
  if pick(owner, 120) == "yes" then
    local line = "cd " .. DIR .. " && shop"
    local f = io.open("/home/.shrc", "r"); local cur = f and f:read("*a") or ""; if f then f:close() end
    if not cur:find(line, 1, true) then local g = io.open("/home/.shrc", "a"); if g then g:write(line .. "\n"); g:close() end end
  end
  L.log("НАСТРОЙКА завершена: роль", role, "владелец", owner)
  say(owner, "Готово!", role == "main" and "Магазин настроен. Дальше: ⚙ МЕНЮ ВЛАДЕЛЬЦА → ТОВАРЫ → + ДОБАВИТЬ.\n(Меню владельца открывается кнопкой ⚙ на экране, когда вы стоите на PIM, или касанием экрана, когда PIM нет.)" or "ПК подключён к главному. Товары и цены придут с главного ПК автоматически.", COL.ok, 30)
  return true
end

---------------------------------------------------------------- запуск
local function idle()
  ui:clear(cfg.name, (lc.role == "main" and "главный ПК" or "терминал"))
  if trade then
    ui:center(6, "ДОБРО ПОЖАЛОВАТЬ В МАГАЗИН!", COL.yel)
    ui:center(9, "Встаньте на плиту PIM перед экраном,")
    ui:center(10, "и меню появится само.")
    ui:center(13, "Товаров: " .. #cfg.goods .. "   Скупка: " .. #cfg.scupka, COL.dim)
    if not cfg.money then ui:center(15, "(владелец ещё не задал «Деньги»)", COL.dim) end
  else
    ui:center(8, "Этот ПК без PIM — экран владельца.", COL.yel)
    ui:center(10, "Владелец: коснитесь экрана, чтобы открыть меню.")
  end
  if not me and trade then ui:center(18, "Нет МЭ-интерфейса! Запустите shop_test", COL.bad) end
  local y = ui.h - 1
  ui:text(2, y, "ПК-шоп v" .. L.VERSION .. (net and ("  сеть: " .. (lc.role == "main" and ("ПК " .. nodeCount()) or "подключён")) or ""), COL.dim)
end
local function mainLoop()
  local lastWho
  idle()
  while true do
    drain(); periodic()
    local nick = trade and trade:who()
    if nick then
      local ok, err = pcall(session, nick)
      if not ok then if err == "выход" then error(err, 0) end L.log("ОШИБКА сеанса:", err) end
      idle()
    else
      if lastWho then idle() end
      local ev = table.pack(event.pull(1))
      if ev[1] == "touch" then
        local who = ev[6]
        if C.isOwner(cfg, who) and not (trade and trade:who()) then
          local ok, err = pcall(adminMenu, who)
          if not ok then if err == "выход" then error(err, 0) end L.log("ОШИБКА меню:", err) end
          idle()
        end
      elseif ev[1] == "modem_message" then onNet(ev)
      elseif ev[1] == "interrupted" and S.allowExit then error("выход", 0) end
    end
    lastWho = nick
  end
end

local function start()
  attach()
  local gpu = comp("gpu")
  if not gpu then io.stderr:write("Нужна видеокарта и экран\n"); return end
  ui = U.new(gpu)
  if args[1] == "setup" or not lc or not lc.role then
    if not setup() then ui:clear(""); return end
  end
  if lc.role == "main" then cfg = L.load(CFG_PATH, nil) or cfg end
  -- проверки
  local warn = {}
  if countComp("pim") > 1 then warn[#warn + 1] = "К ПК подключено несколько PIM — используется первый." end
  if countComp("me_interface") > 1 then warn[#warn + 1] = "Несколько МЭ-интерфейсов — используется первый." end
  if pim and me and not (lc.dirME and lc.dirPIM) then warn[#warn + 1] = "Стороны PIM/МЭ не проверены — запустите shop setup." end
  if pim and me and lc.dirME and lc.dirPIM then
    trade = T.new({ pim = pim, me = me, dirME = lc.dirME, dirPIM = lc.dirPIM, bank = bankCall, jpath = DIR .. "journal.db", cap = cfg.cap, strictME = cfg.strictME ~= false })
  end
  if lc.role == "main" then bank = B.new(DIR .. "bank.db") end
  if modem and lc.secret then
    local peers
    if lc.role == "main" then peers = function(from, t) return t == "hello" or cfg.nodes[from] ~= nil end
    else peers = function(from) return from == lc.main end end
    net = N.new({ modem = modem, port = lc.port or 4711, secret = lc.secret, peers = peers, pull = event.pull, statePath = DIR .. "net.db" })
  elseif lc.role ~= "main" then warn[#warn + 1] = "Нет сетевой карты — терминал не может связаться с главным ПК." end
  if lc.role ~= "main" then syncCfg() end
  if trade then
    local ok, sent = trade:recover()
    if not ok then warn[#warn + 1] = "Есть неотправленные в банк операции — отправим, когда будет связь." end
  end
  for _, w in ipairs(warn) do L.log("ВНИМАНИЕ:", w) end
  if #warn > 0 then say(nil, "Внимание", table.concat(warn, "\n"), COL.warn, 8) end
  L.log("ЗАПУСК: роль", lc.role, "PIM", pim and "да" or "нет", "МЭ", me and "да" or "нет", "сеть", net and "да" or "нет")
  mainLoop()
end
local ok, err = pcall(start)
if net then net:saveState(); net:close() end
if ui then pcall(function() ui.gpu.setBackground(0x000000); ui.gpu.setForeground(0xFFFFFF); ui.gpu.fill(1, 1, ui.w, ui.h, " ") end) end
if not ok and err ~= "выход" then
  L.log("АВАРИЯ:", err)
  io.stderr:write("Ошибка шопа: " .. tostring(err) .. "\nПодробности в " .. L.logPath .. "\n")
  if _G.SHOP_NORESTART ~= true then
    print("Перезапуск через 5 секунд (Ctrl+C — отменить)…")
    local okp, ev = pcall(event.pull, 5, "interrupted")
    if okp and ev == nil then
      local sh = require("shell"); sh.execute(DIR .. "shop.lua")
    end
  end
end
