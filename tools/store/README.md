# The Store's Mac side

Zereth's Store (Dock › Store) gets apps from a Mac at home over the local network, never from the Internet.

- `boutique-zereth.py` — the Mac's server (Python 3, no packages): shares, read-only, the apps in
  `~/Claude-atelier/Boutique` (a copy of an `.app`, or a symbolic link to one in /Applications) and what
  World of Warcraft needs to start (`preparer-wow-seed.sh`). Bonjour `_zereth-boutique._tcp`, port 8790.
- `installer-boutique.sh` — makes it a launchd service of the user (`fr.connor.zereth.boutique`): it starts with
  the session and again if it stops. The build cycle runs it, so the service always has the latest server.
- `preparer-wow-seed.sh` — the game's first files: the client's arm64 slice, `.build.info`, `Data/config`, and
  `_retail_` with the add-ons, fonts, WTF and a `Config.wtf` without what depends on the Mac's screen.

On the iPhone, `StoreClient.swift` finds the Mac, reads `/catalogue`, then copies an app file by file
(`/manifest/<id>`, `/file/<id>/<path>` with Range to resume) out of sight, and moves it whole into Mac Apps
(the game: into `Documents/WoW-seed`, taken in when it starts). Removing an app is Settings › Apps'.
