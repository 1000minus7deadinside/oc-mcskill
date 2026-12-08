-- crops_data.lua : справочник культур IC2 (experimental, MC 1.7.10) для робота (без кода, только данные).
-- tier/стадии/требования: исходники IC2 experimental 1.7.10 + вики IC2/GTNH.
-- parents: лучшие родители для ОТКРЫТИЯ вида (скрещивание IC2 выбирает потомка по похожим признакам и tier).
--          Шансы — оценка, в игре они случайны.
-- seed:  чем вид сажается прямо (если можно). start: что положить в сундук «Семена от игрока».
-- ore:   какой блок нужен ПОД грядкой (на 1–3 блока ниже), иначе растение не дозреет.
-- drops: шаблоны Lua (по имени и названию предмета урожая, в нижнем регистре) — для резервного режима.
-- regrow: доля времени роста, которую растение заново растёт после сбора урожая (для резервного режима).
-- extra = true: вид есть не во всех сборках IC2 1.7.10 (металлы, кроме Ferru/Aurelia) — проверь в NEI.
local D = {}

D.species = {
  reed = { ru = "Тростник (Reed)", tier = 2, light = 0, base = true, parents = {},
    seed = "сахарный тростник", start = "сахарный тростник (8–40 шт.)", chance = "сажается сахарным тростником",
    needs = "сажается прямо предметом", drops = { "minecraft:reeds", "sugar", "сахарн" }, regrow = 1.0 },
  wheat = { ru = "Пшеница (Wheat)", tier = 1, light = 9, base = true, parents = {},
    seed = "семена пшеницы", start = "семена пшеницы", chance = "сажается семенами пшеницы",
    needs = "свет ≥ 9", drops = { "minecraft:wheat$" }, regrow = 1.0 },
  carrots = { ru = "Морковь (Carrots)", tier = 2, light = 9, base = true, parents = {},
    seed = "морковь", start = "морковь", chance = "сажается морковью",
    needs = "свет ≥ 9", drops = { "carrot", "морков" }, regrow = 1.0 },
  potato = { ru = "Картофель (Potato)", tier = 2, light = 9, base = true, parents = {},
    seed = "картофель", start = "картофель", chance = "сажается картофелем",
    needs = "свет ≥ 9", drops = { "potato", "картоф" }, regrow = 1.0 },
  pumpkin = { ru = "Тыква (Pumpkin)", tier = 1, light = 0, base = true, parents = {},
    seed = "семена тыквы", start = "семена тыквы", chance = "сажается семенами тыквы",
    needs = "", drops = { "pumpkin", "тыкв" }, regrow = 1.0 },
  melon = { ru = "Арбуз (Melon)", tier = 2, light = 0, base = true, parents = {},
    seed = "семена арбуза", start = "семена арбуза", chance = "сажается семенами арбуза",
    needs = "", drops = { "melon", "арбуз" }, regrow = 1.0 },
  dandelion = { ru = "Одуванчик (Dandelion)", tier = 2, light = 12, base = true, parents = {},
    seed = "одуванчик (×4 на посадку)", start = "одуванчики (по 4 на клетку)", chance = "сажается 4 одуванчиками",
    needs = "свет ≥ 12", drops = { "dandelion yellow", "yellow dye", "жёлтый краситель", "желтый краситель" }, regrow = 1.0 },
  rose = { ru = "Роза (Rose)", tier = 2, light = 12, base = true, parents = {},
    seed = "мак/роза (×4 на посадку)", start = "маки (по 4 на клетку)", chance = "сажается 4 маками",
    needs = "свет ≥ 12", drops = { "rose red", "red dye", "красный краситель" }, regrow = 1.0 },
  cocoa = { ru = "Какао (Cocoa)", tier = 3, light = 0, base = true, parents = {},
    seed = "какао-бобы", start = "какао-бобы", chance = "сажается какао-бобами",
    needs = "нужно удобрение (питание ≥ 3)", drops = { "cocoa", "какао" }, regrow = 1.0 },
  blackthorn = { ru = "Тёрн (Blackthorn)", tier = 2, light = 12, base = false,
    parents = { "dandelion", "rose" }, start = "одуванчики и маки (по 4 на клетку)", chance = "≈ несколько % (цветы)",
    needs = "свет ≥ 12", drops = { "ink sac", "черниль" }, regrow = 1.0 },
  tulip = { ru = "Тюльпан (Tulip)", tier = 2, light = 12, base = false,
    parents = { "dandelion", "rose" }, start = "одуванчики и маки (по 4 на клетку)", chance = "≈ несколько % (цветы)",
    needs = "свет ≥ 12", ambiguous = { "purple dye", "фиолет" }, regrow = 1.0 },
  cyazint = { ru = "Циазинт (Cyazint)", tier = 2, light = 12, base = false,
    parents = { "dandelion", "rose" }, start = "одуванчики и маки (по 4 на клетку)", chance = "≈ несколько % (цветы)",
    needs = "свет ≥ 12", drops = { "cyan dye", "бирюз" }, regrow = 1.0 },
  venomilia = { ru = "Веномилия (Venomilia)", tier = 3, light = 12, base = false,
    parents = { "rose", "tulip" }, start = "маки + мешки Тюльпана (или одуванчики и маки)", chance = "≈ 1–3 % (оценка)",
    needs = "свет ≥ 12; кусается", ambiguous = { "purple dye", "фиолет" }, regrow = 1.0 },
  stickreed = { ru = "Резиновый тростник (Stickreed)", tier = 4, light = 0, base = false,
    parents = { "reed" }, start = "сахарный тростник (16–40 шт.)", chance = "≈1.5 % на потомка (4× тростник)",
    needs = "свет не нужен; самая быстрая культура",
    drops = { "harz", "resin", "смол" }, ambiguous = { "reeds", "sugar", "сахарн" }, regrow = 0.75 },
  netherwart = { ru = "Адский нарост (Nether Wart)", tier = 5, light = 0, base = true, parents = {},
    seed = "адский нарост", start = "адский нарост", chance = "сажается предметом «Адский нарост»",
    needs = "песок душ под грядкой ускоряет", drops = { "nether_wart", "nether wart", "netherstalk", "адск" }, regrow = 1.0 },
  terrawart = { ru = "Терра-нарост (Terra Wart)", tier = 5, light = 0, base = true, parents = {},
    seed = "терра-нарост", start = "терра-нарост (или адский нарост: на снегу он сам станет терра-наростом)",
    chance = "сажается предметом; или адский нарост на снегу", needs = "снег под грядкой ускоряет",
    drops = { "terra", "терра" }, regrow = 1.0 },
  hops = { ru = "Хмель (Hops)", tier = 5, light = 9, base = false,
    parents = { "netherwart", "redwheat" }, start = "адский нарост (16–40 шт.)", chance = "≈2 % (адский нарост)",
    needs = "свет ≥ 9 на клетке", drops = { "hops", "хмел" }, regrow = 0.75 },
  redwheat = { ru = "Красная пшеница (Redwheat)", tier = 6, light = 5, base = false,
    parents = { "netherwart", "hops" }, start = "адский нарост (16–40 шт.)", chance = "≈1.9 % (адский нарост)",
    needs = "свет 5–10 (не ярче!), иначе не растёт",
    drops = { "redstone", "редстоун", "красная пыль" }, ambiguous = { "minecraft:wheat$", "пшениц" }, regrow = 0.85 },
  coffee = { ru = "Кофе (Coffee)", tier = 7, light = 9, base = true,
    parents = { "hops", "aurelia", "shining" }, seed = "кофейные зёрна",
    start = "кофейные зёрна (если есть) или мешки Хмеля", chance = "≈0.8 % (хмель), ≈1.4 % (Aurelia/Shining)",
    needs = "свет ≥ 9; урожай только на 5-й стадии", drops = { "cofee", "coffee", "кофе" }, regrow = 0.6 },
  ferru = { ru = "Ферру (Ferru, железо)", tier = 6, light = 0, base = false,
    parents = { "redwheat", "stagnium", "plumbiscus", "cyprium" }, start = "мешки Красной пшеницы (или другого металла)",
    chance = "≈1.4 % (Redwheat), ≈3.2 % от другого металла",
    needs = "под грядкой железная руда или блок железа", ore = "железная руда / блок железа",
    drops = { "iron", "желез" }, regrow = 0.85 },
  cyprium = { ru = "Циприум (Cyprium, медь)", tier = 6, light = 0, base = false, extra = true,
    parents = { "redwheat", "ferru", "stagnium", "plumbiscus" }, start = "мешки Красной пшеницы или Ферру",
    chance = "≈1.4 % / ≈3.2 %", needs = "под грядкой медная руда или блок меди", ore = "медная руда / блок меди",
    drops = { "copper", "медн", "медь" }, regrow = 0.85 },
  stagnium = { ru = "Стагниум (Stagnium, олово)", tier = 6, light = 0, base = false, extra = true,
    parents = { "redwheat", "ferru", "plumbiscus", "cyprium" }, start = "мешки Красной пшеницы или Ферру",
    chance = "≈1.4 % / ≈3.2 %", needs = "под грядкой оловянная руда или блок олова", ore = "оловянная руда / блок олова",
    drops = { "%f[%a]tin%f[%A]", "олов" }, regrow = 0.85 },
  plumbiscus = { ru = "Плюмбискус (Plumbiscus, свинец)", tier = 6, light = 0, base = false, extra = true,
    parents = { "redwheat", "ferru", "stagnium", "cyprium" }, start = "мешки Красной пшеницы или Ферру",
    chance = "≈1.4 % / ≈3.2 %", needs = "под грядкой свинцовая руда или блок свинца", ore = "свинцовая руда / блок свинца",
    drops = { "%f[%a]lead%f[%A]", "свинц" }, regrow = 0.85 },
  aurelia = { ru = "Аурелия (Aurelia, золото)", tier = 8, light = 0, base = false,
    parents = { "shining", "stagnium", "plumbiscus", "ferru" }, start = "мешки Ферру (или другого металла)",
    chance = "≈2.4 % от обычного металла, ≈3.2 % от Shining",
    needs = "под грядкой золотая руда или блок золота", ore = "золотая руда / блок золота",
    drops = { "gold", "золот" }, regrow = 0.9 },
  shining = { ru = "Шайнинг (Shining, серебро)", tier = 8, light = 0, base = false, extra = true,
    parents = { "aurelia", "stagnium", "plumbiscus", "ferru" }, start = "мешки Аурелии или Ферру",
    chance = "≈2.4 % / ≈3.2 % от Aurelia", needs = "под грядкой серебряная руда или блок серебра",
    ore = "серебряная руда / блок серебра", drops = { "silver", "серебр" }, regrow = 0.9 },
  eatingplant = { ru = "Растение-людоед (Eating Plant)", tier = 6, light = 10, base = false,
    parents = { "hops" }, start = "мешки Хмеля", chance = "≈0.3 %",
    needs = "лава под грядкой; кусается", ore = "лава под грядкой", drops = { "cactus", "кактус" }, regrow = 1.0 },
}

-- порядок в меню (от простых к сложным)
D.order = { "reed", "wheat", "carrots", "potato", "pumpkin", "melon", "dandelion", "rose", "cocoa",
  "blackthorn", "tulip", "cyazint", "venomilia", "stickreed", "netherwart", "terrawart", "hops", "redwheat",
  "coffee", "ferru", "cyprium", "stagnium", "plumbiscus", "aurelia", "shining", "eatingplant" }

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
  carrots = "carrots", carrot = "carrots", ["морковь"] = "carrots",
  potato = "potato", potatoes = "potato", ["картофель"] = "potato",
  pumpkin = "pumpkin", ["тыква"] = "pumpkin", melon = "melon", ["арбуз"] = "melon",
  dandelion = "dandelion", yellowflower = "dandelion", ["одуванчик"] = "dandelion",
  rose = "rose", redflower = "rose", ["роза"] = "rose",
  cocoa = "cocoa", ["какао"] = "cocoa",
  blackthorn = "blackthorn", ["тёрн"] = "blackthorn", tulip = "tulip", ["тюльпан"] = "tulip",
  cyazint = "cyazint", ["циазинт"] = "cyazint", venomilia = "venomilia", ["веномилия"] = "venomilia",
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

-- предметы, которыми культура сажается на палку (не мешки): шаблоны по "имя метка" в нижнем регистре
D.seedItems = {
  reed = { "minecraft:reeds" }, wheat = { "wheat_seeds" }, carrots = { "minecraft:carrot$", "minecraft:carrot " },
  potato = { "minecraft:potato$", "minecraft:potato " }, pumpkin = { "pumpkin_seeds" }, melon = { "melon_seeds" },
  dandelion = { "yellow_flower" }, rose = { "red_flower" }, cocoa = { "cocoa", "какао" },
  netherwart = { "nether_wart", "netherstalk" }, terrawart = { "terrawart", "терра" },
  coffee = { "cofeebeans", "coffeebeans", "coffee bean", "кофейн" },
}
function D.fromSeed(name, label)
  local s = D.lower(tostring(name or "") .. " " .. tostring(label or ""))
  for id, pats in pairs(D.seedItems) do
    for _, p in ipairs(pats) do if s:find(p) then return id end end
  end
  return nil
end

-- что положить в сундук «Семена от игрока» для цели
function D.startText(id)
  local sp = D.species[id]
  if not sp then return "мешки семян цели" end
  return sp.start or sp.seed or "мешки семян цели"
end

return D
