-- install_cleaner.lua
-- Установщик очистки ПК (cleaner) для OpenComputers 1.7.10, McSkill HiTech.
-- Нужна Internet Card.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_cleaner.lua /tmp/i.lua && /tmp/i.lua
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")

local RAW = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/"
local HOME = "/home/cleaner"
local ATTEMPTS = 3
local CONNECT_TIMEOUT = 20
local READ_TIMEOUT = 90

local PLAN = {
  { "cleaner/core.lua", "core.lua" },
  { "cleaner/cleaner.lua", "cleaner.lua" },
}

local function flush()
  if io.stdout and io.stdout.flush then
    pcall(function() io.stdout:flush() end)
  end
end

local function ensureDir(path)
  if fs.exists(path) and fs.isDirectory(path) then return true end
  local ok, err = fs.makeDirectory(path)
  if fs.exists(path) and fs.isDirectory(path) then return true end
  return false, err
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
  local parent = dest:match("^(.*)/[^/]+$")
  if parent then ensureDir(parent) end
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

local LAUNCHER = [[
-- launcher for cleaner
local path = "/home/cleaner/cleaner.lua"
local f = io.open(path, "r")
if not f then
  io.stderr:write("cleaner не установлен: нет " .. path .. "\n")
  io.stderr:write("Поставь заново: wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_cleaner.lua /tmp/i.lua && /tmp/i.lua\n")
  return
end
f:close()
local fn, err = loadfile(path)
if not fn then error(err) end
return fn(...)
]]

local function main()
  print("Установщик cleaner — удаление программ и очистка ПК")
  print("Файлы будут записаны в " .. HOME .. " и /usr/bin/cleaner.lua")
  print("")
  if not checkInternet() then return end
  if not ensureDir("/home") then
    print("Не удалось открыть /home")
    return
  end
  if not ensureDir(HOME) then
    print("Не удалось создать " .. HOME)
    return
  end
  if not ensureDir("/usr") then
    print("Не удалось открыть /usr")
    return
  end
  if not ensureDir("/usr/bin") then
    print("Не удалось создать /usr/bin")
    return
  end

  local okN, failN = 0, 0
  for i = 1, #PLAN do
    local src, destName = PLAN[i][1], PLAN[i][2]
    local dest = HOME .. "/" .. destName
    print("-> " .. dest)
    local data, err = download(RAW .. src)
    if not data then
      print("   ОШИБКА: " .. tostring(err))
      failN = failN + 1
    else
      local wok, werr = writeFile(dest, data)
      if wok then
        print("   готово, " .. tostring(#data) .. " байт")
        okN = okN + 1
      else
        print("   ОШИБКА: " .. tostring(werr))
        failN = failN + 1
      end
    end
    os.sleep(0.1)
  end

  print("")
  print("Скачано: " .. okN .. ", ошибок: " .. failN)
  if failN > 0 then
    print("Проверь интернет-карту, HTTPS на сервере и ссылку репозитория.")
    print("Запусти установщик ещё раз.")
    return
  end

  local lok, lerr = writeFile("/usr/bin/cleaner.lua", LAUNCHER)
  if not lok then
    print("Не удалось записать /usr/bin/cleaner.lua: " .. tostring(lerr))
    return
  end
  print("Лаунчер: /usr/bin/cleaner.lua")
  print("")
  print("========================================")
  print("Установка завершена.")
  print("Запуск из любого каталога:")
  print("  cleaner")
  print("")
  print("В списке только пользовательские файлы.")
  print("OpenOS и сам cleaner удалить нельзя.")
  print("Выход: кнопка Выход, клавиша Q или Ctrl+C.")
  print("========================================")
  flush()
end

main()
