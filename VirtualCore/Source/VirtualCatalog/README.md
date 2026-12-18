# VirtualCatalog

This directory includes models and associated logic used by VirtualBuddy to inspect and resolve downloadable restore images for virtual machines.

The VirtualBuddy GitHub repository contains two current restore image catalogs:

- `ipsws_v2.json`: for macOS virtual machines
- `linux_v2.json`: for Linux virtual machines

In order to avoid hitting GitHub too frequently and provide server-side logic, I run a small function on Cloudflare that the app talks to via HTTP.

The server fetches the appropriate JSON file from the repository based on the request path, performs any compatibility conversions depending on the client version, then returns the catalog in the response, caching it on the CDN for a short period.

## macOS Beta Profiles

The [beta profile catalog](../../../data/beta_profiles_v1.json) has its own schema and authenticated API route, `GET /v2/beta-profiles`. Changes to restore images leave this file untouched. The host downloads immutable signed files from [BetaProfiles](../../../data/BetaProfiles) on demand.

`vctool catalog betaprofile add` covers every build of the target major by default. Use `--min-guest` to include an earlier release for upgrades or `--max-guest-exclusive` to narrow coverage. For an exception, add a separate rule with a unique ID and one or more `--build` options. All other builds keep using the general rule.

Run `vctool catalog betaprofile verify -o data/beta_profiles_v1.json` to verify the index and all referenced profiles with public certificates. The [publishing guide](../../../Documentation/Development/BetaEnrollmentPlan.md#2-generate-sign-and-register-with-vctool) includes a complete `add` example. The other publishing commands use the same `--identity`, `--expires-at`, and `-o` options. Use `renew` before expiration or `remove --id <rule>` to withdraw an entry. Keep old files for cached revisions.

The host, guest, and publisher require a trusted Developer ID Application certificate for Team ID `8C7439RJLG`. The SHA-256 fingerprint passed to `--identity` selects a local Keychain identity. For [certificate renewal](../../../Documentation/Development/BetaEnrollmentPlan.md#replacement-and-signer-changes), use the new fingerprint and re-sign the catalog and active profiles before the previous certificate expires.

For local testing, set the host Debug scheme’s `VB_BETA_PROFILE_CATALOG` environment variable to the absolute path of a signed index. The host reads profiles from the adjacent `BetaProfiles` directory. This replaces network access for this feature only. The host and guest still verify signatures and eligibility. Clear the variable to resume using the API.

## Adding New Versions of macOS

To add a new version of macOS to the catalog, use `vctool`, which is included as part of VirtualBuddy.

If you have installed VirtualBuddy in `/Applications`, then `vctool` will be available at `/Applications/VirtualBuddy.app/Contents/MacOS/vctool`.

You may symlink `vctool` to a directory in your `PATH` or just add the corresponding `VirtualBuddy.app/Contents/MacOS` directory to your `PATH` to make running the tool more convenient.

You will also need to clone the VirtualBuddy repository itself so that you can open a pull request with the updated catalog after running `vctool`.

To add a new release to the catalog, use the `vctool catalog image add` command:

```bash
USAGE: vctool catalog image add --ipsw <ipsw> --channel <channel> --name <name> --output <output> [--force]

OPTIONS:
  -i, --ipsw <ipsw>       URL to the IPSW file.
  -c, --channel <channel> ID of the release channel (devbeta or regular).
  -n, --name <name>       User-facing name for the release (ex: "macOS 15.0 Developer Beta 4").
  -o, --output <output>   Path to the software catalog JSON file that will be updated.
  -f, --force             Replace existing build if it already exists in the catalog.
  -h, --help              Show help information.
```

Assuming you have cloned the VirtualBuddy repository in `~/Developer/VirtualBuddy`, here's an example of how you could add a new image to the catalog:

```bash
vctool catalog image add \
    -i 'https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-44534/CE6C1054-99A3-4F67-A823-3EE9E6510CDE/UniversalMac_15.5_24F74_Restore.ipsw' \
    -c regular \
    -n 'macOS 15.5' \
    -o ~/Developer/VirtualBuddy/data/ipsws_v2.json
``` 

If successful, the `ipsws_v2.json` file in your clone of the VirtualBuddy repository will have the new macOS release added to it.

You may then create a new branch in your fork and submit a pull request.

Shortly after a pull request that updates the software catalog is merged, the updated catalog is picked up by the server, making any new OS releases available in the app.

## Updating Existing Versions

If an OS build that's already in the catalog needs to be updated, just use the same command but add the `--force` flag so that it doesn't complain about the version already being in the catalog. Any changes made to the title, channel, or other properties will be updated.

## ⚠️ Important Note About New Major Versions

Adding new major OS versions (ex: macOS ~16~26) requires additional work because a corresponding release group has to be added, and that requires the availability of image assets that follow a certain specification used by the app.

For that reason, adding major new OS versions is currently reserved to the maintainer of the repository (@insidegui).

## Requiring a Minimum VirtualBuddy Version

Set `minVersionApp` on a requirement set to require a minimum VirtualBuddy version for every restore image referencing it. For example:

```json
{
  "id": "macOSExample",
  "minCPUCount": 2,
  "minMemorySizeMB": 4096,
  "minVersionHost": "15.0.0",
  "minVersionApp": "3.0.0"
}
```

The field is optional; omitting it preserves the existing behavior. Versions use the same `SoftwareVersion` format as `minVersionHost` and are compared to the installed app's version. When the app is too old, the catalog displays an update requirement with actions to check for updates and open GitHub releases. Host OS and device support requirements still apply.

Older VirtualBuddy clients that predate this field ignore it; it cannot retroactively enforce requirements in those clients.
