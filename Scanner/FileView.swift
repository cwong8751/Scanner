//
//  FileView.swift
//  Scanner
//

import SwiftUI
import ImageIO

struct PhotoFile: Identifiable, Hashable {
    let url: URL
    let date: Date
    // Includes the date so a retaken photo with the same name refreshes its cell
    var id: String { "\(url.path)-\(date.timeIntervalSince1970)" }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

enum ImageDecoder {
    // Decodes a downsampled image so full-size photos are never held in memory
    static func downsampled(at url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return downsampled(source: src, maxPixel: maxPixel)
    }

    static func downsampled(data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return downsampled(source: src, maxPixel: maxPixel)
    }

    private static func downsampled(source src: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// Thumbnails are written when a photo is taken, so the grid normally just reads a tiny file.
// Photos without one (taken before this existed, or cache cleared) are generated on demand,
// a few at a time on a background queue, and cancelled when a cell scrolls away.
final class ThumbnailLoader: ObservableObject {
    static let shared = ThumbnailLoader()
    static let thumbPixels: CGFloat = 300

    // Progress of the catch-up that builds missing thumbnails; the grid shows an "indexing" banner
    @Published private(set) var indexTotal = 0
    @Published private(set) var indexDone = 0
    var isIndexing: Bool { indexDone < indexTotal }

    private let queue: OperationQueue = {
        let q = OperationQueue()
        // Everything that decodes photos (visible cells, prefetch, catch-up) shares this one
        // small queue, so total decoding work stays low no matter what asks for it
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private let memoryCache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 300
        return c
    }()
    // Caches: these are only thumbnails, so iOS may reclaim the space when storage is low and
    // the catch-up below simply rebuilds them
    private static let diskDir: URL = {
        let fm = FileManager.default
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("thumbnails", isDirectory: true)
        // Builds that briefly used Application Support: move them back rather than rebuild
        let moved = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("thumbnails", isDirectory: true)
        if fm.fileExists(atPath: moved.path), !fm.fileExists(atPath: dir.path) {
            try? fm.moveItem(at: moved, to: dir)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    // Prefetch operations still waiting or running; only touched on the main thread
    private var prefetching: [URL: Operation] = [:]

    // Keyed by modification date so a retaken photo gets a fresh thumbnail
    private static func diskURL(name: String, date: Date) -> URL {
        diskDir.appendingPathComponent("\(name)_\(Int(date.timeIntervalSince1970)).jpg")
    }

    private static func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    // One-time catch-up for photos that have no thumbnail yet (taken before thumbnails were saved
    // at capture time). Newest first, one photo at a time, lowest priority on the shared queue, so
    // anything the user is looking at is always served first. Each step queues the next, so the
    // queue never holds thousands of pending operations.
    func generateMissingThumbnails() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let missing = urls
                .filter { ["jpeg", "jpg", "png"].contains($0.pathExtension.lowercased()) }
                .map { PhotoFile(url: $0, date: Self.modificationDate(of: $0)) }
                .filter { !FileManager.default.fileExists(atPath: Self.diskURL(name: $0.name, date: $0.date).path) }
                .sorted { $0.date > $1.date }
            DispatchQueue.main.async {
                self?.indexDone = 0
                self?.indexTotal = missing.count
            }
            self?.enqueueCatchUp(missing, from: 0)
        }
    }

    private func enqueueCatchUp(_ photos: [PhotoFile], from index: Int) {
        guard index < photos.count else { return }
        let op = BlockOperation()
        op.queuePriority = .veryLow
        op.addExecutionBlock { [weak self] in
            guard let self = self else { return }
            let file = photos[index]
            autoreleasepool {
                let thumbURL = Self.diskURL(name: file.name, date: file.date)
                // The grid may already have built this one while the user was looking at it
                if !FileManager.default.fileExists(atPath: thumbURL.path) {
                    _ = self.makeThumbnail(for: file)
                }
            }
            DispatchQueue.main.async { self.indexDone = index + 1 }
            self.enqueueCatchUp(photos, from: index + 1)
        }
        queue.addOperation(op)
    }

    // Called right after a photo is saved, while its data is still in memory
    func storeThumbnail(fromJPEG data: Data, savedAt url: URL) {
        DispatchQueue.global(qos: .utility).async {
            guard let thumb = ImageDecoder.downsampled(data: data, maxPixel: Self.thumbPixels) else { return }
            let name = url.deletingPathExtension().lastPathComponent
            let thumbURL = Self.diskURL(name: name, date: Self.modificationDate(of: url))
            try? thumb.jpegData(compressionQuality: 0.7)?.write(to: thumbURL, options: .atomic)
            self.memoryCache.removeObject(forKey: url as NSURL)
        }
    }

    func cached(for file: PhotoFile) -> UIImage? {
        memoryCache.object(forKey: file.url as NSURL)
    }

    // Returns an operation the caller can cancel; completion runs on the main thread
    func load(_ file: PhotoFile, completion: @escaping (UIImage?) -> Void) -> Operation {
        let op = makeOperation(for: file, priority: .high, completion: completion)
        queue.addOperation(op)
        return op
    }

    // Warms the cache for files UIKit says are about to scroll into view
    func prefetch(_ files: [PhotoFile]) {
        for file in files where prefetching[file.url] == nil && cached(for: file) == nil {
            let url = file.url
            let op = makeOperation(for: file, priority: .low) { [weak self] _ in
                self?.prefetching[url] = nil
            }
            prefetching[url] = op
            queue.addOperation(op)
        }
    }

    func cancelPrefetch(_ files: [PhotoFile]) {
        for file in files {
            prefetching[file.url]?.cancel()
            prefetching[file.url] = nil
        }
    }

    private func makeOperation(for file: PhotoFile, priority: Operation.QueuePriority,
                               completion: @escaping (UIImage?) -> Void) -> Operation {
        let op = BlockOperation()
        op.queuePriority = priority
        op.addExecutionBlock { [weak op, weak self] in
            guard let self = self, let op = op, !op.isCancelled else { return }
            let image: UIImage? = autoreleasepool { self.makeThumbnail(for: file) }
            guard !op.isCancelled else { return }
            if let image = image { self.memoryCache.setObject(image, forKey: file.url as NSURL) }
            DispatchQueue.main.async { completion(image) }
        }
        return op
    }

    private func makeThumbnail(for file: PhotoFile) -> UIImage? {
        let thumbURL = Self.diskURL(name: file.name, date: file.date)
        if let cached = ImageDecoder.downsampled(at: thumbURL, maxPixel: Self.thumbPixels) { return cached }
        guard let image = ImageDecoder.downsampled(at: file.url, maxPixel: Self.thumbPixels) else { return nil }
        try? image.jpegData(compressionQuality: 0.7)?.write(to: thumbURL, options: .atomic)
        return image
    }
}

// MARK: - Grid (UICollectionView: cells are recycled, so only what's on screen exists)

final class PhotoCell: UICollectionViewCell {
    static let reuseID = "PhotoCell"

    private let imageView = UIImageView()
    private let label = UILabel()
    private var operation: Operation?
    private var fileID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)

        // Grey square shown until the thumbnail is found or calculated
        imageView.backgroundColor = .systemGray5
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8

        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle

        let stack = UIStackView(arrangedSubviews: [imageView, label])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        operation?.cancel()
        operation = nil
        fileID = nil
        imageView.image = nil
    }

    func configure(with file: PhotoFile) {
        fileID = file.id
        label.text = file.name
        if let cached = ThumbnailLoader.shared.cached(for: file) {
            imageView.image = cached
            return
        }
        imageView.image = nil
        operation = ThumbnailLoader.shared.load(file) { [weak self] image in
            // Ignore the result if this cell has since been reused for another photo
            guard let self = self, self.fileID == file.id else { return }
            self.imageView.image = image
        }
    }
}

final class PhotoGridController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    var files: [PhotoFile] = [] {
        didSet {
            guard files != oldValue else { return }
            collectionView.reloadData()
        }
    }
    var onSelect: (PhotoFile) -> Void = { _ in }

    init() {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            // Fewer, larger cells when the user has enlarged text
            let large = environment.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            let columns = large ? 2 : max(3, Int(width / 120))
            let item = NSCollectionLayoutItem(layoutSize: .init(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
                heightDimension: .estimated(150)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(150)),
                subitem: item, count: columns)
            group.interItemSpacing = .fixed(12)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 12
            section.contentInsets = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
            return section
        }
        super.init(collectionViewLayout: layout)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .systemBackground
        collectionView.register(PhotoCell.self, forCellWithReuseIdentifier: PhotoCell.reuseID)
        collectionView.prefetchDataSource = self
        collectionView.alwaysBounceVertical = true
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        files.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoCell.reuseID, for: indexPath) as! PhotoCell
        cell.configure(with: files[indexPath.item])
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onSelect(files[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        ThumbnailLoader.shared.prefetch(indexPaths.compactMap { $0.item < files.count ? files[$0.item] : nil })
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        ThumbnailLoader.shared.cancelPrefetch(indexPaths.compactMap { $0.item < files.count ? files[$0.item] : nil })
    }
}

struct PhotoGrid: UIViewControllerRepresentable {
    let files: [PhotoFile]
    let onSelect: (PhotoFile) -> Void

    func makeUIViewController(context: Context) -> PhotoGridController {
        PhotoGridController()
    }

    func updateUIViewController(_ controller: PhotoGridController, context: Context) {
        controller.onSelect = onSelect
        controller.files = files
    }
}

struct FileView: View {
    @ObservedObject private var loader = ThumbnailLoader.shared
    @State private var files: [PhotoFile] = []
    @State private var selected: PhotoFile?

    var body: some View {
        NavigationView {
            ZStack {
                PhotoGrid(files: files) { selected = $0 }
                    .ignoresSafeArea(edges: .bottom)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if loader.isIndexing {
                            indexingBanner
                        }
                    }
                if files.isEmpty {
                    Text("No photos yet")
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Photos")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: loadFiles)
            .sheet(item: $selected) { file in
                PhotoDetailView(file: file)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var indexingBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text("Indexing all photos")
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: "\(loader.indexDone) / \(loader.indexTotal)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func loadFiles() {
        DispatchQueue.global(qos: .userInitiated).async {
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
            let photos = urls
                .filter { ["jpeg", "jpg", "png"].contains($0.pathExtension.lowercased()) }
                .map { url -> PhotoFile in
                    let date = (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
                    return PhotoFile(url: url, date: date)
                }
                .sorted { $0.date > $1.date }
            DispatchQueue.main.async { if photos != files { files = photos } }
        }
    }
}

struct PhotoDetailView: View {
    let file: PhotoFile
    @State private var image: UIImage?
    @Environment(\.presentationMode) var presentationMode

    var body: some View {
        NavigationView {
            Group {
                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .onAppear {
                let url = file.url
                DispatchQueue.global(qos: .userInitiated).async {
                    let img = ImageDecoder.downsampled(at: url, maxPixel: 2000)
                    DispatchQueue.main.async { image = img }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}
