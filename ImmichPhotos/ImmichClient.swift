import Photos
import AVFoundation
import Foundation
import Security

struct ImmichAsset: Decodable {
    let id: String
    let type: String
    let originalFileName: String
    var fileCreatedAt: String
    let visibility: String
    let isTrashed: Bool
    let duration: Int?
    var isFavorite: Bool?
    var isEdited: Bool?
    var width: Int?
    var height: Int?
    let createdAt: String?
    let exifInfo: ImmichExif?
}

struct ImmichExif: Decodable {
    let city: String?
    let country: String?
    let make: String?
    let model: String?
    let lensModel: String?
    let exifImageWidth: Int?
    let exifImageHeight: Int?
    let fileSizeInByte: Int?
    let fNumber: Double?
    let focalLength: Double?
    let exposureTime: String?
    let iso: Int?
    let latitude: Double?
    let longitude: Double?
    let description: String?
    let rating: Int?
}

/// A keyword. Immich calls them tags.
struct ImmichTag: Decodable, Identifiable {
    let id: String
    /// The full path, e.g. "Trips/Italy".
    let value: String
}

/// A link that shows photos to anyone who has it.
struct ImmichLink: Decodable, Identifiable {
    struct Album: Decodable { let albumName: String }
    struct Asset: Decodable { let id: String }
    let id: String
    let key: String
    let createdAt: String
    let album: Album?
    let assets: [Asset]
}

/// How full the server's disk is.
struct ImmichStorage: Decodable {
    let diskSize: String
    let diskUse: String
    let diskUsagePercentage: Double
}

/// One step of Immich's non-destructive editing.
struct ImmichEdit: Decodable {
    struct Parameters: Decodable {
        let x: Int?
        let y: Int?
        let width: Int?
        let height: Int?
        let angle: Int?
        let axis: String?
    }
    let action: String
    let parameters: Parameters
}

struct ImmichAlbum: Decodable, Identifiable {
    let id: String
    let albumName: String
    var albumThumbnailAssetId: String? = nil
    var assetCount: Int? = nil
    var shared: Bool? = nil
}

struct ImmichPerson: Decodable, Identifiable {
    let id: String
    let name: String
    var isFavorite: Bool? = nil
    var isHidden: Bool? = nil
}

struct ImmichError: LocalizedError {
    let errorDescription: String?
}

struct ImmichClient {
    let baseURL: URL
    let apiKey: String

    /// Accepts anything copied from the browser, e.g. "https://host/photos".
    static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), parts.host?.isEmpty == false else { return nil }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/photos", "/api"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
        }
        parts.path = path
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: baseURL.absoluteString + "/api/" + path)!)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        return request
    }

    private func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401: throw ImmichError(errorDescription: "The server rejected this API key.")
        case 403: throw ImmichError(errorDescription: "This API key is missing a permission for that.")
        default: throw ImmichError(errorDescription: "The server answered with error \(status).")
        }
    }

    func checkLogin() async throws {
        _ = try await data(for: request("users/me"))
    }

    /// One page of the timeline, newest first. Pass the returned cursor to get the next one.
    func assets(cursor: String?, notInAlbum: Bool = false, album: String? = nil) async throws -> (items: [ImmichAsset], next: String?) {
        struct Response: Decodable {
            struct Assets: Decodable {
                let items: [ImmichAsset]
                let nextCursor: String?
            }
            let assets: Assets
        }
        var body: [String: Any] = ["size": 1000, "withExif": true]
        if notInAlbum { body["isNotInAlbum"] = true }
        if let album { body["albumIds"] = [album] }
        if let cursor { body["cursor"] = cursor }
        var post = request("search/metadata")
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        let response = try JSONDecoder().decode(Response.self, from: await data(for: post))
        return (response.assets.items, response.assets.nextCursor)
    }

    /// The ids found by "smart" (what the picture shows) or "metadata" search.
    func search(_ kind: String, _ body: [String: Any]) async throws -> [String] {
        struct Response: Decodable {
            struct Assets: Decodable {
                struct Item: Decodable { let id: String }
                let items: [Item]
            }
            let assets: Assets
        }
        var post = request("search/\(kind)")
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try JSONDecoder().decode(Response.self, from: await data(for: post)).assets.items.map(\.id)
    }

    /// A person's face.
    func face(of person: String) async throws -> Data {
        var call = request("people/\(person)/thumbnail")
        // The picture can be changed, under the same address.
        call.cachePolicy = .reloadIgnoringLocalCacheData
        return try await data(for: call)
    }

    func accountName() async throws -> String {
        struct User: Decodable { let name: String }
        return try JSONDecoder().decode(User.self, from: await data(for: request("users/me"))).name
    }

    /// A page of the server's website.
    func webPage(_ path: String) -> URL {
        let root = baseURL.lastPathComponent == "api" ? baseURL.deletingLastPathComponent() : baseURL
        return path.isEmpty ? root : root.appending(path: path)
    }

    /// One to five stars, or none.
    func setRating(id: String, _ rating: Int?) async throws {
        try await send("PUT", "assets/\(id)", ["rating": rating.map { $0 as Any } ?? NSNull()])
    }

    func storage() async throws -> ImmichStorage {
        try JSONDecoder().decode(ImmichStorage.self, from: await data(for: request("server/storage")))
    }

    /// A new link to an album, or else to the given photos.
    func createLink(album: String?, assets: [String]) async throws -> URL {
        struct Made: Decodable { let key: String }
        var body: [String: Any] = ["type": album == nil ? "INDIVIDUAL" : "ALBUM"]
        if let album { body["albumId"] = album } else { body["assetIds"] = assets }
        var call = request("shared-links")
        call.httpMethod = "POST"
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONSerialization.data(withJSONObject: body)
        let made = try JSONDecoder().decode(Made.self, from: await data(for: call))
        return page(forLink: made.key)
    }

    func page(forLink key: String) -> URL { webPage("share/\(key)") }

    func sharedLinks() async throws -> [ImmichLink] {
        try JSONDecoder().decode([ImmichLink].self, from: await data(for: request("shared-links")))
    }

    func delete(link id: String) async throws {
        try await send("DELETE", "shared-links/\(id)", [:])
    }

    func delete(keyword id: String) async throws {
        try await send("DELETE", "tags/\(id)", [:])
    }

    /// The signed-in account's picture, if it has one.
    func profilePicture() async throws -> Data {
        struct User: Decodable { let id: String }
        let user = try JSONDecoder().decode(User.self, from: await data(for: request("users/me")))
        return try await data(for: request("users/\(user.id)/profile-image"))
    }

    /// Everything Immich keeps out of the timeline: "trash" or "archive".
    func putAway(trashed: Bool) async throws -> [ImmichAsset] {
        struct Response: Decodable {
            struct Assets: Decodable { let items: [ImmichAsset] }
            let assets: Assets
        }
        var body: [String: Any] = ["size": 1000, "withExif": true]
        if trashed {
            body["withDeleted"] = true
            body["trashedAfter"] = "1970-01-01T00:00:00.000Z"
        } else {
            body["visibility"] = "archive"
        }
        var post = request("search/metadata")
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try JSONDecoder().decode(Response.self, from: await data(for: post)).assets.items
    }

    func people() async throws -> [ImmichPerson] {
        struct Response: Decodable { let people: [ImmichPerson] }
        return try JSONDecoder().decode(Response.self, from: await data(for: request("people?size=1000"))).people
    }

    func exif(id: String) async throws -> ImmichExif? {
        struct Response: Decodable { let exifInfo: ImmichExif? }
        return try JSONDecoder().decode(Response.self, from: await data(for: request("assets/\(id)"))).exifInfo
    }

    func keywords(of id: String) async throws -> [ImmichTag] {
        struct Response: Decodable { let tags: [ImmichTag]? }
        return try JSONDecoder().decode(Response.self, from: await data(for: request("assets/\(id)"))).tags ?? []
    }

    func allKeywords() async throws -> [ImmichTag] {
        try JSONDecoder().decode([ImmichTag].self, from: await data(for: request("tags")))
    }

    /// Creates the keyword if it doesn't exist yet.
    func keyword(named name: String) async throws -> ImmichTag? {
        var call = request("tags")
        call.httpMethod = "PUT"
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONSerialization.data(withJSONObject: ["tags": [name]])
        return try JSONDecoder().decode([ImmichTag].self, from: await data(for: call)).last
    }

    func setKeyword(_ tag: String, on id: String, _ applied: Bool) async throws {
        try await send(applied ? "PUT" : "DELETE", "tags/\(tag)/assets", ["ids": [id]])
    }

    /// The file as the photo looks now, or as it was uploaded.
    func original(id: String, edited: Bool = true) async throws -> Data {
        try await data(for: request("assets/\(id)/original?edited=\(edited)"))
    }

    /// The original as a file, for work that can't stream it.
    func download(id: String, type: String) async throws -> URL {
        let (file, response) = try await URLSession.shared.download(for: request("assets/\(id)/original?edited=false"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard 200..<300 ~= status else {
            throw ImmichError(errorDescription: "The video couldn't be downloaded (error \(status)).")
        }
        let kept = URL.temporaryDirectory.appending(path: "\(id).\(type.lowercased())")
        try? FileManager.default.removeItem(at: kept)
        try FileManager.default.moveItem(at: file, to: kept)
        return kept
    }

    /// Adds a new photo or video to Immich.
    @discardableResult
    func upload(_ file: Data, named name: String, type: String = "image/jpeg", taken date: Date) async throws -> String {
        let boundary = UUID().uuidString
        var body = Data()
        func part(_ header: String, _ value: Data) {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; \(header)\r\n\r\n".utf8)
            body += value
            body += Data("\r\n".utf8)
        }
        let stamp = Data(date.formatted(.iso8601).utf8)
        part("name=\"fileCreatedAt\"", stamp)
        part("name=\"fileModifiedAt\"", stamp)
        part("name=\"assetData\"; filename=\"\(name.replacingOccurrences(of: "\"", with: ""))\"\r\nContent-Type: \(type)", file)
        body += Data("--\(boundary)--\r\n".utf8)

        var call = request("assets")
        call.httpMethod = "POST"
        call.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        call.httpBody = body
        struct Made: Decodable { let id: String }
        return try JSONDecoder().decode(Made.self, from: await data(for: call)).id
    }

    /// Gives one asset the albums, favourite and shared links of another.
    func copy(from source: String, to target: String) async throws {
        try await send("PUT", "assets/copy", ["sourceId": source, "targetId": target])
    }

    /// The id of the asset with exactly this file, if Immich has it, even in its trash.
    func existing(checksum: String, cellular: Bool) async throws -> String? {
        struct Response: Decodable {
            struct Result: Decodable { let assetId: String? }
            let results: [Result]
        }
        var call = request("assets/bulk-upload-check")
        call.httpMethod = "POST"
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONSerialization.data(withJSONObject: ["assets": [["id": "0", "checksum": checksum]]])
        call.allowsCellularAccess = cellular
        call.allowsExpensiveNetworkAccess = cellular
        return try JSONDecoder().decode(Response.self, from: await data(for: call)).results.first?.assetId
    }

    /// Uploads a file from disk while the app waits, so that a long video never has to fit in memory.
    func upload(file: URL, as info: UploadFile, motion: String?, cellular: Bool) async throws -> String {
        let body = URL.temporaryDirectory.appending(path: "upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: body) }
        let call = try uploadRequest(file: file, as: info, motion: motion, cellular: cellular, into: body)
        let (answer, response) = try await URLSession.shared.upload(for: call, fromFile: body)
        return try Self.uploaded(answer, response)
    }

    /// Writes the body of an upload to disk and returns the request that sends it.
    func uploadRequest(file: URL, as info: UploadFile, motion: String?, cellular: Bool, into body: URL) throws -> URLRequest {
        let boundary = UUID().uuidString
        try Data().write(to: body)
        let out = try FileHandle(forWritingTo: body)
        defer { try? out.close() }
        func write(_ text: String) throws { try out.write(contentsOf: Data(text.utf8)) }
        func field(_ key: String, _ value: String) throws {
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        try field("fileCreatedAt", info.created.formatted(format))
        try field("fileModifiedAt", info.modified.formatted(format))
        try field("isFavorite", info.favorite ? "true" : "false")
        if let motion { try field("livePhotoVideoId", motion) }
        try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"assetData\"; filename=\"\(info.name.replacingOccurrences(of: "\"", with: ""))\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
        try write("\r\n--\(boundary)--\r\n")

        var call = request("assets")
        call.httpMethod = "POST"
        call.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        call.allowsCellularAccess = cellular
        call.allowsExpensiveNetworkAccess = cellular
        return call
    }

    /// The new asset's id, out of the server's answer to an upload.
    nonisolated static func uploaded(_ answer: Data, _ response: URLResponse?) throws -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard 200..<300 ~= status else {
            throw ImmichError(errorDescription: status == 403
                ? "This API key is missing the asset.upload permission."
                : "The server answered with error \(status).")
        }
        struct Made: Decodable { let id: String }
        return try JSONDecoder().decode(Made.self, from: answer).id
    }

    func createAlbum(named name: String, ids: [String]) async throws {
        try await send("POST", "albums", ["albumName": name, "assetIds": ids])
    }

    func edits(of id: String) async throws -> [ImmichEdit] {
        struct Response: Decodable { let edits: [ImmichEdit] }
        return try JSONDecoder().decode(Response.self, from: await data(for: request("assets/\(id)/edits"))).edits
    }

    /// Replaces the photo's edits. None puts it back as it was.
    func setEdits(_ edits: [[String: Any]], of id: String) async throws {
        if edits.isEmpty {
            var call = request("assets/\(id)/edits")
            call.httpMethod = "DELETE"
            _ = try await data(for: call)
        } else {
            try await send("PUT", "assets/\(id)/edits", ["edits": edits])
        }
    }

    func setFavorite(id: String, _ favorite: Bool) async throws {
        try await send("PUT", "assets/\(id)", ["isFavorite": favorite])
    }

    /// Moves the photo to Immich's trash; it is not deleted outright.
    func trash(id: String) async throws {
        try await send("DELETE", "assets", ["ids": [id], "force": false])
    }

    /// Deletes a photo that is already in the trash. There is no way back.
    func deleteForGood(id: String) async throws {
        try await send("DELETE", "assets", ["ids": [id], "force": true])
    }

    func deleteForGood(ids: [String]) async throws {
        try await send("DELETE", "assets", ["ids": ids, "force": true])
    }

    func restore(ids: [String]) async throws {
        try await send("POST", "trash/restore/assets", ["ids": ids])
    }

    func unarchive(id: String) async throws {
        try await send("PUT", "assets/\(id)", ["visibility": "timeline"])
    }

    func update(person: String, _ changes: [String: Any]) async throws {
        try await send("PUT", "people/\(person)", changes)
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any]) async throws {
        var call = request(path)
        call.httpMethod = method
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await data(for: call)
    }

    func albums() async throws -> [ImmichAlbum] {
        try JSONDecoder().decode([ImmichAlbum].self, from: await data(for: request("albums")))
    }

    func createAlbum(named name: String, with id: String) async throws {
        try await send("POST", "albums", ["albumName": name, "assetIds": [id]])
    }

    func add(id: String, toAlbum album: String) async throws {
        try await send("PUT", "albums/\(album)/assets", ["ids": [id]])
    }

    func rename(album: String, to name: String) async throws {
        try await send("PATCH", "albums/\(album)", ["albumName": name])
    }

    /// Deletes the album only; its photos stay.
    func delete(album: String) async throws {
        var call = request("albums/\(album)")
        call.httpMethod = "DELETE"
        _ = try await data(for: call)
    }

    func add(ids: [String], toAlbum album: String) async throws {
        try await send("PUT", "albums/\(album)/assets", ["ids": ids])
    }

    func remove(ids: [String], fromAlbum album: String) async throws {
        try await send("DELETE", "albums/\(album)/assets", ["ids": ids])
    }

    /// The people in a photo who aren't hidden, with their names.
    func people(of id: String) async throws -> [ImmichPerson] {
        struct Response: Decodable { let people: [ImmichPerson]? }
        let all = try JSONDecoder().decode(Response.self, from: await data(for: request("assets/\(id)"))).people ?? []
        return all.filter { $0.isHidden != true }
    }

    /// Says a person isn't in this photo, by removing their face from it.
    func removeFace(of person: String, in id: String) async throws {
        struct Found: Decodable {
            struct Person: Decodable { let id: String }
            let id: String
            let person: Person?
        }
        let faces = try JSONDecoder().decode([Found].self, from: await data(for: request("faces?id=\(id)")))
        for face in faces where face.person?.id == person {
            try await send("DELETE", "faces/\(face.id)", ["force": false])
        }
    }

    func setFavorite(ids: [String], _ favorite: Bool) async throws {
        try await send("PUT", "assets", ["ids": ids, "isFavorite": favorite])
    }

    /// The people Immich recognised in a photo.
    func persons(in id: String) async throws -> [String] {
        struct Response: Decodable {
            struct Person: Decodable { let id: String }
            let people: [Person]?
        }
        return try JSONDecoder().decode(Response.self, from: await data(for: request("assets/\(id)"))).people?.map(\.id) ?? []
    }

    /// Takes the photo out of the timeline; it stays in Immich's archive.
    func archive(id: String) async throws {
        try await send("PUT", "assets/\(id)", ["visibility": "archive"])
    }

    func update(id: String, date: Date) async throws {
        try await send("PUT", "assets/\(id)", ["dateTimeOriginal": date.formatted(.iso8601)])
    }

    func update(id: String, latitude: Double, longitude: Double) async throws {
        try await send("PUT", "assets/\(id)", ["latitude": latitude, "longitude": longitude])
    }

    func setCaption(id: String, _ text: String) async throws {
        try await send("PUT", "assets/\(id)", ["description": text])
    }

    func video(id: String) -> AVURLAsset {
        let playback = request("assets/\(id)/video/playback")
        // AVFoundation has no public constant for this option.
        return AVURLAsset(url: playback.url!, options: ["AVURLAssetHTTPHeaderFieldsKey": ["x-api-key": apiKey]])
    }

    func thumbnail(id: String, size: String = "thumbnail") async throws -> Data {
        try await data(for: request("assets/\(id)/thumbnail?size=\(size)&edited=true"))
    }
}

@Observable @MainActor
final class Session {
    private(set) var client: ImmichClient?

    init() {
        if let text = UserDefaults.standard.string(forKey: "serverURL"),
           let url = URL(string: text), let key = Keychain.read() {
            client = ImmichClient(baseURL: url, apiKey: key)
        }
    }

    func logIn(server: String, apiKey: String) async throws {
        guard let url = ImmichClient.normalize(server) else {
            throw ImmichError(errorDescription: "That server address doesn't look right.")
        }
        let candidate = ImmichClient(baseURL: url, apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        try await candidate.checkLogin()
        try Keychain.save(candidate.apiKey)
        UserDefaults.standard.set(url.absoluteString, forKey: "serverURL")
        client = candidate
    }

    func logOut() {
        Keychain.delete()
        Backup.shared.forget()
        // What was searched for belongs to the account being left.
        UserDefaults.standard.removeObject(forKey: "searches")
        UserDefaults.standard.removeObject(forKey: "peopleGroups")
        client = nil
    }
}

enum Keychain {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "ImmichPhotos.apiKey",
    ]

    static func save(_ value: String) throws {
        delete()
        var item = query
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw ImmichError(errorDescription: "Couldn't save the API key to the Keychain.")
        }
    }

    static func read() -> String? {
        var item = query
        item[kSecReturnData] = true
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
