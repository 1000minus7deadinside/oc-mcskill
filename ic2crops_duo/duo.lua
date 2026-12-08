-- duo.lua : одна команда для обоих роботов пары. Смотрит роль в /home/duo/role.txt:
--   seed -> seed.lua (робот 1 «СЕМЕНА»),  weed -> weed.lua (робот 2 «ПОМОЩНИК»).
-- duo role seed | duo role weed — задать роль вручную.
local args = { ... }
local DIR = "/home/duo"
local function readRole()
  local f = io.open(DIR .. "/role.txt", "r")
  if not f then return nil end
  local s = (f:read("*a") or ""):gsub("%s", ""):lower(); f:close()
  if s == "seed" or s == "weed" then return s end
  return nil
end
if (args[1] or ""):lower() == "role" then
  local r = (args[2] or ""):lower()
  if r ~= "seed" and r ~= "weed" then
    print("Роль сейчас: " .. tostring(readRole() or "не задана"))
    print("duo role seed  — робот 1 «СЕМЕНА»;  duo role weed — робот 2 «ПОМОЩНИК»")
    return
  end
  local f = io.open(DIR .. "/role.txt", "w")
  if f then f:write(r .. "\n"); f:close() end
  print("Роль: " .. (r == "seed" and "робот 1 «СЕМЕНА»" or "робот 2 «ПОМОЩНИК»") .. ". Теперь: duo sethome")
  return
end
local role = readRole()
if not role then
  print("Роль робота не задана. Введи:")
  print("  duo role seed   — это робот 1 «СЕМЕНА» (у сундуков с семенами)")
  print("  duo role weed   — это робот 2 «ПОМОЩНИК» (с другой стороны поля)")
  return
end
local fn, err = loadfile(DIR .. "/" .. (role == "seed" and "seed.lua" or "weed.lua"))
if not fn then error(err, 0) end
return fn(table.unpack(args))
