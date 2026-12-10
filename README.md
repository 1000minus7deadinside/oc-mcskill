# oc-mcskill

Программы **OpenComputers** для **McSkill HiTech 1.7.10** (обычный HiTech, не Classic). Шесть отдельных проектов: цветы, пчёлы, монитор МЭ-сети, робот для семян IC2, ПК-шоп на варпе и пульт роботов IC2 на ПК.

Репозиторий публичный специально для игры: OpenComputers умеет скачивать только открытые raw-ссылки. Паролей и личных данных здесь нет, только код и гайды.

**Нужна интернет-карта** (Internet Card) в компьютере или роботе. На сервере в конфиге OpenComputers должен быть разрешён HTTP/HTTPS.

В игре код ещё не обкатывался: сначала запускай тест проекта (`botany_test`, `gendustry_test`, `ae_test`, `ic2crops_test` или `shop_test`) и присылай вывод, если что-то пойдёт не так.

---

## 1. Цветы (Binnie Botany) — роботы R1, R2, R3

Ставь **на каждом роботе отдельно**. Установщик спросит номер роли:

- **R1** — вывод цветов на равнинах (`breeder` + `breeder_cfg.lua`)
- **R2** — тёплые виды (Penstemon, Petunia, Camellia): тот же `breeder`, но `breeder_cfg_warm.lua` сохраняется как `/home/botany/breeder_cfg.lua`
- **R3** — размножение (`multiplier` + `multiplier_cfg.lua`)

В терминале робота:

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_botany.lua /tmp/i.lua && /tmp/i.lua
```

Файлы ставятся в `/home/botany/`. Если какие-то файлы уже есть, установщик спросит, перезаписывать ли их. Автозапуск в `/home/.shrc` — по желанию.

Дальше:

```
cd /home/botany
botany_test
```

Робот должен стоять на заряднике базы, лицом на восток. Затем:

- R1 / R2: `breeder home`, потом `run breeder`
- R3: `multiplier home`, потом `run multiplier`

Подробности — в [botany/README.md](botany/README.md) и гайдах в [botany/guides/](botany/guides/).

---

## 2. Пчёлы (Gendustry) — стационарный ПК

Не для робота, только для ПК. В терминале компьютера:

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_gendustry.lua /tmp/i.lua && /tmp/i.lua
```

Файлы ставятся в `/home/gd/`. Если уже есть `gd_cfg.lua` (адреса транспозеров и стороны), установщик спросит, перезаписывать ли его. Если ответить `n`, твой файл останется, а новый образец сохранится как `gd_cfg.new.lua`.

Дальше:

```
cd /home/gd
gendustry_test
edit gd_cfg.lua
run
```

Автозапуск лучше включать только после теста и заполнения адресов. Остановка: клавиша Q.

Подробности — в [gendustry/README.md](gendustry/README.md) и гайдах в [gendustry/guides/](gendustry/guides/).

---

## 3. Монитор МЭ (AE2) — стационарный ПК

Не для робота, только для ПК. Адаптер ставь вплотную к МЭ-контроллеру или к полному блоку ME Interface (тонкая панель не подойдёт).

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ae2.lua /tmp/i.lua && /tmp/i.lua
```

Файлы ставятся в `/home/ae/`. Пользовательский файл `/home/ae/ae_conf.lua` установщик **никогда не перезаписывает**. **Обновление** — та же команда `wget`. Команды `ae` и `ae_test` прописываются в `/home/bin`. Автозапуск — по желанию, лучше после теста.

Дальше:

```
ae_test
ae
```

**Очки OpenPeripheral (необязательно):** HUD с крафтами, зависшими крафтами красным, счётчиками и мигающей тревогой, команды из чата `$$`. Нужны Terminal Glasses Bridge у Адаптера и очки (ПКМ по мосту для привязки). Команда `hud status`, раздел 14 гайда. `ae_test` печатает полный список методов МЭ (и `me dump` → `/home/ae/ae_methods.txt`).

Подробности — в [ae2/README.md](ae2/README.md) и гайде [ae2/guides/GUIDE.md](ae2/guides/GUIDE.md).

---

## 4. Семена IC2 (любая культура из меню: резиновый тростник, хмель, кофе, металлы…) — робот

Только для **робота** (Контроллер инвентаря + Геоанализатор в слотах улучшений, лучше корпус Tier 3). В терминале робота:

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops.lua /tmp/i.lua && /tmp/i.lua
```

Файлы ставятся в `/home/crops/`. Свои настройки `/home/crops/crops_cfg.lua` установщик без спроса не перезаписывает. Команды `crops`, `ic2crops_test`, `crop_probe` прописываются в `/home/bin`. Автозапуск (`run.lua`, продолжает работу после рестарта сервера) — по желанию.

Дальше (робот над Зарядным устройством, лицом к полю):

```
ic2crops_test
crops
```

`crops` показывает меню: набери номер культуры. Робот засаживает всё поле, качает семечко до Gr 23 / Ga 31 / Re 0–1, снимает поле и пишет «СЕМЕЧКО ГОТОВО» (лучший мешок — в роботе, 2 запасных — в «Готовые семена»). Режим (полный / резервный / полуавтомат) робот определяет сам. Остановка: клавиша Q. Подробности — в [ic2crops/README.md](ic2crops/README.md) и гайде [ic2crops/guides/GUIDE.md](ic2crops/guides/GUIDE.md).

**Два робота на одном поле** (отдельная версия, старая не меняется): робот 1 «СЕМЕНА» + робот 2 «ПОМОЩНИК» (палки, Weed-EX, сорняки). Установка: `/tmp/i.lua seed` и `/tmp/i.lua weed` после `wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops_duo.lua /tmp/i.lua`. Схема и что куда ставить — [ic2crops_duo/guides/GUIDE.md](ic2crops_duo/guides/GUIDE.md).

**Робот MAX: гены 31 / 31 / 1 на поле 3×3** (отдельная версия): берёт любые 1–5 семян выбранной культуры и сам выводит до Gr 31 / Ga 31 / Re 0–1. Установка: `wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_ic2crops_max.lua /tmp/i.lua && /tmp/i.lua`, потом `max sethome`, `max test`, `max`. Схема — [ic2crops_max/guides/GUIDE.md](ic2crops_max/guides/GUIDE.md).

---

## 5. ПК-шоп на варпе (PIM + МЭ) — стационарный ПК

Версия **1.4.0**. Магазин с постоянными балансами (главный ПК — сервер 3 уровня в стойке, кассы — обычные системные блоки): внесение и вывод предмета «Деньги», продажа из МЭ с поиском и сортировкой, скупка (на баланс или бартер), несколько касс, админ-ПК и лог-ПК по проводной сети через Ретранслятор, HUD на очках, заставка на кассе, защита от обмана. Нужны PIM (OpenPeripheral), МЭ-интерфейс (полный блок) под ним, 2 адаптера, МФУ, экран 2–3 уровня, клавиатура на кассе.

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_shop.lua /tmp/i.lua && /tmp/i.lua
```

Файлы ставятся в `/home/shop/`. Данные (`shop.cfg`, `bank.db`, `local.cfg`, журналы) установщик **никогда не трогает**. Дальше:

```
shop_test
shop
```

Первый запуск — мастер настройки касаниями (кто коснётся первым, тот владелец). В мастере нет таймеров: код сети набирается спокойно и подтверждается кнопкой **ПОДТВЕРДИТЬ**, при ошибке есть **ПОВТОРИТЬ** / **ВЫЙТИ**. Аварийное меню владельца — правый верхний угол экрана. Перенастройка: `shop setup`. Подробности — в гайде [shop/guides/GUIDE.md](shop/guides/GUIDE.md).

---

## 6. Пульт роботов IC2 на ПК (crops_net) — ПК + роботы по беспроводной сети

Управление роботами-кропами (MAX 3×3 и 9×9) с ПК касаниями: запуск культуры, стоп (после обхода или сразу), статус, поле с генами, полный журнал, советы. Программы роботов не меняются. Паролей нет: кто первым коснётся экрана ПК — владелец. Нужны беспроводные сетевые карты в ПК и в каждом роботе, экран и видеокарта 2–3 уровня на ПК.

Одна команда и на ПК, и на роботе (установщик сам поймёт, где он):

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_crops_net.lua /tmp/i.lua && /tmp/i.lua
```

Потом на роботе `crops` (спросит имя), на ПК `crops`. Подробности — [crops_net/README.md](crops_net/README.md).

---

## Обновление

Запусти ту же команду установщика ещё раз. На вопрос о перезаписи ответь `y`. Для пчёл на вопрос про `gd_cfg.lua` ответь `n`, если адреса уже настроены. Файл `ae_conf.lua` монитора МЭ не трогается, `crops_cfg.lua` робота IC2 — только если сам согласишься.

Другой вариант той же установки (файл останется в текущей папке):

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_botany.lua
install_botany
```

То же для `install_gendustry.lua`, `install_ae2.lua`, `install_ic2crops.lua` и `install_shop.lua`.

---

## Структура репозитория

```
install_botany.lua       — установщик цветов (роботы R1/R2/R3)
install_gendustry.lua    — установщик пчёл (ПК)
install_ae2.lua          — установщик монитора МЭ (ПК)
install_ic2crops.lua     — установщик робота для семян IC2
install_ic2crops_duo.lua — установщик ДВУХ роботов для семян IC2 (СЕМЕНА + ПОМОЩНИК)
install_ic2crops_max.lua — установщик робота MAX (поле 3×3, гены 31/31/1)
install_shop.lua         — установщик ПК-шопа (ПК)
install_crops_net.lua    — установщик пульта роботов IC2 (ПК и роботы)
botany/                  — Lua и гайды по цветам
gendustry/               — Lua и гайды по пчёлам
ae2/                     — Lua и гайд по монитору МЭ
ic2crops/                — Lua и гайд по роботу для семян IC2
ic2crops_duo/            — два робота на одном поле IC2 (отдельная версия, гайд со схемой)
ic2crops_max/            — робот MAX: 3×3, вывод генов до 31/31/1 (гайд со схемой)
shop/                    — Lua и гайд по ПК-шопу
crops_net/               — пульт роботов IC2: программа ПК и пульт робота (беспроводная сеть)
```

Схемы в формате PNG и PDF в этот репозиторий не клались (большие двоичные файлы). Они уже выдавались отдельными архивами; текстовые гайды здесь есть полностью.

---

## Синтаксис wget в OpenOS

`wget [-f] <url> [путь]`

Ключ `-f` перезаписывает файл, если он уже есть. Если путь не указать, файл сохранится в текущую папку под именем из ссылки.
