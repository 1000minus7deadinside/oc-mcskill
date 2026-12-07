-- install_shop.lua
-- Установщик ПК-шопа для OpenComputers 1.7.10, McSkill HiTech.
-- Нужна Internet Card только на время установки (потом её можно вынуть).
-- Ваши данные (local.cfg, shop.cfg, bank.db, journal.db, net.db) установщик НИКОГДА не трогает.
--
-- wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_shop.lua /tmp/i.lua && /tmp/i.lua
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")

local RAW = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/shop/"
local HOME = "/home/shop/"
local FILES = { "shop.lua", "shop_lib.lua", "shop_bank.lua", "shop_net.lua", "shop_trade.lua", "shop_cfg.lua", "shop_ui.lua", "shop_test.lua", "shop_log.lua", "shop_hud.lua", "shop_saver.lua" }
local ATTEMPTS = 3
local CONNECT_TIMEOUT = 20
local READ_TIMEOUT = 90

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
    return true, "сервер вернул HTML, а не файл (проверьте ссылку и интернет)"
  end
  return false
end

local function checkInternet()
  if not component.isAvailable("internet") then
    print("Нет интернет-карты.")
    print("Вставьте Internet Card в корпус и перезагрузите машину командой reboot.")
    print("На сервере в конфиге OpenComputers должен быть разрешён HTTP/HTTPS.")
    return false
  end
  if not component.internet or not component.internet.request then
    print("Интернет-карта видна, но метод request недоступен.")
    print("Проверьте, что на сервере в конфиге OpenComputers разрешён интернет (HTTP/HTTPS).")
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


local function save(dest, data)
  local tmp = dest .. ".part"
  local f, err = io.open(tmp, "w")
  if not f then return false, tostring(err) end
  for i = 1, #data, 4096 do f:write(data:sub(i, i + 4095)); if i % 65536 == 1 then os.sleep(0) end end
  f:close()
  if fs.exists(dest) then fs.remove(dest) end
  if not fs.rename(tmp, dest) then return false, "не удалось переименовать " .. tmp end
  return true
end

local function main()
  print("=== Установка ПК-шопа ===")
  if not checkInternet() then return end
  if not fs.exists(HOME) then fs.makeDirectory(HOME) end
  if not fs.exists("/home/bin") then fs.makeDirectory("/home/bin") end
  local got = {}
  for i, name in ipairs(FILES) do
    print(string.format("[%d/%d] %s", i, #FILES, name))
    local data, err = download(RAW .. name)
    if not data then print("ОШИБКА: " .. tostring(err)); print("Ничего не заменено. Попробуйте ещё раз."); return end
    if not load(data, "=" .. name) then print("ОШИБКА: файл " .. name .. " пришёл повреждённым. Попробуйте ещё раз."); return end
    got[name] = data
  end
  for _, name in ipairs(FILES) do
    local ok, err = save(HOME .. name, got[name])
    if not ok then print("Не удалось записать " .. name .. ": " .. tostring(err)); return end
  end
  -- короткие команды: shop и shop_test из любой папки
  save("/home/bin/shop.lua", 'local f = assert(loadfile("/home/shop/shop.lua")); f(...)\n')
  save("/home/bin/shop_test.lua", 'local f = assert(loadfile("/home/shop/shop_test.lua")); f(...)\n')
  print("")
  print("Готово. Программа в " .. HOME)
  print("ВАЖНО: установщик заменил ТОЛЬКО файлы программы.")
  print("Ваши данные НЕ трогались: local.cfg, shop.cfg, bank.db, journal.db, net.db, логи.")
  print("Обновление — та же команда wget, данные снова останутся.")
  print("")
  print("1) Проверка железа:  shop_test")
  print("2) Первый запуск (мастер на экране):  shop")
  print("   Перенастроить роль/сеть:  shop setup  (товары и балансы сохраняются)")
  print("Интернет-карту теперь можно вынуть.")
  print("")
  print("Удалить шоп полностью (сотрёт и балансы!):")
  print("  rm -rf /home/shop /home/bin/shop.lua /home/bin/shop_test.lua")
end
main()
