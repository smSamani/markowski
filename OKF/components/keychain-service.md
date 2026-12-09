---
type: Swift Type
title: KeychainService
description: Stores and retrieves AI provider API keys via macOS Keychain Services, including migration of legacy preferences.
resource: MarkView/Services/Security/KeychainService.swift
tags: [component, security, keychain]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# Credential storage

Provider keys use generic password items under the service `com.markview.app.apikeys` and the provider’s account name. Saving updates existing items in place. New items prefer the data-protection Keychain. Builds missing its entitlement can use the macOS login Keychain. Settings surfaces save and removal errors.

Older builds could store base64 in preferences when the Keychain failed. On lookup, an existing Keychain item takes precedence. A legacy-only value is migrated through the secure save path and its preference is removed after success. When migration fails the old value remains recoverable and is not returned to a provider. No new keys are written to preferences.
