# oc-mcskill

Программы **OpenComputers** для **McSkill HiTech 1.7.10** (обычный HiTech, не Classic). Три отдельных проекта: цветы, пчёлы и монитор МЭ-сети.

Репозиторий публичный специально для игры: OpenComputers умеет скачивать только открытые raw-ссылки. Паролей и личных данных здесь нет, только код и гайды.

**Нужна интернет-карта** (Internet Card) в компьютере или роботе. На сервере в конфиге OpenComputers должен быть разрешён HTTP/HTTPS.

В игре код ещё не обкатывался: сначала запускай тест проекта (`botany_test`, `gendustry_test` или `ae_test`) и присылай вывод, если что-то пойдёт не так.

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

Файлы ставятся в `/home/ae/`. Пользовательский файл `/home/ae/ae_conf.lua` установщик **никогда не перезаписывает**. Команды `ae` и `ae_test` прописываются в `/home/bin`. Автозапуск — по желанию, лучше после теста.

Дальше:

```
ae_test
ae
```

Подробности — в [ae2/README.md](ae2/README.md) и гайде [ae2/guides/GUIDE.md](ae2/guides/GUIDE.md).

---

## Обновление

Запусти ту же команду установщика ещё раз. На вопрос о перезаписи ответь `y`. Для пчёл на вопрос про `gd_cfg.lua` ответь `n`, если адреса уже настроены. Файл `ae_conf.lua` монитора МЭ не трогается.

Другой вариант той же установки (файл останется в текущей папке):

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_botany.lua
install_botany
```

То же для `install_gendustry.lua` и `install_ae2.lua`.

---

## Структура репозитория

```
install_botany.lua       — установщик цветов (роботы R1/R2/R3)
install_gendustry.lua    — установщик пчёл (ПК)
install_ae2.lua          — установщик монитора МЭ (ПК)
botany/                  — Lua и гайды по цветам
gendustry/               — Lua и гайды по пчёлам
ae2/                     — Lua и гайд по монитору МЭ
```

Схемы в формате PNG и PDF в этот репозиторий не клались (большие двоичные файлы). Они уже выдавались отдельными архивами; текстовые гайды здесь есть полностью.

---

## Синтаксис wget в OpenOS

`wget [-f] <url> [путь]`

Ключ `-f` перезаписывает файл, если он уже есть. Если путь не указать, файл сохранится в текущую папку под именем из ссылки.
