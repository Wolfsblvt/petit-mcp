// This function runs only in the official Starmigo page's isolated world.
async function readStarmigo(page, api) {
    const expected = new URL(page);
    if (location.origin !== expected.origin || location.pathname !== expected.pathname) {
        return {status: "no_complete_observation"};
    }

    async function read(path) {
        const response = await fetch(api + path, {
            method: "GET", credentials: "include", cache: "no-store", redirect: "error",
            referrerPolicy: "origin", signal: AbortSignal.timeout(6000)
        });
        if (response.status === 401) return {status: "sign_in_required"};
        if (!response.ok) return {status: "no_complete_observation"};
        const envelope = await response.json();
        if (envelope.retcode === -100) return {status: "sign_in_required"};
        if (envelope.retcode !== 0 || !envelope.data) return {status: "no_complete_observation"};
        return {status: "ok", data: envelope.data};
    }

    function item(row) {
        const id = row.item_id;
        const price = row.price;
        return {
            item_id: typeof id === "string" || Number.isSafeInteger(id) ? id : null,
            name: typeof row.name === "string" ? row.name : null,
            price: Number.isSafeInteger(price) && price >= 0 ? price : null,
            price_multiplier: Number.isFinite(row.price_multiplier) ? row.price_multiplier : null
        };
    }

    function refreshEnd(value) {
        const parsed = typeof value === "string" && /^[0-9]+$/.test(value) ? Number(value) : value;
        return Number.isSafeInteger(parsed) && parsed > 0 && parsed <= 253402300799 ? parsed : null;
    }

    const home = await read("/shop/home");
    if (home.status !== "ok") return home;
    if (!Array.isArray(home.data.crops)) return {status: "no_complete_observation"};
    const shop = {};
    for (const [section, timer] of [["crops", "crop"], ["seeds", "seed"], ["goods", "goods"]]) {
        const rows = home.data[section];
        if (Array.isArray(rows)) shop[section] = rows.filter(row => row && typeof row === "object").map(item);
        shop[timer + "_countdown"] = {refresh_end_time: refreshEnd(home.data[timer + "_countdown"]?.refresh_end_time)};
    }
    if (typeof home.data.crop_price_from_muip === "boolean") {
        shop.crop_price_from_muip = home.data.crop_price_from_muip;
    }

    const result = {status: "ok", shop};
    await Promise.all(["Crop", "Seed"].map(async type => {
        try {
            const board = await read("/market/list?type=" + type + "&filter_item_id=0&game_biz=hyg_global&lang=en-us");
            if (board.status !== "ok" || !Array.isArray(board.data.entries)) return;
            result[type.toLowerCase() + "_list"] = {
                entries: board.data.entries.filter(row => row?.item && typeof row.item === "object").map(row => ({
                    item: item(row.item),
                    visit_code: typeof row.visit_code === "string" ? row.visit_code : null,
                    stale_period: typeof row.stale_period === "boolean" ? row.stale_period : null
                })),
                page_size: Number.isSafeInteger(board.data.page_size) ? board.data.page_size : null,
                cur_refresh_end_time: refreshEnd(board.data.cur_refresh_end_time)
            };
        } catch {
            // A failed board has no bearing on the home display or the other board.
        }
    }));
    return result;
}
