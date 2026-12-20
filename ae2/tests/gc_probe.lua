-- Разделы меню при отсутствующем collectgarbage: foreachItem/listItems/refreshLists не должны падать.
local ROOT = arg[1] or "ae2"

_G.collectgarbage = function()
  error("attempt to call a nil value", 0)
end

local utf8_len = function(s)
  s = tostring(s or ""); local n, i = 0, 1
  while i <= #s do
    local c = s:byte(i)
    i = i + ((c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1); n = n + 1
  end
  return n
end
local function utf8_sub(s, i, j)
  s = tostring(s or "")
  i = i or 1; j = j or utf8_len(s)
  local pos, idx, startb, endb = 1, 1, nil, #s
  while pos <= #s do
    if idx == i then startb = pos end
    local c = s:byte(pos)
    local step = (c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1
    if idx == j then endb = pos + step - 1; break end
    pos = pos + step; idx = idx + 1
  end
  if not startb then return "" end
  return s:sub(startb, endb)
end

local W, H = 160, 50
local cells = {}
local function ensure(y)
  cells[y] = cells[y] or {}
  return cells[y]
end
local gpuAddr, screenAddr, meAddr = "gpu-1", "screen-1", "me-1"
local gpu = {
  address = gpuAddr,
  getScreen = function() return screenAddr end,
  bind = function() return true end,
  getResolution = function() return W, H end,
  maxResolution = function() return W, H end,
  setResolution = function(a, b, c)
    local w, h = a, b
    if type(a) ~= "number" then w, h = b, c end
    W, H = w or W, h or H
    return W, H
  end,
  getDepth = function() return 8 end,
  setBackground = function() end,
  setForeground = function() end,
  fill = function(x, y, w, h, ch)
    for yy = y, y + h - 1 do
      local row = ensure(yy)
      for xx = x, x + w - 1 do row[xx] = ch or " " end
    end
  end,
  set = function(x, y, s)
    local row = ensure(y)
    local n = utf8_len(s)
    for k = 1, n do row[x + k - 1] = utf8_sub(s, k, k) end
  end,
}

local itemsDump = {
  { name = "minecraft:stone", damage = 0, label = "Камень", size = 64, isCraftable = true },
  { name = "minecraft:dirt", damage = 0, label = "Земля", size = 16, isCraftable = false },
}
itemsDump.n = 2
local craftDump = {
  { getItemStack = function() return { name = "minecraft:stone", damage = 0, label = "Камень", size = 1 } end },
}
craftDump.n = 1

local log = { fullItems = 0, fullCraft = 0 }
local me = {
  address = meAddr,
  getItemsInNetwork = function(filter)
    if filter == nil then log.fullItems = log.fullItems + 1 end
    local t = { n = itemsDump.n }
    for i = 1, itemsDump.n do
      local s = itemsDump[i]
      t[i] = { name = s.name, damage = s.damage, label = s.label, size = s.size, isCraftable = s.isCraftable }
    end
    return t
  end,
  getCraftables = function(filter)
    if filter == nil then log.fullCraft = log.fullCraft + 1 end
    return craftDump
  end,
  getCpus = function() return {} end,
  getFluidsInNetwork = function() return {} end,
  getStoredPower = function() return 1000 end,
  getMaxStoredPower = function() return 10000 end,
  getAvgPowerUsage = function() return 1 end,
  getAvgPowerInjection = function() return 2 end,
  getIdlePowerUsage = function() return 0 end,
  isNetworkPowered = function() return true end,
}

local function iterOne(addr)
  local done = false
  return function()
    if done then return nil end
    done = true
    return addr
  end
end

package.preload["component"] = function()
  return {
    list = function(kind)
      if kind == "gpu" then return iterOne(gpuAddr) end
      if kind == "me_controller" then return iterOne(meAddr) end
      return function() return nil end
    end,
    type = function(addr)
      if addr == gpuAddr then return "gpu" end
      if addr == screenAddr then return "screen" end
      if addr == meAddr then return "me_controller" end
      return nil
    end,
    proxy = function(addr)
      if addr == gpuAddr then return gpu end
      if addr == meAddr then return me end
      return nil
    end,
    methods = function(addr)
      if addr == meAddr then
        return {
          getItemsInNetwork = true, getCraftables = true, getCpus = true, getFluidsInNetwork = true,
          getStoredPower = true, getMaxStoredPower = true, getAvgPowerUsage = true,
          getAvgPowerInjection = true, getIdlePowerUsage = true, isNetworkPowered = true,
        }
      end
      return {}
    end,
    getPrimary = function(kind) if kind == "gpu" then return gpu end end,
    invoke = function() end,
    isAvailable = function() return false end,
  }
end
package.preload["computer"] = function()
  local t = 0
  return {
    uptime = function() t = t + 0.05; return t end,
    freeMemory = function() return 2 * 1024 * 1024 end,
    totalMemory = function() return 2 * 1024 * 1024 end,
    beep = function() end,
  }
end
package.preload["unicode"] = function()
  return {
    len = utf8_len, sub = utf8_sub,
    lower = function(s) return tostring(s):lower() end,
    char = string.char,
  }
end
package.preload["filesystem"] = function()
  return {
    exists = function(p) local f = io.open(p, "r"); if f then f:close(); return true end return false end,
    isDirectory = function(p)
      local ok = os.execute("test -d '" .. tostring(p) .. "'")
      return ok == true or ok == 0
    end,
    makeDirectory = function(p) os.execute("mkdir -p '" .. tostring(p) .. "'"); return true end,
    remove = function(p) os.remove(p); return true end,
    rename = function(a, b) return os.rename(a, b) end,
    size = function() return 0 end,
    lastModified = function() return os.time() * 1000 end,
    list = function(dir)
      local p = io.popen("ls -1 '" .. tostring(dir) .. "' 2>/dev/null")
      local names = {}
      if p then for line in p:lines() do names[#names + 1] = line end; p:close() end
      local i = 0
      return function() i = i + 1; return names[i] end
    end,
  }
end
package.preload["serialization"] = function()
  return { serialize = function() return "{}" end, unserialize = function() return {} end }
end

local function rowText(y)
  local row = cells[y] or {}
  local t = {}
  for x = 1, W do t[#t + 1] = row[x] or " " end
  return table.concat(t)
end
local function findText(txt)
  local nlen = utf8_len(txt)
  for y = 1, H do
    local row = cells[y] or {}
    for x = 1, W - nlen + 1 do
      local ok = true
      for k = 1, nlen do
        if (row[x + k - 1] or " ") ~= utf8_sub(txt, k, k) then ok = false; break end
      end
      if ok then return x, y end
    end
  end
end

local pulls = 0
local phase = "boot"
local sections = { "Предметы", "Жидкости", "Крафт", "Поддержание", "Статус", "Книги", "Роботы", "Настр." }
local secIdx = 0
local visited = {}
local touchQueue = {}

package.preload["event"] = function()
  return {
    pull = function()
      pulls = pulls + 1
      if #touchQueue > 0 then
        local ev = table.remove(touchQueue, 1)
        return ev[1], ev[2], ev[3], ev[4]
      end
      if pulls > 80 then return "interrupted" end
      if phase == "boot" then
        phase = "nav"
        return nil
      end
      if secIdx < #sections then
        secIdx = secIdx + 1
        local title = sections[secIdx]
        local x, y = findText(title)
        if not x and title == "Настр." then x, y = findText("Настройки") end
        if x then
          visited[title] = true
          touchQueue[#touchQueue + 1] = { "touch", screenAddr, x, y }
          touchQueue[#touchQueue + 1] = { nil }
          touchQueue[#touchQueue + 1] = { nil }
        end
        return nil
      end
      return "interrupted"
    end,
  }
end

os.execute("mkdir -p /home/ae/modules /tmp")
local function copy(src, dst)
  local a = io.open(src, "rb"); if not a then error("нет " .. src) end
  local d = a:read("*a"); a:close()
  local b = io.open(dst, "wb"); if not b then error("не могу писать " .. dst) end
  b:write(d); b:close()
end
for _, name in ipairs({ "ae.lua", "ae_lib.lua", "ae_ui.lua", "ae_hud.lua", "ae_cfg.lua", "ae_books.lua", "ae_net.lua" }) do
  copy(ROOT .. "/" .. name, "/home/ae/" .. name)
end
for _, name in ipairs({ "items", "fluids", "craft", "keep", "status", "books", "robots", "settings" }) do
  copy(ROOT .. "/modules/" .. name .. ".lua", "/home/ae/modules/" .. name .. ".lua")
end
os.remove("/home/ae/ae_conf.lua")

local errFile = "/tmp/ae2_gc_probe_err.txt"
os.remove(errFile)
local olderr = io.stderr
local errBuf = {}
io.stderr = {
  write = function(_, ...)
    for i = 1, select("#", ...) do errBuf[#errBuf + 1] = tostring(select(i, ...)) end
  end,
}

local oldprint = print
print = function() end
local ok, err = pcall(dofile, "/home/ae/ae.lua")
print = oldprint
io.stderr = olderr

local errText = table.concat(errBuf)
local f = io.open("/tmp/ae2_gc_probe.txt", "w")
local vis = {}
for _, t in ipairs(sections) do vis[#vis + 1] = t .. "=" .. tostring(visited[t] == true) end
f:write(string.format(
  "ok=%s\nerr=%s\nstderr=%s\nfullItems=%d\nfullCraft=%d\nvisited=%s\n",
  tostring(ok), tostring(err), errText:gsub("\n", " | "), log.fullItems, log.fullCraft, table.concat(vis, ",")
))
f:close()
if not ok then os.exit(1) end
if errText:find("collectgarbage", 1, true) or errText:find("Ошибка монитора", 1, true) then os.exit(2) end
if log.fullItems < 1 then os.exit(3) end
if log.fullCraft < 1 then os.exit(4) end
for _, t in ipairs(sections) do
  if not visited[t] then os.exit(5) end
end
