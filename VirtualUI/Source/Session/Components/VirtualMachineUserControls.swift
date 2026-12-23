import SwiftUI
import VirtualCore

struct VirtualMachineUserControls: View {
    @EnvironmentObject private var ui: VirtualMachineSessionUI

    private var keyboardShortcut: String { VMInputDevice.keyboard.toggleShortcutSymbols.joined() }
    private var pointingDeviceShortcut: String { VMInputDevice.pointingDevice.toggleShortcutSymbols.joined() }

    var body: some View {
        Group {
            Toggle(isOn: $ui.captureKeyboardEvents) {
                Label("Capture keyboard", systemImage: ui.virtualMachine.keyboardDeviceSFSymbol)
                    .labelStyle(.iconOnly)
            }
            .help(ui.captureKeyboardEvents ? "Click or press and hold \(keyboardShortcut) to disconnect the keyboard from the virtual machine" : "Click or press and hold \(keyboardShortcut) to connect the keyboard to the virtual machine")

            Toggle(isOn: $ui.captureMouseEvents) {
                Label("Capture mouse", systemImage: ui.virtualMachine.pointingDeviceSFSymbol)
                    .labelStyle(.iconOnly)
            }
            .help(ui.captureMouseEvents ? "Click or press and hold \(pointingDeviceShortcut) to disconnect \(ui.virtualMachine.pointingDeviceName) from the virtual machine" : "Click or press and hold \(pointingDeviceShortcut) to connect \(ui.virtualMachine.pointingDeviceName) to the virtual machine")
        }
    }
}

// MARK: - Helpers

extension VBVirtualMachine {
    var pointingDeviceName: String { configuration.pointingDeviceName }
    var pointingDeviceSFSymbol: String { configuration.pointingDeviceSFSymbol }
    var keyboardDeviceSFSymbol: String { configuration.keyboardDeviceSFSymbol }
}

extension VBMacConfiguration {
    var pointingDeviceName: String { hardware.pointingDevice.kind.name.lowercased() }

    var pointingDeviceSFSymbol: String {
        switch systemType {
        case .mac:
            switch hardware.pointingDevice.kind {
            case .mouse: "magicmouse"
            case .trackpad: "rectangle.and.hand.point.up.left.filled"
            }
        case .linux:
            switch hardware.pointingDevice.kind {
            case .mouse: "computermouse"
            case .trackpad: "rectangle.and.hand.point.up.left.filled"
            }
        }
    }

    var keyboardDeviceSFSymbol: String { "keyboard" }
}
