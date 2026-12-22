-- cleaner.lua : GUI удаления программ и очистки ПК (OpenComputers, OpenOS).
-- Русский интерфейс, тёмно-фиолетовая тема. Tier 2 (80x25) и Tier 3 (до 160x50).
local component = require("component")
local event = require("event")
local fs = require("filesystem")

local function loadCore()
  local candidates = {
    "/home/cleaner/core.lua",
    "core.lua",
    "cleaner/core.lua",
  }
  local shOk, sh = pcall(require, "shell")
  if shOk and sh and sh.getRunningProgram then
    local running = sh.getRunningProgram()
    if running then
      local dir = running:match("^(.*)/[^/]+$")
      if dir then candidates[#candidates + 1] = dir .. "/core.lua" end
    end
  end
  for i = 1, #candidates do
    local p = candidates[i]
    if fs.exists(p) then
      local mod = dofile(p)
      if type(mod) == "table" then return mod end
    end
  end
  error("не найден cleaner/core.lua")
end

local core = loadCore()

-- Путь текущего скрипта тоже нельзя удалить, даже если его скопировали в другое место.
pcall(function()
  local sh = require("shell")
  if sh.getRunningProgram then core.addSelfPath(sh.getRunningProgram()) end
  if sh.resolve then
    local resolved = sh.resolve("cleaner")
    if resolved then core.addSelfPath(resolved) end
    local rp = sh.getRunningProgram and sh.getRunningProgram()
    if rp then
      local r2 = sh.resolve(rp)
      if r2 then core.addSelfPath(r2) end
    end
  end
end)

---------------------------------------------------------------- текст UTF-8
local unicode
do
  local ok, u = pcall(require, "unicode")
  if ok then unicode = u end
end

local function ulen(s)
  s = tostring(s or "")
  if unicode and unicode.len then
    local ok, n = pcall(unicode.len, s)
    if ok and type(n) == "number" then return n end
  end
  local n, i, len = 0, 1, #s
  while i <= len do
    local c = s:byte(i)
    if not c then break end
    if c < 128 then i = i + 1
    elseif c < 224 then i = i + 2
    elseif c < 240 then i = i + 3
    else i = i + 4 end
    n = n + 1
  end
  return n
end

local function usub(s, i, j)
  s = tostring(s or "")
  if unicode and unicode.sub then
    local ok, r = pcall(unicode.sub, s, i, j)
    if ok and type(r) == "string" then return r end
  end
  i = i or 1
  local n, pos, len = 0, 1, #s
  local startByte, endByte = nil, #s
  while pos <= len do
    n = n + 1
    if n == i then startByte = pos end
    local c = s:byte(pos)
    if not c then break end
    if c < 128 then pos = pos + 1
    elseif c < 224 then pos = pos + 2
    elseif c < 240 then pos = pos + 3
    else pos = pos + 4 end
    if j and n == j then endByte = pos - 1; break end
  end
  if not startByte then return "" end
  return s:sub(startByte, endByte)
end

local function fit(s, w)
  s = tostring(s or "")
  if w <= 0 then return "" end
  local n = ulen(s)
  if n > w then
    if w == 1 then return "~" end
    return usub(s, 1, w - 1) .. "~"
  end
  if n < w then return s .. string.rep(" ", w - n) end
  return s
end

local function wrapText(s, w)
  s = tostring(s or "")
  if w <= 0 then return { "" } end
  local lines, line = {}, ""
  for word in (s .. " "):gmatch("(.-) ") do
    local cand = (line == "") and word or (line .. " " .. word)
    if ulen(cand) <= w or line == "" then
      line = cand
    else
      lines[#lines + 1] = line
      line = word
    end
    while ulen(line) > w do
      lines[#lines + 1] = usub(line, 1, w)
      line = usub(line, w + 1, ulen(line))
    end
  end
  if line ~= "" or #lines == 0 then lines[#lines + 1] = line end
  return lines
end

---------------------------------------------------------------- GPU
local gpu
local W, H = 80, 25
local oldW, oldH
local depth = 8
local curFg, curBg

local COL = {
  bg = 0x1A0A2E,
  fg = 0xFFFFFF,
  dim = 0xC8B8E0,
  title_bg = 0x3D1A6E,
  title_fg = 0xFFFFFF,
  btn_bg = 0x4A2080,
  btn_fg = 0xFFFFFF,
  sel_bg = 0x7B4BB7,
  sel_fg = 0xFFFFFF,
  ok = 0x33CC33,
  warn = 0xFFCC00,
  bad = 0xFF3333,
  danger_bg = 0x8B1A1A,
  danger_fg = 0xFFFFFF,
  accent = 0xB388FF,
  box_bg = 0x2A1248,
}

local function col(c, white)
  if depth == 1 then return white and 0xFFFFFF or 0x000000 end
  return c
end

local function setFg(c)
  c = col(c, true)
  if c ~= curFg then gpu.setForeground(c); curFg = c end
end

local function setBg(c)
  c = col(c, false)
  if c ~= curBg then gpu.setBackground(c); curBg = c end
end

local function put(x, y, s, fg, bg)
  if not gpu or y < 1 or y > H or x > W then return end
  s = tostring(s or "")
  if s == "" then return end
  if x < 1 then
    s = usub(s, 2 - x, ulen(s))
    x = 1
  end
  local n = ulen(s)
  if x + n - 1 > W then s = usub(s, 1, W - x + 1); n = ulen(s) end
  if n <= 0 then return end
  setFg(fg or COL.fg)
  setBg(bg or COL.bg)
  gpu.set(x, y, s)
end

local function fill(x, y, w, h, bg, fg)
  if w <= 0 or h <= 0 then return end
  setFg(fg or COL.fg)
  setBg(bg or COL.bg)
  gpu.fill(x, y, w, h, " ")
end

local hits = {}
local function hitClear()
  hits = {}
end
local function hit(x1, y1, x2, y2, v)
  hits[#hits + 1] = { x1, y1, x2, y2, v }
end
local function hitAt(x, y)
  for i = #hits, 1, -1 do
    local h = hits[i]
    if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then return h[5] end
  end
end

local function btn(x, y, text, bg, fg, id)
  local s = "[" .. text .. "]"
  local n = ulen(s)
  put(x, y, s, fg or COL.btn_fg, bg or COL.btn_bg)
  hit(x, y, x + n - 1, y, id)
  return n
end

local function restoreScreen()
  if not gpu then return end
  pcall(function()
    gpu.setBackground(0x000000)
    gpu.setForeground(0xFFFFFF)
    if oldW and oldH then gpu.setResolution(oldW, oldH) end
    local w, h = gpu.getResolution()
    gpu.fill(1, 1, w, h, " ")
  end)
  pcall(function()
    local term = require("term")
    if term.setCursor then term.setCursor(1, 1) end
    if term.setCursorBlink then term.setCursorBlink(true) end
  end)
end

local function initGpu()
  local okP, prim = pcall(component.getPrimary, "gpu")
  local gaddr = (okP and prim and prim.address) or (component.list("gpu", true)())
  if not gaddr then return false, "нет видеокарты" end
  gpu = component.proxy(gaddr)
  if not gpu then return false, "нет видеокарты" end
  if not gpu.getScreen() then return false, "видеокарта не привязана к экрану" end
  oldW, oldH = gpu.getResolution()
  local mw, mh = gpu.maxResolution()
  local w, h = mw, mh
  if w > 160 then w = 160 end
  if h > 50 then h = 50 end
  if w < 50 or h < 16 then
    return false, "экран слишком мал (нужно хотя бы 50x16)"
  end
  gpu.setResolution(w, h)
  W, H = gpu.getResolution()
  depth = gpu.getDepth() or 8
  curFg, curBg = nil, nil
  pcall(function()
    local term = require("term")
    if term.setCursorBlink then term.setCursorBlink(false) end
  end)
  return true
end

---------------------------------------------------------------- состояние
local S = {
  list = {},
  sel = 1,
  scroll = 0,
  status = "Выбери программу или файл. Системные пути OpenOS и cleaner защищены.",
  statusKind = "info",
  confirm = nil, -- { kind = "one"|"wipe", path = ..., n = ... }
  running = true,
}

local function setStatus(text, kind)
  S.status = tostring(text or "")
  S.statusKind = kind or "info"
end

local function statusColor()
  if S.statusKind == "ok" then return COL.ok end
  if S.statusKind == "bad" then return COL.bad end
  if S.statusKind == "warn" then return COL.warn end
  return COL.accent
end

local function refreshList()
  S.list = core.listUserItems(fs)
  if S.sel < 1 then S.sel = 1 end
  if #S.list == 0 then
    S.sel = 0
    S.scroll = 0
  elseif S.sel > #S.list then
    S.sel = #S.list
  end
end

local function listTop()
  return 5
end

local function listHeight()
  -- заголовок 1, подсказка 2, кнопки 3, шапка списка 4, статус H-1, помощь H
  return math.max(1, H - 6)
end

local function clampScroll()
  local vis = listHeight()
  local maxScroll = math.max(0, #S.list - vis)
  if S.scroll > maxScroll then S.scroll = maxScroll end
  if S.scroll < 0 then S.scroll = 0 end
  if S.sel > 0 then
    if S.sel < S.scroll + 1 then S.scroll = S.sel - 1 end
    if S.sel > S.scroll + vis then S.scroll = S.sel - vis end
  end
end

local function selectedEntry()
  if S.sel < 1 or S.sel > #S.list then return nil end
  return S.list[S.sel]
end

---------------------------------------------------------------- отрисовка
local function drawConfirm()
  local boxW = math.min(W - 2, math.max(46, W - 4))
  local line
  if S.confirm.kind == "wipe" then
    line = core.confirmWipeText(S.confirm.n)
  else
    line = core.confirmDeleteText(S.confirm.path)
  end
  local wrapped = wrapText(line, boxW - 2)
  local boxH = 5 + #wrapped
  if boxH > H - 2 then boxH = H - 2 end
  local x = math.floor((W - boxW) / 2) + 1
  local y = math.floor((H - boxH) / 2) + 1
  fill(x, y, boxW, boxH, COL.box_bg, COL.fg)
  local title = (S.confirm.kind == "wipe") and " Полная очистка " or " Удаление "
  put(x, y, fit(title, boxW), COL.title_fg, COL.danger_bg)
  for i = 1, #wrapped do
    if y + i < y + boxH - 2 then
      put(x + 1, y + i, fit(wrapped[i], boxW - 2), COL.warn, COL.box_bg)
    end
  end
  put(x + 1, y + boxH - 3, fit("Это действие нельзя отменить.", boxW - 2), COL.dim, COL.box_bg)
  local yes = (S.confirm.kind == "wipe") and "Да, очистить всё" or "Да, удалить"
  local bx = x + 2
  bx = bx + btn(bx, y + boxH - 2, yes, COL.danger_bg, COL.danger_fg, { confirmYes = true }) + 2
  btn(bx, y + boxH - 2, "Отмена", COL.btn_bg, COL.btn_fg, { confirmNo = true })
end

local function draw()
  hitClear()
  fill(1, 1, W, H, COL.bg, COL.fg)

  put(1, 1, fit("  Очистка ПК  ·  cleaner  ·  пользовательские программы и файлы", W), COL.title_fg, COL.title_bg)
  put(1, 2, fit("  OpenOS, /home, /usr и сам cleaner защищены и в списке не показываются.", W), COL.dim, COL.bg)

  local x = 2
  x = x + btn(x, 3, "Удалить", COL.btn_bg, COL.btn_fg, { del = true }) + 1
  x = x + btn(x, 3, "Полная очистка", COL.danger_bg, COL.danger_fg, { wipe = true }) + 1
  x = x + btn(x, 3, "Обновить", COL.btn_bg, COL.btn_fg, { refresh = true }) + 1
  btn(x, 3, "Выход", COL.btn_bg, COL.btn_fg, { exit = true })

  local scrollX = W - 6
  btn(scrollX, 3, "▲", COL.btn_bg, COL.btn_fg, { scrollUp = true })
  btn(scrollX + 3, 3, "▼", COL.btn_bg, COL.btn_fg, { scrollDown = true })

  put(1, 4, fit("  Тип      Путь                                          Размер", W), COL.accent, COL.title_bg)

  clampScroll()
  local top = listTop()
  local vis = listHeight()
  if #S.list == 0 then
    put(2, top, fit("Пользовательских программ и файлов нет.", W - 2), COL.dim, COL.bg)
  else
    for row = 1, vis do
      local idx = S.scroll + row
      local e = S.list[idx]
      local y = top + row - 1
      if e then
        local selected = (idx == S.sel)
        local bg = selected and COL.sel_bg or COL.bg
        local fg = selected and COL.sel_fg or COL.fg
        local tag = (e.kind == "dir") and "[папка]" or "[файл] "
        local size = core.formatSize(e.size)
        local sizeW = math.max(8, ulen(size))
        local pathW = W - 2 - 8 - sizeW - 2
        if pathW < 8 then pathW = 8 end
        local line = " " .. tag .. " " .. fit(e.path, pathW) .. " " .. fit(size, sizeW)
        put(1, y, fit(line, W), fg, bg)
        hit(1, y, W, y, { row = idx })
      else
        put(1, y, fit("", W), COL.fg, COL.bg)
      end
    end
  end

  put(1, H - 1, fit(" " .. S.status, W), statusColor(), COL.bg)
  put(1, H, fit("  ↑/↓ выбор   Enter/Удалить   колесо и ▲/▼ прокрутка   Q выход", W), COL.dim, COL.title_bg)

  if S.confirm then drawConfirm() end
end

---------------------------------------------------------------- действия
local function askDeleteSelected()
  local e = selectedEntry()
  if not e then
    setStatus("Сначала выбери строку в списке.", "warn")
    return
  end
  if core.isProtectedPath(e.path) then
    setStatus("Этот путь защищён: " .. e.path, "bad")
    return
  end
  S.confirm = { kind = "one", path = e.path }
end

local function askWipe()
  refreshList()
  if #S.list == 0 then
    setStatus("Удалять нечего: пользовательских программ нет.", "warn")
    return
  end
  S.confirm = { kind = "wipe", n = #S.list }
end

local function doDeleteOne(path)
  path = core.normPath(path)
  if core.isProtectedPath(path) then
    setStatus("Этот путь защищён: " .. path, "bad")
    return
  end
  local ok, err = core.removeUserItem(path, fs)
  refreshList()
  if ok then
    setStatus("Удалено: " .. path, "ok")
  else
    setStatus("Не удалось удалить " .. path .. ": " .. tostring(err), "bad")
  end
end

local function doWipe()
  local deleted, failed = core.wipeAll(fs)
  refreshList()
  if failed and #failed > 0 then
    setStatus("Удалено: " .. tostring(deleted) .. ". Ошибки: " .. tostring(#failed) .. " — " .. tostring(failed[1]), "bad")
  else
    setStatus("Удалено: " .. tostring(deleted), "ok")
  end
end

local function closeConfirm()
  S.confirm = nil
  setStatus("Действие отменено.", "info")
end

local function moveSel(delta)
  if #S.list == 0 then return end
  S.sel = S.sel + delta
  if S.sel < 1 then S.sel = 1 end
  if S.sel > #S.list then S.sel = #S.list end
  clampScroll()
end

local function handleHit(h)
  if not h then return end
  if S.confirm then
    if h.confirmYes then
      local c = S.confirm
      S.confirm = nil
      if c.kind == "wipe" then doWipe() else doDeleteOne(c.path) end
      return
    end
    if h.confirmNo then closeConfirm(); return end
    return
  end
  if h.exit then S.running = false; return end
  if h.refresh then
    refreshList()
    setStatus("Список обновлён. Найдено: " .. tostring(#S.list), "info")
    return
  end
  if h.del then askDeleteSelected(); return end
  if h.wipe then askWipe(); return end
  if h.scrollUp then
    S.scroll = S.scroll - 1
    clampScroll()
    return
  end
  if h.scrollDown then
    S.scroll = S.scroll + 1
    clampScroll()
    return
  end
  if h.row then
    S.sel = h.row
    clampScroll()
  end
end

local function handleKey(ch, code)
  -- Q / q, Esc
  if ch == 113 or ch == 81 or code == 16 then
    if S.confirm then closeConfirm(); return end
    S.running = false
    return
  end
  if code == 1 then -- Esc
    if S.confirm then closeConfirm(); return end
    S.running = false
    return
  end
  if S.confirm then
    if code == 28 then -- Enter = подтвердить
      local c = S.confirm
      S.confirm = nil
      if c.kind == "wipe" then doWipe() else doDeleteOne(c.path) end
    end
    return
  end
  if code == 200 then moveSel(-1); return end -- вверх
  if code == 208 then moveSel(1); return end  -- вниз
  if code == 201 then -- PageUp
    moveSel(-listHeight())
    return
  end
  if code == 209 then
    moveSel(listHeight())
    return
  end
  if code == 28 then askDeleteSelected(); return end -- Enter
end

---------------------------------------------------------------- запуск
local function main()
  local ok, err = initGpu()
  if not ok then
    io.stderr:write("cleaner: " .. tostring(err) .. "\n")
    return
  end
  refreshList()
  setStatus("Найдено: " .. tostring(#S.list) .. ". Выбери строку или нажми «Полная очистка».", "info")
  draw()

  while S.running do
    local e, a, b, c, d = event.pull()
    if e == "interrupted" then
      S.running = false
    elseif e == "touch" or e == "drag" then
      handleHit(hitAt(b, c))
      if S.running then draw() end
    elseif e == "scroll" then
      if not S.confirm then
        -- d: 1 = вверх, -1 = вниз
        if d and d > 0 then S.scroll = S.scroll - 1 else S.scroll = S.scroll + 1 end
        clampScroll()
      end
      draw()
    elseif e == "key_down" then
      handleKey(b, c)
      if S.running then draw() end
    elseif e == "clipboard" then
      -- игнор
    end
  end
end

local okRun, runErr = pcall(main)
restoreScreen()
if not okRun then
  io.stderr:write("cleaner: " .. tostring(runErr) .. "\n")
end
