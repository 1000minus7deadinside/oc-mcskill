-- ae_mod.lua : установка и обновление отдельных модулей монитора МЭ с GitHub.
-- ae_mod list
-- ae_mod install items
-- ae_mod update items
-- ae_mod update all
-- Файл /home/ae/ae_conf.lua никогда не трогается.
local component = require("component")
local fs = require("filesystem")
local computer = require("computer")

local DIR = "/home/ae/"
local MOD = DIR .. "modules/"
local RAW = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/ae2/modules/"
local KNOWN = { "items", "fluids", "craft", "keep", "status", "books", "robots", "settings" }

local args = { ... }
local cmd = args[1] or "list"
local name = args[2]

local function download(url)
  if not component.isAvailable("internet") then return nil, "нет интернет-карты" end
  local inet = component.internet
  local handle, err = inet.request(url, nil, { ["User-Agent"] = "OpenComputers-ae_mod/2.0" })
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
  if data == "" or data:match("^%s*404") or data:lower():find("<html", 1, true) then return nil, "файл не найден" end
  return data
end

local function writeMod(n, data)
  if not fs.exists(MOD) then fs.makeDirectory(MOD) end
  local path = MOD .. n .. ".lua"
  local tmp = path .. ".part"
  local f, err = io.open(tmp, "w")
  if not f then return false, err end
  f:write(data); f:close()
  if fs.exists(path) then fs.remove(path) end
  return fs.rename(tmp, path)
end

local function one(n)
  n = tostring(n or ""):gsub("[^%w_%-]", "")
  if n == "" then print("укажи имя модуля"); return false end
  print("-> " .. n)
  local data, err = download(RAW .. n .. ".lua")
  if not data then print("   ошибка: " .. tostring(err)); return false end
  local fn, lerr = load(data, "=" .. n, "t", {})
  if not fn then print("   синтаксис: " .. tostring(lerr)); return false end
  local ok, werr = writeMod(n, data)
  if not ok then print("   запись: " .. tostring(werr)); return false end
  print("   готово, " .. #data .. " байт. Перезапусти монитор (quit, затем ae).")
  print("   /home/ae/ae_conf.lua не изменялся.")
  return true
end

if cmd == "list" then
  print("Модули в " .. MOD)
  local have = {}
  if fs.exists(MOD) then
    for fn in fs.list(MOD) do
      if fn:sub(-4) == ".lua" then have[fn:sub(1, -5)] = true; print("  " .. fn:sub(1, -5)) end
    end
  end
  print("Можно поставить с GitHub:")
  for _, n in ipairs(KNOWN) do
    print("  " .. n .. (have[n] and "  (уже есть)" or ""))
  end
  print("Команды: ae_mod install <имя> | ae_mod update <имя|all> | ae_mod list")
elseif cmd == "install" or cmd == "update" then
  if name == "all" then
    for _, n in ipairs(KNOWN) do one(n) end
  else
    one(name)
  end
else
  print("ae_mod list | install <имя> | update <имя|all>")
end
