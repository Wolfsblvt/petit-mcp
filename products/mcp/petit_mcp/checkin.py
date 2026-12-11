"""Read Petit Planet's HoYoLAB web check-in calendar and optional account status."""

import asyncio

import genshin

from . import account

PAGE = ("https://act.hoyolab.com/planet/mx-community/signin/index.html"
        "#/pages/index?act_id=e202611201450041&biz=planet")


async def overview(client, history_limit: int) -> dict:
    """Keep the public calendar available when the account session is absent or expired."""
    calendar_client = genshin.Client(game=genshin.Game.PETIT_PLANET)
    tasks = {"calendar": account.read(calendar_client.get_monthly_rewards())}
    if client:
        tasks["today"] = account.read(client.get_reward_info())
        if history_limit:
            tasks["history"] = account.read(client.claimed_rewards(limit=history_limit))
    sections = dict(zip(tasks, await asyncio.gather(*tasks.values()), strict=True))
    calendar_status, rewards = sections["calendar"]
    today_status, today = sections.get("today", ("not_connected", None))
    history_status, claimed = sections.get("history", ("not_connected" if history_limit else "not_requested", None))
    statuses = [status for status, _ in sections.values()]
    status = "ok" if all(s == "ok" for s in statuses) else "partial" if "ok" in statuses else "unavailable"
    return {"status": status, "source": "HoYoLAB Petit Planet web check-in", "page": PAGE,
            "observed_at": account.now(), "calendar_status": calendar_status,
            "calendar": [{"claim_number": index, "name": item.name, "amount": item.amount}
                         for index, item in enumerate(rewards, 1)] if rewards is not None else None,
            "today_status": today_status,
            "today": {"checked_in": today.signed_in, "days_claimed": today.claimed_rewards} if today is not None else None,
            "history_status": history_status,
            "history": [{"name": item.name, "amount": item.amount, "claimed_at": item.time.isoformat()}
                        for item in claimed] if claimed is not None else None,
            "coverage": "Reward numbers follow the monthly web check-in sequence. In-game daily tasks have separate progress."}
