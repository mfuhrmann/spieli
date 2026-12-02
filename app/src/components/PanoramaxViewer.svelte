<script>
  import { panoramaxThumbUrl } from '../lib/panoramax.js';
  import PanoramaxPhotoDialog from './PanoramaxPhotoDialog.svelte';
  import { _ } from 'svelte-i18n';
  import MapCompleteLink from './MapCompleteLink.svelte';
  import { Play, Camera } from 'lucide-svelte';

  /** @type {{ uuids?: string[], mcUrl?: string }} */
  // strip: thumbnails only, each opening the viewer (#1081). Still no iframe
  // until the visitor activates one (#852).
  let { uuids: uuidsProp = [], mcUrl = '', strip = false } = $props();
  // Defensive: a parent passing `uuids={null}` would bypass the destructure
  // default (which only fires for undefined). The derived form keeps the
  // rest of the component free of `uuids?.length` checks.
  const uuids = $derived(uuidsProp ?? []);

  // Host lives in lib/panoramax.js, which documents why Panoramax is the one
  // service that is not proxied.
  const thumbUrl  = panoramaxThumbUrl;

  let fullscreen = $state(false);
  let modalIndex = $state(0);
  let selectedIndex = $state(0);
  let thumbFailed = $state(false);
  let failedThumbs = $state(new Set());   // strip mode: per photo

  // The component instance is REUSED across playgrounds: PlaygroundPanel keeps
  // rendering it as long as the photos section is open, so selecting a
  // playground with one photo after one with three left selectedIndex at 2 and
  // uuids[2] undefined — a broken preview, a junk request for
  // /api/pictures/undefined/thumb.jpg, and a modal headed "3 / 1". Reset when
  // the photo set changes rather than clamping, so the visitor always starts
  // on the first photo of the playground they just selected.
  $effect(() => {
    uuids;                     // tracked: re-run whenever the photo set changes
    selectedIndex = 0;
    modalIndex = 0;
    thumbFailed = false;
    failedThumbs = new Set();
  });

  function openModal(i) {
    modalIndex = i;
    fullscreen = true;
  }
  function closeModal() { fullscreen = false; }
</script>

{#if strip}
  <!-- Same contract as the large preview below (panoramax-click-to-load.spec):
       an image, no Referer, keyboard-activatable, a placeholder when the
       thumbnail is gone upstream, and no iframe until activated. -->
  {#each uuids as uuid, i (uuid)}
    <button type="button" class="strip-thumb panoramax-preview" onclick={() => openModal(i)}
            aria-label={$_('panoramax.loadViewer')} title={$_('panoramax.loadViewerHint')}>
      {#if failedThumbs.has(uuid)}
        <span class="panoramax-thumb-missing strip-missing"><Camera class="h-5 w-5" aria-hidden="true" /></span>
      {:else}
        <img src={thumbUrl(uuid)} alt={$_('modal.streetPhoto')} loading="lazy" referrerpolicy="no-referrer"
             onerror={() => { failedThumbs = new Set([...failedThumbs, uuid]); }} />
      {/if}
      <span class="strip-play" aria-hidden="true"><Play class="h-3 w-3" fill="currentColor" /></span>
    </button>
  {/each}
{:else if uuids.length === 0}
  <div class="text-center py-2">
    <span class="bi bi-camera" style="font-size:1.8rem; color:#d1d5db;"></span>
    <p class="text-muted mt-1 mb-2" style="font-size:smaller;">{$_('panoramax.noPhotos')}</p>
    <MapCompleteLink href={mcUrl} label={$_('popup.addPhoto')} />
  </div>
{:else}
  <!-- Inline preview: the THUMBNAIL, not the viewer.
       This used to be an <iframe> loaded as soon as a playground with photos
       was selected. An iframe is not an image: it gets its own browsing
       context on the provider's origin, with cookies, localStorage and
       whatever script runs there — measured, the viewer attempts to set a
       Matomo `_pk_id` cookie. That is the strongest third-party capability on
       the page, and it was activating without the visitor asking to see a
       photo. The thumbnail is a plain image request, and the iframe is now
       created only by openModal(). -->
  <button type="button" class="panoramax-preview"
          onclick={() => openModal(selectedIndex)}
          aria-label={$_('panoramax.loadViewer')}
          title={$_('panoramax.loadViewerHint')}
  >
    {#if thumbFailed}
      <!-- A UUID can be present in OSM and gone upstream. Without this the
           visitor gets the browser's broken-image glyph under a play button
           whose label promises a photo; the old iframe at least rendered the
           provider's own error state. -->
      <div class="panoramax-thumb-missing">
        <span class="bi bi-camera" aria-hidden="true"></span>
      </div>
    {:else}
      <img
        src={thumbUrl(uuids[selectedIndex])}
        alt={$_('modal.streetPhoto')}
        onerror={() => thumbFailed = true}
        referrerpolicy="no-referrer"
        style="width:100%; height:240px; object-fit:cover; border:none; border-radius:4px; display:block;"
      />
    {/if}
    <div class="panoramax-overlay">
      <span class="bi bi-play-fill panoramax-play" aria-hidden="true"></span>
      <span class="bi bi-fullscreen panoramax-expand" aria-hidden="true"></span>
    </div>
  </button>

  <!-- Thumbnail strip for multiple photos -->
  {#if uuids.length > 1}
    <div class="d-flex gap-1 mt-1 flex-wrap">
      {#each uuids as uuid, i}
        <button type="button" class="thumb-btn {i === selectedIndex ? 'thumb-active' : ''}"
                onclick={() => selectedIndex = i}
                title={$_('photos.thumbnailTitle', { values: { n: i + 1, total: uuids.length } })}>
          <img src={thumbUrl(uuid)} alt={$_('photos.thumbnail', { values: { n: i + 1 } })}
               referrerpolicy="no-referrer"
               style="width:52px; height:36px; object-fit:cover; border-radius:3px;" />
        </button>
      {/each}
    </div>
  {/if}

  <p class="mt-1 mb-0">
    <MapCompleteLink href={mcUrl} label={$_('popup.addPhoto')} />
  </p>

{/if}

<!-- The photo dialog (#1098): the picture itself, the viewer only for a 360°
     photo. Created on activation only, so no viewer before a click (#852). -->
{#if fullscreen}
  <PanoramaxPhotoDialog {uuids} bind:index={modalIndex} title={$_('modal.streetPhoto')} onclose={closeModal} />
{/if}

<style>
  /* A real <button> now, so the browser gives it keyboard activation and a
     focus ring for free; the reset below is what a button needs to look like
     the image container it replaced. */
  .panoramax-preview {
    position: relative;
    display: block;
    width: 100%;
    padding: 0;
    border: none;
    background: var(--color-muted);
    cursor: pointer;
    border-radius: 4px;
    overflow: hidden;
  }
  .panoramax-preview:focus-visible {
    outline: 2px solid var(--color-primary);
    outline-offset: 2px;
  }
  .panoramax-overlay {
    position: absolute;
    inset: 0;
    z-index: 1;
    border-radius: 4px;
  }
  /* Says "this will play something" rather than "this is a photo", so the
     visitor knows an activation is what loads the viewer. */
  .panoramax-play {
    position: absolute;
    top: 50%; left: 50%;
    transform: translate(-50%, -50%);
    background: rgba(0, 0, 0, 0.55);
    color: #fff;
    border-radius: 50%;
    width: 48px; height: 48px;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 28px;
    pointer-events: none;
  }
  .panoramax-preview:hover .panoramax-play {
    background: rgba(0, 0, 0, 0.72);
  }
  .panoramax-thumb-missing {
    height: 240px;
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--color-muted);
    color: #d1d5db;
    font-size: 2.2rem;
  }
  .panoramax-expand {
    position: absolute;
    bottom: 8px; right: 8px;
    background: rgba(255,255,255,0.85);
    border-radius: 3px;
    padding: 4px 5px;
    font-size: 13px;
    pointer-events: none;
  }

  .thumb-btn {
    background: none; border: 2px solid transparent; border-radius: 3px;
    padding: 0; cursor: pointer;
  }
  .thumb-active { border-color: var(--color-primary); }

  .strip-thumb {
    position: relative;
    flex: 0 0 auto;
    width: 104px;
    height: 78px;
    padding: 0;
    border: 0;
    border-radius: 12px;
    overflow: hidden;
    cursor: pointer;
    background: var(--color-muted);
    scroll-snap-align: start;
  }
  .strip-thumb img { width: 100%; height: 100%; object-fit: cover; display: block; }
  .strip-thumb:focus-visible { outline: 2px solid var(--color-primary); outline-offset: 2px; }
  .strip-missing {
    width: 100%;
    height: 100%;
    display: grid;
    place-items: center;
    color: var(--color-subtle);
  }
  .strip-play {
    position: absolute;
    right: 6px;
    bottom: 6px;
    width: 22px;
    height: 22px;
    display: grid;
    place-items: center;
    border-radius: 50%;
    background: rgba(255, 255, 255, 0.9);
    color: var(--color-ink);
    font-size: 14px;
  }
</style>
