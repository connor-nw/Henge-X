#!/bin/bash
# La Boutique de Zereth sur ce Mac, à chaque compilation : arrête l'ancien service du réseau local s'il tourne encore,
# refait le lanceur « Zereth Boutique » si sa source a changé (lanceurs-silencieux.sh), puis l'ouvre : il publie dans
# iCloud Drive ce qui a changé (publier-boutique.py ; journal henge-journaux/boutique.txt).
A="$HOME/Claude-atelier"; S="fr.connor.zereth.boutique"; P="$HOME/Library/LaunchAgents/$S.plist"
if [ -f "$P" ]; then
  launchctl bootout "gui/$(id -u)/$S" 2>/dev/null
  pkill -f "_zereth-boutique._tcp" 2>/dev/null
  rm -f "$P"
  echo "Boutique : ancien service du réseau local arrêté"
fi
bash "$A/lanceurs-silencieux.sh" boutique
open -g "$A/Lanceurs/Zereth Boutique.app" && echo "Boutique : publication lancée (journal boutique.txt)"
