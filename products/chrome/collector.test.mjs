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
                        cardStatus = "refreshed", requested = []} = {}) {
    const calls = [];
    const actions = {};
    let active = false;
    let openedPage;
    let sandbox;
    const event = name => ({
        addListener(callback) { actions[name] = callback; },
        removeListener() { delete actions[name]; }
    });
    const chrome = {
        tabs: {
            onActivated: event("activated"),
            async create(options) {
                calls.push(["open", options.url, options.active]);
                openedPage = options.url;
                return {id: 7, active: false};
            },
            async get() { return {id: 7, active, url: openedPage, status: "complete"}; },
            async remove(id) { calls.push(["close", id]); }
        },
        scripting: {
            async executeScript(options) {
                if (openedPage === checkIn.page || openedPage === market.page) {
                    sandbox.location = new URL(openedPage);
                    return [{result: await options.func(...options.args)}];
                }
                calls.push(["read", options.target.tabId, options.args[0].uid]);
                if (adopt) {
                    active = true;
                    actions.activated({tabId: 7});
                }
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
                return {status: message.operation === "record" ? cardStatus : "refreshed"};
            }
        }
    };
    sandbox = {
        chrome, URL, URLSearchParams, AbortSignal, setTimeout, importScripts() {}, readDisplayedCard() {},
        async fetch(url, options) {
            calls.push(["fetch", url, options.method, options.redirect]);
            if (url === market.api + "/shop/home") {
                return {ok: true, async json() {
                    return {retcode: 0, data: {crops: [{item_id: 1, name: "Wheat", price: 0, owner: "omit"}]}};
                }};
            }
            if (url.startsWith(market.api)) {
                if (url.includes("type=Crop")) throw new Error("Missing crop board");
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

test("the socket request refreshes only the requested source and shares simultaneous requests", async () => {
    const calls = await fixture({includeCheckIn: true, includeMarket: true, requested: ["other", "market", "market"]});
    assert.deepEqual(calls.filter(call => call[0] === "open"), [["open", market.page, false]]);
    assert.equal(calls.filter(call => call[0] === "record_market").length, 1);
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

test("the verified Card gates a check-in status read and only the reward fields leave the page", async () => {
    const calls = await fixture({includeCheckIn: true});
    assert.deepEqual(calls.slice(-4), [
        ["open", checkIn.page, false],
        ["fetch", checkIn.info + "?act_id=fixture&lang=en-us", "GET", "error"],
        ["close", 7],
        ["record_check_in", {status: "ok", checked_in: false, days_claimed: 0}]
    ]);
    const differentPlanet = await fixture({includeCheckIn: true, cardStatus: "different_planet"});
    assert.equal(differentPlanet.some(call => call[1] === checkIn.page), false);
    assert.deepEqual(differentPlanet.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
    const signedOut = await fixture({includeCheckIn: true, cardStatus: "regular_chrome_sign_in_required",
                                     requested: ["web_check_in"]});
    assert.deepEqual(signedOut.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
});

test("an unavailable host opens no tab and a player taking over keeps their tab", async () => {
    assert.equal((await fixture({allowRole: false})).some(call => call[0] === "open"), false);
    const adopted = await fixture({adopt: true});
    assert.equal(adopted.some(call => call[0] === "close"), false);
    assert.deepEqual(adopted.at(-1), ["record", "browser_in_use"]);
});
