import Foundation

@MainActor public protocol BoxChannelHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

private final class BoxChannelRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

@MainActor private final class BoxChannelSessionTransport: BoxChannelHTTPTransport {
    private let session: URLSession
    private let tls12Session: URLSession

    init() {
        session = URLSession(configuration: Self.configuration(capTLS12: false), delegate: BoxChannelRedirectPolicy(), delegateQueue: nil)
        tls12Session = URLSession(configuration: Self.configuration(capTLS12: true), delegate: BoxChannelRedirectPolicy(), delegateQueue: nil)
    }

    private static func configuration(capTLS12: Bool) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 8
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        if capTLS12 { TLSHandshakeFallback.applyTLS12Cap(to: configuration) }
        return configuration
    }

    deinit {
        session.invalidateAndCancel()
        tls12Session.invalidateAndCancel()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if TLSHandshakeFallback.prefersTLS12(for: request.url) {
            return try await perform(request, on: tls12Session)
        }
        do {
            return try await perform(request, on: session)
        } catch {
            guard TLSHandshakeFallback.shouldRetryWithTLS12(after: error) else { throw error }
            let result = try await perform(request, on: tls12Session)
            TLSHandshakeFallback.recordTLS12Needed(for: request.url)
            return result
        }
    }

    private func perform(_ request: URLRequest, on activeSession: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await activeSession.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw BoxChannelError.invalidResponse }
        return (data, response)
    }
}

@MainActor public final class URLSessionBoxChannelGateway: BoxChannelGateway {
    private let baseURL: URL
    private let transport: any BoxChannelHTTPTransport
    private let local: LocalSeededBoxChannelGateway
    private let writeSigner: AppAttestRequestSigner?
    private var store: BoxChannelStore { local.store }

    public convenience init(baseURL: URL, storageURL: URL? = nil, writeSigner: AppAttestRequestSigner? = nil) throws {
        try self.init(baseURL: baseURL, storageURL: storageURL, transport: BoxChannelSessionTransport(), writeSigner: writeSigner)
    }

    public init(baseURL: URL, storageURL: URL? = nil, transport: any BoxChannelHTTPTransport,
                writeSigner: AppAttestRequestSigner? = nil) throws {
        guard let url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              ["https", "http"].contains(url.scheme?.lowercased()), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw BoxChannelError.invalidLink
        }
        self.baseURL = baseURL
        self.transport = transport
        self.local = .init(storageURL: storageURL)
        self.writeSigner = writeSigner
        try store.selectOrigin(baseURL)
    }

    public var isCloudConfigured: Bool { true }
    public var subscriptions: [SubscribedBox] { store.state.subscriptions }
    public var currentBox: SubscribedBox? { subscriptions.first }

    public func canDeleteLocally(_ box: BoxChannel) -> Bool { local.canDeleteLocally(box) }
    public func subscribe(to box: BoxChannel) throws { try local.subscribe(to: box) }
    public func unsubscribe(boxID: String) throws { try local.unsubscribe(boxID: boxID) }
    public func deleteLocalBox(id: String) throws { try local.deleteLocalBox(id: id) }

    public func search(_ query: String) async throws -> BoxChannelRead<[BoxChannel]> {
        struct Response: Decodable { let boxes: [BoxChannel] }
        let demos = try local.localMatches(query)
        do {
            let response: Response = try await request(["boxes"], query: [.init(name: "q", value: query)])
            try? store.update { state in
                for box in response.boxes { state.remoteBoxes[box.id] = box }
            }
            return .init(response.boxes + demos)
        } catch BoxChannelError.unavailable {
            let cached = store.state.remoteBoxes.values.filter { BoxChannelInput.matches(query, box: $0) }
                .sorted { ($0.name, $0.city, $0.id) < ($1.name, $1.city, $1.id) }
            return .init(cached + demos, isCached: true)
        }
    }

    public func create(_ input: NewBoxChannel, locally: Bool) async throws -> BoxChannel {
        if locally { return try await local.create(input) }
        let box: BoxChannel = try await request(["boxes"], body: input, signWrite: true)
        try? store.update { $0.remoteBoxes[box.id] = box }
        return box
    }

    public func box(id: String) async throws -> BoxChannel {
        if id.hasPrefix("local-") { return try await local.box(id: id) }
        guard BoxChannelInput.validID(id) else { throw BoxChannelError.invalidLink }
        do {
            let box: BoxChannel = try await request(["boxes", id])
            try? store.update { $0.remoteBoxes[box.id] = box }
            return box
        } catch BoxChannelError.unavailable {
            guard let box = store.state.remoteBoxes[id] else { throw BoxChannelError.unavailable }
            return box
        }
    }

    public func daily(boxID: String, day: CalendarDay) async throws -> BoxChannelRead<BoxDailySchedule> {
        if boxID.hasPrefix("local-") { return try await local.daily(boxID: boxID, day: day) }
        guard BoxChannelInput.validID(boxID) else { throw BoxChannelError.invalidLink }
        let date = BoxChannelInput.date(day)
        let key = "\(boxID)/\(date)"
        do {
            let schedule: BoxDailySchedule = try await request(["boxes", boxID, "daily"], query: [.init(name: "date", value: date)])
            guard schedule.box.id == boxID, schedule.workoutDate == date else { throw BoxChannelError.invalidResponse }
            try? store.update { state in
                state.remoteSchedules[key] = schedule
                state.remoteBoxes[boxID] = schedule.box
                store.cache(schedule.tracks.flatMap { [$0.latest].compactMap { $0 } + $0.history }, in: &state)
            }
            return .init(schedule)
        } catch BoxChannelError.unavailable {
            let snapshot = store.state.remoteSchedules[key]
            let versions = store.state.remoteVersions.values.filter { $0.boxID == boxID && $0.workoutDate == date }
            guard let box = snapshot?.box ?? store.state.remoteBoxes[boxID], snapshot != nil || !versions.isEmpty else {
                throw BoxChannelError.unavailable
            }
            return .init(BoxDailySchedule.grouping(versions, for: box, date: date), isCached: true)
        }
    }

    public func publish(boxID: String, publication: BoxWorkoutPublication) async throws -> BoxWorkoutVersion {
        if boxID.hasPrefix("local-") { return try await local.publish(boxID: boxID, publication: publication) }
        guard BoxChannelInput.validID(boxID) else { throw BoxChannelError.invalidLink }
        let version: BoxWorkoutVersion = try await request(["boxes", boxID, "daily"], body: publication, signWrite: true)
        guard version.boxID == boxID, version.id == publication.publicationID else { throw BoxChannelError.invalidResponse }
        try? store.update { store.cache([version], in: &$0) }
        return version
    }

    public func preview(_ code: BoxShareCode) async throws -> BoxWorkoutVersion {
        try await resolve(code, claim: false)
    }

    public func claim(_ code: BoxShareCode) async throws -> BoxWorkoutVersion {
        try await resolve(code, claim: true)
    }

    private func resolve(_ code: BoxShareCode, claim: Bool) async throws -> BoxWorkoutVersion {
        struct Claim: Encodable {}
        if code.isLocal { return try await (claim ? local.claim(code) : local.preview(code)) }
        do {
            let path = ["share-codes", code.value]
            let version: BoxWorkoutVersion = if claim {
                try await request(path + ["claim"], body: Claim())
            } else {
                try await request(path)
            }
            guard version.shareCode == code.value else { throw BoxChannelError.invalidResponse }
            try? store.update { store.cache([version], in: &$0) }
            return version
        } catch BoxChannelError.unavailable {
            guard let version = store.state.remoteVersions[code.value] else { throw BoxChannelError.unavailable }
            return version
        }
    }

    public func shareURL(for link: BoxChannelLink) -> URL {
        switch link {
        case .share(let code) where !code.isLocal: url(["s", code.value])
        case .invitation(let id) where !id.hasPrefix("local-"): url(["b", id])
        default: link.appURL
        }
    }

    public func parseLink(_ url: URL) -> BoxChannelLink? {
        if let link = BoxChannelLink(appURL: url) { return link }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { return nil }
        let last = url.lastPathComponent
        if let code = try? BoxShareCode(last), !code.isLocal, url == shareURL(for: .share(code)) { return .share(code) }
        if BoxChannelInput.validID(last), url == shareURL(for: .invitation(last)) { return .invitation(last) }
        return nil
    }

    private func url(_ path: [String]) -> URL {
        path.reduce(baseURL) { $0.appendingPathComponent($1, isDirectory: false) }
    }

    private func request<T: Decodable>(_ path: [String], query: [URLQueryItem] = [],
                                        body: (any Encodable)? = nil, signWrite: Bool = false) async throws -> T {
        var components = URLComponents(url: url(["api", "v1"] + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        let encodedBody = try body.map { try JSONEncoder().encode($0) }
        let targetURL = components.url!
        var data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await sendRequestOnce(url: targetURL, encodedBody: encodedBody, signWrite: signWrite)
            if signWrite, let writeSigner, writeSigner.canSignRequests,
               response.statusCode == 401,
               response.value(forHTTPHeaderField: "X-SlashWOD-Auth-Error") == "device_not_attested" {
                writeSigner.resetAttestedKey()
                (data, response) = try await sendRequestOnce(url: targetURL, encodedBody: encodedBody, signWrite: signWrite)
            }
        } catch let error as BoxChannelError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw BoxChannelError.unavailable
        }
        try Task.checkCancellation()
        switch response.statusCode {
        case 200...299: break
        case 404: throw BoxChannelError.notFound
        case 409: throw BoxChannelError.conflict
        case 413: throw BoxChannelError.payloadTooLarge
        case 401, 403, 408, 429, 500...599: throw BoxChannelError.unavailable
        case 400, 422: throw BoxChannelError.invalidText
        default: throw BoxChannelError.invalidResponse
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(T.self, from: data) }
        catch { throw BoxChannelError.invalidResponse }
    }

    private func sendRequestOnce(url: URL, encodedBody: Data?, signWrite: Bool) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let encodedBody {
            request.httpMethod = "POST"
            request.httpBody = encodedBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if signWrite, let writeSigner, writeSigner.canSignRequests {
                try await writeSigner.applyAttestationHeaders(to: &request, body: encodedBody)
            }
        }
        return try await transport.send(request)
    }
}
