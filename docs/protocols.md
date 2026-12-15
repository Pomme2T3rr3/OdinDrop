# Protocoles de transfert

## HTTP (par défaut)

Le PC sert l'archive, la console la tire et l'extrait en flux.

```
PC      : python -m http.server <port> --bind 0.0.0.0 --directory <tmp>
Console : curl -f -sS --retry 2 http://<ip-pc>:<port>/jeu.tar | tar -xf - -C <dest>
```

- L'archive ne touche **jamais** le stockage de la console.
- Le serveur doit écouter sur `0.0.0.0` : lier directement l'IP du PC ne donne aucun port en écoute
  avec `http.server`.
- Prérequis : PC et console sur le même sous-réseau, pare-feu Windows autorisant `python.exe` sur le
  profil du réseau concerné.

### Pare-feu Windows

Si le câble PC → routeur crée un réseau classé **Public**, la règle existante pour `python.exe`
(profil Privé) ne s'applique pas et `curl` reste en timeout. Solution (une fois, en admin) :

```powershell
Set-NetConnectionProfile -InterfaceAlias 'Ethernet 2' -NetworkCategory Private
# retour arrière
Set-NetConnectionProfile -InterfaceAlias 'Ethernet 2' -NetworkCategory Public
```

## adb push (repli)

```
adb push jeu.tar /data/local/tmp/
adb shell tar -xf /data/local/tmp/jeu.tar -C <dest>
```

- Fonctionne en USB et en Wi-Fi.
- ~26 Mo/s : plus lent qu'HTTP, mais ne demande ni Python ni pare-feu.
- Choisi automatiquement si HTTP échoue, ou via `-Method adb` / Paramètres → adb push.

## Tunnel HTTP sur USB (à l'étude)

`adb reverse tcp:<port> tcp:<port>` expose le serveur HTTP du PC sur `127.0.0.1` côté console : on
garde l'extraction en flux (rapide) sans dépendre du Wi-Fi. À bencher avant adoption.

## Syncthing / SFTP / SMB

Écartés pour les ROMs : transfert fichier par fichier = un aller-retour par fichier. Sur
104 690 fichiers, l'overhead domine. Conservés uniquement pour les sauvegardes de jeu.

## Détection de la console

1. `adb devices` → un appareil `ip:port` (Wi-Fi) ou un numéro de série (USB).
2. Sinon, `odin-adb-wifi.ps1` se connecte en mDNS (`adb connect <ip>:5555`).
3. Toute erreur est remontée dans le journal de l'interface.
