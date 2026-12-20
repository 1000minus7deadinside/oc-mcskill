-- ae_net.lua : беспроводной протокол монитора МЭ ↔ роботы OpenComputers.
-- Порт по умолчанию 4720. Пакет: modem.send(адрес, порт, "AE2R", тип, данные).
-- Данные — serialization. Большие сообщения режутся на части (тип "~").
local serialization = require("serialization")
local computer = require("computer")

local N = {}
N.VERSION = "2.0"
N.PORT = 4720
N.PROTO = "AE2R"
N.MAXP = 6000
N.MAXPARTS = 40
N.ONLINE = 20

function N.ser(t)
  local ok, s = pcall(serialization.serialize, t)
  if ok and type(s) == "string" then return s end
  return nil
end

function N.plainData(s)
  local i, len, out = 1, #s, {}
  while i <= len do
    local q = s:find('["\']', i)
    if not q then out[#out + 1] = s:sub(i); break end
    out[#out + 1] = s:sub(i, q - 1)
    local ch = s:sub(q, q)
    local j = q + 1
    while true do
      local c = s:sub(j, j)
      if c == "" then return false end
      if c == "\\" then j = j + 2
      elseif c == ch then break
      else j = j + 1 end
    end
    out[#out + 1] = ' "" '
    i = j + 1
  end
  local rest = table.concat(out)
  if rest:find("%[[%[=]") then return false end
  if rest:find("[%(%):;#~%^%%<>]") or rest:find("%-%-") or rest:find("==") then return false end
  rest = rest:gsub("math%.huge", " "):gsub("([{,]%s*)[%a_][%w_]*(%s*=)", "%1%2")
  rest = rest:gsub("0[xX]%x+", " "):gsub("%d*%.?%d+[eE][%+%-]?%d+", " "):gsub("%d+%.?%d*", " "):gsub("%.%d+", " ")
  for w in rest:gmatch("[%a_][%w_]*") do
    if w ~= "true" and w ~= "false" and w ~= "nil" then return false end
  end
  return true
end

function N.unser(s)
  if type(s) ~= "string" or #s > N.MAXP * N.MAXPARTS + 100 then return nil end
  if not N.plainData(s) then return nil end
  local ok, t = pcall(serialization.unserialize, s)
  if ok and type(t) == "table" then return t end
  return nil
end

function N.str(v, max)
  if type(v) ~= "string" and type(v) ~= "number" then return nil end
  v = tostring(v):gsub("[%c]", " ")
  max = max or 200
  if #v > max * 4 then v = v:sub(1, max * 4) end
  return v
end

local Net = {}
Net.__index = Net

function N.new(modem, port, strength)
  local self = setmetatable({
    modem = modem, addr = modem.address, port = tonumber(port) or N.PORT,
    parts = {}, mid = 0, sent = 0, bad = 0,
  }, Net)
  pcall(modem.open, self.port)
  if strength and modem.setStrength then pcall(modem.setStrength, strength) end
  return self
end

function Net:close() pcall(self.modem.close, self.port) end

function Net:raw(to, ...)
  self.sent = self.sent + 1
  local ok, r
  if to then ok, r = pcall(self.modem.send, to, self.port, N.PROTO, ...)
  else ok, r = pcall(self.modem.broadcast, self.port, N.PROTO, ...) end
  return ok and r ~= false
end

function Net:send(to, typ, body)
  local data = N.ser(body or {})
  if not data then return false, "не сериализуется" end
  if #data <= N.MAXP then return self:raw(to, typ, data) end
  local n = math.ceil(#data / N.MAXP)
  if n > N.MAXPARTS then return false, "слишком большое сообщение" end
  self.mid = self.mid + 1
  local id = tostring(self.mid) .. "." .. tostring(math.random(100000, 999999))
  local okAll = true
  for i = 1, n do
    local hdr = id .. "|" .. i .. "|" .. n .. "|" .. typ
    if not self:raw(to, "~", hdr, data:sub((i - 1) * N.MAXP + 1, i * N.MAXP)) then okAll = false end
  end
  return okAll
end

function Net:accept(ev)
  if type(ev) ~= "table" or ev[1] ~= "modem_message" then return nil end
  if ev[2] ~= self.addr or tonumber(ev[4]) ~= self.port or ev[6] ~= N.PROTO then return nil end
  local from, typ = ev[3], ev[7]
  if type(from) ~= "string" or type(typ) ~= "string" or #typ > 16 then self.bad = self.bad + 1; return nil end
  local data
  if typ == "~" then
    local hdr, chunk = ev[8], ev[9]
    if type(hdr) ~= "string" or type(chunk) ~= "string" then self.bad = self.bad + 1; return nil end
    local id, i, n, rtyp = hdr:match("^([^|]+)|(%d+)|(%d+)|(.+)$")
    i, n = tonumber(i), tonumber(n)
    if not id or not i or not n or n < 1 or n > N.MAXPARTS or i < 1 or i > n or #rtyp > 16 then
      self.bad = self.bad + 1; return nil
    end
    local now = computer.uptime()
    local cnt = 0
    for k, p in pairs(self.parts) do
      if now - p.t > 30 then self.parts[k] = nil else cnt = cnt + 1 end
    end
    local key = from .. "|" .. id
    local p = self.parts[key]
    if not p then
      if cnt >= 20 then self.bad = self.bad + 1; return nil end
      p = { n = n, got = 0, c = {}, t = now, typ = rtyp }
      self.parts[key] = p
    end
    if p.n ~= n or p.typ ~= rtyp then self.parts[key] = nil; self.bad = self.bad + 1; return nil end
    if not p.c[i] then p.c[i] = chunk; p.got = p.got + 1 end
    p.t = now
    if p.got < p.n then return nil end
    self.parts[key] = nil
    data = table.concat(p.c, "", 1, p.n)
    typ = rtyp
  else
    data = ev[8]
  end
  local body = N.unser(data)
  if not body then self.bad = self.bad + 1; return nil end
  return from, typ, body, tonumber(ev[5]) or 0
end

N.Net = Net
return N
