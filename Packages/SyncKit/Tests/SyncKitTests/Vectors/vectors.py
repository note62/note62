#!/usr/bin/env python3
"""Computes the expected values of EncryptionFormatTests and AgentChannelTests with an implementation independent of the Swift code.

Run (needs the `cryptography` package, version 42 or newer):

    python3 -I Packages/SyncKit/Tests/SyncKitTests/Vectors/vectors.py

The inputs are public test constants (bytes counted from a start value), never real keys. When the format changes
on purpose, bump its version, run this script and update the expected values in EncryptionFormatTests.swift.
"""
import base64
import hashlib
import subprocess
import hmac
import json
import unicodedata

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM, AESGCMSIV
from cryptography.hazmat.primitives.kdf.hkdf import HKDF


def hkdf(ikm, salt, info):
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=salt if salt else None, info=info).derive(ikm)


def b64u(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def b64(data):
    return base64.b64encode(data).decode()


key = bytes(range(32))  # the vault key of the vectors
salt = bytes(range(0x20, 0x40))

# File: "N62E" | 1 | salt | AES-256-GCM(HKDF(key, salt, "N62 file key v1"), zero nonce, aad "N62E 1\n" + path) | tag
file_key = hkdf(key, salt, b"N62 file key v1")
sealed = AESGCM(file_key).encrypt(bytes(12), b"Hello, vault\n", b"N62E 1\nNotes/a.md")
print("file", (b"N62E" + bytes([1]) + salt + sealed).hex())

# Names: AES-256-GCM-SIV(HKDF(key, "", "N62 name encryption key v1"), zero nonce, aad "N62N 1\n" + parent path)
name_key = hkdf(key, b"", b"N62 name encryption key v1")


def component(name, parent):
    return b64u(AESGCMSIV(name_key).encrypt(bytes(12), name.encode(), ("N62N 1\n" + parent).encode()))


print("name1", component("Notes", ""))
print("name2", component("a.md", "Notes"))
print("name3", component("Příliš žluťoučký.md", "Složka"))
print("longest", len(component("a" * 175, "")))

# Agent channel (ADR 0014): one key per direction, the sequence number is the nonce and part of the AAD
server_salt, client_salt = bytes([0x11]) * 32, bytes([0x22]) * 32


def agent_frame(direction, number, message):
    info = f"N62 agent channel v1\n{direction}\nvault-test".encode()
    sequence = number.to_bytes(8, "big")
    cipher = AESGCM(hkdf(key, server_salt + client_salt, info))
    return bytes([1]) + cipher.encrypt(bytes(4) + sequence, message, b"N62 agent frame v1\n" + sequence)


print("agent up 0", agent_frame("client to server", 0, b"ping").hex())
print("agent up 1", agent_frame("client to server", 1, b"ping").hex())
print("agent down 0", agent_frame("server to client", 0, b"pong").hex())

# Header
vault_id = b64u(bytes(range(0x60, 0x70)))
check = hmac.new(hkdf(key, b"", b"N62 key check v1"), vault_id.encode(), hashlib.sha256).digest()
kdf_salt = bytes(range(0x40, 0x50))
# Argon2id (RFC 9106, v1.3) with small costs for the test policy; the production default is t = 3, m = 65536, p = 1.
# Python has no Argon2 in the standard library: the tag comes from `openssl kdf` (OpenSSL 3.2 or newer).
iterations, memory_kib, parallelism = 2, 64, 1
password = unicodedata.normalize("NFC", "correct horse Příliš")
kek = subprocess.run(
    [
        "openssl", "kdf", "-keylen", "32", "-kdfopt", f"hexpass:{password.encode().hex()}",
        "-kdfopt", f"hexsalt:{kdf_salt.hex()}", "-kdfopt", f"iter:{iterations}", "-kdfopt", f"memcost:{memory_kib}",
        "-kdfopt", f"lanes:{parallelism}", "-kdfopt", "threads:1", "-binary", "ARGON2ID",
    ],
    check=True, capture_output=True,
).stdout
# The AAD binds the algorithm and every cost parameter (t, m, p), then the salt.
password_aad = (
    f"N62VAULT 1\npassword\n{vault_id}\nAES-256-GCM\nArgon2id\n{iterations}\n{b64(kdf_salt)}\n{memory_kib}\n{parallelism}".encode()
)
password_nonce = bytes(range(0x50, 0x5C))
password_sealed = AESGCM(kek).encrypt(password_nonce, key, password_aad)
recovery = bytes(range(0xA0, 0xC0))
recovery_key = hkdf(recovery, vault_id.encode(), b"N62VAULT 1 recovery wrap")
recovery_aad = f"N62VAULT 1\nrecovery\n{vault_id}\nAES-256-GCM".encode()
recovery_nonce = bytes(range(0x70, 0x7C))
recovery_sealed = AESGCM(recovery_key).encrypt(recovery_nonce, key, recovery_aad)
print("vaultID", vault_id)
print("keyCheck", b64(check))
print("pwrap", b64(password_sealed))
print("rwrap", b64(recovery_sealed))
header = {
    "format": "note62-vault",
    "version": 1,
    "vaultID": vault_id,
    "cipher": "AES-256-GCM",
    "keyCheck": b64(check),
    "kdf": {
        "alg": "Argon2id", "iterations": iterations, "memoryKiB": memory_kib, "parallelism": parallelism,
        "salt": b64(kdf_salt),
    },
    "passwordWrap": {"nonce": b64(password_nonce), "sealed": b64(password_sealed)},
    "recoveryWrap": {"nonce": b64(recovery_nonce), "sealed": b64(recovery_sealed)},
}
print("header json:")
print(json.dumps(header, indent=2, sort_keys=True, separators=(",", " : "), ensure_ascii=False))
