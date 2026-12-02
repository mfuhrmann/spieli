<script>
  // One dialog for every Panoramax photo (#1098): the playground's photos
  // (PanoramaxViewer) and a single device's photo (EquipmentList).
  //
  // A flat photo is shown as the picture itself, contained, and the dialog
  // takes the photo's own proportions — a portrait phone photo opens whole
  // rather than as the zoomed-in middle the viewer showed in a landscape box.
  // Only a 360° photo gets the interactive viewer: an equirectangular image is
  // exactly 2:1 (field_of_view 360 in Panoramax's metadata, checked against
  // real photos), and as a flat picture it is an unreadable strip.
  //
  // The picture comes from the same endpoint and redirect as the thumbnail
  // (/api/pictures/<uuid>/sd.jpg, 308 to the instance's derivative host), so
  // it needs no new CSP origin and no new privacy-page row. The viewer iframe
  // keeps its gate (#852): the dialog exists only after the visitor opened it.
  import { onMount } from 'svelte';
  import { _ } from 'svelte-i18n';
  import { modal } from '../stores/modalOpen.js';
  import { panoramaxPhotoUrl, panoramaxViewerUrl, panoramaxPageUrl, isPanoramaShape } from '../lib/panoramax.js';
  import { Camera } from 'lucide-svelte';

  /** @type {{ uuids: string[], index?: number, title: string, onclose: () => void }} */
  let { uuids, index = $bindable(0), title, onclose } = $props();

  const uuid = $derived(uuids[index]);
  // Per photo: 'loading' | 'photo' | 'panorama' | 'missing'
  let mode = $state('loading');
  $effect(() => { uuid; mode = 'loading'; });

  function onImgLoad(e) {
    const img = e.currentTarget;
    mode = isPanoramaShape(img.naturalWidth, img.naturalHeight) ? 'panorama' : 'photo';
  }

  function prev() { index = (index - 1 + uuids.length) % uuids.length; }
  function next() { index = (index + 1) % uuids.length; }

  // Capture phase + stopImmediatePropagation, so Esc does not also close the
  // playground panel underneath (#758).
  function onKeydown(e) {
    if (e.key === 'Escape') { e.stopImmediatePropagation(); onclose(); }
    else if (uuids.length > 1 && e.key === 'ArrowLeft')  { e.preventDefault(); prev(); }
    else if (uuids.length > 1 && e.key === 'ArrowRight') { e.preventDefault(); next(); }
  }
  onMount(() => {
    window.addEventListener('keydown', onKeydown, { capture: true });
    return () => window.removeEventListener('keydown', onKeydown, { capture: true });
  });

  // Out of the side panel's stacking context, so the dialog covers the page.
  function portal(node) {
    document.body.appendChild(node);
    return { destroy() { node.remove(); } };
  }
</script>

<!-- svelte-ignore a11y_click_events_have_key_events -->
<!-- svelte-ignore a11y_no_static_element_interactions -->
<div use:portal class="panoramax-modal-backdrop" onclick={onclose}>
  <div class="panoramax-modal" class:panorama={mode === 'panorama'} onclick={e => e.stopPropagation()}
       role="dialog" aria-modal="true" use:modal aria-label={title} tabindex="-1">
    <div class="panoramax-modal-header">
      {#if uuids.length > 1}
        <button type="button" class="nav-btn" onclick={prev} title={$_('modal.prevPhoto')} aria-label={$_('modal.prevPhoto')}>&#8249;</button>
        <button type="button" class="nav-btn" onclick={next} title={$_('modal.nextPhoto')} aria-label={$_('modal.nextPhoto')}>&#8250;</button>
        <span class="photo-counter">{index + 1} / {uuids.length}</span>
      {/if}
      <span class="photo-title">{title}</span>
      <a class="open-link" href={panoramaxPageUrl(uuid)} target="_blank" rel="noopener noreferrer">{$_('panoramax.openInPanoramax')}</a>
      <button type="button" class="close-btn" onclick={onclose} aria-label={$_('modal.closeBtn')}>&#10005;</button>
    </div>
    <div class="panoramax-modal-body">
      {#if mode === 'panorama'}
        <!-- The narrowest sandbox the viewer actually works under, established
             by probing the live viewer: with allow-scripts alone it renders
             nothing (no canvas). Combining it with allow-same-origin is safe
             here because the framed document is cross-origin, never this one. -->
        <iframe
          src={panoramaxViewerUrl(uuid)}
          title={title}
          referrerpolicy="no-referrer"
          sandbox="allow-scripts allow-same-origin"
          allowfullscreen
        ></iframe>
      {:else if mode === 'missing'}
        <div class="photo-missing"><Camera class="h-8 w-8" aria-hidden="true" /></div>
      {:else}
        {#key uuid}
          <img class="photo" class:loading={mode === 'loading'} src={panoramaxPhotoUrl(uuid)} alt={title}
               referrerpolicy="no-referrer" onload={onImgLoad} onerror={() => mode = 'missing'} />
        {/key}
      {/if}
    </div>
  </div>
</div>

<style>
  .panoramax-modal-backdrop {
    position: fixed;
    inset: 0;
    background: rgba(0, 0, 0, 0.75);
    z-index: 9999;
    display: flex;
    align-items: center;
    justify-content: center;
  }
  /* Sized by the photo: as wide as the contained picture, at least wide enough
     for the header. A panorama gets the viewer's fixed landscape box. */
  .panoramax-modal {
    --photo-max-w: min(92vw, 1100px);
    --photo-max-h: calc(88vh - 3rem);
    background: #fff;
    border-radius: 8px;
    display: flex;
    flex-direction: column;
    overflow: hidden;
    box-shadow: 0 20px 60px rgba(0, 0, 0, 0.5);
    min-width: min(92vw, 22rem);
    max-width: var(--photo-max-w);
  }
  .panoramax-modal.panorama {
    width: var(--photo-max-w);
    height: min(85vh, 750px);
  }
  .panoramax-modal-header {
    display: flex;
    align-items: center;
    gap: 0.5rem;
    padding: 0.5rem 0.75rem;
    border-bottom: 1px solid var(--color-border);
    background: var(--color-muted);
    flex-shrink: 0;
  }
  .panoramax-modal-body {
    flex: 1;
    min-height: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    background: #111;
  }
  .photo {
    display: block;
    width: auto;
    height: auto;
    max-width: var(--photo-max-w);
    max-height: var(--photo-max-h);
    object-fit: contain;
  }
  .photo.loading { min-width: min(92vw, 22rem); min-height: 16rem; }
  .photo-missing {
    width: min(92vw, 22rem);
    height: 16rem;
    display: grid;
    place-items: center;
    color: #9ca3af;
  }
  iframe { width: 100%; height: 100%; border: none; }

  /* Phones: the dialog fills the screen, the photo is contained in it. */
  @media (max-width: 768px) {
    .panoramax-modal, .panoramax-modal.panorama {
      border-radius: 0;
      width: 100vw;
      height: 100dvh;
      max-width: none;
      min-width: 0;
    }
    .photo { max-width: 100%; max-height: 100%; }
    .photo.loading { min-width: 0; }
  }

  .nav-btn {
    background: #fff;
    border: 1px solid var(--color-border);
    border-radius: 4px;
    width: 28px;
    height: 28px;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 1.1rem;
    line-height: 1;
    cursor: pointer;
    color: var(--color-foreground);
    padding: 0;
    flex-shrink: 0;
  }
  .nav-btn:hover { background: var(--color-muted); }
  .photo-counter { font-size: 0.8rem; color: var(--color-muted-foreground); white-space: nowrap; }
  .photo-title {
    flex: 1;
    min-width: 0;
    font-size: 0.875rem;
    font-weight: 600;
    color: var(--color-foreground);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .open-link { font-size: 0.8rem; white-space: nowrap; }
  .close-btn {
    background: none;
    border: none;
    font-size: 1rem;
    color: var(--color-muted-foreground);
    cursor: pointer;
    padding: 0.25rem 0.5rem;
    border-radius: 4px;
    line-height: 1;
  }
  .close-btn:hover { background: var(--color-muted); color: var(--color-foreground); }
</style>
