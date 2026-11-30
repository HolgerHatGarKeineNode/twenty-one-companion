#!/usr/bin/env bash
#
# Wendet unsere lokalen Patches idempotent auf die NativePHP-Kotlin-Dateien an
# (FileChooser, Icon-Hintergrund, Gradle-Strip und -Signatur). Ziel ist, so nah wie
# moeglich am Paket zu bleiben: deckt ein NativePHP-Release einen Patch ab, fliegt er raus.
#
# ZWEI ZIELE:
#   1. vendor/nativephp/mobile/resources/androidstudio/…  (Template — Quelle beim
#      ERSTEN Scaffold; git-ignored, wird von composer install überschrieben)
#   2. nativephp/android/…  (generiertes Projekt, das gradlew BAUT — native:run
#      regeneriert es NICHT, wenn es schon existiert, also hier direkt patchen)
#
# NUTZUNG: nach composer install/update UND vor jedem gradlew-Build ausführen:
#   bash scripts/apply-vendor-patches.sh
#
# Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."

REL_ENV="app/src/main/java/com/nativephp/mobile/bridge/LaravelEnvironment.kt"
REL_MAIN="app/src/main/java/com/nativephp/mobile/ui/MainActivity.kt"
REL_WEBVIEW="app/src/main/java/com/nativephp/mobile/network/WebViewManager.kt"
REL_ICONBG="app/src/main/res/drawable/ic_launcher_background.xml"
REL_GRADLE="app/build.gradle.kts"

# Drittes Ziel, PHP statt Kotlin und OHNE generiertes Pendant: die Datei, aus der
# NativePHP das AndroidManifest bei jedem native:run/native:package neu erzeugt.
# Sie wird seit NativePHP 4.4.0 nicht mehr GEPATCHT, sondern nur noch GEPRUEFT —
# siehe pruefe_deeplink_scoping() am Dateiende.
RUNS_ANDROID_PHP="vendor/nativephp/mobile/src/Concerns/RunsAndroid.php"

# (Basisverzeichnis, Label) — nur existierende werden gepatcht.
TARGETS=(
  "vendor/nativephp/mobile/resources/androidstudio|Template (vendor)"
  "nativephp/android|Build (nativephp)"
)

entferne_opcache_altlast() {  # $1 = Pfad zu LaravelEnvironment.kt
  local f="$1"
  # ENTFERNT am 2026-11-30 (NativePHP 4.9.0): die Patches "Phase 3" (opcache.file_cache
  # in die on-device php.ini) und "Phase 3b" (den Cache bei jeder Bundle-Extraktion
  # leeren). Upstream macht seit PR #764 beides selbst: `opcacheSettings()` setzt
  # `opcache.file_cache` auf `cacheDir/opcache` und `validate_timestamps=0` nur im
  # Release, und jede Extraktion ruft `clearOpcacheFileCache()`, bevor PHP laeuft —
  # derselbe Schutz gegen stalen Bytecode nach einem App-Update, den 3b erzwang.
  # Phase 3 griff unter 4.9.0 schon nicht mehr (ihr `grep -q opcache.file_cache` traf
  # den Upstream-Text), 3b leerte nur noch `filesDir/opcache`, das niemand mehr nutzt.
  # Bei einem Downgrade unter 4.9.0 muessen beide zurueck — sie stehen in der
  # Git-History dieser Datei.
  #
  # Was bleibt, ist das Aufraeumen: ein Template oder Projekt, das ein frueherer Lauf
  # gepatcht hat, traegt noch die Wipe-Zeile. Sie ist immer eine GANZE Zeile mit dem
  # Marker `OPTIMIZE-opcache-wipe` und stammt immer aus diesem Skript — Vendor-Code
  # traegt ihn nie.
  if grep -q 'OPTIMIZE-opcache-wipe' "$f"; then
    { grep -v 'OPTIMIZE-opcache-wipe' "$f" || true; } > "$f.tmp" && mv "$f.tmp" "$f"
    echo "    [+] opcache-Altlast entfernt (NativePHP leert den Cache seit 4.9.0 selbst)"
  else
    echo "    [=] keine opcache-Altlast"
  fi
  # ENTFERNT am 2026-09-01 (NativePHP 4.3.1): der Extract-Gate-Patch. Upstream
  # loest denselben Bug jetzt selbst — LaravelEnvironment.kt:281-293 liest
  # `currentId` primaer aus der `.version`-Datei, die bei der Extraktion mit der
  # embeddedId beschrieben wird (:346); der Rueckfall auf die .env-Neuberechnung
  # ist dort ausdruecklich als Legacy markiert. Das ist dieselbe Aufloesung, die
  # unser Patch erzwungen hat.
}

patch_iconbg() {  # $1 = Pfad zu ic_launcher_background.xml
  local f="$1"
  # Adaptive-Icon-Hintergrund von weiß (NativePHP-Default) auf schwarz. Der
  # Foreground ist eine schwarze Rundecken-Form mit transparenten Ecken — auf
  # weißem BG scheinen dort weiße Ecken durch (Bug-Report). Schwarz macht es nahtlos.
  if grep -q '#ffffff' "$f"; then
    # `sed` laeuft hier ohne /g und ersetzt nur das ERSTE Vorkommen. Traegt die
    # Datei nach einem NativePHP-Update zwei weisse Farbwerte (Verlauf, zweite
    # Ebene), meldete der alte Test `grep -q '#000000'` trotzdem Erfolg, waehrend
    # die zweite Zeile weiss blieb. Deshalb zusaetzlich die ABWESENHEIT des alten
    # Wertes pruefen und im Fehlerfall zurueckrollen.
    cp "$f" "$f.vor-patch"
    sed -i 's/#ffffff/#000000/' "$f"
    if ! grep -q '#000000' "$f" || grep -q '#ffffff' "$f"; then
      mv "$f.vor-patch" "$f"
      echo "FEHLER: Icon-BG-Patch griff nicht ($f) — Datei geändert (NativePHP-Update?)." >&2
      echo "        Datei auf den Vendor-Stand zurueckgesetzt — kein Halbstand." >&2
      exit 1
    fi
    rm -f "$f.vor-patch"
    echo "    [+] Icon-Hintergrund schwarz (#000000)"
  else
    echo "    [=] Icon-Hintergrund bereits schwarz"
  fi
}

# ENTFERNT am 2026-09-01 (NativePHP 4.3.1): patch_main(), der den Queue-Worker um
# 6 s verzoegerte. Upstream verzoegert selbst — MainActivity.kt:120
# `WORKER_START_DELAY_MS = 2500L`, angewandt auf den Kaltstart-Pfad in :240-244;
# :546-549 haelt fest, dass der Worker bewusst nicht mehr in LaravelInit startet.
#
# Der Patch war nicht nur ueberfluessig, sondern in 4.3.1 schaedlich: sein Anker
# `queueWorker = PHPQueueWorker(phpBridge).also { it.start() }` trifft dort DREI
# Stellen statt einer (gemessen am gepatchten Ergebnis: :251, :941, :1025). Die
# erste liegt INNERHALB von Upstreams eigenem 2500-ms-postDelayed, macht daraus
# also 8,5 s; die beiden anderen sitzen an den Hot-Reload-Neustarts nach
# shutdownPersistentRuntime()/bootPersistentRuntime(), wo eine Kaltstart-
# Verzoegerung nie hingehoerte. Deshalb entfernt und nicht angepasst.

patch_filechooser_webview() {  # $1 = Pfad zu WebViewManager.kt
  local f="$1"
  # Der NativePHP-WebView verdrahtet onShowFileChooser NICHT → ein HTML-
  # <input type=file> öffnet auf dem Gerät nichts (Android-Default gibt false
  # zurück). Das lähmt u.a. den Chat-„Bild anhängen"-Button. Fix: Callback im
  # companion object halten + Override, der den nativen Picker via
  # FileChooserParams.createIntent() über die Activity startet.
  # ZWEI Bloecke, aber EIN Feature: der Override aus Block 2 referenziert die
  # Felder aus Block 1. Traf nur Block 1, meldete der Lauf zwar exit 1, liess die
  # Datei aber halb gepatcht liegen — und `grep -q FILE_CHOOSER_REQUEST_CODE` liest
  # diesen Rest beim naechsten Lauf als "bereits vorhanden". Deshalb eine
  # Sicherungskopie fuer die GANZE Funktion: scheitert Block 2, geht auch Block 1
  # zurueck.
  cp "$f" "$f.vor-patch"
  if ! grep -q 'FILE_CHOOSER_REQUEST_CODE' "$f"; then
    awk '
      /var shared: WebViewManager\? = null/ && !d {
        print
        print "        var fileChooserCallback: ValueCallback<Array<Uri>>? = null // FILECHOOSER"
        print "        const val FILE_CHOOSER_REQUEST_CODE = 51426 // FILECHOOSER"
        d=1; next }
      { print }
    ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    grep -q 'FILE_CHOOSER_REQUEST_CODE' "$f" \
      || { mv "$f.vor-patch" "$f"
           echo "FEHLER: FileChooser-Companion-Patch griff nicht ($f) — Anker gedriftet (NativePHP-Update?)." >&2
           echo "        Datei auf den Vendor-Stand zurueckgesetzt — kein Halbstand." >&2
           exit 1; }
    echo "    [+] FileChooser Companion-Halter"
  else
    echo "    [=] FileChooser Companion-Halter bereits vorhanden"
  fi
  if ! grep -q 'onShowFileChooser' "$f"; then
    awk '
      /return object : WebChromeClient\(\) \{/ && !d {
        print
        print "            override fun onShowFileChooser("
        print "                webView: WebView?,"
        print "                filePathCallback: ValueCallback<Array<Uri>>?,"
        print "                fileChooserParams: FileChooserParams?"
        print "            ): Boolean {"
        print "                WebViewManager.fileChooserCallback?.onReceiveValue(null)"
        print "                WebViewManager.fileChooserCallback = filePathCallback"
        print "                return try {"
        print "                    (context as? Activity)?.startActivityForResult("
        print "                        fileChooserParams?.createIntent(), WebViewManager.FILE_CHOOSER_REQUEST_CODE"
        print "                    )"
        print "                    true"
        print "                } catch (e: Exception) {"
        print "                    WebViewManager.fileChooserCallback = null"
        print "                    false"
        print "                }"
        print "            }"
        d=1; next }
      { print }
    ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    grep -q 'onShowFileChooser' "$f" \
      || { mv "$f.vor-patch" "$f"
           echo "FEHLER: onShowFileChooser-Patch griff nicht ($f) — Anker gedriftet (NativePHP-Update?)." >&2
           echo "        Datei auf den Vendor-Stand zurueckgesetzt — auch der Companion-" >&2
           echo "        Halter aus Block 1, denn ohne den Override ist er toter Code." >&2
           exit 1; }
    echo "    [+] onShowFileChooser-Override"
  else
    echo "    [=] onShowFileChooser-Override bereits vorhanden"
  fi
  rm -f "$f.vor-patch"
}

patch_filechooser_main() {  # $1 = Pfad zu MainActivity.kt
  local f="$1"
  # Ergebnis des FileChooser-Intents zurück an den WebView-Callback routen.
  # MainActivity hat (Stand 3.x) kein onActivityResult — die Kamera nutzt eigene
  # Launcher. Darum hier eines ergänzen, das nur unseren Request-Code behandelt.
  #
  # ANKER GEWEITET am 2026-09-11 (NativePHP 4.4.0). Bis 4.3.2 lautete die
  # Klassendeklaration woertlich
  #     class MainActivity : FragmentActivity(), WebViewProvider {
  # 4.4.0 haengt ein weiteres Interface an (PR #379, „Deliver native events to
  # webview screens on Android"):
  #     class MainActivity : FragmentActivity(), WebViewProvider, NativeElementBridge.WebEventSink {
  # Der woertliche Anker traf damit nicht mehr — und weil das Vendor-Template das
  # ERSTE Ziel ist, brach der ganze Lauf dort ab, bevor das generierte Projekt
  # (das gradlew wirklich baut) auch nur erreicht war. Verankert bleibt deshalb
  # nur der stabile Teil der Zeile; welche Interfaces hinter WebViewProvider noch
  # folgen, ist egal.
  #
  # Der geweitete Anker muss aber GENAU EINMAL treffen. awk setzt ueber die
  # Zaehlung nur an der ERSTEN Fundstelle ein; traefe er zwei Deklarationen
  # (Upstream fuehrt eine zweite Activity ein, ein Refactoring spaltet die
  # Klasse), landete das Routing still in der falschen — und
  # `grep -q FILE_CHOOSER_REQUEST_CODE` meldete ab dem naechsten Lauf `[=]`.
  # Deshalb zaehlt derselbe awk-Pass die Treffer und faellt bei allem ausser
  # genau 1 aus, ohne die Datei anzufassen.
  if ! grep -q 'FILE_CHOOSER_REQUEST_CODE' "$f"; then
    local rc=0
    awk '
      /^class MainActivity : FragmentActivity\(\), WebViewProvider[,[:space:]].*\{[[:space:]]*$/ {
        treffer++
        if (treffer == 1) {
          print
          print "    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {"
          print "        super.onActivityResult(requestCode, resultCode, data)"
          print "        if (requestCode == WebViewManager.FILE_CHOOSER_REQUEST_CODE) {"
          print "            val results = WebChromeClient.FileChooserParams.parseResult(resultCode, data)"
          print "            WebViewManager.fileChooserCallback?.onReceiveValue(results)"
          print "            WebViewManager.fileChooserCallback = null"
          print "        }"
          print "    }"
          next
        }
      }
      { print }
      END { exit (treffer == 1 ? 0 : 3) }
    ' "$f" > "$f.tmp" || rc=$?
    if [ "$rc" -ne 0 ]; then
      rm -f "$f.tmp"
      echo "FEHLER: onActivityResult-FileChooser-Patch griff nicht ($f) — die" >&2
      echo "        MainActivity-Klassendeklaration matcht nicht genau einmal" >&2
      echo "        (Anker gedriftet, NativePHP-Update?). Datei unveraendert." >&2
      echo "        Ohne dieses Routing liefert ein <input type=file> im WebView nie" >&2
      echo "        ein Ergebnis zurueck — der \"Bild anhaengen\"-Knopf im Chat bleibt tot." >&2
      exit 1
    fi
    mv "$f.tmp" "$f"
    grep -q 'FILE_CHOOSER_REQUEST_CODE' "$f" \
      || { echo "FEHLER: onActivityResult-FileChooser-Patch griff nicht ($f) — Anker gedriftet (NativePHP-Update?)." >&2; exit 1; }
    echo "    [+] onActivityResult FileChooser-Routing"
  else
    echo "    [=] onActivityResult FileChooser-Routing bereits vorhanden"
  fi
}

# ENTFERNT am 2026-09-01 (NativePHP 4.3.1): patch_gradle_profileable(). Der Block
# war aus 4.3.0 zurueckportiert und steht jetzt im Original — app/build.gradle.kts:98
# `create("profileable")` inklusive isMinifyEnabled, Debug-Signing und
# matchingFallbacks. Der Patch meldete dementsprechend schon `[=]`.

patch_gradle_strip() {  # $1 = Pfad zu app/build.gradle.kts
  local f="$1"
  # AGP strippt native Bibliotheken beim Verpacken — der Task `stripReleaseDebugSymbols`
  # laeuft auch. `keepDebugSymbols.add("**/*.so")` macht ihn wirkungslos: das Ergebnis in
  # intermediates/stripped_native_libs/ meldet trotzdem "not stripped".
  #
  # Gemessen am 2026-08-28 in libphp_wrapper.so (32,17 MB unkomprimiert im APK):
  #   .symtab 1,83 MB · .strtab 1,10 MB · dazu .debug_info/-str/-line/-loc/-ranges
  # Auch libc++_shared.so ist ungestrippt. Die uebrigen vier .so kommen bereits
  # gestrippt aus ihren Quellen — der Patch aendert an ihnen nichts.
  #
  # Warum das gefahrlos ist: strip entfernt `.symtab`, `.strtab` und die `.debug_*`-
  # Sektionen. Die DYNAMISCHE Symboltabelle `.dynsym`, ueber die dlopen/dlsym und der
  # Linker aufloesen, bleibt unangetastet — PHPs Extension-Laden haengt an ihr.
  #
  # Warum wir die Symbole nicht brauchen: es gibt in diesem Projekt KEIN
  # Crash-Reporting (kein Crashlytics/Sentry/Bugsnag/ACRA — gegengeprueft), und es gibt
  # keine Play Console, die eine Symboldatei entgegennaehme. Ein nativer Stacktrace
  # waere ohnehin nur lokal per ndk-stack auswertbar, und dafuer steht die
  # unstrippierte Binary im Build-Ordner weiterhin bereit.
  if grep -q 'OPTIMIZE-STRIP' "$f"; then
    echo "    [=] keepDebugSymbols bereits eingeschraenkt"
    return 0
  fi
  local anchor='keepDebugSymbols.add("**/*.so")'
  if ! grep -qF "$anchor" "$f"; then
    echo "    [!] keepDebugSymbols-Anker nicht gefunden in $f" >&2
    echo "        NativePHP hat das Gradle-Template geaendert. Pruefen, ob die" >&2
    echo "        Bibliotheken noch ungestrippt ausgeliefert werden:" >&2
    echo "        file <apk-entpackt>/lib/arm64-v8a/libphp_wrapper.so" >&2
    exit 1
  fi
  cp "$f" "$f.vor-patch"
  perl -0777 -i -pe 's{^([ \t]*)\Qkeep\EDebugSymbols\.add\("\*\*/\*\.so"\)[ \t]*$}
                     {$1// OPTIMIZE-STRIP: Zeile bewusst entfernt — sie machte den\n$1// stripReleaseDebugSymbols-Task wirkungslos und lieferte 2,9 MB\n$1// Symboltabellen mit aus. Begruendung in scripts/apply-vendor-patches.sh.}mx' "$f"
  # Zwei Pruefungen statt einer: `s///` laeuft ohne /g und ersetzt nur das ERSTE
  # Vorkommen. Stuenden zwei keepDebugSymbols-Zeilen im Gradle-Block, waere der
  # Marker gesetzt (ab dem naechsten Lauf also `[=]`) und die zweite Zeile machte
  # den Patch trotzdem wirkungslos — ein Halbstand, den nie wieder jemand sieht.
  # Deshalb auch die ABWESENHEIT des Ankers pruefen, sonst der Vendor-Stand zurueck.
  if ! grep -q 'OPTIMIZE-STRIP' "$f" || grep -qF "$anchor" "$f"; then
    mv "$f.vor-patch" "$f"
    echo "    [!] Strip-Patch griff nicht oder nur teilweise — keepDebugSymbols steht" >&2
    echo "        weiterhin in $f. Datei auf den Vendor-Stand zurueckgesetzt." >&2
    exit 1
  fi
  rm -f "$f.vor-patch"
  echo "    [+] keepDebugSymbols entfernt (native Bibliotheken werden gestrippt)"
}

signier_schemata_zustand() {  # $1 = Pfad zu app/build.gradle.kts
  # Zustand der drei Signaturflags als FUENF Zahlen:
  #   <Anker> <V1=true> <V2=true> <V3=true> <alle V1..V3-Zuweisungen im Block>
  # Gezaehlt wird ausschliesslich INNERHALB von create("release") { … } — ueber die
  # Klammertiefe, nicht ueber die ganze Datei. Eine Zuweisung in einem anderen
  # signingConfig (debug, ein kuenftiges upstream-Template) belegt hier nichts.
  # Die fuenfte Zahl faengt den Fall ab, dass upstream selbst ein
  # `enableV3Signing = false` dazustellt: es zaehlt dann in `alle`, aber nicht in
  # `v3`, und die Gleichheit alle==3 faellt. Ohne sie staende unsere Zeile oben im
  # Block und die fremde weiter unten — in Kotlin gewinnt die letzte Zuweisung,
  # und der Patch waere still wirkungslos.
  awk '
    /^[ \t]*create\("release"\)[ \t]*\{/ { anker++; drin = 1; tiefe = 1; next }
    drin {
      auf = gsub(/\{/, "{"); zu = gsub(/\}/, "}")
      tiefe += auf - zu
      if ($0 ~ /^[ \t]*enableV[123]Signing[ \t]*=/) { alle++ }
      if ($0 ~ /^[ \t]*enableV1Signing[ \t]*=[ \t]*true([^a-zA-Z0-9_]|$)/) { v1++ }
      if ($0 ~ /^[ \t]*enableV2Signing[ \t]*=[ \t]*true([^a-zA-Z0-9_]|$)/) { v2++ }
      if ($0 ~ /^[ \t]*enableV3Signing[ \t]*=[ \t]*true([^a-zA-Z0-9_]|$)/) { v3++ }
      if (tiefe <= 0) { drin = 0 }
      next
    }
    END { printf "%d %d %d %d %d\n", anker+0, v1+0, v2+0, v3+0, alle+0 }
  ' "$1"
}

patch_gradle_signing() {  # $1 = Pfad zu app/build.gradle.kts
  local f="$1" anker v1 v2 v3 alle fehler="" rc=0
  # Das Release-APK trug bis v1.12.1 NUR das v2-Schema. Gemessen mit
  # `apksigner verify --verbose dist/v1.12.1/twenty-one-companion-v1.12.1.apk`:
  #   Verified using v1 scheme (JAR signing): false
  #   Verified using v2 scheme (APK Signature Scheme v2): true
  #   Verified using v3 scheme (APK Signature Scheme v3): false
  # Dasselbe Bild in v1.9.5, v1.10.0, v1.11.0 und v1.12.0. Der signingConfigs-Block
  # des NativePHP-Templates setzt keine enableV*Signing-Flags, also entscheiden die
  # AGP-Defaults — und die sind bei minSdk 33 v2 allein.
  #
  # ANLASS, und der ist ausdruecklich NICHT bewiesen: zapstore-Nutzer melden beim
  # Installieren "Cryptographic identity proof failed … Could not read APK signing
  # certificate for C1 proof verification". Dass "nur v2" die Ursache ist, ist eine
  # Hypothese — AOSP verlangt fuer targetSdk >= 30 ohnehin v2 als Minimum, ein
  # v2-APK ist also nicht per se unlesbar. Was hier gebaut wird, ist deshalb keine
  # Reparatur, sondern eine billige Haertung: zapstores eigenes APK ist v3-signiert,
  # Android probiert v3 vor v2, und alle drei Schemata kosten nichts ausser ein paar
  # Kilobyte.
  #
  # IDENTITAETSNEUTRAL, und das ist die Bedingung, unter der das gefahrlos ist:
  # derselbe Keystore, dasselbe Zertifikat, derselbe SHA-256
  # 44411e20a1b43d0f66cf99e1238a33e7e8fd9248f0d0d258f5e0727cfabf0b7c. Bestehende
  # Installationen aktualisieren weiter, der NIP-C1-Nachweis und der
  # apk_certificate_hash in jedem veroeffentlichten Nostr-Event bleiben gueltig.
  # Gemessen wird genau das im Riegel pruefe_signaturschemata() in scripts/release.sh.
  #
  # WARUM DIE FLAGS IN DEN create("release")-BLOCK GEHOEREN UND NICHT DANEBEN:
  # enableV1Signing/enableV2Signing/enableV3Signing sind Properties des
  # SigningConfig selbst, nicht des BuildTypes. Gegengeprueft im gepinnten AGP
  # (gradle/libs.versions.toml: agp = "8.13.2") am DSL-Interface im Gradle-Cache:
  #   javap -cp . com.android.build.api.dsl.ApkSigningConfig
  #     public abstract java.lang.Boolean getEnableV1Signing();
  #     public abstract void setEnableV1Signing(java.lang.Boolean);
  #     … ebenso EnableV2Signing, EnableV3Signing, EnableV4Signing
  # (aus gradle-api-8.13.2.jar, com/android/build/api/dsl/ApkSigningConfig.class).
  # Die Properties existieren also in DIESER Version — eine Kotlin-DSL-Property, die
  # es nicht gibt, laesst Gradle in der Konfigurationsphase sterben, und das faellt
  # sonst erst im 20-Minuten-Build auf. Die Alternative "daneben", also ein
  # `signingConfigs.getByName("release").apply { … }` weiter unten, braeuchte einen
  # zweiten Anker und liefe der bestehenden `if (keystoreFileObj.exists())`-Logik
  # hinterher. Direkt hinter die oeffnende Klammer ist die kleinste Stelle, die
  # genau einmal existiert.
  #
  # v4 bleibt bewusst aus: es ist eine SEPARATE .idsig-Datei neben dem APK, nur fuer
  # ADB-Incremental-Installs, und weder GitHub-Release noch zapstore transportieren sie.
  read -r anker v1 v2 v3 alle <<<"$(signier_schemata_zustand "$f")"
  if [ "$anker" -eq 1 ] && [ "$v1" -eq 1 ] && [ "$v2" -eq 1 ] && [ "$v3" -eq 1 ] && [ "$alle" -eq 3 ]; then
    echo "    [=] Signaturschemata v1/v2/v3 bereits erzwungen"
    return 0
  fi
  cp "$f" "$f.vor-patch"
  # Reste einer frueheren Skriptfassung entfernen, bevor neu eingesetzt wird — sonst
  # stuenden nach einer Anpassung dieses Blocks zwei Saetze Flags in der Datei und
  # `alle` laege bei 6. Entfernt werden NUR Zeilen mit unserem Marker; ein Flag, das
  # upstream selbst setzt, bleibt stehen und laesst die Pruefung unten rot werden.
  #
  # DESHALB TRAEGT JEDE EINGEFUEGTE ZEILE DEN MARKER, auch die Kommentarzeile. Der
  # erste Entwurf hatte einen dreizeiligen Kommentarkopf, in dem nur die ERSTE Zeile
  # den Marker trug; `grep -v` haette die beiden anderen als Waisen stehen lassen,
  # und jede weitere Anpassung haette ein weiteres Paar hinterlassen. Ein Kommentar
  # ohne Marker ist hier also kein Schoenheitsfehler, sondern Muell, den niemand
  # wieder einsammelt. Die Begruendung steht ohnehin hier und nicht dort.
  if grep -q 'APK-SIGNSCHEMES' "$f"; then
    { grep -v 'APK-SIGNSCHEMES' "$f" || true; } > "$f.tmp" && mv "$f.tmp" "$f"
  fi
  # Der Anker muss GENAU EINMAL treffen. awk setzt nur an der ersten Fundstelle ein;
  # gaebe es eine zweite release-signingConfig (upstream fuehrt eine Variante ein),
  # landeten die Flags still in der falschen, und die Idempotenz-Abfrage oben meldete
  # ab dem naechsten Lauf `[=]`. Deshalb zaehlt derselbe awk-Pass die Treffer.
  awk '
    /^[ \t]*create\("release"\)[ \t]*\{/ {
      treffer++
      if (treffer == 1) {
        print
        match($0, /^[ \t]*/)
        ein = substr($0, 1, RLENGTH) "    "
        print ein "// APK-SIGNSCHEMES: alle drei erzwingen — AGP-Default ist bei minSdk 33 v2 allein. Grund: scripts/apply-vendor-patches.sh"
        print ein "enableV1Signing = true // APK-SIGNSCHEMES"
        print ein "enableV2Signing = true // APK-SIGNSCHEMES"
        print ein "enableV3Signing = true // APK-SIGNSCHEMES"
        next
      }
    }
    { print }
    END { exit (treffer == 1 ? 0 : 3) }
  ' "$f" > "$f.tmp" || rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f "$f.tmp"
    mv "$f.vor-patch" "$f"
    echo "FEHLER: Signaturschemata-Patch griff nicht ($f) — die release-signingConfig" >&2
    echo "        matcht nicht genau einmal (Anker gedriftet, NativePHP-Update?)." >&2
    echo "        Datei auf den Vendor-Stand zurueckgesetzt — kein Halbstand." >&2
    exit 1
  fi
  mv "$f.tmp" "$f"
  read -r anker v1 v2 v3 alle <<<"$(signier_schemata_zustand "$f")"
  if [ "$anker" -ne 1 ]; then
    fehler="create(\"release\") matcht $anker mal statt genau einmal"
  elif [ "$v1" -ne 1 ] || [ "$v2" -ne 1 ] || [ "$v3" -ne 1 ]; then
    fehler="v1=$v1 v2=$v2 v3=$v3 statt je genau einmal — Halbstand"
  elif [ "$alle" -ne 3 ]; then
    fehler="$alle enableV1..V3-Zuweisungen im Block statt 3 — eine fremde Zuweisung ueberschreibt unsere"
  fi
  if [ -n "$fehler" ]; then
    mv "$f.vor-patch" "$f"
    echo "FEHLER: Signaturschemata-Patch griff nicht ($f) — $fehler." >&2
    echo "        Ohne die Flags signiert AGP bei minSdk 33 nur mit v2. Gemessen wird" >&2
    echo "        das am fertigen APK: ./scripts/release.sh --pruefe-signatur <apk>." >&2
    echo "        Datei auf den Vendor-Stand zurueckgesetzt — kein Halbstand." >&2
    exit 1
  fi
  rm -f "$f.vor-patch"
  echo "    [+] Signaturschemata v1/v2/v3 erzwungen"
}

pruefe_deeplink_scoping() {  # $1 = Pfad zu RunsAndroid.php
  local f="$1" fehler="" ausgabe rc=0 nonce quittung
  # KEIN Patch mehr, sondern eine PRUEFUNG — und genau deshalb steht sie hier.
  #
  # Bis NativePHP 4.3.2 beanspruchte der generierte App-Link-Filter bei gesetztem
  # NATIVEPHP_DEEPLINK_HOST IMMER den ganzen Host (pathPrefix="/"). Das faengt die
  # eigenen Browser::inApp/open-Aufrufe der App ins Portal wieder ab — die mobile
  # Login-Seite liesse sich nie im Browser oeffnen —, und der Signer-Callback
  # /auth/mobile/signed/… traegt das komplette URL-kodierte Event: ihn in den
  # eingebetteten WebView zu laden, crasht ihn (SIGILL). Dagegen lief hier bis
  # 2026-09-11 ein lokaler Vendor-Patch.
  #
  # NativePHP 4.4.0 kann es selbst (PR #403): RunsAndroid liest
  # config('nativephp.deeplink_paths') und baut die <data>-Zeilen in
  # deepLinkPathData(), aufgerufen aus generateDeepLinkFilters() — Eintrag mit '/'
  # am Ende wird pathPrefix, sonst exakter path; sind Pfade konfiguriert, aber
  # alle ungueltig, faellt GAR kein App-Link-Filter an (fail-closed) statt auf den
  # ganzen Host zurueck. Das ist dieselbe Aufloesung, die unser Patch erzwungen
  # hat, also faellt der Patch weg.
  #
  # Die Pruefung faellt aber NICHT mit ihm weg: ein NativePHP-Downgrade oder ein
  # Umbau von generateDeepLinkFilters()/deepLinkPathData() naehme das Scoping
  # lautlos zurueck, und genau dieses lautlose Zuruecknehmen WAR der
  # v1.9.4-Fehler (composer update ueberschrieb den handangelegten Patch, das APK
  # trug wieder pathPrefix="/", und der Lauf meldete exit 0).
  #
  # VERHALTENSPROBE statt Textsuche — seit 2026-09-11, ersetzt die vorherige
  # grep-Pruefung der beiden Marker-Strings. Die grep-Fassung war durch eine
  # Fixture widerlegt, in der beide Marker nur in einem Kommentar standen,
  # waehrend generateDeepLinkFilters() unveraendert pathPrefix="/" lieferte — sie
  # haette ein solches Upstream-Downgrade als `[=]` durchgewunken. Die Probe in
  # scripts/deeplink-scoping-probe.php ruft die private Methode
  # generateDeepLinkFilters() aus GENAU DIESER Datei per Reflection mit einem
  # bekannten Sonden-Host/-Pfad auf und liest das Ergebnis: der Sondenpfad muss
  # im <data>-Element stehen, pathPrefix="/" darf nicht auftauchen. Kein
  # Laravel-Bootstrap noetig (~60ms) — Details im Kopfkommentar der Probe.
  #
  # DER EXIT-CODE DER PROBE IST FUER SICH KEIN URTEIL, deshalb das Nonce und das
  # timeout. Die Probe `require`t die Zieldatei; erreicht die ein `exit;`/`exit(0);`,
  # endet der PHP-Prozess mit Status 0 — nicht abfangbar, ohne Ausgabe, und von
  # Erfolg nicht zu unterscheiden, wenn nur $? gelesen wird. Am 2026-09-11 gemessen:
  # eine Fixture `<?php exit(0);` lieferte RC=0 und diese Funktion meldete
  # `Verhaltensprobe bestanden` — genau das lautlose Gruen, gegen das der ganze
  # Riegel steht. Die Probe druckt deshalb als LETZTE Zeile `ok <nonce>`.
  #
  # DAS NONCE GEHT UEBER STDIN UND STEHT IM SONDENPFAD — nicht als Argument. Hier
  # stand bis zur zweiten Pruefrunde am 2026-09-11 die falsche Behauptung, es „koenne
  # in keiner Zieldatei stehen". Ein Argument liest JEDE per `require` geladene Datei:
  # ueber `$argv`, ueber `$_SERVER`, und an jedem PHP-seitigen Scrubbing vorbei ueber
  # /proc/self/cmdline. Drei Zeilen (`echo 'ok '.$argv[2]; exit(0);`) druckten die
  # erwartete Quittung, ohne dass die Methode je lief. Jetzt kommt das Nonce auf
  # stdin, wird vor dem Laden gelesen und der Deskriptor geschlossen; ausserdem
  # gewinnt die Probe es aus dem RUECKGABEWERT von generateDeepLinkFilters() zurueck.
  #
  # DIE QUITTUNG IST NICHT FAELSCHUNGSSICHER, und das soll hier auch nicht stehen:
  # eine Zieldatei, die LUEGEN WILL, las das Nonce nacheinander aus `$argv`, aus
  # `$_SERVER`, aus /proc/self/cmdline und zuletzt mit vier Zeilen aus `$GLOBALS`,
  # ohne den Variablennamen zu kennen. Jede Abdichtung schob das Geheimnis nur in
  # den naechsten Kanal. Allgemein: ein Geheimnis in einem Prozess, in den man
  # Fremdcode per `require` laedt, ist keines — PHP bietet nichts dagegen. Die
  # Quittung unterscheidet „die Zusicherungen liefen" von „der Prozess endete
  # vorher", und genau das ist ihr Zweck. Wer hier weiterliest: NICHT den naechsten
  # Kanal flicken.
  #
  # REICHWEITE, damit sie niemand ueberschaetzt: die Zieldatei ist beliebiges PHP im
  # selben Prozess und koennte die Methode nachbauen oder das Manifest selbst
  # schreiben. Gegen einen BOESARTIGEN Vendor haelt keine In-Process-Pruefung, und
  # diese versucht es nicht. Sie steht gegen das VERSEHEN — Downgrade unter 4.4.0,
  # Upstream-Umbau, Marker in totem Code —, und das war der v1.9.4-Fall. Der
  # Rueckhalt fuer alles andere ist pruefe_pfad_prefixe() in scripts/release.sh:
  # es misst das GEBAUTE APK mit aapt2 und liest diese Datei gar nicht.
  #
  # Eine Endlosschleife am Dateianfang haenge sonst composer/release mit — dagegen
  # das timeout, dessen 124 ebenfalls rot faellt.
  if [ ! -f "$f" ]; then
    fehler="Datei nicht vorhanden: $f"
  else
    nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    ausgabe=$(printf '%s' "$nonce" | timeout 60 php "$(dirname "$0")/deeplink-scoping-probe.php" "$f" 2>&1) || rc=$?
    quittung=$(printf '%s\n' "$ausgabe" | tail -n 1)
    if [ "$rc" -eq 124 ]; then
      fehler="Verhaltensprobe lief in den Zeitablauf (60 s) — $f haengt beim Laden"
    elif [ "$rc" -ne 0 ]; then
      fehler="Verhaltensprobe schlug fehl — ${ausgabe:-kein Output von deeplink-scoping-probe.php}"
    elif [ "$quittung" != "ok $nonce" ]; then
      fehler="Verhaltensprobe meldete Erfolg ohne Quittung (vorzeitiges exit() in $f?) — ${ausgabe:-keine Ausgabe}"
    fi
  fi
  if [ -n "$fehler" ]; then
    echo "    [!] Deeplink-Scoping nicht nachweisbar — $fehler" >&2
    echo "        Ohne dieses Scoping beansprucht die App den GANZEN Portal-Host als" >&2
    echo "        App-Link (pathPrefix=\"/\") — das faengt Browser::inApp/open ab und" >&2
    echo "        crasht den WebView beim Signer-Callback (SIGILL, v1.9.4)." >&2
    echo "        Erwartet wird nativephp/mobile >= 4.4.0 mit" >&2
    echo "        config('nativephp.deeplink_paths'), deepLinkPathData() und" >&2
    echo "        generateDeepLinkFilters() in src/Concerns/RunsAndroid.php." >&2
    echo "        Pruefen mit:" >&2
    echo "          composer show nativephp/mobile" >&2
    echo "          printf '%s' \$(od -An -N16 -tx1 /dev/urandom | tr -d ' ') | php scripts/deeplink-scoping-probe.php $f" >&2
    echo "        Bei einem Downgrade unter 4.4.0 muss der lokale Patch zurueck —" >&2
    echo "        er steht in der Git-History dieser Datei (bis 2026-09-11)." >&2
    exit 1
  fi
  echo "    [=] Deeplink-Scoping liegt bei NativePHP selbst (Verhaltensprobe bestanden)"
}

any=0
for entry in "${TARGETS[@]}"; do
  base="${entry%%|*}"; label="${entry##*|}"
  env_f="$base/$REL_ENV"; main_f="$base/$REL_MAIN"
  if [ -f "$env_f" ] && [ -f "$main_f" ]; then
    echo "  $label:"
    entferne_opcache_altlast "$env_f"
    patch_filechooser_main "$main_f"
    [ -f "$base/$REL_WEBVIEW" ] && patch_filechooser_webview "$base/$REL_WEBVIEW"
    [ -f "$base/$REL_ICONBG" ] && patch_iconbg "$base/$REL_ICONBG"
    [ -f "$base/$REL_GRADLE" ] && patch_gradle_strip "$base/$REL_GRADLE"
    [ -f "$base/$REL_GRADLE" ] && patch_gradle_signing "$base/$REL_GRADLE"
    any=1
  else
    echo "  $label: übersprungen (nicht vorhanden)"
  fi
done
[ $any -eq 1 ] || { echo "Kein Ziel gefunden — composer install / native:run gelaufen?"; exit 1; }

echo "  Deeplinks (vendor PHP):"
# KEIN Schalter zum Ueberspringen dieses Schritts — bewusst. Das Deeplink-Scoping
# entscheidet, ob die App den ganzen Portal-Host beansprucht; ein Schalter dafuer
# waere genau der, der in einem Release-Lauf gesetzt bliebe und den v1.9.4-Fehler
# wiederholte. (Bis 2026-11-30 gab es OPTIMIZE_SKIP fuer Bootzeit-Messlaeufe; es fiel
# mit dem letzten Bootzeit-Patch weg.)
#
# Bis 2026-09-01 stand hier ein stilles "uebersprungen (nicht vorhanden)": ein
# fehlendes Ziel druckte eine Zeile und der Lauf endete mit exit 0. Jeder andere
# Schritt in dieser Datei faellt bei Drift laut aus, dieser eine nicht — und genau
# er haelt den Host-Anspruch klein. Deshalb ist auch der Nachfolger des Patches
# fail-closed und nicht bloss ein Hinweis.
pruefe_deeplink_scoping "$RUNS_ANDROID_PHP"
echo "Fertig."
