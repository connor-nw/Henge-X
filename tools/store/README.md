# The Store's Mac side

Zereth's Store (Dock › Store) reads a folder of the user's own in iCloud Drive, where a Mac publishes apps. The
iPhone gets them wherever it reaches iCloud, with the Mac off; there is no server.

- `publier-boutique.py` — publishes into `iCloud Drive/Zereth Boutique` (or the folder in `ZERETH_BOUTIQUE`) the
  apps in `~/Claude-atelier/Boutique` (an `.app`, or a symbolic link to one in /Applications) and what World of
  Warcraft needs to start (`preparer-wow-seed.sh`): one Apple Archive per app (`apps/<id>.aar`, LZFSE, links and
  permissions kept, which iCloud Drive doesn't keep inside an `.app`), its icon (`icons/<id>.png`) and
  `catalogue.json`. Only what changed is archived again. `--add A.app…` and `--remove A.app` change the list first.
- `zereth-boutique.applescript` — the « Zereth Boutique » launcher (an applet with no window): a double-click
  publishes, apps dropped on its icon are added and published.
- `installer-boutique.sh` — run by the build cycle: stops the earlier local-network service if it still runs,
  remakes the launcher when its source changed, installs a launchd agent that opens it when Battle.net updates World
  of Warcraft on the Mac (it watches `.build.info` and the game's program; the publisher waits until the update is
  over), and opens it.
- `preparer-wow-seed.sh` — the game's first files: the client's arm64 slice, `.build.info`, `Data/config`, and
  `_retail_` with the add-ons, fonts, WTF and a `Config.wtf` without what depends on the Mac's screen.

On the iPhone, `StoreClient.swift` keeps the folder chosen once in the Files app's picker (a bookmark), reads the
catalogue, has iOS download an archive when it is asked for (a coordinated read), unpacks it out of sight and moves it
whole into Mac Apps (the game: into `Documents/WoW-seed`, taken in when it starts). Removing an app is Settings › Apps'.
