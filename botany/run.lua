-- run.lua : автоперезапуск программы после ошибки (чтобы робот не стоял, если что-то упало)
-- Использование:  run breeder      или   run multiplier
-- Остановить: Ctrl+Alt+C (держать) - прерывание не перезапускается.
local computer = require("computer")
local args = { ... }
local name = args[1] or "breeder"
local path = "/home/botany/" .. name .. ".lua"
local restarts = 0
while true do
  local ok, err = pcall(dofile, path)
  if ok then print("Программа завершилась."); return end
  err = tostring(err)
  if err:find("interrupted") then print("Остановлено пользователем."); return end
  restarts = restarts + 1
  local f = io.open("/home/botany/" .. name .. ".crash", "a")
  if f then f:write(string.format("[%d] перезапуск %d: %s\n", math.floor(computer.uptime()), restarts, err)); f:close() end
  print("ОШИБКА: " .. err)
  print("Перезапуск через 15 с (" .. restarts .. "-й раз). Ctrl+Alt+C - остановить.")
  os.sleep(15)
end
