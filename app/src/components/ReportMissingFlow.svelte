<script>
  // "Missing a playground?" (#1000): crosshair placement, duplicate check,
  // form, thank-you, plus the empty-area hint. The entry points only call
  // startReport() or, for a playground spieli already knows, startHint()
  // (#1073), which opens the form directly over the panel; everything after
  // that lives here. A hint is sent with the visitor's own OSM account
  // (#1151): the login runs on Send, in a popup, and the form waits for it.
  // Note text and sending are in lib/osmNotes.js, the login in lib/osmLogin.js.
  import { onDestroy, tick } from 'svelte';
  import { get } from 'svelte/store';
  import { _ } from 'svelte-i18n';
  import { MapPinPlus, Navigation2, X, Check, Info, Pencil, ExternalLink, LogOut } from 'lucide-svelte';
  import { fromLonLat, toLonLat } from 'ol/proj.js';
  import { buffer } from 'ol/extent.js';
  import GeoJSON from 'ol/format/GeoJSON.js';
  import { modal, modalOpen } from '../stores/modalOpen.js';
  import { mapStore } from '../stores/map.js';
  import { playgroundSourceStore } from '../stores/playgroundSource.js';
  import { activeTierStore } from '../stores/tier.js';
  import { effectiveFilterStore, hasActiveFilters } from '../stores/filters.js';
  import { selection, hasSelection } from '../stores/selection.js';
  import { location } from '../stores/location.js';
  import { dataCoverage, coverageAt, isCovered } from '../stores/dataCoverage.js';
  import { reportStep, reportBusy, reportTarget, startReport, cancelReport } from '../stores/reportMissing.js';
  import { deviceLabel } from '../lib/deviceLabel.js';
  import { deviceIcon } from '../lib/activities.js';
  import { fetchPlaygroundsBbox } from '../lib/api.js';
  import { tagWithBackend } from '../hub/backendTag.js';
  import { getPlaygroundTitle, fitViewToSelection } from '../lib/playgroundHelpers.js';
  import { osmNotesUrl, osmOauthClientId, hintsEnabled, regionLang, privacyUrl, apiBaseUrl } from '../lib/config.js';
  import {
    REPORT_EQUIPMENT, REPORT_SHADE, DETAILS_MAX, NAME_MAX, buildNoteText, createNote,
    mapCompleteAddUrl, dropLegacyNoteStorage,
  } from '../lib/osmNotes.js';
  import {
    preparePkce, authorizeUrl, redirectUri, savePending, readPending, clearPending,
    readResult, clearResult, exchangeCode, revokeToken, readLogin, saveLogin, forgetLogin, RESULT_KEY,
  } from '../lib/osmLogin.js';

  /** Fallback backend URL for a duplicate hit that carries no `_backendUrl`. */
  export let defaultBackendUrl = '';

  // Below this a crosshair spans several streets; the note would send a
  // mapper looking in the wrong place.
  const PLACE_MIN_ZOOM = 16;
  // "Do you mean this one?" radius, in metres on the ground.
  const DUPE_RADIUS_M = 50;
  // The empty-area hint waits this long after the map settles, so it does not
  // flash while the polygon tier is still loading.
  const EMPTY_HINT_DELAY_MS = 1500;
  const OSMF_PRIVACY_URL = 'https://osmfoundation.org/wiki/Privacy_Policy';

  let zoom = 0;
  let dupeFeature = null;
  let spot = null;          // { lat, lon } chosen in the place step
  let equipment = [];
  let fenced = false;
  let shade = null;         // hint form only: 'yes' | 'partial' | null
  let name = '';
  let details = '';
  let sending = false;
  let sendError = false;    // false | 'failed' | 'relogin'
  let sentNote = null;      // { id, url, user }

  // Earlier versions could keep sent hints on the device and counted them per
  // session; both went with #1151, and so does what they stored.
  dropLegacyNoteStorage();

  // ── map wiring ────────────────────────────────────────────────────────────

  let attachedMap = null;
  let emptyTimer = null;
  let showEmptyHint = false;
  let emptyHintDismissed = false;

  function onMoveEnd() {
    zoom = attachedMap?.getView().getZoom() ?? 0;
    showEmptyHint = false;
    clearTimeout(emptyTimer);
    emptyTimer = setTimeout(evaluateEmptyHint, EMPTY_HINT_DELAY_MS);
  }

  function evaluateEmptyHint() {
    const source = get(playgroundSourceStore);
    if (!attachedMap || !source || emptyHintDismissed) { showEmptyHint = false; return; }
    // A filter can empty the view on its own; the hint would then claim a
    // gap that is not there.
    if (get(reportStep) || get(hasSelection) || get(activeTierStore) !== 'polygon'
        || hasActiveFilters(get(effectiveFilterStore))) {
      showEmptyHint = false;
      return;
    }
    // Outside the data this map has, an empty view says nothing about OSM.
    const view = attachedMap.getView();
    const [lon, lat] = toLonLat(view.getCenter());
    if (!isCovered(get(dataCoverage), lon, lat)) { showEmptyHint = false; return; }
    const extent = view.calculateExtent(attachedMap.getSize());
    showEmptyHint = source.getFeaturesInExtent(extent).length === 0;
  }

  // The polygon tier can land after the hint was decided (a slow backend, a
  // hub fan-out): re-check when the source changes, so the hint goes away as
  // soon as playgrounds arrive.
  let watchedSource = null;
  function onSourceChange() { if (showEmptyHint) evaluateEmptyHint(); }
  $: watchSource($playgroundSourceStore);
  function watchSource(source) {
    if (watchedSource === source) return;
    watchedSource?.un('change', onSourceChange);
    watchedSource = source;
    watchedSource?.on('change', onSourceChange);
  }

  function attach(map) {
    if (attachedMap === map) return;
    detach();
    if (!map) return;
    attachedMap = map;
    map.on('moveend', onMoveEnd);
    zoom = map.getView().getZoom() ?? 0;
  }

  function detach() {
    if (!attachedMap) return;
    attachedMap.un('moveend', onMoveEnd);
    attachedMap = null;
  }

  $: attach($mapStore);
  onDestroy(() => { detach(); watchSource(null); clearTimeout(emptyTimer); if (awaitingLogin) cancelLogin(); });

  // ── place step ────────────────────────────────────────────────────────────

  // A new report: reset the form, frame the start spot. startReport() has
  // already closed any open panel, in step with the history entries.
  let lastStep = null;
  $: onStepChange($reportStep);
  function onStepChange(step) {
    if (step && lastStep === null) beginReport();
    // Closed (or moved off the form) while waiting for the login: the login
    // is abandoned, so its verifier must not stay behind.
    if (step !== 'form' && awaitingLogin) cancelLogin();
    if (step !== lastStep) moveFocus(step);
    lastStep = step;
  }

  // Each step replaces the previous one's content, so the focused button
  // disappears with it. Move focus to the new step's heading, which a screen
  // reader then announces; on close, back to the map's report button.
  async function moveFocus(step) {
    await tick();
    if (step) {
      document.querySelector('[data-report-focus]')?.focus({ preventScroll: true });
    } else if (!document.activeElement || document.activeElement === document.body) {
      document.querySelector('.report-btn')?.focus({ preventScroll: true });
    }
  }

  function beginReport() {
    showEmptyHint = false;
    equipment = [];
    fenced = false;
    shade = null;
    name = '';
    details = '';
    sendError = false;
    loginNote = null;
    sentNote = null;
    dupeFeature = null;
    checking = false;
    flowId += 1;
    // A hint about a known playground starts at the form; the note goes to
    // the playground's interior point. Checked once per flow, so the send
    // button does not change under the visitor's finger.
    const target = get(reportTarget);
    spot = target ? { lat: target.lat, lon: target.lon } : null;
    outside = false;
    login = readLogin();
    // Ready before Send, so Send can open the login popup within the click.
    if (hintsEnabled && !login) preparePkceNow();
  }

  function useMyLocation() {
    const loc = get(location);
    const view = attachedMap?.getView();
    if (!loc || !view) return;
    view.animate({
      center: fromLonLat([loc.lon, loc.lat]),
      zoom: Math.max(view.getZoom() ?? 0, 18),
      duration: 400,
    });
  }

  function zoomCloser() {
    const view = attachedMap?.getView();
    view?.animate({ zoom: PLACE_MIN_ZOOM + 1, duration: 300 });
  }

  // Every async step checks this: a report closed (or restarted) while a
  // request was in flight must not be pushed forward by its answer.
  let flowId = 0;
  let checking = false;
  let outside = false;
  const geojson = new GeoJSON();

  async function confirmSpot() {
    const view = attachedMap?.getView();
    if (!view || checking) return;
    const center = view.getCenter();
    const [lon, lat] = toLonLat(center);
    spot = { lat, lon };
    const coverage = get(dataCoverage);
    outside = !isCovered(coverage, lon, lat);
    if (outside) {
      // No data here, so no duplicate check is possible. The form still
      // comes, with a sentence saying so: a duplicate note costs a local
      // mapper one click, an editor costs the visitor their hint.
      dupeFeature = null;
      afterPlace();
      return;
    }
    const id = flowId;
    checking = true;
    // Coverage not known yet: standalone still has its one backend to ask.
    const backends = Array.isArray(coverage) && coverage.length
      ? coverageAt(coverage, lon, lat)
      : (apiBaseUrl ? [{ url: apiBaseUrl }] : []);
    const nearby = await fetchNearby(center, lat, backends);
    checking = false;
    if (id !== flowId || get(reportStep) !== 'place') return;
    dupeFeature = nearbyPlayground(center, lat, nearby);
    if (dupeFeature) reportStep.set('dupe');
    else afterPlace();
  }

  // Placing ends in the hint form (#1151: no choose step, the hint is the main
  // way). Without hints on this instance, in the one MapComplete card.
  function afterPlace() {
    reportStep.set(hintsEnabled ? 'form' : 'mapcomplete');
  }

  // Ask the backend(s) holding this spot for playgrounds right around it.
  // The polygon source alone is not enough: after a zoom-in its fetch is
  // often still in flight (300 ms debounce plus the request), and a quick
  // "Next" would find nothing and skip "Do you mean this one?".
  async function fetchNearby(center, lat, backends) {
    const r = (DUPE_RADIUS_M * 2) / Math.cos((lat * Math.PI) / 180);
    const extent = buffer([...center, ...center], r);
    const results = await Promise.allSettled(backends.map(async (b) => {
      const fc = await fetchPlaygroundsBbox(extent, b.url);
      const features = geojson.readFeatures(fc, { dataProjection: 'EPSG:4326', featureProjection: 'EPSG:3857' });
      for (const f of features) tagWithBackend(f, b);
      return features;
    }));
    return results.flatMap(res => (res.status === 'fulfilled' ? res.value : []));
  }

  // The closest known playground within DUPE_RADIUS_M of the crosshair, or
  // null: from the fetched candidates and from what the map already shows.
  // Web Mercator stretches distances by 1/cos(latitude), so the ground radius
  // is scaled before it is compared with map units.
  function nearbyPlayground(center, lat, fetched = []) {
    const source = get(playgroundSourceStore);
    const r = DUPE_RADIUS_M / Math.cos((lat * Math.PI) / 180);
    const area = buffer([...center, ...center], r);
    const candidates = [...fetched, ...(source ? source.getFeaturesInExtent(area) : [])];
    let best = null;
    let bestDist = Infinity;
    for (const f of candidates) {
      const geom = f.getGeometry();
      if (!geom) continue;
      const d = geom.intersectsCoordinate(center)
        ? 0
        : Math.hypot(...geom.getClosestPoint(center).map((v, i) => v - center[i]));
      if (d <= r && d < bestDist) { best = f; bestDist = d; }
    }
    return best;
  }

  function showDupe() {
    const f = dupeFeature;
    if (!f) { cancelReport(); return; }
    // Open the playground only once the report's history entry is gone, so
    // the panel's own entry is not popped by that back.
    cancelReport(() => {
      selection.select(f, f.get('_backendUrl') ?? defaultBackendUrl);
      const view = attachedMap?.getView();
      if (view) fitViewToSelection(view, f.getGeometry().getExtent());
    });
  }

  $: dupeTitle = dupeFeature ? getPlaygroundTitle(dupeFeature.getProperties(), $_) : '';

  // ── form step ─────────────────────────────────────────────────────────────

  // Hint about a known playground: offer only what is not known yet (#1073).
  $: target = $reportTarget;
  $: chipKeys = target
    ? REPORT_EQUIPMENT.filter(k => !(target.knownDevices ?? []).includes(k))
    : REPORT_EQUIPMENT;
  $: offerFence = !target || !target.fenceKnown;
  $: offerShade = !!target && !target.shadeKnown;
  $: offerName = !target || !target.hasName;
  // A missing-playground report carries information by its location alone; a
  // hint about a known playground with nothing ticked or written carries
  // none, so it cannot be sent.
  $: hintEmpty = !!target && !equipment.length && !fenced && !shade
    && !(offerName && name.trim()) && !details.trim();

  function toggleEquipment(key) {
    equipment = equipment.includes(key) ? equipment.filter(k => k !== key) : [...equipment, key];
  }

  // ── login and sending (#1151) ─────────────────────────────────────────────

  let login = null;         // { token, user } for this tab, or null
  let pkce = null;          // { verifier, state, challenge }, prepared before Send
  let pkcePending = null;   // the promise preparing it
  let awaitingLogin = false;
  let loginUrl = '';
  let loginWindow = null;
  let loginNote = null;     // 'declined' | null
  const redirect = redirectUri();

  function preparePkceNow() {
    pkce = null;
    pkcePending = preparePkce()
      .then(p => (pkce = p))
      .catch((err) => {
        // No Web Crypto: plain http to a LAN address, or a very old browser.
        console.warn('[report] the OSM login is not available here:', err);
        return null;
      });
  }

  async function send() {
    if (!spot || sending || awaitingLogin) return;
    sendError = false;
    loginNote = null;
    login = readLogin();
    if (login) {
      await sendWith(login.token);
      return;
    }
    // Not logged in yet. Everything up to window.open stays synchronous when
    // the pair is ready: a popup opened after an await is blocked.
    const p = pkce ?? await pkcePending;
    if (!p || !savePending(p)) {
      // Without Web Crypto or storage the login cannot complete.
      sendError = 'failed';
      return;
    }
    loginUrl = authorizeUrl({
      base: osmNotesUrl, clientId: osmOauthClientId, redirect, challenge: p.challenge, state: p.state,
    });
    loginWindow = window.open(loginUrl, 'spieli-osm-login', 'popup,width=600,height=720');
    awaitingLogin = true;
  }

  // The landing page hands the answer over through localStorage. A tab in the
  // background (a phone that froze it while the visitor confirmed their
  // email) may miss the storage event, so returning to it checks as well.
  function onStorage(e) {
    if (e.key === RESULT_KEY && e.newValue) takeLoginResult();
  }
  function onReturn() {
    if (document.visibilityState === 'visible') takeLoginResult();
  }

  async function takeLoginResult() {
    if (!awaitingLogin) return;
    const result = readResult();
    const pending = readPending();
    // Not ours: an abandoned attempt, or another spieli tab's login.
    if (!result || !pending || result.state !== pending.state) return;
    // Taking it is the acknowledgement the landing page waits for.
    clearResult();
    clearPending();
    awaitingLogin = false;
    loginWindow = null;
    preparePkceNow();
    if (result.error || !result.code) {
      loginNote = 'declined';
      return;
    }
    const id = flowId;
    sending = true;
    reportBusy.set(true);
    try {
      const token = await exchangeCode({
        base: osmNotesUrl, clientId: osmOauthClientId, code: result.code, verifier: pending.verifier, redirect,
      });
      login = { token, user: null };
      saveLogin(login);
    } catch (err) {
      console.warn('[report] the OSM login failed:', err);
      sendError = 'failed';
      return;
    } finally {
      sending = false;
      reportBusy.set(false);
    }
    if (id !== flowId) return;
    await sendWith(login.token);
  }

  function cancelLogin() {
    awaitingLogin = false;
    clearPending();
    try { loginWindow?.close(); } catch { /* already gone */ }
    loginWindow = null;
    preparePkceNow();
  }

  function logout() {
    const token = login?.token;
    forgetLogin();
    login = null;
    sendError = false;
    if (token) revokeToken({ base: osmNotesUrl, clientId: osmOauthClientId, token });
    preparePkceNow();
  }

  async function sendWith(token) {
    const id = flowId;
    sending = true;
    reportBusy.set(true);
    sendError = false;
    try {
      const text = buildNoteText({
        equipment, fenced, shade, name: offerName ? name : '', details, lang: regionLang, target,
      });
      const note = await createNote({ lat: spot.lat, lon: spot.lon, text, base: osmNotesUrl, token });
      // The note names the account: from now on the form can say who is
      // logged in, without asking for read access to the profile.
      if (note.user) {
        login = { token, user: note.user };
        saveLogin(login);
      }
      // Closing is blocked while sending, but a restart in between would
      // still be overtaken by this answer.
      if (id !== flowId) return;
      sentNote = note;
      reportStep.set('done');
    } catch (err) {
      console.warn('[report] sending the note failed:', err);
      if (err?.status === 401 || err?.status === 403) {
        // The token is no longer accepted (revoked on openstreetmap.org, say):
        // forget it, and the next Send logs in again. The form stays.
        forgetLogin();
        login = null;
        preparePkceNow();
        sendError = 'relogin';
      } else {
        sendError = 'failed';
      }
    } finally {
      sending = false;
      reportBusy.set(false);
    }
  }

  $: mcUrl = target?.mcUrl || (spot ? mapCompleteAddUrl(spot.lat, spot.lon) : '');

  // ── keyboard ──────────────────────────────────────────────────────────────

  function onKeydown(e) {
    if (e.key !== 'Escape') return;
    if ($reportStep) {
      // Tells the detail panel's Escape handler this one was ours, so a hint
      // dialog closes without also closing the panel underneath.
      e.preventDefault();
      cancelReport();   // a no-op while sending
    }
  }
</script>

<svelte:window onkeydown={onKeydown} onstorage={onStorage} onfocus={onReturn} />
<svelte:document onvisibilitychange={onReturn} />

{#if $reportStep === 'place' || $reportStep === 'dupe'}
  <div class="crosshair" aria-hidden="true">
    <svg viewBox="0 0 48 48" width="48" height="48">
      <circle cx="24" cy="24" r="10" fill="none" stroke="#ffffff" stroke-width="5" />
      <circle cx="24" cy="24" r="10" fill="none" stroke="#047857" stroke-width="2.5" />
      <path d="M24 2v12M24 34v12M2 24h12M34 24h12" stroke="#ffffff" stroke-width="5" stroke-linecap="round" />
      <path d="M24 2v12M24 34v12M2 24h12M34 24h12" stroke="#047857" stroke-width="2.5" stroke-linecap="round" />
      <circle cx="24" cy="24" r="2" fill="#047857" />
    </svg>
  </div>
{/if}

{#if $reportStep === 'place'}
  <div class="report-card" role="region" aria-label={$_('report.place.title')}>
    <div class="card-head">
      <h2 class="card-title" tabindex="-1" data-report-focus>{$_('report.place.title')}</h2>
      <button type="button" class="icon-btn" onclick={cancelReport} aria-label={$_('report.cancel')}>
        <X class="h-4 w-4" />
      </button>
    </div>
    <p class="card-text">{$_('report.place.hint')}</p>
    <div class="card-actions">
      {#if $location}
        <button type="button" class="btn btn-secondary" onclick={useMyLocation}>
          <Navigation2 class="h-4 w-4" aria-hidden="true" />
          {$_('report.place.here')}
        </button>
      {/if}
      {#if zoom < PLACE_MIN_ZOOM}
        <button type="button" class="btn btn-primary" onclick={zoomCloser}>{$_('report.place.zoomIn')}</button>
      {:else}
        <button type="button" class="btn btn-primary" onclick={confirmSpot} disabled={checking} aria-busy={checking}>
          {checking ? $_('report.place.checking') : $_('report.place.next')}
        </button>
      {/if}
    </div>
  </div>
{/if}

{#if $reportStep === 'dupe'}
  <div class="report-card" role="region" aria-label={$_('report.dupe.title')}>
    <h2 class="card-title" tabindex="-1" data-report-focus>{$_('report.dupe.title')}</h2>
    <p class="card-text">{$_('report.dupe.text', { values: { name: dupeTitle } })}</p>
    <div class="card-actions">
      <button type="button" class="btn btn-secondary" onclick={afterPlace}>{$_('report.dupe.other')}</button>
      <button type="button" class="btn btn-primary" onclick={showDupe}>{$_('report.dupe.show')}</button>
    </div>
  </div>
{/if}

{#if $reportStep === 'mapcomplete' || $reportStep === 'form' || $reportStep === 'done'}
  <!-- svelte-ignore a11y-click-events-have-key-events -->
  <!-- svelte-ignore a11y-no-static-element-interactions -->
  <div class="modal-backdrop" onclick={(e) => { if (e.target === e.currentTarget) cancelReport(); }}>
    <div class="modal-box" role="dialog" aria-modal="true" use:modal aria-labelledby="report-title">
      {#if $reportStep === 'mapcomplete'}
        <!-- Only where this instance offers no hint: MapComplete at the spot. -->
        <div class="modal-header">
          <h2 class="modal-title" id="report-title" tabindex="-1" data-report-focus>{$_('report.mapcomplete.title')}</h2>
          <button type="button" class="icon-btn" onclick={cancelReport} aria-label={$_('report.cancel')}>
            <X class="h-4 w-4" />
          </button>
        </div>
        <div class="modal-body">
          {#if outside}
            <p class="card-text">{$_('report.mapcomplete.outside')}</p>
          {/if}
          <a class="option" href={mcUrl} target="_blank" rel="noopener noreferrer" onclick={() => cancelReport()}>
            <span class="option-icon"><Pencil class="h-5 w-5" aria-hidden="true" /></span>
            <span class="option-body">
              <span class="option-title">{$_('report.mapcomplete.action')}</span>
              <span class="option-text">{$_('report.mapcomplete.text')}</span>
            </span>
            <ExternalLink class="h-4 w-4 option-ext" aria-hidden="true" />
          </a>
          <div class="card-actions">
            <button type="button" class="btn btn-secondary" onclick={() => reportStep.set('place')}>{$_('report.form.back')}</button>
          </div>
        </div>
      {:else if $reportStep === 'form'}
        <div class="modal-header">
          <h2 class="modal-title" id="report-title" tabindex="-1" data-report-focus>{target ? $_('report.hint.title') : $_('report.form.title')}</h2>
          <button type="button" class="icon-btn" onclick={cancelReport} aria-label={$_('report.cancel')} disabled={sending}>
            <X class="h-4 w-4" />
          </button>
        </div>
        <div class="modal-body">
          <p class="card-text">{target ? $_('report.hint.intro') : $_('report.form.intro')}</p>
          {#if outside && !target}
            <p class="card-text" data-testid="report-outside">{$_('report.form.outside')}</p>
          {/if}

          {#if chipKeys.length || offerFence}
            <fieldset class="field">
              <legend class="field-label">{$_('report.form.equipmentLabel')}</legend>
              <div class="chips">
                {#each chipKeys as key (key)}
                  {@const icon = deviceIcon(key)}
                  <button type="button" class="chip" class:chip-on={equipment.includes(key)} data-chip={key}
                    aria-pressed={equipment.includes(key)} onclick={() => toggleEquipment(key)}>
                    {#if equipment.includes(key)}<Check class="h-3 w-3" aria-hidden="true" />{:else if icon}<span aria-hidden="true">{icon}</span>{/if}
                    {deviceLabel(key, $_)}
                  </button>
                {/each}
                {#if offerFence}
                  <button type="button" class="chip" class:chip-on={fenced} data-chip="fenced"
                    aria-pressed={fenced} onclick={() => fenced = !fenced}>
                    {#if fenced}<Check class="h-3 w-3" aria-hidden="true" />{/if}
                    {$_('report.form.fenced')}
                  </button>
                {/if}
              </div>
            </fieldset>
          {/if}

          {#if offerShade}
            <fieldset class="field">
              <legend class="field-label">{$_('report.hint.shadeLabel')}</legend>
              <div class="chips">
                {#each REPORT_SHADE as value (value)}
                  <button type="button" class="chip" class:chip-on={shade === value} data-chip={`shade-${value}`}
                    aria-pressed={shade === value} onclick={() => shade = shade === value ? null : value}>
                    {#if shade === value}<Check class="h-3 w-3" aria-hidden="true" />{/if}
                    {$_(value === 'yes' ? 'details.shaded' : 'panel.partlyShaded')}
                  </button>
                {/each}
              </div>
            </fieldset>
          {/if}

          {#if offerName}
            <label class="field">
              <span class="field-label">{$_('report.form.name')}</span>
              <input class="input" type="text" maxlength={NAME_MAX} bind:value={name} />
            </label>
          {/if}

          <label class="field">
            <span class="field-label">{$_('report.form.details')}</span>
            <textarea class="input" rows="3" maxlength={DETAILS_MAX} bind:value={details}
              placeholder={$_('report.form.detailsPlaceholder')}></textarea>
          </label>

          <div class="good-to-know">
            <Info class="h-4 w-4 good-to-know-icon" aria-hidden="true" />
            <div>
            <p>{$_('report.form.publicWarning')}</p>
            <p class="privacy-links">
              {$_('report.form.privacyLabel')}
              <a href={OSMF_PRIVACY_URL} target="_blank" rel="noopener noreferrer">{$_('report.form.privacyOsmf')}</a>
              {#if privacyUrl}
                · <a href={privacyUrl} target="_blank" rel="noopener">{$_('report.form.privacyThisSite')}</a>
              {/if}
            </p>
            </div>
          </div>

          <p class="login-line" data-testid="login-line">
            {#if login}
              {login.user ? $_('report.form.loggedInAs', { values: { user: login.user } }) : $_('report.form.loggedIn')}
              <button type="button" class="link-btn" onclick={logout} disabled={sending} data-testid="logout">
                <LogOut class="h-3 w-3" aria-hidden="true" />{$_('report.form.logout')}
              </button>
            {:else}
              {$_('report.form.loginNeeded')}
            {/if}
          </p>

          {#if loginNote === 'declined'}
            <p class="note" role="status">{$_('report.form.declined')}</p>
          {/if}
          {#if sendError === 'relogin'}
            <p class="error" role="alert">{$_('report.form.relogin')}</p>
          {:else if sendError}
            <p class="error" role="alert">{$_('report.form.error')}</p>
          {/if}

          {#if awaitingLogin}
            <div class="waiting" role="status" data-testid="login-waiting">
              <p>{$_('report.form.waiting')}</p>
              <!-- Always offered: a blocked popup is not always reported as one. -->
              <a href={loginUrl} target="_blank" rel="noopener">{$_('report.form.popupFallback')}</a>
            </div>
            <div class="card-actions">
              <button type="button" class="btn btn-secondary" onclick={cancelLogin}>{$_('report.form.cancelLogin')}</button>
            </div>
          {:else}
            <div class="card-actions">
              <button type="button" class="btn btn-secondary" disabled={sending}
                onclick={() => target ? cancelReport() : reportStep.set('place')}>{$_('report.form.back')}</button>
              <button type="button" class="btn btn-primary" onclick={send} disabled={sending || hintEmpty}>
                {sending ? $_('report.form.sending') : login ? $_('report.form.send') : $_('report.form.sendLogin')}
              </button>
            </div>
          {/if}

          {#if mcUrl}
            <p class="mc-line">
              {$_('report.form.mcPrompt')}
              <a href={mcUrl} target="_blank" rel="noopener noreferrer" data-testid="form-mapcomplete">{$_('report.form.mcLink')}</a>
            </p>
          {/if}
        </div>
      {:else}
        <div class="modal-header">
          <h2 class="modal-title" id="report-title" tabindex="-1" data-report-focus>{$_('report.done.title')}</h2>
          <button type="button" class="icon-btn" onclick={cancelReport} aria-label={$_('info.closeBtn')}>
            <X class="h-4 w-4" />
          </button>
        </div>
        <div class="modal-body">
          <p class="card-text">{$_('report.done.text')}</p>
          <div class="done-links">
            <a class="btn btn-secondary btn-block" href={sentNote?.url} target="_blank" rel="noopener noreferrer">{$_('report.done.viewNote')}</a>
            <button type="button" class="btn btn-primary btn-block" onclick={cancelReport}>{$_('report.done.close')}</button>
          </div>
        </div>
      {/if}
    </div>
  </div>
{/if}

{#if showEmptyHint && !$reportStep && !$hasSelection && !$modalOpen}
  <div class="empty-hint" role="status">
    <span>{$_('report.empty.text')}</span>
    <button type="button" class="btn btn-primary btn-small" onclick={() => startReport()}>
      <MapPinPlus class="h-4 w-4" aria-hidden="true" />
      {$_('report.empty.action')}
    </button>
    <button type="button" class="icon-btn" aria-label={$_('report.empty.dismiss')}
      onclick={() => { emptyHintDismissed = true; showEmptyHint = false; }}>
      <X class="h-4 w-4" />
    </button>
  </div>
{/if}

<style>
  .crosshair {
    position: absolute;
    top: 50%;
    left: 50%;
    transform: translate(-50%, -50%);
    z-index: 150;
    pointer-events: none;
    filter: drop-shadow(0 1px 2px rgba(0, 0, 0, 0.35));
  }

  .report-card {
    position: absolute;
    left: 50%;
    bottom: 2.5rem;
    transform: translateX(-50%);
    z-index: 250;
    width: min(calc(100vw - 2rem), 420px);
    background: #ffffff;
    border-radius: 12px;
    box-shadow: 0 6px 24px rgba(0, 0, 0, 0.25);
    padding: 0.875rem 1rem 1rem;
    color: var(--color-foreground);
  }

  .card-head {
    display: flex;
    align-items: flex-start;
    justify-content: space-between;
    gap: 0.5rem;
  }

  .card-title,
  .modal-title {
    display: flex;
    align-items: center;
    gap: 0.375rem;
    margin: 0;
    font-size: 1rem;
    font-weight: 700;
    color: var(--color-foreground);
  }

  .card-text {
    margin: 0.375rem 0 0.75rem;
    font-size: 0.875rem;
    line-height: 1.5;
    color: var(--color-foreground);
  }

  .card-actions {
    display: flex;
    flex-wrap: wrap;
    justify-content: flex-end;
    gap: 0.5rem;
  }

  .btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 0.375rem;
    min-height: 40px;
    padding: 0 0.875rem;
    border-radius: 8px;
    border: 1px solid transparent;
    font: inherit;
    font-size: 0.875rem;
    font-weight: 600;
    cursor: pointer;
    text-decoration: none;
  }
  .btn:disabled { opacity: 0.6; cursor: wait; }
  .btn-primary { background: var(--color-primary); color: #ffffff; }
  .btn-primary:hover { background: var(--color-primary-hover); }
  .btn-secondary { background: var(--color-muted); color: var(--color-foreground); border-color: var(--color-border); }
  .btn-secondary:hover { background: var(--color-muted); }
  .btn-block { width: 100%; }
  .btn-small { min-height: 32px; padding: 0 0.625rem; font-size: 0.8125rem; }

  .icon-btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 32px;
    height: 32px;
    flex-shrink: 0;
    border: none;
    border-radius: 6px;
    background: none;
    color: var(--color-muted-foreground);
    cursor: pointer;
  }
  .icon-btn:hover { background: var(--color-muted); color: var(--color-foreground); }

  .modal-backdrop {
    position: fixed;
    inset: 0;
    background: rgba(0, 0, 0, 0.45);
    z-index: 1050;
    display: flex;
    align-items: center;
    justify-content: center;
  }

  .modal-box {
    background: #ffffff;
    border-radius: 10px;
    width: min(92vw, 440px);
    max-height: 88vh;
    overflow-y: auto;
    box-shadow: 0 8px 32px rgba(0, 0, 0, 0.22);
    color: var(--color-foreground);
  }

  .modal-header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 1rem 1.125rem 0.75rem;
    border-bottom: 1px solid var(--color-border);
  }

  .modal-body { padding: 0.75rem 1.125rem 1.125rem; }

  .field {
    display: block;
    margin: 0 0 0.875rem;
    padding: 0;
    border: none;
  }

  .field-label {
    display: block;
    margin-bottom: 0.375rem;
    font-size: 0.8125rem;
    font-weight: 600;
    color: var(--color-foreground);
  }

  .chips { display: flex; flex-wrap: wrap; gap: 0.375rem; }

  .chip {
    display: inline-flex;
    align-items: center;
    gap: 0.25rem;
    min-height: 34px;
    padding: 0 0.75rem;
    border-radius: 999px;
    border: 1px solid var(--color-border);
    background: #ffffff;
    color: var(--color-foreground);
    font: inherit;
    font-size: 0.8125rem;
    cursor: pointer;
  }
  .chip-on { background: var(--color-chip); border-color: var(--color-primary); color: var(--color-primary-hover); font-weight: 600; }

  .input {
    width: 100%;
    padding: 0.5rem 0.625rem;
    border: 1px solid var(--color-border);
    border-radius: 8px;
    font: inherit;
    font-size: 0.875rem;
    color: var(--color-foreground);
    background: #ffffff;
    resize: vertical;
  }
  .input:focus { outline: 2px solid var(--color-primary); outline-offset: 1px; }

  /* Calm on purpose: this informs, it does not warn. */
  .good-to-know {
    display: flex;
    gap: 0.5rem;
    margin: 0 0 0.875rem;
    padding: 0.5rem 0.625rem;
    border-radius: 8px;
    background: var(--color-muted);
    font-size: 0.8125rem;
    line-height: 1.45;
    color: var(--color-muted-foreground);
  }
  .good-to-know p { margin: 0; }
  .good-to-know .privacy-links { margin-top: 0.375rem; }
  .good-to-know a { color: var(--color-primary); font-weight: 600; }
  :global(.good-to-know-icon) { flex-shrink: 0; margin-top: 0.125rem; color: var(--color-muted-foreground); }

  .login-line {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.25rem 0.5rem;
    margin: 0 0 0.875rem;
    font-size: 0.8125rem;
    line-height: 1.45;
    color: var(--color-muted-foreground);
  }
  .link-btn {
    display: inline-flex;
    align-items: center;
    gap: 0.25rem;
    padding: 0;
    border: 0;
    background: none;
    font: inherit;
    font-weight: 600;
    color: var(--color-primary);
    cursor: pointer;
  }
  .link-btn:disabled { cursor: not-allowed; opacity: 0.65; }

  .note {
    margin: 0 0 0.75rem;
    font-size: 0.8125rem;
    color: var(--color-foreground);
  }

  .waiting {
    margin: 0 0 0.75rem;
    font-size: 0.875rem;
    line-height: 1.5;
  }
  .waiting p { margin: 0 0 0.25rem; font-weight: 600; }
  .waiting a,
  .mc-line a { color: var(--color-primary); font-weight: 600; }

  .mc-line {
    margin: 0.875rem 0 0;
    font-size: 0.8125rem;
    line-height: 1.45;
    color: var(--color-muted-foreground);
  }

  .error {
    margin: 0 0 0.75rem;
    font-size: 0.8125rem;
    color: #b91c1c;
  }

  [data-report-focus]:focus { outline: none; }
  [data-report-focus]:focus-visible { outline: 2px solid var(--color-primary); outline-offset: 2px; border-radius: 4px; }

  .option {
    display: flex;
    align-items: flex-start;
    gap: 0.75rem;
    width: 100%;
    padding: 0.875rem;
    border: 1.5px solid var(--color-border);
    border-radius: 10px;
    background: #ffffff;
    font: inherit;
    text-align: left;
    color: var(--color-foreground);
    text-decoration: none;
    margin-bottom: 1rem;
    cursor: pointer;
    transition: border-color 0.12s, background 0.12s;
  }
  .option:hover { border-color: var(--color-primary); background: #f0fdf4; }

  .option-icon {
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
    width: 40px;
    height: 40px;
    border-radius: 50%;
    background: var(--color-chip);
    color: var(--color-primary);
  }

  .option-body { display: flex; flex-direction: column; gap: 0.25rem; flex: 1; min-width: 0; }
  .option-title { font-size: 0.9375rem; font-weight: 700; }
  .option-text { font-size: 0.8125rem; line-height: 1.45; color: var(--color-muted-foreground); }
  :global(.option-ext) { flex-shrink: 0; color: var(--color-muted-foreground); margin-top: 0.125rem; }

  .done-links { display: flex; flex-direction: column; gap: 0.5rem; }

  .empty-hint {
    position: absolute;
    left: 50%;
    bottom: 6rem;
    transform: translateX(-50%);
    z-index: 120;
    display: flex;
    align-items: center;
    gap: 0.5rem;
    width: max-content;
    max-width: calc(100vw - 2rem);
    padding: 0.375rem 0.375rem 0.375rem 0.875rem;
    border-radius: 999px;
    background: #ffffff;
    box-shadow: 0 2px 10px rgba(0, 0, 0, 0.25);
    font-size: 0.8125rem;
    color: var(--color-foreground);
  }

  @media (max-width: 1023px) {
    .report-card { bottom: 1rem; }
    .empty-hint { border-radius: 12px; }
  }
</style>
