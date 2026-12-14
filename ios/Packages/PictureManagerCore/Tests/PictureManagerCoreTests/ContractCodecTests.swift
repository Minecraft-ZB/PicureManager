import Foundation
import PictureManagerCore
import XCTest

final class ContractCodecTests: XCTestCase {
    private static let token = "tok_test_contract_12345678"

    // MARK: - RFC 3986 Encoder

    func testRFC3986EncoderUsesPercent20AndNeverPlus() {
        XCTAssertEqual(RFC3986Encoder.encode("hello world"), "hello%20world")
        XCTAssertFalse(RFC3986Encoder.encode("a b+c").contains("+"))
        XCTAssertEqual(RFC3986Encoder.encode("a b+c"), "a%20b%2Bc")

        let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        XCTAssertEqual(RFC3986Encoder.encode(unreserved), unreserved)

        // Chinese + space + reserved symbols
        let chinese = "大G 前杠/碳纤维?a=1&b=2#x"
        let encoded = RFC3986Encoder.encode(chinese)
        XCTAssertEqual(
            encoded,
            "%E5%A4%A7G%20%E5%89%8D%E6%9D%A0%2F%E7%A2%B3%E7%BA%A4%E7%BB%B4%3Fa%3D1%26b%3D2%23x"
        )
        XCTAssertEqual(encoded.removingPercentEncoding, chinese)

        XCTAssertEqual(
            RFC3986Encoder.encodePath("相册 1/IMG 001.jpg"),
            "%E7%9B%B8%E5%86%8C%201/IMG%20001.jpg"
        )
        XCTAssertEqual(
            RFC3986Encoder.encodeQuery([("q", "大G 前杠"), ("tag", "a+b")]),
            "q=%E5%A4%A7G%20%E5%89%8D%E6%9D%A0&tag=a%2Bb"
        )
    }

    // MARK: - URLSessionFactory (5 Sessions & Exact Timeouts)

    func testURLSessionFactoryPreconfiguredTimeoutsAndIsolation() {
        let factory = URLSessionFactory(protocolClasses: [ContractMockURLProtocol.self])

        XCTAssertEqual(factory.standardSession.configuration.timeoutIntervalForRequest, 30)
        XCTAssertEqual(factory.standardSession.configuration.timeoutIntervalForResource, 60)

        XCTAssertEqual(factory.aiSearchSession.configuration.timeoutIntervalForRequest, 110)
        XCTAssertEqual(factory.aiSearchSession.configuration.timeoutIntervalForResource, 120)

        XCTAssertEqual(factory.transferSession.configuration.timeoutIntervalForRequest, 180)
        XCTAssertEqual(factory.transferSession.configuration.timeoutIntervalForResource, 604_800)

        XCTAssertEqual(factory.streamSession.configuration.timeoutIntervalForRequest, 180)
        XCTAssertEqual(factory.streamSession.configuration.timeoutIntervalForResource, 604_800)

        XCTAssertEqual(factory.chunkCompleteSession.configuration.timeoutIntervalForRequest, 300)
        XCTAssertEqual(factory.chunkCompleteSession.configuration.timeoutIntervalForResource, 320)

        for session in [
            factory.standardSession,
            factory.aiSearchSession,
            factory.transferSession,
            factory.streamSession,
            factory.chunkCompleteSession,
        ] {
            XCTAssertFalse(session.configuration.httpShouldSetCookies)
            XCTAssertEqual(session.configuration.httpCookieAcceptPolicy, .never)
            XCTAssertNil(session.configuration.urlCache)
            let hasMock = session.configuration.protocolClasses?.contains { $0 == ContractMockURLProtocol.self } ?? false
            XCTAssertTrue(hasMock)
        }
    }

    // MARK: - Health, Auth, Stats & Invites

    func testHealthAuthStatsAndInvitesContracts() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            guard let url = request.url else {
                return (500, [:], Data())
            }
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/health"):
                return jsonResponse(200, """
                {
                  "status": "ok",
                  "version": "v3-stage1-storage",
                  "sample_active": 120,
                  "private_active": 15,
                  "max_upload_bytes": 12884901888,
                  "single_upload_max_bytes": 134217728,
                  "cold_bridge_configured": true,
                  "public_image_host_configured": true
                }
                """)
            case ("POST", "/api/auth/login"):
                return jsonResponse(200, """
                {
                  "ok": true,
                  "token": "pmu_test_session_0123456789abcdef",
                  "user": {
                    "user_id": "u_abcdef012345",
                    "email": "user@example.com",
                    "email_bound": true,
                    "display_name": "Tester",
                    "role": "user",
                    "is_owner": false,
                    "can_access_private": true
                  }
                }
                """)
            case ("POST", "/api/auth/register"):
                return jsonResponse(201, """
                {
                  "ok": true,
                  "token": "pmu_registered_0123456789abcdef",
                  "user": {
                    "user_id": "u_112233445566",
                    "email": "new@example.com",
                    "display_name": "NewUser",
                    "role": "user"
                  }
                }
                """)
            case ("POST", "/api/auth/bind-email"):
                return jsonResponse(200, """
                {
                  "ok": true,
                  "token": "pmu_bound_0123456789abcdef",
                  "user": {
                    "user_id": "owner",
                    "email": "owner@example.com",
                    "email_bound": true,
                    "is_owner": true,
                    "role": "admin"
                  }
                }
                """)
            case ("POST", "/api/auth/logout"):
                return (500, [:], Data("temporary error".utf8))
            case ("GET", "/api/auth/me"):
                return jsonResponse(200, """
                {
                  "user_id": "owner",
                  "email": "owner@example.com",
                  "email_bound": true,
                  "role": "admin",
                  "is_owner": true,
                  "can_access_private": true,
                  "upload_library_ids": ["lib_a1"],
                  "trash_count": 4
                }
                """)
            case ("GET", "/api/stats"):
                return jsonResponse(200, """
                {
                  "loaded_at": "2026-05-01T00:00:00Z",
                  "total_active": 88,
                  "sample_active": 80,
                  "private_active": 8,
                  "can_access_private": true,
                  "folder_count": 5,
                  "top_brands": [{"brand": "奔驰", "count": 42}]
                }
                """)
            case ("POST", "/api/admin/invites"):
                return jsonResponse(201, """
                {
                  "ok": true,
                  "invite": {
                    "code": "QBB-TEST-0001",
                    "created_by": "owner",
                    "note": "team",
                    "max_uses": 50,
                    "used_count": 0
                  }
                }
                """)
            default:
                return jsonResponse(404, #"{"ok":false,"error":"not found"}"#)
            }
        }
        defer { cleanup() }

        let health = try await client.checkHealth(serverUrl: "\(serverUrl)///")
        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(health.sampleActive, 120)
        XCTAssertTrue(health.coldBridgeConfigured)
        XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "X-API-Token"))

        let login = try await client.loginWithEmail(
            serverUrl: serverUrl,
            email: " user@example.com ",
            password: "pass-test-123",
            deviceLabel: "iOS"
        )
        XCTAssertEqual(login.token, "pmu_test_session_0123456789abcdef")
        XCTAssertEqual(login.user.email, "user@example.com")
        let loginBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(loginBody["email"] as? String, "user@example.com")
        XCTAssertEqual(loginBody["device_label"] as? String, "iOS")

        let registered = try await client.registerWithEmail(
            serverUrl: serverUrl,
            email: "new@example.com",
            password: "pass-test-456",
            inviteCode: "QBB-TEST-0001",
            displayName: "NewUser",
            deviceLabel: "iOS"
        )
        XCTAssertEqual(registered.token, "pmu_registered_0123456789abcdef")
        let regBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(regBody["invite_code"] as? String, "QBB-TEST-0001")
        XCTAssertEqual(regBody["display_name"] as? String, "NewUser")
        XCTAssertEqual(regBody["device_label"] as? String, "iOS")

        let bound = try await client.bindEmail(
            serverUrl: serverUrl,
            token: Self.token,
            email: "owner@example.com",
            password: "new-password-1",
            currentPassword: "old-password-1",
            displayName: "Owner"
        )
        XCTAssertEqual(bound.token, "pmu_bound_0123456789abcdef")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "X-API-Token"), Self.token)
        let bindBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(bindBody["current_password"] as? String, "old-password-1")

        // Logout silently ignores server errors
        await client.logout(serverUrl: serverUrl, token: Self.token)

        let me = try await client.fetchMe(serverUrl: serverUrl, token: Self.token)
        XCTAssertTrue(me.isOwner)
        XCTAssertEqual(me.trashCount, 4)

        let stats = try await client.fetchStats(serverUrl: serverUrl, token: Self.token)
        XCTAssertEqual(stats.totalActive, 88)
        XCTAssertEqual(stats.topBrands.first?.brand, "奔驰")

        let invite = try await client.createInviteCode(
            serverUrl: serverUrl,
            token: Self.token,
            note: "team",
            maxUses: 999
        )
        XCTAssertEqual(invite.code, "QBB-TEST-0001")
        let inviteBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(inviteBody["max_uses"] as? Int, 50)
    }

    // MARK: - Folders & Search (Query + Sort + Filter + RFC3986 Pitfalls)

    func testFoldersAndSearchQuerySortFilterPitfalls() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            guard let url = request.url else { return (500, [:], Data()) }
            if url.path == "/api/folders" {
                return jsonResponse(200, """
                {"folders":[{"name":"改装 案例","count":12,"has_private":false}]}
                """)
            }
            if url.path == "/api/search" {
                return jsonResponse(200, """
                {
                  "q": "大G 前杠",
                  "mode": "query",
                  "scope": "all",
                  "sort": "relevance",
                  "filter": "video",
                  "total": 1,
                  "offset": 0,
                  "limit": 60,
                  "latency_ms": 12,
                  "triggered": true,
                  "items": [{"id":"0123456789abcdef","library_id":"lib_1","media_kind":"video"}]
                }
                """)
            }
            return jsonResponse(404, #"{"error":"not found"}"#)
        }
        defer { cleanup() }

        let folders = try await client.fetchFolders(
            serverUrl: serverUrl,
            token: Self.token,
            scope: .all,
            libraryId: "lib_custom_1"
        )
        XCTAssertEqual(folders.count, 1)
        XCTAssertEqual(folders[0].name, "改装 案例")
        let folderQuery = recorder.lastRequest?.url?.query ?? ""
        XCTAssertTrue(folderQuery.contains("scope=all"))
        XCTAssertTrue(folderQuery.contains("library_id=lib_custom_1"))

        // Case 1: non-empty query + sort == .latest -> `sort` MUST be omitted to preserve relevance!
        _ = try await client.search(
            serverUrl: serverUrl,
            token: Self.token,
            query: "大G 前杠",
            scope: .all,
            limit: 60,
            offset: 0,
            mode: .query,
            folders: ["改装 案例", "热门+推荐"],
            libraryId: "lib_1",
            sort: .latest,
            filter: .all
        )
        let q1 = recorder.lastRequest?.url?.query ?? ""
        XCTAssertFalse(q1.contains("+"), "Query must use RFC3986 %20, never '+'")
        XCTAssertTrue(q1.contains("q=%E5%A4%A7G%20%E5%89%8D%E6%9D%A0"))
        XCTAssertTrue(q1.contains("folders=%E6%94%B9%E8%A3%85%20%E6%A1%88%E4%BE%8B%2C%E7%83%AD%E9%97%A8%2B%E6%8E%A8%E8%8D%90"))
        XCTAssertFalse(q1.contains("sort="), "sort must be omitted when query is non-empty and sort is .latest")
        XCTAssertFalse(q1.contains("filter="), "filter must be omitted when FilterMode is .all")

        // Case 2: empty query + sort == .latest -> `sort=latest` MUST be sent
        _ = try await client.search(
            serverUrl: serverUrl,
            token: Self.token,
            query: "   ",
            scope: .sample,
            limit: 60,
            offset: 60,
            mode: .query,
            folders: [],
            libraryId: nil,
            sort: .latest,
            filter: .video
        )
        let q2 = recorder.lastRequest?.url?.query ?? ""
        XCTAssertTrue(q2.contains("sort=latest"))
        XCTAssertTrue(q2.contains("filter=video"))
        XCTAssertTrue(q2.contains("offset=60"))

        // Case 3: non-empty query + explicit non-latest sort (`.sizeAsc`) -> `sort=size_asc` MUST be sent
        let resp3 = try await client.search(
            serverUrl: serverUrl,
            token: Self.token,
            query: "大G",
            scope: .privateOnly,
            limit: 30,
            offset: 0,
            mode: .sentence,
            folders: [],
            libraryId: nil,
            sort: .sizeAsc,
            filter: .untagged
        )
        let q3 = recorder.lastRequest?.url?.query ?? ""
        XCTAssertTrue(q3.contains("sort=size_asc"))
        XCTAssertTrue(q3.contains("filter=untagged"))
        XCTAssertTrue(q3.contains("mode=sentence"))
        XCTAssertTrue(q3.contains("scope=private"))
        XCTAssertEqual(resp3.items.count, 1)
    }

    func testPictureItemDecodesPolymorphicStringAndNumericConf() throws {
        let json = """
        {
          "total": 4,
          "items": [
            {"id": "item_str_high", "library_id": "lib_legacy_samples", "conf": "high", "score": 53.7, "year": "2024"},
            {"id": "item_num_float", "library_id": "lib_1", "conf": 0.92, "score": 0, "year": 2023},
            {"id": "item_str_num", "library_id": "lib_1", "conf": "0.75", "score": "12.5"},
            {"id": "item_null_conf", "library_id": "lib_1", "conf": null}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.items.count, 4)
        XCTAssertEqual(decoded.items[0].conf ?? 0, 0.9, accuracy: 0.001)
        XCTAssertEqual(decoded.items[0].year, "2024")
        XCTAssertEqual(decoded.items[1].conf ?? 0, 0.92, accuracy: 0.001)
        XCTAssertEqual(decoded.items[1].year, "2023")
        XCTAssertEqual(decoded.items[2].conf ?? 0, 0.75, accuracy: 0.001)
        XCTAssertEqual(decoded.items[2].score ?? 0, 12.5, accuracy: 0.001)
        XCTAssertNil(decoded.items[3].conf)
    }

    // MARK: - Libraries & Collaborator Shares

    func testLibrariesCRUDAndCollaboratorShares() async throws {
        let recorder = RequestRecorder()
        let sampleLibsJSON = """
        {"ok":true,"libraries":[{"id":"lib_001","name":"我的图库","kind":"custom","is_owner":true,"permission":"owner","enabled":true,"is_upload_target":true,"tag_profile":"car_mod","auto_suggest_enabled":true}]}
        """
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            return jsonResponse(200, sampleLibsJSON)
        }
        defer { cleanup() }

        let list = try await client.fetchLibraries(serverUrl: serverUrl, token: Self.token)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].resolvedTagProfile, .carMod)

        _ = try await client.createLibrary(
            serverUrl: serverUrl,
            token: Self.token,
            request: CreateLibraryRequest(
                name: " 改装素材 ",
                enabled: true,
                isUploadTarget: true,
                shareable: true,
                aiAutoClassify: true,
                tagProfile: .carMod,
                autoSuggestEnabled: false
            )
        )
        let createBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(createBody["name"] as? String, "改装素材")
        XCTAssertEqual(createBody["is_upload_target"] as? Bool, true)
        XCTAssertEqual(createBody["tag_profile"] as? String, "car_mod")
        XCTAssertEqual(createBody["auto_suggest_enabled"] as? Bool, false)

        _ = try await client.updateLibrary(
            serverUrl: serverUrl,
            token: Self.token,
            libraryId: "lib_001",
            request: UpdateLibraryRequest(enabled: false, tagProfile: .manualOnly)
        )
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "PATCH")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/libraries/lib_001")
        let patchBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(patchBody["enabled"] as? Bool, false)
        XCTAssertEqual(patchBody["tag_profile"] as? String, "manual_only")
        XCTAssertNil(patchBody["name"])

        _ = try await client.shareLibrary(
            serverUrl: serverUrl,
            token: Self.token,
            libraryId: "lib_001",
            targetEmail: "colleague@example.com",
            permission: "write"
        )
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/libraries/lib_001/shares")
        let shareBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(shareBody["email"] as? String, "colleague@example.com")
        XCTAssertEqual(shareBody["permission"] as? String, "write")

        _ = try await client.revokeLibraryShare(
            serverUrl: serverUrl,
            token: Self.token,
            libraryId: "lib_001",
            targetUserId: "u_0123456789ab"
        )
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "DELETE")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/libraries/lib_001/shares/u_0123456789ab")

        _ = try await client.deleteOrLeaveLibrary(serverUrl: serverUrl, token: Self.token, libraryId: "lib_001")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "DELETE")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/libraries/lib_001")
    }

    // MARK: - Strict `item_id` vs `id` Isolation Across All Item Endpoints

    func testStrictItemIdVsIdSerializationAcrossAllEndpoints() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            guard let path = request.url?.path else { return (500, [:], Data()) }
            switch path {
            case "/api/items/delete":
                return jsonResponse(200, #"{"ok":true,"deleted":1,"failed":0,"retention_days":30,"trash_ids":["tr_1234567890ab"]}"#)
            case "/api/items/transfer":
                return jsonResponse(200, #"{"ok":true,"action":"move","transferred":1,"skipped":0,"failed":0,"target_library_names":["目标库"]}"#)
            case "/api/shares":
                return jsonResponse(200, #"{"ok":true,"public_base_url":"https://cdn.example.invalid","cn_base_url":"https://cn.example.invalid","global_cdn_configured":true,"shares":[{"code":"AbCdEf123456","library_id":"lib_1","item_id":"deadbeef01234567","url":"https://cdn.example.invalid/i/AbCdEf123456.jpg"}]}"#)
            case "/api/items/batch-tags":
                return jsonResponse(200, #"{"ok":true,"updated":1,"failed":0}"#)
            case "/api/items/star":
                // Intentionally omits `error` just like real server.mjs:2437
                return jsonResponse(200, #"{"ok":true,"starred":true,"item":{"id":"deadbeef01234567","library_id":"lib_1","starred":true}}"#)
            case "/api/items/record-send":
                return jsonResponse(200, #"{"ok":true,"recorded":1,"failed":0}"#)
            case "/api/items/reset-stats":
                return jsonResponse(200, #"{"ok":true,"reset_count":3}"#)
            default:
                return jsonResponse(404, #"{"ok":false,"error":"not found"}"#)
            }
        }
        defer { cleanup() }

        let refByItemId = ItemRefByItemId(libraryId: "lib_1", itemId: "deadbeef01234567")
        let refById = ItemRefById(libraryId: "lib_1", id: "deadbeef01234567")

        // 1. POST /api/items/delete -> MUST serialize `item_id` (NOT `id`)
        let delRes = try await client.deleteItemsBatch(serverUrl: serverUrl, token: Self.token, items: [refByItemId])
        XCTAssertEqual(delRes.deleted, 1)
        let delItems = try XCTUnwrap(recorder.lastJSONObject?["items"] as? [[String: Any]])
        XCTAssertEqual(delItems.first?["library_id"] as? String, "lib_1")
        XCTAssertEqual(delItems.first?["item_id"] as? String, "deadbeef01234567")
        XCTAssertNil(delItems.first?["id"])

        // 2. POST /api/items/transfer -> MUST serialize `item_id` (NOT `id`)
        let transRes = try await client.transferItems(
            serverUrl: serverUrl,
            token: Self.token,
            action: .move,
            items: [refByItemId],
            targetLibraryIds: ["lib_2"]
        )
        XCTAssertEqual(transRes.transferred, 1)
        let transBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(transBody["action"] as? String, "move")
        XCTAssertEqual(transBody["target_library_ids"] as? [String], ["lib_2"])
        let transItems = try XCTUnwrap(transBody["items"] as? [[String: Any]])
        XCTAssertEqual(transItems.first?["item_id"] as? String, "deadbeef01234567")
        XCTAssertNil(transItems.first?["id"])

        // 3. POST /api/shares -> MUST serialize `item_id` (NOT `id`)
        let shareRes = try await client.createPublicShares(
            serverUrl: serverUrl,
            token: Self.token,
            items: [refByItemId],
            variant: .original,
            expiresDays: 30,
            confirmPrivate: true
        )
        XCTAssertEqual(shareRes.shares.count, 1)
        let shareBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(shareBody["variant"] as? String, "original")
        XCTAssertEqual(shareBody["expires_days"] as? Int, 30)
        XCTAssertEqual(shareBody["confirm_private"] as? Bool, true)
        let shareItems = try XCTUnwrap(shareBody["items"] as? [[String: Any]])
        XCTAssertEqual(shareItems.first?["item_id"] as? String, "deadbeef01234567")
        XCTAssertNil(shareItems.first?["id"])

        // 4. POST /api/items/batch-tags -> MUST serialize `id` (NOT `item_id`)
        let batchTagRes = try await client.batchUpdateTags(
            serverUrl: serverUrl,
            token: Self.token,
            items: [refById],
            addUserTags: ["前杠"],
            removeUserTags: [],
            addBlockedTags: ["误标"],
            removeBlockedTags: []
        )
        XCTAssertEqual(batchTagRes.updated, 1)
        let btBody = try XCTUnwrap(recorder.lastJSONObject)
        let btItems = try XCTUnwrap(btBody["items"] as? [[String: Any]])
        XCTAssertEqual(btItems.first?["id"] as? String, "deadbeef01234567")
        XCTAssertNil(btItems.first?["item_id"])
        XCTAssertEqual(btBody["add_user_tags"] as? [String], ["前杠"])
        XCTAssertNil(btBody["remove_user_tags"])

        // 5. POST /api/items/star -> MUST serialize `id` (NOT `item_id`)
        let starRes = try await client.setItemStarred(
            serverUrl: serverUrl,
            token: Self.token,
            item: refById,
            starred: true
        )
        XCTAssertTrue(starRes.ok)
        XCTAssertTrue(starRes.starred)
        let starBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(starBody["id"] as? String, "deadbeef01234567")
        XCTAssertNil(starBody["item_id"])
        XCTAssertEqual(starBody["starred"] as? Bool, true)

        // 6. POST /api/items/record-send -> MUST serialize `id` (NOT `item_id`)
        await client.recordItemsSent(serverUrl: serverUrl, token: Self.token, items: [refById])
        let recItems = try XCTUnwrap(recorder.lastJSONObject?["items"] as? [[String: Any]])
        XCTAssertEqual(recItems.first?["id"] as? String, "deadbeef01234567")
        XCTAssertNil(recItems.first?["item_id"])

        // 7. POST /api/items/reset-stats -> MUST serialize `id` (or `{}` when nil)
        let resetSingle = try await client.resetSendStats(serverUrl: serverUrl, token: Self.token, item: refById)
        XCTAssertEqual(resetSingle, 3)
        let resetSingleBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(resetSingleBody["library_id"] as? String, "lib_1")
        XCTAssertEqual(resetSingleBody["id"] as? String, "deadbeef01234567")
        XCTAssertNil(resetSingleBody["item_id"])

        let resetAll = try await client.resetSendStats(serverUrl: serverUrl, token: Self.token, item: nil)
        XCTAssertEqual(resetAll, 3)
        let resetAllBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertTrue(resetAllBody.isEmpty)
    }

    // MARK: - Single Item Delete, Item Tags, Quick Tags (RFC 3986)

    func testSingleDeleteTagsAndQuickTagsRFC3986() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            guard let url = request.url else { return (500, [:], Data()) }
            switch (request.httpMethod ?? "GET", url.path) {
            case ("DELETE", "/api/libraries/lib_1/items/abcdef0123456789"):
                return jsonResponse(200, #"{"ok":true,"mode":"moved_to_trash","trash_id":"tr_abcdef123456"}"#)
            case ("PATCH", "/api/libraries/lib_1/items/abcdef0123456789/tags"):
                return jsonResponse(200, """
                {
                  "ok": true,
                  "item": {
                    "id": "abcdef0123456789",
                    "library_id": "lib_1",
                    "user_tags": ["大G", "巴博斯"],
                    "blocked_tags": ["误标"],
                    "parts": ["前杠"],
                    "aliases": ["W464"],
                    "summary": "黑色大G前杠"
                  }
                }
                """)
            case ("GET", "/api/quick-tags"):
                return jsonResponse(200, #"{"ok":true,"tags":[{"tag":"大G 前杠","group_name":"常用","use_count":5}]}"#)
            case ("POST", "/api/quick-tags"):
                return jsonResponse(201, #"{"ok":true,"tags":[{"tag":"大G 前杠","group_name":"车型","use_count":1}]}"#)
            default:
                if request.httpMethod == "DELETE", url.path.hasPrefix("/api/quick-tags/") {
                    return jsonResponse(200, #"{"ok":true,"deleted":true,"tags":[]}"#)
                }
                return jsonResponse(404, #"{"ok":false,"error":"not found"}"#)
            }
        }
        defer { cleanup() }

        try await client.deleteSingleItem(
            serverUrl: serverUrl,
            token: Self.token,
            libraryId: "lib_1",
            itemId: "abcdef0123456789"
        )

        let tagRes = try await client.updateItemTags(
            serverUrl: serverUrl,
            token: Self.token,
            libraryId: "lib_1",
            itemId: "abcdef0123456789",
            userTags: ["大G", " 巴博斯 "],
            blockedTags: ["误标"],
            summary: "黑色大G前杠"
        )
        XCTAssertTrue(tagRes.ok)
        XCTAssertEqual(tagRes.userTags, ["大G", "巴博斯"])
        XCTAssertEqual(tagRes.summary, "黑色大G前杠")

        let quickTags = try await client.listQuickTags(serverUrl: serverUrl, token: Self.token)
        XCTAssertEqual(quickTags.count, 1)

        let added = try await client.addQuickTag(serverUrl: serverUrl, token: Self.token, tag: "大G 前杠", groupName: "车型")
        XCTAssertEqual(added.first?.groupName, "车型")

        let remaining = try await client.deleteQuickTag(serverUrl: serverUrl, token: Self.token, tag: "大G 前杠+碳")
        XCTAssertTrue(remaining.isEmpty)
        let rawDeleteURL = recorder.lastRequest?.url?.absoluteString ?? ""
        XCTAssertTrue(rawDeleteURL.hasSuffix("/api/quick-tags/%E5%A4%A7G%20%E5%89%8D%E6%9D%A0%2B%E7%A2%B3"))
        XCTAssertFalse(rawDeleteURL.contains("+"))
    }

    // MARK: - 30-Day Trash Endpoints

    func testTrashEndpoints() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            guard let path = request.url?.path else { return (500, [:], Data()) }
            switch (request.httpMethod ?? "GET", path) {
            case ("GET", "/api/trash"):
                return jsonResponse(200, """
                {
                  "ok": true,
                  "retention_days": 30,
                  "total": 1,
                  "total_bytes": 4096,
                  "items": [{"trash_id":"tr_0123456789ab","item_id":"abcdef0123456789","library_id":"lib_1","size_bytes":4096,"days_left":29}]
                }
                """)
            case ("POST", "/api/trash/tr_0123456789ab/restore"):
                return jsonResponse(200, #"{"ok":true,"restored_library_id":"lib_1","restored_library_name":"我的图库"}"#)
            case ("POST", "/api/trash/restore-batch"):
                return jsonResponse(200, #"{"ok":true,"restored":4,"failed":0}"#)
            case ("DELETE", "/api/trash/tr_0123456789ab"):
                return jsonResponse(200, #"{"ok":true,"freed_bytes":8192}"#)
            case ("POST", "/api/trash/empty"):
                return jsonResponse(200, #"{"ok":true,"purged":7,"freed_bytes":65536}"#)
            default:
                return jsonResponse(404, #"{"ok":false,"error":"not found"}"#)
            }
        }
        defer { cleanup() }

        let trash = try await client.fetchTrash(serverUrl: serverUrl, token: Self.token)
        XCTAssertEqual(trash.total, 1)
        XCTAssertEqual(trash.items.first?.trashId, "tr_0123456789ab")

        let restoredOne = try await client.restoreTrashItem(
            serverUrl: serverUrl,
            token: Self.token,
            trashId: "tr_0123456789ab"
        )
        XCTAssertEqual(restoredOne.restoredLibraryId, "lib_1")
        XCTAssertEqual(restoredOne.restoredLibraryName, "我的图库")

        let restoredAll = try await client.restoreAllTrash(serverUrl: serverUrl, token: Self.token)
        XCTAssertEqual(restoredAll, 4)
        XCTAssertEqual(recorder.lastJSONObject?["all"] as? Bool, true)

        let freed = try await client.permanentlyDeleteTrashItem(
            serverUrl: serverUrl,
            token: Self.token,
            trashId: "tr_0123456789ab"
        )
        XCTAssertEqual(freed, 8192)

        let purged = try await client.emptyTrash(serverUrl: serverUrl, token: Self.token)
        XCTAssertEqual(purged, 7)
    }

    // MARK: - Self-Hosted Shares 400 Private Confirmation

    func testCreatePublicSharesParses400RequirePrivateConfirm() async throws {
        let (client, serverUrl, cleanup) = makeMockClient { request, _ in
            guard request.url?.path == "/api/shares" else {
                return jsonResponse(404, #"{"ok":false}"#)
            }
            if request.httpMethod == "POST" {
                return jsonResponse(400, """
                {
                  "ok": false,
                  "require_private_confirm": true,
                  "error": "所选内容包含私密/家庭图库图片，请二次确认"
                }
                """)
            }
            return jsonResponse(200, #"{"ok":true,"shares":[]}"#)
        }
        defer { cleanup() }

        do {
            _ = try await client.createPublicShares(
                serverUrl: serverUrl,
                token: Self.token,
                items: [ItemRefByItemId(libraryId: "lib_legacy_private", itemId: "0123456789abcdef")],
                variant: .preview,
                expiresDays: 0,
                confirmPrivate: false
            )
            XCTFail("Expected APIError.requirePrivateConfirm to be thrown")
        } catch let error as APIError {
            guard case .requirePrivateConfirm(let message) = error else {
                XCTFail("Expected requirePrivateConfirm, got \(error)")
                return
            }
            XCTAssertTrue(message.contains("私密"))
            XCTAssertEqual(error.httpStatusCode, 400)
        }
    }

    func testListAndRevokePublicShares() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/api/shares"):
                return jsonResponse(200, #"{"ok":true,"public_base_url":"https://cdn.example.invalid","cn_base_url":"https://cn.example.invalid","global_cdn_configured":true,"total":1,"shares":[{"code":"AbCdEf123456"}]}"#)
            case ("DELETE", "/api/shares/AbCdEf123456"):
                return jsonResponse(200, #"{"ok":true,"code":"AbCdEf123456","already_revoked":false}"#)
            default:
                return jsonResponse(404, #"{"ok":false}"#)
            }
        }
        defer { cleanup() }

        let list = try await client.listPublicShares(serverUrl: serverUrl, token: Self.token, limit: 200)
        XCTAssertEqual(list.total, 1)
        XCTAssertEqual(recorder.lastRequest?.url?.query, "limit=200")

        try await client.revokePublicShare(serverUrl: serverUrl, token: Self.token, shareCode: "AbCdEf123456")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "DELETE")
    }

    // MARK: - AI Deep Search & Connectivity Test

    func testAISearchAndAITestEndpointsAndTimeouts() async throws {
        let recorder = RequestRecorder()
        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            switch request.url?.path ?? "" {
            case "/api/search/ai/test":
                return jsonResponse(200, """
                {"ok":true,"provider":"openai_api","model":"deepseek-chat","latency_ms":320,"message":"连通正常"}
                """)
            case "/api/search/ai":
                return jsonResponse(200, """
                {
                  "ok": true,
                  "q": "哑光黑巴博斯前杠",
                  "provider": "gemini_web",
                  "profile_name": "免费 Gemini Web",
                  "model": "gemini-web",
                  "scope": "all",
                  "active_folders": ["大G"],
                  "explanation": "命中巴博斯前杠",
                  "intent_summary": "寻找黑色巴博斯大G前杠",
                  "expanded_queries": ["大G 巴博斯 前杠"],
                  "candidate_count": 20,
                  "fallback_used": true,
                  "total": 1,
                  "latency_ms": 1850,
                  "items": [{"id":"0123456789abcdef","library_id":"lib_1"}]
                }
                """)
            default:
                return jsonResponse(404, #"{"ok":false}"#)
            }
        }
        defer { cleanup() }

        let openAIProfile = AISearchProfile(
            id: "aip_1",
            name: "DeepSeek-V3",
            provider: .openAIAPI,
            apiUrl: "https://api.example.invalid/v1",
            apiKey: "sk-test-00000000",
            model: "deepseek-chat"
        )
        let testRes = try await client.testAISearchProfile(
            serverUrl: serverUrl,
            token: Self.token,
            profile: openAIProfile
        )
        XCTAssertTrue(testRes.ok)
        XCTAssertEqual(testRes.model, "deepseek-chat")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/search/ai/test")
        XCTAssertEqual(recorder.lastRequest?.timeoutInterval, 30)

        let aiRes = try await client.aiSearch(
            serverUrl: serverUrl,
            token: Self.token,
            query: "哑光黑巴博斯前杠",
            profile: .defaultBuiltin,
            scope: .all,
            folders: ["大G"],
            libraryId: nil,
            limit: 24
        )
        XCTAssertTrue(aiRes.ok)
        XCTAssertTrue(aiRes.fallbackUsed)
        XCTAssertEqual(aiRes.items.count, 1)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/search/ai")
        XCTAssertEqual(recorder.lastRequest?.timeoutInterval, 110)
        let aiBody = try XCTUnwrap(recorder.lastJSONObject)
        XCTAssertEqual(aiBody["provider"] as? String, "gemini_web")
        XCTAssertEqual(aiBody["limit"] as? Int, 24)
    }

    // MARK: - Sync Helpers & Authenticated Media Fetching / Streaming Download

    func testSyncHelpersAndMediaFetchAndStreamingDownload() async throws {
        let recorder = RequestRecorder()
        let fakeJPEG = Data(repeating: 0xAB, count: 256)
        let fakeVideoPayload = Data((0..<12_345).map { UInt8($0 & 0xFF) })
        let sha1 = String(repeating: "a", count: 64)
        let sha2 = String(repeating: "b", count: 64)

        let (client, serverUrl, cleanup) = makeMockClient { request, body in
            recorder.record(request: request, body: body)
            guard let url = request.url else { return (500, [:], Data()) }
            switch url.path {
            case "/api/sync/check-hashes":
                return jsonResponse(200, """
                {"ok":true,"library_ids":["lib_1"],"library_names":["主库"],"library_id":"lib_1","library_name":"主库","existing":["\(sha1)"],"used_bytes":1024,"quota_max_bytes":1048576}
                """)
            case "/api/sync/thumb":
                return jsonResponse(200, #"{"ok":true,"id":"0123456789abcdef","library_ids":["lib_1"],"bytes":256}"#)
            case "/api/sync/preview":
                return jsonResponse(200, #"{"ok":true,"id":"0123456789abcdef","library_ids":["lib_1"],"bytes":256,"preview_url":"/media/lib/lib_1/previews/0123456789abcdef.jpg"}"#)
            case "/api/sync/cleanup-eligible":
                return jsonResponse(200, """
                {
                  "ok": true,
                  "eligible": [{"sha256":"\(sha1)","library_id":"lib_1","item_id":"aaaaaaaaaaaaaaaa","tag_status":"done","cold_status":"archived","media_kind":"image","summary":"大G"}],
                  "pending": [{"sha256":"\(sha2)","reason":"awaiting_cloud_archive"}]
                }
                """)
            case "/media/lib/lib_1/thumbs/0123456789abcdef.jpg":
                return (200, ["Content-Type": "image/jpeg"], fakeJPEG)
            case "/media/lib/lib_1/originals/0123456789abcdef.mp4":
                return (
                    200,
                    [
                        "Content-Type": "video/mp4",
                        "Content-Length": "\(fakeVideoPayload.count)",
                    ],
                    fakeVideoPayload
                )
            default:
                return jsonResponse(404, #"{"ok":false,"error":"missing"}"#)
            }
        }
        defer { cleanup() }

        let hashCheck = try await client.checkSyncHashes(
            serverUrl: serverUrl,
            token: Self.token,
            hashes: [sha1.uppercased(), sha2],
            libraryIds: ["lib_1"]
        )
        XCTAssertTrue(hashCheck.existing.contains(sha1))
        XCTAssertEqual(hashCheck.libraryIds, ["lib_1"])

        try await client.uploadThumbJPEG(
            serverUrl: serverUrl,
            token: Self.token,
            assetId: "0123456789abcdef",
            jpegData: fakeJPEG,
            libraryIds: ["lib_1", "lib_2"]
        )
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(recorder.lastRequest?.timeoutInterval, 20)
        XCTAssertTrue((recorder.lastRequest?.url?.query ?? "").contains("id=0123456789abcdef"))

        try await client.uploadPreviewJPEG(
            serverUrl: serverUrl,
            token: Self.token,
            assetId: "0123456789abcdef",
            jpegData: fakeJPEG,
            libraryIds: ["lib_1"]
        )
        XCTAssertEqual(recorder.lastRequest?.timeoutInterval, 30)

        let cleanupRes = try await client.checkCleanupEligible(
            serverUrl: serverUrl,
            token: Self.token,
            sha256s: [sha1, sha2],
            requireColdArchived: true,
            includeManual: false
        )
        XCTAssertTrue(cleanupRes.eligibleShas.contains(sha1))
        XCTAssertEqual(cleanupRes.pendingReasons[sha2], "awaiting_cloud_archive")

        // Relative URL auto-joined with serverUrl + X-API-Token
        let fetchedThumb = try await client.fetchThumbnailData(
            serverUrl: serverUrl,
            token: Self.token,
            relativeOrAbsoluteUrl: "/media/lib/lib_1/thumbs/0123456789abcdef.jpg"
        )
        XCTAssertEqual(fetchedThumb, fakeJPEG)
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "X-API-Token"), Self.token)
        XCTAssertEqual(recorder.lastRequest?.timeoutInterval, 20)

        // Streaming file download with progress callback & atomic write
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-download-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let destURL = tmpDir.appendingPathComponent("video.mp4")

        let progressTracker = ProgressAccumulator()
        let downloadRes = try await client.downloadMediaToFile(
            serverUrl: serverUrl,
            token: Self.token,
            relativeOrAbsoluteUrl: "/media/lib/lib_1/originals/0123456789abcdef.mp4",
            destinationURL: destURL,
            onProgress: { written, expected in
                progressTracker.record(written: written, expected: expected)
            }
        )
        XCTAssertEqual(downloadRes.bytesWritten, Int64(fakeVideoPayload.count))
        XCTAssertEqual(downloadRes.contentType, "video/mp4")
        XCTAssertEqual(try Data(contentsOf: destURL), fakeVideoPayload)
        XCTAssertEqual(progressTracker.lastWritten, Int64(fakeVideoPayload.count))
        XCTAssertEqual(progressTracker.lastExpected, Int64(fakeVideoPayload.count))
    }

    // MARK: - Helpers

    private func makeMockClient(
        handler: @escaping @Sendable (URLRequest, Data) -> (Int, [String: String], Data)
    ) -> (APIClient, String, () -> Void) {
        let host = "contract-\(UUID().uuidString.lowercased()).invalid"
        ContractMockURLProtocol.register(host: host, handler: handler)
        let factory = URLSessionFactory(protocolClasses: [ContractMockURLProtocol.self])
        let client = APIClient(sessions: factory)
        return (client, "http://\(host)", { ContractMockURLProtocol.unregister(host: host) })
    }
}

// MARK: - Private Test Infrastructure

private func jsonResponse(_ status: Int, _ body: String) -> (Int, [String: String], Data) {
    (status, ["Content-Type": "application/json; charset=utf-8"], Data(body.utf8))
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(URLRequest, Data)] = []

    func record(request: URLRequest, body: Data) {
        lock.lock()
        entries.append((request, body))
        lock.unlock()
    }

    var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return entries.last?.0
    }

    var lastBody: Data? {
        lock.lock()
        defer { lock.unlock() }
        return entries.last?.1
    }

    var lastJSONObject: [String: Any]? {
        guard let data = lastBody, !data.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

private final class ProgressAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastWritten: Int64 = 0
    private var _lastExpected: Int64 = 0

    func record(written: Int64, expected: Int64) {
        lock.lock()
        _lastWritten = written
        _lastExpected = expected
        lock.unlock()
    }

    var lastWritten: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _lastWritten
    }

    var lastExpected: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _lastExpected
    }
}

private final class ContractMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) -> (Int, [String: String], Data)

    private static let store = HandlerRegistry()

    static func register(host: String, handler: @escaping Handler) {
        store.set(host: host, handler: handler)
    }

    static func unregister(host: String) {
        store.remove(host: host)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return store.has(host: host)
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let handler = Self.store.get(host: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let body = readAllBodyBytes(from: request)
        let (status, headers, data) = handler(request, body)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func readAllBodyBytes(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            result.append(buffer, count: read)
        }
        return result
    }

    private final class HandlerRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func set(host: String, handler: @escaping Handler) {
            lock.lock()
            handlers[host] = handler
            lock.unlock()
        }

        func remove(host: String) {
            lock.lock()
            handlers.removeValue(forKey: host)
            lock.unlock()
        }

        func has(host: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return handlers[host] != nil
        }

        func get(host: String) -> Handler? {
            lock.lock()
            defer { lock.unlock() }
            return handlers[host]
        }
    }
}
