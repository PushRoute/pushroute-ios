import CryptoKit
import Foundation
import XCTest

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The code of the README and of the guide is code that compiles, and that of the backend runs.
final class ReadmeTests: XCTestCase {
    private func text(_ path: String) throws -> String { try String(contentsOf: repository.appendingPathComponent(path), encoding: .utf8) }

    /// The lines that say something, without their indentation.
    private func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("import ") }
    }

    private func blocks(_ language: String, of path: String = "docs/guide.md") throws -> [[String]] {
        try text(path).components(separatedBy: "```\(language)\n").dropFirst().map { lines($0.components(separatedBy: "```")[0]) }
    }

    private func has(_ source: [String], _ block: [String]) -> Bool {
        guard !block.isEmpty, source.count >= block.count else { return false }
        return (0...(source.count - block.count)).contains { Array(source[$0..<($0 + block.count)]) == block }
    }

    /// Everything but the manifest of a package is in `ReadmeSnippets.swift`, which is compiled with these tests:
    /// what needs UIKit, only when they are built for iOS.
    func testEveryBlockOfSwiftIsCompiled() throws {
        let source = lines(try text("Tests/PushrouteTests/ReadmeSnippets.swift"))
        let all = try (blocks("swift") + blocks("swift", of: "README.md")).filter { !$0.joined().contains(".package(url:") }
        XCTAssertGreaterThan(all.count, 20)
        for block in all { XCTAssertTrue(has(source, block), "not in ReadmeSnippets.swift:\n\(block.joined(separator: "\n"))") }
    }

    func testTheCodeOfTheBackendIsInTheExample() throws {
        for (language, file) in [("js", "proof.mjs"), ("go", "proof.go"), ("python", "proof.py")] {
            let all = try blocks(language)
            XCTAssertEqual(all.count, 1, language)
            XCTAssertTrue(has(lines(try text("Example/backend/" + file)), all[0]), language)
        }
    }

    /// One address of the platform in every example, the form the documentation uses: the README, the example app and
    /// the comments of the code. The other SDKs and the documentation check the same one.
    func testEveryExampleHasTheSameAddress() throws {
        let pattern = try NSRegularExpression(pattern: #"https://[a-z0-9.-]*push\.example\.com[^"\s)`]*"#)
        for path in ["README.md", "docs/guide.md", "Sources/Pushroute/Push.swift", "Example/PushExample/PushExampleApp.swift"] {
            let content = try text(path)
            let found = pattern.matches(in: content, range: NSRange(content.startIndex..., in: content)).map { String(content[Range($0.range, in: content)!]) }
            XCTAssertFalse(found.isEmpty, path)
            XCTAssertEqual(Set(found), ["https://api.push.example.com"], path)
        }
    }

    /// The same list is in the tests of the SDK for Android: whoever knows one guide finds the way in the other.
    func testTheSectionsAreThoseOfTheOtherSDK() throws {
        let sections = try text("docs/guide.md").components(separatedBy: "\n").filter { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)) }
        XCTAssertEqual(sections, [
            "Five minutes", "Install", "The calls", "The login proof, in your backend", "My notification does not arrive",
            "Waiting and trying again", "What a notification looks like", "What the SDK adds to an app", "Privacy",
            "What differs between iOS and Android", "From an earlier version", "Tests", "License",
        ])
    }

    func testTheProofsOfTheBackendHold() throws {
        let key = P256.Signing.PrivateKey()
        var tried = 0
        for program in BackendProgram.all {
            guard program.isHere else {
                print("SKIPPED: \(program.name) is not on this machine, or lacks what proof.py imports")
                continue
            }
            let parts = try program.proof(user: "user/ñ \"1\"", app: "my-app", key: key.pemRepresentation).split(separator: ".").map(String.init)
            XCTAssertEqual(parts.count, 3, program.name)
            func decoded(_ text: String) -> Data? {
                let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
            }
            let signature = try P256.Signing.ECDSASignature(rawRepresentation: XCTUnwrap(decoded(parts[2])))
            XCTAssertTrue(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)), program.name)
            let header = try JSONSerialization.jsonObject(with: XCTUnwrap(decoded(parts[0]))) as? [String: Any]
            XCTAssertEqual(header?["alg"] as? String, "ES256")
            let claims = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(decoded(parts[1]))) as? [String: Any])
            XCTAssertEqual(Set(claims.keys), ["sub", "aud", "exp"])
            XCTAssertEqual(claims["sub"] as? String, "user/ñ \"1\"")
            XCTAssertEqual(claims["aud"] as? String, "my-app")
            let left = (claims["exp"] as? Double ?? 0) - Date().timeIntervalSince1970
            XCTAssertTrue((500...601).contains(left), "\(program.name): \(left)")
            tried += 1
        }
        if tried == 0 { throw XCTSkip("no node, go nor python3 on this machine") }
    }
}

/// One of the programs of `Example/backend`, run as a backend would run its own code.
struct BackendProgram {
    let name: String
    private let command: [String]
    private let check: [String]

    /// `PUSH_TEST_PYTHON` names a Python that has PyJWT, when `python3` has not.
    static let all = [
        BackendProgram(name: "node", command: ["node", "proof.mjs"], check: ["node", "--version"]),
        BackendProgram(name: "go", command: ["go", "run", "proof.go"], check: ["go", "version"]),
        BackendProgram(name: "python", command: [python, "proof.py"], check: [python, "-c", "import jwt, cryptography"]),
    ]
    private static let python = ProcessInfo.processInfo.environment["PUSH_TEST_PYTHON"] ?? "python3"

    var isHere: Bool { (try? run(check, [:]))?.status == 0 }

    func proof(user: String, app: String, key: String) throws -> String {
        let (status, output) = try run(command + [user, app], ["PUSH_LOGIN_KEY": key])
        XCTAssertEqual(status, 0, name)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func run(_ arguments: [String], _ extra: [String: String]) throws -> (status: Int32, output: String) {
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = repository.appendingPathComponent("Example/backend")
        process.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        let pipe = Pipe()
        (process.standardOutput, process.standardError) = (pipe, FileHandle.nullDevice)
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        #else
        return (1, "")
        #endif
    }
}
