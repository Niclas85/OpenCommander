# OpenCommander website

Source for [opencommander.top](https://opencommander.top): static HTML, CSS and JavaScript, with no framework, external fonts or analytics.

## Build and preview

Run from the repository root on `main`:

```powershell
python website/build.py
python website/serve.py
```

Open http://127.0.0.1:8766. The generated `website/build/` directory is ignored by Git. Use `--output PATH` to assemble into another directory.

The build copies the original `linux/docs/handbuch` and adds a link to the platform guide and a search-query bridge. It does not modify the handbook source. The local server supports clean URLs such as `/privacy`, as does the public host.

## Content

- `index.html`: platform overview, verified store/release links, screenshots and FAQs.
- `pages.py`: content and renderer for `/android/`, `/iphone/`, `/windows/`, `/linux/`, `/macos/`, `/cloud/` and `/neu/`. `build.py` generates their static HTML; do not edit generated pages in `build/`.
- `guide.css`: responsive layouts for the platform and cloud guides.
- `docs/index.html`: documentation portal, platform instructions and differences.
- `privacy.html` and `impressum.html`: existing public policy and publisher details.
- `assets/`: actual desktop screenshots, project icon and GitHub banner.
- `site.js`: accessible platform/screenshot tabs and mobile navigation.
- `platform.mjs`: browser-local platform detection. Client Hints have a user-agent fallback; touch-enabled iPad desktop browsers are handled before macOS. Explicit platform links and manual selection take precedence. No detection data is stored or sent to a server.

Use the news page to distinguish downloadable packages from later changes in the development branches. Keep platform availability accurate: Android and iOS have store listings; macOS has a notarized Apple Silicon preview with experimental NTFS writing; Windows has a free Microsoft Store edition for Windows 11 x64 and a separate portable v197 preview ZIP on GitHub. Linux links to documentation and source. Do not add download buttons until corresponding public release artifacts exist.

Platform pages include `SoftwareApplication` and `BreadcrumbList` JSON-LD. The homepage identifies the website and its platform collection; the cloud guide and news page use `WebPage`. Prices are included only for the verified free mobile store listings. Do not invent ratings, reviews, release downloads or feature parity. Update visible copy and structured data together. The build lists the twelve public pages in each of the 20 languages in `sitemap.xml` and adds reciprocal `hreflang` links. Search Console continues to use the same sitemap address.

## Languages

German is the source language and keeps its existing URLs. The build renders Arabic, Chinese (Simplified), English, French, Hindi, Indonesian, Italian, Japanese, Korean, Dutch, Polish, Portuguese, Russian, Spanish, Swedish, Thai, Turkish, Ukrainian and Vietnamese under their language prefixes. This set matches the Android resources and iOS localization registry.

The checked-in UTF-8 JSON catalogs in `translations/` contain machine-translated text keyed by the German source. The build is offline and expects a catalog entry for every translatable string. After editing German copy, use `python website/build.py --source-only --output PATH` to generate the source pages. Use `localize.render_site(Path(PATH), extract=True)` to extract the required keys and update each catalog before running the full build. Preserve the dynamic placeholders `__COUNT__` and `__PLATFORM__`. The German legal text remains authoritative and the existing English Google Drive notice is preserved.

The language menu uses ordinary links. It carries the current query and chapter anchor over to the same page in the chosen language when JavaScript is enabled. Handbook screenshots come from the original German edition.

## Publication

The existing public Sites project is `appgprj_6acfd14405848191826b2e20926fe64d`. Its hosting manifest declares `dist` as the static directory. Assemble there using `build.py --output`, package with the official Sites source workflow, save the exact pushed source version, and deploy it to the existing project. Keep the public audience and `opencommander.top` domain unchanged. Preserve `/privacy` and `/privacy.html` for OAuth and store references.

Credentials belong only in the publishing tool's in-memory input, never in this repository or build output.
