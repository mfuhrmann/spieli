// What mappers recorded about who can use a single device (#1185). The one rule
// for the equipment list and the map tooltip.
//
// Unset or unrecognised values give nothing: unknown is never shown as "no".
// These are statements about one device. They feed no filter and no badge, and
// say nothing about whether children can play on it together (#1047).

const TAGS = [
    ['wheelchair', 'wheelchair'],
    ['walking_disability', 'walkingDisability'],
    ['sitting_disability', 'sittingDisability'],
    ['blind', 'blind'],
];

// `designated` (made for this group) includes being usable by it. The plain
// `yes` keys of the last three predate the other values, hence no suffix.
const SUFFIX = { yes: '', designated: '', limited: 'Limited', no: 'No' };

/**
 * i18n keys for a device's accessibility tags, in display order.
 * @param {Object|null|undefined} props - plain GeoJSON feature properties
 * @returns {string[]}
 */
export function deviceAccessibilityKeys(props) {
    const keys = [];
    for (const [tag, name] of TAGS) {
        const value = String(props?.[tag] ?? '').trim().toLowerCase();
        if (!Object.hasOwn(SUFFIX, value)) continue;
        const suffix = SUFFIX[value] || (tag === 'wheelchair' ? 'Yes' : '');
        keys.push(`equipAttr.${name}${suffix}`);
    }
    return keys;
}

/**
 * The statements of several devices shown as one row, each with the number of
 * devices it holds for. Devices without a tag are not counted anywhere.
 * @param {Object[]} propsList
 * @returns {{ key: string, count: number }[]}
 */
export function accessibilitySummary(propsList) {
    const perDevice = propsList.map(deviceAccessibilityKeys);
    const order = TAGS.flatMap(([tag]) =>
        ['yes', 'limited', 'no'].flatMap(value => deviceAccessibilityKeys({ [tag]: value })));
    return order
        .map(key => ({ key, count: perDevice.filter(keys => keys.includes(key)).length }))
        .filter(entry => entry.count > 0);
}
