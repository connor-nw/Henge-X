#!/bin/bash
# Installe la Boutique de Zereth comme service de l'utilisateur (launchd, fr.connor.zereth.boutique) : elle démarre
# avec la session et redémarre si elle s'arrête. Relancée à chaque compilation pour prendre la dernière version du
# serveur. Journal du serveur : ~/Claude-atelier/henge-journaux/boutique.txt
set -u
A="$HOME/Claude-atelier"; L="fr.connor.zereth.boutique"; P="$HOME/Library/LaunchAgents/$L.plist"
mkdir -p "$HOME/Library/LaunchAgents" "$A/Boutique" "$A/henge-journaux"
cat > "$P" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$L</string>
	<key>ProgramArguments</key>
	<array><string>/usr/bin/python3</string><string>-u</string><string>$A/boutique-serveur/boutique-zereth.py</string></array>
	<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>StandardOutPath</key><string>$A/henge-journaux/boutique.txt</string>
	<key>StandardErrorPath</key><string>$A/henge-journaux/boutique.txt</string>
</dict>
</plist>
PL
launchctl bootout "gui/$(id -u)/$L" 2>/dev/null
launchctl bootstrap "gui/$(id -u)" "$P" && echo "Boutique : service démarré" || echo "Boutique : le service n'a pas démarré"
