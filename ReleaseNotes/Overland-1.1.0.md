## Overland 1.1.0

Adds automatic reconnect and keep-alive heartbeat settings in Settings › Network, and incorporates upstream OpenConnect and GlobalProtect-openconnect protocol, reliability, and security fixes.

### Highlights
- **Auto-Reconnect on Dropped Connections**: Opt-in setting under **Settings › Network › Auto-Reconnect & Keep-Alive** detects unexpected tunnel exits, wake-from-sleep disconnects, and repeated heartbeat failures, waits for macOS network reachability (`NWPathMonitor`), and reconnects with bounded exponential backoff (`5s → 15s → 30s`). Reuses your configured sign-in method and stops immediately if authentication or authorization fails or is cancelled.
- **Periodic Keep-Alive Heartbeat**: Opt-in lightweight TCP probe (configurable interval, minimum 15s, and target host/port defaulting to the connected gateway) keeps active sessions alive across idle timeouts, monitors `utun` interface presence, pauses across system sleep/wake, and feeds liveness into auto-reconnect.
- **AES-GCM ESP MTU & Logout Timeout Fixes**: Updated the bundled OpenConnect submodule (`yuezk/openconnect` `d5094312`) to fix HTTPS and SSH stalls on AES-GCM VPNs when MTU is set to Auto and bound GlobalProtect logout waits on unreachable gateways.
- **Bundled JSON Parser & Security Hardening**: Built OpenConnect with its internal JSON parser (`--with-builtin-json`) and explicit GnuTLS selection, enforced requested-username isolation and transient-network preservation for cached cookies, and hardened Rust log redaction with literal `regex::escape` matching.

### Requirements
- macOS 14 or later. Run Overland from `/Applications` or `~/Applications` for seamless privileged helper registration.

### Notes
- GlobalProtect is a trademark of Palo Alto Networks; Overland is an independent open-source project (GPL-3.0).
