# Security

Do not include an `nsec`, owner key, auth tag, API token, live relay URL, or unredacted agent store in an issue, pull request, log, or test fixture.

Report a suspected credential exposure through a private GitHub security advisory. Revoke or rotate an exposed credential before attempting repository-history cleanup.

The repair script touches a local Buzz Desktop configuration store. Its owner-only
backup can contain private-key fields belonging to other locally managed agents.
Do not sync, attach, or publish that backup. Delete it after the card, channel
selection, and message flow have been verified.

