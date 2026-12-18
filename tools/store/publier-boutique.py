#!/usr/bin/env python3
# Boutique de Zereth, côté Mac : publie dans un dossier d'iCloud Drive (« Zereth Boutique ») les apps du dossier
# ~/Claude-atelier/Boutique (des .app, ou des liens vers celles de /Applications) et World of Warcraft (ce qu'il faut à
# Zereth pour démarrer le jeu, préparé par preparer-wow-seed.sh). Chaque app y devient une archive Apple (aa, LZFSE :
# liens et permissions compris, ce qu'iCloud Drive ne garde pas dans un .app), avec son icône et sa ligne dans
# catalogue.json. Zereth (iPhone) lit ce dossier par l'app Fichiers, où qu'il soit : aucun serveur, le Mac peut être
# éteint une fois la publication arrivée dans iCloud.
#   publier-boutique.py                 republie ce qui a changé
#   publier-boutique.py --add A.app…    ajoute des apps au dossier Boutique (des liens), puis publie
#   publier-boutique.py --remove A.app  retire une app, puis publie
# Le dossier publié peut être changé par ZERETH_BOUTIQUE (par exemple un dossier de Google Drive).
# Lancé par le lanceur « Zereth Boutique » : double-clic, apps déposées sur lui, chaque compilation, et launchd quand
# Battle.net met World of Warcraft à jour sur le Mac (installer-boutique.sh). Journal : henge-journaux/boutique.txt
import datetime, fcntl, hashlib, json, os, plistlib, shutil, subprocess, sys, time

HOME = os.path.expanduser("~")
ATELIER = os.path.join(HOME, "Claude-atelier")
SHELF = os.path.join(ATELIER, "Boutique")
CACHE = os.path.join(ATELIER, "boutique-cache")
SEED = os.path.join(CACHE, "wow-seed")
PREPARE = os.path.join(ATELIER, "preparer-wow-seed.sh")
ICLOUD = os.path.join(HOME, "Library", "Mobile Documents", "com~apple~CloudDocs")
DEST = os.environ.get("ZERETH_BOUTIQUE") or os.path.join(ICLOUD, "Zereth Boutique")
WOW = "/Applications/World of Warcraft"
WOW_APP = os.path.join(WOW, "_retail_", "World of Warcraft.app")


def log(msg):
    print(time.strftime("%d/%m %H:%M:%S"), msg, flush=True)


def run(cmd, timeout=None):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def info(app):
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
            return plistlib.load(f)
    except Exception:
        return {}


def survey(root):
    """Ce qui change quand une app change : fichiers, octets, date la plus récente (les liens ne sont pas suivis)."""
    files = size = newest = 0
    for d, dirs, names in os.walk(root, followlinks=False):
        for n in names:
            p = os.path.join(d, n)
            if os.path.islink(p) or n == ".DS_Store":
                continue
            st = os.stat(p)
            files += 1
            size += st.st_size
            newest = max(newest, int(st.st_mtime))
    return files, size, newest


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


def wow_stamp():
    """Ce dont le jeu publié dépend sur le Mac : client, version, configuration, add-ons, polices, WTF."""
    parts = [wow_version()]
    for rel in ["_retail_/World of Warcraft.app/Contents/MacOS", "Data/config", "_retail_/Interface/AddOns",
                "_retail_/Fonts", "_retail_/WTF"]:
        p = os.path.join(WOW, rel)
        parts.append(str(survey(p)) if os.path.isdir(p) else "-")
    return hashlib.sha1("|".join(parts).encode()).hexdigest()


def runs_in_zereth(app):
    """Zereth ne charge que du code arm64 : pas les apps d'Apple (arm64e seulement), ni celles pour Intel seulement."""
    exe = info(app).get("CFBundleExecutable", "")
    archs = run(["lipo", "-archs", os.path.join(app, "Contents", "MacOS", exe)]).stdout.split() if exe else []
    return "arm64" in archs, " ".join(archs) or "aucun programme"


def wow_settled():
    """Le jeu du Mac publiable : Battle.net a fini (le programme porte le numéro de version de .build.info, quand il en
    porte un) et plus rien ne bouge depuis une minute. Attend 30 minutes au plus ; renvoie l'empreinte, ou None."""
    for _ in range(30):
        build = wow_version().rsplit(".", 1)[-1]
        i = info(WOW_APP)
        marks = " ".join(str(i.get(k, "")) for k in ("CFBundleVersion", "CFBundleShortVersionString"))
        digits = [m for m in marks.replace(",", " ").replace(".", " ").split() if m.isdigit() and len(m) >= 5]
        stamp = wow_stamp()
        time.sleep(60)
        if (not digits or build in digits) and wow_stamp() == stamp:
            return stamp
        log(f"World of Warcraft : mise à jour de Battle.net en cours (.build.info {wow_version()}, programme {marks.strip() or '?'}), attente")
    return None


def icon_png(app, out):
    """L'icône de l'app en PNG de 256 points au plus (sips), si elle a un .icns."""
    name = info(app).get("CFBundleIconFile", "")
    if not name:
        return False
    if not name.endswith(".icns"):
        name += ".icns"
    icns = os.path.join(app, "Contents", "Resources", name)
    if not os.path.isfile(icns):
        return False
    tmp = out + ".tmp.png"
    r = run(["sips", "-s", "format", "png", "--resampleHeightWidthMax", "256", icns, "--out", tmp], timeout=60)
    if r.returncode != 0 or not os.path.isfile(tmp):
        return False
    os.replace(tmp, out)
    return True


def archive(root, out):
    """root en archive Apple (LZFSE), son contenu à la racine, sans attributs étendus ni ACL."""
    tmp = os.path.join(CACHE, "en-cours.aar")
    if os.path.exists(tmp):
        os.remove(tmp)
    r = run(["aa", "archive", "-d", root, "-o", tmp, "-a", "lzfse", "-exclude-field", "xat,acl"])
    if r.returncode != 0:
        raise RuntimeError(("aa : " + (r.stderr or r.stdout)).strip()[-400:])
    size = os.path.getsize(tmp)
    shutil.move(tmp, out)  # dans iCloud Drive d'un seul coup, une fois complète
    return size


def shelf_add(paths):
    os.makedirs(SHELF, exist_ok=True)
    for p in paths:
        p = os.path.realpath(p.rstrip("/"))
        if not p.endswith(".app") or not os.path.isdir(p):
            log(f"ignoré (pas une app) : {p}")
            continue
        link = os.path.join(SHELF, os.path.basename(p))
        if os.path.lexists(link):
            os.remove(link)
        os.symlink(p, link)
        log(f"ajoutée à la Boutique : {os.path.basename(p)}")


def shelf_remove(ids):
    for i in ids:
        link = os.path.join(SHELF, os.path.basename(i))
        if os.path.islink(link):
            os.remove(link)
            log(f"retirée de la Boutique : {i}")


def main():
    args = sys.argv[1:]
    if args[:1] == ["--add"]:
        shelf_add(args[1:])
    elif args[:1] == ["--remove"]:
        shelf_remove(args[1:])

    os.makedirs(CACHE, exist_ok=True)
    lock = open(os.path.join(CACHE, "publication.lock"), "w")
    fcntl.flock(lock, fcntl.LOCK_EX)  # une publication à la fois

    if not os.environ.get("ZERETH_BOUTIQUE") and not os.path.isdir(ICLOUD):
        log("iCloud Drive n'est pas sur ce Mac (Réglages Système › identifiant Apple › iCloud) : rien de publié")
        return 1
    os.makedirs(os.path.join(DEST, "apps"), exist_ok=True)
    os.makedirs(os.path.join(DEST, "icons"), exist_ok=True)
    try:
        old = {a["id"]: a for a in json.load(open(os.path.join(DEST, "catalogue.json"), encoding="utf-8")).get("apps", [])}
    except Exception:
        old = {}

    sources = []  # id, genre, nom, version, dossier à archiver, app de l'icône, empreinte
    apps = []
    if os.path.isdir(SHELF):
        for name in sorted(os.listdir(SHELF), key=str.lower):
            root = os.path.realpath(os.path.join(SHELF, name))
            if not name.endswith(".app") or not os.path.isdir(root):
                continue
            ok, archs = runs_in_zereth(root)
            if not ok:
                log(f"{name} : non publiée, Zereth ne peut pas la lancer (code {archs}, il faut arm64)")
                continue
            i = info(root)
            version = str(i.get("CFBundleShortVersionString", ""))
            stamp = hashlib.sha1(f"{root}|{version}|{survey(root)}".encode()).hexdigest()
            sources.append((name, "app", i.get("CFBundleDisplayName") or i.get("CFBundleName") or name[:-4], version, root, root, stamp))
    if os.path.isdir(WOW_APP):
        stamp = wow_stamp()
        before = old.get("wow", {})
        if before.get("stamp") != stamp:
            stamp = wow_settled()  # le Mac change : attendre que Battle.net ait fini
        if stamp:
            sources.append(("wow", "game", "World of Warcraft", wow_version(), SEED, WOW_APP, stamp))
        elif before:
            log("World of Warcraft : toujours en mise à jour sur le Mac, la version publiée avant reste")
            apps.append(before)

    for app_id, kind, name, version, root, icon_app, stamp in sources:
        rel = f"apps/{app_id}.aar"
        path = os.path.join(DEST, rel)
        before = old.get(app_id, {})
        entry = {"id": app_id, "kind": kind, "name": name, "version": version, "archive": rel}
        try:
            if before.get("stamp") == stamp and os.path.isfile(path) and os.path.getsize(path) == before.get("archiveSize"):
                entry.update({k: before[k] for k in ("size", "files", "archiveSize", "icon") if k in before})
                log(f"{name} : inchangée")
            else:
                t = time.time()
                if app_id == "wow":
                    r = run(["/bin/bash", PREPARE, SEED])
                    if r.returncode != 0:
                        raise RuntimeError("préparation du jeu : " + (r.stderr or r.stdout).strip()[-400:])
                files, size, _ = survey(root)
                entry.update({"size": size, "files": files, "archiveSize": archive(root, path)})
                icon = f"icons/{app_id}.png"
                entry["icon"] = icon if icon_png(icon_app, os.path.join(DEST, icon)) else None
                log(f"{name} {version} : publiée, {entry['archiveSize'] / 1e6:.1f} Mo d'archive pour {size / 1e6:.1f} Mo "
                    f"({files} fichiers) en {time.time() - t:.0f} s")
            entry["stamp"] = stamp
            apps.append(entry)
        except Exception as e:
            log(f"{name} : publication ratée : {e}")
            if before and os.path.isfile(path):
                apps.append(before)  # la version publiée avant reste disponible

    catalogue = {"format": 1, "by": run(["scutil", "--get", "ComputerName"]).stdout.strip() or "Mac",
                 "updated": datetime.datetime.now().astimezone().isoformat(timespec="seconds"), "apps": apps}
    tmp = os.path.join(CACHE, "catalogue.json")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(catalogue, f, ensure_ascii=False, indent=1)
    shutil.move(tmp, os.path.join(DEST, "catalogue.json"))

    # Ce qui n'est plus publié quitte le dossier.
    keep = {a["archive"] for a in apps} | {a.get("icon") for a in apps if a.get("icon")}
    for sub in ("apps", "icons"):
        for n in os.listdir(os.path.join(DEST, sub)):
            if f"{sub}/{n}" not in keep and not n.startswith("."):
                os.remove(os.path.join(DEST, sub, n))
                log(f"retiré du dossier publié : {sub}/{n}")
    log(f"catalogue publié dans {DEST} : {', '.join(a['name'] for a in apps) or 'vide'}")
    return 0


if __name__ == "__main__":
    log("=== publication de la Boutique")
    sys.exit(main())
