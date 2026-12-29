"""Check public paths, caption timing, and the static player on each page."""
from pathlib import Path
import re
import sys

dist = Path(sys.argv[1])
web = Path(__file__).resolve().parent
media = dist / 'video'
languages = [r.split('|')[0] for r in (web/'translations.txt').read_text().splitlines()]
assert len(set(languages)) == 20
for lang in languages:
    for route in ['', 'press', 'macos']:
        page = dist / ('' if lang == 'de' else lang) / route / 'index.html'
        data = page.read_text()
        assert data.count('id="mac-video"') == 1, page
        assert data.count('href="#mac-video"') == 1, page
        assert data.count('src="/video/player.js"') == 1, page
        ids = re.findall(r'<button type="button" data-id="([^"]+)"', data)
        assert len(set(ids)) == 5, page
        for clip in ids:
            for suffix in ['mp4', 'jpg']:
                assert (media/f'opencommander-mac-{clip}.{suffix}').stat().st_size > 0
    for duration in [15, 45]:
        for audio in ['de', 'en']:
            variant = '' if audio == lang or (audio == 'en' and lang != 'de') else '-audio-' + audio
            path = media/f'opencommander-mac-{lang}{variant}-{duration}s.vtt'
            header, *cues = path.read_text().strip().split('\n\n')
            assert header == 'WEBVTT'
            assert len(cues) == (4 if duration == 15 else 11 if audio == 'de' else 12), path
            last = 0
            for cue in cues:
                times, caption = cue.split('\n', 1)
                start, end = map(float, re.findall(r'00:00:(\d+\.\d+)', times))
                assert caption.strip() and last <= start < end <= duration, path
                last = end
print('60 pages, 5 videos, 80 caption combinations OK')
