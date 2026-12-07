-- shop_hud.lua : HUD ПК-шопа на очках OpenPeripheral (Terminal Glasses + Bridge через Адаптер).
-- Если моста нет — модуль молча ничего не делает и не может уронить шоп.
local L = require("shop_lib")
local H = {}
H.TYPE_NAMES = { "openperipheral_bridge", "glassesbridge", "glasses_bridge", "openperipheral_glassesbridge" }
H.PRESETS = {
  tl = { name = "слева сверху", ah = "left", av = "top", x = 4, y = 4 },
  tr = { name = "справа сверху", ah = "right", av = "top", x = 4, y = 4 },
  bl = { name = "слева снизу", ah = "left", av = "bottom", x = 4, y = 4 },
  br = { name = "справа снизу", ah = "right", av = "bottom", x = 4, y = 4 },
}
function H.defaults()
  return {
    on = false, log = true, stock = true, faults = true, low = true, deals = true, energy = true, watch = true,
    logN = 5, lowAt = 16, dealsN = 3, pos = "tl", scale = 1, interval = 2, watchList = {}
  }
end

local function has(o, name)
  if o == nil or type(name) ~= "string" then return false end
  local ok, v = pcall(function() return o[name] end)
  return ok and v ~= nil
end
local function methods(addr)
  local okc, component = pcall(require, "component")
  if not okc then return {} end
  local ok, ms = pcall(component.methods, addr)
  local t = {}
  if ok and type(ms) == "table" then for k in pairs(ms) do t[k] = true end end
  return t
end

function H.find()
  local okc, component = pcall(require, "component")
  if not okc or not component or not component.list then return nil end
  for _, t in ipairs(H.TYPE_NAMES) do
    local ok, a = pcall(function() for addr in component.list(t, true) do return addr, t end end)
    if ok and a then return a, t end
  end
  local ok, a, typ = pcall(function()
    for addr, t in component.list() do
      local tl = tostring(t):lower()
      if tl:find("glass", 1, true) or tl:find("bridge", 1, true) then
        local ms = methods(addr)
        if ms.addText then return addr, t end
      end
    end
  end)
  if ok then return a, typ end
end

-- энергия: IC2 EU, RF/Thermal, контроллер МЭ. Берём первый найденный источник.
function H.readEnergy()
  local okc, component = pcall(require, "component")
  if not okc then return nil end
  local function try(p, stored, cap, unit)
    if not p then return nil end
    local ok1, s = pcall(p[stored] or function() end)
    local ok2, c = pcall(p[cap] or function() end)
    s, c = tonumber(s), tonumber(c)
    if ok1 and ok2 and s and c and c > 0 then return { stored = s, max = c, unit = unit, pct = math.max(0, math.min(100, math.floor(s / c * 100 + 0.5))) } end
  end
  local order = {
    { "energy_device", "getEUStored", "getEUCapacity", "EU" },
    { "mfsu", "getEUStored", "getEUCapacity", "EU" },
    { "mfe", "getEUStored", "getEUCapacity", "EU" },
    { "batbox", "getEUStored", "getEUCapacity", "EU" },
    { "cesu", "getEUStored", "getEUCapacity", "EU" },
    { "energy_handler", "getEnergyStored", "getMaxEnergyStored", "RF" },
    { "energy_storage", "getEnergyStored", "getMaxEnergyStored", "RF" },
    { "tile_entity", "getEnergyStored", "getMaxEnergyStored", "RF" },
    { "me_controller", "getStoredPower", "getMaxStoredPower", "AE" },
    { "me_controller", "getEnergyStored", "getMaxEnergyStored", "AE" },
    { "energy_storage", "getEUStored", "getEUCapacity", "EU" },
  }
  local seen = {}
  for addr, typ in component.list() do
    if typ and not seen[addr] then
      seen[addr] = true
      local p = component.proxy(addr)
      if p then
        local r = try(p, "getEUStored", "getEUCapacity", "EU")
          or try(p, "getEnergyStored", "getMaxEnergyStored", "RF")
          or try(p, "getStoredPower", "getMaxStoredPower", "AE")
          or try(p, "getAveragePowerInjection", "getMaxStoredPower", "AE")
        if r then r.typ = typ; r.addr = addr; return r end
      end
    end
  end
  -- явный обход известных типов (на случай list без методов на прокси)
  for _, spec in ipairs(order) do
    local ok, addr = pcall(function() for a in component.list(spec[1], true) do return a end end)
    if ok and addr then
      local r = try(component.proxy(addr), spec[2], spec[3], spec[4])
      if r then r.typ = spec[1]; r.addr = addr; return r end
    end
  end
end

function H.new()
  return { objs = {}, ops = 0, err = nil, last = 0 }
end

local function setter(st, sh, name, v)
  if not sh or not sh.obj then return false end
  local ok = pcall(function() sh.obj[name](v) end)
  st.ops = (st.ops or 0) + 1
  return ok
end

function H.connect(st)
  if st.br then
    local okc, component = pcall(require, "component")
    if okc and st.addr and component.type and component.type(st.addr) then return true end
  end
  st.br, st.surf, st.addr, st.objs = nil, nil, nil, {}
  local ok, a, typ = pcall(H.find)
  if not ok or not a then st.err = "мост очков не найден"; return false end
  local okc, component = pcall(require, "component")
  local p = okc and component.proxy(a)
  if not p then st.err = "не удалось открыть мост"; return false end
  st.m = methods(a)
  if not st.m.addText then st.err = "это не мост очков (нет addText)"; st.br = nil; return false end
  st.br, st.addr, st.surf, st.err = p, a, p, nil
  return true
end

local function surfaces(st, owners)
  local list = {}
  if not st.br then return list end
  -- личная поверхность каждого владельца, если мост это умеет
  if st.m and (st.m.getSurfaceByName or st.m.getUserSurface) and type(owners) == "table" then
    for _, nick in ipairs(owners) do
      local fn = st.br.getSurfaceByName or st.br.getUserSurface
      local ok, sf = pcall(fn, nick)
      if ok and sf then list[#list + 1] = { nick = nick, surf = sf } end
    end
    if #list > 0 then return list end
  end
  -- одна общая поверхность: видна всем, кто привязал очки к этому мосту
  list[1] = { nick = "*", surf = st.surf or st.br, shared = true }
  return list
end

local function ensureText(st, surf, key, d)
  st.objs = st.objs or {}
  local sh = st.objs[key]
  if not sh then
    local ok, o = pcall(surf.addText, d.x, d.y, d.text or "", d.color or 0xFFFFFF)
    st.ops = (st.ops or 0) + 1
    if not ok or not o then return false end
    sh = { obj = o, kind = "text", x = d.x, y = d.y, text = d.text, color = d.color or 0xFFFFFF, scale = 1 }
    st.objs[key] = sh
  end
  if d.ah and has(sh.obj, "setScreenAnchor") then pcall(sh.obj.setScreenAnchor, d.ah, d.av or "top") end
  if d.scale and d.scale ~= sh.scale and setter(st, sh, "setScale", d.scale) then sh.scale = d.scale end
  if d.x ~= sh.x and setter(st, sh, "setX", d.x) then sh.x = d.x end
  if d.y ~= sh.y and setter(st, sh, "setY", d.y) then sh.y = d.y end
  if d.color and d.color ~= sh.color and setter(st, sh, "setColor", d.color) then sh.color = d.color end
  if d.text ~= sh.text and setter(st, sh, "setText", d.text) then sh.text = d.text end
  return true
end

local function ensureBox(st, surf, key, d)
  st.objs = st.objs or {}
  local sh = st.objs[key]
  if not sh then
    local ok, o = pcall(surf.addBox, d.x, d.y, d.w, d.h, d.color or 0x000000, d.alpha or 0.45)
    st.ops = (st.ops or 0) + 1
    if not ok or not o then return false end
    sh = { obj = o, kind = "box", x = d.x, y = d.y, w = d.w, h = d.h }
    st.objs[key] = sh
  end
  if d.ah and has(sh.obj, "setScreenAnchor") then pcall(sh.obj.setScreenAnchor, d.ah, d.av or "top") end
  if d.w and setter(st, sh, "setWidth", d.w) then sh.w = d.w end
  if d.h and setter(st, sh, "setHeight", d.h) then sh.h = d.h end
  return true
end

local function ensureIcon(st, surf, key, d)
  if not has(surf, "addIcon") and not (st.m and st.m.addIcon) then return false end
  st.objs = st.objs or {}
  local sh = st.objs[key]
  if not sh then
    local ok, o = pcall(surf.addIcon, d.x, d.y, d.id, d.dmg or 0)
    st.ops = (st.ops or 0) + 1
    if not ok or not o then return false end
    sh = { obj = o, kind = "icon", x = d.x, y = d.y, id = d.id, dmg = d.dmg or 0 }
    st.objs[key] = sh
    if d.scale and has(o, "setScale") then pcall(o.setScale, d.scale) end
  end
  if d.ah and has(sh.obj, "setScreenAnchor") then pcall(sh.obj.setScreenAnchor, d.ah, d.av or "top") end
  if d.x ~= sh.x and setter(st, sh, "setX", d.x) then sh.x = d.x end
  if d.y ~= sh.y and setter(st, sh, "setY", d.y) then sh.y = d.y end
  return true
end

function H.wipe(st)
  if not st or not st.objs then return end
  for _, sh in pairs(st.objs) do
    if sh.obj and has(sh.obj, "delete") then pcall(sh.obj.delete) end
  end
  st.objs = {}
  if st.br and st.m and st.m.sync then pcall(st.br.sync) end
end

local function bar(pct)
  pct = math.max(0, math.min(100, tonumber(pct) or 0))
  local n = math.floor(pct / 10 + 0.5)
  return "[" .. string.rep("|", n) .. string.rep(".", 10 - n) .. "] " .. pct .. "%"
end

-- data: { linesI, stock={{label,qty,low}}, faults={...}, deals={...}, energy={...}, watch={{id,dmg,label,qty}} }
function H.update(st, cfg, owners, data)
  if not cfg or not cfg.on then
    if st and st.br then H.wipe(st) end
    return false, "выкл"
  end
  local okc, computer = pcall(require, "computer")
  local now = (okc and computer.uptime and computer.uptime()) or 0
  if st.last and cfg.interval and now - st.last < (cfg.interval or 2) and not st.force then return true end
  st.force = false
  local ok, err = pcall(function()
    if not H.connect(st) then return end
    local pr = H.PRESETS[cfg.pos or "tl"] or H.PRESETS.tl
    local scale = tonumber(cfg.scale) or 1
    if scale < 0.5 then scale = 0.5 elseif scale > 2 then scale = 2 end
    local lh, x0, y = math.floor(10 * scale), pr.x, pr.y
    local ah, av = pr.ah, pr.av
    data = data or {}
    local lines = {}
    local function add(text, color) lines[#lines + 1] = { text = tostring(text or ""), color = color or 0xFFFFFF } end
    add("ПК-ШОП", 0x7CFC00)
    if cfg.energy then
      local e = data.energy or H.readEnergy()
      if e and e.pct then
        local col = e.pct < 15 and 0xFF3333 or (e.pct < 30 and 0xFFE066 or 0x7CFC00)
        add("Энергия " .. (e.unit or "") .. " " .. bar(e.pct), col)
      else add("Энергия: не найдена (поставьте адаптер к накопителю)", 0xA0A0A0) end
    end
    if cfg.faults and data.faults and #data.faults > 0 then
      add("СБОИ:", 0xFF3333)
      for i = 1, math.min(5, #data.faults) do add("  " .. data.faults[i], 0xFF6666) end
    end
    if cfg.log and data.linesI then
      add("Журнал:", 0xFFE066)
      for i = 1, math.min(cfg.logN or 5, #data.linesI) do add("  " .. data.linesI[i], 0xFFFFFF) end
    end
    if cfg.deals and data.deals and #data.deals > 0 then
      add("Последние сделки:", 0xFFE066)
      for i = 1, math.min(cfg.dealsN or 3, #data.deals) do add("  " .. data.deals[i], 0xFFFFFF) end
    end
    if cfg.low and data.stock then
      local any
      for _, g in ipairs(data.stock) do
        if g.low then
          if not any then add("Заканчивается:", 0xFF6666); any = true end
          add("  " .. g.label .. "  " .. L.fmt(g.qty) .. " шт.", 0xFF6666)
        end
      end
    end
    if cfg.stock and data.stock then
      add("Товары:", 0x7CFC00)
      for i, g in ipairs(data.stock) do
        if i > 12 then break end
        add("  " .. g.label .. "  " .. L.fmt(g.qty) .. " шт.", g.low and 0xFF6666 or 0xFFFFFF)
      end
    end
    local surfs = surfaces(st, owners)
    st.shared = false
    for si, S in ipairs(surfs) do
      if S.shared then st.shared = true end
      local prefix = "s" .. si .. "_"
      local h = #lines * lh + 8
      if cfg.watch and data.watch and #data.watch > 0 then h = h + #data.watch * math.max(lh, 16) + 8 end
      ensureBox(st, S.surf, prefix .. "bg", { x = x0 - 2, y = y - 2, w = 260, h = h, color = 0x101820, alpha = 0.5, ah = ah, av = av })
      for i, ln in ipairs(lines) do
        ensureText(st, S.surf, prefix .. "t" .. i, { x = x0, y = y + (i - 1) * lh, text = ln.text, color = ln.color, scale = scale, ah = ah, av = av })
      end
      if cfg.watch and data.watch then
        local iy = y + #lines * lh + 4
        for i, w in ipairs(data.watch) do
          if i > 8 then break end
          ensureIcon(st, S.surf, prefix .. "ic" .. i, { x = x0, y = iy, id = w.id, dmg = w.dmg or 0, scale = scale, ah = ah, av = av })
          ensureText(st, S.surf, prefix .. "w" .. i, { x = x0 + 18, y = iy + 2, text = (w.label or w.id) .. "  " .. L.fmt(w.qty or 0) .. " шт.", color = 0xFFFFFF, scale = scale, ah = ah, av = av })
          iy = iy + math.max(lh, 16)
        end
      end
    end
    if st.br and st.m and st.m.sync then pcall(st.br.sync) end
    st.last, st.err = now, nil
  end)
  if not ok then st.err = tostring(err); L.log("ОЧКИ: ошибка HUD", err) end
  return ok
end

function H.shutdown(st)
  pcall(H.wipe, st)
end

return H
