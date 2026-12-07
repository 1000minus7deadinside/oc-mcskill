-- ic2crops_test.lua : проверка робота и автоматическое определение режима (ПОЛНЫЙ / РЕЗЕРВНЫЙ).
local args = { ... }
local fn, err = loadfile("/home/crops/crops.lua")
if not fn then fn, err = loadfile("crops.lua") end
if not fn then print("Нет /home/crops/crops.lua: " .. tostring(err)); return end
fn("test", args[1])
