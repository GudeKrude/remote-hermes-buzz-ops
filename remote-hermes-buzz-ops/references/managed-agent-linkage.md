# Buzz Desktop managed-agent linkage

Observed with Buzz Desktop `0.5.5`. This is an internal, version-sensitive schema, not a public API.

Default Windows paths:

- Store: `%APPDATA%\xyz.block.buzz.app\agents\managed-agents.json`
- Desktop executable: `%LOCALAPPDATA%\Buzz\buzz-desktop.exe`

## Pairing model

A normally displayed external Hermes identity uses two records:

| Record | Required relationship |
|---|---|
| Keyless definition | `pubkey` empty, `runtime = hermes`, `backend.type = local`, `slug = <agent public key>` |
| Remote instance | `pubkey = <agent public key>`, `runtime = hermes`, `backend.type = provider`, `persona_id = <agent public key>` |

The remote instance retains authorization, relay, provider metadata, display state, and public identity. The keyless definition contains no agent private key.

If the instance's `persona_id` points to a missing identifier, Buzz may show the live identity under `Unknown agents` with `Configuration missing`.

## Repair invariants

- Verify the executable version before writing.
- Stop Buzz Desktop before replacement and restart it only after notifying the user.
- Decode and encode JSON explicitly as UTF-8.
- Preserve unrelated JSON objects verbatim instead of round-tripping the full store through PowerShell JSON serialization.
- Clone only a keyless Hermes definition compatible with the current store.
- Change only the affected provider instance's `persona_id`.
- Preserve `pubkey`, `auth_tag`, relay URL, provider backend and config, agent command, and credential state.
- Reject any definition containing `private_key_nsec`.
- Serialize repairs with a process mutex, detect a stopped-store change, and replace atomically.
- Validate record conservation and the exact target linkage before replacement.
- Keep a timestamped owner-only backup, report its path, and treat it as secret-bearing.

## Rollback

Close Buzz Desktop, restore the reported `.bak` file as `managed-agents.json`, and restart Buzz. Keep the backup only until the card is visible, channel-selectable, and messaging still works. The backup can contain other agents' private keys; never sync, attach, or publish it.

