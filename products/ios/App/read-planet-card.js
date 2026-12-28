// Runs on request in WebKit's isolated client world on the official Planet Card.
// Only return the fields shown in the review.
async function readDisplayedCard(expected, requireCurrentRoster = false, checkIn = null, readDeadline = Infinity, permitRequest = null) {
    if (Date.now() >= readDeadline) return {status: "reader_timed_out"};
    const origin = "https://act.hoyolab.com";
    const path = "/app/hyg-game-record/index.html";
    function displayedUID() {
        if (location.origin !== origin || location.pathname !== path) return null;
        const cards = [...document.querySelectorAll(".record-page")].filter(card => card.getClientRects().length);
        if (cards.length !== 1) return null;
        const uid = cards[0].querySelector(".uid-value")?.textContent.normalize("NFKC").trim().replace(/^UID\s*:\s*/i, "");
        return /^\d+$/.test(uid ?? "") ? uid : null;
    }

    const uid = displayedUID();
    if (!uid) return {status: "no_card"};
    if (expected && uid !== expected.uid) return {status: "different_planet"};
    const base = "/event/game_record_hyg/api/hyg/";
    const sections = new Map([[base + "role/basicInfo", "profile"], [base + "index", "omnidex"]]);
    const hosts = new Set(["https://sg-act-public-api.hoyolab.com", "https://sg-act-public-api.hoyoverse.com"]);
    function cardRequests() {
        const resources = new Map();
        const regions = new Set();
        for (const entry of performance.getEntriesByType("resource")) {
            let url;
            try { url = new URL(entry.name); } catch { continue; }
            const section = sections.get(url.pathname);
            const region = url.searchParams.get("region");
            if (!section || !hosts.has(url.origin) || url.searchParams.get("uid") !== uid || !region) continue;
            const target = new URL(url.origin + url.pathname);
            target.search = new URLSearchParams({uid, region}).toString();
            resources.set(section, target);
            regions.add(region);
        }
        return {resources, server: regions.size === 1 ? [...regions][0] : null};
    }
    const {resources, server} = cardRequests();
    if (!server) return {status: "no_region"};
    if (expected && server !== expected.server) return {status: "different_planet"};

    function count(value) {
        if (typeof value === "string" && /^\d+$/.test(value)) value = Number(value);
        return Number.isSafeInteger(value) && value >= 0 ? value : null;
    }
    function activityTime(value) {
        const seconds = count(value);
        // The profile uses Unix seconds. Ignore absent dates and millisecond values.
        if (!seconds || seconds > 253402300799) return undefined;
        return new Date(seconds * 1000).toISOString();
    }
    function portrait(value) {
        try {
            const url = new URL(value);
            if (url.protocol === "https:" && url.pathname !== "/") return url.origin + url.pathname;
        } catch { /* Missing or malformed asset. Keep the name alone. */ }
        return null;
    }
    function residents(npcs) {
        const rows = [...document.querySelectorAll(".record-page")].find(card => card.getClientRects().length)
            .querySelectorAll("section .neighbors .neighbor");
        const visible = [...rows].filter(row => row.getClientRects().length).map(row => {
            const avatar = row.querySelector("img.neighbor-avatar, .neighbor-avatar img");
            return {name: row.querySelector(".neighbor-name")?.innerText.trim(),
                    key: portrait(avatar?.currentSrc || avatar?.src)};
        });
        if (!visible.length || visible.some(row => !row.name)) return;
        // The index and the visible card can sort residents differently.
        const levels = new Map();
        for (const npc of npcs) {
            const key = portrait(npc?.icon);
            if (key) levels.set(key, levels.has(key) ? null : npc.favor_level);
        }
        // A pre-existing browser tab can have an old visible roster. Publish it only if the fresh index matches it.
        if (requireCurrentRoster && (visible.length !== npcs.length || visible.some(({name, key}) =>
            !key || !levels.has(key) || levels.get(key) === null ||
            visible.filter(row => row.key === key).length !== 1 ||
            visible.filter(row => row.name.toLowerCase() === name.toLowerCase()).length !== 1))) return;
        const entries = visible.map(({name, key}) => {
            const level = levels.get(key);
            if (Number.isSafeInteger(level) && level >= 0 &&
                visible.filter(row => row.key === key).length === 1 &&
                visible.filter(row => row.name.toLowerCase() === name.toLowerCase()).length === 1) {
                return {name, favor_level: level};
            }
            return {name};
        });
        return {entries, returned_count: entries.length};
    }
    const facts = {};
    let npcs;
    // Chrome keeps the document alive across attempts. End stalled network
    // reads within its injection budget so an old attempt cannot start a
    // delayed event request long after the worker has moved on.
    const cardDeadline = Math.min(readDeadline, requireCurrentRoster ? Date.now() + 14000 : Infinity);
    for (const [section, target] of resources) {
        if (permitRequest && !await permitRequest()) return {status: "interrupted"};
        if (displayedUID() !== uid || cardRequests().server !== server) return {status: "card_changed"};
        const remaining = cardDeadline - Date.now();
        if (remaining <= 0) break;
        // Older iOS WebKit has AbortController but may lack AbortSignal.timeout.
        const controller = Number.isFinite(remaining) && typeof AbortSignal.timeout !== "function" ? new AbortController() : null;
        const timer = controller ? setTimeout(() => controller.abort(), remaining) : null;
        const signal = controller ? controller.signal : Number.isFinite(remaining) ? AbortSignal.timeout(remaining) : undefined;
        let data;
        try {
            const response = await fetch(target, {credentials: "include", redirect: "error", cache: "no-store", signal});
            if (Date.now() >= cardDeadline) break;
            if (requireCurrentRoster && response.status === 401) return {status: "sign_in_required"};
            if (!response.ok) continue;
            const body = await response.json();
            if (Date.now() >= cardDeadline) break;
            if (requireCurrentRoster && body.retcode === -100) return {status: "sign_in_required"};
            if (body.retcode !== 0 || !body.data) continue;
            data = body.data;
        } catch { continue; }
        finally { if (timer !== null) clearTimeout(timer); }
        if (section === "profile" && typeof data.main_land_name === "string") {
            const label = value => typeof value === "string" && value.trim() && [...value.trim()].length <= 200 &&
                !/[\u0000-\u001f\u007f]/u.test(value.trim()) ? value.trim() : undefined;
            facts.profile = {planet: label(data.main_land_name), galaxy: label(data.galaxy_name),
                             level: count(data.level), tree_level: count(data.planet_tree_level),
                             active_days: count(data.cumulative_login_days)};
            const activity = {
                registered_at: activityTime(data.register_time),
                last_login_at: activityTime(data.last_login_time),
                online_at_observation: typeof data.is_online === "boolean" ? data.is_online : undefined
            };
            if (Object.values(activity).some(value => value !== undefined)) facts.profile.activity = activity;
        }
        if (section === "omnidex" && Array.isArray(data.npc_list)) npcs = data.npc_list;
        if (section === "omnidex" && data.codex) {
            const codex = data.codex;
            facts.omnidex = {collected: count(codex.total_progress?.cur), total: count(codex.total_progress?.total),
                             score: count(codex.codex_score), recent_score: count(codex.most_recent_score),
                             recent_achievement_score: count(data.achievement?.most_recent_score)};
            if (Array.isArray(codex.list)) {
                const rows = codex.list.filter(row => row && typeof row === "object").map(row => ({
                    type_id: count(row.codex_type), collected: count(row.cur), total: count(row.total)
                }));
                if (!codex.list.length || rows.length) facts.omnidex.categories = rows;
            }
        }
    }
    if (Date.now() >= readDeadline) return {status: "reader_timed_out"};
    if (displayedUID() !== uid || cardRequests().server !== server) return {status: "card_changed"};
    if (npcs || facts.omnidex || facts.profile) {
        const roster = residents(npcs ?? []);
        if (roster) facts.neighbors = roster;
    }
    if (!Object.keys(facts).length) return {status: "unavailable"};
    const result = {status: "ok", reading: {role: {uid, server}, source: "HoYoLAB Planet Card",
                                           observed_at: new Date().toISOString(), facts}};
    if (checkIn && expected && facts.profile && facts.omnidex) {
        // The account-level event read does not identify a planet. Use only a fresh,
        // matching Card in this same document, and recheck its selection after the GET.
        if (permitRequest && !await permitRequest()) return {status: "interrupted"};
        if (displayedUID() !== uid || cardRequests().server !== server) return {status: "card_changed"};
        result.checkIn = await readEventStatus(checkIn);
        if (displayedUID() !== uid || cardRequests().server !== server) return {status: "card_changed"};
    }
    return result;

    async function readEventStatus({page, info, event}) {
        try {
            const entry = new URL(page);
            const events = new URLSearchParams(entry.hash.split("?")[1]).getAll("act_id");
            if (entry.origin !== origin || entry.pathname !== "/planet/mx-community/signin/index.html"
                || events.length !== 1 || events[0] !== event
                || !event || info !== "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info") {
                return {status: "no_complete_observation"};
            }
            const url = new URL(info);
            url.search = new URLSearchParams({act_id: event, lang: "en-us"});
            const remaining = Math.min(6000, readDeadline - Date.now());
            if (remaining <= 0) return {status: "no_complete_observation"};
            const response = await fetch(url.href, {
                method: "GET", credentials: "include", cache: "no-store", redirect: "error",
                headers: {"x-rpc-signgame": "hyg"}, signal: AbortSignal.timeout(remaining)
            });
            if (Date.now() >= readDeadline) return {status: "no_complete_observation"};
            if (response.status === 401) return {status: "sign_in_required"};
            if (!response.ok) return {status: "no_complete_observation"};
            const envelope = await response.json();
            if (Date.now() >= readDeadline) return {status: "no_complete_observation"};
            if (envelope.retcode === -100) return {status: "sign_in_required"};
            const data = envelope.data;
            if (envelope.retcode !== 0 || typeof data?.is_sign !== "boolean"
                || !Number.isSafeInteger(data.total_sign_day) || data.total_sign_day < 0) {
                return {status: "no_complete_observation"};
            }
            return {status: "ok", checked_in: data.is_sign, days_claimed: data.total_sign_day};
        } catch {
            return {status: "no_complete_observation"};
        }
    }
}
const permitRequest = typeof permissionHandler === "string"
    ? () => window.webkit.messageHandlers[permissionHandler].postMessage(null)
    : null;
return JSON.stringify(await readDisplayedCard(expectedRole, typeof retainedCard === "boolean" && retainedCard, null, Date.now() + 18000, permitRequest));
