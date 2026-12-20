-- setup.lua : сделать команды ae, ae_test и ae_mod доступными из любой папки; автозапуск.
-- setup            — создать /home/bin/ae.lua, ae_test.lua, ae_mod.lua
-- setup autorun    — то же + запускать монитор сам при включении компьютера
-- setup noautorun  — убрать автозапуск
local fs = require("filesystem")
local mode = ...
fs.makeDirectory("/home/bin")
fs.makeDirectory("/home/ae/modules")
for _, n in ipairs({ "ae", "ae_test", "ae_mod" }) do
  local f = io.open("/home/bin/" .. n .. ".lua", "w")
  f:write('local f, e = loadfile("/home/ae/' .. n .. '.lua")\nif not f then error(e, 0) end\nreturn f(...)\n')
  f:close()
end
print("Команды ae, ae_test и ae_mod готовы (файлы в /home/bin).")
local rc = "/home/.shrc"
local lines, has = {}, false
local h = io.open(rc, "r")
if h then for l in h:lines() do if l == "ae" then has = true else lines[#lines + 1] = l end end; h:close() end
if mode == "autorun" then
  lines[#lines + 1] = "ae"; print("Автозапуск включён: монитор стартует при включении ПК.")
elseif mode == "noautorun" then print("Автозапуск выключен.")
elseif has then lines[#lines + 1] = "ae" end
h = io.open(rc, "w"); h:write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")); h:close()
