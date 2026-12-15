# app — OdinDrop v1 (Windows)

Interface et scripts prêts à l'emploi. Aucune compilation.

## Prérequis

| Outil | Rôle | Emplacement attendu |
|---|---|---|
| Windows 10/11 + PowerShell 5.1 | exécution | — |
| Python 3 | serveur HTTP (`python -m http.server`) | dans le `PATH` |
| `adb` | détection console, repli `adb push` | `app\.tools\platform-tools\adb.exe` |
| `tar`, `curl` | archive côté PC | fournis avec Windows 10+ |
| Console Android | `curl` + `tar` | toybox, déjà présent |

Télécharger platform-tools : <https://developer.android.com/tools/releases/platform-tools> puis
décompresser dans `app\.tools\` (dossier ignoré par git).

## Lancement

```
app\OdinRomManager.cmd
```

ou, pour la console :

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File app\scripts\odin-rom-manager.ps1 -ListOnly
```

## Réglages

`app\scripts\odin-ui-settings.json` (créé au premier lancement) :

```json
{ "accent": "#BBA8EA", "backdrop": "mica", "protocol": "http", "dest": "/storage/EFDF-69C9/Roms" }
```

- `backdrop` : `mica` (défaut), `acrylic`, `solid`.
- `protocol` : `http`, `adb`, `auto`.
- `dest` : `/sdcard/Roms` est ~3× plus rapide sur les jeux à milliers de fichiers.

Dossiers scannés : `app\scripts\rom-roots.txt` (un chemin par ligne), modifiable depuis l'interface.

## Scripts

| Script | Rôle |
|---|---|
| `odin-rom-manager.ps1` | interface WPF (bibliothèque + paramètres + benchmark) |
| `odin-push-rom.ps1` | transfert d'un jeu (HTTP par défaut, repli adb) |
| `odin-bench.ps1` | benchmark réseau + création de fichiers |
| `odin-adb-wifi.ps1` | reconnexion ADB sans fil (mDNS) |

Options utiles de `odin-push-rom.ps1` : `-Dest`, `-Method http|adb`, `-SkipExisting`, `-Compress`.
