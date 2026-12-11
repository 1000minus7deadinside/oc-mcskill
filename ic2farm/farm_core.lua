-- farm_core.lua : ic2farm — ядро ПК без экрана: список роботов, приём журналов, команды, рассылка обновлений,
-- сторож (будит молчащих роботов по сети), тревога (робот стоит больше 5 минут), журнал ошибок, побочные семена, прогноз.
-- (основа — cn_core из crops_net 1.1.0)
-- OpenComputers 1.7.10, Lua 5.2.
local computer = require("computer")
local fs = require("filesystem")
local serialization = require("serialization")

return function(N, E)
local C = {}
C.__index = C
C.LOGKEEP = 200          -- обычный журнал робота на ПК: последние 200 строк
C.LOGKEEP_LOW = 80       -- диск ПК почти полон: меньше
C.ERRKEEP = 100
C.ERRKEEP_LOW = 30
C.LOWKB = 96             -- «диск ПК почти полон», если свободно меньше
C.ALARM = 300            -- тревога: 5 минут
C.LOSTNOTE = 60          -- 1.3.0: «нет связи» в журнал — только после минуты тишины (микролаги не в счёт)
C.TOTALKB = 640          -- общий потолок: журналы + журналы ошибок + побочные семена всех роботов на диске ПК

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
local function writeTable(p, t)
  local s = N.ser(t)
  if not s then return false end
  local tmp = p .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  local ok = f:write(s); f:close()
  if not ok then pcall(fs.remove, tmp); return false end
  if fs.exists(p) then fs.remove(p) end
  return fs.rename(tmp, p)
end
C.readTable, C.writeTable = readTable, writeTable

local KINDS = { max = true, auto = true }
local MODES = { disc3 = true, max3 = true, disc9 = true }

-- o = { dir = "/home/farm", net = объект N.new (или nil) }
function C.new(o)
  local self = setmetatable({ dir = o.dir, net = o.net, rt = {}, cmds = {}, dirty = false, savedAt = 0, hiAt = -1e9,
    changed = true, logGen = {}, seq = 0, upd = {}, logN = {}, beepN = 0, diskErr = nil, diskLow = false, diskAt = -1e9,
    fcAt = -1e9, wokeAll = false }, C)
  local cfg = readTable(self.dir .. "/pc.cfg") or {}
  if type(cfg.robots) ~= "table" then cfg.robots = {} end
  if type(cfg.order) ~= "table" then cfg.order = {} end
  -- порядок: только существующие, без повторов
  local seen, order = {}, {}
  for _, a in ipairs(cfg.order) do if type(a) == "string" and cfg.robots[a] and not seen[a] then seen[a] = true; order[#order + 1] = a end end
  for a in pairs(cfg.robots) do if not seen[a] then order[#order + 1] = a end end
  cfg.order = order
  cfg.tz = tonumber(cfg.tz) or 1
  cfg.logSize = tonumber(cfg.logSize) or 65536
  cfg.logKeep = math.max(1, math.min(9, math.floor(tonumber(cfg.logKeep) or 3)))
  cfg.range = tonumber(cfg.range) or 64
  -- совладельцы (управляют роботами, но не добавляют владельцев). Старый ПК: списка нет — владелец остаётся главным.
  local co = {}
  if type(cfg.co) == "table" then
    for _, n in ipairs(cfg.co) do if type(n) == "string" and n ~= "" and #co < 20 then co[#co + 1] = n end end
  end
  cfg.co = co
  self.cfg = cfg
  for _, d in ipairs({ "/logs", "/errs", "/side" }) do
    if not fs.exists(self.dir .. d) then fs.makeDirectory(self.dir .. d) end
  end
  -- 1.0.0 хранил по 3 старых файла журнала на робота (до 256 КБ) — теперь только последние 200 строк
  for a in pairs(cfg.robots) do
    for i = 1, 9 do local p = self:logPath(a, i); if fs.exists(p) then pcall(fs.remove, p) end end
  end
  return self
end

function C:now() return computer.uptime() end
function C:save(force)
  if not force and not self.dirty then return end
  if writeTable(self.dir .. "/pc.cfg", self.cfg) then self.dirty = false else self:diskFail(self.dir .. "/pc.cfg") end
  self.savedAt = self:now()
end
-- запись на диск ПК не удалась / удалась
function C:diskFail(p)
  if not self.diskErr then self.changed = true end
  self.diskErr = { at = self:now(), path = tostring(p) }
end
function C:diskOk() if self.diskErr then self.diskErr = nil; self.changed = true end end
-- свободно на диске ПК (КБ) или nil
function C:freeKB()
  local ok, proxy = pcall(fs.get, self.dir)
  if not ok or not proxy then return nil end
  local okT, total = pcall(proxy.spaceTotal)
  local okU, used = pcall(proxy.spaceUsed)
  if okT and okU and tonumber(total) and tonumber(used) then return math.floor((total - used) / 1024) end
end
function C:beep(freq, dur)
  self.beepN = self.beepN + 1
  pcall(computer.beep, freq or 1000, dur or 0.2)
end
function C:touch() self.dirty = true; self.changed = true end

function C:owner() return self.cfg.owner end
function C:setOwner(name) self.cfg.owner = name; self:touch(); self:save(true) end
local function lowerNick(s)
  s = tostring(s or "")
  local ok, u = pcall(require, "unicode")
  if ok and u and u.lower then local ok2, r = pcall(u.lower, s); if ok2 and r then return r end end
  return s:lower()
end
C.lowerNick = lowerNick
local function same(a, b) return a ~= nil and b ~= nil and lowerNick(a) == lowerNick(b) end
-- главный владелец (может добавлять/убирать совладельцев)
function C:isMain(name) return same(name, self.cfg.owner) end
function C:coOwners() return self.cfg.co end
function C:isCo(name)
  for _, n in ipairs(self.cfg.co) do if same(n, name) then return true end end
  return false
end
-- может управлять роботами: главный или совладелец
function C:isOwner(name) return self:isMain(name) or self:isCo(name) end
function C:addCo(name)
  if type(name) ~= "string" or name == "" then return false, "нет имени" end
  if self:isMain(name) then return false, "это главный владелец" end
  if self:isCo(name) then return false, "уже владелец" end
  if #self.cfg.co >= 20 then return false, "слишком много владельцев (20)" end
  self.cfg.co[#self.cfg.co + 1] = name
  self:touch(); self:save(true)
  return true
end
function C:removeCo(name)
  for i, n in ipairs(self.cfg.co) do
    if same(n, name) then table.remove(self.cfg.co, i); self:touch(); self:save(true); return true end
  end
  return false
end

function C:rec(addr) return self.cfg.robots[addr] end
function C:rtOf(addr)
  local r = self.rt[addr]
  if not r then r = { seen = -1e9 }; self.rt[addr] = r end
  return r
end
function C:online(addr) return self:now() - self:rtOf(addr).seen < N.ONLINE end
function C:silence(addr)
  local s = self:rtOf(addr).seen
  if s < -1e8 then return nil end
  return self:now() - s
end
function C:list()
  local t = {}
  for _, a in ipairs(self.cfg.order) do
    local rec = self.cfg.robots[a]
    if rec then t[#t + 1] = { addr = a, rec = rec, rt = self:rtOf(a), online = self:online(a) } end
  end
  return t
end
function C:countOnline()
  local n, all = 0, 0
  for _, a in ipairs(self.cfg.order) do all = all + 1; if self:online(a) then n = n + 1 end end
  return n, all
end

---------------------------------------------------------------- журналы
function C:logId(addr) return (tostring(addr):gsub("[^%w]", "")):sub(1, 8) end
function C:logPath(addr, i)
  local p = self.dir .. "/logs/" .. self:logId(addr) .. ".log"
  if i and i > 0 then p = p .. "." .. i end
  return p
end
function C:logFiles(addr)
  if fs.exists(self:logPath(addr, 0)) then return { 0 } end
  return {}
end
function C:logKeepN() return self.diskLow and C.LOGKEEP_LOW or C.LOGKEEP end
function C:logCount(addr)
  local n = self.logN[addr]
  if n then return n end
  n = 0
  local f = io.open(self:logPath(addr, 0), "r")
  if f then for _ in f:lines() do n = n + 1 end; f:close() end
  self.logN[addr] = n
  return n
end
-- оставить в файле журнала только последние keep строк
function C:trimLog(addr, keep)
  local p = self:logPath(addr, 0)
  local f = io.open(p, "r")
  if not f then return end
  local t = {}
  for l in f:lines() do t[#t + 1] = l end
  f:close()
  if #t <= keep then self.logN[addr] = #t; return end
  local w = io.open(p .. ".tmp", "w")
  if not w then self:diskFail(p); return end
  local ok = w:write(table.concat(t, "\n", #t - keep + 1, #t) .. "\n"); w:close()
  if not ok then pcall(fs.remove, p .. ".tmp"); self:diskFail(p); return end
  fs.remove(p); fs.rename(p .. ".tmp", p)
  self.logN[addr] = keep
  self.logGen[addr] = (self.logGen[addr] or 0) + 1000   -- файл сменился
end
-- строки журнала в памяти пульта (последние 200) — экран ЛОГ работает, даже если на диск не пишется
function C:memLog(addr, lines)
  local r = self:rtOf(addr)
  r.mem = r.mem or {}
  for _, l in ipairs(lines) do r.mem[#r.mem + 1] = l end
  while #r.mem > C.LOGKEEP do table.remove(r.mem, 1) end
  r.memGen = (r.memGen or 0) + 1
end
-- дописать строки; false — диск ПК не принял (строки остались только в памяти)
function C:writeLog(addr, lines, noMem)
  if not noMem then self:memLog(addr, lines) end
  local p = self:logPath(addr, 0)
  local f = io.open(p, "a")
  if not f then self:diskFail(p); return false end
  local ok = f:write(table.concat(lines, "\n") .. "\n")
  f:close()
  if not ok then self:diskFail(p); return false end
  self.logGen[addr] = (self.logGen[addr] or 0) + 1
  local n = self:logCount(addr) + #lines
  self.logN[addr] = n
  local keep = self:logKeepN()
  if n > keep + 40 then self:trimLog(addr, keep) end
  self:diskOk()
  return true
end
-- служебная строка в журнал робота (время ПК)
function C:note(addr, msg)
  self:writeLog(addr, { N.fmtTime(N.realNow(self.dir), self.cfg.tz) .. "  [ПК] " .. msg })
end

function C:onLog(from, rec, b)
  local ep = N.str(b.ep, 40)
  if not ep or type(b.l) ~= "table" then return end
  -- 1.3.0: пакет СТАРОЙ эпохи (опоздал, повтор после перезагрузки робота) — эти строки уже были: подтвердить и
  -- ничего не писать (раньше ПК переключался туда-обратно и записывал строки повторно)
  if rec.ep ~= ep and type(rec.eps) == "table" then
    for _, o in ipairs(rec.eps) do
      if o == ep then
        local mx = 0
        for i = 1, math.min(#b.l, 200) do local e = b.l[i]; local s = type(e) == "table" and N.num(e.s, 0); if s and s > mx then mx = s end end
        if self.net then self.net:send(from, "ack", { ep = ep, s = mx }) end
        return
      end
    end
  end
  -- новая «эпоха» (робот перезагрузился — номера строк с 1): принимаем заново, ничего не теряем
  if rec.ep ~= ep then
    if rec.ep then
      rec.eps = type(rec.eps) == "table" and rec.eps or {}
      table.insert(rec.eps, 1, rec.ep)
      while #rec.eps > 6 do table.remove(rec.eps) end
    end
    rec.ep = ep; rec.last = 0; self:touch()
  end
  local rt = self:rtOf(from)
  if rt.memEp ~= ep then rt.memEp, rt.memS = ep, 0 end
  local last = tonumber(rec.last) or 0
  local out, mem = {}, {}
  local memS = rt.memS or 0
  for i = 1, math.min(#b.l, 200) do
    local e = b.l[i]
    local s = type(e) == "table" and N.num(e.s, 0) or nil
    if s and s > last then
      -- пропуск перед этой строкой (буфер робота переполнился, пока не было связи): одна спокойная строка
      local g = N.num(e.g, 1, 1e6)
      if g then
        local l = N.fmtTime(N.num(e.t, 0), self.cfg.tz) .. "  [ПК] ... робот долго был без связи: " .. math.floor(g) .. " строк журнала не дошли (буфер робота переполнился)"
        out[#out + 1] = l
        if s > memS then mem[#mem + 1] = l end
      end
      local m = N.safeU(N.str(e.m, 400) or "")
      local line = N.fmtTime(N.num(e.t, 0), self.cfg.tz) .. "  " .. m
      out[#out + 1] = line
      if s > memS then mem[#mem + 1] = line; memS = s end
      last = s
    end
  end
  if #out > 0 then
    local dr = N.num(b.dr, 1)          -- робот 1.2.0
    if dr then
      local l = N.fmtTime(N.realNow(self.dir), self.cfg.tz) .. "  [ПК] ... робот долго был без связи: " .. math.floor(dr) .. " строк журнала не сохранились (буфер робота переполнился)"
      table.insert(out, 1, l); if #mem > 0 then table.insert(mem, 1, l) end
    end
    if #mem > 0 then self:memLog(from, mem); rt.memS = memS end
    if not self:writeLog(from, out, true) then
      -- диск ПК не принял: «принято» роботу не отвечаем — он пришлёт эти строки снова
      self.changed = true
      return
    end
    rec.last = last
    self:touch()
  end
  if self.net then self.net:send(from, "ack", { ep = ep, s = rec.last }) end
end

---------------------------------------------------------------- сообщения
function C:onSignal(ev)
  if not self.net then return end
  local from, typ, body = self.net:accept(ev)
  if not from then return end
  local ok, err = pcall(self.handle, self, from, typ, body)
  if not ok then self.lastErr = tostring(err) end
end

local function cleanStatus(b)
  -- только простые значения; то, что не ждём — отбрасываем
  local s = {}
  for k, v in pairs(b) do
    local tv = type(v)
    if type(k) == "string" and #k <= 8 then
      if tv == "string" then s[k] = N.str(v, 200)
      elseif tv == "number" then s[k] = N.num(v)
      elseif tv == "boolean" then s[k] = v
      elseif tv == "table" then
        local t = {}
        local n = 0
        for k2, v2 in pairs(v) do
          n = n + 1
          if n > 40 then break end
          local t2 = type(v2)
          if (type(k2) == "string" and #k2 <= 16) or type(k2) == "number" then
            if t2 == "string" then t[k2] = N.str(v2, 200) elseif t2 == "number" then t[k2] = N.num(v2) elseif t2 == "boolean" then t[k2] = v2 end
          end
        end
        s[k] = t
      end
    end
  end
  return s
end

function C:handle(from, typ, b)
  if self.gone and self.gone[from] then
    if self:now() - self.gone[from] < 120 then return end
    self.gone[from] = nil
  end
  local rt = self:rtOf(from)
  -- робот снова отвечает (любой пакет): одна спокойная строка «связь снова есть»
  if rt.lost and self.cfg.robots[from] then
    local m = rt.lostAt and math.floor((self:now() - rt.lostAt) / 60 + 0.5) or nil
    rt.lost, rt.lostAt = nil, nil
    self.changed = true
    self:note(from, "Связь снова есть" .. (m and m >= 1 and (" (не было " .. m .. " мин)") or "") .. ".")
  end
  if typ == "st" then
    local name = N.str(b.n, 40)
    local kind = N.str(b.k, 10)
    if not name or not KINDS[kind] then return end
    name = N.cutU(name, 24)
    local rec = self.cfg.robots[from]
    if not rec then
      rec = { name = name, kind = kind, added = N.realNow(self.dir) }
      self.cfg.robots[from] = rec
      self.cfg.order[#self.cfg.order + 1] = from
      self:touch(); self:save(true)
      self:note(from, "Робот «" .. name .. "» подключился к ПК впервые.")
    end
    if rec.kind ~= kind then rec.kind = kind; self:touch() end
    local md = N.str(b.md, 10)
    if not MODES[md] then md = nil end
    if rec.mode ~= md then rec.mode = md; self:touch() end
    if rec.pend then
      if name == rec.pend then rec.pend = nil; self:touch() end
    elseif rec.name ~= name then rec.name = name; self:touch() end
    local wasOn = self:online(from)
    rt.seen = self:now()
    rt.st = cleanStatus(b)
    rt.stAt = self:now()
    local st = rt.st
    -- «ОСТАНОВЛЕН ВРУЧНУЮ» помнится и после перезагрузки ПК: сторож такого робота не будит
    local man = (st.s == "manual") or nil
    if rec.man ~= man then rec.man = man; self:touch() end
    local pz = st.pz and true or nil
    if rec.pz ~= pz then rec.pz = pz; self:touch() end
    if st.s == "run" or st.s == "restart" or st.s == "stopping" or st.s == "pause" or st.s == "test" then rec.run = true
    elseif st.s == "idle" or st.s == "done" or st.s == "manual" then rec.run = nil end
    -- подтянуть с робота новое: журнал ошибок, побочные семена, итог теста
    if not st.sh then
      local t = self:now()
      if E and st.je and st.je ~= rt.jeSeen and t - (rt.jeAsk or -1e9) > 10 and not self:pendingCmd(from, "errs") then
        rt.jeAsk = t; self:cmd(from, "errs", {})
      end
      local sk = tostring(st.sd) .. "|" .. tostring(st.se)
      if st.sd and sk ~= rt.sdSeen and t - (rt.sdAsk or -1e9) > 10 and not self:pendingCmd(from, "side") then
        rt.sdAsk = t; self:cmd(from, "side", {})
      end
      if st.tt and st.tt ~= rt.ttSeen and t - (rt.ttAsk or -1e9) > 10 and not self:pendingCmd(from, "tres") then
        rt.ttAsk = t; self:cmd(from, "tres", {})
      end
    end
    if not wasOn then self.changed = true end
    self.changed = true
  elseif typ == "log" then
    local rec = self.cfg.robots[from]
    if not rec then return end          -- сначала должен прийти статус (имя)
    rt.seen = self:now()
    self:onLog(from, rec, b)
  elseif typ == "res" then
    rt.seen = self:now()
    local id = N.str(b.id, 40)
    local c = id and self.cmds[id]
    if c and c.addr == from and c.state == "wait" then
      c.state = b.ok and "ok" or "fail"
      c.msg = N.str(b.msg, 200) or ""
      self.cmds[id] = nil
      if c.cb then pcall(c.cb, b.ok and true or false, c.msg) end
      self.changed = true
    end
  elseif typ == "fld" then
    rt.seen = self:now()
    if type(b.c) == "table" then
      local cells = {}
      for i = 1, math.min(#b.c, 400) do
        local c = b.c[i]
        if type(c) == "table" and N.num(c.x, 0, 99) and N.num(c.z, 0, 99) then
          local cc = { x = N.num(c.x), z = N.num(c.z), t = (c.t == "P") and "P" or "X", id = N.str(c.id, 40),
            gr = N.num(c.gr, 0, 99), ga = N.num(c.ga, 0, 99), re = N.num(c.re, 0, 99), sz = N.num(c.sz, 0, 99),
            f = c.f and true or nil, d = c.d and true or nil, sk = N.num(c.sk, 0, 9), bd = c.bd and true or nil }
          if type(c.ch) == "table" then
            cc.ch = { gr = N.num(c.ch.gr, 0, 99), ga = N.num(c.ch.ga, 0, 99), re = N.num(c.ch.re, 0, 99), p = N.str(c.ch.p, 20) }
          end
          cells[#cells + 1] = cc
        end
      end
      local vp = {}
      if type(b.vp) == "table" then
        for i = 1, math.min(#b.vp, 60) do
          local e = b.vp[i]
          if type(e) == "table" and N.str(e.k, 12) then vp[#vp + 1] = { k = N.str(e.k, 12), t = N.str(e.t, 120) or "?" } end
        end
      end
      local w = {}
      if type(b.w) == "table" then
        for i = 1, math.min(#b.w, 4) do
          local e = b.w[i]
          if type(e) == "table" and N.num(e[1], -9, 99) and N.num(e[2], -9, 99) then w[#w + 1] = { N.num(e[1]), N.num(e[2]) } end
        end
      end
      rt.fld = { N = N.num(b.N, 1, 31) or 3, tg = N.str(b.tg, 40), c = cells, vp = vp, w = w, md = N.str(b.md, 10) }
      rt.fldAt = self:now()
      self.changed = true
    end
  elseif typ == "mut" then
    -- список «Намутилось» (робот АВТО 9x9)
    rt.seen = self:now()
    local l = {}
    if type(b.l) == "table" then
      for i = 1, math.min(#b.l, 60) do
        local e = b.l[i]
        if type(e) == "table" and N.str(e.id, 40) then
          l[#l + 1] = { id = N.str(e.id, 40), ru = N.str(e.ru, 40), gr = N.num(e.gr, 0, 99), ga = N.num(e.ga, 0, 99), re = N.num(e.re, 0, 99),
            t = N.num(e.t), last = N.num(e.last), n = N.num(e.n, 0, 1e6), c = N.num(e.c, 0, 1e6), tg = N.str(e.tg, 40) }
        end
      end
    end
    rt.mut = { l = l, total = N.num(b.total, 0, 1e6) }
    rt.mutAt = self:now()
    self.changed = true
  elseif typ == "pln" then
    -- текущий план робота АВТО 9x9 (цепочка скрещиваний)
    rt.seen = self:now()
    local steps = {}
    if type(b.steps) == "table" then
      for i = 1, math.min(#b.steps, 20) do
        local x = b.steps[i]
        if type(x) == "table" and N.str(x.id, 40) then
          steps[#steps + 1] = { id = N.str(x.id, 40), from = N.str(x.from, 40), chance = N.num(x.chance, 0, 100) or 0,
            hours = N.num(x.hours, 0, 1e6) or 0, crosses = N.num(x.crosses, 0, 1e7) or 0 }
        end
      end
    end
    local ores = {}
    if type(b.ores) == "table" then for i = 1, math.min(#b.ores, 4) do local o = N.str(b.ores[i], 40); if o then ores[#ores + 1] = o end end end
    local stk = {}
    local n = 0
    if type(b.stk) == "table" then
      for id, v in pairs(b.stk) do
        n = n + 1
        if n > 200 then break end
        if type(id) == "string" and #id <= 40 and N.num(v) then stk[id] = N.num(v) end
      end
    end
    rt.pln = { ok = b.ok and true or false, target = N.str(b.target, 40), source = N.str(b.source, 40), sourceHave = N.num(b.sourceHave, 0, 1e6) or 0,
      hours = N.num(b.hours, 0, 1e6) or 0, direct = b.direct and true or false, startNeed = N.num(b.startNeed, 0, 1e4) or 0,
      startMin = N.num(b.startMin, 0, 1e4) or 0, ores = ores, steps = steps, step = N.num(b.step, 0, 99) or 1, phase = N.str(b.phase, 20),
      say = N.str(b.say, 300), err = N.str(b.err, 200), stk = stk, prepDone = b.prepDone and true or false }
    rt.plnAt = self:now()
    self.changed = true
  elseif typ == "er" then                      -- журнал ошибок робота (копия на ПК)
    rt.seen = self:now()
    if not E or not self.cfg.robots[from] or type(b.l) ~= "table" then return end
    local list = {}
    for i = 1, math.min(#b.l, 100) do
      local e = b.l[i]
      if type(e) == "table" and N.num(e.id) then
        list[#list + 1] = { id = N.num(e.id), t = N.num(e.t, 0), m = N.str(e.m, 300), at = N.str(e.at, 80), v = N.str(e.v, 10),
          fix = N.str(e.fix, 300), w = N.str(e.w, 80), n = N.num(e.n, 1), rc = e.rc and true or nil, tb = N.str(e.tb, 600) }
      end
    end
    local J = self:errsOf(from)
    E.merge(J, list)
    E.trim(J, self.diskLow and C.ERRKEEP_LOW or C.ERRKEEP)
    if N.num(b.seq) then rt.jeSeen = N.num(b.seq) end
    if b.all then rt.jeSeen = rt.st and rt.st.je or rt.jeSeen end
    self:saveErrs(from)
    self.changed = true
  elseif typ == "sd" then                      -- ПОБОЧНЫЕ СЕМЕНА
    rt.seen = self:now()
    if not self.cfg.robots[from] or type(b.l) ~= "table" then return end
    local l = {}
    for i = 1, math.min(#b.l, 60) do
      local e = b.l[i]
      if type(e) == "table" and N.str(e.id, 60) then
        l[#l + 1] = { id = N.str(e.id, 60), ru = N.str(e.ru, 40), t = N.num(e.t, 0), last = N.num(e.last, 0), c = N.num(e.c, 0) or 0,
          n = N.num(e.n, 0) or 0, tr = N.num(e.tr, 0) or 0, gr = N.num(e.gr), ga = N.num(e.ga), re = N.num(e.re), ch = N.num(e.ch) }
      end
    end
    rt.side = { l = l, ep = N.num(b.ep, 0) or 0, md = N.str(b.md, 10), tg = N.str(b.tg, 60), total = N.num(b.total, 0) or 0 }
    rt.sdSeen = tostring(#l) .. "|" .. tostring(rt.side.ep)
    if not writeTable(self:sidePath(from), rt.side) then self:diskFail(self:sidePath(from)) end
    self.changed = true
  elseif typ == "tst" then                     -- итог «ТЕСТ ОШИБОК»
    rt.seen = self:now()
    local lines = {}
    if type(b.lines) == "table" then for i = 1, math.min(#b.lines, 30) do lines[#lines + 1] = N.str(b.lines[i], 120) or "" end end
    rt.tst = { t = N.num(b.t, 0), v = N.str(b.v, 10), verdict = N.str(b.verdict, 200), lines = lines }
    rt.ttSeen = rt.tst.t
    self.changed = true
  elseif typ == "png" then                     -- робот проверяет связь (тест)
    rt.seen = self:now()
    if self.net then self.net:send(from, "pong", { i = N.num(b.i) }) end
  elseif typ == "info" then
    rt.seen = self:now()
    local rec = self.cfg.robots[from]
    if rec then
      local info = cleanStatus(b)
      -- позиции сундуков: { name = {x, z} }
      if type(b.pos) == "table" then
        local pos = {}
        for k, v in pairs(b.pos) do
          if type(k) == "string" and #k <= 10 and type(v) == "table" and N.num(v[1]) and N.num(v[2]) then pos[k] = { N.num(v[1]), N.num(v[2]) } end
        end
        info.pos = pos
      end
      rec.info = info
      self:touch()
    end
  end
end

---------------------------------------------------------------- команды роботу
function C:cmd(addr, op, body, cb)
  body = body or {}
  self.seq = self.seq + 1
  local id = string.format("%d.%d.%d", math.floor(self:now() * 10), self.seq, math.random(1, 999999))
  body.id, body.op = id, op
  local c = { addr = addr, body = body, at = self:now(), next = self:now() + 2, deadline = self:now() + 12, cb = cb, state = "wait", op = op }
  self.cmds[id] = c
  if self.net then self.net:send(addr, "cmd", body) end
  return id
end
function C:pendingCmd(addr, op)
  for _, c in pairs(self.cmds) do if c.addr == addr and (not op or c.op == op) then return c end end
end

function C:rename(addr, name, cb)
  local rec = self.cfg.robots[addr]
  if not rec then return end
  rec.name, rec.pend = name, name
  self:touch(); self:save(true)
  if self:online(addr) then
    self:cmd(addr, "rename", { name = name }, function(ok, msg)
      if ok and rec.pend == name then rec.pend = nil; self:touch() end
      if cb then cb(ok, msg) end
    end)
  elseif cb then cb(true, "Робот получит его, когда будет на связи.", true) end
end

---------------------------------------------------------------- рассылка обновления роботу (по сети, кусками)
-- files: { {p, s, c}... } — файлы робота из манифеста ПК; reader(p) -> содержимое файла с диска ПК
C.CHUNK = 4000
function C:pushUpdate(addr, v, files, reader, done)
  local job = { addr = addr, v = v, state = "begin", msg = "начинаю", sent = 0, total = 0, at = self:now(), tries = 0 }
  self.upd[addr] = job
  self.changed = true
  local function finish(ok, msg)
    job.state = ok and "done" or "fail"
    job.msg = msg
    job.cur = nil
    self.changed = true
    self:note(addr, (ok and "Обновление: " or "!! Обновление НЕ удалось: ") .. tostring(msg))
    if done then pcall(done, ok, msg) end
  end
  local list = {}
  for _, e in ipairs(files) do list[#list + 1] = { p = e.p, s = e.s, c = e.c } end
  local step
  local function sendChunk()
    local q = job.queue[job.qi]
    if not q then
      job.state, job.msg = "commit", "проверка на роботе"
      self.changed = true
      self:cmd(addr, "upc", {}, function(ok, msg)
        if ok then finish(true, msg ~= "" and msg or ("версия " .. v)) else finish(false, msg) end
      end)
      return
    end
    if not job.data then
      local okR, d = pcall(reader, q.p)
      if not okR or type(d) ~= "string" or #d ~= q.s then finish(false, "на ПК нет файла " .. q.p .. " (или он не тот)"); return end
      job.data, job.off = d, 0
    end
    local piece = job.data:sub(job.off + 1, job.off + C.CHUNK)
    job.state, job.msg = "send", q.p .. " " .. math.floor((job.sent / math.max(1, job.total)) * 100) .. "%"
    self:cmd(addr, "upf", { p = q.p, o = job.off, d = piece }, function(ok, msg)
      if not ok then
        job.tries = job.tries + 1
        if job.tries > 3 then finish(false, msg); return end
        return sendChunk()                       -- повтор того же куска
      end
      job.tries = 0
      job.off = job.off + #piece
      job.sent = job.sent + #piece
      self.changed = true
      if job.off >= #job.data then job.qi = job.qi + 1; job.data = nil end
      sendChunk()
    end)
  end
  self:cmd(addr, "upb", { v = v, files = list }, function(ok, msg)
    if not ok then finish(false, msg); return end
    local need = tostring(msg):match("^need:(.*)$") or ""
    job.queue, job.qi = {}, 1
    local byP = {}
    for _, e in ipairs(list) do byP[e.p] = e end
    for p in need:gmatch("[^,]+") do
      if byP[p] then job.queue[#job.queue + 1] = byP[p]; job.total = job.total + byP[p].s end
    end
    self:note(addr, "Обновление до " .. v .. ": передаю файлов " .. #job.queue .. " (" .. math.ceil(job.total / 1024) .. " КБ).")
    sendChunk()
  end)
  return job
end

function C:remove(addr)
  self.cfg.robots[addr] = nil
  for i = #self.cfg.order, 1, -1 do if self.cfg.order[i] == addr then table.remove(self.cfg.order, i) end end
  for i = 0, 9 do
    local p = self:logPath(addr, i)
    if fs.exists(p) then fs.remove(p) end
  end
  for _, p in ipairs({ self:errsPath(addr), self:sidePath(addr), self:logPath(addr, 0) .. ".tmp" }) do
    if fs.exists(p) then pcall(fs.remove, p) end
  end
  self.logN[addr] = nil
  self.rt[addr] = nil
  for id, c in pairs(self.cmds) do if c.addr == addr then self.cmds[id] = nil end end
  self:touch(); self:save(true)
end

---------------------------------------------------------------- журнал ошибок и побочные семена (копии на ПК)
function C:errsPath(addr) return self.dir .. "/errs/" .. self:logId(addr) .. ".dat" end
function C:sidePath(addr) return self.dir .. "/side/" .. self:logId(addr) .. ".dat" end
function C:errsOf(addr)
  local r = self:rtOf(addr)
  if not r.errs then
    r.errs = (E and E.load(self:errsPath(addr), readTable)) or { l = {}, seq = 0 }
  end
  return r.errs
end
function C:saveErrs(addr)
  local r = self:rtOf(addr)
  if r.errs and not writeTable(self:errsPath(addr), r.errs) then self:diskFail(self:errsPath(addr)) end
end
function C:sideOf(addr)
  local r = self:rtOf(addr)
  if not r.side then
    local t = readTable(self:sidePath(addr))
    r.side = (type(t) == "table" and type(t.l) == "table") and t or { l = {}, ep = 0, total = 0 }
  end
  return r.side
end

-- СБРОС ДО ЗАВОДСКИХ: только главный владелец; робот стирает себя, ПК забывает робота
function C:factoryReset(addr, who, cb)
  if not self:isMain(who) then if cb then cb(false, "Сброс может делать только главный владелец ПК.") end; return end
  local rec = self.cfg.robots[addr]
  if not rec then if cb then cb(false, "Нет такого робота.") end; return end
  self:cmd(addr, "factory", {}, function(ok, msg)
    if ok then
      self:remove(addr)
      self.gone = self.gone or {}
      self.gone[addr] = self:now()        -- ещё 2 минуты не принимать от него запоздалые пакеты
    end
    if cb then cb(ok, msg) end
  end)
end

---------------------------------------------------------------- прогноз «примерно Х ч»
-- «сколько осталось» одним числом: чем меньше, тем ближе к цели (по лучшему семени и шагам плана)
function C:progressValue(addr)
  local rec = self.cfg.robots[addr]
  local st = self:rtOf(addr).st
  if not rec or not st then return nil end
  local b = st.best
  if rec.kind == "max" then
    if type(b) ~= "table" or not b.gr then return nil end
    return math.max(0, 31 - b.gr) + math.max(0, 31 - (b.ga or 0)) + math.max(0, (b.re or 0) - 1)
  end
  local v = 0
  local g = (rec.info and type(rec.info.goal) == "table") and rec.info.goal or { gr = 23, ga = 31, re = 1 }
  if type(b) == "table" and b.gr then
    v = v + math.max(0, (g.gr or 23) - b.gr) + math.max(0, (g.ga or 31) - (b.ga or 0)) + math.max(0, (b.re or 0) - (g.re or 1))
  else v = v + 60 end
  if (st.nst or 0) > 0 then v = v + 30 * math.max(0, st.nst - (st.step or 1)) end
  return v
end
function C:forecastSample(addr)
  local rec = self.cfg.robots[addr]
  local st = self:rtOf(addr).st
  if not rec or not st or st.s ~= "run" then return end
  local v = self:progressValue(addr)
  if not v then return end
  local key = tostring(rec.mode) .. "|" .. tostring(st.tg)
  if rec.fcKey ~= key then rec.fcKey, rec.fc = key, {} end
  rec.fc = rec.fc or {}
  rec.fc[#rec.fc + 1] = { N.realNow(self.dir), v }
  while #rec.fc > 48 do table.remove(rec.fc, 1) end
  self:touch()
end
-- текст прогноза: «примерно 3 ч», «меньше 1 ч», «готово», «пока мало данных»
function C:forecast(addr)
  local rec = self.cfg.robots[addr]
  local st = self:rtOf(addr).st
  if not rec then return "пока мало данных" end
  if st and st.s == "done" then return "готово" end
  local fc = rec.fc
  if type(fc) ~= "table" or #fc < 3 then return "пока мало данных" end
  local a, z = fc[1], fc[#fc]
  local span = (z[1] - a[1]) / 3600
  if span < 0.5 then return "пока мало данных" end
  if z[2] <= 0 then return "почти готово" end
  local rate = (a[2] - z[2]) / span
  if rate <= 0 then return "пока мало данных" end
  local h = z[2] / rate
  if h < 1 then return "меньше 1 ч" end
  if h > 200 then return "больше 200 ч" end
  return "примерно " .. (h < 10 and string.format("%.1f", math.floor(h * 2 + 0.5) / 2):gsub("%.0$", "") or tostring(math.floor(h + 0.5))) .. " ч"
end

---------------------------------------------------------------- тревога: робот стоит больше 5 минут
function C:alarmOf(addr)
  local rec = self.cfg.robots[addr]
  if not rec then return nil end
  local r = self:rtOf(addr)
  local st = r.st or {}
  if rec.man or rec.pz or st.s == "manual" or st.s == "pause" or st.s == "test" or st.pz then return nil end
  local t = self:now()
  -- 1.3.0: нет связи — НЕ тревога: чаще всего чанк с роботом просто не загружен (все вышли с сервера)
  if not self:online(addr) then return nil end
  local running = st.s == "run" or st.s == "restart" or st.s == "stopping"
  if not running then return nil end
  if (tonumber(st.ia) or 0) > C.ALARM then return "ничего не делает больше 5 мин (завис?)" end
  if st.s == "restart" and r.badSince and t - r.badSince > C.ALARM then return "ошибка больше 5 мин" end
  return nil
end

---------------------------------------------------------------- ТЕКУЩЕЕ СОСТОЯНИЕ: активные проблемы + «Что делать»
-- addr = nil — проблемы ПК; иначе — робота (и ПК)
function C:problems(addr)
  local P = {}
  local function add(txt, fix, red) P[#P + 1] = { txt = txt, fix = fix, red = red } end
  if self.diskErr then add("Диск ПК полон — журналы не записываются (видно только последнее в памяти).",
    "Удалите лишние файлы с диска ПК или поставьте диск больше. Старые журналы ПК обрезаются сами.", true)
  elseif self.diskLow then add("Диск ПК почти полон (свободно " .. tostring(self.freeKBv or "?") .. " КБ, журналы роботов " .. tostring(self.usedKB or "?") .. " КБ).",
    "Ничего страшного: старые строки журналов на ПК удаляются сами. Если мало места — освободите диск ПК.", false) end
  if not addr then return P end
  local rec = self.cfg.robots[addr]
  if not rec then return P end
  local r = self:rtOf(addr)
  local st = r.st or {}
  local al = self:alarmOf(addr)
  if al then add("ТРЕВОГА: " .. al .. ".", "Подойдите к роботу. Если завис — «СТОП» или «ЖЁСТКАЯ ОСТАНОВКА», потом «ПУСК».", true) end
  if not self:online(addr) then
    if r.seen > -1e8 or rec.run then
      local sil = self:silence(addr)
      local m = sil and math.floor(sil / 60) or nil
      add("Нет связи" .. (m and m >= 1 and (" " .. m .. " мин") or "") .. " (чанк не загружен?).",
        "Обычно это не ошибка: чанк с роботом выгружен (рядом никого нет) — робот продолжит, когда чанк загрузится. ПК будит его сам. Если долго и игроки рядом — подойдите и включите робота.", false)
    end
    return P
  end
  if st.s == "manual" then add("Робот остановлен вручную (в консоли #).", "Нажмите «ВКЛЮЧИТЬ ПРОГРАММУ» или наберите на роботе farm.", false) end
  if st.dk then add("Диск робота полон — журнал/состояние не сохраняются.", "Удалите лишнее на роботе или поставьте диск больше (или «СБРОСИТЬ ДО ЗАВОДСКИХ» и установить заново).", true) end
  if st.hm then add("Робот потерял дом: " .. tostring(st.hm), "Поставьте робота на клетку над зарядником (лицом к полю) и нажмите «ПУСК».", true) end
  local running = st.s == "run" or st.s == "stopping"
  if st.s == "restart" then add("Сбой программы: " .. tostring(st.err or "?"), "Робот перезапустится сам. Если повторяется — «ЖУРНАЛ ОШИБОК» и «ТЕСТ ОШИБОК».", true) end
  if running and type(st.vf) == "table" and st.vf.ok == false then
    add("Поле не готово: " .. tostring(type(st.vp) == "table" and st.vp[1] or "?"), "Откройте «ПОЛЕ» — там видно, что не так. Робот продолжит сам.", true)
  end
  if running and st.need then add("Робот ждёт: " .. tostring(st.need), "Положите это в сундук 1 «Всё для робота».", true) end
  if running and st.bad then add(tostring(st.bad), "Исправьте на месте — робот продолжит сам.", true) end
  if st.pz then add("Робот на паузе.", "Нажмите «ПРОДОЛЖИТЬ».", false) end
  if st.tk and st.tk ~= "ok" and st.tv then add("Последний тест: " .. tostring(st.tv), "Посмотрите «ТЕСТ ОШИБОК» — там подробно.", false) end
  return P
end

function C:tick()
  local t = self:now()
  -- диск ПК: проверка раз в минуту
  if t - self.diskAt >= 60 then
    self.diskAt = t
    local kb = self:freeKB()
    self.freeKBv = kb
    -- сколько занимают файлы роботов
    local used = 0
    for _, d in ipairs({ "/logs", "/errs", "/side" }) do
      pcall(function() for n in fs.list(self.dir .. d) do used = used + (fs.size(self.dir .. d .. "/" .. n) or 0) end end)
    end
    self.usedKB = math.floor(used / 1024)
    local low = (kb ~= nil and kb < C.LOWKB) or self.usedKB > (self.diskLow and C.TOTALKB * 0.6 or C.TOTALKB)
    if low ~= self.diskLow then
      self.diskLow = low; self.changed = true
      if low then
        for _, a in ipairs(self.cfg.order) do
          self:trimLog(a, C.LOGKEEP_LOW)
          local r = self:rtOf(a)
          if r.errs and E then E.trim(r.errs, C.ERRKEEP_LOW); self:saveErrs(a) end
        end
      end
    end
  end
  -- сторож: будит по сети молчащих роботов (кроме остановленных вручную и на паузе)
  if self.net and self.net.wake then
    if not self.wokeAll then
      self.wokeAll = true
      pcall(self.net.wake, self.net, nil)
      for _, a in ipairs(self.cfg.order) do
        local rec = self.cfg.robots[a]
        if rec and not rec.man then pcall(self.net.wake, self.net, a) end
        self:rtOf(a).wakeAt = t
      end
    end
    for _, a in ipairs(self.cfg.order) do
      local rec = self.cfg.robots[a]
      local r = self:rtOf(a)
      if rec and not rec.man and not rec.pz and not self:online(a) then
        if t - (r.wakeAt or -1e9) >= 60 then
          r.wakeAt = t
          r.wakeN = (r.wakeN or 0) + 1
          self.wakeN = (self.wakeN or 0) + 1
          pcall(self.net.wake, self.net, a)
          -- (одна спокойная строка — при потере связи, см. ниже; сторож будит молча)
        end
      elseif self:online(a) then r.wakeN = 0 end
    end
  end
  -- тревога и прогноз
  for _, a in ipairs(self.cfg.order) do
    local r = self:rtOf(a)
    local st = r.st or {}
    if st.s == "restart" and self:online(a) then r.badSince = r.badSince or t else r.badSince = nil end
    local al = self:alarmOf(a)
    if al then
      if not r.alarm then r.alarm = al; self.changed = true; self:note(a, "!! ТРЕВОГА: " .. al) end
      if not r.alarmBeep or t - r.alarmBeep >= 120 then r.alarmBeep = t; self:beep(600, 0.4) end
    elseif r.alarm then r.alarm = nil; r.alarmBeep = nil; self.changed = true end
  end
  if t - self.fcAt >= 300 then
    self.fcAt = t
    for _, a in ipairs(self.cfg.order) do if self:online(a) then self:forecastSample(a) end end
  end
  if self.net and t - self.hiAt >= 5 then
    self.hiAt = t
    self.net:send(nil, "hi", { v = N.VERSION })
    -- пропавшие роботы: заметка в журнал один раз
    for _, a in ipairs(self.cfg.order) do
      local r = self:rtOf(a)
      local sil = self:silence(a)
      if sil and sil >= C.LOSTNOTE and not r.lost then
        r.lost = true
        r.lostAt = r.seen
        self.changed = true
        self:note(a, "нет связи " .. math.floor(sil / 60 + 0.5) .. " мин (чанк не загружен?) — жду, бужу по сети.")
      end
    end
  end
  for id, c in pairs(self.cmds) do
    if c.state == "wait" then
      if t > c.deadline then
        c.state = "fail"; c.msg = "Робот не ответил (нет связи)."
        self.cmds[id] = nil
        if c.cb then pcall(c.cb, false, c.msg) end
        self.changed = true
      elseif t >= c.next then
        c.next = t + 2
        if self.net then self.net:send(c.addr, "cmd", c.body) end
      end
    end
  end
  -- имя, заданное на ПК, пока робот был без связи
  for _, a in ipairs(self.cfg.order) do
    local rec = self.cfg.robots[a]
    if rec and rec.pend and self:online(a) and not self:pendingCmd(a, "rename") then
      local name = rec.pend
      self:cmd(a, "rename", { name = name }, function(ok) if ok and rec.pend == name then rec.pend = nil; self:touch() end end)
    end
  end
  if self.dirty and t - self.savedAt > 3 then self:save() end
end

return C
end
