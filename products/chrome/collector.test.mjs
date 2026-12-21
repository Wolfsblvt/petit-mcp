import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import test from "node:test";
import {runInNewContext} from "node:vm";

const source = await readFile(new URL("collector.js", import.meta.url), "utf8");
const marketReader = await readFile(new URL("read-market.js", import.meta.url), "utf8");
const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const role = {uid: "42", server: "fixture"};
const checkIn = {
    page: "https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=fixture&biz=planet",
    info: "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info",
    event: "fixture"
};
const market = {
    page: "https://act.hoyoverse.com/starmigo",
    api: "https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market"
};

async function fixture({allowRole = true, adopt = false, includeCheckIn = false, includeMarket = false,
                        cardStatus = "refreshed", cardStatuses = [], cardDelay = 0, cardReadyAfter = 0, stallCard = false,
                        waitForBothBoards = false, marketLatencyMs = 0, openCards = [], requested = []} = {}) {
    const calls = [];
    const actions = {};
    const tabs = new Map();
    openCards.forEach((card, index) => tabs.set(index + 1, {id: index + 1, active: true, url: cardPage,
        status: "complete", readStatus: card}));
    const activated = new Set();
    let nextTab = 7;
    let elapsed = 0;
    let boardRequests = 0;
    let releaseBoards;
    const bothBoards = new Promise(resolve => { releaseBoards = resolve; });
    let sandbox;
    const event = name => ({
        addListener(callback) { actions[name] = callback; },
        removeListener() { delete actions[name]; }
    });
    const chrome = {
        tabs: {
            onActivated: {
                addListener(callback) { activated.add(callback); },
                removeListener(callback) { activated.delete(callback); }
            },
            async query(options) {
                assert.equal(options.url, cardPage + "*");
                return [...tabs.values()].filter(tab => tab.url === cardPage);
            },
            async create(options) {
                calls.push(["open", options.url, options.active]);
                const tab = {id: nextTab++, active: false, url: options.url, status: "complete"};
                tabs.set(tab.id, tab);
                return tab;
            },
            async get(id) { return tabs.get(id); },
            async remove(id) { calls.push(["close", id]); tabs.delete(id); }
        },
        scripting: {
            async executeScript(options) {
                const tab = tabs.get(options.target.tabId);
                const openedPage = tab.url;
                if (openedPage === checkIn.page || openedPage === market.page) {
                    sandbox.location = new URL(openedPage);
                    return [{result: await options.func(...options.args)}];
                }
                if (!options.args) return [{result: false}];
                if (tab.readStatus) {
                    calls.push(["read_existing", tab.id, options.args[0].uid, options.args[1]]);
                    return [{result: {status: tab.readStatus, reading: {role, facts: {profile: {}, omnidex: {}}}}}];
                }
                calls.push(["read", options.target.tabId, options.args[0].uid]);
                if (elapsed < cardReadyAfter) return [{result: {status: "no_card"}}];
                if (adopt) {
                    tab.active = true;
                    for (const listener of activated) listener({tabId: tab.id});
                }
                if (stallCard) await new Promise(() => {});
                if (cardDelay) await new Promise(resolve => setTimeout(resolve, cardDelay));
                return [{result: {status: "ok", reading: {role}}}];
            }
        },
        alarms: {
            async get() { return null; },
            async create(name, options) { calls.push(["schedule", name, options.periodInMinutes]); },
            onAlarm: event("alarm")
        },
        action: {
            onClicked: event("clicked"),
            async setBadgeText() {},
            async setTitle() {}
        },
        runtime: {
            onInstalled: event("installed"),
            onStartup: event("startup"),
            connectNative(host) {
                assert.equal(host, "com.wolfsblvt.petit_planet");
                return {onMessage: event("nativeMessage"), onDisconnect: event("nativeDisconnect"),
                    postMessage(message) { assert.equal(message.operation, "listen"); }};
            },
            async sendNativeMessage(host, message) {
                assert.equal(host, "com.wolfsblvt.petit_planet");
                if (message.operation === "record_check_in" || message.operation === "record_market") {
                    calls.push([message.operation, {...message.result}]);
                } else {
                    calls.push([message.operation, message.result?.status]);
                }
                if (message.operation === "role") {
                    if (!allowRole) return {status: "browser_unavailable"};
                    return {status: "ready", role, check_in: includeCheckIn ? checkIn : null,
                            market: includeMarket ? market : null};
                }
                return {status: message.operation === "record" ? cardStatuses.shift() ?? cardStatus : "refreshed"};
            }
        }
    };
    sandbox = {
        chrome, URL, URLSearchParams, AbortSignal, clearTimeout, importScripts() {}, readDisplayedCard() {},
        Date: cardReadyAfter ? {now: () => elapsed} : Date,
        setTimeout(callback, ms) {
            if (cardReadyAfter && ms === 750) {
                elapsed += ms;
                return setTimeout(callback, 0);
            }
            if (marketLatencyMs) return setTimeout(callback, ms / 10);
            return setTimeout(callback, stallCard || waitForBothBoards ? Math.min(ms, 20) : ms);
        },
        async fetch(url, options) {
            calls.push(["fetch", url, options.method, options.redirect]);
            if (marketLatencyMs && url.startsWith(market.api)) {
                await new Promise(resolve => setTimeout(resolve, marketLatencyMs / 10));
            }
            if (url === market.api + "/shop/home") {
                return {ok: true, async json() {
                    return {retcode: 0, data: {crops: [{item_id: 1, name: "Wheat", price: 0, owner: "omit"}]}};
                }};
            }
            if (url.startsWith(market.api)) {
                if (waitForBothBoards) {
                    if (++boardRequests === 2) releaseBoards();
                    await bothBoards;
                } else if (!marketLatencyMs && url.includes("type=Crop")) throw new Error("Missing crop board");
                return {ok: true, async json() {
                    return {retcode: 0, data: {entries: []}};
                }};
            }
            return {ok: true, async json() {
                return {retcode: 0, data: {is_sign: false, total_sign_day: 0, raw: "outside contract"}};
            }};
        }
    };
    runInNewContext(marketReader, sandbox);
    runInNewContext(source, sandbox);
    if (requested.length) {
        await Promise.all(requested.map(source => actions.nativeMessage({source})));
    } else {
        await actions.clicked();
    }
    return calls;
}

test("the configured Card is read in an inactive tab and sent to the local host", async () => {
    const calls = await fixture();
    assert.deepEqual(calls, [
        ["role", undefined], ["schedule", "read-planet-card", 15], ["open", cardPage, false],
        ["read", 7, "42"], ["close", 7], ["record", "ok"]
    ]);
});

test("one already-open selected Card is read without taking custody of its tab", async () => {
    const calls = await fixture({openCards: ["ok"], requested: ["planet_card"]});
    assert.deepEqual(calls.filter(([operation]) => ["open", "close", "read_existing"].includes(operation)),
        [["read_existing", 1, "42", true]]);
    assert.deepEqual(calls.at(-1), ["record", "ok"]);
});

test("a mismatched or ambiguous open Card falls back to an owned visit", async () => {
    for (const openCards of [["different_planet"], ["ok", "ok"]]) {
        const calls = await fixture({openCards, requested: ["planet_card"]});
        assert.deepEqual(calls.filter(([operation]) => operation === "close"), [["close", 7]]);
        assert.deepEqual(calls.at(-1), ["record", "ok"]);
        assert.equal(calls.filter(([operation]) => operation === "read_existing").length, openCards.length === 1 ? 1 : 0);
    }
});

test("the socket request refreshes only the requested source and shares simultaneous requests", async () => {
    const calls = await fixture({includeCheckIn: true, includeMarket: true, requested: ["other", "market", "market"]});
    assert.deepEqual(calls.filter(call => call[0] === "open"), [["open", market.page, false]]);
    assert.equal(calls.filter(call => call[0] === "record_market").length, 1);
});

test("a slow Card cannot delay an independently requested market reading", async () => {
    const calls = await fixture({includeMarket: true, cardDelay: 40, requested: ["planet_card", "market"]});
    const records = calls.filter(([operation]) => operation === "record" || operation === "record_market");
    assert.deepEqual(records.map(([operation]) => operation), ["record_market", "record"]);
});

test("a stalled Card injection records a failure and closes its inactive tab", async () => {
    const calls = await fixture({stallCard: true, requested: ["planet_card"]});
    assert.deepEqual(calls.slice(-2), [["close", 7], ["record", "reader_timed_out"]]);
});

test("the Card and dependent check-in succeed when the planet takes 45 seconds to appear", async () => {
    const calls = await fixture({cardReadyAfter: 45000, includeCheckIn: true});
    assert.ok(calls.some(([operation, status]) => operation === "record" && status === "ok"));
    assert.equal(calls.find(([operation]) => operation === "record_check_in")[1].status, "ok");
});

test("a loaded page without a displayed Card is distinguished from a stalled reader", async () => {
    const calls = await fixture({cardReadyAfter: 120000, requested: ["planet_card"]});
    assert.deepEqual(calls.slice(-2), [["close", 7], ["record", "card_not_displayed"]]);
});

test("Starmigo keeps the home quote and the available board when the other board fails", async () => {
    const calls = await fixture({includeMarket: true, cardStatus: "different_planet"});
    const marketFetches = calls.filter(call => call[0] === "fetch");
    assert.equal(marketFetches.length, 3);
    assert.ok(marketFetches.every(([, url, method, redirects]) =>
        url.startsWith(market.api) && method === "GET" && redirects === "error"));
    const [, result] = calls.find(call => call[0] === "record_market");
    assert.equal(result.status, "ok");
    assert.equal(result.shop.crops[0].price, 0);
    assert.equal(result.shop.crops[0].owner, undefined);
    assert.equal(result.crop_list, undefined);
    assert.equal(result.seed_list.entries.length, 0);
});

test("Starmigo starts both independent boards before either response is available", async () => {
    const calls = await fixture({includeMarket: true, waitForBothBoards: true, requested: ["market"]});
    const [, result] = calls.find(([operation]) => operation === "record_market");
    assert.equal(result.status, "ok");
    assert.equal(result.crop_list.entries.length, 0);
    assert.equal(result.seed_list.entries.length, 0);
});

test("Starmigo retains its readings when individually timely requests exceed the old combined timeout", async () => {
    const calls = await fixture({includeMarket: true, marketLatencyMs: 4000, requested: ["market"]});
    const [, result] = calls.find(([operation]) => operation === "record_market");
    assert.equal(result.status, "ok");
    assert.ok(result.shop);
    assert.ok(result.crop_list);
    assert.ok(result.seed_list);
});

test("the verified Card gates a check-in status read and only the reward fields leave the page", async () => {
    const calls = await fixture({includeCheckIn: true});
    assert.deepEqual(calls.slice(-4), [
        ["open", checkIn.page, false],
        ["fetch", checkIn.info + "?act_id=fixture&lang=en-us", "GET", "error"],
        ["close", 8],
        ["record_check_in", {status: "ok", checked_in: false, days_claimed: 0}]
    ]);
    const differentPlanet = await fixture({includeCheckIn: true, cardStatus: "different_planet"});
    assert.equal(differentPlanet.some(call => call[1] === checkIn.page), false);
    assert.deepEqual(differentPlanet.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
    const signedOut = await fixture({includeCheckIn: true, cardStatus: "regular_chrome_sign_in_required",
                                     requested: ["web_check_in"]});
    assert.deepEqual(signedOut.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
});

test("an automatic pass reads market first, then retries an incomplete Card once", async () => {
    const calls = await fixture({includeMarket: true, includeCheckIn: true,
        cardStatuses: ["card_not_displayed", "refreshed"]});
    assert.deepEqual(calls.filter(([operation]) => operation === "open").map(([, page]) => page),
        [market.page, cardPage, cardPage, checkIn.page]);
    assert.equal(calls.findLast(([operation]) => operation === "record_check_in")[1].status, "ok");
});

test("a scheduled pass does not repeat a sign-in failure", async () => {
    const calls = await fixture({includeMarket: true, includeCheckIn: true,
        cardStatus: "regular_chrome_sign_in_required"});
    assert.deepEqual(calls.filter(([operation]) => operation === "open").map(([, page]) => page),
        [market.page, cardPage]);
});

test("a scheduled pass stops after one incomplete retry", async () => {
    const calls = await fixture({includeCheckIn: true, cardStatus: "no_complete_observation"});
    assert.deepEqual(calls.filter(([operation]) => operation === "open").map(([, page]) => page),
        [cardPage, cardPage]);
    assert.deepEqual(calls.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
});

test("an unavailable host opens no tab and a player taking over keeps their tab", async () => {
    assert.equal((await fixture({allowRole: false})).some(call => call[0] === "open"), false);
    const adopted = await fixture({adopt: true});
    assert.equal(adopted.some(call => call[0] === "close"), false);
    assert.deepEqual(adopted.at(-1), ["record", "browser_in_use"]);
});
