-- modules/books.lua : оповещения о чародейских книгах из МЭ рыболовов
local L = require("ae_lib")
local Books = require("ae_books")

local M = { id = "books", title = "Книги", order = 60 }

local FILTERS = {
  { id = "clean", title = "Только чистые (1 чар)" },
  { id = "dirty", title = "Только грязные (2+ чара)" },
  { id = "any", title = "Любые" },
}

function M.draw(S, U)
  local x0, y0, aw, ah = U.area()
  local th = S.cfg.theme
  local bcfg = S.cfg.books
  U.line(S, x0, y0, aw, " МЭ рыболовов — чародейские книги (только оповещения)", th.accent)
  local addr = S.cfg.fisher_address
  U.line(S, x0, y0 + 1, aw, " Сеть: " .. (addr and (addr:sub(1, 13) .. "…") or "не назначена — открой Настройки"), addr and th.ok or th.warn)
  local diag = S.bookDiag or {}
  if diag.err then U.line(S, x0, y0 + 2, aw, " " .. tostring(diag.err), th.bad)
  elseif (diag.hidden or 0) > 0 and (diag.withNbt or 0) == 0 then
    U.line(S, x0, y0 + 2, aw, " Сервер скрыл NBT книг в getItemsInNetwork — чары не видны (" .. tostring(diag.hidden) .. " шт.)", th.warn)
  else
    U.line(S, x0, y0 + 2, aw, " Книг: " .. tostring(diag.total or 0) .. ", с NBT: " .. tostring(diag.withNbt or 0) ..
      ((diag.hidden or 0) > 0 and (", скрыто NBT: " .. diag.hidden) or ""), th.fg)
  end
  local x = x0
  for _, f in ipairs(FILTERS) do
    x = x + U.btn(S, x, y0 + 3, f.title, bcfg.filter == f.id, { bookFilter = f.id }) + 1
    if x > x0 + aw - 10 then x = x0 end
  end
  U.line(S, x0, y0 + 5, aw, " Отметь зачарования (касание включает/выключает):", th.info)
  local cat = Books.catalog(bcfg.custom)
  local y = y0 + 6
  local colw = math.max(24, math.floor(aw / ((aw >= 100) and 3 or 2)))
  for i, e in ipairs(cat) do
    local col = (i - 1) % math.floor(aw / colw)
    local row = math.floor((i - 1) / math.floor(aw / colw))
    local xx = x0 + col * colw
    local yy = y + row
    if yy < y0 + ah - 4 then
      local on = bcfg.selected[e.id] or bcfg.selected[tostring(e.id)]
      local mark = on and "[x] " or "[ ] "
      U.line(S, xx, yy, colw, mark .. e.ru, on and th.ok or th.fg, on and th.btn_bg or th.bg)
      U.hit(xx, yy, xx + colw - 1, yy, { ench = e.id })
    end
  end
  local rowsN = math.ceil(#cat / math.max(1, math.floor(aw / colw)))
  local ly = y + rowsN + 1
  if ly < y0 + ah then
    U.btn(S, x0, ly, "Своё зачарование", false, { bookCustom = true })
    ly = ly + 1
  end
  if ly < y0 + ah then U.line(S, x0, ly, aw, " Совпадения сейчас:", th.info); ly = ly + 1 end
  for _, b in ipairs(S.books or {}) do
    if ly >= y0 + ah then break end
    U.line(S, x0, ly, aw, " " .. Books.describe(b, bcfg.custom) .. " ×" .. L.num(b.size, S.cfg.fmt), th.accent)
    ly = ly + 1
  end
end

function M.onTouch(S, x, y, h)
  if not h then return end
  if h.bookFilter then S.cfg.books.filter = h.bookFilter; S.save(); S.bookPrev = {}; S.booksReady = false; return end
  if h.ench then
    local sel = S.cfg.books.selected
    local id = h.ench
    if sel[id] or sel[tostring(id)] then sel[id] = nil; sel[tostring(id)] = nil
    else sel[id] = true end
    S.save(); S.bookPrev = {}; S.booksReady = false
    return
  end
  if h.bookCustom then
    S.popup = {
      title = "Своё зачарование",
      lines = { "Введи внизу: id английское_имя русское_имя", "Пример: 100 MyEnchant МойЧар", "Потом Enter." },
      buttons = { { id = "close", title = "Закрыть" } },
    }
    S.focus = "bookcustom"; S.input = ""
  end
end

function M.onKey(S, ch, code)
  if S.focus ~= "bookcustom" then return end
  local unicode = require("unicode")
  if code == 14 then S.input = L.usub(S.input, 1, L.ulen(S.input) - 1)
  elseif code == 28 then
    local a = L.split(S.input or "")
    local id = tonumber(a[1])
    if id then
      S.cfg.books.custom[#S.cfg.books.custom + 1] = { id = id, en = a[2] or ("id" .. id), ru = table.concat(a, " ", 3) }
      if S.cfg.books.custom[#S.cfg.books.custom].ru == "" then S.cfg.books.custom[#S.cfg.books.custom].ru = a[2] or ("Чар " .. id) end
      S.cfg.books.selected[id] = true
      S.save(); S.say("Добавлено зачарование #" .. id, "ok")
    else S.say("Нужен числовой id", "bad") end
    S.focus = nil; S.input = ""; S.popup = nil; S.layoutDirty = true
  elseif code == 1 then S.focus = nil; S.popup = nil
  elseif ch and ch >= 32 then S.input = (S.input or "") .. unicode.char(ch) end
  return true
end

return M
