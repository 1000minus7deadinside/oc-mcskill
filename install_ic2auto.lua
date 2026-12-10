-- install_ic2auto.lua
-- Установщик робота «АВТО 9x9» (IC2 Experimental: сам готовит поле 9x9, выводит культуру по цепочке скрещиваний
-- и качает гены до 23 / 31 / 0–1) для OpenComputers 1.7.10, McSkill HiTech.
-- Нужна Internet Card (только на время установки). Ставит файлы в /home/auto и команду auto.
-- Свои настройки /home/auto/auto_cfg.lua установщик без спроса не перезаписывает.
-- Другие программы (/home/crops, /home/max, /home/duo) не трогает.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2auto.lua /tmp/a.lua && /tmp/a.lua
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")

local RAW = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/"
local ATTEMPTS = 3
local CONNECT_TIMEOUT = 20
local READ_TIMEOUT = 90

local function flush()
  if io.stdout and io.stdout.flush then
    pcall(function() io.stdout:flush() end)
  end
end

local function ask(prompt)
  io.write(prompt)
  flush()
  local s = io.read()
  if s == nil then return "" end
  s = tostring(s):gsub("^%s+", ""):gsub("%s+$", "")
  return s
end

local function isYes(s)
  s = (s or ""):lower()
  return s == "y" or s == "yes" or s == "д" or s == "да"
end

local function isNo(s)
  s = (s or ""):lower()
  return s == "n" or s == "no" or s == "н" or s == "нет"
end

local function askYN(prompt)
  while true do
    local s = ask(prompt)
    if isYes(s) then return true end
    if isNo(s) then return false end
    print("Ответь y (да) или n (нет).")
  end
end

local function ensureDir(path)
  if fs.exists(path) and fs.isDirectory(path) then return true end
  local ok, err = fs.makeDirectory(path)
  if fs.exists(path) and fs.isDirectory(path) then return true end
  return false, err
end

local function appendShrc(lines)
  local path = "/home/.shrc"
  local current = ""
  if fs.exists(path) then
    local f = io.open(path, "r")
    if f then current = f:read("*a") or ""; f:close() end
  end
  local have = {}
  for line in (current .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    have[line] = true
  end
  local toAdd = {}
  for i = 1, #lines do
    if not have[lines[i]] then toAdd[#toAdd + 1] = lines[i] end
  end
  if #toAdd == 0 then
    print("Автозапуск уже прописан в /home/.shrc, ничего не меняю.")
    return true
  end
  local f, err = io.open(path, "a")
  if not f then
    print("Не удалось открыть /home/.shrc: " .. tostring(err))
    return false
  end
  if current ~= "" and not current:find("\n$") then f:write("\n") end
  for i = 1, #toAdd do
    f:write(toAdd[i] .. "\n")
  end
  f:close()
  print("Дописал в /home/.shrc:")
  for i = 1, #toAdd do print("  " .. toAdd[i]) end
  return true
end

local function movePart(tmp, dest)
  if fs.exists(dest) then pcall(fs.remove, dest) end
  local renamed = false
  if fs.rename then
    renamed = fs.rename(tmp, dest)
  end
  if not renamed then
    local a = io.open(tmp, "r")
    local b, berr = io.open(dest, "w")
    if not a or not b then
      if a then a:close() end
      if b then b:close() end
      if berr then return false, tostring(berr) end
      return false, "не удалось сохранить " .. dest
    end
    while true do
      local chunk = a:read(4096)
      if not chunk then break end
      b:write(chunk)
      os.sleep(0)
    end
    a:close()
    b:close()
    pcall(fs.remove, tmp)
    renamed = true
  end
  return renamed
end

local function normalize(data)
  if not data then return "" end
  data = data:gsub("\r\n", "\n"):gsub("\r", "\n")
  if data:sub(1, 3) == "\239\187\191" then
    data = data:sub(4)
  end
  return data
end

local function looksLikeHtmlOrMissing(data)
  if not data or data == "" then return true, "пустой ответ" end
  if data:match("^%s*404:%s*Not Found") then
    return true, "файл не найден (404)"
  end
  local head = data:sub(1, 200):lower()
  if head:find("<html", 1, true) or head:find("<!doctype", 1, true) then
    return true, "сервер вернул HTML, а не файл (проверь ссылку и интернет)"
  end
  return false
end

local function checkInternet()
  if not component.isAvailable("internet") then
    print("Нет интернет-карты.")
    print("Вставь Internet Card в корпус и перезагрузи машину командой reboot.")
    print("На сервере в конфиге OpenComputers должен быть разрешён HTTP/HTTPS.")
    return false
  end
  if not component.internet or not component.internet.request then
    print("Интернет-карта видна, но метод request недоступен.")
    print("Проверь, что на сервере в конфиге OpenComputers разрешён интернет (HTTP/HTTPS).")
    return false
  end
  return true
end

-- Скачать один файл с raw.githubusercontent.com через component.internet.request.
-- pcall + os.sleep, чтобы не повесить машину и уложиться в лимиты OC.
local function downloadOnce(url)
  local inet = component.internet
  if not inet or not inet.request then
    return nil, "у интернет-карты нет метода request"
  end
  local headers = { ["User-Agent"] = "OpenComputers-installer/1.0" }
  local handle, err = inet.request(url, nil, headers)
  if not handle then
    return nil, "нет соединения: " .. tostring(err)
  end
  if type(handle) ~= "function" and handle.finishConnect then
    local t0 = computer.uptime()
    while true do
      local ok, reason = handle.finishConnect()
      if ok then break end
      if reason then
        pcall(function() handle.close() end)
        return nil, "соединение: " .. tostring(reason)
      end
      if computer.uptime() - t0 > CONNECT_TIMEOUT then
        pcall(function() handle.close() end)
        return nil, "таймаут соединения"
      end
      os.sleep(0.1)
    end
  end

  local parts = {}
  local got = false
  local t0 = computer.uptime()
  local ok, readErr = pcall(function()
    if type(handle) == "function" then
      for chunk in handle do
        if computer.uptime() - t0 > READ_TIMEOUT then error("таймаут загрузки") end
        if chunk and chunk ~= "" then
          got = true
          parts[#parts + 1] = chunk
        end
        os.sleep(0)
      end
      return
    end
    while true do
      if computer.uptime() - t0 > READ_TIMEOUT then error("таймаут загрузки") end
      local chunk, reason = handle.read()
      if chunk == nil or chunk == false then
        if reason then error(tostring(reason)) end
        break
      end
      if chunk ~= "" then
        got = true
        parts[#parts + 1] = chunk
      end
      os.sleep(0)
    end
  end)
  pcall(function()
    if type(handle) ~= "function" and handle.close then handle.close() end
  end)
  if not ok then return nil, tostring(readErr) end
  if not got then return nil, "пустой ответ" end
  local data = normalize(table.concat(parts))
  local bad, why = looksLikeHtmlOrMissing(data)
  if bad then return nil, why end
  return data
end

local function download(url)
  local lastErr = "неизвестная ошибка"
  for attempt = 1, ATTEMPTS do
    if attempt > 1 then
      print("  повтор " .. attempt .. "/" .. ATTEMPTS .. " через 2 с...")
      os.sleep(2)
    end
    local data, err = downloadOnce(url)
    if data then return data end
    lastErr = tostring(err)
    print("  " .. lastErr)
    os.sleep(0.3)
  end
  return nil, lastErr
end

local function writeFile(dest, data)
  local tmp = dest .. ".part"
  if fs.exists(tmp) then pcall(fs.remove, tmp) end
  local f, ferr = io.open(tmp, "w")
  if not f then
    return false, "не могу записать " .. tmp .. ": " .. tostring(ferr)
  end
  local i, n = 1, #data
  while i <= n do
    local j = i + 4095
    if j > n then j = n end
    f:write(data:sub(i, j))
    i = j + 1
    os.sleep(0)
  end
  f:close()
  local ok, merr = movePart(tmp, dest)
  if not ok then
    pcall(fs.remove, tmp)
    return false, merr
  end
  return true
end

local HOME = "/home/auto"

local PLAN = {
  { "ic2auto/auto.lua",        "auto.lua" },
  { "ic2auto/auto_lib.lua",    "auto_lib.lua" },
  { "ic2auto/auto_plan.lua",   "auto_plan.lua" },
  { "ic2crops/crops_data.lua", "crops_data.lua" },
}
local CFG = { "ic2auto/auto_cfg.lua", "auto_cfg.lua" }
local BIN = "/home/bin/auto.lua"
local BIN_TEXT = [[
-- auto: робот АВТО 9x9 (ic2auto). Файл создал install_ic2auto.lua.
local fn, err = loadfile("/home/auto/auto.lua")
if not fn then io.stderr:write("auto: " .. tostring(err) .. "\n"); return end
return fn(...)
]]

local function fetch(src, dest)
  print("-> " .. dest:match("[^/]+$"))
  local data, err = download(RAW .. src)
  if not data then print("   ОШИБКА: " .. tostring(err)); return false end
  local okSyntax, synErr = load(data, "=" .. dest)
  if not okSyntax then print("   ОШИБКА: файл повреждён: " .. tostring(synErr)); return false end
  local wok, werr = writeFile(dest, data)
  if not wok then print("   ОШИБКА: " .. tostring(werr)); return false end
  print("   готово, " .. tostring(#data) .. " байт")
  return true
end

local function main()
  print("========================================")
  print("  Установщик робота АВТО 9x9 (IC2)")
  print("  OpenComputers 1.7.10 / McSkill HiTech")
  print("========================================")
  print("")
  if not component.isAvailable("robot") then
    print("ВНИМАНИЕ: это не робот. Программа работает только на роботе")
    print("(Контроллер инвентаря + Геоанализатор в слотах улучшений).")
    if not askYN("Всё равно установить? (y/n): ") then return end
  end

  if not checkInternet() then return end

  print("Ставлю файлы программы в " .. HOME)
  local okDir, dirErr = ensureDir(HOME)
  if not okDir then
    print("Не удалось создать папку " .. HOME .. ": " .. tostring(dirErr))
    return
  end

  local okN, skipN, failN, failed = 0, 0, 0, {}
  for i = 1, #PLAN do
    local src, destName = PLAN[i][1], PLAN[i][2]
    if fetch(src, HOME .. "/" .. destName) then okN = okN + 1
    else failN = failN + 1; failed[#failed + 1] = destName end
    os.sleep(0.1)
  end

  -- настройки: без спроса не перезаписываем
  local cfgDest = HOME .. "/" .. CFG[2]
  if fs.exists(cfgDest) then
    print("")
    print("Нашёл свои настройки " .. cfgDest .. ".")
    if askYN("Заменить их новыми по умолчанию? (обычно n) (y/n): ") then
      pcall(fs.rename, cfgDest, cfgDest .. ".bak")
      if fetch(CFG[1], cfgDest) then okN = okN + 1; print("   старые сохранены в auto_cfg.lua.bak")
      else failN = failN + 1; failed[#failed + 1] = CFG[2] end
    else
      print("-- оставляю auto_cfg.lua как есть")
      skipN = skipN + 1
    end
  elseif fetch(CFG[1], cfgDest) then okN = okN + 1
  else failN = failN + 1; failed[#failed + 1] = CFG[2] end

  print("")
  print("Скачано: " .. okN .. ", пропущено: " .. skipN .. ", ошибок: " .. failN)
  if failN > 0 then
    print("Не удалось поставить:")
    for i = 1, #failed do print("  " .. failed[i]) end
    print("Проверь интернет-карту и запусти установщик ещё раз.")
    return
  end

  ensureDir("/home/bin")
  local okB, errB = writeFile(BIN, BIN_TEXT)
  if okB then print("Команда auto готова (" .. BIN .. ").") else print("Не удалось записать " .. BIN .. ": " .. tostring(errB)) end

  print("")
  print("Если будешь управлять с ПК (пульт crops_net) — ответь n: пульт сам продолжит работу после рестарта.")
  if askYN("Запускать робота сам при включении (без пульта)? (y/n): ") then
    appendShrc({ "/home/auto/auto.lua run" })
  else
    print("Автозапуск не включаю.")
  end

  print("")
  print("========================================")
  print("Установка завершена. Файлы в " .. HOME)
  print("")
  print("1) Ряд у поля (x=0): Р зарядка, 1 «Всё для робота», 2 «Готовые семена»,")
  print("   3 «Мусор» (лучше Trash Can), 4 «Запас». Воду ставишь сам КОЛЬЦОМ ВОКРУГ поля.")
  print("2) Робот стоит над зарядкой, лицом к полю.")
  print("3) План и что положить:  auto plan coffee")
  print("4) Запуск:               auto      (Q — стоп)")
  print("   Справка:              auto help")
  print("Пульт на ПК (по желанию): install_crops_net.lua на роботе и на ПК.")
  print("Настройки:               edit /home/auto/auto_cfg.lua")
  print("========================================")
end

main()
