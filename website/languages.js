'use strict';

function updateLanguageLinks() {
  for (const link of document.querySelectorAll('.site-language-options a')) {
    const target = new URL(link.href);
    target.search = window.location.search;
    target.hash = window.location.hash;
    link.href = target.href;
  }
}

updateLanguageLinks();
window.addEventListener('hashchange', updateLanguageLinks);
