# Relationship to `hermes-in-buzz`

Authoritative upstream skill:

https://github.com/tonbistudio/buzz-skills/tree/main/hermes-in-buzz

## Reuse upstream for

- dedicated agent identity creation;
- secure credential entry and storage;
- Buzz CLI installation;
- NIP-OA owner attestation for a closed relay;
- canonical Hermes gateway configuration;
- OS-specific persistence;
- real DM and channel-mention verification.

## This skill adds

- remote Windows deployment and update checks;
- awareness of effective Hermes homes and multiplexed profiles;
- preservation of local patches and old-process detection during upgrades;
- diagnosis of a healthy remote identity that Buzz Desktop classifies as `Unknown agents`;
- a guarded, version-checked fallback for repairing the controller-side definition link.

The fallback changes presentation and channel-selection metadata. It does not move the Hermes runtime into Buzz Desktop and does not create an ACP runtime.

## Important distinction

SSH may be used to install and diagnose a remote gateway. It is not part of the runtime message path. The Buzz client and Hermes gateway connect independently to the relay.

