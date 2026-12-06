-- install_botany.lua
-- Установщик цветов (Binnie Botany) для OpenComputers 1.7.10, McSkill HiTech.
-- Запускать на каждом роботе отдельно (R1, R2, R3). Нужна Internet Card.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_botany.lua /tmp/i.lua && /tmp/i.lua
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
local HOME = "/home/botany"

-- Какие файлы ставить для роли, и под каким именем.
-- R2: breeder_cfg_warm.lua пишется как breeder_cfg.lua.
local function file_plan(role)
  local plan = {
    { "botany/bot_lib.lua",     "bot_lib.lua" },
    { "botany/botany_data.lua", "botany_data.lua" },
    { "botany/botany_test.lua", "botany_test.lua" },
    { "botany/run.lua",         "run.lua" },
  }
  if role == "R1" then
    plan[#plan + 1] = { "botany/breeder.lua",     "breeder.lua" }
    plan[#plan + 1] = { "botany/breeder_cfg.lua", "breeder_cfg.lua" }
  elseif role == "R2" then
    plan[#plan + 1] = { "botany/breeder.lua",          "breeder.lua" }
    plan[#plan + 1] = { "botany/breeder_cfg_warm.lua", "breeder_cfg.lua" }
  else
    plan[#plan + 1] = { "botany/multiplier.lua",     "multiplier.lua" }
    plan[#plan + 1] = { "botany/multiplier_cfg.lua", "multiplier_cfg.lua" }
  end
  return plan
end

local function main()
  print("========================================")
  print("  Установщик Botany-OC (цветы)")
  print("  OpenComputers 1.7.10 / McSkill HiTech")
  print("========================================")
  print("")

  if not checkInternet() then return end

  print("Какой это робот?")
  print("  1  R1  — вывод цветов на равнинах  (breeder + breeder_cfg.lua)")
  print("  2  R2  — тёплые виды (Penstemon, Petunia, Camellia):")
  print("           тот же breeder, но breeder_cfg_warm.lua")
  print("           будет сохранён как /home/botany/breeder_cfg.lua")
  print("  3  R3  — размножение  (multiplier + multiplier_cfg.lua)")
  print("")

  local role, roleName, prog, homeCmd, runCmd
  while true do
    local s = ask("Номер (1/2/3): "):lower()
    if s == "1" or s == "r1" then
      role, roleName, prog, homeCmd, runCmd = "R1", "вывод (равнины)", "breeder", "breeder home", "run breeder"
      break
    elseif s == "2" or s == "r2" then
      role, roleName, prog, homeCmd, runCmd = "R2", "вывод (тёплый биом)", "breeder", "breeder home", "run breeder"
      break
    elseif s == "3" or s == "r3" then
      role, roleName, prog, homeCmd, runCmd = "R3", "размножение", "multiplier", "multiplier home", "run multiplier"
      break
    end
    print("Введи 1, 2 или 3.")
  end

  print("")
  print("Ставлю робота " .. role .. " (" .. roleName .. ") в " .. HOME)
  print("")

  local plan = file_plan(role)
  local okDir, dirErr = ensureDir(HOME)
  if not okDir then
    print("Не удалось создать папку " .. HOME .. ": " .. tostring(dirErr))
    return
  end

  local existing = {}
  for i = 1, #plan do
    local dest = HOME .. "/" .. plan[i][2]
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

  for i = 1, #plan do
    local src, destName = plan[i][1], plan[i][2]
    local dest = HOME .. "/" .. destName
    if not overwrite and fs.exists(dest) then
      print("-- пропускаю " .. destName .. " (уже есть)")
      skipN = skipN + 1
    else
      local note = destName
      if src:sub(-#destName) ~= destName then
        note = destName .. "  (из " .. src .. ")"
      end
      print("-> " .. note)
      local data, err = download(RAW .. src)
      if not data then
        print("   ОШИБКА: " .. tostring(err))
        failN = failN + 1
        failed[#failed + 1] = destName
      else
        local wok, werr = writeFile(dest, data)
        if wok then
          print("   готово, " .. tostring(#data) .. " байт")
          okN = okN + 1
        else
          print("   ОШИБКА: " .. tostring(werr))
          failN = failN + 1
          failed[#failed + 1] = destName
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

  print("")
  if askYN("Добавить автозапуск при включении робота (файл /home/.shrc)? (y/n): ") then
    local other = (prog == "breeder") and "run multiplier" or "run breeder"
    if fs.exists("/home/.shrc") then
      local f = io.open("/home/.shrc", "r")
      local txt = f and (f:read("*a") or "") or ""
      if f then f:close() end
      if txt:find(other, 1, true) then
        print("Внимание: в /home/.shrc уже есть «" .. other .. "».")
        print("Я допишу строки для " .. role .. ", старую строку не трогаю — поправь вручную, если нужно.")
      end
    end
    appendShrc({ "cd " .. HOME, runCmd })
  else
    print("Автозапуск не включаю. Позже можно дописать те же две строки в /home/.shrc:")
    print("  cd " .. HOME)
    print("  " .. runCmd)
  end

  print("")
  print("========================================")
  print("Установка " .. role .. " завершена. Файлы в " .. HOME)
  print("")
  print("Дальше в терминале робота:")
  print("  cd " .. HOME)
  print("  botany_test")
  print("Робот должен стоять на заряднике базы, лицом на восток")
  print("(см. гайд, раздел 6). Затем скажи ему, что он дома:")
  print("  " .. homeCmd)
  print("И только потом запуск с автоперезапуском при ошибке:")
  print("  " .. runCmd)
  print("")
  print("Остановить программу: держи Ctrl+Alt+C.")
  print("========================================")
end

main()
