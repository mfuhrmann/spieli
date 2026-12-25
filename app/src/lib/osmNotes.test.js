import assert from 'node:assert/strict';
import {
    buildNoteText, noteWebUrl, osmWebOrigin, createNote, mapCompleteAddUrl, dropLegacyNoteStorage,
    DETAILS_MAX, osmObjectUrl, REPORT_EQUIPMENT,
} from './osmNotes.js';
import { objDevices } from './objPlaygroundEquipment.js';

// --- note text -------------------------------------------------------------

{
    const text = buildNoteText({ equipment: ['slide', 'swing'], fenced: true, name: ' Schul\nhof ', details: 'hinter der Schule', lang: 'de' });
    assert.equal(text, [
        'Ein Besucher von spieli meldet hier einen Spielplatz, der in OpenStreetMap noch fehlt.',
        'Weitere Angaben: hinter der Schule',
        '',
        'Tags für die Spielplatzfläche:',
        'leisure=playground',
        // A line break in the name would split the copyable block.
        'name=Schul hof',
        '',
        // Chip order, not click order, so notes read alike.
        'Ausstattung (je ein eigener Punkt):',
        'playground=swing',
        'playground=slide',
        '',
        'Zaun (eigene Linie):',
        'barrier=fence',
        '',
        'Gesendet über spieli. #spieli',
    ].join('\n'));
}
{
    // Nothing filled in is still a useful note: "there is a playground here".
    const text = buildNoteText({ lang: 'de' });
    assert.doesNotMatch(text, /name=|playground=|barrier=|Weitere/);
    assert.match(text, /\nleisure=playground\n/);
}
{
    // Unknown region language → English; unknown equipment keys are dropped.
    const text = buildNoteText({ equipment: ['slide', 'trampoline'], lang: 'sk' });
    assert.match(text, /^A spieli visitor reports/);
    assert.match(text, /\nplayground=slide\n/);
    assert.doesNotMatch(text, /trampoline/);
    assert.equal(buildNoteText({ details: 'x'.repeat(DETAILS_MAX + 50) }).includes('x'.repeat(DETAILS_MAX + 1)), false);
}

// --- note text for a known playground (#1073) ------------------------------

{
    const text = buildNoteText({
        target: { osmType: 'W', osmId: 123 },
        equipment: ['sandpit', 'slide'], shade: 'partial', fenced: true, details: 'Wasserpumpe kaputt', lang: 'de',
    });
    assert.equal(text, [
        'Ein Besucher von spieli ergänzt diesen Spielplatz: https://www.openstreetmap.org/way/123',
        'Weitere Angaben: Wasserpumpe kaputt',
        '',
        'Vorschlag für die Spielplatzfläche:',
        // Area schema, chip order: the visitor names devices, not positions.
        'playground:slide=yes',
        'playground:sandpit=yes',
        'shade=partial',
        '',
        'Zaun (eigene Linie):',
        'barrier=fence',
        '',
        'Gesendet über spieli. #spieli',
    ].join('\n'));
}
{
    // A name only when given; no leisure=playground for a known playground.
    const named = buildNoteText({ target: { osmType: 'N', osmId: 5 }, name: 'Am Bach', lang: 'en' });
    assert.match(named, /^A spieli visitor adds to this playground: https:\/\/www\.openstreetmap\.org\/node\/5/);
    assert.match(named, /\nname=Am Bach\n/);
    assert.doesNotMatch(named, /leisure=playground/);
    // Nothing ticked: link and source only, no empty tag block.
    const bare = buildNoteText({ target: { osmType: 'R', osmId: 9 }, lang: 'de' });
    assert.doesNotMatch(bare, /Vorschlag|=yes|shade=/);
    // An unknown shade value is not passed on.
    assert.doesNotMatch(buildNoteText({ target: { osmType: 'W', osmId: 1 }, shade: 'umbrella' }), /shade=/);
}
assert.equal(osmObjectUrl({ osmType: 'W', osmId: 7 }), 'https://www.openstreetmap.org/way/7');
assert.equal(osmObjectUrl({ osmType: 'relation', osmId: 7 }), 'https://www.openstreetmap.org/relation/7');
// Every chip is a known catalogue device, so it has a name and a valid tag.
for (const k of REPORT_EQUIPMENT) assert.ok(objDevices[k], `REPORT_EQUIPMENT: ${k} not in the catalogue`);

{
    // #spieli stays (the Matrix feed of spieli notes searches for it); the
    // note no longer claims to be anonymous (#1151).
    for (const lang of ['de', 'en', 'sk']) {
        for (const target of [null, { osmType: 'W', osmId: 1 }]) {
            const text = buildNoteText({ lang, target });
            assert.match(text, /#spieli$/);
            assert.doesNotMatch(text, /OSM-Konto|OSM account/);
        }
    }
}

// --- URLs ------------------------------------------------------------------

assert.equal(osmWebOrigin('https://api.openstreetmap.org/'), 'https://www.openstreetmap.org');
assert.equal(osmWebOrigin('https://master.apis.dev.openstreetmap.org'), 'https://master.apis.dev.openstreetmap.org');
assert.equal(noteWebUrl('https://api.openstreetmap.org', 7), 'https://www.openstreetmap.org/note/7');
assert.equal(noteWebUrl('https://master.apis.dev.openstreetmap.org/', 7), 'https://master.apis.dev.openstreetmap.org/note/7');
assert.equal(mapCompleteAddUrl(50.5, 9.67, 18.6), 'https://mapcomplete.org/playgrounds.html?z=19&lat=50.500000&lon=9.670000');

// --- createNote ------------------------------------------------------------

{
    let seen;
    const fetchImpl = async (url, opts) => {
        seen = { url, opts };
        return { ok: true, json: async () => ({ properties: { id: 42, status: 'open', comments: [{ user: 'devosm2' }] } }) };
    };
    const note = await createNote({ lat: 50.123456789, lon: 9.5, text: 'hi', base: 'https://api.openstreetmap.org/', token: 'tok', fetchImpl });
    assert.deepEqual(note, { id: 42, url: 'https://www.openstreetmap.org/note/42', user: 'devosm2' });
    assert.equal(seen.url, 'https://api.openstreetmap.org/api/0.6/notes.json');
    assert.equal(seen.opts.method, 'POST');
    assert.equal(seen.opts.headers.Authorization, 'Bearer tok');
    assert.equal(seen.opts.credentials, 'omit');
    assert.equal(seen.opts.body.get('lat'), '50.123457');
    assert.equal(seen.opts.body.get('text'), 'hi');
}
{
    // Never anonymous: without a token nothing goes out at all.
    let called = false;
    await assert.rejects(
        createNote({ lat: 1, lon: 1, text: 'x', base: 'b', fetchImpl: async () => { called = true; } }),
        /access token/,
    );
    assert.equal(called, false);
}
{
    // A note filed under no user (an old server, an odd answer) still counts.
    const note = await createNote({ lat: 1, lon: 1, text: 'x', base: 'b', token: 't',
        fetchImpl: async () => ({ ok: true, json: async () => ({ properties: { id: 1 } }) }) });
    assert.equal(note.user, null);
}
await assert.rejects(
    createNote({ lat: 1, lon: 1, text: 'x', base: 'b', token: 't', fetchImpl: async () => ({ ok: false, status: 429 }) }),
    /429/,
);
await assert.rejects(
    createNote({ lat: 1, lon: 1, text: 'x', base: 'b', token: 't', fetchImpl: async () => ({ ok: true, json: async () => ({}) }) }),
    /no note id/,
);
{
    // A failing request carries its status, so the form can tell a rejected token.
    const err = await createNote({ lat: 1, lon: 1, text: 'x', base: 'b', token: 't', fetchImpl: async () => ({ ok: false, status: 401 }) }).catch(e => e);
    assert.equal(err.status, 401);
}

// --- legacy storage --------------------------------------------------------

{
    const store = () => { const m = new Map(); return { m, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, v), removeItem: k => m.delete(k) }; };
    const local = store();
    const session = store();
    local.setItem('spieli.ownNotes', '[{"id":1}]');
    local.setItem('spieli.mappingDetail', '1');
    session.setItem('spieli.notesSent', '2');
    dropLegacyNoteStorage(local, session);
    assert.equal(local.getItem('spieli.ownNotes'), null);
    assert.equal(session.getItem('spieli.notesSent'), null);
    // Only the old hint keys: nothing else of the visitor's goes.
    assert.equal(local.getItem('spieli.mappingDetail'), '1');
    const broken = { removeItem() { throw new Error('blocked'); } };
    assert.doesNotThrow(() => dropLegacyNoteStorage(broken, broken));
    assert.doesNotThrow(() => dropLegacyNoteStorage(null, null));
}

console.log('osmNotes tests passed');
