-- modules/fluids.lua : жидкости основной МЭ
local L = require("ae_lib")

local M = { id = "fluids", title = "Жидкости", order = 20 }

local function asItem(f)
  return { name = f.name, label = f.label or f.name, fluid = true, size = f.amount or 0 }
end

local function rowsOf(S)
  local src = {}
  for _, f in ipairs(S.fluidList or {}) do src[#src + 1] = asItem(f) end
  local list = L.filterList(src, S.search)
  local rows = {}
  for _, it in ipairs(list) do
    local pin = L.findPin(S.cfg.hud.pins, it)
    rows[#rows + 1] = {
      text = (pin and "● " or "  ") .. (it.label or it.name) .. "  " .. L.num(it.size, S.cfg.fmt) .. " mB",
      color = pin and S.cfg.theme.accent or S.cfg.theme.fg,
      data = it,
    }
  end
  return rows
end

function M.draw(S, U)
  local x0, y0, aw, ah = U.area()
  U.line(S, x0, y0, aw, " Жидкости в основной МЭ  ·  видов: " .. tostring(#(S.fluidList or {})), S.cfg.theme.accent)
  local y = U.drawSearch(S, y0 + 1, "название жидкости")
  if not S.fluidList then
    U.line(S, x0, y, aw, S.fluidErr or "Жидкости ещё не прочитаны", S.cfg.theme.dim)
    return
  end
  local rows = rowsOf(S)
  if #rows == 0 then U.line(S, x0, y, aw, "Ничего не найдено", S.cfg.theme.dim); return end
  U.drawList(S, y, math.max(1, ah - 2), rows, S.selRow)
end

function M.onTouch(S, x, y, h)
  if h and h.row then
    local rows = rowsOf(S)
    local it = rows[h.row] and rows[h.row].data
    if not it then return end
    local pinned = L.findPin(S.cfg.hud.pins, it) ~= nil
    S.popup = {
      title = it.label or it.name,
      lines = { "Количество: " .. L.num(it.size, S.cfg.fmt) .. " mB", "ID: fluid:" .. it.name },
      buttons = {
        { id = "pin", title = pinned and "Открепить с очков" or "Закрепить на очках" },
        { id = "close", title = "Закрыть" },
      },
      onButton = function(S2, id)
        if id == "pin" then
          local on = L.togglePin(S2.cfg.hud.pins, it)
          S2.save(); S2.next.hud = 0
          S2.say(on and "Закреплено на очках" or "Снято с очков", "ok")
          S2.popup = nil; S2.layoutDirty = true
        end
      end,
    }
  end
end

return M
