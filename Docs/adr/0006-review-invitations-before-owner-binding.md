# Review a new invitation while the sender is offline

This changes the order of recipient review in ADR 0001 and the empty setup hierarchy in ADR 0002. Their account binding, private recipient checks, native delivery and reciprocal permission rules still apply.

At send time, save a review copy alongside the setup share and the owner's private directory in one transaction. Store it in the existing encrypted directory payload on a separate child of the setup root. Only the private parentless directory retains the authoritative draft. The child contains the sender's display name, proposal ID, scopes, creation time and expiry. It carries no calorie data, mutation ID, publisher credentials or permission grants.

After accepting the CloudKit metadata share, the recipient can review the choices and accept or decline without the sender's app running. Verify the child against the setup root, zone owner, creator and last editor. Derive identities from CloudKit. Save the decision in the recipient's account store. Acceptance adds a cancellable People row while setup finishes. Cancelling replaces the local decision with a decline. A recipient who changes phones before the reply reaches the owner-controlled protocol may have to review again.

When the sender returns, the existing participant checks produce the owner-controlled proposal. Only a fresh matching proposal can turn a saved reply into a consent operation. Check both accounts, connection, proposal ID, base revision, scopes and dates. Discard an expired or withdrawn reply. A different proposal needs fresh review. Both sides still need reciprocal readiness for each scope before exchanging data. Remove the review copy after binding or withdrawal. Older invitations without a review copy follow the existing discovery path.

Verify on two physical iPhones. Keep the sender's app unavailable from before the first link open through the recipient's decision. Check the saved choice and absence of grants, then bring the sender back and verify both sides establish sharing without a second tap.
