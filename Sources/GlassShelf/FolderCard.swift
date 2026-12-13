import SwiftUI
import PDFKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

/// Front and back share the same tab silhouette as a physical file folder.
struct FolderShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = min(12, h * 0.20), lip = min(9, h * 0.16)
        return Path { p in
            p.move(to: CGPoint(x: r, y: 0))
            p.addLine(to: CGPoint(x: w*0.33, y: 0))
            p.addCurve(to: CGPoint(x: w*0.53, y: lip), control1: CGPoint(x: w*0.43, y: 0), control2: CGPoint(x: w*0.42, y: lip))
            p.addLine(to: CGPoint(x: w-r, y: lip))
            p.addQuadCurve(to: CGPoint(x: w, y: lip+r), control: CGPoint(x: w, y: lip))
            p.addLine(to: CGPoint(x: w, y: h-r))
            p.addQuadCurve(to: CGPoint(x: w-r, y: h), control: CGPoint(x: w, y: h))
            p.addLine(to: CGPoint(x: r, y: h))
            p.addQuadCurve(to: CGPoint(x: 0, y: h-r), control: CGPoint(x: 0, y: h))
            p.addLine(to: CGPoint(x: 0, y: r))
            p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
            p.closeSubpath()
        }
    }
}

struct FolderBack: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        FolderShape().fill(LinearGradient(colors: scheme == .dark
            ? [Color(white: 0.31), Color(white: 0.23)] : [Color(white: 0.83), Color(white: 0.91)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

struct FolderPocket: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        FolderShape()
            .fill(.thinMaterial)
            .overlay(FolderShape().fill(LinearGradient(colors: [.white.opacity(0.25), .cyan.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(FolderShape().stroke(scheme == .dark ? Color.white.opacity(0.19) : .white.opacity(0.92), lineWidth: 1))
            .shadow(color: .black.opacity(0.065), radius: 2, y: 1)
    }
}


struct EmptyFolder: View {
    let lifted: Bool
    var body: some View {
        ZStack(alignment: .bottom) {
            FolderBack()
            RoundedRectangle(cornerRadius: 6).fill(.background)
                .frame(width: 70, height: 53).rotationEffect(.degrees(-7)).offset(x: -2, y: lifted ? -24 : -14)
            RoundedRectangle(cornerRadius: 6).fill(.background.shadow(.drop(color: .black.opacity(0.12), radius: 1)))
                .frame(width: 66, height: 53).rotationEffect(.degrees(5)).offset(x: 6, y: lifted ? -22 : -11)
            FolderPocket().frame(height: 42)
        }.frame(width: 90, height: 73)
    }
}

struct FilePreview {
    var mediaSymbol: String?
    var duration: String?
    var image: NSImage?
    var text: String?
    static let cache = NSCache<NSString, Box>()
    final class Box: NSObject {
        let value: FilePreview
        init(_ value: FilePreview) { self.value = value }
    }

    static func load(_ url: URL) async -> FilePreview {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .contentTypeKey, .isDirectoryKey])
        let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        var preview = FilePreview()
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 384,
                kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) {
            preview.image = NSImage(cgImage: cg, size: .zero)
        } else if type?.conforms(to: .pdf) == true, let page = PDFDocument(url: url)?.page(at: 0) {
            preview.image = page.thumbnail(of: NSSize(width: 320, height: 360), for: .cropBox)
        } else if type?.conforms(to: .movie) == true || type?.conforms(to: .audio) == true {
            let isMovie = type?.conforms(to: .movie) == true
            preview.mediaSymbol = isMovie ? "film" : "waveform"
            let asset = AVURLAsset(url: url)
            if let time = try? await asset.load(.duration), time.seconds.isFinite, time.seconds >= 0 {
                let seconds = Int(time.seconds.rounded())
                preview.duration = String(format: "%d:%02d", seconds / 60, seconds % 60)
            }
            if isMovie {
                let frames = AVAssetImageGenerator(asset: asset)
                frames.appliesPreferredTrackTransform = true
                frames.maximumSize = CGSize(width: 320, height: 200)
                if let frame = try? await frames.image(at: .zero) {
                    preview.image = NSImage(cgImage: frame.image, size: .zero)
                }
            }
        } else if type?.conforms(to: .text) == true || ["md","log","csv","json","yaml","yml"].contains(url.pathExtension.lowercased()) {
            if let file = try? FileHandle(forReadingFrom: url) {
                defer { try? file.close() }
                if let data = try? file.read(upToCount: 1024) {
                    preview.text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        cache.countLimit = 120
        cache.setObject(Box(preview), forKey: key)
        return preview
    }
}


struct FileCard: View {
    let file: ShelfFile
    let count: Int
    let visible: [URL]
    @ObservedObject var browser: ShelfBrowser
    @State private var preview = FilePreview()
    @State private var childCount: Int?
    @State private var hovered = false
    @State private var targeted = false
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) var reduced
    var folder: Bool { ShelfDirectory.isFolder(file.location) }
    var chosen: Bool { browser.selection.contains(file.location) }
    private var name: String { file.location.lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                if folder {
                    ZStack(alignment: .bottom) {
                        FolderBack()
                        if (childCount ?? 0) > 0 {
                            ForEach(0..<2) { i in
                                RoundedRectangle(cornerRadius: 4).fill(.background)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.12), lineWidth: 0.6))
                                    .frame(width: 51, height: 31).rotationEffect(.degrees(i == 0 ? -6 : 4))
                                    .offset(x: CGFloat(i*4-2), y: (hovered || targeted) && !reduced ? -12 : -8)
                            }
                        }
                        FolderPocket().frame(height: 24)
                    }.frame(width: 65, height: 45).padding(.top, 2)
                } else if let image = preview.image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .shadow(color: .black.opacity(0.16), radius: 2, y: 1).padding(.vertical, 2)
                } else if let symbol = preview.mediaSymbol {
                    Image(systemName: symbol).font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } else if let text = preview.text, !text.isEmpty {
                    Text(text).font(.system(size: 8, design: .monospaced)).lineLimit(3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(6).background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.location.path))
                        .resizable().scaledToFit().frame(height: 39)
                }
            }.frame(maxWidth: .infinity).frame(height: 49)
                .overlay(alignment: .bottomTrailing) {
                    if let duration = preview.duration {
                        Text(duration).font(.system(size: 9, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.68), in: Capsule())
                            .accessibilityLabel("时长 " + duration)
                    }
                }
            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                Text(folder ? childCount.map { "\($0) 项" } ?? "文件夹" :
                        (file.location.pathExtension.isEmpty ? "文件" : String(file.location.pathExtension.uppercased().prefix(8))))
                Text("· \(count) 次")
                Spacer()
            }.font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(chosen || targeted ? Color.accentColor.opacity(0.17) : .primary.opacity(hovered ? 0.075 : 0.035))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(chosen || targeted ? Color.accentColor : .primary.opacity(0.10),
                                                             lineWidth: chosen || targeted ? 1.6 : 0.65)
            FileDragHandle(file: file, browser: browser, visible: visible, folder: folder, details: { details = true },
                           highlight: { targeted = $0 })
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottomTrailing) {
            Button { details.toggle() } label: {
                Image(systemName: "ellipsis").font(.system(size: 10, weight: .semibold)).frame(width: 21, height: 18)
            }.buttonStyle(.plain).padding(.trailing, 4).padding(.bottom, 2)
                .help("详情与使用记录").accessibilityLabel("\(name) 的详情")
                .popover(isPresented: $details) { detailView }
        }
        .onHover { hovered = $0 }
        .accessibilityAction(named: Text(folder ? "进入文件夹" : "打开文件")) { browser.open(file) }
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: hovered || targeted)
        .task(id: file.location) {
            let url = file.location
            if folder {
                let n = await Task.detached { try? ShelfDirectory.children(of: url).count }.value
                if !Task.isCancelled { childCount = n }
            } else {
                let value = await Task.detached(priority: .utility) { await FilePreview.load(url) }.value
                if !Task.isCancelled { preview = value }
            }
        }
    }

    private var detailView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text(file.location.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                GridRow { Text("使用次数"); Text("近 7 天 \(file.stats(in: .week, at: Date()).count) 次 · 近 30 天 \(file.stats(in: .month, at: Date()).count) 次") }
                GridRow { Text("上次使用"); Text(stamp(file.lastUsedAt)) }
                GridRow { Text("上次打开"); Text(stamp(file.lastOpenedAt)) }
            }.font(.caption)
            Divider()
            HStack {
                Button(folder ? "进入文件夹" : "打开文件") { details = false; browser.open(file) }
                Button("复制文件") { details = false; browser.copy([file.location], paths: false) }
                Button("复制路径") { details = false; browser.copy([file.location], paths: true) }
            }
            HStack {
                Button("在访达中显示") { details = false; NSWorkspace.shared.activateFileViewerSelecting([file.location]) }
                if browser.current.folder == nil {
                    Button("移出暂存架") { details = false; browser.store.remove([file.id]) }
                }
            }
        }.controlSize(.small).padding(15).frame(width: 300)
    }

    private func stamp(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .shortened) ?? "暂无记录"
    }
}

