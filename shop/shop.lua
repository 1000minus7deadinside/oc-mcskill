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
local Log = require("shop_log")
local Hud = require("shop_hud")
local Saver = require("shop_saver")
local args = { ... }
local COL = U.C
-- объявлены заранее: используются в меню владельца выше по файлу (иначе «attempt to call a nil value»)
local pricesText, allBalsText, pickCurrency, curBalOf

L.mkdir(DIR)
local LC_PATH, CFG_PATH = DIR .. "local.cfg", DIR .. "shop.cfg"
local lc = L.load(LC_PATH, nil)
local cfg = L.load(CFG_PATH, nil) or C.default()
C.migrate(cfg)
local ui, net, bank, trade
local pim, me, modem
local S = { pairUntil = 0, nextFlush = 0, nextSync = 0, meCache = nil, meSort = nil, noTimeout = false, balCache = {} }
-- выход из программы (меню владельца) и Ctrl+Alt+C владельца: пробрасываются наверх, не считаются ошибкой
local function isQuit(err) return err == "выход" or err == "interrupted" or err == "перенастройка" end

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

---------------------------------------------------------------- события (физическая клавиатура — основной ввод; Ctrl+C шоп не останавливает)
local handleMsg
local evHold = {}
local function rawPull(timeout)
  if #evHold > 0 then
    local ev = table.remove(evHold, 1)
    return table.unpack(ev, 1, ev.n or #ev)
  end
  if computer.pullSignal then
    -- если OpenOS бросает «interrupted» (Ctrl+Alt+C) — превращаем в событие: решает waitEvent (только владелец)
    local res = table.pack(pcall(computer.pullSignal, timeout))
    if res[1] then return table.unpack(res, 2, res.n) end
    if tostring(res[2]):find("interrupted", 1, true) then return "interrupted" end
    error(res[2], 0)
  end
  local ok, a, b, c, d, e, f, g, h = pcall(event.pull, timeout)
  if not ok then return "interrupted" end
  return a, b, c, d, e, f, g, h
end
local function onNet(ev) if net then local m = net:accept(ev); if m then handleMsg(m) end end end
-- метка экрана: касание, сделанное на старом экране, не нажмёт кнопку на новом
local function stampEv(ev) if ev and ev[1] == "touch" and ev.gen == nil then ev.gen = ui and ui.gen or 0 end return ev end
-- безопасная «передышка» для длинных циклов (список МЭ и т.п.): событие не теряется, а кладётся в очередь
-- ставим при каждом запуске: после повторного «shop» старая функция писала бы в старую очередь
_G.SHOP_YIELD = function()
  if not computer.pullSignal then return end
  local ok, a = pcall(function() return table.pack(computer.pullSignal(0)) end)
  if ok and a and a[1] then evHold[#evHold + 1] = stampEv(a) end
end
local function drain()
  while net and #net.pending > 0 do
    local m = table.remove(net.pending, 1)
    if m.ev then evHold[#evHold + 1] = m.ev elseif not m.ev then handleMsg(m) end
  end
end
local syncCfg, slog, hudSt
local function periodic()
  local now = computer.uptime()
  if trade and now >= S.nextFlush then S.nextFlush = now + 10; pcall(trade.flush, trade) end
  if lc and lc.role ~= "main" and net and lc.main and now >= S.nextSync then S.nextSync = now + 60; pcall(syncCfg) end
  if slog then pcall(slog.tick, slog) end
  if slog and lc and lc.role == "log" and net and lc.main and now >= (S.nextLogSync or 0) then
    S.nextLogSync = now + 15
    local pack = net:request(lc.main, "logsync", { after = slog.lastIn, n = 20 }, 3, 1)
    if pack and pack.ok and type(pack.list) == "table" then
      for i = 1, #pack.list do
        local rec = pack.list[i]
        if type(rec) == "table" and rec.typ then pcall(slog.emit, slog, rec.typ, rec) end
      end
    end
  end
  if hudSt and lc and (lc.hud or {}).on and now >= (S.nextHud or 0) then
    S.nextHud = now + ((lc.hud and lc.hud.interval) or 2)
    pcall(S.hudTick)
  end
end
local function sameNick(a, b)
  if not a or not b then return false end
  return L.nickKey(a) == L.nickKey(b) or a == b
end
local function keyAllowed(who, player)
  if not who then return false end
  if type(player) ~= "string" or player == "" then return false end
  return sameNick(who, player)
end
-- kind: touch, key, clip, left, timeout. Left при watch разворачивает сеанс (error "left").
local function waitEvent(who, timeout, watch)
  timeout = timeout or 90
  -- в мастере настройки таймеров нет: ждём, пока человек не нажмёт
  if S.noTimeout and timeout >= 5 then timeout = math.huge end
  local deadline = computer.uptime() + timeout
  local nextCheck = computer.uptime() + 1
  while true do
    drain(); periodic()
    local ev = table.pack(rawPull(math.max(0, math.min(1, deadline - computer.uptime()))))
    local n = ev[1]
    if n == "touch" then
      local stale = ev.gen ~= nil and ui ~= nil and ev.gen ~= ui.gen
      if not stale and (who == nil or sameNick(ev[6], who)) then return "touch", ev[3], ev[4], ev[6] end
    elseif n == "player_on" then
      return "player_on", ev[2]
    elseif n == "key_down" then
      if keyAllowed(who, ev[5]) then return "key", ev[3], ev[4], ev[5] end
    elseif n == "key_up" then
      -- глотаем, до оболочки не доходит
    elseif n == "clipboard" then
      if keyAllowed(who, ev[4]) then return "clip", ev[3], ev[4] end
    elseif n == "modem_message" then onNet(ev)
    elseif n == "player_off" and watch and who and (sameNick(ev[2], who) or ev[2] == who) then
      error("left", 0)
    elseif n == "interrupted" then
      -- Ctrl+Alt+C: покупатель выйти не может. Владелец (в своём меню) — выходит в OpenOS.
      if who and C.isOwner(cfg, who) then error("interrupted", 0) end
    end
    local now = computer.uptime()
    if watch and now >= nextCheck then
      nextCheck = now + 1
      if not trade or trade:who() ~= who then error("left", 0) end
    end
    if now > deadline then return "timeout" end
  end
end
-- только касание экрана: player_on / player_off и прочее пропускаем
local function waitTouch(who, timeout, watch)
  local deadline = computer.uptime() + (timeout or 90)
  while true do
    local left = deadline - computer.uptime()
    if left <= 0 and not S.noTimeout then return nil, "timeout" end
    local kind, a, b, c = waitEvent(who, math.max(left, 0.05), watch)
    if kind == "touch" then return a, b, c end
    if kind == "timeout" and computer.uptime() >= deadline and not S.noTimeout then return nil, "timeout" end
  end
end
-- opts.confirm: клавиши не подтверждают покупку (Enter игнорируется, Escape = отмена)
-- opts.keys: вернуть нажатие клавиши вызывающему
local function pick(who, timeout, watch, opts)
  opts = opts or {}
  while true do
    local kind, a, b, c = waitEvent(who, timeout, watch)
    if kind == "timeout" then return nil, "timeout" end
    if kind == "touch" then
      local id = ui:hit(a, b)
      if id then return id end
    elseif kind == "key" then
      if opts.confirm then
        if a == 27 then return "back" end
      elseif opts.keys then
        return "key", a, b
      end
    elseif kind == "clip" and opts.clip then
      return "clip", a
    end
  end
end
local function say(who, title, text, color, secs, watch)
  ui:clear(title or cfg.name, who)
  ui:para(3, 4, ui.w - 4, text, color or COL.text, ui.h - 8)
  ui:bar({ { "ok", "ПОНЯТНО", COL.btn } })
  pick(who, secs or 15, watch)
end
local function applyChar(s, ch, code, maxLen)
  maxLen = maxLen or 40
  s = s or ""
  if ch == 8 or ch == 127 or code == 14 then return unicode.sub(s, 1, -2)
  elseif ch == 13 then return s, "ok"
  elseif ch == 27 or code == 1 then return s, "esc"
  elseif type(ch) == "number" and ch >= 32 and ch ~= 127 then
    local c = L.uchr(ch)
    if c ~= "" and unicode.len(s) < maxLen then s = s .. c end
  end
  return s
end
local function applyKbId(s, id, maxLen)
  maxLen = maxLen or 40
  if id == "kBSP" or id == "k<" then return unicode.sub(s, 1, -2)
  elseif id == "kCLR" or id == "kC" then return ""
  elseif id == "kSPC" then
    if unicode.len(s) < maxLen then s = s .. " " end
    return s
  elseif id == "kOK" then return s, "ok"
  elseif id == "kHIDE" then return s, "hide"
  elseif id == "kLANG" then return s, "lang"
  elseif type(id) == "string" and id:sub(1, 2) == "c:" then
    if unicode.len(s) < maxLen then s = s .. id:sub(3) end
    return s
  elseif type(id) == "string" and id:sub(1, 1) == "k" and #id == 2 and id:sub(2):match("[%d]") then
    if #s < 12 then s = s .. id:sub(2); if s:match("^0%d") then s = s:sub(2) end end
    return s
  end
  return s
end

---------------------------------------------------------------- ввод числа (клавиатура + экранные кнопки)
local function inputNumber(who, watch, o)
  local v = o.def and tostring(o.def) or ""
  local hint, hintCol
  local step = math.max(1, o.step or 1)
  -- быстрые кнопки: в штуках, кратно шагу, не больше максимума, без повторов
  local quick, seen = {}, {}
  for _, q in ipairs(o.quick or {}) do
    local r = math.max(step, math.ceil(q / step) * step)
    if not seen[r] and r < (o.max or math.huge) and r <= (o.hard or L.MAXN) then seen[r] = true; quick[#quick + 1] = r end
  end
  local function draw()
    ui:clear(o.title, who)
    local kx = ui.w - 3 * ((ui.small and 5 or 7) + 1)
    ui:para(2, 3, kx - 4, o.lines or "", COL.text, ui.h - 9)
    if hint then ui:para(2, ui.h - 5, kx - 4, hint, hintCol or COL.bad, 2) end
    ui:keypad(v, kx)
    local bar = { { "ok", "ГОТОВО", COL.ok } }
    for _, q in ipairs(quick) do bar[#bar + 1] = { "q:" .. q, tostring(q), COL.btn } end
    if o.max then bar[#bar + 1] = { "max", (o.maxLabel or "МАКС") .. " " .. L.fmt(o.max), COL.sel } end
    bar[#bar + 1] = { "back", "ОТМЕНА", COL.bad }
    ui:bar(bar)
  end
  draw()
  while true do
    local kind, a, b = waitEvent(who, 120, watch)
    local id
    if kind == "timeout" then return nil, "timeout" end
    if kind == "touch" then id = ui:hit(a, b)
    elseif kind == "key" then
      if a == 13 then id = "ok"
      elseif a == 27 then id = "back"
      else
        local nv, act = applyChar(v, a, b, 12)
        if act == "esc" then id = "back" else v = nv:gsub("[^0-9]", ""); if v:match("^0%d") then v = v:sub(2) end; hint = nil; draw() end
      end
    end
    if id == "back" or (kind == "timeout") then return nil, id == "back" and "back" or kind end
    if id == "ok" then
      local raw = tonumber(v == "" and "0" or v)
      local lo, hi = o.min or 1, o.hard or L.MAXN
      if o.clamp and raw and o.max and raw > o.max then
        -- больше, чем можно: подставляем максимум и объясняем почему
        v = tostring(o.max); hintCol = COL.warn
        hint = "Больше нельзя: максимум " .. L.fmt(o.max) .. " шт." .. (o.why and (" (" .. o.why .. ")") or "") .. ". Подставлено " .. L.fmt(o.max) .. " — нажмите ГОТОВО."
        draw()
      elseif o.clamp and raw and step > 1 and raw >= lo and raw % step ~= 0 then
        -- не кратно пачке/партии: округляем вниз (минимум — одна пачка)
        local r = math.max(step, math.floor(raw / step) * step)
        if o.max and r > o.max then r = math.floor(o.max / step) * step end
        v = tostring(r); hintCol = COL.warn
        hint = (o.stepMsg or "Продаётся только по ") .. L.fmt(step) .. " шт. Округлено: " .. L.fmt(raw) .. " → " .. L.fmt(r) .. " шт. Нажмите ГОТОВО."
        draw()
      else
        local n = L.int(raw, lo, hi)
        if n and o.rejectOver and o.max and n > o.max then
          hint = o.overMsg and o.overMsg(n) or ("Больше, чем можно: максимум " .. L.fmt(o.max)); hintCol = COL.bad
          draw()
        elseif n then return n
        else
          hint = "Нужно целое число от " .. L.fmt(lo) .. (o.hard and (" до " .. L.fmt(o.hard)) or ""); hintCol = COL.bad
          v = ""; draw()
        end
      end
    elseif id == "max" then v = tostring(o.max); hint = nil; draw()
    elseif id and id:sub(1, 2) == "q:" then v = id:sub(3); hint = nil; draw()
    elseif id then
      v = applyKbId(v, id, 12)
      if type(v) == "string" and v:match("^0%d") then v = v:sub(2) end
      hint = nil; draw()
    end
  end
end
-- предупреждение перед выдачей больше 64 предметов (покупка, вывод, оплата скупки предметами)
local INV_WARN = "Убедитесь, что у вас есть место в инвентаре. Если места нет, предметы выпадут, и вернуть их будет проблематично."
local function invWarn(who, items)
  if (items or 0) <= 64 then return true end
  ui:clear("ВНИМАНИЕ: МЕСТО В ИНВЕНТАРЕ", who)
  ui:center(4, "Вы получите " .. L.fmt(items) .. " шт. — это больше одного стака (64).", COL.yel)
  ui:para(4, 7, ui.w - 8, INV_WARN, COL.bad, ui.h - 11)
  ui:bar({ { "go", "ПРОДОЛЖИТЬ", COL.ok }, { "no", "ОТМЕНА", COL.bad } })
  return pick(who, 60, true, { confirm = true }) == "go"
end
S.INV_WARN = INV_WARN

---------------------------------------------------------------- список с листанием, поиском и клавиатурой
-- o: title, count, row(i)->text,color, label(i)->строка для поиска, extra, header, empty, right, search, noKb
local function listScreen(who, watch, o)
  local q, lang, kb, page = "", "ru", false, 1
  local function per()
    local top, bot = 3, 4
    if o.search then top = 4 end
    if kb then bot = bot + ui:kbHeight() end
    return math.max(3, math.floor((ui.h - top - bot) / 2))
  end
  local srcN = o.count or 0
  local function labels()
    local get = o.label or function(i)
      local t = o.row(i)
      return L.lower(tostring(t or ""))
    end
    -- кэш lower на время экрана
    if not o._low or o._n ~= srcN then
      o._low = {}; o._n = srcN
      for i = 1, srcN do o._low[i] = L.lower(tostring(get(i) or "")); if i % 250 == 0 then L.yield() end end
    end
    return o._low
  end
  while true do
    srcN = o.count or 0
    local idx
    if o.search then
      local low = labels()
      idx = L.searchFilter(low, q, function(s) return s end)
    else
      idx = {}; for i = 1, srcN do idx[i] = i end
    end
    local rows = per()
    local pages = math.max(1, math.ceil(#idx / rows))
    if page > pages then page = pages end
    if page < 1 then page = 1 end
    ui:clear(o.title, (o.right or "") .. "  " .. #idx .. "/" .. srcN .. "  стр. " .. page .. "/" .. pages)
    local y0 = 2
    if o.search then ui:searchBar(q, 2); y0 = 3 end
    if o.header then ui:text(2, y0, ui:cut(o.header, ui.w - 2), COL.dim); y0 = y0 + 1 end
    if #idx == 0 then ui:center(8, (q ~= "" and "Нет совпадений. Сотрите поиск или напишите иначе.") or (o.empty or "Список пуст"), COL.dim) end
    for k = 1, rows do
      local j = (page - 1) * rows + k
      if j > #idx then break end
      local i = idx[j]
      local txt, color = o.row(i)
      local y = y0 + (k - 1) * 2
      ui:btn("r" .. i, 2, y, ui.w - 2, 1, "", (k % 2 == 0) and 0x1C2A3A or 0x24364A)
      ui:text(3, y, ui:cut(txt, ui.w - 4), color or COL.text, (k % 2 == 0) and 0x1C2A3A or 0x24364A)
    end
    local bar = {}
    if pages > 1 then bar[#bar + 1] = { "prev", "◄ НАЗАД" }; bar[#bar + 1] = { "next", "ВПЕРЁД ►" } end
    for _, e in ipairs(o.extra or {}) do bar[#bar + 1] = e end
    bar[#bar + 1] = { "back", "ВЫХОД", COL.bad }
    if kb then
      ui:keyboard(q, lang, 3)
      ui:bar(bar)
    else
      ui:bar(bar)
    end
    -- накапливаем быстрые нажатия, рисуем один раз
    local kind, a, b = waitEvent(who, 120, watch)
    local function eatKeys()
      while true do
        -- zero-timeout
        if #evHold == 0 and computer.pullSignal then
          local ev = table.pack(computer.pullSignal(0))
          if ev[1] then evHold[#evHold + 1] = ev else break end
        else break end
      end
    end
    if kind == "timeout" then return nil, "timeout" end
    local id
    if kind == "touch" then id = ui:hit(a, b)
    elseif kind == "key" then
      local nq, act = applyChar(q, a, b, 40)
      if act == "ok" or act == "esc" then
        if act == "esc" then if q ~= "" then q = ""; page = 1 else return nil, "back" end
        end
      else q = nq; page = 1 end
      eatKeys()
      -- доп. символы из очереди
      while #evHold > 0 and evHold[1][1] == "key_down" do
        local ev = table.remove(evHold, 1)
        if keyAllowed(who, ev[5]) then q = applyChar(q, ev[3], ev[4], 40); page = 1 end
      end
    elseif kind == "clip" then
      q = L.lower(tostring(a or "")):sub(1, 40); page = 1
    end
    if id == "back" then return nil, "back"
    elseif id == "prev" then page = page > 1 and page - 1 or pages
    elseif id == "next" then page = page < pages and page + 1 or 1
    elseif id == "kb" then kb = not kb
    elseif id == "kLANG" then lang = (lang == "ru") and "en" or "ru"
    elseif id == "kHIDE" then kb = false
    elseif id == "kOK" then kb = false
    elseif id and (id:sub(1, 2) == "c:" or id == "kBSP" or id == "kCLR" or id == "kSPC") then
      q = applyKbId(q, id, 40); page = 1
    elseif id and id:sub(1, 1) == "r" then return "row", tonumber(id:sub(2))
    elseif id then return id end
  end
end

---------------------------------------------------------------- банк и настройки (локально или по сети)
local function energyInfo()
  if computer.energy and computer.maxEnergy then
    local e, m = tonumber(computer.energy()), tonumber(computer.maxEnergy())
    if e and m and m > 0 then return e / m, e, m end
  end
  if Hud and Hud.readEnergy then
    local ok, r = pcall(Hud.readEnergy)
    if ok and r and r.max and r.max > 0 then return (r.stored or 0) / r.max, r.stored, r.max end
  end
end
local ENERGY_WARN, ENERGY_REFUSE = 0.20, 0.05
local function bankCall(req)
  local op = req and req.op
  local always = { commit = true, forceclose = true, openlist = true, accounts = true, bal = true, owed = true, owedone = true, visit = true }
  if lc.role == "main" then
    if bank and bank.blocked and not always[op] then
      return { ok = false, err = "диск банка переполнен или снимок повреждён — торговля приостановлена" }
    end
    if not always[op] then
      local pct = energyInfo()
      if pct and pct < ENERGY_REFUSE then
        return { ok = false, err = "мало энергии на главном ПК, подождите" }
      end
    end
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
  if not r or not r.ok then S.linkOk = false; return false end
  S.linkOk = true
  -- пропускаем только если эту версию уже получили в этом запуске (локальный cfg может быть «по умолчанию» с тем же номером)
  if r.ver == cfg.ver and S.syncedVer == r.ver then return true end
  local parts, ver = { r.data }, r.ver
  for i = 2, L.int(r.n, 1, 200) or 1 do
    local p = net:request(lc.main, "getcfg", { i = i }, 3, 2)
    if not p or not p.ok or p.ver ~= ver then return false end
    parts[i] = p.data
  end
  local new = L.unser(table.concat(parts))
  if type(new) ~= "table" or type(new.goods) ~= "table" then return false end
  cfg = new
  C.migrate(cfg)
  saveCfg()
  S.syncedVer = ver
  L.log("НАСТРОЙКИ: получена версия", ver)
  return true
end
local function cfgOp(op, nick)
  if not C.isOwner(cfg, nick) then return nil, "только владелец" end
  if lc.role == "main" then
    -- окно добавления ПК: открыто, пока не добавят ПК или владелец не нажмёт ЗАКРЫТЬ (без таймера)
    if op.op == "pair" then S.pairUntil = math.huge; S.pairAdded = nil; L.log("СЕТЬ: окно добавления ПК открыто", nick); return true end
    if op.op == "unpair" then S.pairUntil = 0; return true end
    if op.op == "pairstat" then return true, nil, computer.uptime() < S.pairUntil, S.pairAdded end
    local ok, err = C.apply(cfg, op)
    if ok then saveCfg(); L.log("НАСТРОЙКИ:", nick, op.op) end
    return ok, err
  end
  local r = net and net:request(lc.main, "cfgop", { op = op, by = nick }, 3, 3)
  if not r then return nil, "главный ПК не отвечает" end
  if r.ok and op.op ~= "pairstat" and op.op ~= "unpair" and op.op ~= "pair" then S.nextSync = 0; syncCfg() end
  return r.ok, r.err, r.open, r.added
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
    local st = L.norm(raw[i])
    if st then out[#out + 1] = { id = st.id, dmg = st.dmg, label = st.label, qty = st.qty, tag = st.tag, low = L.lower(st.label or "") } end
    if i % 500 == 0 then L.yield() end
  end
  raw = nil
  table.sort(out, function(a, b)
    if a.label ~= b.label then return a.label < b.label end
    if a.dmg ~= b.dmg then return a.dmg < b.dmg end
    return a.id < b.id
  end)
  for i, it in ipairs(out) do it.num = i end
  S.meCache = { t = computer.uptime(), list = out }
  return out
end
-- page/query: номера (num) всегда от сортировки по имени, даже если сейчас смотрим «по количеству»
local function meQuery(q, p, per, sort, exclude)
  sort = (sort == "qty") and "qty" or "name"
  per = L.int(per, 1, 40) or 8
  p = L.int(p, 1, 100000) or 1
  q = tostring(q or "")
  local list, err
  if me then list, err = meListLocal(p == 1 and q == "")
  elseif lc and lc.role == "main" then
    for addr in pairs(cfg.nodes) do
      if addr ~= exclude and net then
        local r = net:request(addr, "melist", { q = q, p = p, per = per, sort = sort }, 3, 1)
        if r and r.ok then return r end
      end
    end
    return { ok = false, err = "ни у одного ПК нет МЭ-интерфейса" }
  else
    if not (net and lc and lc.main) then return { ok = false, err = "к этому ПК не подключён МЭ-интерфейс" } end
    return net:request(lc.main, "melist", { q = q, p = p, per = per, sort = sort }, 4, 2) or { ok = false, err = "главный ПК не отвечает" }
  end
  if not list then return { ok = false, err = err } end
  local idx = L.searchFilter(list, q, function(it) return it.low or L.lower(it.label or "") end)
  if sort == "qty" then
    table.sort(idx, function(a, b)
      local qa, qb = list[a].qty or 0, list[b].qty or 0
      if qa == qb then return (list[a].num or a) < (list[b].num or b) end
      return qa > qb
    end)
  end
  local items = {}
  for j = (p - 1) * per + 1, math.min(#idx, p * per) do
    local it = list[idx[j]]
    items[#items + 1] = { id = it.id, dmg = it.dmg, label = it.label, qty = it.qty, tag = it.tag, i = it.num }
  end
  return { ok = true, total = #list, hits = #idx, items = items, sort = sort, q = q }
end
local function meByNumber(n)
  n = L.int(n, 1, 1000000)
  if not n then return nil end
  if me then
    local list = meListLocal(false)
    return list and list[n]
  end
  local r = meQuery("", n, 1, "name")
  -- fallback: request exact page of size 1 at index n with empty q and name sort
  if r and r.ok then
    -- with name sort and empty q, page n per=1 is item n
    local rr = meQuery("", n, 1, "name")
    local it = rr and rr.ok and rr.items[1]
    if it and it.i == n then return it end
  end
  if lc.role == "main" and net then
    for addr in pairs(cfg.nodes) do
      local rr = net:request(addr, "melist", { q = "", p = n, per = 1, sort = "name" }, 3, 1)
      local it = rr and rr.ok and rr.items and rr.items[1]
      if it and it.i == n then return it end
    end
  elseif net and lc.main then
    local rr = net:request(lc.main, "melist", { q = "", p = n, per = 1, sort = "name" }, 4, 2)
    local it = rr and rr.ok and rr.items and rr.items[1]
    if it and it.i == n then return it end
  end
end
-- карточка выбранного предмета: имя, id:damage, сколько в МЭ
local function confirmMEItem(who, it, o)
  ui:clear((o and o.confirmTitle) or "Выбран предмет", who)
  ui:center(4, "«" .. (it.label or "?") .. "»", COL.yel)
  ui:center(7, "ID: " .. tostring(it.id) .. "   damage: " .. tostring(it.dmg or 0), COL.text)
  ui:center(9, "Сейчас в МЭ: " .. L.fmt(it.qty or 0) .. " шт.", COL.text)
  if o and o.confirmNote then ui:center(11, o.confirmNote, COL.dim) end
  ui:bar({ { "ok", "ОК", COL.ok }, { "back", "ОТМЕНА", COL.bad } })
  return pick(who, 120) == "ok"
end
-- o.confirm — после выбора показать карточку предмета с [ОК] / [ОТМЕНА]; o.sort — сортировка по умолчанию
local function pickME(who, title, o)
  o = o or {}
  local p, q, lang, kb, sort = 1, "", "ru", false, o.sort or S.meSort or "name"
  local sel = nil
  while true do
    local kh = kb and ui:kbHeight() or 0
    local per = math.max(4, math.floor((ui.h - 8 - kh) / 2))
    ui:clear(title, who); ui:center(10, "Читаю МЭ-сеть…", COL.dim)
    local r = meQuery(q, p, per, sort)
    if not r or not r.ok then say(who, title, "Не удалось получить список МЭ: " .. tostring(r and r.err), COL.bad); return nil end
    local hits = r.hits or r.total
    local pages = math.max(1, math.ceil(hits / per))
    if p > pages then p = pages end
    ui:clear(title, "всего " .. r.total .. (q ~= "" and (", найдено " .. hits) or "") .. ", стр. " .. p .. "/" .. pages)
    ui:searchBar(q, 2)
    ui:text(2, 3, "Номер в списке не меняется от поиска и сортировки. Коснитесь строки или «НОМЕР».", COL.dim)
    for k, it in ipairs(r.items or {}) do
      local y = 4 + (k - 1) * 2
      local num = it.i or ((p - 1) * per + k)
      local bg = (sel and sel.i == num) and 0x2E7D32 or 0x24364A
      ui:btn("r" .. num, 2, y, ui.w - 2, 1, "", bg)
      ui:text(3, y, string.format("%s%4d. %s", (sel and sel.i == num) and "►" or " ", num, ui:cut(it.label, ui.w - 30)), it.tag and COL.dim or COL.text, bg)
      ui:text(ui.w - 22, y, (it.tag and "NBT! " or "") .. L.fmt(it.qty) .. " шт.", COL.yel, bg)
    end
    local bar = {
      { "prev", "◄" }, { "next", "►" },
      { "sort", (sort == "qty") and (ui.w >= 100 and "СОРТ: ПО КОЛ-ВУ" or "КОЛ-ВО") or (ui.w >= 100 and "СОРТ: ПО ИМЕНИ" or "ИМЯ"), COL.sel },
      { "num", "НОМЕР", COL.sel },
    }
    if o.confirm then
      bar[#bar + 1] = { "oksel", "ОК", sel and COL.ok or COL.btn2 }
    end
    bar[#bar + 1] = { "back", "ОТМЕНА", COL.bad }
    if kb then ui:keyboard(q, lang, 3) end
    ui:bar(bar)
    local kind, a, b = waitEvent(who, 180, false)
    local id
    if kind == "timeout" then return nil end
    if kind == "touch" then id = ui:hit(a, b)
    elseif kind == "key" then
      local nq, act = applyChar(q, a, b, 40)
      if act == "esc" then if q ~= "" then q = ""; p = 1 else return nil end
      elseif act ~= "ok" then q = nq; p = 1 end
    elseif kind == "clip" then q = tostring(a or ""):sub(1, 40); p = 1
    end
    if not id then
    elseif id == "back" then return nil
    elseif id == "prev" then p = p > 1 and p - 1 or pages
    elseif id == "next" then p = p < pages and p + 1 or 1
    elseif id == "sort" then sort = (sort == "qty") and "name" or "qty"; S.meSort = sort; p = 1
    elseif id == "kb" then kb = not kb
    elseif id == "kLANG" then lang = (lang == "ru") and "en" or "ru"
    elseif id == "kHIDE" or id == "kOK" then kb = false
    elseif id == "num" then
      local n = inputNumber(who, false, { title = title, lines = "Номер предмета из полного списка (1–" .. r.total .. "), не из отфильтрованного.", hard = r.total })
      if n then
        local it = meByNumber(n)
        if it then
          if it.tag then say(who, title, "У этого предмета есть NBT (зачарование, имя, заряд). Такие предметы нельзя добавить: их легко подделать.", COL.bad)
          elseif o.confirm then sel = it; sel.i = sel.i or sel.num
          else return it end
        else say(who, title, "Нет предмета с номером " .. n, COL.bad, 5) end
      end
    elseif id:sub(1, 2) == "c:" or id == "kBSP" or id == "kCLR" or id == "kSPC" then
      q = applyKbId(q, id, 40); p = 1
    elseif id:sub(1, 1) == "r" then
      local n = tonumber(id:sub(2))
      local it
      for _, x in ipairs(r.items or {}) do if x.i == n then it = x; break end end
      if not it then it = meByNumber(n) end
      if it then
        if it.tag then say(who, title, "У этого предмета есть NBT (зачарование, имя, заряд). Такие предметы нельзя добавить: их легко подделать.", COL.bad)
        elseif o.confirm then sel = it
        else return it end
      end
    elseif id == "oksel" then
      if not sel then say(who, title, "Сначала коснитесь предмета в списке.", COL.warn, 4)
      elseif confirmMEItem(who, sel, o) then return sel end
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
          S.pairUntil = 0; S.pairAdded = tostring(b.name or m.from)   -- ПК добавлен — окно закрываем
          net:reply(m, { ok = true, name = cfg.name, ver = cfg.ver })
        else L.log("СЕТЬ: не добавлен ПК", m.from, err) end
      elseif cfg.nodes[m.from] then
        -- уже добавленный ПК повторил «привет» (ответ потерялся / повторная настройка) — просто подтверждаем
        net:reply(m, { ok = true, name = cfg.name, ver = cfg.ver })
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
      local ok, err, open, added
      if type(b.op) ~= "table" or type(b.by) ~= "string" or not C.isOwner(cfg, b.by) then ok, err = nil, "только владелец"
      elseif b.op.op == "import" then ok, err = nil, "импорт — только на главном ПК"
      else ok, err, open, added = cfgOp(b.op, b.by) end
      net:reply(m, { ok = ok == true, err = err, ver = cfg.ver, open = open, added = added })
    elseif m.t == "melist" then
      net:reply(m, meQuery(b.q, b.p, b.per, b.sort, m.from))
    elseif m.t == "logsync" then
      net:reply(m, { ok = true, list = slog and slog:since(L.int(b.after, 0, 1e18) or 0, L.int(b.n, 1, 40) or 20) or {}, seq = slog and slog.seq })
    elseif m.t == "ping" then
      net:reply(m, { ok = true, ver = cfg.ver })
    end
  else
    if m.from ~= lc.main then return end
    if m.t == "cfgver" then if b.ver ~= cfg.ver then S.nextSync = 0 end
    elseif m.t == "melist" then net:reply(m, meQuery(b.q, b.p, b.per, b.sort))
    elseif m.t == "logev" and slog and lc.role == "log" then
      if type(b) == "table" and b.typ then pcall(slog.emit, slog, b.typ, b) end
    end
  end
end

---------------------------------------------------------------- админ-меню (только владельцы)
local function nodeCount() local n = 0; for _ in pairs(cfg.nodes) do n = n + 1 end return n end
local function admGoodEdit(who, e)
  while true do
    ui:clear("Товар №" .. e.id, who)
    ui:text(3, 3, e.fp.label, COL.yel)
    local prices = C.prices(e)
    ui:text(3, 4, "Цены за " .. L.fmt(e.per) .. " шт. (покупатель выбирает валюту):", COL.text)
    for i, pr in ipairs(prices) do
      ui:btn("pr:" .. pr.cur, 3, 4 + i, ui.w - 5, 1, L.fmt(pr.price) .. " " .. C.curName(cfg, pr.cur) .. " (" .. C.curShort(cfg, pr.cur) .. ")", COL.warn)
    end
    ui:text(3, 11, "Не продавать последние: " .. L.fmt(e.keep or 0) .. " шт.    Лимит за раз: " .. (e.max and L.fmt(e.max) or "нет"), COL.dim)
    ui:btn("price", 3, 13, 18, 2, "+ ЦЕНА"); ui:btn("per", 22, 13, 14, 2, "В ПАЧКЕ")
    ui:btn("keep", 37, 13, 14, 2, "ОСТАВЛЯТЬ"); ui:btn("max", 52, 13, 12, 2, "ЛИМИТ")
    ui:btn("del", 65, 13, 14, 2, "УДАЛИТЬ", COL.bad)
    local gbar = { { "back", "НАЗАД" } }
    if #prices > 1 then table.insert(gbar, 1, { "prdel", "УБРАТЬ ЦЕНУ", COL.bad }) end
    ui:bar(gbar)
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "prdel" then
      local cur = pickCurrency(who, "Убрать цену в какой валюте?")
      if cur then
        local ok, err = cfgOp({ op = "good_price", id = e.id, cur = cur, del = true }, who)
        if not ok then say(who, "Ошибка", err, COL.bad) end
      end
    elseif true then
    local pc = id and id:match("^pr:(%d+)$")
    if id == "price" or pc then
      local cur = pc or pickCurrency(who, "Цена в какой валюте?")
      if cur then
        local have
        for _, pr in ipairs(C.prices(e)) do if pr.cur == tostring(cur) then have = pr.price end end
        local n = inputNumber(who, false, { title = "Цена", lines = "Цена за пачку " .. e.per .. " шт. в «" .. C.curName(cfg, cur) .. "»", min = 0, def = have })
        if n then
          local ok, err = cfgOp({ op = "good_price", id = e.id, cur = cur, price = n }, who)
          if not ok then say(who, "Ошибка", err, COL.bad) end
        end
      end
    elseif id == "del" then
      ui:clear("Удалить товар?", who); ui:center(8, e.fp.label, COL.yel)
      ui:bar({ { "yes", "ДА, УДАЛИТЬ", COL.bad }, { "no", "НЕТ" } })
      if pick(who, 60) == "yes" then local ok, err = cfgOp({ op = "good_del", id = e.id }, who); if not ok then say(who, "Ошибка", err, COL.bad) end return end
    else
      local names = { price = "Цена за пачку (" .. cfg.unit .. ")", per = "Сколько штук в одной пачке", keep = "Сколько штук всегда оставлять в МЭ (0 — продавать всё)", max = "Максимум штук за одну покупку (0 — без лимита)" }
      local n = inputNumber(who, false, { title = names[id], lines = names[id], min = (id == "per") and 1 or 0, def = (id == "max" and (e.max or 0)) or e[id], quick = id ~= "price" and { 1, 16, 64 } or nil })
      if n then
        local ok, err = cfgOp({ op = "good_set", id = e.id, field = id, value = n }, who)
        if not ok then say(who, "Ошибка", err, COL.bad) else local _, ne = C.find(cfg.goods, e.id); e = ne or e end
      end
    end
    end
    local _, ne = C.find(cfg.goods, e.id); e = ne or e
  end
end
local function admGoods(who)
  while true do
    local act, i = listScreen(who, false, { title = "ТОВАРЫ НА ПРОДАЖУ", count = #cfg.goods, header = "№   Товар                                   Цена", search = true,
      label = function(k) return cfg.goods[k].fp.label end,
      row = function(k) local e = cfg.goods[k]; return string.format("%-3d ", e.id) .. ui:pad(e.fp.label, 38) .. " " .. pricesText(e) .. " / " .. e.per .. " шт" end,
      extra = { { "add", "+ ДОБАВИТЬ", COL.ok } }, empty = "Товаров нет. Нажмите «+ ДОБАВИТЬ»" })
    if not act then return end
    if act == "row" then admGoodEdit(who, cfg.goods[i])
    elseif act == "add" then
      local it = pickME(who, "Выберите предмет", { confirm = true, sort = "qty", confirmTitle = "Этот предмет — товар?" })
      if it then
        local per = inputNumber(who, false, { title = "Пачка", lines = it.label .. "\n\nСколько штук продавать одной пачкой? (1 — поштучно, 64 — стаком)", def = 1, hard = 2304, quick = { 1, 16, 64 } })
        local price = per and inputNumber(who, false, { title = "Цена", lines = it.label .. "\n\nЦена за пачку " .. per .. " шт. в " .. cfg.unit .. " (0 — бесплатно)", min = 0 })
        if per and price then
          local ok, err = cfgOp({ op = "good_add", fp = { id = it.id, dmg = it.dmg, label = it.label }, tag = it.tag, price = price, per = per }, who)
          say(who, ok and "Готово" or "Ошибка", ok and ("Добавлено: " .. it.label .. " — " .. L.fmt(price) .. " " .. cfg.unit .. " за " .. per .. " шт.") or err, ok and COL.ok or COL.bad, 6)
        end
      end
    end
  end
end
local function payOptText(p)
  if p.kind == "item" then return L.fmt(p.amount) .. " × «" .. (p.fp and p.fp.label or "?") .. "»" end
  return L.fmt(p.amount) .. " " .. C.curShort(cfg, p.cur or "1") .. " на баланс"
end
local function payText(e)
  local t = {}
  for _, p in ipairs(C.pays(e)) do t[#t + 1] = payOptText(p) end
  return table.concat(t, " / ")
end
-- спросить новый вариант оплаты. Возвращает pay или nil
local function askPayOption(who, label, lot)
  ui:clear("Чем платить за " .. lot .. " шт.?", who)
  ui:btn("bal", 3, 5, 36, 5, "НА БАЛАНС (валюта)", COL.ok); ui:btn("item", 42, 5, 36, 5, "ПРЕДМЕТОМ ИЗ МЭ (бартер)", COL.sel)
  ui:bar({ { "back", "ОТМЕНА", COL.bad } })
  local kind = pick(who, 60)
  if kind == "bal" then
    local cur = pickCurrency(who, "В какой валюте платить?")
    if not cur then return nil end
    local a = inputNumber(who, false, { title = "Оплата", lines = label .. "\n\nСколько " .. C.curShort(cfg, cur) .. " платить за партию " .. lot .. " шт.?" })
    if a then return { kind = "bal", amount = a, cur = cur } end
  elseif kind == "item" then
    local y = pickME(who, "Выберите предмет", { confirm = true, sort = "qty", confirmTitle = "Этим предметом платить?" })
    local a = y and inputNumber(who, false, { title = "Оплата", lines = "Сколько штук «" .. y.label .. "» давать за партию " .. lot .. " шт.?", quick = { 1, 16, 64 } })
    local keep = a and inputNumber(who, false, { title = "Запас", lines = "Сколько «" .. y.label .. "» всегда оставлять в МЭ (не отдавать)? 0 — можно отдать всё", min = 0, def = 0 })
    if a and keep then return { kind = "item", amount = a, fp = { id = y.id, dmg = y.dmg, label = y.label }, keep = keep } end
  end
  return nil
end
local function admScOption(who, eid, idx)
  while true do
    local _, e = C.find(cfg.scupka, eid); if not e then return end
    local p = C.pays(e)[idx]; if not p then return end
    ui:clear("Вариант оплаты " .. idx, who)
    ui:text(3, 3, "За партию " .. L.fmt(e.lot) .. " шт. «" .. e.fp.label .. "»: " .. payOptText(p), COL.yel)
    if p.kind == "item" then ui:text(3, 4, "Оставлять в МЭ оплаты минимум: " .. L.fmt(p.keep or 0)) end
    ui:btn("amount", 3, 8, 24, 4, "СКОЛЬКО ПЛАТИМ", COL.btn)
    if p.kind == "item" then ui:btn("keep", 29, 8, 24, 4, "ЗАПАС ОПЛАТЫ", COL.btn) end
    ui:bar({ { "del", "УДАЛИТЬ ВАРИАНТ", COL.bad }, { "back", "НАЗАД" } })
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "del" then
      local ok, err = cfgOp({ op = "sc_opt_del", id = eid, idx = idx }, who)
      if ok then return end
      say(who, "Нельзя", err, COL.bad, 6)
    elseif id == "amount" or id == "keep" then
      local n = inputNumber(who, false, { title = "Изменить", lines = id == "amount" and "Сколько платить за одну партию (штук предмета или единиц валюты)?" or "Сколько предметов оплаты всегда оставлять в МЭ? 0 — можно отдать всё", min = id == "amount" and 1 or 0, def = p[id] or 0, quick = { 1, 16, 64 } })
      if n then
        local ok, err = cfgOp({ op = "sc_set", id = eid, field = id, value = n, idx = idx }, who)
        if not ok then say(who, "Ошибка", err, COL.bad) end
      end
    end
  end
end
local function admScEdit(who, e)
  local eid = e.id
  while true do
    local _, ne = C.find(cfg.scupka, eid); if not ne then return end
    e = ne
    local pays = C.pays(e)
    ui:clear("Скупка №" .. e.id, who)
    ui:text(3, 2, "Берём: " .. e.fp.label .. "    партия " .. L.fmt(e.lot) .. " шт.", COL.yel)
    ui:text(3, 3, "Лимит всего: " .. (e.maxTotal > 0 and L.fmt(e.maxTotal) or "нет") .. "    потолок в МЭ: " .. (e.stopAt > 0 and L.fmt(e.stopAt) or "нет"), COL.dim)
    ui:text(3, 5, "Варианты оплаты за партию (покупатель выбирает один):", COL.text)
    for i, p in ipairs(pays) do
      ui:btn("opt:" .. i, 3, 5 + i, ui.w - 5, 1, i .. ") " .. payOptText(p) .. (p.kind == "item" and ("   запас " .. L.fmt(p.keep or 0)) or ""), COL.warn)
    end
    local by = 13
    ui:btn("lot", 3, by, 18, 3, "ПАРТИЯ"); ui:btn("maxTotal", 22, by, 18, 3, "ЛИМИТ ВСЕГО"); ui:btn("stopAt", 41, by, 18, 3, "ПОТОЛОК В МЭ")
    ui:btn("del", 60, by, 18, 3, "УДАЛИТЬ", COL.bad)
    local bar = { { "back", "НАЗАД" } }
    if #pays < C.MAX_OPTS then table.insert(bar, 1, { "addopt", "ДОБАВИТЬ ВАРИАНТ", COL.ok }) end
    ui:bar(bar)
    local id = pick(who, 120)
    if not id or id == "back" then return end
    local oi = tonumber(id:match("^opt:(%d+)$"))
    if oi then admScOption(who, eid, oi)
    elseif id == "addopt" then
      local pay = askPayOption(who, e.fp.label, e.lot)
      if pay then
        local ok, err = cfgOp({ op = "sc_opt_add", id = eid, pay = pay }, who)
        if not ok then say(who, "Ошибка", err, COL.bad, 6) end
      end
    elseif id == "del" then
      ui:clear("Удалить из скупки?", who); ui:center(8, e.fp.label, COL.yel)
      ui:bar({ { "yes", "ДА, УДАЛИТЬ", COL.bad }, { "no", "НЕТ" } })
      if pick(who, 60) == "yes" then cfgOp({ op = "sc_del", id = eid }, who); return end
    else
      local cur = { lot = e.lot, maxTotal = e.maxTotal, stopAt = e.stopAt }
      local n = inputNumber(who, false, { title = "Изменить", lines = "Новое значение (0 — без ограничения, где можно)", min = id == "lot" and 1 or 0, def = cur[id], quick = { 1, 16, 64 } })
      if n then
        local ok, err = cfgOp({ op = "sc_set", id = eid, field = id, value = n }, who)
        if not ok then say(who, "Ошибка", err, COL.bad) end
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
    local act, i = listScreen(who, false, { title = "СКУПКА (магазин покупает у игроков)", count = #cfg.scupka, search = true,
      header = "№   Что берём                         Партия   Платим",
      label = function(k) return cfg.scupka[k].fp.label end,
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
      if src == "me" then it = pickME(who, "Выберите предмет", { confirm = true, sort = "qty", confirmTitle = "Этот предмет скупать?" }) elseif src == "inv" then it = itemFromSlot1(who) end
      if it and it.tag and not it.nbt then say(who, "Нельзя", "У предмета есть NBT — такие не скупаем (подделки).", COL.bad); it = nil end
      if it then
        local lot = inputNumber(who, false, { title = "Партия", lines = it.label .. "\n\nСколько штук магазин берёт за одну партию? (например 64)", def = 64, hard = 2304, quick = { 1, 16, 64 } })
        local pay = lot and askPayOption(who, it.label, lot)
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
-- ввод текста: физическая клавиатура или экранная (РУС/ENG)
local function inputText(who, o)
  local v = o.def or ""
  local lang = "ru"
  while true do
    ui:clear(o.title, who)
    ui:para(2, 2, ui.w - 3, o.lines or "", COL.text)
    ui:keyboard(v, lang, 3)
    ui:bar({ { "cancel", "ОТМЕНА", COL.bad } })
    local kind, a, b = waitEvent(who, 120, false)
    if kind == "timeout" then return nil end
    local id
    if kind == "touch" then id = ui:hit(a, b)
    elseif kind == "key" then
      local nv, act = applyChar(v, a, b, o.maxLen or 30)
      if act == "ok" then id = "kOK" elseif act == "esc" then return nil else v = nv end
    elseif kind == "clip" then
      v = unicode.sub(tostring(a or ""), 1, o.maxLen or 30)
    end
    if id == "cancel" then return nil end
    if id then
      local nv, act = applyKbId(v, id, o.maxLen or 30)
      if act == "ok" then
        if unicode.len(v) >= (o.minLen or 1) then return v end
      elseif act == "lang" then lang = lang == "ru" and "en" or "ru"
      elseif act ~= "hide" then v = nv end
    end
  end
end
local function curItemText(c)
  if not c.fp then return "предмет не выбран"
  end
  return "«" .. (c.fp.label or "?") .. "» (" .. c.fp.id .. ":" .. c.fp.dmg .. ")"
end
local function admCurrencyOne(who, cid)
  while true do
    local c = C.cur(cfg, cid); if not c then return end
    ui:clear("ВАЛЮТА: " .. c.name, who)
    ui:text(3, 3, "Название: " .. c.name, COL.yel)
    ui:text(3, 4, "Коротко: " .. (c.short or ""), COL.yel)
    ui:text(3, 5, "Вносится предметом: " .. curItemText(c))
    ui:btn("name", 3, 8, 24, 4, "НАЗВАНИЕ", COL.btn)
    ui:btn("short", 29, 8, 24, 4, "КОРОТКО", COL.btn)
    ui:btn("item", 55, 8, 24, 4, "СМЕНИТЬ ПРЕДМЕТ", COL.ok)
    local bar = { { "back", "НАЗАД" } }
    if c.id ~= "1" then table.insert(bar, 1, { "del", "УДАЛИТЬ ВАЛЮТУ", COL.bad }) end
    ui:bar(bar)
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "name" or id == "short" then
      local t = inputText(who, { title = id == "name" and "Название валюты" or "Короткое обозначение",
        def = id == "name" and c.name or c.short, maxLen = id == "name" and 30 or 12,
        lines = id == "name" and "Как валюта называется для покупателей. Например: Эмы"
          or "Коротко, рядом с числом. Например: эм" })
      if t and t ~= "" then
        local ok, err = cfgOp(id == "name" and { op = "cur_set", id = c.id, name = t } or { op = "cur_set", id = c.id, short = t }, who)
        if not ok then say(who, "Ошибка", err, COL.bad, 6) end
      end
    elseif id == "item" then
      local it = pickME(who, "Выберите предмет", { confirm = true, sort = "qty", confirmTitle = "Новый предмет валюты" })
      local was = curItemText(c)
      if it then
        ui:clear("Сменить предмет?", who)
        ui:para(3, 3, ui.w - 6, "Валюта «" .. c.name .. "».\nСейчас: " .. curItemText(c) .. "\nБудет: «" .. (it.label or "?") .. "» (" .. it.id .. ":" .. it.dmg .. ")\n\nБалансы игроков не меняются. Меняется только предмет, которым вносят. Старый предмет больше не будет приниматься.", COL.warn)
        ui:bar({ { "yes", "СМЕНИТЬ", COL.bad }, { "no", "ОТМЕНА" } })
        if pick(who, 60) == "yes" then
          local ok, err = cfgOp({ op = "cur_set", id = c.id, fp = { id = it.id, dmg = it.dmg, nbt = it.nbt, label = it.label } }, who)
          if ok then L.log("ВАЛЮТЫ:", who, "сменил предмет валюты", c.name, ":", was, "->", "«" .. (it.label or "?") .. "» (" .. it.id .. ":" .. it.dmg .. ")", "(балансы не менялись)"); L.emit("cfg", { msg = "сменён предмет валюты «" .. c.name .. "»: " .. (it.label or "") .. " (" .. it.id .. ":" .. it.dmg .. ")", cls = nil })
          else say(who, "Ошибка", err, COL.bad, 6) end
        end
      end
    elseif id == "del" then
      ui:clear("Удалить валюту?", who)
      ui:center(6, "Удалить «" .. c.name .. "»? Балансы игроков в этой валюте останутся в банке.", COL.warn)
      ui:bar({ { "yes", "УДАЛИТЬ", COL.bad }, { "no", "НАЗАД" } })
      if pick(who, 60) == "yes" then
        local ok, err = cfgOp({ op = "cur_del", id = c.id }, who)
        if ok then return end
        say(who, "Нельзя", err, COL.bad, 8)
      end
    end
  end
end
-- ВАЛЮТЫ: список валют + вывод денег покупателям
local function admMoney(who)
  while true do
    C.migrate(cfg)
    local list = cfg.currencies or {}
    ui:clear("ВАЛЮТЫ", who)
    local y = 3
    for i, c in ipairs(list) do
      ui:btn("cur:" .. c.id, 3, y, ui.w - 5, 2, c.name .. "  (" .. (c.short or "") .. ")   —   " .. curItemText(c) .. (i == 1 and "   основная" or ""), COL.warn)
      y = y + 3
    end
    ui:text(3, y, "1 предмет = 1 единица валюты. Предмет выбирается из списка МЭ.", COL.dim)
    local bar = { { "back", "НАЗАД" } }
    if #list < C.MAX_CUR then table.insert(bar, 1, { "add", "ДОБАВИТЬ ВАЛЮТУ", COL.ok }) end
    table.insert(bar, #bar, { "wd", "ВЫВОД ДЕНЕГ: " .. (cfg.withdraw and "ВКЛ" or "ВЫКЛ"), cfg.withdraw and COL.ok or COL.btn2 })
    ui:bar(bar)
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "add" then
      local it = pickME(who, "Выберите предмет", { confirm = true, sort = "qty", confirmTitle = "Этот предмет — валюта?" })
      local c1 = C.cur(cfg, "1")
      if it and c1 and not c1.fp then
        -- у «Эмов» ещё нет предмета: первый выбранный предмет предлагаем сделать эмами
        ui:clear("Это предмет для «" .. c1.name .. "»?", who)
        ui:para(3, 3, ui.w - 6, "У основной валюты «" .. c1.name .. "» ещё не выбран предмет.\n\nСделать «" .. (it.label or "?") .. "» (" .. it.id .. ":" .. it.dmg .. ") предметом для «" .. c1.name .. "»? Цены товаров и балансы считаются в «" .. c1.name .. "».", COL.yel)
        ui:bar({ { "yes", (c1.name == "Эмы") and "ДА, ЭТО ЭМЫ" or ("ДА, ДЛЯ «" .. c1.name .. "»"), COL.ok }, { "new", "НЕТ, НОВАЯ ВАЛЮТА", COL.btn }, { "back", "ОТМЕНА", COL.bad } })
        local a = pick(who, 60)
        if a == "yes" then
          local ok, err = cfgOp({ op = "cur_set", id = "1", fp = { id = it.id, dmg = it.dmg, nbt = it.nbt, label = it.label } }, who)
          if ok then
            L.log("ВАЛЮТЫ:", who, "выбрал предмет валюты", c1.name, ": «" .. (it.label or "?") .. "» (" .. it.id .. ":" .. it.dmg .. ")")
            say(who, "Готово", "«" .. c1.name .. "» вносятся предметом «" .. (it.label or "?") .. "».", COL.ok, 6)
          else say(who, "Ошибка", err, COL.bad, 6) end
          it = nil
        elseif a ~= "new" then it = nil end
      end
      if it then
        local name = inputText(who, { title = "Название валюты", def = it.label, maxLen = 30,
          lines = "Как валюта называется для покупателей. По умолчанию — имя предмета." })
        local short
        if name ~= nil then
          if name == "" then name = it.label end
          short = inputText(who, { title = "Коротко", def = name, maxLen = 12,
            lines = "Короткое обозначение рядом с числом." })
        end
        if name ~= nil and short ~= nil then
          if short == "" then short = name end
          local ok, err = cfgOp({ op = "cur_add", fp = { id = it.id, dmg = it.dmg, nbt = it.nbt, label = it.label }, name = name, short = short }, who)
          if not ok then say(who, "Ошибка", err, COL.bad, 6) end
        end
      end
    elseif id == "wd" then
      cfgOp({ op = "set", key = "withdraw", value = not cfg.withdraw }, who)
    elseif id:sub(1, 4) == "cur:" then
      admCurrencyOne(who, id:sub(5))
    end
  end
end
local function admAccounts(who)
  local r = bankCall({ op = "accounts", by = who })
  if not r or not r.ok then say(who, "Ошибка", "Банк: " .. tostring(r and r.err or "нет связи"), COL.bad); return end
  local list = r.list
  local act, i = listScreen(who, false, { title = "БАЛАНСЫ ИГРОКОВ", count = #list, search = true,
    label = function(k) return (list[k].n or list[k][1] or "") end,
    row = function(k)
      local e = list[k]
      local name, bal = e.n or e[1], e.bal or e[2]
      local extra = ""
      if e.visits then extra = "   визитов " .. L.fmt(e.visits) .. (e.last and ("  был " .. e.last) or "") .. "  +"..L.fmt(e.tin or 0).." / −"..L.fmt(e.tout or 0) end
      local parts = {}
      for _, c in ipairs(cfg.currencies or {}) do parts[#parts + 1] = L.fmt(curBalOf(e.bals, c.id)) .. " " .. (c.short or c.name) end
      if #parts == 0 then parts[1] = L.fmt(bal) .. " " .. cfg.unit end
      return ui:pad(name, 18) .. " " .. table.concat(parts, "  ") .. extra
    end })
  if act ~= "row" then return end
  local e = list[i]
  local nick = e.key or e.n or e[1]
  while true do
    ui:clear("Баланс " .. (e.n or nick), who)
    local y = 3
    for _, c in ipairs(cfg.currencies or {}) do
      ui:text(4, y, (c.name or "") .. ": " .. L.fmt(curBalOf(e.bals, c.id)) .. " " .. (c.short or ""), COL.yel)
      y = y + 1
    end
    if e.visits then ui:text(4, y + 1, "Визитов: " .. L.fmt(e.visits) .. (e.last and ("   последний: " .. e.last) or ""), COL.dim) end
    ui:btn("plus", 3, 12, 36, 3, "+ НАЧИСЛИТЬ", COL.ok); ui:btn("minus", 42, 12, 36, 3, "− СПИСАТЬ", COL.bad)
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 60)
    if not id or id == "back" then return end
    if id == "plus" or id == "minus" then
      local cur = pickCurrency(who, "Какая валюта?")
      if cur then
        local n = inputNumber(who, false, { title = id == "plus" and "Начислить" or "Списать", lines = "Сколько " .. C.curShort(cfg, cur) .. "? Записывается в журнал." })
        if n then
          local rr = bankCall({ op = "adjust", tx = L.newId(), nick = nick, delta = id == "plus" and n or -n, by = who, cur = cur })
          S.balCache = {}
          if rr and rr.ok then
            e.bals = e.bals or {}
            e.bals[tostring(cur)] = rr.bal
            if tostring(cur) == "1" then e.bal = rr.bal end
          end
          say(who, "Баланс", rr and rr.ok and ("Теперь " .. L.fmt(rr.bal) .. " " .. C.curShort(cfg, cur)) or ("Ошибка: " .. tostring(rr and rr.err)), nil, 5)
        end
      end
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
-- код сети группами по 4 цифры: 0123 4567 8901
local function codeGroups(s)
  s = tostring(s or "")
  return (s:gsub("(%d%d%d%d)", "%1 "):gsub("%s+$", ""))
end
-- окно «ДОБАВИТЬ ПК»: без таймера. Закрывается само, когда ПК добавлен, или кнопкой ЗАКРЫТЬ.
local function pairScreen(who)
  local ok, err = cfgOp({ op = "pair" }, who)
  if not ok then say(who, "Добавление ПК", tostring(err or "не получилось"), COL.bad); return end
  local function draw(extra, col)
    ui:clear("ДОБАВЛЕНИЕ ПК — жду новый ПК", who)
    ui:para(3, 3, ui.w - 6, "Главный ПК ждёт новый ПК. Время не ограничено.\n\nНа новом ПК:\n1) shop setup\n2) ЕЩЁ ОДИН ПК (или ЛОГ-ПК)\n3) введите код сети и нажмите ПОДТВЕРДИТЬ\n4) нажмите ПОДКЛЮЧИТЬ", COL.text)
    ui:center(13, "КОД СЕТИ:  " .. codeGroups(lc.secret), COL.grn)
    if extra then ui:center(15, extra, col or COL.dim) end
    ui:bar({ { "close", "ЗАКРЫТЬ", COL.bad } })
  end
  draw()
  local nextPoll = 0
  while true do
    local id = pick(who, 1)
    if id == "close" then cfgOp({ op = "unpair" }, who); return end
    local now = computer.uptime()
    if now >= nextPoll then
      nextPoll = now + ((lc.role == "main") and 0 or 3)
      local okS, errS, open, added = cfgOp({ op = "pairstat" }, who)
      if okS and not open then
        S.pairAdded = nil
        say(who, "Готово", added and ("Новый ПК добавлен: " .. tostring(added)) or "Окно добавления закрыто.", added and COL.ok or COL.warn)
        return
      elseif not okS then
        draw("Нет связи с главным ПК: " .. tostring(errS) .. ". Пробую снова…", COL.warn)
      end
    end
  end
end
local function admNet(who)
  while true do
    ui:clear("ПК СЕТИ", who)
    ui:text(3, 3, "Роль этого ПК: " .. (lc.role == "main" and "ГЛАВНЫЙ" or "терминал"), COL.yel)
    ui:text(3, 4, "Код сети: " .. codeGroups(lc.secret), COL.grn)
    ui:text(3, 5, "Подключено ПК: " .. nodeCount() .. (net and ("   отброшено чужих сообщений: " .. net.dropped) or "   (нет сетевой карты)"))
    local y = 7
    for addr, n in pairs(cfg.nodes) do if y < 15 then ui:text(5, y, ui:cut(n.name .. "  " .. addr, ui.w - 8), COL.dim); y = y + 1 end end
    ui:btn("pair", 3, 16, 24, 3, "ДОБАВИТЬ ПК", COL.ok); ui:btn("del", 29, 16, 24, 3, "УДАЛИТЬ ВСЕ ПК", COL.bad)
    ui:btn("exp", 55, 16, 24, 3, "ЭКСПОРТ НА ДИСКЕТУ", COL.sel)
    local bar = { { "back", "НАЗАД" } }
    if lc.role == "main" then table.insert(bar, 1, { "imp", "ИМПОРТ С ДИСКЕТЫ", COL.sel }) end
    ui:bar(bar)
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "pair" then
      pairScreen(who)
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
    ui:text(3, 4, "Деньги можно сразу забирать из МЭ — балансы игроков не пострадают.", COL.dim)
    ui:text(3, 5, "Владельцы: " .. table.concat(cfg.owners, ", "), COL.yel)
    ui:btn("cap", 3, 8, 24, 3, "ЛИМИТ ЗА РАЗ"); ui:btn("own", 55, 8, 24, 3, "+ ВЛАДЕЛЕЦ", COL.ok)
    ui:btn("unown", 55, 12, 24, 3, "− ВЛАДЕЛЕЦ", COL.bad)
    ui:btn("exit", 3, 12, 24, 3, "ВЫЙТИ В OpenOS", COL.btn2)   -- на любой роли
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 120)
    if not id or id == "back" then return end
    if id == "cap" then
      local n = inputNumber(who, false, { title = "Лимит", lines = "Сколько штук максимум за одну покупку/продажу (2304 = 36 стаков)", def = cfg.cap, hard = 100000 })
      if n then cfgOp({ op = "set", key = "cap", value = n }, who) end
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
    local items = { { "goods", "ТОВАРЫ (продажа)", COL.ok }, { "sc", "СКУПКА", COL.ok }, { "money", "ВАЛЮТЫ", COL.warn },
      { "acc", "БАЛАНСЫ", COL.btn }, { "net", "ПК СЕТИ", COL.btn }, { "set", "НАСТРОЙКИ", COL.btn },
      { "log", "ЖУРНАЛ", COL.btn2 }, { "stuck", "ЗАВИСШИЕ ОПЕРАЦИИ", COL.btn2 }, { "hud", "ОЧКИ", COL.sel },
      { "saver", "ЗАСТАВКА", COL.sel } }
    for k, it in ipairs(items) do
      local c, r = (k - 1) % 3, math.floor((k - 1) / 3)
      ui:btn(it[1], 2 + c * (bw + 1), 3 + r * 6, bw, 5, it[2], it[3])
    end
    ui:bar({ { "back", "ВЫЙТИ ИЗ МЕНЮ", COL.bad } })
    local id = pick(who, 180)
    if not id or id == "back" then L.log("АДМИН: выход", who); return end
    local f = ({ goods = admGoods, sc = admScupka, money = admMoney, acc = admAccounts, net = admNet, set = admSettings, log = function(w) if lc.role=="log" then return S.logMenu(w) end return admLog(w) end, stuck = admStuck, hud = function(w) return S.admHud(w) end, saver = function(w) return S.admSaver(w) end })[id]
    if f then
      local ok, err = pcall(f, who)
      if not ok then if isQuit(err) then error(err, 0) end L.log("ОШИБКА меню:", err); say(who, "Ошибка", tostring(err), COL.bad, 10) end
    end
  end
end

---------------------------------------------------------------- покупатель
-- баланс с коротким кэшем (3 с): одна перерисовка экрана = один запрос к банку, а не 2–3
local function getBal(nick)
  local key = L.nickKey(nick) or tostring(nick)
  local c = S.balCache[key]
  local now = computer.uptime()
  if c and now - c.t < 3 then return c.bal, c.owed, c.bals end
  local r = bankCall({ op = "bal", nick = nick })
  if r and r.ok then
    c = { t = now, bal = r.bal, owed = r.owed or 0, bals = r.bals or { ["1"] = r.bal } }
    S.balCache[key] = c
    return c.bal, c.owed, c.bals
  end
  return nil
end
local function balReset() S.balCache = {} end
function curBalOf(bals, id) return (bals and (bals[tostring(id)] or 0)) or 0 end
function pricesText(e)
  local t = {}
  for _, pr in ipairs(C.prices(e)) do t[#t + 1] = L.fmt(pr.price) .. " " .. C.curShort(cfg, pr.cur) end
  return table.concat(t, " / ")
end
-- выбор валюты кнопками (для владельца). Возвращает id валюты или nil.
function pickCurrency(who, title, watch)
  local list = cfg.currencies or {}
  if #list <= 1 then return list[1] and list[1].id or "1" end
  ui:clear(title, who)
  local n = #list
  local cols = n <= 3 and 1 or 2
  local bw = math.floor((ui.w - 2 - (cols - 1)) / cols)
  local bh = math.max(3, math.min(5, math.floor((ui.h - 6) / math.ceil(n / cols))))
  for i, c in ipairs(list) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    ui:btn("c:" .. c.id, 2 + col * (bw + 1), 3 + row * (bh + 1), bw, bh, c.name .. " (" .. (c.short or "") .. ")", COL.btn)
  end
  ui:bar({ { "back", "НАЗАД" } })
  local id = pick(who, 120, watch)
  if id and id:sub(1, 2) == "c:" then return id:sub(3) end
  return nil
end
local function result(nick, r) balReset(); say(nick, r.ok and "ГОТОВО" or "НЕ ПОЛУЧИЛОСЬ", r.msg, r.ok and COL.ok or COL.bad, 10, true) end
-- выбор валюты оплаты покупки: активны только валюты, где хватает баланса
local function choosePayCurrency(nick, e, packs, bals)
  local prices = C.prices(e)
  if #prices == 1 then
    local pr = prices[1]
    local have = curBalOf(bals, pr.cur)
    local cost = packs * pr.price
    if have < cost then say(nick, "Не хватает", "Нужно " .. L.fmt(cost) .. " " .. C.curShort(cfg, pr.cur) .. ", у вас " .. L.fmt(have) .. ". Не хватает " .. L.fmt(cost - have) .. ".", COL.bad, 8, true); return nil end
    return pr
  end
  while true do
    ui:clear("Чем платить?", nick)
    ui:text(3, 2, e.fp.label .. " — " .. L.fmt(packs * e.per) .. " шт.", COL.yel)
    local n = #prices
    local cols = n <= 3 and 1 or 2
    local bw = math.floor((ui.w - 2 - (cols - 1)) / cols)
    local rows = math.ceil(n / cols)
    local bh = math.max(3, math.min(6, math.floor((ui.h - 7) / rows)))
    local any = false
    for i, pr in ipairs(prices) do
      local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
      local cost = packs * pr.price
      local have = curBalOf(bals, pr.cur)
      local label = L.fmt(cost) .. " " .. C.curShort(cfg, pr.cur)
      if have >= cost then
        ui:btn("pc:" .. i, 2 + col * (bw + 1), 4 + row * (bh + 1), bw, bh, label, COL.ok); any = true
      else
        ui:btn("no:" .. i, 2 + col * (bw + 1), 4 + row * (bh + 1), bw, bh, label .. "  — не хватает " .. L.fmt(cost - have), COL.btn2)
      end
    end
    ui:bar({ { "back", "НАЗАД", COL.bad } })
    local id = pick(nick, 60, true)
    if not id or id == "back" then return nil end
    local k = tonumber(id:match("^pc:(%d+)$"))
    if k then return prices[k] end
    local bad = tonumber(id:match("^no:(%d+)$"))
    if bad then
      local pr = prices[bad]
      say(nick, "Не хватает", "Не хватает " .. L.fmt(packs * pr.price - curBalOf(bals, pr.cur)) .. " " .. C.curShort(cfg, pr.cur) .. (any and ". Выберите другую валюту." or "."), COL.warn, 6, true)
    end
  end
end
local function custBuyItem(nick, e, bal, bals)
  bals = bals or { ["1"] = bal }
  -- максимум пачек по складу/месту/лимиту; по деньгам — лучшая из валют
  local bestMoney = 0
  for _, pr in ipairs(C.prices(e)) do
    local m = pr.price > 0 and math.floor(curBalOf(bals, pr.cur) / pr.price) or math.huge
    if m > bestMoney then bestMoney = m end
  end
  local eNoMoney = {}
  for k, v in pairs(e) do eNoMoney[k] = v end
  eNoMoney.price = 0
  local max, why, stock = trade:buyLimit(nick, eNoMoney, L.MAXN)
  if bestMoney < max then max = bestMoney; why = "не хватает баланса ни в одной валюте" end
  if max < 1 then say(nick, e.fp.label, "Сейчас купить нельзя: " .. why, COL.bad, 10, true); return end
  local n = inputNumber(nick, true, { title = "Купить: " .. e.fp.label, max = max * e.per, hard = trade.cap,
    step = e.per, stepMsg = "Продаётся только пачками по ", clamp = true, why = why, quick = { 1, 16, 64 },
    lines = "Цена: " .. pricesText(e) .. " за " .. e.per .. " шт.\nВ наличии: " .. L.fmt(stock) .. " шт.\n" ..
    "\nМожно купить максимум " .. L.fmt(max * e.per) .. " шт. (" .. why .. ")" .. (e.per > 1 and ("\n\nПродаётся пачками по " .. e.per .. " шт. — число округлится вниз до кратного " .. e.per .. ".") or "") .. "\n\nСколько штук купить? Наберите число справа или нажмите кнопку внизу." })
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
  local pr = choosePayCurrency(nick, e, packs, bals)
  if not pr then return end
  local cost = packs * pr.price
  local short = C.curShort(cfg, pr.cur)
  ui:clear("Подтвердите покупку", nick)
  ui:para(3, 4, ui.w - 6, e.fp.label .. "\n" .. L.fmt(packs * e.per) .. " шт. за " .. L.fmt(cost) .. " " .. short, COL.yel)
  ui:bar({ { "yes", "КУПИТЬ", COL.ok }, { "no", "ОТМЕНА", COL.bad } })
  if pick(nick, 60, true, { confirm = true }) ~= "yes" then return end
  if not invWarn(nick, packs * e.per) then return end
  ui:clear("Выдаю…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
  local be = {}
  for k, v in pairs(e) do be[k] = v end
  be.price = pr.price; be.cur = pr.cur
  result(nick, trade:buy(nick, be, packs, curBalOf(bals, pr.cur)))
end
local function custBuy(nick)
  while true do
    local bal, _, bals = getBal(nick)
    if not bal then say(nick, "Нет связи", "Банк магазина не отвечает. Попробуйте позже.", COL.bad, 8, true); return end
    local act, i = listScreen(nick, true, { title = "КУПИТЬ", right = allBalsText(nick), count = #cfg.goods, search = true,
      header = "Товар                                            Цена", empty = "Пока нечего купить",
      label = function(k) return cfg.goods[k].fp.label end,
      row = function(k) local e = cfg.goods[k]; return ui:pad(e.fp.label, 46) .. " " .. pricesText(e) .. " за " .. e.per .. " шт." end })
    if act ~= "row" then return end
    custBuyItem(nick, cfg.goods[i], bal, bals)
  end
end
local function rewardText(p, lots)
  if p.kind == "item" then return L.fmt(lots * p.amount) .. " × «" .. (p.fp and p.fp.label or "?") .. "»" end
  return L.fmt(lots * p.amount) .. " " .. C.curShort(cfg, p.cur or "1") .. " на баланс"
end
-- выбор варианта оплаты скупки. Возвращает idx, снимок условий
local function chooseSellOption(nick, e, lots)
  local opts = T.options(e)
  if #opts == 0 then say(nick, "Скупка", "У этой позиции нет оплаты.", COL.bad, 6, true); return nil end
  if #opts == 1 then
    local st = trade:optionStatus(nick, e, lots)[1]
    if st and not st.ok then
      say(nick, "Скупка", (st.why == "space" and "В инвентаре нет места для оплаты. Освободите место и попробуйте снова." or ("У магазина не хватает оплаты: можно сдать максимум " .. L.fmt((st.lots or 0) * e.lot) .. " шт.")), COL.warn, 8, true)
      return nil
    end
    return 1, T.snapshot(e, 1)
  end
  while true do
    local status = trade:optionStatus(nick, e, lots)
    ui:clear("Чем хотите получить оплату?", nick)
    ui:center(2, "Сдаёте " .. L.fmt(lots * e.lot) .. " шт. «" .. e.fp.label .. "»", COL.yel)
    local cols = #status <= 3 and 1 or 2
    local bw = math.floor((ui.w - 2 - (cols - 1)) / cols)
    local rows = math.ceil(#status / cols)
    local bh = math.max(3, math.min(5, math.floor((ui.h - 7) / rows)))
    for i, st in ipairs(status) do
      local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
      local txt = rewardText(st.pay, lots)
      if not st.ok then
        local mx = (st.lots or 0) * e.lot
        txt = txt .. "  —  " .. (st.why == "space" and "нет места для оплаты" or ("у магазина не хватает оплаты, макс. " .. L.fmt(mx) .. " шт."))
      end
      ui:btn("so:" .. i, 2 + col * (bw + 1), 4 + row * (bh + 1), bw, bh, txt, st.ok and COL.ok or COL.btn2)
    end
    ui:bar({ { "back", "НАЗАД" } })
    local id, why = pick(nick, 60, true)
    if why == "left" or id == "back" or not id then return nil end
    local k = tonumber(id:match("^so:(%d+)$"))
    if k and status[k] then
      if status[k].ok then return k, T.snapshot(e, k) end
      say(nick, "Недоступно", (status[k].why == "space" and "Этот вариант сейчас недоступен: в инвентаре нет места для оплаты." or "Этот вариант сейчас недоступен: у магазина не хватает оплаты."), COL.warn, 5, true)
    end
  end
end
local function custSell(nick)
  while true do
    local act, i = listScreen(nick, true, { title = "СКУПКА — магазин покупает у вас", count = #cfg.scupka, empty = "Сейчас магазин ничего не скупает", search = true,
      header = "Что берём                            Сколько    Что даём",
      label = function(k) return cfg.scupka[k].fp.label end,
      row = function(k) local e = cfg.scupka[k]; return ui:pad(e.fp.label, 36) .. string.format(" %6d шт. → ", e.lot) .. payText(e) end })
    if act ~= "row" then return end
    local e = cfg.scupka[i]
    local max, why, have = trade:sellLimit(nick, e)
    if max < 1 then say(nick, e.fp.label, "Сдать нельзя: " .. why .. "\nПринимаются только целые партии по " .. e.lot .. " шт., без зачарований и переименований.", COL.bad, 10, true)
    else
      local n = inputNumber(nick, true, { title = "Сдать: " .. e.fp.label, max = max * e.lot, hard = trade.cap,
        step = e.lot, stepMsg = "Принимаем только партиями по ", clamp = true, why = why, quick = { 1, 16, 64 },
        lines = "За каждые " .. e.lot .. " шт. вы получите " .. payText(e) .. "\nУ вас подходящих: " .. L.fmt(have) .. " шт.\nМожно сдать: " .. L.fmt(max * e.lot) .. " шт. (" .. why .. ")" ..
        (e.lot > 1 and ("\n\nПринимаем партиями по " .. e.lot .. " шт. — число округлится вниз до кратного " .. e.lot .. ".") or "") .. "\n\nСколько штук сдать? Наберите число справа или нажмите кнопку внизу." })
      if n then
        local lots = math.floor(n / e.lot)
        if lots > max then lots = max end
        if lots < 1 then say(nick, "Мало", "Нужно минимум " .. e.lot .. " шт.", COL.warn, 6, true)
        else
          local optIdx, shown = chooseSellOption(nick, e, lots)
          if optIdx then
            local p = shown
            ui:clear("Подтвердите", nick)
            ui:para(3, 4, ui.w - 6, "Сдать " .. L.fmt(lots * e.lot) .. " шт. «" .. e.fp.label .. "»\nи получить " .. rewardText(p, lots), COL.yel)
            ui:bar({ { "yes", "СДАТЬ", COL.ok }, { "no", "ОТМЕНА", COL.bad } })
            if pick(nick, 60, true, { confirm = true }) == "yes" and (p.kind ~= "item" or invWarn(nick, lots * p.amount)) then
              ui:clear("Принимаю…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
              result(nick, trade:sell(nick, e, lots, nil, optIdx, shown))
            end
          end
        end
      end
    end
  end
end
-- валюты, которые можно внести (у валюты задан предмет)
local function depositCurrencies()
  local out = {}
  for _, c in ipairs(cfg.currencies or {}) do if c.fp then out[#out + 1] = c end end
  return out
end
local function countHeld(fp)
  local st = trade and trade:scan()
  return st and T.count(st, fp) or 0
end
-- «У вас 128 Денег = 128 эм»
local function heldText(c, have)
  local item = c.fp and c.fp.label or "?"
  return "У вас " .. L.fmt(have) .. " «" .. item .. "» = " .. L.fmt(have) .. " " .. (c.short or c.name)
end
local function custDepositCurrency(nick, c)
  local have = countHeld(c.fp)
  if have < 1 then say(nick, "Нет", "В инвентаре нет «" .. (c.fp.label or "") .. "». Подделки, переименованные и повреждённые не принимаются.", COL.warn, 8, true); return end
  local n = inputNumber(nick, true, { title = "ВНЕСТИ: " .. c.name, max = math.min(have, trade.cap), maxLabel = "ВСЁ", quick = { 1, 16, 64 },
    rejectOver = true, hard = L.MAXN,
    overMsg = function() return "У вас только " .. L.fmt(have) .. ". Больше внести нельзя." end,
    lines = heldText(c, have) .. "\n\nСколько внести? Наберите число справа или нажмите кнопку внизу." })
  if not n then return end
  ui:clear("Подтвердите внесение", nick)
  ui:center(6, "Внесённую валюту вернуть нельзя.", COL.bad)
  ui:center(9, "Внести " .. L.fmt(n) .. " «" .. (c.fp.label or "") .. "»?", COL.yel)
  ui:btn("yes", 6, 13, 32, 5, "ДА, ВНЕСТИ", COL.ok); ui:btn("no", ui.w - 37, 13, 32, 5, "ОТМЕНА", COL.btn2)
  if pick(nick, 60, true, { confirm = true }) ~= "yes" then return end
  ui:clear("Принимаю…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
  result(nick, trade:deposit(nick, { fp = c.fp, value = 1, cur = c.id, name = c.name, short = c.short }, n))
end
local function custDeposit(nick)
  local list = depositCurrencies()
  if #list == 0 then say(nick, "Нет", "Владелец ещё не настроил валюту для внесения.", COL.bad, 6, true); return end
  if #list == 1 then return custDepositCurrency(nick, list[1]) end
  ui:clear("Что вносим?", nick)
  local cols = #list <= 3 and 1 or 2
  local bw = math.floor((ui.w - 2 - (cols - 1)) / cols)
  local bh = math.max(3, math.min(5, math.floor((ui.h - 6) / math.ceil(#list / cols))))
  for i, c in ipairs(list) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    local have = countHeld(c.fp)
    ui:btn("dc:" .. i, 2 + col * (bw + 1), 3 + row * (bh + 1), bw, bh, c.name .. "  (у вас " .. L.fmt(have) .. ")", have > 0 and COL.warn or COL.btn2)
  end
  ui:bar({ { "back", "НАЗАД" } })
  local id = pick(nick, 60, true)
  local k = id and tonumber(id:match("^dc:(%d+)$"))
  if k then custDepositCurrency(nick, list[k]) end
end
local function custWithdraw(nick, bal)
  local c1 = C.cur(cfg, "1")
  if not c1 or not c1.fp then say(nick, "ВЫВЕСТИ", "Владелец ещё не выбрал предмет для эмов.", COL.bad, 6, true); return end
  local m = { fp = c1.fp, value = 1 }
  local e = { fp = m.fp, price = 1, per = 1, keep = 0, wd = true, cur = "1" }
  local max, why = trade:buyLimit(nick, e, bal)
  if max < 1 then say(nick, "ВЫВЕСТИ", "Сейчас вывести нельзя: " .. why, COL.bad, 8, true); return end
  local n = inputNumber(nick, true, { title = "ВЫВЕСТИ ДЕНЬГИ", max = max, hard = trade.cap, clamp = true, why = why, quick = { 1, 16, 64 },
    lines = "Баланс: " .. L.fmt(bal) .. " " .. cfg.unit .. "\n1 шт. «" .. m.fp.label .. "» = " .. m.value .. " " .. cfg.unit .. "\nМожно вывести: " .. L.fmt(max) .. " шт. (" .. why .. ")\n\nСколько штук выдать? Наберите число справа или нажмите кнопку внизу." })
  if not n then return end
  if n > max then n = max end
  if not invWarn(nick, n) then return end
  ui:clear("Выдаю деньги…", nick); ui:center(10, "Не сходите с PIM", COL.yel)
  result(nick, trade:buy(nick, e, n, bal))
end
-- все балансы игрока: «Эмы: 10  Железо: 2»
function allBalsText(nick)
  local _, _, bals = getBal(nick)
  local parts = {}
  for _, c in ipairs(cfg.currencies or {}) do
    parts[#parts + 1] = (c.short or c.name) .. ": " .. L.fmt(curBalOf(bals, c.id))
  end
  if #parts == 0 then local b = select(1, getBal(nick)); return L.fmt(b or 0) .. " " .. tostring(cfg.unit) end
  return table.concat(parts, "   ")
end
local function session(nick)
  L.log("ИГРОК встал на PIM:", nick)
  L.emit("session", { nick = nick, msg = "встал на PIM", cls = "N" })
  local offered = false
  local greeted = false
  local greet
  do
    local vr = bankCall({ op = "visit", nick = nick })
    if vr and vr.ok then
      greet = { isNew = vr.isNew, name = vr.name or nick, bal = vr.bal, visits = vr.visits }
    end
  end
  while trade:who() == nick do
    local bal, owed = getBal(nick)
    if greet and greet.bal == nil then greet.bal = bal end
    local have, offerCur = 0, nil
    do
      local dc = depositCurrencies()
      if #dc > 0 then
        local st = trade:scan()
        if st then
          for _, c in ipairs(dc) do
            local n = T.count(st, c.fp)
            if n > have then have, offerCur = n, c end
          end
        end
      end
    end
    local hello = (not greet or greet.isNew) and ("Здравствуйте, " .. nick .. "!")
      or ("С возвращением, " .. (greet.name or nick) .. "! Ваш баланс — " .. allBalsText(nick))
    -- «у вас 128, хотите внести?»
    if bal and have > 0 and not offered then
      offered = true
      ui:clear(cfg.name, nick)
      ui:center(6, hello, COL.yel)
      ui:center(9, "У вас " .. L.fmt(have) .. " шт. «" .. ((offerCur and offerCur.fp.label) or "") .. "» = " .. L.fmt(have) .. " " .. ((offerCur and (offerCur.short or offerCur.name)) or "") .. ". Хотите внести на баланс?")
      ui:btn("yes", 6, 13, 32, 5, "ДА, ВНЕСТИ", COL.ok); ui:btn("no", ui.w - 37, 13, 32, 5, "НЕТ", COL.btn2)
      local id, why = pick(nick, 30, true)
      if id == "yes" then custDeposit(nick, have) elseif why == "left" then break end
    else
      ui:clear(cfg.name, nick .. "  |  " .. (bal and ("Баланс — " .. allBalsText(nick)) or "нет связи"))
      if not greeted then ui:center(2, hello, COL.yel); greeted = true end
      if not bal then ui:center(3, "Нет связи с банком магазина — операции с балансом временно недоступны", COL.bad) end
      local bw = math.floor((ui.w - 3) / 2)
      ui:btn("buy", 2, 3, bw, 5, "КУПИТЬ", COL.ok); ui:btn("sell", 3 + bw, 3, bw, 5, "ПРОДАТЬ (СКУПКА)", COL.sel)
      ui:btn("dep", 2, 9, bw, 5, "ВНЕСТИ ДЕНЬГИ" .. (have > 0 and (" (" .. L.fmt(have) .. ")") or ""), COL.warn)
      if cfg.withdraw then ui:btn("wd", 3 + bw, 9, bw, 5, "ВЫВЕСТИ ДЕНЬГИ", COL.btn) end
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
        custDeposit(nick)
      elseif id == "wd" then
        custWithdraw(nick, bal)
      elseif id == "owed" then
        local r = bankCall({ op = "owed", nick = nick })
        if r and r.ok then
          local tot = 0
          for _, d in ipairs(r.list or {}) do tot = tot + (d.qty or 0) end
          if invWarn(nick, tot) then result(nick, trade:claim(nick, r.list)) end
        end
      end
    end
  end
  L.log("ИГРОК ушёл:", nick)
  L.emit("session", { nick = nick, msg = "ушёл с PIM", cls = "N" })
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
            say(owner, "Внимание", "Предмет ушёл в сторону " .. d .. ", но МЭ не вернула его в PIM. Скорее всего, там стоит не МЭ-интерфейс (сундук?). Заберите предмет оттуда.", COL.bad, 30)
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
-- ввод кода сети: строка из 12 цифр (ноль в начале можно). Таймера нет. ПОДТВЕРДИТЬ / СТЕРЕТЬ / ОТМЕНА.
local function codeInput(owner, def)
  local v, hint, hintCol = tostring(def or ""):gsub("%D", ""):sub(1, 12), nil, nil
  local function draw()
    ui:clear("Код сети", owner)
    local kx = ui.w - 3 * ((ui.small and 5 or 7) + 1)
    ui:para(2, 3, kx - 4, "Введите код сети: 12 цифр. Он показан на главном ПК: ⚙ МЕНЮ ВЛАДЕЛЬЦА → ПК СЕТИ.\n\n" ..
      "Время НЕ ограничено — набирайте спокойно. Цифры — кнопками справа или на клавиатуре. Код может начинаться с нуля.\n\n" ..
      "< или СТЕРЕТЬ — убрать последнюю цифру, C — стереть всё.\nКогда код набран — нажмите ПОДТВЕРДИТЬ.", COL.text, ui.h - 12)
    ui:text(2, ui.h - 7, "Набрано: " .. (v == "" and "—" or codeGroups(v)) .. "   (" .. #v .. " из 12)", #v == 12 and COL.grn or COL.yel)
    if hint then ui:para(2, ui.h - 5, kx - 4, hint, hintCol or COL.bad, 2) end
    ui:keypad(codeGroups(v), kx)
    ui:bar({ { "ok", "ПОДТВЕРДИТЬ", #v == 12 and COL.ok or COL.btn2 }, { "bsp", "СТЕРЕТЬ", COL.warn }, { "back", "ОТМЕНА", COL.bad } })
  end
  draw()
  while true do
    local kind, a, b = waitEvent(owner, math.huge, false)
    local id
    if kind == "touch" then id = ui:hit(a, b)
    elseif kind == "key" then
      if a == 13 then id = "ok"
      elseif a == 27 then id = "back"
      elseif a == 8 or a == 127 or b == 14 then id = "bsp"
      elseif type(a) == "number" and a >= 48 and a <= 57 then id = "k" .. string.char(a) end
    elseif kind == "clip" then
      v = tostring(a or ""):gsub("%D", ""):sub(1, 12); hint = nil; draw()
    end
    if id == "back" then return nil
    elseif id == "ok" then
      if #v == 12 then return v end
      hint = "Нужно ровно 12 цифр, сейчас " .. #v .. "."; hintCol = COL.bad; draw()
    elseif id == "bsp" or id == "k<" then v = v:sub(1, -2); hint = nil; draw()
    elseif id == "kC" then v = ""; hint = nil; draw()
    elseif id and id:match("^k%d$") then
      if #v < 12 then v = v .. id:sub(2); hint = nil
      else hint = "Уже 12 цифр. Нажмите ПОДТВЕРДИТЬ или СТЕРЕТЬ."; hintCol = COL.warn end
      draw()
    end
  end
end
-- настройки с главного ПК во временную таблицу (ничего не сохраняет)
local function fetchCfg(n, mainAddr)
  local r = n:request(mainAddr, "getcfg", { i = 1 }, 3, 2)
  if not r or not r.ok then return nil end
  local parts = { r.data }
  for i = 2, L.int(r.n, 1, 200) or 1 do
    local p = n:request(mainAddr, "getcfg", { i = i }, 3, 2)
    if not p or not p.ok or p.ver ~= r.ver then return nil end
    parts[i] = p.data
  end
  local new = L.unser(table.concat(parts))
  if type(new) ~= "table" or type(new.goods) ~= "table" then return nil end
  return new
end
-- экран с вопросом без таймера. Возвращает id кнопки.
local function askForever(who, title, text, color, buttons)
  ui:clear(title, who)
  ui:para(3, 3, ui.w - 6, text, color or COL.text, ui.h - 7)
  ui:bar(buttons)
  while true do
    local id = pick(who, math.huge)
    if id then return id end
  end
end
-- рукопожатие с главным ПК. Возвращает адрес главного или nil.
local function handshake(owner, port, secret, role)
  local tnet = N.new({ modem = modem, port = port, secret = secret, pull = rawPull, peers = function() return true end, statePath = DIR .. "net.db" })
  local helloRole = (role == "log" and "log") or (pim and "terminal") or "admin"
  local helloName = (helloRole == "log" and "лог " or (pim and "касса " or "админ ")) .. modem.address:sub(1, 4)
  ui:clear("Подключение к главному ПК", owner)
  ui:center(8, "Связываюсь с главным ПК…", COL.yel)
  local ids, mainAddr = {}, nil
  local t0 = computer.uptime()
  local nextHello = t0
  while computer.uptime() - t0 < 6 and not mainAddr do
    if computer.uptime() >= nextHello then
      local id = tnet:broadcast("hello", { role = helloRole, name = helloName })
      if id then ids[id] = true end
      nextHello = computer.uptime() + 2
    end
    local ev = table.pack(rawPull(0.5))
    if ev[1] == "modem_message" then
      local m = tnet:accept(ev)
      if m and m.t == "hello_r" and ids[m.re] and type(m.b) == "table" and m.b.ok then mainAddr = m.from end
    end
    -- касания и клавиши во время ожидания НЕ копим: иначе они нажмут кнопки на следующем экране
  end
  local rcfg = mainAddr and fetchCfg(tnet, mainAddr)
  pcall(function() tnet:saveState() end)
  tnet:close()
  return mainAddr, rcfg
end
local function knownOwners()
  local list = {}
  for _, o in ipairs((cfg and cfg.owners) or {}) do list[#list + 1] = o end
  if lc and type(lc.owner) == "string" then list[#list + 1] = lc.owner end
  return list
end
-- мастер. Возвращает true или false, "что не так". local.cfg и lc меняются ТОЛЬКО в конце, после успеха.
-- allowed: если задан список ников — мастер может пройти только они (аварийный перезапуск мастера на кассе).
local function setupSteps(allowed)
  ui:clear("МАСТЕР НАСТРОЙКИ ПК-ШОПА")
  local owner
  if allowed and #allowed > 0 then
    ui:para(3, 4, ui.w - 6, "Мастер настройки. Пройти его может только владелец: " .. table.concat(allowed, ", ") .. ".\n\nКоснитесь экрана.", COL.yel)
    while not owner do
      local _, _, who = waitTouch(nil, math.huge)
      local okw = false
      for _, a in ipairs(allowed) do if sameNick(a, who) then okw = true end end
      if okw then owner = who
      else
        ui:clear("МАСТЕР НАСТРОЙКИ ПК-ШОПА")
        ui:para(3, 4, ui.w - 6, "Вы (" .. tostring(who) .. ") не владелец. Мастер может пройти только: " .. table.concat(allowed, ", ") .. ".\n\nВладелец: коснитесь экрана.", COL.bad)
      end
    end
  else
    ui:para(3, 4, ui.w - 6, "Здравствуйте! Сейчас настроим магазин за несколько касаний. Время на каждый шаг не ограничено.\n\nКоснитесь экрана. ВНИМАНИЕ: кто коснётся сейчас, тот станет ВЛАДЕЛЬЦЕМ магазина.", COL.yel)
    local _
    _, _, owner = waitTouch(nil, math.huge)
  end
  if type(owner) ~= "string" or owner == "" then return false, "Не удалось узнать ник того, кто коснулся экрана." end
  -- дискета с готовыми настройками?
  local fl = floppies()[1]
  local imp = fl and L.unser(fread(fl, EXPORT) or "")
  if type(imp) ~= "table" then imp = nil end
  ui:clear("Какой это ПК?", owner)
  local bw = math.floor((ui.w - 4) / 2)
  ui:btn("main", 2, 3, bw, 5, "ГЛАВНЫЙ ПК", COL.ok)
  ui:btn("terminal", 3 + bw, 3, bw, 5, "ЕЩЁ ОДИН ПК (касса / админ)", COL.btn)
  ui:btn("log", 2, 9, ui.w - 3, 3, "ЛОГ-ПК (журнал на отдельном экране)", COL.sel)
  ui:para(2, 13, ui.w - 3, "ГЛАВНЫЙ — один на магазин: хранит балансы и цены. Если ПК всего один — выбирайте ГЛАВНЫЙ.\nЕЩЁ ОДИН — вторая касса (с PIM) или админ-экран без PIM.\nЛОГ-ПК — только журнал, без торговли. Кроме главного нужна сетевая карта и кабель через ретранслятор." ..
    (imp and "\n\nНайдена дискета с настройками — данные возьмём с неё." or ""), COL.dim)
  ui:bar({ { "quit", "ВЫЙТИ", COL.bad } })
  local role
  repeat role = pick(owner, math.huge) until role
  if role ~= "main" and role ~= "terminal" and role ~= "log" then return false, "Настройка отменена." end
  if lc and lc.role == "main" and role ~= "main" then
    local a = askForever(owner, "Этот ПК был ГЛАВНЫМ", "Сейчас этот ПК — ГЛАВНЫЙ: на нём балансы игроков и товары.\nЕсли сделать его кассой, он перестанет быть банком (файлы bank.* останутся на диске, но использоваться не будут).\n\nТочно продолжить?", COL.bad,
      { { "yes", "ДА, ПРОДОЛЖИТЬ", COL.warn }, { "no", "НЕТ", COL.ok } })
    if a ~= "yes" then return false, "Настройка отменена: ПК остался главным." end
  end

  local newlc = { role = role, port = 4711, owner = owner }
  if lc then newlc.hud = lc.hud; newlc.logDir = lc.logDir end
  local ncfg = cfg
  if role == "main" then
    ncfg = L.load(CFG_PATH, nil) or C.default()
    C.migrate(ncfg)
    if imp and imp.cfg then C.apply(ncfg, { op = "import", cfg = imp.cfg }) end
    C.apply(ncfg, { op = "owner_add", nick = owner })
    newlc.secret = (imp and imp.net and imp.net.secret) or (lc and lc.role == "main" and lc.secret) or string.format("%06d%06d", math.random(0, 999999), math.random(0, 999999))
    newlc.secret = tostring(newlc.secret)
  else
    attach()
    while not modem do
      local a = askForever(owner, "Нужна сетевая карта", "Вставьте сетевую карту (Network Card) в этот ПК и соедините его кабелем с главным (через ретранслятор).\nПотом нажмите ПОВТОРИТЬ.", COL.bad,
        { { "retry", "ПОВТОРИТЬ", COL.ok }, { "quit", "ВЫЙТИ", COL.bad } })
      if a ~= "retry" then return false, "Нет сетевой карты." end
      attach()
    end
    newlc.port = (imp and imp.net and L.int(imp.net.port, 1, 65535)) or 4711
    local code = imp and imp.net and imp.net.secret and tostring(imp.net.secret)
    local rcfg
    while not newlc.main do
      if not code then
        code = codeInput(owner)
        if not code then return false, "Ввод кода сети отменён." end
      end
      local a = askForever(owner, "Подключение к главному ПК", "Код сети: " .. codeGroups(code) .. "\n\n1) На ГЛАВНОМ ПК: ⚙ МЕНЮ ВЛАДЕЛЬЦА → ПК СЕТИ → ДОБАВИТЬ ПК.\n2) Потом здесь нажмите ПОДКЛЮЧИТЬ.\n\nВремя не ограничено: окно на главном ПК ждёт, пока вы не подключитесь.", COL.text,
        { { "go", "ПОДКЛЮЧИТЬ", COL.ok }, { "code", "ДРУГОЙ КОД", COL.sel }, { "quit", "ОТМЕНА", COL.bad } })
      if a == "quit" then return false, "Подключение отменено." end
      if a == "code" then code = nil
      else
        local mainAddr
        mainAddr, rcfg = handshake(owner, newlc.port, code, role)
        if mainAddr then newlc.main = mainAddr; newlc.secret = code
        else
          local b = askForever(owner, "Нет ответа", "Главный ПК не ответил.\n\nПроверьте:\n• на главном открыто окно ДОБАВИТЬ ПК (⚙ → ПК СЕТИ);\n• код сети: " .. codeGroups(code) .. ";\n• кабель и ретранслятор, сетевая карта в этом ПК.", COL.bad,
            { { "retry", "ПОВТОРИТЬ", COL.ok }, { "code", "ДРУГОЙ КОД", COL.sel }, { "quit", "ВЫЙТИ", COL.bad } })
          if b == "quit" then return false, "Главный ПК не ответил." end
          if b == "code" then code = nil end
        end
      end
    end
    if not rcfg then
      askForever(owner, "Подключено", "ПК подключён к главному, но настройки пока не получены. Касса получит их сама через минуту.", COL.warn, { { "ok", "ДАЛЬШЕ", COL.ok } })
    elseif not C.isOwner(rcfg, owner) then
      local a = askForever(owner, "Вы не владелец на главном ПК", "Подключено. Но на главном ПК вы (" .. owner .. ") не в списке владельцев: меню владельца здесь не откроется.\n\nДобавьте себя на ГЛАВНОМ ПК: ⚙ → НАСТРОЙКИ → + ВЛАДЕЛЕЦ.\nАварийное меню этого ПК (выход, перенастройка) вам доступно: правый верхний угол экрана.", COL.warn,
        { { "ok", "ДАЛЬШЕ", COL.ok }, { "quit", "ВЫЙТИ", COL.bad } })
      if a ~= "ok" then return false, "Настройка отменена." end
    end
  end
  if pim and me and role ~= "log" then
    local dME, dPIM = detectDirs(owner)
    if dME then newlc.dirME, newlc.dirPIM = dME, dPIM end
  end
  if role == "main" then
    local c1 = C.cur(ncfg, "1")
    if c1 and not c1.fp then
      ui:clear("Предмет для валюты «Эмы»", owner)
      ui:para(3, 3, ui.w - 6, "Выберите из списка МЭ предмет, который покупатели будут вносить как эмы (обычно «Деньги»). Можно пропустить и выбрать позже: ⚙ → ВАЛЮТЫ.")
      ui:bar({ { "pick", "ВЫБРАТЬ ИЗ МЭ", COL.ok }, { "skip", "ПОЗЖЕ", COL.btn2 } })
      local p
      repeat p = pick(owner, math.huge) until p
      if p == "pick" then
        local it = pickME(owner, "Выберите предмет", { confirm = true, sort = "qty", confirmTitle = "Этот предмет — эмы?" })
        if it then C.apply(ncfg, { op = "cur_set", id = "1", fp = { id = it.id, dmg = it.dmg, nbt = it.nbt, label = it.label } }) end
      end
    end
  end
  -- только теперь сохраняем: всё прошло успешно
  local okS, errS = L.save(LC_PATH, newlc)
  if not okS then return false, "Не удалось записать " .. LC_PATH .. ": " .. tostring(errS) end
  if role == "main" then
    local okC, errC = L.save(CFG_PATH, ncfg)
    if not okC then return false, "Не удалось записать " .. CFG_PATH .. ": " .. tostring(errC) end
    cfg = ncfg
  end
  lc = newlc
  -- автозапуск
  local a = askForever(owner, "Автозапуск", "Запускать магазин сам после перезагрузки ПК? (рекомендуется)", COL.text, { { "yes", "ДА", COL.ok }, { "no", "НЕТ", COL.btn2 } })
  if a == "yes" then
    local line = "cd " .. DIR .. " && shop"
    local f = io.open("/home/.shrc", "r"); local cur = f and f:read("*a") or ""; if f then f:close() end
    if not cur:find(line, 1, true) then local g = io.open("/home/.shrc", "a"); if g then g:write(line .. "\n"); g:close() end end
  end
  L.log("НАСТРОЙКА завершена: роль", role, "владелец", owner)
  askForever(owner, "Готово!", role == "main" and "Магазин настроен. Дальше: ⚙ МЕНЮ ВЛАДЕЛЬЦА → ТОВАРЫ → + ДОБАВИТЬ.\n(Меню владельца открывается кнопкой ⚙ на экране, когда вы стоите на PIM, или касанием экрана, когда PIM нет.)" or "ПК подключён к главному. Товары и цены придут с главного ПК автоматически.", COL.ok, { { "ok", "ПОНЯТНО", COL.btn } })
  return true
end
local function setup(allowed)
  attach()
  S.noTimeout = true
  local okRun, res, why = pcall(setupSteps, allowed)
  S.noTimeout = false
  if not okRun then
    if isQuit(res) then error(res, 0) end
    L.log("ОШИБКА мастера:", res)
    return false, "Ошибка в мастере: " .. tostring(res)
  end
  return res, why
end

---------------------------------------------------------------- запуск
local function diskWarnLine()
  if not slog then return nil end
  local d = slog:disk()
  if d.blocked then return "ДИСК ЖУРНАЛА ПОЛОН: важные записи на этом диске не пишутся. Сделайте АРХИВ. Магазин при этом работает." end
  if (d.warn or 0) >= 95 then return "Диск журнала заполнен на " .. math.floor(d.pct * 100) .. "%! Сделайте архив важных записей." end
  if (d.warn or 0) >= 80 then return "Диск журнала заполнен на " .. math.floor(d.pct * 100) .. "%. Пора архивировать." end
end


local saverSt, saverOn, saverPhase, saverNext = nil, false, 0, 0
local function saverCfg()
  local d = Saver.defaults()
  local sv = (cfg and cfg.saver) or d
  for k, v in pairs(d) do if sv[k] == nil then sv[k] = v end end
  if _G.SHOP_SAVER == false then sv = { on = false, text = sv.text, blink = sv.blink, fill = sv.fill, shadow = sv.shadow, period = sv.period } end
  return sv
end
local function saverStop()
  if saverSt then pcall(Saver.release, saverSt, ui and ui.gpu) end
  saverSt, saverOn, saverPhase = nil, false, 0
end
local function saverStart()
  if not ui or not Saver then return false end
  local sc = saverCfg()
  saverStop()
  saverSt = Saver.prepare(ui.gpu, ui.w, ui.h, sc.text or "WARP SKUP")
  saverPhase = 0
  Saver.paint(saverSt, ui.gpu, sc.fill, sc.shadow)
  saverOn = true
  saverNext = (computer.uptime and computer.uptime() or 0) + (sc.period or 1)
  return true
end
local function saverTick()
  if not saverOn or not saverSt then return end
  local sc = saverCfg()
  if sc.blink == false then return end
  local now = computer.uptime and computer.uptime() or 0
  if now < saverNext then return end
  saverNext = now + (tonumber(sc.period) or 1)
  saverPhase = 1 - saverPhase
  if saverPhase == 0 then Saver.recolor(saverSt, ui.gpu, sc.fill, sc.shadow)
  else Saver.recolor(saverSt, ui.gpu, sc.shadow, sc.fill) end
end

local function idle()
  local sc = saverCfg()
  if trade and sc.on ~= false then
    saverStart()
    return
  end
  saverStop()
  local roleRu = ({ main = "главный ПК", terminal = "терминал", log = "лог-ПК", admin = "админ-ПК" })[lc.role] or lc.role
  ui:clear(cfg.name, roleRu)
  local wline = diskWarnLine()
  if wline then ui:center(2, wline, COL.bad) end
  do
    local pct = energyInfo()
    if pct and pct < ENERGY_WARN then
      ui:center(wline and 3 or 2, string.format("Мало энергии на этом ПК: %d%%. Подключите питание.", math.floor(pct * 100)), COL.warn)
    end
  end
  if lc.role == "log" then
    ui:center(6, "ЖУРНАЛ МАГАЗИНА", COL.yel)
    ui:center(9, "Владелец: коснитесь экрана, чтобы открыть ленту.")
    if slog then
      local d = slog:disk()
      ui:center(13, string.format("Диск: %d%%  свободно %s  (ещё ~%s важных записей)", math.floor((d.pct or 0) * 100), L.fmt(d.free), L.fmt(d.est)), COL.dim)
    end
  elseif trade then
    ui:center(6, "ДОБРО ПОЖАЛОВАТЬ В МАГАЗИН!", COL.yel)
    ui:center(9, "Встаньте на плиту PIM перед экраном,")
    ui:center(10, "и меню появится само.")
    ui:center(13, "Товаров: " .. #cfg.goods .. "   Скупка: " .. #cfg.scupka, COL.dim)
    if #depositCurrencies() == 0 then ui:center(15, "(предмет для внесения ещё не выбран: ⚙ → ВАЛЮТЫ)", COL.dim) end
  else
    ui:center(8, "Этот ПК без PIM — экран владельца.", COL.yel)
    ui:center(10, "Владелец: коснитесь экрана, чтобы открыть меню.")
  end
  if not me and trade then ui:center(18, "Нет МЭ-интерфейса! Запустите shop_test", COL.bad) end
  ui:text(2, ui.h - 1, "ПК-шоп v" .. L.VERSION .. (net and ("  сеть: " .. (lc.role == "main" and ("ПК " .. nodeCount()) or "подключён")) or "") .. "   выход: ⚙ → НАСТРОЙКИ → ВЫЙТИ В OpenOS (аварийно: правый верхний угол)", COL.dim)
end


function S.admSaver(who)
  cfg.saver = cfg.saver or Saver.defaults()
  local presets = { 0x9933FF, 0xFFFFFF, 0x00FFFF, 0xFFFF00, 0xFF3333, 0x33FF33, 0xFF8800, 0x000000 }
  local function nextCol(c)
    for i, v in ipairs(presets) do if v == c then return presets[(i % #presets) + 1] end end
    return presets[1]
  end
  while true do
    local sv = saverCfg()
    cfg.saver = sv
    ui:clear("ЗАСТАВКА КАССЫ", who)
    ui:para(3, 2, ui.w - 6, "Когда на PIM никого нет, на кассе крупные буквы. По умолчанию две строки: WARP SKUP, фиолетовый и белый, с тенью, без подписи снизу.", COL.dim)
    ui:btn("on", 3, 6, 36, 3, "ПОКАЗЫВАТЬ: " .. (sv.on ~= false and "ДА" or "нет"), sv.on ~= false and COL.ok or COL.btn2)
    ui:btn("blink", 42, 6, 36, 3, "МИГАНИЕ: " .. (sv.blink ~= false and "ДА" or "выкл"), sv.blink ~= false and COL.ok or COL.btn2)
    ui:btn("text", 3, 10, 75, 3, "ТЕКСТ: " .. tostring(sv.text or "WARP SKUP"), COL.sel)
    ui:btn("fill", 3, 14, 36, 3, string.format("ЗАЛИВКА #%06X", sv.fill or 0x9933FF), sv.fill or COL.sel)
    ui:btn("shadow", 42, 14, 36, 3, string.format("ТЕНЬ #%06X", sv.shadow or 0xFFFFFF), COL.btn)
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 120)
    if not id or id == "back" then
      cfgOp({ op = "saver_set", on = sv.on, blink = sv.blink, text = sv.text, fill = sv.fill, shadow = sv.shadow, period = sv.period }, who)
      return
    end
    if id == "on" then sv.on = not (sv.on ~= false)
    elseif id == "blink" then sv.blink = not (sv.blink ~= false)
    elseif id == "fill" then sv.fill = nextCol(sv.fill or 0x9933FF)
    elseif id == "shadow" then sv.shadow = nextCol(sv.shadow or 0xFFFFFF)
    elseif id == "text" then
      local q, lang, kb = tostring(sv.text or "WARP SKUP"), "en", true
      while true do
        ui:clear("Текст заставки", who)
        ui:para(3, 3, ui.w - 6, "Латинские буквы, цифры и пробел. Пробел делит на две строки (как WARP SKUP). Максимум 24 знака.")
        ui:searchBar(q, 7)
        if kb then ui:keyboard(q, lang, 3) end
        ui:bar({ { "ok", "ГОТОВО", COL.ok }, { "back", "ОТМЕНА", COL.bad } })
        local kind, a, b = waitEvent(who, 60, false)
        local hid
        if kind == "touch" then hid = ui:hit(a, b)
        elseif kind == "key" then
          -- reuse applyChar if present; иначе просто копим печатное
          if type(applyChar) == "function" then
            local nq, act = applyChar(q, a, b, 24)
            if act == "ok" then sv.text = S and (Saver.normalize(nq)) or nq; break
            elseif act == "esc" then break
            else q = nq end
          end
        end
        if hid == "ok" or hid == "kOK" then sv.text = Saver.normalize(q); break
        elseif hid == "back" then break
        elseif hid == "kb" then kb = not kb
        elseif hid == "kLANG" then lang = lang == "ru" and "en" or "ru"
        elseif hid == "kHIDE" then kb = false
        elseif hid and (hid:sub(1, 2) == "c:" or hid == "kBSP" or hid == "kCLR" or hid == "kSPC") and type(applyKbId) == "function" then
          q = applyKbId(q, hid, 24)
        end
      end
    end
  end
end

function S.admHud(who)
  lc.hud = lc.hud or Hud.defaults()
  local h = lc.hud
  while true do
    local found = Hud.find()
    ui:clear("ОЧКИ (Terminal Glasses)", who)
    ui:text(3, 2, found and "Мост очков найден. Этот ПК будет показывать HUD." or "Мост не найден. Поставьте Terminal Glasses Bridge вплотную к адаптеру (мод OpenPeripheral).", found and COL.ok or COL.warn)
    if hudSt and hudSt.shared then ui:text(3, 3, "Мост без личных поверхностей: HUD виден всем, кто привязал очки к ЭТОМУ мосту. Привяжите только свои очки.", COL.warn) end
    local tog = {
      { "on", "HUD", h.on }, { "log", "ЛОГ (важные строки)", h.log }, { "stock", "КОЛИЧЕСТВО ТОВАРА", h.stock },
      { "faults", "СБОИ / СПОРНО", h.faults }, { "low", "ТОВАР ЗАКАНЧИВАЕТСЯ", h.low },
      { "deals", "ПОСЛЕДНИЕ 3 СДЕЛКИ", h.deals }, { "energy", "ЭНЕРГИЯ", h.energy }, { "watch", "НАБЛЮДАЕМЫЕ ПРЕДМЕТЫ", h.watch }
    }
    for i, t in ipairs(tog) do
      local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
      ui:btn(t[1], 2 + col * 39, 5 + row * 2, 37, 2, t[2] .. (t[3] and "  ВКЛ" or "  выкл"), t[3] and COL.ok or COL.btn2)
    end
    ui:btn("pos", 2, 14, 25, 2, "МЕСТО: " .. ((Hud.PRESETS[h.pos] or {}).name or h.pos))
    ui:btn("int", 28, 14, 25, 2, "ОБНОВЛЕНИЕ: " .. tostring(h.interval) .. " с")
    ui:btn("lowAt", 54, 14, 25, 2, "ПОРОГ: " .. L.fmt(h.lowAt or 16))
    ui:btn("addw", 2, 17, 25, 2, "+ ПРЕДМЕТ НА ОЧКИ", COL.sel)
    ui:btn("clrw", 28, 17, 25, 2, "ОЧИСТИТЬ СПИСОК", COL.bad)
    ui:bar({ { "back", "НАЗАД" } })
    local id = pick(who, 180)
    if not id or id == "back" then L.save(LC_PATH, lc); if hudSt then hudSt.force = true end return end
    if id == "on" then h.on = not h.on
    elseif id == "log" then h.log = not h.log
    elseif id == "stock" then h.stock = not h.stock
    elseif id == "faults" then h.faults = not h.faults
    elseif id == "low" then h.low = not h.low
    elseif id == "deals" then h.deals = not h.deals
    elseif id == "energy" then h.energy = not h.energy
    elseif id == "watch" then h.watch = not h.watch
    elseif id == "pos" then
      local order = { "tl", "tr", "bl", "br" }
      local nextp = "tl"
      for i, k in ipairs(order) do if k == h.pos then nextp = order[(i % 4) + 1] end end
      h.pos = nextp
    elseif id == "int" then
      local n = inputNumber(who, false, { title = "Интервал", lines = "Как часто обновлять очки, секунд (1–30)", def = h.interval or 2, min = 1, hard = 30 })
      if n then h.interval = n end
    elseif id == "lowAt" then
      local n = inputNumber(who, false, { title = "Порог", lines = "Подсвечивать товар, если в МЭ меньше стольких штук", def = h.lowAt or 16, min = 0 })
      if n then h.lowAt = n end
    elseif id == "addw" then
      local it = pickME(who, "Какой предмет показать на очках?")
      if it then h.watchList = h.watchList or {}; h.watchList[#h.watchList + 1] = { id = it.id, dmg = it.dmg, label = it.label } end
    elseif id == "clrw" then h.watchList = {} end
  end
end

function S.logMenu(who)
  if not C.isOwner(cfg, who) then say(who, "Нет доступа", "Журнал могут смотреть только владельцы магазина.", COL.bad, 8); return end
  if not slog then say(who, "Нет журнала", "Журнал не открылся. Проверьте диск.", COL.bad); return end
  local f = { q = "", typ = nil, nick = nil, skip = 0, cls = nil }
  local lang, kb = "ru", false
  while true do
    slog:tick()
    local lim = math.max(6, ui.h - 10)
    local page, total = slog:searchPage({ q = f.q, typ = f.typ, nick = f.nick, cls = f.cls, skip = f.skip, limit = lim })
    local d = slog:disk()
    ui:clear("ЖУРНАЛ МАГАЗИНА", string.format("диск %d%%  %s/%s", math.floor((d.pct or 0) * 100), L.fmt(d.used), L.fmt(d.total)))
    if d.blocked or (d.warn or 0) >= 80 then ui:text(2, 2, diskWarnLine() or "", COL.bad) end
    ui:searchBar(f.q, 3)
    ui:text(2, 4, "показано " .. #page .. " из " .. L.fmt(total) .. (f.cls == "I" and "  (только важные)" or (f.cls == "N" and "  (только шум)" or "  (все)")), COL.dim)
    for i, rec in ipairs(page) do
      local col = (rec.cls == "I" and ((rec.typ == "sporno" or rec.typ == "fraud" or rec.typ == "auth") and COL.bad or COL.text)) or COL.dim
      ui:text(2, 4 + i, ui:cut(slog:format(rec), ui.w - 2), col)
    end
    if kb then ui:keyboard(f.q, lang, 3) end
    ui:bar({ { "prev", "◄" }, { "next", "►" }, { "imp", "ВАЖНЫЕ", COL.ok }, { "arch", "АРХИВ НА ДИСКЕТУ/ДИСК", COL.warn }, { "back", "ВЫХОД", COL.bad } })
    local kind, a, b = waitEvent(who, 30, false)
    local id
    if kind == "touch" then id = ui:hit(a, b)
    elseif kind == "key" then
      local nq, act = applyChar(f.q, a, b, 40)
      if act == "esc" then if f.q ~= "" then f.q = ""; f.skip = 0 else return end
      elseif act ~= "ok" then f.q = nq; f.skip = 0 end
    elseif kind == "clip" then f.q = tostring(a or ""):sub(1, 40); f.skip = 0
    end
    if id == "back" then return
    elseif id == "kb" then kb = not kb
    elseif id == "kLANG" then lang = lang == "ru" and "en" or "ru"
    elseif id == "kHIDE" or id == "kOK" then kb = false
    elseif id and (id:sub(1, 2) == "c:" or id == "kBSP" or id == "kCLR" or id == "kSPC") then f.q = applyKbId(f.q, id, 40); f.skip = 0
    elseif id == "next" then f.skip = f.skip + lim
    elseif id == "prev" then f.skip = math.max(0, f.skip - lim)
    elseif id == "imp" then f.cls = (f.cls == "I") and nil or "I"; f.skip = 0
    elseif id == "arch" then
      ui:clear("Архив важных записей", who)
      ui:para(3, 3, ui.w - 6, "Скопирую ВАЖНЫЕ файлы журнала на дискету или другой диск. Удалю их здесь только после проверки копии. Шум не архивируется. Магазин продолжит работать.")
      local labels, y = {}, 10
      for _, v in ipairs(L.volumes()) do
        if not v.ro and not v.tmp then
          local path
          if (v.total or 0) <= 600 * 1024 then path = (v.path and v.path ~= "/" and (v.path:sub(-1) == "/" and v.path or v.path .. "/") or "/")
          else path = (v.path == "/" or not v.path) and "/home/shop/archive/" or ((v.path:sub(-1) == "/" and v.path or v.path .. "/") .. "shop-archive/") end
          labels[#labels + 1] = path
          ui:btn("v" .. #labels, 3, y, ui.w - 6, 2, (v.label ~= "" and v.label or "диск") .. "  свободно " .. L.fmt(v.free) .. "  → " .. path, COL.btn)
          y = y + 3
          if y > ui.h - 5 then break end
        end
      end
      ui:bar({ { "back", "ОТМЕНА" } })
      local ch = pick(who, 120)
      if ch and ch:sub(1, 1) == "v" then
        local dest = labels[tonumber(ch:sub(2))]
        ui:center(8, "Копирую и проверяю…", COL.yel)
        local copied, err = slog:archive(dest)
        if not copied then say(who, "Архив", "Не вышло: " .. tostring(err), COL.bad)
        else
          ui:clear("Копия проверена", who)
          ui:para(3, 4, ui.w - 6, "Скопировано файлов: " .. #copied .. " в " .. dest .. "\nУдалить оригиналы с этого ПК? Если не удалите — место не освободится.")
          ui:bar({ { "yes", "УДАЛИТЬ ОРИГИНАЛЫ", COL.bad }, { "no", "ОСТАВИТЬ", COL.ok } })
          if pick(who, 120) == "yes" then
            local ok, e2 = slog:purgeArchived(copied)
            say(who, "Архив", ok and "Оригиналы удалены, место освобождено." or ("Не удалил: " .. tostring(e2)), ok and COL.ok or COL.bad)
          else say(who, "Архив", "Копия сохранена, оригиналы на месте.", COL.ok, 6) end
        end
      end
    end
  end
end

-- «свой» владелец этого ПК: владелец по настройкам главного или тот, кто проходил мастер на этом ПК
local function isLocalOwner(who)
  if not who then return false end
  if C.isOwner(cfg, who) then return true end
  return lc and type(lc.owner) == "string" and sameNick(lc.owner, who) or false
end
-- аварийное меню (правый верхний угол экрана): выход в OpenOS или мастер заново. Только владелец.
local function emergencyMenu(who)
  ui:clear("АВАРИЙНОЕ МЕНЮ", who)
  ui:para(3, 3, ui.w - 6, "Только для владельца.\n\nВЫЙТИ В OpenOS — остановить магазин (запустить снова: shop).\nПЕРЕНАСТРОИТЬ — пройти мастер заново (товары и балансы не трогаются).", COL.yel)
  ui:bar({ { "exit", "ВЫЙТИ В OpenOS", COL.bad }, { "setup", "ПЕРЕНАСТРОИТЬ", COL.warn }, { "back", "ОТМЕНА", COL.btn } })
  local id = pick(who, 60)
  if id ~= "exit" and id ~= "setup" then return end
  ui:clear("Точно?", who)
  ui:para(3, 4, ui.w - 6, id == "exit" and "Остановить магазин и выйти в OpenOS?" or "Остановить магазин и пройти мастер настройки заново?", COL.warn)
  ui:bar({ { "yes", "ДА", COL.bad }, { "no", "НЕТ", COL.ok } })
  if pick(who, 30) ~= "yes" then return end
  L.log("АВАРИЙНОЕ МЕНЮ:", who, id)
  if id == "exit" then error("выход", 0) else error("перенастройка", 0) end
end
-- касание не владельцем: короткая подсказка вместо тишины
local function touchHint(who)
  local lines = {}
  local noLink = lc.role ~= "main" and (S.linkOk == false or #(cfg.owners or {}) == 0)
  if trade and lc.role ~= "log" then lines[#lines + 1] = "Чтобы открыть меню магазина, встаньте на плиту PIM перед экраном." end
  lines[#lines + 1] = "Меню владельца — только для владельца" .. (who and (". Вы: " .. tostring(who)) or "") .. "."
  if noLink then lines[#lines + 1] = "Нет связи с главным ПК: список владельцев не получен. Проверьте кабель, ретранслятор и главный ПК." end
  if isLocalOwner(who) then lines[#lines + 1] = "Вы настраивали этот ПК: аварийное меню — коснитесь правого верхнего угла экрана." end
  say(nil, "Подсказка", table.concat(lines, "\n\n"), noLink and COL.warn or COL.text, 5)
end
local function mainLoop()
  local lastWho
  idle()
  while true do
    drain(); periodic()
    local nick = trade and trade:who()
    if nick then
      saverStop()
      local ok, err = pcall(session, nick)
      if not ok then
        if isQuit(err) then error(err, 0) end
        if err ~= "left" then L.log("ОШИБКА сеанса:", err) end
      end
      idle()
    else
      if lastWho then idle() end
      local kind, a, b, c = waitEvent(nil, saverOn and 0.25 or 1, false)
      if kind == "timeout" then
        saverTick()
      elseif kind == "player_on" then
        -- главный цикл сразу увидит trade:who() на следующей итерации
      elseif kind == "touch" then
        local who = c
        local busy = trade and trade:who()
        local corner = a and b and a >= ui.w - 3 and b <= 2
        if busy then
          -- на PIM кто-то стоит: главный цикл сам откроет сеанс
        elseif corner and isLocalOwner(who) then
          saverStop(); emergencyMenu(who); idle()
        elseif C.isOwner(cfg, who) then
          saverStop()
          local fn = (lc.role == "log") and S.logMenu or adminMenu
          local ok, err = pcall(fn, who)
          if not ok then if isQuit(err) then error(err, 0) end if err ~= "left" then L.log("ОШИБКА меню:", err) end end
          idle()
        else
          saverStop(); touchHint(who); idle()
        end
      end
    end
    lastWho = nick
  end
end

function S.hudTick()
  if not hudSt or not lc or not (lc.hud or {}).on then return end
  local data = { linesI = {}, stock = {}, faults = {}, deals = {}, watch = {} }
  if slog then
    for i = #slog.live, 1, -1 do
      local rec = slog.live[i]
      if rec.cls == "I" then
        local line = slog:format(rec)
        if #data.linesI < (lc.hud.logN or 5) then data.linesI[#data.linesI + 1] = line end
        if (rec.typ == "buy" or rec.typ == "dep" or rec.typ == "wd" or rec.typ == "sell" or rec.typ == "barter") and #data.deals < 3 then
          data.deals[#data.deals + 1] = line
        end
        if rec.typ == "sporno" or rec.typ == "fraud" or rec.typ == "auth" then data.faults[#data.faults + 1] = line end
      end
    end
    local dw = diskWarnLine(); if dw then data.faults[#data.faults + 1] = dw end
  end
  local lowAt = (lc.hud and lc.hud.lowAt) or 16
  if cfg.goods then
    for _, e in ipairs(cfg.goods) do
      local qty = 0
      if trade then local inf = trade:meInfo(e.fp); qty = inf and inf.qty or 0 end
      data.stock[#data.stock + 1] = { label = e.fp.label, qty = qty, low = qty <= lowAt }
    end
  end
  if lc.hud.watchList then
    for _, w in ipairs(lc.hud.watchList) do
      local qty = 0
      if trade then local inf = trade:meInfo(w); qty = inf and inf.qty or 0 end
      data.watch[#data.watch + 1] = { id = w.id, dmg = w.dmg, label = w.label, qty = qty }
    end
  end
  data.energy = Hud.readEnergy()
  Hud.update(hudSt, lc.hud, cfg.owners, data)
end

-- local.cfg полный? Касса/лог без адреса главного или без кода — «мёртвая», нужен мастер
local function lcComplete(l)
  if type(l) ~= "table" then return false end
  local sec = l.secret ~= nil and tostring(l.secret) or ""
  if l.role == "main" then return sec ~= "" end
  if l.role == "terminal" or l.role == "log" then return sec ~= "" and type(l.main) == "string" and l.main ~= "" end
  return false
end
local function start()
  attach()
  local gpu = comp("gpu")
  if not gpu then io.stderr:write("Нужна видеокарта и экран\n"); return end
  ui = U.new(gpu)
  if args[1] == "setup" or not lcComplete(lc) then
    -- ручной «shop setup» из оболочки — мастер для любого; авто-перезапуск мастера — только для известных владельцев
    local allowed = nil
    if args[1] ~= "setup" or S.restrictSetup then
      if lc and lc.role and not lcComplete(lc) then L.log("НАСТРОЙКА: local.cfg неполный (роль " .. tostring(lc.role) .. ") — запускаю мастер") end
      local ko = knownOwners()
      if #ko > 0 then allowed = ko end
    end
    while true do
      local ok, why = setup(allowed)
      if ok then break end
      -- молча не выходим никогда
      local a = askForever(nil, "Настройка не завершена", (why or "Настройка отменена.") ..
        "\n\nСтарые настройки этого ПК не изменены.\n\nПОВТОРИТЬ — пройти мастер заново.\nВЫЙТИ — выйти в OpenOS (потом можно набрать: shop setup).", COL.warn,
        { { "retry", "ПОВТОРИТЬ", COL.ok }, { "quit", "ВЫЙТИ", COL.bad } })
      if a == "quit" then
        -- если владельцы известны — выйти может только владелец (покупатель не должен попасть в оболочку)
        local ko = allowed
        local okq = not ko
        if ko then
          ui:clear("Выход", nil); ui:para(3, 4, ui.w - 6, "Выйти может только владелец: " .. table.concat(ko, ", ") .. ". Коснитесь экрана.", COL.yel)
          local _, _, who = waitTouch(nil, 30)
          for _, o in ipairs(ko) do if sameNick(o, who) then okq = true end end
        end
        if okq then ui:clear(""); return "выход" end
      end
    end
    args[1] = nil; S.restrictSetup = nil
  end
  lc = L.load(LC_PATH, nil) or lc
  if lc.role == "main" then cfg = L.load(CFG_PATH, nil) or cfg; C.migrate(cfg) end
  lc.hud = lc.hud or Hud.defaults()
  local warn = {}
  if countComp("pim") > 1 then warn[#warn + 1] = "К ПК подключено несколько PIM — используется первый." end
  if countComp("me_interface") > 1 then warn[#warn + 1] = "Несколько МЭ-интерфейсов — используется первый." end
  if pim and me and not (lc.dirME and lc.dirPIM) then warn[#warn + 1] = "Стороны PIM/МЭ не проверены — запустите shop setup." end
  if pim and me and lc.dirME and lc.dirPIM then
    trade = T.new({ pim = pim, me = me, dirME = lc.dirME, dirPIM = lc.dirPIM, bank = bankCall, jpath = DIR .. "journal.db", cap = cfg.cap, strictME = cfg.strictME ~= false })
  end
  if lc.role == "main" then bank = B.new(DIR .. "bank.db") end
  slog = Log.new({ dir = lc.logDir, role = lc.role, name = lc.role })
  if slog and slog.dir and slog.dir ~= lc.logDir then lc.logDir = slog.dir; L.save(LC_PATH, lc) end
  L.emit = function(typ, fields)
    fields = fields or {}
    if not fields.till then fields.till = (lc.role == "main" and "главный") or (lc.role == "log" and "лог") or "касса" end
    if fields.cur and not fields.curName and cfg and cfg.currencies then fields.curName = C.curShort(cfg, fields.cur) end
    if not slog then return end
    local ok, err, rec = slog:emit(typ, fields)
    if rec and rec.seq and net and lc.role == "main" then pcall(net.broadcast, net, "logev", rec) end
    return ok, err, rec
  end
  if modem and lc.secret then
    local peers
    if lc.role == "main" then peers = function(from, t) return t == "hello" or cfg.nodes[from] ~= nil end
    else peers = function(from) return from == lc.main end end
    net = N.new({ modem = modem, port = lc.port or 4711, secret = tostring(lc.secret), peers = peers, pull = rawPull, statePath = DIR .. "net.db",
      onDrop = function(from, why) if slog then slog:authFail(from, why) end end, onEvent = stampEv })
  elseif lc.role ~= "main" then warn[#warn + 1] = "Нет сетевой карты — этот ПК не может связаться с главным." end
  if lc.role ~= "main" then syncCfg() end
  if trade then
    local ok = trade:recover()
    if not ok then warn[#warn + 1] = "Есть неотправленные в банк операции — отправим, когда будет связь." end
  end
  hudSt = Hud.new()
  if lc.hud.on then pcall(Hud.connect, hudSt); pcall(S.hudTick) end
  local dw = diskWarnLine(); if dw then warn[#warn + 1] = dw end
  for _, w in ipairs(warn) do L.log("ВНИМАНИЕ:", w) end
  if #warn > 0 then say(nil, "Внимание", table.concat(warn, "\n"), COL.warn, 8) end
  L.log("ЗАПУСК: роль", lc.role, "PIM", pim and "да" or "нет", "МЭ", me and "да" or "нет", "сеть", net and "да" or "нет")
  mainLoop()
end

local function cleanup()
  if slog then pcall(slog.close, slog) end
  if hudSt then pcall(Hud.shutdown, hudSt) end
  if net then pcall(function() net:saveState(); net:close() end) end
end

local function bootOnce()
  local ok, err = pcall(start)
  cleanup()
  return ok, err
end

if _G.SHOP_NORESTART == true then
  local ok, err = bootOnce()
  if ui then pcall(function() ui.gpu.setBackground(0x000000); ui.gpu.setForeground(0xFFFFFF); ui.gpu.fill(1, 1, ui.w, ui.h, " ") end) end
  if not ok and not isQuit(err) and err ~= "left" then
    L.log("АВАРИЯ:", err)
    io.stderr:write("Ошибка шопа: " .. tostring(err) .. "\nПодробности в " .. L.logPath .. "\n")
  end
else
  local backoff = 2
  while true do
    net, bank, trade, slog, hudSt = nil, nil, nil, nil, nil
    local ok, err = bootOnce()
    if ok or err == "выход" or err == "interrupted" then
      -- «interrupted» сюда доходит только от владельца (Ctrl+Alt+C в его меню); покупатель так выйти не может
      if err == "interrupted" then pcall(L.log, "ВЫХОД: Ctrl+Alt+C владельца") end
      if ui then pcall(function() ui.gpu.setBackground(0x000000); ui.gpu.setForeground(0xFFFFFF); ui.gpu.fill(1, 1, ui.w, ui.h, " ") end) end
      pcall(print, "ПК-шоп остановлен. Запуск: shop    Настройка: shop setup")
      break
    end
    if err == "перенастройка" then
      args[1] = "setup"; S.restrictSetup = true; backoff = 2
    else
      pcall(L.log, "АВАРИЯ:", err, "перезапуск через", backoff, "с")
      -- пауза перед перезапуском — тоже под защитой (ошибка здесь не должна убить цикл)
      pcall(function()
        if ui then
          ui:clear("Ошибка — перезапуск")
          ui:para(3, 4, ui.w - 6, "Программа магазина упала и сейчас перезапустится сама (через " .. backoff .. " с).\n\nОшибка: " .. tostring(err) .. "\n\nПодробности: " .. tostring(L.logPath), COL.warn)
        end
        local t0 = computer.uptime()
        while computer.uptime() - t0 < backoff do rawPull(0.5) end
      end)
      backoff = math.min(30, backoff * 2)
    end
  end
end
