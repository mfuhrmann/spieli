// Logging in to OpenStreetMap to send a hint (#1151).
//
// OSM is phasing out anonymous notes, so a hint is sent with the visitor's
// own account: OAuth 2.0 authorisation code with PKCE, as a public client
// (no secret, which a browser could not keep), asking for `write_notes` only.
// Everything runs between this browser and the notes server; spieli has no
// server part in it.
//
// The login runs in a popup that ends on our landing page (osm-login.html,
// src/osmLogin/main.js). The popup loses `window.opener` once it has been on
// openstreetmap.org, so the landing page hands the code over through
// localStorage, and the tab that holds the form picks it up from a `storage`
// event. The landing page may also open in a fresh tab, from OSM's signup
// confirmation email, which is another reason the handover cannot rely on
// the opener.
//
// Storage:
//   localStorage   PENDING_KEY  { verifier, state, created } from Send until the
//                               code is exchanged; ignored after 15 minutes
//                  RESULT_KEY   { code, state, error } from the landing page
//                               until the form tab takes it
//   sessionStorage TOKEN_KEY    { token, user } for the rest of the tab
// All three are strictly necessary for a login the visitor asked for
// (TDDDG § 25 (2) No. 2). Every access tolerates storage being unavailable.

import { osmWebOrigin } from './osmNotes.js';

export const LOGIN_PATH = '/osm-login.html';
export const SCOPE = 'write_notes';
export const PENDING_KEY = 'spieli.osmLogin.pending';
export const RESULT_KEY = 'spieli.osmLogin.result';
export const TOKEN_KEY = 'spieli.osmLogin.token';
/** A login older than this is abandoned: its verifier is no longer used. */
export const PENDING_MAX_AGE_MS = 15 * 60 * 1000;

function local() {
    try { return globalThis.localStorage ?? null; } catch { return null; }
}

function session() {
    try { return globalThis.sessionStorage ?? null; } catch { return null; }
}

function readJson(storage, key) {
    try {
        const raw = storage?.getItem(key);
        return raw ? JSON.parse(raw) : null;
    } catch {
        return null;
    }
}

function writeJson(storage, key, value) {
    try { storage?.setItem(key, JSON.stringify(value)); return true; } catch { return false; }
}

function remove(storage, key) {
    try { storage?.removeItem(key); } catch { /* storage blocked */ }
}

const isText = v => typeof v === 'string' && v.length > 0;

// ── PKCE ────────────────────────────────────────────────────────────────────

function base64url(bytes) {
    let bin = '';
    for (const b of bytes) bin += String.fromCharCode(b);
    return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/** 32 random bytes, base64url: 43 characters, as RFC 7636 recommends. */
export function randomToken(cryptoImpl = globalThis.crypto) {
    return base64url(cryptoImpl.getRandomValues(new Uint8Array(32)));
}

/** The S256 code challenge for a verifier. */
export async function challengeFor(verifier, cryptoImpl = globalThis.crypto) {
    const digest = await cryptoImpl.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
    return base64url(new Uint8Array(digest));
}

/**
 * A fresh verifier, state and challenge. Prepared before Send, because
 * computing the challenge is asynchronous and a popup opened after an
 * `await` is blocked by stricter browsers (iOS Safari first of all).
 * Rejects where Web Crypto is unavailable (plain http to a LAN address).
 */
export async function preparePkce(cryptoImpl = globalThis.crypto) {
    const verifier = randomToken(cryptoImpl);
    const state = randomToken(cryptoImpl);
    return { verifier, state, challenge: await challengeFor(verifier, cryptoImpl) };
}

// ── URLs ────────────────────────────────────────────────────────────────────

/** Where the login runs, for a notes API origin (see osmWebOrigin). */
export function authOrigin(notesBase) {
    return osmWebOrigin(notesBase);
}

/** The redirect URI registered with the OAuth application for this origin. */
export function redirectUri(origin = globalThis.location?.origin ?? '') {
    return `${origin}${LOGIN_PATH}`;
}

export function authorizeUrl({ base, clientId, redirect, challenge, state }) {
    const params = new URLSearchParams({
        client_id: clientId,
        redirect_uri: redirect,
        response_type: 'code',
        scope: SCOPE,
        state,
        code_challenge: challenge,
        code_challenge_method: 'S256',
    });
    return `${authOrigin(base)}/oauth2/authorize?${params}`;
}

// ── the login in progress ───────────────────────────────────────────────────

export function savePending({ verifier, state }, storage = local(), now = Date.now()) {
    return writeJson(storage, PENDING_KEY, { verifier, state, created: now });
}

/** The login in progress, or null when there is none or it is too old. */
export function readPending(storage = local(), now = Date.now()) {
    const p = readJson(storage, PENDING_KEY);
    if (!p || !isText(p.verifier) || !isText(p.state) || !Number.isFinite(p.created)) return null;
    if (now - p.created > PENDING_MAX_AGE_MS || now < p.created) {
        clearPending(storage);
        return null;
    }
    return { verifier: p.verifier, state: p.state, created: p.created };
}

export function clearPending(storage = local()) {
    remove(storage, PENDING_KEY);
}

/** Written by the landing page: what OSM sent back. */
export function writeResult({ code = null, state = null, error = null }, storage = local()) {
    return writeJson(storage, RESULT_KEY, { code, state, error });
}

export function readResult(storage = local()) {
    const r = readJson(storage, RESULT_KEY);
    if (!r || !isText(r.state)) return null;
    return {
        code: isText(r.code) ? r.code : null,
        state: r.state,
        error: isText(r.error) ? r.error : null,
    };
}

/** Taking the result is also the acknowledgement the landing page waits for. */
export function clearResult(storage = local()) {
    remove(storage, RESULT_KEY);
}

// ── talking to the server ───────────────────────────────────────────────────

/**
 * Exchanges an authorisation code for an access token. No client secret: a
 * public client proves itself with the PKCE verifier. Throws on failure, with
 * the HTTP status as `err.status`.
 */
export async function exchangeCode({ base, clientId, code, verifier, redirect, fetchImpl = fetch }) {
    const res = await fetchImpl(`${authOrigin(base)}/oauth2/token`, {
        method: 'POST',
        body: new URLSearchParams({
            grant_type: 'authorization_code',
            code,
            redirect_uri: redirect,
            client_id: clientId,
            code_verifier: verifier,
        }),
        credentials: 'omit',
        referrerPolicy: 'no-referrer',
    });
    if (!res.ok) {
        const err = new Error(`OSM token endpoint answered ${res.status}`);
        err.status = res.status;
        throw err;
    }
    const data = await res.json();
    if (!isText(data?.access_token)) throw new Error('OSM token endpoint returned no access token');
    return data.access_token;
}

/** Revokes a token on the server. Never throws: logging out locally must work offline too. */
export async function revokeToken({ base, clientId, token, fetchImpl = fetch }) {
    try {
        const res = await fetchImpl(`${authOrigin(base)}/oauth2/revoke`, {
            method: 'POST',
            body: new URLSearchParams({ token, client_id: clientId }),
            credentials: 'omit',
            referrerPolicy: 'no-referrer',
        });
        return res.ok;
    } catch {
        return false;
    }
}

// ── the login in this tab ───────────────────────────────────────────────────

/** `{ token, user }` for this tab (`user` null until the first note names it), or null. */
export function readLogin(storage = session()) {
    const l = readJson(storage, TOKEN_KEY);
    if (!l || !isText(l.token)) return null;
    return { token: l.token, user: isText(l.user) ? l.user : null };
}

export function saveLogin({ token, user = null }, storage = session()) {
    return writeJson(storage, TOKEN_KEY, { token, user });
}

export function forgetLogin(storage = session()) {
    remove(storage, TOKEN_KEY);
}

// ── the landing page ────────────────────────────────────────────────────────

/**
 * What the landing page does with what OSM sent back, given the login this
 * browser is waiting for (or null):
 *   { deliver: true,  then: 'wait' }      code for our login: hand it over, wait for the form tab
 *   { deliver: true,  then: 'declined' }  the visitor said no: tell the form tab, then say so
 *   { deliver: false, then: 'elsewhere' } a code, but no login waits in this browser
 *                                         (the confirmation email opened in another one)
 *   { deliver: false, then: 'declined' }  declined, and nothing here to tell
 *   { deliver: false, then: 'invalid' }   no OAuth answer at all
 * A state that does not match is treated like no login: it belongs to an
 * abandoned or foreign attempt, and its code must not reach our form.
 */
export function landingOutcome({ code = null, state = null, error = null } = {}, pending = null) {
    if (!isText(state) || (!isText(code) && !isText(error))) return { deliver: false, then: 'invalid' };
    const ours = !!pending && pending.state === state;
    if (isText(error)) return { deliver: ours, then: 'declined' };
    return ours ? { deliver: true, then: 'wait' } : { deliver: false, then: 'elsewhere' };
}
