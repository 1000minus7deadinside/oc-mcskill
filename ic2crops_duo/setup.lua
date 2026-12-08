-- setup.lua : команда duo из любой папки; автозапуск.
-- setup            — создать /home/bin/duo.lua
-- setup autorun    — то же + при включении робота запускать /home/duo/run.lua
-- setup noautorun  — убрать автозапуск
local fs = require("filesystem")
local mode = ...
fs.makeDirectory("/home/bin")
local f = io.open("/home/bin/duo.lua", "w")
if f then
  f:write('local f, e = loadfile("/home/duo/duo.lua")\nif not f then error(e, 0) end\nreturn f(...)\n')
  f:close()
end
print("Команда duo готова (файл /home/bin/duo.lua).")
local rc = "/home/.shrc"
local AUTO = "/home/duo/run.lua"
local OLD = { [AUTO] = true, ["duo run auto"] = true }
local lines, has = {}, false
local h = io.open(rc, "r")
if h then for l in h:lines() do if OLD[l] then has = true else lines[#lines + 1] = l end end; h:close() end
if mode == "autorun" then
  lines[#lines + 1] = AUTO; print("Автозапуск включён: робот начнёт работу при включении.")
  for _, l in ipairs(lines) do
    if l == "/home/crops/run.lua" then print("ВНИМАНИЕ: в /home/.shrc есть автозапуск старого робота (/home/crops/run.lua). Убери его: /home/crops/setup.lua noautorun") end
  end
elseif mode == "noautorun" then print("Автозапуск выключен.")
elseif has then lines[#lines + 1] = AUTO end
h = io.open(rc, "w")
if h then h:write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")); h:close() end
