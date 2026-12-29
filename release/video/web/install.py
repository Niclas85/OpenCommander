"""Apply the video component to the static Sites dist directory."""
from pathlib import Path
import sys, shutil, re, textwrap
web = Path(__file__).resolve().parent
source = web.parent/'narrated'
dist = Path(sys.argv[1]).resolve()
assert (dist/'macos/index.html').exists()
prefix = 'opencommander-mac-'
ids = ['de-45s','de-15s','en-45s','en-15s','master-textfrei-fx']
rows = [line.split('|') for line in (web/'translations.txt').read_text().splitlines()]
assert len(rows)==20
for lang,label,cta,title,fx,cc,save,*words in rows:
    if lang not in ('de','en'):
        assert len(words)==12
        for seconds,lines in [(45,words),(15,[words[i] for i in [0,3,6,11]])]:
            original=(source/f'{prefix}en-{seconds}s.vtt').read_text().strip().split('\n\n')[1:]
            blocks=['WEBVTT']
            for cue,line in zip(original,lines,strict=True):
                blocks.append(cue.splitlines()[0]+'\n'+textwrap.fill(line, width=33 if seconds==15 else 45,break_long_words=False))
            (source/f'{prefix}{lang}-{seconds}s.vtt').write_text('\n\n'.join(blocks)+'\n')
    other='en' if lang=='de' else 'de'
    for seconds in [15,45]:
        def cues(code):
            return (source/f'{prefix}{code}-{seconds}s.vtt').read_text().strip().split('\n\n')[1:]
        local=[' '.join(cue.splitlines()[1:]) for cue in cues(lang)]
        if seconds==45:
            if other=='de':
                local[8:10]=[' '.join(local[8:10])]
            else:
                local[8:9]=['Und schon liegen deine Lieblingsbilder','in der Auswahl.']
        if lang=='de':local[-1]='Entdecke OpenCommander.'
        if lang=='en':local[-1]='Discover OpenCommander for Mac.'
        blocks=['WEBVTT']
        for cue,line in zip(cues(other),local,strict=True):
            blocks.append(cue.splitlines()[0]+'\n'+textwrap.fill(line,width=33 if seconds==15 else 45,break_long_words=False))
        (source/f'{prefix}{lang}-audio-{other}-{seconds}s.vtt').write_text('\n\n'.join(blocks)+'\n')
    language='de' if lang=='de' else 'en'
    base='/video/'+prefix
    selected=language+'-45s'
    url=base+selected
    buttons=''.join(f'<button type="button" data-id="{i}" aria-pressed="{str(i==selected).lower()}">{t}</button>' for i,t in zip(ids,['Deutsch · 45 s','Deutsch · 15 s','English · 45 s','English · 15 s',fx]))
    tracks=''.join(f'<track kind="subtitles" label="{label if code==lang else "English"}" srclang="{code}" src="{base}{code}-45s.vtt"'+(' default' if code==lang and code!=language else '')+'>' for code in dict.fromkeys([lang,language]))
    for route in ('','macos','press'):
        p=dist/('' if lang=='de' else lang)/route/'index.html'
        s=p.read_text()
        cls='wrap' if route!='press' else 'film-press'
        player=f'''<section id="mac-video" class="{cls}" data-label="{label}" aria-labelledby="film-heading">
<h2 id="film-heading">{title}</h2>
<div class="film-options" role="group" aria-labelledby="film-heading">{buttons}</div>
<video controls playsinline preload="none" data-cut="45s" poster="{url}.jpg" src="{url}.mp4" aria-label="{title}">{tracks}</video>
<div class="film-files"><a data-film href="{url}.mp4" download>{save} · MP4</a><a data-subs href="{base}{lang}-45s.vtt" download>{cc} · VTT</a></div>
</section>'''
        if 'id="mac-video"' in s:
            s=re.sub('<section id="mac-video".*?</section>',lambda _:player,s,count=1,flags=re.S)
        else:
            marker={'':'<div class="wrap explore-links">','macos':'<section class="guide-section wrap">','press':'<section class="press-release">'}[route]
            assert marker in s,p
            s=s.replace(marker,player+'\n'+marker,1)
            s=s.replace('</head>','<link rel="stylesheet" href="/video/player.css"><script defer src="/video/player.js"></script></head>',1)
            i=s.index('<div class="actions">',s.index('<main'))
            j=s.index('</div>',i)
            s=s[:j]+f' <a class="text-link" href="#mac-video">{cta}</a>'+s[j:]
        p.write_text(s)
dest=dist/'video'
dest.mkdir(exist_ok=True)
for file in [*source.glob('*.mp4'), *source.glob('*.jpg'), *source.glob('*.vtt'),web/'player.js',web/'player.css']:
    shutil.copy2(file,dest/file.name)
