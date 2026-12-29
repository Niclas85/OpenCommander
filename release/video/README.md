# OpenCommander Generated Media

Generated from real app screenshots because this repository currently has no local Gemini/Veo automation scripts.

Files:
- `opencommander-promo.mp4`: 24s portrait promo video
- `opencommander-dual-pane.mp4`: short dual-pane clip
- `opencommander-undo.mp4`: short undo/trash clip
- `opencommander-zip.mp4`: short ZIP workflow clip

For Google Play promo video, upload the chosen MP4 to YouTube and enter the YouTube URL in Play Console.

## Mac films for opencommander.top

The five silent Mac originals from d35b7f20 stay in this directory. The
`narrated/` directory contains the 45-second landscape and 15-second portrait
edits with German and English narration, plus the text-free master with only
interface sounds. The voices were generated locally using Fish Audio Drama 3
(`fish-tts --model drama-3-local`, CPU backend). No voice samples, API keys or
local queue state are required to play the files.

The hosted site has a separate source repository. From this directory run
`python3 web/install.py /path/to/site/dist` against a checked-out copy of the
static site (base revision e3cc1e36). This writes the player on each home,
Mac and press page, copies the browser assets to /video/ and generates the
localized WebVTT tracks. Running it again updates the existing player.
The checked-in MP4 and JPG files are ready to serve. Serve .vtt as text/vtt.

German pages default to German narration. The other pages start with
English narration. Translated captions default on when the selected voice
differs from the page language. The MP4 filenames indicate the recorded
language. VTT names begin with the caption language and use the English
timeline for translations unless the filename includes audio-de. German
captions for English audio use audio-en. The master has no narration or captions.

For changes to the translations, keep the 12 translated phrases aligned with
the English 45-second source track. The installer derives the portrait cues
and maps translated phrases to the matching German timestamps. Test all five
selections in a browser on a local HTTP server before deploying the site.
