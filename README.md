# Remote Hermes Buzz Ops

Experimental Codex skill for operating a remote native Hermes Agent gateway in Buzz and repairing a specific Buzz Desktop presentation failure: an externally managed agent is online but appears under **Unknown agents** with **Configuration missing**.

This project complements, rather than replaces, [`tonbistudio/buzz-skills` → `hermes-in-buzz`](https://github.com/tonbistudio/buzz-skills/tree/main/hermes-in-buzz). Use the upstream skill for identity creation, Buzz CLI installation, NIP-OA authorization, gateway configuration, and end-to-end messaging. Use this skill for controller-side diagnosis, Windows persistence checks, upgrades, and the guarded definition-link repair.

## Status

Experimental. The repair targets an internal Buzz Desktop JSON structure, not a public API. It was tested with:

- Buzz Desktop `0.5.5`
- Windows PowerShell `5.1`
- PowerShell `7`
- Native Hermes gateways represented as external provider agents

The repair refuses untested Buzz versions unless the operator explicitly overrides the guard.

## Safety model

- Never accepts private keys or auth tags as command-line parameters.
- Never copies an agent private key into Buzz Desktop.
- Preserves the existing remote instance, authorization, relay, and provider metadata.
- Creates an owner-only backup before stopping Buzz Desktop or replacing the store.
- Preserves unrelated JSON records verbatim and changes only the target link records.
- Validates record conservation and the exact definition/instance relationship before writing.
- Uses a cross-session per-user mutex, rechecks the stopped store, and performs an atomic replacement without overwriting the pre-stop backup.
- Requires a user heads-up before restarting Buzz Desktop.

## Install

Copy the `remote-hermes-buzz-ops` directory into the active Codex skills directory, preserving its nested files. Start a new Codex task so skill discovery refreshes.

## Test

On Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-Skill.ps1
```

Tests use only disposable fixtures. They do not access the live Buzz Desktop store.
Set `RHBO_PRIVATE_MARKERS` to an untracked text file with one deployment-specific
marker per line to add a local disclosure scan without publishing the deny-list.

## Scope boundary

This does not turn a native Hermes gateway into a Buzz-owned ACP runtime. It also does not prove message delivery. A complete rollout still requires one visible DM reply and one visible channel-mention reply.

## Support

No compatibility or maintenance guarantee is provided. Pin a tested version before operational use. If Buzz introduces an official external-agent registration API, prefer it and retire the JSON fallback.

