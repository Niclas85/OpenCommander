# Publisher desktop OAuth — Mac and Linux

Both builds accept the same **optional public application identities**. End users
sign in with their own cloud account; they do not create their own Azure project
when an approved publisher identity is supplied. No publisher identity is enabled
by this change. Provider approval, production limits and a real authenticated
round trip must be verified separately before advertising universal sign-in.

On Mac, choose **Connections → Add connection → Google Drive online** to start
browser sign-in directly. To use an existing Google desktop app registration,
choose **Google Drive — Custom desktop app registration (optional)** from the
same menu or from **Settings → Add location**. Enter both the desktop client ID
and its secret before starting sign-in. The standard entry uses the bundle
identity or the verified backend default when no identity is bundled.

The assistant verifies a directory listing before saving the new connection.
Existing configurations and accounts stay in place during setup. Cancelled and
failed attempts produce no saved location. Any private setup configuration is
kept outside the repository.

When signing in again to a saved Google Drive connection, OpenCommander reuses
the desktop registration in that connection's private configuration when one
is present. A complete pair entered explicitly overrides it for the new sign-in.
Existing account tokens stay with the old connection until the replacement
has been authorised and its folder verified.

Google's `403 rate_limit_exceeded` for the shared rclone application limits new
authorisations for that OAuth client. Keep working saved connections registered.
For a new connection that needs a different client, use the publisher's
configured build or the optional own desktop registration.

## Use saved passwords on Mac

Google Drive, OneDrive and Dropbox open the provider's sign-in page in the
browser. Use the password or passkey offered by that browser. While the sign-in
is pending, use **Open With** to continue in an alternative browser such as
Safari, which can use Apple Passwords when Password AutoFill is enabled.
OpenCommander receives the OAuth result from the provider.

In the direct iCloud Drive assistant, the Apple Account, password and
verification-code fields declare their purpose to macOS AutoFill. Select an
entry when the system or your enabled password manager offers one. The choice
depends on the macOS version, password manager and domain eligibility.
OpenCommander does not query the system's website-password database. The
assistant also accepts manual entry.

## Package an identity

Provide these environment variables to the Xcode build, matching `linux/build.sh`:

- `OPENCOMMANDER_GOOGLE_OAUTH_FILE`: official Google JSON exported for an
  **installed desktop** application; only its desktop ID/secret are packaged.
- `OPENCOMMANDER_ONEDRIVE_OAUTH_FILE`: JSON with exactly `client_id` (GUID) and
  `flow` set to `pkce`.
- `OPENCOMMANDER_DROPBOX_OAUTH_FILE`: JSON with exactly `client_id` (public app key)
  and `flow` set to `pkce`.

Store the input files outside source control (for example the ignored
`release/private-oauth/`). Microsoft/Dropbox server secrets, user tokens, Google
web/service-account exports and additional account fields are refused. Bundle
resources are generated with the **same validator** as Linux. A rebuild without
opt-in removes stale identities from the build product, not from user profiles.
Never hand-edit or commit credential-bearing `rclone.conf` files.

## Register the provider

For public OneDrive/Dropbox clients permit the exact desktop callback
`http://localhost:53682/`. Microsoft uses the `common` authority (organizational
and personal accounts) and `Files.ReadWrite.All offline_access User.Read`. Dropbox
requests offline access plus `account_info.read`, `files.metadata.read/write`,
`files.content.read/write`, and `sharing.read/write`, as the Linux reference does.
Enable the matching permissions in the provider registration; organizations may
require their administrator's consent. Scopes and production availability are
not silently widened by OpenCommander.

The flow uses fresh state and S256 PKCE, accepts callbacks only on 127.0.0.1 with
matching state/Host, requires a refresh token and exchanges codes only at fixed
official HTTPS endpoints. The callback and exchange are bounded and cancellable;
provider responses, codes and tokens are not shown in History or logs. Tokens are
written only after a successful exchange to a fresh 0600 user configuration.
OneDrive drive selection and a fresh directory check must also succeed before
saving the location. A browser website login by itself is not a file connection.

Provider references: [Microsoft authorization-code/PKCE flow](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow),
[Microsoft desktop redirect rules](https://learn.microsoft.com/en-us/entra/identity-platform/reply-url),
[Dropbox OAuth](https://docs.dropboxapi.com/dropbox-api/docs/oauth).

## Verification

`sh tests/run-cloud-oauth-tests.sh` checks shared schemas, an RFC S256 vector,
callback rejection/denial/bounds, occupied port, timeout/cancellation, a real
synthetic loopback socket, bounded mock HTTP responses, private new-file writes,
existing-account preservation, and publisher packaging. It uses **no real account**
and is not a provider production-approval or live-authentication test.
