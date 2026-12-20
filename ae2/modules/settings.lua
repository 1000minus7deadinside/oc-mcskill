-- modules/settings.lua : назначение сетей МЭ, тревога энергии, модули, удаление программ
local L = require("ae_lib")

local M = { id = "settings", title = "Настройки", order = 80 }

local function refreshUninst(S)
  S.uninstList = L.listUserPrograms(S.uninstFs)
  S.uninstReady = true
end

local function askDelete(S, entry)
  if not entry or not entry.path then return end
  if L.isProtectedPath(entry.path) then
    S.say("Этот путь защищён: " .. entry.path, "bad")
    return
  end
  S.popup = {
    title = "Удаление программы",
    lines = { L.uninstConfirmText(entry.path) },
    buttons = {
      { id = "uninstYes", title = "Да, удалить" },
      { id = "uninstNo", title = "Отмена" },
    },
    onButton = function(S2, id)
      if id == "uninstNo" or id == "close" then
        S2.popup = nil; S2.layoutDirty = true
        S2.say("Удаление отменено", "info")
        return
      end
      if id ~= "uninstYes" then return end
      S2.popup = nil; S2.layoutDirty = true
      local path = entry.path
      if L.isProtectedPath(path) then
        S2.say("Этот путь защищён: " .. path, "bad")
        return
      end
      local ok, err = L.removeUserProgram(path, S2.uninstFs)
      refreshUninst(S2)
      if ok then S2.say("Удалено: " .. path, "ok")
      else S2.say("Не удалось удалить " .. path .. ": " .. tostring(err), "bad") end
    end,
  }
  S.layoutDirty = true
end

local function drawUninst(S, U)
  local x0, y0, aw, ah = U.area()
  local th = S.cfg.theme
  U.line(S, x0, y0, aw, " Программы на ПК  ·  удаление лишнего", th.accent)
  U.line(S, x0, y0 + 1, aw, " Системные файлы OpenOS и монитор МЭ защищены и в списке не показываются.", th.dim)
  local x = x0
  x = x + U.btn(S, x, y0 + 2, "Назад", false, { uninstBack = true }) + 1
  U.btn(S, x, y0 + 2, "Обновить", false, { uninstRefresh = true })
  if not S.uninstReady then refreshUninst(S) end
  local list = S.uninstList or {}
  local y = y0 + 4
  if #list == 0 then
    U.line(S, x0, y, aw, " Пользовательских программ в /home и /usr/bin нет.", th.dim)
    return
  end
  local rows = L.virtRows(list, function(e)
    return { text = " " .. L.uninstRowText(e), color = th.fg, data = e }
  end)
  U.drawList(S, y, math.max(1, ah - 4), rows, S.selRow)
end

function M.draw(S, U)
  if S.uninstOpen then return drawUninst(S, U) end
  local x0, y0, aw, ah = U.area()
  local th = S.cfg.theme
  U.line(S, x0, y0, aw, " Настройки монитора", th.accent)
  U.line(S, x0, y0 + 1, aw, " Основная МЭ: " .. tostring(S.cfg.me_address or "авто"), th.fg)
  U.line(S, x0, y0 + 2, aw, " МЭ рыболовов: " .. tostring(S.cfg.fisher_address or "не назначена"), th.fg)
  local y = y0 + 4
  U.line(S, x0, y, aw, " Обнаруженные компоненты МЭ (коснись, затем назначь роль):", th.info); y = y + 1
  local list = L.listME()
  S._meList = list
  for i, m in ipairs(list) do
    if y >= y0 + ah - 10 then break end
    local role = ""
    if S.cfg.me_address == m.addr then role = "  [основная]" end
    if S.cfg.fisher_address == m.addr then role = role .. "  [рыболовы]" end
    local on = S.mePick == m.addr
    U.line(S, x0, y, aw, (on and "> " or "  ") .. m.kind .. "  " .. m.addr .. role, on and th.accent or th.fg, on and th.btn_bg or th.bg)
    U.hit(x0, y, x0 + aw - 1, y, { meaddr = m.addr })
    y = y + 1
  end
  y = y + 1
  local x = x0
  x = x + U.btn(S, x, y, "Основная МЭ", false, { setMain = true }) + 1
  x = x + U.btn(S, x, y, "МЭ рыболовов", false, { setFish = true }) + 1
  U.btn(S, x, y, "Сбросить роли", false, { setClear = true })
  y = y + 2
  U.btn(S, x0, y, S.cfg.alarm.power_enabled ~= false and "Тревога энергии: ВКЛ" or "Тревога энергии: выкл",
        S.cfg.alarm.power_enabled ~= false, { togPower = true })
  U.btn(S, x0 + 28, y, S.cfg.alarm.enabled and "Тревога: ВКЛ" or "Тревога: выкл", S.cfg.alarm.enabled, { togAlarm = true })
  y = y + 2
  U.btn(S, x0, y, "Сбросить тему", false, { resetTheme = true })
  U.btn(S, x0 + 18, y, "Удаление программ", false, { uninstOpen = true })
  y = y + 2
  U.line(S, x0, y, aw, " Модули в /home/ae/modules/ :", th.info); y = y + 1
  for _, m in ipairs(S.modules or {}) do
    if y >= y0 + ah then break end
    U.line(S, x0, y, aw, "  " .. m.id .. " — " .. (m.title or ""), th.fg); y = y + 1
  end
  if S.modErrs and #S.modErrs > 0 then
    for _, e in ipairs(S.modErrs) do
      if y >= y0 + ah then break end
      U.line(S, x0, y, aw, "  ошибка " .. e, th.bad); y = y + 1
    end
  end
  if y < y0 + ah then U.line(S, x0, y, aw, " Обновить модуль: команда ae_mod update <имя>  (ae_conf.lua не трогается)", th.dim) end
end

function M.onTouch(S, x, y, h)
  if not h then return end
  if S.uninstOpen then
    if h.uninstBack then
      S.uninstOpen = false; S.listScroll = 0; S.layoutDirty = true
      return
    end
    if h.uninstRefresh then
      refreshUninst(S); S.say("Список программ обновлён", "info"); return
    end
    if h.row and h.data then askDelete(S, h.data); return end
    return
  end
  if h.meaddr then S.mePick = h.meaddr; return end
  if h.setMain then
    if not S.mePick then S.say("Сначала коснись компонента", "warn"); return end
    S.cfg.me_address = S.mePick; S.me = nil; S.save(); S.next.poll = 0
    S.say("Основная МЭ назначена", "ok"); return
  end
  if h.setFish then
    if not S.mePick then S.say("Сначала коснись компонента", "warn"); return end
    S.cfg.fisher_address = S.mePick; S.fisher = nil; S.save(); S.next.books = 0
    S.say("МЭ рыболовов назначена", "ok"); return
  end
  if h.setClear then
    S.cfg.me_address = nil; S.cfg.fisher_address = nil; S.me = nil; S.fisher = nil; S.save()
    S.say("Роли сброшены, основная МЭ снова ищется сама", "warn"); return
  end
  if h.togPower then
    S.cfg.alarm.power_enabled = not (S.cfg.alarm.power_enabled ~= false)
    S.save(); S.say("Тревога энергии " .. (S.cfg.alarm.power_enabled and "включена" or "выключена"), "ok"); return
  end
  if h.togAlarm then
    S.cfg.alarm.enabled = not S.cfg.alarm.enabled; S.save()
    S.say("Тревога " .. (S.cfg.alarm.enabled and "включена" or "выключена"), "ok")
    return
  end
  if h.resetTheme then
    S.cfg.theme = L.themeV2()
    S.cfg.themeVersion = 2
    S.save(); S.layoutDirty = true
    S.say("Тема сброшена на фиолетово-белую v2", "ok")
    return
  end
  if h.uninstOpen then
    S.uninstOpen = true
    S.listScroll = 0
    S.layoutDirty = true
    refreshUninst(S)
    S.say("Выбери программу и подтверди удаление", "info")
  end
end

function M.onKey(S, ch, code)
  if S.uninstOpen and code == 1 then
    S.uninstOpen = false
    S.listScroll = 0
    S.layoutDirty = true
    return true
  end
end

return M
