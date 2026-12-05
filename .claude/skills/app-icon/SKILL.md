---
name: app-icon
description: Generovanie ikon aplikácií v jednotnom štýle Nunez NFE (Timecode Logger, Rundown Companion, Vimeo Viewer) – farebná zaoblená dlaždica, biela karta so symbolom, pod ňou biela čiara a biely nápis. Použi, keď používateľ chce novú ikonu, úpravu ikony, inú farbu symbolu alebo ikonu pre ďalšiu aplikáciu v tomto štýle (PNG, macOS .icns, Windows .ico).
---

# Ikony v štýle Nunez NFE

Všetky ikony zdieľajú rovnaké proporcie (namerané z Timecode Logger, 1024 px):

| prvok | súradnice (1024 px) | poznámka |
|---|---|---|
| dlaždica | 100–923, polomer 186 | diagonálny gradient svetlá → tmavá, jemný tieň |
| biela karta | 213,295 – 810,605, polomer 46 | plne biela, mäkký tieň; symbol je **celý vo vnútri** |
| 1. riadok | 213,660 – 810,715 | **plná biela** čiara cez celú šírku karty (nie priesvitná) |
| 2. riadok | 213,745 – 629,800 | biely text (napr. NUNEZ NFE), alebo kratšia priesvitná čiara |

Pravidlá podľa spätnej väzby používateľa:
- Symbol nikdy nepresahuje kartu a má výraznú farbu (napr. oranžová ako bodka v Rundown Companion).
- Prvá čiara pod kartou je vždy plne biela, rovnako ako v Timecode Loggeri.
- NUNEZ NFE: „NUNEZ“ tučne s **zrkadlovým prvým N**, „NFE“ tenko, biele, zarovnané vľavo s kartou.
- Nikdy nerob ikonu menšiu, tmavšiu ani „zašpinenú“ – čisté plochy, jemné tiene.

## Postup

1. Vygeneruj ikonu skriptom (potrebuje Python 3 + Pillow):
   ```bash
   python3 .claude/skills/app-icon/scripts/make_icon.py --symbol vimeo-v --color '#FFA014' '#FF6800' --text 'NUNEZ NFE' --mirror-first --dot '#FF483E' --out /tmp/icon
   ```
   - `--symbol`: `vimeo-v`, `text:10:00` (text v karte) alebo `image:cesta.png` (vlastný symbol, použije sa priehľadnosť).
   - `--tile`: gradient dlaždice, napr. modrá `'#6EE0FF' '#0C80CE'`, zelená (TC Logger) `'#7FE8C0' '#14B4A8'`.
   - `--color`: gradient symbolu. `--dot '#FF483E'`: červená bodka v pravom hornom rohu karty (ako TC Logger) – štandard pre všetky ikony.
   - `--text ''`: druhý riadok bude priesvitná čiara namiesto textu.
   - `--compare ref.png`: preview.png ukáže referenčnú ikonu vedľa novej.
2. Pozri si `preview.png` (Read) a skontroluj proporcie oproti referencii.
3. Pošli náhľad používateľovi (SendUserFile) ešte pred vydaním, ak ide o väčšiu zmenu.
4. Nasadenie vo Vimeo Viewer: `icon_1024.png` → `Tools/icon_1024.png` (build.sh z neho robí AppIconV2.icns),
   rovnaký súbor → `windows/build/icon.png`, `icon.ico` → `windows/build/icon.ico`; súbory pridaj cez `git add -f`,
   zvýš verziu v `Info.plist` a vydaj release.
