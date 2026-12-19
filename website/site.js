'use strict';
import { detectPlatform } from './platform.mjs';

(() => {
  const messages = JSON.parse(document.getElementById('site-strings')?.textContent || '{}');
  const t = (key, german) => messages[key] ?? german;
  /* Mobile navigation */
  const menu = document.querySelector('.menu-toggle');
  const nav = document.querySelector('#navigation');
  function closeMenu() {
    nav?.classList.remove('open');
    menu?.setAttribute('aria-expanded', 'false');
    menu?.setAttribute('aria-label', t('openNavigation', 'Navigation öffnen'));
  }
  menu?.addEventListener('click', () => {
    const open = nav.classList.toggle('open');
    menu.setAttribute('aria-expanded', String(open));
    menu.setAttribute('aria-label', open ? t('closeNavigation', 'Navigation schließen') : t('openNavigation', 'Navigation öffnen'));
  });
  nav?.addEventListener('click', event => {
    if (event.target.closest('a')) closeMenu();
  });
  document.addEventListener('click', event => {
    if (nav?.classList.contains('open') && !nav.contains(event.target) && !menu?.contains(event.target)) {
      closeMenu();
    }
  });
  addEventListener('keydown', event => {
    if (event.key === 'Escape' && nav?.classList.contains('open')) {
      closeMenu();
      menu.focus();
    }
  });

  /* Platform tabs & ribbon sync */
  const tabs = [...document.querySelectorAll('[data-platform]')];
  const ribbonLinks = [...document.querySelectorAll('[data-platform-link]')];

  function selectPlatform(id, reason = 'manual') {
    if (!tabs.some(tab => tab.dataset.platform === id)) return;
    for (const tab of tabs) {
      const selected = tab.dataset.platform === id;
      tab.setAttribute('aria-selected', String(selected));
      tab.tabIndex = selected ? 0 : -1;
      document.getElementById(tab.dataset.platform).hidden = !selected;
    }
    for (const link of ribbonLinks) {
      link.classList.toggle('is-active', link.dataset.platformLink === id);
    }
    const notice = document.querySelector('#platform-choice');
    const label = tabs.find(tab => tab.dataset.platform === id).textContent.trim();
    if (notice) {
      notice.textContent = reason === 'detected'
        ? t('detected', 'Für dich vorausgewählt: __PLATFORM__. Du kannst jederzeit wechseln.').replace('__PLATFORM__', () => label)
        : reason === 'fallback'
          ? t('choose', 'Wähle dein System. Du kannst jederzeit zwischen den Plattformen wechseln.')
          : t('selected', 'Ausgewählt: __PLATFORM__. Du kannst jederzeit wechseln.').replace('__PLATFORM__', () => label);
    }
  }

  for (const tab of tabs) {
    tab.addEventListener('click', () => selectPlatform(tab.dataset.platform));
  }

  function tabKeys(event, group, select) {
    let index = group.indexOf(event.currentTarget);
    if (event.key === 'ArrowRight') index = (index + 1) % group.length;
    else if (event.key === 'ArrowLeft') index = (index - 1 + group.length) % group.length;
    else if (event.key === 'Home') index = 0;
    else if (event.key === 'End') index = group.length - 1;
    else return;
    event.preventDefault();
    select(group[index]);
    group[index].focus();
  }

  for (const tab of tabs) {
    tab.addEventListener('keydown', event => tabKeys(event, tabs, item => selectPlatform(item.dataset.platform)));
  }
  for (const link of ribbonLinks) {
    link.addEventListener('click', () => selectPlatform(link.dataset.platformLink));
  }

  const fromHash = () => selectPlatform(location.hash.slice(1));
  if (tabs.length) {
    const detected = detectPlatform(navigator);
    selectPlatform(detected || 'windows', detected ? 'detected' : 'fallback');
    // An explicit platform link takes precedence over automatic detection.
    fromHash();
    addEventListener('hashchange', fromHash);
  }

  /* Screenshot preview tabs */
  const previews = {
    overview: {
      src: '/assets/desktop-light.png',
      alt: t('previewOverviewAlt', 'OpenCommander im hellen Design mit zwei Dateibereichen.'),
      caption: t('previewOverviewCaption', 'Hell oder dunkel: dein Arbeitsplatz, deine Darstellung. Abbildung: Linux.')
    },
    transfer: {
      src: '/assets/transfers.png',
      alt: t('previewTransferAlt', 'Die Übertragungsansicht mit Fortschritt und Steuerelementen für Datei-Aufträge.'),
      caption: t('previewTransferCaption', 'Fortschritt, Pause und Fortsetzen bleiben sichtbar. Abbildung: Linux.')
    },
    compare: {
      src: '/assets/compare.png',
      alt: t('previewCompareAlt', 'OpenCommander vergleicht zwei Verzeichnisse und zeigt ihre Unterschiede.'),
      caption: t('previewCompareCaption', 'Unterschiede erkennen, bevor du Dateien organisierst. Abbildung: Linux.')
    }
  };
  const previewTabs = [...document.querySelectorAll('[data-preview]')];

  function selectPreview(tab) {
    const data = previews[tab.dataset.preview];
    if (!data) return;
    for (const item of previewTabs) {
      item.setAttribute('aria-selected', String(item === tab));
      item.tabIndex = item === tab ? 0 : -1;
    }
    const image = document.querySelector('#preview-image');
    image.classList.add('is-switching');
    image.src = data.src;
    image.alt = data.alt;
    const clear = () => image.classList.remove('is-switching');
    if (image.complete) clear();
    else image.addEventListener('load', clear, { once: true });
    document.querySelector('#preview-link').href = data.src;
    document.querySelector('#preview-caption').textContent = data.caption;
    document.querySelector('#preview-panel').setAttribute('aria-labelledby', tab.id);
  }

  for (const tab of previewTabs) {
    tab.addEventListener('click', () => selectPreview(tab));
    tab.addEventListener('keydown', event => tabKeys(event, previewTabs, selectPreview));
  }

  /* Native light-dismiss screenshot lightbox (<dialog closedby="any">) */
  const shotLinks = [...document.querySelectorAll('.app-frame a[href], #preview-link, .guide-figure a[href]')];
  if (shotLinks.length && typeof HTMLDialogElement !== 'undefined') {
    const dialog = document.createElement('dialog');
    dialog.className = 'lightbox';
    dialog.setAttribute('closedby', 'any');
    dialog.setAttribute('aria-label', t('previewDialog', 'Screenshot-Vorschau'));
    dialog.innerHTML =
      '<div class="lightbox-bar">' +
        '<p class="lightbox-caption"></p>' +
        '<div class="lightbox-actions">' +
          '<a class="lightbox-open" target="_blank" rel="noopener"></a>' +
          '<button type="button" class="lightbox-close">×</button>' +
        '</div>' +
      '</div>' +
      '<div class="lightbox-body"><img alt=""></div>';
    document.body.appendChild(dialog);

    const modalImg = dialog.querySelector('img');
    const modalCaption = dialog.querySelector('.lightbox-caption');
    const modalOpen = dialog.querySelector('.lightbox-open');
    const modalClose = dialog.querySelector('.lightbox-close');
    modalOpen.textContent = t('originalFile', 'Originaldatei');
    modalClose.setAttribute('aria-label', t('closePreview', 'Ansicht schließen'));
    modalClose.addEventListener('click', () => dialog.close());

    // Fallback for browsers without closedby="any" support (e.g. Safari)
    if (!('closedBy' in HTMLDialogElement.prototype)) {
      dialog.addEventListener('click', event => {
        if (event.target !== dialog) return;
        const rect = dialog.getBoundingClientRect();
        const inside = rect.top <= event.clientY && event.clientY <= rect.top + rect.height &&
                       rect.left <= event.clientX && event.clientX <= rect.left + rect.width;
        if (!inside) dialog.close();
      });
    }

    for (const link of shotLinks) {
      link.classList.add('zoomable-shot');
      link.addEventListener('click', event => {
        if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) return;
        const img = link.querySelector('img');
        if (!img) return;
        event.preventDefault();
        const figure = link.closest('figure');
        const caption = figure?.querySelector('figcaption')?.textContent?.trim() || img.alt || '';
        modalImg.src = link.getAttribute('href') || img.src;
        modalImg.alt = img.alt || '';
        modalCaption.textContent = caption;
        modalOpen.href = modalImg.src;
        dialog.showModal();
      });
    }
  }
})();
