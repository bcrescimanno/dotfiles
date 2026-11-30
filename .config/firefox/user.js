// Managed by dotfiles (home/firefox.nix). Copied into every Firefox profile.
// These opt extra preferences into Firefox Sync, which syncs only its own short
// list by default. Sync ignores an incoming preference unless the receiving
// machine has the opt-in too, so every machine needs this file. Values are
// deliberately not set here: user.js is re-applied at every start, so a value
// would undo each change made in the UI.
user_pref("services.sync.prefs.sync.browser.uiCustomization.state", true);
user_pref("services.sync.prefs.sync.browser.toolbars.bookmarks.visibility", true);
user_pref("services.sync.prefs.sync.browser.uidensity", true);
user_pref("services.sync.prefs.sync.sidebar.main.tools", true);
user_pref("services.sync.prefs.sync.sidebar.visibility", true);
