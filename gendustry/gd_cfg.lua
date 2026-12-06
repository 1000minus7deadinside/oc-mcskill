-- gd_cfg.lua : НАСТРОЙКИ. Правь под свою постройку. Адреса и стороны смотри через gendustry_test.
local sides = require("sides")
local cfg = {}

-- Транспозеры: короткое имя -> первые 4-8 символов адреса (из gendustry_test).
-- ВАЖНО: у каждого транспозера должна остаться хотя бы одна свободная сторона (у нас - ВЕРХ) под сетевой кабель к компьютеру!
cfg.transposers = {
  A = "aaaa",   -- хаб: Мутатрон, Импринтер, склады LIB и HYB
  B = "bbbb",   -- вход IN, выдача OUT, пасека 1
  C = "cccc",   -- пасеки 2-3, продукты PROD
  D = "dddd",   -- пасеки 4-5, мусор TRASH
  E = "eeee",   -- пасеки 6-7
}

-- Инвентари: имя -> список {транспозер, сторона}. Буфер виден двум транспозерам.
-- Стороны - со стороны транспозера: down/up/north/south/west/east (стороны света, не поворачиваются)
cfg.inv = {
  HYB   = { { "A", sides.west } },                        -- склад гибридов (алмазный сундук)
  MUT   = { { "A", sides.north } },                       -- Мутатрон
  IMP   = { { "A", sides.south } },                       -- Генетический импринтер
  LIB   = { { "A", sides.down } },                        -- склад ЧИСТЫХ пчёл (алмазный сундук)
  BUF1  = { { "A", sides.east }, { "B", sides.west } },   -- буфер A<->B
  IN    = { { "B", sides.north } },                       -- СЮДА кладёшь стартовых пчёл
  AP1   = { { "B", sides.south } },                       -- Промышленные пасеки
  OUT   = { { "B", sides.down } },                        -- ВЫДАЧА готовых пчёл
  BUF2  = { { "B", sides.east }, { "C", sides.west } },
  AP2   = { { "C", sides.north } },
  AP3   = { { "C", sides.south } },
  PROD  = { { "C", sides.down } },                        -- продукция пасек (соты и т.п.)
  BUF3  = { { "C", sides.east }, { "D", sides.west } },
  AP4   = { { "D", sides.north } },
  AP5   = { { "D", sides.south } },
  TRASH = { { "D", sides.down } },                        -- отходы мутатрона/импринтера, лишние гибриды
  BUF4  = { { "D", sides.east }, { "E", sides.west } },
  AP6   = { { "E", sides.north } },
  AP7   = { { "E", sides.south } },
}
cfg.buffers = { BUF1 = true, BUF2 = true, BUF3 = true, BUF4 = true }  -- через них можно возить транзитом
cfg.lib  = { "LIB" }     -- можно несколько складов: { "LIB", "LIB2" }
cfg.hyb  = { "HYB" }
cfg.prod = { "PROD" }
cfg.trash = "TRASH"      -- сюда: отходы (gendustry:Waste) и лишние гибридные трутни. Удобно - мусорка/переработка

-- Цветы, которые есть РЯДОМ С КАЖДОЙ пасекой (общая клумба). Убери то, чего нет.
-- flowers=обычные цветы, snow=те же цветы, rock=камень, jungle=лиана/трава, mushrooms=грибы,
-- dead=сухой куст, cacti=кактус, wheat=пшеница, water=кувшинка, nether=адский нарост,
-- sugar=тростник, redstone=редстоун-факел, leaves=листва, gourd=стебли тыквы/арбуза,
-- wood=бревно, sapling=саженец, fruit=плодовые листья Forestry, end=ЯЙЦО ДРАКОНА, book=книжная полка
cfg.garden = { "flowers", "snow", "rock", "jungle", "mushrooms", "dead", "cacti", "wheat", "water",
               "nether", "sugar", "redstone", "leaves", "gourd", "wood", "sapling", "fruit", "book" }
               -- добавь "end", если у пасек стоит яйцо дракона

-- Пасеки: inv, климат который она ДАЁТ (t: 1 ICY,2 COLD,3 NORMAL,4 WARM,5 HOT,6 HELLISH; h: 0 ARID,1 NORMAL,2 DAMP)
-- sky=true - над пасекой видно небо (или улучшение «Открытое небо»), rainproof=true - стекло сверху/«Герметизация»
-- flowers = свой список (если не задан - cfg.garden). adapter = адрес адаптера рядом (необязательно)
cfg.apiaries = {
  { inv = "AP1", name = "Равнины-1", t = 3, h = 1, sky = true, rainproof = true },
  { inv = "AP2", name = "Равнины-2", t = 3, h = 1, sky = true, rainproof = true },
  { inv = "AP3", name = "Равнины-3", t = 3, h = 1, sky = true, rainproof = true },
  { inv = "AP4", name = "Пустыня",   t = 5, h = 0, sky = true, rainproof = true },
  { inv = "AP5", name = "Ад",        t = 6, h = 0, sky = true, rainproof = true },
  { inv = "AP6", name = "Джунгли",   t = 4, h = 2, sky = true, rainproof = true },
  { inv = "AP7", name = "Лёд",       t = 1, h = 1, sky = true, rainproof = true },  -- «Зима» + 1 охладитель
}

-- Импринтер: в нём лежит ТВОЙ шаблон. Каждая матка из мутатрона и каждая принцесса перед пасекой
-- проходит импринтер. template - какие гены записаны в шаблоне (влияет на выбор пасеки):
--   fe=плодовитость(4=MAX), td/tu/hd/hu=допуски, f=цветы, c=пещерная, r=летает в дождь, n=ночная
cfg.imprinter = true
cfg.template = { fe = 4, f = "flowers" }   -- РЕКОМЕНДУЕТСЯ: плодовитость MAX (из Зимней) + цветы «Обычные» (из Лесной)
-- cfg.template = { fe = 4 }                 -- только плодовитость: тогда у пасек нужна вся клумба, а для 5 видов - яйцо дракона
-- cfg.template = { fe = 4, f = "flowers", td = 1, tu = 1, hd = 1, hu = 1, c = true, r = true, n = true }

-- Выдача и запасы
cfg.outDrones = 4           -- сколько чистых трутней каждого вида выдать в OUT
cfg.dronesPerUse = 2        -- запас трутней: по 2 на каждую ещё не сделанную мутацию с этим видом
cfg.maxParentDrones = 16    -- ...но не больше стольких (трутни с одинаковыми генами стакаются)
cfg.deliverPrincess = false -- true = выдать ещё и по принцессе каждого вида (нужно много принцесс!)
cfg.keepPrincesses = 4      -- столько свободных принцесс не выдавать (рабочий запас)
cfg.extraDrones = {         -- доп. трутни на выдачу (для пробоотборника - сделать шаблон)
  ["forestry.speciesWintry"] = 30,   -- ген «Плодовитость: максимальная»
  ["forestry.speciesForest"] = 30,   -- ген «Цветы: обычные»
}
cfg.keepHybDrones = 2       -- гибридных трутней одного вида держать в HYB (остальные - в TRASH)
cfg.holidays = false        -- праздничные виды (Leporine/Merry/Tipsy/Tricky) - только в даты праздников
cfg.skip = {}               -- uid видов, которые не выводить (опасные эффекты и т.п.)

-- Тайминги (реальные секунды)
cfg.poll = 3                -- пауза между проходами
cfg.apiaryTimeout = 1800    -- если матка в пасеке дольше - предупреждение (климат/цветы?)
cfg.mutatronTimeout = 300
cfg.imprinterTimeout = 300
cfg.maxConvTries = 8        -- неудачных «перекрасок» подряд на один вид, потом пауза до простоя
cfg.strictRain = false
cfg.useGetAllStacks = true  -- false, если gendustry_test показал, что getAllStacks не работает

return cfg
