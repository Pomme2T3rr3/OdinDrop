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

HERE = os.path.dirname(os.path.abspath(__file__))
ROOTS_FILE = os.path.join(HERE, "rom-roots.txt")

# Sous pythonw (sans console), stdout/stderr valent None : chaque print() leverait une exception.
# On redirige vers un fichier log (meme dossier que le script).
if sys.stdout is None or sys.stderr is None:
    _log = open(os.path.join(HERE, "odin-pc-server.log"), "a", encoding="utf-8", buffering=1)
    if sys.stdout is None:
        sys.stdout = _log
    if sys.stderr is None:
        sys.stderr = _log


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


EXT = {".nsp", ".xci", ".iso", ".wbfs", ".rvz", ".gcm", ".gcz", ".wad", ".cso", ".chd",
       ".nds", ".n64", ".z64", ".v64", ".gba", ".gbc", ".gb", ".nes", ".sfc", ".smc",
       ".psp", ".pbp", ".nup", ".zip", ".7z", ".rar"}


def is_game_dir(path):
    """Dossier-jeu (Switch decompresse) : contient romfs / exefs / control."""
    return any(os.path.isdir(os.path.join(path, d)) for d in ("romfs", "exefs", "control"))


def list_games(roots):
    """Parcours RECURSIF : un jeu = un dossier romfs/exefs, ou un fichier d'extension ROM.
    Les dossiers conteneurs (ROMs, Wii, PSP, N64...) sont explores mais jamais listes."""
    games, seen = [], set()
    for root in roots:
        if not os.path.isdir(root):
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            # dossiers-jeux : on les ajoute et on ne descend pas dedans
            keep = []
            for d in dirnames:
                full = os.path.join(dirpath, d)
                if is_game_dir(full):
                    if d not in seen:
                        seen.add(d)
                        e = game_entry(full)
                        if e:
                            e["kind"] = "romfs"
                            games.append(e)
                else:
                    keep.append(d)
            dirnames[:] = keep
            # fichiers ROM de ce niveau
            for fn in filenames:
                ext = os.path.splitext(fn)[1].lower()
                if ext in EXT and fn not in seen:
                    seen.add(fn)
                    full = os.path.join(dirpath, fn)
                    try:
                        st = os.stat(full)
                    except OSError:
                        continue
                    games.append({"name": fn, "size": st.st_size, "count": 1, "dir": False, "kind": ext[1:]})
    games.sort(key=lambda g: g["name"].lower())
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


class ReuseServer(ThreadingHTTPServer):
    # Windows : PAS de SO_REUSEADDR (il autoriserait deux serveurs sur le meme port sans erreur)
    allow_reuse_address = False
    daemon_threads = True


def make_server(port):
    """Cree le serveur sur 0.0.0.0:port. Leve OSError si le port est deja pris."""
    return ReuseServer(("0.0.0.0", port), Handler)


def find_free_port(start, tries=10):
    """Le port demande est pris (autre serveur, instance precedente...) : on essaie les suivants."""
    for p in range(start, start + tries):
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            try:
                s.bind(("0.0.0.0", p))
            finally:
                s.close()
            return p
        except OSError:
            continue
    return None


def port_owner(port):
    """Nom du processus qui tient le port (indicatif), si Windows le permet."""
    try:
        import subprocess
        out = subprocess.run(["netstat", "-ano", "-p", "TCP"], capture_output=True, text=True, timeout=4).stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 5 and parts[1].endswith(f":{port}") and parts[3] == "LISTENING":
                pid = parts[4]
                try:
                    t = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"],
                                       capture_output=True, text=True, timeout=4).stdout.strip()
                    if t:
                        return t.split(",")[0].strip('"')
                except Exception:
                    pass
                return f"PID {pid}"
    except Exception:
        pass
    return "inconnu"


def main():
    ap = argparse.ArgumentParser(description="OdinDrop - serveur de bibliotheque PC")
    ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--no-fallback", action="store_true", help="echouer si le port est pris (pas de port de repli)")
    ap.add_argument("--roots", default="", help="dossiers separes par ';'")
    a = ap.parse_args()
    Handler.roots = load_roots(a.roots)
    port = a.port
    srv = None
    try:
        try:
            srv = make_server(port)
        except OSError as e:
            owner = port_owner(port)
            print(f"[odin-pc] le port {port} est deja utilise ({owner} : {e}).")
            if a.no_fallback:
                sys.exit(1)
            free = find_free_port(port + 1)
            if free is None:
                print(f"[odin-pc] aucun port libre entre {port + 1} et {port + 10} : impossible de demarrer.")
                sys.exit(1)
            print(f"[odin-pc] port de repli : {free}")
            port = free
            srv = make_server(port)
    except OSError as e:
        print(f"[odin-pc] impossible de demarrer le serveur : {e}")
        sys.exit(1)

    Handler.port = port
    print(f"[odin-pc] dossiers : {Handler.roots}")
    print(f"[odin-pc] ecoute sur http://{local_ip()}:{port}  (Ctrl+C pour arreter)")
    if port != 8787:
        print(f"[odin-pc] ATTENTION : l'app console cherche le port 8787 par defaut.")
        print(f"[odin-pc] sur la console : ajoute la source manuellement avec l'adresse {local_ip()}:{port}")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n[odin-pc] arrete")
    except OSError as e:
        print(f"[odin-pc] erreur serveur : {e}")


if __name__ == "__main__":
    main()
