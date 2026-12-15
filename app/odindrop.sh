#!/usr/bin/env bash
# OdinDrop - lanceur Linux / macOS (outils en ligne de commande)
#   odindrop              : liste les jeux et la console connectee
#   odindrop push <dossier> [--dest /sdcard/Roms] [--methode http|adb] [--ip 192.168.0.188]
#   odindrop bench        : benchmark reseau + petits fichiers
#
# Prerequis : adb, tar, curl. Le serveur HTTP utilise python3 (ou python).
set -e

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ -f "$HERE/scripts/odindrop.sh" ] && SCRIPTS="$HERE/scripts" || SCRIPTS="$HERE"
ADB=${ADB:-adb}
PY=${PYTHON:-$(command -v python3 || command -v python || true)}
GENERIC_DEST="/sdcard/Roms"
PLAYER=()
while [ $# -gt 0 ]; do
    case "$1" in
        push) ACTION=push; shift ;;
        bench) ACTION=bench; shift ;;
        list|"") ACTION=list; shift ;;
        --dest|-d) DEST="$2"; shift 2 ;;
        --methode|-m) METHOD="$2"; shift 2 ;;
        --ip) IP="$2"; shift 2 ;;
        --device) DEVICE="$2"; shift 2 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) PLAYER+=("$1"); shift ;;
    esac
done

find_device() {
    if [ -n "$DEVICE" ]; then echo "$DEVICE"; return; fi
    DEV=$("$ADB" devices | awk 'NR>1 && $2=="device" {print $1; exit}')
    if [ -z "$DEV" ]; then
        for ip in "${IP:-}" 192.168.0.188:5555 192.168.1.144:5555; do
            [ -z "$ip" ] && continue
            "$ADB" connect "$ip" >/dev/null 2>&1 || true
            sleep 0.4
            DEV=$("$ADB" devices | awk -v ip="$ip" '$1==ip && $2=="device" {print $1; exit}')
            [ -n "$DEV" ] && break
        done
    fi
    echo "$DEV"
}

do_list() {
    DEV=$(find_device)
    if [ -z "$DEV" ]; then echo "Aucune console connectee (adb)."; exit 1; fi
    echo "Console : $DEV"
    echo "Jeux sur la console ($GENERIC_DEST) :"
    "$ADB" -s "$DEV" shell "ls -1 $GENERIC_DEST 2>/dev/null | head -50" | sed 's/^/  - /'
}

do_push() {
    [ ${#PLAYER[@]} -eq 0 ] && { echo "Usage : odindrop push <dossier> [--dest ...] [--methode http|adb]"; exit 1; }
    SRC="${PLAYER[0]}"
    [ -e "$SRC" ] || { echo "Introuvable : $SRC"; exit 1; }
    DEV=$(find_device)
    [ -z "$DEV" ] && { echo "Aucune console connectee (adb)."; exit 1; }
    DEST=${DEST:-$GENERIC_DEST}
    METHOD=${METHOD:-http}
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/odindrop.XXXXXX")
    trap 'rm -rf "$TMP"' EXIT
    NAME=$(basename "$SRC")
    ARC="$TMP/$NAME.tar"
    echo "Archive : $NAME"
    tar -cf "$ARC" -C "$(dirname "$SRC")" "$NAME"
    SIZE=$(wc -c < "$ARC" | tr -d ' ')
    "$ADB" -s "$DEV" shell "mkdir -p '$DEST'" || true

    if [ "$METHOD" = "http" ] && [ -n "$PY" ]; then
        # IP locale vers la console (premier sous-reseau commun), sinon premier octet de l'adb
        HOST=${IP:-}
        if [ -z "$HOST" ]; then
            if command -v ip >/dev/null 2>&1; then
                HOST=$(ip -4 addr show scope global | awk '/inet /{print $2}' | cut -d/ -f1 | head -1)
            else
                HOST=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)
            fi
        fi
        [ -z "$HOST" ] && HOST=127.0.0.1
        PORT=$(( 8100 + $$ % 400 ))
        ( cd "$TMP" && "$PY" -m http.server "$PORT" --bind 0.0.0.0 >/dev/null 2>&1 ) &
        SRV=$!
        sleep 0.6
        echo "HTTP : http://$HOST:$PORT/$NAME.tar  ($(( SIZE / 1048576 )) Mo)"
        "$ADB" -s "$DEV" shell "curl -f -sS --retry 2 http://$HOST:$PORT/$NAME.tar | tar -xf - -C '$DEST'"
        RC=$?
        kill "$SRV" 2>/dev/null || true
        if [ $RC -ne 0 ]; then echo "HTTP a echoue, repli adb push..."; METHOD=adb; fi
    fi
    if [ "$METHOD" = "adb" ]; then
        echo "adb push..."
        "$ADB" -s "$DEV" push "$ARC" "/data/local/tmp/$NAME.tar"
        "$ADB" -s "$DEV" shell "tar -xf '/data/local/tmp/$NAME.tar' -C '$DEST' && rm -f '/data/local/tmp/$NAME.tar'"
    fi
    echo "Termine : $NAME -> $DEST"
}

do_bench() {
    DEV=$(find_device)
    [ -z "$DEV" ] && { echo "Aucune console connectee (adb)."; exit 1; }
    echo "Benchmark sur $DEV"
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/odindrop.XXXXXX")
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/tree"
    i=0; while [ $i -lt 600 ]; do
        head -c 2048 /dev/urandom > "$TMP/tree/f$i.bin" 2>/dev/null || dd if=/dev/zero bs=2048 count=1 of="$TMP/tree/f$i.bin" 2>/dev/null
        i=$((i+1))
    done
    tar -cf "$TMP/tree.tar" -C "$TMP" tree
    for target in /storage/EFDF-69C9/Roms /sdcard/Roms; do
        "$ADB" -s "$DEV" shell "mkdir -p $target/odindrop-bench && rm -rf $target/odindrop-bench/*" || true
        "$ADB" -s "$DEV" push "$TMP/tree.tar" /data/local/tmp/odindrop-bench.tar >/dev/null
        T0=$(date +%s%N 2>/dev/null || echo 0)
        "$ADB" -s "$DEV" shell "tar -xf /data/local/tmp/odindrop-bench.tar -C $target/odindrop-bench && rm -rf $target/odindrop-bench && rm -f /data/local/tmp/odindrop-bench.tar"
        T1=$(date +%s%N 2>/dev/null || echo 0)
        echo "  $target : 600 fichiers en $(( (T1 - T0) / 1000000 )) ms"
    done
    echo "Recommandation : /sdcard/Roms pour les jeux a milliers de petits fichiers."
}

case "${ACTION:-list}" in
    list) do_list ;;
    push) do_push ;;
    bench) do_bench ;;
    *) echo "Action inconnue" ;;
esac
