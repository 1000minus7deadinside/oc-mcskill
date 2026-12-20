-- modules/status.lua : крафты, зависания, энергия, журнал
local L = require("ae_lib")
local USTATE = { calc = "расчёт", run = "крафт", done = "готово", fail = "отказ", cancel = "отменён", stuck = "завис", lost = "потерян" }

local M = { id = "status", title = "Статус", order = 50 }

function M.draw(S, U)
  local x0, y0, aw, ah = U.area()
  local th = S.cfg.theme
  local y = y0
  U.line(S, x0, y, aw, " Состояние сети и крафтов", th.accent); y = y + 1
  if S.me then U.line(S, x0, y, aw, " МЭ: " .. S.me.kind .. " " .. S.me.addr:sub(1, 8) .. (S.meResponding and "  отвечает" or "  нет ответа"), S.meResponding and th.ok or th.bad)
  else U.line(S, x0, y, aw, " МЭ не найдена: " .. tostring(S.meErr), th.bad) end
  y = y + 1
  local ev = S.powerInfo or L.powerEval(S.power, { responding = S.meResponding, alarm = S.cfg.alarm })
  local pc = (ev.status == "low" or ev.status == "offline") and th.bad or ((ev.status == "unsupported" or ev.status == "unknown") and th.warn or th.ok)
  local pst = ({ ok = "энергия в норме", low = "мало энергии", offline = "нет питания", unsupported = "методы энергии не поддерживаются",
                 unknown = "энергия неизвестна", alarm_off = "тревога энергии выключена" })[ev.status or "unknown"] or tostring(ev.status)
  U.line(S, x0, y, aw, " Питание: " .. pst, pc); y = y + 1
  for _, ln in ipairs(L.powerLines(S.power, S.cfg.fmt)) do
    if y >= y0 + ah then break end
    U.line(S, x0, y, aw, " " .. ln, th.dim); y = y + 1
  end
  if y < y0 + ah then
    U.line(S, x0, y, aw, " Процессоры:", th.info); y = y + 1
  end
  for _, c in ipairs(S.cpus or {}) do
    if y >= y0 + ah then break end
    local ci = S.cpuInfo[c.i] or {}
    local t = " " .. (c.busy and "■ " or "□ ") .. c.name .. "  " .. (c.busy and ((ci.stuck and "ЗАВИС " or "") .. (ci.what or "занят")) or "свободен")
    U.line(S, x0, y, aw, t, c.busy and (ci.stuck and th.bad or th.warn) or th.ok); y = y + 1
    if ci.stuck and ci.reasons then
      for _, r in ipairs(ci.reasons) do
        if y >= y0 + ah then break end
        U.line(S, x0, y, aw, "    " .. r, th.bad); y = y + 1
      end
    end
  end
  if y < y0 + ah then U.line(S, x0, y, aw, " Заказы:", th.info); y = y + 1 end
  for i = #S.jobs, 1, -1 do
    if y >= y0 + ah then break end
    local j = S.jobs[i]
    local c = (j.state == "done") and th.ok or ((j.state == "run" or j.state == "calc") and th.fg or th.bad)
    if j.stuck then c = th.bad end
    U.line(S, x0, y, aw, " #" .. j.id .. " " .. j.label .. " ×" .. L.num(j.amount, S.cfg.fmt) .. " " .. (USTATE[j.state] or j.state), c)
    y = y + 1
  end
  if y < y0 + ah then U.line(S, x0, y, aw, " Проблемы:", th.info); y = y + 1 end
  if #(S.problems or {}) == 0 and y < y0 + ah then U.line(S, x0, y, aw, " Проблем нет", th.ok); y = y + 1 end
  for _, p in ipairs(S.problems or {}) do
    if y >= y0 + ah then break end
    U.line(S, x0, y, aw, " " .. (p.sev == "bad" and "! " or "• ") .. p.title, th[p.sev] or th.warn); y = y + 1
  end
  if y < y0 + ah then U.line(S, x0, y, aw, " Журнал:", th.info); y = y + 1 end
  for _, e in ipairs(L.ring) do
    if y >= y0 + ah then break end
    local cmap = { craft = th.ok, fail = th.bad, stuck = th.bad, alarm = th.warn, info = th.dim, cmd = th.info }
    U.line(S, x0, y, aw, " " .. e.s, cmap[e.kind] or th.fg); y = y + 1
  end
end

return M
