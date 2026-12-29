// Each chapter starts at a Markdown heading ID and runs until the next listed
// heading in that file. Keep the GitHub headings when adding website chapters.
export const chapters = {
  "README.md": [
    ["start-here", "first-visit", "Find your way around"],
    ["take-a-little-outing", "take-an-outing", "Take a little outing"],
    ["send-an-invitation", "invitations", "Send an invitation or postcard"],
    ["add-a-game-screenshot", "add-screenshots", "Add game screenshots"],
    ["review-a-batch", "review-screenshots", "Review an imported batch"],
    ["keep-a-page", "keep-a-page", "Write and save journal pages"],
    ["find-and-compare-pictures", "find-pictures", "Find and compare pictures"],
    ["save-with-sprout", "save-with-sprout", "Save a memory with Sprout"],
    ["keep-a-place", "keep-a-place", "Remember a place on your planet"],
    ["take-your-pages-to-another-device", "change-phones", "Change phones"],
    ["make-a-book-to-keep-or-share", "make-a-book", "Make a keepsake book"],
    ["try-a-first-visit-offline", "sample-planet", "Try the sample planet"],
    ["explore-the-guides", "game-guides", "Look up game mechanics and events"],
    ["calendar-reminders", "reminders-and-shortcuts", "Set reminders and use Shortcuts"],
    ["plan-the-first-move-on-your-phone", "first-move", "Plan a first move"],
    ["pick-up-where-you-left-off", "resume-a-goal", "Pick up where you left off"],
    ["plan-your-time", "plan-your-time", "Plan the time you have"],
    ["ask-the-journal", "ask-the-journal", "Ask the journal offline"],
    ["chat-on-this-device", "chat-with-sprout", "Choose how to chat with Sprout"],
  ],
  "saved-data.md": [
    ["connect-a-planet-or-import-readings", "connect-a-planet", "Connect a planet or import readings"],
    ["follow-progress-over-several-visits", "compare-readings", "See what changed on your planet"],
    ["switch-accounts-or-remove-local-data", "manage-saved-data", "Switch accounts or remove saved data"],
    ["move-a-planet-or-play-plan", "move-a-play-plan", "Move a planet or play plan"],
    ["transfer-to-the-desktop-companion", "desktop-transfer", "Transfer records to the desktop companion"],
  ],
  "cooking-and-crafting.md": [
    ["make-room-in-a-full-bag", "make-room-in-your-bag", "Make room in your bag"],
    ["discover-a-dish", "cooking", "Discover a dish or see what you can cook"],
    ["plan-chef-progress-or-identify-a-quest-dish", "chef-progress", "Plan Chef progress or identify a quest dish"],
    ["save-a-recipe-or-a-craft", "save-a-recipe", "Save a recipe or a craft"],
    ["find-and-count-ingredients", "count-ingredients", "Find and count ingredients"],
    ["pack-gifts-and-several-recipes", "pack-recipes-and-gifts", "Pack gifts and several recipes"],
    ["pass-the-bowl", "pass-the-bowl", "Pass a recipe to a friend"],
  ],
  "crops-and-bids.md": [
    ["compare-prices-and-plan-a-sale", "sell-crops", "Sell crops and compare bids"],
    ["price-the-surplus-in-your-bag", "price-your-surplus", "Price the surplus in your bag"],
    ["check-prices-and-stock-over-time", "price-history", "Check price and stock history"],
    ["reminders-and-price-watches", "price-watches", "Watch a crop price"],
    ["crop-care-and-seed-shopping", "grow-crops", "Grow crops and shop for seeds"],
    ["dye-your-hair", "dye-and-flowers", "Dye your hair or grow a flower"],
  ],
  "tasks-and-neighbors.md": [
    ["match-daily-tasks", "daily-tasks", "Match daily tasks and save a checklist"],
    ["season-of-snowfall", "season-of-snowfall", "Plan for the Season of Snowfall"],
    ["whose-friendship-should-i-raise-first", "friendship-and-time-off", "Plan friendship time and days off"],
    ["have-a-friend-over", "invite-a-neighbor", "Invite a friend or plan a move-in"],
    ["plan-a-neighbor-visit", "neighbor-visits", "Plan a Neighbor visit"],
    ["plan-gifts-for-neighbors", "neighbor-gifts", "Plan gifts for Neighbors"],
    ["pack-a-round", "pack-a-gift-round", "Pack a gift round"],
    ["who-would-like-this", "choose-a-gift", "Choose a gift"],
    ["memos-and-unlocks", "daily-reset", "Check Memos, reset times and web rewards"],
  ],
  "omnidex.md": [
    ["choose-a-category", "omnidex", "Choose an Omnidex category"],
    ["keep-a-wanted-list", "keep-a-wanted-list", "Keep a wanted list"],
    ["start-with-a-hint", "identify-a-sighting", "Identify a sighting without spoiling it"],
    ["what-can-i-catch", "plan-a-catch", "Find what you can catch"],
    ["check-the-next-reward", "check-rewards", "Check the next reward"],
  ],
  "privacy.md": [["what-stays-on-your-device", "privacy", "Privacy and data"]],
  "support.md": [["is-this-official-and-is-my-game-account-safe", "support", "Support"]],
};

// Help pages that exist in another language, under docs/planet-journal/<language>/.
// Every page there keeps the English page's path on the website, after /<language>/.
export const translations = {
  de: {
    pages: { "privacy.md": ["privacy", "Datenschutz und Daten"], "support.md": ["support", "Hilfe"] },
    description: (title) => `${title} für Dear Little Planet auf iPhone und iPad.`,
  },
};

// Words around the page text.
export const pageWords = {
  en: {
    skip: "Skip to content", main: "Main", project: "Project", onThisPage: "On this page",
    guide: "Player guide", support: "Support", privacy: "Privacy and data", source: "Source on GitHub",
    by: "An independent fan project by", independent: "Not affiliated with HoYoverse.", language: "English",
  },
  de: {
    skip: "Zum Inhalt", main: "Hauptmenü", project: "Projekt", onThisPage: "Auf dieser Seite",
    guide: "Anleitung (Englisch)", support: "Hilfe", privacy: "Datenschutz und Daten", source: "Quellcode auf GitHub",
    by: "Ein unabhängiges Fanprojekt von", independent: "Gehört nicht zu HoYoverse.", language: "Deutsch",
  },
};

// Task order in the website index can differ from the order of the source.
export const guideGroups = [
  ["Start your first visit", ["sample-planet", "first-visit", "connect-a-planet", "compare-readings"]],
  ["Plan a day on your planet", ["first-move", "plan-your-time", "resume-a-goal", "take-an-outing", "daily-tasks", "season-of-snowfall", "daily-reset", "game-guides", "reminders-and-shortcuts"]],
  ["Keep and share memories", ["add-screenshots", "review-screenshots", "keep-a-page", "find-pictures", "save-with-sprout", "keep-a-place", "invitations", "make-a-book"]],
  ["Cook, craft and sell", ["cooking", "chef-progress", "save-a-recipe", "count-ingredients", "make-room-in-your-bag", "pack-recipes-and-gifts", "pass-the-bowl", "sell-crops", "price-your-surplus", "price-history", "price-watches", "grow-crops", "dye-and-flowers"]],
  ["Visit Neighbors and bring gifts", ["neighbor-visits", "neighbor-gifts", "choose-a-gift", "pack-a-gift-round", "invite-a-neighbor", "friendship-and-time-off"]],
  ["Explore the Omnidex", ["omnidex", "keep-a-wanted-list", "identify-a-sighting", "plan-a-catch", "check-rewards"]],
  ["Use Sprout or ask offline", ["ask-the-journal", "chat-with-sprout"]],
  ["Move or manage your data", ["change-phones", "move-a-play-plan", "desktop-transfer", "manage-saved-data"]],
];
