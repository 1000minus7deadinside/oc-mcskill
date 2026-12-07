-- shop_saver.lua : заставка кассы (крупный шрифт 6x8, тень, мигание).
-- Буквы — ровно тот стиль, что утвердил владелец (WARP SKUP и остальные A-Z/0-9).
local unicode = require("unicode")
local S = {}

S.FULL = unicode.char(0x2588) -- #
S.TOP  = unicode.char(0x2580) -- ▀
S.BOT  = unicode.char(0x2584) -- ▄

-- Каждая буква: 6 строк по 8 колонок. Штрих в 2 клетки, между буквами 2 пустые колонки.
local G = {}
local function g(ch, ...)
  local rows = { ... }
  for i = 1, 6 do
    local r = rows[i] or "        "
    if #r < 8 then r = r .. string.rep(" ", 8 - #r) end
    rows[i] = r:sub(1, 8)
  end
  G[ch] = rows
end
-- утверждённые
g("W", "##    ##","##    ##","## ## ##","########","###  ###","##    ##")
g("A", " ###### ","##    ##","##    ##","########","##    ##","##    ##")
g("R", "####### ","##    ##","####### ","##  ##  ","##   ## ","##    ##")
g("P", "####### ","##    ##","####### ","##      ","##      ","##      ")
g("S", " #######","##      "," ###### ","      ##","      ##","####### ")
g("K", "##   ## ","##  ##  ","#####   ","##  ##  ","##   ## ","##    ##")
g("U", "##    ##","##    ##","##    ##","##    ##","##    ##"," ###### ")
-- остальные в том же стиле (штрих 2 клетки)
g("B", "####### ","##    ##","####### ","##    ##","##    ##","####### ")
g("C", " ###### ","##    ##","##      ","##      ","##    ##"," ###### ")
g("D", "######  ","##    ##","##    ##","##    ##","##    ##","######  ")
g("E", "########","##      ","####### ","##      ","##      ","########")
g("F", "########","##      ","####### ","##      ","##      ","##      ")
g("G", " ###### ","##      ","##      ","##  ####","##    ##"," ###### ")
g("H", "##    ##","##    ##","########","##    ##","##    ##","##    ##")
g("I", "########","  ####  ","  ####  ","  ####  ","  ####  ","########")
g("J", "      ##","      ##","      ##","##    ##","##    ##"," ###### ")
g("L", "##      ","##      ","##      ","##      ","##      ","########")
g("M", "##    ##","###  ###","########","## ## ##","##    ##","##    ##")
g("N", "##    ##","###   ##","####  ##","## ## ##","##  ####","##   ###")
g("O", " ###### ","##    ##","##    ##","##    ##","##    ##"," ###### ")
g("Q", " ###### ","##    ##","##    ##","##    ##","##  ####"," #######")
g("T", "########","  ####  ","  ####  ","  ####  ","  ####  ","  ####  ")
g("V", "##    ##","##    ##","##    ##","##    ##"," ##  ## ","  ####  ")
g("X", "##    ##"," ##  ## ","  ####  ","  ####  "," ##  ## ","##    ##")
g("Y", "##    ##","##    ##"," ###### ","  ####  ","  ####  ","  ####  ")
g("Z", "########","    ####","   #### ","  ####  "," ####   ","########")
g("0", " ###### ","##    ##","##    ##","##    ##","##    ##"," ###### ")
g("1", "  ####  "," ####   ","   ##   ","   ##   ","   ##   ","########")
g("2", " ###### ","##    ##","    ####","  ####  "," ####   ","########")
g("3", "####### ","      ##"," ###### ","      ##","##    ##"," ###### ")
g("4", "##    ##","##    ##","##    ##","########","      ##","      ##")
g("5", "########","##      ","####### ","      ##","      ##","####### ")
g("6", " ###### ","##      ","####### ","##    ##","##    ##"," ###### ")
g("7", "########","    ####","   #### ","  ####  "," ####   ","####    ")
g("8", " ###### ","##    ##"," ###### ","##    ##","##    ##"," ###### ")
g("9", " ###### ","##    ##","##    ##"," #######","      ##"," ###### ")
g(" ", "        ","        ","        ","        ","        ","        ")
S.GLYPHS = G

function S.defaults()
  return { on = true, text = "WARP SKUP", blink = true, fill = 0x9933FF, shadow = 0xFFFFFF, period = 1 }
end

local function isOn(ch)
  return ch == "#" or ch == "#" or (type(ch) == "string" and ch:byte() == 226)
end

-- нормализация: только A-Z, 0-9 и пробел, верхний регистр, не длиннее 24
function S.normalize(text)
  text = tostring(text or "WARP SKUP")
  local out = {}
  for i = 1, #text do
    local c = text:sub(i, i)
    if c:match("%a") then out[#out + 1] = c:upper()
    elseif c:match("[%d ]") then out[#out + 1] = c end
    if #out >= 24 then break end
  end
  local s = table.concat(out)
  if s:match("^%s*$") then s = "WARP SKUP" end
  return s
end

-- ширина строки в клетках шрифта (8 на букву + 2 между)
function S.lineWidth(s)
  local n = #s
  if n <= 0 then return 0 end
  return n * 8 + math.max(0, n - 1) * 2
end

-- разбить на строки: если есть пробелы — по словам (WARP SKUP → две строки);
-- одно слово, если не влезает в ширину экрана даже в масштабе 1 — режем по буквам.
function S.splitLines(text, maxCells)
  text = S.normalize(text)
  maxCells = maxCells or 80
  if text:find(" ", 1, true) then
    local lines = {}
    for w in text:gmatch("%S+") do lines[#lines + 1] = w end
    return lines
  end
  if S.lineWidth(text) <= maxCells then return { text } end
  -- режем по буквам, стараясь заполнить строку
  local lines, cur = {}, ""
  for i = 1, #text do
    local ch = text:sub(i, i)
    local trial = cur .. ch
    if S.lineWidth(trial) <= maxCells then cur = trial
    else
      if cur ~= "" then lines[#lines + 1] = cur end
      cur = ch
    end
  end
  if cur ~= "" then lines[#lines + 1] = cur end
  return lines
end

-- немасштабированная карта: 1 = заливка, 2 = только тень, 0 = пусто. Тень со смещением +1,+1.
function S.bitmap(text)
  local lines = S.splitLines(text, 80)
  local gapX, gapY = 2, 2
  local widths = {}
  local maxW = 0
  for i, s in ipairs(lines) do
    widths[i] = S.lineWidth(s)
    if widths[i] > maxW then maxW = widths[i] end
  end
  local bh = #lines * 6 + math.max(0, #lines - 1) * gapY
  local bw = maxW
  -- сетка заливки
  local fill = {}
  for y = 1, bh do fill[y] = {} end
  local y0 = 0
  for li, s in ipairs(lines) do
    local x0 = math.floor((maxW - widths[li]) / 2)
    local x = x0
    for i = 1, #s do
      local rows = G[s:sub(i, i)] or G[" "]
      for r = 1, 6 do
        local row = rows[r]
        for c = 1, 8 do
          local ch = row:sub(c, c)
          if ch ~= " " then
            fill[y0 + r][x + c] = 1
          end
        end
      end
      x = x + 8
      if i < #s then x = x + gapX end
    end
    y0 = y0 + 6
    if li < #lines then y0 = y0 + gapY end
  end
  -- тень + холст на 1 клетку больше
  local W, H = bw + 1, bh + 1
  local grid = {}
  for y = 1, H do
    grid[y] = {}
    for x = 1, W do grid[y][x] = 0 end
  end
  for y = 1, bh do
    for x, v in pairs(fill[y]) do
      if v == 1 then
        local sx, sy = x + 1, y + 1
        if sx <= W and sy <= H and grid[sy][sx] ~= 1 then grid[sy][sx] = 2 end
      end
    end
  end
  for y = 1, bh do
    for x, v in pairs(fill[y]) do
      if v == 1 then grid[y][x] = 1 end
    end
  end
  return { grid = grid, w = W, h = H, lines = lines, bw = bw, bh = bh }
end

function S.fit(bw, bh, sw, sh)
  sw = math.max(8, tonumber(sw) or 80)
  sh = math.max(6, tonumber(sh) or 25)
  local sx = math.max(1, math.floor(sw / bw))
  -- вертикаль в полустроках (▀▄), чтобы заставка лучше заполняла 80×25
  local hy = math.max(1, math.floor((sh * 2) / bh))
  return sx, hy
end

local function kindAt(bm, x, y)
  if y < 1 or y > bm.h or x < 1 or x > bm.w then return 0 end
  return bm.grid[y][x] or 0
end

-- масштабировать в экранные клетки: каждая клетка шрифта = sx колонок × hy полустрок
-- вернуть список групп прогонов { {ch, top, bot, runs={{x,y,w},...}}, ... }
function S.runs(bm, sw, sh)
  local sx, hy = S.fit(bm.w, bm.h, sw, sh)
  local pw, ph = bm.w * sx, bm.h * hy -- ph в полустроках
  local ox = math.max(0, math.floor((sw - pw) / 2))
  local oy_half = math.max(0, math.floor((sh * 2 - ph) / 2))
  -- экранная карта полустрок: 0/1/2, индексы 1..sh*2, 1..sw
  local half = {}
  for y = 1, sh * 2 do half[y] = {} end
  for fy = 1, bm.h do
    for fx = 1, bm.w do
      local k = kindAt(bm, fx, fy)
      if k ~= 0 then
        for dy = 0, hy - 1 do
          local hyy = oy_half + (fy - 1) * hy + dy + 1
          if hyy >= 1 and hyy <= sh * 2 then
            for dx = 0, sx - 1 do
              local xx = ox + (fx - 1) * sx + dx + 1
              if xx >= 1 and xx <= sw then half[hyy][xx] = k end
            end
          end
        end
      end
    end
  end
  -- собрать горизонтальные прогоны по экранным строкам
  local groups = {} -- key -> { ch, top, bot, runs }
  local function key(ch, top, bot) return ch .. ":" .. top .. ":" .. bot end
  for y = 1, sh do
    local topRow, botRow = half[y * 2 - 1] or {}, half[y * 2] or {}
    local x = 1
    while x <= sw do
      local top, bot = topRow[x] or 0, botRow[x] or 0
      if top == 0 and bot == 0 then x = x + 1
      else
        local x0 = x
        x = x + 1
        while x <= sw and (topRow[x] or 0) == top and (botRow[x] or 0) == bot do x = x + 1 end
        local ch
        if top == bot then ch = S.FULL
        elseif bot == 0 then ch = S.TOP
        elseif top == 0 then ch = S.BOT
        else ch = S.TOP end -- две разных: ▀ fg=top bg=bot
        local k = key(ch, top, bot)
        local g = groups[k]
        if not g then g = { ch = ch, top = top, bot = bot, runs = {} }; groups[k] = g end
        g.runs[#g.runs + 1] = { x = x0, y = y, w = x - x0 }
      end
    end
  end
  local list = {}
  for _, g in pairs(groups) do list[#list + 1] = g end
  return { groups = list, sx = sx, hy = hy, ox = ox, oy = math.floor(oy_half / 2), pw = pw, ph = math.ceil(ph / 2) }
end

local function colorsFor(fill, shadow, bg, top, bot)
  bg = bg or 0x000000
  local function c(k)
    if k == 1 then return fill elseif k == 2 then return shadow else return bg end
  end
  return c(top), c(bot)
end

local function gpuDepth(gpu)
  if gpu.getDepth then
    local ok, d = pcall(gpu.getDepth)
    if ok and tonumber(d) then return tonumber(d) end
  end
  return 8
end

local function paintGroups(gpu, groups, fill, shadow, bg)
  bg = bg or 0x000000
  for _, g in ipairs(groups) do
    local fg, bgc
    if g.ch == S.FULL then
      fg = (g.top == 1) and fill or shadow
      bgc = bg
    elseif g.ch == S.BOT then
      fg = (g.bot == 1) and fill or shadow
      bgc = bg
    else -- ▀
      fg, bgc = colorsFor(fill, shadow, bg, g.top, g.bot)
    end
    pcall(gpu.setForeground, fg)
    pcall(gpu.setBackground, bgc)
    for _, r in ipairs(g.runs) do
      pcall(gpu.fill, r.x, r.y, r.w, 1, g.ch)
    end
  end
end

function S.prepare(gpu, sw, sh, text)
  sw = sw or 80; sh = sh or 25
  text = S.normalize(text or "WARP SKUP")
  local bm = S.bitmap(text)
  local built = S.runs(bm, sw, sh)
  local st = {
    text = text, bm = bm, groups = built.groups, sx = built.sx, hy = built.hy,
    sw = sw, sh = sh, pal = nil, depth = gpu and gpuDepth(gpu) or 8
  }
  return st
end

function S.paint(st, gpu, fill, shadow, bg)
  if not st or not gpu then return end
  fill = fill or 0x9933FF
  shadow = shadow or 0xFFFFFF
  bg = bg or 0x000000
  pcall(gpu.setBackground, bg)
  pcall(gpu.fill, 1, 1, st.sw, st.sh, " ")
  -- на 4-битном GPU стараемся занять палитру и потом только менять слоты
  st.depth = gpuDepth(gpu)
  if st.depth and st.depth <= 4 and gpu.setPaletteColor and gpu.getPaletteColor then
    st.pal = st.pal or {}
    for i = 0, 15 do
      local ok, c = pcall(gpu.getPaletteColor, i)
      if ok then st.pal[i] = c end
    end
    pcall(gpu.setPaletteColor, 0, bg)
    pcall(gpu.setPaletteColor, 1, fill)
    pcall(gpu.setPaletteColor, 2, shadow)
    -- рисуем ближайшими к этим значениям (после записи палитры это будут слоты 0/1/2)
    paintGroups(gpu, st.groups, fill, shadow, bg)
    st.usePal = true
  else
    st.usePal = false
    paintGroups(gpu, st.groups, fill, shadow, bg)
  end
  st.fill, st.shadow, st.bg = fill, shadow, bg
end

-- дешёвое перекрашивание: на T2 — две смены палитры, на T3 — только прогоны (без очистки экрана)
function S.recolor(st, gpu, fill, shadow, bg)
  if not st or not gpu then return end
  fill = fill or st.fill or 0x9933FF
  shadow = shadow or st.shadow or 0xFFFFFF
  bg = bg or st.bg or 0x000000
  if st.usePal and gpu.setPaletteColor then
    pcall(gpu.setPaletteColor, 1, fill)
    pcall(gpu.setPaletteColor, 2, shadow)
    if bg then pcall(gpu.setPaletteColor, 0, bg) end
  else
    paintGroups(gpu, st.groups, fill, shadow, bg)
  end
  st.fill, st.shadow, st.bg = fill, shadow, bg
end

function S.release(st, gpu)
  if not st then return end
  if st.usePal and st.pal and gpu and gpu.setPaletteColor then
    for i, c in pairs(st.pal) do pcall(gpu.setPaletteColor, i, c) end
  end
  st.usePal = false
end

-- проверка утверждённых глифов (для тестов)
function S.glyph(ch)
  return G[S.normalize(ch):sub(1, 1)]
end

return S
