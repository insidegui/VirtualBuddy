# Beta updates in macOS guests

Research notes · December 17, 2026 · [VirtualBuddyGuest feature plan](BetaEnrollmentPlan.md)

**On a fresh macOS 27.3 VM, Software Update offered the macOS 27.4 beta after profile installation and continued to offer it after a reboot.** The test required no iCloud sign-in or Terminal commands. Discovery of a later beta after installing an OS update remains unverified.

## Signed profile verification

On December 17, 2026, a signed-out macOS 27.3 VM running build `26C60` used VirtualBuddyGuest’s **macOS Beta Updates…** window to request the profile from a locally configured host. System Settings showed **Developer ID Application: Buddy Software LTDA (8C7439RJLG)**. The SHA-384 of the file in the guest matched the [catalog](../../data/beta_profiles_v1.json). The profile was installed in Device Management with administrator approval.

| Observation | Software Update offer |
| --- | --- |
| Before installation | macOS 27.3 (`26C62`) |
| After installation | macOS 27.4 Beta (`26D5036g`) |
| After a full shutdown and boot, without reopening the profile | macOS 27.4 Beta (`26D5036g`) |

Both managed MobileAsset values matched the lab fixture before and after the reboot. The guest remained on `26C60`. After reboot, **Open Device Management** showed the installed profile and **Open Software Update** showed the 27.4 beta. There was no native Beta Updates selector in that pane. The test used read-only update scans and no enrollment commands. The separate local worker test confirmed its JSON response preserved the catalog signature. Production distribution and discovery after an OS update remain separate checks.

## What Apple supports

| Situation | What works | Limit |
| --- | --- | --- |
| Personal Developer Beta | [Apple’s instructions](https://developer.apple.com/support/install-beta/) use an eligible Apple Account in Software Update starting with macOS 13.4. | The old Developer Beta Access Utility profile only offers macOS 13 betas. [Upgrading a pre-15 VM](https://developer.apple.com/documentation/virtualization/using-icloud-with-macos-virtual-machines) doesn’t give it iCloud support. |
| Supervised Mac on macOS 15.4 or later | A device management service can keep enrollment on without the user signing in. Set `Beta.ProgramEnrollment` to `AlwaysOn` in `com.apple.configuration.softwareupdate.settings`. Use `RequireProgram` for automatic enrollment or `OfferPrograms` for a choice. | [Apple’s schema](https://github.com/apple/device-management/blob/release/declarative/declarations/configurations/softwareupdate.settings.yaml#L272-L361) requires supervision on macOS. [Local enrollment is unavailable](https://developer.apple.com/documentation/devicemanagement/softwareupdatesettings). |

Apple documents [tokens for AppleSeed for IT and the Apple Beta Software Program](https://developer.apple.com/documentation/devicemanagement/enrolling-a-device-in-a-beta-program). Each belongs to an organization and a seeding period. An audience UUID cannot replace one. This does not establish Developer Beta availability in a managed VM. VirtualBuddy should never distribute these tokens.

For a hidden Settings row, [opening the Beta Updates sheet directly](https://www.kevinmcox.com/2023/06/enabling-macos-betas-with-a-munki-nopkg/) may let someone use an eligible account. [Reports on macOS 27.3](https://mjtsai.com/blog/2026/12/03/macos-betas-tied-to-icloud/) disagree about whether the sheet opens while signed out. Signing into a service separately from iCloud still involves an account.

## Developer Beta profiles from discussion #194

The [catalog](../../data/beta_profiles_v1.json) uses the main Developer Beta recipe for each major release in [discussion #194](https://github.com/insidegui/VirtualBuddy/discussions/194). The audience UUID and Apple catalog filename in each signed profile were checked against those recipes. Only the Golden Gate profile has been exercised in a guest. The thread reports mixed results with a separate 15.1 audience, so the Sequoia profile uses the original 15 recipe.

| Target | MobileAsset audience | Apple catalog prefix |
| --- | --- | --- |
| Sonoma 14 | `77c3bd36-d384-44e8-b550-05122d7da438` | `index-14seed-14-13-` |
| Sequoia 15 | `98df7800-8378-4469-93bf-5912da21a1e1` | `index-15seed-15-14-` |
| Tahoe 26 | `832afda4-7283-41da-a95b-75f4a151e473` | `index-26seed-26-15-` |
| Golden Gate 27 | `621ba5ab-54b6-4a71-891a-425ac0ce4551` | `index-27seed-27-26-` |

Run `vctool catalog betaprofile verify -o data/beta_profiles_v1.json` to inspect the complete filenames, version ranges, and signatures.

## Why the discussion recipe can work once

[Discussion #194](https://github.com/insidegui/VirtualBuddy/discussions/194) changes two preferences in root’s `com.apple.MobileAsset` domain, signals `mobileassetd` and `betaenrollmentd`, then opens Software Update. It changes which updates macOS looks for. The thread includes different audiences for 15.0 and 15.1, and mixed results between builds of 27. A [separate test on a physical volume](https://lapcatsoftware.com/articles/2026/12/1.html) reached 27.3 beta 3 and reported that the preferences appeared to disappear afterward.

I inspected the arm64 code and resources shipped in macOS 27.2.1 (26B131) without running an enrollment command, signing in, installing a profile, or updating a VM. The findings below are specific to that build.

* **Inputs.** In `/System/Library/PrivateFrameworks/Seeding.framework/Resources`, the `DeveloperSeed` entries in `SeedAudiences.plist` and `SeedCatalogs.plist` match the original Golden Gate recipe, including `27seed-`. This gives maintainers a source for same-major examples. A guest on 26 can’t supply the 27 values this way. A matching file doesn’t guarantee Apple offers an update.
* **Saved enrollment.** `SDDevice` applies an expected configuration and calls `SDBetaManager._saveBetaProgram:`. The manager archives the program separately at `SDBetaEnrollmentDataPath`. Its current-program lookup unarchives that record. Its enrollment check also has a `MemberEnrolled` fallback. The two MobileAsset writes alone don’t create that record. Setting a flag alone would leave the program missing.
* **Verification.** `com.apple.betaenrollmentagent.plist` schedules a repeating verification activity with an 86,400-second interval. The service also verifies at check-in. Verification can reconfigure or unenroll a device and has a path that skips verification when already unenrolled. The seed migrator can clear obsolete audiences and catalogs. These paths do **not** identify which component cleared the reported overrides, or establish a 24-hour lifetime.
* **Legacy commands.** The `seedutil enroll` branch explicitly fails. The command’s `fixup` branch still invokes `SDSeedProgramMigrator`. It looks up the current or legacy program, maps it to the OS’s bundled audience, then goes through enrollment metadata and a server migration request. A successful process exit alone proves nothing. The migration response can contain no program.

## Removable profile test

The maintainer reported two tests of `BetaLookup27.mobileconfig` on macOS 27.3.

| Test | Result in Software Update |
| --- | --- |
| Existing VM, previous configuration unknown | The macOS 27.4 beta appeared after profile installation. |
| Fresh VM, no iCloud sign-in or commands | The macOS 27.4 beta appeared after profile installation and remained available after rebooting the VM. |

The clean test confirms that the Terminal recipe was unnecessary for this offer. Seeing the same offer after reboot is consistent with a working profile, but macOS could also have cached that offer. Neither test established whether the native Beta Updates selector showed a program.

**Next observation for this VM.** Leave the profile in place through the 27.4 beta installation. When Apple publishes a later beta for the same track, check Software Update without reinstalling the profile, running the Terminal recipe, or signaling either daemon. Record whether the profile is still installed and which build Software Update offers. A new offer with the original profile in place would demonstrate continued discovery across one OS update.

Apple permits manual installation of a generic [Managed Preferences payload](https://developer.apple.com/documentation/devicemanagement/managedpreferences). This is separate from Apple’s supervised beta declaration. On 26B131, `mobileassetd` has the entitlement that enables the daemon preference reader. That reader loads `/Library/Managed Preferences/com.apple.MobileAsset.plist` and combines its entries with ordinary defaults. The audience and server URL lookups both consult that reader. Ordinary defaults can take precedence, so test with **no other overrides**. Don’t write the managed plist directly.

The profile may leave the native Beta Updates selection off, be ignored by a later build, or pin the VM to an obsolete catalog. **Do not install it on a host or a VM you rely on.** Test the unsigned XML below only on a disposable, unmanaged macOS 27 VM. It contains two settings, has system scope, and is removable.

<details>
<summary>Lab fixture for macOS 27 Developer Beta</summary>

Save the XML as `BetaLookup27.mobileconfig` inside the test VM. Open it and review it in **System Settings → General → Device Management**. [Install or remove the profile there](https://support.apple.com/guide/mac-help/mh35561/27/mac/27). Remove it after the experiment, even if the test fails.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>PayloadType</key><string>Configuration</string>
    <key>PayloadVersion</key><integer>1</integer>
    <key>PayloadIdentifier</key><string>local.virtualbuddy.lab.beta-lookup-27</string>
    <key>PayloadUUID</key><string>F92B13AC-847B-4367-AF5C-AAF36720B7F0</string>
    <key>PayloadScope</key><string>System</string>
    <key>PayloadDisplayName</key><string>VM Test Only — macOS 27 Beta Lookup</string>
    <key>PayloadDescription</key><string>Changes the update audience and catalog for this Mac. Remove after testing to restore normal update checks.</string>
    <key>PayloadRemovalDisallowed</key><false/>
    <key>PayloadContent</key>
    <array>
        <dict>
            <key>PayloadType</key><string>com.apple.ManagedClient.preferences</string>
            <key>PayloadVersion</key><integer>1</integer>
            <key>PayloadIdentifier</key><string>local.virtualbuddy.lab.beta-lookup-27.preferences</string>
            <key>PayloadUUID</key><string>04A2D3E1-A584-4C14-8D47-96296D2C8C2E</string>
            <key>PayloadContent</key>
            <dict>
                <key>com.apple.MobileAsset</key>
                <dict>
                    <key>Forced</key>
                    <array>
                        <dict>
                            <key>mcx_preference_settings</key>
                            <dict>
                                <key>MobileAssetAssetAudience</key>
                                <string>621ba5ab-54b6-4a71-891a-425ac0ce4551</string>
                                <key>MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate</key>
                                <string>https://swscan.apple.com/content/catalogs/others/index-27seed-27-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog.gz</string>
                            </dict>
                        </dict>
                    </array>
                </dict>
            </dict>
        </dict>
    </array>
</dict>
</plist>
```

</details>

## How to decide whether persistence works

Create independent disposable copies of one signed-out VM. Start from a build for which a beta is known to be offered. Keep the same host and network and leave VirtualBuddyGuest stopped during subsequent scans so nothing can reapply settings.

| Copy | Apply once | Question |
| --- | --- | --- |
| A | Nothing | Is the update already available to everyone? |
| B | Original two-key recipe from #194 | Is the target being offered to this VM via the known workaround? |
| C | Only the profile above | Does MobileAsset keep using the profile after the first installation and later verification? |
| D | Only the legacy migration experiment | Can Apple return a real program without a signed-in account? |

For D, the specific test input on 26B131 is the numeric `com.apple.seeding` preference `SeedProgram = 2` (DeveloperSeed) at **any user, current host** scope, followed by `seedutil fixup` as root. A user-defaults write in the logged-in user’s domain won’t exercise the same path. Use a clean disposable copy and discard it afterward. Don’t synthesize enrollment archives, copy account data, or reset migration markers. This route only tests the current major version.

1. At baseline, after applying, after reboot, after scheduled verification, and after each update, record the build, the two ordinary and managed values, the program and enrollment status from `seedutil current`, the Settings selection, and the build actually offered. Record no account identifiers or tokens.
2. **Persistent lookup** requires Software Update to offer the next beta after a beta installation without reapplying, reboot scripts, or another daemon signal. Repeat across another release to rule out a cached offer. If B also fails on a fresh control for that release, the result is inconclusive.
3. **Persistent enrollment** additionally requires a real program to be reported and retained across verification and updates. A profile that survives on disk or a single successful scan is insufficient.
4. Remove C’s profile, reboot, and confirm the managed keys disappear and normal scans resume. Compare with an untouched VM on the same build. Removal cannot downgrade an installed OS. Discard the test VMs.

## Static analysis references

REA evidence IDs from this investigation are listed with the corresponding entry points for reproducing the observations on 26B131. The framework images came from the local arm64e dyld shared cache. Disassembly and the shipped plists were used to check selector names, preference scopes, and scheduling.

| Entry points | Evidence IDs |
| --- | --- |
| `seedutil` entry point, `SDBetaManager` save, read, enrollment check and seed fixup | `ev_88b9396be380224b3948baa04cca45279972659868c313bcb931d3bc3e0b6b31`, `ev_949afa6af01c158699b54d186a99a2fed9398f4a3ab73ac21c81d0343bba1081` |
| `SDBetaEnrollmentService.checkIn`, `SDDevice` verification, `SDSeedProgramMigrator`, metadata enrollment and migration callback | `ev_981d8c7ada8193bacebd067da00d8dce0e29e96971dcd5eb55ac75d2b2d955c9`, `ev_f782636b906c55461d8a7fe01d9a9e15320f3af7d11eb6e901b92743bfa9ae2d`, `ev_a44a49cdf4925b2d4beb4c26ae3c996a1a779f41bdeb4daa7edc991be51e51c0`, `ev_7f68adadb12bc1f9883c39120b54d3e58630fd6c0804fee741a2f6365107c5a2` |
| MobileAsset preference reader and entitlement check | `ev_a5583a633dfeea604344f378beecab660bf901137ace9cf1e67d84e011cf91b6`, `ev_6a0e01a9693e30e4df93029a82864c586ae0b137b42438b0c5828f15c89f8bcc` |
| MobileAssetDaemon `DownloadManager` audience overrides and `ASAssetMetadataUpdatePolicy` URL lookup | `ev_318e4dadd2af192dad0f4bf76824ff3f7fe0ff99d6d0104ba7f0bef83ea092f5`, `ev_5807286df008c3ee0b1df8c1dc4b9f830a2b153819b1f232d3bb85a9a2233f2e` |
