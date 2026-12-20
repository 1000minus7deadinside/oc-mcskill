-- Кэш экрана: все 8 карточек главного меню остаются видимыми, холостой кадр = 0 вызовов GPU.
local ROOT = arg[1] or "ae2"

local utf8_len = function(s)
  s = tostring(s or ""); local n, i = 0, 1
  while i <= #s do
    local c = s:byte(i)
    i = i + ((c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1); n = n + 1
  end
  return n
end
local function utf8_sub(s, i, j)
  s = tostring(s or "")
  i = i or 1; j = j or utf8_len(s)
  local pos, idx, startb, endb = 1, 1, nil, #s
  while pos <= #s do
    if idx == i then startb = pos end
    local c = s:byte(pos)
    local step = (c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1
    if idx == j then endb = pos + step - 1; break end
    pos = pos + step; idx = idx + 1
  end
  if not startb then return "" end
  return s:sub(startb, endb)
end

package.preload["unicode"] = function()
  return { len = utf8_len, sub = utf8_sub, lower = function(s) return tostring(s):lower() end, char = string.char }
end
package.preload["filesystem"] = function()
  return {
    exists = function() return false end, isDirectory = function() return false end,
    makeDirectory = function() return true end, remove = function() return true end,
    rename = function() return true end, size = function() return 0 end,
    lastModified = function() return 0 end, list = function() return function() return nil end end,
  }
end
package.preload["computer"] = function()
  return {
    uptime = function() return 10 end, freeMemory = function() return 2e6 end,
    totalMemory = function() return 2e6 end, beep = function() end,
  }
end

local W, H = 160, 50
local cells = {}
local gpuCalls = 0
local function ensure(y)
  cells[y] = cells[y] or {}
  return cells[y]
end
local gpu = {
  getScreen = function() return "scr" end,
  bind = function() end,
  getResolution = function() return W, H end,
  maxResolution = function() return W, H end,
  setResolution = function() return W, H end,
  getDepth = function() return 8 end,
  setBackground = function() gpuCalls = gpuCalls + 1 end,
  setForeground = function() gpuCalls = gpuCalls + 1 end,
  fill = function(x, y, w, h, ch)
    gpuCalls = gpuCalls + 1
    for yy = y, y + h - 1 do
      local row = ensure(yy)
      for xx = x, x + w - 1 do row[xx] = ch or " " end
    end
  end,
  set = function(x, y, s)
    gpuCalls = gpuCalls + 1
    local row = ensure(y)
    local n = utf8_len(s)
    for k = 1, n do
      row[x + k - 1] = utf8_sub(s, k, k)
    end
  end,
}
package.preload["component"] = function()
  return {
    getPrimary = function() return gpu end,
    list = function() return function() return "gpu" end end,
    proxy = function() return gpu end,
    type = function() return "screen" end,
    methods = function() return {} end,
    invoke = function() end,
  }
end

package.path = ROOT .. "/?.lua;" .. package.path
local L = require("ae_lib")
package.preload["ae_lib"] = function() return L end
local U = require("ae_ui")
local cfg = dofile(ROOT .. "/ae_cfg.lua")
local S = { cfg = cfg, page = "home", me = true, msg = "", input = "", layoutDirty = true }

local function rowText(y)
  local row = cells[y] or {}
  local t = {}
  for x = 1, W do t[#t + 1] = row[x] or " " end
  return table.concat(t)
end
local function screenHas(txt)
  for y = 1, H do
    if rowText(y):find(txt, 1, true) then return true end
  end
  return false
end

local ok, err = U.init(S)
if not ok then io.stderr:write("init: " .. tostring(err) .. "\n"); os.exit(1) end
U.draw(S)
local titles = { "Предметы", "Жидкости", "Крафт", "Поддержание", "Статус", "Книги", "Роботы", "Настройки" }
-- Навбар тоже содержит эти слова, поэтому проверяем ряды карточек (y=5 и y=9 при 160x50).
local cardsOk = true
local cardBlob = rowText(5) .. rowText(6) .. rowText(9) .. rowText(10)
for _, t in ipairs({ "Предметы", "Жидкости", "Крафт", "Поддержание", "Статус", "Книги", "Роботы", "Настройки" }) do
  if not cardBlob:find(t, 1, true) then cardsOk = false end
end

-- повторные кадры, как nextDraw раз в секунду
for _ = 1, 5 do U.draw(S) end
local cardsAfter = true
cardBlob = rowText(5) .. rowText(6) .. rowText(9) .. rowText(10)
for _, t in ipairs({ "Предметы", "Жидкости", "Крафт", "Поддержание", "Статус", "Книги", "Роботы", "Настройки" }) do
  if not cardBlob:find(t, 1, true) then cardsAfter = false end
end

gpuCalls = 0
U.draw(S)
local idle = gpuCalls

local f = io.open("/tmp/ae2_ui_probe.txt", "w")
f:write(string.format("cardsOk=%s\ncardsAfter=%s\nidle=%d\n", tostring(cardsOk), tostring(cardsAfter), idle))
f:close()
if not cardsOk or not cardsAfter then os.exit(2) end
if idle ~= 0 then os.exit(3) end
