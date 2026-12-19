importScripts("read-planet-card.js", "read-market.js");

const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const nativeHost = "com.wolfsblvt.petit_planet";
const alarmName = "read-planet-card";
let collecting;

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

async function collect() {
    const settings = await chrome.runtime.sendNativeMessage(nativeHost, {operation: "role"});
    if (settings?.status !== "ready") return settings?.status ?? "browser_unavailable";
    let result;
    try {
        result = await readTab(cardPage, readDisplayedCard, [settings.role], ["no_card", "no_region"], true);
    } catch {
        result = {status: "browser_unavailable"};
    }
    const receipt = await chrome.runtime.sendNativeMessage(nativeHost, {operation: "record", result});
    const statuses = [receipt?.status];
    if (receipt?.status === "refreshed" && settings.check_in) {
        const {page, info, event} = settings.check_in;
        let checkIn;
        try {
            checkIn = await readTab(page, readCheckIn, [page, info, event], [], false);
        } catch {
            checkIn = {status: "browser_unavailable"};
        }
        const checkInReceipt = await chrome.runtime.sendNativeMessage(nativeHost,
            {operation: "record_check_in", result: checkIn});
        statuses.push(checkInReceipt?.status);
    }
    if (settings.market && !statuses.includes("browser_in_use")) {
        const {page, api} = settings.market;
        let market;
        try {
            market = await readTab(page, readStarmigo, [page, api], [], false);
        } catch {
            market = {status: "browser_unavailable"};
        }
        const marketReceipt = await chrome.runtime.sendNativeMessage(nativeHost,
            {operation: "record_market", result: market});
        statuses.push(marketReceipt?.status);
    }
    return statuses.map(status => status ?? "browser_unavailable").find(status => status !== "refreshed") ?? "refreshed";
}

function refresh() {
    if (collecting) return collecting;
    collecting = collect().catch(() => "browser_unavailable").then(async status => {
        const badge = status === "refreshed" ? "" : status === "regular_chrome_sign_in_required" ? "Sign" : "!";
        await chrome.action.setBadgeText({text: badge});
        await chrome.action.setTitle({title: badge ? "Dear Little Planet · " + status.replaceAll("_", " ") : "Read game data"});
    }).finally(() => { collecting = null; });
    return collecting;
}

async function schedule() {
    if (!await chrome.alarms.get(alarmName)) {
        await chrome.alarms.create(alarmName, {periodInMinutes: 15});
    }
}

chrome.runtime.onInstalled.addListener(schedule);
chrome.runtime.onStartup.addListener(schedule);
chrome.alarms.onAlarm.addListener(alarm => { if (alarm.name === alarmName) return refresh(); });
chrome.action.onClicked.addListener(refresh);
schedule();
