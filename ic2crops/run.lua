-- run.lua : автозапуск робота IC2-кропов (его запускает /home/.shrc после «setup autorun»).
-- Запускает «crops run auto». Если программа упала с ошибкой — пишет её в /home/crops/crops.crash,
-- ждёт и запускает снова (с того же места: состояние сохраняется после каждого шага).
-- Обычный выход (СЕМЕЧКО ГОТОВО, клавиша Q, цель не выбрана) — без перезапуска.
local computer = require("computer")
local fails, lastFail = 0, 0
while true do
  local fn, err = loadfile("/home/crops/crops.lua")
  if not fn then print("Нет /home/crops/crops.lua: " .. tostring(err)); return end
  local ok, e = pcall(fn, "run", "auto")
  if ok then return end
  e = tostring(e)
  if e:find("interrupted") then print("Прервано."); return end
  if computer.uptime() - lastFail > 3600 then fails = 0 end
  fails = fails + 1
  lastFail = computer.uptime()
  local f = io.open("/home/crops/crops.crash", "a")
  if f then f:write(string.format("[%8.0f] %s\n", computer.uptime(), e)); f:close() end
  local wait = (fails > 10) and 120 or 15
  print("Сбой: " .. e)
  print("Перезапуск через " .. wait .. " с (Ctrl+Alt+C — отмена). Журнал сбоев: /home/crops/crops.crash")
  local sok, serr = pcall(os.sleep, wait)
  if not sok and tostring(serr):find("interrupted") then print("Прервано."); return end
end
