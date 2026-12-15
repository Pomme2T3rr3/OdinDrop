# OdinDrop — Android (réception + interface manette)

Application Android (Kotlin, **aucune dépendance externe** : que le SDK Android) qui sert de
**récepteur** : elle démarre un serveur HTTP sur le port 8787, reçoit des archives `tar` en flux
et les extrait dans `/sdcard/Roms` (ou la microSD). Elle peut aussi se connecter à un autre
serveur OdinDrop pour parcourir ses jeux.

## Écran

L'interface est en deux colonnes, pensée pour être lue à la manette sur l'écran de la console :

- **Barre de titre** : l'écran courant, le chemin courant, un badge d'état (connexion, serveur).
- **Sidebar** : état du serveur (`Serveur actif` / `Serveur arrêté`), adresse `http://<ip>:8787/upload/jeu.tar`,
  stockage disponible, liste des **sources** (`Mes jeux`, `192.168.0.188`), aide manette.
- **Panneau central** : cartes focusables (nom, type, nombre de fichiers, taille, badge à droite).

### Commandes manette

| Bouton | Action |
|---|---|
| D-pad haut / bas (ou stick) | déplacer le focus dans la liste |
| A (ou DPAD_CENTER) | confirmer (affiche le détail du jeu en bas de l'écran) |
| B | revenir à « Mes jeux » depuis une source distante, sinon quitter |
| L1 / L2 | source précédente |
| R1 / R2 | source suivante |
| START | démarrer / arrêter le serveur HTTP (8787) |
| SELECT | rafraîchir la source courante |

## Serveur HTTP (port 8787)

| Méthode | Chemin | Effet |
|---|---|---|
| GET | `/` | page HTML d'aide + formulaire d'envoi navigateur |
| GET | `/info` | JSON `{ip, port, dest, free, files, running}` |
| GET | `/files` | JSON liste des jeux présents |
| POST | `/upload/<nom>` | corps = flux `tar` (ustar, GNU longname, pax `path=`), extrait dans `dest` |

Extraction **en flux**, sans fichier temporaire, avec protection contre les chemins `..`.

## Build

Le dépôt contient un wrapper Gradle. Il faut un JDK 17 et le SDK Android (API 35) :

```bash
cd android
echo "sdk.dir=$ANDROID_HOME" > local.properties
./gradlew assembleDebug            # -> app/build/outputs/apk/debug/app-debug.apk
```

La CI (`.github/workflows/release.yml`) fait exactement cela à chaque tag et joint l'apk à la
release. Un auto-test de l'extracteur tar (`TarSelfTest`) s'exécute au démarrage en debug et
écrit `SELFTEST OK` dans le journal.

## Installation sur la console

```bash
adb install -r OdinDrop-android-debug.apk
adb shell pm grant com.pomme2t3rr3.odindrop android.permission.MANAGE_EXTERNAL_STORAGE
```

Puis lancer **OdinDrop** et autoriser « Tous les fichiers » (l'app ouvre le réglage au premier
démarrage si besoin).
