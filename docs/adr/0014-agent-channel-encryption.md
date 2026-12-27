# ADR 0014: Encrypting the connection of the remote agent

- Status: accepted (issue #1090)
- Date: 2026-12-27

## Context

A remote agent talks to note62d over a WebSocket (`<vault>/.note62d/acp`). With encrypted transfer (ADR 0008) synchronization is encrypted by the app, but this connection is protected by TLS only, so a proxy that terminates TLS reads the conversation and the notes in it. The owner decided to encrypt it with the vault key.

## Decision

It applies when the vault on the server uses encrypted transfer. Every WebSocket message of the protocol, in both directions, is sealed. The code is `AgentChannel` in SyncKit, shared by note62d and the apps, with CryptoKit on Apple platforms and swift-crypto on Linux (the same primitives as ADR 0008).

### Handshake

A client that can do this says so on the upgrade with the header `X-Note62-ACP-Encryption: 1`. Both greetings go in the clear, as text frames: `{"version":1,"salt":"<base64 of 32 random bytes>"}`.

1. The server sends its greeting (the offer) first, with a new random salt for this connection and `vaultID`, the ID of the vault from its header (the apps do not keep it; a changed one only makes nothing open).
2. The client answers with its own greeting, with its own new salt.
3. Both derive the keys. Every later message is a sealed binary message, starting with the hello of the protocol.

The server accepts one answer to an offer, so it never derives the same keys twice.

A fresh salt from **both** sides means that nothing recorded in one connection opens in another, whichever side the recording is replayed to. Neither side can force the keys of an earlier connection.

The handshake itself proves nothing about the other side. A side that does not have the vault key cannot produce a message that opens. The server therefore **starts nothing** (no agent process, no change in the vault) before the first sealed message of the client has opened; that message is `configure`.

### Keys

One key per direction, HKDF-SHA256:

| Input | Value |
| --- | --- |
| input key material | the vault key (32 bytes) |
| salt | server salt (32 B) followed by client salt (32 B) |
| info | `N62 agent channel v1\n<direction>\n<vault ID>` (UTF-8), direction `client to server` or `server to client` |
| length | 32 bytes |

The info string is used for nothing else, so these keys are independent of the content, name and check keys of ADR 0007 and 0008.

### Message

`version (1 B, value 1) | AES-256-GCM ciphertext | tag (16 B)`

- Each direction has a 64-bit sequence number starting at 0. It is **not sent**: both ends count.
- Nonce (12 B): four zero bytes and the sequence number, big-endian. A key is used by one connection and one direction only, so a nonce is never used twice with a key.
- Authenticated data: `N62 agent frame v1\n` followed by the sequence number (8 B, big-endian).
- A message is 17 bytes longer than its content. The limit of the message size of the server applies to the content.

A changed, replayed, reordered or left out message does not open.

### Failure

Any failure (a tag that does not match, an unknown version, a message in the clear, a bad greeting, a missing key) closes the connection with code 1008 and **no reason text**, and nothing more is opened or sealed in that direction. The other side learns only that the connection was closed. There is no error message, no retry inside the connection and no second attempt with other parameters.

### No downgrade

Whether a connection is encrypted comes from the settings of each side, **never from the other side**.

- The server of a vault with encrypted transfer always sends the offer, accepts only a greeting of a version it knows and then only sealed messages. Without the vault key (a locked server) there is no connection (close 1013).
- A client whose header does not fit the vault (an app without this feature, or one that expects encryption of a vault without it) gets one message, `{"event":"hello","protocol":2,"encryption":"required"}`, and is closed: every app of the protocol reports it as another version and does not try again. Nothing is started. The app and the server of an encrypted vault therefore have to be updated together.
- The app asks for encryption when the agent runs on the server of the encrypted synchronization of the vault, told apart by the host name. An agent on another server is protected by TLS only, and the server of an encrypted vault refuses a client that does not ask (so another spelling of the same server does not connect in the clear).
- Such a client closes the connection when the server does not send the offer, offers another version, or when the key cannot be had. It never sends the protocol in the clear.
- A side of a vault without encrypted transfer does not continue with a side that asks for encryption.
- A vault without encrypted transfer works as before: TLS only, with the warning of the app.

A future version of the format gets a new `version` and new label strings. A side that wants it does not accept the older one.

## What it does not protect

- **Length and timing** of the messages, their number and direction. A message is as long as its content plus 17 bytes; there is no padding.
- **The server itself.** note62d holds the plain vault and, unlocked, the key. Whoever controls the server reads everything.
- **What happens around the channel:** the address and name of the vault in the URL, the token in the `Authorization` header (TLS only, as for synchronization), and the greetings.
- **The agent's own traffic** to its model provider.
- **MCP and iCal** stay TLS only: their clients cannot decrypt.
- **Cutting the connection**, at any point. A cut at the end looks like an ordinary end of the connection; the protocol above must not take a missing answer for a success.
- **Forward secrecy.** Whoever records the connection and later learns the vault key can decrypt it, as with encrypted transfer.

## Alternatives not chosen

- A key exchange between the two sides (X25519, or hybrid with ML-KEM) signed with the vault key would add forward secrecy. It is more protocol for a threat that the vault key already decides: whoever has the key reads the vault itself.
- Sealing with a random nonce and sending the sequence number: more bytes on the wire and more that the other side chooses.
