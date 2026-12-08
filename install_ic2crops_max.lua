-- install_ic2crops_max.lua
-- Установщик робота «MAX» (IC2 Experimental, поле 3×3, вывод генов до 31 / 31 / 1) для OpenComputers 1.7.10, McSkill HiTech.
-- Нужна Internet Card (только на время установки). Ставит файлы в /home/max.
-- Свои настройки /home/max/max_cfg.lua установщик без спроса не перезаписывает.
-- Другие версии (/home/crops — ic2crops, /home/duo — ic2crops_duo) не трогает.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops_max.lua /tmp/i.lua && /tmp/i.lua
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

local HOME = "/home/max"

local PLAN = {
  { "ic2crops_max/max.lua",        "max.lua" },
  { "ic2crops_max/max_lib.lua",    "max_lib.lua" },
  { "ic2crops_max/crops_data.lua", "crops_data.lua" },
  { "ic2crops_max/setup.lua",      "setup.lua" },
  { "ic2crops_max/run.lua",        "run.lua" },
}
local CFG = { "ic2crops_max/max_cfg.lua", "max_cfg.lua" }

local function fetch(src, dest)
  print("-> " .. dest:match("[^/]+$"))
  local data, err = download(RAW .. src)
  if not data then print("   ОШИБКА: " .. tostring(err)); return false end
  local wok, werr = writeFile(dest, data)
  if not wok then print("   ОШИБКА: " .. tostring(werr)); return false end
  print("   готово, " .. tostring(#data) .. " байт")
  return true
end

local function main()
  print("========================================")
  print("  Установщик робота MAX (IC2, 3x3, 31/31/1)")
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

  local existing = {}
  for i = 1, #PLAN do
    local dest = HOME .. "/" .. PLAN[i][2]
    if fs.exists(dest) then existing[#existing + 1] = dest end
  end
  local overwrite = true
  if #existing > 0 then
    print("Уже лежат файлы программы:")
    for i = 1, #existing do print("  " .. existing[i]) end
    overwrite = askYN("Обновить их? (y/n): ")
    print("")
  end

  local okN, skipN, failN, failed = 0, 0, 0, {}
  for i = 1, #PLAN do
    local src, destName = PLAN[i][1], PLAN[i][2]
    local dest = HOME .. "/" .. destName
    if not overwrite and fs.exists(dest) then
      print("-- пропускаю " .. destName .. " (уже есть)")
      skipN = skipN + 1
    elseif fetch(src, dest) then
      okN = okN + 1
    else
      failN = failN + 1; failed[#failed + 1] = destName
    end
    os.sleep(0.1)
  end

  -- настройки: без спроса не перезаписываем
  local cfgDest = HOME .. "/" .. CFG[2]
  if fs.exists(cfgDest) then
    print("")
    print("Нашёл свои настройки " .. cfgDest .. ".")
    if askYN("Заменить их новыми по умолчанию? (обычно n) (y/n): ") then
      pcall(fs.rename, cfgDest, cfgDest .. ".bak")
      if fetch(CFG[1], cfgDest) then okN = okN + 1; print("   старые сохранены в max_cfg.lua.bak")
      else failN = failN + 1; failed[#failed + 1] = CFG[2] end
    else
      print("-- оставляю max_cfg.lua как есть")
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

  local setup = HOME .. "/setup.lua"
  local fn, loadErr = loadfile(setup)
  if not fn then
    print("Не удалось загрузить setup.lua: " .. tostring(loadErr))
  else
    print("")
    local auto = askYN("Запускать робота сам при включении (после рестарта сервера)? (y/n): ")
    local ok, err = pcall(fn, auto and "autorun" or nil)
    if not ok then print("setup.lua: " .. tostring(err)) end
    if not auto then print("Автозапуск не включаю. Позже:  /home/max/setup.lua autorun") end
  end

  print("")
  print("========================================")
  print("Установка завершена. Файлы в " .. HOME)
  print("")
  print("1) Поставь робота над Зарядным устройством (x=0 z=1), лицом к полю.")
  print("2) Дом:                 max sethome")
  print("3) Проверка:            max test")
  print("4) Запуск и культура:   max   (Q — стоп)")
  print("   Справка:             max help")
  print("Настройки:              edit /home/max/max_cfg.lua")
  print("========================================")
end

main()
