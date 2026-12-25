import assert from 'node:assert/strict';
import {
    challengeFor, preparePkce, randomToken, authOrigin, redirectUri, authorizeUrl,
    savePending, readPending, clearPending, writeResult, readResult, clearResult,
    exchangeCode, revokeToken, readLogin, saveLogin, forgetLogin, landingOutcome,
    PENDING_KEY, PENDING_MAX_AGE_MS, TOKEN_KEY, SCOPE,
} from './osmLogin.js';

function memStorage() {
    const m = new Map();
    return {
        m,
        getItem: k => m.get(k) ?? null,
        setItem: (k, v) => m.set(k, String(v)),
        removeItem: k => m.delete(k),
    };
}
const broken = {
    getItem() { throw new Error('blocked'); },
    setItem() { throw new Error('blocked'); },
    removeItem() { throw new Error('blocked'); },
};

// --- PKCE --------------------------------------------------------------------

// RFC 7636, appendix B.
assert.equal(
    await challengeFor('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
    'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
);
{
    const a = await preparePkce();
    const b = await preparePkce();
    // 32 bytes base64url, no padding: 43 characters from the unreserved set.
    assert.match(a.verifier, /^[A-Za-z0-9_-]{43}$/);
    assert.match(a.state, /^[A-Za-z0-9_-]{43}$/);
    assert.notEqual(a.verifier, b.verifier);
    assert.notEqual(a.verifier, a.state);
    assert.equal(a.challenge, await challengeFor(a.verifier));
    assert.match(randomToken(), /^[A-Za-z0-9_-]{43}$/);
}

// --- URLs ----------------------------------------------------------------------

// The public API is on api., the login on www.; any other server is one origin.
assert.equal(authOrigin('https://api.openstreetmap.org/'), 'https://www.openstreetmap.org');
assert.equal(authOrigin('https://master.apis.dev.openstreetmap.org'), 'https://master.apis.dev.openstreetmap.org');
assert.equal(redirectUri('https://spieli.app'), 'https://spieli.app/osm-login.html');
{
    const url = new URL(authorizeUrl({
        base: 'https://api.openstreetmap.org', clientId: 'cid', redirect: 'https://spieli.app/osm-login.html',
        challenge: 'ch', state: 'st',
    }));
    assert.equal(url.origin + url.pathname, 'https://www.openstreetmap.org/oauth2/authorize');
    assert.equal(url.searchParams.get('client_id'), 'cid');
    assert.equal(url.searchParams.get('redirect_uri'), 'https://spieli.app/osm-login.html');
    assert.equal(url.searchParams.get('response_type'), 'code');
    // Notes only: the token must not be able to edit the map.
    assert.equal(url.searchParams.get('scope'), 'write_notes');
    assert.equal(SCOPE, 'write_notes');
    assert.equal(url.searchParams.get('state'), 'st');
    assert.equal(url.searchParams.get('code_challenge'), 'ch');
    assert.equal(url.searchParams.get('code_challenge_method'), 'S256');
}

// --- pending login ---------------------------------------------------------------

{
    const s = memStorage();
    assert.equal(readPending(s), null);
    savePending({ verifier: 'v', state: 's' }, s, 1000);
    assert.deepEqual(readPending(s, 1000 + PENDING_MAX_AGE_MS), { verifier: 'v', state: 's', created: 1000 });
    // Too old: forgotten, and removed so the next reader does not see it.
    assert.equal(readPending(s, 1001 + PENDING_MAX_AGE_MS), null);
    assert.equal(s.getItem(PENDING_KEY), null);
    // From the future (clock changed): not trusted either.
    savePending({ verifier: 'v', state: 's' }, s, 5000);
    assert.equal(readPending(s, 4000), null);
    savePending({ verifier: 'v', state: 's' }, s, 1);
    clearPending(s);
    assert.equal(readPending(s, 1), null);
    // Garbage reads as no login; blocked storage never throws.
    s.setItem(PENDING_KEY, '{nope');
    assert.equal(readPending(s), null);
    s.setItem(PENDING_KEY, JSON.stringify({ verifier: 'v' }));
    assert.equal(readPending(s), null);
    assert.equal(readPending(broken), null);
    assert.equal(savePending({ verifier: 'v', state: 's' }, broken), false);
    assert.doesNotThrow(() => clearPending(broken));
    assert.equal(readPending(null), null);
}

// --- result handover ---------------------------------------------------------------

{
    const s = memStorage();
    assert.equal(readResult(s), null);
    writeResult({ code: 'c', state: 's' }, s);
    assert.deepEqual(readResult(s), { code: 'c', state: 's', error: null });
    writeResult({ state: 's', error: 'access_denied' }, s);
    assert.deepEqual(readResult(s), { code: null, state: 's', error: 'access_denied' });
    clearResult(s);
    assert.equal(readResult(s), null);
    // A result without state cannot be matched to a login, so it is none.
    writeResult({ code: 'c' }, s);
    assert.equal(readResult(s), null);
    assert.equal(readResult(broken), null);
}

// --- token exchange ---------------------------------------------------------------

{
    let seen;
    const fetchImpl = async (url, opts) => {
        seen = { url, opts };
        return { ok: true, json: async () => ({ access_token: 'tok', token_type: 'Bearer', scope: 'write_notes' }) };
    };
    const token = await exchangeCode({
        base: 'https://api.openstreetmap.org', clientId: 'cid', code: 'c', verifier: 'v',
        redirect: 'https://spieli.app/osm-login.html', fetchImpl,
    });
    assert.equal(token, 'tok');
    assert.equal(seen.url, 'https://www.openstreetmap.org/oauth2/token');
    assert.equal(seen.opts.method, 'POST');
    assert.equal(seen.opts.credentials, 'omit');
    const body = seen.opts.body;
    assert.equal(body.get('grant_type'), 'authorization_code');
    assert.equal(body.get('code'), 'c');
    assert.equal(body.get('code_verifier'), 'v');
    assert.equal(body.get('client_id'), 'cid');
    assert.equal(body.get('redirect_uri'), 'https://spieli.app/osm-login.html');
    // A public client: no secret, in the body or as a header.
    assert.equal(body.has('client_secret'), false);
    assert.equal(seen.opts.headers, undefined);
}
{
    const err = await exchangeCode({
        base: 'b', clientId: 'c', code: 'x', verifier: 'v', redirect: 'r',
        fetchImpl: async () => ({ ok: false, status: 400 }),
    }).catch(e => e);
    assert.equal(err.status, 400);
    await assert.rejects(exchangeCode({
        base: 'b', clientId: 'c', code: 'x', verifier: 'v', redirect: 'r',
        fetchImpl: async () => ({ ok: true, json: async () => ({}) }),
    }), /no access token/);
}

// --- revoke ------------------------------------------------------------------------

{
    let seen;
    const ok = await revokeToken({
        base: 'https://master.apis.dev.openstreetmap.org', clientId: 'cid', token: 'tok',
        fetchImpl: async (url, opts) => { seen = { url, opts }; return { ok: true }; },
    });
    assert.equal(ok, true);
    assert.equal(seen.url, 'https://master.apis.dev.openstreetmap.org/oauth2/revoke');
    assert.equal(seen.opts.body.get('token'), 'tok');
    assert.equal(seen.opts.body.get('client_id'), 'cid');
    // Offline: false, never a throw, so the local logout still happens.
    assert.equal(await revokeToken({ base: 'b', clientId: 'c', token: 't', fetchImpl: async () => { throw new Error('offline'); } }), false);
}

// --- login in this tab -------------------------------------------------------------

{
    const s = memStorage();
    assert.equal(readLogin(s), null);
    saveLogin({ token: 'tok' }, s);
    assert.deepEqual(readLogin(s), { token: 'tok', user: null });
    saveLogin({ token: 'tok', user: 'devosm2' }, s);
    assert.deepEqual(readLogin(s), { token: 'tok', user: 'devosm2' });
    forgetLogin(s);
    assert.equal(readLogin(s), null);
    s.setItem(TOKEN_KEY, JSON.stringify({ user: 'x' }));
    assert.equal(readLogin(s), null);
    assert.equal(readLogin(broken), null);
    assert.doesNotThrow(() => forgetLogin(broken));
}


// --- landing page --------------------------------------------------------------------
{
    const pending = { verifier: 'v', state: 's', created: 1 };
    assert.deepEqual(landingOutcome({ code: 'c', state: 's' }, pending), { deliver: true, then: 'wait' });
    assert.deepEqual(landingOutcome({ error: 'access_denied', state: 's' }, pending), { deliver: true, then: 'declined' });
    // The confirmation email opened in another browser: no login waits there.
    assert.deepEqual(landingOutcome({ code: 'c', state: 's' }, null), { deliver: false, then: 'elsewhere' });
    // An answer to some other attempt never reaches the form.
    assert.deepEqual(landingOutcome({ code: 'c', state: 'other' }, pending), { deliver: false, then: 'elsewhere' });
    assert.deepEqual(landingOutcome({ error: 'access_denied', state: 'other' }, pending), { deliver: false, then: 'declined' });
    assert.deepEqual(landingOutcome({}, pending), { deliver: false, then: 'invalid' });
    assert.deepEqual(landingOutcome({ code: 'c' }, pending), { deliver: false, then: 'invalid' });
}

console.log('osmLogin tests passed');
