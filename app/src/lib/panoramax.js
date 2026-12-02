// Panoramax — helper functions for street-level photos.
//
// Panoramax is the one third party the visitor's browser still contacts in a
// default deployment, and it is deliberate:
//
//   * The thumbnail endpoint answers 308 with a Location on a per-instance
//     derivative host (api.panoramax.xyz -> panoramax.openstreetmap.fr).
//     nginx's proxy module cannot follow a redirect, so relaying it would send
//     the browser to a host the privacy page does not name and the CSP does
//     not allow. Rewriting it would need a proxy location per derivative host,
//     and Panoramax is a federation whose set of those is not ours to
//     enumerate.
//   * The viewer is an <iframe>. Serving a whole interactive third-party
//     application from this origin would grant it same-origin privileges here
//     — access to this site's storage, and a document able to script the
//     embedding page's origin. That is worse than a cross-origin iframe.
//
// Both are disclosed in docs/reference/external-services.md and on the
// generated privacy page, and api.panoramax.xyz is named in img-src and
// frame-src. Gating the iframe behind an explicit click is #852.
//
// These helpers exist so the host appears once rather than in every component
// that renders a photo.

const PANORAMAX = 'https://api.panoramax.xyz';

// Thumbnail URL for a Panoramax photo UUID.
export function panoramaxThumbUrl(uuid) {
    return `${PANORAMAX}/api/pictures/${uuid}/thumb.jpg`;
}

// The picture itself, at the size Panoramax serves for screens (2048 px on
// the long side). Same endpoint and redirect as the thumbnail (#1098).
export function panoramaxPhotoUrl(uuid) {
    return `${PANORAMAX}/api/pictures/${uuid}/sd.jpg`;
}

// The photo's page on Panoramax, with map and sequence, for a plain link.
export function panoramaxPageUrl(uuid) {
    return `${PANORAMAX}/?pic=${uuid}`;
}

// An equirectangular 360° photo is exactly twice as wide as it is high; as a
// flat picture it is an unreadable strip, so it goes to the viewer instead.
// The 0.5 % tolerance covers rounding in the served derivative.
export function isPanoramaShape(width, height) {
    return width > 0 && height > 0 && Math.abs(width / height - 2) < 0.01;
}

// Viewer URL for a Panoramax photo UUID.
export function panoramaxViewerUrl(uuid) {
    return `${PANORAMAX}/?pic=${uuid}&nav=none&focus=pic`;
}

// Panoramax photo UUIDs from a feature's OSM tags, in tag order: `panoramax`,
// then `panoramax:0` … `panoramax:9`. MapComplete writes the second photo to
// `panoramax:0`, so a reader that starts at `panoramax:1` drops it (#1028).
// A UUID that appears in two tags is returned once.
export const PANORAMAX_KEYS = ['panoramax', ...Array.from({ length: 10 }, (_, i) => `panoramax:${i}`)];

export function panoramaxUuidsFromTags(tags) {
    if (!tags) return [];
    const uuids = [];
    for (const key of PANORAMAX_KEYS) {
        const v = typeof tags[key] === 'string' ? tags[key].trim() : '';
        if (v && !uuids.includes(v)) uuids.push(v);
    }
    return uuids;
}
