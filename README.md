# OdinDrop

**Gestionnaire de fichiers et transfert de ROMs pour consoles portables Android** (AYN Odin 2
Portal, Retroid, Odin, etc.). Interface Windows, console côté Android, transfert en Wi-Fi ou USB.

![Bibliothèque](docs/screenshots/library.png)

OdinDrop n'envoie pas les ROMs fichier par fichier : il fabrique **une archive `tar`**, la sert en
HTTP, et la console la **tire et l'extrait à la volée** (`curl | tar`). Résultat mesuré : **60 Mo/s**
sur Wi-Fi 5 GHz, contre 26 Mo/s avec `adb push`.

## Aujourd'hui (v1)

- Fenêtre WPF sans barre de titre système, fond **Mica / acrylique / solide**, 6 couleurs d'accent.
- Bibliothèque de jeux **cochables** (dossiers `romfs/exefs`, `.nsp`, `.xci`, `.iso`…), avec
  « déjà présent sur la console », taille et nombre de fichiers.
- Page **Paramètres** : apparence, protocole (HTTP / adb push / automatique), destination
  (microSD ou stockage interne), **benchmark intégré**.
- Le benchmark mesure le débit réseau et la vitesse de création de petits fichiers sur la carte et
  sur le stockage interne, puis recommande la meilleure destination.

![Paramètres](docs/screenshots/settings.png)

## Démarrage rapide

Prérequis : Windows 10/11, PowerShell, Python (pour le serveur HTTP), `adb` et `tar`.

1. Copier `platform-tools` dans `app\.tools\platform-tools\` (adb n'est pas versionné ici).
2. Activer le débogage USB sur la console, puis brancher ou connecter en Wi-Fi :
   ```powershell
   .\app\.tools\platform-tools\adb.exe connect 192.168.0.188:5555
   ```
3. Double-cliquer sur `app\OdinRomManager.cmd`.
4. Cocher les jeux, choisir la destination, cliquer **Transférer la sélection**.

En ligne de commande :

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File app\scripts\odin-push-rom.ps1 -Path "E:\Extracted ROMs\Zelda BOTW"
powershell -NoProfile -ExecutionPolicy Bypass -File app\scripts\odin-bench.ps1
```

## Chiffres

| Chemin | Débit |
|---|---|
| HTTP console ← PC (Wi-Fi 5 GHz) | **60–64 Mo/s** |
| `adb push` | 26–27 Mo/s |
| Extraction en flux → microSD (exFAT) | 48–55 fichiers/s |
| Extraction en flux → stockage interne | 140–208 fichiers/s |

Le réseau n'est plus le goulot : c'est la **création de fichiers** sur la console. D'où le choix
« Interne » pour les jeux à dizaines de milliers de petits fichiers.

## Feuille de route

Voir [ROADMAP.md](ROADMAP.md) : cœur Rust (transfers, scan), interface GPU (egui/wgpu), agent
Android d'extraction parallèle, reprise et vérification.

## Documentation

- [Architecture](docs/architecture.md) — UI, thèmes, protocoles, choix techniques
- [Benchmarks](docs/benchmarks.md) — mesures et protocole
- [Protocoles](docs/protocols.md) — HTTP, adb, tunnel USB, pare-feu

## Licence

MIT — voir [LICENSE](LICENSE).
