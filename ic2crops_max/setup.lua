-- setup.lua : команда max из любой папки; автозапуск.
-- setup            — создать /home/bin/max.lua
-- setup autorun    — то же + при включении робота запускать /home/max/run.lua (max run с перезапуском после сбоя)
-- setup noautorun  — убрать автозапуск
local fs = require("filesystem")
local mode = ...
fs.makeDirectory("/home/bin")
local f = io.open("/home/bin/max.lua", "w")
if f then
  f:write('local f, e = loadfile("/home/max/max.lua")\nif not f then error(e, 0) end\nreturn f(...)\n')
  f:close()
end
print("Команда max готова (файл /home/bin/max.lua).")
local rc = "/home/.shrc"
local AUTO = "/home/max/run.lua"
local lines, has = {}, false
local h = io.open(rc, "r")
if h then for l in h:lines() do if l == AUTO then has = true else lines[#lines + 1] = l end end; h:close() end
if mode == "autorun" then
  lines[#lines + 1] = AUTO; print("Автозапуск включён: робот начнёт работу при включении.")
elseif mode == "noautorun" then print("Автозапуск выключен.")
elseif has then lines[#lines + 1] = AUTO end
h = io.open(rc, "w")
if h then h:write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")); h:close() end
