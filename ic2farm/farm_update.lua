-- farm_update.lua : ic2farm — безопасное обновление файлов (ПК и роботы). OpenComputers 1.7.10, Lua 5.2/5.3.
-- Манифест (manifest.txt):  первая строка «version X.Y.Z», дальше «путь размер сумма роли» (роли: p — ПК, r — робот,
-- b — загрузчик boot.lua: ставит только установщик, по сети не обновляется). Сумма — Adler-32 (как zlib.adler32).
-- Порядок: файлы пишутся в new/, проверяются (размер, сумма, Lua-синтаксис), старые копируются в old/,
-- новые встают на место, пишется upd.flag (state=trial). boot.lua после 3 неудачных запусков возвращает old/.
local fs = require("filesystem")
local M = {}
M.VERSION = "1.1.0"

-- Adler-32 без битовых операций (работает и в Lua 5.2, и в 5.3). yield() — чтобы OC не ругался на долгий счёт.
function M.adler(s, a, b, yield)
  a, b = a or 1, b or 0
  local MOD = 65521
  local n = #s
  local i = 1
  while i <= n do
    local j = math.min(n, i + 3799)
    local bytes = { s:byte(i, j) }
    for k = 1, #bytes do
      a = a + bytes[k]
      b = b + a
    end
    a, b = a % MOD, b % MOD
    i = j + 1
    if yield then yield() end
  end
  return a, b
end
function M.sum(s, yield) local a, b = M.adler(s, 1, 0, yield); return b * 65536 + a end
function M.fileSum(path, yield)
  local f = io.open(path, "rb")
  if not f then return nil end
  local a, b, size = 1, 0, 0
  while true do
    local chunk = f:read(8192)
    if not chunk then break end
    size = size + #chunk
    a, b = M.adler(chunk, a, b, yield)
  end
  f:close()
  return b * 65536 + a, size
end

function M.parseManifest(text)
  if type(text) ~= "string" then return nil, "пустой манифест" end
  local v = text:match("^%s*version%s+([%w%.%-]+)")
  if not v then return nil, "нет строки version" end
  local files = {}
  for line in text:gmatch("[^\r\n]+") do
    local p, s, c, r = line:match("^([%w_/%.%-]+)%s+(%d+)%s+(%d+)%s+([prb]+)%s*$")
    if p then
      if p:find("%.%.") or p:sub(1, 1) == "/" then return nil, "плохой путь " .. p end
      files[#files + 1] = { p = p, s = tonumber(s), c = tonumber(c), r = r }
    end
  end
  if #files == 0 then return nil, "в манифесте нет файлов" end
  return { v = v, files = files }
end
function M.readManifest(home)
  local f = io.open(home .. "/manifest.txt", "r")
  if not f then return nil end
  local t = f:read("*a"); f:close()
  return M.parseManifest(t)
end
function M.writeManifest(home, v, files)
  local lines = { "version " .. v }
  for _, e in ipairs(files) do lines[#lines + 1] = string.format("%s %d %d %s", e.p, e.s, e.c, e.r or "pr") end
  local f = io.open(home .. "/manifest.txt.tmp", "w")
  if not f then return false end
  f:write(table.concat(lines, "\n") .. "\n"); f:close()
  if fs.exists(home .. "/manifest.txt") then fs.remove(home .. "/manifest.txt") end
  return fs.rename(home .. "/manifest.txt.tmp", home .. "/manifest.txt")
end
-- файлы для роли ("p" или "r"); загрузчик (b) — никогда
function M.forRole(man, role)
  local t = {}
  for _, e in ipairs(man.files) do if e.r:find(role, 1, true) and not e.r:find("b", 1, true) then t[#t + 1] = e end end
  return t
end
-- что изменилось по сравнению с установленным
function M.changed(home, list, yield)
  local need = {}
  for _, e in ipairs(list) do
    local c, s = M.fileSum(home .. "/" .. e.p, yield)
    if c ~= e.c or s ~= e.s then need[#need + 1] = e end
  end
  return need
end

local function mkdirs(path)
  local dir = path:match("^(.*)/[^/]+$")
  if dir and dir ~= "" and not fs.exists(dir) then fs.makeDirectory(dir) end
end
M.mkdirs = mkdirs
local function copy(a, b)
  local f = io.open(a, "rb"); if not f then return false end
  local d = f:read("*a"); f:close()
  mkdirs(b)
  local g = io.open(b, "wb"); if not g then return false end
  g:write(d); g:close()
  return true
end
M.copy = copy
-- удалить папку со всем содержимым (не полагаемся на то, что fs.remove удаляет папки рекурсивно)
local function rmTree(p)
  if not fs.exists(p) then return end
  if fs.isDirectory(p) and fs.list then
    local names = {}
    local ok, it = pcall(fs.list, p)
    if ok and it then for name in it do names[#names + 1] = (name:gsub("/$", "")) end end
    for _, name in ipairs(names) do rmTree(p .. "/" .. name) end
  end
  fs.remove(p)
end
M.rmTree = rmTree

-- проверка файла в new/: размер, сумма, синтаксис Lua
function M.checkNew(home, e, yield)
  local p = home .. "/new/" .. e.p
  local c, s = M.fileSum(p, yield)
  if not c then return false, "нет файла " .. e.p end
  if s ~= e.s then return false, e.p .. ": размер " .. tostring(s) .. " вместо " .. e.s end
  if c ~= e.c then return false, e.p .. ": не та контрольная сумма (файл повреждён)" end
  if e.p:match("%.lua$") then
    local f = io.open(p, "r"); local src = f:read("*a"); f:close()
    local fn, err = load(src, "=" .. e.p, "t", {})
    if not fn then return false, e.p .. ": ошибка Lua: " .. tostring(err) end
  end
  return true
end

-- свободное место на диске с home (байт) или nil
function M.freeSpace(home)
  local ok, proxy = pcall(fs.get, home)
  if not ok or not proxy then return nil end
  local okT, total = pcall(proxy.spaceTotal)
  local okU, used = pcall(proxy.spaceUsed)
  if okT and okU and tonumber(total) and tonumber(used) then return total - used end
  return nil
end

-- поставить файлы из new/ (уже проверены). list — что ставим; man — полный новый манифест (для manifest.txt)
function M.apply(home, list, newV, prevV, fullList)
  rmTree(home .. "/old")
  fs.makeDirectory(home .. "/old")
  local done = {}
  for _, e in ipairs(list) do
    local cur = home .. "/" .. e.p
    if fs.exists(cur) then
      if not copy(cur, home .. "/old/" .. e.p) then return false, "не скопировать в old/: " .. e.p end
    end
    done[#done + 1] = e.p
  end
  -- старый манифест — тоже в old/ (откат вернёт и его)
  if fs.exists(home .. "/manifest.txt") then copy(home .. "/manifest.txt", home .. "/old/manifest.txt") end
  local f = io.open(home .. "/old/list.txt", "w")
  if f then f:write(table.concat(done, "\n")); f:close() end
  for _, e in ipairs(list) do
    local cur = home .. "/" .. e.p
    mkdirs(cur)
    if fs.exists(cur) then fs.remove(cur) end
    if not fs.rename(home .. "/new/" .. e.p, cur) then
      if not copy(home .. "/new/" .. e.p, cur) then return false, "не поставить " .. e.p end
    end
  end
  if fullList then M.writeManifest(home, newV, fullList) end
  local g = io.open(home .. "/upd.flag", "w")
  if g then g:write("trial 0 " .. tostring(newV) .. " " .. tostring(prevV)); g:close() end
  rmTree(home .. "/new")
  return true
end

-- откат: вернуть файлы из old/ (то же умеет boot.lua сам)
function M.rollback(home, why)
  local f = io.open(home .. "/old/list.txt", "r")
  if not f then return false, "нет old/ — откатывать нечего" end
  local list = f:read("*a"); f:close()
  for p in list:gmatch("[^\n]+") do
    if fs.exists(home .. "/old/" .. p) then copy(home .. "/old/" .. p, home .. "/" .. p) end
  end
  if fs.exists(home .. "/old/manifest.txt") then copy(home .. "/old/manifest.txt", home .. "/manifest.txt") end
  if fs.exists(home .. "/upd.flag") then fs.remove(home .. "/upd.flag") end
  local g = io.open(home .. "/upd.result", "w")
  if g then g:write("rollback " .. tostring(why or "")); g:close() end
  return true
end

-- состояние после перезагрузки: nil | { state, tries, v, prev }
function M.flag(home)
  local f = io.open(home .. "/upd.flag", "r")
  if not f then return nil end
  local s = f:read("*a") or ""; f:close()
  local st, tries, v, prev = s:match("^(%a+)%s+(%d+)%s+(%S+)%s+(%S+)")
  if not st then return nil end
  return { state = st, tries = tonumber(tries), v = v, prev = prev }
end
-- новая версия запустилась и работает — пометить «хорошая»
function M.markGood(home)
  local fl = M.flag(home)
  if not fl then return nil end
  fs.remove(home .. "/upd.flag")
  return fl
end
-- итог прошлого обновления (один раз): "ok X" | "rollback причина"
function M.takeResult(home)
  local f = io.open(home .. "/upd.result", "r")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  fs.remove(home .. "/upd.result")
  return s
end

return M
