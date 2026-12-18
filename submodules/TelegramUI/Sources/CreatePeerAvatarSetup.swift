import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import MediaEditor
import MediaEditorScreen
import ItemListAvatarAndNameInfoItem
import Photos
import AVFoundation

struct CreatePendingPeerAvatar {
    let previewRepresentation: TelegramMediaImageRepresentation
    let isLoadingPreview: Bool
    let uploadedPhoto: Signal<UploadedPeerPhotoData, NoError>
    let uploadedVideo: Signal<UploadedPeerPhotoData?, NoError>?
    let videoStartTimestamp: Double?
    let markup: UploadPeerPhotoMarkup?
    
    var updatingAvatar: ItemListAvatarAndNameInfoItemUpdatingAvatar {
        return .image(self.previewRepresentation, self.isLoadingPreview)
    }
}

enum CreatePeerAvatarSetup {
    private static func makePhotoRepresentation(context: AccountContext, image: UIImage) -> (LocalFileMediaResource, TelegramMediaImageRepresentation)? {
        guard let data = image.jpegData(compressionQuality: 0.6) else {
            return nil
        }
        
        let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
        context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
        let representation = TelegramMediaImageRepresentation(
            dimensions: PixelDimensions(width: 640, height: 640),
            resource: resource,
            progressiveSizes: [],
            immediateThumbnailData: nil,
            hasVideo: false,
            isPersonal: false
        )
        return (resource, representation)
    }
    
    static func photo(context: AccountContext, image: UIImage) -> CreatePendingPeerAvatar? {
        guard let (resource, representation) = self.makePhotoRepresentation(context: context, image: image) else {
            return nil
        }
        
        return CreatePendingPeerAvatar(
            previewRepresentation: representation,
            isLoadingPreview: false,
            uploadedPhoto: context.engine.peers.uploadedPeerPhoto(resource: EngineMediaResource(resource)),
            uploadedVideo: nil,
            videoStartTimestamp: nil,
            markup: nil
        )
    }
    
    static func video(
        context: AccountContext,
        image: UIImage,
        video: MediaEditorScreenImpl.MediaResult.VideoResult?,
        values: MediaEditorValues?,
        markup: UploadPeerPhotoMarkup?,
        didCompleteLoadingPreview: @escaping (CreatePendingPeerAvatar) -> Void = { _ in }
    ) -> CreatePendingPeerAvatar? {
        var shouldUploadVideo = true
        if markup != nil {
            if let data = context.currentAppConfiguration.with({ $0 }).data, let uploadVideoValue = data["upload_markup_video"] as? Bool, uploadVideoValue {
                shouldUploadVideo = true
            } else {
                shouldUploadVideo = false
            }
        }
        
        guard let (photoResource, representation) = self.makePhotoRepresentation(context: context, image: image) else {
            return nil
        }
        
        let uploadedPhoto = context.engine.peers.uploadedPeerPhoto(resource: EngineMediaResource(photoResource))
        
        var videoStartTimestamp: Double? = nil
        if let values, let coverImageTimestamp = values.coverImageTimestamp, coverImageTimestamp > 0.0 {
            videoStartTimestamp = coverImageTimestamp - (values.videoTrimRange?.lowerBound ?? 0.0)
        }
        
        let hasVideoUpload = shouldUploadVideo && video != nil && values != nil
        guard hasVideoUpload, let video, let values else {
            return CreatePendingPeerAvatar(
                previewRepresentation: representation,
                isLoadingPreview: false,
                uploadedPhoto: uploadedPhoto,
                uploadedVideo: nil,
                videoStartTimestamp: videoStartTimestamp,
                markup: markup
            )
        }
        
        let account = context.account
        let videoResource: Signal<TelegramMediaResource?, UploadPeerPhotoError>
        
        var exportSubject: Signal<(MediaEditorVideoExport.Subject, Double), UploadPeerPhotoError>?
        switch video {
        case let .imageFile(path):
            if let image = UIImage(contentsOfFile: path) {
                exportSubject = .single((.image(image: image), 3.0))
            }
        case let .videoFile(path):
            let asset = AVURLAsset(url: NSURL(fileURLWithPath: path) as URL)
            exportSubject = MediaEditorVideoExport.avatarVideo(asset: asset, isStory: false)
        case let .asset(localIdentifier):
            exportSubject = MediaEditorVideoExport.avatarAsset(localIdentifier: localIdentifier)
        }
        
        guard let exportSubject else {
            return CreatePendingPeerAvatar(
                previewRepresentation: representation,
                isLoadingPreview: false,
                uploadedPhoto: uploadedPhoto,
                uploadedVideo: nil,
                videoStartTimestamp: videoStartTimestamp,
                markup: markup
            )
        }
        
        videoResource = exportSubject
        |> deliverOnMainQueue
        |> mapToSignal { exportSubject, duration in
            let configuration = recommendedVideoExportConfiguration(values: values, duration: duration, forceFullHd: true, frameRate: 60.0, isAvatar: true)
            return MediaEditorVideoExport.avatarResource(account: account, subject: exportSubject, configuration: configuration)
        }
        
        var completedAvatar: CreatePendingPeerAvatar?
        let uploadedVideo = (videoResource
        |> `catch` { _ -> Signal<TelegramMediaResource?, NoError> in
            return .single(nil)
        }
        |> mapToSignal { resource -> Signal<UploadedPeerPhotoData?, NoError> in
            if let resource {
                return context.engine.peers.uploadedPeerVideo(resource: EngineMediaResource(resource))
                |> map(Optional.init)
            } else {
                return .single(nil)
            }
        }
        |> afterNext { next in
            if let next, next.isCompleted, let completedAvatar {
                didCompleteLoadingPreview(completedAvatar)
            }
        })
        
        let pendingAvatar = CreatePendingPeerAvatar(
            previewRepresentation: representation,
            isLoadingPreview: true,
            uploadedPhoto: uploadedPhoto,
            uploadedVideo: uploadedVideo,
            videoStartTimestamp: videoStartTimestamp,
            markup: markup
        )
        completedAvatar = CreatePendingPeerAvatar(
            previewRepresentation: representation,
            isLoadingPreview: false,
            uploadedPhoto: uploadedPhoto,
            uploadedVideo: uploadedVideo,
            videoStartTimestamp: videoStartTimestamp,
            markup: markup
        )
        
        return pendingAvatar
    }
}
