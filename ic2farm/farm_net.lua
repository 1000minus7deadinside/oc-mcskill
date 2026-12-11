-- farm_net.lua : ic2farm — общая часть ПК и роботов: протокол беспроводной сети (основа — cn_net из crops_net 1.1.0).
-- OpenComputers 1.7.10, Lua 5.2. Беспроводная сетевая карта (Wireless Network Card), порт 4713 (crops_net — 4712, не мешают).
-- Пакет: modem.send(адрес, 4713, "IC2FARM", тип, данные). Данные — serialization (таблица).
-- Большие данные режутся на части (тип "~"), чтобы не превысить лимит пакета OC (8 КБ).
local serialization = require("serialization")
local computer = require("computer")

local N = {}
N.VERSION = "1.3.0"
N.PORT = 4713
N.PROTO = "IC2FARM"
N.MAXP = 6000        -- байт данных в одном пакете (лимит OC 8192 на весь пакет)
N.MAXPARTS = 40      -- больше частей не собираем (защита памяти)
N.ONLINE = 20        -- секунд тишины — «нет связи»
N.WAKE = "ic2farm-wake"   -- «будильник» по сети (Wake-on-LAN): выключенный робот с этим словом включится сам

function N.ser(t)
  local ok, s = pcall(serialization.serialize, t)
  if ok and type(s) == "string" then return s end
  return nil
end
-- данные из сети — только то, что выдаёт serialization: таблицы, строки, числа, true/false/nil,
-- math.huge и ключи вида name=. Ни скобок вызова, ни других имён — значит, нет кода (циклов, функций).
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
  if rest:find("%[[%[=]") then return false end            -- длинные строки [[...]]
  if rest:find("[%(%):;#~%^%%<>]") or rest:find("%-%-") or rest:find("==") then return false end
  rest = rest:gsub("math%.huge", " "):gsub("([{,]%s*)[%a_][%w_]*(%s*=)", "%1%2")   -- ключи вида name=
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

-- безопасные значения из сети
function N.str(v, max)
  if type(v) ~= "string" and type(v) ~= "number" then return nil end
  v = tostring(v):gsub("[%c]", " ")
  max = max or 200
  if #v > max * 4 then v = v:sub(1, max * 4) end
  return v
end
function N.num(v, lo, hi)
  v = tonumber(v)
  if not v or v ~= v or v == math.huge or v == -math.huge then return nil end
  if lo and v < lo then return nil end
  if hi and v > hi then return nil end
  return v
end

-- обрезать строку UTF-8 до n символов (без разрыва буквы)
function N.cutU(s, n)
  s = tostring(s or "")
  local count, i = 0, 1
  local len = #s
  while i <= len do
    if count == n then return s:sub(1, i - 1) .. "…" end
    local c = s:byte(i)
    local step = (c >= 0xF0 and 4) or (c >= 0xE0 and 3) or (c >= 0xC0 and 2) or 1
    i = i + step
    count = count + 1
  end
  return s
end

-- 1.3.0: убрать битые UTF-8 байты (обрезанная посередине буква ломала экран ЛОГ)
function N.safeU(s)
  s = tostring(s or "")
  if not s:find("[\128-\255]") then return s end
  local out, i, len = {}, 1, #s
  while i <= len do
    local c = s:byte(i)
    local n = (c < 0x80 and 1) or (c >= 0xC2 and c < 0xE0 and 2) or (c >= 0xE0 and c < 0xF0 and 3) or (c >= 0xF0 and c < 0xF5 and 4) or 0
    local ok = n > 0 and i + n - 1 <= len
    if ok then for k = i + 1, i + n - 1 do local b = s:byte(k); if b < 0x80 or b > 0xBF then ok = false; break end end end
    if ok then out[#out + 1] = s:sub(i, i + n - 1); i = i + n else out[#out + 1] = "?"; i = i + 1 end
  end
  return table.concat(out)
end

---------------------------------------------------------------- реальное время
-- время сервера (секунды с 1970, UTC): по дате изменения файла на диске.
-- 1.3.0: сверка раз в минуту (было раз в 10 мин) и сразу после «провала» — чанк был выгружен или сервер стоял:
-- uptime компьютера тогда не идёт, а реальное время идёт, и строки журнала получали старое время.
local clockOff, clockAt = nil, -1e9
local gapO, gapU = nil, nil
function N.realNow(dir)
  local up = computer.uptime()
  local gap = false
  local okT, ot = pcall(os.time)
  if okT and type(ot) == "number" then
    -- os.time() в OpenComputers — игровое время (72 игровые секунды = 1 реальная): идёт, пока сервер работает
    if gapO and (ot - gapO) / 72 - (up - gapU) > 20 then gap = true end
    gapO, gapU = ot, up
  end
  if clockOff == nil or gap or up - clockAt > 60 then
    clockAt = up
    pcall(function()
      local fs = require("filesystem")
      local p = (dir or "/tmp") .. "/.farm_clock"
      local f = io.open(p, "w")
      if f then f:write("t"); f:close() end
      local ms = fs.lastModified(p)
      if type(ms) == "number" and ms > 1e12 then clockOff = ms / 1000 - computer.uptime() end
    end)
  end
  if clockOff then return math.floor((clockOff + up) * 10 + 0.5) / 10 end
  return nil
end
-- «дд.мм чч:мм:сс» для секунд с 1970 + сдвиг часового пояса (часы)
function N.fmtTime(t, tz, short)
  t = tonumber(t)
  if not t then return short and "--:--" or "--.-- --:--:--" end
  t = math.floor(t + (tonumber(tz) or 0) * 3600)
  local days = math.floor(t / 86400)
  local s = t - days * 86400
  local h, m, sec = math.floor(s / 3600), math.floor(s % 3600 / 60), s % 60
  if short then return string.format("%02d:%02d", h, m) end
  -- дата из числа дней (алгоритм Howard Hinnant)
  local z = days + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local mo = mp < 10 and mp + 3 or mp - 9
  return string.format("%02d.%02d %02d:%02d:%02d", d, mo, h, m, sec)
end

---------------------------------------------------------------- связь
local Net = {}
Net.__index = Net

-- modem: прокси сетевой карты; strength: дальность (блоков) для беспроводной карты
function N.new(modem, strength)
  local self = setmetatable({ modem = modem, addr = modem.address, parts = {}, mid = 0, sent = 0, bad = 0 }, Net)
  pcall(modem.open, N.PORT)
  if strength and modem.setStrength then pcall(modem.setStrength, strength) end
  self.wireless = false
  if modem.isWireless then local ok, w = pcall(modem.isWireless); self.wireless = ok and w or false end
  return self
end

function Net:close() pcall(self.modem.close, N.PORT) end

-- разбудить выключенный компьютер (робот сам задал N.WAKE через modem.setWakeMessage). to = nil — всех рядом
function Net:wake(to)
  local ok
  if to then ok = pcall(self.modem.send, to, N.PORT, N.WAKE) else ok = pcall(self.modem.broadcast, N.PORT, N.WAKE) end
  return ok
end

function Net:raw(to, ...)
  self.sent = self.sent + 1
  local ok, r
  if to then ok, r = pcall(self.modem.send, to, N.PORT, N.PROTO, ...)
  else ok, r = pcall(self.modem.broadcast, N.PORT, N.PROTO, ...) end
  return ok and r ~= false
end

-- отправить таблицу body с типом typ; to = nil — всем (broadcast)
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

-- разобрать событие (table.pack сигнала). Вернёт from, typ, body, distance — или nil.
function Net:accept(ev)
  if type(ev) ~= "table" or ev[1] ~= "modem_message" then return nil end
  if ev[2] ~= self.addr or tonumber(ev[4]) ~= N.PORT or ev[6] ~= N.PROTO then return nil end
  local from, typ = ev[3], ev[7]
  if type(from) ~= "string" or type(typ) ~= "string" or #typ > 16 then self.bad = self.bad + 1; return nil end
  local data
  if typ == "~" then
    local hdr, chunk = ev[8], ev[9]
    if type(hdr) ~= "string" or type(chunk) ~= "string" then self.bad = self.bad + 1; return nil end
    local id, i, n, rtyp = hdr:match("^([^|]+)|(%d+)|(%d+)|(.+)$")
    i, n = tonumber(i), tonumber(n)
    if not id or not i or not n or n < 1 or n > N.MAXPARTS or i < 1 or i > n or #rtyp > 16 then self.bad = self.bad + 1; return nil end
    local now = computer.uptime()
    -- старые недособранные части выбросить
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
