# Print+

App per Mac per stampare le tavole PDF sul plotter **HP DesignJet T650 36"** (e in futuro sulla Epson WF-7110).
Compatibile da **macOS 10.14 Mojave** fino all'ultimo macOS, su Mac Intel e Apple Silicon. Nessun Python, nessun componente esterno.

## Funzioni

- Icona con **quattro gocce CMYK** nella barra in alto: clic = finestra, clic destro = menu (stato e inchiostri del plotter,
  coda, *Apri all'avvio del Mac*), **trascina i PDF sull'icona** per aprirli in Print+. Anche *Apri con > Print+* dal Finder.
- Formato di ogni pagina riconosciuto (A0…A4, B, fuori formato); copie, scala (100%, %, adatta a A0…A4),
  rotazione 0/90/180/270° e riflessione orizzontale/verticale per ogni tavola.
- **Orientamento sul rotolo**: automatico verticale (consigliato, il driver non ruota), risparmio carta, come nel PDF.
- **Tavole affiancate sul rotolo** (nesting) con copie, spazio tra tavole, lunghezza massima del foglio;
  segni di taglio; etichetta con commessa e data.
- Ogni foglio è composto come PDF della misura esatta e inviato al driver in scala 100%.
- Anteprima sul rotolo, metri di rotolo, m² di carta, resa e costo.
- Preset, registro per commessa (CSV in `Documenti/Print+`), esportazione del PDF impaginato.
- Stato del plotter via rete (IPP): inchiostri, carta, avvisi; coda di stampa con annullamento.
- Foglio di prova orientamento; modalità prova (mostra i comandi senza stampare).
- Grafica come Hyper+ (bianco e nero, linee sottili, Helvetica Neue, logo dello studio, tema chiaro e scuro).
- Opzioni del driver come menu per ogni stampante: tipo di carta, alimentazione (cassetto, posteriore, rotolo), taglio, qualità e altre.
- Scala architettonica per tavola (es. da 1:100 a 1:200) e timbro facoltativo (testo, data, scala o «non in scala»).
- Stampanti a fogli: più pagine per foglio, fronte-retro, copie fascicolate; stato via Bonjour senza IP.
- Piastrellatura su A4/A3 con sovrapposizione; modelli di presentazione (una grande + piccole, tavola con cartiglio) con logo dello studio.
- Colore automatico per tavola (scala di grigi per quelle in bianco e nero), anteprima in grigi, resa del colore per stampante.
- Archivio delle stampe con ristampa identica, anche su un'altra stampante.
- Avanzamento della stampa (preparazione, invio, lavori completati) e avvisi in chiaro: carta esaurita o inceppata, sportello aperto, inchiostro, coda in pausa (con «Riprendi la coda»), stampante non raggiungibile.

Registro, impostazioni e preset sono gli stessi di Signorstampatutto/Print+ 4 (cartella `Documenti/Print+`, ripresi da soli).

## Compilazione

Su GitHub parte da sola a ogni modifica (scheda **Actions**), con Xcode 26 o 16 (Xcode 27 non accetta più macOS < 12).
A fine compilazione: **Releases** > ultima versione > `PrintPlus.zip`. Sul Mac, con Xcode: `./build.sh`.

La compilazione esegue anche un autotest del motore (`PrintPlus --selftest cartella`): crea un PDF di prova,
lo impagina in diversi modi e salva le immagini dei fogli nell'artefatto *selftest*.

## Installazione

1. Scompatta `PrintPlus.zip` e trascina `Print+.app` in **Applicazioni** (se c'era Print+ 4 o Signorstampatutto, cestinali).
2. Primo avvio: tasto destro sull'app > *Apri* > *Apri* (l'app non è firmata con un account sviluppatore Apple).
   In alternativa: `xattr -dr com.apple.quarantine /Applications/Print+.app`
3. Il plotter deve essere aggiunto in *Preferenze di Sistema > Stampanti e Scanner*.

## Struttura del codice

| File | Contenuto |
|---|---|
| `Sources/Engine.swift` | Formati, impaginazione sul rotolo, composizione dei fogli (CoreGraphics), miniature |
| `Sources/PrintSys.swift` | `lp`, `lpstat`, `cancel`; stato del plotter via IPP |
| `Sources/Api.swift` | Impostazioni, preset, registro CSV, richieste dell'interfaccia |
| `Sources/MainWindow.swift` | Finestra con l'interfaccia (WebKit) e ponte JavaScript ↔ Swift |
| `Sources/Status.swift` | Icona nella barra in alto, menu, trascinamento, avvio all'accesso |
| `Sources/SelfTest.swift` | Autotest usato dalla compilazione |
| `Resources/ui.html` | Interfaccia |

## Novità 5.1 — visore e strumenti
- Visore (doppio clic o 🔍 sulla tavola): zoom, lente, righello in mm, misure con scala reale.
- Calibra scala: due punti su una quota nota (es. 4,75 m) e la scala di stampa voluta → stampa esatta.
- Porzione: un rettangolo diventa una nuova tavola (prova localizzata).
- Dettaglio a lente: cerchio ingrandito ×k riportato sulla tavola, con la sua scala.
- Smistamento per formato su più stampanti, o stampante scelta per singola tavola.
- Segni di piegatura A4; timbro con testo libero, revisione, numerazione e logo.
- Controllo preventivo dei PDF (protezione, font non incorporati, immagini a bassa risoluzione, pagine vuote).
- File HP-GL/2 inviati direttamente al plotter; immagini a dimensione reale secondo i DPI.
- Progetto di stampa (.printplus) da salvare e riaprire.

## Novità 5.2 — colore, rilegatura, disposizione a mano, viste
- Luminosità, contrasto e saturazione per tavola, con confronto prima/dopo e prova 3×3 varianti su A3.
- Qualità di stampa diversa per singola tavola.
- Fascicolo: copertina, separatori, pagine bianche per il fronte-retro, impaginazione a libretto.
- Sfoglia le tavole come un libro.
- Disposizione a mano sul rotolo: trascina, ruota (R), calamita, compatta, resa e scarto.
- Clic su un foglio: anteprima reale, piegatura 3D (in 2, 3, 4 e A4 UNI), controluce, scala umana, confronto formati.
- Pacco per il Comune: strati e spessore delle tavole piegate in A4.
- Plotter animato durante la stampa. E un tasto segreto.

## Novità 5.3 — prova A4, X-Ray, sostitutiva, controllo scala
- Prova A4 intelligente: i punti critici della tavola (testi, linee sottili, retini, render) in scala di stampa su un A4.
- X-Ray nel visore: immagini con i dpi effettivi, testi piccoli, trasparenze, font, numero di tracciati.
- Stampa sostitutiva: porzione con sovrapposizione, linea di taglio e crocini di registro.
- Controllo scala: barra da 100 mm e barre di scala in fondo al foglio.
- Tagli a ghigliottina numerati; colore selettivo per zone; Magic Layout; Scanner per schizzi; tavola a parete e sul tavolo.
- Correzione automatica dei PDF di AutoCAD con campiture trasparenti.
