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

function completeCard(result, role) {
    return result?.status === "ok" && result.reading?.role?.uid === role.uid
        && result.reading.role.server === role.server && result.reading.facts?.profile
        && result.reading.facts?.omnidex;
}

async function readCardDocument(tab, role, checkIn, deadline) {
    try {
        const [injection] = await injectBefore(deadline, {
            target: {tabId: tab.id}, func: readDisplayedCard, args: [role, true, checkIn]
        }, cardInjectionWaitMs + (checkIn ? 6500 : 0));
        if (!injection) return {status: "reader_timed_out"};
        if (!isPage((await chrome.tabs.get(tab.id)).url, cardPage)) return {status: "card_changed"};
        const result = injection.result;
        if (result?.status === "ok" && (result.reading?.role?.uid !== role.uid
            || result.reading?.role?.server !== role.server)) return {status: "different_planet"};
        return result ?? {status: "no_complete_observation"};
    } catch {
        return {status: "browser_unavailable"};
    }
}

async function waitForCard(tab, role, checkIn, deadline, owned = false) {
    let last = {status: "page_load_timed_out"};
    try {
        while (Date.now() < deadline) {
            const current = await chrome.tabs.get(tab.id);
            if (owned && current.active) return {status: "browser_in_use"};
            if (!isPage(current.url, cardPage)) {
                if (current.status === "complete") return {status: "browser_unavailable"};
            } else if (current.status === "complete") {
                last = await readCardDocument(current, role, checkIn, deadline);
                if (owned && (await chrome.tabs.get(tab.id)).active) return {status: "browser_in_use"};
                if (!["no_card", "no_region"].includes(last.status)) return last;
            }
            await new Promise(resolve => setTimeout(resolve, 750));
        }
        // A visible login control is evidence of sign-out; blank/loading pages and
        // failed requests are not. Never navigate the page to try to recover.
        const current = await chrome.tabs.get(tab.id);
        if (current.status === "complete" && isPage(current.url, cardPage) && last.status === "no_card") {
            const [check] = await injectBefore(Date.now() + injectionWaitMs, {
                target: {tabId: tab.id},
                func: () => [...document.querySelectorAll("button, a")].some(element =>
                    element.getClientRects().length && element.textContent.trim() === "Log In")
            });
            if (check?.result && isPage((await chrome.tabs.get(tab.id)).url, cardPage)) {
                return {status: "sign_in_required"};
            }
        }
    } catch {
        return {status: "browser_unavailable"};
    }
    if (last.status === "no_card") return {status: "card_not_displayed"};
    if (last.status === "no_region") return {status: "card_region_unavailable"};
    return last;
}

async function collectCard(role, checkIn) {
    const deadline = Date.now() + cardTabWaitMs;
    const {retainedCard} = await chrome.storage.session.get(retainedCardKey);
    const tabs = (await chrome.tabs.query({url: cardPage + "*"})).filter(tab => isPage(tab.url, cardPage));
    let retained = tabs.find(tab => tab.id === retainedCard);
    // A worker wake retains the tab identity. Browser restart clears session storage;
    // a restored official document is discovered just like any other existing Card.
    if (!retained && retainedCard !== undefined) await chrome.storage.session.remove(retainedCardKey);
    let last;
    let denied;
    let incomplete;
    const candidates = retained ? [retained, ...tabs.filter(tab => tab.id !== retained.id)] : tabs;
    for (const tab of candidates) {
        if (tab.status !== "complete" || Date.now() >= deadline) continue;
        const result = await readCardDocument(tab, role, checkIn, deadline);
        const route = tab.id === retainedCard ? "retained_card" : "existing_card";
        if (completeCard(result, role)) return {result, route};
        if (result.status === "sign_in_required") denied = {result, route};
        if (result.status !== "different_planet" && result.status !== "sign_in_required") {
            incomplete ??= {tab, result, route};
        }
        if (tab.id === retainedCard) last = result;
    }
    if (denied) return denied;
    if (retained) {
        const result = last && !["no_card", "no_region"].includes(last.status)
            ? last : await waitForCard(retained, role, checkIn, deadline);
        return {result, route: "retained_card"};
    }
    // A restored/loading page can become readable without launching another SDK.
    const loading = tabs.find(tab => tab.status !== "complete");
    if (loading) return {result: await waitForCard(loading, role, checkIn, deadline), route: "existing_card"};
    // A transient failure in an existing document is not a reason to start
    // another provider SDK. Retry the same loaded context instead.
    if (incomplete) {
        const {tab, result, route} = incomplete;
        return {result: ["no_card", "no_region"].includes(result.status)
            ? await waitForCard(tab, role, checkIn, deadline) : result, route};
    }
    // All loaded Cards identify another planet. Opening more copies of the
    // provider page cannot establish the player's intended selection, and can
    // accumulate after browser restarts. Wait for a matching official Card.
    if (Date.now() >= deadline) return {result: {status: "reader_timed_out"}, route: "existing_card"};
    if (tabs.length && retainedCard === undefined) {
        return {result: {status: "different_planet"}, route: "existing_card"};
    }
    retained = await chrome.tabs.create({url: cardPage, active: false});
    await chrome.storage.session.set({
        [retainedCardKey]: retained.id,
        lastCardRead: {route: "opened_card", outcome: "reading", observedAt: new Date().toISOString()}
    });
    // No Card tab is navigated or closed by the collector, including after a
    // failed read or player adoption. Later reads can use the same live document.
    return {result: await waitForCard(retained, role, checkIn, deadline, true), route: "opened_card"};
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
    try {
        ({result, route} = await collectCard(settings.role, withCheckIn ? settings.check_in : null));
    } catch {
        result = {status: "browser_unavailable"};
        route = "card_unavailable";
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
    const {retainedCard} = await chrome.storage.session.get(retainedCardKey);
    if (retainedCard === tabId) await chrome.storage.session.remove(retainedCardKey);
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
