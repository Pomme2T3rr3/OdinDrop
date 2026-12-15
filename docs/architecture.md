# Architecture

## Vue d'ensemble

```
PC Windows                         Console Android
┌──────────────────────┐           ┌───────────────────────┐
│ UI (WPF, v1)         │           │                       │
│  scan + sélection    │           │  curl  ──►  tar -x    │
│  archive tar         │  HTTP     │  (extraction en flux) │
│  serveur python      │ ────────► │                       │
│  adb (repli)         │   adb     │  /sdcard ou microSD   │
└──────────────────────┘           └───────────────────────┘
```

Le PC ne fait que **produire et servir** un flux ; la console écrit les fichiers. Aucun fichier
temporaire de l'archive n'est déposé sur la console en mode HTTP.

## Interface (v1, WPF)

- Fenêtre `WindowStyle=None` + `WindowChrome` (`GlassFrameThickness=-1`, `ResizeBorderThickness=6`),
  barre de titre maison : déplacement par `DragMove`, double-clic pour agrandir, boutons
  réduire/agrandir/fermer.
- `Background="Transparent"` + `DwmExtendFrameIntoClientArea(-1)` : le fond de la fenêtre est le
  backdrop DWM. `DWMWA_SYSTEMBACKDROP_TYPE` : `2` Mica, `3` acrylique, `1` aucun (mode solide).
  `DWMWA_WINDOW_CORNER_PREFERENCE=2` (coins arrondis), `DWMWA_USE_IMMERSIVE_DARK_MODE=1`.
- Les surfaces sont des pinceaux à alpha (80–94 %) pour laisser voir le flou sans sacrifier le
  contraste du texte.
- Ressources **dynamiques** : les pinceaux sont remplacés dans le dictionnaire (`DynamicResource`),
  car WPF gèle les ressources issues de XAML ; les muter lève une exception.

## Thèmes

`app/scripts/odin-ui-settings.json` :

```json
{ "accent": "#BBA8EA", "backdrop": "mica", "protocol": "http", "dest": "/storage/EFDF-69C9/Roms" }
```

- `accent` : couleur principale ; `AccentSoft` est dérivée (assombrie) pour les usages secondaires.
- `backdrop` : `mica` | `acrylic` | `solid`.
- `protocol` : `http` | `adb` | `auto`.
- `dest` : chemin Android.

Le fichier est relu au lancement et réécrit à chaque changement.

## Transfert

`odin-push-rom.ps1` :

1. inventaire du dossier source (fichiers + octets) ;
2. `tar -cf` dans `%TEMP%` (une seule archive) ;
3. `python -m http.server` sur le PC, lié à `0.0.0.0`, URL avec l'IP du PC sur le sous-réseau de
   la console ;
4. côté console : `curl -f -sS --retry 2 <url> | tar -xf - -C <dest>` ;
5. vérification du nombre de fichiers ; nettoyage.

Repli `adb push` si Python, le réseau direct ou `curl` manquent. `-SkipExisting` évite de refaire un
jeu déjà présent.

## Benchmark

`odin-bench.ps1` mesure trois choses, puis conclut :

1. **débit HTTP** : fichier aléatoire de N Mo tiré par `curl` vers `/data/local/tmp` ;
2. **création de fichiers** : archive de N petits fichiers extraite sur la microSD, puis sur
   `/sdcard` ;
3. **recommandation** : si l'interne est > 1,6× plus rapide, conseiller `/sdcard/Roms`.

Tout est supprimé à la fin (aucun fichier laissé sur la console).

## Pourquoi Rust (v2)

PowerShell suffit au transfert, mais pas au scan de 100 000 fichiers ni à une UI GPU fluide. Le cœur
Rust isole les protocoles et le benchmark dans une bibliothèque testable, réutilisable par le CLI et
la GUI (`egui`/`wgpu`). Le GPU sert au **rendu**, pas à la compression : le goulot est l'écriture sur
la console, pas le CPU du PC.
