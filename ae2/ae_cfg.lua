-- ae_cfg.lua : НАСТРОЙКИ ПО УМОЛЧАНИЮ монитора МЭ-сети (AE2) для OpenComputers.
-- Этот файл не меняется программой. Всё, что ты меняешь касаниями или командами,
-- сохраняется в /home/ae/ae_conf.lua и перекрывает значения отсюда.
-- Установщик и обновление модулей /home/ae/ae_conf.lua никогда не трогают.
return {
  version = 2,
  themeVersion = 2,
  me_address = nil,          -- основная МЭ (nil = найти автоматически)
  fisher_address = nil,      -- МЭ рыболовов (вторая сеть), nil = не подключена
  screen = nil,
  res = { 0, 0 },
  interval = 5,
  chunk = 4,
  count_mode = "filter",
  power_interval = 10,
  fluid_interval = 15,
  scan_interval = 20,        -- список предметов/жидкостей для экранов (сек)
  scan_max_types = 4000,
  stuck_sec = 120,
  calc_sec = 30,
  cpu_long_min = 30,
  trend_window = 300,
  fmt = "dot",               -- 1.000 / 10.000 / 1.250.000 ; space = 1 000 ; plain ; short
  unit = "шт.",
  tz = 3,
  alarm = {
    enabled = true,
    beep = true,
    cooldown = 60,
    redstone_side = nil,
    power_pct = 5,
    power_enabled = true,    -- тревога по энергии; выключи, если методы AE врут
  },
  auto = {
    enabled = true,          -- поддержание уровня (экран «Поддержание»)
    max_jobs = 2,
    reserve_cpu = 1,
    cooldown = 30,
  },
  books = {
    enabled = true,
    interval = 15,
    filter = "any",          -- clean = только 1 чар, dirty = 2+, any = любые
    selected = {},           -- [id зачарования] = true
    custom = {},             -- { { id=, en=, ru= }, ... }
    beep = true,
  },
  robots = {
    enabled = true,
    port = 4720,
    strength = 400,
    timeout = 20,
    click_interval = 0.5,    -- задержка клика/удара по умолчанию, сек (0 = флуд)
  },
  hud = {
    enabled = true,
    pins = {},               -- закреплённые предметы и жидкости для очков
  },
  log = { file = "/home/ae/ae_log.txt", max_kb = 32 },
  theme = {
    bg = 0x1A0A2E, fg = 0xFFFFFF, dim = 0xC8B8E0,
    title_bg = 0x3D1A6E, title_fg = 0xFFFFFF,
    tab_bg = 0x2A1248, tab_fg = 0xE8D8FF, tab_on_bg = 0x7B4BB7, tab_on_fg = 0xFFFFFF,
    ok = 0x33CC33, warn = 0xFFCC00, bad = 0xFF3333, info = 0xD4B8FF, accent = 0xB388FF,
    input_bg = 0x241040, sel = 0x9B6DFF, btn_bg = 0x4A2080, btn_fg = 0xFFFFFF,
    border = 0x8B6BB5, home_bg = 0x2A1248,
  },
  items = {},                -- правила поддержания: { name, damage, label, keep, batch }
  recipes = {},
  pages = nil,
}
