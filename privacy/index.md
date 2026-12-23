---
title: Privacy Policy
---

# Privacy Policy

*Last updated: 22 December 2026*

Navinx is a music player for your own Navidrome or Subsonic server. It's built to keep your data between you and your server.

## What Navinx collects

**Nothing.** Navinx has no accounts of its own, no analytics, no advertising and no tracking. The developer doesn't receive any of your data, with one exception that follows from how Navinx works: it sends your data to the server you sign in to, so on a server the developer runs (the demo server used for Apple's review, or the developer's own) the developer, as that server's owner, receives what any server's owner receives (below, "Your music server").

## Your music

Navinx doesn't supply, sell or host any music. It plays what is on the server you connect it to, and nothing else. You are responsible for having the right to every recording on that server: music you bought, ripped from discs you own, made yourself, or that is freely licensed. **Navinx is not meant for music that was obtained illegally and must not be used with it.** The developer has no view of, and no control over, what is on anyone else's server.

## Your music server

Navinx connects to the server addresses you enter. It sends your server what it needs to work: your login, what you browse and search, what you play (so your server can count plays), requests for the first seconds of songs you are likely to play next (so that they start at once), and any changes you make, such as favorites, ratings and playlists. All of that lives on your server, under the control of whoever runs it.

Navinx also asks the same address for a few things only an add-on on that server can answer (below): a sign-in for the add-on, whether the server approves devices (on an `https` address), and the levels for Now Playing's equalizer, for the song playing and the next few. These carry your login as a token made from your password, never the password itself. A server without an add-on refuses them, and nothing more is sent.

**Pictures.** Covers, artist pictures and the pictures in your server's tab (below) are loaded from the address your server gives for each. Usually that is your server itself, but a server may give any `http` or `https` address, on another host. Navinx then loads the picture straight from that address, so that host sees your device's IP address and which picture was asked for (unencrypted, if the address is `http`). Pictures may be kept in Navinx's picture cache on your iPhone or Mac.

**An extra tab from your server.** If your server's owner runs an add-on for Navinx, your account may see an extra tab with the screens it sends. The tab is open-ended: its owner decides what it offers and is responsible for it, and Navinx only draws it. What you type and tap there, and, while your account has the tab, what you type in Search, goes to your server, at the same address, with your login (a token made from your password, never the password itself). Navinx doesn't send it anywhere else.

**Proof that the app is genuine (App Attest).** Only if your server's add-on asks for it, Navinx proves to that server that it is the real app on a real iPhone, using Apple's App Attest. A Mac doesn't offer App Attest to Navinx, so there it is never used. The device makes a key that never leaves it and asks Apple to certify that key. This happens when you sign in to the add-on and the server asks for a new key: the first time, again if the server no longer knows the key your device holds or didn't keep a new one, and again if your device reports that its key is no longer valid (for example after a restore onto another device). If your server also approves devices and asks for it there, one more key is certified each time you send a request for approval. Each time, Apple receives the public half of the new key and a one-way fingerprint of what it is for (the server's one-time challenge and your user name; at device approval, the invite's code, your user name and the device's public key), which can't be turned back into any of them; and, as with any Apple service, Apple knows the request comes from Navinx on an Apple device. Your server receives Apple's certificate each time, and then a signature made on the device each time you sign in to the add-on. Nothing of your account, your server or your music goes to Apple. If your server doesn't ask, App Attest is never used.

**Resume Across Devices.** So that another device can pick up where you stopped, Navinx saves your queue and your place in the song on your server. You can switch this off in Settings → Playback.

**Device approval.** Some servers only let in devices their owner has approved. If yours asks, Navinx sends that server, with your request:

- the code from your invite;
- a name for the device (you can edit it);
- your iPhone's or Mac's model (an identifier such as `iPhone18,1` or `Mac16,1`) and its iOS or macOS version;
- the app's version;
- an ID made for this installation of Navinx (random, made once, and not taken from the device);
- a certificate request, which carries the public half of a key made on your iPhone or Mac (the private half never leaves it);
- if the server asks for it, Apple's App Attest certificate (above).

These go to the server for its owner to approve. The server answers with a certificate that Navinx then shows to that server, at that address, only. Later, when the certificate is due for renewal, Navinx sends that server a new certificate request for the same key.

**The knock.** Only for a server that says it takes knocks, Navinx looks up that server's DNS TXT record (through your device's DNS resolver) and sends the server a small UDP packet, a knock, before connecting. Nothing goes anywhere but your server and your DNS resolver.

## Stored on your iPhone or Mac

Navinx keeps these on your iPhone or Mac:

- your saved servers (address, user name, name) and your settings, including your answer about LRCLIB (below);
- the servers' passwords, in the Keychain;
- if a server approves devices: the device's key and certificate (Keychain) and the state of its request;
- if a server's add-on uses App Attest: the ID of the key the system holds for it (Keychain);
- if you sign in to Spotify to import: the permission Spotify gives Navinx to read your library (Keychain), and the Client ID, if you pasted your own;
- if the import leaves music your server doesn't have: the Missing Music list (song, artist and album names, and where they belong) and, if it goes to your server (below), a code worked out from what was last sent, and when;
- the ID made for this installation (sent only with a device approval request, and as a code worked out from it with the Missing Music list, below);
- the play queue and your place in the song, and plays not yet sent to your server;
- a copy of your library's list of albums, artists and playlists, cached pictures, the equalizer's levels, and the first seconds of songs you are likely to play next (for about a week after they were last used);
- when you last started each playlist on this device, for the "Recently played" order;
- music you download for offline listening, with its covers and its lyrics;
- your listening history, used for Listening History, recommendations and your year in review, all worked out on the device;
- the names of your albums, artists and playlists in the system's own search (Spotlight) and for Siri;
- for Navinx's widgets: the song playing, your recently played albums and your playlists' names, with their covers.

**Backups.** Downloads are kept out of iCloud and computer backups. The copy of your library, the cached pictures, the equalizer's levels and the songs' first seconds are a cache, which iOS doesn't back up (on a Mac, they sit in the app's Caches folder). The Keychain entries (passwords, the device's key and certificate, the App Attest key's ID, the Spotify permission) are kept to this device: the system doesn't move them to another device, from a backup or otherwise. The rest (your saved servers and settings, the Missing Music list, the queue, your listening history, when you last started each playlist, the installation's ID and the widgets' copy) goes into your iPhone's or Mac's backups like any app's data.

## Signing out and removing a server

**Signing out** (Settings → Servers → Sign Out) first asks: "Sign out of this server? Its downloads and the app's cached data are removed from this iPhone. The server stays in your saved list." (on a Mac, "this Mac"). It removes from this iPhone or Mac that server's downloads (with their covers and lyrics), the picture cache, the songs' first seconds, the copy of every server's library, the play queue, the server's albums, artists and playlists in Spotlight, the widgets' copy, the Spotify permission kept for that server and the ID of that server's App Attest key. It keeps your saved servers and their passwords, so you can sign in again with one tap, your listening history, when you last started each playlist, and your settings; for a saved server, the device's approval stays too.

**Removing a saved server** (Settings → Servers → Manage) deletes its saved password, its copy of the library, its downloads, its Spotify permission and Missing Music list, the ID of its App Attest key, and its device key and certificate. Removing the server you're signed in to only takes it off the saved list: the rest goes when you sign out, so sign out first. The record of when you last started each of its playlists (by the playlist's ID, not its name) stays until the app's own data goes (below).

**Settings → Storage** clears the cache and deletes all downloads; **Settings → Appearance → Clear Listening History** deletes the listening history.

## How long data is kept, and deleting it

The developer holds nothing about you, so there is nothing for the developer to keep or delete (other than as the owner of a server the developer runs, above: ask by email, below). What is on your iPhone or Mac stays until you remove it as above, or until you delete the app, which on an iPhone removes the rest. (iOS may keep Keychain entries after an app is deleted, and a Mac keeps an app's data after it is deleted, so remove your servers first if you want the passwords gone too.) What is on your server (your account, your plays, favorites, ratings and playlists, the saved queue, and anything sent with device approval or to its tab) is kept and deleted by that server's owner: ask them.

## Lyrics

Navinx can look up lyrics your server doesn't have on the public lyrics service LRCLIB (lrclib.net). This is off until you say yes: the first time the lyrics page shows a song your server has no lyrics for, Navinx asks once whether to look them up online, and remembers your answer. Until you say yes, nothing is sent to LRCLIB. Once you do, Navinx asks LRCLIB about every song your server has no lyrics for, in two cases: each song that plays while Now Playing is open (on any of its pages, not only the lyrics), and each song you download. An answer is remembered for as long as Navinx runs, so the same song isn't asked about twice meanwhile.

Navinx sends LRCLIB the **artist name and song title**, and names itself as Navinx; nothing about you or your server. Like any web service, LRCLIB also sees your device's IP address. How LRCLIB handles that is up to LRCLIB. You can change your answer at any time in Settings → Playback → "Fetch lyrics from LRCLIB".

**Translation.** Lyrics are translated on your iPhone or Mac by Apple's own translation. The lyrics aren't sent anywhere. If a language isn't on your device yet, the system offers to download it from Apple.

## Importing your music

Navinx can bring your playlists, liked songs, albums and artists over from Apple Music or Spotify (Settings → Servers → Import Music…).

- **Apple Music** is read on your iPhone or Mac, with Apple's MusicKit, only after you allow it in the permission prompt the system shows. You can take that back at any time in the iPhone's Settings (on a Mac, System Settings).
- **Spotify** is read from files you pick yourself (the data download Spotify emails you, or playlist files), or, if you sign in to Spotify, with Spotify's own sign-in in a sheet that the system shows: Navinx asks Spotify, read-only, for your playlists, liked songs, saved albums and followed artists, on your iPhone or Mac, and keeps nothing of them after the import.
- **Your Spotify sign-in** uses a Client ID from a Spotify developer app. Your server's owner can set one for everyone on that server (your server hands it to Navinx; it is not a secret), or you can paste your own. Spotify lists, by email, the people allowed to use a developer app, and Spotify's own terms apply to that sign-in. Navinx keeps the permission Spotify gives it in the Keychain on your iPhone or Mac until you choose Disconnect Spotify, sign out or remove the server; it never reaches the developer.
- **Finding the same music** happens on your own server, with your own login: Navinx searches your server for the songs, albums and artists it read. Nothing is written to your server until you confirm, and then only what you chose: the playlists, and the favorites.
- **What your server doesn't have** can be kept on your iPhone or Mac in a "Missing Music" list (the song, artist and album names, and where they belong), so you can check again later. It is kept on this iPhone or Mac, goes into its backups like any app's data, and is deleted when you remove it or remove that saved server. If your own server's add-on offers a screen for missing songs (in its tab, above), Navinx also sends that server the list's missing songs from your imported playlists and your liked songs (each song's title, artist, album and length, with the playlist's name, or that it is a liked song), with a code worked out from this installation's ID so that the server keeps each device's list apart, at the same address and with your login, and to no one else. It does this by itself, when the list has changed and otherwise about once a week, and what the server does with the list is up to its owner. A server that doesn't offer that screen is sent nothing of it.

Nothing of your Apple Music library, your Spotify files or what Navinx reads from Spotify reaches the developer or anyone but the service you signed in to.

## Donations

If the project ever takes donations, the payment will be handled entirely by a third-party service, under its own privacy policy. Navinx itself never handles payments.

## Children

Navinx doesn't knowingly collect any information from anyone, including children under 13.

## Changes

If this policy changes, the new version will be posted here with a new date.

## Contact

For privacy questions, or anything you'd rather not post in public, email [gitcybinx@gmail.com](mailto:gitcybinx@gmail.com).

For bugs and other questions, you can also open an issue at [https://github.com/cybinx/navinx/issues](https://github.com/cybinx/navinx/issues). Please don't post passwords or server addresses there: issues are public.
