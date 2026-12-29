const panel = document.getElementById('mac-video');
if (panel) {
  const video = panel.querySelector('video');
  const download = panel.querySelector('[data-film]');
  const subtitles = panel.querySelector('[data-subs]');
  const language = document.documentElement.lang;
  const buttons = panel.querySelectorAll('button[data-id]');
  function select(id) {
    const master = id === 'master-textfrei-fx';
    const short = id.endsWith('15s');
    const voice = id.slice(0, 2);
    const sameCut = !master && video.dataset.cut === id.slice(3);
    const position = sameCut ? video.currentTime : 0;
    const resume = !video.paused && !video.ended;
    const base = '/video/opencommander-mac-';
    video.pause();
    video.replaceChildren();
    video.classList.toggle('portrait', short);
    video.dataset.cut = master ? '' : id.slice(3);
    video.poster = base + id + '.jpg';
    video.src = download.href = base + id + '.mp4';
    download.download = 'opencommander-mac-' + id + '.mp4';
    subtitles.hidden = master;
    if (!master) {
      const native = voice === language;
      for (const locale of new Set([language, voice])) {
        const track = document.createElement('track');
        track.kind = 'subtitles';
        track.srclang = locale;
        track.label = locale === 'de' ? 'Deutsch' : locale === 'en' ? 'English' : panel.dataset.label;
        const suffix = locale === voice || (voice === 'en' && locale !== 'de') ? '' : '-audio-' + voice;
        track.src = base + locale + suffix + '-' + id.slice(3) + '.vtt';
        track.default = !native && locale === language;
        if (!video.children.length) subtitles.href = track.src;
        video.append(track);
      }
    }
    buttons.forEach(b => b.setAttribute('aria-pressed', String(b.dataset.id === id)));
    video.load();
    if (position) video.currentTime = position;
    if (resume) video.play().catch(() => {});
  }
  buttons.forEach(b => b.addEventListener('click', () => {
    if (b.getAttribute('aria-pressed') !== 'true') select(b.dataset.id);
  }));
}
