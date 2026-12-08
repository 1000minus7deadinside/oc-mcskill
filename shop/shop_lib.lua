-- shop_lib.lua : общие функции ПК-шопа (OpenComputers 1.7.10, McSkill HiTech)
-- Файлы, сериализация, атомарная запись, журнал, проверка чисел, сравнение предметов, SHA-256/HMAC.
local L = {}
L.VERSION = "1.4.0"
L.DIR = _G.SHOP_DIR or "/home/shop/"

local okfs, fs = pcall(require, "filesystem")
if not okfs then fs = nil end
local okc, computer = pcall(require, "computer")
if not okc then computer = nil end

function L.uptime() return computer and computer.uptime() or os.clock() end

---------------------------------------------------------------- сериализация (только данные)
local function serv(v, out, depth)
  local t = type(v)
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then out[#out + 1] = "0"
    elseif v == math.floor(v) and math.abs(v) < 2 ^ 53 then out[#out + 1] = string.format("%d", v)
    else out[#out + 1] = string.format("%.17g", v) end
  elseif t == "string" then out[#out + 1] = string.format("%q", v):gsub("\\\n", "\\n")
  elseif t == "boolean" then out[#out + 1] = v and "true" or "false"
  elseif t == "table" then
    if depth > 20 then error("слишком глубокая таблица") end
    out[#out + 1] = "{"
    local n = #v
    for i = 1, n do serv(v[i], out, depth + 1); out[#out + 1] = "," end
    local keys = {}
    for k in pairs(v) do
      local kt = type(k)
      if not (kt == "number" and k >= 1 and k <= n and k == math.floor(k)) and (kt == "string" or kt == "number" or kt == "boolean") then
        keys[#keys + 1] = k
      end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
      out[#out + 1] = "["; serv(k, out, depth + 1); out[#out + 1] = "]="; serv(v[k], out, depth + 1); out[#out + 1] = ","
    end
    out[#out + 1] = "}"
  else out[#out + 1] = "nil" end
end
function L.ser(v) local o = {}; serv(v, o, 0); return table.concat(o) end
-- Безопасный разбор: только таблицы, строки, числа, true/false/nil. Никакого load(): кода не исполняем.
function L.unser(s)
  if type(s) ~= "string" or #s > (L.MAXSER or 16777216) then return nil, "не строка" end
  local pos, n = 1, #s
  local steps = 0
  local function ws() pos = s:find("[^ \t\r\n]", pos) or n + 1 end
  local val
  local function str()
    local q = s:sub(pos, pos); pos = pos + 1
    local out = {}
    while true do
      if pos > n then error("строка не закрыта") end
      local c = s:sub(pos, pos)
      if c == q then pos = pos + 1; break
      elseif c == "\\" then
        local e = s:sub(pos + 1, pos + 1)
        local map = { n = "\n", r = "\r", t = "\t", ["\\"] = "\\", ['"'] = '"', ["'"] = "'", ["\n"] = "\n", a = "\a", b = "\b", f = "\f", v = "\v" }
        if map[e] then out[#out + 1] = map[e]; pos = pos + 2
        elseif e:match("%d") then
          local d = s:match("^%d%d?%d?", pos + 1); local code = tonumber(d)
          if code > 255 then error("плохой код") end
          out[#out + 1] = string.char(code); pos = pos + 1 + #d
        else error("плохой escape") end
      else
        local j = s:find("[\\" .. q .. "]", pos) or n + 1
        out[#out + 1] = s:sub(pos, j - 1); pos = j
      end
    end
    return table.concat(out)
  end
  function val(depth)
    if depth > 25 then error("глубоко") end
    steps = steps + 1; if steps % 2000 == 0 then L.yield() end
    ws()
    local c = s:sub(pos, pos)
    if c == "{" then
      pos = pos + 1
      local t, i = {}, 1
      while true do
        ws()
        if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
        if s:sub(pos, pos) == "[" then
          pos = pos + 1
          local k = val(depth + 1); ws()
          if s:sub(pos, pos) ~= "]" then error("ожидалось ]") end
          pos = pos + 1; ws()
          if s:sub(pos, pos) ~= "=" then error("ожидалось =") end
          pos = pos + 1
          local v = val(depth + 1)
          if k == nil then error("nil ключ") end
          t[k] = v
        else
          t[i] = val(depth + 1); i = i + 1
        end
        ws()
        local d = s:sub(pos, pos)
        if d == "," or d == ";" then pos = pos + 1 elseif d ~= "}" then error("ожидалось , или }") end
      end
    elseif c == '"' or c == "'" then return str()
    elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif s:sub(pos, pos + 2) == "nil" then pos = pos + 3; return nil
    else
      local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
      if not num or num == "" or num == "-" then error("неожиданный символ на позиции " .. pos) end
      pos = pos + #num
      local v = tonumber(num); if not v then error("плохое число") end
      return v
    end
  end
  local ok, v = pcall(val, 0)
  if not ok then return nil, v end
  ws()
  if pos <= n then return nil, "лишний текст" end
  return v
end

---------------------------------------------------------------- файлы
local function rawRead(p)
  local f = io.open(p, "r"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end
local function exists(p) if fs then return fs.exists(p) end local f = io.open(p, "r"); if f then f:close(); return true end return false end
L.exists = exists
function L.mkdir(p) if fs and not fs.exists(p) then fs.makeDirectory(p) end end
-- атомарная запись: пишем .tmp, потом меняем местами. При сбое посередине читаем .tmp.
function L.writeAtomic(path, data)
  local tmp = path .. ".tmp"
  local f, err = io.open(tmp, "w")
  if not f then return false, err end
  local ok, werr = f:write(data)
  f:close()
  if not ok then return false, werr end
  local back = rawRead(tmp)
  if back ~= data then return false, "проверка записи не прошла (диск полон?)" end
  if fs then
    if fs.exists(path) then fs.remove(path) end
    if not fs.rename(tmp, path) then return false, "rename не удался" end
  else
    os.remove(path); local r, e = os.rename(tmp, path); if not r then return false, e end
  end
  return true
end
function L.save(path, tbl) return L.writeAtomic(path, L.ser(tbl)) end
function L.load(path, default)
  for _, p in ipairs({ path, path .. ".tmp" }) do
    local s = rawRead(p)
    if s and s ~= "" then
      local v = L.unser(s)
      if type(v) == "table" then return v end
    end
  end
  return default
end


function L.checksum(s)
  s = s or ""
  local a, b = 1, 0
  for i = 1, #s do
    a = (a + s:byte(i)) % 65521
    b = (b + a) % 65521
  end
  return string.format("%08x", a + b * 65521)
end
function L.faultPoint(tag)
  if L.fault then return L.fault(tag) end
end
function L.writeChecked(path, data)
  L.faultPoint("before_write")
  local payload = "SHOP1\n" .. L.checksum(data) .. "\n" .. data
  local ok, err = L.writeAtomic(path, payload)
  L.faultPoint("after_write")
  return ok, err
end
function L.readChecked(path)
  local s = rawRead(path)
  if not s or s == "" then return nil, "нет файла" end
  if s:sub(1, 6) ~= "SHOP1\n" then return nil, "нет подписи", s end
  local hex, rest = s:match("^SHOP1\n(%x+)\n(.*)$")
  if not hex then return nil, "плохой заголовок" end
  if L.checksum(rest) ~= hex:lower() then return nil, "контрольная сумма не совпала" end
  return rest
end
function L.appendChecked(path, data)
  data = tostring(data or ""):gsub("\n", " ")
  L.faultPoint("before_append")
  local line = L.checksum(data) .. " " .. data .. "\n"
  local f, err = io.open(path, "a")
  if not f then return false, err end
  local ok, werr = f:write(line)
  if f.flush then pcall(f.flush, f) end
  f:close()
  L.faultPoint("after_append")
  return ok and true or false, werr
end

---------------------------------------------------------------- журнал (лог) с ротацией
L.logPath = L.DIR .. "shop.log"
L.logHook = nil
function L.log(...)
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  local line = string.format("[%s %.0f] %s", os.date and os.date("%d.%m %H:%M") or "", L.uptime(), table.concat(parts, " "))
  if L.logHook then pcall(L.logHook, line) end
  local f = io.open(L.logPath, "a")
  if f then f:write(line, "\n"); local sz = f:seek("end"); f:close()
    if sz and sz > 60000 then
      if fs then if fs.exists(L.logPath .. ".old") then fs.remove(L.logPath .. ".old") end fs.rename(L.logPath, L.logPath .. ".old")
      else os.remove(L.logPath .. ".old"); os.rename(L.logPath, L.logPath .. ".old") end
    end
  end
end
function L.tail(n)
  local s = rawRead(L.logPath) or ""
  local lines = {}
  for line in s:gmatch("[^\n]+") do lines[#lines + 1] = line; if #lines > n then table.remove(lines, 1) end end
  return lines
end

---------------------------------------------------------------- числа: только целые, без NaN/минусов/переполнения
L.MAXN = 1000000000000 -- 10^12
function L.int(v, lo, hi)
  v = tonumber(v)
  if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return nil end
  if v ~= math.floor(v) then return nil end
  lo = lo or 0; hi = hi or L.MAXN
  if v < lo or v > hi then return nil end
  return v
end
function L.ceilDiv(a, b) return math.floor((a + b - 1) / b) end
function L.fmt(n)
  n = tonumber(n) or 0
  local s = string.format("%d", math.floor(n))
  local neg = s:sub(1, 1) == "-"; if neg then s = s:sub(2) end
  s = s:reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")
  return (neg and "-" or "") .. s
end

---------------------------------------------------------------- предметы
-- Приводим стак из OpenPeripheral (id/dmg/qty/nbt_hash) или OC (name/damage/size/hasTag) к одному виду.
function L.norm(s)
  if type(s) ~= "table" and type(s) ~= "userdata" then return nil end
  if type(s.basic) == "function" then
    local ok, b = pcall(s.basic); if ok and type(b) == "table" then s = b end
  end
  local id = s.id or s.name
  if type(id) ~= "string" or id == "" then return nil end
  local dmg = tonumber(s.dmg or s.damage) or 0
  local qty = tonumber(s.qty or s.size) or 0
  local nbt = s.nbt_hash
  if type(nbt) ~= "string" or nbt == "" then nbt = nil end
  local tag = (nbt ~= nil) or s.hasTag == true
  return { id = id, dmg = dmg, qty = qty, max = tonumber(s.max_size or s.maxSize) or 64,
           label = s.display_name or s.label or id, nbt = nbt, tag = tag }
end
function L.key(fp) return fp.id .. "@" .. tostring(fp.dmg) .. (fp.nbt and ("#" .. fp.nbt) or "") end
-- Строгое сравнение: id + damage + NBT. Переименованные/зачарованные/битые предметы не проходят.
function L.same(st, fp)
  if not st or not fp then return false end
  if st.id ~= fp.id or st.dmg ~= fp.dmg then return false end
  if fp.nbt then
    if st.nbt ~= fp.nbt then return false end
  else
    if st.tag or st.nbt then return false end
  end
  if fp.strictLabel and fp.label and st.label ~= fp.label then return false end
  return true
end
function L.fingerprint(fp)
  local f = { id = fp.id, dmg = fp.dmg }
  if fp.nbt then f.nbt_hash = fp.nbt end
  return f
end

---------------------------------------------------------------- SHA-256 / HMAC (чистый Lua, 5.2 bit32 или 5.3)
local band, bxor, bnot, rshift, rrot
if bit32 then
  band, bxor, bnot, rshift, rrot = bit32.band, bit32.bxor, bit32.bnot, bit32.rshift, bit32.rrotate
else
  local f = load([[local M=0xFFFFFFFF
  return function(a,b) return (a&b)&M end, function(a,b) return (a~b)&M end, function(a) return (~a)&M end,
    function(a,n) return (a&M)>>n end, function(a,n) a=a&M; return ((a>>n)|(a<<(32-n)))&M end]])
  band, bxor, bnot, rshift, rrot = f()
end
local K = {
0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,
0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,
0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,
0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2 }
local M32 = 4294967296
local function be32(n) return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) end
function L.sha256(msg)
  local ml = #msg
  msg = msg .. "\128" .. string.rep("\0", (55 - ml) % 64) .. be32(math.floor(ml / 536870912)) .. be32((ml * 8) % M32)
  local h0, h1, h2, h3, h4, h5, h6, h7 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  local w = {}
  for c = 1, #msg, 64 do
    for i = 0, 15 do
      local a, b, cc, d = msg:byte(c + i * 4, c + i * 4 + 3)
      w[i] = ((a * 256 + b) * 256 + cc) * 256 + d
    end
    for i = 16, 63 do
      local x, y = w[i - 15], w[i - 2]
      local s0 = bxor(bxor(rrot(x, 7), rrot(x, 18)), rshift(x, 3))
      local s1 = bxor(bxor(rrot(y, 17), rrot(y, 19)), rshift(y, 10))
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % M32
    end
    local a, b, cc, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
    for i = 0, 63 do
      local S1 = bxor(bxor(rrot(e, 6), rrot(e, 11)), rrot(e, 25))
      local ch = bxor(band(e, f), band(bnot(e), g))
      local t1 = (h + S1 + ch + K[i + 1] + w[i]) % M32
      local S0 = bxor(bxor(rrot(a, 2), rrot(a, 13)), rrot(a, 22))
      local maj = bxor(bxor(band(a, b), band(a, cc)), band(b, cc))
      local t2 = (S0 + maj) % M32
      h, g, f, e, d, cc, b, a = g, f, e, (d + t1) % M32, cc, b, a, (t1 + t2) % M32
    end
    h0, h1, h2, h3 = (h0 + a) % M32, (h1 + b) % M32, (h2 + cc) % M32, (h3 + d) % M32
    h4, h5, h6, h7 = (h4 + e) % M32, (h5 + f) % M32, (h6 + g) % M32, (h7 + h) % M32
    if c % 4096 == 1 then L.yield() end
  end
  return be32(h0) .. be32(h1) .. be32(h2) .. be32(h3) .. be32(h4) .. be32(h5) .. be32(h6) .. be32(h7)
end
function L.hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
function L.hmac(key, msg)
  if #key > 64 then key = L.sha256(key) end
  key = key .. string.rep("\0", 64 - #key)
  local ip = key:gsub(".", function(c) return string.char(bxor(c:byte(), 0x36)) end)
  local op = key:gsub(".", function(c) return string.char(bxor(c:byte(), 0x5c)) end)
  return L.hex(L.sha256(op .. L.sha256(ip .. msg)))
end
function L.eq(a, b) -- сравнение без раннего выхода
  if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then return false end
  local d = 0
  for i = 1, #a do d = d + (a:byte(i) == b:byte(i) and 0 or 1) end
  return d == 0
end


---------------------------------------------------------------- ники и поиск (кириллица, без учёта регистра)
function L.lower(s)
  s = tostring(s or "")
  local ok, u = pcall(require, "unicode")
  if ok and u and u.lower then
    local ok2, r = pcall(u.lower, s)
    if ok2 and type(r) == "string" then s = r end
  else
    s = s:lower()
  end
  -- запасной перевод А-Я Ё, если unicode.lower не сработал (чистый Lua)
  s = s:gsub("\208[\144-\175]", function(c)
    local b = c:byte(2)
    if b >= 144 and b <= 159 then return string.char(208, b + 32) end
    if b >= 160 and b <= 175 then return string.char(209, b - 32) end
    return c
  end)
  s = s:gsub("\208\129", "\209\145")
  return s
end
function L.nickOk(n) return type(n) == "string" and #n >= 1 and #n <= 32 and n:match("^[%w_]+$") ~= nil end
function L.nickKey(n) return L.nickOk(n) and L.lower(n) or nil end
-- оценка совпадения: 3 точное, 2 с начала слова, 1 подстрока, nil нет
function L.searchScore(hay, q)
  if type(hay) ~= "string" then return nil end
  if not q or q == "" then return 1 end
  if hay == q then return 3 end
  if hay:sub(1, #q) == q then return 2 end
  local i, sub = 1, false
  while true do
    local f = hay:find(q, i, true)
    if not f then break end
    local prev = f > 1 and hay:sub(f - 1, f - 1) or ""
    if prev == "" or prev == " " or prev == "-" or prev == "_" or prev == "." or prev == "/" then return 2 end
    sub = true
    i = f + 1
  end
  return sub and 1 or nil
end
-- индексы list, сначала совпадения с начала слова, потом подстрока. getLow(item,i)->уже lower строка
function L.searchFilter(list, q, getLow)
  q = L.lower(q or "")
  local head, rest = {}, {}
  if type(list) ~= "table" then return head end
  for i = 1, #list do
    if i % 250 == 0 then L.yield() end
    local s = getLow and getLow(list[i], i) or L.lower(tostring(list[i]))
    local sc = L.searchScore(s, q)
    if sc and sc >= 2 then head[#head + 1] = i
    elseif sc then rest[#rest + 1] = i end
  end
  for i = 1, #rest do head[#head + 1] = rest[i] end
  return head
end
function L.stamp()
  local real = (os.date and os.date("%d.%m.%Y %H:%M:%S")) or ""
  return real, L.uptime()
end
function L.uchr(n)
  n = tonumber(n) or 0
  if n < 1 or n > 0x10FFFF then return "" end
  if n < 128 then return string.char(n) end
  local ok, u = pcall(require, "unicode")
  if ok and u and u.char then
    local ok2, r = pcall(u.char, n)
    if ok2 and type(r) == "string" then return r end
  end
  if n < 0x800 then return string.char(0xC0 + math.floor(n / 64), 0x80 + n % 64) end
  if n < 0x10000 then return string.char(0xE0 + math.floor(n / 4096), 0x80 + math.floor(n / 64) % 64, 0x80 + n % 64) end
  return ""
end

---------------------------------------------------------------- диски / RAID (самый вместительный доступный том)
function L.volumes()
  local out = {}
  local okc, component = pcall(require, "component")
  local okf, fs = pcall(require, "filesystem")
  local tmp, boot
  if computer then tmp, boot = computer.tmpAddress and computer.tmpAddress(), computer.getBootAddress and computer.getBootAddress() end
  local mounts = {}
  if okf and fs and fs.mounts then
    for proxy, path in fs.mounts() do
      if type(proxy) == "table" and proxy.address then mounts[proxy.address] = path end
    end
  end
  if okc and component and component.list then
    for addr in component.list("filesystem", true) do
      local p = component.proxy(addr)
      if p then
        local ro = p.isReadOnly and select(2, pcall(p.isReadOnly))
        if ro == true then ro = true else ro = (type(ro) == "boolean") and ro or false end
        local tot = p.spaceTotal and select(2, pcall(p.spaceTotal)) or 0
        local used = p.spaceUsed and select(2, pcall(p.spaceUsed)) or 0
        if type(tot) ~= "number" then tot = 0 end
        if type(used) ~= "number" then used = 0 end
        local label = ""
        if p.getLabel then label = select(2, pcall(p.getLabel)) or "" end
        local path = mounts[addr] or (addr == boot and "/") or nil
        out[#out + 1] = { addr = addr, total = tot, used = used, free = math.max(0, tot - used), ro = ro == true,
          label = tostring(label or ""), path = path, tmp = addr == tmp, boot = addr == boot }
      end
    end
  end
  if #out == 0 then
    -- тесты / нет component: считаем каталог данных
    out[1] = { addr = "local", total = 16 * 1024 * 1024, used = 0, free = 16 * 1024 * 1024, ro = false, label = "home", path = L.DIR, tmp = false, boot = true }
  end
  return out
end
function L.bestFS(minTotal)
  minTotal = minTotal or 600 * 1024 -- дискеты (~512 КБ) как основное хранилище не берём
  local best
  for _, v in ipairs(L.volumes()) do
    if not v.ro and not v.tmp and v.total >= minTotal then
      if not best or v.free > best.free or (v.free == best.free and v.total > best.total) then best = v end
    end
  end
  if not best then
    for _, v in ipairs(L.volumes()) do
      if not v.ro and not v.tmp then if not best or v.free > best.free then best = v end end
    end
  end
  return best
end
function L.mountPath(vol)
  if not vol then return L.DIR end
  if type(vol.path) == "string" and vol.path ~= "" then
    if vol.path == "/" then return L.DIR end
    local p = vol.path
    if p:sub(-1) ~= "/" then p = p .. "/" end
    return p .. "shop-logs/"
  end
  return L.DIR .. "logs/"
end

---------------------------------------------------------------- прочее
-- Ничего не делает: os.sleep(0) в OpenOS съедает события (касания, ответы сети). Все циклы шопа короткие.
function L.yield() if _G.SHOP_YIELD then _G.SHOP_YIELD() end end
-- структурированное событие журнала (главный ПК / лог-ПК). По умолчанию ничего не делает.
L.emit = function(...) end
local cnt = 0
function L.newId()
  cnt = cnt + 1
  return string.format("%x%x%04x", math.floor(L.uptime() * 1000) % 0xFFFFFF, math.random(0, 0xFFFFFF), cnt % 0xFFFF)
end
function L.randCode(n)
  local a = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
  local t = {}
  for i = 1, n do local k = math.random(1, #a); t[i] = a:sub(k, k) end
  return table.concat(t)
end
function L.copy(t)
  if type(t) ~= "table" then return t end
  local r = {}; for k, v in pairs(t) do r[k] = L.copy(v) end; return r
end
return L
