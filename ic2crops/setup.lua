-- setup.lua : команды crops, ic2crops_test и crop_probe из любой папки; автозапуск.
-- setup            — создать /home/bin/crops.lua, /home/bin/ic2crops_test.lua, /home/bin/crop_probe.lua
-- setup autorun    — то же + при включении робота запускать /home/crops/run.lua (crops run auto с перезапуском после сбоя)
-- setup noautorun  — убрать автозапуск
local fs = require("filesystem")
local mode = ...
fs.makeDirectory("/home/bin")
for _, n in ipairs({ "crops", "ic2crops_test", "crop_probe" }) do
  local f = io.open("/home/bin/" .. n .. ".lua", "w")
  if f then
    f:write('local f, e = loadfile("/home/crops/' .. n .. '.lua")\nif not f then error(e, 0) end\nreturn f(...)\n')
    f:close()
  end
end
print("Команды crops, ic2crops_test и crop_probe готовы (файлы в /home/bin).")
local rc = "/home/.shrc"
local AUTO = "/home/crops/run.lua"
local OLD = { ["crops run"] = true, ["crops run auto"] = true, [AUTO] = true }  -- строки старых версий тоже убираем
local lines, has = {}, false
local h = io.open(rc, "r")
if h then for l in h:lines() do if OLD[l] then has = true else lines[#lines + 1] = l end end; h:close() end
if mode == "autorun" then
  lines[#lines + 1] = AUTO; print("Автозапуск включён: робот начнёт работу при включении.")
elseif mode == "noautorun" then print("Автозапуск выключен.")
elseif has then lines[#lines + 1] = AUTO end
h = io.open(rc, "w")
if h then h:write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")); h:close() end
