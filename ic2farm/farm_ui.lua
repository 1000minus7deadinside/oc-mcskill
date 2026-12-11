-- cn_ui.lua : крупные кнопки и экранная клавиатура для «Пульта роботов IC2» (из shop_ui.lua магазина).
-- GPU и экран 2/3 уровня. Разрешение 80x25: на большом экране буквы крупнее.
local unicode = require("unicode")
local U = {}; U.__index = U
U.C = { bg = 0x101820, head = 0x1F4E79, text = 0xFFFFFF, dim = 0xA0A0A0, ok = 0x2E8B57, bad = 0xB22222,
        warn = 0xD4A017, btn = 0x2F5D8A, btn2 = 0x444C56, sel = 0x6A3D9A, yel = 0xFFE066, grn = 0x7CFC00 }
function U.new(gpu, w, h)
  local self = setmetatable({ gpu = gpu, hits = {} }, U)
  local mw, mh = gpu.maxResolution()
  w, h = math.min(mw or 80, w or 80), math.min(mh or 25, h or 25)
  pcall(gpu.setResolution, w, h)
  self.w, self.h = gpu.getResolution()
  self.small = self.w < 80
  return self
end
function U:len(s) return unicode.len(s) end
function U:cut(s, n) s = tostring(s); if unicode.len(s) > n then return unicode.sub(s, 1, math.max(0, n - 1)) .. "…" end return s end
function U:pad(s, n) s = self:cut(s, n); return s .. string.rep(" ", n - unicode.len(s)) end
function U:text(x, y, s, fg, bg)
  local g = self.gpu
  g.setBackground(bg or U.C.bg); g.setForeground(fg or U.C.text)
  g.set(x, y, tostring(s))
end
function U:center(y, s, fg, bg)
  s = self:cut(s, self.w)
  self:text(math.max(1, math.floor((self.w - unicode.len(s)) / 2) + 1), y, s, fg, bg)
end
function U:fill(x, y, w, h, bg) self.gpu.setBackground(bg or U.C.bg); self.gpu.fill(x, y, w, h, " ") end
function U:clear(title, right)
  self.hits = {}
  self.gen = (self.gen or 0) + 1   -- номер экрана: старые касания к новому экрану не применяются
  self:fill(1, 1, self.w, self.h, U.C.bg)
  self:fill(1, 1, self.w, 1, U.C.head)
  self:text(2, 1, self:cut(title or "", self.w - 2), U.C.text, U.C.head)
  if right then right = self:cut(right, self.w - 20); self:text(self.w - unicode.len(right), 1, right, U.C.yel, U.C.head) end
end
function U:btn(id, x, y, w, h, label, bg, fg)
  self:fill(x, y, w, h, bg or U.C.btn)
  label = self:cut(label, w - 2)
  self:text(x + math.floor((w - unicode.len(label)) / 2), y + math.floor((h - 1) / 2), label, fg or U.C.text, bg or U.C.btn)
  self.hits[#self.hits + 1] = { id = id, x = x, y = y, w = w, h = h }
end
function U:hit(x, y)
  for i = #self.hits, 1, -1 do
    local b = self.hits[i]
    if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then return b.id end
  end
end
function U:wrap(s, width)
  local out = {}
  for para in (tostring(s) .. "\n"):gmatch("([^\n]*)\n") do
    local line = ""
    -- «1 000 000» не разрываем между строками
    local prev
    repeat prev = para; para = para:gsub("(%d) (%d%d%d)", "%1\1%2") until para == prev
    for word in para:gmatch("%S+") do
      word = word:gsub("\1", " ")
      if line == "" then line = word
      elseif unicode.len(line) + 1 + unicode.len(word) <= width then line = line .. " " .. word
      else out[#out + 1] = line; line = word end
    end
    out[#out + 1] = line
  end
  return out
end
function U:para(x, y, w, s, fg, maxLines)
  local lines = self:wrap(s, w)
  for i, l in ipairs(lines) do
    if maxLines and i > maxLines then break end
    self:text(x, y + i - 1, self:cut(l, w), fg)
  end
  return #lines
end
-- нижняя полоса с кнопками: list = { {id,label,color}, ... }
function U:bar(list, y, hgt)
  hgt = hgt or 3
  y = y or (self.h - hgt + 1)
  local n = #list
  local gap = 1
  local bw = math.floor((self.w - gap * (n + 1)) / n)
  for i, b in ipairs(list) do
    self:btn(b[1], gap + (i - 1) * (bw + gap) + 1, y, bw, hgt, b[2], b[3])
  end
end
-- экранная клавиатура справа. Возвращает функцию отрисовки значения.
function U:keypad(value, x0, y0)
  local keys = { { "1", "2", "3" }, { "4", "5", "6" }, { "7", "8", "9" }, { "C", "0", "<" } }
  local bw, bh = self.small and 5 or 7, 3
  x0 = x0 or (self.w - (bw + 1) * 3)
  y0 = y0 or 4
  self:fill(x0, y0, (bw + 1) * 3 - 1, 1, 0x000000)
  self:text(x0 + 1, y0, self:cut(value == "" and "0" or value, (bw + 1) * 3 - 3), U.C.grn, 0x000000)
  for r, row in ipairs(keys) do
    for c, k in ipairs(row) do
      self:btn("k" .. k, x0 + (c - 1) * (bw + 1), y0 + 2 + (r - 1) * (bh + 1), bw, bh, k, k == "C" and U.C.bad or (k == "<" and U.C.warn or U.C.btn2))
    end
  end
  return x0
end
-- экранная текстовая клавиатура (запас, если нет физической). РУС/ENG, цифры, пробел, ⌫, ОЧИСТИТЬ, ГОТОВО.
U.KB = {
  ru = { "йцукенгшщзхъ", "фывапролджэ", "ячсмитьбюё" },
  en = { "qwertyuiop", "asdfghjkl", "zxcvbnm" },
  dig = "1234567890"
}
function U:kbHeight()
  return self.h >= 40 and 9 or 7
end
-- рисует клавиатуру внизу (над нижней полосой, если barH задан). lang = "ru"|"en"
function U:keyboard(value, lang, barH)
  barH = barH or 0
  lang = (lang == "en") and "en" or "ru"
  local kh = self:kbHeight()
  local y0 = self.h - barH - kh + 1
  self:fill(1, y0, self.w, kh, 0x1A2430)
  if value ~= nil then   -- nil: значение уже показано на экране выше
    local shown = self:cut(value == "" and "«пишите сюда»" or (value .. "█"), self.w - 4)
    self:text(2, y0, shown, value == "" and U.C.dim or U.C.grn, 0x1A2430)
  end
  local rows = { U.KB.dig, U.KB[lang][1], U.KB[lang][2], U.KB[lang][3] }
  local function rowkeys(s, y, bw)
    local n = unicode.len(s)
    local gap = 0
    local total = n * bw + (n - 1) * gap
    local x = math.max(1, math.floor((self.w - total) / 2))
    local i = 1
    while i <= n do
      local ch = unicode.sub(s, i, i)
      self:btn("c:" .. ch, x, y, bw, 1, ch, U.C.btn2)
      x = x + bw + gap
      i = i + 1
    end
  end
  local bw = (self.w >= 120) and 5 or (self.w >= 80 and 4 or 3)
  rowkeys(rows[1], y0 + 1, bw)
  bw = (self.w >= 120) and 4 or 3
  rowkeys(rows[2], y0 + 2, bw)
  rowkeys(rows[3], y0 + 3, bw)
  rowkeys(rows[4], y0 + 4, bw)
  local yb = y0 + 5
  if kh >= 8 then yb = y0 + 6 end
  local bw2 = math.floor((self.w - 8) / 6)
  self:btn("kSPC", 2, yb, bw2, 1, "ПРОБЕЛ", U.C.btn)
  self:btn("kBSP", 3 + bw2, yb, bw2, 1, "⌫", U.C.warn)
  self:btn("kCLR", 4 + 2 * bw2, yb, bw2, 1, "ОЧИСТИТЬ", U.C.bad)
  self:btn("kLANG", 5 + 3 * bw2, yb, bw2, 1, lang == "ru" and "РУС→ENG" or "ENG→РУС", U.C.sel)
  self:btn("kOK", 6 + 4 * bw2, yb, bw2, 1, "ГОТОВО", U.C.ok)
  self:btn("kHIDE", 7 + 5 * bw2, yb, bw2, 1, "ОТМЕНА", U.C.btn2)
  return y0, kh
end
-- строка поиска наверху (y=2). Кнопка КЛАВ открывает экранную клавиатуру.
function U:searchBar(q, y)
  y = y or 2
  self:fill(2, y, self.w - 16, 1, 0x000000)
  local t = (q == "" or not q) and "ПОИСК:  (начните печатать)" or ("ПОИСК: " .. q .. "█")
  self:text(3, y, self:cut(t, self.w - 20), q ~= "" and U.C.grn or U.C.dim, 0x000000)
  self:btn("kb", self.w - 14, y, 12, 1, "КЛАВ", U.C.sel)
  return y
end

return U
