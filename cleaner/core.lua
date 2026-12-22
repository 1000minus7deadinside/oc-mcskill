-- core.lua : сканирование, защита путей и удаление пользовательских файлов.
-- Без вызовов OpenComputers GUI: модуль можно гонять юнит-тестами на обычной Lua.
local C = {}

C.VERSION = "1.0.0"

-- Каталоги, которые сами по себе никогда не удаляются: только содержимое.
C.SCAN_ROOTS = { "/home", "/usr", "/usr/bin", "/usr/lib", "/usr/man", "/usr/misc" }
C.HOME_BIN = "/home/bin"

-- Точные системные пути OpenOS и контейнеры пользовательских каталогов.
local PROTECTED_EXACT = {
  ["/"] = true,
  ["/.prop"] = true,
  ["/bin"] = true,
  ["/boot"] = true,
  ["/dev"] = true,
  ["/etc"] = true,
  ["/lib"] = true,
  ["/mnt"] = true,
  ["/tmp"] = true,
  ["/usr"] = true,
  ["/usr/bin"] = true,
  ["/usr/lib"] = true,
  ["/usr/man"] = true,
  ["/usr/misc"] = true,
  ["/home"] = true,
  ["/home/bin"] = true,
  ["/init.lua"] = true,
  ["/home/.shrc"] = true,
  ["/home/.prop"] = true,
  ["/autorun.lua"] = true,
}

-- Всё дерево этих путей — OpenOS, его нельзя ни показать, ни удалить.
local PROTECTED_PREFIX = {
  "/bin", "/boot", "/dev", "/etc", "/lib", "/mnt", "/tmp",
}

-- Штатные файлы OpenOS внутри /usr (их нельзя считать пользовательскими).
local OPENOS_USR_FILES = {
  ["/usr/misc/greetings.txt"] = true,
}

-- Страницы man, которые ставит OpenOS 1.7.10.
local OPENOS_MAN = {
  address = true, alias = true, cat = true, cd = true, clear = true, cp = true,
  date = true, df = true, dmesg = true, echo = true, edit = true, grep = true,
  head = true, hostname = true, install = true, label = true, less = true,
  ln = true, ls = true, lshw = true, lua = true, man = true, mkdir = true,
  more = true, mount = true, mv = true, pastebin = true, primary = true,
  pwd = true, rc = true, reboot = true, redstone = true, resolution = true,
  rm = true, rmdir = true, set = true, sh = true, shutdown = true,
  umount = true, unalias = true, unset = true, uptime = true, useradd = true,
  userdel = true, wget = true, which = true, yes = true,
}

-- Сам cleaner: каталог установки и известные точки запуска.
local SELF_EXACT = {
  ["/home/cleaner"] = true,
  ["/home/cleaner.lua"] = true,
  ["/usr/bin/cleaner"] = true,
  ["/usr/bin/cleaner.lua"] = true,
  ["/home/bin/cleaner"] = true,
  ["/home/bin/cleaner.lua"] = true,
}
local SELF_PREFIX = { "/home/cleaner" }

local extraSelf = {}

local function underPrefix(path, prefix)
  return path == prefix or path:sub(1, #prefix + 1) == prefix .. "/"
end

function C.normPath(path)
  path = tostring(path or ""):gsub("\\", "/")
  if path:sub(1, 1) ~= "/" then path = "/" .. path end
  path = path:gsub("/+", "/")
  local parts = {}
  for seg in path:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 then table.remove(parts) end
    elseif seg ~= "." and seg ~= "" then
      parts[#parts + 1] = seg
    end
  end
  if #parts == 0 then return "/" end
  return "/" .. table.concat(parts, "/")
end

function C.addSelfPath(path)
  path = C.normPath(path)
  if path == "/" then return end
  extraSelf[path] = true
end

function C.resetSelfPaths()
  extraSelf = {}
end

local function isSelfPath(path)
  if SELF_EXACT[path] then return true end
  for i = 1, #SELF_PREFIX do
    if underPrefix(path, SELF_PREFIX[i]) then return true end
  end
  if extraSelf[path] then return true end
  for selfPath, _ in pairs(extraSelf) do
    if underPrefix(path, selfPath) then return true end
  end
  return false
end

local function isOpenOsUsrFile(path)
  if OPENOS_USR_FILES[path] then return true end
  local man = path:match("^/usr/man/([^/]+)$")
  if man and OPENOS_MAN[man] then return true end
  return false
end

function C.isProtectedPath(path)
  path = C.normPath(path)
  if PROTECTED_EXACT[path] then return true end
  if isSelfPath(path) then return true end
  if isOpenOsUsrFile(path) then return true end
  for i = 1, #PROTECTED_PREFIX do
    if underPrefix(path, PROTECTED_PREFIX[i]) then return true end
  end
  -- Разрешены только пользовательские деревья внутри /home и /usr.
  local underHome = underPrefix(path, "/home") and path ~= "/home"
  local underUsr = underPrefix(path, "/usr") and path ~= "/usr"
  if not underHome and not underUsr then return true end
  return false
end

function C.formatSize(n)
  n = math.floor(tonumber(n) or 0)
  if n < 0 then n = 0 end
  if n < 1024 then return tostring(n) .. " Б" end
  if n < 1024 * 1024 then
    local kb = n / 1024
    if kb < 10 then return string.format("%.1f КБ", kb) end
    return tostring(math.floor(kb + 0.5)) .. " КБ"
  end
  local mb = n / (1024 * 1024)
  if mb < 10 then return string.format("%.1f МБ", mb) end
  return tostring(math.floor(mb + 0.5)) .. " МБ"
end

local function fsOf(fsApi)
  if fsApi then return fsApi end
  local ok, lib = pcall(require, "filesystem")
  if ok then return lib end
  return nil
end

local function stripName(name)
  name = tostring(name or ""):gsub("/+$", "")
  if name == "" or name == "." or name == ".." then return nil end
  return name
end

local function eachName(iter, fn)
  if type(iter) == "function" then
    for name in iter do fn(name) end
  elseif type(iter) == "table" then
    for i = 1, #iter do fn(iter[i]) end
  end
end

local function exists(fsApi, path)
  if not fsApi or not fsApi.exists then return false end
  local ok, v = pcall(fsApi.exists, path)
  return ok and v and true or false
end

local function isDir(fsApi, path)
  if not fsApi or not fsApi.isDirectory then return false end
  local ok, v = pcall(fsApi.isDirectory, path)
  return ok and v and true or false
end

function C.pathSize(fsApi, path, depth)
  fsApi = fsOf(fsApi)
  path = C.normPath(path)
  depth = depth or 0
  if not fsApi or depth > 32 then return 0 end
  if isDir(fsApi, path) then
    local total, n = 0, 0
    local okl, iter = pcall(fsApi.list, path)
    if okl and iter then
      eachName(iter, function(name)
        name = stripName(name)
        if name then
          n = n + 1
          total = total + C.pathSize(fsApi, path .. "/" .. name, depth + 1)
          if n % 40 == 0 and os.sleep then os.sleep(0) end
        end
      end)
    end
    return total
  end
  if fsApi.size then
    local oks, sz = pcall(fsApi.size, path)
    if oks then return tonumber(sz) or 0 end
  end
  return 0
end

local function addChildren(fsApi, dir, out, seen, skipDirs)
  if not exists(fsApi, dir) or not isDir(fsApi, dir) then return end
  local okl, iter = pcall(fsApi.list, dir)
  if not okl or not iter then return end
  eachName(iter, function(name)
    name = stripName(name)
    if not name then return end
    if skipDirs and skipDirs[name] then return end
    local path = C.normPath(dir .. "/" .. name)
    if seen[path] or C.isProtectedPath(path) then return end
    seen[path] = true
    local dirFlag = isDir(fsApi, path)
    out[#out + 1] = {
      path = path,
      name = name,
      kind = dirFlag and "dir" or "file",
      size = C.pathSize(fsApi, path),
    }
  end)
end

function C.listUserItems(fsApi)
  fsApi = fsOf(fsApi)
  local out, seen = {}, {}
  if not fsApi then return out end
  addChildren(fsApi, "/home", out, seen, { bin = true })
  if exists(fsApi, C.HOME_BIN) then
    addChildren(fsApi, C.HOME_BIN, out, seen)
  end
  addChildren(fsApi, "/usr", out, seen, { bin = true, lib = true, man = true, misc = true })
  addChildren(fsApi, "/usr/bin", out, seen)
  addChildren(fsApi, "/usr/lib", out, seen)
  addChildren(fsApi, "/usr/man", out, seen)
  addChildren(fsApi, "/usr/misc", out, seen)
  table.sort(out, function(a, b)
    if a.kind ~= b.kind then return a.kind == "dir" end
    return a.path < b.path
  end)
  return out
end

function C.rowText(entry)
  if not entry then return "" end
  local tag = (entry.kind == "dir") and "[папка]" or "[файл]"
  return tag .. "  " .. tostring(entry.path) .. "  " .. C.formatSize(entry.size)
end

function C.confirmDeleteText(path)
  return "Точно удалить " .. tostring(path) .. "?"
end

function C.confirmWipeText(n)
  n = math.floor(tonumber(n) or 0)
  return "Точно удалить ВСЕ " .. tostring(n) .. " программ/файлов? Останутся только OpenOS и cleaner."
end

local function removeRecursive(fsApi, path)
  path = C.normPath(path)
  if C.isProtectedPath(path) then
    return false, "защищённый путь: " .. path
  end
  if not exists(fsApi, path) then return true end
  if isDir(fsApi, path) then
    local names = {}
    local okl, iter = pcall(fsApi.list, path)
    if okl and iter then
      eachName(iter, function(name)
        name = stripName(name)
        if name then names[#names + 1] = name end
      end)
    end
    for i = 1, #names do
      local child = C.normPath(path .. "/" .. names[i])
      if C.isProtectedPath(child) then
        return false, "внутри есть защищённый путь: " .. child
      end
      local ok, err = removeRecursive(fsApi, child)
      if not ok then return false, err end
    end
  end
  local ok, err = fsApi.remove(path)
  if exists(fsApi, path) then
    return false, tostring(err or "не удалось удалить")
  end
  if ok == false then return false, tostring(err or "ошибка удаления") end
  return true
end

function C.removeUserItem(path, fsApi)
  fsApi = fsOf(fsApi)
  path = C.normPath(path)
  if not fsApi then return false, "нет filesystem" end
  if C.isProtectedPath(path) then return false, "защищённый путь: " .. path end
  if not exists(fsApi, path) then return false, "нет такого пути" end
  -- Сначала пробуем штатный recursive remove OpenOS, затем дочищаем вручную.
  local ok, err = pcall(fsApi.remove, path)
  if exists(fsApi, path) then
    local rok, rerr = removeRecursive(fsApi, path)
    if not rok then return false, rerr end
  elseif not ok then
    return false, tostring(err)
  elseif err == false then
    return false, "ошибка удаления"
  end
  if exists(fsApi, path) then
    return false, "путь всё ещё существует"
  end
  return true
end

function C.wipeAll(fsApi)
  fsApi = fsOf(fsApi)
  local list = C.listUserItems(fsApi)
  local deleted, failed = 0, {}
  for i = 1, #list do
    local path = list[i].path
    if C.isProtectedPath(path) then
      failed[#failed + 1] = path .. ": защищённый путь"
    else
      local ok, err = C.removeUserItem(path, fsApi)
      if ok then
        deleted = deleted + 1
      else
        failed[#failed + 1] = path .. ": " .. tostring(err)
      end
    end
    if i % 8 == 0 and os.sleep then os.sleep(0) end
  end
  return deleted, failed, #list
end

return C
