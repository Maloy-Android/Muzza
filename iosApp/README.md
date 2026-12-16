# Muzza for iOS

The iOS app uses the shared InnerTube client and an iOS SQLDelight database. Library songs, albums, artists, playlists, listening history, and lyrics are stored locally. Opened album, artist, and playlist pages and their loaded tracks are also stored in SQLite; synchronized album and playlist contents are filled in the background. These pages load stored data first and can be refreshed from YouTube.

Listening statistics, including local tracks and playlist associations, are stored in SQLite and aggregated for the selected period. On upgrade, the previous statistics and recent-play timestamps are imported transactionally; the old preferences are removed only after the import succeeds. Existing SQLite history is retained separately: older database events cannot be matched reliably to the previous statistics, so they are not added a second time to those counts. The previous statistics contained at most 2,000 plays; older database-only history remains visible in History but cannot be reconstructed in past statistics without guessing. New plays are recorded in both history and statistics together. Playlist IDs are retained with new playlist queues; when a queue has no source ID, including an older restored queue, the previous title-based association remains.

If saving a play fails, Muzza reports the error and retries while it remains open; a play is not durable until the database write succeeds.

## Build and verification

Use macOS on Apple silicon with Xcode, an iOS simulator, and JDK 21. Open `iosApp.xcodeproj` and build the `iosApp` scheme; its build phase compiles the shared Kotlin framework. The iOS GitHub Actions workflow runs the shared iOS simulator tests and Swift media checks, then builds a signed IPA when signing credentials are configured.

## Account and offline audio

YouTube sign-in uses an isolated web view; the session is verified and stored in the device Keychain. A previously verified profile can be restored without a network connection. Google may reject sign-in in an embedded web view, in which case a session cookie from the user's own account can be entered on the device. Never put cookies in source code or share them with another person.

The YouTube Music library can be browsed separately from the on-device library. Liked-song changes can be sent to YouTube when the account sync setting is enabled. Album, artist, and playlist saves currently remain on the device.

Stored collection metadata is available offline; audio requires a downloaded or cached file. Home recommendations, search, streaming, radio, and synchronization still require a network connection. Downloads are stored in the app's Application Support directory. Keep the app open during a download; background download scheduling is not implemented. Lyrics are requested from LRCLIB or KuGou when needed and stored locally.

The iOS version does not yet include every Android feature, including background downloads, full two-way library synchronization, ListenTogether, Spotify import, Discord integration, and advanced audio effects.
