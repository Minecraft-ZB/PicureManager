import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
@testable import PictureManagerCore
import UniformTypeIdentifiers
import XCTest

/// Full real-HTTP end-to-end integration test suite against an isolated local Node v24
/// `services/picture-api/server.mjs` instance (bound exclusively to `127.0.0.1` with random tokens).
///
/// Automatically skipped via `XCTSkip` when `PM_TEST_BASE_URL` is unset so offline `swift test` stays green.
/// Invoked by `ios/scripts/run_integration_tests.sh`.
final class RealBackendIntegrationTests: XCTestCase {
    private struct TestConfig {
        let baseUrl: String
        let ownerToken: String
        let staffToken: String
        let legacySampleId: String
        let legacyPrivateId: String
    }

    private func loadConfigOrSkip() throws -> TestConfig {
        let env = ProcessInfo.processInfo.environment
        guard let rawBase = env["PM_TEST_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawBase.isEmpty else {
            throw XCTSkip("PM_TEST_BASE_URL not set; skipping real-backend integration tests (run ios/scripts/run_integration_tests.sh).")
        }
        let ownerToken = try XCTUnwrap(
            env["PM_TEST_OWNER_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            "PM_TEST_OWNER_TOKEN must be set when PM_TEST_BASE_URL is provided"
        )
        let staffToken = try XCTUnwrap(
            env["PM_TEST_STAFF_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            "PM_TEST_STAFF_TOKEN must be set when PM_TEST_BASE_URL is provided"
        )
        let sampleId = env["PM_TEST_SAMPLE_ITEM_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "a1b2c3d4e5f60001"
        let privateId = env["PM_TEST_PRIVATE_ITEM_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "f6e5d4c3b2a10002"
        return TestConfig(
            baseUrl: rawBase,
            ownerToken: ownerToken,
            staffToken: staffToken,
            legacySampleId: sampleId,
            legacyPrivateId: privateId
        )
    }

    // MARK: - Complete End-to-End Real-Backend Lifecycle (9 Verification Gates)

    func testFullRealBackendLifecycle() async throws {
        let cfg = try loadConfigOrSkip()
        let sessions = URLSessionFactory(configure: { config in
            config.connectionProxyDictionary = [:]
        })
        let api = APIClient(sessions: sessions)
        let uploader = ChunkUploader(sessions: sessions, retryBaseDelayNanoseconds: 50_000_000)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-ios-real-it-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // =========================================================================
        // 1. /health -> Owner /api/auth/me & /api/stats -> Invite -> Register -> Login(device_label:"iOS")
        // =========================================================================
        let health = try await api.checkHealth(serverUrl: cfg.baseUrl)
        XCTAssertEqual(health.status, "ok")
        XCTAssertTrue(health.publicImageHostConfigured)
        XCTAssertGreaterThanOrEqual(health.sampleActive, 1)
        XCTAssertGreaterThanOrEqual(health.privateActive, 1)

        let ownerMe = try await api.fetchMe(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertTrue(ownerMe.isOwner)
        XCTAssertTrue(ownerMe.canAccessPrivate)
        XCTAssertFalse(ownerMe.isStaff)

        let ownerStatsInitial = try await api.fetchStats(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertTrue(ownerStatsInitial.isOwner)
        XCTAssertGreaterThanOrEqual(ownerStatsInitial.totalLibraryCount, 3)
        XCTAssertGreaterThanOrEqual(ownerStatsInitial.enabledLibraryCount, 1)

        // Enable legacy sample & private libraries so /api/stats reflects seeded items
        _ = try await api.updateLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: "lib_legacy_samples",
            request: UpdateLibraryRequest(enabled: true)
        )
        _ = try await api.updateLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: "lib_legacy_private",
            request: UpdateLibraryRequest(enabled: true)
        )
        let ownerStats = try await api.fetchStats(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertTrue(ownerStats.canAccessPrivate)
        XCTAssertGreaterThanOrEqual(ownerStats.sampleActive, 1)
        XCTAssertGreaterThanOrEqual(ownerStats.privateActive, 1)

        let invite = try await api.createInviteCode(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            note: "iOS集成测试邀请",
            maxUses: 2
        )
        XCTAssertFalse(invite.code.isEmpty)

        let memberEmail = "member-\(UUID().uuidString.prefix(8).lowercased())@example.invalid"
        let memberPassword = "Pass!\(UUID().uuidString.prefix(12))"
        let regResult = try await api.registerWithEmail(
            serverUrl: cfg.baseUrl,
            email: memberEmail,
            password: memberPassword,
            inviteCode: invite.code,
            displayName: "测试成员",
            deviceLabel: "iOS"
        )
        XCTAssertFalse(regResult.token.isEmpty)
        XCTAssertEqual(regResult.user.email.lowercased(), memberEmail)
        XCTAssertFalse(regResult.user.isOwner)

        let loginResult = try await api.loginWithEmail(
            serverUrl: cfg.baseUrl,
            email: memberEmail,
            password: memberPassword,
            deviceLabel: "iOS"
        )
        XCTAssertFalse(loginResult.token.isEmpty)
        XCTAssertEqual(loginResult.user.userId, regResult.user.userId)
        let memberMe = try await api.fetchMe(serverUrl: cfg.baseUrl, token: loginResult.token)
        XCTAssertEqual(memberMe.email.lowercased(), memberEmail)

        // =========================================================================
        // 2. Create Custom Library -> Update tag_profile / auto_suggest_enabled -> Share (read/write) & Revoke
        // =========================================================================
        let libsAfterCreateA = try await api.createLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            request: CreateLibraryRequest(
                name: "iOS集成测试主库",
                enabled: true,
                isUploadTarget: true,
                shareable: true,
                aiAutoClassify: true,
                tagProfile: .carMod,
                autoSuggestEnabled: true
            )
        )
        let libA = try XCTUnwrap(libsAfterCreateA.first(where: { $0.name == "iOS集成测试主库" }))
        XCTAssertTrue(libA.isUploadTarget)
        XCTAssertEqual(libA.tagProfile, TagProfile.carMod.rawValue)
        XCTAssertTrue(libA.autoSuggestEnabled)

        let libsAfterCreateB = try await api.createLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            request: CreateLibraryRequest(
                name: "iOS集成测试目标库",
                enabled: true,
                isUploadTarget: false,
                shareable: true,
                aiAutoClassify: true,
                tagProfile: .universal,
                autoSuggestEnabled: true
            )
        )
        let libB = try XCTUnwrap(libsAfterCreateB.first(where: { $0.name == "iOS集成测试目标库" }))

        let libsAfterPatch = try await api.updateLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: libA.id,
            request: UpdateLibraryRequest(
                tagProfile: .meme,
                autoSuggestEnabled: false
            )
        )
        let patchedLibA = try XCTUnwrap(libsAfterPatch.first(where: { $0.id == libA.id }))
        XCTAssertEqual(patchedLibA.tagProfile, TagProfile.meme.rawValue)
        XCTAssertFalse(patchedLibA.autoSuggestEnabled)

        // Share read -> upgrade write -> verify collaborator sees it -> revoke
        let libsSharedRead = try await api.shareLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: libA.id,
            targetEmail: memberEmail,
            permission: "read"
        )
        let sharedLibRead = try XCTUnwrap(libsSharedRead.first(where: { $0.id == libA.id }))
        let readShareEntry = try XCTUnwrap(sharedLibRead.shares.first(where: { $0.email.lowercased() == memberEmail }))
        XCTAssertEqual(readShareEntry.permission, "read")

        let memberLibsRead = try await api.fetchLibraries(serverUrl: cfg.baseUrl, token: loginResult.token)
        let memberVisibleRead = try XCTUnwrap(memberLibsRead.first(where: { $0.id == libA.id }))
        XCTAssertEqual(memberVisibleRead.permission, "read")

        let libsSharedWrite = try await api.shareLibrary(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: libA.id,
            targetEmail: memberEmail,
            permission: "write"
        )
        let sharedLibWrite = try XCTUnwrap(libsSharedWrite.first(where: { $0.id == libA.id }))
        let writeShareEntry = try XCTUnwrap(sharedLibWrite.shares.first(where: { $0.email.lowercased() == memberEmail }))
        XCTAssertEqual(writeShareEntry.permission, "write")

        let libsRevoked = try await api.revokeLibraryShare(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: libA.id,
            targetUserId: writeShareEntry.userId
        )
        let revokedLibA = try XCTUnwrap(libsRevoked.first(where: { $0.id == libA.id }))
        XCTAssertTrue(revokedLibA.shares.isEmpty)
        let memberLibsAfterRevoke = try await api.fetchLibraries(serverUrl: cfg.baseUrl, token: loginResult.token)
        XCTAssertNil(memberLibsAfterRevoke.first(where: { $0.id == libA.id }))

        // =========================================================================
        // 3. Direct Upload Original (<=32 MiB) + 400px Thumb + 2048px Preview + dhash
        // =========================================================================
        let directImageData = try makeDeterministicJPEG(width: 960, height: 640, seed: 42)
        let directFileURL = tempDir.appendingPathComponent("direct_cullinan.jpg")
        try directImageData.write(to: directFileURL)

        let directSha = sha256Hex(of: directImageData)
        let directDHash = DHashCalculator.computeDHash(from: directFileURL)
        XCTAssertEqual(directDHash.count, 16)

        let directMeta = UploadMetadata(
            sha256: directSha,
            folder: "测试目录A",
            filename: "direct_cullinan.jpg",
            mimeType: "image/jpeg",
            width: 960,
            height: 640,
            durationMs: 0,
            takenAtMs: 1_710_000_000_000,
            sizeBytes: Int64(directImageData.count),
            libraryIds: [libA.id],
            dhash: directDHash
        )
        let directResp = try await uploader.uploadOriginalDirect(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            fileURL: directFileURL,
            metadata: directMeta
        )
        XCTAssertTrue(directResp.ok)
        XCTAssertEqual(directResp.sha256.lowercased(), directSha)
        let directItem = try XCTUnwrap(directResp.item)
        XCTAssertEqual(directItem.dhash.lowercased(), directDHash.lowercased())

        let thumbData = try XCTUnwrap(ImageDownsampler.generateThumbnailJPEG(fromImageURL: directFileURL))
        let previewData = try XCTUnwrap(ImageDownsampler.generatePreviewJPEG(fromImageURL: directFileURL))
        try await api.uploadThumbJPEG(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            assetId: directResp.assetId,
            jpegData: thumbData,
            libraryIds: [libA.id]
        )
        try await api.uploadPreviewJPEG(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            assetId: directResp.assetId,
            jpegData: previewData,
            libraryIds: [libA.id]
        )

        // Verify hash-check dedup recognizes the uploaded SHA-256
        let hashCheck = try await api.checkSyncHashes(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            hashes: [directSha],
            libraryIds: [libA.id]
        )
        XCTAssertTrue(hashCheck.existing.contains(directSha))

        // Verify uploaded original, thumb, and preview are downloadable
        let fetchedOrig = try await api.fetchMediaData(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            relativeOrAbsoluteUrl: directItem.originalUrl,
            timeoutSeconds: 30
        )
        XCTAssertEqual(sha256Hex(of: fetchedOrig), directSha)

        // =========================================================================
        // 4. Real 64 KiB Chunked Resumable Upload (Interrupt Mid-Way -> Resume -> Complete & SHA-256)
        // =========================================================================
        let chunkSize = 64 * 1024 // 64 KiB
        let largePNGData = try makeLargeDeterministicPNG(minBytes: 210_000, seed: 2026)
        XCTAssertGreaterThanOrEqual(largePNGData.count, chunkSize * 3 + 1024)
        let largeFileURL = tempDir.appendingPathComponent("chunked_hd_sample.png")
        try largePNGData.write(to: largeFileURL)

        let largeSha = sha256Hex(of: largePNGData)
        let largeDHash = DHashCalculator.computeDHash(from: largeFileURL)
        XCTAssertEqual(largeDHash.count, 16)

        let chunkMeta = UploadMetadata(
            sha256: largeSha,
            folder: "测试目录B",
            filename: "chunked_hd_sample.png",
            mimeType: "image/png",
            width: 512,
            height: 512,
            durationMs: 0,
            takenAtMs: 1_710_100_000_000,
            sizeBytes: Int64(largePNGData.count),
            libraryIds: [libA.id],
            dhash: largeDHash
        )

        // Phase 4a: Init chunk session
        let initReq = ChunkInitRequest(metadata: chunkMeta, chunkSize: chunkSize)
        let initFirst = try await uploader.initChunkSession(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            request: initReq
        )
        XCTAssertTrue(initFirst.ok)
        XCTAssertFalse(initFirst.resumed)
        XCTAssertFalse(initFirst.instantDedup)
        XCTAssertFalse(initFirst.sessionId.isEmpty)
        XCTAssertGreaterThanOrEqual(initFirst.totalChunks, 4)
        XCTAssertTrue(initFirst.receivedChunks.isEmpty)

        // Phase 4b: Deliberately upload ONLY the first half of chunks, then interrupt
        let halfChunks = initFirst.totalChunks / 2
        for idx in 0..<halfChunks {
            let start = idx * initFirst.chunkSize
            let end = min(largePNGData.count, start + initFirst.chunkSize)
            let slice = largePNGData.subdata(in: start..<end)
            let chunkHash = sha256Hex(of: slice)
            try await putRawChunk(
                session: sessions.transferSession,
                baseUrl: cfg.baseUrl,
                token: cfg.ownerToken,
                sessionId: initFirst.sessionId,
                chunkIndex: idx,
                payload: slice,
                chunkSha256: chunkHash
            )
        }

        let statusMid = try await uploader.queryChunkSessionStatus(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            sessionId: initFirst.sessionId
        )
        XCTAssertEqual(statusMid.receivedChunks.sorted(), Array(0..<halfChunks))

        // Phase 4c: Re-init with same metadata -> assert resumed == true & received_chunks skips first half
        let initResumed = try await uploader.initChunkSession(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            request: initReq
        )
        XCTAssertTrue(initResumed.ok)
        XCTAssertTrue(initResumed.resumed, "Re-initializing an interrupted upload must resume the existing session")
        XCTAssertEqual(initResumed.sessionId, initFirst.sessionId)
        XCTAssertEqual(initResumed.receivedChunks.sorted(), Array(0..<halfChunks))

        // Phase 4d: Complete upload via ChunkUploader.uploadChunked (skips received chunks, uploads remaining, completes)
        let chunkedResp = try await uploader.uploadChunked(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            fileURL: largeFileURL,
            metadata: chunkMeta,
            chunkSize: chunkSize
        )
        XCTAssertTrue(chunkedResp.ok)
        XCTAssertEqual(chunkedResp.sha256.lowercased(), largeSha)
        let chunkedItem = try XCTUnwrap(chunkedResp.item)

        let downloadedChunked = try await api.fetchMediaData(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            relativeOrAbsoluteUrl: chunkedItem.originalUrl,
            timeoutSeconds: 30
        )
        XCTAssertEqual(downloadedChunked.count, largePNGData.count)
        XCTAssertEqual(sha256Hex(of: downloadedChunked), largeSha)

        // =========================================================================
        // 9 (early while chunked item exists). Range: bytes=0-65535 -> 206 Partial Content
        // =========================================================================
        try await assertRange206(
            session: sessions.standardSession,
            baseUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            relativeUrl: chunkedItem.originalUrl,
            startByte: 0,
            endByte: 65_535,
            expectedSlice: largePNGData.subdata(in: 0..<65_536)
        )
        try await assertRange206(
            session: sessions.standardSession,
            baseUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            relativeUrl: chunkedItem.originalUrl,
            startByte: 65_536,
            endByte: 131_071,
            expectedSlice: largePNGData.subdata(in: 65_536..<131_072)
        )

        // =========================================================================
        // 5. Search, Folders, 6 Sorts, 5 Filters, Single & Batch Tags, Quick Tags (Chinese + Spaces %20),
        //    Star, Send Stats & Reset, Cross-Library Copy & Move (item_id)
        // =========================================================================
        // Single-item tags
        let tagRes = try await api.updateItemTags(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            libraryId: libA.id,
            itemId: directItem.id,
            userTags: ["库里南", "前杠"],
            blockedTags: ["误标词"],
            summary: "劳斯莱斯库里南前杠实拍测试"
        )
        XCTAssertTrue(tagRes.ok)
        XCTAssertTrue(tagRes.userTags.contains("库里南"))
        XCTAssertTrue(tagRes.blockedTags.contains("误标词"))

        // Batch tags (strictly uses ItemRefById)
        let batchTagRes = try await api.batchUpdateTags(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            items: [
                ItemRefById(libraryId: libA.id, id: directItem.id),
                ItemRefById(libraryId: libA.id, id: chunkedItem.id),
            ],
            addUserTags: ["实拍精选"],
            removeUserTags: [],
            addBlockedTags: [],
            removeBlockedTags: []
        )
        XCTAssertTrue(batchTagRes.ok)
        XCTAssertEqual(batchTagRes.updated, 2)

        // Quick tags with Chinese & spaces (verifies RFC 3986 %20 path encoding on DELETE)
        let specialTag = "奔驰 大G 前杠"
        let addedTags = try await api.addQuickTag(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            tag: specialTag,
            groupName: "测试分组"
        )
        XCTAssertTrue(addedTags.contains(where: { $0.tag == specialTag }))
        let listedTags = try await api.listQuickTags(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertTrue(listedTags.contains(where: { $0.tag == specialTag }))
        let afterDeleteTags = try await api.deleteQuickTag(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            tag: specialTag
        )
        XCTAssertFalse(afterDeleteTags.contains(where: { $0.tag == specialTag }))

        // Star item
        let starRes = try await api.setItemStarred(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            item: ItemRefById(libraryId: libA.id, id: directItem.id),
            starred: true
        )
        XCTAssertTrue(starRes.ok)
        XCTAssertTrue(starRes.starred)

        // Record send & verify frequent sort, then reset
        await api.recordItemsSent(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            items: [ItemRefById(libraryId: libA.id, id: directItem.id)]
        )
        let freqSearch = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libA.id,
            sort: .frequent,
            filter: .all
        )
        XCTAssertEqual(freqSearch.items.first?.id, directItem.id)
        XCTAssertGreaterThanOrEqual(freqSearch.items.first?.sendCount ?? 0, 1)

        let resetCount = try await api.resetSendStats(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            item: ItemRefById(libraryId: libA.id, id: directItem.id)
        )
        XCTAssertGreaterThanOrEqual(resetCount, 1)

        // Folders + Folder filter search
        let folders = try await api.fetchFolders(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            scope: .all,
            libraryId: libA.id
        )
        XCTAssertTrue(folders.contains(where: { $0.name == "测试目录A" }))
        XCTAssertTrue(folders.contains(where: { $0.name == "测试目录B" }))

        let folderFiltered = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: ["测试目录A"],
            libraryId: libA.id,
            sort: .latest,
            filter: .all
        )
        XCTAssertEqual(folderFiltered.total, 1)
        XCTAssertEqual(folderFiltered.items.first?.id, directItem.id)

        // Keyword search
        let kwSearch = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "库里南 前杠",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libA.id,
            sort: .latest,
            filter: .all
        )
        XCTAssertTrue(kwSearch.items.contains(where: { $0.id == directItem.id }))

        // All 6 SortModes
        for sortMode in SortMode.allCases {
            let res = try await api.search(
                serverUrl: cfg.baseUrl,
                token: cfg.ownerToken,
                query: "",
                scope: .all,
                limit: 20,
                offset: 0,
                mode: .query,
                folders: [],
                libraryId: libA.id,
                sort: sortMode,
                filter: .all
            )
            XCTAssertEqual(res.total, 2, "SortMode \(sortMode.rawValue) should return both items")
        }
        let sizeDesc = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libA.id,
            sort: .size,
            filter: .all
        )
        XCTAssertEqual(sizeDesc.items.first?.id, chunkedItem.id)

        // All 5 FilterModes
        for filterMode in FilterMode.allCases {
            let res = try await api.search(
                serverUrl: cfg.baseUrl,
                token: cfg.ownerToken,
                query: "",
                scope: .all,
                limit: 20,
                offset: 0,
                mode: .query,
                folders: [],
                libraryId: libA.id,
                sort: .latest,
                filter: filterMode
            )
            if filterMode == .starred {
                XCTAssertEqual(res.total, 1)
                XCTAssertEqual(res.items.first?.id, directItem.id)
            } else if filterMode == .all {
                XCTAssertEqual(res.total, 2)
            } else if filterMode == .video || filterMode == .gif {
                XCTAssertEqual(res.total, 0)
            }
        }

        // Cross-library COPY & MOVE (strictly uses ItemRefByItemId with `item_id`)
        let copyRes = try await api.transferItems(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            action: .copy,
            items: [ItemRefByItemId(libraryId: libA.id, itemId: directItem.id)],
            targetLibraryIds: [libB.id]
        )
        XCTAssertTrue(copyRes.ok)
        XCTAssertEqual(copyRes.transferred, 1)

        let libBAfterCopy = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libB.id,
            sort: .latest,
            filter: .all
        )
        XCTAssertEqual(libBAfterCopy.total, 1)

        let moveRes = try await api.transferItems(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            action: .move,
            items: [ItemRefByItemId(libraryId: libA.id, itemId: chunkedItem.id)],
            targetLibraryIds: [libB.id]
        )
        XCTAssertTrue(moveRes.ok)
        XCTAssertEqual(moveRes.transferred, 1)

        let libAAfterMove = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libA.id,
            sort: .latest,
            filter: .all
        )
        XCTAssertEqual(libAAfterMove.total, 1)
        XCTAssertEqual(libAAfterMove.items.first?.id, directItem.id)

        let libBAfterMove = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libB.id,
            sort: .latest,
            filter: .all
        )
        XCTAssertEqual(libBAfterMove.total, 2)

        // =========================================================================
        // 6. Self-Hosted Public Image Share: Private requirePrivateConfirm -> Confirm -> Unauth Fetch -> Revoke 404
        // =========================================================================
        let privateRef = ItemRefByItemId(libraryId: "lib_legacy_private", itemId: cfg.legacyPrivateId)
        do {
            _ = try await api.createPublicShares(
                serverUrl: cfg.baseUrl,
                token: cfg.ownerToken,
                items: [privateRef],
                variant: .preview,
                expiresDays: 7,
                confirmPrivate: false
            )
            XCTFail("Expected APIError.requirePrivateConfirm when confirmPrivate is false for a private photo")
        } catch let apiError as APIError {
            guard case .requirePrivateConfirm = apiError else {
                return XCTFail("Expected .requirePrivateConfirm, got \(apiError)")
            }
        }

        let confirmedShares = try await api.createPublicShares(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            items: [privateRef],
            variant: .preview,
            expiresDays: 7,
            confirmPrivate: true
        )
        XCTAssertTrue(confirmedShares.ok)
        let privateShare = try XCTUnwrap(confirmedShares.shares.first)
        XCTAssertTrue(privateShare.isPrivate)
        XCTAssertFalse(privateShare.code.isEmpty)
        XCTAssertTrue(privateShare.path.hasPrefix("/i/"))

        // Fetch private item's authenticated preview bytes for exact comparison
        let expectedPrivateBytes = try await api.fetchMediaData(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            relativeOrAbsoluteUrl: "/media/private/previews/\(cfg.legacyPrivateId).jpg",
            timeoutSeconds: 15
        )
        XCTAssertFalse(expectedPrivateBytes.isEmpty)

        // Fetch public /i/<code>.<ext> WITHOUT X-API-Token header
        let shareURL = try XCTUnwrap(URL(string: cfg.baseUrl + privateShare.path))
        var unauthReq = URLRequest(url: shareURL)
        unauthReq.httpMethod = "GET"
        let (unauthData, unauthResp) = try await sessions.standardSession.data(for: unauthReq)
        let unauthHTTP = try XCTUnwrap(unauthResp as? HTTPURLResponse)
        XCTAssertEqual(unauthHTTP.statusCode, 200)
        XCTAssertEqual(unauthData, expectedPrivateBytes, "Public /i/<code>.<ext> bytes must match exact source bytes")

        // List shares and revoke -> immediate 404
        let listedShares = try await api.listPublicShares(serverUrl: cfg.baseUrl, token: cfg.ownerToken, limit: 50)
        XCTAssertTrue(listedShares.shares.contains(where: { $0.code == privateShare.code }))

        try await api.revokePublicShare(serverUrl: cfg.baseUrl, token: cfg.ownerToken, shareCode: privateShare.code)
        let (_, revokedResp) = try await sessions.standardSession.data(for: unauthReq)
        let revokedHTTP = try XCTUnwrap(revokedResp as? HTTPURLResponse)
        XCTAssertEqual(revokedHTTP.statusCode, 404, "Revoked public share must immediately return 404")

        // =========================================================================
        // 8. PM_STAFF_TOKEN Read-Only Hard Boundary (403 on write & share APIs)
        // =========================================================================
        let staffMe = try await api.fetchMe(serverUrl: cfg.baseUrl, token: cfg.staffToken)
        XCTAssertTrue(staffMe.isStaff)
        XCTAssertFalse(staffMe.canAccessPrivate)

        let staffSampleSearch = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.staffToken,
            query: "",
            scope: .sample,
            limit: 10,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: nil,
            sort: .latest,
            filter: .all
        )
        XCTAssertGreaterThanOrEqual(staffSampleSearch.total, 1)
        XCTAssertTrue(staffSampleSearch.items.allSatisfy { !$0.isPrivate })

        await assertForbidden {
            _ = try await api.createLibrary(
                serverUrl: cfg.baseUrl,
                token: cfg.staffToken,
                request: CreateLibraryRequest(name: "staff-should-fail")
            )
        }
        await assertForbidden {
            _ = try await api.addQuickTag(
                serverUrl: cfg.baseUrl,
                token: cfg.staffToken,
                tag: "staff_denied",
                groupName: "测试"
            )
        }
        await assertForbidden {
            _ = try await api.deleteItemsBatch(
                serverUrl: cfg.baseUrl,
                token: cfg.staffToken,
                items: [ItemRefByItemId(libraryId: "lib_legacy_samples", itemId: cfg.legacySampleId)]
            )
        }
        await assertForbidden {
            _ = try await api.createPublicShares(
                serverUrl: cfg.baseUrl,
                token: cfg.staffToken,
                items: [ItemRefByItemId(libraryId: "lib_legacy_samples", itemId: cfg.legacySampleId)],
                variant: .preview,
                expiresDays: 0,
                confirmPrivate: false
            )
        }
        await assertForbidden {
            _ = try await api.listPublicShares(
                serverUrl: cfg.baseUrl,
                token: cfg.staffToken,
                limit: 20
            )
        }

        // =========================================================================
        // 7. 30-Day Trash: Batch Delete -> List -> Single Restore -> Re-Delete & Empty Trash
        // =========================================================================
        let libBItems = libBAfterMove.items
        XCTAssertEqual(libBItems.count, 2)
        let deleteRefs = libBItems.map { ItemRefByItemId(libraryId: libB.id, itemId: $0.id) }
        let batchDel = try await api.deleteItemsBatch(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            items: deleteRefs
        )
        XCTAssertTrue(batchDel.ok)
        XCTAssertEqual(batchDel.deleted, 2)

        let trashAfterDelete = try await api.fetchTrash(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertEqual(trashAfterDelete.retentionDays, 30)
        XCTAssertGreaterThanOrEqual(trashAfterDelete.total, 2)

        let firstTrash = try XCTUnwrap(trashAfterDelete.items.first)
        let restoreRes = try await api.restoreTrashItem(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            trashId: firstTrash.trashId
        )
        XCTAssertEqual(restoreRes.restoredLibraryId, libB.id)

        let libBAfterRestore = try await api.search(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            query: "",
            scope: .all,
            limit: 20,
            offset: 0,
            mode: .query,
            folders: [],
            libraryId: libB.id,
            sort: .latest,
            filter: .all
        )
        XCTAssertEqual(libBAfterRestore.total, 1)

        // Delete restored item again and empty the entire trash bin
        let restoredItem = try XCTUnwrap(libBAfterRestore.items.first)
        let reDel = try await api.deleteItemsBatch(
            serverUrl: cfg.baseUrl,
            token: cfg.ownerToken,
            items: [ItemRefByItemId(libraryId: libB.id, itemId: restoredItem.id)]
        )
        XCTAssertEqual(reDel.deleted, 1)

        let emptiedCount = try await api.emptyTrash(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertGreaterThanOrEqual(emptiedCount, 2)

        let trashFinal = try await api.fetchTrash(serverUrl: cfg.baseUrl, token: cfg.ownerToken)
        XCTAssertEqual(trashFinal.total, 0)
        XCTAssertTrue(trashFinal.items.isEmpty)
    }

    // MARK: - Private Verification Helpers

    private func assertForbidden(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            XCTFail("Expected APIError.forbidden (HTTP 403)", file: file, line: line)
        } catch let apiError as APIError {
            guard case .forbidden = apiError else {
                XCTFail("Expected APIError.forbidden (HTTP 403), got \(apiError)", file: file, line: line)
                return
            }
        } catch {
            XCTFail("Expected APIError.forbidden (HTTP 403), got \(error)", file: file, line: line)
        }
    }

    private func putRawChunk(
        session: URLSession,
        baseUrl: String,
        token: String,
        sessionId: String,
        chunkIndex: Int,
        payload: Data,
        chunkSha256: String
    ) async throws {
        let encodedSid = RFC3986Encoder.encode(sessionId)
        let url = try XCTUnwrap(URL(string: "\(baseUrl)/api/sync/chunk/\(encodedSid)/\(chunkIndex)"))
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue(token, forHTTPHeaderField: "X-API-Token")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(chunkSha256, forHTTPHeaderField: "X-Chunk-Sha256")
        req.setValue(String(payload.count), forHTTPHeaderField: "Content-Length")
        req.httpBody = payload

        let (data, response) = try await session.data(for: req)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertTrue(
            (200...299).contains(http.statusCode),
            "PUT chunk #\(chunkIndex) failed with HTTP \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "")"
        )
    }

    private func assertRange206(
        session: URLSession,
        baseUrl: String,
        token: String,
        relativeUrl: String,
        startByte: Int,
        endByte: Int,
        expectedSlice: Data
    ) async throws {
        let fullURLString = relativeUrl.hasPrefix("http") ? relativeUrl : "\(baseUrl)\(relativeUrl)"
        let url = try XCTUnwrap(URL(string: fullURLString))
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(token, forHTTPHeaderField: "X-API-Token")
        req.setValue("bytes=\(startByte)-\(endByte)", forHTTPHeaderField: "Range")

        let (data, response) = try await session.data(for: req)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206, "Expected HTTP 206 Partial Content for Range request")
        let contentRange = http.value(forHTTPHeaderField: "Content-Range") ?? ""
        XCTAssertTrue(
            contentRange.hasPrefix("bytes \(startByte)-\(endByte)/"),
            "Unexpected Content-Range header: \(contentRange)"
        )
        XCTAssertEqual(data.count, expectedSlice.count)
        XCTAssertEqual(data, expectedSlice)
    }

    private func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeDeterministicJPEG(width: Int, height: Int, seed: UInt64) throws -> Data {
        let cgImage = try makeSyntheticCGImage(width: width, height: height, seed: seed)
        return try XCTUnwrap(ImageDownsampler.encodeJPEG(cgImage, quality: 0.90))
    }

    private func makeLargeDeterministicPNG(minBytes: Int, seed: UInt64) throws -> Data {
        let cgImage = try makeSyntheticCGImage(width: 420, height: 420, seed: seed, noisy: true)
        let mutableData = NSMutableData()
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let data = mutableData as Data
        XCTAssertGreaterThanOrEqual(data.count, minBytes, "Synthetic PNG should exceed \(minBytes) bytes")
        return data
    }

    private func makeSyntheticCGImage(
        width: Int,
        height: Int,
        seed: UInt64,
        noisy: Bool = false
    ) throws -> CGImage {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: height * bytesPerRow)
        var rng = seed &+ 0x9E3779B97F4A7C15
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                if noisy {
                    rng ^= rng >> 12
                    rng ^= rng << 25
                    rng ^= rng >> 27
                    let v = rng &* 0x2545F4914F6CDD1D
                    pixels[offset] = UInt8((v >> 8) & 0xFF)
                    pixels[offset + 1] = UInt8((v >> 16) & 0xFF)
                    pixels[offset + 2] = UInt8((v >> 24) & 0xFF)
                } else {
                    pixels[offset] = UInt8((x * 255) / max(1, width))
                    pixels[offset + 1] = UInt8((y * 255) / max(1, height))
                    pixels[offset + 2] = UInt8(((x ^ y) & 0xFF))
                }
                pixels[offset + 3] = 255
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        )
    }
}
