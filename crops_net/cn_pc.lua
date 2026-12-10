-- cn_pc.lua : «Пульт роботов IC2» — программа ПК (OpenComputers 1.7.10, OpenOS, Lua 5.2). Версия 1.1.0
-- Запуск: crops          — пульт с кнопками (касание экрана)
--         crops owner    — сбросить владельца (следующий, кто коснётся экрана, станет владельцем)
-- Нужно: экран и видеокарта 2 или 3 уровня, клавиатура, беспроводная сетевая карта (Wireless Network Card).
local args = { ... }
local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local unicode = require("unicode")

local DIR = "/home/cnet"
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
local N = mod("cn_net")
local U = mod("cn_ui")
local Core = mod("cn_core")(N)
local Tips = mod("cn_tips")
local D = mod("crops_data", true)
local PL = mod("auto_plan", true)     -- план цепочек для робота АВТО 9x9 (если нет файла — экран плана упрощённый)
local VERSION = N.VERSION

if not fs.exists(DIR) then fs.makeDirectory(DIR) end

---------------------------------------------------------------- команды без экрана
if args[1] == "owner" then
  local core = Core.new({ dir = DIR })
  core.cfg.owner = nil
  core.cfg.co = {}
  core:save(true)
  print("Владелец сброшен. Запусти crops — кто первым коснётся экрана, станет владельцем.")
  return
end
if args[1] == "help" or args[1] == "-h" then
  print("crops        — пульт роботов (касание экрана)")
  print("crops owner  — сбросить владельца ПК (и всех совладельцев)")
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
local KIND_T = { max = "3x3 MAX", crops = "9x9", auto = "АВТО 9x9" }
local function phaseText(kind, ph)
  if ph == nil then return "—" end
  if kind == "max" then
    return ({ [1] = "фаза 1: урожай до 31, рост до 23", [2] = "фаза 2: рост 24→31 (быстрый круг)", finish = "снимает поле",
      done = "готово" })[ph] or tostring(ph)
  end
  if kind == "auto" then
    return ({ prep = "подготовка поля", discover = "открытие вида", stat = "прокачка генов", top = "прокачка (сбор топ-семян)",
      finish = "сбор поля", wait = "ждёт ресурсы", done = "готово" })[ph] or tostring(ph)
  end
  return ({ discover = "открытие вида", stat = "прокачка генов", top = "сбор топ-семян", finish = "сбор поля",
    done = "готово" })[ph] or tostring(ph)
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
  if s == "run" and st.need then return "Ждёт: " .. tostring(st.need), COL.bad, COL.text end
  if s == "run" then return "Работает" .. (tg and (": " .. tg) or ""), COL.ok, COL.text end
  if s == "stopping" then return "Остановится после обхода" .. (tg and (": " .. tg) or ""), COL.warn, COL.black end
  if s == "restart" then return "СБОЙ! Перезапуск через " .. tostring(st.ra or "?") .. " с", COL.bad, COL.text end
  if s == "done" then return "СЕМЕЧКО ГОТОВО" .. (tg and (": " .. tg) or ""), COL.sel, COL.text end
  return "Ждёт команды" .. (st.note and (" (" .. st.note .. ")") or ""), COL.btn, COL.text
end

-- большая метка состояния для списка: В РАБОТЕ / ОШИБКА / ОСТАНОВЛЕН / НЕТ СВЯЗИ (текст, фон, цвет текста, причина)
local GRAY = 0x808080
local function statusLabel(addr)
  local st = core:rtOf(addr).st or {}
  if not core:online(addr) then return "НЕТ СВЯЗИ", GRAY, COL.black, nil end
  if st.s == "restart" then return "ОШИБКА", COL.bad, COL.text, "сбой программы, перезапуск через " .. tostring(st.ra or "?") .. " с" end
  if st.bad and (st.s == "run" or st.s == "stopping") then return "ОШИБКА", COL.bad, COL.text, st.bad end
  if st.s == "run" or st.s == "stopping" then return "В РАБОТЕ", COL.ok, COL.text, nil end
  return "ОСТАНОВЛЕН", COL.warn, COL.black, nil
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
      ui:clear("ПУЛЬТ РОБОТОВ IC2  v" .. VERSION)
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
      header("ПУЛЬТ РОБОТОВ IC2  v" .. VERSION)
      local on, all = core:countOnline()
      ui:btn("robots", 11, 3, 58, 5, "РОБОТЫ   (на связи " .. on .. " из " .. all .. ")", COL.btn)
      local y = 9
      if core:isMain(viewer) then
        -- только главный владелец (последнее касание — его)
        ui:btn("addco", 11, y, 28, 3, "ДОБАВИТЬ ВЛАДЕЛЬЦА", COL.ok)
        ui:btn("coList", 41, y, 28, 3, "УБРАТЬ ДОСТУП", COL.btn2)
        y = y + 4
      end
      ui:btn("exit", 11, y, 58, 3, "ВЫХОД", COL.bad)
      local py = y + 4
      if not net then
        ui:para(4, py, ui.w - 8, "В ПК НЕТ СЕТЕВОЙ КАРТЫ! Вставь беспроводную сетевую карту (Wireless Network Card) и перезапусти: crops", COL.bad)
      elseif not net.wireless then
        ui:para(4, py, ui.w - 8, "Сетевая карта не беспроводная. Нужна беспроводная (Wireless Network Card), иначе роботы не услышат ПК.", COL.warn)
      else
        ui:para(4, py, ui.w - 8, "Новый робот появится сам: на роботе введи  crops  и задай имя.", COL.dim)
      end
      if not core:isMain(viewer) and core:owner() then
        ui:para(4, ui.h - 2, ui.w - 8, "Главный владелец: коснись экрана — появятся кнопки «Добавить владельца» и «Убрать доступ».", COL.dim, 2)
      end
    end,
    touch = function(self, id)
      if id == "robots" then push(S.list())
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
      ui:para(4, 5, ui.w - 8, "Роботов пока нет.\n\nНа роботе введи  crops  — он спросит имя и сам появится в этом списке.\n\nВ роботе и в ПК должна стоять беспроводная сетевая карта.", COL.text)
    end
    for i = (s.page - 1) * PER + 1, math.min(#list, s.page * PER) do
      local r = list[i]
      local y = 3 + (i - (s.page - 1) * PER - 1) * 4
      local txt = robotState(r.addr)
      local lab, lbg, lfg, why = statusLabel(r.addr)
      local LW = 18
      local rw = ui.w - 2 - LW
      ui:fill(2, y, rw, 3, COL.btn)
      ui:text(4, y, ui:cut((r.online and "● " or "○ ") .. r.rec.name .. "   [" .. (KIND_T[r.rec.kind] or "?") .. "]", rw - 4), COL.yel, COL.btn)
      ui:text(4, y + 1, ui:cut(txt, rw - 4), COL.text, COL.btn)
      if why then ui:text(4, y + 2, ui:cut("!! " .. why, rw - 4), COL.yel, COL.btn) end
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

function S.robot(addr)
  local s = { live = true, auto = 2 }
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local rt = core:rtOf(addr)
    local st = rt.st or {}
    header(rec.name .. "   [" .. (KIND_T[rec.kind] or "?") .. "]")
    local txt, bg, fg = robotState(addr)
    if not core:online(addr) then
      ui:fill(2, 3, ui.w - 2, 4, COL.bad)
      ui:text(4, 3, ui:cut("НЕТ СВЯЗИ С РОБОТОМ" .. (core:silence(addr) and (" — уже " .. mins(core:silence(addr))) or ""), ui.w - 6), COL.yel, COL.bad)
      ui:text(4, 5, ui:cut("Разрядился, выключен, далеко или нет беспроводной карты.", ui.w - 6), COL.text, COL.bad)
      if st.tg then ui:text(4, 6, ui:cut("Последнее: " .. sname(st.tg) .. ", " .. phaseText(rec.kind, st.ph), ui.w - 6), COL.text, COL.bad) end
    else
      local lab, lbg, lfg, why = statusLabel(addr)
      ui:fill(2, 3, 14, 1, lbg)
      ui:text(2 + math.floor((14 - unicode.len(lab)) / 2), 3, lab, lfg, lbg)
      ui:fill(16, 3, ui.w - 15, 1, bg)
      ui:text(18, 3, ui:cut(why or txt, ui.w - 20), fg, bg)
      local l2 = st.tg and ("Культура: " .. sname(st.tg) .. "   " .. phaseText(rec.kind, st.ph)) or "Культура не выбрана — нажми ЗАПУСТИТЬ."
      if rec.kind == "auto" and st.tg and (tonumber(st.nst) or 0) > 0 then
        l2 = l2 .. "   шаг " .. tostring(st.step) .. "/" .. tostring(st.nst) .. ": " .. sname(st.sid)
      end
      ui:text(4, 4, ui:cut(l2, ui.w - 6), COL.text)
      local l3 = "Лучшее: " .. gtxt(st.best) .. "     Энергия: " .. tostring(st.en or "?") .. "%"
      if st.cnt and st.cnt.stick then l3 = l3 .. "     Палки: " .. tostring(st.cnt.stick) end
      ui:text(4, 5, ui:cut(l3, ui.w - 6), COL.text)
      if type(st.w) == "table" and st.w[1] then ui:text(4, 6, ui:cut("!! " .. st.w[1], ui.w - 6), COL.bad)
      elseif st.err then ui:text(4, 6, ui:cut("Сбой: " .. st.err, ui.w - 6), COL.bad)
      elseif st.last then ui:text(4, 6, ui:cut(st.last, ui.w - 6), COL.dim) end
    end
    if rec.kind == "auto" then
      local bw = math.floor((ui.w - 5) / 4)
      local function b(id, col, row, label, color) ui:btn(id, 2 + (col - 1) * (bw + 1), 8 + (row - 1) * 4, bw, 3, label, color) end
      b("start", 1, 1, "ЗАПУСТИТЬ", COL.ok)
      b("stop", 2, 1, "СТОП", COL.warn)
      b("status", 3, 1, "СТАТУС", COL.btn)
      b("field", 4, 1, "ПОЛЕ", COL.btn)
      b("log", 1, 2, "ЛОГ", COL.btn)
      b("tips", 2, 2, "СОВЕТЫ", COL.btn)
      b("plan", 3, 2, "ПЛАН", COL.btn)
      b("mut", 4, 2, "НАМУТИЛОСЬ", COL.sel)
      b("rename", 1, 3, "ПЕРЕИМЕНОВАТЬ", COL.btn2)
      b("del", 2, 3, "УДАЛИТЬ", COL.btn2)
      b("back", 4, 3, "НАЗАД", COL.sel)
      return
    end
    local bw = math.floor((ui.w - 4) / 3)
    local function b(id, col, row, label, color) ui:btn(id, 2 + (col - 1) * (bw + 1), 8 + (row - 1) * 4, bw, 3, label, color) end
    b("start", 1, 1, "ЗАПУСТИТЬ", COL.ok)
    b("stop", 2, 1, "СТОП", COL.warn)
    b("status", 3, 1, "СТАТУС", COL.btn)
    b("field", 1, 2, "ПОЛЕ", COL.btn)
    b("log", 2, 2, "ЛОГ", COL.btn)
    b("tips", 3, 2, "СОВЕТЫ", COL.btn)
    b("rename", 1, 3, "ПЕРЕИМЕНОВАТЬ", COL.btn2)
    b("del", 2, 3, "УДАЛИТЬ ИЗ СПИСКА", COL.btn2)
    b("back", 3, 3, "НАЗАД", COL.sel)
  end
  function s.touch(self, id)
    local rec = core:rec(addr)
    if not rec then pop(); return end
    if id == "back" then pop()
    elseif id == "start" then push(S.start(addr))
    elseif id == "stop" then push(S.stop(addr))
    elseif id == "status" then push(S.status(addr))
    elseif id == "field" then push(S.field(addr))
    elseif id == "log" then push(S.log(addr))
    elseif id == "tips" then push(S.tips(addr))
    elseif id == "plan" then push(S.plan(addr))
    elseif id == "mut" then push(S.mut(addr))
    elseif id == "rename" then push(S.rename(addr))
    elseif id == "del" then
      push(S.confirm("Удалить «" .. rec.name .. "»?",
        "Робот «" .. rec.name .. "» и его журнал на ПК будут удалены из списка.\n\nЕсли робот включён и пульт на нём запущен, он через несколько секунд снова появится в списке (с новым журналом). Чтобы убрать насовсем — выключи робота или сними с него пульт.",
        "УДАЛИТЬ", COL.bad, function() core:remove(addr); pop(); say("Робот удалён из списка.", COL.ok) end))
    end
  end
  return s
end

-- выбор культуры
function S.start(addr)
  local s = { page = 1, live = true }
  local PER = 10
  local list = (D and D.order) or {}
  do
    local rec = core:rec(addr)
    if rec and rec.kind == "auto" and PL and PL.UNSUPPORTED then
      local t = {}
      for _, id in ipairs(list) do if not PL.UNSUPPORTED[id] then t[#t + 1] = id end end
      list = t
    end
  end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local st = core:rtOf(addr).st or {}
    header("ЗАПУСК: " .. rec.name)
    local pages = math.max(1, math.ceil(#list / PER))
    if s.page > pages then s.page = pages end
    local canContinue = st.tg and st.ph ~= nil and st.ph ~= "done" and st.s ~= "done"
    if not D then
      ui:para(3, 3, ui.w - 6, "На ПК нет списка культур (crops_data.lua). Переустанови пульт: установщик скачает его.", COL.bad)
    elseif canContinue then
      ui:btn("cont", 2, 3, ui.w - 2, 3, "ПРОДОЛЖИТЬ: " .. sname(st.tg) .. "  (" .. phaseText(rec.kind, st.ph) .. ")", COL.ok)
    elseif rec.kind == "auto" then
      ui:para(3, 3, ui.w - 6, "Выбери культуру. ПК покажет план и что положить в сундук 1 «Всё для робота».", COL.text)
    else
      ui:para(3, 3, ui.w - 6, "Выбери культуру. Перед запуском положи семена в сундук «Семена от игрока».", COL.text)
    end
    local cw = math.floor((ui.w - 3) / 2)
    for i = (s.page - 1) * PER + 1, math.min(#list, s.page * PER) do
      local k = i - (s.page - 1) * PER - 1
      local col, row = math.floor(k / 5), k % 5
      local id = list[i]
      local sp = D.species[id] or {}
      local label = string.format("%2d. %s%s", i, sname(id), sp.ore and " [руда]" or "")
      local color = (st.tg == id) and COL.sel or COL.btn
      rowBtn("sp:" .. id, 2 + col * (cw + 1), 7 + row * 3, cw, 2, label, nil, color)
    end
    ui:bar({ { "back", "НАЗАД", COL.btn2 }, { "prev", "◄ ПРЕД", COL.btn }, { "next", "СЛЕД ►  " .. s.page .. "/" .. pages, COL.btn } })
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "prev" then s.page = s.page - 1; if s.page < 1 then s.page = math.max(1, math.ceil(#list / PER)) end; dirty = true
    elseif id == "next" then s.page = s.page + 1; if s.page > math.max(1, math.ceil(#list / PER)) then s.page = 1 end; dirty = true
    elseif id == "cont" then push(S.startConfirm(addr, nil))
    elseif id and id:sub(1, 3) == "sp:" then push(S.startConfirm(addr, id:sub(4))) end
  end
  return s
end

function S.startConfirm(addr, target)
  local s = { live = true, page = 1 }
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    if rec.kind == "auto" then return S.autoConfirmDraw(s, addr, target) end
    local rt = core:rtOf(addr)
    local st = rt.st or {}
    local tg = target or st.tg
    local sp = D and D.species[tg] or {}
    header((target and "Культура: " or "Продолжить: ") .. sname(tg))
    local lines = {}
    local function add(t, c) lines[#lines + 1] = { t, c or COL.text } end
    add(tostring(sp.ru or sname(tg)) .. "   (tier " .. tostring(sp.tier or "?") .. ")", COL.yel)
    if sp.needs and sp.needs ~= "" then add("Условия: " .. sp.needs) end
    if sp.ore then add("!! ПОД ГРЯДКОЙ (1–3 блока ниже каждой клетки): " .. sp.ore, COL.warn) end
    local info = rec.info or {}
    if rec.kind == "max" then
      add("Положи в «Семена от игрока» 1–5 семян этой культуры (любые гены, лучше 4–5).")
      add("Цель: 31 / 31 / 0–1.")
    else
      if type(sp.parents) == "table" and #sp.parents > 0 then
        local n = {}
        for _, p in ipairs(sp.parents) do n[#n + 1] = sname(p) end
        add("Выводится из: " .. table.concat(n, ", ") .. " (" .. tostring(sp.chance) .. ")")
      end
      if D and D.startText then add("Положи в «Семена от игрока»: " .. D.startText(tg)) end
      local g = type(info.goal) == "table" and info.goal or { gr = 23, ga = 31, re = 1 }
      add("Цель: " .. tostring(g.gr) .. " / " .. tostring(g.ga) .. " / 0–" .. tostring(g.re) .. ".")
    end
    if sp.extra then add("* Этой культуры может не быть на сервере — проверь в NEI.", COL.warn) end
    local canStart = true
    if not core:online(addr) then
      add(""); add("Робот не на связи — запустить нельзя.", COL.bad); canStart = false
    elseif st.s == "run" or st.s == "stopping" or st.s == "restart" then
      if st.tg == tg then add(""); add("Робот уже работает с этой культурой.", COL.grn); canStart = false
      else add(""); add("Робот сейчас работает с «" .. sname(st.tg) .. "». Сначала нажми СТОП.", COL.bad); canStart = false end
    elseif target and st.tg and st.tg ~= target and st.ph ~= nil and st.ph ~= "done" and st.s ~= "done" then
      add("")
      if st.ph == "finish" then
        add("Робот не закончил сбор поля для «" .. sname(st.tg) .. "». Сначала ПРОДОЛЖИТЬ.", COL.bad); canStart = false
      else
        add("Сейчас у робота культура «" .. sname(st.tg) .. "». Он сменит её на новую:", COL.warn)
        add("растения старой культуры на поле он заменит новыми.", COL.warn)
      end
    end
    local y = 3
    for _, l in ipairs(lines) do
      for _, w in ipairs(ui:wrap(l[1], ui.w - 6)) do
        if y > ui.h - 6 then break end
        ui:text(4, y, w, l[2]); y = y + 1
      end
    end
    if canStart then ui:btn("go", 6, ui.h - 3, 32, 3, target and "ЗАПУСТИТЬ" or "ПРОДОЛЖИТЬ", COL.ok) end
    ui:btn("back", 42, ui.h - 3, 32, 3, "НАЗАД", COL.btn2)
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "prev" then s.page = math.max(1, s.page - 1); dirty = true
    elseif id == "next" then s.page = s.page + 1; dirty = true
    elseif id == "go" then
      sendCmd(addr, "start", { target = target }, "Робот запускается.", function(ok)
        if ok then
          -- назад в меню робота
          while #stack > 1 and not top().isRobot do stack[#stack] = nil end
          dirty = true
        end
      end)
    end
  end
  return s
end

-- строки плана АВТО 9x9 (цепочка, шаги, время, что положить) — общий код для «Запуск» и «План»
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

function S.autoConfirmDraw(s, addr, target)
  local rec = core:rec(addr)
  local rt = core:rtOf(addr)
  local st = rt.st or {}
  local tg = target or st.tg
  local sp = D and D.species[tg] or {}
  header((target and "АВТО 9x9: " or "Продолжить: ") .. sname(tg))
  local lines = {}
  local function add(t, c) lines[#lines + 1] = { t, c or COL.text } end
  local canStart = true
  if not core:online(addr) then add("Робот не на связи — запустить нельзя.", COL.bad); canStart = false
  elseif st.s == "run" or st.s == "stopping" or st.s == "restart" then
    if st.tg == tg then add("Робот уже работает с этой культурой.", COL.grn) else add("Робот сейчас работает с «" .. sname(st.tg) .. "». Сначала нажми СТОП.", COL.bad) end
    canStart = false
  elseif target and st.tg and st.tg ~= target and st.ph ~= nil and st.ph ~= "done" then
    if st.ph == "finish" then add("Робот не закончил сбор поля для «" .. sname(st.tg) .. "». Сначала ПРОДОЛЖИТЬ.", COL.bad); canStart = false
    else add("Сейчас у робота «" .. sname(st.tg) .. "». Он сменит культуру: старые растения уберёт.", COL.warn) end
  end
  add(tostring(sp.ru or sname(tg)) .. "   (tier " .. tostring(sp.tier or "?") .. ")", COL.yel)
  if sp.needs and sp.needs ~= "" then add("Условия: " .. sp.needs) end
  if sp.ore then add("!! ПОД ГРЯДКОЙ нужна руда: " .. sp.ore .. " — положи в сундук 1, робот подложит сам.", COL.warn) end
  local g = type((rec.info or {}).goal) == "table" and rec.info.goal or { gr = 23, ga = 31, re = 1 }
  add("Цель: " .. tostring(g.gr) .. " / " .. tostring(g.ga) .. " / 0–" .. tostring(g.re) .. ". Лучшие мешки — в сундук 2 «Готовые семена».")
  local prep = type(st.prep) == "table" and st.prep or {}
  local okPlan = autoPlanLines(add, tg, nil, st.stk, rec.info or {}, nil, prep.done, prep.skip)
  if not okPlan then canStart = false end
  if sp.extra then add("* Этой культуры может не быть на сервере — проверь в NEI.", COL.warn) end
  local pages = drawPaged(s, lines, 3, ui.h - 5)
  local bar = {}
  if canStart then bar[#bar + 1] = { "go", target and "ЗАПУСТИТЬ" or "ПРОДОЛЖИТЬ", COL.ok } end
  if pages > 1 then
    bar[#bar + 1] = { "prev", "◄", COL.btn }
    bar[#bar + 1] = { "next", "► " .. s.page .. "/" .. pages, COL.btn }
  end
  bar[#bar + 1] = { "back", "НАЗАД", COL.btn2 }
  ui:bar(bar)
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
      ui:btn("soft", 4, 5, ui.w - 6, 3, "ПОСЛЕ ОБХОДА  (лучше так)", COL.ok)
      ui:text(6, 9, ui:cut("Робот закончит текущий круг по полю, вернётся домой и встанет.", ui.w - 8), COL.text)
      ui:btn("now", 4, 11, ui.w - 6, 3, "СРАЗУ", COL.warn)
      ui:para(6, 15, ui.w - 8, "Робот прервётся на ближайшем безопасном шаге (перед следующим перелётом) и полетит домой. Ничего не теряется: в следующий раз он продолжит с того же места.", COL.text)
      ui:btn("back", 4, ui.h - 3, ui.w - 6, 3, "ОТМЕНА", COL.btn2)
    end,
    touch = function(self, id)
      if id == "back" then pop()
      elseif id == "soft" then sendCmd(addr, "stop", {}, "Остановится после обхода."); pop()
      elseif id == "now" then sendCmd(addr, "stopnow", {}, "Останавливается."); pop() end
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
    header("СТАТУС: " .. rec.name .. "   [" .. (KIND_T[rec.kind] or "?") .. "]")
    local rows = {}
    local function row(k, v, c) rows[#rows + 1] = { k, tostring(v), c } end
    local txt = robotState(addr)
    row("Состояние", txt, core:online(addr) and COL.grn or COL.bad)
    local sil = core:silence(addr)
    row("Связь", core:online(addr) and ("есть (ответ " .. mins(sil or 0) .. " назад)") or ("НЕТ" .. (sil and (" уже " .. mins(sil)) or "")), core:online(addr) and COL.text or COL.bad)
    row("Культура", st.tg and sname(st.tg) or "не выбрана")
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
      if st.need then row("Не хватает", tostring(st.need) .. " → положи в сундук 1", COL.bad) end
      local pr = type(st.prep) == "table" and st.prep or {}
      row("Поле", pr.done and ("готово" .. ((tonumber(pr.skip) or 0) > 0 and (", пропущено клеток: " .. pr.skip .. " (вода/блок)") or ""))
        or ("подготовка " .. tostring(pr.n or 0) .. " из " .. tostring(pr.all or 81) .. ((tonumber(pr.skip) or 0) > 0 and (", пропуск " .. pr.skip) or "")))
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
    ui:text(3, ui.h - 4, ui:cut("Пульт робота v" .. tostring(st.v or "?") .. "   программа v" .. tostring(st.pv or "?"), ui.w - 4), COL.dim)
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
    if c.id then
      t = t .. sname(c.id) .. "  " .. gtxt(c)
      if c.sz then t = t .. ", размер " .. c.sz end
      if c.f then t = t .. "  — ЧУЖАЯ КУЛЬТУРА" end
    elseif c.ch then
      t = t .. "потомок" .. (c.ch.gr and (" " .. gtxt(c.ch)) or "") .. (c.ch.p == "goal" and " — ЦЕЛЬ, ждёт дозревания" or " — ждёт дозревания")
    elseif c.sk then t = t .. "ПРОПУСК — вода или неразрушимый блок (робот не трогает)"
    elseif c.np then t = t .. "ещё не подготовлена"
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
            elseif c.sk then
              bg = 0x1E5AA8; l1 = "ВОДА"; l2 = "пропуск"
            elseif c.np then
              bg = 0x6B4226; l1 = "земля"; l2 = "не готово"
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
      ui:text(2, ui.h - 5, ui:cut("▼ дом робота (x=0).  Зелёный — родитель, синий — скрещивание, фиолет. — нужный потомок" .. (rec.kind == "auto" and ", голубой — вода/пропуск." or "."), ui.w - 2), COL.dim)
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
  local s = { live = true, file = 0, offs = {}, size = 0, gen = nil, top = 1, follow = true }
  local ROWS = ui.h - 6        -- строки 2 .. h-5 (h-4 — строка-подсказка, ниже — кнопки)
  local W = ui.w - 2
  local function path() return core:logPath(addr, s.file) end
  local function index(full)
    local p = path()
    if full then s.offs, s.size = {}, 0 end
    if not fs.exists(p) then s.offs, s.size = {}, 0; return end
    local fsize = fs.size(p) or 0
    if fsize < s.size then s.offs, s.size = {}, 0 end
    if fsize == s.size then return end
    local f = io.open(p, "r")
    if not f then return end
    local pos = s.size
    if pos == 0 then s.offs = { 0 } end
    f:seek("set", pos)
    while true do
      local chunk = f:read(4096)
      if not chunk or chunk == "" then break end
      local i = 0
      while true do
        i = chunk:find("\n", i + 1, true)
        if not i then break end
        s.offs[#s.offs + 1] = pos + i
      end
      pos = pos + #chunk
    end
    f:close()
    s.size = pos
  end
  local function nLines()
    local n = #s.offs
    if n > 0 and s.offs[n] >= s.size then n = n - 1 end   -- последняя «строка» после \n пуста
    return n
  end
  local function readLines(from, to)
    local out = {}
    local f = io.open(path(), "r")
    if not f then return out end
    for i = from, to do
      f:seek("set", s.offs[i])
      local l = f:read("*l")
      out[#out + 1] = l or ""
    end
    f:close()
    return out
  end
  local function wrapLine(l)
    local t = {}
    if l == "" then return { "" } end
    while unicode.len(l) > W do
      t[#t + 1] = unicode.sub(l, 1, W)
      l = "  " .. unicode.sub(l, W + 1)
    end
    t[#t + 1] = l
    return t
  end
  local function lineColor(l)
    if l:find("!!", 1, true) or l:find("Сбой", 1, true) or l:find("ОШИБКА", 1, true) or l:find("НЕТ СВЯЗИ", 1, true) then return COL.bad end
    if l:find("[ПК]", 1, true) or l:find("Команда с ПК", 1, true) then return COL.yel end
    if l:find("***", 1, true) or l:find("ГОТОВ", 1, true) or l:find("ФАЗА", 1, true) then return COL.grn end
    return COL.text
  end
  local function refresh()
    local g = core.logGen[addr]
    if g ~= s.gen then
      local full = (s.gen == nil) or (math.floor((g or 0) / 1000) ~= math.floor((s.gen or 0) / 1000))
      s.gen = g
      if s.file == 0 or full then index(full) end
      return true
    end
    return false
  end
  function s.open() index(true); s.gen = core.logGen[addr] end
  function s.tick() if refresh() and s.file == 0 and s.follow then dirty = true end end
  function s.draw()
    local rec = core:rec(addr)
    if not rec then pop(); return end
    local n = nLines()
    local files = core:logFiles(addr)
    local fname = s.file == 0 and "текущий" or ("архив " .. s.file)
    header("ЛОГ: " .. rec.name .. "   файл: " .. fname .. "   строк: " .. n)
    if n == 0 then
      ui:para(3, 3, ui.w - 6, "Журнал пока пуст. Робот передаёт сюда всё, что делает, пока он на связи с ПК.", COL.dim)
    else
      -- какие строки показать
      local first, rows = s.top, {}
      if s.follow then
        -- с конца: сколько последних строк влезет (с переносами)
        local from = math.max(1, n - ROWS + 1)
        local tail = readLines(from, n)
        local cnt = 0
        first = n
        for i = #tail, 1, -1 do
          cnt = cnt + #wrapLine(tail[i])
          if cnt > ROWS then break end
          first = from + i - 1
        end
        s.top = first
      end
      s.top = math.max(1, math.min(s.top, n))
      local lines = readLines(s.top, math.min(n, s.top + ROWS - 1))
      local y = 2
      for _, l in ipairs(lines) do
        local c = lineColor(l)
        for _, w in ipairs(wrapLine(l)) do
          if y > ROWS + 1 then break end
          ui:text(2, y, w, c); y = y + 1
        end
        if y > ROWS + 1 then break end
      end
      ui:text(ui.w - 22, ui.h - 4, ui:pad(s.follow and "  слежу за концом" or ("  строка " .. s.top .. "/" .. n), 22), COL.dim)
    end
    ui:bar({ { "pgup", "▲▲", COL.btn }, { "up", "▲", COL.btn }, { "down", "▼", COL.btn }, { "pgdn", "▼▼", COL.btn },
      { "end", "КОНЕЦ", COL.ok }, { "file", #files > 1 and "ФАЙЛ" or "—", COL.btn2 }, { "back", "НАЗАД", COL.sel } })
  end
  local function scroll(d)
    local n = nLines()
    if s.follow then s.follow = false end
    s.top = math.max(1, math.min(n, s.top + d))
    if s.top >= n - ROWS + 1 and d > 0 and s.file == 0 then s.follow = true end
    dirty = true
  end
  function s.touch(self, id)
    if id == "back" then pop()
    elseif id == "up" then scroll(-1)
    elseif id == "down" then scroll(1)
    elseif id == "pgup" then scroll(-(ROWS - 2))
    elseif id == "pgdn" then scroll(ROWS - 2)
    elseif id == "end" then s.follow = true; dirty = true
    elseif id == "file" then
      local files = core:logFiles(addr)
      if #files > 1 then
        local nxt = files[1]
        for i, f in ipairs(files) do if f == s.file then nxt = files[i % #files + 1] end end
        s.file = nxt
        index(true)
        s.follow = (s.file == 0)
        s.top = 1
        dirty = true
      end
    end
  end
  function s.key(self, ch, code)
    if code == 200 then scroll(-1) elseif code == 208 then scroll(1)
    elseif code == 201 then scroll(-(ROWS - 2)) elseif code == 209 then scroll(ROWS - 2)
    elseif code == 199 then s.follow = false; s.top = 1; dirty = true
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
    local ok, T = pcall(Tips, rec.kind, rec.info, D, st.tg)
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
    header("СОВЕТЫ: " .. (KIND_T[rec.kind] or "?") .. "   стр. " .. s.page .. "/" .. pages)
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
print("Пульт роботов закрыт. Снова: crops")
