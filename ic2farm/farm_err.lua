-- farm_err.lua : ic2farm — ЖУРНАЛ ОШИБОК (робот и ПК). Отдельно от обычного журнала, хранит последние записи.
-- Каждая запись: время, где (файл:строка), что случилось и «чья вина» (вердикт):
--   prog  — «программа»: ошибка в наших файлах (Lua: attempt to ..., bad argument ...)
--   lag   — «сервер/лаг»: деталь робота не ответила, а со 2-3-й попытки ответила; «index out of bounds» без повтора;
--           геоанализатор вернул пустой ответ; долгая работа без паузы (сервер тормозит)
--   hw    — «железо»: нет детали, мало памяти, диск полон, нет энергии
--   field — «поле»: что-то на поле/в сундуках мешает (нет сундука, блок на клетке)
--   net   — «связь»: робот долго не отвечал ПК
-- OpenComputers 1.7.10, Lua 5.2.
local E = {}
E.VERSION = "1.1.0"
E.KEEP = 100          -- сколько записей хранить (старые удаляются)
E.RU = { prog = "программа", lag = "сервер/лаг", hw = "железо", field = "поле", net = "связь", other = "другое" }

local function low(s) return tostring(s or ""):lower() end
local function has(s, list) for _, w in ipairs(list) do if s:find(w, 1, true) then return w end end end

local HW = {
  { "not enough memory", "мало памяти", "Поставьте в робота больше памяти (2 планки 2 уровня или лучше)." },
  { "out of memory", "мало памяти", "Поставьте в робота больше памяти (2 планки 2 уровня или лучше)." },
  { "not enough space", "диск полон", "Освободите диск робота или поставьте диск больше." },
  { "no space", "диск полон", "Освободите диск робота или поставьте диск больше." },
  { "disk full", "диск полон", "Освободите диск робота или поставьте диск больше." },
  { "no such component", "нет детали", "Проверьте, что в роботе стоят все улучшения (геоанализатор, контроллер инвентаря, сетевая карта)." },
  { "no primary", "нет детали", "Проверьте, что в роботе стоят все улучшения (геоанализатор, контроллер инвентаря, сетевая карта)." },
  { "not enough energy", "нет энергии", "Проверьте зарядку: под роботом дома зарядное устройство, к нему подведена энергия и редстоун-сигнал." },
  { "out of energy", "нет энергии", "Проверьте зарядку: под роботом дома зарядное устройство, к нему подведена энергия и редстоун-сигнал." },
}
local LAG = { "index out of bounds", "timeout", "timed out", "too long without yielding", "не ответил", "нет ответа",
  "not loaded", "chunk", "hiccup" }
local PROG = { "attempt to ", "bad argument", "stack overflow", "expected near", "unexpected symbol", "invalid ", "table index is nil" }

-- место ошибки: «файл.lua:строка» в наших файлах. Сначала само сообщение (Lua пишет его туда),
-- потом трассировка — первая строка не из пульта/журнала (там лишь перехват вызова детали).
function E.place(msg, tb)
  local m = tostring(msg or "")
  local p = m:match("([%w_%-/]+%.lua):(%d+):")
  if p then
    local f, n = m:match("([%w_%-/]+%.lua):(%d+):")
    return (f:gsub("^.*/home/farm/", ""):gsub("^/", "")) .. ":" .. n
  end
  local first
  for f, n in tostring(tb or ""):gmatch("([%w_%-/]+%.lua):(%d+):") do
    local short = f:gsub("^.*/home/farm/", ""):gsub("^/", "")
    if not short:find("farm_err%.lua$") then
      first = first or (short .. ":" .. n)
      if not short:find("farm_robot%.lua$") and not short:find("boot%.lua$") then return short .. ":" .. n end
    end
  end
  return first
end

-- вердикт: key, понятный текст «что делать»
-- o.recovered = деталь ответила после повтора; o.repeats = сколько раз уже было то же самое (за час)
function E.classify(msg, tb, o)
  o = o or {}
  local m = low(msg)
  if o.v then return o.v, o.fix end
  local h
  for _, x in ipairs(HW) do if m:find(x[1], 1, true) then h = x end end
  if h then return "hw", h[3], h[2] end
  if o.recovered then return "lag", "Ничего: робот сам повторил и продолжил. Если таких записей много — сервер тормозит (лаги, перезагрузка чанков)." end
  local lag = has(m, LAG)
  local prog = has(m, PROG)
  if lag and not prog then
    if (o.repeats or 0) >= 3 then
      return "prog", "Одна и та же ошибка повторяется — пришлите журнал ошибок разработчику (кнопка ЖУРНАЛ ОШИБОК)."
    end
    return "lag", "Скорее всего сервер тормозит или чанк перезагружался. Робот сам перезапустит работу."
  end
  if prog then return "prog", "Это ошибка в программе. Робот перезапустится сам; пришлите журнал ошибок (файл:строка) разработчику." end
  return "other", "Робот перезапустится сам. Если повторяется — нажмите ТЕСТ ОШИБОК."
end

-- новая запись. J = { l = {...}, seq = n }
function E.add(J, e, now)
  J.l = J.l or {}
  J.seq = (tonumber(J.seq) or 0)
  local last = J.l[#J.l]
  if last and last.m == e.m and last.at == e.at and last.v == e.v and (tonumber(now) or 0) - (tonumber(last.t) or 0) < 3600 then
    last.n = (last.n or 1) + 1
    last.t = now
    J.seq = J.seq + 1
    last.id = J.seq
    return last, false
  end
  J.seq = J.seq + 1
  e.id = J.seq
  e.t = now
  e.n = e.n or 1
  J.l[#J.l + 1] = e
  E.trim(J)
  return e, true
end
function E.trim(J, keep)
  keep = keep or E.KEEP
  while #J.l > keep do table.remove(J.l, 1) end
end
-- сколько раз была эта же ошибка (то же место и текст) за последний час
function E.repeats(J, m, at, now)
  local n = 0
  for _, e in ipairs(J.l or {}) do
    if e.m == m and e.at == at and (tonumber(now) or 0) - (tonumber(e.t) or 0) < 3600 then n = n + (e.n or 1) end
  end
  return n
end

-- слить записи с робота в копию на ПК (по номеру записи робота)
function E.merge(J, list)
  J.l = J.l or {}
  local byId = {}
  for i, e in ipairs(J.l) do if e.id then byId[e.id] = i end end
  local added = 0
  for _, e in ipairs(list or {}) do
    if type(e) == "table" and tonumber(e.id) then
      local i = byId[tonumber(e.id)]
      if i then J.l[i] = e
      else
        -- запись с тем же текстом/местом, которая выросла (n+1) — заменить старую
        local repl
        for k = #J.l, math.max(1, #J.l - 5), -1 do
          local x = J.l[k]
          if x.m == e.m and x.at == e.at and x.v == e.v and (tonumber(e.n) or 1) >= (tonumber(x.n) or 1) and (tonumber(x.id) or 0) < tonumber(e.id) then repl = k; break end
        end
        if repl then J.l[repl] = e else J.l[#J.l + 1] = e; added = added + 1 end
      end
    end
  end
  table.sort(J.l, function(a, b) return (tonumber(a.id) or 0) < (tonumber(b.id) or 0) end)
  J.seq = math.max(tonumber(J.seq) or 0, J.l[#J.l] and tonumber(J.l[#J.l].id) or 0)
  E.trim(J)
  return added
end

-- сводка за период: счёт по вердиктам, самое частое место ошибки программы
function E.summary(J, since)
  local s = { n = 0, by = {}, progAt = nil, progN = 0, lagN = 0, lagWhat = {} }
  local progBy = {}
  for _, e in ipairs(J.l or {}) do
    if (tonumber(e.t) or 0) >= (since or 0) then
      local n = tonumber(e.n) or 1
      s.n = s.n + n
      s.by[e.v or "other"] = (s.by[e.v or "other"] or 0) + n
      if e.v == "prog" and e.at then progBy[e.at] = (progBy[e.at] or 0) + n end
      if e.v == "lag" then s.lagN = s.lagN + n end
    end
  end
  for at, n in pairs(progBy) do if n > s.progN then s.progAt, s.progN = at, n end end
  return s
end

-- одна строка-итог «ТЕСТА ОШИБОК».
-- r = { geoN, geoFail, icFail, chests = {missing...}, sideMissing, diskKB, memKB, energy, charger, net = {ok, ms}, move = ok|nil|false, moveWhy }
function E.verdict(r, sum)
  sum = sum or { by = {} }
  local hw = {}
  if r.memKB and r.memKB < 24 then hw[#hw + 1] = "мало памяти (свободно " .. r.memKB .. " КБ)" end
  if r.diskKB and r.diskKB < 32 then hw[#hw + 1] = "диск почти полон (свободно " .. r.diskKB .. " КБ)" end
  if r.energy and r.energy < 15 then hw[#hw + 1] = "мало энергии (" .. r.energy .. "%)" .. (r.charger == false and ", под домом нет зарядки" or "") end
  if r.noGeo then hw[#hw + 1] = "нет геоанализатора" end
  if r.noIC then hw[#hw + 1] = "нет контроллера инвентаря" end
  if r.chests and #r.chests > 0 then hw[#hw + 1] = "нет сундука " .. table.concat(r.chests, ", ") end
  if r.move == false then hw[#hw + 1] = "робот не может пролететь вдоль сундуков (" .. tostring(r.moveWhy or "?") .. ")" end
  local geoBad = (r.geoFail or 0) > 0
  local icBad = (r.icFail or 0) > 0
  if (sum.progN or 0) > 0 and sum.progAt then
    return "prog", "Ошибка в программе: " .. sum.progAt .. " (" .. sum.progN .. " раз)"
  end
  if #hw > 0 then return "hw", "Железо: " .. table.concat(hw, "; ") end
  if geoBad then return "lag", "Виноват сервер: геоанализатор не ответил " .. r.geoFail .. " раз из " .. tostring(r.geoN or "?") end
  if icBad then return "lag", "Виноват сервер: контроллер инвентаря не ответил " .. r.icFail .. " раз из " .. tostring(r.icN or "?") end
  if r.net and r.net.ok == false then return "net", "Связь: ПК не ответил роботу — робот далеко от ПК или у ПК выключен пульт" end
  if (sum.lagN or 0) >= 3 then return "lag", "Виноват сервер: за сутки " .. sum.lagN .. " сбоев «деталь не ответила» (сейчас всё отвечает)" end
  if r.sideMissing then return "field", "Всё работает, но нет сундука 5 «Побочные семена» — побочные семена идут в сундук 4" end
  return "ok", "Всё в порядке"
end

-- файл журнала
function E.load(path, readTable)
  local t = readTable(path)
  if type(t) ~= "table" or type(t.l) ~= "table" then t = { l = {}, seq = 0 } end
  return t
end

return E
