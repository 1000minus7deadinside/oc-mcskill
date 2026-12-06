-- gendustry.lua : автоматический вывод ВСЕХ пчёл через машины Gendustry (Мутатрон + Импринтер + Промышленные пасеки)
-- Запуск: run (авто-перезапуск) или gendustry. Выход: клавиша Q или Ctrl+Alt+C.
local event = require("event")
package.path = "/home/gd/?.lua;" .. package.path
for _, m in ipairs({ "gd_lib", "gd_data", "gd_cfg" }) do package.loaded[m] = nil end
local L   = require("gd_lib")
local D   = require("gd_data")
local cfg = require("gd_cfg")

L.init(cfg)
L.setData(D)

---------------------------------------------------------------- дерево мутаций
local tree = L.load("tree.dat")                      -- из gd_tree.lua (реальное дерево сервера), если есть
local MUTS = (tree and tree.mutations and #tree.mutations > 0) and tree.mutations or D.mutations
local PAIRS, BYPARENT = {}, {}
for _, m in ipairs(MUTS) do
  local a, b = m.a, m.b
  if a > b then a, b = b, a end
  local key = a .. "|" .. b
  local P = PAIRS[key]
  if not P then
    P = { key = key, a = a, b = b, outs = {} }
    PAIRS[key] = P
    BYPARENT[a] = BYPARENT[a] or {}; table.insert(BYPARENT[a], P)
    if b ~= a then BYPARENT[b] = BYPARENT[b] or {}; table.insert(BYPARENT[b], P) end
  end
  table.insert(P.outs, m.c)
end
local function wanted(uid)
  local s = D.species[uid]
  if cfg.skip[uid] then return false end
  if s and s.hol and not cfg.holidays then return false end
  return true
end
local TOTAL = 0
for uid in pairs(D.species) do if wanted(uid) then TOTAL = TOTAL + 1 end end
L.log("Видов в таблице: %d, к выводу: %d, пар мутаций: %d%s", (function() local n = 0 for _ in pairs(D.species) do n = n + 1 end return n end)(),
  TOTAL, (function() local n = 0 for _ in pairs(PAIRS) do n = n + 1 end return n end)(), tree and " (дерево из игры)" or "")

---------------------------------------------------------------- состояние
local S = L.load("state.dat") or {}
S.got = S.got or {}        -- виды, которые уже есть в чистом виде
S.del = S.del or {}        -- выданы трутни
S.pdel = S.pdel or {}      -- выдана принцесса
S.ap = S.ap or {}          -- [i] = {kind, uid, target, stage, t}
S.bad = S.bad or {}        -- пары, которые мутатрон не принял
S.conv = S.conv or {}      -- число неудачных перекрасок подряд по целевому виду
S.convPrefer = S.convPrefer or {}  -- целевой вид -> вид принцессы после неудачи (у неё уже есть нужный ген)
S.runs = S.runs or 0
local function save() L.save("state.dat", S) end
local function nm(uid) local s = D.species[uid or ""]; return s and s.ru or tostring(uid) end

---------------------------------------------------------------- склады
local LIBi, HYBi
local function scanStores(list)
  local idx = {}
  for _, inv in ipairs(list) do
    for _, e in ipairs(L.scan(inv)) do
      local r = L.ident(e.stack)
      if L.isBee(r) and r.uid then
        local x = idx[r.uid]
        if not x then x = { p = {}, d = {}, q = {}, np = 0, nd = 0, nq = 0 }; idx[r.uid] = x end
        local k = r.kind:sub(1, 1)
        table.insert(x[k], { inv = inv, slot = e.slot, size = r.size })
        x["n" .. k] = x["n" .. k] + r.size
      end
    end
    os.sleep(0)
  end
  return idx
end
local function cnt(idx, uid, k) local x = idx[uid]; return x and x["n" .. k] or 0 end
local function take(idx, uid, k)              -- взять (запомнить) один предмет из индекса
  local x = idx[uid]; if not x then return nil end
  local list = x[k]
  for i = #list, 1, -1 do
    local e = list[i]
    if e.size > 0 then
      e.size = e.size - 1; x["n" .. k] = x["n" .. k] - 1
      if e.size == 0 then table.remove(list, i) end
      return e
    end
  end
  return nil
end

---------------------------------------------------------------- планирование
local PENDC = {}               -- кэш pend() на один проход
local function pend(uid)       -- сколько ещё нужных пар используют этот вид
  if PENDC[uid] then return PENDC[uid] end
  local n = 0
  for _, P in ipairs(BYPARENT[uid] or {}) do
    if not S.bad[P.key] then
      for _, c in ipairs(P.outs) do if not S.got[c] and wanted(c) then n = n + 1; break end end
    end
  end
  PENDC[uid] = n
  return n
end
local function keep(uid) local p = pend(uid); return p > 0 and (math.min(cfg.maxParentDrones, cfg.dronesPerUse * p) + 1) or 0 end
local function target(uid)     -- сколько чистых трутней нужно иметь
  local t = keep(uid)
  if not S.del[uid] then t = t + cfg.outDrones + (cfg.extraDrones[uid] or 0) end
  return t
end
local function lineRunning(uid)
  for _, j in pairs(S.ap) do if j.uid == uid and j.kind ~= "conv" then return true end end
  return false
end
local function convRunning(t)
  for _, j in pairs(S.ap) do if j.kind == "conv" and j.target == t then return true end end
  return false
end
local function housable(uid)
  for i, ap in ipairs(cfg.apiaries) do
    if L.canHouse(ap, uid, cfg.imprinter) then return true end
  end
  return false
end
local function freeApiary(uid)
  for i, ap in ipairs(cfg.apiaries) do
    if not S.ap[i] and L.canHouse(ap, uid, cfg.imprinter) then return i end
  end
  return nil
end
-- свободные (не нужные линии) чистые принцессы вида
local function freePrincesses(uid)
  local n = cnt(LIBi, uid, "p")
  if n == 0 then return 0 end
  local p = pend(uid)
  if p > 1 and cnt(LIBi, uid, "d") > 0 and cnt(LIBi, uid, "d") < keep(uid) and housable(uid) then n = n - 1   -- «хранительница линии»: пока трутней мало, одна принцесса остаётся
  elseif not lineRunning(uid) and cnt(LIBi, uid, "d") > 0 and cnt(LIBi, uid, "d") < target(uid) and housable(uid) then n = n - 1 end
  if cfg.deliverPrincess and not S.pdel[uid] then n = n - 1 end
  return math.max(0, n)
end
local function droneOK(uid, P)  -- можно ли потратить трутня вида на мутацию (последнего «семенного» бережём)
  if cnt(HYBi, uid, "d") > 0 then return "hyb" end
  local n = cnt(LIBi, uid, "d")
  if n >= 2 or (n == 1 and pend(uid) <= 1 and P and #P.outs == 1) then return "lib" end
  return nil
end
local function princessOK(uid)
  if cnt(HYBi, uid, "p") > 0 then return "hyb" end
  if freePrincesses(uid) > 0 then return "lib" end
  return nil
end

---------------------------------------------------------------- шаги
local function newSpecies(uid, how)
  if uid and not S.got[uid] then
    S.got[uid] = true
    PENDC = {}
    local n = 0 for _ in pairs(S.got) do n = n + 1 end
    L.log("+++ НОВЫЙ ВИД: %s (%s) [%d/%d] %s", nm(uid), uid, n, TOTAL, how or "")
  end
end

local function intake()
  for _, e in ipairs(L.scan("IN")) do
    local r = L.ident(e.stack)
    if L.isBee(r) then
      if r.uid then newSpecies(r.uid, "из входного сундука") end
      if L.store("IN", e.slot, r.size, cfg.lib) == 0 then L.warn("libfull", 120, "Склад LIB полон!") end
    elseif r.kind ~= "other" then
      L.warn("in" .. r.kind, 600, "Во входном сундуке лежит %s - его надо положить в машину руками", tostring(r.label))
    end
  end
  for b in pairs(cfg.buffers) do            -- всё, что застряло в буферах, - на склад
    for _, e in ipairs(L.scan(b)) do
      local r = L.ident(e.stack)
      local dst = L.isBee(r) and cfg.hyb or cfg.prod
      L.store(b, e.slot, r.size, dst)
    end
  end
end

local function mutatron()
  local out = L.ident(L.st("MUT", 3))
  if out then
    if out.kind == "queen" then
      S.runs = S.runs + 1
      newSpecies(out.uid, "(мутатрон, запуск " .. S.runs .. ")")
      if L.store("MUT", 3, 1, cfg.lib) == 0 then L.warn("libfull", 120, "Склад LIB полон!") end
    elseif out.kind == "waste" then
      S.runs = S.runs + 1
      L.log("Мутатрон: принцесса погибла (отходы, 10%% для искусственных)")
      L.store("MUT", 3, out.size, { cfg.trash })
    else
      L.store("MUT", 3, out.size, cfg.prod)
    end
    S.mut = nil
  end
  local s1, s2 = L.ident(L.st("MUT", 1)), L.ident(L.st("MUT", 2))
  if S.mut and not s1 and not s2 and not L.st("MUT", 3) and L.now() - S.mut.t > 3 then S.mut = nil end
  if S.mut then
    if L.now() - S.mut.t > cfg.mutatronTimeout then
      L.warn("muttime", 300, "Мутатрон долго работает: энергия? мутаген? лабораторная посуда?")
    end
    return
  end
  -- проверки расходников
  local lab = L.ident(L.st("MUT", 4))
  if not lab or lab.kind ~= "labware" then L.warn("mutlab", 300, "В мутатроне нет лабораторной посуды (слот 4)"); return end
  local tank = L.tank("MUT")
  if tank and tank < 1000 then L.warn("mutagen", 300, "В мутатроне мало мутагена: %d мВ", tank); return end
  -- выбор пары
  local stuckDrone = (s2 and not s1) and s2.uid or nil
  if s1 and not s2 then L.warn("mutp", 300, "В мутатроне принцесса без трутня - жду/проверь"); return end
  local best, bestScore
  for key, P in pairs(PAIRS) do
    if not S.bad[key] then
      local newOuts = 0
      for _, c in ipairs(P.outs) do if not S.got[c] and wanted(c) then newOuts = newOuts + 1 end end
      if newOuts > 0 then
        for _, o in ipairs({ { P.a, P.b }, { P.b, P.a } }) do
          local x, y = o[1], o[2]                         -- x - принцесса, y - трутень
          local ps = princessOK(x)
          local ds = stuckDrone and ((y == stuckDrone) and "stuck" or nil) or droneOK(y, P)
          if ps and ds and (x ~= y or cnt(LIBi, y, "d") + cnt(HYBi, y, "d") >= 1) then
            local sc = newOuts * 100 / #P.outs - pend(x) * 3 + (ps == "hyb" and 20 or 0) + (ds == "hyb" and 10 or 0)
            if not bestScore or sc > bestScore then best, bestScore = { P = P, x = x, y = y, ps = ps, ds = ds }, sc end
          end
        end
      end
    end
  end
  if not best then
    if stuckDrone then L.warn("mutstuck", 600, "В мутатроне застрял трутень %s и для него нет принцессы", nm(stuckDrone)) end
    return
  end
  -- 1) трутень (если его ещё нет), 2) принцесса
  if best.ds ~= "stuck" then
    local idx = best.ds == "hyb" and HYBi or LIBi
    local e = take(idx, best.y, "d")
    if not e or L.move(e.inv, e.slot, "MUT", 1, 2) ~= 1 then L.warn("mutd", 60, "Не смог положить трутня %s в мутатрон", nm(best.y)); return end
  end
  local idx = best.ps == "hyb" and HYBi or LIBi
  local e = take(idx, best.x, "p")
  if not e then L.warn("mutp2", 60, "Принцесса %s пропала со склада", nm(best.x)); return end
  if L.move(e.inv, e.slot, "MUT", 1, 1) ~= 1 then
    S.bad[best.P.key] = true; PENDC = {}
    L.log("!! Мутатрон не принял пару %s + %s (нет такой мутации на сервере?) - пара исключена", nm(best.x), nm(best.y))
    return
  end
  local outs = {}
  for _, c in ipairs(best.P.outs) do outs[#outs + 1] = nm(c) end
  L.log("Мутатрон: %s (принцесса) + %s (трутень) -> %s", nm(best.x), nm(best.y), table.concat(outs, " / "))
  S.mut = { a = best.x, b = best.y, t = L.now() }
end

-- начать работу пасеки: пчела из (inv,slot) -> импринтер или сразу в пасеку
local function startJob(i, e, kind, uid, droneUid, tgt)
  local job = { kind = kind, uid = uid, drone = droneUid, target = tgt, t = L.now() }
  if cfg.imprinter then
    if L.move(e.inv, e.slot, "IMP", 1, 3) ~= 1 then return false end
    job.stage = "imp"
    S.imp = { ap = i, t = L.now() }
  else
    local ap = cfg.apiaries[i].inv
    if droneUid then   -- сначала проверим трутня
      local de = take(LIBi, droneUid, "d") or take(HYBi, droneUid, "d")
      if not de then return false end
      if L.move(e.inv, e.slot, ap, 1, 1) ~= 1 then return false end
      L.move(de.inv, de.slot, ap, 1, 2)
    else
      if L.move(e.inv, e.slot, ap, 1, 1) ~= 1 then return false end
    end
    job.stage = "run"
  end
  S.ap[i] = job
  return true
end

local function imprinter()
  if not cfg.imprinter then return end
  local out = L.ident(L.st("IMP", 4))
  local job = S.imp and S.ap[S.imp.ap]
  if out then
    if out.kind == "waste" then
      L.log("Импринтер: пчела погибла (10%% для искусственных)")
      L.store("IMP", 4, out.size, { cfg.trash })
      if job and job.kind == "queen" and not LIBi[job.uid] and not HYBi[job.uid] then
        S.got[job.uid] = nil
        L.log("   Матка %s потеряна - вид снова в списке на вывод", nm(job.uid))
      end
      if S.imp then S.ap[S.imp.ap] = nil end
      S.imp = nil
    elseif L.isBee(out) and job then
      local ap = cfg.apiaries[S.imp.ap].inv
      local de
      if job.drone then
        if job.kind == "conv" then de = take(HYBi, job.drone, "d") or take(LIBi, job.drone, "d")
        else de = take(LIBi, job.drone, "d") or take(HYBi, job.drone, "d") end
        if not de then
          L.log("Нет трутня %s для пасеки - принцесса уходит в HYB", nm(job.drone))
          L.store("IMP", 4, 1, cfg.hyb); S.ap[S.imp.ap] = nil; S.imp = nil
          return
        end
      end
      if L.move("IMP", 4, ap, 1, 1) == 1 then
        if de then L.move(de.inv, de.slot, ap, 1, 2) end
        job.stage = "run"; job.t = L.now()
        S.imp = nil
      else
        L.warn("apins", 120, "Не смог положить пчелу в %s", ap)
      end
    else
      L.store("IMP", 4, out.size, L.isBee(out) and cfg.hyb or cfg.prod)  -- чужое - убрать
      S.imp = nil
    end
    return
  end
  if S.imp then
    if not L.st("IMP", 3) and L.now() - S.imp.t > 5 then
      L.warn("impgone", 60, "Импринтер пуст, а задание было - сброс"); S.ap[S.imp.ap] = nil; S.imp = nil
    elseif L.now() - S.imp.t > cfg.imprinterTimeout then
      L.warn("imptime", 300, "Импринтер долго работает: энергия? посуда (слот 2)? шаблон (слот 1)?")
    end
  end
end

local function apiaries()
  for i, ap in ipairs(cfg.apiaries) do
    local job = S.ap[i]
    for _, e in ipairs(L.scan(ap.inv, 7, 15)) do
      local r = L.ident(e.stack)
      if L.isBee(r) then
        local pure = job and job.kind ~= "conv"
        local dst = pure and cfg.lib or cfg.hyb
        if job and job.kind == "conv" and r.kind == "princess" then
          if r.uid == job.target then
            L.log("Перекраска удалась: принцесса %s%s", nm(r.uid), job.restore and " (восстановление линии)" or "")
            S.conv[job.target] = 0; S.convPrefer[job.target] = nil
          else
            L.log("Перекраска: получилась %s вместо %s (нужный ген уже внутри - повторю с ней)", nm(r.uid), nm(job.target))
            S.convPrefer[job.target] = r.uid
          end
        end
        if job and job.restore and r.uid == job.target then dst = cfg.lib end   -- восстановление: в чистый склад
        if pure and r.uid and r.uid ~= job.uid then dst = cfg.hyb end
        if L.store(ap.inv, e.slot, r.size, dst) == 0 then L.warn("store" .. i, 120, "Некуда сложить пчёл из %s", ap.name) end
      else
        if L.store(ap.inv, e.slot, r.size, cfg.prod) == 0 then
          L.warn("prodfull", 120, "PROD полон! Пасека %s скоро остановится, а потомство может выпасть", ap.name)
        end
      end
    end
    if job and job.stage == "run" then
      local q = L.st(ap.inv, 1)
      if not q and L.now() - job.t > 5 then
        S.ap[i] = nil
      elseif q and L.now() - job.t > cfg.apiaryTimeout then
        L.warn("aptime" .. i, 600, "%s: пчела %s сидит дольше %d с - климат/цветы/небо/энергия?", ap.name, nm(job.uid), cfg.apiaryTimeout)
      end
    elseif not job and L.st(ap.inv, 1) then
      S.ap[i] = { kind = "line", uid = L.ident(L.st(ap.inv, 1)).uid, stage = "run", t = L.now() }  -- подхватить
    end
  end
end

local function schedule()
  if cfg.imprinter and (S.imp or L.st("IMP", 3) or L.st("IMP", 4)) then return end
  if cfg.imprinter then
    local lab = L.ident(L.st("IMP", 2))
    if not lab or lab.kind ~= "labware" then L.warn("implab", 300, "В импринтере нет посуды (слот 2)"); return end
    local tpl = L.ident(L.st("IMP", 1))
    if not tpl or tpl.kind ~= "template" then L.warn("imptpl", 300, "В импринтере нет шаблона (слот 1)"); return end
  end
  -- 1) матки из мутатрона
  for uid, x in pairs(LIBi) do
    if x.nq > 0 then
      local i = freeApiary(uid)
      if i then
        local e = take(LIBi, uid, "q")
        if startJob(i, e, "queen", uid) then L.log("%s: матка %s", cfg.apiaries[i].name, nm(uid)); return end
      elseif not housable(uid) then
        L.warn("noap" .. uid, 3600, "Матку %s негде держать (климат/цветы) - выдаю в OUT", nm(uid))
        local e = take(LIBi, uid, "q"); L.move(e.inv, e.slot, "OUT", 1)
      end
    end
  end
  -- 2) линии: чистая принцесса + чистый трутень своего вида, пока трутней мало
  for uid, x in pairs(LIBi) do
    if x.np > 0 and x.nd > 0 and x.nd < target(uid) and not lineRunning(uid) then
      local i = freeApiary(uid)
      if i then
        local e = take(LIBi, uid, "p")
        if startJob(i, e, "line", uid, uid) then L.log("%s: линия %s (трутней %d/%d)", cfg.apiaries[i].name, nm(uid), x.nd, target(uid)); return end
      end
    end
  end
  -- 3) перекраска принцессы: свободная принцесса + трутень нужного вида -> принцесса нужного вида
  if S.mut then return end
  local function convert(x, restore)
    if convRunning(x) or lineRunning(x) or cnt(LIBi, x, "q") > 0 or (S.conv[x] or 0) >= cfg.maxConvTries then return false end
    local pref = S.convPrefer[x]
    for _, src in ipairs({ { HYBi, "pref" }, { HYBi, "hyb" }, { LIBi, "lib" } }) do
      for puid, px in pairs(src[1]) do
        local avail = src[2] ~= "lib" and px.np or freePrincesses(puid)
        if src[2] == "pref" and puid ~= pref then avail = 0 end
        if src[2] == "hyb" and pend(puid) > 0 then avail = 0 end   -- нужная гибридная принцесса - не трогать
        if avail > 0 and puid ~= x then
          local i = freeApiary(puid)
          if i then
            local e = take(src[1], puid, "p")
            if e and startJob(i, e, "conv", puid, x, x) then
              S.ap[i].restore = restore
              S.conv[x] = (S.conv[x] or 0) + 1
              L.log("%s: перекраска принцессы %s -> %s%s", cfg.apiaries[i].name, nm(puid), nm(x), restore and " (восстановление линии)" or "")
              return true
            end
          end
        end
      end
    end
    return false
  end
  -- 3а) восстановление вымирающей линии: нужный вид, принцесс нет, трутней мало
  for x, lx in pairs(LIBi) do
    if lx.nd >= 1 and lx.np == 0 and cnt(HYBi, x, "p") == 0 and pend(x) > 0 and lx.nd < keep(x) and housable(x) then
      if convert(x, true) then return end
    end
  end
  -- 3б) для мутации
  for key, P in pairs(PAIRS) do
    if not S.bad[key] then
      local need = false
      for _, c in ipairs(P.outs) do if not S.got[c] and wanted(c) then need = true end end
      if need and not princessOK(P.a) and not princessOK(P.b) then
        for _, o in ipairs({ { P.a, P.b }, { P.b, P.a } }) do
          local x, y = o[1], o[2]
          local lx, hx = cnt(LIBi, x, "d"), cnt(HYBi, x, "d")
          -- последнего чистого трутня на перекраску не тратим (он нужен для восстановления линии)
          if droneOK(y, P) and (lx >= 2 or (lx >= 1 and hx >= 1) or (lx == 0 and hx >= 1)) then
            if convert(x, false) then return end
          end
        end
      end
    end
  end
end

local function deliver()
  for uid, x in pairs(LIBi) do
    local extra = cfg.extraDrones[uid] or 0
    if not S.del[uid] and x.nd >= cfg.outDrones + extra + keep(uid) then
      local n = cfg.outDrones + extra
      while n > 0 do
        local e = x.d[#x.d]; if not e then break end
        local m = L.move(e.inv, e.slot, "OUT", math.min(n, e.size))
        if m <= 0 then L.warn("outfull", 120, "OUT полон!"); return end
        n = n - m; e.size = e.size - m; x.nd = x.nd - m
        if e.size <= 0 then table.remove(x.d) end
      end
      S.del[uid] = true
      L.log("Выдано: трутни %s x%d", nm(uid), cfg.outDrones + extra)
    elseif S.del[uid] and x.nd > keep(uid) and not lineRunning(uid) and pend(uid) == 0 then
      local e = x.d[#x.d]
      if e then L.move(e.inv, e.slot, "OUT", e.size); table.remove(x.d); x.nd = x.nd - e.size end
    end
    if cfg.deliverPrincess and not S.pdel[uid] and x.np > 0 and S.del[uid] and pend(uid) == 0 and not lineRunning(uid) then
      local e = take(LIBi, uid, "p")
      if e and L.move(e.inv, e.slot, "OUT", 1) == 1 then S.pdel[uid] = true; L.log("Выдана принцесса %s", nm(uid)) end
    end
  end
end

-- лишние гибридные трутни (не стакаются и забивают HYB) -> TRASH
local function cleanHyb()
  for uid, x in pairs(HYBi) do
    local keepN = (pend(uid) > 0) and cfg.keepHybDrones or 0
    while x.nd > keepN and #x.d > 0 do
      local e = x.d[#x.d]
      local n = math.min(e.size, x.nd - keepN)
      if L.move(e.inv, e.slot, cfg.trash, n) <= 0 then L.warn("trashfull", 300, "%s полон!", cfg.trash); return end
      x.nd = x.nd - n; e.size = e.size - n
      if e.size <= 0 then table.remove(x.d) end
    end
  end
end

local lastStatus = 0
local function status()
  if L.now() - lastStatus < 120 then return end
  lastStatus = L.now()
  local got, fp, hp = 0, 0, 0
  for _ in pairs(S.got) do got = got + 1 end
  for uid in pairs(LIBi) do fp = fp + freePrincesses(uid) end
  for _, x in pairs(HYBi) do hp = hp + x.np end
  local busy = 0 for _ in pairs(S.ap) do busy = busy + 1 end
  L.log("== Видов %d/%d, запусков мутатрона %d, свободных принцесс %d (+%d гибр.), пасек занято %d/%d",
    got, TOTAL, S.runs, fp, hp, busy, #cfg.apiaries)
  if not S.mut and busy == 0 and not S.imp and got < TOTAL then
    local miss = {}
    for uid in pairs(D.species) do if wanted(uid) and not S.got[uid] then miss[#miss + 1] = nm(uid) end end
    L.log("!! Работы нет. Не хватает %d видов (нужны принцессы/трутни или стартовые виды): %s", #miss,
      table.concat(miss, ", ", 1, math.min(#miss, 25)))
    local reset = false
    for t, n in pairs(S.conv) do if n >= cfg.maxConvTries then S.conv[t] = 0; reset = true end end
    if reset then L.log("   Сбрасываю счётчики неудачных перекрасок - пробую ещё раз") end
    local k = 0
    for key, P in pairs(PAIRS) do
      local need = false
      for _, c in ipairs(P.outs) do if not S.got[c] and wanted(c) then need = true end end
      if need and S.got[P.a] and S.got[P.b] and k < 8 then
        k = k + 1
        L.log("   %s + %s: принцесса %s/%s, трутни %d+%d/%d+%d, неудач перекраски %d/%d%s", nm(P.a), nm(P.b),
          tostring(princessOK(P.a)), tostring(princessOK(P.b)), cnt(LIBi, P.a, "d"), cnt(HYBi, P.a, "d"),
          cnt(LIBi, P.b, "d"), cnt(HYBi, P.b, "d"), S.conv[P.a] or 0, S.conv[P.b] or 0, S.bad[key] and " (пара отвергнута)" or "")
      end
    end
  end
end

---------------------------------------------------------------- главный цикл
L.log("Старт. Склады: LIB=%s HYB=%s, пасек %d, импринтер %s", table.concat(cfg.lib, ","), table.concat(cfg.hyb, ","),
  #cfg.apiaries, cfg.imprinter and "вкл" or "выкл")
while true do
  PENDC = {}
  intake()
  LIBi = scanStores(cfg.lib); HYBi = scanStores(cfg.hyb)
  for uid in pairs(LIBi) do newSpecies(uid, "(склад)") end
  mutatron()
  imprinter()
  apiaries()
  LIBi = scanStores(cfg.lib); HYBi = scanStores(cfg.hyb)
  PENDC = {}
  schedule()
  deliver()
  cleanHyb()
  status()
  save()
  local ev, _, ch = event.pull(cfg.poll, "key_down")
  if ev and (ch == 113 or ch == 81) then L.log("Остановлено клавишей Q"); break end
end
