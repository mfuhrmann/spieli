import assert from 'node:assert/strict';
import { panoramaxUuidsFromTags, isPanoramaShape, panoramaxPhotoUrl } from './panoramax.js';

// Order: panoramax, then panoramax:0 to panoramax:9.
// Galgengraben, way 143374809 (#1028): panoramax:0 is a 360° photo.
assert.deepEqual(
  panoramaxUuidsFromTags({ 'panoramax:1': 'c', panoramax: 'a', 'panoramax:0': 'b', 'panoramax:9': 'd' }),
  ['a', 'b', 'c', 'd'],
);

// panoramax:0 without a plain panoramax tag.
assert.deepEqual(panoramaxUuidsFromTags({ 'panoramax:0': 'b' }), ['b']);

// A UUID in two tags comes back once.
assert.deepEqual(
  panoramaxUuidsFromTags({ panoramax: 'a', 'panoramax:0': 'a', 'panoramax:1': 'b' }),
  ['a', 'b'],
);

// Empty values, other keys and panoramax:10 are ignored.
assert.deepEqual(panoramaxUuidsFromTags({ panoramax: ' ', 'panoramax:10': 'x', image: 'y' }), []);

// Missing tags.
assert.deepEqual(panoramaxUuidsFromTags(null), []);
assert.deepEqual(panoramaxUuidsFromTags(undefined), []);

// 360° photos are 2:1 (measured: Galgengraben's are 2048x1024, field_of_view
// 360); phone photos are not (2048x2720 portrait, 2048x1536 landscape).
assert.equal(isPanoramaShape(2048, 1024), true);
assert.equal(isPanoramaShape(2049, 1024), true);
assert.equal(isPanoramaShape(2048, 2720), false);
assert.equal(isPanoramaShape(2048, 1536), false);
assert.equal(isPanoramaShape(1, 1), false);
assert.equal(isPanoramaShape(0, 0), false);
assert.equal(panoramaxPhotoUrl('u'), 'https://api.panoramax.xyz/api/pictures/u/sd.jpg');

console.log('panoramax tests passed.');
