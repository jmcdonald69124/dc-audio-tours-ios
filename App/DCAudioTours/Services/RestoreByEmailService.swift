import Foundation
import TourKit

/// Why a restore-by-email call failed, in terms the UI can explain.
enum RestoreError: Error, Equatable {
    /// The server rejected the address (400 on request).
    case invalidEmail
    /// Wrong or expired code (401), or malformed input on confirm (400).
    case invalidCode
    /// 429.
    case tooManyRequests
    case offline
    case server
}

struct RestoreResult: Equatable {
    let tourIds: [String]
    let token: String
}

/// Talks to the audio server's website-purchase restore endpoints:
/// `POST /api/tour/restore/request {email, lang?}` emails a 6-digit code, and
/// `POST /api/tour/restore/confirm {email, code, token?}` returns `{ok, tourIds, token}`.
/// The returned token accumulates with the one sent, so it also covers Apple-purchase unlocks.
struct RestoreByEmailService {
    let baseURL: URL
    var session: URLSession = .shared

    func requestCode(email: String, language: TourLanguage?) async throws {
        var body: [String: Any] = ["email": EmailValidator.normalized(email)]
        if let language { body["lang"] = language.rawValue }
        let (_, status) = try await post("api/tour/restore/request", body: body)
        switch status {
        case 200: return
        case 400: throw RestoreError.invalidEmail
        case 429: throw RestoreError.tooManyRequests
        default: throw RestoreError.server
        }
    }

    func confirm(email: String, code: String, token: String?) async throws -> RestoreResult {
        var body: [String: Any] = ["email": EmailValidator.normalized(email), "code": code]
        if let token, !token.isEmpty { body["token"] = token }
        let (data, status) = try await post("api/tour/restore/confirm", body: body)
        switch status {
        case 200:
            struct Response: Decodable { let tourIds: [String]?; let token: String? }
            guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
                  let newToken = decoded.token, !newToken.isEmpty else { throw RestoreError.server }
            return RestoreResult(tourIds: decoded.tourIds ?? [], token: newToken)
        case 400, 401: throw RestoreError.invalidCode
        case 429: throw RestoreError.tooManyRequests
        default: throw RestoreError.server
        }
    }

    private func post(_ path: String, body: [String: Any]) async throws -> (Data, Int) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 20
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw RestoreError.server }
            return (data, http.statusCode)
        } catch let error as RestoreError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                 .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff:
                throw RestoreError.offline
            default:
                throw RestoreError.server
            }
        } catch {
            throw RestoreError.server
        }
    }
}
