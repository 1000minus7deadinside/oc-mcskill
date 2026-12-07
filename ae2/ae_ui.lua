-- ae_ui.lua : экран монитора МЭ: вкладки, виджеты, касания, режим редактирования.
local component = require("component")
local computer = require("computer")
local L = require("ae_lib")

local U = {}
local fit, rfit, num = L.fit, L.rfit, L.num

---------------------------------------------------------------- вывод с кэшем (меньше вызовов видеокарты)
local gpu, cache, curFg, curBg = nil, {}, nil, nil
local depth = 8
local function col(c, fallbackWhite)
  if depth == 1 then return fallbackWhite and 0xFFFFFF or 0x000000 end
  return c
end
local function put(x, y, s, fg, bg)
  if y < 1 or y > U.H or x > U.W or s == "" then return end
  local k = y * 512 + x
  local sig = s .. "\0" .. fg .. "\0" .. bg
  if cache[k] == sig then return end
  cache[k] = sig
  if fg ~= curFg then gpu.setForeground(col(fg, true)); curFg = fg end
  if bg ~= curBg then gpu.setBackground(col(bg, false)); curBg = bg end
  gpu.set(x, y, s)
end
U.put = put

function U.init(S)
  local cfg = S.cfg
  local okP, prim = pcall(component.getPrimary, "gpu")    -- основная видеокарта, иначе любая
  local gaddr = (okP and prim and prim.address) or component.list("gpu", true)()
  if not gaddr then return false, "нет видеокарты" end
  gpu = component.proxy(gaddr)
  if not gpu then return false, "нет видеокарты" end
  U.gpu = gpu
  U.oldScreen = gpu.getScreen()
  if cfg.screen and component.type(cfg.screen) == "screen" and cfg.screen ~= U.oldScreen then gpu.bind(cfg.screen) end
  if not gpu.getScreen() then return false, "видеокарта не привязана к экрану" end
  U.oldW, U.oldH = gpu.getResolution()
  local mw, mh = gpu.maxResolution()
  local w, h = cfg.res[1] or 0, cfg.res[2] or 0
  if w <= 0 or w > mw then w = mw end
  if h <= 0 or h > mh then h = mh end
  if w < 50 or h < 16 then return false, "экран слишком мал (нужно хотя бы 50×16, есть " .. w .. "×" .. h .. ")" end
  gpu.setResolution(w, h)
  U.W, U.H = w, h
  depth = gpu.getDepth()
  U.depth = depth
  U.clear(S)
  return true
end
function U.clear(S)
  cache = {}; curFg, curBg = nil, nil
  local th = S.cfg.theme
  gpu.setBackground(col(th.bg, false)); gpu.setForeground(col(th.fg, true)); curFg, curBg = th.fg, th.bg
  gpu.fill(1, 1, U.W, U.H, " ")
end
function U.restore()
  if not gpu then return end
  pcall(function()
    gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
    if U.oldScreen and gpu.getScreen() ~= U.oldScreen then gpu.bind(U.oldScreen) end
    if U.oldW then gpu.setResolution(U.oldW, U.oldH) end
    local w, h = gpu.getResolution(); gpu.fill(1, 1, w, h, " ")
  end)
  cache = {}
end

---------------------------------------------------------------- раскладка
U.TOP, U.BOTTOM = 2, 2      -- строка вкладок сверху; строка сообщений и строка ввода снизу
function U.area() return 1, U.TOP, U.W, U.H - U.TOP - U.BOTTOM + 1 end
local function W(cfg, t, x, y, w, h, extra)
  cfg.next_id = (cfg.next_id or 0) + 1
  local wd = { id = cfg.next_id, type = t, x = x, y = y, w = w, h = h }
  if extra then for k, v in pairs(extra) do wd[k] = v end end
  return wd
end
function U.autoLayout(cfg)
  local x0, y0, aw, ah = U.area()
  local half = math.floor(aw / 2)
  local top = math.floor(ah * 0.55)
  cfg.next_id = 0
  cfg.pages = {
    { name = "Главная", widgets = {
      W(cfg, "counters", 1, y0, half, ah),
      W(cfg, "crafts", half + 1, y0, aw - half, top),
      W(cfg, "problems", half + 1, y0 + top, aw - half, ah - top) } },
    { name = "Крафты", widgets = {
      W(cfg, "crafts", 1, y0, aw, top),
      W(cfg, "problems", 1, y0 + top, half, ah - top),
      W(cfg, "jobs", half + 1, y0 + top, aw - half, ah - top) } },
    { name = "Сеть", widgets = {
      W(cfg, "power", 1, y0, half, 8),
      W(cfg, "storage", 1, y0 + 8, half, math.max(4, ah - 8 - 8)),
      W(cfg, "info", 1, y0 + ah - 8, half, 8),
      W(cfg, "top", half + 1, y0, aw - half, top),
      W(cfg, "fluids", half + 1, y0 + top, aw - half, ah - top) } },
    { name = "Журнал", widgets = { W(cfg, "log", 1, y0, aw, ah) } },
  }
end
function U.clampAll(cfg)
  local x0, y0, aw, ah = U.area()
  for _, pg in ipairs(cfg.pages or {}) do
    for _, w in ipairs(pg.widgets) do
      w.w = math.max(10, math.min(w.w, aw)); w.h = math.max(2, math.min(w.h, ah))
      w.x = math.max(1, math.min(w.x, aw - w.w + 1)); w.y = math.max(y0, math.min(w.y, y0 + ah - w.h))
    end
  end
end
function U.findWidget(cfg, id)
  for pi, pg in ipairs(cfg.pages or {}) do
    for wi, w in ipairs(pg.widgets) do if w.id == id then return w, pg, wi, pi end end
  end
end

---------------------------------------------------------------- виджеты
U.TYPES = {}
local T = U.TYPES
local function bar(frac, w)
  frac = math.max(0, math.min(1, frac or 0))
  local n = math.floor(frac * w + 0.5)
  return string.rep("█", n) .. string.rep("░", w - n)
end

T.counters = { title = "Счётчики", desc = "выбранные предметы: количество, тренд, пороги (опция group)",
  render = function(S, w, cw)
    local th, cfg, out = S.cfg.theme, S.cfg, {}
    local showTrend = cw >= 36
    local vw = 8
    for _, it in ipairs(cfg.items) do       -- ширина колонки чисел = самое длинное число
      local d = S.data[L.key(it.name, it.damage)]
      if d and d.n then vw = math.max(vw, L.ulen(num(d.n, cfg.fmt) .. " " .. (it.fluid and "mB" or cfg.unit)) + 1) end
    end
    for i, it in ipairs(cfg.items) do
      if not w.group or w.group == (it.group or "main") then
        local d = S.data[L.key(it.name, it.damage)] or {}
        local val, c = "?", th.dim
        if d.n then
          val = num(d.n, cfg.fmt) .. " " .. (it.fluid and "mB" or cfg.unit)
          c = th.fg
          if (it.min or 0) > 0 and d.n < it.min then c = th.bad
          elseif (it.keep or 0) > 0 and d.n < it.keep then c = th.warn end
        elseif d.err then val = "ошибка" ; c = th.bad end
        local label = (it.label or it.name) .. ":"
        local tr, tc = "", th.dim
        if showTrend then
          local v = L.trend(d.tr or {})
          if v and math.abs(v) >= 0.5 then tr = (v > 0 and "+" or "") .. num(v, "short") .. "/м"; tc = v > 0 and th.ok or th.bad end
        end
        local lw = math.max(4, cw - vw - (showTrend and 9 or 0))
        local lab = L.usub(label, 1, lw)
        local dots = lw - L.ulen(lab)
        local seg = { { lab, c }, { dots > 1 and (" " .. string.rep(".", dots - 1)) or string.rep(" ", dots), th.dim }, { rfit(val, vw), c } }
        if showTrend then seg[4] = { rfit(tr, 9), tc } end
        seg.hit = i
        out[#out + 1] = seg
      end
    end
    if #out == 0 then out[1] = { { "Нет счётчиков. Команда: item add <id> <подпись>", th.dim } } end
    return out
  end }

T.crafts = { title = "Крафты (процессоры)", desc = "процессоры крафта, что крафтят, прогресс, зависания",
  render = function(S, w, cw)
    local th, cfg, out = S.cfg.theme, S.cfg, {}
    if not S.cpus then return { { { S.cpuErr and ("getCpus: " .. S.cpuErr) or "нет данных", th.dim } } } end
    local busy = 0
    for _, c in ipairs(S.cpus) do if c.busy then busy = busy + 1 end end
    out[#out + 1] = { { "Процессоров: " .. #S.cpus .. ", занято " .. busy .. ", свободно " .. (#S.cpus - busy), th.info } }
    for _, c in ipairs(S.cpus) do
      local ci = S.cpuInfo[c.i] or {}
      local head = (c.busy and "■ " or "□ ") .. c.name .. " " .. L.bytes(c.storage) .. (c.cop > 0 and (" x" .. c.cop) or "")
      local tail, color = "свободен", th.ok
      if c.busy then
        color = ci.stuck and th.bad or th.warn
        tail = "занят " .. L.dur(computer.uptime() - (ci.since or computer.uptime()))
        local what = ci.what
        if what then tail = tail .. " → " .. what end
        if ci.pct then tail = tail .. " " .. ci.pct .. "%" end
        if ci.stuck then tail = tail .. " ЗАВИС" end
      end
      out[#out + 1] = { { fit(head, math.min(20, math.floor(cw / 2))) .. " ", color }, { tail, color }, hit = "cpu" .. c.i }
    end
    local act = {}
    for _, j in ipairs(S.jobs) do if not j.ended then act[#act + 1] = j end end
    if #act > 0 then
      out[#out + 1] = { { "Мои заказы:", th.info } }
      for _, j in ipairs(act) do
        local c = j.stuck and th.bad or (j.state == "calc" and th.dim or th.fg)
        local pr = j.made and (" " .. num(j.made, cfg.fmt) .. "/" .. num(j.amount, cfg.fmt)) or ""
        out[#out + 1] = { { "#" .. j.id .. " " .. j.label .. " ×" .. num(j.amount, cfg.fmt) .. pr .. " [" .. (U.STATE[j.state] or j.state) .. "] " ..
                            L.dur(computer.uptime() - j.t0), c }, hit = "job" .. j.id }
      end
    end
    return out
  end }
U.STATE = { calc = "расчёт", run = "крафт", done = "готово", fail = "отказ", cancel = "отменён", stuck = "завис", lost = "потерян" }

T.problems = { title = "Проблемы и причины", desc = "зависшие крафты с причинами, нехватка, энергия",
  render = function(S, w, cw)
    local th, out = S.cfg.theme, {}
    for _, p in ipairs(S.problems) do
      for _, s in ipairs(L.wrap((p.sev == "bad" and "! " or "• ") .. p.title, cw, "  ")) do out[#out + 1] = { { s, th[p.sev] or th.warn } } end
      for _, r in ipairs(p.reasons or {}) do
        for _, s in ipairs(L.wrap("  " .. r, cw, "    ")) do out[#out + 1] = { { s, th.fg } } end
      end
    end
    if #out == 0 then out[1] = { { "Проблем нет ✓", th.ok } } end
    return out
  end }

T.power = { title = "Энергия МЭ", desc = "запас, расход, подача, сколько хватит",
  render = function(S, w, cw)
    local th, p, out = S.cfg.theme, S.power, {}
    if not p then return { { { "нет данных", th.dim } } } end
    local frac = (p.max and p.max > 0) and (p.stored or 0) / p.max or nil
    if frac then
      local c = frac < (S.cfg.alarm.power_pct / 100) and th.bad or (frac < 0.25 and th.warn or th.ok)
      out[#out + 1] = { { bar(frac, math.max(4, cw - 7)) .. string.format(" %3d%%", math.floor(frac * 100)), c } }
      out[#out + 1] = { { "Запас: " .. num(p.stored, "short") .. " / " .. num(p.max, "short") .. " AE", th.fg } }
    end
    if p.use then out[#out + 1] = { { "Расход: " .. num(p.use, "short") .. " AE/т", th.fg } } end
    if p.inj then out[#out + 1] = { { "Подача: " .. num(p.inj, "short") .. " AE/т", (p.inj < (p.use or 0)) and th.warn or th.fg } } end
    if p.idle then out[#out + 1] = { { "Простой: " .. num(p.idle, "short") .. " AE/т", th.dim } } end
    if p.online ~= nil then out[#out + 1] = { { "Сеть: " .. (p.online and "в сети" or "НЕТ ПИТАНИЯ"), p.online and th.ok or th.bad } } end
    if p.use and p.inj and p.stored and p.use > p.inj then
      local ticks = p.stored / (p.use - p.inj)
      out[#out + 1] = { { "Хватит на: " .. L.dur(ticks / 20), th.warn } }
    end
    return out
  end }

T.storage = { title = "Склад", desc = "типы, всего предметов, шаблоны (полный скан), память ПК",
  render = function(S, w, cw)
    local th, sc, out = S.cfg.theme, S.scan, {}
    if sc then
      out[#out + 1] = { { "Типов предметов: " .. num(sc.types, S.cfg.fmt), th.fg } }
      out[#out + 1] = { { "Всего предметов: " .. num(sc.total, S.cfg.fmt), th.fg } }
      out[#out + 1] = { { "Можно скрафтить: " .. num(sc.craft, S.cfg.fmt) .. " видов", th.fg } }
      out[#out + 1] = { { "Скан был " .. L.dur(computer.uptime() - sc.t) .. " назад", th.dim } }
    else
      out[#out + 1] = { { "Полного скана ещё не было (команда scan)", th.dim } }
    end
    if S.fluidList then out[#out + 1] = { { "Жидкостей: " .. #S.fluidList .. " видов", th.fg } } end
    local fm, tm = computer.freeMemory(), computer.totalMemory()
    out[#out + 1] = { { "ОЗУ ПК: свободно " .. math.floor(fm / 1024) .. " из " .. math.floor(tm / 1024) .. " КБ", fm < tm * 0.15 and th.bad or th.dim } }
    return out
  end }

T.top = { title = "Топ предметов", desc = "самые многочисленные (по последнему скану)",
  render = function(S, w, cw)
    local th, out = S.cfg.theme, {}
    if not (S.scan and #S.scan.top > 0) then return { { { "Нет данных (команда scan)", th.dim } } } end
    for i, e in ipairs(S.scan.top) do
      out[#out + 1] = { { fit(i .. ". " .. (e.label or e.name), cw - 14), th.fg }, { rfit(num(e.size, S.cfg.fmt), 14), th.info } }
    end
    return out
  end }

T.fluids = { title = "Жидкости", desc = "жидкости в сети (в вёдрах)",
  render = function(S, w, cw)
    local th, out = S.cfg.theme, {}
    if not S.fluidList then return { { { S.fluidErr or "нет данных", th.dim } } } end
    for _, f in ipairs(S.fluidList) do
      out[#out + 1] = { { fit(f.label, cw - 14), th.fg }, { rfit(num(f.amount / 1000, S.cfg.fmt) .. " B", 14), th.info } }
    end
    if #out == 0 then out[1] = { { "Жидкостей нет", th.dim } } end
    return out
  end }

T.log = { title = "Журнал", desc = "последние события (полный журнал — файл ae_log.txt)",
  render = function(S, w, cw)
    local th, out = S.cfg.theme, {}
    local cmap = { craft = th.ok, fail = th.bad, stuck = th.bad, alarm = th.warn, info = th.dim, cmd = th.info }
    for _, e in ipairs(L.ring) do out[#out + 1] = { { e.s, cmap[e.kind] or th.fg } } end
    if #out == 0 then out[1] = { { "Пусто", th.dim } } end
    return out
  end }

T.jobs = { title = "История заказов", desc = "мои заказы крафта: готово / отказ / завис",
  render = function(S, w, cw)
    local th, out = S.cfg.theme, {}
    for i = #S.jobs, 1, -1 do
      local j = S.jobs[i]
      local c = (j.state == "done") and th.ok or ((j.state == "run" or j.state == "calc") and th.fg or th.bad)
      out[#out + 1] = { { "#" .. j.id .. " " .. j.label .. " ×" .. num(j.amount, S.cfg.fmt) .. " " .. (U.STATE[j.state] or j.state) ..
                          (j.src == "auto" and " (авто)" or ""), c } }
    end
    if #out == 0 then out[1] = { { "Заказов ещё не было (craft <предмет> <кол-во>)", th.dim } } end
    return out
  end }

T.info = { title = "Состояние", desc = "компонент МЭ, возможности API, ОЗУ, режимы",
  render = function(S, w, cw)
    local th, me, out = S.cfg.theme, S.me, {}
    if me then
      out[#out + 1] = { { me.kind .. " " .. me.addr:sub(1, 8) .. "  вызовов " .. me.calls .. ", ошибок " .. me.errs, th.fg } }
      out[#out + 1] = { { "Подробно о крафтах: " .. (S.cpuDetailApi and "да" or "нет (обычный OC)") ..
                          ", быстрый счёт: " .. (me:has("getItemInNetwork") and "да" or "нет"), th.dim } }
    else out[#out + 1] = { { "МЭ не найдена: " .. tostring(S.meErr), th.bad } } end
    out[#out + 1] = { { "Автокрафт: " .. (S.cfg.auto.enabled and "ВКЛ" or "выкл") .. ", тревога: " ..
                        (S.cfg.alarm.enabled and (S.muteUntil and "тихо" or "вкл") or "выкл") .. ", опрос " .. S.cfg.interval .. "с", th.fg } }
    local hs, hc = S.hud, S.cfg.hud
    out[#out + 1] = { { "Очки: " .. (not hc.enabled and "выкл" or (hs and hs.br and ("мост " .. hs.addr:sub(1, 8) .. ", игроков " .. #(hs.userList or {})) or "моста нет")), (hs and hs.br) and th.fg or th.dim } }
    out[#out + 1] = { { "ОЗУ: " .. math.floor(computer.freeMemory() / 1024) .. "/" .. math.floor(computer.totalMemory() / 1024) .. " КБ, работаю " .. L.dur(computer.uptime() - S.t0), th.dim } }
    return out
  end }

T.text = { title = "Заметка", desc = "свой текст (w set <id> text строка1|строка2)",
  render = function(S, w, cw)
    local out = {}
    for s in tostring(w.text or "Текст: w set <id> text ...|..."):gmatch("[^|]+") do out[#out + 1] = { { s, S.cfg.theme.fg } } end
    return out
  end }
U.TYPE_ORDER = { "counters", "crafts", "problems", "power", "storage", "top", "fluids", "log", "jobs", "info", "text" }

---------------------------------------------------------------- рисование
U.hits = {}
local function hit(x1, y1, x2, y2, v) U.hits[#U.hits + 1] = { x1, y1, x2, y2, v } end

local function drawWidget(S, w)
  local th = S.cfg.theme
  local ty = T[w.type]
  local sel = S.edit.on and S.edit.sel == w.id
  local title = " " .. (w.title or (ty and ty.title) or w.type) .. " "
  if S.edit.on then title = title .. "[" .. w.id .. " " .. w.x .. "," .. w.y .. " " .. w.w .. "×" .. w.h .. "] " end
  local ch = w.h - 1
  local lines = ty and ty.render(S, w, w.w) or { { { "неизвестный тип " .. tostring(w.type), th.bad } } }
  local maxScroll = math.max(0, #lines - ch)
  w.scroll = math.max(0, math.min(w.scroll or 0, maxScroll))
  if maxScroll > 0 then title = title .. "(" .. (w.scroll + 1) .. "-" .. math.min(#lines, w.scroll + ch) .. "/" .. #lines .. ") " end
  put(w.x, w.y, fit(title, w.w), sel and 0x000000 or th.title_fg, sel and th.sel or (w.color or th.title_bg))
  hit(w.x, w.y, w.x + w.w - 1, w.y + w.h - 1, { widget = w })
  for r = 1, ch do
    local ln = lines[r + w.scroll]
    local x, left = w.x, w.w
    if ln then
      for _, seg in ipairs(ln) do
        if left <= 0 then break end
        local s = seg[1]; local n = L.ulen(s)
        if n > left then s = L.usub(s, 1, left); n = left end
        put(x, w.y + r, s, seg[2] or th.fg, th.bg)
        x = x + n; left = left - n
      end
      if ln.hit then hit(w.x, w.y + r, w.x + w.w - 1, w.y + r, { widget = w, row = ln.hit }) end
    end
    if left > 0 then put(x, w.y + r, string.rep(" ", left), th.fg, th.bg) end
  end
end

U.EDIT_BTNS = { { "Готово", "done" }, { "+", "add" }, { "Удал", "del" }, { "Тип", "type" }, { "←", "l" }, { "→", "r" }, { "↑", "u" }, { "↓", "d" },
  { "Ш-", "w-" }, { "Ш+", "w+" }, { "В-", "h-" }, { "В+", "h+" }, { "×1", "step" }, { "Авто", "auto" } }

local function drawTop(S)
  local th = S.cfg.theme
  local x = 1
  if S.edit.on then
    for _, b in ipairs(U.EDIT_BTNS) do
      local t = b[1]; if b[2] == "step" then t = "×" .. S.edit.step end
      local s = "[" .. t .. "]"
      local n = L.ulen(s)
      if x + n - 1 > U.W then break end
      put(x, 1, s, 0xFFFFFF, b[2] == "done" and 0x1E8C1E or th.tab_bg)
      hit(x, 1, x + n - 1, 1, { edit = b[2] })
      x = x + n
    end
  else
    for i, pg in ipairs(S.cfg.pages) do
      local s = " " .. i .. ":" .. pg.name .. " "
      local n = L.ulen(s)
      if x + n - 1 > U.W - 18 then break end
      local on = i == S.page
      put(x, 1, s, on and th.tab_on_fg or th.tab_fg, on and th.tab_on_bg or th.tab_bg)
      hit(x, 1, x + n - 1, 1, { page = i })
      x = x + n
    end
  end
  local st = (S.me and "МЭ ●" or "МЭ ✕") .. " " .. L.clock(S.cfg.tz) .. " "
  local right = U.W - L.ulen(st) + 1
  if right > x then put(x, 1, string.rep(" ", right - x), th.fg, th.bg) end
  put(math.max(x, right), 1, st, S.me and th.ok or th.bad, th.bg)
end

local function drawBottom(S)
  local th = S.cfg.theme
  local m = S.msg or ""
  put(1, U.H - 1, fit(m, U.W), S.msgColor or th.dim, th.bg)
  local hint = " help — команды "
  local iw = U.W - L.ulen(hint)
  local s = "> " .. S.input
  local n = L.ulen(s)
  if n + 1 > iw then s = "<" .. L.usub(s, n - iw + 3) end
  put(1, U.H, fit(s .. "_", iw), th.fg, th.input_bg)
  put(iw + 1, U.H, hint, th.dim, th.input_bg)
end

function U.draw(S)
  U.hits = {}
  local th = S.cfg.theme
  if S.layoutDirty then U.clear(S); S.layoutDirty = false end
  drawTop(S)
  if S.out then U.drawOut(S); drawBottom(S); return end
  local pg = S.cfg.pages[S.page]
  if pg then for _, w in ipairs(pg.widgets) do local ok, e = pcall(drawWidget, S, w)
    if not ok then put(w.x, w.y, fit("ошибка виджета: " .. tostring(e), w.w), th.bad, th.bg) end end end
  drawBottom(S)
end

-- окно вывода команд (help, items, jobs ...) поверх страницы
function U.drawOut(S)
  local th = S.cfg.theme
  local x0, y0, aw, ah = U.area()
  local o = S.out
  if o.ww ~= aw then                      -- перенос длинных строк под ширину экрана
    o.ww, o.lines = aw, {}
    for _, ln in ipairs(o) do
      if L.ulen(ln[1]) <= aw then o.lines[#o.lines + 1] = ln
      else for _, s in ipairs(L.wrap(ln[1], aw, "    ")) do o.lines[#o.lines + 1] = { s, ln[2] } end end
    end
  end
  local raw = o
  o = setmetatable({ scroll = raw.scroll, title = raw.title }, { __index = raw.lines, __len = function() return #raw.lines end })
  local n = #raw.lines
  local ch = ah - 1
  raw.scroll = math.max(0, math.min(raw.scroll or 0, math.max(0, n - ch)))
  o.scroll = raw.scroll
  local title = " " .. (o.title or "Вывод") .. "  (Esc/Enter/касание — закрыть, колесо/PgUp/PgDn — листать) "
  if n > ch then title = title .. (o.scroll + 1) .. "-" .. math.min(n, o.scroll + ch) .. "/" .. n .. " " end
  put(1, y0, fit(title, aw), th.title_fg, th.accent)
  hit(1, y0, aw, y0 + ah - 1, { out = true })
  for r = 1, ch do
    local ln = raw.lines[r + o.scroll]
    if ln then put(1, y0 + r, fit(ln[1], aw), ln[2] or th.fg, th.bg)
    else put(1, y0 + r, string.rep(" ", aw), th.fg, th.bg) end
  end
end

---------------------------------------------------------------- касания и прокрутка
function U.hitAt(x, y)
  for i = #U.hits, 1, -1 do
    local h = U.hits[i]
    if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then
      if h[5].row or h[5].page or h[5].edit or h[5].out then return h[5] end
    end
  end
  for i = #U.hits, 1, -1 do
    local h = U.hits[i]
    if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then return h[5] end
  end
end
function U.scroll(S, x, y, dir)
  if S.out then S.out.scroll = (S.out.scroll or 0) - dir * 3; return true end
  local h = U.hitAt(x, y)
  if h and h.widget then h.widget.scroll = (h.widget.scroll or 0) - dir * 3; return true end
end
-- правка выбранного виджета кнопкой панели
function U.editAction(S, a)
  local cfg, E = S.cfg, S.edit
  local x0, y0, aw, ah = U.area()
  if a == "done" then E.on = false; E.sel = nil; S.save(); S.say("Раскладка сохранена", "ok")
  elseif a == "step" then E.step = (E.step == 1) and 5 or 1
  elseif a == "auto" then U.autoLayout(cfg); S.page = 1; E.sel = nil; S.say("Раскладка по умолчанию", "info")
  elseif a == "add" then
    local pg = cfg.pages[S.page]
    cfg.next_id = (cfg.next_id or 0) + 1
    local w = { id = cfg.next_id, type = "counters", x = 1, y = y0, w = math.min(30, aw), h = math.min(8, ah) }
    pg.widgets[#pg.widgets + 1] = w; E.sel = w.id
    S.say("Добавлен виджет " .. w.id .. ". Кнопка [Тип] меняет тип, стрелки двигают", "info")
  else
    local w, pg, wi = U.findWidget(cfg, E.sel)
    if not w then S.say("Сначала коснись виджета, чтобы выбрать его", "warn"); return end
    local st = E.step
    if a == "del" then table.remove(pg.widgets, wi); E.sel = nil; S.say("Виджет удалён", "warn")
    elseif a == "type" then
      local idx = 1
      for i, t in ipairs(U.TYPE_ORDER) do if t == w.type then idx = i end end
      w.type = U.TYPE_ORDER[idx % #U.TYPE_ORDER + 1]; w.title = nil; w.scroll = 0
      S.say("Тип: " .. w.type .. " — " .. T[w.type].desc, "info")
    elseif a == "l" then w.x = w.x - st elseif a == "r" then w.x = w.x + st
    elseif a == "u" then w.y = w.y - st elseif a == "d" then w.y = w.y + st
    elseif a == "w-" then w.w = w.w - st elseif a == "w+" then w.w = w.w + st
    elseif a == "h-" then w.h = w.h - st elseif a == "h+" then w.h = w.h + st end
    U.clampAll(cfg)
  end
  S.layoutDirty = true
end
function U.touch(S, x, y)
  local h = U.hitAt(x, y)
  if not h then return end
  if h.out then S.out = nil; S.layoutDirty = true; return end
  if h.edit then U.editAction(S, h.edit); return end
  if h.page then S.page = h.page; S.layoutDirty = true; return end
  if S.edit.on and h.widget then S.edit.sel = h.widget.id; S.layoutDirty = true
    S.say("Выбран виджет " .. h.widget.id .. " (" .. h.widget.type .. ")", "info"); return end
  if h.row then S.rowInfo(h.widget, h.row) end
end

return U
