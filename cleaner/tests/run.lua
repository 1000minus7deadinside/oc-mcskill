-- Юнит-тесты cleaner: защита путей, список, удаление, полная очистка.
-- Запуск: lua5.2 cleaner/tests/run.lua   или   lua5.3 cleaner/tests/run.lua

local function scriptDir()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then src = src:sub(2) end
  return src:match("^(.*)[/\\][^/\\]+$") or "."
end

local TESTDIR = scriptDir()
local ROOT = TESTDIR:match("^(.*)[/\\]tests$") or (TESTDIR .. "/..")

local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then
    passed = passed + 1
    io.write("OK   " .. name .. "\n")
  else
    failed = failed + 1
    io.write("FAIL " .. name)
    if detail ~= nil then io.write("  -- " .. tostring(detail)) end
    io.write("\n")
  end
end

local function slurp(p)
  local f = io.open(p, "r")
  if not f then return "" end
  local s = f:read("*a")
  f:close()
  return s or ""
end

-- McSkill OC: collectgarbage отсутствует и падает. Травим глобал до загрузки ядра.
_G.collectgarbage = function()
  error("attempt to call a nil value")
end

local core = dofile(ROOT .. "/core.lua")

---------------------------------------------------------------- mock FS
local function newMock(seed)
  local nodes = {}
  local function addDir(p) nodes[p] = { dir = true } end
  local function addFile(p, n) nodes[p] = { dir = false, size = n or 10 } end

  addDir("/"); addDir("/home"); addDir("/usr")
  addDir("/usr/bin"); addDir("/usr/lib"); addDir("/usr/man"); addDir("/usr/misc")
  addDir("/bin"); addDir("/boot"); addDir("/etc"); addDir("/lib"); addDir("/mnt"); addDir("/tmp")
  addFile("/init.lua", 817)
  addFile("/.prop", 100)
  addFile("/home/.shrc", 8)
  addFile("/home/.prop", 12)
  addFile("/bin/ls.lua", 40)
  addFile("/lib/filesystem.lua", 80)
  addFile("/usr/man/ls", 1599)
  addFile("/usr/man/sh", 2010)
  addFile("/usr/misc/greetings.txt", 2354)

  if seed then seed(addDir, addFile, nodes) end

  local function children(dir)
    local out = {}
    local prefix = dir == "/" and "/" or (dir .. "/")
    for p, _ in pairs(nodes) do
      if p ~= dir and p:sub(1, #prefix) == prefix then
        local rest = p:sub(#prefix + 1)
        if rest ~= "" and not rest:find("/", 1, true) then
          local name = rest
          if nodes[p] and nodes[p].dir then name = name .. "/" end
          out[#out + 1] = name
        end
      end
    end
    table.sort(out)
    local i = 0
    return function()
      i = i + 1
      return out[i]
    end
  end

  local mock = {
    nodes = nodes,
    exists = function(p) return nodes[p] ~= nil end,
    isDirectory = function(p) return nodes[p] and nodes[p].dir == true end,
    size = function(p) return nodes[p] and (nodes[p].size or 0) or 0 end,
    list = function(p) return children(p) end,
    remove = function(p)
      if not nodes[p] then return nil, "нет файла" end
      local kill = { p }
      if nodes[p].dir then
        local prefix = p .. "/"
        for q, _ in pairs(nodes) do
          if q:sub(1, #prefix) == prefix then kill[#kill + 1] = q end
        end
      end
      for i = 1, #kill do nodes[kill[i]] = nil end
      return true
    end,
  }
  return mock
end

local function listedMap(list)
  local by = {}
  for i = 1, #list do by[list[i].path] = list[i] end
  return by
end

---------------------------------------------------------------- исходники без collectgarbage
do
  local files = {
    ROOT .. "/core.lua",
    ROOT .. "/cleaner.lua",
    ROOT .. "/../install_cleaner.lua",
  }
  local found = {}
  for i = 1, #files do
    local src = slurp(files[i])
    if src:find("collectgarbage", 1, true) then found[#found + 1] = files[i] end
  end
  check("no collectgarbage in runtime files", #found == 0, table.concat(found, ","))
end

---------------------------------------------------------------- нормализация и защита
do
  check("norm strips trailing slash", core.normPath("/home/foo/") == "/home/foo")
  check("norm collapses slashes", core.normPath("/home//foo") == "/home/foo")
  check("norm resolves ..", core.normPath("/home/../bin/ls.lua") == "/bin/ls.lua")
  check("norm resolves nested ..", core.normPath("/usr/bin/../../etc/passwd") == "/etc/passwd")
  check("norm keeps root", core.normPath("/") == "/")
  check("norm adds leading slash", core.normPath("home/a") == "/home/a")

  local protected = {
    "/", "/.prop", "/bin", "/bin/ls.lua", "/boot", "/boot/00_base.lua",
    "/dev", "/etc", "/etc/motd", "/lib", "/lib/filesystem.lua", "/mnt", "/tmp",
    "/usr", "/usr/bin", "/usr/lib", "/usr/man", "/usr/misc",
    "/home", "/home/bin", "/init.lua", "/home/.shrc", "/home/.prop",
    "/home/cleaner", "/home/cleaner/core.lua", "/home/cleaner/cleaner.lua",
    "/usr/bin/cleaner", "/usr/bin/cleaner.lua", "/home/cleaner.lua",
    "/usr/man/ls", "/usr/misc/greetings.txt",
  }
  local allProt = true
  local badProt = nil
  for i = 1, #protected do
    if not core.isProtectedPath(protected[i]) then
      allProt = false
      badProt = protected[i]
      break
    end
  end
  check("OpenOS, containers and cleaner paths are protected", allProt, badProt)

  check("user file in /home is not protected", not core.isProtectedPath("/home/old_prog.lua"))
  check("user dir in /home is not protected", not core.isProtectedPath("/home/old_folder"))
  check("user file in /usr/bin is not protected", not core.isProtectedPath("/usr/bin/extra.lua"))
  check("user lib is not protected", not core.isProtectedPath("/usr/lib/mylib.lua"))
  check("user man page is not protected", not core.isProtectedPath("/usr/man/myprog"))
  check("traversal into /bin is protected", core.isProtectedPath("/home/../bin/ls.lua"))
  check("traversal into cleaner is protected", core.isProtectedPath("/home/foo/../cleaner/core.lua"))

  core.addSelfPath("/home/copied_cleaner.lua")
  check("runtime self path is protected", core.isProtectedPath("/home/copied_cleaner.lua"))
  core.resetSelfPaths()
  check("resetSelfPaths drops runtime self", not core.isProtectedPath("/home/copied_cleaner.lua"))
end

---------------------------------------------------------------- размеры
do
  check("size bytes", core.formatSize(512) == "512 Б")
  check("size KB", core.formatSize(2048):find("КБ", 1, true) ~= nil, core.formatSize(2048))
  check("size MB", core.formatSize(2 * 1024 * 1024):find("МБ", 1, true) ~= nil, core.formatSize(2 * 1024 * 1024))
end

---------------------------------------------------------------- список
local mock
do
  mock = newMock(function(addDir, addFile)
    addDir("/home/cleaner")
    addFile("/home/cleaner/core.lua", 100)
    addFile("/home/cleaner/cleaner.lua", 200)
    addFile("/home/cleaner.lua", 50)
    addFile("/usr/bin/cleaner.lua", 40)
    addFile("/usr/bin/cleaner", 40)
    addDir("/home/bin")
    addFile("/home/bin/shop.lua", 80)
    addFile("/home/old_prog.lua", 1500)
    addDir("/home/old_folder")
    addFile("/home/old_folder/a.lua", 50)
    addFile("/home/old_folder/b.lua", 70)
    addDir("/home/old_folder/nested")
    addFile("/home/old_folder/nested/c.lua", 30)
    addFile("/usr/bin/extra.lua", 300)
    addFile("/usr/lib/mylib.lua", 120)
    addDir("/usr/lib/pkg")
    addFile("/usr/lib/pkg/init.lua", 90)
    addFile("/usr/man/myprog", 44)
    addFile("/usr/misc/userdata.txt", 16)
    addFile("/usr/loose.txt", 11)
  end)

  check("recursive dir size", core.pathSize(mock, "/home/old_folder") == 150,
    tostring(core.pathSize(mock, "/home/old_folder")))
  check("nested lib dir size", core.pathSize(mock, "/usr/lib/pkg") == 90)

  local list = core.listUserItems(mock)
  local by = listedMap(list)

  check("lists /home user file", by["/home/old_prog.lua"] ~= nil)
  check("lists /home user folder", by["/home/old_folder"] and by["/home/old_folder"].kind == "dir")
  check("folder size is recursive", by["/home/old_folder"] and by["/home/old_folder"].size == 150,
    by["/home/old_folder"] and by["/home/old_folder"].size)
  check("lists /usr/bin user file", by["/usr/bin/extra.lua"] ~= nil)
  check("lists /usr/lib user file", by["/usr/lib/mylib.lua"] ~= nil)
  check("lists /usr/lib user folder", by["/usr/lib/pkg"] and by["/usr/lib/pkg"].kind == "dir")
  check("lists /usr/man user page", by["/usr/man/myprog"] ~= nil)
  check("lists /usr/misc user file", by["/usr/misc/userdata.txt"] ~= nil)
  check("lists /usr loose file", by["/usr/loose.txt"] ~= nil)
  check("lists /home/bin launcher", by["/home/bin/shop.lua"] ~= nil)

  check("hides /home/cleaner", by["/home/cleaner"] == nil and by["/home/cleaner/core.lua"] == nil)
  check("hides cleaner launchers", by["/usr/bin/cleaner.lua"] == nil and by["/usr/bin/cleaner"] == nil
    and by["/home/cleaner.lua"] == nil)
  check("hides OpenOS files", by["/bin/ls.lua"] == nil and by["/init.lua"] == nil
    and by["/home/.shrc"] == nil and by["/home/.prop"] == nil)
  check("hides OpenOS man and greetings", by["/usr/man/ls"] == nil and by["/usr/misc/greetings.txt"] == nil)
  check("does not list container dirs", by["/home"] == nil and by["/usr"] == nil
    and by["/usr/bin"] == nil and by["/usr/lib"] == nil and by["/home/bin"] == nil)

  local row = core.rowText(by["/home/old_prog.lua"])
  check("row shows [файл], path, size",
    row:find("[файл]", 1, true) and row:find("/home/old_prog.lua", 1, true) and row:find("КБ", 1, true),
    row)
  local rowDir = core.rowText(by["/home/old_folder"])
  check("row shows [папка]", rowDir:find("[папка]", 1, true) ~= nil, rowDir)
  check("confirm text", core.confirmDeleteText("/home/old_prog.lua") == "Точно удалить /home/old_prog.lua?")
  check("wipe confirm text",
    core.confirmWipeText(3):find("Точно удалить ВСЕ 3 программ/файлов?", 1, true)
      and core.confirmWipeText(3):find("Останутся только OpenOS и cleaner.", 1, true),
    core.confirmWipeText(3))
end

---------------------------------------------------------------- прямое удаление защищённых путей
do
  local blocked, why = core.removeUserItem("/home/cleaner", mock)
  check("refuse delete /home/cleaner", blocked == false and mock.exists("/home/cleaner"), why)
  local b2 = core.removeUserItem("/usr/bin/cleaner.lua", mock)
  check("refuse delete cleaner.lua launcher", b2 == false and mock.exists("/usr/bin/cleaner.lua"))
  local b3 = core.removeUserItem("/bin/ls.lua", mock)
  check("refuse delete system file", b3 == false and mock.exists("/bin/ls.lua"))
  local b4 = core.removeUserItem("/home", mock)
  check("refuse delete /home", b4 == false and mock.exists("/home"))
  local b5 = core.removeUserItem("/usr", mock)
  check("refuse delete /usr", b5 == false and mock.exists("/usr"))
  local b6 = core.removeUserItem("/usr/bin", mock)
  check("refuse delete /usr/bin", b6 == false and mock.exists("/usr/bin"))
  local b7 = core.removeUserItem("/usr/lib", mock)
  check("refuse delete /usr/lib", b7 == false and mock.exists("/usr/lib"))
  local b8 = core.removeUserItem("/home/.shrc", mock)
  check("refuse delete /home/.shrc", b8 == false and mock.exists("/home/.shrc"))
  local b9 = core.removeUserItem("/init.lua", mock)
  check("refuse delete /init.lua", b9 == false and mock.exists("/init.lua"))
  local b10 = core.removeUserItem("/usr/man/ls", mock)
  check("refuse delete OpenOS man page", b10 == false and mock.exists("/usr/man/ls"))
  local b11 = core.removeUserItem("/home/../bin/ls.lua", mock)
  check("refuse delete via .. traversal", b11 == false and mock.exists("/bin/ls.lua"))
  local b12 = core.removeUserItem("/home/cleaner/core.lua", mock)
  check("refuse delete file inside cleaner", b12 == false and mock.exists("/home/cleaner/core.lua"))
end

---------------------------------------------------------------- выборочное удаление
do
  local ok, err = core.removeUserItem("/home/old_prog.lua", mock)
  check("delete single file", ok == true and not mock.exists("/home/old_prog.lua"), err)
  local list = listedMap(core.listUserItems(mock))
  check("deleted file disappears from list", list["/home/old_prog.lua"] == nil)

  local ok2, err2 = core.removeUserItem("/home/old_folder", mock)
  check("delete folder recursively", ok2 == true
    and not mock.exists("/home/old_folder")
    and not mock.exists("/home/old_folder/a.lua")
    and not mock.exists("/home/old_folder/nested/c.lua"), err2)
  check("OpenOS still present after selective delete",
    mock.exists("/bin/ls.lua") and mock.exists("/home/.shrc") and mock.exists("/usr/man/ls")
      and mock.exists("/home/cleaner/core.lua"))
end

---------------------------------------------------------------- полная очистка
do
  local wipeMock = newMock(function(addDir, addFile)
    addDir("/home/cleaner")
    addFile("/home/cleaner/core.lua", 100)
    addFile("/home/cleaner/cleaner.lua", 200)
    addFile("/usr/bin/cleaner.lua", 40)
    addFile("/home/old_prog.lua", 1500)
    addDir("/home/ae")
    addFile("/home/ae/ae.lua", 100)
    addFile("/usr/bin/extra.lua", 300)
    addFile("/usr/lib/mylib.lua", 120)
    addDir("/home/bin")
    addFile("/home/bin/shop.lua", 80)
    addFile("/usr/man/myprog", 20)
    addFile("/usr/misc/userdata.txt", 9)
  end)

  local before = core.listUserItems(wipeMock)
  check("wipe fixture has user items", #before >= 6, tostring(#before))

  local deleted, failed, total = core.wipeAll(wipeMock)
  check("wipeAll deletes every listed item", deleted == total and #failed == 0,
    "deleted=" .. tostring(deleted) .. " total=" .. tostring(total) .. " fail=" .. tostring(failed[1]))

  local after = core.listUserItems(wipeMock)
  check("list empty after wipe", #after == 0, tostring(#after))

  check("wipe preserves OpenOS",
    wipeMock.exists("/bin/ls.lua") and wipeMock.exists("/lib/filesystem.lua")
      and wipeMock.exists("/init.lua") and wipeMock.exists("/home/.shrc")
      and wipeMock.exists("/home/.prop") and wipeMock.exists("/usr/man/ls")
      and wipeMock.exists("/usr/misc/greetings.txt")
      and wipeMock.exists("/home") and wipeMock.exists("/usr")
      and wipeMock.exists("/usr/bin") and wipeMock.exists("/usr/lib")
      and wipeMock.exists("/usr/man") and wipeMock.exists("/usr/misc"))
  check("wipe preserves cleaner",
    wipeMock.exists("/home/cleaner") and wipeMock.exists("/home/cleaner/core.lua")
      and wipeMock.exists("/home/cleaner/cleaner.lua")
      and wipeMock.exists("/usr/bin/cleaner.lua"))
  check("wipe removed user programs",
    not wipeMock.exists("/home/old_prog.lua") and not wipeMock.exists("/home/ae")
      and not wipeMock.exists("/usr/bin/extra.lua") and not wipeMock.exists("/usr/lib/mylib.lua")
      and not wipeMock.exists("/home/bin/shop.lua") and not wipeMock.exists("/usr/man/myprog"))
end

---------------------------------------------------------------- отравленный collectgarbage во время работы
do
  local m = newMock(function(addDir, addFile)
    addFile("/home/x.lua", 10)
    addDir("/home/cleaner")
    addFile("/home/cleaner/core.lua", 1)
  end)
  local ok, err = pcall(function()
    local list = core.listUserItems(m)
    core.removeUserItem("/home/x.lua", m)
    core.wipeAll(m)
    return list
  end)
  check("core works with poisoned collectgarbage", ok == true, err)
end

io.write(string.format("\n%d OK, %d FAIL\n", passed, failed))
if failed > 0 then os.exit(1) end
