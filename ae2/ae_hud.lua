-- ae_hud.lua : HUD монитора МЭ на очках OpenPeripheral (Terminal Glasses + Terminal Glasses Bridge).
-- Если моста нет — модуль ничего не делает. Объекты создаются один раз и потом только меняются
-- (только то, что изменилось), sync() вызывается один раз за обновление и только если что-то менялось.
local component = require("component")
local computer = require("computer")
local L = require("ae_lib")

local H = {}
local num = L.num

H.TYPE_NAMES = { "openperipheral_bridge", "glassesbridge", "glasses_bridge", "openperipheral_glassesbridge" }
H.TYPES = {
  summary = { title = "", cols = 38, lines = 1, desc = "одна строка: крафтов, зависло, энергия, время" },
  crafts = { title = "Крафты", cols = 44, lines = 7, desc = "занятые процессоры: что крафтят, %, сколько времени" },
  stuck = { title = "ЗАВИС", cols = 54, lines = 10, desc = "зависшие крафты красным с причиной (прячется, если всё хорошо)" },
  problems = { title = "Проблемы", cols = 54, lines = 10, desc = "все проблемы: красные и жёлтые" },
  counters = { title = "Ресурсы", cols = 30, lines = 10, desc = "правила поддержания и закрепления" },
  pins = { title = "Закреплено", cols = 32, lines = 12, desc = "предметы и жидкости, закреплённые на очках" },
  books = { title = "Книги", cols = 40, lines = 6, desc = "новые чародейские книги из МЭ рыболовов" },
  power = { title = "Энергия", cols = 28, lines = 4, desc = "энергия МЭ: проценты, расход, подача" },
  alarm = { title = "", cols = 34, lines = 3, desc = "мигающая красная плашка при тревоге" },
  reply = { title = "Ответ", cols = 52, lines = 12, desc = "ответ на команду из чата ($$)" },
  text = { title = "", cols = 30, lines = 4, desc = "своя заметка (строки через |)" },
}
H.TYPE_ORDER = { "summary", "crafts", "stuck", "problems", "counters", "pins", "books", "power", "alarm", "reply", "text" }
H.BLOCKED_CHAT = { quit = true, exit = true, q = true, reset = true, edit = true }

function H.defaults()
  return {
    enabled = true,
    x0 = 4, y0 = 4,              -- отступ от края экрана очков (пиксели интерфейса)
    alpha = 0.55,                -- прозрачность фона (0 — нет фона, 1 — сплошной)
    talpha = 1.0,                -- прозрачность текста
    interval = 1.0,              -- обновление HUD не чаще, чем раз в N секунд
    maxops = 40,                 -- сколько обращений к мосту за один проход (остальное — в следующий)
    flash = true,                -- мигание плашки тревоги
    alarm_sec = 20,              -- сколько секунд плашка висит после разовой тревоги
    chat = true,                 -- команды из чата с префиксом $$
    allow = {},                  -- кому можно ($$): пусто = любому, кто привязал очки к этому мосту
    reply_sec = 12, reply_lines = 12,
    user = nil,                  -- ник: показывать только этому игроку (личная поверхность); nil = всем
    exclusive = true,            -- мост только для этой программы: при старте очистить (bridge.clear)
    next_id = 10,
    pins = {},
    widgets = {
      { id = 1, type = "summary", x = 0, y = 0, scale = 1, cols = 38, lines = 1 },
      { id = 2, type = "crafts", x = 0, y = 16, scale = 1, cols = 44, lines = 6 },
      { id = 3, type = "stuck", x = 0, y = 84, scale = 1, cols = 54, lines = 10 },
      { id = 4, type = "pins", x = 0, y = 0, scale = 1, cols = 32, lines = 12, anchor = "right" },
      { id = 5, type = "power", x = 0, y = 140, scale = 1, cols = 28, lines = 4, anchor = "right" },
      { id = 6, type = "alarm", x = 0, y = 4, scale = 1.5, cols = 34, lines = 3, anchor = "middle" },
      { id = 7, type = "reply", x = 0, y = 0, scale = 1, cols = 52, lines = 12, vanchor = "bottom" },
      { id = 8, type = "books", x = 0, y = 160, scale = 1, cols = 40, lines = 6 },
      { id = 9, type = "counters", x = 0, y = 110, scale = 1, cols = 28, lines = 6, anchor = "right" },
    },
  }
end
function H.reset_widgets(cfg)
  local d = H.defaults(); cfg.hud.widgets = d.widgets; cfg.hud.next_id = d.next_id
end

---------------------------------------------------------------- поиск и подключение моста
function H.find()
  for _, t in ipairs(H.TYPE_NAMES) do
    for a in component.list(t, true) do return a, t end
  end
  for a, t in component.list() do               -- запасной путь: любой компонент с addText и sync
    local tl = tostring(t):lower()
    if tl:find("glass", 1, true) or tl:find("bridge", 1, true) then
      local ok, ms = pcall(component.methods, a)
      if ok and type(ms) == "table" and ms.addText and ms.addBox then return a, t end
    end
  end
  return nil
end

local function has(o, name) return o ~= nil and rawget(o, name) ~= nil end
local function userName(u) return type(u) == "table" and (u.name or u.uuid) or tostring(u) end

function H.users(st)
  if not st.br then return {} end
  local ok, t = pcall(st.br.getUsers)
  local out = {}
  if ok and type(t) == "table" then
    for i = 1, (t.n or #t) do local u = t[i]; if type(u) == "table" then out[#out + 1] = { name = u.name, uuid = u.uuid } end end
  end
  st.userList = out
  return out
end

-- подключиться; возвращает true / false, причина
function H.connect(S)
  local st = S.hud
  if st.br and component.type(st.addr) then return true end
  st.br, st.surf, st.addr = nil, nil, nil
  local a, t = H.find()
  if not a then st.err = "мост не найден"; return false, st.err end
  local p = component.proxy(a)
  if not p then st.err = "proxy вернул nil"; return false, st.err end
  local ok, ms = pcall(component.methods, a)
  st.m = {}
  if ok and type(ms) == "table" then for k in pairs(ms) do st.m[k] = true end end
  if not st.m.addText then st.err = "у компонента нет addText (это не мост очков)"; return false, st.err end
  st.br, st.addr, st.ctype, st.err = p, a, t, nil
  st.objs = {}
  st.surf = p
  local cfg = S.cfg.hud
  if cfg.user and st.m.getSurfaceByName then
    local ok2, sf = pcall(p.getSurfaceByName, cfg.user)
    if ok2 and sf then st.surf = sf else st.surf = nil; st.err = "игрок " .. tostring(cfg.user) .. " не в очках" end
  end
  if cfg.exclusive and st.surf then              -- мост только для нас: убрать чужие и старые объекты
    local can = (st.surf == p) and st.m.clear or has(st.surf, "clear")
    if can then pcall(st.surf.clear); if st.m.sync then pcall(p.sync) end end
  end
  H.users(st)
  st.forceUser = computer.uptime()
  return true
end

---------------------------------------------------------------- работа с объектами (только изменения)
local function setter(st, sh, name, v)
  local o = sh.obj
  local f = o and rawget(o, name)
  if not f then return false end
  local ok = pcall(f, v)
  st.ops = st.ops + 1
  return ok
end
local function alphaName(o, a, b) if has(o, a) then return a elseif has(o, b) then return b end end

local function delobj(st, sh)
  if sh and sh.obj and has(sh.obj, "delete") then pcall(sh.obj.delete); st.ops = st.ops + 1 end
end

-- d = { x, y, text, color, scale, alpha, ah, av }
local function ensureText(st, key, d)
  local sh = st.objs[key]
  if not sh then
    local ok, o = pcall(st.surf.addText, d.x, d.y, d.text, d.color)
    st.ops = st.ops + 1
    if not ok or not o then st.err = "addText: " .. tostring(o); st.createFail = true; return false end
    sh = { obj = o, kind = "text", x = d.x, y = d.y, text = d.text, color = d.color, scale = 1, alpha = 1, ah = "left", av = "top" }
    st.objs[key] = sh
    if has(o, "setZ") then setter(st, sh, "setZ", 5) end
  end
  if sh.ah ~= d.ah or sh.av ~= d.av then
    if has(sh.obj, "setScreenAnchor") then pcall(sh.obj.setScreenAnchor, d.ah, d.av); st.ops = st.ops + 1 end
    sh.ah, sh.av = d.ah, d.av
  end
  if sh.scale ~= d.scale and setter(st, sh, "setScale", d.scale) then sh.scale = d.scale end
  local an = alphaName(sh.obj, "setAlpha", "setOpacity")
  if sh.alpha ~= d.alpha and an and setter(st, sh, an, d.alpha) then sh.alpha = d.alpha end
  if sh.x ~= d.x and setter(st, sh, "setX", d.x) then sh.x = d.x end
  if sh.y ~= d.y and setter(st, sh, "setY", d.y) then sh.y = d.y end
  if sh.color ~= d.color and setter(st, sh, "setColor", d.color) then sh.color = d.color end
  if sh.text ~= d.text and setter(st, sh, "setText", d.text) then sh.text = d.text end
  return true
end

-- d = { x, y, w, h, color, alpha, ah, av }
local function ensureBox(st, key, d)
  local sh = st.objs[key]
  if not sh then
    local ok, o = pcall(st.surf.addBox, d.x, d.y, d.w, d.h, d.color, d.alpha)
    st.ops = st.ops + 1
    if not ok or not o then st.err = "addBox: " .. tostring(o); st.createFail = true; return false end
    sh = { obj = o, kind = "box", x = d.x, y = d.y, w = d.w, h = d.h, color = d.color, alpha = d.alpha, ah = "left", av = "top" }
    st.objs[key] = sh
    if has(o, "setZ") then setter(st, sh, "setZ", 0) end
  end
  if sh.ah ~= d.ah or sh.av ~= d.av then
    if has(sh.obj, "setScreenAnchor") then pcall(sh.obj.setScreenAnchor, d.ah, d.av); st.ops = st.ops + 1 end
    sh.ah, sh.av = d.ah, d.av
  end
  if sh.x ~= d.x and setter(st, sh, "setX", d.x) then sh.x = d.x end
  if sh.y ~= d.y and setter(st, sh, "setY", d.y) then sh.y = d.y end
  if sh.w ~= d.w and setter(st, sh, "setWidth", d.w) then sh.w = d.w end
  if sh.h ~= d.h and setter(st, sh, "setHeight", d.h) then sh.h = d.h end
  if sh.color ~= d.color and setter(st, sh, "setColor", d.color) then sh.color = d.color end
  local an = alphaName(sh.obj, "setOpacity", "setAlpha")
  if sh.alpha ~= d.alpha and an and setter(st, sh, an, d.alpha) then sh.alpha = d.alpha end
  return true
end

function H.wipe(S)                           -- удалить все свои объекты
  local st = S.hud
  if st.objs then
    for _, sh in pairs(st.objs) do delobj(st, sh) end
    st.objs = {}
    if st.br and st.m and st.m.sync then pcall(st.br.sync) end
  end
end

---------------------------------------------------------------- содержимое виджетов
local function wrapInto(out, text, cols, color, indent)
  for _, s in ipairs(L.wrap(text, cols, indent or "  ")) do out[#out + 1] = { s, color } end
end
local R = {}
function R.summary(S, w, st)
  local th, cfg = S.cfg.theme, S.cfg
  if not S.me then return { { "МЭ: сеть не найдена", th.bad } } end
  local busy, total, stuck = 0, 0, 0
  for _, c in ipairs(S.cpus or {}) do
    total = total + 1
    local ci = S.cpuInfo[c.i]
    if c.busy then busy = busy + 1 end
    if ci and ci.stuck then stuck = stuck + 1 end
  end
  for _, j in ipairs(S.jobs) do if not j.ended and j.stuck and not j.cpu then stuck = stuck + 1 end end
  local t = "МЭ: крафтов " .. busy .. "/" .. total
  if stuck > 0 then t = t .. "  ЗАВИС " .. stuck end
  local p = S.power
  if p and p.max and p.max > 0 and p.stored then t = t .. "  " .. math.floor(p.stored / p.max * 100) .. "%" end
  t = t .. "  " .. L.clock(cfg.tz)
  local c = th.ok
  for _, pr in ipairs(S.problems) do if pr.sev == "bad" then c = th.bad; break elseif pr.sev == "warn" then c = th.warn end end
  return { { t, c } }
end
function R.crafts(S, w, st)
  local th, cfg, out = S.cfg.theme, S.cfg, {}
  local now = computer.uptime()
  for _, c in ipairs(S.cpus or {}) do
    if c.busy then
      local ci = S.cpuInfo[c.i] or {}
      local t = c.name .. ": " .. (ci.what or "занят") .. (ci.pct and (" " .. ci.pct .. "%") or "") .. " " .. L.dur(now - (ci.since or now))
      out[#out + 1] = { t, ci.stuck and th.bad or th.warn }
    end
  end
  for _, j in ipairs(S.jobs) do
    if not j.ended and j.state == "calc" then out[#out + 1] = { "#" .. j.id .. " " .. j.label .. " x" .. num(j.amount, cfg.fmt) .. " расчёт", th.dim } end
  end
  return out
end
local function problemLines(S, w, onlyBad)
  local th, out = S.cfg.theme, {}
  for _, p in ipairs(S.problems) do
    if p.sev == "bad" or not onlyBad then
      local c = p.sev == "bad" and th.bad or th.warn
      wrapInto(out, (p.sev == "bad" and "! " or "- ") .. p.title, w.cols, c, "  ")
      for _, r in ipairs(p.reasons or {}) do wrapInto(out, "  " .. r, w.cols, p.sev == "bad" and 0xFFB0B0 or 0xFFE890, "    ") end
    end
  end
  return out
end
function R.stuck(S, w) return problemLines(S, w, true) end
function R.problems(S, w) return problemLines(S, w, false) end
function R.counters(S, w)
  local th, cfg, out = S.cfg.theme, S.cfg, {}
  for _, it in ipairs(cfg.items) do
    if (it.keep or 0) > 0 and (not w.group or w.group == (it.group or "main")) then
      local d = S.data[L.key(it.name, it.damage)] or {}
      local t, c
      if d.n then
        t = (it.label or it.name) .. ": " .. num(d.n, cfg.fmt) .. " " .. (it.fluid and "mB" or cfg.unit); c = th.fg
        if d.n < it.keep then c = th.warn end
      else t = (it.label or it.name) .. ": ?"; c = th.dim end
      out[#out + 1] = { t, c }
    end
  end
  return out
end
function R.pins(S, w)
  local th, cfg, out = S.cfg.theme, S.cfg, {}
  local pins = (cfg.hud and cfg.hud.pins) or {}
  for _, p in ipairs(pins) do
    local k = L.pinKey(p)
    local n = S.pinCounts and S.pinCounts[k]
    if n == nil and not p.fluid and S.me then n = S.me:count(p) end
    if n == nil and p.fluid and S.fluids and S.fluids[p.name] then n = S.fluids[p.name].amount end
    local unit = p.fluid and " mB" or (" " .. (cfg.unit or "шт."))
    local t = (p.label or p.name) .. ": " .. (n ~= nil and num(n, cfg.fmt) or "?") .. unit
    out[#out + 1] = { t, th.fg }
  end
  return out
end
function R.books(S, w)
  local th, out = S.cfg.theme, {}
  local now = computer.uptime()
  for _, a in ipairs(S.bookAlerts or {}) do
    if now - (a.t or 0) < 90 then out[#out + 1] = { a.text, th.warn } end
  end
  return out
end
function R.power(S, w)
  local th, p, out = S.cfg.theme, S.power, {}
  local ev = S.powerInfo or L.powerEval(p, { responding = S.meResponding, alarm = S.cfg.alarm })
  if ev.supported then
    local frac = math.max(0, math.min(1, (ev.stored or 0) / ev.max))
    local n = math.floor(frac * 10 + 0.5)
    local c = ev.alarm and th.bad or (frac < 0.25 and th.warn or th.ok)
    out[1] = { "Энергия МЭ " .. math.floor(frac * 100) .. "%  [" .. string.rep("|", n) .. string.rep(".", 10 - n) .. "]", c }
  else
    out[1] = { "Энергия: методы не поддерживаются", th.dim }
  end
  if ev.use then out[#out + 1] = { "расход " .. num(ev.use, S.cfg.fmt) .. "/т  подача " .. num(ev.inj or 0, S.cfg.fmt) .. "/т", th.dim } end
  if ev.alarm then out[#out + 1] = { ev.alarm, th.bad } end
  return out
end
function R.alarm(S, w, st, now)
  local th, cfg = S.cfg.theme, S.cfg
  local text
  for _, p in ipairs(S.problems) do if p.sev == "bad" then text = p.title; break end end
  if not text and S.lastAlarm and now - S.lastAlarm.t < cfg.hud.alarm_sec then text = S.lastAlarm.text end
  if not text then return {} end
  local on = (not cfg.hud.flash) or (math.floor(now) % 2 == 0)
  st.flashOn = on
  local out = { { "!!! ТРЕВОГА !!!", on and 0xFFFFFF or th.bad } }
  wrapInto(out, text, w.cols or 34, on and 0xFFFF55 or th.bad, " ")
  return out
end
function R.reply(S, w, st, now)
  local r = S.hudReply
  if not r or now > r.untilT then S.hudReply = nil; return {} end
  local out = {}
  for _, ln in ipairs(r.lines) do wrapInto(out, ln[1], w.cols, ln[2] or S.cfg.theme.fg, "  ") end
  return out
end
function R.text(S, w)
  local out = {}
  for s in tostring(w.text or ""):gmatch("[^|]+") do out[#out + 1] = { s, S.cfg.theme.fg } end
  return out
end

local CW, LH = 6, 9      -- ширина символа и шаг строки (пикселей при масштабе 1)

-- один проход обновления; возвращает через сколько секунд повторить
function H.update(S, now)
  local cfg = S.cfg.hud
  local st = S.hud
  if not cfg.enabled then
    if st.objs and next(st.objs) then H.wipe(S) end
    return 5
  end
  if not st.br then
    if now < (st.retry or 0) then return math.max(0.5, st.retry - now) end
    if not H.connect(S) then st.retry = now + 15; return 15 end
  end
  if cfg.user and not st.surf then st.retry = now + 5; H.connect(S); if not st.surf then return 5 end end
  if st.forceUser and now - st.forceUser > 20 then H.users(st); st.forceUser = now end
  st.ops = 0
  local budget = cfg.maxops or 40
  local th = S.cfg.theme
  local widgets = cfg.widgets
  -- удалить объекты исчезнувших виджетов и лишних строк
  local ids = {}
  for _, w in ipairs(widgets) do ids[w.id] = w end
  for key, sh in pairs(st.objs) do
    local id, ln = key:match("^w(%d+):t(%d+)$")
    if not id then id = key:match("^w(%d+):bg$") end
    local w = id and ids[tonumber(id)]
    if not w or (ln and tonumber(ln) > (w.lines or 1)) then delobj(st, sh); st.objs[key] = nil end
  end
  local pending = false
  for _, w in ipairs(widgets) do
    if st.ops >= budget then pending = true; break end
    local ty = H.TYPES[w.type]
    local fn = R[w.type]
    if ty and fn then
      local ok, lines = pcall(fn, S, w, st, now)
      if not ok then lines = { { "ошибка: " .. tostring(lines), th.bad } } end
      local maxl = math.max(1, w.lines or ty.lines)
      local cols = math.max(8, w.cols or ty.cols)
      local scale = w.scale or 1
      local shown = {}
      local title = w.title or ty.title
      if #lines > 0 and title and title ~= "" and w.type ~= "alarm" then shown[1] = { title, th.accent } end
      for _, l in ipairs(lines) do shown[#shown + 1] = l end
      local n = math.min(#shown, maxl)
      if #shown > maxl then n = maxl; shown[maxl] = { "... (ещё " .. (#shown - maxl + 1) .. ")", th.dim } end
      local lh = math.floor(LH * scale + 0.5) + 1
      local wpx = math.floor(cols * CW * scale) + 6
      local hpx = n * lh + 4
      local ah, av = w.anchor or "left", w.vanchor or "top"
      local mx, my = cfg.x0 or 0, cfg.y0 or 0
      local x, y
      if ah == "right" then x = -(wpx + mx + (w.x or 0)) elseif ah == "middle" then x = (w.x or 0) - math.floor(wpx / 2) else x = mx + (w.x or 0) end
      if av == "bottom" then y = -(hpx + my + (w.y or 0)) elseif av == "middle" then y = (w.y or 0) - math.floor(hpx / 2) else y = my + (w.y or 0) end
      local bgColor, bgAlpha = w.color or 0x000000, cfg.alpha
      if w.type == "alarm" and st.flashOn ~= nil then bgColor = st.flashOn and 0xC00000 or 0x300000 end
      if n == 0 then bgAlpha = 0 end
      if w.type == "alarm" and n > 0 then bgAlpha = math.max(bgAlpha, 0.5) end
      local okB = true
      if n > 0 or st.objs["w" .. w.id .. ":bg"] then
        okB = ensureBox(st, "w" .. w.id .. ":bg", { x = x, y = y, w = wpx, h = math.max(hpx, 1), color = bgColor, alpha = bgAlpha, ah = ah, av = av })
      end
      if okB then
        for i = 1, maxl do
          local key = "w" .. w.id .. ":t" .. i
          local ln = shown[i]
          if i <= n and ln then
            ensureText(st, key, { x = x + 3, y = y + 2 + (i - 1) * lh, text = L.usub(ln[1], 1, cols), color = ln[2] or th.fg, scale = scale, alpha = cfg.talpha, ah = ah, av = av })
          elseif st.objs[key] and st.objs[key].text ~= "" then
            ensureText(st, key, { x = st.objs[key].x, y = st.objs[key].y, text = "", color = st.objs[key].color, scale = scale, alpha = cfg.talpha, ah = ah, av = av })
          end
          if st.ops >= budget then pending = true end
        end
      end
      if not okB then break end
    end
  end
  if st.ops > 0 and st.m and st.m.sync then pcall(st.br.sync); st.syncs = (st.syncs or 0) + 1 end
  if st.createFail then                          -- мост не принимает объекты: перепроверим позже
    st.createFail = nil
    pcall(H.wipe, S); st.br = nil; st.retry = now + 15
    return 15
  end
  if pending then return 0.2 end
  return math.max(0.5, cfg.interval or 1)
end

function H.shutdown(S)
  local st = S.hud
  if not st then return end
  pcall(H.wipe, S)
  st.br, st.surf, st.objs = nil, nil, {}
end

---------------------------------------------------------------- события очков
function H.onEvent(S, ev, now)
  local e = ev[1]
  local st = S.hud
  if e == "glasses_attach" or e == "glasses_detach" then
    if st.br then
      H.users(st); st.forceUser = now
      if e == "glasses_attach" then
        if S.cfg.hud.user and not st.surf then st.retry = 0 end
        if st.m and st.m.sync then pcall(st.br.sync) end
      end
      L.log(S.cfg, "info", "Очки: " .. (e == "glasses_attach" and "надел " or "снял ") .. tostring(ev[3] or "?"))
    end
    S.next.hud = 0
  elseif e == "glasses_chat_command" then
    return true
  end
end

---------------------------------------------------------------- команда hud
local function wid(S, a)
  local id = tonumber(a)
  if not id then error("нужен id виджета (hud list)", 0) end
  for i, w in ipairs(S.cfg.hud.widgets) do if w.id == id then return w, i end end
  error("нет виджета id " .. id, 0)
end
local function nnum(v, what, lo, hi)
  local n = tonumber(v)
  if not n then error("ожидалось число: " .. what, 0) end
  if lo and n < lo then n = lo end
  if hi and n > hi then n = hi end
  return n
end

function H.command(S, a)
  local cfg = S.cfg.hud
  local st = S.hud
  local sub = a[1]
  local say, print_ = S.say, S.print
  local function changed() S.save(); S.next.hud = 0 end
  if not sub or sub == "status" then
    print_("HUD очков: " .. (cfg.enabled and "ВКЛ" or "выкл") .. ", мост: " .. (st.br and (st.ctype .. " " .. st.addr:sub(1, 8)) or ("нет (" .. tostring(st.err or "не искал") .. ")")), "info")
    if st.br then
      local us = H.users(st); local t = {}
      for _, u in ipairs(us) do t[#t + 1] = tostring(u.name) end
      print_("Игроки с очками: " .. (#t > 0 and table.concat(t, ", ") or "никого (надень очки, привязанные к мосту)"))
    end
    print_("Фон " .. cfg.alpha .. ", текст " .. cfg.talpha .. ", отступ " .. cfg.x0 .. "," .. cfg.y0 .. ", обновление " .. cfg.interval .. " с, за раз ≤" .. cfg.maxops .. " вызовов")
    print_("Чат $$: " .. (cfg.chat and "вкл" or "выкл") .. ", разрешено: " .. (#cfg.allow > 0 and table.concat(cfg.allow, ", ") or "всем") ..
           ", показ: " .. (cfg.user and ("только " .. cfg.user) or "всем"))
    print_("Объектов в мосту: " .. (function() local n = 0; for _ in pairs(st.objs or {}) do n = n + 1 end; return n end)() .. ", вызовов моста всего ≈ " .. (st.syncs or 0) .. " sync")
    print_("Команды: hud on|off, list, types, add, del, move, pos, scale, alpha, talpha, cols, lines, title, group, type, anchor, flash, chat, allow, user, interval, ops, text, reset, users, reconnect, test", "dim")
  elseif sub == "on" then cfg.enabled = true; changed(); say("HUD включён", "ok")
  elseif sub == "off" then cfg.enabled = false; changed(); H.wipe(S); say("HUD выключен", "warn")
  elseif sub == "list" then
    for _, w in ipairs(cfg.widgets) do
      print_(string.format("id %d  %-8s x=%d y=%d %s%s масштаб %s, %d симв., %d строк%s%s", w.id, w.type, w.x or 0, w.y or 0, w.anchor or "left", w.vanchor and ("/" .. w.vanchor) or "",
        tostring(w.scale or 1), w.cols or H.TYPES[w.type].cols, w.lines or H.TYPES[w.type].lines, w.group and (", группа " .. w.group) or "", w.title and (", «" .. w.title .. "»") or ""))
    end
  elseif sub == "types" then
    for _, t in ipairs(H.TYPE_ORDER) do print_(L.fit(t, 10) .. H.TYPES[t].desc) end
  elseif sub == "add" then
    local t = a[2]; if not H.TYPES[t] then error("тип: " .. table.concat(H.TYPE_ORDER, ", "), 0) end
    local nid = cfg.next_id or 1
    for _, x in ipairs(cfg.widgets) do if x.id >= nid then nid = x.id + 1 end end
    cfg.next_id = nid + 1
    local w = { id = nid, type = t, x = tonumber(a[3]) or 0, y = tonumber(a[4]) or 0, scale = 1, cols = H.TYPES[t].cols, lines = H.TYPES[t].lines }
    cfg.widgets[#cfg.widgets + 1] = w; changed(); say("Добавлен виджет HUD id " .. w.id, "ok")
  elseif sub == "del" then
    local w, i = wid(S, a[2])
    if st.objs then for k, sh in pairs(st.objs) do if k:match("^w" .. w.id .. ":") then delobj(st, sh); st.objs[k] = nil end end end
    table.remove(cfg.widgets, i); changed(); say("Удалён виджет HUD " .. w.id, "warn")
  elseif sub == "move" then
    local w = wid(S, a[2]); w.x, w.y = nnum(a[3], "x"), nnum(a[4], "y"); changed()
  elseif sub == "pos" then
    cfg.x0, cfg.y0 = nnum(a[2], "x", 0, 2000), nnum(a[3], "y", 0, 2000); changed(); say("Отступ HUD " .. cfg.x0 .. "," .. cfg.y0, "ok")
  elseif sub == "scale" then
    local s = nnum(a[3] or a[2], "масштаб", 0.5, 4)
    if a[2] == "all" or a[3] == nil then for _, w in ipairs(cfg.widgets) do w.scale = s end else wid(S, a[2]).scale = s end
    changed()
  elseif sub == "alpha" then cfg.alpha = nnum(a[2], "0..1", 0, 1); changed(); say("Прозрачность фона " .. cfg.alpha, "ok")
  elseif sub == "talpha" then cfg.talpha = nnum(a[2], "0..1", 0.1, 1); changed()
  elseif sub == "cols" then wid(S, a[2]).cols = nnum(a[3], "символов", 8, 120); changed()
  elseif sub == "lines" then wid(S, a[2]).lines = nnum(a[3], "строк", 1, 30); changed()
  elseif sub == "title" then local w = wid(S, a[2]); local t = table.concat(a, " ", 3); w.title = (t ~= "-" and t ~= "") and t or nil; changed()
  elseif sub == "group" then local w = wid(S, a[2]); w.group = (a[3] ~= "-") and a[3] or nil; changed()
  elseif sub == "text" then local w = wid(S, a[2]); w.text = table.concat(a, " ", 3); changed()
  elseif sub == "type" then local w = wid(S, a[2]); if not H.TYPES[a[3]] then error("нет типа (hud types)", 0) end w.type = a[3]; w.cols = H.TYPES[a[3]].cols; w.lines = H.TYPES[a[3]].lines; changed()
  elseif sub == "anchor" then
    local w = wid(S, a[2]); local h, v = a[3], a[4]
    if h ~= "left" and h ~= "right" and h ~= "middle" then error("якорь по горизонтали: left, right, middle; по вертикали: top, bottom, middle", 0) end
    if v and v ~= "top" and v ~= "bottom" and v ~= "middle" then error("по вертикали: top, bottom, middle", 0) end
    w.anchor = h; w.vanchor = v; changed()
  elseif sub == "flash" then cfg.flash = (a[2] ~= "off"); changed(); say("Мигание " .. (cfg.flash and "вкл" or "выкл"), "ok")
  elseif sub == "chat" then cfg.chat = (a[2] ~= "off"); changed(); say("Команды из чата ($$) " .. (cfg.chat and "вкл" or "выкл"), "ok")
  elseif sub == "allow" then
    if a[2] == "-" or a[2] == "all" then cfg.allow = {}; say("Командовать из чата может любой с привязанными очками", "warn")
    elseif a[2] then
      local n = L.lower(a[2]); for _, x in ipairs(cfg.allow) do if x == n then error("уже есть", 0) end end
      cfg.allow[#cfg.allow + 1] = n; say("Разрешено: " .. table.concat(cfg.allow, ", "), "ok")
    else say("Разрешено: " .. (#cfg.allow > 0 and table.concat(cfg.allow, ", ") or "всем"), "info"); return end
    changed()
  elseif sub == "user" then
    if not a[2] or a[2] == "all" then cfg.user = nil else cfg.user = a[2] end
    H.wipe(S); st.br = nil; changed(); say("HUD показывается: " .. (cfg.user and ("только " .. cfg.user) or "всем"), "ok")
  elseif sub == "interval" then cfg.interval = nnum(a[2], "секунд", 0.5, 60); changed()
  elseif sub == "ops" then cfg.maxops = nnum(a[2], "вызовов", 5, 400); changed()
  elseif sub == "reset" then H.wipe(S); H.reset_widgets(S.cfg); changed(); say("Раскладка HUD по умолчанию", "ok")
  elseif sub == "users" then
    if not st.br then H.connect(S) end
    if not st.br then error("мост не найден: " .. tostring(st.err), 0) end
    local us = H.users(st)
    if #us == 0 then print_("Никого. Игрок должен надеть очки, привязанные ПКМ к мосту.") end
    for _, u in ipairs(us) do print_(tostring(u.name) .. "  " .. tostring(u.uuid)) end
  elseif sub == "reconnect" then
    H.wipe(S); st.br = nil; st.retry = 0
    if H.connect(S) then say("Мост подключён: " .. st.ctype .. " " .. st.addr:sub(1, 8), "ok") else error(tostring(st.err), 0) end
  elseif sub == "test" then
    S.hudReply = { untilT = computer.uptime() + 10, lines = { { "Проверка HUD: если видишь это — всё работает", 0x55FF55 }, { "Через 10 секунд пропадёт", S.cfg.theme.dim } } }
    S.next.hud = 0; say("Тест на 10 секунд (виджет reply)", "info")
  else error("hud: неизвестная подкоманда. Список: hud status", 0) end
end

function H.new() return { objs = {}, ops = 0, syncs = 0 } end
return H
