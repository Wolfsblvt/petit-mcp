import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import test from "node:test";
import {runInNewContext} from "node:vm";

const source = await readFile(new URL("collector.js", import.meta.url), "utf8");
const cardPage = "https://act.hoyolab.com/app/hyg-game-record/index.html";
const role = {uid: "42", server: "fixture"};

async function fixture({allowRole = true, adopt = false} = {}) {
    const calls = [];
    const actions = {};
    let active = false;
    const event = name => ({
        addListener(callback) { actions[name] = callback; },
        removeListener() { delete actions[name]; }
    });
    const chrome = {
        tabs: {
            onActivated: event("activated"),
            async create(options) {
                calls.push(["open", options.url, options.active]);
                return {id: 7, active: false};
            },
            async get() { return {id: 7, active, url: cardPage, status: "complete"}; },
            async remove(id) { calls.push(["close", id]); }
        },
        scripting: {
            async executeScript(options) {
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
                calls.push([message.operation, message.result?.status]);
                return message.operation === "role"
                    ? allowRole ? {status: "ready", role} : {status: "browser_unavailable"}
                    : {status: "refreshed"};
            }
        }
    };
    runInNewContext(source, {chrome, URL, setTimeout, importScripts() {}, readDisplayedCard() {}});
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

test("an unavailable host opens no tab and a player taking over keeps their tab", async () => {
    assert.equal((await fixture({allowRole: false})).some(call => call[0] === "open"), false);
    const adopted = await fixture({adopt: true});
    assert.equal(adopted.some(call => call[0] === "close"), false);
    assert.deepEqual(adopted.at(-1), ["record", "browser_in_use"]);
});
