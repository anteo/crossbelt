const viewer = document.querySelector('.media-viewer');

if (typeof viewer.showModal === 'function') {
  const content = viewer.querySelector('.media-viewer-content');
  const image = new Image();
  for (const link of document.querySelectorAll('.screenshot-link')) {
    link.setAttribute('aria-haspopup', 'dialog');
    link.addEventListener('click', event => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
        return;
      }

      event.preventDefault();
      link.focus({ preventScroll: true });
      image.alt = link.querySelector('img').alt;
      image.src = link.href;
      content.replaceChildren(image);
      viewer.showModal();
    });
  }
}
