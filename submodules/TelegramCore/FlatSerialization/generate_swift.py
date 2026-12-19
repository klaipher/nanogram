"""Generate Swift without changing the FlatBuffers JSON and reflection schema.

The historic JSON keys in Models are public. Only the Swift generator consumes
these temporary schemas. Pin each spelling to its containing type and field ID
so future schema changes go straight to flatc's strict checks.
"""

import argparse
import re
import subprocess
import tempfile
from pathlib import Path

_FIELDS = {
    "BotUserInfo": {1: "inlinePlaceholder"},
    "EmojiMarkup": {2: "backgroundColors"},
    "EmojiMarkup_Content_Emoji": {0: "fileId"},
    "EmojiMarkup_Content_Sticker": {0: "packReference", 1: "fileId"},
    "InstantPage": {2: "isComplete", 6: "noAnimatePaths"},
    "InstantPageBlock_Image": {3: "webpageId"},
    "InstantPageBlock_PostEmbed": {1: "webpageId", 2: "avatarId"},
    "InstantPageBlock_WebEmbed": {4: "stretchToWidth", 5: "allowScrolling", 6: "coverId"},
    "InstantPageButton": {3: "isLink"},
    "InstantPageButtonAction_Callback": {1: "requiresPassword"},
    "InstantPageButtonAction_OpenUserProfile": {0: "peerId"},
    "InstantPageButtonAction_SwitchInline": {1: "samePeer", 2: "peerTypes"},
    "InstantPageButtonAction_UrlAuth": {1: "buttonId"},
    "InstantPageListItem_Blocks": {2: "checkState"},
    "InstantPageListItem_Text": {2: "checkState"},
    "InstantPageRelatedArticle": {1: "webpageId", 4: "photoId"},
    "InstantPageTableCell": {3: "verticalAlignment"},
    "MessageId": {0: "peerId"},
    "MessageReference": {2: "messageId", 6: "threadId"},
    "PartialMediaReference_StickerPack": {0: "stickerPack"},
    "PartialMediaReference_WebPage": {0: "webPage"},
    "PeerCollectibleColor": {
        0: "collectibleId",
        1: "giftEmojiFileId",
        2: "backgroundEmojiId",
        3: "accentColor",
        5: "darkAccentColor",
        6: "darkColors",
    },
    "PeerEmojiStatus": {1: "expirationDate"},
    "PeerEmojiStatusContentEmoji": {0: "fileId"},
    "PeerEmojiStatusContentStarGift": {
        1: "fileId",
        4: "patternFileId",
        5: "innerColor",
        6: "outerColor",
        7: "patternColor",
        8: "textColor",
    },
    "PeerReference_Channel": {1: "accessHash"},
    "PeerReference_User": {1: "accessHash"},
    "RichText_CustomEmoji": {0: "fileId"},
    "RichText_MentionName": {1: "peerId"},
    "RichText_Url": {2: "webpageId"},
    "StickerPackCollectionInfo": {
        2: "accessHash",
        4: "shortName",
        6: "thumbnailFileId",
        7: "immediateThumbnailData",
    },
    "StickerPackReference_Id": {1: "accessHash"},
    "StoredDeviceContactData": {0: "firstName", 1: "lastName", 2: "phoneNumbers"},
    "TelegramChannel": {
        1: "accessHash",
        5: "creationDate",
        7: "participationStatus",
        10: "restrictionInfo",
        11: "adminRights",
        12: "bannedRights",
        13: "defaultBannedRights",
        15: "storiesHidden",
        16: "nameColor",
        17: "backgroundEmojiId",
        18: "profileColor",
        19: "profileBackgroundEmojiId",
        20: "emojiStatus",
        21: "approximateBoostLevel",
        22: "subscriptionUntilDate",
        23: "verificationIconFileId",
        24: "sendPaidMessageStars",
        25: "linkedMonoforumId",
        26: "linkedBotId",
        27: "linkedCommunityId",
    },
    "TelegramChatBannedRights": {1: "untilDate"},
    "TelegramCommunity": {
        1: "accessHash",
        4: "creationDate",
        5: "participationStatus",
        7: "collapsedInDialogs",
        8: "adminRights",
        9: "defaultBannedRights",
    },
    "TelegramGroup": {
        3: "participantCount",
        7: "defaultBannedRights",
        8: "migrationReference",
        9: "creationDate",
    },
    "TelegramGroupToChannelMigrationReference": {0: "peerId", 1: "accessHash"},
    "TelegramMediaFile": {
        0: "fileId",
        1: "partialReference",
        3: "previewRepresentations",
        4: "videoThumbnails",
        5: "videoCover",
        6: "immediateThumbnailData",
        7: "mimeType",
        10: "alternativeRepresentations",
    },
    "TelegramMediaFileAttribute_Audio": {0: "isVoice"},
    "TelegramMediaFileAttribute_CustomEmoji": {0: "isPremium", 1: "isSingleColor", 3: "packReference"},
    "TelegramMediaFileAttribute_FileName": {0: "fileName"},
    "TelegramMediaFileAttribute_Sticker": {0: "displayText", 1: "packReference", 2: "maskData"},
    "TelegramMediaFileAttribute_Video": {4: "preloadSize", 5: "coverTime", 6: "videoCodec"},
    "TelegramMediaImage": {
        0: "imageId",
        2: "videoRepresentations",
        3: "immediateThumbnailData",
        4: "emojiMarkup",
        6: "partialReference",
    },
    "TelegramMediaImageReference": {0: "imageId", 1: "accessHash", 2: "fileReference"},
    "TelegramMediaImageRepresentation": {
        3: "progressiveSizes",
        4: "immediateThumbnailData",
        5: "hasVideo",
        6: "isPersonal",
        7: "typeHint",
    },
    "TelegramMediaResource_CloudDocumentMediaResource": {
        0: "datacenterId",
        1: "fileId",
        2: "accessHash",
        4: "fileReference",
        5: "fileName",
    },
    "TelegramMediaResource_CloudDocumentSizeMediaResource": {
        0: "datacenterId",
        1: "documentId",
        2: "accessHash",
        3: "sizeSpec",
        4: "fileReference",
    },
    "TelegramMediaResource_CloudFileMediaResource": {
        0: "datacenterId",
        1: "volumeId",
        2: "localId",
        5: "fileReference",
    },
    "TelegramMediaResource_CloudPeerPhotoSizeMediaResource": {
        0: "datacenterId",
        1: "photoId",
        2: "sizeSpec",
        3: "volumeId",
        4: "localId",
    },
    "TelegramMediaResource_CloudPhotoSizeMediaResource": {
        0: "datacenterId",
        1: "photoId",
        2: "accessHash",
        3: "sizeSpec",
        5: "fileReference",
    },
    "TelegramMediaResource_CloudStickerPackThumbnailMediaResource": {
        0: "datacenterId",
        1: "thumbVersion",
        2: "volumeId",
        3: "localId",
    },
    "TelegramMediaResource_LocalFileMediaResource": {0: "fileId", 2: "isSecretRelated"},
    "TelegramPeerAccessHash_GenericPublic": {0: "accessHash"},
    "TelegramPeerAccessHash_Personal": {0: "accessHash"},
    "TelegramUser": {
        1: "accessHash",
        2: "firstName",
        3: "lastName",
        7: "botInfo",
        8: "restrictionInfo",
        10: "emojiStatus",
        12: "storiesHidden",
        13: "nameColor",
        14: "backgroundEmojiId",
        15: "profileColor",
        16: "profileBackgroundEmojiId",
        17: "subscriberCount",
        18: "verificationIconFileId",
        19: "collectibleColor",
        20: "linkedCommunityId",
    },
    "VideoRepresentation": {3: "startTimestamp"},
    "WebpageReference": {0: "webpageId"},
}

_TYPE = re.compile(r"\s*(?:table|struct)\s+(\w+)\s*\{")
_FIELD = re.compile(r"\s*([a-z][a-zA-Z0-9]*)\s*:[^;/]*?\(\s*id\s*:\s*(\d+)\b")


def swift_schema(source: str) -> str:
    fields = {}
    lines = source.splitlines(keepends=True)
    for index, line in enumerate(lines):
        declaration = _TYPE.match(line)
        if declaration:
            fields = _FIELDS.get(declaration[1], {})
        if "}" in line:
            fields = {}
        field = _FIELD.match(line)
        if field and fields.get(int(field[2])) == field[1]:
            name = re.sub(r"[A-Z]", lambda m: "_" + m[0].lower(), field[1])
            lines[index] = line[:field.start(1)] + name + line[field.end(1):]
    return "".join(lines)


def generate(flatc: str, output: Path, models: list[Path]) -> None:
    compiler = Path(flatc).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="swift-fbs-", dir=output) as folder:
        staged = []
        for model in models:
            destination = Path(folder) / model.name
            if destination.exists():
                raise ValueError(f"duplicate schema filename: {model.name}")
            destination.write_text(swift_schema(model.read_text(encoding="utf-8")), encoding="utf-8")
            staged.append(str(destination))
        subprocess.run(
            [str(compiler), "--warnings-as-errors", "--require-explicit-ids", "--swift", "-o", str(output), *staged],
            check=True,
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("flatc")
    parser.add_argument("output", type=Path)
    parser.add_argument("models", type=Path, nargs="+")
    args = parser.parse_args()
    generate(args.flatc, args.output, args.models)
