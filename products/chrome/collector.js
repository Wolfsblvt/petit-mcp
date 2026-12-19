importScripts("read-planet-card.js", "read-market.js");

const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const nativeHost = "com.wolfsblvt.petit_planet";
const alarmName = "read-planet-card";
const pending = new Map();
let queued = Promise.resolve();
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

async function readTab(page, reader, args, retry, findLogin) {
    const tab = await chrome.tabs.create({url: page, active: false});
    let handedOver = tab.active;
    const activated = ({tabId}) => {
        if (tabId === tab.id) handedOver = true;
    };
    chrome.tabs.onActivated.addListener(activated);
    try {
        for (let attempt = 0; attempt < 30; attempt++) {
            const current = await chrome.tabs.get(tab.id);
            if (handedOver || current.active) return {status: "browser_in_use"};
            if (isPage(current.url, page)) {
                if (current.status === "complete") {
                    const [injection] = await chrome.scripting.executeScript({
                        target: {tabId: tab.id}, func: reader, args
                    });
                    if (handedOver || (await chrome.tabs.get(tab.id)).active) return {status: "browser_in_use"};
                    const result = injection?.result;
                    if (result && !retry.includes(result.status)) return result;
                }
            } else if (current.status === "complete") {
                return {status: "browser_unavailable"};
            }
            await new Promise(resolve => setTimeout(resolve, 750));
        }
        const current = await chrome.tabs.get(tab.id);
        if (handedOver || current.active) return {status: "browser_in_use"};
        if (!findLogin || !isPage(current.url, page)) return {status: "no_complete_observation"};
        const [check] = await chrome.scripting.executeScript({
            target: {tabId: tab.id},
            func: () => [...document.querySelectorAll("button, a")].some(element =>
                element.getClientRects().length && element.textContent.trim() === "Log In")
        });
        return {status: handedOver ? "browser_in_use" : check?.result ? "sign_in_required" : "no_complete_observation"};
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
        result = await readTab(page, reader, args, retry, findLogin);
    } catch {
        result = {status: "browser_unavailable"};
    }
    return (await chrome.runtime.sendNativeMessage(nativeHost, {operation, result}))?.status ?? "browser_unavailable";
}

async function collect(source) {
    const settings = await chrome.runtime.sendNativeMessage(nativeHost, {operation: "role"});
    if (settings?.status !== "ready") return settings?.status ?? "browser_unavailable";
    const statuses = [];
    if (source !== "market") {
        const cardStatus = await observe("record", cardPage, readDisplayedCard,
            [settings.role], ["no_card", "no_region"], true);
        statuses.push(cardStatus);
        if (source !== "planet_card" && settings.check_in) {
            if (cardStatus === "refreshed") {
                const {page, info, event} = settings.check_in;
                statuses.push(await observe("record_check_in", page, readCheckIn, [page, info, event]));
            } else if (source === "web_check_in") {
                const status = cardStatus === "regular_chrome_sign_in_required" ? "sign_in_required" : cardStatus;
                const result = {status: ["sign_in_required", "browser_in_use", "different_planet"].includes(status)
                    ? status : "no_complete_observation"};
                await chrome.runtime.sendNativeMessage(nativeHost, {operation: "record_check_in", result});
            }
        }
    }
    if ((source === "all" || source === "market") && settings.market && !statuses.includes("browser_in_use")) {
        const {page, api} = settings.market;
        statuses.push(await observe("record_market", page, readStarmigo, [page, api]));
    }
    return statuses.find(status => status !== "refreshed") ?? "refreshed";
}

function refresh(source = "all") {
    if (pending.has(source)) return pending.get(source);
    const task = queued.then(() => collect(source)).catch(() => "browser_unavailable").then(async status => {
        const badge = status === "refreshed" ? "" : status === "regular_chrome_sign_in_required" ? "Sign" : "!";
        await chrome.action.setBadgeText({text: badge});
        await chrome.action.setTitle({title: badge ? "Dear Little Planet · " + status.replaceAll("_", " ") : "Read game data"});
    }).finally(() => { pending.delete(source); });
    queued = task.catch(() => {});
    pending.set(source, task);
    return task;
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
