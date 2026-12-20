-- ae_test.lua : проверка «железа» и API МЭ перед запуском монитора.
-- ae_test        — быстрая проверка
-- ae_test full   — ещё и полный скан сети (время и память)
local DIR = "/home/ae/"
if not package.path:find(DIR, 1, true) then package.path = DIR .. "?.lua;" .. package.path end
package.loaded.ae_lib = nil
local component = require("component")
local computer = require("computer")
local L = require("ae_lib")
local args = { ... }
local okN, bad = 0, 0
local function ok(s) okN = okN + 1; print("[ OK ] " .. s) end
local function no(s) bad = bad + 1; print("[ !! ] " .. s) end
local function info(s) print("       " .. s) end

print("=== Проверка монитора МЭ v" .. L.VERSION .. " ===")
local tm = computer.totalMemory()
if tm >= 1024 * 1024 then ok("ОЗУ " .. math.floor(tm / 1024) .. " КБ") else no("ОЗУ всего " .. math.floor(tm / 1024) .. " КБ — поставь 2 планки Tier 3 / 3.5") end
local g = component.list("gpu", true)()
if g then
  local gp = component.proxy(g)
  local w, h = gp.maxResolution()
  local d = gp.getDepth()
  ;((w >= 80 and d >= 4) and ok or no)("Видеокарта: макс. " .. w .. "×" .. h .. ", цвет " .. d .. " бит" .. ((w < 80) and " — нужна Tier 2+" or ""))
else no("Нет видеокарты") end
local sc = component.list("screen", true)()
if sc then
  local kb = component.invoke(sc, "getKeyboards")
  ok("Экран " .. sc:sub(1, 8) .. (type(kb) == "table" and #kb > 0 and ", клавиатура есть" or ""))
  if not (type(kb) == "table" and #kb > 0) then no("К экрану не прикреплена клавиатура — команды не ввести (касания работают)") end
else no("Нет экрана") end

local me, err = L.newME()
if not me then
  no("МЭ: " .. tostring(err))
  info("Адаптер должен касаться МЭ-КОНТРОЛЛЕРА или ЦЕЛОГО БЛОКА МЭ-интерфейса (не тонкой панели на кабеле).")
  info("Найденные компоненты:")
  for a, t in component.list() do info("  " .. t .. " " .. a:sub(1, 8)) end
else
  ok("МЭ: " .. me.kind .. " " .. me.addr)
  local ms = {}; for k in pairs(me.m) do ms[#ms + 1] = k end; table.sort(ms)
  info("Методы: " .. table.concat(ms, ", "))
  local t0 = computer.uptime()
  local cpus, e = me:cpus()
  if cpus then
    ok("Процессоров крафта: " .. #cpus)
    for _, c in ipairs(cpus) do info(string.format("  %s  %s  сопр.%d  %s%s", c.name, L.bytes(c.storage), c.cop, c.busy and "занят" or "свободен", c.obj and "  [есть поле cpu]" or "")) end
    if #cpus == 0 then no("В сети нет ни одного процессора крафта (Crafting Storage + Crafting Unit)") end
    if cpus[1] and cpus[1].obj then ok("Расширенный API процессоров (pending/active) ЕСТЬ — причины зависаний будут точные")
    else info("Расширенного API процессоров нет (обычный OC). Причины видны для СВОИХ заказов + по рецептам-подсказкам.") end
  else no("getCpus: " .. tostring(e)) end
  local p = me:power()
  local responding = me:responding()
  local ev = L.powerEval(p, { responding = responding, alarm = { power_enabled = true, power_pct = 5 } })
  info("Энергия сырые: stored=" .. tostring(p.raw and p.raw.stored) .. " max=" .. tostring(p.raw and p.raw.max) ..
       " online=" .. tostring(p.raw and p.raw.online))
  if ev.supported then ok("Энергия: " .. L.num(p.stored, "dot") .. " / " .. L.num(p.max or 0, "dot") .. " AE, расход " .. L.num(p.use or 0, "dot") .. " AE/т")
  elseif responding then ok("Сеть отвечает, методы энергии не поддерживаются или max<=0 — ложную тревогу не поднимаем")
  else no("Энергию прочитать не удалось и сеть не ответила") end
  local n, cr = me:count({ name = "minecraft:cobblestone", damage = 0 })
  if n then ok("Булыжник в сети: " .. L.num(n, "dot") .. (cr and " (есть шаблон)" or "")) else no("getItemsInNetwork: " .. tostring(cr)) end
  info("Быстрый счёт getItemInNetwork: " .. (me:has("getItemInNetwork") and "есть" or "нет (обычный OC, считаем фильтром)"))
  local fl, fe = me:fluids()
  if fl then ok("Жидкости читаются") else info("Жидкости: " .. tostring(fe)) end
  info(string.format("Время проверки: %.1f с", computer.uptime() - t0))
  if args[1] == "full" then
    local free0 = computer.freeMemory(); t0 = computer.uptime()
    local r, se = me:scan({ top = 5 })
    if r then ok(string.format("Полный скан: %d типов, %s предметов, %.1f с, ОЗУ до скана свободно %d КБ", r.types, L.num(r.total), computer.uptime() - t0, math.floor(free0 / 1024)))
      for i, x in ipairs(r.top) do info("  " .. i .. ". " .. tostring(x.label) .. " = " .. L.num(x.size) .. "  [" .. tostring(x.name) .. ":" .. tostring(x.damage) .. "]") end
    else no("Полный скан: " .. tostring(se) .. " — на такой сети не включай scan_interval") end
  end
end
-- ---------- очки OpenPeripheral (необязательно)
do
  local H = require("ae_hud")
  local ga, gt = H.find()
  if not ga then
    info("очки не найдены (Terminal Glasses Bridge через Адаптер). Это необязательно: монитор работает и без HUD.")
    info("Если мост стоит, а тут пусто: он должен касаться Адаптера; список компонентов выше.")
  else
    ok("Мост очков: " .. gt .. " " .. ga)
    local gp = component.proxy(ga)
    local gm = {}
    for k in pairs(component.methods(ga)) do gm[#gm + 1] = k end; table.sort(gm)
    info("Методы моста: " .. table.concat(gm, ", "))
    local need = { "addText", "addBox", "sync", "clear", "getUsers" }
    for _, m in ipairs(need) do if not (gp and gp[m]) then no("у моста нет метода " .. m) end end
    local okU, us = pcall(gp.getUsers)
    local names = {}
    if okU and type(us) == "table" then for i = 1, (us.n or #us) do if type(us[i]) == "table" then names[#names + 1] = tostring(us[i].name) end end end
    info("Игроки с очками: " .. (#names > 0 and table.concat(names, ", ") or "никого (надень очки, привязанные ПКМ к мосту)"))
    -- проба: создать текст и сразу удалить
    local okT, t = pcall(gp.addText, 20, 20, "ae_test: очки работают", 0x55FF55)
    if okT and t then
      local m = {}
      for _, n in ipairs({ "setText", "setColor", "setAlpha", "setOpacity", "setScale", "setX", "setY", "setZ", "setScreenAnchor", "delete" }) do
        if rawget(t, n) ~= nil then m[#m + 1] = n end
      end
      ok("Объект Text создан; методы объекта: " .. table.concat(m, ", "))
      if gp.sync then pcall(gp.sync) end
      os.sleep(3)
      if rawget(t, "delete") then pcall(t.delete) end
      if gp.sync then pcall(gp.sync) end
      info("(текст был на очках 3 секунды и удалён)")
    else no("addText не сработал: " .. tostring(t)) end
  end
end
-- ---------- полный список методов МЭ-компонентов (пришли файл разработчику)
do
  local lines, n = {}, 0
  for addr, t in component.list() do
    if t:find("^me_") or t:find("appeng") or t:find("^ae") then
      n = n + 1
      lines[#lines + 1] = "=== " .. t .. " " .. addr
      for _, l in ipairs(L.dumpMethods(addr)) do lines[#lines + 1] = l end
    end
  end
  if n > 0 then
    print("--- ВСЕ методы МЭ-компонентов (" .. n .. " шт.) ---")
    for _, l in ipairs(lines) do print(l) end
    local f = io.open("/home/ae/ae_methods.txt", "w")
    if f then f:write(table.concat(lines, "\n"), "\n"); f:close(); info("Тот же список записан в /home/ae/ae_methods.txt (edit /home/ae/ae_methods.txt)") end
  end
end
do
  local mes = L.listME()
  info("Компонентов МЭ: " .. #mes)
  for _, m in ipairs(mes) do info("  " .. m.kind .. " " .. m.addr) end
  if component.list("modem", true)() then info("Есть сетевая карта — можно управлять роботами (экран «Роботы»)")
  else info("Сетевой карты нет — экран «Роботы» будет ждать Wireless Network Card") end
end
for _, t in ipairs({ "redstone", "beep", "internet" }) do
  if component.list(t, true)() then info("Есть необязательный компонент: " .. t) end
end
print(string.format("=== Итог: %d OK, %d проблем ===", okN, bad))
if bad == 0 then print("Можно запускать: ae") end
