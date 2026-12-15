# Feuille de route

## P0 — v1 utilisable (fait)

- Archive `tar` unique par jeu, poussée en un flux, extraite sur la console, vérifiée.
- Mode HTTP (`curl | tar`) par défaut, repli `adb push`.
- Interface WPF : liste cochable, cache de scan, journal, destination.

## P1 — interface et réglages (fait, 2026-12-15)

- Fenêtre sans barre de titre système, coins arrondis, **Mica / acrylique / solide**.
- Six accents, page Paramètres, réglages persistés.
- Choix du protocole et de la destination depuis l'UI.
- Benchmark intégré (réseau + petits fichiers), recommandation automatique.

## P2 — cœur Rust (CLI)

Objectif : remplacer la logique PowerShell par un binaire unique, testable et rapide.

- `odindrop-core` : scan de dossiers (100 000 fichiers sans freeze), création d'archive en flux,
  serveur HTTP, client adb, benchmark.
- `odindrop-cli` : `odindrop push`, `odindrop bench`, `odindrop list`.
- Reprise après coupure (taille/empreinte), file d'attente multi-jeux.
- Critère de sortie : parité fonctionnelle avec la v1 et mêmes débits (≥ 60 Mo/s).

## P3 — interface Rust (GPU)

- `egui` + `eframe` + `wgpu` (rendu GPU, pas de WebView).
- Barre de titre custom et backdrop DWM via `windows-rs`.
- Thèmes, accents, animations douces ; scan et transfert hors du thread d'affichage.
- Critère de sortie : ouverture d'une bibliothèque de 100 000 fichiers en < 200 ms.

## P4 — agent Android (à valider par la mesure)

- Petit APK compagnon, sans root, `MANAGE_EXTERNAL_STORAGE` accordé par ADB.
- Reçoit l'archive en HTTP et écrit avec un **pool de threads** au lieu du `tar` séquentiel.
- Objectif : > 300 fichiers/s sur le stockage interne, > 150 sur microSD.
- À ne développer que si un prototype confirme le gain (le stockage reste le facteur limitant).

## P5 — confort

- Métadonnées et jaquettes, recherche, tri.
- Vérification optionnelle par empreinte (SHA-256 en flux).
- Mise à jour des ROMs (patch/DLC), nettoyage de la console.
- Mode « appareil » : lister les ROMs déjà présentes et les rapatrier vers le PC.
