-- farm_pc.lua : ic2farm — ПРОГРАММА ПК (OpenComputers 1.7.10, OpenOS, Lua 5.2). Версия 1.3.0
-- Пульт роботов IC2: режимы (3x3 вывод семян / 3x3 улучшение 31/31/1 / 9x9 вывод семян), культура,
-- инструкция «Подготовьте поле» со схемой, проверка поля роботом, журнал, план, «Намутилось», обновление по сети.
-- Запуск: farm          — пульт с кнопками (касание экрана). Обычно запускается сам при включении ПК.
--         farm owner    — сбросить владельца (следующий, кто коснётся экрана, станет владельцем)
-- Нужно: экран и видеокарта 2 или 3 уровня, клавиатура, беспроводная сетевая карта; для обновлений — интернет-карта.
local args = { ... }
local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local unicode = require("unicode")

local DIR = "/home/farm"
local REPO = "https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/ic2farm/"
local function mod(name, optional)
  local fn, err = loadfile(DIR .. "/" .. name .. ".lua")
  if not fn then fn, err = loadfile(name .. ".lua") end
  if not fn then
    if optional then return nil end
    error("нет " .. name .. ".lua: " .. tostring(err), 0)
  end
  local ok, r = pcall(fn)
  if not ok then
    if optional then return nil end
    error(name .. ".lua: " .. tostring(r), 0)
  end
  return r
end
local N = mod("farm_net")
local U = mod("farm_ui")
local E = mod("farm_err", true)        -- журнал ошибок (1.1.0)
local Core = mod("farm_core")(N, E)
local Tips = mod("farm_tips")
local FF = mod("farm_field")
local UPD = mod("farm_update", true)
local D = mod("crops_data", true)
local PL = mod("auto_plan", true)     -- план цепочек (режимы «вывод семян»)
local VERSION = N.VERSION
local function myManifest() return UPD and UPD.readManifest(DIR) or nil end
local MYV = (myManifest() or {}).v or VERSION
local needsUpdate     -- (ниже, в части «ОБНОВЛЕНИЕ»)

if not fs.exists(DIR) then fs.makeDirectory(DIR) end

---------------------------------------------------------------- команды без экрана
if args[1] == "owner" then
  local core = Core.new({ dir = DIR })
  core.cfg.owner = nil
  core.cfg.co = {}
  core:save(true)
  print("Владелец сброшен. Запусти farm — кто первым коснётся экрана, станет владельцем.")
  return
end
if args[1] == "help" or args[1] == "-h" then
  print("farm        — пульт роботов (касание экрана)")
  print("farm owner  — сбросить владельца ПК (и всех совладельцев)")
  return
end

if not component.isAvailable("gpu") or not component.isAvailable("screen") then
  print("Нужны видеокарта и экран.")
  return
end
local gpu = component.gpu
do
  local mw, mh = gpu.maxResolution()
  if (mw or 0) < 80 or (mh or 0) < 25 then
    print("Нужны экран И видеокарта 2 или 3 уровня (80x25). Сейчас максимум " .. tostring(mw) .. "x" .. tostring(mh) .. ".")
    return
  end
end

---------------------------------------------------------------- ядро и сеть
local core = Core.new({ dir = DIR })
local net
if component.isAvailable("modem") then
  net = N.new(component.modem, core.cfg.range)
  core.net = net
end

local oldW, oldH = gpu.getResolution()
local ui = U.new(gpu, 80, 25)
local C = U.C
local COL = { bg = C.bg, head = C.head, text = C.text, dim = C.dim, ok = C.ok, bad = C.bad, warn = C.warn, btn = C.btn,
  btn2 = C.btn2, sel = C.sel, yel = C.yel, grn = C.grn, black = 0x000000,
  cellP = 0x2E6B2E, cellX = 0x24508A, cellE = 0x3A3A3A, cellF = 0x8B1A1A, cellG = 0x6A3D9A }

local function now() return computer.uptime() end
local function sname(id)
  if not id then return "—" end
  if D and D.ru then
    local ok, s = pcall(D.ru, id)
    if ok and s then return (tostring(s):gsub(" %(.*%)$", "")) end
  end
  return tostring(id)
end
local function gtxt(g, sep)
  if type(g) ~= "table" or g.gr == nil then return "?" end
  sep = sep or " / "
  return tostring(g.gr) .. sep .. tostring(g.ga) .. sep .. tostring(g.re)
end
local function modeT(rec)
  local m = rec and rec.mode and FF.MODES[rec.mode]
  return m and m.title or "режим не выбран"
end
local function phaseText(kind, ph)
  if ph == nil then return "—" end
  if kind == "max" then
    return ({ [1] = "фаза 1: урожай до 31, рост до 23", [2] = "фаза 2: рост 24→31 (быстрый круг)", finish = "снимает поле",
      done = "готово" })[ph] or tostring(ph)
  end
  return ({ prep = "проверка поля", discover = "открытие вида", stat = "прокачка генов", top = "прокачка (сбор топ-семян)",
    finish = "сбор поля", wait = "ждёт вещи", done = "готово" })[ph] or tostring(ph)
end
local function int(v) return math.floor(tonumber(v) or 0) end
local function mins(sec)
  sec = math.floor(sec or 0)
  if sec < 60 then return sec .. " с" end
  if sec < 3600 then return math.floor(sec / 60) .. " мин" end
  return string.format("%.1f ч", sec / 3600)
end
local function sameNick(a, b)
  if type(a) ~= "string" or type(b) ~= "string" then return false end
  return a == b or unicode.lower(a) == unicode.lower(b)
end
local function isRunning(st) return st.s == "run" or st.s == "stopping" end
local function waitsField(st) return isRunning(st) and type(st.vf) == "table" and st.vf.ok == false end

-- состояние робота: текст, цвет фона кнопки, цвет текста
local function robotState(addr)
  local rt = core:rtOf(addr)
  local st = rt.st or {}
  if not core:online(addr) then
    local s = core:silence(addr)
    return "НЕТ СВЯЗИ" .. (s and (" " .. mins(s)) or ""), COL.btn2, COL.yel
  end
  local tg = st.tg and sname(st.tg) or nil
  local s = st.s
  if s == "manual" then return "Остановлен вручную (консоль #)", COL.bad, COL.text end
  if s == "test" then return "Идёт ТЕСТ ОШИБОК " .. tostring(st.tp or 0) .. "%", COL.sel, COL.text end
  if st.pz or s == "pause" then return "На паузе" .. (tg and (": " .. tg) or ""), COL.warn, COL.black end
  local al = core:alarmOf(addr)
  if al then return "ТРЕВОГА: " .. al, COL.bad, COL.text end
  if waitsField(st) then return "Ждёт поле: " .. tostring(type(st.vp) == "table" and st.vp[1] or "поле не готово"), COL.warn, COL.black end
  if s == "run" and st.need then return "Ждёт: " .. tostring(st.need), COL.bad, COL.text end
  if s == "run" then return "Работает" .. (tg and (": " .. tg) or ""), COL.ok, COL.text end
  if s == "stopping" then return "Остановится после обхода" .. (tg and (": " .. tg) or ""), COL.warn, COL.black end
  if s == "restart" then return "СБОЙ! Перезапуск через " .. tostring(st.ra or "?") .. " с", COL.bad, COL.text end
  if s == "done" then return "СЕМЕЧКО ГОТОВО" .. (tg and (": " .. tg) or ""), COL.sel, COL.text end
  return "Ждёт команды" .. (st.note and (" (" .. st.note .. ")") or ""), COL.btn, COL.text
end

-- большая метка: В РАБОТЕ / ОШИБКА / ЖДЁТ ПОЛЕ / ОСТАНОВЛЕН / НЕТ СВЯЗИ / ОБНОВЛЯЕТСЯ / ГОТОВО / НЕТ РЕЖИМА
local GRAY = 0x808080
local function statusLabel(addr)
  local st = core:rtOf(addr).st or {}
  local up = core.upd[addr]
  if up and up.state ~= "done" and up.state ~= "fail" then return "ОБНОВЛЯЕТСЯ", COL.sel, COL.text, up.msg end
  local al = core:alarmOf(addr)
  if not core:online(addr) then
    if al then return "ТРЕВОГА", COL.bad, COL.text, al end
    return "НЕТ СВЯЗИ", GRAY, COL.black, nil
  end
  if st.s == "manual" then return "ОСТАНОВЛЕН ВРУЧНУЮ", COL.bad, COL.text, "в консоли # — кнопка «ВКЛЮЧИТЬ ПРОГРАММУ»" end
  if st.s == "test" then return "ТЕСТ", COL.sel, COL.text, "ТЕСТ ОШИБОК " .. tostring(st.tp or 0) .. "%: " .. tostring(st.tx or "") end
  if st.pz or st.s == "pause" then return "ПАУЗА", COL.warn, COL.black, "нажмите «ПРОДОЛЖИТЬ»" end
  if al then return "ТРЕВОГА", COL.bad, COL.text, al end
  if st.s == "restart" then return "ОШИБКА", COL.bad, COL.text, "сбой программы, перезапуск через " .. tostring(st.ra or "?") .. " с" end
  if waitsField(st) then return "ЖДЁТ ПОЛЕ", COL.warn, COL.black, tostring(type(st.vp) == "table" and st.vp[1] or "поле не готово") end
  if st.bad and isRunning(st) then return "ОШИБКА", COL.bad, COL.text, st.bad end
  if isRunning(st) then return "В РАБОТЕ", COL.ok, COL.text, nil end
  if st.s == "done" then return "ГОТОВО", COL.sel, COL.text, "семена в сундуке 2" end
  if not st.md then return "НЕТ РЕЖИМА", COL.btn2, COL.text, "выберите режим и культуру" end
  return "ОСТАНОВЛЕН", COL.warn, COL.black, nil
end

-- чего не хватает в железе робота (по его отчёту)
local function capWarn(rec, st)
  local c = type(st.cap) == "table" and st.cap or (rec.info and rec.info.cap) or nil
  if type(c) ~= "table" then return nil end
  if c.geo == false then return "Нет Геоанализатора — робот не видит растения. Вставьте в слот улучшения.", true end
  if c.ic == false then return "Нет улучшения «Контроллер инвентаря» — робот не может брать из сундуков.", true end
  local inv = tonumber(c.inv) or 0
  if inv > 0 and inv < 16 then return "Нет улучшения «Инвентарь» — роботу некуда класть семена.", true end
  if c.wl == false then return "Сетевая карта не беспроводная — нужна Wireless Network Card.", true end
  local md = rec.mode
  if md and md ~= "max3" and inv > 0 and inv < 32 then return "Лучше 2 улучшения «Инвентарь» (32 слота) — сейчас " .. inv .. ".", false end
  local mem = tonumber(c.mem) or 0
  if mem > 0 and mem < (md == "max3" and 380 or 760) then return "Мало памяти (" .. mem .. " КБ): поставьте 2 планки памяти 2 уровня или лучше.", false end
  local disk = tonumber(c.disk)
  if disk and disk < 400 then return "Мало места на диске робота (" .. disk .. " КБ) — для обновлений нужен диск 2 уровня.", false end
  return nil
end

---------------------------------------------------------------- экраны
local stack = {}
local viewer = nil      -- кто последним коснулся экрана (кнопки владельцев видит только главный владелец)
local dirty = true
local toast = nil
local running = true
local function top() return stack[#stack] end
local function push(s) stack[#stack + 1] = s; if s.open then s:open() end; dirty = true end
local function pop() if #stack > 1 then stack[#stack] = nil end; dirty = true end
local function replace(s) stack[#stack] = s; if s.open then s:open() end; dirty = true end
local function say(msg, color, secs) toast = { text = msg, color = color or COL.btn, untilT = now() + (secs or 4) }; dirty = true end

local function drawToast()
  if toast and now() < toast.untilT then
    local y = ui.h - 4
    ui:fill(1, y, ui.w, 1, toast.color)
    ui:text(2, y, ui:cut(toast.text, ui.w - 2), (toast.color == COL.warn or toast.color == COL.grn) and COL.black or COL.text, toast.color)
  end
end
local function header(title)
  local co = #(core:coOwners() or {})
  ui:clear(title, core:owner() and ("владелец: " .. core:owner() .. (co > 0 and (" +" .. co) or "")) or nil)
end
-- кнопка-строка: текст слева
local function rowBtn(id, x, y, w, h, left, right, bg, fg)
  ui:fill(x, y, w, h, bg)
  local my = y + math.floor((h - 1) / 2)
  local rw = right and unicode.len(right) or 0
  ui:text(x + 2, my, ui:cut(left, w - 4 - (rw > 0 and rw + 2 or 0)), fg or COL.text, bg)
  if right then ui:text(x + w - rw - 2, my, right, fg or COL.text, bg) end
  ui.hits[#ui.hits + 1] = { id = id, x = x, y = y, w = w, h = h }
end

local S = {}   -- конструкторы экранов

-- подтверждение
function S.confirm(title, text, yesLabel, yesColor, onYes)
  return {
    draw = function()
      header(title)
      ui:para(4, 4, ui.w - 8, text, COL.text, 12)
      ui:btn("yes", 6, 17, 32, 3, yesLabel, yesColor or COL.ok)
      ui:btn("no", 42, 17, 32, 3, "ОТМЕНА", COL.btn2)
    end,
    touch = function(self, id)
      if id == "yes" then pop(); onYes() elseif id == "no" then pop() end
    end,
  }
end

-- первый запуск: кто коснётся — владелец
function S.claim()
  return {
    claim = true,
    draw = function()
      ui:clear("ic2farm — ПУЛЬТ РОБОТОВ IC2  v" .. MYV)
      ui:fill(6, 7, ui.w - 10, 7, COL.sel)
      ui:center(9, "ВЛАДЕЛЕЦ,", COL.yel, COL.sel)
      ui:center(11, "КОСНИТЕСЬ ЭКРАНА", COL.yel, COL.sel)
      ui:para(6, 16, ui.w - 12, "Кто коснётся экрана первым, станет владельцем этого ПК. Потом пультом сможет управлять только он.", COL.text)
    end,
  }
end

function S.main()
  return {
    live = true,
    draw = function()
      header("ic2farm — ПУЛЬТ РОБОТОВ IC2  v" .. MYV)
      local on, all = core:countOnline()
      local nAl = 0
      for _, a in ipairs(core.cfg.order) do if core:alarmOf(a) then nAl = nAl + 1 end end
      ui:btn("robots", 11, 3, 58, 5, "РОБОТЫ   (на связи " .. on .. " из " .. all .. ")" .. (nAl > 0 and ("   ТРЕВОГА: " .. nAl) or ""), nAl > 0 and COL.bad or COL.btn)
      local nUp = 0
      for _, a in ipairs(core.cfg.order) do if needsUpdate(a) then nUp = nUp + 1 end end
      ui:btn("update", 11, 9, 58, 3, "ОБНОВЛЕНИЕ" .. (nUp > 0 and ("   (роботов со старой версией: " .. nUp .. ")") or ""), nUp > 0 and COL.warn or COL.btn2)
      local y = 13
      if core:isMain(viewer) then
        -- только главный владелец (последнее касание — его)
        ui:btn("addco", 11, y, 28, 3, "ДОБАВИТЬ ВЛАДЕЛЬЦА", COL.ok)
        ui:btn("coList", 41, y, 28, 3, "УБРАТЬ ДОСТУП", COL.btn2)
        y = y + 4
      end
      ui:btn("exit", 11, y, 58, 3, "ВЫХОД", COL.bad)
      local py = y + 4
      if core.diskErr or core.diskLow then
        ui:para(4, py, ui.w - 8, core.diskErr and "ДИСК ПК ПОЛОН — журналы не записываются! Удалите лишнее с диска ПК." or
          ("Диск ПК почти полон (свободно " .. tostring(core.freeKBv or "?") .. " КБ) — журналы сокращены."), COL.bad, 2)
      elseif not net then
        ui:para(4, py, ui.w - 8, "В ПК НЕТ СЕТЕВОЙ КАРТЫ! Вставьте беспроводную сетевую карту (Wireless Network Card) и перезапустите: farm", COL.bad)
      elseif not net.wireless then
        ui:para(4, py, ui.w - 8, "Сетевая карта не беспроводная. Нужна беспроводная (Wireless Network Card), иначе роботы не услышат ПК.", COL.warn)
      else
        ui:para(4, py, ui.w - 8, "Новый робот появится сам: установите на него ic2farm (install_ic2farm.lua) и задайте имя.", COL.dim)
      end
      if not core:isMain(viewer) and core:owner() then
        ui:para(4, ui.h - 2, ui.w - 8, "Главный владелец: коснись экрана — появятся кнопки «Добавить владельца» и «Убрать доступ».", COL.dim, 2)
      end
    end,
    touch = function(self, id)
      if id == "robots" then push(S.list())
      elseif id == "update" then push(S.update())
      elseif id == "addco" or id == "coList" then
        if not core:isMain(viewer) then say("Это может только главный владелец: " .. tostring(core:owner()), COL.bad, 4); dirty = true; return end
        if id == "addco" then push(S.addCo()) else push(S.coList()) end
      elseif id == "exit" then
        push(S.confirm("Выход", "Выйти из пульта в OpenOS?\n\nРоботы продолжат работать сами. Журналы пока не будут записываться на ПК — роботы сохранят строки у себя и передадут, когда пульт снова запустится.", "ВЫЙТИ", COL.bad, function() running = false end))
      end
    end,
  }
end

-- добавить совладельца: следующий ДРУГОЙ игрок, который коснётся экрана
function S.addCo()
  local s = { claimCo = true, auto = 1, at = now() }
  local WAIT = 120
  function s.draw()
    header("ДОБАВИТЬ ВЛАДЕЛЬЦА")
    ui:fill(6, 4, ui.w - 10, 7, COL.sel)
    ui:center(6, "НОВЫЙ ВЛАДЕЛЕЦ,", COL.yel, COL.sel)
    ui:center(8, "КОСНИТЕСЬ ЭКРАНА", COL.yel, COL.sel)
    ui:para(6, 12, ui.w - 12, "Пусть игрок, которого добавляешь, коснётся экрана. Он сможет управлять роботами, но не сможет добавлять владельцев.\n\nОсталось: " .. math.max(0, math.floor(WAIT - (now() - s.at))) .. " с.", COL.text)
    ui:btn("cancel", 6, ui.h - 3, ui.w - 10, 3, "ОТМЕНА", COL.btn2)
  end
  function s.tick() if now() - s.at > WAIT then pop(); say("Никто не коснулся — владелец не добавлен.", COL.warn, 5) end end
  function s.touch(self, id) if id == "cancel" then pop() end end
  function s.other(self, who)
    if core:isCo(who) then pop(); say(who .. " уже владелец.", COL.warn, 5); return end
    local ok, err = core:addCo(who)
    pop()
    if ok then say("Новый владелец: " .. who .. ". Он может управлять роботами.", COL.ok, 6)
    else say("Не вышло: " .. tostring(err), COL.bad, 5) end
  end
  return s
end

-- убрать доступ совладельцу (только главный владелец)
function S.coList()
  local s = { mainOnly = true, live = true }
  function s.draw()
    header("УБРАТЬ ДОСТУП")
    local co = core:coOwners()
    if #co == 0 then
      ui:para(4, 4, ui.w - 8, "Других владельцев нет. Добавить: главное меню → «ДОБАВИТЬ ВЛАДЕЛЬЦА».", COL.text)
    else
      ui:text(4, 3, "Коснись имени, чтобы убрать доступ к пульту:", COL.yel)
      for i = 1, math.min(#co, 5) do
        rowBtn("co:" .. i, 2, 5 + (i - 1) * 4, ui.w - 2, 3, co[i], "УБРАТЬ", COL.btn, COL.text)
      end
      if #co > 5 then ui:text(4, ui.h - 4, "… и ещё " .. (#co - 5) .. " (убери первых, остальные поднимутся)", COL.dim) end
    end
    ui:bar({ { "back", "НАЗАД", COL.btn2 } })
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id and id:sub(1, 3) == "co:" then
      local name = core:coOwners()[tonumber(id:sub(4)) or 0]
      if name then
        push(S.confirm("Убрать доступ: " .. name, "Игрок " .. name .. " больше не сможет управлять роботами с этого ПК.", "УБРАТЬ", COL.bad,
          function() core:removeCo(name); say("Доступ убран: " .. name, COL.ok, 5) end))
      end
    end
  end
  return s
end

function S.list()
  local s = { live = true, page = 1 }
  local PER = 5
  function s.draw()
    header("РОБОТЫ")
    local list = core:list()
    local pages = math.max(1, math.ceil(#list / PER))
    if s.page > pages then s.page = pages end
    if #list == 0 then
      ui:para(4, 5, ui.w - 8, "Роботов пока нет.\n\nУстановите ic2farm на робота (install_ic2farm.lua) — он спросит имя и сам появится в этом списке.\n\nВ роботе и в ПК должна стоять беспроводная сетевая карта.", COL.text)
    end
    for i = (s.page - 1) * PER + 1, math.min(#list, s.page * PER) do
      local r = list[i]
      local y = 3 + (i - (s.page - 1) * PER - 1) * 4
      local txt = robotState(r.addr)
      local lab, lbg, lfg, why = statusLabel(r.addr)
      local LW = 20
      local rw = ui.w - 2 - LW
      local rbg = core:alarmOf(r.addr) and COL.bad or COL.btn    -- тревога: строка красная
      ui:fill(2, y, rw, 3, rbg)
      ui:text(4, y, ui:cut((r.online and "● " or "○ ") .. r.rec.name .. "   [" .. modeT(r.rec) .. "]", rw - 4), COL.yel, rbg)
      ui:text(4, y + 1, ui:cut(txt, rw - 4), COL.text, rbg)
      if why then ui:text(4, y + 2, ui:cut("!! " .. why, rw - 4), COL.yel, rbg) end
      ui:fill(2 + rw, y, LW, 3, lbg)
      ui:text(2 + rw + math.floor((LW - unicode.len(lab)) / 2), y + 1, lab, lfg, lbg)
      ui.hits[#ui.hits + 1] = { id = "r:" .. r.addr, x = 2, y = y, w = ui.w - 2, h = 3 }
    end
    local bar = { { "back", "НАЗАД", COL.btn2 } }
    if pages > 1 then
      bar[#bar + 1] = { "prev", "◄ ПРЕД", COL.btn }
      bar[#bar + 1] = { "next", "СЛЕД ► (" .. s.page .. "/" .. pages .. ")", COL.btn }
    end
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "prev" then s.page = math.max(1, s.page - 1); dirty = true
    elseif id == "next" then s.page = s.page + 1; local n = math.max(1, math.ceil(#core:list() / PER)); if s.page > n then s.page = 1 end; dirty = true
    elseif id and id:sub(1, 2) == "r:" then
      local a = id:sub(3)
      if core:rec(a) then push(S.robot(a)) end
    end
  end
  return s
end

local function sendCmd(addr, op, body, okMsg, after)
  if not net then say("В ПК нет сетевой карты.", COL.bad); return end
  if not core:online(addr) then say("Робот не на связи — команда не отправлена.", COL.bad, 5); return end
  say("Отправляю команду роботу...", COL.btn, 15)
  core:cmd(addr, op, body, function(ok, msg)
    say((ok and "" or "НЕ ВЫШЛО: ") .. tostring(msg ~= "" and msg or okMsg or "готово"), ok and COL.ok or COL.bad, 6)
    if after then after(ok) end
  end)
end

local function autoPlanLines(add, tg, pl, stock, info, curStep, prepDone, skipN)
  if not (PL and D) then
    add("На ПК нет файла auto_plan.lua — переустанови пульт на ПК (install_crops_net.lua), тогда здесь будет план.", COL.warn)
    return true
  end
  local opt = { fieldN = tonumber(info.N) or 9, skipN = skipN }
  if not pl then
    local ok, r = pcall(PL.plan, D, tg, stock or {}, opt)
    pl = ok and r or { ok = false, err = tostring(r) }
  end
  if not pl.ok then add("Этот робот не может вывести: " .. tostring(pl.err), COL.bad); return false end
  local say = PL.sayChain(D, pl)
  if say then add(say, COL.grn) end
  for _, l in ipairs(PL.stepLines(D, pl, curStep)) do add(l, (l:sub(1, 3) == "►") and COL.yel or COL.text) end
  add(string.format("Всего: ≈%.0f ч (оценка: шаги + прокачка генов%s).", PL.totalHours(pl, prepDone), prepDone and "" or " + подготовка поля"), COL.yel)
  add("")
  add("ПОЛОЖИ В СУНДУК 1 «Всё для робота»:", COL.yel)
  local okO, opts = pcall(PL.optionLines, D, tg, stock or {}, opt)
  if okO and type(opts) == "table" then for _, l in ipairs(opts) do add("  " .. l, COL.grn) end end
  local okM, mats = pcall(PL.materials, D, tg, pl, opt)
  if okM and type(mats) == "table" then for _, m in ipairs(mats) do add("  • " .. tostring(m.t)) end end
  return true
end

-- вывести строки страницами; возвращает число страниц
local function drawPaged(s, lines, y0, y1)
  local rowsAll = {}
  for _, l in ipairs(lines) do
    for _, w in ipairs(ui:wrap(l[1], ui.w - 6)) do rowsAll[#rowsAll + 1] = { w, l[2] } end
  end
  local per = math.max(1, y1 - y0 + 1)
  local pages = math.max(1, math.ceil(#rowsAll / per))
  if s.page > pages then s.page = pages end
  if s.page < 1 then s.page = 1 end
  local y = y0
  for i = (s.page - 1) * per + 1, math.min(#rowsAll, s.page * per) do
    ui:text(4, y, rowsAll[i][1], rowsAll[i][2]); y = y + 1
  end
  return pages
end

function S.robot(addr)
  local s = { live = true, auto = 2, addr = addr }
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local st = rt.st or {}
    header(rec.name .. "   [" .. modeT(rec) .. "]")
    local txt, bg, fg = robotState(addr)
    if not core:online(addr) then
      ui:fill(2, 3, ui.w - 2, 4, COL.bad)
      ui:text(4, 3, ui:cut("НЕТ СВЯЗИ" .. (core:silence(addr) and (" — уже " .. mins(core:silence(addr))) or "") .. " (чанк не загружен?)", ui.w - 6), COL.yel, COL.btn2)
      ui:text(4, 5, ui:cut("Разрядился, выключен, далеко или нет беспроводной карты.", ui.w - 6), COL.text, COL.bad)
      if st.tg then ui:text(4, 6, ui:cut("Последнее: " .. sname(st.tg) .. ", " .. phaseText(rec.kind, st.ph), ui.w - 6), COL.text, COL.bad) end
    else
      local lab, lbg, lfg, why = statusLabel(addr)
      local LW = math.max(14, unicode.len(lab) + 2)
      ui:fill(2, 3, LW, 1, lbg)
      ui:text(2 + math.floor((LW - unicode.len(lab)) / 2), 3, lab, lfg, lbg)
      ui:fill(2 + LW, 3, ui.w - 1 - LW, 1, bg)
      ui:text(4 + LW, 3, ui:cut(why or txt, ui.w - 6 - LW), fg, bg)
      local l2 = st.tg and ("Культура: " .. sname(st.tg) .. "   " .. phaseText(rec.kind, st.ph)) or "Культура не выбрана — нажмите «РЕЖИМ И ЗАПУСК»."
      if rec.kind == "auto" and st.tg and (tonumber(st.nst) or 0) > 0 then
        l2 = l2 .. "   шаг " .. tostring(st.step) .. "/" .. tostring(st.nst) .. ": " .. sname(st.sid)
      end
      ui:text(4, 4, ui:cut(l2, ui.w - 6), COL.text)
      local l3 = "Лучшее: " .. gtxt(st.best) .. "     Энергия: " .. tostring(st.en or "?") .. "%"
      if st.cnt and st.cnt.stick then l3 = l3 .. "     Палки: " .. tostring(st.cnt.stick) end
      if st.mv and st.mv ~= MYV then l3 = l3 .. "     версия " .. tostring(st.mv) .. " (на ПК " .. MYV .. ")" end
      ui:text(4, 5, ui:cut(l3, ui.w - 6), COL.text)
      local cw, hard = capWarn(rec, st)
      if waitsField(st) then ui:text(4, 6, ui:cut("ПОЛЕ: " .. tostring(st.vp and st.vp[1] or "не готово") .. " → кнопка ПРОВЕРКА ПОЛЯ", ui.w - 6), COL.yel)
      elseif cw then ui:text(4, 6, ui:cut("!! " .. cw, ui.w - 6), hard and COL.bad or COL.yel)
      elseif type(st.w) == "table" and st.w[1] then ui:text(4, 6, ui:cut("!! " .. st.w[1], ui.w - 6), COL.bad)
      elseif st.err then ui:text(4, 6, ui:cut("Сбой: " .. st.err, ui.w - 6), COL.bad)
      elseif st.ur then ui:text(4, 6, ui:cut("Обновление: " .. st.ur, ui.w - 6), COL.dim)
      elseif st.last then ui:text(4, 6, ui:cut(st.last, ui.w - 6), COL.dim) end
    end
    local disc = rec.mode ~= "max3"
    local bw = math.floor((ui.w - 5) / 4)
    local function b(id, col, row, label, color) ui:btn(id, 2 + (col - 1) * (bw + 1), 8 + (row - 1) * 3, bw, 2, label, color) end
    local manual = st.s == "manual"
    local nProb = #core:problems(addr)
    b("start", 1, 1, "РЕЖИМ И ЗАПУСК", COL.ok)
    b("stop", 2, 1, "СТОП", COL.warn)
    b("status", 3, 1, "СТАТУС", COL.btn)
    b("field", 4, 1, "ПОЛЕ", COL.btn)
    b("log", 1, 2, "ЛОГ", COL.btn)
    b("tips", 2, 2, "СОВЕТЫ", COL.btn)
    b("prep", 3, 2, "ПОДГОТОВКА ПОЛЯ", COL.btn)
    b("check", 4, 2, "ПРОВЕРКА ПОЛЯ", waitsField(st) and COL.warn or COL.btn)
    if disc then
      b("plan", 1, 3, "ПЛАН", COL.btn)
      b("mut", 2, 3, "НАМУТИЛОСЬ", COL.sel)
      b("side", 3, 3, "ПОБОЧНЫЕ СЕМЕНА", COL.sel)
    end
    if st.pz then b("resume", 4, 3, "ПРОДОЛЖИТЬ", COL.ok) else b("pause", 4, 3, "ПАУЗА", COL.warn) end
    b("probs", 1, 4, "СОСТОЯНИЕ" .. (nProb > 0 and (" (" .. nProb .. ")") or ""), nProb > 0 and COL.bad or COL.btn)
    b("test", 2, 4, "ТЕСТ ОШИБОК", COL.btn)
    b("errs", 3, 4, "ЖУРНАЛ ОШИБОК", COL.btn)
    if manual then b("unman", 4, 4, "ВКЛЮЧИТЬ", COL.ok) end
    ui:btn("rename", 2, 20, bw, 3, "ПЕРЕИМЕНОВАТЬ", COL.btn2)
    ui:btn("del", 3 + bw, 20, bw, 3, "УДАЛИТЬ", COL.btn2)
    ui:btn("back", 4 + 2 * bw, 20, ui.w - 3 - 2 * bw, 3, "НАЗАД", COL.sel)
  end
  function s.touch(self, id)
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local st = core:rtOf(addr).st or {}
    if id == "back" then pop()
    elseif id == "start" then push(S.mode(addr))
    elseif id == "stop" then push(S.stop(addr))
    elseif id == "status" then push(S.status(addr))
    elseif id == "field" then push(S.field(addr))
    elseif id == "log" then push(S.log(addr))
    elseif id == "tips" then push(S.tips(addr))
    elseif id == "plan" then push(S.plan(addr))
    elseif id == "mut" then push(S.mut(addr))
    elseif id == "check" then push(S.fieldCheck(addr))
    elseif id == "side" then push(S.side(addr))
    elseif id == "pause" then sendCmd(addr, "pause", {}, "Пауза: робот встанет на ближайшем безопасном шаге.")
    elseif id == "resume" then sendCmd(addr, "resume", {}, "Робот продолжает работу.")
    elseif id == "probs" then push(S.problems(addr))
    elseif id == "test" then push(S.selftest(addr))
    elseif id == "errs" then push(S.errs(addr))
    elseif id == "unman" then sendCmd(addr, "unmanual", {}, "Робот перезагружается и включает программу.")
    elseif id == "prep" then
      if rec.mode and st.tg then push(S.prep(addr, rec.mode, st.tg, true))
      else say("Сначала выберите режим и культуру: «РЕЖИМ И ЗАПУСК».", COL.warn, 5) end
    elseif id == "rename" then push(S.rename(addr))
    elseif id == "del" then
      push(S.confirm("Удалить «" .. rec.name .. "»?",
        "Робот «" .. rec.name .. "» и его журнал на ПК будут удалены из списка.\n\nЕсли робот включён, он через несколько секунд снова появится в списке (с новым журналом). Чтобы убрать насовсем — выключите робота.",
        "УДАЛИТЬ", COL.bad, function() core:remove(addr); pop(); say("Робот удалён из списка.", COL.ok) end))
    end
  end
  return s
end

-- выбор режима
function S.mode(addr)
  local s = { live = true }
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local st = core:rtOf(addr).st or {}
    header("РЕЖИМ: " .. rec.name)
    local y = 3
    if st.md and st.tg and st.ph ~= nil and st.ph ~= "done" and st.s ~= "done" and not isRunning(st) then
      ui:btn("cont", 2, y, ui.w - 2, 3, "ПРОДОЛЖИТЬ: " .. modeT(rec) .. " — " .. sname(st.tg), COL.ok)
      y = y + 4
    end
    ui:text(3, y, "Выберите режим (дальше — культура и подготовка поля):", COL.yel)
    y = y + 1
    for _, id in ipairs(FF.ORDER) do
      local m = FF.MODES[id]
      ui:btn("m:" .. id, 2, y, 30, 3, m.btn, (st.md == id) and COL.sel or COL.btn)
      ui:para(34, y, ui.w - 35, m.about, COL.text, 3)
      y = y + 4
    end
    ui:bar({ { "back", "НАЗАД", COL.btn2 } })
  end
  function s.touch(self, id)
    local st = core:rtOf(addr).st or {}
    if id == "back" then pop()
    elseif id == "cont" then
      sendCmd(addr, "start", {}, "Робот продолжает.", function(ok) if ok then pop() end end)
    elseif id and id:sub(1, 2) == "m:" then
      local md = id:sub(3)
      if isRunning(st) and st.md ~= md then say("Робот сейчас работает. Сначала СТОП, потом новый режим.", COL.bad, 5); return end
      push(S.crop(addr, md))
    end
  end
  return s
end

-- выбор культуры для режима
function S.crop(addr, md)
  local s = { page = 1, live = true }
  local PER = 10
  local m = FF.MODES[md]
  local list = {}
  for _, id in ipairs((D and D.order) or {}) do
    if not (m.engine == "auto" and PL and PL.UNSUPPORTED and PL.UNSUPPORTED[id]) and id ~= "weed" then list[#list + 1] = id end
  end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local st = core:rtOf(addr).st or {}
    header(m.title .. ": КУЛЬТУРА")
    local pages = math.max(1, math.ceil(#list / PER))
    if s.page > pages then s.page = pages end
    if not D then
      ui:para(3, 3, ui.w - 6, "На ПК нет списка культур (crops_data.lua). Переустановите: install_ic2farm.lua", COL.bad)
    else
      ui:para(3, 3, ui.w - 6, m.engine == "max" and "Какую культуру улучшать до 31/31/1? (нужны 1–5 её семян)"
        or "Что выводим? Робот сам построит цепочку от простых семян. [руда] — руда под пашней.", COL.text, 2)
    end
    local cw = math.floor((ui.w - 3) / 2)
    for i = (s.page - 1) * PER + 1, math.min(#list, s.page * PER) do
      local k = i - (s.page - 1) * PER - 1
      local col, row = math.floor(k / 5), k % 5
      local id = list[i]
      local sp = D.species[id] or {}
      local label = string.format("%2d. %s%s", i, sname(id), sp.ore and " [руда]" or "")
      rowBtn("sp:" .. id, 2 + col * (cw + 1), 6 + row * 3, cw, 2, label, nil, (st.tg == id and st.md == md) and COL.sel or COL.btn)
    end
    ui:bar({ { "back", "НАЗАД", COL.btn2 }, { "prev", "◄ ПРЕД", COL.btn }, { "next", "СЛЕД ►  " .. s.page .. "/" .. pages, COL.btn } })
  end
  function s.touch(self, id)
    local pages = math.max(1, math.ceil(#list / PER))
    if id == "back" then pop()
    elseif id == "prev" then s.page = s.page - 1; if s.page < 1 then s.page = pages end; dirty = true
    elseif id == "next" then s.page = s.page + 1; if s.page > pages then s.page = 1 end; dirty = true
    elseif id and id:sub(1, 3) == "sp:" then push(S.prep(addr, md, id:sub(4))) end
  end
  return s
end

local function lineColor(c)
  return ({ head = COL.yel, text = COL.text, warn = COL.warn, ok = COL.grn, dim = COL.dim })[c] or COL.text
end

-- «ПОДГОТОВЬТЕ ПОЛЕ»: точная инструкция + кнопка схемы + запуск (робот сначала проверит поле)
function S.prep(addr, md, target, infoOnly)
  local s = { page = 1, live = true }
  local m = FF.MODES[md]
  local function build()
    local st = core:rtOf(addr).st or {}
    local plan
    if m.engine == "auto" and PL and D then
      local ok, r = pcall(PL.plan, D, target, type(st.stk) == "table" and st.stk or {}, { fieldN = m.N, skipN = (m.N >= 9) and 1 or 0 })
      if ok then plan = r end
    end
    local lines = {}
    local function add(t, c) lines[#lines + 1] = { t, c or COL.text } end
    add("РЕЖИМ: " .. m.title .. "    КУЛЬТУРА: " .. sname(target), COL.grn)
    if plan and not plan.ok then add("Этот режим не может вывести культуру: " .. tostring(plan.err), COL.bad) end
    if plan and plan.ok then
      local say2 = PL.sayChain(D, plan)
      if say2 then add(say2, COL.grn) end
      for _, l in ipairs(PL.stepLines(D, plan)) do add("  " .. l) end
      add(string.format("Всего: ≈%.0f ч (оценка).", PL.totalHours(plan, true)), COL.dim)
    end
    add("ПОДГОТОВЬТЕ ПОЛЕ:", COL.yel)
    for _, l in ipairs(FF.instructions(md, { D = D, PL = PL, target = target, plan = plan })) do add(l.t, lineColor(l.c)) end
    return lines, plan
  end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local st = core:rtOf(addr).st or {}
    header("ПОДГОТОВЬТЕ ПОЛЕ — " .. m.title)
    local lines, plan = build()
    local pages = drawPaged(s, lines, 2, ui.h - 8)
    ui:btn("scheme", 2, ui.h - 6, ui.w - 2, 2, "ПОКАЗАТЬ СХЕМУ ПОЛЯ", COL.sel)
    local bar = {}
    s.canGo = not infoOnly and core:online(addr) and not isRunning(st) and not (plan and not plan.ok)
    if not infoOnly then bar[#bar + 1] = { "go", s.canGo and "ГОТОВО — ПУСК" or "ПУСК (нельзя)", s.canGo and COL.ok or COL.btn2 } end
    bar[#bar + 1] = { "prev", "◄", COL.btn }
    bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn }
    bar[#bar + 1] = { "back", "НАЗАД", COL.btn2 }
    ui:bar(bar)
    s.pages = pages
  end
  function s.touch(self, id)
    local st = core:rtOf(addr).st or {}
    if id == "back" then pop()
    elseif id == "prev" then s.page = (s.page > 1) and s.page - 1 or (s.pages or 1); dirty = true
    elseif id == "next" then s.page = (s.page < (s.pages or 1)) and s.page + 1 or 1; dirty = true
    elseif id == "scheme" then push(S.scheme(addr, md, target))
    elseif id == "go" then
      if not core:online(addr) then say("Робот не на связи.", COL.bad, 5)
      elseif isRunning(st) then say("Робот сейчас работает. Сначала СТОП.", COL.bad, 5)
      elseif not s.canGo then say("Этот режим не может вывести эту культуру.", COL.bad, 5)
      else
        sendCmd(addr, "start", { target = target, mode = md }, "Робот проверит поле и начнёт.", function(ok)
          if ok then
            while #stack > 1 and not top().isRobot do pop() end
            say("Запуск: робот сначала проверит поле (несколько минут).", COL.ok, 8)
          end
        end)
      end
    end
  end
  function s.key(self, ch, code)
    if code == 201 or code == 200 then s:touch("prev") elseif code == 209 or code == 208 then s:touch("next") end
  end
  return s
end

-- разрешение экрана (схема на мониторе 3 уровня — крупнее)
local function setRes(w, h)
  local mw, mh = gpu.maxResolution()
  pcall(gpu.setResolution, math.min(w, mw), math.min(h, mh))
  ui.w, ui.h = gpu.getResolution()
  ui.small = ui.w < 80
end

-- СХЕМА ПОЛЯ: вид сверху + разрез сбоку
function S.scheme(addr, md, target)
  local s = { }
  local m = FF.MODES[md]
  function s.open() setRes(160, 50) end
  local function back() setRes(80, 25); pop() end
  function s.draw()
    header("СХЕМА ПОЛЯ — " .. m.title .. " — " .. sname(target))
    local st = (addr and core:rtOf(addr).st) or {}
    local plan
    if m.engine == "auto" and PL and D then
      local ok, r = pcall(PL.plan, D, target, type(st.stk) == "table" and st.stk or {}, { fieldN = m.N })
      if ok then plan = r end
    end
    local g = {
      text = function(x, y, t, fg, bg) ui:text(x, y, t, fg, bg) end,
      fill = function(x, y, w, h, bg) ui:fill(x, y, w, h, bg) end,
      len = function(t) return unicode.len(t) end,
    }
    FF.drawScheme(g, md, 1, 2, ui.w, ui.h - 5, { D = D, PL = PL, target = target, plan = plan })
    ui:bar({ { "back", "НАЗАД К ИНСТРУКЦИИ", COL.btn2 } })
  end
  function s.touch(self, id) if id == "back" then back() end end
  function s.key(self, ch, code) if code == 1 then back() end end
  return s
end

-- ПРОВЕРКА ПОЛЯ: что робот нашёл, «проверить снова», «работать без плохих клеток»
function S.fieldCheck(addr)
  local s = { live = true, auto = 3, reqAt = -1e9, page = 1 }
  local function request()
    if core:online(addr) and not core:pendingCmd(addr, "field") then core:cmd(addr, "field", {}, function() dirty = true end) end
    s.reqAt = now()
  end
  function s.open() request() end
  function s.tick() if now() - s.reqAt > 8 then request() end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local st = rt.st or {}
    header("ПРОВЕРКА ПОЛЯ: " .. rec.name)
    local lines = {}
    local function add(t, c) lines[#lines + 1] = { t, c or COL.text } end
    local vf = type(st.vf) == "table" and st.vf or nil
    if not vf then add("Робот ещё не проверял поле. Проверка — первым делом после ЗАПУСКА.", COL.dim)
    elseif vf.ok then add("ПОЛЕ В ПОРЯДКЕ — робот работает.", COL.grn)
    else add("ПОЛЕ НЕ ГОТОВО — замечаний: " .. tostring(vf.n or "?") .. ". Исправьте и нажмите «ПРОВЕРИТЬ СНОВА».", COL.warn) end
    local vp = (rt.fld and type(rt.fld.vp) == "table" and #rt.fld.vp > 0) and rt.fld.vp or nil
    if vp then for _, e in ipairs(vp) do add("• " .. tostring(e.t), COL.yel) end
    elseif type(st.vp) == "table" then for _, t in ipairs(st.vp) do add("• " .. tostring(t), COL.yel) end end
    add("")
    add("Клетка «x,z»: x — ряд вперёд от зарядки (1 — ближний), z — клетка слева направо (0 — напротив зарядки).", COL.dim)
    local pages = drawPaged(s, lines, 3, ui.h - 8)
    local half = math.floor((ui.w - 3) / 2)
    if rec.mode ~= "max3" then
      ui:btn("again", 2, ui.h - 6, half, 2, "ПРОВЕРИТЬ СНОВА", COL.ok)
      ui:btn("skip", 3 + half, ui.h - 6, ui.w - 3 - half, 2, "БЕЗ ПЛОХИХ КЛЕТОК", COL.warn)
    else
      ui:btn("again", 2, ui.h - 6, ui.w - 2, 2, "ПРОВЕРИТЬ СНОВА", COL.ok)
    end
    local bar = { { "scheme", "СХЕМА", COL.sel } }
    if pages > 1 then bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn } end
    bar[#bar + 1] = { "back", "НАЗАД", COL.btn2 }
    ui:bar(bar)
    s.pages = pages
  end
  function s.touch(self, id)
    local rec = core:rec(addr)
    local st = core:rtOf(addr).st or {}
    if id == "back" then pop()
    elseif id == "next" then s.page = (s.page < (s.pages or 1)) and s.page + 1 or 1; dirty = true
    elseif id == "again" then sendCmd(addr, "recheck", {}, "Робот проверит поле снова.")
    elseif id == "skip" then
      push(S.confirm("Работать без плохих клеток?", "Робот пропустит клетки с замечаниями (нет пашни, блок, нет руды) и начнёт работу на остальных.\n\nВоду и палки так не пропустить — их нужно исправить.", "ДА, БЕЗ НИХ", COL.warn,
        function() sendCmd(addr, "skipbad", {}, "Робот начнёт без плохих клеток.") end))
    elseif id == "scheme" then
      if rec and rec.mode and st.tg then push(S.scheme(addr, rec.mode, st.tg)) else say("Режим и культура не выбраны.", COL.warn) end
    end
  end
  return s
end

---------------------------------------------------------------- ОБНОВЛЕНИЕ (ПК скачивает, роботам — по сети)
local function readFile(p) local f = io.open(p, "rb"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end
local function robotFiles()
  local man = myManifest()
  if not man then return nil, "на ПК нет manifest.txt — переустановите: install_ic2farm.lua" end
  return UPD.forRole(man, "r"), man.v
end
-- разослать обновление одному роботу (если у него другая версия и нет активной рассылки)
local function pushTo(addr, why)
  if not UPD then return false, "нет farm_update.lua" end
  local files, v = robotFiles()
  if not files then return false, v end
  local j = core.upd[addr]
  if j and j.state ~= "done" and j.state ~= "fail" then return false, "уже обновляется" end
  core:pushUpdate(addr, v, files, function(p) return readFile(DIR .. "/" .. p) end)
  return true
end
needsUpdate = function(addr)
  local st = core:rtOf(addr).st or {}
  return core:online(addr) and st.mv ~= nil and st.mv ~= MYV
end
-- после обновления ПК: разослать всем роботам, когда будут на связи
local autoPush = fs.exists(DIR .. "/push.pending")
local lastAuto = -1e9
local function autoPushTick()
  if not autoPush or now() - lastAuto < 10 then return end
  lastAuto = now()
  local pending = 0
  for _, a in ipairs(core.cfg.order) do
    local st = core:rtOf(a).st or {}
    if st.mv ~= MYV then
      pending = pending + 1
      local j = core.upd[a]
      if needsUpdate(a) and (not j or (j.state == "fail" and now() - j.at > 300)) then pushTo(a) end
    end
  end
  if pending == 0 then autoPush = false; pcall(fs.remove, DIR .. "/push.pending") end
end

-- скачать с GitHub (интернет-карта)
local function download(url)
  if not component.isAvailable("internet") then return nil, "в ПК нет интернет-карты" end
  local inet = component.internet
  local ok, h = pcall(inet.request, url)
  if not ok or not h then return nil, "не открыть " .. url end
  local parts, t0 = {}, now()
  while true do
    local okR, chunk, err = pcall(h.read, 65536)
    if not okR then return nil, tostring(chunk) end
    if chunk == nil then
      if err then return nil, tostring(err) end
      break
    end
    if chunk == "" then
      if now() - t0 > 30 then pcall(h.close); return nil, "нет ответа (30 с)" end
      os.sleep(0.05)
    else parts[#parts + 1] = chunk end
  end
  pcall(h.close)
  local data = table.concat(parts)
  if data:find("^404") then return nil, "нет файла на GitHub" end
  return data
end

local function updateAll(progress)
  if not UPD then return false, "нет farm_update.lua" end
  progress("Скачиваю список файлов (manifest.txt)...")
  local txt, err = download(REPO .. "manifest.txt?t=" .. math.floor(now()))
  if not txt then return false, "манифест: " .. tostring(err) end
  local man, perr = UPD.parseManifest(txt)
  if not man then return false, "манифест: " .. tostring(perr) end
  local list = {}
  for _, e in ipairs(man.files) do if not e.r:find("b", 1, true) then list[#list + 1] = e end end
  local need = UPD.changed(DIR, list, function() os.sleep(0) end)
  if #need == 0 then
    UPD.writeManifest(DIR, man.v, man.files)
    MYV = man.v
    return true, "На ПК уже последняя версия " .. man.v .. ".", false
  end
  local total = 0
  for _, e in ipairs(need) do total = total + e.s end
  local free = UPD.freeSpace(DIR)
  if free and free < total * 2 + 32768 then return false, "мало места на диске ПК" end
  UPD.rmTree(DIR .. "/new"); fs.makeDirectory(DIR .. "/new")
  for i, e in ipairs(need) do
    progress(string.format("Скачиваю %d/%d: %s", i, #need, e.p))
    local d, derr = download(REPO .. e.p .. "?t=" .. math.floor(now()))
    if not d then UPD.rmTree(DIR .. "/new"); return false, e.p .. ": " .. tostring(derr) end
    UPD.mkdirs(DIR .. "/new/" .. e.p)
    local f = io.open(DIR .. "/new/" .. e.p, "wb"); f:write(d); f:close()
    local okC, why = UPD.checkNew(DIR, e, function() os.sleep(0) end)
    if not okC then UPD.rmTree(DIR .. "/new"); return false, "проверка: " .. tostring(why) end
  end
  progress("Все файлы проверены. Ставлю...")
  local f = io.open(DIR .. "/push.pending", "w"); if f then f:write(man.v); f:close() end
  local okA, aerr = UPD.apply(DIR, need, man.v, MYV, man.files)
  if not okA then UPD.rollback(DIR, aerr); return false, "не встало: " .. tostring(aerr) end
  return true, "ПК обновлён до " .. man.v .. " (" .. #need .. " файл.). Перезагрузка — потом обновятся роботы.", true
end

function S.update()
  local s = { live = true, auto = 2, msg = nil, msgC = nil }
  function s.draw()
    header("ОБНОВЛЕНИЕ")
    ui:text(3, 3, "Версия на ПК: " .. tostring(MYV), COL.yel)
    local y = 5
    ui:text(3, y, "Роботы:", COL.yel); y = y + 1
    for _, r in ipairs(core:list()) do
      if y > ui.h - 11 then break end
      local st = core:rtOf(r.addr).st or {}
      local j = core.upd[r.addr]
      local nm = N.cutU(r.rec.name, 20)
      local t = nm .. string.rep(" ", 21 - unicode.len(nm)) .. " версия " .. string.format("%-8s", tostring(st.mv or "?"))
      local c = COL.text
      if j then t = t .. "  " .. ({ begin = "начинаю", send = "передаю", commit = "проверка", done = "ГОТОВО", fail = "ОШИБКА" })[j.state] .. ": " .. tostring(j.msg); c = (j.state == "fail") and COL.bad or ((j.state == "done") and COL.grn or COL.yel)
      elseif not r.online then t = t .. "  нет связи"; c = COL.dim
      elseif st.mv == MYV then t = t .. "  новая"; c = COL.grn
      else t = t .. "  НУЖНО ОБНОВИТЬ"; c = COL.warn end
      ui:text(3, y, ui:cut(t, ui.w - 4), c); y = y + 1
    end
    if s.msg then ui:para(3, ui.h - 9, ui.w - 6, s.msg, s.msgC or COL.text, 2) end
    ui:btn("all", 2, ui.h - 6, math.floor(ui.w / 2) - 2, 2, "ПРОВЕРИТЬ И ОБНОВИТЬ ВСЁ", COL.ok)
    ui:btn("robots", math.floor(ui.w / 2) + 1, ui.h - 6, math.floor(ui.w / 2) - 1, 2, "ОБНОВИТЬ РОБОТОВ (с ПК)", COL.btn)
    local bar = { { "back", "НАЗАД", COL.btn2 } }
    if fs.exists(DIR .. "/old/list.txt") then table.insert(bar, 1, { "rollback", "ВЕРНУТЬ ПРЕЖНЮЮ ВЕРСИЮ ПК", COL.warn }) end
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "all" then
      local function progress(t) s.msg, s.msgC = t, COL.yel; s.draw(s) end
      local ok, msg, reboot = updateAll(progress)
      s.msg, s.msgC = msg, ok and COL.grn or COL.bad
      dirty = true
      if ok and reboot then
        s.draw(s)
        os.sleep(2)
        computer.shutdown(true)
      elseif ok then
        local n = 0
        for _, a in ipairs(core.cfg.order) do if needsUpdate(a) and pushTo(a) then n = n + 1 end end
        if n > 0 then s.msg = msg .. " Отправляю роботам: " .. n .. "." end
      end
    elseif id == "robots" then
      local n = 0
      for _, a in ipairs(core.cfg.order) do if needsUpdate(a) and pushTo(a) then n = n + 1 end end
      s.msg, s.msgC = (n > 0) and ("Отправляю обновление роботам: " .. n .. ". Работающий робот доделает обход, обновится и продолжит.")
        or "Все роботы на связи уже с версией " .. MYV .. " (или нет связи).", n > 0 and COL.grn or COL.dim
      dirty = true
    elseif id == "rollback" then
      push(S.confirm("Вернуть прежнюю версию ПК?", "ПК вернёт файлы из /home/farm/old и перезагрузится. Роботов это не меняет.", "ВЕРНУТЬ", COL.warn, function()
        local ok, err = UPD.rollback(DIR, "по команде владельца")
        if ok then computer.shutdown(true) else say("Не вышло: " .. tostring(err), COL.bad, 6) end
      end))
    end
  end
  return s
end

-- ПЛАН робота АВТО 9x9: цепочка, шаг i/n, время, что положить
function S.plan(addr)
  local s = { live = true, page = 1, reqAt = -1e9 }
  local function request()
    if core:online(addr) and not core:pendingCmd(addr, "plan") then core:cmd(addr, "plan", {}, function() dirty = true end) end
    s.reqAt = now()
  end
  function s.open() request() end
  function s.tick() if now() - s.reqAt > 15 then request() end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local pl = rt.pln
    local st = rt.st or {}
    header("ПЛАН: " .. rec.name)
    local lines = {}
    local function add(t, c) lines[#lines + 1] = { t, c or COL.text } end
    if not pl then
      add(core:online(addr) and "Жду план от робота..." or "Робот не на связи — плана нет.", COL.dim)
    elseif not pl.target then
      add("Культура не выбрана. Нажми НАЗАД → ЗАПУСТИТЬ и выбери, что выводить.", COL.text)
    else
      add("Цель: " .. sname(pl.target) .. "    этап: " .. phaseText("auto", pl.phase), COL.yel)
      local n = #(pl.steps or {})
      local early = (pl.phase == "discover" or pl.phase == "prep" or pl.phase == "wait" or pl.phase == nil)
      if pl.ok and n > 0 then
        local i = math.min(n, math.max(1, pl.step or 1))
        if early then add((pl.phase == "discover" and "Сейчас ШАГ " or "Первым будет ШАГ ") .. i .. "/" .. n .. ": вывожу " .. sname(pl.steps[i].id) .. " из " .. sname(pl.steps[i].from) .. ".", COL.grn)
        else add("Все " .. n .. " шаг(а) цепочки пройдены — " .. phaseText("auto", pl.phase) .. ".", COL.grn) end
      end
      if pl.err then add("Проблема плана: " .. pl.err, COL.bad) end
      if st.need then add("Роботу не хватает: " .. tostring(st.need) .. ". Положите это в сундук 1.", COL.bad) end
      if pl.ok then
        autoPlanLines(add, pl.target, pl, pl.stk, rec.info or {}, early and pl.step or (n + 1), pl.prepDone, nil)
      end
      add("")
      add("Добавил семена в сундук 1 — робот сам пересчитает план (короче, если можно).", COL.dim)
    end
    local pages = drawPaged(s, lines, 3, ui.h - 5)
    local bar = { { "refresh", "ОБНОВИТЬ", COL.btn } }
    if pages > 1 then
      bar[#bar + 1] = { "prev", "◄", COL.btn }
      bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn }
    end
    bar[#bar + 1] = { "back", "НАЗАД", COL.btn2 }
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "refresh" then request(); dirty = true
    elseif id == "prev" then s.page = math.max(1, s.page - 1); dirty = true
    elseif id == "next" then s.page = s.page + 1; dirty = true end
  end
  return s
end

-- НАМУТИЛОСЬ: какие другие виды получились у робота АВТО 9x9
function S.mut(addr)
  local s = { live = true, page = 1, reqAt = -1e9 }
  local PER = 6
  local function request()
    if core:online(addr) and not core:pendingCmd(addr, "mut") then core:cmd(addr, "mut", {}, function() dirty = true end) end
    s.reqAt = now()
  end
  function s.open() request() end
  function s.tick() if now() - s.reqAt > 30 then request() end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local m = rt.mut
    header("НАМУТИЛОСЬ: " .. rec.name)
    if not m then
      ui:para(4, 4, ui.w - 8, core:online(addr) and "Жду список от робота..." or "Робот не на связи — списка нет.", COL.dim)
    elseif #m.l == 0 then
      ui:para(4, 4, ui.w - 8, "Пока ничего лишнего не намутилось.\n\nСюда попадают новые виды, которые случайно получились при скрещивании (не цель). Их мешки робот кладёт в сундук 2 «Готовые семена».", COL.text)
    else
      local pages = math.max(1, math.ceil(#m.l / PER))
      if s.page > pages then s.page = pages end
      ui:text(3, 3, ui:cut("Всего видов: " .. #m.l .. ".  Мешки этих видов — в сундуке 2 «Готовые семена» (по несколько шт. на вид).", ui.w - 4), COL.yel)
      for i = (s.page - 1) * PER + 1, math.min(#m.l, s.page * PER) do
        local e = m.l[i]
        local y = 5 + (i - (s.page - 1) * PER - 1) * 3
        ui:fill(2, y, ui.w - 2, 2, COL.btn)
        ui:text(4, y, ui:cut(string.format("%d. %s", i, e.ru or sname(e.id)), 34), COL.yel, COL.btn)
        ui:text(40, y, ui:cut("гены " .. gtxt(e), 20), COL.text, COL.btn)
        ui:text(62, y, ui:cut("раз: " .. tostring(e.c or 1), 16), COL.text, COL.btn)
        local when = e.t and N.fmtTime(e.t, core.cfg.tz) or "—"
        ui:text(4, y + 1, ui:cut("впервые: " .. when .. "   мешков: " .. tostring(e.n or 0) .. "   при выводе: " .. sname(e.tg), ui.w - 6), COL.dim, COL.btn)
      end
      if pages > 1 then ui:text(3, ui.h - 4, "стр. " .. s.page .. "/" .. pages, COL.dim) end
    end
    ui:bar({ { "refresh", "ОБНОВИТЬ", COL.btn }, { "prev", "◄", COL.btn }, { "next", "►", COL.btn }, { "back", "НАЗАД", COL.btn2 } })
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "refresh" then request(); dirty = true
    elseif id == "prev" then s.page = math.max(1, s.page - 1); dirty = true
    elseif id == "next" then
      local m = core:rtOf(addr).mut
      local pages = math.max(1, math.ceil(#(m and m.l or {}) / PER))
      s.page = s.page % pages + 1; dirty = true
    end
  end
  return s
end

function S.stop(addr)
  return {
    live = true,
    draw = function()
      local rec = core:rec(addr)
      if not rec then pop(); return end
      local st = core:rtOf(addr).st or {}
      header("СТОП: " .. rec.name)
      if not core:online(addr) then ui:text(4, 3, "Робот не на связи — команда не дойдёт.", COL.bad)
      elseif st.s ~= "run" and st.s ~= "stopping" and st.s ~= "restart" then ui:text(4, 3, "Робот сейчас не работает.", COL.dim)
      else ui:text(4, 3, "Как остановить робота?", COL.yel) end
      ui:btn("soft", 4, 4, ui.w - 6, 2, "ПОСЛЕ ОБХОДА  (лучше так)", COL.ok)
      ui:text(6, 6, ui:cut("Робот закончит текущий круг по полю, вернётся домой и встанет.", ui.w - 8), COL.text)
      ui:btn("now", 4, 8, ui.w - 6, 2, "СРАЗУ", COL.warn)
      ui:para(6, 10, ui.w - 8, "Прервётся на ближайшем безопасном шаге и полетит домой. Ничего не теряется.", COL.text, 2)
      ui:btn("hard", 4, 13, ui.w - 6, 2, "ЖЁСТКАЯ ОСТАНОВКА  (выход в консоль #)", COL.bad)
      ui:para(6, 15, ui.w - 8, "Если робот завис и не слушается. Программа обрывается сразу, на роботе появится строка # для команд. Сам он больше не запустится.", COL.text, 2)
      if core:isMain(viewer) then
        ui:btn("factory", ui.w - 32, 18, 30, 2, "СБРОСИТЬ ДО ЗАВОДСКИХ", COL.btn2)
      end
      ui:btn("back", 4, ui.h - 3, ui.w - 6, 3, "ОТМЕНА", COL.btn2)
    end,
    touch = function(self, id)
      local rec = core:rec(addr)
      if id == "back" then pop()
      elseif id == "soft" then sendCmd(addr, "stop", {}, "Остановится после обхода."); pop()
      elseif id == "now" then sendCmd(addr, "stopnow", {}, "Останавливается."); pop()
      elseif id == "hard" and rec then
        replace(S.confirm("ЖЁСТКАЯ ОСТАНОВКА: " .. rec.name,
          "Робот сразу бросит работу (если можно — долетит домой) и выйдет в консоль #.\n\nНа экране ПК будет «ОСТАНОВЛЕН ВРУЧНУЮ». Сам он не запустится, ПК его не будит.\n\nСнова включить: кнопка «ВКЛЮЧИТЬ» на ПК или набрать на роботе: farm",
          "ОСТАНОВИТЬ", COL.bad, function() sendCmd(addr, "hardstop", {}, "Робот остановлен вручную.") end))
      elseif id == "factory" and rec then
        if not core:isMain(viewer) then say("Сброс может делать только главный владелец.", COL.bad, 5); return end
        replace(S.confirm("СБРОСИТЬ ДО ЗАВОДСКИХ: " .. rec.name,
          "С робота будет стёрто ВСЁ в /home: ic2farm, старые программы, журналы, настройки, имя, привязка к ПК.\n\nOpenOS останется — робот перезагрузится чистым, и на него можно заново поставить ic2farm.\n\nПК уберёт робота из списка и удалит его журналы.",
          "СБРОСИТЬ", COL.bad, function() push(S.factory2(addr)) end))
      end
    end,
  }
end

function S.status(addr)
  local s = { live = true, auto = 2 }
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local st = rt.st or {}
    header("СТАТУС: " .. rec.name .. "   [" .. modeT(rec) .. "]")
    local rows = {}
    local function row(k, v, c) rows[#rows + 1] = { k, tostring(v), c } end
    local txt = robotState(addr)
    row("Состояние", txt, core:online(addr) and COL.grn or COL.bad)
    local sil = core:silence(addr)
    row("Связь", core:online(addr) and ("есть (ответ " .. mins(sil or 0) .. " назад)") or ("НЕТ" .. (sil and (" уже " .. mins(sil)) or "")), core:online(addr) and COL.text or COL.bad)
    row("Режим", modeT(rec))
    row("Культура", st.tg and sname(st.tg) or "не выбрана")
    local vf = type(st.vf) == "table" and st.vf or nil
    row("Проверка поля", not vf and "ещё не было" or (vf.ok and "поле в порядке" or ("ЖДЁТ ПОЛЕ: " .. tostring(type(st.vp) == "table" and st.vp[1] or "?"))),
      (vf and not vf.ok) and COL.warn or COL.text)
    local cw, hard = capWarn(rec, st)
    if cw then row("Железо", cw, hard and COL.bad or COL.yel) end
    row("Этап", phaseText(rec.kind, st.ph))
    local goalTxt = rec.kind == "max" and "31 / 31 / 1" or gtxt((rec.info or {}).goal or { gr = 23, ga = 31, re = 1 })
    row("Лучшее", gtxt(st.best) .. "    (цель " .. goalTxt .. ")", COL.yel)
    local S2 = type(st.stat) == "table" and st.stat or {}
    if rec.kind == "max" then
      row("Мешков 31/31/1", tostring(st.goal or 0) .. " из " .. tostring(st.goalN or 2))
      row("Потомков", string.format("%d   оставил %d   срезал %d   сорняков %d", int(S2.children), int(S2.kept), int(S2.cut), int(S2.weeds)))
      row("Обходов", string.format("%d    работа %.1f ч", int(S2.laps), (tonumber(S2.work) or 0) / 3600))
      if type(st.fin) == "table" and st.ph == "done" then row("ГОТОВО", gtxt(st.fin) .. ", мешков: " .. tostring(st.fin.count or "?"), COL.grn) end
    elseif rec.kind == "auto" then
      local lab, _, _, why = statusLabel(addr)
      row("Метка", lab .. (why and ("  — " .. why) or ""), (lab == "В РАБОТЕ") and COL.grn or ((lab == "ОСТАНОВЛЕН") and COL.yel or COL.bad))
      if (tonumber(st.nst) or 0) > 0 then row("Шаг", tostring(st.step) .. "/" .. tostring(st.nst) .. ": " .. sname(st.sid) .. "  (растений " .. tostring(st.parS or 0) .. " из " .. tostring(st.stepN or 6) .. ")") end
      if st.say then row("Цепочка", st.say, COL.grn) end
      if st.need then row("Не хватает", tostring(st.need) .. " → положите в сундук 1", COL.bad) end
      local pr = type(st.prep) == "table" and st.prep or {}
      if (tonumber(pr.skip) or 0) > 0 then row("Поле", "пропущено клеток: " .. pr.skip .. " (вода/плохие клетки)") end
      row("Родителей цели", tostring(st.par or 0) .. "    топ-мешков " .. tostring(st.top or 0) .. " из " .. tostring(st.topN or 3))
      row("Обходов", string.format("%d   оставил %d   убрал %d   сорняков %d", int(S2.laps), int(S2.kept), int(S2.removed), int(S2.weeds)))
      row("Намутилось", tostring(st.mutN or 0) .. " вид(ов) — кнопка НАМУТИЛОСЬ")
      if type(st.fin) == "table" then row("ГОТОВО", sname(st.fin.tg) .. "  " .. gtxt(st.fin) .. (st.fin.n and (", мешков " .. st.fin.n) or ""), COL.grn) end
    else
      row("Родителей цели", tostring(st.par or 0) .. "    топ-мешков " .. tostring(st.top or 0) .. " из " .. tostring(st.topN or 3))
      row("Обходов", string.format("%d   оставил %d   убрал %d   сорняков %d", int(S2.laps), int(S2.kept), int(S2.removed), int(S2.weeds)))
      row("Режим", ({ full = "полный (видит гены)", fallback = "резервный (гены не видны)", semi = "полуавтомат", auto = "авто" })[st.md] or tostring(st.md or "?"))
      if type(st.fin) == "table" then row("ГОТОВО", sname(st.fin.tg) .. "  " .. gtxt(st.fin), COL.grn) end
    end
    row("Энергия", tostring(st.en or "?") .. "%", (tonumber(st.en) or 100) < 20 and COL.bad or COL.text)
    local c = type(st.cnt) == "table" and st.cnt or {}
    local inv = "Палки " .. tostring(c.stick or "?") .. "    Weed-EX " .. tostring(c.weedex or "?") .. "    Удобрение " .. tostring(c.fert or "?")
    if rec.kind ~= "max" then inv = inv .. "    Гидр. " .. tostring(c.hydr or "?") end
    row("В роботе", inv, (tonumber(c.stick) or 99) < 8 and COL.bad or COL.text)
    row("Прогноз", core:forecast(addr), COL.yel)
    if st.tv then row("Тест ошибок", st.tv, st.tk == "ok" and COL.grn or COL.bad) end
    if (tonumber(st.sd) or 0) > 0 then row("Побочные", tostring(st.sd) .. " вид(ов) — кнопка ПОБОЧНЫЕ СЕМЕНА", COL.grn) end
    if (tonumber(st.q) or 0) > 0 then row("Журнал", "ещё не передано строк: " .. tostring(st.q), COL.dim) end
    if st.err then row("Сбой", st.err, COL.bad) end
    if st.last then row("Последнее", st.last, COL.dim) end
    local y = 3
    for _, r in ipairs(rows) do
      if y > ui.h - 5 then break end
      ui:text(3, y, ui:pad(r[1] .. ":", 17), COL.yel)
      ui:text(21, y, ui:cut(r[2], ui.w - 22), r[3] or COL.text)
      y = y + 1
    end
    if type(st.w) == "table" then
      for _, w in ipairs(st.w) do
        if y > ui.h - 5 then break end
        ui:text(3, y, ui:cut("!! " .. tostring(w), ui.w - 4), COL.bad); y = y + 1
      end
    end
    ui:text(3, ui.h - 4, ui:cut("Версия робота " .. tostring(st.mv or "?") .. " (на ПК " .. MYV .. ")   программа v" .. tostring(st.pv or "?") .. (st.ur and ("   обновление: " .. st.ur) or ""), ui.w - 4), COL.dim)
    ui:bar({ { "refresh", "ОБНОВИТЬ", COL.btn }, { "back", "НАЗАД", COL.btn2 } })
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "refresh" then
      if core:online(addr) then core:cmd(addr, "status", {}, function() dirty = true end) end
      dirty = true
    end
  end
  return s
end

-- СБРОС ДО ЗАВОДСКИХ: второе подтверждение. «ДА» — маленькая, справа сверху (не там, где была первая кнопка),
-- «НЕТ» — большая внизу, на месте первой кнопки: случайное двойное касание попадёт в «НЕТ».
function S.factory2(addr)
  return {
    mainOnly = true,
    draw = function()
      local rec = core:rec(addr)
      if not rec then pop(); return end
      header("СБРОС: " .. rec.name)
      ui:fill(2, 9, ui.w - 2, 5, COL.bad)
      ui:center(10, "ВЫ ТОЧНО УВЕРЕНЫ?", COL.yel, COL.bad)
      ui:center(12, "Робот «" .. rec.name .. "» будет полностью очищен", COL.text, COL.bad)
      ui:btn("yes", ui.w - 21, 3, 18, 3, "ДА", COL.bad)
      ui:btn("no", 6, 16, ui.w - 12, 5, "НЕТ", COL.ok)
    end,
    touch = function(self, id)
      if id == "no" then pop()
      elseif id == "yes" then
        pop()
        if not core:isMain(viewer) then say("Сброс может делать только главный владелец.", COL.bad, 5); return end
        if not core:online(addr) then say("Робот не на связи — сброс не отправлен.", COL.bad, 6); return end
        say("Сбрасываю робота...", COL.btn, 15)
        core:factoryReset(addr, viewer, function(ok, msg)
          if ok then
            while #stack > 1 and top().addr == addr do pop() end
            say("Робот очищен и перезагружается. Он убран из списка.", COL.ok, 8)
          else say("НЕ ВЫШЛО: " .. tostring(msg), COL.bad, 8) end
          dirty = true
        end)
      end
    end,
  }
end

-- ТЕКУЩЕЕ СОСТОЯНИЕ: что сейчас не так и что делать (проблема пропадает сама, когда исправлена)
function S.problems(addr)
  local s = { live = true, auto = 2, page = 1, addr = addr }
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    header("СОСТОЯНИЕ: " .. rec.name)
    local lines = {}
    local P = core:problems(addr)
    if #P == 0 then
      lines[#lines + 1] = { "Проблем нет — всё в порядке.", COL.grn }
    else
      for i, p in ipairs(P) do
        lines[#lines + 1] = { i .. ". " .. p.txt, p.red and COL.bad or COL.yel }
        lines[#lines + 1] = { "   Что делать: " .. p.fix, COL.grn }
        lines[#lines + 1] = { "" }
      end
    end
    local st = core:rtOf(addr).st or {}
    lines[#lines + 1] = { "" }
    lines[#lines + 1] = { "Прогноз до цели: " .. core:forecast(addr), COL.text }
    if st.tv then lines[#lines + 1] = { "Последний ТЕСТ ОШИБОК: " .. tostring(st.tv), st.tk == "ok" and COL.grn or COL.yel } end
    local pages = drawPaged(s, lines, 3, ui.h - 5)
    local bar = { { "back", "НАЗАД", COL.sel } }
    if pages > 1 then bar[#bar + 1] = { "prev", "◄", COL.btn }; bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn } end
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "prev" then s.page = s.page - 1; dirty = true
    elseif id == "next" then s.page = s.page + 1; dirty = true end
  end
  return s
end

local VERD = { prog = "ПРОГРАММА", lag = "СЕРВЕР/ЛАГ", hw = "ЖЕЛЕЗО", field = "ПОЛЕ", net = "СВЯЗЬ", other = "ДРУГОЕ" }
local VCOL = { prog = COL.bad, lag = COL.yel, hw = COL.bad, field = COL.yel, net = COL.yel, other = COL.text }

-- ЖУРНАЛ ОШИБОК (копия с робота; хранится и на роботе, и на ПК; последние 100)
function S.errs(addr)
  local s = { live = true, page = 1, addr = addr }
  function s.open() if core:online(addr) then core:cmd(addr, "errs", {}) end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local J = core:errsOf(addr)
    header("ЖУРНАЛ ОШИБОК: " .. rec.name .. "   записей: " .. #J.l)
    local lines = {}
    if #J.l == 0 then lines[1] = { "Ошибок нет.", COL.grn } end
    for i = #J.l, 1, -1 do
      local e = J.l[i]
      lines[#lines + 1] = { N.fmtTime(e.t or 0, core.cfg.tz) .. "  [" .. (VERD[e.v] or "?") .. "]" .. ((e.n or 1) > 1 and ("  ×" .. e.n) or "") ..
        (e.rc and "  (повторил — прошло)" or ""), VCOL[e.v] or COL.text }
      lines[#lines + 1] = { "  " .. tostring(e.m or "") .. (e.at and ("  @ " .. e.at) or ""), COL.text }
      if e.fix then lines[#lines + 1] = { "  Что делать: " .. e.fix, COL.grn } end
    end
    local pages = drawPaged(s, lines, 3, ui.h - 5)
    local bar = { { "back", "НАЗАД", COL.sel }, { "refresh", "ОБНОВИТЬ", COL.btn } }
    if pages > 1 then bar[#bar + 1] = { "prev", "◄", COL.btn }; bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn } end
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "refresh" then s.open(); dirty = true
    elseif id == "prev" then s.page = s.page - 1; dirty = true
    elseif id == "next" then s.page = s.page + 1; dirty = true end
  end
  return s
end

-- ТЕСТ ОШИБОК (~2 минуты): робот встаёт на паузу, всё проверяет и продолжает; в конце ОДНА строка-вывод
function S.selftest(addr)
  local s = { live = true, auto = 1, page = 1, addr = addr }
  function s.open() if core:online(addr) then core:cmd(addr, "tres", {}) end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local st = rt.st or {}
    header("ТЕСТ ОШИБОК: " .. rec.name)
    local lines = {}
    if st.s == "test" then
      ui:fill(2, 3, ui.w - 2, 3, COL.sel)
      ui:center(4, "ИДЁТ ТЕСТ: " .. tostring(st.tp or 0) .. "%   " .. tostring(st.tx or ""), COL.yel, COL.sel)
      lines[1] = { "Робот на паузе, пока идёт тест (около 2 минут). Потом продолжит работу сам.", COL.text }
    elseif rt.tst and rt.tst.verdict then
      local ok = rt.tst.v == "ok"
      ui:fill(2, 3, ui.w - 2, 3, ok and COL.ok or COL.bad)
      ui:text(4, 4, ui:cut("ИТОГ: " .. rt.tst.verdict, ui.w - 6), ok and COL.text or COL.yel, ok and COL.ok or COL.bad)
      lines[1] = { "Проверено " .. N.fmtTime(rt.tst.t or 0, core.cfg.tz) .. ":", COL.dim }
      for _, l in ipairs(rt.tst.lines or {}) do lines[#lines + 1] = { l, COL.text } end
    else
      lines[1] = { "Тест проверит: геоанализатор (40 раз), контроллер инвентаря, сундуки, полёт домой и обратно, диск, память, энергию и зарядник, связь с ПК, журнал ошибок за сутки.", COL.text }
      lines[2] = { "В конце — одна строка: виновата программа, сервер (лаги), железо или поле.", COL.yel }
    end
    local pages = drawPaged(s, lines, 7, ui.h - 5)
    local bar = { { "back", "НАЗАД", COL.sel } }
    if st.s ~= "test" then bar[#bar + 1] = { "start", "НАЧАТЬ ТЕСТ (~2 мин)", COL.ok } end
    if pages > 1 then bar[#bar + 1] = { "prev", "◄", COL.btn }; bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn } end
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "start" then
      core:beep(1200, 0.2)
      sendCmd(addr, "selftest", {}, "Тест начнётся на ближайшем безопасном шаге (около 2 минут).")
    elseif id == "prev" then s.page = s.page - 1; dirty = true
    elseif id == "next" then s.page = s.page + 1; dirty = true end
  end
  return s
end

-- ПОБОЧНЫЕ СЕМЕНА: что случайно выросло «не то» (лежит в сундуке 5). Список очищается только при новом задании.
function S.side(addr)
  local s = { live = true, page = 1, addr = addr }
  function s.open() if core:online(addr) then core:cmd(addr, "side", {}) end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local S5 = core:sideOf(addr)
    local n = 0
    for _, e in ipairs(S5.l) do n = n + (e.n or 0) end
    header("ПОБОЧНЫЕ СЕМЕНА: " .. rec.name .. "   мешков: " .. n)
    local lines = {}
    lines[1] = { "Лежат в сундуке 5 «Побочные семена» (нет сундука 5 — в сундуке 4 «Запас»). Список очистится, только если остановить робота и дать другое задание.", COL.dim }
    lines[2] = { "" }
    if #S5.l == 0 then lines[3] = { "Пока ничего побочного не выросло.", COL.text } end
    for i = #S5.l, 1, -1 do
      local e = S5.l[i]
      lines[#lines + 1] = { ui:pad(e.ru or sname(e.id), 22) .. " " .. (e.gr and gtxt(e) or "") .. "   в сундуке: " .. tostring(e.n or 0) ..
        ((e.tr or 0) > 0 and ("   в мусор (лишние): " .. e.tr) or "") .. "   " .. N.fmtTime(e.last or e.t or 0, core.cfg.tz), COL.grn }
    end
    local pages = drawPaged(s, lines, 3, ui.h - 5)
    local bar = { { "back", "НАЗАД", COL.sel }, { "refresh", "ОБНОВИТЬ", COL.btn } }
    if pages > 1 then bar[#bar + 1] = { "prev", "◄", COL.btn }; bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn } end
    ui:bar(bar)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "refresh" then s.open(); dirty = true
    elseif id == "prev" then s.page = s.page - 1; dirty = true
    elseif id == "next" then s.page = s.page + 1; dirty = true end
  end
  return s
end

-- карта поля
function S.field(addr)
  local s = { live = true, auto = 1, reqAt = -1e9, sel = nil }
  local function request()
    if core:online(addr) and not core:pendingCmd(addr, "field") then core:cmd(addr, "field", {}, function() dirty = true end) end
    s.reqAt = now()
  end
  function s.open() request() end
  function s.tick() if now() - s.reqAt > 5 then request() end end
  local function cellInfo(rec, c)
    local kindTxt = c.t == "P" and "родитель" or "скрещивание"
    local t = "Клетка x=" .. c.x .. " z=" .. c.z .. " (" .. kindTxt .. "): "
    if c.bd then t = t .. "!! ЗАМЕЧАНИЕ ПРОВЕРКИ — см. ПРОВЕРКА ПОЛЯ. " end
    if c.id then
      t = t .. sname(c.id) .. "  " .. gtxt(c)
      if c.sz then t = t .. ", размер " .. c.sz end
      if c.f then t = t .. "  — ЧУЖАЯ КУЛЬТУРА" end
    elseif c.ch then
      t = t .. "потомок" .. (c.ch.gr and (" " .. gtxt(c.ch)) or "") .. (c.ch.p == "goal" and " — ЦЕЛЬ, ждёт дозревания" or " — ждёт дозревания")
    elseif c.sk == 1 then t = t .. "ВОДА — робот эту клетку не засевает"
    elseif c.sk then t = t .. "ПРОПУСК — плохая клетка (см. ПРОВЕРКА ПОЛЯ)"
    elseif c.t == "X" then t = t .. (c.d and "двойная палка, ждёт скрещивания" or "пусто")
    else t = t .. "пусто" end
    return t
  end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local f = rt.fld
    header("ПОЛЕ: " .. rec.name .. (f and f.tg and ("   " .. sname(f.tg)) or ""))
    if not f then
      ui:para(4, 5, ui.w - 8, core:online(addr) and "Жду карту поля от робота..." or "Робот не на связи — карты нет.", COL.dim)
    else
      local n = f.N or 3
      local cw = math.max(3, math.min(24, math.floor((ui.w - 2) / n)))
      local ch = math.max(1, math.min(5, math.floor(18 / n)))
      local x0 = math.floor((ui.w - cw * n) / 2) + 1
      local y0 = 2
      local by = {}
      for _, c in ipairs(f.c or {}) do by[c.x .. "," .. c.z] = c end
      for x = n, 1, -1 do
        for z = 0, n - 1 do
          local c = by[x .. "," .. z]
          local sx, sy = x0 + z * cw, y0 + (n - x) * ch
          if not c then
            ui:fill(sx, sy, cw, ch, COL.black)
            ui:text(sx + math.floor((cw - 1) / 2), sy + math.floor((ch - 1) / 2), "—", COL.dim, COL.black)
          else
            local bg, l1, l2, l3
            if c.id then
              bg = c.f and COL.cellF or COL.cellP
              l1 = c.f and "ЧУЖОЙ" or sname(c.id)
              l2 = gtxt(c, cw >= 12 and " / " or "/")
              l3 = c.sz and ("размер " .. c.sz) or nil
            elseif c.ch then
              bg = c.ch.p == "goal" and COL.cellG or COL.cellX
              l1 = "потомок"
              l2 = c.ch.gr and ("+" .. gtxt(c.ch, "/")) or "+"
              l3 = c.ch.p == "goal" and "ЦЕЛЬ!" or "жду"
            elseif c.sk == 1 then
              bg = 0x1E5AA8; l1 = "ВОДА"; l2 = nil
            elseif c.bd then
              bg = COL.bad; l1 = "!!"; l2 = "проблема"
            elseif c.sk then
              bg = 0x6B4226; l1 = "пропуск"; l2 = nil
            elseif c.t == "X" then
              bg = COL.cellX; l1 = c.d and "+" or "·"; l2 = nil
            else
              bg = COL.cellE; l1 = "пусто"
            end
            if s.sel == c then bg = COL.warn end
            ui:fill(sx, sy, cw - 1, ch, bg)
            local fg = (bg == COL.warn) and COL.black or COL.text
            local lines = { l1, l2, l3 }
            if ch == 1 then lines = { l2 or l1 } end
            local first = sy + math.max(0, math.floor((ch - (ch >= 3 and 3 or ch)) / 2))
            for i = 1, math.min(ch, 3) do
              local l = lines[i]
              if l then ui:text(sx + math.max(0, math.floor((cw - 1 - unicode.len(ui:cut(l, cw - 1))) / 2)), first + i - 1, ui:cut(l, cw - 1), fg, bg) end
            end
            ui.hits[#ui.hits + 1] = { id = "c:" .. c.x .. "," .. c.z, x = sx, y = sy, w = cw, h = ch }
          end
        end
      end
      ui:text(2, ui.h - 5, ui:cut("▼ дом робота (x=0).  Зелёный — родитель, синий — скрещивание, фиолет. — нужный потомок" .. (rec.kind == "auto" and ", синий — вода, красный — проблема." or ", красный — проблема."), ui.w - 2), COL.dim)
      if s.sel then
        ui:text(2, ui.h - 4, ui:cut(cellInfo(rec, s.sel), ui.w - 2), COL.yel)
      elseif rt.fldAt then
        ui:text(2, ui.h - 4, ui:cut("Карта по памяти робота, обновлена " .. mins(now() - rt.fldAt) .. " назад.", ui.w - 2), COL.dim)
      end
    end
    ui:bar({ { "refresh", "ОБНОВИТЬ", COL.btn }, { "back", "НАЗАД", COL.btn2 } })
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "refresh" then request(); dirty = true
    elseif id and id:sub(1, 2) == "c:" then
      local f = core:rtOf(addr).fld
      s.sel = nil
      for _, c in ipairs(f and f.c or {}) do if "c:" .. c.x .. "," .. c.z == id then s.sel = c end end
      dirty = true
    end
  end
  return s
end

-- журнал робота: весь файл, прокрутка
function S.log(addr)
  -- 1.1.0: на ПК хранится не больше ~240 строк на робота — читаем файл целиком; если диск ПК не пишет — строки из памяти
  -- 1.3.0: экран сам решает, когда перерисоваться (не чаще раза в секунду и только если строки изменились),
  -- всё чтение и рисование — под pcall: битая строка или сбой чтения не роняет экран и не выкидывает в меню.
  local s = { live = false, lines = {}, gen = nil, mgen = nil, top = 1, follow = true, scrollAt = 0, mem = false, addr = addr, chkAt = -1e9 }
  local ROWS = ui.h - 6
  local W = ui.w - 2
  local function load()
    local ok = pcall(function()
      local t = {}
      local f = io.open(core:logPath(addr, 0), "r")
      if f then
        for l in f:lines() do t[#t + 1] = l end
        f:close()
      end
      while #t > 400 do table.remove(t, 1) end
      local m = core:rtOf(addr).mem or {}
      s.mem = (core.diskErr ~= nil and #m > 0) or (#t == 0 and #m > 0)
      s.lines = s.mem and m or t
    end)
    if not ok then s.lines = core:rtOf(addr).mem or s.lines or {}; s.mem = true end
  end
  local function nLines() return #s.lines end
  local function wrapLine(l)
    l = tostring(l or "")
    local ok, t = pcall(function()
      local t = {}
      if l == "" then return { "" } end
      local guard = 0
      while unicode.len(l) > W and guard < 20 do
        t[#t + 1] = unicode.sub(l, 1, W)
        l = "  " .. unicode.sub(l, W + 1)
        guard = guard + 1
      end
      t[#t + 1] = l
      return t
    end)
    if ok then return t end
    return { N.safeU(l):sub(1, W) }
  end
  local function lineColor(l)
    if l:find("!!", 1, true) or l:find("Сбой", 1, true) or l:find("ОШИБКА", 1, true) or l:find("НЕТ СВЯЗИ", 1, true) or l:find("ТРЕВОГА", 1, true) then return COL.bad end
    if l:find("[ПК]", 1, true) or l:find("Команда с ПК", 1, true) then return COL.yel end
    if l:find("***", 1, true) or l:find("ГОТОВ", 1, true) or l:find("ФАЗА", 1, true) then return COL.grn end
    return COL.text
  end
  local function refresh()
    local r = core:rtOf(addr)
    local g, mg = core.logGen[addr], r.memGen
    if g ~= s.gen or mg ~= s.mgen then s.gen, s.mgen = g, mg; load(); return true end
    return false
  end
  function s.open() core:beep(1000, 0.15); load(); s.gen, s.mgen = core.logGen[addr], core:rtOf(addr).memGen end
  function s.tick()
    local t = now()
    if t - s.chkAt < 1 and t >= s.chkAt then return end
    s.chkAt = t
    -- прокрутил и 30 с ничего не трогал — снова «слежу за концом»
    if not s.follow and t - s.scrollAt > 30 then s.follow = true; dirty = true end
    local ok, ch = pcall(refresh)
    if ok and ch and s.follow then dirty = true end
  end
  local drawBody
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local ok, err = pcall(drawBody, rec)
    if not ok then
      pcall(function()
        ui:clear("ЛОГ")
        ui:para(3, 3, ui.w - 6, "Не получилось показать журнал (" .. tostring(err) .. "). Нажмите КОНЕЦ или НАЗАД.", COL.warn)
      end)
    end
    ui:bar({ { "pgup", "▲▲", COL.btn }, { "up", "▲", COL.btn }, { "down", "▼", COL.btn }, { "pgdn", "▼▼", COL.btn },
      { "end", "КОНЕЦ", COL.ok }, { "back", "НАЗАД", COL.sel } })
  end
  drawBody = function(rec)
    local n = nLines()
    header("ЛОГ: " .. rec.name .. "   строк: " .. n .. (s.mem and "   (из памяти ПК)" or ""))
    if n == 0 then
      ui:para(3, 3, ui.w - 6, "Журнал пока пуст. Робот передаёт сюда всё, что делает, пока он на связи с ПК.", COL.dim)
    else
      if s.follow then
        local cnt, first = 0, n
        for i = n, math.max(1, n - ROWS + 1), -1 do
          cnt = cnt + #wrapLine(s.lines[i])
          if cnt > ROWS then break end
          first = i
        end
        s.top = first
      end
      s.top = math.max(1, math.min(s.top, n))
      local y = 2
      for i = s.top, math.min(n, s.top + ROWS - 1) do
        local l = s.lines[i]
        local c = lineColor(l)
        for _, w in ipairs(wrapLine(l)) do
          if y > ROWS + 1 then break end
          ui:text(2, y, w, c); y = y + 1
        end
        if y > ROWS + 1 then break end
      end
    end
    if s.mem then ui:text(2, ui.h - 4, ui:cut("ДИСК ПК ПОЛОН — показаны последние строки из памяти", ui.w - 26), COL.bad) end
    if s.follow then ui:text(ui.w - 22, ui.h - 4, ui:pad("  слежу за концом", 22), COL.dim)
    else
      ui:fill(ui.w - 38, ui.h - 4, 38, 1, COL.warn)
      ui:text(ui.w - 37, ui.h - 4, ui:cut("ПРОКРУЧЕНО — нажми КОНЕЦ  " .. s.top .. "/" .. n, 37), COL.black, COL.warn)
    end
  end
  local function scroll(d)
    local n = nLines()
    s.follow = false
    s.scrollAt = now()
    s.top = math.max(1, math.min(n, s.top + d))
    if d > 0 and s.top >= n - ROWS + 1 then s.follow = true end
    dirty = true
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "up" then scroll(-1)
    elseif id == "down" then scroll(1)
    elseif id == "pgup" then scroll(-(ROWS - 2))
    elseif id == "pgdn" then scroll(ROWS - 2)
    elseif id == "end" then s.follow = true; s.chkAt = -1e9; pcall(load); dirty = true end
  end
  function s.key(self, ch, code)
    if code == 200 then scroll(-1) elseif code == 208 then scroll(1)
    elseif code == 201 then scroll(-(ROWS - 2)) elseif code == 209 then scroll(ROWS - 2)
    elseif code == 199 then s.follow = false; s.scrollAt = now(); s.top = 1; dirty = true
    elseif code == 207 then s.follow = true; dirty = true end
  end
  return s
end

function S.tips(addr)
  local s = { page = 1 }
  local ROWS = ui.h - 5
  local lines
  local function build()
    local rec = core:rec(addr)
    if not rec then return {} end
    local st = core:rtOf(addr).st or {}
    local ok, T = pcall(Tips, rec.mode, rec.info, D, st.tg)
    local out = {}
    if not ok then out[1] = { tostring(T), COL.bad }; return out end
    for _, sec in ipairs(T) do
      out[#out + 1] = { sec.h, COL.yel }
      for _, w in ipairs(ui:wrap(sec.t, ui.w - 4)) do out[#out + 1] = { w, COL.text } end
      out[#out + 1] = { "", COL.text }
    end
    return out
  end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    lines = lines or build()
    local pages = math.max(1, math.ceil(#lines / ROWS))
    if s.page > pages then s.page = pages end
    header("СОВЕТЫ: " .. modeT(rec) .. "   стр. " .. s.page .. "/" .. pages)
    local y = 2
    for i = (s.page - 1) * ROWS + 1, math.min(#lines, s.page * ROWS) do
      ui:text(3, y, lines[i][1], lines[i][2]); y = y + 1
    end
    ui:bar({ { "prev", "◄ ПРЕД", COL.btn }, { "next", "СЛЕД ►", COL.btn }, { "back", "НАЗАД", COL.btn2 } })
  end
  function s.touch(self, id)
    local pages = math.max(1, math.ceil(#(lines or {}) / ROWS))
    if id == "back" then pop()
    elseif id == "prev" then s.page = (s.page > 1) and s.page - 1 or pages; dirty = true
    elseif id == "next" then s.page = (s.page < pages) and s.page + 1 or 1; dirty = true end
  end
  function s.key(self, ch, code)
    if code == 201 or code == 200 then s:touch("prev") elseif code == 209 or code == 208 then s:touch("next") end
  end
  return s
end

function S.rename(addr)
  local rec = core:rec(addr)
  local s = { value = rec and rec.name or "", lang = "ru" }
  local MAX = 24
  local function done()
    local v = (s.value:gsub("^%s+", ""):gsub("%s+$", ""))
    if v == "" then say("Имя не может быть пустым.", COL.bad); return end
    pop()
    core:rename(addr, v, function(ok, msg, later)
      if ok then say("Новое имя: " .. v .. (later and (". " .. tostring(msg)) or ""), COL.ok, 6)
      else say("Имя сохранено на ПК, робот: " .. tostring(msg), COL.warn, 6) end
    end)
  end
  local function addCh(c) if unicode.len(s.value) < MAX then s.value = s.value .. c end; dirty = true end
  function s.draw()
    local r = core:rec(addr)
    if not r then pop(); return end
    header("НОВОЕ ИМЯ: " .. r.name)
    ui:text(4, 3, "Напиши имя на клавиатуре или кнопками внизу (до " .. MAX .. " букв):", COL.text)
    ui:fill(4, 5, ui.w - 8, 3, COL.black)
    ui:text(6, 6, ui:cut(s.value .. "█", ui.w - 12), COL.grn, COL.black)
    ui:text(4, 9, "Enter — готово, Esc — отмена.", COL.dim)
    ui:keyboard(nil, s.lang, 0)
  end
  function s.touch(self, id)
    if not id then return end
    if id:sub(1, 2) == "c:" then addCh(id:sub(3))
    elseif id == "kSPC" then addCh(" ")
    elseif id == "kBSP" then s.value = unicode.sub(s.value, 1, -2); dirty = true
    elseif id == "kCLR" then s.value = ""; dirty = true
    elseif id == "kLANG" then s.lang = (s.lang == "ru") and "en" or "ru"; dirty = true
    elseif id == "kOK" then done()
    elseif id == "kHIDE" then pop() end
  end
  function s.key(self, ch, code)
    if code == 28 or code == 156 then done()
    elseif code == 1 then pop()
    elseif code == 14 then s.value = unicode.sub(s.value, 1, -2); dirty = true
    elseif ch and ch >= 32 then addCh(unicode.char(ch)) end
  end
  return s
end

-- помечаем меню робота, чтобы после запуска вернуться в него
do
  local mk = S.robot
  S.robot = function(addr) local s = mk(addr); s.isRobot = true; return s end
end

---------------------------------------------------------------- события
local function pullEv(t)
  local r = table.pack(pcall(event.pull, t))
  if r[1] then return table.pack(table.unpack(r, 2, r.n)) end
  if tostring(r[2]):find("interrupted", 1, true) then return { "interrupted", n = 1 } end
  error(r[2], 0)
end

local function onTouch(ev)
  local x, y, who = ev[3], ev[4], ev[6]
  local s = top()
  if s.claim then
    if type(who) == "string" and who ~= "" then
      core:setOwner(who)
      replace(S.main())
      say("Владелец этого ПК: " .. who, COL.ok, 6)
    end
    return
  end
  if s.claimCo and type(who) == "string" and who ~= "" and not core:isMain(who) then
    s:other(who)
    return
  end
  if not core:isOwner(who) then
    say("Управлять может только владелец (или совладелец). Главный: " .. tostring(core:owner()), COL.bad, 3)
    return
  end
  if viewer ~= who then
    -- сменился игрок у экрана: кнопки владельцев видит только главный владелец
    local was = core:isMain(viewer)
    viewer = who
    if was ~= core:isMain(who) then dirty = true end
  end
  if s.mainOnly and not core:isMain(who) then
    say("Это может только главный владелец: " .. tostring(core:owner()), COL.bad, 4)
    pop()
    return
  end
  local id = ui:hit(x, y)
  if s.touch then s:touch(id, x, y) end
end

local function onKey(ev)
  local s = top()
  if s.claim then return end
  if not core:isOwner(ev[5]) then return end
  if s.mainOnly and not core:isMain(ev[5]) then return end
  if s.key then s:key(ev[3], ev[4]) end
end

local function crashNote(e)
  pcall(function()
    local f = io.open(DIR .. "/pc_crash.log", "a")
    if f then f:write(N.fmtTime(N.realNow(DIR), core.cfg.tz) .. "  " .. tostring(e) .. "\n"); f:close() end
  end)
end

local startedAt, goodMarked = now(), false
local function loop()
  local lastDraw, nextAuto = -1e9, 0
  local errs, errAt = 0, 0
  while running do
    local ok, err = pcall(function()
      local ev = pullEv(0.25)
      local n = ev[1]
      if n == "modem_message" then core:onSignal(ev)
      elseif n == "touch" then onTouch(ev)
      elseif n == "key_down" then onKey(ev)
      elseif n == "interrupted" then running = false; return end
      core:tick()
      autoPushTick()
      if not goodMarked and UPD and now() - startedAt > 15 then
        goodMarked = true
        local fl = UPD.markGood(DIR)
        if fl then say("ПК обновлён до " .. tostring(fl.v) .. " и работает. Роботы обновятся по сети.", COL.ok, 8) end
      end
      local s = top()
      if s.tick then s:tick() end
      local t = now()
      if core.changed then
        core.changed = false
        if s.live then s.wantDraw = true end
      end
      if s.wantDraw and t - lastDraw >= 1 then s.wantDraw = false; dirty = true end
      if s.auto and t >= nextAuto then dirty = true end
      if toast and toast.untilT and t >= toast.untilT then toast = nil; dirty = true end
      if dirty then
        dirty = false
        lastDraw = t
        nextAuto = t + (s.auto or 1e9)
        s.draw(s)
        if top() == s then drawToast() else dirty = true end
      end
    end)
    if not ok then
      crashNote(err)
      local t = now()
      if t - errAt > 20 then errs = 0 end
      errs, errAt = errs + 1, t
      if errs > 5 then error(err, 0) end
      pcall(setRes, 80, 25)
      stack = { core:owner() and S.main() or S.claim() }
      say("Ошибка экрана: " .. tostring(err), COL.bad, 8)
      dirty = true
    end
  end
end

local function restore()
  pcall(function()
    gpu.setResolution(oldW, oldH)
    gpu.setBackground(0x000000)
    gpu.setForeground(0xFFFFFF)
    gpu.fill(1, 1, oldW, oldH, " ")
  end)
  pcall(function() require("term").clear() end)
end

---------------------------------------------------------------- запуск
if UPD then
  local r = UPD.takeResult(DIR)
  if r and r:find("^rollback") then toast = { text = "Обновление ПК не заработало — возвращена прежняя версия.", color = COL.bad, untilT = now() + 15 } end
end
local backoff = 2
while true do
  stack = { core:owner() and S.main() or S.claim() }
  dirty, running = true, true
  local ok, err = pcall(loop)
  pcall(core.save, core, true)
  if ok or not running then break end
  crashNote("АВАРИЯ: " .. tostring(err))
  pcall(function()
    ui:clear("Ошибка — перезапуск")
    ui:para(3, 4, ui.w - 6, "Пульт упал и сейчас перезапустится сам (через " .. backoff .. " с).\n\nОшибка: " .. tostring(err) .. "\n\nЖурнал ошибок: " .. DIR .. "/pc_crash.log\nCtrl+Alt+C — выйти.", COL.warn)
  end)
  local t0 = now()
  local quit = false
  while now() - t0 < backoff do
    local ev = pullEv(0.5)
    if ev[1] == "interrupted" then quit = true; break end
    if ev[1] == "modem_message" then pcall(core.onSignal, core, ev) end
  end
  if quit then break end
  backoff = math.min(30, backoff * 2)
end
if net then pcall(net.close, net) end
restore()
print("Пульт ic2farm закрыт. Снова: farm")
