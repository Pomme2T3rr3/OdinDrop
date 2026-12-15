# Serveur HTTP de la bibliotheque PC pour OdinDrop (console / autre machine).
#
#   python odin-pc-server.py [--port 8787] [--roots "E:\Extracted ROMs;E:\ROM Yuzu;..."]
#
# Expose exactement la meme API que le serveur de l'app Android :
#   GET  /info            -> { ip, port, dest, free, files, running }
#   GET  /files           -> [{ name, size, count, dir }]   (dossiers de jeux sur le PC)
#   GET  /health          -> "OdinDrop PC"
#   POST /upload/<nom>    -> non supporte ici (le PC est une source, pas une cible)
#
# Les dossiers viennent, dans l'ordre :
#   1. --roots (separes par ';')
#   2. app/scripts/rom-roots.txt (celui de l'interface PC)
#   3. la variable d'environnement ODINDROP_ROOTS
#   4. valeurs par defaut (E:\Extracted ROMs, E:\ROM Yuzu, E:\ROM MAJ)
import argparse
import json
import os
import socket
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EXT = {".nsp", ".xci", ".iso", ".wbfs", ".rvz", ".gcm", ".gcz", ".wad", ".cso", ".chd", ".zip", ".7z"}
HERE = os.path.dirname(os.path.abspath(__file__))
ROOTS_FILE = os.path.join(HERE, "rom-roots.txt")


def load_roots(cli_roots):
    roots = []
    if cli_roots:
        roots += [r.strip() for r in cli_roots.split(";") if r.strip()]
    if os.path.isfile(ROOTS_FILE):
        try:
            for line in open(ROOTS_FILE, encoding="utf-8-sig"):
                line = line.strip()
                if line and not line.startswith("#"):
                    roots.append(line)
        except Exception:
            pass
    env = os.environ.get("ODINDROP_ROOTS", "")
    if env:
        roots += [r.strip() for r in env.split(";") if r.strip()]
    if not roots:
        roots = [r"D:\Extracted ROMs", r"D:\ROM Yuzu", r"D:\ROM MAJ"]
    # dedoublonne en gardant l'ordre
    seen, out = set(), []
    for r in roots:
        k = os.path.normcase(os.path.normpath(r))
        if k not in seen:
            seen.add(k)
            out.append(r)
    return out


def game_entry(path):
    """Un dossier de jeu (romfs/exefs, .nsp, .xci...) ou un fichier ROM."""
    if os.path.isfile(path):
        return {"name": os.path.basename(path), "size": os.path.getsize(path), "count": 1, "dir": False}
    if not os.path.isdir(path):
        return None
    name = os.path.basename(path.rstrip("\\/"))
    # racine qui contient des jeux (et non un jeu) : on l'ignore
    count = 0
    total = 0
    try:
        for dirpath, _dirnames, filenames in os.walk(path):
            for f in filenames:
                count += 1
                try:
                    total += os.path.getsize(os.path.join(dirpath, f))
                except OSError:
                    pass
    except OSError:
        return None
    return {"name": name, "size": total, "count": count, "dir": True}


def list_games(roots):
    games, seen = [], set()
    for root in roots:
        if not os.path.isdir(root):
            continue
        try:
            names = sorted(os.listdir(root), key=lambda s: s.lower())
        except OSError:
            continue
        for n in names:
            p = os.path.join(root, n)
            if os.path.isdir(p):
                # un sous-dossier contenant romfs/exefs ou une rom : c'est un jeu
                has_game = os.path.isdir(os.path.join(p, "romfs")) or os.path.isdir(os.path.join(p, "exefs"))
                if not has_game:
                    try:
                        for sub in os.listdir(p):
                            if os.path.isdir(os.path.join(p, sub)) and (
                                os.path.isdir(os.path.join(p, sub, "romfs")) or os.path.isdir(os.path.join(p, sub, "exefs"))
                            ):
                                has_game = True
                                break
                    except OSError:
                        pass
                if has_game:
                    e = game_entry(p)
                    if e and e["name"] not in seen:
                        seen.add(e["name"])
                        games.append(e)
            elif os.path.splitext(n)[1].lower() in EXT:
                e = game_entry(p)
                if e and e["name"] not in seen:
                    seen.add(e["name"])
                    games.append(e)
    return games


def local_ip():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("192.168.0.1", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        try:
            return socket.gethostbyname(socket.gethostname())
        except Exception:
            return "127.0.0.1"


class Handler(BaseHTTPRequestHandler):
    roots = []
    port = 8787

    def log_message(self, fmt, *args):
        sys.stderr.write("[odin-pc] " + (fmt % args) + "\n")

    def _send(self, code, body, ctype="application/json"):
        b = body if isinstance(body, bytes) else body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        try:
            path = urllib.parse.urlparse(self.path).path
            if path in ("/", "/health"):
                self._send(200, "OdinDrop PC", "text/plain")
            elif path == "/info":
                try:
                    import shutil
                    free = shutil.disk_usage(self.roots[0] if self.roots and os.path.isdir(self.roots[0]) else ".").free
                except Exception:
                    free = 0
                # /info doit repondre vite : on ne parcourt pas tous les fichiers a chaque balayage
                self._send(200, json.dumps({
                    "ip": local_ip(), "port": self.port, "dest": "PC", "free": free,
                    "files": 0, "running": True}))
            elif path == "/files":
                self._send(200, json.dumps(list_games(self.roots)))
            elif path == "/healthz":
                self._send(200, "ok", "text/plain")
            else:
                self._send(404, "not found", "text/plain")
        except (ConnectionError, BrokenPipeError, OSError):
            pass

    def do_POST(self):
        # Le PC ne recoit pas d'archives : il en sert.
        try:
            self._send(405, json.dumps({"ok": False, "error": "PC is a source, not a target"}))
        except (ConnectionError, BrokenPipeError, OSError):
            pass


def main():
    ap = argparse.ArgumentParser(description="OdinDrop - serveur de bibliotheque PC")
    ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--roots", default="", help="dossiers separes par ';'")
    a = ap.parse_args()
    Handler.roots = load_roots(a.roots)
    Handler.port = a.port
    print(f"[odin-pc] dossiers : {Handler.roots}")
    srv = ThreadingHTTPServer(("0.0.0.0", a.port), Handler)
    print(f"[odin-pc] ecoute sur http://{local_ip()}:{a.port}  (Ctrl+C pour arreter)")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n[odin-pc] arrete")


if __name__ == "__main__":
    main()
