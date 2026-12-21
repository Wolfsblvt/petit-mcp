importScripts("read-planet-card.js", "read-market.js");

const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const nativeHost = "com.wolfsblvt.petit_planet";
const alarmName = "read-planet-card";
const tabWaitMs = 24000;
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

async function readOpenCard(page, role) {
    // Reuse only one already-loaded official Card. It belongs to the player, so never activate, navigate or close it.
    try {
        const tabs = await chrome.tabs.query({url: page + "*"});
        const cards = tabs.filter(tab => tab.status === "complete" && isPage(tab.url, page));
        if (cards.length !== 1) return null;
        const tab = cards[0];
        const [injection] = await injectBefore(Date.now() + cardInjectionWaitMs, {
            target: {tabId: tab.id}, func: readDisplayedCard, args: [role, true]
        }, cardInjectionWaitMs);
        const result = injection?.result;
        if (result?.status !== "ok" || !result.reading?.facts?.profile || !result.reading?.facts?.omnidex) return null;
        return isPage((await chrome.tabs.get(tab.id)).url, page) ? result : null;
    } catch {
        // A tab may have closed or changed since discovery. Fall back to an owned visit.
        return null;
    }
}

async function readTab(page, reader, args, retry, findLogin) {
    const tab = await chrome.tabs.create({url: page, active: false});
    let loadWait = tabWaitMs;
    let readerWait = injectionWaitMs;
    if (page === cardPage) {
        loadWait = cardTabWaitMs;
        readerWait = cardInjectionWaitMs;
    } else if (reader === readStarmigo) {
        loadWait = marketTabWaitMs;
        readerWait = marketInjectionWaitMs;
    }
    const deadline = Date.now() + loadWait;
    let lastRetryStatus;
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
                    if (result && !retry.includes(result.status)) return result;
                    lastRetryStatus = result?.status;
                }
            } else if (current.status === "complete") {
                return {status: "browser_unavailable"};
            }
            await new Promise(resolve => setTimeout(resolve, 750));
        }
        const current = await chrome.tabs.get(tab.id);
        if (handedOver || current.active) return {status: "browser_in_use"};
        if (!findLogin || !isPage(current.url, page)) return {status: "page_load_timed_out"};
        const [check] = await injectBefore(Date.now() + injectionWaitMs, {
            target: {tabId: tab.id},
            func: () => [...document.querySelectorAll("button, a")].some(element =>
                element.getClientRects().length && element.textContent.trim() === "Log In")
        });
        if (handedOver) return {status: "browser_in_use"};
        if (check?.result) return {status: "sign_in_required"};
        if (lastRetryStatus === "no_card") return {status: "card_not_displayed"};
        if (lastRetryStatus === "no_region") return {status: "card_region_unavailable"};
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

async function readCheckIn(page, info, event) {
    const expected = new URL(page);
    if (location.origin !== expected.origin || location.pathname !== expected.pathname
        || new URLSearchParams(location.hash.split("?")[1]).get("act_id") !== event) {
        return {status: "no_complete_observation"};
    }
    const url = new URL(info);
    url.search = new URLSearchParams({act_id: event, lang: "en-us"});
    const response = await fetch(url.href, {
        method: "GET", credentials: "include", cache: "no-store", redirect: "error",
        headers: {"x-rpc-signgame": "hyg"}, signal: AbortSignal.timeout(6000)
    });
    if (response.status === 401) return {status: "sign_in_required"};
    if (!response.ok) return {status: "no_complete_observation"};
    const envelope = await response.json();
    if (envelope.retcode === -100) return {status: "sign_in_required"};
    const data = envelope.data;
    if (envelope.retcode !== 0 || typeof data?.is_sign !== "boolean"
        || !Number.isSafeInteger(data.total_sign_day) || data.total_sign_day < 0) {
        return {status: "no_complete_observation"};
    }
    return {status: "ok", checked_in: data.is_sign, days_claimed: data.total_sign_day};
}

async function observe(operation, page, reader, args, retry = [], findLogin = false) {
    let result;
    try {
        if (operation === "record") result = await readOpenCard(page, args[0]);
        result ??= await readTab(page, reader, args, retry, findLogin);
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
        // A transient incomplete read gets one fresh page after the other sources have had their turn.
        for (let index = 0; index < sources.length; index++) {
            if (incompleteReads.has(statuses[index])) {
                statuses[index] = await readSource(sources[index], settings);
            }
        }
        return statuses.find(status => status !== "refreshed") ?? "refreshed";
    }
    if (source === "planet_card") {
        return observe("record", cardPage, readDisplayedCard,
            [settings.role], ["no_card", "no_region"], true);
    }
    if (source === "market" && settings.market) {
        const {page, api} = settings.market;
        return observe("record_market", page, readStarmigo, [page, api]);
    }
    if (source === "web_check_in" && settings.check_in) {
        const cardStatus = await readSource("planet_card", settings);
        if (cardStatus !== "refreshed") {
            await chrome.runtime.sendNativeMessage(nativeHost, {
                operation: "record_check_in", result: {status: "planet_card_unverified"}
            });
            return cardStatus;
        }
        const {page, info, event} = settings.check_in;
        return observe("record_check_in", page, readCheckIn, [page, info, event]);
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
