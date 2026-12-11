#!/usr/bin/env python3
"""ic2farm: собрать manifest.txt (для установщика и обновления по кнопке на ПК).
Запуск из корня репозитория:  python3 ic2farm/tools/make_manifest.py 1.0.1
Строки: «путь размер adler32 роли». Роли: p — ПК, r — робот, b — boot.lua (только установщик).
ПК ставит все файлы (кроме b ставит и роботные — чтобы раздавать их роботам по сети)."""
import os, sys, zlib
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
ROLES = {
    "boot.lua": "b",
    "farm_update.lua": "pr", "farm_net.lua": "pr", "crops_data.lua": "pr", "auto_plan.lua": "pr",
    "farm_err.lua": "pr",
    "farm_robot.lua": "r", "farm_check.lua": "r", "farm_shell.lua": "r", "farm_test.lua": "r",
    "max/max.lua": "r", "max/max_lib.lua": "r", "auto/auto.lua": "r", "auto/auto_lib.lua": "r",
    "farm_pc.lua": "p", "farm_core.lua": "p", "farm_ui.lua": "p", "farm_tips.lua": "p", "farm_field.lua": "p",
}
def main():
    v = sys.argv[1] if len(sys.argv) > 1 else "1.0.0"
    out = ["version " + v]
    for p, r in ROLES.items():
        d = open(os.path.join(ROOT, p), "rb").read()
        assert b"\r" not in d, p + ": CRLF"
        out.append("%s %d %d %s" % (p, len(d), zlib.adler32(d) & 0xffffffff, r))
    open(os.path.join(ROOT, "manifest.txt"), "w", newline="\n").write("\n".join(out) + "\n")
    print("\n".join(out))
if __name__ == "__main__":
    main()
