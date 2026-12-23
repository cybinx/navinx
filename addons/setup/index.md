---
title: Setting up add-ons
---

# Setting up add-ons

This page is for people who run their own music server and want to know what Navinx can do with a server that has more than a stock music server on it. If you only listen, you don't need it: Navinx works the same with or without any of this.

Since version 1.1.2, Navinx shows a light for each of these under **Settings › Servers › Server Add-ons**: green where your server answers for it, grey where it isn't set up (or, as "Unknown", where Navinx couldn't tell, for example while offline). Navinx checks them each time that page opens, with requests it already makes and that change nothing on the server.

## What each add-on does, and what your server needs

### Server tab

**What it does:** the accounts your add-on accepts see one more tab in Navinx, made of screens your server sends, and a section of its own in Search. It can show anything your server can do: managing devices, showing the server's status, rescanning the library and so on.

**What your server needs:** a small service of your own answering `/panel` on the music server's address, behind the same reverse proxy. The whole format, with a complete example, is on [Server add-ons]({{ '/addons/' | relative_url }}).

**The light** is green when the tab is shown for the account signed in. An account your add-on doesn't accept sees it grey, as on a server without one.

### Device approval

**What it does:** only the iPhones and Macs you approved can connect at all. A new one asks for an invite's code, shows four words to read to you, and once you approve it, presents its own certificate on every connection.

**What your server needs:** a reverse proxy that asks for a client certificate in the TLS handshake, and an add-on that answers `/eq/enroll/…` and hands out the certificates. The calls are on [Device approval]({{ '/devices/' | relative_url }}).

**The light** is green when this device holds a certificate for the server, or when the server's `hello` says it approves devices.

### Knock and HTTP/3

**What it does:** your server's HTTP/3 port stays silent to everyone until an approved iPhone sends it one small encrypted UDP datagram, a *knock*. A port scan sees nothing. A server can also have a name that takes only knocks and drops every ordinary TCP connection; Navinx then sends everything there over HTTP/3.

**What your server needs:** device approval (above), and an HTTP/3 front that checks knocks. Navinx learns that a server takes knocks from the `knock` field of the add-on's answers, or from a DNS TXT record at `_navinx-knock._udp.<host>`. Both are described under "The knock" on [Device approval]({{ '/devices/' | relative_url }}).

**The light** is green when Navinx knows the server takes knocks, from either.

### Song levels

**What it does:** the equalizer bars in Now Playing follow the song itself instead of a loop.

**What your server needs:** an add-on answering `GET /eq/<song id>` with the song's levels, worked out from the audio, for any account the music server accepts.

**The light** asks `GET /eq/<an id of 65 zeros>`, one character longer than any song id. It is green only when the answer is `422` with the JSON `{"code": "invalid_id"}`, so an add-on that serves levels should refuse an id that long that way, before doing any work. Any other answer is grey; no answer, `429` or a `5xx` is "Unknown".

### Spotify key

**What it does:** everyone signed in to your server can import from Spotify without making a Spotify developer key of their own. Navidrome administrators can set or replace the key from Settings › Admin.

**What your server needs:** an answer to `GET /eq/import` with the Client ID of a Spotify app you made. The format is under "Other calls your add-on will see" on [Server add-ons]({{ '/addons/' | relative_url }}); a static file can answer it.

**The light** is green when that answer carries a key.

### Session sign-in

**What it does:** instead of sending the account's login with every call, Navinx signs in to the add-on once and signs each request after that with the session's secret, so the login crosses the network once. On iPhone, Navinx can prove the sign-in comes from the app with Apple's App Attest, when the add-on asks; a Mac has no App Attest, so don't require it if people use Navinx on one.

**What your server needs:** an add-on answering `POST /eq/hello` and `POST /eq/session`. This handshake is optional and isn't described here; an add-on without it gets the login on each call, as [Server add-ons]({{ '/addons/' | relative_url }}) says.

**The light** is green while Navinx holds a session for the account. It is grey while Navinx uses the login on each call because the add-on didn't take the handshake. Navinx never signs in just to light it: while it holds neither (for a while after it last spoke to the server), this light, the song levels and the Spotify key show "Unknown".

## What's possible at which version

Each row is the first version of Navinx that does it. A device on an older version simply goes without, and a server without the add-on sees no difference. The Mac app's first version is 1.1.2, with everything in the rows up to it but App Attest.

| What | From version |
|---|---|
| The server tab, its section in Search | 1.0 |
| Session sign-in, with App Attest when the add-on asks | 1.0 |
| Song levels from the server | 1.0 |
| Device approval: invites, the four words, renewing and revoking certificates | 1.0 |
| The server's Spotify key for imports | 1.1 |
| Navidrome administrators setting the Spotify key in Settings › Admin | 1.1.1 |
| TLS 1.3 at a server where the iPhone holds a certificate, and HTTP/3 tried first there | 1.1.2 |
| The knock (from the add-on's answers or a DNS record) | 1.1.2 |
| Names that take only knocks; an approval following Edit Server to another name of the same server; a new iPhone's invite knocking first | 1.1.2 |
| Every request to such a name over HTTP/3, the tab's sign-in, levels and background downloads included | 1.1.2 |
| Administrators' screens in Settings › Admin for people and devices, from the add-on | 1.1.2 |
| The Missing Music list shared with the tab, when it offers a screen for it | 1.1.2 |
| The list's missing liked songs too | 1.1.3 |
| Which installation the list came from (`device`: 32 hex characters, a hash), and the list sent only when it changed or a week has passed | 1.1.3 |
| The lights under Settings › Servers | 1.1.2 |

[Navinx]({{ '/' | relative_url }}) · [Server add-ons]({{ '/addons/' | relative_url }}) · [Device approval]({{ '/devices/' | relative_url }}) · [Privacy Policy]({{ '/privacy/' | relative_url }}) · [Support]({{ '/support/' | relative_url }})
