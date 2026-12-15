# OdinDrop — Android (réception + interface manette)

Application Android minimale (Kotlin, **aucune dépendance externe** : que le SDK Android) qui
reçoit des archives `tar` en HTTP et les extrait dans `/sdcard/Roms` (ou la microSD), avec une
interface navigable à la manette pour être utilisée directement sur la console.

## Écran

- **Réception** : état du serveur, adresse `http://<ip>:8787/upload/jeu.tar`, journal en direct.
- **Jeux** : contenu de `/sdcard/Roms`, nombre de fichiers, taille, espace libre.

Manette : D-pad / stick (focus), **A** = confirmer, **B** = retour, **L1 / R1** = onglets,
**Start** = démarrer / arrêter le serveur.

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
