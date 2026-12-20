-- install_robot.lua
-- Установщик агента робота для монитора МЭ (AE2) OpenComputers 1.7.10, McSkill HiTech.
-- Запускать на роботе с Wireless Network Card или Linked Card. Нужна Internet Card.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_robot.lua /tmp/i.lua && /tmp/i.lua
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
local HOME = "/home/ae_robot"

local PLAN = {
  { "ae2/robot/agent.lua", "agent.lua", "/home/ae_robot/agent.lua" },
  { "ae2/ae_net.lua",      "ae_net.lua", "/home/ae_robot/ae_net.lua" },
  { "ae2/robot/rget.lua",  "rget.lua", "/home/ae_robot/rget.lua" },
  { "ae2/robot/setup.lua", "setup.lua", "/home/ae_robot/setup.lua" },
  { "ae2/robot/rprog/click.lua", "click.lua", "/home/rprog/click.lua" },
  { "ae2/robot/rprog/hit.lua",   "hit.lua", "/home/rprog/hit.lua" },
}

local function destOf(entry)
  return entry[3] or (HOME .. "/" .. entry[2])
end

local function main()
  print("========================================")
  print("  Установщик агента робота AE2-OC")
  print("  OpenComputers 1.7.10 / McSkill HiTech")
  print("========================================")
  print("")

  if not checkInternet() then return end
  if not component.isAvailable("robot") then
    print("Это установщик для робота. На ПК используй install_ae2.lua.")
    return
  end
  if not component.list("modem", true)() then
    print("Нет сетевой карты. Поставь Wireless Network Card или Linked Card.")
    return
  end

  print("Ставлю агент в " .. HOME .. " и программы в /home/rprog/")
  print("")

  local okDir, dirErr = ensureDir(HOME)
  if not okDir then
    print("Не удалось создать папку " .. HOME .. ": " .. tostring(dirErr))
    return
  end
  ensureDir("/home/rprog")
  ensureDir("/home/bin")

  local existing = {}
  for i = 1, #PLAN do
    local dest = destOf(PLAN[i])
    if fs.exists(dest) then existing[#existing + 1] = dest end
  end

  local overwrite = true
  if #existing > 0 then
    print("Уже лежат файлы:")
    for i = 1, #existing do print("  " .. existing[i]) end
    overwrite = askYN("Перезаписать их? (y/n): ")
    if not overwrite then
      print("Существующие файлы оставлю как есть, скачаю только недостающие.")
    end
    print("")
  end

  local okN, skipN, failN = 0, 0, 0
  local failed = {}

  for i = 1, #PLAN do
    local src, destName = PLAN[i][1], PLAN[i][2]
    local dest = destOf(PLAN[i])
    if not overwrite and fs.exists(dest) then
      print("-- пропускаю " .. dest .. " (уже есть)")
      skipN = skipN + 1
    else
      print("-> " .. dest)
      local data, err = download(RAW .. src)
      if not data then
        print("   ОШИБКА: " .. tostring(err))
        failN = failN + 1
        failed[#failed + 1] = dest
      else
        local wok, werr = writeFile(dest, data)
        if wok then
          print("   готово, " .. tostring(#data) .. " байт")
          okN = okN + 1
        else
          print("   ОШИБКА: " .. tostring(werr))
          failN = failN + 1
          failed[#failed + 1] = dest
        end
      end
    end
    os.sleep(0.1)
  end

  print("")
  print("Скачано: " .. okN .. ", пропущено: " .. skipN .. ", ошибок: " .. failN)
  if failN > 0 then
    print("Не удалось поставить:")
    for i = 1, #failed do print("  " .. failed[i]) end
    print("Проверь интернет-карту, HTTPS на сервере и ссылку репозитория.")
    print("Запусти установщик ещё раз.")
    return
  end

  local setup = HOME .. "/setup.lua"
  if fs.exists(setup) then
    local fn, loadErr = loadfile(setup)
    if not fn then
      print("Не удалось загрузить setup.lua: " .. tostring(loadErr))
    else
      print("")
      if askYN("Запускать агент сам при включении робота (/home/.shrc)? (y/n): ") then
        local ok, err = pcall(fn, "autorun")
        if not ok then print("setup.lua: " .. tostring(err)) end
      else
        local ok, err = pcall(fn)
        if not ok then print("setup.lua: " .. tostring(err)) end
        print("Автозапуск не включаю. Позже:  cd /home/ae_robot && setup autorun")
      end
    end
  end

  print("")
  print("========================================")
  print("Установка завершена.")
  print("Запуск агента:  agent")
  print("Скачать программу:  rget click")
  print("На ПК открой монитор ae → Роботы.")
  print("Остановить агент: Ctrl+C или Ctrl+Alt+C.")
  print("========================================")
end

main()
