import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import {join} from "node:path";
import test from "node:test";
import {runInNewContext} from "node:vm";

const source = await readFile(new URL("collector.js", import.meta.url), "utf8");
const marketReader = await readFile(new URL("read-market.js", import.meta.url), "utf8");
const staged = process.env.PETIT_STAGED_CHROME;
const stagedReader = staged && await readFile(join(staged, "read-planet-card.js"), "utf8");
const stagedCollector = staged && await readFile(join(staged, "collector.js"), "utf8");
const stagedMarket = staged && await readFile(join(staged, "read-market.js"), "utf8");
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
                        cardStatus, cardStatuses = [], cardDelay = 0, cardReadyAfter = 0, stallCard = false,
                        waitForBothBoards = false, marketLatencyMs = 0, openCards = [], requested = [],
                        cycles = 1, suspend = false, closeBetween = false, restart = false, login = false,
                        laterCards = [], discardAt = [], restartAt = [], discardOnRestart = false,
                        reloadFails = false, reloadStaysDiscarded = false, adoptBeforeReload = false,
                        adoptAt, retainedStatusAfterFirst, candidateReadyAfter = 0, spendOnRead = 0,
                        adoptBeforeCycle = false, actualCard = false, actualStatus = "ok"} = {}) {
    const calls = [];
    const actions = {};
    const tabs = new Map();
    function addCard(card, index) {
        const discarded = card === "discarded";
        tabs.set(index + 1, {id: index + 1, active: !discarded, url: cardPage,
            status: discarded ? "unloaded" : card === "loading_card" ? "loading" : "complete",
            discarded, readStatus: card});
    }
    openCards.forEach(addCard);
    const activated = new Set();
    const storage = {};
    let nextTab = 7;
    let elapsed = 0;
    let boardRequests = 0;
    let releaseBoards;
    const bothBoards = new Promise(resolve => { releaseBoards = resolve; });
    let sandbox;
    let adopted = false;
    let releaseRemoval;
    const budgets = [];
    function switchAway(tab) {
        if (adopted) return;
        adopted = true;
        tab.active = true;
        for (const listener of activated) listener({tabId: tab.id});
        tab.active = false;
    }
    const event = name => ({
        addListener(callback) { actions[name] = callback; },
        removeListener() { delete actions[name]; }
    });
    const chrome = {
        storage: {session: {
            async get(key) { return {[key]: storage[key]}; },
            async set(values) {
                Object.assign(storage, values);
                if (adoptAt === "storage" && values.retainedCard !== undefined) switchAway(tabs.get(values.retainedCard));
            },
            async remove(key) {
                if (adoptBeforeCycle && key === "retainedCard" && !releaseRemoval) {
                    await new Promise(resolve => { releaseRemoval = resolve; });
                }
                delete storage[key];
            }
        }},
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
                if (adoptAt === "creation" && tab.url === cardPage) switchAway(tab);
                return tab;
            },
            async get(id) {
                const tab = tabs.get(id);
                if (adoptBeforeCycle && tab?.discarded && releaseRemoval) {
                    releaseRemoval();
                    // Complete the asynchronous handover while the tab read is
                    // in flight, after the caller has fetched the old marker.
                    await new Promise(resolve => setTimeout(resolve, 0));
                }
                if (tab?.readStatus === "loading_card" && elapsed >= candidateReadyAfter) {
                    tab.status = "complete";
                    tab.readStatus = "ok";
                }
                if (adoptBeforeReload && tab?.discarded && id === storage.retainedCard) {
                    // The player activates and switches away before the get returns.
                    // A final active check alone would miss this transfer.
                    for (const listener of activated) listener({tabId: id});
                }
                return tab;
            },
            async reload(id) {
                const tab = tabs.get(id);
                assert.equal(id, storage.retainedCard);
                assert.equal(tab.discarded, true);
                assert.equal(tab.active, false);
                calls.push(["reload", id]);
                if (reloadFails) throw new Error("Reload unavailable");
                if (reloadStaysDiscarded) return;
                tab.discarded = false;
                tab.status = "complete";
                if (adoptAt === "reload") switchAway(tab);
            },
            async remove(id) { calls.push(["close", id]); tabs.delete(id); }
        },
        scripting: {
            async executeScript(options) {
                const tab = tabs.get(options.target.tabId);
                assert.notEqual(tab.discarded, true, "an unloaded document cannot be injected into");
                const openedPage = tab.url;
                if (openedPage === checkIn.page || openedPage === market.page) {
                    sandbox.location = new URL(openedPage);
                    return [{result: await options.func(...options.args)}];
                }
                if (!options.args) return [{result: login}];
                budgets.push({id: tab.id, now: elapsed, deadline: options.args[3]});
                elapsed += spendOnRead;
                if (tab.readStatus) {
                    calls.push(["read_existing", tab.id, options.args[0].uid, options.args[1]]);
                    if (tab.readStatus === "delayed_card") {
                        if (elapsed < candidateReadyAfter) return [{result: {status: "no_card"}}];
                        tab.readStatus = "ok";
                    }
                    if (tab.readStatus !== "ok") return [{result: {status: tab.readStatus}}];
                }
                if (!tab.readStatus) calls.push(["read", options.target.tabId, options.args[0].uid]);
                if (elapsed < cardReadyAfter) return [{result: {status: "no_card"}}];
                if (adopt) {
                    tab.active = true;
                    for (const listener of activated) listener({tabId: tab.id});
                }
                if (adoptAt === "read") switchAway(tab);
                if (stallCard) await new Promise(() => {});
                if (cardDelay) await new Promise(resolve => setTimeout(resolve, cardDelay));
                if (actualCard) {
                    const base = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/";
                    const displayed = actualStatus === "different_planet" ? "99" : role.uid;
                    const portrait = "https://example.test/fixture.png";
                    const resident = {getClientRects: () => [1], querySelector: key =>
                        key === ".neighbor-name" ? {innerText: "Fixture resident"} : {src: portrait}};
                    const card = {getClientRects: () => [1], querySelector: () => ({textContent: "UID：" + displayed}),
                        querySelectorAll: () => [resident]};
                    const result = await runInNewContext("(" + options.func.toString() + ")(...args)", {
                        args: options.args, URL, URLSearchParams, Date: sandbox.Date, AbortSignal, AbortController, setTimeout, clearTimeout,
                        location: new URL(openedPage), document: {querySelectorAll: () => [card]},
                        performance: {getEntriesByType: () => ["role/basicInfo", "index"].map(section => ({
                            name: base + section + "?uid=" + displayed + "&region=" + role.server
                        }))},
                        async fetch(url, settings) {
                            assert.equal(settings.credentials, "include");
                            assert.equal(settings.redirect, "error");
                            if (typeof url === "string") return sandbox.fetch(url, settings);
                            calls.push(["card_get", tab.id, url.href]);
                            assert.ok(settings.signal);
                            if (actualStatus === "sign_in_required") return {ok: false, status: 401};
                            if (actualStatus === "unavailable") return {ok: true, json: async () => ({retcode: -1})};
                            const data = url.pathname.endsWith("/index")
                                ? {codex: {list: [{codex_type: 3, cur: 7, total: 8}]},
                                    npc_list: [{icon: portrait, favor_level: 4}]}
                                : {main_land_name: "Fixture garden", galaxy_name: "Fixture galaxy"};
                            return {ok: true, json: async () => ({retcode: 0, data})};
                        }
                    });
                    calls.push(["actual_card", JSON.parse(JSON.stringify(result))]);
                    return [{result}];
                }
                const result = {status: "ok", reading: {role, facts: {profile: {}, omnidex: {}}}};
                if (options.args[2]) {
                    const {info, event} = options.args[2];
                    const response = await sandbox.fetch(info + "?act_id=" + event + "&lang=en-us", {method: "GET", redirect: "error"});
                    const {data} = await response.json();
                    result.checkIn = {status: "ok", checked_in: data.is_sign, days_claimed: data.total_sign_day};
                }
                return [{result}];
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
                const outcome = message.result.status;
                const mapped = {sign_in_required: "regular_chrome_sign_in_required", ok: "refreshed",
                    unavailable: "no_complete_observation"}[outcome] ?? outcome;
                return {status: message.operation === "record" ? cardStatuses.shift() ?? cardStatus ?? mapped : mapped};
            }
        }
    };
    sandbox = {
        chrome, URL, URLSearchParams, AbortSignal, clearTimeout, console: {info() {}}, importScripts() {}, readDisplayedCard() {},
        Date: cardReadyAfter || reloadStaysDiscarded || candidateReadyAfter || spendOnRead
            ? class extends Date { static now() { return elapsed; } } : Date,
        setTimeout(callback, ms) {
            if ((cardReadyAfter || reloadStaysDiscarded || candidateReadyAfter || spendOnRead) && ms === 750) {
                return setTimeout(() => { elapsed += ms; callback(); }, 0);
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
    for (let cycle = 0; cycle < cycles; cycle++) {
        const restarting = restart || restartAt.includes(cycle);
        if (cycle === 0 || suspend || restarting) {
            if (cycle > 0) {
                activated.clear();
                if (restarting) {
                    for (const key of Object.keys(storage)) delete storage[key];
                    if (discardOnRestart) for (const tab of tabs.values()) {
                        tab.discarded = true;
                        tab.active = false;
                        tab.status = "unloaded";
                    }
                }
            }
            // A new worker global shares Chrome tabs and session storage.
            sandbox = {...sandbox};
            if (actualCard) runInNewContext(stagedReader, sandbox);
            runInNewContext(actualCard ? stagedMarket : marketReader, sandbox);
            runInNewContext(actualCard ? stagedCollector : source, sandbox);
        }
        if (cycle > 0 && closeBetween) tabs.delete(storage.retainedCard);
        if (discardAt.includes(cycle)) {
            const tab = tabs.get(storage.retainedCard);
            assert.ok(tab, "expected a retained Card to discard");
            tab.discarded = true;
            tab.status = "unloaded";
        }
        if (cycle === 1) laterCards.forEach(addCard);
        if (cycle === 1 && retainedStatusAfterFirst) tabs.get(storage.retainedCard).readStatus = retainedStatusAfterFirst;
        if (cycle === 1 && adoptBeforeCycle) {
            switchAway(tabs.get(storage.retainedCard));
            await new Promise(resolve => setTimeout(resolve, 0));
        }
        if (requested.length) await Promise.all(requested.map(source => actions.nativeMessage({source})));
        else await actions.alarm({name: "read-planet-card"});
        if (releaseRemoval) {
            releaseRemoval();
            await new Promise(resolve => setTimeout(resolve, 0));
        }
    }
    Object.defineProperty(calls, "evidence", {value: {...storage}});
    Object.defineProperty(calls, "tabs", {value: [...tabs.values()]});
    Object.defineProperty(calls, "budgets", {value: budgets});
    return calls;
}

test("staged Chrome worker injects the actual joined reader into a matching open Card", {skip: !staged}, async () => {
    const calls = await fixture({actualCard: true, openCards: ["ok"], includeCheckIn: true, requested: ["web_check_in"]});
    const result = calls.find(([operation]) => operation === "actual_card")[1];
    assert.equal(result.status, "ok");
    assert.deepEqual(result.reading.role, role);
    assert.deepEqual(result.reading.facts.neighbors.entries, [{name: "Fixture resident", favor_level: 4}]);
    assert.deepEqual(calls.filter(([operation]) => operation === "card_get").map(([, id]) => id), [1, 1]);
    assert.deepEqual(calls.find(([operation]) => operation === "record_check_in")[1],
        {status: "ok", checked_in: false, days_claimed: 0});
    assert.equal(calls.some(([operation]) => operation === "open"), false);
    for (const status of ["different_planet", "sign_in_required", "unavailable"]) {
        const denied = await fixture({actualCard: true, actualStatus: status, openCards: ["ok"],
            includeCheckIn: true, requested: ["web_check_in"]});
        assert.equal(denied.find(([operation]) => operation === "actual_card")[1].status, status);
        assert.equal(denied.some(([operation]) => operation === "fetch"), false);
        assert.deepEqual(denied.find(([operation]) => operation === "record_check_in")[1], {status: "planet_card_unverified"});
    }
    const expired = await fixture({actualCard: true, openCards: ["ok"], includeCheckIn: true,
        requested: ["web_check_in"], spendOnRead: 22000});
    assert.equal(expired.find(([operation]) => operation === "actual_card")[1].status, "reader_timed_out");
    assert.equal(expired.some(([operation]) => operation === "card_get" || operation === "fetch"), false);
    assert.deepEqual(expired.find(([operation]) => operation === "record_check_in")[1], {status: "planet_card_unverified"});
});

test("the configured Card is read in an inactive tab and sent to the local host", async () => {
    const calls = await fixture();
    assert.deepEqual(calls, [
        ["role", undefined], ["schedule", "read-planet-card", 15], ["open", cardPage, false],
        ["read", 7, "42"], ["record", "ok"]
    ]);
});

test("one already-open selected Card is read without taking custody of its tab", async () => {
    const calls = await fixture({openCards: ["ok"], requested: ["planet_card"]});
    assert.deepEqual(calls.filter(([operation]) => ["open", "close", "read_existing"].includes(operation)),
        [["read_existing", 1, "42", true]]);
    assert.deepEqual(calls.at(-1), ["record", "ok"]);
});

test("multiple open Cards are tried until the selected role is verified without opening or closing tabs", async () => {
    const calls = await fixture({openCards: ["different_planet", "ok"], cycles: 3, suspend: true});
    assert.equal(calls.filter(([operation]) => operation === "read_existing").length, 6);
    assert.equal(calls.filter(([operation]) => operation === "open" || operation === "close").length, 0);
    assert.equal(calls.evidence.lastCardRead.route, "existing_card");
    assert.equal(calls.evidence.lastCardRead.outcome, "refreshed");
});

test("one retained Card survives repeated automatic cycles and worker suspension", async () => {
    const calls = await fixture({laterCards: ["different_planet", "different_planet"], cycles: 5, suspend: true,
        includeCheckIn: true, includeMarket: true});
    assert.equal(calls.filter(([operation, page]) => operation === "open" && page === cardPage).length, 1);
    assert.equal(calls.filter(([operation, page]) => operation === "open" && page === market.page).length, 5);
    assert.equal(calls.filter(([operation]) => operation === "record_check_in").length, 5);
    assert.equal(calls.evidence.lastCardRead.route, "retained_card");
    assert.equal(calls.evidence.lastCheckInRead.outcome, "refreshed");
});

test("wrong-role Cards do not trigger document startups or a check-in read", async () => {
    const calls = await fixture({openCards: ["different_planet", "different_planet"], cycles: 3,
        restart: true, includeCheckIn: true});
    assert.equal(calls.some(([operation]) => operation === "open" || operation === "fetch"), false);
    assert.deepEqual(calls.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
    assert.equal(calls.evidence.lastCardRead.outcome, "different_planet");
});

test("an explicit denial is retained across cycles while an incomplete read stays distinct", async () => {
    for (const [status, outcome] of [["sign_in_required", "regular_chrome_sign_in_required"],
                                      ["unavailable", "no_complete_observation"]]) {
        const calls = await fixture({openCards: [status], includeCheckIn: true, cycles: 2});
        assert.equal(calls.some(([operation]) => operation === "open" || operation === "fetch"), false);
        assert.equal(calls.evidence.lastCardRead.outcome, outcome);
        assert.deepEqual(calls.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
    }
});

test("a closed retained Card is replaced once, a restored Card after restart is reused", async () => {
    const closed = await fixture({cycles: 3, suspend: true, closeBetween: true, laterCards: ["different_planet"]});
    assert.equal(closed.filter(([operation]) => operation === "open").length, 3);
    const restored = await fixture({cycles: 3, restart: true});
    assert.equal(restored.filter(([operation]) => operation === "open").length, 1);
    assert.equal(restored.evidence.lastCardRead.route, "existing_card");
});

test("a discarded owned Card is reloaded once across worker suspension and subsequent alarms reuse it", async () => {
    const calls = await fixture({cycles: 5, suspend: true, discardAt: [1], includeCheckIn: true});
    assert.deepEqual(calls.filter(([operation]) => operation === "reload"), [["reload", 7]]);
    assert.equal(calls.filter(([operation, page]) => operation === "open" && page === cardPage).length, 1);
    assert.equal(calls.filter(([operation]) => operation === "record_check_in").length, 5);
    assert.equal(calls.tabs.length, 1);
    assert.equal(calls.evidence.lastCardRead.outcome, "refreshed");
    const recovered = await fixture({cycles: 2, suspend: true, discardAt: [1]});
    assert.equal(recovered.evidence.lastCardRead.route, "reload_card");
});

test("a loaded matching player Card takes precedence over reloading a discarded owned Card", async () => {
    const calls = await fixture({cycles: 4, suspend: true, discardAt: [1], laterCards: ["ok"]});
    assert.equal(calls.some(([operation]) => operation === "reload" || operation === "close"), false);
    assert.equal(calls.filter(([operation, page]) => operation === "open" && page === cardPage).length, 1);
    assert.equal(calls.evidence.lastCardRead.route, "existing_card");
});

test("unknown discarded Cards survive a restart and one new inactive Card serves later alarms", async () => {
    const calls = await fixture({cycles: 5, suspend: true, restartAt: [1], discardOnRestart: true, includeCheckIn: true});
    assert.equal(calls.some(([operation]) => operation === "reload" || operation === "close"), false);
    assert.equal(calls.filter(([operation, page]) => operation === "open" && page === cardPage).length, 2);
    assert.equal(calls.tabs.length, 2);
    assert.equal(calls.tabs.find(tab => tab.id === 7).discarded, true);
    assert.equal(calls.evidence.retainedCard, 8);
    assert.equal(calls.evidence.lastCardRead.outcome, "refreshed");
    const unknown = await fixture({openCards: ["discarded", "discarded", "ok"], cycles: 3, suspend: true});
    assert.equal(unknown.some(([operation]) => ["open", "reload", "close"].includes(operation)), false);
});

test("discard recovery refuses player adoption and a failed reload does not launch a replacement", async () => {
    const adopted = await fixture({cycles: 2, suspend: true, discardAt: [1], adoptBeforeReload: true});
    assert.equal(adopted.some(([operation]) => operation === "reload" || operation === "close"), false);
    assert.deepEqual(adopted.at(-1), ["record", "browser_in_use"]);
    assert.equal(adopted.evidence.retainedCard, undefined);
    const failed = await fixture({cycles: 2, suspend: true, discardAt: [1], reloadFails: true});
    assert.deepEqual(failed.filter(([operation]) => operation === "reload"), [["reload", 7]]);
    assert.equal(failed.filter(([operation]) => operation === "open").length, 1);
    assert.deepEqual(failed.at(-1), ["record", "browser_unavailable"]);
    assert.equal(failed.evidence.lastCardRead.route, "reload_card");
    const stuck = await fixture({cycles: 2, suspend: true, discardAt: [1], reloadStaysDiscarded: true});
    assert.deepEqual(stuck.filter(([operation]) => operation === "reload"), [["reload", 7]]);
    assert.deepEqual(stuck.at(-1), ["record", "browser_unavailable"]);
});

test("takeover during creation, storage assignment or reading prevents the owned visit from publishing", async () => {
    for (const adoptAt of ["creation", "storage", "read"]) {
        const calls = await fixture({adoptAt, includeCheckIn: true, cycles: 2, suspend: true});
        assert.deepEqual(calls.filter(([operation]) => operation === "record"),
            [["record", "browser_in_use"], ["record", "ok"]]);
        assert.deepEqual(calls.filter(([operation]) => operation === "record_check_in").map(([, result]) => result.status),
            ["planet_card_unverified", "ok"]);
        assert.equal(calls.evidence.retainedCard, undefined);
        assert.equal(calls.some(([operation]) => operation === "reload" || operation === "close"), false);
        assert.equal(calls.filter(([operation]) => operation === "open").length, 1);
    }
    const reloaded = await fixture({adoptAt: "reload", includeCheckIn: true, cycles: 3, suspend: true, discardAt: [1]});
    assert.deepEqual(reloaded.filter(([operation]) => operation === "record"),
        [["record", "ok"], ["record", "browser_in_use"], ["record", "ok"]]);
    assert.equal(reloaded.evidence.retainedCard, undefined);
    assert.deepEqual(reloaded.filter(([operation]) => operation === "reload"), [["reload", 7]]);
    const pending = await fixture({cycles: 2, suspend: true, discardAt: [1], adoptBeforeCycle: true});
    assert.equal(pending.some(([operation]) => operation === "reload"), false);
    assert.deepEqual(pending.at(-1), ["record", "browser_in_use"]);
    assert.equal(pending.evidence.retainedCard, undefined);
});

test("a retained wrong role or denial does not mask an undecided or loading existing Card", async () => {
    for (const retainedStatusAfterFirst of ["different_planet", "sign_in_required"]) {
        for (const card of ["delayed_card", "loading_card"]) {
            const calls = await fixture({cycles: 2, laterCards: [card], retainedStatusAfterFirst, candidateReadyAfter: 1500});
            assert.deepEqual(calls.filter(([operation]) => operation === "record"), [["record", "ok"], ["record", "ok"]]);
            assert.equal(calls.evidence.lastCardRead.route, "existing_card");
            assert.equal(calls.filter(([operation]) => operation === "open").length, 1);
        }
    }
    const unresolved = await fixture({cycles: 2, laterCards: ["delayed_card"], retainedStatusAfterFirst: "sign_in_required",
        candidateReadyAfter: 120000, requested: ["planet_card"]});
    assert.deepEqual(unresolved.at(-1), ["record", "card_not_displayed"]);
});

test("a late existing candidate receives only the remaining shared injection deadline", async () => {
    const calls = await fixture({openCards: ["different_planet", "different_planet", "different_planet", "ok"],
        includeCheckIn: true, requested: ["web_check_in"], spendOnRead: 19500});
    assert.equal(calls.budgets[3].now, 58500);
    assert.equal(calls.budgets[3].deadline, 60000);
    assert.equal(calls.some(([operation]) => operation === "open"), false);
});

test("simultaneous Card and check-in requests share one retained Card without blocking market", async () => {
    const calls = await fixture({includeCheckIn: true, includeMarket: true,
        requested: ["planet_card", "web_check_in", "market"]});
    assert.equal(calls.filter(([operation, page]) => operation === "open" && page === cardPage).length, 1);
    assert.equal(calls.filter(([operation]) => operation === "record").length, 2);
    assert.equal(calls.filter(([operation]) => operation === "record_check_in").length, 1);
    assert.equal(calls.filter(([operation]) => operation === "record_market").length, 1);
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

test("a stalled Card injection records a failure and keeps its inactive tab for recovery", async () => {
    const calls = await fixture({stallCard: true, requested: ["planet_card"]});
    assert.deepEqual(calls.at(-1), ["record", "reader_timed_out"]);
    assert.equal(calls.some(([operation]) => operation === "close"), false);
});

test("the Card and dependent check-in succeed when the planet takes 45 seconds to appear", async () => {
    const calls = await fixture({cardReadyAfter: 45000, includeCheckIn: true});
    assert.ok(calls.some(([operation, status]) => operation === "record" && status === "ok"));
    assert.equal(calls.find(([operation]) => operation === "record_check_in")[1].status, "ok");
});

test("a loaded page without a displayed Card is distinguished from a stalled reader", async () => {
    const calls = await fixture({cardReadyAfter: 120000, requested: ["planet_card"]});
    assert.deepEqual(calls.at(-1), ["record", "card_not_displayed"]);
    const signedOut = await fixture({cardReadyAfter: 120000, requested: ["planet_card"], login: true});
    assert.deepEqual(signedOut.at(-1), ["record", "sign_in_required"]);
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
    assert.deepEqual(calls.slice(-3), [
        ["fetch", checkIn.info + "?act_id=fixture&lang=en-us", "GET", "error"],
        ["record", "ok"],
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
        [market.page, cardPage]);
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
        [cardPage]);
    assert.deepEqual(calls.at(-1), ["record_check_in", {status: "planet_card_unverified"}]);
});

test("an unavailable host opens no tab and a player taking over keeps their tab", async () => {
    assert.equal((await fixture({allowRole: false})).some(call => call[0] === "open"), false);
    const adopted = await fixture({adopt: true});
    assert.equal(adopted.some(call => call[0] === "close"), false);
    assert.deepEqual(adopted.at(-1), ["record", "browser_in_use"]);
});
