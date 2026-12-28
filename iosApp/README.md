# Muzza for iOS

The iOS app uses the shared InnerTube client and an iOS SQLDelight database. Library songs, albums, artists, playlists, listening history, and lyrics are stored locally. Opened album and playlist pages and their loaded tracks are also stored in SQLite; synchronized album and playlist contents are filled in the background. These pages load stored data first and can be refreshed from YouTube.

Listening statistics, including local tracks and playlist associations, are stored in SQLite and aggregated for the selected period. On upgrade, the previous statistics and recent-play timestamps are imported transactionally; the old preferences are removed only after the import succeeds. Existing SQLite history is retained separately: older database events cannot be matched reliably to the previous statistics, so they are not added a second time to those counts. The previous statistics contained at most 2,000 plays; older database-only history remains visible in History but cannot be reconstructed in past statistics without guessing. New plays are recorded in both history and statistics together. Playlist IDs are retained with new playlist queues; when a queue has no source ID, including an older restored queue, the previous title-based association remains.

If saving a play fails, Muzza reports the error and retries while it remains open; a play is not durable until the database write succeeds.

## Build and verification

Use macOS on Apple silicon with Xcode, an iOS simulator, and JDK 21. Open `iosApp.xcodeproj` and build the `iosApp` scheme; its build phase compiles the shared Kotlin framework. The iOS GitHub Actions workflow builds a signed IPA when signing credentials are configured; it does not run the simulator tests or Swift media checks.

Run the focused playlist overlay storage tests from the repository root with:

```sh
swiftc iosApp/iosApp/Storage/MuzzaPlaylistOverlayStore.swift iosApp/Tests/PlaylistOverlay/main.swift -o iosApp/Tests/playlist-overlay-tests
iosApp/Tests/playlist-overlay-tests iosApp/Tests/playlist-overlay-data
rm iosApp/Tests/playlist-overlay-tests
```

## Account and offline audio

YouTube sign-in uses an isolated web view; the session is verified and stored in the device Keychain. A previously verified profile can be restored without a network connection. Google may reject sign-in in an embedded web view, in which case a session cookie from the user's own account can be entered on the device. Never put cookies in source code or share them with another person.

The YouTube Music library can be browsed separately from the on-device library. Liked-song changes can be sent to YouTube when the account sync setting is enabled. Album, artist, and playlist saves currently remain on the device.

Tracks added to a non-editable YouTube playlist, or to an editable YouTube playlist while signed out, are stored on this device and shown alongside the original tracks; they do not change the original playlist. Duplicate checks load the original playlist, including continuation pages. Batch additions can reuse a complete snapshot for up to 30 seconds from the start of its fetch; changes elsewhere during that time may not be detected. If the original cannot be checked, adding anyway requires confirmation. Custom playlist covers are also stored on this device. These local changes are not synced to other devices.

Stored album and playlist pages are available offline. Page snapshots are scoped to the account and content language; completed album data can also be recovered from the local library database. Artist and browse pages require a network connection, though saved artist headers remain in the library. Only pages already loaded are available. Audio requires a downloaded or cached file. Home recommendations, search, streaming, radio, and synchronization still require a network connection. Downloads are stored in the app's Application Support directory. Keep the app open during a download; background download scheduling is not implemented. Lyrics are requested from LRCLIB or KuGou when needed and stored locally.

The privacy setting can hide the app while its screen is recorded or mirrored and in the app switcher. iOS does not provide an API for blocking screenshots.

Discord Rich Presence is experimental and uses an unofficial account-token connection, which may violate Discord's rules and risk account restrictions. The token is entered on the device and stored separately in Keychain; never share it with another person. Track artwork is not sent to an external image-proxy service. Background connection reliability and Discord compatibility require testing on a device.

The iOS version does not yet include every Android feature, including background downloads, full two-way library synchronization, and advanced audio effects. Listen Together synchronization requires testing with another device.
