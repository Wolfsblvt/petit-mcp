import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import test from "node:test";

const source = await readFile(new URL("../../App/read-planet-card.js", import.meta.url), "utf8");
const AsyncFunction = (async () => {}).constructor;
const read = new AsyncFunction("location", "document", "performance", "fetch", source);
const page = new URL("https://act.hoyolab.com/app/hyg-game-record/index.html");
const api = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/";
const uid = "100000001";

async function visit({origin = page, regions = ["test_region"], changeRole = false, declined = false, profile = {},
                      codex = {list: [{codex_type: 3, cur: "7", total: 8}], total_progress: {cur: 7, total: 8}}} = {}) {
    let displayed = uid;
    const card = {getClientRects: () => [1], querySelector: () => ({textContent: "UID：" + displayed})};
    const document = {querySelectorAll: () => [card]};
    const resources = regions.flatMap(region => ["role/basicInfo", "index"].map(section => ({
        name: api + section + "?region=" + region + "&uid=" + uid + "&unrelated=discard"
    })));
    const calls = [];
    async function fetch(url, options) {
        calls.push(url.href);
        assert.deepEqual([...url.searchParams.keys()].sort(), ["region", "uid"]);
        assert.equal(options.redirect, "error");
        assert.equal(options.credentials, "include");
        if (changeRole) displayed = "200000002";
        const data = url.pathname.endsWith("/index")
            ? {codex}
            : {main_land_name: "Unexported private name", level: "24", ...profile};
        return {ok: true, json: async () => ({retcode: declined ? -1 : 0, data})};
    }
    const result = await read(origin, document, {getEntriesByType: () => resources}, fetch);
    return {result: JSON.parse(result), calls};
}

test("the reviewed card contains the displayed role and only supported progress", async () => {
    const {result, calls} = await visit();
    assert.equal(calls.length, 2);
    assert.equal(result.status, "ok");
    const {role, facts} = result.reading;
    assert.deepEqual(role, {uid, server: "test_region"});
    assert.deepEqual(facts.profile, {level: 24, tree_level: null, active_days: null});
    assert.deepEqual(facts.omnidex.categories, [{type_id: 3, collected: 7, total: 8}]);
    assert.equal(JSON.stringify(result).includes("private name"), false);
});

test("a missing or unreadable list cannot replace the last category reading with an empty one", async () => {
    for (const list of [undefined, null, [null], "unavailable"]) {
        const {result} = await visit({codex: {list, codex_score: 9}});
        assert.equal(result.reading.facts.omnidex.score, 9);
        assert.equal(result.reading.facts.omnidex.categories, undefined);
    }
    const empty = await visit({codex: {list: []}});
    assert.deepEqual(empty.result.reading.facts.omnidex.categories, []);
});

test("activity retains a dated false flag without treating unknown or zero times as login dates", async () => {
    const {result} = await visit({profile: {is_online: false, register_time: "1700000000", last_login_time: 1700000300}});
    assert.deepEqual(result.reading.facts.profile.activity, {
        registered_at: "2023-11-14T22:13:20.000Z", last_login_at: "2023-11-14T22:18:20.000Z", online_at_observation: false
    });
    const missing = await visit({profile: {is_online: "false", register_time: 0, last_login_time: "1700000000000"}});
    assert.equal(missing.result.reading.facts.profile.activity, undefined);
});

test("a different page or ambiguous region cannot initiate reads", async () => {
    for (const [options, status] of [[{origin: new URL("https://example.com/")}, "no_card"],
                                    [{regions: ["one", "two"]}, "no_region"]]) {
        const {result, calls} = await visit(options);
        assert.deepEqual(result, {status});
        assert.deepEqual(calls, []);
    }
});

test("provider refusal and a changing displayed planet cannot produce a reading", async () => {
    assert.deepEqual((await visit({declined: true})).result, {status: "unavailable"});
    assert.deepEqual((await visit({changeRole: true})).result, {status: "card_changed"});
});
