# Community Plugin Catalog

Notch Hub uses a serverless, Git-based community catalog stored at [`Catalog/plugins.json`](../Catalog/plugins.json).
There is no central backend or telemetry service: entries are reviewed in Git pull requests, and the app fetches the catalog only when you explicitly click **Refresh Catalog**.

## Schema (`schemaVersion: 1`)

Catalog files must be valid UTF-8 JSON and no larger than **256 KiB** (`262,144` bytes).

| Field | Required | Description |
| --- | --- | --- |
| `schemaVersion` | Yes | Must be `1`. |
| `updatedAt` | Yes | Non-empty date or timestamp string (e.g. `"2026-12-29"`). |
| `plugins` | Yes | Array of plugin entry objects. |

### Entry fields

| Field | Required | Validation rules |
| --- | --- | --- |
| `id` | Yes | Reverse-DNS identifier (ASCII alphanumerics, `.`, `-`, `_`, at least two segments, 3–128 chars). Must be unique and not collide with a built-in plugin ID. |
| `name` | Yes | Display name, 1–64 chars. Control, bidi, format, and line/paragraph separator characters are rejected. |
| `shortName` | No | Optional short label, 1–24 chars. Defaults to `name`. |
| `summary` | Yes | Concise description, 1–240 chars. Control, bidi, format, and separator characters are rejected. |
| `author` | Yes | Author or maintainer name, 1–64 chars. |
| `category` | Yes | One of `communication`, `developer`, `media`, `productivity`, `system`. |
| `systemImage` | Yes | SF Symbol name using `[A-Za-z0-9._-]`, 1–64 chars. |
| `version` | Yes | Strict `MAJOR.MINOR.PATCH` semantic version. |
| `minSDKVersion` | Yes | Minimum required `NotchPluginSDK` version in strict `MAJOR.MINOR.PATCH` format. |
| `repositoryURL` | Yes | Strict `https://` URL with a host and no embedded credentials. |
| `homepageURL` | No | Optional strict `https://` URL with a host and no embedded credentials. |
| `license` | Yes | SPDX identifier or short license name, 1–64 chars. |
| `sha256` | No | Optional 64-character lowercase hexadecimal SHA-256 digest for a published executable release artifact. |
| `permissions` | No | Array of declared `PluginPermission` raw values (defaults to `[]`). |

## PR Submission Checklist

1. Add your entry to `Catalog/plugins.json` and update `updatedAt`.
2. Confirm `id` matches your plugin's `manifest.json` and does not collide with built-in or existing catalog entries.
3. Verify `repositoryURL` (and optional `homepageURL`) use `https://` with no embedded credentials.
4. Set accurate `version`, `minSDKVersion`, `license`, and `permissions`.
5. If providing `sha256`, compute the lowercase 64-character hex digest of the exact release executable.
6. Run `swift test --filter ExternalPluginCatalogTests` to validate `Catalog/plugins.json`.

## SHA-256 Trust Pinning Rules

- The catalog is **informational only**. Refreshing or browsing the catalog never downloads binaries, never installs `.notchplugin` bundles, and never grants trust.
- External plugins stay disabled and untrusted until you place the bundle in the External Plugins folder and explicitly approve its executable's SHA-256 digest in **Settings › Plugins › External Plugins**.
- If an approved executable changes on disk, Notch Hub automatically invalidates its trust record and disables the plugin until you explicitly re-approve the new digest.
- When a catalog entry includes `sha256`, you can compare it against the SHA-256 prefix shown in Notch Hub's trust dialog before approving.

## Browsing or Fetching a Custom Catalog URL

1. Open **Settings › Plugins › External Plugins**.
2. Expand **Community Catalog** (collapsed by default).
3. Click **Refresh Catalog** to fetch `Catalog/plugins.json` from GitHub over HTTPS. Nothing is fetched automatically on app launch or when opening Settings.
4. To use a self-hosted or fork catalog programmatically, pass a strict `https://` URL to `ExternalPluginCatalogStore(catalogURL:)`. The fetcher uses an ephemeral `URLSession` (no cache, no cookies), refuses non-HTTPS redirects, requires HTTP `200`, and caps responses at 256 KiB.
