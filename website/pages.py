"""Content and structured data for the public platform and cloud guides."""
import json
from html import escape

BASE = 'https://opencommander.top'
GITHUB = 'https://github.com/Niclas85/OpenCommander'
WINDOWS_STORE = 'https://apps.microsoft.com/detail/9NN7TSVMRRV8'
WINDOWS_PORTABLE = GITHUB+'/releases/download/windows-v197/OpenCommander-windows-x64.zip'
MAC_RELEASE = GITHUB + '/releases/tag/macos-v1.2-preview.20260912'
MAC_ASSETS = GITHUB + '/releases/download/macos-v1.2-preview.20260912/'
MAC_DOWNLOAD = MAC_ASSETS + 'OpenCommander-1.3-macos-arm64-ntfs-20261023-r2.zip'
MAC_NOTES = GITHUB + '/blob/2627c4a/docs/releases/macos-ntfs-2026-10-23.md'
MAC_SOURCE = MAC_ASSETS + 'OpenCommander-2627c4a-ntfs-source.zip'
MAC_CHECKSUMS = MAC_ASSETS + 'SHA256SUMS-NTFS-20261023-r2.txt'
MAC_B695_TAG = GITHUB + '/tree/macos-v1.3-build695'
MAC_B695_NOTES = GITHUB + '/blob/6f073a1/docs/releases/macos-ntfs-2026-12-08.md'
MAC_B695_REPORT = GITHUB + '/blob/6f073a1/docs/opencommander-macos-abnahmebericht-2026-12-06.md'
MAC_B708_CHANGES = GITHUB + '/commit/95c069aea3ec2531b503dd5689d31b33e459d764'
MAC_B708_HANDOFF = GITHUB + '/blob/b70467e20fdfddc418b8e3770df5753ec56e21d7/docs/opencommander-windows-codex-uebergabe-2026-12-08.md#funktionsabgleich-mit-macos-build-708'
PLATFORMS = [
    dict(slug='android', name='Android', os='Android 8+', status='Kostenlos auf Google Play',
         title='Dateimanager für Android – kostenlos & Open Source',
         intro='Dateien auswählen, kopieren und verschieben: OpenCommander bringt zwei Dateibereiche auf dein Android-Smartphone, Tablet und Android TV.',
         features=['Zwei Bereiche: nebeneinander im Querformat, untereinander im Hochformat', 'Dateien per Drag & Drop kopieren und verschieben', 'ZIP-Archive durchsuchen und erstellen', 'Mehrfachauswahl, Aktionshistorie und unterstützte Aktionen rückgängig machen', 'Helles und dunkles Design, 20 Sprachen und Navigation per TV-Fernbedienung'],
         setup=['Öffne den Google-Play-Eintrag und installiere OpenCommander auf einem kompatiblen Gerät.', 'Erlaube die benötigten Dateizugriffe und öffne einen Quellordner und einen Zielordner.', 'Wähle zunächst eine Testdatei, kopiere sie in den Zielordner und kontrolliere das Ergebnis.'],
         limit='Android gibt den Dateizugriff über seine Berechtigungen frei. Die Android-Version konzentriert sich auf lokale Dateiverwaltung; die vier eigenen Cloud-Verbindungen der Qt-Desktop-App sind hier nicht enthalten.',
         url='https://play.google.com/store/apps/details?id=com.opencommander', cta='Bei Google Play öffnen', source='/tree/main/app', free=True),
    dict(slug='iphone', name='iPhone & iPad', os='iOS 16+; iPadOS 16+', status='Kostenlos im App Store',
         title='Dateimanager für iPhone & iPad – Dateien und Medien',
         intro='Zwei Dateibereiche für deine freigegebenen Ordner. Organisiere Dateien und entdecke Fotos, Videos und Musik über „Speicherorte & Medien“.',
         features=['Zwei Dateibereiche und Drag & Drop', 'Freigegebene Ordner über Apples Dateien-Auswahl öffnen', 'Fotos durchwischen und Videos abspielen', 'Musikmediathek mit Suche, Alben und Künstlern', 'ZIP-Archive, Papierkorb und Aktionshistorie'],
         setup=['Installiere OpenCommander aus dem App Store auf deinem iPhone oder iPad.', 'Öffne „Speicherorte & Medien“ und gib den gewünschten Ordner oder die gewünschte Mediathek frei.', 'Öffne Quelle und Ziel in den beiden Bereichen. Kopiere eine Testdatei und prüfe sie am Ziel.'],
         limit='Die App kann auf ihren eigenen Bereich und ausdrücklich freigegebene Orte zugreifen. Private Daten anderer Apps und Systemordner bleiben geschützt. Cloud-Orte hängen von Apples Dateien-Auswahl und installierten Anbieter-Apps ab. Nur lokal verfügbare, ungeschützte Musiktitel lassen sich exportieren.',
         url='https://apps.apple.com/de/app/opencommander/id6804432999', cta='Im App Store öffnen', source='/tree/main/ios', free=True),
    dict(slug='windows', name='Windows', os='Windows 11 x64 (geprüft)', status='Kostenlos im Microsoft Store',
         title='Dateimanager für Windows – Dateien, Clouds und Server',
         intro='OpenCommander verbindet zwei Dateibereiche mit Windows-Laufwerken, NAS, Cloud-Konten und Serververbindungen. Windows und Linux teilen sich den Qt-Funktionskern.',
         features=['Google Drive, OneDrive, Dropbox und iCloud direkt verbinden', 'SMB, SFTP, FTP/FTPS und WebDAV nutzen', 'Dateien suchen, Ordner vergleichen und mehrere Dateien umbenennen', 'Übertragungen pausieren und unterstützte Aufträge nach einem Neustart fortsetzen', 'Handys und Kameras über Windows Portable Devices / MTP einbinden'],
         setup=['Installiere OpenCommander für Windows 11 x64 im Microsoft Store.', 'Wenn du die portable Vorabversion verwendest, entpacke das ZIP vollständig und starte OpenCommander.exe im entpackten Ordner.', 'Prüfe zuerst lokale Ordner. Für Cloud- und MTP-Einbindungen installiere danach bei Bedarf WinFsp.'],
         limit='Die portable Vorabversion v197 (0.3.25rc13) wurde unter Windows 11 x64 geprüft und ist unsigniert. Windows 10 und ARM64 wurden für dieses Paket nicht geprüft. Die Wiederherstellung bei iCloud.com und weitere Windows-Nachtests sind offen.',
         url=WINDOWS_STORE, cta='Im Microsoft Store herunterladen', source='/tree/windows-v197/windows', image='desktop-dark.png',
         caption='Die gemeinsame Qt-Bedienung, hier in der Linux-Version abgebildet. Windows-Systemdialoge und Gerätezugriffe unterscheiden sich.'),
    dict(slug='linux', name='Linux', os='Linux x86_64; Paketbau auf Ubuntu 24.04', status='Entwicklungsversion · Handbuch & Quellcode',
         title='Dateimanager für Linux – zwei Bereiche, Cloud und NAS',
         intro='Ein nativer Qt-Dateimanager mit zwei unabhängigen Bereichen, Tastenkürzeln, Vorschau und Übertragungswarteschlange. Das vollständige Desktop-Handbuch ist direkt hier verfügbar.',
         features=['Gemeinsamer Qt-Funktionskern mit Windows', 'Cloud-Verbindungen über rclone und FUSE', 'USB, NAS und MTP über GNOME / GVFS', 'Dateisuche, Ordnervergleich und Mehrfachumbenennung', 'Persistente Historie, geprüfte Rücknahme und Offline-Handbuch'],
         setup=['Öffne die Linux-Build-Anleitung im Projektquellcode und installiere die dort genannten Abhängigkeiten für deine Distribution.', 'Baue beziehungsweise starte die Qt-Anwendung gemäß der Anleitung. Der Paketbau verwendet Ubuntu 24.04.', 'Folge dem Schnellstart im Handbuch und öffne zunächst zwei lokale Ordner. Richte weitere Speicherorte bei Bedarf ein.'],
         limit='Die erforderlichen Desktop-Dienste unterscheiden sich je nach Distribution. Die Qt-Version wird im Branch codex/linux-desktop entwickelt; aktuell ist kein öffentliches Linux-Paket auf GitHub verlinkt. Der Qt-Quellcode steht bei 0.3.25rc13. Die Abbildungen im Handbuch stammen aus Linux 0.3.21. Die öffentliche Google-OAuth-Prüfung ist noch offen.',
         url='/docs/handbuch/', cta='Linux-Handbuch öffnen', source='/tree/codex/linux-desktop/linux', image='desktop-light.png', caption='OpenCommander unter Linux: Quelle und Ziel nebeneinander, mit eigenem Ordnerbaum und Dateiliste.'),
    dict(slug='macos', name='macOS', os='macOS 13+ auf Apple Silicon; NTFS-Schreiben ab macOS 15.4',
         status='Entwicklungsstand Build 708 · Öffentlicher Download 1.3 NTFS r2',
         title='Dateimanager für macOS mit Clouds, Tabs und NTFS-Schreiben',
         intro='Zwei Dateibereiche mit Tabs, Quick Look, Finder-Dienst und experimentellem NTFS-Schreibtreiber. Build 695 hat alle 157 Mac-Prüffälle bestanden. Build 708 erweitert die Cloud- und Übertragungsfunktionen. Der öffentliche Download liefert die notarisierte Vorschau 1.3 r2.',
         features=['Zwei Dateibereiche mit Tabs pro Seite, Quick Look, „Öffnen mit“ und 20 Sprachen',
                   'Direkte Cloud- und Serververbindungen im Entwicklungsstand, darunter pCloud und WebDAV über den Serverdialog',
                   'Finder-Dienst «In OpenCommander öffnen», überarbeitete Orte-Leiste und Suchfilter unter «Verbindungen»',
                   'Suche, Ordnervergleich, Mehrfachumbenennung, fortsetzbare Übertragungen und geprüfte Rücknahme',
                   'NTFS-Schreibzugriff für geeignete externe Laufwerke mit der integrierten FSKit-Erweiterung'],
         setup=['Lade die signierte und von Apple notarisierte Apple-Silicon-Vorschau 1.3 r2 von GitHub herunter.',
                'Entpacke die ZIP-Datei, lege OpenCommander.app im Ordner Programme ab und erteile bei Bedarf Festplattenvollzugriff.',
                'Für NTFS-Schreiben aktiviere «OpenCommander NTFS 2» in den macOS-Dateisystemerweiterungen und bestätige den Hilfsdienst.'],
         limit='Die App-Oberfläche benötigt macOS 13 oder neuer; experimentelles NTFS-Schreiben benötigt macOS 15.4 oder neuer. Bei beschädigten oder von Windows im Ruhezustand hinterlassenen Volumes kann der Schreibzugriff abgelehnt werden. Die öffentliche Google-OAuth-Prüfung ist noch offen und für Intel-Macs gibt es kein Paket. Details zu den Funktionen von Build 708 stehen in den Neuigkeiten.',
         url=MAC_DOWNLOAD, cta='macOS 1.3 r2 herunterladen', source='/tree/macos-v1.3-build695/ios'),
]


def structured(data):
    return '<script type="application/ld+json">'+json.dumps(data, ensure_ascii=False).replace('<', '\\u003c')+'</script>'


def software(p):
    result = {'@type':'SoftwareApplication', '@id':BASE+'/'+p['slug']+'/#software',
              'name':'OpenCommander für '+p['name'], 'url':BASE+'/'+p['slug']+'/',
              'description':p['intro'], 'operatingSystem':p['os'], 'applicationCategory':'UtilitiesApplication',
              'license':'https://opensource.org/license/mit', 'isAccessibleForFree':True,
              'image':BASE+'/assets/icon.png', 'author':{'@type':'Person','name':'Niklaus Haenggi'},
              'featureList':p['features'], 'sameAs':GITHUB+p['source']}
    if p.get('free'):
        result['offers']={'@type':'Offer','price':'0','priceCurrency':'EUR','url':p['url']}
        result['installUrl']=p['url']
    if p['slug']=='windows':
        result['softwareVersion']='0.3.25rc13'
        result['installUrl']=WINDOWS_STORE
        result['downloadUrl']=WINDOWS_PORTABLE
        result['releaseNotes']=GITHUB+'/releases/tag/windows-v197'
    if p['slug']=='macos':
        result.pop('license')
        result['softwareVersion']='1.3 NTFS r2 preview'
        result['releaseNotes']=MAC_RELEASE
        result['downloadUrl']=MAC_DOWNLOAD
    return result


def head(title, description, path, data):
    def nav_link(href, label):
        current = ' aria-current="page"' if href == path else ''
        return f'<a href="{href}"{current}>{label}</a>'
    return f'''<!doctype html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark"><meta name="theme-color" content="#f8fafb" media="(prefers-color-scheme: light)"><meta name="theme-color" content="#0b1320" media="(prefers-color-scheme: dark)">
<title>{escape(title)} | OpenCommander</title><meta name="description" content="{escape(description, quote=True)}"><link rel="canonical" href="{BASE}{path}">
<meta property="og:title" content="{escape(title, quote=True)}"><meta property="og:description" content="{escape(description, quote=True)}"><meta property="og:type" content="website"><meta property="og:url" content="{BASE}{path}"><meta property="og:image" content="{BASE}/assets/desktop-dark.png">
<link rel="icon" href="/assets/icon.png"><link rel="stylesheet" href="/style.css"><link rel="stylesheet" href="/guide.css"><script type="module" src="/site.js"></script>{structured(data)}</head><body class="detail-page">
<a class="skip" href="#inhalt">Zum Inhalt springen</a><header class="site-header"><a class="brand" href="/"><img src="/assets/icon.png" width="34" height="34" alt=""><span>Open<span class="brand-light">Commander</span></span></a><button type="button" class="menu-toggle" aria-expanded="false" aria-controls="navigation" aria-label="Navigation öffnen">Menü <span aria-hidden="true">☰</span></button><nav id="navigation" aria-label="Hauptnavigation">{nav_link('/cloud/', 'Deine Clouds')}{nav_link('/neu/', 'Neuigkeiten')}<a href="/#plattformen">Plattformen</a><a href="/docs/">Dokumentation</a><a href="{GITHUB}" class="github-link">GitHub <span aria-hidden="true">↗</span></a></nav></header>'''


def footer():
    links=''.join(f'<a href="/{p["slug"]}/">{p["name"]}</a>' for p in PLATFORMS)
    return f'''<footer class="site-footer wrap"><div class="footer-top"><a class="brand" href="/"><img src="/assets/icon.png" width="30" height="30" alt=""><span>Open<span class="brand-light">Commander</span></span></a><nav aria-label="Plattformen">{links}</nav></div><div class="footer-bottom"><span>© 2026 Niklaus Haenggi · Open-Source-Dateimanager</span><nav aria-label="Rechtliches"><a href="/privacy">Datenschutz</a> · <a href="/impressum">Impressum</a> · <a href="{GITHUB}/issues">Support</a> · <a href="https://haenggi.vip/">Weitere Apps</a></nav></div></footer></body></html>'''


def breadcrumbs(label, path):
    return {'@type':'BreadcrumbList','itemListElement':[{'@type':'ListItem','position':1,'name':'OpenCommander','item':BASE+'/'},{'@type':'ListItem','position':2,'name':label,'item':BASE+path}]}


def render_platform(p):
    path='/'+p['slug']+'/'
    graph={'@context':'https://schema.org','@graph':[software(p),breadcrumbs(p['name'],path)]}
    features=''.join('<li>'+escape(f)+'</li>' for f in p['features'])
    setup=''.join('<li>'+escape(s)+'</li>' for s in p['setup'])
    image=''
    if p.get('image'):
        image=f'<figure class="guide-figure"><a href="/assets/{p["image"]}"><img src="/assets/{p["image"]}" width="1500" height="960" loading="lazy" alt="{escape(p["caption"],quote=True)}"></a><figcaption>{p["caption"]}</figcaption></figure>'
    release_links = ''
    if p['slug'] == 'windows':
        release_links = f'<h3>Portable Vorabversion v197 (ZIP)</h3><p><a href="{WINDOWS_PORTABLE}">ZIP herunterladen</a> · <a href="https://github.com/Niclas85/OpenCommander/releases/tag/windows-v197">Release-Hinweise</a> · <a href="https://github.com/Niclas85/OpenCommander/releases/download/windows-v197/SHA256SUMS">SHA-256-Prüfsumme</a> · <a href="https://github.com/Niclas85/OpenCommander/tree/windows-v197/windows">Quellcode</a></p><h3>Cloud-Papierkorb</h3><p>Im direkten Online-Ort öffnet «Löschen» die Bestätigung «In den Papierkorb legen». Stelle gelöschte Dateien und Ordner im Papierkorb des jeweiligen Anbieters wieder her. Das wurde mit OneDrive, Google Drive, Dropbox und pCloud EU geprüft. Bei iCloud Drive ist das Löschen in der App bestätigt. Der Nachweis und die Wiederherstellung auf iCloud.com stehen aus. Bei Sync-Ordnern mit unklarer Anbieterzuordnung führt OpenCommander zum direkten Online-Ort oder zur Anbieterwebsite.</p>'
    elif p['slug'] == 'macos':
        release_links = (f'<ul class="release-links"><li><a href="{MAC_B695_REPORT}">Abnahmebericht Build 695 (157/157)</a></li>'
                         f'<li><a href="{MAC_B695_NOTES}">Release-Hinweise Build 695 (8. Dez. 2026)</a></li>'
                         f'<li><a href="{MAC_B695_TAG}">Git-Tag macos-v1.3-build695</a></li>'
                         f'<li><a href="{MAC_RELEASE}">Aktuelle GitHub-Veröffentlichung (1.3 r2)</a></li>'
                         f'<li><a href="{MAC_CHECKSUMS}">SHA-256-Prüfsummen (1.3 r2)</a></li>'
                         f'<li><a href="{MAC_SOURCE}">NTFS-Quellcode (1.3 r2)</a></li></ul>')
    secondary_action = (
        f'<a class="text-link" href="{WINDOWS_PORTABLE}">Portable Vorabversion v197 (ZIP)</a>'
        if p['slug'] == 'windows' else f'<a class="text-link" href="{GITHUB+p["source"]}">Quellcode ansehen →</a>'
    )
    return head(p['title'],p['intro'],path,graph)+f'''
<main id="inhalt"><section class="guide-hero wrap"><nav class="breadcrumbs" aria-label="Brotkrumennavigation"><a href="/">OpenCommander</a><span>/</span><span>{p['name']}</span></nav><div class="guide-hero-grid"><div><p class="eyebrow">OPENCOMMANDER FÜR {p['name'].upper()}</p><h1>{p['title']}</h1><p class="guide-lead">{p['intro']}</p><div class="actions"><a class="button" href="{p['url']}">{p['cta']}</a>{secondary_action}</div></div><aside class="release-card" aria-label="Verfügbarkeit"><img src="/assets/icon.png" width="70" height="70" alt=""><p class="eyebrow">DEINE VERSION</p><h2>{p['name']}</h2><strong>{p['status']}</strong><p>{p['os']}</p><a href="/docs/#unterschiede">Alle Plattformen vergleichen →</a></aside></div></section>
<section class="guide-section wrap"><div class="guide-columns"><div><p class="eyebrow">IM ALLTAG</p><h2>Was du damit machen kannst</h2><ul class="check-list">{features}</ul></div><div><p class="eyebrow">LOSLEGEN</p><h2>Dein Einstieg in drei Schritten</h2><ol class="guide-steps">{setup}</ol></div></div>{image}</section>
<section class="guide-section guide-soft"><div class="wrap guide-narrow"><p class="eyebrow">GUT ZU WISSEN</p><h2>Voraussetzungen & Grenzen</h2><p>{p['limit']}</p>{release_links}<p>Rückgängig ist nur für unterstützte Aktionen und verfügbare Wiederherstellungsdaten möglich. Es ersetzt keine Sicherung.</p><p class="source-note">Stand: {'21. Dezember 2026' if p['slug']=='windows' else '11. Dezember 2026'}. Grundlage: Projektquellcode, Mac-Abnahmebericht, Handbuch und verlinkte Store- beziehungsweise Release-Seiten.</p></div></section>
<section class="guide-section wrap guide-next"><div><h2>Mehr aus deinen Dateien machen</h2><p>Die Dokumentation erklärt die Bedienung und die Unterschiede zwischen den Versionen.</p></div><div class="actions"><a class="button" href="/docs/">Dokumentation öffnen →</a><a class="text-link" href="/cloud/">Cloud-Verwaltung verstehen →</a></div></section></main>'''+footer()


def render_cloud():
    title='Google Drive, OneDrive, Dropbox & iCloud gemeinsam verwalten'
    description='Cloud-Dateien in OpenCommander verwalten. Konten verbinden, Dateien kopieren und die Unterstützung auf Windows, Linux und macOS vergleichen.'
    graph={'@context':'https://schema.org','@graph':[{'@type':'WebPage','@id':BASE+'/cloud/#page','url':BASE+'/cloud/','name':title,'description':description,'inLanguage':'de','about':[{'@id':BASE+'/windows/#software'},{'@id':BASE+'/linux/#software'},{'@id':BASE+'/macos/#software'}]},breadcrumbs('Cloud-Verwaltung','/cloud/')]}
    return head(title,description,'/cloud/',graph)+'''
<main id="inhalt"><section class="guide-hero wrap"><nav class="breadcrumbs" aria-label="Brotkrumennavigation"><a href="/">OpenCommander</a><span>/</span><span>Cloud-Verwaltung</span></nav><p class="eyebrow">VIER CLOUDS. EIN DATEIMANAGER.</p><h1>Google Drive, OneDrive,<br>Dropbox & iCloud.<br><em>Gemeinsam im Blick.</em></h1><p class="guide-lead">Öffne einen verbundenen Cloud-Ordner als Quelle oder Ziel. Windows, Linux und macOS (ab Build 695 vollständig abgenommen) unterstützen alle vier Anbieter direkt; auf dem Mac stehen zusätzlich vom System eingebundene Cloud-Ordner bereit.</p><div class="actions"><a class="button" href="#verbinden">Cloud-Konten verbinden ↓</a><a class="text-link" href="/docs/handbuch/#cloud">Zum vollständigen Handbuch →</a></div><div class="provider-strip" aria-label="Unterstützte Cloud-Dienste"><span><img src="/assets/drive.svg" width="36" height="36" alt="">Google Drive</span><span><img src="/assets/onedrive.svg" width="36" height="36" alt="">OneDrive</span><span><img src="/assets/dropbox.svg" width="36" height="36" alt="">Dropbox</span><span><img src="/assets/iclouddrive.svg" width="36" height="36" alt="">iCloud Drive</span></div></section>
<section class="guide-section guide-soft"><div class="wrap guide-columns"><div><p class="eyebrow">DEIN WORKFLOW</p><h2>Quelle links.<br>Ziel rechts.</h2><p>Ein Dokument von Google Drive nach OneDrive kopieren, einen Dropbox-Ordner auf dem Computer sichern oder Dateien nach iCloud Drive übertragen: Wähle in jedem Dateibereich den gewünschten verbundenen Ort.</p></div><div><h3>Was „Cloud zu Cloud“ hier bedeutet</h3><p>OpenCommander ist eine Desktop-App. Die Dateiübertragung läuft über deinen Computer und dessen Internetverbindung; sie ist kein garantierter direkter Transfer zwischen den Servern der Anbieter. Für laufende Aufträge muss der Computer verbunden bleiben.</p><p>Das Öffnen einer Cloud richtet keinen automatischen Abgleich aller Ordner ein. Dateikopien und Verschiebeaktionen startest du selbst. Anbieterlimits und mögliche Kosten deines Cloud-Kontos gelten weiterhin.</p></div></div></section>
<section class="guide-section wrap" id="windows-papierkorb"><h2>Anbieter-Papierkorb unter Windows</h2><p>Im direkten Online-Ort öffnet «Löschen» die Bestätigung «In den Papierkorb legen». Stelle gelöschte Dateien und Ordner im Papierkorb des jeweiligen Anbieters wieder her. Das wurde mit OneDrive, Google Drive, Dropbox und pCloud EU geprüft. Bei iCloud Drive ist das Löschen in der App bestätigt. Der Nachweis und die Wiederherstellung auf iCloud.com stehen aus. Bei Sync-Ordnern mit unklarer Anbieterzuordnung führt OpenCommander zum direkten Online-Ort oder zur Anbieterwebsite.</p><p><a href="/windows/">OpenCommander für Windows herunterladen</a></p></section>
<section class="guide-section wrap" id="verbinden"><p class="eyebrow">KONTEN EINRICHTEN</p><h2>Vier Dienste, klare Anmeldung</h2><p class="section-intro">Öffne „Einstellungen / Orte → Online-Orte verwalten …“. Benenne jede Verbindung verständlich, etwa „OneDrive Privat“, und wähle den Dienst. Unter Windows benötigen die Einbindungen WinFsp. Linux verwendet rclone und FUSE.</p><p class="section-intro"><strong>Auf dem Mac:</strong> Öffne «Verbindungen…». Wähle den Dienst oder öffne die vorhandene Verbindung zum erneuten Anmelden. Lokal synchronisierte Ordner findest du unter «Orte». Prüfe den <a href="/macos/">Funktionsstand deiner Mac-Version</a>.</p><div class="provider-guides">
<article><img src="/assets/drive.svg" width="38" height="38" alt=""><h3>Google Drive verbinden</h3><p>Wähle „Google Drive online“ und starte die angebotene Browser-Anmeldung. Bestätige das gewünschte Google-Konto und den Zugriff.</p><p><strong>Aktueller Stand:</strong> Die öffentliche Google-OAuth-Prüfung ist noch offen. Warnhinweise und Nutzergrenzen können auftreten. Das Handbuch beschreibt bei Bedarf die Einrichtung mit eigenen Desktop-OAuth-Client-Daten.</p><a href="/docs/handbuch/#cloud">Google-Einrichtung im Handbuch →</a></article>
<article><img src="/assets/onedrive.svg" width="38" height="38" alt=""><h3>OneDrive verbinden</h3><p>Wähle „OneDrive online“ und „Mit Microsoft im Browser anmelden“. Bestätige Konto und Zugriffsfreigabe. Wenn mehrere Laufwerke angeboten werden, wähle den Bereich mit deinen Dateien.</p><p>Kontrolliere anschließend die angezeigten Ordner. So erkennst du, ob du das gewünschte private oder geschäftliche Konto verbunden hast.</p><a href="/docs/handbuch/#cloud">OneDrive-Einrichtung im Handbuch →</a></article>
<article><img src="/assets/dropbox.svg" width="38" height="38" alt=""><h3>Dropbox verbinden</h3><p>Wähle „Dropbox online“, benenne die Verbindung und starte die Anmeldung. Bestätige im neu geöffneten Browserfenster dein Konto und den Zugriff.</p><p>Lass OpenCommander während der Anmeldung geöffnet: Der Browser muss das Ergebnis an den lokalen Anmeldedialog zurückgeben können. Nutze bei einem erneuten Versuch den neu erzeugten Link.</p><a href="/docs/handbuch/#cloud">Dropbox-Einrichtung im Handbuch →</a></article>
<article><img src="/assets/iclouddrive.svg" width="38" height="38" alt=""><h3>iCloud Drive verbinden</h3><p>Wähle „iCloud Drive online“ und „Mit Apple-ID verbinden“. Gib Apple-ID, Passwort und Zwei-Faktor-Bestätigung im App-Dialog ein. App-spezifische Passwörter werden von diesem Backend nicht unterstützt.</p><p>Der Webzugriff auf iCloud-Daten muss erlaubt sein. Eine Anmeldung auf iCloud.com allein verbindet den Dateibereich von OpenCommander noch nicht.</p><a href="/docs/handbuch/#cloud">iCloud-Einrichtung im Handbuch →</a></article></div>
<figure class="guide-figure compact"><a href="/docs/handbuch/assets/04-onedrive.png" aria-label="OneDrive-Einrichtung in Originalgröße ansehen"><img src="/docs/handbuch/assets/04-onedrive.png" width="1080" height="620" loading="lazy" alt="OneDrive-Einrichtung in OpenCommander unter Linux mit Browser-Anmeldung; Beispielprofil."></a><figcaption>Echter Dialog aus dem Linux-Handbuch. Die gemeinsame Desktop-Bedienung ist vergleichbar; Dialogdetails hängen von Version und Plattform ab.</figcaption></figure></section>
<section class="guide-section guide-soft" id="kopieren"><div class="wrap guide-narrow"><p class="eyebrow">BEISPIEL: GOOGLE DRIVE → ONEDRIVE</p><h2>Dateien zwischen Clouds kopieren</h2><ol class="guide-steps"><li><strong>Beide Konten verbinden.</strong> Kontrolliere, dass die passenden Ordner sichtbar sind. Falls Google die Anmeldung blockiert, kläre zuerst die oben beschriebenen OAuth-Voraussetzungen.</li><li><strong>Quelle und Ziel öffnen.</strong> Öffne Google Drive links und den gewünschten OneDrive-Zielordner rechts.</li><li><strong>Mit einer Testdatei beginnen.</strong> Markiere eine normale lokal beziehungsweise als Datei übertragbare Datei und starte „Kopieren“. Google-native Dokumente können Export oder Konvertierung erfordern; sie sind nicht immer wie gewöhnliche Dateien kopierbar.</li><li><strong>Den Auftrag abschließen lassen.</strong> Beobachte den Fortschritt. Eine Dateiliste allein beweist noch keinen abgeschlossenen Upload.</li><li><strong>Das Ergebnis prüfen.</strong> Aktualisiere den Zielordner und öffne die kopierte Datei, bei Bedarf auch auf der Anbieter-Website. Lösche die Quelle erst, wenn das Ergebnis geprüft ist.</li></ol><p>Dasselbe Prinzip gilt für andere verbundene Cloud-Orte und lokale Ordner. Rechte, Dateitypen, Speicherplatz und Anbieterbeschränkungen können einzelne Aktionen begrenzen.</p></div></section>
<section class="guide-section wrap"><div class="guide-columns"><div><h2>Welche Plattform kann was?</h2><div class="table-scroll"><table><thead><tr><th>Plattform</th><th>Cloud-Zugriff</th></tr></thead><tbody><tr><td><a href="/windows/">Windows</a> / <a href="/linux/">Linux</a></td><td>Eigene Verbindungen zu den vier Anbietern.</td></tr><tr><td><a href="/iphone/">iPhone & iPad</a></td><td>Vom System und Anbieter freigegebene Orte in Apples Dateien-Auswahl.</td></tr><tr><td><a href="/macos/">macOS</a></td><td>Alle vier Anbieter (Google Drive, OneDrive, Dropbox, iCloud Drive) direkt in Build 695 abgenommen plus eingebundene Anbieter-Ordner. Die Vorschau 1.3 r2 hat einen kleineren Funktionsumfang. Im Entwicklungsstand lässt sich WebDAV über den Serverdialog einbinden.</td></tr><tr><td><a href="/android/">Android</a></td><td>Lokale Dateiverwaltung; keine Zusage der vier Desktop-Cloud-Verbindungen.</td></tr></tbody></table></div></div><div><h2>Deine Daten & Zugriffe</h2><p>OpenCommander leitet deine Dateien nicht über einen eigenen OpenCommander-Server. Die App verbindet sich mit den gewählten Diensten. Anmeldedaten und Tokens gehören nicht in Screenshots oder Fehlerberichte.</p><p>Die Speicherung und Absicherung unterscheiden sich nach Plattform und Verbindungsart. Das Handbuch beschreibt die Konfiguration; ein privates Benutzerprofil ist nicht automatisch eine verschlüsselte Schlüsselbundablage.</p><p><a href="/privacy">Datenschutzerklärung lesen →</a><br><a href="/docs/handbuch/#probleme">Verbindungsprobleme im Handbuch lösen →</a></p></div></div><p class="source-note">Stand: 8. Dezember 2026. Grundlage: Desktop-Handbuch, Windows-Prüfbericht, macOS-Abnahmebericht Build 695 und macOS-Veröffentlichung. Anbieter-Anmeldungen und Freigabebedingungen können sich ändern.</p></section></main>'''+footer()



def render_news():
    title = 'Was ist neu in OpenCommander?'
    description = 'OpenCommander für Windows ist im Microsoft Store verfügbar. Hier findest du auch die portable Vorabversion und Neuigkeiten zur Mac-Version.'
    path = '/neu/'
    graph = {'@context': 'https://schema.org', '@graph': [
        {'@type': 'WebPage', '@id': BASE + path + '#page', 'url': BASE + path,
         'name': title, 'description': description, 'inLanguage': 'de'},
        breadcrumbs('Neuigkeiten', path)]}
    return head(title, description, path, graph) + f'''<main id="inhalt">
<section class="guide-hero wrap guide-narrow">
  <nav class="breadcrumbs" aria-label="Brotkrumennavigation"><a href="/">OpenCommander</a><span>/</span><span>Neuigkeiten</span></nav>
  <p class="eyebrow"><span class="status-dot" aria-hidden="true"></span> Projektstand &amp; Releases</p>
  <h1>{title}</h1>
  <p class="guide-lead">Veröffentlichungen und Entwicklungsstand für Windows, macOS, Linux und Mobilgeräte.</p>
</section>
<div class="wrap guide-narrow news-feed">
  <article class="news-card featured reveal-card" aria-labelledby="news-windows-store">
    <div class="news-meta"><span class="availability">Microsoft Store</span><span class="source-note"><time datetime="2026-12-21">21. Dezember 2026</time></span></div>
    <h2 id="news-windows-store">OpenCommander ist im Microsoft Store verfügbar</h2>
    <p>Die kostenlose Ausgabe für Windows 11 x64 lässt sich direkt aus dem Store installieren und aktualisieren. Die portable Vorabversion v197 bleibt als ZIP auf GitHub verfügbar.</p>
    <div class="actions"><a class="button" href="{WINDOWS_STORE}">Im Microsoft Store herunterladen</a><a class="text-link" href="/windows/">Windows-Ausgaben ansehen</a></div>
  </article>
  <article class="news-card reveal-card" aria-labelledby="news-windows-v197">
    <div class="news-meta"><span class="availability preview">Öffentliche Vorabversion v197</span><span class="source-note"><time datetime="2026-12-19">19. Dezember 2026</time></span></div>
    <h2 id="news-windows-v197">Portable Windows-Vorabversion v197</h2>
    <p>Das portable Paket für Windows 11 x64 enthält den geprüften Anbieter-Papierkorb für OneDrive, Google Drive, Dropbox und pCloud EU. Die Wiederherstellung auf iCloud.com steht noch aus.</p>
    <div class="actions"><a class="button" href="https://github.com/Niclas85/OpenCommander/releases/download/windows-v197/OpenCommander-windows-x64.zip">Portable Vorabversion v197 (ZIP) herunterladen</a><a class="text-link" href="/docs/#windows">Einrichtung und Prüfsumme</a></div>
  </article>
  <article class="news-card featured reveal-card" aria-labelledby="news-mac-b708">
    <div class="news-meta">
      <span class="availability preview">Mac-Entwicklungsstand · Build 708</span>
      <span class="source-note"><time datetime="2026-12-11">11. Dezember 2026</time></span>
    </div>
    <h2 id="news-mac-b708">macOS Build 708 verbessert Cloud-Verbindungen und Übertragungen</h2>
    <ul class="check-list">
      <li>Direkte Cloud-Verbindungen und der neue Serverdialog umfassen auch pCloud und WebDAV. Der pCloud-EU-Zugang über WebDAV wurde mit Testdateien geprüft.</li>
      <li>Bei unterstützten direkten Online-Verbindungen verschiebt «Löschen» Elemente in den Papierkorb des Anbieters. Wiederherstellen erfolgt beim Anbieter.</li>
      <li>Die Einstellung für 1 bis 4 parallele Aufträge gilt für lokale und Online-Übertragungen. Die Kopfzeile zeigt die aktuelle Auslastung.</li>
    </ul>
    <p>Die 157 bestandenen Prüffälle gehören zur Abnahme von Build 695. Der öffentliche Mac-Download liefert weiterhin die Vorschau 1.3 r2.</p>
    <div class="actions"><a class="button" href="{MAC_B708_HANDOFF}">Funktionsstand und Prüfnachweise ansehen</a><a class="text-link" href="{MAC_B708_CHANGES}">Änderungen auf GitHub</a></div>
  </article>
  <article class="news-card reveal-card" aria-labelledby="news-mac-b695">
    <div class="news-meta">
      <span class="availability preview">Historischer Abnahmestand · Build 695</span>
      <span class="source-note"><time datetime="2026-12-08">8. Dezember 2026</time></span>
    </div>
    <h2 id="news-mac-b695">macOS 1.3 (Build 695): 157 von 157 Prüffällen bestanden</h2>
    <p>Der mit Developer ID signierte und von Apple notarisierte Apple-Silicon-Build 695 (Tag <code>macos-v1.3-build695</code>, Commit <code>6f073a1</code>) hat sämtliche 157 vereinbarten Mac-Prüffälle bestanden. WebDAV und die automatische Ordneröffnung aus dem macOS-Schreibtisch (<code>START-03</code>) waren von dieser Abnahme ausgenommen. Der Finder-Dienst «In OpenCommander öffnen» wurde geprüft.</p>
    <ul class="check-list">
      <li>Direkte Cloud- und Serververbindungen: Google Drive, OneDrive, Dropbox, iCloud Drive sowie SMB, SFTP, FTP und FTPS (inkl. SSH-Schlüsselauswahl und Schlüsselbund-Speicherung).</li>
      <li>Tabs pro Dateibereich (<code>⌘T</code>, <code>⌘W</code>, <code>⇧⌘[</code>, <code>⇧⌘]</code>) und Finder-Dienst «In OpenCommander öffnen».</li>
      <li>Überarbeitete Orte-Leiste mit aktiver Hervorhebung und Anheften des aktuellen Ordners sowie Suchfilter und Kontextmenüs unter «Verbindungen».</li>
      <li>Vollständige 20-Sprachen-Parität, fortsetzbare Übertragungen, geprüfte Rücknahme und NTFS-Schreiben ab macOS 15.4.</li>
    </ul>
    <div class="actions"><a class="button" href="{MAC_B695_REPORT}">Abnahmebericht ansehen <span aria-hidden="true">↗</span></a><a class="text-link" href="{MAC_B695_NOTES}">Release-Hinweise Build 695 <span aria-hidden="true">↗</span></a><a class="text-link" href="{MAC_B695_TAG}">Tag auf GitHub <span aria-hidden="true">↗</span></a></div>
  </article>
  <article class="news-card reveal-card" aria-labelledby="news-mac">
    <div class="news-meta">
      <span class="availability preview">Aktueller öffentlicher GitHub-Download</span>
      <span class="source-note"><time datetime="2026-10-23">23. Oktober 2026</time></span>
    </div>
    <h2 id="news-mac">macOS 1.3 r2 mit NTFS-Schreibzugriff</h2>
    <p>Die derzeit öffentlich auf GitHub herunterladbare Apple-Silicon-Vorschau 1.3 r2 ist mit Developer ID signiert und von Apple notarisiert. Sie enthält die Dateisystemerweiterung «OpenCommander NTFS 2» und den Hilfsdienst. Die App läuft ab macOS 13; NTFS-Schreiben benötigt macOS 15.4 oder neuer und eine Freigabe in den Systemeinstellungen.</p>
    <p>Sie bringt Korrekturen für Drag &amp; Drop mit dem Finder, Fortschritt und Historie, Suche, Ordnervergleich und Mehrfachumbenennung.</p>
    <div class="actions"><a class="button" href="{MAC_DOWNLOAD}">macOS 1.3 r2 herunterladen <span aria-hidden="true">↓</span></a><a class="text-link" href="{MAC_NOTES}">Release-Hinweise 1.3 r2 <span aria-hidden="true">↗</span></a></div>
  </article>
  <article class="news-card reveal-card" aria-labelledby="news-qt">
    <div class="news-meta">
      <span class="availability preview">Qt-Entwicklungsstand · 0.3.25rc13</span>
    </div>
    <h2 id="news-qt">Windows und Linux: Kopieraufträge gezielt fortsetzen</h2>
    <ul class="check-list">
      <li>Erneutes Kopieren derselben Quellen ins gleiche Ziel verwendet einen passenden bestehenden Auftrag weiter.</li>
      <li>Die Abschlussprüfung zeigt ihren Fortschritt. Unterstützte Zwischenstände lassen sich nach einem unterbrochenen finalen Umbenennen fortsetzen.</li>
      <li>Das «Neu»-Menü bietet Ordner und Textdateien an. Archive haben eigene Symbole und eine erkennbare Typbezeichnung.</li>
      <li>Nach erfolgreicher Cloud-Anmeldung lässt sich der gespeicherte Ort direkt öffnen. Die iCloud-Einrichtung erklärt Gerätecode, SMS und Webzugriff.</li>
    </ul>
    <p>Windows und Linux teilen den Qt-Quellcode. Der veröffentlichte Windows-Prüfbericht dokumentiert den früheren Stand 0.3.25rc10. Für beide Systeme gibt es Build-Anleitungen.</p>
    <div class="actions"><a class="text-link" href="/windows/">Windows-Anleitung →</a><a class="text-link" href="/linux/">Linux-Anleitung →</a><a class="text-link" href="{GITHUB}/blob/codex/linux-desktop/linux/CHANGELOG.md">Vollständiges Qt-Änderungsprotokoll ↗</a></div>
  </article>
  <article class="news-card reveal-card" aria-labelledby="news-mobile">
    <div class="news-meta">
      <span class="availability live">Google Play &amp; App Store</span>
    </div>
    <h2 id="news-mobile">OpenCommander auf dem Smartphone und Tablet</h2>
    <p>Die mobilen Versionen sind über Google Play und den App Store erhältlich. Dort findest du den jeweils veröffentlichten Versionsstand. Auf iPhone und iPad sind freigegebene Speicherorte, Fotos, Videos und Musik über «Speicherorte &amp; Medien» erreichbar.</p>
    <div class="actions"><a class="text-link" href="/android/">Android →</a><a class="text-link" href="/iphone/">iPhone und iPad →</a></div>
  </article>
</div>
</main>''' + footer()


def write_pages(output):
    for p in PLATFORMS:
        folder=output/p['slug']
        folder.mkdir(parents=True, exist_ok=True)
        (folder/'index.html').write_text(render_platform(p),encoding='utf-8')
    for slug, render in [('cloud', render_cloud), ('neu', render_news)]:
        folder = output / slug
        folder.mkdir(parents=True, exist_ok=True)
        (folder / 'index.html').write_text(render(), encoding='utf-8')
