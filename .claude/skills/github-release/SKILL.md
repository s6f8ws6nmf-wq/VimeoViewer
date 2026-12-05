---
name: github-release
description: Nahratie zmien na GitHub a vydanie novej verzie aplikácie (Vimeo Viewer a podobné projekty) – zvýšenie verzie, commit, push, čakanie na GitHub Actions build (Mac DMG + Windows EXE), oprava/zopakovanie zlyhaného buildu a overenie releasu. Použi, keď používateľ povie „nahraj na GitHub“, „vydaj“, „pushni“, „urob release“ alebo keď je hotová zmena v aplikácii.
---

# Nahrávanie na GitHub a vydanie verzie

## Bezpečnosť
- Nikdy nežiadaj ani neprijímaj GitHub heslo/token v chate. Prístup ide cez `gh` a git proxy prostredia;
  ak push zlyhá na oprávnení, prečítaj dokumentáciu prostredia (`read_documentation` → `github.access`).
- Necommituj tajomstvá (.env, kľúče). Repozitár Vimeo Viewer je **verejný**.
- Pull request vytváraj iba na výslovnú žiadosť.

## Ako funguje vydanie (Vimeo Viewer)
- Verzia = `CFBundleShortVersionString` v `Info.plist` (+ `CFBundleVersion` = číslo buildu o 1 vyššie).
- Push na `main` spustí `.github/workflows/build-dmg.yml`: Mac (macos-15-intel) vyrobí `VimeoViewer.dmg`,
  Windows vyrobí `VimeoViewer-Setup.exe` (verziu preberie z Info.plist) a oba nahrajú do releasu `v<verzia>`.
- Aplikácie sa aktualizujú samé podľa `releases/latest` – nová verzia musí byť číselne vyššia
  (porovnáva sa po častiach, 5.10 > 5.9; čistejšie je však 6.0).
- Ikony a iné ignorované súbory pridaj cez `git add -f`.

## Postup
1. Over zmeny (`git status`, build/test ak sa dá).
2. Spusti skript – zvýši verziu, commitne, pushne, počká na build a overí release:
   ```bash
   COMMIT_TRAILER="<atribúcia z inštrukcií session>" bash .claude/skills/github-release/scripts/release.sh "6.1: popis zmeny" --bump
   ```
   - `--version 7.0` nastaví konkrétnu verziu, bez `--bump/--version` sa iba commitne a pushne.
   - `--no-wait` nečaká na build. Skript beží dlho (~5–10 min) → daj Bash timeout 600000.
3. Ak build zlyhá: skript vypíše chyby z logu. Prechodné chyby (sťahovanie, status 5xx/618, sieť)
   raz sám zopakuje. Chyby kompilácie oprav v kóde a spusti skript znova (bez ďalšieho `--bump`).
4. `gh release view` môže byť blokované (GraphQL) – používaj REST: `gh api repos/OWNER/REPO/releases/latest`.
5. Používateľovi napíš po slovensky, čo je nové, a daj priame odkazy:
   - Mac: `https://github.com/OWNER/REPO/releases/latest/download/VimeoViewer.dmg`
   - Windows: `https://github.com/OWNER/REPO/releases/latest/download/VimeoViewer-Setup.exe`
