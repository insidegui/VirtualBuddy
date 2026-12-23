import SwiftUI
import BuddyPlatform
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var items: [BaseImageItem]
    var createVirtualMachine: (VBBaseImage) -> Void
    var moveToTrash: (VBBaseImage) -> Void

    var body: some View {
        Group {
            if items.isEmpty {
                BaseImagesEmptyView(reduceMotion: reduceMotion)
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
                .help(item.virtualMachineCount > 0 ? "Remove the virtual machines that use this image from the library before removing the image." : "")
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
    }
}

private struct BaseImagesEmptyView: View {
    var reduceMotion: Bool

    var body: some View {
        VStack(spacing: 16) {
            BaseImagesIllustration(reduceMotion: reduceMotion)
                .frame(maxWidth: 400, maxHeight: 210)
                .accessibilityHidden(true)

            VStack(spacing: 12) {
                Text("Base Images", bundle: #bundle)
                    .font(.system(.title, design: .rounded, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)

                Text("Create multiple virtual machines from the same macOS installation. Each virtual machine stores only its own changes, saving space on your Mac.", bundle: #bundle)

                Text("To get started, Control-click a macOS virtual machine in the library and choose **Create Base Image**.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .frame(maxWidth: 440)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }
}

private struct BaseImagesIllustration: NSViewRepresentable {
    var reduceMotion: Bool

    func makeNSView(context: Context) -> IllustrationView {
        let view = IllustrationView()
        if let artwork = view.artwork {
            artwork.beginTime = CACurrentMediaTime()
            view.platformLayer.addSublayer(artwork)
        }
        return view
    }

    func updateNSView(_ view: IllustrationView, context: Context) {
        let speed: Float = reduceMotion ? 0 : 1
        guard let artwork = view.artwork, artwork.speed != speed else { return }

        // At four seconds all three desktops show their individual changes.
        artwork.speed = speed
        artwork.timeOffset = reduceMotion ? 4 : 0
        artwork.beginTime = CACurrentMediaTime()
    }

    final class IllustrationView: NSView {
        let artwork = CALayer.load(assetNamed: "BaseImages", bundle: .virtualUI)

        override func layout() {
            super.layout()
            CALayer.resize(artwork, within: bounds, resetPosition: true, disableAnimations: true)
        }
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

#Preview("No Base Images — Reduce Motion") {
    BaseImagesEmptyView(reduceMotion: true)
        .frame(width: 620, height: 320)
}
#endif
