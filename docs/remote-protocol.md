# The remote protocol, version 1

How an iPhone, an iPad, an Apple Watch, another Mac or a signed-in browser talks to a Mac
([ADR-0262](adr/0262-one-remote-api-from-an-openapi-document.md)).

No released OSMates speaks it yet. Remote access works today as
[Architecture](architecture.md#osmates-remoted-remotes-helper) describes. The package `Packages/OSMatesRemoteAPI` has
the document, the code both sides share, the screen's messages, the browser's page and a fake Mac for tests. The Mac's
server is in `OSMatesRemote`: at port 7332 for browsers in every build, for devices in Debug builds. An operation it
lacks answers 404 `noSuchOperation`. It has these so far:

- `/hello`, pairing, the devices and their notifications, and `/v1/mac`.
- Machines: what they are, their pictures, use of the disk, activity, snapshots, settings, jobs and creations, every
  order that changes one, and `/v1/events`.
- Questions and their answers, and `/mcp` for a paired Mac. Only a release is signed for iCloud
  ([ADR-0281](adr/0281-app-store-release-of-the-mobile-app.md)).
- A machine's screen: `openView`, `openSocket` and the WebSocket of section 5.1.
- For browsers, passkeys, sessions, confirmations, Web Push and the sign-in of cloud clients
  ([ADR-0278](adr/0278-the-browsers-page-is-a-client-of-the-remote-api.md)).

The iPhone and iPad app ([ADR-0264](adr/0264-iphone-and-ipad-app-in-this-repository.md)) pairs with it over TLS in
`MobileAppPairingTests`, and another Mac ([ADR-0279](adr/0279-a-mac-is-a-client-of-another.md)) in `TwoMacsTests`.
`MachineContract` holds the fake Mac and this one to the same answers about machines.

[`openapi.yaml`](../Packages/OSMatesRemoteAPI/openapi.yaml) is the only source for operations, fields, codes and who may
call what. This page has what it can't say. Where the two disagree, the document wins.

## 1. On the wire

| Part | Rule |
|---|---|
| Port 7331, every interface | Devices. TLS 1.3 only, HTTP/1.1, WebSocket on the same port. Bonjour `_osmates._tcp`, no TXT record beyond `v=2` |
| Port 7332, tailnet name | Browsers. Tailscale's certificate, the same `/v1`, a session cookie instead of a client key |
| `GET /hello` | The first request on every address. Outside `/v1` for good |
| `/v1/...` | Everything in `openapi.yaml` |
| `/mcp` | MCP Streamable HTTP for `osmates mcp --mac`, with the paired Mac's client key. MCP's own specification is its contract |

- TLS resumption, tickets and early data are off, so every connection proves its key.
- HTTP/1.1 only.
- `Host` isn't checked for devices, since they connect by address and pin the key. For browsers see section 12.

### Which ways in are open

- Both ports are closed until a person turns that way in on, in the Mac app or its command line. A managed policy can
  keep one closed.
- Turning a way in off closes its connections, streams and sockets at once, and ends its agents' sessions, leases and
  grants. Requests that still arrive get 409 `turnedOff` or `managedOff`.
- 7332 binds only this Mac's tailnet addresses and takes only tailnet peers.
- No peer-to-peer Wi-Fi: `includePeerToPeer` is off.
- A port in use stops only its own listener, which tries again after 30 s.

### Who gets as far as TLS

The filter runs on the accepted connection before TLS starts. It gets four things: the remote address, the remote's
scope, the local address and the interface the connection came in on. Nothing on the way to it may turn them into one
string: `fe80::1%en0`, a phone, and `fe80::1%bridge100`, a machine, are then the same. It refuses:

- a peer on a machine's network, by interface, scope or address range, over IPv4 and over IPv6 link-local;
- an IPv4-mapped IPv6 address whose IPv4 address is refused, such as `::ffff:192.168.64.5`;
- the first address of a `/24` in `192.168/16` on an interface that is no service of the Mac: vmnet's default network;
- loopback to an address that isn't loopback, and the other way round;
- a connection without a path or an interface.

VPN interfaces stay allowed. A machine starts only after its new network is closed out here. A guest still sees the port
open, since the refusal comes after the TCP handshake, but gets no byte.

### An agent on another Mac

`osmates mcp --mac` reaches `/mcp` with the calling Mac's client key, which only that Mac's `osmates-remoted` holds.
What the connection can't say is which program is behind it. MCP's `clientInfo` can't either: it is what the program
says of itself.

1. The calling Mac's `osmatesd` finds the program that runs the command, by its code signature, as for a local agent.
   Without one it opens nothing.
2. `osmates-remoted` puts it on every request, as a dictionary of RFC 9651. It drops a field of this name that came from
   the program.

   ```
   OSMates-Agent: identity=signed, key=%"com.example.agent", name=%"Example Agent", signer=%"Example Inc."
   ```

3. This Mac takes the field only from a paired `mac`. `identity` is one of `signed`, `apple`, `adHoc`, `unsigned`,
   `unidentified`, never a guest's or a cloud client's. `key` has 1 to 4,096 bytes, and `name`, `signer` and `reported`
   1 to 256 characters once what can't be printed is out. The last two may be missing. The whole field has 12 KiB at
   most. A request without the field, or with a wrong one, gets 400 `invalidRequest`, and no session.
4. The agent is known here by the calling Mac's ID and `key` together. Its grants are its own, and a question names the
   program and the Mac.
5. It starts read only. Only a person at this Mac gives it more, so `osmates mcp --mac` takes no `--profile operator`.
6. A session belongs to that device and that `key`. Another one gets 404, as MCP has it for a session it doesn't know.

- iPhone, iPad, Watch and browsers get 404 `callerNotAllowed` at `/mcp`.
- This server has no event IDs, so an answer that a cut took away isn't sent again. The program gets an error for that
  call. An older client's session goes on over the next connection.
- The calling Mac is trusted to name its programs truthfully. A Mac that was taken over can lie here, so the start is
  read only and unpairing ends all of it.

### Rules for a client

1. Resolve a name to addresses first, then try all known addresses at once. The first `/hello` that answers over the
   pinned key wins. "Connected" means `/hello` and one authenticated request answered.
2. One URLSession for each connection. At most one event stream in it, because HTTP/1.1 allows 6 connections to a host.
3. After every connect, store `addresses` from `GET /v1/mac`, and the address that answered if it isn't among them.
4. Close the stream and the sockets when the app goes to the background. Connect again on return and on a path change.
5. `-1005` on a request is not an answer. Send a GET, a PUT, a DELETE and a POST marked `x-repeat: safe` once more. Send
   another POST once more with the same Idempotency-Key.
6. A key refused inside TLS and a dropped connection look alike. The Mac lets a removed device in to tell it with a 401.
   When the pinned Mac's certificate came and the connection still ends, three times in a row, the app says that the Mac
   may have removed this device, and offers to pair again.
7. `User-Agent` on every request, as RFC 9110 has it: `OSMates/1.2 (iPhone18,1; iOS 27.3)`. The Mac keeps the last one
   with the device. It uses it for words and for lists, as in "Update OSMates on your iPhone" for a system whose form
   this version lacks (`clientTooOld`), and never for access.
8. Every call goes through `RemoteFailure.catching`, with `HeaderFieldMiddleware`, `ProblemMiddleware` and
   `ConfirmationMiddleware` in the client's list, in this order. The runtime's `ClientError` prints the whole request, a
   new machine's password too, so it is never logged or shown. The client of a pairing leaves `ConfirmationMiddleware`
   out: it doesn't know the Mac's ID yet, and no pairing operation asks for a confirmation.
9. Header fields are on the wire as their RFCs have them, `ETag: "abc"` and not `%22abc%22`. The generated code would
   percent-encode them, which `HeaderFieldMiddleware` undoes on both sides.
10. A `wait` well under the client's own request timeout, such as 20 s of 30 s. Otherwise the client gives up just before
    the Mac answers.

App Transport Security on iOS needs `NSAllowsLocalNetworking`, and `NSExceptionDomains` for `0.0.0.0/0` and `::/0`. The
pinned key is what protects the connection.

## 2. Keys

All are P-256. "Enclave" is the Secure Enclave.

| Key | Holder | Kept | Does |
|---|---|---|---|
| Mac TLS | `osmates-remoted` | Mac keychain | Server certificate, and the client certificate towards other Macs |
| Mac signing | `osmatesd` | Mac keychain | Signs questions and closings. Its RFC 7638 thumbprint is the Mac's ID |
| Mac sealing | `osmatesd` | Mac keychain | Opens answers |
| Device TLS | iPhone, iPad, Watch, Mac | Enclave, after first unlock. On a Mac, its Mac TLS key | Client certificate. Its RFC 7638 thumbprint is the device's ID |
| Answer | the same | Enclave, after first unlock; on a Watch, while it is unlocked | Signs Don't Allow and the quick Allow |
| Sealing | iPhone, iPad, Watch | Enclave, after first unlock | Opens questions from iCloud. The notification extension gets only this one |
| Confirmation | iPhone, iPad, Mac | Enclave, only with a passcode set, `userPresence` | Signs only after Face ID, Touch ID, Optic ID or the passcode |

- Certificates are self-signed, name nothing personal, and use a named curve. Only the key counts: a new certificate for
  the same key is the same device.
- A pin is the SHA-256 of the DER SubjectPublicKeyInfo.
- A public key in a message has both coordinates as 32 bytes, as RFC 7518 has it, and is a point on the curve. Any other
  gets 400 `invalidRequest`.
- One device uses the same keys with every Mac. What it signs names the Mac, so one Mac can't use what another got.
- A Mac acts as a client through `osmates-remoted`, which holds the TLS key. The app signs answers and confirmations
  with keys of its own and hands the signature over. Its keys are made for the first pairing and are the same for every
  Mac. A person who sets a password later gets the confirmation key with the next pairing.
- The device's ID is the TLS key's because that key lasts as long as the pairing. The other keys can be replaced
  (section 4.3), and SSH keys, the audit trail and open questions stay filed under the same ID.
- A lost or locked key is never replaced silently. A new Mac TLS key ends every pairing, on both sides, and no passkey:
  those don't depend on it. The app says so before.

## 3. Who is asking

The TLS handshake asks for a client certificate and ends without one. It lets these P-256 keys finish:

- a paired one;
- one of the last 256 that were removed, so the device gets its 401 and says so;
- any other only while a pairing window is open, or until that key's own pairing ends at its `expiresAt`, so that a
  refusal can still be read.

After that the Mac decides for each request, and for each WebSocket upgrade, whether the key is paired. So removing a
device works at once, on open connections too. When the window closes, the Mac closes the connections of keys it doesn't
know, after answering a `getPairing` that waits.

| Caller | May call |
|---|---|
| `anyone`: a key the Mac doesn't know, or a browser without a session | `/hello` and the pairing operations, or the page's sign-in |
| `device`: iPhone, iPad, Mac | what lists `device` |
| `mac` | what lists `mac` or `device` |
| `watch` | what lists `watch`: machines, questions, events, the short answer, itself |
| `browser` | what lists `browser` |

- A 401 with `deviceNotPaired` is the only sign that the Mac removed this device. The client offers to pair again. It
  doesn't forget the Mac by itself.
- When a device is removed, the Mac closes its connections, streams and sockets, ends its agents' sessions, leases and
  grants, refuses its answers, takes its SSH keys out of the machines, and rewrites open iCloud questions without its
  copy, whether This Network is on or off. Its Watches go with it.
- An operation without `x-risk` or `x-callers`, or a GET without `x-audited`, doesn't build. The server refuses an
  operation that has no rule.
- `/hello` doesn't say whether a window is open. Whoever tries still finds out, by getting in: what protects a pairing
  is the digits, not that nobody knows.

## 4. Pairing

A person opens a window in Settings > Remote > Add on the Mac, for one method: a QR code or a compared number. The other
method answers `pairingClosed`, and so does everything while no window is open. The Mac's person always answers last,
and always by comparing six digits.

What a device says of itself is no proof. Its name comes from the caller, and an iPhone tells an app only "iPhone"
anyway.

### 4.1 With the QR code

The code holds a link and lives 2 minutes, for one device:

```
osmates://pair?v=1&n=Mac%20Studio&k=<pin of the Mac's TLS key>&s=<32 random bytes>&a=mac-studio.local:7331&a=192.168.1.20:7331
```

`k` and `s` are base64url without padding. `a` comes once for each address, 8 at most, `.local` name first, IPv6 in
brackets. `n` has 1 to 64 printable characters. An unknown `v` means "Update OSMates on this device".

The link counts only from the scanner inside the app. A page or a message can hold the same link with somebody else's
computer in it, so the iPhone app doesn't register the `osmates` scheme, and the Mac app ignores `osmates://pair`.

```
device                                             Mac
  |  TLS 1.3: the device checks the pin k           |
  |  GET /hello                                     |
  |------------------------------------------------>|  {"apiVersions":[1],"isPaired":false}
  |  POST /v1/pairings                              |
  |  {"method":"scan","secret":s,                   |
  |   "device":{"name","kind","model"},             |
  |   "keys":{"answer","sealing","confirmation"}}   |
  |------------------------------------------------>|  compares s in constant time, spends it
  |  201 {"id","state":"person","macNonce",...}     |  Does “iPhone” show 642 338?
  |<------------------------------------------------|
  |  shows 642 338                                  |
  |  GET /v1/pairings/{id}?wait=20                  |
  |------------------------------------------------>|  the person sees the same digits, and allows
  |  {"state":"allowed","mac":{...},"device":{...}} |
  |<------------------------------------------------|
  |  GET /v1/mac                                    |  the first answer: connected
```

- The device pins the Mac before it sends anything, so nobody in between sees the secret.
- Somebody who photographed the code can be first. The Mac then shows the digits of their key, and the phone in the
  person's hand shows an error, or none that match. The Mac's question says to press Don't Allow then.
- The digits are those of section 4.2, with the secret in the place of the device's nonce. The Mac's nonce comes after
  the caller's key is known, so nobody can search for a key that gives the phone's digits.
- A wrong secret gets `pairingSecretWrong`, shows nothing on the Mac and doesn't use the window up. 32 random bytes need
  no limit on tries beyond the one on requests.
- `mac` brings the signing and sealing keys, over the pinned connection.

### 4.2 With a compared number

For a device without a camera, and between Macs. The Mac's window lasts 5 minutes and takes 5 attempts.

1. The device connects to a typed or Bonjour address and remembers the TLS key it sees. The next steps need the same
   one.
2. It makes 32 random bytes, the device nonce, and sends `POST /v1/pairings` with `method: compare` and `commitment` =
   SHA-256 of the nonce.
3. The Mac answers `state: nonce` and its own 32 random bytes in `macNonce`. This uses one of the 5 attempts.
4. The device sends `POST /v1/pairings/{id}/nonce`. The Mac checks it against the commitment, or ends the pairing with
   `commitmentBroken`.
5. Both show six digits. No message ever holds them.
6. The person presses Allow on the Mac if they match, and Codes Match on the device. The device keeps the pin only after
   both.

```
digest = SHA-256("osmates-pair-2" || mac SPKI || device SPKI || device nonce or QR secret || mac nonce)
digits = (first 8 bytes of digest, big-endian) mod 1000000, with leading zeros
```

The keys are those of the two certificates as each side saw them. Test vector, with stand-in keys: mac SPKI `mac`,
device SPKI `device`, device nonce 32 bytes `01`, mac nonce 32 bytes `02` give commitment
`cs1uhCLEB_ttCYaQ8RMLfe1-wvf14dML2dUh8BU2N5M` and digits `642338`.

- The commitment leaves someone in between one chance in a million for an attempt. Without it they could search for a
  matching key.
- Step 6 needs the tap on the device too. Someone in between can tell the device "allowed" whatever the Mac's person
  did.

### 4.3 After that

- Lost answer: the same key asking the same again gets the same pairing.
- The window closes with the sheet that opened it, also after a Don't Allow. Unknown keys then finish no handshake.
- `again`: a paired device replaces its answer, sealing and confirmation keys, for example after its passcode was
  removed. It needs no window and no digits, since both sides are pinned, but the person at the Mac allows it. The
  person's proof can't come from the device here: the key that would give it is the one that's gone. After a Don't Allow
  the Mac takes the next one 10 minutes later, and until then answers 429 `tooManyRequests`.
- Once allowed, the new keys take the old ones' place in one step. From then on the old ones sign nothing, waiting
  confirmation nonces are dropped, and open questions are signed and sealed again. The device's ID, its Watches, its SSH
  keys and its grants stay.
- A Watch is added by its iPhone with `addWatch`, confirmed on the iPhone. It makes its own TLS, answer and sealing keys,
  and the iPhone passes on the public halves and gives it the Mac's address and keys. It connects by itself and gets no
  confirmation key. `getDevice` lists an iPhone's Watches, and `removeWatch` needs no confirmation.
- An answer key, a TLS key or a confirmation key that another device has is refused with `keyInUse`.
- No operation removes another device or changes the Mac's own settings.

## 5. Sockets

`openView` and `openTerminal` give a ticket: a path, a protocol and an end 30 seconds later. The client opens `wss://`
on the same address with that path and that `Sec-WebSocket-Protocol`. A ticket works once and only for the key or
session that got it. Browsers also have to send the page's `Origin`.

A refused upgrade reaches URLSession as `-1005` without a status. That is why the reasons come from the POST.

| Rule for both | |
|---|---|
| Messages | Binary only. No `permessage-deflate`. |
| Largest message | 8 MiB to the client, which sets `maximumMessageSize` to it. 512 KiB to the Mac, which reads a message in pieces and closes with 4002 once it is too long |
| Liveness | Each side pings every 10 s, the Mac every 0.5 s while it sends pictures. 30 s without anything closes. The client keeps a `receive()` waiting, or it gets no pong. A page can neither send nor see a ping: its browser answers them, and it goes by the screen's Marks |
| Before the Mac stops | The event `stopping`, then the close |

| Close code | Meaning |
|---|---|
| 1000, 1001 | Done, or the Mac stops |
| 4000 | The machine stopped |
| 4001 | The device was removed, or the session ended |
| 4002 | A message broke the format or a limit |
| 4003 | Too many viewers |
| 4004 | 30 s without anything |
| 4005 | Input came too late |

### 5.1 The screen, `v1.screen.osmates.com`

One socket carries one viewer's screens, sound and input for one machine
([ADR-0265](adr/0265-the-screens-messages-are-a-format-of-our-own.md)). `openView` has answered every reason not to open
it.

| What | Where in `Packages/OSMatesRemoteAPI` |
|---|---|
| The messages, the limits and `InputClock` in Swift | `Sources/OSMatesScreenWire`, which depends on no other module |
| The messages and the limits for a browser | `Browser/app/screen-wire.js` |
| Bytes of every message, of messages to refuse, and every number below | `Vectors/screen.txt`, which the tests of both read |

#### Format

- One WebSocket message is one message here. The first byte is its type, the rest its fields. WebSocket gives the
  length, so there is none here.
- Numbers are big-endian, `i` is two's complement, text is UTF-8 without a zero at the end.
- 01 to 3F go from the Mac to the viewer, 41 to 7F from the viewer to the Mac.
- A reader skips a type it doesn't know and ignores bytes after a message's last field. Unused bits are written 0 and
  ignored. So version 1 may gain types, and fields at the end of a message that doesn't end in data. Any other change is
  `v2`, which the Mac offers next to `v1`.
- A message that ends early or breaks a limit closes with 4002. A writer refuses to make one: names, pictures and text
  of a guest pass through it.

#### From the Mac

| Type | Name | Fields |
|---|---|---|
| 01 | Displays | u8 count, at most 16, then for each: u8 id, u8 flags (1 primary), u16 width, u16 height, i32 x, i32 y, in the machine's pixels |
| 02 | Video configuration | u8 display, u8 configuration, u16 width, u16 height, u8 length and codec name, rest: decoder record, at most 64 KiB |
| 03 | Video frame | u8 display, u8 configuration, u8 flags (1 key), u32 sequence, u64 capture time in µs, rest: NAL units |
| 04 | Pointer image | u8 slot, 1 to 32, u16 hot x, u16 hot y, rest: PNG, at most 256 KiB |
| 05 | Pointer | u8 display, u8 slot, u16 x, u16 y. Slot 0: hidden. Slot 255: the picture has it drawn in |
| 06 | Sound | u64 capture time in µs, rest: one Opus packet, at most 1275 bytes |
| 07 | Input done | u32 the last input the machine is done with |
| 08 | Clipboard changed | u32 serial, u32 size in bytes |
| 09 | Clipboard | u32 serial, rest: text, at most 256 KiB |
| 0A | Status | u8 picture, u8 flags (1 takes input) |
| 0B | Mark | u32 number, from 1 |

- Displays comes first, and again when a display comes, goes or changes size. No id is in it twice, and no side is 0.
- A configuration comes before the first frame that names it, and that frame is a key frame. A new size, codec or
  encoder is a new configuration. Its number wraps.
- The codec name is RFC 6381's, such as `avc1.640033` or `hvc1.1.6.L153.B0`, and the record is `avcC` or `hvcC` of
  ISO/IEC 14496-15. Each NAL unit is behind its length, as the record says. So WebCodecs and VideoToolbox take and give
  both as they are.
- Sequence counts one display's frames from 1. Every frame has to be decoded, because the next one builds on it. The Mac
  leaves pictures out before it encodes them, never after.
- Pointer and Pointer image come only where the Mac has the guest's pointer. A viewer that got no Pointer draws one of
  its own where it points.
- Capture time and sound time are one clock, which starts when the socket opens.
- Sound is Opus (RFC 6716), 48 kHz stereo in packets of 20 ms. Silence isn't sent, so a gap in the times is one. The
  times never go back.
- Input done comes before the first frame captured after that input, so a viewer can time an input to its picture.
- A clipboard's text is never sent unasked. Text above 256 KiB goes through the clipboard operations. The machine's
  clipboard setting and its direction hold on both ways.
- Pixels are sRGB with BT.709 primaries and matrix, 4:2:0, video range. VideoToolbox writes BT.709 as the transfer
  function into the stream even when told sRGB, so an Apple viewer sets
  `kCMFormatDescriptionExtension_TransferFunction` to sRGB itself. Chrome and WebKit show the pixels unchanged.

Status says why there is no picture.

| Byte | No picture because | Byte | No picture because |
|---|---|---|---|
| 0 | there is one | 14 | sharing was refused in the guest |
| 1 | the display is asleep | 17 | the picture's format isn't supported |
| 2 | capture is suspended | 18 | the display is too large |
| 3 | the agent may not record the screen | 19 | capture failed |
| 5 | it is at the login window | 20 | there is no display |
| 6 | it is locked | 21 | the Wayland desktop has no portal |
| 7 | it is at a login screen | 65 | the guest agent isn't up yet |
| 8 | nobody is signed in yet | 66 | the guest agent is too old |
| 13 | the guest asks on its own screen | 68 | the encoder isn't available |

An unknown byte shows "No picture right now". The socket stays open through all of them, so the picture comes without
another request.

#### From the viewer

| Type | Name | Fields |
|---|---|---|
| 41 | View | u8 codecs (1 H.264, 2 HEVC), u8 most frames a second, from 1, u8 flags (1 sound), u8 count, at most 16, then for each display: u8 id, u16 width, u16 height |
| 42 | Frame done | u8 display, u32 sequence, u8 flags (1 shown), u32 µs from its arrival to this answer |
| 43 | Key frame | u8 display |
| 44 | Key | u32 time, u16 usage, u8 flags (1 down) |
| 45 | Pointer | u32 time, u8 display, u8 buttons, u16 x, u16 y |
| 46 | Pointer moved by | u32 time, u8 buttons, i16 dx, i16 dy |
| 47 | Scroll | u32 time, i16 dx, i16 dy |
| 48 | Text | u32 time, rest: text, 1 to 1024 bytes, no control characters |
| 49 | Set clipboard | rest: text, at most 256 KiB |
| 4A | Get clipboard | u32 serial |
| 4B | Mark seen | u32 number, u32 time |

- View is the viewer's first message and says everything it wants. It comes again on rotation, on another display, and
  without a display when the app leaves the screen. That pauses the picture and the sound.
- Width and height are the most pixels the viewer shows. The Mac fits the display into them and never enlarges it. No id
  is in it twice, and no side is 0.
- The Mac takes a codec the View names, H.264 before HEVC. Without one it can encode, Status says 68.
- Every frame gets one Frame done, in order, "shown" only when the viewer showed it. The Mac works out from these and
  its pings how much the path takes, and decides alone what it sends.
- Key frame asks for one after a picture that couldn't be decoded. The Mac makes at most four a second.

#### Input

Input is 44 to 48. The first is number 1 and both sides count, so no number is sent.

- Time is the event's own, in ms on the viewer's clock from any start. That clock goes on while the device sleeps.
- A key is a usage of the HID Usage Tables' Keyboard/Keypad page. One outside 04 to E7 is left out, and so is a key that
  goes up without having gone down.
- Buttons are bits in the order of the HID Button page: left, right, middle, back, forward.
- A place is `(2 * pixel + 1) * 32768 / side`, rounded down, a fraction of the display's side. The Mac takes
  `place * side / 65536`. Every pixel up to 8192 comes back exactly.
- Pointer is a state, not an event: a press is the same place with another button bit.
- Scroll happens at the pointer. 120 is one notch, positive is down and right.
- Text is what an input method has finished. Return, Tab and Delete are keys. An input method that replaces its last
  letters sends Delete keys, then Text. A paste is Set clipboard.
- Input counts only while Status says "takes input" and the last View names a display. While an agent uses the machine
  it doesn't, until `takeControl`. The Mac drops input before that and doesn't pause the agent.
- When either ends, the Mac lets every key and button go and drops what still waits. Input made before the Status that
  says "takes input" was sent is dropped too, by its age below: it was meant for what was on the screen before.
- However the socket ends, the Mac lets every key and button go, and nothing that came before the end reaches the
  machine after it, also when the machine's process was hung and goes on later.
- Dropped input is still counted as done. A button pressed in it stays out until the viewer lets it go.

#### Input that comes late

Somebody on the way can hold the encrypted stream and let it go later. A click or a typed command must not land on a
screen that has changed meanwhile, so the Mac works out each input's age from marks of its own.

1. The Mac sends a Mark after Displays, and then every 10 s. The viewer answers each at once with Mark seen and the time
   it has then, where it reads the socket and not where the app draws: a slow app would make its own input look old.
2. The answer can't have been made before the Mark was sent. So `sent - time` is never more than the true distance
   between the clocks, and the largest of the last 6 answers is the closest. Older ones don't count: with 50 millionths
   between two clocks, an answer from ten hours ago would make input look 1.8 s too young. An input's age is
   `now - (distance + its time)`, too high by one trip through the network at most, and too low by 3 ms at most at that
   drift.
3. Marks are answered in order, each once. Input before the first Mark seen, or an answer to any other Mark, closes with
   4002. So a viewer takes no input from the person before it has answered the first Mark.

`InputClock` does it for the Mac.

| Older than 3 s when it arrives | |
|---|---|
| Key, Text, Scroll, Pointer moved by, a Pointer with another button bit | 4005, and nothing after it lands |
| A Pointer that only moves | left out, counted as done |

- "Another button bit" compares with the last Pointer or Pointer moved by that arrived in time.
- A late press ends the view instead of being skipped. A command with one letter missing is worse than one that stops.
- The viewer compares its count with the last Input done. If the socket ends with inputs in between, it says that the
  last input didn't arrive.

#### Input that waits

| Limit of the Mac | Over it |
|---|---|
| 10 s from an input's time until the machine takes it, for every kind | 4005 |
| 128 inputs, or 16 KiB of their messages, waiting for the machine | 4002 |
| 64 KiB of input the machine's process hasn't read | 4002 |

- The Mac hands the machine one input at a time, with the time after which the machine must not take it.
- The viewer keeps clear of these limits: at most 64 inputs and 8 KiB of their messages are on the way without Input
  done. The rest waits with the viewer in its order and keeps the event's own time, so it can still be too old when it
  arrives. What still waits there when the socket ends didn't arrive.
- On both sides two waiting moves in a row become one: the later place of a Pointer, the sum of a Pointer moved by,
  which keeps the older one's time. An input that changes a button is no move and keeps its place in the line, or a
  press would land where the pointer went after it.

#### A press aimed at an older size

When a display changes its size, what the viewer shows and what the machine has aren't the same picture for a while. An
input belongs to the size the viewer had last shown when the input arrived: that of the newest frame of the display it
answered with Frame done and "shown".

| While that isn't the display's size now | |
|---|---|
| A button that goes down, by Pointer or Pointer moved by | the button is left out, the move counts |
| Scroll | left out |
| A button or a key that goes up | passes |
| Key down, Text | pass: they go to the window with the focus, not to a place |

- This is decided when the machine takes the input, so a press that was waiting while the size changed is left out too.
  All of it counts as done.
- A button that was left out stays out until the viewer lets it go. Otherwise the next move would press it.
- Scroll and Pointer moved by belong to the display of the last Pointer, or to the primary one before any.
- On a display that has gone, a Pointer only changes the buttons.

### 5.2 The terminal, `v1.ssh.osmates.com`

- The binary messages are the bytes of one SSH connection (RFC 4253) to port 22 of the machine, cut anywhere. The Mac
  reads none of it. The port is fixed, so this is no tunnel to anything else.
- `openTerminal` signs in to the machine's account, or to the one at the screen when the machine has none. It puts the
  device's SSH key in that account's `authorized_keys` through the guest agent, with the device's ID as the comment,
  each time, since a revert can remove it. Without an account the answer is `sshOff`.
- The SSH key is an Enclave key of its own, `ecdsa-sha2-nistp256`. When the device is removed, its lines go from the
  machines that run at once, and from the others when they next run.
- The client takes only the host keys `openTerminal` names. When they changed, the operation answers `hostKeyChanged`
  with the new fingerprints, and `acceptHostKeys` pins them after a confirmation. While the machine is still being set up
  its keys can change, so the answer is `guestUnavailable`.
- The end of the machine's SSH connection is 1000, whether its server or the machine stopped. 4000 says that the stream
  to the machine broke.
- Four terminals of one device can be open, also of one machine. Waiting tickets count.
- The Watch has no terminal and no screen: watchOS gives an ordinary app no WebSocket.

## 6. Events

`GET /v1/events` is Server-Sent Events. Every event has an `id`, the run of `osmatesd` and a number, as in `7f3a-1042`.
Clients don't read it.

1. Open the stream, with the last handled `id` in `Last-Event-ID` if there is one.
2. The Mac sends what was missed, then `caughtUp`.
3. If it can't, because `osmatesd` restarted or 2,000 newer events pushed it out, it sends `resync` and then `caughtUp`.
   Forget what was read and read again.
4. After `caughtUp`, read what is on screen. Later events name what to read again. Drop questions the Mac no longer
   lists.

- An event names things and holds none. So a later Mac can't send a client something it can't read.
- `heartbeat` comes after 10 s of silence. It has no `id`, so `Last-Event-ID` stays right. The client sets its request
  timeout to 30 s, which is an idle timeout for a stream.
- A stream the Mac ends looks like a normal end. Connect again after 2 s, doubling to 60 s, and at once on a path
  change.
- A second stream from the same device ends the oldest beyond two.
- A client that reads too slowly has its stream ended, and resumes.

## 7. Requests

### Errors

RFC 9457 `application/problem+json`. `type` is `tag:osmates.com,2026:problem/` and the code. Clients decide by `code`
and `status`, never by the words.

| Status | For |
|---|---|
| 400 | A request or token that can't be read, or fields that are wrong, all in `errors`. For browsers another page's `Origin` too |
| 401 | `deviceNotPaired`, `signInNeeded`, `confirmationRequired` |
| 404 | `noSuch...`, and `callerNotAllowed` |
| 409 | The state doesn't allow it: `machineRunning`, `turnedOff`, `editionRequired`, `questionClosed` and most others |
| 410 | `questionExpired`, `ticketExpired` |
| 412 | `changedSinceShown` for `If-Match` |
| 413 | `tooLarge` |
| 421 | A browser's `Host` that isn't this name |
| 422 | `idempotencyKeyReused` |
| 426 | A socket path without an upgrade |
| 429, 503 | With `Retry-After` |
| 504 | `machineNotAnswering` |

- Never 403 or 407. Over mutual TLS, URLSession replaces both with `-1206` and drops the body.
- `WWW-Authenticate: OSMates error="<code>"` comes with every 401, as RFC 9110 demands. The scheme name is ours: there
  is no registered one for a client certificate.
- Codes any operation can give: those under "Any operation" and "Any operation on a machine" in `ProblemCode`. The
  others are in `x-problems` of their operations.
- A 409 `editionRequired` names no price and no shop.

### Words

The Mac doesn't know the reader's language. What it says of a machine is a code with its values: `stateDetail`, `place`,
`event`, `occasion` and a choice's `kind`. A client says each one it knows in its own words. The `title` beside it is
English, for a code of a later Mac. Names that people, agents and guests gave stay as they are.

### Idempotency-Key

The IETF draft (09): a quoted UUID on every operation that names it in its parameters: what changes something and isn't
safe to send twice. The Mac keeps the key and its answer for 24 hours, 1,000 keys for each device, on disk before the
work starts.

| Second request | Answer |
|---|---|
| same key, same method, target and body | the first answer again, without asking for Face ID again |
| same key, still under way | 409 `idempotencyKeyInUse` |
| same key, another request | 422 `idempotencyKeyReused` |

- What is kept to compare is an HMAC-SHA-256 of the method, the target and the body's SHA-256, with a key from the Mac's
  keychain. No body and no plain hash of one is written to disk: a request to create a machine holds its password, and
  everything else in it can be guessed.
- An upload is compared by its target only, because its body is a stream.
- A refusal that the handler gives by failing isn't kept, so the same key can be tried again.
- The work goes on when the device's connection drops. The same request then gets its answer.
- A request that a restart of `osmatesd` or its helper cut off may have been done or not. The same key gets 500
  `internalError` with words that say to look, and the work isn't done a second time.
- A change to the device itself is made only while `osmatesd` still has its request under way. After a restart of
  `osmatesd` in between it isn't made, and the answer is 500 `internalError`.
- A removed device's keys and answers go with it.

### Jobs, pages, stale edits

- Work that can outlast the connection answers 202 with a job. `jobChanged` says when to read it. A job that is no
  longer known didn't fail: read the machine.
- An order that the Mac refuses at once gets the refusal and no job. The Mac waits up to 400 ms for one.
- `shutDownMachine` and `restartMachine` ask the guest and never cut its power. A guest that stays on, as when it asks
  about unsaved work, fails the job after three minutes and goes on running. Windows gets longer while it installs
  updates. Only `forceStopMachine` cuts the power.
- A move is written to disk before each step and goes on after a restart of `osmatesd`, under the same job ID, because
  in the middle of it the machine is on no Mac. When the other Mac refuses, or doesn't answer for 10 minutes, the
  machine comes back and the job fails with why. If that fails too the machine is `parked`, with `takeBack` among its
  actions. That holds as well for a machine somebody parked at the Mac
  ([ADR-0272](adr/0272-a-move-is-written-down-and-comes-back.md)).
- A list has `items` and maybe `nextCursor`. The cursor is lost once the item it names is gone, with 400
  `invalidRequest`: start again.
- `If-Match` on settings. Where a person confirmed a number or a name, the request carries what they saw:
  `snapshotCount`, `snapshotId`, `savesFirst`, `fingerprints`. If it changed, 409 `changedSinceShown` and nothing
  happens.

### Files

- One POST whose body is the file. An upload that broke starts again with the same key. The Mac doesn't offer the IETF
  draft for resumable uploads.
- Paths start in a folder of the account at the screen, and in a system without a desktop in one of the machine's
  account. Nobody at a desktop's screen is `guestNotSignedIn`. The guest resolves links, refuses what leaves the home
  folder, and lists a link that leads out as `link`.
- Hidden files and names that aren't Unicode aren't listed. Folders come first. A page can be shorter than its limit.
- A name that is taken gets a number before its extension, and the answer has the name the file got.
- A folder or file that isn't there is `noSuchFile`, an upload's folder too.
- `Range` and `If-Range` for downloads and a recording's pictures and videos, one range at a time. A download's ETag
  changes with the file's size and time.

### Recordings

A device or a browser can look at what agents did on a machine, and changes nothing about it.

- `listRecordings` has the newest first, and says whether new sessions are recorded. Turning that on, deleting and
  exporting stay on the Mac: no operation does them.
- A recording has all its finished videos in order: another begins each time a person gives the machine back to the
  agent. `endReason` is a code, and a client words those it knows and leaves out any other.
- `listRecordingSteps` has what the agent did, each with the picture it saw or made, the video that shows it and its
  second there. A step no video shows has neither.
- `getRecordingMedia` brings a picture or one of the videos. The Mac compares the whole file with the SHA-256 in the
  recording's index before the first byte, and answers `noSuchMedia` for one that differs, that a person deleted, or
  that isn't a picture or a video. A program's output and an accessibility tree never leave the Mac.
- A device that is removed gets no more of a file that is under way.
- Each piece is a line in the audit trail, so a client that plays asks for large ones.

### The Mac checks everything

The generated Swift code checks types and required fields, and refuses a body's field it doesn't know, because every
object sent to the Mac has `additionalProperties: false`. It doesn't check lengths, ranges or patterns. The server has
to, and answers 400 with all wrong fields.

### Two things a person is told first

- `diskFragmented`: a snapshot, a clone or a deleted snapshot of a running Windows machine whose disk is in many pieces
  can make Windows stop answering for a while. The app says so and sends the request again with `acceptsStall`.
- `newTPMNeeded`: a copy of a machine with a TPM gets a new one. The app says what that means for BitLocker and Windows
  Hello, and sends `replacesTPM`. A copy that keeps the TPM is made only at the Mac.

## 8. Confirming with Face ID

`x-risk: confirm` marks what loses data or widens access. A lock on the button in the app isn't enough, so the Mac gets
a proof.

### A device

RFC 9421 HTTP Message Signatures, with `ecdsa-p256-sha256` and the confirmation key.

1. The app sends the request without a signature.
2. The Mac answers 401 `confirmationRequired` with

   ```
   Accept-Signature: osmates=("@method" "@path" "@query" "idempotency-key" "content-digest");keyid="<key's thumbprint>";nonce="<32 random bytes>";tag="osmates-confirm:<Mac's ID>"
   ```

   and remembers for 2 minutes that this nonce is for this device, this method, this target and this body.
   `idempotency-key` is in the list only when the request has one, and `content-digest` only when it has a body. An
   empty body counts as none. The nonce already makes the request a single one.
3. The app checks that the tag names the Mac it pinned. It works the tag out itself.
4. The app signs. iOS shows Face ID, Touch ID or the passcode, because the key can't be used without.
5. The app sends the same request with `Content-Digest` (RFC 9530, sha-256, only when there is a body),
   `Signature-Input` and `Signature` under the label `osmates`, and `created` with its own time.
6. The Mac spends the nonce, then checks the tag, the key, the exact lists of parts and of parameters, the digest of the
   body it got, and the signature. If anything is wrong it answers as in step 2, with a new nonce.

`ConfirmationMiddleware` does steps 3 to 5 for any operation that answers this way, with an Idempotency-Key or without.
So the Mac may later ask for a confirmation where it didn't, and older apps still work. Such an operation keeps its
parameters: a PATCH without a key gets `x-repeat: safe`, never a new required header. The exception is `uploadFile`,
whose body is a stream that can't be sent twice.

One operation has one risk. Where only part of what it did needs a confirmation, that part is an operation of its own:
`changeNetwork` beside `updateSettings`, `releaseSnapshot` beside `keepSnapshot`.

The app shows its own dialog before step 1, saying what is lost. `isAvailable` in the machine's actions has said
beforehand whether it can work at all, so the person isn't asked for something that would be refused.

### What it proves

- A person who can unlock this device confirmed exactly this request for exactly this Mac, within 2 minutes, once.
- Not who: anyone who knows the passcode counts, and the same signature comes from Face ID, Touch ID and the passcode.
- Not what the screen said. An app that was replaced could show other words. The Enclave protects the key, not the
  picture.
- `created` is only for the audit trail. The Mac's nonce and clock decide.
- A device without a passcode has no confirmation key, and gets 409 `confirmationInvalid`. The app says to set a
  passcode, then uses `again`.

### A browser

The 401 also holds `confirmation`: a ticket and WebAuthn request options with user verification required. The page calls
`navigator.credentials.get`, sends the result to `POST /v1/confirmations`, then sends the first request again, byte for
byte. The ticket is the challenge. `osmatesd` bound it to the passkey, the session, the method, the target and the body,
checks the assertion itself, and takes a ticket once, right or wrong. The request then runs once within 2 minutes.

## 9. Questions and answers

A question reaches a device over the API or through iCloud, and an answer goes back either way. Both are the same
tokens, so the Mac has one path for them.

| Token | Is |
|---|---|
| Question | JWS ES256 by the Mac's signing key, `typ` `osmates-question+jwt`, content `QuestionClaims` |
| Closing | the same, `osmates-closing+jwt`, `ClosingClaims` |
| Answer | JWS ES256 by the device's answer or confirmation key, `osmates-answer+jwt`, `AnswerClaims` |

In iCloud each is sealed for its reader as a compact JWE with HPKE-7. Over the API a question comes as the signed token,
in `token`, and an answer is sent sealed, as `application/jose`. An answer has one ID (`jti`): the device makes the
token once and sends the same one by both ways.

The person's private database has the zone `Questions`. Each record has one encrypted field, `sealed`: the UTF-8 JSON
array of its tokens, one for each reader. A device takes the one whose `kid` is its sealing key's thumbprint.

| Record type | Name | Written by |
|---|---|---|
| `Question` | the question's ID | the Mac |
| `Closing` | `closing-<question>` | the Mac |
| `Answer` | `answer-<question>-<jti>` | the device |

The Mac finds an answer among the zone's changes and deletes what it has read. A name nobody can foresee can't be taken
first, by a removed device that still has the Apple Account. The Mac takes a question's or a closing's name back, or
writes over it when it is taken again at once, and skips a record it can't read. Such a device could still delete records, so the app says "Sent, waiting for your Mac"
until it has the Mac's signed closing, and only then "Allowed" or "Not allowed".

iCloud needs no connection to the Mac, so a restart of `osmates-remoted` changes nothing there. When the person turns
This Network off, the Mac deletes the questions that wait, takes no answer to them, and still writes how each ended.
`getNotifications` says it when the Mac can't reach iCloud, or when the person deleted the app's iCloud data. The Mac
doesn't undo that: the device makes the zone again when notifications are turned on there.

1. The app verifies `token` and shows what it holds, not the plain `question` beside it.
2. The answer names the SHA-256 of that token. So the Mac knows which question this device got, word for word. It
   doesn't prove what the app showed of it: a reader drops members it doesn't know. The rules under "What an app can't
   show" are for that.
3. The Mac takes the first valid answer. The same answer again is a success. Another gets `questionClosed` with who and
   how.
4. The Mac's clock alone ends a question: after 10 minutes, or 30 seconds after the last call that waited for it ended.

| Answer | Signed with | Operation |
|---|---|---|
| Don't Allow | answer key | `answerQuestion` |
| Allow for exactly `quickAllow` | a device's answer key | `answerQuestion` |
| Any other Allow the question offers | confirmation key, which is the proof | `confirmAnswer` |

- The proof in the token is why `confirmAnswer` asks a device for no signature of section 8. That goes for
  `application/jose` from a device and for nothing else. JSON from a device and a token from a browser get `badToken` at
  both operations, before anything reads them. A token at `confirmAnswer` whose signature isn't the confirmation key's
  gets `badToken` too.
- A browser has no keys. It sends JSON with the entry's `digest`: Don't Allow to `answerQuestion`, and every Allow to
  `confirmAnswer`, which it confirms with its passkey as in section 8.
- The Mac works out `quickAllow` and `risk`. Only `machine` without shared folders has a `quickAllow`, and it is
  `session`: that machine holds nothing of the Mac's, and its snapshot undoes it. No other kind has one, nor has any
  other duration ([ADR-0282](adr/0282-one-yes-for-each-machine.md)). The Mac refuses an Allow signed with the answer key
  for anything else.
- A notification and the Watch offer Allow only with `quickAllow`. For any other question the Watch offers Don't Allow and
  says that an Allow is given on the iPhone or the Mac.
- What a widget or a complication shows, anybody can see: how many questions wait, the agents' and the machines' names,
  and nothing a question says.
- A question is one of eight kinds: `newMachines`, `machine`, `folder`, `file`, `forward`, `destination`, `usb` and
  `deleteMachine`. All but the first have a member of the same name with what the kind needs. An Allow is for the whole
  question. It names one of the question's `durations`, the preselected one first: `once`, `session`, `24h`, `always`.
- A question never changes. When what it is about does, as when the machine gets a shared folder, it closes as
  `replaced` and a new one comes.
- Paths, addresses and reasons come from a model. They stay out of `title`, notifications and record names. A
  notification is made of the kind, the agent's and the machine's name, or of `title` for a kind the app doesn't know,
  never of `summary`.
- A browser and a Watch get the whole question, paths and addresses included. Nobody can decide about a copy without
  them. The path and the key of the asking program are in no question.

### What an app can't show

An app from the App Store may be older than the Mac. It must not take an Allow for something it didn't show.

1. A client says a kind it knows in its own words and language, with every member of it. For any other it shows `title`
   and `summary`, which say in English everything an Allow gives.
2. A duration the app doesn't know is left out of the choice.
3. A right that is new gets a new `kind`, or a member named in `critical`. This is what `crit` does in RFC 7515.
4. An app that doesn't know the `kind`, or a name in `critical`, offers no Allow: the Mac's words, Don't Allow, and
   "Answer on your Mac". `Question.canBeAllowedHere` says which.
5. The other way round, the Mac refuses an answer with a claim or a member of `decision` it doesn't know. A later app's
   "only this" would otherwise count as "all".

## 10. Versions

`/hello` says which versions the Mac speaks. The app takes the highest it knows. Without a common one it says which side
to update: this device if the Mac speaks only later ones, the Mac otherwise.

Within `/v1` things are only added.

| Not breaking | Breaking |
|---|---|
| A new operation, event, capability, action, job or problem code | Removing or renaming any of them |
| A new field in an answer. In a question, only with `x-widens` | Such a field without it |
| A new optional field or parameter in a request, which says what announces it | Removing a field, changing its type, making an answer's field optional or a request's required |
| A new value of an open enumeration | Removing one, closing an enumeration, a new value of an `x-closed` one in an answer |
| Asking for a confirmation where none was | Refusing a caller that could call it |
| A higher limit | A lower one |
| Better words | A code with another meaning |

- Readers skip fields and events they don't know, and show an unknown value as its own text. An unknown state offers
  only what `actions` lists.
- A client sends a field or a parameter that came after 1.0 only when something the Mac answered announced it: a
  capability, a setting, a value. An older Mac refuses a field it doesn't know with 400, so nothing is dropped in
  silence, but a person should never get that far. It doesn't refuse an unknown parameter, so options go in the body.
- A value that was read has both halves of the generated type set. Compare with `Scope(.observe)` or `.known`, never
  with `.init(value1:)`: `OpenEnumeration` is generated for every one of them.
- Never name an enumeration's value `none`. The generator makes known values optional, and Swift then reads `.none` as
  nil.
- A client shows a feature when `capabilities` or `actions` has it, never by the Mac's version or the guest's system.
- `/v2` would run beside `/v1` for at least 12 months.
- The sockets have versions of their own, in their protocol names.

### How a break is found

`make check-remote-api`, which CI runs, compares the document with the one at the highest release tag, stable or beta,
since an app updates apart from the Mac:

1. `oasdiff` for paths, fields, types and enumerations, with `Tools/oasdiff-levels.txt` making every removal an error.
   It compares only what a path leads to. So `contract-check comparable` first gives a path to each schema with
   `x-sent-by`: the events' names and data, and what the signed tokens hold.
2. `contract-check compare` for what oasdiff doesn't read: `x-callers`, `x-repeat`, problem codes, closed enumerations,
   request objects that take anything, new members of a question without `x-widens`, and a schema that neither an
   operation nor `x-sent-by` brings into the comparison.

Nothing is compared for meaning. A field that keeps its name and type and says something else is found only in review.

## 11. Limits

| What | Limit | Over it |
|---|---|---|
| Connections whose handshake isn't done | 64, 16 of one address | the oldest is closed, so a stranger can't keep the phone out |
| Connections from devices | 64, 8 for one paired key | closed |
| Connections of unknown and removed keys, once the handshake shows the key | 16, 4 of one address | the oldest without a pairing under way is closed |
| Connections from browsers | 64, 16 of one address | closed |
| First whole request on a connection, or the header fields of an upload or a message to `/mcp` | 10 s | closed |
| Idle connection | 120 s | closed |
| Requests of unknown keys, all together | 20 a second | 429 |
| Requests of one device | 50 a second, 100 at once in a burst | 429 |
| Requests under way for one device | 16, long polls and streams not counted | 429 |
| Acts on one machine under way | one | 409 `machineBusy` |
| JSON body | 64 KiB, 16 KiB for pairing | 413 |
| A message to `/mcp` | 16 MiB, and 120 s from its header fields | 413, closed |
| Header fields | 16 KiB | 431, closed |
| Clipboard | 16 MiB of text | 413 |
| Upload | the guest's free space | 409 `insufficientSpace` |
| Upload without a byte | 60 s | 409 `uploadStopped`, closed |
| `wait` | 30 s | 400 |
| Page | 200 items | 400 |
| Event streams of one device | 2 | the oldest ends |
| Views of one machine | 2 | 409 `tooManyViews` |
| Terminals of one device | 4 | 409 `tooManyTerminals` |
| Confirmation nonces | 16 for one caller | the oldest goes |
| Pending questions | 64 | the agent is refused |
| Pairing | one at a time, 5 attempts for a window with a compared number | 409 `pairingBusy`, `pairingClosed` |
| Input to a screen | section 5.1 | 4002, 4005 |
| Browser sessions | 256, 12 h each, 30 min idle | 401 `signInNeeded`, the oldest goes |
| Waiting passkey challenges | 64, 2 min each | the oldest goes |

The numbers can rise in `/v1`. Those in the document are checked for a drop.

## 12. Browsers

| What | Rule |
|---|---|
| `Host` | exactly one, the tailnet name and port, or 421. Checked with `Origin` before a body is read |
| `Origin` | the page's own, on every request that isn't a GET and on the socket's upgrade, or 400 |
| Cookie | `__Host-osm`: `Secure`, `HttpOnly`, `SameSite=Strict`, `Path=/`. The Mac keeps only its SHA-256, in memory |
| Session | ends on sign-out, with its passkey, after its time, and with the way in. Its sockets end with it |
| Passkey, at every use | type, challenge, `Origin`, no cross-origin use, SHA-256 of the RP ID, user present, user verified, ES256. The sign count has to rise, unless both counts are zero, as with synced passkeys |
| A new passkey | only with an invitation made at the Mac: 10 minutes, once, and only its hash is kept. It stands after `#` in the link, so it reaches no log, and the page takes it out of the address bar |
| Without a session | 20 requests a second for all together, whatever cookie they send |
| Guest text | printable characters only, and the page sets it with `textContent` |

Every answer has `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Cross-Origin-Resource-Policy:
same-origin`, and `Cache-Control: no-store` where it isn't a picture with an ETag.

`downloadFile` and `getRecordingMedia` bring a guest's bytes to the page's own origin. So they are always
`application/octet-stream`, whatever the file is, with `Content-Disposition: attachment`. The page's scripts lie under
`/app/`, and its policy names that folder, so nothing under `/v1` can ever run:

```
Content-Security-Policy: default-src 'none'; script-src https://<name>:7332/app/; style-src https://<name>:7332/app/;
  img-src 'self' blob:; media-src blob:; connect-src 'self' wss://<name>:7332; worker-src https://<name>:7332/app/;
  manifest-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none';
  require-trusted-types-for 'script'; trusted-types osmates
```

`/`, `/passkeys/new`, `/oauth/authorize`, `/approve/<id>` and `/view/<id>` are one document, whose script reads the
address.

What a browser can't do here:

| What | Where |
|---|---|
| A machine's screen | Firefox on Android, which has no WebCodecs |
| Command, Alt-Tab, Escape and the like for the machine | everywhere but Chromium in full screen, which has Keyboard Lock |
| Web Push on an iPhone or iPad | in a tab. The page has to be on the Home Screen |
| The clipboard, files, a terminal, snapshots and settings | the page has none of them |

The name and the port stay as they are for good, because passkeys belong to them.

## 13. The audit trail

A person has to be able to see afterwards which device did what. `osmatesd` writes it, not the network process.

| What | When | With |
|---|---|---|
| Each connection of a paired device, a browser session or an agent's Mac | start, end | device, way in, address |
| Each operation that isn't a GET, and each GET that brings the guest's data out, which the document marks `x-audited: true` | before it runs, and its result | device, operation, machine, confirmed or not |
| A view and a terminal | start, end | device, address, machine. For a terminal also the account and the SSH key's fingerprint |
| Files | as the operation | name, size, direction |
| The clipboard | as the operation, and each Set and Get clipboard on the screen's socket | size, direction |
| A question's answer | once | question, who, by which way, decision, confirmed or not |
| Pairing | asked, allowed, refused, removed, new keys | device, method, address, key fingerprints |
| An arrival of a machine | asked, result | the Mac it came from |

- When the first line can't be written, nothing runs, and the answer is 503 `auditUnavailable`. A view or a terminal
  then doesn't open.
- Never in it: tokens, tickets, nonces, digits, secrets, cookies, challenges, passwords, signatures, clipboard text,
  typed text, the content of files, and what goes through a terminal. The Mac can't read that last one, which is why the
  start and the end matter.
- A refused request of a paired caller is written too. Those of unknown keys are counted and written once a minute, so
  nobody can fill the disk.
- A repeat with the same Idempotency-Key gets a line that names the first.

See also: [Architecture](architecture.md), [Threat model](threat-model.md).
