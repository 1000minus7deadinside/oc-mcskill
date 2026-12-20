-- ae.lua : МОНИТОР МЭ-СЕТИ v2 (Applied Energistics 2) для OpenComputers, McSkill HiTech 1.7.10.
-- Запуск:  ae            — экран с меню
--          ae <команда>  — одна команда без экрана
-- Выход: кнопка выхода нет — команда quit или Ctrl+C / Ctrl+Alt+C.
local DIR = "/home/ae/"
if not package.path:find(DIR, 1, true) then package.path = DIR .. "?.lua;" .. package.path end
package.loaded.ae_lib = nil; package.loaded.ae_ui = nil; package.loaded.ae_hud = nil
package.loaded.ae_books = nil; package.loaded.ae_net = nil

local component = require("component")
local computer = require("computer")
local event = require("event")
local unicode = require("unicode")
local L = require("ae_lib")
local U = require("ae_ui")
local H = require("ae_hud")
local Books = require("ae_books")
local NetLib = require("ae_net")
local num = L.num

local args = { ... }
local ONESHOT = #args > 0

---------------------------------------------------------------- состояние
local cfg, cfgErr = L.loadConf()
local confUser = L.loadTable(L.CONF)
local function ensureHud()
  local hd = H.defaults()
  if type(cfg.hud) == "table" then for k, v in pairs(cfg.hud) do hd[k] = v end end
  if type(hd.allow) ~= "table" then hd.allow = {} end
  if type(hd.widgets) ~= "table" then hd.widgets = H.defaults().widgets end
  if type(hd.pins) ~= "table" then hd.pins = {} end
  local hasPins = false
  for _, w in ipairs(hd.widgets) do if w.type == "pins" then hasPins = true end end
  if not hasPins then
    local nid = hd.next_id or 10
    hd.widgets[#hd.widgets + 1] = { id = nid, type = "pins", x = 0, y = 0, scale = 1, cols = 32, lines = 12, anchor = "right" }
    hd.next_id = nid + 1
  end
  cfg.hud = hd
end
ensureHud()
if type(cfg.books) ~= "table" then cfg.books = { enabled = true, interval = 15, filter = "any", selected = {}, custom = {}, beep = true } end
if type(cfg.books.selected) ~= "table" then cfg.books.selected = {} end
if type(cfg.books.custom) ~= "table" then cfg.books.custom = {} end
if type(cfg.robots) ~= "table" then cfg.robots = { enabled = true, port = 4720, strength = 400, timeout = 20 } end
if type(cfg.items) ~= "table" then cfg.items = {} end
if cfg.fmt == nil or ((cfg.version or 1) < 2 and cfg.fmt == "space") then cfg.fmt = "dot" end
cfg.version = 2
if (tonumber(cfg.themeVersion) or 0) < 2 then L.migrateTheme(cfg) end
if confUser and (tonumber(confUser.themeVersion) or 0) < 2 then
  pcall(L.saveConf, cfg)
end
if cfg.alarm.power_enabled == nil then cfg.alarm.power_enabled = true end

local S = {
  cfg = cfg, data = {}, cpus = nil, cpuInfo = {}, jobs = {}, problems = {}, power = nil,
  fluids = nil, fluidList = nil, itemList = {}, craftList = {}, scan = nil,
  itemsReady = false, craftReady = false, itemsErr = nil, craftErr = nil,
  page = "home", search = "", focus = nil, input = "", hist = {}, histPos = 0,
  msg = "", t0 = computer.uptime(), layoutDirty = true, running = true, queue = {}, nextJob = 1,
  next = { poll = 0, power = 0, fluid = 0, scan = 0, hud = 0, books = 0, robots = 0, items = 0, craftables = 0 },
  alarmed = {}, lastFind = {}, rs = nil, hud = H.new(), listScroll = 0,
  books = {}, bookDiag = {}, bookPrev = {}, bookAlerts = {},
  robots = {}, robotSel = nil, meResponding = false,
}

function S.say(m, c) S.msg = tostring(m); S.msgColor = cfg.theme[c or "fg"] or cfg.theme.fg; if ONESHOT then print(m) end end
local outBuf
function S.print(s, c)
  if ONESHOT then print(s) return end
  outBuf = outBuf or {}
  outBuf[#outBuf + 1] = { tostring(s), cfg.theme[c or "fg"] or cfg.theme.fg }
end
function S.save()
  local ok, err = L.saveConf(cfg)
  if not ok then S.say("Не сохранилось: " .. tostring(err), "bad") end
  return ok
end

---------------------------------------------------------------- модули
local function loadMods()
  local mods, errs = L.loadModules()
  S.modules, S.modErrs, S.modById = mods, errs, {}
  for _, m in ipairs(mods) do S.modById[m.id] = m end
  if #errs > 0 and not ONESHOT then L.log(cfg, "fail", "Модули: " .. table.concat(errs, "; ")) end
end
loadMods()
S.reloadModules = loadMods

---------------------------------------------------------------- МЭ
local function connectME()
  if S.me and S.me:alive() then return true end
  local me, err = L.newME(cfg.me_address)
  S.me, S.meErr = me, err
  if me and not ONESHOT then L.log(cfg, "info", "МЭ подключена: " .. me.kind .. " " .. me.addr:sub(1, 8)) end
  return me ~= nil
end
local function connectFisher()
  if not cfg.fisher_address then S.fisher, S.fisherErr = nil, "МЭ рыболовов не назначена"; return false end
  if S.fisher and S.fisher:alive() then return true end
  local me, err = L.newME(cfg.fisher_address)
  S.fisher, S.fisherErr = me, err
  return me ~= nil
end
local function ctx() return { me = S.me, cfg = cfg, power = S.power, cpus = S.cpus, meResponding = S.meResponding } end

---------------------------------------------------------------- тревога
local function rsSet(v)
  local side = cfg.alarm.redstone_side
  if side == nil then return end
  local a = component.list("redstone", true)()
  if not a then return end
  if S.rs ~= v then
    S.rs = v
    pcall(component.invoke, a, "setOutput", side, v)
  end
end
function S.alarm(text)
  L.log(cfg, "alarm", text)
  local now = computer.uptime()
  S.lastAlarm = { text = tostring(text), t = now }
  if not cfg.alarm.enabled or (S.muteUntil and now < S.muteUntil) then return end
  if now - (S.lastBeep or -1e9) < (cfg.alarm.cooldown or 60) then return end
  S.lastBeep = now
  if cfg.alarm.beep then
    local b = component.list("beep", true)()
    if b then pcall(component.invoke, b, "beep", { [880] = 0.2, [660] = 0.2 })
    else computer.beep(880, 0.15); computer.beep(660, 0.15) end
  end
end
local alarm = S.alarm

---------------------------------------------------------------- заказы крафта
local function jobFor(key)
  for _, j in ipairs(S.jobs) do if not j.ended and j.key == key then return j end end
end
local function busySet()
  local t = {}
  for _, c in ipairs(S.cpus or {}) do if c.busy then t[c.i] = true end end
  return t
end
function S.startCraft(it, amount, src, cpuName)
  if not S.me then return nil, "МЭ не подключена" end
  amount = math.floor(tonumber(amount) or 0)
  if amount < 1 then return nil, "количество должно быть > 0" end
  if it.fluid then return nil, "жидкости заказывать нельзя" end
  local cr = S.me:craftable(it)
  if not cr then return nil, "нет шаблона для " .. L.idStr(it) end
  local req = rawget(cr, "request") or cr.request
  if not req then return nil, "у рецепта нет метода request" end
  local ok, st, err = pcall(req, amount, true, cpuName)
  cr = nil
  if not ok then return nil, tostring(st) end
  if not st then return nil, tostring(err or "AE не принял заказ") end
  local n0, _, lb = S.me:count(it)
  local label = it.label or lb or (S.data[L.key(it.name, it.damage)] or {}).label or it.name
  n0 = n0 or 0
  local now = computer.uptime()
  local j = { id = S.nextJob, key = L.key(it.name, it.damage), item = { name = it.name, damage = it.damage, label = label },
              label = label, amount = amount, status = st, t0 = now, lastChange = now, n0 = n0, made = 0,
              state = "calc", src = src or "user", before = busySet() }
  S.nextJob = S.nextJob + 1
  S.jobs[#S.jobs + 1] = j
  L.log(cfg, "craft", "Заказ #" .. j.id .. ": " .. label .. " ×" .. num(amount, cfg.fmt) .. (src == "auto" and " (авто)" or ""))
  return j
end
local function endJob(j, state, why)
  j.state = state; j.ended = computer.uptime(); j.status = nil; j.reason = why
  if j.cpu and S.cpuInfo[j.cpu] then S.cpuInfo[j.cpu].job = nil end
  if state == "done" then L.log(cfg, "craft", "Готово #" .. j.id .. ": " .. j.label .. " ×" .. num(j.amount, cfg.fmt) .. " за " .. L.dur(j.ended - j.t0))
  else
    j.reasons = L.diagnose(ctx(), { item = j.item, amount = j.amount, remaining = j.amount - (j.made or 0), failed = true, reason = why })
    L.log(cfg, "fail", "Заказ #" .. j.id .. " " .. j.label .. ": " .. (U.STATE[j.state] or state) .. " — " .. tostring(why))
    alarm("Заказ #" .. j.id .. " " .. j.label .. ": " .. tostring(why))
  end
end
local function pollJobs(now)
  for _, j in ipairs(S.jobs) do
    if not j.ended then
      local st = j.status
      local okC, canc, whyC = pcall(st.isCanceled)
      local okD, done, whyD = pcall(st.isDone)
      if not okC and not okD then endJob(j, "lost", "статус заказа недоступен (перезагрузка?)")
      elseif okC and canc then endJob(j, tostring(whyC or ""):find("failed") and "fail" or "cancel", whyC or "отменён")
      elseif okD and done then
        local n = S.me:count(j.item); if n then j.made = math.min(j.amount, math.max(0, n - j.n0)) end
        endJob(j, "done")
      else
        local calc = (whyC == "computing" or whyD == "computing")
        j.state = calc and "calc" or "run"
        if not calc and not j.cpu then
          for _, c in ipairs(S.cpus or {}) do
            local ci = S.cpuInfo[c.i]
            if c.busy and not j.before[c.i] and ci and not ci.job then j.cpu = c.i; ci.job = j.id; break end
          end
        end
        if calc then
          if now - j.t0 > cfg.calc_sec and not j.stuck then
            j.stuck = true; j.reasons = L.diagnose(ctx(), { calc = true, item = j.item })
            L.log(cfg, "stuck", "Заказ #" .. j.id .. " долго считается")
          end
        else
          if j.stuck and j.reasons and j.reasons.calc then j.stuck = false end
          local n = S.me:count(j.item)
          if n then
            local made = math.min(j.amount, math.max(0, n - j.n0))
            if made > (j.made or 0) then j.made = made; j.lastChange = now; if j.stuck then j.stuck = false; L.log(cfg, "info", "Заказ #" .. j.id .. " снова идёт") end end
          end
          local ci = j.cpu and S.cpuInfo[j.cpu]
          if ci and ci.lastChange and ci.lastChange > j.lastChange then j.lastChange = ci.lastChange end
          if now - j.lastChange > cfg.stuck_sec and not j.stuck then
            j.stuck = true
            local d = ci and ci.detail or {}
            j.reasons = L.diagnose(ctx(), { item = j.item, amount = j.amount, remaining = j.amount - (j.made or 0),
                                            pending = d.pending, active = d.active })
            L.log(cfg, "stuck", "ЗАВИС заказ #" .. j.id .. " " .. j.label .. ": " .. (j.reasons[1] or ""))
          end
        end
      end
    end
  end
  local ended = 0
  for i = #S.jobs, 1, -1 do
    if S.jobs[i].ended then ended = ended + 1; if ended > 30 then table.remove(S.jobs, i) end end
  end
end
local function pollCpus(now)
  local cpus, err = S.me:cpus()
  S.cpus, S.cpuErr = cpus, err
  if not cpus then return end
  local live = {}
  for _, c in ipairs(cpus) do
    live[c.i] = true
    local ci = S.cpuInfo[c.i] or {}; S.cpuInfo[c.i] = ci
    if c.obj then S.cpuDetailApi = true end
    if c.busy then
      if not ci.since then
        ci.since, ci.lastChange, ci.sig, ci.first, ci.stuck, ci.reasons, ci.what, ci.pct = now, now, nil, nil, false, nil, nil, nil
      end
      local d = L.cpuDetail(c)
      ci.detail = d
      if d then
        if d.final then ci.what = (d.final.label or d.final.name or "?") .. " ×" .. num(d.final.size or 0, cfg.fmt) end
        if d.sig ~= ci.sig then
          ci.sig = d.sig; ci.lastChange = now
          if ci.stuck then ci.stuck = false; L.log(cfg, "info", c.name .. ": крафт снова идёт") end
        end
        if not ci.first or d.remaining > ci.first then ci.first = d.remaining end
        ci.pct = (ci.first and ci.first > 0) and math.floor((1 - d.remaining / ci.first) * 100) or nil
        if now - ci.lastChange > cfg.stuck_sec then
          if not ci.stuck or now - (ci.diagAt or 0) > 60 then
            local fi = d.final and { name = d.final.name, damage = d.final.damage }
            ci.reasons = L.diagnose(ctx(), { pending = d.pending, active = d.active, item = fi, remaining = d.remaining })
            ci.diagAt = now
            if not ci.stuck then
              ci.stuck = true
              L.log(cfg, "stuck", "ЗАВИС " .. c.name .. " (" .. tostring(ci.what) .. "): " .. (ci.reasons[1] or ""))
            end
          end
        end
      else
        local j
        for _, x in ipairs(S.jobs) do if x.cpu == c.i and not x.ended then j = x end end
        ci.what = j and (j.label .. " ×" .. num(j.amount, cfg.fmt)) or "чужой заказ"
        ci.stuck = j and j.stuck or false
        ci.reasons = j and j.reasons
        ci.long = (now - ci.since) > cfg.cpu_long_min * 60
      end
    elseif ci.since then
      L.log(cfg, "info", c.name .. " освободился" .. (ci.what and (" (" .. ci.what .. ")") or "") .. " через " .. L.dur(now - ci.since))
      S.cpuInfo[c.i] = {}
    end
  end
  for i in pairs(S.cpuInfo) do if not live[i] then S.cpuInfo[i] = nil end end
end

---------------------------------------------------------------- списки, закрепления, автокрафт
local function pollItem(it, now)
  local k = L.key(it.name, it.damage)
  local d = S.data[k] or { tr = {} }; S.data[k] = d
  local n, craft, label = S.me:count(it, S.fluids)
  if n then
    d.n, d.craft, d.err, d.t = n, craft, nil, now
    if label then d.label = label end
    L.trendPush(d.tr, now, n, cfg.trend_window)
  else d.err = craft end
end
local function refreshPins(now)
  if not S.me then return end
  S.pinCounts = S.pinCounts or {}
  for _, p in ipairs(cfg.hud.pins or {}) do
    local k = L.pinKey(p)
    if p.fluid then
      local f = S.fluids and S.fluids[p.name]
      S.pinCounts[k] = f and f.amount or 0
    else
      local n = S.me:count(p)
      if n then S.pinCounts[k] = n end
    end
  end
end
local function pageNeedsItems(page)
  return page == "items" or page == "keep" or page == "craft"
end
local function pageNeedsCraftables(page)
  return page == "craft"
end
function S.needListsForPage(page)
  page = page or S.page
  if pageNeedsItems(page) then S.next.items = 0 end
  if pageNeedsCraftables(page) then S.next.craftables = 0 end
end
function S.refreshLists(now)
  if not S.me then return end
  local page = S.page or "home"
  if pageNeedsItems(page) and now >= (S.next.items or 0) then
    local list, ntypes = S.me:listItems(cfg.scan_max_types)
    if list then
      S.itemList, S.itemTypes = list, ntypes
      S.itemSizes = L.sizeIndex(list)
      S.itemsReady, S.itemsErr = true, nil
      S.meResponding = true
    else
      S.itemsErr = ntypes
      S.meResponding = S.me:responding()
      if ntypes and tostring(ntypes):find("ОЗУ", 1, true) then
        S.say(tostring(ntypes), "warn")
        L.log(cfg, "fail", tostring(ntypes))
      end
    end
    S.next.items = now + math.max(8, cfg.scan_interval or 20)
  end
  if pageNeedsCraftables(page) and now >= (S.next.craftables or 0) then
    local list, err = S.me:listCraftables(2000)
    if list then
      S.craftList, S.craftReady, S.craftErr = list, true, nil
    else
      S.craftErr = err
      if err and tostring(err):find("ОЗУ", 1, true) then
        S.say(tostring(err), "warn")
        L.log(cfg, "fail", tostring(err))
      end
    end
    S.next.craftables = now + math.max(15, (cfg.scan_interval or 20) + 5)
  end
end
local function autoCraft(now)
  if not cfg.auto.enabled or not S.cpus then return end
  local active, free = 0, 0
  for _, j in ipairs(S.jobs) do if not j.ended then active = active + 1 end end
  for _, c in ipairs(S.cpus) do if not c.busy then free = free + 1 end end
  for _, it in ipairs(cfg.items) do
    if active >= cfg.auto.max_jobs or free <= cfg.auto.reserve_cpu then break end
    if (it.keep or 0) > 0 and not it.fluid then
      local k = L.key(it.name, it.damage)
      local d = S.data[k]
      if d and d.n and d.n < it.keep and not jobFor(k) and now >= (d.acNext or 0) then
        local amt = it.keep - d.n
        if (it.batch or 0) > 0 then amt = math.min(amt, it.batch) end
        d.acNext = now + cfg.auto.cooldown
        local j, err = S.startCraft(it, amt, "auto")
        if j then active = active + 1; free = free - 1; d.acErr = nil
        else d.acErr = err; L.log(cfg, "fail", "Автокрафт " .. (it.label or it.name) .. ": " .. tostring(err)) end
      end
    end
  end
end
local function buildProblems(now)
  local P = {}
  local function add(sev, key, title, reasons) P[#P + 1] = { sev = sev, key = key, title = title, reasons = reasons } end
  if not S.me then add("bad", "me", "МЭ-сеть не найдена", { tostring(S.meErr), "Адаптер должен касаться МЭ-контроллера (или блока МЭ-интерфейса)" }) end
  local ev = L.powerEval(S.power, { responding = S.meResponding, alarm = cfg.alarm })
  S.powerInfo = ev
  if ev.alarm then
    add("bad", "power", ev.alarm, L.powerLines(S.power, cfg.fmt))
  end
  for _, c in ipairs(S.cpus or {}) do
    local ci = S.cpuInfo[c.i]
    if ci and ci.stuck and not ci.job then add("bad", "cpu" .. c.i, "ЗАВИС " .. c.name .. ": " .. tostring(ci.what) .. " (нет прогресса " .. L.dur(now - (ci.lastChange or now)) .. ")", ci.reasons)
    elseif ci and ci.long then add("warn", "long" .. c.i, c.name .. " занят уже " .. L.dur(now - ci.since), { "Подробностей нет в этой версии OC. Открой терминал крафта AE и посмотри" }) end
  end
  for _, j in ipairs(S.jobs) do
    if not j.ended and j.stuck then add("bad", "job" .. j.id, "Заказ #" .. j.id .. " " .. j.label .. ": " .. (j.state == "calc" and "долго считается" or "нет прогресса"), j.reasons)
    elseif j.ended and j.state ~= "done" and now - j.ended < 600 then add("warn", "jobf" .. j.id, "Заказ #" .. j.id .. " " .. j.label .. ": " .. (U.STATE[j.state] or j.state), j.reasons) end
  end
  for _, it in ipairs(cfg.items) do
    local d = S.data[L.key(it.name, it.damage)]
    if d and d.n and (it.keep or 0) > 0 and d.n < it.keep then
      add("warn", "low" .. L.key(it.name, it.damage), "Мало: " .. (it.label or it.name) .. " " .. num(d.n, cfg.fmt) .. " < " .. num(it.keep, cfg.fmt),
          d.craft and { "Автокрафт должен дозаказать" } or { "Нет шаблона — добыть вручную" })
    end
    if d and d.acErr then add("warn", "ac" .. L.key(it.name, it.damage), "Автокрафт " .. (it.label or it.name) .. " не запускается", { d.acErr }) end
  end
  if S.bookAlerts then
    for i, a in ipairs(S.bookAlerts) do
      if now - (a.t or 0) < 120 then add("warn", "book" .. i, a.text, { "МЭ рыболовов" }) end
    end
  end
  if computer.freeMemory() < computer.totalMemory() * 0.1 then add("warn", "mem", "Мало ОЗУ в компьютере: " .. math.floor(computer.freeMemory() / 1024) .. " КБ", { "Поставь больше памяти или уменьши scan_max_types" }) end
  table.sort(P, function(a, b) if a.sev ~= b.sev then return a.sev == "bad" end return a.key < b.key end)
  local keys, anyBad = {}, false
  for _, x in ipairs(P) do
    keys[x.key] = true
    if x.sev == "bad" then anyBad = true end
    if not S.alarmed[x.key] and (x.sev == "bad" or x.key:sub(1, 3) == "low" or x.key:sub(1, 4) == "book") then alarm(x.title) end
  end
  S.alarmed = keys
  rsSet(anyBad and 15 or 0)
  S.problems = P
end

---------------------------------------------------------------- книги рыболовов
local function pollBooks(now)
  if not cfg.books.enabled then return end
  if now < (S.next.books or 0) then return end
  S.next.books = now + (cfg.books.interval or 15)
  if not connectFisher() then
    S.bookDiag = { err = S.fisherErr or "нет МЭ рыболовов" }
    return
  end
  local books, diag = {}, { hidden = 0, withNbt = 0, total = 0 }
  local ntypes, err = S.fisher:foreachItem(cfg.scan_max_types, function(s)
    Books.ingestStack(s, books, diag)
  end)
  if not ntypes then S.bookDiag = { err = tostring(err) }; return end
  S.booksAll, S.bookDiag = books, diag
  local matched = Books.filterBooks(books, cfg.books)
  S.books = matched
  local neu = Books.diffNew(S.bookPrev, matched)
  S.bookPrev = matched
  if S.booksReady then
    for _, b in ipairs(neu) do
      local text = "Новая книга: " .. Books.describe(b, cfg.books.custom) .. " ×" .. num(b.size, cfg.fmt)
      S.bookAlerts = S.bookAlerts or {}
      table.insert(S.bookAlerts, 1, { t = now, text = text, book = b })
      while #S.bookAlerts > 20 do table.remove(S.bookAlerts) end
      L.log(cfg, "alarm", text)
      S.lastAlarm = { text = text, t = now }
      if cfg.books.beep ~= false then
        computer.beep(988, 0.12); computer.beep(1318, 0.12)
      end
    end
  end
  S.booksReady = true
end

---------------------------------------------------------------- роботы
local function robotModem()
  if S.rnet then return true end
  if not cfg.robots.enabled then return false end
  local addr = component.list("modem", true)()
  if not addr then S.robotErr = "нет сетевой карты (Wireless Network Card / Linked Card)"; return false end
  local p = component.proxy(addr)
  if not p then S.robotErr = "modem proxy nil"; return false end
  S.rnet = NetLib.new(p, cfg.robots.port or NetLib.PORT, cfg.robots.strength)
  S.robotErr = nil
  return true
end
function S.robotSend(to, typ, body)
  if not robotModem() then return false, S.robotErr end
  return S.rnet:send(to, typ, body)
end
local function onRobotMsg(from, typ, body, now)
  body = body or {}
  if typ == "hello" or typ == "stat" then
    local r = S.robots[from] or { addr = from }
    r.name = NetLib.str(body.name, 40) or r.name or from:sub(1, 8)
    r.energy = tonumber(body.energy)
    r.energyMax = tonumber(body.energyMax)
    r.slot = tonumber(body.slot)
    r.prog = NetLib.str(body.prog, 40)
    r.state = NetLib.str(body.state, 40) or "ожидание"
    r.progs = type(body.progs) == "table" and body.progs or r.progs
    r.t = now
    S.robots[from] = r
  elseif typ == "ack" or typ == "err" then
    S.say((typ == "ack" and "Робот: " or "Ошибка робота: ") .. tostring(body.msg or body.err or ""), typ == "ack" and "ok" or "bad")
    L.log(cfg, typ == "ack" and "info" or "fail", "Робот " .. from:sub(1, 8) .. ": " .. tostring(body.msg or body.err))
  elseif typ == "plist" then
    local r = S.robots[from] or { addr = from }
    r.progs = body.progs or {}
    r.t = now
    S.robots[from] = r
  end
end
function S.robotList()
  local now = computer.uptime()
  local out = {}
  for addr, r in pairs(S.robots) do
    r.online = (now - (r.t or 0)) < (cfg.robots.timeout or 20)
    out[#out + 1] = r
  end
  table.sort(out, function(a, b) return tostring(a.name) < tostring(b.name) end)
  return out
end

---------------------------------------------------------------- шаг опроса
local function step(now)
  if #S.queue == 0 then
    if now < S.next.poll then
      S.refreshLists(now)
      pollBooks(now)
      return false
    end
    if not connectME() then S.next.poll = now + 5; S.meResponding = false; buildProblems(now); pollBooks(now); return false end
    for i = 1, #cfg.items do S.queue[#S.queue + 1] = i end
    S.queue[#S.queue + 1] = "fin"
    S.next.poll = now + cfg.interval
    if now >= S.next.power then S.power = S.me:power(); S.next.power = now + cfg.power_interval end
    if now >= S.next.fluid then
      S.fluids, S.fluidList = S.me:fluids(); S.fluidErr = not S.fluids and S.fluidList or nil
      if not S.fluids then S.fluidList = nil end
      S.next.fluid = now + math.max(cfg.fluid_interval or 15, 8)
    end
    S.refreshLists(now)
    refreshPins(now)
    pollBooks(now)
    return true
  end
  if not (S.me and S.me:alive()) then S.queue = {}; S.me = nil; return false end
  for _ = 1, math.max(1, cfg.chunk) do
    local q = table.remove(S.queue, 1)
    if q == nil then break end
    if q == "fin" then
      pollCpus(now); pollJobs(now); autoCraft(now); buildProblems(now)
      break
    else
      local it = cfg.items[q]; if it then pollItem(it, now) end
    end
  end
  return true
end

---------------------------------------------------------------- команды (чат очков / oneshot)
local C = {}
local function exec(line, reply)
  local a = L.split(line)
  if #a == 0 then return end
  local name = L.lower(table.remove(a, 1))
  if name == "quit" or name == "exit" or name == "q" then S.running = false; return end
  if name == "save" then if S.save() then S.say("Сохранено", "ok") end; return end
  if name == "hud" then H.command(S, a); return end
  if name == "craft" then
    if not connectME() then S.say("МЭ не найдена", "bad"); return end
    local it = L.parseId(a[1] or "")
    if not it then
      if not S.craftList or #S.craftList == 0 then
        S.craftList = S.me:listCraftables(2000) or {}
      end
      for _, x in ipairs(S.craftList or {}) do if L.lower(x.label) == L.lower(a[1] or "") then it = x; break end end
    end
    if not it then S.say("не понял предмет", "bad"); return end
    local j, err = S.startCraft(it, tonumber(a[2]) or 1, "user")
    if not j then S.say(tostring(err), "bad") else S.say("Заказ #" .. j.id, "ok") end
    return
  end
  S.say("Команда «" .. name .. "»: пользуйся меню на экране. quit — выход.", "info")
end
S.exec = exec

local function glassesCommand(ev, now)
  local n = ev.n or #ev
  local line = tostring(ev[n] or ""):gsub("^%s*%$%$%s*", "")
  local user = tostring(ev[n - 2] or "?")
  local h = cfg.hud
  local function deny(why)
    L.log(cfg, "alarm", "Очки: отказано " .. user .. " «" .. line .. "»: " .. why)
    S.hudReply = { lines = { { why, cfg.theme.bad } }, untilT = now + 8 }; S.next.hud = 0
  end
  if not h.chat then return deny("команды из чата выключены (hud chat on)") end
  if #h.allow > 0 then
    local okU = false
    for _, x in ipairs(h.allow) do if x == L.lower(user) then okU = true end end
    if not okU then return deny("тебе нельзя") end
  end
  local first = L.split(line)[1]
  if not first then return end
  if H.BLOCKED_CHAT[L.lower(first)] then return deny("эту команду можно только с клавиатуры ПК") end
  L.log(cfg, "cmd", "Очки (" .. user .. "): " .. line)
  exec(line, true)
end

---------------------------------------------------------------- клавиатура
local K = { enter = 28, back = 14, up = 200, down = 208, tab = 15, pgup = 201, pgdn = 209, esc = 1 }
local function onKey(ch, code)
  if S.popup and code == K.esc then S.popup = nil; S.layoutDirty = true; return end
  local mod = S.modById and S.modById[S.page]
  if mod and mod.onKey then
    local handled = mod.onKey(S, ch, code)
    if handled then return end
  end
  if code == K.esc then
    if S.focus then S.focus = nil
    elseif S.page ~= "home" then S.page = "home"; S.layoutDirty = true; S.search = ""
    end
    return
  end
  if S.focus == "search" then
    if code == K.back then S.search = L.usub(S.search or "", 1, L.ulen(S.search or "") - 1); S.listScroll = 0
    elseif code == K.enter then S.focus = nil
    elseif ch and ch >= 32 then S.search = (S.search or "") .. unicode.char(ch); S.listScroll = 0 end
    return
  end
  if code == K.enter then
    local line = S.input; S.input = ""; S.focus = nil
    if line ~= "" then exec(line) end
  elseif code == K.back then S.input = L.usub(S.input, 1, L.ulen(S.input) - 1)
  elseif code == K.pgdn then S.listScroll = (S.listScroll or 0) + 8
  elseif code == K.pgup then S.listScroll = math.max(0, (S.listScroll or 0) - 8)
  elseif ch and ch >= 32 then
    if S.page == "home" then S.focus = "input" end
    S.input = S.input .. unicode.char(ch); S.focus = "input"
  end
end

---------------------------------------------------------------- запуск / остановка
local function cleanup()
  pcall(H.shutdown, S)
  if S.rnet then pcall(function() S.rnet:close() end) end
  rsSet(0)
  U.restore()
  S.jobs = {}; S.cpus = nil; S.cpuInfo = {}; S.me = nil; S.fisher = nil
end

local function mainLoop()
  local nextDraw = 0
  while S.running do
    local now = computer.uptime()
    step(now)
    for _, m in ipairs(S.modules or {}) do
      if m.tick then pcall(m.tick, S, now) end
    end
    if now >= S.next.hud then
      local okH, d = pcall(H.update, S, now)
      if not okH then S.hud.err = tostring(d); d = 30; L.log(cfg, "fail", "HUD: " .. tostring(S.hud.err)) end
      S.next.hud = now + (tonumber(d) or 1)
    end
    if S.dirty or now >= nextDraw then U.draw(S); S.dirty = false; nextDraw = now + 1 end
    local timeout = (#S.queue > 0) and 0.05 or math.max(0.05, math.min(1, S.next.poll - now))
    timeout = math.max(0.05, math.min(timeout, S.next.hud - now))
    local ev = table.pack(event.pull(timeout))
    local e = ev[1]
    if e == "interrupted" then S.running = false
    elseif e == "key_down" then onKey(ev[3], ev[4]); S.dirty = true
    elseif e == "clipboard" then
      local clip = tostring(ev[3] or ""):gsub("[\r\n].*", "")
      if S.focus == "search" then S.search = (S.search or "") .. clip else S.input = S.input .. clip end
      S.dirty = true
    elseif e == "touch" and ev[2] == U.gpu.getScreen() then U.touch(S, ev[3], ev[4]); S.dirty = true
    elseif e == "scroll" and ev[2] == U.gpu.getScreen() then U.scroll(S, ev[3], ev[4], ev[5]); S.dirty = true
    elseif e == "component_removed" and S.me and ev[2] == S.me.addr then S.me = nil; S.queue = {}; L.log(cfg, "fail", "МЭ-компонент отключён")
    elseif e == "component_removed" and S.hud.addr and ev[2] == S.hud.addr then
      S.hud.br, S.hud.surf, S.hud.objs, S.hud.retry = nil, nil, {}, 0; L.log(cfg, "fail", "Мост очков отключён")
    elseif e == "component_added" then
      if not S.me then S.next.poll = 0 end
      if not S.hud.br then S.hud.retry = 0; S.next.hud = 0 end
    elseif e == "modem_message" then
      if robotModem() then
        local from, typ, body = S.rnet:accept(ev)
        if from then onRobotMsg(from, typ, body, now); S.dirty = true end
      end
    elseif e == "glasses_chat_command" then
      if S.hud.addr and ev[2] == S.hud.addr then
        local okG, errG = pcall(glassesCommand, ev, now); if not okG then L.log(cfg, "fail", "Очки: " .. tostring(errG)) end
        S.dirty = true
      end
    elseif e and e:sub(1, 8) == "glasses_" then
      if e == "glasses_attach" or e == "glasses_detach" then H.onEvent(S, ev, now) end
    end
  end
end

if ONESHOT then
  connectME()
  exec(table.concat(args, " "))
  return
end

if cfgErr then io.stderr:write("ae_conf.lua испорчен (" .. tostring(cfgErr) .. "), взяты значения по умолчанию\n") end
local ok, err = U.init(S)
if not ok then io.stderr:write("Экран: " .. tostring(err) .. "\n"); return end
L.syncClock()
robotModem()
L.log(cfg, "info", "Монитор МЭ v" .. L.VERSION .. " запущен")
S.say("Монитор МЭ v" .. L.VERSION .. ". Меню сверху, Esc — назад, quit — выход", "info")
U.draw(S) -- сначала меню, потом любые обращения к МЭ
local okRun, runErr = xpcall(mainLoop, function(m) return tostring(m) .. (debug and debug.traceback and ("\n" .. debug.traceback()) or "") end)
cleanup()
L.log(cfg, "info", "Монитор остановлен" .. (okRun and "" or (": " .. tostring(runErr):match("^[^\n]*"))))
if not okRun and not tostring(runErr):find("interrupted") then
  io.stderr:write("Ошибка монитора: " .. tostring(runErr) .. "\n")
else
  print("Монитор МЭ остановлен.")
end
