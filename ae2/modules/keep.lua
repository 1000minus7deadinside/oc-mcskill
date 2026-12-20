-- modules/keep.lua : поддержание уровня запасов
local L = require("ae_lib")

local M = { id = "keep", title = "Поддержание", order = 40 }

local function currentCount(S, it)
  local d = S.data[L.key(it.name, it.damage)]
  if d and d.n then return d.n end
  for _, x in ipairs(S.itemList or {}) do
    if x.name == it.name and (it.damage == nil or x.damage == it.damage) then return x.size or 0 end
  end
  return nil
end

local function ruleSrc(S)
  local src = {}
  for i, it in ipairs(S.cfg.items) do
    if (it.keep or 0) > 0 then src[#src + 1] = { rule = i, it = it } end
  end
  return src
end

local function ruleRows(S)
  return L.virtRows(ruleSrc(S), function(d)
    local it = d.it
    local n = currentCount(S, it)
    local low = n and n < it.keep
    return {
      text = "  " .. (it.label or it.name) .. "  сейчас " .. (n and L.num(n, S.cfg.fmt) or "?") ..
             "  цель " .. L.num(it.keep, S.cfg.fmt) ..
             ((it.batch or 0) > 0 and ("  пачка " .. L.num(it.batch, S.cfg.fmt)) or ""),
      color = low and S.cfg.theme.warn or S.cfg.theme.ok,
      data = d,
    }
  end)
end

local function pickSrc(S)
  local src, seen = {}, {}
  for _, it in ipairs(S.craftList or {}) do
    seen[L.key(it.name, it.damage)] = true
    src[#src + 1] = it
  end
  for _, it in ipairs(S.itemList or {}) do
    local k = L.key(it.name, it.damage)
    if not seen[k] then src[#src + 1] = it end
  end
  return L.filterList(src, S.search)
end

local function pickRows(S)
  return L.virtRows(pickSrc(S), function(it)
    return { text = "  " .. (it.label or it.name) .. "  [" .. L.idStr(it) .. "]", data = { pick = it } }
  end)
end

local function drawDialog(S, U)
  local it = S.keepPick
  local x0, y0, aw = U.area()
  U.line(S, x0, y0, aw, " Поддерживать уровень: " .. (it.label or it.name), S.cfg.theme.accent)
  U.line(S, x0, y0 + 1, aw, " Цель: " .. L.num(S.keepAmt or 0, S.cfg.fmt) ..
    "    пачка: " .. ((S.keepBatch or 0) > 0 and L.num(S.keepBatch, S.cfg.fmt) or "без лимита"), S.cfg.theme.fg)
  local x, y = x0, y0 + 3
  for _, b in ipairs({ { "+1", 1 }, { "+16", 16 }, { "+64", 64 }, { "+1.000", 1000 }, { "сброс", 0 } }) do
    x = x + U.btn(S, x, y, b[1], false, { keepInc = b[2] }) + 1
  end
  y = y + 2
  x = x0
  x = x + U.btn(S, x, y, "Пачка +64", false, { batchInc = 64 }) + 1
  x = x + U.btn(S, x, y, "Пачка 0", false, { batchInc = 0 }) + 1
  y = y + 2
  U.btn(S, x0, y, "Сохранить", false, { keepSave = true })
  U.btn(S, x0 + 14, y, "Отмена", false, { keepBack = true })
  U.line(S, x0, y + 2, aw, "Когда запас упадёт ниже цели, программа закажет крафт", S.cfg.theme.dim)
  U.line(S, x0, y + 3, aw, "с учётом резерва ЦП, лимита заказов и паузы.", S.cfg.theme.dim)
end

function M.draw(S, U)
  if S.keepPick then drawDialog(S, U); return end
  local x0, y0, aw, ah = U.area()
  local auto = S.cfg.auto.enabled and "ВКЛ" or "выкл"
  U.line(S, x0, y0, aw, " Поддержание запасов  ·  автокрафт " .. auto, S.cfg.auto.enabled and S.cfg.theme.ok or S.cfg.theme.warn)
  local x = x0
  x = x + U.btn(S, x, y0 + 1, S.keepBrowse and "Правила" or "Выбрать предмет", S.keepBrowse, { keepBrowse = true }) + 1
  U.btn(S, x, y0 + 1, S.cfg.auto.enabled and "Выключить авто" or "Включить авто", S.cfg.auto.enabled, { keepAuto = true })
  if S.keepBrowse then
    local y = U.drawSearch(S, y0 + 2, "предмет для правила")
    if not S.itemsReady then
      U.line(S, x0, y, aw, S.itemsErr or "Читаю склад МЭ…", S.cfg.theme.dim)
    else
      U.drawList(S, y, math.max(1, ah - 3), pickRows(S), S.selRow)
    end
  else
    local rows = ruleRows(S)
    if rows.n == 0 then U.line(S, x0, y0 + 3, aw, "Правил нет. Нажми «Выбрать предмет».", S.cfg.theme.dim)
    else U.drawList(S, y0 + 3, math.max(1, ah - 3), rows, S.selRow) end
  end
end

local function upsertRule(S, it, keep, batch)
  for _, r in ipairs(S.cfg.items) do
    if r.name == it.name and r.damage == it.damage then
      r.keep = keep; r.batch = batch or 0; r.label = r.label or it.label
      return
    end
  end
  S.cfg.items[#S.cfg.items + 1] = {
    name = it.name, damage = it.damage, label = it.label or it.name,
    min = 0, keep = keep, batch = batch or 0, group = "main",
  }
end

function M.onTouch(S, x, y, h)
  if not h then return end
  if h.keepBrowse then S.keepBrowse = not S.keepBrowse; S.search = ""; S.listScroll = 0; S.layoutDirty = true; return end
  if h.keepAuto then S.cfg.auto.enabled = not S.cfg.auto.enabled; S.save(); S.say("Автокрафт " .. (S.cfg.auto.enabled and "включён" or "выключен"), "ok"); return end
  if h.keepInc ~= nil then
    if h.keepInc == 0 then S.keepAmt = 0 else S.keepAmt = (S.keepAmt or 0) + h.keepInc end
    return
  end
  if h.batchInc ~= nil then
    if h.batchInc == 0 then S.keepBatch = 0 else S.keepBatch = (S.keepBatch or 0) + h.batchInc end
    return
  end
  if h.keepBack then S.keepPick = nil; S.layoutDirty = true; return end
  if h.keepSave then
    upsertRule(S, S.keepPick, math.max(0, math.floor(S.keepAmt or 0)), math.max(0, math.floor(S.keepBatch or 0)))
    if (S.keepAmt or 0) > 0 then S.cfg.auto.enabled = true end
    S.save(); S.next.poll = 0
    S.say("Правило сохранено: держать " .. L.num(S.keepAmt or 0, S.cfg.fmt), "ok")
    S.keepPick = nil; S.keepBrowse = false; S.layoutDirty = true
    return
  end
  if h.row then
    if S.keepBrowse then
      local it = pickSrc(S)[h.row]
      if it then S.keepPick = it; S.keepAmt = 1000; S.keepBatch = 0; S.layoutDirty = true end
    else
      local d = ruleSrc(S)[h.row]
      if d and d.it then
        S.popup = {
          title = d.it.label or d.it.name,
          lines = { "Цель: " .. L.num(d.it.keep, S.cfg.fmt), "Пачка: " .. tostring(d.it.batch or 0) },
          buttons = {
            { id = "edit", title = "Изменить" },
            { id = "del", title = "Удалить правило" },
            { id = "close", title = "Закрыть" },
          },
          onButton = function(S2, id)
            if id == "edit" then
              S2.popup = nil; S2.keepPick = d.it; S2.keepAmt = d.it.keep; S2.keepBatch = d.it.batch or 0; S2.layoutDirty = true
            elseif id == "del" then
              d.it.keep = 0; S2.save(); S2.popup = nil; S2.say("Правило снято", "warn"); S2.layoutDirty = true
            end
          end,
        }
      end
    end
  end
end

function M.tick(S, now)
  -- ядро само опрашивает cfg.items и запускает автокрафт
end

M.rowsOf = pickRows
M.ruleRows = ruleRows
return M
