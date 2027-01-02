import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import { deviceAccessibilityKeys, accessibilitySummary } from './deviceAccessibility.js';
import { getEquipmentAttributesFromProps } from './equipmentAttributes.js';

// Nothing recorded, or nothing we understand, says nothing
assert.deepEqual(deviceAccessibilityKeys({}), []);
assert.deepEqual(deviceAccessibilityKeys(null), []);
assert.deepEqual(deviceAccessibilityKeys({ blind: 'limited if you bump into wall', wheelchair: '', sitting_disability: 'toString' }), []);

// `designated` counts as usable, as it does for the wheelchair filter
assert.deepEqual(deviceAccessibilityKeys({ wheelchair: 'designated' }), ['equipAttr.wheelchairYes']);

// Display order, independent of property order
assert.deepEqual(
  deviceAccessibilityKeys({ blind: 'no', sitting_disability: 'yes', walking_disability: 'limited', wheelchair: ' No ' }),
  ['equipAttr.wheelchairNo', 'equipAttr.walkingDisabilityLimited', 'equipAttr.sittingDisability', 'equipAttr.blindNo'],
);

// Merged rows: counted per statement, untagged devices left out
assert.deepEqual(accessibilitySummary([{}, {}]), []);
assert.deepEqual(
  accessibilitySummary([{ wheelchair: 'no' }, { wheelchair: 'no', blind: 'yes' }, { wheelchair: 'designated', sitting_disability: 'yes' }, {}]),
  [
    { key: 'equipAttr.wheelchairYes', count: 1 },
    { key: 'equipAttr.wheelchairNo', count: 2 },
    { key: 'equipAttr.sittingDisability', count: 1 },
    { key: 'equipAttr.blind', count: 1 },
  ],
);

// Every key the rule can produce has a text in both hand-maintained locales
const locales = ['en', 'de'].map(l => JSON.parse(readFileSync(new URL(`../../../locales/${l}.json`, import.meta.url), 'utf8')));
for (const tag of ['wheelchair', 'walking_disability', 'sitting_disability', 'blind']) {
  for (const value of ['yes', 'designated', 'limited', 'no']) {
    const [key] = deviceAccessibilityKeys({ [tag]: value });
    for (const l of locales) assert.ok(l.equipAttr[key.replace('equipAttr.', '')], `${key} missing`);
  }
}

// The equipment list uses the rule
const { html } = getEquipmentAttributesFromProps({ playground: 'basketswing', sitting_disability: 'yes' }, k => k);
assert.ok(html.includes('equipAttr.sittingDisability'));

console.log('deviceAccessibility: ok');
