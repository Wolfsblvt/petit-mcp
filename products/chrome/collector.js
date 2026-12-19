importScripts("read-planet-card.js");

const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const nativeHost = "com.wolfsblvt.petit_planet";
const alarmName = "read-planet-card";
let collecting;

function isCardPage(value) {
    try {
        const url = new URL(value);
        return url.origin + url.pathname === cardPage;
    } catch {
        return false;
    }
}

async function readCard(role) {
    const tab = await chrome.tabs.create({url: cardPage, active: false});
    let handedOver = tab.active;
    const activated = ({tabId}) => {
        if (tabId === tab.id) handedOver = true;
    };
    chrome.tabs.onActivated.addListener(activated);
    try {
        for (let attempt = 0; attempt < 30; attempt++) {
            const current = await chrome.tabs.get(tab.id);
            if (handedOver || current.active) return {status: "browser_in_use"};
            if (isCardPage(current.url)) {
                const [injection] = await chrome.scripting.executeScript({
                    target: {tabId: tab.id},
                    func: readDisplayedCard,
                    args: [role]
                });
                if (handedOver) return {status: "browser_in_use"};
                const result = injection?.result;
                if (result && !["no_card", "no_region"].includes(result.status)) return result;
            } else if (current.status === "complete") {
                return {status: "browser_unavailable"};
            }
            await new Promise(resolve => setTimeout(resolve, 750));
        }
        const current = await chrome.tabs.get(tab.id);
        if (handedOver || current.active || !isCardPage(current.url)) return {status: "browser_unavailable"};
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

async function collect() {
    const settings = await chrome.runtime.sendNativeMessage(nativeHost, {operation: "role"});
    if (settings?.status !== "ready") return settings?.status ?? "browser_unavailable";
    let result;
    try {
        result = await readCard(settings.role);
    } catch {
        result = {status: "browser_unavailable"};
    }
    const receipt = await chrome.runtime.sendNativeMessage(nativeHost, {operation: "record", result});
    return receipt?.status ?? "browser_unavailable";
}

function refresh() {
    if (collecting) return collecting;
    collecting = collect().catch(() => "browser_unavailable").then(async status => {
        const badge = status === "refreshed" ? "" : status === "regular_chrome_sign_in_required" ? "Sign" : "!";
        await chrome.action.setBadgeText({text: badge});
        await chrome.action.setTitle({title: badge ? "Planet Card · " + status.replaceAll("_", " ") : "Read the Planet Card"});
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
