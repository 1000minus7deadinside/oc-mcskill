-- agent.lua : универсальный агент робота для монитора МЭ.
-- Объявляет себя ПК (имя, энергия, слот, программа) и выполняет команды по беспроводной сети.
-- Запуск: agent
local DIR = "/home/ae_robot/"
if not package.path:find(DIR, 1, true) then package.path = DIR .. "?.lua;" .. package.path end

local component = require("component")
local computer = require("computer")
local event = require("event")
local robot = require("robot")
local fs = require("filesystem")

local function loadNet()
  local ok, n = pcall(require, "ae_net")
  if ok then return n end
  local fn = loadfile("/home/ae_robot/ae_net.lua") or loadfile("/home/ae/ae_net.lua")
  if not fn then error("нет ae_net.lua", 0) end
  return fn()
end
local NetLib = loadNet()

local PORT = 4720
local PROGDIR = "/home/rprog/"
local NAMEF = "/home/ae_robot/name.txt"

local function readName()
  local f = io.open(NAMEF, "r")
  if f then local s = f:read("*l"); f:close(); if s and s ~= "" then return s end end
  return "робот-" .. tostring(computer.address()):sub(1, 4)
end

local function listProgs()
  local out = {}
  if not fs.exists(PROGDIR) then return out end
  for name in fs.list(PROGDIR) do
    if name:sub(-4) == ".lua" then out[#out + 1] = name:sub(1, -5) end
  end
  table.sort(out)
  return out
end

local function energyPct()
  local e, m = computer.energy(), computer.maxEnergy()
  if not m or m <= 0 then return 0, e, m end
  return math.floor(e / m * 100), e, m
end

local modemAddr = component.list("modem", true)()
if not modemAddr then io.stderr:write("Нет сетевой карты (Wireless Network Card или Linked Card)\n"); return end
local modem = component.proxy(modemAddr)
local net = NetLib.new(modem, PORT, 400)

local state = {
  running = true, prog = nil, progName = nil, pstate = "ожидание",
  args = {}, stop = false, name = readName(),
}

local function announce()
  local pct, e, m = energyPct()
  net:send(nil, "hello", {
    name = state.name, energy = e, energyMax = m, energyPct = pct,
    slot = robot.selectedSlot(), prog = state.progName, state = state.pstate,
    progs = listProgs(),
  })
end

local function reply(to, ok, msg)
  net:send(to, ok and "ack" or "err", { msg = msg, err = (not ok) and msg or nil })
end

local api = {}
function api.shouldStop() return state.stop or not state.running end
function api.sleep(t) 
  local t0 = computer.uptime()
  while computer.uptime() - t0 < (t or 0) do
    if api.shouldStop() then return false end
    local ev = table.pack(event.pull(math.min(0.1, t0 + t - computer.uptime())))
    if ev[1] == "interrupted" then state.running = false; return false end
    if ev[1] == "modem_message" then
      local from, typ, body = net:accept(ev)
      if from and typ == "cmd" and body and body.cmd == "stop" then state.stop = true; return false end
    end
  end
  return true
end
function api.setState(s) state.pstate = tostring(s or "") end

local function loadProg(name)
  name = tostring(name or ""):gsub("[^%w_%-]", "")
  if name == "" then return nil, "пустое имя" end
  local path = PROGDIR .. name .. ".lua"
  if not fs.exists(path) then return nil, "нет программы " .. path end
  local fn, err = loadfile(path)
  if not fn then return nil, err end
  local ok, mod = pcall(fn)
  if not ok then return nil, tostring(mod) end
  if type(mod) ~= "table" then return nil, "программа должна вернуть таблицу" end
  return mod
end

local function stopProg()
  state.stop = true
  if state.prog and state.prog.stop then pcall(state.prog.stop, api) end
  state.prog, state.progName, state.pstate, state.stop = nil, nil, "ожидание", false
end

local function startProg(name, args)
  stopProg()
  local mod, err = loadProg(name)
  if not mod then return false, err end
  state.prog, state.progName, state.args, state.stop = mod, name, args or {}, false
  state.pstate = "запуск"
  if mod.start then
    local ok, e = pcall(mod.start, api, state.args)
    if not ok then stopProg(); return false, tostring(e) end
  end
  state.pstate = "работает"
  return true
end

local function writeProg(name, data)
  name = tostring(name or ""):gsub("[^%w_%-]", "")
  if name == "" or type(data) ~= "string" then return false, "плохие данные" end
  if not fs.exists(PROGDIR) then fs.makeDirectory(PROGDIR) end
  local path = PROGDIR .. name .. ".lua"
  local fn, err = load(data, "=" .. path, "t", {})
  if not fn then return false, "синтаксис: " .. tostring(err) end
  local f, e = io.open(path, "w")
  if not f then return false, e end
  f:write(data); f:close()
  return true
end

print("Агент робота «" .. state.name .. "» порт " .. PORT .. ". Ctrl+C — выход.")
announce()
local nextHello = computer.uptime() + 3

while state.running do
  local now = computer.uptime()
  if now >= nextHello then announce(); nextHello = now + 3 end
  if state.prog and state.prog.tick and not state.stop then
    local ok, err = pcall(state.prog.tick, api, state.args)
    if not ok then
      state.pstate = "ошибка: " .. tostring(err)
      state.prog = nil
    elseif state.prog.done then
      stopProg()
    end
  end
  local ev = table.pack(event.pull(0.1))
  if ev[1] == "interrupted" then state.running = false
  elseif ev[1] == "modem_message" then
    local from, typ, body = net:accept(ev)
    if from and typ == "ping" then announce()
    elseif from and typ == "cmd" then
      local cmd = body and body.cmd
      if cmd == "stop" then stopProg(); reply(from, true, "остановлен")
      elseif cmd == "list" then net:send(from, "plist", { progs = listProgs() }); reply(from, true, "список")
      elseif cmd == "start" then
        local ok, err = startProg(body.prog, body.args)
        reply(from, ok, ok and ("запущен " .. tostring(body.prog)) or tostring(err))
      elseif cmd == "name" and body.name then
        state.name = tostring(body.name):sub(1, 40)
        local f = io.open(NAMEF, "w"); if f then f:write(state.name); f:close() end
        reply(from, true, "имя " .. state.name)
      else reply(from, false, "неизвестная команда") end
      announce()
    elseif from and typ == "push" then
      local ok, err = writeProg(body.name, body.data)
      reply(from, ok, ok and ("записано " .. tostring(body.name)) or tostring(err))
      announce()
    end
  end
end

stopProg()
net:close()
print("Агент остановлен.")
