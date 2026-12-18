#!/bin/bash
# Prépare dans le dossier donné (par défaut ~/HengeX-build/wow-seed) ce qu'il faut à World of Warcraft (Retail) pour
# démarrer dans Zereth : le client Mac (sa partie arm64, telle quelle), .build.info, Data/config et le dossier _retail_
# (.flavor.info, add-ons, polices, WTF et Config.wtf sans ce qui dépend de l'écran du Mac). Le jeu télécharge le reste
# de ses données depuis Blizzard en jouant. Utilisé par copier-wow-henge.sh (câble) et par la Boutique (iCloud Drive).
set -euo pipefail
WOW="/Applications/World of Warcraft"
S="${1:-$HOME/HengeX-build/wow-seed}"
T="$S.tmp"
rm -rf "$T"; mkdir -p "$T/Library/spgames" "$T/Documents/Data" "$T/Documents/_retail_"
lipo "$WOW/_retail_/World of Warcraft.app/Contents/MacOS/World of Warcraft" -thin arm64 -output "$T/Library/spgames/wow-retail"
printf '%s' "$(id -un)" > "$T/Library/spidentity"
cp "$WOW/.build.info" "$T/Documents/.build.info"
cp -cR "$WOW/Data/config" "$T/Documents/Data/config"
cp "$WOW/_retail_/.flavor.info" "$T/Documents/_retail_/.flavor.info"
# La configuration du Mac : add-ons, polices, WTF (comptes, SavedVariables, raccourcis, macros) et Config.wtf
# (graphismes, gamma, son, etc.), sans ce qui dépend de l'écran du Mac (gx*, résolution, échelle de l'interface,
# échelle de rendu, remise à 50 % comme Slashplayed sur iPhone).
R="$WOW/_retail_"
mkdir -p "$T/Documents/_retail_/Interface"
cp -cR "$R/Interface/AddOns" "$T/Documents/_retail_/Interface/AddOns"
[ -d "$R/Fonts" ] && cp -cR "$R/Fonts" "$T/Documents/_retail_/Fonts"
cp -cR "$R/WTF" "$T/Documents/_retail_/WTF"
grep -v -i -E '^SET (gx[A-Za-z]*|renderScale|uiScale|useUiScale|hwDetect|hwPCF|windowResizeLock) ' "$R/WTF/Config.wtf" > "$T/Documents/_retail_/WTF/Config.wtf"
printf 'SET renderScale "0.5"\n' >> "$T/Documents/_retail_/WTF/Config.wtf"
grep -q -i '^SET playIntroMovie ' "$T/Documents/_retail_/WTF/Config.wtf" || printf 'SET playIntroMovie "99"\n' >> "$T/Documents/_retail_/WTF/Config.wtf"
find "$T" -name .DS_Store -delete
rm -rf "$S"; mv "$T" "$S"
echo "add-ons : $(ls "$S/Documents/_retail_/Interface/AddOns" | wc -l | tr -d ' '), fichiers WTF : $(find "$S/Documents/_retail_/WTF" -type f | wc -l | tr -d ' ')"
