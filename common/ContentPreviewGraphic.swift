import AppKit
import Darwin
import ImageIO
import PDFKit

struct ContentPreviewGraphic {
    let image: CGImage
    /// Normierte Koordinaten der orientierten Rastergrafik, Ursprung unten links.
    let highlight: CGRect?
    let position: DocumentPosition

    enum Failure: Error {
        case sourceChanged, localUnavailable, limit, unreadable, cancelled
    }

    private static let maximumFileBytes = 64 * 1024 * 1024
    private static let previewEdge: CGFloat = 1280

    static func load(path: Data, expected: ContentSourceGeneration, snippet: ContentSnippet,
                     position: DocumentPosition, cancelled: () -> Bool) -> Result<Self, Failure> {
        guard !cancelled() else { return .failure(.cancelled) }
        let deadline = DispatchTime.now() + .seconds(2)
        let bytes = LocalContentAccess.withoutMaterialization(allowLegacy: false) {
            readLocal(path: path, expected: expected, deadline: deadline, cancelled: cancelled)
        } ?? .failure(.localUnavailable)
        return bytes.flatMap { data in
            guard !cancelled() else { return .failure(.cancelled) }
            guard DispatchTime.now() < deadline else { return .failure(.limit) }
            let result = autoreleasepool {
                position.kind == "imageOCR" ? image(data, position: position) : pdf(data, snippet: snippet, position: position)
            }
            guard !cancelled() else { return .failure(.cancelled) }
            guard DispatchTime.now() < deadline else { return .failure(.limit) }
            guard ContentSourceGeneration.current(path, localOnly: true) == expected else { return .failure(.sourceChanged) }
            return result
        }
    }

    private static func readLocal(path: Data, expected: ContentSourceGeneration, deadline: DispatchTime,
                                  cancelled: () -> Bool) -> Result<Data, Failure> {
        guard path.first == 47, path.count < Int(PATH_MAX), !path.contains(0) else { return .failure(.localUnavailable) }
        let name = path.map(CChar.init(bitPattern:)) + [0]
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        var volume = statfs()
        // Vor dem Öffnen sowohl den angeforderten als auch den aufgelösten Pfad
        // prüfen. Der Deskriptor bestätigt anschließend dieselbe Quelle und deren lokale Ablage.
        let resolvedLocally = name.withUnsafeBufferPointer { source in
            guard let source = source.baseAddress else { return false }
            return realpath(source, &resolved) != nil && statfs(source, &volume) == 0
        }
        guard resolvedLocally, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              outsideUnverifiedProvider(name, resolved) else { return .failure(.localUnavailable) }
        guard !cancelled() else { return .failure(.cancelled) }
        guard DispatchTime.now() < deadline else { return .failure(.limit) }
        let descriptor = resolved.withUnsafeBufferPointer { open($0.baseAddress!, O_RDONLY | O_NONBLOCK | O_NOFOLLOW) }
        guard descriptor >= 0 else { return .failure(.localUnavailable) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }

        var information = stat()
        guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == S_IFREG,
              fstatfs(descriptor, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              information.st_flags & UInt32(SF_DATALESS) == 0 else { return .failure(.localUnavailable) }
        guard ContentSourceGeneration.from(information) == expected else { return .failure(.sourceChanged) }
        var opened = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard opened.withUnsafeMutableBufferPointer({ fcntl(descriptor, F_GETPATH, $0.baseAddress!) }) == 0,
              outsideUnverifiedProvider(opened) else { return .failure(.localUnavailable) }
        guard (1...Int64(maximumFileBytes)).contains(information.st_size) else { return .failure(.limit) }
        let length = Int(information.st_size)
        var data = Data()
        do {
            while data.count < length {
                guard !cancelled() else { return .failure(.cancelled) }
                guard DispatchTime.now() < deadline else { return .failure(.limit) }
                guard let chunk = try handle.read(upToCount: min(length - data.count, 65_536)), !chunk.isEmpty else {
                    return .failure(.sourceChanged)
                }
                data.append(chunk)
            }
        } catch { return .failure(.unreadable) }
        guard fstat(descriptor, &information) == 0, ContentSourceGeneration.from(information) == expected,
              ContentSourceGeneration.current(path, localOnly: true) == expected else { return .failure(.sourceChanged) }
        return .success(data)
    }

    private static func outsideUnverifiedProvider(_ paths: [CChar]...) -> Bool {
        // Wie die lokale Inhaltspolitik über die Ordneridentität prüfen, damit
        // andere Schreibweisen, Links und Firmlinks die Providergrenze erhalten.
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
        var provider = stat()
        guard stat(folder.path, &provider) == 0 else { return errno == ENOENT }
        guard provider.st_mode & S_IFMT == S_IFDIR else { return false }
        for path in paths {
            var ancestor = Array(path.prefix(while: { $0 != 0 }))
            while let separator = ancestor.lastIndex(of: 47), separator > 0 {
                ancestor.removeSubrange(separator...)
                var facts = stat()
                guard (ancestor + [0]).withUnsafeBufferPointer({ stat($0.baseAddress!, &facts) }) == 0,
                      facts.st_dev != provider.st_dev || facts.st_ino != provider.st_ino else { return false }
            }
        }
        return true
    }

    private static func image(_ data: Data, position: DocumentPosition) -> Result<Self, Failure> {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "public.tiff", "com.microsoft.bmp", "com.compuserve.gif",
               "public.heic", "public.heif", "org.webmproject.webp", "public.webp"].contains(type),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              let depth = properties[kCGImagePropertyDepth as String] as? Int, (1...16).contains(depth)
        else { return .failure(.unreadable) }
        guard (1...8192).contains(width), (1...8192).contains(height), width * height <= 12_000_000 else {
            return .failure(.limit)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(previewEdge),
        ] as CFDictionary) else { return .failure(.unreadable) }
        return .success(Self(image: image, highlight: ocrHighlight(position), position: position))
    }

    private static func pdf(_ data: Data, snippet: ContentSnippet, position: DocumentPosition) -> Result<Self, Failure> {
        guard let document = PDFDocument(data: data), !document.isEncrypted, !document.isLocked,
              position.page > 0, let page = document.page(at: position.page - 1), let reference = page.pageRef
        else { return .failure(.unreadable) }
        let crop = reference.getBoxRect(.cropBox)
        guard crop.origin.x.isFinite, crop.origin.y.isFinite, crop.width.isFinite, crop.height.isFinite,
              crop.width > 0, crop.height > 0 else { return .failure(.unreadable) }
        let rotated = reference.rotationAngle % 180 != 0
        let size = rotated ? CGSize(width: crop.height, height: crop.width) : crop.size
        let edge = max(size.width, size.height)
        let width = max(1, Int((size.width / edge * previewEdge).rounded()))
        let height = max(1, Int((size.height / edge * previewEdge).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return .failure(.limit) }
        let raster = CGRect(x: 0, y: 0, width: width, height: height)
        // Core Graphics zentriert kleine Seiten in der Zielfläche. Die
        // Auflösung der Vorschau soll diese Seiten ebenfalls ausfüllen.
        let scale = min(raster.width / size.width, raster.height / size.height)
        guard scale.isFinite, scale > 0 else { return .failure(.limit) }
        let fitted = CGRect(x: 0, y: 0, width: raster.width / scale, height: raster.height / scale)
        let transform = reference.getDrawingTransform(.cropBox, rect: fitted, rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(raster)
        context.concatenate(transform)
        context.drawPDFPage(reference)
        guard let image = context.makeImage() else { return .failure(.unreadable) }
        var highlight = pdfOCRHighlight(position, page: reference, size: size, transform: transform, raster: raster)
        if ["pdfkit-v1", "pdfkit-vision-v1"].contains(position.reader), position.kind != "pdfOCR",
           let text = page.string, let range = pdfMatchRange(in: text, line: position.line, snippet: snippet),
           let selection = page.selection(for: range), let selectedText = selection.string, let excerpt = snippet.range,
           selectedText.utf16.elementsEqual((snippet.text as NSString).substring(with: excerpt).utf16) {
            highlight = normalized(selection.bounds(for: page).applying(transform), in: raster)
        }
        return .success(Self(image: image, highlight: highlight, position: position))
    }

    private static func ocrHighlight(_ position: DocumentPosition) -> CGRect? {
        guard let coordinates = position.ocrRegion, coordinates.count == 4,
              coordinates[2] > 0, coordinates[3] > 0 else { return nil }
        return CGRect(x: coordinates[0], y: coordinates[1], width: coordinates[2], height: coordinates[3])
    }

    private static func pdfOCRHighlight(_ position: DocumentPosition, page: CGPDFPage, size: CGSize,
                                        transform: CGAffineTransform, raster: CGRect) -> CGRect? {
        guard let region = ocrHighlight(position) else { return nil }
        if position.reader != "pdfkit-vision-v1" { return region }
        // pdfkit-vision-v1 erfasst normierte Koordinaten im eigenen 150-DPI-
        // Raster. Die Ränder seiner Renderfläche gehören nicht zur Seite.
        let original = CGRect(x: 0, y: 0, width: ceil(size.width * 150 / 72), height: ceil(size.height * 150 / 72))
        guard original.width.isFinite, original.height.isFinite, !original.isEmpty else { return nil }
        let toOriginal = page.getDrawingTransform(.cropBox, rect: original, rotate: 0, preserveAspectRatio: true)
        let fromUnit = CGAffineTransform(scaleX: original.width, y: original.height)
        let pixels = region.applying(fromUnit.concatenating(toOriginal.inverted()).concatenating(transform))
        return normalized(pixels, in: raster)
    }

    private static func normalized(_ rect: CGRect, in raster: CGRect) -> CGRect? {
        let region = rect.intersection(raster)
        guard !region.isNull, !region.isEmpty, region.minX.isFinite, region.minY.isFinite,
              region.width.isFinite, region.height.isFinite else { return nil }
        return CGRect(x: region.minX / raster.width, y: region.minY / raster.height,
                      width: region.width / raster.width, height: region.height / raster.height)
    }

    private static func pdfMatchRange(in text: String, line: Int, snippet: ContentSnippet) -> NSRange? {
        guard text.utf8.count <= 256 * 1024, line > 0, let match = snippet.range, match.length > 0 else { return nil }
        let page = text as NSString
        // Python splitlines zählt auch weitere Steuerzeichen und fasst CRLF
        // zusammen. Der UTF-8-Leser lässt eine führende BOM aus dem Zeileninhalt weg.
        let breaks = CharacterSet(charactersIn: "\n\r\u{B}\u{C}\u{1C}\u{1D}\u{1E}\u{85}\u{2028}\u{2029}")
        var start = page.length > 0 && page.character(at: 0) == 0xFEFF ? 1 : 0
        for number in 1...line {
            guard start < page.length else { return nil }
            let remaining = NSRange(location: start, length: page.length - start)
            let end = page.rangeOfCharacter(from: breaks, range: remaining)
            if number == line {
                let upper = end.location == NSNotFound ? page.length : end.location
                var options: NSString.CompareOptions = .literal
                if !snippet.prefixTruncated { options.insert(.anchored) }
                else if !snippet.suffixTruncated { options.formUnion([.backwards, .anchored]) }
                let row = NSRange(location: start, length: upper - start)
                let excerpt = page.range(of: snippet.text, options: options, range: row)
                guard excerpt.location != NSNotFound, snippet.suffixTruncated || NSMaxRange(excerpt) == upper else { return nil }
                if snippet.prefixTruncated && snippet.suffixTruncated {
                    let rest = NSRange(location: excerpt.location + 1, length: upper - excerpt.location - 1)
                    guard page.range(of: snippet.text, options: .literal, range: rest).location == NSNotFound else { return nil }
                }
                return NSRange(location: excerpt.location + match.location, length: match.length)
            }
            guard end.location != NSNotFound else { return nil }
            start = NSMaxRange(end)
            if start < page.length, page.character(at: end.location) == 13, page.character(at: start) == 10 { start += 1 }
        }
        return nil
    }
}

final class ContentPreviewGraphicView: NSView {
    var graphic: ContentPreviewGraphic? {
        didSet {
            isHidden = graphic == nil
            if let graphic {
                let marker = graphic.highlight == nil ? "" : tr(" · Fundbereich markiert", " · Match region highlighted")
                setAccessibilityLabel(graphic.position.title + marker)
            }
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("contentPreviewGraphic")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let graphic, let context = NSGraphicsContext.current?.cgContext else { return }
        let canvas = bounds.insetBy(dx: 2, dy: 2)
        guard canvas.width > 0, canvas.height > 0 else { return }
        let width = CGFloat(graphic.image.width), height = CGFloat(graphic.image.height)
        let scale = min(canvas.width / width, canvas.height / height)
        let frame = CGRect(x: canvas.midX - width * scale / 2, y: canvas.midY - height * scale / 2,
                           width: width * scale, height: height * scale)
        context.interpolationQuality = .high
        context.draw(graphic.image, in: frame)
        guard let region = graphic.highlight else { return }
        let marker = CGRect(x: frame.minX + region.minX * frame.width, y: frame.minY + region.minY * frame.height,
                            width: region.width * frame.width, height: region.height * frame.height)
        context.setFillColor(NSColor.systemYellow.withAlphaComponent(0.33).cgColor)
        context.fill(marker)
        context.setStrokeColor(NSColor.systemOrange.cgColor)
        context.setLineWidth(2)
        context.stroke(marker)
    }
}
