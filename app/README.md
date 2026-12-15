# app — OdinDrop v1 (Windows)

Interface WPF + scripts prêts à l'emploi. La release fournit `OdinDrop.exe` (un seul fichier,
self-contained : pas besoin d'installer .NET ni Python pour lancer l'interface).

## Ce que fait `OdinDrop.exe`

1. extrait les scripts embarqués vers `%LOCALAPPDATA%\OdinDrop\app\scripts` (re-extraction si
   empreinte différente) ;
2. lance `powershell.exe` (Windows PowerShell 5.1, fourni avec Windows) sur `odin-rom-manager.ps1` ;
3. la bibliothèque, les réglages (`odin-ui-settings.json`) et les dossiers surveillés
   (`rom-roots.txt`) vivent dans ce dossier utilisateur.

## Prérequis

| Outil | Rôle | Fourni où |
|---|---|---|
| Windows 10/11 + PowerShell 5.1 | exécution | — |
| `adb` | détection console, repli `adb push` | `.tools\platform-tools\adb.exe` (inclus dans la release) |
| Python 3 | serveur HTTP (`python -m http.server`) | dans le `PATH` (ou option adb) |
| `tar`, `curl` | archive côté PC | fournis avec Windows 10+ |
| Console Android | `curl` + `tar` | toybox, déjà présent |

Sans `.exe` (depuis les sources) : `app\OdinRomManager.cmd`, ou en ligne de commande
`powershell -NoProfile -ExecutionPolicy Bypass -File app\scripts\odin-rom-manager.ps1 -ListOnly`.

## Réglages

`odin-ui-settings.json` (créé au premier lancement) :

```json
{ "accent": "#BBA8EA", "backdrop": "acrylic", "opacity": "72", "protocol": "http", "dest": "/storage/EFDF-69C9/Roms" }
```

- `backdrop` : `acrylic` (défaut), `mica`, `solid` ; `opacity` : 20–100 % (opacité des panneaux).
- `protocol` : `http`, `adb`, `auto`.
- `dest` : `/sdcard/Roms` est ~3× plus rapide sur les jeux à milliers de fichiers.

## Scripts

| Script | Rôle |
|---|---|
| `odin-rom-manager.ps1` | interface WPF (bibliothèque + paramètres + benchmark) |
| `odin-push-rom.ps1` | transfert d'un jeu (HTTP par défaut, repli adb) |
| `odin-bench.ps1` | benchmark réseau + création de fichiers |
| `odin-adb-wifi.ps1` | reconnexion ADB sans fil (mDNS) |

Options utiles de `odin-push-rom.ps1` : `-Dest`, `-Method http|adb`, `-SkipExisting`, `-Compress`.
