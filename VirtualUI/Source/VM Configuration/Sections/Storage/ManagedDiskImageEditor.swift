//
//  ManagedDiskImageEditor.swift
//  VirtualUI
//
//  Created by Guilherme Rambo on 20/07/22.
//

import SwiftUI
import VirtualCore

struct ManagedDiskImageEditor: View {
    @State private var image: VBManagedDiskImage
    var minimumSize: UInt64
    var isExistingDiskImage: Bool
    var onSave: (VBManagedDiskImage) -> Void
    var isBootVolume: Bool
    var canResize: Bool

    init(image: VBManagedDiskImage, isExistingDiskImage: Bool, isForBootVolume: Bool, onSave: @escaping (VBManagedDiskImage) -> Void) {
        self.image = image
        self.isExistingDiskImage = isExistingDiskImage
        self.onSave = onSave
        let fallbackMinimumSize = isForBootVolume ? VBManagedDiskImage.minimumBootDiskImageSize : VBManagedDiskImage.minimumExtraDiskImageSize
        self.minimumSize = isExistingDiskImage ? image.size : fallbackMinimumSize
        self.isBootVolume = isForBootVolume
        self.canResize = isExistingDiskImage && image.canBeResized
    }

    private let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useGB, .useMB, .useTB]
        f.formattingContext = .standalone
        f.countStyle = .binary
        return f
    }()

    @State private var nameError: String?
    @State private var showResizeConfirmation = false
    @State private var newSize: UInt64 = 0
    @State private var sliderTimer: Timer?

    @Environment(\.dismiss)
    private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            VStack(alignment: .leading) {
                if let nameError {
                    Text(nameError)
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(nil)
                        .padding(.bottom)
                }
            }

            let maximumSize = isBootVolume ? VBManagedDiskImage.maximumBootDiskImageSize : VBManagedDiskImage.maximumExtraDiskImageSize
            NumericPropertyControl(
                value: $image.size.gbStorageValue,
                range: minimumSize.gbStorageValue...maximumSize.gbStorageValue,
                hideSlider: isExistingDiskImage && !canResize,
                label: isBootVolume ? "Boot Disk Size (GB)" : "Disk Image Size (GB)",
                formatter: NumberFormatter.numericPropertyControlDefault
            )
            .disabled(isExistingDiskImage && !canResize)
            .foregroundColor(sizeWarning != nil ? .yellow : .primary)

            VStack(alignment: .leading, spacing: 8) {
                if !isExistingDiskImage, !isBootVolume {
                    Text("Initialize the disk in the guest before you use it. In a macOS guest, click Initialize if prompted.")
                        .foregroundColor(.yellow)
                }

                if isExistingDiskImage && canResize {
                    Text("After expanding the disk image, resize the volume in the guest to use the extra space.")
                        .foregroundColor(.blue)
                }

                if let sizeWarning {
                    Text(sizeWarning)
                        .foregroundColor(.yellow)
                }

                if isBootVolume {
                    Text(sizeChangeInfo)
                        .foregroundColor(.yellow)

                    if let sizeMessagePrefix {
                        Text(sizeMessagePrefix)
                    }
                } else {
                    Text(sizeMessage)
                }
            }
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(nil)
        }
        .onChange(of: image) { _, newValue in
            if isExistingDiskImage && canResize && newValue.size != minimumSize {
                // Debounce so the confirmation only shows after the user stops sliding.
                sliderTimer?.invalidate()
                sliderTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                    newSize = newValue.size
                    showResizeConfirmation = true
                }
            } else {
                onSave(newValue)
            }
        }
        .alert("Resize the disk image?", isPresented: $showResizeConfirmation) {
            Button("Cancel", role: .cancel) {
                image.size = minimumSize
            }
            Button("Resize") {
                image.size = newSize
                image.resizePending = true
                onSave(image)
            }
        } message: {
            Text("The next time the virtual machine starts, VirtualBuddy will expand the disk image from \(formatter.string(fromByteCount: Int64(minimumSize))) to \(formatter.string(fromByteCount: Int64(newSize))). This may take a while. You can’t undo this change.")
        }
    }

    private var sizeMessagePrefix: String? {
        VBSettingsContainer.current.isLibraryInAPFSVolume ? "On APFS, the disk image uses space as you write data to it." : nil
    }

    private var sizeChangeInfo: String {
        if image.canBeResized {
            "You can increase the size of this disk, but you can’t make it smaller."
        } else if isExistingDiskImage {
            "VirtualBuddy can’t resize this disk."
        } else {
            "Choose enough space for your files. You can’t resize this disk after you create it."
        }
    }
    
    private var sizeMessage: String {
        if !isExistingDiskImage, let sizeMessagePrefix {
            "\(sizeMessagePrefix) \(sizeChangeInfo)"
        } else {
            sizeChangeInfo
        }
    }

    private var sizeWarning: String? {
        guard !VBSettingsContainer.current.libraryVolumeCanFit(image.size) else { return nil }
        let volumeDescription: String
        if let volumeName = VBSettingsContainer.current.settings.libraryURL.containingVolumeName {
            volumeDescription = "\"\(volumeName)\""
        } else {
            volumeDescription = "where your library is stored"
        }

        return "The disk image could grow larger than the space available on the volume \(volumeDescription)."
    }
}

#if DEBUG
struct ManagedDiskImageEditor_Previews: PreviewProvider {
    static var previews: some View {
        StorageDeviceDetailView_Previews.previews
    }
}
#endif
