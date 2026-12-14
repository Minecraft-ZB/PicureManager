import Foundation
import PictureManagerCore
import XCTest

final class ModelsSmokeTests: XCTestCase {
    func testItemRefStrictIsolationBetweenItemIdAndId() throws {
        let encoder = JSONEncoder()

        let byItemId = ItemRefByItemId(libraryId: "lib_abc123", itemId: "deadbeef01234567")
        let itemIdData = try encoder.encode(byItemId)
        let itemIdDict = try XCTUnwrap(JSONSerialization.jsonObject(with: itemIdData) as? [String: String])
        XCTAssertEqual(itemIdDict["library_id"], "lib_abc123")
        XCTAssertEqual(itemIdDict["item_id"], "deadbeef01234567")
        XCTAssertNil(itemIdDict["id"], "ItemRefByItemId must NOT serialize 'id'")

        let byId = ItemRefById(libraryId: "lib_abc123", id: "deadbeef01234567")
        let idData = try encoder.encode(byId)
        let idDict = try XCTUnwrap(JSONSerialization.jsonObject(with: idData) as? [String: String])
        XCTAssertEqual(idDict["library_id"], "lib_abc123")
        XCTAssertEqual(idDict["id"], "deadbeef01234567")
        XCTAssertNil(idDict["item_id"], "ItemRefById must NOT serialize 'item_id'")
    }

    func testPictureItemDisplayTitleAndFormatters() throws {
        let privateItem = PictureItem(
            id: "0123456789abcdef",
            isPrivate: true,
            folder: "",
            cap: "2026-05-01"
        )
        XCTAssertEqual(privateItem.displayTitle(), "[私密] 家庭 2026-05-01")

        let carItem = PictureItem(
            id: "0123456789abcdef",
            brand: "奔驰",
            model: "大G",
            kit: "未知",
            sizeBytes: 2_621_440,
            durationMs: 65_000,
            origName: "IMG_001.jpg"
        )
        XCTAssertEqual(carItem.displayTitle(), "奔驰 · 大G")
        XCTAssertEqual(carItem.formatDuration(), "1:05")
        XCTAssertEqual(carItem.formatSize(), "2.5MB")

        let fallbackOrigName = PictureItem(id: "1", folder: "相册", brand: "未知", origName: "sample.png")
        XCTAssertEqual(fallbackOrigName.displayTitle(), "sample.png")

        let fallbackFolder = PictureItem(id: "2", folder: "改装案例")
        XCTAssertEqual(fallbackFolder.displayTitle(), "改装案例")

        let fallbackDefault = PictureItem(id: "3")
        XCTAssertEqual(fallbackDefault.displayTitle(), "图库文件")
    }

    func testPictureItemDecodingDefaultsAndOriginalUrlFallback() throws {
        let json = """
        {
          "id": "abcdef0123456789",
          "preview_url": "/media/lib/lib_1/previews/abcdef0123456789.jpg",
          "w": 1920,
          "h": 1080,
          "starred": true
        }
        """
        let decoded = try JSONDecoder().decode(PictureItem.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.id, "abcdef0123456789")
        XCTAssertEqual(decoded.width, 1920)
        XCTAssertEqual(decoded.height, 1080)
        XCTAssertEqual(decoded.originalUrl, "/media/lib/lib_1/previews/abcdef0123456789.jpg")
        XCTAssertEqual(decoded.ext, "jpg")
        XCTAssertEqual(decoded.mime, "image/jpeg")
        XCTAssertEqual(decoded.mediaKind, "image")
        XCTAssertTrue(decoded.hotPresent)
        XCTAssertTrue(decoded.starred)
        XCTAssertEqual(decoded.coldStatus, "hot_only")
    }

    func testSortModeFilterModeAndQuickChips() {
        XCTAssertEqual(SortMode.allCases.count, 6)
        XCTAssertEqual(SortMode.latest.queryValue(hasQuery: true), "")
        XCTAssertEqual(SortMode.latest.queryValue(hasQuery: false), "latest")
        XCTAssertEqual(SortMode.frequent.queryValue(hasQuery: true), "frequent")

        XCTAssertEqual(FilterMode.allCases.count, 5)
        XCTAssertNil(FilterMode.all.queryValue)
        XCTAssertEqual(FilterMode.untagged.queryValue, "untagged")

        XCTAssertEqual(QuickChips.defaults.count, 21)
        XCTAssertEqual(QuickChips.defaults.first, "大G")
        XCTAssertEqual(QuickChips.defaults.last, "坦克700")

        let added = QuickChips.toggleChip("前杠", in: "大G")
        XCTAssertEqual(added, "大G 前杠")
        XCTAssertTrue(QuickChips.containsChip("前杠", in: added))
        let removed = QuickChips.toggleChip("前杠", in: added)
        XCTAssertEqual(removed, "大G")
    }

    func testAISearchModelsAndPresets() throws {
        XCTAssertEqual(AISearchPreset.defaults.count, 5)
        XCTAssertEqual(AISearchPreset.defaults[0].label, "DeepSeek")
        XCTAssertEqual(AISearchPreset.defaults[4].label, "OpenRouter")

        let legacy = AISearchProfile(
            id: AISearchProfile.builtinGeminiWebId,
            name: AISearchProfile.legacyBuiltinGeminiName,
            provider: .geminiWeb
        )
        XCTAssertEqual(legacy.migratedIfNeeded().name, AISearchProfile.defaultBuiltinGeminiName)

        let custom = AISearchProfile(
            id: "aip_1",
            name: "DeepSeek-V3",
            provider: .openAIAPI,
            apiUrl: "https://api.deepseek.com/v1",
            apiKey: "sk-1234567890abcd",
            model: "deepseek-chat"
        )
        XCTAssertEqual(custom.subtitle(), "api.deepseek.com · deepseek-chat · sk-****abcd")
        XCTAssertEqual(custom.redactedForNonSecretStorage().apiKey, "")
    }

    func testImageHostModelsAndShareLinkFormatting() throws {
        XCTAssertEqual(ImageHostProviderType.allCases.count, 9)
        XCTAssertEqual(ImageHostProviderType.fromId("S3"), .s3)
        XCTAssertFalse(ImageHostProviderType.imgbb.supportsDirectAPIDelete)
        XCTAssertFalse(ImageHostProviderType.chevereto.supportsDirectAPIDelete)
        XCTAssertTrue(ImageHostProviderType.s3.supportsDirectAPIDelete)

        let camelJson = """
        {
          "id": "ihp_1",
          "name": "My S3",
          "type": "s3",
          "endpoint": "https://s3.example.com",
          "accessKey": "AKIA1234567890",
          "bucketOrRepo": "pics",
          "pathStyle": false
        }
        """
        let profile = try JSONDecoder().decode(ImageHostProfile.self, from: Data(camelJson.utf8))
        XCTAssertEqual(profile.type, .s3)
        XCTAssertEqual(profile.accessKey, "AKIA1234567890")
        XCTAssertEqual(profile.bucketOrRepo, "pics")
        XCTAssertFalse(profile.pathStyle)

        let links = ShareLinkFormat.formatAll(
            url: "https://cdn.example.com/a.jpg?x=1&y=2",
            title: "[大G] 前杠 \"碳纤维\" <kit>"
        )
        XCTAssertEqual(links.markdown, "![大G 前杠 \"碳纤维\" <kit>](https://cdn.example.com/a.jpg?x=1&y=2)")
        XCTAssertEqual(
            links.html,
            "<img src=\"https://cdn.example.com/a.jpg?x=1&amp;y=2\" alt=\"[大G] 前杠 &quot;碳纤维&quot; &lt;kit&gt;\" />"
        )
        XCTAssertEqual(links.bbcode, "[img]https://cdn.example.com/a.jpg?x=1&y=2[/img]")
    }

    func testPreferencesDefaultsAndInMemoryKeychainStore() async throws {
        let prefs = AppPreferencesSnapshot.default
        XCTAssertFalse(prefs.isConfigured)
        XCTAssertEqual(prefs.galleryGridCols, 3)
        XCTAssertTrue(prefs.syncWhitelistFolders.isEmpty)
        XCTAssertFalse(prefs.autoSyncEnabled)
        XCTAssertTrue(prefs.wifiOnlySync)
        XCTAssertEqual(prefs.syncImageFormats.count, 6)
        XCTAssertEqual(prefs.syncVideoFormats.count, 4)
        XCTAssertEqual(prefs.autoClearSearchSeconds, 10)
        XCTAssertEqual(prefs.activeAIProfileId, AISearchProfile.builtinGeminiWebId)
        XCTAssertEqual(prefs.lastDownloadAlbum, "QuBaoBao")
        XCTAssertEqual(AutoClearTimeoutPreset.allCases.count, 6)

        let configured = AppPreferencesSnapshot(serverUrl: "http://127.0.0.1:8080/", apiToken: "12345678")
        XCTAssertEqual(configured.serverUrl, "http://127.0.0.1:8080")
        XCTAssertTrue(configured.isConfigured)

        let keychain = InMemoryKeychainStore()
        try await keychain.writeString("secret-token-value", account: KeychainAccountKey.apiToken)
        let readBack = try await keychain.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(readBack, "secret-token-value")
        try await keychain.delete(account: KeychainAccountKey.apiToken)
        let deleted = try await keychain.readString(account: KeychainAccountKey.apiToken)
        XCTAssertNil(deleted)
    }

    func testChunkAndSyncModelsDecoding() throws {
        let initJson = """
        {
          "ok": true,
          "resumed": true,
          "session_id": "up_0123456789abcdef0123",
          "chunk_size": 16777216,
          "total_chunks": 3,
          "received_chunks": [0, 1],
          "total_bytes": 40000000
        }
        """
        let resp = try JSONDecoder().decode(ChunkInitResponse.self, from: Data(initJson.utf8))
        XCTAssertTrue(resp.ok)
        XCTAssertTrue(resp.resumed)
        XCTAssertFalse(resp.instantDedup)
        XCTAssertEqual(resp.receivedChunks, [0, 1])

        let entry = LocalMediaEntry(
            assetIdentifier: "ASSET-UUID/L0/001",
            folder: "Camera",
            filename: "IMG_0001.HEIC",
            mimeType: "image/heic",
            sizeBytes: 1_234_567,
            dateModifiedSec: 1_700_000_000
        )
        XCTAssertEqual(
            entry.scopedCacheKey(targetLibraryIds: ["lib_b", "lib_a"]),
            "lib_a,lib_b|ASSET-UUID/L0/001|1234567|1700000000"
        )
        XCTAssertTrue(MediaFormatSets.isExcludedFolderName("QuBaoBaoSend"))
        XCTAssertTrue(MediaFormatSets.isExcludedFolderName(".QuBaoBaoHidden"))
        XCTAssertFalse(MediaFormatSets.isExcludedFolderName("相机"))
    }
}
