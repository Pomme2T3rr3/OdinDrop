# OdinDrop

**Gestionnaire de fichiers et transfert de ROMs pour consoles portables Android** (AYN Odin 2
Portal, Retroid, Odin, etc.). Envoie des jeux depuis un PC vers la console, et **récupère les
fichiers depuis Android** avec une interface pilotable à la manette.

![Bibliothèque](docs/screenshots/library.png)

![Android, interface manette](docs/screenshots/android.png)

OdinDrop n'envoie pas les ROMs fichier par fichier : il fabrique **une archive `tar`** et l'extrait
en flux. Résultat mesuré : **60 Mo/s** sur Wi-Fi 5 GHz, contre 26 Mo/s avec `adb push`.

## Téléchargements (bêta)

Dernière bêta : onglet **Releases** du dépôt.

| Plateforme | Fichier | Installation |
|---|---|---|
| Windows 10/11 | `OdinDrop-windows-x64.zip` | dézipper, lancer `OdinDrop.exe` (adb inclus) |
| Linux | `OdinDrop-linux.tar.gz` | `tar xzf`, `./install.sh`, puis `odindrop` |
| macOS | `OdinDrop-macos.tar.gz` | `tar xzf`, `./install.sh` (crée `OdinDrop.app` dans `~/Applications`), puis `odindrop` |
| Android 8+ | `OdinDrop-android-debug.apk` | `adb install -r ...` ou copier sur la console |

## Ce que fait chaque brique

### PC — Windows (WPF, `.exe` portable)

- Fenêtre sans barre système, fond **acrylique / Mica / solide**, **curseur d'opacité** (20–100 %),
  6 accents, page Paramètres, réglages persistés.
- Bibliothèque **cochable** (dossiers `romfs/exefs`, `.nsp`, `.xci`, `.iso`…), chips « déjà présent »,
  taille et nombre de fichiers.
- **Dossiers surveillés** : ajout, retrait (×), liste persistante (`rom-roots.txt`).
- Protocole **HTTP** (60 Mo/s, défaut), **adb push** (26 Mo/s) ou automatique ; destination
  microSD ou stockage interne ; **benchmark intégré**.

### PC — Linux / macOS (outils shell)

Pas d'interface graphique native ici : `odindrop` en ligne de commande fait la même chose avec
`adb`, `tar` et `python3` :

```sh
odindrop list                         # jeux présents sur la console + appareil connecté
odindrop push "Zelda BOTW" --dest /sdcard/Roms
odindrop bench                        # 600 petits fichiers, SD vs interne
```

### Android — interface manette (recevoir et récupérer)

L'écran est en deux colonnes : sidebar d'état (serveur, stockage, sources) et cartes focusables au centre.
Trois sources : **Mes jeux** (stockage local), un **serveur distant** (192.168.0.188:8787 par défaut) et
la **récupération** : A sur un jeu distant, L1/R1 pour changer de source, START pour arrêter/démarrer
le serveur, B pour revenir.

### Android — réception pilotée à la manette

L'app Android **reçoit** les archives : elle démarre un serveur HTTP (port 8787) et extrait le flux
`tar` directement dans `/sdcard/Roms` (ou la microSD). Elle est pensée pour être lancée sur la
console elle-même :

- navigation **D-pad / stick / A / B**, onglets **L1 / R1** (Réception / Jeux), **Start** =
  démarrer/arrêter le serveur ;
- écran Réception : adresse à taper sur le PC, journal des transferts en direct ;
- écran Jeux : liste des jeux présents avec nombre de fichiers et taille, espace libre ;
- page web intégrée (`http://<ip-console>:8787/`) : formulaire d'envoi depuis n'importe quel
  navigateur du réseau (bureau, tablette, autre console).

Côté PC ou Mac, l'envoi se fait en une ligne :

```sh
curl -f --data-binary @jeu.tar http://192.168.0.188:8787/upload/jeu.tar
# ou sans archive préalable
tar -cf - "Zelda BOTW" | curl --data-binary @- http://192.168.0.188:8787/upload/Zelda.tar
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
- [Protocoles](docs/protocols.md) — HTTP, adb, tunnel USB, pare-feu, serveur Android

## Licence

MIT — voir [LICENSE](LICENSE).
