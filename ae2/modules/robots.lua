-- modules/robots.lua : беспроводное управление роботами
local L = require("ae_lib")

local M = { id = "robots", title = "Роботы", order = 70 }

local PRESETS = {
  { id = "flood", title = "Флуд (0.05с)", delay = 0.05 },
  { id = "fast", title = "Быстро (0.15с)", delay = 0.15 },
  { id = "mid", title = "Средне (0.5с)", delay = 0.5 },
  { id = "slow", title = "Медленно (1.5с)", delay = 1.5 },
  { id = "vslow", title = "Очень медленно (5с)", delay = 5 },
}

local function selRobot(S)
  local list = S.robotList and S.robotList() or {}
  if S.robotSel then
    for _, r in ipairs(list) do if r.addr == S.robotSel then return r, list end end
  end
  return list[1], list
end

local function delayOf(S)
  local n = tonumber(S.robotDelay)
  if n == nil then n = tonumber(S.cfg.robots and S.cfg.robots.click_interval) end
  if n == nil then n = 0.5 end
  if n < 0 then n = 0 end
  return n
end

local function setDelay(S, n)
  n = tonumber(n)
  if n == nil then return false end
  if n < 0 then n = 0 end
  S.robotDelay = n
  S.cfg.robots = S.cfg.robots or {}
  S.cfg.robots.click_interval = n
  if S.save then S.save() end
  return true
end

local function askDir(S, r, prog)
  S.popup = {
    title = "Запуск: " .. prog,
    lines = {
      "Робот: " .. (r.name or r.addr:sub(1, 8)),
      "Задержка: " .. tostring(delayOf(S)) .. " с",
      "Выбери направление.",
    },
    buttons = {
      { id = "fwd", title = "Вперёд" },
      { id = "up", title = "Вверх" },
      { id = "down", title = "Вниз" },
      { id = "hold", title = "Зажим (удар)" },
      { id = "close", title = "Отмена" },
    },
    onButton = function(S2, id)
      if id == "close" then S2.popup = nil; return end
      local args = {
        dir = (id == "up" or id == "down") and id or "forward",
        mode = (id == "hold") and "hold" or ((prog == "click") and "use" or "single"),
        interval = delayOf(S2),
        delay = delayOf(S2),
      }
      S2.robotSend(r.addr, "cmd", { cmd = "start", prog = prog, args = args })
      S2.popup = nil
      S2.say("Команда отправлена: " .. prog .. "  " .. tostring(args.interval) .. " с", "ok")
    end,
  }
end

local function askSpeed(S, r, prog)
  local buttons = {}
  for _, p in ipairs(PRESETS) do
    buttons[#buttons + 1] = { id = p.id, title = p.title }
  end
  buttons[#buttons + 1] = { id = "custom", title = "Своя задержка" }
  buttons[#buttons + 1] = { id = "close", title = "Отмена" }
  S.popup = {
    title = "Скорость: " .. prog,
    w = 56,
    lines = {
      "Робот: " .. (r.name or r.addr:sub(1, 8)),
      "Сейчас: " .. tostring(delayOf(S)) .. " с",
      "0 или 0.05 — флуд с уступкой цикла.",
      "Своя: от 0 до 60+ секунд, например 0.05 или 10.",
    },
    buttons = buttons,
    onButton = function(S2, id)
      if id == "close" then S2.popup = nil; return end
      if id == "custom" then
        S2.popup = {
          title = "Своя задержка, сек",
          lines = { "Введи число внизу и Enter.", "Примеры: 0   0.05   0.15   1.5   10" },
          buttons = { { id = "close", title = "Отмена" } },
        }
        S2.focus = "robotdelay"
        S2.input = tostring(delayOf(S2))
        S2._robotProg = prog
        S2._robotAddr = r.addr
        return
      end
      for _, p in ipairs(PRESETS) do
        if p.id == id then setDelay(S2, p.delay); break end
      end
      askDir(S2, r, prog)
    end,
  }
end

function M.draw(S, U)
  local x0, y0, aw, ah = U.area()
  local th = S.cfg.theme
  U.line(S, x0, y0, aw, " Роботы по беспроводной сети  ·  порт " .. tostring(S.cfg.robots.port or 4720), th.accent)
  if S.robotErr then U.line(S, x0, y0 + 1, aw, " " .. S.robotErr, th.bad) end
  local r, list = selRobot(S)
  local y = y0 + 2
  U.line(S, x0, y, aw, " Найдено: " .. tostring(#list) .. "   задержка клика: " .. tostring(delayOf(S)) .. " с", th.info); y = y + 1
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
  U.line(S, x0, y, aw, " Клик/удар: сначала скорость (флуд 0.05 с … 5 с или своя), потом направление.", th.dim)
end

function M.onTouch(S, x, y, h)
  if not h then return end
  if h.robot then S.robotSel = h.robot; return end
  local r = selRobot(S)
  if not r then S.say("Нет выбранного робота", "warn"); return end
  if h.rprog then
    S._robotProg = h.rprog
    if h.rprog == "click" or h.rprog == "hit" then askSpeed(S, r, h.rprog)
    else askDir(S, r, h.rprog) end
    return
  end
  if h.rcmd == "stop" then S.robotSend(r.addr, "cmd", { cmd = "stop" }); S.say("Стоп", "warn"); return end
  if h.rcmd == "list" then S.robotSend(r.addr, "cmd", { cmd = "list" }); return end
  if h.rpush then
    local path = "/home/ae/robot/rprog/" .. h.rpush .. ".lua"
    local src = L.readFile(path)
    if not src then
      src = L.readFile("/home/ae/rprog/" .. h.rpush .. ".lua")
    end
    if not src then S.say("Нет файла программы " .. h.rpush, "bad"); return end
    S.robotSend(r.addr, "push", { name = h.rpush, data = src })
    S.say("Отправляю " .. h.rpush .. " на робота", "ok")
  end
end

function M.onKey(S, ch, code)
  if S.focus ~= "robotdelay" then return end
  local unicode = require("unicode")
  if code == 14 then S.input = L.usub(S.input or "", 1, L.ulen(S.input or "") - 1)
  elseif code == 28 then
    local n = tonumber(((S.input or ""):gsub(",", ".")))
    if n and n >= 0 then
      setDelay(S, n)
      S.focus = nil; S.input = ""; S.popup = nil
      local r = selRobot(S)
      local prog = S._robotProg or "click"
      if r then askDir(S, r, prog) end
      S.say("Задержка " .. tostring(n) .. " с", "ok")
    else
      S.say("Нужно число секунд, например 0.05", "bad")
    end
  elseif code == 1 then
    S.focus = nil; S.popup = nil; S.input = ""
  elseif ch and ((ch >= 48 and ch <= 57) or ch == 46 or ch == 44) then
    S.input = (S.input or "") .. unicode.char(ch)
  end
  return true
end

function M.tick(S, now)
  if S.robotSend and now >= (S.next.robots or 0) then
    S.next.robots = now + 5
    if S.rnet then S.rnet:send(nil, "ping", { t = now }) end
  end
end

M.PRESETS = PRESETS
M.delayOf = delayOf
return M
