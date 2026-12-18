<div align="center">

<img src="docs/icon.png" width="140" height="140" alt="Zereth's icon">

# Zereth

**A Mac desk and World of Warcraft on the iPhone Duo.**

Connor's fork of Henge X by iamgasgass, itself built on [Henge](https://github.com/Leviidev/Henge) by Leviidev.
GPL-2.0-or-later. Games run with Slashplayed by Straw Dynamics (MIT). Every component's licence: [docs/licensing.md](docs/licensing.md).

</div>

Zereth keeps Henge X's bundle ID (`com.iamgasgass.hengex`) and Henge's internal names, so an update keeps the
app's data, its JIT pairing and its sign-ins. The icon is drawn in `tools/icon` (`python3 tools/icon/render.py`).

---

*Henge X's README, as iamgasgass wrote it (in Italian):*

<div align="center">

# Henge X

**macOS su iPhone e iPad. Senza jailbreak, senza Mac, senza PC.**

[Henge](https://github.com/Leviidev/Henge) di Leviidev, migliorato e ottimizzato per girare meglio
anche sugli iPhone meno recenti.

`com.iamgasgass.hengex` · iOS 17+ · chip A14 / M1 o successivo · Xcode 27.2 · licenza GPL-2.0-or-later

</div>

---

## Indice

1. [Cos'è](#1-cosè)
2. [Cosa aggiunge Henge X a Henge](#2-cosa-aggiunge-henge-x-a-henge)
3. [Dispositivi compatibili](#3-dispositivi-compatibili)
4. [Installazione](#4-installazione)
5. [Usare il Mac: Laptop e Studio](#5-usare-il-mac-laptop-e-studio)
6. [Impostazioni](#6-impostazioni)
7. [Cartella condivisa e appunti](#7-cartella-condivisa-e-appunti)
8. [Aggiornare, reinstallare, migrare](#8-aggiornare-reinstallare-migrare)
9. [Risoluzione dei problemi](#9-risoluzione-dei-problemi)
10. [Come funziona](#10-come-funziona)
11. [Compilare l'app](#11-compilare-lapp)
12. [Struttura del repository](#12-struttura-del-repository)
13. [Cosa è verificato](#13-cosa-è-verificato)
14. [Icona](#14-icona)
15. [Crediti e licenze](#15-crediti-e-licenze)

---

## 1. Cos'è

Henge X esegue **macOS originale e non modificato**, da Ventura a macOS 27, dentro un'app per iPhone e iPad.
macOS si scarica e si installa **direttamente sul dispositivo**, dai server di Apple.

Il motore è quello di **[Henge](https://github.com/Leviidev/Henge) di Leviidev**. Gli iPhone non hanno un
hypervisor, quindi Henge non usa `Hypervisor.framework` né `Virtualization.framework`: fa tutto da sé.

- **Traduttore ARM64 → ARM64 (JIT)** con MMU software. Il codice del Mac gira sul processore dell'iPhone quasi
  così com'è.
- **Mac virtuale completo**, sul modello della macchina `vmapple` (quella dei Mac virtuali di Apple): boot ROM di
  Apple, iBoot, disco, rete, audio, USB.
- **GPU paravirtuale di Apple**, i cui comandi vengono rieseguiti con **Metal**. Safari, Chrome, VS Code e
  Discord disegnano.
- **Lo schermo dell'iPhone è un Magic Trackpad 2** per macOS, con i gesti del Mac.

Henge X parte da qui e lo migliora in tre direzioni:
- **Gira meglio sugli iPhone meno recenti** e con meno memoria: meno lavoro sprecato nel motore, memoria e
  vCPU adatte al dispositivo, niente chiusure durante l'installazione.
- **Corregge bug** trovati con una revisione completa del codice e con l'analizzatore statico.
- **È un portatile in tasca**: in verticale, sotto lo schermo del Mac, c'è il deck di un MacBook con tastiera
  completa e trackpad.

Il JIT richiede un debugger collegato, perché solo così iOS 26/27 concede memoria eseguibile. Si attiva con
[StikDebug](https://github.com/StephenDev0/StikDebug), con TrollStore, con un jailbreak o con l'**helper JIT
integrato** (iOS 26 o successivo, abbinamento sul dispositivo, senza computer).

## 2. Cosa aggiunge Henge X a Henge

### Più veloce e leggero, anche sugli iPhone meno recenti

| Miglioramento | Perché conta |
| :--- | :--- |
| **Statistiche diagnostiche spente** di default (`HV_STATS=0`) | Erano sempre accese: ogni vCPU scriveva decine di contatori condivisi. Su alcuni accessi lenti alla memoria e sui mancati colpi della cache dei salti c'era una scansione in più delle tabelle delle pagine. |
| **Niente scritture condivise sui percorsi caldi** | Contatori e registri di debug scritti da tutte le vCPU a ogni passaggio facevano rimbalzare la stessa riga di cache tra i core. Ora si aggiornano solo con statistiche o log attivi. |
| **Motore compilato per A14** (`-mcpu=apple-a14`, solo `core/` e `devices/`) | Atomiche LSE (CAS, LDADD) al posto dei cicli LDXR/STXR, scheduling per i core Apple. L'app si apre comunque su un iPhone più vecchio e lo dice. |
| **Memoria del ripristino in base alla RAM** (2 / 3 / 4 GB) | Durante *Write macOS* iOS chiudeva l'app sui dispositivi da 6–8 GB. |
| **vCPU al massimo core − 1** (massimo 6) | Un core resta a interfaccia, audio e schermo; più vCPU dei core liberi si alternerebbero soltanto. |
| **Nuovo tentativo con 512 MB in meno** se la memoria del Mac non si riesce a riservare | Il Mac parte invece di fallire. |
| **Riga del dispositivo** nella schermata *Macs* | Si vede subito cosa riceve un Mac, per esempio `IPHONE 14 PRO · 6 GB · 3 GB / 5 VCPU`. |
| **Messaggio chiaro su A13 e precedenti** | Al posto di un arresto anomalo. |

### Bug corretti

- **Installazione:**
  - iOS chiudeva l'app durante *Write macOS* (vedi sopra);
  - un valore di avanzamento non valido (NaN) faceva chiudere la schermata *Install*;
  - dopo un ripristino fallito il Mac restava acceso.
- **Download:**
  - un file scaricato a metà veniva accettato come completo e installato;
  - l'annullamento si perdeva se arrivava troppo presto.
- **Motore e dispositivi:**
  - crash pilotabile dal driver USB del trackpad in macOS;
  - overflow di settore nel disco virtuale;
  - due puntatori nulli nella CPU virtuale.
- **Stack di ripristino:**
  - un uso di memoria già liberata;
  - letture fuori buffer;
  - allocazioni non controllate.
- **Varie:**
  - overflow nell'importazione di un Mac;
  - lettura oltre un campo di testo;
  - blocco schermo lasciato spento dopo un avvio fallito.

Dettagli voce per voce in [BUGFIX-AUDIT.md](BUGFIX-AUDIT.md).

### Interfaccia

- **Deck MacBook** in verticale: tastiera Mac completa con la vera riga funzioni e trackpad. In alternativa,
  il solo trackpad con gli strumenti della sessione ([§5](#5-usare-il-mac-laptop-e-studio)).
- **Due stili del deck** (*Impostazioni › macOS Deck*): **Henge X** oppure **Henge ALT**, con i tasti illuminati
  dall'alto come in [questo video di macOS 27.2 sull'iPhone Duo](https://x.com/little_34306/status/2120923267699761294).
- **Due proporzioni** (*Impostazioni › Aspect*):
  - **Henge X**: lo schermo in un pannello fino a metà altezza, la tastiera più grande;
  - **Henge classic**: lo schermo a tutta larghezza in alto, il trackpad grande.
- **Formato schermo Laptop** per il Mac: riempie il pannello sopra la tastiera.
- **Studio** in orizzontale, con un pulsante per tornare in verticale. Sull'**iPhone Duo** il sensore della
  cerniera mette la sessione in verticale quando lo pieghi come un portatile.
- **Schermo del Mac con angoli retti**: gli angoli arrotondati tagliavano il menu Apple, l'orologio e il Dock.
- **Modalità scura con il nero vero di iOS** e **accento viola** come l'icona. Con l'aspetto *Light* gli sfondi
  scuri della sessione restano quelli originali di Henge.

### Compilazione

- **Xcode 27.2 e SDK iOS 27.2** sul runner `xcode-27` di GitHub; la build fallisce se l'SDK è un altro.
- A ogni modifica la CI produce **`Henge-X.ipa`** (SideStore / AltStore) e **`Henge-X.tipa`** (TrollStore). Esegue
  anche i **test del motore** su Apple silicon, un **benchmark** del JIT contro il codice nativo e l'**analizzatore
  statico** di clang.

## 3. Dispositivi compatibili

Serve **iOS 17 o successivo e un chip A14 / M1 o più recente**. La CPU virtuale offre a macOS istruzioni
Armv8.5, che il JIT esegue così come sono: un A13 o precedente non le ha. L'app lo riconosce e mostra
*"macOS won't run on this iPhone. Henge X needs an A14 or M1 chip or newer."*

| RAM | iPhone / iPad | Memoria proposta per un Mac | vCPU | Stato |
| :--- | :--- | :---: | :---: | :--- |
| 16 GB | iPad Pro M4 / M5 da 16 GB | 8 GB | 6 | ✅ |
| 12 GB | iPhone 17 Pro / Pro Max, iPhone Air, iPhone Duo | 6 GB | 5 | ✅ Henge provato su iPhone 17 Pro |
| 8 GB | iPhone 15 Pro / Pro Max, 16, 16 Plus, 16 Pro / Pro Max, 16e, 17; iPad M1–M4 da 8 GB | 4 GB | 5 (iPad 6) | ✅ |
| 6 GB | iPhone 12 Pro / Pro Max, 13 Pro / Pro Max, 14, 14 Plus, 14 Pro / Pro Max, 15, 15 Plus | 3 GB | 5 | ⚠️ macOS è lento sotto i 4 GB: usa Ventura o Sonoma |
| 4 GB | iPhone 12 / 12 mini, 13 / 13 mini, SE (3ª gen.) | 2 GB | 5 | ⚠️ sperimentale: usa Ventura |
| — | iPhone 11 e precedenti (A13 o più vecchi) | — | — | ❌ chip troppo vecchio |

La fascia si sceglie dalla RAM del dispositivo, non dal nome del modello, quindi anche i modelli futuri sono
coperti. La memoria proposta lascia spazio a iOS. Si può cambiare per ogni Mac, ma oltre la proposta iOS può
chiudere l'app quando macOS lavora molto.

**Spazio libero necessario** (download + disco del Mac; il download si può cancellare dopo l'installazione):

| Versione | Download | Totale circa |
| :--- | :---: | :---: |
| macOS Ventura 13.6 | 12,3 GB | 35 GB |
| macOS Sonoma 14.6.1 | 14,1 GB | 40 GB |
| **macOS Sequoia 15.6.1** (consigliata) | 16,0 GB | **43 GB** |
| macOS Tahoe 26.6.2 | 18,9 GB | 45 GB |
| macOS 27.2 | 24,4 GB | 51 GB |

Sugli iPhone con poca memoria o poco spazio, Ventura e Sonoma sono le scelte più leggere. Tahoe e macOS 27
funzionano, ma sono i più lenti.

## 4. Installazione

**Servono:** un dispositivo compatibile con lo spazio indicato sopra, SideStore / AltStore / TrollStore, un
modo per attivare il JIT, il Wi-Fi e il dispositivo in carica.

1. **Installa l'app.** Scarica `Henge-X.ipa` da GitHub (*Actions › Build IPA › ultima run › Artifacts*,
   oppure *Releases*) e installala con SideStore o AltStore. Con TrollStore usa `Henge-X.tipa`.
2. **Attiva il JIT** da *Impostazioni › JIT*: *Automatic* sceglie da solo tra StikDebug, TrollStore, jailbreak e
   helper integrato. In alternativa tocca *Turn On JIT* nella schermata *Macs*.
3. **Apri la scheda _Install_** e scegli:
   - la **versione** di macOS (consigliata **Sequoia 15.6.1**);
   - il **nome** del Mac, la **memoria** (proposta in base al dispositivo) e le **vCPU**;
   - se **eliminare il download** dopo l'installazione (libera da 12 a 24 GB).

   In fondo l'app mostra quanto spazio serve e quanto ne hai.
4. **Tocca _Install_.** L'app scarica macOS da Apple (il download riprende se si interrompe), prende da Apple la
   boot ROM e ne verifica l'impronta SHA-256, poi **ripristina** il Mac virtuale come farebbe un Mac vero.
   **Tieni l'app aperta e il dispositivo in carica.**
5. **Chiudi l'app e riaprila**, come indica il messaggio finale: per ogni apertura dell'app può avviarsi un solo Mac.
6. **Tocca _Start_.** Al primo avvio compare l'Assistente di configurazione di macOS.

**Consiglio per andare più veloce:** in macOS scegli uno sfondo fisso e imposta il salvaschermo su *Mai*.
Gli sfondi animati vengono decodificati dalla CPU emulata.

## 5. Usare il Mac: Laptop e Studio

### In verticale: Laptop

Il Mac sta in alto e sotto c'è il **deck di un MacBook**. In alto a destra ci sono quattro pulsanti: **tastiera**
di iOS (per dettatura e testo), **laptop** (passa al solo trackpad), **info** e **spegnimento**.

**Tastiera.** È quella di un MacBook (layout U.S.). macOS la legge per posizione, quindi con un altro layout
scelto in macOS i tasti scrivono i caratteri di quel layout.

- **Riga funzioni** (con **fn** attivo invia F1–F12):

  | Tasto | Azione |
  | :--- | :--- |
  | esc | Esc |
  | ☼ − / ☼ + | luminosità dello schermo del Mac nell'app |
  | Mission Control | `⌃ ↑` |
  | 🔍 | Spotlight (`⌘ Spazio`) |
  | 🎤 / 🌙 | inviano F5 / F6 |
  | ⏪ ⏯ ⏩ | inviano F7 / F8 / F9 |
  | 🔇 🔉 🔊 | muto, volume giù, volume su di macOS |
  | Touch ID | blocca lo schermo (`⌃ ⌘ Q`) |

  La tastiera virtuale USB del motore non ha i tasti multimediali e di luminosità delle tastiere Apple. Per
  questo la luminosità agisce sull'app e i tasti multimediali inviano i tasti F. Muto e volume arrivano a macOS
  come su un Mac.
- **Riga inferiore:** fn/🌐 · ⌃ control · ⌥ option · ⌘ command · spazio · ⌘ · ⌥ · ← ↑↓ →.
- **Modificatori agganciati:** ⌃ ⌥ ⌘ e ⇧ restano attivi dopo un tocco (spia verde) fino al tasto o al clic
  successivo. Così con un dito solo si fanno `⌘C`, `⌘V` e `⌘-clic`.
- **Con fn:** ← = home, → = end, ↑ = pagina su, ↓ = pagina giù, delete = cancella a destra.
- **Tasti tenuti premuti:** si ripetono come su un Mac.

**Trackpad.** Per macOS è un Magic Trackpad 2:
- tocco = clic;
- tocco con due dita = clic destro;
- tieni premuto e trascina = trascina;
- due dita = scorri;
- tre dita = Spaces, Mission Control, App Exposé;
- **quattro dita** = mostra i controlli nascosti.

**Modalità Trackpad** (pulsante *laptop*): il deck diventa un trackpad grande, con gli strumenti della sessione
(nascondi, tastiera, laptop, incolla, zoom, info, spegnimento) e i pulsanti *Click* / *Right-click*.

### In orizzontale: Studio

Il Mac occupa tutto lo schermo, che fa anche da trackpad. Il pulsante **Laptop** nella barra riporta in
verticale. Su iPad Studio è il modo normale, con tastiera e trackpad o mouse collegati.

### iPhone Duo

Quando pieghi l'iPhone Duo come un portatile, il sensore della cerniera mette la sessione in verticale.
Funziona con le build fatte con l'SDK iOS 27.1 o successivo, come quelle di Henge X.

### Schermo esterno

Durante una sessione, collega un monitor via USB-C o HDMI: il Mac appare sul monitor, e il dispositivo resta
tastiera e trackpad.

## 6. Impostazioni

| Dove | Cosa |
| :--- | :--- |
| *Macs* › scheda del Mac | **memoria** (1–16 GB) e **vCPU** (fino a core − 1); **Screen**: *Laptop* (riempie il pannello in verticale), *Fit this iPhone* (riempie lo schermo in orizzontale), *16:9*, e su iPad *Retina* e *Performance*. Valgono al prossimo avvio del Mac. Qui ci sono anche **Export** e **Informazioni su questo Mac** (modello e chip del dispositivo). |
| *Impostazioni › JIT* | metodo per il JIT e attivazione all'apertura dell'app |
| *Impostazioni › Memory* | limite di memoria di iOS per l'app e quanta ne resta |
| *Impostazioni › Trackpad* | schermo o tasti volume come pulsanti del trackpad |
| *Impostazioni › Performance* | frequenza dello schermo del Mac (30 / 60 / 120 Hz, predefinita 60), scritture su disco più rapide, risveglio più rapido, *Superblocks* (sperimentale), cache del codice |
| *Impostazioni › Instant Resume* | quando esci, il Mac viene salvato e riprende in pochi secondi |
| *Impostazioni › Aspect* | **Henge X** (schermo fino a metà altezza, tastiera grande) o **Henge classic** (schermo a tutta larghezza, trackpad grande) |
| *Impostazioni › macOS Deck* | **Henge X** (tasti quasi neri nel pozzetto) o **Henge ALT** (tasti illuminati dall'alto, come nel video) |
| *Impostazioni › Appearance* | System, Light o Dark |

**Ottimizzazioni avanzate.** Il file `Documents/henge-env.txt` accetta righe `CHIAVE=valore` per il motore.
Per esempio `HV_STATS=10` riaccende le statistiche diagnostiche nel log (rallentano).

## 7. Cartella condivisa e appunti

- **Configurazione, una volta per ogni Mac:**
  1. apri *Terminale* nel Mac;
  2. in Henge X apri *Details* e tocca **Type the Set Up Command**;
  3. premi Invio nel Mac;
  4. quando macOS chiede di `henge-agent` e delle reti locali, scegli *Consenti*.

  Per questo passaggio la tastiera di macOS deve essere in layout U.S.
- **Cartella:** *File › Henge X › Shared* sull'iPhone è la stessa cartella di `~/Henge` nel Mac.
- **Appunti:** ciò che copi nel Mac arriva sull'iPhone; il pulsante *Incolla* incolla dall'iPhone nel Mac.

## 8. Aggiornare, reinstallare, migrare

| Azione | Il Mac resta? | Cosa fare |
| :--- | :--- | :--- |
| Installare una nuova IPA di Henge X sopra quella esistente | ✅ sì | niente |
| Cancellare l'app e reinstallarla | ❌ no | prima esporta il Mac |
| Passare da **Henge** (`com.henge.app`) o dalle build precedenti (`com.iamgasgass.macosiosx`) | ❌ per iOS è un'altra app | esporta dalla vecchia app e importa in Henge X |

**Esportare e importare un Mac:**
1. Spegni il Mac, apri la sua scheda e tocca **Export**. La copia finisce in *File › (app) › Exports*, e serve
   tanto spazio libero quanto il disco del Mac.
2. Nell'app **File**, *sposta* la cartella esportata direttamente in *Sul mio iPhone › Henge X*, poi apri
   Henge X: il Mac viene preso da solo, senza un'altra copia. In alternativa tocca **+ › Bring in a Mac from a
   computer…** (copia, serve di nuovo lo spazio).

Un Mac creato su un Mac vero si prepara con `tools/export_ios.sh DISK AUX ECID [NOME]`.

## 9. Risoluzione dei problemi

| Sintomo | Causa | Soluzione |
| :--- | :--- | :--- |
| *"macOS won't run on this iPhone … A14 or M1"* | chip A13 o precedente | non risolvibile |
| *JIT off*, il Mac non parte | JIT non attivo | *Impostazioni › JIT*; con StikDebug apri l'app da Henge X, non dall'elenco di StikDebug |
| iOS chiude l'app mentre macOS lavora | memoria | abbassa la memoria del Mac; installa con un certificato che abbia `increased-memory-limit` |
| macOS lento | CPU emulata | sfondo fisso, salvaschermo *Mai*, Ventura o Sonoma sugli iPhone da 4–6 GB; aspetta qualche minuto dopo il login |
| *"Not enough free space"* | spazio | vedi la tabella in [§3](#3-dispositivi-compatibili); il download parziale riprende |
| *"The partial download did not match Apple's file"* | download danneggiato | riparte da solo |
| Il Mac non riparte dopo lo spegnimento | un solo Mac per apertura dell'app | chiudi l'app e riaprila |
| Lo schermo del Mac non riempie il pannello in verticale | il Mac è in 16:9 o *Fit* | scheda del Mac › **Screen › Laptop** |
| Accesso all'Account Apple in macOS fallisce | limite noto | usa un account locale |
| ⌘Tab non arriva su iPad | iPadOS tiene per sé alcune scorciatoie | usa la tastiera del deck |

## 10. Come funziona

```mermaid
flowchart TD
    A["Install: versione di macOS"] --> B["Download dell'immagine di ripristino da Apple<br/>(HTTPS, riprende se interrotto)"]
    B --> C["Boot ROM dall'immagine Apple di macOS 14.6.1<br/>verificata con SHA-256"]
    C --> D["Mac virtuale in modalità DFU<br/>compare come dispositivo USB"]
    D --> E["idevicerestore sull'iPhone + firma Apple (TSS)<br/>come per ogni Mac"]
    E --> F["macOS scritto sul disco virtuale"]
    F --> G["Start: JIT ARM64→ARM64, MMU software,<br/>GPU paravirtuale rieseguita con Metal"]
```

- **Nulla di Apple è incluso nell'app.** macOS e la boot ROM si scaricano da Apple durante l'installazione, e
  nulla viene decifrato o modificato. La build si rifiuta di creare un'IPA che contenga la boot ROM.
- **Le prestazioni del JIT**, misurate dalla CI a ogni modifica su Apple silicon, stanno tra **1,2 e 2,0 volte** il
  tempo dello stesso codice nativo: chiamate di funzione, memoria, salti indiretti, passaggi tra blocchi.
- **Architettura:** [docs/architecture.md](docs/architecture.md). **Spegnimento:**
  [docs/guest-shutdown.md](docs/guest-shutdown.md). **Licenze:** [docs/licensing.md](docs/licensing.md).

## 11. Compilare l'app

### Con GitHub Actions (non serve un Mac)

`.github/workflows/build-ipa.yml` parte a ogni push su `main` e `claude/**`, sui tag `hengex-v*` e a mano
(*Run workflow*). Gira sul runner **`xcode-27`** di GitHub e fa questi passi:
1. sceglie **Xcode 27.2** e verifica che l'SDK iOS sia **27.2** (le variabili `HENGEX_XCODE` e `HENGEX_IOS_SDK`
   li cambiano). Il riepilogo della run elenca gli Xcode disponibili;
2. compila le librerie iOS di [Husk](https://github.com/Leviidev/Husk) (glib, libslirp, abbinamento, StikJIT),
   messe in cache, e lo stack di ripristino;
3. compila il motore (`make ios-lib`) e l'app, poi firma ad hoc → **`Henge-X.ipa`** e **`Henge-X.tipa`**;
4. in parallelo esegue **test del motore**, **benchmark** e **analizzatore statico**;
5. con un tag `hengex-v*` pubblica anche una GitHub Release.

### Su un Mac con Apple silicon e Xcode 27.2

```sh
brew install xcodegen meson ninja pkg-config cmake
# Husk compilato in ~/Documents/Coding/Husk (oppure HUSK=/percorso)
ios/scripts/fetch_deps.sh
tools/build_ios_restore.sh
make ios-lib
HENGEX_TEAM_ID=XXXXXXXXXX ios/scripts/package_ipa.sh     # ~/Desktop/Henge-X.ipa
ios/scripts/package_ipa.sh --trollstore                    # ~/Desktop/Henge-X.tipa
make test-engine                                           # test del motore
```

Gli entitlement sono `get-task-allow` (JIT), `dynamic-codesigning`, `increased-memory-limit` (consigliato) e
`extended-virtual-addressing`. Con un team gratuito usa `Henge/Henge.personal.entitlements`: vedi
[ios/README.md](ios/README.md).

## 12. Struttura del repository

```text
Henge-X/
├── core/          JIT ARM64→ARM64, MMU software, eccezioni, registri di sistema
├── devices/       Mac virtuale vmapple: GIC, PCIe, VirtIO, USB (tastiera, Magic Trackpad 2), GPU paravirtuale
├── host/          memoria e regione JIT, dischi, rete, cartella condivisa, ripristino
├── ios/
│   ├── project.yml                 progetto Xcode (bundle ID, entitlement)
│   ├── scripts/package_ipa.sh      build, prove dell'SDK, firma ad hoc
│   ├── Henge/                      l'app (i nomi interni restano quelli di Henge)
│   │   ├── MacKeyboardDeck.swift   deck MacBook: tastiera, trackpad, stili Henge X / ALT
│   │   ├── SessionView.swift       sessione: Laptop, Studio, Aspect, zoom, dettagli
│   │   ├── HingeSensor.swift       sensore cerniera dell'iPhone Duo
│   │   ├── Hardware.swift          profilo del dispositivo: RAM, vCPU, chip, formati schermo
│   │   ├── Theme.swift             colori (modalità scura di iOS, accento viola)
│   │   ├── Installer.swift, InstallView.swift, BootROM.swift, RangedDownload.swift
│   │   ├── JIT/                    StikDebug, TrollStore, helper integrato, abbinamento
│   │   └── Assets.xcassets/AppIcon.appiconset
│   └── HengeJITHelper/             estensione con StikJIT (iOS 26+)
├── tl/            livello di traduzione per app Mac senza macOS (sperimentale)
├── tools/         icona (icon/render.py), henge-agent, script di ripristino ed esportazione
├── tests/         test e benchmark del motore
├── docs/          architettura, licenze, changelog di Henge
├── BUGFIX-AUDIT.md  bug corretti, voce per voce
└── CHANGELOG.md     cronologia di Henge X
```

## 13. Cosa è verificato

| Parte | Stato |
| :--- | :--- |
| Installazione e avvio di Ventura, Sonoma, Sequoia, Tahoe e macOS 27 su iPhone 17 Pro | ✅ verificato da Henge |
| Compilazione con Xcode 27.2 / SDK iOS 27.2, `Henge-X.ipa` e `.tipa` | ✅ verificato in CI |
| Test del motore su Apple silicon (traduttore, memoria, MMU, eccezioni, dispositivi) | ✅ passano a ogni modifica |
| Avvio di macOS con Henge X su un iPhone (deck MacBook in uso) | ✅ verificato dall'utente |
| Guadagno di velocità sul telefono delle ottimizzazioni del motore | ⏳ da misurare (valore *blocks/s* nel log) |
| iPhone da 4 e 6 GB | ⏳ da provare |
| Sensore cerniera dell'iPhone Duo su dispositivo | ⏳ da provare |
| Accesso all'Account Apple dentro macOS | ❌ limite noto |

Segnalazioni da altri dispositivi sono benvenute: apri una issue con modello, versione di iOS e di macOS,
screenshot e il file `henge.log` (*Impostazioni › Log*).

## 14. Icona

<p>
<img src="ios/Henge/Assets.xcassets/AppIcon.appiconset/Icon-Default.png" width="96" alt="Icona chiara">
<img src="ios/Henge/Assets.xcassets/AppIcon.appiconset/Icon-Dark.png" width="96" alt="Icona scura">
<img src="ios/Henge/Assets.xcassets/AppIcon.appiconset/Icon-Tinted.png" width="96" alt="Icona tinta">
</p>

L'icona dell'app: una finestra di macOS, con la barra del titolo e i tre "semafori", e il morso e la foglia
dell'icona di Husk, nel viola di macOS. Sopra ci sono le tre varianti che iOS usa: chiara, scura e tinta.

Si rigenera con:

```sh
python3 tools/icon/render.py
```

## 15. Crediti e licenze

- **[Henge](https://github.com/Leviidev/Henge)** di **Leviidev** e dei fork della comunità: motore, app,
  installazione sul dispositivo. Henge X è un fork di Henge e ne conserva la storia: le modifiche dei fork sono
  raccolte in [docs/CHANGELOG-Henge.md](docs/CHANGELOG-Henge.md).
- **[Husk](https://github.com/Leviidev/Husk)** di Leviidev: JIT su iOS, abbinamento sul dispositivo, log, la foglia
  dell'icona.
- **StikJIT / StikDebug** (MPL-2.0; idevice MIT), **idevicerestore, libimobiledevice, libirecovery, usbmuxd,
  libplist**, e **QEMU** (`hw/vmapple`) come riferimento.

Licenza **GPL-2.0-or-later**. L'app include usbmuxd (GPLv2 o GPLv3) e codice di Husk, quindi il binario è
un'opera GPL combinata e non può andare sull'App Store. Vedi [docs/licensing.md](docs/licensing.md).

**macOS e la boot ROM del Mac sono di Apple e non fanno parte di Henge X**: l'app li scarica da Apple durante
l'installazione. macOS, Mac, iPhone, iPad, Safari e Mission Control sono marchi di Apple Inc. Questo progetto
non è affiliato ad Apple.
