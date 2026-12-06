import Foundation
import LocalAuthentication
import Security

struct BiometricCapability: Equatable, Sendable {
    let available: Bool
    let title: String
}

enum BiometricAuthError: LocalizedError {
    case unavailable(String)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let msg): return msg
        case .cancelled: return nil
        case .failed(let msg): return msg
        }
    }
}

final class KeychainMasterKeyStore: @unchecked Sendable {
    static let shared = KeychainMasterKeyStore()

    private let service = "com.yellowdking.gravityssh.keychain"
    private let deviceKeyAccount = "vault.device.key.v1"
    private let biometricPasswordAccount = "vault.master.biometric.v1"
    private let lock = NSLock()
    private var ephemeralSimulatorKey: Data?

    private init() {}

    func loadOrCreateDeviceKeyHex() throws -> String {
        let keyData = try loadOrCreateDeviceKeyData()
        return keyData.map { String(format: "%02x", $0) }.joined()
    }

    func loadOrCreateDeviceKeyData() throws -> Data {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceKeyAccount,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 {
            return data
        }

        if status == errSecMissingEntitlement {
            return try fallbackUnsignedSimulatorKeyLocked()
        }

        if status != errSecItemNotFound && status != errSecSuccess {
            throw NSError(
                domain: "KeychainMasterKeyStore",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "读取密钥链失败 (\(status))"]
            )
        }

        var randomBytes = [UInt8](repeating: 0, count: 32)
        let rngStatus = SecRandomCopyBytes(kSecRandomDefault, 32, &randomBytes)
        guard rngStatus == errSecSuccess else {
            throw NSError(
                domain: "KeychainMasterKeyStore",
                code: Int(rngStatus),
                userInfo: [NSLocalizedDescriptionKey: "生成随机密钥失败"]
            )
        }
        let freshKey = Data(randomBytes)
        for i in randomBytes.indices { randomBytes[i] = 0 }

        if status == errSecSuccess {
            let deleteQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: deviceKeyAccount,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any
            ]
            SecItemDelete(deleteQuery as CFDictionary)
        }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceKeyAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecValueData as String: freshKey
        ]

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecMissingEntitlement {
            ephemeralSimulatorKey = freshKey
            return freshKey
        }
        if addStatus == errSecDuplicateItem {
            var retryItem: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &retryItem) == errSecSuccess,
               let retryData = retryItem as? Data,
               retryData.count == 32 {
                return retryData
            }
        }
        guard addStatus == errSecSuccess else {
            throw NSError(
                domain: "KeychainMasterKeyStore",
                code: Int(addStatus),
                userInfo: [NSLocalizedDescriptionKey: "保存密钥链失败 (\(addStatus))"]
            )
        }
        return freshKey
    }

    private func fallbackUnsignedSimulatorKeyLocked() throws -> Data {
        #if targetEnvironment(simulator)
        if let existing = ephemeralSimulatorKey, existing.count == 32 {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { for i in bytes.indices { bytes[i] = 0 } }
        let st = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
        guard st == errSecSuccess else {
            throw NSError(
                domain: "KeychainMasterKeyStore",
                code: Int(st),
                userInfo: [NSLocalizedDescriptionKey: "生成随机密钥失败"]
            )
        }
        let data = Data(bytes)
        ephemeralSimulatorKey = data
        return data
        #else
        throw NSError(
            domain: "KeychainMasterKeyStore",
            code: Int(errSecMissingEntitlement),
            userInfo: [NSLocalizedDescriptionKey: "应用签名缺少密钥链权限"]
        )
        #endif
    }

    func detectBiometrics() -> BiometricCapability {
        let context = LAContext()
        var authError: NSError?
        let canEval = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
        let title: String
        switch context.biometryType {
        case .faceID:
            title = "面容 ID 解锁"
        case .touchID:
            title = "触控 ID 解锁"
        default:
            title = "生物识别解锁"
        }
        return BiometricCapability(available: canEval, title: title)
    }

    func canEvaluateDeviceOwnerAuth() -> Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func evaluateBiometrics(reason: String = "解锁保险库", allowPasscodeFallback: Bool = false) async throws -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        var authError: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) {
            do {
                return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            } catch let laErr as LAError {
                switch laErr.code {
                case .userCancel, .systemCancel, .appCancel:
                    throw BiometricAuthError.cancelled
                case .userFallback, .biometryLockout, .biometryNotAvailable:
                    if allowPasscodeFallback {
                        return try await evaluateDevicePasscode(reason: reason)
                    }
                    if laErr.code == .userFallback {
                        throw BiometricAuthError.cancelled
                    }
                    throw BiometricAuthError.failed("验证次数过多，请先验证系统锁屏密码")
                default:
                    throw BiometricAuthError.failed("验证未通过")
                }
            } catch {
                throw BiometricAuthError.failed(error.localizedDescription)
            }
        }
        if allowPasscodeFallback {
            return try await evaluateDevicePasscode(reason: reason)
        }
        let msg = authError?.localizedDescription ?? "当前设备不可用生物识别"
        throw BiometricAuthError.unavailable(msg)
    }

    private func evaluateDevicePasscode(reason: String) async throws -> Bool {
        let fallbackContext = LAContext()
        fallbackContext.localizedCancelTitle = "取消"
        var passcodeErr: NSError?
        guard fallbackContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &passcodeErr) else {
            let msg = passcodeErr?.localizedDescription ?? "当前设备未设置锁屏密码"
            throw BiometricAuthError.unavailable(msg)
        }
        do {
            return try await fallbackContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch let laErr as LAError {
            switch laErr.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback:
                throw BiometricAuthError.cancelled
            default:
                throw BiometricAuthError.failed("验证未通过")
            }
        } catch {
            throw BiometricAuthError.failed(error.localizedDescription)
        }
    }

    @discardableResult
    func saveBiometricMasterPassword(_ password: String) -> Bool {
        clearBiometricMasterPassword()
        guard !password.isEmpty, var pwData = password.data(using: .utf8) else { return false }
        defer { pwData.resetBytes(in: 0..<pwData.count) }
        var cfError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.biometryCurrentSet],
            &cfError
        ) else {
            return false
        }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: biometricPasswordAccount,
            kSecAttrAccessControl as String: access,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecValueData as String: pwData
        ]
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    func hasBiometricMasterPassword() -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: biometricPasswordAccount,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseAuthenticationContext as String: context,
            kSecReturnAttributes as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    func loadBiometricMasterPassword(reason: String = "解锁保险库") async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [service, biometricPasswordAccount] in
                let context = LAContext()
                context.localizedReason = reason
                context.localizedCancelTitle = "使用主密码"
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: biometricPasswordAccount,
                    kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                    kSecUseAuthenticationContext as String: context,
                    kSecReturnData as String: kCFBooleanTrue as Any,
                    kSecMatchLimit as String: kSecMatchLimitOne
                ]
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                if status == errSecSuccess, var data = result as? Data {
                    defer { data.resetBytes(in: 0..<data.count) }
                    if let password = String(data: data, encoding: .utf8) {
                        continuation.resume(returning: password)
                        return
                    }
                }
                if status == errSecItemNotFound {
                    let deleteQuery: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: service,
                        kSecAttrAccount as String: biometricPasswordAccount,
                        kSecAttrSynchronizable as String: kCFBooleanFalse as Any
                    ]
                    SecItemDelete(deleteQuery as CFDictionary)
                }
                continuation.resume(returning: nil)
            }
        }
    }

    func clearBiometricMasterPassword() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: biometricPasswordAccount,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        SecItemDelete(query as CFDictionary)
    }
}
