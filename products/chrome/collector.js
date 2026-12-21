importScripts("read-planet-card.js", "read-market.js");

const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const nativeHost = "com.wolfsblvt.petit_planet";
const alarmName = "read-planet-card";
const injectionWaitMs = 6500;
// The game record sometimes renders its account selection well after page load.
const cardTabWaitMs = 60000;
const cardInjectionWaitMs = 15000;
// Home and both boards can each take six seconds. The boards run together.
const marketTabWaitMs = 45000;
const marketInjectionWaitMs = 15000;
const incompleteReads = new Set(["no_complete_observation", "page_load_timed_out", "reader_timed_out",
    "card_not_displayed", "card_region_unavailable"]);
const pending = new Map();
let refreshPort;

function isPage(value, expected) {
    try {
        const url = new URL(value);
        const page = new URL(expected);
        return url.origin === page.origin && url.pathname === page.pathname;
    } catch {
        return false;
    }
}

async function injectBefore(deadline, request, waitMs = injectionWaitMs) {
    let timer;
    try {
        return await Promise.race([
            chrome.scripting.executeScript(request),
            new Promise(resolve => {
                timer = setTimeout(() => resolve([]), Math.min(waitMs, Math.max(0, deadline - Date.now())));
            })
        ]);
    } finally {
        clearTimeout(timer);
    }
}

const retainedCardKey = "retainedCard";
let cardQueue = Promise.resolve();
const relinquishingCards = new Set();

function completeCard(result, role) {
    return result?.status === "ok" && result.reading?.role?.uid === role.uid
        && result.reading.role.server === role.server && result.reading.facts?.profile
        && result.reading.facts?.omnidex;
}

async function readCardDocument(tab, role, checkIn, deadline) {
    try {
        const readerDeadline = Math.min(deadline, Date.now() + cardInjectionWaitMs + (checkIn ? 6500 : 0));
        if (Date.now() >= readerDeadline) return {status: "reader_timed_out"};
        const [injection] = await injectBefore(readerDeadline, {
            target: {tabId: tab.id}, func: readDisplayedCard, args: [role, true, checkIn, readerDeadline]
        }, cardInjectionWaitMs + (checkIn ? 6500 : 0));
        if (!injection || Date.now() >= readerDeadline) return {status: "reader_timed_out"};
        if (!isPage((await chrome.tabs.get(tab.id)).url, cardPage)) return {status: "card_changed"};
        const result = injection.result;
        if (result?.status === "ok" && (result.reading?.role?.uid !== role.uid
            || result.reading?.role?.server !== role.server)) return {status: "different_planet"};
        return result ?? {status: "no_complete_observation"};
    } catch {
        return {status: "browser_unavailable"};
    }
}

async function hasLoginControl(tabId, deadline) {
    if (Date.now() >= deadline) return false;
    const [check] = await injectBefore(deadline, {
        target: {tabId},
        func: () => [...document.querySelectorAll("button, a")].some(element =>
            element.getClientRects().length && element.textContent.trim() === "Log In")
    });
    return !!check?.result && isPage((await chrome.tabs.get(tabId)).url, cardPage);
}

async function waitForCard(tab, role, checkIn, deadline, ownedActivations) {
    let last = {status: "page_load_timed_out"};
    try {
        while (Date.now() < deadline) {
            const current = await chrome.tabs.get(tab.id);
            if (ownedActivations && (current.active || ownedActivations.has(tab.id))) return {status: "browser_in_use"};
            if (!isPage(current.url, cardPage)) {
                if (current.status === "complete") return {status: "browser_unavailable"};
            } else if (!current.discarded && current.status === "complete") {
                last = await readCardDocument(current, role, checkIn, deadline);
                if (ownedActivations && ((await chrome.tabs.get(tab.id)).active || ownedActivations.has(tab.id))) {
                    return {status: "browser_in_use"};
                }
                if (!["no_card", "no_region"].includes(last.status)) return last;
                if (last.status === "no_card" && deadline - Date.now() <= 1500) {
                    const signedOut = await hasLoginControl(tab.id, deadline);
                    if (ownedActivations && ((await chrome.tabs.get(tab.id)).active || ownedActivations.has(tab.id))) {
                        return {status: "browser_in_use"};
                    }
                    if (signedOut) return {status: "sign_in_required"};
                }
            }
            await new Promise(resolve => setTimeout(resolve, 750));
        }
        const current = await chrome.tabs.get(tab.id);
        if (ownedActivations && (current.active || ownedActivations.has(tab.id))) return {status: "browser_in_use"};
        // An unloaded document cannot answer. Do not retry its reload during
        // the same scheduled pass merely because it has not loaded yet.
        if (current.discarded) return {status: "browser_unavailable"};
    } catch {
        return {status: "browser_unavailable"};
    }
    if (last.status === "no_card") return {status: "card_not_displayed"};
    if (last.status === "no_region") return {status: "card_region_unavailable"};
    return last;
}

async function relinquishCard(id) {
    const marker = await chrome.storage.session.get(retainedCardKey);
    if (marker.retainedCard === id) await chrome.storage.session.remove(retainedCardKey);
}

async function recoverDiscardedCard(tab, role, checkIn, deadline, activations) {
    let route = "retained_card";
    try {
        // A takeover from before this visit may still be removing its marker.
        // Latch that observation before awaiting a potentially stale readback.
        if (relinquishingCards.has(tab.id)) return {result: {status: "browser_in_use"}, route};
        const {retainedCard} = await chrome.storage.session.get(retainedCardKey);
        const current = await chrome.tabs.get(tab.id);
        if (retainedCard !== tab.id || current.active || activations.has(tab.id) || relinquishingCards.has(tab.id)) {
            await relinquishCard(tab.id);
            return {result: {status: "browser_in_use"}, route};
        }
        if (!isPage(current.url, cardPage) || (current.pendingUrl && !isPage(current.pendingUrl, cardPage))) {
            return {result: {status: "browser_unavailable"}, route};
        }
        if (Date.now() >= deadline) return {result: {status: "reader_timed_out"}, route};
        // A tab ID recorded in extension session storage establishes custody
        // only in this browser session. Never reload an unknown restored tab.
        if (current.discarded) {
            route = "reload_card";
            await chrome.tabs.reload(current.id);
        }
        let result = await waitForCard(current, role, checkIn, deadline, activations);
        if (result.status === "browser_in_use" || activations.has(tab.id)) {
            await relinquishCard(tab.id);
            result = {status: "browser_in_use"};
        }
        return {result, route};
    } catch {
        if (activations.has(tab.id)) {
            await relinquishCard(tab.id);
            return {result: {status: "browser_in_use"}, route};
        }
        return {result: {status: "browser_unavailable"}, route};
    }
}

async function readExistingCards(tabs, retainedCard, role, checkIn, deadline) {
    const unresolved = new Map(tabs.filter(tab => !tab.discarded).map(tab => [tab.id, {
        route: tab.id === retainedCard ? "retained_card" : "existing_card",
        result: {status: "page_load_timed_out"}
    }]));
    let incomplete, denied, mismatch;
    while (unresolved.size && Date.now() < deadline) {
        for (const [id, candidate] of unresolved) {
            if (Date.now() >= deadline) break;
            let current;
            try { current = await chrome.tabs.get(id); } catch { /* The candidate closed. */ }
            if (!current || !isPage(current.url, cardPage) || current.discarded) {
                candidate.result = {status: "browser_unavailable"};
            } else if (current.status !== "complete") {
                continue;
            } else {
                candidate.result = await readCardDocument(current, role, checkIn, deadline);
                if (completeCard(candidate.result, role)) return candidate;
                if (candidate.result.status === "no_card" && deadline - Date.now() <= 1500) {
                    try {
                        if (await hasLoginControl(current.id, deadline)) candidate.result = {status: "sign_in_required"};
                    } catch { /* A closed or changing page cannot establish sign-out. */ }
                }
                if (["no_card", "no_region"].includes(candidate.result.status)) continue;
            }
            unresolved.delete(id);
            if (candidate.result.status === "sign_in_required") denied ??= candidate;
            else if (candidate.result.status === "different_planet") mismatch ??= candidate;
            else incomplete ??= candidate;
        }
        if (unresolved.size && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 750));
    }
    // A settled denial or wrong selection cannot describe a different Card
    // whose rendering/read is still unresolved at the shared deadline.
    for (const candidate of unresolved.values()) {
        const status = candidate.result.status;
        candidate.result = {status: status === "no_card" ? "card_not_displayed"
            : status === "no_region" ? "card_region_unavailable" : "page_load_timed_out"};
        incomplete ??= candidate;
    }
    return incomplete ?? denied ?? mismatch;
}

async function collectCard(role, checkIn, activations) {
    const deadline = Date.now() + cardTabWaitMs;
    const {retainedCard} = await chrome.storage.session.get(retainedCardKey);
    const tabs = (await chrome.tabs.query({url: cardPage + "*"})).filter(tab => isPage(tab.url, cardPage));
    let retained = tabs.find(tab => tab.id === retainedCard);
    // A worker wake retains the tab identity. Browser restart clears session storage;
    // a restored official document is discovered just like any other existing Card.
    if (!retained && retainedCard !== undefined) await chrome.storage.session.remove(retainedCardKey);
    const candidates = retained ? [retained, ...tabs.filter(tab => tab.id !== retained.id)] : tabs;
    const existing = await readExistingCards(candidates, retainedCard, role, checkIn, deadline);
    if (existing && existing.result.status !== "different_planet") return existing;
    if (retained?.discarded) return recoverDiscardedCard(retained, role, checkIn, deadline, activations);
    if (retained && existing) return existing;
    // All loaded Cards identify another planet. Opening more copies of the
    // provider page cannot establish the player's intended selection, and can
    // accumulate after browser restarts. Wait for a matching official Card.
    if (Date.now() >= deadline) return {result: {status: "reader_timed_out"}, route: "existing_card"};
    if (existing && retainedCard === undefined) return existing;
    retained = await chrome.tabs.create({url: cardPage, active: false});
    if (retained.active || activations.has(retained.id)) return {result: {status: "browser_in_use"}, route: "opened_card"};
    await chrome.storage.session.set({
        [retainedCardKey]: retained.id,
        lastCardRead: {route: "opened_card", outcome: "reading", observedAt: new Date().toISOString()}
    });
    // Unknown discarded tabs are left alone. Later reads use this live
    // collector document, or reload it if Chrome discards it while still owned.
    let result = await waitForCard(retained, role, checkIn, deadline, activations);
    if (result.status === "browser_in_use" || activations.has(retained.id)) {
        await relinquishCard(retained.id);
        result = {status: "browser_in_use"};
    }
    return {result, route: "opened_card"};
}

async function saveReadOutcome(key, route, outcome) {
    const evidence = {route, outcome, observedAt: new Date().toISOString()};
    console.info(key, evidence);
    try {
        await chrome.storage.session.set({[key]: evidence});
    } catch {
        // The native journal already owns the observation. Diagnostic storage
        // failure must not suppress a separately observed check-in status.
        console.info("collector_diagnostic_unavailable");
    }
}

async function recordCard(settings, withCheckIn) {
    let result, route;
    const activations = new Set();
    const activated = ({tabId}) => activations.add(tabId);
    chrome.tabs.onActivated.addListener(activated);
    try {
        ({result, route} = await collectCard(settings.role, withCheckIn ? settings.check_in : null, activations));
    } catch {
        result = {status: "browser_unavailable"};
        route = "card_unavailable";
    } finally {
        chrome.tabs.onActivated.removeListener(activated);
    }
    const {checkIn, ...card} = result;
    const cardStatus = (await chrome.runtime.sendNativeMessage(nativeHost, {
        operation: "record", result: card
    }))?.status ?? "browser_unavailable";
    await saveReadOutcome("lastCardRead", route, cardStatus);
    if (!withCheckIn) return cardStatus;
    const eventResult = cardStatus === "refreshed" && completeCard(card, settings.role)
        ? checkIn ?? {status: "no_complete_observation"} : {status: "planet_card_unverified"};
    const eventStatus = (await chrome.runtime.sendNativeMessage(nativeHost, {
        operation: "record_check_in", result: eventResult
    }))?.status ?? "browser_unavailable";
    await saveReadOutcome("lastCheckInRead", route, eventStatus);
    return cardStatus === "refreshed" ? eventStatus : cardStatus;
}

function readCard(settings, withCheckIn) {
    // Serialize only the two Card consumers: a simultaneous requested Card and
    // check-in must not create concurrent retained tabs. Market is independent.
    const task = cardQueue.then(() => recordCard(settings, withCheckIn));
    cardQueue = task.catch(() => {});
    return task;
}

async function readTab(page, reader, args) {
    const tab = await chrome.tabs.create({url: page, active: false});
    const loadWait = marketTabWaitMs;
    const readerWait = marketInjectionWaitMs;
    const deadline = Date.now() + loadWait;
    let handedOver = tab.active;
    const activated = ({tabId}) => {
        if (tabId === tab.id) handedOver = true;
    };
    chrome.tabs.onActivated.addListener(activated);
    try {
        while (Date.now() < deadline) {
            const current = await chrome.tabs.get(tab.id);
            if (handedOver || current.active) return {status: "browser_in_use"};
            if (isPage(current.url, page)) {
                if (current.status === "complete") {
                    const [injection] = await injectBefore(deadline, {
                        target: {tabId: tab.id}, func: reader, args
                    }, readerWait);
                    if (handedOver || (await chrome.tabs.get(tab.id)).active) return {status: "browser_in_use"};
                    if (!injection) return {status: "reader_timed_out"};
                    const result = injection?.result;
                    if (result) return result;
                }
            } else if (current.status === "complete") {
                return {status: "browser_unavailable"};
            }
            await new Promise(resolve => setTimeout(resolve, 750));
        }
        const current = await chrome.tabs.get(tab.id);
        if (handedOver || current.active) return {status: "browser_in_use"};
        return {status: "page_load_timed_out"};
    } finally {
        try {
            const current = await chrome.tabs.get(tab.id);
            if (!handedOver && !current.active) await chrome.tabs.remove(tab.id);
        } catch {
            // Chrome already closed the tab or it is no longer reachable.
        }
        chrome.tabs.onActivated.removeListener(activated);
    }
}

async function observe(operation, page, reader, args) {
    let result;
    try {
        result = await readTab(page, reader, args);
    } catch {
        result = {status: "browser_unavailable"};
    }
    return (await chrome.runtime.sendNativeMessage(nativeHost, {operation, result}))?.status ?? "browser_unavailable";
}

async function collect(source, settings) {
    settings ??= await chrome.runtime.sendNativeMessage(nativeHost, {operation: "role"});
    if (settings?.status !== "ready") return settings?.status ?? "browser_unavailable";
    if (source === "all") {
        // Avoid competing background page loads on the scheduled pass. Source-specific requests remain independent.
        const sources = settings.market ? ["market"] : [];
        sources.push(settings.check_in ? "web_check_in" : "planet_card");
        const statuses = [];
        for (const name of sources) statuses.push(await readSource(name, settings));
        // Retry incomplete observations once, using the retained Card document when available.
        for (let index = 0; index < sources.length; index++) {
            if (incompleteReads.has(statuses[index])) {
                statuses[index] = await readSource(sources[index], settings);
            }
        }
        return statuses.find(status => status !== "refreshed") ?? "refreshed";
    }
    if (source === "planet_card") {
        return readCard(settings, false);
    }
    if (source === "market" && settings.market) {
        const {page, api} = settings.market;
        return observe("record_market", page, readStarmigo, [page, api]);
    }
    if (source === "web_check_in" && settings.check_in) {
        return readCard(settings, true);
    }
    return "browser_unavailable";
}

function readSource(source, settings) {
    if (pending.has(source)) return pending.get(source);
    const task = collect(source, settings).catch(() => "browser_unavailable").finally(() => { pending.delete(source); });
    pending.set(source, task);
    return task;
}

async function refresh(source = "all") {
    const status = await readSource(source);
    const badge = status === "refreshed" ? "" : status === "regular_chrome_sign_in_required" ? "Sign" : "!";
    await chrome.action.setBadgeText({text: badge});
    await chrome.action.setTitle({title: badge ? "Dear Little Planet · " + status.replaceAll("_", " ") : "Read game data"});
}

function connectRefresh() {
    if (refreshPort) return;
    const port = chrome.runtime.connectNative(nativeHost);
    refreshPort = port;
    port.onMessage.addListener(({source}) => {
        if (["planet_card", "web_check_in", "market"].includes(source)) return refresh(source);
    });
    port.onDisconnect.addListener(() => {
        // Read lastError to retire Chrome's diagnostic. Retry at the next ordinary wake.
        void chrome.runtime.lastError;
        if (refreshPort === port) refreshPort = null;
    });
    port.postMessage({operation: "listen"});
}

async function schedule() {
    connectRefresh();
    if (!await chrome.alarms.get(alarmName)) {
        await chrome.alarms.create(alarmName, {periodInMinutes: 15});
    }
}

chrome.tabs.onActivated.addListener(async ({tabId}) => {
    relinquishingCards.add(tabId);
    try {
        await relinquishCard(tabId);
    } finally {
        relinquishingCards.delete(tabId);
    }
});
chrome.runtime.onInstalled.addListener(schedule);
chrome.runtime.onStartup.addListener(schedule);
chrome.alarms.onAlarm.addListener(alarm => {
    if (alarm.name !== alarmName) return;
    connectRefresh();
    return refresh();
});
chrome.action.onClicked.addListener(() => {
    connectRefresh();
    return refresh();
});
schedule();
