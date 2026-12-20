-- setup.lua робота: команды agent и rget из любой папки.
local fs = require("filesystem")
local mode = ...
fs.makeDirectory("/home/bin")
fs.makeDirectory("/home/rprog")
fs.makeDirectory("/home/ae_robot")
local function wrap(name, path)
  local f = io.open("/home/bin/" .. name .. ".lua", "w")
  f:write('local f, e = loadfile("' .. path .. '")\nif not f then error(e, 0) end\nreturn f(...)\n')
  f:close()
end
wrap("agent", "/home/ae_robot/agent.lua")
wrap("rget", "/home/ae_robot/rget.lua")
print("Команды agent и rget готовы.")
local rc = "/home/.shrc"
local lines, has = {}, false
local h = io.open(rc, "r")
if h then for l in h:lines() do if l == "agent" then has = true else lines[#lines + 1] = l end end; h:close() end
if mode == "autorun" then
  lines[#lines + 1] = "agent"; print("Автозапуск агента включён.")
elseif mode == "noautorun" then print("Автозапуск выключен.")
elseif has then lines[#lines + 1] = "agent" end
h = io.open(rc, "w"); h:write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")); h:close()
