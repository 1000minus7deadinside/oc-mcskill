-- modules/items.lua : склад предметов основной МЭ
local L = require("ae_lib")

local M = { id = "items", title = "Предметы", order = 10 }

local function srcOf(S)
  return L.filterList(S.itemList or {}, S.search)
end

local function rowsOf(S)
  local fmt = S.cfg.fmt
  local th = S.cfg.theme
  return L.virtRows(srcOf(S), function(it)
    local pin = L.findPin(S.cfg.hud.pins, it)
    return {
      text = (pin and "● " or "  ") .. (it.label or it.name) .. "  " .. L.num(it.size, fmt) ..
             (it.craft and "  [крафт]" or "") .. "  [" .. L.idStr(it) .. "]",
      color = pin and th.accent or th.fg,
      data = it,
    }
  end)
end

function M.draw(S, U)
  local x0, y0, aw, ah = U.area()
  U.line(S, x0, y0, aw, " Предметы в основной МЭ  ·  типов: " .. L.num(#(S.itemList or {}), S.cfg.fmt) ..
    (S.itemTypes and S.itemTypes > #(S.itemList or {}) and (" (показано из " .. L.num(S.itemTypes, S.cfg.fmt) .. ")") or ""), S.cfg.theme.accent)
  local y = U.drawSearch(S, y0 + 1, "название или id")
  if S.itemsErr and not S.itemsReady then
    U.line(S, x0, y, aw, tostring(S.itemsErr), S.cfg.theme.warn)
    return
  end
  if not S.itemsReady then
    U.line(S, x0, y, aw, S.me and "Читаю склад МЭ…" or "МЭ не подключена", S.cfg.theme.dim)
    return
  end
  local rows = rowsOf(S)
  if rows.n == 0 then
    U.line(S, x0, y, aw, S.me and "Ничего не найдено" or "МЭ не подключена", S.cfg.theme.dim)
    return
  end
  U.drawList(S, y, math.max(1, ah - 2), rows, S.selRow)
end

local function openItem(S, it)
  local pinned = L.findPin(S.cfg.hud.pins, it) ~= nil
  S.popup = {
    title = it.label or it.name,
    lines = {
      "Количество: " .. L.num(it.size, S.cfg.fmt) .. " " .. (S.cfg.unit or "шт."),
      "ID: " .. L.idStr(it),
      it.craft and "Есть шаблон автокрафта" or "Шаблона нет",
    },
    buttons = {
      { id = "pin", title = pinned and "Открепить с очков" or "Закрепить на очках" },
      { id = "craft", title = "Заказать крафт" },
      { id = "keep", title = "Поддерживать уровень" },
      { id = "close", title = "Закрыть" },
    },
    onButton = function(S2, id)
      if id == "pin" then
        local on = L.togglePin(S2.cfg.hud.pins, it)
        S2.save(); S2.next.hud = 0
        S2.say(on and "Закреплено на очках" or "Снято с очков", "ok")
        S2.popup = nil; S2.layoutDirty = true
      elseif id == "craft" then
        S2.popup = nil
        S2.page = "craft"; S2.craftPick = it; S2.craftAmt = 1; S2.layoutDirty = true
        if S2.needListsForPage then S2.needListsForPage("craft") end
      elseif id == "keep" then
        S2.popup = nil
        S2.page = "keep"; S2.keepPick = it; S2.keepAmt = it.size or 0; S2.layoutDirty = true
        if S2.needListsForPage then S2.needListsForPage("keep") end
      end
    end,
  }
end

function M.onTouch(S, x, y, h)
  if h and h.row then
    local src = srcOf(S)
    local it = src[h.row]
    if it then S.selRow = h.row; openItem(S, it) end
  end
end

M.rowsOf = rowsOf
return M
