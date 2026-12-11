-- install_ic2farm.lua
-- Установщик ic2farm — единая система роботов IC2 (OpenComputers 1.7.10, McSkill HiTech):
-- режимы «3x3 вывод семян», «3x3 улучшение до 31/31/1», «9x9 вывод семян»; всё управление — с ПК.
-- Один и тот же установщик для ПК и для робота (сам понимает, где запущен).
-- Ставит файлы в /home/farm, команду farm и автозапуск (/home/farm/boot.lua в /home/.shrc).
-- Нужна Internet Card (на роботе — только на время установки; дальше робот обновляется по сети от ПК).
-- Старые программы (/home/crops, /home/max, /home/auto, /home/cnet) не трогает.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2farm.lua /tmp/f.lua && /tmp/f.lua
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")

local RAW = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/"
local SUB = "ic2farm/"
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

-- автозапуск СТАРЫХ программ грядок (MAX, ic2crops, пара, АВТО, crops_net) выключаем: строку в /home/.shrc
-- превращаем в комментарий. Файлы старых программ НЕ удаляются. Чужие программы (магазин, AE2...) не трогаем.
local OLD_PAT = { "^/home/max/", "^/home/crops/", "^/home/duo/", "^/home/auto/", "^/home/cnet/", "^max run", "^max$", "^crops run", "^crops auto",
  "^crops$", "^auto run", "^cn_robot", "^cn_pc" }
local function isOldAuto(l)
  l = tostring(l or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if l == "" or l:sub(1, 1) == "#" or l == "/home/farm/boot.lua" then return false end
  for _, p in ipairs(OLD_PAT) do if l:find(p) then return true end end
  return false
end
local function disableOldAutostart()
  local path = "/home/.shrc"
  if not fs.exists(path) then return 0 end
  local f = io.open(path, "r")
  if not f then return 0 end
  local cur = f:read("*a") or ""
  f:close()
  local out, off = {}, {}
  for line in (cur .. (cur:find("\n$") and "" or "\n")):gmatch("([^\r\n]*)\r?\n") do
    if isOldAuto(line) then off[#off + 1] = line; out[#out + 1] = "# ic2farm выключил: " .. line
    else out[#out + 1] = line end
  end
  if #off == 0 then return 0 end
  local w = io.open(path, "w")
  if not w then print("!! Не удалось изменить /home/.shrc"); return 0 end
  w:write(table.concat(out, "\n") .. "\n")
  w:close()
  print("")
  print("Выключил автозапуск старых программ грядок (файлы НЕ удалены):")
  for _, l in ipairs(off) do print("  " .. l) end
  print("Теперь при включении запускается только ic2farm.")
  return #off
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
  local data = table.concat(parts)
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

local HOME = "/home/farm"
local BIN = "/home/bin/farm.lua"
local AUTO_LINE = "/home/farm/boot.lua"

local FARM_BIN = [[
-- farm: ic2farm (ПК или робот). Файл создал install_ic2farm.lua.
local fn, err = loadfile("/home/farm/boot.lua")
if not fn then io.stderr:write("farm: " .. tostring(err) .. "\n"); return end
local args = { ... }
if #args == 0 then args = { "run" } end
return fn(table.unpack(args))
]]

-- Adler-32 (как в farm_update.lua)
local function adler(s)
  local a, b, i, n = 1, 0, 1, #s
  while i <= n do
    local j = math.min(n, i + 3799)
    local bytes = { s:byte(i, j) }
    for k = 1, #bytes do a = a + bytes[k]; b = b + a end
    a, b = a % 65521, b % 65521
    i = j + 1
    os.sleep(0)
  end
  return b * 65536 + a
end

local function parseManifest(text)
  local v = text:match("^%s*version%s+([%w%.%-]+)")
  if not v then return nil end
  local files = {}
  for line in text:gmatch("[^\r\n]+") do
    local p, s, c, r = line:match("^([%w_/%.%-]+)%s+(%d+)%s+(%d+)%s+([prb]+)%s*$")
    if p and not p:find("%.%.") then files[#files + 1] = { p = p, s = tonumber(s), c = tonumber(c), r = r } end
  end
  if #files == 0 then return nil end
  return { v = v, files = files, text = text }
end

local function fetchChecked(e)
  print("-> " .. e.p)
  local data, err = download(RAW .. SUB .. e.p)
  if not data then return nil, err end
  if #data ~= e.s then return nil, "размер " .. #data .. " вместо " .. e.s .. " (файл недокачан или устарел — повторите через минуту)" end
  if adler(data) ~= e.c then return nil, "не та контрольная сумма (файл повреждён или только что обновился — повторите)" end
  local fn, serr = load(data, "=" .. e.p)
  if not fn then return nil, "ошибка Lua: " .. tostring(serr) end
  return data
end

local function mkdirsFor(path)
  local dir = path:match("^(.*)/[^/]+$")
  if dir and dir ~= "" then ensureDir(dir) end
end

local function rmTree(p)
  if not fs.exists(p) then return end
  if fs.isDirectory(p) and fs.list then
    local names = {}
    local ok, it = pcall(fs.list, p)
    if ok and it then for name in it do names[#names + 1] = (name:gsub("/$", "")) end end
    for _, name in ipairs(names) do rmTree(p .. "/" .. name) end
  end
  fs.remove(p)
end

local function freeSpace()
  local ok, proxy = pcall(fs.get, "/home")
  if not ok or not proxy then return nil end
  local okT, total = pcall(proxy.spaceTotal)
  local okU, used = pcall(proxy.spaceUsed)
  if okT and okU and tonumber(total) and tonumber(used) then return total - used end
end

local function install(isRobot)
  print("Скачиваю список файлов ic2farm...")
  local mtxt, merr = download(RAW .. SUB .. "manifest.txt")
  if not mtxt then print("ОШИБКА: " .. tostring(merr)); return false end
  local man = parseManifest(mtxt)
  if not man then print("ОШИБКА: список файлов повреждён."); return false end
  print("Версия ic2farm: " .. man.v)
  local plan, total = {}, 0
  for _, e in ipairs(man.files) do
    local want = e.r:find("b", 1, true) or (not isRobot) or e.r:find("r", 1, true)
    if want then plan[#plan + 1] = e; total = total + e.s end
  end
  local free = freeSpace()
  if free and free < total * 2 then
    print(string.format("!! Мало места на диске: свободно %d КБ, нужно примерно %d КБ (с запасом для обновлений).", math.floor(free / 1024), math.floor(total * 2 / 1024)))
    if isRobot then print("   Поставьте в робота жёсткий диск 2 уровня (или больше).") else print("   Поставьте в ПК жёсткий диск 2 уровня (или больше).") end
    if not askYN("Всё равно ставить? (y/n): ") then return false end
  end
  if not ensureDir(HOME) then print("Не создать " .. HOME); return false end
  -- сначала всё скачать и проверить (во временную папку), только потом поставить на место —
  -- если что-то не скачалось, рабочие файлы не тронуты. В памяти держим по одному файлу.
  local STAGE = HOME .. "/.inst"
  rmTree(STAGE)
  for i, e in ipairs(plan) do
    local data, err
    for try = 1, 2 do
      data, err = fetchChecked(e)
      if data then break end
      print("   " .. tostring(err))
      if try == 1 then print("   повтор через 3 с..."); os.sleep(3) end
    end
    if not data then
      print("")
      print("ОШИБКА на файле " .. e.p .. ". Ничего не изменено. Запустите установщик ещё раз.")
      rmTree(STAGE)
      return false
    end
    local st = STAGE .. "/" .. e.p
    mkdirsFor(st)
    local okW, werr = writeFile(st, data)
    if not okW then print("ОШИБКА записи " .. st .. ": " .. tostring(werr)); rmTree(STAGE); return false end
    print("   готово, " .. #data .. " байт")
    data = nil
  end
  for _, e in ipairs(plan) do
    local dest = HOME .. "/" .. e.p
    mkdirsFor(dest)
    local ok, err = movePart(STAGE .. "/" .. e.p, dest)
    if not ok then print("ОШИБКА записи " .. dest .. ": " .. tostring(err)); return false end
  end
  rmTree(STAGE)
  -- манифест: только установленные файлы (робот) или все (ПК)
  local lines = { "version " .. man.v }
  for _, e in ipairs(plan) do lines[#lines + 1] = string.format("%s %d %d %s", e.p, e.s, e.c, e.r) end
  writeFile(HOME .. "/manifest.txt", table.concat(lines, "\n") .. "\n")
  -- остатки прошлых обновлений больше не нужны
  for _, p in ipairs({ "upd.flag", "upd.result" }) do if fs.exists(HOME .. "/" .. p) then fs.remove(HOME .. "/" .. p) end end
  ensureDir("/home/bin")
  writeFile(BIN, FARM_BIN)
  print("")
  print("Установлено файлов: " .. #plan .. ". Команда farm готова.")
  return true, man.v
end

local function wirelessInfo()
  if not component.isAvailable("modem") then return "none" end
  local ok, w = pcall(component.modem.isWireless)
  return (ok and w) and "wireless" or "wired"
end

local function main()
  print("=== Установка ic2farm ===")
  if not checkInternet() then return end
  local isRobot = component.isAvailable("robot")
  print(isRobot and "Это РОБОТ." or "Это ПК (пульт).")
  if not isRobot and component.isAvailable("gpu") then
    local ok, mw, mh = pcall(component.gpu.maxResolution)
    if ok and ((mw or 0) < 80 or (mh or 0) < 25) then
      print("!! Для ПК нужны видеокарта и монитор 2 или 3 уровня (80x25). Сейчас максимум " .. tostring(mw) .. "x" .. tostring(mh) .. ".")
    end
  end
  local ok, v = install(isRobot)
  if not ok then return end
  pcall(disableOldAutostart)
  appendShrc({ AUTO_LINE })
  local w = wirelessInfo()
  if w == "none" then print("!! НЕТ сетевой карты. Нужна беспроводная (Wireless Network Card).")
  elseif w == "wired" then print("!! Сетевая карта не беспроводная. Нужна Wireless Network Card.") end
  if isRobot and not component.isAvailable("geolyzer") then print("!! В роботе нет геосканера (Geolyzer) — без него робот не видит гены.") end
  print("")
  print("========================================")
  print("ic2farm " .. tostring(v) .. " установлен.")
  if isRobot then
    print("Робот запускается сам при включении.")
    print("Сейчас спросит имя робота. Потом подойдите к ПК —")
    print("робот появится в списке «РОБОТЫ». Дальше всё с ПК.")
    print("Интернет-карту из робота можно вынуть.")
  else
    print("Пульт запускается сам при включении ПК.")
    print("Первый, кто нажмёт на экран, станет владельцем.")
    print("Обновления: кнопка «ОБНОВЛЕНИЕ» в главном меню.")
  end
  print("========================================")
  if askYN("Запустить сейчас? (y/n): ") then
    local fn, err = loadfile(HOME .. "/boot.lua")
    if not fn then print(tostring(err)); return end
    fn("run")
  else
    print("Запуск: farm  (или перезагрузка)")
  end
end

main()
