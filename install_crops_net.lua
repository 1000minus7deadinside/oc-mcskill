-- install_crops_net.lua
-- Установщик «Пульта роботов IC2» (crops_net): управление роботами IC2-кропов с ПК по беспроводной сети.
-- OpenComputers 1.7.10, McSkill HiTech. Нужна Internet Card (только на время установки).
-- Сам понимает, где запущен:
--   на РОБОТЕ — ставит пульт робота в /home/cnet и команду crops (программы роботов не меняет);
--   на ПК     — ставит программу ПК в /home/cnet и команду crops.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_crops_net.lua /tmp/i.lua && /tmp/i.lua
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")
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

local HOME = "/home/cnet"
local BIN = "/home/bin/crops.lua"

local ROBOT_PLAN = {
  { "crops_net/cn_net.lua",   "cn_net.lua" },
  { "crops_net/cn_robot.lua", "cn_robot.lua" },
}
local PC_PLAN = {
  { "crops_net/cn_net.lua",    "cn_net.lua" },
  { "crops_net/cn_core.lua",   "cn_core.lua" },
  { "crops_net/cn_ui.lua",     "cn_ui.lua" },
  { "crops_net/cn_tips.lua",   "cn_tips.lua" },
  { "crops_net/cn_pc.lua",     "cn_pc.lua" },
  { "ic2crops/crops_data.lua", "crops_data.lua" },
  { "ic2auto/auto_plan.lua",   "auto_plan.lua" },
}

-- команда crops на роботе: пульт + все старые команды робота 9x9 (crops run, crops menu, ...)
local ROBOT_BIN = [[
-- crops: пульт роботов IC2 (crops_net) + команды робота 9x9 (ic2crops).
-- Файл создал install_crops_net.lua. Установщик ic2crops его перезапишет — тогда снова запусти install_crops_net.lua.
local args = { ... }
local fs = require("filesystem")
local NET, OLD = "/home/cnet/cn_robot.lua", "/home/crops/crops.lua"
local NETCMD = { auto = true, rename = true, autostart = true }
local function run(path, ...)
  local fn, err = loadfile(path)
  if not fn then io.stderr:write("crops: " .. tostring(err) .. "\n"); return end
  return fn(...)
end
local a = args[1]
if a == nil or NETCMD[a] then return run(NET, table.unpack(args)) end
if a == "help" or a == "-h" then
  run(NET, "help")
  if fs.exists(OLD) then print(""); print("Команды робота 9x9:"); run(OLD, "help") end
  return
end
if fs.exists(OLD) then return run(OLD, table.unpack(args)) end
print("Неизвестная команда: " .. tostring(a))
return run(NET, "help")
]]

local PC_BIN = [[
-- crops: пульт роботов IC2 на ПК (crops_net). Файл создал install_crops_net.lua.
local fn, err = loadfile("/home/cnet/cn_pc.lua")
if not fn then io.stderr:write("crops: " .. tostring(err) .. "\n"); return end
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

local function installPlan(plan)
  local okDir, dirErr = ensureDir(HOME)
  if not okDir then print("Не удалось создать папку " .. HOME .. ": " .. tostring(dirErr)); return false end
  local okN, failed = 0, {}
  for i = 1, #plan do
    if fetch(plan[i][1], HOME .. "/" .. plan[i][2]) then okN = okN + 1 else failed[#failed + 1] = plan[i][2] end
    os.sleep(0.1)
  end
  print("")
  print("Скачано: " .. okN .. ", ошибок: " .. #failed)
  if #failed > 0 then
    print("Не удалось поставить:")
    for i = 1, #failed do print("  " .. failed[i]) end
    print("Проверь интернет-карту и запусти установщик ещё раз.")
    return false
  end
  return true
end

local function writeBin(text)
  ensureDir("/home/bin")
  local ok, err = writeFile(BIN, text)
  if not ok then print("Не удалось записать " .. BIN .. ": " .. tostring(err)); return false end
  print("Команда crops готова (" .. BIN .. ").")
  return true
end

local function wirelessInfo()
  if not component.isAvailable("modem") then return "none" end
  local ok, w = pcall(component.modem.isWireless)
  return (ok and w) and "wireless" or "wired"
end

local function robotMain()
  print("Это РОБОТ: ставлю пульт робота в " .. HOME)
  local hasMax, hasCrops = fs.exists("/home/max/max.lua"), fs.exists("/home/crops/crops.lua")
  local hasAuto = fs.exists("/home/auto/auto.lua")
  if not hasMax and not hasCrops and not hasAuto then
    print("")
    print("ВНИМАНИЕ: на роботе нет программы робота.")
    print("Сначала поставь MAX 3x3 (install_ic2crops_max.lua), 9x9 (install_ic2crops.lua)")
    print("или АВТО 9x9 (install_ic2auto.lua).")
    if not askYN("Всё равно поставить пульт? (y/n): ") then return end
  end
  if not installPlan(ROBOT_PLAN) then return end
  if not writeBin(ROBOT_BIN) then return end
  local w = wirelessInfo()
  print("")
  if w == "none" then
    print("!! В роботе НЕТ сетевой карты. Нужна беспроводная (Wireless Network Card).")
    print("   Без неё робот работает, но ПК его не видит.")
  elseif w == "wired" then
    print("!! Сетевая карта не беспроводная. Нужна Wireless Network Card (беспроводная).")
  end
  print("")
  local auto = askYN("Запускать пульт сам при включении робота (рекомендую)? (y/n): ")
  if auto then
    local fn, err = loadfile(HOME .. "/cn_robot.lua")
    if fn then
      local ok, e = pcall(fn, "autostart", "on")
      if not ok then print("autostart: " .. tostring(e)) end
    else print("Не загрузился cn_robot.lua: " .. tostring(err)) end
  else
    print("Автозапуск не включаю. Позже:  crops autostart on")
  end
  print("")
  print("========================================")
  print("Готово. На роботе введи:  crops")
  print("  Первый раз спросит имя робота.")
  print("  Потом подойди к ПК — робот появится в списке «РОБОТЫ».")
  print("  crops rename          — сменить имя")
  print("  crops autostart off   — выключить автозапуск пульта")
  if hasCrops then print("  Старые команды 9x9 работают как раньше: crops menu, crops run, crops test ...") end
  if hasMax then print("  Программа MAX как раньше: max, max test ...") end
  if hasAuto then print("  Программа АВТО 9x9 как раньше: auto, auto plan ...") end
  print("========================================")
end

local function pcMain()
  print("Это ПК: ставлю программу пульта в " .. HOME)
  if component.isAvailable("gpu") then
    local ok, mw, mh = pcall(component.gpu.maxResolution)
    if ok and ((mw or 0) < 80 or (mh or 0) < 25) then
      print("!! Нужны видеокарта и экран 2 или 3 уровня (80x25). Сейчас максимум " .. tostring(mw) .. "x" .. tostring(mh) .. ".")
    end
  end
  if not installPlan(PC_PLAN) then return end
  if not writeBin(PC_BIN) then return end
  local w = wirelessInfo()
  print("")
  if w == "none" then print("!! В ПК нет сетевой карты. Нужна беспроводная (Wireless Network Card).")
  elseif w == "wired" then print("!! Сетевая карта не беспроводная. Нужна Wireless Network Card.") end
  print("")
  if askYN("Запускать пульт сам при включении ПК? (y/n): ") then
    appendShrc({ "/home/cnet/cn_pc.lua" })
  else
    print("Автозапуск не включаю.")
  end
  print("")
  print("========================================")
  print("Готово. Запуск:  crops")
  print("  Первый запуск: «Владелец, коснитесь экрана» — коснись, и ты владелец.")
  print("  Главный владелец может добавить других: «ДОБАВИТЬ ВЛАДЕЛЬЦА» в главном меню.")
  print("  crops owner — сбросить владельца (и всех совладельцев).")
  print("========================================")
end

local function main()
  print("========================================")
  print("  Установщик «Пульта роботов IC2»")
  print("  OpenComputers 1.7.10 / McSkill HiTech")
  print("========================================")
  print("")
  if not checkInternet() then return end
  if component.isAvailable("robot") then robotMain() else pcMain() end
end

main()
