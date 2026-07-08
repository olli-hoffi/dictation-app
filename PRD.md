# PRD/Plan: Lokaler Wispr-Flow-Ersatz für macOS („dictation-os")

## Kontext

Oliver diktiert heute mit Wispr Flow (Cloud, Abo). Ziel: ein eigener, komplett lokaler,
kostenloser Ersatz als macOS-Menüleisten-App. Auslöser: Datenschutz (nichts verlässt das Gerät),
null Kosten pro Nutzung, volle Kontrolle (eigene Sprach-Snippets, eigene Bereinigungsregeln).

**Nutzungsprofil (geklärt mit Oliver):**
- Diktat gemischt Deutsch + Englisch (deutsche Sätze mit englischen Fachbegriffen, teils ganz Englisch)
- Zwei Trigger, beide ab v1: **mittlere Maustaste als Toggle** (drücken = an, nochmal = aus) und
  **fn gedrückt halten** (loslassen = fertig). So nutzt er Wispr Flow heute.
- Latenz: 2 bis 4 s pro Diktat wurden explizit als zu langsam abgelehnt. Ziel: **unter 1,5 bis 2 s**
  von Sprech-Ende bis eingefügtem Text bei typischen 10-bis-20-s-Diktaten (Wispr-Flow-Niveau).
- Snippets: ganze Äußerung **und** inline mitten im Satz, beides ab v1 (explizit gewünscht).
- Historie: Text-Historie der letzten 30 Tage (roh + bereinigt, lokal, löschbar); Audio nur als
  Crash-Netz bis zum erfolgreichen Einfügen, danach gelöscht.

**Harte Constraints (nicht verhandelbar):**
- Komplett offline zur Laufzeit; einzige Netzzugriffe: localhost-Ollama + einmalige Modell-Downloads
  bei Installation. Keine Telemetrie. Null Kosten pro Nutzung.
- Robuste Fehlerzustände statt Crashes: Mikrofon verweigert, ASR-Absturz, Hotkey-Kollision,
  Bedienungshilfen fehlen. Jeweils sichtbarer, geführter Zustand.

**Umgebung (verifiziert 2026-07-05):**
- MacBook Pro M4 Pro, 48 GB RAM, macOS Tahoe 26.3 (Apples neue `SpeechAnalyzer`-API verfügbar)
- Kein Xcode, nur veraltete CLT (Swift 5.3). **Setup-Schritt: aktuelle Command Line Tools installieren**
  (liefert Swift 6.2 + macOS-26-SDK; volles Xcode wird nicht gebraucht)
- Ollama läuft, vorhanden: `qwen3:30b-a3b` (18 GB MoE), `llama3.1:8b`, `bge-m3`
- Homebrew, ffmpeg, Python 3.14 vorhanden

## Entscheidungen + Trade-offs

### 1. App-Hülle: natives Swift (SwiftPM, ohne Xcode), nicht Python
macOS-Berechtigungen (Mikrofon, Bedienungshilfen, Input-Monitoring) hängen an einer signierten,
stabilen .app-Identität. Der Python-Weg (rumps/pynput/py2app) ist genau dort fragil: TCC-Rechte
kleben am Interpreter-Pfad und brechen bei venv-Änderungen. Da beide Trigger ohnehin Event-Taps
brauchen, gibt es keinen berechtigungsfreien Schleichweg; Swift ist der robuste Pfad.
Bekanntes Problem „Ad-hoc-Signatur wechselt pro Build, TCC-Rechte weg": gelöst über ein einmalig
erstelltes **selbstsigniertes Code-Signing-Zertifikat** im Schlüsselbund + fixe Bundle-ID
(`com.olli.dictation-os`). Meilenstein 1 beweist das mit einem 3x-Rebuild-Test, bevor Produktcode
darauf aufbaut.

### 2. ASR: steckbare Engine, Bake-off vor Festlegung
Wichtige Korrektur aus der Recherche: das whisper.cpp-SwiftPM-Paket (`whisper.spm`) baut **ohne
Metal-GPU-Support** (CPU-only), der offizielle XCFramework-Weg bräuchte volles Xcode. Deshalb:
- **WhisperKit** (`argmaxinc/WhisperKit`, MIT, reines SwiftPM): Whisper `large-v3-turbo` als
  CoreML, läuft automatisch auf Neural Engine + GPU. Qualitätsanker für gemischtes DE/EN.
- **Parakeet tdt-0.6b-v3 multilingual** via **FluidAudio** (`FluidInference/FluidAudio`, CoreML):
  ~10x schneller (typisches Diktat unter 0,5 s), Deutsch gut, Code-Switching im Satz unbewiesen.
  Speed-Favorit.
- **Apple SpeechAnalyzer** (nativ, macOS 26, null Abhängigkeiten): pro Sprache getrennt, daher
  strukturell schwach für Mischsprache. Läuft nur als Referenz im Bake-off mit.
Entscheidung fällt in **Meilenstein 0**: Bake-off-CLI mit ~15 echten Diktaten von Olivers Stimme
(rein DE, DE mit EN-Begriffen, rein EN, Snippet-Trigger), Ausgabe Transkript + Zeit je Engine.

> **M0-Entscheidung (2026-07-05, mit Oliver bestätigt): Default = WhisperKit `large-v3-turbo`.**
> Bake-off auf 15 echten Diktaten (Report: `M0-bakeoff-results.md`). Ergebnis auf Olivers Stimme:
> - **Reines Deutsch:** alle drei gleichauf.
> - **Reines Englisch:** Parakeet und WhisperKit sauber; Apple (auf de-DE gepinnt) zerlegt Englisch
>   ("follow put the Designam") -> wie vorhergesagt strukturell schwach für Mischsprache.
> - **DE+EN im Satz (das Kernkriterium):** nur WhisperKit trifft die Fachbegriffe ("Build",
>   "Masterarbeit", "slash gold"). Parakeet verhört sich genau dort ("Bild" statt "Build",
>   "Masterreit" statt "Masterarbeit", "SlashGold" zusammengezogen). Die LLM-Bereinigung kann das
>   nicht reparieren, weil "Bild" ein gültiges deutsches Wort ist -> der Fehler landet im Output.
> - **Latenz:** Parakeet ~0,15 s (RTF 0,02), WhisperKit steady-state ~0,85 s (RTF ~0,10), Apple
>   ~0,27 s. WhisperKit hat einmalig ~119 s Cold-Start beim allerersten Inference (CoreML-Spezial-
>   isierung); wird durch den beim App-Start ohnehin geplanten Warm-up-Request maskiert. Alle drei
>   liegen im Steady-State im <1,5-2-s-Budget.
>
> Konsequenz: **WhisperKit ist Default** (Genauigkeit auf dem Kern-Use-Case schlägt Rohgeschwindig-
> keit). **Parakeet bleibt als optionaler "Speed-Modus"** über das `Transcriber`-Protokoll steckbar.
> **Apple SpeechAnalyzer** fällt auf Notfall-/Referenzrolle zurück (verliert Englisch). Chunked
> Vor-Transkribieren (Risiko 2) ist in v1 nicht nötig, da WhisperKit im Steady-State das Budget hält.

### 3. LLM-Bereinigung: Ollama, kleines schnelles Modell als Default
Latenztreiber ist die LLM-Stufe (generiert den Text Token für Token neu), nicht die ASR.
- **Default: `qwen3:4b-instruct-2507`** (~2,5 GB, einmaliger Pull, Tag verifiziert): Bereinigung
  eines typischen Diktats in ~0,5 bis 1 s, gutes Deutsch, non-thinking-Variante (keine
  Denk-Blöcke, die Latenz oder Output verschmutzen).
- **Qualitätsmodus: vorhandenes `qwen3:30b-a3b`**, umschaltbar. Achtung, Modell ist
  thinking-fähig: Client sendet `"think": false` (bekannte Ollama-Eigenheit, Issue #12234).
- `llama3.1:8b` verworfen (langsamer als das 4b und schwächeres Deutsch), `bge-m3` irrelevant.
- Warm halten via `keep_alive: 60m` + Warm-up-Request beim App-Start. Bereinigung abschaltbar
  (Menü), übersprungen bei unter ~5 Wörtern und bei Ganz-Äußerungs-Snippets. Bei Timeout (5 s),
  Ollama down oder kaputtem Output: Roh-Transkript einfügen, nie blockieren.

### 4. Batch bei Stopp, kein Streaming in v1
Text erscheint nach dem Stoppen (wie bei Wispr Flow). Dramatisch einfacher, und nur so kann die
Bereinigung den ganzen Text sehen. Das `Transcriber`-Protokoll ist so geschnitten, dass v2
gechunktes Vor-Transkribieren während der Aufnahme nachrüsten kann (Notausgang, falls WhisperKit
Qualität gewinnt, aber Latenz reißt).

### 5. Snippets: Fuzzy-Match vor der LLM-Stufe, ganz + inline
Deterministische Erkennung per toleranter String-Suche im Roh-Transkript, kein LLM nötig.
Inline-Fall wird per Sentinel-Mechanik vor der LLM-Bereinigung geschützt (Details unten).

## Architektur

### Module (SwiftPM-Targets: `DictationCore` = Library ohne AppKit, testbar; `DictationApp` = Executable; `asr-bakeoff` = CLI)

| Modul | Verantwortung | Kern-APIs | Eigene Fehlerfälle |
|---|---|---|---|
| **AppCoordinator + StateMachine** (Core) | Einzige Wahrheitsquelle, serialisiert alle Übergänge auf einem Actor, verdrahtet alle Module | Swift actor, `AsyncStream` | Illegale Übergänge (Trigger während Transkription: ignorieren) |
| **TriggerManager** (App) | Beide CGEventTaps, übersetzt Roh-Events in semantische Trigger-Events, Tap-Watchdog | `CGEvent.tapCreate`, Re-Enable bei `kCGEventTapDisabledByTimeout` | Tap-Erstellung scheitert (Berechtigung), Tap-Timeout |
| **AudioRecorder** (App) | Mikrofon-Capture, Downsampling auf 16 kHz mono Float32, RAM-Puffer + Disk-Crash-Netz, Maximaldauer | `AVAudioEngine.inputNode.installTap`, `AVAudioConverter`, `AVAudioFile` | Mikro verweigert, kein Eingabegerät, Geräteabriss mitten in Aufnahme |
| **Transcriber** (Protokoll in Core, Impls in App) | `transcribe(samples) async throws -> Transcript`, `warmUp()`; Impls: Parakeet (FluidAudio), WhisperKit, AppleSpeech | FluidAudio `AsrManager`, WhisperKit, `SpeechAnalyzer` | Modelldateien fehlen/korrupt, Engine-Crash (do/catch + Timeout ~15 s), leeres Transkript |
| **SnippetEngine** (Core) | Snippet-Config laden, Fuzzy-Match auf Roh-Transkript, Ergebnis: ganz / inline-Spans / nichts | Pure-Swift-Stringverarbeitung, File-Watch | Kaputte Config (melden, letzte gute behalten), Mehrfach-Match (bester Score gewinnt) |
| **CleanupEngine** (Core) | Ollama-HTTP-Client, Health-Check, Prompt, Output-Validierung, Warmhalten | `URLSession` gegen `localhost:11434` (`/api/chat`, `/api/tags`) | Ollama down, Modell fehlt, Timeout, Müll-Output (Validierung, dann Roh-Fallback) |
| **TextInserter** (App) | Clipboard-Snapshot, Text setzen, synthetisches Cmd+V, Clipboard wiederherstellen; Secure-Input-Erkennung | `NSPasteboard`, `CGEvent` + `post(tap:)`, `IsSecureEventInputEnabled()` | Bedienungshilfen fehlen beim Einfügen, Passwortfeld aktiv, Restore-Race |
| **PermissionCenter** (App) | Alle drei TCC-Berechtigungen prüfen/anfordern/überwachen, Onboarding treiben | `AVAudioApplication`, `CGPreflightListenEventAccess`, `AXIsProcessTrusted`, `CGPreflightPostEventAccess`, Deep-Links | Verweigert/entzogen: auf blockierte Fähigkeiten mappen, nie crashen |
| **SettingsStore** (Core) | Typisierte Config, menschenlesbares JSON, Live-Reload | `Codable`, File-Watch, `~/Library/Application Support/dictation-os/config.json` | Korruptes JSON: Defaults + Fehleranzeige |
| **HistoryStore** (Core) | Diktate der letzten 30 Tage als JSONL (roh + bereinigt + Timing), Crash-Netz-Audio-Rotation, abschaltbar | `FileHandle`-Append | Platte voll (best effort, nie fatal) |
| **MenuBarController** (App) | Status-Icon je Zustand, Menü (Modus-Toggles, Historie, Retry, Einstellungen), Benachrichtigungen | `NSStatusItem`, SF Symbols, `UNUserNotificationCenter`, SwiftUI-Settings | Keine (reine Darstellung) |

### State-Machine
Zustände: `onboarding`, `idle`, `recording(quelle: toggle|ptt)`, `provisionalPTT` (fn unten,
unter Halte-Schwelle), `transcribing`, `cleaning`, `inserting`, `error(art, recovery)`,
`blocked(fehlende Berechtigungen)`.

Happy Paths:
- `idle` → Mittelklick → `recording(toggle)` → Mittelklick → `transcribing` → (`cleaning`) → `inserting` → `idle`
- `idle` → fn runter → `provisionalPTT` (Audio läuft ab sofort!) → 300 ms erreicht → `recording(ptt)`
  → fn hoch → `transcribing` → … / fn hoch vor 300 ms → Audio verwerfen, zurück zu `idle`
- Ganz-Äußerungs-Snippet: `transcribing` → direkt `inserting` (LLM übersprungen)

Fehler-Mapping (die harten Constraints):

| Fehler | Erkennung | Zustand | Sichtbar für Oliver |
|---|---|---|---|
| Mikro verweigert/entzogen | Onboarding + Re-Check bei Trigger | `blocked(mikrofon)` | Icon mit Mikro-Slash, Menüpunkt „Mikrofonzugriff reparieren…" mit Deep-Link `Privacy_Microphone` |
| ASR-Crash/Timeout | in `transcribing` (Timeout 15 s + catch) | `error(asr, retry)` | Warn-Icon (auto-clear 10 s), Meldung „Aufnahme gesichert", Menü „Letzte Aufnahme erneut verarbeiten" (dank Disk-Crash-Netz) |
| Hotkey/Tap-Registrierung scheitert | Tap-Create nil beim Start oder nach Entzug | `blocked(inputMonitoring)` | Meldung nennt den betroffenen Trigger, Deep-Link `Privacy_ListenEvent`; Tap-Timeouts repariert der Watchdog still (Eskalation erst ab 3 Ausfällen/min) |
| Bedienungshilfen fehlen | Start-Preflight + Check direkt vor Paste | Degradation, kein Fehlerzustand: Text bleibt im Clipboard | Meldung „Text kopiert, Cmd+V drücken. Für Auto-Einfügen Bedienungshilfen aktivieren" + Deep-Link; Menü zeigt dauerhaft „Auto-Einfügen aus" |
| Ollama down / Modell fehlt / Timeout | in `cleaning` | fällt durch zu `inserting` mit Roh-Text | Badge am Icon + eine Meldung pro Session |
| Maximaldauer erreicht | in `recording` | auto → `transcribing` | Meldung „Maximallänge erreicht, verarbeite" |

Regel: **kein Fehler unterhalb von `blocked` verliert je Audio**. Die CAF-Datei auf Platte
existiert ab dem ersten Puffer.

### Berechtigungen (TCC)

| Fähigkeit | TCC-Dienst | API |
|---|---|---|
| Mikrofon | Microphone | Info.plist-Key + `AVAudioApplication.requestRecordPermission` (System-Prompt automatisch) |
| fn-Beobachtung (listen-only Tap) | Input Monitoring | `CGPreflightListenEventAccess` / `CGRequestListenEventAccess` |
| Mittelklick konsumieren (aktiver Tap) | Accessibility | `AXIsProcessTrustedWithOptions` (nur „Einstellungen öffnen"-Dialog, kein Auto-Grant) |
| Synthetisches Cmd+V | Accessibility (Post-Event) | `CGPreflightPostEventAccess` / `CGRequestPostEventAccess` |

Onboarding: ein SwiftUI-Fenster mit drei Zeilen (Mikrofon / Input Monitoring / Bedienungshilfen),
Live-Status (1-Hz-Poll solange offen, TCC hat keine Change-Notification), Erklärung was ohne
kaputt ist, „Erteilen"-Button, Deep-Links. Hinweis-Copy: Input-Monitoring-/Accessibility-Grants
greifen oft erst nach App-Neustart, Onboarding bietet „Jetzt neu starten" an, wenn es einen
frischen Grant erkennt. Laufzeit-Entzug: Re-Check bei Wake, Menü-Öffnen und an jeder
Nutzungsstelle; entzogen → `blocked`, nie Crash.

Unsicherheit (in M1 empirisch klären): ob ein aktiver Tap auf macOS 26 zusätzlich zu
Accessibility auch Input Monitoring braucht. Da die App beide ohnehin anfordert, wird das nie
nutzersichtbar.

### Event-Taps
**Zwei Taps**, getrennt nach Konsum-Semantik und Schadensradius:
1. **Maus-Tap**: `.cgSessionEventTap`, aktiv (`.defaultTap`), Maske `otherMouseDown|otherMouseUp`.
   Konfigurierter Button (Default 2 = Mittelklick) ohne Modifier → semantisches Event + `nil`
   zurück (konsumiert). Alles andere unverändert durchreichen.
2. **fn-Tap**: `.cgSessionEventTap`, **listen-only**, Maske `flagsChanged`, fn via
   `.maskSecondaryFn`-Übergang + KeyCode 63 als Gegenprobe. Kurze fn-Tipps erreichen das System
   konstruktionsbedingt unverändert.

Callback-Disziplin: nur Felder lesen und auf eine Queue legen, sofort zurückkehren (Schutz gegen
`kCGEventTapDisabledByTimeout`). Watchdog re-enabled.

Mittelklick-Konsum-Risiko (Tab-Schließen etc.): (a) **Modifier-Passthrough**, Mittelklick mit
gehaltenem Cmd/Opt/Ctrl/Shift wird nie konsumiert; (b) Trigger auf Buttons 3/4 umlegbar oder
deaktivierbar; (c) in `blocked`/`error`-Zuständen reicht der Tap alles durch (fail-open).
Per-App-Ausnahmeliste ist v2, Config-Schema sieht sie ab Tag 1 vor.

fn-Konflikt: Onboarding weist an, Systemeinstellungen → Tastatur → „🌐-Taste drücken für" auf
**Keine Aktion** zu stellen und Apples eigenes Diktat-Kürzel von fn zu nehmen. Zuverlässiges
Unterdrücken der Globus-Systemfunktion aus einem Session-Tap ist nicht verlässlich; M1 prüft es,
falls es doch geht, wird „fn bei Halten konsumieren" eine Option.

### Audio-Pipeline
- `AVAudioEngine`, Tap am `inputNode` im nativen Format (~48 kHz), 4096-Frame-Puffer,
  `AVAudioConverter` auf den ASR-Kontrakt: **16 kHz mono Float32**.
- Doppelte Senke: (1) RAM-Akkumulator für den Transcriber, (2) **Disk-Crash-Netz**
  `…/recordings/last.caf`, pro Puffer geschrieben. Rotation: letzte 3 behalten; nach
  erfolgreichem Einfügen gelöscht (Historie speichert nur Text).
- `engine.prepare()` beim Start: Trigger-zu-erstem-Sample praktisch 0 (der provisionalPTT-Pfad
  hängt daran).
- Maximaldauer Default 4 min (Config), dann Auto-Stopp + Verarbeiten. Bei
  Config-Change (AirPods weg): Engine-Neustart, mitten in Aufnahme → stoppen, Vorhandenes
  verarbeiten, melden.
- Energie-basiertes Silence-Trimming vorn/hinten (Whisper halluziniert auf Stille), per Flag,
  damit der Bake-off mit/ohne vergleichen kann.

### Snippet-Engine
- Config `…/dictation-os/snippets.json` (menschenlesbar, Live-Reload):
  `{ "snippets": [ { "id": "gold", "trigger": "slash gold", "aliases": [...], "expansion": "…", "mode": "whole_or_inline" } ] }`
- Matching auf dem Roh-Transkript: beide Seiten normalisieren (lowercase, NFKC, Interpunktion
  raus, Whitespace kollabieren, Zahl/Wort-Varianten), dann Token-Fenster-Scan (Fenster k±1 Tokens),
  Score = normalisierte Damerau-Levenshtein-Ähnlichkeit, Match ab 0,82 (pro Snippet tunebar).
  Fängt „Slash Gold.", „Slashgold", „Slash Golt" ab.
- Ganz-Äußerung zuerst: gesamtes normalisiertes Transkript ≈ Trigger → Output ist exakt die
  Expansion, LLM übersprungen.
- **Inline + LLM (ab v1, explizit gewünscht):** gematchte Spanne wird durch Sentinel `⟦S:gold⟧`
  ersetzt → Bereinigung läuft mit Prompt-Regel „⟦…⟧-Tokens unverändert durchreichen" → Prüfung,
  dass alle Sentinels überlebt haben → Expansion einsetzen. Sentinel zerstört? Fallback: Segmente
  um das Snippet herum getrennt bereinigen und zusammensetzen. Das LLM kann eine Expansion nie
  fressen oder umschreiben.

### Ollama-Integration
- `POST /api/chat`, `stream:false`, `keep_alive:"60m"`, `temperature:0.1`,
  `num_predict ≈ 2x Input-Token-Schätzung`. Beim 30b: `"think": false`.
- System-Prompt (Skizze): Diktat-Postprozessor; Input ist Roh-Transkript zwischen ⟪⟫, DE/EN
  gemischt; Output NUR der bereinigte Text (keine Anführungszeichen, kein Kommentar, keine
  Antworten); Sprachmix exakt erhalten, nie übersetzen; Füllwörter (äh, ähm, halt, sozusagen,
  quasi, like, you know), Fehlstarts, Stotterer raus; Interpunktion/Groß-Klein/offensichtliche
  Grammatik fixen; nicht zusammenfassen, nichts hinzufügen, Fragen im Text bleiben Fragen;
  ⟦…⟧ unverändert. Plus 3 bis 4 Few-Shot-Paare (rein DE, DE mit EN-Termen, mit Frage, mit Sentinel).
- Guards: Health-Check `GET /api/tags` bei Start und Modelwechsel (erkennt auch fehlendes
  Modell; App pullt nie selbst, das macht das Install-Skript). Timeout 5 s → Roh-Text.
  Output-Validierung: verwerfen bei Länge <40 % oder >160 % des Inputs oder fehlenden Sentinels.
  Warm-up-Request beim App-Start, damit das erste Diktat des Tages nicht +2 s kostet.

### Build & Packaging
```
dictation-os/
├── README.md / PRD.md
├── Package.swift              # Deps: FluidAudio, WhisperKit
├── Sources/DictationCore/     # StateMachine, Transcriber-Protokoll, SnippetEngine,
│                              # CleanupEngine, SettingsStore, HistoryStore
├── Sources/DictationApp/      # main, AppCoordinator, TriggerManager, AudioRecorder,
│                              # Transcriber-Impls, TextInserter, PermissionCenter,
│                              # MenuBarController, Onboarding
├── Sources/asr-bakeoff/       # M0-CLI
├── Tests/DictationCoreTests/  # StateMachine, Fuzzy-Matcher, OllamaClient (gemockt), Settings
├── Resources/                 # Info.plist.template, Icons
└── scripts/
    ├── build-app.sh           # swift build -c release → .app zusammenbauen → codesign
    ├── install-models.sh      # der einzige Online-Schritt, idempotent
    ├── make-cert.md           # einmalige Anleitung: selbstsigniertes Zertifikat
    └── run-dev.sh
```
- `build-app.sh`: `swift build -c release --arch arm64` → `Dictation.app`-Struktur → Info.plist
  rendern → `codesign --force --sign "dictation-dev" --identifier com.olli.dictation-os` →
  nach `/Applications` (stabiler Pfad hilft TCC).
- Info.plist: `CFBundleIdentifier=com.olli.dictation-os` (für immer eingefroren),
  `LSUIElement=true` (nur Menüleiste), `NSMicrophoneUsageDescription`,
  `LSMinimumSystemVersion=26.0`.
- `install-models.sh`: (1) `ollama pull qwen3:4b-instruct-2507`, (2) Parakeet-v3-CoreML von
  HF `FluidInference/parakeet-tdt-0.6b-v3-coreml` in den FluidAudio-Offline-Pfad stagen,
  (3) WhisperKit-Modellordner von `argmaxinc/whisperkit-coreml` (large-v3-turbo), (4) Checksummen
  prüfen, Report. Danach lädt die App strikt lokal; kein Nicht-localhost-Traffic.
- Login-Item optional via `SMAppService.mainApp.register()` (Menü-Toggle, Default aus).
- Gatekeeper: lokal gebaute Binaries haben kein Quarantäne-Attribut, kein Problem.

## Meilensteine (jeder einzeln verifizierbar)

- **M0 — Toolchain + ASR-Bake-off (Entscheidungs-Gate).** Aktuelle CLT installieren, Hello-World
  mit `swift build` beweisen. `asr-bakeoff`-CLI: ~15 echte WAV-Diktate (rein DE, DE+EN, rein EN,
  Snippet-Trigger) durch alle drei Engines, Ausgabe Transkript + Wall-Time nebeneinander.
  **Exit:** Default-Engine anhand Olivers Stimme gewählt, Latenzbudget mit echten Zahlen gefüllt.
  **✅ ERLEDIGT (2026-07-05):** Toolchain Swift 6.3.3 + macOS-26.5-SDK; Hello-World gebaut;
  Bake-off über 15 Diktate gelaufen; Default = WhisperKit (siehe Entscheidung in §2 oben).
- **M1 — TCC- + Trigger-Spike (riskanteste Technik zuerst).** Minimale .app: Menüleisten-Icon,
  beide Taps, loggt semantische Trigger, konsumiert Mittelklick, fn-Schwellen-Diskriminierung.
  Selbstsigniertes Zertifikat + Build-Skript. **Exit:** 3x Rebuild ohne TCC-Neuabfrage;
  Toggle + fn-Halten/Tippen nachweislich korrekt; Watchdog-Recovery beobachtet; fn-Unterdrückungs-
  Frage empirisch beantwortet.
  **✅ ERLEDIGT (2026-07-05):** Designated Requirement identitätsbasiert und über 3 Rebuilds stabil,
  Rechte kleben (keine Neuabfrage). Mittelklick-Toggle + Konsum ok; fn HOLD/TAP unterschieden.
  Befund: listen-only-fn-Tap braucht nur Input Monitoring, aktiver Maus-Tap braucht Accessibility
  (beide werden angefordert). fn-System-Verhalten nicht unterdrückbar (listen-only) -> Globe-Taste
  auf "Keine Aktion" (Onboarding-Empfehlung bleibt). Watchdog-Logik vorhanden, Sabotage-Test in M3.
  Details: `SESSION-LOG.md`.
- **M2 — Kern-Diktatschleife.** Recorder (16-kHz-Pipeline + Crash-Netz) → gewählter Transcriber →
  TextInserter (Snapshot/Paste/Restore, Secure-Input-Erkennung). Settings hartkodiert.
  **Exit:** Trigger → 15 s gemischt DE/EN sprechen → Text landet in fokussierter App;
  Stopp-zu-Einfügen gemessen und ≤2 s.
  **✅ ERLEDIGT (2026-07-05):** Schleife komplett implementiert (AudioRecorder mit Crash-Netz +
  Maximaldauer, WhisperKit in der App mit Dummy-Inference-Warm-up, TextInserter mit Secure-Input-
  Degradation, Mikrofon-TCC, AppCoordinator mit Timing-Log). Tests grün, App signiert installiert
  (Designated Requirement unverändert, TCC-Rechte bleiben). **Exit on-device nachgewiesen mit
  Olivers echten Diktaten (16 Stück):** 15,4 s gemischt DE/EN → Stopp-zu-Einfügen **0,71 s**;
  alle Diktate bis ~15 s zwischen 0,58 und 1,29 s; selbst 80-s-Monologe nur ~3,4 s. Ein Launch-Bug
  (prepare() auf leerem AVAudioEngine-Graph, still verschluckte Exception) wurde am selben Tag
  gefunden und gefixt; Launch-Smoke-Test ist jetzt Pflicht (siehe `CLAUDE.md` + `SESSION-LOG.md`).
- **M3 — State-Machine + Fehler-Härtung.** Voller Zustandsautomat, Status-Icons, Meldungen,
  geführte Berechtigungs-Flows. Test per Sabotage: Mikro mitten in Session entziehen,
  Modelldateien löschen, Accessibility entziehen, fn während Transkription halten.
  **Exit:** jeder harte Fehlerfall zeigt genau seine spezifizierte Reaktion, null Crashes.
  **✅ ERLEDIGT (2026-07-06):** `DictationMachine` in DictationCore,
  test-first (36 Tests grün, alle Übergänge inkl. illegaler). Coordinator als Effekt-Interpreter,
  ASR-Timeout 15 s, Retry aus dem Crash-Netz (Menü), Fehler-Auto-Clear 10 s, Fail-open-Taps,
  Berechtigungs-Re-Checks (Start/Wake/Menü/Nutzung + 1-Hz-Poll in blocked, Selbstheilung nach
  TCC-Reset), Meldungen (provisional Notifications). Modelle jetzt strikt offline
  (download:false + expliziter Ordner). Sabotage bestanden: Modelldateien weg -> geführter
  Fehler in 8 ms, kein Crash, Recovery nach Restore; Crash-Netz hat einen echten App-Abbruch
  mitten im Diktat überlebt. **Mikro-Entzug live bestanden** (blocked -> Selbstheilungs-Prompt ->
  idle in 2 s, nächstes Diktat normal); Retry + fn-während-Transkription über die getestete
  Maschine abgedeckt; Accessibility-Entzug als manueller Test dokumentiert. Null Crashes über
  einen Abend Realbetrieb. Details + eine Sprach-Erkennungs-Beobachtung für M4/M5:
  `SESSION-LOG.md`.
- **M4 — Bereinigungs-Engine.** OllamaClient, Prompt + Few-Shots, Timeout/Fallback/Validierung,
  Warm-up, Schnell/Qualitäts-Umschalter, Kurz-Diktat-Skip. **Exit:** Bereinigung addiert ≤1 s
  p50 auf echten Diktaten; Fallback mit gestopptem Ollama verifiziert; kein Übersetzen/Antworten
  auf adversarialem Testset (Inputs mit Fragen/Anweisungen).
  **✅ ERLEDIGT (2026-07-06):** CleanupEngine in DictationCore (20 Unit-Tests, Mock-Transport),
  cleaning-Route in der Maschine, Menü-Umschalter, Timing um cleanup-Segment erweitert.
  Kern-Erkenntnis: Prosa-Prompts reichen NICHT (das 4b führte diktierte Anweisungen aus,
  übersetzte, fasste zusammen) -- **JSON-Daten-Framing** ({"transcript": …} -> {"cleaned": …},
  format:json) stoppt das; der Rest fällt in die Guards (Längen-Gate 40-160 %, deterministischer
  Sprachwechsel-Guard gegen Übersetzungen, Sentinel-Schutz). Ins Einfügen gelangt nie
  übersetzter/beantworteter Text. Latenz p50 0,75 s (echtes Modell, warm). Ollama-down live
  bewiesen (raw-only-Modus). Tag-Korrektur: Default heißt jetzt `qwen3:4b-instruct` (Upstream-
  Rename, gleiche 2507-Gewichte); 30b-Template neu gepullt, damit `think:false` greift.
  Details: `SESSION-LOG.md`.
- **M5 — Snippets (ganz + inline) + Settings + Historie.** snippets.json + Fuzzy-Matcher
  (unit-getestet gegen echte ASR-Varianten aus dem M0-Korpus), Sentinel-Komposition mit
  Bereinigung, config.json-Live-Reload, 30-Tage-Text-Historie + Menü. **Exit:** schlampig
  gesprochenes „slash gold" expandiert korrekt, ganz und inline, mit Bereinigung an und aus.
  **✅ ERLEDIGT (2026-07-06):** SnippetEngine/SettingsStore/HistoryStore test-first (Suite: 85
  Tests grün), Matcher gegen die ECHTEN M0-Transkripte verifiziert („slash gold", „Slashgold",
  „Slash Golt.", sloppy inline — alle treffen; Parakeets „slash go it" korrekt nicht).
  Sentinel-Invariante: jede Cleanup-Rückfallebene liefert den Sentinel-Text roh zurück,
  Komposition ergibt IMMER die Expansion. Live-Reload beider Speicherstile im Log bewiesen.
  Sprach-Re-Run gegen Fehl-Detektion (fr-Fall) eingebaut. **Exit live bestätigt:** Oliver
  diktierte im Realbetrieb einen 12,9-s-Satz mit inline „slash gold" — Match, Sentinel durch die
  Bereinigung, Expansion korrekt eingefügt (stop-to-insert 1,48 s). Ganz-Äußerung ist gegen das
  echte M0-Transkript unit-bewiesen. Bonus-Befund: „slash mail" als „Slash man" verhört →
  korrekt KEIN Match (0,80 < 0,82); per Alias behoben (Live-Reload). Details: `SESSION-LOG.md`.
- **M6 — Onboarding + Politur + Installationspfad.** Onboarding-Fenster, Settings-UI,
  `install-models.sh` end-to-end, Login-Item, Welt-`CLAUDE.md`/`README`, Offline-Verifikation
  (Netzverkehr inspizieren: null Nicht-localhost-Calls). **Exit:** Walkthrough von git clone bis
  funktionierendem Diktat nur mit dokumentierten Schritten.
  Politur-Kandidat aus M2-Feedback (2026-07-05, mit Oliver vereinbart): **schwebender
  Aufnahme-Indikator** im Wispr-/Siri-Stil (kleines Always-on-top-Panel, sichtbar bei Aufnahme
  und Verarbeitung), zusätzlich zum Menüleisten-Icon und dem orangen System-Mikrofonpunkt.
  **✅ ERLEDIGT (2026-07-06) — v1 KOMPLETT:** Onboarding-Fenster (3 Zeilen, 1-Hz-Live-Status,
  Grant-Buttons, Deep-Links, Neustart-Angebot bei frischem Grant), schwebender Indikator (rot
  Aufnahme / orange Verarbeitung), Login-Item-Toggle, install-models.sh staged jetzt an die
  ECHTEN Lesepfade der App (vorher Repo-lokal ins Leere; end-to-end + idempotent verifiziert),
  README-Walkthrough. **Offline-Beweis:** lsof-Sampling über den Launch (inkl. Modell-Load +
  Ollama-Warm-up): einzige Verbindung localhost:11434, null Nicht-localhost-Calls.
  Abweichung dokumentiert: Settings-UI auf v2 verschoben (config.json + Menü-Toggles sind die
  v1-Oberfläche). Details: `SESSION-LOG.md`.

## Festgelegte Defaults (im Plan änderbar, danach per Config)
- Halte-Schwelle fn: 300 ms · Maximaldauer: 4 min · Cleanup-Timeout: 5 s · ASR-Timeout: 15 s
- Historie: 30 Tage Text (roh + bereinigt), abschaltbar; Audio nur Crash-Netz (letzte 3, nach
  Erfolg gelöscht)
- Bereinigung: standardmäßig an, Modell `qwen3:4b-instruct` (hieß bei Planung `-2507`, Upstream-
  Rename, gleiche Gewichte), Qualitätsmodus `qwen3:30b-a3b`
- App-Name „Dictation OS", Bundle-ID `com.olli.dictation-os`
- Login-Item: aus · Onboarding-Empfehlung: Globus-Taste auf „Keine Aktion"

## Top-Risiken
1. **fn/Globus-Kollision mit Systemverhalten** — listen-only + Schwelle + „Keine Aktion"-Setting;
   Rest-Risiko: Globus-Features weg solange aktiviert; Trigger einzeln abschaltbar. M1 klärt.
2. **Parakeet-Code-Switching-Qualität** — dafür existiert M0; Fallback WhisperKit-turbo; wenn der
   die Latenz reißt: gechunktes Vor-Transkribieren (Protokoll dafür vorbereitet).
3. **TCC/selbstsigniertes Zertifikat auf macOS 26** — M1 beweist es, bevor Produktcode darauf
   baut. Worst Case: kostenloses Apple-ID-Dev-Zertifikat, das eine minimale Xcode-Installation
   erzwingt (verletzt eine Präferenz, keinen harten Constraint).
4. **SwiftPM-ohne-Xcode-Kanten** bei Dependencies (Resource-Bundles, CoreML-Kompilierung) —
   FluidAudio/WhisperKit gelten als pure SwiftPM; M0/M1 verifizieren statt anzunehmen.
5. **LLM-Umschreibe-Schäden** (übersetzen, eingebettete Fragen beantworten) — Few-Shots +
   Längen-Validierung + adversariales Testset in M4; Bereinigung jederzeit abschaltbar.
6. **Secure-Input-Felder** (Passwörter, manche Terminals) blocken synthetisches Paste —
   `IsSecureEventInputEnabled()` erkennt es, Degradation zu Clipboard + Meldung.

## Verifikation (gesamthaft)
- Unit-Tests in `DictationCoreTests`: State-Machine-Übergänge inkl. aller Fehlerpfade,
  Fuzzy-Matcher gegen echte ASR-Varianten, OllamaClient gegen Mock (Timeout, Müll-Output,
  fehlendes Modell), Settings-Reload mit korruptem JSON.
- Latenz-Nachweis: Timing-Log (Aufnahme-Ende → ASR fertig → Cleanup fertig → eingefügt) über
  ≥20 echte Diktate, p50 ≤2 s.
- Sabotage-Skript (M3): Berechtigungen entziehen, Ollama stoppen, Modelldateien wegbewegen,
  Gerät trennen — je erwarteter Zustand, null Crashes.
- Offline-Beweis (M6): Netzwerkverkehr der laufenden App inspizieren, null Nicht-localhost-Verbindungen.
- Realbetrieb: eine Woche Parallelbetrieb neben Wispr Flow, Historie vergleichen.
