import Foundation
import Security

enum CodexMobileChatClient {
    enum Failure: LocalizedError {
        case unavailable
        case invalidPrompt
        case rejected
        case unconfirmed

        var errorDescription: String? {
            switch self {
            case .unavailable:
                String(localized: "The local Codex Mobile adapter is unavailable.")
            case .invalidPrompt:
                String(localized: "Enter a Codex prompt with at most 20,000 characters.")
            case .rejected:
                String(localized: "Codex Mobile rejected the new chat request.")
            case .unconfirmed:
                String(localized: "Could not confirm the new chat. Check Codex before trying again.")
            }
        }
    }

    private static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Codex Telegram/Mobile", isDirectory: true)
    private static let hostnameFile = support.appendingPathComponent("https/hostname")
    private static let authorityFile = support.appendingPathComponent("https/ca.pem")
    private static let tokenFile = support.appendingPathComponent("access-token")
    private static let endpoint = URL(string: "https://127.0.0.1:37861/api/threads")!

    static var isConfigured: Bool {
        [hostnameFile, authorityFile, tokenFile].allSatisfy {
            FileManager.default.isReadableFile(atPath: $0.path)
        }
    }

    @concurrent
    static func createChat(prompt: String) async throws -> UUID {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            prompt.utf16.count <= 20_000
        else { throw Failure.invalidPrompt }
        let hostname = try readSetting(hostnameFile)
        let token = try readSetting(tokenFile)
        let pem = try readSetting(authorityFile)
        let encoded = pem.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("-----") }.joined()
        guard hostname.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9.-]*$"#, options: .regularExpression) != nil,
            !token.isEmpty, !token.contains(where: \.isWhitespace),
            let der = Data(base64Encoded: encoded),
            let authority = SecCertificateCreateWithData(nil, der as CFData)
        else { throw Failure.unavailable }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0]
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 90
        let trust = CodexMobileLoopbackTrust(hostname: hostname, authority: authority)
        let session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(hostname, forHTTPHeaderField: "Host")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(NewChat(prompt: prompt))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where [
            .cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted
        ].contains(error.code) {
            throw Failure.unavailable
        } catch {
            throw Failure.unconfirmed
        }

        guard (response as? HTTPURLResponse)?.statusCode == 201,
            let receipt = try? JSONDecoder().decode(Receipt.self, from: data)
        else {
            if (try? JSONDecoder().decode(Rejection.self, from: data))?.submitted == false {
                throw Failure.rejected
            }
            throw Failure.unconfirmed
        }
        return receipt.threadId
    }

    private static func readSetting(_ file: URL) throws -> String {
        guard let value = try? String(contentsOf: file, encoding: .utf8) else {
            throw Failure.unavailable
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct NewChat: Encodable {
        let prompt: String
        private let clientMessageId = UUID()

        private enum CodingKeys: String, CodingKey {
            case projectId, text, clientUserMessageId
        }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encodeNil(forKey: .projectId)
            try fields.encode(prompt, forKey: .text)
            try fields.encode(clientMessageId.uuidString.lowercased(), forKey: .clientUserMessageId)
        }
    }

    private struct Receipt: Decodable {
        let threadId: UUID
    }

    private struct Rejection: Decodable {
        let submitted: Bool
    }
}
