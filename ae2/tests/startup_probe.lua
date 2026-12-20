-- Проверка: первый кадр рисуется до сканов МЭ, на главном экране нет полного дампа сети.
local ROOT = arg[1] or "ae2"

local log = { gpu = 0, firstGpu = nil, fullItems = 0, fullCraft = 0, filteredItems = 0, order = {} }
local function mark(kind)
  log.order[#log.order + 1] = kind
  if kind == "gpu" and not log.firstGpu then log.firstGpu = #log.order end
end

local utf8_len = function(s)
  s = tostring(s or ""); local n, i = 0, 1
  while i <= #s do
    local c = s:byte(i)
    i = i + ((c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1); n = n + 1
  end
  return n
end

local gpuAddr, screenAddr, meAddr = "gpu-1", "screen-1", "me-1"
local gpu = {
  address = gpuAddr,
  getScreen = function() return screenAddr end,
  bind = function() return true end,
  getResolution = function() return 80, 25 end,
  maxResolution = function() return 160, 50 end,
  setResolution = function(_, w, h) return w, h end,
  getDepth = function() return 8 end,
  setBackground = function() mark("gpu") end,
  setForeground = function() mark("gpu") end,
  fill = function() log.gpu = log.gpu + 1; mark("gpu") end,
  set = function() log.gpu = log.gpu + 1; mark("gpu") end,
}

local me = {
  address = meAddr,
  getItemsInNetwork = function(filter)
    if filter == nil then log.fullItems = log.fullItems + 1; mark("fullItems")
    else log.filteredItems = log.filteredItems + 1; mark("filteredItems") end
    return {}
  end,
  getCraftables = function(filter)
    if filter == nil then log.fullCraft = log.fullCraft + 1; mark("fullCraft") end
    return {}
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
    uptime = function() t = t + 0.01; return t end,
    freeMemory = function() return 2 * 1024 * 1024 end,
    totalMemory = function() return 2 * 1024 * 1024 end,
    beep = function() end,
  }
end
package.preload["unicode"] = function()
  return {
    len = utf8_len,
    sub = function(s, i, j) return tostring(s):sub(i, j) end,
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
package.preload["event"] = function()
  local n = 0
  return {
    pull = function()
      n = n + 1
      if n >= 3 then return "interrupted" end
      return nil
    end,
  }
end
package.preload["serialization"] = function()
  return { serialize = function() return "{}" end, unserialize = function() return {} end }
end

-- ставим файлы в /home/ae как в игре
os.execute("mkdir -p /home/ae/modules /tmp")
local function copy(src, dst)
  local a = io.open(src, "rb"); if not a then error("нет " .. src) end
  local d = a:read("*a"); a:close()
  local b = io.open(dst, "wb"); b:write(d); b:close()
end
for _, name in ipairs({ "ae.lua", "ae_lib.lua", "ae_ui.lua", "ae_hud.lua", "ae_cfg.lua", "ae_books.lua", "ae_net.lua" }) do
  copy(ROOT .. "/" .. name, "/home/ae/" .. name)
end
for _, name in ipairs({ "items", "fluids", "craft", "keep", "status", "books", "robots", "settings" }) do
  copy(ROOT .. "/modules/" .. name .. ".lua", "/home/ae/modules/" .. name .. ".lua")
end
os.remove("/home/ae/ae_conf.lua")

local oldprint = print
print = function() end
local ok, err = pcall(dofile, "/home/ae/ae.lua")
print = oldprint

local result = {
  ok = ok,
  err = ok and nil or tostring(err),
  gpu = log.gpu,
  firstGpu = log.firstGpu,
  fullItems = log.fullItems,
  fullCraft = log.fullCraft,
  order = table.concat(log.order, ","),
}
local f = io.open("/tmp/ae2_startup_probe.txt", "w")
f:write(string.format("ok=%s\ngpu=%d\nfirstGpu=%s\nfullItems=%d\nfullCraft=%d\nerr=%s\n",
  tostring(result.ok), result.gpu, tostring(result.firstGpu), result.fullItems, result.fullCraft, tostring(result.err)))
f:close()
if not ok then os.exit(1) end
if log.gpu < 1 then os.exit(2) end
if log.fullItems > 0 or log.fullCraft > 0 then os.exit(3) end
