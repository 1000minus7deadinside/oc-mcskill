-- Автономные проверки монитора МЭ v2 (без OpenComputers).
-- Запуск: lua5.2 ae2/tests/run.lua   или   lua5.3 ae2/tests/run.lua

local ROOT = arg[0]:match("(.+)[/\\]tests[/\\]run%.lua$") or "ae2"

---------------------------------------------------------------- заглушки OC
local function utf8_len(s)
  s = tostring(s or "")
  local n, i = 0, 1
  while i <= #s do
    local c = s:byte(i)
    local step = (c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1
    i = i + step; n = n + 1
  end
  return n
end
local function utf8_sub(s, i, j)
  s = tostring(s or "")
  i = i or 1; j = j or utf8_len(s)
  if i < 0 then i = utf8_len(s) + i + 1 end
  if j < 0 then j = utf8_len(s) + j + 1 end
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

package.preload["component"] = function()
  return {
    list = function() return function() return nil end end,
    type = function() return nil end,
    proxy = function() return nil end,
    methods = function() return {} end,
    getPrimary = function() return nil end,
    invoke = function() end,
    isAvailable = function() return false end,
  }
end
package.preload["computer"] = function()
  return {
    uptime = function() return os.clock() end,
    freeMemory = function() return 2 * 1024 * 1024 end,
    totalMemory = function() return 2 * 1024 * 1024 end,
    beep = function() end,
    energy = function() return 1000 end,
    maxEnergy = function() return 2000 end,
    address = function() return "robot-addr" end,
  }
end
local function utf8_lower(s)
  s = tostring(s or "")
  local out, i = {}, 1
  while i <= #s do
    local c = s:byte(i)
    if c < 0x80 then
      out[#out + 1] = string.char(c):lower(); i = i + 1
    elseif c == 0xD0 and i < #s then
      local d = s:byte(i + 1)
      if d == 0x81 then out[#out + 1] = "\209\145"          -- Ё -> ё
      elseif d >= 0x90 and d <= 0x9F then out[#out + 1] = string.char(0xD0, d + 0x20)
      elseif d >= 0xA0 and d <= 0xAF then out[#out + 1] = string.char(0xD1, d - 0x20)
      else out[#out + 1] = s:sub(i, i + 1) end
      i = i + 2
    else
      local step = (c >= 0xF0 and 4) or (c >= 0xE0 and 3) or 2
      out[#out + 1] = s:sub(i, i + step - 1); i = i + step
    end
  end
  return table.concat(out)
end
package.preload["unicode"] = function()
  return { len = utf8_len, sub = utf8_sub, lower = utf8_lower, char = string.char }
end
package.preload["filesystem"] = function()
  return {
    exists = function(p) local f = io.open(p, "r"); if f then f:close(); return true end return false end,
    isDirectory = function() return false end,
    makeDirectory = function() return true end,
    remove = function() return true end,
    rename = function() return true end,
    size = function() return 0 end,
    lastModified = function() return 0 end,
    list = function() return function() return nil end end,
  }
end
package.preload["serialization"] = function()
  -- минимальная сериализация таблиц для протокола
  local function ser(v)
    local t = type(v)
    if t == "string" then return string.format("%q", v) end
    if t == "number" or t == "boolean" then return tostring(v) end
    if t ~= "table" then return "nil" end
    local out = { "{" }
    for i, x in ipairs(v) do out[#out + 1] = ser(x) .. "," end
    for k, x in pairs(v) do
      if type(k) ~= "number" then
        out[#out + 1] = tostring(k) .. "=" .. ser(x) .. ","
      end
    end
    out[#out + 1] = "}"
    return table.concat(out)
  end
  local function unser(s)
    local fn = load("return " .. s, "unser", "t", {})
    if not fn then return nil end
    local ok, v = pcall(fn)
    if ok then return v end
  end
  return { serialize = ser, unserialize = unser }
end
package.preload["event"] = function()
  return { pull = function() return nil end }
end
package.preload["robot"] = function()
  local R = { slot = 1, inv = { [1] = { name = "minecraft:spawn_egg", damage = 0, size = 2 }, [2] = { name = "minecraft:spawn_egg", damage = 0, size = 16 } } }
  function R.selectedSlot() return R.slot end
  function R.select(n) R.slot = n; return true end
  function R.inventorySize() return 16 end
  function R.count(n) local s = R.inv[n or R.slot]; return s and s.size or 0 end
  function R.transferTo(to, n)
    local src = R.inv[R.slot]
    if not src then return false end
    n = math.min(n or src.size, src.size)
    local dst = R.inv[to] or { name = src.name, damage = src.damage, size = 0 }
    dst.size = dst.size + n; src.size = src.size - n
    if src.size <= 0 then R.inv[R.slot] = nil end
    R.inv[to] = dst
    return true
  end
  function R.use() R.used = (R.used or 0) + 1; return true end
  function R.useUp() return R.use() end
  function R.useDown() return R.use() end
  function R.place() return R.use() end
  function R.placeUp() return R.use() end
  function R.placeDown() return R.use() end
  function R.swing() R.swung = (R.swung or 0) + 1; return true end
  function R.swingUp() return R.swing() end
  function R.swingDown() return R.swing() end
  R._state = R
  return R
end

-- чтобы require("ae_lib") нашёл файлы репозитория, подменим путь через loadfile
local function loadRepo(name)
  local path = ROOT .. "/" .. name
  local fn, err = loadfile(path)
  if not fn then error(err) end
  return fn()
end

-- ae_lib делает dofile(L.DIR .. "ae_cfg.lua") только в loadConf; для unit-тестов это не нужно,
-- но L.DIR жёстко /home/ae/. Переопределим после загрузки нельзя до вызова. Загрузим исходник и подменим DIR.
local L
do
  -- временный package.path
  package.path = ROOT .. "/?.lua;" .. package.path
  -- ae_lib require filesystem/component — уже в preload
  L = require("ae_lib")
end

local failed, passed = 0, 0
local function check(name, cond, detail)
  if cond then passed = passed + 1; print("[ OK ] " .. name)
  else failed = failed + 1; print("[FAIL] " .. name .. (detail and (" — " .. tostring(detail)) or "")) end
end

---------------------------------------------------------------- 1. формат чисел
check("dot 1000", L.num(1000, "dot") == "1.000", L.num(1000, "dot"))
check("dot 10000", L.num(10000, "dot") == "10.000", L.num(10000, "dot"))
check("dot 50000", L.num(50000, "dot") == "50.000", L.num(50000, "dot"))
check("dot 1250000", L.num(1250000, "dot") == "1.250.000", L.num(1250000, "dot"))
check("dot default", L.num(1000) == "1.000", L.num(1000))
check("dot 999", L.num(999, "dot") == "999")
check("plain", L.num(1000, "plain") == "1000")
check("space", L.num(1000, "space") == "1 000", L.num(1000, "space"))

local cfg = dofile(ROOT .. "/ae_cfg.lua")
check("cfg fmt default dot", cfg.fmt == "dot", cfg.fmt)

---------------------------------------------------------------- 2. ложная тревога питания
local fake = { stored = 0, max = 0, online = false, raw = { stored = 0, max = 0, online = false } }
local ev = L.powerEval(fake, { responding = true, alarm = { power_enabled = true, power_pct = 5 } })
check("no false alarm when ME responds and max<=0", ev.alarm == nil, ev.alarm)
check("status unsupported", ev.status == "unsupported", ev.status)

local fake2 = { stored = nil, max = nil, online = false, raw = { stored = false, max = false, online = false } }
local ev2 = L.powerEval(fake2, { responding = true, alarm = { power_enabled = true, power_pct = 5 } })
check("nil/false power + responding = no alarm", ev2.alarm == nil, ev2.alarm)

local low = { stored = 10, max = 1000, online = true, raw = {} }
local ev3 = L.powerEval(low, { responding = true, alarm = { power_enabled = true, power_pct = 5 } })
check("real low power alarms", ev3.alarm ~= nil, ev3.status)

local ev4 = L.powerEval(low, { responding = true, alarm = { power_enabled = false, power_pct = 5 } })
check("power alarm can be disabled", ev4.alarm == nil and ev4.status == "alarm_off")

local off = { stored = 0, max = 0, online = false, raw = {} }
local ev5 = L.powerEval(off, { responding = false, alarm = { power_enabled = true, power_pct = 5 } })
check("offline only if ME not responding", ev5.alarm ~= nil, ev5.status)

---------------------------------------------------------------- 3. закрепления HUD
local pins = {}
local it = { name = "minecraft:cobblestone", damage = 0, label = "Булыжник" }
local on = L.togglePin(pins, it)
check("pin item", on == true and #pins == 1)
check("pin key", L.pinKey(pins[1]) == "minecraft:cobblestone@0")
local offp = L.togglePin(pins, it)
check("unpin item", offp == false and #pins == 0)
local fl = { name = "water", label = "Вода", fluid = true }
L.togglePin(pins, fl)
check("pin fluid", L.pinKey(pins[1]) == "fluid:water")

-- живое обновление: счётчик меняется
local counts = { [L.pinKey(pins[1])] = 1500 }
check("live pin count format", L.num(counts[L.pinKey(pins[1])], "dot") == "1.500")
counts[L.pinKey(pins[1])] = 900
check("live pin count decreased", counts[L.pinKey(pins[1])] == 900)

---------------------------------------------------------------- 4. книги и каталог
local Books = loadRepo("ae_books.lua")
check("catalog has sharpness 16", Books.byId(16).en == "Sharpness")
check("catalog russian", Books.byId(16).ru == "Острота")
check("catalog lure 62", Books.byId(62).id == 62)
check("resolve english", Books.resolveId("Looting") == 21)
check("resolve numeric", Books.resolveId(33) == 33)

local clean = { name = "minecraft:enchanted_book", size = 1, enchantments = { { id = 16, lvl = 3 } } }
local dirty = { name = "minecraft:enchanted_book", size = 2, tag = { StoredEnchantments = { { id = 16, lvl = 1 }, { id = 21, lvl = 2 } } } }
local hidden = { name = "minecraft:enchanted_book", size = 1, hasTag = true }
local pc = Books.parseStack(clean)
local pd = Books.parseStack(dirty)
local ph = Books.parseStack(hidden)
check("parse OC enchantments", #pc.list == 1 and pc.list[1].id == 16)
check("parse NBT StoredEnchantments", #pd.list == 2)
check("hidden NBT diagnostics", ph.hidden == true)

check("filter clean", Books.matchFilter(1, "clean") and not Books.matchFilter(2, "clean"))
check("filter dirty", Books.matchFilter(2, "dirty") and not Books.matchFilter(1, "dirty"))
check("filter any", Books.matchFilter(1, "any") and Books.matchFilter(3, "any"))

local items = {
  { name = clean.name, damage = 0, label = "Книга", size = 1, raw = clean },
  { name = dirty.name, damage = 0, label = "Книга", size = 2, raw = dirty },
}
local books, diag = Books.scanItems(items)
check("scan finds 2 books", #books == 2, #books)
local matchedClean = Books.filterBooks(books, { filter = "clean", selected = { [16] = true } })
check("clean+sharpness matches one", #matchedClean == 1, #matchedClean)
local matchedDirty = Books.filterBooks(books, { filter = "dirty", selected = { [21] = true } })
check("dirty+looting matches one", #matchedDirty == 1, #matchedDirty)

local prev = {}
local now1 = Books.filterBooks(books, { filter = "any", selected = {} })
local neu = Books.diffNew(prev, now1)
check("first snapshot is new", #neu >= 1)
local neu2 = Books.diffNew(now1, now1)
check("same snapshot no alert", #neu2 == 0, #neu2)
local grown = { { name = dirty.name, damage = 0, ench = pd.list, size = 5, hidden = false } }
local prevd = { { name = dirty.name, damage = 0, ench = pd.list, size = 2, hidden = false } }
local neu3 = Books.diffNew(prevd, grown)
check("count increase alerts", #neu3 == 1)

---------------------------------------------------------------- 5. загрузчик модулей
local function tryMod(name)
  local fn, err = loadfile(ROOT .. "/modules/" .. name .. ".lua")
  if not fn then return nil, err end
  -- модули require ae_lib / ae_books
  package.path = ROOT .. "/?.lua;" .. ROOT .. "/modules/?.lua;" .. package.path
  local ok, mod = pcall(fn)
  if not ok then return nil, mod end
  return mod
end
-- ae_books require ae_lib — уже загружен
package.preload["ae_lib"] = function() return L end
package.preload["ae_books"] = function() return Books end

for _, name in ipairs({ "items", "fluids", "craft", "keep", "status", "books", "robots", "settings" }) do
  local mod, err = tryMod(name)
  check("module " .. name .. " interface", mod and mod.id == name and type(mod.draw) == "function", err or (mod and mod.id))
end

---------------------------------------------------------------- 6. протокол роботов + click/hit
local NetLib = loadRepo("ae_net.lua")
check("plain data ok", NetLib.plainData('{cmd="start",n=1}') == true)
check("plain data rejects code", NetLib.plainData('os.execute("x")') == false)
local body = { cmd = "start", prog = "click", args = { dir = "forward" } }
local s = NetLib.ser(body)
local back = NetLib.unser(s)
check("serialize roundtrip", back and back.cmd == "start" and back.prog == "click")

-- mock modem + Net
local inbox = {}
local modem = {
  address = "pc-modem",
  open = function() return true end,
  close = function() return true end,
  setStrength = function() return 400 end,
  send = function(_, to, port, proto, typ, data)
    inbox[#inbox + 1] = { "modem_message", "robot-modem", to, port, 1, proto, typ, data }
    return true
  end,
  broadcast = function(_, port, proto, typ, data)
    inbox[#inbox + 1] = { "modem_message", "robot-modem", "pc-modem", port, 1, proto, typ, data }
    return true
  end,
}
local net = NetLib.new(modem, 4720, 400)
net:send("robot-modem", "cmd", { cmd = "start", prog = "hit", args = { mode = "hold", dir = "up" } })
local ev = inbox[1]
-- accept expects ev[2] == self.addr; подменим
ev[2] = "pc-modem"
-- отправитель в accept — ev[3]; для проверки разбора положим корректные поля как будто пришло роботу... 
-- Проще разобрать unser уже проверен. Проверим accept на своём адресе:
local ev2m = { "modem_message", "pc-modem", "robot-modem", 4720, 3, "AE2R", "hello", NetLib.ser({ name = "Бот", energy = 12345, slot = 1, prog = "click", state = "работает" }) }
local from, typ, hello = net:accept(ev2m)
check("hello parsed", from == "robot-modem" and typ == "hello" and hello.name == "Бот")
check("hello energy dots later", L.num(hello.energy, "dot") == "12.345")

package.preload["ae_lib"] = function() return L end
local robot = require("robot")
local click = loadfile(ROOT .. "/robot/rprog/click.lua")()
local hit = loadfile(ROOT .. "/robot/rprog/hit.lua")()
check("click program table", click.id == "click" and type(click.tick) == "function")
check("hit program table", hit.id == "hit" and type(hit.tick) == "function")

local stopped = false
local api = {
  shouldStop = function() return stopped end,
  sleep = function() return true end,
  setState = function() end,
}
-- опустошим выбранный слот и проверим пополнение
robot.select(1)
robot._state.inv[1].size = 0
click.start(api, { dir = "forward", mode = "use", interval = 0 })
click.tick(api, {})
check("click refills from other slot", robot.count(1) > 0 or robot.count(robot.selectedSlot()) > 0, robot.count(1))
check("click used", (robot._state.used or 0) >= 1)

hit.start(api, { dir = "up", mode = "hold" })
hit.tick(api, {})
hit.tick(api, {})
check("hit hold swings", (robot._state.swung or 0) >= 2, robot._state.swung)
hit.start(api, { dir = "down", mode = "single", interval = 0 })
local before = robot._state.swung
hit.tick(api, {})
check("hit single swing", robot._state.swung == before + 1)

---------------------------------------------------------------- 7. фильтр списка
local list = { { name = "minecraft:iron_ingot", label = "Железный слиток" }, { name = "minecraft:gold_ingot", label = "Золотой слиток" } }
local f = L.filterList(list, "желез")
check("search russian", #f == 1 and f[1].name:find("iron"))
local f2 = L.filterList(list, "gold")
check("search id", #f2 == 1)

---------------------------------------------------------------- 8. slim items / raw не держим
do
  local huge = {}
  for i = 1, 30 do
    huge[i] = {
      name = "mod:item" .. i, damage = 0, label = "Предмет " .. i, size = i,
      isCraftable = (i % 2 == 0),
      tag = { display = { Name = "NBT" }, extra = string.rep("x", 200) },
    }
  end
  huge.n = 30
  local methods = { getItemsInNetwork = true }
  local proxy = {
    getItemsInNetwork = function() return huge end,
  }
  local oldPre = package.preload["component"]
  package.loaded["component"] = nil
  package.preload["ae_lib"] = nil
  package.preload["component"] = function()
    return {
      list = function(kind)
        local done = false
        return function()
          if done then return nil end
          done = true
          if kind == "me_controller" then return "me-slim" end
        end
      end,
      type = function() return "me_controller" end,
      proxy = function() return proxy end,
      methods = function() return methods end,
      getPrimary = function() return nil end,
    }
  end
  package.loaded.ae_lib = nil
  local L2 = require("ae_lib")
  local me = L2.newME()
  check("slim ME created", me ~= nil)
  local items = me and me:listItems(100)
  check("slim list size", items and #items == 30, items and #items)
  local rawKept = false
  if items then
    for _, it in ipairs(items) do
      if it.raw ~= nil then rawKept = true end
      if it.tag ~= nil then rawKept = true end
    end
  end
  check("slim items have no raw/NBT", items ~= nil and not rawKept)
  check("slim keeps name/label/size", items and items[1].name and items[1].label and items[1].size)
  -- вернуть прежнюю заглушку component для остальных тестов не обязательно
  package.preload["component"] = oldPre
end

---------------------------------------------------------------- 9. виртуализация списков
do
  local itemsMod = tryMod("items")
  local craftMod = tryMod("craft")
  local fluidsMod = tryMod("fluids")
  local keepMod = tryMod("keep")
  local big = {}
  for i = 1, 2500 do
    big[i] = { name = "minecraft:stone", damage = 0, label = "Камень " .. i, size = i, craft = false }
  end
  local fmtCalls = 0
  local S2 = {
    cfg = cfg, itemList = big, craftList = big, itemsReady = true, craftReady = true,
    search = "", listScroll = 0, me = true,
    fluidList = {},
  }
  for i = 1, 400 do S2.fluidList[i] = { name = "fluid" .. i, label = "Жидкость " .. i, amount = i } end
  cfg.hud = cfg.hud or { pins = {} }
  S2.cfg = cfg
  local Ufake = {
    area = function() return 1, 3, 80, 22 end,
    line = function() end,
    drawSearch = function(_, y) return y + 1 end,
    btn = function() return 8 end,
    drawList = function(_, y, h, rows)
      if rows and rows.at then
        local n = math.min(h, rows.n or 0)
        for i = 1, n do rows.at(i + (S2.listScroll or 0)); fmtCalls = fmtCalls + 1 end
      else
        fmtCalls = fmtCalls + #(rows or {})
      end
    end,
  }
  fmtCalls = 0
  itemsMod.draw(S2, Ufake)
  check("items formats only visible rows", fmtCalls > 0 and fmtCalls <= 22, fmtCalls)
  fmtCalls = 0
  craftMod.draw(S2, Ufake)
  check("craft formats only visible rows", fmtCalls > 0 and fmtCalls <= 22, fmtCalls)
  fmtCalls = 0
  fluidsMod.draw(S2, Ufake)
  check("fluids formats only visible rows", fmtCalls > 0 and fmtCalls <= 22, fmtCalls)
  S2.keepBrowse = true
  S2.cfg.items = {}
  fmtCalls = 0
  keepMod.draw(S2, Ufake)
  check("keep formats only visible rows", fmtCalls > 0 and fmtCalls <= 22, fmtCalls)
  local src = L.filterList(big, "")
  check("filter does not format rows", src[1].label ~= nil)
end

---------------------------------------------------------------- 10. тема v1 -> v2
do
  local old = { theme = { bg = 0x000000, fg = 0xFFFFFF, dim = 0x999999 }, themeVersion = nil }
  L.migrateTheme(old)
  check("v1 black theme migrates to purple", old.theme.bg == 0x1A0A2E, string.format("%X", old.theme.bg or 0))
  check("themeVersion set to 2", old.themeVersion == 2)
  local custom = { theme = { bg = 0x112233, fg = 0xFFFFFF }, themeVersion = nil }
  L.migrateTheme(custom)
  check("custom non-black bg kept", custom.theme.bg == 0x112233)
  check("custom theme gets v2 keys", custom.theme.home_bg ~= nil)
end

---------------------------------------------------------------- 11. клик: задержка и уступка
do
  local sleeps = {}
  local api2 = {
    shouldStop = function() return false end,
    sleep = function(t) sleeps[#sleeps + 1] = t; return true end,
    setState = function() end,
  }
  click.start(api2, { dir = "forward", interval = 0 })
  check("click interval 0 stored", click.interval == 0, click.interval)
  click.tick(api2, {})
  check("click delay 0 still yields", #sleeps >= 1 and sleeps[#sleeps] == 0, sleeps[#sleeps])
  click.start(api2, { delay = 0.05 })
  check("click delay alias 0.05", click.interval == 0.05, click.interval)
  click.start(api2, { interval = 10 })
  check("click slow interval 10", click.interval == 10, click.interval)
  sleeps = {}
  hit.start(api2, { dir = "up", mode = "single", interval = 0 })
  hit.tick(api2, {})
  check("hit delay 0 still yields", #sleeps >= 1 and sleeps[#sleeps] == 0, sleeps[#sleeps])
  hit.start(api2, { mode = "hold", delay = 0.05 })
  check("hit hold uses delay", hit.interval == 0.05, hit.interval)
  local robotsMod = tryMod("robots")
  check("robots presets exist", robotsMod.PRESETS and #robotsMod.PRESETS >= 5)
  check("robots flood preset 0.05", robotsMod.PRESETS[1].delay == 0.05)
end

---------------------------------------------------------------- 12. collectgarbage отсутствует (песочница OC)
do
  local oldGc = rawget(_G, "collectgarbage")
  _G.collectgarbage = function()
    error("attempt to call a nil value", 0)
  end
  local huge = {}
  for i = 1, 12 do
    huge[i] = { name = "mod:item" .. i, damage = 0, label = "Предмет " .. i, size = i, isCraftable = true }
  end
  huge.n = 12
  local crafts = {
    { getItemStack = function() return { name = "minecraft:stone", damage = 0, label = "Камень", size = 1 } end },
  }
  crafts.n = 1
  local methods = { getItemsInNetwork = true, getCraftables = true }
  local function copyList(src)
    local t = { n = src.n or #src }
    for i = 1, t.n do
      local s = src[i]
      if type(s) == "table" then
        local c = {}
        for k, v in pairs(s) do c[k] = v end
        t[i] = c
      else
        t[i] = s
      end
    end
    return t
  end
  local proxy = {
    getItemsInNetwork = function() return copyList(huge) end,
    getCraftables = function() return crafts end,
  }
  local oldPre = package.preload["component"]
  package.loaded["component"] = nil
  package.preload["ae_lib"] = nil
  package.preload["component"] = function()
    return {
      list = function(kind)
        local done = false
        return function()
          if done then return nil end
          done = true
          if kind == "me_controller" then return "me-gc" end
        end
      end,
      type = function() return "me_controller" end,
      proxy = function() return proxy end,
      methods = function() return methods end,
      getPrimary = function() return nil end,
    }
  end
  package.loaded.ae_lib = nil
  local Lgc = require("ae_lib")
  local me = Lgc.newME()
  check("gc ME created", me ~= nil)
  local seen = 0
  local n, err = me:foreachItem(100, function() seen = seen + 1 end)
  check("foreachItem without collectgarbage", n == 12 and seen == 12, tostring(n) .. " " .. tostring(err) .. " seen=" .. seen)
  local items, ntypes = me:listItems(100)
  check("listItems without collectgarbage", items and #items == 12 and ntypes == 12, items and #items)
  local clist = me:listCraftables(100)
  check("listCraftables without collectgarbage", clist and #clist == 1, clist and #clist)
  -- refreshLists в ae.lua вызывает listItems / listCraftables на открытых разделах
  local Sref = { itemList = nil, craftList = nil }
  local list, n2 = me:listItems(100)
  if list then Sref.itemList = list end
  local cl = me:listCraftables(100)
  if cl then Sref.craftList = cl end
  check("refreshLists path without collectgarbage", Sref.itemList and #Sref.itemList == 12 and Sref.craftList and #Sref.craftList == 1)
  _G.collectgarbage = oldGc
  package.preload["component"] = oldPre
  package.loaded.ae_lib = nil
  package.preload["ae_lib"] = function() return L end

  local function slurpSrc(p)
    local f = io.open(p, "r"); if not f then return "" end
    local s = f:read("*a"); f:close(); return s
  end
  local runtime = {
    "ae.lua", "ae_lib.lua", "ae_ui.lua", "ae_hud.lua", "ae_cfg.lua", "ae_books.lua",
    "ae_net.lua", "ae_mod.lua", "ae_test.lua", "setup.lua",
    "modules/items.lua", "modules/fluids.lua", "modules/craft.lua", "modules/keep.lua",
    "modules/status.lua", "modules/books.lua", "modules/robots.lua", "modules/settings.lua",
    "robot/agent.lua", "robot/rget.lua", "robot/setup.lua",
    "robot/rprog/click.lua", "robot/rprog/hit.lua",
  }
  local foundGc = {}
  for _, rel in ipairs(runtime) do
    local src = slurpSrc(ROOT .. "/" .. rel)
    if src:find("collectgarbage", 1, true) then foundGc[#foundGc + 1] = rel end
  end
  check("no collectgarbage in ae2 runtime files", #foundGc == 0, table.concat(foundGc, ","))
end

---------------------------------------------------------------- 13. удаление программ на ПК
do
  local nodes = {}
  local function addDir(p) nodes[p] = { dir = true } end
  local function addFile(p, n) nodes[p] = { dir = false, size = n or 10 } end
  addDir("/"); addDir("/home"); addDir("/usr"); addDir("/usr/bin"); addDir("/bin")
  addDir("/home/ae"); addFile("/home/ae/ae.lua", 100)
  addFile("/home/ae_conf.lua", 20)
  addFile("/home/.shrc", 8)
  addDir("/home/bin"); addFile("/home/bin/ae.lua", 40); addFile("/home/bin/shop.lua", 80)
  addFile("/home/old_prog.lua", 1500)
  addDir("/home/old_folder"); addFile("/home/old_folder/a.lua", 50)
  addFile("/usr/bin/extra.lua", 300)
  addFile("/usr/bin/ae.lua", 40)
  addFile("/usr/bin/ae_mod.lua", 40)
  addFile("/usr/bin/ae_test.lua", 40)
  addFile("/bin/ls.lua", 10)
  addFile("/init.lua", 10)

  local function children(dir)
    local out = {}
    local prefix = dir == "/" and "/" or (dir .. "/")
    for p, _ in pairs(nodes) do
      if p ~= dir and p:sub(1, #prefix) == prefix then
        local rest = p:sub(#prefix + 1)
        if rest ~= "" and not rest:find("/", 1, true) then out[#out + 1] = rest end
      end
    end
    table.sort(out)
    local i = 0
    return function() i = i + 1; return out[i] end
  end
  local mock = {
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
      for _, q in ipairs(kill) do nodes[q] = nil end
      return true
    end,
  }

  check("protect /home/ae", L.isProtectedPath("/home/ae") and L.isProtectedPath("/home/ae/ae.lua"))
  check("protect ae2 /usr/bin", L.isProtectedPath("/usr/bin/ae") and L.isProtectedPath("/usr/bin/ae.lua")
    and L.isProtectedPath("/usr/bin/ae_mod.lua") and L.isProtectedPath("/usr/bin/ae_test.lua"))
  check("protect system paths", L.isProtectedPath("/bin") and L.isProtectedPath("/bin/ls.lua")
    and L.isProtectedPath("/etc") and L.isProtectedPath("/lib") and L.isProtectedPath("/tmp")
    and L.isProtectedPath("/init.lua") and L.isProtectedPath("/home/ae_conf.lua"))
  check("user path not protected", not L.isProtectedPath("/home/old_prog.lua") and not L.isProtectedPath("/usr/bin/extra.lua"))

  local listed = L.listUserPrograms(mock)
  local byPath = {}
  for _, e in ipairs(listed) do byPath[e.path] = e end
  check("lists /home user file", byPath["/home/old_prog.lua"] ~= nil)
  check("lists /home user folder", byPath["/home/old_folder"] and byPath["/home/old_folder"].kind == "dir")
  check("lists /usr/bin user file", byPath["/usr/bin/extra.lua"] ~= nil)
  check("lists /home/bin user launcher", byPath["/home/bin/shop.lua"] ~= nil)
  check("hides /home/ae", byPath["/home/ae"] == nil and byPath["/home/ae/ae.lua"] == nil)
  check("hides ae2 launchers", byPath["/usr/bin/ae.lua"] == nil and byPath["/home/bin/ae.lua"] == nil
    and byPath["/usr/bin/ae_mod.lua"] == nil and byPath["/usr/bin/ae_test.lua"] == nil)
  check("hides system files", byPath["/bin/ls.lua"] == nil and byPath["/init.lua"] == nil and byPath["/home/.shrc"] == nil)
  check("row shows kind path size", L.uninstRowText(byPath["/home/old_prog.lua"]):find("[файл]", 1, true)
    and L.uninstRowText(byPath["/home/old_prog.lua"]):find("/home/old_prog.lua", 1, true)
    and L.uninstRowText(byPath["/home/old_folder"]):find("[папка]", 1, true))
  check("size format B and KB", L.formatSize(512) == "512 Б" and L.formatSize(2048):find("КБ", 1, true) ~= nil, L.formatSize(2048))

  local blocked, why = L.removeUserProgram("/home/ae", mock)
  check("refuse delete /home/ae", blocked == false and nodes["/home/ae"] ~= nil, why)
  local blocked2 = L.removeUserProgram("/usr/bin/ae.lua", mock)
  check("refuse delete ae.lua launcher", blocked2 == false and nodes["/usr/bin/ae.lua"] ~= nil)
  local blocked3 = L.removeUserProgram("/bin/ls.lua", mock)
  check("refuse delete system file", blocked3 == false and nodes["/bin/ls.lua"] ~= nil)

  local settings = tryMod("settings")
  local msgs = {}
  local Sset = {
    cfg = cfg, uninstFs = mock, uninstOpen = false, listScroll = 0,
    say = function(m, c) msgs[#msgs + 1] = { m, c } end,
    save = function() return true end,
    next = {},
  }
  cfg.hud = cfg.hud or { pins = {} }
  Sset.cfg = cfg
  local shown = {}
  local Uset = {
    area = function() return 1, 3, 80, 22 end,
    line = function(_, _, _, _, text) shown[#shown + 1] = tostring(text or "") end,
    btn = function() return 10 end,
    hit = function() end,
    drawList = function(_, _, _, rows)
      if rows and rows.at then
        for i = 1, rows.n do
          local r = rows.at(i)
          if r then shown[#shown + 1] = r.text end
        end
      end
    end,
  }
  settings.draw(Sset, Uset)
  settings.onTouch(Sset, 1, 1, { uninstOpen = true })
  check("uninstaller opens from settings", Sset.uninstOpen == true)
  shown = {}
  settings.draw(Sset, Uset)
  local blob = table.concat(shown, "\n")
  check("uninstaller lists user program", blob:find("/home/old_prog.lua", 1, true) ~= nil, blob)
  check("uninstaller hides protected ae2", blob:find("/home/ae", 1, true) == nil and blob:find("/usr/bin/ae.lua", 1, true) == nil, blob)

  local target
  for _, e in ipairs(Sset.uninstList or {}) do if e.path == "/home/old_prog.lua" then target = e end end
  settings.onTouch(Sset, 1, 5, { row = 1, data = target })
  check("delete asks confirmation", Sset.popup and Sset.popup.lines and tostring(Sset.popup.lines[1]):find("Точно удалить /home/old_prog.lua?", 1, true) ~= nil,
    Sset.popup and Sset.popup.lines and Sset.popup.lines[1])
  local titles = {}
  for _, b in ipairs((Sset.popup and Sset.popup.buttons) or {}) do titles[#titles + 1] = b.title end
  local titleBlob = table.concat(titles, ",")
  check("confirm buttons Да, удалить / Отмена", titleBlob:find("Да, удалить", 1, true) and titleBlob:find("Отмена", 1, true), titleBlob)
  check("file still present before confirm", nodes["/home/old_prog.lua"] ~= nil)
  Sset.popup.onButton(Sset, "uninstNo")
  check("cancel keeps file", nodes["/home/old_prog.lua"] ~= nil and Sset.popup == nil)

  settings.onTouch(Sset, 1, 5, { row = 1, data = target })
  Sset.popup.onButton(Sset, "uninstYes")
  check("confirmed delete removes file", nodes["/home/old_prog.lua"] == nil)
  local still = false
  for _, e in ipairs(Sset.uninstList or {}) do if e.path == "/home/old_prog.lua" then still = true end end
  check("list refreshed after delete", still == false)
  local last = msgs[#msgs]
  check("success status is green/ok", last and last[2] == "ok" and tostring(last[1]):find("Удалено", 1, true), last and last[1])

  local prot = { path = "/home/ae", kind = "dir", size = 0 }
  settings.onTouch(Sset, 1, 5, { row = 1, data = prot })
  check("protected row does not open confirm", Sset.popup == nil)
  check("protected row reports error", msgs[#msgs] and msgs[#msgs][2] == "bad")
end

---------------------------------------------------------------- 14. UI cache + startup probes
do
  local lua = arg[-1] or "lua"
  local function slurp(p)
    local f = io.open(p, "r"); if not f then return "" end
    local s = f:read("*a"); f:close(); return s
  end
  os.remove("/tmp/ae2_ui_probe.txt")
  local rc1 = os.execute(string.format("%q %q %q", lua, ROOT .. "/tests/ui_probe.lua", ROOT))
  local ui = slurp("/tmp/ae2_ui_probe.txt")
  check("ui probe exit 0", rc1 == true or rc1 == 0, tostring(rc1))
  check("home cards visible first draw", ui:find("cardsOk=true", 1, true) ~= nil, ui)
  check("home cards stay after redraws", ui:find("cardsAfter=true", 1, true) ~= nil, ui)
  check("idle home redraw 0 GPU calls", ui:find("idle=0", 1, true) ~= nil, ui)

  os.remove("/tmp/ae2_startup_probe.txt")
  local rc2 = os.execute(string.format("%q %q %q", lua, ROOT .. "/tests/startup_probe.lua", ROOT))
  local st = slurp("/tmp/ae2_startup_probe.txt")
  check("startup probe ran", st:find("ok=true", 1, true) ~= nil, st)
  check("startup draws before ME dump", (tonumber(st:match("gpu=(%d+)")) or 0) > 0, st)
  check("home does not call getItemsInNetwork()", st:find("fullItems=0", 1, true) ~= nil, st)
  check("home does not call getCraftables()", st:find("fullCraft=0", 1, true) ~= nil, st)
  check("startup probe exit 0", rc2 == true or rc2 == 0, tostring(rc2) .. " " .. st)

  os.remove("/tmp/ae2_gc_probe.txt")
  local rc3 = os.execute(string.format("%q %q %q", lua, ROOT .. "/tests/gc_probe.lua", ROOT))
  local gc = slurp("/tmp/ae2_gc_probe.txt")
  check("gc probe exit 0", rc3 == true or rc3 == 0, tostring(rc3) .. " " .. gc)
  check("gc probe monitor survived", gc:find("ok=true", 1, true) ~= nil, gc)
  check("gc probe no collectgarbage crash", gc:find("collectgarbage", 1, true) == nil and gc:find("Ошибка монитора", 1, true) == nil, gc)
  check("refreshLists scanned items without collectgarbage", (tonumber(gc:match("fullItems=(%d+)")) or 0) >= 1, gc)
  check("craft scan without collectgarbage", (tonumber(gc:match("fullCraft=(%d+)")) or 0) >= 1, gc)
  check("opened Предметы without crash", gc:find("Предметы=true", 1, true) ~= nil, gc)
  check("opened all 8 sections without crash", gc:find("Настр.=true", 1, true) ~= nil and gc:find("Роботы=true", 1, true) ~= nil, gc)
end

print(string.format("=== Итог: %d OK, %d FAIL ===", passed, failed))
if failed > 0 then os.exit(1) end
