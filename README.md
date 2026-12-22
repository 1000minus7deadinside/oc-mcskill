# oc-mcskill

OpenComputers scripts for McSkill HiTech 1.7.10.

## cleaner — удаление программ и очистка ПК

Интерактивная программа для стационарного компьютера: список пользовательских файлов в `/home`, `/usr/bin`, `/usr/lib`, `/usr/man`, `/usr/misc` (и `/home/bin`, если есть), выборочное удаление и полная очистка. OpenOS и сам `cleaner` защищены.

Нужна интернет-карта. Установка:

```
wget -f https://raw.githubusercontent.com/1000minus7deadinside/oc-mcskill/main/install_cleaner.lua /tmp/i.lua && /tmp/i.lua
```

После установки команда `cleaner` запускается из любого каталога. Выход: кнопка **Выход**, клавиша `Q` или `Ctrl+C`.
