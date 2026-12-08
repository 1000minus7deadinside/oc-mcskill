# IC2-кропы ВДВОЁМ: два робота на одном поле 9×9 (версия duo 1.0)

Отдельная версия. Старая `ic2crops` не изменена.

* **Робот 1 «СЕМЕНА»** — та же схема и сундуки, что у старого робота; сажает, собирает, выбирает семена.
* **Робот 2 «ПОМОЩНИК»** — с другой стороны поля, летает на 1 блок выше. Спускается только поставить двойную палку, брызнуть Weed-EX, убрать сорняк.

Установка (на каждом роботе, нужна Интернет-карта):

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops_duo.lua /tmp/i.lua && /tmp/i.lua seed
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops_duo.lua /tmp/i.lua && /tmp/i.lua weed
```

Первая строка — для робота 1, вторая — для помощника. Потом на каждом: `duo sethome` → `duo test` → `duo`.

Схема, детали, сундуки, шаги: **[guides/GUIDE.md](guides/GUIDE.md)** (картинки `guides/scheme.png`, `guides/side.png`).

| Файл | Что это |
|---|---|
| `duo.lua` | запуск по роли (`duo ...`) |
| `seed.lua` | робот 1 «СЕМЕНА» |
| `weed.lua` | робот 2 «ПОМОЩНИК» |
| `duo_lib.lua` | движение, объезд, связь, экран |
| `crops_data.lua` | справочник культур |
| `duo_cfg.lua` | настройки (одинаковые на обоих) |
| `run.lua`, `setup.lua` | автозапуск, команды |
