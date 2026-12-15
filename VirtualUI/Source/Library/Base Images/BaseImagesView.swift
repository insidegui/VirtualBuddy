import SwiftUI
import VirtualCore

/// Lists the base images in the library, which is where virtual machines are created from them.
struct BaseImagesView: View {
    @EnvironmentObject private var library: VMLibraryController

    var body: some View {
        BaseImagesContent(
            items: library.baseImages.map { baseImage in
                BaseImageItem(baseImage: baseImage, virtualMachineCount: library.virtualMachines(linkedTo: baseImage).count)
            },
            createVirtualMachine: { baseImage in
                Task { await BaseImagePrompts.createVirtualMachine(from: [baseImage], in: library) }
            },
            moveToTrash: { baseImage in
                Task { await BaseImagePrompts.moveToTrash(baseImage, in: library) }
            }
        )
    }
}

/// A base image as it's shown in the list.
struct BaseImageItem: Identifiable {
    var baseImage: VBBaseImage
    /// How many virtual machines in the library were created from the base image.
    var virtualMachineCount: Int
    /// The space that the base image takes up on this Mac.
    var allocatedByteCount: UInt64?

    var id: VBBaseImage.ID { baseImage.id }

    init(baseImage: VBBaseImage, virtualMachineCount: Int) {
        self.init(baseImage: baseImage, virtualMachineCount: virtualMachineCount, allocatedByteCount: baseImage.allocatedByteCount)
    }

    init(baseImage: VBBaseImage, virtualMachineCount: Int, allocatedByteCount: UInt64?) {
        self.baseImage = baseImage
        self.virtualMachineCount = virtualMachineCount
        self.allocatedByteCount = allocatedByteCount
    }

    /// The system that the base image has and where it came from.
    var origin: String {
        let metadata = baseImage.metadata
        let system = [metadata.systemType.name, metadata.guestSystemVersion].compactMap { $0 }.joined(separator: " ")
        let date = metadata.creationDate.formatted(date: .abbreviated, time: .omitted)

        /// The name of the original goes last, since it's the part that can be cut short when there isn't room for all of it.
        return "\(system) · \(date) · From “\(metadata.sourceName)”"
    }

    /// The size of the disk and who's using it.
    var usage: String {
        var parts = ["\(Self.formatted(baseImage.metadata.disk.size)) disk"]

        if let allocatedByteCount {
            parts.append("\(Self.formatted(allocatedByteCount)) on this Mac")
        }

        switch virtualMachineCount {
        case 0: parts.append("Not in use")
        case 1: parts.append("1 virtual machine")
        default: parts.append("\(virtualMachineCount) virtual machines")
        }

        return parts.joined(separator: " · ")
    }

    /// The same units that the size of a disk is chosen in.
    private static func formatted(_ byteCount: UInt64) -> String {
        Int64(clamping: byteCount).formatted(.byteCount(style: .binary))
    }
}

private struct BaseImagesContent: View {
    var items: [BaseImageItem]
    var createVirtualMachine: (VBBaseImage) -> Void
    var moveToTrash: (VBBaseImage) -> Void

    var body: some View {
        Group {
            if items.isEmpty {
                emptyMessage
            } else {
                list
            }
        }
        .frame(minWidth: 620, idealWidth: 680, maxWidth: .infinity, minHeight: 320, idealHeight: 440, maxHeight: .infinity)
        .windowTitle("Base Images")
        .windowStyleMask([.titled, .closable, .resizable])
    }

    private var list: some View {
        List(items) { item in
            BaseImageRow(item: item) {
                createVirtualMachine(item.baseImage)
            }
            .contextMenu {
                Button("New Virtual Machine…") {
                    createVirtualMachine(item.baseImage)
                }

                Button("Show in Finder") {
                    let url = item.baseImage.bundleURL
                    NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
                }

                Divider()

                Button("Move to Trash") {
                    moveToTrash(item.baseImage)
                }
                .disabled(item.virtualMachineCount > 0)
                .help(item.virtualMachineCount > 0 ? "A base image can’t be removed while virtual machines created from it are in the library." : "")
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
    }

    private var emptyMessage: some View {
        BackportedContentUnavailableView(
            "No Base Images",
            systemImage: "square.stack.3d.up",
            description: Text("""
            A base image is a sealed copy of a virtual machine. New virtual machines created from it share its disk instead of copying it.

            To create one, right-click a macOS virtual machine in your library and choose Create Base Image.
            """)
        )
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BaseImageRow: View {
    var item: BaseImageItem
    var createVirtualMachine: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            BaseImageThumbnail(url: item.baseImage.thumbnailURL)
                .frame(width: 80, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(item.baseImage.name)
                    .font(.headline)

                Group {
                    Text(item.origin)
                        .help(item.origin)

                    Text(item.usage)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.tail)

            Spacer(minLength: 12)

            Button("New Virtual Machine…", action: createVirtualMachine)
                .fixedSize()
        }
        .padding(.vertical, 6)
    }
}

/// The screenshot that the virtual machine had when the base image was created from it.
private struct BaseImageThumbnail: View {
    var url: URL

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            let url = url
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
            image = data.flatMap(NSImage.init(data:))
        }
    }
}

#if DEBUG
#Preview("Base Images") {
    BaseImagesContent(
        items: [
            BaseImageItem(baseImage: .preview, virtualMachineCount: 3, allocatedByteCount: 21_400_000_000),
            BaseImageItem(baseImage: .previewBaseImage(named: "macOS 27 with Xcode"), virtualMachineCount: 1, allocatedByteCount: 48_900_000_000),
            BaseImageItem(baseImage: .previewBaseImage(named: "Tahoe", sourceName: "Tahoe", systemVersion: nil), virtualMachineCount: 0, allocatedByteCount: nil),
        ],
        createVirtualMachine: { _ in },
        moveToTrash: { _ in }
    )
    .frame(width: 680, height: 440)
}

#Preview("No Base Images") {
    BaseImagesContent(items: [], createVirtualMachine: { _ in }, moveToTrash: { _ in })
        .frame(width: 680, height: 440)
}
#endif
