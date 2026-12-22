const viewer = document.querySelector('.media-viewer');

if (typeof viewer.showModal === 'function') {
  const content = viewer.querySelector('.media-viewer-content');
  const image = new Image();
  const video = document.createElement('video');
  video.controls = true;
  video.playsInline = true;

  for (const link of document.querySelectorAll('.screenshot-link, .video-link')) {
    link.setAttribute('aria-haspopup', 'dialog');
    link.addEventListener('click', event => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
        return;
      }

      event.preventDefault();
      link.focus({ preventScroll: true });
      video.pause();

      const thumbnail = link.querySelector('img');
      if (link.classList.contains('video-link')) {
        video.poster = thumbnail.src;
        video.setAttribute('aria-label', link.getAttribute('aria-label'));
        video.src = link.href;
        content.replaceChildren(video);
        viewer.showModal();
        video.play().catch(() => {
          // Keep the native controls available if the browser blocks playback.
        });
      } else {
        image.alt = thumbnail.alt;
        image.src = link.href;
        content.replaceChildren(image);
        viewer.showModal();
      }
    });
  }

  viewer.addEventListener('close', () => {
    if (!viewer.open && video.hasAttribute('src')) {
      video.pause();
      video.removeAttribute('src');
      video.load();
    }
  });
}
