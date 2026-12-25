// The landing page of the OSM login (#1151): OSM redirects here with
// ?code=…&state=… (or ?error=…) after the visitor logged in to send a hint.
//
// It hands the answer to the spieli tab that holds the form, through
// localStorage (lib/osmLogin.js explains why not through window.opener), and
// then tells the visitor where they are. The form tab acknowledges by taking
// the result out of storage. This page opens either in the login popup,
// which it then closes, or in a fresh tab from OSM's signup confirmation
// email, which a script cannot close, so it says where to go instead.
import { waitLocale, _ } from 'svelte-i18n';
import { get } from 'svelte/store';
import '@fontsource-variable/nunito';
import '../styles/app.css';
import './osm-login.css';
import { setupI18n } from '../lib/i18n.js';
import { landingOutcome, readPending, readResult, writeResult, RESULT_KEY } from '../lib/osmLogin.js';

// How long the form tab gets to take the result. Its storage listener runs
// within milliseconds; a frozen background tab on a phone may not run at all,
// and picks the result up when the visitor returns to it.
const ACK_WAIT_MS = 2500;

const $ = id => document.getElementById(id);

function show(key, { link = false } = {}) {
    const t = get(_);
    $('title').textContent = t('osmLogin.title');
    $('message').textContent = t(`osmLogin.${key}`);
    $('open-spieli').textContent = t('osmLogin.openSpieli');
    $('action').hidden = !link;
}

function waitForAck() {
    return new Promise((resolve) => {
        const done = (acked) => {
            clearInterval(poll);
            clearTimeout(timer);
            window.removeEventListener('storage', onStorage);
            resolve(acked);
        };
        const onStorage = (e) => { if (e.key === RESULT_KEY && e.newValue === null) done(true); };
        window.addEventListener('storage', onStorage);
        const poll = setInterval(() => { if (!readResult()) done(true); }, 150);
        const timer = setTimeout(() => done(!readResult()), ACK_WAIT_MS);
    });
}

async function main() {
    await setupI18n();
    await waitLocale();

    const params = new URLSearchParams(location.search);
    const answer = { code: params.get('code'), state: params.get('state'), error: params.get('error') };
    // The code must not stay in the address bar or the history.
    history.replaceState(null, '', location.pathname);

    const { deliver, then } = landingOutcome(answer, readPending());
    if (!deliver) {
        show(then, { link: then === 'elsewhere' });
        return;
    }

    show('working');
    writeResult(answer);

    const acked = await waitForAck();
    // Only a window a script opened can be closed by one: the popup goes, the
    // tab from the confirmation email stays and says where to go.
    if (acked) window.close();
    if (then === 'declined') show('declined');
    else if (acked) show('back');
    else show('noTab', { link: true });
}

main();
