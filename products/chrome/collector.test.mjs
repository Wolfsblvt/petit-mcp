import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import test from "node:test";
import {runInNewContext} from "node:vm";

const source = await readFile(new URL("collector.js", import.meta.url), "utf8");
const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const role = {uid: "42", server: "fixture"};
const checkIn = {
    page: "https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=fixture&biz=planet",
    info: "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info",
    event: "fixture"
};

async function fixture({allowRole = true, adopt = false, includeCheckIn = false, cardStatus = "refreshed"} = {}) {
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
                if (openedPage === checkIn.page) {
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
            async sendNativeMessage(host, message) {
                assert.equal(host, "com.wolfsblvt.petit_planet");
                if (message.operation === "record_check_in") {
                    calls.push([message.operation, {...message.result}]);
                } else {
                    calls.push([message.operation, message.result?.status]);
                }
                return message.operation === "role"
                    ? allowRole ? {status: "ready", role, check_in: includeCheckIn ? checkIn : null} : {status: "browser_unavailable"}
                    : {status: message.operation === "record" ? cardStatus : "refreshed"};
            }
        }
    };
    sandbox = {
        chrome, URL, URLSearchParams, AbortSignal, setTimeout, importScripts() {}, readDisplayedCard() {},
        async fetch(url, options) {
            calls.push(["fetch", url, options.method, options.redirect]);
            return {ok: true, async json() {
                return {retcode: 0, data: {is_sign: false, total_sign_day: 0, raw: "outside contract"}};
            }};
        }
    };
    runInNewContext(source, sandbox);
    await actions.clicked();
    return calls;
}

test("the configured Card is read in an inactive tab and sent to the local host", async () => {
    const calls = await fixture();
    assert.deepEqual(calls, [
        ["role", undefined], ["schedule", "read-planet-card", 15], ["open", cardPage, false],
        ["read", 7, "42"], ["close", 7], ["record", "ok"]
    ]);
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
});

test("an unavailable host opens no tab and a player taking over keeps their tab", async () => {
    assert.equal((await fixture({allowRole: false})).some(call => call[0] === "open"), false);
    const adopted = await fixture({adopt: true});
    assert.equal(adopted.some(call => call[0] === "close"), false);
    assert.deepEqual(adopted.at(-1), ["record", "browser_in_use"]);
});
