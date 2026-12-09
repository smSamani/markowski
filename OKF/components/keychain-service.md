---
type: Swift Type
title: KeychainService
description: Stores and retrieves AI provider API keys via macOS Keychain Services only — data-protection keychain first, login keychain second, never plaintext.
resource: MarkView/Services/Security/KeychainService.swift
tags: [component, security, keychain]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# What it does

A singleton (`KeychainService.shared`) wrapping `SecItemAdd` /
`SecItemCopyMatching` / `SecItemDelete` under one `serviceName`
(`com.markview.app.apikeys`), keyed per call by an `account` string (see
`AIProviderType.keychainAccount` in [ai-provider](ai-provider.md)).
Items are stored with `kSecAttrAccessibleAfterFirstUnlock`.

# Which keychain

`saveKey` tries the data-protection keychain
(`kSecUseDataProtectionKeychain: true`) first and the classic login keychain
second. The data-protection keychain needs a keychain-access-groups
entitlement that an ad-hoc-signed build lacks, so on such builds the login
keychain is the normal path, not an edge case. `getKey` and `deleteKey`
look in both.

# No plaintext fallback

Earlier builds wrote the key base64-encoded into `UserDefaults`
(`secure_<account>`) whenever `SecItemAdd` failed — a plaintext plist that
any process running as the user could read, and that went into backups.
That fallback is gone: if both keychains refuse, `saveKey` throws a
`KeychainError` whose message names the Keychain's own reason, and
[AISettingsView](../views/ai-settings-view.md) shows it. A key found under
the legacy `secure_<account>` default is migrated into the Keychain on first
read and the plaintext copy deleted.

# Save semantics and caching

`saveKey` updates the existing item in place (`SecItemUpdate`) and adds
only when there is none, so a failed add can no longer lose a working key
the way delete-then-add could. Reads are cached in memory (keys only change
through this class), because the model picker asks for every provider's key
on each SwiftUI evaluation and every Keychain query is an IPC round trip.
