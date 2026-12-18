#!/usr/bin/env python3
# Boutique de Zereth, côté Mac : partage sur le réseau local, en lecture seule, les apps du dossier
# ~/Claude-atelier/Boutique (des .app, ou des liens vers celles de /Applications) et World of Warcraft (ce qu'il faut
# à Zereth pour démarrer le jeu, préparé comme copier-wow-henge.sh). Zereth (iPhone) trouve le Mac par Bonjour
# (_zereth-boutique._tcp), lit le catalogue, puis copie chaque app fichier par fichier, avec reprise.
#   GET /catalogue            les apps : id, nom, genre, version, taille, nombre de fichiers
#   GET /manifest/<id>        les fichiers et liens de l'app (chemins relatifs, tailles, exécutables)
#   GET /file/<id>/<chemin>   un fichier, avec Range pour reprendre
#   GET /icon/<id>            son icône en PNG
# Lancé par launchd (fr.connor.zereth.boutique, installer-boutique.sh). Journal : henge-journaux/boutique.txt
import hashlib, http.server, json, os, plistlib, socketserver, subprocess, threading, time, urllib.parse

HOME = os.path.expanduser("~")
ATELIER = os.path.join(HOME, "Claude-atelier")
SHELF = os.path.join(ATELIER, "Boutique")
CACHE = os.path.join(ATELIER, "boutique-cache")
WOW = "/Applications/World of Warcraft"
WOW_APP = os.path.join(WOW, "_retail_", "World of Warcraft.app")
SEED = os.path.join(CACHE, "wow-seed")
PREPARE = os.path.join(ATELIER, "preparer-wow-seed.sh")
PORT = 8790
TYPE = "_zereth-boutique._tcp"
SKIP = {".DS_Store"}
seed_lock = threading.Lock()
seed_made = 0.0


def log(msg):
    print(time.strftime("%d/%m %H:%M:%S"), msg, flush=True)


def run(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=30).stdout.strip()
    except Exception:
        return ""


def info(app):
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
            return plistlib.load(f)
    except Exception:
        return {}


def walk(root):
    """Les fichiers et liens sous root, relatifs et triés ; les liens ne sont pas suivis (un .app en contient)."""
    out = []
    for d, dirs, files in os.walk(root, followlinks=False):
        dirs.sort()
        for name in sorted(dirs + files):
            if name in SKIP:
                continue
            full = os.path.join(d, name)
            rel = os.path.relpath(full, root)
            if os.path.islink(full):
                out.append({"p": rel, "l": os.readlink(full)})
            elif os.path.isfile(full):
                st = os.stat(full)
                out.append({"p": rel, "s": st.st_size, "m": int(st.st_mtime), "x": bool(st.st_mode & 0o111)})
    return out


def prepare_seed(force=False):
    """Ce que copier-wow-henge.sh envoie au jeu, refait au plus toutes les 10 minutes."""
    global seed_made
    with seed_lock:
        if not os.path.isdir(WOW_APP):
            return False
        if force or not os.path.isdir(SEED) or time.time() - seed_made > 600:
            r = subprocess.run(["/bin/bash", PREPARE, SEED], capture_output=True, text=True)
            if r.returncode != 0:
                log("World of Warcraft : préparation ratée : " + (r.stderr or r.stdout).strip()[-300:])
                return os.path.isdir(SEED)
            seed_made = time.time()
            log("World of Warcraft : fichiers préparés")
        return True


def root_of(app_id):
    if app_id == "wow":
        return SEED if prepare_seed() else None
    if "/" in app_id or not app_id.endswith(".app"):
        return None
    path = os.path.join(SHELF, app_id)
    return os.path.realpath(path) if os.path.isdir(path) else None


def wow_version():
    try:
        lines = open(os.path.join(WOW, ".build.info"), encoding="utf-8", errors="replace").read().splitlines()
        head = [h.split("!")[0] for h in lines[0].split("|")]
        for line in lines[1:]:
            row = dict(zip(head, line.split("|")))
            if row.get("Active") == "1" and row.get("Version"):
                return row["Version"]
    except Exception:
        pass
    return ""


def catalogue():
    items = []
    if os.path.isdir(SHELF):
        for name in sorted(os.listdir(SHELF), key=str.lower):
            root = root_of(name)
            if not root:
                continue
            i = info(root)
            files = [e for e in walk(root) if "s" in e]
            items.append({"id": name, "kind": "app",
                          "name": i.get("CFBundleDisplayName") or i.get("CFBundleName") or name[:-4],
                          "version": str(i.get("CFBundleShortVersionString", "")),
                          "size": sum(e["s"] for e in files), "files": len(files)})
    if os.path.isdir(WOW_APP) and prepare_seed():
        files = [e for e in walk(SEED) if "s" in e]
        items.append({"id": "wow", "kind": "game", "name": "World of Warcraft", "version": wow_version(),
                      "size": sum(e["s"] for e in files), "files": len(files)})
    return {"host": run(["scutil", "--get", "ComputerName"]) or "Mac", "apps": items}


def icon_png(app_id):
    app = WOW_APP if app_id == "wow" else root_of(app_id)
    if not app:
        return None
    name = info(app).get("CFBundleIconFile", "")
    if not name:
        return None
    if not name.endswith(".icns"):
        name += ".icns"
    icns = os.path.join(app, "Contents", "Resources", name)
    if not os.path.isfile(icns):
        return None
    os.makedirs(os.path.join(CACHE, "icons"), exist_ok=True)
    key = hashlib.sha1(f"{icns}:{os.stat(icns).st_mtime}".encode()).hexdigest()[:16]
    png = os.path.join(CACHE, "icons", key + ".png")
    if not os.path.isfile(png):
        run(["sips", "-s", "format", "png", "--resampleHeightWidthMax", "256", icns, "--out", png])
    return png if os.path.isfile(png) else None


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "ZerethBoutique/1"
    protocol_version = "HTTP/1.1"  # une connexion pour tous les fichiers d'une copie

    def log_message(self, fmt, *args):
        pass

    def send_json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parts = [urllib.parse.unquote(p) for p in urllib.parse.urlsplit(self.path).path.split("/")[1:]]
        try:
            if parts == ["catalogue"]:
                c = catalogue()
                log(f"catalogue pour {self.client_address[0]} : {', '.join(a['name'] for a in c['apps']) or 'vide'}")
                return self.send_json(c)
            if len(parts) == 2 and parts[0] == "manifest":
                if parts[1] == "wow":
                    prepare_seed(force=True)
                root = root_of(parts[1])
                if not root:
                    return self.send_json({"error": "unknown app"}, 404)
                log(f"{parts[1]} : liste des fichiers pour {self.client_address[0]}")
                return self.send_json({"id": parts[1], "files": walk(root)})
            if len(parts) == 2 and parts[0] == "icon":
                png = icon_png(parts[1])
                if not png:
                    return self.send_json({"error": "no icon"}, 404)
                return self.send_file(png, "image/png")
            if len(parts) >= 3 and parts[0] == "file":
                root = root_of(parts[1])
                rel = os.path.normpath("/".join(parts[2:]))
                if not root or rel.startswith("..") or os.path.isabs(rel):
                    return self.send_json({"error": "not found"}, 404)
                full = os.path.join(root, rel)
                if os.path.islink(full) or not os.path.isfile(full) \
                        or not os.path.realpath(full).startswith(os.path.realpath(root) + os.sep):
                    return self.send_json({"error": "not found"}, 404)
                return self.send_file(full, "application/octet-stream")
            return self.send_json({"error": "not found"}, 404)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def send_file(self, path, kind):
        size = os.path.getsize(path)
        start, end = 0, size - 1
        r = self.headers.get("Range", "")
        if r.startswith("bytes="):
            a, _, b = r[6:].partition("-")
            start = int(a) if a else 0
            end = min(int(b), size - 1) if b else size - 1
        if size and start > end:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{size}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(206 if r else 200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(max(end - start + 1, 0)))
        if r:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                chunk = f.read(min(1 << 20, left))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def advertise():
    """Bonjour, par dns-sd : le nom du Mac, son nom .local, son adresse et le port, dans l'enregistrement TXT."""
    host = (run(["scutil", "--get", "LocalHostName"]) or "mac") + ".local"
    ip = run(["ipconfig", "getifaddr", "en0"]) or run(["ipconfig", "getifaddr", "en1"])
    name = "Zereth Boutique (" + (run(["scutil", "--get", "ComputerName"]) or "Mac") + ")"
    log(f"annoncé sur le réseau : {host}:{PORT}{', ' + ip if ip else ''}")
    return subprocess.Popen(["dns-sd", "-R", name, TYPE, "local", str(PORT), f"host={host}", f"ip={ip}", f"port={PORT}"],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


if __name__ == "__main__":
    os.makedirs(SHELF, exist_ok=True)
    os.makedirs(CACHE, exist_ok=True)
    log(f"=== Boutique démarrée (pid {os.getpid()}), dossier {SHELF}")
    threading.Thread(target=prepare_seed, daemon=True).start()
    bonjour = advertise()
    try:
        Server(("", PORT), Handler).serve_forever()
    finally:
        bonjour.terminate()
