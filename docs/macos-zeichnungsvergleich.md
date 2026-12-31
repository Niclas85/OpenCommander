# Zeichnungen und Dokumente auf dem Mac vergleichen

1. Markiere die alte Version links und die neue rechts. Alternativ kannst du im aktiven Bereich genau zwei Dateien markieren. Dann gilt die sichtbare Reihenfolge.
2. Öffne **Werkzeuge → Zeichnungen und Dokumente vergleichen**. Über die beiden Dateinamen kannst du auch direkt Dateien auswählen. Prüfe die Reihenfolge und verwende bei Bedarf **Tauschen**.
3. Blättere bei PDFs und mehrseitigen TIFF-Dateien mit **Zurück** und **Weiter**. Verglichen wird jeweils die aktuelle Seite beider Versionen. Fehlt sie auf einer Seite, wird dies ausdrücklich angezeigt.
4. Wähle **Differenz**, **Schieber**, **Nebeneinander**, **Alt** oder **Neu**. Die Pfeile bei der Bereichsanzahl springen zu benachbarten Gruppen geänderter Pixel. **Einpassen** zeigt wieder das ganze Blatt.
5. **Seite als PDF** speichert einen Bericht über das aktuelle Blatt mit der farbigen Differenzdarstellung.

## Unterschiede lesen

- Rot bedeutet, dass die neue Fassung heller ist, etwa bei einer entfernten schwarzen Linie. Grün bedeutet dunkler, etwa bei einer hinzugefügten Linie. Violett markiert einen Farbwechsel bei gleicher Summe der Farbkanäle.
- Blaue Pfeile verbinden die alte Position eines erkannten Elements mit der neuen. Bei einem Treffer zeigt die App den Versatz in Vergleichspixeln an. Positive Werte bedeuten rechts und unten. Das funktioniert am besten mit freistehenden, kontrastreichen Formen auf hellem Grund. Berührende Linien, wiederholte Symbole, sehr kleine Veränderungen oder mehr als 1024 erkennbare Komponenten können eine eindeutige Zuordnung verhindern. Dann bleibt die farbige Differenz als Prüfhilfe.
- **Fein** erfasst jede Abweichung im gerenderten Bild. **Normal** und **Grob** ignorieren Abweichungen bis 24 bzw. 72 von 255 pro Farbkanal.
- **Versatz ausgleichen** verschiebt das neue Blatt als Ganzes. Prüfe das Ergebnis auch ohne Ausgleich, wenn die Position selbst relevant ist. Die angezeigten Verschiebungen beziehen sich auf das Vergleichsraster.

## Grenzen

Die Berechnung läuft lokal in Swift. PDF-Seiten werden anhand der sichtbaren Seitenbox verglichen, Rasterbilder nach Bildausrichtung und Pixelabmessungen. Bei einem Bild und einem PDF wird die längere Kante jeweils auf dieselbe Länge gebracht. JPG/JPEG, PNG und TIFF/TIF werden direkt unterstützt. Ausser bei TIFF wird bei mehrteiligen Bilddateien das erste Bild verwendet. Bei reinen Online-Orten die beiden Dateien zuerst lokal verfügbar machen.

Die längste Kante umfasst vor einem Versatzausgleich bis zu 2048 Vergleichspixel. Das Zoomen vergrössert dieses Raster. Eine identische Darstellung beweist weder Dateigleichheit noch Masshaltigkeit. Der Vergleich prüft die Darstellung, keine CAD-Objektidentitäten oder Textinhalte.

- **DXF** unterstützt 2D-Modellgeometrie in ASCII-DXF, darunter Linien, Kreise, Bögen, Polylinien und einfache Blöcke. Die beiden Zeichnungen teilen sich den Koordinatenrahmen. Verwende dieselbe Masseinheit. Die Ausgabe ist einfarbig mit einheitlicher Strichstärke. Schriften und Bemassungen sind vereinfacht. Bei nicht unterstützten Objekten wie 3DSOLID oder bei binärem DXF bitte aus der CAD-Anwendung als PDF exportieren.
- **SVG** wird als statische, eigenständige Grafik mit dem macOS-Renderer eingelesen und auf die längste Vergleichskante eingepasst. Für Grafiken mit externen Bildern, Skripten oder komplexen Effekten empfiehlt sich ein PDF- oder PNG-Export.
- DXF und SVG sind je Datei auf 16 MiB begrenzt. Bei Office-Dateien zuerst als PDF exportieren.

Die automatisierten Prüfungen lassen sich auf macOS mit `sh tests/run-drawing-comparison-tests.sh` aus dem Projektverzeichnis ausführen.

## Prüfung von Build 735

Alle 29 automatisierten Prüfungen mit synthetischen Dateien bestanden. In der installierten, notarisierten NTFS-Version wurden über das Menü Werkzeuge zusätzlich zwei SVG-Verschiebungen und ein in DXF um 50 Zeichnungseinheiten nach rechts versetzter Kreis erkannt. Bei 2048 Pixeln und 110 Zeichnungseinheiten Gesamtbreite entspricht das den angezeigten 931 Pixeln. Beide Bedienprüfungen liefen mit einem separaten lokalen Profil.

## Erweiterter DXF-Vergleich nach Build 735

- Ellipsen und Ellipsenbögen können beliebig in der Zeichenebene gedreht sein.
- B-Splines und rationale NURBS werden anhand von Kontrollpunkten, Knoten und optionalen Gewichten ausgewertet und abschnittsweise angenähert. Unterstützt werden Grade 1 bis 16. Für Kurven mit ausschliesslich Anpassungspunkten bitte beim Export Kontrollpunkte und Knoten mitschreiben.
- Bei Schraffuren werden die Grenzen mit Linien, Kreisbögen, Ellipsenbögen, Splines und Polylinien verglichen. Vollflächen verwenden die Gerade-Ungerade-Regel für Aussparungen. Reine Änderungen an Schraffurmustern oder Schraffurwinkeln werden nicht erfasst.
- Blockraster berücksichtigen Drehung, Zeilen- und Spaltenabstand sowie Skalierung der einzelnen Blockinstanzen.
- Polygonnetze, Polyface-Netze und 3DFACE werden in der XY-Draufsicht dargestellt. Als unsichtbar markierte Kanten werden ausgelassen. Ein Höhenunterschied allein ist in dieser Projektion unsichtbar. Für Volumenkörper oder räumliche Ansichten bitte die gewünschte Ansicht im CAD-Programm als PDF ausgeben.

Der lokale Swift-Testlauf umfasst 46 bestandene Prüfungen mit synthetischen Dateien, davon 17 für diese Erweiterung. Geprüft wurden unter anderem der Mittelpunkt eines rationalen Viertelkreises, ein Ellipsenbogen im richtigen Quadranten, eine verschobene Ellipse, gekrümmte Schraffurgrenzen, eine Aussparung, gedrehte Blockraster, Netzverbindungen und ungültige Eingaben. Die beiden Bedienprüfungen von Build 735 beziehen sich auf den vorigen Stand.
