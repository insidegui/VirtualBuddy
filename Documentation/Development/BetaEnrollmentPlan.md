# macOS Beta Updates in VirtualBuddyGuest

**Design and publishing guide · December 17, 2026.** A maintainer uses `vctool` to generate and sign each removable `.mobileconfig` once and register it in the [beta profile catalog](../../data/beta_profiles_v1.json). The host supplies the matching signed file to VirtualBuddyGuest. The user reviews and installs it in System Settings inside the VM. Both apps preserve the original signed bytes.

**Status.** The worker route, publisher, catalog client, guest transport and guest UI are implemented. The [signed catalog](../../data/beta_profiles_v1.json) covers the four Developer Beta tracks in [discussion #194](https://github.com/insidegui/VirtualBuddy/discussions/194). Each rule covers all builds in its version range. Deployment of `GET /v2/beta-profiles` and publication of the index and files are separate release steps.

| Running guest | Same-major Developer Beta | Optional upgrade |
| --- | --- | --- |
| Sonoma 14.x | 14 | Sequoia 15 |
| Sequoia 15.x | 15 | Tahoe 26 |
| Tahoe 26.x | 26 | Golden Gate 27 |
| Golden Gate 27.x | 27 | — |

These are profile choices. Apple determines which updates, if any, Software Update offers. The macOS 27 profile is the only one tested in a VM so far.

**Evidence.** The [signed profile test](BetaEnrollmentResearch.md#signed-profile-verification) reproduced the [clean VM result](BetaEnrollmentResearch.md#removable-profile-test). The 27.4 beta appeared without iCloud sign-in or enrollment commands and remained available after reboot. The native Beta Updates selector was absent. Discovery of a *later* beta after installing an update and restoration after removal remain unconfirmed.

## User experience

1. Add **macOS Beta Updates…** beside Service Tunnels in [GuestDashboard](../../VirtualBuddyGuest/Dashboard/GuestDashboard.swift). Present a window through [GuestWindowManager](../../VirtualBuddyGuest/Windows/GuestWindowManager.swift). Show the running guest version and build. Keep this separate from VirtualBuddy’s own **Join Beta** setting.
2. Keep **Open Beta Updates in System Settings** available independently of the catalog. Try the [direct link](https://www.kevinmcox.com/2023/06/enabling-macos-betas-with-a-munki-nopkg/) with `?action=showBetaUpdates` and offer **Open Software Update** if macOS ignores it.
3. Under **Experimental**, list verified matches. Start with Developer Beta. Label a major upgrade explicitly, such as **Upgrade to macOS 27 Developer Beta**. Never migrate a remembered choice to the next major release.
4. **Review Beta Profile…** explains the effect on update checks for all users of the VM, the expected signer, what data is exchanged, and how to remove the profile. Recommend duplicating the VM first. On confirmation, request and verify the file, then open it in the guest. Guide the user through [review and installation in System Settings](https://support.apple.com/guide/mac-help/mh35561/27/mac/27). The user can cancel or decline any macOS authorization prompt.
5. Report **Profile ready for review** after handoff. Keep installation, the observed update offer, and native enrollment as distinct states. **Open Software Update** opens `x-apple.systempreferences:com.apple.Software-Update-Settings.extension`. Leave scanning, downloading, license acceptance, installation, and restart to macOS. Offer **Refresh Profiles** and [troubleshooting](https://github.com/insidegui/VirtualBuddy/discussions/194) if nothing appears.

## 1. Dedicated catalog and API

The [catalog service](../../VirtualCore/Source/VirtualCatalog/README.md) reads `data/beta_profiles_v1.json` from the VirtualBuddy repository’s main branch. The API route version and file schema version evolve independently. Only a new, empty repository needs the following bootstrap file.

```json
{
  "apiVersion" : 1,
  "profiles" : [],
  "revision" : 0
}
```

* **Worker.** `GET /v2/beta-profiles` uses the existing `apiKey` check and returns the JSON index. Production uses the fixed GitHub path. Development uses `src/data/dummy.json` with `isDevelopmentDummy`. The worker checks the schema version, revision, and array shape. It never fetches profile binaries or applies restore-image conversions. Success uses the existing 30-second cache policy. Errors are uncached, including 403 for authentication, 405 for other methods, and 503 for unavailable or malformed upstream data.
* **Models.** Add `BetaProfileCatalog` and `BetaProfile` in [VirtualCatalog](../../VirtualCore/Source/VirtualCatalog/SoftwareCatalog.swift), sharing `CatalogModel` for entries and `SoftwareVersion` for comparisons. Give the index its own reader and writer. No dependency on groups, channels, or releases from a second request.
* **Published revisions.** Reserve revision zero for the empty bootstrap file. For subsequent revisions, include `expiresAt` (UTC) and `signature`. The signature protects eligibility, expiry, withdrawal, and the mapping to each file. The profile’s own signature protects what macOS installs.

Each entry describes one eligibility rule and one immutable file.

| Field | Contract |
| --- | --- |
| `id`, `strategy` | Unique stable rule ID, e.g. `goldengate-devbeta`, and `mobileAssetProfile.v1`. |
| `targetMajor`, `channel` | Target macOS major and track, e.g. `27` and `devbeta`. Derive user-facing labels locally. |
| `source.min`, `source.maxExclusive`, optional `source.builds` | Inclusive lower and exclusive upper bounds on the running guest version. A build list further restricts the range to exact matches. |
| `url` | HTTPS URL derived from `https://raw.githubusercontent.com/insidegui/VirtualBuddy/main/data/BetaProfiles/` and `<sha384>.mobileconfig`. Require an exact match to the derived URL. |
| `size`, `sha384` | Byte count and lowercase 96-digit hexadecimal SHA-384 of the final signed file. Several rules can reference the same file. |

Use the running guest’s OS and build, independent of the host and the original IPSW. Reject unknown strategies, downgrades, invalid ranges, and conflicting rules. Prefer a matching build-specific rule over the general rule for the same target and channel. A missing or unlisted build falls back to the general rule. Reject ties.

## 2. Generate, sign, and register with vctool

[`vctool catalog betaprofile add`](../../VirtualBuddy/CommandLine/vctool/BetaProfileCommand.swift) defaults to the entire target major. With `--target-major 27`, omitting both guest bounds covers 27.0.0 up to, but excluding, 28.0.0. Set `--min-guest 26.0.0` to offer the same profile as an upgrade on Tahoe. Use `--max-guest-exclusive` to end coverage earlier if needed. New builds within the range require no catalog change.

**Maintainer command.** This example adds the Golden Gate rule. Use a future UTC expiration when publishing. To replace an existing rule, add `--force`. Set `PROFILE_SIGNER_SHA256` to the 64-digit SHA-256 fingerprint of the Developer ID Application certificate to use in Keychain. This selects the local signing identity when several certificates are valid. The private key stays in Keychain.

```sh
vctool catalog betaprofile add \
    --id goldengate-devbeta \
    --target-major 27 --channel devbeta \
    --min-guest 26.0.0 \
    --audience 621ba5ab-54b6-4a71-891a-425ac0ce4551 \
    --catalog-file 'index-27seed-27-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog.gz' \
    --identity "$PROFILE_SIGNER_SHA256" --expires-at 2027-03-01T00:00:00Z \
    -o data/beta_profiles_v1.json
```

**Build exceptions.** If one build needs different settings, run `add` with a distinct ID, the alternate settings, and `--build <build>`. Repeat the flag for other builds that need the same exception. Keep the general rule in place. Both the version range and build must match for the exception to win. Remove just the exception to restore the general rule for those builds.

1. **Validate inputs.** Parse the source range, repeatable `--build` restrictions, known target/channel, audience UUID, and future expiry. Accept only a bounded ASCII Apple catalog basename for that target and track. Reject separators, escapes, queries, fragments, and traversal. Construct the URL under `https://swscan.apple.com/content/catalogs/others/`. Do not accept a plist template, arbitrary keys, shell commands, or a caller-supplied download server.
2. **Generate.** Serialize an XML property list with the [tested structure](BetaEnrollmentResearch.md#removable-profile-test). Use a single removable, system-scoped `Configuration` with one `com.apple.ManagedClient.preferences` payload. In `com.apple.MobileAsset` allow one `Forced` entry containing only `MobileAssetAssetAudience` and `MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate` under `mcx_preference_settings`. Use a fixed production profile identifier, child identifier and stable UUIDs distinct from the lab fixture. Include the target, track, scope, publisher, and removal instructions in the signed display metadata.
3. **Sign locally.** Resolve exactly one matching Keychain `SecIdentity` with an accessible private key. Validate the selected certificate with the [shared publisher policy](../../VirtualCore/Source/VirtualCatalog/BetaProfileSignature.swift) before signing. Show the selected identity and fail on ambiguity, missing key, failed trust, or cancellation. Use `CMSEncoder` with SHA-256, attached XML content, and the required certificate chain to produce [DER-encoded CMS Signed Data](https://developer.apple.com/documentation/devicemanagement/configuring-multiple-devices-using-profiles). Keep key access in the maintainer command. Never export a key, fall back to unsigned XML, or select the first available identity.
4. **Verify and stage.** Use `CMSDecoder` to check the signer, trust, and signature. Compare the embedded bytes to the generated XML and validate the payload with the same code the apps will use. Compute `size` and `sha384` over the complete DER file. Stage it beside the index under `BetaProfiles/<sha384>.mobileconfig`. Reuse identical bytes and never overwrite a different file at an existing path.
5. **Register.** Upsert the rule by ID, requiring `--force` for a replacement. Validate the entire result, increment the revision, set expiry, and sign the index as described below. Write sorted, reviewable JSON. Verify the staged pair, publish the file locally first, then atomically replace the index. On failure leave the old index usable and clean up newly staged files. Print the signer, rule, revision, paths, and digest for review.

**Catalog signature.** Use the same explicitly selected identity for a separate detached CMS signature over the [canonical JSON](https://www.rfc-editor.org/rfc/rfc8785) of `apiVersion`, `revision`, `expiresAt`, and `profiles`. Store it as base64 in `signature`. This survives reserialization by the worker. Reject duplicate keys and unsupported fields. Only development clients may ignore the worker’s `isDevelopmentDummy` marker. Revision zero may never authorize a download or supersede a signed revision.

**Maintenance.** Under `vctool catalog betaprofile`, provide these operations.

* `verify -o data/beta_profiles_v1.json` checks the index and all referenced files locally using public verification material only. Run it in review and CI. Report the decoded settings, signer and source coverage, including overlapping rules, broken references, and approaching expiry. No installation or signing key is needed.
* `remove --id …` publishes a higher signed revision without that rule. `renew --expires-at …` revalidates and re-signs the index without regenerating unchanged profiles. Both accept the same identity and output options. Retain immutable files for older valid indexes.
* Submit the new files and index together for review. Record the tested VM builds, dates, and offers. Confirm each referenced artifact is available before announcing a revision. A missing asset during cache propagation is a retryable failure. None of these commands pushes changes, deploys the worker, or installs a profile.

## 3. Fetch on the host and serve through VirtualWormhole

* Add `fetchBetaProfiles(skipCache:)` to [VBAPIClient](../../VirtualCore/Source/Restore%20Images/VBAPIClient.swift) using `request(for: "beta-profiles", …)` with the existing environment and authentication. Fetch on demand even if the installer was never opened. Keep this cache independent of `fetchRestoreImages` and its built-in fallback. Do not bundle a live enrollment index or add anything to the restore catalog copy phase.
* A VirtualCore actor coalesces requests across VMs and caches verified indexes by environment and files by digest. Remember the highest accepted signed revision. Reject rollbacks, conflicting content at the same revision, and expired or invalid data. Allow offline use only of a previously verified, unexpired index and matching cached bytes. A newer valid withdrawal wins immediately. Offline clients may miss it until expiry. A failed fetch is distinct from an authoritative empty list.
* Download only a file selected by ID, revision, and digest in the current index. Recheck membership after each fetch. Reject redirects, oversized responses, length or hash mismatches, invalid CMS signatures, and unexpected payloads. Never forward the catalog API key to GitHub. A missing or rejected profile must not affect restore image browsing.
* Inject the provider into `HostGuestSession` before `start()` in [VMInstance.startGuestCommunication()](../../VirtualCore/Source/Virtualization/VMInstance.swift) for supported macOS guests outside recovery. Keep network and catalog logic in VirtualCore. Add `BetaEnrollmentGuestService` to [GuestSessionEngine](../../VirtualWormhole/Source/GuestSessions.swift). Advertise `betaEnrollment.v1` in `InitializeGuestReply.capabilities` only when configured.
* Expose two read-only, guest-initiated requests on `GuestHostSession`. Fetch the index with a refresh flag, then request the **original signed bytes** for a selected ID, revision, and digest. The guest filters locally. Neither request needs an Apple Account, VM identifier, or OS version. There is no arbitrary URL or path parameter and no host-initiated installation message.
* Bind both exchanges to the current session UUID. Follow [GuestService](../../VirtualWormhole/Source/GuestService.swift) cancellation and timeout handling. Check [GuestPayloadIO.fits](../../VirtualWormhole/Source/GuestConnection.swift) on the fully encoded replies, including base64 overhead. Return a typed error on overflow or a stale selection. Discard pending replies and confirmations on disconnect. With an older peer, show an update hint and keep native settings and removal guidance available. Leave archived guest apps unchanged.

## 4. Verify and hand off the signed profile in the guest

1. Require a running macOS VM, a live negotiated session, and explicit guest action. Recheck the signed index and resolve against the current guest version and build at review time. Flag conflicting profiles, management restrictions, or manual overrides. Never stack direct preference writes with a profile.
2. Share a strict verifier in VirtualCore between `vctool`, the host, and the guest. Verify the catalog and file independently at both ends. Each signature requires one trusted Developer ID Application signer for Team ID `8C7439RJLG`. Verify the file’s length, SHA-384, attached CMS signature, and decoded XML. Enforce the exact profile structure, identifiers, scope, removability, expected target and track, audience format, and Apple URL rules from generation. Reject extra payloads, keys, or domains even with a valid signature.
3. Write the verified DER bytes unchanged to a new file in a private temporary directory. Open it with the system handler as the logged-in guest user. Clean up after handoff, allowing deferred review and cancellation. Never open the file on the host. This flow requires no privileged VirtualBuddy component, shell command, direct preference change, or daemon signal.
4. Store the last reviewed rule, target, track, and digest locally as a convenience. Re-resolve when the window opens after a build change. Leave the profile alone when the settings are unchanged. For changed settings, explain the differences and require review again. No automatic install at login, on reconnect, or on catalog refresh.
5. A withdrawal or expiry can prevent future downloads. It cannot remove an installed profile. Keep **How to Remove the Profile** available offline, including after withdrawal. Identify it by name and explain removal in **System Settings → General → Device Management**. Removal leaves the installed OS in place. **Forget Choice** only clears the local selection.

### Replacement and signer changes

The apps pin Team ID `8C7439RJLG` in VirtualCore. The verifier checks the signer’s subject organizational unit, the [Developer ID Application and issuing authority extensions](https://developer.apple.com/documentation/technotes/tn3126-inside-code-signing-hashes), and the evaluated code signing chain up to an Apple root in the macOS system trust store. Neither the catalog nor a local trust override can select another team.

For a renewed certificate on the same team, pass its fingerprint to `--identity`. No app release is required. Rotate while the old certificate is still valid so `vctool` can authenticate the existing catalog and files. Use `renew` to sign only the index. Use `add --force` with each active rule's original settings and eligibility to re-sign the profiles before their old certificate expires. Run `verify` and publish the new files with the updated index. Each CMS signature is verified independently, so the catalog and its referenced files can use different valid certificates during rotation.

An older cached revision still prevents rollback after its signer expires. A newer, verified catalog can replace it. Offline use always requires valid signatures. For an installed profile, Apple requires the [same signing identity for manual replacement](https://developer.apple.com/documentation/devicemanagement/configuring-multiple-devices-using-profiles). If the identity changes, remove the previous profile in Device Management before installing the replacement.

## Release checks

| Area | Required checks |
| --- | --- |
| Publisher | Compare the decoded production payload with the two lab settings. Test missing, ambiguous, expired, and untrusted identities, cancellation, failed writes, duplicate IDs, `--force`, renewal, withdrawal, and preservation of existing files and restore catalogs. |
| API and clients | Run the worker’s local `node --test` suite. Round-trip a signed fixture through the worker’s JSON serialization. Verify bootstrap, expired, altered, rolled-back, unsupported, and withdrawn indexes, missing or oversized assets, cache refresh, offline behavior, and overlapping version and build rules. |
| VirtualWormhole | Extend [wire compatibility](../../VirtualWormholeTests/GuestWireCompatibilityTests.swift) and session tests for mixed versions, concurrent VMs, timeouts, stale sessions, disconnects, size limits, and unsolicited replies. Confirm byte-for-byte equality with the published file. |
| Guest | Reject execution on a physical Mac, foreign signers, altered files, extra preferences, and conflicting settings. Test cancellation, replacement, certificate rollover, deferred review, and offline removal guidance. Never install on the host. |
| Disposable VMs | Verify the expected signer and trust status in System Settings. Repeat the signed-out 27.3 test and reboot. Check the [next beta after updating and removal behavior](BetaEnrollmentResearch.md#how-to-decide-whether-persistence-works). Also test a signed-in VM with missing options, existing native enrollment, no available beta, and a major upgrade separately. |

Before public distribution, check the intended profile delivery and certificate use against the applicable [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) terms, particularly sections 3.3.5(A) and 5.1. [Developer ID Application](https://imazing.com/guides/how-to-sign-apple-configuration-profiles) is a candidate for testing. Verify the actual trust presentation on a clean guest.

Publish the signed index and referenced files together. Confirm that the route returns the verified revision and that the files are reachable before announcing availability. At release, refresh [the guest dashboard screenshot](../../assets/GuestApp.webp) and link the macOS 27 catalog instructions to the [guest guide](../../README.md#macos-beta-updates-in-a-vm).
