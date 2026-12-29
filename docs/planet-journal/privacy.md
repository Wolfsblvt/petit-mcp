# Dear Little Planet privacy and data

## Meaning

This page describes what Dear Little Planet stores and sends on iPhone and iPad, and how to manage it. Earlier development builds use the name Planet Journal. The standalone app has no app account and uses no companion-operated server for its journal. The separately hosted MCP and its connected assistants have their own data handling.

## What stays on your device

Your journal holds the pages, original pictures, unfinished drafts, plans, bag counts, and dated game readings you choose to keep. Pictures can be read on your device for visible words and, with a supported on-device model, scene descriptions. The Share extension leaves a local copy for the app to review. It does not send the batch to a server. A saved original can include capture metadata and visible names or account details.

The temporary Share inbox is excluded from device backups. The saved journal, original pictures, drafts and readings can be included in regular backups according to your device settings. [Apple’s file storage guidance](https://developer.apple.com/documentation/foundation/using-the-file-system-effectively)

**Just for you** excludes a page from assistant recall. Earlier builds label the same choice **Keep just for me**. The page still lives in the journal. Only you can include it in a book from **Make a keepsake**. Sprout’s book review leaves it out. The phone makes the file locally. Your choice in the system share sheet determines who receives the copy, including original picture metadata. Signing in to the game, using an optional cloud assistant, sending a copy to a companion or exporting a file is a separate choice. Dear Little Planet does not include advertising or analytics in the app.

## What shows outside the app

Widgets and notifications can be read by anyone who sees your screen. The app shows them only after you add the widget or turn on the alert.

- **Your next step** shows step titles from your plan on the Home Screen or the Lock Screen. While the phone is locked, the Lock Screen follows your iPhone’s setting for hiding widget details.
- **Your planet** shows an illustrated globe with the landmark you chose.
- **Reminders and price alerts** name the occasion, the crop and its price, or the time your home shop’s bids end. Choose whether notifications show previews in your iPhone’s notification settings.
- **iPhone Search** finds your saved pages while **Show journal in iPhone Search** is on. Swipe down on the Home Screen and search for words from a page, its title or its place. The app supplies page previews and named places to Apple’s on-device search index, with protection while the phone is locked. Pages marked **Just for you**, drafts and cards you haven’t saved stay out. Turn the switch off in **My journal → Journal settings** to remove results from every journal. Your saved pages stay in the app.

Widgets and notifications do not show your journal notes or game account details. Siri and Shortcuts can speak or show an answer when you run a Dear Planet shortcut, and Apple handles your spoken request. [Ask Siri, Dictation and privacy](https://www.apple.com/legal/privacy/data/en/ask-siri-dictation/)

## When the app connects

When Ask answers without Apple Intelligence, it matches your question on the device. Miracle Parade gets only public catalogue requests, such as a public recipe or item address, a table, or a guide topic. Your question, journal, bag and game records stay on the phone.

Signing in to the game is your choice. Dear Little Planet is an independent fan project that HoYoverse has not reviewed or approved, and we don’t know how HoYoverse would judge it. [Is this official, and is my game account safe?](support.md#is-this-official-and-is-my-game-account-safe)

| When you use | Who receives the request and why |
| --- | --- |
| Planet Card, Starmigo or web check-in | HoYoverse serves the game pages. You sign in on its pages and your session stays in the app’s website data. The journal saves readings you choose to keep. While you use the app, it can save a newer Card for a selected connected planet only when HoYoverse shows the matching UID and region. Market checks reuse your sign-in and saved board choices when **Allow live price checks** is on. In personal Sprout chat, a live web check-in question can read the signed-in account’s current status without replacing your last reviewed account reading. [HoYoverse privacy policy](https://planet.hoyoverse.com/en-us/home?terms=privacy) |
| Community guides | Miracle Parade receives the public catalogue request, such as a recipe or creature lookup. Its requests do not include your HoYoverse sign-in. [Miracle Parade API terms](https://github.com/ptrlrd/miracle-parade/blob/main/API_TERMS.md) |
| Apple Private Cloud Compute | Apple receives the cloud conversation, tool instructions and results used to answer it. The ordinary on-device chat is a separate conversation. [Apple Private Cloud Compute security guide](https://security.apple.com/documentation/private-cloud-compute/) |
| OpenAI or Claude API chat | The provider you choose receives your API key for authentication and the messages, conversation context, tool instructions and results needed for the request. If you choose to retain the key, the app saves it in this device’s Keychain. [OpenAI API data controls](https://developers.openai.com/api/docs/guides/your-data) · [Anthropic commercial data retention](https://privacy.claude.com/en/articles/7996866-how-long-do-you-store-my-organization-s-data) |
| Companion MCP | In a build configured for this connection, on iOS 17.4 or later, the companion you select checks your sign-in and workspace. The phone keeps the authorization in its Keychain. Connecting does not upload your journal. If you choose **Send a copy to companion** and confirm **Send this copy**, that workspace receives the page content, its planet UID and server when it belongs to a planet, and the selected original pictures with their metadata. Pages marked **Just for you** cannot be sent this way. |

After you review and keep a connected Planet Card, the app can check for a newer one while you use Dear Planet. The first Card you keep turns on checks throughout the app if there’s no existing choice. Older settings can allow checks in visits and chat even when app-wide checks are off. To stop foreground checks, open **Reading refresh settings** in the **Connection** menu (**Planet** on the compact toolbar) and turn off **Keep Planet Card current while using Dear Planet**. If it’s already off and you see **Pause all foreground Card checks**, use that button. This also stops Sprout from checking the Card during a chat, and a check already under way won’t save its result. You keep your sign-in and saved readings and can still refresh the Card yourself.

**Allow background reading checks** is a separate choice and stays off until you turn it on. It lets the app request a short background opportunity from iOS. During that opportunity it uses the same game sign-ins and source permissions to check the chosen connected Card and opted-in Market. It records the last background opportunity locally. Turning it off cancels future requests and prevents a pending background result from being saved. These checks do not send the readings to a cloud assistant.

Cloud conversations start with public guides. **Include this journal** can also send saved or live tool results, such as planet identifiers, activity times, inventory, notes, buyer codes or account-level web check-in status and claim count from the personal journal. Details you type into a message go with that message even when this option is off. The receiving provider determines its handling and retention.

## Keep, share or remove a copy

- Use **Delete page**, remove a picture, or discard an unfinished draft inside its journal. To remove an imported or connected planet, open **Manage saved data** in the **Connection** menu (**Planet** on the compact toolbar) and check its source before deleting it. [Remove saved data](saved-data.md#switch-accounts-or-remove-local-data)
- Use **Clear game website sign-ins** in the same menu to remove game website data and the saved check-in and stop automatic Card, Market and background checks. Delete any saved planet or shop history separately. [Switch accounts](saved-data.md#switch-accounts-or-remove-local-data)
- To remove an API key from the device, use **Forget saved key** in API chat. To revoke it or manage data already sent, use the provider’s account controls.
- **Disconnect** in **Companion MCP** removes the saved connection and authorization from this device. Manage any page copies you sent in the receiving workspace.
- Files exports and shares make separate copies. Check the destination and who can open them. For example, a file in iCloud Drive uses your Files provider, and a postcard shared to another app uses that app. Manage those copies and any original Photos or Files items where they live.

For a private question about your data, email Wolfsblvt Works or use its contact form and mention Dear Little Planet. Share only the information needed to answer your question. If you read this guide on GitHub, GitHub handles requests for that copy. [Email](mailto:legal@wolfsblvt.works) · [Contact form](https://contact.wolfsblvt.works/) · [GitHub privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement) · [Dear Little Planet support](support.md)
