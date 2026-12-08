-- run.lua : автозапуск робота MAX (IC2 3x3) (его запускает /home/.shrc после «setup autorun»).
-- Запускает «max run». Если программа упала с ошибкой — пишет её в /home/max/max.crash,
-- ждёт и запускает снова (с того же места: состояние сохраняется после каждого шага).
-- Обычный выход (СЕМЕЧКО ГОТОВО, клавиша Q, цель не выбрана) — без перезапуска.
local computer = require("computer")
local fails, lastFail = 0, 0
while true do
  local fn, err = loadfile("/home/max/max.lua")
  if not fn then print("Нет /home/max/max.lua: " .. tostring(err)); return end
  local ok, e = pcall(fn, "run", "auto")
  if ok then return end
  e = tostring(e)
  if e:find("interrupted") then print("Прервано."); return end
  if computer.uptime() - lastFail > 3600 then fails = 0 end
  fails = fails + 1
  lastFail = computer.uptime()
  local f = io.open("/home/max/max.crash", "a")
  if f then f:write(string.format("[%8.0f] %s\n", computer.uptime(), e)); f:close() end
  local wait = (fails > 10) and 120 or 15
  print("Сбой: " .. e)
  print("Перезапуск через " .. wait .. " с (Ctrl+Alt+C — отмена). Журнал сбоев: /home/max/max.crash")
  local sok, serr = pcall(os.sleep, wait)
  if not sok and tostring(serr):find("interrupted") then print("Прервано."); return end
end
