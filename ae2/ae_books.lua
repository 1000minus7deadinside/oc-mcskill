-- ae_books.lua : каталог зачарований Minecraft 1.7.10 и разбор книг из МЭ.
-- Сервер может прятать NBT: тогда показываем диагностику, книги не выдумываем.
local L = require("ae_lib")

local B = {}

-- id = числовой ID Minecraft 1.7.10, en = английское имя, ru = русское
B.CATALOG = {
  { id = 0,  en = "Protection",            ru = "Защита" },
  { id = 1,  en = "Fire Protection",       ru = "Огнеупорность" },
  { id = 2,  en = "Feather Falling",       ru = "Невесомость" },
  { id = 3,  en = "Blast Protection",      ru = "Взрывоустойчивость" },
  { id = 4,  en = "Projectile Protection", ru = "Защита от снарядов" },
  { id = 5,  en = "Respiration",           ru = "Подводное дыхание" },
  { id = 6,  en = "Aqua Affinity",         ru = "Родство с водой" },
  { id = 7,  en = "Thorns",                ru = "Шипы" },
  { id = 16, en = "Sharpness",             ru = "Острота" },
  { id = 17, en = "Smite",                 ru = "Небесная кара" },
  { id = 18, en = "Bane of Arthropods",    ru = "Бич членистоногих" },
  { id = 19, en = "Knockback",             ru = "Отдача" },
  { id = 20, en = "Fire Aspect",           ru = "Заговор огня" },
  { id = 21, en = "Looting",               ru = "Добыча" },
  { id = 32, en = "Efficiency",            ru = "Эффективность" },
  { id = 33, en = "Silk Touch",            ru = "Шёлковое касание" },
  { id = 34, en = "Unbreaking",            ru = "Прочность" },
  { id = 35, en = "Fortune",               ru = "Удача" },
  { id = 48, en = "Power",                 ru = "Сила" },
  { id = 49, en = "Punch",                 ru = "Откидывание" },
  { id = 50, en = "Flame",                 ru = "Воспламенение" },
  { id = 51, en = "Infinity",              ru = "Бесконечность" },
  { id = 61, en = "Luck of the Sea",       ru = "Везучий рыбак" },
  { id = 62, en = "Lure",                  ru = "Приманка" },
}

local NAME_TO_ID = {}
for _, e in ipairs(B.CATALOG) do
  NAME_TO_ID[e.en:lower()] = e.id
  NAME_TO_ID[e.ru:lower()] = e.id
  NAME_TO_ID["enchantment." .. e.en:lower():gsub(" ", "_")] = e.id
end
-- частые внутренние имена 1.7.10
NAME_TO_ID["protection"] = 0
NAME_TO_ID["fire_protection"] = 1
NAME_TO_ID["feather_falling"] = 2
NAME_TO_ID["blast_protection"] = 3
NAME_TO_ID["projectile_protection"] = 4
NAME_TO_ID["respiration"] = 5
NAME_TO_ID["aqua_affinity"] = 6
NAME_TO_ID["thorns"] = 7
NAME_TO_ID["sharpness"] = 16
NAME_TO_ID["damage_all"] = 16
NAME_TO_ID["smite"] = 17
NAME_TO_ID["damage_undead"] = 17
NAME_TO_ID["bane_of_arthropods"] = 18
NAME_TO_ID["damage_arthropods"] = 18
NAME_TO_ID["knockback"] = 19
NAME_TO_ID["fire_aspect"] = 20
NAME_TO_ID["looting"] = 21
NAME_TO_ID["loot_bonus"] = 21
NAME_TO_ID["efficiency"] = 32
NAME_TO_ID["dig_speed"] = 32
NAME_TO_ID["silk_touch"] = 33
NAME_TO_ID["untouching"] = 33
NAME_TO_ID["unbreaking"] = 34
NAME_TO_ID["durability"] = 34
NAME_TO_ID["fortune"] = 35
NAME_TO_ID["loot_bonus_blocks"] = 35
NAME_TO_ID["power"] = 48
NAME_TO_ID["arrow_damage"] = 48
NAME_TO_ID["punch"] = 49
NAME_TO_ID["arrow_knockback"] = 49
NAME_TO_ID["flame"] = 50
NAME_TO_ID["arrow_fire"] = 50
NAME_TO_ID["infinity"] = 51
NAME_TO_ID["arrow_infinite"] = 51
NAME_TO_ID["luck_of_the_sea"] = 61
NAME_TO_ID["luck"] = 61
NAME_TO_ID["lure"] = 62
NAME_TO_ID["luck_of_the_sea"] = 61

function B.catalog(custom)
  local out = {}
  for _, e in ipairs(B.CATALOG) do out[#out + 1] = e end
  for _, e in ipairs(custom or {}) do
    if type(e) == "table" and e.id then
      out[#out + 1] = { id = tonumber(e.id), en = e.en or ("id " .. tostring(e.id)), ru = e.ru or e.en or ("Чар " .. tostring(e.id)), custom = true }
    end
  end
  return out
end

function B.byId(id, custom)
  id = tonumber(id)
  if not id then return nil end
  for _, e in ipairs(B.catalog(custom)) do if e.id == id then return e end end
  return { id = id, en = "id " .. id, ru = "Чар #" .. id }
end

function B.resolveId(v)
  if v == nil then return nil end
  local n = tonumber(v)
  if n then return n end
  local s = tostring(v):lower():gsub("^enchantment%.", ""):gsub("%s+", "_")
  return NAME_TO_ID[s] or NAME_TO_ID[tostring(v):lower()]
end

local function pushEnch(out, id, lvl, label)
  id = B.resolveId(id)
  if not id then return end
  lvl = tonumber(lvl) or 1
  out[#out + 1] = { id = id, lvl = lvl, label = label }
end

local function walkEnchTable(t, out)
  if type(t) ~= "table" then return end
  -- массив { {id=, lvl=}, ... } или { {name=, level=} }
  local n = t.n or #t
  if n > 0 then
    for i = 1, n do
      local e = t[i]
      if type(e) == "table" then
        pushEnch(out, e.id or e.ench or e.name or e.label, e.lvl or e.level or e.lvlvl or e.l, e.label or e.name)
      end
    end
    return
  end
  -- словарь name -> level
  for k, v in pairs(t) do
    if type(v) == "number" then pushEnch(out, k, v)
    elseif type(v) == "table" then pushEnch(out, v.id or v.name or k, v.lvl or v.level or v.l, v.label or v.name) end
  end
end

local function findTag(stack)
  if type(stack) ~= "table" then return nil end
  if type(stack.tag) == "table" then return stack.tag end
  if type(stack.nbt) == "table" then return stack.nbt end
  if type(stack.nbt_decoded) == "table" then return stack.nbt_decoded end
  if type(stack.data) == "table" then return stack.data end
  return nil
end

-- разобрать зачарования стека. Возвращает { list=, hidden=, source= }
function B.parseStack(stack)
  local list = {}
  if type(stack) ~= "table" then return { list = list, hidden = true, source = "нет стека" } end
  if type(stack.enchantments) == "table" then
    walkEnchTable(stack.enchantments, list)
    if #list > 0 then return { list = list, hidden = false, source = "enchantments" } end
  end
  local tag = findTag(stack)
  if tag then
    if tag.StoredEnchantments then walkEnchTable(tag.StoredEnchantments, list) end
    if #list == 0 and tag.ench then walkEnchTable(tag.ench, list) end
    if #list == 0 and tag.Enchantments then walkEnchTable(tag.Enchantments, list) end
    if #list > 0 then return { list = list, hidden = false, source = "nbt" } end
  end
  -- иногда OC кладёт StoredEnchantments прямо в стек
  if stack.StoredEnchantments then
    walkEnchTable(stack.StoredEnchantments, list)
    if #list > 0 then return { list = list, hidden = false, source = "StoredEnchantments" } end
  end
  local isBook = tostring(stack.name or "") == "minecraft:enchanted_book"
  local hasTag = stack.hasTag == true or tag ~= nil
  if isBook and #list == 0 then
    return { list = list, hidden = true, source = hasTag and "NBT есть, список чар пуст" or "сервер скрыл NBT книги" }
  end
  return { list = list, hidden = false, source = "нет чар" }
end

function B.isBook(stack)
  if type(stack) ~= "table" then return false end
  local nm = tostring(stack.name or "")
  if nm == "minecraft:enchanted_book" then return true end
  if nm:find("enchanted_book", 1, true) then return true end
  local p = B.parseStack(stack)
  return #p.list > 0 and (nm:find("book", 1, true) ~= nil)
end

function B.cleanliness(n)
  n = tonumber(n) or 0
  if n <= 1 then return "clean" end
  return "dirty"
end

function B.matchFilter(nEnch, filter)
  filter = filter or "any"
  if filter == "any" then return true end
  if filter == "clean" then return nEnch == 1 end
  if filter == "dirty" then return nEnch >= 2 end
  return true
end

function B.wanted(enchList, selected)
  selected = selected or {}
  local anySel = false
  for _, v in pairs(selected) do if v then anySel = true; break end end
  if not anySel then return true end
  for _, e in ipairs(enchList or {}) do
    if selected[e.id] or selected[tostring(e.id)] then return true end
  end
  return false
end

function B.signature(book)
  local parts = { tostring(book.name), tostring(book.damage or 0) }
  local ids = {}
  for _, e in ipairs(book.ench or {}) do ids[#ids + 1] = tostring(e.id) .. ":" .. tostring(e.lvl or 1) end
  table.sort(ids)
  parts[#parts + 1] = table.concat(ids, ",")
  parts[#parts + 1] = tostring(book.size or 0)
  return table.concat(parts, "|")
end

function B.describe(book, custom)
  local names = {}
  for _, e in ipairs(book.ench or {}) do
    local c = B.byId(e.id, custom)
    names[#names + 1] = (c.ru or c.en) .. " " .. tostring(e.lvl or 1)
  end
  local kind = (#(book.ench or {}) <= 1) and "чистая" or "грязная"
  return (book.label or "Чародейская книга") .. " [" .. kind .. "] " .. table.concat(names, ", ")
end

-- разобрать один стек книги в короткую запись без NBT/raw
function B.ingestStack(stack, books, diag)
  if type(stack) ~= "table" then return end
  local raw = stack.raw or stack
  if not (B.isBook(raw) or tostring(stack.name or raw.name) == "minecraft:enchanted_book") then return end
  local p = B.parseStack(raw)
  diag = diag or {}
  if p.hidden then diag.hidden = (diag.hidden or 0) + (tonumber(stack.size or raw.size) or 1)
  else diag.withNbt = (diag.withNbt or 0) + 1 end
  books[#books + 1] = {
    name = stack.name or raw.name, damage = stack.damage or raw.damage,
    label = stack.label or raw.label or "Чародейская книга",
    size = tonumber(stack.size or raw.size) or 0, ench = p.list, hidden = p.hidden, source = p.source,
  }
  diag.total = #books
end

-- items: список из ME:listItems (поле raw больше не хранится на основной сети)
function B.scanItems(items)
  local books, diag = {}, { hidden = 0, withNbt = 0, total = 0 }
  for _, it in ipairs(items or {}) do
    B.ingestStack(it, books, diag)
  end
  return books, diag
end

function B.filterBooks(books, cfgBooks)
  cfgBooks = cfgBooks or {}
  local out = {}
  for _, b in ipairs(books or {}) do
    if not b.hidden then
      local n = #(b.ench or {})
      if B.matchFilter(n, cfgBooks.filter) and B.wanted(b.ench, cfgBooks.selected) then
        out[#out + 1] = b
      end
    end
  end
  return out
end

-- сравнить с прошлым снимком: новые совпадения (по сигнатуре или росту количества)
function B.diffNew(prev, now)
  prev = prev or {}
  local prevMap = {}
  for _, b in ipairs(prev) do prevMap[B.signature(b)] = (prevMap[B.signature(b)] or 0) + (b.size or 0) end
  -- лучше сравнивать по ключу без size
  prevMap = {}
  for _, b in ipairs(prev) do
    local k = B.signature({ name = b.name, damage = b.damage, ench = b.ench, size = 0 })
    prevMap[k] = (prevMap[k] or 0) + (b.size or 0)
  end
  local neu = {}
  local nowMap = {}
  for _, b in ipairs(now or {}) do
    local k = B.signature({ name = b.name, damage = b.damage, ench = b.ench, size = 0 })
    nowMap[k] = (nowMap[k] or 0) + (b.size or 0)
    local old = prevMap[k] or 0
    if (b.size or 0) > 0 and nowMap[k] > old and not b._alerted then
      -- отметим один раз на ключ ниже
    end
  end
  local seen = {}
  for _, b in ipairs(now or {}) do
    local k = B.signature({ name = b.name, damage = b.damage, ench = b.ench, size = 0 })
    if not seen[k] then
      seen[k] = true
      local old = prevMap[k] or 0
      local cur = nowMap[k] or 0
      if cur > old then neu[#neu + 1] = b end
    end
  end
  return neu
end

return B
