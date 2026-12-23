# Service tunnels

A service tunnel can make a server listening on a port or Unix socket on your Mac available to a macOS guest and vice-versa. Tunnels communicate over the internal connection that VirtualBuddyGuest enables between the host and guest, so they work even if the virtual machine has no access to the network.

## Open a guest web server on your Mac

In this example, the server runs at `http://127.0.0.1:3000` in the guest, and we want to expose it to the host on port `8000`.

1. On your Mac, Control-click the VM in the library and choose **Configure**. In **Service Tunnels**, click **Add Service Tunnel** or the Add button (+). If a menu appears, choose **New Tunnel**.
2. Set **Service Runs On** to **Guest**. Leave **Socket** set to **TCP · 127.0.0.1** and enter `3000` for the port.
3. Under **Access from Host**, use the same socket setting and enter `8080` for the port.
4. Click **Add**, then click **Done**. Start the VM and the web server if needed.
5. On your Mac, open `http://127.0.0.1:8080` in Safari.

If the server runs on your Mac, choose **Host** under **Service Runs On** and enter the server’s port. Choose a free port under **Access from Guest**. For IPv6 or a Unix socket, choose the corresponding option from the **Socket** menu.

## Manage access

To close all connections through a tunnel, turn it off or remove it in the VM’s **Service Tunnels** settings.

To request a tunnel from the guest, click the VirtualBuddyGuest icon in the menu bar and choose **Service Tunnels**. Click **Request Service Tunnel** or the Add button (+), enter the connection details, then click **Send Request**. If the tunnel needs approval, open **Service Tunnels** in the VM’s settings on your Mac and click **Allow…** to review and approve or deny it.

If you copy a VM in the Finder or move it from another Mac, you may need to review its saved tunnels before they can be used.

## Choose how much is reviewed

In **VirtualBuddy > Settings > Security**, click **Unlock Settings** and use Touch ID or enter your password. Choose a **Tunnel review** setting.

| Setting | When VirtualBuddy asks for approval |
| --- | --- |
| **Every Change** (default) | For each guest request and each saved tunnel you haven’t approved for that VM on this Mac. |
| **New Tunnels Only** | The first time a tunnel uses a host port or socket in a given direction. Any VM can then use that address in the same direction, even with a different guest address. This includes guest requests and VMs copied in the Finder. |
| **Never** | VirtualBuddy runs saved tunnels and accepts guest requests without asking. Software in any guest can open a tunnel to any service on your Mac. Choose this only if you trust everything running in every guest. |

Changes take effect immediately, even in running VMs. If you switch from **Never** to a stricter setting, review the tunnels added or changed while **Never** was selected.

Click **Forget Reviewed Tunnels** to clear the approvals shared across VMs by **New Tunnels Only**. Tunnels that depend on those approvals stop until you review them again. Tunnels you approved in a VM’s own settings keep running.

On a managed Mac, your organization can [restrict service tunnels](ManagedPreferences.md#restrict-service-tunnels) and require a minimum level of review.
