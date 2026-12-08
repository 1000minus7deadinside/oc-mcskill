-- shop_net.lua : связь между ПК шопа по внутриигровой сети (сетевая карта / кабель / ретранслятор).
-- Каждое сообщение подписано HMAC-SHA256 общим кодом сети, имеет номер (seq) и адресата.
-- Повтор старого сообщения, чужой адрес, неверная подпись — молча отбрасываются.
local L = require("shop_lib")
local N = {}; N.__index = N
N.PROTO = "OCSHOP1"

-- o: { modem=proxy, port=number, secret=string, peers=function(addr)->bool, statePath=string, pull=function(timeout)->event... }
function N.new(o)
  local self = setmetatable({ modem = o.modem, port = o.port or 4711, secret = o.secret or "", peers = o.peers,
    statePath = o.statePath or (L.DIR .. "net.db"), pull = o.pull, pending = {}, rate = {}, dropped = 0, onDrop = o.onDrop, onEvent = o.onEvent }, N)
  self.addr = self.modem.address
  local st = L.load(self.statePath, {}) or {}
  self.seq = (L.int(st.seq, 0) or 0) + 1000       -- после перезагрузки номер всегда больше прежнего
  self.last = type(st.last) == "table" and st.last or {}
  self:saveState()
  if self.modem.open then pcall(self.modem.open, self.port) end
  return self
end
function N:saveState() L.save(self.statePath, { seq = self.seq, last = self.last }) end
function N:close() if self.modem.close then pcall(self.modem.close, self.port) end end
function N:drop(from, why)
  self.dropped = (self.dropped or 0) + 1
  if self.onDrop and why ~= "повтор" then pcall(self.onDrop, from, why) end
  return nil, why
end

function N:pack(to, t, body, re)
  self.seq = self.seq + 1
  if self.seq % 50 == 0 then self:saveState() end
  local id = L.newId()
  local payload = L.ser({ t = t, b = body, s = self.seq, id = id, re = re, to = to })
  if #payload > 7600 then return nil, "сообщение слишком большое" end
  return payload, L.hmac(self.secret, payload), id
end
function N:send(to, t, body, re)
  local payload, mac, id = self:pack(to, t, body, re)
  if not payload then return nil, mac end
  local ok, err = pcall(self.modem.send, to, self.port, N.PROTO, payload, mac)
  if not ok then return nil, err end
  return id
end
function N:broadcast(t, body)
  local payload, mac, id = self:pack("*", t, body)
  if not payload then return nil, mac end
  pcall(self.modem.broadcast, self.port, N.PROTO, payload, mac)
  return id
end

-- разбор события modem_message: (name, localAddr, from, port, distance, proto, payload, mac)
function N:accept(ev)
  if ev[1] ~= "modem_message" or ev[2] ~= self.addr or ev[4] ~= self.port then return nil end
  local from, proto, payload, mac = ev[3], ev[6], ev[7], ev[8]
  if proto ~= N.PROTO or type(payload) ~= "string" or type(mac) ~= "string" or type(from) ~= "string" then return nil, "чужой протокол" end
  if #payload > 7800 then return nil, "длинное" end
  -- ограничение частоты: не больше 30 сообщений в секунду от одного адреса
  local now = L.uptime()
  local r = self.rate[from]
  if not r or now - r.t >= 1 then r = { t = now, n = 0 }; self.rate[from] = r end
  r.n = r.n + 1
  if r.n > 30 then return self:drop(from, "флуд") end
  if not L.eq(L.hmac(self.secret, payload), mac) then return self:drop(from, "неверная подпись") end
  local m = L.unser(payload)
  if type(m) ~= "table" or type(m.t) ~= "string" or type(m.s) ~= "number" then return nil, "плохое сообщение" end
  if m.to ~= self.addr and m.to ~= "*" then return nil, "не мне" end
  if self.peers and not self.peers(from, m.t) then return self:drop(from, "неизвестный адрес") end
  local last = self.last[from] or 0
  if m.s <= last then return self:drop(from, "повтор") end
  self.last[from] = m.s
  self:saveState()
  m.from = from
  return m
end

-- запрос с ответом. Тот же body (с тем же tx) можно безопасно слать несколько раз.
function N:request(to, t, body, timeout, tries)
  timeout = timeout or 3; tries = tries or 3
  local ids = {}
  for _ = 1, tries do
    local id, err = self:send(to, t, body)
    if not id then return nil, err end
    ids[id] = true
    local deadline = L.uptime() + timeout
    while L.uptime() < deadline do
      local ev = table.pack(self.pull(deadline - L.uptime()))
      if ev[1] == "modem_message" then
        local m = self:accept(ev)
        if m then
          if m.re and ids[m.re] and m.from == to then return m.b end
          if not m.re then self.pending[#self.pending + 1] = m end   -- чужой запрос — обработаем позже
        end
      elseif ev[1] ~= nil and ev[1] ~= "key_up" then
        -- касания и клавиши, пока ждём ответ, не теряем: отдадим программе после ответа
        if self.onEvent then pcall(self.onEvent, ev) end
        if #self.pending < 100 then self.pending[#self.pending + 1] = { ev = ev } end
      end
    end
  end
  return nil, "нет ответа"
end
function N:reply(m, body) return self:send(m.from, m.t .. "_r", body, m.id) end
-- ответ на широковещательный запрос (adm ищет МЭ): тоже по адресу отправителя
return N
