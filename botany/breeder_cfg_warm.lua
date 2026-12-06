-- Второй (тёплый) участок для 3 видов, которым нужен биом WARM (Джунгли):
-- Пенстемон (Пион+Сирень), Петуния (Тюльпан+Георгин), Камелия (Гортензия+Роза).
-- Запускать тем же breeder.lua на ОТДЕЛЬНОМ роботе: скопируй этот файл поверх breeder_cfg.lua.
-- Родителей (Пион, Сирень, Тюльпан, Георгин, Гортензия, Роза) положи в INPUT этого робота.
return {
  name       = "breeder",
  bedSide    = "right",
  temp       = 4,          -- WARM
  energyLow  = 0.35, energyFull = 0.95,
  charger    = { x = 0 },
  chests = {
    stock    = { x = 0,  side = "up"    },
    input    = { x = 0,  side = "left"  },
    pigment  = { x = 0,  side = "right" },  -- пигменты (стакаются; полезный побочный продукт)
    trash    = { x = -1, side = "right", void = true },  -- НЕ сундук: пустая ниша, робот выбрасывает брак на землю (исчезнет через 5 мин)
    stock2   = { x = -1, side = "down"  },  -- второй склад (робот стоит над ним); ботанические цветы не стакаются, места надо много
    colorlib = { x = -1, side = "up"    },
    output   = { x = -1, side = "left"  },  -- сундук Iron Chests (не сливается с INPUT)
  },
  stockChests = { "stock", "stock2" },
  onlyTargets = { "PENSTEMON", "PETUNIA", "CAMELLIA" },  -- делать только эти виды (и их предков, если их нет в INPUT)
  outCopies   = 16,        -- сколько копий каждого целевого вида выдать в OUTPUT (размножитель на равнине их не вырастит!)
  cells = {
    { name = "W1", x = 1, soil = { "N1", "N1", "N1", "N1", "N1" }, build = { back = { [2] = "S", [5] = "S" } } },  -- Пенстемон, Петуния (песок b2, b5)
    { name = "W2", x = 8, soil = { "A2", "N1", "A2", "N2", "A2" }, build = { back = { [3] = "S", [4] = "W" } } },  -- Камелия (песок b3, вода b4)
  },
  minStock = 3, reserve = 1, stockMax = 6, keepPerColor = 1, parallelSame = 1,
  harvestWait = 240, refreshFactor = 0.7, jobTimeoutHours = 30,
  bonemealParents = true, bonemealChildren = false, useShears = true, usePigment = true,
  colors = false,          -- цвета делает основной участок
  sweepPause = 20, solidIsFlower = false,
}
