---
name: remote-hermes-buzz-ops
description: Set up, update, audit, and repair local or remote native Hermes Agent gateways in Buzz, including Windows nodes operated directly or over SSH, agents that respond but appear under Unknown agents or Configuration missing, duplicate gateways, missing Buzz CLI access, and controller-side managed-agent linkage. Do not use this workflow to turn a native gateway into a Buzz-owned ACP runtime.
---

# Remote Hermes Buzz Ops

Operate a remote Hermes node and its representation in Buzz as two independent layers:

1. The native Hermes gateway connects to the relay and owns inference, memory, skills, and sessions.
2. Buzz Desktop on the controller may hold a local definition used to display and select that remote identity.

Run node-side operations either locally on the Hermes host or remotely over SSH. SSH is an orchestration option, not a runtime requirement.

Read [references/upstream-integration.md](references/upstream-integration.md) before setup. For `Unknown agents`, also read [references/managed-agent-linkage.md](references/managed-agent-linkage.md).

## Safety rules

- Use a dedicated agent identity. Never deploy the human owner's private key as the agent key.
- Never request or expose an `nsec`, owner key, auth tag, or token in chat, argv, logs, or tool output.
- Enter secrets locally with hidden input and store them only in the resolved Hermes secret environment or OS keyring.
- Tell the user before controlling or restarting Buzz Desktop.
- Back up the complete Buzz agent store before a write.
- Treat the backup as secret-bearing: keep it owner-only, never attach or sync it, and delete it after verification.
- Never alter the remote instance's `auth_tag`, `pubkey`, relay URL, provider backend, or credentials during a display-link repair.
- Treat direct edits to `managed-agents.json` as a version-sensitive fallback. Prefer an official Buzz UI or API flow when one exists.
- Keep exactly one native gateway per Hermes home or profile.

## New remote Hermes gateway

1. Inspect current official Hermes Buzz documentation, the latest stable `block/buzz` release, and the current [`tonbistudio/buzz-skills`](https://github.com/tonbistudio/buzz-skills) `hermes-in-buzz` skill.
2. Discover OS, architecture, effective `HERMES_HOME`, profile layout, Hermes version, persistence mechanism, and redacted `BUZZ_*` presence.
3. Use the upstream workflow for the dedicated identity, Buzz CLI, NIP-OA admission, owner-only policy, gateway configuration, and message verification.
4. Use SSH only for deployment and diagnostics. The Buzz client and Hermes node must connect independently to the relay.
5. On Windows, verify in the foreground before changing Task Scheduler persistence. Obtain approval before persistence changes.
6. Confirm the public key shown by Hermes matches the Buzz identity. Do not regenerate an identity merely because relay admission or channel discovery fails.
7. Require one visible DM reply and one visible channel-mention reply before declaring success.

## Repair Unknown agents or Configuration missing

1. Prove the native gateway is healthy first: one process, relay connected, expected public identity, and outbound Buzz CLI available.
2. Run the read-only controller audit:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File <skill-dir>\scripts\audit-buzz-hermes-agents.ps1
   ```

3. Confirm the provider instance has a public key but its `persona_id` does not resolve to a keyless Hermes definition whose `slug` equals that identity.
4. Prefer an official registration action. If none exists, confirm the installed Buzz version is supported, notify the user about the restart, and run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File <skill-dir>\scripts\repair-buzz-hermes-definition.ps1 `
     -AgentName '<display name>' `
     -AgentPubkey '<64 hex characters>' `
     -Apply `
     -RestartBuzz
   ```

5. Re-run the audit. Require one definition, one instance, matching `persona_id` and `slug`, no private-key field, and a running Buzz Desktop process.
6. Verify the card appears outside `Unknown agents` and is channel-selectable. This does not replace message verification.

Use `-OfflineStore` only for a disposable copied store. It never bypasses the
running-Buzz process guard; close Buzz first even when repairing a copy.

## Update Hermes or Buzz

1. Record the current version, commit, local modifications, gateway process, scheduled task, and effective home or profile.
2. Preserve local patches and configuration. Never overwrite a dirty tree blindly.
3. Update one layer at a time. Restart only the affected process and verify that no old ACP or gateway child remains.
4. Re-run identity, relay, process-count, DM, channel-mention, version, and controller-link checks.
5. Do not use the JSON repair on an untested Buzz version without explicit approval and the override flag.

## Completion report

Report separately:

- remote gateway health and exact Hermes version;
- public identity match;
- Buzz CLI and channel discovery;
- persistence and process count;
- controller definition and instance linkage;
- real inbound and outbound results;
- version overrides or deviations from the upstream workflow.

Never treat a green process or online dot as sufficient proof.
