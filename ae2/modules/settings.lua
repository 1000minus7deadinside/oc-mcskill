-- modules/settings.lua : назначение сетей МЭ, тревога энергии, модули
local L = require("ae_lib")

local M = { id = "settings", title = "Настройки", order = 80 }

function M.draw(S, U)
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
    if y >= y0 + ah - 8 then break end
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
  end
end

return M
