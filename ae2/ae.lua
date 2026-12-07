-- ae.lua : МОНИТОР МЭ-СЕТИ (Applied Energistics 2) для OpenComputers, McSkill HiTech 1.7.10.
-- Запуск:  ae            — монитор на экране
--          ae <команда>  — выполнить одну команду без экрана (например: ae item add minecraft:cobblestone Булыжник)
-- Выход: команда quit или Ctrl+C.
local DIR = "/home/ae/"
if not package.path:find(DIR, 1, true) then package.path = DIR .. "?.lua;" .. package.path end
package.loaded.ae_lib = nil; package.loaded.ae_ui = nil; package.loaded.ae_hud = nil   -- всегда свежие файлы после правки

local component = require("component")
local computer = require("computer")
local event = require("event")
local unicode = require("unicode")
local L = require("ae_lib")
local U = require("ae_ui")
local H = require("ae_hud")
local num = L.num

local args = { ... }
local ONESHOT = #args > 0

---------------------------------------------------------------- состояние
local cfg, cfgErr = L.loadConf()
local function ensureHud()                  -- добавить недостающие настройки HUD очков
  local hd = H.defaults()
  if type(cfg.hud) == "table" then for k, v in pairs(cfg.hud) do hd[k] = v end end
  if type(hd.allow) ~= "table" then hd.allow = {} end
  if type(hd.widgets) ~= "table" then hd.widgets = H.defaults().widgets end
  cfg.hud = hd
end
ensureHud()
local S = {
  cfg = cfg, data = {}, cpus = nil, cpuInfo = {}, jobs = {}, problems = {}, power = nil, fluids = nil, fluidList = nil,
  scan = nil, page = 1, edit = { on = false, sel = nil, step = 1 }, input = "", hist = {}, histPos = 0,
  msg = "", t0 = computer.uptime(), layoutDirty = true, running = true, queue = {}, nextJob = 1,
  next = { poll = 0, power = 0, fluid = 0, scan = 0, hud = 0 }, alarmed = {}, lastFind = {}, rs = nil, hud = H.new(),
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

---------------------------------------------------------------- МЭ
local function connectME()
  if S.me and S.me:alive() then return true end
  local me, err = L.newME(cfg.me_address)
  S.me, S.meErr = me, err
  if me and not ONESHOT then L.log(cfg, "info", "МЭ подключена: " .. me.kind .. " " .. me.addr:sub(1, 8)) end
  return me ~= nil
end
local function ctx() return { me = S.me, cfg = cfg, power = S.power, cpus = S.cpus } end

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
local function alarm(text)
  L.log(cfg, "alarm", text)
  local now = computer.uptime()
  S.lastAlarm = { text = tostring(text), t = now }
  if not cfg.alarm.enabled or (S.muteUntil and now < S.muteUntil) then return end
  if now - (S.lastBeep or -1e9) < (cfg.alarm.cooldown or 60) then return end
  S.lastBeep = now
  if cfg.alarm.beep then
    local b = component.list("beep", true)()          -- Computronics Beep Card (необязательно)
    if b then pcall(component.invoke, b, "beep", { [880] = 0.2, [660] = 0.2 })
    else computer.beep(880, 0.15); computer.beep(660, 0.15) end
  end
end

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
    L.log(cfg, "fail", "Заказ #" .. j.id .. " " .. j.label .. ": " .. (U.STATE[state] or state) .. " — " .. tostring(why))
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
          -- привязать заказ к процессору, который занялся после заказа (на обычном OC иначе не узнать)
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
  -- держим историю короткой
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
        if d.final then ci.what = (d.final.label or d.final.name or "?") .. " ×" .. num(d.final.size or 0, "short") end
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
        ci.what = j and (j.label .. " ×" .. num(j.amount, "short")) or "чужой заказ"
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

---------------------------------------------------------------- счётчики, автокрафт, проблемы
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
  local p = S.power
  if p and p.max and p.max > 0 and p.stored and p.stored / p.max * 100 < cfg.alarm.power_pct then
    add("bad", "power", "Мало энергии в МЭ: " .. math.floor(p.stored / p.max * 100) .. "%",
        { "Подача " .. num(p.inj or 0, "short") .. ", расход " .. num(p.use or 0, "short") .. " AE/т" })
  end
  if p and p.online == false then add("bad", "offline", "МЭ-сеть без питания", {}) end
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
    if d and d.n and (it.min or 0) > 0 and d.n < it.min then
      add("warn", "low" .. L.key(it.name, it.damage), "Мало: " .. (it.label or it.name) .. " " .. num(d.n, cfg.fmt) .. " < " .. num(it.min, cfg.fmt),
          d.craft and { "Можно скрафтить (craft или item keep)" } or { "Нет шаблона — добыть вручную" })
    end
    if d and d.acErr then add("warn", "ac" .. L.key(it.name, it.damage), "Автокрафт " .. (it.label or it.name) .. " не запускается", { d.acErr }) end
  end
  if computer.freeMemory() < computer.totalMemory() * 0.1 then add("warn", "mem", "Мало ОЗУ в компьютере: " .. math.floor(computer.freeMemory() / 1024) .. " КБ", { "Поставь 2 планки Tier 3.5 или уменьши число счётчиков" }) end
  table.sort(P, function(a, b) if a.sev ~= b.sev then return a.sev == "bad" end return a.key < b.key end)
  -- тревога на новые проблемы
  local keys, anyBad = {}, false
  for _, x in ipairs(P) do
    keys[x.key] = true
    if x.sev == "bad" then anyBad = true end
    if not S.alarmed[x.key] and (x.sev == "bad" or x.key:sub(1, 3) == "low") then alarm(x.title) end
  end
  S.alarmed = keys
  rsSet(anyBad and 15 or 0)
  S.problems = P
end

-- один шаг опроса: понемногу, чтобы экран и клавиатура не «замерзали»
local function step(now)
  if #S.queue == 0 then
    if now < S.next.poll then return false end
    if not connectME() then S.next.poll = now + 5; buildProblems(now); return false end
    if cfg.count_mode == "scan" and not S.scanBroken then S.queue[1] = "scan"
      for i, it in ipairs(cfg.items) do if it.fluid then S.queue[#S.queue + 1] = i end end
    else for i = 1, #cfg.items do S.queue[#S.queue + 1] = i end end
    S.queue[#S.queue + 1] = "fin"
    S.next.poll = now + cfg.interval
    if now >= S.next.power then S.power = S.me:power(); S.next.power = now + cfg.power_interval end
    local needFl = false
    for _, it in ipairs(cfg.items) do if it.fluid then needFl = true end end
    if (cfg.fluid_interval > 0 and now >= S.next.fluid) or (needFl and not S.fluids) then
      S.fluids, S.fluidList = S.me:fluids(); S.fluidErr = not S.fluids and S.fluidList or nil
      if not S.fluids then S.fluidList = nil end
      S.next.fluid = now + math.max(cfg.fluid_interval, 10)
    end
    if cfg.scan_interval > 0 and now >= S.next.scan then
      S.next.scan = now + cfg.scan_interval
      local r, e = S.me:scan({ top = 30 }); if r then S.scan = r elseif e then L.log(cfg, "fail", "Скан: " .. tostring(e)) end
    end
    return true
  end
  if not (S.me and S.me:alive()) then S.queue = {}; S.me = nil; return false end
  for _ = 1, math.max(1, cfg.chunk) do
    local q = table.remove(S.queue, 1)
    if q == nil then break end
    if q == "fin" then
      pollCpus(now); pollJobs(now); autoCraft(now); buildProblems(now)
      break
    elseif q == "scan" then
      -- один полный проход вместо N запросов: меньше нагрузка на сервер, но больше ОЗУ
      local watch = {}
      for _, it in ipairs(cfg.items) do if not it.fluid then watch[L.key(it.name, it.damage)] = true end end
      local r, e = S.me:scan({ top = 30, watch = watch })
      if r then
        S.scan = r
        for _, it in ipairs(cfg.items) do
          if not it.fluid then
            local k = L.key(it.name, it.damage)
            local d = S.data[k] or { tr = {} }; S.data[k] = d
            local c = r.counts[k] or { n = 0, craft = false }
            d.n, d.craft, d.err, d.t = c.n, c.craft, nil, now
            if c.label then d.label = c.label end
            L.trendPush(d.tr, now, c.n, cfg.trend_window)
          end
        end
        r.counts = nil
        if r.types > cfg.scan_max_types then
          S.scanBroken = true; L.log(cfg, "fail", "Слишком много типов (" .. r.types .. ") для count_mode scan — перехожу на filter")
        end
      else
        S.scanBroken = true; L.log(cfg, "fail", "count_mode scan не удался (" .. tostring(e) .. "), перехожу на filter")
      end
      break
    else
      local it = cfg.items[q]; if it then pollItem(it, now) end
    end
  end
  return true
end

---------------------------------------------------------------- команды
local C, ORDER = {}, {}
local function cmd(name, usage, desc, fn, aliases)
  C[name] = { usage = usage, desc = desc, fn = fn }; ORDER[#ORDER + 1] = name
  for _, a in ipairs(aliases or {}) do C[a] = C[name] end
end
local function itemIndex(ref)
  local n = tonumber(ref)
  if n and cfg.items[n] then return n end
  local l = L.lower(ref or "")
  for i, it in ipairs(cfg.items) do if L.lower(it.label or "") == l then return i end end
  for i, it in ipairs(cfg.items) do if L.lower(it.label or ""):sub(1, #l) == l and #l > 0 then return i end end
end
local function resolveItem(ref)      -- -> {name, damage, label?, fluid?}
  if not ref then return nil end
  local h = ref:match("^#(%d+)$")
  if h then local e = S.lastFind[tonumber(h)]; if e then return { name = e.name, damage = e.damage, label = e.label } end return nil end
  local id = L.parseId(ref)
  if id then return id end
  local i = itemIndex(ref)
  if i then return cfg.items[i] end
end
local function needME() if not connectME() then error("МЭ не найдена: " .. tostring(S.meErr), 0) end end
local function changed() S.save(); S.layoutDirty = true end
local function nInt(v, what) local n = tonumber(v); if not n then error("ожидалось число: " .. tostring(what), 0) end return math.floor(n) end

cmd("help", "help [команда]", "список всех команд или подробно об одной", function(a)
  if a[1] and C[a[1]] then local c = C[a[1]]; S.print(c.usage, "info"); S.print("  " .. c.desc); return end
  S.print("Команды (вводи внизу, Enter — выполнить, ↑/↓ — история, Tab — следующая вкладка):", "info")
  for _, n in ipairs(ORDER) do local c = C[n]
    if L.ulen(c.usage) > 33 then S.print(c.usage, "info"); S.print(string.rep(" ", 35) .. c.desc)
    else S.print(L.fit(c.usage, 34) .. " " .. c.desc) end
  end
  S.print("Подробно: help <команда>. Касание вкладки — переход, касание строки счётчика/ЦП — подробности.", "dim")
end, { "?", "помощь" })
cmd("quit", "quit", "выйти из программы (или Ctrl+C)", function() S.running = false end, { "exit", "q" })
cmd("save", "save", "сохранить настройки в /home/ae/ae_conf.lua", function() if S.save() then S.say("Сохранено", "ok") end end)
cmd("reload", "reload", "перечитать ae_conf.lua (после ручной правки)", function()
  local c = L.loadConf(); for k in pairs(cfg) do cfg[k] = nil end; for k, v in pairs(c) do cfg[k] = v end
  ensureHud(); S.next.hud = 0
  if not ONESHOT then if not cfg.pages then U.autoLayout(cfg) end; U.clampAll(cfg) end
  S.layoutDirty = true; S.say("Настройки перечитаны", "ok")
end)
cmd("reset", "reset yes", "сбросить ВСЕ настройки к ae_cfg.lua (счётчики и раскладку тоже)", function(a)
  if a[1] ~= "yes" then S.say("Для сброса напиши: reset yes", "warn"); return end
  local fs = require("filesystem"); if fs.exists(L.CONF) then fs.remove(L.CONF) end
  C.reload.fn({}); if not ONESHOT then U.autoLayout(cfg) end; changed(); S.say("Сброшено к заводским", "warn")
end)
-- страницы
cmd("page", "page <N|имя>", "перейти на вкладку (также касание вкладки, Tab, PgUp/PgDn)", function(a)
  local n = tonumber(a[1])
  if not n then for i, p in ipairs(cfg.pages) do if L.lower(p.name) == L.lower(a[1] or "") then n = i end end end
  if not n or not cfg.pages[n] then error("нет такой вкладки", 0) end
  S.page = n; S.layoutDirty = true
end)
cmd("pages", "pages", "список вкладок и их виджетов", function()
  for i, p in ipairs(cfg.pages) do
    local t = {}; for _, w in ipairs(p.widgets) do t[#t + 1] = w.id .. ":" .. w.type end
    S.print(i .. ". " .. p.name .. "  [" .. table.concat(t, ", ") .. "]")
  end
end)
cmd("padd", "padd <имя>", "добавить пустую вкладку", function(a)
  if not a[1] then error("укажи имя", 0) end
  cfg.pages[#cfg.pages + 1] = { name = table.concat(a, " "), widgets = {} }; S.page = #cfg.pages; changed()
end)
cmd("pdel", "pdel <N>", "удалить вкладку со всеми виджетами", function(a)
  local n = nInt(a[1], "N"); if #cfg.pages <= 1 then error("последнюю вкладку удалить нельзя", 0) end
  if not cfg.pages[n] then error("нет вкладки " .. n, 0) end
  table.remove(cfg.pages, n); S.page = 1; changed()
end)
cmd("pname", "pname <N> <имя>", "переименовать вкладку", function(a)
  local n = nInt(a[1], "N"); if not cfg.pages[n] then error("нет вкладки", 0) end
  cfg.pages[n].name = table.concat(a, " ", 2); changed()
end)
cmd("pmove", "pmove <N> <куда>", "переставить вкладку", function(a)
  local n, to = nInt(a[1]), nInt(a[2]); local p = table.remove(cfg.pages, n)
  if not p then error("нет вкладки", 0) end
  table.insert(cfg.pages, math.max(1, math.min(to, #cfg.pages + 1)), p); S.page = to; changed()
end)
-- виджеты
cmd("w", "w", "виджеты текущей вкладки: id, тип, место, размер", function()
  local p = cfg.pages[S.page]
  S.print("Вкладка " .. S.page .. " «" .. p.name .. "»:", "info")
  for _, w in ipairs(p.widgets) do
    S.print(string.format("id %d  %-9s x=%d y=%d  %d×%d  %s%s", w.id, w.type, w.x, w.y, w.w, w.h, w.title and ("«" .. w.title .. "» ") or "",
      w.group and ("группа " .. w.group) or ""))
  end
end)
cmd("wtypes", "wtypes", "какие бывают виджеты", function()
  for _, t in ipairs(U.TYPE_ORDER) do S.print(L.fit(t, 10) .. U.TYPES[t].desc) end
end)
cmd("wadd", "wadd <тип> [x y ш в]", "добавить виджет на текущую вкладку", function(a)
  local t = a[1]; if not U.TYPES[t] then error("нет типа " .. tostring(t) .. " (см. wtypes)", 0) end
  local _, y0, aw, ah = U.area()
  cfg.next_id = (cfg.next_id or 0) + 1
  local function o(i, d) local v = tonumber(a[i]); return v and math.floor(v) or d end
  local w = { id = cfg.next_id, type = t, x = o(2, 1), y = o(3, y0), w = o(4, math.min(30, aw)), h = o(5, math.min(8, ah)) }
  table.insert(cfg.pages[S.page].widgets, w); U.clampAll(cfg); changed(); S.say("Добавлен виджет id " .. w.id, "ok")
end)
local function W(a) local id = nInt(a[1], "id"); local w, p, wi = U.findWidget(cfg, id); if not w then error("нет виджета id " .. id, 0) end return w, p, wi end
cmd("wdel", "wdel <id>", "удалить виджет", function(a) local _, p, wi = W(a); table.remove(p.widgets, wi); changed() end)
cmd("wmove", "wmove <id> <x> <y>", "передвинуть виджет (левый верхний угол)", function(a)
  local w = W(a); w.x, w.y = nInt(a[2], "x"), nInt(a[3], "y"); U.clampAll(cfg); changed() end)
cmd("wsize", "wsize <id> <ширина> <высота>", "размер виджета в символах", function(a)
  local w = W(a); w.w, w.h = nInt(a[2], "ширина"), nInt(a[3], "высота"); U.clampAll(cfg); changed() end)
cmd("wtitle", "wtitle <id> <заголовок|->", "свой заголовок (- = вернуть обычный)", function(a)
  local w = W(a); local t = table.concat(a, " ", 2); w.title = (t ~= "-" and t ~= "") and t or nil; changed() end)
cmd("wtype", "wtype <id> <тип>", "сменить тип виджета", function(a)
  local w = W(a); if not U.TYPES[a[2]] then error("нет типа (см. wtypes)", 0) end; w.type = a[2]; w.title = nil; changed() end)
cmd("wset", "wset <id> <group|text|color> <значение|->", "опции: group = только эта группа счётчиков; text = текст заметки (строки через |); color = 0xRRGGBB заголовка", function(a)
  local w = W(a); local k, v = a[2], table.concat(a, " ", 3)
  if k ~= "group" and k ~= "text" and k ~= "color" then error("опция: group, text или color", 0) end
  if v == "-" or v == "" then v = nil elseif k == "color" then v = tonumber(v) end
  w[k] = v; changed() end)
cmd("wto", "wto <id> <вкладка>", "перенести виджет на другую вкладку", function(a)
  local w, p, wi = W(a); local n = nInt(a[2], "вкладка"); if not cfg.pages[n] then error("нет вкладки", 0) end
  table.remove(p.widgets, wi); table.insert(cfg.pages[n].widgets, w); changed() end)
cmd("edit", "edit", "режим правки касанием: коснись виджета, двигай стрелками на панели сверху, [Готово] — сохранить", function()
  if ONESHOT then error("только на экране", 0) end
  S.edit.on = not S.edit.on; S.edit.sel = nil; S.layoutDirty = true
  if not S.edit.on then S.save() end
  S.say(S.edit.on and "Правка: коснись виджета, затем кнопки сверху" or "Правка выключена, сохранено", "info")
end)
cmd("layout", "layout auto", "собрать раскладку по умолчанию под этот экран", function(a)
  if a[1] ~= "auto" then error("напиши: layout auto", 0) end
  U.autoLayout(cfg); S.page = 1; changed() end)
-- счётчики
cmd("items", "items", "список счётчиков с номерами", function()
  for i, it in ipairs(cfg.items) do
    local d = S.data[L.key(it.name, it.damage)] or {}
    if not d.n and ONESHOT and connectME() then d = { n = S.me:count(it, S.fluids) } end
    S.print(string.format("%2d. %s = %s  [%s] min=%s keep=%s%s группа=%s", i, it.label or "?", d.n and num(d.n, cfg.fmt) or "?", L.idStr(it),
      num(it.min or 0, cfg.fmt), num(it.keep or 0, cfg.fmt), (it.batch or 0) > 0 and (" batch=" .. it.batch) or "", it.group or "main"))
  end
  if #cfg.items == 0 then S.print("Пусто. Добавь: item add minecraft:cobblestone Булыжник") end
end)
cmd("item", "item <add|del|label|min|keep|group|move> ...", "управление счётчиками (подробно: help item)", function(a)
  local sub = a[1]
  if sub == "add" then
    local it = resolveItem(a[2]); if not it or not it.name then error("не понял предмет. Пример: item add minecraft:cobblestone Булыжник, или #N после find", 0) end
    local label = table.concat(a, " ", 3); if label == "" then label = it.label or it.name end
    for _, x in ipairs(cfg.items) do if x.name == it.name and x.damage == it.damage and (x.fluid or false) == (it.fluid or false) then error("уже есть: " .. (x.label or x.name), 0) end end
    cfg.items[#cfg.items + 1] = { name = it.name, damage = it.damage, fluid = it.fluid, label = label, min = 0, keep = 0, batch = 0, group = "main" }
    changed(); S.next.poll = 0; S.say("Счётчик " .. #cfg.items .. ": " .. label, "ok")
  elseif sub == "del" then
    local i = itemIndex(a[2]); if not i then error("нет счётчика " .. tostring(a[2]), 0) end
    local it = table.remove(cfg.items, i); changed(); S.say("Удалён: " .. (it.label or it.name), "warn")
  else
    local i = itemIndex(a[2]); if not i then error("нет счётчика " .. tostring(a[2]) .. " (номер из items или подпись)", 0) end
    local it = cfg.items[i]
    if sub == "label" then it.label = table.concat(a, " ", 3)
    elseif sub == "min" then it.min = nInt(a[3], "порог")
    elseif sub == "keep" then it.keep = nInt(a[3], "сколько держать"); if a[4] then it.batch = nInt(a[4], "batch") end
      if it.keep > 0 and not cfg.auto.enabled then S.say("Запомнил. Автокрафт сейчас ВЫКЛ — включи: auto on", "warn") end
    elseif sub == "group" then it.group = a[3] or "main"
    elseif sub == "move" then local to = nInt(a[3], "куда"); table.remove(cfg.items, i); table.insert(cfg.items, math.max(1, math.min(to, #cfg.items + 1)), it)
    else error("подкоманды: add, del, label, min, keep, group, move", 0) end
    changed()
  end
end)
C.item.desc = "item add <id|#N из find> [подпись] — новый счётчик; item del <N|подпись>; item label <N> <текст>; " ..
              "item min <N> <число> — порог тревоги; item keep <N> <число> [макс.за раз] — держать в наличии (автокрафт); " ..
              "item group <N> <группа>; item move <N> <куда>. Жидкость: item add fluid:water Вода"
cmd("count", "count <id|#N|подпись>", "разово посчитать предмет в сети", function(a)
  needME(); local it = resolveItem(a[1]); if not it then error("не понял предмет", 0) end
  if it.fluid and not S.fluids then S.fluids, S.fluidList = S.me:fluids() end
  local n, craft, label = S.me:count(it, S.fluids)
  if not n then error(tostring(craft), 0) end
  S.say((it.label or label or it.name) .. ": " .. num(n, cfg.fmt) .. " " .. (it.fluid and "mB" or cfg.unit) .. (craft and " (можно скрафтить)" or ""), "ok")
end)
-- рецепты-подсказки
cmd("recipe", "recipe <show|add|out|clear> <N> ...", "состав для объяснения нехватки на обычном OC: recipe add <N> <id|#> <кол-во за 1 крафт>; recipe out <N> <выход за 1 крафт>", function(a)
  local i = itemIndex(a[2]); if not i then error("нет счётчика " .. tostring(a[2]), 0) end
  local it = cfg.items[i]; local k = L.key(it.name, it.damage)
  cfg.recipes = cfg.recipes or {}
  local r = cfg.recipes[k] or { out = 1 }
  if a[1] == "show" then
    S.print((it.label or it.name) .. " — выход за крафт: " .. (r.out or 1), "info")
    for j, ing in ipairs(r) do S.print("  " .. j .. ". " .. (ing.label or ing.name) .. " ×" .. ing.n .. "  [" .. L.idStr(ing) .. "]") end
    return
  elseif a[1] == "add" then
    local ing = resolveItem(a[3]); if not ing or ing.fluid then error("не понял ингредиент", 0) end
    local lb = ing.label
    if not lb and connectME() then local _, _, l2 = S.me:count(ing); lb = l2 end
    r[#r + 1] = { name = ing.name, damage = ing.damage, label = lb, n = nInt(a[4] or 1, "кол-во") }
  elseif a[1] == "out" then r.out = nInt(a[3], "выход")
  elseif a[1] == "clear" then r = nil
  else error("подкоманды: show, add, out, clear", 0) end
  cfg.recipes[k] = r; changed(); S.say("Состав обновлён", "ok")
end)
-- крафт
cmd("craft", "craft <предмет> <кол-во> [имя ЦП]", "заказать крафт в AE (предмет: номер счётчика, подпись, id или #N из find)", function(a)
  needME(); local it = resolveItem(a[1]); if not it then error("не понял предмет", 0) end
  local j, err = S.startCraft(it, nInt(a[2] or 1, "кол-во"), "user", a[3])
  if not j then error(err, 0) end
  S.say("Заказ #" .. j.id .. " отправлен: " .. j.label .. " ×" .. num(j.amount, cfg.fmt), "ok")
  if ONESHOT then
    for _ = 1, 20 do os.sleep(1); pollJobs(computer.uptime()); if j.state ~= "calc" then break end end
    S.say("Состояние: " .. (U.STATE[j.state] or j.state) .. (j.reason and (" — " .. j.reason) or ""), j.state == "fail" and "bad" or "ok")
  end
end)
cmd("jobs", "jobs", "мои заказы: состояние, прогресс, причины", function()
  if #S.jobs == 0 then S.print("Заказов нет") end
  for _, j in ipairs(S.jobs) do
    S.print("#" .. j.id .. " " .. j.label .. " ×" .. num(j.amount, cfg.fmt) .. "  " .. (U.STATE[j.state] or j.state) .. "  сделано " .. num(j.made or 0, cfg.fmt) ..
            (j.cpu and ("  ЦП" .. j.cpu) or "") .. (j.src == "auto" and "  (авто)" or ""), j.stuck and "bad" or "fg")
    for _, r in ipairs(j.reasons or {}) do S.print("    " .. r, "warn") end
  end
end)
cmd("forget", "forget <id>", "убрать заказ из списка (сам крафт в AE не отменяется)", function(a)
  local id = nInt(a[1], "id")
  for i, j in ipairs(S.jobs) do if j.id == id then table.remove(S.jobs, i); S.say("Убран #" .. id, "ok"); return end end
  error("нет заказа #" .. id, 0)
end)
cmd("cpus", "cpus", "процессоры крафта подробно (и причины зависаний)", function()
  needME(); if not S.cpus then pollCpus(computer.uptime()) end
  if not S.cpus then error("getCpus: " .. tostring(S.cpuErr), 0) end
  local now = computer.uptime()
  for _, c in ipairs(S.cpus) do
    local ci = S.cpuInfo[c.i] or {}
    S.print(c.i .. ". " .. c.name .. "  память " .. L.bytes(c.storage) .. ", сопроцессоров " .. c.cop .. "  " ..
            (c.busy and ("занят " .. L.dur(now - (ci.since or now))) or "свободен"), c.busy and "warn" or "ok")
    if ci.what then S.print("   крафтит: " .. ci.what .. (ci.pct and ("  " .. ci.pct .. "%") or "")) end
    local d = ci.detail
    if d then
      for _, part in ipairs({ { "pending", "ждёт" }, { "active", "в машинах" } }) do
        local list = d[part[1]]
        if type(list) == "table" then for i = 1, math.min(L.len(list), 6) do local x = list[i]
          if type(x) == "table" then S.print("   " .. part[2] .. ": " .. (x.label or x.name) .. " ×" .. num(x.size or 0, cfg.fmt), "dim") end end end
      end
    end
    for _, r in ipairs(ci.reasons or {}) do S.print("   ! " .. r, "bad") end
  end
  if not S.cpuDetailApi then S.print("Это обычный OC: что крафтит чужой процессор, не видно. Мои заказы видно всегда.", "dim") end
end)
cmd("cancel", "cancel <N ЦП>", "отменить крафт на процессоре (только OC с полем cpu, иначе — в терминале AE)", function(a)
  needME(); local n = nInt(a[1], "N"); if not S.cpus then pollCpus(computer.uptime()) end
  local c = S.cpus and S.cpus[n]
  if not c then error("нет процессора " .. n, 0) end
  local ok, r = L.cpuCall(c.obj, "cancel")
  if ok == nil then error("в этой версии OC отмены нет — отмени в терминале крафта AE", 0) end
  if not ok then error(tostring(r), 0) end
  S.say(r and "Отменено" or "Процессор не был занят", "warn"); L.log(cfg, "cmd", "Отмена крафта на " .. c.name)
end)
-- поиск и склад
cmd("find", "find <текст>", "найти предмет в сети по названию/имени (потом item add #N, craft #N ...)", function(a)
  needME(); local q = table.concat(a, " "); if q == "" then error("что искать?", 0) end
  S.say("Ищу «" .. q .. "»...", "dim")
  local r, e = S.me:scan({ find = q, top = 30 }); if not r then error("скан: " .. tostring(e), 0) end
  S.scan = r; S.lastFind = r.found
  S.print("Найдено " .. #r.found .. (#r.found >= 40 and "+ (уточни запрос)" or "") .. " — дальше: item add #N подпись / craft #N 64", "info")
  for i, e2 in ipairs(r.found) do
    S.print(string.format("#%d %s = %s  [%s:%s]%s", i, e2.label or "?", num(e2.size, cfg.fmt), e2.name, tostring(e2.damage), e2.craft and "  (крафт)" or ""))
  end
end)
cmd("scan", "scan", "полный скан сети сейчас (склад, топ). На огромных сетях медленно и ест ОЗУ", function()
  needME(); local r, e = S.me:scan({ top = 30 }); if not r then error(tostring(e), 0) end
  S.scan = r; S.say("Скан: " .. num(r.types, cfg.fmt) .. " типов, " .. num(r.total, cfg.fmt) .. " предметов", "ok")
end)
cmd("top", "top [N]", "самые многочисленные предметы (по скану)", function(a)
  if not S.scan then needME(); S.scan = S.me:scan({ top = 30 }) end
  if not S.scan then error("скан не удался", 0) end
  for i, e in ipairs(S.scan.top) do if i > (tonumber(a[1]) or 20) then break end
    S.print(string.format("%2d. %s = %s", i, e.label or e.name, num(e.size, cfg.fmt))) end
  S.lastFind = S.scan.top
end)
cmd("power", "power", "энергия МЭ-сети", function()
  needME(); local p = S.me:power(); S.power = p
  S.print("Запас " .. num(p.stored or 0, "short") .. " / " .. num(p.max or 0, "short") .. " AE; расход " .. num(p.use or 0, "short") ..
          " AE/т; подача " .. num(p.inj or 0, "short") .. " AE/т; простой " .. num(p.idle or 0, "short") .. " AE/т")
end)
-- автокрафт и тревога
cmd("auto", "auto <on|off|jobs N|reserve N|cooldown С>", "автокрафт «держать в наличии» (пороги: item keep)", function(a)
  local A = cfg.auto
  if a[1] == "on" then A.enabled = true elseif a[1] == "off" then A.enabled = false
  elseif a[1] == "jobs" then A.max_jobs = nInt(a[2]) elseif a[1] == "reserve" then A.reserve_cpu = nInt(a[2])
  elseif a[1] == "cooldown" then A.cooldown = nInt(a[2])
  else S.say("Автокрафт " .. (A.enabled and "ВКЛ" or "выкл") .. ", заказов ≤" .. A.max_jobs .. ", резерв ЦП " .. A.reserve_cpu .. ", пауза " .. A.cooldown .. "с", "info"); return end
  changed(); S.say("Автокрафт " .. (A.enabled and "ВКЛ" or "выкл") .. ", заказов ≤" .. A.max_jobs .. ", резерв ЦП " .. A.reserve_cpu .. ", пауза " .. A.cooldown .. "с", "ok")
end)
cmd("alarm", "alarm <on|off|test|beep on|off|rs <0-5|off>|power %>", "тревога: звук, редстоун-сигнал, порог энергии", function(a)
  local A = cfg.alarm
  if a[1] == "on" then A.enabled = true elseif a[1] == "off" then A.enabled = false
  elseif a[1] == "test" then S.lastBeep = nil; local m = S.muteUntil; S.muteUntil = nil; alarm("Проверка тревоги"); S.muteUntil = m
    rsSet(15); os.sleep(1); rsSet(0); S.say("Тревога проверена", "ok"); return
  elseif a[1] == "beep" then A.beep = (a[2] == "on")
  elseif a[1] == "rs" then rsSet(0); A.redstone_side = (a[2] ~= "off") and nInt(a[2], "сторона 0..5") or nil; S.rs = nil
  elseif a[1] == "power" then A.power_pct = nInt(a[2], "%")
  else error("подкоманды: on, off, test, beep on|off, rs <0-5|off>, power <%>", 0) end
  changed(); S.say("Тревога обновлена", "ok")
end)
cmd("mute", "mute [минут]", "заглушить звук тревоги (по умолчанию 30 мин)", function(a)
  S.muteUntil = computer.uptime() + (tonumber(a[1]) or 30) * 60; S.say("Тихо " .. (tonumber(a[1]) or 30) .. " мин", "info") end)
cmd("unmute", "unmute", "снова включить звук", function() S.muteUntil = nil; S.say("Звук включён", "info") end)
-- настройки
local SETS = { interval = 1, chunk = 1, power_interval = 1, fluid_interval = 0, scan_interval = 0, scan_max_types = 100, stuck_sec = 10,
               calc_sec = 5, cpu_long_min = 1, trend_window = 30, tz = -12 }
cmd("set", "set <параметр> <значение>", "interval, chunk, power_interval, fluid_interval, scan_interval, scan_max_types, stuck_sec, calc_sec, cpu_long_min, trend_window, tz, fmt (space|plain|short), unit, count_mode (filter|scan)", function(a)
  local k, v = a[1], a[2]
  if not k then local ks = {}; for kk in pairs(SETS) do ks[#ks + 1] = kk end; table.sort(ks)
    for _, kk in ipairs(ks) do S.print(kk .. " = " .. tostring(cfg[kk])) end; S.print("fmt = " .. cfg.fmt); S.print("unit = " .. cfg.unit); S.print("count_mode = " .. cfg.count_mode); return end
  if k == "count_mode" then if v ~= "filter" and v ~= "scan" then error("count_mode: filter или scan", 0) end cfg.count_mode = v; S.scanBroken = nil
  elseif k == "fmt" then if v ~= "space" and v ~= "plain" and v ~= "short" then error("fmt: space, plain или short", 0) end cfg.fmt = v
  elseif k == "unit" then cfg.unit = table.concat(a, " ", 2)
  elseif SETS[k] then local n = tonumber(v); if not n or n < SETS[k] then error(k .. " должно быть числом ≥ " .. SETS[k], 0) end cfg[k] = n
  else error("нет параметра " .. k, 0) end
  changed(); S.say(k .. " = " .. tostring(cfg[k]), "ok")
end)
cmd("color", "color <ключ> <0xRRGGBB>", "цвета: bg fg dim title_bg title_fg tab_bg tab_on_bg ok warn bad info accent input_bg sel", function(a)
  local th = cfg.theme
  if not a[1] then for k, v in pairs(th) do S.print(string.format("%-10s 0x%06X", k, v)) end return end
  local v = tonumber(a[2]); if not th[a[1]] or not v then error("пример: color ok 0x00FF00", 0) end
  th[a[1]] = v; changed()
end)
cmd("res", "res <ширина> <высота> | res max", "разрешение экрана (меньше = крупнее буквы)", function(a)
  if a[1] == "max" then cfg.res = { 0, 0 } else cfg.res = { nInt(a[1], "ширина"), nInt(a[2], "высота") } end
  changed(); S.say("Сохранено. Перезапусти программу (quit, ae); раскладку обнови: layout auto", "info")
end)
cmd("me", "me [адрес|auto|dump]", "какой МЭ-компонент используется и что умеет; dump — записать ВСЕ методы с описаниями в /home/ae/ae_methods.txt", function(a)
  if a[1] == "dump" then
    local lines = {}
    for addr, t in component.list() do
      if t:find("^me_") or t:find("appeng") or t:find("^ae") then
        lines[#lines + 1] = "=== " .. t .. " " .. addr
        for _, l in ipairs(L.dumpMethods(addr)) do lines[#lines + 1] = l end
      end
    end
    if #lines == 0 then error("МЭ-компонентов не найдено", 0) end
    local f = io.open("/home/ae/ae_methods.txt", "w")
    if not f then error("не могу записать /home/ae/ae_methods.txt", 0) end
    f:write(table.concat(lines, "\n"), "\n"); f:close()
    S.say("Записано " .. #lines .. " строк в /home/ae/ae_methods.txt (открой: edit /home/ae/ae_methods.txt)", "ok"); return
  end
  if a[1] then cfg.me_address = (a[1] ~= "auto") and component.get(a[1]) or nil; S.me = nil; S.save() end
  needME()
  S.print("МЭ: " .. S.me.kind .. " " .. S.me.addr, "info")
  local ms = {}; for k in pairs(S.me.m) do ms[#ms + 1] = k end; table.sort(ms)
  S.print("Методы: " .. table.concat(ms, ", "))
  S.print("Подробности процессоров (поле cpu): " .. (S.cpuDetailApi and "ЕСТЬ" or "нет / ещё не видно"))
end)
cmd("log", "log [N|clear]", "последние события (весь журнал: edit /home/ae/ae_log.txt)", function(a)
  if a[1] == "clear" then L.ring = {}; local fs = require("filesystem"); if fs.exists(cfg.log.file) then fs.remove(cfg.log.file) end; S.say("Журнал очищен", "ok"); return end
  local n = tonumber(a[1]) or 30
  if #L.ring == 0 then                     -- после перезапуска: читаем хвост файла
    local t = {}
    local f = io.open(cfg.log.file, "r")
    if f then for l in f:lines() do t[#t + 1] = l; if #t > n then table.remove(t, 1) end end; f:close() end
    for i = #t, 1, -1 do S.print(t[i]) end
    return
  end
  for i, e in ipairs(L.ring) do if i > n then break end; S.print(e.s) end
end)

cmd("hud", "hud <подкоманда>", "HUD на очках OpenPeripheral (hud status — всё состояние; hud on|off, add, del, move, pos, scale, alpha, ...)", function(a) H.command(S, a) end)

local function exec(line, reply)
  local a = L.split(line)
  if #a == 0 then return end
  local name = table.remove(a, 1)
  local c = C[name] or C[L.lower(name)]
  if not c then S.say("Нет команды «" .. name .. "». help — список", "bad"); return end
  outBuf = nil
  if reply then S.msg = "" else if S.out then S.out = nil; S.layoutDirty = true end end
  local ok, err = pcall(c.fn, a, line)
  if not ok then S.say("Ошибка: " .. tostring(err), "bad") end
  if reply then                           -- команда из чата очков: ответ показываем в HUD, а не на экране ПК
    local lines = {}
    if S.msg ~= "" then lines[1] = { S.msg, S.msgColor } end
    for _, l in ipairs(outBuf or {}) do lines[#lines + 1] = l end
    local lim = cfg.hud.reply_lines or 12
    if #lines > lim then lines[lim] = { "... (всего " .. #lines .. " строк, полностью — на экране ПК)", cfg.theme.dim }; for i = #lines, lim + 1, -1 do lines[i] = nil end end
    S.hudReply = { lines = lines, untilT = computer.uptime() + (cfg.hud.reply_sec or 12) }
    S.next.hud = 0
  elseif outBuf and not ONESHOT then outBuf.title = line; S.out = outBuf; S.layoutDirty = true end
  outBuf = nil
end
-- команда из чата очков: $$ команда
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
    if not okU then return deny("тебе нельзя (hud allow " .. user .. ")") end
  end
  local first = L.split(line)[1]
  if not first then return end
  if H.BLOCKED_CHAT[L.lower(first)] then return deny("эту команду можно только с клавиатуры ПК") end
  L.log(cfg, "cmd", "Очки (" .. user .. "): " .. line)
  exec(line, true)
end
S.exec = exec

function S.rowInfo(w, row)
  if type(row) == "number" then
    local it = cfg.items[row]; if not it then return end
    local d = S.data[L.key(it.name, it.damage)] or {}
    local tr = L.trend(d.tr or {})
    S.say(row .. ". " .. (it.label or it.name) .. " = " .. (d.n and num(d.n, cfg.fmt) or "?") .. (tr and (", " .. num(tr, "short") .. "/мин") or "") ..
          ", min " .. num(it.min or 0, cfg.fmt) .. ", keep " .. num(it.keep or 0, cfg.fmt) .. (d.craft and ", есть шаблон" or "") .. "  [" .. L.idStr(it) .. "]", "info")
  elseif tostring(row):sub(1, 3) == "cpu" then exec("cpus")
  elseif tostring(row):sub(1, 3) == "job" then exec("jobs") end
end

---------------------------------------------------------------- клавиатура
local K = { enter = 28, back = 14, up = 200, down = 208, tab = 15, pgup = 201, pgdn = 209, esc = 1, f1 = 59 }
local function onKey(ch, code)
  if code == K.enter then
    local line = S.input; S.input = ""
    if line == "" then if S.out then S.out = nil; S.layoutDirty = true end return end
    table.insert(S.hist, 1, line); while #S.hist > 30 do table.remove(S.hist) end; S.histPos = 0
    exec(line)
  elseif code == K.back then S.input = L.usub(S.input, 1, L.ulen(S.input) - 1)
  elseif code == K.up then S.histPos = math.min(#S.hist, S.histPos + 1); S.input = S.hist[S.histPos] or S.input
  elseif code == K.down then S.histPos = math.max(0, S.histPos - 1); S.input = S.hist[S.histPos] or ""
  elseif code == K.esc then if S.out then S.out = nil elseif S.edit.on then exec("edit") end; S.layoutDirty = true
  elseif code == K.f1 then exec("help")
  elseif code == K.pgup or code == K.pgdn then
    if S.out then S.out.scroll = (S.out.scroll or 0) + (code == K.pgdn and 10 or -10)
    else S.page = (S.page - 2 + (code == K.pgdn and 2 or 0)) % #cfg.pages + 1; S.layoutDirty = true end
  elseif code == K.tab then S.page = S.page % #cfg.pages + 1; S.out = nil; S.layoutDirty = true
  elseif ch and ch >= 32 then S.input = S.input .. unicode.char(ch) end
end

---------------------------------------------------------------- запуск / остановка
local function cleanup()
  pcall(H.shutdown, S)                    -- убрать свои объекты с очков
  rsSet(0)
  U.restore()
  if S.cfgDirty then S.save() end
  S.jobs = {}; S.cpus = nil; S.cpuInfo = {}; S.me = nil
end

local function mainLoop()
  local nextDraw = 0
  while S.running do
    local now = computer.uptime()
    local worked = step(now)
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
    elseif e == "clipboard" then S.input = S.input .. tostring(ev[3] or ""):gsub("[\r\n].*", ""); S.dirty = true
    elseif e == "touch" and ev[2] == U.gpu.getScreen() then U.touch(S, ev[3], ev[4]); S.dirty = true
    elseif e == "scroll" and ev[2] == U.gpu.getScreen() then U.scroll(S, ev[3], ev[4], ev[5]); S.dirty = true
    elseif e == "component_removed" and S.me and ev[2] == S.me.addr then S.me = nil; S.queue = {}; L.log(cfg, "fail", "МЭ-компонент отключён")
    elseif e == "component_removed" and S.hud.addr and ev[2] == S.hud.addr then
      S.hud.br, S.hud.surf, S.hud.objs, S.hud.retry = nil, nil, {}, 0; L.log(cfg, "fail", "Мост очков отключён")
    elseif e == "component_added" then
      if not S.me then S.next.poll = 0 end
      if not S.hud.br then S.hud.retry = 0; S.next.hud = 0 end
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
  local gpu = component.list("gpu", true)()
  if gpu then U.W, U.H = component.invoke(gpu, "maxResolution") else U.W, U.H = 80, 25 end
  if cfg.res[1] and cfg.res[1] > 0 then U.W, U.H = cfg.res[1], cfg.res[2] end
  if not cfg.pages then U.autoLayout(cfg) end
  exec(table.concat(args, " "))
  return
end

if cfgErr then io.stderr:write("ae_conf.lua испорчен (" .. tostring(cfgErr) .. "), взяты значения по умолчанию\n") end
local ok, err = U.init(S)
if not ok then io.stderr:write("Экран: " .. tostring(err) .. "\n"); return end
if not cfg.pages then U.autoLayout(cfg); S.save() end
U.clampAll(cfg)
L.syncClock()
L.log(cfg, "info", "Монитор МЭ v" .. L.VERSION .. " запущен")
S.say("Монитор МЭ v" .. L.VERSION .. ". help — команды, edit — правка экрана касанием, quit — выход", "info")
local okRun, runErr = xpcall(mainLoop, function(m) return tostring(m) .. (debug and debug.traceback and ("\n" .. debug.traceback()) or "") end)
cleanup()
L.log(cfg, "info", "Монитор остановлен" .. (okRun and "" or (": " .. tostring(runErr):match("^[^\n]*"))))
if not okRun and not tostring(runErr):find("interrupted") then
  io.stderr:write("Ошибка монитора: " .. tostring(runErr) .. "\n")
else
  print("Монитор МЭ остановлен.")
end
