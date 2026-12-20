-- ae_ui.lua : фиолетово-белый экран монитора МЭ v2.
-- Кэш строк: полный gpu.fill только при смене раскладки, дальше перерисовываются изменившиеся куски.
local component = require("component")
local unicode = require("unicode")
local L = require("ae_lib")

local U = {}
local fit, rfit, num = L.fit, L.rfit, L.num

local gpu, cache, curFg, curBg = nil, {}, nil, nil
local depth = 8
local function col(c, fallbackWhite)
  if depth == 1 then return fallbackWhite and 0xFFFFFF or 0x000000 end
  return c
end
-- Кэш сегментов по строкам: при записи выкидываем любые пересекающиеся куски,
-- иначе fill с x=1 затирает карточки, а их старые ключи кэша пропускают перерисовку.
local function clipRow(y, x, x2)
  local row = cache[y]
  if not row then return end
  local out = {}
  for i = 1, #row do
    local seg = row[i]
    if seg.x2 < x or seg.x > x2 then
      out[#out + 1] = seg
    else
      if seg.x < x then
        local nw = x - seg.x
        out[#out + 1] = { x = seg.x, x2 = x - 1, s = L.usub(seg.s, 1, nw), fg = seg.fg, bg = seg.bg }
      end
      if seg.x2 > x2 then
        local skip = x2 - seg.x + 1
        out[#out + 1] = { x = x2 + 1, x2 = seg.x2, s = L.usub(seg.s, skip + 1, L.ulen(seg.s)), fg = seg.fg, bg = seg.bg }
      end
    end
  end
  cache[y] = out
end
local function alreadyShown(y, x, x2, s, fg, bg)
  local row = cache[y]
  if not row then return false end
  for i = 1, #row do
    local seg = row[i]
    if seg.x == x and seg.x2 == x2 and seg.s == s and seg.fg == fg and seg.bg == bg then
      for j = 1, #row do
        local o = row[j]
        if o ~= seg and not (o.x2 < x or o.x > x2) then return false end
      end
      return true
    end
  end
  return false
end
local function put(x, y, s, fg, bg)
  if y < 1 or y > U.H or x > U.W or s == "" then return end
  local w = L.ulen(s)
  if w <= 0 then return end
  local x2 = x + w - 1
  if alreadyShown(y, x, x2, s, fg, bg) then return end
  clipRow(y, x, x2)
  local row = cache[y]
  if not row then row = {}; cache[y] = row end
  row[#row + 1] = { x = x, x2 = x2, s = s, fg = fg, bg = bg }
  if fg ~= curFg then gpu.setForeground(col(fg, true)); curFg = fg end
  if bg ~= curBg then gpu.setBackground(col(bg, false)); curBg = bg end
  gpu.set(x, y, s)
end
U.put = put

function U.init(S)
  local cfg = S.cfg
  local okP, prim = pcall(component.getPrimary, "gpu")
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

U.hits = {}
function U.hit(x1, y1, x2, y2, v) U.hits[#U.hits + 1] = { x1, y1, x2, y2, v } end
function U.hitAt(x, y)
  for i = #U.hits, 1, -1 do
    local h = U.hits[i]
    if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then return h[5] end
  end
end

function U.navHeight()
  return (U.W >= 120) and 2 or 3
end
function U.area()
  local top = U.navHeight()
  return 1, top + 1, U.W, U.H - top - 2
end

function U.btn(S, x, y, text, on, id)
  local th = S.cfg.theme
  local s = "[" .. text .. "]"
  local n = L.ulen(s)
  put(x, y, s, on and th.tab_on_fg or th.btn_fg, on and th.tab_on_bg or th.btn_bg)
  U.hit(x, y, x + n - 1, y, id)
  return n
end

function U.line(S, x, y, w, text, fg, bg)
  local th = S.cfg.theme
  put(x, y, fit(text or "", w), fg or th.fg, bg or th.bg)
end

function U.fill(S, x, y, w, h, bg)
  local th = S.cfg.theme
  bg = bg or th.bg
  for r = 0, h - 1 do put(x, y + r, string.rep(" ", w), th.fg, bg) end
end

local NAV = {
  { id = "home", title = "Меню" },
  { id = "items", title = "Предметы" },
  { id = "fluids", title = "Жидкости" },
  { id = "craft", title = "Крафт" },
  { id = "keep", title = "Поддержание" },
  { id = "status", title = "Статус" },
  { id = "books", title = "Книги" },
  { id = "robots", title = "Роботы" },
  { id = "settings", title = "Настр." },
}

local function drawNav(S)
  local th = S.cfg.theme
  local y, x = 1, 1
  local page = S.page or "home"
  for _, b in ipairs(NAV) do
    local s = " " .. b.title .. " "
    local n = L.ulen(s)
    if x + n - 1 > U.W then x = 1; y = y + 1 end
    if y > U.navHeight() then break end
    local on = page == b.id
    put(x, y, s, on and th.tab_on_fg or th.tab_fg, on and th.tab_on_bg or th.tab_bg)
    U.hit(x, y, x + n - 1, y, { nav = b.id })
    x = x + n
  end
  local lastY = U.navHeight()
  local st = (S.me and "МЭ ●" or "МЭ ✕") .. " " .. L.clock(S.cfg.tz)
  local rx = U.W - L.ulen(st) + 1
  if y < lastY then
    for yy = y, lastY do
      local xx = (yy == y) and x or 1
      local xEnd = (yy == lastY and rx > 1) and (rx - 1) or U.W
      if xx <= xEnd then put(xx, yy, string.rep(" ", xEnd - xx + 1), th.fg, th.title_bg) end
    end
  elseif x <= U.W then
    local xEnd = (rx > 1) and (rx - 1) or U.W
    if x <= xEnd then put(x, y, string.rep(" ", xEnd - x + 1), th.fg, th.title_bg) end
  end
  if rx > 1 then put(rx, lastY, st, S.me and th.ok or th.bad, th.title_bg) end
end

local function drawBottom(S)
  local th = S.cfg.theme
  put(1, U.H - 1, fit(S.msg or "", U.W), S.msgColor or th.dim, th.bg)
  local hint = " Esc — меню "
  local iw = U.W - L.ulen(hint)
  local s
  if S.focus == "search" then s = "Поиск: " .. (S.search or "")
  elseif S.focus == "input" then s = "> " .. (S.input or "")
  else s = S.input ~= "" and ("> " .. S.input) or "Коснись кнопки сверху или пункта меню" end
  local n = L.ulen(s)
  if n + 1 > iw then s = "<" .. L.usub(s, n - iw + 3) end
  put(1, U.H, fit(s .. ((S.focus == "search" or S.focus == "input") and "_" or ""), iw), th.fg, th.input_bg)
  put(iw + 1, U.H, hint, th.dim, th.input_bg)
end

function U.drawHome(S)
  local th = S.cfg.theme
  local x0, y0, aw, ah = U.area()
  -- Не заливаем всю область: карточки сами красят свои ряды, а фон уже дан U.clear
  -- при смене раскладки. Иначе fill с x=1 пересекается с кэшем карточек.
  U.line(S, x0, y0, aw, "  Монитор МЭ  ·  выбери раздел", th.accent, th.bg)
  local cols = (aw >= 100) and 4 or 2
  local cw = math.floor(aw / cols)
  local ch = 4
  local rowsN = math.ceil(8 / cols)
  local cardsBottom = y0 + 2 + rowsN * ch - 1
  if y0 + 1 <= y0 + ah - 1 then
    put(x0, y0 + 1, string.rep(" ", aw), th.fg, th.bg)
  end
  for yy = cardsBottom + 1, y0 + ah - 1 do
    put(x0, yy, string.rep(" ", aw), th.fg, th.bg)
  end
  local cards = {
    { id = "items", t = "Предметы", d = "Склад МЭ, поиск, закрепление на очках" },
    { id = "fluids", t = "Жидкости", d = "Все жидкости сети и HUD" },
    { id = "craft", t = "Крафт", d = "Шаблоны, количество, заказ" },
    { id = "keep", t = "Поддержание", d = "Держать запас автокрафтом" },
    { id = "status", t = "Статус", d = "ЦП, зависания, энергия, журнал" },
    { id = "books", t = "Книги", d = "МЭ рыболовов, оповещения о чарах" },
    { id = "robots", t = "Роботы", d = "Беспроводное управление" },
    { id = "settings", t = "Настройки", d = "Сети МЭ, тревога, программы ПК" },
  }
  for i, c in ipairs(cards) do
    local coln = (i - 1) % cols
    local row = math.floor((i - 1) / cols)
    local x = x0 + coln * cw
    local y = y0 + 2 + row * ch
    if y + ch - 1 <= y0 + ah - 1 then
      local bg = th.home_bg or th.btn_bg
      put(x, y, fit("  " .. c.t, cw - 1), th.title_fg, th.tab_on_bg)
      put(x, y + 1, fit("  " .. c.d, cw - 1), th.fg, bg)
      put(x, y + 2, fit("", cw - 1), th.fg, bg)
      if coln < cols - 1 then
        put(x + cw - 1, y, " ", th.fg, th.bg)
        put(x + cw - 1, y + 1, " ", th.fg, th.bg)
        put(x + cw - 1, y + 2, " ", th.fg, th.bg)
      elseif x + cw - 1 <= x0 + aw - 1 then
        put(x + cw - 1, y, string.rep(" ", x0 + aw - (x + cw - 1)), th.fg, th.bg)
        put(x + cw - 1, y + 1, string.rep(" ", x0 + aw - (x + cw - 1)), th.fg, th.bg)
        put(x + cw - 1, y + 2, string.rep(" ", x0 + aw - (x + cw - 1)), th.fg, th.bg)
      end
      if y + 3 <= y0 + ah - 1 then put(x0, y + 3, string.rep(" ", aw), th.fg, th.bg) end
      U.hit(x, y, x + cw - 2, y + 2, { nav = c.id })
    end
  end
end

function U.drawSearch(S, y, placeholder)
  local th = S.cfg.theme
  local x0, _, aw = U.area()
  local q = S.search or ""
  local label = (S.focus == "search") and ("Поиск: " .. q .. "_") or ("Поиск: " .. (q ~= "" and q or (placeholder or "имя или id")))
  put(x0, y, fit(" " .. label, aw), th.fg, th.input_bg)
  U.hit(x0, y, x0 + aw - 1, y, { search = true })
  return y + 1
end

function U.drawList(S, y, h, rows, selected)
  local th = S.cfg.theme
  local x0, _, aw = U.area()
  S.listScroll = S.listScroll or 0
  local n = (rows and rows.n) or #(rows or {})
  local function rowAt(idx)
    if not rows then return nil end
    if rows.at then return rows.at(idx) end
    return rows[idx]
  end
  local maxs = math.max(0, n - h)
  if S.listScroll > maxs then S.listScroll = maxs end
  if S.listScroll < 0 then S.listScroll = 0 end
  for i = 1, h do
    local idx = i + S.listScroll
    local r = rowAt(idx)
    if r then
      local on = selected == idx
      local bg = on and th.sel or th.bg
      local fg = r.color or th.fg
      put(x0, y + i - 1, fit(r.text or "", aw), fg, bg)
      U.hit(x0, y + i - 1, x0 + aw - 1, y + i - 1, { row = idx, data = r.data })
    else
      put(x0, y + i - 1, string.rep(" ", aw), th.fg, th.bg)
    end
  end
end

function U.drawPopup(S)
  local p = S.popup
  if not p then return end
  local th = S.cfg.theme
  local w = math.min(U.W - 4, math.max(36, p.w or 48))
  local lines = p.lines or {}
  local btns = p.buttons or {}
  local h = math.min(U.H - 4, 4 + #lines + ((#btns > 0) and 2 or 0))
  local x = math.floor((U.W - w) / 2) + 1
  local y = math.floor((U.H - h) / 2) + 1
  put(x, y, fit(" " .. (p.title or ""), w), th.title_fg, th.tab_on_bg)
  for r = 1, h - 1 do
    put(x, y + r, string.rep(" ", w), th.fg, th.title_bg)
  end
  for i, ln in ipairs(lines) do
    if i <= h - 3 then put(x, y + i, fit(" " .. ln, w), th.fg, th.title_bg) end
  end
  local bx, by = x + 1, y + h - 2
  for _, b in ipairs(btns) do
    local n = U.btn(S, bx, by, b.title, false, { popup = b.id })
    bx = bx + n + 1
    if bx > x + w - 8 then bx = x + 1; by = by + 1 end
  end
  U.hit(x, y, x + w - 1, y + h - 1, { popupBox = true })
  S.popupRect = { x = x, y = y, w = w, h = h }
end

function U.draw(S)
  U.hits = {}
  if S.layoutDirty then U.clear(S); S.layoutDirty = false end
  drawNav(S)
  local x0, y0, aw, ah = U.area()
  if (S.page or "home") == "home" then
    U.drawHome(S)
  else
    local mod = S.modById and S.modById[S.page]
    if mod and mod.draw then
      local ok, err = pcall(mod.draw, S, U)
      if not ok then U.line(S, x0, y0, aw, "Ошибка модуля: " .. tostring(err), S.cfg.theme.bad) end
    else
      U.line(S, x0, y0, aw, "Модуль «" .. tostring(S.page) .. "» не загружен. ae_mod install " .. tostring(S.page), S.cfg.theme.warn)
    end
  end
  if S.popup then U.drawPopup(S) end
  drawBottom(S)
end

function U.scroll(S, x, y, dir)
  if S.popup then return true end
  S.listScroll = (S.listScroll or 0) - dir * 3
  return true
end

function U.touch(S, x, y)
  local h = U.hitAt(x, y)
  if S.popup then
    if h and h.popup then
      local fn = S.popup.onButton
      local id = h.popup
      if id == "close" then S.popup = nil; S.layoutDirty = true; return end
      if fn then fn(S, id) end
      return
    end
    -- касание вне окна закрывает
    local r = S.popupRect
    if r and (x < r.x or y < r.y or x >= r.x + r.w or y >= r.y + r.h) then
      S.popup = nil; S.layoutDirty = true
    end
    return
  end
  if not h then S.focus = nil; return end
  if h.nav then
    S.page = h.nav; S.listScroll = 0; S.popup = nil; S.focus = nil; S.layoutDirty = true
    if S.needListsForPage then S.needListsForPage(S.page) end
    return
  end
  if h.search then S.focus = "search"; return end
  local mod = S.modById and S.modById[S.page]
  if mod and mod.onTouch then mod.onTouch(S, x, y, h) end
end

U.STATE = { calc = "расчёт", run = "крафт", done = "готово", fail = "отказ", cancel = "отменён", stuck = "завис", lost = "потерян" }
U.NAV = NAV
return U
