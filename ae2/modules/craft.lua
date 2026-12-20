-- modules/craft.lua : заказ автокрафта
local L = require("ae_lib")

local M = { id = "craft", title = "Крафт", order = 30 }

local function srcOf(S)
  return L.filterList(S.craftList or {}, S.search)
end

local function countOf(S, it)
  local idx = S.itemSizes
  if idx then
    local n = idx[L.key(it.name, it.damage)]
    if n then return n end
    if it.damage == nil then
      local sum = 0
      for _, x in ipairs(S.itemList or {}) do
        if x.name == it.name then sum = sum + (x.size or 0) end
      end
      return sum
    end
    return 0
  end
  local n = 0
  for _, x in ipairs(S.itemList or {}) do
    if x.name == it.name and (it.damage == nil or x.damage == it.damage) then n = n + (x.size or 0) end
  end
  return n
end

local function rowsOf(S)
  return L.virtRows(srcOf(S), function(it)
    local n = countOf(S, it)
    return {
      text = "  " .. (it.label or it.name) .. "  сейчас " .. L.num(n, S.cfg.fmt) .. "  [" .. L.idStr(it) .. "]",
      data = it,
    }
  end)
end

local function drawOrder(S, U)
  local it = S.craftPick
  local x0, y0, aw, ah = U.area()
  U.line(S, x0, y0, aw, " Заказ крафта: " .. (it.label or it.name), S.cfg.theme.accent)
  U.line(S, x0, y0 + 1, aw, " Количество: " .. L.num(S.craftAmt or 1, S.cfg.fmt), S.cfg.theme.fg)
  local y = y0 + 3
  local x = x0
  local incs = { { "+1", 1 }, { "+16", 16 }, { "+64", 64 }, { "+1.000", 1000 }, { "сброс", 0 } }
  for _, b in ipairs(incs) do
    local n = U.btn(S, x, y, b[1], false, { craftInc = b[2] })
    x = x + n + 1
  end
  y = y + 2
  U.btn(S, x0, y, "Ввести число", S.focus == "craftamt", { craftType = true })
  U.btn(S, x0 + 16, y, "Заказать", false, { craftGo = true })
  U.btn(S, x0 + 28, y, "Назад", false, { craftBack = true })
  y = y + 2
  U.line(S, x0, y, aw, " Процессоры крафта:", S.cfg.theme.info)
  y = y + 1
  if not S.cpus then U.line(S, x0, y, aw, S.cpuErr or "нет данных", S.cfg.theme.dim); return end
  for _, c in ipairs(S.cpus) do
    if y >= y0 + ah then break end
    local ci = S.cpuInfo[c.i] or {}
    local t = (c.busy and "■ " or "□ ") .. c.name .. "  " .. (c.busy and ("занят " .. (ci.what or "")) or "свободен")
    U.line(S, x0, y, aw, t, c.busy and (ci.stuck and S.cfg.theme.bad or S.cfg.theme.warn) or S.cfg.theme.ok)
    y = y + 1
  end
end

function M.draw(S, U)
  if S.craftPick then drawOrder(S, U); return end
  local x0, y0, aw, ah = U.area()
  U.line(S, x0, y0, aw, " Шаблоны автокрафта  ·  " .. tostring(#(S.craftList or {})), S.cfg.theme.accent)
  local y = U.drawSearch(S, y0 + 1, "что скрафтить")
  if S.craftErr and not S.craftReady then
    U.line(S, x0, y, aw, tostring(S.craftErr), S.cfg.theme.warn)
    return
  end
  if not S.craftReady then
    U.line(S, x0, y, aw, "Читаю шаблоны автокрафта…", S.cfg.theme.dim)
    return
  end
  local rows = rowsOf(S)
  if rows.n == 0 then U.line(S, x0, y, aw, "Нет шаблонов или сеть пуста", S.cfg.theme.dim); return end
  U.drawList(S, y, math.max(1, ah - 2), rows, S.selRow)
end

function M.onTouch(S, x, y, h)
  if not h then return end
  if h.craftInc ~= nil then
    if h.craftInc == 0 then S.craftAmt = 1 else S.craftAmt = (S.craftAmt or 1) + h.craftInc end
    return
  end
  if h.craftType then S.focus = "craftamt"; S.input = tostring(S.craftAmt or 1); return end
  if h.craftBack then S.craftPick = nil; S.layoutDirty = true; return end
  if h.craftGo then
    local j, err = S.startCraft(S.craftPick, S.craftAmt or 1, "user")
    if j then S.say("Заказ #" .. j.id .. " отправлен", "ok"); S.craftPick = nil; S.layoutDirty = true
    else S.say(tostring(err), "bad") end
    return
  end
  if h.row and not S.craftPick then
    local it = srcOf(S)[h.row]
    if it then S.craftPick = it; S.craftAmt = 1; S.layoutDirty = true end
  end
end

function M.onKey(S, ch, code)
  if S.focus == "craftamt" then
    local unicode = require("unicode")
    if code == 14 then S.input = L.usub(S.input, 1, L.ulen(S.input) - 1)
    elseif code == 28 then
      local n = tonumber((S.input or ""):gsub("%.", ""))
      if n and n >= 1 then S.craftAmt = math.floor(n) end
      S.focus = nil; S.input = ""
    elseif ch and ch >= 48 and ch <= 57 then S.input = (S.input or "") .. unicode.char(ch)
    elseif ch == 46 then -- точка как разделитель, игнорируем при разборе
      S.input = (S.input or "") .. "."
    end
    return true
  end
end

M.rowsOf = rowsOf
return M
