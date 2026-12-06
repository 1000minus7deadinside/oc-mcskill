-- run.lua : автоперезапуск программы после ошибки (чтобы ферма не стояла, если что-то упало)
-- Использование:  run          (= gendustry)   или   run gd_tree
-- Остановить: клавиша Q (штатно) или Ctrl+Alt+C (держать) - прерывание не перезапускается.
local computer = require("computer")
local args = { ... }
local name = args[1] or "gendustry"
local path = "/home/gd/" .. name .. ".lua"
local restarts = 0
while true do
  local ok, err = pcall(dofile, path)
  if ok then print("Программа завершилась."); return end
  err = tostring(err)
  if err:find("interrupted") then print("Остановлено пользователем."); return end
  restarts = restarts + 1
  local f = io.open("/home/gd/" .. name .. ".crash", "a")
  if f then f:write(string.format("[%d] перезапуск %d: %s\n", math.floor(computer.uptime()), restarts, err)); f:close() end
  print("ОШИБКА: " .. err)
  print("Перезапуск через 15 с (" .. restarts .. "-й раз). Ctrl+Alt+C - остановить.")
  os.sleep(15)
end
