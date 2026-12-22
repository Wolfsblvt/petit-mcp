import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import test from "node:test";

const source = await readFile(new URL("../../App/read-planet-card.js", import.meta.url), "utf8");
const AsyncFunction = (async () => {}).constructor;
const args = ["location", "document", "performance", "fetch", "expectedRole", "checkIn", "readDeadline",
    "Date", "AbortSignal", "permissionHandler", "window"];
const nativeCall = 'await readDisplayedCard(expectedRole, typeof retainedCard === "boolean" && retainedCard, null, Date.now() + 18000, permitRequest)';
assert.ok(source.includes(nativeCall));
const read = new AsyncFunction(...args, source);
const readExisting = new AsyncFunction(...args,
    source.replace(nativeCall, "await readDisplayedCard(expectedRole, true, null, readDeadline, permitRequest)"));
const readWithCheckIn = new AsyncFunction(...args,
    source.replace(nativeCall, "await readDisplayedCard(expectedRole, true, checkIn, readDeadline, permitRequest)"));
const page = new URL("https://act.hoyolab.com/app/hyg-game-record/index.html");
const api = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/";
const uid = "100000001";

async function visit({origin = page, regions = ["test_region"], changeRole = false, changeRegion = false, expectedRole, declined = false, profile = {}, reused = false,
                      residents = [], npcs, checkIn, eventDenied = false, changeDuringEvent = false, authDenied = false,
                      eventFailure = false, deadlineMs, cardRequestMs = 0, eventRequestMs = 0, permitRequest, duringResponse,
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
    const budgets = [];
    let elapsed = 0;
    const clock = deadlineMs === undefined ? Date : class extends Date { static now() { return elapsed; } };
    const abort = deadlineMs === undefined ? AbortSignal : {timeout(ms) { budgets.push(ms); return {}; }};
    async function fetch(url, options) {
        if (typeof url === "string") {
            calls.push(url);
            elapsed += eventRequestMs;
            assert.equal(url, "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info?act_id=fixture&lang=en-us");
            assert.equal(options.method, "GET");
            assert.equal(options.credentials, "include");
            assert.equal(options.redirect, "error");
            assert.equal(options.cache, "no-store");
            assert.equal(options.headers["x-rpc-signgame"], "hyg");
            if (changeDuringEvent) displayed = "200000002";
            if (eventFailure) throw new Error("network unavailable");
            return {ok: true, json: async () => ({retcode: eventDenied ? -100 : 0,
                data: {is_sign: false, total_sign_day: 4, secret: "omit"}})};
        }
        calls.push(url.href);
        elapsed += cardRequestMs;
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
            return {retcode: authDenied ? -100 : declined ? -1 : 0, data};
        }};
    }
    const window = {webkit: {messageHandlers: {testPermission: {postMessage: permitRequest}}}};
    const result = await (checkIn ? readWithCheckIn : reused ? readExisting : read)(
        origin, document, {getEntriesByType: () => resources}, fetch, expectedRole, checkIn, deadlineMs, clock, abort,
        permitRequest ? "testPermission" : null, window);
    return {result: JSON.parse(result), calls, ...(deadlineMs === undefined ? {} : {budgets})};
}

test("revoking a Card check during the first response admits no next request", async () => {
    let allowed = true;
    const {result, calls} = await visit({
        permitRequest: async () => allowed,
        duringResponse: async () => { allowed = false; }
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

test("the selected Card reads the exact check-in event using its own document", async () => {
    const checkIn = {page: "https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=fixture&biz=planet",
        info: "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info", event: "fixture"};
    const expectedRole = {uid, server: "test_region"};
    const options = {checkIn, expectedRole};
    const {result, calls} = await visit(options);
    assert.equal(calls.length, 3);
    assert.deepEqual(result.checkIn, {status: "ok", checked_in: false, days_claimed: 4});
    let permits = 0;
    const interrupted = await visit({...options, permitRequest: async () => ++permits <= 2});
    assert.equal(interrupted.result.status, "interrupted");
    assert.equal(interrupted.calls.length, 2);
    assert.equal((await visit({...options, eventDenied: true})).result.checkIn.status, "sign_in_required");
    assert.equal((await visit({...options, eventFailure: true})).result.checkIn.status, "no_complete_observation");
    assert.equal((await visit({...options, changeDuringEvent: true})).result.status, "card_changed");
    const wrong = await visit({...options, expectedRole: {uid, server: "other_region"}});
    assert.equal(wrong.result.status, "different_planet");
    assert.equal(wrong.calls.length, 0);
    const denied = await visit({...options, authDenied: true});
    assert.equal(denied.result.status, "sign_in_required");
    assert.equal(denied.calls.length, 1);
    const badEvent = await visit({...options, checkIn: {...checkIn, event: "different"}});
    assert.equal(badEvent.result.checkIn.status, "no_complete_observation");
    assert.equal(badEvent.calls.length, 2);
});

test("the absolute collector deadline caps each provider request and prevents a late event GET", async () => {
    const checkIn = {page: "https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=fixture",
        info: "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info", event: "fixture"};
    const expectedRole = {uid, server: "test_region"};
    const options = {checkIn, expectedRole, deadlineMs: 1000};
    const late = await visit({...options, cardRequestMs: 600});
    assert.equal(late.result.status, "reader_timed_out");
    assert.equal(late.calls.length, 2);
    assert.deepEqual(late.budgets, [1000, 400]);
    const timely = await visit({...options, cardRequestMs: 400, eventRequestMs: 100});
    assert.equal(timely.result.checkIn.status, "ok");
    assert.deepEqual(timely.budgets, [1000, 600, 200]);
    const stalledEvent = await visit({...options, cardRequestMs: 400, eventRequestMs: 300});
    assert.equal(stalledEvent.result.checkIn.status, "no_complete_observation");
    assert.deepEqual(stalledEvent.budgets, [1000, 600, 200]);
    const expired = await visit({...options, deadlineMs: 0});
    assert.equal(expired.calls.length, 0);
    assert.equal(expired.result.status, "reader_timed_out");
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
