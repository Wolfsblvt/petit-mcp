import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import test from "node:test";

const source = await readFile(new URL("../../App/read-planet-card.js", import.meta.url), "utf8");
const AsyncFunction = (async () => {}).constructor;
const read = new AsyncFunction("location", "document", "performance", "fetch", "expectedRole", "permissionHandler", "window", source);
const readExisting = new AsyncFunction("location", "document", "performance", "fetch", "expectedRole", "permissionHandler", "window",
    source.replace("await readDisplayedCard(expectedRole, false, permitRequest)", "await readDisplayedCard(expectedRole, true, permitRequest)"));
const page = new URL("https://act.hoyolab.com/app/hyg-game-record/index.html");
const api = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/";
const uid = "100000001";

async function visit({origin = page, regions = ["test_region"], changeRole = false, changeRegion = false, expectedRole, declined = false, profile = {}, reused = false,
                      residents = [], npcs, permitRequest, duringResponse,
                      codex = {list: [{codex_type: 3, cur: "7", total: 8}], total_progress: {cur: 7, total: 8}}} = {}) {
    let displayed = uid;
    const card = {getClientRects: () => [1], querySelector: () => ({textContent: "UID：" + displayed})};
    card.querySelectorAll = selector => {
        assert.equal(selector, "section .neighbors .neighbor");
        return residents.map(([name, src, hidden]) => ({
            getClientRects: () => hidden ? [] : [1],
            querySelector: key => key === ".neighbor-name" ? {innerText: name} : {src}
        }));
    };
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
        if (changeRegion) resources.push({name: api + "index?region=other_region&uid=" + uid});
        const data = url.pathname.endsWith("/index")
            ? {codex, npc_list: npcs}
            : {main_land_name: "  Pebble  ", galaxy_name: "Little Dipper", nickname: "private name", level: "24", ...profile};
        return {ok: true, json: async () => {
            if (duringResponse) await duringResponse(calls.length);
            return {retcode: declined ? -1 : 0, data};
        }};
    }
    const window = {webkit: {messageHandlers: {testPermission: {postMessage: permitRequest}}}};
    const result = await (reused ? readExisting : read)(origin, document, {getEntriesByType: () => resources}, fetch, expectedRole,
                              permitRequest ? "testPermission" : null, window);
    return {result: JSON.parse(result), calls};
}

test("revoking a Card check during the first response admits no next request", async () => {
    let revision = 1;
    const startedRevision = revision;
    const {result, calls} = await visit({
        permitRequest: async () => revision === startedRevision,
        duringResponse: async () => { revision += 2; }
    });
    assert.deepEqual(result, {status: "interrupted"});
    assert.equal(calls.length, 1);
});

test("favor follows unique portraits across reordered lists without exporting assets or IDs", async () => {
    const a = "https://example.test/a", b = "https://example.test/b";
    const residents = [["A", a + "?size=1"], ["B", b], ["Hidden", a, true], ["C"]];
    const npcs = [{icon: b, favor_level: 0}, {icon: a + "?private", favor_level: 4, id: "private"}];
    const {result} = await visit({residents, npcs, codex: null});
    assert.deepEqual(result.reading.facts.neighbors, {
        entries: [{name: "A", favor_level: 4}, {name: "B", favor_level: 0}, {name: "C"}], returned_count: 3
    });
    assert.doesNotMatch(JSON.stringify(result), /private|example\.test/);
    assert.equal((await visit({residents, npcs, changeRole: true})).result.status, "card_changed");
    assert.equal((await visit({residents, npcs, declined: true})).result.status, "unavailable");
});

test("ambiguous portraits and invalid levels keep names only, unfinished lists stay absent", async () => {
    const icon = "https://example.test/a";
    const npc = {icon, favor_level: 2};
    for (const npcs of [[npc, npc], [null], ...[-1, true, "3", 1.5].map(favor_level => [{icon, favor_level}])]) {
        const {result} = await visit({residents: [["A", icon]], npcs});
        assert.deepEqual(result.reading.facts.neighbors.entries, [{name: "A"}]);
    }
    const {result} = await visit({residents: [["A", icon], ["B", icon]], npcs: [npc]});
    assert.deepEqual(result.reading.facts.neighbors.entries, [{name: "A"}, {name: "B"}]);
    assert.equal((await visit({residents: [["A", icon], [""]]})).result.reading.facts.neighbors, undefined);
});

test("an already-open page only contributes its roster when the fresh index matches", async () => {
    const a = "https://example.test/a", b = "https://example.test/b";
    const residents = [["A", a]];
    const matched = await visit({residents, npcs: [{icon: a, favor_level: 3}], reused: true});
    assert.deepEqual(matched.result.reading.facts.neighbors.entries, [{name: "A", favor_level: 3}]);
    const changed = await visit({residents, npcs: [{icon: b, favor_level: 3}], reused: true});
    assert.equal(changed.result.reading.facts.neighbors, undefined);
    assert.equal(changed.result.reading.facts.profile.level, 24);
    assert.equal(changed.result.reading.facts.omnidex.collected, 7);
});

test("the reviewed card contains the displayed role and only supported progress", async () => {
    const {result, calls} = await visit();
    assert.equal(calls.length, 2);
    assert.equal(result.status, "ok");
    const {role, facts} = result.reading;
    assert.deepEqual(role, {uid, server: "test_region"});
    assert.deepEqual(facts.profile, {planet: "Pebble", galaxy: "Little Dipper", level: 24, tree_level: null, active_days: null});
    assert.deepEqual(facts.omnidex.categories, [{type_id: 3, collected: 7, total: 8}]);
    assert.equal(JSON.stringify(result).includes("private name"), false);
});

test("blank and malformed labels do not erase valid progress or become names", async () => {
    for (const galaxy_name of [false, 0, "\n", "A\nB", "x".repeat(201)]) {
        const {result} = await visit({profile: {main_land_name: " ", galaxy_name}});
        assert.deepEqual(result.reading.facts.profile, {level: 24, tree_level: null, active_days: null});
    }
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

test("refresh reads only the selected saved planet and region", async () => {
    const expectedRole = {uid, server: "test_region"};
    const matched = await visit({expectedRole});
    assert.deepEqual(matched.result.reading.role, expectedRole);
    assert.equal(matched.calls.length, 2);

    for (const options of [{expectedRole: {...expectedRole, uid: "200000002"}},
                           {expectedRole, regions: ["other_region"]}]) {
        const rejected = await visit(options);
        assert.deepEqual(rejected, {result: {status: "different_planet"}, calls: []});
    }
    const moved = await visit({expectedRole, changeRegion: true});
    assert.deepEqual(moved.result, {status: "card_changed"});
});
