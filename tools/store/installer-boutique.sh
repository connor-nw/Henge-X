#!/bin/bash
# La Boutique de Zereth sur ce Mac, à chaque compilation : arrête l'ancien service du réseau local s'il tourne encore,
# refait le lanceur « Zereth Boutique » si sa source a changé (lanceurs-silencieux.sh), installe le service qui le
# rouvre quand Battle.net met World of Warcraft à jour (launchd surveille .build.info et le programme du jeu), puis
# l'ouvre : il publie dans iCloud Drive ce qui a changé (publier-boutique.py ; journal henge-journaux/boutique.txt).
A="$HOME/Claude-atelier"; S="fr.connor.zereth.boutique"; P="$HOME/Library/LaunchAgents/$S.plist"
if [ -f "$P" ]; then
  launchctl bootout "gui/$(id -u)/$S" 2>/dev/null
  pkill -f "_zereth-boutique._tcp" 2>/dev/null
  rm -f "$P"
  echo "Boutique : ancien service du réseau local arrêté"
fi
bash "$A/lanceurs-silencieux.sh" boutique

W="fr.connor.zereth.boutique-wow"; WP="$HOME/Library/LaunchAgents/$W.plist"; WOW="/Applications/World of Warcraft"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$WP.new" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$W</string>
	<key>ProgramArguments</key>
	<array><string>/usr/bin/open</string><string>-g</string><string>$A/Lanceurs/Zereth Boutique.app</string></array>
	<key>WatchPaths</key>
	<array><string>$WOW/.build.info</string><string>$WOW/_retail_/World of Warcraft.app/Contents/MacOS</string></array>
	<key>ThrottleInterval</key><integer>120</integer>
</dict>
</plist>
PL
if ! cmp -s "$WP.new" "$WP"; then
  mv "$WP.new" "$WP"
  launchctl bootout "gui/$(id -u)/$W" 2>/dev/null
  launchctl bootstrap "gui/$(id -u)" "$WP" && echo "Boutique : publication automatique après les mises à jour de WoW installée" \
    || echo "Boutique : le service de publication automatique n'a pas démarré"
else
  rm -f "$WP.new"
  launchctl print "gui/$(id -u)/$W" >/dev/null 2>&1 || launchctl bootstrap "gui/$(id -u)" "$WP"
  echo "Boutique : publication automatique déjà en place"
fi
open -g "$A/Lanceurs/Zereth Boutique.app" && echo "Boutique : publication lancée (journal boutique.txt)"
