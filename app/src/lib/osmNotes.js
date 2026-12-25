// Hints about playgrounds: one that is not in OpenStreetMap yet (#1000), or
// what is at one spieli knows (#1073).
//
// A hint becomes an OSM note: a public pin on openstreetmap.org that local
// mappers review. It is sent with the visitor's own OSM account (#1151; the
// login is in lib/osmLogin.js), because OSM is phasing out anonymous notes.
// spieli stores nothing server-side; the browser posts the note itself, and
// only when the visitor presses Send.
//
// The note is read by mappers, not by the visitor, so its text is written in
// the region's language (`regionLang`) rather than the UI's, and names the
// OSM tags so a mapper can act on it without guessing.

/**
 * Equipment the form offers as chips, keyed by their `playground=*` value:
 * the most common devices in Fulda's data (#1073). Shared by "missing
 * playground" and "what is at this playground"; anything else goes into the
 * free text.
 */
export const REPORT_EQUIPMENT = [
    'swing', 'basketswing', 'slide', 'sandpit', 'seesaw', 'springy', 'climbingframe',
    'climbingwall', 'roundabout', 'balancebeam', 'horizontal_bar', 'playhouse', 'zipwire', 'water',
];

/** Shade values the hint form offers. */
export const REPORT_SHADE = ['yes', 'partial'];

// Mapper-facing note text. Not UI strings: they never render in spieli, and
// they must follow the region, not the visitor, so they live here rather than
// in locales/. Unknown region languages fall back to English.
const NOTE_TEXT = {
    de: {
        intro: 'Ein Besucher von spieli meldet hier einen Spielplatz, der in OpenStreetMap noch fehlt.',
        details: 'Weitere Angaben',
        areaTags: 'Tags für die Spielplatzfläche',
        equipmentTags: 'Ausstattung (je ein eigener Punkt)',
        fenceTags: 'Zaun (eigene Linie)',
        source: 'Gesendet über spieli. #spieli',
        hintIntro: 'Ein Besucher von spieli ergänzt diesen Spielplatz:',
        hintAreaTags: 'Vorschlag für die Spielplatzfläche',
    },
    en: {
        intro: 'A spieli visitor reports a playground here that is missing from OpenStreetMap.',
        details: 'More details',
        areaTags: 'Tags for the playground area',
        equipmentTags: 'Equipment (one point each)',
        fenceTags: 'Fence (its own way)',
        source: 'Sent via spieli. #spieli',
        hintIntro: 'A spieli visitor adds to this playground:',
        hintAreaTags: 'Suggested tags for the playground area',
    },
};

/** Free-text cap. OSM accepts far more; a hint does not need it. */
export const DETAILS_MAX = 500;
export const NAME_MAX = 100;

/**
 * Builds the note text a mapper will read.
 *
 * Without `target` it reports a missing playground: `leisure=playground` and
 * each device as its own point. With `target` (a playground spieli already
 * knows, #1073) it links the OSM object and suggests area tags
 * (`playground:<device>=yes`, `shade=*`): the visitor names devices, not
 * positions.
 * @param {{ equipment?: string[], fenced?: boolean, shade?: string|null, name?: string,
 *           details?: string, lang?: string, target?: { osmType: string, osmId: number|string }|null }} report
 */
export function buildNoteText({
    equipment = [], fenced = false, shade = null, name = '', details = '', lang = 'en', target = null,
} = {}) {
    const t = NOTE_TEXT[lang] ?? NOTE_TEXT.en;
    // Tags go one per line, in key=value form, so a mapper can select a block
    // and paste it straight into an editor's text view (iD, JOSM).
    const lines = [target ? `${t.hintIntro} ${osmObjectUrl(target)}` : t.intro];
    const cleanDetails = details.trim().slice(0, DETAILS_MAX);
    if (cleanDetails) lines.push(`${t.details}: ${cleanDetails}`);
    // A name is a single tag value; a line break in it would split the block.
    const cleanName = name.replace(/\s+/g, ' ').trim().slice(0, NAME_MAX);
    const known = REPORT_EQUIPMENT.filter(k => equipment.includes(k));
    if (target) {
        const area = [
            ...(cleanName ? [`name=${cleanName}`] : []),
            ...known.map(k => `playground:${k}=yes`),
            ...(REPORT_SHADE.includes(shade) ? [`shade=${shade}`] : []),
        ];
        if (area.length) lines.push('', `${t.hintAreaTags}:`, ...area);
    } else {
        lines.push('', `${t.areaTags}:`, 'leisure=playground');
        if (cleanName) lines.push(`name=${cleanName}`);
        if (known.length) lines.push('', `${t.equipmentTags}:`, ...known.map(k => `playground=${k}`));
    }
    if (fenced) lines.push('', `${t.fenceTags}:`, 'barrier=fence');
    lines.push('', t.source);
    return lines.join('\n');
}

/** openstreetmap.org page of a node, way or relation. */
export function osmObjectUrl({ osmType, osmId }) {
    const type = { N: 'node', W: 'way', R: 'relation' }[osmType] ?? osmType;
    return `https://www.openstreetmap.org/${type}/${osmId}`;
}

function trimBase(base) {
    return String(base || '').replace(/\/+$/, '');
}

/**
 * The website origin that belongs to a notes API origin: where notes are
 * shown and where the OAuth login runs. The production API lives on its own
 * host; every other server (the dev sandbox, a self-hosted one) serves both
 * from one origin. docker-entrypoint.sh applies the same rule for the CSP.
 */
export function osmWebOrigin(base) {
    return trimBase(base).replace('://api.openstreetmap.org', '://www.openstreetmap.org');
}

/** The page a visitor can open to follow their note. */
export function noteWebUrl(base, id) {
    return `${osmWebOrigin(base)}/note/${id}`;
}

/**
 * Creates a note with the visitor's access token. Resolves to
 * `{ id, url, user }` (`user`: the OSM display name the note is filed under,
 * or null); throws on failure, with the HTTP status as `err.status`.
 * @param {{ lat: number, lon: number, text: string, base: string, token: string, fetchImpl?: typeof fetch }} args
 */
export async function createNote({ lat, lon, text, base, token, fetchImpl = fetch }) {
    // Never anonymous (#1151), even where the server would still accept it.
    if (!token) throw new Error('createNote needs an access token');
    const body = new URLSearchParams({
        lat: lat.toFixed(6),
        lon: lon.toFixed(6),
        text,
    });
    const res = await fetchImpl(`${trimBase(base)}/api/0.6/notes.json`, {
        method: 'POST',
        body,
        headers: { Authorization: `Bearer ${token}` },
        // The token says who sends it; OSM's own cookies in this browser must
        // not, and the page the visitor was looking at is nobody's business.
        credentials: 'omit',
        referrerPolicy: 'no-referrer',
    });
    if (!res.ok) {
        const err = new Error(`OSM notes API answered ${res.status}`);
        err.status = res.status;
        throw err;
    }
    const data = await res.json();
    const id = data?.properties?.id;
    if (!Number.isInteger(id)) throw new Error('OSM notes API returned no note id');
    const user = data?.properties?.comments?.[0]?.user;
    return { id, url: noteWebUrl(base, id), user: typeof user === 'string' && user ? user : null };
}

/** MapComplete's playground theme, opened at a spot, for visitors who map themselves. */
export function mapCompleteAddUrl(lat, lon, zoom = 19) {
    return `https://mapcomplete.org/playgrounds.html?z=${Math.round(zoom)}&lat=${lat.toFixed(6)}&lon=${lon.toFixed(6)}`;
}

/**
 * Deletes what earlier versions kept in the browser: the opt-in list of sent
 * hints (`spieli.ownNotes`) and the per-session count (`spieli.notesSent`).
 * Both went with #1151; nothing of the old feature may stay behind.
 */
export function dropLegacyNoteStorage(local = storageOrNull('localStorage'), session = storageOrNull('sessionStorage')) {
    try { local?.removeItem('spieli.ownNotes'); } catch { /* storage blocked */ }
    try { session?.removeItem('spieli.notesSent'); } catch { /* storage blocked */ }
}

function storageOrNull(kind) {
    try { return globalThis[kind] ?? null; } catch { return null; }
}
