// Panoramax — helper functions for street-level photos.
//
// Two halves, delivered differently:
//
//   * Thumbnails and photos (thumb.jpg, sd.jpg) go through this instance
//     (/ext/panoramax/, #863). The endpoint answers 308 to a per-instance derivative host
//     (api.panoramax.xyz -> panoramax.openstreetmap.fr); nginx follows that
//     redirect server-side, so the browser never learns the derivative host.
//     `make dev` has no nginx and uses the public API directly.
//   * The viewer is an <iframe> on the provider's origin. Serving a whole
//     interactive third-party application from this origin would grant it
//     same-origin privileges here — access to this site's storage, and a
//     document able to script the embedding page's origin. It is gated behind
//     an explicit click instead (#852), and api.panoramax.xyz is named in
//     frame-src and on the privacy page.
//
// These helpers exist so the hosts appear once rather than in every component
// that renders a photo.

import { panoramaxImageBase } from './config.js';

const PANORAMAX = 'https://api.panoramax.xyz';

// Thumbnail URL for a Panoramax photo UUID.
export function panoramaxThumbUrl(uuid) {
    return `${panoramaxImageBase}/api/pictures/${uuid}/thumb.jpg`;
}

// The picture itself, at the size Panoramax serves for screens (2048 px on
// the long side). Same endpoint and redirect as the thumbnail (#1098).
export function panoramaxPhotoUrl(uuid) {
    return `${panoramaxImageBase}/api/pictures/${uuid}/sd.jpg`;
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
