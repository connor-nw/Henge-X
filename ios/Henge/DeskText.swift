import Foundation

/// The desk's words in the language chosen in Settings › General (English by default, dates included): the menu bar,
/// Files, the Downloads stack and Settings. Each line gives English, French, German, Spanish, Italian, Portuguese
/// (Brazil) and Japanese, in the order of `languages`.
enum DeskText {
    static let languageKey = "henge.desk.language"

    static let languages: [(id: String, name: String)] = [
        ("en", "English"), ("fr", "Français"), ("de", "Deutsch"), ("es", "Español"), ("it", "Italiano"),
        ("pt", "Português (Brasil)"), ("ja", "日本語"),
    ]

    static var language: String {
        let id = UserDefaults.standard.string(forKey: languageKey) ?? "en"
        return languages.contains { $0.id == id } ? id : "en"
    }

    static func setLanguage(_ id: String) {
        UserDefaults.standard.set(id, forKey: languageKey)
        HengeLog.log("desk", "language: \(id)")
        NotificationCenter.default.post(name: DeskTheme.changed, object: nil)
    }

    /// Dates in the chosen language, with the phone's region's ways (24-hour clock, day before month…).
    static var locale: Locale {
        let region = Locale.current.region?.identifier ?? "US"
        return Locale(identifier: (language == "pt" ? "pt" : language) + "_" + region)
    }

    static func t(_ key: String) -> String {
        guard let line = table[key] else { return key }
        let i = languages.firstIndex { $0.id == language } ?? 0
        return i < line.count ? line[i] : line[0]
    }

    /// "3 apps", "1 app"…
    static func apps(_ n: Int) -> String {
        n == 1 ? t("1 app") : t("%d apps").replacingOccurrences(of: "%d", with: "\(n)")
    }

    /// "3 items", "1 élément"…
    static func items(_ n: Int) -> String {
        n == 1 ? t("1 item") : t("%d items").replacingOccurrences(of: "%d", with: "\(n)")
    }

    private static let table: [String: [String]] = [
        // The browser, as Safari has its words.
        "Browser": ["Browser", "Navigateur", "Browser", "Navegador", "Browser", "Navegador", "ブラウザ"],
        "browser.search": ["Search or enter website name", "Rechercher ou saisir le nom d’un site",
                           "Suchbegriff oder Websitename eingeben", "Buscar o introducir nombre del sitio web",
                           "Cerca o inserisci il nome del sito web", "Buscar ou digitar o nome do site", "検索/Webサイト名入力"],
        "browser.searchFor": ["Search Google for “%@”", "Rechercher « %@ » sur Google", "„%@“ mit Google suchen",
                              "Buscar “%@” en Google", "Cerca “%@” con Google", "Buscar “%@” no Google", "Googleで“%@”を検索"],
        "Start Page": ["Start Page", "Page de démarrage", "Startseite", "Página de inicio", "Pagina iniziale", "Página Inicial",
                       "スタートページ"],
        "Frequently Visited": ["Frequently Visited", "Fréquemment consultés", "Häufig besucht", "Visitados con frecuencia",
                               "Visitati di frequente", "Visitados com frequência", "よく閲覧するサイト"],
        "Untitled": ["Untitled", "Sans titre", "Ohne Titel", "Sin título", "Senza titolo", "Sem título", "名称未設定"],
        "OK": ["OK", "OK", "OK", "Aceptar", "OK", "OK", "OK"],
        "Done": ["Done", "OK", "Fertig", "OK", "Fine", "OK", "完了"],
        // The desk's button's menu.
        "Touch": ["Touch", "Tactile", "Berührung", "Táctil", "Tocco", "Toque", "タッチ"],
        "Mouse": ["Mouse", "Souris", "Maus", "Ratón", "Mouse", "Mouse", "マウス"],
        "Exit Full Screen": ["Exit Full Screen", "Quitter le mode plein écran", "Vollbildmodus beenden", "Salir de pantalla completa",
                             "Esci da schermo intero", "Sair da Tela Cheia", "フルスクリーンを解除"],
        "browser.history": ["History", "Historique", "Verlauf", "Historial", "Cronologia", "Histórico", "履歴"],
        "browser.private": ["Private Browsing", "Navigation privée", "Privates Surfen", "Navegación privada",
                            "Navigazione privata", "Navegação Privada", "プライベートブラウズ"],
        "browser.matches": ["%1 of %2", "%1 sur %2", "%1 von %2", "%1 de %2", "%1 di %2", "%1 de %2", "%2件中%1件"],
        "Cancel": ["Cancel", "Annuler", "Abbrechen", "Cancelar", "Annulla", "Cancelar", "キャンセル"],
        "browser.error": ["The page couldn’t be opened.", "Impossible d’ouvrir la page.", "Die Seite konnte nicht geöffnet werden.",
                          "No se ha podido abrir la página.", "Impossibile aprire la pagina.", "Não foi possível abrir a página.",
                          "ページを開けません。"],
        // The desk and Files.
        "Files": ["Files", "Fichiers", "Dateien", "Archivos", "File", "Arquivos", "ファイル"],
        "Settings": ["Settings", "Réglages", "Einstellungen", "Ajustes", "Impostazioni", "Ajustes", "設定"],
        "Downloads": ["Downloads", "Téléchargements", "Downloads", "Descargas", "Download", "Downloads", "ダウンロード"],
        "Desktop": ["Desktop", "Bureau", "Schreibtisch", "Escritorio", "Scrivania", "Mesa", "デスクトップ"],
        "Documents": ["Documents", "Documents", "Dokumente", "Documentos", "Documenti", "Documentos", "書類"],
        "Favorites": ["Favorites", "Favoris", "Favoriten", "Favoritos", "Preferiti", "Favoritos", "よく使う項目"],
        "Name": ["Name", "Nom", "Name", "Nombre", "Nome", "Nome", "名前"],
        "Size": ["Size", "Taille", "Größe", "Tamaño", "Dimensione", "Tamanho", "サイズ"],
        "Date Modified": ["Date Modified", "Date de modification", "Änderungsdatum", "Fecha de modificación",
                          "Data di modifica", "Data de Modificação", "変更日"],
        "%d items": ["%d items", "%d éléments", "%d Objekte", "%d ítems", "%d elementi", "%d itens", "%d 項目"],
        "1 item": ["1 item", "1 élément", "1 Objekt", "1 ítem", "1 elemento", "1 item", "1 項目"],
        "This folder is empty": ["This folder is empty", "Ce dossier est vide", "Dieser Ordner ist leer",
                                 "Esta carpeta está vacía", "Questa cartella è vuota", "Esta pasta está vazia",
                                 "このフォルダは空です"],
        "No items": ["No items", "Aucun élément", "Keine Objekte", "Ningún ítem", "Nessun elemento", "Nenhum item",
                     "項目がありません"],
        "Open in Files": ["Open in Files", "Ouvrir dans Fichiers", "In „Dateien“ öffnen", "Abrir en Archivos",
                          "Apri in File", "Abrir no Arquivos", "“ファイル”で開く"],

        // Settings' pages.
        "General": ["General", "Général", "Allgemein", "General", "Generali", "Geral", "一般"],
        "Appearance": ["Appearance", "Apparence", "Erscheinungsbild", "Apariencia", "Aspetto", "Aparência", "外観"],
        "Wallpaper": ["Wallpaper", "Fond d’écran", "Hintergrundbild", "Fondo de pantalla", "Sfondo", "Papel de Parede",
                      "壁紙"],
        "Mac Apps": ["Mac Apps", "Apps Mac", "Mac-Apps", "Apps de Mac", "App Mac", "Apps do Mac", "Macアプリ"],
        "Apps": ["Apps", "Apps", "Apps", "Apps", "App", "Apps", "アプリ"],
        "Store": ["Store", "Boutique", "Store", "Tienda", "Store", "Loja", "ストア"],
        "Get": ["Get", "Obtenir", "Laden", "Obtener", "Ottieni", "Obter", "入手"],
        "Open": ["Open", "Ouvrir", "Öffnen", "Abrir", "Apri", "Abrir", "開く"],
        "Update": ["Update", "Mettre à jour", "Aktualisieren", "Actualizar", "Aggiorna", "Atualizar", "アップデート"],
        "Try Again": ["Try Again", "Réessayer", "Erneut versuchen", "Reintentar", "Riprova", "Tentar de novo", "再試行"],
        "Game": ["Game", "Jeu", "Spiel", "Juego", "Gioco", "Jogo", "ゲーム"],
        "App": ["App", "App", "App", "App", "App", "App", "アプリ"],
        "Installed": ["Installed", "Installé", "Installiert", "Instalado", "Installato", "Instalado", "インストール済み"],
        "Copy stopped": ["Download stopped: try again", "Téléchargement interrompu : réessayez", "Laden unterbrochen: erneut versuchen",
                         "Descarga interrumpida: reintenta", "Download interrotto: riprova", "Download interrompido: tente de novo",
                         "ダウンロードが中断されました：再試行してください"],
        "1 app": ["1 app", "1 app", "1 App", "1 app", "1 app", "1 app", "1個のアプリ"],
        "%d apps": ["%d apps", "%d apps", "%d Apps", "%d apps", "%d app", "%d apps", "%d個のアプリ"],
        "Choose Folder…": ["Choose Folder…", "Choisir le dossier…", "Ordner wählen …", "Elegir carpeta…", "Scegli cartella…",
                           "Escolher pasta…", "フォルダを選択…"],
        "Change Folder…": ["Change Folder…", "Changer de dossier…", "Ordner ändern …", "Cambiar carpeta…", "Cambia cartella…",
                           "Alterar pasta…", "フォルダを変更…"],
        "Downloading…": ["Downloading…", "Téléchargement…", "Laden …", "Descargando…", "Download…", "Baixando…", "ダウンロード中…"],
        "store.nofolder": ["Choose your Store folder, in iCloud Drive or another place of the Files app.",
                           "Choisissez le dossier de votre Boutique, dans iCloud Drive ou un autre emplacement de Fichiers.",
                           "Wählen Sie den Ordner Ihres Stores, in iCloud Drive oder an einem anderen Ort der Dateien-App.",
                           "Elige la carpeta de tu tienda, en iCloud Drive o en otra ubicación de Archivos.",
                           "Scegli la cartella del tuo Store, in iCloud Drive o in un’altra posizione di File.",
                           "Escolha a pasta da sua Loja, no iCloud Drive ou em outro local do app Arquivos.",
                           "ストアのフォルダを、iCloud Driveまたは「ファイル」の別の場所から選択してください。"],
        "store.reading": ["Reading %@…", "Lecture de %@…", "%@ wird gelesen …", "Leyendo %@…", "Lettura di %@…", "Lendo %@…",
                          "%@を読み込み中…"],
        "store.nocatalogue": ["%@ has no catalogue yet: publish the Store from the Mac.",
                              "%@ n’a pas encore de catalogue : publiez la Boutique depuis le Mac.",
                              "%@ hat noch keinen Katalog: Veröffentlichen Sie den Store vom Mac aus.",
                              "%@ aún no tiene catálogo: publica la tienda desde el Mac.",
                              "%@ non ha ancora un catalogo: pubblica lo Store dal Mac.",
                              "%@ ainda não tem catálogo: publique a Loja pelo Mac.",
                              "%@にはまだカタログがありません。Macからストアを公開してください。"],
        "store.unreadable": ["%@ can’t be read right now: check the connection.",
                             "%@ est illisible pour le moment : vérifiez la connexion.",
                             "%@ kann gerade nicht gelesen werden: Prüfen Sie die Verbindung.",
                             "No se puede leer %@ ahora: comprueba la conexión.",
                             "Impossibile leggere %@ ora: controlla la connessione.",
                             "Não é possível ler %@ agora: verifique a conexão.",
                             "%@を読み込めません。接続を確認してください。"],
        "store.empty": ["The Store has no apps yet.", "La Boutique n’a encore aucune app.", "Der Store hat noch keine Apps.",
                        "La tienda aún no tiene apps.", "Lo Store non ha ancora app.", "A Loja ainda não tem apps.",
                        "ストアにはまだアプリがありません。"],
        "store.progress": ["%a of %b", "%a sur %b", "%a von %b", "%a de %b", "%a di %b", "%a de %b", "%a / %b"],
        "store.footnote": ["The Store is a folder of yours in iCloud Drive: your Mac publishes apps and World of Warcraft into it, and this iPhone gets them wherever it is, even with the Mac off. To remove an app: Settings › Apps.",
                           "La Boutique est un dossier à vous dans iCloud Drive : le Mac y publie ses apps et World of Warcraft, et cet iPhone les récupère où qu’il soit, même Mac éteint. Pour supprimer une app : Réglages › Apps.",
                           "Der Store ist ein Ordner von Ihnen in iCloud Drive: Ihr Mac veröffentlicht dort Apps und World of Warcraft, und dieses iPhone lädt sie überall, auch wenn der Mac aus ist. Eine App entfernen: Einstellungen › Apps.",
                           "La tienda es una carpeta tuya en iCloud Drive: el Mac publica en ella apps y World of Warcraft, y este iPhone las obtiene esté donde esté, incluso con el Mac apagado. Para eliminar una app: Ajustes › Apps.",
                           "Lo Store è una tua cartella in iCloud Drive: il Mac vi pubblica le app e World of Warcraft, e questo iPhone le scarica ovunque si trovi, anche a Mac spento. Per rimuovere un’app: Impostazioni › App.",
                           "A Loja é uma pasta sua no iCloud Drive: o Mac publica nela apps e o World of Warcraft, e este iPhone os obtém onde estiver, mesmo com o Mac desligado. Para apagar um app: Ajustes › Apps.",
                           "ストアはiCloud Drive上のあなたのフォルダです。MacがアプリとWorld of Warcraftを公開し、このiPhoneはMacの電源が切れていてもどこからでも入手できます。アプリを削除するには：設定 › アプリ。"],
        "Delete": ["Delete", "Supprimer", "Löschen", "Eliminar", "Elimina", "Apagar", "削除"],
        "game.delete.title": ["Delete World of Warcraft?", "Supprimer World of Warcraft ?", "World of Warcraft löschen?",
                              "¿Eliminar World of Warcraft?", "Eliminare World of Warcraft?", "Apagar o World of Warcraft?",
                              "World of Warcraftを削除しますか？"],
        "game.delete.message": ["The game, the data it downloaded, its settings and add-ons are removed from this iPhone. To play again, copy it from the Mac.",
                                "Le jeu, les données qu’il a téléchargées, ses réglages et ses add-ons sont supprimés de cet iPhone. Pour rejouer, copiez-le depuis le Mac.",
                                "Das Spiel, seine geladenen Daten, Einstellungen und Add-ons werden von diesem iPhone entfernt. Zum erneuten Spielen vom Mac kopieren.",
                                "El juego, los datos que descargó, sus ajustes y sus add-ons se eliminan de este iPhone. Para volver a jugar, cópialo desde el Mac.",
                                "Il gioco, i dati scaricati, le impostazioni e gli add-on vengono rimossi da questo iPhone. Per giocare di nuovo, copialo dal Mac.",
                                "O jogo, os dados baixados, os ajustes e os add-ons são apagados deste iPhone. Para jogar de novo, copie-o do Mac.",
                                "ゲーム、ダウンロードしたデータ、設定とアドオンがこのiPhoneから削除されます。もう一度遊ぶにはMacからコピーしてください。"],
        "JIT": ["JIT", "JIT", "JIT", "JIT", "JIT", "JIT", "JIT"],
        "Calendar": ["Calendar", "Calendrier", "Kalender", "Calendario", "Calendario", "Calendário", "カレンダー"],
        "Notes": ["Notes", "Notes", "Notizen", "Notas", "Note", "Notas", "メモ"],
        "Passwords": ["Passwords", "Mots de passe", "Passwörter", "Contraseñas", "Password", "Senhas", "パスワード"],
        "Photos": ["Photos", "Photos", "Fotos", "Fotos", "Foto", "Fotos", "写真"],
        "Library": ["Library", "Photothèque", "Mediathek", "Fototeca", "Libreria", "Fototeca", "ライブラリ"],
        "Albums": ["Albums", "Albums", "Alben", "Álbumes", "Album", "Álbuns", "アルバム"],
        "Copy to Downloads": ["Copy to Downloads", "Copier dans Téléchargements", "In Downloads kopieren", "Copiar en Descargas", "Copia in Download", "Copiar para Downloads", "ダウンロードにコピー"],
        "photos.denied": ["Allow Zereth to see your photos in the iPhone’s Settings › Apps › Zereth › Photos.", "Autorise Zereth à voir tes photos dans les Réglages de l’iPhone › Apps › Zereth › Photos.", "Erlaube Zereth den Zugriff auf deine Fotos in den iPhone-Einstellungen › Apps › Zereth › Fotos.", "Permite que Zereth vea tus fotos en los Ajustes del iPhone › Apps › Zereth › Fotos.", "Consenti a Zereth di vedere le tue foto nelle Impostazioni dell’iPhone › App › Zereth › Foto.", "Permita que o Zereth veja suas fotos nos Ajustes do iPhone › Apps › Zereth › Fotos.", "iPhoneの「設定」›「アプリ」›「Zereth」›「写真」で、Zerethに写真へのアクセスを許可してください。"],
        "photos.empty": ["No photos", "Aucune photo", "Keine Fotos", "No hay fotos", "Nessuna foto", "Nenhuma foto", "写真なし"],
        "Logins": ["Logins", "Identifiants", "Anmeldedaten", "Inicios de sesión", "Credenziali", "Logins", "ログイン情報"],
        "With a verification code": ["With a verification code", "Avec un code de vérification", "Mit Bestätigungscode", "Con código de verificación", "Con codice di verifica", "Com código de verificação", "確認コード付き"],
        "Copied on": ["Copied on", "Copiés le", "Kopiert am", "Copiados el", "Copiate il", "Copiados em", "コピー日時"],
        "No passwords": ["No passwords", "Aucun mot de passe", "Keine Passwörter", "Ninguna contraseña", "Nessuna password", "Nenhuma senha", "パスワードなし"],
        "Delete This Copy": ["Delete This Copy", "Supprimer cette copie", "Diese Kopie löschen", "Eliminar esta copia", "Elimina questa copia", "Apagar esta cópia", "このコピーを削除"],
        "Click again to delete": ["Click again to delete", "Clique encore pour supprimer", "Zum Löschen erneut klicken", "Haz clic otra vez para eliminar", "Fai di nuovo clic per eliminare", "Clique de novo para apagar", "もう一度クリックで削除"],
        "passwords.howto": ["To copy them or bring the copy up to date: on the iPhone, open Passwords, tap …, Export Data to Another App, and choose Zereth.", "Pour les copier ou mettre la copie à jour : sur l’iPhone, ouvre Mots de passe, touche …, Exporter les données vers une autre app, et choisis Zereth.", "Zum Kopieren oder Aktualisieren: Öffne auf dem iPhone Passwörter, tippe auf …, Daten in eine andere App exportieren, und wähle Zereth.", "Para copiarlas o actualizar la copia: en el iPhone, abre Contraseñas, toca …, Exportar datos a otra app, y elige Zereth.", "Per copiarle o aggiornare la copia: sull’iPhone, apri Password, tocca …, Esporta dati in un’altra app, e scegli Zereth.", "Para copiá-las ou atualizar a cópia: no iPhone, abra Senhas, toque em …, Exportar Dados para Outro App, e escolha Zereth.", "コピーまたは更新するには、iPhoneで「パスワード」を開き、「…」›「データを別のアプリに書き出す」からZerethを選びます。"],
        "passwords.footnote": ["Encrypted on this iPhone, behind Face ID. A password changed in Passwords isn’t changed here until the next export. Passkeys aren’t copied.", "Chiffrés sur cet iPhone, derrière Face ID. Un mot de passe modifié dans Mots de passe ne l’est ici qu’après un nouvel export. Les clés d’identification ne sont pas copiées.", "Auf diesem iPhone verschlüsselt, hinter Face ID. Änderungen in Passwörter erscheinen hier erst nach dem nächsten Export. Passkeys werden nicht kopiert.", "Cifradas en este iPhone, tras Face ID. Un cambio en Contraseñas no llega aquí hasta la siguiente exportación. Las llaves de acceso no se copian.", "Cifrate su questo iPhone, dietro Face ID. Una modifica in Password arriva qui solo con l’esportazione successiva. Le passkey non vengono copiate.", "Criptografadas neste iPhone, atrás do Face ID. Uma mudança em Senhas só chega aqui na próxima exportação. As chaves-senha não são copiadas.", "このiPhoneで暗号化され、Face IDで保護されます。「パスワード」での変更は次の書き出しまで反映されません。パスキーはコピーされません。"],
        "passwords.reason": ["fill a password in the page", "remplir un mot de passe dans la page", "ein Passwort in die Seite einzusetzen", "rellenar una contraseña en la página", "inserire una password nella pagina", "preencher uma senha na página", "ページにパスワードを入力"],
        "passwords.received": ["%d logins copied. Zereth offers them in the sign-in fields of its pages.", "%d identifiants copiés. Zereth les propose dans les champs de connexion de ses pages.", "%d Anmeldedaten kopiert. Zereth bietet sie in den Anmeldefeldern seiner Seiten an.", "%d inicios de sesión copiados. Zereth los ofrece en los campos de acceso de sus páginas.", "%d credenziali copiate. Zereth le propone nei campi di accesso delle sue pagine.", "%d logins copiados. O Zereth os oferece nos campos de login das suas páginas.", "%d件のログイン情報をコピーしました。Zerethのページのサインイン欄に表示されます。"],
        "passwords.none": ["The export had no password for a website.", "L’export ne contenait aucun mot de passe de site.", "Der Export enthielt kein Website-Passwort.", "La exportación no tenía contraseñas de sitios web.", "L’esportazione non conteneva password di siti web.", "A exportação não tinha senhas de sites.", "書き出しにWebサイトのパスワードがありませんでした。"],
        "passwords.failed": ["The passwords couldn’t be copied. Try the export again.", "Les mots de passe n’ont pas pu être copiés. Recommence l’export.", "Die Passwörter konnten nicht kopiert werden. Versuche den Export erneut.", "No se han podido copiar las contraseñas. Vuelve a exportarlas.", "Impossibile copiare le password. Riprova l’esportazione.", "Não foi possível copiar as senhas. Exporte de novo.", "パスワードをコピーできませんでした。もう一度書き出してください。"],
        "Memory": ["Memory", "Mémoire", "Speicher", "Memoria", "Memoria", "Memória", "メモリ"],
        "Log": ["Log", "Journal", "Protokoll", "Registro", "Registro", "Registro", "ログ"],

        // General.
        "general.description": ["Manage the desk’s language and see information about Zereth and this iPhone.",
                                "Gérez la langue du bureau et consultez les informations sur Zereth et cet iPhone.",
                                "Verwalten Sie die Sprache des Schreibtischs und sehen Sie Informationen zu Zereth und diesem iPhone.",
                                "Gestiona el idioma del escritorio y consulta información sobre Zereth y este iPhone.",
                                "Gestisci la lingua della scrivania e consulta le informazioni su Zereth e su questo iPhone.",
                                "Gerencie o idioma da mesa e veja informações sobre o Zereth e este iPhone.",
                                "デスクトップの言語を管理し、ZerethとこのiPhoneの情報を確認します。"],
        "Search": ["Search", "Rechercher", "Suchen", "Buscar", "Cerca", "Buscar", "検索"],
        "About": ["About", "Informations", "Info", "Información", "Info", "Sobre", "情報"],
        "about.credits": ["Zereth is built on Henge by Leviidev and Henge X by iamgasgass, under the GPL 2.0 or later. Games run with Slashplayed by Straw Dynamics, under the MIT license.",
                          "Zereth repose sur Henge de Leviidev et Henge X d’iamgasgass, sous licence GPL 2.0 ou ultérieure. Les jeux tournent avec Slashplayed de Straw Dynamics, sous licence MIT.",
                          "Zereth basiert auf Henge von Leviidev und Henge X von iamgasgass, unter der GPL 2.0 oder neuer. Spiele laufen mit Slashplayed von Straw Dynamics, unter der MIT-Lizenz.",
                          "Zereth se basa en Henge de Leviidev y Henge X de iamgasgass, bajo la GPL 2.0 o posterior. Los juegos funcionan con Slashplayed de Straw Dynamics, bajo la licencia MIT.",
                          "Zereth si basa su Henge di Leviidev e Henge X di iamgasgass, con licenza GPL 2.0 o successiva. I giochi girano con Slashplayed di Straw Dynamics, con licenza MIT.",
                          "O Zereth se baseia no Henge, de Leviidev, e no Henge X, de iamgasgass, sob a GPL 2.0 ou posterior. Os jogos rodam com o Slashplayed, da Straw Dynamics, sob a licença MIT.",
                          "ZerethはLeviidevのHengeとiamgasgassのHenge X（GPL 2.0以降）をもとに作られています。ゲームはStraw DynamicsのSlashplayed（MITライセンス）で動作します。"],
        "Language & Region": ["Language & Region", "Langue et région", "Sprache & Region", "Idioma y región", "Lingua e regione",
                              "Idioma e Região", "言語と地域"],
        "language.note": ["The language of the desk, of its windows and of the menu bar’s date.",
                          "La langue du bureau, de ses fenêtres et de la date de la barre des menus.",
                          "Die Sprache des Schreibtischs, seiner Fenster und des Datums in der Menüleiste.",
                          "El idioma del escritorio, de sus ventanas y de la fecha de la barra de menús.",
                          "La lingua della scrivania, delle sue finestre e della data nella barra dei menu.",
                          "O idioma da mesa, das suas janelas e da data na barra de menus.",
                          "デスクトップ、ウインドウ、メニューバーの日付の言語です。"],
        "Model": ["Model", "Modèle", "Modell", "Modelo", "Modello", "Modelo", "モデル"],
        "Language": ["Language", "Langue", "Sprache", "Idioma", "Lingua", "Idioma", "言語"],

        // Appearance.
        "Appearance mode": ["Appearance", "Mode d’apparence", "Erscheinungsbild", "Apariencia", "Aspetto", "Aparência",
                            "外観モード"],
        "Light": ["Light", "Clair", "Hell", "Claro", "Chiaro", "Claro", "ライト"],
        "Dark": ["Dark", "Sombre", "Dunkel", "Oscuro", "Scuro", "Escuro", "ダーク"],
        "Auto": ["Auto", "Automatique", "Automatisch", "Automático", "Automatico", "Automático", "自動"],
        "Liquid Glass": ["Liquid Glass", "Liquid Glass", "Liquid Glass", "Liquid Glass", "Liquid Glass", "Liquid Glass",
                         "Liquid Glass"],
        "Clear": ["Clear", "Transparent", "Klar", "Transparente", "Trasparente", "Transparente", "クリア"],
        "Tinted": ["Tinted", "Teinté", "Getönt", "Tintado", "Colorato", "Colorido", "色付き"],
        "glass.footnote": ["The Dock and the menus, from clear (the wallpaper shows through) to tinted (easiest to read).",
                           "Le Dock et les menus, de transparent (le fond d’écran se voit au travers) à teinté (plus lisible).",
                           "Dock und Menüs, von klar (das Hintergrundbild scheint durch) bis getönt (am besten lesbar).",
                           "El Dock y los menús, de transparente (se ve el fondo de pantalla) a tintado (más legible).",
                           "Il Dock e i menu, da trasparente (lo sfondo si vede attraverso) a colorato (più leggibile).",
                           "O Dock e os menus, de transparente (o papel de parede aparece) a colorido (mais legível).",
                           "Dockとメニューを、クリア（壁紙が透けて見える）から色付き（最も読みやすい）まで調整します。"],
        "appearance.auto.note": ["Auto follows the iPhone.", "Automatique suit l’iPhone.", "Automatisch folgt dem iPhone.",
                                 "Automático sigue al iPhone.", "Automatico segue l’iPhone.", "Automático segue o iPhone.",
                                 "自動はiPhoneに合わせます。"],

        // Wallpaper.
        "iPhone": ["iPhone", "iPhone", "iPhone", "iPhone", "iPhone", "iPhone", "iPhone"],
        "Zereth": ["Zereth", "Zereth", "Zereth", "Zereth", "Zereth", "Zereth", "Zereth"],
        "Your Photos": ["Your Photos", "Vos photos", "Deine Fotos", "Tus fotos", "Le tue foto", "Suas Fotos", "あなたの写真"],
        "Add Photo…": ["Add Photo…", "Ajouter une photo…", "Foto hinzufügen …", "Añadir foto…", "Aggiungi foto…",
                       "Adicionar Foto…", "写真を追加…"],
        "Photo": ["Photo", "Photo", "Foto", "Foto", "Foto", "Foto", "写真"],
        "wallpaper.iphone.note": ["Light or dark with the appearance", "Clair ou sombre selon l’apparence",
                                  "Hell oder dunkel je nach Erscheinungsbild", "Claro u oscuro según la apariencia",
                                  "Chiaro o scuro in base all’aspetto", "Claro ou escuro conforme a aparência",
                                  "外観に合わせてライトまたはダーク"],
        "crepuscule": ["Dusk", "Crépuscule", "Dämmerung", "Crepúsculo", "Crepuscolo", "Crepúsculo", "薄暮"],
        "nacre": ["Pearl", "Nacre", "Perlmutt", "Nácar", "Madreperla", "Madrepérola", "真珠"],
        "lagon": ["Lagoon", "Lagon", "Lagune", "Laguna", "Laguna", "Lagoa", "ラグーン"],
        "graphite": ["Graphite", "Graphite", "Graphit", "Grafito", "Grafite", "Grafite", "グラファイト"],
        "aurore": ["Aurora", "Aurore", "Polarlicht", "Aurora", "Aurora", "Aurora", "オーロラ"],
        "opens.iphone": ["Opens on the iPhone.", "S’ouvre sur l’iPhone.", "Öffnet sich auf dem iPhone.",
                         "Se abre en el iPhone.", "Si apre sull’iPhone.", "Abre no iPhone.", "iPhoneで開きます。"],

        // Mac Apps.
        "Apps in the Dock": ["Apps in the Dock", "Apps dans le Dock", "Apps im Dock", "Apps en el Dock", "App nel Dock",
                             "Apps no Dock", "Dock内のアプリ"],
        "No Mac apps": ["No Mac apps", "Aucune app Mac", "Keine Mac-Apps", "No hay apps de Mac", "Nessuna app Mac",
                        "Nenhum app do Mac", "Macアプリはありません"],
        "apps.footnote": ["+ adds a .dmg or an .app from the iPhone; − removes the selected app.",
                          "+ ajoute un .dmg ou une .app depuis l’iPhone ; − supprime l’app sélectionnée.",
                          "+ fügt eine .dmg- oder .app-Datei vom iPhone hinzu, − entfernt die ausgewählte App.",
                          "+ añade un .dmg o una .app desde el iPhone; − elimina la app seleccionada.",
                          "+ aggiunge un .dmg o un’app .app dall’iPhone; − rimuove l’app selezionata.",
                          "+ adiciona um .dmg ou um .app do iPhone; − remove o app selecionado.",
                          "＋でiPhoneから.dmgまたは.appを追加し、−で選択したアプリを削除します。"],

        // JIT.
        "Pairing file": ["Pairing file", "Fichier d’appairage", "Kopplungsdatei", "Archivo de emparejamiento",
                         "File di abbinamento", "Arquivo de emparelhamento", "ペアリングファイル"],
        "Made on this iPhone": ["Made on this iPhone", "Créé sur cet iPhone", "Auf diesem iPhone erstellt",
                                "Creado en este iPhone", "Creato su questo iPhone", "Criado neste iPhone",
                                "このiPhoneで作成"],
        "Imported": ["Imported", "Importé", "Importiert", "Importado", "Importato", "Importado", "読み込み済み"],
        "None": ["None", "Aucun", "Keine", "Ninguno", "Nessuno", "Nenhum", "なし"],
        "Set Up JIT…": ["Set Up JIT…", "Configurer le JIT…", "JIT einrichten …", "Configurar JIT…", "Configura JIT…",
                        "Configurar JIT…", "JITを設定…"],
        "jit.footnote": ["Helium, World of Warcraft and the other Mac apps turn on JIT in their own process with this pairing file, through LocalDevVPN.",
                         "Helium, World of Warcraft et les autres apps Mac activent le JIT dans leur propre processus avec ce fichier d’appairage, via LocalDevVPN.",
                         "Helium, World of Warcraft und die anderen Mac-Apps aktivieren JIT in ihrem eigenen Prozess mit dieser Kopplungsdatei, über LocalDevVPN.",
                         "Helium, World of Warcraft y las demás apps de Mac activan JIT en su propio proceso con este archivo de emparejamiento, a través de LocalDevVPN.",
                         "Helium, World of Warcraft e le altre app Mac attivano il JIT nel proprio processo con questo file di abbinamento, tramite LocalDevVPN.",
                         "Helium, World of Warcraft e os outros apps do Mac ativam o JIT no próprio processo com este arquivo de emparelhamento, via LocalDevVPN.",
                         "Helium、World of Warcraft、その他のMacアプリは、このペアリングファイルとLocalDevVPNを使って、それぞれのプロセスでJITを有効にします。"],

        // Memory.
        "Extended addressing": ["Extended addressing", "Adressage étendu", "Erweiterte Adressierung",
                                "Direccionamiento ampliado", "Indirizzamento esteso", "Endereçamento estendido",
                                "拡張アドレス指定"],
        "Increased memory limit": ["Increased memory limit", "Limite de mémoire augmentée", "Erhöhtes Speicherlimit",
                                   "Límite de memoria ampliado", "Limite di memoria aumentato",
                                   "Limite de memória ampliado", "メモリ上限の引き上げ"],
        "Memory limit": ["Memory limit", "Limite de mémoire", "Speicherlimit", "Límite de memoria", "Limite di memoria",
                         "Limite de memória", "メモリ上限"],
        "On": ["On", "Activé", "Ein", "Activado", "Attivo", "Ativado", "オン"],
        "Off": ["Off", "Désactivé", "Aus", "Desactivado", "Disattivo", "Desativado", "オフ"],
        "memory.footnote": ["What iOS gives Zereth and its apps’ processes.",
                            "Ce qu’iOS accorde à Zereth et aux processus de ses apps.",
                            "Was iOS Zereth und den Prozessen seiner Apps gewährt.",
                            "Lo que iOS concede a Zereth y a los procesos de sus apps.",
                            "Ciò che iOS concede a Zereth e ai processi delle sue app.",
                            "O que o iOS concede ao Zereth e aos processos dos seus apps.",
                            "iOSがZerethとそのアプリのプロセスに与えるもの。"],

        // Log.
        "Share henge.log…": ["Share henge.log…", "Partager henge.log…", "henge.log teilen …", "Compartir henge.log…",
                             "Condividi henge.log…", "Compartilhar henge.log…", "henge.logを共有…"],
        "log.footnote": ["The log of Zereth and its apps, to send when something goes wrong.",
                         "Le journal de Zereth et de ses apps, à envoyer en cas de problème.",
                         "Das Protokoll von Zereth und seinen Apps, zum Senden bei Problemen.",
                         "El registro de Zereth y sus apps, para enviarlo si algo falla.",
                         "Il registro di Zereth e delle sue app, da inviare in caso di problemi.",
                         "O registro do Zereth e dos seus apps, para enviar quando algo der errado.",
                         "Zerethとそのアプリのログ。問題が起きたときに送信します。"],
    ]
}
