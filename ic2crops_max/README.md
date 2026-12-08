# ic2crops_max — робот «MAX»: гены 31 / 31 / 1 на поле 3×3

Отдельная версия для OpenComputers (MC 1.7.10, McSkill HiTech, IC2 Experimental). `ic2crops` и `ic2crops_duo` не трогает.

- Берёт **любые** семена выбранной культуры (1–5 шт., гены любые) и выводит до **Gr 31 / Ga 31 / Re 0–1**.
- Заканчивает только на 31/31/0–1 и кладёт 2 мешка в «Готовые».
- Поле 3×3: 5 родителей (углы + центр), 4 клетки скрещивания. Круг 7–9 секунд.
- Продолжает после перезапуска, крупно пишет, чего не хватает.

Установка (на роботе, нужна интернет-карта):

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops_max.lua /tmp/i.lua && /tmp/i.lua
```

Потом: `max sethome`, `max test`, `max`.

Схема площадки, что вставить в робота и что положить в сундуки — в гайде: [guides/GUIDE.md](guides/GUIDE.md).

Файлы: `max.lua` (программа), `max_lib.lua` (библиотека), `crops_data.lua` (культуры), `max_cfg.lua` (настройки), `run.lua` (автозапуск), `setup.lua`.
