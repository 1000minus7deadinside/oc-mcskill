-- cn_core.lua : «Пульт роботов IC2» — ядро ПК без экрана: список роботов, приём журналов, команды.
-- OpenComputers 1.7.10, Lua 5.2.
local computer = require("computer")
local fs = require("filesystem")
local serialization = require("serialization")

return function(N)
local C = {}
C.__index = C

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
  f:write(s); f:close()
  if fs.exists(p) then fs.remove(p) end
  return fs.rename(tmp, p)
end
C.readTable, C.writeTable = readTable, writeTable

local KINDS = { max = true, crops = true }

-- o = { dir = "/home/cnet", net = объект N.new (или nil) }
function C.new(o)
  local self = setmetatable({ dir = o.dir, net = o.net, rt = {}, cmds = {}, dirty = false, savedAt = 0, hiAt = -1e9,
    changed = true, logGen = {}, seq = 0 }, C)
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
  self.cfg = cfg
  if not fs.exists(self.dir .. "/logs") then fs.makeDirectory(self.dir .. "/logs") end
  return self
end

function C:now() return computer.uptime() end
function C:save(force)
  if not force and not self.dirty then return end
  if writeTable(self.dir .. "/pc.cfg", self.cfg) then self.dirty = false end
  self.savedAt = self:now()
end
function C:touch() self.dirty = true; self.changed = true end

function C:owner() return self.cfg.owner end
function C:setOwner(name) self.cfg.owner = name; self:touch(); self:save(true) end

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
  local t = {}
  for i = 0, self.cfg.logKeep do if fs.exists(self:logPath(addr, i)) then t[#t + 1] = i end end
  return t
end
function C:writeLog(addr, lines)
  local p = self:logPath(addr, 0)
  local add = 0
  for _, l in ipairs(lines) do add = add + #l + 1 end
  local size = fs.exists(p) and (fs.size(p) or 0) or 0
  if size > 0 and size + add > self.cfg.logSize then
    -- ротация: .log -> .1 -> .2 ... (самый старый удаляется)
    local keep = self.cfg.logKeep
    if fs.exists(self:logPath(addr, keep)) then fs.remove(self:logPath(addr, keep)) end
    for i = keep - 1, 0, -1 do
      if fs.exists(self:logPath(addr, i)) then fs.rename(self:logPath(addr, i), self:logPath(addr, i + 1)) end
    end
    self.logGen[addr] = (self.logGen[addr] or 0) + 1000   -- файл сменился
  end
  local f = io.open(p, "a")
  if not f then return false end
  f:write(table.concat(lines, "\n") .. "\n")
  f:close()
  self.logGen[addr] = (self.logGen[addr] or 0) + 1
  return true
end
-- служебная строка в журнал робота (время ПК)
function C:note(addr, msg)
  self:writeLog(addr, { N.fmtTime(N.realNow(self.dir), self.cfg.tz) .. "  [ПК] " .. msg })
end

function C:onLog(from, rec, b)
  local ep = N.str(b.ep, 40)
  if not ep or type(b.l) ~= "table" then return end
  if rec.ep ~= ep then
    if rec.ep then self:note(from, "Робот начал журнал заново (переустановка или новый буфер).") end
    rec.ep = ep; rec.last = 0; self:touch()
  end
  local last = tonumber(rec.last) or 0
  local out = {}
  for i = 1, math.min(#b.l, 200) do
    local e = b.l[i]
    local s = type(e) == "table" and N.num(e.s, 0) or nil
    if s and s > last then
      local m = N.str(e.m, 400) or ""
      out[#out + 1] = N.fmtTime(N.num(e.t, 0), self.cfg.tz) .. "  " .. m
      last = s
    end
  end
  if #out > 0 then
    local dr = N.num(b.dr, 1)
    if dr then table.insert(out, 1, N.fmtTime(N.realNow(self.dir), self.cfg.tz) .. "  [ПК] ... робот долго был без связи: " .. math.floor(dr) .. " строк журнала не сохранились (буфер робота переполнился)") end
    self:writeLog(from, out)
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
  local rt = self:rtOf(from)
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
    if rec.pend then
      if name == rec.pend then rec.pend = nil; self:touch() end
    elseif rec.name ~= name then rec.name = name; self:touch() end
    local wasOn = self:online(from)
    rt.seen = self:now()
    rt.st = cleanStatus(b)
    rt.stAt = self:now()
    if not wasOn then
      self.changed = true
      if rt.lost then self:note(from, "Связь с роботом восстановлена."); rt.lost = nil end
    end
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
            f = c.f and true or nil, d = c.d and true or nil }
          if type(c.ch) == "table" then
            cc.ch = { gr = N.num(c.ch.gr, 0, 99), ga = N.num(c.ch.ga, 0, 99), re = N.num(c.ch.re, 0, 99), p = N.str(c.ch.p, 20) }
          end
          cells[#cells + 1] = cc
        end
      end
      rt.fld = { N = N.num(b.N, 1, 31) or 3, tg = N.str(b.tg, 40), c = cells }
      rt.fldAt = self:now()
      self.changed = true
    end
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

function C:remove(addr)
  self.cfg.robots[addr] = nil
  for i = #self.cfg.order, 1, -1 do if self.cfg.order[i] == addr then table.remove(self.cfg.order, i) end end
  for i = 0, self.cfg.logKeep + 1 do
    local p = self:logPath(addr, i)
    if fs.exists(p) then fs.remove(p) end
  end
  self.rt[addr] = nil
  for id, c in pairs(self.cmds) do if c.addr == addr then self.cmds[id] = nil end end
  self:touch(); self:save(true)
end

function C:tick()
  local t = self:now()
  if self.net and t - self.hiAt >= 5 then
    self.hiAt = t
    self.net:send(nil, "hi", { v = N.VERSION })
    -- пропавшие роботы: заметка в журнал один раз
    for _, a in ipairs(self.cfg.order) do
      local r = self:rtOf(a)
      if r.seen > -1e8 and not self:online(a) and not r.lost then
        r.lost = true
        self.changed = true
        self:note(a, "НЕТ СВЯЗИ с роботом (больше " .. N.ONLINE .. " с без ответа).")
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
