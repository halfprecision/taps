#if os(iOS)
import Foundation
import Observation
@preconcurrency import Photos
import UIKit

enum PhotoAccess: Equatable, Sendable {
    case notDetermined
    case authorized
    case limited
    case denied
}

private func photoAccess(for status: PHAuthorizationStatus) -> PhotoAccess {
    switch status {
    case .authorized:
        return .authorized
    case .limited:
        return .limited
    case .denied, .restricted:
        return .denied
    case .notDetermined:
        return .notDetermined
    @unknown default:
        return .denied
    }
}

struct PhotoAsset: Identifiable {
    let asset: PHAsset

    var id: String {
        asset.localIdentifier
    }
}

struct PhotoAssetCollection: RandomAccessCollection {
    typealias Index = Int
    typealias Element = PhotoAsset

    let fetchResult: PHFetchResult<PHAsset>?

    var startIndex: Int {
        0
    }

    var endIndex: Int {
        fetchResult?.count ?? 0
    }

    subscript(position: Int) -> PhotoAsset {
        PhotoAsset(asset: fetchResult!.object(at: position))
    }

    func index(after i: Int) -> Int {
        i + 1
    }

    func index(before i: Int) -> Int {
        i - 1
    }
}

private final class PhotoLibraryObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @MainActor @Sendable () -> Void

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        super.init()
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        _ = changeInstance
        let onChange = self.onChange
        Task { @MainActor in
            onChange()
        }
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }
}

private struct PhotoImageResult: @unchecked Sendable {
    let image: UIImage?
    let completion: @MainActor (UIImage?) -> Void
}

private final class PhotoDataRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: PHImageRequestID = PHInvalidImageRequestID
    private var cancelled = false
    private var continuation: CheckedContinuation<Data?, Never>?
    private var manager: PHCachingImageManager?

    func begin(
        continuation: CheckedContinuation<Data?, Never>,
        manager: PHCachingImageManager
    ) {
        lock.lock()
        self.continuation = continuation
        self.manager = manager
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            continuation.resume(returning: nil)
        }
    }

    func setIdentifier(_ id: PHImageRequestID) {
        lock.lock()
        identifier = id
        let shouldCancel = cancelled
        let manager = self.manager
        lock.unlock()
        if shouldCancel {
            if id != PHInvalidImageRequestID {
                manager?.cancelImageRequest(id)
            }
            finish(nil)
        }
    }

    func finish(_ data: Data?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: data)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let id = identifier
        let manager = self.manager
        lock.unlock()
        if id != PHInvalidImageRequestID {
            manager?.cancelImageRequest(id)
        }
        finish(nil)
    }
}

@MainActor
@Observable
final class PhotoGridModel {
    private(set) var access: PhotoAccess = .notDetermined
    private(set) var revision = 0

    @ObservationIgnored private var fetchResult: PHFetchResult<PHAsset>?
    private let imageManager = PHCachingImageManager()
    @ObservationIgnored private var observer: PhotoLibraryObserver?
    @ObservationIgnored private var started = false

    var count: Int {
        fetchResult?.count ?? 0
    }

    var assets: PhotoAssetCollection {
        _ = revision
        return PhotoAssetCollection(fetchResult: fetchResult)
    }

    func start() async {
        if started {
            return
        }
        started = true
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .notDetermined {
            let resolved = await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                    continuation.resume(returning: photoAccess(for: status))
                }
            }
            guard !Task.isCancelled else {
                started = false
                return
            }
            apply(access: resolved)
        } else {
            apply(access: photoAccess(for: current))
        }
    }

    func stop() {
        observer = nil
        imageManager.stopCachingImagesForAllAssets()
        started = false
    }

    func asset(withID id: String) -> PHAsset? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        return result.firstObject
    }

    func requestImage(
        for asset: PHAsset,
        targetSize: CGSize,
        completion: @escaping @MainActor (UIImage?) -> Void
    ) -> PHImageRequestID {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        return imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        ) { image, info in
            if (info?[PHImageCancelledKey] as? Bool) == true {
                return
            }
            if info?[PHImageErrorKey] != nil {
                return
            }
            guard let image else {
                return
            }
            let result = PhotoImageResult(image: image, completion: completion)
            Task { @MainActor in
                result.completion(result.image)
            }
        }
    }

    func cancelImageRequest(_ identifier: PHImageRequestID?) {
        guard let identifier, identifier != PHInvalidImageRequestID else {
            return
        }
        imageManager.cancelImageRequest(identifier)
    }

    func startCaching(assets: [PHAsset], targetSize: CGSize) {
        guard !assets.isEmpty else {
            return
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        imageManager.startCachingImages(
            for: assets,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        )
    }

    func stopCaching(assets: [PHAsset], targetSize: CGSize) {
        guard !assets.isEmpty else {
            return
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        imageManager.stopCachingImages(
            for: assets,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        )
    }

    func loadOriginalData(for asset: PHAsset) async -> Data? {
        let request = PhotoDataRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.begin(continuation: continuation, manager: imageManager)
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .none
                options.version = .current
                let identifier = imageManager.requestImageDataAndOrientation(
                    for: asset,
                    options: options
                ) { data, _, _, info in
                    if (info?[PHImageCancelledKey] as? Bool) == true {
                        request.finish(nil)
                        return
                    }
                    if info?[PHImageErrorKey] != nil {
                        request.finish(nil)
                        return
                    }
                    request.finish(data)
                }
                request.setIdentifier(identifier)
            }
        } onCancel: {
            request.cancel()
        }
    }

    private func apply(access: PhotoAccess) {
        self.access = access
        switch access {
        case .authorized, .limited:
            loadAssets()
        case .denied:
            fetchResult = nil
            revision += 1
        case .notDetermined:
            break
        }
    }

    private func loadAssets() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        fetchResult = PHAsset.fetchAssets(with: .image, options: options)
        if observer == nil {
            let observer = PhotoLibraryObserver { [weak self] in
                self?.reloadAssets()
            }
            self.observer = observer
            PHPhotoLibrary.shared().register(observer)
        }
        revision += 1
    }

    private func reloadAssets() {
        guard access == .authorized || access == .limited else {
            return
        }
        loadAssets()
    }
}
#endif
