# Benchmarks

## Protocole

- Console : AYN Odin 2 Portal (Android 13), microSD exFAT 165 Go libres, stockage interne 27 Go.
- PC : Windows 11, Python 3.12, `tar`, `adb` platform-tools.
- Réseau : Wi-Fi 5 GHz 866 Mbps, ou câble Ethernet PC → routeur → console.
- Mesure du débit : `curl -w '%{speed_download}'` côté console, fichier aléatoire (incompressible).
- Mesure de création : `tar` de N petits fichiers (2 Ko), extraction en flux, `find | wc -l` pour
  vérifier.

## Résultats (2026-12-15)

| Test | Résultat |
|---|---|
| HTTP console ← PC (215 Mo) | 60–64 Mo/s |
| `adb push` (500 Mo) | 26–27 Mo/s |
| Extraction 820 fichiers → microSD | 55 fichiers/s |
| Extraction 820 fichiers → `/sdcard` | 208 fichiers/s |
| Extraction 600 fichiers → microSD | 48 fichiers/s |
| Extraction 600 fichiers → `/sdcard` | 140 fichiers/s |

Le débit baisse quand le nombre de fichiers augmente : chaque fichier coûte une création + des
métadonnées. Sur la microSD exFAT via FUSE, ce coût est ~4× plus élevé que sur f2fs interne.

## Ce que le benchmark intégré affiche

```
Console   : 192.168.0.188:5555 (Wi-Fi)
== 1/3 Debit reseau (HTTP, console <- PC) ==
Reseau    : 61.3 Mo/s  (256 Mo en 4.2 s)
== 2/3 Creation de 3000 petits fichiers (archive tar) ==
microSD   :    49 fichiers/s  (61.2 s, 3000 fichiers verifies)
interne   :   151 fichiers/s  (19.9 s, 3000 fichiers verifies)
== 3/3 Recommandation ==
Conseil   : pour un jeu a milliers de petits fichiers, viser /sdcard/Roms.
```

## Enseignements

1. Le réseau n'est **plus** le facteur limitant (60 Mo/s ≈ 480 Mbps utiles).
2. Le goulot est la création de fichiers : 104 690 fichiers (Animal Crossing NH) ≈ 32 min sur la
   carte, ≈ 8 min en interne.
3. `adb push` est plus lent que HTTP parce qu'il ajoute un protocole et une copie locale.
4. Les « 1,5 Go/s » observés sur des fichiers de zéros sont un artefact de compression zstd d'`adb`.
5. Compresser les dumps Switch (déjà compressés en NCA) n'apporte rien ; le GPU non plus.
