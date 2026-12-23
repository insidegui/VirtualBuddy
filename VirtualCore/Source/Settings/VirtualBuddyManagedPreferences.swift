import ManagedPreferencesKit
import OSLog

public enum VirtualBuddyManagedPreferences: ManagedPreferencesNamespace {
    public static let schema = Schema(domain: "codes.rambo.VirtualBuddy", displayName: "VirtualBuddy") {
        Group("Sharing") {
            Preference<Bool>.disableSharedFolders
            Preference<Bool>.disableGuestApp
            Preference<Bool>.disableUSBPassthrough
        }
        Group("Networking") {
            Preference<Bool>.disableBridgedNetworking
        }
        Group("Service Tunnels") {
            Preference<Bool>.disableServiceTunnels
            Preference<Bool>.disableServiceTunnelsToHostServices
            Preference<Bool>.disableServiceTunnelsToGuestServices
            Preference<Bool>.disableServiceTunnelUnixSockets
            Preference<Bool>.disableServiceTunnelTCPPorts
            Preference<Bool>.disableServiceTunnelRequests
            Preference<[String]>.serviceTunnelAllowedHostPorts
            Preference<[String]>.serviceTunnelDeniedHostPorts
            Preference<[String]>.serviceTunnelAllowedHostSocketPaths
            Preference<[String]>.serviceTunnelDeniedHostSocketPaths
            Preference<String>.serviceTunnelMinimumReviewLevel
        }
        Group("Audio") {
            Preference<Bool>.disableMicrophoneInput
        }
        Group("Provisioning") {
            Preference<Bool>.disableProvisioningRemoteLogin
            Preference<Bool>.disableProvisioningAutomaticLogin
        }
        Group("Developer") {
            Preference<Bool>.disableDeveloperFeatures
        }
        Group("Automation") {
            Preference<Bool>.disableCommandLineAccess
            Preference<Bool>.disableMCPAccess
        }
    }

    static var sharedFoldersDisabled: Bool {
        schema.reader().value(for: .disableSharedFolders, default: false)
    }

    static var guestAppDisabled: Bool { schema.reader().value(for: .disableGuestApp, default: false) }
    static var usbPassthroughDisabled: Bool { schema.reader().value(for: .disableUSBPassthrough, default: false) }
    static var bridgedNetworkingDisabled: Bool { schema.reader().value(for: .disableBridgedNetworking, default: false) }
    static var microphoneInputDisabled: Bool { schema.reader().value(for: .disableMicrophoneInput, default: false) }

    static let logger = Logger(subsystem: VirtualCoreConstants.subsystemName, category: "ManagedPreferences")
}

public extension ManagedPreference where Namespace == VirtualBuddyManagedPreferences, Value == Bool {
    static let disableDeveloperFeatures = Self("DisableDeveloperFeatures", title: "Disable Developer Features", default: false) {
        Summary("Blocks Xcode debugging in virtual machines.")
        DefaultBehavior("If the value is missing, false, or invalid, the user’s developer settings apply.")
        Behavior("Locks “Enable developer features” off, hides “Set Up Xcode Debugging,” and prevents new runs from existing schemes.")
        Behavior("Users can finish active sessions and delete cached symbols. Removing the restriction restores their saved setting.")
        Options {
            Option(true, "Disable developer features.")
            Option(false, "Let users choose whether to turn on developer features.")
        }
    }

    static let disableMCPAccess = Self("DisableMCPAccess", title: "Disable MCP Access", default: false) {
        Summary("Prevents the VirtualBuddy MCP server from accessing virtual machines.")
        DefaultBehavior("The user’s MCP setting applies unless the organization also blocks command-line access.")
        Behavior("Disconnects MCP clients. Users keep their saved permissions and command-line access.")
        Options {
            Option(true, "Disable MCP access.")
            Option(false, "Let users choose whether to allow MCP access.")
        }
    }

    static let disableCommandLineAccess = Self("DisableCommandLineAccess", title: "Disable Command-Line Access", default: false) {
        Summary("Prevents the vbctl command-line tool from controlling VirtualBuddy.")
        Discussion("Users can turn on vbctl in Security settings to start and stop virtual machines, change settings while a guest is running, and use guest features.")
        DefaultBehavior("VirtualBuddy uses the saved command-line setting, which is off by default.")
        Behavior("Blocks both command-line and MCP access. VirtualBuddy closes both sockets and rejects further requests from running commands.")
        Behavior("Deep links still work. Removing the restriction restores the user’s settings.")
        Options {
            Option(true, "Disable command-line access.")
            Option(false, "Let users choose whether to allow command-line access.")
        }
        Example(true, "Keep vbctl from controlling VirtualBuddy on managed Macs.")
    }

    static let disableProvisioningRemoteLogin = Self("DisableProvisioningRemoteLogin", title: "Disable Provisioning Remote Login", default: false) {
        Summary("Prevents VirtualBuddy from turning on Remote Login (SSH) when it creates a macOS account.")
        DefaultBehavior("If the value is missing, false, or invalid, VirtualBuddy uses the saved account settings.")
        Behavior("Locks the Remote Login option off and keeps the saved selection.")
        Behavior("Users can still change Remote Login in the guest. Existing accounts keep their settings.")
        Options {
            Option(true, "Disable remote login during provisioning.")
            Option(false, "Allow remote login during provisioning.")
        }
    }

    static let disableProvisioningAutomaticLogin = Self("DisableProvisioningAutomaticLogin", title: "Disable Provisioning Automatic Login", default: false) {
        Summary("Prevents VirtualBuddy from turning on automatic login when it creates a macOS account.")
        DefaultBehavior("If the value is missing, false, or invalid, VirtualBuddy uses the saved account settings.")
        Behavior("Locks the automatic login option off and keeps the saved selection.")
        Behavior("Users can still change automatic login in the guest. Existing accounts keep their settings.")
        Options {
            Option(true, "Disable automatic login during provisioning.")
            Option(false, "Allow automatic login during provisioning.")
        }
    }

    static let disableSharedFolders = Self("DisableSharedFolders", title: "Disable Shared Folders", default: false) {
        Summary("Disables host folder sharing for all virtual machines.")
        Discussion("Use an MDM configuration profile to apply this setting to new and existing macOS and Linux guests.")
        DefaultBehavior("Shared folders are available when this preference is absent or false. Invalid values fall back to false.")
        Behavior("Locks sharing controls and blocks changes to shared folders in running guests.")
        Behavior("Skips saved folders when a virtual machine starts or resumes. The folder list stays intact.")
        Behavior("Disconnects shared folders from running virtual machines. Removing the restriction restores sharing for the current session.")
        Behavior("Rosetta for Linux still works because it uses a separate share for Apple’s translation software.")
        Options {
            Option(true, "Shared folders are unavailable.")
            Option(false, "Shared folders are available.")
        }
        Example(true, "Disable host folder sharing on managed Macs.")
    }

    static let disableGuestApp = Self("DisableGuestApp", title: "Disable Guest App Mounting", default: false) {
        Summary("Prevents VirtualBuddy from mounting the Guest disk.")
        DefaultBehavior("If absent, false, or invalid, VirtualBuddy uses the virtual machine’s settings.")
        Behavior("Locks the Guest App setting. Users can’t resume a session saved with the disk attached.")
        Behavior("Installed copies of VirtualBuddyGuest can still communicate with the host and share the Clipboard.")
        Behavior("If the disk is already mounted, shut down the virtual machine and start it again to remove it.")
        Options {
            Option(true, "Block the Guest disk.")
            Option(false, "Use the virtual machine’s Guest App setting.")
        }
        Example(true, "Prevent installation from the Guest disk on managed Macs.")
    }

    static let disableUSBPassthrough = Self("DisableUSBPassthrough", title: "Disable USB Passthrough", default: false) {
        Summary("Prevents virtual machines from using USB accessories connected to your Mac.")
        DefaultBehavior("If absent, false, or invalid, VirtualBuddy uses the virtual machine’s settings.")
        Behavior("Blocks automatic and manual attachment and keeps the saved device list.")
        Behavior("VirtualBuddy disconnects attached accessories when the policy takes effect. It logs any failures and shows them in the USB Devices menu.")
        Behavior("Emulated devices such as virtual keyboards and storage still work.")
        Options {
            Option(true, "Block USB passthrough.")
            Option(false, "Allow USB passthrough.")
        }
        Example(true, "Keep USB accessories connected to the host.")
    }

    static let disableBridgedNetworking = Self("DisableBridgedNetworking", title: "Disable Bridged Networking", default: false) {
        Summary("Prevents virtual machines from bridging to your Mac’s network interfaces.")
        DefaultBehavior("If absent, false, or invalid, VirtualBuddy uses the virtual machine’s settings.")
        Behavior("Bridged adapters stay disconnected. Users can select NAT or turn off networking when a bridge is unavailable.")
        Behavior("VirtualBuddy disconnects active bridges and blocks automatic reconnection, even if the network interface changes.")
        Behavior("After removing the restriction, restart the virtual machine to restore bridged connections.")
        Options {
            Option(true, "Block bridged networking.")
            Option(false, "Allow bridged networking.")
        }
        Example(true, "Prevent guests from connecting directly to the host’s network.")
    }

    static let disableMicrophoneInput = Self("DisableMicrophoneInput", title: "Disable Microphone Input", default: false) {
        Summary("Blocks microphone input from your Mac.")
        DefaultBehavior("If absent, false, or invalid, VirtualBuddy uses the virtual machine’s settings.")
        Behavior("Locks input controls and supplies silence at startup. Sound output and saved settings stay the same.")
        Behavior("Shut down and start the virtual machine to apply this restriction. You can’t resume a saved session that uses your Mac’s microphone.")
        Options {
            Option(true, "Block microphone input.")
            Option(false, "Allow microphone input.")
        }
        Example(true, "Prevent guests from recording audio from the Mac’s microphone.")
    }

    static let disableServiceTunnels = Self("DisableServiceTunnels", title: "Disable Service Tunnels", default: false) {
        Summary("Disables service tunnels between this Mac and all virtual machines.")
        Discussion("Tunnels forward local TCP ports and Unix sockets between this Mac and a macOS guest. To restrict specific connections, use the other service tunnel preferences.")
        DefaultBehavior("Service tunnels are available when this preference is absent or false. Invalid values fall back to false.")
        Behavior("VirtualBuddy rejects guest requests and keeps saved tunnels off.")
        Behavior("Applying the policy stops active tunnels and closes their connections. Removing it restarts saved tunnels.")
        Options {
            Option(true, "Service tunnels are unavailable.")
            Option(false, "Service tunnels are available.")
        }
        Example(true, "Disable service tunnels on managed Macs.")
    }

    static let disableServiceTunnelsToHostServices = Self("DisableServiceTunnelsToHostServices", title: "Disable Service Tunnels to Host Services", default: false) {
        Summary("Prevents virtual machines from reaching services on this Mac through service tunnels.")
        Discussion("For example, a guest can’t use a tunnel to connect to a local database on the host.")
        DefaultBehavior("Tunnels to host services are available when this preference is absent or false. Invalid values fall back to false.")
        Behavior("VirtualBuddy blocks saved tunnels and new requests in this direction. Tunnels to guest services can still run.")
        Options {
            Option(true, "Virtual machines can't reach host services through tunnels.")
            Option(false, "Allow tunnels to host services.")
        }
        Example(true, "Only let this Mac reach services in virtual machines.")
    }

    static let disableServiceTunnelsToGuestServices = Self("DisableServiceTunnelsToGuestServices", title: "Disable Service Tunnels to Guest Services", default: false) {
        Summary("Prevents this Mac from reaching services in virtual machines through service tunnels.")
        Discussion("A tunnel to a guest service listens on a loopback port or socket on this Mac.")
        DefaultBehavior("Tunnels to guest services are available when this preference is absent or false. Invalid values fall back to false.")
        Behavior("VirtualBuddy blocks saved tunnels and new requests in this direction. Tunnels to host services can still run.")
        Options {
            Option(true, "This Mac can't reach guest services through tunnels.")
            Option(false, "Allow tunnels to guest services.")
        }
    }

    static let disableServiceTunnelUnixSockets = Self("DisableServiceTunnelUnixSockets", title: "Disable Unix Sockets in Service Tunnels", default: false) {
        Summary("Prevents service tunnels from using Unix sockets.")
        DefaultBehavior("Unix sockets are available when this preference is absent or false. Invalid values fall back to false.")
        Behavior("Blocks saved tunnels and new requests that use a Unix socket at either end. Tunnels between TCP ports can still run.")
        Options {
            Option(true, "Tunnels can't use Unix sockets.")
            Option(false, "Allow Unix sockets.")
        }
    }

    static let disableServiceTunnelTCPPorts = Self("DisableServiceTunnelTCPPorts", title: "Disable TCP Ports in Service Tunnels", default: false) {
        Summary("Prevents service tunnels from using TCP ports.")
        DefaultBehavior("TCP ports are available when this preference is absent or false. Invalid values fall back to false.")
        Behavior("Blocks saved tunnels and new requests that use a TCP port at either end. Tunnels between Unix sockets can still run.")
        Options {
            Option(true, "Tunnels can't use TCP ports.")
            Option(false, "Allow TCP ports.")
        }
    }

    static let disableServiceTunnelRequests = Self("DisableServiceTunnelRequests", title: "Disable Service Tunnel Requests", default: false) {
        Summary("Prevents virtual machines from asking for service tunnels.")
        DefaultBehavior("By default, guests can request tunnels. The host’s review settings determine which requests need approval.")
        Behavior("VirtualBuddy rejects requests without displaying them. Users can still add tunnels in the virtual machine’s settings on this Mac.")
        Options {
            Option(true, "Virtual machines can't request tunnels.")
            Option(false, "Allow virtual machines to request tunnels.")
        }
    }
}

public extension ManagedPreference where Namespace == VirtualBuddyManagedPreferences, Value == [String] {
    static let serviceTunnelAllowedHostPorts = Self("ServiceTunnelAllowedHostPorts", as: [String].self, title: "Allowed Host Ports for Service Tunnels") {
        Summary("Limits tunnels to the listed TCP ports on this Mac.")
        Discussion("Enter individual ports (8080) or ranges (8000-8099). The list covers both host services and ports that listen for connections on the host. It doesn’t restrict guest ports.")
        DefaultBehavior("Omit the list to allow all host ports unless another preference blocks them.")
        Behavior("VirtualBuddy blocks tunnels and requests that use unlisted ports. An empty list blocks all host ports.")
        Behavior("ServiceTunnelDeniedHostPorts takes precedence.")
        Note("Use strings or integers for ports. An invalid list or entry blocks all host ports.")
        Example(["5432", "8000-8099"], "Only allow tunnels to use host port 5432 and ports 8000 to 8099.")
    }

    static let serviceTunnelDeniedHostPorts = Self("ServiceTunnelDeniedHostPorts", as: [String].self, title: "Denied Host Ports for Service Tunnels") {
        Summary("Prevents service tunnels from using the listed TCP ports on this Mac.")
        Discussion("Use the same format as ServiceTunnelAllowedHostPorts. The list applies in both directions.")
        DefaultBehavior("By default, this preference blocks no ports.")
        Behavior("VirtualBuddy blocks tunnels and requests that use a listed host port.")
        Note("Use strings or integers for ports. An invalid list or entry blocks all host ports.")
        Example(["22", "5900-5999"], "Keep tunnels away from SSH and screen sharing on this Mac.")
    }

    static let serviceTunnelAllowedHostSocketPaths = Self("ServiceTunnelAllowedHostSocketPaths", as: [String].self, title: "Allowed Host Socket Paths for Service Tunnels") {
        Summary("Limits tunnels to the listed Unix socket paths on this Mac.")
        Discussion("Enter a socket’s full path or end a folder path with a slash to include all its contents. A leading ~ refers to the home folder of the person running VirtualBuddy. The list applies to host services and to sockets where the host listens for connections. It doesn’t restrict paths in guests.")
        DefaultBehavior("Omit the list to allow all host paths unless another preference blocks them.")
        Behavior("VirtualBuddy blocks tunnels and requests that use unlisted paths. An empty list blocks all host socket paths.")
        Behavior("VirtualBuddy resolves symbolic links before comparing paths. ServiceTunnelDeniedHostSocketPaths takes precedence.")
        Note("An invalid list or a path that isn’t absolute after expanding ~ blocks all host socket paths.")
        Example(["~/Library/Application Support/Tunnels/"], "Only allow tunnels to use sockets in one folder of the user's Library.")
    }

    static let serviceTunnelDeniedHostSocketPaths = Self("ServiceTunnelDeniedHostSocketPaths", as: [String].self, title: "Denied Host Socket Paths for Service Tunnels") {
        Summary("Prevents service tunnels from using the listed Unix socket paths on this Mac.")
        Discussion("Use the same format as ServiceTunnelAllowedHostSocketPaths. The list applies in both directions.")
        DefaultBehavior("By default, this preference blocks no paths.")
        Behavior("VirtualBuddy blocks tunnels and requests that use a listed socket or a socket inside a listed folder.")
        Note("An invalid list or a path that isn’t absolute after expanding ~ blocks all host socket paths.")
        Example(["/var/run/docker.sock", "~/.ssh/"], "Keep tunnels away from the Docker socket and from anything in the user's .ssh folder.")
    }
}

public extension ManagedPreference where Namespace == VirtualBuddyManagedPreferences, Value == String {
    static let serviceTunnelMinimumReviewLevel = Self("ServiceTunnelMinimumReviewLevel", as: String.self, title: "Minimum Review for Service Tunnels") {
        Summary("Sets the minimum level of review for service tunnels.")
        Discussion("Users can require more review in Security settings. This preference never reduces the level they choose.")
        DefaultBehavior("Without a restriction, users can choose any level. VirtualBuddy defaults to Every Change.")
        Behavior("VirtualBuddy prevents users from choosing a lower level and ignores any lower level they saved. Active tunnels that need approval stop until someone reviews them.")
        Behavior("The other service tunnel preferences apply at every level.")
        Note("An invalid value requires review of every change.")
        Options {
            Option("EveryChange", "Review every guest request and any saved tunnel without approval for that virtual machine on this Mac.")
            Option("NewTunnels", "Approve a host port or socket once per direction for all virtual machines.")
            Option("Never", "Allow users to skip review. This has the same effect as omitting the preference.")
        }
        Example("EveryChange", "Require every service tunnel to be reviewed on managed Macs.")
    }
}
