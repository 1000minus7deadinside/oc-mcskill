-- farm_robot.lua : ic2farm — РОБОТ (OpenComputers 1.7.10, OpenOS, Lua 5.2). Версия 1.3.0
-- Запускается загрузчиком /home/farm/boot.lua при включении робота (автозапуск). Управление — только с ПК:
-- режим (3x3 вывод семян / 3x3 улучшение 31/31/1 / 9x9 вывод семян), культура, старт/стоп, проверка поля,
-- обновление по сети (файлы приходят с ПК, проверяются, старые остаются в /home/farm/old для отката).
-- Команды на роботе: farm            — пульт (имя, связь с ПК)
--                    farm rename     — сменить имя
--                    farm newpc      — забыть ПК (обновления принимаются только от «своего» ПК)
-- Нужна беспроводная сетевая карта (Wireless Network Card).
local args = { ... }

---------------------------------------------------------------- НАДЗОР (supervisor)
-- Сам пульт робота запускается ниже как «дочерний» (аргумент "__child"). Если он упал (ошибка в программе,
-- сбой детали, лаг сервера) — ошибка с местом (файл:строка) пишется в ЖУРНАЛ ОШИБОК, и через 10 с пульт
-- запускается снова. Не перезапускается: Ctrl+Alt+C, ЖЁСТКАЯ ОСТАНОВКА с ПК, новая версия в «пробном» запуске
-- (тогда boot.lua сам вернёт прежнюю версию).
if args[1] ~= "__child" then
  local event = require("event")
  local computer = require("computer")
  local fs = require("filesystem")
  local serialization = require("serialization")
  local HOME = "/home/farm"
  do local S = package.loaded.farm_shell_state; if S and S.stop then pcall(S.stop) end end
  local cmd = args[1]
  local supervise = (cmd == nil or cmd == "run" or cmd == "auto")
  local cargs = args
  local fails, lastFail = 0, -1e9
  local function journal(msg, tb)
    pcall(function()
      local ef = loadfile(HOME .. "/farm_err.lua")
      if not ef then return end
      local E = ef()
      local p = HOME .. "/errors.dat"
      local J = E.load(p, function(path)
        local f = io.open(path, "r"); if not f then return nil end
        local s = f:read("*a"); f:close()
        local ok, t = pcall(serialization.unserialize, s); return ok and t or nil
      end)
      local at = E.place(msg, tb)
      local m = tostring(msg):gsub("^[%w_%-/]+%.lua:%d+: ", "")
      local fn = loadfile(HOME .. "/farm_net.lua")
      local t = fn and fn().realNow(HOME) or computer.uptime()
      local v, fix = E.classify(msg, tb, { repeats = E.repeats(J, m, at, t) })
      E.add(J, { m = m:sub(1, 300), at = at, v = v, fix = fix, w = "пульт робота упал" }, t)
      local f = io.open(p, "w")
      if f then f:write(serialization.serialize(J)); f:close() end
    end)
  end
  while true do
    local fn, lerr = loadfile(HOME .. "/farm_robot.lua")
    if not fn then journal("не загрузился farm_robot.lua: " .. tostring(lerr)); error(lerr, 0) end
    local tb
    local ok, res = xpcall(fn, function(e)
      if type(e) == "string" then local okT, t = pcall(debug.traceback, e, 2); tb = okT and t or e end
      return e
    end, "__child", table.unpack(cargs))
    if ok then
      if type(res) == "table" and res.shell then
        -- робот остаётся в консоли (#); ПК видит «ОСТАНОВЛЕН ВРУЧНУЮ» и может включить программу снова
        local sf = loadfile(HOME .. "/farm_shell.lua")
        if sf then local okS, inst = pcall(sf); if okS and type(inst) == "function" then pcall(inst, res.shell) end end
      end
      return
    end
    local logged = type(res) == "table" and res.farm
    local e = logged and tostring(res.m) or tostring(res)
    if e:find("interrupted") or not supervise then error(e, 0) end
    if not logged then journal(e, tb) end                         -- ошибка при запуске (до главного цикла)
    if fs.exists(HOME .. "/upd.flag") then error(e, 0) end       -- новая версия упала: откат делает boot.lua
    if computer.uptime() - lastFail > 3600 then fails = 0 end
    fails, lastFail = fails + 1, computer.uptime()
    local wait = fails > 5 and 60 or 10
    print("ic2farm: пульт робота упал: " .. e)
    print("Записано в журнал ошибок. Перезапуск через " .. wait .. " с (Ctrl+Alt+C — отмена).")
    local t0 = computer.uptime()
    while computer.uptime() - t0 < wait do
      local okP, perr = pcall(event.pull, 0.5)
      if not okP then if tostring(perr):find("interrupted") then return end; error(perr, 0) end
    end
    cargs = { "auto" }
  end
end
table.remove(args, 1)
local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local serialization = require("serialization")

local G = _G
local realPrint = print
local DIR = "/home/farm"
local CFG_PATH = DIR .. "/robot.cfg"
local OUT_PATH = DIR .. "/outbox.dat"
local CRASH_PATH = DIR .. "/crash.log"
local AUTO_LINE = "/home/farm/boot.lua"
local OLD_AUTO = { ["/home/max/run.lua"] = true, ["/home/crops/run.lua"] = true, ["crops run"] = true,
  ["crops run auto"] = true, [AUTO_LINE] = true, ["crops auto"] = true,
  ["/home/cnet/cn_robot.lua auto"] = true, ["/home/auto/auto.lua run"] = true, ["/home/auto/auto.lua run auto"] = true, ["auto run"] = true, ["auto run auto"] = true }
-- строка автозапуска СТАРОЙ программы грядок (MAX, ic2crops, пара, АВТО, crops_net): её отключаем, файлы не трогаем
local function isOldAuto(l)
  l = tostring(l or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if l == AUTO_LINE then return false end
  if OLD_AUTO[l] then return true end
  for _, p in ipairs({ "^/home/max/", "^/home/crops/", "^/home/duo/", "^/home/auto/", "^/home/cnet/cn_robot", "^max run", "^max$", "^crops run", "^crops auto" }) do
    if l:find(p) then return true end
  end
  return false
end

local function loadNet()
  local fn, err = loadfile(DIR .. "/farm_net.lua")
  if not fn then fn, err = loadfile("farm_net.lua") end
  if not fn then error("нет farm_net.lua: " .. tostring(err), 0) end
  return fn()
end
local N = loadNet()
local VERSION = N.VERSION

local UPD = (function()
  local fn = loadfile(DIR .. "/farm_update.lua")
  if not fn then return nil end
  local ok, m = pcall(fn)
  return ok and m or nil
end)()

-- общая схема ic2farm для всех режимов: Р (0,0) зарядка, сундуки 1..4 в ряд справа, поле x=1..N, z=0..N-1
local POS = { home = { 0, 0 }, supply = { 0, 1 }, input = { 0, 1 }, output = { 0, 2 }, trash = { 0, 3 }, store = { 0, 4 }, side = { 0, 5 } }
local ENG = {
  max = { main = DIR .. "/max/max.lua", libPath = DIR .. "/max/max_lib.lua", lib = "max_lib.lua" },
  auto = { main = DIR .. "/auto/auto.lua", libPath = DIR .. "/auto/auto_lib.lua", lib = "auto_lib.lua" },
}
local MODES = {
  disc3 = { engine = "auto", N = 3, title = "3x3 вывод семян", water = { { 2, -1 } } },
  max3 = { engine = "max", N = 3, title = "3x3 улучшение 31/31/1", water = { { 2, -1 } } },
  disc9 = { engine = "auto", N = 9, title = "9x9 вывод семян", water = { { 5, 4 } } },
}
-- настройки программы робота для режима (вместо max_cfg.lua / auto_cfg.lua)
local function modeCfg(md)
  local m = MODES[md] or MODES.disc9
  local c = { pos = {}, water = m.water }
  for k, v in pairs(POS) do c.pos[k] = { v[1], v[2] } end
  if m.engine == "auto" then
    c.fieldSize = m.N
  end
  return c
end
local function engOf(md)
  local m = MODES[md] or MODES.disc9
  local e = ENG[m.engine]
  return { main = e.main, libPath = e.libPath, lib = e.lib, title = m.title, size = m.N, pos = POS, engine = m.engine }
end

---------------------------------------------------------------- файлы
local function readTable(p)
  for _, path in ipairs({ p, p .. ".tmp" }) do
    local f = io.open(path, "r")
    if f then
      local s = f:read("*a"); f:close()
      local ok, t = pcall(serialization.unserialize, s or "")
      if ok and type(t) == "table" then return t end
    end
  end
  return nil
end
-- диск робота полон (запись не удалась): проблема на ПК + запись в журнал ошибок
local DISK = { full = false, at = -1e9, path = nil, logged = false }
local function diskFull(p)
  DISK.full, DISK.at, DISK.path = true, computer.uptime(), tostring(p)
end
local function writeTable(p, t)
  local s = N.ser(t)
  if not s then return false end
  local tmp = p .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then diskFull(tmp); return false end
  local w = f:write(s); f:close()
  if not w then diskFull(tmp); pcall(fs.remove, tmp); return false end
  if fs.exists(p) then fs.remove(p) end
  return fs.rename(tmp, p)
end
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

---------------------------------------------------------------- настройки робота
local cfg
local function saveCfg() pcall(writeTable, CFG_PATH, cfg) end
local function loadCfg()
  local c = readTable(CFG_PATH) or {}
  if type(c.job) ~= "table" then c.job = { running = false } end
  c.range = tonumber(c.range) or 64
  if type(c.name) ~= "string" then c.name = nil end
  return c
end

local function setAutostart(on)
  local rc = "/home/.shrc"
  local lines = {}
  local h = io.open(rc, "r")
  if h then
    for l in h:lines() do if not isOldAuto(l) and trim(l) ~= AUTO_LINE then lines[#lines + 1] = l end end
    h:close()
  end
  if on then lines[#lines + 1] = AUTO_LINE end
  h = io.open(rc, "w")
  if h then h:write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")); h:close() end
end

---------------------------------------------------------------- состояние пульта
local kind, P, mode      -- kind: программа ("max" | "auto"), mode: режим ("disc3" | "max3" | "disc9")
local net                -- связь (nil — нет карты)
local pc = { addr = nil, seen = -1e9 }
local ctl = { soft = false, now = false, nowFired = false, state = "idle", restartAt = nil, lastErr = nil, note = nil,
  updAfter = false, updNow = false, updRes = nil,
  hard = false, parking = false, parkUntil = 0,   -- ЖЁСТКАЯ ОСТАНОВКА с ПК
  pause = false, testReq = false, testing = false, exit = nil, lastAct = 0, tb = nil, reset = false }
local upd = nil          -- приём обновления: { v, files = {...}, need = { [p] = e }, ready }
local cur = { L = nil, st = nil, cnt = {}, alerts = {}, warns = {}, screen = nil, last = nil, pcfg = nil }
local idle = { L = nil, st = nil, at = -1e9 }
-- справочник культур — тот, что уже загрузила программа робота (L.D), без второй копии в памяти
local function getD()
  local L = cur.L or idle.L
  if L and type(L.D) == "table" then return L.D end
  return nil
end
local recent, recentOrder = {}, {}
local inLog, suppress = false, false
local stDirty, lastStSent = true, -1e9
local redraw = true
local pumping = false
local inflight = nil

local function now() return computer.uptime() end
local function pcOnline() return pc.addr ~= nil and now() - pc.seen < N.ONLINE end

---------------------------------------------------------------- буфер журнала (не доставленные на ПК строки)
-- 1.3.0: каждая строка помнит свою «эпоху» (ep) и номер (s). После перезагрузки недоставленные строки уходят на ПК
-- со СТАРЫМИ ep/s — ПК сам отбрасывает те, что уже получил (нет повторов), новые строки — в новой эпохе с 1.
-- Пропуск (буфер переполнился, пока не было связи) записан в первой оставшейся строке (g = сколько пропало перед ней):
-- ПК пишет об этом ровно один раз, даже если пакет пришёл дважды.
local OB = { ep = nil, nx = 1, h = 1, l = {}, bytes = 0, dirty = false, savedAt = 0 }
local OB_LIMIT = 48000
local OB_MAXN = 300      -- обычный журнал: не больше 300 недоставленных строк (старые удаляются)
local function newEpoch()
  local t = N.realNow(DIR) or 0
  return string.format("%d-%04d-%s", math.floor(t), math.random(0, 9999), tostring(computer.address and computer.address() or "r"):sub(1, 4))
end
function OB.load()
  -- 1.1.0: после каждого включения — НОВАЯ «эпоха» журнала и номера строк с 1. ПК при новой эпохе принимает
  -- строки заново (раньше номера продолжались со старого outbox.dat +1000, и если ПК ушёл дальше — новые строки
  -- молча терялись). Недоставленные строки из файла переносятся в новую эпоху.
  local t = readTable(OUT_PATH)
  OB.ep = newEpoch()
  OB.nx = 1
  OB.l, OB.h, OB.bytes = {}, 1, 0
  if t and type(t.l) == "table" then
    local oldEp = type(t.ep) == "string" and t.ep or nil
    local lastEp, lastS
    for _, e in ipairs(t.l) do
      if type(e) == "table" and type(e.m) == "string" then
        local ep = type(e.ep) == "string" and e.ep or oldEp
        local s = tonumber(e.s)
        -- старая эпоха/номер сохраняются, только если номера идут по порядку (иначе — новая эпоха)
        if not (ep and s and (lastEp ~= ep or not lastS or s > lastS)) then ep, s = OB.ep, OB.nx; OB.nx = OB.nx + 1 end
        if ep == OB.ep and s >= OB.nx then OB.nx = s + 1 end
        OB.l[#OB.l + 1] = { ep = ep, s = s, t = tonumber(e.t), m = e.m, g = tonumber(e.g) }
        lastEp, lastS = ep, s
        OB.bytes = OB.bytes + #e.m + 24
      end
    end
    local dr = tonumber(t.dr) or 0      -- файл 1.2.0: число пропущенных строк отдельно
    if dr > 0 and OB.l[1] then OB.l[1].g = (OB.l[1].g or 0) + dr end
  end
  OB.dirty = true
end
function OB.pending() return #OB.l - OB.h + 1 end
function OB.compact()
  if OB.h > 100 and OB.h > #OB.l / 2 then
    local n = {}
    for i = OB.h, #OB.l do n[#n + 1] = OB.l[i] end
    OB.l, OB.h = n, 1
  end
end
function OB.add(m)
  local e = { ep = OB.ep, s = OB.nx, t = N.realNow(DIR), m = N.cutU(m, 300) }
  OB.nx = OB.nx + 1
  OB.l[#OB.l + 1] = e
  OB.bytes = OB.bytes + #e.m + 24
  while (OB.bytes > OB_LIMIT or OB.pending() > OB_MAXN) and OB.pending() > 1 do
    local x = OB.l[OB.h]
    OB.l[OB.h] = false
    OB.h = OB.h + 1
    OB.bytes = OB.bytes - #x.m - 24
    local nh = OB.l[OB.h]
    nh.g = (nh.g or 0) + (x.g or 0) + 1
  end
  OB.compact()
  OB.dirty = true
end
function OB.head() return OB.l[OB.h] or nil end
function OB.ackTo(ep, s)
  while OB.h <= #OB.l and OB.l[OB.h].ep == ep and OB.l[OB.h].s <= s do
    OB.bytes = OB.bytes - #OB.l[OB.h].m - 24
    OB.l[OB.h] = false
    OB.h = OB.h + 1
  end
  OB.compact()
  OB.dirty = true
end
function OB.save()
  local l = {}
  for i = OB.h, #OB.l do l[#l + 1] = OB.l[i] end
  if writeTable(OUT_PATH, { ep = OB.ep, nx = OB.nx, v = 2, l = l }) then OB.dirty = false end   -- нет места — DISK.full
  OB.savedAt = now()
end

---------------------------------------------------------------- отправка
local function send(typ, body, to)
  if not net then return false end
  if ctl.reset and typ ~= "res" then return false end     -- сброс до заводских: роботу больше нечего сообщать
  to = to or pc.addr
  return net:send(to, typ, body)
end

local function flushLog()
  if not net or not pcOnline() then return end
  local t = now()
  if inflight and t - inflight.at < 5 then return end
  local batch, size = {}, 0
  local hd = OB.head()
  if not hd then inflight = nil; return end
  for i = OB.h, #OB.l do
    local e = OB.l[i]
    if e.ep ~= hd.ep then break end            -- в одном пакете — строки одной эпохи
    size = size + #e.m + 40
    if #batch > 0 and size > 4500 then break end
    batch[#batch + 1] = { s = e.s, t = e.t, m = e.m, g = e.g }
    if #batch >= 60 then break end
  end
  send("log", { ep = hd.ep, l = batch })
  inflight = { ep = hd.ep, upto = batch[#batch].s, at = t }
end


---------------------------------------------------------------- ЖУРНАЛ ОШИБОК (отдельно от обычного журнала)
local E = (function()
  local fn = loadfile(DIR .. "/farm_err.lua")
  if not fn then return nil end
  local ok, m = pcall(fn)
  return ok and m or nil
end)()
local ERR_PATH = DIR .. "/errors.dat"
local J
local function jLoad()
  if not J then J = E and E.load(ERR_PATH, readTable) or { l = {}, seq = 0 } end
  return J
end
-- o = { m = текст, tb = трассировка, at = место, v = вердикт, fix = что делать, recovered = прошло после повтора, w = что делал }
local function jAdd(o)
  if not E then return end
  jLoad()
  local m = N.cutU((tostring(o.m or "?"):gsub("^[%w_%-/]+%.lua:%d+: ", "")), 300)
  local at = o.at or E.place(o.m, o.tb)
  local t = N.realNow(DIR) or now()
  local v, fix, what = E.classify(o.m, o.tb, { v = o.v, fix = o.fix, recovered = o.recovered, repeats = E.repeats(J, m, at, t) })
  local e = E.add(J, { m = m, at = at, v = v, fix = fix, w = o.w or what, rc = o.recovered and true or nil, tb = (v == "prog" or v == "other") and o.tb and N.cutU(tostring(o.tb), 300) or nil }, t)
  writeTable(ERR_PATH, J)
  if pcOnline() then pcall(send, "er", { l = { e }, seq = J.seq }) end
  stDirty = true
  return e
end
-- «диск полон»: одна запись в журнал на каждый новый случай
local function diskCheck()
  if DISK.full and not DISK.logged then
    DISK.logged = true
    jAdd({ m = "не записался файл " .. tostring(DISK.path) .. " — диск робота полон", v = "hw",
      fix = "Освободите диск робота (удалите старые программы в /home) или поставьте диск больше." })
  end
  if DISK.full and now() - DISK.at > 600 then DISK.full, DISK.logged = false, false end   -- 10 минут без ошибок — снято
end

---------------------------------------------------------------- ПОБОЧНЫЕ СЕМЕНА (режимы «вывод семян»)
-- Вид не тот, что выводим: мешки — в сундук 5 «Побочные семена» (нет сундука 5 — в 4 «Запас»). Здесь — список:
-- вид, лучшие гены, когда, сколько. Очищается ТОЛЬКО когда робот стоит и получил другое задание (режим/культура).
local SIDE_PATH = DIR .. "/side.dat"
local SIDE
local function sideLoad()
  if not SIDE then
    SIDE = readTable(SIDE_PATH) or {}
    if type(SIDE.l) ~= "table" then SIDE.l = {} end
    SIDE.ep = tonumber(SIDE.ep) or 1
  end
  return SIDE
end
-- x = { id, ru, gr, ga, re, n = мешков, ch = номер сундука (5|4|3) }
local function sideAdd(x)
  local S = sideLoad()
  if type(x) ~= "table" or not x.id then return end
  local e
  for _, y in ipairs(S.l) do if y.id == x.id then e = y end end
  local t = N.realNow(DIR)
  if not e then e = { id = tostring(x.id), ru = x.ru, t = t, c = 0, n = 0, tr = 0 }; S.l[#S.l + 1] = e end
  e.c = (e.c or 0) + 1
  e.last = t
  if x.ch == 3 then e.tr = (e.tr or 0) + (tonumber(x.n) or 0) else e.n = (e.n or 0) + (tonumber(x.n) or 0) end
  if tonumber(x.gr) and (not e.gr or x.gr + (x.ga or 0) > e.gr + (e.ga or 0)) then e.gr, e.ga, e.re = x.gr, x.ga, x.re end
  e.ch = x.ch
  while #S.l > 60 do table.remove(S.l, 1) end
  S.total = (tonumber(S.total) or 0) + 1
  writeTable(SIDE_PATH, S)
  stDirty = true
end
-- новое задание (другой режим или культура) — список очищается
local function sideTask(md, tg)
  local S = sideLoad()
  if S.md == nil and S.tg == nil and #S.l == 0 then S.md, S.tg = md, tg; writeTable(SIDE_PATH, S); return false end
  if S.md == md and S.tg == tg then return false end
  SIDE = { l = {}, ep = S.ep + 1, md = md, tg = tg }
  writeTable(SIDE_PATH, SIDE)
  stDirty = true
  return true
end

---------------------------------------------------------------- данные для ПК
local function progLib()
  if cur.L then return cur.L end
  return idle.L
end
local function progState()
  if cur.L and cur.st then return cur.st end
  return idle.st
end
local function phaseOf(st)
  if not st then return nil end
  if kind == "max" then return st.phase end
  if kind == "auto" then
    -- как L.phaseOf в auto_lib.lua: prep | discover | stat | top | finish | done | wait
    if type(st.job) ~= "table" then return st.final and "done" or nil end
    if st.need and st.job.phase ~= "done" then return "wait" end
    if st.job.phase == "breed" then return st.job.sub or "discover" end
    return st.job.phase
  end
  return st.job and st.job.phase or (st.final and "done") or nil
end
local function targetOf(st)
  if not st then return nil end
  if kind == "max" then return st.target end
  return (st.job and st.job.target) or (st.final and st.final.target) or nil
end
local function isDone(st)
  if not st then return false end
  if kind == "max" then return st.phase == "done" end
  if kind == "auto" then return st.job ~= nil and st.job.phase == "done" end
  return st.final ~= nil
end

-- настройки программы робота для текущего режима
local function progCfg()
  if not cur.pcfg then cur.pcfg = modeCfg(mode) end
  return cur.pcfg
end

-- что есть у робота (ПК предупредит, если чего-то не хватает)
local function caps()
  local c = { geo = component.isAvailable("geolyzer"), ic = component.isAvailable("inventory_controller"),
    wl = net and net.wireless or false, inet = component.isAvailable("internet"),
    mem = math.floor(computer.totalMemory() / 1024), en = math.floor(computer.maxEnergy()) }
  pcall(function() c.inv = component.robot.inventorySize() end)
  pcall(function() if UPD then local f = UPD.freeSpace(DIR); if f then c.disk = math.floor(f / 1024) end end end)
  return c
end
local capsCache, capsAt, manV = nil, -1e9, nil

local function genes(r)
  if type(r) ~= "table" or r.gr == nil then return nil end
  return { gr = tonumber(r.gr), ga = tonumber(r.ga), re = tonumber(r.re) }
end

local function statusBody()
  local st = progState()
  local L = progLib()
  local b = { n = cfg.name, k = kind, md = cfg.mode, v = VERSION, pv = L and L.VERSION, ep = OB.ep, s = ctl.state,
    en = math.floor(computer.energy() / math.max(1, computer.maxEnergy()) * 100 + 0.5), q = OB.pending(),
    err = ctl.lastErr, note = ctl.note, last = cur.last and N.cutU(cur.last, 120) or nil }
  if ctl.state == "restart" and ctl.restartAt then b.ra = math.max(0, math.floor(ctl.restartAt - now())) end
  if (ctl.state == "run") and cur.L and cur.L.stopRequested then b.s = "stopping" end
  if cfg.manual or ctl.hard then b.s = "manual" end
  if cfg.paused then b.pz = true end
  if ctl.testing then b.s = "test"; b.tp = ctl.testPct; b.tx = ctl.testTxt end
  if type(cfg.lastTest) == "table" then b.tv, b.tt, b.tk = N.cutU(tostring(cfg.lastTest.verdict), 150), cfg.lastTest.t, cfg.lastTest.v end
  b.ia = math.floor(now() - (ctl.lastAct or 0))                      -- секунд без единого действия (зависание)
  b.je = jLoad().seq
  do local S = sideLoad(); b.sd, b.se = #S.l, S.ep end
  if DISK.full then b.dk = 1 end
  if ctl.home then b.hm = N.cutU(ctl.home, 150) end
  if now() - capsAt > 60 then
    capsCache, capsAt = caps(), now()
    local man = UPD and UPD.readManifest(DIR)
    manV = man and man.v or nil
  end
  b.mv = manV
  b.cap = capsCache
  if upd then b.up = upd.ready and "ready" or ("recv " .. tostring(upd.v)) end
  if ctl.updRes then b.ur = N.cutU(ctl.updRes, 150) end
  if st then
    b.tg = targetOf(st)
    b.ph = phaseOf(st)
    -- проверка поля: ok / список замечаний (первые)
    if type(st.verify) == "table" then
      local vp = type(st.verify.p) == "table" and st.verify.p or {}
      local list = {}
      for i = 1, math.min(#vp, 4) do if type(vp[i]) == "table" then list[#list + 1] = N.cutU(tostring(vp[i].t), 110) end end
      b.vf = { ok = st.verify.ok and true or false, n = #vp }
      b.vp = list
    end
    b.stat = type(st.stat) == "table" and st.stat or nil
    if kind == "max" then
      b.best = genes(st.best)
      local g = 0
      for _, x in pairs(st.bags or {}) do if type(x) == "table" and x.goal then g = g + 1 end end
      b.goal = g
      b.goalN = tonumber(progCfg().goalCopies) or 2
      b.fin = type(st.final) == "table" and { gr = st.final.gr, ga = st.final.ga, re = st.final.re, count = st.final.count } or nil
    elseif kind == "auto" then
      local pc2 = progCfg()
      local cap = math.min(23, tonumber(pc2.goalGrowth) or 23)
      local job = type(st.job) == "table" and st.job or {}
      local plan = type(st.plan) == "table" and st.plan or {}
      local steps = type(plan.steps) == "table" and plan.steps or {}
      local si = math.max(1, math.min(#steps, tonumber(job.step) or 1))
      local sid = (#steps > 0 and type(steps[si]) == "table") and steps[si].id or b.tg
      local best, bestSc, par, parS = nil, nil, 0, 0
      for _, r in pairs(st.cells or {}) do
        if type(r) == "table" and r.id then
          if r.id == b.tg then
            par = par + 1
            if r.gr and r.gr <= cap then
              local sc = (r.ga or 0) + (r.gr or 0) - 4 * math.max(0, (r.re or 0) - 1)
              if not bestSc or sc > bestSc then best, bestSc = r, sc end
            end
          end
          if r.id == sid then parS = parS + 1 end
        end
      end
      b.best = genes(best)
      b.par = par
      b.sid, b.parS = sid, parS
      b.step, b.nst = (#steps > 0) and si or 0, #steps
      b.say = type(st.planSay) == "string" and N.cutU(st.planSay, 190) or nil
      b.src = plan.source
      local top = 0
      for _, x in pairs(st.bags or {}) do if type(x) == "table" and x.top then top = top + 1 end end
      b.top = top
      b.topN = tonumber(pc2.topBags) or 3
      b.stepN = tonumber(pc2.stepParents) or 6
      if type(st.need) == "table" then b.need = N.cutU(tostring(st.need.t or st.need.k or "?"), 150) end
      local nskip = 0
      for _ in pairs(type(st.skip) == "table" and st.skip or {}) do nskip = nskip + 1 end
      local prep = type(st.prep) == "table" and st.prep or {}
      b.prep = { n = tonumber(prep.n) or 0, all = (tonumber(pc2.fieldSize) or 9) ^ 2, skip = nskip, done = prep.done and true or nil }
      b.mutN = tonumber(st.mutN) or 0
      if type(st.stock) == "table" then
        local stk, n = {}, 0
        for id, v in pairs(st.stock) do
          if type(id) == "string" and #id <= 16 and tonumber(v) and n < 30 then stk[id] = tonumber(v); n = n + 1 end
        end
        b.stk = stk
      end
      b.fin = type(st.final) == "table" and { tg = st.final.target, gr = st.final.gr, ga = st.final.ga, re = st.final.re, q = st.final.quality, n = st.final.n } or nil
    else
      local pc2 = progCfg()
      local cap = math.min(23, tonumber(pc2.goalGrowth) or 23)
      local best, bestSc, par = nil, nil, 0
      for _, r in pairs(st.cells or {}) do
        if type(r) == "table" and r.id and r.id == b.tg then
          par = par + 1
          if r.gr and r.gr <= cap then
            local sc = (r.ga or 0) + (r.gr or 0) - 4 * math.max(0, (r.re or 0) - 1)
            if not bestSc or sc > bestSc then best, bestSc = r, sc end
          end
        end
      end
      b.best = genes(best)
      b.par = par
      local top = 0
      for _, x in pairs(st.bags or {}) do if type(x) == "table" and x.top then top = top + 1 end end
      b.top = top
      b.topN = 1 + (tonumber(pc2.spareTop) or 2)
      b.md = st.modeOverride or st.detected or pc2.mode or "auto"
      b.disc = st.job and st.job.discovered or nil
      b.fin = type(st.final) == "table" and { tg = st.final.target, gr = st.final.gr, ga = st.final.ga, re = st.final.re, q = st.final.quality } or nil
    end
  end
  b.cnt = cur.cnt
  local w = {}
  if kind == "max" then
    for _, x in ipairs(cur.warns or {}) do w[#w + 1] = N.cutU(x, 160) end
  else
    local t = now()
    for _, a in pairs(cur.alerts) do if t - a.t < 1200 then w[#w + 1] = N.cutU(a.m, 160) end end
  end
  if not net then w[#w + 1] = "Нет сетевой карты" end
  if #w > 0 then b.w = w end
  -- «ОШИБКА» на ПК: робот работает, но стоит из-за проблемы (нет палок, сундук полон, застрял, сбой, не хватает ресурсов)
  local bad
  if ctl.state == "restart" then bad = "сбой программы: " .. tostring(ctl.lastErr or "?")
  elseif ctl.state == "run" or ctl.state == "stopping" then
    if kind == "auto" and b.need then bad = "Роботу не хватает: " .. b.need .. ". Положите в сундук 1" end
    if not bad and kind == "max" then
      local BADW = { "НЕТ ПАЛОК", "НЕ ВИДИТ ГЕНЫ", "Нет сундука", "полон", "пропало", "Роботу не хватает" }
      for _, m in ipairs(cur.warns or {}) do
        for _, k in ipairs(BADW) do if tostring(m):find(k, 1, true) then bad = m; break end end
        if bad then break end
      end
    end
    if not bad and kind ~= "max" then
      local t = now()
      local BADA = { sticks = true, nostick = true, invfull = true, outfull = true, nosupply = true, noout = true, notrash = true,
        noinput = true, nomat = true, scanfull = true, path = true, plan = true, charge = true, need = true, needseed = true,
        nochest = true, full = true, notrowel = true }
      for k, a in pairs(cur.alerts) do
        if t - a.t < 180 and BADA[k] then bad = a.m; break end
      end
    end
  end
  if bad then b.bad = N.cutU(bad, 150) end
  return b
end

local function sendStatus(to)
  if not net then return end
  if not to and not pcOnline() then return end
  local ok = pcall(function() send("st", statusBody(), to) end)
  stDirty = false
  lastStSent = now()
  return ok
end

local function fieldBody()
  local st = progState() or {}
  local cells = {}
  local Nsz = P.size
  local function rec(c, r)
    if type(r) ~= "table" then return c end
    local id = r.id or r.assumed
    if id then c.id = tostring(id); c.gr, c.ga, c.re = tonumber(r.gr), tonumber(r.ga), tonumber(r.re); c.sz = tonumber(r.size) end
    if r.foreign then c.f = 1 end
    if type(r.child) == "table" then c.ch = { gr = tonumber(r.child.gr), ga = tonumber(r.child.ga), re = tonumber(r.child.re), p = r.child.purpose } end
    if r.dbl or r.double then c.d = 1 end
    return c
  end
  local scells = type(st.cells) == "table" and st.cells or {}
  if kind == "max" then
    local badK = {}
    if type(st.verify) == "table" and type(st.verify.p) == "table" then
      for _, pr in ipairs(st.verify.p) do if type(pr) == "table" and pr.key then badK[pr.key] = true end end
    end
    for x = 1, 3 do for z = 0, 2 do
      local key = x .. "," .. z
      local cc = rec({ x = x, z = z, t = ((x + z) % 2 == 1) and "P" or "X" }, scells[key])
      if badK[key] then cc.bd = 1 end
      cells[#cells + 1] = cc
    end end
  elseif kind == "auto" then
    local L = progLib()
    local F
    if L and L.buildField then
      local ok, f = pcall(L.buildField, progCfg(), {})
      if ok then F = f end
    end
    if F then
      Nsz = F.N
      local skip = type(st.skip) == "table" and st.skip or {}
      local badK = {}
      if type(st.verify) == "table" and type(st.verify.p) == "table" then
        for _, pr in ipairs(st.verify.p) do if type(pr) == "table" and pr.key then badK[pr.key] = true end end
      end
      for _, c in ipairs(F.allRoute or F.cells) do
        local cc = rec({ x = c.x, z = c.z, t = c.t }, scells[c.key])
        if skip[c.key] then cc.sk = (skip[c.key] == "вода") and 1 or 2 end
        if badK[c.key] then cc.bd = 1 end
        cells[#cells + 1] = cc
      end
    end
  else
    local L = progLib()
    local F
    if L and L.buildField then
      local ok, f = pcall(L.buildField, progCfg())
      if ok then F = f end
    end
    if F then
      Nsz = F.N
      for _, c in ipairs(F.cells) do cells[#cells + 1] = rec({ x = c.x, z = c.z, t = c.t }, scells[c.key]) end
    end
  end
  local bad = {}
  if type(st.verify) == "table" and type(st.verify.p) == "table" then
    for i, pr in ipairs(st.verify.p) do
      if i > 60 then break end
      if type(pr) == "table" and pr.key then bad[#bad + 1] = { k = tostring(pr.key), t = N.cutU(tostring(pr.t), 110) } end
    end
  end
  return { N = Nsz, k = kind, md = cfg.mode, tg = targetOf(st), c = cells, vp = bad, w = (MODES[mode] or {}).water }
end

local function infoBody()
  local c = progCfg()
  local b = { k = kind, md = cfg.mode, pos = c.pos, N = P.size, cap = caps() }
  if kind == "max" then
    b.goal = { gr = 31, ga = 31, re = 1 }
    b.startSeeds, b.goalCopies, b.sticksKeep = c.startSeeds or 5, c.goalCopies or 2, c.sticksKeep or 96
    b.useWeedEx = c.useWeedEx ~= false
    b.produce = c.produce or "trash"
  elseif kind == "auto" then
    b.N = tonumber(c.fieldSize) or 9
    b.goal = { gr = 23, ga = 31, re = 1 }
    b.topBags = 3
    b.stepN = (b.N <= 3) and 4 or 6
  else
    b.N = tonumber(c.fieldSize) or 9
    b.goal = { gr = math.min(23, tonumber(c.goalGrowth) or 23), ga = tonumber(c.goalGain) or 31, re = tonumber(c.maxResistance) or 1 }
    b.useWeedEx = c.useWeedEx ~= false
    b.produce = c.produce or "output"
    b.mode = c.mode or "auto"
    b.skipCenter = false
    for _, s in ipairs(type(c.skip) == "table" and c.skip or {}) do if s == "center" then b.skipCenter = true end end
    b.spareTop = c.spareTop or 2
  end
  return b
end

---------------------------------------------------------------- регулярные дела (таймер, перехваты)
local markGoodLater   -- задаётся в main
-- обычный журнал программы робота: только последние 200 строк
local function trimLines(path, keep)
  if not path or not fs.exists(path) then return end
  local f = io.open(path, "r")
  if not f then return end
  local t = {}
  for l in f:lines() do t[#t + 1] = l end
  f:close()
  if #t <= keep + 40 then return end
  local w = io.open(path .. ".tmp", "w")
  if not w then diskFull(path); return end
  local ok = w:write(table.concat(t, "\n", #t - keep + 1, #t) .. "\n"); w:close()
  if not ok then diskFull(path); pcall(fs.remove, path .. ".tmp"); return end
  fs.remove(path); fs.rename(path .. ".tmp", path)
end
local trimAt = -1e9
local function pump()
  if pumping then return end
  pumping = true
  pcall(function()
    local t = now()
    if markGoodLater then markGoodLater(t) end
    if stDirty and t - lastStSent >= 1 then sendStatus() end
    flushLog()
    if OB.dirty and t - OB.savedAt > 10 then OB.save() end
    diskCheck()
    if t - trimAt > 120 then
      trimAt = t
      local L = progLib()
      if L and L.LOG then trimLines(L.LOG, 200); if fs.exists(L.LOG .. ".old") then fs.remove(L.LOG .. ".old") end end
      trimLines(CRASH_PATH, 200)
    end
  end)
  pumping = false
end

local function logLine(msg)
  msg = tostring(msg or "")
  if msg:match("^%s*$") then return end
  cur.last = msg
  OB.add(msg)
  pump()
end

---------------------------------------------------------------- команды от ПК
local function loadIdle(force)
  if not force and idle.L and now() - idle.at < 10 then return end
  idle.at = now()
  if not idle.L then
    local env = setmetatable({}, { __index = G })
    env.FARM_HOME, env.FARM_DIR, env.FARM_POS, env.FARM_CFG = DIR, DIR .. "/data/" .. mode, DIR .. "/pos.dat", progCfg()
    pcall(function() if not fs.exists(env.FARM_DIR) then fs.makeDirectory(env.FARM_DIR) end end)
    env.loadfile = function(path, mode, e)
      local f = io.open(path, "r")
      if not f then return nil, "нет файла " .. tostring(path) end
      local src = f:read("*a"); f:close()
      return load(src, "=" .. path, "t", e or env)
    end
    env.print = function() end
    local fn = env.loadfile(P.libPath)
    if fn then
      local ok, L = pcall(fn)
      if ok and type(L) == "table" then idle.L = L end
    end
  end
  if idle.L then
    local ok, st = pcall(idle.L.loadState)
    if ok and type(st) == "table" then idle.st = st end
  end
end

local function speciesName(id)
  local D = getD()
  if D and D.ru then
    local ok, s = pcall(D.ru, id)
    if ok and s then return (tostring(s):gsub(" %(.*%)$", "")) end
  end
  return tostring(id)
end

-- запуск/продолжение: меняет файл состояния программы так же, как её меню (max: выбор культуры; crops: новая цель)
local function setMode(md)
  mode = MODES[md] and md or "disc9"
  P = engOf(mode)
  kind = P.engine
  cur.pcfg = nil
  idle.L, idle.st, idle.at = nil, nil, -1e9
  redraw = true
end

local function applyStart(target, newMode)
  if newMode and newMode ~= cfg.mode then
    if not MODES[newMode] then return false, "неизвестный режим: " .. tostring(newMode) end
    cfg.mode = newMode
    saveCfg()
    setMode(newMode)
    logLine("Режим: " .. MODES[newMode].title)
  end
  if not cfg.mode then return false, "сначала выберите режим" end
  loadIdle(true)
  local L = idle.L
  if not L then return false, "не загрузилась программа робота (" .. P.libPath .. ")" end
  local st = idle.st or {}
  local D = getD()
  if target then
    if not D or not D.species or not D.species[target] then return false, "неизвестная культура: " .. tostring(target) end
  end
  if kind == "max" then
    st.cells = st.cells or {}; st.bags = st.bags or {}; st.stat = st.stat or {}; st.phase = st.phase or 1
    if st.phase == "done" then
      if not target then return false, "семечко уже готово — выбери культуру для нового запуска" end
      st = { cells = {}, bags = {}, stat = {}, phase = 1, target = nil }   -- как «max new»
    end
    if not target then
      if not st.target then return false, "культура не выбрана" end
    elseif st.target ~= target then
      if st.phase == "finish" then return false, "робот не закончил сбор поля — нажми ПРОДОЛЖИТЬ" end
      -- как в меню max (chooseTarget)
      st.target = target
      st.phase = 1
      st.best = nil
      for _, b in pairs(st.bags or {}) do if type(b) == "table" then b.goal = nil end end
      st.firstGoal, st.goalWait = nil, 0
      st.verify = nil          -- новая культура — поле проверить заново (руда под пашней)
      for _, r in pairs(st.cells or {}) do if type(r) == "table" then r.child = nil end end
    end
  elseif kind == "auto" then
    if target then
      if st.job and st.job.phase == "finish" and st.job.target ~= target then
        return false, "робот не закончил снятие поля — нажми ПРОДОЛЖИТЬ"
      end
      if not (st.job and st.job.target == target and st.job.phase ~= "done") then
        L.newJob(st, target)
        local function both(m) pcall(L.log, m); logLine(m) end
        local sp = D.species[target]
        both("ЦЕЛЬ: " .. D.ru(target) .. ". " .. (sp.needs or ""))
        if L.PL and L.PL.plan then
          local okP, pl = pcall(L.PL.plan, D, target, type(st.stock) == "table" and st.stock or {}, { fieldN = P.size })
          if okP and type(pl) == "table" and pl.ok then
            both("ПЛАН: " .. tostring(L.PL.sayChain(D, pl)))
            for _, l in ipairs(L.PL.stepLines(D, pl)) do both("  " .. l) end
          elseif okP and type(pl) == "table" then
            return false, tostring(pl.err)
          end
        end
      end
    else
      if not st.job or st.job.phase == "done" then return false, "культура не выбрана" end
    end
  else
    if target then
      if st.job and st.job.phase == "finish" and st.job.target ~= target then
        return false, "робот не закончил сбор поля — нажми ПРОДОЛЖИТЬ"
      end
      if not (st.job and st.job.target == target and st.job.phase ~= "done") then
        -- как startJob в crops.lua
        st.job = { target = target, phase = "discover", started = L.now(), discovered = 0 }
        st.final = nil
        st.warnMat = nil
        local sp = D.species[target]
        local function both(m) pcall(L.log, m); logLine(m) end
        both("ЦЕЛЬ: " .. D.ru(target) .. ". " .. (sp.needs or ""))
        if sp.parents and #sp.parents > 0 then
          local names = {}
          for _, p in ipairs(sp.parents) do names[#names + 1] = D.ru(p) end
          both("  родители для открытия: " .. table.concat(names, ", ") .. " (" .. tostring(sp.chance) .. ")")
        end
        both("  положи в «Семена от игрока»: " .. D.startText(target))
        if sp.ore then both("  !! ПОД ГРЯДКОЙ нужна: " .. sp.ore .. " — иначе растение не дозреет.") end
      end
    else
      if not st.job or st.job.phase == "done" then return false, "цель не выбрана" end
    end
    if target then st.final = nil end
  end
  local ok, err = pcall(L.saveState, st)
  if not ok then return false, "не записалось состояние: " .. tostring(err) end
  idle.st = st
  -- другое задание (режим или культура) — список «Побочные семена» начинается заново
  if sideTask(cfg.mode, targetOf(st)) then logLine("Новое задание — список «Побочные семена» очищен.") end
  return true, targetOf(st)
end

---------------------------------------------------------------- обновление по сети (файлы с ПК)
local function updCmd(op, b)
  if op == "upb" then
    local v = N.str(b.v, 20)
    if not v or type(b.files) ~= "table" then return false, "плохое начало обновления" end
    local files, total = {}, 0
    for i = 1, math.min(#b.files, 40) do
      local e = b.files[i]
      local pth = type(e) == "table" and N.str(e.p, 60)
      if not pth or not pth:match("^[%w_/%.%-]+$") or pth:find("%.%.") or pth:sub(1, 1) == "/" or pth == "boot.lua" then
        return false, "плохой путь файла"
      end
      local sz, sm = N.num(e.s, 0, 400000), N.num(e.c, 0, 2 ^ 32)
      if not sz or not sm then return false, "плохой размер/сумма" end
      files[#files + 1] = { p = pth, s = math.floor(sz), c = math.floor(sm), r = "r" }
    end
    local need, order = {}, {}
    for _, e in ipairs(UPD.changed(DIR, files)) do need[e.p] = e; order[#order + 1] = e.p; total = total + e.s end
    local free = UPD.freeSpace(DIR)
    if free and free < total * 2 + 16384 then
      return false, "мало места на диске робота: нужно " .. math.ceil((total * 2 + 16384) / 1024) .. " КБ, свободно " .. math.floor(free / 1024) .. " КБ"
    end
    UPD.rmTree(DIR .. "/new")
    fs.makeDirectory(DIR .. "/new")
    upd = { v = v, files = files, need = need, order = order, ready = false, at = now() }
    stDirty = true
    logLine("Обновление " .. v .. " с ПК: нужно файлов " .. #order .. ".")
    return true, "need:" .. table.concat(order, ",")
  end
  if op == "upr" then
    if cfg.job.running then return false, "Сначала остановите робота (СТОП)." end
    local okR, why = UPD.rollback(DIR, "по команде с ПК")
    if not okR then return false, why end
    logLine("Откат обновления по команде с ПК — перезагрузка.")
    ctl.reboot = true
    return true, "Робот вернул прежнюю версию и перезагружается."
  end
  if not upd then return false, "обновление не начато" end
  if op == "upf" then
    local pth = N.str(b.p, 60)
    local e = pth and upd.need[pth]
    if not e or type(b.d) ~= "string" then return false, "лишний файл" end
    local o = N.num(b.o, 0, 400000)
    local path = DIR .. "/new/" .. pth
    local size = fs.exists(path) and fs.size(path) or 0
    if not o then return false, "плохое смещение" end
    if o < size then return true, "ok" end                       -- повтор (ответ потерялся)
    if o > size then return false, "пропущен кусок файла " .. pth end
    if size + #b.d > e.s then return false, "файл длиннее, чем в манифесте: " .. pth end
    if UPD.mkdirs then UPD.mkdirs(path) end
    local f = io.open(path, "ab")
    if not f then return false, "не записать " .. pth end
    f:write(b.d); f:close()
    upd.at = now()
    return true, "ok"
  end
  if op == "upc" then
    for _, pth in ipairs(upd.order) do
      local okC, why = UPD.checkNew(DIR, upd.need[pth])
      if not okC then
        UPD.rmTree(DIR .. "/new")
        logLine("!! Обновление отклонено: " .. tostring(why) .. ". Старая версия работает дальше.")
        upd = nil
        return false, "проверка не прошла: " .. tostring(why)
      end
    end
    upd.ready = true
    if #upd.order == 0 then
      UPD.writeManifest(DIR, upd.v, upd.files)
      upd = nil
      return true, "Файлы уже новые."
    end
    if cfg.job.running or cur.L then
      ctl.updAfter = true
      ctl.soft = true
      if cur.L then cur.L.stopRequested = true end
      logLine("Обновление " .. upd.v .. " проверено. Закончу обход, обновлюсь и продолжу работу.")
      return true, "Принято. Робот закончит обход, обновится и продолжит."
    end
    ctl.updNow = true
    logLine("Обновление " .. upd.v .. " проверено — ставлю и перезагружаюсь.")
    return true, "Принято. Робот обновится и перезагрузится."
  end
  return false, "?"
end

local function applyUpdate()
  if not (upd and upd.ready and UPD) then return end
  local list = {}
  for _, e in ipairs(upd.files) do if upd.need[e.p] then list[#list + 1] = e end end
  local prevV = (UPD.readManifest(DIR) or {}).v or VERSION
  local okA, err = UPD.apply(DIR, list, upd.v, prevV, upd.files)
  if not okA then
    logLine("!! Обновление не встало: " .. tostring(err) .. " — возвращаю прежнее.")
    UPD.rollback(DIR, err)
  else
    logLine("Обновление " .. upd.v .. " установлено — перезагрузка.")
  end
  upd = nil
  pcall(OB.save); saveCfg()
  pcall(sendStatus)
  computer.shutdown(true)
end

local function remember(id, res)
  recent[id] = res
  recentOrder[#recentOrder + 1] = id
  while #recentOrder > 20 do recent[table.remove(recentOrder, 1)] = nil end
end

local function doCmd(from, b)
  local id = N.str(b.id, 40)
  if not id then return end
  if recent[id] then send("res", recent[id], from); return end
  local op = N.str(b.op, 20)
  local ok, msg = false, "неизвестная команда"
  if not cfg.pc then cfg.pc = from; saveCfg() end      -- «свой» ПК: только от него принимаются обновления
  if op == "start" then
    local target = b.target and N.str(b.target, 40) or nil
    local newMode = b.mode and N.str(b.mode, 10) or nil
    if newMode and not MODES[newMode] then newMode = nil end
    if cfg.job.running then
      local tg = targetOf(progState())
      if newMode and newMode ~= cfg.mode then ok, msg = false, "Робот сейчас работает в другом режиме. Сначала нажмите СТОП."
      elseif not target or target == tg then ok, msg = true, "Робот уже работает."
      else ok, msg = false, "Робот сейчас работает. Сначала нажми СТОП." end
    elseif cur.L or ctl.state == "run" or ctl.state == "stopping" then
      ok, msg = false, "Робот ещё заканчивает обход и останавливается. Подожди, пока встанет, и запусти снова."
    else
      local okS, res = applyStart(target, newMode)
      if okS then
        cfg.job.running = true
        cfg.job.target = res
        cfg.paused, ctl.pause = nil, false
        saveCfg()
        ctl.soft, ctl.now, ctl.nowFired = false, false, false
        ctl.note = nil
        logLine("Команда с ПК: запуск — " .. speciesName(res))
        ok, msg = true, "Робот запускается: " .. speciesName(res)
      else
        ok, msg = false, res
      end
    end
  elseif op == "stop" or op == "stopnow" then
    if cfg.job.running then
      ctl.soft = true
      cfg.paused, ctl.pause = nil, false            -- СТОП снимает паузу
      if op == "stopnow" then ctl.now = true end
      if cur.L then cur.L.stopRequested = true end
      cfg.job.running = false
      saveCfg()
      logLine(op == "stopnow" and "Команда с ПК: СТОП СРАЗУ (робот прервётся на ближайшем шаге и полетит домой)."
        or "Команда с ПК: стоп после текущего обхода.")
      ok, msg = true, op == "stopnow" and "Робот остановится сразу и полетит домой." or "Робот остановится после текущего обхода."
    else
      ok, msg = true, "Робот и так стоит."
    end
  elseif op == "recheck" or op == "skipbad" then
    if cur.L and cfg.job.running then
      if op == "recheck" then cur.L.recheck = true; ok, msg = true, "Робот проверит поле снова (через несколько секунд)."
      elseif kind ~= "auto" then ok, msg = false, "В режиме «3x3 улучшение» нужны все 9 клеток — исправьте поле."
      else cur.L.skipBad = true; ok, msg = true, "Робот пропустит плохие клетки и начнёт работу." end
      logLine(op == "recheck" and "Команда с ПК: проверить поле снова." or "Команда с ПК: работать без плохих клеток.")
    else
      ok, msg = false, "Робот не работает. Нажмите ЗАПУСК — поле он проверит первым делом."
    end
  elseif op == "pause" then
    if not cfg.job.running then ok, msg = false, "Робот не работает — ставить на паузу нечего."
    elseif cfg.paused then ok, msg = true, "Робот уже на паузе."
    else
      cfg.paused, ctl.pause = true, true; saveCfg()
      logLine("Команда с ПК: ПАУЗА (после текущего шага).")
      ok, msg = true, "Робот встанет на паузу после текущего шага."
    end
  elseif op == "resume" then
    if not cfg.paused then ok, msg = true, "Робот не на паузе."
    else
      cfg.paused, ctl.pause = nil, false; saveCfg()
      logLine("Команда с ПК: ПРОДОЛЖИТЬ после паузы.")
      ok, msg = true, "Робот продолжает работу."
    end
  elseif op == "hardstop" then
    ctl.hard, ctl.exit = true, ctl.exit or "hard"
    cfg.manual, cfg.paused, ctl.pause = true, nil, false
    cfg.job.running = false
    saveCfg()
    if cur.L then cur.L.stopRequested = true end
    logLine("!! ЖЁСТКАЯ ОСТАНОВКА с ПК: робот бросает работу, выключает программу и выходит в консоль (#).")
    ok, msg = true, "Робот остановлен. Программа выключается, на роботе будет консоль (#)."
  elseif op == "unmanual" then
    ok, msg = true, "Программа робота уже включена."
  elseif op == "factory" then
    if cfg.pc and cfg.pc ~= from then ok, msg = false, "Сброс принимается только от своего ПК."
    else
      ctl.hard, ctl.exit, ctl.reset = true, "reset", true
      cfg.job.running = false
      if cur.L then cur.L.stopRequested = true end
      logLine("!! СБРОС ДО ЗАВОДСКИХ с ПК: робот удаляет всё в /home и перезагружается как новый.")
      ok, msg = true, "Робот очищается и перезагрузится как новый (чистый OpenOS)."
    end
  elseif op == "selftest" then
    if ctl.testing or ctl.testReq then ok, msg = true, "Тест уже идёт."
    else
      ctl.testReq = true
      logLine("Команда с ПК: ТЕСТ ОШИБОК (около 2 минут; работа на это время на паузе).")
      ok, msg = true, "Тест начат: около 2 минут. Работа на это время на паузе."
    end
  elseif op == "errs" then
    local JJ = jLoad()
    local l = {}
    for i = math.max(1, #JJ.l - 59), #JJ.l do l[#l + 1] = JJ.l[i] end
    ok, msg = true, "ok"
    send("er", { l = l, seq = JJ.seq, all = true }, from)
  elseif op == "side" then
    local S = sideLoad()
    ok, msg = true, "ok"
    send("sd", { l = S.l, ep = S.ep, md = S.md, tg = S.tg, total = S.total }, from)
  elseif op == "tres" then
    ok, msg = true, "ok"
    if type(cfg.lastTest) == "table" then send("tst", cfg.lastTest, from) end
  elseif op == "upb" or op == "upf" or op == "upc" or op == "upr" then
    if cfg.pc ~= from then ok, msg = false, "Обновления принимаются только от своего ПК (на роботе: farm newpc — сменить ПК)."
    elseif not UPD then ok, msg = false, "нет farm_update.lua — переустановите робота"
    else ok, msg = updCmd(op, b) end
  elseif op == "rename" then
    local name = trim(N.str(b.name, 40) or "")
    if name == "" then ok, msg = false, "пустое имя"
    else
      cfg.name = N.cutU(name, 24); saveCfg(); redraw = true
      ok, msg = true, "Имя: " .. cfg.name
    end
  elseif op == "field" then
    ok, msg = true, "ok"
    send("fld", fieldBody(), from)
  elseif op == "info" then
    ok, msg = true, "ok"
    send("info", infoBody(), from)
  elseif op == "status" then
    ok, msg = true, "ok"
  elseif op == "plan" then
    local st = progState() or {}
    if kind ~= "auto" then ok, msg = false, "план есть только в режимах «вывод семян»"
    else
      local pl = type(st.plan) == "table" and st.plan or {}
      if not pl.ok and targetOf(st) then
        -- план ещё не выбран программой (только что запущен / пересчёт) — посчитать тут же
        local L = progLib()
        if not L then loadIdle(true); L = idle.L end
        if L and L.PL and L.PL.plan and getD() then
          local okP, p2 = pcall(L.PL.plan, getD(), targetOf(st), type(st.stock) == "table" and st.stock or {}, { fieldN = P.size })
          if okP and type(p2) == "table" then pl = p2 end
        end
      end
      local steps = {}
      for i, x in ipairs(type(pl.steps) == "table" and pl.steps or {}) do
        if i > 20 then break end
        if type(x) == "table" then
          steps[#steps + 1] = { id = N.str(x.id, 40), from = N.str(x.from, 40), chance = tonumber(x.chance), hours = tonumber(x.hours), crosses = tonumber(x.crosses) }
        end
      end
      local stk = {}
      for id, v in pairs(type(st.stock) == "table" and st.stock or {}) do if type(id) == "string" and tonumber(v) then stk[id] = tonumber(v) end end
      ok, msg = true, "ok"
      send("pln", { ok = pl.ok and true or false, target = targetOf(st), source = N.str(pl.source, 40), sourceHave = tonumber(pl.sourceHave),
        hours = tonumber(pl.hours), direct = pl.direct and true or false, startNeed = tonumber(pl.startNeed), startMin = tonumber(pl.startMin),
        ores = type(pl.ores) == "table" and pl.ores or nil, steps = steps, step = st.job and tonumber(st.job.step) or 1,
        phase = phaseOf(st), say = N.str(st.planSay, 300), err = N.str(st.planErr, 200), stk = stk,
        prepDone = type(st.prep) == "table" and st.prep.done and true or false }, from)
    end
  elseif op == "mut" then
    local L = progLib()
    if not L then loadIdle(true); L = idle.L end
    if kind ~= "auto" or not L or not L.loadMut then ok, msg = false, "у этого робота нет списка «Намутилось»"
    else
      local okM, m = pcall(L.loadMut)
      local list = {}
      if okM and type(m) == "table" and type(m.l) == "table" then
        for i = #m.l, math.max(1, #m.l - 59), -1 do
          local e = m.l[i]
          if type(e) == "table" then
            list[#list + 1] = { id = N.str(e.id, 40), ru = N.str(e.ru, 40), gr = tonumber(e.gr), ga = tonumber(e.ga), re = tonumber(e.re),
              t = tonumber(e.t), last = tonumber(e.last), n = tonumber(e.n), c = tonumber(e.c), tg = N.str(e.tg, 40) }
          end
        end
      end
      ok, msg = true, "ok"
      send("mut", { l = list, total = okM and type(m) == "table" and tonumber(m.total) or 0 }, from)
    end
  end
  local res = { id = id, ok = ok, msg = msg }
  remember(id, res)
  send("res", res, from)
  stDirty = true
  sendStatus(from)
end

local function onModem(...)
  if not net then return end
  local ok, err = pcall(function(...)
    local from, typ, body = net:accept(table.pack(...))
    if not from then return end
    if typ == "hi" then
      local fresh = (pc.addr ~= from) or not pcOnline()
      pc.addr, pc.seen = from, now()
      if fresh then inflight = nil; redraw = true; send("info", infoBody(), from) end
      sendStatus(from)
      flushLog()
    elseif typ == "ack" then
      if from ~= pc.addr then return end
      pc.seen = now()
      local s = tonumber(body.s)
      local hd = OB.head()
      if s and hd and body.ep == hd.ep then
        OB.ackTo(body.ep, s)
        if inflight and inflight.ep == body.ep then inflight = nil end
        flushLog()
      end
    elseif typ == "pong" then
      ctl.pong = tonumber(body.i)
    elseif typ == "cmd" then
      if pc.addr ~= from or not pcOnline() then redraw = true end
      pc.addr, pc.seen = from, now()
      doCmd(from, body)
    end
  end, ...)
  if not ok then pcall(function() local f = io.open(CRASH_PATH, "a"); if f then f:write("net: " .. tostring(err) .. "\n"); f:close() end end) end
end

local function onTimer()
  pump()
end

-- «й»/«Й» (русская раскладка) работает как Q: стоп после обхода
local function onKey(_, _, ch)
  if cur.L and cfg.job.running and (ch == 1081 or ch == 1049) and not cur.L.stopRequested then
    cur.L.stopRequested = true
    realPrint("Й: остановлюсь после текущего обхода.")
  end
end

---------------------------------------------------------------- запуск программы робота с перехватами
-- Пока программа робота долго ездит без пауз (сверка поля и т.п.), сигналы копятся в очереди
-- и сообщения ПК не обрабатываются. Раз в секунду забираем очередь: modem_message обрабатывают
-- наши слушатели (OpenOS вызывает их внутри computer.pullSignal), остальные сигналы
-- (клавиши и т.д.) кладём обратно в очередь в том же порядке — программа робота их получит.
local lastDrain = -1e9
local draining = false
local function drainNet()
  if not net or draining or now() - lastDrain < 1 then return end
  lastDrain = now()
  draining = true
  local keep = {}
  local ok, err = pcall(function()
    for _ = 1, 16 do
      local sig = table.pack(computer.pullSignal(0))
      if sig.n == 0 or sig[1] == nil then break end
      if sig[1] ~= "modem_message" then keep[#keep + 1] = sig end
    end
  end)
  for _, sig in ipairs(keep) do pcall(computer.pushSignal, table.unpack(sig, 1, sig.n)) end
  draining = false
  if not ok then error(err, 0) end   -- Ctrl+Alt+C («interrupted») — как обычно
end

local function safePull(t)
  local ok, e = pcall(event.pull, t)
  if not ok then
    if tostring(e):find("interrupted") then return "interrupted" end
    error(e, 0)
  end
  return e
end

local HARD = "interrupted (ЖЁСТКАЯ ОСТАНОВКА с ПК)"
local function hardCheck()
  if ctl.hard and not (ctl.parking and now() < ctl.parkUntil) then error(HARD, 0) end
end
-- ожидание с работой сети (команды ПК доходят) и проверкой ЖЁСТКОЙ ОСТАНОВКИ
local function waitNet(sec)
  local dl = now() + (tonumber(sec) or 0)
  repeat
    if safePull(math.max(0.05, math.min(0.5, dl - now()))) == "interrupted" then error("interrupted", 0) end
    hardCheck()
    ctl.lastAct = now()
    pump()
  until now() >= dl
end

local pausePoint, runTestNow        -- ниже
local inPause = false
local function checkStop()
  drainNet()
  hardCheck()
  local L = cur.L
  if L and ctl.soft and not L.stopRequested then L.stopRequested = true end
  if ctl.now then
    ctl.now = false
    ctl.nowFired = true
    if L then L.stopRequested = true end
    error("interrupted (стоп с ПК)", 0)
  end
  if (ctl.pause or ctl.testReq) and not inPause and not ctl.parking then pausePoint() end
  pump()
end

-- ПАУЗА с ПК (после текущего шага) и ТЕСТ ОШИБОК во время работы
pausePoint = function()
  inPause = true
  local ok, err = pcall(function()
    if ctl.testReq then runTestNow() end
    if ctl.pause then
      logLine("ПАУЗА: робот ждёт «ПРОДОЛЖИТЬ» на ПК.")
      ctl.state = "pause"; stDirty = true; pump()
      while ctl.pause and not ctl.hard and not ctl.now and not ctl.soft do
        ctl.lastAct = now()
        if safePull(0.5) == "interrupted" then error("interrupted", 0) end
        if ctl.testReq then runTestNow() end
        pump()
      end
      ctl.state = "run"; stDirty = true
      if not ctl.hard then logLine("Пауза снята — продолжаю.") end
    end
  end)
  inPause = false
  if not ok then error(err, 0) end
  hardCheck()
end

---------------------------------------------------------------- ПОВТОР ВМЕСТО ПЕРЕЗАПУСКА
-- Каждый вызов детали робота (геоанализатор, контроллер инвентаря, движение) из программы робота идёт через
-- «охрану»: перед вызовом — проверка ЖЁСТКОЙ ОСТАНОВКИ и сети (раз в секунду); если деталь выдала ошибку
-- (лаг сервера, перезагрузка чанка: «index out of bounds» и т.п.) или геоанализатор ответил пусто —
-- ждём 2, 4, 8 с и повторяем. Получилось — запись «сервер/лаг» в журнал ошибок и работа дальше.
-- Не получилось за 4 попытки — ошибка уходит выше (перезапуск программы через 15 с, как раньше).
local NILBAD = { analyze = true, scan = true }
local function tbHere()
  local ok, t = pcall(debug.traceback, "", 3)
  return ok and t or nil
end
local function guarded(name, short, f)
  return function(...)
    hardCheck()
    if now() - lastDrain >= 1 then drainNet(); hardCheck() end
    ctl.lastAct = now()
    local r = table.pack(pcall(f, ...))
    local nilBad = NILBAD[short] and r[1] and r[2] == nil
    if r[1] and not nilBad then return table.unpack(r, 2, r.n) end
    local err = r[1] and "нет ответа (пусто)" or r[2]
    if tostring(err):find("interrupted") then error(err, 0) end
    local first = tostring(err)
    for try = 1, 3 do
      waitNet(2 ^ try)
      r = table.pack(pcall(f, ...))
      nilBad = NILBAD[short] and r[1] and r[2] == nil
      if r[1] and not nilBad then
        jAdd({ m = name .. ": " .. first .. " — ответило с " .. (try + 1) .. "-й попытки", recovered = true, tb = tbHere(), w = "деталь не ответила" })
        return table.unpack(r, 2, r.n)
      end
      if not r[1] then
        err = r[2]
        if tostring(err):find("interrupted") then error(err, 0) end
      end
    end
    if nilBad then
      jAdd({ m = name .. ": нет ответа 4 раза подряд", v = "lag", tb = tbHere(),
        fix = "Сервер тормозит или чанк не загружен. Робот продолжает работу." })
      return table.unpack(r, 2, r.n)
    end
    error(err, 0)
  end
end
local function wrapProxy(prefix, src)
  local cache = {}
  return setmetatable({}, { __index = function(_, k)
    local v = src[k]
    if cache[k] then return cache[k] end
    local tv = type(v)
    if tv == "function" or (tv == "table" and k ~= "fields") then
      local g = guarded(prefix .. k, k, v)
      cache[k] = g
      return g
    end
    return v
  end })
end
local GUARD = { c = {}, robot = nil }
local GC = setmetatable({}, { __index = function(_, k)
  if k == "geolyzer" or k == "inventory_controller" or k == "robot" then
    local p = component[k]                           -- нет детали — та же ошибка, что и без охраны
    local w = GUARD.c[k]
    if not w or w.src ~= p then w = { src = p, px = wrapProxy(k .. ".", p) }; GUARD.c[k] = w end
    return w.px
  end
  return component[k]
end })
local function guardedRobot()
  if not GUARD.robot then GUARD.robot = wrapProxy("robot.", require("robot")) end
  return GUARD.robot
end

local scr, inDraw = nil, false
local function hookedPrint(...)
  realPrint(...)
  if inLog or suppress then return end
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  local line = table.concat(parts, "  ")
  if kind == "max" then
    -- экран MAX (draw) — в журнал не пишем, а разбираем предупреждения
    if line:find("^MAX 3x3 v") then scr = { line }; inDraw = true; return end
    if inDraw then
      scr[#scr + 1] = line
      if line:find("^Q — стоп") or #scr > 25 then
        inDraw = false
        local w = {}
        for _, l in ipairs(scr) do
          local m = l:match("^!! (.+)$")
          if m then w[#w + 1] = m end
        end
        cur.warns = w
        cur.screen = scr
        stDirty = true
      end
      return
    end
  end
  logLine(line)
end

local function hookLib(L)
  cur.L = L
  L.stopRequested = ctl.soft or ctl.hard or false
  local oLog = L.log
  if type(oLog) == "function" then
    L.log = function(msg)
      inLog = true
      local ok, r = pcall(oLog, msg)
      inLog = false
      logLine(msg)
      if not ok then error(r, 0) end
      return r
    end
  end
  local oSave = L.saveState
  if type(oSave) == "function" then
    L.saveState = function(st, ...)
      if type(st) == "table" then cur.st = st; stDirty = true end
      return oSave(st, ...)
    end
  end
  local oLoad = L.loadState
  if type(oLoad) == "function" then
    L.loadState = function(...)
      local st = oLoad(...)
      if type(st) == "table" then cur.st = st end
      return st
    end
  end
  local oSleep = L.sleep
  if type(oSleep) == "function" then
    L.sleep = function(sec)
      checkStop()
      local deadline = computer.uptime() + (tonumber(sec) or 0)
      repeat
        oSleep(math.min(math.max(deadline - computer.uptime(), 0), 1))
        ctl.lastAct = now()
        checkStop()
      until computer.uptime() >= deadline
    end
  end
  local oGo = L.go
  if type(oGo) == "function" then
    L.go = function(...) checkStop(); return oGo(...) end
  end
  local oCount = L.count
  if type(oCount) == "function" then
    L.count = function(k, ...)
      local n = oCount(k, ...)
      if type(k) == "string" and type(n) == "number" then cur.cnt[k] = n end
      return n
    end
  end
  local oAlert = L.alert
  if type(oAlert) == "function" then
    L.alert = function(key, msg, every)
      if key ~= nil then cur.alerts[tostring(key)] = { m = tostring(msg), t = computer.uptime() }; stDirty = true end
      return oAlert(key, msg, every)
    end
  end
  local oShow = L.show
  if type(oShow) == "function" then
    L.show = function(...)
      suppress = true
      local ok, r = pcall(oShow, ...)
      suppress = false
      if not ok then error(r, 0) end
      return r
    end
  end
  local oBig = L.bigText
  if type(oBig) == "function" then
    L.bigText = function(words, ...)
      suppress = true
      local ok, r = pcall(oBig, words, ...)
      suppress = false
      if type(words) == "table" then logLine("=== " .. table.concat(words, " ") .. " ===") end
      if not ok then error(r, 0) end
      return r
    end
  end
end

local function makeEnv()
  local env = setmetatable({}, { __index = G })
  env.FARM_HOME, env.FARM_DIR, env.FARM_POS, env.FARM_CFG = DIR, DIR .. "/data/" .. mode, DIR .. "/pos.dat", progCfg()
  pcall(function() if not fs.exists(env.FARM_DIR) then fs.makeDirectory(env.FARM_DIR) end end)
  env.print = hookedPrint
  env.require = function(name)
    if name == "component" then return GC end
    if name == "robot" then return guardedRobot() end
    return require(name)
  end
  env.FARM_ONERR = function(e)
    if type(e) == "string" and not e:find("interrupted") then
      local ok, t = pcall(debug.traceback, e, 2)
      ctl.tb = ok and t or nil
    end
    return e
  end
  env.FARM_DISKFULL = diskFull
  env.FARM_SIDE = sideAdd
  -- 1.2.0: проблема поля от программы (нет мотыги, клетка не вспахивается) -> ЖУРНАЛ ОШИБОК, вердикт ПОЛЕ
  env.FARM_PROBLEM = function(m, fix) return jAdd({ m = tostring(m), v = "field", fix = fix and tostring(fix) or nil, w = "работа на поле" }) end
  env.loadfile = function(path, mode, e)
    if type(path) ~= "string" then return nil, "плохой путь" end
    local f, why = io.open(path, "r")
    if not f then return nil, tostring(why or ("нет файла " .. path)) end
    local src = f:read("*a"); f:close()
    if src:sub(1, 1) == "#" then src = "--" .. src end
    local fn, err = load(src, "=" .. path, "t", e or env)
    if not fn then return nil, err end
    if path:sub(-#P.lib) == P.lib then
      return function(...)
        local L = fn(...)
        if type(L) == "table" then hookLib(L) end
        return L
      end
    end
    return fn
  end
  return env
end

local function runProgramOnce()
  cur.L, cur.pcfg, cur.warns, cur.screen = nil, nil, {}, nil
  scr, inDraw, inLog, suppress = nil, false, false, false
  local env = makeEnv()
  local fn, err = env.loadfile(P.main)
  if not fn then return false, "не загрузилась " .. P.main .. ": " .. tostring(err) end
  ctl.tb = nil
  return xpcall(fn, function(e)
    if type(e) == "string" and not ctl.tb and not e:find("interrupted") then
      local ok, t = pcall(debug.traceback, e, 2)
      ctl.tb = ok and t or nil
    end
    return e
  end, "run", "auto")
end


local function rawComp(n)
  if component.isAvailable(n) then local ok, p = pcall(function() return component[n] end); if ok then return p end end
  return nil
end
local function readPos()
  local f = io.open(DIR .. "/pos.dat", "r")
  if not f then return nil end
  local s = f:read("*a") or ""; f:close()
  local x, z, fc = s:match("(%-?%d+)%s+(%-?%d+)%s+(%d+)")
  return tonumber(x), tonumber(z), tonumber(fc)
end
local function writePos(x, z, f)
  local h = io.open(DIR .. "/pos.dat", "w")
  if not h then diskFull(DIR .. "/pos.dat"); return end
  local ok = h:write(string.format("%d %d %d 2", x, z, f)); h:close()
  if not ok then diskFull(DIR .. "/pos.dat") end
end
local function loadTestLib()
  local fn = loadfile(DIR .. "/farm_test.lua")
  if not fn then return nil end
  local ok, m = pcall(fn)
  return ok and m or nil
end
-- ПОЗИЦИЯ ПОСЛЕ СБОЯ: если по файлу робот дома — проверить, что под ним зарядка и он смотрит к полю;
-- если он над сундуком — найти зарядку вдоль ряда сундуков. Не нашёл — стоп и проблема на ПК.
local function recoverHome()
  local x, z, f = readPos()
  if x and (x ~= 0 or z ~= 0) then return true end          -- в поле: программа робота сама вернётся домой
  local TM = loadTestLib()
  if not TM then return true end
  local ok, res, why, nf = pcall(TM.homeCheck, { R = require("robot"), GEO = rawComp("geolyzer"), IC = rawComp("inventory_controller"), f = f or 0 })
  if not ok then
    if tostring(res):find("interrupted") then error(res, 0) end
    jAdd({ m = "проверка дома: " .. tostring(res), v = "lag" })
    return true
  end
  if res then
    if nf then writePos(0, 0, nf) end
    ctl.home = nil
    if why ~= "дом и направление верны" then
      logLine("Позиция после сбоя: " .. tostring(why) .. ".")
      jAdd({ m = "позиция после сбоя: " .. tostring(why), v = "lag", fix = "Ничего: робот сам нашёл дом." })
    end
    return true
  end
  ctl.home = why
  jAdd({ m = tostring(why), v = "field", fix = "Поставьте робота над зарядкой лицом к полю и запустите снова (РЕЖИМ И ЗАПУСК → ПРОДОЛЖИТЬ)." })
  logLine("!! Робот потерял дом: " .. tostring(why) .. ". Поставьте его над зарядкой лицом к полю.")
  return false
end

local function pingPc()
  if not net or not pc.addr then return false end
  ctl.pongN = (ctl.pongN or 0) + 1
  local k, t0 = ctl.pongN, now()
  send("png", { i = k })
  while now() - t0 < 5 do
    if ctl.pong == k then return true, math.floor((now() - t0) * 1000) end
    if safePull(0.1) == "interrupted" then error("interrupted", 0) end
  end
  return false
end
runTestNow = function()
  ctl.testReq = false
  local TM = loadTestLib()
  if not TM or not E then return end
  ctl.testing, ctl.testPct, ctl.testTxt = true, 0, "начало"
  stDirty = true; pump()
  local L = cur.L
  local c = { R = require("robot"), GEO = rawComp("geolyzer"), IC = rawComp("inventory_controller"),
    L = (L and L.goP and L.pos) and L or nil, home = POS.home,
    sleep = waitNet,
    progress = function(p, t) ctl.testPct, ctl.testTxt = p, t; stDirty = true; pump() end,
    ping = pingPc, E = E, J = jLoad(),
    disk = function() local f = UPD and UPD.freeSpace(DIR); return f and math.floor(f / 1024) or nil end,
    mem = function() return math.floor(computer.freeMemory() / 1024) end,
    energy = function() return math.floor(computer.energy() / math.max(1, computer.maxEnergy()) * 100 + 0.5) end,
    chestsNeed = (kind == "max") and 3 or 4, side = (kind ~= "max"), nowReal = N.realNow(DIR) or 0 }
  if not c.L then local x, z = readPos(); c.atHome = (x == nil) or (x == 0 and z == 0) end
  local ok, r = pcall(TM.run, c)
  ctl.testing = false
  if not ok then
    if tostring(r):find("interrupted") then error(r, 0) end
    r = { v = "prog", verdict = "Тест не закончился: " .. tostring(r), lines = {} }
  end
  cfg.lastTest = { t = N.realNow(DIR), v = r.v, verdict = r.verdict, lines = r.lines }
  saveCfg()
  logLine("ТЕСТ ОШИБОК: " .. tostring(r.verdict))
  if pcOnline() then pcall(send, "tst", cfg.lastTest) end
  stDirty = true; pump()
end

-- СБРОС ДО ЗАВОДСКИХ: удалить ВСЁ в /home (ic2farm, старые программы, журналы, .shrc), выключить «будильник»,
-- перезагрузиться. OpenOS (/bin, /lib, /boot ...) не трогается — робот загрузится как новый, установщик работает.
local function rmAll(p)
  if fs.isDirectory(p) then
    local names = {}
    for n in fs.list(p) do names[#names + 1] = (n:gsub("/$", "")) end
    for _, n in ipairs(names) do rmAll(p .. "/" .. n) end
  end
  pcall(fs.remove, p)
end
local function factoryReset()
  pcall(function() component.modem.setWakeMessage("") end)
  pcall(function() if net then net:close() end end)
  local names = {}
  for n in fs.list("/home") do names[#names + 1] = (n:gsub("/$", "")) end
  for _, n in ipairs(names) do rmAll("/home/" .. n) end
  for _, p in ipairs({ "/home/.shrc", "/home/farm", "/home/max", "/home/crops", "/home/auto", "/home/cnet", "/home/duo" }) do
    if fs.exists(p) then rmAll(p) end
  end
  realPrint("Робот очищен (всё в /home удалено). Перезагрузка...")
  computer.shutdown(true)
end
local function shellInfo(note)
  local man = UPD and UPD.readManifest(DIR)
  return { shell = { dir = DIR, name = cfg.name, kind = kind, mode = cfg.mode, mv = man and man.v or VERSION, note = note, range = cfg.range, pc = cfg.pc } }
end

local function goHome()
  local L = cur.L
  if not (L and L.R and L.go) then return end
  local h = progCfg().pos.home or P.pos.home
  pcall(function()
    if L.goP then L.goP(h) else L.go(h[1], h[2]) end
    if L.faceHome then L.faceHome() end
    if L.savePos then L.savePos() end
  end)
end

local function crashNote(e)
  pcall(function()
    local f = io.open(CRASH_PATH, "a")
    if f then f:write(string.format("[%8.0f] %s\n", computer.uptime(), e)); f:close() end
  end)
end

local function runJob()
  local fails, lastFail = 0, -1e9
  -- на время работы своя копия библиотеки не нужна (память робота): программа загрузит свою
  idle.L = nil
  cur.pcfg = nil
  pcall(collectgarbage)
  while cfg.job.running do
    ctl.state = "run"; ctl.lastErr = nil; ctl.note = nil
    stDirty = true; pump()
    ctl.pause = cfg.paused and true or false
    if ctl.uncertain then
      ctl.uncertain = false
      if not recoverHome() then cfg.job.running = false; ctl.note = "Робот потерял дом"; saveCfg(); break end
    end
    local ok, err = runProgramOnce()
    if ctl.hard then
      -- ЖЁСТКАЯ ОСТАНОВКА: долететь домой, если это быстро и безопасно (не дольше 40 с), и выйти
      cfg.job.running = false
      if not ctl.reset then
        ctl.parking, ctl.parkUntil = true, now() + 40
        goHome()
        ctl.parking = false
      end
      ctl.note = "ОСТАНОВЛЕН ВРУЧНУЮ"
      logLine("Программа робота прервана (ЖЁСТКАЯ ОСТАНОВКА).")
      break
    end
    if ctl.nowFired then goHome() end
    local st = cur.st
    if st then idle.st = st end
    if ok and ctl.updAfter then
      ctl.updAfter = false
      cfg.job.running = not isDone(st)       -- после перезагрузки продолжить ту же работу
      ctl.soft = false
      saveCfg()
      applyUpdate()
    end
    if ok then
      cfg.job.running = false
      if isDone(st) then
        ctl.note = "СЕМЕЧКО ГОТОВО"
        logLine("Готово: семечко выведено (" .. speciesName(targetOf(st)) .. ").")
      elseif ctl.soft or ctl.nowFired then
        ctl.note = "Остановлен с ПК"
        logLine("Робот остановлен по команде с ПК.")
      elseif cur.L and cur.L.stopRequested then
        ctl.note = "Остановлен на роботе (Q)"
        logLine("Робот остановлен на самом роботе (клавиша Q/Й).")
      else
        ctl.note = "Программа остановилась"
        logLine("Программа робота остановилась (подробности выше в журнале).")
      end
    else
      err = tostring(err)
      if err:find("interrupted") then
        cfg.job.running = false
        if ctl.nowFired or ctl.soft then
          ctl.note = "Остановлен с ПК"
          logLine("Робот остановлен по команде с ПК (сразу).")
        else
          ctl.note = "Остановлен на роботе (Ctrl+Alt+C)"
          logLine("Робот остановлен на самом роботе (Ctrl+Alt+C).")
        end
      else
        -- сбой: как run.lua — записать и перезапустить
        if computer.uptime() - lastFail > 3600 then fails = 0 end
        fails = fails + 1
        lastFail = computer.uptime()
        crashNote(err)
        local je = jAdd({ m = err, tb = ctl.tb, w = "программа робота упала" })
        ctl.lastErr = N.cutU(err .. ((je and je.at) and (" [" .. je.at .. "]") or ""), 200)
        ctl.uncertain = true
        local wait = (fails > 10) and 120 or 15
        logLine("Сбой программы: " .. err)
        logLine("Перезапуск через " .. wait .. " с.")
        realPrint("Сбой: " .. err)
        realPrint("Перезапуск через " .. wait .. " с (Ctrl+Alt+C — отмена).")
        ctl.state = "restart"
        ctl.restartAt = computer.uptime() + wait
        stDirty = true; pump()
        while cfg.job.running and not ctl.hard and computer.uptime() < ctl.restartAt do
          if safePull(0.5) == "interrupted" then
            cfg.job.running = false
            ctl.note = "Остановлен на роботе (Ctrl+Alt+C)"
            logLine("Перезапуск отменён на роботе (Ctrl+Alt+C).")
          end
        end
        ctl.restartAt = nil
      end
    end
    saveCfg()
  end
  ctl.state = (ctl.note == "СЕМЕЧКО ГОТОВО") and "done" or "idle"
  ctl.soft, ctl.now, ctl.nowFired = false, false, false
  cur.L = nil
  cur.alerts, cur.warns = {}, {}
  idle.at = -1e9
  pcall(collectgarbage)
  pcall(loadIdle, true)
  pcall(OB.save)
  stDirty = true; pump()
  redraw = true
end

---------------------------------------------------------------- экран робота
local lastLink
local function drawIdle()
  redraw = false
  lastLink = pcOnline()
  pcall(function() require("term").clear() end)
  realPrint("=== ic2farm v" .. VERSION .. " — робот ===")
  realPrint("Робот: " .. tostring(cfg.name) .. "   (" .. (cfg.mode and P.title or "режим не выбран") .. ")")
  realPrint("")
  if net then
    realPrint(cfg.mode and "Подойдите к ПК для управления." or "Выберите режим и культуру на ПК.")
    realPrint("")
    realPrint(lastLink and "Связь с ПК: ЕСТЬ" or "Связь с ПК: нет (жду ПК...)")
  else
    realPrint("НЕТ БЕСПРОВОДНОЙ СЕТЕВОЙ КАРТЫ — с ПК управлять нельзя.")
  end
  if ctl.note then realPrint(""); realPrint("Последнее: " .. ctl.note) end
  if ctl.note == "СЕМЕЧКО ГОТОВО" then realPrint("Готовые мешки — в сундуке 2 «Готовые семена».") end
  realPrint("")
  realPrint("Ctrl+Alt+C — выход в консоль.")
end

---------------------------------------------------------------- старт
local function askName()
  while true do
    io.write("Задайте имя робота (например: Хмель 3x3): ")
    local ok, s = pcall(io.read)
    if not ok or s == nil then return nil end
    s = trim(s)
    if s ~= "" then return N.cutU(s, 24) end
    print("Имя не может быть пустым.")
  end
end

local function help()
  print("farm                  — пульт робота (имя, связь с ПК, ждёт команды)")
  print("farm rename           — сменить имя робота")
  print("farm newpc            — забыть свой ПК (для обновлений)")
  print("farm autostart on|off — пульт сам при включении робота")
  print("farm reset            — СБРОС ДО ЗАВОДСКИХ (удалить всё в /home)")
end

local function main()
  if not fs.exists(DIR) then fs.makeDirectory(DIR) end
  cfg = loadCfg()
  local cmd = args[1]
  if cmd == "run" then cmd = nil end
  local AUTO = (cmd == "auto")
  if cmd == "help" or cmd == "-h" then help(); return end
  if cmd == "autostart" then
    local on = (args[2] ~= "off")
    setAutostart(on)
    print(on and "Автозапуск ic2farm включён (строка в /home/.shrc)." or "Автозапуск ic2farm выключен.")
    return
  end
  if cmd == "newpc" then
    cfg.pc = nil; saveCfg()
    print("ПК забыт. Обновления примет ПК, который первым пошлёт команду.")
    return
  end
  if cmd == "rename" then
    local n = askName()
    if n then cfg.name = n; saveCfg(); print("Имя: " .. n) end
    return
  end
  if cmd == "reset" then
    print("СБРОС ДО ЗАВОДСКИХ: будет удалено ВСЁ в /home (ic2farm, старые программы, журналы, автозапуск).")
    print("OpenOS остаётся — потом робот как новый, ic2farm можно поставить заново.")
    io.write("Для подтверждения введите слово СБРОС (или RESET): ")
    local ok, s = pcall(io.read)
    s = ok and trim(s) or ""
    if s == "СБРОС" or s == "сброс" or s:upper() == "RESET" then setMode(cfg.mode or "disc9"); factoryReset() end
    print("Отменено.")
    return
  end
  if not AUTO then cfg.manual = nil; saveCfg() end         -- farm на роботе — снова под управлением ПК
  if cmd ~= nil and not AUTO then help(); return end

  setMode(cfg.mode or "disc9")
  -- старый автозапуск (MAX run.lua и т.п.) мешает: отключить строку в /home/.shrc (файлы программ не трогаем)
  local oldLines = {}
  pcall(function()
    local h = io.open("/home/.shrc", "r")
    if h then for l in h:lines() do if isOldAuto(l) then oldLines[#oldLines + 1] = trim(l) end end; h:close() end
  end)
  if #oldLines > 0 then pcall(setAutostart, true) end
  if AUTO and cfg.manual then
    print("ic2farm: робот остановлен вручную (ЖЁСТКАЯ ОСТАНОВКА). Запуск: farm")
    return shellInfo("ОСТАНОВЛЕН ВРУЧНУЮ")
  end
  if not fs.exists(P.main) then
    print("Нет файлов ic2farm (" .. P.main .. "). Переустановите: install_ic2farm.lua")
    return
  end
  if not cfg.name then
    if AUTO then cfg.name = "Робот " .. tostring(computer.address and computer.address() or "????"):sub(1, 4)
    else
      local n = askName()
      if not n then print("Выход."); return end
      cfg.name = n
    end
    saveCfg()
  end
  if component.isAvailable("modem") then
    net = N.new(component.modem, cfg.range)
    -- «будильник»: если робот выключится (сбой/разряд), ПК разбудит его по сети
    pcall(component.modem.setWakeMessage, N.WAKE, true)
  end
  if not net and not cfg.job.running and not AUTO then
    print("Нет сетевой карты. Вставь в робота беспроводную сетевую карту (Wireless Network Card).")
    return
  end
  OB.load()
  -- только для симулятора (тесты журнала): в игре FARM_TESTHOOK не задан
  if type(G.FARM_TESTHOOK) == "function" then pcall(G.FARM_TESTHOOK, { log = logLine, ob = OB }) end
  if UPD then
    local r = UPD.takeResult(DIR)
    if r and r:find("^rollback") then
      ctl.updRes = "ОТКАТ: " .. r:gsub("^rollback%s*", "")
      logLine("!! Обновление не заработало — робот вернул прежнюю версию (" .. r:gsub("^rollback%s*", "") .. ").")
    end
  end
  local bootAt, goodDone = now(), false
  markGoodLater = function(t)
    if goodDone or not UPD or t - bootAt < 20 then return end
    goodDone = true
    local fl = UPD.markGood(DIR)
    if fl then ctl.updRes = "обновлён до " .. tostring(fl.v); logLine("Обновление до " .. tostring(fl.v) .. " работает.") end
  end
  loadIdle(true)
  if #oldLines > 0 then
    logLine("!! Отключил автозапуск старой программы: " .. table.concat(oldLines, ", ") .. " (файлы остались).")
    realPrint("Отключён старый автозапуск: " .. table.concat(oldLines, ", "))
  end
  ctl.lastAct = now()
  if cfg.job.running then
    logLine("Робот включился — продолжаю работу.")
    ctl.uncertain = true                 -- проверить дом (робот мог выключиться в пути)
  end

  local timer = event.timer(1, onTimer, math.huge)
  event.listen("modem_message", onModem)
  event.listen("key_down", onKey)
  local function cleanup()
    pcall(event.ignore, "modem_message", onModem)
    pcall(event.ignore, "key_down", onKey)
    pcall(event.cancel, timer)
    pcall(OB.save)
    pcall(saveCfg)
  end
  local tb
  local ok, err = xpcall(function()
    if net then pcall(send, "st", statusBody(), nil) end   -- объявиться всем ПК
    while true do
      markGoodLater(now())
      if ctl.updNow then ctl.updNow = false; applyUpdate() end
      if ctl.reboot then pcall(OB.save); saveCfg(); computer.shutdown(true) end
      if ctl.exit then return end
      if cfg.job.running then runJob() end
      if ctl.exit then return end
      if ctl.testReq and not cfg.job.running then
        local okT, e = pcall(runTestNow)
        if not okT and not tostring(e):find("interrupted") then error(e, 0) end
      end
      if redraw or lastLink ~= pcOnline() then drawIdle() end
      if safePull(0.5) == "interrupted" then ctl.exit = "ctrlc"; return end
      ctl.lastAct = now()
      pump()
    end
  end, function(e)
    if type(e) == "string" then local okT, t = pcall(debug.traceback, e, 2); tb = okT and t or nil end
    return e
  end)
  if ctl.exit == "hard" or ctl.exit == "ctrlc" then
    cfg.manual = true
    stDirty = true
    pcall(sendStatus)
  end
  cleanup()
  pcall(function() require("term").clear() end)
  if ctl.exit == "reset" then factoryReset(); return end
  if not ok then
    print("Ошибка пульта: " .. tostring(err))
    crashNote("пульт: " .. tostring(err))
    jAdd({ m = err, tb = tb, w = "пульт робота упал" })
    if AUTO then error({ farm = true, m = tostring(err) }, 0) end
  elseif ctl.exit == "hard" then
    print("ЖЁСТКАЯ ОСТАНОВКА с ПК. Программа робота выключена.")
    print("Запустить снова: farm  (или кнопка «ВКЛЮЧИТЬ ПРОГРАММУ» на ПК)")
    return shellInfo("ОСТАНОВЛЕН ВРУЧНУЮ")
  else
    print("Пульт выключен. Снова: farm")
    return shellInfo("остановлен на роботе (Ctrl+Alt+C)")
  end
end

return main()
