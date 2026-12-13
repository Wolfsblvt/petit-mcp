// Runs on request in WebKit's isolated client world on the official Planet Card.
// Only return the progress and dated activity fields shown in the review.
async function readDisplayedCard() {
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
    const base = "/event/game_record_hyg/api/hyg/";
    const sections = new Map([[base + "role/basicInfo", "profile"], [base + "index", "omnidex"]]);
    const hosts = new Set(["https://sg-act-public-api.hoyolab.com", "https://sg-act-public-api.hoyoverse.com"]);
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
    if (regions.size !== 1) return {status: "no_region"};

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
    const facts = {};
    for (const [section, target] of resources) {
        let data;
        try {
            const response = await fetch(target, {credentials: "include", redirect: "error", cache: "no-store"});
            if (!response.ok) continue;
            const body = await response.json();
            if (body.retcode !== 0 || !body.data) continue;
            data = body.data;
        } catch { continue; }
        if (section === "profile" && typeof data.main_land_name === "string") {
            facts.profile = {level: count(data.level), tree_level: count(data.planet_tree_level),
                             active_days: count(data.cumulative_login_days)};
            const activity = {
                registered_at: activityTime(data.register_time),
                last_login_at: activityTime(data.last_login_time),
                online_at_observation: typeof data.is_online === "boolean" ? data.is_online : undefined
            };
            if (Object.values(activity).some(value => value !== undefined)) facts.profile.activity = activity;
        }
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
    if (displayedUID() !== uid) return {status: "card_changed"};
    if (!Object.keys(facts).length) return {status: "unavailable"};
    const [server] = regions;
    return {status: "ok", reading: {role: {uid, server}, source: "HoYoLAB Planet Card",
                                     observed_at: new Date().toISOString(), facts}};
}
return JSON.stringify(await readDisplayedCard());
