-- rget.lua : скачать программу робота с GitHub в /home/rprog/<имя>.lua
-- rget click
-- rget hit
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")

local RAW = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/ae2/robot/rprog/"
local name = ...
if not name or name == "" then
  print("Использование: rget <имя>")
  print("Пример: rget click")
  return
end
name = tostring(name):gsub("[^%w_%-]", "")
if not component.isAvailable("internet") then
  print("Нет интернет-карты.")
  return
end

local function download(url)
  local inet = component.internet
  local handle, err = inet.request(url, nil, { ["User-Agent"] = "OpenComputers-rget/1.0" })
  if not handle then return nil, tostring(err) end
  if type(handle) ~= "function" and handle.finishConnect then
    local t0 = computer.uptime()
    while true do
      local ok, reason = handle.finishConnect()
      if ok then break end
      if reason then pcall(function() handle.close() end); return nil, tostring(reason) end
      if computer.uptime() - t0 > 20 then pcall(function() handle.close() end); return nil, "таймаут" end
      os.sleep(0.1)
    end
  end
  local parts = {}
  local ok, readErr = pcall(function()
    if type(handle) == "function" then
      for chunk in handle do if chunk and chunk ~= "" then parts[#parts + 1] = chunk end; os.sleep(0) end
      return
    end
    while true do
      local chunk, reason = handle.read()
      if chunk == nil or chunk == false then if reason then error(tostring(reason)) end; break end
      if chunk ~= "" then parts[#parts + 1] = chunk end
      os.sleep(0)
    end
  end)
  pcall(function() if type(handle) ~= "function" and handle.close then handle.close() end end)
  if not ok then return nil, tostring(readErr) end
  local data = table.concat(parts):gsub("\r\n", "\n")
  if data == "" or data:find("<html", 1, true) then return nil, "файл не найден" end
  return data
end

print("Скачиваю " .. name .. ".lua ...")
local data, err = download(RAW .. name .. ".lua")
if not data then print("Ошибка: " .. tostring(err)); return end
if not fs.exists("/home/rprog") then fs.makeDirectory("/home/rprog") end
local path = "/home/rprog/" .. name .. ".lua"
local f, e = io.open(path, "w")
if not f then print("Не записать: " .. tostring(e)); return end
f:write(data); f:close()
print("Готово: " .. path .. " (" .. #data .. " байт)")
print("Программа появится в меню «Роботы» на ПК после следующего объявления агента.")
