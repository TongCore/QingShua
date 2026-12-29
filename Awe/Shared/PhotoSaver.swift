// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import Photos

enum PhotoSaver {
    static func save(_ post: Post, progress: @escaping @MainActor (Int) -> Void) async throws {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            throw AweError.failed("请在「设置」中允许添加照片")
        }
        let r = try await AweClient.shared.download(post, progress: progress)
        try await PHPhotoLibrary.shared().performChanges {
            for f in r.files {
                if r.isVideo { PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: f) }
                else { PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: f) }
            }
        }
    }
}
