-- Zereth Boutique : publie la Boutique de Zereth dans iCloud Drive (publier-boutique.py).
-- Double-clic : republie ce qui a changé. Apps déposées sur son icône : ajoutées à la Boutique, puis publiées.
on run
	my publier("")
end run

on open lesApps
	set chemins to ""
	repeat with a in lesApps
		set chemins to chemins & " " & quoted form of (POSIX path of a)
	end repeat
	my publier(" --add" & chemins)
end open

on publier(options)
	do shell script "mkdir -p \"$HOME/Claude-atelier/henge-journaux\"; /usr/bin/python3 \"$HOME/Claude-atelier/publier-boutique.py\"" & options & " >> \"$HOME/Claude-atelier/henge-journaux/boutique.txt\" 2>&1 || true"
end publier
