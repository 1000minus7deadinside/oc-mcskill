-- crops_data.lua : справочник культур IC2 1.7.10 для робота (без кода, только данные).
-- tier/стадии/требования: исходники IC2 experimental 1.7.10 + GTNH-вики (см. RESEARCH.md).
-- parents: лучшие родители для ОТКРЫТИЯ вида (расчёт по формуле IC2 calculateRatioFor).
-- drops: шаблоны Lua (по имени и названию предмета урожая, в нижнем регистре) — для резервного режима.
-- regrow: доля времени роста, которую растение заново растёт после сбора урожая (для резервного режима).
local D = {}

D.species = {
  stickreed = { ru = "Резиновый тростник (Stickreed)", tier = 4, light = 0, base = false,
    parents = { "reed" }, chance = "≈1.5 % на потомка (4× тростник)",
    needs = "свет не нужен; самая быстрая культура",
    drops = { "harz", "resin", "смол" }, ambiguous = { "reeds", "sugar", "сахарн" }, regrow = 0.75 },
  hops = { ru = "Хмель (Hops)", tier = 5, light = 9, base = false,
    parents = { "netherwart", "redwheat" }, chance = "≈2 % (адский нарост)",
    needs = "свет ≥ 9 на клетке",
    drops = { "hops", "хмел" }, regrow = 0.75 },
  coffee = { ru = "Кофе (Coffee)", tier = 7, light = 9, base = true,
    parents = { "hops", "aurelia", "shining" }, chance = "≈0.8 % (хмель), ≈1.4 % (Aurelia/Shining)",
    needs = "свет ≥ 9; можно посадить кофейные зёрна; урожай только на 5-й стадии",
    drops = { "cofee", "coffee", "кофе" }, regrow = 0.6 },
  ferru = { ru = "Ферру (Ferru, железо)", tier = 6, light = 0, base = false,
    parents = { "redwheat", "stagnium", "plumbiscus", "cyprium" }, chance = "≈1.4 % (Redwheat), ≈3.2 % от другого металла",
    needs = "под грядкой (на 1–3 блока ниже) железная руда или блок железа — иначе не дозреет",
    block = "железная руда / блок железа",
    drops = { "iron", "желез" }, regrow = 0.85 },
  cyprium = { ru = "Циприум (Cyprium, медь)", tier = 6, light = 0, base = false,
    parents = { "redwheat", "ferru", "stagnium", "plumbiscus" }, chance = "≈1.4 % / ≈3.2 %",
    needs = "под грядкой медная руда или блок меди", block = "медная руда / блок меди",
    drops = { "copper", "медн", "медь" }, regrow = 0.85 },
  stagnium = { ru = "Стагниум (Stagnium, олово)", tier = 6, light = 0, base = false,
    parents = { "redwheat", "ferru", "plumbiscus", "cyprium" }, chance = "≈1.4 % / ≈3.2 %",
    needs = "под грядкой оловянная руда или блок олова", block = "оловянная руда / блок олова",
    drops = { "%f[%a]tin%f[%A]", "олов" }, regrow = 0.85 },
  plumbiscus = { ru = "Плюмбискус (Plumbiscus, свинец)", tier = 6, light = 0, base = false,
    parents = { "redwheat", "ferru", "stagnium", "cyprium" }, chance = "≈1.4 % / ≈3.2 %",
    needs = "под грядкой свинцовая руда или блок свинца", block = "свинцовая руда / блок свинца",
    drops = { "%f[%a]lead%f[%A]", "свинц" }, regrow = 0.85 },
  aurelia = { ru = "Аурелия (Aurelia, золото)", tier = 8, light = 0, base = false,
    parents = { "shining", "stagnium", "plumbiscus", "ferru" }, chance = "≈2.4 % от обычного металла, ≈3.2 % от Shining",
    needs = "под грядкой золотая руда или блок золота", block = "золотая руда / блок золота",
    drops = { "gold", "золот" }, regrow = 0.9 },
  shining = { ru = "Шайнинг (Shining, серебро)", tier = 8, light = 0, base = false,
    parents = { "aurelia", "stagnium", "plumbiscus", "ferru" }, chance = "≈2.4 % / ≈3.2 % от Aurelia",
    needs = "под грядкой серебряная руда или блок серебра", block = "серебряная руда / блок серебра",
    drops = { "silver", "серебр" }, regrow = 0.9 },
  redwheat = { ru = "Красная пшеница (Redwheat)", tier = 6, light = 5, base = false,
    parents = { "netherwart", "hops" }, chance = "≈1.9 % (адский нарост)",
    needs = "свет 5–10 (не ярче!), иначе не растёт",
    drops = { "redstone", "редстоун" }, ambiguous = { "minecraft:wheat$", "пшениц" }, regrow = 0.85 },
  netherwart = { ru = "Адский нарост (Nether Wart)", tier = 5, light = 0, base = true,
    parents = { "hops", "redwheat" }, chance = "сажается предметом «Адский нарост»",
    needs = "сажается прямо предметом; песок душ под грядкой ускоряет",
    drops = { "nether_wart", "nether wart", "netherstalk", "адск" }, regrow = 1.0 },
  terrawart = { ru = "Терра-нарост (Terra Wart)", tier = 5, light = 0, base = true,
    parents = { "coffee", "hops" }, chance = "сажается предметом; или адский нарост на снеге (1/300)",
    needs = "сажается прямо предметом «Терра-нарост»; снег под грядкой ускоряет",
    drops = { "terra", "терра" }, regrow = 1.0 },
  reed = { ru = "Тростник (Reed)", tier = 2, light = 0, base = true, parents = {}, chance = "сажается сахарным тростником",
    needs = "сажается прямо предметом", drops = { "minecraft:reeds", "sugar", "сахарн" }, regrow = 1.0 },
  wheat = { ru = "Пшеница", tier = 1, light = 9, base = true, parents = {}, chance = "семена пшеницы",
    needs = "", drops = { "minecraft:wheat$" }, regrow = 1.0 },
  eatingplant = { ru = "Растение-людоед (Eating Plant)", tier = 6, light = 10, base = false,
    parents = { "hops" }, chance = "≈0.3 %", needs = "лава под грядкой; кусается", drops = { "cactus", "кактус" }, regrow = 1.0 },
}

-- культуры GregTech: в чистом IC2 их нет. Робот разрешит их, только если увидит такое название на поле
-- или если в crops_cfg.lua стоит allowGregTech = true.
D.gregtech = {
  plumbilia = "Plumbilia (свинец, GT)", argentia = "Argentia (серебро, GT)", coppon = "Coppon (медь, GT)",
  tine = "Tine (олово, GT)", nickelback = "Nickelback (никель, GT)", oilberries = "Oil Berries (нефть, GT)",
  bobsyeruncleranks = "Bobs-Yer-Uncle-Ranks (изумруд, GT)", diareed = "Diareed (алмаз, GT)",
  blazereed = "Blazereed (огненный порошок, GT)", withereed = "Withereed (уголь, GT)",
}

-- варианты названий (crop:name, подписи мешков) -> id
D.alias = {
  stickreed = "stickreed", stickyreed = "stickreed", rubberreed = "stickreed", ["резиновыйтростник"] = "stickreed",
  hops = "hops", hop = "hops", ["хмель"] = "hops",
  coffee = "coffee", cofee = "coffee", ["кофе"] = "coffee",
  ferru = "ferru", cyprium = "cyprium", crprium = "cyprium", stagnium = "stagnium", stannium = "stagnium",
  plumbiscus = "plumbiscus", aurelia = "aurelia", shining = "shining",
  redwheat = "redwheat", ["краснаяпшеница"] = "redwheat",
  netherwart = "netherwart", ["адскийнарост"] = "netherwart",
  terrawart = "terrawart", ["терранарост"] = "terrawart",
  reed = "reed", reeds = "reed", ["тростник"] = "reed", wheat = "wheat", ["пшеница"] = "wheat",
  eatingplant = "eatingplant", weed = "weed", ["сорняк"] = "weed",
}

-- lower() для латиницы и кириллицы (UTF-8): string.lower кириллицу не трогает
function D.lower(s)
  s = tostring(s or ""):lower()
  s = s:gsub("\208([\144-\159])", function(c) return "\208" .. string.char(c:byte() + 32) end)
  s = s:gsub("\208([\160-\175])", function(c) return "\209" .. string.char(c:byte() - 32) end)
  s = s:gsub("\208\129", "\209\145")
  return s
end

function D.norm(name)
  if name == nil then return nil end
  local s = D.lower(name)
  s = s:gsub("^crop%.", ""):gsub("^ic2:", "")
  s = s:gsub("[%s_%-%.%(%)']", "")
  return s
end

-- id вида по названию (crop:name или подпись мешка); nil если неизвестно
function D.id(name)
  local n = D.norm(name)
  if not n or n == "" then return nil end
  if D.alias[n] then return D.alias[n] end
  if D.species[n] or D.gregtech[n] then return n end
  return n -- неизвестный вид (другой мод): возвращаем как есть
end

-- найти вид по тексту подписи мешка семян (если мешок хоть раз сканирован анализатором)
function D.idFromLabel(label)
  if not label then return nil end
  local l = D.lower(label)
  if l:find("unknown") or l:find("неизвест") then return nil end
  local best
  for key, id in pairs(D.alias) do
    if id ~= "weed" and #key >= 3 and l:gsub("[%s_%-]", ""):find(key, 1, true) then
      if not best or #key > best[1] then best = { #key, id } end
    end
  end
  return best and best[2] or nil
end

function D.ru(id)
  if D.species[id] then return D.species[id].ru end
  if D.gregtech[id] then return D.gregtech[id] end
  return tostring(id)
end

-- определить вид по предмету урожая (резервный режим). Возвращает id, ambiguous
function D.fromDrop(name, label)
  local s = D.lower(tostring(name or "") .. " " .. tostring(label or ""))
  for id, sp in pairs(D.species) do
    if sp.drops then
      for _, p in ipairs(sp.drops) do
        if s:find(p) then return id, false end
      end
    end
  end
  for id, sp in pairs(D.species) do
    if sp.ambiguous then
      for _, p in ipairs(sp.ambiguous) do
        if s:find(p) then return id, true end
      end
    end
  end
  return nil
end

return D
