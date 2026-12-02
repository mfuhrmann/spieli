import assert from 'node:assert/strict';
import { macroRingStyleFn, finderMacroRingStyleFn, quantiseSegments,
         setMacroRingTranslator, macroRingLabel, fitLabelPx, MACRO_RING_LABEL_KEYS } from './macroRingStyle.js';
import { readFileSync } from 'node:fs';

// Fake OL feature: only `.get(key)` is consulted by macroRingStyleFn.
const feat = (props) => ({ get: (k) => props[k] });

// Each variant resolves to a distinct Style instance.
const offline       = macroRingStyleFn(feat({ _offline: true }));
const importing     = macroRingStyleFn(feat({ _importing: true }));
const cantFilter    = macroRingStyleFn(feat({ _cantFilter: true }));
const filteredEmpty = macroRingStyleFn(feat({ _filteredEmpty: true }));
const degraded      = macroRingStyleFn(feat({ _degraded: true }));
const healthy       = macroRingStyleFn(feat({}));

// 1. Six distinct styles
{
  const styles = [offline, importing, cantFilter, filteredEmpty, degraded, healthy];
  const unique = new Set(styles);
  assert.equal(unique.size, 6, 'expected six distinct macro ring styles');
}

// 2. _filteredEmpty maps to its own (grey "no match") style, not degraded/healthy
{
  assert.notEqual(filteredEmpty, degraded, 'no-match must differ from degraded');
  assert.notEqual(filteredEmpty, healthy, 'no-match must differ from healthy');
}

// 3. Backend-health states take precedence over a filter outcome
{
  assert.equal(
    macroRingStyleFn(feat({ _offline: true, _filteredEmpty: true })),
    offline,
    'offline must win over filteredEmpty',
  );
  assert.equal(
    macroRingStyleFn(feat({ _importing: true, _filteredEmpty: true })),
    importing,
    'importing must win over filteredEmpty',
  );
}

// 4. filteredEmpty sits above degraded (no-match outranks no-data)
{
  assert.equal(
    macroRingStyleFn(feat({ _filteredEmpty: true, _degraded: true })),
    filteredEmpty,
    'filteredEmpty must win over degraded',
  );
}

// 5. cantFilter (#688) sits above the filter outcomes but below backend health
{
  assert.equal(
    macroRingStyleFn(feat({ _cantFilter: true, _filteredEmpty: true, _degraded: true })),
    cantFilter,
    'cantFilter must win over filteredEmpty and degraded',
  );
  assert.equal(
    macroRingStyleFn(feat({ _offline: true, _cantFilter: true })),
    offline,
    'offline must win over cantFilter',
  );
  assert.equal(
    macroRingStyleFn(feat({ _importing: true, _cantFilter: true })),
    importing,
    'importing must win over cantFilter',
  );
  assert.notEqual(cantFilter, healthy, 'cantFilter must differ from healthy');
}


// ── quantiseSegments ────────────────────────────────────────────────────────

// The four arcs must always sum to exactly ten tenths: fewer leaves a gap,
// more wraps the last arc over the first.
{
  const cases = [
    [33, 33, 34, 0],
    [25, 25, 50, 0],
    [1, 1, 1, 0],
    [0, 0, 1, 0],
    [7, 11, 13, 5],
    [0, 0, 0, 0],
    [1, 0, 0, 0],
  ];
  for (const [c, p, m, r] of cases) {
    const seg = quantiseSegments(c, p, m, r);
    assert.equal(
      seg.reduce((a, b) => a + b, 0), 10,
      `segments for ${c}/${p}/${m}/${r} sum to ${seg} instead of 10`,
    );
    assert.ok(seg.every(v => v >= 0), `negative segment in ${seg}`);
  }
}

// A backend with no access-restricted playgrounds must never get a restricted
// arc. The residual used to be dumped here, inventing a violet wedge out of
// rounding error alone.
{
  for (const [c, p, m] of [[33, 33, 34], [1, 1, 1], [5, 5, 5], [2, 3, 4]]) {
    const [, , , r10] = quantiseSegments(c, p, m, 0);
    assert.equal(r10, 0, `restricted arc ${r10} invented for ${c}/${p}/${m} with restricted=0`);
  }
}

// A real restricted count still gets its arc.
{
  const [, , , r10] = quantiseSegments(0, 0, 0, 9);
  assert.equal(r10, 10);
}


// --- Finder mode (mapping detail off, #924) ---
{
  // Health variants render the same in both modes…
  for (const props of [{ _offline: true }, { _importing: true }, { _filteredEmpty: true }, { _degraded: true }]) {
    assert.equal(finderMacroRingStyleFn(feat(props)), macroRingStyleFn(feat(props)), JSON.stringify(props));
  }
  // …healthy and can't-filter get their own neutral styles.
  assert.notEqual(finderMacroRingStyleFn(feat({})), healthy);
  assert.notEqual(finderMacroRingStyleFn(feat({ _cantFilter: true })), cantFilter);
  assert.notEqual(finderMacroRingStyleFn(feat({})), finderMacroRingStyleFn(feat({ _cantFilter: true })));
  // Precedence still holds: offline beats can't-filter.
  assert.equal(finderMacroRingStyleFn(feat({ _offline: true, _cantFilter: true })), offline);
}

// State labels come from the locale files (#1059).
{
  // No translator yet: English.
  setMacroRingTranslator(null);
  assert.equal(macroRingLabel('noData'), 'no data');
  // The active locale's text, looked up by message id.
  const de = JSON.parse(readFileSync(new URL('../../../locales/de.json', import.meta.url)));
  const en = JSON.parse(readFileSync(new URL('../../../locales/en.json', import.meta.url)));
  const lookup = (msgs) => (id) => id.split('.').reduce((o, k) => o?.[k], msgs);
  // Every label key exists in en and de.
  for (const id of Object.values(MACRO_RING_LABEL_KEYS)) {
    assert.equal(typeof lookup(en)(id), 'string', `en lacks ${id}`);
    assert.equal(typeof lookup(de)(id), 'string', `de lacks ${id}`);
  }
  setMacroRingTranslator(lookup(de));
  assert.equal(macroRingLabel('noData'), 'keine Daten');
  // "updating" is the drawer's word for the same state, so the two agree.
  assert.equal(macroRingLabel('updating'), de.hub.importing);
  // svelte-i18n answers a missing id with the id itself: fall back to English.
  setMacroRingTranslator((id) => id);
  assert.equal(macroRingLabel('unfiltered'), 'unfiltered');
  // A translator that throws (locale not loaded yet) does not break drawing.
  setMacroRingTranslator(() => { throw new Error('no locale'); });
  assert.equal(macroRingLabel('offline'), 'offline');
  setMacroRingTranslator(null);
}

// A label that does not fit shrinks, but never below 8 px.
{
  const measure = (text, px) => text.length * px * 0.6;
  assert.equal(fitLabelPx(measure, 'no data', 60), 11);
  const px = fitLabelPx(measure, 'Aktualisierung', 80);
  assert.ok(px < 11 && px >= 8);
  assert.ok(measure('Aktualisierung', px) <= 80);
  assert.equal(fitLabelPx(measure, 'x'.repeat(40), 30), 8);
}
console.log('macroRingStyle.test.js OK');
