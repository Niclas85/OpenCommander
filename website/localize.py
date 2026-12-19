"""Build crawlable localized copies from the German site and handbook."""
import json
import re
from html import escape, unescape
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urljoin, urlsplit, urlunsplit
from xml.etree import ElementTree as ET

ORIGIN = "https://opencommander.top"
LANGUAGES = {
    "de": "Deutsch", "en": "English", "ar": "العربية", "es": "Español",
    "fr": "Français", "hi": "हिन्दी", "id": "Bahasa Indonesia", "it": "Italiano",
    "ja": "日本語", "ko": "한국어", "nl": "Nederlands", "pl": "Polski",
    "pt": "Português", "ru": "Русский", "sv": "Svenska", "th": "ไทย",
    "tr": "Türkçe", "uk": "Українська", "vi": "Tiếng Việt", "zh-Hans": "简体中文",
}
MESSAGES = {
    "language": "Sprache",
    "translation": "Automatische Übersetzung. Die deutsche Originalfassung ist maßgeblich.",
    "handbookImages": "Die Bildschirmfotos zeigen die deutschsprachige App.",
    "openNavigation": "Navigation öffnen",
    "closeNavigation": "Navigation schließen",
    "detected": "Für dich vorausgewählt: __PLATFORM__. Du kannst jederzeit wechseln.",
    "choose": "Wähle dein System. Du kannst jederzeit zwischen den Plattformen wechseln.",
    "selected": "Ausgewählt: __PLATFORM__. Du kannst jederzeit wechseln.",
    "previewOverviewAlt": "OpenCommander im hellen Design mit zwei Dateibereichen.",
    "previewOverviewCaption": "Hell oder dunkel: dein Arbeitsplatz, deine Darstellung. Abbildung: Linux.",
    "previewTransferAlt": "Die Übertragungsansicht mit Fortschritt und Steuerelementen für Datei-Aufträge.",
    "previewTransferCaption": "Fortschritt, Pause und Fortsetzen bleiben sichtbar. Abbildung: Linux.",
    "previewCompareAlt": "OpenCommander vergleicht zwei Verzeichnisse und zeigt ihre Unterschiede.",
    "previewCompareCaption": "Unterschiede erkennen, bevor du Dateien organisierst. Abbildung: Linux.",
    "previewDialog": "Screenshot-Vorschau",
    "originalFile": "Originaldatei",
    "closePreview": "Ansicht schließen",
    "lightTheme": "Helle Darstellung einschalten",
    "darkTheme": "Dunkle Darstellung einschalten",
    "searchMatches": "__COUNT__ passende Kapitel",
    "searchEmpty": "Keine passenden Kapitel gefunden. Suche nach einem anderen Begriff.",
    "fitImage": "Einpassen",
    "actualSize": "Originalgröße",
}
TRANSLATABLE_ATTRS = {"alt", "aria-label", "placeholder", "title"}
META_TEXT = {"description", "og:description", "og:title", "twitter:description", "twitter:title", "og:image:alt"}
SCHEMA_TEXT = {"description", "name", "featureList", "operatingSystem"}
VERBATIM = {"script", "style", "code", "pre", "kbd", "samp"}
CATALOG_DIR = Path(__file__).with_name("translations")
KNOWN_PROPER_NAMES = {
    "Android", "OpenCommander", "Dropbox", "GitHub", "Google Drive", "iCloud",
    "iCloud Drive", "Linux", "macOS", "MTP", "NAS", "NTFS", "OneDrive", "pCloud", "SHA-256",
    "SMB", "SFTP", "WebDAV", "Windows", "Windows 11", "WinFsp", "ZIP",
    "Niklaus Haenggi", "OpenCommander.exe", "Impressum/Datenschutz",
}


def page_route(file):
    if file.name == "index.html":
        return "/" if file.parent == Path(".") else f"/{file.parent.as_posix()}/"
    if file.parent == Path(".") and file.stem in {"privacy", "impressum"}:
        return f"/{file.stem}"
    return f"/{file.as_posix()}"


def localized_route(route, language):
    if language == "de":
        return route
    if route in {"/privacy", "/impressum"}:
        route += "/"
    return f"/{language}{route}"


def source_key(value):
    trimmed = value.strip()
    if trimmed in KNOWN_PROPER_NAMES or not any(c.isalpha() for c in trimmed):
        return None
    if re.fullmatch(r"(?:https?://|mailto:|[A-Za-z0-9.+-]+@)\S+|[A-Z][A-Z0-9_-]{1,8}|[a-zA-Z0-9._-]+\.(?:exe|zip|ps1|md)", trimmed):
        return None
    return trimmed


class Page(HTMLParser):
    def __init__(self, route, public_pages, language="de", catalog=None):
        super().__init__(convert_charrefs=False)
        self.route = route
        self.public_pages = public_pages
        self.language = language
        self.catalog = catalog
        self.keys = set()
        self.markup = []
        self.text = []
        self.verbatim = None
        self.schema = False
        self.foreign_tag = None
        self.has_canonical = False

    def translation(self, value):
        if self.foreign_tag:
            return value
        key = source_key(value)
        if not key:
            return value
        self.keys.add(key)
        if not self.catalog:
            return value
        return value[:len(value)-len(value.lstrip())] + self.catalog[key] + value[len(value.rstrip()):]

    def url(self, value, *, canonical=False):
        if not value or value.startswith("#"):
            return value
        target = urlsplit(urljoin(ORIGIN + self.route, value))
        if target.netloc != urlsplit(ORIGIN).netloc:
            return value
        path = target.path
        if path.endswith("/index.html"):
            path = path[:-len("index.html")]
        if path in {"/privacy.html", "/impressum.html"}:
            path = path[:-5]
        if path not in self.public_pages and path + "/" in self.public_pages:
            path += "/"
        if path in self.public_pages:
            path = localized_route(path, self.language)
        elif path == "/404.html":
            path = localized_route(path, self.language)
        elif value.startswith("/"):
            return value
        return urlunsplit((target.scheme if canonical else "", target.netloc if canonical else "",
                           path, target.query, target.fragment))

    def data(self, value, key=None):
        if isinstance(value, dict):
            return {name: self.data(part, name) for name, part in value.items()}
        if isinstance(value, list):
            return [self.data(part, key) for part in value]
        if isinstance(value, str):
            if key == "inLanguage":
                return self.language
            if key in SCHEMA_TEXT:
                return self.translation(value)
            if key in {"@id", "url", "item"} and value.startswith(ORIGIN + "/"):
                return self.url(value, canonical=True)
        return value

    def flush(self):
        if self.text:
            value = "".join(self.text)
            self.text.clear()
            if self.verbatim and not self.schema:
                self.markup.append(value)
            elif self.schema:
                if value.strip():
                    self.markup.append(json.dumps(self.data(json.loads(value)), ensure_ascii=False).replace("<", "\\u003c"))
            else:
                self.markup.append(escape(self.translation(unescape(value)), quote=False))

    def handle_data(self, data):
        self.text.append(data)

    def handle_entityref(self, name):
        self.text.append(f"&{name};")

    def handle_charref(self, name):
        self.text.append(f"&#{name};")

    def handle_comment(self, comment):
        self.flush()
        self.markup.append(f"<!--{comment}-->")

    def handle_decl(self, decl):
        self.flush()
        self.markup.append(f"<!{decl}>")

    def start(self, tag, attrs, close=""):
        self.flush()
        original = dict(attrs)
        if tag != "html" and original.get("lang") not in {None, "de"} and not self.foreign_tag:
            self.foreign_tag = tag
        if tag == "link" and original.get("rel") == "canonical":
            self.has_canonical = True
        result = []
        for key, value in attrs:
            if value is None:
                result.append(f" {key}")
                continue
            if tag == "html" and key in {"lang", "dir"}:
                continue
            if key in TRANSLATABLE_ATTRS or (tag == "meta" and key == "content" and
                    (original.get("name") in META_TEXT or original.get("property") in META_TEXT)):
                value = self.translation(value)
            if key in {"href", "src", "action"} or (tag == "meta" and key == "content" and original.get("property") == "og:url"):
                absolute = (tag == "link" and original.get("rel") == "canonical") or (
                    tag == "meta" and original.get("property") == "og:url"
                )
                value = self.url(value, canonical=absolute)
            result.append(f' {key}="{escape(value, quote=True)}"')
        if tag == "html":
            result.extend((f' lang="{self.language}"', ' dir="rtl"' if self.language == "ar" else ''))
        if tag in VERBATIM and not self.verbatim:
            self.verbatim = tag
            self.schema = tag == "script" and original.get("type") == "application/ld+json"
        self.markup.append(f"<{tag}{''.join(result)}{close}>")

    def handle_starttag(self, tag, attrs):
        self.start(tag, attrs)

    def handle_startendtag(self, tag, attrs):
        self.start(tag, attrs, close=" /")

    def handle_endtag(self, tag):
        self.flush()
        if tag == self.verbatim:
            self.verbatim = None
            self.schema = False
        if tag == self.foreign_tag:
            self.foreign_tag = None
        self.markup.append(f"</{tag}>")

    def finish(self):
        self.close()
        self.flush()
        return "".join(self.markup)


def decorate(html, parser):
    language = parser.language
    route = parser.route
    title = escape(parser.translation(MESSAGES["language"]))
    options = "".join(
        f'<a lang="{code}" hreflang="{code}" href="{localized_route(route, code)}"'
        f'{" aria-current=page" if code == language else ""}>{escape(name)}</a>'
        for code, name in LANGUAGES.items()
    )
    picker = (
        f'<nav class="site-languages" aria-label="{title}"><details>'
        f'<summary>{title} · <bdi>{escape(LANGUAGES[language])}</bdi></summary>'
        f'<div class="site-language-options">{options}</div></details></nav>'
    )
    notes = []
    if language != "de":
        notes.append(parser.translation(MESSAGES["translation"]))
        if route == "/docs/handbuch/":
            notes.append(parser.translation(MESSAGES["handbookImages"]))
    if notes:
        picker += f'<p class="site-translation-note">{" ".join(map(escape, notes))}</p>'
    if "</header>" in html:
        html = html.replace("</header>", "</header>" + picker, 1)
    else:
        html = re.sub(r"<body[^>]*>", lambda m: m.group() + picker, html, count=1)
    head = '<link rel="stylesheet" href="/languages.css"><script defer src="/languages.js"></script>'
    if route in parser.public_pages:
        if not parser.has_canonical:
            head += f'<link rel="canonical" href="{ORIGIN}{localized_route(route, language)}">'
        head += "".join(
            f'<link rel="alternate" hreflang="{code}" href="{ORIGIN}{localized_route(route, code)}">'
            for code in LANGUAGES
        )
        head += f'<link rel="alternate" hreflang="x-default" href="{ORIGIN}{route}">'
    values = {key: parser.translation(value) for key, value in MESSAGES.items()}
    head += '<script id="site-strings" type="application/json">' + json.dumps(values, ensure_ascii=False).replace("<", "\\u003c") + "</script>"
    return html.replace("</head>", head + "</head>", 1)


def site_pages(output):
    files = sorted(path.relative_to(output) for path in output.rglob("*.html")
                   if path.relative_to(output).parts[0] not in LANGUAGES)
    if not files:
        raise ValueError("Build the German site before processing translations.")
    return {page_route(file): file for file in files}


def sitemap(output, routes):
    namespace = "http://www.sitemaps.org/schemas/sitemap/0.9"
    alternates = "http://www.w3.org/1999/xhtml"
    ET.register_namespace("", namespace)
    ET.register_namespace("xhtml", alternates)
    root = ET.Element(f"{{{namespace}}}urlset")
    for route in routes:
        for lang in LANGUAGES:
            item = ET.SubElement(root, f"{{{namespace}}}url")
            ET.SubElement(item, f"{{{namespace}}}loc").text = ORIGIN + localized_route(route, lang)
            for code, target in [(code, code) for code in LANGUAGES] + [("x-default", "de")]:
                ET.SubElement(item, f"{{{alternates}}}link", rel="alternate", hreflang=code,
                              href=ORIGIN + localized_route(route, target))
    ET.indent(root)
    ET.ElementTree(root).write(output / "sitemap.xml", encoding="utf-8", xml_declaration=True)


def render_site(output, extract=False):
    pages = site_pages(output)
    public_pages = set(pages) - {"/404.html"}
    keys = {key for value in MESSAGES.values() if (key := source_key(value))}
    catalogs = {} if extract else {
        code: json.loads((CATALOG_DIR / f"{code}.json").read_text(encoding="utf-8"))
        for code in LANGUAGES if code != "de"
    }
    for route, file in pages.items():
        raw = (output / file).read_text(encoding="utf-8")
        for language in ("de",) if extract else LANGUAGES:
            parser = Page(route, public_pages, language, catalogs.get(language))
            parser.feed(raw)
            html = parser.finish()
            keys.update(parser.keys)
            if extract:
                continue
            if language == "de":
                target = output / file
            else:
                route_path = localized_route(route, language)
                target = output / route_path.strip("/")
                if route_path.endswith("/"):
                    target /= "index.html"
                target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(decorate(html, parser), encoding="utf-8")
    if not extract:
        sitemap(output, sorted(public_pages))
    return sorted(keys)
