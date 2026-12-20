-- modules/robots.lua : беспроводное управление роботами
local L = require("ae_lib")

local M = { id = "robots", title = "Роботы", order = 70 }

local function selRobot(S)
  local list = S.robotList and S.robotList() or {}
  if S.robotSel then
    for _, r in ipairs(list) do if r.addr == S.robotSel then return r, list end end
  end
  return list[1], list
end

function M.draw(S, U)
  local x0, y0, aw, ah = U.area()
  local th = S.cfg.theme
  U.line(S, x0, y0, aw, " Роботы по беспроводной сети  ·  порт " .. tostring(S.cfg.robots.port or 4720), th.accent)
  if S.robotErr then U.line(S, x0, y0 + 1, aw, " " .. S.robotErr, th.bad) end
  local r, list = selRobot(S)
  local y = y0 + 2
  U.line(S, x0, y, aw, " Найдено: " .. tostring(#list), th.info); y = y + 1
  for _, rb in ipairs(list) do
    if y >= y0 + ah - 8 then break end
    local on = r and rb.addr == r.addr
    local en = rb.energy and (L.num(rb.energy, S.cfg.fmt) .. (rb.energyMax and ("/" .. L.num(rb.energyMax, S.cfg.fmt)) or "")) or "?"
    local t = (on and "> " or "  ") .. (rb.name or rb.addr:sub(1, 8)) .. "  " .. (rb.online and "на связи" or "нет связи") ..
              "  энергия " .. en .. "  слот " .. tostring(rb.slot or "?") .. "  " .. tostring(rb.prog or "-") .. " / " .. tostring(rb.state or "")
    U.line(S, x0, y, aw, t, rb.online and (on and th.accent or th.ok) or th.dim, on and th.btn_bg or th.bg)
    U.hit(x0, y, x0 + aw - 1, y, { robot = rb.addr })
    y = y + 1
  end
  if not r then
    U.line(S, x0, y + 1, aw, " Нет роботов. Поставь агент: install_robot.lua, затем agent", th.dim)
    return
  end
  y = y + 1
  U.line(S, x0, y, aw, " Программы на " .. (r.name or "роботе") .. ":", th.info); y = y + 1
  local x = x0
  for _, pn in ipairs(r.progs or { "click", "hit" }) do
    local name = type(pn) == "table" and (pn.id or pn.name) or tostring(pn)
    x = x + U.btn(S, x, y, name, r.prog == name, { rprog = name }) + 1
  end
  y = y + 2
  x = x0
  x = x + U.btn(S, x, y, "Стоп", false, { rcmd = "stop" }) + 1
  x = x + U.btn(S, x, y, "Список программ", false, { rcmd = "list" }) + 1
  U.btn(S, x, y, "Отправить click.lua", false, { rpush = "click" })
  y = y + 2
  U.line(S, x0, y, aw, " Клик: предмет в руке, ПКМ вперёд/вверх/вниз. Удар: одиночный или зажим.", th.dim)
end

function M.onTouch(S, x, y, h)
  if not h then return end
  if h.robot then S.robotSel = h.robot; return end
  local r = selRobot(S)
  if not r then S.say("Нет выбранного робота", "warn"); return end
  if h.rprog then
    S.popup = {
      title = "Запуск: " .. h.rprog,
      lines = { "Робот: " .. (r.name or r.addr:sub(1, 8)), "Направление по умолчанию: вперёд", "Для click можно сменить в следующем шаге." },
      buttons = {
        { id = "fwd", title = "Вперёд" },
        { id = "up", title = "Вверх" },
        { id = "down", title = "Вниз" },
        { id = "hold", title = "Зажим (удар)" },
        { id = "close", title = "Отмена" },
      },
      onButton = function(S2, id)
        if id == "close" then return end
        local args = { dir = (id == "up" or id == "down") and id or "forward", mode = (id == "hold") and "hold" or "single" }
        S2.robotSend(r.addr, "cmd", { cmd = "start", prog = h.rprog, args = args })
        S2.popup = nil; S2.say("Команда отправлена: " .. h.rprog, "ok")
      end,
    }
    return
  end
  if h.rcmd == "stop" then S.robotSend(r.addr, "cmd", { cmd = "stop" }); S.say("Стоп", "warn"); return end
  if h.rcmd == "list" then S.robotSend(r.addr, "cmd", { cmd = "list" }); return end
  if h.rpush then
    local path = "/home/ae/robot/rprog/" .. h.rpush .. ".lua"
    local src = L.readFile(path)
    if not src then
      -- запасной путь: файлы установщика кладёт в /home/ae/rprog
      src = L.readFile("/home/ae/rprog/" .. h.rpush .. ".lua")
    end
    if not src then S.say("Нет файла программы " .. h.rpush, "bad"); return end
    S.robotSend(r.addr, "push", { name = h.rpush, data = src })
    S.say("Отправляю " .. h.rpush .. " на робота", "ok")
  end
end

function M.tick(S, now)
  if S.robotSend and now >= (S.next.robots or 0) then
    S.next.robots = now + 5
    if S.rnet then S.rnet:send(nil, "ping", { t = now }) end
  end
end

return M
