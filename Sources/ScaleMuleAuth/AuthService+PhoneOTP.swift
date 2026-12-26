import Foundation
import ScaleMuleCore

extension AuthService {
    // MARK: - A11: Send Phone OTP

    public func sendPhoneOtp(phone: String, purpose: OtpPurpose = .login) async -> ApiResponse<PhoneOtpResult> {
        await client.request(RequestOptions(
            method: .post,
            path: "/v1/auth/phone/send-otp",
            body: ["phone": phone, "purpose": purpose.rawValue],
            credential: .none
        ))
    }

    // MARK: - A12: Verify Phone OTP

    /// Backend returns `{ verified: true, message: "..." }`, NOT a login session.
    /// Clients should re-call `sendPhoneOtp` if they need to resend — there is no dedicated resend endpoint.
    public func verifyPhoneOtp(phone: String, code: String) async -> ApiResponse<VerifyPhoneOtpResult> {
        await client.request(RequestOptions(
            method: .post,
            path: "/v1/auth/phone/verify-otp",
            body: ["phone": phone, "code": code],
            credential: .none
        ))
    }
}

// MARK: - The signed-in person's own phone

extension AuthService {
    /// Text a code to a phone the signed-in person wants to have on their account (they may have
    /// signed in with Google, Apple or an email). Unlike `sendPhoneOtp`, this carries their
    /// session: that is how ScaleMule knows whose phone it is.
    public func sendMyPhoneCode(phone: String) async -> ApiResponse<PhoneOtpResult> {
        await client.request(RequestOptions(
            method: .post,
            path: "/v1/auth/phone/send-otp",
            body: ["phone": phone, "purpose": OtpPurpose.verifyPhone.rawValue],
            credential: .accessToken
        ))
    }

    /// The code from that text. On success the number is on the person's account, verified.
    public func verifyMyPhone(phone: String, code: String) async -> ApiResponse<VerifyPhoneOtpResult> {
        await client.request(RequestOptions(
            method: .post,
            path: "/v1/auth/phone/verify-otp",
            body: ["phone": phone, "code": code],
            credential: .accessToken
        ))
    }
}
