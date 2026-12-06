-- AUTO-GENERATED from Binnie Botany 1.7.10 source (FlowerSpecies.java, EnumFlowerColor.java)
-- by tools/gen_data.py. Do not edit by hand.
local D = {}
-- colour index = pigment damage value = EnumFlowerColor ordinal (0-based); Lua table is 1-based
D.colors = {"AQUAMARINE","BLACK","BLUE","BROWN","CADET_BLUE","CHOCOLATE","CORAL","CRIMSON","CYAN","DARK_GOLDENROD","DARK_GRAY","DARK_GREEN","DARK_KHAKI","DARK_OLIVE_GREEN","DARK_ORANGE","DARK_SALMON","DARK_SEA_GREEN","DARK_SLATE_BLUE","DARK_SLATE_GRAY","DARK_TURQUOISE","DARK_VIOLET","DEEP_PINK","DEEP_SKY_BLUE","DIM_GRAY","DODGER_BLUE","GOLD","GOLDENROD","GRAY","GREEN","HOT_PINK","INDIAN_RED","INDIGO","KHAKI","LAVENDER","LEMON_CHIFFON","LIGHT_GRAY","LIGHT_SEA_GREEN","LIGHT_STEEL_BLUE","LIME","LIME_GREEN","MAGENTA","MAROON","MEDIUM_AQUAMARINE","MEDIUM_ORCHID","MEDIUM_PURPLE","MEDIUM_SEA_GREEN","MEDIUM_VIOLET_RED","MISTY_ROSE","NAVY","OLIVE","OLIVE_DRAB","ORANGE","PALE_GREEN","PALE_TURQUOISE","PALE_VIOLET_RED","PERU","PINK","PLUM","PURPLE","RED","ROSY_BROWN","ROYAL_BLUE","SALMON","SANDY_BROWN","SEA_GREEN","SIENNA","SKY_BLUE","SLATE_BLUE","SLATE_GRAY","SPRING_GREEN","STEEL_BLUE","TAN","TEAL","THISTLE","TURQUOISE","VIOLET","WHEAT","WHITE","YELLOW","YELLOW_GREEN"}
D.colorsRu = {"Аквамарин (цвет морской волны)","Чёрный","Глубоко-синий","Красно-коричневый","Тускло-синий","Светло-коричневый","Коралловый","Малиновый","Голубой","Тёмно-бронзовый","Серый","Тёмно-зелёный","Темно-бежевый","Тёмно-оливковый","Красно-оранжевый","Тёмно-лососевый","Тускло-зелёный","Тёмно-синевато-серый","Тёмно-зеленовато-голубой","Бирюзовый (сине-зелёный)","Фиолетовый","Ярко-розовый","Светло-синий","Тёмно-серый","Синий","Золотистый","Бронзовый","Тускло-серый","Зелёный","Розовый","Кирпично-красный","Индиго (синий)","Бежевый","Блекло-голубой","Бледно-жёлтый","Светло-серый","Тёмно-бирюзовый","Бледно-голубой","Лимонный","Светло-зелёный","Фуксин (ярко-красный)","Тёмно-бордовый","Светло-мятный","Светло-пурпурный","Светло-мраморный","Мятный","Пурпурно-красный","Бледно-розовый","Тёмно-тёмно-синий","Тёмно-жёлтый","Оливковый","Оранжевый","Бледно-зелёный","Бледно-бирюзовый","Тускло-розовый","Желтовато-коричневый","Бледно-розовый","Светло-розовато-лиловый","Тёмно-фиолетовый","Красный","Тускло-красный","Королевский синий","Лососевый","Бледно-коричневый","Тёмно-мятный","Коричневый","Небесно-голубой","Грифельно-синий","Синевато-серый","Весенне-зеленый","Синий со стальным оттенком","Бледно-рыжевато-коричневый","Бирюзово-голубой","Бледно-фиолетовый","Светло-бирюзовый","Розовато-лиловый","Бледно-оранжевый","Белый","Жёлтый","Жёлто-зелёный"}
-- ph/mo/te = {min,max} indices. pH: 0 ACID 1 NEUTRAL 2 ALKALINE; moisture: 0 DRY 1 NORMAL 2 DAMP;
-- temperature (Forestry): 2 COLD 3 NORMAL 4 WARM 5 HOT. life = max age (lifespan/5). col = default primary colour index
D.species = {
  DANDELION={ru="Одуванчик",ph={0,2},mo={0,2},te={2,4},fert=3,life=7,col=78,sec=78,tall=false},
  POPPY={ru="Мак",ph={0,1},mo={0,1},te={2,6},fert=3,life=4,col=59,sec=59,tall=false},
  ORCHID={ru="Орхидея",ph={0,0},mo={0,2},te={2,4},fert=2,life=10,col=22,sec=22,tall=false},
  ALLIUM={ru="Лук",ph={1,2},mo={0,1},te={2,4},fert=2,life=8,col=44,sec=44,tall=false},
  BLUET={ru="Голубой василек",ph={0,1},mo={2,2},te={2,4},fert=1,life=8,col=33,sec=32,tall=false},
  TULIP={ru="Тюльпан",ph={1,1},mo={0,2},te={2,4},fert=2,life=10,col=75,sec=75,tall=false},
  DAISY={ru="Маргаритка",ph={0,1},mo={0,1},te={2,6},fert=2,life=8,col=77,sec=78,tall=false},
  CORNFLOWER={ru="Василек",ph={0,2},mo={1,1},te={2,4},fert=3,life=4,col=66,sec=66,tall=false},
  PANSY={ru="Анютины глазки",ph={0,0},mo={1,1},te={3,4},fert=2,life=7,col=56,sec=58,tall=false},
  IRIS={ru="Ирис",ph={0,0},mo={1,1},te={3,4},fert=3,life=8,col=35,sec=58,tall=false},
  LAVENDER={ru="Лаванда",ph={1,2},mo={0,1},te={3,4},fert=3,life=8,col=43,sec=43,tall=true},
  VIOLA={ru="Фиалка",ph={0,0},mo={0,1},te={2,4},fert=2,life=7,col=44,sec=67,tall=false},
  DAFFODIL={ru="Нарцисс",ph={0,1},mo={1,1},te={2,4},fert=3,life=9,col=78,sec=25,tall=false},
  DAHLIA={ru="Георгин",ph={0,1},mo={1,2},te={1,5},fert=2,life=8,col=29,sec=21,tall=false},
  PEONY={ru="Пеоны",ph={1,2},mo={1,2},te={2,4},fert=1,life=10,col=73,sec=73,tall=true},
  ROSE={ru="Роза",ph={0,1},mo={1,1},te={2,4},fert=1,life=12,col=59,sec=59,tall=true},
  LILAC={ru="Сирень",ph={1,2},mo={1,1},te={2,4},fert=1,life=12,col=57,sec=57,tall=true},
  HYDRANGEA={ru="Гортензия",ph={0,2},mo={2,2},te={2,4},fert=1,life=12,col=22,sec=22,tall=true},
  FOXGLOVE={ru="Наперстянка",ph={0,1},mo={1,2},te={2,4},fert=1,life=7,col=29,sec=29,tall=true},
  ZINNIA={ru="Цинния",ph={0,2},mo={0,1},te={1,5},fert=2,life=4,col=46,sec=78,tall=false},
  CHRYSANTHEMUM={ru="Хризантема",ph={0,1},mo={0,1},te={2,4},fert=3,life=10,col=75,sec=75,tall=false},
  MARIGOLD={ru="Ноготки",ph={0,1},mo={1,2},te={2,6},fert=3,life=4,col=25,sec=14,tall=false},
  GERANIUM={ru="Герань",ph={0,2},mo={1,1},te={3,5},fert=1,life=10,col=21,sec=21,tall=false},
  AZALEA={ru="Азалия",ph={0,0},mo={1,1},te={2,4},fert=2,life=8,col=29,sec=29,tall=false},
  PRIMROSE={ru="Первоцвет",ph={0,1},mo={1,2},te={2,4},fert=2,life=10,col=59,sec=25,tall=false},
  ASTER={ru="Астра",ph={0,2},mo={1,1},te={2,4},fert=2,life=8,col=44,sec=26,tall=false},
  CARNATION={ru="Гвоздика садовая",ph={1,2},mo={1,1},te={2,4},fert=2,life=8,col=7,sec=77,tall=false},
  LILY={ru="Лилия",ph={0,1},mo={1,1},te={3,5},fert=1,life=10,col=56,sec=25,tall=false},
  YARROW={ru="Тысячелистник",ph={0,1},mo={0,1},te={2,4},fert=3,life=8,col=78,sec=78,tall=false},
  PETUNIA={ru="Петуния",ph={0,1},mo={1,2},te={4,5},fert=2,life=4,col=46,sec=73,tall=false},
  AGAPANTHUS={ru="Агапантус",ph={0,2},mo={0,1},te={3,5},fert=2,life=8,col=22,sec=22,tall=false},
  FUCHSIA={ru="Фуксия",ph={0,2},mo={1,2},te={3,5},fert=2,life=7,col=21,sec=43,tall=false},
  DIANTHUS={ru="Гвоздика",ph={1,2},mo={0,1},te={1,5},fert=2,life=6,col=7,sec=29,tall=false},
  FORGET={ru="Незабудка",ph={0,0},mo={1,2},te={3,4},fert=2,life=6,col=37,sec=37,tall=false},
  ANEMONE={ru="Анемон",ph={0,2},mo={1,2},te={2,4},fert=3,life=8,col=59,sec=47,tall=false},
  AQUILEGIA={ru="Аквилегия",ph={1,1},mo={1,2},te={2,4},fert=2,life=8,col=67,sec=73,tall=false},
  EDELWEISS={ru="Эдельвейс",ph={1,2},mo={0,1},te={2,3},fert=1,life=8,col=77,sec=32,tall=false},
  SCABIOUS={ru="Скабиоза",ph={1,2},mo={1,1},te={2,3},fert=2,life=7,col=61,sec=61,tall=false},
  CONEFLOWER={ru="Эхинация",ph={0,2},mo={1,1},te={2,4},fert=2,life=8,col=75,sec=14,tall=false},
  GAILLARDIA={ru="Гайлардия",ph={0,2},mo={1,2},te={1,5},fert=3,life=10,col=14,sec=78,tall=false},
  AURICULA={ru="Первоцвет ушковидный",ph={0,1},mo={1,2},te={2,4},fert=2,life=9,col=59,sec=78,tall=false},
  CAMELLIA={ru="Камелия",ph={0,0},mo={2,2},te={4,5},fert=2,life=8,col=7,sec=7,tall=true},
  GOLDENROD={ru="Золотарник",ph={0,2},mo={1,1},te={2,4},fert=3,life=8,col=25,sec=25,tall=true},
  ALTHEA={ru="Алтей",ph={0,1},mo={1,1},te={3,5},fert=1,life=9,col=73,sec=43,tall=true},
  PENSTEMON={ru="Пенстемон",ph={1,1},mo={0,1},te={4,5},fert=1,life=10,col=43,sec=73,tall=true},
  DELPHINIUM={ru="Живокость",ph={1,1},mo={1,2},te={2,3},fert=1,life=12,col=17,sec=17,tall=true},
  HOLLYHOCK={ru="Штокроза",ph={1,2},mo={1,1},te={2,4},fert=1,life=10,col=1,sec=25,tall=true},
}
D.order = {"DANDELION","POPPY","ORCHID","ALLIUM","BLUET","TULIP","DAISY","CORNFLOWER","PANSY","IRIS","LAVENDER","VIOLA","DAFFODIL","DAHLIA","PEONY","ROSE","LILAC","HYDRANGEA","FOXGLOVE","ZINNIA","CHRYSANTHEMUM","MARIGOLD","GERANIUM","AZALEA","PRIMROSE","ASTER","CARNATION","LILY","YARROW","PETUNIA","AGAPANTHUS","FUCHSIA","DIANTHUS","FORGET","ANEMONE","AQUILEGIA","EDELWEISS","SCABIOUS","CONEFLOWER","GAILLARDIA","AURICULA","CAMELLIA","GOLDENROD","ALTHEA","PENSTEMON","DELPHINIUM","HOLLYHOCK"}
D.base = {"DANDELION","POPPY","ORCHID","ALLIUM","BLUET","TULIP","DAISY","PEONY","ROSE","LILAC"}
-- mutations in topological order: {child, parentA, parentB, chancePercent}
D.muts = {
  {"CORNFLOWER","DANDELION","TULIP",10},
  {"VIOLA","ORCHID","POPPY",15},
  {"DAFFODIL","DANDELION","POPPY",10},
  {"DAHLIA","DAISY","ALLIUM",15},
  {"HYDRANGEA","PEONY","BLUET",10},
  {"MARIGOLD","DAISY","DANDELION",10},
  {"GERANIUM","TULIP","ORCHID",15},
  {"ASTER","DAISY","TULIP",10},
  {"YARROW","DANDELION","ORCHID",10},
  {"DIANTHUS","TULIP","POPPY",15},
  {"FORGET","ORCHID","BLUET",10},
  {"EDELWEISS","PEONY","BLUET",5},
  {"PENSTEMON","PEONY","LILAC",5},
  {"DELPHINIUM","LILAC","BLUET",5},
  {"PANSY","TULIP","VIOLA",5},
  {"IRIS","ORCHID","VIOLA",10},
  {"LAVENDER","ALLIUM","VIOLA",10},
  {"ZINNIA","DAHLIA","MARIGOLD",5},
  {"CHRYSANTHEMUM","GERANIUM","ROSE",10},
  {"AZALEA","ORCHID","GERANIUM",5},
  {"CARNATION","DIANTHUS","ROSE",5},
  {"PETUNIA","TULIP","DAHLIA",5},
  {"AGAPANTHUS","ALLIUM","GERANIUM",5},
  {"SCABIOUS","ALLIUM","CORNFLOWER",5},
  {"CONEFLOWER","TULIP","CORNFLOWER",5},
  {"GAILLARDIA","DANDELION","MARIGOLD",5},
  {"AURICULA","POPPY","GERANIUM",10},
  {"CAMELLIA","HYDRANGEA","ROSE",5},
  {"GOLDENROD","LILAC","MARIGOLD",10},
  {"FOXGLOVE","LILAC","ZINNIA",5},
  {"PRIMROSE","CHRYSANTHEMUM","AURICULA",5},
  {"LILY","TULIP","CHRYSANTHEMUM",5},
  {"AQUILEGIA","IRIS","POPPY",5},
  {"ALTHEA","HYDRANGEA","IRIS",5},
  {"HOLLYHOCK","DELPHINIUM","LAVENDER",5},
  {"FUCHSIA","FOXGLOVE","DAHLIA",5},
  {"ANEMONE","AQUILEGIA","ROSE",5},
}
-- colour plan (generation order): {result, colourA, colourB, chancePercent}; chance>=100 = guaranteed
D.colorPlan = {
  {62,56,59,90}, -- SALMON = PINK + RED
  {30,7,59,115}, -- INDIAN_RED = CRIMSON + RED
  {52,22,78,60}, -- PALE_GREEN = DEEP_SKY_BLUE + YELLOW
  {24,37,61,100}, -- DODGER_BLUE = LIGHT_STEEL_BLUE + ROYAL_BLUE
  {16,14,22,70}, -- DARK_SEA_GREEN = DARK_ORANGE + DEEP_SKY_BLUE
  {32,25,78,115}, -- KHAKI = GOLD + YELLOW
  {47,33,73,115}, -- MISTY_ROSE = LAVENDER + THISTLE
  {79,66,78,75}, -- YELLOW_GREEN = SKY_BLUE + YELLOW
  {53,66,77,105}, -- PALE_TURQUOISE = SKY_BLUE + WHITE
  {54,29,56,105}, -- PALE_VIOLET_RED = HOT_PINK + PINK
  {40,43,75,115}, -- MAGENTA = MEDIUM_ORCHID + VIOLET
  {63,14,56,95}, -- SANDY_BROWN = DARK_ORANGE + PINK
  {20,46,67,100}, -- DARK_VIOLET = MEDIUM_VIOLET_RED + SLATE_BLUE
  {5,25,59,75}, -- CHOCOLATE = GOLD + RED
  {71,14,37,85}, -- TAN = DARK_ORANGE + LIGHT_STEEL_BLUE
  {12,25,66,75}, -- DARK_KHAKI = GOLD + SKY_BLUE
  {26,25,56,80}, -- GOLDENROD = GOLD + PINK
  {6,14,59,100}, -- CORAL = DARK_ORANGE + RED
  {58,17,46,100}, -- PURPLE = DARK_SLATE_BLUE + MEDIUM_VIOLET_RED
  {15,14,57,80}, -- DARK_SALMON = DARK_ORANGE + PLUM
  {51,14,25,100}, -- ORANGE = DARK_ORANGE + GOLD
  {60,14,61,65}, -- ROSY_BROWN = DARK_ORANGE + ROYAL_BLUE
  {65,14,17,60}, -- SIENNA = DARK_ORANGE + DARK_SLATE_BLUE
  {3,17,59,80}, -- BROWN = DARK_SLATE_BLUE + RED
  {70,17,22,75}, -- STEEL_BLUE = DARK_SLATE_BLUE + DEEP_SKY_BLUE
  {41,1,7,80}, -- MAROON = BLACK + CRIMSON
  {18,1,66,55}, -- DARK_SLATE_GRAY = BLACK + SKY_BLUE
  {23,1,73,55}, -- DIM_GRAY = BLACK + THISTLE
  {68,23,70,105}, -- SLATE_GRAY = DIM_GRAY + STEEL_BLUE
  {74,22,52,75}, -- TURQUOISE = DEEP_SKY_BLUE + PALE_GREEN
  {42,16,52,110}, -- MEDIUM_AQUAMARINE = DARK_SEA_GREEN + PALE_GREEN
  {4,23,66,90}, -- CADET_BLUE = DIM_GRAY + SKY_BLUE
  {10,35,60,105}, -- DARK_GRAY = LIGHT_GRAY + ROSY_BROWN
  {0,52,77,100}, -- AQUAMARINE = PALE_GREEN + WHITE
  {76,35,71,110}, -- WHEAT = LIGHT_GRAY + TAN
  {27,23,60,100}, -- GRAY = DIM_GRAY + ROSY_BROWN
  {55,14,60,100}, -- PERU = DARK_ORANGE + ROSY_BROWN
  {9,12,26,110}, -- DARK_GOLDENROD = DARK_KHAKI + GOLDENROD
  {31,17,20,110}, -- INDIGO = DARK_SLATE_BLUE + DARK_VIOLET
  {13,12,18,75}, -- DARK_OLIVE_GREEN = DARK_KHAKI + DARK_SLATE_GRAY
  {34,32,77,105}, -- LEMON_CHIFFON = KHAKI + WHITE
  {39,52,79,110}, -- LIME_GREEN = PALE_GREEN + YELLOW_GREEN
  {19,53,66,115}, -- DARK_TURQUOISE = PALE_TURQUOISE + SKY_BLUE
  {36,12,22,75}, -- LIGHT_SEA_GREEN = DARK_KHAKI + DEEP_SKY_BLUE
  {64,16,18,80}, -- SEA_GREEN = DARK_SEA_GREEN + DARK_SLATE_GRAY
  {2,20,67,115}, -- BLUE = DARK_VIOLET + SLATE_BLUE
  {49,18,26,75}, -- OLIVE = DARK_SLATE_GRAY + GOLDENROD
  {45,18,52,70}, -- MEDIUM_SEA_GREEN = DARK_SLATE_GRAY + PALE_GREEN
  {50,23,79,85}, -- OLIVE_DRAB = DIM_GRAY + YELLOW_GREEN
  {48,17,31,115}, -- NAVY = DARK_SLATE_BLUE + INDIGO
  {72,23,64,100}, -- TEAL = DIM_GRAY + SEA_GREEN
  {11,1,45,65}, -- DARK_GREEN = BLACK + MEDIUM_SEA_GREEN
  {8,53,74,115}, -- CYAN = PALE_TURQUOISE + TURQUOISE
  {69,0,52,115}, -- SPRING_GREEN = AQUAMARINE + PALE_GREEN
  {28,13,64,110}, -- GREEN = DARK_OLIVE_GREEN + SEA_GREEN
  {38,39,79,115}, -- LIME = LIME_GREEN + YELLOW_GREEN
}
-- vanilla flowers -> Botany species & colour (Botany converts them when placed on Botany soil)
D.vanilla = {
  ["minecraft:yellow_flower:0"]={"DANDELION",78},
  ["minecraft:red_flower:0"]={"POPPY",59},
  ["minecraft:red_flower:1"]={"ORCHID",22},
  ["minecraft:red_flower:2"]={"ALLIUM",44},
  ["minecraft:red_flower:3"]={"BLUET",33},
  ["minecraft:red_flower:4"]={"TULIP",7},
  ["minecraft:red_flower:5"]={"TULIP",14},
  ["minecraft:red_flower:6"]={"TULIP",77},
  ["minecraft:red_flower:7"]={"TULIP",75},
  ["minecraft:red_flower:8"]={"DAISY",77},
  ["minecraft:double_plant:1"]={"LILAC",57},
  ["minecraft:double_plant:4"]={"ROSE",59},
  ["minecraft:double_plant:5"]={"PEONY",73},
}
return D
